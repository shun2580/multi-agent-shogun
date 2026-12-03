#!/usr/bin/env bats
# ═══════════════════════════════════════════════════════════════
# E2E: a /clear held back from a working agent is delivered later
# ═══════════════════════════════════════════════════════════════
# Runs the real inbox_watcher.sh against a disposable tmux pane with a fake CLI:
#   A: working -> clear_command -> held -> idle -> resent -> delivery confirmed
#   B: still working past the overdue limit -> reported once to the supervisor inbox,
#      and still delivered once the agent turns idle
#   C: the resend is started but fails (a leftover "inbox1" on the input line) -> reported once,
#      not retried while the leftover stays, delivered once the line is empty
#   D: idle but other text sits in the input box -> not resent, reported once when overdue,
#      delivered once the box is empty
#
# The watcher reads only the settings.yaml written by this file into the temporary root.
# ═══════════════════════════════════════════════════════════════

# bats file_tags=e2e

load "../test_helper/bats-support/load"
load "../test_helper/bats-assert/load"

E2E_HELPERS_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/helpers" && pwd)"
source "$E2E_HELPERS_DIR/setup.bash"
source "$E2E_HELPERS_DIR/assertions.bash"
source "$E2E_HELPERS_DIR/tmux_helpers.bash"

AGENT="ashigaru1"

# Knob that shortens the overdue limit of a held /clear (seconds).
OVERDUE_ENV="CLEAR_DEFER_OVERDUE_SEC"

BUSY_SKIP_LINE="[SKIP] Agent $AGENT is busy — /clear (clear_command) deferred to next cycle"
DEFER_LINE="[CLEAR-DEFER] agent=$AGENT"
RESEND_LINE="[CLEAR-RESEND] agent=$AGENT held="
OVERDUE_LINE="[CLEAR-OVERDUE] agent=$AGENT held="
FAIL_LINE="[CLEAR-RESEND-FAIL] agent=$AGENT rc="
SEND_LINE="[SEND-KEYS] Sending CLI command to $AGENT (claude): /clear"
OK_LINE="[DELIVERY-OK] agent=$AGENT port=cli-command:/clear"

setup_file() {
    # a missing prerequisite is a failure, not a skip
    command -v tmux >/dev/null || return 1
    command -v inotifywait >/dev/null || return 1
    python3 -c "import yaml" || return 1

    e2e_require_disposable || return 1
    setup_e2e_session 1

    # Replace the copied settings with this test's own before any watcher starts.
    cat > "$E2E_QUEUE/config/settings.yaml" <<'EOF'
delivery_verify:
  mode: enforce
  agents: []
EOF
}

teardown_file() {
    teardown_e2e_session
}

setup() {
    reset_queues
    echo "messages:" > "$E2E_QUEUE/queue/inbox/$AGENT.yaml"
    # a pending command lives under logs/ or the state dir; reset_queues touches neither
    rm -rf "${E2E_QUEUE:?E2E_QUEUE unset}/logs"

    CASE_DIR="$(mktemp -d "${E2E_SCRATCH:?E2E_SCRATCH unset}/clear_defer_XXXXXX")"
    CTL_DIR="$CASE_DIR/ctl"
    FLAG_DIR="$CASE_DIR/flags"
    LOG="$CASE_DIR/watcher.log"
    mkdir -p "$CTL_DIR" "$FLAG_DIR" "$CASE_DIR/state"
    : > "$CTL_DIR/received"
    touch "$CTL_DIR/busy"
    WATCHER_PID=""

    PANE="$(tmux new-window -d -P -F '#{pane_id}' -t "${E2E_SESSION}:" \
        "env IDLE_FLAG_DIR='$FLAG_DIR' MOCK_AGENT_ID=$AGENT MOCK_PROJECT_ROOT='$E2E_QUEUE' MOCK_CTL_DIR='$CTL_DIR' bash '$PROJECT_ROOT/tests/e2e/mock_behaviors/framed_claude_cli.sh'")"
    [ -n "$PANE" ]
    tmux set-option -p -t "$PANE" @agent_id "$AGENT"
    tmux set-option -p -t "$PANE" @agent_cli "claude"
    wait_for_pane_text "$PANE" "esc to interrupt" 10
}

