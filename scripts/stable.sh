#!/bin/bash
# Builds and publishes a stable version of the code the latest nightly shipped, with release.sh and publish.sh, then commits
# the version to main. The stable workflow (in the private repository opr-inzn/cicero-release) runs it on the Mac that releases.
# The version is the one that nightly previewed (0.14.1 for 0.14.1-nightly.20261210.1832), or CICERO_STABLE_VERSION. Its notes are
# "## Unreleased" of CHANGELOG.md at the nightly's commit. The build changes the version, the notes and help/version-history.md in
# this copy only, so the version's tag is the nightly's commit. Then the commit "Cicero <version>, build <build>" on main makes those
# notes the version's section. Notes added to "## Unreleased" after that nightly stay there, for the next version.
#   ./scripts/stable.sh            build, publish and commit
#   ./scripts/stable.sh --dry-run  say which nightly, version and notes it would publish, and stop
#   SPARKLE_KEY_FILE               sign the update with the key in this file, not the keychain's (see make-appcast.sh)
#   CICERO_STABLE_VERSION          publish it as this version, like 0.15.0
#   CICERO_STABLE_NIGHTLY          stop unless the latest nightly is this one, like v0.14.1-nightly.20261210.1832 (the one a dry run named)
set -euo pipefail
cd "$(dirname "$0")/.."

DRY_RUN=
case "$*" in
    "") ;;
    --dry-run) DRY_RUN=1 ;;
    *) echo "Usage: ./scripts/stable.sh [--dry-run]. To choose the version, set CICERO_STABLE_VERSION." >&2; exit 1 ;;
esac

