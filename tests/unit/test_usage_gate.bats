#!/usr/bin/env bats

# Tests for scripts/usage_gate.sh and the places that call it (cmd_448):
#   the 95% notice, the gate before work is handed out, the usage records, and the wiring in
#   dispatch.sh / inbox_write.sh / done.sh / usage_capture.sh.
# Everything runs in a temp root. The real ntfy and the real lord_reports ledger are never reached:
# USAGE_GATE_NTFY and USAGE_GATE_LORD_REPORTS point at fakes that only write a log.

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  GATE_SRC="$REPO/scripts/usage_gate.sh"
  R="$BATS_TEST_TMPDIR/root"
  mkdir -p "$R/scripts" "$R/config" "$R/logs/usage" "$R/queue/tasks" "$R/queue/inbox" "$R/queue/reports"
  cp "$GATE_SRC" "$R/scripts/usage_gate.sh"
  GATE="$R/scripts/usage_gate.sh"
  export USAGE_GATE_ROOT="$R"
  printf 'features:\n  usage_gate: on  # test\n  other: 1\n' > "$R/config/settings.yaml"

  NTFY_LOG="$BATS_TEST_TMPDIR/ntfy.log"; LR_LOG="$BATS_TEST_TMPDIR/lr.log"
  : > "$NTFY_LOG"; : > "$LR_LOG"
  cat > "$R/fake_ntfy.sh" <<'EOF'
#!/usr/bin/env bash
printf 'NTFY:%s\n' "$1" >> "$NTFY_LOG"
EOF
  cat > "$R/fake_lr.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'LR-ARGS:%s\n' "$*"; sed 's/^/LR-BODY:/'; } >> "$LR_LOG"
EOF
  export NTFY_LOG LR_LOG
  export USAGE_GATE_NTFY="$R/fake_ntfy.sh" USAGE_GATE_LORD_REPORTS="$R/fake_lr.sh"
  RESETS=1797202800   # 2026-12-14 08:00 JST
}

