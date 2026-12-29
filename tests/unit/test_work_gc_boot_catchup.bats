#!/usr/bin/env bats
# cmd_544: 陣立ての口 (scripts/work_gc_boot.sh の引数なし) は片づけを待たぬ。走らせるのは裏で 1 度だけ。
# 偽の遅い work_gc.sh で、陣立ての口が返る刻と、裏で呼ばれた回数を測る。

setup() {
  REPO="$BATS_TEST_DIRNAME/../.."
  R="$BATS_TEST_TMPDIR/root"
  mkdir -p "$R/scripts" "$R/config" "$R/logs/work_gc"
  cp "$REPO/scripts/work_gc_boot.sh" "$R/scripts/"
  CALLS="$BATS_TEST_TMPDIR/calls"
  : >"$CALLS"
  OK_AT="$R/logs/work_gc/daily_ok_at"
  STAMP="$R/logs/schedule_daily/work_gc_daily_date"
  BOOTLOG="$R/logs/work_gc/boot.log"
  NOW=1767236400   # 2026-01-01 12:00:00 JST
  unset WORK_GC_STAMP WORK_GC_TODAY WORK_GC_BOOT_WAIT WORK_GC_TIMEOUT WORK_GC_SEND
  export WORK_GC_ROOT="$R" WORK_GC_BOOT_NOW="$NOW"
  export WORK_GC_SCRIPT="$BATS_TEST_TMPDIR/gc.sh"
  stub 4 0
  flags on on
}

teardown() {
  : >"$BATS_TEST_TMPDIR/release"
  [ ! -d "$R/logs/work_gc" ] || { idle || true; }
}

# 偽の work_gc.sh: 呼びを記し、$1 秒 (release が出来れば直ぐ) かかって $2 で終わる
stub() {
  rm -f -- "$BATS_TEST_TMPDIR/release"
  cat >"$BATS_TEST_TMPDIR/gc.sh" <<SH
#!/bin/bash
echo "called \$*" >>"$CALLS"
for _ in \$(seq 1 $(($1 * 10))); do [ -e "$BATS_TEST_TMPDIR/release" ] && break; sleep 0.1; done
echo "tsv: /fake/stub.tsv"
echo "ended" >>"$CALLS"
exit $2
SH
}

flags() { printf 'features:\n  work_gc: %s\n  work_gc_daily: %s\n' "$1" "$2" >"$R/config/settings.yaml"; }
okat() { printf '%s\n' "$1" >"$OK_AT"; }
boot() { timeout 30 bash "$R/scripts/work_gc_boot.sh" 3>&-; }   # 放しが壊れたら固まらず赤に
calls() { grep -c '^called' "$CALLS" || true; }
wait_for() { local i; for i in $(seq 1 100); do grep -q "$1" "$2" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
# 裏の走りが錠を離すまで待つ
idle() { local i; sleep 0.5; flock -w 20 "$R/logs/work_gc/.daily.lock" true; }

# 返るまでが 2 秒未満で、裏の走りはまだ終わっておらぬ
boot_fast() {
  local start end
  start=$(date +%s%N)
  run boot
  end=$(date +%s%N)
  [ "$status" -eq 0 ]
  [ $(((end - start) / 1000000)) -lt 2000 ]
  ! grep -q '^ended' "$CALLS" || false
}

nothing_runs() {
  boot_fast
  sleep 1
  [ "$(calls)" -eq 0 ]
}

runs_once() { # $1=渡るべき引数
  boot_fast
  wait_for '^called' "$CALLS"
  : >"$BATS_TEST_TMPDIR/release"
  wait_for '^ended' "$CALLS"
  idle
  [ "$(calls)" -eq 1 ]
  grep -qx "called $1" "$CALLS"
}

@test "on: a success within 24 hours -> nothing runs" {
  okat $((NOW - 86399))
  nothing_runs
  [[ "$output" == *"毎日の走りに任せる"* ]]
}

@test "on: no success for 24 hours -> one run in the background, the departure does not wait" {
  okat $((NOW - 86400))
  runs_once '--apply --daily'
  [[ "$output" == *"裏で走らせた"* ]]
  [ "$(cat "$OK_AT")" = "$NOW" ]
  [ "$(cat "$STAMP")" = "2026-01-01" ]
}

@test "on: a missing, unreadable or future mark counts as stopped" {
  local v
  for v in none junk empty future; do
    : >"$CALLS"; rm -f -- "$OK_AT"; stub 4 0
    case "$v" in
      junk) okat "2026-01-01" ;;
      empty) : >"$OK_AT" ;;
      future) okat $((NOW + 60)) ;;
    esac
    runs_once '--apply --daily'
  done
}

