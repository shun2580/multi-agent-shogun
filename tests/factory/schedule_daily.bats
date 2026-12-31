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
    # SCHEDULE_DAILY_UNDER_TEST names another file to test (the next version before it replaces the live one)
    TOOL="${SCHEDULE_DAILY_UNDER_TEST:-$REPO/scripts/factory/schedule-daily}"

    mkdir -p "$REPO/.work/cmd400"
    BASE="$(mktemp -d "$REPO/.work/cmd400/schedule_daily_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    export SCHEDULE_DAILY_STATE="$BASE/state"
    export SCHEDULE_DAILY_READER="$BASE/reader"
    export SCHEDULE_DAILY_NTFY="$BASE/ntfy"
    export SCHEDULE_DAILY_TIME="07:30"
    export SCHEDULE_DAILY_INTERVAL=1
    # the second record of the notices: the one of this tree, in a place of this test
    export SCHEDULE_DAILY_NOTICE_CAP="$REPO/scripts/notice_cap.py" NOTICE_CAP_SPARE="$BASE/spare"
    # the registry of the products: none by default (the reader is then run once, with no --project);
    # a test that wants products writes $SHOGUN_FACTORY_REGISTRY with registry_of
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
    # the public road of schedule-watch (--times lists its repositories when the real flag is on): an empty list
    printf 'repos: []\n' > "$BASE/public_watch.yaml"
    export SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST="$BASE/public_watch.yaml"
    # the list of the products comes from the real schedule-watch --times over the fake registry above: named here,
    # because a run whose state lives elsewhere calls no tool of the repo by itself (see "real()")
    export SCHEDULE_DAILY_TIMES="$REPO/scripts/factory/schedule-watch"

    # fake reader: appends one line per run, exits with the code in $BASE/reader_rc (default 0)
    cat > "$BASE/reader" <<EOF
