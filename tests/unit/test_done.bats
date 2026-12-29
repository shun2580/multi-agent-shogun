#!/usr/bin/env bats

# Tests for scripts/done.sh (cmd_210 E-2: done化とarchive移管を1操作に)
# 本番queueは触らない: DONE_ROOT を BATS_TEST_TMPDIR 配下に差し替える。

setup() {
  export DONE_ROOT="$BATS_TEST_TMPDIR/root"
  mkdir -p "$DONE_ROOT/queue/reports"
  export SCRIPT_PATH="$BATS_TEST_DIRNAME/../../scripts/done.sh"
  export BODY="$DONE_ROOT/queue/shogun_to_karo.yaml"

  cat > "$BODY" <<'EOF'
commands:
- id: cmd_001
  timestamp: '2026-01-01T00:00:00Z'
  status: done
  purpose: 既に完了したcmd
- id: cmd_002
  timestamp: '2026-01-02T00:00:00Z'
  priority: high
  status: in_progress
  purpose: |
    複数行の目的
    status: pending と書いてあっても本文は無関係
  acceptance_criteria:
  - 条件A
  - 条件B
- id: cmd_003
  timestamp: '2026-01-03T00:00:00Z'
  status: pending
  purpose: 未着手のcmd
EOF
  cp "$BODY" "$BATS_TEST_TMPDIR/body.orig"
}

# cmd_id のブロックを元ファイルから切り出す(比較用)
block_of() {
  awk -v id="$1" '
    /^- id:/ { on = ($0 == "- id: " id) }
    on { print }
  ' "$2"
}

@test "(a) cmd done: archiveに移り本体から消える" {
  run bash "$SCRIPT_PATH" cmd cmd_002
  [ "$status" -eq 0 ]
  archive="$DONE_ROOT/queue/archive/cmds/cmd_002.yaml"
  [ -f "$archive" ]
  grep -q '^- id: cmd_002$' "$archive"
  grep -q '^  status: done$' "$archive"
  ! grep -q 'status: in_progress' "$archive" || false
  ! grep -q '^- id: cmd_002$' "$BODY" || false
  # 本文中の "status: pending" 文字列(インデント4)は書換対象外
  grep -q '^    status: pending と書いてあっても' "$archive"
}

@test "(b) 他cmdブロックのバイト列が変わらない" {
  run bash "$SCRIPT_PATH" cmd cmd_002
  [ "$status" -eq 0 ]
  for id in cmd_001 cmd_003; do
    diff <(block_of "$id" "$BATS_TEST_TMPDIR/body.orig") <(block_of "$id" "$BODY")
  done
  head -n 1 "$BODY" | grep -qx 'commands:'
  [ "$(grep -c '^- id:' "$BODY")" -eq 2 ]
}

@test "(b2) 末尾ブロックも移管でき、他ブロックは無変更" {
  run bash "$SCRIPT_PATH" cmd cmd_003
  [ "$status" -eq 0 ]
  [ -f "$DONE_ROOT/queue/archive/cmds/cmd_003.yaml" ]
  ! grep -q 'cmd_003' "$BODY" || false
  for id in cmd_001 cmd_002; do
    diff <(block_of "$id" "$BATS_TEST_TMPDIR/body.orig") <(block_of "$id" "$BODY")
  done
}

@test "(c) 存在しないcmd_id: exit 1 かつ本体無変更・archive無し" {
  run bash "$SCRIPT_PATH" cmd cmd_999
  [ "$status" -eq 1 ]
  [[ "$output" == *"cmd_999"* ]]
  cmp "$BODY" "$BATS_TEST_TMPDIR/body.orig"
  [ ! -e "$DONE_ROOT/queue/archive/cmds/cmd_999.yaml" ]
}

