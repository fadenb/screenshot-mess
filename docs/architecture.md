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

## Implementation order

1. Nix/Swift scaffold, diagnostics, and automated checks.
2. Read-only discovery and deterministic timestamp-based rename planning.
3. Verified preservation, no-overwrite apply/undo, and crash recovery.
4. Apple Vision OCR, confidence/language configuration, and caching.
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
