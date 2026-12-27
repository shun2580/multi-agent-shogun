#!/usr/bin/env bats

# Tests for `scripts/done.sh task` and the report_received auto-close in inbox_write.sh (cmd_222)
# 本番queueは触らない: DONE_ROOT / スクラッチ root を BATS_TEST_TMPDIR 配下に差し替える。

setup() {
  export DONE_ROOT="$BATS_TEST_TMPDIR/root"
  mkdir -p "$DONE_ROOT/queue/tasks" "$DONE_ROOT/queue/reports" "$DONE_ROOT/queue/inbox"
  export SCRIPT_PATH="$BATS_TEST_DIRNAME/../../scripts/done.sh"
  export TASK="$DONE_ROOT/queue/tasks/ashigaru1.yaml"

  cat > "$TASK" <<'YAML'
task:
  task_id: subtask_900_A
  parent_cmd: cmd_900
  assigned_to: ashigaru1
  status: assigned
  timestamp: "2026-10-12T00:00:00"
  description: |
    本文に status: blocked や task_id: subtask_999 と書いてあっても無関係
    status: failed
  target_path: "x/"
YAML
}

report_with() {  # $1=status  (ashigaru1 の報告ファイルに subtask_900_A の1件を足す)
  cat >> "$DONE_ROOT/queue/reports/ashigaru1_report.yaml" <<YAML
---
report:
  task_id: subtask_900_A
  status: $1
  summary: "x"
YAML
}

status_of() { awk '/^  status:/ {print $2; exit}' "$1"; }

# ---- done.sh task ----

@test "task: assigned -> done, other lines byte-identical" {
  cp "$TASK" "$BATS_TEST_TMPDIR/before.yaml"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "done" ]
  run diff "$BATS_TEST_TMPDIR/before.yaml" "$TASK"
  [ "$(printf '%s\n' "$output" | grep -c '^<')" -eq 1 ]
  # 変わるのは status 行(<1行) と completed_at 行(>1行の追加)のみ
  [ "$(printf '%s\n' "$output" | grep -c '^>')" -eq 2 ]
  grep -q "status: blocked や task_id: subtask_999" "$TASK"
}

@test "task: task_id omitted still closes the current task" {
  run bash "$SCRIPT_PATH" task ashigaru1
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "done" ]
}

@test "task: in_progress -> done" {
  sed -i 's/^  status: assigned/  status: in_progress/' "$TASK"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "done" ]
}

@test "task: terminal values are kept (done_with_caveat / failed / superseded_x)" {
  for v in done_with_caveat failed superseded_by_cmd_075 cancelled; do
    sed -i "s/^  status: .*/  status: $v/" "$TASK"
    cp "$TASK" "$BATS_TEST_TMPDIR/before.yaml"
    run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A
    [ "$status" -eq 0 ]
    cmp "$BATS_TEST_TMPDIR/before.yaml" "$TASK"
  done
}

@test "task: task_id mismatch is rejected and nothing is written" {
  cp "$TASK" "$BATS_TEST_TMPDIR/before.yaml"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_B
  [ "$status" -ne 0 ]
  [[ "$output" == *"subtask_900_A"* ]]
  cmp "$BATS_TEST_TMPDIR/before.yaml" "$TASK"
}

@test "task: a task_id only in the description body does not match" {
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_999
  [ "$status" -ne 0 ]
  [ "$(status_of "$TASK")" = "assigned" ]
}

@test "task: unknown or invalid agent is rejected" {
  run bash "$SCRIPT_PATH" task ashigaru9 subtask_900_A
  [ "$status" -ne 0 ]
  run bash "$SCRIPT_PATH" task karo subtask_900_A
  [ "$status" -ne 0 ]
  run bash "$SCRIPT_PATH" task "../tasks/ashigaru1" subtask_900_A
  [ "$status" -ne 0 ]
  [ "$(status_of "$TASK")" = "assigned" ]
}

@test "task: valid agent whose task YAML does not exist is rejected" {
  run bash "$SCRIPT_PATH" task ashigaru2 subtask_900_A
  [ "$status" -ne 0 ]
  [ ! -e "$DONE_ROOT/queue/tasks/ashigaru2.yaml" ]
}

