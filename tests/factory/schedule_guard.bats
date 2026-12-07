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
    export SCHEDULE_GUARD_WAIT_SEC=0
    export SCHEDULE_GUARD_FIRST_DELAY=0
    export SCHEDULE_GUARD_INTERVAL=1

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
    echo 1000 > "$SCHEDULE_DAILY_STATE/heartbeat"
    # the loop rewrites the heartbeat every second: end it first so the old value stays, keep loop.pid alive via a stand-in
    end_loop
    mkdir -p "$BASE/standin"
    printf '#!/usr/bin/env bash\nsleep 4\n' > "$BASE/standin/schedule-daily"
    chmod +x "$BASE/standin/schedule-daily"
    "$BASE/standin/schedule-daily" --loop &
    STANDIN=$!
    echo "$STANDIN" > "$SCHEDULE_DAILY_STATE/loop.pid"
    echo 1000 > "$SCHEDULE_DAILY_STATE/heartbeat"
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
    SCHEDULE_DAILY_NOW="2026-12-07 10:00" "$DAILY" --force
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
    sleep 2.5
    SCHEDULE_DAILY_NOW="2026-12-07 10:00" run timeout 5 "$GUARD" --loop
    [ "$status" -eq 0 ]
    [ "$(notices)" = "1" ]                    # the loop found today's lack and told it once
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
    ! grep -rq "topic-should-never-appear" "$SCHEDULE_DAILY_STATE" "$BASE/notices"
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
    healthy_loop 2026-12-06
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
