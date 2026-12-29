#!/usr/bin/env bats
# test_night_flow.bats — cmd_541: features.night_stop and features.night_quiet through one night.
# The two doors (dispatch.sh, inbox_write.sh), the coordinator watcher, the shogun's wake, the cleanup letter,
# the quiet judgment of wsl_state.sh, the release and the two summaries, on one fake clock.
# tmux, docker, curl and `stat -f /` are fakes; no Windows path, no D:, no C:. All under BATS_TEST_TMPDIR.
# Night of 2027-01-15 (JST). A tick is one minute of the night: wsl_state.sh writes, the step of that minute
# runs, then the coordinator watcher takes one look.

setup() {
    export TZ=Asia/Tokyo
    unset TMUX TMUX_PANE NS_DIR NS_NOW
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    R="$BATS_TEST_TMPDIR/root"
    W="$BATS_TEST_TMPDIR/win"
    BIN="$BATS_TEST_TMPDIR/bin"
    D=2027-01-15
    BASE=$(date -d "$D 00:00" +%s)
    export R W D
    mkdir -p "$R/scripts" "$R/lib" "$R/config" "$R/instructions/common" "$R/queue/inbox" "$R/queue/tasks" \
        "$R/queue/metrics" "$R/flags" "$R/screen" "$W/tool" "$W/ext4/sdz" "$BIN"
    local f
    for f in dispatch.sh inbox_write.sh inbox_watcher.sh wsl_state.sh wsl_cleanup.sh night_hold.sh; do
        cp "$REPO/scripts/$f" "$R/scripts/$f"
    done
    cp "$REPO"/lib/*.sh "$REPO"/lib/*.py "$R/lib/"
    cp "$REPO/instructions/common/task_common.txt" "$R/instructions/common/"
    ln -s "$REPO/.venv" "$R/.venv"
    fakes
    world
    flags on on
    local a
    for a in gunshi ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7; do
        printf 'task:\n  task_id: subtask_old_%s\n  status: done\n' "$a" > "$R/queue/tasks/$a.yaml"
    done
    for a in karo shogun gunshi ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7; do
        printf 'messages: []\n' > "$R/queue/inbox/$a.yaml"
    done
    printf 'commands:\n- id: cmd_255\n  status: in_progress\n' > "$R/queue/shogun_to_karo.yaml"
    : > "$R/facts"
    : > "$R/acts.sh"
    write_driver
}

teardown() {
    # nothing may have reached for the network, and docker is only ever asked what runs
    [ ! -e "$BATS_TEST_TMPDIR/curl.calls" ]
    if [ -e "$BATS_TEST_TMPDIR/docker.calls" ]; then
        [ "$(grep -cvx 'ps -q' "$BATS_TEST_TMPDIR/docker.calls")" -eq 0 ]
    fi
}

fakes() {
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/curl.calls"; exit 1\n' "$BATS_TEST_TMPDIR" > "$BIN/curl"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/docker.calls"; exit 1\n' "$BATS_TEST_TMPDIR" > "$BIN/docker"
    cat > "$BIN/tmux" <<EOF
#!/usr/bin/env bash
case "\$1" in
    list-windows) cat "$W/windows" ;;
    list-clients) cat "$W/clients" ;;
    *) echo "\$*" >> "$W/tmux.calls" ;;
esac
EOF
    cat > "$BIN/stat" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "-f -c %S %b %c %d /" ] && { echo "4096 2097152 65536 60000"; exit 0; }
exec /usr/bin/stat "$@"
EOF
    chmod +x "$BIN"/*
    PATH="$BIN:$PATH"
    export PATH
}

# 64 block groups, half of each free: wsl_state.sh expects 8.8GB after the repack
world() {
    local i z="0     0     0     0     0     0     0     0     0     0     0     0     0"
    {
        printf '#group: free  frags first [ 2^0 ... 2^13 ]\n'
        for ((i = 0; i < 64; i++)); do printf '#%-4s : 16384 1     0     [ %s     2     ]\n' "$i" "$z"; done
    } > "$W/ext4/sdz/mb_groups"
    printf 'rootfs / rootfs rw 0 0\n/dev/sdz / ext4 rw 0 0\n' > "$W/mounts"
    echo '0.10 0.20 0.30 1/100 1' > "$W/load"
    echo "$((BASE - 100000))" > "$W/windows"
    echo "$((BASE - 100000))" > "$W/clients"
    disk_gb 200
    truncate -s 21G "$W/docker.vhdx"
    cp "$REPO/scripts/windows/compact-wsl.ps1" "$W/tool/compact-wsl.ps1"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s/notify.out"\n' "$W" > "$W/notify.sh"
    chmod +x "$W/notify.sh"
    : > "$W/notify.out"
    : > "$W/tmux.calls"
    export NS_TOOL="$W/tool/compact-wsl.ps1" NS_STATE_FILE="$W/wsl-state.txt" NS_DISK="$W/ext4.vhdx" \
        NS_COMPACT_LOG="$W/compact.log" NS_C_DRIVE="$W"
    export NIGHT_QUIET_STATE_FILE="$W/wsl-state.txt" NIGHT_QUIET_UBUNTU_DISK="$W/ext4.vhdx" \
        NIGHT_QUIET_DOCKER_DISK="$W/docker.vhdx" NIGHT_QUIET_ROOT_GB=1007
    export WSL_STATE_ROOT="$R" WSL_STATE_FILE="$W/wsl-state.txt" WSL_STATE_MOUNTS="$W/mounts" \
        WSL_STATE_EXT4DIR="$W/ext4" WSL_STATE_LOADAVG="$W/load"
    # the state writer has run before the night
    printf '4294967296 0 %s 5 9427000000\n' "$((BASE - 60))" > "$W/wsl-state.txt"
    touch -d "@$((BASE - 60))" "$W/wsl-state.txt"
}

disk_gb() { rm -f "$W/ext4.vhdx"; truncate -s "${1}G" "$W/ext4.vhdx"; }

flags() { # <night_stop> <night_quiet>
    {
        printf 'features:\n  wsl_state_write: on\n  night_stop: %s\n  night_quiet: %s\n  idle_seats_notify: on\n' "$1" "$2"
        printf 'lord_reports:\n  wake_enabled: true\n  notify_enabled: false\n'
        printf 'cli:\n  default: claude\n  agents:\n'
        local a
        for a in karo gunshi ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7; do
            printf '    %s:\n      type: claude\n' "$a"
        done
    } > "$R/config/settings.yaml"
}

# ── the night ──

write_driver() {
    cat > "$R/driver.sh" <<'EOF'
#!/usr/bin/env bash
# One life of the coordinator watcher. A second run of this file is a camp that was started again.
export __INBOX_WATCHER_TESTING__=1 AGENT_ID=karo PANE_TARGET=bgt:0.0 CLI_TYPE=claude SCRIPT_DIR="$R"
export INBOX="$R/queue/inbox/karo.yaml" LOCKFILE="$R/queue/inbox/karo.yaml.lock" IDLE_FLAG_DIR="$R/flags"
export METRICS_FILE="$R/queue/metrics/karo_selfwatch.yaml" BUSYGUARD_STATE_DIR="$R/logs/watcher_busy"
export BUSYGUARD_NOTIFY_CMD="$W/notify.sh"
# shellcheck disable=SC1091
source "$R/scripts/inbox_watcher.sh"
set -euo pipefail
sleep() { command sleep 0.05; }
screen() { cat "$R/screen/$1" 2>/dev/null || echo idle; }
wk_screen_class() { screen "$AGENT_ID"; }
_ai_peer_screen() { screen "$1"; }
for a in karo shogun gunshi ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7; do
    touch "$IDLE_FLAG_DIR/shogun_idle_$a"
done

# ── what a step can do ──
note() { echo "$*" >> "$R/facts"; }
try() { local key="$1" rc=0; shift; "$@" >> "$R/out" 2>&1 || rc=$?; note "$key rc=$rc"; }
dispatch() { # <seat> <task_id> <est_minutes or ""> [args]
    local seat="$1" id="$2" est="$3"
    shift 3
    {
        printf 'task:\n  task_id: %s\n  parent_cmd: cmd_255\n  status: assigned\n  bloom_level: L2\n' "$id"
        [ -z "$est" ] || printf '  est_minutes: %s\n' "$est"
    } | bash "$R/scripts/dispatch.sh" "$seat" "$@"
}
send() { bash "$R/scripts/inbox_write.sh" "$@"; }
count() { grep -c -- "$2" "$R/queue/inbox/$1.yaml" || true; }
unread() { grep -c 'read: false' "$R/queue/inbox/$1.yaml" || true; }
read_all() { sed -i 's/read: false$/read: true/' "$R/queue/inbox/$1.yaml"; }
texts() { # <seat> <task_id> — the words of the messages with this task_id, on one line
    "$R/.venv/bin/python3" - "$R/queue/inbox/$1.yaml" "$2" <<'PY'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1], encoding='utf-8'))
print(' | '.join(m['content'].replace('\n', ' ') for m in d['messages'] if m.get('task_id') == sys.argv[2]))
PY
}
wakes() { cat "$R/wakes" 2>/dev/null | wc -l; }
working() { echo working > "$R/screen/$1"; rm -f "$IDLE_FLAG_DIR/shogun_idle_$1"; }
finished() { # <seat> — its task is over and its screen waits
    sed -i 's/^\( *status:\) *assigned.*/\1 done/' "$R/queue/tasks/$1.yaml"
    echo idle > "$R/screen/$1"
    touch "$IDLE_FLAG_DIR/shogun_idle_$1"
}
doors() { cat "$R"/queue/tasks/*.yaml "$R"/queue/inbox/{gunshi,ashigaru*}.yaml 2>/dev/null | sha256sum; }
result() { echo "$D $1 RESULT $2 est=- ubuntu=200.0/- docker=20.0/- cfree=100.0/-" >> "$NS_COMPACT_LOG"; }
# the shogun's watcher, one look: WAKE when it types into the shogun pane
shogun_look() {
    printf '#!/usr/bin/env bash\nprintf "lr_1\\t%s\\n"\n' "$((BASE_EPOCH + 5400))" > "$R/pending.sh"
    chmod +x "$R/pending.sh"
    (
        AGENT_ID=shogun
        export LORD_REPORTS_CMD="$R/pending.sh"
        _lr_send_wakeup() { echo WAKE >> "$R/wakes"; }
        _wk_classify() { WK_CLASS_RESULT=idle; }
        lord_reports_tick
    )
}

# shellcheck disable=SC1090
source "$R/acts.sh"
BASE_EPOCH=$(date -d "$D 00:00" +%s)
for t in $TICKS; do
    now=$(date -d "$D $t" +%s)
    export INBOX_WATCHER_TEST_NOW=$now NS_NOW=$now WSL_STATE_NOW=$now
    bash "$R/scripts/wsl_state.sh"
    touch -d "@$now" "$NS_STATE_FILE"
    echo "$t $(cut -d' ' -f2 "$NS_STATE_FILE")" >> "$R/quiet.log"
    fn="act_${t/:/}"
    if declare -F "$fn" > /dev/null; then "$fn"; fi
    busy_guard_tick 0
done
echo DRIVER_DONE
EOF
}

# every <from HH:MM> <to HH:MM> <minutes> — the ticks, both ends included
every() {
    local t end
    t=$(date -d "$D $1" +%s)
    end=$(date -d "$D $2" +%s)
    while [ "$t" -lt "$end" ]; do
        date -d "@$t" +%H:%M
        t=$((t + $3 * 60))
    done
    echo "$2"
}

night() { # <HH:MM...> — one life of the watcher over these minutes
    run env TICKS="$*" bash "$R/driver.sh"
    printf '%s\n' "$output" > "$R/driver.log"
    if [[ "$output" != *DRIVER_DONE* ]]; then
        tail -n 30 "$R/driver.log"
        return 1
    fi
}

not() { if "$@"; then return 1; else return 0; fi; }
# fact <whole line>
fact() {
    grep -Fxq -- "$1" "$R/facts" || { echo "no fact: $1"; cat "$R/facts"; return 1; }
}
night_dir() { echo "$R/logs/night_stop/$D"; }
# the quiet_since values and the number of ticks seen between two times
quiet_since_of() { awk -v a="$1" -v b="$2" '$1 >= a && $1 <= b { print $2 }' "$R/quiet.log" | sort -u; }
ticks_of() { awk -v a="$1" -v b="$2" '$1 >= a && $1 <= b' "$R/quiet.log" | wc -l; }

# ── a night on which the disks need packing, both flags on ──

# 1:50 a running task, 2:00 work that is stopped, 2:08 its report, 2:30 cleanup letter and a report for the shogun
need_night_acts() {
    cat >> "$R/acts.sh" <<'EOF'
act_0150() {
    note "verdict $(cut -f1 "$R/logs/night_stop/$D/verdict")"
    try d150_est10 dispatch ashigaru1 subtask_run 10
    try d150_est11 dispatch ashigaru2 subtask_long 11
    try d150_noest dispatch ashigaru3 subtask_noest ""
    note "a1_got $(count ashigaru1 'type: task_assigned')"
    read_all ashigaru1
    working ashigaru1
}
act_0200() {
    local before
    read_all karo
    before=$(doors)
    try d200 dispatch ashigaru4 subtask_late 1
    try m_info send ashigaru1 HELD-A1 info karo --task_id=subtask_run
    try m_gunshi send gunshi HELD-GUNSHI task_assigned karo --task_id=subtask_qc
    try m_clear send ashigaru5 go clear_command karo
    note "doors_unchanged $([ "$(doors)" = "$before" ] && echo yes || echo no)"
}
act_0208() {
    finished ashigaru1
    try rep_a1 send gunshi REPORT-A1 report_received ashigaru1 --task_id=subtask_run
    note "gunshi_got $(count gunshi REPORT-A1)"
    read_all gunshi
    try rep_gunshi send karo VERDICT report_received gunshi --task_id=subtask_run --qc_result=pass
    note "karo_got $(count karo VERDICT)"
    read_all karo
}
act_0230() {
    printf '#!/usr/bin/env bash\nif [ -n "${WORK_GC_SEND:-}" ]; then exec "$WORK_GC_SEND" CLEANUP-LETTER; fi\nexec bash "%s/scripts/inbox_write.sh" karo CLEANUP-LETTER info work_gc\n' "$R" > "$R/scripts/work_gc_boot.sh"
    try cleanup env WSL_CLEANUP_ROOT="$R" WSL_CLEANUP_NOW="$NS_NOW" bash "$R/scripts/wsl_cleanup.sh"
    shogun_look
}
EOF
}

@test "T-NF-1: a need night — 1:50 goes out, 2:00 stops, the report passes, prompts and the letter are held, the camp stays quiet, the release gives back each thing once" {
    need_night_acts
    cat >> "$R/acts.sh" <<'EOF'
act_0318() {
    note "karo_from_watcher_0318 $(count karo 'from: inbox_watcher')"
    note "karo_unread_0318 $(unread karo)"
    note "held_0318 a1=$(count ashigaru1 HELD-A1) gunshi=$(count gunshi HELD-GUNSHI)"
    note "kinds_0318 $(cut -f2 "$R/logs/night_quiet/held.tsv" | sort -u | tr '\n' ' ')"
    note "wakes_0318 $(wakes)"
    note "notify_0318 $(wc -l < "$W/notify.out")"
}
act_0320() { result 03:20:00 "ok reason=done"; }
act_0322() {
    note "after nightstop=$(count karo 'task_id: nightstop') nightquiet=$(count karo 'task_id: nightquiet')"
    note "held_after a1=$(count ashigaru1 HELD-A1) gunshi=$(count gunshi HELD-GUNSHI) a5=$(count ashigaru5 clear_command)"
    texts karo nightstop > "$R/nightstop.txt"
    texts karo nightquiet > "$R/nightquiet.txt"
    try d_after dispatch ashigaru4 subtask_late ""
    read_all karo
    shogun_look
    note "wakes_0322 $(wakes)"
}
act_0610() {
    note "end nightstop=$(count karo 'task_id: nightstop') nightquiet=$(count karo 'task_id: nightquiet')"
    note "held_end a1=$(count ashigaru1 HELD-A1) gunshi=$(count gunshi HELD-GUNSHI)"
}
EOF
    night 00:00 $(every 01:46 03:30 2) $(every 03:32 06:10 10)

    fact "verdict need"
    # 1:50: design 2-3 — only a task that ends by 2:00 goes out
    fact "d150_est10 rc=0"
    fact "d150_est11 rc=4"
    fact "d150_noest rc=4"
    fact "a1_got 1"
    # 2:00: both doors stop, nothing on disk changes
    fact "d200 rc=4"
    fact "m_info rc=5"
    fact "m_gunshi rc=5"
    fact "m_clear rc=5"
    fact "doors_unchanged yes"
    # the report of the running task and the verdict pass
    fact "rep_a1 rc=0"
    fact "gunshi_got 1"
    fact "rep_gunshi rc=0"
    fact "karo_got 1"
    # held without waking anybody: the all-idle prompt, the idle seats and the cleanup letter
    fact "cleanup rc=1"   # the docker and tmp tools are not in this root: recorded as missing, the work tool ran
    grep -q 'work ok' "$R/out"
    fact "karo_from_watcher_0318 0"
    fact "karo_unread_0318 0"
    fact "held_0318 a1=0 gunshi=0"
    fact "kinds_0318 allidle idleseats letter "
    fact "wakes_0318 0"
    fact "notify_0318 0"
    not grep -q 'send-keys' "$W/tmux.calls"
    # 30 minutes of quiet without a break
    local since
    since=$(quiet_since_of 02:12 03:18)
    echo "quiet_since over 02:12-03:18: $since"
    [ "$(wc -w <<< "$since")" -eq 1 ]
    [ "$since" -gt 0 ]
    [ "$(ticks_of 02:12 03:18)" -eq 34 ]
    [ "$(($(date -d "$D 03:18" +%s) - since))" -ge 1800 ]
    # released by the RESULT line: each thing once, the refused one is named and not delivered
    fact "after nightstop=1 nightquiet=1"
    fact "held_after a1=1 gunshi=1 a5=0"
    fact "d_after rc=0"
    fact "end nightstop=1 nightquiet=1"
    fact "held_end a1=1 gunshi=1"
    cat "$R/nightstop.txt" "$R/nightquiet.txt"
    local w
    for w in 'ashigaru2 subtask_long' 'ashigaru3 subtask_noest' 'ashigaru4 subtask_late' 'ashigaru5 clear_command' '控えた便り 2 件'; do
        grep -Fq -- "$w" "$R/nightstop.txt"
    done
    for w in '全員待機' '足軽の空き' 'CLEANUP-LETTER'; do grep -Fq -- "$w" "$R/nightquiet.txt"; done
    fact "wakes_0322 1"
}

@test "T-NF-2: a need night without a RESULT line — nothing moves at 5:14; at 5:15 the stopped things come out, after 6:00 the held prompts" {
    cat >> "$R/acts.sh" <<'EOF'
act_0200() {
    try d200 dispatch ashigaru4 subtask_late ""
    try m_info send ashigaru1 HELD-A1 info karo
}
look() { note "$1 nightstop=$(count karo 'task_id: nightstop') nightquiet=$(count karo 'task_id: nightquiet') a1=$(count ashigaru1 HELD-A1)"; }
act_0514() { look t0514; try d0514 dispatch ashigaru4 subtask_late ""; }
act_0516() { try d0516 dispatch ashigaru4 subtask_late ""; finished ashigaru4; }
act_0518() { look t0518; read_all karo; }
act_0558() { look t0558; }
act_0602() { look t0602; texts karo nightquiet > "$R/nightquiet.txt"; read_all karo; }
act_0620() { look t0620; }
EOF
    night 00:00 $(every 01:56 02:30 2) $(every 02:40 05:00 10) $(every 05:02 05:20 2) $(every 05:30 05:50 10) $(every 05:58 06:04 2) 06:20

    fact "d200 rc=4"
    fact "m_info rc=5"
    fact "t0514 nightstop=0 nightquiet=0 a1=0"
    fact "d0514 rc=4"
    fact "t0518 nightstop=1 nightquiet=0 a1=1"
    fact "d0516 rc=0"
    fact "t0558 nightstop=1 nightquiet=0 a1=1"
    fact "t0602 nightstop=1 nightquiet=1 a1=1"
    fact "t0620 nightstop=1 nightquiet=1 a1=1"
    grep -Fq '全員待機' "$R/nightquiet.txt"
}

# ── the camp is started again in the middle of the night ──

@test "T-NF-3: a camp started again keeps the stop and the held things; started again after the packing it gives them out once" {
    cat >> "$R/acts.sh" <<'EOF'
act_0200() { try m_first send ashigaru1 HELD-FIRST info karo; try d_first dispatch ashigaru4 subtask_late ""; }
act_0244() {
    try d_again dispatch ashigaru4 subtask_late ""
    try m_again send ashigaru2 HELD-AGAIN info karo
    note "again nightstop=$(count karo 'task_id: nightstop') a1=$(count ashigaru1 HELD-FIRST)"
}
look() { note "$1 nightstop=$(count karo 'task_id: nightstop') nightquiet=$(count karo 'task_id: nightquiet') a1=$(count ashigaru1 HELD-FIRST) a2=$(count ashigaru2 HELD-AGAIN)"; }
act_0350() { look up; read_all karo; }
act_0420() { look up2; }
EOF
    night 00:00 $(every 01:46 02:40 2)
    local verdict
    verdict=$(cat "$(night_dir)/verdict")
    [ "$(cut -f2 "$R/logs/night_quiet/held.tsv" | grep -c allidle)" -eq 1 ]

    # down and up again before the packing: the memory of the watcher and the idle flags are gone
    rm -rf -- "$R/logs/watcher_busy" "$R/flags"
    mkdir -p "$R/flags"
    night $(every 02:42 03:00 2)
    fact "d_again rc=4"
    fact "m_again rc=5"
    fact "again nightstop=0 a1=0"
    [ "$(cat "$(night_dir)/verdict")" = "$verdict" ]

    # the tool stops WSL, packs, writes its line and files; then the camp comes up
    printf '%s 03:20:00 RESULT ok reason=done est=-\n' "$D" >> "$W/compact.log"
    printf 'x\n' > "$W/tool/last-wsl.txt"
    printf 'x\n' > "$W/tool/last-stop.txt"
    touch -d "@$((BASE + 12000))" "$W/tool/last-wsl.txt" "$W/tool/last-stop.txt"
    disk_gb 12
    rm -rf -- "$R/logs/watcher_busy" "$R/flags"
    mkdir -p "$R/flags"
    night $(every 03:46 03:54 2)
    fact "up nightstop=1 nightquiet=1 a1=1 a2=1"

    rm -rf -- "$R/logs/watcher_busy"
    night $(every 04:16 04:24 2)
    fact "up2 nightstop=1 nightquiet=1 a1=1 a2=1"
}

# ── what the owner and the shogun send in the night ──

@test "T-NF-4: orders of the owner and the shogun are never stopped; work for them needs --urgent=lord" {
    cat >> "$R/acts.sh" <<'EOF'
act_0210() {
    try from_lord send shogun LORD-ORDER ntfy_received lord
    try from_shogun send karo "cmd_256 を下ろす" cmd_new shogun
    printf -- '- id: cmd_256\n  status: pending\n' >> "$R/queue/shogun_to_karo.yaml"
    note "check $(bash "$R/scripts/wsl_state.sh" --check | tr '\n' ';')"
    read_all shogun
    read_all karo
    sed -i 's/status: pending/status: in_progress/' "$R/queue/shogun_to_karo.yaml"
    local lid
    lid=$(sed -n 's/^  id: \(msg_[A-Za-z0-9_]*\)$/\1/p' "$R/queue/inbox/shogun.yaml" | head -n 1)
    [ -n "$lid" ] || lid=$(sed -n 's/^- id: \(msg_[A-Za-z0-9_]*\)$/\1/p' "$R/queue/inbox/shogun.yaml" | head -n 1)
    note "lid_found $([ -n "$lid" ] && echo yes || echo no)"
    try plain dispatch ashigaru1 subtask_lord ""
    try made_up dispatch ashigaru1 subtask_lord "" --urgent=lord:msg_made_up
    try by_id dispatch ashigaru1 subtask_lord "" "--urgent=lord:$lid"
    note "a1_got $(count ashigaru1 'type: task_assigned')"
    read_all ashigaru1
    finished ashigaru1
}
act_0518() { texts karo nightstop > "$R/nightstop.txt"; }
EOF
    night 00:00 $(every 02:00 02:20 2) $(every 05:14 05:20 2)

    fact "from_lord rc=0"
    fact "from_shogun rc=0"
    grep -q 'check .*cmd not yet taken' "$R/facts"
    grep -q 'check .*unread inbox' "$R/facts"
    fact "lid_found yes"
    fact "plain rc=4"
    fact "made_up rc=4"
    fact "by_id rc=0"
    fact "a1_got 1"
    cat "$R/nightstop.txt"
    grep -Fq '急ぎで通した物: ashigaru1 subtask_lord' "$R/nightstop.txt"
}

# ── other nights ──

# 2:10 one of each; how karo's inbox and the quiet look later
other_night_acts() {
    cat >> "$R/acts.sh" <<'EOF'
act_0210() {
    try d210 dispatch ashigaru1 subtask_x ""
    try m210 send ashigaru2 TEXT-210 info karo
    note "a2_got $(count ashigaru2 TEXT-210)"
    read_all ashigaru1
    read_all ashigaru2
    finished ashigaru1
}
act_0230() {
    printf '#!/usr/bin/env bash\nif [ -n "${WORK_GC_SEND:-}" ]; then exec "$WORK_GC_SEND" CLEANUP-LETTER; fi\nexec bash "%s/scripts/inbox_write.sh" karo CLEANUP-LETTER info work_gc\n' "$R" > "$R/scripts/work_gc_boot.sh"
    try cleanup env WSL_CLEANUP_ROOT="$R" WSL_CLEANUP_NOW="$NS_NOW" bash "$R/scripts/wsl_cleanup.sh"
}
act_0300() {
    note "karo_from_watcher $(count karo 'from: inbox_watcher')"
    note "karo_letter $(count karo CLEANUP-LETTER)"
    note "quiet_0300 $(tail -n 1 "$R/quiet.log" | cut -d' ' -f2)"
}
EOF
}
other_night() { night 00:00 $(every 01:46 02:30 2) $(every 02:40 03:00 10); }
held_lines() { cat "$R/logs/night_quiet/held.tsv" 2>/dev/null | wc -l; }

@test "T-NF-5: a night with nothing to pack — nothing is stopped and nothing is held" {
    disk_gb 12
    other_night_acts
    other_night
    [[ "$(cut -f1,4 "$(night_dir)/verdict")" == noneed*below-line* ]]
    fact "d210 rc=0"
    fact "m210 rc=0"
    fact "a2_got 1"
    grep -q '^karo_from_watcher [1-9]' "$R/facts"
    fact "karo_letter 1"
    [ "$(held_lines)" -eq 0 ]
    [ ! -e "$(night_dir)/blocked.tsv" ]
    [ ! -e "$(night_dir)/held.tsv" ]
}

@test "T-NF-6: night_stop observe — it records what it would have stopped and stops nothing" {
    flags observe off
    other_night_acts
    other_night
    fact "d210 rc=0"
    fact "m210 rc=0"
    fact "a2_got 1"
    grep -q '^karo_from_watcher [1-9]' "$R/facts"
    fact "karo_letter 1"
    grep -q 'ashigaru1	subtask_x' "$(night_dir)/would.tsv"
    grep -q 'ashigaru2	info' "$(night_dir)/would.tsv"
    [ ! -e "$(night_dir)/blocked.tsv" ]
    [ ! -e "$(night_dir)/held.tsv" ]
    [ ! -e "$(night_dir)/released" ]
    [ ! -e "$R/logs/night_quiet" ]
}

@test "T-NF-7: only night_stop on — work stops, but the prompts and the letter reach karo and break the quiet" {
    flags on off
    other_night_acts
    other_night
    fact "d210 rc=4"
    fact "m210 rc=5"
    fact "a2_got 0"
    grep -q '^karo_from_watcher [1-9]' "$R/facts"
    fact "karo_letter 1"
    fact "quiet_0300 0"
    # nothing was ever held: no record, no summary
    [ ! -e "$R/logs/night_quiet" ]
    [ "$(grep -c 'task_id: nightquiet' "$R/queue/inbox/karo.yaml")" -eq 0 ]
}

@test "T-NF-8: only night_quiet on — the prompts and the letter are held, but new work still goes out and is an open task" {
    flags off on
    cat >> "$R/acts.sh" <<'EOF'
act_0210() {
    try d210 dispatch ashigaru1 subtask_x ""
    try m210 send ashigaru2 TEXT-210 info karo
    read_all ashigaru1
    read_all ashigaru2
    working ashigaru1
}
act_0230() {
    printf '#!/usr/bin/env bash\nif [ -n "${WORK_GC_SEND:-}" ]; then exec "$WORK_GC_SEND" CLEANUP-LETTER; fi\nexec bash "%s/scripts/inbox_write.sh" karo CLEANUP-LETTER info work_gc\n' "$R" > "$R/scripts/work_gc_boot.sh"
    try cleanup env WSL_CLEANUP_ROOT="$R" WSL_CLEANUP_NOW="$NS_NOW" bash "$R/scripts/wsl_cleanup.sh"
}
act_0300() {
    note "karo_from_watcher $(count karo 'from: inbox_watcher')"
    note "karo_letter $(count karo CLEANUP-LETTER)"
    note "quiet_0300 $(tail -n 1 "$R/quiet.log" | cut -d' ' -f2)"
}
EOF
    other_night
    fact "d210 rc=0"
    fact "m210 rc=0"
    fact "karo_from_watcher 0"
    fact "karo_letter 0"
    fact "quiet_0300 0"
    grep -q 'letter	CLEANUP-LETTER' "$R/logs/night_quiet/held.tsv"
    grep -q idleseats "$R/logs/night_quiet/held.tsv"
    [ ! -e "$R/logs/night_stop" ]
}

@test "T-NF-9: a night that needs no packing (stopped a day ago) stops nothing — the prompts are not held either" {
    printf 'x\n' > "$W/tool/last-stop.txt"
    touch -d "@$((BASE - 86400))" "$W/tool/last-stop.txt"
    other_night_acts
    other_night
    [[ "$(cut -f1,4 "$(night_dir)/verdict")" == noneed*too-soon* ]]
    fact "d210 rc=0"
    cat "$R/facts"
    grep -q '^karo_from_watcher [1-9]' "$R/facts"
    fact "karo_letter 1"
}