@test "task: file without a status line is rejected and left untouched" {
  printf 'task:\n  task_id: subtask_900_A\n' > "$TASK"
  cp "$TASK" "$BATS_TEST_TMPDIR/before.yaml"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A
  [ "$status" -ne 0 ]
  cmp "$BATS_TEST_TMPDIR/before.yaml" "$TASK"
}

@test "task: file mode is preserved" {
  chmod 640 "$TASK"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$TASK")" = "640" ]
}

@test "task: DONE_ROOT is honoured (real queue untouched)" {
  real="$BATS_TEST_DIRNAME/../../queue/tasks/ashigaru1.yaml"
  before=""; [ -f "$real" ] && before=$(cksum < "$real")
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A
  [ "$status" -eq 0 ]
  after=""; [ -f "$real" ] && after=$(cksum < "$real")
  [ "$before" = "$after" ]
}

@test "task: gunshi is accepted" {
  printf 'task:\n  task_id: gq_1\n  status: assigned\n' > "$DONE_ROOT/queue/tasks/gunshi.yaml"
  run bash "$SCRIPT_PATH" task gunshi gq_1
  [ "$status" -eq 0 ]
  [ "$(status_of "$DONE_ROOT/queue/tasks/gunshi.yaml")" = "done" ]
}

# ---- --if-reported / --mentioned-in (inbox_write 自動閉じの部品) ----

@test "task --if-reported: closes only when the report's last record for that task is done" {
  report_with in_progress
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A --if-reported
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "assigned" ]
  report_with done
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A --if-reported
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "done" ]
}

@test "task --if-reported: failed report / no report file leaves the task as is" {
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A --if-reported
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "assigned" ]
  report_with failed
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A --if-reported
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "assigned" ]
}

@test "task --if-reported: blocked task is not turned into done" {
  sed -i 's/^  status: assigned/  status: blocked/' "$TASK"
  report_with done
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A --if-reported
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "blocked" ]
}

@test "task --mentioned-in: closes only when the text names the task's own id" {
  report_with done
  run bash "$SCRIPT_PATH" task ashigaru1 --if-reported --mentioned-in "subtask_123_Z完了"
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "assigned" ]
  run bash "$SCRIPT_PATH" task ashigaru1 --if-reported --mentioned-in "subtask_900_A完了。QCを仰ぎたし。"
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "done" ]
}

# ---- inbox_write.sh: report_received で『報告したのに assigned』を残さない ----

setup_inbox_root() {
  export ROOT2="$BATS_TEST_TMPDIR/iw"
  mkdir -p "$ROOT2/scripts" "$ROOT2/queue/inbox" "$ROOT2/queue/tasks" "$ROOT2/queue/reports"
  sed "s|SCRIPT_DIR=\"\$(cd \"\$(dirname \"\${BASH_SOURCE\[0\]}\")/..*|SCRIPT_DIR=\"$ROOT2\"|" \
    "$BATS_TEST_DIRNAME/../../scripts/inbox_write.sh" > "$ROOT2/scripts/inbox_write.sh"
  cp "$SCRIPT_PATH" "$ROOT2/scripts/done.sh"
  ln -sf "$BATS_TEST_DIRNAME/../../.venv" "$ROOT2/.venv"
  cp "$TASK" "$ROOT2/queue/tasks/ashigaru1.yaml"
  cp "$DONE_ROOT/queue/reports/ashigaru1_report.yaml" "$ROOT2/queue/reports/" 2>/dev/null || true
}

@test "inbox_write: report_received from the owner with done report closes the task" {
  report_with done
  setup_inbox_root
  run bash "$ROOT2/scripts/inbox_write.sh" gunshi "subtask_900_A完了。QCを仰ぎたし。" report_received ashigaru1
  [ "$status" -eq 0 ]
  [ "$(status_of "$ROOT2/queue/tasks/ashigaru1.yaml")" = "done" ]
  grep -q "subtask_900_A完了" "$ROOT2/queue/inbox/gunshi.yaml"
}

