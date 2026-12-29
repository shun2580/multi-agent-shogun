#!/usr/bin/env bats
# test_night_quiet_need.bats — cmd_541: features.night_quiet holds nothing on a night on which the tool certainly
# stops nothing (lib/night_stop.sh ns_no_stop, lib/night_quiet.sh night_quiet_nothing_stops).
# Everything is under BATS_TEST_TMPDIR; the night tool, its records and the disks are stand-ins.
# Night of 2027-01-15 (JST); the tool is started at 3:00.

setup() {
    export TZ=Asia/Tokyo
    unset TMUX TMUX_PANE NS_DIR NS_NOW
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    R="$BATS_TEST_TMPDIR/root"
    W="$BATS_TEST_TMPDIR/win"
    D=2027-01-15
    T3=$(date -d "$D 03:00" +%s)
    GB=1073741824
    mkdir -p "$R/config" "$R/lib" "$R/scripts" "$R/queue/inbox" "$W/tool" "$BATS_TEST_TMPDIR/bin"
    local c
    for c in docker curl; do
        printf '#!/bin/sh\necho "%s $*" >> "%s/called"\nexit 1\n' "$c" "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/$c"
        chmod +x "$BATS_TEST_TMPDIR/bin/$c"
    done
    PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    cp "$REPO/scripts/windows/compact-wsl.ps1" "$W/tool/compact-wsl.ps1"
    export NS_TOOL="$W/tool/compact-wsl.ps1" NS_STATE_FILE="$W/wsl-state.txt" NS_DISK="$W/ext4.vhdx" \
        NS_COMPACT_LOG="$W/compact.log"
    export NIGHT_QUIET_STATE_FILE="$W/wsl-state.txt" NIGHT_QUIET_UBUNTU_DISK="$W/ext4.vhdx" \
        NIGHT_QUIET_DOCKER_DISK="$W/docker.vhdx" NIGHT_QUIET_ROOT_GB=1007
    flags off
    after_gb 90
    truncate -s 131G "$W/ext4.vhdx"
    docker_gb 21
}

teardown() {
    [ ! -e "$BATS_TEST_TMPDIR/called" ]
}

flags() { # <night_stop value | none>
    {
        printf 'features:\n  night_quiet: on\n'
        [ "$1" = none ] || printf '  night_stop: %s\n' "$1"
    } > "$R/config/settings.yaml"
}
after_gb() { printf '126004232192 0 1 74 %s\n' $(($1 * GB)) > "$W/wsl-state.txt"; }
docker_gb() { rm -f "$W/docker.vhdx"; truncate -s "${1}G" "$W/docker.vhdx"; }
at() { date -d "$D $1" +%s; }
# records of the tool: ago <file> <seconds before 3:00>
ago() { printf 'x\n' > "$W/tool/$1"; touch -d "@$((T3 - $2))" "$W/tool/$1"; }
number() { printf '%s\n' "$2" > "$W/tool/$1"; }
no_records() { rm -f "$W"/tool/last-*.txt "$W"/tool/gain-*.txt "$W"/tool/root-*.txt "$W"/tool/grow-*.txt; rm -rf "${R:?}/logs"; }

# active [HH:MM] [repo of the lib] — status 0 = the prompt is held
active() {
    local now
    now=$(at "${1:-02:30}")
    touch -d "@$now" "$W/wsl-state.txt"
    run bash -c '. "$1/lib/night_quiet.sh"; night_quiet_active "$2" "$3"' _ "${2:-$REPO}" "$R" "$now"
}
held() { active "$@"; [ "$status" -eq 0 ] || { echo "not held: $output"; return 1; }; }
free() { active "$@"; [ "$status" -eq 1 ] || { echo "held (status $status): $output"; return 1; }; }
# the verdict of night_stop for the same records
verdict() {
    rm -rf "${R:?}/logs"
    touch -d "@$(at 00:00)" "$W/wsl-state.txt"
    bash -c '. "$1/lib/night_stop.sh"; ns_judge "$2" "$3"' _ "$REPO" "$R" "$(at 00:00)" > /dev/null
    cut -f1,4 "$R/logs/night_stop/$D/verdict" | tr '\t' ' '
}

@test "T-NQN-1: stopped recently — the tool stops nothing, not even for Docker: not held whatever night_stop says" {
    local v
    for v in off none observe on; do
        no_records
        flags "$v"
        held
        ago last-stop.txt 86400
        if [ "$v" = observe ] || [ "$v" = on ]; then [ "$(verdict)" = "noneed too-soon" ]; fi
        free 02:00
        free 05:59
        docker_gb 40
        free
        docker_gb 21
    done
}

