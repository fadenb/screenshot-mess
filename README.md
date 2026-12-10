# Screenshot-Mess

> [!WARNING]
> **This was lazily vibecoded while watching a movie. The quality is exactly what
> you'd expect from that. Use at your own risk, and keep backups of anything you
> care about.**

Organize screenshots on your Mac with useful filenames and searchable text.
Screenshot-Mess titles screenshots with a local vision model served by oMLX,
using Apple Vision OCR as supporting evidence. `--ocr-only` titles from Apple
OCR alone, without a server. All analysis runs locally; no Tesseract or cloud
inference is required.

```text
Screenshot 2026-10-05 at 14.30.00.png
                    ↓
2026-10-05_14-30-00_project-deployment-settings_SM-renamed.png
```

Each usable title is applied immediately. The capture date always stays at the
front, independently of the model's title. Already-renamed files are skipped on
later runs, and unsuccessful titles leave the original filename for retry.

- Safe, no-overwrite renames with recovery and undo; no duplicate image backups.
- Searchable OCR and titles stored as macOS Spotlight comments.
- Local SQLite caching of OCR and model results.
- Progress showing proposed names, cache hits, and completed renames.
- OCR for the next image overlaps the current model request.

[User guide](#user-guide) · [Command reference](#command-reference) ·
[Development](#development) · [Limitations](#limitations)

## User guide

### Requirements

- **Supported host:** Apple Silicon Mac running macOS 15 or newer. The supplied
  Nix environment targets `aarch64-darwin` only; Linux and Windows are unsupported.
- **Building from this checkout:** Apple Command Line Tools or Xcode providing
  Swift 6+ and a macOS 15+ SDK, plus Nix with flakes enabled for the documented
  `nix develop -c just …` commands. Install Command Line Tools with
  `xcode-select --install` if needed. The checkout must be writable for build output.
- **OCR runtime:** Apple Vision, ImageIO, and the system SQLite library, all
  supplied by macOS. No separate OCR engine, Python environment, database server,
  or model download is required for `--ocr-only` naming.
- **Default visual titles:** a separately installed and running oMLX service on
  the same Mac, with the default model available. See the service requirements
  below; a text-only model is insufficient. Use `--ocr-only` to run without
  oMLX.
- **Files and storage:** locally available, readable images and permission to
  write to the target folder for renames and `.screenshot-mess` recovery records.
  Storage must support file locking, exclusive atomic renames, and full-sync
  writes. Search comments additionally require writable extended attributes.
  Allow the terminal or app launching the CLI access to the chosen folder if
  macOS requests it.
- **Search:** Spotlight must be enabled for the image location. The CLI uses
  macOS's `/usr/bin/mdimport` and `/usr/bin/mdfind`; excluded locations will not
  become searchable merely by writing comments. OCR and renaming do not require
  Spotlight indexing.

For now, run the tool from this repository's checkout. A standalone application
package is not available yet. Nix supplies the project's auxiliary tools; Apple
Swift and the SDK remain host prerequisites. No system Nix configuration changes
are needed. The first run may download build dependencies and compile the CLI;
OCR-only analysis itself needs no network service. The default cache also needs
writable space under `~/Library/Caches`, or use `--cache-directory` / `--no-cache`.

Nix and `just` support the build/run workflow, rather than the compiled CLI's
runtime. ExifTool is included in the Nix environment and checked by `just doctor`,
but the current CLI does **not** invoke it: search metadata uses native macOS
extended attributes. No separate ExifTool installation is needed for the commands
below.

#### oMLX service

Screenshot-Mess expects the service to be ready before organizing with the
default model (`mlx-community--Qwen4-35B-A3B-oQ4e-mtp`):

- The default API base URL is `http://127.0.0.1:8000/v1`. Set `--omlx-url` for a
  different local port or API base path; the CLI appends `/chat/completions`.
  Only numeric loopback HTTP addresses (`127.0.0.1` or `[::1]`) are accepted.
  `localhost`, remote hosts, and HTTPS URLs are rejected; proxies and redirects
  are disabled.
- The default model ID is `mlx-community--Qwen4-35B-A3B-oQ4e-mtp`; pass `--model`
  for a different model. The service must accept non-streaming chat completions
  containing text and a base64 JPEG `image_url`, including
  `chat_template_kwargs: {"enable_thinking": false}`. The model must follow the
  prompt to return a JSON title in the completion's text content.
- If authentication is enabled, pass a readable `--api-key-file` or set
  `SCREENSHOT_MESS_OMLX_API_KEY`. The file takes precedence; the CLI sends the key
  as a Bearer token. When neither is given, the CLI reads
  `~/.config/opencode/omlx-api-key` if that file exists. Omit everything for a
  service without authentication.
- Provision disk space and available memory for the default model or your
  `--model` choice. Model loading and generation must finish within `--timeout`
  (120 seconds by default); increase it for slower cold starts.

The CLI and Nix shell do not install oMLX, download weights, start the server, or
configure authentication. `--ocr-only` avoids the service entirely.

### Quick start

**Organize `~/Documents` with the default model:** after completing the
requirements above and starting oMLX, copy and paste this from the repository
directory. It immediately renames eligible screenshots and adds searchable
metadata.

```sh
nix develop -c just run
```

The directory defaults to `~/Documents`; pass a path to organize another folder.
The API key is taken from `--api-key-file`, `SCREENSHOT_MESS_OMLX_API_KEY`, or
`~/.config/opencode/omlx-api-key` when that file exists; pass a different key-file
path if your service's configuration differs. Capture times use the system time
zone. Pass `--model` to choose a different model; use the exact model ID exposed
by oMLX's `/v1/models` endpoint. Screenshot-Mess does not install models, start
oMLX, or change its configuration.

**Without a model server, use Apple OCR alone:**

```sh
nix develop -c just run --ocr-only
```

This also renames files immediately, using a short readable line from each
screenshot as its title.

To check the development toolchain and Apple OCR:

```sh
nix develop -c just doctor
nix develop -c just run doctor
```

To preview first, insert `plan` before the directory, keeping the same options:

```sh
nix develop -c just run plan
```

`plan` prints JSON and does **not** rename files, write metadata, or use the cache.
Run the normal command without `plan` to apply names. There is no separate command
to apply a saved plan.

### What happens during a run

1. Scan top-level PNG/JPEG files and verify their identity and contents.
2. Load cached analysis or run Apple OCR and the local model; `--ocr-only` uses OCR alone.
3. Attach searchable text while preserving existing comments.
4. Record rename intent, then rename each image with a usable title immediately.
5. Request Spotlight indexing and print a summary and recovery-record location.

Progress appears on stderr, including elapsed seconds, proposed titles and names,
and a heartbeat during long operations. `--quiet` hides progress. A heartbeat
indicates that processing is still pending; it is not an estimate of completion.
`scan` and `plan` keep JSON on stdout, so it can be redirected independently.

Names use `YYYY-MM-DD_HH-mm-ss_title_SM-renamed.ext`. Collisions add a sequence
before the marker, such as `_002_SM-renamed.png`; existing files are never
overwritten. Duplicate images are kept. Dates use ISO style and a 24-hour clock.

Capture time comes from a recognized screenshot filename, then file creation
time, then modification time. The time zone defaults to your system setting;
`--time-zone` controls interpretation of filename times and output formatting.
Failed or unusable titles produce timestamp-only fallback proposals in a preview,
but the organizer leaves those filenames unchanged for retry.

### Search existing screenshots without renaming them

The `metadata` command processes **all eligible images, including `_SM-renamed`
files**, while keeping their filenames:

```sh
nix develop -c just run metadata
```

Pass `--ocr-only` to use Apple OCR alone. Images processed before caching was
introduced need one analysis run; subsequent runs reuse the results.

The title and OCR text are stored in `kMDItemFinderComment`. Existing comments
remain intact, and later runs replace only the tool's unchanged contribution.
Image bytes and embedded metadata are not rewritten. Metadata errors are reported
and do not prevent an otherwise safe rename. Use `--no-metadata` on the organizer
to rename without writing comments.

After Spotlight finishes indexing, search for words from the image in Finder or
use its **Spotlight comment** search criterion. Verify an individual image with:

```sh
nix develop -c just run metadata-check "/path/to/screenshot.png"
```

This checks both the current indexed comment and whether Spotlight returns the
file. If it is not confirmed, allow indexing to finish and retry. Rerunning
`metadata` also requests indexing, even when comments are unchanged. Spotlight
must be enabled for the location; temporary or excluded folders may not be indexed.

### Cache and local data

| Location | Contents | Purpose |
| --- | --- | --- |
| `~/Library/Caches/screenshot-mess/analysis.sqlite3` | OCR text and usable model results | Avoid repeated analysis; disposable |
| `<image-folder>/.screenshot-mess/<run-id>/` | Original names, file identities/hashes, rename intents | Recovery and undo; keep these records |
| Image extended attributes | Search comment and the tool's contribution marker | Spotlight search and safe comment updates |

The SQLite cache contains no image copies or API keys. It is local to your Mac,
outside cloud-synced image folders. Keys account for image content, OCR settings
and OS version, model/endpoint, prompt, and inference settings. Renaming does not
invalidate cached results. Failed OCR and unusable titles are retried, and cache
errors fall back to normal analysis.

Use `--refresh-cache` to recompute results, especially after replacing model weights
under the same ID. Use `--no-cache` to disable cache reads and writes. An alternative
`--cache-directory` should be on local storage, not a network or cloud-synced folder.
The cache contains screenshot text and has no automatic expiry; it can be removed
while the tool is stopped. Keep the separate rename records if you need undo.

### Recovery and undo

Use the exact run-directory path printed by the organizer:

```sh
nix develop -c just run resume "/path/to/screenshots/.screenshot-mess/RUN-ID"
nix develop -c just run undo "/path/to/screenshots/.screenshot-mess/RUN-ID"
```

`resume` reconciles recorded renames without rerunning inference. Run the normal
organizer afterward to process remaining unmarked images. `undo` restores original
filenames; it retains search comments and the cache. Repeated recovery/undo is safe,
and resuming a partially completed undo continues undoing.

Renames are atomic, exclusive, and on the same filesystem. Source identity and
hash are checked, intent is synced before renaming, and the destination is checked
afterward. The tool does not copy-and-delete screenshots or create image backups.
Changed files or occupied names cause a conflict instead of an overwrite. Inspect
the files and run record when a conflict occurs. One organizer or metadata run
can operate on a folder at a time.

## Command reference

All examples use `nix develop -c just run`. Inside an interactive `nix develop`
shell, shorten that prefix to `just run`. Add `--help` after any command for its
complete options.

| Command | Behavior |
| --- | --- |
| `DIRECTORY` or `organize DIRECTORY` | Analyze, cache, write search comments, and immediately rename |
| `plan DIRECTORY` | Read-only JSON filename preview; no cache or metadata writes |
| `scan DIRECTORY` | Read-only JSON inventory with skip reasons |
| `ocr IMAGE` | Print Apple OCR text; no renaming or metadata writes |
| `metadata DIRECTORY` | Analyze/cache and write comments, including marked files; no renames |
| `metadata-check IMAGE` | Verify current metadata in Spotlight and an actual search result |
| `resume RUN-DIRECTORY` | Reconcile recorded operations after an interruption |
| `undo RUN-DIRECTORY` | Restore original filenames without overwriting |
| `doctor` | Check Apple Vision, naming defaults, and supported OCR languages |

Directory arguments default to `~/Documents`; `resume` and `undo` still require
their run-directory path.

Common organizer, preview, and metadata options:

| Option | Effect |
| --- | --- |
| `--model ID` | Override the default oMLX model (`mlx-community--Qwen4-35B-A3B-oQ4e-mtp`) |
| `--ocr-only` | Apple OCR titles only; no oMLX server. Conflicts with `--model` |
| `--omlx-url URL` | API base URL; default `http://127.0.0.1:8000/v1` |
| `--api-key-file PATH` | Read authentication from a file; alternatively set `SCREENSHOT_MESS_OMLX_API_KEY`, or `~/.config/opencode/omlx-api-key` is used when present |
| `--timeout SECONDS` | Per-model-request limit; default `120`, including model loading |
| `--language CODE` | Select OCR language; repeat for multiple languages |
| `--time-zone ZONE` | Interpret/format capture time; default system time zone |
| `--include-renamed` | Reprocess marked files in organize/plan/scan; metadata already includes them |
| `--quiet` | Hide progress messages |

Only numeric loopback HTTP inference endpoints are accepted; redirects and proxies
are disabled. Each model request receives a JPEG preview up to 1536 pixels on its
longest edge and up to 12,000 OCR characters. The prompt prioritizes the main visual
content and uses OCR as supporting evidence. Model output supplies a title, never
a path or capture timestamp.

Standalone OCR supports JSON and confidence filtering:

```sh
nix develop -c just run ocr "/path/to/screenshot.png" \
  --language de-DE --language en-US --minimum-confidence 0.5 --json
```

Without explicit languages, OCR uses automatic language detection. Blank images
successfully produce empty text.

## Development

### Setup and checks

From the checkout, enter the pinned development environment:

```sh
nix develop
just doctor
just check
```

`just doctor` checks the host toolchain and ExifTool; `just run doctor` checks the
application's Apple Vision support and naming defaults. No running oMLX server is
needed for the test suite. Tests use generated images and injected model
responses, never personal screenshots.

| Command | Purpose |
| --- | --- |
| `just build` | Build with compiler warnings treated as errors |
| `just run --help` | Build/run the CLI during development |
| `just fmt` | Format Swift and Nix sources |
| `just lint` | Check formatting, SwiftLint, Statix, deadnix, and ShellCheck |
| `just test` | Swift tests with coverage and compiler warnings as errors |
| `just smoke` | Build and exercise CLI help, diagnostics, and error paths |
| `just check` | Toolchain checks, lint, tests, build, and CLI smoke checks |
| `just resolve` | Intentionally update Swift dependency resolution |
| `nix flake check` | Nix-only formatting/lint checks; does not run Swift tests |

Run `just fmt` and `just check` before committing changes. Keep `Package.resolved`
and `flake.lock` tracked. Normal builds enforce the resolved Swift dependencies.

Nix pins `just`, SwiftLint, modern `nixfmt`, Statix, deadnix, ShellCheck, treefmt,
and ExifTool. The wrapper in `scripts/apple-toolchain` selects Apple's Swift/SDK,
formatter, and SourceKit. Swift 6 language mode enables strict concurrency.
The host toolchain is not pinned by Nix, so the application build is not hermetic.

### Project layout

| Path | Responsibility |
| --- | --- |
| `Sources/ScreenshotCore/` | Data types, timestamp rules, safe naming, collision planning |
| `Sources/ScreenshotInfrastructure/` | Discovery, Apple OCR, oMLX, SQLite, metadata, safe rename/recovery |
| `Sources/ScreenshotCLI/` | Argument parsing, progress, and command workflows |
| `Tests/` | Core, infrastructure, concurrency, and filesystem failure tests |
| `scripts/` | Apple toolchain wrapper and CLI smoke checks |
| `flake.nix`, `treefmt.nix`, `justfile` | Development dependencies and repeatable commands |
| `docs/` | Detailed development guidance and architecture |

Keep filesystem/model adapters out of the core policy layer. When changing naming
or metadata, test unchanged image bytes, collision handling, and recovery behavior.
When changing analysis settings, update cache identity as needed. Keep credentials
and personal screenshot fixtures out of source control.

Real Spotlight indexing and real oMLX inference are separate integration checks.
Use synthetic fixtures in an indexed folder; sandboxed Spotlight queries and
temporary directories may not reflect normal Finder behavior. Do not change
system indexing settings to make tests pass.

`nix build .#runtime-tools` currently packages ExifTool only, not the application.
SQLite and Apple frameworks come from macOS; oMLX remains an external service
that this repository neither installs nor starts. See
[development details](docs/development.md) for toolchain troubleshooting
and test strategy, and [architecture](docs/architecture.md) for persistence and
safety design.

## Limitations

- Top-level PNG/JPEG files only; no recursive scan, folder watching, or GUI yet.
- The selected directory may be a symlink, including Documents linked to OneDrive.
  Individual symlinked images, hidden files, corrupt images, files over 100 MiB,
  and files modified within the last two seconds are skipped with a reason.
- Timestamp parsing supports 24-hour English macOS screenshot names, duplicate
  suffixes such as `(2)`, and Screenshot-Mess names. Other formats use filesystem
  timestamps. Embedded capture dates are not read yet.
- Search comments are macOS extended attributes, not embedded XMP/EXIF. Cloud
  providers and exports may not preserve them. Files must be locally available,
  and Spotlight must index their location. Finder's Get Info comment display can
  differ from the indexed attribute; use `metadata-check` to verify search.
- Generated search text is truncated at 32 KiB with a warning; combined comment
  storage is bounded to 60 KiB. Oversized existing comments are left intact.
  Full OCR remains in the cache when successfully cached.
- Generated names can be inaccurate. External editors and cloud clients do not
  participate in the tool's directory lock; detected changes stop unsafe renames.
  Rename journals support recovery, but are not copies of image content.
- Embedded metadata editing and standalone release packaging remain future work.
