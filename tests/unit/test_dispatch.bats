#!/usr/bin/env bats
# cmd_210 E-1: scripts/dispatch.sh (task YAML書込 + inbox通知を1コマンドで) のテスト。
#
# 本番の queue/ は一切触らない。DISPATCH_ROOT で一時ディレクトリへルートを差し替え、
# INBOX_WRITE で偽の inbox_write.sh（引数を記録するスタブ）へ差し替える。

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    DISPATCH="$PROJECT_ROOT/scripts/dispatch.sh"

    TEST_ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$TEST_ROOT/queue/tasks" "$TEST_ROOT/scripts"
    export DISPATCH_ROOT="$TEST_ROOT"

    CALL_LOG="$BATS_TEST_TMPDIR/inbox_calls.log"
    : > "$CALL_LOG"
    export CALL_LOG

    # スタブ: 呼出引数を1行1引数で記録。STUB_FAIL=1 なら失敗。
    # 呼出時点の task YAML の内容も記録し、「書込→通知」の順序を検証できるようにする。
    STUB="$TEST_ROOT/scripts/inbox_write.sh"
    cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
{
    echo "CALL"
    for a in "$@"; do echo "ARG:$a"; done
    if [ -f "$DISPATCH_ROOT/queue/tasks/$1.yaml" ]; then
        echo "YAML_AT_CALL:$(tr '\n' '|' < "$DISPATCH_ROOT/queue/tasks/$1.yaml")"
    fi
} >> "$CALL_LOG"
[ "${STUB_FAIL:-0}" = "1" ] && exit 1
exit 0
EOF
    chmod +x "$STUB"
    export INBOX_WRITE="$STUB"
}

valid_yaml() {
    cat <<'EOF'
task:
  task_id: subtask_999_A
  parent_cmd: cmd_999
  status: assigned
  description: |
    テスト用タスク
EOF
}

@test "正常: task YAMLが書込まれ、inbox_write.shが正しい引数で呼ばれる" {
    run bash -c "valid_yaml() { cat <<'EOF'
task:
  task_id: subtask_999_A
  parent_cmd: cmd_999
  status: assigned
EOF
}; valid_yaml | bash '$DISPATCH' ashigaru3"
    [ "$status" -eq 0 ]
    [ -f "$TEST_ROOT/queue/tasks/ashigaru3.yaml" ]
    grep -q 'task_id: subtask_999_A' "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
    [ "$(grep -c '^CALL$' "$CALL_LOG")" -eq 1 ]
    grep -qx 'ARG:ashigaru3' "$CALL_LOG"
    grep -qx 'ARG:タスクYAMLを読んで作業開始せよ。' "$CALL_LOG"
    grep -qx 'ARG:task_assigned' "$CALL_LOG"
    grep -qx 'ARG:karo' "$CALL_LOG"
    # cmd_id/task_id は YAML の parent_cmd / task_id から補われる
    grep -qx 'ARG:--cmd_id=cmd_999' "$CALL_LOG"
    grep -qx 'ARG:--task_id=subtask_999_A' "$CALL_LOG"
}

@test "順序: inbox通知の呼出時点で新しいtask YAMLが既に書込済み" {
    valid_yaml | bash "$DISPATCH" gunshi
    grep -q 'YAML_AT_CALL:.*task_id: subtask_999_A' "$CALL_LOG"
}

@test "オプション: --cmd_id/--task_id/--type/--message が通知に反映される" {
    run bash -c "cat <<'EOF' | bash '$DISPATCH' ashigaru1 --cmd_id=cmd_777 --task_id=subtask_777 --type=clear_command --message='再開せよ'
task:
  task_id: subtask_777
  parent_cmd: cmd_999
EOF"
    [ "$status" -eq 0 ]
    grep -qx 'ARG:再開せよ' "$CALL_LOG"
    grep -qx 'ARG:clear_command' "$CALL_LOG"
    grep -qx 'ARG:--cmd_id=cmd_777' "$CALL_LOG"
    grep -qx 'ARG:--task_id=subtask_777' "$CALL_LOG"
}

