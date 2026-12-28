#!/usr/bin/env bats
# test_inbox_watcher_frozen_screen.bats
#   A screen the watcher cannot judge (screen=undetermined) that stays the same for 15 minutes while the
#   agent has work (task assigned / in_progress) or a pending command is reported (busy_guard_tick →
#   _fz_tick). No key is ever sent. The flag is config/settings.yaml features.frozen_screen_notify:
#     observe = one [FROZEN-SCREEN] log line per screen, no inbox, no phone notice
#     on      = one inbox message to the coordinator per screen (task_id=frozen_<agent>); when it stays
#               unread for 30 more minutes, one phone notice
#     off     = nothing
#
# The screen is a real capture of a stuck pane (tests/fixtures/claude_screens/frozen_startup_residue_scrolled.ansi,
# paths replaced): the startup text left on the input line wrapped to six rows and was folded into
# "↑ 3 more", so the input line's own ❯ is out of view and the conversation's "❯ /clear" row is the
# only ❯ in the window.
#
# How it is shown (the same isolation as test_inbox_watcher_held_clear.bats):
#   - the real scripts/inbox_watcher.sh is sourced with __INBOX_WATCHER_TESTING__=1; every run_watcher call
#     is a fresh bash process, so what carries over went through the state file on disk
#   - tmux is a shell function: the pane text comes from $SCREEN_FILE and every send-keys is logged
#   - SCRIPT_DIR is a throw-away root under $BATS_TEST_TMPDIR; ntfy is a file; the clock is INBOX_WATCHER_TEST_NOW

PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
WATCHER="$PROJECT_ROOT/scripts/inbox_watcher.sh"
FIXTURE="$PROJECT_ROOT/tests/fixtures/claude_screens/frozen_startup_residue_scrolled.ansi"
T0=1900000000

setup() {
    ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$ROOT/config" "$ROOT/scripts" "$ROOT/queue/inbox" "$ROOT/queue/tasks" "$ROOT/flags"
    ln -s "$PROJECT_ROOT/lib" "$ROOT/lib"
    ln -s "$PROJECT_ROOT/.venv" "$ROOT/.venv"
    cp "$PROJECT_ROOT/scripts/inbox_write.sh" "$ROOT/scripts/inbox_write.sh"
    set_flag observe
    SCREEN_FILE="$ROOT/screen"
    KEYS="$ROOT/keys.log"
    : > "$KEYS"
    : > "$ROOT/ntfy.out"
    cat > "$ROOT/ntfy_copy.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$(dirname "${BASH_SOURCE[0]}")/ntfy.out"
EOF
    chmod +x "$ROOT/ntfy_copy.sh"
    set_task assigned

    cat > "$ROOT/harness.sh" <<'EOF'
export __INBOX_WATCHER_TESTING__=1
AGENT_ID="${FZ_AGENT:-ashigaru4}"
PANE_TARGET="test:0.0"
CLI_TYPE="claude"
SCRIPT_DIR="$FZ_ROOT"
INBOX="$FZ_ROOT/queue/inbox/${AGENT_ID}.yaml"
LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$FZ_ROOT/flags"
export BUSYGUARD_STATE_DIR="$FZ_ROOT/state"
export BUSYGUARD_NOTIFY_CMD="$FZ_ROOT/ntfy_copy.sh"
export BUSYGUARD_RESUME_GAP_SEC=1000000
tmux() {
    case "$*" in
        *capture-pane*) cat "$FZ_ROOT/screen" ;;
        *send-keys*) printf '%s\n' "${*: -1}" >> "$FZ_ROOT/keys.log" ;;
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
source "$FZ_WATCHER"
# The fixture is a capture taken while an earlier, longer startup sentence sat on the input line. The screen-reading
# logic is what is under test, so the sentence the watcher compares against is the one that was on that screen.
_wk_startup_prompt_text() { printf '%s' "Session Start: identify yourself (tmux @agent_id), read queue/tasks/${AGENT_ID}.yaml and queue/inbox/${AGENT_ID}.yaml (mark read:true), then do the task to completion."; }
set -euo pipefail
EOF
    screen_frozen
}

set_flag() { printf 'features:\n  frozen_screen_notify: %s\n' "$1" > "$ROOT/config/settings.yaml"; }
set_task() { printf 'task:\n  task_id: t1\n  status: %s\n' "$1" > "$ROOT/queue/tasks/${FZ_AGENT:-ashigaru4}.yaml"; }
screen_frozen()  { cp "$FIXTURE" "$SCREEN_FILE"; }
screen_frozen2() { { cat "$FIXTURE"; printf '  one more line of the leftover\n'; } > "$SCREEN_FILE"; }
screen_working() { printf 'running...\n✻ Working… (12s)\n  ⏵⏵ bypass permissions on · esc to interrupt\n' > "$SCREEN_FILE"; }
screen_idle()    { printf 'done.\n❯ \n' > "$SCREEN_FILE"; }

