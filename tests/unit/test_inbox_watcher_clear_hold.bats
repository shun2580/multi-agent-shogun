#!/usr/bin/env bats
# test_inbox_watcher_clear_hold.bats — cmd_542: while a working mark is there, the escalation /clear is not sent
# and the coordinator is told once per seat and task.
# The watcher is copied into a throw-away tree and sourced in testing mode. tmux is a shell function: it serves the
# screen from a file and records the keys. Nothing touches a real terminal, inbox or watcher.

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"

setup() {
    W="$BATS_TEST_TMPDIR/w"
    mkdir -p "$W/scripts" "$W/lib" "$W/config" "$W/queue/inbox" "$W/queue/tasks" "$W/queue/reports" \
             "$W/queue/metrics" "$W/flags" "$W/logs" "$W/.work"
    export W
    cp "$SCRIPT_DIR"/lib/*.sh "$W/lib/"
    cp "$SCRIPT_DIR/config/settings.yaml.example" "$W/config/settings.yaml"
    cp "$SCRIPT_DIR/scripts/inbox_watcher.sh" "$SCRIPT_DIR/scripts/inbox_write.sh" "$W/scripts/"
    ln -s "$SCRIPT_DIR/.venv" "$W/.venv"
    printf 'task:\n  task_id: subtask_999_A\n  status: assigned\n' > "$W/queue/tasks/ashigaru9.yaml"
    cat > "$W/queue/inbox/ashigaru9.yaml" <<'EOF'
messages:
- content: task
  from: karo
  id: msg_t1
  read: false
  timestamp: '2026-12-28T08:00:00'
  type: info
EOF
    printf 'messages:\n' > "$W/queue/inbox/karo.yaml"
    idle_screen
}

idle_screen() { printf 'done.\n\n───────────────\n❯ \n───────────────\n  7d 0%%\n' > "$W/screen"; }
screen_above() { { printf '%s\n' "$@"; printf '───────────────\n❯ \n───────────────\n  7d 0%%\n'; } > "$W/screen"; }

# run_watcher <body> — the body runs after the watcher is sourced; T0 is "now" for the watcher
run_watcher() {
    cat > "$W/body.sh" <<EOF
export __INBOX_WATCHER_TESTING__=1 IDLE_FLAG_DIR="$W/flags" BUSYGUARD_STATE_DIR="$W/logs/watcher_busy"
export BUSYGUARD_NOTIFY_CMD=true WK_SCREEN_COPY_DIR="$W/logs/screens"
tmux() {
    case "\$1" in
        capture-pane) cat "$W/screen" ;;
        display-message) case "\$*" in *pane_active*) echo 0 ;; *agent_id*) echo ashigaru9 ;; *) echo %9 ;; esac ;;
        send-keys) shift; printf '%s\n' "\$*" >> "$W/keys" ;;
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
export INBOX_WATCHER_TEST_NOW=\$T0
# the unread message is <age> seconds old; one cycle
cycle() { FIRST_UNREAD_SEEN=\$((T0 - \$1)); process_unread timeout; }
$1
EOF
    : > "$W/keys"
    run bash "$W/body.sh"
    echo "$output"
}

cleared() { grep -q '/clear' "$W/keys"; }
told() { grep -c 'from: inbox_watcher' "$W/queue/inbox/karo.yaml" || true; }

@test "clear-hold: an idle seat with no mark still gets /clear, and karo is told nothing" {
    run_watcher 'cycle 300'
    [ "$status" -eq 0 ]
    cleared
    [ "$(told)" -eq 0 ]
}

@test "clear-hold: a spinner far above the input box holds /clear even after the time limit" {
    screen_above '✻ 合銭… (7m 54s · ↓ 21.7k tokens)' '  ⎿  Tip: a' '     b' '⚔ seat' '    update' 'x' 'y'
    run_watcher 'cycle 7200'
    [ "$status" -eq 0 ]
    ! cleared || false
    [ "$(told)" -eq 0 ]
}

@test "clear-hold: the half-width * spinner far above the input box holds /clear" {
    screen_above '* Working… (7m 54s · ↓ 21.7k tokens)' '  ⎿  Tip: a' '     b' '⚔ seat' '    update' 'x' 'y'
    run_watcher 'cycle 7200'
    [ "$status" -eq 0 ]
    ! cleared || false
}

@test "clear-hold: the queued-messages hint holds /clear" {
    printf 'x\n───────────────\n❯ Press up to edit queued messages\n───────────────\n' > "$W/screen"
    run_watcher 'cycle 7200'
    [ "$status" -eq 0 ]
    ! cleared || false
}

@test "clear-hold: a turn live for an hour with unread messages is told to karo once" {
    spin() { { printf '✻ Working… (%s · ↓ 1k tokens)\n' "$1"; printf 'queued %s\n' 1 2 3 4 5 6 7 8 9 10 11 12 13 14
              printf '───────────────\n❯ \n───────────────\n'; } > "$W/screen.$2"; }
    spin 1s a; spin 2s b
    cp "$W/screen.a" "$W/screen"
    run_watcher '
        at() { export INBOX_WATCHER_TEST_NOW=$((T0 + $1)); }
        i=0
        while [ "$i" -le 3660 ]; do
            at "$i"
            if (( i / 60 % 2 )); then cp "$W/screen.b" "$W/screen"; else cp "$W/screen.a" "$W/screen"; fi
            cycle 300
            if [ "$i" -eq 3540 ]; then echo "before=$(grep -c "from: inbox_watcher" "$W/queue/inbox/karo.yaml" || true)"; fi
            i=$((i + 60))
        done'
    [ "$status" -eq 0 ]
    [[ "$output" == *"before=0"* ]]
    [ "$(told)" -eq 1 ]
    ! cleared || false
}

@test "clear-hold: a long turn that busy_guard already sees gets no second message" {
    spin() { printf '✻ Working… (%s · ↓ 1k tokens)\n───────────────\n❯ \n───────────────\n' "$1" > "$W/screen.$2"; }
    spin 1s a; spin 2s b
    cp "$W/screen.a" "$W/screen"
    run_watcher '
        i=0
        while [ "$i" -le 3660 ]; do
            export INBOX_WATCHER_TEST_NOW=$((T0 + i))
            if (( i / 60 % 2 )); then cp "$W/screen.b" "$W/screen"; else cp "$W/screen.a" "$W/screen"; fi
            cycle 300
            i=$((i + 60))
        done'
    [ "$status" -eq 0 ]
    [[ "$output" != *"[CLEAR-HOLD]"* ]]
    ! cleared || false
}

@test "clear-hold: the line of a finished turn is no spinner" {
    screen_above '✻ Cogitated for 7m 41s · done 8:01 AM'
    run_watcher 'cycle 300'
    cleared
}

@test "clear-hold: a screen judged working shortly before holds /clear, then lets it go" {
    screen_above '✻ Working… (12s)'
    run_watcher '
        busy_guard_tick 1
        printf "done.\n───────────────\n❯ \n───────────────\n" > "$W/screen"
        cycle 300; grep -q /clear "$W/keys" && echo EARLY || echo held
        export INBOX_WATCHER_TEST_NOW=$((T0 + 600))
        FIRST_UNREAD_SEEN=$((T0 + 300)); process_unread timeout'
    [ "$status" -eq 0 ]
    [[ "$output" == *"mark=recent"* ]]
    [[ "$output" == *held* && "$output" != *EARLY* ]]
    cleared
}

@test "clear-hold: a background shell still running holds /clear until the limit" {
    screen_above '✻ Cogitated for 7m 41s · done 8:01 AM · 1 shell still running'
    run_watcher 'cycle 517'
    ! cleared || false
    [[ "$output" == *"mark=shell"* ]]
    run_watcher 'cycle 3600'
    cleared
}

@test "clear-hold: the shell count in the status bar holds /clear" {
    printf 'done.\n───────────────\n❯ \n───────────────\n  ⏵⏵ bypass permissions on · 1 shell · e\n' > "$W/screen"
    run_watcher '_ch_hold 300 $T0 && echo "HELD $CH_MARK"'
    [[ "$output" == *"HELD shell"* ]]
}

@test "clear-hold: a monitor still running holds /clear" {
    screen_above '✻ Cogitated for 7m 41s · done 8:01 AM · 1 monitor still running'
    run_watcher '_ch_hold 300 $T0 && echo "HELD $CH_MARK"'
    [[ "$output" == *"HELD shell"* ]]
}

@test "clear-hold: the turn line with no-break spaces holds /clear" {
    screen_above $'✻\xc2\xa0Cogitated for 7m 41s · done 8:01 AM · 1\xc2\xa0shell\xc2\xa0still running'
    run_watcher '_ch_hold 300 $T0 && echo "HELD $CH_MARK"'
    [[ "$output" == *"HELD shell"* ]]
}

@test "clear-hold: the shell words quoted in a message are no mark" {
    screen_above '  ⎿  log: ✻ Cogitated for 1m · done 8:01 AM · 1 shell still running' 'done.'
    run_watcher 'cycle 517'
    [ "$status" -eq 0 ]
    cleared
}

@test "clear-hold: a turn line that has scrolled far above the input box is no mark" {
    screen_above '✻ Cogitated for 1m · done 8:01 AM · 1 shell still running' a b c d e f g h
    run_watcher 'cycle 517'
    [ "$status" -eq 0 ]
    cleared
}

@test "clear-hold: the monitor count in the status bar holds /clear" {
    printf 'done.\n───────────────\n❯ \n───────────────\n  ⏵⏵ bypass permissions on · 1 monitor · e\n' > "$W/screen"
    run_watcher '_ch_hold 300 $T0 && echo "HELD $CH_MARK"'
    [[ "$output" == *"HELD shell"* ]]
}

@test "clear-hold: a fresh file in the seat's place holds /clear; an old one does not" {
    mkdir -p "$W/.work/cmd999_ashigaru9/f/mut"
    echo log > "$W/.work/cmd999_ashigaru9/f/mut/run.log"
    run_watcher 'cycle 300'
    ! cleared || false
    [[ "$output" == *"mark=files"* ]]
    touch -d '20 minutes ago' "$W/.work/cmd999_ashigaru9/f/mut/run.log"
    run_watcher 'cycle 300'
    cleared
}

@test "clear-hold: a fresh report of the seat holds /clear; another seat's files do not" {
    mkdir -p "$W/.work/cmd999_ashigaru8"
    echo x > "$W/.work/cmd999_ashigaru8/a"
    echo x > "$W/queue/reports/ashigaru8_report.yaml"
    run_watcher 'cycle 300'
    cleared
    echo x > "$W/queue/reports/ashigaru9_report_subtask_999_A.yaml"
    run_watcher 'cycle 300'
    ! cleared || false
}

@test "clear-hold: fresh files stop holding at the limit" {
    echo x > "$W/queue/reports/ashigaru9_report.yaml"
    run_watcher 'cycle 3600'
    cleared
}

@test "clear-hold: karo is told once per task, again for the next task" {
    screen_above '✻ Cogitated for 1m · done 8:01 AM · 1 shell still running'
    run_watcher 'cycle 300; cycle 330'
    [ "$(told)" -eq 1 ]
    run_watcher 'cycle 360'
    [ "$(told)" -eq 1 ]
    sed -i 's/subtask_999_A/subtask_999_B/' "$W/queue/tasks/ashigaru9.yaml"
    run_watcher 'cycle 390'
    [ "$(told)" -eq 2 ]
    grep -q 'subtask_999_B' "$W/queue/inbox/karo.yaml"
}

@test "clear-hold: a failed message to karo is tried again, and /clear stays held" {
    screen_above '✻ Cogitated for 1m · done 8:01 AM · 1 shell still running'
    mv "$W/scripts/inbox_write.sh" "$W/inbox_write.keep"
    run_watcher 'cycle 300'
    [ "$status" -eq 0 ]
    ! cleared || false
    [ "$(told)" -eq 0 ]
    mv "$W/inbox_write.keep" "$W/scripts/inbox_write.sh"
    run_watcher 'cycle 330'
    [ "$(told)" -eq 1 ]
}

@test "clear-hold: the plain nudge still goes while /clear is held" {
    screen_above '✻ Cogitated for 1m · done 8:01 AM · 1 shell still running'
    run_watcher 'cycle 300'
    ! cleared || false
    grep -q 'inbox1' "$W/keys"
}

@test "clear-hold: a clear_command from karo is sent although a mark is there" {
    sed -i 's/type: info/type: clear_command/' "$W/queue/inbox/ashigaru9.yaml"
    echo x > "$W/queue/reports/ashigaru9_report.yaml"
    run_watcher 'process_unread timeout'
    cleared
}
