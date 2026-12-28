#!/usr/bin/env bats
# lib/night_stop.sh — the judgments, records, release and counts of the night stop (cmd_541).
# Everything read or written is under BATS_TEST_TMPDIR; the two doors are wired by another task.

setup() {
    export TZ=Asia/Tokyo
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    # shellcheck disable=SC1090
    source "${NS_LIB:-$REPO/lib/night_stop.sh}"
    R="$BATS_TEST_TMPDIR/root"
    W="$BATS_TEST_TMPDIR/win"
    mkdir -p "$R/config" "$R/queue/inbox" "$W/tool" "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/sent"
    printf '#!/bin/sh\necho "$0 $*" >> "%s/called"\nexit 1\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/docker"
    cp "$BATS_TEST_TMPDIR/bin/docker" "$BATS_TEST_TMPDIR/bin/curl"
    chmod +x "$BATS_TEST_TMPDIR/bin/docker" "$BATS_TEST_TMPDIR/bin/curl"
    PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    cp "$REPO/scripts/windows/compact-wsl.ps1" "$W/tool/compact-wsl.ps1"
    export NS_TOOL="$W/tool/compact-wsl.ps1" NS_STATE_FILE="$W/wsl-state.txt" NS_DISK="$W/ext4.vhdx" \
        NS_COMPACT_LOG="$W/compact.log" NS_DIR="$R/logs/night_stop"
    GB=1073741824
    D=2030-01-10
    SEQ=0
    flag on
    state
    disk_gain 50
}

flag() { printf 'features:\n  usage_gate: on\n  night_stop: %s  # note\nother:\n  night_stop: on\n' "$1" > "$R/config/settings.yaml"; }
at() { date -d "${2:-$D} $1" +%s; }
# state [text] [mtime] — default: 100GB used, 125 target, 150GB after
state() {
    printf '%s\n' "${1:-$((100 * GB)) 0 1 125 $((150 * GB))}" > "$NS_STATE_FILE"
    touch -d "${2:-$D 00:00}" "$NS_STATE_FILE"
}
disk_gain() { truncate -s "$(awk -v g="$1" 'BEGIN { printf "%.0f", (150 + g) * 1073741824 }')" "$NS_DISK"; }
fresh() { SEQ=$((SEQ + 1)); export NS_DIR="$BATS_TEST_TMPDIR/ns.$SEQ"; }
# judged <expected "verdict why">  (a new record directory each time)
judged() {
    fresh
    ns_judge "$R" "$(at 00:00)" > /dev/null
    local got
    got=$(cut -f1,4 "$NS_DIR/$D/verdict" | tr '\t' ' ')
    [ "$got" = "$1" ] || { echo "want '$1' got '$got'"; return 1; }
}
# gate <HH:MM> [est] [urgent] [date]
gate() { run ns_gate "$R" "$(at "$1" "${4:-}")" ashigaru1 subtask_1 "${2:-}" "${3:-}"; }
msg() { run ns_msg_gate "$R" "$(at "$1")" "$2" "$3" "$4" "${5:-text}" "${6:-}"; }
# result <"date time"> <"status reason=x">
result() { printf '%s RESULT %s est=- ubuntu=200.0/- docker=20.0/- cfree=100.0/-\n' "$1" "$2" >> "$NS_COMPACT_LOG"; }
send() {
    printf '%s' "$2" > "$BATS_TEST_TMPDIR/sent/$1.$3.$4"
    echo "$1 $3 $4" >> "$BATS_TEST_TMPDIR/sent.log"
    [ ! -e "$BATS_TEST_TMPDIR/fail.$1" ]
}

@test "flag off or absent: nothing is judged, recorded or stopped" {
    local v
    for v in off "" true-ish; do
        flag "$v"
        gate 02:30
        [ "$status" -eq 0 ]
        msg 02:30 ashigaru1 karo info
        [ "$status" -eq 0 ]
    done
    printf 'features:\n  usage_gate: on\n' > "$R/config/settings.yaml"
    gate 02:30
    [ "$status" -eq 0 ]
    [ ! -e "$NS_DIR" ]
}

