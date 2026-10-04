# Screenshot-Mess

A local macOS tool for organizing screenshots that accumulate under timestamped
filenames. The goal is to extract text with Apple Vision, produce useful names,
and make screenshots searchable through image metadata and Finder.

Screenshot preservation comes first: no deletion, no overwriting other files,
timestamp fallbacks, and recoverable renaming. Local vision-model enrichment
through an existing oMLX service will be optional and added after the OCR-only
workflow works.

## Current status

Development scaffold only. The CLI provides read-only Apple Vision diagnostics;
it does not yet scan, OCR, rename, or modify screenshots.

## Getting started

Requires Apple Silicon macOS 15+, Nix, and Apple Swift 6+/SDK 15+ from Command
Line Tools or Xcode.

```sh
nix develop
just check
just run doctor
```

Nix pins development tools and runtime dependencies locally to this project.
Apple's Swift toolchain remains an explicit host prerequisite. No system Nix
configuration changes are required.

See [development instructions](docs/development.md) for command details and
[architecture](docs/architecture.md) for implementation order and safety rules.
