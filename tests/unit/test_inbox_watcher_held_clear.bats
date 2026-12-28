#!/usr/bin/env bats
# test_inbox_watcher_held_clear.bats
#   A /clear (clear_command) or /model (model_switch) that the watcher cannot send right away must not
#   disappear: it is kept as pending, survives a watcher restart, is sent once the pane is idle, and the
#   coordinator is told when it stays unsent too long or when a resend fails.
#
# How it is shown:
#   - the real scripts/inbox_watcher.sh is sourced with __INBOX_WATCHER_TESTING__=1; every run_watcher
#     call is a fresh bash process, so anything carried from one call to the next went through disk
#   - tmux is a shell function: the pane text comes from $SCREEN_FILE and every send-keys is logged.
#     No tmux server is touched.
#   - SCRIPT_DIR is a throw-away root under $BATS_TEST_TMPDIR (bats removes it); the real
#     scripts/inbox_write.sh is copied there, so notices land in a throw-away inbox
#   - ntfy is replaced by a file (BUSYGUARD_NOTIFY_CMD); the clock is INBOX_WATCHER_TEST_NOW

PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
WATCHER="$PROJECT_ROOT/scripts/inbox_watcher.sh"
T0=1900000000

setup() {
    ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$ROOT/config" "$ROOT/scripts" "$ROOT/queue/inbox" "$ROOT/queue/tasks" "$ROOT/flags"
    ln -s "$PROJECT_ROOT/lib" "$ROOT/lib"
    ln -s "$PROJECT_ROOT/.venv" "$ROOT/.venv"
    cp "$PROJECT_ROOT/scripts/inbox_write.sh" "$ROOT/scripts/inbox_write.sh"
    : > "$ROOT/config/settings.yaml"
    SCREEN_FILE="$ROOT/screen"
    KEYS="$ROOT/keys.log"
    : > "$KEYS"
    : > "$ROOT/ntfy.out"
    cat > "$ROOT/ntfy_copy.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$(dirname "${BASH_SOURCE[0]}")/ntfy.out"
EOF
    chmod +x "$ROOT/ntfy_copy.sh"
    printf 'task:\n  task_id: t1\n  status: assigned\n' > "$ROOT/queue/tasks/ashigaru9.yaml"

    cat > "$ROOT/harness.sh" <<'EOF'
export __INBOX_WATCHER_TESTING__=1
AGENT_ID="${HC_AGENT:-ashigaru9}"
PANE_TARGET="test:0.0"
CLI_TYPE="claude"
SCRIPT_DIR="$HC_ROOT"
INBOX="$HC_ROOT/queue/inbox/${AGENT_ID}.yaml"
LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$HC_ROOT/flags"
export BUSYGUARD_STATE_DIR="$HC_ROOT/state"
export BUSYGUARD_NOTIFY_CMD="$HC_ROOT/ntfy_copy.sh"
tmux() {
    case "$*" in
        *capture-pane*) cat "$HC_ROOT/screen" ;;
        *send-keys*)
            printf '%s\n' "${*: -1}" >> "$HC_ROOT/keys.log"
            # a test may change the screen as soon as a given key arrives
            if [ -n "${HC_ON_KEY:-}" ] && [ "${*: -1}" = "$HC_ON_KEY" ]; then printf '%b' "$HC_THEN_SCREEN" > "$HC_ROOT/screen"; fi ;;
        *show-options*) echo claude ;;
        *pane_active*) echo 0 ;;
        *list-clients*) : ;;
        *display-message*) echo "%1" ;;
    esac
    return 0
}
timeout() { shift; "$@"; }
pgrep() { return 1; }
sleep() { :; }
export -f tmux timeout pgrep sleep
source "$HC_WATCHER"
set -euo pipefail
EOF
    screen_idle
}

