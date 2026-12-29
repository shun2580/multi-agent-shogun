#!/usr/bin/env bats
# test_qc_wait.bats — tests for scripts/qc_wait.py (review waits and the idle-seats line trial, cmd_550)
#
# A root of its own with fake records: no real record is read. The window is 2027-01-05 and the watchers
# ran from 10:00 to 14:00, then again from 18:00 to 19:00 (stopped in between).
# Run: bats tests/unit/test_qc_wait.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="${QC_WAIT_UNDER_TEST:-$REPO/scripts/qc_wait.py}"
    export QC_WAIT_ROOT="$BATS_TEST_TMPDIR/root"
    R="$QC_WAIT_ROOT"
    mkdir -p "$R/logs/usage" "$R/queue/reports" "$R/queue/archive/cmds"
    TZ=Asia/Tokyo python3 - "$R" <<'EOF'
import datetime, sys
root = sys.argv[1]
T = lambda s: datetime.datetime.fromisoformat("2027-01-05T" + s)
def line(t):
    return "[%s JST %d] quiet\n" % (t.strftime("%a %b %e %H:%M:%S"), t.year)
with open(root + "/logs/inbox_watcher_karo.log", "w") as f:
    f.write(line(T("00:00")))
    for start, minutes in ((T("10:00"), 240), (T("18:00"), 60)):
        f.writelines(line(start + datetime.timedelta(minutes=m)) for m in range(minutes + 1))
EOF
    row open cmd_1 2027-01-04T23:00
    cmd cmd_1 2027-01-05T09:00 2027-01-05T11:00
}

