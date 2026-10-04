# Architecture

Apple OCR supplies titles without a model. Optional local inference combines OCR
and image evidence. The default CLI immediately applies successful titles;
`plan` retains a read-only preview path.

## Targets

- `ScreenshotCore`: value types and pure policy. No filesystem, database,
  networking, or Apple Vision dependencies.
- `ScreenshotInfrastructure`: adapters for Apple Vision and, later, filesystem
  operations, SQLite, metadata, and local inference. Depends on Core.
- `ScreenshotCLI`: Argument Parser commands and dependency assembly. Depends on
  Core and Infrastructure. A later UI can reuse these libraries.

`RecognizedText` stores the original OCR output. `Enrichment` represents optional
generated interpretation separately. `ScreenshotEnricher` receives values and
image bytes, not writable file handles. `OCRTitleEnricher` is the server-free default.
Model output goes through deterministic filename validation; it never
chooses paths or performs filesystem operations.

`AppleOCR` uses Vision's accurate text recognition on bounded PNG/JPEG snapshots.
It honors image orientation, enables language correction, and returns text lines
with confidence scores. Automatic language detection is the default; callers can
provide supported recognition languages and a minimum confidence. `OCRResult`
converts to `RecognizedText` for the optional enrichment interface. The `ocr` CLI
prints text or JSON and never modifies its input. See
[Apple's text-recognition guide](https://developer.apple.com/documentation/vision/recognizing-text-in-images).

## Implementation order

1. Nix/Swift scaffold, diagnostics, and automated checks.
2. Read-only discovery and deterministic timestamp-based rename planning.
3. Verified original-byte preservation and standalone read-only Apple Vision OCR.
4. Optional oMLX image + OCR filename proposals (moved forward by user request).
5. Safe apply/undo with operation journaling, and OCR caching.
6. Image metadata and verified Finder search.
7. A packaged batch release.
8. Folder watching with reconciliation and a later SwiftUI interface.

The scanner resolves the explicitly selected directory, including symlinks such
as Documents pointing to OneDrive, and records that resolved path in inventories
and plans. Individual symlinked images remain excluded. It reads top-level PNG/JPEG files through no-follow file
descriptors, bounds input size, validates ImageIO decoding, and compares file
identity/size/change times before and after reading. Plans record hashes and
source identities for later revalidation. A scan is not a filesystem lock.

Name allocation is deterministic, reserves all existing directory entries, and
compares names conservatively across case and Unicode normalization. The planner
never assumes another planned rename has freed its source name. Duplicate image
content remains represented by separate records.

GRDB and metadata adapters will be introduced when used. No database, image-content
mutation, folder watcher, or hidden background process exists yet.

## Original-byte archives

This standalone library is reserved for future image-content edits. Normal
rename, recovery, and undo do not create or require image archives.

`VerifiedArchive` is a copy-only infrastructure adapter. Its caller supplies an
existing source directory, archive directory, and scanned image record. It opens
directories and files with no-follow descriptors, revalidates the source identity
and SHA-256, and reserves a fresh UUID directory using exclusive creation. Source
and archive directory ancestors are resolved normally; these must be trusted
locations. The final directory components and file entries cannot be symlinks.

Each entry contains `original` (the image's exact bytes) and `receipt.json`
(versioned source identity, original name, capture timestamp, archive timestamp,
and entry ID). Entries use owner-only permissions. Files use exclusive creation,
never truncation or hard-link backups. Reads remain bounded to 100 MiB by default.
Duplicate images get independent entries; an existing UUID is an error.

The original is fully synced and independently read/hash-checked before writing
the receipt. The receipt and directory entries are synced before success; full
sync failures are errors, not silently downgraded guarantees. This follows
[Apple's exclusive-open semantics](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/open.2.html)
and [full-sync guidance](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/fsync.2.html).

Failures never remove source files or incomplete archive entries. A receipt is
not a completion flag or permission to mutate a source: `verify` re-reads both
receipt and original, validates the schema and entry ID, and checks length/hash.
An interrupted call may leave a valid archive, but future recovery must reverify
it and durably journal the intended mutation. There is no automatic cleanup.

This first archive format preserves image bytes (including embedded metadata)
and scanned identity/capture information. It does not yet preserve extended
attributes, ACLs, Finder tags, or other filesystem metadata. Capturing those and
testing their restoration is required before the metadata-editing release.
Rename/undo preserves the existing inode and its metadata. Restoring filesystem
metadata from archive copies remains outside this byte-archive format.

## Immediate organization and recovery

The default `organize` command holds a per-directory advisory lock, scans once,
and commits each viable title through `RenameSession` before the next model
request. Marked `_SM-renamed` filenames are skipped by default on later runs.
Failed titles leave original names unchanged and can be retried.

Each run lives under `.screenshot-mess/<UUID>`. Its manifest pins the canonical
source directory and filesystem identity. Every operation has a fresh UUID
and an exclusively created JSON intent with the
source identity/hash and destination name. Intent is fully synced before
`renameatx_np(..., RENAME_EXCL)`. This uses Apple's
[exclusive rename capability](https://developer.apple.com/documentation/foundation/urlresourcevalues/volumesupportsexclusiverenaming).
The source is revalidated before rename, and the resulting destination is
verified afterward. Directory changes and the target are synced before success.

Recovery derives completion from which name holds the recorded identity/hash.
Exactly one of source and destination must exist; both or neither are conflicts.
The existing image is verified directly without a backup copy. Version 2 operation
records use an `id`; version 1 records with `archiveID` remain readable, without
requiring their archives. Existing archives are left untouched.
Undo records its intent durably first,
so a later resume continues undo. No automatic rollback or deletion occurs when
a run stops. Partial or malformed intent records fail closed. Tests simulate
interruptions and I/O errors; this is not hardware power-loss testing.

The advisory lock coordinates this tool, not OneDrive or external editors.
macOS does not offer a compare-inode-and-rename primitive: a concurrent source
replacement in the final syscall window is detected by post-rename verification.
The tool stops for manual inspection. Exclusive rename retains image bytes and
inode metadata in place; no duplicate image is created.

## File-safety contract

- Never delete screenshots, including duplicates.
- Never overwrite an unrelated destination while renaming or undoing a rename.
- Keep a verified original before any embedded metadata/image-content edit.
- Use same-filesystem atomic no-overwrite renames, not copy-then-delete.
- Retain capture timestamps and deterministic collision suffixes in naming.
- Use ISO-style dates and 24-hour times; never generate US-style dates or AM/PM.
- Record pending mutations durably and reconcile interrupted operations.
- Revalidate file identity before applying a previously generated plan.
- Treat uncertain recovery states as conflicts; leave files intact.

Fault-injection tests for full disks, permissions, concurrent destinations, and
interruption at each operation boundary are required before mutation commands
ship. A same-disk archive is not a substitute for an independent backup.

## Optional oMLX naming

`OMLXEnricher` implements `ScreenshotEnricher` through oMLX's local
[`/v1/chat/completions` API](https://github.com/jundot/omlx/blob/main/omlx/api/openai_models.py).
It uses Foundation URLSession, without a new SDK or inference runtime dependency.
Only numeric loopback HTTP endpoints are accepted, with no redirects, proxies,
cookies, or persistent client cache. Requests have a configurable resource timeout
and responses are limited to 64 KiB. API keys are supplied explicitly from a file
or environment variable; the client never modifies the server configuration.

`EnrichedPlanner` revalidates scanned identity and SHA-256 using bounded no-follow
reads. Apple OCR and the model preview use the same bytes. The oriented JPEG
preview is re-encoded without copying source metadata. Inference is sequential,
overlapped with one detached OCR preparation task for the next image. There is
no unbounded task queue and at most two prepared images. Per-image progress is
thread-safe and includes the title and full timestamped destination. Requests run
with thinking disabled in the request and a 128-token output budget. A complete
JSON title is required; truncated, malformed, multiline, or path-like output is
rejected. All accepted titles still pass through `NamingPolicy`.

Failures are recorded as per-image `warnings` alongside timestamp fallback
proposals. Errors do not echo response bodies, OCR content, or keys. A failed
Apple OCR request can still produce a title from image evidence. Plans remain
snapshots: `RenameSession` revalidates sources before acting. Model output quality
is not guaranteed; failed titles are not automatically applied or marked complete.