# rate <used_percentage> [resets_at] [minutes_ago]  -> writes logs/usage/rate_limits.json
rate() {
  python3 - "$R/logs/usage/rate_limits.json" "$1" "${2:-$RESETS}" "${3:-0}" <<'EOF'
import datetime, json, sys
path, used, resets, ago = sys.argv[1], float(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
cap = datetime.datetime.now().astimezone() - datetime.timedelta(minutes=ago)
json.dump({"captured_at": cap.isoformat(timespec="seconds"), "model_id": "m", "session_id": "s",
           "rate_limits": {"five_hour": {"used_percentage": 1, "resets_at": 1},
                           "seven_day": {"used_percentage": used, "resets_at": resets}}}, open(path, "w"))
EOF
}

# ---------- (A) 95% notice ----------

@test "notice: 94% tells nobody" {
  rate 94
  run bash "$GATE" notify95
  [ "$status" -eq 0 ]
  [ ! -s "$NTFY_LOG" ]
  [ ! -s "$LR_LOG" ]
  [ ! -e "$R/logs/usage/notice95.mark" ]
}

@test "notice: 95% tells once on both channels and writes the mark" {
  rate 95
  run bash "$GATE" notify95
  [ "$status" -eq 0 ]
  [ "$(grep -c '^NTFY:' "$NTFY_LOG")" -eq 1 ]
  [ "$(grep -c '^LR-ARGS:' "$LR_LOG")" -eq 1 ]
  grep -q -- '--kind=result' "$LR_LOG"
  [ "$(cat "$R/logs/usage/notice95.mark")" = "$RESETS" ]
  # the return time is in plain JST form, and the body keeps to three lines
  grep -q '12 月 14 日 8:00' "$NTFY_LOG"
  # the short text says "reached" (95% exactly is not "over"), the same sense as the ledger body
  grep -q '95% に達しました' "$NTFY_LOG"
  ! grep -q '超えました' "$NTFY_LOG" || false
  grep -q 'LR-BODY:急ぎ: .*12 月 14 日 8:00' "$LR_LOG"
  [ "$(grep -c '^LR-BODY:' "$LR_LOG")" -eq 3 ]
}

@test "notice: a second call in the same week tells nobody again" {
  rate 95
  bash "$GATE" notify95
  rate 97
  run bash "$GATE" notify95
  [ "$status" -eq 0 ]
  [ "$(grep -c '^NTFY:' "$NTFY_LOG")" -eq 1 ]
  [ "$(grep -c '^LR-ARGS:' "$LR_LOG")" -eq 1 ]
}

@test "notice: a new resets_at (the week turned over) tells again" {
  rate 96
  bash "$GATE" notify95
  rate 96 $((RESETS + 604800))
  bash "$GATE" notify95
  [ "$(grep -c '^NTFY:' "$NTFY_LOG")" -eq 2 ]
  [ "$(grep -c '^LR-ARGS:' "$LR_LOG")" -eq 2 ]
  [ "$(cat "$R/logs/usage/notice95.mark")" = "$((RESETS + 604800))" ]
}

@test "notice: works whatever the flag says (flag off)" {
  printf 'features:\n  usage_gate: off\n' > "$R/config/settings.yaml"
  rate 96
  bash "$GATE" notify95
  [ "$(grep -c '^NTFY:' "$NTFY_LOG")" -eq 1 ]
}

@test "notice: two seats at the same time tell once (flock)" {
  rate 96
  for i in 1 2 3 4 5 6; do bash "$GATE" notify95 & done
  wait
  [ "$(grep -c '^NTFY:' "$NTFY_LOG")" -eq 1 ]
  [ "$(grep -c '^LR-ARGS:' "$LR_LOG")" -eq 1 ]
}

@test "notice: when both channels fail the mark is not written and a retry is held back" {
  printf '#!/usr/bin/env bash\nexit 1\n' > "$R/fail.sh"
  rate 96
  USAGE_GATE_NTFY="$R/fail.sh" USAGE_GATE_LORD_REPORTS="$R/fail.sh" run bash "$GATE" notify95
  [ "$status" -eq 0 ]
  [ ! -e "$R/logs/usage/notice95.mark" ]
  [ -e "$R/logs/usage/notice95.fail" ]
  run bash "$GATE" notify95   # within 10 minutes of the failure: no new try
  [ ! -s "$NTFY_LOG" ]
}

@test "notice: the body passes the real lord_reports format check" {
  rate 96
  LEDGER="$BATS_TEST_TMPDIR/ledger.yaml"
  LORD_REPORTS_FILE="$LEDGER" USAGE_GATE_LORD_REPORTS="$REPO/scripts/lord_reports.sh" run bash "$GATE" notify95
  [ "$status" -eq 0 ]
  [ "$(cat "$R/logs/usage/notice95.mark")" = "$RESETS" ]   # the mark is written only if a channel succeeded
  grep -q 'kind: result' "$LEDGER"
  grep -q '12 月 14 日 8:00' "$LEDGER"
}

@test "notice: an unreadable file tells nobody and exits 0" {
  run bash "$GATE" notify95
  [ "$status" -eq 0 ]
  [ ! -s "$NTFY_LOG" ]
}

# ---------- (B) gate ----------

@test "gate: 82% + 5 passes" {
  rate 82
  run bash "$GATE" check --kind=L4 --id=subtask_1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "gate: 96% + 5 holds with one HOLD line (used, estimate, kind, resets_at in JST)" {
  rate 96
  run bash "$GATE" check --kind=L4 --id=subtask_1
  [ "$status" -eq 1 ]
  [ "$output" = "HOLD: used=96 estimate=5 kind=L4 resets_at=2026-12-14T08:00+09:00" ]
}

@test "gate: exactly 100 is not over (95 + 5 passes, 96 + 5 holds)" {
  rate 95
  run bash "$GATE" check --kind=L5
  [ "$status" -eq 0 ]
  rate 95.5
  run bash "$GATE" check --kind=L5
  [ "$status" -eq 1 ]
}

@test "gate: the kind cmd uses its own default (10)" {
  rate 91
  run bash "$GATE" check --kind=cmd
  [ "$status" -eq 1 ]
  rate 90
  run bash "$GATE" check --kind=cmd
  [ "$status" -eq 0 ]
}

@test "gate: --kind is required (exit 2)" {
  rate 10
  run bash "$GATE" check
  [ "$status" -eq 2 ]
}

@test "gate unreadable: no file holds" {
  run bash "$GATE" check --kind=L1
  [ "$status" -eq 1 ]
  [[ "$output" == "HOLD: unreadable (no file)"* ]]
}

@test "gate unreadable: broken JSON holds" {
  printf '{ not json' > "$R/logs/usage/rate_limits.json"
  run bash "$GATE" check --kind=L1
  [ "$status" -eq 1 ]
  [[ "$output" == "HOLD: unreadable (broken JSON)"* ]]
}

@test "gate unreadable: a missing seven_day field holds" {
  printf '{"captured_at":"%s","rate_limits":{"five_hour":{"used_percentage":3,"resets_at":1}}}' "$(date -Iseconds)" > "$R/logs/usage/rate_limits.json"
  run bash "$GATE" check --kind=L1
  [ "$status" -eq 1 ]
  [[ "$output" == "HOLD: unreadable (no seven_day field)"* ]]
}

@test "gate unreadable: a captured_at older than 60 minutes holds, 59 minutes passes" {
  rate 10 "$RESETS" 61
  run bash "$GATE" check --kind=L1
  [ "$status" -eq 1 ]
  [[ "$output" == "HOLD: unreadable (captured_at older than 60 minutes)"* ]]
  rate 10 "$RESETS" 59
  run bash "$GATE" check --kind=L1
  [ "$status" -eq 0 ]
}

@test "gate unreadable: a missing captured_at holds" {
  printf '{"rate_limits":{"seven_day":{"used_percentage":3,"resets_at":1797202800}}}' > "$R/logs/usage/rate_limits.json"
  run bash "$GATE" check --kind=L1
  [ "$status" -eq 1 ]
  [[ "$output" == "HOLD: unreadable (no captured_at)"* ]]
}

@test "flag off: the gate passes and records nothing, even at 99% or unreadable" {
  printf 'features:\n  usage_gate: off\n' > "$R/config/settings.yaml"
  rate 99
  run bash "$GATE" check --kind=cmd
  [ "$status" -eq 0 ]
  bash "$GATE" record-open --id=subtask_1 --kind=L4
  bash "$GATE" record-close --id=subtask_1
  [ ! -e "$R/logs/usage/task_usage.tsv" ]
  rm -f "$R/logs/usage/rate_limits.json"
  run bash "$GATE" check --kind=cmd
  [ "$status" -eq 0 ]
}

@test "flag missing: the gate passes (default off), whether the key or the whole file is missing" {
  printf 'features:\n  other: 1\n' > "$R/config/settings.yaml"
  rate 99
  run bash "$GATE" check --kind=cmd
  [ "$status" -eq 0 ]
  rm -f "$R/config/settings.yaml"
  run bash "$GATE" check --kind=cmd
  [ "$status" -eq 0 ]
}

# ---------- estimate and records ----------

@test "records: the estimate takes the largest real difference of the kind" {
  rate 20; bash "$GATE" record-open --id=subtask_a --kind=L4
  rate 23; bash "$GATE" record-close --id=subtask_a
  rate 30; bash "$GATE" record-open --id=subtask_b --kind=L4
  rate 38; bash "$GATE" record-close --id=subtask_b
  rate 40; bash "$GATE" record-open --id=subtask_c --kind=L4
  rate 41; bash "$GATE" record-close --id=subtask_c
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "8" ]
  run bash "$GATE" estimate --kind=L5   # no real difference for L5: the default
  [ "$output" = "5" ]
  [ "$(wc -l < "$R/logs/usage/task_usage.tsv")" -eq 6 ]
}

@test "records: the estimate feeds the gate (95 + 8 holds, where the default 5 would pass)" {
  rate 20; bash "$GATE" record-open --id=subtask_b --kind=L4
  rate 28; bash "$GATE" record-close --id=subtask_b
  rate 95
  run bash "$GATE" check --kind=L4
  [ "$status" -eq 1 ]
  [[ "$output" == "HOLD: used=95 estimate=8 kind=L4 "* ]]
}

@test "records: a difference across a week turnover (new resets_at, % went down) is dropped" {
  rate 90; bash "$GATE" record-open --id=subtask_x --kind=L2
  rate 4 $((RESETS + 604800)); bash "$GATE" record-close --id=subtask_x
  run bash "$GATE" estimate --kind=L2
  [ "$output" = "3" ]   # the default; -86 and the changed week are not used
  # even a rise across two different weeks is dropped
  rate 2 $((RESETS + 604800)); bash "$GATE" record-open --id=subtask_y --kind=L2
  rate 50 $((RESETS + 2 * 604800)); bash "$GATE" record-close --id=subtask_y
  run bash "$GATE" estimate --kind=L2
  [ "$output" = "3" ]
}

@test "records: a big difference of the previous week is not used (W1 a)" {
  PREV=$((RESETS - 604800))
  rate 10 $PREV; bash "$GATE" record-open --id=subtask_old --kind=L4
  rate 14 $PREV; bash "$GATE" record-close --id=subtask_old
  rate 20; bash "$GATE" record-open --id=subtask_new --kind=L4
  rate 21; bash "$GATE" record-close --id=subtask_new
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "5" ]   # this week's difference is 1 (below the default); last week's 4 is not used
  rate 80 $PREV; bash "$GATE" record-open --id=subtask_old2 --kind=L5
  rate 90 $PREV; bash "$GATE" record-close --id=subtask_old2
  rate 5   # the week now is RESETS: last week's 10 for L5 is dropped
  run bash "$GATE" estimate --kind=L5
  [ "$output" = "5" ]
}

