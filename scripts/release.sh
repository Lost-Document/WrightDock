#!/bin/bash
# Makes a release and puts it out. Everybody's copy then finds it by itself.
#
#   1. Write what's new in CHANGELOG.md, under "## Unreleased".
#   2. scripts/release.sh 2.1.0
#
# It checks the rules, builds for Apple silicon and Intel, signs, packs a disk
# image, signs the update feed, commits the version, tags it, pushes, and
# publishes on GitHub. Nothing leaves this Mac until everything before it
# worked.
#
#   --dry-run   stops before the commit and leaves the files in dist/release
#
# With an Apple Developer ID, name it in VERTICALDOCK_SIGNING_IDENTITY and a
# notarytool keychain profile in VERTICALDOCK_NOTARY_PROFILE, and the image is
# notarized too.
set -euo pipefail
source "$(dirname "$0")/common.sh"

VERSION="${1:-}"; DRY=""; [[ "${2:-}" == "--dry-run" ]] && DRY=1
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Usage: scripts/release.sh 2.1.0 [--dry-run]"; exit 1; }
REPO="Lost-Document/VerticalDock"
PLIST="Resources/Info.plist"
OUT="$PWD/dist/release"
stop() { echo "$1"; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }

# What's under Unreleased, up to the next version.
NOTES="$(awk '/^## /{on = ($0 == "## Unreleased"); next} on' CHANGELOG.md)"
[[ -n "${NOTES//[[:space:]]/}" ]] || stop "CHANGELOG.md has nothing under \"## Unreleased\"."
if [[ -z "$DRY" ]]; then
    [[ "$(git branch --show-current)" == "main" ]] || stop "Releases are made from main."
    [[ -z "$(git status --porcelain)" ]] || stop "There are uncommitted changes."
    git fetch -q origin main --tags
    git merge-base --is-ancestor origin/main HEAD || stop "GitHub's main has commits this one doesn't. Pull first."
    git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null && stop "v$VERSION is already out."
    [[ "$(gh repo view "$REPO" --json visibility -q .visibility)" == "PUBLIC" ]] || stop "The repository is private, so nobody could download this. To open it:
  gh repo edit $REPO --visibility public --accept-visibility-change-consequences"
fi

BEFORE="$(cat "$PLIST")" LOG="$(cat CHANGELOG.md)"
KEY="$(mktemp -d)"
undo() { rm -rf "$KEY"; [[ -n "${DONE:-}" ]] || { printf '%s\n' "$BEFORE" > "$PLIST"; printf '%s\n' "$LOG" > CHANGELOG.md; }; }
trap undo EXIT
# Updates are told apart by the build number, so it only ever goes up.
BUILD=$(( $(plist "Print :CFBundleVersion") + 1 ))
plist "Set :CFBundleShortVersionString $VERSION"; plist "Set :CFBundleVersion $BUILD"
LC_ALL=C sed -i '' "s/^## Unreleased\$/## $VERSION - $(date +%Y-%m-%d)/" CHANGELOG.md

./scripts/test.sh
./scripts/build.sh --release

rm -rf "$OUT"; mkdir -p "$OUT/image"
ditto dist/VerticalDock.app "$OUT/image/VerticalDock.app"
ln -s /Applications "$OUT/image/Applications"
hdiutil create -quiet -volname "Vertical Dock" -srcfolder "$OUT/image" -format UDZO -ov "$OUT/VerticalDock.dmg"
rm -rf "$OUT/image"
if [[ -n "${VERTICALDOCK_NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$OUT/VerticalDock.dmg" --keychain-profile "$VERTICALDOCK_NOTARY_PROFILE" --wait
    xcrun stapler staple "$OUT/VerticalDock.dmg"
fi

# The feed every copy reads: this version, its notes, and signatures.
# The key is written out for a moment because only the tool that made it may read it unasked.
printf '%s\n' "$NOTES" > "$OUT/VerticalDock.md"
TOOLS="$(sparkle_tools)"
(umask 077; "$TOOLS/generate_keys" --account "$UPDATE_KEY" -x "$KEY/key" >/dev/null)
"$TOOLS/generate_appcast" --ed-key-file "$KEY/key" --embed-release-notes --maximum-deltas 0 \
    --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" \
    --link "https://github.com/$REPO" "$OUT"
rm -rf "$KEY"
grep -q "edSignature" "$OUT/appcast.xml" || stop "The feed came out unsigned."
echo "Ready: $OUT (version $VERSION, build $BUILD)"
[[ -n "$DRY" ]] && exit 0

DONE=1
git commit -qm "Version $VERSION" -- "$PLIST" CHANGELOG.md
git tag "v$VERSION"
git push -q --atomic origin main "v$VERSION"
gh release create "v$VERSION" -R "$REPO" --title "Vertical Dock $VERSION" --notes-file "$OUT/VerticalDock.md" \
    "$OUT/VerticalDock.dmg" "$OUT/appcast.xml"
echo "Out: https://github.com/$REPO/releases/tag/v$VERSION"