#!/usr/bin/env bash
echo "run \$*" >> "$BASE/runs"
exit \$(cat "$BASE/reader_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/reader"
    # fake notice: appends its text to a file (the real one is never called)
    cat > "$BASE/ntfy" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$BASE/notices"
EOF
    chmod +x "$BASE/ntfy"
    # fake worktree-gc (cmd_481): the real one is never called (it would read the real settings and GitHub)
    cat > "$BASE/wtgc" <<EOF
#!/usr/bin/env bash
echo "gc \$*" >> "$BASE/gcruns"
exit \$(cat "$BASE/gc_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/wtgc"
    export SCHEDULE_DAILY_WORKTREE_GC="$BASE/wtgc"
    # fake total_cap (cmd_541): the real one is never called (with its flag on it would message the real inbox)
    cat > "$BASE/totalcap" <<EOF
import sys
open("$BASE/totalcapruns", "a").write(" ".join(sys.argv[1:]) + "\\n")
sys.exit(1)
EOF
    export SCHEDULE_DAILY_TOTAL_CAP="$BASE/totalcap"
    # fake task_gc (cmd_541): the real one is never called (it would sweep the real .work when its flag is on)
    cat > "$BASE/taskgc" <<EOF
import sys
open("$BASE/taskgcruns", "a").write(" ".join(sys.argv[1:]) + "\\n")
sys.exit(1)
EOF
    export SCHEDULE_DAILY_TASK_GC="$BASE/taskgc"
    # fake volume alert (cmd_485): the real one is never called (it would read the real settings and dashboard)
    # fake storage notice: the real one is never called (it would read the real settings and measure the real .work)
    cat > "$BASE/storn" <<EOF
#!/usr/bin/env bash
sleep \$(cat "$BASE/storn_sleep" 2>/dev/null || echo 0)
echo "storn \$*" >> "$BASE/stornruns"
EOF
    chmod +x "$BASE/storn"
    export SCHEDULE_DAILY_STORAGE_NOTICE="$BASE/storn"
    cat > "$BASE/volalert" <<EOF
#!/usr/bin/env bash
echo "alert \$*" >> "$BASE/alertruns"
exit \$(cat "$BASE/alert_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/volalert"
    export SCHEDULE_DAILY_VOLUME_ALERT="$BASE/volalert"
    # fake /tmp clean-up (cmd_541): the real one is never called (it would read the real settings and the real /tmp)
    cat > "$BASE/tmpclean" <<EOF
import sys
open("$BASE/cleanruns", "a").write(" ".join(["clean"] + sys.argv[1:]) + "\\n")
try:
    sys.exit(int(open("$BASE/clean_rc").read()))
except FileNotFoundError:
    pass
EOF
    export SCHEDULE_DAILY_TMP_CLEAN="$BASE/tmpclean"
    # the daily look through .work (cmd_541): a fake, so that a test never starts the real one
    export SCHEDULE_DAILY_WORK_GC="$BASE/wgc"
    # the Docker clean-up: the real one is never called (it would read the real settings and Docker)
    export SCHEDULE_DAILY_DOCKER_GC="$BASE/no-such-docker-gc"
    cat > "$BASE/wgc" <<'WGC'
#!/usr/bin/env bash
d="$(dirname "$0")"
printf '%s stamp=%s today=%s\n' "$*" "$WORK_GC_STAMP" "$WORK_GC_TODAY" >> "$d/wgc.calls"
[ -f "$d/wgc.wait" ] && sleep "$(cat "$d/wgc.wait")"
[ -f "$d/wgc.busy" ] || printf '%s\n' "$WORK_GC_TODAY" > "$WORK_GC_STAMP"
WGC
    # fake storage notice: the real one is never called (it would read the real settings and stat the real disks)
    cat > "$BASE/storn" <<EOF
#!/usr/bin/env bash
sleep \$(cat "$BASE/storn_sleep" 2>/dev/null || echo 0)
echo "storn \$*" >> "$BASE/stornruns"
EOF
    chmod +x "$BASE/storn"
    export SCHEDULE_DAILY_STORAGE_NOTICE="$BASE/storn"
    # fake look after the dependency merges, and a settings file without its flag (the real ones are never read)
    cat > "$BASE/darkwatch" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$BASE/darkruns"
case "\$1" in
    product) exit \$(cat "$BASE/product_rc" 2>/dev/null || echo 0) ;;
    audit)
        cat "$BASE/audit_out" 2>/dev/null || echo "audit: \$2 clean"
        exit \$(cat "$BASE/audit_rc" 2>/dev/null || echo 0) ;;
esac
cat "$BASE/dark_out" 2>/dev/null || echo "watch: \$2 clean (0 dependency merges of the last 24 hours or with no verdict yet)"
exit \$(cat "$BASE/dark_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/darkwatch"
    export SCHEDULE_DAILY_DARK_WATCH="$BASE/darkwatch"
    printf 'features:\n' > "$BASE/settings.yaml"
    export SCHEDULE_DAILY_SETTINGS="$BASE/settings.yaml"
    # fake list of the advisories that are left: the real one is never called (it would read settings and GitHub)
    cat > "$BASE/advw" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$BASE/advruns"
sed "s/PID/\$1/g" "$BASE/adv_out" 2>/dev/null
exit \$(cat "$BASE/adv_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/advw"
    export SCHEDULE_DAILY_ADVISORY_WATCH="$BASE/advw"
    # fake image-watch (cmd_490): the real one is never called (it would read the real settings, GitHub, Docker Hub)
    cat > "$BASE/imgw" <<EOF
#!/usr/bin/env bash
echo "watch \$*" >> "$BASE/imgruns"
exit \$(cat "$BASE/img_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/imgw"
    export SCHEDULE_DAILY_IMAGE_WATCH="$BASE/imgw"
    # fake test-duty-watch: the real one is never called (it would read the real settings and GitHub)
    cat > "$BASE/tduty" <<EOF
#!/usr/bin/env bash
echo "duty \$*" >> "$BASE/dutyruns"
exit \$(cat "$BASE/duty_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$BASE/tduty"
    export SCHEDULE_DAILY_TEST_DUTY="$BASE/tduty"
    # the copy of the conversation records: the real one is never called
    export SCHEDULE_DAILY_SESSION_ARCHIVE="$BASE/no-such-session-archive"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        # a test that failed half way leaves its loops: wait for everything it started, whatever its name.
        # The loop clears its stop file when it starts, so a stop written before that is lost: write it again each second.
        for pid in $(jobs -p); do
            for _ in $(seq 1 10); do
                case "$(ps -o stat= -p "$pid" 2>/dev/null)" in ''|Z*) break ;; esac
                if [ -n "${SCHEDULE_DAILY_STATE:-}" ] && [ -d "$SCHEDULE_DAILY_STATE" ]; then
                    printf 'stop\n' > "$SCHEDULE_DAILY_STATE/stop" 2>/dev/null || true
                fi
                sleep 1
            done
        done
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
    ! grep -rq "topic-should-never-appear" "$SCHEDULE_DAILY_STATE" || false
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
        printf '  - id: not-a-product\n    status: active\n'
    } > "$SHOGUN_FACTORY_REGISTRY"
}
ran() { cat "$BASE/runs" 2>/dev/null | tr '\n' ';'; }

@test "products: each is read at its own time, with --project, and stamped on its own" {
    registry_of peak:13:30 plain:-
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" "$TOOL" --tick
    [ "$(runs)" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick       # only the product with no field is due
    [ "$(ran)" = "run --project plain;" ]
    SCHEDULE_DAILY_NOW="2026-12-07 13:29" "$TOOL" --tick       # peak is not due yet
    [ "$(ran)" = "run --project plain;" ]
    SCHEDULE_DAILY_NOW="2026-12-07 13:30" "$TOOL" --tick
    [ "$(ran)" = "run --project plain;run --project peak;" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date.plain")" = "2026-12-07" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date.peak")" = "2026-12-07" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_rc.peak")" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 23:59" "$TOOL" --tick       # nothing again the same day
    [ "$(runs)" = "2" ]
    grep -q ' date=2026-12-07 rc=0 result=green product=peak$' "$SCHEDULE_DAILY_STATE/runs.log"
}

@test "products: a product with a field is not read at the default time (07:30 does not read peak)" {
    registry_of peak:13:30
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 12:59" "$TOOL" --tick
    [ "$(runs)" = "0" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/last_run_date" ]
}

@test "products: the field is the time, not the default: SCHEDULE_DAILY_TIME later than the field does not hold it back" {
    registry_of early:06:00
    SCHEDULE_DAILY_NOW="2026-12-07 06:00" "$TOOL" --tick
    [ "$(ran)" = "run --project early;" ]
}

@test "products: the next day each is read again at its time" {
    registry_of peak:13:30
    SCHEDULE_DAILY_NOW="2026-12-07 13:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-08 13:29" "$TOOL" --tick
    [ "$(runs)" = "1" ]
    SCHEDULE_DAILY_NOW="2026-12-08 13:30" "$TOOL" --tick
    [ "$(runs)" = "2" ]
}

@test "products: a catch-up after the time runs it on the first tick" {
    registry_of peak:13:30
    SCHEDULE_DAILY_NOW="2026-12-07 18:00" "$TOOL" --tick
    [ "$(ran)" = "run --project peak;" ]
}

@test "products: a field that is not HH:MM (unquoted number) falls back to the default time" {
    {
        printf 'projects:\n  - id: odd\n    factory: true\n    remote: "https://github.com/example-owner/odd.git"\n'
        printf '    schedule_read_at: 13:30\n'
    } > "$SHOGUN_FACTORY_REGISTRY"
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" "$TOOL" --tick
    [ "$(runs)" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    [ "$(ran)" = "run --project odd;" ]
}

@test "products: a failing reader for one product is noticed with its name and does not stop the other" {
    registry_of aaa:08:00 bbb:08:00
    printf '#!/usr/bin/env bash\necho "run $*" >> "%s/runs"\n[ "$2" = aaa ] && exit 2\nexit 0\n' "$BASE" > "$BASE/reader"
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 08:01" "$TOOL" --tick
    [ "$(ran)" = "run --project aaa;run --project bbb;" ]
    [ "$(notices)" = "1" ]
    grep -q "for aaa (exit 2)" "$BASE/notices"
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_rc.aaa")" = "2" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_rc.bbb")" = "0" ]
}

@test "products: the registry cannot be read: the reader is run once with no --project at the default time" {
    printf 'not: [valid\n' > "$SHOGUN_FACTORY_REGISTRY"
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" "$TOOL" --tick
    [ "$(runs)" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    [ "$(ran)" = "run ;" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date")" = "2026-12-07" ]
}

@test "products: --force reads every product now; --status lists each with its time and last run" {
    registry_of peak:13:30 plain:-
    SCHEDULE_DAILY_NOW="2026-12-07 03:00" run "$TOOL" --force
    [ "$(ran)" = "run --project peak;run --project plain;" ]
    SCHEDULE_DAILY_NOW="2026-12-07 03:01" run "$TOOL" --status
    [[ "$output" == *"product peak: reading_time=13:30 last_run_date=2026-12-07 last_run_rc=0"* ]]
    [[ "$output" == *"product plain: reading_time=07:30 last_run_date=2026-12-07 last_run_rc=0"* ]]
}

@test "products: the log holds times and exit codes only (no registry text, no secret)" {
    export NTFY_TOPIC="topic-should-never-appear"
    registry_of peak:13:30
    SCHEDULE_DAILY_NOW="2026-12-07 13:30" "$TOOL" --tick
    ! grep -rq "topic-should-never-appear" "$SCHEDULE_DAILY_STATE" || false
    ! grep -rq "example-owner" "$SCHEDULE_DAILY_STATE" || false
}


# ---- cmd_449 (B2, B3): the time-keeper's start ----

@test "cmd_449 B2: the loop writes its heartbeat BEFORE loop.pid (a FIFO where the heartbeat is written holds the loop back)" {
    mkdir -p "$SCHEDULE_DAILY_STATE"
    mkfifo "$SCHEDULE_DAILY_STATE/heartbeat.tmp"          # cmd_541: written there, then renamed
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --loop &
    LOOP1=$!
    sleep 1
    [ ! -e "$SCHEDULE_DAILY_STATE/loop.pid" ]            # still blocked on the heartbeat: loop.pid is not written yet
    timeout 5 cat "$SCHEDULE_DAILY_STATE/heartbeat.tmp" > /dev/null
    sleep 1
    [ "$(cat "$SCHEDULE_DAILY_STATE/loop.pid")" = "$LOOP1" ]
    "$TOOL" --stop
    # the next cycle may block on the FIFO again: read it until the loop has seen the stop file and ended
    for _ in 1 2 3 4 5 6; do
        ps -p "$LOOP1" >/dev/null 2>&1 || break
        timeout 2 cat "$SCHEDULE_DAILY_STATE/heartbeat" > /dev/null || true
    done
    wait "$LOOP1"
}

@test "cmd_449 B3: a guard.pid left by the last session is not 'the guard is gone' while the new guard is still starting" {
    export SCHEDULE_DAILY_GUARD_WAIT_SEC=4
    mkdir -p "$SCHEDULE_DAILY_STATE"
    echo 999999 > "$SCHEDULE_DAILY_STATE/guard.pid"
    touch -d "@$(( $(date +%s) - 3600 ))" "$SCHEDULE_DAILY_STATE/guard.pid"      # from before this loop's start
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --loop &
    LOOP1=$!
    sleep 2.5                                             # first ticks: inside the wait
    [ "$(notices)" = "0" ]
    sleep 4                                               # past the wait: the guard really is not there
    [ "$(notices)" = "1" ]
    grep -q 'schedule-guard, which watches' "$BASE/notices"
    sleep 2
    [ "$(notices)" = "1" ]                                # told once a day
    "$TOOL" --stop
    wait "$LOOP1"
}

@test "cmd_449 B3: a guard.pid written after this loop started and then dead is told at once (a guard that really died)" {
    export SCHEDULE_DAILY_GUARD_WAIT_SEC=60
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --loop &
    LOOP1=$!
    sleep 1.5
    echo 999999 > "$SCHEDULE_DAILY_STATE/guard.pid"       # newer than loop.pid, nothing lives behind it
    sleep 2.5
    [ "$(notices)" = "1" ]
    grep -q 'schedule-guard, which watches' "$BASE/notices"
    "$TOOL" --stop
    wait "$LOOP1"
}

@test "cmd_449 B3: the settings of the wait are checked" {
    SCHEDULE_DAILY_GUARD_WAIT_SEC=x run "$TOOL" --tick
    [ "$status" -eq 2 ]
}

# ── cmd_481: the daily pick-up of the worktrees of merged contracts ─────────────────
gcruns() { if [ -f "$BASE/gcruns" ]; then wc -l < "$BASE/gcruns" | tr -d ' '; else echo 0; fi; }

@test "cmd_481: before the set time worktree-gc is not called" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(gcruns)" = "0" ]
}

@test "cmd_481: at the set time worktree-gc is called once a day, with no argument, and the day is stamped" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 12:00" "$TOOL" --tick
    [ "$(gcruns)" = "1" ]
    [ "$(cat "$BASE/gcruns")" = "gc " ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/worktree_gc_date")" = "2026-12-07" ]
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    [ "$(gcruns)" = "2" ]
}

@test "cmd_481: a failing worktree-gc is only logged: the reader still runs and no notice is sent" {
    echo 1 > "$BASE/gc_rc"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(gcruns)" = "1" ]
    [ "$(runs)" = "1" ]
    [ "$(notices)" = "0" ]
    grep -q 'worktree-gc finished rc=1' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
}

@test "cmd_481: a worktree-gc that does not exist is skipped without a stamp and the reader still runs" {
    SCHEDULE_DAILY_WORKTREE_GC="$BASE/none" SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(runs)" = "1" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/worktree_gc_date" ]
}

# ── cmd_541: the used space is looked at on every tick ──────────────────────────────

@test "cmd_541: total_cap is called with check on every tick, before and after the set time; a failure is only logged" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 07:31" "$TOOL" --tick
    [ "$(grep -cx check "$BASE/totalcapruns")" -eq 3 ]
    [ "$(runs)" = "1" ]
    [ "$(notices)" = "0" ]
    grep -q 'total-cap check failed' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
}

@test "cmd_541: a total_cap that does not exist is skipped and the reader still runs" {
    SCHEDULE_DAILY_TOTAL_CAP="$BASE/none" SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(runs)" = "1" ]
}

# ── cmd_541: the sweeps of the places left behind by finished tasks ─────────────────
# both calls run in the background, so wait for what the fake writes
tg_calls() { grep -cx "$1" "$BASE/taskgcruns" 2>/dev/null || true; }
tg_wait() { # word, number
    local i
    for i in $(seq 1 100); do
        [ "$(tg_calls "$1")" = "$2" ] && return 0
        sleep 0.05
    done
    return 1
}

@test "cmd_541: task_gc is only asked for its tick, never for a daily look; its failure does not stop the reader" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    tg_wait tick 1
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    tg_wait tick 2
    sleep 0.3
    [ "$(tg_calls daily)" = "0" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/task_gc_date" ]
    [ "$(runs)" = "2" ]
    [ "$(notices)" = "0" ]
}

@test "cmd_541: task_gc tick is called every 10 minutes, also before the set time of the day" {
    SCHEDULE_DAILY_NOW="2026-12-07 05:00" "$TOOL" --tick
    tg_wait tick 1
    SCHEDULE_DAILY_NOW="2026-12-07 05:09" "$TOOL" --tick
    sleep 0.3
    [ "$(tg_calls tick)" = "1" ]
    SCHEDULE_DAILY_NOW="2026-12-07 05:10" "$TOOL" --tick
    tg_wait tick 2
    [ "$(tg_calls daily)" = "0" ]
    # a clock that was set back does not stop the calls
    SCHEDULE_DAILY_NOW="2026-12-07 04:00" "$TOOL" --tick
    tg_wait tick 3
}

@test "cmd_541: a long task_gc does not make the tick or the reader wait" {
    printf 'import time\ntime.sleep(5)\n' > "$BASE/slow.py"
    local from=$SECONDS
    SCHEDULE_DAILY_TASK_GC="$BASE/slow.py" SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    [ $((SECONDS - from)) -lt 4 ]
    [ "$(runs)" = "1" ]
}

@test "cmd_541: a task_gc that does not exist is skipped without a stamp" {
    SCHEDULE_DAILY_TASK_GC="$BASE/none" SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(runs)" = "1" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/task_gc_tick_at" ]
}

# ── cmd_485: the daily look at the measurement volumes that are still there ─────────

alertruns() { if [ -f "$BASE/alertruns" ]; then wc -l < "$BASE/alertruns" | tr -d ' '; else echo 0; fi; }

@test "cmd_485: before the set time the volume alert is not called" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(alertruns)" = "0" ]
}

