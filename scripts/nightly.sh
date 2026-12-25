#!/bin/bash
# Builds and publishes a nightly of main with release.sh and publish.sh. The nightly workflow (in the private repository opr-inzn/cicero-release)
# runs it every 2 hours on the Mac that releases, and it works by hand too. It does nothing when main has no commits since the last
# release or nightly, or when the last nightly is newer than CICERO_NIGHTLY_GAP_HOURS.
# It does nothing either when only the version, the notes or help/version-history.md changed since then (a stable version's commit).
# The version is the next one with -nightly.<UTC date>.<UTC time>, which is also its build: 0.14.1-nightly.20261210.1832, build
# 20261210.1832, after v0.14.0, or the version in Resources/Info.plist when that isn't released yet. The notes are one "## <version>" section for this nightly and each earlier
# nightly of its version, newest first, each with only the items that were new in it (see nightly-notes.sh). The feed's item holds
# them all, the app shows the ones newer than the version a user has, and the GitHub release only its own. The version, the notes and
# help/version-history.md change in this copy only, for the build, and are put back after it, so nothing is committed: the nightly's
# tag is main's commit.
# After it publishes, it deletes the GitHub releases of all but the 3 newest nightlies, after it adds their download counts to
# docs/downloads.tsv. It keeps their tags, because nightly-notes.sh and the next nightly's number read them.
#   ./scripts/nightly.sh            build and publish a nightly
#   ./scripts/nightly.sh --dry-run  say which version and notes (all the sections) it would publish, and stop
#   SPARKLE_KEY_FILE                sign the update with the key in this file, not the keychain's (see make-appcast.sh)
#   CICERO_NIGHTLY_GAP_HOURS        do nothing when the last nightly was published less than this many hours ago (default 0)
set -euo pipefail
cd "$(dirname "$0")/.."

DRY_RUN=
case "$#:$*" in
    0:) ;;
    1:--dry-run) DRY_RUN=1 ;;
    *) echo "Usage: ./scripts/nightly.sh [--dry-run]" >&2; exit 1 ;;
esac

[[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || { echo "Nightlies are built from main." >&2; exit 1; }
git fetch -q --force --tags origin main
[[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "This main isn't origin/main: pull or push first." >&2; exit 1; }

TAGGED=$(git tag --points-at HEAD 'v[0-9]*' | head -1)
if [[ -n "$TAGGED" ]]; then
    echo "No nightly: main is $TAGGED, with no commits since."
    exit 0
fi
LAST_NIGHTLY=$(gh release list --limit 100 --json tagName,publishedAt,isDraft --jq \
    '[.[] | select((.isDraft | not) and (.tagName | test("-nightly\\.[0-9.]+$")))] | max_by(.publishedAt) // empty | [.tagName, .publishedAt] | @tsv')
if [[ -n "$LAST_NIGHTLY" ]]; then
    IFS=$'\t' read -r NIGHTLY_TAG NIGHTLY_AT <<<"$LAST_NIGHTLY"
    if [[ "$(gh api "repos/{owner}/{repo}/commits/$NIGHTLY_TAG" --jq .sha)" == "$(git rev-parse HEAD)" ]]; then
        echo "No nightly: main is $NIGHTLY_TAG, with no commits since."
        exit 0
    fi
    AGE=$(( $(date -u +%s) - $(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$NIGHTLY_AT" +%s) ))
    if (( AGE < ${CICERO_NIGHTLY_GAP_HOURS:-0} * 3600 )); then
        echo "No nightly: $NIGHTLY_TAG was published $(( AGE / 60 )) minutes ago, less than $CICERO_NIGHTLY_GAP_HOURS hours."
        exit 0
    fi
fi
LAST=$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD)
without_version() { git show "$1:Resources/Info.plist" | plutil -convert xml1 -o - - | awk '/<key>CFBundle(ShortVersionString|Version)<\/key>/ { getline; next } { print }'; }
PLIST_BEFORE=$(without_version "$LAST")
PLIST_NOW=$(without_version HEAD)
if git diff --quiet "$LAST" HEAD -- . ':!Resources/Info.plist' ':!CHANGELOG.md' ':!help/version-history.md' &&
    [[ "$PLIST_BEFORE" == "$PLIST_NOW" ]]; then
    echo "No nightly: since $LAST, only the version, the notes or the version history changed."
    exit 0
fi

BASE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
BASE=${BASE%%-nightly.*}
while git rev-parse -q --verify "refs/tags/v$BASE" >/dev/null; do
    IFS=. read -r MAJOR MINOR PATCH <<<"$BASE"
    BASE="$MAJOR.$MINOR.$(( ${PATCH:-0} + 1 ))"
done
VERSION="$BASE-nightly.$(date -u +%Y%m%d.%H%M)"

NOTES=$(./scripts/nightly-notes.sh "$VERSION")

echo "Cicero $VERSION, from $(git rev-parse --short HEAD) on main, $(git rev-list --count "$LAST..HEAD") commits after $LAST. Its notes:"
echo "$NOTES"
[[ -z "$DRY_RUN" ]] || exit 0

CHANGELOG=$(mktemp -d -t cicero-changelog)
cleanup() {
    # Merged, not checked out: notes written in CHANGELOG.md during the build would be lost.
    if git merge-file -p -q CHANGELOG.md "$CHANGELOG/with-notes" "$CHANGELOG/before" > "$CHANGELOG/after"; then
        cat "$CHANGELOG/after" > CHANGELOG.md
    else
        echo "CHANGELOG.md changed during the build, so it still has the notes of $VERSION. Take them out by hand." >&2
    fi
    rm -r "$CHANGELOG"
    git checkout -q -- Resources/Info.plist help/version-history.md
}
cp CHANGELOG.md "$CHANGELOG/before"
NOTES="$NOTES" awk '!done && /^## [0-9]/ { print ENVIRON["NOTES"] "\n"; done = 1 } { print }' \
    CHANGELOG.md > "$CHANGELOG/with-notes"
trap cleanup EXIT
cat "$CHANGELOG/with-notes" > CHANGELOG.md

./scripts/release.sh "$VERSION"
CICERO_BUILD_ONLY=1 ./scripts/publish.sh

COUNTS=docs/downloads.tsv
if ! OLD=$(gh release list --limit 200 --json tagName,publishedAt,isDraft,isPrerelease --jq \
    '[.[] | select(.isPrerelease and (.isDraft | not) and (.tagName | test("-nightly\\.[0-9.]+$")) and .tagName != "v'"$VERSION"'")]
     | sort_by(.publishedAt) | reverse | .[2:] | .[].tagName'); then
    echo "Couldn't list the nightlies, so no old nightly release was deleted." >&2
    OLD=
fi
for TAG in $OLD; do
    SAVED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    if ROWS=$(gh release view "$TAG" --json assets --jq ".assets[] | [\"$SAVED\", \"$TAG\", .name, .downloadCount] | @tsv") &&
        { [[ -f "$COUNTS" ]] || printf 'saved\trelease\tfile\tdownloads\n' > "$COUNTS"; } &&
        gh release delete "$TAG" --yes; then
        [[ -z "$ROWS" ]] || printf '%s\n' "$ROWS" >> "$COUNTS" || printf 'Not saved in %s:\n%s\n' "$COUNTS" "$ROWS" >&2
        echo "Deleted the GitHub release of $TAG. Its tag stays."
    else
        echo "Couldn't delete the GitHub release of $TAG." >&2
    fi
done
