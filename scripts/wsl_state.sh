#!/usr/bin/env bash
# Writes one line for the Windows side: "<used_bytes> <quiet_since> <written_at>".
# quiet_since is 0 while anything is going on. The Windows script treats a stale file as "not quiet".
# usage: wsl_state.sh [--check | --loop]
#   --check  print why it is (not) quiet and write nothing
#   --loop   write every 60 seconds (one instance only)
set -u
ROOT="${WSL_STATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
OUT="${WSL_STATE_FILE:-/mnt/c/WSL/wsl-state.txt}"
LOADFILE="${WSL_STATE_LOADAVG:-/proc/loadavg}"
PANE_QUIET=600     # no pane output for this long
CLIENT_QUIET=1800  # no key press from a person for this long
GAP=180            # a longer gap between writes restarts the quiet period

now() { printf '%s\n' "${WSL_STATE_NOW:-$(date +%s)}"; }

flag_on() {
  grep -Eq '^[[:space:]]+wsl_state_write:[[:space:]]*on([[:space:]]|#|$)' "$ROOT/config/settings.yaml" 2>/dev/null
}

# Names under cli.agents in config/settings.yaml.
seats() {
  awk '
    /^[^ \t#]/ { cli = ($0 ~ /^cli:/); ag = 0; next }
    cli && /^  [^ #]/ { ag = ($0 ~ /^  agents:[ \t\r]*(#.*)?$/); next }
    cli && ag && /^    [A-Za-z0-9_]+:/ { sub(/:.*/, ""); sub(/^ +/, ""); print }
  ' "$ROOT/config/settings.yaml" 2>/dev/null
}

# look <file> <pattern> <reason>: a missing file is fine, an unreadable one counts.
look() {
  [ -e "$1" ] || return 0
  grep -Eq "$2" "$1" 2>/dev/null
  case $? in
    0) echo "$3" ;;
    1) ;;
    *) echo "a seat file is unreadable" ;;
  esac
}

# Prints every reason against stopping WSL. Anything unreadable counts as a reason.
reasons() {
  local t f age load out rc list
  t=$(now)
  [ -e "$ROOT/queue/.wsl_hold" ] && echo "hold file"

  # Only the seats of today's line-up count. Other files (old trials) stay as they are and are ignored.
  list=$(seats)
  [ -n "$list" ] || echo "seat list unreadable"
  [ -d "$ROOT/queue/tasks" ] || echo "task folder unreadable"
  [ -d "$ROOT/queue/inbox" ] || echo "inbox unreadable"
  for f in $(printf '%s\n' $list shogun karo gunshi | sort -u); do
    look "$ROOT/queue/tasks/$f.yaml" "^[[:space:]]*status:[[:space:]]*[\"']?(assigned|in_progress)" "open task"
    look "$ROOT/queue/inbox/$f.yaml" '^[[:space:]-]*read:[[:space:]]*false' "unread inbox"
  done | sort -u

  f="$ROOT/queue/shogun_to_karo.yaml"
  if [ -r "$f" ]; then
    grep -Eq "^[[:space:]]*status:[[:space:]]*[\"']?(pending|new)([\"' ]|$)" "$f" && echo "cmd not yet taken"
  else
    echo "cmd list unreadable"
  fi

  # No tmux server means no panes; that is not a reason.
  if out=$(tmux list-windows -a -F '#{window_activity}' 2>/dev/null); then
    age=$(printf '%s\n' "$out" | sort -n | tail -n 1)
    [ -n "$age" ] && [ $((t - age)) -lt "$PANE_QUIET" ] && echo "a pane wrote output recently"
  fi
  if out=$(tmux list-clients -F '#{client_activity}' 2>/dev/null); then
    age=$(printf '%s\n' "$out" | sort -n | tail -n 1)
    [ -n "$age" ] && [ $((t - age)) -lt "$CLIENT_QUIET" ] && echo "a person typed recently"
  fi

  load=$(awk '{print ($2 < 1.0) ? "low" : "high"}' "$LOADFILE" 2>/dev/null)
  [ "$load" = low ] || echo "load is not low"

  # A daemon that is down has no containers; a daemon that hangs is unknown.
  out=$(timeout "${WSL_STATE_DOCKER_TIMEOUT:-10}" docker ps -q 2>/dev/null)
  rc=$?
  if [ "$rc" -eq 124 ]; then
    echo "docker does not answer"
  elif [ "$rc" -eq 0 ] && [ -n "$out" ]; then
    echo "containers are running"
  fi
}

write_once() {
  local t used since=0 prev_since prev_at why
  flag_on || return 0
  t=$(now)
  used=$(df -B1 --output=used / 2>/dev/null | tail -n 1 | tr -d ' ')
  case "$used" in ''|*[!0-9]*) return 1 ;; esac
  why=$(reasons)
  if [ -z "$why" ]; then
    since=$t
    if [ -r "$OUT" ]; then
      read -r _ prev_since prev_at _ < "$OUT" || true
      case "${prev_since:-x}${prev_at:-x}" in
        *[!0-9]*) : ;;
        *) [ "$prev_since" -gt 0 ] && [ $((t - prev_at)) -le "$GAP" ] && since=$prev_since ;;
      esac
    fi
  fi
  # Written straight into the file: no other name may appear in C:\WSL. A reader that catches it
  # empty or cut off finds no quiet period in it and takes it as "not quiet".
  printf '%s %s %s\n' "$used" "$since" "$t" > "$OUT"
}

case "${1:-}" in
  --check)
    why=$(reasons)
    if [ -z "$why" ]; then echo "quiet"; else printf 'not quiet: %s\n' "$why"; fi
    ;;
  --loop)
    flag_on || exit 0
    exec 9> "$ROOT/queue/.wsl_state.lock"
    flock -n 9 || exit 0
    while flag_on; do write_once; sleep 60 9>&-; done
    ;;
  '') write_once ;;
  *) echo "usage: wsl_state.sh [--check | --loop]" >&2; exit 2 ;;
esac
