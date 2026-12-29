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

# ---- cmd_336 (c): md の報告の頭 (--md) ----

md_ts_of() { sed -n 's/^- 刻: \([0-9T:-]*\)(.*$/\1/p'; }

@test "--md: 刻の行は date の実値で、題名・task・担当が付く" {
    before="$(date '+%Y-%m-%dT%H:%M:%S')"
    run bash "$SKEL" --md ashigaru3 "" "cmd_77 件X の報告"
    after="$(date '+%Y-%m-%dT%H:%M:%S')"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | sed -n '1p')" = "# cmd_77 件X の報告" ]
    [[ "$output" == *"- task: subtask_77a / 担当: ashigaru3"* ]]
    got="$(printf '%s\n' "$output" | md_ts_of)"
    [ -n "$got" ]
    [[ ! "$got" < "$before" ]]
    [[ ! "$got" > "$after" ]]
    [[ "$output" == *"date で入れた値。手で打たぬ"* ]]
}

@test "--md: task_id を引数で渡せる(task YAML が無くてもよい)・題名を省くと穴が出る" {
    run bash "$SKEL" --md ashigaru5 subtask_9
    [ "$status" -eq 0 ]
    [[ "$output" == "# <題名を書く>"* ]]
    [[ "$output" == *"- task: subtask_9 / 担当: ashigaru5"* ]]
}

@test "--md: 軍師も使える" {
    run bash "$SKEL" --md gunshi gunshi_qc_1 "QC の報告"
    [ "$status" -eq 0 ]
    [[ "$output" == *"- task: gunshi_qc_1 / 担当: gunshi"* ]]
    [ -n "$(printf '%s\n' "$output" | md_ts_of)" ]
}

@test "--md: 家老は task を省いて使える(担当だけの行になる)" {
    run bash "$SKEL" --md karo
    [ "$status" -eq 0 ]
    [[ "$output" == *"- 担当: karo"* ]]
    [[ "$output" != *"- task:"* ]]
    [ -n "$(printf '%s\n' "$output" | md_ts_of)" ]
}

@test "--md: 軍師の task が idle(task_id 空)でも止まらず、担当だけの行で刻は date と一致" {
    printf 'task:\n  task_id: ""\n  status: idle\n' > "$TEST_ROOT/queue/tasks/gunshi.yaml"
    before="$(date '+%Y-%m-%dT%H:%M:%S')"
    run bash "$SKEL" --md gunshi "" "idle 中の報告"
    after="$(date '+%Y-%m-%dT%H:%M:%S')"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | sed -n '1p')" = "# idle 中の報告" ]
    [[ "$output" == *"- 担当: gunshi"* ]]
    [[ "$output" != *"task:"* ]]
    got="$(printf '%s\n' "$output" | md_ts_of)"
    [[ ! "$got" < "$before" ]]
    [[ ! "$got" > "$after" ]]
}

@test "--md: 足軽は task_id が空なら従来どおり止まる(軍師だけ緩める)" {
    printf 'task:\n  task_id: ""\n  status: idle\n' > "$TEST_ROOT/queue/tasks/ashigaru6.yaml"
    run bash "$SKEL" --md ashigaru6
    [ "$status" -ne 0 ]
}

@test "--md: 家老は --md の時だけ。task YAML も agent も無ければ拒否" {
    run bash "$SKEL" karo
    [ "$status" -ne 0 ]
    run bash "$SKEL" --md ashigaru6
    [ "$status" -ne 0 ]
    run bash "$SKEL" --md ashigaru9 x
    [ "$status" -ne 0 ]
    run bash "$SKEL" --md
    [ "$status" -ne 0 ]
}

@test "--md を付けない呼びは従来どおり YAML(既存の挙動を壊さぬ)" {
    run bash "$SKEL" ashigaru3
    [ "$status" -eq 0 ]
    [[ "$output" == "worker_id: ashigaru3"* ]]
}

@test "構文チェック" {
    run bash -n "$SKEL"
    [ "$status" -eq 0 ]
}

# ---- subtask_541aa: task の redo_of を報告へ写す ----

@test "redo_of: 引数つきで task_id 一致・redo_of 在り→報告に行が出て YAML として読める" {
    printf 'task:\n  task_id: subtask_77a\n  parent_cmd: cmd_77\n  redo_of: subtask_70z\n  status: assigned\n' > "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
    run bash "$SKEL" ashigaru3 subtask_77a cmd_77
    [ "$status" -eq 0 ]
    [[ "$output" == *"redo_of: subtask_70z"* ]]
    printf '%s\n' "$output" | python3 -c "
import sys,yaml
d=yaml.safe_load(sys.stdin)
assert d['redo_of']=='subtask_70z' and d['task_id']=='subtask_77a' and d['parent_cmd']=='cmd_77'
"
}

