#!/usr/bin/env bash
# Run inside Ubuntu by the unprivileged Windows helper task after a compaction.
# usage: wsl_resume.sh verify | resume
#   verify  check the disk and the tools, then write "ok <time>" or "ng <time> <why>"
#   resume  the same check, start the fleet, and write "ok" only when the fleet is up
# A failure is also appended to compact.FAILED, which the 'shogun' function shows in red.
set -u
ROOT="${WSL_STATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
OUT="${WSL_RESUME_FILE:-/mnt/c/WSL/resume.txt}"
MARK="${WSL_RESUME_MARK:-/mnt/c/WSL/compact.FAILED}"
WAIT="${WSL_RESUME_WAIT:-60}"   # seconds to wait for every seat to be running
AGENTS=9                        # panes of multiagent:agents (shutsujin_departure.sh)

# "wsl.exe ... bash -lc" does not read ~/.bashrc, which is where the claude path comes from.
export PATH="$HOME/.npm-global/bin:$HOME/.local/bin:$PATH"
export LANG="${LANG:-C.UTF-8}" TERM="${TERM:-xterm-256color}"

# Written straight into the file: no other name may appear in C:\WSL.
answer() { printf '%s\n' "$1" > "$OUT"; }

fail() {
  answer "ng $(date +%s) $1" || echo "cannot write $OUT" >&2
  printf '%s fleet check failed: %s\n' "$(date +%Y-%m-%dT%H:%M:%S)" "$1" >> "$MARK" || echo "cannot write $MARK" >&2
  echo "failed: $1" >&2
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
  answer "ok $(date +%s)" || { echo "cannot write $OUT" >&2; exit 1; }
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

answer "ok $(date +%s)" || { echo "cannot write $OUT" >&2; exit 1; }
if [ -t 0 ]; then exec tmux attach-session -t shogun; fi
exit 0