screen_idle()    { printf 'done.\n❯ \n' > "$SCREEN_FILE"; }
screen_working() { printf 'running...\n✻ Working… (12s)\n  ⏵⏵ bypass permissions on · esc to interrupt\n' > "$SCREEN_FILE"; }
screen_confirm() { printf ' Bash command\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n Esc to cancel · Tab to amend\n' > "$SCREEN_FILE"; }

# put_inbox <type> <content> [<type> <content> ...] — unread special messages
put_inbox() {
    local f="$ROOT/queue/inbox/${HC_AGENT:-ashigaru9}.yaml" n=0
    echo "messages:" > "$f"
    while [ "$#" -ge 2 ]; do
        n=$((n + 1))
        printf -- '- id: m%s\n  from: karo\n  type: %s\n  content: "%s"\n  read: false\n  timestamp: "2026-01-01T00:00:00"\n' "$n" "$1" "$2" >> "$f"
        shift 2
    done
}

# run_watcher <seconds after T0> <bash snippet> [VAR=value ...] — one fresh watcher process
run_watcher() {
    local at="$1" snippet="$2"; shift 2
    run env HC_ROOT="$ROOT" HC_WATCHER="$WATCHER" HC_AGENT="${HC_AGENT:-ashigaru9}" \
        INBOX_WATCHER_TEST_NOW="$((T0 + at))" BUSYGUARD_RESUME_GAP_SEC=1000000 "$@" bash -c 'source "$HC_ROOT/harness.sh"; '"$snippet"
    printf '%s\n' "$output"
}
cycle() { local at="$1"; shift; run_watcher "$at" 'process_unread timeout' "$@"; }

pending()  { [ -f "$ROOT/state/${HC_AGENT:-ashigaru9}.$1_pending" ]; }
sent()     { grep -c -x -- "$1" "$KEYS" || true; }
notices()  {
    local f="$ROOT/queue/inbox/karo.yaml"
    [ -f "$f" ] || { echo 0; return 0; }
    grep -c 'from: inbox_watcher' "$f" || true
}

@test "T-HC-01: busy agent: /clear is not sent, the message is read and the command is kept as pending" {
    put_inbox clear_command redo
    screen_working
    cycle 0
    [ "$status" -eq 0 ]
    [[ "$output" == *"[SKIP] Agent ashigaru9 is busy — /clear (clear_command) deferred to next cycle"* ]]
    [[ "$output" == *"[CLEAR-DEFER] agent=ashigaru9"* ]]
    [ "$(sent /clear)" -eq 0 ]
    grep -q 'read: true' "$ROOT/queue/inbox/ashigaru9.yaml"
    pending clear
}

@test "T-HC-02: after a restart, the pending /clear is sent once the pane is idle, then removed" {
    put_inbox clear_command redo
    screen_working
    cycle 0
    pending clear
    # still working on later cycles (new process each time): nothing sent, nothing lost
    cycle 30
    cycle 60
    [ "$(sent /clear)" -eq 0 ]
    [[ "$output" != *"[CLEAR-RESEND]"* ]]
    pending clear
    screen_idle
    cycle 90
    [ "$status" -eq 0 ]
    [[ "$output" == *"[CLEAR-RESEND] agent=ashigaru9 held=90s"* ]]
    [ "$(sent /clear)" -eq 1 ]
    ! pending clear || false
    # the normal follow-up of a sent /clear still happens
    grep -q 'auto-recovery' "$ROOT/queue/inbox/ashigaru9.yaml"
    # the agent reads that message; nothing is left to resend
    sed -i 's/read: false/read: true/' "$ROOT/queue/inbox/ashigaru9.yaml"
    cycle 120
    [ "$(sent /clear)" -eq 1 ]
}

@test "T-HC-03: over the limit while unsent: the coordinator is told exactly once" {
    put_inbox clear_command redo
    screen_working
    cycle 0
    cycle 899
    [ "$(notices)" -eq 0 ]
    cycle 900
    [[ "$output" == *"[CLEAR-OVERDUE] agent=ashigaru9 held=900s"* ]]
    [ "$(notices)" -eq 1 ]
    cycle 1500
    cycle 7200
    [[ "$output" != *"[CLEAR-OVERDUE]"* ]]
    [ "$(notices)" -eq 1 ]
    pending clear
}

