#!/usr/bin/env bats
# Tests for scripts/deadline_notice.sh (cmd_367: 期限で殿の判断へ戻す件の見張り)
# 日付・表・状態・台帳はすべて一時の物に差し替える。本物の queue/ には触れぬ。

setup() {
  PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="$PROJECT_ROOT/scripts/deadline_notice.sh"
  export DEADLINE_NOTICE_TABLE="$BATS_TEST_TMPDIR/deadlines.yaml"
  export DEADLINE_NOTICE_STATE="$BATS_TEST_TMPDIR/state/deadline_notice_state.txt"
  export LORD_REPORTS_FILE="$BATS_TEST_TMPDIR/queue/lord_reports.yaml"
  write_table
}

# $1=due $2=status $3=issue
write_table() {
  cat >"$DEADLINE_NOTICE_TABLE" <<EOF
deadlines:
- id: sample-check
  due: ${1:-2026-12-31}
  stage: 7
  raiser: shogun
  lord_decision: "3(守りを緩めること)"
  subject: "検査を警告だけに緩めた"
  question: "上げる契約を立てるか、警告のまま続けるか"
  issue: "${3:-TBD}"
  status: ${2:-open}
EOF
}

on() { DEADLINE_NOTICE_TODAY="$1" run bash "$SCRIPT" "${@:2}"; }

raise_it() {
  printf '結論: 決めてほしい\n' | bash "$PROJECT_ROOT/scripts/lord_reports.sh" append \
    --cmd=deadline_sample-check_2026-12-31 --kind="${1:-decision}"
}

@test "8 days before the due date: prints nothing and writes no state" {
  on 2026-12-23
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$DEADLINE_NOTICE_STATE" ]
}

@test "7 days before: one advance line with days left, question and issue" {
  on 2026-12-24
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "期限の予告(期限 2026-12-31 まであと 7 日): 検査を警告だけに緩めた。"* ]]
  [[ "$output" == *"問い: 上げる契約を立てるか、警告のまま続けるか"* ]]
  [[ "$output" == *"issue: TBD"* ]]
  [[ "$output" == *"段階 7 に入る時はその時点で上げる"* ]]
  [[ "$output" != *"lord_reports.sh append"* ]]
}

@test "advance line appears once a day and again the next day" {
  on 2026-12-30
  [[ "$output" == *"あと 1 日"* ]]
  on 2026-12-30
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  write_table 2026-12-31 open '#12'
  on 2026-12-29
  [[ "$output" == *"あと 2 日"* ]]
  [[ "$output" == *"issue: #12"* ]]
}

@test "on the due date: says today, names the Lord's decision and the raise command" {
  on 2026-12-31
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "期限が来た(今日 2026-12-31 が期限): "* ]]
  [[ "$output" == *"殿の判断の 3(守りを緩めること)として lord_reports に上げよ"* ]]
  [[ "$output" == *"bash scripts/lord_reports.sh append --cmd=deadline_sample-check_2026-12-31 --kind=decision"* ]]
}

@test "after the due date: says how many days passed and repeats until raised" {
  on 2027-01-03
  [[ "$output" == "期限が来た(期限 2026-12-31 を 3 日過ぎた): "* ]]
  first="$output"
  on 2027-01-03
  [ "$output" = "$first" ]
}

@test "once raised in lord_reports: a short line once a day, no raise command" {
  rid="$(raise_it)"
  on 2026-12-31
  [ "$status" -eq 0 ]
  [[ "$output" == "期限の項 sample-check は上げ済み($rid)で表が open のまま"* ]]
  [[ "$output" != *"lord_reports.sh append"* ]]
  on 2026-12-31
  [ -z "$output" ]
  on 2027-01-01
  [[ "$output" == *"上げ済み($rid)"* ]]
}

@test "a told entry still counts as raised" {
  rid="$(raise_it)"
  bash "$PROJECT_ROOT/scripts/lord_reports.sh" told "$rid"
  on 2027-01-01
  [[ "$output" == *"上げ済み($rid)"* ]]
}

@test "a result entry with the same key does not count as raised" {
  raise_it result
  on 2026-12-31
  [[ "$output" == "期限が来た("* ]]
}

@test "a moved due date is a new deadline even if the old one was raised" {
  raise_it
  write_table 2027-03-31
  on 2027-03-31
  [[ "$output" == "期限が来た("* ]]
  [[ "$output" == *"--cmd=deadline_sample-check_2027-03-31"* ]]
}

