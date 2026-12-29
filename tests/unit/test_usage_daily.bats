#!/usr/bin/env bats
# cmd_541: one usage record a day and a paper when the disk grew (scripts/usage_daily.py).
# Everything runs in a made-up disk under BATS_TEST_TMPDIR; df is given by USAGE_DAILY_DF_USED. Nothing here calls rm.

GB=1073741824

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOP="$BATS_TEST_TMPDIR/disk"
    HOMEDIR="$TOP/home/u"
    R="$HOMEDIR/projects/fleet"
    mkdir -p "$R/scripts" "$R/config" "$R/.work/cmd901_ashigaru1" "$R/.work/karo" "$HOMEDIR/.cache/go" "$HOMEDIR/.ssh" "$HOMEDIR/.config"
    cp "$REPO/scripts/usage_daily.py" "$REPO/scripts/notice_cap.py" "$R/scripts/"
    export NOTICE_CAP_SPARE="$BATS_TEST_TMPDIR/spare"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1|$2|$3|$4" >> "%s/inbox.log"\nexit $(cat "%s/inbox_rc" 2>/dev/null || echo 0)\n' "$R" "$R" >"$R/scripts/inbox_write.sh"
    printf 'features:\n  usage_daily: on\n' >"$R/config/settings.yaml"
    head -c 100000 /dev/zero >"$R/.work/cmd901_ashigaru1/a"
    export USAGE_DAILY_DF_USED=$((100 * GB))
    # 本物の docker と本物の Docker の仮想ディスクは読まない。既定の偽物は答えない (docker.rc が無い)
    D="$BATS_TEST_TMPDIR/docker"
    mkdir -p "$D/win/someone"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/called"\ncat "%s/out" 2>/dev/null\nexit $(cat "%s/rc" 2>/dev/null || echo 1)\n' "$D" "$D" "$D" >"$D/docker"
    chmod +x "$D/docker"
    export USAGE_DAILY_DOCKER="$D/docker" USAGE_DAILY_DOCKER_VHDX="$D/win/*/docker_data.vhdx"
}
docker_says() { printf '%b' "$1" >"$D/out"; echo "${2:-0}" >"$D/rc"; }
head_of() { sed -n "s/^# $2=//p" "$(tsv "$1")"; }

gc() { python3 -I "$R/scripts/usage_daily.py" --root "$R" --home "$HOMEDIR" --top "$TOP" --vhdx "$TOP/none.vhdx" "$@"; }
day() { # date used_bytes
    USAGE_DAILY_DF_USED="$2" gc --today "$1"
}
tsv() { echo "$R/logs/usage_daily/$1.tsv"; }
paper() { echo "$R/queue/reports/usage_growth_$1.md"; }
bytes() { awk -F'\t' -v p="$2" '$1 == p { print $2 }' "$(tsv "$1")"; }

@test "flag: off, missing or unknown measures nothing; --force measures" {
    for v in off observe ''; do
        printf 'features:\n  usage_daily: %s\n' "$v" >"$R/config/settings.yaml"
        run gc --today 2026-01-01
        [ "$status" -eq 0 ]
        [ ! -e "$R/logs" ]
    done
    printf 'other:\n  usage_daily: on\n' >"$R/config/settings.yaml"
    gc --today 2026-01-01
    [ ! -e "$R/logs" ]
    gc --today 2026-01-01 --force
    [ -f "$(tsv 2026-01-01)" ]
}

@test "record: places carry cmd and seat, the end mark is there, a second run keeps the first" {
    day 2026-01-01 $((100 * GB))
    grep -qx '# complete=yes' "$(tsv 2026-01-01)"
    grep -qx "# used_bytes=$((100 * GB))" "$(tsv 2026-01-01)"
    awk -F'\t' '$1 == ".work/cmd901_ashigaru1" && $3 == "cmd_901" && $4 == "ashigaru1" { f = 1 } END { exit !f }' "$(tsv 2026-01-01)"
    day 2026-01-01 $((200 * GB))
    grep -qx "# used_bytes=$((100 * GB))" "$(tsv 2026-01-01)"
}

@test "secret places and credential-like files are not counted" {
    head -c 200000 /dev/zero >"$HOMEDIR/.ssh/blob"
    head -c 200000 /dev/zero >"$HOMEDIR/.config/blob"
    head -c 200000 /dev/zero >"$R/.work/karo/secrets.env"
    day 2026-01-01 $((100 * GB))
    ! grep -qE '\.ssh|\.config' "$(tsv 2026-01-01)" || false
    [ "$(bytes 2026-01-01 .work/karo)" -lt 100000 ]
}

@test "hardlink: one inode is counted once, for the place walked first" {
    mkdir -p "$R/.git" "$R/.work/cmd902_gunshi"
    head -c 1000000 /dev/zero >"$R/.git/pack"
    ln "$R/.git/pack" "$R/.work/cmd902_gunshi/pack"
    day 2026-01-01 $((100 * GB))
    [ "$(bytes 2026-01-01 '本陣(.work の外)')" -ge 1000000 ]
    [ "$(bytes 2026-01-01 .work/cmd902_gunshi)" -lt 100000 ]
}

