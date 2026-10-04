# Screenshot-Mess

A local macOS tool for organizing screenshots that accumulate under timestamped
filenames. The goal is to extract text with Apple Vision, produce useful names,
and make screenshots searchable through image metadata and Finder.

Screenshot preservation comes first: no deletion, no overwriting other files,
timestamp fallbacks, and recoverable renaming. Local vision-model enrichment
through an existing oMLX service is optional.

## Current status

The default command organizes screenshots: extract text, generate a title, archive
the original, and immediately rename each successful image. `plan` is a read-only
preview for debugging. Metadata writing and Finder search are still pending.

## Getting started

Requires Apple Silicon macOS 15+, Nix, and Apple Swift 6+/SDK 15+ from Command
Line Tools or Xcode.

```sh
nix develop
just check
just run /path/to/screenshots --time-zone Europe/Berlin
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
Files ending in `_SM-renamed` before their extension are skipped on subsequent
runs. Use `--include-renamed` only when you explicitly want to reprocess them.

The `ocr` command prints recognized text, or JSON with a transcript and per-line
confidence using `--json`. It uses Apple's accurate recognition with language
correction and automatic language detection unless `--language` is supplied.
`--minimum-confidence 0.5` optionally filters uncertain lines (default: keep all).
PNG/JPEG inputs are limited to 100 MiB; symlinks are rejected. Blank images produce
empty text successfully. Processing runs on-device without oMLX or Tesseract.

Without a model, a short readable OCR line supplies the title. Add `--model` for
descriptive titles from local image interpretation and Apple OCR.
Dates use ISO style (`YYYY-MM-DD`) and a 24-hour clock throughout. JSON timestamps
use ISO 8601; filenames use `YYYY-MM-DD_HH-mm-ss` with filesystem-safe separators.
Timestamps come from recognized 24-hour English macOS screenshot filenames or existing
Screenshot-Mess names, then file creation time, then modification time. Other
localized or AM/PM filename formats fall back to filesystem timestamps. The selected
time zone (system default unless specified) interprets filename wall times and
formats proposed names. Duplicate screenshot suffixes such as `(2)` preserve the
original filename date too. Embedded capture dates are not read yet.

Names always follow `YYYY-MM-DD_HH-mm-ss_title_SM-renamed.png` (or JPEG), with a
collision suffix before the marker when necessary. The timestamp is determined
independently of the title; a model cannot replace it. Each viable title is
renamed immediately, before the next model request. Failures keep their current
names for retry on the next run.

Both `scan` and `plan` print JSON. To save a plan, redirect stdout to a new file
outside the screenshot directory. A plan is a preview, not a reservation or an
instruction to rename. The default organizer performs the actual renames.

Both workflows report progress on stderr: scanning, image count, current filename,
Apple OCR, waiting for the model, the proposed title/name, and rename outcomes. Elapsed seconds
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
just run /path/to/screenshots --time-zone Europe/Berlin \
  --model unsloth--Qwen3.6-35B-A3B-UD-MLX-4bit \
  --api-key-file "$HOME/.config/opencode/omlx-api-key"
```

The cached `mlx-community--Qwen3.6-27B-6bit` model is another option. This project
neither installs models nor changes the service or system Nix configuration.
Without `--model`, Apple OCR supplies titles and no server is required.

The default API URL is `http://127.0.0.1:8000/v1`; `--omlx-url` supports another
numeric loopback HTTP endpoint. Redirects and proxies are disabled. Authentication
can alternatively use `SCREENSHOT_MESS_OMLX_API_KEY`; key values are never written
into plans. `--timeout 180` allows more time for cold model loading (default 120
seconds per image). Repeat `--language` to select Apple OCR languages.

Each request contains a JPEG preview (maximum dimension 1536 pixels) and up to
12,000 OCR characters from the same verified source snapshot. One model request
runs at a time, overlapping OCR for the next image. The bounded pipeline holds
at most the current and next prepared image. The model supplies only a title; the naming policy sanitizes it,
retains the ISO timestamp, and resolves collisions. Failed requests, unusable
responses, or uncertain subjects use timestamp fallback and appear in the plan's
`warnings` array. Apple OCR failures still allow image-only inference.

To preview without renaming, insert `plan` before the directory. Generated titles
can be inaccurate; the original name and bytes are retained for recovery.

## Originals, recovery, and undo

Each organize run prints a directory under `.screenshot-mess/<run-id>` inside the
selected folder. It contains verified original-byte archives and a durable record
for each rename. Keep this directory: it is used for recovery and undo. The
archive uses additional disk space and is on the same volume as the screenshots.

```sh
just run resume /path/to/screenshots/.screenshot-mess/RUN-ID
just run undo /path/to/screenshots/.screenshot-mess/RUN-ID
```

`resume` reconciles recorded operations without inference. Run the normal command
again for remaining unmarked images. `undo` restores original names without
overwriting files; repeated undo/resume is safe. A partial undo is resumed as an
undo, never silently reapplied. Ambiguous or changed files stop with a conflict.

Renames are atomic and exclusive on the same filesystem. The tool verifies the
source identity/hash, archives the bytes, and syncs the operation record before
renaming; then it verifies and syncs the destination. No copy-and-delete fallback
is used. One organizer can operate on a folder at a time. Unsupported durability
or exclusive-rename operations fail with files retained. Existing filesystem
metadata stays on the same inode; archive copies currently preserve image bytes,
not filesystem ACLs or extended attributes. No embedded metadata is edited.
