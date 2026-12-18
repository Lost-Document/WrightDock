# Shared by the other scripts: where SwiftPM keeps its files.
# Build products live outside the project (inside it, a synced or watched
# folder can lock SwiftPM's build database and fail the build), and SwiftPM's
# own caches stay in .cache/ so a build never needs anything outside these two.
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.cache/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.cache/swift"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"
SCRATCH="$HOME/Library/Caches/VerticalDockBuild-v2"
FLAGS=(--disable-sandbox --scratch-path "$SCRATCH" --cache-path "$PWD/.cache/swiftpm" --config-path "$PWD/.cache/config" --security-path "$PWD/.cache/security")
