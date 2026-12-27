#!/usr/bin/env bats
# Everything runs on a made-up root with fake tmux, docker, stat, curl and a made-up mb_groups.

settings() {  # $1 = value of the flag
  cat > "$R/config/settings.yaml" <<S
features:
  wsl_state_write: $1
cli:
  default: claude
  agents:
    karo:
      type: claude
    ashigaru1:  # seat
      type: claude
    ashigaru2:
      type: claude
shogun_guard:
  agents: [x]
S
}

# Two block groups of 128 MiB. $1 = free counts of group 1 by buddy order 0..13 (default: one free
# 1 MiB chunk, one of 2 MiB, one of 32 MiB, and pieces smaller than 1 MiB that free no slot).
groups() {
  local counts=(${1:-3 0 0 0 0 0 0 1 1 1 0 0 0 1}) free=0 k
  for k in "${!counts[@]}"; do free=$((free + counts[k] * (1 << k))); done
  printf '#group: free  frags first [ 2^0   2^1   2^2   2^3   2^4   2^5   2^6   2^7   2^8   2^9   2^10  2^11  2^12  2^13  ]\n'
  printf '#0    : 0     0     32768 [ 0     0     0     0     0     0     0     0     0     0     0     0     0     0     ]\n'
  printf '#1    : %-5s 1     0     [ %s ]\n' "$free" "${counts[*]}"
}
# (2 * 128 - 35 free slots) * 1 MiB
USED=231735296

setup() {
  SRC="${SRC_DIR:-$BATS_TEST_DIRNAME/../scripts}"
  # In the repo the test lives in tests/unit/.
  [ -f "$SRC/wsl_state.sh" ] || SRC="$BATS_TEST_DIRNAME/../../scripts"
  R="$BATS_TEST_TMPDIR/root"; B="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$R/config" "$R/queue/tasks" "$R/queue/inbox" "$B"
  settings on
  printf 'task:\n  status: done\n' > "$R/queue/tasks/ashigaru1.yaml"
  printf 'messages:\n- id: m\n  read: true\n' > "$R/queue/inbox/ashigaru1.yaml"
  printf -- '- id: cmd_1\n  status: in_progress\n' > "$R/queue/shogun_to_karo.yaml"
  echo '0.10 0.20 0.30 1/100 1' > "$BATS_TEST_TMPDIR/load"
  cat > "$B/tmux" <<'T'
#!/usr/bin/env bash
case "$1" in
  list-windows) cat "$FAKE_DIR/windows" 2>/dev/null || exit 1 ;;
  list-clients) cat "$FAKE_DIR/clients" 2>/dev/null || exit 1 ;;
esac
T
  cat > "$B/docker" <<'T'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_DIR/docker.calls"
[ -f "$FAKE_DIR/docker.hang" ] && exec sleep 5
[ -f "$FAKE_DIR/docker.down" ] && exit 1
cat "$FAKE_DIR/containers" 2>/dev/null
exit 0
T
  cat > "$B/stat" <<'T'
#!/usr/bin/env bash
[ "$*" = "-f -c %S %b /" ] && { cat "$FAKE_DIR/statfs" 2>/dev/null || echo "4096 65000"; exit 0; }
exec /usr/bin/stat "$@"
T
  export WSL_STATE_MOUNTS="$BATS_TEST_TMPDIR/procmounts" WSL_STATE_EXT4DIR="$BATS_TEST_TMPDIR/ext4"
  printf 'rootfs / rootfs rw 0 0\n/dev/sdz / ext4 rw,discard 0 0\n' > "$WSL_STATE_MOUNTS"
  mkdir -p "$WSL_STATE_EXT4DIR/sdz"
  MB="$WSL_STATE_EXT4DIR/sdz/mb_groups"
  groups > "$MB"
  printf '#!/usr/bin/env bash\necho called >> "$FAKE_DIR/curl.calls"; exit 1\n' > "$B/curl"
  chmod +x "$B"/*
  export FAKE_DIR="$BATS_TEST_TMPDIR" PATH="$B:$PATH"
  export WSL_STATE_ROOT="$R" WSL_STATE_FILE="$BATS_TEST_TMPDIR/state.txt"
  export WSL_RESUME_FILE="$BATS_TEST_TMPDIR/resume.txt" WSL_RESUME_MARK="$BATS_TEST_TMPDIR/mark"
  export WSL_STATE_LOADAVG="$BATS_TEST_TMPDIR/load" WSL_STATE_NOW=100000
  echo 90000 > "$FAKE_DIR/windows"; echo 90000 > "$FAKE_DIR/clients"
}

run_state() { run bash "$SRC/wsl_state.sh" "$@"; [ "$status" -eq 0 ]; }
line() { cat "$WSL_STATE_FILE"; }
busy() { run_state; [ "$(line)" = "$USED 0 100000" ]; }

@test "used is the 1 MiB slots that are not all free" {
  run_state
  [ "$(line)" = "$USED 100000 100000" ]
}
@test "free pieces smaller than 1 MiB do not lower the figure" {
  groups '9 9 9 9 9 9 9 9 0 0 0 0 0 0' > "$MB"
  run_state
  [ "$(line)" = "268435456 100000 100000" ]
}
cannot_count() {  # nothing is written, an earlier line stays, --check says why
  run bash "$SRC/wsl_state.sh"
  [ "$status" -ne 0 ]
  [ ! -e "$WSL_STATE_FILE" ]
  echo '1 2 3' > "$WSL_STATE_FILE"
  run bash "$SRC/wsl_state.sh"
  [ "$(line)" = "1 2 3" ]
  run_state --check
  [[ "$output" == *"used space unreadable"* ]]
}
@test "no mb_groups: nothing is written" { mv "$MB" "$MB.gone"; cannot_count; }
@test "a cut off mb_groups: nothing is written" { echo "4096 98304" > "$FAKE_DIR/statfs"; cannot_count; }
@test "counts that do not add up: nothing is written" {
  sed -i '3s/: [0-9]*/: 7/' "$MB"
  cannot_count
}
@test "a missing group line in the middle: nothing is written" {
  groups | sed '3s/^#1 /#5 /' > "$MB"
  cannot_count
}
@test "a list without its header: nothing is written" { groups | sed 1d > "$MB"; cannot_count; }
@test "a short line of counts: nothing is written" { groups '5 0 0 0' > "$MB"; cannot_count; }
@test "another block size: nothing is written" { echo "1024 100" > "$FAKE_DIR/statfs"; cannot_count; }
@test "no root file system in the mounts list: nothing is written" {
  echo 'rootfs / rootfs rw 0 0' > "$WSL_STATE_MOUNTS"
  cannot_count
}
@test "df is not asked any more" {
  printf '#!/usr/bin/env bash\necho called >> "$FAKE_DIR/df.calls"\n' > "$B/df"; chmod +x "$B/df"
  run_state
  [ ! -e "$FAKE_DIR/df.calls" ]
}

