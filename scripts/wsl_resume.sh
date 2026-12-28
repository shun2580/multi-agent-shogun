#!/usr/bin/env bash
# Run inside Ubuntu by the unprivileged Windows helper task after a compaction.
# usage: wsl_resume.sh verify | resume
#   verify  check the disk and the tools, then write "ok <time> root_gb=<n>" or "ng <time> <why>"
#           (root_gb is the size of / in GB, left out when it cannot be told)
#   resume  the same check, start the fleet, and write "ok" only when the fleet is up
# A failure is also appended to compact.FAILED, which the 'shogun' function shows in red.
# After the answer, "storage_notice.sh compact" sends the phone notice about the run, once per event.
set -u
ROOT="${WSL_STATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
OUT="${WSL_RESUME_FILE:-/mnt/c/WSL/resume.txt}"
MARK="${WSL_RESUME_MARK:-/mnt/c/WSL/compact.FAILED}"
WAIT="${WSL_RESUME_WAIT:-60}"   # seconds to wait for every seat to be running
AGENTS=9                        # panes of multiagent:agents (shutsujin_departure.sh)
NOTICE="${WSL_RESUME_NOTICE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/storage_notice.sh}"

# "wsl.exe ... bash -lc" does not read ~/.bashrc, which is where the claude path comes from.
export PATH="$HOME/.npm-global/bin:$HOME/.local/bin:$PATH"
export LANG="${LANG:-C.UTF-8}" TERM="${TERM:-xterm-256color}"

# Written straight into the file: no other name may appear in C:\WSL.
answer() { printf '%s\n' "$1" > "$OUT"; }

# The notice never changes the answer or the exit code, and cannot hold the run for long.
notify() {
  [ -f "$NOTICE" ] || return 0
  STORAGE_NOTICE_ROOT="$ROOT" timeout -k 10 90 bash "$NOTICE" compact </dev/null >/dev/null 2>&1 || true
}

# " root_gb=<n>": the size of / in whole GB, for the Windows side to see whether it grew back.
root_gb() {
  local size blocks
  read -r size blocks < <(stat -f -c '%S %b' / 2>/dev/null)
  case "${size:-x}${blocks:-x}" in *[!0-9]*) return 0 ;; esac
  printf ' root_gb=%s' $((size * blocks / 1073741824))
}

fail() {
  answer "ng $(date +%s) $1" || echo "cannot write $OUT" >&2
  printf '%s fleet check failed: %s\n' "$(date +%Y-%m-%dT%H:%M:%S)" "$1" >> "$MARK" || echo "cannot write $MARK" >&2
  echo "failed: $1" >&2
  notify
  exit 1
}

check() {
  local c
  grep -Eq ' / ext4 rw[, ]' "${WSL_RESUME_MOUNTS:-/proc/mounts}" || { echo "root is not writable"; return; }
  date +%s > "$ROOT/queue/.wsl_probe" 2>/dev/null || { echo "cannot write in the queue"; return; }
  git -C "$ROOT" rev-parse --verify -q HEAD >/dev/null 2>&1 || { echo "git cannot read HEAD"; return; }
  git -C "$ROOT" status --porcelain >/dev/null 2>&1 || { echo "git status fails"; return; }
  for c in tmux claude node; do
    command -v "$c" >/dev/null 2>&1 || { echo "cannot find $c"; return; }
  done
}

# Number of panes in $1 that run something other than a bare shell.
running() {
  tmux list-panes -t "$1" -F '#{pane_current_command}' 2>/dev/null | grep -Evc '^(-?(bash|zsh|sh))?$'
}

fleet_problem() {
  local n
  tmux has-session -t shogun 2>/dev/null || { echo "no shogun session"; return; }
  n=$(running shogun:main)
  [ "$n" -ge 1 ] || { echo "the shogun is not running"; return; }
  n=$(running multiagent:agents)
  [ "$n" -eq "$AGENTS" ] || { echo "agents running: $n of $AGENTS"; return; }
}

case "${1:-}" in
  verify|resume) ;;
  *) echo "usage: wsl_resume.sh verify | resume" >&2; exit 2 ;;
esac

why=$(check)
[ -z "$why" ] || fail "$why"

if [ "$1" = verify ]; then
  answer "ok $(date +%s)$(root_gb)" || { echo "cannot write $OUT" >&2; exit 1; }
  notify
  exit 0
fi

cd "$ROOT" || fail "no project folder"
# The departure script kills existing sessions, so never run it over a fleet that is already there.
if ! tmux has-session -t multiagent 2>/dev/null; then
  # Without this the script ends in "tmux attach" and would not return here.
  SHUTSUJIN_NO_ATTACH=1 bash ./shutsujin_departure.sh
  rc=$?
  [ "$rc" -eq 0 ] || fail "departure exit $rc"
fi

end=$(($(date +%s) + WAIT))
while why=$(fleet_problem); [ -n "$why" ] && [ "$(date +%s)" -lt "$end" ]; do sleep 5; done
[ -z "$why" ] || fail "$why"

answer "ok $(date +%s)$(root_gb)" || { echo "cannot write $OUT" >&2; exit 1; }
notify
if [ -t 0 ]; then exec tmux attach-session -t shogun; fi
exit 0
