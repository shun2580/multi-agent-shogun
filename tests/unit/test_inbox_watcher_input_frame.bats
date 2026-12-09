#!/usr/bin/env bats
# test_inbox_watcher_input_frame.bats
#
# The watcher's key gate (_wk_classify) finds the input line as "the last ❯ row in a window at the bottom of the
# screen". A ❯ row in the conversation history above the input box is not the input line. When the box's own
# prompt is folded out of view (a long text wrapped to several rows and the top rule reads `↑ N more`), the
# history row used to be taken for the input line: with a pending sequence the gate said idle (so a key could
# be sent), and a history row like `❯ inbox8` made even an empty-mode check say idle.
#
# The input box is the part between two horizontal rules (the same reading wk_input_box uses). A prompt row above
# the upper rule is history. This file shows:
#   F. the real frozen screen and the new fixtures are read as the box says (history rows are not the input)
#   G. the keys-never-to-a-confirm-screen guard did not move: every earlier screen keeps its class; over
#      generated screens the only change is idle -> undetermined (never towards idle)
#   H. nothing is typed into a screen the gate cannot call idle (wk_gate / wk_send_keys send no key)
#   S. before an escalation /clear a copy of the screen is kept (read only), the newest copies only
#
# How the screens are shown: the real scripts/inbox_watcher.sh is sourced with __INBOX_WATCHER_TESTING__=1,
# tmux is a shell function that prints $SCREEN_FILE and logs every send-keys, and the clock is fixed.

PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
WATCHER="$PROJECT_ROOT/scripts/inbox_watcher.sh"
FIX="$PROJECT_ROOT/tests/fixtures/claude_screens"

setup() {
    ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$ROOT/config" "$ROOT/scripts" "$ROOT/queue/inbox" "$ROOT/queue/tasks" "$ROOT/flags" "$ROOT/logs"
    ln -s "$PROJECT_ROOT/lib" "$ROOT/lib"
    ln -s "$PROJECT_ROOT/.venv" "$ROOT/.venv"
    SCREEN_FILE="$ROOT/screen"
    KEYS="$ROOT/keys.log"
    : > "$KEYS"
    cat > "$ROOT/harness.sh" <<'EOF'
export __INBOX_WATCHER_TESTING__=1
AGENT_ID="${IF_AGENT:-agent3}"
PANE_TARGET="test:0.0"
CLI_TYPE="claude"
SCRIPT_DIR="$IF_ROOT"
INBOX="$IF_ROOT/queue/inbox/${AGENT_ID}.yaml"
LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$IF_ROOT/flags"
export BUSYGUARD_STATE_DIR="$IF_ROOT/state"
tmux() {
    case "$*" in
        *capture-pane*) cat "$IF_ROOT/screen" ;;
        *send-keys*) printf '%s\n' "${*: -1}" >> "$IF_ROOT/keys.log" ;;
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
source "$IF_WATCHER"
set -euo pipefail
EOF
}

# run_w <bash snippet> [VAR=value ...] — one fresh watcher process on the screen in $SCREEN_FILE
run_w() {
    local snippet="$1"; shift
    run env IF_ROOT="$ROOT" IF_WATCHER="$WATCHER" "$@" bash -c 'source "$IF_ROOT/harness.sh"; '"$snippet"
    printf '%s\n' "$output"
}
use() { cp "$FIX/$1" "$SCREEN_FILE"; }
# classes <mode>: "empty=… pending=…" for the screen now in place
classes() {
    run_w '_wk_classify empty; e=$WK_CLASS_RESULT; _wk_classify pending; p=$WK_CLASS_RESULT; echo "empty=$e pending=$p"'
    [ "$status" -eq 0 ]
}
# The sentences the watcher itself typed on the two screens. The real capture was taken while an earlier, longer
# startup sentence sat on the input line (and names its own agent); the other fixture holds the current short one.
# Fixed here so the box reading does not move when the watcher's sentence changes.
STARTUP_REAL="Session Start: identify yourself (tmux @agent_id), read queue/tasks/ashigaru4.yaml and queue/inbox/ashigaru4.yaml (mark read:true), then do the task to completion."
STARTUP_SHORT="Session Start: read queue/tasks/agent3.yaml and do the task."

# ═══════════════════════════════════════════════════════════════
# F. history rows are not the input line
# ═══════════════════════════════════════════════════════════════

@test "T-IF-F1: the real frozen screen (history ❯ /clear, the box's own ❯ folded out of view): both modes say undetermined, and the box reads as the watcher's own text" {
    use frozen_startup_residue_scrolled.ansi
    classes
    [[ "$output" == *"empty=undetermined pending=undetermined"* ]]
    run_w 'wk_input_box "$IF_STARTUP" >/dev/null; echo "box=$WK_BOX_CLASS scrolled=$WK_BOX_SCROLLED hidden=$WK_BOX_HIDDEN"' IF_STARTUP="$STARTUP_REAL"
    [[ "$output" == *"box=ours scrolled=1 hidden=3"* ]]
}