@test "T-HC-04: the limit follows busy_guard.clear_pending_notify_minutes" {
    printf 'busy_guard:\n  clear_pending_notify_minutes: 2\n' > "$ROOT/config/settings.yaml"
    put_inbox clear_command redo
    screen_working
    cycle 0
    cycle 119
    [ "$(notices)" -eq 0 ]
    cycle 120
    [ "$(notices)" -eq 1 ]
}

@test "T-HC-15: CLEAR_DEFER_OVERDUE_SEC sets the limit in seconds" {
    put_inbox clear_command redo
    screen_working
    cycle 0 CLEAR_DEFER_OVERDUE_SEC=5
    cycle 4 CLEAR_DEFER_OVERDUE_SEC=5
    [ "$(notices)" -eq 0 ]
    cycle 5 CLEAR_DEFER_OVERDUE_SEC=5
    [[ "$output" == *"[CLEAR-OVERDUE] agent=ashigaru9 held=5s"* ]]
    [ "$(notices)" -eq 1 ]
}

@test "T-HC-05: a resend that fails is reported once and stays pending; it goes out once the leftover is gone" {
    put_inbox clear_command redo
    screen_working
    cycle 0
    screen_idle
    # a leftover shows up right after C-c: the watcher refuses to type /clear on top of it
    cycle 30 HC_ON_KEY=C-c HC_THEN_SCREEN='done.\n❯ inbox1\n'
    [[ "$output" == *"[CLEAR-RESEND-FAIL] agent=ashigaru9 rc=1"* ]]
    [[ "$output" == *"[CMD-HELD] agent=ashigaru9"* ]]
    [ "$(sent /clear)" -eq 0 ]
    [ "$(sent C-c)" -eq 1 ]
    pending clear
    # one notice for this failure, not a second one from the input-line check
    [ "$(notices)" -eq 1 ]
    # the leftover stays: no more keys until the retry wait is over
    cycle 35
    cycle 60
    cycle 329
    [ "$(sent C-c)" -eq 1 ]
    cycle 330 HC_ON_KEY=C-c HC_THEN_SCREEN='done.\n❯ inbox1\n'
    [[ "$output" == *"[CLEAR-RESEND-FAIL] agent=ashigaru9 rc=1"* ]]
    [ "$(sent C-c)" -eq 2 ]
    [ "$(notices)" -eq 1 ]
    # somebody clears the input line: sent at once
    screen_idle
    cycle 360
    [ "$(sent /clear)" -eq 1 ]
    ! pending clear || false
}

@test "T-HC-16: a fresh request that meets a leftover does not press C-c again on the next cycle" {
    put_inbox clear_command redo
    printf 'done.\n❯ inbox1\n' > "$SCREEN_FILE"
    cycle 0
    [[ "$output" == *"[CLEAR-DEFER] agent=ashigaru9"* ]]
    [ "$(sent C-c)" -eq 1 ]
    cycle 5
    cycle 30
    [ "$(sent C-c)" -eq 1 ]
    pending clear
    screen_idle
    cycle 35
    [ "$(sent /clear)" -eq 1 ]
    ! pending clear || false
}

@test "T-HC-06: a failure after the command was typed waits before typing again" {
    put_inbox clear_command redo
    screen_working
    cycle 0
    screen_idle
    # the typed text does not match the input line: Enter is withheld
    cycle 30 HC_ON_KEY=/clear HC_THEN_SCREEN='done.\n❯ x/clear\n'
    [[ "$output" == *"[CLEAR-RESEND-FAIL] agent=ashigaru9 rc=1"* ]]
    [ "$(sent /clear)" -eq 1 ]
    pending clear
    screen_idle
    cycle 329
    [ "$(sent /clear)" -eq 1 ]
    cycle 330
    [ "$(sent /clear)" -eq 2 ]
    ! pending clear || false
}