@test "records: a row without resets_at (an old row) is dropped" {
  rate 30
  printf 'open\tsubtask_o\tL4\t10\t\t1\nclose\tsubtask_o\t-\t18\t\t2\nopen\tsubtask_p\tL4\t10\t%s\t1\nclose\tsubtask_p\t-\t18\t\t2\n' "$RESETS" > "$R/logs/usage/task_usage.tsv"
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "5" ]
  printf 'open\tsubtask_q\tL4\t10\t%s\t1\nclose\tsubtask_q\t-\t18\t%s\t2\n' "$RESETS" "$RESETS" >> "$R/logs/usage/task_usage.tsv"
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "8" ]   # a row pair of this week still counts
}

@test "records: the estimate is capped at twice the default (W1 b)" {
  rate 10; bash "$GATE" record-open --id=subtask_big --kind=L4
  rate 40; bash "$GATE" record-close --id=subtask_big
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "10" ]   # real 30, default 5, cap 5 x 2
  rate 10; bash "$GATE" record-open --id=cmd_big --kind=cmd
  rate 60; bash "$GATE" record-close --id=cmd_big
  run bash "$GATE" estimate --kind=cmd
  [ "$output" = "20" ]   # real 50, default 10, cap 10 x 2
  rate 85
  run bash "$GATE" check --kind=cmd   # 85 + 20 > 100 holds; with the uncapped 50 it would hold at 51
  [ "$status" -eq 1 ]
  [[ "$output" == "HOLD: used=85 estimate=20 kind=cmd "* ]]
  rate 80
  run bash "$GATE" check --kind=cmd
  [ "$status" -eq 0 ]
}

