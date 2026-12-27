#!/usr/bin/env bash
# idle_seats_ack.sh — the coordinator's answer to the idle-seats notice of scripts/inbox_watcher.sh
#
# Usage: bash scripts/idle_seats_ack.sh "<why nothing can be dispatched>" <HH:MM>
#   HH:MM = the next time something can be dispatched (local time). The notice stays quiet until then,
#   three hours at most. It comes back earlier when the set of open commands changes.
#
# Appends one line "<now epoch>\t<until epoch>\t<reason>" to
# ${BUSYGUARD_STATE_DIR:-<repo>/logs/watcher_busy}/idle_seats_ack.tsv. The watcher reads the last line.
# env: IDLE_SEATS_ACK_NOW (epoch seconds, tests only)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="${BUSYGUARD_STATE_DIR:-${SCRIPT_DIR}/logs/watcher_busy}"
MAX_SEC=10800

die() { echo "idle_seats_ack.sh: $*" >&2; exit 1; }

[ "$#" -eq 2 ] || die 'usage: idle_seats_ack.sh "<reason>" <HH:MM>'
reason=$(printf '%s' "$1" | tr '\t\r\n' '   ')
[ -n "${reason// /}" ] || die "the reason is empty"
[[ "$2" =~ ^([01]?[0-9]|2[0-3]):[0-5][0-9]$ ]] || die "the time has to be HH:MM (got: $2)"

now="${IDLE_SEATS_ACK_NOW:-$(date +%s)}"
day=$(date -d "@${now}" +%F)
until_=$(date -d "${day} $2" +%s)
[ "$until_" -gt "$now" ] || until_=$((until_ + 86400))
# more than twelve hours ahead means a time that has already passed today
[ "$((until_ - now))" -le 43200 ] || die "$2 has already passed"
if [ "$((until_ - now))" -gt "$MAX_SEC" ]; then
    until_=$((now + MAX_SEC))
    echo "idle_seats_ack.sh: cut to three hours" >&2
fi

mkdir -p "$STATE_DIR"
printf '%s\t%s\t%s\n' "$now" "$until_" "$reason" >> "${STATE_DIR}/idle_seats_ack.tsv"
echo "quiet until $(date -d "@${until_}" +%H:%M)"
