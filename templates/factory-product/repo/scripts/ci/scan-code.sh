#!/usr/bin/env bash
# Scans the code of this repository with Semgrep CE and the community rules at a fixed commit.
#
#   scripts/ci/scan-code.sh [--base=<commit>]
#
# With a usable --base commit only the findings added since that commit fail the scan; without one the whole tree
# is scanned. Semgrep runs in an image referenced by tag and digest, without a network. A tracked .semgrepignore at
# any depth is refused, and inline "nosemgrep" comments are ignored.
#
# Needs bash, git and Docker, and the whole history when --base is given.
# Exit status: 0 no finding; non-zero when there is one or the scan cannot be completed; 2 usage.
set -euo pipefail

NAME="scan-code"
SEMGREP_IMAGE="semgrep/semgrep:1.188.0@sha256:6b9720fe4840fd9469f9189ce61a8cfa5ff6200c786e7ef5a822c3ec58f880c8"
RULES_REPOSITORY="https://github.com/semgrep/semgrep-rules"
RULES_COMMIT="a5ad1714f00c9f7fde980cab0ea1d6dc6d414fd2"
# product: the directories of the rules repository for this product's languages and frameworks, for example
# RULE_DIRS=(php/lang php/laravel) or RULE_DIRS=(javascript/lang typescript/lang). The scan fails while it is empty.
RULE_DIRS=()

fail() {
    echo "::error::$NAME: $1"
    echo "$NAME: $1" >&2
    exit "${2:-1}"
}

base=""
for arg in "$@"; do
    case $arg in
        --base=*) base=${arg#--base=} ;;
        *) fail "unknown argument: $arg" 2 ;;
    esac
done

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$here/../.." && pwd)
cd "$ROOT"

[ ${#RULE_DIRS[@]} -gt 0 ] || fail "no rule directory is chosen; set RULE_DIRS in scripts/ci/$NAME.sh"
found=$(git ls-files -- ':(glob)**/.semgrepignore')
[ -z "$found" ] || fail "a tracked .semgrepignore would change what the code scan reads"

work=$(mktemp -d "${TMPDIR:-/tmp}/$NAME.XXXXXX") || fail "no temporary directory"
trap 'rm -rf -- "${work:?}"' EXIT

git init -q "$work/rules"
git -C "$work/rules" fetch -q --depth 1 "$RULES_REPOSITORY" "$RULES_COMMIT" || fail "the rules could not be fetched"
git -C "$work/rules" checkout -q FETCH_HEAD

configs=()
for dir in "${RULE_DIRS[@]}"; do
    [ -d "$work/rules/$dir" ] || fail "no such directory in the rules repository: $dir"
    configs+=(--config "/rules/$dir")
done

baseline=()
if [ -n "$base" ] && git cat-file -e "${base}^{commit}" 2>/dev/null; then
    baseline=(--baseline-commit "$base")
fi

docker run --rm --pull missing --network none --user "$(id -u):$(id -g)" --env HOME=/tmp \
    --volume "$ROOT:/src" --volume "$work/rules:/rules:ro" --workdir /src \
    "$SEMGREP_IMAGE" \
    semgrep scan --metrics=off --disable-version-check --disable-nosem --error \
    "${configs[@]}" "${baseline[@]}" .