@test "空入力: exit 1・何も書かず通知もしない" {
    run bash -c "printf '' | bash '$DISPATCH' ashigaru2"
    [ "$status" -eq 1 ]
    [[ "$output" == *"empty"* ]]
    [ ! -e "$TEST_ROOT/queue/tasks/ashigaru2.yaml" ]
    [ ! -s "$CALL_LOG" ]
}

@test "空白のみの入力も空入力として拒否する" {
    run bash -c "printf '  \n\n' | bash '$DISPATCH' ashigaru2"
    [ "$status" -eq 1 ]
    [ ! -e "$TEST_ROOT/queue/tasks/ashigaru2.yaml" ]
}

@test "不正YAML: exit 1・既存のtask YAMLを壊さず通知もしない" {
    echo "task: {task_id: OLD}" > "$TEST_ROOT/queue/tasks/ashigaru2.yaml"
    run bash -c "printf 'task:\n  task_id: [unclosed\n  bad: : :\n' | bash '$DISPATCH' ashigaru2"
    [ "$status" -eq 1 ]
    [[ "$output" == *"invalid YAML"* ]]
    [ "$(cat "$TEST_ROOT/queue/tasks/ashigaru2.yaml")" = "task: {task_id: OLD}" ]
    [ ! -s "$CALL_LOG" ]
}

@test "task_id欠落: exit 1・書込も通知もしない" {
    run bash -c "printf 'task:\n  parent_cmd: cmd_1\n' | bash '$DISPATCH' ashigaru4"
    [ "$status" -eq 1 ]
    [[ "$output" == *"task_id"* ]]
    [ ! -e "$TEST_ROOT/queue/tasks/ashigaru4.yaml" ]
    [ ! -s "$CALL_LOG" ]
}

@test "トップレベルが task: マップでない: exit 1" {
    run bash -c "printf 'foo:\n  task_id: x\n' | bash '$DISPATCH' ashigaru4"
    [ "$status" -eq 1 ]
    [[ "$output" == *"'task:' mapping"* ]]
    [ ! -e "$TEST_ROOT/queue/tasks/ashigaru4.yaml" ]
}

@test "agent_id不正: exit 1・理由を出力" {
    run bash -c "printf 'task:\n  task_id: x\n' | bash '$DISPATCH' ashigaru8"
    [ "$status" -eq 1 ]
    [[ "$output" == *"invalid agent_id"* ]]
    run bash -c "printf 'task:\n  task_id: x\n' | bash '$DISPATCH' karo"
    [ "$status" -eq 1 ]
    run bash -c "printf 'task:\n  task_id: x\n' | bash '$DISPATCH' ../etc"
    [ "$status" -eq 1 ]
    [ -z "$(ls -A "$TEST_ROOT/queue/tasks")" ]
    [ ! -s "$CALL_LOG" ]
}

@test "agent_id未指定: exit 1" {
    run bash -c "printf 'task:\n  task_id: x\n' | bash '$DISPATCH'"
    [ "$status" -eq 1 ]
    [[ "$output" == *"agent_id is required"* ]]
}

@test "--task_idがYAMLのtask_idと不一致: exit 1・書込も通知もしない" {
    run bash -c "printf 'task:\n  task_id: subtask_1\n' | bash '$DISPATCH' ashigaru5 --task_id=subtask_2"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not match"* ]]
    [ ! -e "$TEST_ROOT/queue/tasks/ashigaru5.yaml" ]
    [ ! -s "$CALL_LOG" ]
}

@test "通知失敗: exit 非0 かつ「書込済みだが通知失敗」を警告する(YAMLは書込済み)" {
    export STUB_FAIL=1
    run bash -c "printf 'task:\n  task_id: subtask_55\n  parent_cmd: cmd_55\n' | bash '$DISPATCH' ashigaru6"
    [ "$status" -ne 0 ]
    [[ "$output" == *"task YAMLは書込済みだが通知失敗"* ]]
    [[ "$output" == *"inbox_write.shを手動で再実行せよ"* ]]
    grep -q 'task_id: subtask_55' "$TEST_ROOT/queue/tasks/ashigaru6.yaml"
}

