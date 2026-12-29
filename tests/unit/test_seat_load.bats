#!/usr/bin/env bats
# test_seat_load.bats — tests for scripts/seat_load.py (the week before and after a change of a seat, cmd_547)
#
# A root of its own with fake records and a fake inbox_write.sh: nothing is sent and no real record is read.
# The seat was changed at 2027-01-12 00:00, so the paper is due from 2027-01-19 00:00.
#   week before (01-05..01-12): running 10:00-12:00 on 01-05. ashigaru1-6 hold 09:00-11:00 (only 10:00 on is
#                               running time), ashigaru7 holds 10:30-11:30
#   week after  (01-12..01-19): running 10:00-14:00 on 01-13. all seven hold 10:00-13:00
# Run: bats tests/unit/test_seat_load.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="${SEAT_LOAD_UNDER_TEST:-$REPO/scripts/seat_load.py}"
    export SEAT_LOAD_ROOT="$BATS_TEST_TMPDIR/root"
    SENT="$BATS_TEST_TMPDIR/sent"
    PAPER="$SEAT_LOAD_ROOT/queue/reports/cmd547_compare.md"
    ARMED="$SEAT_LOAD_ROOT/logs/seat_load/armed.json"
    TSV="$SEAT_LOAD_ROOT/logs/usage/task_usage.tsv"
    mkdir -p "$SEAT_LOAD_ROOT/logs/usage" "$SEAT_LOAD_ROOT/queue/reports" "$SEAT_LOAD_ROOT/scripts"
    cat > "$SEAT_LOAD_ROOT/scripts/inbox_write.sh" <<EOF
rc=\$(cat "$BATS_TEST_TMPDIR/send_rc" 2>/dev/null || echo 0)
[ "\$rc" = 0 ] || exit "\$rc"
printf '=== to=%s type=%s from=%s\n%s\n' "\$1" "\$3" "\$4" "\$2" >> "$SENT"
EOF
    records
}

records() {
    TZ=Asia/Tokyo python3 - "$SEAT_LOAD_ROOT" <<'EOF'
import collections, datetime, sys
root = sys.argv[1]
T = lambda s: datetime.datetime.fromisoformat("2027-" + s)
beats = collections.defaultdict(list)
def beat(agent, t, tail="quiet"):
    beats[agent].append((t, "[%s JST %d] %s\n" % (t.strftime("%a %b %e %H:%M:%S"), t.year, tail)))
beat("karo", T("01-05T00:00"))
for start, minutes in ((T("01-05T10:00"), 120), (T("01-13T10:00"), 240)):
    for m in range(minutes + 1):
        beat("karo", start + datetime.timedelta(minutes=m))
w1, w2, w3 = (int(T(d + "T08:00").timestamp()) for d in ("01-11", "01-18", "01-25"))
rows = []
def row(event, t, tid, used, resets):
    rows.append((int(t.timestamp()), "%s\t%s\t%s\t%d\t%d\t%d\n" % (
        event, tid, "L3" if event == "open" else "-", used, resets, t.timestamp())))
row("open", T("01-04T23:00"), "cmd_1", 10, w1)
def task(seat, tid, start, end, used, resets, watched=True):
    row("open", T(start), tid, used[0], resets)
    if watched:
        beat("ashigaru%d" % seat, T(start), "[STALLED-TASK] track agent=ashigaru%d task=%s status=assigned x" % (seat, tid))
    if end:
        row("close", T(end), tid, used[1], resets)
for n in range(1, 7):
    task(n, "subtask_1%d" % n, "01-05T09:00", "01-05T11:00", (10, 15), w1)
task(7, "subtask_17", "01-05T10:30", "01-05T11:30", (12, 14), w1)
for n in range(1, 8):
    task(n, "subtask_2%d" % n, "01-13T10:00", "01-13T13:00", (20, 30), w2)
for agent, lines in beats.items():
    with open("%s/logs/inbox_watcher_%s.log" % (root, agent), "w") as f:
        f.writelines(line for _, line in sorted(lines))
with open(root + "/logs/usage/task_usage.tsv", "w") as f:
    f.writelines(line for _, line in sorted(rows))
EOF
}

