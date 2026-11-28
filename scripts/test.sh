#!/bin/bash
# Runs the dock's checks (SelfTest.swift). Builds a debug copy and starts it with
# --self-test, which checks the rules in memory and exits: no window opens, and
# your dock file and the macOS Dock are never touched.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.cache/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.cache/swift"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"
FLAGS=(--disable-sandbox -c debug --cache-path "$PWD/.cache/swiftpm" --config-path "$PWD/.cache/config" --security-path "$PWD/.cache/security")
swift build "${FLAGS[@]}" 2>&1 | grep -E "error|warning: " || true
"$(swift build "${FLAGS[@]}" --show-bin-path)/VerticalDock" --self-test