@test "原子性: 成功後・検証失敗後ともに一時ファイルが残らない" {
    valid_yaml | bash "$DISPATCH" ashigaru7
    run bash -c "printf 'not: [valid' | bash '$DISPATCH' ashigaru7"
    [ "$status" -eq 1 ]
    run bash -c "printf '' | bash '$DISPATCH' ashigaru7"
    [ "$status" -eq 1 ]
    # tasksディレクトリには ashigaru7.yaml だけ(隠しファイル含む)
    [ "$(ls -A "$TEST_ROOT/queue/tasks")" = "ashigaru7.yaml" ]
    # 失敗した上書き試行後も直前の正常内容が残る
    grep -q 'task_id: subtask_999_A' "$TEST_ROOT/queue/tasks/ashigaru7.yaml"
}

@test "通知失敗時も一時ファイルは残らない" {
    export STUB_FAIL=1
    run bash -c "printf 'task:\n  task_id: t1\n' | bash '$DISPATCH' ashigaru1"
    [ "$status" -ne 0 ]
    [ "$(ls -A "$TEST_ROOT/queue/tasks")" = "ashigaru1.yaml" ]
}

@test "構文チェック: bash -n scripts/dispatch.sh" {
    run bash -n "$DISPATCH"
    [ "$status" -eq 0 ]
}

# ---- cmd_331 件H: task.timestamp は date の実値で書く ----

ts_of() { sed -n 's/^  timestamp: "\(.*\)"$/\1/p' "$1"; }

@test "timestamp: 無い task には date の実値が末尾に足され、他の行は不変" {
    before="$(date '+%Y-%m-%dT%H:%M:%S')"
    printf 'task:\n  task_id: s1\n  parent_cmd: cmd_1\n  description: |\n    本文\n    二行目\n  status: assigned\n' | bash "$DISPATCH" ashigaru1
    after="$(date '+%Y-%m-%dT%H:%M:%S')"
    f="$TEST_ROOT/queue/tasks/ashigaru1.yaml"
    got="$(ts_of "$f")"
    [ -n "$got" ]
    [[ ! "$got" < "$before" ]]
    [[ ! "$got" > "$after" ]]
    # 元の7行はそのまま、足されたのは timestamp 1行だけ
    [ "$(wc -l < "$f")" -eq 8 ]
    diff <(head -7 "$f") <(printf 'task:\n  task_id: s1\n  parent_cmd: cmd_1\n  description: |\n    本文\n    二行目\n  status: assigned\n' | head -7)
    python3 -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); assert d['task']['timestamp']==sys.argv[2]" "$f" "$got"
}

@test "timestamp: 手で打った先の刻は date の値に置き換わり、stderr に旧値が出る" {
    before="$(date '+%Y-%m-%dT%H:%M:%S')"
    run bash -c "printf 'task:\n  task_id: s2\n  parent_cmd: cmd_2\n  timestamp: \"2099-01-01T00:00:00\"\n  status: assigned\n' | bash '$DISPATCH' ashigaru2 2>&1 >/dev/null"
    after="$(date '+%Y-%m-%dT%H:%M:%S')"
    [ "$status" -eq 0 ]
    [[ "$output" == *"2099-01-01T00:00:00"* ]]
    f="$TEST_ROOT/queue/tasks/ashigaru2.yaml"
    got="$(ts_of "$f")"
    [[ ! "$got" < "$before" ]]
    [[ ! "$got" > "$after" ]]
    [ "$(grep -c 'timestamp:' "$f")" -eq 1 ]
    grep -qx '  status: assigned' "$f"
}

@test "timestamp: 空値・コメント付き・末尾以外の位置でも1行だけ置き換わる" {
    printf 'task:\n  task_id: s3\n  timestamp:   # 仮\n  parent_cmd: cmd_3\n' | bash "$DISPATCH" ashigaru3
    f="$TEST_ROOT/queue/tasks/ashigaru3.yaml"
    [ "$(grep -c 'timestamp:' "$f")" -eq 1 ]
    [ -n "$(ts_of "$f")" ]
    grep -qx '  parent_cmd: cmd_3' "$f"
    grep -qx '  task_id: s3' "$f"
}