@test "inbox_write: other message types / senders / unnamed tasks never close a task" {
  report_with done
  setup_inbox_root
  run bash "$ROOT2/scripts/inbox_write.sh" gunshi "subtask_900_A完了" info ashigaru1
  [ "$status" -eq 0 ]
  run bash "$ROOT2/scripts/inbox_write.sh" ashigaru1 "subtask_900_A完了" report_received karo
  [ "$status" -eq 0 ]
  run bash "$ROOT2/scripts/inbox_write.sh" gunshi "別件の報告" report_received ashigaru1
  [ "$status" -eq 0 ]
  [ "$(status_of "$ROOT2/queue/tasks/ashigaru1.yaml")" = "assigned" ]
}

@test "inbox_write: delivery succeeds even when the auto-close cannot run" {
  report_with done
  setup_inbox_root
  rm "$ROOT2/scripts/done.sh"
  run bash "$ROOT2/scripts/inbox_write.sh" gunshi "subtask_900_A完了" report_received ashigaru1
  [ "$status" -eq 0 ]
  grep -q "subtask_900_A完了" "$ROOT2/queue/inbox/gunshi.yaml"
  [ "$(status_of "$ROOT2/queue/tasks/ashigaru1.yaml")" = "assigned" ]
}

# ---- done.sh task: 写しが多い時の知らせ (cmd_540・旗 features.copy_notice) ----

# 偽の inbox_write (呼びを記す) と、呼ばれたら記して落ちる docker・curl
notice_box() {  # $1=旗の値 (空なら欄を書かぬ)
  mkdir -p "$DONE_ROOT/scripts" "$DONE_ROOT/config" "$DONE_ROOT/.work" "$BATS_TEST_TMPDIR/bin"
  export NOTICES="$BATS_TEST_TMPDIR/notices"
  export CALLS="$BATS_TEST_TMPDIR/calls"
  cat > "$DONE_ROOT/scripts/inbox_write.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$1|$3|$4|$2" >> "$NOTICES"
SH
  for n in docker curl; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$CALLS"\nexit 1\n' "$n" > "$BATS_TEST_TMPDIR/bin/$n"
    chmod +x "$BATS_TEST_TMPDIR/bin/$n"
  done
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  printf 'features:\n  other: on\n' > "$DONE_ROOT/config/settings.yaml"
  if [ -n "$1" ]; then printf '  copy_notice: %s  # x\n' "$1" >> "$DONE_ROOT/config/settings.yaml"; fi
  PLACE="$DONE_ROOT/.work/cmd900_ashigaru1"
}
product_copy() { mkdir -p "$1/scripts/ci" "$1/.git"; echo x > "$1/scripts/ci/scan-code.sh"; }
shogun_worktree() { mkdir -p "$1"; echo x > "$1/shutsujin_departure.sh"; echo "gitdir: elsewhere" > "$1/.git"; }
three_copies() { product_copy "$PLACE/a"; product_copy "$PLACE/sub/b"; shogun_worktree "$PLACE/wt"; }
notices() { if [ -f "$NOTICES" ]; then wc -l < "$NOTICES"; else echo 0; fi; }
close_it() { run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A; [ "$status" -eq 0 ]; [ "$(status_of "$TASK")" = "done" ]; }

@test "notice: flag off, absent or unknown: nothing is sent and the output is as before" {
  for flag in "" off observe "true"; do
    sed -i 's/^  status: .*/  status: assigned/; /^  completed_at:/d' "$TASK"
    notice_box "$flag"
    three_copies
    close_it
    [ "$output" = "done: $TASK (task_id: subtask_900_A, status: assigned → done)" ]
    [ "$(notices)" -eq 0 ]
  done
}

@test "notice: no settings file: nothing is sent" {
  notice_box on
  rm -f -- "$DONE_ROOT/config/settings.yaml"
  three_copies
  close_it
  [ "$(notices)" -eq 0 ]
}