teardown() {
    if [ -n "${WATCHER_PID:-}" ]; then
        stop_inbox_watcher "$WATCHER_PID"
    fi
    # Show the relevant watcher lines in the test output: the temporary root is deleted afterwards.
    if [ -f "${LOG:-}" ]; then
        echo "# --- watcher log: $BATS_TEST_DESCRIPTION" >&3
        grep -E '\[CLEAR-|\[DELIVERY-|\[SEND-KEYS\] Sending CLI command|is busy — /clear \(clear_command\)' "$LOG" \
            | sed 's/^/#   /' >&3 || true
        echo "#   lines typed into the pane: $(tr '\n' '|' < "$CTL_DIR/received" | cut -c1-160)" >&3
    fi
}

# start_watcher [overdue_seconds]
start_watcher() {
    local overdue="${1:-600}"
    WATCHER_PID=$(
        env IDLE_FLAG_DIR="$FLAG_DIR" BUSYGUARD_STATE_DIR="$CASE_DIR/state" \
            BUSYGUARD_NOTIFY_CMD=true INOTIFY_TIMEOUT=2 "$OVERDUE_ENV=$overdue" \
            bash "$E2E_QUEUE/scripts/inbox_watcher.sh" "$AGENT" "$PANE" claude \
            > "$LOG" 2>&1 3>&- &
        echo $!
    )
    wait_for_log "File watch backend" 15
    sleep 2
}

send_clear_command() {
    bash "$E2E_QUEUE/scripts/inbox_write.sh" "$AGENT" "/clear" "clear_command" "karo"
}

become_idle() {
    rm -f "${CTL_DIR:?}/busy"
}

wait_for_log() {
    local pattern="$1" timeout="${2:-20}" elapsed=0
    while [ "$elapsed" -lt "$timeout" ]; do
        grep -qF -- "$pattern" "$LOG" 2>/dev/null && return 0
        sleep 1
        elapsed=$((elapsed + 1))
    done
    echo "TIMEOUT: '$pattern' not in the watcher log after ${timeout}s" >&2
    tail -15 "$LOG" >&2
    return 1
}

count_log() {
    grep -cF -- "$1" "$LOG" || true
}

count_typed_clear() {
    grep -cx '/clear' "$CTL_DIR/received" || true
}

# count_notices [task_id_prefix] — notices the watcher put into the supervisor inbox
count_notices() {
    python3 - "$E2E_QUEUE/queue/inbox/karo.yaml" "${1:-}" <<'PY'
import sys, yaml
with open(sys.argv[1], encoding="utf-8") as f:
    data = yaml.safe_load(f) or {}
print(sum(1 for m in (data.get("messages") or [])
          if m.get("from") == "inbox_watcher" and str(m.get("task_id") or "").startswith(sys.argv[2])))
PY
}

pending_file() {
    echo "$CASE_DIR/state/$AGENT.clear_pending"
}

# The pending entry is removed once the whole send has returned, which is after the delivery
# check: the watcher still waits for the idle prompt and types the startup prompt.
wait_for_pending_gone() {
    local timeout="${1:-60}" elapsed=0
    while [ "$elapsed" -lt "$timeout" ]; do
        [ -e "$(pending_file)" ] || return 0
        sleep 1
        elapsed=$((elapsed + 1))
    done
    echo "TIMEOUT: $(pending_file) still there after ${timeout}s" >&2
    return 1
}

# assert_log_order <pattern>... — each pattern appears on a later line than the one before
assert_log_order() {
    local pos=0 pat next
    for pat in "$@"; do
        next=$(grep -nF -- "$pat" "$LOG" | awk -F: -v p="$pos" '$1 > p { print $1; exit }')
        if [ -z "$next" ]; then
            echo "ORDER: '$pat' not found after line $pos" >&2
            return 1
        fi
        pos="$next"
    done
}

# the first line matching $2 must not come before the first line matching $1
assert_not_before() {
    local first second
    first=$(grep -nF -- "$1" "$LOG" | head -1 | cut -d: -f1)
    second=$(grep -nF -- "$2" "$LOG" | head -1 | cut -d: -f1)
    [ -n "$first" ] && [ -n "$second" ] && [ "$second" -gt "$first" ]
}

