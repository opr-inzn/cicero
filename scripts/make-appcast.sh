#!/bin/bash
# Writes build/appcast.xml, the feed Sparkle reads for updates, for build/Cicero-<version>.dmg (made by
# release.sh). The DMG is signed with the EdDSA key whose public half is SUPublicEDKey in Info.plist, and
# that version's section of CHANGELOG.md becomes the release notes. A nightly's notes are its section and the sections of the
# earlier nightlies of its version right below it (nightly.sh writes them), with their headings. publish.sh runs this and uploads the
# feed to the latest stable release, so https://github.com/opr-inzn/cicero/releases/latest/download/appcast.xml
# (SUFeedURL) always describes the latest version.
#
# A nightly (0.14.1-nightly.20261210.1832) goes in Sparkle's "nightly" channel, which only the Nightly track is offered,
# next to the stable item of the published feed, so the Stable track keeps its offer. A stable fix (0.13.1)
# keeps a published nightly of a newer version (0.14.0-nightly.2); the stable version it leads to (0.14.0)
# becomes the feed's only item.
#   ./scripts/make-appcast.sh             the DMG of the version in Resources/Info.plist
#   ./scripts/make-appcast.sh <dmg>       another DMG of that version
#   SPARKLE_KEY_FILE  sign with the private key in this file instead of the keychain's "cicero" account
#   CICERO_SAME_VERSION=1  the release's tag is v<version>-<build> (see check-version.sh)
#   CICERO_FEED_URL   read the published feed from here instead of GitHub (for tests; a file:// URL works)
set -euo pipefail
cd "$(dirname "$0")/.."

plist() { /usr/libexec/PlistBuddy -c "Print $1" Resources/Info.plist; }
VERSION=$(plist CFBundleShortVersionString)
BUILD=$(plist CFBundleVersion)
TAG="v$VERSION"
[[ -z "${CICERO_SAME_VERSION:-}" ]] || TAG="v$VERSION-$BUILD"
# Appcast minimumSystemVersion needs major.minor.patch.
MINIMUM_SYSTEM=$(plist LSMinimumSystemVersion)
[[ "$MINIMUM_SYSTEM" == *.*.* ]] || MINIMUM_SYSTEM="$MINIMUM_SYSTEM.0"
DMG="${1:-build/Cicero-$VERSION.dmg}"
[[ -f "$DMG" ]] || { echo "Missing $DMG — run ./scripts/release.sh first." >&2; exit 1; }
# The feed must name the build the DMG holds, or updates repeat forever.
MOUNT=$(mktemp -d)
trap 'hdiutil detach -quiet -force "$MOUNT" 2>/dev/null || true; rmdir "$MOUNT" 2>/dev/null || true' EXIT
trap 'exit 1' INT TERM
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$DMG" || { echo "Couldn't open $DMG." >&2; exit 1; }
in_dmg() { /usr/libexec/PlistBuddy -c "Print $1" "$MOUNT/Cicero.app/Contents/Info.plist" 2>/dev/null || true; }
BUILT="$(in_dmg CFBundleShortVersionString) ($(in_dmg CFBundleVersion))"
hdiutil detach -quiet "$MOUNT" 2>/dev/null || hdiutil detach -quiet -force "$MOUNT"
[[ "$BUILT" == "$VERSION ($BUILD)" ]] ||
    { echo "$DMG holds Cicero $BUILT, Info.plist says $VERSION ($BUILD): run ./scripts/release.sh again." >&2; exit 1; }
./scripts/check-version.sh

if [[ "$VERSION" =~ -nightly\.[0-9.]+$ ]]; then
    NOTES=$(awk -v v="$VERSION" -v base="## ${VERSION%%-nightly.*}-nightly." \
        '$0 == "## " v { found = 1 } found && /^## / && index($0, base) != 1 { exit } found' CHANGELOG.md)
else
    NOTES=$(awk -v v="$VERSION" '$0 == "## " v { found = 1; next } found && /^## / { exit } found' CHANGELOG.md)