@test "cmd_485: at the set time the volume alert is called once a day, with no argument, and the day is stamped" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    [ "$(alertruns)" = "1" ]
    [ "$(cat "$BASE/alertruns")" = "alert " ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/volume_alert_date")" = "2026-12-07" ]
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    [ "$(alertruns)" = "2" ]
}

@test "cmd_485: a failing volume alert is only logged: the reader still runs and no notice is sent" {
    echo 1 > "$BASE/alert_rc"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(runs)" = "1" ]
    [ "$(notices)" = "0" ]
    grep -q 'volume-sweep-alert finished rc=1' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
}

@test "cmd_485: a volume alert that does not exist is skipped without a stamp and the reader still runs" {
    SCHEDULE_DAILY_VOLUME_ALERT="$BASE/none" SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(runs)" = "1" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/volume_alert_date" ]
}

@test "cmd_485: with the real script and the flag off (or absent) the board is not touched; on, it gets the line" {
    mkdir -p "$BASE/camp/config" "$BASE/camp/logs"
    printf '# board\n' > "$BASE/camp/dashboard.md"
    cp "$BASE/camp/dashboard.md" "$BASE/camp/board.orig"
    printf 'at\tpeak-a-dbdata\t1GB\tfailed\treason\n' > "$BASE/camp/logs/volume-sweep.tsv"
    export VOLUME_SWEEP_ALERT_ROOT="$BASE/camp" PEAK_SIM_LOG_DIR="$BASE/camp/logs"
    export SCHEDULE_DAILY_VOLUME_ALERT="$REPO/scripts/volume_sweep_alert.sh"
    printf 'features:\n  volume_sweep_alert: off\n' > "$BASE/camp/config/settings.yaml"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    cmp "$BASE/camp/dashboard.md" "$BASE/camp/board.orig"
    printf 'features:\n  work_gc: on\n' > "$BASE/camp/config/settings.yaml"
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    cmp "$BASE/camp/dashboard.md" "$BASE/camp/board.orig"
    printf 'features:\n  volume_sweep_alert: on\n' > "$BASE/camp/config/settings.yaml"
    SCHEDULE_DAILY_NOW="2026-12-09 07:30" "$TOOL" --tick
    grep -q 'peak-a-dbdata' "$BASE/camp/dashboard.md"
    [ "$(grep -c 'volume-sweep-alert finished rc=0' "$SCHEDULE_DAILY_STATE/schedule_daily.log")" = "3" ]
}

# cmd_490: the image watcher is called once a day, after the set time, and its failure stops nothing
imgruns() { if [ -f "$BASE/imgruns" ]; then wc -l < "$BASE/imgruns" | tr -d ' '; else echo 0; fi; }

@test "cmd_490: the image watcher is called once a day, at or after the set time" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" "$TOOL" --tick
    [ "$(imgruns)" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 12:00" "$TOOL" --tick
    [ "$(imgruns)" = "1" ]
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    [ "$(imgruns)" = "2" ]
}

@test "cmd_490: a failing image watcher is logged and the reader still runs" {
    echo 1 > "$BASE/img_rc"
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(runs)" = "1" ]
    grep -q "image-watch finished rc=1" "$SCHEDULE_DAILY_STATE/schedule_daily.log"
}

# the look after the automatic dependency merges: after the reader of each product, only when its flag is on
darkruns() { if [ -f "$BASE/darkruns" ]; then wc -l < "$BASE/darkruns" | tr -d ' '; else echo 0; fi; }

@test "dark watch: with the flag off or absent it is never called" {
    registry_of "demo:07:30"
    local setting
    for setting in 'features:\n' 'features:\n  dark_watch: off\n' 'features:\n  dark_watch: yes\n' 'other:\n  dark_watch: on\n'; do
        printf "$setting" > "$BASE/settings.yaml"
        rm -f -- "${SCHEDULE_DAILY_STATE:?}/last_run_date.demo"
        SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    done
    [ "$(darkruns)" = "0" ]
}

@test "dark watch: on, it is called once a day for each product after its reader; a clean or pending look tells nobody" {
    registry_of "demo:07:30" "later:13:30"
    printf 'features:\n  dark_watch: on  # after the merges\n' > "$BASE/settings.yaml"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    [ "$(cat "$BASE/darkruns")" = "$(printf 'product demo\nwatch demo\naudit demo')" ]
    echo 1 > "$BASE/dark_rc"
    echo 'watch: later PR #3 https://example.invalid pending: not finished' > "$BASE/dark_out"
    SCHEDULE_DAILY_NOW="2026-12-07 13:30" "$TOOL" --tick
    [ "$(darkruns)" = "6" ]
    [ "$(notices)" = "0" ]
    grep -q 'dark watch finished rc=1 product=later' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
    grep -q 'watch: later PR #3' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
}