@test "first record: no paper and no inbox" {
    day 2026-01-01 $((500 * GB))
    [ ! -e "$R/queue/reports" ]
    [ ! -e "$R/inbox.log" ]
}

@test "growth 9.9GB: record only" {
    day 2026-01-01 $((100 * GB))
    day 2026-01-02 $((100 * GB + GB * 99 / 10))
    [ -f "$(tsv 2026-01-02)" ]
    [ ! -e "$(paper 2026-01-02)" ]
    [ ! -e "$R/inbox.log" ]
}

@test "growth 10.0GB: paper and one message to the coordinator, the grown place first" {
    day 2026-01-01 $((100 * GB))
    mkdir -p "$R/.work/cmd902_ashigaru2"
    head -c 20000000 /dev/zero >"$R/.work/cmd902_ashigaru2/big"
    head -c 500000 /dev/zero >"$HOMEDIR/.cache/go/x"
    day 2026-01-02 $((110 * GB))
    grep -q '間の合計 \*\*+10.00 GB\*\*・1 日あたり +10.00 GB' "$(paper 2026-01-02)"
    grep -q '^| 1 | `.work/cmd902_ashigaru2` | cmd_902 | ashigaru2 |' "$(paper 2026-01-02)"
    grep -q '^| 2 | `~/.cache/go` | - | - |' "$(paper 2026-01-02)"
    grep -q '^| cmd_902 | +0.02 |' "$(paper 2026-01-02)"
    [ "$(wc -l <"$R/inbox.log")" -eq 1 ]
    grep -q '^karo|.*usage_growth_2026-01-02.md|info|usage_daily$' "$R/inbox.log"
    day 2026-01-02 $((150 * GB))
    [ "$(wc -l <"$R/inbox.log")" -eq 1 ]
}

@test "only the top 10 places are listed" {
    day 2026-01-01 $((100 * GB))
    for i in 01 02 03 04 05 06 07 08 09 10 11 12; do
        mkdir -p "$R/.work/cmd9${i}_ashigaru1_x"
        head -c 50000 /dev/zero >"$R/.work/cmd9${i}_ashigaru1_x/f"
    done
    day 2026-01-02 $((120 * GB))
    [ "$(grep -cE '^\| [0-9]+ \| `' "$(paper 2026-01-02)")" -eq 10 ]
}

@test "days missing: compared with the nearest earlier record, days, total and per day are written" {
    day 2026-01-01 $((10 * GB))
    day 2026-01-03 $((100 * GB))
    day 2026-01-07 $((112 * GB))
    grep -q '2026-01-03.*2026-01-07.*\*\*4 日分\*\*' "$(paper 2026-01-07)"
    grep -q '間の合計 \*\*+12.00 GB\*\*・1 日あたり +3.00 GB' "$(paper 2026-01-07)"
    grep -q '間の 3 日は記録がありません' "$(paper 2026-01-07)"
}

@test "a place that is gone and a renamed place" {
    mkdir -p "$R/.work/cmd903_gunshi"
    head -c 300000 /dev/zero >"$R/.work/cmd903_gunshi/f"
    day 2026-01-01 $((100 * GB))
    mv "$R/.work/cmd903_gunshi" "$R/.work/cmd904_gunshi"
    day 2026-01-02 $((110 * GB))
    grep -q '^| `.work/cmd903_gunshi` |' "$(paper 2026-01-02)"
    grep -q '`.work/cmd904_gunshi` .*無し(新しい名)' "$(paper 2026-01-02)"
}

@test "a half-written record is not used" {
    day 2026-01-01 $((100 * GB))
    printf '# date=2026-01-02\n# used_bytes=1\n# vhdx_bytes=-\nplace\tbytes\tcmd\tseat\n' >"$(tsv 2026-01-02)"
    day 2026-01-03 $((105 * GB))
    [ ! -e "$(paper 2026-01-03)" ]
    day 2026-01-02 $((101 * GB))
    grep -qx '# complete=yes' "$(tsv 2026-01-02)"
}

@test "lock held: exit 3, nothing written; the next run measures" {
    mkdir -p "$R/.work"
    ( exec 7>>"$R/.work/cmd540_walk.lock"; flock 7; : >"$R/locked"; exec sleep 3 ) >/dev/null 2>&1 3>&- &
    for _ in $(seq 1 60); do [ -e "$R/locked" ] && break; sleep 0.05; done
    run gc --today 2026-01-01
    [ "$status" -eq 3 ]
    [ ! -e "$(tsv 2026-01-01)" ]
    wait
    gc --today 2026-01-01
    [ -f "$(tsv 2026-01-01)" ]
}

@test "the message cannot be sent: exit 1, paper and record stay" {
    day 2026-01-01 $((100 * GB))
    echo 1 >"$R/inbox_rc"
    run day 2026-01-02 $((111 * GB))
    [ "$status" -eq 1 ]
    [ -f "$(paper 2026-01-02)" ]
    [ -f "$(tsv 2026-01-02)" ]
}

calls() { wc -l <"$R/inbox.log" | tr -d ' '; }
mark() { echo "$R/logs/usage_daily/$1"; }

