#!/usr/bin/env bash
# framed_claude_cli.sh — fake Claude CLI pane with a framed input box, driven by files.
#
# mock_cli.sh switches between busy and idle on its own timers and draws no frame around its
# input line. Tests that need to decide *when* the agent becomes idle, and need the watcher's
# delivery check to read an empty input box, use this script instead.
#
# Environment:
#   MOCK_AGENT_ID      agent id
#   MOCK_PROJECT_ROOT  project root holding queue/
#   MOCK_CTL_DIR       control directory:
#                        busy      exists  -> show the working screen and read no input
#                        residue   content -> text left in the input box while idle
#                        received  every line submitted to this pane is appended here
#   IDLE_FLAG_DIR      where the idle flag is created (as the real Stop hook does)

# The watcher sends C-c before /clear; a real CLI survives it and does not draw "^C".
trap '' INT
stty -echoctl 2>/dev/null || true

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
set +euo pipefail

: "${MOCK_AGENT_ID:?}" "${MOCK_PROJECT_ROOT:?}" "${MOCK_CTL_DIR:?}" "${IDLE_FLAG_DIR:?}"

INBOX_FILE="$MOCK_PROJECT_ROOT/queue/inbox/${MOCK_AGENT_ID}.yaml"
IDLE_FLAG="$IDLE_FLAG_DIR/shogun_idle_${MOCK_AGENT_ID}"
RULE="────────────────────────────────────────"

draw_idle() {
    printf '\033[2J\033[H'
    printf '[framed mock] ready\n\n\n\n'
    printf '%s\n❯ %s\n%s\n  ? for shortcuts' "$RULE" "$1" "$RULE"
    # put the cursor back on the input line so typed text is echoed inside the box
    printf '\033[2A\r\033[2C'
}

draw_busy() {
    printf '\033[2J\033[H'
    printf '✶ Working… (%ss • esc to interrupt)\n\n' "$1"
    printf '%s\n❯ \n%s\n  esc to interrupt' "$RULE" "$RULE"
}

state=""
ticks=0
while true; do
    if [ -e "$MOCK_CTL_DIR/busy" ]; then
        if [ "$state" != "busy" ]; then
            # Removed once, like the real hook: the watcher may recreate the flag while the
            # screen still shows work in progress.
            rm -f "$IDLE_FLAG"
            state="busy"
            ticks=0
        fi
        draw_busy "$((ticks / 2))"
        ticks=$((ticks + 1))
        sleep 0.5
        continue
    fi

    residue=""
    [ -f "$MOCK_CTL_DIR/residue" ] && residue="$(cat "$MOCK_CTL_DIR/residue")"
    if [ "$state" != "idle:$residue" ]; then
        draw_idle "$residue"
        touch "$IDLE_FLAG"
        state="idle:$residue"
    fi

    # The tty hands over a line only once Enter arrives, so a timed-out read loses nothing.
    if IFS= read -r -t 0.5 line; then
        if [ -n "$line" ]; then
            printf '%s\n' "$line" >> "$MOCK_CTL_DIR/received"
            case "$line" in
                "Session Start"*|inbox*) inbox_mark_all_read "$INBOX_FILE" ;;
            esac
        fi
        state=""
    fi
done