@test "T-NQN-2: cooldown, small-last, grow given up — only Docker could stop: held over its limit, not at it" {
    local c
    for c in cooldown small-last grow-stopped; do
        no_records
        case "$c" in
            cooldown) ago last-wsl.txt 3600 ;;
            small-last) ago last-wsl.txt $((10 * 86400)); number gain-wsl.txt "$GB" ;;
            grow-stopped) number root-wsl.txt 100; number grow-fails.txt 2 ;;
        esac
        export NIGHT_QUIET_ROOT_GB=1007
        [ "$c" != grow-stopped ] || export NIGHT_QUIET_ROOT_GB=150
        flags on
        [ "$(verdict)" = "noneed $c" ]
        rm -rf "${R:?}/logs"
        flags off
        docker_gb 30
        free || { echo "$c at the limit"; false; }
        docker_gb 31
        held || { echo "$c over the limit"; false; }
        # Docker's size cannot be read: not certain
        rm -f "$W/docker.vhdx"
        held || { echo "$c without the Docker disk"; false; }
        docker_gb 21
    done
}

@test "T-NQN-3: a night the tool can stop stays held, and the day counts are those of the verdict" {
    local c
    # nothing recorded; / to be grown back, stopped yesterday or not; a small result long ago; stopped 3 days and
    # 10 minutes before 3:00
    for c in none grow-back small-old stop-old; do
        no_records
        export NIGHT_QUIET_ROOT_GB=1007
        case "$c" in
            none) ;;
            grow-back) number root-wsl.txt 100; number grow-fails.txt 1; ago last-stop.txt 86400; export NIGHT_QUIET_ROOT_GB=150 ;;
            small-old) ago last-wsl.txt $((31 * 86400)); number gain-wsl.txt "$GB" ;;
            stop-old) ago last-stop.txt $((3 * 86400 + 600)) ;;
        esac
        flags on
        [[ "$(verdict)" == need* ]] || { echo "$c: $(cat "$R/logs/night_stop/$D/verdict")"; false; }
        rm -rf "${R:?}/logs"
        flags off
        held || { echo "$c"; false; }
    done
    # 2 days 23h50m before 3:00 (a stop at 3:10 three days ago): too soon for the run of 3:00
    no_records
    export NIGHT_QUIET_ROOT_GB=1007
    ago last-stop.txt $((3 * 86400 - 600))
    flags on
    [ "$(verdict)" = "noneed too-soon" ]
    free
}

@test "T-NQN-4: tonight's verdict need, unknown or broken — held even when the records say stopped recently" {
    local line
    ago last-stop.txt 86400
    flags on
    for line in "need	$(at 00:00)	1	estimate 41.0" "unknown	$(at 00:00)	2	timeout" "garbage" ""; do
        mkdir -p "$R/logs/night_stop/$D"
        printf '%s\n' "$line" > "$R/logs/night_stop/$D/verdict"
        held || { echo "[$line]"; false; }
    done
    printf 'noneed\t%s\t1\ttoo-soon\n' "$(at 00:00)" > "$R/logs/night_stop/$D/verdict"
    free
    # yesterday's verdict is not tonight's
    mv "$R/logs/night_stop/$D" "$R/logs/night_stop/2027-01-14"
    printf 'need\t%s\t1\tx\n' "$(at 00:00)" > "$R/logs/night_stop/2027-01-14/verdict"
    free
}

@test "T-NQN-5: the tool or its records cannot be read, or lib/night_stop.sh is missing — held as before" {
    ago last-stop.txt 86400
    free
    mv "$W/tool/compact-wsl.ps1" "$W/tool/compact-wsl.gone"
    held
    # an installed tool that writes no RESULT line is not judged
    sed '/RESULT /d' "$W/tool/compact-wsl.gone" > "$W/tool/compact-wsl.ps1"
    held
    sed '/^\$StopEveryDays/d' "$W/tool/compact-wsl.gone" > "$W/tool/compact-wsl.ps1"
    held
    # without RootMinGB a / left small would not be seen, and the run that grows it back ignores a recent stop
    sed '/^\$RootMinGB/d' "$W/tool/compact-wsl.gone" > "$W/tool/compact-wsl.ps1"
    number root-wsl.txt 100
    NIGHT_QUIET_ROOT_GB=150 held
    rm -f "$W/tool/root-wsl.txt"
    cp "$W/tool/compact-wsl.gone" "$W/tool/compact-wsl.ps1"
    free
    mkdir -p "$BATS_TEST_TMPDIR/old/lib"
    cp "$REPO/lib/night_quiet.sh" "$BATS_TEST_TMPDIR/old/lib/"
    held 02:30 "$BATS_TEST_TMPDIR/old"
}

@test "T-NQN-6: a Windows side that never answers about the records — held, within NS_IO_SEC" {
    local t0 hs="$BATS_TEST_TMPDIR/hang"
    mkdir -p "$hs"
    ago last-stop.txt 86400
    printf '#!/bin/sh\ncase "$*" in *last-stop.txt) ;; *) exec %s "$@" ;; esac\nexec 3>&-\ntrap "" TERM\n: > "%s/hung"\nexec sleep 8\n' \
        "$(command -v stat)" "$hs" > "$hs/stat"
    chmod +x "$hs/stat"
    t0=$SECONDS
    PATH="$hs:$PATH" held
    echo "after $((SECONDS - t0))s"
    [ $((SECONDS - t0)) -le 6 ]
    [ -e "$hs/hung" ]
}

