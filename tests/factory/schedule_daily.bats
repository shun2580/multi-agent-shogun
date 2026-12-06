#!/usr/bin/env bats
# schedule_daily.bats — tests for scripts/factory/schedule-daily (the morning time-keeper)
#
# The reader and the notice command are fakes under the git-ignored .work/ directory; the
# clock is faked with SCHEDULE_DAILY_NOW. Nothing is sent and nothing is contacted.
#
# Run: bats tests/factory/schedule_daily.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/schedule-daily"

    mkdir -p "$REPO/.work/cmd400"
    BASE="$(mktemp -d "$REPO/.work/cmd400/schedule_daily_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    export SCHEDULE_DAILY_STATE="$BASE/state"
    export SCHEDULE_DAILY_READER="$BASE/reader"
    export SCHEDULE_DAILY_NTFY="$BASE/ntfy"
    export SCHEDULE_DAILY_TIME="07:30"
    export SCHEDULE_DAILY_INTERVAL=1

    # fake reader: appends one line per run, exits with the code in $BASE/reader_rc (default 0)
    cat > "$BASE/reader" <<EOF
#!/usr/bin/env bash
echo run >> "$BASE/runs"
exit \$(cat "$BASE/reader_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/reader"
    # fake notice: appends its text to a file (the real one is never called)
    cat > "$BASE/ntfy" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >> "$BASE/notices"
EOF
    chmod +x "$BASE/ntfy"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

runs() { if [ -f "$BASE/runs" ]; then wc -l < "$BASE/runs" | tr -d ' '; else echo 0; fi; }
notices() { if [ -f "$BASE/notices" ]; then wc -l < "$BASE/notices" | tr -d ' '; else echo 0; fi; }

@test "before the set time: nothing runs" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(runs)" = "0" ]
}

@test "at the set time: the reader runs once and today is stamped" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(runs)" = "1" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date")" = "2026-12-07" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_rc")" = "0" ]
}

@test "later ticks of the same day do not run it again" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 07:31" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 23:59" "$TOOL" --tick
    [ "$(runs)" = "1" ]
}

@test "the next day it runs again" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    [ "$(runs)" = "2" ]
}

@test "catch-up: a late start (after the set time) runs it on the first tick" {
    SCHEDULE_DAILY_NOW="2026-12-07 15:42" run "$TOOL" --tick
    [ "$(runs)" = "1" ]
}

@test "catch-up after days of no running: one run, not one per missed day" {
    SCHEDULE_DAILY_NOW="2026-12-03 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 09:00" "$TOOL" --tick
    [ "$(runs)" = "2" ]
}

@test "the reader exit 1 (it sent its own notice) is normal: no notice from the time-keeper" {
    echo 1 > "$BASE/reader_rc"
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(notices)" = "0" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_rc")" = "1" ]
}

@test "the reader failing to do its job (exit 2): one notice, and it is not retried the same day" {
    echo 2 > "$BASE/reader_rc"
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 08:01" "$TOOL" --tick
    [ "$(runs)" = "1" ]
    [ "$(notices)" = "1" ]
    grep -q "exit 2" "$BASE/notices"
}

@test "the reader that hangs is cut by the timeout and noticed (exit 124)" {
    printf '#!/usr/bin/env bash\nsleep 30\n' > "$BASE/reader"
    SCHEDULE_DAILY_TIMEOUT=1 SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_rc")" = "124" ]
    [ "$(notices)" = "1" ]
}

@test "a reader that does not exist yet: logged once a day, not stamped, no notice" {
    SCHEDULE_DAILY_READER="$BASE/none" SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    SCHEDULE_DAILY_READER="$BASE/none" SCHEDULE_DAILY_NOW="2026-12-07 08:01" "$TOOL" --tick
    [ ! -f "$SCHEDULE_DAILY_STATE/last_run_date" ]
    [ "$(grep -c 'reader not found' "$SCHEDULE_DAILY_STATE/schedule_daily.log")" = "1" ]
    [ "$(notices)" = "0" ]
    # once the reader appears, the same day still gets its run
    SCHEDULE_DAILY_NOW="2026-12-07 08:02" "$TOOL" --tick
    [ "$(runs)" = "1" ]
}

@test "two readers never run at once (the run lock)" {
    printf '#!/usr/bin/env bash\necho run >> "%s/runs"\nsleep 3\n' "$BASE" > "$BASE/reader"
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --force &
    sleep 1
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" run "$TOOL" --force
    wait
    [ "$(runs)" = "1" ]
    grep -q "already running" "$SCHEDULE_DAILY_STATE/schedule_daily.log"
}

@test "--force runs now even before the set time and stamps today" {
    SCHEDULE_DAILY_NOW="2026-12-07 03:00" run "$TOOL" --force
    [ "$(runs)" = "1" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date")" = "2026-12-07" ]
}

@test "the loop: one at a time, runs the reader, ends on the stop file" {
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --loop &
    LOOP1=$!
    sleep 2
    # a second loop exits 0 at once because the first one holds the lock
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" run timeout 5 "$TOOL" --loop
    [ "$status" -eq 0 ]
    [ "$(runs)" = "1" ]
    "$TOOL" --stop
    wait "$LOOP1"
    grep -q "stop file seen" "$SCHEDULE_DAILY_STATE/schedule_daily.log"
    # --resume + a new loop starts again (a stale stop request does not block a new start)
    "$TOOL" --stop
    SCHEDULE_DAILY_NOW="2026-12-08 08:00" "$TOOL" --loop &
    LOOP2=$!
    sleep 2
    [ "$(runs)" = "2" ]
    "$TOOL" --stop
    wait "$LOOP2"
}

@test "the time zone decides the day (JST morning is the previous UTC day)" {
    # no fake clock: set the zone and a set time of 00:00 so that it is always due; the stamp is the zone's date
    SCHEDULE_DAILY_TIME="00:00" SCHEDULE_DAILY_TZ="Asia/Tokyo" run "$TOOL" --tick
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date")" = "$(TZ=Asia/Tokyo date +%F)" ]
}

@test "bad settings are refused with exit 2" {
    SCHEDULE_DAILY_TIME="7:30" run "$TOOL" --tick
    [ "$status" -eq 2 ]
    run "$TOOL" --nonsense
    [ "$status" -eq 2 ]
}

@test "the log holds times and exit codes only: no secret value is written" {
    export NTFY_TOPIC="topic-should-never-appear"
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    ! grep -rq "topic-should-never-appear" "$SCHEDULE_DAILY_STATE"
}

@test "the lifecycle function starts the loop once (idempotent) and the camp script calls it" {
    grep -q "start_schedule_daily_if_missing" "$REPO/shutsujin_departure.sh"
    grep -q "start_schedule_daily_if_missing()" "$REPO/lib/watcher_lifecycle.sh"
    # source it with a fake script dir whose schedule-daily records its start
    mkdir -p "$BASE/camp/scripts/factory"
    printf '#!/usr/bin/env bash\necho started >> "%s/started"\nsleep 4\n' "$BASE" > "$BASE/camp/scripts/factory/schedule-daily"
    chmod +x "$BASE/camp/scripts/factory/schedule-daily"
    source "$REPO/lib/watcher_lifecycle.sh"
    start_schedule_daily_if_missing "$BASE/camp" "$BASE/camp/out.log" >/dev/null
    sleep 1
    run start_schedule_daily_if_missing "$BASE/camp" "$BASE/camp/out.log"
    [[ "$output" == *"二重起動せず"* ]]
    [ "$(wc -l < "$BASE/started" | tr -d ' ')" = "1" ]
}
