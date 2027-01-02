#!/bin/bash
# Publishes build/Cicero-<version>.dmg (made by release.sh) as a GitHub release, using that
# version's section of CHANGELOG.md as the notes, with the appcast.xml Sparkle reads for updates
# (see make-appcast.sh) and Cicero-<version>-<build>.dmg, the copy the feed names. The other two assets always have these names, so
# https://github.com/opr-inzn/cicero/releases/latest/download/Cicero.dmg stays the latest version
# and .../latest/download/appcast.xml offers it as an update. If that version's release exists, its files
# are replaced in place, and the replaced files' download counts are added to docs/downloads.tsv first (local only, in .gitignore).
#
# Both are published from main. A stable version (0.14.1) becomes the latest release. A nightly (0.14.1-nightly.20261210.1832)
# is published as a pre-release, so the latest download link stays on the stable version, and its feed
# (stable + nightly) replaces appcast.xml on the latest stable release.
#   ./scripts/publish.sh                  publish the version in Resources/Info.plist
#   CICERO_SKIP_VERSION_CHECK=1 ./scripts/publish.sh   replace a published version in place: move its tag to HEAD and push it first
#   CICERO_SAME_VERSION=1 ./scripts/publish.sh         add a newer build to the release of a published version: its DMG goes next to
#                                         the earlier ones, and the notes, the feed and the tag move to it. Set it for release.sh too.
#                                         The version must be the latest release. The feed goes last, so after a failure before it, run it again
#   ./scripts/publish.sh --allow-unsigned publish even if the DMG isn't notarized
#   CICERO_SKIP_CHECK="reason" ./scripts/publish.sh    publish a stable version whose code hasn't passed the release check (see release-check.sh)
#   CICERO_BUILD_ONLY=1      for nightly.sh and stable.sh: the version, notes and version history aren't committed, and the
#                            release is of HEAD, a commit on origin/main
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)
TAG="v$VERSION"
DMG="build/Cicero-$VERSION.dmg"
[[ -f "$DMG" ]] || { echo "Missing $DMG — run ./scripts/release.sh first." >&2; exit 1; }

if [[ "$VERSION" =~ -nightly\.[0-9.]+$ ]]; then NIGHTLY=1; else NIGHTLY=; fi
BUILD_ONLY=()
if [[ -n "${CICERO_BUILD_ONLY:-}" ]]; then
    BUILD_ONLY=(':!Resources/Info.plist' ':!CHANGELOG.md' ':!help/version-history.md')
    git merge-base --is-ancestor HEAD origin/main ||
        { echo "Cicero $VERSION is published from main, and $(git rev-parse --short HEAD) isn't on origin/main." >&2; exit 1; }
    PUBLISHED_FROM=HEAD
else
    CURRENT=$(git rev-parse --abbrev-ref HEAD)
    [[ "$CURRENT" == main ]] ||
        { echo "Cicero $VERSION is published from main, and this is $CURRENT." >&2; exit 1; }
    PUBLISHED_FROM='@{u}'
fi

if [[ "${1:-}" != "--allow-unsigned" ]] && ! xcrun stapler validate "$DMG" >/dev/null 2>&1; then
    echo "$DMG isn't notarized. Run ./scripts/release.sh, or pass --allow-unsigned." >&2
    exit 1
fi

NOTES=$(awk -v v="$VERSION" '$0 == "## " v { found = 1; next } found && /^## / { exit } found' CHANGELOG.md)
[[ -n "${NOTES//[[:space:]]/}" ]] || { echo "Add a \"## $VERSION\" section to CHANGELOG.md first." >&2; exit 1; }
grep -qx "## $VERSION" help/version-history.md || { echo "help/version-history.md doesn't have $VERSION: run scripts/make-version-history.sh and commit it." >&2; exit 1; }

if [[ -n "$(git status --porcelain -- . ${BUILD_ONLY[@]+"${BUILD_ONLY[@]}"})" ]] || [[ "$(git rev-parse HEAD)" != "$(git rev-parse "$PUBLISHED_FROM")" ]]; then
    echo "Commit and push your changes first, so the release tag matches the published code." >&2
    exit 1
fi

IN_PLACE=
if [[ -n "${CICERO_SAME_VERSION:-}" ]]; then
    [[ -z "$NIGHTLY" ]] || { echo "CICERO_SAME_VERSION is for stable versions only." >&2; exit 1; }
    LATEST=$(gh release view --json tagName --jq .tagName) || { echo "Couldn't read the latest release, which this build is added to." >&2; exit 1; }
    [[ "$LATEST" == "$TAG" ]] ||
        { echo "$TAG isn't the latest release, $LATEST is. Installed copies read the feed there, so they'd never be offered this build." >&2; exit 1; }
    IN_PLACE=1
elif gh release view "$TAG" >/dev/null 2>&1; then
    IN_PLACE=1
    [[ "$(git rev-parse "$TAG^{commit}")" == "$(git rev-parse HEAD)" ]] ||
        { echo "$TAG is published. To replace it in place, move the tag $TAG to HEAD and push it first." >&2; exit 1; }
fi

