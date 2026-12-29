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

# 偽の work_gc.sh: 呼びを記し、$1 秒 (release が出来れば直ぐ) かかって $2 で終わる。
# 本物と同じく tsv の路を 1 行出す。$3 は tsv の形: swept(片づけた)・stop(# stop の行)・noline(路を出さぬ)・
# missing(無い路)・noperm(読む権が無い)・dir(file でない)
stub() {
  local tsv="$BATS_TEST_TMPDIR/stub.tsv" line
  rm -f -- "$BATS_TEST_TMPDIR/release" "$tsv" "$tsv.noperm"
  printf '# work_gc mode=apply\n' >"$tsv"
  line="echo \"tsv: $tsv\""
  case "${3:-swept}" in
    stop) printf '# stop\ttask の file を読み切れぬ\n' >>"$tsv" ;;
    noline) line=":" ;;
    missing) line="echo \"tsv: $tsv.none\"" ;;
    noperm) cp "$tsv" "$tsv.noperm"; chmod 000 "$tsv.noperm"; line="echo \"tsv: $tsv.noperm\"" ;;
    dir) line="echo \"tsv: $BATS_TEST_TMPDIR\"" ;;
  esac
  cat >"$BATS_TEST_TMPDIR/gc.sh" <<SH
#!/bin/bash
echo "called \$*" >>"$CALLS"
for _ in \$(seq 1 $(($1 * 10))); do [ -e "$BATS_TEST_TMPDIR/release" ] && break; sleep 0.1; done
$line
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

# 陣の失敗の印が残る dashboard.md
marked_dashboard() {
  printf '最終更新: 2026-01-01\n\n<!-- WORK_GC_STATUS_START -->\n> 🚨 work_gc 失敗(前の分)\n<!-- WORK_GC_STATUS_END -->\n' >"$R/dashboard.md"
}
mark_stays() { grep -qF 'work_gc 失敗(前の分)' "$R/dashboard.md"; }

@test "a stopped day (# stop in the tsv): the success time and the failure mark stay, today's stamp is written" {
  okat $((NOW - 90000))
  marked_dashboard
  stub 0 0 stop
  mkdir -p "$R/logs/schedule_daily"
  WORK_GC_STAMP="$STAMP" WORK_GC_TODAY=2026-01-01 run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$status" -eq 0 ]
  [ "$(calls)" -eq 1 ]
  [ "$(cat "$OK_AT")" = "$((NOW - 90000))" ]
  mark_stays
  [ "$(cat "$STAMP")" = "2026-01-01" ]
}

@test "a day that did not stop: the success time is written and the failure mark goes" {
  okat $((NOW - 90000))
  marked_dashboard
  stub 0 0
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$status" -eq 0 ]
  [ "$(cat "$OK_AT")" = "$NOW" ]
  ! mark_stays || false
}

@test "no tsv, or one that cannot be read: not recorded as a success" {
  local kind
  for kind in noline missing noperm dir; do
    okat $((NOW - 90000))
    marked_dashboard
    stub 0 0 "$kind"
    run bash "$R/scripts/work_gc_boot.sh" --daily
    [ "$status" -eq 0 ]
    [ "$(cat "$OK_AT")" = "$((NOW - 90000))" ] || { echo "written: $kind"; false; }
    mark_stays || { echo "mark gone: $kind"; false; }
  done
}