@test "on: a failed run writes no success time, so the next departure runs it again" {
  okat $((NOW - 90000))
  stub 1 1
  boot
  wait_for '^ended' "$CALLS"
  idle
  [ "$(cat "$OK_AT")" = "$((NOW - 90000))" ]
  [ "$(cat "$STAMP")" = "2026-01-01" ]   # 今日の印は失敗でも書く(毎分やり直さぬ)
  : >"$CALLS"
  stub 4 0
  runs_once '--apply --daily'
}

@test "the daily run itself writes the success time only when it removes and succeeds" {
  stub 0 0
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$(cat "$OK_AT")" = "$NOW" ]
  rm -f -- "$OK_AT"
  stub 0 1
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ ! -e "$OK_AT" ]
  stub 0 3
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ ! -e "$OK_AT" ]
  flags on off
  printf '  kept_copies: on\n' >>"$R/config/settings.yaml"   # 見るだけの走り
  stub 0 0
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ ! -e "$OK_AT" ]
}

@test "two departures in a row make one run, on or off" {
  local daily
  for daily in on off; do
    : >"$CALLS"; rm -f -- "$OK_AT"; stub 6 0; flags on "$daily"
    boot_fast
    wait_for '^called' "$CALLS"
    boot_fast
    sleep 1
    : >"$BATS_TEST_TMPDIR/release"
    wait_for '^ended' "$CALLS"
    idle
    [ "$(calls)" -eq 1 ]
  done
}

@test "a daily run already in progress -> the departure adds none" {
  stub 6 0
  bash "$R/scripts/work_gc_boot.sh" --daily >/dev/null 2>&1 3>&- &
  wait_for '^called' "$CALLS"
  boot_fast
  sleep 1
  : >"$BATS_TEST_TMPDIR/release"
  wait
  idle
  [ "$(calls)" -eq 1 ]
}

@test "the departure run waits for the archive run, then runs" {
  stub 1 0
  exec 6>"$R/logs/work_gc/.archive.lock"
  flock -n 6
  boot 6>&-
  sleep 1
  [ "$(calls)" -eq 0 ]
  flock -u 6
  wait_for '^ended' "$CALLS"
  idle
  [ "$(calls)" -eq 1 ]
}

@test "a success that arrived while the departure run waited -> it drops" {
  exec 6>"$R/logs/work_gc/.archive.lock"
  flock -n 6
  boot 6>&-
  wait_for 'work_gc' "$BOOTLOG"
  sleep 0.5
  okat "$NOW"
  flock -u 6
  idle
  [ "$(calls)" -eq 0 ]
}

@test "the background run itself refuses the night" {
  WORK_GC_BOOT_NOW=$(date -d "2026-01-01 04:00 +0900" +%s) run bash "$R/scripts/work_gc_boot.sh" --boot-bg
  [ "$status" -eq 0 ]
  [ "$(calls)" -eq 0 ]
}

@test "from 02:30 to 05:59 JST nothing is started, on or off" {
  local hm at
  for daily in on off; do
    flags on "$daily"
    for hm in 02:30 03:00 04:59 05:59; do
      at=$(date -d "2026-01-01 $hm:00 +0900" +%s)
      WORK_GC_BOOT_NOW=$at nothing_runs
      [[ "$output" == *"夜の詰め直し"* ]]
    done
  done
  [ ! -e "$BOOTLOG" ]
}

@test "02:29 and 06:00 JST are outside the night" {
  local hm
  for hm in 02:29 06:00; do
    : >"$CALLS"; rm -f -- "$OK_AT"; stub 4 0
    export WORK_GC_BOOT_NOW=$(date -d "2026-01-01 $hm:00 +0900" +%s)
    runs_once '--apply --daily'
  done
}

@test "daily off: every departure runs the sweep once in the background, and writes no stamp" {
  flags on off
  printf '  kept_copies: on\n  log_pack: on\n  finished_copies: on\n' >>"$R/config/settings.yaml"
  okat $((NOW - 60))   # 新しくても走る(毎日の走りが消さぬ旗ゆえ)
  runs_once '--apply --daily'
  [ ! -e "$STAMP" ]
  ! grep -q -- '--finished' "$CALLS" || false
}

@test "work_gc off: nothing at all, whatever the daily flag says" {
  local daily
  for daily in on off; do
    flags off "$daily"
    nothing_runs
    [ -z "$output" ]
  done
  [ ! -e "$BOOTLOG" ]
}

@test "shutsujin_departure.sh calls the wrapper after the agents and watchers are up, and only there" {
  local sh="$REPO/shutsujin_departure.sh" call up
  [ "$(grep -c 'work_gc_boot.sh"' "$sh")" -eq 2 ]   # if の行と呼びの行
  call=$(grep -n '^timing_step "STEP 8\.6 ' "$sh" | cut -d: -f1)
  up=$(grep -n 'timing_step "STEP 6\.6\.5 ' "$sh" | cut -d: -f1)
  [ "$up" -lt "$call" ]
  [ "$call" -lt "$(grep -nE '^[[:space:]]*exec tmux attach-session -t shogun$' "$sh" | cut -d: -f1)" ]
}
