# Screenshot-Mess

A local macOS tool for organizing screenshots that accumulate under timestamped
filenames. The goal is to extract text with Apple Vision, produce useful names,
and make screenshots searchable through image metadata and Finder.

Screenshot preservation comes first: no deletion, no overwriting other files,
timestamp fallbacks, and recoverable renaming. Local vision-model enrichment
through an existing oMLX service is optional.

## Current status

The default command organizes screenshots: extract text, generate a title, and
immediately rename each successful image without copying it. OCR and generated
titles are cached in SQLite and attached as searchable macOS metadata. `plan` is
a read-only preview for debugging.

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
can be inaccurate; the original name is recorded for undo.

## Recovery and undo

Each organize run prints a directory under `.screenshot-mess/<run-id>` inside the
selected folder. It contains small, durable records for each rename, including
the original filename and file identity/hash. Keep this directory for recovery
and undo. Renaming does not create duplicate image backups. Backups from older
runs are left untouched; their run records still support recovery and undo.

```sh
just run resume /path/to/screenshots/.screenshot-mess/RUN-ID
just run undo /path/to/screenshots/.screenshot-mess/RUN-ID
```

`resume` reconciles recorded operations without inference. Run the normal command
again for remaining unmarked images. `undo` restores original names without
overwriting files; repeated undo/resume is safe. A partial undo is resumed as an
undo, never silently reapplied. Ambiguous or changed files stop with a conflict.

Renames are atomic and exclusive on the same filesystem. The tool verifies the
source identity/hash and syncs the operation record before
renaming; then it verifies and syncs the destination. No copy-and-delete fallback
is used. One organizer can operate on a folder at a time. Unsupported durability
or exclusive-rename operations fail with files retained. Existing filesystem
metadata and image bytes stay on the same inode. No embedded metadata is edited.

## Analysis cache

Normal organization and the `metadata` command use a small SQLite database at
`~/Library/Caches/screenshot-mess/analysis.sqlite3`. It stores OCR text and usable
model results, never image copies or API keys. The default location is local to
your Mac, outside cloud-synced screenshot folders. SQLite comes with macOS; no
database server or additional Swift dependency is needed.

Cache keys include the image SHA-256, OCR languages/OS version, model, endpoint,
prompt and inference settings. Renaming an image does not invalidate its cache.
Failed OCR and unusable model responses are retried. Cache failures fall back to
normal analysis. Progress reports OCR and model cache hits.

- `--refresh-cache` recomputes results and updates the cache. Use this if model
  weights change under the same model ID.
- `--no-cache` disables cache reads and writes.
- `--cache-directory /local/path` overrides the location; use a local directory,
  not a network or cloud-synced folder.
- `plan` remains completely read-only and does not use the cache.

The cache contains recognized screenshot text, so treat it as private local data.
It is disposable and can be removed while the tool is stopped. Entries currently
have no automatic expiry. Already-renamed files are still skipped by organization;
use `metadata` to enrich them without changing their names.

## Searchable metadata

Organization now attaches the title and OCR text to the image's Spotlight comment
(`kMDItemFinderComment`). Existing comments are preserved; subsequent runs update
only the tool's unchanged contribution. User edits to that contribution are kept.
Image bytes, embedded metadata, and filenames are not changed by metadata writing.
Use `--no-metadata` on the normal command to disable it. Metadata failures are
reported separately and do not prevent a safe rename.

To add metadata to existing images, **including already-renamed screenshots**:

```sh
nix develop -c just run metadata "$HOME/Documents" \
  --model unsloth--Qwen3.6-35B-A3B-UD-MLX-4bit \
  --api-key-file "$HOME/.config/opencode/omlx-api-key"
```

Omit `--model` to use Apple OCR alone. This command does not rename anything.
Runs performed before caching was implemented must be analyzed once; later runs
reuse their results. `undo` continues to restore filenames only, retaining comments.

The tool requests Spotlight import after writing comments. Indexing is asynchronous;
once indexed, search for words from the OCR/title in Finder, or use Finder's
**Spotlight comment** search criterion. To verify a particular file's current
comment and actual Spotlight search result:

```sh
just run metadata-check /path/to/screenshot.png
```

Comments are macOS extended attributes, not embedded XMP/EXIF. Their preservation
across cloud providers, exports, or other filesystems depends on those systems.
Spotlight must be enabled for the folder and the image must be locally available.
Comments are bounded to 60 KiB, with generated text truncated at 32 KiB and a warning;
the full OCR result remains in the cache when successfully cached. Existing comments
that would exceed the limit are left intact. The private `com.screenshot-mess.search-comment-v1`
attribute records the tool's contribution for updates. Finder's Get Info comment
display may differ from the indexed attribute; `metadata-check` verifies search.