@test "records: the estimate is never below the default" {
  rate 10; bash "$GATE" record-open --id=subtask_s --kind=L2
  rate 11; bash "$GATE" record-close --id=subtask_s
  run bash "$GATE" estimate --kind=L2
  [ "$output" = "3" ]   # real 1 < default 3
  rate 10; bash "$GATE" record-open --id=subtask_z --kind=L2
  rate 10; bash "$GATE" record-close --id=subtask_z
  run bash "$GATE" estimate --kind=L2
  [ "$output" = "3" ]
}

@test "records: the multiplier is read from the cap row of the design doc table (and defaults to 2)" {
  mkdir -p "$R/docs"
  printf '<!-- usage-gate-defaults:begin -->\n| 種類 | x |\n|---|---|\n| L4 | 5 |\n| cap | 3 |\n<!-- usage-gate-defaults:end -->\n' > "$R/docs/factory-design.md"
  rate 10; bash "$GATE" record-open --id=subtask_c1 --kind=L4
  rate 40; bash "$GATE" record-close --id=subtask_c1
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "15" ]   # 5 x 3
  printf '<!-- usage-gate-defaults:begin -->\n| L4 | 5 |\n<!-- usage-gate-defaults:end -->\n' > "$R/docs/factory-design.md"
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "10" ]   # no cap row: 2
}