@test "timestamp: task の後ろに別のトップレベルキーがあっても task の中に入る" {
    printf 'task:\n  task_id: s4\n  parent_cmd: cmd_4\nextra:\n  k: v\n' | bash "$DISPATCH" ashigaru4
    f="$TEST_ROOT/queue/tasks/ashigaru4.yaml"
    python3 -c "
import yaml,sys
d=yaml.safe_load(open(sys.argv[1]))
assert 'timestamp' in d['task'], d
assert 'timestamp' not in d['extra'], d
assert d['extra']=={'k':'v'}, d
" "$f"
}

@test "timestamp: 末尾が複数行の block scalar でも壊さず足される" {
    printf 'task:\n  task_id: s5\n  parent_cmd: cmd_5\n  description: |\n    行1\n\n    行3\n' | bash "$DISPATCH" ashigaru5
    f="$TEST_ROOT/queue/tasks/ashigaru5.yaml"
    python3 -c "
import yaml,sys
d=yaml.safe_load(open(sys.argv[1]))['task']
assert d['description']=='行1\n\n行3\n', repr(d['description'])
assert d['timestamp']
" "$f"
}

@test "timestamp: 検証失敗時は何も書かれない(刻の処理が検証の後)" {
    run bash -c "printf 'not: [valid' | bash '$DISPATCH' ashigaru6"
    [ "$status" -eq 1 ]
    [ ! -e "$TEST_ROOT/queue/tasks/ashigaru6.yaml" ]
}

# cmd_541: a note for a task id ending in "letter + 2 or more" without redo_of
suffix_dispatch() { # task_id [extra task line]
    { printf 'task:\n  task_id: %s\n  parent_cmd: cmd_999\n' "$1"
      [ -z "${2:-}" ] || printf '  %s\n' "$2"
      printf '  timestamp: "x"\n'; } >"$BATS_TEST_TMPDIR/in.yaml"
    local rc=0
    bash "$DISPATCH" ashigaru3 <"$BATS_TEST_TMPDIR/in.yaml" >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err" || rc=$?
    echo "$rc"
}
notes() { grep -c 'has no redo_of' "$BATS_TEST_TMPDIR/err" || true; }
written_as_given() { # the file is the input except the stamped timestamp; one notification
    diff <(grep -v '^  timestamp:' "$BATS_TEST_TMPDIR/in.yaml") <(grep -v '^  timestamp:' "$TEST_ROOT/queue/tasks/ashigaru3.yaml")
    [ "$(grep -c '^CALL$' "$CALL_LOG")" -eq 1 ]
}

@test "redo_of note: a trailing number of 2 or more without redo_of prints one line and changes nothing else" {
    for id in subtask_541r2 subtask_097d2 subtask_541r10; do
        : >"$CALL_LOG"
        [ "$(suffix_dispatch "$id")" -eq 0 ]
        [ "$(notes)" -eq 1 ]
        grep -q "task_id '$id'" "$BATS_TEST_TMPDIR/err"
        written_as_given
    done
}

@test "redo_of note: an empty redo_of counts as none" {
    [ "$(suffix_dispatch subtask_541r2 'redo_of:')" -eq 0 ]
    [ "$(notes)" -eq 1 ]
    written_as_given
}

@test "redo_of note: silent when redo_of is written" {
    [ "$(suffix_dispatch subtask_541r2 'redo_of: subtask_541r')" -eq 0 ]
    [ "$(notes)" -eq 0 ]
    written_as_given
}

@test "redo_of note: silent for a trailing 1, no trailing number, or a number not after a letter" {
    for id in subtask_541r1 subtask_541r subtask_999_A subtask_540 subtask_192_2; do
        : >"$CALL_LOG"
        [ "$(suffix_dispatch "$id")" -eq 0 ]
        [ "$(notes)" -eq 0 ]
        written_as_given
    done
}