# the judgment copies these rules of the tool; if one changes, this is where it shows
@test "T-NQN-7: the rules are those of compact-wsl.ps1 and install.ps1" {
    local ps="$REPO/scripts/windows/compact-wsl.ps1" line
    for line in \
        '$growFirst = $wslIn -and (Test-GrowOnly)' \
        "if (-not \$Force -and -not \$growFirst -and (Get-AgeDays 'last-stop.txt') -lt \$StopEveryDays) { \$report += 'skip: stopped recently'; exit 0 }" \
        "if (\$days -lt 1) { return @{ Go = \$false; Why = 'cooldown'; Reason = 'cooldown' } }" \
        'if ((Get-GrowFails) -ge $GrowTries) {' \
        'if ($small -and $days -lt $SmallRetryDays) {' \
        'if ($t.LimitGB -gt 0 -and $size -le $t.LimitGB) {'; do
        grep -Fq -- "$line" "$ps" || { echo "gone: $line"; false; }
    done
    grep -Fq "New-ScheduledTaskTrigger -Daily -At '03:00'" "$REPO/scripts/windows/install.ps1"
}

# ── the edge: held lines when the judgment changes during the night ──

# watch <script> — the functions of the coordinator watcher, without its loop
watch() {
    cp "$REPO/scripts/inbox_watcher.sh" "$REPO/scripts/inbox_write.sh" "$R/scripts/"
    cp "$REPO"/lib/*.sh "$REPO"/lib/*.py "$R/lib/"
    [ -e "$R/.venv" ] || ln -s "$REPO/.venv" "$R/.venv"
    [ -e "$R/queue/inbox/karo.yaml" ] || printf 'messages: []\n' > "$R/queue/inbox/karo.yaml"
    run env R="$R" W="$W" D="$D" GB="$GB" bash -c '
        export __INBOX_WATCHER_TESTING__=1 AGENT_ID=karo PANE_TARGET=x:0.0 CLI_TYPE=claude SCRIPT_DIR="$R"
        export INBOX="$R/queue/inbox/karo.yaml" LOCKFILE="$R/queue/inbox/karo.yaml.lock" IDLE_FLAG_DIR="$R/flags"
        export METRICS_FILE="$R/queue/metrics.yaml" BUSYGUARD_STATE_DIR="$R/logs/watcher_busy"
        source "$R/scripts/inbox_watcher.sh"
        clock() { now=$(date -d "$D $1" +%s); touch -d "@$now" "$W/wsl-state.txt"; }
        hold() { clock "$1"; if _nq_active "$now"; then night_quiet_hold "$R" "$now" allidle "$2"; echo "$1 held"; else echo "$1 free"; fi; }
        flush() { clock "$1"; _nq_flush "$now"; echo "$1 summaries=$(grep -c "task_id: nightquiet" "$INBOX")"; }
        '"$1"
}
times_in_inbox() { grep -o -- "$1" "$R/queue/inbox/karo.yaml" | wc -l; }

@test "T-NQN-8: not needed, then needed — held from then on; a hold that ends gives each line out once" {
    flags on
    after_gb 125
    [ "$(verdict)" = "noneed below-line 6.0" ]
    watch '
        hold 02:10 EARLY
        printf "126004232192 0 1 74 %s\n" $((90 * GB)) > "$W/wsl-state.txt"
        hold 02:30 HELD-ONE
        flush 02:32'
    echo "$output"
    [[ "$output" == *"02:10 free"* && "$output" == *"02:30 held"* && "$output" == *"02:32 summaries=0"* ]]

    # the night stop is off: the tool has stopped and started WSL again; its records say nothing more stops
    flags off
    rm -rf "${R:?}/logs/night_stop"
    ago last-stop.txt -600
    watch '
        flush 03:40
        flush 03:42
        hold 03:44 NOT-KEPT
        rm -f "$W/tool/last-stop.txt"
        hold 04:00 HELD-TWO
        flush 04:02
        flush 06:00
        flush 06:02'
    echo "$output"
    [[ "$output" == *"03:40 summaries=1"* && "$output" == *"03:42 summaries=1"* ]]
    [[ "$output" == *"03:44 free"* && "$output" == *"04:00 held"* ]]
    [[ "$output" == *"04:02 summaries=1"* && "$output" == *"06:00 summaries=2"* && "$output" == *"06:02 summaries=2"* ]]
    [ "$(times_in_inbox HELD-ONE)" -eq 1 ]
    [ "$(times_in_inbox HELD-TWO)" -eq 1 ]
    [ "$(times_in_inbox NOT-KEPT)" -eq 0 ]
}