@test "the message cannot be sent: the next run of the same day sends it, once" {
    day 2026-01-01 $((100 * GB))
    echo 1 >"$R/inbox_rc"
    run day 2026-01-02 $((111 * GB))
    [ -f "$(mark 2026-01-02.unsent)" ]
    run day 2026-01-02 $((111 * GB))
    [ "$status" -eq 1 ]
    [ "$(calls)" = "2" ]
    echo 0 >"$R/inbox_rc"
    day 2026-01-02 $((111 * GB))
    [ "$(calls)" = "3" ]
    [ -f "$(mark 2026-01-02.sent)" ]
    [ ! -e "$(mark 2026-01-02.unsent)" ]
    day 2026-01-02 $((111 * GB))
    day 2026-01-03 $((111 * GB))
    [ "$(calls)" = "3" ]
    [ "$(sed -n 1p "$R/inbox.log")" = "$(sed -n 3p "$R/inbox.log")" ]
}

@test "the message cannot be sent: a run on a later day sends it" {
    day 2026-01-01 $((100 * GB))
    echo 1 >"$R/inbox_rc"
    run day 2026-01-02 $((111 * GB))
    echo 0 >"$R/inbox_rc"
    day 2026-01-03 $((111 * GB))
    [ "$(calls)" = "2" ]
    grep -q 'usage_growth_2026-01-02.md' <(sed -n 2p "$R/inbox.log")
    [ -f "$(mark 2026-01-02.sent)" ]
}

@test "a sent paper is not sent again when its day is measured again" {
    day 2026-01-01 $((100 * GB))
    day 2026-01-02 $((111 * GB))
    [ "$(calls)" = "1" ]
    mv "$(tsv 2026-01-02)" "$R/moved.tsv"
    day 2026-01-02 $((112 * GB))
    [ -f "$(tsv 2026-01-02)" ]
    [ "$(calls)" = "1" ]
}