tool() { python3 -I "$TOOL" "$@"; }
sends() { if [ -f "$SENT" ]; then grep -c '^=== ' "$SENT"; else echo 0; fi; }
at_epoch() { TZ=Asia/Tokyo date -d "2027-$1" +%s; }
add_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" - "$3" "$4" "$(at_epoch "$5")" >> "$TSV"; }
val() { python3 -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
before() { tool --from 2027-01-05T00:00 --to 2027-01-12T00:00 --json; }
after() { tool --from 2027-01-12T00:00 --to 2027-01-19T00:00 --json; }
armed() { tool arm --since 2027-01-12T00:00 > /dev/null; }

@test "the two weeks: running time, the hours with every seat held, the usage points" {
    b="$(before)"
    [ "$(val 'v["running_hours"]' <<< "$b")" = 2.0 ]
    [ "$(val 'v["full_7"]' <<< "$b")" = "{'hours': 0.5, 'percent': 25.0}" ]
    [ "$(val 'v["full_1to6"]' <<< "$b")" = "{'hours': 1.0, 'percent': 50.0}" ]
    [ "$(val 'v["usage"]["points"]' <<< "$b")" = 5.0 ]
    [ "$(val '(v["tasks_given"], v["cmds"], v["tasks_unknown_seat"], v["tasks_without_close"])' <<< "$b")" = "(7, 7, 0, 0)" ]
    a="$(after)"
    [ "$(val 'v["running_hours"]' <<< "$a")" = 4.0 ]
    [ "$(val 'v["full_7"]' <<< "$a")" = "{'hours': 3.0, 'percent': 75.0}" ]
    [ "$(val 'v["usage"]["points"]' <<< "$a")" = 30.0 ]
}

@test "the same values whatever the TZ of the caller" {
    [ "$(TZ=UTC before)" = "$(TZ=America/New_York before)" ]
    [ "$(TZ=UTC before | val 'v["full_7"]["hours"]')" = 0.5 ]
}

@test "usage: a small step back is not counted twice, a drop in the week starts from 0, an old week is left out" {
    : > "$BATS_TEST_TMPDIR/keep"
    add_row close cmd_2 29 "$(at_epoch 01-18T08:00)" 01-13T13:10   # 1 point back
    add_row close cmd_2 31 "$(at_epoch 01-18T08:00)" 01-13T13:11   # 1 point above the high (30)
    add_row close cmd_2 99 "$(at_epoch 01-11T08:00)" 01-13T13:12   # a seat that still holds last week
    add_row close cmd_2 2 "$(at_epoch 01-18T08:00)" 01-13T13:13    # given back in the middle of the week
    add_row close cmd_2 6 "$(at_epoch 01-18T08:00)" 01-13T13:14
    a="$(after)"
    [ "$(val 'v["usage"]["points"]' <<< "$a")" = 37.0 ]           # 31 + 6
    [ "$(val 'v["usage"]["mid_week_resets"]' <<< "$a")" = 1 ]
}

@test "a task with no close ends at the time of its report, or at the next task of the seat" {
    sed -i '/^close\tsubtask_27\t/d;/^close\tsubtask_26\t/d' "$TSV"
    printf 'task_id: subtask_27\ntimestamp: "2027-01-13T11:00:00"\n' > "$SEAT_LOAD_ROOT/queue/reports/ashigaru7_report_subtask_27.yaml"
    add_row open subtask_36 30 "$(at_epoch 01-18T08:00)" 01-13T12:00
    printf '[Wed Jan 13 12:00:00 JST 2027] track agent=ashigaru6 task=subtask_36 status=assigned x\n' \
        >> "$SEAT_LOAD_ROOT/logs/inbox_watcher_ashigaru6.log"
    add_row close subtask_36 30 "$(at_epoch 01-18T08:00)" 01-13T12:30
    a="$(after)"
    [ "$(val 'v["full_7"]["hours"]' <<< "$a")" = 1.0 ]            # ashigaru7 ends at 11:00
    [ "$(val 'v["seat_percent"]["ashigaru6"]' <<< "$a")" = 62.5 ]  # 10:00-12:00 and 12:00-12:30 of 4 h
    [ "$(val 'v["tasks_without_close"]' <<< "$a")" = 2 ]
}

@test "the seat of a task not seen by the watcher comes from its report, else it is counted as unknown" {
    sed -i '/task=subtask_27 /d;/task=subtask_26 /d' "$SEAT_LOAD_ROOT"/logs/inbox_watcher_ashigaru*.log
    : > "$SEAT_LOAD_ROOT/queue/reports/ashigaru7_report_subtask_27.yaml"
    a="$(after)"
    [ "$(val 'v["seat_percent"]["ashigaru7"]' <<< "$a")" = 75.0 ]
    [ "$(val 'v["seat_percent"]["ashigaru6"]' <<< "$a")" = 0.0 ]
    [ "$(val 'v["tasks_unknown_seat"]' <<< "$a")" = 1 ]
}

@test "not armed: nothing is read, written or sent" {
    run tool due --now 2027-03-01T08:00
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -e "$SEAT_LOAD_ROOT/logs/seat_load" ]
    [ ! -e "$PAPER" ]
    [ "$(sends)" = 0 ]
}

