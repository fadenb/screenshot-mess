# Screenshot-Mess

A local macOS tool for organizing screenshots that accumulate under timestamped
filenames. The goal is to extract text with Apple Vision, produce useful names,
and make screenshots searchable through image metadata and Finder.

Screenshot preservation comes first: no deletion, no overwriting other files,
timestamp fallbacks, and recoverable renaming. Local vision-model enrichment
through an existing oMLX service will be optional and added after the OCR-only
workflow works.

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

Scanning covers top-level PNG/JPEG files only. Symlinks, hidden entries, corrupt
images, files over 100 MiB, and files modified within the last two seconds are
skipped with a reason. All existing names are reserved when planning, including
names belonging to skipped entries. Duplicate images are retained.

The `ocr` command prints recognized text, or JSON with a transcript and per-line
confidence using `--json`. It uses Apple's accurate recognition with language
correction and automatic language detection unless `--language` is supplied.
`--minimum-confidence 0.5` optionally filters uncertain lines (default: keep all).
PNG/JPEG inputs are limited to 100 MiB; symlinks are rejected. Blank images produce
empty text successfully. Processing runs on-device without oMLX or Tesseract.

Rename plans currently use timestamps with collision suffixes; using OCR text
for proposed names is a later step.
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

See [development instructions](docs/development.md) for command details and
[architecture](docs/architecture.md) for implementation order and safety rules.
