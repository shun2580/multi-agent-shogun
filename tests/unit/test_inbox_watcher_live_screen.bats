#!/usr/bin/env bats
# test_inbox_watcher_live_screen.bats — cmd_542: a Claude screen with a live spinner or queued messages is busy even
# though the empty input box is on it (lib/agent_status.sh), and the context reset before a new task does not wipe a
# turn that has just started.
# The watcher is copied into a throw-away tree and sourced in testing mode. tmux is a shell function: it serves the
# screen from a file, shows typed text in the input box and records the keys. No real terminal is touched.

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
RULE='───────────────'

setup() {
    W="$BATS_TEST_TMPDIR/w"
    mkdir -p "$W/scripts" "$W/lib" "$W/config" "$W/queue/inbox" "$W/queue/tasks" "$W/queue/reports" \
             "$W/queue/metrics" "$W/flags" "$W/logs"
    export W
    cp "$SCRIPT_DIR"/lib/*.sh "$W/lib/"
    cp "$SCRIPT_DIR/config/settings.yaml.example" "$W/config/settings.yaml"
    cp "$SCRIPT_DIR/scripts/inbox_watcher.sh" "$SCRIPT_DIR/scripts/inbox_write.sh" "$W/scripts/"
    ln -s "$SCRIPT_DIR/.venv" "$W/.venv"
    printf 'task:\n  task_id: subtask_999_A\n  status: assigned\n' > "$W/queue/tasks/ashigaru9.yaml"
    printf 'messages:\n' > "$W/queue/inbox/karo.yaml"
    unread task_assigned
    idle_screen
}

unread() {
    cat > "$W/queue/inbox/ashigaru9.yaml" <<EOF
messages:
- content: task
  from: karo
  id: msg_t1
  read: false
  timestamp: '2026-12-28T08:00:00'
  type: $1
EOF
}

screen_above() { { printf '%s\n' "$@"; printf '%s\n❯ \n%s\n  7d 0%%\n' "$RULE" "$RULE"; } > "$W/screen"; }
idle_screen() { screen_above 'done.' ''; }
working_screen() { screen_above "✻ Working… (${1:-12}s · ↓ 1k tokens)" '  ⎿  Tip: a'; }

# run_watcher <body> — the body runs after the watcher is sourced; T0 is "now" for the watcher
run_watcher() {
    cat > "$W/body.sh" <<EOF
export __INBOX_WATCHER_TESTING__=1 IDLE_FLAG_DIR="$W/flags" BUSYGUARD_STATE_DIR="$W/logs/watcher_busy"
export BUSYGUARD_NOTIFY_CMD=true WK_SCREEN_COPY_DIR="$W/logs/screens"
tmux() {
    case "\$1" in
        capture-pane) cat "$W/screen" ;;
        display-message) case "\$*" in *pane_active*) echo 0 ;; *agent_id*) echo ashigaru9 ;; *) echo %9 ;; esac ;;
        send-keys)
            local last="\${@: -1}"
            printf '%s\n' "\$last" >> "$W/keys"
            case "\$last" in
                Enter|C-u|C-c|Escape) printf 'done.\n%s\n❯ \n%s\n  7d 0%%%%\n' "$RULE" "$RULE" > "$W/screen" ;;
                *) printf 'done.\n%s\n❯ %s\n%s\n  7d 0%%%%\n' "$RULE" "\$last" "$RULE" > "$W/screen" ;;
            esac ;;
        *) return 0 ;;
    esac
}
timeout() { shift; "\$@"; }
pgrep() { return 1; }
sleep() { :; }
export SCRIPT_DIR="$W" AGENT_ID=ashigaru9 PANE_TARGET=fake:0.0 CLI_TYPE=claude
export INBOX="$W/queue/inbox/ashigaru9.yaml" LOCKFILE="$W/queue/inbox/ashigaru9.yaml.lock"
export METRICS_FILE="$W/queue/metrics/ashigaru9_selfwatch.yaml"
unset TMUX TMUX_PANE
source "$W/scripts/inbox_watcher.sh"
set -euo pipefail
T0=\$(date +%s)
at() { export INBOX_WATCHER_TEST_NOW=\$((T0 + \$1)); }
at 0
flag() { touch "$W/flags/shogun_idle_ashigaru9"; }
busy() { local rc=0; agent_is_busy_check fake:0.0 "\${1:-claude}" || rc=\$?; echo "busy_rc=\$rc"; }
working() { { printf '✻ Working… (%ss · ↓ 1k tokens)\n  ⎿  Tip: a\n' "\$1"; printf '%s\n❯ \n%s\n  7d 0%%%%\n' "$RULE" "$RULE"; } > "$W/screen"; }
idle() { printf 'done.\n\n%s\n❯ \n%s\n  7d 0%%%%\n' "$RULE" "$RULE" > "$W/screen"; }
$1
EOF
    : > "$W/keys"
    run bash "$W/body.sh"
    echo "$output"
}

clears() { grep -c '^/clear$' "$W/keys" || true; }
rcs() { grep '^busy_rc=' <<< "$output" | cut -d= -f2 | tr '\n' ' '; }

# ── lib/agent_status.sh ──

@test "live-screen: a spinner with the empty input box below it is busy" {
    working_screen
    run_watcher 'busy; busy ""'
    [ "$(rcs)" = "0 0 " ]
}

@test "live-screen: a spinner pushed far above the input box is busy; so is the queued-messages hint" {
    screen_above '· 合銭… (7m 54s · ↓ 21.7k tokens)' '  ⎿  Tip: a' '     b' '⚔ seat' '    u' 'x' 'y' 'z'
    run_watcher 'busy'
    [ "$(rcs)" = "0 " ]
    printf 'x\n%s\n❯\xc2\xa0Press up to edit queued messages\n%s\n' "$RULE" "$RULE" > "$W/screen"
    run_watcher 'busy'
    [ "$(rcs)" = "0 " ]
}

@test "live-screen: the half-width * spinner is busy too" {
    screen_above '* Working… (12s · ↓ 1k tokens)' '  ⎿  Tip: a' 'b' 'c' 'd' 'e' 'f'
    run_watcher 'busy'
    [ "$(rcs)" = "0 " ]
}

@test "live-screen: a finished turn, a background shell and a quoted spinner line stay idle" {
    screen_above '✻ Cogitated for 7m 41s · done 8:01 AM · 1 shell still running' '  ✻ Working… (3s)' '● said: ✻ Working… (3s)'
    run_watcher 'busy'
    [ "$(rcs)" = "1 " ]
}

@test "live-screen: the same spinner line for 120 seconds is a frozen screen, a moving timer is not" {
    working_screen 12
    run_watcher 'busy; at 119; busy; at 120; busy; at 500; busy; working 13; busy'
    [ "$(rcs)" = "0 0 1 1 0 " ]
    run_watcher 'for i in 0 60 120 180 240; do at $i; working $((12 + i)); busy; done'
    [ "$(rcs)" = "0 0 0 0 0 " ]
}

@test "live-screen: a spinner that went away and came back starts a new count" {
    working_screen 12
    run_watcher 'busy; at 60; idle; busy; at 200; working 12; busy'
    [ "$(rcs)" = "0 1 0 " ]
}

@test "live-screen: the length of a turn is counted afresh after a gap in the readings" {
    working_screen 12
    run_watcher 'busy; at 60; working 13; busy; echo "first=$((_AS_LIVE_FIRST - T0))"
        at 4000; working 14; busy; echo "later=$((_AS_LIVE_FIRST - T0))"'
    [[ "$output" == *"first=0"* ]]
    [[ "$output" == *"later=4000"* ]]
}

@test "live-screen: the reading is for Claude screens only" {
    working_screen
    run_watcher 'busy codex'
    [ "$(rcs)" = "1 " ]
}

@test "live-screen: the unread clock stands still while the screen is live" {
    unread info
    working_screen
    run_watcher 'FIRST_UNREAD_SEEN=$((T0 - 900)); process_unread timeout; echo "seen=$((FIRST_UNREAD_SEEN - T0))"'
    [[ "$output" == *"seen=0"* ]]
    [ ! -s "$W/keys" ]
}

# ── context reset before a new task ──

@test "ctx-reset: held while the screen is live, sent once the seat is idle" {
    working_screen
    run_watcher '
        flag; process_unread timeout; echo "first=$(grep -c "^/clear$" '"$W/keys"' || true)"
        at 300; idle; process_unread timeout'
    [[ "$output" == *"first=0"* ]]
    [ "$(clears)" -eq 1 ]
}

@test "ctx-reset: given up after ten minutes of a busy seat; the nudge still goes" {
    working_screen
    run_watcher '
        flag; process_unread timeout
        FIRST_UNREAD_SEEN=0; at 600; idle; process_unread timeout; at 700; process_unread timeout'
    [ "$(clears)" -eq 0 ]
    [[ "$output" == *"[CTX-RESET-GIVEUP]"* ]]
    grep -q '^inbox1$' "$W/keys"
}

@test "ctx-reset: the wait also counts from a busy cycle that returned early (no idle flag)" {
    working_screen
    run_watcher 'process_unread timeout; FIRST_UNREAD_SEEN=0; at 600; flag; idle; process_unread timeout'
    [ "$(clears)" -eq 0 ]
    [[ "$output" == *"[CTX-RESET-GIVEUP]"* ]]
}

@test "ctx-reset: the wait is forgotten once the task message is read" {
    working_screen
    run_watcher '
        flag; process_unread timeout
        sed -i "s/read: false/read: true/" "$INBOX"; idle; at 100; process_unread timeout
        sed -i "s/read: true/read: false/" "$INBOX"; FIRST_UNREAD_SEEN=0; at 900; process_unread timeout'
    [ "$(clears)" -eq 1 ]
}

@test "ctx-reset: a frozen screen does not hold a clear_command of karo for ever" {
    unread clear_command
    screen_above '✻ Working… (12s · ↓ 1k tokens)' '  ⎿  Tip: a' 'b' 'c' 'd' 'e' 'f'
    run_watcher '
        flag; process_unread timeout; echo "first=$(grep -c "^/clear$" '"$W/keys"' || true)"
        at 121; flag; process_unread timeout'
    [[ "$output" == *"first=0"* ]]
    [ "$(clears)" -eq 1 ]
}

@test "ctx-reset: after a clear_command the recovery message asks for no second /clear" {
    unread clear_command
    run_watcher '
        flag; process_unread timeout
        LAST_CLEAR_TS=0; at 60; flag; idle; process_unread timeout'
    grep -q 'type: task_assigned' "$W/queue/inbox/ashigaru9.yaml"
    [ "$(clears)" -eq 1 ]
}

@test "ctx-reset: after the escalation /clear the unread task asks for no second /clear" {
    run_watcher '
        NEW_CONTEXT_SENT=1; flag; FIRST_UNREAD_SEEN=$((T0 - 300)); process_unread timeout
        STARTUP_PROMPT_SENT=0; LAST_CLEAR_TS=0; at 60; flag; idle; process_unread timeout'
    [ "$(clears)" -eq 1 ]
}
