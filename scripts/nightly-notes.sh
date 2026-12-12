#!/bin/bash
# Prints the notes of a nightly and of every earlier nightly of its version, newest first, each as a "## <version>" section,
# for nightly.sh. A nightly's own notes are the "- " items of "## Unreleased" in CHANGELOG.md that are new or changed since
# the nightly before it: items whose exact text isn't an item of "## Unreleased" at that nightly's tag. The first nightly of a
# version has all the items. The new nightly's items come from CHANGELOG.md here, the earlier ones' from their tags. An earlier
# nightly keeps only the items that are still in "## Unreleased" of CHANGELOG.md here, so a deleted note never shows again and a
# changed one shows only in the nightly where its words first appeared.
#   ./scripts/nightly-notes.sh 0.14.1-nightly.20261210.1832
set -euo pipefail
cd "$(dirname "$0")/.."

SMALL_FIXES='- Small fixes and changes.'

VERSION=${1:?Usage: nightly-notes.sh <version>-nightly.<n>}
[[ "$VERSION" =~ ^(.+)-nightly\.([0-9.]+)$ ]] || { echo "$VERSION isn't a nightly's version." >&2; exit 1; }
BASE=${BASH_REMATCH[1]}
NUMBER=${BASH_REMATCH[2]}

items() {
    awk '
        function flush() { if (item != "") printf "%s\036", item; item = "" }
        $0 == "## Unreleased" { found = 1; next }
        found && /^## / { exit }
        !found { next }
        /^- / { flush(); item = $0; next }
        item != "" && /^[ \t]+[^ \t]/ { item = item "\n" $0; next }
        { flush() }
        END { flush() }'
}

changelog() {
    if [[ "$1" == "$VERSION" ]]; then cat CHANGELOG.md; else git show "v$1:CHANGELOG.md"; fi
}

NUMBERS=$( (git tag -l "v$BASE-nightly.*" | sed -n "s/^v${BASE//./\\.}-nightly\.\([0-9][0-9.]*\)$/\1/p"; echo "$NUMBER") |
    sort -V -u | awk -v n="$NUMBER" '{ print } $0 == n { exit }')
PREVIOUS=
SECTIONS=
for n in $NUMBERS; do
    CURRENT="$BASE-nightly.$n"
    NEW=$(awk 'BEGIN { RS = "\036" } FILENAME == ARGV[1] { old[$0]; next } FILENAME == ARGV[2] { now[$0]; next }
            !($0 in old) && ($0 in now)' \
        <(if [[ -n "$PREVIOUS" ]]; then changelog "$PREVIOUS" | items; fi) <(items < CHANGELOG.md) <(changelog "$CURRENT" | items))
    SECTIONS="## $CURRENT"$'\n\n'"${NEW:-$SMALL_FIXES}"$'\n\n'"$SECTIONS"
    PREVIOUS=$CURRENT
done
printf '%s' "$SECTIONS"
