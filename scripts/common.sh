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

# Signing releases: see setup-signing.sh.
RELEASE_IDENTITY="Vertical Dock"
SIGN_KEYCHAIN="$HOME/Library/Keychains/verticaldock-signing.keychain-db"
KEYCHAIN_ITEM="verticaldock-signing"
UPDATE_KEY="verticaldock"
SPARKLE_VERSION="2.11.1"
SPARKLE_SHA="d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98"

# Sparkle's own tools, fetched once and checked. Prints the folder they're in.
sparkle_tools() {
    local dir="$HOME/Library/Caches/VerticalDockTools/sparkle-$SPARKLE_VERSION"
    if [[ ! -x "$dir/bin/sign_update" ]]; then
        rm -rf "$dir"; mkdir -p "$dir"
        curl -fsSL -o "$dir/sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
        echo "$SPARKLE_SHA  $dir/sparkle.tar.xz" | shasum -a 256 -c - >/dev/null || { rm -rf "$dir"; echo "Sparkle's download doesn't match its checksum." >&2; return 1; }
        tar xf "$dir/sparkle.tar.xz" -C "$dir" ./bin 2>/dev/null || tar xf "$dir/sparkle.tar.xz" -C "$dir" bin
        rm "$dir/sparkle.tar.xz"
    fi
    echo "$dir/bin"
}