fi
[[ -n "${NOTES//[[:space:]]/}" ]] || { echo "Add a \"## $VERSION\" section to CHANGELOG.md first." >&2; exit 1; }
# Relative links in appcast notes have no base URL, so rewrite them to this version's tag on GitHub.
NOTES=$(sed -E 's#\]\(([^):/\#][^):]*)\)#](https://github.com/opr-inzn/cicero/blob/'"$TAG"'/\1)#g' <<<"$NOTES")

SIGN_UPDATE=.build/artifacts/sparkle/Sparkle/bin/sign_update
[[ -x "$SIGN_UPDATE" ]] || swift package resolve
if [[ -n "${SPARKLE_KEY_FILE:-}" ]]; then
    ENCLOSURE_SIGNATURE=$("$SIGN_UPDATE" --ed-key-file "$SPARKLE_KEY_FILE" "$DMG")
else
    ENCLOSURE_SIGNATURE=$("$SIGN_UPDATE" --account cicero "$DMG")
fi
[[ "$ENCLOSURE_SIGNATURE" =~ ^sparkle:edSignature=\"[^\"]+\"\ length=\"[0-9]+\"$ ]] ||
    { echo "Unexpected output from sign_update: $ENCLOSURE_SIGNATURE" >&2; exit 1; }

CHANNEL=
KEPT_ITEMS=
FEED_URL=${CICERO_FEED_URL:-https://github.com/opr-inzn/cicero/releases/latest/download/appcast.xml}
items() { awk '/<item>/{b=""; i=1} i{b=b $0 "\n"} /<\/item>/{printf "%s%c", b, 0; i=0}' <<<"$1"; }
if [[ "$VERSION" =~ -nightly\.[0-9.]+$ ]]; then
    CHANNEL=$'\n            <sparkle:channel>nightly</sparkle:channel>'
    PUBLISHED=$(curl -fsSL --max-time 30 "$FEED_URL") ||
        { echo "Couldn't read the published feed at $FEED_URL; a nightly's feed must keep the stable version." >&2; exit 1; }
    while IFS= read -r -d '' item; do
        [[ "$item" == *"<sparkle:channel>"* ]] || KEPT_ITEMS+="$item"
    done < <(items "$PUBLISHED")
    [[ "$KEPT_ITEMS" == *"<sparkle:version>"* ]] ||
        { echo "The published feed has no stable version to keep; publish a stable version first." >&2; exit 1; }
elif PUBLISHED=$(curl -fsSL --max-time 30 "$FEED_URL" 2>/dev/null); then
    while IFS= read -r -d '' item; do
        [[ "$item" == *"<sparkle:channel>nightly</sparkle:channel>"* ]] || continue
        NIGHTLY_VER=$(sed -n 's|.*<sparkle:shortVersionString>\(.*\)</sparkle:shortVersionString>.*|\1|p' <<<"$item")
        BASE="${NIGHTLY_VER%%-nightly.*}"
        if [[ -n "$BASE" && "$BASE" != "$VERSION" && "$(printf '%s\n%s\n' "$VERSION" "$BASE" | sort -V | tail -1)" == "$BASE" ]]; then
            KEPT_ITEMS+="$item"
        fi
    done < <(items "$PUBLISHED")
else
    echo "Warning: couldn't read the published feed at $FEED_URL; any existing nightly item was not kept." >&2
fi

# Only "]]>" ends an XML CDATA section.
APPCAST=build/appcast.xml
cat >"$APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Cicero</title>
        <link>https://github.com/opr-inzn/cicero</link>
        <description>Updates for Cicero.</description>
        <language>en</language>
        <item>
            <title>Cicero $VERSION</title>
            <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
            <sparkle:version>$BUILD</sparkle:version>
            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$MINIMUM_SYSTEM</sparkle:minimumSystemVersion>$CHANNEL
            <description sparkle:format="markdown"><![CDATA[
${NOTES//]]>/]]]]><![CDATA[>}
]]></description>
            <enclosure url="https://github.com/opr-inzn/cicero/releases/download/$TAG/Cicero-$VERSION-$BUILD.dmg" $ENCLOSURE_SIGNATURE type="application/octet-stream"/>
        </item>
${KEPT_ITEMS}    </channel>
</rss>
EOF
xmllint --noout "$APPCAST"
echo "Built $APPCAST"