@test "E2E-CLEAR-DEFER-A: clear_command held while working is resent and delivered once idle" {
    start_watcher
    send_clear_command

    wait_for_log "$BUSY_SKIP_LINE" 20
    # stays working for several watcher cycles: nothing may be typed
    sleep 6
    [ "$(count_log "$SEND_LINE")" -eq 0 ]
    [ "$(count_typed_clear)" -eq 0 ]
    [ -f "$(pending_file)" ]

    become_idle

    wait_for_log "$RESEND_LINE" 30
    wait_for_log "$OK_LINE" 30
    assert_log_order "$DEFER_LINE" "$RESEND_LINE" "$SEND_LINE" "$OK_LINE"
    assert_not_before "$RESEND_LINE" "$SEND_LINE"

    # delivered exactly once, the pending entry is cleared, and nothing to report
    wait_for_pending_gone
    sleep 8
    [ "$(count_typed_clear)" -eq 1 ]
    [ "$(count_log "$RESEND_LINE")" -eq 1 ]
    [ "$(count_log "$OVERDUE_LINE")" -eq 0 ]
    [ "$(count_log "$FAIL_LINE")" -eq 0 ]
    [ "$(count_notices)" -eq 0 ]
}

@test "E2E-CLEAR-DEFER-B: a clear_command held past the limit is reported once and still delivered later" {
    start_watcher 6
    send_clear_command

    wait_for_log "$BUSY_SKIP_LINE" 20
    wait_for_log "$OVERDUE_LINE" 40
    assert_log_order "$DEFER_LINE" "$OVERDUE_LINE"

    # several more cycles while still working: no second notice, nothing typed
    sleep 10
    [ "$(count_log "$OVERDUE_LINE")" -eq 1 ]
    [ "$(count_notices)" -eq 1 ]
    [ "$(count_log "$SEND_LINE")" -eq 0 ]
    [ "$(count_typed_clear)" -eq 0 ]

    become_idle
    wait_for_log "$OK_LINE" 30
    assert_log_order "$DEFER_LINE" "$OVERDUE_LINE" "$RESEND_LINE" "$SEND_LINE" "$OK_LINE"
    wait_for_pending_gone
    [ "$(count_typed_clear)" -eq 1 ]
    [ "$(count_notices)" -eq 1 ]
}

@test "E2E-CLEAR-DEFER-C: a failed resend is reported once and delivered after the line is empty" {
    start_watcher
    send_clear_command

    wait_for_log "$BUSY_SKIP_LINE" 20

    # a leftover nudge reads as idle, but /clear must not be appended to it
    echo "inbox1" > "$CTL_DIR/residue"
    become_idle

    wait_for_log "$FAIL_LINE" 30
    assert_log_order "$DEFER_LINE" "$RESEND_LINE" "$FAIL_LINE"

    # several more cycles with the leftover still there: no further attempt (each attempt
    # sends C-c) and no second notice
    sleep 10
    [ "$(count_log "$FAIL_LINE")" -eq 1 ]
    [ "$(count_log "$SEND_LINE")" -eq 1 ]
    [ "$(count_typed_clear)" -eq 0 ]
    [ "$(count_log "$OK_LINE")" -eq 0 ]
    [ "$(count_notices heldcommand_)" -eq 1 ]
    [ "$(count_notices)" -eq 1 ]
    [ -f "$(pending_file)" ]

    # once the input line is empty the command goes out without waiting for the retry spacing
    rm -f "${CTL_DIR:?}/residue"
    wait_for_log "$OK_LINE" 30
    assert_log_order "$DEFER_LINE" "$RESEND_LINE" "$FAIL_LINE" "$RESEND_LINE" "$SEND_LINE" "$OK_LINE"
    wait_for_pending_gone
    [ "$(count_typed_clear)" -eq 1 ]
    [ "$(count_notices)" -eq 1 ]
}

@test "E2E-CLEAR-DEFER-D: other text in the input box holds the clear_command until the box is empty" {
    start_watcher 6
    send_clear_command

    wait_for_log "$BUSY_SKIP_LINE" 20

    # the agent turns idle with somebody's text left in the input box
    echo "half typed note" > "$CTL_DIR/residue"
    become_idle

    wait_for_log "$OVERDUE_LINE" 40
    sleep 8
    [ "$(count_log "$RESEND_LINE")" -eq 0 ]
    [ "$(count_log "$SEND_LINE")" -eq 0 ]
    [ "$(count_typed_clear)" -eq 0 ]
    [ "$(count_log "$OVERDUE_LINE")" -eq 1 ]
    [ "$(count_notices)" -eq 1 ]
    [ -f "$(pending_file)" ]

    rm -f "${CTL_DIR:?}/residue"
    wait_for_log "$OK_LINE" 30
    assert_log_order "$DEFER_LINE" "$OVERDUE_LINE" "$RESEND_LINE" "$SEND_LINE" "$OK_LINE"
    wait_for_pending_gone
    [ "$(count_typed_clear)" -eq 1 ]
    [ "$(count_notices)" -eq 1 ]
}