@test "dark watch: a look that cut the flag sends one notice" {
    registry_of "demo:07:30"
    printf 'features:\n  dark_watch: on\n' > "$BASE/settings.yaml"
    echo 1 > "$BASE/dark_rc"
    printf 'watch: demo PR #3 url red: x\nstop: the flag was cut by the watch after a dependency merge\n' > "$BASE/dark_out"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(notices)" = "1" ]
    grep -q '自動マージを止めました' "$BASE/notices"
}

@test "dark watch: a stop file that could not be written is not told as a stop" {
    registry_of "demo:07:30"
    printf 'features:\n  dark_watch: on\n' > "$BASE/settings.yaml"
    echo 1 > "$BASE/dark_rc"
    printf 'watch: demo PR #3 url red: x\nstop: COULD NOT write the stop file\n' > "$BASE/dark_out"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(notices)" = "1" ]
    grep -q '止めの file を書けず、自動マージは止まっていません' "$BASE/notices"
    ! grep -q '止めました' "$BASE/notices" || false
}

@test "dark watch: a registry that the look cannot read does not skip the watch and the audit" {
    registry_of "demo:07:30"
    printf 'features:\n  dark_watch: on\n' > "$BASE/settings.yaml"
    echo 1 > "$BASE/product_rc"
    echo 1 > "$BASE/dark_rc"
    echo 1 > "$BASE/audit_rc"
    echo 'ERROR: cannot parse the registry' > "$BASE/audit_out"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ "$(cat "$BASE/darkruns")" = "$(printf 'product demo\nwatch demo\naudit demo')" ]
    grep -q '読めなかったため確かめきれていません(demo)' "$BASE/notices"
}

@test "advisory watch: called once a day for each product after its reader; a failure it told itself is only logged" {
    registry_of "demo:07:30" "later:13:30"
    echo 1 > "$BASE/adv_rc"
    echo 'advisory: PID failed' > "$BASE/adv_out"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    [ "$(cat "$BASE/advruns")" = "demo" ]
    SCHEDULE_DAILY_NOW="2026-12-07 13:30" "$TOOL" --tick
    [ "$(cat "$BASE/advruns")" = "$(printf 'demo\nlater')" ]
    [ "$(runs)" = "2" ]
    [ "$(notices)" = "0" ]
    grep -q 'advisory watch failed rc=1 product=later' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
}

@test "advisory watch: one that hangs is cut by the timeout and logged, and the tick ends" {
    registry_of "demo:07:30"
    printf '#!/usr/bin/env bash\nsleep 30\n' > "$BASE/advw"
    SCHEDULE_DAILY_TIMEOUT=2 SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    grep -q 'advisory watch failed rc=124 product=demo' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
    [ "$(notices)" = "1" ]
    grep -q '残る弱点の一覧(demo): .*(終了コード 124)' "$BASE/notices"
}

@test "advisory watch: an end that the script did not tell is told; one it told is not told twice" {
    registry_of "demo:07:30"
    local n=10 name rc want out
    while IFS='|' read -r name rc want out; do
        n=$((n + 1))
        printf '%b' "$out" > "$BASE/adv_out"
        echo "$rc" > "$BASE/adv_rc"
        rm -f -- "${BASE:?}/notices"
        SCHEDULE_DAILY_NOW="2026-12-$n 07:30" "$TOOL" --tick
        [ "$(notices)" = "$want" ] || { echo "$name: $(notices)"; return 1; }
    done <<'EOF'
told the failed read itself|1|0|ERROR: advisory: PID cannot be read: x\nadvisory: PID failed\n
had told it before today|1|0|ERROR: advisory: PID cannot be read: x\nadvisory: PID already failed today\n
read and told the list|0|0|advisory: PID told\n
a traceback|1|1|Traceback (most recent call last):\nValueError: x\n
its message could not be sent|1|1|ERROR: advisory: PID the message could not be sent\n
the failed line of another product|1|1|advisory: other failed\n
the words only inside another line|1|1|ERROR: advisory: PID cannot be read: advisory: PID failed\n
wrong usage|2|1|usage: advisory-watch <project>\n
killed|137|1|
EOF
}

@test "advisory watch: told once a day for each product; a notice that could not be sent is tried again" {
    registry_of "demo:07:30" "later:07:30"
    echo 1 > "$BASE/adv_rc"
    SCHEDULE_DAILY_NTFY=false SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    [ "$(notices)" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 07:31" "$TOOL" --force
    SCHEDULE_DAILY_NOW="2026-12-07 07:32" "$TOOL" --force
    [ "$(notices)" = "2" ]
    grep -q '残る弱点の一覧(demo)' "$BASE/notices"
    grep -q '残る弱点の一覧(later)' "$BASE/notices"
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    [ "$(notices)" = "4" ]
}

@test "dark watch: a look that did not reach its end is told" {
    dark_on
    local n=10 name rc out
    while IFS='|' read -r name rc out; do
        n=$((n + 1))
        printf '%b' "$out" > "$BASE/dark_out"
        echo "$rc" > "$BASE/dark_rc"
        rm -f -- "${BASE:?}/notices"
        day "$n"
        [ "$(notices)" = "1" ] || { echo "$name: $(notices)"; return 1; }
        grep -q "後の見張り(demo): 終わりまで見られませんでした(終了コード $rc)" "$BASE/notices" || { echo "$name"; return 1; }
    done <<'EOF'
killed by the time limit|124|
an error|1|ERROR: cannot parse the registry\n
a traceback|1|Traceback (most recent call last):\nValueError: x\n
an end that is not known|7|watch: demo clean (0 dependency merges)\n
exit 0 without the clean line|0|
a clean line of another product|0|watch: other clean (0 dependency merges)\n
a clean line with a failed exit|1|watch: demo clean (0 dependency merges)\n
a pending line of another product|1|watch: other PR #3 https://example.invalid pending: x\n
an error beside the clean line|0|ERROR: x\nwatch: demo clean (0 dependency merges)\n
an error beside a pending line|1|watch: demo PR #3 https://example.invalid pending: x\nERROR: x\n
EOF
}

@test "dark watch: one that hangs is cut by the time limit, told, and the audit still runs" {
    dark_on
    cat > "$BASE/darkwatch" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$BASE/darkruns"
case "\$1" in
    watch) sleep 30 ;;
    audit) echo "audit: \$2 clean" ;;
esac
EOF
    local begun=$SECONDS
    SCHEDULE_DAILY_TIMEOUT=2 SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    [ $((SECONDS - begun)) -lt 20 ]
    [ "$(cat "$BASE/darkruns")" = "$(printf 'product demo\nwatch demo\naudit demo')" ]
    [ "$(notices)" = "1" ]
    grep -q '終わりまで見られませんでした(終了コード 124)' "$BASE/notices"
}

@test "dark watch: a failed look is told once a day for each product; a notice that could not be sent is tried again" {
    registry_of "demo:07:30" "later:07:30"
    printf 'features:\n  dark_watch: on\n' > "$BASE/settings.yaml"
    echo 'ERROR: x' > "$BASE/dark_out"
    echo 1 > "$BASE/dark_rc"
    SCHEDULE_DAILY_NTFY=false day 07
    [ "$(notices)" = "0" ]
    SCHEDULE_DAILY_NOW="2026-12-07 07:31" "$TOOL" --force
    SCHEDULE_DAILY_NOW="2026-12-07 07:32" "$TOOL" --force
    [ "$(notices)" = "2" ]
    day 08
    [ "$(notices)" = "4" ]
}

@test "dark watch: a look that cut the flag and then failed sends the stop notice alone" {
    dark_on
    echo 1 > "$BASE/dark_rc"
    printf 'watch: demo PR #3 url red: x\nstop: the flag was cut by the watch after a dependency merge\nERROR: x\n' > "$BASE/dark_out"
    day 07
    [ "$(notices)" = "1" ]
    grep -q '自動マージを止めました' "$BASE/notices"
}

# the merges by the App with no record of a passing judge: told once each, never called clean unless the command says so
URL=https://github.com/o/r/pull
found_line() { printf 'audit: demo PR #%s %s/%s was merged by the app and is not in the ledger\n' "$1" "$URL" "$1"; }
adopted_line() { printf 'no-record: demo PR #%s %s/%s was merged by the app with no record of a passing judge (recorded after the fact)\n' "$1" "$URL" "$1"; }
dark_on() {
    registry_of "demo:07:30"
    printf 'features:\n  dark_watch: on\n' > "$BASE/settings.yaml"
}
day() { SCHEDULE_DAILY_NOW="2026-12-$1 07:30" "$TOOL" --tick; }