@test "(c2) 不正なcmd_id / 引数不足: exit 1 かつ本体無変更" {
  run bash "$SCRIPT_PATH" cmd "../etc/passwd"
  [ "$status" -eq 1 ]
  run bash "$SCRIPT_PATH" cmd
  [ "$status" -eq 1 ]
  run bash "$SCRIPT_PATH"
  [ "$status" -eq 1 ]
  cmp "$BODY" "$BATS_TEST_TMPDIR/body.orig"
}

@test "(d) archive書込失敗時: 本体が壊れず exit 非0 + 理由" {
  mkdir -p "$DONE_ROOT/queue/archive"
  : > "$DONE_ROOT/queue/archive/cmds"   # ディレクトリになれない通常ファイル → mkdir/書込不能
  run bash "$SCRIPT_PATH" cmd cmd_002
  [ "$status" -ne 0 ]
  [[ "$output" == *"ERROR"* ]]
  cmp "$BODY" "$BATS_TEST_TMPDIR/body.orig"
}

@test "(d2) archive先に同名ファイルが既存: 上書きせず失敗、本体無変更" {
  mkdir -p "$DONE_ROOT/queue/archive/cmds"
  echo "preexisting" > "$DONE_ROOT/queue/archive/cmds/cmd_002.yaml"
  run bash "$SCRIPT_PATH" cmd cmd_002
  [ "$status" -ne 0 ]
  cmp "$BODY" "$BATS_TEST_TMPDIR/body.orig"
  [ "$(cat "$DONE_ROOT/queue/archive/cmds/cmd_002.yaml")" = "preexisting" ]
}

@test "(f) 同じcmdを二度done化: 2回目は明確に失敗し壊れない" {
  run bash "$SCRIPT_PATH" cmd cmd_002
  [ "$status" -eq 0 ]
  cp "$BODY" "$BATS_TEST_TMPDIR/body.after1"
  cp "$DONE_ROOT/queue/archive/cmds/cmd_002.yaml" "$BATS_TEST_TMPDIR/arch.after1"
  run bash "$SCRIPT_PATH" cmd cmd_002
  [ "$status" -eq 1 ]
  [[ "$output" == *"既にarchive済み"* ]]
  cmp "$BODY" "$BATS_TEST_TMPDIR/body.after1"
  cmp "$DONE_ROOT/queue/archive/cmds/cmd_002.yaml" "$BATS_TEST_TMPDIR/arch.after1"
}

@test "(e) report: archive作成 + status done + 冪等 (インデント付きstatus)" {
  report="$DONE_ROOT/queue/reports/ashigaru9_report.yaml"
  cat > "$report" <<'EOF'
report:
  task_id: subtask_x
  status: in_progress
  summary: "テスト"
EOF
  run bash "$SCRIPT_PATH" report "$report"
  [ "$status" -eq 0 ]
  grep -q '^  status: done$' "$report"
  ! grep -q 'in_progress' "$report" || false
  # archiveは書換前(in_progress)のスナップショット
  archived=$(ls "$DONE_ROOT/queue/reports/archive/"ashigaru9_report_*.yaml)
  [ -f "$archived" ]
  grep -q 'in_progress' "$archived"

  # 冪等: 再実行しても status done のまま・内容不変・エラー無し
  cp "$report" "$BATS_TEST_TMPDIR/report.after1"
  run bash "$SCRIPT_PATH" report "$report"
  [ "$status" -eq 0 ]
  cmp "$report" "$BATS_TEST_TMPDIR/report.after1"
  grep -c '^  status: done$' "$report" | grep -qx 1
}

@test "(e2) report: top-level status 形式にも対応" {
  report="$DONE_ROOT/queue/reports/flat.yaml"
  printf 'status: assigned\nnote: x\n' > "$report"
  run bash "$SCRIPT_PATH" report "$report"
  [ "$status" -eq 0 ]
  grep -qx 'status: done' "$report"
  ls "$DONE_ROOT/queue/reports/archive/"flat_*.yaml
}