@test "redo_of note: the exit code of a failed notification stays 2" {
    export STUB_FAIL=1
    [ "$(suffix_dispatch subtask_541r2)" -eq 2 ]
    [ "$(notes)" -eq 1 ]
}

# ---- cmd_541: the rules for every task are appended as task.common_rules ----

give_rules() { # text of the rules file
    mkdir -p "$TEST_ROOT/instructions/common"
    printf '%s' "$1" > "$TEST_ROOT/instructions/common/task_common.txt"
}
RULES=$'- rule one: keep one copy\n- rule two: write noticed\n'
task_with_tail() { # ends with a multi line block and has no timestamp
    printf 'task:\n  task_id: s9\n  parent_cmd: cmd_9\n  status: assigned\n  qc: none\n  redo_of: s8\n  description: |\n    line 1\n\n    status: idle\n'
}
same_but_rules() { # input file, written file, expected rules
    python3 - "$1" "$2" "$3" <<'PY'
import sys
import yaml
before = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
after = yaml.safe_load(open(sys.argv[2], encoding="utf-8"))
rules = after["task"].pop("common_rules")
assert rules == sys.argv[3], repr(rules)
after["task"].pop("timestamp")
before["task"].pop("timestamp", None)
before["task"].pop("common_rules", None)
assert after == before, (before, after)
PY
}

@test "common rules: appended at the end of the task, everything else reads the same" {
    give_rules "$RULES"
    task_with_tail > "$BATS_TEST_TMPDIR/in.yaml"
    bash "$DISPATCH" ashigaru1 < "$BATS_TEST_TMPDIR/in.yaml"
    f="$TEST_ROOT/queue/tasks/ashigaru1.yaml"
    same_but_rules "$BATS_TEST_TMPDIR/in.yaml" "$f" "$RULES"
    [ "$(grep -c '^  common_rules: |$' "$f")" -eq 1 ]
}

@test "common rules: dispatching the written task again keeps one block" {
    give_rules "$RULES"
    task_with_tail > "$BATS_TEST_TMPDIR/in.yaml"
    bash "$DISPATCH" ashigaru1 < "$BATS_TEST_TMPDIR/in.yaml"
    cp "$TEST_ROOT/queue/tasks/ashigaru1.yaml" "$BATS_TEST_TMPDIR/again.yaml"
    bash "$DISPATCH" ashigaru1 < "$BATS_TEST_TMPDIR/again.yaml"
    f="$TEST_ROOT/queue/tasks/ashigaru1.yaml"
    [ "$(grep -c 'common_rules:' "$f")" -eq 1 ]
    [ "$(grep -c 'rule one' "$f")" -eq 1 ]
    same_but_rules "$BATS_TEST_TMPDIR/in.yaml" "$f" "$RULES"
}

@test "common rules: a key written by hand is replaced by the text of the file" {
    give_rules "$RULES"
    printf 'task:\n  task_id: s10\n  common_rules:\n  - old hand text\n  status: assigned\n' | bash "$DISPATCH" ashigaru2
    f="$TEST_ROOT/queue/tasks/ashigaru2.yaml"
    [ "$(grep -c 'common_rules:' "$f")" -eq 1 ]
    [ "$(grep -c 'old hand text' "$f")" -eq 0 ]
    grep -qx '  status: assigned' "$f"
    [ "$(grep -c 'rule two' "$f")" -eq 1 ]
}

@test "common rules: with a top level key after task, the block stays inside task" {
    give_rules "$RULES"
    printf 'task:\n  task_id: s11\n  status: assigned\nextra:\n  k: v\n' | bash "$DISPATCH" ashigaru3
    python3 -c "
import yaml,sys
d=yaml.safe_load(open(sys.argv[1], encoding='utf-8'))
assert 'common_rules' in d['task'], d
assert d['extra']=={'k':'v'}, d
" "$TEST_ROOT/queue/tasks/ashigaru3.yaml"
}