@test "dark audit: a new finding is told once with its URL; a later one is told alone" {
    dark_on
    { found_line 3; echo 'stop: the flag was cut'; } > "$BASE/audit_out"
    echo 1 > "$BASE/audit_rc"
    day 07
    [ "$(notices)" = "1" ]
    grep -q "(demo): $URL/3。自動マージを止めました。" "$BASE/notices"
    day 08
    [ "$(notices)" = "1" ]
    { found_line 3; found_line 5; echo 'stop: the flag was cut'; } > "$BASE/audit_out"
    day 09
    [ "$(notices)" = "2" ]
    tail -n 1 "$BASE/notices" | grep -q "(demo): $URL/5。"
    ! tail -n 1 "$BASE/notices" | grep -q "$URL/3" || false
}

@test "dark audit: a notice that could not be sent is told again the next day" {
    dark_on
    { found_line 3; echo 'stop: the flag was cut'; } > "$BASE/audit_out"
    echo 1 > "$BASE/audit_rc"
    SCHEDULE_DAILY_NTFY=false day 07
    [ "$(notices)" = "0" ]
    day 08
    [ "$(notices)" = "1" ]
}

@test "dark audit: a stop file that could not be written is not told as a stop" {
    dark_on
    { found_line 3; echo 'stop: COULD NOT write the stop file'; } > "$BASE/audit_out"
    echo 1 > "$BASE/audit_rc"
    day 07
    grep -q '自動マージは止まっていません' "$BASE/notices"
    ! grep -q '止めました' "$BASE/notices" || false
}

@test "dark audit: a merge recorded after the fact is told once, though the audit is clean" {
    dark_on
    { adopted_line 9; echo 'audit: demo clean'; } > "$BASE/audit_out"
    day 07
    day 08
    [ "$(notices)" = "1" ]
    grep -q "$URL/9。後から台帳に記した PR" "$BASE/notices"
}

@test "dark audit: more than five findings: five URLs and the count of the rest, all noted as told" {
    dark_on
    { for n in 1 2 3 4 5 6 7; do found_line "$n"; done; echo 'stop: the flag was cut'; } > "$BASE/audit_out"
    echo 1 > "$BASE/audit_rc"
    day 07
    day 08
    [ "$(notices)" = "1" ]
    grep -q "$URL/5 ほか 2 件" "$BASE/notices"
    ! grep -q "$URL/6" "$BASE/notices" || false
}

@test "dark audit: what could not be read is said so, and is never taken as clean" {
    dark_on
    local n=10 name out rc
    while IFS='|' read -r name rc out; do
        n=$((n + 1))
        printf '%b' "$out" > "$BASE/audit_out"
        echo "$rc" > "$BASE/audit_rc"
        rm -f -- "${BASE:?}/notices"
        day "$n"
        [ "$(notices)" = "1" ] || { echo "$name"; return 1; }
        grep -q '読めなかったため確かめきれていません(demo)' "$BASE/notices" || { echo "$name"; return 1; }
    done <<'EOF'
an error|1|ERROR: cannot read the ledger\n
killed by the time limit|124|
exit 0 without the clean line|0|
a clean line of another project|0|audit: other clean\n
a clean line with a failed exit|1|audit: demo clean\n
EOF
}

@test "dark audit: a finding beside a failed read is told as both" {
    dark_on
    { found_line 3; echo 'stop: the flag was cut'; echo 'ERROR: not every pull request could be read: x'; } > "$BASE/audit_out"
    echo 1 > "$BASE/audit_rc"
    day 07
    [ "$(notices)" = "2" ]
    day 08
    [ "$(notices)" = "3" ]
    tail -n 1 "$BASE/notices" | grep -q '読めなかった'
}

@test "dark watch: a repository that is not a factory product is not looked at" {
    dark_on
    echo 3 > "$BASE/product_rc"
    day 07
    [ "$(cat "$BASE/darkruns")" = "product demo" ]
    [ "$(notices)" = "0" ]
}

# the test-duty watch is called once a day, after the set time, and its failure stops nothing
@test "test duty: called once a day, at or after the set time" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" "$TOOL" --tick
    [ ! -f "$BASE/dutyruns" ]
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 09:00" "$TOOL" --tick
    [ "$(wc -l < "$BASE/dutyruns" | tr -d ' ')" = "1" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/test_duty_date")" = "2026-12-07" ]
}

@test "test duty: a failing watch is logged and the other reads still run" {
    printf '1\n' > "$BASE/duty_rc"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    grep -q "test-duty-watch finished rc=1" "$SCHEDULE_DAILY_STATE/schedule_daily.log"
    [ "$(wc -l < "$BASE/imgruns" | tr -d ' ')" = "1" ]
    [ "$(runs)" = "1" ]
    [ "$(notices)" = "0" ]
}

# cmd_541: the daily look through .work is started in the background, so wait for what the fake writes.
wait_for_line() { # file, number of lines
    local i
    for i in $(seq 1 100); do
        [ -f "$1" ] && [ "$(wc -l < "$1")" -ge "$2" ] && return 0
        sleep 0.05
    done
    return 1
}

@test "work_gc daily: not before the set time, once on the first tick after it, and again the next day" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" "$TOOL" --tick
    sleep 0.3
    [ ! -f "$BASE/wgc.calls" ]
    SCHEDULE_DAILY_NOW="2026-12-07 19:00" "$TOOL" --tick
    wait_for_line "$BASE/wgc.calls" 1
    wait_for_line "$SCHEDULE_DAILY_STATE/work_gc_daily_date" 1
    SCHEDULE_DAILY_NOW="2026-12-07 19:01" "$TOOL" --tick
    sleep 0.3
    [ "$(wc -l < "$BASE/wgc.calls")" = 1 ]
    grep -qxF -- "--daily stamp=$SCHEDULE_DAILY_STATE/work_gc_daily_date today=2026-12-07" "$BASE/wgc.calls"
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    wait_for_line "$BASE/wgc.calls" 2
}

@test "work_gc daily: without a stamp (another run holds the lock) a later tick calls it again" {
    : > "$BASE/wgc.busy"
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    wait_for_line "$BASE/wgc.calls" 1
    SCHEDULE_DAILY_NOW="2026-12-07 08:01" "$TOOL" --tick
    wait_for_line "$BASE/wgc.calls" 2
}

@test "work_gc daily: a long sweep does not make the tick or the reader wait" {
    printf '5\n' > "$BASE/wgc.wait"
    local from=$SECONDS
    SCHEDULE_DAILY_NOW="2026-12-07 08:00" "$TOOL" --tick
    [ $((SECONDS - from)) -lt 4 ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/last_run_date")" = "2026-12-07" ]
}

# the storage notice runs in the background: wait for its line
wait_storn() {
    local i
    for i in $(seq 1 50); do
        [ "$(wc -l < "$BASE/stornruns" 2>/dev/null || echo 0)" -ge "$1" ] && return 0
        sleep 0.1
    done
    return 1
}

@test "storage notice: not before the set time, once a day after it" {
    SCHEDULE_DAILY_NOW="2026-01-05 07:29" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ ! -f "$SCHEDULE_DAILY_STATE/storage_notice_date" ]
    SCHEDULE_DAILY_NOW="2026-01-05 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    wait_storn 1
    SCHEDULE_DAILY_NOW="2026-01-05 09:00" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    sleep 0.5
    [ "$(cat "$BASE/stornruns")" = "storn daily" ]
    SCHEDULE_DAILY_NOW="2026-01-06 07:30" run "$TOOL" --tick
    wait_storn 2
}

@test "storage notice: a long one does not hold up the tick or the reader" {
    echo 3 > "$BASE/storn_sleep"
    SCHEDULE_DAILY_NOW="2026-01-05 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    [ -f "$BASE/runs" ]
    [ ! -f "$BASE/stornruns" ]
    wait_storn 1
}

# cmd_541: a new script comes without the run permission unless it is set by hand; the notice must not go silent
@test "storage notice: the script is run with bash, also without the run permission" {
    chmod -x "$BASE/storn"
    SCHEDULE_DAILY_NOW="2026-01-05 07:30" run "$TOOL" --tick
    [ "$status" -eq 0 ]
    wait_storn 1
    [ "$(cat "$BASE/stornruns")" = "storn daily" ]
}