# run_watcher <seconds after T0> <bash snippet> [VAR=value ...] — one fresh watcher process
run_watcher() {
    local at="$1" snippet="$2"; shift 2
    run env FZ_ROOT="$ROOT" FZ_WATCHER="$WATCHER" FZ_AGENT="${FZ_AGENT:-ashigaru4}" \
        INBOX_WATCHER_TEST_NOW="$((T0 + at))" "$@" bash -c 'source "$FZ_ROOT/harness.sh"; '"$snippet"
    printf '%s\n' "$output"
}
tick() { local at="$1"; shift; run_watcher "$at" 'busy_guard_tick 0' "$@"; }

# the coordinator's inbox: messages from the watcher about a frozen screen
frozen_notices() {
    local f="$ROOT/queue/inbox/karo.yaml"
    [ -f "$f" ] || { echo 0; return 0; }
    grep -c 'task_id: frozen_' "$f" || true
}
ntfy_count() { grep -c . "$ROOT/ntfy.out" || true; }

@test "T-FZ-01: the real screen: the gate's class is undetermined and the input box is read as the watcher's own text (scrolled, 3 rows hidden)" {
    run_watcher 0 'c=$(wk_screen_class empty); wk_input_box "$(_wk_startup_prompt_text)" >/dev/null; echo "class=$c box=$WK_BOX_CLASS scrolled=$WK_BOX_SCROLLED hidden=$WK_BOX_HIDDEN"'
    [ "$status" -eq 0 ]
    [[ "$output" == *"class=undetermined box=ours scrolled=1 hidden=3"* ]]
}

@test "T-FZ-02: the fixture holds no local path and no user name" {
    ! grep -aF -e "$HOME" -e "$(id -un)" "$FIXTURE" || false
    # the whole path (also in its ~ form): a short directory name alone matches unrelated text of the capture
    ! grep -aF -e "$PROJECT_ROOT" -e "${PROJECT_ROOT/#"$HOME"/\~}" "$FIXTURE" || false
    grep -aq '~/projects/example' "$FIXTURE"
}