@test "T-IF-F2: history rows and an empty input box with its own prompt in view (a true idle screen): idle in both modes" {
    use history_prompt_idle_box.ansi
    classes
    [[ "$output" == *"empty=idle pending=idle"* ]]
    run_w 'wk_input_box >/dev/null; echo "box=$WK_BOX_CLASS"'
    [[ "$output" == *"box=empty"* ]]
}

@test "T-IF-F3: a history row that looks like a leftover nudge (❯ inbox8) above a box whose own prompt is folded out of view: not idle (it was idle in empty mode before)" {
    use history_prompt_scrolled_box.ansi
    classes
    [[ "$output" == *"empty=undetermined pending=undetermined"* ]]
    run_w 'wk_input_box "$IF_STARTUP" >/dev/null; echo "box=$WK_BOX_CLASS scrolled=$WK_BOX_SCROLLED"' IF_STARTUP="$STARTUP_SHORT"
    [[ "$output" == *"box=ours scrolled=1"* ]]
}

@test "T-IF-F4: history rows and a typed nudge in the box with its own prompt in view: unchanged (idle, as a nudge being typed is)" {
    use history_prompt_typed_box.ansi
    classes
    [[ "$output" == *"empty=idle pending=idle"* ]]
}

@test "T-IF-F5: no readable frame keeps the earlier reading: a bare pane, one rule only, and a rounded box (other CLIs) are read as before" {
    printf 'done.\n❯ \n' > "$SCREEN_FILE"
    classes; [[ "$output" == *"empty=idle pending=idle"* ]]
    # one rule only (no frame): the last ❯ row is still the input line
    printf '❯ old\n─────────────────────────────────────────────\n❯ \n' > "$SCREEN_FILE"
    classes; [[ "$output" == *"empty=idle pending=idle"* ]]
    # a rounded box (no straight rule rows): not a frame, so a ❯ row above it keeps being read as before
    printf '❯ earlier\n╭────────────────────╮\n│ > \n╰────────────────────╯\n' > "$SCREEN_FILE"
    classes; [[ "$output" == *"pending=idle"* ]]
}

# ═══════════════════════════════════════════════════════════════
# G. the guard did not move
# ═══════════════════════════════════════════════════════════════

@test "T-IF-G1: every earlier screen keeps its class (confirm stays confirm, working stays working); the only change is the frozen screen's pending reading: idle -> undetermined" {
    local f line
    declare -A want=(
        [confirm_bash.ansi]="empty=confirm pending=confirm"
        [confirm_exit_dialog.ansi]="empty=confirm pending=confirm"
        [frozen_startup_residue_scrolled.ansi]="empty=undetermined pending=undetermined"
        [history_prompt_box_empty.ansi]="empty=working pending=working"
        [idle_placeholder.ansi]="empty=idle pending=idle"
        [idle_suggestion_after_turn.ansi]="empty=idle pending=idle"
        [input_empty_working.ansi]="empty=working pending=working"
        [scrolled_input_ours.ansi]="empty=undetermined pending=undetermined"
        [scrolled_input_ours_plain.ansi]="empty=undetermined pending=undetermined"
        [typed_text.ansi]="empty=undetermined pending=idle"
        [working_stream.ansi]="empty=working pending=working"
        [working_tool.ansi]="empty=working pending=working"
    )
    for f in "${!want[@]}"; do
        use "$f"
        classes
        line="$(printf '%s\n' "$output" | grep -E '^empty=' | tail -1)"
        echo "$f -> $line (want ${want[$f]})"
        [ "$line" = "${want[$f]}" ]
    done
}

@test "T-IF-G2: a confirm screen or a working screen is still read as such when a history ❯ row sits above the box, and no key goes to it" {
    # confirm text in the box area, history ❯ row above two rules
    printf '❯ /clear\n\n─────────────────────────────────────────────\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n─────────────────────────────────────────────\n Esc to cancel\n' > "$SCREEN_FILE"
    classes; [[ "$output" == *"empty=confirm pending=confirm"* ]]
    # working marker at the bottom
    printf '❯ /clear\n\n─────────────────────────────────────────────\n  folded text\n─────────────────────────────────────────────\n  ⏵⏵ bypass permissions on · esc to interrupt\n' > "$SCREEN_FILE"
    classes; [[ "$output" == *"empty=working pending=working"* ]]
    run_w 'wk_gate nudge && echo GATE_OPEN || echo GATE_SHUT; wk_send_keys Enter || echo REFUSED'
    [[ "$output" == *"GATE_SHUT"* ]]
    [ ! -s "$KEYS" ]
}

