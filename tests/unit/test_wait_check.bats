#!/usr/bin/env bats

# Tests for scripts/wait_check.py (cmd_550: 待ちの欄を見る道具)
# 本番 queue は触らない: WAIT_CHECK_ROOT を BATS_TEST_TMPDIR 配下に差し替える。

setup() {
  export REPO="$BATS_TEST_DIRNAME/../.."
  export PY="$REPO/.venv/bin/python3"
  export TOOL="$REPO/scripts/wait_check.py"
  export WAIT_CHECK_ROOT="$BATS_TEST_TMPDIR/root"
  export WAIT_CHECK_NOW="2026-12-29T14:00"
  Q="$WAIT_CHECK_ROOT/queue"
  mkdir -p "$Q/reports" "$Q/tasks" "$Q/archive/cmds"
  ledger
}

# 台帳を書く。引数 = cmd の段 (commands: の下)。無ければ空の台帳。
ledger() {
  { echo "commands:"; if [ $# -gt 0 ]; then printf '%s\n' "$1"; fi; } > "$Q/shogun_to_karo.yaml"
}

# cmd の段を 1 つ出す。$1=番号 $2=status $3...=waits の 1 件 (flow の形)
cmd() {
  local id="$1" status="$2" w
  shift 2
  printf -- '- id: %s\n  status: %s\n' "$id" "$status"
  if [ $# -gt 0 ]; then
    echo "  waits:"
    for w in "$@"; do printf '    - %s\n' "$w"; done
  fi
}

closed_cmd() { printf 'commands:\n- id: %s\n  status: %s\n' "$1" "${2:-done}" > "$Q/archive/cmds/$1.yaml"; }

lord() {
  { echo "reports:"; printf '%s\n' "$@"; } > "$Q/lord_reports.yaml"
}

# 軍師の報告。$1=名 $2=席 $3=足軽の task $4=判じ $5=足しの行
verdict() {
  printf 'task_id: %s\nstatus: done\nashigaru_worker_id: %s\nashigaru_task_id: %s\nresult:\n  qa_decision: %s\n%s\n' \
    "$1" "$2" "$3" "$4" "${5:-}" > "$Q/reports/gunshi_report_$1.yaml"
}

report() { printf 'task_id: %s\nparent_cmd: cmd_1\nstatus: done\n' "$2" > "$Q/reports/$1_report_$2.yaml"; }

seat_task() { # $1=席 $2=task_id $3=status $4=足しの行
  printf 'task:\n  task_id: %s\n  parent_cmd: cmd_1\n  status: %s\n%s\n' "$2" "$3" "${4:-}" > "$Q/tasks/$1.yaml"
}

run_tool() { run "$PY" -I -B "$TOOL" "$@"; }

# 出力に、種類と番号が合う行が在り、添え字に $3 を含む
has() {
  printf '%s\n' "$output" | awk -F '\t' -v k="$1" -v n="$2" -v s="${3:-}" \
    '$1 == k && $2 == n && (s == "" || index($6, s)) { f = 1 } END { exit !f }'
}

count() { printf '%s\n' "$output" | grep -c "^$1	" || true; }

@test "「先とし」「その後に」とだけ書いた cmd は待ちに数えない (字も depends_on も読まない)" {
  ledger "- id: cmd_10
  status: pending
  depends_on: [cmd_9]
  command: |
    cmd_9 を先とし、その後に進めよ。終わるまで始めるな。
- id: cmd_11
  status: in_progress
  purpose: 先とし cmd_10
  karo_notes:
    - 'cmd_10 の後にする'"
  run_tool
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "欄の無い待ち: waiting と blocked_on_lord と blocked は waits が無ければ BAD" {
  ledger "$(cmd cmd_10 waiting)
  waiting_on: 別の cmd
$(cmd cmd_11 blocked_on_lord)
$(cmd cmd_12 blocked)"
  run_tool
  [ "$status" -eq 0 ]
  [ "$(count BAD)" -eq 3 ]
  has BAD cmd_10 "waits が無い"
  has BAD cmd_11 "waits が無い"
  has BAD cmd_12 "waits が無い"
  [ "$(printf '%s\n' "$output" | head -n 1)" = "BAD	cmd_10	-	-	-	status が waiting なのに waits が無い" ]
}

@test "形の外れた待ち: why が無い・4 つの外・for が空・part が無い・waits が並びでない" {
  ledger "$(cmd cmd_10 in_progress '{for: [cmd_2], part: x}')
$(cmd cmd_11 in_progress '{why: later, for: [cmd_2], part: x}')
$(cmd cmd_12 in_progress '{why: result, for: [], part: x}')
$(cmd cmd_13 in_progress '{why: result, part: x}')
$(cmd cmd_14 in_progress '{why: result, for: [cmd_2]}')
- id: cmd_15
  status: in_progress
  waits: cmd_2 の後
$(cmd cmd_16 in_progress '{why: result, for: cmd_2, part: x}')"
  run_tool
  [ "$status" -eq 0 ]
  [ "$(count BAD)" -eq 7 ]
  printf '%s\n' "$output" | grep -q '^BAD	cmd_10	-	x	cmd_2	why が無い$'
  has BAD cmd_11 "の外"
  has BAD cmd_12 "for"
  has BAD cmd_13 "for"
  has BAD cmd_14 "part"
  has BAD cmd_15 "並びでない"
  has BAD cmd_16 "for"
}

@test "正しい待ちは WAIT だけで、BAD も DONE も出ない" {
  lord "- {id: lr_1, kind: decision, answered_at: ''}"
  seat_task ashigaru1 subtask_1 assigned
  ledger "$(cmd cmd_2 in_progress)
$(cmd cmd_10 waiting '{why: result, for: [cmd_2], part: all}')
$(cmd cmd_11 blocked_on_lord '{why: lord, for: [lr_1], part: all}')
$(cmd cmd_12 in_progress '{why: file, for: [README.md, subtask_1], part: 取り込み}')
$(cmd cmd_13 in_progress '{why: outside, for: [2026-12-30, "2026-12-29T14:01"], part: 閉じ}')"
  run_tool
  [ "$status" -eq 0 ]
  [ "$(count WAIT)" -eq 4 ]
  [ "$(count BAD)" -eq 0 ]
  [ "$(count DONE)" -eq 0 ]
  has WAIT cmd_12 "README.md」は機械で見られない"
  # 6 欄のタブ区切り
  [ "$(printf '%s\n' "$output" | awk -F '\t' 'NF != 6' | wc -l)" -eq 0 ]
}

@test "相手の cmd が archive か終端なら DONE。取りやめには添え字が付く" {
  closed_cmd cmd_2
  closed_cmd cmd_3 cancelled_by_lord
  printf 'commands:\n- id: cmd_5\n  status: done\n' > "$Q/shogun_to_karo_archive.yaml"
  ledger "$(cmd cmd_4 superseded_by_cmd_9)
$(cmd cmd_10 waiting '{why: result, for: [cmd_2], part: all}')
$(cmd cmd_11 waiting '{why: result, for: [cmd_3], part: all}')
$(cmd cmd_12 waiting '{why: result, for: [cmd_4], part: all}')
$(cmd cmd_13 waiting '{why: result, for: [cmd_5], part: all}')"
  run_tool
  [ "$(count DONE)" -eq 4 ]
  has DONE cmd_10
  ! printf '%s\n' "$output" | grep 'cmd_10' | grep -q '取りやめ' || false
  has DONE cmd_11 "取りやめで閉じた"
  has DONE cmd_12 "取りやめで閉じた"
  has DONE cmd_13
}

@test "相手の一部だけが終わった時は鳴らず、残りを添える" {
  closed_cmd cmd_2
  ledger "$(cmd cmd_3 in_progress)
$(cmd cmd_10 waiting '{why: result, for: [cmd_2, cmd_3], part: all}')"
  run_tool
  [ "$(count DONE)" -eq 0 ]
  has WAIT cmd_10 "残り: cmd_3"
}

@test "番号の書き間違いは終わりに倒さず「見つからない」" {
  lord "- {id: lr_1, kind: decision, answered_at: x}"
  ledger "$(cmd cmd_10 waiting '{why: result, for: [cmd_999], part: all}')
$(cmd cmd_11 waiting '{why: result, for: [subtask_999], part: all}')
$(cmd cmd_12 waiting '{why: lord, for: [lr_999], part: all}')"
  run_tool
  [ "$(count DONE)" -eq 0 ]
  has WAIT cmd_10 "cmd_999 は見つからない"
  has WAIT cmd_11 "subtask_999 は見つからない"
  has WAIT cmd_12 "lr_999 は見つからない"
}

@test "lr: 返事が在れば DONE・差し替えは番号を書き替えよ・kind が result は形の外れ" {
  lord "- {id: lr_1, kind: decision, answered_at: '2026-12-29T10:00:00+09:00', answered_by: karo}" \
       "- {id: lr_2, kind: decision, answered_at: '2026-12-29T10:00:00+09:00', answered_by: superseded, answer_source: lr_3}" \
       "- {id: lr_4, kind: result}"
  ledger "$(cmd cmd_10 blocked_on_lord '{why: lord, for: [lr_1], part: all}')
$(cmd cmd_11 blocked_on_lord '{why: lord, for: [lr_2], part: all}')
$(cmd cmd_12 blocked_on_lord '{why: lord, for: [lr_4], part: all}')"
  run_tool
  has DONE cmd_10
  has DONE cmd_11 "新しい伺い (lr_3) に替わった"
  has BAD cmd_12 "kind が decision でない"
  [ "$(count DONE)" -eq 2 ]
}

@test "刻: 過ぎれば DONE・前は WAIT。YAML が日付の型で読む物も受ける" {
  ledger "$(cmd cmd_10 waiting '{why: outside, for: [2026-12-29], part: all}')
$(cmd cmd_11 waiting '{why: outside, for: ["2026-12-29T14:00"], part: all}')
$(cmd cmd_12 waiting '{why: outside, for: ["2026-12-29T14:01"], part: all}')
$(cmd cmd_13 waiting '{why: outside, for: [2026-12-30], part: all}')
$(cmd cmd_14 waiting '{why: outside, for: [2026-12-29 13:00:00], part: all}')"
  run_tool
  has DONE cmd_10
  has DONE cmd_11
  has WAIT cmd_12
  has WAIT cmd_13
  has DONE cmd_14
  printf '%s\n' "$output" | grep -q '	cmd_14	outside	all	2026-12-29T13:00	'
}

@test "見られない相手だけの待ちは BAD (13:30 も)。見直す日が在れば待ちで、その日に鳴る" {
  ledger "$(cmd cmd_10 waiting '{why: outside, for: [部品の直しが来る事], part: all}')
$(cmd cmd_11 waiting '{why: outside, for: [13:30], part: all}')
$(cmd cmd_12 waiting '{why: outside, for: ["13:30"], part: all}')
$(cmd cmd_13 waiting '{why: outside, for: [部品の直しが来る事, 2027-01-31], part: all}')
$(cmd cmd_14 waiting '{why: outside, for: ["2026-02-30"], part: all}')"
  run_tool
  has BAD cmd_10 "見直す日"
  has BAD cmd_11 "字でも日付でもない"
  has BAD cmd_12 "見直す日"
  has WAIT cmd_13 "機械で見られない"
  has BAD cmd_14 "在り得ない日付"
  WAIT_CHECK_NOW=2027-01-31T00:00 run_tool
  has DONE cmd_13 "機械で見られない。自分で確かめよ"
}

@test "why: file は握る cmd か task が要る" {
  ledger "$(cmd cmd_10 waiting '{why: file, for: [README.md, 2027-01-01], part: all}')"
  run_tool
  has BAD cmd_10 "握る"
}

@test "状態と部分の食い違い: 一部の待ちなのに waiting・in_progress なのに part: all" {
  ledger "$(cmd cmd_10 waiting '{why: outside, for: [2027-01-01], part: 一部}')
$(cmd cmd_11 in_progress '{why: outside, for: [2027-01-01], part: all}')"
  run_tool
  has BAD cmd_10 "part: all の待ちが無い"
  has BAD cmd_11 "part: all の待ちが在る"
  [ "$(count WAIT)" -eq 2 ]
}

@test "閉じた cmd の waits は見ない" {
  ledger "$(cmd cmd_10 done '{why: result, for: [cmd_999], part: all}')
$(cmd cmd_11 cancelled_by_lord '{bad: 1}')"
  run_tool
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "task: 閉じただけで点検の前は鳴らない。合格で DONE" {
  report ashigaru1 subtask_1
  seat_task ashigaru1 subtask_1 done
  ledger "$(cmd cmd_10 waiting '{why: result, for: [subtask_1], part: all}')"
  run_tool
  has WAIT cmd_10 "subtask_1 は点検待ち"
  [ "$(count DONE)" -eq 0 ]
  verdict qc_1 ashigaru1 subtask_1 pass
  run_tool
  has DONE cmd_10
}

@test "task: 点検が不合格の物は終わりに数えない (一番新しい判じを採る)" {
  report ashigaru1 subtask_1
  verdict qc_1 ashigaru1 subtask_1 pass
  touch -d "@$(( $(date +%s) - 3600 ))" "$Q/reports/gunshi_report_qc_1.yaml"
  verdict qc_2 ashigaru1 subtask_1 fail
  ledger "$(cmd cmd_10 waiting '{why: result, for: [subtask_1], part: all}')"
  run_tool
  has WAIT cmd_10 "subtask_1 は点検が不合格"
  [ "$(count DONE)" -eq 0 ]
}

@test "task: 直しの物が合格して supersedes すれば DONE。不合格の報告の supersedes では鳴らない" {
  report ashigaru1 subtask_1
  report ashigaru1 subtask_1b
  verdict qc_1 ashigaru1 subtask_1 fail
  touch -d "@$(( $(date +%s) - 3600 ))" "$Q/reports/gunshi_report_qc_1.yaml"
  verdict qc_2 ashigaru1 subtask_1b fail "supersedes: [subtask_1]"
  ledger "$(cmd cmd_10 waiting '{why: result, for: [subtask_1], part: all}')"
  run_tool
  [ "$(count DONE)" -eq 0 ]
  verdict qc_2 ashigaru1 subtask_1b pass "supersedes: [subtask_1]"
  run_tool
  has DONE cmd_10 "差し替えの物が合格"
}

@test "task: qc: none で done なら DONE。assigned の間は待ち。次の task を配った後は控えで読む" {
  seat_task ashigaru2 subtask_2 assigned "  qc: none"
  ledger "$(cmd cmd_10 waiting '{why: result, for: [subtask_2], part: all}')"
  run_tool
  has WAIT cmd_10
  [ "$(count DONE)" -eq 0 ]
  seat_task ashigaru2 subtask_2 done "  qc: none"
  run_tool
  has DONE cmd_10
  seat_task ashigaru2 subtask_3 assigned
  report ashigaru2 subtask_2
  mkdir -p "$WAIT_CHECK_ROOT/logs/task_gc"
  printf 'ashigaru2\tsubtask_2\t-\n' > "$WAIT_CHECK_ROOT/logs/task_gc/qc_none.tsv"
  run_tool
  has DONE cmd_10
}

@test "qc_X の相手は、その点検の報告の判じで見る" {
  seat_task gunshi qc_9 assigned
  ledger "$(cmd cmd_10 waiting '{why: result, for: [qc_9], part: all}')"
  run_tool
  has WAIT cmd_10
  [ "$(count DONE)" -eq 0 ]
  verdict qc_9 ashigaru1 subtask_1 fail
  run_tool
  has WAIT cmd_10 "qc_9 は点検が不合格"
  verdict qc_9 ashigaru1 subtask_1 pass
  run_tool
  has DONE cmd_10
}

@test "queue/tasks の blocked の task も同じ欄で見る (欄が無ければ BAD)" {
  closed_cmd cmd_2
  seat_task ashigaru1 subtask_1 blocked
  seat_task ashigaru2 subtask_2 blocked '  waits:
    - {why: result, for: [cmd_2], part: all}'
  seat_task ashigaru3 subtask_3 done '  waits:
    - {why: result, for: [cmd_2], part: all}'
  run_tool
  has BAD subtask_1 "waits が無い"
  has DONE subtask_2
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 2 ]
}

@test "並びは BAD → DONE → WAIT、各々は台帳の順" {
  closed_cmd cmd_2
  ledger "$(cmd cmd_10 waiting '{why: outside, for: [2027-01-01], part: all}')
$(cmd cmd_11 waiting '{why: result, for: [cmd_2], part: all}')
$(cmd cmd_12 waiting)
$(cmd cmd_13 waiting '{why: result, for: [cmd_2], part: all}')"
  run_tool
  [ "$(printf '%s\n' "$output" | cut -f1,2 | tr '\t\n' ' ,')" = "BAD cmd_12,DONE cmd_11,DONE cmd_13,WAIT cmd_10," ]
}

@test "--closed はその cmd を for に持つ待ちだけ (判じは同じ)" {
  closed_cmd cmd_2
  ledger "$(cmd cmd_3 in_progress)
$(cmd cmd_10 waiting '{why: result, for: [cmd_2], part: all}')
$(cmd cmd_11 waiting '{why: result, for: [cmd_2, cmd_3], part: all}')
$(cmd cmd_12 waiting '{why: result, for: [cmd_3], part: all}')
$(cmd cmd_13 waiting)"
  run_tool --closed cmd_2
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 2 ]
  has DONE cmd_10
  has WAIT cmd_11 "残り: cmd_3"
}

@test "台帳が読めない: ERR の 1 行だけで終了 3 (無い・壊れている・lr の表・task)" {
  printf 'commands:\n- id: cmd_1\n  status: [\n' > "$Q/shogun_to_karo.yaml"
  run_tool
  [ "$status" -eq 3 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "ERR	-	-	-	-	queue/shogun_to_karo.yaml が読めない"* ]]
  rm -f "$Q/shogun_to_karo.yaml"
  run_tool
  [ "$status" -eq 3 ]
  ledger "$(cmd cmd_10 waiting)
$(cmd cmd_11 waiting '{why: lord, for: [lr_1], part: all}')"
  run_tool
  [ "$status" -eq 3 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == *"lord_reports.yaml"* ]]
  ledger
  printf 'task:\n  status: blocked\n  bad: [\n' > "$Q/tasks/ashigaru1.yaml"
  run_tool
  [ "$status" -eq 3 ]
  # 終わった task の file が壊れていても、待ちは見る
  printf 'task:\n  status: done\n  bad: [\n' > "$Q/tasks/ashigaru1.yaml"
  run_tool
  [ "$status" -eq 0 ]
}

@test "使い方の誤りは 2" {
  run_tool --closed
  [ "$status" -eq 2 ]
  run_tool --closed 5
  [ "$status" -eq 2 ]
  run_tool --all
  [ "$status" -eq 2 ]
}

@test "読むだけ: どの file も書き換えず、増やさない" {
  closed_cmd cmd_2
  report ashigaru1 subtask_1
  verdict qc_1 ashigaru1 subtask_1 pass
  seat_task ashigaru1 subtask_1 done
  ledger "$(cmd cmd_10 waiting '{why: result, for: [cmd_2, subtask_1], part: all}')"
  before="$(cd "$WAIT_CHECK_ROOT" && find . -type f -exec sha256sum {} + | sort -k2)"
  run_tool
  has DONE cmd_10
  [ "$before" = "$(cd "$WAIT_CHECK_ROOT" && find . -type f -exec sha256sum {} + | sort -k2)" ]
}

@test "読むだけ: 伺いの相手が在り殿の返事が届いていても、台帳も dashboard も書き換えない" {
  lord "- {id: lr_20261229_000000_0001, kind: decision, close_on: answer, answered_at: ''}"
  mkdir -p "$Q/inbox"
  printf 'messages:\n- id: msg_1\n  from: lord\n  content: "lr_20261229_000000_0001 はい"\n' > "$Q/inbox/shogun.yaml"
  printf '<!-- lr-open:begin -->\nold\n<!-- lr-open:end -->\n' > "$WAIT_CHECK_ROOT/dashboard.md"
  ledger "$(cmd cmd_10 blocked_on_lord '{why: lord, for: [lr_20261229_000000_0001], part: all}')"
  before="$(cd "$WAIT_CHECK_ROOT" && find . -type f -exec sha256sum {} + | sort -k2)"
  run_tool
  [ "$status" -eq 0 ]
  has WAIT cmd_10
  [ "$before" = "$(cd "$WAIT_CHECK_ROOT" && find . -type f -exec sha256sum {} + | sort -k2)" ]
}