@test "flag off writes nothing" {
  settings off
  run_state
  [ ! -e "$WSL_STATE_FILE" ]
}
@test "flag missing writes nothing" {
  printf 'features:\n  other: on\n' > "$R/config/settings.yaml"
  run_state
  [ ! -e "$WSL_STATE_FILE" ]
}
@test "quiet fleet records the start of the quiet period" {
  run_state
  [ "$(line)" = "$USED 100000 100000" ]
}
@test "quiet period is kept across writes" {
  run_state
  WSL_STATE_NOW=100060 run_state
  [ "$(line)" = "$USED 100000 100060" ]
}
@test "a gap in writing restarts the quiet period" {
  run_state
  WSL_STATE_NOW=100500 run_state
  [ "$(line)" = "$USED 100500 100500" ]
}
@test "work clears an earlier quiet period" {
  run_state
  printf 'task:\n  status: assigned\n' > "$R/queue/tasks/ashigaru2.yaml"
  busy
}
@test "hold file blocks" { : > "$R/queue/.wsl_hold"; busy; }
@test "assigned task blocks" { printf 'task:\n  status: assigned\n' > "$R/queue/tasks/ashigaru1.yaml"; busy; }
@test "quoted in_progress task blocks" { printf 'task:\n  status: "in_progress"\n' > "$R/queue/tasks/ashigaru1.yaml"; busy; }
@test "unread inbox blocks" { printf 'messages:\n- id: m\n  read: false\n' > "$R/queue/inbox/ashigaru1.yaml"; busy; }
@test "cmd not yet taken blocks" { printf -- '- id: cmd_2\n  status: pending\n' >> "$R/queue/shogun_to_karo.yaml"; busy; }
@test "missing task folder blocks" { mv "$R/queue/tasks" "$R/queue/tasks.gone"; busy; }
@test "missing inbox folder blocks" { mv "$R/queue/inbox" "$R/queue/inbox.gone"; busy; }
@test "missing cmd list blocks" { mv "$R/queue/shogun_to_karo.yaml" "$R/queue/gone.yaml"; busy; }
@test "recent pane output blocks" { echo 99900 > "$FAKE_DIR/windows"; busy; }
@test "recent key press blocks" { echo 99000 > "$FAKE_DIR/clients"; busy; }
@test "no tmux server does not block" {
  mv "$FAKE_DIR/windows" "$FAKE_DIR/w.gone"; mv "$FAKE_DIR/clients" "$FAKE_DIR/c.gone"
  run_state
  [ "$(line)" = "$USED 100000 100000" ]
}
@test "load blocks" { echo '0.1 1.50 0.3 1/1 1' > "$WSL_STATE_LOADAVG"; busy; }
@test "unreadable load blocks" { export WSL_STATE_LOADAVG="$BATS_TEST_TMPDIR/none"; busy; }
@test "running container blocks" { echo abc123 > "$FAKE_DIR/containers"; busy; }
@test "hanging docker blocks" { : > "$FAKE_DIR/docker.hang"; export WSL_STATE_DOCKER_TIMEOUT=1; busy; }
@test "docker daemon down does not block" {
  : > "$FAKE_DIR/docker.down"
  run_state
  [ "$(line)" = "$USED 100000 100000" ]
}
@test "check prints reasons and writes nothing" {
  : > "$R/queue/.wsl_hold"
  run_state --check
  [[ "$output" == *"not quiet: hold file"* ]]
  [ ! -e "$WSL_STATE_FILE" ]
}
@test "only docker ps is called, curl never" {
  run_state
  [ "$(cat "$FAKE_DIR/docker.calls")" = "ps -q" ]
  [ ! -e "$FAKE_DIR/curl.calls" ]
}