git fetch -q --force --tags origin main
if [[ -z "$DRY_RUN" ]]; then
    [[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || { echo "Stable versions are built from main." >&2; exit 1; }
    [[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "This main isn't origin/main: pull or push first." >&2; exit 1; }
    git config user.name >/dev/null && git config user.email >/dev/null || { echo "Set git's user.name and user.email first: the version is committed to main." >&2; exit 1; }
fi

NIGHTLY=$(gh release list --limit 100 --json tagName,publishedAt,isDraft --jq \
    '[.[] | select((.isDraft | not) and (.tagName | test("-nightly\\.[0-9.]+$")))] | max_by(.publishedAt) // empty | .tagName')
[[ -n "$NIGHTLY" ]] || { echo "No published nightly: a stable version ships the code of the latest nightly." >&2; exit 1; }
if [[ -n "${CICERO_STABLE_NIGHTLY:-}" && "$NIGHTLY" != "v${CICERO_STABLE_NIGHTLY#v}" ]]; then
    echo "The latest nightly is $NIGHTLY, not v${CICERO_STABLE_NIGHTLY#v}. Check its notes with a dry run first." >&2
    exit 1
fi
COMMIT=$(git rev-parse "$NIGHTLY^{commit}")
git merge-base --is-ancestor "$COMMIT" origin/main || { echo "$NIGHTLY isn't on main." >&2; exit 1; }
git cat-file -e "$COMMIT:scripts/stable.sh" 2>/dev/null ||
    { echo "$NIGHTLY is older than stable.sh, so its scripts can't build a stable version. Wait for a newer nightly." >&2; exit 1; }
SHIPPED=$(git tag --points-at "$COMMIT" 'v[0-9]*' | grep -v -e '-nightly\.' | head -1 || true)
[[ -z "$SHIPPED" ]] || { echo "$NIGHTLY is $SHIPPED already. Wait for a newer nightly." >&2; exit 1; }
VERSION=${CICERO_STABLE_VERSION:-${NIGHTLY%%-nightly.*}}
VERSION=${VERSION#v}
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "The version is “$VERSION”; a stable version reads like 0.14.1." >&2; exit 1; }
if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
    echo "v$VERSION is published already. Wait for a nightly after it, or set another version." >&2
    exit 1
fi

section() { awk -v h="$1" '$0 == h { found = 1; next } /^## / { found = 0 } found' | sed '/./,$!d'; }
NOTES=$(git show "$COMMIT:CHANGELOG.md" | section "## Unreleased")
[[ -n "${NOTES//[[:space:]]/}" ]] || { echo "CHANGELOG.md at $NIGHTLY has no notes under \"## Unreleased\" for $VERSION." >&2; exit 1; }
LAST=$(git describe --tags --abbrev=0 --match 'v[0-9]*' --exclude '*-nightly.*' "$COMMIT")
NEWEST=$(git tag -l 'v[0-9]*' | grep -v -e '-nightly\.' | sed 's/^v//' | sort -V | tail -1)
if [[ "$(printf '%s\n%s\n' "$NEWEST" "$VERSION" | sort -V | tail -1)" != "$VERSION" || "$VERSION" == "$NEWEST" ]]; then
    echo "$VERSION isn't above $NEWEST, the newest stable version." >&2
    exit 1
fi
git merge-base --is-ancestor "v$NEWEST^{commit}" "$COMMIT" ||
    { echo "$NIGHTLY is older than v$NEWEST, so it lacks that version's code. Wait for a newer nightly." >&2; exit 1; }

echo "Cicero $VERSION, the code of $NIGHTLY ($(git rev-parse --short "$COMMIT")), $(git rev-list --count "$LAST..$COMMIT") commits after $LAST. Its notes:"
echo "$NOTES"
[[ -z "$DRY_RUN" ]] || { CICERO_SKIP_CHECK= ./scripts/release-check.sh require-update "$COMMIT" || true; exit 0; }
./scripts/release-check.sh require-update "$COMMIT"

PUBLISHED=
WITH_VERSION=$(mktemp -t cicero-changelog)
restore() {
    # Copied first: notes written in CHANGELOG.md during the build would be lost.
    if [[ -s "$WITH_VERSION" ]] && ! cmp -s CHANGELOG.md "$WITH_VERSION"; then
        mkdir -p build
        cp CHANGELOG.md "build/CHANGELOG-$VERSION-edited.md"
        echo "CHANGELOG.md changed during the build. The changed file is build/CHANGELOG-$VERSION-edited.md." >&2
    fi
    rm -f "$WITH_VERSION"
    git checkout -q -- Resources/Info.plist CHANGELOG.md help/version-history.md
}
cleanup() {
    local status=$?
    trap '' INT TERM
    restore || true
    git checkout -q main 2>/dev/null || true
    [[ -n "$PUBLISHED" && $status -ne 0 ]] || return 0
    if [[ "$(git log -1 --format=%s)" == "Cicero $VERSION, build $BUILD" ]]; then
        git merge-base --is-ancestor HEAD origin/main && return 0
        git reset -q --keep HEAD~1 || true
    fi
    echo "Cicero $VERSION, build $BUILD, is published, but its commit on main isn't. Make it by hand on main: set CFBundleShortVersionString to $VERSION and CFBundleVersion to $BUILD in Resources/Info.plist, make the \"## Unreleased\" notes of $NIGHTLY the \"## $VERSION\" section of CHANGELOG.md, run scripts/make-version-history.sh, then commit \"Cicero $VERSION, build $BUILD\" and push it." >&2
}
trap cleanup EXIT
trap 'exit 1' INT TERM
git checkout -q --detach "$COMMIT"
VERSION="$VERSION" awk '!done && $0 == "## Unreleased" { print "## " ENVIRON["VERSION"]; done = 1; next } { print }' \
    CHANGELOG.md > "$WITH_VERSION"
cat "$WITH_VERSION" > CHANGELOG.md

./scripts/release.sh "$VERSION"
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)
CICERO_BUILD_ONLY=1 ./scripts/publish.sh
PUBLISHED=1

restore
git checkout -q main
git cat-file -e "$COMMIT:scripts/release-check.sh" 2>/dev/null || ./scripts/release-check.sh skipped "$COMMIT" ||
    echo "Couldn't save the reason in CICERO_SKIP_CHECK." >&2

blocks() {
    awk '
        function flush() { if (block != "") printf "%s\036", block; block = "" }
        /^[ \t]+[^ \t]/ && block != "" { block = block "\n" $0; next }
        { flush() }
        /[^ \t]/ { block = $0 }
        END { flush() }'
}
for attempt in 1 2 3 4 5; do
    git fetch -q origin main
    git merge -q --ff-only origin/main
    KEPT=$(awk 'BEGIN { RS = "\036" } FILENAME == ARGV[1] { shipped[$0]; next }
            !($0 in shipped) { if (prev != "" && (prev !~ /^- / || $0 !~ /^- /)) print ""; print; prev = $0 }' \
        <(blocks <<<"$NOTES") <(section "## Unreleased" < CHANGELOG.md | blocks))
    WITH_NOTES=$(mktemp -t cicero-changelog)
    VERSION="$VERSION" NOTES="$NOTES" KEPT="$KEPT" awk '
        !done && ($0 == "## Unreleased" || /^## [0-9]/) {
            if (ENVIRON["KEPT"] != "") print "## Unreleased\n\n" ENVIRON["KEPT"] "\n"
            print "## " ENVIRON["VERSION"] "\n\n" ENVIRON["NOTES"] "\n"
            done = 1
            if ($0 == "## Unreleased") { skip = 1; next }
        }
        skip && /^## / { skip = 0 }
        !skip { print }' CHANGELOG.md | cat -s > "$WITH_NOTES"
    cat "$WITH_NOTES" > CHANGELOG.md
    rm "$WITH_NOTES"
    plutil -replace CFBundleShortVersionString -string "$VERSION" Resources/Info.plist
    plutil -replace CFBundleVersion -string "$BUILD" Resources/Info.plist
    ./scripts/make-version-history.sh
    git commit -q -m "Cicero $VERSION, build $BUILD" -- Resources/Info.plist CHANGELOG.md help/version-history.md
    git push -q origin main && break
    git reset -q --keep HEAD~1
    (( attempt < 5 )) || exit 1
done
if [[ -n "$KEPT" ]]; then
    echo "These notes came after $NIGHTLY, so they stay in \"## Unreleased\" for the next version:"
    echo "$KEPT"
fi
echo "Published Cicero $VERSION, build $BUILD, and pushed its commit to main."