@test "clock: without est_minutes the edges are 0:00 0:59 pass, 1:00 1:59 2:00 5:14 stop, 5:15 6:00 pass" {
    local t
    for t in 00:00 00:59 05:15 06:00; do
        fresh; ns_judge "$R" "$(at 00:00)" > /dev/null
        gate "$t"
        [ "$status" -eq 0 ] || { echo "$t should pass"; false; }
    done
    for t in 01:00 01:59 02:00 05:14; do
        fresh; ns_judge "$R" "$(at 00:00)" > /dev/null
        gate "$t"
        [ "$status" -eq 4 ] || { echo "$t should stop ($status)"; false; }
    done
    [[ "$output" == *"status"* ]]
    grep -q "ashigaru1	subtask_1	02:00" "$NS_DIR/$D/blocked.tsv"
}

@test "est_minutes: may end at 2:00 but not after; from 2:00 it does not help" {
    gate 00:00 120; [ "$status" -eq 0 ]
    gate 00:00 121; [ "$status" -eq 4 ]
    gate 01:30 30;  [ "$status" -eq 0 ]
    gate 01:30 31;  [ "$status" -eq 4 ]
    gate 01:30 soon; [ "$status" -eq 4 ]
    gate 00:30 soon; [ "$status" -eq 0 ]
    gate 02:00 0;   [ "$status" -eq 4 ]
}

@test "before 2:00 messages are not held" {
    msg 01:30 ashigaru1 karo task_assigned
    [ "$status" -eq 0 ]
}

@test "nothing is judged from 5:15 on" {
    gate 05:15
    [ "$status" -eq 0 ]
    [ ! -e "$NS_DIR/$D/verdict" ]
}

@test "another day: yesterday's record is not read, and midnight starts a new judgment" {
    mkdir -p "$NS_DIR/2030-01-09"
    printf 'need\t%s\t1\tx\n' "$(at 00:00)" > "$NS_DIR/2030-01-09/verdict"
    disk_gain 1
    gate 02:30
    [ "$status" -eq 0 ]
    disk_gain 50
    gate 23:59 "" "" 2030-01-09
    [ "$status" -eq 0 ]
    state "" "2030-01-11 00:00"
    gate 00:00 121 "" 2030-01-11
    [ "$status" -eq 4 ]
    [ -e "$NS_DIR/2030-01-11/verdict" ]
}

@test "clock set back releases; jumped ahead releases; a verdict older than 6 hours stops nothing" {
    ns_judge "$R" "$(at 01:30)" > /dev/null
    gate 01:10
    [ "$status" -eq 0 ]
    gate 07:00 "" "" 2030-01-11
    [ "$status" -eq 0 ]
    fresh; mkdir -p "$NS_DIR/$D"
    printf 'need\t%s\t1\tx\n' $(($(at 02:30) - 21601)) > "$NS_DIR/$D/verdict"
    gate 02:30
    [ "$status" -eq 0 ]
}

@test "need: gain 9.9 is not enough, 10.0 is" {
    disk_gain 9.9;  judged "noneed below-line 9.9"
    disk_gain 10.0; judged "need estimate 10.0"
}

@test "need: last stop 2.99 days before 3:00 is too soon, 3.00 days is not; no file means never stopped" {
    judged "need estimate 50.0"
    touch -d "@$(($(at 03:00) - 3 * 86400))" "$W/tool/last-stop.txt"
    judged "need estimate 50.0"
    touch -d "@$(($(at 03:00) - 3 * 86400 + 864))" "$W/tool/last-stop.txt"
    judged "noneed too-soon"
}

@test "need: a run less than a day before 3:00 cools down" {
    touch -d "@$(($(at 03:00) - 86399))" "$W/tool/last-wsl.txt"
    judged "noneed cooldown"
    touch -d "@$(($(at 03:00) - 86400))" "$W/tool/last-wsl.txt"
    judged "need estimate 50.0"
}

@test "need: a small last gain is trusted for 30 days; 5GB is not small" {
    printf '%s\r\n' $((49 * GB / 10)) > "$W/tool/gain-wsl.txt"
    touch -d "@$(($(at 03:00) - 29 * 86400))" "$W/tool/last-wsl.txt"
    judged "noneed small-last"
    touch -d "@$(($(at 03:00) - 31 * 86400))" "$W/tool/last-wsl.txt"
    judged "need estimate 50.0"
    printf '%s\n' $((5 * GB)) > "$W/tool/gain-wsl.txt"
    touch -d "@$(($(at 03:00) - 29 * 86400))" "$W/tool/last-wsl.txt"
    judged "need estimate 50.0"
}

