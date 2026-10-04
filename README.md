# Screenshot-Mess

A local macOS tool for organizing screenshots that accumulate under timestamped
filenames. The goal is to extract text with Apple Vision, produce useful names,
and make screenshots searchable through image metadata and Finder.

Screenshot preservation comes first: no deletion, no overwriting other files,
timestamp fallbacks, and recoverable renaming. Local vision-model enrichment
through an existing oMLX service is optional.

## Current status

The CLI extracts text locally with Apple Vision, discovers images, and produces
JSON rename plans. It does not rename or modify screenshots yet.

The preservation library can now create and verify independent original-byte
archives. It is not yet exposed as a CLI command; operation journaling and
recovery are the next steps before applying rename plans.

## Getting started

Requires Apple Silicon macOS 15+, Nix, and Apple Swift 6+/SDK 15+ from Command
Line Tools or Xcode.

```sh
nix develop
just check
just run doctor
just run ocr /path/to/screenshot.png
just run ocr /path/to/screenshot.png --language de-DE --language en-US --json
just run scan /path/to/screenshots --time-zone Europe/Berlin
just run plan /path/to/screenshots --time-zone Europe/Berlin
```

Nix pins development tools and runtime dependencies locally to this project.
Apple's Swift toolchain remains an explicit host prerequisite. No system Nix
configuration changes are required.

Scanning covers top-level PNG/JPEG files only. The selected directory may be a
symlink (for example, Documents linked to OneDrive); plans store its resolved
path. Symlinked files inside it, hidden entries, corrupt
images, files over 100 MiB, and files modified within the last two seconds are
skipped with a reason. All existing names are reserved when planning, including
names belonging to skipped entries. Duplicate images are retained.

The `ocr` command prints recognized text, or JSON with a transcript and per-line
confidence using `--json`. It uses Apple's accurate recognition with language
correction and automatic language detection unless `--language` is supplied.
`--minimum-confidence 0.5` optionally filters uncertain lines (default: keep all).
PNG/JPEG inputs are limited to 100 MiB; symlinks are rejected. Blank images produce
empty text successfully. Processing runs on-device without oMLX or Tesseract.

Rename plans use timestamps with collision suffixes. Add `--model` to include
descriptive titles from local image interpretation and Apple OCR.
Dates use ISO style (`YYYY-MM-DD`) and a 24-hour clock throughout. JSON timestamps
use ISO 8601; filenames use `YYYY-MM-DD_HH-mm-ss` with filesystem-safe separators.
Timestamps come from recognized 24-hour English macOS screenshot filenames or existing
Screenshot-Mess names, then file creation time, then modification time. Other
localized or AM/PM filename formats fall back to filesystem timestamps. The selected
time zone (system default unless specified) interprets filename wall times and
formats proposed names. Embedded capture dates are not read yet.

Both `scan` and `plan` print JSON. To save a plan, redirect stdout to a new file
outside the screenshot directory. A plan is a snapshot, not a reservation:
future apply support must revalidate sources and reject concurrent collisions.

`plan` reports progress on stderr: scanning, image count, current filename,
Apple OCR, waiting for the model, and title/fallback outcomes. Elapsed seconds
and a heartbeat during long stages show that the process is still waiting;
these are not model token counts or an estimate of remaining time. The final
summary includes proposal, warning, and skipped-entry counts. Use `--quiet` to
hide progress. Redirecting stdout to a JSON file leaves progress visible.

See [development instructions](docs/development.md) for command details and
[architecture](docs/architecture.md) for implementation order and safety rules.

## Local model filename proposals

Start your existing oMLX service (`omlx-up` with the current home configuration),
then use a vision-capable model ID exactly as returned by its `/v1/models` API:

```sh
just run plan /path/to/screenshots --time-zone Europe/Berlin \
  --model unsloth--Qwen3.6-35B-A3B-UD-MLX-4bit \
  --api-key-file "$HOME/.config/opencode/omlx-api-key"
```

The cached `mlx-community--Qwen3.6-27B-6bit` model is another option. This project
neither installs models nor changes the service or system Nix configuration.
Without `--model`, planning needs no server and retains timestamp-only names.

The default API URL is `http://127.0.0.1:8000/v1`; `--omlx-url` supports another
numeric loopback HTTP endpoint. Redirects and proxies are disabled. Authentication
can alternatively use `SCREENSHOT_MESS_OMLX_API_KEY`; key values are never written
into plans. `--timeout 180` allows more time for cold model loading (default 120
seconds per image). Repeat `--language` to select Apple OCR languages.

Each request contains a JPEG preview (maximum dimension 1536 pixels) and up to
12,000 OCR characters from the same verified source snapshot. Requests run one at
a time. The model supplies only a title; the existing naming policy sanitizes it,
retains the ISO timestamp, and resolves collisions. Failed requests, unusable
responses, or uncertain subjects use timestamp fallback and appear in the plan's
`warnings` array. Apple OCR failures still allow image-only inference.

This remains a read-only preview: no renaming or metadata writes occur. Review
the proposals before future apply support. Generated titles can be inaccurate.