@test "T-HC-07: a screen that is not idle (confirm dialog) keeps the command pending without keys" {
    put_inbox clear_command redo
    screen_confirm
    cycle 0
    [ ! -s "$KEYS" ]
    pending clear
    cycle 30
    [ ! -s "$KEYS" ]
    pending clear
    screen_idle
    cycle 60
    [ "$(sent /clear)" -eq 1 ]
    ! pending clear || false
}

@test "T-HC-08: repeated clear requests merge into one pending command and keep its start time" {
    put_inbox clear_command redo clear_command again
    screen_working
    cycle 0
    put_inbox clear_command third
    cycle 600
    grep -q "^since=$T0\$" "$ROOT/state/ashigaru9.clear_pending"
    [ "$(ls "$ROOT/state" | grep -c clear_pending)" -eq 1 ]
    screen_idle
    cycle 630
    [[ "$output" == *"held=630s"* ]]
    [ "$(sent /clear)" -eq 1 ]
    ! pending clear || false
}

@test "T-HC-09: model_switch to a busy agent is kept and sent when idle (latest request wins)" {
    put_inbox model_switch "/model sonnet"
    screen_working
    cycle 0
    [[ "$output" == *"[MODEL-DEFER] agent=ashigaru9"* ]]
    [ ! -s "$KEYS" ]
    pending model
    put_inbox model_switch "/model opus"
    cycle 30
    screen_idle
    cycle 60
    [[ "$output" == *"[MODEL-RESEND] agent=ashigaru9 held=60s"* ]]
    [ "$(sent '/model opus')" -eq 1 ]
    [ "$(sent '/model sonnet')" -eq 0 ]
    ! pending model || false
}

@test "T-HC-10: the command is on disk before the message is marked read; if it cannot be written, the message stays unread" {
    put_inbox clear_command redo
    run_watcher 0 'get_unread_info >/dev/null'
    pending clear
    grep -q 'read: true' "$ROOT/queue/inbox/ashigaru9.yaml"
    # a plain file where the state directory should be: the write fails
    put_inbox clear_command redo
    : > "$ROOT/blocked"
    run_watcher 0 'BUSYGUARD_STATE_DIR="$HC_ROOT/blocked"; get_unread_info'
    [[ "$output" == *'"error": true'* ]]
    grep -q 'read: false' "$ROOT/queue/inbox/ashigaru9.yaml"
}

@test "T-HC-11: a /clear skipped by the busy guard inside the send function is not counted as sent" {
    put_inbox clear_command redo
    screen_working
    # the first busy check says idle, the one inside send_cli_command sees the agent working
    run_watcher 0 'n=0; agent_is_busy_for_clear() { n=$((n + 1)); [ "$n" -ge 2 ]; }; process_unread event'
    [[ "$output" == *"[CLEAR-DEFER] agent=ashigaru9"* ]]
    [[ "$output" != *"AUTO-RECOVERY"* ]]
    [ "$(sent /clear)" -eq 0 ]
    pending clear
}

@test "T-HC-12: shogun: nothing is sent and nothing is kept (unchanged)" {
    HC_AGENT=shogun
    put_inbox clear_command redo model_switch "/model opus"
    cycle 0
    [ "$(sent /clear)" -eq 0 ]
    [ "$(sent '/model opus')" -eq 0 ]
    ! pending clear || false
    ! pending model || false
}

@test "T-HC-13: the coordinator's own watcher cannot message itself: the overdue notice goes to the phone, once" {
    HC_AGENT=karo
    put_inbox clear_command redo
    screen_working
    cycle 0
    cycle 900
    cycle 1800
    [ "$(grep -c '/clear' "$ROOT/ntfy.out")" -eq 1 ]
}