@test "table: at most 14 days with the difference and the days between" {
    for d in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 17; do
        day "2026-01-$d" $(( (100 + 10#$d) * GB ))
    done
    run gc --table
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | wc -l)" -eq 15 ]
    printf '%s\n' "$output" | grep -qP '^2026-01-17\t117.00\t-\t\+2.00\t2\t\+1.00\t読めない\t読めない\t0.00$'
    ! printf '%s\n' "$output" | grep -q '^2026-01-02' || false
}

# schedule-daily calls it once a day, behind the loop
sd() {
    local st="$BATS_TEST_TMPDIR/state"
    mkdir -p "$BATS_TEST_TMPDIR/s"
    printf "${SD_SETTINGS:-features:\n}" >"$BATS_TEST_TMPDIR/s/settings.yaml"
    printf 'repos: []\n' >"$BATS_TEST_TMPDIR/s/public.yaml"
    env SCHEDULE_DAILY_STATE="$st" SCHEDULE_DAILY_SETTINGS="$BATS_TEST_TMPDIR/s/settings.yaml" \
        SCHEDULE_DAILY_READER=/bin/true SCHEDULE_DAILY_NTFY=/bin/true SCHEDULE_DAILY_WORKTREE_GC=/bin/true \
        SCHEDULE_DAILY_VOLUME_ALERT=/bin/true SCHEDULE_DAILY_IMAGE_WATCH=/bin/true SCHEDULE_DAILY_TEST_DUTY=/bin/true \
        SCHEDULE_DAILY_DARK_WATCH=/bin/true SCHEDULE_DAILY_ADVISORY_WATCH=/bin/true \
        SHOGUN_FACTORY_REGISTRY="$BATS_TEST_TMPDIR/s/projects.yaml" SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST="$BATS_TEST_TMPDIR/s/public.yaml" \
        SCHEDULE_DAILY_USAGE="$BATS_TEST_TMPDIR/s/tool.py" SCHEDULE_DAILY_NOW="$1" \
        SCHEDULE_DAILY_TOTAL_CAP="$BATS_TEST_TMPDIR/s/none" SCHEDULE_DAILY_TASK_GC="$BATS_TEST_TMPDIR/s/none" \
        SCHEDULE_DAILY_STORAGE_NOTICE="$BATS_TEST_TMPDIR/s/none" \
        SCHEDULE_DAILY_TMP_CLEAN="$BATS_TEST_TMPDIR/s/none" SCHEDULE_DAILY_DOCKER_GC="$BATS_TEST_TMPDIR/s/none" \
        SCHEDULE_DAILY_SESSION_ARCHIVE="$BATS_TEST_TMPDIR/s/none" \
        SCHEDULE_DAILY_WORK_GC="${SD_WORK_GC:-$BATS_TEST_TMPDIR/s/none}" WORK_GC_ROOT="$BATS_TEST_TMPDIR/s" \
        WORK_GC_SCRIPT="$BATS_TEST_TMPDIR/s/gc.sh" \
        bash "$REPO/scripts/factory/schedule-daily" --tick
}
fake_tool() { # exit code
    mkdir -p "$BATS_TEST_TMPDIR/s"
    printf 'import sys\nopen("%s", "a").write(" ".join(sys.argv[1:]) + "\\n")\nsys.exit(%d)\n' "$BATS_TEST_TMPDIR/s/runs" "$1" >"$BATS_TEST_TMPDIR/s/tool.py"
}
settle() { for _ in $(seq 1 100); do grep -q 'usage-daily finished' "$BATS_TEST_TMPDIR/state/schedule_daily.log" 2>/dev/null && [ "$(grep -c 'usage-daily finished' "$BATS_TEST_TMPDIR/state/schedule_daily.log")" -ge "$1" ] && return 0; sleep 0.05; done; return 1; }
runs() { wc -l <"$BATS_TEST_TMPDIR/s/runs" | tr -d ' '; }

@test "schedule-daily: not before the time, once a day, with the settings file" {
    fake_tool 0
    sd "2026-01-01 07:00"
    [ ! -e "$BATS_TEST_TMPDIR/s/runs" ]
    sd "2026-01-01 07:30"
    settle 1
    sd "2026-01-01 07:31"
    sleep 0.3
    [ "$(runs)" = "1" ]
    grep -qx -- "--settings $BATS_TEST_TMPDIR/s/settings.yaml" "$BATS_TEST_TMPDIR/s/runs"
}

@test "schedule-daily: a failed run is tried again 60 minutes later, at most 3 times a day" {
    fake_tool 1
    sd "2026-01-01 07:30"
    settle 1
    sd "2026-01-01 08:29"
    sleep 0.3
    [ "$(runs)" = "1" ]
    sd "2026-01-01 08:30"
    settle 2
    sd "2026-01-01 09:30"
    settle 3
    sd "2026-01-01 23:00"
    sleep 0.3
    [ "$(runs)" = "3" ]
    sd "2026-01-02 07:30"
    settle 4
    [ "$(runs)" = "4" ]
}

@test "schedule-daily: a run that never ended (WSL went down) is tried again the same day" {
    fake_tool 0
    mkdir -p "$BATS_TEST_TMPDIR/state"
    printf '2026-01-01 1 450\n' >"$BATS_TEST_TMPDIR/state/usage_daily_try"
    sd "2026-01-01 08:29"
    sleep 0.3
    [ ! -e "$BATS_TEST_TMPDIR/s/runs" ]
    sd "2026-01-01 08:30"
    settle 1
    sd "2026-01-01 10:00"
    sleep 0.3
    [ "$(runs)" = "1" ]
}

@test "schedule-daily: a busy lock does not use up a try" {
    mkdir -p "$BATS_TEST_TMPDIR/state"
    printf '2026-01-01 2 450\n' >"$BATS_TEST_TMPDIR/state/usage_daily_try"
    fake_tool 3
    sd "2026-01-01 09:00"
    settle 1
    [ "$(cat "$BATS_TEST_TMPDIR/state/usage_daily_try")" = "2026-01-01 2 450" ]
}

@test "schedule-daily: a busy lock (exit 3) is tried again on a later tick" {
    fake_tool 3
    sd "2026-01-01 07:30"
    settle 1
    sd "2026-01-01 07:31"
    settle 2
    [ "$(runs)" = "2" ]
}

# cmd_541: the record waits for today's daily look through .work, but never for long
no_run_yet() { sleep 0.3; [ ! -e "$BATS_TEST_TMPDIR/s/runs" ]; [ ! -e "$BATS_TEST_TMPDIR/state/usage_daily_try" ]; }
silent_look() { # a daily look that never writes its stamp
    mkdir -p "$BATS_TEST_TMPDIR/s"; printf 'exit 0\n' >"$BATS_TEST_TMPDIR/s/look.sh"; export SD_WORK_GC="$BATS_TEST_TMPDIR/s/look.sh"
}
stamped() { for _ in $(seq 1 100); do [ "$(cat "$BATS_TEST_TMPDIR/state/work_gc_daily_date" 2>/dev/null)" = "$1" ] && return 0; sleep 0.05; done; return 1; }

@test "schedule-daily: the record is not taken while today's daily look has no stamp, and starts once it has" {
    fake_tool 0
    silent_look
    sd "2026-01-01 07:30"
    sd "2026-01-01 07:45"
    no_run_yet
    printf '2026-01-01\n' >"$BATS_TEST_TMPDIR/state/work_gc_daily_date"
    sd "2026-01-01 07:46"
    settle 1
    [ "$(runs)" = "1" ]
}

@test "schedule-daily: without a stamp the record is taken 40 minutes after the first tick that waited" {
    fake_tool 0
    silent_look
    sd "2026-01-01 07:30"
    sd "2026-01-01 08:09"
    no_run_yet
    sd "2026-01-01 08:10"
    settle 1
    [ "$(runs)" = "1" ]
    grep -q 'no stamp after 40 min' "$BATS_TEST_TMPDIR/state/schedule_daily.log"
}

@test "schedule-daily: yesterday's stamp and yesterday's wait do not count" {
    fake_tool 0
    silent_look
    mkdir -p "$BATS_TEST_TMPDIR/state"
    printf '2025-12-31\n' >"$BATS_TEST_TMPDIR/state/work_gc_daily_date"
    printf '2025-12-31 100\n' >"$BATS_TEST_TMPDIR/state/usage_daily_wait"
    sd "2026-01-01 07:30"
    no_run_yet
    [ "$(cat "$BATS_TEST_TMPDIR/state/usage_daily_wait")" = "2026-01-01 450" ]
}

# the real wrapper of the daily look, on a root under the test dir
@test "schedule-daily: with the daily look switched off the record is taken on the next tick" {
    fake_tool 0
    export SD_WORK_GC="$REPO/scripts/work_gc_boot.sh"
    sd "2026-01-01 07:30"
    stamped 2026-01-01
    sd "2026-01-01 07:31"
    settle 1
    [ "$(runs)" = "1" ]
}

@test "schedule-daily: a daily look that fails does not hold the record back, and the record comes after it" {
    fake_tool 0
    export SD_WORK_GC="$REPO/scripts/work_gc_boot.sh"
    mkdir -p "$BATS_TEST_TMPDIR/s/config"
    printf 'features:\n  work_gc: on\n  work_gc_daily: on\n' >"$BATS_TEST_TMPDIR/s/config/settings.yaml"
    printf 'sleep 2\necho end >>"%s"\nexit 1\n' "$BATS_TEST_TMPDIR/s/look.log" >"$BATS_TEST_TMPDIR/s/gc.sh"
    sd "2026-01-01 07:30"
    sd "2026-01-01 07:31"
    no_run_yet
    [ ! -e "$BATS_TEST_TMPDIR/s/look.log" ]
    stamped 2026-01-01
    [ -e "$BATS_TEST_TMPDIR/s/look.log" ]
    sd "2026-01-01 07:32"
    settle 1
    [ "$(runs)" = "1" ]
}

@test "docker: the four figures of system df (decimal units), the virtual disk and both Go places" {
    docker_says 'Images\t7.559GB\nContainers\t180.6MB\nLocal Volumes\t1.311kB\nBuild Cache\t0B\n'
    truncate -s $((21 * GB)) "$D/win/someone/docker_data.vhdx"
    mkdir -p "$HOMEDIR/go-workspace/pkg/mod/a" "$HOMEDIR/go/pkg/mod"
    head -c 3000000 /dev/zero >"$HOMEDIR/go-workspace/pkg/mod/a/f"
    head -c 1000000 /dev/zero >"$HOMEDIR/go/pkg/mod/f"
    head -c 9000000 /dev/zero >"$HOMEDIR/go/other"
    day 2026-01-01 $((100 * GB))
    [ "$(head_of 2026-01-01 docker_images_bytes)" = 7559000000 ]
    [ "$(head_of 2026-01-01 docker_containers_bytes)" = 180600000 ]
    [ "$(head_of 2026-01-01 docker_volumes_bytes)" = 1311 ]
    [ "$(head_of 2026-01-01 docker_build_cache_bytes)" = 0 ]
    [ "$(head_of 2026-01-01 docker_vhdx_bytes)" = $((21 * GB)) ]
    w="$(head_of 2026-01-01 go_workspace_mod_bytes)"
    h="$(head_of 2026-01-01 go_home_mod_bytes)"
    [ "$w" -ge 3000000 ] && [ "$w" -lt 3100000 ]
    [ "$h" -ge 1000000 ] && [ "$h" -lt 1100000 ]
    grep -qx 'system df --format {{.Type}}\\t{{.Size}}' "$D/called" || grep -q '^system df --format ' "$D/called"
    [ "$(wc -l <"$D/called")" -eq 1 ]
    run gc --table
    printf '%s\n' "$output" | grep -qP '\t21.00\t7.21\t0.00$'
}

@test "docker does not answer or there is no disk: 読めない, never 0" {
    day 2026-01-01 $((100 * GB))
    for k in images containers volumes build_cache; do
        [ "$(head_of 2026-01-01 docker_${k}_bytes)" = "読めない" ]
    done
    [ "$(head_of 2026-01-01 docker_vhdx_bytes)" = "読めない" ]
    docker_says 'Images\t7GB\n' 1
    day 2026-01-02 $((100 * GB))
    [ "$(head_of 2026-01-02 docker_images_bytes)" = "読めない" ]
    USAGE_DAILY_DOCKER="$D/none" day 2026-01-03 $((100 * GB))
    [ "$(head_of 2026-01-03 docker_images_bytes)" = "読めない" ]
    grep -qx '# complete=yes' "$(tsv 2026-01-03)"
    run gc --table
    printf '%s\n' "$output" | grep -qP '^2026-01-03\t.*\t読めない\t読めない\t0.00$'
}

@test "docker: a figure in an odd form is 読めない and so is the total" {
    docker_says 'Images\t7GB\nContainers\tmany\nLocal Volumes\t1GB\n'
    day 2026-01-01 $((100 * GB))
    [ "$(head_of 2026-01-01 docker_images_bytes)" = 7000000000 ]
    [ "$(head_of 2026-01-01 docker_containers_bytes)" = "読めない" ]
    [ "$(head_of 2026-01-01 docker_build_cache_bytes)" = "読めない" ]
    run gc --table
    printf '%s\n' "$output" | grep -qP '\t読めない\t読めない\t0.00$'
}

@test "Go parts: no directory is 0, a directory that cannot be read inside is 読めない" {
    mkdir -p "$HOMEDIR/go/pkg/mod/locked"
    chmod 000 "$HOMEDIR/go/pkg/mod/locked"
    day 2026-01-01 $((100 * GB))
    chmod 755 "$HOMEDIR/go/pkg/mod/locked"
    [ "$(head_of 2026-01-01 go_workspace_mod_bytes)" = 0 ]
    [ "$(head_of 2026-01-01 go_home_mod_bytes)" = "読めない" ]
    run gc --table
    printf '%s\n' "$output" | grep -qP '\t読めない$'
}

@test "table: a record from before these figures shows -" {
    day 2026-01-01 $((100 * GB))
    grep -vE '^# (docker|go)_' "$(tsv 2026-01-01)" >"$R/old" && cp "$R/old" "$(tsv 2026-01-01)"
    run gc --table
    printf '%s\n' "$output" | grep -qP '^2026-01-01\t.*\t-\t-\t-$'
}

# ── features.growth_notice: the averaged growth (cmd_541, factory297) ──
# The records here are written by hand so that the times, and with them the days between, are exact.
notice_on() {
    printf 'features:\n  usage_daily: on\n  growth_notice: on\n' >"$R/config/settings.yaml"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s/ntfy.log"\nexit $(cat "%s/ntfy_rc" 2>/dev/null || echo 0)\n' "$R" "$R" >"$R/scripts/ntfy.sh"
}
lord() { grep -c '^済んだこと' "$R/ntfy.log" 2>/dev/null || true; }
karo() { grep -c '^karo|' "$R/inbox.log" 2>/dev/null || true; }
since() { mkdir -p "$R/logs/usage_daily"; echo "$1" >"$R/logs/usage_daily/growth_since"; echo "$1" >"$R/logs/usage_growth_since"; }
rec() { # date used_bytes [time] [place bytes]...
    local d="$1" used="$2" at="${3:-07:30:00}"
    shift 2; [ $# -eq 0 ] || shift
    mkdir -p "$R/logs/usage_daily"
    {
        printf '# date=%s\n# time=%s\n# used_bytes=%s\n# vhdx_bytes=-\nplace\tbytes\tcmd\tseat\n' "$d" "$at" "$used"
        while [ $# -ge 2 ]; do printf '%s\t%s\t-\t-\n' "$1" "$2"; shift 2; done
        printf '# complete=yes\n'
    } >"$(tsv "$d")"
}
look() { gc --today "$1"; } # the record of that day is there: only the judging runs
M=$((1024 * 1024))

@test "growth notice: off, missing or unknown sends nothing and writes nothing of its own" {
    notice_on
    for v in off observe ''; do
        printf 'features:\n  usage_daily: on\n  growth_notice: %s\n' "$v" >"$R/config/settings.yaml"
        rec 2026-01-01 $((100 * GB))
        rec 2026-01-04 $((200 * GB))
        run look 2026-01-04
        [ "$status" -eq 0 ]
        [ ! -e "$R/ntfy.log" ]
        [ ! -e "$R/inbox.log" ]
        [ ! -e "$R/logs/usage_growth_since" ]
    done
}

@test "growth notice: over the line, one short message to the owner and one to the coordinator with the breakdown" {
    notice_on
    since 2026-01-01
    rec 2026-01-01 $((100 * GB)) 07:30:00 .work/a $((1 * GB)) .work/b $((1 * GB))
    rec 2026-01-04 $((100 * GB + 900 * M)) 07:30:00 .work/a $((1 * GB + 100 * M)) .work/b $((1 * GB + 700 * M))
    look 2026-01-04
    [ "$(lord)" = 1 ]
    [ "$(wc -l <"$R/ntfy.log")" -eq 3 ]
    grep -q '^済んだこと: 容量が直近 3.0 日の平均で 1 日 0.29GB 増えているのを見つけました.*いちばん増えた置き場: .work/b で +0.68GB' "$R/ntfy.log"
    grep -q '^頼むこと: いまはありません' "$R/ntfy.log"
    grep -q '^急ぎ: ' "$R/ntfy.log"
    [ "$(karo)" = 1 ]
    grep -q '^karo|使用が 3.0 日の平均で 1 日 +0.29 GB 増えた.*queue/reports/usage_growth_avg_2026-01-04.md|info|usage_daily$' "$R/inbox.log"
    grep -q '^| 1 | `.work/b` |' "$R/queue/reports/usage_growth_avg_2026-01-04.md"
}

@test "growth notice: under the line and shrinking say nothing" {
    notice_on
    since 2026-01-01
    rec 2026-01-01 $((100 * GB))
    rec 2026-01-04 $((100 * GB + 500 * M))
    look 2026-01-04
    rec 2026-01-05 $((50 * GB))
    look 2026-01-05
    [ ! -e "$R/ntfy.log" ]
    [ ! -e "$R/inbox.log" ]
}

@test "growth notice: exactly 0.2GB a day is not over, one byte more is" {
    notice_on
    since 2026-01-01
    rec 2026-01-01 $((100 * GB))
    rec 2026-01-06 $((101 * GB))
    look 2026-01-06
    [ ! -e "$R/ntfy.log" ]
    [ ! -e "$R/inbox.log" ]
    rec 2026-01-06 $((101 * GB + 1))
    look 2026-01-06
    [ "$(lord)" = 1 ]
    [ "$(karo)" = 1 ]
}

@test "growth notice: missing days are divided by the real days, and by the times of the records" {
    notice_on
    since 2026-01-01
    rec 2026-01-01 $((100 * GB))
    rec 2026-01-06 $((100 * GB + 900 * M))   # 0.18GB a day over 5 days (0.29 if 3)
    look 2026-01-06
    [ ! -e "$R/ntfy.log" ]
    rec 2026-02-01 $((100 * GB)) 00:00:00
    rec 2026-02-04 $((100 * GB + 700 * M)) 23:00:00   # 3.96 days: 0.17 (0.23 if 3)
    since 2026-02-01
    look 2026-02-04
    [ ! -e "$R/ntfy.log" ]
    rec 2026-02-04 $((100 * GB + 900 * M)) 23:00:00
    look 2026-02-04
    grep -q '直近 4.0 日の平均で 1 日 0.22GB' "$R/ntfy.log"
}

@test "growth notice: silent until three days of records, and records before the start day are left out" {
    notice_on
    since 2026-01-03
    rec 2026-01-01 $((10 * GB))     # before the start: a big cleanup or growth must not count
    rec 2026-01-03 $((100 * GB))
    rec 2026-01-05 $((110 * GB))
    look 2026-01-05
    [ ! -e "$R/ntfy.log" ]
    rec 2026-01-06 $((100 * GB + 300 * M))
    look 2026-01-06
    [ ! -e "$R/ntfy.log" ]
    rec 2026-01-06 $((100 * GB + 700 * M))
    look 2026-01-06
    [ "$(lord)" = 1 ]
}

@test "growth notice: the start day is the first run with the flag on, and off then on counts again" {
    notice_on
    rec 2026-01-01 $((100 * GB))
    look 2026-01-01
    [ "$(cat "$R/logs/usage_daily/growth_since")" = 2026-01-01 ]
    [ "$(cat "$R/logs/usage_growth_since")" = 2026-01-01 ]
    printf 'features:\n  usage_daily: on\n  growth_notice: off\n' >"$R/config/settings.yaml"
    look 2026-01-02
    notice_on
    rec 2026-01-10 $((200 * GB))
    look 2026-01-10
    [ "$(cat "$R/logs/usage_daily/growth_since")" = 2026-01-10 ]
    [ ! -e "$R/ntfy.log" ]
    [ ! -e "$R/inbox.log" ]
}

@test "growth notice: a lost or broken start-day note is put back and the coordinator is told" {
    notice_on
    since 2026-01-01
    rec 2026-01-04 $((100 * GB))
    mv "$R/logs/usage_daily/growth_since" "$R/gone"
    look 2026-01-04
    [ "$(cat "$R/logs/usage_daily/growth_since")" = 2026-01-01 ]
    [ "$(karo)" = 1 ]
    grep -q '数え始めの日の控えが消えた' "$R/inbox.log"
    look 2026-01-04
    [ "$(karo)" = 1 ]
    echo broken >"$R/logs/usage_daily/growth_since"
    echo broken >"$R/logs/usage_growth_since"
    rec 2026-01-05 $((100 * GB))
    echo 1 >"$R/inbox_rc"
    run look 2026-01-05
    [ "$status" -eq 1 ]
    echo 0 >"$R/inbox_rc"
    look 2026-01-05
    [ "$(cat "$R/logs/usage_daily/growth_since")" = 2026-01-05 ]
    [ "$(karo)" = 3 ]
    look 2026-01-05
    [ "$(karo)" = 3 ]
}

@test "growth notice: while it goes on, once in 3 days" {
    notice_on
    since 2026-01-01
    for i in 1 2 3 4 5 6 7 8 9 10; do
        d="$(printf '2026-01-%02d' "$i")"
        rec "$d" $(( (100 + i) * GB ))
        look "$d"
        case "$i" in
            1|2|3) [ ! -e "$R/ntfy.log" ] ;;
            4|5|6) [ "$(lord)" = 1 ] && [ "$(karo)" = 1 ] ;;
            7|8|9) [ "$(lord)" = 2 ] && [ "$(karo)" = 2 ] ;;
            10) [ "$(lord)" = 3 ] && [ "$(karo)" = 3 ] ;;
        esac
    done
}