@test "records: the real design doc has a cap row of 2" {
  rm -rf "$R/docs"; mkdir -p "$R/docs"
  cp "$REPO/docs/factory-design.md" "$R/docs/factory-design.md"
  rate 10; bash "$GATE" record-open --id=subtask_r1 --kind=L1
  rate 40; bash "$GATE" record-close --id=subtask_r1
  run bash "$GATE" estimate --kind=L1
  [ "$output" = "6" ]   # 3 x 2
}

@test "records: a row is not written when the usage file is unreadable (best effort, exit 0)" {
  run bash "$GATE" record-open --id=subtask_q --kind=L1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$R/logs/usage/task_usage.tsv" ]
}

@test "records: the defaults are read from the table in the design doc" {
  mkdir -p "$R/docs"
  printf '<!-- usage-gate-defaults:begin -->\n| 種類 | x |\n|---|---|\n| L4 | 40 |\n| cmd | 2 |\n<!-- usage-gate-defaults:end -->\n' > "$R/docs/factory-design.md"
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "40" ]
  run bash "$GATE" estimate --kind=cmd
  [ "$output" = "2" ]
  run bash "$GATE" estimate --kind=L1   # not in this table: the built-in fallback
  [ "$output" = "3" ]
}

@test "records: the real design doc table gives L1-L3=3, L4-L6=5, cmd=10" {
  rm -rf "$R/docs"; mkdir -p "$R/docs"
  cp "$REPO/docs/factory-design.md" "$R/docs/factory-design.md"
  for k in L1 L2 L3; do run bash "$GATE" estimate --kind=$k; [ "$output" = "3" ]; done
  for k in L4 L5 L6; do run bash "$GATE" estimate --kind=$k; [ "$output" = "5" ]; done
  run bash "$GATE" estimate --kind=cmd
  [ "$output" = "10" ]
}

# ---------- wiring: dispatch.sh ----------

dispatch_setup() {
  mkdir -p "$R/scripts"
  cp "$REPO/scripts/dispatch.sh" "$R/scripts/dispatch.sh"
  cat > "$R/scripts/inbox_write.sh" <<'EOF'
#!/usr/bin/env bash
printf 'CALL:%s\n' "$*" >> "$CALL_LOG"
EOF
  export CALL_LOG="$BATS_TEST_TMPDIR/calls.log"; : > "$CALL_LOG"
  export DISPATCH_ROOT="$R"
}


@test "dispatch: a hold writes no task YAML, sends no inbox, exits 3 with the HOLD line" {
  dispatch_setup
  rate 97
  run bash -c "task() { printf 'task:\n  task_id: subtask_900_A\n  parent_cmd: cmd_900\n  bloom_level: L4\n  status: assigned\n'; }; task | bash '$R/scripts/dispatch.sh' ashigaru1 2>&1"
  [ "$status" -eq 3 ]
  [[ "$output" == *"HOLD: used=97 estimate=5 kind=L4 resets_at=2026-12-14T08:00+09:00"* ]]
  [ ! -e "$R/queue/tasks/ashigaru1.yaml" ]
  [ ! -s "$CALL_LOG" ]
  [ ! -e "$R/logs/usage/task_usage.tsv" ]
}

@test "dispatch: a pass writes the task, notifies, and records the hand-out" {
  dispatch_setup
  rate 82
  run bash -c "printf 'task:\n  task_id: subtask_900_A\n  parent_cmd: cmd_900\n  bloom_level: L4\n  status: assigned\n' | bash '$R/scripts/dispatch.sh' ashigaru1"
  [ "$status" -eq 0 ]
  grep -q 'task_id: subtask_900_A' "$R/queue/tasks/ashigaru1.yaml"
  grep -q '^CALL:ashigaru1 ' "$CALL_LOG"
  grep -q $'^open\tsubtask_900_A\tL4\t82\t' "$R/logs/usage/task_usage.tsv"
}

