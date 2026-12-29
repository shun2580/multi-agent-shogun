#!/usr/bin/env bats
# schedule_guard.bats — tests for scripts/factory/schedule-guard (the watcher of the morning time-keeper)
# and for the marks schedule-daily leaves for it.
#
# The reader and the notice command are fakes under the git-ignored .work/ directory; the clock
# is faked with SCHEDULE_DAILY_NOW. Nothing is sent and nothing is contacted. The time-keeper
# loops started here are real processes (that is what the guard looks at) and are ended through
# the stop file; teardown ends any that is left.
#
# Run: bats tests/factory/schedule_guard.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    # SCHEDULE_*_UNDER_TEST name other files to test (the next versions before they replace the live ones)
    DAILY="${SCHEDULE_DAILY_UNDER_TEST:-$REPO/scripts/factory/schedule-daily}"
    GUARD="${SCHEDULE_GUARD_UNDER_TEST:-$REPO/scripts/factory/schedule-guard}"

    mkdir -p "$REPO/.work/cmd400"
    BASE="$(mktemp -d "$REPO/.work/cmd400/schedule_guard_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    export SCHEDULE_DAILY_STATE="$BASE/state"
    export SCHEDULE_DAILY_READER="$BASE/reader"
    export SCHEDULE_DAILY_NTFY="$BASE/ntfy"
    export SCHEDULE_GUARD_NTFY="$BASE/ntfy"
    export SCHEDULE_DAILY_TIME="07:30"
    export SCHEDULE_DAILY_INTERVAL=1
    # no registry by default (the whole run is watched at the default time); registry_of writes one
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
    # the public road of schedule-watch (--times lists its repositories when the real flag is on): an empty list
    printf 'repos: []\n' > "$BASE/public_watch.yaml"
    export SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST="$BASE/public_watch.yaml"
    # the list of the products comes from the real schedule-watch --times over the fake registry above: named here,
    # because a run whose state lives elsewhere calls no tool of the repo by itself (see "real()")
    export SCHEDULE_DAILY_TIMES="$REPO/scripts/factory/schedule-watch"
    export SCHEDULE_GUARD_WAIT_SEC=0
    export SCHEDULE_GUARD_FIRST_DELAY=0
    export SCHEDULE_GUARD_INTERVAL=1
    # cmd_449: the older tests look at a loop that started seconds ago and mean "a loop that has been running";
    # they switch the two settle-in waits off. The tests of the waits themselves set them (see "cmd_449" below).
    export SCHEDULE_GUARD_CATCHUP_SEC=0
    export SCHEDULE_DAILY_GUARD_WAIT_SEC=0
    # cmd_481: the loops of these tests never call the real worktree-gc (it would read the real settings and GitHub)
    export SCHEDULE_DAILY_WORKTREE_GC="$BASE/no-such-worktree-gc"
    # cmd_541: nor may the loop under test start the real cleanups of .work
    export SCHEDULE_DAILY_TASK_GC="$BASE/no-such-task-gc"
    export SCHEDULE_DAILY_WORK_GC="$BASE/no-such-work-gc"
    # the Docker clean-up: the real one is never called (it would read the real settings and Docker)
    export SCHEDULE_DAILY_DOCKER_GC="$BASE/no-such-docker-gc"
    export SCHEDULE_DAILY_STORAGE_NOTICE="$BASE/no-such-storage-notice"
    # cmd_485: nor the real volume alert (it would read the real settings and dashboard)
    export SCHEDULE_DAILY_VOLUME_ALERT="$BASE/no-such-volume-alert"
    export SCHEDULE_DAILY_IMAGE_WATCH="$BASE/no-such-image-watch"
    # nor the real test-duty watch (it would read the real settings and GitHub)
    export SCHEDULE_DAILY_TEST_DUTY="$BASE/no-such-test-duty-watch"
    export SCHEDULE_DAILY_TMP_CLEAN="$BASE/no-such-tmp-clean"
    # the copy of the conversation records: the real one is never called
    export SCHEDULE_DAILY_SESSION_ARCHIVE="$BASE/no-such-session-archive"
    # cmd_541: nor the cleanup of the copies of finished work
    export SCHEDULE_DAILY_FINISHED_COPIES="$BASE/no-such-finished-copies"
    # nor the watcher of the cleanup jobs (it has its own tests)
    export SCHEDULE_DAILY_JOB_WATCH="$BASE/no-such-job-watch"
    # the second record of the notices: the one of this tree, in a place of this test
    export SCHEDULE_DAILY_NOTICE_CAP="$REPO/scripts/notice_cap.py" NOTICE_CAP_SPARE="$BASE/spare"
    # the used space of the disk: the real one is never called (with its flag on it would message the real inbox)
    export SCHEDULE_DAILY_TOTAL_CAP="$BASE/no-such-total-cap"

    cat > "$BASE/reader" <<EOF
#!/usr/bin/env bash
echo run >> "$BASE/runs"
exit \$(cat "$BASE/reader_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/reader"
    # fake notice: appends its text to a file; fails when $BASE/ntfy_fail exists
    cat > "$BASE/ntfy" <<EOF
#!/usr/bin/env bash
[ -f "$BASE/ntfy_fail" ] && exit 1
printf '%s\n' "\$1" >> "$BASE/notices"
EOF
    chmod +x "$BASE/ntfy"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        printf 'stop\n' > "$BASE/state/stop" 2>/dev/null || true
        printf 'stop\n' > "$BASE/state/guard_stop" 2>/dev/null || true
        for _ in 1 2 3 4 5 6; do
            pgrep -f "$BASE" >/dev/null 2>&1 || break
            sleep 1
        done
        # a test that failed half way leaves its loops: wait for everything it started, whatever its name.
        # The loop clears its stop file when it starts, so a stop written before that is lost: write it again each second.
        for pid in $(jobs -p); do
            for _ in 1 2 3 4 5 6 7 8 9 10; do
                case "$(ps -o stat= -p "$pid" 2>/dev/null)" in ''|Z*) break ;; esac
                printf 'stop\n' > "$BASE/state/guard_stop" 2>/dev/null || true
                printf 'stop\n' > "$BASE/state/stop" 2>/dev/null || true
                sleep 1
            done
        done
        rm -rf -- "${BASE:?}"
    fi
}