@test "growth notice: a message that cannot be sent is sent by the next run, the other one is not repeated" {
    notice_on
    since 2026-01-01
    rec 2026-01-01 $((100 * GB))
    rec 2026-01-04 $((101 * GB))
    echo 1 >"$R/ntfy_rc"
    run look 2026-01-04
    [ "$status" -eq 1 ]
    [ ! -e "$R/logs/usage_daily/growth_sent_lord" ]
    [ "$(karo)" = 1 ]
    echo 0 >"$R/ntfy_rc"
    look 2026-01-04
    [ "$(lord)" = 2 ]   # the failed try and the delivered one
    look 2026-01-04
    [ "$(lord)" = 2 ]
    [ "$(karo)" = 1 ]
    rec 2026-01-07 $((103 * GB))
    echo 1 >"$R/inbox_rc"
    run look 2026-01-07
    [ "$status" -eq 1 ]
    [ "$(lord)" = 3 ]
    echo 0 >"$R/inbox_rc"
    look 2026-01-07
    [ "$(lord)" = 3 ]
    [ "$(karo)" = 3 ]
    look 2026-01-07
    [ "$(karo)" = 3 ]
}

@test "growth notice: marks that cannot be written do not make it repeat on every run" {
    notice_on
    since 2026-01-01
    rec 2026-01-01 $((100 * GB))
    rec 2026-01-04 $((101 * GB))
    mkdir -p "$R/queue/reports" "$R/.work"
    chmod 555 "$R/logs/usage_daily"
    run look 2026-01-04
    run look 2026-01-04
    run look 2026-01-04
    chmod 755 "$R/logs/usage_daily"
    [ "$(lord)" = 1 ]
    [ "$(karo)" = 1 ]
}

