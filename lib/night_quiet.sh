#!/usr/bin/env bash
# night_quiet.sh — hold back "nothing to do" prompts while the disks are packed at night (cmd_541).
#
# The night run stops WSL only after 30 minutes without unread messages or pane output. A prompt that only says
# "everybody is idle" wakes the coordinator and breaks that. With features.night_quiet on, such prompts are held
# inside the window below and reported once, in one message, after it. Messages between seats, stalled or frozen
# seats, failures and anomalies, and the owner's messages are never held.
#
# The window is written here and nowhere else.
NIGHT_QUIET_FROM="02:00"   # first held minute
NIGHT_QUIET_TO="06:00"     # first minute that is no longer held

# The limits of scripts/windows/compact-wsl.ps1 that say whether a night run can happen at all.
# tests/unit/test_night_quiet.bats compares them with that file.
NIGHT_QUIET_MIN_RECLAIM_GB=10
NIGHT_QUIET_ROOT_MIN_GB=200
NIGHT_QUIET_DOCKER_LIMIT_GB=30
NIGHT_QUIET_STATE_MAX_SEC=600   # a state file older than this: the state writer is not running

# night_quiet_flag <repo root> — on | off (no field, unreadable file, any other word: off)
night_quiet_flag() {
    local f="$1/config/settings.yaml" v
    [ -f "$f" ] || { echo off; return 0; }
    v=$(awk '
        /^features:/ { inf = 1; next }
        inf && /^[^ #\t]/ { inf = 0 }
        inf && /^[ \t]+night_quiet:/ {
            s = $0; sub(/^[ \t]+night_quiet:[ \t]*/, "", s); sub(/[ \t]*(#.*)?$/, "", s); gsub(/["\047]/, "", s); print s; exit
        }
    ' "$f" 2>/dev/null) || v=""
    case "$v" in
        on|true) echo on ;;
        *) echo off ;;
    esac
}

# night_quiet_in_window <now epoch> — 0 = inside the window. A clock that cannot be read is outside it.
night_quiet_in_window() {
    local hm
    [[ "${1:-}" =~ ^[0-9]+$ ]] || return 1
    hm=$(date -d "@$1" +%H:%M 2>/dev/null) || return 1
    [[ "$hm" =~ ^[0-2][0-9]:[0-5][0-9]$ ]] || return 1
    # fixed width HH:MM: string order is time order
    if [[ "$NIGHT_QUIET_FROM" < "$NIGHT_QUIET_TO" ]]; then
        [[ ! "$hm" < "$NIGHT_QUIET_FROM" && "$hm" < "$NIGHT_QUIET_TO" ]]
    else
        [[ ! "$hm" < "$NIGHT_QUIET_FROM" || "$hm" < "$NIGHT_QUIET_TO" ]]
    fi
}

_night_quiet_gb() { # <file> — whole GB of its size, or nothing
    local b
    b=$(stat -c %s "$1" 2>/dev/null) || return 1
    echo $((b / 1073741824))
}

# night_quiet_run_possible <now epoch> — 1 only when it is certain that no night run can happen:
# no state file or an old one (the run never sees a quiet camp), or nothing worth packing
# (estimate under the line, / already grown back, Docker disk under its limit). Anything unclear: 0.
night_quiet_run_possible() {
    local now="$1" state="${NIGHT_QUIET_STATE_FILE:-/mnt/c/WSL/wsl-state.txt}"
    local used since at target after mtime size root docker
    mtime=$(stat -c %Y "$state" 2>/dev/null) || return 1
    [ "$((now - mtime))" -le "$NIGHT_QUIET_STATE_MAX_SEC" ] || return 1
    root="${NIGHT_QUIET_ROOT_GB:-$(df -B1 / 2>/dev/null | awk 'NR==2{print int($2/1073741824)}')}"
    if [[ "$root" =~ ^[0-9]+$ ]] && [ "$root" -lt "$NIGHT_QUIET_ROOT_MIN_GB" ]; then return 0; fi
    docker=$(_night_quiet_gb "${NIGHT_QUIET_DOCKER_DISK:-/mnt/c/Users/user/AppData/Local/Docker/wsl/disk/docker_data.vhdx}") || docker=0
    [ "$docker" -le "$NIGHT_QUIET_DOCKER_LIMIT_GB" ] || return 0
    read -r used since at target after < "$state" || true
    # three fields: the run cannot estimate and stops nothing for the Ubuntu disk
    [[ "${after:-}" =~ ^[0-9]{1,15}$ ]] || return 1
    size=$(stat -c %s "${NIGHT_QUIET_UBUNTU_DISK:-/mnt/c/WSL/Ubuntu/ext4.vhdx}" 2>/dev/null) || return 0
    [ "$((size - after))" -ge "$((NIGHT_QUIET_MIN_RECLAIM_GB * 1073741824))" ]
}

# night_quiet_active <repo root> <now epoch> — 0 = hold the prompt
night_quiet_active() {
    [ "$(night_quiet_flag "$1")" = on ] || return 1
    night_quiet_in_window "$2" || return 1
    night_quiet_run_possible "$2"
}

# night_quiet_file <repo root> — what was held, one line each: <epoch> TAB <kind> TAB <text>
night_quiet_file() { echo "${NIGHT_QUIET_HELD_FILE:-$1/logs/night_quiet/held.tsv}"; }

# night_quiet_hold <repo root> <now epoch> <kind> <text> — 0 = written down
night_quiet_hold() {
    local f text
    f=$(night_quiet_file "$1")
    text=$(printf '%s' "$4" | tr '\t\n\r' '   ')
    mkdir -p "${f%/*}" 2>/dev/null || return 1
    (
        flock -w 5 9 || exit 1
        printf '%s\t%s\t%s\n' "$2" "$3" "$text" >> "$f"
    ) 9> "$f.lock" 2>/dev/null
}
