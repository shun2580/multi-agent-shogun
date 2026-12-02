#!/usr/bin/env bats
# cmd_331 件H: scripts/report_skeleton.sh — 報告の骨組みの timestamp は date の実値で入る。
# 本物の queue/ は触らぬ。REPORT_SKELETON_ROOT で試しの root に向ける。

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    SKEL="$PROJECT_ROOT/scripts/report_skeleton.sh"
    TEST_ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$TEST_ROOT/queue/tasks"
    export REPORT_SKELETON_ROOT="$TEST_ROOT"
    printf 'task:\n  task_id: subtask_77a\n  parent_cmd: cmd_77\n  status: assigned\n' > "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
}

ts_of() { sed -n 's/^timestamp: "\([^"]*\)".*$/\1/p'; }

@test "足軽: task YAML から task_id/parent_cmd を読み、timestamp は date と一致" {
    before="$(date '+%Y-%m-%dT%H:%M:%S')"
    run bash "$SKEL" ashigaru3
    after="$(date '+%Y-%m-%dT%H:%M:%S')"
    [ "$status" -eq 0 ]
    got="$(printf '%s\n' "$output" | ts_of)"
    [[ ! "$got" < "$before" ]]
    [[ ! "$got" > "$after" ]]
    printf '%s\n' "$output" | python3 -c "
import sys,yaml
d=yaml.safe_load(sys.stdin)
assert d['worker_id']=='ashigaru3' and d['task_id']=='subtask_77a' and d['parent_cmd']=='cmd_77'
assert d['skill_candidate']['found'] is False
for k in ('worker_id','task_id','parent_cmd','status','timestamp','result','skill_candidate'):
    assert k in d, k
"
}

@test "引数で task_id/parent_cmd を渡せる(task YAML が無くてもよい)" {
    run bash "$SKEL" ashigaru5 subtask_9 cmd_9
    [ "$status" -eq 0 ]
    [[ "$output" == *"task_id: subtask_9"* ]]
    [[ "$output" == *"parent_cmd: cmd_9"* ]]
}

@test "軍師の骨組みも出て YAML として読める" {
    run bash "$SKEL" gunshi gunshi_qc_1 cmd_1
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" | python3 -c "
import sys,yaml
d=yaml.safe_load(sys.stdin)
assert d['worker_id']=='gunshi' and d['timestamp'] and d['result']['type']
"
}

@test "不正な agent_id と task 不明は拒否" {
    run bash "$SKEL" karo x y
    [ "$status" -ne 0 ]
    run bash "$SKEL" ashigaru6
    [ "$status" -ne 0 ]
}

@test "構文チェック" {
    run bash -n "$SKEL"
    [ "$status" -eq 0 ]
}
