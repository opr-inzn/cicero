#!/bin/bash
# Builds an Apple silicon, Developer ID–signed, notarized and stapled build/Cicero-<version>.dmg.
#   ./scripts/release.sh          release the version in Resources/Info.plist
#   ./scripts/release.sh 1.1      set the version first, and the build: the UTC date and time (20261210.1832), or a nightly's own
#   DSYM_ARCHIVE                  where each build's debug symbols are kept for scripts/symbolicate.py, outside the checkout,
#                                 which the release runner cleans (default ~/Library/Application Support/Cicero Releases/dSYMs)
#
# One-time setup on the Mac that releases:
#   1. A "Developer ID Application" certificate in the login keychain (Xcode → Settings → Accounts →
#      Manage Certificates, or developer.apple.com). Allow codesign to use its key ("Always Allow").
#   2. Notarization credentials stored for notarytool in the login keychain, using an app-specific password from
#      account.apple.com (the team ID is in parentheses at the end of the certificate's name):
#        xcrun notarytool store-credentials cicero-notary --apple-id <Apple ID> --team-id <team ID> \
#          --keychain ~/Library/Keychains/login.keychain-db
#   3. The EdDSA key that signs updates (SUPublicEDKey is its public half) in the login keychain, under
#      the account "cicero", for publish.sh. To bring it from a backup after `swift package resolve`:
#        .build/artifacts/sparkle/Sparkle/bin/generate_keys --account cicero -f <file>
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-cicero-notary}"
# Without --keychain, notarytool can't read its profile while the screen is locked, so the nightly would fail at night.
NOTARY_KEYCHAIN="${NOTARY_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
if [[ -z "$IDENTITY" ]]; then
    echo "No \"Developer ID Application\" certificate in the keychain. See the setup notes at the top of this script." >&2
    exit 1
fi
if ! xcrun notarytool history --keychain-profile "$PROFILE" --keychain "$NOTARY_KEYCHAIN" >/dev/null 2>&1; then
    TEAM_ID=$(sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p' <<<"$IDENTITY")
    echo "No notarytool credentials named \"$PROFILE\" in $NOTARY_KEYCHAIN (or notarytool couldn't reach Apple). To store them, with an" >&2
    echo "app-specific password from account.apple.com, run:" >&2
    echo "  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id ${TEAM_ID:-<team ID>} --keychain $NOTARY_KEYCHAIN" >&2
    exit 1
fi

if [[ $# -ge 1 ]]; then
    plutil -replace CFBundleShortVersionString -string "$1" Resources/Info.plist
    if [[ "$1" =~ -nightly\.([0-9]{8}\.[0-9]{4})$ ]]; then
        BUILD="${BASH_REMATCH[1]}"
    else
        BUILD=$(date -u +%Y%m%d.%H%M)
    fi
    plutil -replace CFBundleVersion -string "$BUILD" Resources/Info.plist
fi
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
./scripts/check-version.sh
grep -qx "## $VERSION" CHANGELOG.md || { echo "Add a \"## $VERSION\" section to CHANGELOG.md first: What's New shows it." >&2; exit 1; }
./scripts/make-version-history.sh
SOURCE=
if [[ ! "$VERSION" =~ -nightly\.[0-9.]+$ ]]; then SOURCE=$(./scripts/release-check.sh source); fi
echo "Releasing Cicero $VERSION, signed by $IDENTITY"

notarize() {
    local out try id="" uploaded=""
    local login=(--keychain-profile "$PROFILE" --keychain "$NOTARY_KEYCHAIN")
    for try in 1 2 3 4 5; do
        if [[ -n "$uploaded" ]]; then
            out=$(xcrun notarytool wait "$id" "${login[@]}" --timeout 5m 2>&1) || true
        else
            out=$(xcrun notarytool submit "$1" "${login[@]}" --wait --timeout 5m 2>&1) || true
            id=$(sed -n 's/^ *id: //p' <<<"$out" | head -1)
            # notarytool prints the id before the upload, and an id whose upload failed never gets a result.
            if grep -q "Successfully uploaded file" <<<"$out"; then uploaded=1; fi
        fi
        echo "$out"
        if grep -q "status: Accepted" <<<"$out"; then return; fi
        if grep -Eq "status: (Invalid|Rejected)" <<<"$out"; then break; fi
        if [[ $try -lt 5 ]]; then
            echo "No result from Apple's notary service (try $try of 5). Trying again in $((try * 30)) seconds." >&2
            sleep $((try * 30))
        fi
    done
    if [[ -n "$id" ]]; then xcrun notarytool log "$id" "${login[@]}" || true; fi
    echo "Notarization of $1 failed." >&2
    exit 1
}

SIGN_IDENTITY="$IDENTITY" ./scripts/build-app.sh
if [[ -n "$SOURCE" && "$(./scripts/release-check.sh source)" != "$SOURCE" ]]; then
    echo "The code changed during the build. Run this again." >&2
    exit 1
fi
SYMBOLS="$VERSION-$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)"
ARCHIVE="${DSYM_ARCHIVE:-$HOME/Library/Application Support/Cicero Releases/dSYMs}"
mkdir -p "$ARCHIVE"
rm -rf "${ARCHIVE:?}/$SYMBOLS"
ditto "build/dSYMs/$SYMBOLS" "$ARCHIVE/$SYMBOLS"

# Notarize and staple the app itself, so it also opens offline once copied out of the DMG.
ZIP_DIR=$(mktemp -d)
trap 'rm -rf "${ZIP_DIR:?}"' EXIT
ZIP="$ZIP_DIR/Cicero.zip"
ditto -c -k --keepParent build/Cicero.app "$ZIP"
notarize "$ZIP"
xcrun stapler staple build/Cicero.app

./scripts/make-dmg.sh --no-build
DMG="build/Cicero-$VERSION.dmg"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

spctl --assess --type execute --verbose build/Cicero.app
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
if [[ -n "$SOURCE" ]]; then ./scripts/release-check.sh built "$DMG" "$SOURCE"; fi
echo "Ready: $DMG — commit and push, then run ./scripts/publish.sh"