@test "common rules: without the file the task is still written and notified, with one warning" {
    task_with_tail > "$BATS_TEST_TMPDIR/in.yaml"
    run bash -c "bash '$DISPATCH' ashigaru4 < '$BATS_TEST_TMPDIR/in.yaml'"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c 'common rules not added')" -eq 1 ]
    [ "$(grep -c 'common_rules' "$TEST_ROOT/queue/tasks/ashigaru4.yaml")" -eq 0 ]
    [ "$(grep -c '^CALL$' "$CALL_LOG")" -eq 1 ]
}

@test "common rules: an empty file adds nothing and warns" {
    give_rules $'\n'
    run bash -c "printf 'task:\n  task_id: s12\n' | bash '$DISPATCH' ashigaru4"
    [ "$status" -eq 0 ]
    [[ "$output" == *"common rules not added"* ]]
    [ "$(grep -c 'common_rules' "$TEST_ROOT/queue/tasks/ashigaru4.yaml")" -eq 0 ]
}

@test "common rules: the real file is at most 6 lines, names no work place, and reaches a task" {
    real="$PROJECT_ROOT/instructions/common/task_common.txt"
    [ -f "$real" ]
    [ "$(wc -l < "$real")" -le 6 ]
    [ "$(grep -cE 'cmd_?[0-9]+|\.work' "$real")" -eq 0 ]
    mkdir -p "$TEST_ROOT/instructions/common"
    cp "$real" "$TEST_ROOT/instructions/common/task_common.txt"
    task_with_tail > "$BATS_TEST_TMPDIR/in.yaml"
    bash "$DISPATCH" ashigaru5 < "$BATS_TEST_TMPDIR/in.yaml"
    same_but_rules "$BATS_TEST_TMPDIR/in.yaml" "$TEST_ROOT/queue/tasks/ashigaru5.yaml" "$(cat "$real")"$'\n'
}

@test "common rules: done.sh closes a task that ends with the block, and the block is untouched" {
    give_rules "$RULES"
    task_with_tail | bash "$DISPATCH" ashigaru6
    f="$TEST_ROOT/queue/tasks/ashigaru6.yaml"
    cp "$f" "$BATS_TEST_TMPDIR/before.yaml"
    DONE_ROOT="$TEST_ROOT" run bash "$PROJECT_ROOT/scripts/done.sh" task ashigaru6 s9
    [ "$status" -eq 0 ]
    python3 -c "
import yaml,sys
a=yaml.safe_load(open(sys.argv[1], encoding='utf-8'))['task']
b=yaml.safe_load(open(sys.argv[2], encoding='utf-8'))['task']
assert b['status']=='done', b['status']
assert b['common_rules']==a['common_rules'] and b['description']==a['description']
" "$BATS_TEST_TMPDIR/before.yaml" "$f"
}

@test "common rules: the line readers of the cleanup tools read the same values" {
    give_rules "$(cat "$PROJECT_ROOT/instructions/common/task_common.txt")"
    task_with_tail | bash "$DISPATCH" ashigaru7
    f="$TEST_ROOT/queue/tasks/ashigaru7.yaml"
    # work_gc.sh and work_archive.sh: the first status / parent_cmd line
    [ "$(sed -n 's/^[[:space:]]*status:[[:space:]]*"\{0,1\}\([A-Za-z_]*\).*/\1/p' "$f" | head -n 1)" = assigned ]
    [ "$(sed -n 's/^[[:space:]]*parent_cmd:[[:space:]]*"\{0,1\}\([A-Za-z0-9_]*\).*/\1/p' "$f" | head -n 1)" = cmd_9 ]
    # task_gc.py field(): keys at indent 0 or 2
    python3 - "$PROJECT_ROOT/scripts" "$TEST_ROOT" <<'PY'
import os
import sys
os.environ["TASK_GC_ROOT"] = sys.argv[2]
sys.path.insert(0, sys.argv[1])
sys.dont_write_bytecode = True
import task_gc
got = task_gc.task_of("ashigaru7")
want = {"task_id": "s9", "parent_cmd": "cmd_9", "status": "assigned", "qc": "none", "redo_of": "s8"}
assert got == want, got
PY
}