@test "dispatch: the kind is the task's bloom_level (L1 at 96% passes, L4 at 96% holds)" {
  dispatch_setup
  rate 96
  run bash -c "printf 'task:\n  task_id: subtask_900_B\n  parent_cmd: cmd_900\n  bloom_level: L1\n  status: assigned\n' | bash '$R/scripts/dispatch.sh' ashigaru2"
  [ "$status" -eq 0 ]
  run bash -c "printf 'task:\n  task_id: subtask_900_C\n  parent_cmd: cmd_900\n  bloom_level: L4\n  status: assigned\n' | bash '$R/scripts/dispatch.sh' ashigaru3 2>&1"
  [ "$status" -eq 3 ]
}

@test "dispatch: an unreadable usage file holds, and a task without bloom_level uses the largest default" {
  dispatch_setup
  run bash -c "printf 'task:\n  task_id: subtask_900_D\n  parent_cmd: cmd_900\n  status: assigned\n' | bash '$R/scripts/dispatch.sh' ashigaru1 2>&1"
  [ "$status" -eq 3 ]
  [[ "$output" == *"HOLD: unreadable"* ]]
  rate 91
  run bash -c "printf 'task:\n  task_id: subtask_900_D\n  parent_cmd: cmd_900\n  status: assigned\n' | bash '$R/scripts/dispatch.sh' ashigaru1 2>&1"
  [ "$status" -eq 3 ]
  [[ "$output" == *"kind=unknown"* ]]
}

@test "dispatch: flag off writes and records as before, even at 99%" {
  dispatch_setup
  printf 'features:\n  usage_gate: off\n' > "$R/config/settings.yaml"
  rate 99
  run bash -c "printf 'task:\n  task_id: subtask_900_A\n  parent_cmd: cmd_900\n  bloom_level: L6\n  status: assigned\n' | bash '$R/scripts/dispatch.sh' ashigaru1"
  [ "$status" -eq 0 ]
  [ -f "$R/queue/tasks/ashigaru1.yaml" ]
  [ ! -e "$R/logs/usage/task_usage.tsv" ]
}

@test "dispatch: with no usage_gate.sh beside it, dispatch is unchanged" {
  dispatch_setup
  rm -f "$R/scripts/usage_gate.sh"
  run bash -c "printf 'task:\n  task_id: subtask_900_A\n  parent_cmd: cmd_900\n  bloom_level: L4\n  status: assigned\n' | bash '$R/scripts/dispatch.sh' ashigaru1"
  [ "$status" -eq 0 ]
}

# ---------- wiring: inbox_write.sh ----------

iw_setup() {
  IW="$BATS_TEST_TMPDIR/iw"
  mkdir -p "$IW/scripts" "$IW/queue/inbox" "$IW/queue/tasks" "$IW/queue/reports" "$IW/config" "$IW/logs/usage"
  sed "s|SCRIPT_DIR=\"\$(cd \"\$(dirname \"\${BASH_SOURCE\[0\]}\")/..*|SCRIPT_DIR=\"$IW\"|" \
    "$REPO/scripts/inbox_write.sh" > "$IW/scripts/inbox_write.sh"
  cp "$GATE_SRC" "$IW/scripts/usage_gate.sh"
  cp "$R/config/settings.yaml" "$IW/config/settings.yaml"
  ln -sf "$REPO/.venv" "$IW/.venv"
  export USAGE_GATE_ROOT="$IW"
  R="$IW"
}

@test "inbox_write: a cmd_new from shogun to karo is held at 99% (nothing written, exit 3)" {
  iw_setup
  rate 99
  run bash "$IW/scripts/inbox_write.sh" karo "cmd_901を書いた。実行せよ。" cmd_new shogun
  [ "$status" -eq 3 ]
  [[ "$output" == *"HOLD: used=99 estimate=10 kind=cmd "* ]]
  [ ! -e "$IW/queue/inbox/karo.yaml" ] || ! grep -q 'cmd_901' "$IW/queue/inbox/karo.yaml"
}

