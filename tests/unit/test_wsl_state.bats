#!/usr/bin/env bats
# Everything runs on a made-up root with fake tmux, docker, df and curl.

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
  printf '#!/usr/bin/env bash\nprintf "Used\\n123456789\\n"\n' > "$B/df"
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
busy() { run_state; [ "$(line)" = "123456789 0 100000" ]; }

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
  [ "$(line)" = "123456789 100000 100000" ]
}
@test "quiet period is kept across writes" {
  run_state
  WSL_STATE_NOW=100060 run_state
  [ "$(line)" = "123456789 100000 100060" ]
}
@test "a gap in writing restarts the quiet period" {
  run_state
  WSL_STATE_NOW=100500 run_state
  [ "$(line)" = "123456789 100500 100500" ]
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
  [ "$(line)" = "123456789 100000 100000" ]
}
@test "load blocks" { echo '0.1 1.50 0.3 1/1 1' > "$WSL_STATE_LOADAVG"; busy; }
@test "unreadable load blocks" { export WSL_STATE_LOADAVG="$BATS_TEST_TMPDIR/none"; busy; }
@test "running container blocks" { echo abc123 > "$FAKE_DIR/containers"; busy; }
@test "hanging docker blocks" { : > "$FAKE_DIR/docker.hang"; export WSL_STATE_DOCKER_TIMEOUT=1; busy; }
@test "docker daemon down does not block" {
  : > "$FAKE_DIR/docker.down"
  run_state
  [ "$(line)" = "123456789 100000 100000" ]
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
  [ "$(line)" = "123456789 100000 100000" ]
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
  [ "$(cat "$d/state.txt")" = "123456789 100000 100000" ]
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