@test "before 7 days have passed: no paper and no message" {
    armed
    for now in 2027-01-12T07:30 2027-01-18T07:30 2027-01-18T23:59; do
        run tool due --now "$now"
        [ "$status" -eq 0 ]
    done
    [ ! -e "$PAPER" ]
    [ "$(sends)" = 0 ]
}

@test "from the 7th day: the paper and one message to the karo, and never a second time" {
    armed
    run tool due --now 2027-01-19T07:30
    [ "$status" -eq 0 ]
    [ "$(sends)" = 1 ]
    grep -q '^=== to=karo type=info from=seat_load$' "$SENT"
    grep -q '前 0.5 h(25%) 後 3 h(75%)' "$SENT"
    grep -q '| 足軽1〜7 が全員埋まっていた時間(h) | 0.5 | 3.0 | +2.5 |' "$PAPER"
    grep -q '| 週の使用量の増えた分(点) | 5.0 | 30.0 | +25 |' "$PAPER"
    grep -q '席替え(足軽7 を Haiku から Sonnet へ)だけのせいとは言えない' "$PAPER"
    for now in 2027-01-19T07:31 2027-01-20T07:30 2027-03-01T07:30; do
        tool due --now "$now"
    done
    [ "$(sends)" = 1 ]
}

@test "days with nothing running: the paper comes once on the next day that runs, for the same two weeks" {
    armed
    tool due --now 2027-02-10T07:30
    tool due --now 2027-02-11T07:30
    [ "$(sends)" = 1 ]
    grep -q '替えた後の 7 日: 2027-01-12T00:00 〜 2027-01-19T00:00' "$PAPER"
}

@test "a record that cannot be read is told: once a day, and the paper comes when it can be read again" {
    armed
    mv "$TSV" "$TSV.away"
    run tool due --now 2027-01-19T07:30
    [ "$status" -eq 0 ]
    [ "$(sends)" = 1 ]
    grep -q 'task_usage.tsv が読めない' "$SENT"
    tool due --now 2027-01-19T09:00
    [ "$(sends)" = 1 ]
    tool due --now 2027-01-20T07:30
    [ "$(sends)" = 2 ]
    [ ! -e "$PAPER" ]
    mv "$TSV.away" "$TSV"
    tool due --now 2027-01-21T07:30
    [ "$(sends)" = 3 ]
    [ -s "$PAPER" ]
}