@test "(e3) report: 存在しないファイル / status無し は exit 1" {
  run bash "$SCRIPT_PATH" report "$DONE_ROOT/queue/reports/nope.yaml"
  [ "$status" -eq 1 ]
  printf 'foo: bar\n' > "$DONE_ROOT/queue/reports/nostatus.yaml"
  run bash "$SCRIPT_PATH" report "$DONE_ROOT/queue/reports/nostatus.yaml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"status"* ]]
}

# ---- cmd_215: 終端 status (done_with_caveat/superseded/cancelled/failed) を done へ潰さない ----

# 2ブロックの shogun_to_karo.yaml を作る: $1=id $2=status行の値部分(行末コメント込み可)
make_body_with_status() {
  cat > "$BODY" <<YAML
commands:
- id: $1
  timestamp: '2026-02-01T00:00:00Z'
  status: $2
  purpose: |
    本文
    status: pending と書いてあっても無関係
- id: cmd_other
  timestamp: '2026-02-02T00:00:00Z'
  status: pending
  purpose: 他のcmd
YAML
  cp "$BODY" "$BATS_TEST_TMPDIR/body.t215"
}

@test "(g) cmd: 終端 status (done_with_caveat/superseded/cancelled/failed) は archive 先でも元の値のまま・本体から除去" {
  for st in done_with_caveat superseded cancelled failed; do
    make_body_with_status cmd_t215 "$st"
    run bash "$SCRIPT_PATH" cmd cmd_t215
    [ "$status" -eq 0 ]
    archive="$DONE_ROOT/queue/archive/cmds/cmd_t215.yaml"
    grep -qx "  status: $st" "$archive"
    ! grep -qx '  status: done' "$archive" || false
    ! grep -q '^- id: cmd_t215$' "$BODY" || false
    [[ "$output" == *"(本体から除去済み"* ]]
    [[ "$output" == *"status 保持: $st"* ]]
    rm -f "$archive"
  done
}

@test "(g2) cmd: 行末コメント付き終端 status 行はバイト不変" {
  make_body_with_status cmd_t215 'done_with_caveat  # 理由: 一部未達'
  run bash "$SCRIPT_PATH" cmd cmd_t215
  [ "$status" -eq 0 ]
  grep -qxF '  status: done_with_caveat  # 理由: 一部未達' "$DONE_ROOT/queue/archive/cmds/cmd_t215.yaml"
  # archive 全体も元ブロックとバイト一致 (先頭の commands: 行と、cmd_336 で足した completed_at 行を除く)
  diff <(tail -n +2 "$DONE_ROOT/queue/archive/cmds/cmd_t215.yaml" | grep -v '^  completed_at: ') <(block_of cmd_t215 "$BATS_TEST_TMPDIR/body.t215")
}

@test "(g3) cmd: 終端でない status (pending/in_progress/assigned) は従来どおり done になる" {
  for st in pending in_progress assigned; do
    make_body_with_status cmd_t215 "$st"
    run bash "$SCRIPT_PATH" cmd cmd_t215
    [ "$status" -eq 0 ]
    archive="$DONE_ROOT/queue/archive/cmds/cmd_t215.yaml"
    grep -qx '  status: done' "$archive"
    [[ "$output" == *"(本体から除去済み)"* ]]
    [[ "$output" != *"status 保持"* ]]
    rm -f "$archive"
  done
}

@test "(g4) cmd: 本文中の深いインデントの終端風文字列は判定に影響しない (最初の status 行が in_progress なら done)" {
  cat > "$BODY" <<'YAML'
commands:
- id: cmd_t215
  timestamp: '2026-02-01T00:00:00Z'
  status: in_progress
  purpose: |
    本文
    status: done_with_caveat と書いてあっても無関係
      status: cancelled
YAML
  run bash "$SCRIPT_PATH" cmd cmd_t215
  [ "$status" -eq 0 ]
  archive="$DONE_ROOT/queue/archive/cmds/cmd_t215.yaml"
  grep -qx '  status: done' "$archive"
  ! grep -q '^  status: in_progress' "$archive" || false
  # 本文中の文字列は無変更
  grep -qx '    status: done_with_caveat と書いてあっても無関係' "$archive"
  grep -qx '      status: cancelled' "$archive"
}

