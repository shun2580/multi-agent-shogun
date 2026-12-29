#!/usr/bin/env bats
# test_stop_hook.bats — stop_hook_inbox.sh unit tests
#
# Calls the REAL production script with env var overrides:
#   __STOP_HOOK_SCRIPT_DIR → points to test temp directory
#   __STOP_HOOK_AGENT_ID   → mocks tmux agent detection
#
# テスト構成:
#   T-HOOK-001: stop_hook_active=true → exit 0
#   T-HOOK-002: agent不明 → exit 0
#   T-HOOK-003: agent_id=shogun → exit 0
#   T-HOOK-004: 完了メッセージ → inbox_writeが呼ばれる (report_completed)
#   T-HOOK-005: エラーメッセージ → inbox_writeが呼ばれる (error_report)
#   T-HOOK-006: 中立メッセージ → inbox_write呼ばれない
#   T-HOOK-007: last_assistant_message空 → inbox_write呼ばれない
#   T-HOOK-008: inbox未読あり → block JSON出力
#   T-HOOK-009: inbox未読なし + 完了メッセージ → exit 0 + 通知あり
#   T-HOOK-010: inbox未読あり + 完了メッセージ → block + 通知あり

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
HOOK_SCRIPT="$SCRIPT_DIR/scripts/stop_hook_inbox.sh"

setup() {
    TEST_TMP="$(mktemp -d)"
    mkdir -p "$TEST_TMP/scripts"
    mkdir -p "$TEST_TMP/queue/inbox"

    # Mock inbox_write.sh — logs arguments to file
    cat > "$TEST_TMP/scripts/inbox_write.sh" << 'MOCK'
#!/bin/bash
echo "$@" >> "$(dirname "$0")/../inbox_write_calls.log"
MOCK
    chmod +x "$TEST_TMP/scripts/inbox_write.sh"
}

teardown() {
    rm -rf "$TEST_TMP"
}

# Helper: run the REAL hook script with test overrides
run_hook() {
    local json="$1"
    local agent_id="${2:-ashigaru1}"
    __STOP_HOOK_SCRIPT_DIR="$TEST_TMP" \
    __STOP_HOOK_AGENT_ID="$agent_id" \
    run bash "$HOOK_SCRIPT" <<< "$json"
}

# Helper: run with no agent ID set
run_hook_no_agent() {
    local json="$1"
    __STOP_HOOK_SCRIPT_DIR="$TEST_TMP" \
    __STOP_HOOK_AGENT_ID="" \
    run bash "$HOOK_SCRIPT" <<< "$json"
}