@test "unread file of an unknown name is ignored" {
  printf 'messages:\n- id: m\n  read: false\n' > "$R/queue/inbox/test_timing_068.yaml"
  printf 'task:\n  status: assigned\n' > "$R/queue/tasks/old_trial.yaml"
  run_state
  [ "$(line)" = "$USED 100000 100000" ]
}
@test "every seat of the line-up is read, also shogun and gunshi" {
  for s in ashigaru2 shogun gunshi karo; do
    printf 'messages:\n- id: m\n  read: false\n' > "$R/queue/inbox/$s.yaml"
    run_state --check
    [[ "$output" == *"unread inbox"* ]]
    printf 'messages:\n- id: m\n  read: true\n' > "$R/queue/inbox/$s.yaml"
  done
}
@test "unreadable seat list blocks" {
  printf 'features:\n  wsl_state_write: on\n' > "$R/config/settings.yaml"
  busy
}
@test "unreadable seat file blocks" { mkdir "$R/queue/inbox/karo.yaml"; busy; }
@test "a failed write is reported and keeps the old line" {
  echo '1 2 3' > "$WSL_STATE_FILE"
  chmod 444 "$WSL_STATE_FILE"
  run bash "$SRC/wsl_state.sh"
  [ "$status" -ne 0 ]
  [ "$(line)" = "1 2 3" ]
}
@test "a second loop leaves at once" {
  exec 8> "$R/queue/.wsl_state.lock"
  flock -n 8
  run bash -c 'exec timeout 5 bash "$0" --loop >/dev/null 2>&1 3>&- 8>&-' "$SRC/wsl_state.sh"
  exec 8>&-
  [ "$status" -eq 0 ]
  [ ! -e "$WSL_STATE_FILE" ]
}

# wsl_resume.sh runs under "env -i": only the tools linked here, and claude only in ~/.npm-global/bin.
resume_setup() {
  T="$BATS_TEST_TMPDIR/tools"; H="$BATS_TEST_TMPDIR/home"
  mkdir -p "$T" "$H/.npm-global/bin"
  local c
  for c in bash env grep date git mv cat sleep touch; do ln -s "$(command -v "$c")" "$T/$c"; done
  cp "$B/docker" "$B/curl" "$T/"
  cat > "$T/tmux" <<'T'
#!/usr/bin/env bash
case "$1" in
  has-session) [ -f "$FAKE_DIR/session.$3" ] ;;
  list-panes) cat "$FAKE_DIR/panes.${3%%:*}" 2>/dev/null ;;
  attach-session) echo "$3" >> "$FAKE_DIR/attach.calls" ;;
esac
T
  printf '#!/usr/bin/env bash\n' > "$T/node"
  printf '#!/usr/bin/env bash\n' > "$H/.npm-global/bin/claude"
  chmod +x "$T/tmux" "$T/node" "$H/.npm-global/bin/claude"
  echo '/dev/sdd / ext4 rw,relatime 0 0' > "$BATS_TEST_TMPDIR/mounts"
  git -C "$R" init -q
  git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
  # A made-up departure script: FAKE_AGENTS panes, FAKE_CMD in each, exit FAKE_RC.
  cat > "$R/shutsujin_departure.sh" <<'T'
echo "started no_attach=${SHUTSUJIN_NO_ATTACH:-unset}" >> "$FAKE_DIR/fleet.calls"
touch "$FAKE_DIR/session.shogun" "$FAKE_DIR/session.multiagent"
echo claude > "$FAKE_DIR/panes.shogun"
for ((i = 0; i < ${FAKE_AGENTS:-9}; i++)); do echo "${FAKE_CMD:-claude}"; done > "$FAKE_DIR/panes.multiagent"
exit "${FAKE_RC:-0}"
T
}
resume() {  # resume <mode> [VAR=value ...]
  local mode=$1; shift
  run env -i HOME="$H" PATH="$T" FAKE_DIR="$FAKE_DIR" WSL_STATE_ROOT="$R" \
    WSL_RESUME_FILE="$BATS_TEST_TMPDIR/resume.txt" WSL_RESUME_MARK="$BATS_TEST_TMPDIR/mark" \
    WSL_RESUME_MOUNTS="$BATS_TEST_TMPDIR/mounts" WSL_RESUME_WAIT=0 "$@" \
    bash "$SRC/wsl_resume.sh" "$mode" </dev/null
}
answered() { cat "$BATS_TEST_TMPDIR/resume.txt"; }
refused() {  # refused <why>
  [ "$status" -eq 1 ]
  [[ "$(answered)" == "ng "*" $1" ]]
  [[ "$(cat "$BATS_TEST_TMPDIR/mark")" == *"$1"* ]]
}
fleet_there() {  # fleet_there <what runs in the shogun pane>
  touch "$FAKE_DIR/session.shogun" "$FAKE_DIR/session.multiagent"
  echo "$1" > "$FAKE_DIR/panes.shogun"
  printf 'claude\n%.0s' 1 2 3 4 5 6 7 8 9 > "$FAKE_DIR/panes.multiagent"
}

