#!/bin/bash
# Whether the code of a stable version passed the release check (Tests/E2E/release-check, local only), for publish.sh and stable.sh.
# A report counts for the same code, whatever its version, notes and help/version-history.md. The update from the last stable version
# may be NOT DONE, for a local build that no feed offers.
#   release-check.sh id [commit]              the code's id (default HEAD)
#   release-check.sh source                   the id of this checkout for a build, refused when it has uncommitted changes to the code
#   release-check.sh built <dmg> <id>         remembers that this DMG was built from that code, called by release.sh
#   release-check.sh from <dmg> [commit]      exit 0 when release.sh built this DMG from that code
#   release-check.sh require [commit]         exit 0 when that code passed, or CICERO_SKIP_CHECK gives a reason
#   release-check.sh require-update [commit]  the same, and the update must have passed too: for a nightly that becomes stable
#   release-check.sh skipped [commit]         saves the reason in CICERO_SKIP_CHECK, if there is one, once the version is published
#   release-check.sh save <results> [commit]  keeps a results.txt as that code's report, called by the check itself
# The reports are in ~/Library/Application Support/Cicero Releases/Checks, outside the checkout, which the release runner cleans.
set -euo pipefail
COMMAND=${1:-}
FILE=
if [[ "$COMMAND" == save || "$COMMAND" == built || "$COMMAND" == from ]]; then
    FILE=${2:-}
    shift $(( $# > 1 ? 1 : 0 ))
    [[ "$FILE" == /* ]] || FILE="$PWD/$FILE"
    [[ -f "$FILE" && -r "$FILE" ]] || { echo "No file at $FILE." >&2; exit 1; }
fi
COMMIT=${2-HEAD}
cd "$(dirname "$0")/.."
REPORTS="$HOME/Library/Application Support/Cicero Releases/Checks"
REASON=${CICERO_SKIP_CHECK:-}
[[ -n "${REASON//[[:space:]]/}" ]] || REASON=
STEPS=(update import onoff search hover arrows temporary sidebar pages backup trash)

without_version() {
    plutil -convert xml1 -o - - | awk '/<key>CFBundle(ShortVersionString|Version)<\/key>/ { getline; next } { print }'
}
id() {
    # Bash 3.2 turns -e off inside $(…), so each part is checked here, or a wrong commit would get an id too.
    local plist tree
    git rev-parse -q --verify "$1^{commit}" >/dev/null || { echo "There is no commit “$1”." >&2; return 1; }
    plist=$(git show "$1:Resources/Info.plist" | without_version) || return 1
    tree=$(git ls-tree -r "$1" | grep -v -e $'\tResources/Info\\.plist$' -e $'\tCHANGELOG\\.md$' -e $'\thelp/version-history\\.md$') || return 1
    printf '%s\n%s\n' "$tree" "$plist" | shasum -a 256 | cut -c1-16
}
passed() {
    local step
    for step in "${STEPS[@]}"; do
        grep -qE "^PASS +$step " "$1" && continue
        [[ "$step" == update && "$COMMAND" == require ]] && grep -qE "^NOT DONE +update " "$1" && continue
        echo "$step"
        return 1
    done
    ! grep -qE '^(FAIL|ERROR)' "$1" || { echo "a step that failed"; return 1; }
}

case "$COMMAND" in
    id) id "$COMMIT" ;;
    save)
        ID=$(id "$COMMIT")
        mkdir -p "$REPORTS"
        NEW=$(mktemp "$REPORTS/.new.XXXXXX")
        { echo "# $(git log -1 --format='%h %s' "$COMMIT"), $(date)"; cat "$FILE"; } > "$NEW"
        mv "$NEW" "$REPORTS/$ID.txt"
        echo "$REPORTS/$ID.txt" ;;
    source)
        CHANGED=$(git status --porcelain -- . ':!Resources/Info.plist' ':!CHANGELOG.md' ':!help/version-history.md')
        PLIST=$(without_version < Resources/Info.plist)
        COMMITTED=$(git show HEAD:Resources/Info.plist | without_version)
        [[ -z "$CHANGED" && "$PLIST" == "$COMMITTED" ]] ||
            { echo "Commit your changes before you build a stable version, so the build is of code the release check can name." >&2; exit 1; }
        id HEAD ;;
    built)
        [[ "$COMMIT" =~ ^[0-9a-f]{16}$ ]] || { echo "“${COMMIT}” isn't an id of code." >&2; exit 1; }
        mkdir -p "$REPORTS/Builds"
        SUM=$(shasum -a 256 < "$FILE" | cut -c1-64)
        echo "$COMMIT" > "$REPORTS/Builds/$SUM.txt" ;;
    from)
        ID=$(id "$COMMIT")
        SUM=$(shasum -a 256 < "$FILE" | cut -c1-64)
        [[ "$(cat "$REPORTS/Builds/$SUM.txt" 2>/dev/null)" == "$ID" ]] ||
            { echo "release.sh didn't build $FILE from this code. Run ./scripts/release.sh again." >&2; exit 1; } ;;
    skipped)
        [[ -n "$REASON" ]] || exit 0
        ID=$(id "$COMMIT")
        mkdir -p "$REPORTS"
        echo "$(date): $(git log -1 --format=%h "$COMMIT") ($ID) published without the release check: $REASON" >> "$REPORTS/skipped.txt" ;;
    require | require-update)
        ID=$(id "$COMMIT")
        REPORT="$REPORTS/$ID.txt"
        if [[ -n "$REASON" ]]; then
            echo "Without the release check: $REASON"
        elif [[ ! -f "$REPORT" ]]; then
            echo "This code hasn't passed the release check. Run Tests/E2E/release-check/check.sh, or give a reason in CICERO_SKIP_CHECK." >&2
            exit 1
        elif ! MISSING=$(passed "$REPORT"); then
            echo "The release check of this code didn't pass: $MISSING. See $REPORT" >&2
            exit 1
        else
            echo "Passed the release check: $REPORT"
            grep '^NOT DONE' "$REPORT" || true
        fi ;;
    *) echo "Usage: ./scripts/release-check.sh id|source|built|from|require|require-update|skipped|save" >&2; exit 64 ;;
esac
