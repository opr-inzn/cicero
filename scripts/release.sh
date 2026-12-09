#!/bin/bash
# Builds an Apple silicon, Developer ID–signed, notarized and stapled build/Cicero-<version>.dmg.
#   ./scripts/release.sh          release the version in Resources/Info.plist
#   ./scripts/release.sh 1.1      set the version (and bump the build number) first
#
# One-time setup on the Mac that releases:
#   1. A "Developer ID Application" certificate in the login keychain (Xcode → Settings → Accounts →
#      Manage Certificates, or developer.apple.com). Allow codesign to use its key ("Always Allow").
#   2. Notarization credentials stored for notarytool, using an app-specific password from
#      account.apple.com (the team ID is in parentheses at the end of the certificate's name):
#        xcrun notarytool store-credentials cicero-notary --apple-id <Apple ID> --team-id <team ID>
#   3. The EdDSA key that signs updates (SUPublicEDKey is its public half) in the login keychain, under
#      the account "cicero", for publish.sh. To bring it from a backup after `swift package resolve`:
#        .build/artifacts/sparkle/Sparkle/bin/generate_keys --account cicero -f <file>
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-cicero-notary}"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
if [[ -z "$IDENTITY" ]]; then
    echo "No \"Developer ID Application\" certificate in the keychain. See the setup notes at the top of this script." >&2
    exit 1
fi
if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    TEAM_ID=$(sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p' <<<"$IDENTITY")
    echo "No notarytool credentials named \"$PROFILE\" (or notarytool couldn't reach Apple). To store them, with an" >&2
    echo "app-specific password from account.apple.com, run:" >&2
    echo "  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id ${TEAM_ID:-<team ID>}" >&2
    exit 1
fi

if [[ $# -ge 1 ]]; then
    CURRENT_VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
    CURRENT_BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)
    plutil -replace CFBundleShortVersionString -string "$1" Resources/Info.plist
    BASE="${CURRENT_BUILD%%.*}"
    if [[ "$1" =~ -nightly\.([0-9]+)$ ]]; then
        NIGHTLY_NUM="${BASH_REMATCH[1]}"
        BASE_VER="${1%%-nightly.*}"
        STABLE_VER="${CURRENT_VERSION%%-nightly.*}"
        FEED=${CICERO_FEED_URL:-https://github.com/opr-inzn/cicero/releases/latest/download/appcast.xml}
        if FEED_TEXT=$(curl -fsSL --max-time 30 "$FEED" 2>/dev/null); then
            STABLE_ITEM=$(awk '/<item>/{b=""} {b=b $0} /<\/item>/{if (b !~ /<sparkle:channel>/) print b}' <<<"$FEED_TEXT")
            STABLE=$(sed -n 's|.*<sparkle:version>\([0-9.]*\)</sparkle:version>.*|\1|p' <<<"$STABLE_ITEM" | sort -V | tail -1)
            FEED_STABLE_VER=$(sed -n 's|.*<sparkle:shortVersionString>\([^<]*\)</sparkle:shortVersionString>.*|\1|p' <<<"$STABLE_ITEM" | tail -1)
            [[ -n "$STABLE" ]] && BASE="$STABLE"
            [[ -n "$FEED_STABLE_VER" ]] && STABLE_VER="$FEED_STABLE_VER"
        fi
        if [[ -n "$STABLE_VER" && "$BASE_VER" == "$STABLE_VER" ]]; then
            BUILD="$BASE.0.$NIGHTLY_NUM"
        else
            BUILD="$BASE.$NIGHTLY_NUM"
        fi
    else
        BUILD=$(( BASE + 1 ))
    fi
    plutil -replace CFBundleVersion -string "$BUILD" Resources/Info.plist
fi
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
./scripts/check-version.sh
grep -qx "## $VERSION" CHANGELOG.md || { echo "Add a \"## $VERSION\" section to CHANGELOG.md first: What's New shows it." >&2; exit 1; }
./scripts/make-version-history.sh
echo "Releasing Cicero $VERSION, signed by $IDENTITY"

notarize() {
    local out id
    out=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait 2>&1) || true
    echo "$out"
    if ! grep -q "status: Accepted" <<<"$out"; then
        id=$(sed -n 's/^ *id: //p' <<<"$out" | head -1)
        [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$PROFILE"
        echo "Notarization of $1 failed." >&2
        exit 1
    fi
}

SIGN_IDENTITY="$IDENTITY" ./scripts/build-app.sh

# Notarize and staple the app itself, so it also opens offline once copied out of the DMG.
ZIP="$(mktemp -d)/Cicero.zip"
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
echo "Ready: $DMG — commit and push, then run ./scripts/publish.sh"