if [[ -z "$NIGHTLY" ]]; then
    if [[ -n "${CICERO_BUILD_ONLY:-}" ]]; then ./scripts/release-check.sh require-update; else ./scripts/release-check.sh require; fi
    ./scripts/release-check.sh from "$DMG"
fi

./scripts/make-appcast.sh "$DMG"

ASSET_DIR=$(mktemp -d)
trap 'rm -rf "${ASSET_DIR:?}"' EXIT
trap 'exit 1' INT TERM
cp "$DMG" "$ASSET_DIR/Cicero.dmg"
cp "$DMG" "$ASSET_DIR/Cicero-$VERSION-$BUILD.dmg"
cp build/appcast.xml "$ASSET_DIR/appcast.xml"
COUNTS=docs/downloads.tsv
save_counts() {
    local rows
    [[ -f "$COUNTS" ]] || printf 'saved\trelease\tfile\tdownloads\n' > "$COUNTS"
    for rows in "$@"; do [[ -z "$rows" ]] || printf '%s\n' "$rows" >> "$COUNTS"; done
}
save_count_of() {
    local row
    row=$(gh release view "$TAG" --json assets --jq '.assets[] | [.name, .downloadCount] | @tsv' |
        awk -F '\t' -v saved="$(date -u +%Y-%m-%dT%H:%M:%SZ)" -v release="$TAG" -v file="$1" \
            '$1 == file { print saved "\t" release "\t" $1 "\t" $2 }')
    save_counts "$row"
}
upload_feed() {
    local release=$1 offered=$2 try kept="$HOME/Library/Application Support/Cicero Releases/appcast.xml"
    for try in 1 2 3 4 5; do
        gh release upload "$release" "$ASSET_DIR/appcast.xml" --clobber && return
        (( try == 5 )) || sleep $(( try * 10 ))
    done
    mkdir -p "${kept%/*}" && cp "$ASSET_DIR/appcast.xml" "$kept"
    echo "Couldn't upload the feed, so nobody is offered $offered and $release may have no feed. On this Mac, run: gh release upload $release \"$kept\" --clobber -R opr-inzn/cicero" >&2
    return 1
}
if [[ -n "$NIGHTLY" ]]; then
    LATEST=$(gh release view --json tagName --jq .tagName)
    NIGHTLY_ASSETS=("$ASSET_DIR/Cicero.dmg" "$ASSET_DIR/Cicero-$VERSION-$BUILD.dmg")
    SAVED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    REPLACED_FEED=$(gh release view "$LATEST" --json assets --jq '.assets[] | [.name, .downloadCount] | @tsv' |
        awk -F '\t' -v saved="$SAVED" -v release="$LATEST" '$1 == "appcast.xml" { print saved "\t" release "\t" $1 "\t" $2 }')
    if [[ -n "$IN_PLACE" ]]; then
        REPLACED=$(gh release view "v$VERSION" --json assets --jq '.assets[] | [.name, .downloadCount] | @tsv' |
            awk -F '\t' -v saved="$SAVED" -v release="v$VERSION" -v build="$BUILD" -v version="$VERSION" \
                '$1 == "Cicero.dmg" || $1 == "Cicero-" version "-" build ".dmg" { print saved "\t" release "\t" $1 "\t" $2 }')
        save_counts "$REPLACED"
        gh release upload "v$VERSION" "${NIGHTLY_ASSETS[@]}" --clobber
        save_counts "$REPLACED_FEED"
        upload_feed "$LATEST" "v$VERSION"
        echo "Replaced nightly v$VERSION in place and updated $LATEST's feed. The old download counts are in $COUNTS."
    else
        gh release create "v$VERSION" "${NIGHTLY_ASSETS[@]}" \
            --title "Cicero $VERSION" --notes "$NOTES" --target "$(git rev-parse HEAD)" --prerelease --latest=false
        save_counts "$REPLACED_FEED"
        upload_feed "$LATEST" "v$VERSION"
        echo "Published Cicero $VERSION as a pre-release; the feed of $LATEST offers it to nightly users."
    fi
else
    ASSETS=("$ASSET_DIR/Cicero.dmg" "$ASSET_DIR/Cicero-$VERSION-$BUILD.dmg" "$ASSET_DIR/appcast.xml")
    if [[ -n "$IN_PLACE" ]]; then
        # GitHub starts a replaced file's download count again at 0, so the old count is saved here or lost for good.
        for FILE in "Cicero-$VERSION-$BUILD.dmg" Cicero.dmg; do
            save_count_of "$FILE"
            gh release upload "$TAG" "$ASSET_DIR/$FILE" --clobber
        done
        if [[ -n "${CICERO_SAME_VERSION:-}" ]]; then
            git tag -f "$TAG" HEAD
            git push --force origin "refs/tags/$TAG"
            gh release edit "$TAG" --notes "$NOTES"
        fi
        save_count_of appcast.xml
        upload_feed "$TAG" "build $BUILD of $TAG"
        echo "Replaced $TAG in place. The old download counts are in $COUNTS."
    else
        gh release create "$TAG" "${ASSETS[@]}" \
            --title "Cicero $VERSION" --notes "$NOTES" --target "$(git rev-parse HEAD)" --latest
    fi
    ./scripts/release-check.sh skipped || echo "Couldn't save the reason in CICERO_SKIP_CHECK." >&2
fi
