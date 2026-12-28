#!/usr/bin/env bats
# test_night_stop_watch.bats — cmd_541: the watcher's side of features.night_stop (lib/night_stop.sh)
# The coordinator watcher judges tonight, records why the camp was not quiet, tells karo what was stopped, delivers
# held messages and counts nights; the shogun pane is not woken; a done seat gets no recovery message.
# The harness is the one of test_night_quiet.bats (own tmux server, injected clock, ntfy to a copy).
# The clock: 0 = 2027-01-15 01:00 (02:00=3600 03:00=7200 05:00=14400 05:15=15300 06:00=18000).

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
# 試験の対象。WATCHER_UNDER_TEST で別名の版(差し替え前の .new 等)に当てられる(既定は本番の路)
WATCHER="${WATCHER_UNDER_TEST:-$SCRIPT_DIR/scripts/inbox_watcher.sh}"
# 時刻は JST の 2027-01-15 01:00 を 0 とする(01:59=3540・02:00=3600・05:59=17940・06:00=18000)
export TZ=Asia/Tokyo
BASE=$(date -d '2027-01-15 01:00' +%s)
ALL_AGENTS="karo gunshi ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7"

setup() {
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
export NS_TOOL="$WORK/tool/compact-wsl.ps1" NS_STATE_FILE="$WORK/wsl-state.txt" NS_DISK="$WORK/ext4.vhdx" \
    NS_COMPACT_LOG="$WORK/compact.log" NS_C_DRIVE="$WORK"
unset NS_DIR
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
if [ -n "${NS_EVAL:-}" ]; then eval "$NS_EVAL"; echo "DRIVER_DONE"; exit 0; fi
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

# ── 道具 (night stop) ──

stop_world() { # <flag>
    night_world 131 90
    set_flag night_quiet off
    set_flag night_stop "$1"
    mkdir -p "$WORK/tool" "$WORK/logs/night_stop"
    rmdir "$WORK/logs/night_stop"
    cp "$SCRIPT_DIR/scripts/windows/compact-wsl.ps1" "$WORK/tool/compact-wsl.ps1"
    cp "$SCRIPT_DIR/scripts/lord_reports.sh" "$WORK/scripts/lord_reports.sh"
    cat > "$WORK/scripts/wsl_state.sh" <<'EOF'
#!/usr/bin/env bash
w="$(cd "$(dirname "$0")/.." && pwd)"
printf '%s\n' "$*" >> "$w/state.calls"
printf 'not quiet: open task\n'
EOF
    : > "$WORK/state.calls"
}

ns_day() { echo "$WORK/logs/night_stop/${1:-2027-01-15}"; }
state_calls() { wc -l < "$WORK/state.calls"; }
result() { printf '%s RESULT %s est=- ubuntu=200.0/- docker=20.0/- cfree=100.0/-\n' "$1" "$2" >> "$WORK/compact.log"; }
release_msgs() { grep -c 'task_id: nightstop' "$WORK/queue/inbox/karo.yaml" || true; }
held_in() { grep -c 'HELD-TEXT' "$WORK/queue/inbox/${1:-ashigaru1}.yaml" || true; }
# one held message and one blocked task, as the two doors keep them
stopped_something() {
    local d
    d=$(ns_day)
    mkdir -p "$d"
    printf 'need\t%s\t1\testimate 41.0\n' "$BASE" > "$d/verdict"
    printf '%s\tashigaru1\tkaro\tinfo\t%s\n' "$((BASE + 3700))" "$(printf 'HELD-TEXT' | base64 -w0)" > "$d/held.tsv"
    printf '%s\tashigaru2\tsubtask_9\t2:00\n' "$((BASE + 3800))" > "$d/blocked.tsv"
}
keep_inboxes() { for a in $ALL_AGENTS ashigaru9 shogun; do printf 'messages: []\n' > "$WORK/queue/inbox/$a.yaml"; done; }
# run a tick or more on the files made by the test (the state of the watcher starts empty)
ns_ticks() { # <offsets> [env...]
    local offsets="$1"; shift
    ai_run "$offsets" AI_KEEP=1 "$@"
}
past_nights() { # three need nights that ended not quiet
    local day d
    for day in 2027-01-13 2027-01-14 2027-01-15; do
        d=$(ns_day "$day"); mkdir -p "$d"
        printf 'need\t%s\t1\testimate 41.0\n' "$(date -d "$day 00:00" +%s)" > "$d/verdict"
        printf '%s\topen task\n%s\topen task\n%s\tunread inbox\n' 1 2 3 > "$d/reasons.tsv"
        result "$day 05:00:30" "skip reason=not-quiet"
    done
}
ledger() { cat "$WORK/queue/lord_reports.yaml" 2>/dev/null; }
ledger_count() { ledger | grep -c 'kind: result' || true; }

# ── off と欄なし ──

@test "T-NSW-1: flag off, a missing key and an unknown word — no record, no state check, no message, the prompt as before" {
    local v
    for v in off none maybe; do
        stop_world "$v"
        rm -rf -- "$WORK/logs/night_stop"
        ai_run "$(steps 3600 600 18600)" AI_CMDS="$CMD_ACTIVE"
        echo "flag=$v msgs=$(ai_msgs) calls=$(state_calls)"
        [ ! -e "$WORK/logs/night_stop" ]
        [ "$(state_calls)" -eq 0 ]
        [ "$(release_msgs)" -eq 0 ]
        [ "$(ledger_count)" -eq 0 ]
        [ "$(ai_msgs)" -ge 1 ]
        not grep -q 'NIGHT-STOP' "$WORK/driver.log"
    done
}

# ── 判じと訳の記録 ──

@test "T-NSW-2: on — tonight is judged by the coordinator watcher; the reasons are kept every 10 minutes from 03:00 to 04:59" {
    stop_world on
    keep_inboxes
    ns_ticks "$(steps 0 300 7140)"
    grep -q '^need' "$(ns_day)/verdict"
    [ "$(state_calls)" -eq 0 ]
    ns_ticks "$(steps 7200 60 9000)"
    [ "$(state_calls)" -eq 4 ]
    grep -q -- '--check' "$WORK/state.calls"
    [ "$(grep -c 'open task' "$(ns_day)/reasons.tsv")" -eq 4 ]
    : > "$WORK/state.calls"
    ns_ticks "$(steps 14400 60 15900)"
    [ "$(state_calls)" -eq 0 ]
}

@test "T-NSW-3: a watcher of another seat does nothing of this" {
    stop_world on
    keep_inboxes
    ns_ticks "$(steps 0 600 9000)" ST_AGENT=ashigaru1
    [ ! -e "$WORK/logs/night_stop" ]
    [ "$(state_calls)" -eq 0 ]
}

# ── 解け ──

@test "T-NSW-4: the RESULT line releases the night — karo is told once, the held message reaches its seat once, with its type" {
    stop_world on
    keep_inboxes
    stopped_something
    ns_ticks "$(steps 3600 300 7200)"
    [ "$(release_msgs)" -eq 0 ]
    [ "$(held_in)" -eq 0 ]
    result "2027-01-15 03:20:00" "ok reason=done"
    ns_ticks "$(steps 8400 60 9600)"
    cat "$WORK/queue/inbox/ashigaru1.yaml"
    [ -e "$(ns_day)/released" ]
    [ "$(release_msgs)" -eq 1 ]
    grep -q 'subtask_9' "$WORK/queue/inbox/karo.yaml"
    [ "$(held_in)" -eq 1 ]
    grep -q 'type: info' "$WORK/queue/inbox/ashigaru1.yaml"
    grep -q 'from: karo' "$WORK/queue/inbox/ashigaru1.yaml"
    ns_ticks "$(steps 9660 60 10200)"
    [ "$(release_msgs)" -eq 1 ]
    [ "$(held_in)" -eq 1 ]
}

@test "T-NSW-5: no RESULT line — nothing goes out at 05:14, everything at 05:15" {
    stop_world on
    keep_inboxes
    stopped_something
    ns_ticks "14400 15240"
    [ "$(release_msgs)" -eq 0 ]
    [ "$(held_in)" -eq 0 ]
    ns_ticks "15300 15360"
    [ "$(release_msgs)" -eq 1 ]
    [ "$(held_in)" -eq 1 ]
}

@test "T-NSW-6: a flag turned off in the middle of the night still gives back what was held" {
    stop_world on
    keep_inboxes
    stopped_something
    set_flag night_stop off
    ns_ticks "7200 7260"
    [ "$(release_msgs)" -eq 1 ]
    [ "$(held_in)" -eq 1 ]
}

@test "T-NSW-7: a send that fails stays and is tried again" {
    stop_world on
    keep_inboxes
    stopped_something
    mv "$WORK/scripts/inbox_write.sh" "$WORK/scripts/inbox_write.real.sh"
    printf '#!/usr/bin/env bash\n[ ! -e "%s/fail_write" ] || exit 1\nexec bash "$(dirname "$0")/inbox_write.real.sh" "$@"\n' "$WORK" > "$WORK/scripts/inbox_write.sh"
    : > "$WORK/fail_write"
    ns_ticks "15300 15330"
    [ "$(release_msgs)" -eq 0 ]
    [ "$(held_in)" -eq 0 ]
    # the words of the claim are on disk: the library gives them only once
    grep -q 'subtask_9' "$WORK/logs/night_stop/karo.pending"
    ns_ticks "15360 15390"
    grep -q 'subtask_9' "$WORK/logs/night_stop/karo.pending"
    rm -f "$WORK/fail_write"
    ns_ticks "$(steps 16200 60 16500)"
    [ "$(release_msgs)" -eq 1 ]
    [ "$(held_in)" -eq 1 ]
    grep -q 'subtask_9' "$WORK/queue/inbox/karo.yaml"
    [ ! -s "$WORK/logs/night_stop/karo.pending" ]
}

# ── 3 晩の知らせ ──

@test "T-NSW-8: three nights — one lord_reports result of three lines for cmd_541 and one phone notice, once" {
    stop_world on
    keep_inboxes
    past_nights
    ns_ticks "$(steps 18000 60 18600)"
    ledger
    [ "$(ledger_count)" -eq 1 ]
    ledger | grep -q 'cmd: cmd_541'
    ledger | grep -q '要る夜に 3 回続けて見送り'
    ledger | grep -q '終わっていない作業が残った'
    [ "$(grep -c '要る夜に 3 回続けて' "$WORK/notify.out")" -eq 1 ]
    [ "$(grep -c . "$WORK/notify.out")" -ge 3 ]
    ns_ticks "$(steps 18660 60 19200)"
    [ "$(ledger_count)" -eq 1 ]
    [ "$(grep -c '要る夜に 3 回続けて' "$WORK/notify.out")" -eq 1 ]
}

@test "T-NSW-9: a ledger that refuses keeps the notice; the phone notice follows the ledger" {
    stop_world on
    keep_inboxes
    past_nights
    mv "$WORK/scripts/lord_reports.sh" "$WORK/scripts/lord_reports.real.sh"
    printf '#!/usr/bin/env bash\n[ ! -e "%s/fail_lr" ] || exit 1\nexec bash "$(dirname "$0")/lord_reports.real.sh" "$@"\n' "$WORK" > "$WORK/scripts/lord_reports.sh"
    : > "$WORK/fail_lr"
    ns_ticks "18000 18030"
    [ "$(ledger_count)" -eq 0 ]
    not grep -q '回続けて' "$WORK/notify.out"
    rm -f "$WORK/fail_lr"
    ns_ticks "$(steps 19000 60 19200)"
    [ "$(ledger_count)" -eq 1 ]
    [ "$(grep -c '要る夜に 3 回続けて' "$WORK/notify.out")" -eq 1 ]
}

@test "T-NSW-10: every wording of the notice passes the format check of lord_reports (three lines, 400 characters)" {
    stop_world on
    keep_inboxes
    ai_run 0 AI_KEEP=1 NS_EVAL='
        for r in "a person typed recently" "a pane wrote output recently" "open task" "unread inbox" \
                 "cmd not yet taken" "load is not low" "containers are running" "docker does not answer" \
                 "hold file" "inbox unreadable" "unknown" "something new"; do
            body=$(_ns_notice_text notquiet 10 "$r")
            [ "$(printf "%s\n" "$body" | wc -l)" -eq 3 ]
            printf "%s\n" "$body" | bash "$SCRIPT_DIR/scripts/lord_reports.sh" append --cmd=cmd_541 --kind=result >/dev/null
        done
        body=$(_ns_notice_text norun 3 "")
        printf "%s\n" "$body" | bash "$SCRIPT_DIR/scripts/lord_reports.sh" append --cmd=cmd_541 --kind=result >/dev/null
        echo APPENDED'
    cat "$WORK/driver.log"
    grep -q APPENDED "$WORK/driver.log"
    [ "$(ledger_count)" -eq 13 ]
}

# ── 黙りの直し ──

@test "T-NSW-11: a released night is not quiet — the prompt goes out; without the release it is held" {
    stop_world on
    set_flag night_quiet on
    ai_run "$(steps 3600 60 4800)" AI_CMDS="$CMD_ACTIVE"
    [ "$(ai_msgs)" -eq 0 ]
    [ "$(held_count)" -eq 1 ]
    rm -rf -- "$WORK/logs/night_stop" "$WORK/logs/night_quiet"
    result "2027-01-15 02:00:10" "skip reason=below-line"
    ai_run "$(steps 3600 60 4800)" AI_CMDS="$CMD_ACTIVE"
    [ -e "$(ns_day)/released" ]
    [ "$(ai_msgs)" -eq 1 ]
    [ "$(held_count)" -eq 0 ]
}

lr_world() { # <flag>
    stop_world "$1"
    keep_inboxes
    sed -i '/^lord_reports:/,/^[a-z_]*:/{/^lord_reports:/d;/^  /d}' "$WORK/config/settings.yaml"
    printf 'lord_reports:\n  wake_enabled: true\n  notify_enabled: true\n  notify_after_minutes: 30\n' >> "$WORK/config/settings.yaml"
    printf '#!/usr/bin/env bash\nprintf "lr_1\\t%s\\n"\n' "$((BASE + 3000))" > "$WORK/pending.sh"
    chmod +x "$WORK/pending.sh"
}
# lord_reports_tick of the shogun watcher at the given offsets; a wake is one WAKE line, the screen is idle
lr_run() { # <offsets>
    ai_run 0 AI_KEEP=1 ST_AGENT=shogun LORD_REPORTS_CMD="$WORK/pending.sh" NS_EVAL='
        _lr_send_wakeup() { echo "WAKE $INBOX_WATCHER_TEST_NOW"; }
        _wk_classify() { WK_CLASS_RESULT=idle; }
        for off in '"$1"'; do
            export INBOX_WATCHER_TEST_NOW=$((BASE + off))
            touch -d "@$INBOX_WATCHER_TEST_NOW" "$NIGHT_QUIET_STATE_FILE"
            lord_reports_tick
        done'
}
wakes() { grep -c '^WAKE' "$WORK/driver.log" || true; }
lr_notices() { grep -c '読まれていません' "$WORK/notify.out" || true; }

@test "T-NSW-12: the shogun pane is not woken while work is stopped; it is after the release, and the 30 minutes count from then" {
    lr_world on
    lr_run "$(steps 3600 600 15000)"
    cat "$WORK/driver.log"
    [ "$(wakes)" -eq 0 ]
    [ "$(lr_notices)" -eq 0 ]
    lr_run "$(echo 15000 15300 15900 16500)"
    cat "$WORK/driver.log"
    [ "$(wakes)" -eq 1 ]
    [ "$(lr_notices)" -eq 0 ]
    lr_run "$(echo 15000 15300 16800)"
    [ "$(lr_notices)" -eq 1 ]
}

@test "T-NSW-13: flag off or observe — the shogun pane is woken at night as before" {
    local v
    for v in off observe none; do
        lr_world "$v"
        rm -rf -- "$WORK/logs/night_stop" "$WORK/logs/watcher_busy"
        : > "$WORK/notify.out"
        lr_run "7200 7260"
        echo "flag=$v wakes=$(wakes)"
        [ "$(wakes)" -eq 1 ]
        [ "$(lr_notices)" -eq 1 ]
    done
}

# ── 済んだ task の席 ──

@test "T-NSW-14: flag on — no recovery message for a done seat; off and no field send it as before" {
    local flag s
    for flag in on off none; do
        stop_world "$flag"
        for s in done cancelled idle assigned; do
            keep_inboxes
            printf 'task:\n  task_id: subtask_x\n  status: %s\n' "$s" > "$WORK/queue/tasks/ashigaru1.yaml"
            ai_run 0 AI_KEEP=1 ST_AGENT=ashigaru1 NS_EVAL='enqueue_recovery_task_assigned'
            echo "flag=$flag status=$s"; cat "$WORK/driver.log"
            if [ "$s" = assigned ] || { [ "$s" = done ] && [ "$flag" != on ]; }; then
                grep -q 'auto-recovery' "$WORK/queue/inbox/ashigaru1.yaml"
            else
                grep -q "SKIP_CANCELLED:$s" "$WORK/driver.log"
                not grep -q 'auto-recovery' "$WORK/queue/inbox/ashigaru1.yaml"
            fi
        done
    done
}