@test "growth notice: no record today is told to the coordinator each day and to the owner on the second day, once" {
    notice_on
    printf 'features:\n  usage_daily: off\n  growth_notice: on\n' >"$R/config/settings.yaml"
    look 2026-01-01
    [ "$(karo)" = 1 ]
    [ ! -e "$R/ntfy.log" ]
    look 2026-01-01
    [ "$(karo)" = 1 ]
    [ ! -e "$R/ntfy.log" ]   # two runs of one day are one day
    look 2026-01-02
    [ "$(karo)" = 2 ]
    [ "$(lord)" = 1 ]
    grep -q '^済んだこと: 容量の記録が 2 日続けて取れていない' "$R/ntfy.log"
    [ "$(wc -l <"$R/ntfy.log")" -eq 3 ]
    look 2026-01-03
    [ "$(karo)" = 3 ]
    [ "$(lord)" = 1 ]
    rec 2026-01-04 $((100 * GB))
    look 2026-01-04
    [ "$(karo)" = 3 ]
    look 2026-01-05
    [ "$(lord)" = 1 ]
    look 2026-01-06
    [ "$(lord)" = 2 ]
}

@test "growth notice: the owner message of the missing record is tried again when it cannot be sent" {
    notice_on
    printf 'features:\n  growth_notice: on\n' >"$R/config/settings.yaml"
    look 2026-01-01
    echo 1 >"$R/ntfy_rc"
    run look 2026-01-02
    [ "$status" -eq 1 ]
    echo 0 >"$R/ntfy_rc"
    look 2026-01-02
    look 2026-01-02
    [ "$(lord)" = 2 ]
    [ "$(karo)" = 2 ]
}

