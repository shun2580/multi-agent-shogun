#!/usr/bin/env bats
# ═══════════════════════════════════════════════════════════════
# E2E-009: OpenCode CLI and the key gate of inbox_watcher
# ═══════════════════════════════════════════════════════════════
# Dormant CLI: restore the original /new and task-done checks when OpenCode is revived.
# While the watcher cannot judge the OpenCode screen, it must:
#   1. Withhold the /new context reset and the inbox nudge (KEY-WITHHELD)
#   2. Leave the pane, the task and the unread message untouched
#   3. Not send a startup prompt
# ═══════════════════════════════════════════════════════════════

# bats file_tags=e2e

load "../test_helper/bats-support/load"
load "../test_helper/bats-assert/load"

# Load E2E helpers
E2E_HELPERS_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/helpers" && pwd)"
source "$E2E_HELPERS_DIR/setup.bash"
source "$E2E_HELPERS_DIR/assertions.bash"
source "$E2E_HELPERS_DIR/tmux_helpers.bash"

# ─── Lifecycle ───

setup_file() {
    command -v tmux &>/dev/null || skip "tmux not available"
    command -v python3 &>/dev/null || skip "python3 not available"
    python3 -c "import yaml" 2>/dev/null || skip "python3-yaml not available"

    # cmd_225: 使い捨てサーバでなければ、ペインを作る前に止まる (SKIP にしない)
    e2e_require_disposable || return 1
    setup_e2e_session 3
}

teardown_file() {
    teardown_e2e_session
}

setup() {
    reset_queues
    sleep 1
}

dump_watcher_log() {
    local log_file="$1"
    echo "=== Watcher log ($log_file) ===" >&2
    cat "$log_file" >&2 2>/dev/null || echo "(log not found)" >&2
    echo "=== End watcher log ===" >&2
}

# ═══════════════════════════════════════════════════════════════
# E2E-009-A: no key reaches an OpenCode pane whose screen cannot be judged
# ═══════════════════════════════════════════════════════════════

@test "E2E-009-A: OpenCode keys are withheld (dormant CLI; restore the original checks on revival)" {
    local ashigaru1_pane
    ashigaru1_pane=$(pane_target 1)

    # 1. Respawn pane with OpenCode mock
    tmux respawn-pane -k -t "$ashigaru1_pane" \
        "IDLE_FLAG_DIR=$IDLE_FLAG_DIR MOCK_CLI_TYPE=opencode MOCK_AGENT_ID=ashigaru1 MOCK_PROCESSING_DELAY=1 MOCK_PROJECT_ROOT=$E2E_QUEUE bash $PROJECT_ROOT/tests/e2e/mock_cli.sh"
    sleep 2
    tmux set-option -p -t "$ashigaru1_pane" @agent_cli "opencode"

    # 2. Place assigned task YAML
    cp "$PROJECT_ROOT/tests/e2e/fixtures/task_ashigaru1_basic.yaml" \
       "$E2E_QUEUE/queue/tasks/ashigaru1.yaml"

    # 3. Send task_assigned message via inbox_write
    bash "$E2E_QUEUE/scripts/inbox_write.sh" "ashigaru1" \
        "タスクYAMLを読んで作業開始せよ。" "task_assigned" "karo"

    # 4. Remember the pane, then start inbox_watcher with OpenCode CLI type
    run wait_for_pane_text "$ashigaru1_pane" "Ask anything" 10
    assert_success
    local pane_before pane_after
    pane_before=$(tmux capture-pane -t "$ashigaru1_pane" -p -J -S -)

    local watcher_pid log_file
    watcher_pid=$(start_inbox_watcher "ashigaru1" 1 "opencode")
    log_file="${E2E_SCRATCH:?E2E_SCRATCH unset}/e2e_inbox_watcher_ashigaru1_$$.log"

    # 5. Let the watcher run past both escalation timers (10s and 20s)
    sleep 30
    dump_watcher_log "$log_file"

    # 6. Both the context reset and the nudge are withheld
    run grep "KEY-WITHHELD.*port=context-reset screen=undetermined" "$log_file"
    assert_success

    run grep "KEY-WITHHELD.*port=nudge screen=undetermined" "$log_file"
    assert_success

    run grep "CONTEXT-RESET.*Sending /new" "$log_file"
    assert_failure

    run grep "Sending startup prompt" "$log_file"
    assert_failure

    # 7. Nothing was typed into the pane, and the work is still waiting
    pane_after=$(tmux capture-pane -t "$ashigaru1_pane" -p -J -S -)
    assert_equal "$pane_after" "$pane_before"
    assert_yaml_field "$E2E_QUEUE/queue/tasks/ashigaru1.yaml" "task.status" "assigned"
    assert [ ! -e "$E2E_QUEUE/queue/reports/ashigaru1_report.yaml" ]
    assert_inbox_unread_count "$E2E_QUEUE/queue/inbox/ashigaru1.yaml" 1

    # Cleanup
    stop_inbox_watcher "$watcher_pid"
}
