#!/usr/bin/env bats
# test_inbox_watcher_single.bats — one inbox_watcher.sh per agent and pane
#
# watcher_supervisor.sh (relative path) and switch_cli.sh (absolute path) can start a
# watcher for the same agent within the same few seconds. These tests start real copies
# of the script in a throw-away tree. tmux, inotifywait and pgrep are stubs, and the
# agent name is not in the registry, so no running agent or watcher is touched.
#
# WATCHER_UNDER_TEST=<path> runs the same tests against another version of the script.
#
#   T-WSI-001: two starts at once (relative and absolute path) leave one watcher
#   T-WSI-002: after the watcher alone is stopped, its left-over file watch does not block a new one
#   T-WSI-003: two spellings of one pane leave one watcher
#   T-WSI-004: a watcher left on another pane does not keep the expected one from starting
#   T-WSI-005: every switch_cli.sh call and file watch in the watcher closes the lock fd

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    WATCHER="${WATCHER_UNDER_TEST:-$PROJECT_ROOT/scripts/inbox_watcher.sh}"
    ROOT="$(mktemp -d)"
    mkdir -p "$ROOT/run/scripts" "$ROOT/run/config" "$ROOT/run/queue/tasks" "$ROOT/bin" "$ROOT/flags"
    cp "$WATCHER" "$ROOT/run/scripts/inbox_watcher.sh"
    ln -s "$PROJECT_ROOT/lib" "$ROOT/run/lib"
    ln -s "$PROJECT_ROOT/.venv" "$ROOT/run/.venv"
    : > "$ROOT/run/config/settings.yaml"
    cat > "$ROOT/bin/tmux" <<'EOF'
#!/bin/sh
case "$*" in
    *pane_id*) case "$*" in *agents.8*) echo %8 ;; *) echo %7 ;; esac ;;
    *show-options*) echo claude ;;
esac
exit 0
EOF
    # stays alive longer than the lock wait, as the real 30 s file watch does
    printf '#!/bin/sh\nexec sleep 8\n' > "$ROOT/bin/inotifywait"
    printf '#!/bin/sh\nexit 1\n' > "$ROOT/bin/pgrep"
    chmod +x "$ROOT"/bin/*
    PIDS=()
}

teardown() {
    local pid
    for pid in "${PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
    done
    rm -rf "$ROOT"
}

# start_watcher <log name> <script path> <pane> — appends the pid to PIDS.
# timeout --foreground bounds the run and passes a stop on to the watcher alone,
# so the file watch it started stays behind, as it does after pkill.
start_watcher() {
    local log="$ROOT/$1.log" script="$2" pane="$3"
    (
        cd "$ROOT/run" || exit 1
        exec env -u TMUX -u TMUX_PANE -u __INBOX_WATCHER_TESTING__ PATH="$ROOT/bin:$PATH" \
            IDLE_FLAG_DIR="$ROOT/flags" BUSYGUARD_STATE_DIR="$ROOT/state" BUSYGUARD_NOTIFY_CMD=true \
            METRICS_FILE="$ROOT/metrics.yaml" WATCHER_SINGLE_WAIT_SEC=1 \
            timeout --foreground 40 bash "$script" ashigaru9 "$pane" claude
    ) > "$log" 2>&1 3>&- &
    PIDS+=("$!")
}

alive_count() {
    local pid n=0
    for pid in "${PIDS[@]}"; do
        if kill -0 "$pid" 2>/dev/null; then n=$((n + 1)); fi
    done
    echo "$n"
}

# wait until the watcher behind <log name> has reached its file watch backend line
wait_ready() {
    local i
    for i in $(seq 1 100); do
        if grep -q 'File watch backend' "$ROOT/$1.log" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    cat "$ROOT/$1.log"
    return 1
}

@test "T-WSI-001: two starts at once (relative and absolute path) leave one watcher" {
    start_watcher rel scripts/inbox_watcher.sh test:agents.9
    start_watcher abs "$ROOT/run/scripts/inbox_watcher.sh" test:agents.9
    sleep 4
    cat "$ROOT/rel.log" "$ROOT/abs.log"
    echo "alive=$(alive_count)"
    [ "$(alive_count)" -eq 1 ]
    [ "$(cat "$ROOT/rel.log" "$ROOT/abs.log" | grep -c 'inbox_watcher started')" -eq 1 ]
    [ "$(cat "$ROOT/rel.log" "$ROOT/abs.log" | grep -c 'a watcher already runs')" -eq 1 ]
}

@test "T-WSI-002: after the watcher alone is stopped, its left-over file watch does not block a new one" {
    start_watcher first "$ROOT/run/scripts/inbox_watcher.sh" test:agents.9
    wait_ready first
    sleep 1.5   # the first one is now inside its file watch
    kill "${PIDS[0]}"
    wait "${PIDS[0]}" || true
    start_watcher second scripts/inbox_watcher.sh test:agents.9
    sleep 3
    cat "$ROOT/second.log"
    [ "$(alive_count)" -eq 1 ]
    grep -q 'inbox_watcher started' "$ROOT/second.log"
}

@test "T-WSI-003: two spellings of one pane leave one watcher" {
    start_watcher first scripts/inbox_watcher.sh test:main
    wait_ready first
    start_watcher second scripts/inbox_watcher.sh test:main.0
    sleep 3
    cat "$ROOT/second.log"
    [ "$(alive_count)" -eq 1 ]
    grep -q 'a watcher already runs' "$ROOT/second.log"
}

@test "T-WSI-004: a watcher left on another pane does not keep the expected one from starting" {
    start_watcher stale scripts/inbox_watcher.sh test:agents.8
    wait_ready stale
    start_watcher expected scripts/inbox_watcher.sh test:agents.9
    wait_ready expected
    sleep 2
    [ "$(alive_count)" -eq 2 ]
}

@test "T-WSI-005: every switch_cli.sh call and file watch in the watcher closes the lock fd" {
    local lines
    lines="$(grep -vE '^[[:space:]]*#' "$WATCHER" \
        | grep -E 'bash "\$\{SCRIPT_DIR\}/scripts/switch_cli\.sh"|^[[:space:]]*(inotifywait|fswatch|gtimeout "\$INOTIFY_TIMEOUT") ')"
    echo "$lines"
    [ "$(printf '%s\n' "$lines" | wc -l)" -eq 5 ]
    [ "$(printf '%s\n' "$lines" | grep -c '8>&-')" -eq 5 ]
}
