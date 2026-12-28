#!/usr/bin/env bash
# night_hold.sh "<text>" — stand-in for the "tell the coordinator" command of the cleanup tools while the night run
# cleans up (scripts/wsl_cleanup.sh sets it). The letter would be unread mail and break the quiet the run waits for,
# so it is written down and goes out after the window in one message (lib/night_quiet.sh, inbox_watcher.sh).
# If it cannot be written down it is sent at once: a late run is better than a lost notice.
set -u
ROOT="${NIGHT_HOLD_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=/dev/null
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/night_quiet.sh"
text="${1:-}"
[ -n "$text" ] || exit 2
night_quiet_hold "$ROOT" "$(date +%s)" letter "$text" && exit 0
exec bash "$ROOT/scripts/inbox_write.sh" karo "$text" info night_hold