@test "T-HC-14: a failed CLI restart and an invalid model_switch are reported instead of vanishing" {
    printf '#!/usr/bin/env bash\necho boom\nexit 7\n' > "$ROOT/scripts/switch_cli.sh"
    put_inbox cli_restart "--model x" model_switch "please change"
    cycle 0
    [[ "$output" == *"[CLI-RESTART-FAIL] agent=ashigaru9 rc=7"* ]]
    [ "$(grep -c 'heldcommand_ashigaru9' "$ROOT/queue/inbox/karo.yaml")" -eq 2 ]
    ! pending model || false
}

@test "T-HC-17: further clear requests of one batch leave a log line; only one is sent" {
    put_inbox clear_command redo clear_command redo clear_command redo
    cycle 0
    [ "$(sent /clear)" -eq 1 ]
    [ "$(printf '%s\n' "$output" | grep -c 'duplicate clear_command merged into the one just sent')" -eq 2 ]
    put_inbox clear_command redo clear_command redo
    screen_working
    cycle 600
    [[ "$output" == *"duplicate clear_command merged into the pending one"* ]]
}

@test "T-HC-18: while a /clear is pending after a failed resend, no wake-up and no escalation keys go out" {
    put_inbox clear_command redo task_assigned "read the task"
    screen_working
    cycle 0
    screen_idle
    cycle 30 HC_ON_KEY=/clear HC_THEN_SCREEN='done.\n❯ x/clear\n'
    [[ "$output" == *"[CLEAR-RESEND-FAIL]"* ]]
    pending clear
    # the pane reads idle again, but the retry wait is still running
    screen_idle
    : > "$KEYS"
    touch "$ROOT/flags/shogun_idle_ashigaru9"
    cycle 200
    cat "$KEYS"
    [ ! -s "$KEYS" ]    # no C-u, no inbox nudge, no Enter
    [[ "$output" == *"[HELD-NUDGE-WAIT] agent=ashigaru9 unread=1"* ]]
    pending clear
    # unread for long enough to reach the last escalation stage: still no keys
    run_watcher 300 "FIRST_UNREAD_SEEN=$((T0 - 1000)); process_unread timeout"
    [ ! -s "$KEYS" ]
    [[ "$output" != *"ESCALATION"* ]]
    [[ "$output" == *"[HELD-NUDGE-WAIT]"* ]]
    # the wait is over: the /clear goes out first, and wake-ups work again afterwards
    cycle 330
    [ "$(sent /clear)" -eq 1 ]
    ! pending clear || false
    : > "$KEYS"
    screen_idle
    touch "$ROOT/flags/shogun_idle_ashigaru9"
    run_watcher 400 'NEW_CONTEXT_SENT=1; process_unread timeout'
    [[ "$output" != *"[HELD-NUDGE-WAIT]"* ]]
    grep -q '^inbox' "$KEYS"
}

@test "T-HC-19: while a /model is pending after a failed resend, the task is not started on the old model" {
    put_inbox model_switch "/model opus" task_assigned "read the task"
    screen_working
    cycle 0
    screen_idle
    cycle 30 HC_ON_KEY='/model opus' HC_THEN_SCREEN='done.\n❯ x/model opus\n'
    [[ "$output" == *"[MODEL-RESEND-FAIL]"* ]]
    screen_idle
    : > "$KEYS"
    touch "$ROOT/flags/shogun_idle_ashigaru9"
    cycle 200
    [ ! -s "$KEYS" ]
    [[ "$output" == *"[HELD-NUDGE-WAIT]"* ]]
    pending model
}

# ── a new clear request opens a new notice window (the stop that went unnoticed for 40 minutes) ──