notices() { if [ -f "$BASE/notices" ]; then wc -l < "$BASE/notices" | tr -d ' '; else echo 0; fi; }

# a healthy time-keeper: a real loop at a fake 08:00 on the given day (it runs the reader once)
healthy_loop() {
    SCHEDULE_DAILY_NOW="${1:-2026-12-07} 08:00" "$DAILY" --loop &
    LOOP_PID=$!
    sleep 2.5
}
end_loop() {
    "$DAILY" --stop >/dev/null
    wait "$LOOP_PID" 2>/dev/null || true
}

@test "the time-keeper leaves a mark for every run: time, date, exit code, result" {
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$DAILY" --tick
    [ -s "$SCHEDULE_DAILY_STATE/last_run_at" ]
    grep -q ' date=2026-12-07 rc=0 result=green$' "$SCHEDULE_DAILY_STATE/runs.log"
    echo 1 > "$BASE/reader_rc"
    SCHEDULE_DAILY_NOW="2026-12-08 08:00" "$DAILY" --tick
    grep -q ' date=2026-12-08 rc=1 result=not-green$' "$SCHEDULE_DAILY_STATE/runs.log"
    echo 3 > "$BASE/reader_rc"
    SCHEDULE_DAILY_NOW="2026-12-09 08:00" "$DAILY" --tick
    grep -q ' date=2026-12-09 rc=3 result=failed$' "$SCHEDULE_DAILY_STATE/runs.log"
    [ "$(wc -l < "$SCHEDULE_DAILY_STATE/runs.log" | tr -d ' ')" = "3" ]
}