@test "need: three fields, an old or a missing state file give no estimate" {
    state "$((100 * GB)) 0 1";  judged "noneed no-estimate"
    state "" "@$(($(at 00:00) - 3 * 86400 - 60))"; judged "noneed no-estimate"
    state "" "@$(($(at 00:00) - 3 * 86400 + 60))"; judged "need estimate 50.0"
    state "1000 0 1 125 $((150 * GB))"; judged "noneed no-estimate"
    NS_STATE_FILE="$W/none"; judged "noneed no-estimate"
}

@test "need: a / left small needs a night even when stopped yesterday, until growing failed twice" {
    touch -d "@$(($(at 03:00) - 86400))" "$W/tool/last-stop.txt"
    printf '199\r\n' > "$W/tool/root-wsl.txt"
    printf '1\r\n' > "$W/tool/grow-fails.txt"
    judged "need grow-back"
    printf '2\r\n' > "$W/tool/grow-fails.txt"
    judged "noneed grow-stopped"
    printf '200\r\n' > "$W/tool/root-wsl.txt"
    judged "noneed too-soon"
}

@test "need: an old or missing tool, a cut off state file or a missing disk are unknown and hand out" {
    sed -i 's/^\$GrowGB/$OldGB/' "$NS_TOOL";  judged "unknown tool-old"
    sed -i 's/^\$OldGB/$GrowGB/' "$NS_TOOL"
    sed -i 's/^\$StopEveryDays/$Other/' "$NS_TOOL"; judged "unknown no-constant"
    cp "$REPO/scripts/windows/compact-wsl.ps1" "$NS_TOOL"
    NS_TOOL="$W/none/compact-wsl.ps1"; judged "unknown tool-missing"
    NS_TOOL="$W/tool/compact-wsl.ps1"
    state " ";  judged "unknown state-unreadable"
    state "12 34 5"; NS_DISK="$W/none"; judged "noneed no-estimate"
    state; judged "unknown disk-unreadable"
    gate 02:30
    [ "$status" -eq 0 ]
}

@test "unknown is judged once more by the next call, then stands; a broken record hands out" {
    state " "
    run ns_judge "$R" "$(at 00:00)"; [ "$output" = unknown ]
    state
    run ns_judge "$R" "$(at 00:01)"; [ "$output" = need ]
    fresh; state " "
    ns_judge "$R" "$(at 00:00)" > /dev/null
    ns_judge "$R" "$(at 00:01)" > /dev/null
    state
    run ns_judge "$R" "$(at 00:02)"; [ "$output" = unknown ]
    fresh; mkdir -p "$NS_DIR/$D"; echo garbage > "$NS_DIR/$D/verdict"
    gate 02:30
    [ "$status" -eq 0 ]
    [ "$(cat "$NS_DIR/$D/verdict")" = garbage ]
}

@test "unknown: calls within 60 seconds of the first do not use up the second judgment" {
    state " "
    run ns_judge "$R" "$(at 00:00)"; [ "$output" = unknown ]
    state
    run ns_judge "$R" "$(at 00:00)"; [ "$output" = unknown ]
    run ns_judge "$R" "$(at 00:00:59)"; [ "$output" = unknown ]
    [ "$(cut -f3 "$NS_DIR/$D/verdict")" = 1 ]
    run ns_judge "$R" "$(at 00:01:00)"; [ "$output" = need ]
}