@test "after a stopped day, a departure 24 hours past the last success makes one run in the background" {
  okat $((NOW - 86400))
  stub 0 0 stop
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$(cat "$OK_AT")" = "$((NOW - 86400))" ]
  : >"$CALLS"
  stub 4 0 stop
  runs_once '--apply --daily'
  [ "$(cat "$OK_AT")" = "$((NOW - 86400))" ]   # 裏の走りも止まった日は書かぬ
  : >"$CALLS"
  stub 4 0
  runs_once '--apply --daily'
  [ "$(cat "$OK_AT")" = "$NOW" ]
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

# --- cmd_544c: 待ちを全部終えた後に見直す -------------------------------------------------

# 走りの途中で時計を進めるため、「date +%s」だけを file の値にする偽物を PATH に置く
fake_clock() {
  local real; real=$(command -v date)
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  export FAKE_NOW="$BATS_TEST_TMPDIR/now"
  printf '#!/bin/bash\n[ "$*" = "+%%s" ] && [ -f "$FAKE_NOW" ] && exec cat "$FAKE_NOW"\nexec %s "$@"\n' "$real" >"$BATS_TEST_TMPDIR/bin/date"
  chmod +x "$BATS_TEST_TMPDIR/bin/date"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  unset WORK_GC_BOOT_NOW
}
clock() { command date -d "2026-01-01 $1 +0900" +%s >"$FAKE_NOW"; }   # $1=HH:MM (JST)
# 他の work_gc の錠を試験が握る・離す
hold_gc() { exec 6>"$R/logs/work_gc/.lock"; flock -n 6; }
free_gc() { flock -u 6; }
# 裏の走りが錠待ちに入るまで
waiting() { wait_for 'work_gc(陣立て):' "$BOOTLOG"; sleep 0.5; }
untouched() { [ "$(calls)" -eq 0 ] && [ ! -e "$STAMP" ] && [ ! -e "$OK_AT" ]; }

@test "another work_gc holds the lock past 02:30 -> nothing is removed, no stamp, no success time" {
  local daily
  fake_clock
  for daily in on off; do
    : >"$CALLS"; : >"$BOOTLOG"; stub 0 0; flags on "$daily"; clock 02:29
    hold_gc
    boot 6>&-
    waiting
    clock 02:31
    free_gc
    idle
    untouched
    grep -q '待つ間に走らせる訳が無くなった' "$BOOTLOG"
  done
}

@test "the lock of another work_gc is freed before 02:30 -> it runs" {
  fake_clock; stub 0 0; clock 02:29
  hold_gc
  boot 6>&-
  waiting
  [ "$(calls)" -eq 0 ]
  free_gc
  wait_for '^ended' "$CALLS"
  idle
  [ "$(calls)" -eq 1 ]
  [ -e "$STAMP" ]
  [ "$(cat "$OK_AT")" = "$(cat "$FAKE_NOW")" ]
}

@test "a success that arrives while it waits for another work_gc -> it drops" {
  stub 0 0
  hold_gc
  boot 6>&-
  waiting
  okat "$NOW"
  free_gc
  idle
  [ "$(calls)" -eq 0 ]
  [ ! -e "$STAMP" ]
}

@test "the lock of another work_gc is not freed within the limit -> it does not run" {
  stub 0 0
  export WORK_GC_TIMEOUT=2
  hold_gc
  boot 6>&-
  wait_for '他の work_gc の錠が空かぬ' "$BOOTLOG"
  idle
  untouched
}

# 本体の走りの後、写しの片づけの前の待ち。$1=待つ間の時計 (HH:MM。- なら錠を離さず打ち切りを待つ)
finished_wait() {
  fake_clock; clock 02:29
  printf '  finished_copies: on\n' >>"$R/config/settings.yaml"
  stub 20 0
  [ "$1" != - ] || export WORK_GC_TIMEOUT=3
  boot
  wait_for '^called' "$CALLS"
  hold_gc   # 偽の work_gc は錠を取らぬゆえ、ここで握れる
  : >"$BATS_TEST_TMPDIR/release"
  wait_for '^ended' "$CALLS"
  sleep 0.5
  [ "$(calls)" -eq 1 ]
  if [ "$1" != - ]; then clock "$1"; free_gc; fi
  idle
}

@test "the night begins while it waits before the finished copies -> that step is not started, no stamp" {
  finished_wait 02:31
  [ "$(calls)" -eq 1 ]
  ! grep -q -- '--finished' "$CALLS" || false
  [ ! -e "$STAMP" ]      # 毎日の走りがもう 1 度打つ
  [ -e "$OK_AT" ]        # 本体の走りは夜の前に成功している
  grep -q '夜の詰め直しの時間に入った' "$BOOTLOG"
}

@test "the lock is freed before 02:30 -> the finished copies run and then the stamp is written" {
  finished_wait 02:29
  [ "$(calls)" -eq 2 ]
  grep -qx 'called --apply --finished' "$CALLS"
  [ -e "$STAMP" ]
}

@test "the lock before the finished copies is not freed within the limit -> that step is not started" {
  finished_wait -
  wait_for '写しの片づけの前で終える' "$BOOTLOG"
  [ "$(calls)" -eq 1 ]
  [ ! -e "$STAMP" ]
}

# 写しの片づけは、中の錠を別の走りに先に取られたら exit 3 (WORK_GC_NO_WAIT=1 の work_gc.sh の形) を返す偽物
stub_taken() {
  cat >"$BATS_TEST_TMPDIR/gc.sh" <<SH
#!/bin/bash
echo "called \$*" >>"$CALLS"
echo "nowait=\${WORK_GC_NO_WAIT:-} \$*" >>"$CALLS"
case "\$*" in *--finished*) [ "\${WORK_GC_NO_WAIT:-}" = 1 ] && exit 3 ;; esac
exit 0
SH
}

@test "another run takes the lock just before the finished copies -> no wait inside, no failure, no stamp" {
  printf '  finished_copies: on\n' >>"$R/config/settings.yaml"
  : >"$R/dashboard.md"
  stub_taken
  boot
  wait_for '他の work_gc が先に錠を取った' "$BOOTLOG"
  idle
  grep -qx 'nowait=1 --apply --finished' "$CALLS"
  [ ! -e "$STAMP" ]
  ! grep -q 'work_gc 失敗' "$R/dashboard.md" || false
  ! grep -q '【警告】' "$BOOTLOG" || false
}

@test "the daily run does not ask work_gc.sh to skip its own wait, even if the caller's env does" {
  printf '  finished_copies: on\n' >>"$R/config/settings.yaml"
  stub_taken
  WORK_GC_NO_WAIT=1 run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$status" -eq 0 ]
  grep -qx 'nowait= --apply --finished' "$CALLS"
}

@test "the daily run is as before: inside the night it runs both steps and stamps" {
  printf '  finished_copies: on\n' >>"$R/config/settings.yaml"
  stub 0 0
  WORK_GC_BOOT_NOW=$(date -d "2026-01-01 04:00 +0900" +%s) WORK_GC_STAMP="$BATS_TEST_TMPDIR/stamp" \
    run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$status" -eq 0 ]
  [ "$(calls)" -eq 2 ]
  [ -e "$BATS_TEST_TMPDIR/stamp" ]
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