@test "closed item: nothing, even long after the due date" {
  write_table 2026-12-31 closed
  on 2027-02-01
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "empty list: nothing and success" {
  echo 'deadlines: []' >"$DEADLINE_NOTICE_TABLE"
  on 2027-02-01
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

assert_table_broken() {
  [ "$status" -eq 3 ]
  [[ "$output" == "期限の表が読めぬ("*"直るまで期限を見張れぬ"* ]]
}

@test "broken table: missing file is reported, not silent" {
  export DEADLINE_NOTICE_TABLE="$BATS_TEST_TMPDIR/none.yaml"
  on 2026-12-03
  assert_table_broken
}

@test "broken table: invalid YAML, empty file and wrong shape are reported" {
  printf 'deadlines:\n- id: [unclosed\n' >"$DEADLINE_NOTICE_TABLE"
  on 2026-12-03
  assert_table_broken
  : >"$DEADLINE_NOTICE_TABLE"
  on 2026-12-03
  assert_table_broken
  echo 'deadline: []' >"$DEADLINE_NOTICE_TABLE"
  on 2026-12-03
  assert_table_broken
}

@test "broken table: impossible or non-date due is reported" {
  write_table 2026-13-01
  on 2026-12-03
  assert_table_broken
  write_table '"soon"'
  on 2026-12-03
  assert_table_broken
}

@test "broken table: missing field, unknown field, bad status, bad stage, duplicate id" {
  sed -i '/question:/d' "$DEADLINE_NOTICE_TABLE"
  on 2026-12-03
  assert_table_broken
  [[ "$output" == *"question"* ]]
  write_table; echo '  stauts: open' >>"$DEADLINE_NOTICE_TABLE"
  on 2026-12-03
  assert_table_broken
  write_table 2026-12-31 done
  on 2026-12-03
  assert_table_broken
  write_table; sed -i 's/stage: 7/stage: seven/' "$DEADLINE_NOTICE_TABLE"
  on 2026-12-03
  assert_table_broken
  write_table; sed -n '2,$p' "$DEADLINE_NOTICE_TABLE" >"$BATS_TEST_TMPDIR/dup"; cat "$BATS_TEST_TMPDIR/dup" >>"$DEADLINE_NOTICE_TABLE"
  on 2026-12-03
  assert_table_broken
  [[ "$output" == *"重なっている"* ]]
}

@test "broken ledger: due item is still shown with a warning and exit 3" {
  mkdir -p "$(dirname "$LORD_REPORTS_FILE")"
  echo 'reports: [unclosed' >"$LORD_REPORTS_FILE"
  on 2026-12-31
  [ "$status" -eq 3 ]
  [[ "$output" == "期限が来た("* ]]
  [[ "$output" == *"台帳が読めぬ"* ]]
}

@test "broken ledger far from any deadline: nothing to say" {
  mkdir -p "$(dirname "$LORD_REPORTS_FILE")"
  echo 'reports: [unclosed' >"$LORD_REPORTS_FILE"
  on 2026-12-03
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "broken state file: discarded and the line is shown again" {
  mkdir -p "$(dirname "$DEADLINE_NOTICE_STATE")"
  echo 'garbage' >"$DEADLINE_NOTICE_STATE"
  on 2026-12-30
  [ "$status" -eq 0 ]
  [[ "$output" == *"期限の予告("* ]]
  grep -qx 'shown warn:deadline_sample-check_2026-12-31 2026-12-30' "$DEADLINE_NOTICE_STATE"
}

@test "stage 7 before the due date: asks to raise and exits 1, writes no state" {
  on 2026-12-03 stage 7
  [ "$status" -eq 1 ]
  [[ "$output" == "段階 7 に入る前に上げよ(期限 2026-12-31 まであと 28 日): "* ]]
  [[ "$output" == *"--cmd=deadline_sample-check_2026-12-31 --kind=decision"* ]]
  [ ! -e "$DEADLINE_NOTICE_STATE" ]
}

@test "stage 7 after raising: passes" {
  rid="$(raise_it)"
  on 2026-12-03 stage 7
  [ "$status" -eq 0 ]
  [[ "$output" == "段階 7 の前の確かめ: sample-check は上げ済み($rid)" ]]
}

@test "raised early at stage entry: the open item is mentioned before the due date too" {
  rid="$(raise_it)"
  on 2026-12-03
  [[ "$output" == *"上げ済み($rid)"* ]]
}

@test "stage 6 does not reach a stage 7 item; stage 8 does" {
  on 2026-12-03 stage 6
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  on 2026-12-03 stage 8
  [ "$status" -eq 1 ]
}

@test "stage with a broken table: exit 3 and reported" {
  : >"$DEADLINE_NOTICE_TABLE"
  on 2026-12-03 stage 7
  assert_table_broken
}

@test "usage errors exit 2" {
  on 2026-12-03 stage
  [ "$status" -eq 2 ]
  on 2026-12-03 bogus
  [ "$status" -eq 2 ]
  on 12-03
  [ "$status" -eq 2 ]
}

@test "the tracked table is readable" {
  export DEADLINE_NOTICE_TABLE="$PROJECT_ROOT/docs/factory/deadlines.yaml"
  on 2000-01-01
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  on 2000-01-01 stage 99
  [ "$status" -ne 3 ]
}

@test "shogun instructions call the watcher next to push_notice" {
  grep -q 'bash scripts/deadline_notice.sh' "$PROJECT_ROOT/instructions/shogun.md"
  grep -q 'deadline_notice.sh' "$PROJECT_ROOT/instructions/roles/shogun_role.md"
  grep -q 'deadline_notice.sh stage 7' "$PROJECT_ROOT/docs/factory-design.md"
}