@test "urgent lord: passes when neither the ledger nor an inbox can be read" {
    gate 02:30 "" "lord:cmd_541"; [ "$status" -eq 0 ]
    gate 02:30 "" "lord:msg_1_a"; [ "$status" -eq 0 ]
    printf -- '- id: cmd_1\n' > "$R/queue/shogun_to_karo.yaml"
    printf -- 'messages:\n' > "$R/queue/inbox/shogun.yaml"
    chmod 000 "$R/queue/shogun_to_karo.yaml" "$R/queue/inbox/shogun.yaml"
    [ ! -r "$R/queue/shogun_to_karo.yaml" ]
    gate 02:30 "" "lord:cmd_541"; [ "$status" -eq 0 ]
    gate 02:30 "" "lord:msg_1_a"; [ "$status" -eq 0 ]
    chmod 600 "$R/queue/shogun_to_karo.yaml" "$R/queue/inbox/shogun.yaml"
    gate 02:30 "" "lord:cmd_541"; [ "$status" -eq 4 ]
}

@test "release: every RESULT line of tonight from 2:00 ends the stop" {
    local r
    for r in "ok reason=done" "ok reason=refused" "ok reason=compact-only" "skip reason=not-quiet" \
        "skip reason=too-late" "skip reason=in-use" "skip reason=below-line" "skip reason=cooldown" \
        "skip reason=no-estimate" "skip reason=small-last" "skip reason=too-soon" "skip reason=cleanup-late" \
        "fail reason=backup-place" "fail reason=grow-stopped" "fail reason=something-new"; do
        fresh; : > "$NS_COMPACT_LOG"
        gate 02:30; [ "$status" -eq 4 ] || { echo "before $r"; false; }
        result "$D 03:00:01" "$r"
        gate 03:01; [ "$status" -eq 0 ] || { echo "after $r"; false; }
        [ -e "$NS_DIR/$D/released" ]
    done
    : > "$NS_COMPACT_LOG"
    gate 03:02
    [ "$status" -eq 0 ]
}

@test "release: BOM and CR are read; yesterday's line, a line before 2:00 and other lines do not count" {
    result "2030-01-09 03:00:01" "ok reason=done"
    result "$D 01:59:59" "ok reason=done"
    echo "$D 02:30:00 selftest passed for WSL 2.7.3.0" >> "$NS_COMPACT_LOG"
    echo "$D 02:30:00 skip: under limit" >> "$NS_COMPACT_LOG"
    gate 02:45
    [ "$status" -eq 4 ]
    printf '\357\273\277%s RESULT skip reason=not-quiet est=-\r\n' "$D 02:50:00" > "$NS_COMPACT_LOG"
    gate 02:51
    [ "$status" -eq 0 ]
}

@test "urgent: the six kinds pass and are recorded, others and empty reasons do not" {
    local k
    for k in data-loss secret money fleet-stop main-red; do
        gate 02:30 "" "$k:why it cannot wait"
        [ "$status" -eq 0 ] || { echo "$k"; false; }
    done
    [ "$(wc -l < "$NS_DIR/$D/urgent.tsv")" -eq 5 ]
    for k in "hurry:now" "money" "money:  " ":x" "money secret:x" "*:x"; do
        gate 02:30 "" "$k"
        [ "$status" -eq 4 ] || { echo "$k"; false; }
        [[ "$output" == *"--urgent"* ]]
    done
}

@test "urgent lord: the reason names a message of the owner or a cmd of the ledger" {
    printf -- 'commands:\n- id: cmd_541\n  status: in_progress\n' > "$R/queue/shogun_to_karo.yaml"
    printf -- 'messages:\n- content: "id: msg_fake"\n  from: lord\n  id: msg_1_a\n  read: true\n- content: x\n  from: karo\n  id: msg_2_b\n' > "$R/queue/inbox/shogun.yaml"
    gate 02:30 "" "lord:cmd_541 says now";  [ "$status" -eq 0 ]
    gate 02:30 "" "lord:msg_1_a";           [ "$status" -eq 0 ]
    gate 02:30 "" "lord:msg_2_b";           [ "$status" -eq 4 ]
    gate 02:30 "" "lord:msg_fake";          [ "$status" -eq 4 ]
    gate 02:30 "" "lord:cmd_54";            [ "$status" -eq 4 ]
    gate 02:30 "" "lord:he said so";        [ "$status" -eq 4 ]
}

