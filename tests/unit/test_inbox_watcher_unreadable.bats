#!/usr/bin/env bats
# test_inbox_watcher_unreadable.bats
#   The watcher empties an inbox in a form that survives a text append, every reader in the watcher
#   treats a null message list as empty, and an inbox that does not parse is reported once per broken
#   episode instead of being skipped in silence.
#
# How it is shown:
#   - the real scripts/inbox_watcher.sh is sourced with __INBOX_WATCHER_TESTING__=1; every run_watcher
#     call is a fresh bash process, so anything carried from one call to the next went through disk
#   - tmux is a shell function (a stub on PATH for the one case that starts the real script)
#   - SCRIPT_DIR is a throw-away root under $BATS_TEST_TMPDIR; the real scripts/inbox_write.sh is copied
#     there, so notices land in a throw-away inbox
#   - ntfy is replaced by a file (BUSYGUARD_NOTIFY_CMD); the clock is INBOX_WATCHER_TEST_NOW

PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
WATCHER="$PROJECT_ROOT/scripts/inbox_watcher.sh"
T0=1900000000

setup() {
    ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$ROOT/config" "$ROOT/scripts" "$ROOT/queue/inbox" "$ROOT/queue/tasks" "$ROOT/flags" "$ROOT/bin"
    ln -s "$PROJECT_ROOT/lib" "$ROOT/lib"
    ln -s "$PROJECT_ROOT/.venv" "$ROOT/.venv"
    cp "$PROJECT_ROOT/scripts/inbox_write.sh" "$ROOT/scripts/inbox_write.sh"
    : > "$ROOT/config/settings.yaml"
    : > "$ROOT/keys.log"
    : > "$ROOT/ntfy.out"
    printf 'done.\n❯ \n' > "$ROOT/screen"
    cat > "$ROOT/ntfy_copy.sh" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "${BASH_SOURCE[0]}")"
if [ -e "$d/ntfy.fail" ]; then echo x >> "$d/ntfy.failed"; exit 1; fi
printf '%s\n' "$1" >> "$d/ntfy.out"
EOF
    chmod +x "$ROOT/ntfy_copy.sh"

    cat > "$ROOT/harness.sh" <<'EOF'
export __INBOX_WATCHER_TESTING__=1
AGENT_ID="$UI_AGENT"
PANE_TARGET="test:0.0"
CLI_TYPE="claude"
SCRIPT_DIR="$UI_ROOT"
INBOX="$UI_ROOT/queue/inbox/${AGENT_ID}.yaml"
LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$UI_ROOT/flags"
export BUSYGUARD_STATE_DIR="$UI_ROOT/state"
export BUSYGUARD_NOTIFY_CMD="$UI_ROOT/ntfy_copy.sh"
tmux() {
    case "$*" in
        *capture-pane*) cat "$UI_ROOT/screen" ;;
        *send-keys*) printf '%s\n' "${*: -1}" >> "$UI_ROOT/keys.log" ;;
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
source "$UI_WATCHER"
set -euo pipefail
EOF
}

# run_watcher <agent> <seconds after T0> <bash snippet> — one fresh watcher process
run_watcher() {
    local agent="$1" at="$2" snippet="$3"
    run env UI_ROOT="$ROOT" UI_WATCHER="$WATCHER" UI_AGENT="$agent" \
        INBOX_WATCHER_TEST_NOW="$((T0 + at))" bash -c 'source "$UI_ROOT/harness.sh"; '"$snippet"
    printf '%s\n' "$output"
}
cycle() { run_watcher "$1" "$2" 'process_unread event'; [ "$status" -eq 0 ]; }

inbox() { echo "$ROOT/queue/inbox/$1.yaml"; }
# an entry added by hand as plain text, at the end of the file
append_entry() {
    printf -- "- id: msg_by_hand\n  from: lord\n  type: info\n  content: hello\n  read: %s\n  timestamp: '2026-01-01T00:00:00'\n" \
        "${2:-false}" >> "$(inbox "$1")"
}
# the shape of the incident: an empty flow list followed by an appended entry
break_inbox() { echo "messages: []" > "$(inbox "$1")"; append_entry "$1"; }
fix_inbox() { echo "messages:" > "$(inbox "$1")"; }

ntfy_count() { grep -c . "$ROOT/ntfy.out" || true; }
karo_notices() {
    if [ ! -f "$(inbox karo)" ]; then echo 0; return 0; fi
    grep -c 'task_id: inboxunreadable_' "$(inbox karo)" || true
}

@test "T-UI-01: an emptied inbox is one line, and an entry appended as text is read and counted as 1 unread" {
    run_watcher ashigaru9 0 'write_empty_inbox "$INBOX"'
    [ "$status" -eq 0 ]
    [ "$(cat "$(inbox ashigaru9)")" = "messages:" ]
    append_entry ashigaru9
    run_watcher ashigaru9 0 'get_unread_count_fast; get_unread_info'
    [ "$status" -eq 0 ]
    [ "$(grep -c '"count": 1' <<< "$output")" -eq 2 ]
    [[ "$output" != *'"error": true'* ]]
}

