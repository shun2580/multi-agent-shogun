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
[ "$*" = "-f -c %S %b %c %d /" ] && { cat "$FAKE_DIR/statfs" 2>/dev/null || echo "4096 65000 0 0"; exit 0; }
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

# A made-up disk of 8192 block groups (1024 GB) with 67108864 inodes (16 GB of tables).
# big <used inodes> <first group>:<count>:full|half ...   the other groups are empty. A full group is
# 128 MiB used; a half one is 64 MiB used in pieces smaller than 1 MiB, so no 1 MiB slot is free.
big() {
  local used=$1; shift
  echo "4096 263940717 67108864 $((67108864 - used))" > "$FAKE_DIR/statfs"
  awk -v spec="$*" '
    function row(i, free, c7, c13,   k, t) {
      for (k = 0; k < 14; k++) t = t " " (k == 7 ? c7 : k == 13 ? c13 : 0)
      printf "#%-5d: %-5d 1 0 [%s ]\n", i, free, t
    }
    BEGIN {
      n = split(spec, s, " ")
      for (j = 1; j <= n; j++) { split(s[j], f, ":"); for (i = f[1]; i < f[1] + f[2]; i++) kind[i] = f[3] }
      print "#group: free  frags first [ 2^0 ... 2^13 ]"
      for (i = 0; i < 8192; i++) {
        if (kind[i] == "full") row(i, 0, 0, 0)
        else if (kind[i] == "half") row(i, 16384, 128, 0)
        else row(i, 32768, 0, 4)
      }
    }' > "$MB"
}
# GB = 1024^3
@test "five numbers: the size first asked for and the size expected after" {
  big 1000000 0:640:full       # 80 GB used, 64 GB of it contents
  run_state
  # 64 x 1.25 = 80. After: (64 + 4 GB of tables of 256 GB) x 1.45 = 98.6 GB
  [ "$(line)" = "85899345920 100000 100000 80 105870943846" ]
  [ "$(line | wc -c)" -le 65 ]
  WSL_STATE_NOW=100060 run_state
  [ "$(line)" = "85899345920 100000 100060 80 105870943846" ]
}
@test "the size expected after comes from the contents, not from where the used blocks are now" {
  big 1000000 0:1280:half      # 80 GB used, spread over 160 GB of slots. Contents 64 GB
  run_state
  [ "$(line)" = "171798691840 100000 100000 80 105870943846" ]
  big 1000000 0:640:full 4096:160:full   # 100 GB used in two places. Contents 84 GB
  run_state
  # 84 x 1.25 = 105. (84 + 4) x 1.45 = 127.6 GB
  [ "$(line)" = "107374182400 100000 100000 105 137009456742" ]
}
@test "the inodes in use set the lower end of the size first asked for" {
  big 6000000 0:640:full       # 6000000 x 1.2 / 65536 = 109.9, so 110 and not 80
  run_state
  [ "$(line)" = "85899345920 100000 100000 110 105870943846" ]
}
@test "200 GB is still asked for, more is not: three numbers then" {
  big 1000000 0:1408:full      # contents 160 GB, x 1.25 = 200
  run_state
  [ "$(line)" = "188978561024 100000 100000 200 255335805747" ]
  big 1000000 0:1409:full
  run_state
  [ "$(line)" = "189112778752 100000 100000" ]
}
@test "without usable inode counts the line has three numbers and the figure stays" {
  local counts
  for counts in '' '- -' '67108864 70000000' '0 0'; do
    big 1000000 0:640:full
    echo "4096 263940717 $counts" > "$FAKE_DIR/statfs"
    run_state
    [ "$(line)" = "85899345920 100000 100000" ] || { echo "inodes=$counts: $(line)"; return 1; }
  done
}
@test "fewer used blocks than the inode tables: no size is made up" {
  big 1000000 0:112:full       # 14 GB used, 16 GB of tables: contents -2 GB, U 2 GB
  run_state
  [ "$(line)" = "15032385536 100000 100000" ]
}
@test "a size not below the virtual size of now is not asked for" {
  echo "4096 65000 1000 999" > "$FAKE_DIR/statfs"   # a disk of two groups is a quarter of a GB
  run_state
  [ "$(line)" = "$USED 100000 100000" ]
}