@test "T-HC-20: a new clear request after the notice went out opens a new window: a second notice 15 minutes later, with the input box type and head" {
    put_inbox clear_command redo
    screen_working
    cycle 0
    cycle 900
    [ "$(notices)" -eq 1 ]
    # a fresh clear request meets the record whose notice is used up
    put_inbox clear_command again
    cycle 1000
    [[ "$output" == *"[CLEAR-RENOTIFY-WINDOW] agent=ashigaru9"* ]]
    grep -q "^since=$((T0 + 1000))\$" "$ROOT/state/ashigaru9.clear_pending"
    grep -q '^overdue_notified=0$' "$ROOT/state/ashigaru9.clear_pending"
    grep -q '^cmd=/clear$' "$ROOT/state/ashigaru9.clear_pending"
    [ "$(notices)" -eq 1 ]
    cycle 1899
    [ "$(notices)" -eq 1 ]
    cycle 1900
    [[ "$output" == *"[CLEAR-OVERDUE] agent=ashigaru9 held=900s"* ]]
    [ "$(notices)" -eq 2 ]
    grep -q '入力欄の型=' "$ROOT/queue/inbox/karo.yaml"
    # and once only for this window
    cycle 3000
    [ "$(notices)" -eq 2 ]
}

@test "T-HC-21: the same request repeated in one batch, or left pending, does not restart the window" {
    put_inbox clear_command redo
    screen_working
    cycle 0
    cycle 900
    [ "$(notices)" -eq 1 ]
    # two requests in one batch: the window restarts once (not twice)
    put_inbox clear_command again clear_command again
    cycle 1000
    [ "$(printf '%s\n' "$output" | grep -c 'CLEAR-RENOTIFY-WINDOW')" -eq 1 ]
    [[ "$output" == *"duplicate clear_command merged into the pending one"* ]]
    # later cycles with nothing new: the held path does not restart it
    cycle 1100
    cycle 1500
    [[ "$output" != *"CLEAR-RENOTIFY-WINDOW"* ]]
    grep -q "^since=$((T0 + 1000))\$" "$ROOT/state/ashigaru9.clear_pending"
    cycle 1900
    [ "$(notices)" -eq 2 ]
    cycle 2800
    [ "$(notices)" -eq 2 ]
}

@test "T-HC-22: a new request before any notice went out keeps the original start (the first notice is not delayed)" {
    put_inbox clear_command redo
    screen_working
    cycle 0
    put_inbox clear_command again
    cycle 600
    [[ "$output" != *"CLEAR-RENOTIFY-WINDOW"* ]]
    cycle 900
    [ "$(notices)" -eq 1 ]
}

# ── the startup text typed but its Enter withheld ──

startup_enter_withheld() {  # <settings text> — types the startup text, then the screen shows work in progress
    printf '%s' "$1" > "$ROOT/config/settings.yaml"
    screen_idle
    run_watcher 0 'HC_ON_KEY="$(_wk_startup_prompt_text)"; HC_THEN_SCREEN="running...\n✻ Working… (12s)\n  ⏵⏵ bypass permissions on · esc to interrupt\n"; export HC_ON_KEY HC_THEN_SCREEN; send_startup_prompt'
}

@test "T-HC-23: delivery_verify off for this agent: a withheld Enter of the startup text sends the coordinator one notice, and no key" {
    startup_enter_withheld ''
    [ "$status" -eq 0 ]
    [[ "$output" == *"[STARTUP-ENTER-WITHHELD] agent=ashigaru9"*"notice sent"* ]]
    [ "$(notices)" -eq 1 ]
    grep -q 'Enter' "$ROOT/queue/inbox/karo.yaml"
    # the text was typed, Enter was not, and nothing else was added
    [ "$(grep -c -x 'Enter' "$KEYS" || true)" -eq 0 ]
}

@test "T-HC-24: delivery_verify on for this agent: the startup path is as before (no second notice from this branch)" {
    startup_enter_withheld $'delivery_verify:\n  mode: observe\n  agents: [ashigaru9]\n'
    [ "$status" -eq 0 ]
    [[ "$output" != *"STARTUP-ENTER-WITHHELD"* ]]
    [ "$(grep -c -x 'Enter' "$KEYS" || true)" -eq 0 ]
    [ "$(notices)" -eq 0 ]
}