@test "T-HOOK-001: stop_hook_active=true skips all processing" {
    run_hook '{"stop_hook_active": true, "last_assistant_message": "任務完了"}'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "T-HOOK-002: unknown agent (empty agent_id) exits 0" {
    run_hook_no_agent '{"stop_hook_active": false}'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "T-HOOK-003: shogun agent always exits 0" {
    run_hook '{"stop_hook_active": false, "last_assistant_message": "任務完了"}' "shogun"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "T-HOOK-004: completion message triggers inbox_write to karo" {
    run_hook '{"stop_hook_active": false, "last_assistant_message": "任務完了でござる。report YAML更新済み。"}'
    [ "$status" -eq 0 ]
    [ -f "$TEST_TMP/inbox_write_calls.log" ]
    grep -q "karo" "$TEST_TMP/inbox_write_calls.log"
    grep -q "report_completed" "$TEST_TMP/inbox_write_calls.log"
    grep -q "ashigaru1" "$TEST_TMP/inbox_write_calls.log"
}

@test "T-HOOK-005: error message triggers inbox_write to karo" {
    run_hook '{"stop_hook_active": false, "last_assistant_message": "ファイルが見つからない。エラーで中断する。"}'
    [ "$status" -eq 0 ]
    [ -f "$TEST_TMP/inbox_write_calls.log" ]
    grep -q "karo" "$TEST_TMP/inbox_write_calls.log"
    grep -q "error_report" "$TEST_TMP/inbox_write_calls.log"
}

@test "T-HOOK-006: neutral message does not trigger inbox_write" {
    run_hook '{"stop_hook_active": false, "last_assistant_message": "待機する。次の指示を待つ。"}'
    [ "$status" -eq 0 ]
    [ ! -f "$TEST_TMP/inbox_write_calls.log" ]
}

@test "T-HOOK-007: empty last_assistant_message does not trigger inbox_write" {
    run_hook '{"stop_hook_active": false, "last_assistant_message": ""}'
    [ "$status" -eq 0 ]
    [ ! -f "$TEST_TMP/inbox_write_calls.log" ]
}

@test "T-HOOK-008: unread inbox messages produce block JSON" {
    cat > "$TEST_TMP/queue/inbox/ashigaru1.yaml" << 'YAML'
messages:
  - id: msg_001
    from: karo
    type: task_assigned
    content: "新タスクだ"
    read: false
YAML
    run_hook '{"stop_hook_active": false, "last_assistant_message": ""}'
    [ "$status" -eq 0 ]
    echo "$output" | grep -q '"decision"'
    echo "$output" | grep -q '"block"'
}

@test "T-HOOK-009: no unread + completion message exits 0 with notification" {
    cat > "$TEST_TMP/queue/inbox/ashigaru1.yaml" << 'YAML'
messages:
  - id: msg_001
    from: karo
    type: task_assigned
    content: "古いメッセージ"
    read: true
YAML
    run_hook '{"stop_hook_active": false, "last_assistant_message": "タスク完了した。report YAML updated。"}'
    [ "$status" -eq 0 ]
    [ -z "$output" ] || ! echo "$output" | grep -q '"block"'
    [ -f "$TEST_TMP/inbox_write_calls.log" ]
    grep -q "report_completed" "$TEST_TMP/inbox_write_calls.log"
}

@test "T-HOOK-010: unread inbox + completion message blocks AND notifies" {
    cat > "$TEST_TMP/queue/inbox/ashigaru1.yaml" << 'YAML'
messages:
  - id: msg_001
    from: karo
    type: task_assigned
    content: "次のタスク"
    read: false
YAML
    run_hook '{"stop_hook_active": false, "last_assistant_message": "任務完了でござる。"}'
    [ "$status" -eq 0 ]
    echo "$output" | grep -q '"block"'
    [ -f "$TEST_TMP/inbox_write_calls.log" ]
    grep -q "report_completed" "$TEST_TMP/inbox_write_calls.log"
}

# --- T-HOOK-011..016: a clear_command is the watcher's to deliver, not the seat's (cmd_541) ---

# A fake inotifywait records each wait and, when told, lets a message arrive during it
_fake_wait() {
    mkdir -p "$TEST_TMP/bin"
    cat > "$TEST_TMP/bin/inotifywait" << 'MOCK'
#!/bin/bash
root="$(dirname "$0")/.."
echo wait >> "$root/wait.log"
[ ! -f "$root/arrives.yaml" ] || cp "$root/arrives.yaml" "$root/queue/inbox/ashigaru1.yaml"
MOCK
    chmod +x "$TEST_TMP/bin/inotifywait"
    PATH="$TEST_TMP/bin:$PATH"
    export IDLE_FLAG_DIR="$TEST_TMP"
    unset BUSYGUARD_STATE_DIR
}
_waits() { if [ -f "$TEST_TMP/wait.log" ]; then grep -c wait "$TEST_TMP/wait.log"; else echo 0; fi; }
_msgs() {   # <file> <type> <content> [<type> <content> ...]
    local f="$1" n=0
    shift
    echo "messages:" > "$f"
    while [ "$#" -ge 2 ]; do
        n=$((n + 1))
        printf -- '- id: m%s\n  from: karo\n  type: %s\n  content: "%s"\n  read: false\n' "$n" "$1" "$2" >> "$f"
        shift 2
    done
}
STOP='{"stop_hook_active": false, "last_assistant_message": ""}'
AGAIN='{"stop_hook_active": true, "last_assistant_message": ""}'

@test "T-HOOK-011: only a clear_command unread: the seat may stop at once and is told nothing" {
    _fake_wait
    _msgs "$TEST_TMP/queue/inbox/ashigaru1.yaml" clear_command "start-the-new-task"
    run_hook "$STOP"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(_waits)" -eq 0 ]
    [ -f "$TEST_TMP/shogun_idle_ashigaru1" ]
    grep -q 'read: false' "$TEST_TMP/queue/inbox/ashigaru1.yaml"
}

@test "T-HOOK-012: other unread messages still block; the clear_command is left out of the text and the count" {
    _fake_wait
    _msgs "$TEST_TMP/queue/inbox/ashigaru1.yaml" clear_command "start-the-new-task" info "hello-there" model_switch "/model opus"
    run_hook "$STOP"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q '"block"'
    echo "$output" | grep -q 'hello-there'
    echo "$output" | grep -q '/model opus'
    echo "$output" | grep -q 'inbox未読2件'
    ! echo "$output" | grep -q 'start-the-new-task' || false
}

@test "T-HOOK-013: a pending /clear at the watcher: no wait. Without it the hook waits as before" {
    _fake_wait
    echo "messages: []" > "$TEST_TMP/queue/inbox/ashigaru1.yaml"
    run_hook "$STOP"
    [ "$(_waits)" -eq 1 ]
    mkdir -p "$TEST_TMP/logs/watcher_busy"
    : > "$TEST_TMP/logs/watcher_busy/ashigaru1.clear_pending"
    run_hook "$STOP"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(_waits)" -eq 1 ]
    run_hook "$AGAIN"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(_waits)" -eq 1 ]
}

@test "T-HOOK-014: a clear_command that arrives during the wait does not block (both passes)" {
    _fake_wait
    local json
    for json in "$STOP" "$AGAIN"; do
        echo "messages: []" > "$TEST_TMP/queue/inbox/ashigaru1.yaml"
        _msgs "$TEST_TMP/arrives.yaml" clear_command "start-the-new-task"
        run_hook "$json"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
    [ "$(_waits)" -eq 2 ]
}

@test "T-HOOK-015: a task message that arrives during the wait still blocks (both passes)" {
    _fake_wait
    local json
    for json in "$STOP" "$AGAIN"; do
        echo "messages: []" > "$TEST_TMP/queue/inbox/ashigaru1.yaml"
        _msgs "$TEST_TMP/arrives.yaml" task_assigned "next-one"
        run_hook "$json"
        [ "$status" -eq 0 ]
        echo "$output" | grep -q '"block"'
    done
}

@test "T-HOOK-016: an inbox that does not parse still blocks on its unread lines" {
    _fake_wait
    printf 'messages:\n- type: [unclosed\n  read: false\n' > "$TEST_TMP/queue/inbox/ashigaru1.yaml"
    run_hook "$STOP"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q '"block"'
}
