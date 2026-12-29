#!/usr/bin/env bats
# test_night_quiet.bats — cmd_541: features.night_quiet (lib/night_quiet.sh)
# While the night run waits for a quiet camp the "nothing to do" prompts are held and reported once afterwards.
# The harness is the one of test_inbox_watcher_allidle.bats (own tmux server, injected clock, ntfy to a copy);
# the Windows files are small sparse files in the test folder.

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
# 試験の対象。WATCHER_UNDER_TEST で別名の版(差し替え前の .new 等)に当てられる(既定は本番の路)
WATCHER="${WATCHER_UNDER_TEST:-$SCRIPT_DIR/scripts/inbox_watcher.sh}"
# 時刻は JST の 2027-01-15 01:00 を 0 とする(01:59=3540・02:00=3600・05:59=17940・06:00=18000)
export TZ=Asia/Tokyo
BASE=$(date -d '2027-01-15 01:00' +%s)
ALL_AGENTS="karo gunshi ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7"

setup() {
    # the records of the night tool: none, so a night is never known to stop nothing (the real C: is not read)
    export NS_TOOL="$BATS_TEST_TMPDIR/no-night-tool/compact-wsl.ps1"
    unset NS_DIR
    WORK="$BATS_TEST_TMPDIR/w"
    mkdir -p "$WORK"
    export WORK
    mkdir -p "$WORK/scripts" "$WORK/lib" "$WORK/config" "$WORK/queue/inbox" "$WORK/queue/tasks" \
             "$WORK/queue/metrics" "$WORK/flags" "$WORK/tmux" "$WORK/logs"
    for f in "$SCRIPT_DIR"/lib/*.sh; do cp -n "$f" "$WORK/lib/" 2>/dev/null || true; done
    cp "$SCRIPT_DIR/scripts/inbox_write.sh" "$WORK/scripts/inbox_write.sh"
    if [ -f "$SCRIPT_DIR/config/settings.yaml" ]; then
        cp "$SCRIPT_DIR/config/settings.yaml" "$WORK/config/settings.yaml"
    else
        cp "$SCRIPT_DIR/config/settings.yaml.example" "$WORK/config/settings.yaml"
    fi
    # 試験の設定は常に既定(busy_guard の節は一度消す。個別の試験が必要なら足す)
    sed -i '/^busy_guard:/,/^[a-z_]*:/{/^busy_guard:/d;/^  /d}' "$WORK/config/settings.yaml"
    # the idle-seats notice has tests of its own; a flag that is on in the copied settings stays out of these
    sed -i '/^  idle_seats_notify:/d' "$WORK/config/settings.yaml"
    ln -s "$SCRIPT_DIR/.venv" "$WORK/.venv"
    : > "$WORK/recv.log"
    : > "$WORK/notify.out"
    cat > "$WORK/notify_copy.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$(dirname "${BASH_SOURCE[0]}")/notify.out"
EOF
    chmod +x "$WORK/notify_copy.sh"
    cat > "$WORK/fakepane.sh" <<'EOF'
#!/usr/bin/env bash
mode="$1"; recv="$2"
trap '' INT
stty -echo 2>/dev/null
case "$mode" in
  working) printf 'running the task...\n✻ Working… (12s)\n  ⏵⏵ bypass permissions on · esc to interrupt\n' ;;
  idle)    printf 'done.\n❯ \n' ;;
esac
exec cat >> "$recv"
EOF
    chmod +x "$WORK/fakepane.sh"
}

teardown() {
    # 偽ペインを自然終了させる(kill 系は使わぬ・D006)
    if [ -n "${WORK:-}" ] && [ -d "$WORK/tmux" ]; then
        local p
        for p in $(iso_tmux list-panes -a -F '#{pane_id}' 2>/dev/null); do
            iso_tmux send-keys -t "$p" C-d C-d 2>/dev/null || true
        done
        local i
        for i in 1 2 3 4 5 6 7 8 9 10; do
            iso_tmux list-sessions >/dev/null 2>&1 || break
            sleep 0.5
        done
    fi
}

# ── 道具 ──

iso_tmux() { env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$WORK/tmux" tmux "$@"; }

install_watcher() {
    cp "$1" "$WORK/scripts/inbox_watcher.sh"
    chmod +x "$WORK/scripts/inbox_watcher.sh"
}

# start_pane <working|idle>  — bgt:0.0 を作る(karo のペイン役)
start_pane() {
    iso_tmux new-session -d -s bgt -x 200 -y 50 "bash $WORK/fakepane.sh $1 $WORK/recv.log"
    iso_tmux set-option -p -t bgt:0.0 @agent_cli claude
    iso_tmux set-option -p -t bgt:0.0 @agent_id karo
    local i
    for i in $(seq 1 20); do
        if iso_tmux capture-pane -t bgt:0.0 -p 2>/dev/null | grep -q -E 'esc to interrupt|❯'; then return 0; fi
        sleep 0.25
    done
    return 1
}

# write_driver — busy_guard_tick(AI_FN=tick)または process_unread(AI_FN=cycle)を、注入した時刻で回す運転台
#   ST_AGENT    見張り対象(既定 karo)
#   AI_OFFSETS  各回の「いま」= BASE からの秒数
#   AI_SCHED    画面の予定表 "agent=t:v/t:v agent2=t:v" (v: 0=working 1=idle 2=failed 3=nopane)。未記載の agent は常に idle。
#               最後に t<=now のものが効く。AI_SCHED が空でも差し替える(本物の偽ペインを見るのは AI_REALPANE=1 のときだけ)
#   AI_NOFLAG   idleフラグを立てない agent(空白区切り)。他は全員立てる
#   AI_BADCMDS=1 壊れた YAML を置く
#   AI_CMDS     queue/shogun_to_karo.yaml の中身 "cmd_255=in_progress cmd_254=done"(空なら commands: [])。AI_NOCMDFILE=1 ならファイルを作らぬ
#   AI_CMD_EXTRA 各 cmd の status の行の後ろへ足す行(printf %b。例 '  close_when: x\n  waiting_on: y\n')。cmd_403 の新しい欄の試験用
#   AI_TASKS    各 agent の task YAML "ashigaru3=assigned:subtask_x gunshi=done:subtask_y"(未記載は作らぬ)
#   AI_TICKERS  各回、karo の前に busy_guard_tick を回す agent(足軽ごとの停滞 cmd_252 との重なりの試験用)。空白区切り
#   AI_AGENTS   BUSYGUARD_ALLIDLE_AGENTS を上書き(P1 用)
write_driver() {
    cat > "$WORK/driver.sh" <<'EOF'
#!/usr/bin/env bash
export __INBOX_WATCHER_TESTING__=1
export AGENT_ID="${ST_AGENT:-karo}"
export PANE_TARGET=bgt:0.0
export CLI_TYPE=claude
export SCRIPT_DIR="$WORK"
export INBOX="$WORK/queue/inbox/${AGENT_ID}.yaml"
export LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$WORK/flags"
export METRICS_FILE="$WORK/queue/metrics/${AGENT_ID}_selfwatch.yaml"
export BUSYGUARD_STATE_DIR="$WORK/logs/watcher_busy"
export BUSYGUARD_NOTIFY_CMD="${BUSYGUARD_NOTIFY_CMD:-$WORK/notify_copy.sh}"
export BUSYGUARD_RESUME_GAP_SEC=1000000
export NIGHT_QUIET_STATE_FILE="$WORK/wsl-state.txt"
export NIGHT_QUIET_UBUNTU_DISK="$WORK/ext4.vhdx"
export NIGHT_QUIET_DOCKER_DISK="$WORK/docker.vhdx"
export NIGHT_QUIET_ROOT_GB="${NQ_ROOT_GB:-1007}"
export TMUX_TMPDIR="$WORK/tmux"
[ -n "${AI_AGENTS:-}" ] && export BUSYGUARD_ALLIDLE_AGENTS="$AI_AGENTS"
unset TMUX TMUX_PANE
# shellcheck disable=SC1091
source "$WORK/scripts/inbox_watcher.sh"
set -euo pipefail
sleep() { command sleep 0.1; }
CUR_NOW=0
# sched_for <agent> — AI_SCHED から agent の「いま」の値(未記載は 1=idle)
sched_for() {
    local agent="$1" ent e t v="1"
    for ent in ${AI_SCHED:-}; do
        [ "${ent%%=*}" = "$agent" ] || continue
        for e in $(printf '%s' "${ent#*=}" | tr '/' ' '); do
            t="${e%%:*}"; [ "$t" -le "$CUR_NOW" ] && v="${e#*:}"
        done
    done
    printf '%s' "$v"
}
v2cls() { case "$1" in 0) echo working ;; 1) echo idle ;; 2) echo failed ;; 3) echo nopane ;; *) echo undetermined ;; esac; }
if [ "${AI_REALPANE:-0}" != 1 ]; then
    wk_screen_class() { local c; c=$(v2cls "$(sched_for "$AGENT_ID")"); [ "$c" = nopane ] && c=failed; echo "$c"; }
    _ai_peer_screen() { v2cls "$(sched_for "$1")"; }
fi
for a in $ALL_AGENTS_LIST; do
    case " ${AI_NOFLAG:-} " in *" $a "*) rm -f "$IDLE_FLAG_DIR/shogun_idle_$a" ;; *) touch "$IDLE_FLAG_DIR/shogun_idle_$a" ;; esac
done
touch "$IDLE_FLAG_DIR/shogun_idle_shogun" "$IDLE_FLAG_DIR/shogun_idle_ashigaru9"
write_cmds() {
    [ "${AI_NOCMDFILE:-0}" = 1 ] && { rm -f "$WORK/queue/shogun_to_karo.yaml"; return 0; }
    [ "${AI_BADCMDS:-0}" = 1 ] && { printf 'commands: [\n  - id: x\n  :::\n' > "$WORK/queue/shogun_to_karo.yaml"; return 0; }
    if [ -z "${AI_CMDS:-}" ]; then printf 'commands: []\n' > "$WORK/queue/shogun_to_karo.yaml"; return 0; fi
    { echo "commands:"; local ent; for ent in $AI_CMDS; do printf -- '- id: %s\n  timestamp: "2026-11-02T00:00:00"\n  status: %s\n' "${ent%%=*}" "${ent#*=}"; printf '%b' "${AI_CMD_EXTRA:-}"; done; } > "$WORK/queue/shogun_to_karo.yaml"
}
write_tasks() {
    local ent a rest
    for ent in ${AI_TASKS:-}; do
        a="${ent%%=*}"; rest="${ent#*=}"
        printf 'task:\n  task_id: %s\n  status: %s\n' "${rest#*:}" "${rest%%:*}" > "$WORK/queue/tasks/$a.yaml"
    done
}
NEW_CONTEXT_SENT=1
FIRST_UNREAD_SEEN=$((BASE - ${ST_AGE:-0}))
write_cmds
write_tasks
for off in ${AI_OFFSETS:-0}; do
    CUR_NOW=$off
    export INBOX_WATCHER_TEST_NOW=$((BASE + off))
    # 状態の file はいつも書かれたばかり
    [ "${NQ_NOSTATE:-0}" = 1 ] || touch -d "@$INBOX_WATCHER_TEST_NOW" "$NIGHT_QUIET_STATE_FILE"
    for t in ${AI_TICKERS:-}; do
        ( AGENT_ID="$t"; INBOX="$WORK/queue/inbox/$t.yaml"; export AGENT_ID INBOX; busy_guard_tick 0 ) || true
    done
    if [ "${AI_FN:-tick}" = cycle ]; then process_unread timeout; else busy_guard_tick 0; fi
done
echo "DRIVER_DONE"
EOF
}

# ai_run <offsets> [env...] — 状態ファイルと写しを空にして始める(AI_KEEP=1 なら続き)。ログは $WORK/driver.log
ai_run() {
    local offsets="$1"; shift
    local keep="" a
    for a in "$@"; do
        case "$a" in AI_KEEP=*) keep="${a#AI_KEEP=}" ;; esac
    done
    install_watcher "$WATCHER"
    if [ -z "$keep" ]; then
        rm -f -- "$WORK"/logs/watcher_busy/*.state
        : > "$WORK/notify.out"
        for a in $ALL_AGENTS ashigaru9 shogun; do printf 'messages: []\n' > "$WORK/queue/inbox/$a.yaml"; done
    fi
    write_driver
    run env WORK="$WORK" BASE="$BASE" ALL_AGENTS_LIST="$ALL_AGENTS" AI_OFFSETS="$offsets" "$@" bash "$WORK/driver.sh"
    printf '%s\n' "$output" > "$WORK/driver.log"
    [[ "$output" == *"DRIVER_DONE"* ]]
}

# not <cmd...> — cmd が成功したら失敗(bats は途中の `! cmd` を見逃すため)
not() { if "$@"; then return 1; else return 0; fi; }

# steps <from> <step> <to> — from から step 刻みで to まで。to ちょうどの時刻も必ず含める(境界の試験用)
steps() { { seq "$1" "$2" "$3"; echo "$3"; } | sort -un | tr '\n' ' '; }

# 全員待機の知らせ(1段目)の件数 = 家老の inbox の from=inbox_watcher かつ task_id が allidle_ で始まるもの
ai_msgs() {
    local f="$WORK/queue/inbox/${1:-karo}.yaml"
    [ -f "$f" ] || { echo 0; return 0; }
    grep -c "task_id: allidle_" "$f" || true
}
# 全員待機の2段目(ntfy)の件数
ai_notify_count() { grep -c "全員が" "$WORK/notify.out" || true; }
ai_content() {
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import yaml,sys
d=yaml.safe_load(open(sys.argv[1],encoding='utf-8'))
print([m for m in d['messages'] if str(m.get('task_id','')).startswith('allidle_')][0]['content'])
" "$WORK/queue/inbox/karo.yaml"
}

CMD_ACTIVE="cmd_255=in_progress"

# ── 夜の道具 ──

set_flag() { # <name> <value|none>
    local f="$WORK/config/settings.yaml"
    grep -q '^features:' "$f" || printf 'features:\n' >> "$f"
    sed -i "/^  $1:/d" "$f"
    [ "$2" = none ] || sed -i "/^features:/a\\  $1: $2" "$f"
}

gb() { echo $(($1 * 1073741824)); }

night_world() { # [disk GB] [after GB] [docker GB]
    set_flag night_quiet on
    truncate -s "$(gb "${1:-131}")" "$WORK/ext4.vhdx"
    truncate -s "$(gb "${3:-21}")" "$WORK/docker.vhdx"
    printf '126004232192 0 1 74 %s\n' "$(gb "${2:-90}")" > "$WORK/wsl-state.txt"
}

held_file() { echo "$WORK/logs/night_quiet/held.tsv"; }
held_count() { local f; f=$(held_file); [ -f "$f" ] && wc -l < "$f" || echo 0; }
summaries() { grep -c 'task_id: nightquiet' "$WORK/queue/inbox/karo.yaml" || true; }
all_msgs() { cat "$WORK"/queue/inbox/*.yaml | grep -c 'from: inbox_watcher' || true; }

nq() { # run one function of the lib with the test folder as the repo
    run env TZ=Asia/Tokyo NIGHT_QUIET_STATE_FILE="$WORK/wsl-state.txt" NIGHT_QUIET_UBUNTU_DISK="$WORK/ext4.vhdx" \
        NIGHT_QUIET_DOCKER_DISK="$WORK/docker.vhdx" NIGHT_QUIET_ROOT_GB="${NQ_ROOT_GB:-1007}" \
        bash -c '. "$1/lib/night_quiet.sh"; shift; "$@"' _ "$SCRIPT_DIR" "$@"
}

# ── 旗 ──

@test "T-NQ-1: the flag — off, a missing key and an unknown word send the prompt as before; on holds it" {
    local v
    night_world
    for v in off none maybe observe; do
        set_flag night_quiet "$v"
        rm -f -- "$(held_file)"
        ai_run "$(steps 3600 60 4800)" AI_CMDS="$CMD_ACTIVE"
        echo "flag=$v msgs=$(ai_msgs) held=$(held_count)"
        [ "$(ai_msgs)" -eq 1 ]
        [ "$(held_count)" -eq 0 ]
    done
    set_flag night_quiet on
    ai_run "$(steps 3600 60 4800)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_msgs)" -eq 0 ]
    [ "$(held_count)" -eq 1 ]
    grep -q 'allidle' "$(held_file)"
    grep -q 'cmd_255' "$(held_file)"
}

# ── 境 ──

@test "T-NQ-2: the edges — due at 01:59 is sent, due at 02:00 and at 05:59 is held, due at 06:00 is sent" {
    night_world
    ai_run "$(steps 2340 60 3540)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_msgs)" -eq 1 ]; [ "$(held_count)" -eq 0 ]
    rm -f -- "$(held_file)"
    ai_run "$(steps 2400 60 3600)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_msgs)" -eq 0 ]; [ "$(held_count)" -eq 1 ]
    rm -f -- "$(held_file)"
    ai_run "$(steps 16740 60 17940)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_msgs)" -eq 0 ]; [ "$(held_count)" -eq 1 ]
    rm -f -- "$(held_file)"
    ai_run "$(steps 16800 60 18000)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_msgs)" -eq 1 ]; [ "$(held_count)" -eq 0 ]
}

@test "T-NQ-3: across midnight — prompts go out every 30 minutes before 02:00; a window that wraps midnight is read as such" {
    night_world
    # 23:00 (the day before) to 01:55: due at 23:20 and then every 30 minutes, the last one at 01:50
    ai_run "$(steps -7200 300 3300)" AI_CMDS="$CMD_ACTIVE"
    echo "msgs=$(ai_msgs)"
    [ "$(ai_msgs)" -eq 6 ]
    [ "$(held_count)" -eq 0 ]
    local t
    for t in "23:00 0" "23:59 0" "00:00 0" "00:59 0" "01:00 1" "22:59 1" "12:00 1"; do
        nq bash -c '. "$1/lib/night_quiet.sh"; NIGHT_QUIET_FROM=23:00 NIGHT_QUIET_TO=01:00; night_quiet_in_window "$(date -d "2027-01-15 $2" +%s)"' _ "$SCRIPT_DIR" "${t% *}"
        echo "$t -> $status"
        [ "$status" -eq "${t#* }" ]
    done
}

@test "T-NQ-4: a clock that cannot be read is outside the window (the prompt goes out as before)" {
    local v
    for v in "" abc 12x; do
        nq night_quiet_in_window "$v"
        [ "$status" -eq 1 ]
    done
    nq bash -c '. "$1/lib/night_quiet.sh"; date() { return 1; }; night_quiet_in_window "$2"' _ "$SCRIPT_DIR" "$((BASE + 7200))"
    [ "$status" -eq 1 ]
    nq night_quiet_in_window "$((BASE + 7200))"
    [ "$status" -eq 0 ]
}

# ── 走りが起き得ぬ夜は黙らない ──

@test "T-NQ-5: held only when a night run can happen (state file, estimate, / left small, Docker disk)" {
    night_world 131 90
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 0 ]
    # an estimate under 10GB: nothing would be packed
    night_world 131 122
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 1 ]
    # exactly 10GB: packed
    night_world 131 121
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 0 ]
    # / was not grown back: the run grows it whatever the estimate says
    night_world 131 122
    NQ_ROOT_GB=150 nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 0 ]
    # the Docker disk is over its limit
    night_world 131 122 31
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 0 ]
    night_world 131 122 30
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 1 ]
    # three fields: no estimate
    night_world
    printf '126004232192 0 1\n' > "$WORK/wsl-state.txt"
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 1 ]
    # old state file: its writer is not running, the run never sees a quiet camp
    night_world
    touch -d '20 minutes ago' "$WORK/wsl-state.txt"
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 1 ]
    # no state file
    night_world
    mv "$WORK/wsl-state.txt" "$WORK/wsl-state.gone"
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 1 ]
    # the size of the disk cannot be read: not known to be impossible
    night_world
    mv "$WORK/ext4.vhdx" "$WORK/ext4.gone"
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 0 ]
}

@test "T-NQ-6: a night on which nothing can be packed keeps its prompts" {
    night_world 131 122
    ai_run "$(steps 3600 60 4800)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_msgs)" -eq 1 ]
    [ "$(held_count)" -eq 0 ]
    night_world
    ai_run "$(steps 3600 60 4800)" AI_CMDS="$CMD_ACTIVE" NQ_NOSTATE=1
    [ "$(ai_msgs)" -eq 1 ]
}

@test "T-NQ-7: the limits are those of compact-wsl.ps1" {
    local ps="$SCRIPT_DIR/scripts/windows/compact-wsl.ps1"
    . "$SCRIPT_DIR/lib/night_quiet.sh"
    grep -Eq "^\\\$MinReclaimGB +=  *$NIGHT_QUIET_MIN_RECLAIM_GB( |\$)" "$ps"
    grep -Eq "^\\\$RootMinGB +=  *$NIGHT_QUIET_ROOT_MIN_GB( |\$)" "$ps"
    grep -Eq "Name = 'docker'.*LimitGB = $NIGHT_QUIET_DOCKER_LIMIT_GB " "$ps"
}

# ── 出し続ける物 ──

@test "T-NQ-8: a stalled seat is still woken and told at night" {
    night_world
    ai_run "$(steps 3600 60 6000)" AI_CMDS="$CMD_ACTIVE" AI_TASKS="ashigaru3=assigned:subtask_x" AI_TICKERS=ashigaru3
    cat "$WORK/queue/inbox/ashigaru3.yaml"
    grep -q 'from: inbox_watcher' "$WORK/queue/inbox/ashigaru3.yaml"
}

@test "T-NQ-9: idle seats are held at night, seats that cannot be judged are still reported" {
    night_world
    set_flag idle_seats_notify on
    local tasks="ashigaru1=done:a ashigaru2=done:b ashigaru3=done:c ashigaru4=done:d ashigaru5=done:e ashigaru6=done:f ashigaru7=done:g"
    # a working karo: the all-idle clock does not run, the idle-seats notice alone is judged
    ai_run "$(steps 3600 60 9000)" AI_CMDS="$CMD_ACTIVE" AI_TASKS="$tasks" AI_SCHED="karo=0:0"
    [ "$(grep -c 'task_id: idleseats_' "$WORK/queue/inbox/karo.yaml" || true)" -eq 0 ]
    [ "$(grep -c idleseats "$(held_file)")" -eq 1 ]
    rm -f -- "$(held_file)"
    # the idle-seats notice judges every worker seat, seat 7 too
    printf 'task: [\n' > "$WORK/queue/tasks/ashigaru7.yaml"
    ai_run "$(steps 3600 60 9000)" AI_CMDS="$CMD_ACTIVE" AI_TASKS="${tasks% ashigaru7=done:g}" AI_SCHED="karo=0:0"
    [ "$(grep -c 'task_id: idleseats_' "$WORK/queue/inbox/karo.yaml" || true)" -eq 1 ]
}

@test "T-NQ-10: the silence notice keeps its own hours and does not fall in the window" {
    night_world
    set_flag silence_notify_enabled on
    printf 'reports:\n- id: lr-1\n  created_at: "2027-01-14T10:00:00"\n' > "$WORK/queue/lord_reports.yaml"
    ai_run "$(steps 3600 600 17940)" AI_CMDS="$CMD_ACTIVE" AI_SCHED="karo=0:0"
    [ "$(grep -c '殿への報告が出ていません' "$WORK/notify.out" || true)" -eq 0 ]
}

@test "T-NQ-16: a prompt written before 02:00 and left unread does not go to the phone inside the window" {
    night_world
    ai_run "$(steps 1800 60 7200)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_msgs)" -eq 1 ]
    [ ! -s "$WORK/notify.out" ]
    set_flag night_quiet off
    ai_run "$(steps 1800 60 7200)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_notify_count)" -ge 1 ]
}

# ── 黙った分 ──

@test "T-NQ-11: after 06:00 one message carries what was held, and no second prompt comes with it" {
    night_world
    ai_run "$(steps 3600 60 17940)" AI_CMDS="$CMD_ACTIVE"
    [ "$(all_msgs)" -eq 0 ]
    night_quiet_lines=$(held_count)
    [ "$night_quiet_lines" -ge 1 ]
    ai_run "$(steps 17940 60 19200)" AI_CMDS="$CMD_ACTIVE" AI_KEEP=1
    cat "$WORK/queue/inbox/karo.yaml"
    [ "$(summaries)" -eq 1 ]
    [ "$(ai_msgs)" -eq 0 ]
    [ "$(held_count)" -eq 0 ]
    [ -s "$(held_file).sent" ]
    grep -q 'cmd_255' "$WORK/queue/inbox/karo.yaml"
}

@test "T-NQ-12: held lines survive a failed send and go out on a later cycle; with the flag turned off they go out at once" {
    night_world
    mkdir -p "$WORK/logs/night_quiet"
    printf '%s\tletter\t片づけの便り `x` "y"\n' "$((BASE + 7200))" > "$(held_file)"
    mv "$WORK/scripts/inbox_write.sh" "$WORK/scripts/inbox_write.real"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/scripts/inbox_write.sh"
    ai_run "18000 18060" AI_CMDS=""
    [ -s "$(held_file).sending" ]
    grep -q 'summary-FAIL' "$WORK/driver.log"
    cp "$WORK/scripts/inbox_write.real" "$WORK/scripts/inbox_write.sh"
    ai_run "18600" AI_CMDS="" AI_KEEP=1
    [ "$(summaries)" -eq 1 ]
    grep -q '片づけの便り x y' "$WORK/queue/inbox/karo.yaml"
    [ ! -s "$(held_file).sending" ]
    # in the window with the flag turned off
    printf '%s\tletter\tもう 1 件\n' "$((BASE + 7200))" > "$(held_file)"
    set_flag night_quiet off
    ai_run "7200" AI_CMDS="" AI_KEEP=1
    [ "$(summaries)" -eq 2 ]
}

# ── 通し ──

@test "T-NQ-13: from 02:00 to 03:00 with every seat idle and a command in progress nothing is written to any inbox or phone" {
    night_world
    ai_run "$(steps 3600 60 7200)" AI_CMDS="$CMD_ACTIVE"
    echo "msgs=$(all_msgs) notify=$(wc -l < "$WORK/notify.out") held=$(held_count)"
    [ "$(all_msgs)" -eq 0 ]
    [ ! -s "$WORK/notify.out" ]
    [ "$(grep -l 'read: false' "$WORK"/queue/inbox/*.yaml | wc -l)" -eq 0 ]
    [ "$(held_count)" -eq 1 ]
    # the same hour with the flag off: the prompt is written and left unread
    set_flag night_quiet off
    ai_run "$(steps 3600 60 7200)" AI_CMDS="$CMD_ACTIVE"
    [ "$(all_msgs)" -ge 1 ]
}

# ── 片づけの便り ──

@test "T-NQ-14: night_hold.sh writes the letter down; when it cannot, it sends it at once" {
    mkdir -p "$WORK/logs"
    run env NIGHT_HOLD_ROOT="$WORK" bash "$SCRIPT_DIR/scripts/night_hold.sh" "片づけが途中"
    [ "$status" -eq 0 ]
    grep -q 'letter.*片づけが途中' "$(held_file)"
    printf 'messages: []\n' > "$WORK/queue/inbox/karo.yaml"
    run env NIGHT_HOLD_ROOT="$WORK" NIGHT_QUIET_HELD_FILE="/proc/nowhere/held.tsv" bash "$SCRIPT_DIR/scripts/night_hold.sh" "すぐ送る"
    [ "$status" -eq 0 ]
    grep -q 'すぐ送る' "$WORK/queue/inbox/karo.yaml"
}

@test "T-NQ-15: the cleanup of the night run hands the tools night_hold.sh only inside the window with the flag on" {
    mkdir -p "$WORK/logs"
    cp "$SCRIPT_DIR/scripts/night_hold.sh" "$WORK/scripts/"
    printf '#!/usr/bin/env bash\nprintf "send=%%s\\n" "${WORK_GC_SEND:-default}" > "%s/seen"\n' "$WORK" > "$WORK/scripts/work_gc_boot.sh"
    night_world
    local now
    for now in "7200 on" "20000 off"; do
        printf '126004232192 0 1 74 %s\n' "$(gb 90)" > "$WORK/wsl-state.txt"
        touch -d "@$((BASE + ${now% *}))" "$WORK/wsl-state.txt"
        run env TZ=Asia/Tokyo WSL_CLEANUP_ROOT="$WORK" WSL_CLEANUP_NOW="$((BASE + ${now% *}))" NIGHT_QUIET_ROOT_GB=1007 \
            NIGHT_QUIET_STATE_FILE="$WORK/wsl-state.txt" NIGHT_QUIET_UBUNTU_DISK="$WORK/ext4.vhdx" \
            NIGHT_QUIET_DOCKER_DISK="$WORK/docker.vhdx" bash "$SCRIPT_DIR/scripts/wsl_cleanup.sh"
        cat "$WORK/seen"
        if [ "${now#* }" = on ]; then grep -q "send=$WORK/scripts/night_hold.sh" "$WORK/seen"; else grep -q 'send=default' "$WORK/seen"; fi
    done
    [ -x "$SCRIPT_DIR/scripts/night_hold.sh" ]
}

# ── 守りを外すと赤になる足し (cmd_541) ──

@test "T-NQ-17: night_hold.sh sends at once when the line cannot be appended (the folder can be made)" {
    mkdir -p "$(held_file)"     # a folder sits where the file should be: the parent is made, the append fails
    printf 'messages: []\n' > "$WORK/queue/inbox/karo.yaml"
    run env NIGHT_HOLD_ROOT="$WORK" bash "$SCRIPT_DIR/scripts/night_hold.sh" "書けぬ時は送る"
    [ "$status" -eq 0 ]
    grep -q '書けぬ時は送る' "$WORK/queue/inbox/karo.yaml"
}

@test "T-NQ-18: only the coordinator watcher sends what was held" {
    night_world
    mkdir -p "$WORK/logs/night_quiet"
    printf '%s\tletter\t片づけの便り\n' "$((BASE + 7200))" > "$(held_file)"
    ai_run "18000 18060" ST_AGENT=ashigaru3 AI_CMDS=""
    [ "$(summaries)" -eq 0 ]
    [ "$(held_count)" -eq 1 ]
    [ ! -e "$(held_file).sending" ]
    ai_run "18000" AI_CMDS="" AI_KEEP=1
    [ "$(summaries)" -eq 1 ]
}

@test "T-NQ-19: lines that could not be sent go out together with the lines written after them" {
    night_world
    mkdir -p "$WORK/logs/night_quiet"
    printf '%s\tletter\t先の便り\n' "$((BASE + 7200))" > "$(held_file)"
    mv "$WORK/scripts/inbox_write.sh" "$WORK/scripts/inbox_write.real"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/scripts/inbox_write.sh"
    ai_run "18000" AI_CMDS=""
    grep -q '先の便り' "$(held_file).sending"
    cp "$WORK/scripts/inbox_write.real" "$WORK/scripts/inbox_write.sh"
    printf '%s\tletter\t後の便り\n' "$((BASE + 7300))" > "$(held_file)"
    ai_run "18600" AI_CMDS="" AI_KEEP=1
    [ "$(summaries)" -eq 1 ]
    grep -q '先の便り' "$WORK/queue/inbox/karo.yaml"
    grep -q '後の便り' "$WORK/queue/inbox/karo.yaml"
}

@test "T-NQ-20: each of the four cleanup tools gets night_hold.sh under the name that tool reads" {
    mkdir -p "$WORK/logs"
    cp "$SCRIPT_DIR/scripts/night_hold.sh" "$WORK/scripts/"
    printf '%s\n' '#!/usr/bin/env bash' \
        'for v in WORK_GC_SEND DOCKER_GC_KARO FINISHED_COPIES_SEND KEPT_COPIES_SEND; do' \
        '    printf "%s=%s\n" "$v" "${!v:-default}"' \
        'done > "$(dirname "${BASH_SOURCE[0]}")/../seen"' > "$WORK/scripts/work_gc_boot.sh"
    night_world
    touch -d "@$((BASE + 7200))" "$WORK/wsl-state.txt"
    run env -u WORK_GC_SEND -u DOCKER_GC_KARO -u FINISHED_COPIES_SEND -u KEPT_COPIES_SEND \
        TZ=Asia/Tokyo WSL_CLEANUP_ROOT="$WORK" WSL_CLEANUP_NOW="$((BASE + 7200))" NIGHT_QUIET_ROOT_GB=1007 \
        NIGHT_QUIET_STATE_FILE="$WORK/wsl-state.txt" NIGHT_QUIET_UBUNTU_DISK="$WORK/ext4.vhdx" \
        NIGHT_QUIET_DOCKER_DISK="$WORK/docker.vhdx" bash "$SCRIPT_DIR/scripts/wsl_cleanup.sh"
    cat "$WORK/seen"
    local v
    for v in WORK_GC_SEND DOCKER_GC_KARO FINISHED_COPIES_SEND KEPT_COPIES_SEND; do
        grep -Fxq "$v=$WORK/scripts/night_hold.sh" "$WORK/seen"
    done
    # the tools read these names
    grep -Fq '"$WORK_GC_SEND" "$text"' "$SCRIPT_DIR/scripts/work_gc_boot.sh"
    grep -Fq 'os.environ.get("DOCKER_GC_KARO")' "$SCRIPT_DIR/scripts/docker_gc.py"
    grep -Fq "os.environ.get('FINISHED_COPIES_SEND')" "$SCRIPT_DIR/scripts/finished_copies.py"
    grep -Fq "os.environ.get('KEPT_COPIES_SEND')" "$SCRIPT_DIR/scripts/kept_copies.py"
}

@test "T-NQ-21: the idle-seats notice does not come right behind the message with what was held" {
    night_world
    set_flag idle_seats_notify on
    local tasks="ashigaru1=done:a ashigaru2=done:b ashigaru3=done:c ashigaru4=done:d ashigaru5=done:e ashigaru6=done:f ashigaru7=done:g"
    ai_run "$(steps 3600 60 9000)" AI_CMDS="$CMD_ACTIVE" AI_TASKS="$tasks" AI_SCHED="karo=0:0"
    [ "$(grep -c idleseats "$(held_file)")" -eq 1 ]
    ai_run "$(steps 18000 60 18600)" AI_CMDS="$CMD_ACTIVE" AI_TASKS="$tasks" AI_SCHED="karo=0:0" AI_KEEP=1
    [ "$(summaries)" -eq 1 ]
    [ "$(grep -c 'task_id: idleseats_' "$WORK/queue/inbox/karo.yaml" || true)" -eq 0 ]
    # it is not switched off: after its repeat gap it comes again
    ai_run "$(steps 18660 60 25200)" AI_CMDS="$CMD_ACTIVE" AI_TASKS="$tasks" AI_SCHED="karo=0:0" AI_KEEP=1
    [ "$(grep -c 'task_id: idleseats_' "$WORK/queue/inbox/karo.yaml" || true)" -ge 1 ]
}

@test "T-NQ-22: the disks are compared in 0.1GB steps, rounded as the packing tool rounds them" {
    size_100() { truncate -s "$(($2 * 1073741824 / 100))" "$1"; }    # <file> <hundredths of GB>
    state_after() { printf '126004232192 0 1 74 %s\n' "$(($1 * 1073741824 / 100))" > "$WORK/wsl-state.txt"; }
    # the Docker disk: 30.04 reads as 30.0 (not over the limit), 30.06 as 30.1 (over)
    night_world 131 122
    size_100 "$WORK/docker.vhdx" 3004
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 1 ]
    size_100 "$WORK/docker.vhdx" 3006
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 0 ]
    # the gain: 9.96 reads as 10.0, 9.94 as 9.9
    night_world
    state_after "$((13100 - 996))"
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 0 ]
    state_after "$((13100 - 994))"
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 1 ]
    # the size is rounded before the gain: 131.04 reads as 131.0, and 131.0 - 121.08 is 9.9
    size_100 "$WORK/ext4.vhdx" 13104
    state_after 12108
    nq night_quiet_run_possible "$(date +%s)"; [ "$status" -eq 1 ]
}

@test "T-NQ-23: a Windows side that never answers is read as unreadable, within NIGHT_QUIET_IO_SEC" {
    local t0 name hs="$BATS_TEST_TMPDIR/hang"
    mkdir -p "$hs"
    night_world 131 90
    . "$SCRIPT_DIR/lib/night_quiet.sh"
    # "<file whose stat hangs> <status of run_possible>": no state file = 1, no size of the Ubuntu disk = 0
    for name in "wsl-state.txt 1" "ext4.vhdx 0"; do
        rm -f -- "$hs/hung"
        # a stub that ignores TERM, like a process stuck in a read
        printf '#!/bin/sh\ncase "$*" in *%s) ;; *) exec %s "$@" ;; esac\nexec 3>&-\ntrap "" TERM\n: > "%s/hung"\nexec sleep 8\n' \
            "${name% *}" "$(command -v stat)" "$hs" > "$hs/stat"
        chmod +x "$hs/stat"
        t0=$SECONDS
        PATH="$hs:$PATH" nq night_quiet_run_possible "$(date +%s)"
        echo "$name -> $status after $((SECONDS - t0))s"
        [ "$status" -eq "${name#* }" ]
        [ $((SECONDS - t0)) -le $((NIGHT_QUIET_IO_SEC + 2)) ]
        [ -e "$hs/hung" ]
    done
}