@test "(g5) cmd: 最初の status 行が終端なら本文中の status: pending に引きずられない" {
  make_body_with_status cmd_t215 cancelled
  run bash "$SCRIPT_PATH" cmd cmd_t215
  [ "$status" -eq 0 ]
  grep -qx '  status: cancelled' "$DONE_ROOT/queue/archive/cmds/cmd_t215.yaml"
}

@test "(h) report (インデント付き): 終端 status は書き換えられない・表示も実際の値" {
  for st in done_with_caveat superseded cancelled failed; do
    report="$DONE_ROOT/queue/reports/r_$st.yaml"
    printf 'report:\n  task_id: subtask_x\n  status: %s\n  summary: "テスト"\n' "$st" > "$report"
    cp "$report" "$BATS_TEST_TMPDIR/r.orig"
    run bash "$SCRIPT_PATH" report "$report"
    [ "$status" -eq 0 ]
    cmp "$report" "$BATS_TEST_TMPDIR/r.orig"
    [[ "$output" == *"(status: $st)"* ]]
    ls "$DONE_ROOT/queue/reports/archive/"r_${st}_*.yaml
  done
}

@test "(h2) report (top-level): 終端 status は書き換えられない・行末コメントもバイト不変" {
  for st in done_with_caveat superseded cancelled failed; do
    report="$DONE_ROOT/queue/reports/t_$st.yaml"
    printf 'status: %s  # 理由あり\nnote: x\n' "$st" > "$report"
    cp "$report" "$BATS_TEST_TMPDIR/t.orig"
    run bash "$SCRIPT_PATH" report "$report"
    [ "$status" -eq 0 ]
    cmp "$report" "$BATS_TEST_TMPDIR/t.orig"
    [[ "$output" == *"(status: $st)"* ]]
  done
}

@test "(h3) report: status: done は冪等 (両形式)・表示は (status: done)" {
  r1="$DONE_ROOT/queue/reports/idem_top.yaml"
  r2="$DONE_ROOT/queue/reports/idem_nested.yaml"
  printf 'status: done\nnote: x\n' > "$r1"
  printf 'report:\n  status: done\n' > "$r2"
  for r in "$r1" "$r2"; do
    cp "$r" "$BATS_TEST_TMPDIR/idem.orig"
    run bash "$SCRIPT_PATH" report "$r"
    [ "$status" -eq 0 ]
    cmp "$r" "$BATS_TEST_TMPDIR/idem.orig"
    [[ "$output" == *"(status: done)"* ]]
  done
}

@test "(h4) report: 終端でない status (blocked) は done へ書き換わる" {
  report="$DONE_ROOT/queue/reports/blk.yaml"
  printf 'report:\n  status: blocked  # x\n  n: 1\n' > "$report"
  run bash "$SCRIPT_PATH" report "$report"
  [ "$status" -eq 0 ]
  grep -qx '  status: done' "$report"
  ! grep -q blocked "$report" || false
  [[ "$output" == *"(status: done)"* ]]
}

@test "(h5) report: 引用符付き終端値も書き換えない" {
  report="$DONE_ROOT/queue/reports/quoted.yaml"
  printf 'status: "done_with_caveat"\n' > "$report"
  cp "$report" "$BATS_TEST_TMPDIR/q.orig"
  run bash "$SCRIPT_PATH" report "$report"
  [ "$status" -eq 0 ]
  cmp "$report" "$BATS_TEST_TMPDIR/q.orig"
}

# ---- cmd_215 追補 (QC F-1): 接頭辞一致の終端 (superseded_by_* 等) も保持する ----