@test "redo_of: 無い時は redo_of 行が出ず、従来どおりの出力" {
    run bash "$SKEL" ashigaru3 subtask_77a cmd_77
    [ "$status" -eq 0 ]
    [[ "$output" != *"redo_of"* ]]
    [[ "$output" == "worker_id: ashigaru3"* ]]
}

@test "redo_of: task_id が違えば出ない" {
    printf 'task:\n  task_id: subtask_77a\n  parent_cmd: cmd_77\n  redo_of: subtask_70z\n' > "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
    run bash "$SKEL" ashigaru3 subtask_99 cmd_77
    [ "$status" -eq 0 ]
    [[ "$output" != *"redo_of"* ]]
}

@test "redo_of: 並び・空・字の形が違う値は出ない" {
    for v in "[a, b]" "''" "'a b'" "'../x'" "'- y'" "123"; do
        printf 'task:\n  task_id: subtask_77a\n  parent_cmd: cmd_77\n  redo_of: %s\n' "$v" > "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
        run bash "$SKEL" ashigaru3 subtask_77a cmd_77
        [ "$status" -eq 0 ]
        [[ "$output" != *"redo_of"* ]]
    done
}

@test "redo_of: task の file が無くても従来どおり通る" {
    rm -f "$TEST_ROOT/queue/tasks/ashigaru5.yaml"
    run bash "$SKEL" ashigaru5 subtask_9 cmd_9
    [ "$status" -eq 0 ]
    [[ "$output" != *"redo_of"* ]]
    [[ "$output" == *"task_id: subtask_9"* ]]
}

@test "redo_of: task YAML が読めなくても従来どおり通る" {
    printf 'task: [unclosed\n  redo_of: [\n' > "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
    run bash "$SKEL" ashigaru3 subtask_77a cmd_77
    [ "$status" -eq 0 ]
    [[ "$output" != *"redo_of"* ]]
}

@test "redo_of: 軍師の形でも出て YAML として読める" {
    printf 'task:\n  task_id: gunshi_qc_1\n  parent_cmd: cmd_1\n  redo_of: gunshi_qc_0\n' > "$TEST_ROOT/queue/tasks/gunshi.yaml"
    run bash "$SKEL" gunshi gunshi_qc_1 cmd_1
    [ "$status" -eq 0 ]
    [[ "$output" == *"redo_of: gunshi_qc_0"* ]]
    printf '%s\n' "$output" | python3 -c "
import sys,yaml
d=yaml.safe_load(sys.stdin)
assert d['worker_id']=='gunshi' and d['redo_of']=='gunshi_qc_0'
"
}

# ---- cmd_541: the noticed field ----

@test "noticed: the worker and the reviewer skeletons have an empty result.noticed" {
    for agent in ashigaru3 gunshi; do
        run bash "$SKEL" "$agent" subtask_77a cmd_77
        [ "$status" -eq 0 ]
        printf '%s\n' "$output" | python3 -c "
import sys,yaml
d=yaml.safe_load(sys.stdin)
assert d['result']['noticed']=='', d['result']
"
    done
}

# ---- cmd_546: the task's origin is copied to the report ----

@test "origin: cmd・redo・noticed は足軽の報告へ写る(redo_of が在っても無くても)" {
    local o
    for o in cmd redo noticed; do
        printf 'task:\n  task_id: subtask_77a\n  parent_cmd: cmd_77\n  origin: %s\n' "$o" > "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
        run bash "$SKEL" ashigaru3
        [ "$status" -eq 0 ]
        printf '%s\n' "$output" | grep -qx "origin: $o"
        [[ "$output" != *"redo_of"* ]]
    done
    printf 'task:\n  task_id: subtask_77a\n  parent_cmd: cmd_77\n  redo_of: subtask_70z\n  origin: redo\n' > "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
    run bash "$SKEL" ashigaru3 subtask_77a cmd_77
    printf '%s\n' "$output" | python3 -c "
import sys,yaml
d=yaml.safe_load(sys.stdin)
assert d['origin']=='redo' and d['redo_of']=='subtask_70z'
"
}

@test "origin: 無い・知らぬ値・task_id 違いでは行を出さぬ" {
    local body
    for body in '  task_id: subtask_77a\n' '  task_id: subtask_77a\n  origin: other\n' '  task_id: subtask_78a\n  origin: noticed\n'; do
        printf "task:\n$body  parent_cmd: cmd_77\n" > "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
        run bash "$SKEL" ashigaru3 subtask_77a cmd_77
        [ "$status" -eq 0 ]
        ! printf '%s\n' "$output" | grep -q '^origin:' || false
    done
}