@test "the clean-up of /tmp runs once a day with --daily, after the time, and its failure does not stop the reader" {
    SCHEDULE_DAILY_NOW="2026-12-07 07:29" "$TOOL" --tick
    [ ! -e "$BASE/cleanruns" ]
    echo 1 > "$BASE/clean_rc"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-07 09:00" "$TOOL" --tick
    [ "$(cat "$BASE/cleanruns")" = "clean --daily" ]
    grep -q 'tmp-clean finished rc=1' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
    [ "$(runs)" = "1" ]
    SCHEDULE_DAILY_NOW="2026-12-08 07:30" "$TOOL" --tick
    [ "$(wc -l < "$BASE/cleanruns")" -eq 2 ]
}

@test "without the clean-up script the day is not stamped" {
    export SCHEDULE_DAILY_TMP_CLEAN="$BASE/none"
    SCHEDULE_DAILY_NOW="2026-12-07 07:30" "$TOOL" --tick
    [ ! -e "$SCHEDULE_DAILY_STATE/tmp_clean_date" ]
}

# ---- cmd_541: a run whose state lives elsewhere calls no real tool -----------------------------
# A camp of its own with a mark in place of every real tool. The list of the tools is read from the script itself
# (every $(real <path>) in it), so a tool added later is covered without touching these tests.
camp_of() { # the script under test, its name
    CAMP="$BASE/camp"; MARKS="$BASE/marks"; : > "$MARKS"
    mkdir -p "$CAMP/scripts/factory" "$CAMP/config" "$CAMP/logs/schedule_daily" "$BASE/elsewhere"
    cp "$1" "$CAMP/scripts/factory/$2"
    printf 'features:\n  dark_watch: on\n  docker_gc: list\n  slack_send: on\n' > "$CAMP/config/settings.yaml"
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

@test "a state elsewhere and no tool named: no real tool of the repo is called" {
    camp_of "$TOOL" schedule-daily
    bare SCHEDULE_DAILY_STATE="$BASE/elsewhere" bash "$CAMP/scripts/factory/schedule-daily" --tick
    sleep 1
    [ "$(cat "$MARKS")" = "" ]
}

@test "the real camp (no state named): every real tool is still called" {
    camp_of "$TOOL" schedule-daily
    bare bash "$CAMP/scripts/factory/schedule-daily" --tick
    local i
    for i in $(seq 1 200); do [ -z "$(not_called)" ] && break; sleep 0.1; done
    [ "$(not_called)" = "" ]
}

@test "every tool of the repo is reached through real(), and production names no state" {
    run bash -c "grep -v '^[[:space:]]*#' '$TOOL' | grep -nE '[$][{]?ROOT[}]?\"?/scripts|&& (bash|python3( -I)?) scripts/'"
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
    run grep -rn 'SCHEDULE_DAILY_STATE' "$REPO/lib" "$REPO/shutsujin_departure.sh"
    [ "$status" -eq 1 ]
}

# ---- cmd_541: the notice of a dead guard when its mark cannot be written or read -----------------
# a tick every minute from 08:50 to 09:19 with a guard.pid that has nothing behind it: how many notices
guard_gone_ticks() {
    local m
    mkdir -p "$SCHEDULE_DAILY_STATE"
    echo 999999999 > "$SCHEDULE_DAILY_STATE/guard.pid"
    touch -d "@$(( $(date +%s) - 3600 ))" "$SCHEDULE_DAILY_STATE/guard.pid"
    for ((m = 530; m < 560; m++)); do
        SCHEDULE_DAILY_NOW="$(printf '2026-12-07 %02d:%02d' $((m / 60)) $((m % 60)))" "$TOOL" --tick > /dev/null 2>&1
    done
    grep -c 'schedule-guard, which watches' "$BASE/notices" 2>/dev/null || true
}
mark() { printf '2026-12-06\n' > "$SCHEDULE_DAILY_STATE/guard_missing_notified"; chmod "$1" "$SCHEDULE_DAILY_STATE/guard_missing_notified"; }

@test "a dead guard, mark writable: told once" {
    mkdir -p "$SCHEDULE_DAILY_STATE"; mark 644
    got="$(guard_gone_ticks)"; echo "guard gone, writable: $got" >&3
    [ "$got" = "1" ]
}

@test "a dead guard, mark not writable: still told once" {
    mkdir -p "$SCHEDULE_DAILY_STATE"; mark 400
    got="$(guard_gone_ticks)"; echo "guard gone, not writable: $got" >&3
    [ "$got" = "1" ]
}

@test "a dead guard, mark not readable: still told once" {
    mkdir -p "$SCHEDULE_DAILY_STATE"; mark 200
    got="$(guard_gone_ticks)"; echo "guard gone, not readable: $got" >&3
    [ "$got" = "1" ]
}

@test "a dead guard, neither record usable: the 09:00 and 09:01 ticks only" {
    mkdir -p "$SCHEDULE_DAILY_STATE"; mark 400
    : > "$NOTICE_CAP_SPARE"
    got="$(guard_gone_ticks)"; echo "guard gone, neither: $got" >&3
    [ "$got" = "2" ]
}

@test "a dead guard, the second record opens but cannot be written: the 09:00 and 09:01 ticks only" {
    mkdir -p "$SCHEDULE_DAILY_STATE"; mark 400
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
    got="$(guard_gone_ticks)"; echo "guard gone, second record full: $got" >&3
    [ "$got" = "2" ]
}

# ---- cmd_546: the weekly look at the list of put-off items --------------------------------------
caveat_fake() {
    cat > "$BASE/caveat.py" <<EOF2
import os, sys
open("$BASE/caveatruns", "a").write(" ".join(sys.argv[1:]) + " settings=" + os.environ["CAVEAT_WATCH_SETTINGS"] + "\\n")
try:
    sys.exit(int(open("$BASE/caveat_rc").read()))
except FileNotFoundError:
    pass
EOF2
    export SCHEDULE_DAILY_CAVEAT_WATCH="$BASE/caveat.py"
}

@test "cmd_546: caveat-watch is called once a day, at or after the set time, with that day" {
    caveat_fake
    SCHEDULE_DAILY_NOW="2026-12-29 07:29" "$TOOL" --tick
    [ ! -e "$BASE/caveatruns" ]
    SCHEDULE_DAILY_NOW="2026-12-29 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-29 09:00" "$TOOL" --tick
    [ "$(cat "$BASE/caveatruns")" = "--today 2026-12-29 settings=$BASE/settings.yaml" ]
    SCHEDULE_DAILY_NOW="2026-12-30 09:00" "$TOOL" --tick
    [ "$(wc -l < "$BASE/caveatruns")" -eq 2 ]
    [ "$(notices)" = 0 ]
}

@test "cmd_546: a failed caveat-watch is told once a day and the reader still runs" {
    caveat_fake
    echo 1 > "$BASE/caveat_rc"
    SCHEDULE_DAILY_NOW="2026-12-29 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-29 08:00" "$TOOL" --tick
    [ "$(grep -c '控えの週の見直し' "$BASE/notices")" = 1 ]
    [ "$(runs)" = 1 ]
}

@test "cmd_546: a caveat-watch that does not exist is skipped without a stamp" {
    export SCHEDULE_DAILY_CAVEAT_WATCH="$BASE/no-such-caveat-watch"
    SCHEDULE_DAILY_NOW="2026-12-29 07:30" "$TOOL" --tick
    [ ! -e "$SCHEDULE_DAILY_STATE/caveat_watch_date" ]
    [ "$(runs)" = 1 ]
}

# ---- cmd_547: the before and after of a change of a seat ----------------------------------------
seat_fake() {
    cat > "$BASE/seat.py" <<EOF2
import sys
open("$BASE/seatruns", "a").write(" ".join(sys.argv[1:]) + "\\n")
try:
    sys.exit(int(open("$BASE/seat_rc").read()))
except FileNotFoundError:
    pass
EOF2
    export SCHEDULE_DAILY_SEAT_LOAD="$BASE/seat.py"
}

@test "cmd_547: seat-load is called as due once a day, at or after the set time" {
    seat_fake
    SCHEDULE_DAILY_NOW="2026-12-29 07:29" "$TOOL" --tick
    [ ! -e "$BASE/seatruns" ]
    SCHEDULE_DAILY_NOW="2026-12-29 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-29 09:00" "$TOOL" --tick
    [ "$(cat "$BASE/seatruns")" = "due" ]
    SCHEDULE_DAILY_NOW="2026-12-30 09:00" "$TOOL" --tick
    [ "$(wc -l < "$BASE/seatruns")" -eq 2 ]
    [ "$(notices)" = 0 ]
}

@test "cmd_547: a failed seat-load is told once a day and the reader still runs" {
    seat_fake
    echo 1 > "$BASE/seat_rc"
    SCHEDULE_DAILY_NOW="2026-12-29 07:30" "$TOOL" --tick
    SCHEDULE_DAILY_NOW="2026-12-29 08:00" "$TOOL" --tick
    [ "$(grep -c '席の前後の比べの紙' "$BASE/notices")" = 1 ]
    [ "$(runs)" = 1 ]
}

@test "cmd_547: a seat-load that does not exist is skipped without a stamp" {
    export SCHEDULE_DAILY_SEAT_LOAD="$BASE/no-such-seat-load"
    SCHEDULE_DAILY_NOW="2026-12-29 07:30" "$TOOL" --tick
    [ ! -e "$SCHEDULE_DAILY_STATE/seat_load_date" ]
    [ "$(runs)" = 1 ]
}

# ---- cmd_554: the daily read of what the owner did on GitHub -------------------------------------
owner_fake() {
    cat > "$BASE/owner.py" <<EOF2
import sys, time
open("$BASE/ownerruns", "a").write(" ".join(sys.argv[1:]) + "\\n")
try:
    time.sleep(float(open("$BASE/owner_sleep").read()))
except FileNotFoundError:
    pass
try:
    sys.exit(int(open("$BASE/owner_rc").read()))
except FileNotFoundError:
    pass
EOF2
    export SCHEDULE_DAILY_OWNER_EVENTS="$BASE/owner.py"
}
owner_logged() { # wait for the background run to leave its line
    local i
    for i in $(seq 1 100); do grep -q "owner-events sync finished rc=$1" "$SCHEDULE_DAILY_STATE/schedule_daily.log" 2>/dev/null && return 0; sleep 0.1; done
    return 1
}

@test "cmd_554: owner_events is asked for its daily sync once a day, at or after the set time" {
    owner_fake
    SCHEDULE_DAILY_NOW="2026-12-30 07:29" "$TOOL" --tick
    [ ! -e "$SCHEDULE_DAILY_STATE/owner_events_date" ]
    SCHEDULE_DAILY_NOW="2026-12-30 07:30" "$TOOL" --tick
    owner_logged 0
    SCHEDULE_DAILY_NOW="2026-12-30 09:00" "$TOOL" --tick
    sleep 0.5
    [ "$(cat "$BASE/ownerruns")" = "sync --source=daily" ]
    SCHEDULE_DAILY_NOW="2026-12-31 09:00" "$TOOL" --tick
    local i
    for i in $(seq 1 100); do [ "$(wc -l < "$BASE/ownerruns")" -eq 2 ] && break; sleep 0.1; done
    [ "$(wc -l < "$BASE/ownerruns")" -eq 2 ]
}

@test "cmd_554: a failing owner_events is only logged: the reader still runs and no notice is sent" {
    owner_fake
    echo 1 > "$BASE/owner_rc"
    SCHEDULE_DAILY_NOW="2026-12-30 07:30" "$TOOL" --tick
    owner_logged 1
    [ "$(runs)" = 1 ]
    [ "$(notices)" = 0 ]
}

cut_owner() { # <exit code of each run, the last one repeats>
    printf '%s\n' "$@" > "$BASE/owner_rcs"
    cat > "$BASE/owner.py" <<EOF2
import sys
open("$BASE/ownerruns", "a").write(" ".join(sys.argv[1:]) + "\\n")
rcs = open("$BASE/owner_rcs").read().split()
n = sum(1 for _ in open("$BASE/ownerruns"))
sys.exit(int(rcs[min(n, len(rcs)) - 1]))
EOF2
    export SCHEDULE_DAILY_OWNER_EVENTS="$BASE/owner.py"
}

@test "cmd_554: a daily sync cut off by the time limit is called again, and stops when a run finishes" {
    local cut day=30
    mkdir -p "$SCHEDULE_DAILY_STATE"
    for cut in 124 137; do
        : > "$BASE/ownerruns"
        : > "$SCHEDULE_DAILY_STATE/schedule_daily.log"
        cut_owner "$cut" 0
        SCHEDULE_DAILY_NOW="2026-12-$((day++)) 07:30" "$TOOL" --tick
        owner_logged 0
        sleep 0.5
        [ "$(wc -l < "$BASE/ownerruns")" -eq 2 ]
    done
}

@test "cmd_554: a daily sync that is cut off every time is called four times and no more" {
    cut_owner 124
    SCHEDULE_DAILY_NOW="2026-12-30 07:30" "$TOOL" --tick
    local i
    for i in $(seq 1 100); do [ "$(wc -l < "$BASE/ownerruns" 2>/dev/null || echo 0)" -ge 4 ] && break; sleep 0.1; done
    sleep 0.5
    [ "$(wc -l < "$BASE/ownerruns")" -eq 4 ]
}

@test "cmd_554: a daily sync that fails for another reason is not called again" {
    cut_owner 1 0
    SCHEDULE_DAILY_NOW="2026-12-30 07:30" "$TOOL" --tick
    owner_logged 1
    sleep 0.5
    [ "$(wc -l < "$BASE/ownerruns")" -eq 1 ]
}

@test "cmd_554: a slow owner_events does not make the tick or the reader wait" {
    owner_fake
    echo 5 > "$BASE/owner_sleep"
    local t0=$SECONDS
    SCHEDULE_DAILY_NOW="2026-12-30 07:30" "$TOOL" --tick
    [ $((SECONDS - t0)) -lt 4 ]
    [ "$(runs)" = 1 ]
    owner_logged 0
}

@test "cmd_554: an owner_events that does not exist is skipped without a stamp" {
    export SCHEDULE_DAILY_OWNER_EVENTS="$BASE/no-such-owner-events"
    SCHEDULE_DAILY_NOW="2026-12-30 07:30" "$TOOL" --tick
    [ ! -e "$SCHEDULE_DAILY_STATE/owner_events_date" ]
    [ "$(runs)" = 1 ]
}

@test "cmd_554: the receiver of the signals is asked to be there just before the daily sync, once a day; its failure does not stop it" {
    owner_fake
    cat > "$BASE/belllib.sh" <<EOF2
start_github_bell_if_missing() { echo "bell \$1 before=\$([ -e "$BASE/ownerruns" ] && echo no || echo yes)" >> "$BASE/bellruns"; return 1; }
EOF2
    export SCHEDULE_DAILY_GITHUB_BELL_LIB="$BASE/belllib.sh"
    SCHEDULE_DAILY_NOW="2026-12-30 07:30" "$TOOL" --tick
    owner_logged 0
    SCHEDULE_DAILY_NOW="2026-12-30 09:00" "$TOOL" --tick
    [ "$(cat "$BASE/bellruns")" = "bell $REPO before=yes" ]
    grep -q 'github-bell start failed' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
    [ "$(runs)" = 1 ]
}

# ---- cmd_556: the unanswered items in Slack once a day, and the Slack receiver that must be there ---------------
slack_on() { # <send> [<main>]
    printf 'features:\n  slack_send: %s\n  slack_main: %s\n' "$1" "${2:-off}" > "$BASE/settings.yaml"
}
digest_fake() { # its exit code is read from $BASE/digest_rc (default 0)
    export SLACK_TEST=1 SLACK_QUEUE_DIR="$BASE/slack_queue" SLACK_STATE_DIR="$BASE/slack_state"
    cat > "$BASE/slack_post.py" <<EOF2
import os, sys, time
try:
    time.sleep(float(open("$BASE/digest_sleep").read()))
except FileNotFoundError:
    pass
open("$BASE/digests", "a").write(" ".join(sys.argv[1:]) + " settings=" + os.environ.get("SLACK_SETTINGS_FILE", "-") + "\\n")
try:
    sys.exit(int(open("$BASE/digest_rc").read()))
except FileNotFoundError:
    pass
EOF2
    export SCHEDULE_DAILY_SLACK_POST="$BASE/slack_post.py"
}
digests() { if [ -f "$BASE/digests" ]; then wc -l < "$BASE/digests" | tr -d ' '; else echo 0; fi; }
digest_logged() { # <how many finished runs are in the log>
    local i
    for i in $(seq 1 100); do
        [ "$(grep -c 'slack-digest finished' "$SCHEDULE_DAILY_STATE/schedule_daily.log" 2>/dev/null)" -ge "$1" ] && return 0
        sleep 0.1
    done
    return 1
}
at() { SCHEDULE_DAILY_NOW="$1" "$TOOL" --tick; }

@test "cmd_556: digest is not called while slack_send is off, whatever its spelling" {
    digest_fake
    local v
    for v in off true '"on"' 'ON' ''; do
        slack_on "$v" on
        at "2026-12-31 07:30"
    done
    sleep 0.5
    [ "$(digests)" = 0 ]
    [ ! -e "$SCHEDULE_DAILY_STATE/slack_digest_date" ]
}

@test "cmd_556: digest is called once a day at or after the set time, and the day is stamped" {
    digest_fake
    slack_on 'on   # send'
    at "2026-12-31 07:29"
    [ ! -e "$SCHEDULE_DAILY_STATE/slack_digest_try" ]
    at "2026-12-31 07:30"
    digest_logged 1
    at "2026-12-31 07:31"
    at "2026-12-31 18:00"
    sleep 0.5
    [ "$(cat "$BASE/digests")" = "digest settings=$BASE/settings.yaml" ]
    [ "$(cat "$SCHEDULE_DAILY_STATE/slack_digest_date")" = 2026-12-31 ]
    at "2027-01-01 09:00"          # a loop that starts late in the morning still sends the day's post
    digest_logged 2
    [ "$(digests)" = 2 ]
}

@test "cmd_556: a digest that did not end well is not stamped: again 60 minutes later, 3 times at most" {
    digest_fake
    slack_on on
    echo 1 > "$BASE/digest_rc"
    at "2026-12-31 07:30"; digest_logged 1
    [ ! -e "$SCHEDULE_DAILY_STATE/slack_digest_date" ]
    at "2026-12-31 08:29"; sleep 0.5
    [ "$(digests)" = 1 ]
    at "2026-12-31 08:30"; digest_logged 2
    at "2026-12-31 09:30"; digest_logged 3
    at "2026-12-31 11:00"; at "2026-12-31 20:00"; sleep 0.5
    [ "$(digests)" = 3 ]
    [ "$(notices)" = 0 ]
    rm -f "$BASE/digest_rc"
    at "2027-01-01 07:30"; digest_logged 4
    [ "$(cat "$SCHEDULE_DAILY_STATE/slack_digest_date")" = 2027-01-01 ]
}

@test "cmd_556: a slow digest does not make the tick or the reader wait" {
    digest_fake
    slack_on on
    echo 5 > "$BASE/digest_sleep"
    local t0=$SECONDS
    at "2026-12-31 07:30"
    [ $((SECONDS - t0)) -lt 4 ]
    [ "$(runs)" = 1 ]
    digest_logged 1
}

@test "cmd_556: a digest script that does not exist is skipped without a stamp or a try" {
    export SCHEDULE_DAILY_SLACK_POST="$BASE/no-such-slack-post.py"
    slack_on on
    at "2026-12-31 07:30"
    [ ! -e "$SCHEDULE_DAILY_STATE/slack_digest_date" ]
    [ ! -e "$SCHEDULE_DAILY_STATE/slack_digest_try" ]
    [ "$(runs)" = 1 ]
}

bridge_fake() { # <what the start function answers: OK | START | SKIP | fail>
    export SLACK_TEST=1 SLACK_QUEUE_DIR="$BASE/slack_queue" SLACK_STATE_DIR="$BASE/slack_state"
    cat > "$BASE/bridgelib.sh" <<EOF2
start_slack_bridge_if_missing() {
    echo "\$1" >> "$BASE/bridgecalls"
    case "$1" in
        fail) return 1 ;;
        *) echo "[now] [$1] slack_bridge" ;;
    esac
}
EOF2
    export SCHEDULE_DAILY_SLACK_BRIDGE_LIB="$BASE/bridgelib.sh"
}
bridge_calls() { if [ -f "$BASE/bridgecalls" ]; then wc -l < "$BASE/bridgecalls" | tr -d ' '; else echo 0; fi; }

