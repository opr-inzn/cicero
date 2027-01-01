#!/bin/bash
# Checks that the version in Resources/Info.plist can be released: it reads like 0.14.1 (stable) or
# 0.14.1-nightly.20261210.1832 (nightly), its build number has the right form and is above every one the feed offers now,
# stable or nightly (Sparkle goes by build numbers, so one that isn't above would never reach them), and its tag isn't taken.
# release.sh runs this before building, make-appcast.sh before writing the feed.
#
# A build is the UTC date and time it was made (20261210.1832), and a nightly's version ends in its build. Sparkle compares
# the parts one by one, so each build is above the ones before it, and above the counted builds up to 85.0.29.
#   ./scripts/check-version.sh
#   CICERO_SKIP_VERSION_CHECK=1   skip it, when GitHub can't be reached
#   CICERO_SAME_VERSION=1         a newer build of a published version, for the same release: its tag must be there already
#   CICERO_FEED_URL               read the published feed from here instead of GitHub (for tests; a file:// URL works)
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${CICERO_SKIP_VERSION_CHECK:-}" == 1 ]]; then
    echo "Not checking the version against the published one." >&2
    exit 0
fi

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)
FEED=${CICERO_FEED_URL:-https://github.com/opr-inzn/cicero/releases/latest/download/appcast.xml}

[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}(-nightly\.[0-9]{8}\.[0-9]{4})?$ ]] ||
    { echo "The version is “${VERSION}”; it must read like 0.14.1, or 0.14.1-nightly.20261210.1832 for a nightly." >&2; exit 1; }
[[ "$BUILD" =~ ^[0-9]{8}\.[0-9]{4}$ ]] || {
    echo "Build $BUILD: a build is the UTC date and time it was made, like 20261210.1832." >&2
    echo "Set CFBundleVersion in Resources/Info.plist (or pass the version to release.sh, which does)." >&2
    exit 1
}
if [[ "$VERSION" == *-nightly.* && "$BUILD" != "${VERSION##*-nightly.}" ]]; then
    echo "Build $BUILD: a nightly's build is the date and time its version ends in, so ${VERSION##*-nightly.} for $VERSION." >&2
    exit 1
fi

TAG="v$VERSION"
REMOTE_TAG=$(git ls-remote --tags origin "refs/tags/$TAG") ||
    { echo "Couldn't read the tags on GitHub. Check the connection, or set CICERO_SKIP_VERSION_CHECK=1." >&2; exit 1; }
if [[ -n "${CICERO_SAME_VERSION:-}" ]]; then
    [[ -n "$REMOTE_TAG" ]] ||
        { echo "$TAG isn't published, so there's no release to add a build to. Leave out CICERO_SAME_VERSION." >&2; exit 1; }
elif git rev-parse -q --verify "refs/tags/$TAG" >/dev/null 2>&1 || [[ -n "$REMOTE_TAG" ]]; then
    echo "There's a $TAG tag already: give this release another version number." >&2
    exit 1
fi

FEED_TEXT=$(curl -fsSL --max-time 30 "$FEED") || true
BUILDS=$(sed -n 's|.*<sparkle:version>\([0-9.]*\)</sparkle:version>.*|\1|p' <<<"$FEED_TEXT")
if [[ -z "$BUILDS" ]]; then
    echo "Couldn't read the published build numbers from $FEED. Check the connection, or set CICERO_SKIP_VERSION_CHECK=1." >&2
    exit 1
fi
PUBLISHED=$(sort -V <<<"$BUILDS" | tail -1)
if [[ "$BUILD" == "$PUBLISHED" || "$(printf '%s\n%s\n' "$PUBLISHED" "$BUILD" | sort -V | tail -1)" != "$BUILD" ]]; then
    echo "Build $BUILD isn't above build $PUBLISHED, the one installed copies are offered now, so they'd never be offered" >&2
    echo "this one. Pass the version to release.sh again, which sets the build to the time now." >&2
    exit 1
fi
echo "Cicero $VERSION, build $BUILD, follows build $PUBLISHED"
