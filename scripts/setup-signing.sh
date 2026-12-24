#!/bin/bash
# Once per project, on the Mac that makes releases: the two keys a release is
# signed with. Running it again changes nothing.
#
#   The certificate says the app is the same app after an update, so macOS keeps
#   the Accessibility permission people gave it. It's self-signed: it isn't an
#   Apple Developer ID, so a first download still has to be allowed by hand.
#   It lives in a keychain of its own, whose password is in your login keychain.
#
#   The update key signs every update. The app only installs what it signed.
#
#   scripts/setup-signing.sh --backup <folder>   writes both to files, to keep
#                                                somewhere safe and private
#
# Lose the update key and nobody can be updated any more; lose the certificate
# and everybody has to allow Accessibility again.
set -euo pipefail
source "$(dirname "$0")/common.sh"

secret() { security find-generic-password -s "$KEYCHAIN_ITEM" -w 2>/dev/null; }

if ! secret >/dev/null; then
    [[ -e "$SIGN_KEYCHAIN" ]] && { echo "$SIGN_KEYCHAIN is there, but its password isn't in your login keychain. Nothing changed."; exit 1; }
    security add-generic-password -s "$KEYCHAIN_ITEM" -a "$USER" -l "Vertical Dock release signing" -w "$(openssl rand -hex 24)"
fi
PASS="$(secret)"

if [[ ! -e "$SIGN_KEYCHAIN" ]]; then
    WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT; umask 077
    /usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 9125 -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
        -config <(printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=%s\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' "$RELEASE_IDENTITY") 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$RELEASE_IDENTITY" -out "$WORK/id.p12" -passout "pass:$PASS"
    security create-keychain -p "$PASS" "$SIGN_KEYCHAIN"
    security set-keychain-settings -lut 3600 "$SIGN_KEYCHAIN"
    security import "$WORK/id.p12" -k "$SIGN_KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$PASS" "$SIGN_KEYCHAIN" >/dev/null
    echo "Made the certificate \"$RELEASE_IDENTITY\"."
fi

"$(sparkle_tools)/generate_keys" --account "$UPDATE_KEY" >/dev/null
echo "Public update key: $("$(sparkle_tools)/generate_keys" --account "$UPDATE_KEY" -p)"
echo "(It belongs in Resources/Info.plist, as SUPublicEDKey.)"

if [[ "${1:-}" == "--backup" ]]; then
    TO="${2:?where to?}"; umask 077; mkdir -p "$TO"
    security unlock-keychain -p "$PASS" "$SIGN_KEYCHAIN"
    cp "$SIGN_KEYCHAIN" "$TO/verticaldock-signing.keychain-db"
    printf '%s\n' "$PASS" > "$TO/keychain-password.txt"
    [[ -e "$TO/update-key.txt" ]] || "$(sparkle_tools)/generate_keys" --account "$UPDATE_KEY" -x "$TO/update-key.txt" >/dev/null
    echo "Backed up to $TO. Anyone with these files can sign updates as you: keep them private."
fi
