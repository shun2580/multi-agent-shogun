#!/usr/bin/env bash
# Checks the Windows scripts in a throwaway PowerShell container: no network, read-only.
# Usage: tests/windows/run.sh [repo root]   Docker labels: SHOGUN_TASK, SHOGUN_CMD.
set -euo pipefail
root=$(cd "${1:-$(dirname "$0")/../..}" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
image=mcr.microsoft.com/powershell@sha256:6827da316115b10df9ce9435b89abbf1f062909db0e1a8a24472b05dee704fd6
docker image inspect "$image" >/dev/null   # never pulls by itself
# install.tests.ps1 reads the restore paper.
docs=
[ -d "$root/docs/factory" ] && docs="$root/docs/factory"
run() {
  docker run --rm --pull never --network none --read-only --tmpfs /tmp -e HOME=/tmp \
    -e COMPACT_SRC="${COMPACT_SRC_IN:-}" \
    -v "$root/scripts/windows:/repo/scripts/windows:ro" -v "$here:/repo/tests/windows:ro" \
    ${docs:+-v "$docs:/repo/docs/factory:ro"} \
    ${MUTANT_DIR:+-v "$MUTANT_DIR:/mutant:ro"} \
    --label "shogun.task=${SHOGUN_TASK:-manual}" --label "shogun.cmd=${SHOGUN_CMD:-manual}" \
    "$image" pwsh -NoProfile -NonInteractive -File "/repo/tests/windows/$1"
}
rc=0
run compat.ps1 || rc=1
run compact.tests.ps1 || rc=1
run helper.tests.ps1 || rc=1
if [ -f "$here/install.tests.ps1" ]; then
  run install.tests.ps1 || rc=1
else
  echo 'NOT RUN: install.tests.ps1 is not in this tree - install.ps1 and restore-wsl.ps1 were not checked'
fi
exit "$rc"