@test "inbox_write: a cmd_new passes at 82% and records the hand-out of the cmd" {
  iw_setup
  rate 82
  run bash "$IW/scripts/inbox_write.sh" karo "cmd_901を書いた。実行せよ。" cmd_new shogun
  [ "$status" -eq 0 ]
  grep -q 'cmd_901' "$IW/queue/inbox/karo.yaml"
  grep -q $'^open\tcmd_901\tcmd\t82\t' "$IW/logs/usage/task_usage.tsv"
}

@test "inbox_write: other targets, other types and other senders pass untouched at 99%" {
  iw_setup
  rate 99
  run bash "$IW/scripts/inbox_write.sh" karo "別の知らせ" info shogun
  [ "$status" -eq 0 ]
  run bash "$IW/scripts/inbox_write.sh" ashigaru1 "cmd_901 の件" cmd_new shogun
  [ "$status" -eq 0 ]
  run bash "$IW/scripts/inbox_write.sh" karo "cmd_901 の件" cmd_new gunshi
  [ "$status" -eq 0 ]
  run bash "$IW/scripts/inbox_write.sh" karo "足軽3号、完了" report_received ashigaru3
  [ "$status" -eq 0 ]
  [ ! -e "$IW/logs/usage/task_usage.tsv" ]
}

@test "inbox_write: flag off passes a cmd_new at 99%" {
  iw_setup
  printf 'features:\n  usage_gate: off\n' > "$IW/config/settings.yaml"
  rate 99
  run bash "$IW/scripts/inbox_write.sh" karo "cmd_901を書いた。実行せよ。" cmd_new shogun
  [ "$status" -eq 0 ]
}

# ---------- wiring: done.sh ----------

done_setup() {
  D="$BATS_TEST_TMPDIR/dn"
  mkdir -p "$D/scripts" "$D/queue/tasks" "$D/queue/reports" "$D/config" "$D/logs/usage"
  cp "$REPO/scripts/done.sh" "$D/scripts/done.sh"
  cp "$GATE_SRC" "$D/scripts/usage_gate.sh"
  cp "$R/config/settings.yaml" "$D/config/settings.yaml"
  export DONE_ROOT="$D" USAGE_GATE_ROOT="$D"
  printf 'task:\n  task_id: subtask_910_A\n  parent_cmd: cmd_910\n  status: assigned\n' > "$D/queue/tasks/ashigaru1.yaml"
  R="$D"
}

@test "done.sh task: closing a task adds a close row; closing it again adds nothing" {
  done_setup
  rate 30
  run bash "$D/scripts/done.sh" task ashigaru1 subtask_910_A
  [ "$status" -eq 0 ]
  grep -q $'^close\tsubtask_910_A\t-\t30\t' "$D/logs/usage/task_usage.tsv"
  run bash "$D/scripts/done.sh" task ashigaru1 subtask_910_A
  [ "$(grep -c '^close' "$D/logs/usage/task_usage.tsv")" -eq 1 ]
}

@test "done.sh task: a failing record never stops closing (unreadable usage file)" {
  done_setup
  run bash "$D/scripts/done.sh" task ashigaru1 subtask_910_A
  [ "$status" -eq 0 ]
  grep -q '^  status: done' "$D/queue/tasks/ashigaru1.yaml"
  [ ! -e "$D/logs/usage/task_usage.tsv" ]
}

@test "done.sh task: flag off closes and records nothing" {
  done_setup
  printf 'features:\n  usage_gate: off\n' > "$D/config/settings.yaml"
  rate 30
  run bash "$D/scripts/done.sh" task ashigaru1 subtask_910_A
  [ "$status" -eq 0 ]
  [ ! -e "$D/logs/usage/task_usage.tsv" ]
}

@test "done.sh: hand-out then close gives the real difference (dispatch row 20, close row 27 -> 7)" {
  done_setup
  rate 20; bash "$GATE" record-open --id=subtask_910_A --kind=L4
  rate 27
  run bash "$D/scripts/done.sh" task ashigaru1 subtask_910_A
  [ "$status" -eq 0 ]
  run bash "$GATE" estimate --kind=L4
  [ "$output" = "7" ]
}