@test "T-UI-02: the real script creates a missing inbox in a form that accepts a text append" {
    mkdir -p "$ROOT/run/scripts" "$ROOT/run/config" "$ROOT/run/queue/tasks"
    cp "$WATCHER" "$ROOT/run/scripts/inbox_watcher.sh"
    ln -s "$PROJECT_ROOT/lib" "$ROOT/run/lib"
    ln -s "$PROJECT_ROOT/.venv" "$ROOT/run/.venv"
    : > "$ROOT/run/config/settings.yaml"
    printf '#!/bin/sh\ncase "$*" in *show-options*) echo claude ;; esac\nexit 0\n' > "$ROOT/bin/tmux"
    printf '#!/bin/sh\nexit 0\n' > "$ROOT/bin/inotifywait"
    printf '#!/bin/sh\nexit 1\n' > "$ROOT/bin/pgrep"
    # the first pause of the main loop ends the run (the script runs under set -e)
    printf '#!/bin/sh\n[ "$1" = "0.3" ] && exit 1\nexit 0\n' > "$ROOT/bin/sleep"
    chmod +x "$ROOT"/bin/*
    run env -u TMUX -u TMUX_PANE -u __INBOX_WATCHER_TESTING__ PATH="$ROOT/bin:$PATH" \
        IDLE_FLAG_DIR="$ROOT/flags" BUSYGUARD_STATE_DIR="$ROOT/state" BUSYGUARD_NOTIFY_CMD="$ROOT/ntfy_copy.sh" \
        timeout 60 bash "$ROOT/run/scripts/inbox_watcher.sh" ashigaru9 test:0.0 claude
    printf '%s\n' "$output"
    [ "$status" -ne 124 ]
    local f="$ROOT/run/queue/inbox/ashigaru9.yaml"
    [ -f "$f" ]
    printf -- '- id: msg_by_hand\n  read: false\n' >> "$f"
    run "$PROJECT_ROOT/.venv/bin/python3" -c \
        'import sys, yaml; print(len(yaml.safe_load(open(sys.argv[1]))["messages"]))' "$f"
    printf '%s\n' "$output"
    [ "$status" -eq 0 ]
    [ "$output" = "1" ]
}

@test "T-UI-03: a null message list is an empty list for every reader in the watcher" {
    fix_inbox ashigaru9
    run_watcher ashigaru9 0 '
        get_unread_count_fast
        get_unread_info
        _si_probe && echo "si n=$SI_N unread=$SI_UNREAD"
        echo "stall=$(_st_stage1_state t1)"
        echo "allidle=$(_ai_stage1_state)"
        echo "probe=$(_ib_probe)"
        process_unread timeout
        process_unread event
    '
    [ "$status" -eq 0 ]
    [ "$(grep -c '"count": 0' <<< "$output")" -eq 2 ]
    [[ "$output" == *"si n=0 unread=0"* ]]
    [[ "$output" == *"stall=none"* ]]
    [[ "$output" == *"allidle=none"* ]]
    [[ "$output" == *"probe=ok"* ]]
    [[ "$output" != *"[ERROR]"* ]]
    [[ "$output" != *"INBOX-UNREADABLE"* ]]
    # nothing rewrote the file back into the form that breaks on an append
    [ "$(cat "$(inbox ashigaru9)")" = "messages:" ]
    [ "$(ntfy_count)" -eq 0 ]
    [ "$(karo_notices)" -eq 0 ]
}

@test "T-UI-04: the recovery message can be queued into a null message list" {
    fix_inbox ashigaru9
    run_watcher ashigaru9 0 'enqueue_recovery_task_assigned'
    [ "$status" -eq 0 ]
    [[ "$output" == msg_auto_recovery_* ]]
    run_watcher ashigaru9 0 'get_unread_count_fast'
    [[ "$output" == *'"count": 1'* ]]
}

@test "T-UI-05: the shogun inbox does not parse: one ntfy over repeated cycles and restarts, no keys, one log mark" {
    break_inbox shogun
    run_watcher shogun 0 'process_unread event; process_unread event'
    [ "$status" -eq 0 ]
    [ "$(grep -c '\[INBOX-UNREADABLE\] agent=shogun' <<< "$output")" -eq 1 ]
    [[ "$output" == *"reason=ParserError"*"told=ntfy"* ]]
    cycle shogun 60
    cycle shogun 7200
    [[ "$output" != *"INBOX-UNREADABLE"* ]]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q 'queue/inbox/shogun.yaml' "$ROOT/ntfy.out"
    # no content of the inbox goes out
    ! grep -q 'hello' "$ROOT/ntfy.out" || false
    [ "$(karo_notices)" -eq 0 ]
    [ ! -s "$ROOT/keys.log" ]
}

@test "T-UI-06: another agent's inbox does not parse: the coordinator's inbox is told once, no ntfy" {
    break_inbox ashigaru9
    cycle ashigaru9 0
    [[ "$output" == *"[INBOX-UNREADABLE] agent=ashigaru9"*"told=karo"* ]]
    cycle ashigaru9 30
    cycle ashigaru9 3600
    [ "$(karo_notices)" -eq 1 ]
    grep -q 'from: inbox_watcher' "$(inbox karo)"
    grep -q 'type: info' "$(inbox karo)"
    grep -q 'queue/inbox/ashigaru9.yaml' "$(inbox karo)"
    [ "$(ntfy_count)" -eq 0 ]
    [ ! -s "$ROOT/keys.log" ]
}

@test "T-UI-07: the coordinator's own inbox does not parse: one ntfy" {
    break_inbox karo
    cycle karo 0
    cycle karo 30
    [ "$(ntfy_count)" -eq 1 ]
    grep -q 'queue/inbox/karo.yaml' "$ROOT/ntfy.out"
}

@test "T-UI-08: the coordinator's inbox cannot be written either: the agent's notice goes to ntfy" {
    break_inbox ashigaru9
    break_inbox karo
    cycle ashigaru9 0
    [[ "$output" == *"told=ntfy"* ]]
    cycle ashigaru9 30
    [ "$(ntfy_count)" -eq 1 ]
}

@test "T-UI-09: after a repair, the next breakage is reported once again" {
    break_inbox ashigaru9
    cycle ashigaru9 0
    cycle ashigaru9 30
    fix_inbox ashigaru9
    cycle ashigaru9 60
    [[ "$output" == *"[INBOX-READABLE] agent=ashigaru9"* ]]
    break_inbox ashigaru9
    cycle ashigaru9 90
    cycle ashigaru9 120
    [ "$(karo_notices)" -eq 2 ]
}

@test "T-UI-10: a repair seen only by the idle fast path also closes the episode" {
    break_inbox shogun
    cycle shogun 0
    fix_inbox shogun
    run_watcher shogun 30 'process_unread timeout'
    [ "$status" -eq 0 ]
    [[ "$output" == *"[INBOX-READABLE] agent=shogun"* ]]
    break_inbox shogun
    cycle shogun 60
    [ "$(ntfy_count)" -eq 2 ]
}

@test "T-UI-11: a notice that could not be delivered is retried after the retry interval, then not repeated" {
    break_inbox shogun
    : > "$ROOT/ntfy.fail"
    cycle shogun 0
    [[ "$output" == *"told=nobody"* ]]
    cycle shogun 30
    [ "$(grep -c . "$ROOT/ntfy.failed")" -eq 1 ]
    rm -f "$ROOT/ntfy.fail"
    cycle shogun 301
    cycle shogun 900
    [ "$(ntfy_count)" -eq 1 ]
}

@test "T-UI-12: a file that is whole again on the second look (writer in progress) is not reported" {
    break_inbox shogun
    run_watcher shogun 0 'sleep() { echo "messages:" > "$INBOX"; }; process_unread event'
    [ "$status" -eq 0 ]
    [[ "$output" != *"INBOX-UNREADABLE"* ]]
    [ "$(ntfy_count)" -eq 0 ]
}

@test "T-UI-13: a missing inbox is not reported as unreadable" {
    run_watcher ashigaru9 0 'process_unread event'
    [ "$status" -eq 0 ]
    [[ "$output" != *"INBOX-UNREADABLE"* ]]
    [ "$(ntfy_count)" -eq 0 ]
    [ "$(karo_notices)" -eq 0 ]
}

@test "T-UI-14: valid YAML of the wrong shape is reported too" {
    echo "messages: oops" > "$(inbox ashigaru9)"
    cycle ashigaru9 0
    [[ "$output" == *"reason=MessagesNotAList"* ]]
    [ "$(karo_notices)" -eq 1 ]
}

@test "T-UI-15: the health tick (shogun timeout cycle) reports, closes and reports again" {
    break_inbox shogun
    run_watcher shogun 0 'inbox_health_tick; inbox_health_tick'
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 1 ]
    fix_inbox shogun
    run_watcher shogun 30 'inbox_health_tick'
    [[ "$output" == *"[INBOX-READABLE]"* ]]
    break_inbox shogun
    run_watcher shogun 60 'inbox_health_tick'
    [ "$(ntfy_count)" -eq 2 ]
    [ ! -s "$ROOT/keys.log" ]
}

@test "T-UI-16: the main loop runs the health tick when the timeout cycle skips unread processing" {
    run awk '/if \[ "\$\{ASW_PROCESS_TIMEOUT:-1\}" = "1" \]; then/{f=1} f{print} f&&/^        fi$/{exit}' "$WATCHER"
    printf '%s\n' "$output"
    [[ "$output" == *'process_unread "timeout"'*"else"*"inbox_health_tick"* ]]
}

@test "T-UI-17: a state file that cannot be written does not repeat the notice within one watcher" {
    break_inbox shogun
    : > "$ROOT/state"
    run_watcher shogun 0 'process_unread event; process_unread event; process_unread event'
    [ "$status" -eq 0 ]
    [[ "$output" == *"[INBOX-STATE-FAIL]"* ]]
    [ "$(ntfy_count)" -eq 1 ]
}