@test "messages: only karo to a seat is held, every type; reports and verdicts pass" {
    msg 02:30 gunshi ashigaru1 report_received; [ "$status" -eq 0 ]
    msg 02:30 karo gunshi report_received;      [ "$status" -eq 0 ]
    msg 02:30 karo shogun cmd_new;              [ "$status" -eq 0 ]
    msg 02:30 ashigaru1 shogun info;            [ "$status" -eq 0 ]
    msg 02:30 ashigaru1 karo info;              [ "$status" -eq 4 ]
    msg 02:31 gunshi karo task_assigned;        [ "$status" -eq 4 ]
    [ "$(wc -l < "$NS_DIR/$D/held.tsv")" -eq 2 ]
    msg 02:32 ashigaru2 karo info t "secret:token leaked"; [ "$status" -eq 0 ]
}

@test "messages: held ones are delivered after the release, whole, once; a failed one is retried" {
    msg 02:30 ashigaru1 karo info $'first line\nsecond\tline'
    msg 02:31 gunshi karo task_assigned "go"
    ns_held_deliver "$R" "$(at 02:40)" send
    [ ! -e "$BATS_TEST_TMPDIR/sent.log" ]
    result "$D 03:00:00" "ok reason=done"
    : > "$BATS_TEST_TMPDIR/fail.gunshi"
    ns_held_deliver "$R" "$(at 03:30)" send
    [ "$(cat "$BATS_TEST_TMPDIR/sent/ashigaru1.info.karo")" = $'first line\nsecond\tline' ]
    mv "$BATS_TEST_TMPDIR/fail.gunshi" "$BATS_TEST_TMPDIR/was-failing"
    ns_held_deliver "$R" "$(at 03:31)" send
    ns_held_deliver "$R" "$(at 03:32)" send
    [ "$(grep -c '^ashigaru1 ' "$BATS_TEST_TMPDIR/sent.log")" -eq 1 ]
    [ "$(grep -c '^gunshi ' "$BATS_TEST_TMPDIR/sent.log")" -eq 2 ]
}

@test "messages: the extra args of inbox_write.sh come back with a held message" {
    run ns_msg_gate "$R" "$(at 02:30)" ashigaru1 karo task_assigned "go" "" --task_id=subtask_1 "--redo_of=a b"
    [ "$status" -eq 4 ]
    result "$D 03:00:00" "ok reason=done"
    keep() { printf '[%s]' "$@" > "$BATS_TEST_TMPDIR/args"; }
    ns_held_deliver "$R" "$(at 03:30)" keep
    [ "$(cat "$BATS_TEST_TMPDIR/args")" = "[ashigaru1][go][task_assigned][karo][--task_id=subtask_1][--redo_of=a b]" ]
}

@test "under set -euo pipefail every function runs to its end" {
    run bash -c 'set -euo pipefail
        source "$1"; R=$2
        rc=0; ns_gate "$R" "$3" ashigaru1 t 2>/dev/null || rc=$?; [ "$rc" = 4 ]
        rc=0; ns_msg_gate "$R" "$3" ashigaru1 karo info x 2>/dev/null || rc=$?; [ "$rc" = 4 ]
        ns_reason_add "$R" "$4" "not quiet: a"
        ns_active "$R" "$4"
        ns_held_deliver "$R" "$4" true
        ns_count "$R" "$3"
        ns_release_claim "$R" "$5" > /dev/null
        ns_held_deliver "$R" "$5" true
        ns_count "$R" "$6"
        echo end' _ "${NS_LIB:-$REPO/lib/night_stop.sh}" "$R" "$(at 02:30)" "$(at 03:30)" "$(at 05:30)" "$(at 06:30)"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [ "${lines[-1]}" = end ]
}

@test "summary: once per night, only when the night is over or released" {
    gate 01:30
    run ns_release_claim "$R" "$(at 01:40)"; [ "$status" -eq 1 ]; [ -z "$output" ]
    msg 02:30 ashigaru2 karo info
    gate 02:31 "" "money:billing"
    run ns_release_claim "$R" "$(at 02:40)"; [ "$status" -eq 1 ]; [ -z "$output" ]
    run ns_release_claim "$R" "$(at 05:15)"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ashigaru1 subtask_1"* && "$output" == *"1 件"* && "$output" == *"money:billing"* ]]
    run ns_release_claim "$R" "$(at 05:16)"; [ "$status" -eq 1 ]
}