@test "done.sh cmd: closing a cmd adds a close row for the cmd id" {
  done_setup
  printf 'commands:\n- id: cmd_910\n  status: in_progress\n  purpose: x\n' > "$D/queue/shogun_to_karo.yaml"
  rate 41
  run bash "$D/scripts/done.sh" cmd cmd_910
  [ "$status" -eq 0 ]
  grep -q $'^close\tcmd_910\t-\t41\t' "$D/logs/usage/task_usage.tsv"
}

# ---------- wiring: usage_capture.sh ----------

capture_input() {
  printf '{"session_id":"s","model":{"id":"m"},"rate_limits":{"five_hour":{"used_percentage":5,"resets_at":1797000000},"seven_day":{"used_percentage":%s,"resets_at":%s}}}' "$1" "$RESETS"
}

wait_for_log() {
  local i
  for i in $(seq 1 60); do
    [ -s "$1" ] && return 0
    sleep 0.1
  done
  return 1
}

@test "capture: at 95% it starts the notice in the background and the status line text is unchanged" {
  export USAGE_CAPTURE_FILE="$R/logs/usage/rate_limits.json"
  run bash -c "$(declare -f capture_input); RESETS=$RESETS; capture_input 96 | bash '$REPO/scripts/usage_capture.sh'"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "5h 5% 7d 96% (resets "* ]]
  wait_for_log "$NTFY_LOG"
  [ "$(grep -c '^NTFY:' "$NTFY_LOG")" -eq 1 ]
  # once told, later calls in the same week start nothing
  sleep 0.3
  run bash -c "$(declare -f capture_input); RESETS=$RESETS; capture_input 97 | bash '$REPO/scripts/usage_capture.sh'"
  sleep 0.5
  [ "$(grep -c '^NTFY:' "$NTFY_LOG")" -eq 1 ]
}

@test "capture: at 94% it starts nothing" {
  export USAGE_CAPTURE_FILE="$R/logs/usage/rate_limits.json"
  run bash -c "$(declare -f capture_input); RESETS=$RESETS; capture_input 94 | bash '$REPO/scripts/usage_capture.sh'"
  [ "$status" -eq 0 ]
  sleep 0.5
  [ ! -s "$NTFY_LOG" ]
  [ ! -e "$R/logs/usage/notice95.mark" ]
}

@test "capture: the status line returns at once even when the notice is slow (detached)" {
  export USAGE_CAPTURE_FILE="$R/logs/usage/rate_limits.json"
  printf '#!/usr/bin/env bash\nsleep 3\nprintf "NTFY:slow\\n" >> "$NTFY_LOG"\n' > "$R/slow_ntfy.sh"
  export USAGE_GATE_NTFY="$R/slow_ntfy.sh"
  start=$(date +%s.%N)
  run bash -c "$(declare -f capture_input); RESETS=$RESETS; capture_input 96 | bash '$REPO/scripts/usage_capture.sh'"
  end=$(date +%s.%N)
  [ "$status" -eq 0 ]
  [[ "$output" == "5h 5% 7d 96% (resets "* ]]
  python3 -c "import sys; sys.exit(0 if float('$end') - float('$start') < 2.5 else 1)"
  wait_for_log "$NTFY_LOG" || true
}

@test "capture: with the default path and no fake ntfy the real notice would be started (not run here)" {
  # only a static check: the default path sets USAGE_CAPTURE_GATE, an overridden path without a fake does not
  grep -q 'USAGE_CAPTURE_GATE=.*usage_gate.sh' "$REPO/scripts/usage_capture.sh"
  export USAGE_CAPTURE_FILE="$R/logs/usage/rate_limits.json"
  unset USAGE_GATE_NTFY
  run bash -c "$(declare -f capture_input); RESETS=$RESETS; capture_input 96 | bash '$REPO/scripts/usage_capture.sh'"
  [ "$status" -eq 0 ]
  sleep 0.5
  [ ! -e "$R/logs/usage/notice95.mark" ]   # an overridden file path alone never starts the notice
}