# wsl_resume.sh runs under "env -i": only the tools linked here, and claude only in ~/.npm-global/bin.
resume_setup() {
  T="$BATS_TEST_TMPDIR/tools"; H="$BATS_TEST_TMPDIR/home"
  mkdir -p "$T" "$H/.npm-global/bin"
  local c
  for c in bash env grep date git mv cat sleep touch timeout; do ln -s "$(command -v "$c")" "$T/$c"; done
  cat > "$BATS_TEST_TMPDIR/notice.sh" <<'T'
echo "$* root=$STORAGE_NOTICE_ROOT answer=$(cat "$FAKE_DIR/resume.txt" 2>/dev/null)" >> "$FAKE_DIR/notice.calls"
exit "${NOTICE_RC:-0}"
T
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
    WSL_RESUME_MOUNTS="$BATS_TEST_TMPDIR/mounts" WSL_RESUME_WAIT=0 \
    WSL_RESUME_NOTICE="$BATS_TEST_TMPDIR/notice.sh" "$@" \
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
fake_root_size() {  # $1 = what stat says about / (block size, blocks)
  printf '#!/usr/bin/env bash\n[ "$*" = "-f -c %%S %%b /" ] && echo "%s"\n' "$1" > "$T/stat"
  chmod +x "$T/stat"
}
@test "an ok answer carries the size of / in whole GB, and nothing when it cannot be told" {
  resume_setup
  resume verify
  [[ "$(answered)" =~ ^ok\ [0-9]+$ ]]
  fake_root_size "4096 67108864"
  resume verify
  [[ "$(answered)" =~ ^ok\ [0-9]+\ root_gb=256$ ]]
  resume resume
  [[ "$(answered)" =~ ^ok\ [0-9]+\ root_gb=256$ ]]
  fake_root_size "4096 -"
  resume verify
  [[ "$(answered)" =~ ^ok\ [0-9]+$ ]]
}
@test "the notice is asked for once after the answer, ok or ng, and changes neither" {
  resume_setup
  fake_root_size "4096 67108864"
  resume verify NOTICE_RC=1
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$FAKE_DIR/notice.calls")" -eq 1 ]
  [[ "$(cat "$FAKE_DIR/notice.calls")" == "compact root=$R answer=ok "*" root_gb=256" ]]
  : > "$FAKE_DIR/notice.calls"
  resume resume NOTICE_RC=1
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$FAKE_DIR/notice.calls")" -eq 1 ]
  : > "$FAKE_DIR/notice.calls"
  echo '/dev/sdd / ext4 ro,relatime 0 0' > "$BATS_TEST_TMPDIR/mounts"
  resume resume NOTICE_RC=0
  refused "root is not writable"
  [ "$(wc -l < "$FAKE_DIR/notice.calls")" -eq 1 ]
  [[ "$(cat "$FAKE_DIR/notice.calls")" == "compact "*" answer=ng "* ]]
}
@test "a notice that never answers holds neither the answer nor the exit code" {
  resume_setup
  # the 90 s cut is shortened by a stand-in timeout; any other call goes to the real one
  local real before
  real=$(command -v timeout)
  mkdir "$BATS_TEST_TMPDIR/slow"
  cat > "$BATS_TEST_TMPDIR/slow/timeout" <<T
#!/usr/bin/env bash
if [ "\$1 \$2 \$3" = "-k 10 90" ]; then shift 3; echo cut >> "\$FAKE_DIR/timeout.calls"; exec $real -k 1 2 "\$@"; fi
exec $real "\$@"
T
  chmod +x "$BATS_TEST_TMPDIR/slow/timeout"
  cat > "$BATS_TEST_TMPDIR/notice.sh" <<'T'
cat "$FAKE_DIR/resume.txt" >> "$FAKE_DIR/notice.calls"
sleep 30 3>&-
T
  before=$SECONDS
  resume verify PATH="$BATS_TEST_TMPDIR/slow:$T"
  [ "$status" -eq 0 ]
  [ $((SECONDS - before)) -lt 15 ]
  [[ "$(answered)" == "ok "* ]]
  [[ "$(cat "$FAKE_DIR/notice.calls")" == "ok "* ]]
  echo '/dev/sdd / ext4 ro,relatime 0 0' > "$BATS_TEST_TMPDIR/mounts"
  before=$SECONDS
  resume resume PATH="$BATS_TEST_TMPDIR/slow:$T"
  refused "root is not writable"
  [ $((SECONDS - before)) -lt 15 ]
  [ "$(wc -l < "$FAKE_DIR/timeout.calls")" -eq 2 ]
}
@test "the notice comes from storage_notice.sh next to the script" {
  resume_setup
  ln -s "$(command -v dirname)" "$T/dirname"
  mkdir "$BATS_TEST_TMPDIR/copy"
  cp "$SRC/wsl_resume.sh" "$BATS_TEST_TMPDIR/copy/"
  cp "$BATS_TEST_TMPDIR/notice.sh" "$BATS_TEST_TMPDIR/copy/storage_notice.sh"
  SRC="$BATS_TEST_TMPDIR/copy" resume verify WSL_RESUME_NOTICE=
  [ "$status" -eq 0 ]
  [[ "$(cat "$FAKE_DIR/notice.calls")" == "compact "* ]]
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
# does not show that they work (tests/windows/run.sh runs them against a pretend Windows).
win() { WIN="$SRC/windows"; ADMIN="$WIN/compact-wsl.ps1"; HELPER="$WIN/wsl-helper.ps1"; }
code() { sed -e '/^<#/,/^#>/d' -e 's/^[[:space:]]*#.*//' "$1"; }  # without comments
fn() { code "$1" | sed -n "/^function $2[ (]/,/^}/p"; }
hat() { code "$HELPER" | grep -nF -- "$1" | head -n 1 | cut -d: -f1; }
# The same for the run itself, without the functions above it.
body() { code "$ADMIN" | sed -n '/^\$report = @()$/,$p'; }
inbody() { local prev=0 n; for s in "$@"; do n=$(body | grep -nF -- "$s" | head -n 1 | cut -d: -f1); [ -n "$n" ] && [ "$n" -gt "$prev" ] || { echo "out of order: $s"; return 1; }; prev=$n; done; }
infn() { local f="$1" prev=0 n; shift; for s in "$@"; do n=$(fn "$ADMIN" "$f" | grep -nF -- "$s" | head -n 1 | cut -d: -f1); [ -n "$n" ] && [ "$n" -gt "$prev" ] || { echo "out of order in $f: $s"; return 1; }; prev=$n; done; }

@test "ps1: the only root command is the fixed trim in the helper" {
  win
  local root="  'trim'          { & \$WslExe -d Ubuntu -u root --exec /usr/sbin/fstrim -v /; exit \$LASTEXITCODE }"
  [ "$(code "$HELPER" | grep -cE -- '-u[ ]+root|--user')" -eq 1 ]
  code "$HELPER" | grep -qxF -- "${root//\\$/$}"
  [ "$(code "$ADMIN" | grep -cE -- '-u[ ]+root|--user|fstrim')" -eq 0 ]
}
@test "ps1: the elevated script only lists and shuts down WSL" {
  win
  [ "$(code "$ADMIN" | grep -F '& $WslExe' | sed 's/^.*& \$WslExe//' | sed 's/[ }]*$//' | tr -d ' ' | sort -u | tr '\n' ' ')" \
    = '--shutdown -l--running-q)-join"`n")-replace"`0",'"''"' ' ]
}
@test "ps1: trim after the quiet checks and before anything is stopped" {
  win
  inbody 'Start-Sleep -Seconds 180' '$why = Invoke-Trim' "Start-Helper 'stop-docker'" '$stoppedFleet = $true'
  body | grep -A1 -xF '    $stoppedFleet = $true' | grep -qxF '    & $WslExe --shutdown'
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
  [ "$(code "$ADMIN" | grep -cF 'Stop-ScheduledTask')" -eq 1 ]
}
@test "ps1: a quiet period broken by the trim is waited for again, not accepted" {
  win
  inbody '$why = Invoke-Trim' 'the fleet did not get quiet again after the trim' "Start-Helper 'stop-docker'"
  code "$ADMIN" | grep -qF '$end = (Get-Date).AddMinutes($QuietMinutes + 15)'
}
@test "ps1: a negative estimate is an estimate, not a missing one" {
  win
  fn "$ADMIN" Get-Estimate | grep -qxF '  if ($null -eq $q -or $null -eq $q.Target -or ($q.Used / 1GB) -lt 1) { return $null }'
  fn "$ADMIN" Get-Estimate | grep -qxF '  return [math]::Round($size - $q.After / 1GB, 1)'
  fn "$ADMIN" Get-Decision | grep -qF "if (\$null -eq \$gain) { return @{ Go = \$false; Why = 'no estimate'"
  fn "$ADMIN" Get-Decision | grep -qF 'if ($gain -lt $MinReclaimGB) {'
}
@test "ps1: what a compaction gave back is kept and read by the judgment" {
  win
  code "$ADMIN" | grep -qF 'Join-Path $StateDir "gain-$name.txt"'
  code "$ADMIN" | grep -qF '$last = Get-LastGainGB $t.Name'
  code "$ADMIN" | grep -qF 'if ($small -and $days -lt $SmallRetryDays) {'
  code "$ADMIN" | grep -qF '$dockerEvery = $SmallProbeDays'
  inbody '$r = Compact-Disk $t.Path' '"$($beforeBytes - (Get-Item'
}

# The repack. Text only, as above: order and words, not behaviour.
@test "ps1 repack: no switch resizes by hand; -SelfTest takes the lock first" {
  win
  code "$ADMIN" | grep -qxF 'param([switch]$Force, [switch]$Check, [switch]$SelfTest)'
  inbody 'New-Object System.Threading.Mutex' 'if ($SelfTest) { $null = Invoke-SelfTest'
}
@test "ps1 repack: trim, stop, verified copy, repack, compact, start, in this order" {
  win
  inbody '$why = Invoke-Trim' '$stoppedFleet = $true' 'Backup-Disk $t $stamp' '$beforeBytes = (Get-Item' \
    '$done = Invoke-Repack $t.Path $marker $target' "'compact' | Set-Content -LiteralPath \$marker" \
    '$r = Compact-Disk $t.Path' "Write-Result 'ok' 'done'" "\$mode = 'verify'" 'Start-Helper $mode'
}
@test "ps1 repack: the real disk only after the test passed for this WSL version" {
  win
  inbody '$why = Invoke-TestRounds' 'Backup-Disk $t $stamp' "if ((Get-SelfTestState) -ne 'passed') {" '$done = Invoke-Repack'
  fn "$ADMIN" Get-SelfTestState | grep -qxF "  if (\$v -eq '') { return 'failed' }"
  fn "$ADMIN" Get-SelfTestState | grep -qxF "  if ((Read-Mark 'selftest.ok') -eq \$v) { return 'passed' }"
}
@test "ps1 repack: the command is fixed words in the helper, the size checked there, none in the elevated script" {
  win
  [ "$(code "$HELPER" | grep -cF -- '--manage')" -eq 1 ]
  code "$HELPER" | grep -qxF '    $lines = & $WslExe --manage $distro --resize "${gb}GB" 2>&1 | ForEach-Object { "$_" }'
  code "$HELPER" | grep -qxF '    if ($number -lt 16 -or $number -gt 400) { exit 32 }'
  code "$HELPER" | grep -qxF "    exit (Resize-Disk 'Ubuntu' \$number)"
  code "$HELPER" | grep -qF "\$TestName = 'shogun-shrinktest'"
  [ "$(code "$ADMIN" | grep -cE -- '--manage|--resize|--unregister|--import')" -eq 0 ]
}
@test "ps1 repack: refused as too small is judged before resize2fs, the unknown is 31" {
  win
  local small r2 fsck before last
  small=$(hat "return 33 }"); r2=$(hat "if (\$out -match 'resize2fs') { return 31 }")
  fsck=$(hat "if (\$out -match 'e2fsck') { return 30 }"); before=$(hat "return 32 }")
  [ "$(hat 'if ($status -eq 0) { return 0 }')" -lt "$small" ]
  [ "$small" -lt "$r2" ]
  [ "$r2" -lt "$fsck" ]
  [ "$fsck" -lt "$before" ]
  [ "$(fn "$HELPER" Get-ResizeCode | grep -E '^  return ' )" = '  return 31' ]
  fn "$HELPER" Resize-Disk | grep -qxF "  \$ErrorActionPreference = 'Continue'"
  fn "$HELPER" Resize-Disk | grep -qxF '  $code = 31'
}
@test "ps1 repack: while waiting nothing is stopped, shut down or started again" {
  win
  local b; b=$(fn "$ADMIN" Invoke-HelperMode; fn "$ADMIN" Invoke-Resize)
  [ -n "$b" ]
  [ "$(printf '%s\n' "$b" | grep -cE 'Stop-ScheduledTask|Stop-Process|shutdown|terminate|\$WslExe|Dismount')" -eq 0 ]
  [ "$(printf '%s\n' "$b" | grep -cF 'Start-Helper')" -eq 1 ]
  code "$ADMIN" | grep -qE '^\$ResizeMinutes[ ]+= 180( |$)'
}
@test "ps1 repack: the answer is the task result only, and only the helper's own codes" {
  win
  local b; b=$(fn "$ADMIN" Invoke-HelperMode)
  [ "$(printf '%s\n' "$b" | grep -cE 'Get-Content|Test-Path|ResumeFile|StateFile|IdleFile|C:')" -eq 0 ]
  printf '%s\n' "$b" | grep -qF '$i.LastRunTime -ge $since -and $i.LastTaskResult -ne 267009 -and $i.LastTaskResult -ne 267045 -and'
  printf '%s\n' "$b" | grep -qxF "        \$state -eq 'Ready') {"
  printf '%s\n' "$b" | grep -qxF '    catch { continue }'
  [ "$(printf '%s\n' "$b" | grep -cE 'return[ ]+[0-9]')" -eq 0 ]
  fn "$ADMIN" Invoke-Resize | grep -qxF '  if (@(0, 30, 31, 32, 33) -contains $result) { return $result }'
  fn "$ADMIN" Invoke-Resize | grep -qxF '  return -1'
}
@test "ps1 repack: with no known answer the disk, the marker and WSL are left alone" {
  win
  infn Invoke-Step '$script:shrinkPending = $true' '$result = Invoke-Resize' 'if ($result -lt 0) {' 'and may still be running' \
    '$script:shrinkPending = $false'
  code "$ADMIN" | grep -qF 'if (-not $shrinkPending -and -not $holdDown) { Remove-Item -LiteralPath $marker'
  [ "$(code "$ADMIN" | grep -cF 'Remove-Item -LiteralPath $marker')" -eq 2 ]  # step 1 and the guarded one
  inbody 'if ($holdDown) {' 'elseif ($shrinkPending) {' 'elseif ($stoppedFleet) {'
  code "$ADMIN" | grep -qxF "    elseif (\$stoppedFleet) { if (\$startDocker) { Start-Helper 'resume-docker' } else { Start-Helper 'resume' } }"
  code "$ADMIN" | grep -qxF '    elseif ($dockerStopped) { Start-Helper '"'"'start-docker'"'"' }'
}
@test "ps1 repack: after 31 nothing is shut down, resized or started again" {
  win
  infn Invoke-Step 'if ($result -eq 31) {' '$script:holdDown = $true' 'do NOT open shogun or Ubuntu' '$null = & $WslExe --shutdown'
  local held; held=$(body | sed -n '/^    if (\$holdDown) {$/,/^    elseif (\$shrinkPending) {$/p')
  [ -n "$held" ]
  [ "$(printf '%s\n' "$held" | grep -cE "resume|start-docker|verify|\\\$WslExe")" -eq 0 ]
}
@test "ps1 repack: after an answer WSL is shut down and the disk must be free; at most one retry" {
  win
  infn Invoke-Step '$result = Invoke-Resize' '$null = & $WslExe --shutdown' 'vhdx is still in use after the' 'if ($result -ne 30) { break }'
  fn "$ADMIN" Invoke-Step | grep -qxF '  foreach ($attempt in 1..2) {'
}
@test "ps1 repack: a failed one is not compacted, is checked, and keeps every backup" {
  win
  inbody "if (\$shrinkError -ne '') { break }" "'compact' | Set-Content -LiteralPath \$marker" \
    '$answer = Wait-Resume $since 15' 'the shrink failed ($shrinkError)' '"$($t.Name)-$stamp.vhdx" | Set-Content' 'Remove-OldBackup $t.Name'
}
@test "ps1 repack: no size at or above the virtual size is asked for" {
  win
  fn "$ADMIN" Invoke-Stage | grep -qxF '  $largest = $now - 0.1'
  fn "$ADMIN" Invoke-Stage | grep -qxF '  if ($ask -gt $largest) { return @{ Code = 33; Size = 0 } }'
  fn "$ADMIN" Invoke-Stage | grep -qxF '    if ($gb -le $ask -or $gb -gt $largest) { continue }'
  fn "$ADMIN" Invoke-Repack | grep -qF "if (\$null -eq \$virtual) { return"
  code "$ADMIN" | grep -qF '$size = (Get-DiskImage -ImagePath $p).Size'
}
@test "ps1 repack: asked only when no run of the helper task is left" {
  win
  infn Invoke-Step 'if (-not (Wait-Helper)) { return 32 }' '$step | Set-Content -LiteralPath $marker' '$result = Invoke-Resize'
  local b; b=$(fn "$ADMIN" Wait-Helper)
  printf '%s\n' "$b" | grep -qxF '  foreach ($i in 1..24) {'
  printf '%s\n' "$b" | grep -qxF "    if ((Get-ScheduledTask -TaskName \$HelperTask).State -eq 'Ready') { return \$true }"
  printf '%s\n' "$b" | grep -qxF '    Start-Sleep -Seconds 5'
  printf '%s\n' "$b" | grep -qxF '  return $false'
  [ "$(printf '%s\n' "$b" | grep -cF 'return ')" -eq 2 ]
}
@test "ps1 repack: an unfinished resize is never detached or cleared by the next run" {
  win
  inbody "if (\$step -in 'shrink', 'shrink1', 'shrink2', 'grow') {" 'a shrink was left unfinished' 'Dismount-Disk $t.Path'
}
@test "ps1 repack: an old helper is refused before anything is stopped" {
  win
  inbody "if (-not (Test-HelperCurrent)) { \$failReason = 'helper'; throw" '$why = Invoke-Trim' '$stoppedFleet = $true'
  code "$ADMIN" | grep -qF -- "-SimpleMatch 'helper-version: 3' -Quiet"
  grep -qxF 'helper-version: 3' "$HELPER"
}
@test "ps1 repack: -Check says the sizes, the test and a leftover" {
  win
  code "$ADMIN" | grep -qF '"check repack: estimate=$($shown.e) GB, first ask=$($shown.a) GB, virtual=$($shown.v) GB, root=$($shown.r) GB"'
  code "$ADMIN" | grep -qF '"check selftest: state=$(Get-SelfTestState), '
  code "$ADMIN" | grep -qF '"check unfinished: $($names -join '
}

@test "ps1: a helper run that is accepted but not started yet is waited for" {
  win
  local b; b=$(fn "$ADMIN" Invoke-Trim)
  printf '%s\n' "$b" | grep -qF '$i.LastTaskResult -ne 267009 -and $i.LastTaskResult -ne 267045 -and'
  printf '%s\n' "$b" | grep -qxF "          \$state -ne 'Running' -and \$state -ne 'Queued') {"
}
@test "ps1: the limits and the figures of the judgment are the agreed ones" {
  win
  code "$ADMIN" | grep -qE "Name = 'wsl';.*ext4\.vhdx';[ ]+LimitGB = 0 }"
  code "$ADMIN" | grep -qE "Name = 'docker';.*LimitGB = 30 }"
  for c in 'MinReclaimGB   = 10' 'SmallGainGB    = 5' 'SmallRetryDays = 30' 'SmallProbeDays = 90' 'RetryDays      = 7' \
    'StopEveryDays  = 3' 'StopUntil      = 5' 'GrowGB         = 256' 'RegrowGB       = 257' 'RootMinGB      = 200' 'MinFactor      = 1.05'; do
    code "$ADMIN" | grep -qE "^\\\$$c( |\$)" || { echo "changed: $c"; return 1; }
  done
}
@test "ps1: after a small gain every waiting time is the long one" {
  win
  local want
  want=$(cat <<'P'
  $small = ($null -ne $last) -and ($last -lt $SmallGainGB)
  $dockerEvery = $DockerEveryDays
  $together = $RetryDays
  if ($small) {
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
    if (-not $Force) {
      $plan = Get-Todo
      $todo = @($plan.Todo)
      if ($growBackOnly) { $todo = @($todo | Where-Object { $_.Name -eq 'wsl' }) }
      $est = $plan.Estimate
      if ($todo.Count -eq 0) { $report += 'skip: the estimate fell below the line'; exit 0 }
      if ((Get-Date).Hour -ge $StopUntil) { $report += 'skip: past the stop hour'; exit 0 }
    }
    $failReason = 'error'
P
)
  got=$(code "$ADMIN" | sed -n '/^    Start-Sleep -Seconds 90$/,/^    if (Test-DockerRunning) {$/p' | sed '$d' | grep -v '^[[:space:]]*$')
  [ "$got" = "$want" ]
}