@test "summary and delivery still happen when the flag is turned off during the night" {
    msg 02:30 ashigaru2 karo info
    flag off
    run ns_release_claim "$R" "$(at 02:40)"; [ "$status" -eq 0 ]
    ns_held_deliver "$R" "$(at 02:41)" send
    [ -e "$BATS_TEST_TMPDIR/sent/ashigaru2.info.karo" ]
}

@test "observe: nothing is stopped or held, what would have been is recorded" {
    flag observe
    gate 02:30; [ "$status" -eq 0 ]
    msg 02:30 ashigaru1 karo info; [ "$status" -eq 0 ]
    [ "$(wc -l < "$NS_DIR/$D/would.tsv")" -eq 2 ]
    [ ! -e "$NS_DIR/$D/blocked.tsv" ] && [ ! -e "$NS_DIR/$D/held.tsv" ]
    run ns_active "$R" "$(at 02:30)"; [ "$status" -eq 1 ]
}

@test "active: on, a need night, 2:00 to 5:15, not released" {
    run ns_active "$R" "$(at 01:59)"; [ "$status" -eq 1 ]
    run ns_active "$R" "$(at 02:00)"; [ "$status" -eq 0 ]
    result "$D 03:00:00" "skip reason=in-use"
    run ns_active "$R" "$(at 03:01)"; [ "$status" -eq 1 ]
}

# night <date> <"status reason=x" | ""> [wsl_state reason lines] — one night, then the morning count
night() {
    state "" "$1 00:00"
    ns_judge "$R" "$(at 00:00 "$1")" > /dev/null
    [ -z "${3:-}" ] || ns_reason_add "$R" "$(at 03:00 "$1")" "$3"
    [ -z "$2" ] || result "$1 05:00:10" "$2"
    ns_count "$R" "$(at 06:00 "$1")"
}
Q="skip reason=not-quiet"
PANE="not quiet: a pane wrote output recently
load is not low"
TYPED="not quiet: a pane wrote output recently
a person typed recently"

@test "count: tells at 3, not at 4, again at 10; a night that was not needed does not break the row" {
    [ -z "$(night 2030-01-11 "$Q" "$PANE")" ]
    [ -z "$(night 2030-01-12 "skip reason=too-late")" ]
    disk_gain 1
    [ -z "$(night 2030-01-13 "skip reason=below-line")" ]
    disk_gain 50
    run night 2030-01-14 "$Q" "$PANE"
    [ "$output" = "notquiet 3 2030-01-14 a pane wrote output recently" ]
    local n
    for n in 15 16 17 18 19 20; do
        run night 2030-01-$n "$Q"
        [ -z "$output" ] || { echo "$n: $output"; false; }
    done
    run night 2030-01-21 "$Q"
    [ "$output" = "notquiet 10 2030-01-21 unknown" ]
    [ -z "$(ns_count "$R" "$(at 07:00 2030-01-21)")" ]
    [ "$(cat "$NS_DIR/count-on")" = "10 0" ]
}

@test "count: ok returns to 0; a night the owner was up and other reasons are not counted" {
    night 2030-01-11 "$Q"
    night 2030-01-12 "$Q"
    night 2030-01-13 "$Q" "$TYPED"
    night 2030-01-14 "skip reason=in-use"
    night 2030-01-15 "fail reason=backup"
    [ "$(cat "$NS_DIR/count-on")" = "2 0" ]
    night 2030-01-16 "ok reason=done"
    [ "$(cat "$NS_DIR/count-on")" = "0 0" ]
}

@test "count: three need nights without a RESULT line tell once" {
    night 2030-01-11 ""
    night 2030-01-12 ""
    run night 2030-01-13 ""
    [ "$output" = "norun 3 2030-01-13" ]
    run night 2030-01-14 ""
    [ -z "$output" ]
    night 2030-01-15 "$Q"
    [ "$(cat "$NS_DIR/count-on")" = "1 0" ]
}

@test "count: today's night waits for 6:00; a night missed in the morning is counted later, in order" {
    ns_judge "$R" "$(at 00:00)" > /dev/null
    result "$D 05:00:00" "$Q"
    ns_count "$R" "$(at 05:59)"
    [ ! -e "$NS_DIR/$D/counted" ]
    ns_count "$R" "$(at 00:30 2030-01-12)"
    [ -e "$NS_DIR/$D/counted" ]
    [ "$(cat "$NS_DIR/count-on")" = "1 0" ]
}