@test "notice: two copies are not over the line" {
  notice_box on
  product_copy "$PLACE/a"
  shogun_worktree "$PLACE/wt"
  close_it
  [ "$(notices)" -eq 0 ]
}

@test "notice: three copies: one line to the karo with the place, the count, the size and the task" {
  notice_box on
  three_copies
  close_it
  [ "$output" = "done: $TASK (task_id: subtask_900_A, status: assigned → done)" ]
  [ "$(notices)" -eq 1 ]
  grep -q '^karo|copy_notice|ashigaru1|' "$NOTICES"
  grep -q 'subtask_900_A を閉じた' "$NOTICES"
  grep -q '置き場 .work/cmd900_ashigaru1 の' "$NOTICES"
  grep -q '写しは 3 個・大きさ 0.00GB' "$NOTICES"
  # nothing is removed
  [ -f "$PLACE/a/scripts/ci/scan-code.sh" ]
  [ -f "$PLACE/sub/b/scripts/ci/scan-code.sh" ]
  [ -f "$PLACE/wt/shutsujin_departure.sh" ]
  [ ! -e "$CALLS" ]
}

@test "notice: a copy inside a copy and a small fixture repository are not counted" {
  notice_box on
  product_copy "$PLACE/a"
  product_copy "$PLACE/a/fixtures/inner"
  product_copy "$PLACE/a/tmp/other"
  mkdir -p "$PLACE/repo1/.git" "$PLACE/repo2/.git" "$PLACE/repo3/.git"
  shogun_worktree "$PLACE/wt"
  close_it
  [ "$(notices)" -eq 0 ]
}

@test "notice: the size line: over it is told, under it is not" {
  notice_box on
  mkdir -p "$PLACE"
  head -c 300000 /dev/urandom > "$PLACE/big"
  DONE_COPY_MAX_BYTES=10000000 close_it
  [ "$(notices)" -eq 0 ]
  sed -i 's/^  status: .*/  status: assigned/; /^  completed_at:/d' "$TASK"
  DONE_COPY_MAX_BYTES=100000 close_it
  [ "$(notices)" -eq 1 ]
  grep -q '写しは 0 個' "$NOTICES"
}

@test "notice: the default size line is 1 GiB of used blocks, not of apparent size" {
  notice_box on
  mkdir -p "$PLACE"
  truncate -s 2G "$PLACE/sparse"
  close_it
  [ "$(notices)" -eq 0 ]
  grep -q '^COPY_NOTICE_MAX_BYTES="${DONE_COPY_MAX_BYTES:-1073741824}"' "$SCRIPT_PATH"
}

@test "notice: a hard linked file is counted once" {
  notice_box on
  mkdir -p "$PLACE"
  head -c 300000 /dev/urandom > "$PLACE/f"
  for i in 1 2 3 4 5; do ln "$PLACE/f" "$PLACE/f$i"; done
  DONE_COPY_MAX_BYTES=600000 close_it
  [ "$(notices)" -eq 0 ]
}

@test "notice: a measure that runs out of time is told as not measured, and the task still closes" {
  notice_box on
  three_copies
  printf '#!/bin/sh\nsleep 30\n' > "$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  local t0=$SECONDS
  DONE_COPY_TIMEOUT=1 close_it
  [ $((SECONDS - t0)) -lt 15 ]
  [ "$(notices)" -eq 1 ]
  grep -q '測れず(上限 1 秒)' "$NOTICES"
}

@test "notice: a time limit above 20 or not a number is 20" {
  notice_box on
  three_copies
  printf '#!/bin/sh\nexit 1\n' > "$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  DONE_COPY_TIMEOUT=999 close_it
  grep -q '測れず(上限 20 秒)' "$NOTICES"
}

@test "notice: a failing inbox_write changes neither the close nor the exit" {
  notice_box on
  three_copies
  printf '#!/usr/bin/env bash\nexit 1\n' > "$DONE_ROOT/scripts/inbox_write.sh"
  close_it
  [ "$output" = "done: $TASK (task_id: subtask_900_A, status: assigned → done)" ]
}