@test "T-FZ-03: flag observe: after 15 minutes one log line, no inbox, no phone notice, no key" {
    set_flag observe
    tick 0
    tick 600
    tick 899
    [[ "$output" != *"[FROZEN-SCREEN]"* ]]
    tick 900
    [[ "$output" == *"[FROZEN-SCREEN] observe agent=ashigaru4 screen=undetermined frozen_for=15m task=t1"* ]]
    [[ "$output" == *"入力欄の型=ours"* ]]
    tick 1200
    tick 3000
    [[ "$output" != *"[FROZEN-SCREEN]"* ]]    # once per screen
    [ "$(frozen_notices)" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    [ ! -s "$KEYS" ]
}

@test "T-FZ-04: flag on: one inbox message to the coordinator with the box type and head; the same screen is not told twice" {
    set_flag on
    tick 0
    tick 899
    [ "$(frozen_notices)" -eq 0 ]
    tick 900
    [[ "$output" == *"[FROZEN-SCREEN] notify agent=ashigaru4"* ]]
    [ "$(frozen_notices)" -eq 1 ]
    grep -q 'task_id: frozen_ashigaru4' "$ROOT/queue/inbox/karo.yaml"
    grep -q 'from: inbox_watcher' "$ROOT/queue/inbox/karo.yaml"
    grep -q '入力欄の型=ours' "$ROOT/queue/inbox/karo.yaml"
    # the head of the input box (YAML may fold the line, so read the message itself)
    "$PROJECT_ROOT/.venv/bin/python3" -c "
import sys, yaml
m = yaml.safe_load(open(sys.argv[1]))['messages'][-1]['content']
assert 'queue/inbox/ashigaru4.yaml (mark read:tr' in m, m
" "$ROOT/queue/inbox/karo.yaml"
    tick 960
    tick 1500
    [ "$(frozen_notices)" -eq 1 ]
    [ "$(ntfy_count)" -eq 0 ]
    [ ! -s "$KEYS" ]
}

@test "T-FZ-05: flag on: a second stage to the phone only when the message is still unread 30 minutes later, once" {
    set_flag on
    tick 0
    tick 900
    [ "$(frozen_notices)" -eq 1 ]
    tick 2699
    [ "$(ntfy_count)" -eq 0 ]
    tick 2700
    [ "$(ntfy_count)" -eq 1 ]
    grep -q 'ashigaru4' "$ROOT/ntfy.out"
    tick 3600
    tick 7200
    [ "$(ntfy_count)" -eq 1 ]
    [ "$(frozen_notices)" -eq 1 ]
}

@test "T-FZ-06: flag on: no phone notice when the coordinator has read the message" {
    set_flag on
    tick 0
    tick 900
    sed -i 's/read: false/read: true/' "$ROOT/queue/inbox/karo.yaml"
    tick 2700
    tick 4000
    [ "$(ntfy_count)" -eq 0 ]
    [ "$(frozen_notices)" -eq 1 ]
}

@test "T-FZ-07: a changed screen restarts the count and the screen is told again later" {
    set_flag on
    tick 0
    tick 800
    screen_frozen2
    tick 900
    [[ "$output" != *"[FROZEN-SCREEN]"* ]]
    [ "$(frozen_notices)" -eq 0 ]
    tick 1799
    [ "$(frozen_notices)" -eq 0 ]
    tick 1800
    [ "$(frozen_notices)" -eq 1 ]
}

@test "T-FZ-08: a working screen never gets a notice, and a judged screen ends the stop" {
    set_flag on
    screen_working
    tick 0
    tick 900
    tick 3000
    [ "$(frozen_notices)" -eq 0 ]
    [[ "$output" != *"[FROZEN-SCREEN]"* ]]
    # the frozen screen starts counting; an idle screen in between ends it
    screen_frozen
    tick 3100
    screen_idle
    tick 3500
    screen_frozen
    tick 3600
    tick 4000
    [ "$(frozen_notices)" -eq 0 ]
    tick 4500
    [ "$(frozen_notices)" -eq 1 ]
}

@test "T-FZ-09: no work and no pending command: nothing; a done task: nothing; a pending command alone is enough" {
    set_flag on
    set_task done
    tick 0
    tick 900
    tick 1800
    [ "$(frozen_notices)" -eq 0 ]
    [[ "$output" != *"[FROZEN-SCREEN]"* ]]
    rm -f "$ROOT/queue/tasks/ashigaru4.yaml"
    tick 2700
    [ "$(frozen_notices)" -eq 0 ]
    mkdir -p "$ROOT/state"
    printf 'since=%s\ncmd=/clear\nfail_at=0\nresidue=0\nfail_notified=0\noverdue_notified=0\nnotify_attempt=0\n' "$T0" > "$ROOT/state/ashigaru4.clear_pending"
    tick 2800
    [ "$(frozen_notices)" -eq 1 ]
}

@test "T-FZ-10: in_progress counts as work" {
    set_flag on
    set_task in_progress
    tick 0
    tick 900
    [ "$(frozen_notices)" -eq 1 ]
}

@test "T-FZ-11: no second message for the same stop while the pending-command notice went out for the pending record" {
    set_flag on
    mkdir -p "$ROOT/state"
    printf 'since=%s\ncmd=/clear\nfail_at=0\nresidue=0\nfail_notified=0\noverdue_notified=%s\nnotify_attempt=0\n' "$T0" "$((T0 + 5))" > "$ROOT/state/ashigaru4.clear_pending"
    tick 0
    tick 900
    [[ "$output" == *"[FROZEN-SCREEN] suppressed agent=ashigaru4 reason=held_notice_sent"* ]]
    tick 3000
    [ "$(frozen_notices)" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
}

@test "T-FZ-12: flag off: nothing, and no state keys are written; an unknown value counts as off; a missing key counts as observe" {
    set_flag off
    tick 0
    tick 900
    tick 3000
    [[ "$output" != *"[FROZEN-SCREEN]"* ]]
    [ "$(frozen_notices)" -eq 0 ]
    ! grep -q '^fz_' "$ROOT/state/ashigaru4.state" || false
    set_flag banana
    run_watcher 0 '_fz_mode'
    [ "$output" = "off" ]
    printf 'features:\n  other: on\n' > "$ROOT/config/settings.yaml"
    run_watcher 0 '_fz_mode'
    [ "$output" = "observe" ]
    set_flag 'on   # a comment'
    run_watcher 0 '_fz_mode'
    [ "$output" = "on" ]
}

@test "T-FZ-13: the state file gains only the fz_ keys, and only while a stop is counted" {
    set_flag on
    tick 0
    grep -q '^fz_since=' "$ROOT/state/ashigaru4.state"
    grep -q '^fz_sig=' "$ROOT/state/ashigaru4.state"
    ! grep -q '^fz_sent=' "$ROOT/state/ashigaru4.state" || false
    screen_idle
    tick 60
    ! grep -q '^fz_' "$ROOT/state/ashigaru4.state" || false
    [ "$(ls "$ROOT/state" | grep -c -v '\.state$')" -eq 0 ]
}

@test "T-FZ-14: the coordinator's own watcher cannot message itself: the second stage goes straight to the phone, once" {
    FZ_AGENT=karo
    set_task assigned
    set_flag on
    tick 0
    tick 900
    [ "$(ntfy_count)" -eq 1 ]
    tick 3000
    [ "$(ntfy_count)" -eq 1 ]
    [ "$(frozen_notices)" -eq 0 ]
}

@test "T-FZ-15: the shogun pane is left alone" {
    FZ_AGENT=shogun
    set_task assigned
    set_flag on
    tick 0
    tick 900
    [ "$(frozen_notices)" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    [ ! -s "$KEYS" ]
}

@test "T-FZ-16: no key is sent at any point of a long stop" {
    set_flag on
    tick 0
    tick 900
    tick 2700
    tick 5000
    [ ! -s "$KEYS" ]
}