@test "growth notice: a measuring that fails, and a record that cannot be read, are not silent" {
    notice_on
    run day 2026-01-01 not-a-number
    [ "$status" -eq 1 ]
    [ "$(karo)" = 1 ]
    grep -q '今日(2026-01-01)は取れないか読めない' "$R/inbox.log"
    printf 'features:\n  growth_notice: on\n' >"$R/config/settings.yaml"
    rec 2026-01-02 $((100 * GB))
    sed -i '/^# complete=yes$/d' "$(tsv 2026-01-02)"
    look 2026-01-02
    [ "$(karo)" = 2 ]
    [ "$(lord)" = 1 ]
    rec 2026-01-03 $((100 * GB)) 'no-time'
    look 2026-01-03
    [ "$(karo)" = 3 ]
}

@test "growth notice: the whole daily run with a made-up clock delivers exactly one message to the owner" {
    notice_on
    printf 'import os, runpy, sys\nsys.argv += ["--root", "%s", "--home", "%s", "--top", "%s", "--vhdx", "%s/none", "--today", os.environ["SCHEDULE_DAILY_NOW"].split()[0]]\nrunpy.run_path("%s/scripts/usage_daily.py", run_name="__main__")\n' \
        "$R" "$HOMEDIR" "$TOP" "$TOP" "$R" >"$R/daily_tool.py"
    mkdir -p "$BATS_TEST_TMPDIR/s"
    cp "$R/daily_tool.py" "$BATS_TEST_TMPDIR/s/tool.py"
    export SD_SETTINGS='features:\n  usage_daily: on\n  growth_notice: on\n'
    for i in 1 2 3 4 5; do
        USAGE_DAILY_DF_USED=$(( (100 + i) * GB )) sd "2026-01-0$i 07:30"
        settle "$i"
    done
    [ "$(grep -c 'usage-daily finished rc=0' "$BATS_TEST_TMPDIR/state/schedule_daily.log")" = 5 ]
    [ "$(lord)" = 1 ]
    [ "$(karo)" = 1 ]
    grep -q '平均で 1 日 1.00GB' "$R/ntfy.log"
}

@test "the watcher of the cleanup jobs already reports a usage_daily that stopped running (not built twice)" {
    W="$BATS_TEST_TMPDIR/jw"
    mkdir -p "$W/logs/schedule_daily" "$W/config"
    printf 'features:\n  usage_daily: on\n' >"$W/config/settings.yaml"
    printf '2026-01-01T07:31:00+0900 [schedule-daily] usage-daily finished rc=0\n' >"$W/logs/schedule_daily/schedule_daily.log"
    run env JOB_WATCH_ROOT="$W" JOB_WATCH_CATALOG="$REPO/config/cleanup_jobs.yaml" JOB_WATCH_SETTINGS="$W/config/settings.yaml" \
        JOB_WATCH_NOW="$(date -d '2026-01-03 09:00' +%s)" python3 "$REPO/scripts/job_watch.py" --report
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" | grep -qP '^b\tusage_daily\t.*予定どおりに走っていません'
}
