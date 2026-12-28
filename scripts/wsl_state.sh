#!/usr/bin/env bash
# Writes one line for the Windows side: "<used_bytes> <quiet_since> <written_at> <first_gb> <after_bytes>".
# first_gb is the size in GB the shrink of / is first asked for (the Windows side goes up from what the tool
# answers), after_bytes the size the virtual disk is expected to have after the shrink and the grow back to
# GROW_GB (the high side). When the two cannot be told (or a shrink would not be safe), the line has the
# first three only and nothing is stopped.
# used_bytes is the size of the 1 MiB slots of / that hold at least one used block, not what df
# calls used: a compact of the virtual disk cannot give back a slot with even one used block in it.
# If it cannot be counted, nothing is written, so the Windows side sees a stale file and waits.
# quiet_since is 0 while anything is going on. The Windows script treats a stale file as "not quiet".
# usage: wsl_state.sh [--check | --loop]
#   --check  print why it is (not) quiet and write nothing
#   --loop   write every 60 seconds (one instance only)
set -u
ROOT="${WSL_STATE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
OUT="${WSL_STATE_FILE:-/mnt/c/WSL/wsl-state.txt}"
LOADFILE="${WSL_STATE_LOADAVG:-/proc/loadavg}"
MOUNTS="${WSL_STATE_MOUNTS:-/proc/mounts}"
EXT4DIR="${WSL_STATE_EXT4DIR:-/proc/fs/ext4}"
PANE_QUIET=600     # no pane output for this long
CLIENT_QUIET=1800  # no key press from a person for this long
GAP=180            # a longer gap between writes restarts the quiet period

now() { printf '%s\n' "${WSL_STATE_NOW:-$(date +%s)}"; }

flag_on() {
  grep -Eq '^[[:space:]]+wsl_state_write:[[:space:]]*on([[:space:]]|#|$)' "$ROOT/config/settings.yaml" 2>/dev/null
}

# The figures of the repack, in one place. GB is 1024 based.
FIRST_RATIO=1.25     # size first asked for: contents x this. The tool refuses it if it is too small
# AFTER_RATIO is set from the first real run (2026-12-29: the disk went from 131.0 to 52.5 GB; U was 52.0 GB
# at the judgement just before the stop, so size after / U = 1.01), plus about a tenth to spare because that
# is one measurement only (the trial runs gave up to 1.26). Only this line changes; nothing has to be
# installed on Windows again.
AFTER_RATIO=1.10     # size after the repack as a multiple of U below
FIRST_MAX_GB=200     # above this there is not enough room to shrink safely: no estimate
GROW_GB=256          # the virtual size after growing back
INODE_BYTES=256      # one entry of the inode table
INODES_PER_GB=65536  # 8192 inodes in each 128 MiB block group
INODE_SPARE=1.2      # the shrunk file system keeps 20% more inodes than are used now

# Prints "<used_bytes>" or "<used_bytes> <first_gb> <after_bytes>"; fails if the used slots cannot be told.
# used_bytes is the size of the 1 MiB slots of / that are not completely free. The other two need the
# inode counts too; without them only the first is printed.
#   contents = used blocks - the inode tables of now
#   first    = contents x FIRST_RATIO, at least what holds the used inodes
#   U        = contents + the inode tables of a GROW_GB file system (4 GB)
#   after    = U x AFTER_RATIO. An estimate from where the blocks are now is not mixed in: taking the
#              smaller of the two told too little to give back on the real disk
# mb_groups lists the free buddy chunks of each block group by order (2^0 .. 2^13 blocks); with 4 KiB
# blocks an order 8 chunk or larger is a whole, aligned, free 1 MiB slot or several of them.
figures() {
  local dev size blocks itotal ifree
  dev=$(awk '$2 == "/" && $3 == "ext4" { d = $1 } END { sub(/.*\//, "", d); print d }' "$MOUNTS" 2>/dev/null)
  [ -n "$dev" ] || return 1
  read -r size blocks itotal ifree < <(stat -f -c '%S %b %c %d' / 2>/dev/null)
  [ "${size:-}" = 4096 ] || return 1
  case "${blocks:-x}" in *[!0-9]*) return 1 ;; esac
  case "${itotal:-x}${ifree:-x}" in *[!0-9]*) itotal=0 ifree=0 ;; esac
  awk -v blocks="$blocks" -v itotal="${itotal:-0}" -v ifree="${ifree:-0}" \
      -v k="$FIRST_RATIO" -v after="$AFTER_RATIO" -v max="$FIRST_MAX_GB" \
      -v grow="$GROW_GB" -v ibytes="$INODE_BYTES" -v ipg="$INODES_PER_GB" -v spare="$INODE_SPARE" '
    function ceil(x) { return (x > int(x)) ? int(x) + 1 : int(x) }
    /^#group:/ { header = 1; next }
    /^#[0-9]+[ \t]*:/ {
      line = $0; sub(/^#/, "", line); split(line, p, /[:\[\]]/)
      if (p[1] + 0 != groups) bad = 1
      split(p[2], head, " "); n = split(p[3], c, " ")
      sum = 0; free_slots = 0
      for (i = 1; i <= n; i++) {
        sum += c[i] * 2 ^ (i - 1)
        if (i > 8) free_slots += c[i] * 2 ^ (i - 9)
      }
      if (n < 9 || sum != head[1]) bad = 1
      total_used += 32768 - head[1]; total_slots += 128 - free_slots
      groups++
    }
    END {
      # every group of the file system must be there, else a cut off read looks nearly empty
      if (!header || bad || !groups || groups * 32768 < blocks) exit 1
      printf "%.0f", total_slots * 1048576
      if (itotal + 0 > 0 && ifree + 0 <= itotal + 0) {
        gib = 1073741824
        data = total_used / 262144 - itotal * ibytes / gib      # 4 KiB blocks in a GB
        first = ceil(data * k)
        floor_gb = ceil((itotal - ifree) * spare / ipg)
        if (floor_gb > first) first = floor_gb
        # 8 block groups in a GB: a size not below the virtual size of now would grow the disk
        if (data > 0 && first <= max && first < groups / 8)
          printf " %d %.0f", first, (data + grow * ipg * ibytes / gib) * after * gib
      }
      printf "\n"
    }
  ' "$EXT4DIR/$dev/mb_groups" 2>/dev/null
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
  local t figs used first est since=0 prev_since prev_at why
  flag_on || return 0
  t=$(now)
  figs=$(figures) || return 1
  read -r used first est <<< "$figs"
  case "$used" in ''|*[!0-9]*) return 1 ;; esac
  case "${first:-x}" in *[!0-9]*) first="" ;; esac
  case "${est:-x}" in *[!0-9]*) first="" ;; esac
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
  printf '%s %s %s%s\n' "$used" "$since" "$t" "${first:+ $first $est}" > "$OUT"
}

case "${1:-}" in
  --check)
    why=$(reasons; figures >/dev/null || echo "used space unreadable")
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