@test "(i) cmd: superseded_by_cmd_075 / superseded_by_fable_q15 は archive 先でも元の値のまま" {
  for st in superseded_by_cmd_075 superseded_by_fable_q15 cancelled_by_lord failed_timeout; do
    make_body_with_status cmd_t215 "$st"
    run bash "$SCRIPT_PATH" cmd cmd_t215
    [ "$status" -eq 0 ]
    archive="$DONE_ROOT/queue/archive/cmds/cmd_t215.yaml"
    grep -qx "  status: $st" "$archive"
    ! grep -qx '  status: done' "$archive" || false
    ! grep -q '^- id: cmd_t215$' "$BODY" || false
    [[ "$output" == *"status 保持: $st"* ]]
    rm -f "$archive"
  done
}

@test "(i2) report (インデント付き/top-level): superseded_by_* は書き換えられない" {
  for st in superseded_by_cmd_075 superseded_by_fable_q15; do
    nested="$DONE_ROOT/queue/reports/pn_$st.yaml"
    flat="$DONE_ROOT/queue/reports/pf_$st.yaml"
    printf 'report:\n  task_id: subtask_x\n  status: %s\n' "$st" > "$nested"
    printf 'status: %s  # 理由あり\nnote: x\n' "$st" > "$flat"
    for r in "$nested" "$flat"; do
      cp "$r" "$BATS_TEST_TMPDIR/pre.orig"
      run bash "$SCRIPT_PATH" report "$r"
      [ "$status" -eq 0 ]
      cmp "$r" "$BATS_TEST_TMPDIR/pre.orig"
      [[ "$output" == *"(status: $st)"* ]]
    done
  done
}

@test "(i3) 非終端 (paused/idle/blocked/blocked_on_lord/waiting/done_x) は cmd・report とも done へ置換される" {
  for st in paused idle blocked blocked_on_lord waiting done_partial; do
    make_body_with_status cmd_t215 "$st"
    run bash "$SCRIPT_PATH" cmd cmd_t215
    [ "$status" -eq 0 ]
    archive="$DONE_ROOT/queue/archive/cmds/cmd_t215.yaml"
    grep -qx '  status: done' "$archive"
    rm -f "$archive"
    report="$DONE_ROOT/queue/reports/nt_$st.yaml"
    printf 'report:\n  status: %s\n' "$st" > "$report"
    run bash "$SCRIPT_PATH" report "$report"
    [ "$status" -eq 0 ]
    grep -qx '  status: done' "$report"
  done
}

@test "(j) cmd: blocked_on_lord / waiting は進行中(非終端)。close_when / blocked_on / waiting_on の欄ごと done 化して archive へ移り、他 cmd は無変更" {
  local st
  for st in blocked_on_lord waiting; do
    cat > "$BODY" <<YAML
commands:
- id: cmd_t403
  timestamp: '2026-12-06T00:00:00Z'
  status: $st   # 手待ち
  blocked_on: 殿の手
  waiting_on: cmd_other
  close_when: 殿が鍵を置けば閉じる
  purpose: |
    本文
    status: pending と書いてあっても無関係
- id: cmd_other
  timestamp: '2026-12-06T00:00:01Z'
  status: waiting
  waiting_on: 別の cmd
YAML
    run bash "$SCRIPT_PATH" cmd cmd_t403
    echo "status=$st output=$output"
    [ "$status" -eq 0 ]
    archive="$DONE_ROOT/queue/archive/cmds/cmd_t403.yaml"
    grep -qx '  status: done' "$archive"
    grep -qx '  close_when: 殿が鍵を置けば閉じる' "$archive"
    grep -qx '  waiting_on: cmd_other' "$archive"
    [[ "$output" == *"(本体から除去済み)"* ]]
    [[ "$output" != *"status 保持"* ]]
    ! grep -q '^- id: cmd_t403$' "$BODY" || false
    grep -q '^- id: cmd_other$' "$BODY"
    grep -qx '  waiting_on: 別の cmd' "$BODY"
    rm -f "$archive"
  done
}