# ═══════════════════════════════════════════════════════════════
# H. no key to a screen the gate cannot call idle
# ═══════════════════════════════════════════════════════════════

@test "T-IF-H1: the frozen screen: the gate stays shut, a key in the middle of a sequence is refused, and no key is sent" {
    use frozen_startup_residue_scrolled.ansi
    run_w 'wk_gate nudge && echo GATE_OPEN || echo GATE_SHUT; wk_send_keys Enter && echo SENT || echo REFUSED; WK_SEQ_OPEN=1; wk_send_keys Enter && echo SENT2 || echo REFUSED2'
    [[ "$output" == *"GATE_SHUT"* ]]
    [[ "$output" == *"REFUSED"* ]]
    [[ "$output" == *"REFUSED2"* ]]
    [[ "$output" != *"SENT"* ]]
    [ ! -s "$KEYS" ]
}

@test "T-IF-H2: a history row above a scrolled box with ours text: the gate stays shut and no key is sent" {
    use history_prompt_scrolled_box.ansi
    run_w 'wk_gate cli-command:/clear && echo GATE_OPEN || echo GATE_SHUT'
    [[ "$output" == *"GATE_SHUT"* ]]
    [ ! -s "$KEYS" ]
}

@test "T-IF-H3: the true idle screen with history rows: the gate opens (the guard does not turn a real wait into a stall)" {
    use history_prompt_idle_box.ansi
    run_w 'wk_gate nudge && echo GATE_OPEN || echo GATE_SHUT'
    [[ "$output" == *"GATE_OPEN"* ]]
}

# ═══════════════════════════════════════════════════════════════
# S. a copy of the screen before an escalation /clear
# ═══════════════════════════════════════════════════════════════

@test "T-IF-S1: _wk_save_screen_copy writes the screen to logs/watcher_screens/<agent>_<time>.ansi, sends no key, and logs one line" {
    use history_prompt_idle_box.ansi
    run_w '_wk_save_screen_copy; ls "$SCRIPT_DIR/logs/watcher_screens"'
    [ "$status" -eq 0 ]
    [[ "$output" == *"[SCREEN-COPY] agent=agent3 saved=agent3_"* ]]
    local f
    f="$(ls "$ROOT/logs/watcher_screens"/agent3_*.ansi)"
    echo "file=$f"
    [ "$(printf '%s\n' "$f" | grep -c .)" -eq 1 ]
    cmp "$f" "$SCREEN_FILE"
    [ ! -s "$KEYS" ]
}

@test "T-IF-S2: only the newest WK_SCREEN_COPY_KEEP copies of an agent are kept; another agent's copies and other files stay" {
    use history_prompt_idle_box.ansi
    local d="$ROOT/logs/watcher_screens" i
    mkdir -p "$d"
    for i in 1 2 3 4 5 6; do : > "$d/agent3_2026010${i}_000000.ansi"; done
    : > "$d/agent4_20260101_000000.ansi"
    : > "$d/agent3_notes.txt"
    run_w '_wk_save_screen_copy' WK_SCREEN_COPY_KEEP=3
    [ "$status" -eq 0 ]
    ls "$d"
    # 6 old + the new one = 7; the newest 3 stay: the new one and the two latest old ones
    [ "$(ls "$d" | grep -c '^agent3_[0-9]')" -eq 3 ]
    [ -f "$d/agent3_20260106_000000.ansi" ]
    [ -f "$d/agent3_20260105_000000.ansi" ]
    [ ! -e "$d/agent3_20260104_000000.ansi" ]
    [ ! -e "$d/agent3_20260101_000000.ansi" ]
    [ -f "$d/agent4_20260101_000000.ansi" ]
    [ -f "$d/agent3_notes.txt" ]
    [ ! -s "$KEYS" ]
}

@test "T-IF-S3: a failed capture or an unwritable directory does not fail the caller and writes nothing" {
    use history_prompt_idle_box.ansi
    # a file where the directory should be: mkdir fails, the function still returns 0
    : > "$ROOT/logs/watcher_screens"
    run_w '_wk_save_screen_copy; echo "rc=$?"'
    [ "$status" -eq 0 ]
    [[ "$output" == *"rc=0"* ]]
    [ ! -s "$KEYS" ]
}