@test "a broken armed.json, missing watcher records and records that do not reach are all told" {
    mkdir -p "$SEAT_LOAD_ROOT/logs/seat_load"
    echo 'not json' > "$ARMED"
    run tool due --now 2027-01-19T07:30
    [ "$status" -eq 0 ]
    grep -q 'armed.json が読めない' "$SENT"
    tool arm --since 2027-01-12T00:00 --replace
    mkdir "$BATS_TEST_TMPDIR/away"
    mv "$SEAT_LOAD_ROOT"/logs/inbox_watcher_*.log "$BATS_TEST_TMPDIR/away/"
    tool due --now 2027-01-20T07:30
    grep -q '見張りの記録 logs/inbox_watcher_\*.log が無い' "$SENT"
    mv "$BATS_TEST_TMPDIR"/away/*.log "$SEAT_LOAD_ROOT/logs/"
    tool arm --since 2027-01-11T00:00 --replace                   # the week before would start before the records
    tool due --now 2027-01-21T07:30
    grep -q '見張りの記録が窓の頭 2027-01-04T00:00 に届かない' "$SENT"
    [ "$(sends)" = 3 ]
    [ ! -e "$PAPER" ]
}

@test "a message that cannot be sent ends with 1 and is sent on the next call" {
    armed
    echo 1 > "$BATS_TEST_TMPDIR/send_rc"
    run tool due --now 2027-01-19T07:30
    [ "$status" -eq 1 ]
    ! grep -q sent "$ARMED" || false
    echo 0 > "$BATS_TEST_TMPDIR/send_rc"
    run tool due --now 2027-01-20T07:30
    [ "$status" -eq 0 ]
    [ "$(sends)" = 1 ]
}

@test "arm is taken once; --replace gives another time; a bad time is refused" {
    armed
    run tool arm --since 2027-01-13T00:00
    [ "$status" -eq 1 ]
    grep -q '2027-01-12T00:00' "$ARMED"
    run tool arm --since 2027-01-13T00:00 --replace
    [ "$status" -eq 0 ]
    grep -q '2027-01-13T00:00' "$ARMED"
    run tool arm --since tonight --replace
    [ "$status" -eq 1 ]
    grep -q '2027-01-13T00:00' "$ARMED"
    run tool arm
    [ "$status" -eq 2 ]
}

@test "arm warns when the running daily loop is older than the script that calls this tool" {
    mkdir -p "$SEAT_LOAD_ROOT/logs/schedule_daily" "$SEAT_LOAD_ROOT/scripts/factory"
    echo 1 > "$SEAT_LOAD_ROOT/logs/schedule_daily/loop.pid"
    : > "$SEAT_LOAD_ROOT/scripts/factory/schedule-daily"
    touch -d '2027-01-01 00:00' "$SEAT_LOAD_ROOT/logs/schedule_daily/loop.pid"
    touch -d '2027-01-02 00:00' "$SEAT_LOAD_ROOT/scripts/factory/schedule-daily"
    run tool arm --since 2027-01-12T00:00
    [[ "$output" == *"起こし直さないと比べは出ない"* ]]
    touch -d '2027-01-03 00:00' "$SEAT_LOAD_ROOT/logs/schedule_daily/loop.pid"
    run tool arm --since 2027-01-12T00:00 --replace
    [[ "$output" != *"起こし直さない"* ]]
}

@test "a task still held at the end of the window counts as held, not as one with no close record" {
    sed -i '/^close\tsubtask_27\t/d' "$TSV"
    a="$(after)"
    [ "$(val 'v["seat_percent"]["ashigaru7"]' <<< "$a")" = 100.0 ]
    [ "$(val 'v["tasks_without_close"]' <<< "$a")" = 0 ]
}