@test "cmd_556: the Slack receiver is asked to be there once a day at or after the set time" {
    bridge_fake OK
    at "2026-12-31 07:29"
    [ "$(bridge_calls)" = 0 ]
    at "2026-12-31 07:30"; at "2026-12-31 07:31"; at "2026-12-31 23:00"
    [ "$(cat "$BASE/bridgecalls")" = "$REPO" ]
    at "2027-01-01 07:30"
    [ "$(bridge_calls)" = 2 ]
    [ "$(notices)" = 0 ]
}

@test "cmd_556: a receiver that was gone is told over ntfy only at stage 3 (slack_send and slack_main on), once" {
    bridge_fake START
    slack_on on off
    at "2026-12-28 07:30"
    slack_on off on
    at "2026-12-29 07:30"
    [ "$(notices)" = 0 ]
    slack_on on on
    at "2026-12-30 07:30"; at "2026-12-30 08:00"
    [ "$(notices)" = 1 ]
    grep -q -- '^--no-slack Slack の受け手が動いていなかったので、起こし直しました。' "$BASE/notices"
}

@test "cmd_556: a receiver that was there is not told of; one that cannot be started is" {
    slack_on on on
    bridge_fake OK
    at "2026-12-28 07:30"
    [ "$(notices)" = 0 ]
    bridge_fake SKIP
    at "2026-12-29 07:30"
    [ "$(notices)" = 1 ]
    bridge_fake fail
    at "2026-12-30 07:30"
    [ "$(notices)" = 2 ]
    [ "$(grep -c '起こせませんでした' "$BASE/notices")" = 2 ]
    [ "$(runs)" = 3 ]
}