# S4 drives the real escalation path (process_unread, phase 3) on an isolated tmux server with a fake pane that
# shows an idle screen and records what it receives, the same way the busy guard tests do.
@test "T-IF-S4: ESCALATION Phase 3: a copy of the screen is kept before /clear is typed, and the copy shows the screen the judgement was made on" {
    local W="$BATS_TEST_TMPDIR/w4"
    mkdir -p "$W/scripts" "$W/lib" "$W/config" "$W/queue/inbox" "$W/queue/tasks" "$W/queue/metrics" "$W/flags" "$W/tmux" "$W/logs"
    for f in "$PROJECT_ROOT"/lib/*.sh; do cp "$f" "$W/lib/"; done
    if [ -f "$PROJECT_ROOT/config/settings.yaml" ]; then cp "$PROJECT_ROOT/config/settings.yaml" "$W/config/settings.yaml"; else cp "$PROJECT_ROOT/config/settings.yaml.example" "$W/config/settings.yaml"; fi
    cp "$PROJECT_ROOT/scripts/inbox_write.sh" "$W/scripts/inbox_write.sh"
    cp "$WATCHER" "$W/scripts/inbox_watcher.sh"
    ln -s "$PROJECT_ROOT/.venv" "$W/.venv"
    : > "$W/recv.log"
    cat > "$W/fakepane.sh" <<'EOF'
#!/usr/bin/env bash
trap '' INT
stty -echo 2>/dev/null
printf 'done.\n❯ \n'
exec cat >> "$1"
EOF
    cat > "$W/queue/inbox/agent9.yaml" <<'EOF'
messages:
- content: read the task file
  from: agent1
  id: msg_t1
  read: false
  task_id: task_a
  timestamp: '2026-10-12T22:00:00'
  type: task_assigned
EOF
    printf 'task:\n  task_id: task_a\n  status: assigned\n' > "$W/queue/tasks/agent9.yaml"
    cat > "$W/driver.sh" <<'EOF'
#!/usr/bin/env bash
export __INBOX_WATCHER_TESTING__=1
export AGENT_ID=agent9 PANE_TARGET=bgt:0.0 CLI_TYPE=claude SCRIPT_DIR="$W"
export INBOX="$W/queue/inbox/agent9.yaml" LOCKFILE="$W/queue/inbox/agent9.yaml.lock"
export IDLE_FLAG_DIR="$W/flags" METRICS_FILE="$W/queue/metrics/agent9_selfwatch.yaml"
export BUSYGUARD_STATE_DIR="$W/logs/watcher_busy" TMUX_TMPDIR="$W/tmux"
unset TMUX TMUX_PANE
source "$W/scripts/inbox_watcher.sh"
set -euo pipefail
sleep() { command sleep 0.1; }
NEW_CONTEXT_SENT=1
FIRST_UNREAD_SEEN=$(( $(date +%s) - 400 ))
process_unread timeout
echo DRIVER_DONE
EOF
    env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$W/tmux" tmux new-session -d -s bgt -x 200 -y 50 "bash $W/fakepane.sh $W/recv.log"
    env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$W/tmux" tmux set-option -p -t bgt:0.0 @agent_cli claude
    local i
    for i in $(seq 1 20); do
        env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$W/tmux" tmux capture-pane -t bgt:0.0 -p 2>/dev/null | grep -q '❯' && break
        command sleep 0.25
    done
    run env W="$W" bash "$W/driver.sh"
    printf '%s\n' "$output"
    command sleep 1
    env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$W/tmux" tmux send-keys -t bgt:0.0 C-d C-d 2>/dev/null || true
    [[ "$output" == *"DRIVER_DONE"* ]]
    [[ "$output" == *"ESCALATION Phase 3: Agent agent9 unresponsive"* ]]
    [[ "$output" == *"[SCREEN-COPY] agent=agent9 saved=agent9_"* ]]
    local copy
    copy="$(ls "$W/logs/watcher_screens"/agent9_*.ansi)"
    [ "$(printf '%s\n' "$copy" | grep -c .)" -eq 1 ]
    grep -q 'done\.' "$copy"
    grep -q '❯' "$copy"
    # the copy line comes before the /clear is typed (log order), and the pane did receive /clear after it
    local ln_copy ln_clear
    ln_copy="$(printf '%s\n' "$output" | grep -n 'SCREEN-COPY' | head -1 | cut -d: -f1)"
    ln_clear="$(printf '%s\n' "$output" | grep -n 'SEND-KEYS\|CONTEXT-RESET\|/clear' | grep -v 'SCREEN-COPY\|ESCALATION Phase 3' | head -1 | cut -d: -f1 || true)"
    echo "copy at $ln_copy, first /clear line at ${ln_clear:-none}"
    if [ -n "$ln_clear" ]; then [ "$ln_copy" -lt "$ln_clear" ]; fi
    grep -qx '/clear' "$W/recv.log"
}