at() { TZ=Asia/Tokyo date -d "$1" +%s; }
row() { printf '%s\t%s\t-\t1\t%s\t%s\n' "$1" "$2" "$(at 2027-01-11T08:00)" "$(at "$3")" >> "$R/logs/usage/task_usage.tsv"; }
# task <seat number> <task id> <open hh:mm> <close hh:mm, or empty>
task() {
    row open "$2" "2027-01-05T$3"
    [ -z "$4" ] || row close "$2" "2027-01-05T$4"
    printf 'task_id: %s\nstatus: done\n' "$2" > "$R/queue/reports/ashigaru$1_report_$2.yaml"
}
# judged <name> <hh:mm> <type> <qa_decision or empty> <extra result lines...>
judged() {
    {
        printf 'worker_id: gunshi\ntask_id: %s\ntimestamp: "2027-01-05T%s:00"\nresult:\n  type: %s\n' "$1" "$2" "$3"
        [ -z "$4" ] || printf '  qa_decision: %s\n' "$4"
        shift 4
        [ $# -eq 0 ] || printf '  %s\n' "$@"
    } > "$R/queue/reports/gunshi_report_$1.yaml"
}
cmd() {
    printf 'commands:\n- id: %s\n  timestamp: "%s:00+09:00"\n  status: done\n  completed_at: "%s:00+09:00"\n' \
        "$1" "$2" "$3" > "$R/queue/archive/cmds/$1.yaml"
}
tool() { python3 -I "$TOOL" --from 2027-01-05T00:00 --to 2027-01-06T00:00 --json; }
val() { python3 -c 'import json,sys; v=json.load(sys.stdin); w=v["review_wait"]; n=v["idle_notice"]; print(eval(sys.argv[1]))' "$1"; }
line() { val "[(r['all'], r['with_cmd']) for r in n['lines'] if (r['seats'], r['need'], r['minutes']) == ('$1', $2, $3)][0]"; }

@test "review waits: median, 90th, max, how many at once, a redo is a case of its own" {
    task 1 subtask_11 10:00 10:30; judged qc_11 10:40 quality_check pass "ashigaru_task_id: subtask_11"
    task 2 subtask_12 10:00 10:30; judged qc_12 11:00 quality_check fail "ashigaru_task_id: subtask_12"
    task 2 subtask_12b 11:10 11:20; judged qc_12b 11:24 quality_check pass "ashigaru_task_id: subtask_12b"
    v="$(tool)"
    [ "$(val 'w["count"]' <<< "$v")" = 3 ]
    [ "$(val 'w["wall_minutes"]' <<< "$v")" = "{'median': 10.0, 'p90': 30.0, 'max': 30.0}" ]
    [ "$(val '(w["most_waiting"], w["most_waiting_at"], w["not_pass"])' <<< "$v")" = "(2, '2027-01-05T10:30', 1)" ]
    [ "$(val 'w["longest"]["task"]' <<< "$v")" = subtask_12 ]
}

@test "review waits: time with the fleet stopped is left out of the running minutes" {
    task 1 subtask_11 13:00 13:50; judged qc_11 18:10 quality_check pass "ashigaru_task_id: subtask_11"
    v="$(tool)"
    [ "$(val '(w["wall_minutes"]["max"], w["running_minutes"]["max"], w["over_60_wall"])' <<< "$v")" = "(260.0, 20.0, 1)" ]
}

@test "the same task id given again: counted from the close after the last open before the judgment" {
    task 1 subtask_13 10:00 10:01
    task 1 subtask_13 12:00 12:10; judged qc_13 12:12 quality_check pass "ashigaru_task_id: subtask_13"
    v="$(tool)"
    [ "$(val '(w["count"], w["wall_minutes"]["max"], w["without_judgment"], w["extra_closes_merged"])' <<< "$v")" = "(1, 2.0, 1, 0)" ]
}

@test "closed twice under one open: one case from the first close" {
    task 1 subtask_13 10:00 10:10; row close subtask_13 2027-01-05T10:20
    judged qc_13 10:30 quality_check pass "ashigaru_task_id: subtask_13"
    v="$(tool)"
    [ "$(val '(w["count"], w["wall_minutes"]["max"], w["extra_closes_merged"])' <<< "$v")" = "(1, 20.0, 1)" ]
}

@test "what counts as a judgment: covers, a list, qa_decision of another type; not supersedes or a passing mention" {
    task 1 subtask_21 10:00 10:10
    task 2 subtask_22 10:00 10:10
    task 3 subtask_23 10:00 10:10
    task 4 subtask_24 10:00 10:10
    task 5 subtask_25 10:00 10:10
    task 6 subtask_26 10:00 10:10
    judged qc_21 10:20 quality_check pass "ashigaru_task_id: [subtask_21]" "covers: 'subtask_22 too'"
    judged look_23 10:20 evaluation pass "ashigaru_task_id:" "- subtask_23"
    judged qc_24 10:20 quality_check pass
    judged sup 10:20 quality_check pass "supersedes:" "- subtask_25"
    judged memo 10:20 analysis "" "ashigaru_task_id: subtask_26"
    v="$(tool)"
    [ "$(val '(w["count"], w["without_judgment"])' <<< "$v")" = "(4, 2)" ]
}

@test "idle notices: after M minutes, then every 30; open commands are counted apart" {
    v="$(tool)"   # nobody holds a task; cmd_1 is open 09:00-11:00
    [ "$(line '1〜7' 4 15 <<< "$v")" = "(10, 2)" ]   # 10:15..13:45 (8) and 18:15, 18:45
    [ "$(line '1〜7' 4 10 <<< "$v")" = "(10, 2)" ]
    [ "$(val 'n["sent"]' <<< "$v")" = "{'notify': 0, 'observe': 0}" ]
}

@test "idle notices: the line on seats decides, and a dispatch within 15 minutes is marked" {
    for n in 1 2 3 4; do task $n subtask_3$n 10:00 13:59; done   # seats 5-7 free: three of seven, two of six
    task 5 subtask_35 10:20 10:25
    task 6 subtask_36 12:00 12:00   # a later dispatch that no open-command notice is followed by
    v="$(tool)"
    # 1-7, 3 seats, 10 min: 10:10, then (task at 10:20-10:25 breaks the run) 10:35..13:35, then 18:10, 18:40
    [ "$(line '1〜7' 3 10 <<< "$v")" = "(10, 2)" ]
    [ "$(line '1〜6' 2 15 <<< "$v")" = "(10, 2)" ]
    # of the two with an open command only 10:10 is followed by a dispatch (10:20)
    [ "$(val '[r["followed_percent"] for r in n["lines"] if (r["seats"], r["need"], r["minutes"]) == ("1〜7", 3, 10)][0]' <<< "$v")" = 50.0 ]
    # four of seven is only reached after 13:59 (one minute) and in the second stretch
    [ "$(line '1〜7' 4 15 <<< "$v")" = "(2, 0)" ]
}

@test "notices really sent are counted from the coordinator's log" {
    printf '[Tue Jan  5 12:00:00 JST 2027] [IDLE-SEATS] notify agent=karo idle=5\n[Tue Jan  5 12:30:00 JST 2027] [IDLE-SEATS] observe agent=karo idle=5\n[Tue Jan  5 12:31:00 JST 2027] [IDLE-SEATS] notify(undecidable) agent=karo\n' \
        >> "$R/logs/inbox_watcher_karo.log"
    [ "$(tool | val 'n["sent"]')" = "{'notify': 1, 'observe': 1}" ]
}

@test "reads only: nothing is written under the root or beside the tool" {
    task 1 subtask_11 10:00 10:30; judged qc_11 10:40 quality_check pass "ashigaru_task_id: subtask_11"
    before="$(cd "$R" && find . -type f -exec sha256sum {} + | sort)"
    caches="$(find "$(dirname "$TOOL")" -name '*.pyc' | wc -l)"
    python3 -I "$TOOL" --from 2027-01-05T00:00 --to 2027-01-06T00:00 > /dev/null
    [ "$(cd "$R" && find . -type f -exec sha256sum {} + | sort)" = "$before" ]
    [ "$(find "$(dirname "$TOOL")" -name '*.pyc' | wc -l)" = "$caches" ]
}

@test "no record, no value: a missing log or ledger ends with 1 and says why" {
    rm "$R/queue/archive/cmds/cmd_1.yaml"
    run tool
    [ "$status" -eq 1 ]
    [[ "$output" == *"qc_wait:"* ]]
    cmd cmd_1 2027-01-05T09:00 2027-01-05T11:00
    : > "$R/logs/usage/task_usage.tsv"
    run tool
    [ "$status" -eq 1 ]
    [[ "$output" == *"task_usage.tsv"* ]]
    run python3 -I "$TOOL" --from 2027-01-05T00:00
    [ "$status" -eq 2 ]
}
