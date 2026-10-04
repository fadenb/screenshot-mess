# Development

## Requirements and reproducibility boundary

The initial supported development platform is Apple Silicon macOS 15 or newer.
Install Nix and Apple Command Line Tools or Xcode providing Swift 6+ and SDK 15+.
`scripts/apple-toolchain check` reports the selected toolchain explicitly.

The project flake does not import or modify any system Nix configuration. Nix
pins auxiliary tools and ExifTool through `flake.lock`. The inspected Nixpkgs
Swift/SDK combination was too old for this project, so Apple Swift, Vision,
Swift Testing, and the bundled `swift-format` are host prerequisites. Compiler
commands go through `/usr/bin/xcrun`; entering the shell does not select an old
Nix compiler. `DEVELOPER_DIR` can explicitly select an installed Xcode.
The wrapper also sets SwiftLint's documented `XCODE_DEFAULT_TOOLCHAIN_OVERRIDE`
to the selected compiler's root so SourceKit comes from that same toolchain.
For toolchains that contain `host/plugins/testing/libTestingMacros.dylib`, test
commands explicitly supply that plugin directory. This fixes missing Swift
Testing macros observed on incremental Swift 6.4 Command Line Tools builds.

This is not yet a hermetic Nix build of the application. CI uses a macOS 26
runner; Apple's toolchain and runner image may receive updates. Record toolchain
versions when investigating differing formatter/compiler results. A fully
pinned compatible compiler/SDK is a prerequisite for claiming reproducible app
packaging, not something hidden by a wrapper around a host build.

## Commands

```sh
nix develop
just doctor
just check
just run doctor
```

- `just fmt`: Nix formatting through treefmt, then Apple swift-format.
- `just lint`: formatting validation, Statix, deadnix, ShellCheck, SwiftLint.
- `just test`: Swift Testing with coverage and compiler warnings as errors.
- `just smoke`: build and exercise the executable's help, doctor, and error path.
- `just check`: all of the above checks, including host prerequisites.
- `nix fmt`: Nix-only formatting (can run without the host Swift toolchain).
- `nix flake check`: pure Nix formatting/lint checks, not the host Swift tests.

`Package.resolved` and `flake.lock` are tracked. Normal builds use
`--force-resolved-versions`; use `just resolve` only for deliberate dependency
changes. Nix and SwiftPM may download dependencies on the first build. Tests and
diagnostics themselves do not use a network service or personal screenshots.

The formatter is modern `pkgs.nixfmt`, not archived `nixpkgs-fmt` or the deprecated
`nixfmt-rfc-style` alias. SwiftLint has an explicit complementary rule list;
swift-format owns layout. Swift 6 language mode enables strict concurrency.
Both Swift tools must support the selected compiler's syntax.

## Runtime dependencies

```sh
nix build .#runtime-tools
./result/bin/exiftool -ver
```

This builds the pinned ExifTool environment only. The application runtime
package will follow the OCR-only pipeline. It must capture its external tool
paths explicitly rather than depend on incidental Homebrew/PATH installations.
oMLX and model weights remain an optional external service, never downloaded or
started by this development shell.

## Test strategy

Core tests cover naming, timestamp parsing, collision handling, and optional
enrichment. Infrastructure tests generate tiny PNGs in disposable directories
to verify discovery, preservation, symlink exclusion, limits, and corrupt-file
handling. CLI smoke tests validate JSON output and argument failures.

Archive tests verify byte-identical independent copies and receipts, stale-source
rejection, exclusive destinations, symlink rejection, bounds, corrupt archives,
short/interrupted writes, injected disk-full/permission/I/O errors, sync failure,
and interruption checkpoints. Fixtures are synthetic and disposable. These tests
exercise error handling, not actual hardware power-loss behavior. Unsupported
full-sync storage fails closed; do not replace it with a silent fsync fallback.

Apple OCR tests render text-bearing PNG/JPEG fixtures with CoreText and exercise
real Vision recognition, automatic language detection, blank images, input
validation, and source-byte preservation. They assert recognizable text without
depending on exact confidence scores, which can change with macOS models. No
personal image belongs in the repository.

Inference tests inject a transport to check request content/authentication, local
endpoint validation, invalid/truncated output, source revalidation, and timestamp
fallback. They require no model server. Pipeline tests synchronize OCR and a fake
model to prove overlap and immediate per-image application before the next model
request. Rename tests cover absence of image backups, identity, repeatable undo/recovery,
interruptions before/after rename, journal write failure, changed sources, locks,
and destinations created in the final syscall window. CLI checks must use generated
fixtures and isolated fake servers, never a user's screenshot folder.

Cache tests verify persistence, invalidation, reuse after rename, and retry of
unusable titles. Metadata tests verify comment round trips, idempotence, existing
comment preservation, limits, unchanged image bytes/identity, and compatibility
with rename/undo. Spotlight indexing and real oMLX inference are explicit integration
checks, separated from deterministic tests. Use a normal indexed fixture folder
for Spotlight checks; temporary directories may be excluded, and sandboxed queries
may incorrectly report the server disabled. Never change system indexing settings.

The Git-ignored `IMPLEMENTATION_PROGRESS.md` is the local working journal. Keep
it updated after changes and verification. Do not put activity logs in commits.

## Tool references

- [Nixfmt](https://github.com/NixOS/nixfmt)
- [treefmt-nix](https://github.com/numtide/treefmt-nix)
- [Swift formatter](https://github.com/swiftlang/swift-format)
- [SwiftLint](https://github.com/realm/SwiftLint)
- [Swift Testing](https://docs.swift.org/latest/documentation/testing/)
- [ExifTool PNG behavior](https://exiftool.sourceforge.net/TagNames/PNG.html)