# ---- cmd_550: done.sh が待ちを見て家老へ知らせる ----

# 道具を一時 root へ写し、inbox_write.sh は偽物 (宛て・種類・差出人・本文を sent.log に記す) にする。
wait_setup() {
  mkdir -p "$DONE_ROOT/scripts" "$DONE_ROOT/queue/tasks"
  cp "$BATS_TEST_DIRNAME/../../scripts/wait_check.py" "$BATS_TEST_DIRNAME/../../scripts/task_gc.py" "$DONE_ROOT/scripts/"
  cat > "$DONE_ROOT/scripts/inbox_write.sh" <<'EOS'
#!/bin/bash
root="$(cd "$(dirname "$0")/.." && pwd)"
[ -e "$root/send_fails" ] && exit 1
printf '%s|%s|%s|%s\n' "$1" "$3" "$4" "$2" >> "$root/sent.log"
EOS
  export SENT="$DONE_ROOT/sent.log"
  : > "$SENT"
}

# 台帳を書き直す。引数 = cmd の段
wait_ledger() { { echo "commands:"; printf '%s\n' "$@"; } > "$BODY"; }
wait_task() { # $1=席 $2=task_id
  printf 'task:\n  task_id: %s\n  parent_cmd: cmd_1\n  status: assigned\n' "$2" > "$DONE_ROOT/queue/tasks/$1.yaml"
}
close_task() { # 席の task を 1 つ配って閉じる
  wait_task "${1:-ashigaru1}" "subtask_close"
  run bash "$SCRIPT_PATH" task "${1:-ashigaru1}" subtask_close
}
sent_n() { grep -c . "$SENT" || true; }

W_WAIT='- id: cmd_20
  status: waiting
  waits:
    - {why: result, for: [cmd_21, cmd_22], part: all}'
W_21='- id: cmd_21
  status: in_progress'
W_22='- id: cmd_22
  status: in_progress'

@test "(w1) cmd done: 待っていた cmd を画面に出し、家老へ 1 通 (差出人 wait_check・種類 info)" {
  wait_setup
  wait_ledger '- id: cmd_20
  status: waiting
  waits:
    - {why: result, for: [cmd_21], part: all}' "$W_21"
  run bash "$SCRIPT_PATH" cmd cmd_21
  [ "$status" -eq 0 ]
  [[ "$output" == *"cmd_21 を待っていた所:"* ]]
  [[ "$output" == *"始められる: cmd_20 (result・待つ部分 all) 相手 cmd_21"* ]]
  [ "$(sent_n)" -eq 1 ]
  grep -q '^karo|info|wait_check|待ちの知らせ 1 件.*終わった待ち: cmd_20 .*cmd_21' "$SENT"
}

@test "(w2) 相手の一部だけを閉じた時は、残りを画面に出し、便りにしない" {
  wait_setup
  wait_ledger "$W_WAIT" "$W_21" "$W_22"
  run bash "$SCRIPT_PATH" cmd cmd_21
  [ "$status" -eq 0 ]
  [[ "$output" == *"まだ待ち: cmd_20"*"残り: cmd_22"* ]]
  [ "$(sent_n)" -eq 0 ]
  run bash "$SCRIPT_PATH" cmd cmd_22
  [ "$(sent_n)" -eq 1 ]
}

@test "(w3) task done: 欄の無い待ちを知らせ、同じ物は 2 度出ない。直って消え、また起きたら知らせる" {
  wait_setup
  wait_ledger '- id: cmd_20
  status: waiting'
  close_task
  [ "$status" -eq 0 ]
  [[ "$output" == *"status: assigned → done)"* ]]
  [ "$(sent_n)" -eq 1 ]
  grep -q '欄の直しが要る: cmd_20: status が waiting なのに waits が無い' "$SENT"
  close_task
  close_task ashigaru2
  [ "$(sent_n)" -eq 1 ]
  wait_ledger '- id: cmd_20
  status: in_progress'
  close_task
  [ "$(sent_n)" -eq 1 ]
  [ ! -s "$DONE_ROOT/logs/wait_check/sent.tsv" ]
  wait_ledger '- id: cmd_20
  status: waiting'
  close_task
  [ "$(sent_n)" -eq 2 ]
}