@test "cmd_556: a notice of the gone receiver that could not be sent is sent on a later tick" {
    bridge_fake START
    slack_on on on
    mv "$BASE/ntfy" "$BASE/ntfy.ok"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$BASE/ntfy"; chmod +x "$BASE/ntfy"
    at "2026-12-31 07:30"
    [ ! -e "$SCHEDULE_DAILY_STATE/slack_bridge_told" ]
    mv "$BASE/ntfy.ok" "$BASE/ntfy"
    at "2026-12-31 07:31"; at "2026-12-31 07:32"
    [ "$(notices)" = 1 ]
    [ "$(bridge_calls)" = 1 ]
}

@test "cmd_556: just after the loop started the look at the receiver waits, later it is made" {
    bridge_fake START
    slack_on on on
    mkdir -p "$SCHEDULE_DAILY_STATE"
    echo "$$" > "$SCHEDULE_DAILY_STATE/loop.pid"
    at "2026-12-31 07:30"
    [ "$(bridge_calls)" = 0 ]
    [ "$(notices)" = 0 ]
    [ ! -e "$SCHEDULE_DAILY_STATE/slack_bridge_date" ]
    touch -d "@$(($(date +%s) - 300))" "$SCHEDULE_DAILY_STATE/loop.pid"
    at "2026-12-31 07:33"
    [ "$(bridge_calls)" = 1 ]
}

@test "cmd_556: with the real start function and no receiver script, nothing is started and nothing is told" {
    # the real function, asked about a camp of this test that holds no receiver
    cat > "$BASE/bridgelib.sh" <<EOF2
. "$REPO/lib/watcher_lifecycle.sh"
eval "\$(declare -f start_slack_bridge_if_missing | sed '1s/^start_slack_bridge_if_missing/real_start/')"
start_slack_bridge_if_missing() { real_start "$BASE/nocamp"; }
EOF2
    export SCHEDULE_DAILY_SLACK_BRIDGE_LIB="$BASE/bridgelib.sh"
    at "2026-12-31 07:30"
    grep -q 'slack-bridge: .*\[SKIP\] scripts/slack_bridge.py' "$SCHEDULE_DAILY_STATE/schedule_daily.log"
    [ ! -e "$BASE/nocamp" ]
    [ "$(notices)" = 0 ]
    [ "$(runs)" = 1 ]
}

@test "cmd_556: ticks with nothing to tell write nothing to standard error" {
    digest_fake
    bridge_fake OK
    slack_on on on
    SCHEDULE_DAILY_NOW="2026-12-31 07:30" "$TOOL" --tick 2> "$BASE/errs"
    digest_logged 1
    SCHEDULE_DAILY_NOW="2026-12-31 07:31" "$TOOL" --tick 2>> "$BASE/errs"
    [ ! -s "$BASE/errs" ] || { cat "$BASE/errs"; return 1; }
}