@test "verify writes ok and starts nothing" {
  resume_setup
  resume verify
  [ "$status" -eq 0 ]
  [[ "$(answered)" == "ok "* ]]
  [ ! -e "$FAKE_DIR/fleet.calls" ]
  [ ! -e "$BATS_TEST_TMPDIR/mark" ]
}
@test "read-only root writes ng and does not start the fleet" {
  resume_setup
  echo '/dev/sdd / ext4 ro,relatime 0 0' > "$BATS_TEST_TMPDIR/mounts"
  resume resume
  refused "root is not writable"
  [ ! -e "$FAKE_DIR/fleet.calls" ]
}
@test "resume finds claude without bashrc, starts the fleet once, without attaching" {
  resume_setup
  resume resume
  [ "$status" -eq 0 ]
  [[ "$(answered)" == "ok "* ]]
  [ "$(cat "$FAKE_DIR/fleet.calls")" = "started no_attach=1" ]
  [ ! -e "$FAKE_DIR/attach.calls" ]
  [ ! -e "$BATS_TEST_TMPDIR/mark" ]
}
@test "missing claude is ng and nothing starts" {
  resume_setup
  mv "$H/.npm-global/bin/claude" "$H/claude.gone"
  resume resume
  refused "cannot find claude"
  [ ! -e "$FAKE_DIR/fleet.calls" ]
}
@test "missing node is ng" { resume_setup; mv "$T/node" "$T/node.gone"; resume verify; refused "cannot find node"; }
@test "missing tmux is ng" { resume_setup; mv "$T/tmux" "$T/tmux.gone"; resume verify; refused "cannot find tmux"; }
@test "a failing departure writes ng, leaves the red mark and no ok" {
  resume_setup
  resume resume FAKE_RC=1
  refused "departure exit 1"
}
@test "eight agents are not a started fleet" {
  resume_setup
  resume resume FAKE_AGENTS=8
  refused "agents running: 8 of 9"
}
@test "bare shells in the panes are not a started fleet" {
  resume_setup
  resume resume FAKE_CMD=bash
  refused "agents running: 0 of 9"
}
@test "a shogun pane left at the shell is ng" {
  resume_setup
  fleet_there bash
  resume resume
  refused "the shogun is not running"
}
@test "a fleet that is already there is not started over" {
  resume_setup
  fleet_there claude
  resume resume
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_DIR/fleet.calls" ]
}
@test "an answer that cannot be written is not reported as success" {
  resume_setup
  mkdir "$BATS_TEST_TMPDIR/resume.txt"
  resume verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot write"* ]]
}

# Only the agreed names may appear next to the files Windows reads. In a folder where nothing can be
# created or renamed, both scripts still have to write.
teardown() { if [ -d "$BATS_TEST_TMPDIR/win" ]; then chmod 755 "$BATS_TEST_TMPDIR/win"; fi; }
@test "no temporary file is made next to the files Windows reads" {
  resume_setup
  local d="$BATS_TEST_TMPDIR/win"
  mkdir "$d"; : > "$d/state.txt"; : > "$d/resume.txt"; : > "$d/mark"; chmod 555 "$d"
  run touch "$d/other"
  [ "$status" -ne 0 ]
  WSL_STATE_FILE="$d/state.txt" run_state
  [ "$(cat "$d/state.txt")" = "$USED 100000 100000" ]
  resume verify WSL_RESUME_FILE="$d/resume.txt" WSL_RESUME_MARK="$d/mark"
  [ "$status" -eq 0 ]
  [[ "$(cat "$d/resume.txt")" == "ok "* ]]
  echo '/dev/sdd / ext4 ro,relatime 0 0' > "$BATS_TEST_TMPDIR/mounts"
  resume verify WSL_RESUME_FILE="$d/resume.txt" WSL_RESUME_MARK="$d/mark"
  [ "$status" -eq 1 ]
  [[ "$(cat "$d/resume.txt")" == "ng "* ]]
  [[ "$(cat "$d/mark")" == *"root is not writable"* ]]
}