@test "(w4) 正しい待ちは鳴らない。「先とし」とだけ在る cmd も鳴らない" {
  wait_setup
  wait_ledger "$W_WAIT" "$W_21" "$W_22" '- id: cmd_23
  status: pending
  command: cmd_21 を先とし、その後に進めよ'
  close_task
  [ "$status" -eq 0 ]
  [ "$(sent_n)" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
}

@test "(w5) 新しい物が後から増えれば、その分だけを送る" {
  wait_setup
  wait_ledger '- id: cmd_20
  status: waiting'
  close_task
  wait_ledger '- id: cmd_20
  status: waiting' '- id: cmd_24
  status: blocked_on_lord'
  close_task
  [ "$(sent_n)" -eq 2 ]
  tail -n 1 "$SENT" | grep -q '待ちの知らせ 1 件.*cmd_24'
  ! tail -n 1 "$SENT" | grep -q 'cmd_20' || false
}

@test "(w6) 台帳が読めない: 黙らず stderr に 1 行。done.sh は止まらず、控えは残る" {
  wait_setup
  wait_ledger '- id: cmd_20
  status: waiting'
  close_task
  cp "$DONE_ROOT/logs/wait_check/sent.tsv" "$BATS_TEST_TMPDIR/sent.before"
  printf 'commands:\n- id: cmd_20\n  status: [\n' > "$BODY"
  close_task
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '待ちを見られなかった.*shogun_to_karo.yaml が読めない')" -eq 1 ]
  [ "$(sent_n)" -eq 1 ]
  cmp "$DONE_ROOT/logs/wait_check/sent.tsv" "$BATS_TEST_TMPDIR/sent.before"
}

@test "(w7) 道具が落ちる・10 秒で切れる: task も cmd も終了コードと閉じは変わらず、1 行だけ出る" {
  wait_setup
  printf 'raise SystemExit(1)\n' > "$DONE_ROOT/scripts/wait_check.py"
  close_task
  [ "$status" -eq 0 ]
  [[ "$output" == *"道具が落ちた。終了コード 1"* ]]
  grep -q '^  status: done$' "$DONE_ROOT/queue/tasks/ashigaru1.yaml"
  printf 'import time\ntime.sleep(30)\n' > "$DONE_ROOT/scripts/wait_check.py"
  wait_task ashigaru1 subtask_close
  DONE_WAIT_TIMEOUT=1 run bash "$SCRIPT_PATH" task ashigaru1 subtask_close
  [ "$status" -eq 0 ]
  [[ "$output" == *"道具が 1 秒で切れた"* ]]
  DONE_WAIT_TIMEOUT=1 run bash "$SCRIPT_PATH" cmd cmd_002
  [ "$status" -eq 0 ]
  [ -f "$DONE_ROOT/queue/archive/cmds/cmd_002.yaml" ]
  [ "$(printf '%s\n' "$output" | grep -c '待ちを見られなかった')" -eq 1 ]
  [ "$(sent_n)" -eq 0 ]
}

@test "(w8) 送れなかった物は控えず、次の閉じで送る" {
  wait_setup
  wait_ledger '- id: cmd_20
  status: waiting'
  : > "$DONE_ROOT/send_fails"
  close_task
  [ "$status" -eq 0 ]
  [[ "$output" == *"家老へ送れなかった"* ]]
  [ ! -s "$DONE_ROOT/logs/wait_check/sent.tsv" ]
  rm -f "$DONE_ROOT/send_fails"
  close_task
  [ "$(sent_n)" -eq 1 ]
}

