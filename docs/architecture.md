# Architecture

The first release will work with Apple OCR alone. Model inference is optional
and comes after safe image handling, metadata, and Finder search.

## Targets

- `ScreenshotCore`: value types and pure policy. No filesystem, database,
  networking, or Apple Vision dependencies.
- `ScreenshotInfrastructure`: adapters for Apple Vision and, later, filesystem
  operations, SQLite, metadata, and local inference. Depends on Core.
- `ScreenshotCLI`: Argument Parser commands and dependency assembly. Depends on
  Core and Infrastructure. A later UI can reuse these libraries.

`RecognizedText` stores the original OCR output. `Enrichment` represents optional
generated interpretation separately. `ScreenshotEnricher` receives values and
image bytes, not writable file handles. `NoEnrichment` is the initial default.
Future model output must go through deterministic filename validation; it never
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
4. OCR-based naming, safe apply/undo with operation journaling, and OCR caching.
5. Image metadata and verified Finder search.
6. A packaged OCR-only batch release.
7. Optional oMLX enrichment using the existing localhost service.
8. Folder watching with reconciliation and a later SwiftUI interface.

The current scanner reads top-level PNG/JPEG files through no-follow file
descriptors, bounds input size, validates ImageIO decoding, and compares file
identity/size/change times before and after reading. Plans record hashes and
source identities for later revalidation. A scan is not a filesystem lock.

Name allocation is deterministic, reserves all existing directory entries, and
compares names conservatively across case and Unicode normalization. The planner
never assumes another planned rename has freed its source name. Duplicate image
content remains represented by separate records.

GRDB and metadata adapters will be introduced when used. No database, inference
client, image mutation, folder watcher, or hidden background process exists yet.

## Original-byte archives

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
Apply/undo, durable operation journals, and crash reconciliation remain pending.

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
