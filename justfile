set shell := ["bash", "-euo", "pipefail", "-c"]

default:
    @just --list

doctor:
    ./scripts/apple-toolchain check
    exiftool -ver

resolve:
    ./scripts/apple-toolchain swift package resolve

build:
    ./scripts/apple-toolchain swift build --force-resolved-versions -Xswiftc -warnings-as-errors

test:
    ./scripts/apple-toolchain swift test --force-resolved-versions --enable-code-coverage -Xswiftc -warnings-as-errors

fmt:
    treefmt
    ./scripts/apple-toolchain format format --in-place --recursive Sources Tests Package.swift

lint:
    treefmt --fail-on-change
    statix check .
    deadnix --fail .
    shellcheck scripts/apple-toolchain scripts/cli-smoke
    ./scripts/apple-toolchain format lint --strict --recursive Sources Tests Package.swift
    ./scripts/apple-toolchain lint lint --strict --quiet

smoke: build
    ./scripts/cli-smoke

check: doctor lint test smoke

[positional-arguments]
run *args:
    ./scripts/apple-toolchain swift run --force-resolved-versions screenshot-mess "$@"