@test "count: observe keeps its own figures and tells nothing" {
    flag observe
    night 2030-01-11 "$Q"
    night 2030-01-12 "$Q"
    run night 2030-01-13 "$Q"
    [ -z "$output" ]
    [ "$(cat "$NS_DIR/count-observe")" = "3 0" ]
    [ ! -e "$NS_DIR/count-on" ]
}

@test "reasons are kept only from 3:00 to 4:59 while stopped" {
    ns_judge "$R" "$(at 00:00)" > /dev/null
    ns_reason_add "$R" "$(at 02:59)" "not quiet: a"
    ns_reason_add "$R" "$(at 05:00)" "not quiet: b"
    ns_reason_add "$R" "$(at 03:00)" "quiet"
    [ ! -e "$NS_DIR/$D/reasons.tsv" ]
    ns_reason_add "$R" "$(at 04:59)" "not quiet: c"
    [ "$(cut -f2 "$NS_DIR/$D/reasons.tsv")" = c ]
}

@test "the words and names taken from the night tool are in the tool and in wsl_state.sh" {
    local tool="$REPO/scripts/windows/compact-wsl.ps1" n
    for n in MinReclaimGB StopEveryDays SmallGainGB SmallRetryDays UsedMaxDays RootMinGB GrowTries GrowGB; do
        grep -Eq "^\\\$$n[[:space:]]*=" "$tool" || { echo "$n"; false; }
    done
    for n in not-quiet too-late; do
        grep -q "return '$n'" "$tool" || { echo "$n"; false; }
    done
    grep -q "Write-Result 'ok' 'done'" "$tool"
    grep -q 'RESULT $status reason=$reason' "$tool"
    for n in last-stop.txt 'gain-$name.txt' 'last-$($t.Name).txt' root-wsl.txt grow-fails.txt; do
        grep -qF "$n" "$tool" || { echo "$n"; false; }
    done
    grep -qF "echo \"$NS_TYPED\"" "$REPO/scripts/wsl_state.sh"
}

@test "a Windows side that never answers: unknown, or no RESULT line, within NS_IO_SEC" {
    local t0 hs="$BATS_TEST_TMPDIR/hang_stat" ht="$BATS_TEST_TMPDIR/hang_tail"
    mkdir -p "$hs" "$ht"
    # stubs that never answer in time and ignore TERM, like a process stuck in a read
    printf '#!/bin/sh\nexec 3>&-\ntrap "" TERM\n: > "%s/hung.stat"\nexec sleep 8\n' "$BATS_TEST_TMPDIR" > "$hs/stat"
    printf '#!/bin/sh\ncase "$*" in *compact.log) ;; *) exec %s "$@" ;; esac\nexec 3>&-\ntrap "" TERM\n: > "%s/hung.tail"\nexec sleep 8\n' \
        "$(command -v tail)" "$BATS_TEST_TMPDIR" > "$ht/tail"
    chmod +x "$hs/stat" "$ht/tail"
    [ "$NS_IO_SEC" -lt 5 ]

    t0=$SECONDS
    PATH="$hs:$PATH" gate 02:30
    [ "$status" -eq 0 ]
    [ $((SECONDS - t0)) -le $((NS_IO_SEC + 2)) ]
    [ -e "$BATS_TEST_TMPDIR/hung.stat" ]
    [ "$(cut -f1,4 "$NS_DIR/$D/verdict" | tr '\t' ' ')" = "unknown timeout" ]

    # the log of the night tool hangs on a need night: no RESULT line, as when it cannot be read
    judged "need estimate 50.0"
    result "$D 02:10:00" "ok reason=done"
    t0=$SECONDS
    PATH="$ht:$PATH" gate 02:30
    [ "$status" -eq 4 ]
    [ $((SECONDS - t0)) -le $((NS_IO_SEC + 2)) ]
    [ -e "$BATS_TEST_TMPDIR/hung.tail" ]
    [ ! -e "$NS_DIR/$D/released" ]
    gate 02:30
    [ "$status" -eq 0 ]
}