# The last step of the departure script, run on its own with a fake tmux.
step9() {
  local dep="$BATS_TEST_DIRNAME/../shutsujin_departure.sh"
  [ -f "$dep" ] || dep="$BATS_TEST_DIRNAME/../../shutsujin_departure.sh"
  dep="${DEPARTURE:-$dep}"
  printf '#!/usr/bin/env bash\necho "$*" >> "$FAKE_DIR/attach.calls"\n' > "$B/tmux"
  printf 'sleep() { :; }\nlog_info() { :; }\ntiming_step() { :; }\ntiming_end() { :; }\nSETUP_ONLY=false\n' > "$BATS_TEST_TMPDIR/step9.sh"
  sed -n '/^# STEP 9:/,/^fi$/p' "$dep" >> "$BATS_TEST_TMPDIR/step9.sh"
  grep -q 'attach-session' "$BATS_TEST_TMPDIR/step9.sh"
}
@test "departure attaches as before when the variable is not set" {
  step9
  run env -u SHUTSUJIN_NO_ATTACH bash -e "$BATS_TEST_TMPDIR/step9.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_DIR/attach.calls")" = "attach-session -t shogun" ]
}
@test "departure ends with 0 and no attach when told so" {
  step9
  run env SHUTSUJIN_NO_ATTACH=1 bash -e "$BATS_TEST_TMPDIR/step9.sh"
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_DIR/attach.calls" ]
}