@test "(w9) 多い時は 8 件まで載せ、残りは次の便りに回す" {
  wait_setup
  local items=() i
  for i in $(seq 30 39); do items+=("- id: cmd_$i"$'\n'"  status: waiting"); done
  wait_ledger "${items[@]}"
  close_task
  [ "$(sent_n)" -eq 1 ]
  grep -q '待ちの知らせ 10 件.*ほか 2 件' "$SENT"
  [ "$(grep -c . "$DONE_ROOT/logs/wait_check/sent.tsv")" -eq 8 ]
  close_task
  [ "$(sent_n)" -eq 2 ]
  tail -n 1 "$SENT" | grep -q '待ちの知らせ 2 件.*cmd_38.*cmd_39'
}

@test "(w10) 夜の静けさの刻は便りを打たず night_hold に預け、刻の外は打つ" {
  wait_setup
  mkdir -p "$DONE_ROOT/lib" "$DONE_ROOT/config"
  cp "$BATS_TEST_DIRNAME/../../lib/night_quiet.sh" "$BATS_TEST_DIRNAME/../../lib/night_stop.sh" "$DONE_ROOT/lib/"
  cp "$BATS_TEST_DIRNAME/../../scripts/night_hold.sh" "$DONE_ROOT/scripts/"
  printf 'features:\n  night_quiet: on\n' > "$DONE_ROOT/config/settings.yaml"
  export TZ=Asia/Tokyo NS_TOOL="$BATS_TEST_TMPDIR/no-night-tool/compact-wsl.ps1"
  export NIGHT_QUIET_STATE_FILE="$BATS_TEST_TMPDIR/wsl-state.txt" NIGHT_QUIET_ROOT_GB=100
  unset NS_DIR NIGHT_QUIET_HELD_FILE
  local night
  night=$(date -d '2026-12-29 03:00' +%s)
  : > "$NIGHT_QUIET_STATE_FILE"
  touch -d "@$night" "$NIGHT_QUIET_STATE_FILE"
  wait_ledger '- id: cmd_20
  status: waiting'
  wait_task ashigaru1 subtask_close
  DONE_WAIT_NOW=$night run bash "$SCRIPT_PATH" task ashigaru1 subtask_close
  [ "$status" -eq 0 ]
  [ "$(sent_n)" -eq 0 ]
  grep -q '	letter	待ちの知らせ: 欄の直しが要る: cmd_20' "$DONE_ROOT/logs/night_quiet/held.tsv"
  [ "$(grep -c . "$DONE_ROOT/logs/wait_check/sent.tsv")" -eq 1 ]
  wait_ledger '- id: cmd_25
  status: waiting'
  wait_task ashigaru1 subtask_close
  DONE_WAIT_NOW=$(date -d '2026-12-29 12:00' +%s) run bash "$SCRIPT_PATH" task ashigaru1 subtask_close
  [ "$(sent_n)" -eq 1 ]
  [ "$(grep -c . "$DONE_ROOT/logs/night_quiet/held.tsv")" -eq 1 ]
}

@test "(w11) 同時に何人が閉じても、同じ物の便りは 1 通" {
  wait_setup
  wait_ledger '- id: cmd_20
  status: waiting'
  local n
  for n in 1 2 3 4 5; do wait_task "ashigaru$n" "subtask_$n"; done
  for n in 1 2 3 4 5; do
    bash "$SCRIPT_PATH" task "ashigaru$n" "subtask_$n" > "$BATS_TEST_TMPDIR/out.$n" 2>&1 3>&- &
  done
  wait
  [ "$(sent_n)" -eq 1 ]
}

@test "(w12) 自動の閉じが何もしない時 (--if-reported で報告なし) は待ちを見ない" {
  wait_setup
  wait_ledger '- id: cmd_20
  status: waiting'
  wait_task ashigaru1 subtask_close
  run bash "$SCRIPT_PATH" task ashigaru1 --if-reported
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(sent_n)" -eq 0 ]
  [ ! -e "$DONE_ROOT/logs/wait_check" ]
}