@test "all well (loop alive, today's run green): the guard says nothing and keeps no alert" {
    healthy_loop
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" run "$GUARD" --check
    [ "$status" -eq 0 ]
    SCHEDULE_DAILY_NOW="2026-12-07 23:00" run "$GUARD" --check
    [ "$(notices)" = "0" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/ALERT" ]
    end_loop
}

@test "exit 1 of the reader (not green, it told the owner itself) is normal for the guard too" {
    echo 1 > "$BASE/reader_rc"
    healthy_loop
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    [ "$(notices)" = "0" ]
    end_loop
}

@test "no run mark: silent until the set time + grace, then one notice" {
    healthy_loop 2026-12-06   # the loop's own run is yesterday's mark; today (12-07) has none
    SCHEDULE_DAILY_NOW="2026-12-07 09:29" "$GUARD" --check
    [ "$(notices)" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 09:30" "$GUARD" --check
    [ "$(notices)" = "1" ]
    grep -q 'no run of the morning reader today (2026-12-07)' "$BASE/notices"
    grep -q '^no-run-today since=' "$SCHEDULE_DAILY_STATE/ALERT"
    end_loop
}

@test "the same lack is told once a day, not every check; the next day it is told again" {
    healthy_loop 2026-12-06
    for t in "09:30" "09:35" "12:00" "23:59"; do
        SCHEDULE_DAILY_NOW="2026-12-07 $t" "$GUARD" --check
    done
    [ "$(notices)" = "1" ]
    for t in "09:30" "15:00"; do
        SCHEDULE_DAILY_NOW="2026-12-08 $t" "$GUARD" --check
    done
    [ "$(notices)" = "2" ]
    end_loop
}

@test "a run that failed (exit 2) is told; exit 3 (its own notice could not be sent) is named" {
    echo 3 > "$BASE/reader_rc"
    touch "$BASE/ntfy_fail"          # the time-keeper's own notice fails too, as it would for exit 3
    healthy_loop
    rm -f "$BASE/ntfy_fail"
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    [ "$(notices)" = "1" ]
    grep -q 'failed (exit 3: its own notice could not be sent)' "$BASE/notices"
    end_loop
    echo 2 > "$BASE/reader_rc"
    SCHEDULE_DAILY_NOW="2026-12-08 08:00" "$DAILY" --tick
    SCHEDULE_DAILY_NOW="2026-12-08 08:05" "$GUARD" --check
    grep -q 'failed (exit 2)' "$BASE/notices"
}

@test "the loop is gone (no process): told" {
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$DAILY" --tick     # a mark, but no loop was ever alive
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    [ "$(notices)" = "1" ]
    grep -q 'has no live process' "$BASE/notices"
}

@test "the loop that died (stale loop.pid) is told" {
    healthy_loop
    end_loop                                  # it ends; loop.pid still names its old pid
    printf 'run\n' > "$SCHEDULE_DAILY_STATE/stop"
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    grep -q 'has no live process' "$BASE/notices"
}

@test "the loop stopped on purpose (stop file) is told" {
    healthy_loop
    "$DAILY" --stop >/dev/null
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    grep -q 'is stopped (its stop file says stop)' "$BASE/notices"
    wait "$LOOP_PID" 2>/dev/null || true
}

@test "an alive loop that stopped ticking (old heartbeat) is told as hung" {
    healthy_loop
    # the loop rewrites the heartbeat every second: end it first so the old value stays, keep loop.pid alive via a stand-in
    end_loop
    mkdir -p "$BASE/standin"
    printf '#!/usr/bin/env bash\nsleep 4\n' > "$BASE/standin/schedule-daily"
    chmod +x "$BASE/standin/schedule-daily"
    "$BASE/standin/schedule-daily" --loop &
    STANDIN=$!
    echo "$STANDIN" > "$SCHEDULE_DAILY_STATE/loop.pid"
    # cmd_449: a loop that made at least one cycle (heartbeat newer than its loop.pid) and then stopped ticking
    touch -d "@$(( $(date +%s) - 4000 ))" "$SCHEDULE_DAILY_STATE/loop.pid"
    echo "$(( $(date +%s) - 3000 ))" > "$SCHEDULE_DAILY_STATE/heartbeat"
    printf 'run\n' > "$SCHEDULE_DAILY_STATE/stop"
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    grep -q 'is alive but has not ticked' "$BASE/notices"
    wait "$STANDIN" 2>/dev/null || true
}

@test "a new kind of problem the same day is told in its own notice" {
    healthy_loop 2026-12-06
    SCHEDULE_DAILY_NOW="2026-12-07 09:30" "$GUARD" --check
    [ "$(notices)" = "1" ]
    "$DAILY" --stop >/dev/null
    wait "$LOOP_PID" 2>/dev/null || true
    SCHEDULE_DAILY_NOW="2026-12-07 10:00" "$GUARD" --check
    [ "$(notices)" = "2" ]
    grep -q 'is stopped' "$BASE/notices"
    SCHEDULE_DAILY_NOW="2026-12-07 10:05" "$GUARD" --check
    [ "$(notices)" = "2" ]
}

@test "when the problem is gone the alert file goes; a notice that cannot be sent is kept and retried" {
    export SCHEDULE_GUARD_RETRY_MIN=0
    healthy_loop 2026-12-06
    touch "$BASE/ntfy_fail"
    SCHEDULE_DAILY_NOW="2026-12-07 09:30" "$GUARD" --check
    [ "$(notices)" = "0" ]
    [ -s "$SCHEDULE_DAILY_STATE/ALERT" ]
    grep -q 'NOTICE NOT SENT' "$SCHEDULE_DAILY_STATE/schedule_guard.log"
    rm -f "$BASE/ntfy_fail"
    SCHEDULE_DAILY_NOW="2026-12-07 09:35" "$GUARD" --check          # retried, now it goes out
    [ "$(notices)" = "1" ]
    SCHEDULE_DAILY_NOW="2026-12-07 09:40" "$GUARD" --check
    [ "$(notices)" = "1" ]
    # the reader finally runs: the alert clears
    end_loop      # the loop of 12-06 would write its older day back over the mark of the run below
    SCHEDULE_DAILY_NOW="2026-12-07 10:00" "$DAILY" --force
    healthy_loop  # a loop on the same day: today is marked, so it does not run the reader again
    SCHEDULE_DAILY_NOW="2026-12-07 10:05" "$GUARD" --check
    [ ! -e "$SCHEDULE_DAILY_STATE/ALERT" ]
    end_loop
}

@test "a failed send is not retried before the retry window" {
    export SCHEDULE_GUARD_RETRY_MIN=30
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$DAILY" --tick
    touch "$BASE/ntfy_fail"
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    rm -f "$BASE/ntfy_fail"
    SCHEDULE_DAILY_NOW="2026-12-07 08:06" "$GUARD" --check
    [ "$(notices)" = "0" ]
}

@test "--at-start: the days missed while the camp was down are told once (the reader's last run is before yesterday)" {
    healthy_loop 2026-12-03
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" run "$GUARD" --at-start
    grep -q 'did not run since 2026-12-03' "$BASE/notices"
    SCHEDULE_DAILY_NOW="2026-12-07 08:01" "$GUARD" --at-start
    n="$(grep -c 'did not run since' "$BASE/notices")"
    [ "$n" = "1" ]
    end_loop
}

@test "--at-start: last run yesterday is not a gap" {
    healthy_loop 2026-12-06
    SCHEDULE_DAILY_NOW="2026-12-07 07:00" "$GUARD" --at-start
    [ "$(notices)" = "0" ]
    end_loop
}

@test "the guard loop: one at a time, checks, and ends on its stop file without leaving its pid" {
    healthy_loop 2026-12-06
    SCHEDULE_DAILY_NOW="2026-12-07 10:00" "$GUARD" --loop &
    G1=$!
    # wait for the first cycle instead of a fixed time: under load the loop may not have started yet
    for _ in $(seq 300); do [ "$(notices)" != "0" ] && break; sleep 0.1; done
    SCHEDULE_DAILY_NOW="2026-12-07 10:00" run timeout 5 "$GUARD" --loop
    [ "$status" -eq 0 ]
    [ "$(notices)" = "1" ]                    # the loop found today's lack and told it once
    # each cycle writes the heartbeat as "date +%s > file": the file is empty while date starts, longer under load
    for _ in $(seq 300); do [ -s "$SCHEDULE_DAILY_STATE/guard_heartbeat" ] && break; sleep 0.1; done
    [ -s "$SCHEDULE_DAILY_STATE/guard_heartbeat" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/guard.pid")" = "$G1" ]
    "$GUARD" --stop >/dev/null
    wait "$G1"
    [ ! -e "$SCHEDULE_DAILY_STATE/guard.pid" ]
    end_loop
}

@test "the time-keeper tells once a day when the guard's process died (stale guard.pid), and not for a guard stopped on purpose" {
    # a stale guard.pid: its process is gone
    mkdir -p "$SCHEDULE_DAILY_STATE"
    echo 999999 > "$SCHEDULE_DAILY_STATE/guard.pid"
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$DAILY" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 08:01" "$DAILY" --tick
    [ "$(notices)" = "1" ]
    grep -q 'schedule-guard, which watches' "$BASE/notices"
    # a guard stopped on purpose removed its pid file: no notice the next day
    rm -f "$SCHEDULE_DAILY_STATE/guard.pid"
    SCHEDULE_DAILY_NOW="2026-12-08 08:00" "$DAILY" --tick
    [ "$(notices)" = "1" ]
}

@test "the live chain: stopping the time-keeper makes the guard loop send its notice" {
    healthy_loop
    SCHEDULE_DAILY_NOW="2026-12-07 08:30" "$GUARD" --loop &
    G1=$!
    sleep 2.5
    [ "$(notices)" = "0" ]                    # healthy: silent
    "$DAILY" --stop >/dev/null
    wait "$LOOP_PID" 2>/dev/null || true
    sleep 3
    [ "$(notices)" = "1" ]
    grep -q 'schedule-guard: the time-keeper (schedule-daily) is stopped' "$BASE/notices"
    "$GUARD" --stop >/dev/null
    wait "$G1"
}

@test "no secret value is written into the state" {
    export NTFY_TOPIC="topic-should-never-appear"
    healthy_loop 2026-12-06
    SCHEDULE_DAILY_NOW="2026-12-07 09:30" "$GUARD" --check
    ! grep -rq "topic-should-never-appear" "$SCHEDULE_DAILY_STATE" "$BASE/notices" || false
    end_loop
}

@test "bad settings are refused with exit 2" {
    SCHEDULE_DAILY_TIME="7:30" run "$GUARD" --check
    [ "$status" -eq 2 ]
    SCHEDULE_GUARD_GRACE_MIN=x run "$GUARD" --check
    [ "$status" -eq 2 ]
    run "$GUARD" --nonsense
    [ "$status" -eq 2 ]
}

@test "the lifecycle function starts the guard once (idempotent) and the camp script calls it with the departure look" {
    grep -q "start_schedule_guard_if_missing" "$REPO/shutsujin_departure.sh"
    grep -q "schedule-guard\" --at-start" "$REPO/shutsujin_departure.sh"
    grep -q "start_schedule_guard_if_missing()" "$REPO/lib/watcher_lifecycle.sh"
    mkdir -p "$BASE/camp/scripts/factory"
    printf '#!/usr/bin/env bash\necho started >> "%s/started"\nsleep 4\n' "$BASE" > "$BASE/camp/scripts/factory/schedule-guard"
    chmod +x "$BASE/camp/scripts/factory/schedule-guard"
    source "$REPO/lib/watcher_lifecycle.sh"
    start_schedule_guard_if_missing "$BASE/camp" "$BASE/camp/out.log" >/dev/null
    sleep 1
    run start_schedule_guard_if_missing "$BASE/camp" "$BASE/camp/out.log"
    [[ "$output" == *"二重起動せず"* ]]
    [ "$(wc -l < "$BASE/started" | tr -d ' ')" = "1" ]
}


# registry_of "<id>:<HH:MM or ->" ...: a registry whose factory products have these reading times ("-" = no field)
registry_of() {
    {
        printf 'projects:\n'
        local spec id at
        for spec in "$@"; do
            id="${spec%%:*}"; at="${spec#*:}"
            printf '  - id: %s\n    factory: true\n    remote: "https://github.com/example-owner/%s.git"\n' "$id" "$id"
            [ "$at" = "-" ] || printf '    schedule_read_at: "%s"\n' "$at"
        done
    } > "$SHOGUN_FACTORY_REGISTRY"
}

@test "products: no run of a product is told only after ITS time + grace, naming the product" {
    registry_of peak:13:30 plain:-
    healthy_loop 2026-12-06      # a live loop; its own run is yesterday's, so today has no mark
    SCHEDULE_DAILY_NOW="2026-12-07 09:29" "$GUARD" --check
    [ "$(notices)" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 09:30" "$GUARD" --check     # plain (07:30 + 120) is late; peak (13:30) is not due
    [ "$(notices)" = "1" ]
    grep -q 'no run of the reader for plain today (2026-12-07)' "$BASE/notices"
    run ! grep -q 'for peak' "$BASE/notices"
    SCHEDULE_DAILY_NOW="2026-12-07 15:29" "$GUARD" --check
    [ "$(notices)" = "1" ]
    SCHEDULE_DAILY_NOW="2026-12-07 15:30" "$GUARD" --check     # peak 13:30 + 120
    [ "$(notices)" = "2" ]
    grep -q 'no run of the reader for peak today (2026-12-07); the last was never; it was due at 13:30' "$BASE/notices"
    grep -q '^no-run-today:peak since=' "$SCHEDULE_DAILY_STATE/ALERT"
    SCHEDULE_DAILY_NOW="2026-12-07 16:00" "$GUARD" --check     # told once a day per kind
    [ "$(notices)" = "2" ]
    end_loop
}

@test "products: a product with a field is not called missing at the default time + grace" {
    registry_of peak:13:30
    healthy_loop 2026-12-06
    SCHEDULE_DAILY_NOW="2026-12-07 09:30" "$GUARD" --check
    SCHEDULE_DAILY_NOW="2026-12-07 12:00" "$GUARD" --check
    [ "$(notices)" = "0" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/ALERT" ]
    end_loop
}

@test "products: when each product's mark is today the guard is silent" {
    registry_of peak:13:30 plain:-
    healthy_loop 2026-12-07      # the loop on the same day as the tick below: an older day would write its mark back
    SCHEDULE_DAILY_NOW="2026-12-07 13:30" "$DAILY" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 15:30" "$GUARD" --check
    [ "$(notices)" = "0" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/ALERT" ]
    end_loop
}

@test "products: a failed run of one product is told with its name; the other stays quiet" {
    registry_of aaa:08:00 bbb:08:00
    printf '#!/usr/bin/env bash\n[ "$2" = aaa ] && exit 2\nexit 0\n' > "$BASE/reader"
    touch "$BASE/ntfy_fail"          # the time-keeper's own notice of the failed run is not sent: only the guard's is counted
    healthy_loop
    rm -f "$BASE/ntfy_fail"
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    [ "$(notices)" = "1" ]
    grep -q "today's run of the reader for aaa failed (exit 2)" "$BASE/notices"
    run ! grep -q 'for bbb' "$BASE/notices"
    grep -q '^run-failed:aaa since=' "$SCHEDULE_DAILY_STATE/ALERT"
    end_loop
}

@test "products: a registry that cannot be read leaves the old whole-run watch at the default time" {
    printf 'not: [valid\n' > "$SHOGUN_FACTORY_REGISTRY"
    healthy_loop 2026-12-06
    SCHEDULE_DAILY_NOW="2026-12-07 09:30" "$GUARD" --check
    [ "$(notices)" = "1" ]
    grep -q 'no run of the morning reader today (2026-12-07)' "$BASE/notices"
    end_loop
}


# ---- cmd_449 (B1, B2): the guard and a time-keeper that was started late (the camp was down at the reading time) ----
# These use the real waits (the setup switched them off for the older tests above). The clock is faked
# for the day and the minute; the age of loop.pid and of the heartbeat is the real clock (touch -d).

# a stand-in for a live time-keeper (its command line carries "schedule-daily"); STANDIN is its pid
standin_loop() {
    mkdir -p "$BASE/standin"
    printf '#!/usr/bin/env bash\nsleep %s\n' "${1:-6}" > "$BASE/standin/schedule-daily"
    chmod +x "$BASE/standin/schedule-daily"
    "$BASE/standin/schedule-daily" --loop &
    STANDIN=$!
    mkdir -p "$SCHEDULE_DAILY_STATE"
    echo "$STANDIN" > "$SCHEDULE_DAILY_STATE/loop.pid"
    printf 'run\n' > "$SCHEDULE_DAILY_STATE/stop"
}
ago() { echo "@$(( $(date +%s) - $1 ))"; }

@test "cmd_449 B1: an evening departure (yesterday's marks, the catch-up run not made yet): the departure look and the checks stay silent, and nothing is left behind" {
    export SCHEDULE_GUARD_CATCHUP_SEC=1200
    registry_of peak:13:30 plain:13:30
    mkdir -p "$SCHEDULE_DAILY_STATE"
    echo 2026-12-06 > "$SCHEDULE_DAILY_STATE/last_run_date.peak"
    echo 2026-12-06 > "$SCHEDULE_DAILY_STATE/last_run_date.plain"
    echo 2026-12-06 > "$SCHEDULE_DAILY_STATE/last_run_date"
    # a slow reader: the loop is on its first tick (the catch-up) while the guard looks
    printf '#!/usr/bin/env bash\nsleep 3\necho run >> "%s/runs"\n' "$BASE" > "$BASE/reader"
    SCHEDULE_DAILY_NOW="2026-12-07 18:00" "$DAILY" --loop &
    LOOP_PID=$!
    sleep 1.5
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date.peak")" = "2026-12-06" ]      # the marks are not made yet
    SCHEDULE_DAILY_NOW="2026-12-07 18:00" "$GUARD" --at-start
    SCHEDULE_DAILY_NOW="2026-12-07 18:00" "$GUARD" --check
    [ "$(notices)" = "0" ]
    sleep 7                                                                       # two products, 3 s each
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date.peak")" = "2026-12-07" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date.plain")" = "2026-12-07" ]
    SCHEDULE_DAILY_NOW="2026-12-07 18:05" "$GUARD" --check
    [ "$(notices)" = "0" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/ALERT" ]
    end_loop
}

@test "cmd_449 B1: the catch-up run itself failing is still told at once (run-failed is not held back)" {
    export SCHEDULE_GUARD_CATCHUP_SEC=1200
    registry_of peak:13:30
    echo 2 > "$BASE/reader_rc"
    mkdir -p "$SCHEDULE_DAILY_STATE"
    echo 2026-12-06 > "$SCHEDULE_DAILY_STATE/last_run_date.peak"
    touch "$BASE/ntfy_fail"                  # the time-keeper's own notice is not sent: only the guard's is counted
    SCHEDULE_DAILY_NOW="2026-12-07 18:00" "$DAILY" --loop &
    LOOP_PID=$!
    sleep 2.5
    rm -f "$BASE/ntfy_fail"
    SCHEDULE_DAILY_NOW="2026-12-07 18:00" "$GUARD" --at-start
    [ "$(notices)" = "1" ]
    grep -q "today's run of the reader for peak failed (exit 2)" "$BASE/notices"
    end_loop
}

@test "cmd_449 B1: a catch-up that really never makes a mark is told once the catch-up wait has passed" {
    export SCHEDULE_GUARD_CATCHUP_SEC=1200
    registry_of peak:13:30
    chmod -x "$BASE/reader"                  # the reader cannot start: the loop logs it and stamps nothing
    mkdir -p "$SCHEDULE_DAILY_STATE"
    echo 2026-12-06 > "$SCHEDULE_DAILY_STATE/last_run_date.peak"
    SCHEDULE_DAILY_NOW="2026-12-07 18:00" "$DAILY" --loop &
    LOOP_PID=$!
    sleep 2.5
    SCHEDULE_DAILY_NOW="2026-12-07 18:00" "$GUARD" --check
    [ "$(notices)" = "0" ]                   # inside the wait: the catch-up may still be coming
    touch -d "$(ago 1800)" "$SCHEDULE_DAILY_STATE/loop.pid"       # the loop has now been up for 30 minutes
    SCHEDULE_DAILY_NOW="2026-12-07 18:30" "$GUARD" --check
    [ "$(notices)" = "1" ]
    grep -q 'no run of the reader for peak today (2026-12-07)' "$BASE/notices"
    end_loop
}

@test "cmd_449 B1: a loop that has run all day with no mark is told as before (the wait only covers a young loop)" {
    export SCHEDULE_GUARD_CATCHUP_SEC=1200
    standin_loop 5
    touch -d "$(ago 50000)" "$SCHEDULE_DAILY_STATE/loop.pid"
    echo "$(date +%s)" > "$SCHEDULE_DAILY_STATE/heartbeat"
    echo 2026-12-06 > "$SCHEDULE_DAILY_STATE/last_run_date"
    SCHEDULE_DAILY_NOW="2026-12-07 09:30" "$GUARD" --check
    [ "$(notices)" = "1" ]
    grep -q 'no run of the morning reader today (2026-12-07)' "$BASE/notices"
    wait "$STANDIN" 2>/dev/null || true
}

@test "cmd_449 B2: a restart overnight (this loop's pid is new, the heartbeat is the previous run's) is not told as hung" {
    standin_loop 5
    echo "$(( $(date +%s) - 32400 ))" > "$SCHEDULE_DAILY_STATE/heartbeat"      # nine hours old: the camp was down
    echo 2026-12-07 > "$SCHEDULE_DAILY_STATE/last_run_date"
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    [ "$(notices)" = "0" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/ALERT" ]
    wait "$STANDIN" 2>/dev/null || true
}

@test "cmd_449 B2: a loop whose cycle really stopped is told as hung, also across midnight" {
    standin_loop 5
    touch -d "$(ago 40000)" "$SCHEDULE_DAILY_STATE/loop.pid"                  # up since last evening
    echo "$(( $(date +%s) - 28800 ))" > "$SCHEDULE_DAILY_STATE/heartbeat"     # last ticked 8 hours ago
    echo 2026-12-07 > "$SCHEDULE_DAILY_STATE/last_run_date"
    SCHEDULE_DAILY_NOW="2026-12-08 02:00" "$GUARD" --check
    [ "$(notices)" = "1" ]
    grep -q 'is alive but has not ticked for 288' "$BASE/notices"
    wait "$STANDIN" 2>/dev/null || true
}

# cmd_541: the heartbeats are written aside and renamed, and an empty one is not an arithmetic error
@test "cmd_541: an empty heartbeat is told like a missing one, without a shell error" {
    standin_loop 5
    touch -d "$(ago 4000)" "$SCHEDULE_DAILY_STATE/loop.pid"
    : > "$SCHEDULE_DAILY_STATE/heartbeat"
    echo 2026-12-07 > "$SCHEDULE_DAILY_STATE/last_run_date"
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" run "$GUARD" --check
    [[ "$output" != *"syntax error"* ]]
    [ "$(notices)" = "1" ]
    grep -q 'has not ticked for an unknown time' "$BASE/notices"
    wait "$STANDIN" 2>/dev/null || true
}

@test "cmd_541: a heartbeat that is empty only for a moment is read again" {
    standin_loop 5
    touch -d "$(ago 4000)" "$SCHEDULE_DAILY_STATE/loop.pid"
    : > "$SCHEDULE_DAILY_STATE/heartbeat"
    echo 2026-12-07 > "$SCHEDULE_DAILY_STATE/last_run_date"
    ( sleep 0.4; date +%s > "$SCHEDULE_DAILY_STATE/heartbeat" ) &
    SCHEDULE_DAILY_NOW="2026-12-07 08:05" "$GUARD" --check
    [ "$(notices)" = "0" ]
    wait "$STANDIN" 2>/dev/null || true
}

# every "date" that writes a heartbeat after the first one takes 4 seconds
slow_heartbeat_date() {
    mkdir -p "$BASE/slowbin"
    printf '#!/usr/bin/env bash\ncase "$(readlink /proc/$$/fd/1)" in */%s|*/%s.tmp) if [ -e "%s/first" ]; then : >"%s/slowed"; sleep 4; else : >"%s/first"; fi ;; esac\nexec %s "$@"\n' \
        "$1" "$1" "$BASE" "$BASE" "$BASE" "$(command -v date)" >"$BASE/slowbin/date"
    chmod +x "$BASE/slowbin/date"
}
# $1 = the heartbeat file: while the slow write is going on, the old value is still readable
full_during_the_write() {
    for _ in $(seq 100); do [ -e "$BASE/slowed" ] && break; sleep 0.1; done
    [ -e "$BASE/slowed" ]
    [ -s "$1" ]
}

@test "cmd_541: the guard's heartbeat is never seen empty while it is written" {
    slow_heartbeat_date guard_heartbeat
    PATH="$BASE/slowbin:$PATH" SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$GUARD" --loop &
    G1=$!
    full_during_the_write "$SCHEDULE_DAILY_STATE/guard_heartbeat"
    "$GUARD" --stop >/dev/null
    wait "$G1"
}

@test "cmd_541: the time-keeper's heartbeat is never seen empty while it is written" {
    slow_heartbeat_date heartbeat
    PATH="$BASE/slowbin:$PATH" SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$DAILY" --loop &
    LOOP_PID=$!
    full_during_the_write "$SCHEDULE_DAILY_STATE/heartbeat"
    end_loop
}

# ---- cmd_541: a run whose state lives elsewhere calls no real tool -----------------------------
# A camp of its own with a mark in place of every real tool. The list of the tools is read from the script itself
# (every $(real <path>) in it), so a tool added later is covered without touching these tests.
camp_of() { # the script under test, its name
    CAMP="$BASE/camp"; MARKS="$BASE/marks"; : > "$MARKS"
    mkdir -p "$CAMP/scripts/factory" "$CAMP/config" "$CAMP/logs/schedule_daily" "$BASE/elsewhere"
    cp "$1" "$CAMP/scripts/factory/$2"
    printf 'features:\n  dark_watch: on\n  docker_gc: list\n' > "$CAMP/config/settings.yaml"
    TOOLS="$(grep -v '^[[:space:]]*#' "$1" | grep -o '\$(real scripts/[A-Za-z0-9_./-]*)' | sed 's/^\$(real //; s/)$//' | sort -u)"
    [ -n "$TOOLS" ]
    local tool
    for tool in $TOOLS; do
        mkdir -p "$CAMP/${tool%/*}"
        case "$tool" in
            *.py) printf '#!/usr/bin/env python3\nimport sys\nopen("%s", "a").write("%s\\n")\nsys.exit(%s)\n' \
                      "$MARKS" "$tool" "$([ "$tool" = scripts/job_watch.py ] && echo 1 || echo 0)" > "$CAMP/$tool" ;;
            *) printf '#!/usr/bin/env bash\necho "%s" >> "%s"\n[ "${1:-}" != "--times" ] || echo "p1 07:00"\n' \
                   "$tool" "$MARKS" > "$CAMP/$tool" ;;
        esac
        chmod +x "$CAMP/$tool"
    done
    # a guard pid with nothing behind it: the daily loop then sends a notice
    echo 999999999 > "$BASE/elsewhere/guard.pid"
    echo 999999999 > "$CAMP/logs/schedule_daily/guard.pid"
}
# none of the variables of the camp or of these tests: env -i
bare() { env -i PATH="$PATH" HOME="$BASE" SCHEDULE_DAILY_NOW="2026-12-07 12:00" SCHEDULE_DAILY_USAGE_WAIT_MIN=0 "$@"; }
not_called() { local tool; for tool in $TOOLS; do grep -qxF "$tool" "$MARKS" || echo "$tool"; done; }

@test "a state elsewhere and no tool named: the guard calls no real tool of the repo" {
    camp_of "$GUARD" schedule-guard
    bare SCHEDULE_DAILY_STATE="$BASE/elsewhere" bash "$CAMP/scripts/factory/schedule-guard" --check
    [ "$(cat "$MARKS")" = "" ]
}

@test "the real camp (no state named): the guard still calls every real tool" {
    camp_of "$GUARD" schedule-guard
    bare bash "$CAMP/scripts/factory/schedule-guard" --check
    [ "$(not_called)" = "" ]
}

@test "every tool of the guard is reached through real()" {
    run bash -c "grep -v '^[[:space:]]*#' '$GUARD' | grep -v 'scripts/factory/schedule-guard\" --loop' | grep -nE '[$][{]?ROOT[}]?\"?/scripts|&& (bash|python3( -I)?) scripts/'"
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
}

# ---- cmd_541: a record of the notices that cannot be written or read ---------------------------
# A day of the guard with two standing troubles: the job watcher fails (the karo and the owner) and the time-keeper
# has no live process (the owner). Today's run is marked green, so that no other trouble joins them.
broken_camp() {
    mkdir -p "$SCHEDULE_DAILY_STATE"
    printf '2026-12-07\n' > "$SCHEDULE_DAILY_STATE/last_run_date"
    printf '0\n' > "$SCHEDULE_DAILY_STATE/last_run_rc"
    printf 'import sys\nsys.exit(1)\n' > "$BASE/jw.py"
    printf '#!/usr/bin/env bash\n[ -f "%s/karo_fail" ] && exit 1\nprintf "%%s\\n" "$1" >> "%s/karo"\n' "$BASE" "$BASE" > "$BASE/karo_send"
    chmod +x "$BASE/karo_send"
    export SCHEDULE_DAILY_JOB_WATCH="$BASE/jw.py" SCHEDULE_GUARD_KARO="$BASE/karo_send" SCHEDULE_DAILY_TIMES=/bin/false
}
# records <mode>: the three records of the guard with yesterday's mark in them, at that mode
records() {
    local f
    for f in job_watch_broken job_watch_broken_karo guard_sent; do
        printf '2026-12-06\n' > "$SCHEDULE_DAILY_STATE/$f"
        chmod "$1" "$SCHEDULE_DAILY_STATE/$f"
    done
}
check_at() { SCHEDULE_DAILY_NOW="2026-12-07 $1" "$GUARD" --check; }
# the checks of one day, every 5 minutes: "<to the karo> <to the owner: watcher> <to the owner: time-keeper>"
day_of_checks() {
    local m
    : > "$BASE/notices"; : > "$BASE/karo"
    for ((m = 0; m < 1440; m += 5)); do
        check_at "$(printf '%02d:%02d' $((m / 60)) $((m % 60)))"
    done
    printf '%s %s %s\n' "$(grep -c 'job_watch.py' "$BASE/karo")" "$(grep -c '片づけの仕組みの見張り' "$BASE/notices")" \
        "$(grep -c '^schedule-guard:' "$BASE/notices")"
}

@test "288 checks, records writable: one notice of each a day" {
    broken_camp
    records 644
    got="$(day_of_checks)"; echo "writable: $got" >&3
    [ "$got" = "1 1 1" ]
}

@test "288 checks, records not writable: still one notice of each" {
    broken_camp
    records 400
    got="$(day_of_checks)"; echo "not writable: $got" >&3
    [ "$got" = "1 1 1" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/guard_sent")" = "2026-12-06" ]
}

@test "288 checks, records not readable: still one notice of each" {
    broken_camp
    records 200
    got="$(day_of_checks)"; echo "not readable: $got" >&3
    [ "$got" = "1 1 1" ]
}

@test "288 checks, neither record can be written: the 09:00 and 09:05 checks only, two of each" {
    broken_camp
    records 400
    : > "$NOTICE_CAP_SPARE"      # a file where the directory should be
    got="$(day_of_checks)"; echo "neither: $got" >&3
    [ "$got" = "2 2 2" ]
}

@test "records that work decide alone: a record taken away by hand is told again, as before" {
    broken_camp
    : > "$BASE/notices"; : > "$BASE/karo"
    check_at 10:00
    mv "$SCHEDULE_DAILY_STATE/job_watch_broken" "$BASE/old_broken"
    mv "$SCHEDULE_DAILY_STATE/job_watch_broken_karo" "$BASE/old_broken_karo"
    mv "$SCHEDULE_DAILY_STATE/guard_sent" "$BASE/old_sent"
    check_at 10:05
    [ "$(wc -l < "$BASE/karo")" -eq 2 ]
    [ "$(notices)" -eq 4 ]
}

@test "a notice that was not sent is not counted: it goes out once the road is back" {
    broken_camp
    records 400
    : > "$BASE/ntfy_fail"; : > "$BASE/karo_fail"; : > "$BASE/notices"; : > "$BASE/karo"
    check_at 10:00
    mv "$BASE/ntfy_fail" "$BASE/ntfy_back"; mv "$BASE/karo_fail" "$BASE/karo_back"
    rm -f -- "$SCHEDULE_DAILY_STATE/guard_retry_at"
    check_at 10:05
    check_at 10:10
    [ "$(wc -l < "$BASE/karo")" -eq 1 ]
    [ "$(notices)" -eq 2 ]
}

@test "the second record missing or broken: the notices go out as before, stamped once" {
    broken_camp
    printf 'import sys\nsys.exit(1)\n' > "$BASE/cap_broken.py"
    local cap
    for cap in "$BASE/cap_broken.py" "$BASE/no-such-cap"; do
        records 644
        rm -f -- "$NOTICE_CAP_SPARE/told_20261207"
        : > "$BASE/notices"; : > "$BASE/karo"
        SCHEDULE_DAILY_NOTICE_CAP="$cap" check_at 10:00
        SCHEDULE_DAILY_NOTICE_CAP="$cap" check_at 10:05
        [ "$(wc -l < "$BASE/karo")" -eq 1 ]
        [ "$(notices)" -eq 2 ]
    done
}

@test "the second record holds who, which trouble and the day only, and is closed to others" {
    broken_camp
    records 400
    check_at 10:00
    [ "$(stat -c %a "$NOTICE_CAP_SPARE")" = "700" ]
    [ "$(stat -c %a "$NOTICE_CAP_SPARE/told_20261207")" = "600" ]
    [ "$(LC_ALL=C sort "$NOTICE_CAP_SPARE/told_20261207" | tr '\t\n' ':,')" = \
      "karo:job_watch_broken,lord:job_watch_broken,lord:loop-down," ]
}

# a second record that is not ours to use: the directory open to others, a link for the directory, a link for the file
@test "a second record through a link or open to others is not used: two a day by the clock instead" {
    broken_camp
    records 400
    local bad
    mkdir -p "$BASE/open" "$BASE/elsewhere" "$BASE/linked"
    chmod 755 "$BASE/open"; chmod 700 "$BASE/elsewhere" "$BASE/linked"
    ln -s "$BASE/elsewhere" "$BASE/dirlink"
    : > "$BASE/target"
    ln -s "$BASE/target" "$BASE/linked/told_20261207"
    for bad in "$BASE/open" "$BASE/dirlink" "$BASE/linked"; do
        : > "$BASE/notices"; : > "$BASE/karo"
        NOTICE_CAP_SPARE="$bad" check_at 10:00
        [ "$(notices)" -eq 0 ] || { echo "sent outside the window: $bad"; return 1; }
        NOTICE_CAP_SPARE="$bad" check_at 09:00
        [ "$(notices)" -eq 2 ] || { echo "not sent in the window: $bad"; return 1; }
    done
    [ ! -s "$BASE/target" ]
    [ -z "$(find "$BASE/elsewhere" "$BASE/open" -mindepth 1)" ]
}

@test "without a place named, the second record is under /dev/shm and differs with the first record's directory" {
    run python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import os, notice_cap
os.environ.pop("NOTICE_CAP_SPARE", None)
a, b = notice_cap.spare_dir("/x/a/mark"), notice_cap.spare_dir("/x/b/mark")
print(a != b and a == notice_cap.spare_dir("/x/a/other") and a.startswith("/dev/shm/shogun-notice-cap-%d-" % os.getuid()))' "$REPO/scripts"
    [ "$output" = "True" ]
}

@test "a second record that opens but cannot be written counts as unusable: the 09:00 window only" {
    broken_camp
    records 400
    cat > "$BASE/full_cap.py" <<EOF
import os, runpy, sys
_real = os.write
def _write(fd, data):
    if os.readlink("/proc/self/fd/%d" % fd).startswith(os.environ["NOTICE_CAP_SPARE"]):
        raise OSError(28, "No space left on device")
    return _real(fd, data)
os.write = _write
sys.argv[0] = "$REPO/scripts/notice_cap.py"
runpy.run_path(sys.argv[0], run_name="__main__")
EOF
    export SCHEDULE_DAILY_NOTICE_CAP="$BASE/full_cap.py"
    : > "$BASE/notices"; : > "$BASE/karo"
    check_at 10:00; check_at 10:05
    [ "$(notices)" -eq 0 ] && [ ! -s "$BASE/karo" ]
    check_at 09:00
    [ "$(notices)" -eq 2 ] && [ "$(wc -l < "$BASE/karo")" -eq 1 ]
}
