#!/usr/bin/env bats

# Tests for done.sh の completed_at 記入 (cmd_336 (b) / subtask_336b)
# 本番queueは触らない: DONE_ROOT を BATS_TEST_TMPDIR 配下に差し替える。
# 刻の形: date '+%Y-%m-%dT%H:%M:%S%:z' (例 2026-12-02T09:20:03+09:00) を引用符付きで書く。

setup() {
  export DONE_ROOT="$BATS_TEST_TMPDIR/root"
  mkdir -p "$DONE_ROOT/queue/tasks" "$DONE_ROOT/queue/reports"
  export SCRIPT_PATH="$BATS_TEST_DIRNAME/../../scripts/done.sh"
  export TS_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\+09:00$'
  export TASK="$DONE_ROOT/queue/tasks/ashigaru1.yaml"
  cat > "$TASK" <<'YAML'
task:
  task_id: subtask_950_A
  parent_cmd: cmd_950
  status: assigned
  timestamp: "2026-12-01T00:00:00"
  target_path: "x/"
YAML
}

completed_line() { awk '/^  completed_at:/ {print; exit}' "$1"; }
completed_value() { completed_line "$1" | sed -E "s/^  completed_at: '?([^']*)'?$/\1/"; }

@test "task: assigned -> done adds completed_at right after status, in date format" {
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_950_A
  [ "$status" -eq 0 ]
  sed -n '/^  status:/{n;p;}' "$TASK" | grep -q '^  completed_at: '
  val=$(completed_value "$TASK")
  [[ "$val" =~ $TS_RE ]]
  # 刻は date の実の値 (同じ分内)
  now=$(date '+%Y-%m-%dT%H:%M' )
  [[ "${val:0:16}" == "$now" ]]
}

@test "task: existing completed_at is kept (not overwritten)" {
  sed -i "s/^  status: assigned/  status: in_progress\n  completed_at: '2026-01-01T00:00:00+09:00'/" "$TASK"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_950_A
  [ "$status" -eq 0 ]
  [ "$(completed_value "$TASK")" = "2026-01-01T00:00:00+09:00" ]
  [ "$(grep -c '^  completed_at:' "$TASK")" -eq 1 ]
}

@test "task: terminal status is left byte-identical (no completed_at added)" {
  sed -i 's/^  status: assigned/  status: failed/' "$TASK"
  cp "$TASK" "$BATS_TEST_TMPDIR/before.yaml"
  run bash "$SCRIPT_PATH" task ashigaru1 subtask_950_A
  [ "$status" -eq 0 ]
  cmp "$BATS_TEST_TMPDIR/before.yaml" "$TASK"
}

@test "report (nested): completed_at follows status line" {
  report="$DONE_ROOT/queue/reports/ashigaru2_report.yaml"
  cat > "$report" <<'EOF'
report:
  task_id: subtask_950_B
  status: in_progress
  summary: "x"
EOF
  run bash "$SCRIPT_PATH" report "$report"
  [ "$status" -eq 0 ]
  awk '/^  status: done$/ {getline n; exit (n ~ /^  completed_at: /) ? 0 : 1}' "$report"
  val=$(completed_value "$report")
  [[ "$val" =~ $TS_RE ]]
  # 冪等: 2回目で completed_at は増えず・書換えられない
  cp "$report" "$BATS_TEST_TMPDIR/report.after1"
  run bash "$SCRIPT_PATH" report "$report"
  [ "$status" -eq 0 ]
  cmp "$report" "$BATS_TEST_TMPDIR/report.after1"
}

@test "report (top-level): completed_at at column 0 after status" {
  report="$DONE_ROOT/queue/reports/ashigaru3_report.yaml"
  cat > "$report" <<'EOF'
status: blocked
task_id: subtask_950_C
EOF
  run bash "$SCRIPT_PATH" report "$report"
  [ "$status" -eq 0 ]
  awk '/^status: done$/ {getline n; exit (n ~ /^completed_at: /) ? 0 : 1}' "$report"
  [ "$(grep -c '^completed_at:' "$report")" -eq 1 ]
}

@test "cmd: archived block carries completed_at after status" {
  body="$DONE_ROOT/queue/shogun_to_karo.yaml"
  cat > "$body" <<'EOF'
commands:
- id: cmd_950
  timestamp: '2026-12-01T00:00:00Z'
  status: in_progress
  purpose: テスト
- id: cmd_951
  timestamp: '2026-12-01T00:00:00Z'
  status: pending
  purpose: 他のcmd
EOF
  run bash "$SCRIPT_PATH" cmd cmd_950
  [ "$status" -eq 0 ]
  archived="$DONE_ROOT/queue/archive/cmds/cmd_950.yaml"
  [ -f "$archived" ]
  grep -q '^  status: done$' "$archived"
  awk '/^  status: done$/ {getline n; exit (n ~ /^  completed_at: /) ? 0 : 1}' "$archived"
  val=$(completed_value "$archived")
  [[ "$val" =~ $TS_RE ]]
  # 本体には残らず、他のブロックは無変更
  ! grep -q 'cmd_950' "$body" || false
  grep -q '^- id: cmd_951$' "$body"
}