# A path under /mnt that nobody redirects would let a test write the real Windows side.
@test "every path under /mnt in the scripts is redirected by the tests" {
  local src defaults v helper
  for src in "$SRC/wsl_state.sh" "$SRC/wsl_resume.sh"; do
    # /mnt may appear only as the default of a variable
    run bash -c 'sed "s/[[:space:]]*#.*//" "$1" | sed "s|\${WSL_[A-Z_]*:-/mnt/[^}]*}||g" | grep -n /mnt/' _ "$src"
    [ "$status" -eq 1 ] || return 1
  done
  defaults=$(grep -ho '\${WSL_[A-Z_]*:-/mnt/' "$SRC/wsl_state.sh" "$SRC/wsl_resume.sh" | tr -d '${' | cut -d: -f1 | sort -u)
  [ -n "$defaults" ] || return 1
  for v in $defaults; do
    [[ "${!v-}" == "$BATS_TEST_TMPDIR"/* ]] || { echo "not redirected in setup: $v"; return 1; }
  done
  # "env -i" drops the exports, so the helper has to hand over its own.
  helper=$(declare -f resume)
  for v in $(grep -ho '\${WSL_[A-Z_]*:-/mnt/' "$SRC/wsl_resume.sh" | tr -d '${' | cut -d: -f1 | sort -u); do
    [[ "$helper" == *"$v=\"\$BATS_TEST_TMPDIR/"* ]] || { echo "not redirected in resume(): $v"; return 1; }
  done
}

# PowerShell cannot run here. What follows only compares the text of the two Windows scripts; it
# does not show that they work.
win() { WIN="$SRC/windows"; ADMIN="$WIN/compact-wsl.ps1"; HELPER="$WIN/wsl-helper.ps1"; }
code() { sed -e '/^<#/,/^#>/d' -e 's/^[[:space:]]*#.*//' "$1"; }  # without comments
at() { code "$ADMIN" | grep -nF -- "$1" | head -n 1 | cut -d: -f1; }

@test "ps1: the only root command is the fixed trim in the helper" {
  win
  local root="  'trim'          { & \$WslExe -d Ubuntu -u root --exec /usr/sbin/fstrim -v /; exit \$LASTEXITCODE }"
  [ "$(code "$HELPER" | grep -cE -- '-u[ ]+root|--user')" -eq 1 ]
  code "$HELPER" | grep -qxF -- "${root//\\$/$}"
  [ "$(code "$ADMIN" | grep -cE -- '-u[ ]+root|--user|fstrim')" -eq 0 ]
}
@test "ps1: the elevated script only lists and shuts down WSL" {
  win
  [ "$(code "$ADMIN" | grep -F '& $WslExe' | sed 's/^.*& \$WslExe//' | tr -d ' ' | sort | tr '\n' ' ')" \
    = '--shutdown --shutdown -l--running-q)-join"`n")-replace"`0",'"''"' ' ]
}
@test "ps1: trim after the quiet checks and before anything is stopped" {
  win
  local quiet trim stop off
  quiet=$(at 'Start-Sleep -Seconds 180'); trim=$(at '$why = Invoke-Trim')
  stop=$(at "Start-Helper 'stop-docker'"); off=$(at '& $WslExe --shutdown')
  [ "$quiet" -lt "$trim" ] && [ "$trim" -lt "$stop" ] && [ "$stop" -lt "$off" ]
}
@test "ps1: a nightly run whose trim failed stops nothing, a forced one says so and goes on" {
  win
  code "$ADMIN" | grep -qF 'if (-not $Force) { throw "the trim failed ($why); nothing was stopped" }'
  code "$ADMIN" | grep -qF 'Write-Log "the trim failed ($why); going on without it"'
}
@test "ps1: the trim has a time limit and reads its result from the task" {
  win
  code "$ADMIN" | grep -qF '$end = (Get-Date).AddMinutes($FstrimMinutes)'
  code "$ADMIN" | grep -qF "Stop-ScheduledTask -TaskName \$HelperTask"
  code "$ADMIN" | grep -qF "if (\$i.LastTaskResult -eq 0) { return '' }"
  fn "$ADMIN" Invoke-Trim | grep -qF '$i.LastRunTime -ge $since'
  fn "$ADMIN" Invoke-Trim | grep -qF "\$state -ne 'Running' -and \$state -ne 'Queued'"
}
@test "ps1: a quiet period broken by the trim is waited for again, not accepted" {
  win
  local trim again stop
  trim=$(at '$why = Invoke-Trim'); again=$(at 'the fleet did not get quiet again after the trim')
  stop=$(at "Start-Helper 'stop-docker'")
  [ "$trim" -lt "$again" ] && [ "$again" -lt "$stop" ]
  code "$ADMIN" | grep -qF '$end = (Get-Date).AddMinutes($QuietMinutes + 15)'
}
@test "ps1: a negative estimate is an estimate, not a missing one" {
  win
  [ "$(code "$ADMIN" | grep -c 'le \$size) {$')" -eq 0 ]
  code "$ADMIN" | grep -qF 'if ($null -ne $q -and ($q.Used / 1GB) -ge 1) {'
}
@test "ps1: what a compaction gave back is kept and read by the judgment" {
  win
  code "$ADMIN" | grep -qF 'Join-Path $StateDir "gain-$name.txt"'
  code "$ADMIN" | grep -qF '$last = Get-LastGainGB $t.Name'
  code "$ADMIN" | grep -qF 'if ($small -and $days -lt $SmallRetryDays) {'
  code "$ADMIN" | grep -qF '$maxSkip = $SmallProbeDays'
  code "$ADMIN" | grep -qF '$dockerEvery = $SmallProbeDays'
  [ "$(at '"$($beforeBytes - (Get-Item')" -gt "$(at "'compact vdisk'")" ]
}

# -Shrink. Text only, as above: order and words, not behaviour.
fn() { code "$1" | sed -n "/^function $2 {/,/^}/p"; }
hat() { code "$HELPER" | grep -nF -- "$1" | head -n 1 | cut -d: -f1; }
order() { local prev=0 n; for s in "$@"; do n=$(at "$s"); [ -n "$n" ] && [ "$n" -gt "$prev" ] || { echo "out of order: $s"; return 1; }; prev=$n; done; }

@test "ps1 shrink: taken only together with -Force, before anything is done" {
  win
  code "$ADMIN" | grep -qxF 'param([switch]$Force, [switch]$Check, [switch]$Shrink)'
  order "if (\$Shrink -and -not \$Force) { '-Shrink needs -Force; nothing was done'; exit 1 }" 'New-Object System.Threading.Mutex'
  code "$ADMIN" | grep -qF "if (\$Shrink -and \$name -eq 'wsl') {"
  [ "$(code "$ADMIN" | grep -cF 'Invoke-Shrink')" -eq 2 ]
  [ "$(code "$ADMIN" | grep -cE '\$Shrink[ ]*=')" -eq 0 ]
}
@test "ps1 shrink: trim, stop, verified copy, shrink, compact, start, in this order" {
  win
  order '$why = Invoke-Trim' '& $WslExe --shutdown' 'Backup-Disk $t $stamp' '$beforeBytes = (Get-Item' \
    "'shrink' | Set-Content -LiteralPath \$marker" '$result = Invoke-Shrink' "'compact' | Set-Content -LiteralPath \$marker" \
    "'compact vdisk'" 'Start-Helper $mode'
}
@test "ps1 shrink: command and size are fixed words in the helper, none in the elevated script" {
  win
  [ "$(code "$HELPER" | grep -cF -- '--manage')" -eq 1 ]
  code "$HELPER" | grep -qxF '      $lines = & $WslExe --manage Ubuntu --resize 256GB 2>&1 | ForEach-Object { "$_" }'
  [ "$(code "$ADMIN" | grep -cE -- '--manage|--resize')" -eq 0 ]
  code "$ADMIN" | grep -qE '^\$ShrinkGB[ ]+= 256( |$)'
}
@test "ps1 shrink: the helper code tells a check-stage stop from a started resize2fs" {
  win
  code "$HELPER" | grep -qxF "    \$ErrorActionPreference = 'Continue'"
  code "$HELPER" | grep -qxF '    $code = 32'
  [ "$(hat 'if ($status -eq 0) { $code = 0 }')" -lt "$(hat "elseif (\$out -match 'resize2fs') { \$code = 31 }")" ]
  [ "$(hat "elseif (\$out -match 'resize2fs') { \$code = 31 }")" -lt "$(hat "elseif (\$out -match 'e2fsck') { \$code = 30 }")" ]
  [ "$(code "$HELPER" | grep -cE '\$code = ')" -eq 4 ]
  code "$HELPER" | grep -qxF '    exit $code'
}
@test "ps1 shrink: while waiting nothing is stopped, shut down or started again" {
  win
  local body; body=$(fn "$ADMIN" Invoke-Shrink)
  [ -n "$body" ]
  [ "$(printf '%s\n' "$body" | grep -cE 'Stop-ScheduledTask|Stop-Process|shutdown|terminate|\$WslExe|Dismount')" -eq 0 ]
  [ "$(printf '%s\n' "$body" | grep -cF 'Start-Helper')" -eq 1 ]
  printf '%s\n' "$body" | grep -qF "Start-Helper 'shrink'"
  printf '%s\n' "$body" | grep -qF '$end = (Get-Date).AddMinutes($ShrinkMinutes)'
  code "$ADMIN" | grep -qE '^\$ShrinkMinutes[ ]+= 180( |$)'
}
@test "ps1 shrink: the answer is the task result only, and only the helper's own codes" {
  win
  local body; body=$(fn "$ADMIN" Invoke-Shrink)
  [ "$(printf '%s\n' "$body" | grep -cE 'Get-Content|Test-Path|ResumeFile|StateFile|IdleFile|C:')" -eq 0 ]
  printf '%s\n' "$body" | grep -qF '$i.LastRunTime -ge $since -and $i.LastTaskResult -ne 267009 -and $i.LastTaskResult -ne 267045 -and'
  printf '%s\n' "$body" | grep -qxF "        \$state -eq 'Ready') {"
  printf '%s\n' "$body" | grep -qF 'if (@(0, 30, 31, 32) -contains $i.LastTaskResult) { return [int]$i.LastTaskResult }'
  [ "$(printf '%s\n' "$body" | grep -cF 'return -1')" -eq 2 ]
}
@test "ps1 shrink: with no known answer the disk, the marker and WSL are left alone" {
  win
  order '$shrinkPending = $true' '$result = Invoke-Shrink' 'if ($result -lt 0) {' 'and may still be running'
  [ "$(code "$ADMIN" | grep -cxF '            $shrinkPending = $false')" -eq 1 ]
  [ "$(code "$ADMIN" | grep -nxF '            $shrinkPending = $false' | cut -d: -f1)" -gt "$(at 'and may still be running')" ]
  code "$ADMIN" | grep -qF 'if (-not $shrinkPending) { Remove-Item -LiteralPath $marker'
  [ "$(code "$ADMIN" | grep -cF 'Remove-Item -LiteralPath $marker')" -eq 2 ]  # step 1 and the guarded one
  order "if (\$shrinkPending) { Write-Log" 'elseif ($stoppedFleet) {'
  code "$ADMIN" | grep -qxF "    elseif (\$stoppedFleet) { if (\$startDocker) { Start-Helper 'resume-docker' } else { Start-Helper 'resume' } }"
  code "$ADMIN" | grep -qxF '    elseif ($dockerStopped) { Start-Helper '"'"'start-docker'"'"' }'
}
@test "ps1 shrink: after an answer WSL is shut down again and the disk must be free" {
  win
  local r s w
  r=$(at '$result = Invoke-Shrink')
  s=$(code "$ADMIN" | grep -nF '& $WslExe --shutdown' | cut -d: -f1 | tail -n 1)
  w=$(at 'vhdx is still in use after the shrink')
  [ "$r" -lt "$s" ] && [ "$s" -lt "$w" ] && [ "$w" -lt "$(at 'if ($result -ne 30) { break }')" ]
}
@test "ps1 shrink: tried at most twice, the second time only after a check-stage stop" {
  win
  code "$ADMIN" | grep -qF 'foreach ($attempt in 1..2) {'
  code "$ADMIN" | grep -qF 'if ($result -ne 30) { break }'
}
@test "ps1 shrink: a failed one is not compacted, is checked, and keeps every backup" {
  win
  code "$ADMIN" | grep -qF 'if ($result -ne 0) { $shrinkError = "helper result $result" }'
  code "$ADMIN" | grep -qF '    throw "the shrink failed ($shrinkError); the check after it passed'
  order "if (\$shrinkError -ne '') { break }" "'compact' | Set-Content -LiteralPath \$marker" "'compact vdisk'" \
    'Start-Helper $mode' '$answer = Wait-Resume $since 15' 'the shrink failed ($shrinkError)' \
    '"$($t.Name)-$stamp.vhdx" | Set-Content' 'Remove-OldBackup $t.Name'
}
@test "ps1 shrink: skipped only when the size is read and is 256 GB or smaller" {
  win
  code "$ADMIN" | grep -qxF '        if ($null -ne $virtual -and $virtual -le $ShrinkGB) { $report += "shrink: not needed, the virtual size is $virtual GB" }'
  [ "$(code "$ADMIN" | grep -cF 'the virtual size is unknown')" -eq 0 ]
  code "$ADMIN" | grep -qF '$size = (Get-DiskImage -ImagePath $p).Size'
}
@test "ps1 shrink: a size that cannot be read is logged as unknown" {
  win
  order "\$from = 'unknown'" 'if ($null -ne $virtual) { $from = "$virtual GB" }' '$result = Invoke-Shrink' \
    'Write-Log "shrink ${name}: virtual size $from -> $ShrinkGB GB"' '$report += "shrink: $from -> $ShrinkGB GB"'
}
@test "ps1 shrink: asked only when no run of the helper task is left" {
  win
  local busy="        elseif (-not (Wait-Helper)) { \$shrinkError = 'the helper task is still busy' }"
  [ "$(code "$ADMIN" | grep -A2 -xF -- "$busy")" \
    = "$busy"$'\n        else {\n          \'shrink\' | Set-Content -LiteralPath $marker' ]
  local body; body=$(fn "$ADMIN" Wait-Helper)
  printf '%s\n' "$body" | grep -qxF '  foreach ($i in 1..24) {'
  printf '%s\n' "$body" | grep -qxF "    if ((Get-ScheduledTask -TaskName \$HelperTask).State -eq 'Ready') { return \$true }"
  printf '%s\n' "$body" | grep -qxF '    Start-Sleep -Seconds 5'
  printf '%s\n' "$body" | grep -qxF '  return $false'
  [ "$(printf '%s\n' "$body" | grep -cF 'return ')" -eq 2 ]
}
@test "ps1 shrink: a failed look at the task keeps waiting, it is never an answer" {
  win
  local body; body=$(fn "$ADMIN" Invoke-Shrink)
  printf '%s\n' "$body" | grep -qxF '    catch { continue }'
  [ "$(printf '%s\n' "$body" | grep -cE 'return[ ]+[0-9]')" -eq 0 ]
}
@test "ps1 shrink: an unfinished shrink is never detached or cleared by the next run" {
  win
  order "if (\$step -eq 'shrink') {" 'a shrink was left unfinished' 'Dismount-Disk $t.Path'
}
@test "ps1 shrink: an old helper is refused before anything is stopped" {
  win
  order "if (\$Shrink -and -not (Test-HelperShrink)) { throw" '$why = Invoke-Trim' '& $WslExe --shutdown'
  code "$ADMIN" | grep -qF -- "-SimpleMatch \"'shrink'\" -Quiet"
}
@test "ps1 shrink: -Check says size, whether it would shrink, the helper and a leftover" {
  win
  code "$ADMIN" | grep -qxF '    "check shrink: virtual size=$vs, target=$ShrinkGB GB, would shrink=$($null -eq $v -or $v -gt $ShrinkGB), helper ready=$(Test-HelperShrink), unfinished=$left"'
}

@test "ps1: a helper run that is accepted but not started yet is waited for" {
  win
  local body; body=$(fn "$ADMIN" Invoke-Trim)
  printf '%s\n' "$body" | grep -qF '$i.LastTaskResult -ne 267009 -and $i.LastTaskResult -ne 267045 -and'
  printf '%s\n' "$body" | grep -qxF "          \$state -ne 'Running' -and \$state -ne 'Queued') {"
}
@test "ps1: the limits and the figures of the judgment are the agreed ones" {
  win
  code "$ADMIN" | grep -qE "Name = 'wsl';.*ext4\.vhdx';[ ]+LimitGB = 100 }"
  code "$ADMIN" | grep -qE "Name = 'docker';.*LimitGB = 30 }"
  for c in 'MinReclaimGB   = 30' 'SmallGainGB    = 10' 'SmallRetryDays = 30' 'SmallProbeDays = 90' 'RetryDays      = 7' 'MaxSkipDays    = 30'; do
    code "$ADMIN" | grep -qE "^\\\$$c( |\$)" || { echo "changed: $c"; return 1; }
  done
}
@test "ps1: after a small gain every waiting time is the long one" {
  win
  local want
  want=$(cat <<'P'
  $small = ($null -ne $last) -and ($last -lt $SmallGainGB)
  $retry = $RetryDays
  $maxSkip = $MaxSkipDays
  $dockerEvery = $DockerEveryDays
  $together = $RetryDays
  if ($small) {
    $retry = $SmallProbeDays
    $maxSkip = $SmallProbeDays
    $dockerEvery = $SmallProbeDays
    $together = $SmallRetryDays
  }
P
)
  [ "$(code "$ADMIN" | sed -n '/^  \$small = /,/^  }$/p')" = "$want" ]
}
@test "ps1: after the trim the quiet period is looked at again, as written" {
  win
  local want got
  want=$(cat <<'P'
    Start-Sleep -Seconds 90
    if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) {
      $end = (Get-Date).AddMinutes($QuietMinutes + 15)
      while (-not (Test-Quiet)) {
        if ((Get-Date) -ge $end -or (-not $Force -and (Get-Date).Hour -ge $WindowEnd)) {
          $report += 'skip: the fleet did not get quiet again after the trim'; exit 0
        }
        Start-Sleep -Seconds 60
      }
      $first = (Read-State $StaleMinutes).Since
      Start-Sleep -Seconds 180
      if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) { $report += 'skip: work started again'; exit 0 }
    }
    if (-not $Force) {
      if (-not (Test-Idle)) { $report += 'skip: someone used the keyboard or mouse'; exit 0 }
      if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) { $report += 'skip: work started again'; exit 0 }
    }
P
)
  got=$(code "$ADMIN" | sed -n '/^    Start-Sleep -Seconds 90$/,/^    if (Test-DockerRunning) {$/p' | sed '$d' | grep -v '^[[:space:]]*$')
  [ "$got" = "$want" ]
}