@test "notice: a task that was already closed tells nothing" {
  notice_box on
  three_copies
  sed -i 's/^  status: .*/  status: done/' "$TASK"
  close_it
  [ "$(notices)" -eq 0 ]
}

@test "notice: the gunshi's task is measured the same way" {
  notice_box on
  PLACE="$DONE_ROOT/.work/cmd900_gunshi"
  three_copies
  sed 's/ashigaru1/gunshi/' "$TASK" > "$DONE_ROOT/queue/tasks/gunshi.yaml"
  run bash "$SCRIPT_PATH" task gunshi subtask_900_A
  [ "$status" -eq 0 ]
  grep -q '^karo|copy_notice|gunshi|.*置き場 .work/cmd900_gunshi の' "$NOTICES"
}

@test "notice: without the place of the parent cmd, the seat's own place named in the text is measured" {
  notice_box on
  PLACE="$DONE_ROOT/.work/cmd777_ashigaru1"
  three_copies
  sed -i 's#^    status: failed#    置き場は .work/cmd555_ashigaru2 ではなく .work/cmd777_ashigaru1/wt。#' "$TASK"
  product_copy "$DONE_ROOT/.work/cmd555_ashigaru2/x"
  close_it
  [ "$(notices)" -eq 1 ]
  grep -q '置き場 .work/cmd777_ashigaru1 の' "$NOTICES"
}

@test "notice: another seat's place in the text is not measured" {
  notice_box on
  PLACE="$DONE_ROOT/.work/cmd900_ashigaru2"
  three_copies
  sed -i 's#^    status: failed#    元は .work/cmd900_ashigaru2/a。#' "$TASK"
  close_it
  [ "$(notices)" -eq 0 ]
}

@test "notice: a place that is a symlink is not measured" {
  notice_box on
  PLACE="$BATS_TEST_TMPDIR/away"
  three_copies
  ln -s "$PLACE" "$DONE_ROOT/.work/cmd900_ashigaru1"
  close_it
  [ "$(notices)" -eq 0 ]
}

@test "notice: an unreadable directory is told, not skipped" {
  notice_box on
  product_copy "$PLACE/a"
  product_copy "$PLACE/locked/b"
  product_copy "$PLACE/locked/c"
  chmod 000 "$PLACE/locked"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A
  chmod 700 "$PLACE/locked"   # before the checks, so that the box can be removed when one fails
  [ "$status" -eq 0 ]
  [ "$(status_of "$TASK")" = "done" ]
  [ "$(notices)" -eq 1 ]
  grep -q '写しは 1 個・大きさ 0.00GB・読めない所 1(これより多い事がある)' "$NOTICES"
}

@test "notice: a link inside the place is not followed" {
  notice_box on
  PLACE="$BATS_TEST_TMPDIR/away"
  three_copies
  mkdir -p "$DONE_ROOT/.work/cmd900_ashigaru1"
  ln -s "$PLACE" "$DONE_ROOT/.work/cmd900_ashigaru1/link"
  close_it
  [ "$(notices)" -eq 0 ]
}

@test "notice: the output of inbox_write is not shown" {
  notice_box on
  three_copies
  cat > "$DONE_ROOT/scripts/inbox_write.sh" <<'SH'
#!/usr/bin/env bash
echo "to the standard output"
echo "to the standard error" >&2
printf '%s\n' "$1|$3|$4|$2" >> "$NOTICES"
SH
  close_it
  [ "$(notices)" -eq 1 ]
  [ "$output" = "done: $TASK (task_id: subtask_900_A, status: assigned → done)" ]
}

@test "notice: a directory that can be listed but not entered is counted too" {
  notice_box on
  product_copy "$PLACE/a"
  mkdir -p "$PLACE/locked/x" "$PLACE/locked/y"
  chmod 400 "$PLACE/locked"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_900_A
  chmod 700 "$PLACE/locked"   # before the checks, so that the box can be removed when one fails
  [ "$status" -eq 0 ]
  [ "$(notices)" -eq 1 ]
  grep -q '読めない所 2(これより多い事がある)' "$NOTICES"
}
