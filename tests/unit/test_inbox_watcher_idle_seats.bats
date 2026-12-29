#!/usr/bin/env bats
# test_inbox_watcher_idle_seats.bats — the idle-seats notice of scripts/inbox_watcher.sh and scripts/idle_seats_ack.sh
#
# Isolation: every test builds a throw-away tree under $BATS_TEST_TMPDIR, copies the watcher into it and
# sources it with __INBOX_WATCHER_TESTING__=1. No tmux (screen classes are stubbed), no ntfy
# (BUSYGUARD_NOTIFY_CMD writes to a file), its own queue, settings and state directory.
# The real config/settings.yaml is never read. Time is injected with INBOX_WATCHER_TEST_NOW.
# WATCHER_UNDER_TEST / ACK_UNDER_TEST point the same tests at another version of the scripts.

ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
WATCHER="${WATCHER_UNDER_TEST:-$ROOT/scripts/inbox_watcher.sh}"
ACK="${ACK_UNDER_TEST:-$ROOT/scripts/idle_seats_ack.sh}"
BASE=1800000000
CMD_OPEN="cmd_900=in_progress"
FOUR="ashigaru1 ashigaru2 ashigaru3 ashigaru4"

setup() {
    export TZ=Asia/Tokyo
    WORK="$BATS_TEST_TMPDIR/w"
    mkdir -p "$WORK/scripts" "$WORK/lib" "$WORK/config" "$WORK/queue/inbox" "$WORK/queue/tasks" \
             "$WORK/queue/reports" "$WORK/queue/metrics" "$WORK/flags" "$WORK/logs"
    cp "$ROOT"/lib/*.sh "$WORK/lib/"
    cp "$ROOT/scripts/inbox_write.sh" "$WORK/scripts/inbox_write.sh"
    cp "$WATCHER" "$WORK/scripts/inbox_watcher.sh"
    cp "$ACK" "$WORK/scripts/idle_seats_ack.sh"
    ln -s "$ROOT/.venv" "$WORK/.venv"
    set_flag on
    : > "$WORK/notify.out"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s/notify.out"\n' "$WORK" > "$WORK/notify_copy.sh"
    chmod +x "$WORK/notify_copy.sh"
    RUN_NO=0
    fresh
    write_driver
}

# set_flag <value|-> — features.idle_seats_notify ("-" = the key is absent)
set_flag() {
    if [ "$1" = "-" ]; then
        printf 'features:\n  other: on\n' > "$WORK/config/settings.yaml"
    else
        printf 'features:\n  idle_seats_notify: %s\n' "$1" > "$WORK/config/settings.yaml"
    fi
}

# fresh — new state directory and empty inboxes
fresh() {
    RUN_NO=$((RUN_NO + 1))
    STATE="$WORK/logs/state$RUN_NO"
    mkdir -p "$STATE"
    local a
    for a in karo gunshi shogun ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7; do
        printf 'messages: []\n' > "$WORK/queue/inbox/$a.yaml"
    done
}

write_driver() {
    cat > "$WORK/driver.sh" <<'EOF'
#!/usr/bin/env bash
export __INBOX_WATCHER_TESTING__=1
export AGENT_ID="${ST_AGENT:-karo}" PANE_TARGET=none:0.0 CLI_TYPE=claude SCRIPT_DIR="$WORK"
export INBOX="$WORK/queue/inbox/${AGENT_ID}.yaml" LOCKFILE="$WORK/queue/inbox/${AGENT_ID}.yaml.lock"
export IDLE_FLAG_DIR="$WORK/flags" METRICS_FILE="$WORK/queue/metrics/x.yaml"
export BUSYGUARD_STATE_DIR="$STATE" BUSYGUARD_NOTIFY_CMD="$WORK/notify_copy.sh"
export BUSYGUARD_RESUME_GAP_SEC="${GAP:-1000000}" BUSYGUARD_CONTINUOUS_MIN=1000000 BUSYGUARD_UNREAD_MIN=1000000
unset TMUX TMUX_PANE
source "$WORK/scripts/inbox_watcher.sh"
set -euo pipefail
wk_screen_class() { echo "${KARO_SCREEN:-working}"; }
_ai_peer_screen() { if [ "$1" = gunshi ]; then echo "${GUNSHI_SCREEN:-idle}"; else echo idle; fi; }
for a in karo gunshi ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7; do
    touch "$IDLE_FLAG_DIR/shogun_idle_$a"
done
for off in ${OFFSETS:-0}; do
    if [ -n "${CHANGE_AT:-}" ] && [ "$off" = "$CHANGE_AT" ]; then
        printf 'task:\n  task_id: t_changed\n  status: assigned\n' > "$WORK/queue/tasks/$CHANGE_SEAT.yaml"
    fi
    if [ -n "${READ_AT:-}" ] && [ "$off" = "$READ_AT" ]; then
        sed -i 's/read: false/read: true/' "$WORK/queue/inbox/karo.yaml"
    fi
    export INBOX_WATCHER_TEST_NOW=$((BASE + off))
    busy_guard_tick 0
done
echo DRIVER_DONE
EOF
}

# seats <idle seats> — the listed worker seats are done, the other ones of 1..7 are assigned
seats() {
    local a st
    for a in ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7; do
        case " $1 " in *" $a "*) st=done ;; *) st=assigned ;; esac
        printf 'task:\n  task_id: t_%s\n  status: %s\n' "$a" "$st" > "$WORK/queue/tasks/$a.yaml"
    done
}

# cmds "<id>=<status> ..." — the command ledger
cmds() {
    local e
    { if [ -z "$1" ]; then echo "commands: []"; else echo "commands:"; fi
      for e in $1; do printf -- '- id: %s\n  status: %s\n' "${e%%=*}" "${e#*=}"; done
    } > "$WORK/queue/shogun_to_karo.yaml"
}

# tick <from> <to> [env...] — one cycle every 60 s, both ends included
tick() {
    local from="$1" to="$2" offs
    shift 2
    offs=$({ seq "$from" 60 "$to"; echo "$to"; } | sort -un | tr '\n' ' ')
    run env WORK="$WORK" STATE="$STATE" BASE="$BASE" OFFSETS="$offs" "$@" bash "$WORK/driver.sh"
    printf '%s\n' "$output" >> "$WORK/driver.log"
    [[ "$output" == *DRIVER_DONE* ]]
}

msgs() { grep -c "task_id: idleseats_" "$WORK/queue/inbox/${1:-karo}.yaml" || true; }
read_all() { sed -i 's/read: false/read: true/' "$WORK/queue/inbox/karo.yaml"; }
last_content() {
    "$ROOT/.venv/bin/python3" -c "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1], encoding='utf-8'))
print([m for m in d['messages'] if str(m.get('task_id', '')).startswith('idleseats_')][-1]['content'])
" "$WORK/queue/inbox/karo.yaml"
}
# ack <offset> <HH:MM epoch> [reason] — the coordinator answers at BASE+offset
ack() {
    BUSYGUARD_STATE_DIR="$STATE" IDLE_SEATS_ACK_NOW=$((BASE + $1)) \
        bash "$WORK/scripts/idle_seats_ack.sh" "${3:-waiting for review}" "$(date -d "@$2" +%H:%M)"
}
logged() { grep -q "\[IDLE-SEATS\].*$1" "$WORK/driver.log"; }

# ── 1. fires ──

@test "IS-1: 4 seats without a task for 15 minutes with an open command: exactly one message to karo (0 at 899s, 1 at 900s)" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 899
    [ "$(msgs)" -eq 0 ]
    fresh
    tick 0 900
    [ "$(msgs)" -eq 1 ]
    grep -q "from: inbox_watcher" "$WORK/queue/inbox/karo.yaml"
    grep -q "type: info" "$WORK/queue/inbox/karo.yaml"
    grep -q "task_id: idleseats_cmd_900" "$WORK/queue/inbox/karo.yaml"
}

@test "IS-1b: the message names the seats, the open commands, the reviewer state, the number waiting for review and the ack script" {
    seats "$FOUR"; cmds "cmd_900=in_progress cmd_901=pending cmd_902=waiting"
    local ts; ts=$(date -d "@$((BASE + 100))" +%Y-%m-%dT%H:%M:%S)
    cat > "$WORK/queue/inbox/gunshi.yaml" <<EOF
messages:
- {from: ashigaru2, type: report_received, task_id: t_wait, timestamp: '$ts', read: true}
- {from: ashigaru3, type: report_received, task_id: t_done, timestamp: '$ts', read: true}
EOF
    printf 'result:\n  ashigaru_task_id: t_done\n' > "$WORK/queue/reports/gunshi_report_qc_x.yaml"
    touch -d "@$((BASE + 200))" "$WORK/queue/reports/gunshi_report_qc_x.yaml"
    tick 0 900 GUNSHI_SCREEN=working
    run last_content
    echo "$output"
    [[ "$output" == *"4 席"* ]]
    [[ "$output" == *"ashigaru1・ashigaru2・ashigaru3・ashigaru4"* ]]
    [[ "$output" == *"cmd_900・cmd_901"* ]]
    [[ "$output" != *"cmd_902"* ]]
    [[ "$output" == *"軍師: 働き中。点検待ち: 1 件"* ]]
    [[ "$output" == *"scripts/idle_seats_ack.sh"* ]]
}

@test "IS-1d: a review report that names several tasks counts all of them (list, text, block list); a longer name is not the shorter one" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    local ts t
    ts=$(date -d "@$((BASE + 100))" +%Y-%m-%dT%H:%M:%S)
    { echo "messages:"
      for t in t_a t_b t_c t_d t_e t_f t_g t_h t_i t_j t_a2; do
          printf -- "- {from: ashigaru2, type: report_received, task_id: %s, timestamp: '%s', read: true}\n" "$t" "$ts"
      done
    } > "$WORK/queue/inbox/gunshi.yaml"
    printf 'result:\n  ashigaru_task_id: [t_a, t_b]\n' > "$WORK/queue/reports/gunshi_report_qc_1.yaml"
    printf 'result:\n  ashigaru_task_id: "t_c と t_d"\n' > "$WORK/queue/reports/gunshi_report_qc_2.yaml"
    printf 'result:\n  ashigaru_task_id: t_e, t_f   # note\n' > "$WORK/queue/reports/gunshi_report_qc_3.yaml"
    printf 'result:\n  ashigaru_task_id:\n    - t_g\n    - "t_h"\n  ashigaru_worker_id: ashigaru2\n' > "$WORK/queue/reports/gunshi_report_qc_4.yaml"
    printf 'result:\n  ashigaru_task_id: "t_i(t_j を兼ねる)"\n  note: t_a2 is still open\n' > "$WORK/queue/reports/gunshi_report_qc_5.yaml"
    touch -d "@$((BASE + 200))" "$WORK"/queue/reports/gunshi_report_qc_*.yaml
    tick 0 900
    run last_content
    echo "$output"
    [[ "$output" == *"点検待ち: 1 件"* ]]
}

@test "IS-1c: karo's screen does not matter — the message is written while karo is working or idle-less" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 900 KARO_SCREEN=confirm
    [ "$(msgs)" -eq 1 ]
}

# ── 2. not enough ──

@test "IS-2: everybody busy, or only 3 seats without a task: nothing" {
    cmds "$CMD_OPEN"
    seats ""
    tick 0 3600
    [ "$(msgs)" -eq 0 ]
    seats "ashigaru1 ashigaru2 ashigaru7"
    fresh
    tick 0 3600
    [ "$(msgs)" -eq 0 ]
}

@test "IS-2d: seat 7 counts like the others: idle seats 1-3 and 7 make four, and the message names seat 7" {
    seats "ashigaru1 ashigaru2 ashigaru3 ashigaru7"; cmds "$CMD_OPEN"
    tick 0 900
    [ "$(msgs)" -eq 1 ]
    run last_content
    echo "$output"
    [[ "$output" == *"4 席"* ]]
    [[ "$output" == *"ashigaru1・ashigaru2・ashigaru3・ashigaru7"* ]]
}

@test "IS-2b: a seat that gets a task inside the run ends it (the task files are read again when they change)" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 1800 CHANGE_AT=600 CHANGE_SEAT=ashigaru1
    [ "$(msgs)" -eq 0 ]
}

@test "IS-2c: in_progress is busy too" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    printf 'task:\n  task_id: t\n  status: in_progress\n' > "$WORK/queue/tasks/ashigaru4.yaml"
    tick 0 1800
    [ "$(msgs)" -eq 0 ]
}

# ── 3. no open command ──

@test "IS-3: no open command, or only waiting and blocked_on_lord: nothing" {
    seats "$FOUR"
    cmds ""
    tick 0 3600
    [ "$(msgs)" -eq 0 ]
    fresh
    cmds "cmd_1=done cmd_2=waiting cmd_3=blocked_on_lord"
    tick 0 3600
    [ "$(msgs)" -eq 0 ]
}

# ── 4. one run ──

@test "IS-4: same run: no second message within 30 minutes, one more after that (when the first was read)" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 900
    read_all
    tick 960 2699
    [ "$(msgs)" -eq 1 ]
    tick 2700 2700
    [ "$(msgs)" -eq 2 ]
}

@test "IS-4b: the run ends when fewer than 4 are idle; a new run sends again after 15 minutes" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 900
    read_all
    seats "ashigaru1 ashigaru2 ashigaru3"
    tick 960 960
    seats "$FOUR"
    tick 1020 1919
    [ "$(msgs)" -eq 1 ]
    tick 1920 1920
    [ "$(msgs)" -eq 2 ]
}

@test "IS-4c: an unread previous message is not stacked" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 7200
    [ "$(msgs)" -eq 1 ]
    logged "previous_notice_unread"
}

@test "IS-4d: reading the previous message inside one watcher process lets the next one out (the inbox is read again when it changes)" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 7200 READ_AT=3600
    [ "$(msgs)" -eq 2 ]
}

# ── 5. acknowledgement ──

@test "IS-5: quiet until the acknowledged time, then the message comes at once" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 900
    read_all
    ack 960 $((BASE + 4800))
    tick 960 4740
    [ "$(msgs)" -eq 1 ]
    tick 4800 4800
    [ "$(msgs)" -eq 2 ]
}

@test "IS-5b: a short acknowledgement ends before the 30 minute gap: the message comes when it ends" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 900
    read_all
    ack 960 $((BASE + 1500))
    tick 960 1440
    [ "$(msgs)" -eq 1 ]
    tick 1500 1500
    [ "$(msgs)" -eq 2 ]
}

@test "IS-5c: an acknowledgement made before 15 minutes keeps the first message back, across a broken run too" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    ack 0 $((BASE + 3600))
    tick 0 1200
    seats ""
    tick 1260 1260
    seats "$FOUR"
    tick 1320 3540
    [ "$(msgs)" -eq 0 ]
    tick 3600 3600
    [ "$(msgs)" -eq 1 ]
}

@test "IS-5d: a changed set of open commands voids the acknowledgement, also when the old set comes back" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 900
    read_all
    ack 960 $((BASE + 9000))
    tick 960 2700
    [ "$(msgs)" -eq 1 ]
    cmds "cmd_900=in_progress cmd_903=pending"
    tick 2760 2760
    [ "$(msgs)" -eq 2 ]
    read_all
    cmds "$CMD_OPEN"
    tick 2820 4560
    [ "$(msgs)" -eq 3 ]
}

@test "IS-5e: three hours at most — the script cuts the time, and the watcher cuts a hand-written line" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    ack 0 $((BASE + 18000))
    run cat "$STATE/idle_seats_ack.tsv"
    [[ "$output" == "$BASE"$'\t'"$((BASE + 10800))"$'\t'* ]]
    fresh
    printf '%s\t%s\twritten by hand\n' "$BASE" "$((BASE + 90000))" > "$STATE/idle_seats_ack.tsv"
    tick 0 10740
    [ "$(msgs)" -eq 0 ]
    tick 10800 10800
    [ "$(msgs)" -eq 1 ]
}

@test "IS-5f: a damaged last line silences nothing and is logged" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    local bad
    for bad in "garbage" "$BASE"$'\t'"later"$'\t'"x" "$BASE"$'\t'"$((BASE + 9000))" "$((BASE + 5000))"$'\t'"$((BASE + 9000))"$'\t'"future stamp"; do
        fresh
        printf '%s\n' "$bad" > "$STATE/idle_seats_ack.tsv"
        tick 0 900
        echo "line=$bad msgs=$(msgs)"
        [ "$(msgs)" -eq 1 ]
    done
    logged "damaged_line"
}

@test "IS-5g: the ack script refuses an empty reason, a bad time and a time that has passed; it keeps one line per call" {
    local s="$WORK/scripts/idle_seats_ack.sh"
    export BUSYGUARD_STATE_DIR="$STATE" IDLE_SEATS_ACK_NOW=$BASE
    run bash "$s" "" 23:00;       [ "$status" -ne 0 ]
    run bash "$s" "   " 23:00;    [ "$status" -ne 0 ]
    run bash "$s" "r" 25:00;      [ "$status" -ne 0 ]
    run bash "$s" "r" soon;       [ "$status" -ne 0 ]
    run bash "$s" "r";            [ "$status" -ne 0 ]
    run bash "$s" "r" "$(date -d "@$((BASE - 3600))" +%H:%M)"; [ "$status" -ne 0 ]
    [ ! -e "$STATE/idle_seats_ack.tsv" ]
    bash "$s" $'two\tlines\nhere' "$(date -d "@$((BASE + 600))" +%H:%M)"
    [ "$(wc -l < "$STATE/idle_seats_ack.tsv")" -eq 1 ]
    [ "$(awk -F'\t' '{print NF}' "$STATE/idle_seats_ack.tsv")" -eq 3 ]
}

@test "IS-5h: a damaged line that stays is logged once, not every cycle, also over a restart; another damaged line is logged again" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    printf 'garbage\n' > "$STATE/idle_seats_ack.tsv"
    tick 0 1800
    tick 1860 3600
    [ "$(grep -c 'ack-ignored' "$WORK/driver.log")" -eq 1 ]
    [ "$(grep -c 'IDLE-SEATS' "$WORK/driver.log")" -le 5 ]
    printf 'other garbage\n' >> "$STATE/idle_seats_ack.tsv"
    tick 3660 4200
    [ "$(grep -c 'ack-ignored' "$WORK/driver.log")" -eq 2 ]
}

# ── 6. flag ──

@test "IS-6: flag off, key absent or unknown value: nothing sent, no is_ key in the state file, no log" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    local v
    for v in off - "" yes true enforce ON; do
        fresh
        set_flag "$v"
        tick 0 3600
        echo "flag=[$v] msgs=$(msgs)"
        [ "$(msgs)" -eq 0 ]
        [ "$(grep -c '^is_' "$STATE/karo.state" || true)" -eq 0 ]
    done
    [ "$(grep -c 'IDLE-SEATS' "$WORK/driver.log" || true)" -eq 0 ]
}

@test "IS-6b: observe: a log line, nothing in the inbox; same spacing as on" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    set_flag observe
    tick 0 2700
    [ "$(msgs)" -eq 0 ]
    [ "$(grep -c '\[IDLE-SEATS\] observe' "$WORK/driver.log")" -eq 2 ]
}

@test "IS-6c: switching off drops the clock: on again, it starts from zero" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 600
    set_flag off
    tick 660 660
    set_flag on
    tick 720 1619
    [ "$(msgs)" -eq 0 ]
    tick 1620 1620
    [ "$(msgs)" -eq 1 ]
}

@test "IS-6d: a comment or quotes after the value are fine" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    printf 'features:\n  idle_seats_notify: "on"  # note\n' > "$WORK/config/settings.yaml"
    tick 0 900
    [ "$(msgs)" -eq 1 ]
}

# ── 7. undecidable and failures ──

@test "IS-7: an unreadable ledger: logged, one notice after 10 minutes, only one" {
    seats "$FOUR"
    printf 'commands: [\n  - id: x\n  :::\n' > "$WORK/queue/shogun_to_karo.yaml"
    tick 0 599
    [ "$(msgs)" -eq 0 ]
    logged "undecidable.*cmds_unreadable"
    tick 600 3600
    [ "$(msgs)" -eq 1 ]
    grep -q "task_id: idleseats_unknown" "$WORK/queue/inbox/karo.yaml"
}

@test "IS-7b: a task file without a status line, broken or missing is neither idle nor busy: notice after 10 minutes" {
    cmds "$CMD_OPEN"
    local kind
    for kind in no_status unreadable no_file; do
        fresh
        seats ""
        case "$kind" in
            no_status) printf 'task:\n  task_id: t\n' > "$WORK/queue/tasks/ashigaru5.yaml" ;;
            unreadable) printf 'task: [\n :::\n' > "$WORK/queue/tasks/ashigaru5.yaml" ;;
            no_file) mv "$WORK/queue/tasks/ashigaru5.yaml" "$WORK/queue/tasks/ashigaru5.aside" ;;
        esac
        tick 0 599
        [ "$(msgs)" -eq 0 ]
        tick 600 600
        echo "kind=$kind msgs=$(msgs)"
        [ "$(msgs)" -eq 1 ]
        run last_content
        [[ "$output" == *"ashigaru5:$kind"* ]]
    done
}

@test "IS-7c: undecidable seats keep the clock: 3 idle + 1 broken for a while, then 4 idle — the 15 minutes count from the start of the run" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 300
    printf 'task:\n  task_id: t\n' > "$WORK/queue/tasks/ashigaru4.yaml"
    tick 360 480
    seats "$FOUR"
    tick 540 900
    [ "$(msgs)" -eq 1 ]
}

@test "IS-7d: a failed write is logged and tried again after 300s" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/scripts/inbox_write.sh"
    tick 0 1140
    logged "notify-FAIL"
    [ "$(grep -c 'notify-FAIL' "$WORK/driver.log")" -eq 1 ]
    cp "$ROOT/scripts/inbox_write.sh" "$WORK/scripts/inbox_write.sh"
    tick 1200 1200
    [ "$(msgs)" -eq 1 ]
}

# ── 8. never together with the all-idle wake-up ──

@test "IS-8: an unread all-idle message keeps this one back" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    cat > "$WORK/queue/inbox/karo.yaml" <<'EOF'
messages:
- {id: a1, from: inbox_watcher, type: info, task_id: allidle_cmd_900, content: x, read: false, timestamp: '2027-01-15T00:00:00'}
EOF
    tick 0 3600
    [ "$(msgs)" -eq 0 ]
    logged "all_idle_covers"
    read_all
    tick 3660 3660
    [ "$(msgs)" -eq 1 ]
}

@test "IS-8b: an all-idle message of the last 30 minutes keeps this one back" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    printf 'ai_sent=%s\n' "$BASE" > "$STATE/karo.state"
    tick 0 1799
    [ "$(msgs)" -eq 0 ]
    tick 1800 1800
    [ "$(msgs)" -eq 1 ]
}

@test "IS-8c: everybody idle: only the all-idle wake-up speaks (at 20 minutes), this one stays quiet" {
    seats "ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7"; cmds "$CMD_OPEN"
    tick 0 3600 KARO_SCREEN=idle
    [ "$(msgs)" -eq 0 ]
    grep -q "task_id: allidle_" "$WORK/queue/inbox/karo.yaml"
}

# ── 9. who hears it ──

@test "IS-9: no ntfy, nothing to the shogun or any other inbox" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 7200
    [ "$(msgs)" -eq 1 ]
    [ ! -s "$WORK/notify.out" ]
    local a
    for a in shogun gunshi ashigaru1 ashigaru5; do
        [ "$(grep -c inbox_watcher "$WORK/queue/inbox/$a.yaml" || true)" -eq 0 ]
    done
}

@test "IS-9b: the watchers of the other seats do not judge" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    local a
    for a in gunshi ashigaru1 shogun; do
        fresh
        tick 0 3600 ST_AGENT="$a"
        [ "$(msgs)" -eq 0 ]
        [ "$(msgs "$a")" -eq 0 ]
    done
    [ "$(grep -c 'IDLE-SEATS' "$WORK/driver.log" || true)" -eq 0 ]
}

# ── 10. restart, isolation, wiring ──

@test "IS-10: after the watcher was away the 15 minutes start from zero" {
    seats "$FOUR"; cmds "$CMD_OPEN"
    tick 0 600 GAP=300
    tick 7200 8099 GAP=300
    [ "$(msgs)" -eq 0 ]
    tick 8100 8100 GAP=300
    [ "$(msgs)" -eq 1 ]
}

@test "IS-10b: wiring — busy_guard_tick calls _is_tick after _ai_tick; the _is_ functions start nothing and press no key" {
    local tick_body body
    tick_body="$(awk '/^busy_guard_tick\(\)/,/^}/' "$WATCHER")"
    [ "$(grep -n '_ai_tick "\$cls"' <<< "$tick_body" | cut -d: -f1)" -lt "$(grep -n '_is_tick "\$now"' <<< "$tick_body" | cut -d: -f1)" ]
    body="$(awk '/^_is_[a-z_]*\(\)/,/^}/' "$WATCHER")"
    [ -n "$body" ]
    if grep -Eq 'nohup|crontab|inotifywait|disown|setsid|send-keys|_bg_notify|ntfy\.sh| & *$' <<< "$body"; then false; fi
}

@test "IS-10c: settings — thresholds come from busy_guard, a typo falls back to the default" {
    seats "ashigaru1 ashigaru2"; cmds "$CMD_OPEN"
    printf 'busy_guard:\n  idle_seats_minutes: 5\n  idle_seats_min_count: 2\n  idle_seats_repeat_minutes: abc\n' >> "$WORK/config/settings.yaml"
    tick 0 300
    [ "$(msgs)" -eq 1 ]
    read_all
    tick 360 2040
    [ "$(msgs)" -eq 1 ]
    tick 2100 2100
    [ "$(msgs)" -eq 2 ]
}
