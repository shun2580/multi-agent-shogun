#!/usr/bin/env bats
# test_storage_notice.bats — scripts/storage_notice.sh
#
# 全て一時の root と、作り物の Windows の側($W)で動かす。本物の config・dashboard.md・queue・.work・
# /mnt/c・ntfy は読まず触れない。docker と curl は、呼ばれたら記録して落ちる偽物にする。
# 仮想ディスクは中身の無い疎な file(大きさの字だけで、disk は使わない。bats が片づける)。

setup() {
    SCRIPT="${STORAGE_NOTICE_UNDER_TEST:-$BATS_TEST_DIRNAME/../../scripts/storage_notice.sh}"
    T="$BATS_TEST_TMPDIR"
    R="$T/root"
    W="$T/win"
    BIN="$T/bin"
    mkdir -p "$R/config" "$R/queue" "$R/.work/alpha" "$W/WSL/Ubuntu" "$W/Users/someone/AppData/Local/Docker/wsl/disk" "$BIN"
    head -c 200000 /dev/zero > "$R/.work/alpha/f"
    for c in docker curl; do
        printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/called"\nexit 97\n' "$c" "$T" > "$BIN/$c"
        chmod +x "$BIN/$c"
    done
    cat > "$T/ntfy" <<EOF
#!/usr/bin/env bash
printf '%s\n---\n' "\$1" >> "$T/notices"
exit \$(cat "$T/ntfy_rc" 2>/dev/null || echo 0)
EOF
    chmod +x "$T/ntfy"
    export PATH="$BIN:$PATH"
    export STORAGE_NOTICE_ROOT="$R" STORAGE_NOTICE_WIN="$W" STORAGE_NOTICE_NTFY="$T/ntfy"
    B="$R/dashboard.md"
    printf '# board\n最終更新: now\n\n## section\ntext\n' > "$B"
    cp "$B" "$T/board.orig"
    S="$R/logs/storage_notice"
    set_flag on
    at 2026-01-20
    ubuntu 90
    docker_disk 14
    inner 70
    cfree 400
    compacted 2026-01-19 2026-01-19
}

set_flag() { printf 'features:\n  storage_notice: %s\n' "$1" > "$R/config/settings.yaml"; }
at() { export STORAGE_NOTICE_NOW="$1 ${2:-12:00:00}"; }
bytes() { awk -v g="$1" 'BEGIN { printf "%.0f", g * 1073741824 }'; }
ubuntu() { truncate -s "$(bytes "$1")" "$W/WSL/Ubuntu/ext4.vhdx"; }
docker_disk() { truncate -s "$(bytes "$1")" "$W/Users/someone/AppData/Local/Docker/wsl/disk/docker_data.vhdx"; }
# 見張り (wsl_state.sh) が書く wsl-state.txt の形。$2 は file の刻(古さは file の刻で見る)
inner() { state_line "$(bytes "$1") 0 0" "${2:-}"; }
state_line() {
    printf '%s\n' "$1" > "$W/WSL/wsl-state.txt"
    # touch に日付の字を渡すと UTC と読む版があるゆえ、秒で渡す
    touch -d "@$(date -d "${2:-$STORAGE_NOTICE_NOW}" +%s)" "$W/WSL/wsl-state.txt"
}
cfree() { export STORAGE_NOTICE_C_FREE="$(bytes "$1")"; }
# BOM と CRLF は Windows の記録の形。$3 $4 は縮めの前後の GB (Ubuntu・Docker)。既定は戻りが小さくない値
compacted() {
    printf '\xef\xbb\xbf%s 23:32:34 compact wsl: %s\r\n%s 23:33:31 compact docker: %s\r\n2026-01-20 01:55:46 skip: Ubuntu is running\r\n' \
        "$1" "${3:-251.9 GB -> 104.8 GB}" "$2" "${4:-33 GB -> 21.2 GB}" > "$W/WSL/compact.log"
}
boot() { run bash "$SCRIPT" boot; [ "$status" -eq 0 ]; }
daily() { run bash "$SCRIPT" daily; }
red() { [[ "$output" == *$'\033[1;31m'* ]]; }
block() { sed -n '/^<!-- STORAGE_NOTICE_START -->$/,/^<!-- STORAGE_NOTICE_END -->$/p' "$B"; }
blocks() { grep -c '^<!-- STORAGE_NOTICE_START -->$' "$B" || true; }
notices() { grep -c '^---$' "$T/notices" 2>/dev/null || true; }
# bats は途中の行の「! コマンド」が外れても落とさない。無い事の確かめは下の関数で書く
not_red() { if red; then echo "red in: $output"; return 1; fi; }
lacks() { if block | grep -q -- "$1"; then echo "in the block: $1"; return 1; fi; }
lacks_in() { if grep -q -- "$1" "$2"; then echo "in $2: $1"; return 1; fi; }
snapshot() { (cd "$T" && find root/.work win -printf '%p %s\n' | sort); }

@test "flag off: nothing is read, written or said, in both modes" {
    set_flag off
    : > "$W/WSL/compact.FAILED"
    cfree 1
    for m in boot daily; do
        run bash "$SCRIPT" "$m"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
    [ ! -e "$R/logs" ]
    [ ! -e "$T/notices" ]
    cmp "$B" "$T/board.orig"
}

@test "flag missing, empty, unknown, outside features, commented, or no settings file: off" {
    for body in 'features:\n  work_gc: on\n' 'features:\n  storage_notice:\n' 'features:\n  storage_notice: yes\n' \
        'features:\n  work_gc: on\nother:\n  storage_notice: on\n' 'features:\n  # storage_notice: on\n'; do
        printf "$body" > "$R/config/settings.yaml"
        boot
        [ -z "$output" ]
    done
    mv "$R/config/settings.yaml" "$R/config/settings.gone"
    boot
    [ -z "$output" ]
}

@test "boot, nothing wrong: one size line, no red" {
    boot
    [ "${#lines[@]}" -eq 1 ]
    [[ "${lines[0]}" == "📦 容量: "* ]]
    not_red
}

@test "daily: one block under the last-update line, the same after a second run, the rest of the board untouched" {
    ubuntu 110
    daily
    [ "$status" -eq 0 ]
    [ "$(blocks)" -eq 1 ]
    [ "$(sed -n 3p "$B")" = '<!-- STORAGE_NOTICE_START -->' ]
    block | grep -q '^> - Ubuntu の仮想ディスクが上限 100GB を超えている(110.0GB)$'
    cp "$B" "$T/board.first"
    daily
    [ "$status" -eq 0 ]
    cmp "$B" "$T/board.first"
    [ "$(sed '/^<!-- STORAGE_NOTICE_START -->$/,/^<!-- STORAGE_NOTICE_END -->$/d' "$B")" = "$(cat "$T/board.orig")" ]
    [ ! -e "$T/notices" ]
    [ ! -e "$T/called" ]
}

@test "over the limit but compacted lately: told, not red" {
    ubuntu 250; inner 190; docker_disk 33
    boot
    [[ "$output" == *"Ubuntu の仮想ディスク 250.0GB"* ]]
    not_red
    daily
    block | grep -q '^> - Ubuntu の仮想ディスクが上限 100GB を超えている(250.0GB)$'
    block | grep -q '^> - Docker の仮想ディスクが上限 30GB を超えている(33.0GB)$'
    lacks '手が要る'
}

@test "over the limit, 7 days without compaction and a large gap: red" {
    ubuntu 250; inner 190
    compacted 2026-01-13 2026-01-19
    at 2026-01-20 23:40:00
    boot
    red
    [[ "$output" == *"手が要る: Ubuntu の仮想ディスクが上限 100GB を超えたまま、7 日縮んでいない(250.0GB)"* ]]
}

@test "6 days without compaction: not red" {
    ubuntu 250; inner 190
    compacted 2026-01-14 2026-01-19
    at 2026-01-20 23:40:00
    boot
    not_red
}

@test "over and stale, but the gap is small (compaction would give little back): not red" {
    ubuntu 110; inner 85
    compacted 2026-01-01 2026-01-19
    boot
    not_red
    daily
    block | grep -q '上限 100GB を超えている'
}

@test "the gap: 30GB is not red, 30.1GB is" {
    ubuntu 120; inner 90
    compacted 2026-01-01 2026-01-19
    boot
    not_red
    ubuntu 120.1
    boot
    red
}

@test "today's real figures (110.1GB disk, 112.5GB of used slots), weeks without compaction: told, not red" {
    ubuntu 110.1; inner 112.5
    compacted 2026-01-01 2026-01-19
    boot
    not_red
    [[ "$output" == *"中の使用(1MB の区切りで数えた) 112.5GB・差 -2.4GB"* ]]
    daily
    block | grep -q '^> - Ubuntu の仮想ディスクが上限 100GB を超えている(110.1GB)$'
    lacks '手が要る'
}

@test "the used figure is missing, odd, too small or older than 3 days: told, never red" {
    ubuntu 250
    compacted 2026-01-01 2026-01-19
    state_line "$(bytes 100) 0 0" "2026-01-17 12:00:01"   # 3 days less a second: still used
    boot
    red
    state_line "$(bytes 100) 0 0" "2026-01-17 11:59:59"
    boot
    not_red
    [[ "$output" == *"中の使用 3 日より古い"* ]]
    daily
    block | grep -q '^> - Ubuntu の中の使用(C:\\WSL\\wsl-state.txt)は3 日より古い$'
    for line in '' 'abc 0 0' '100 0' "$(bytes 100)" '1000 0 0' "$(bytes 100) 0 0 9"; do
        state_line "$line"
        boot
        not_red
        [[ "$output" == *"中の使用 読めない"* ]]
    done
    mv "$W/WSL/wsl-state.txt" "$W/WSL/wsl-state.gone"
    boot
    not_red
    [[ "$output" == *"中の使用 読めない"* ]]
}

@test "the last run gave back little: no red while the compaction tool stays away, red from 31 days" {
    ubuntu 250; inner 100
    compacted 2026-01-11 2026-01-19 "110 GB -> 100.1 GB"   # 8 full days, 9.9GB
    boot
    not_red
    daily
    block | grep -q '^> - Ubuntu は前の縮めの戻りが 9.9GB と小さく、縮めの側は間を空けている$'
    compacted 2025-12-20 2026-01-19 "110 GB -> 100.1 GB"   # 30 full days
    boot
    not_red
    compacted 2025-12-19 2026-01-19 "110 GB -> 100.1 GB"   # 31 full days
    boot
    red
    compacted 2026-01-11 2026-01-19 "110.1 GB -> 100.1 GB"   # 10.0GB is not little
    boot
    red
}

@test "Docker after a small gain: no red until 91 days" {
    docker_disk 40
    compacted 2026-01-19 2025-10-21 "" "41 GB -> 40 GB"   # 90 full days
    boot
    not_red
    compacted 2026-01-19 2025-10-20 "" "41 GB -> 40 GB"
    boot
    red
}

# 写しの値が縮めの script と食い違えば赤
@test "the limits and waits are the same as in the compaction script" {
    ps="$BATS_TEST_DIRNAME/../../scripts/windows/compact-wsl.ps1"
    limit() { sed -n "s/.*Name = '$1';.*LimitGB = \([0-9][0-9]*\).*/\1/p" "$ps"; }
    theirs() { sed -n "s/^\$$1 *= *\([0-9][0-9]*\).*/\1/p" "$ps"; }
    ours() { sed -n "s/^$1=\([0-9][0-9]*\).*/\1/p" "$SCRIPT"; }
    same() { [ -n "$1" ] && [ "$1" = "$2" ] || { echo "$3: notice=$1 compaction=$2"; return 1; }; }
    same "$(ours LIMIT_UBUNTU_GB)" "$(limit wsl)" 'Ubuntu limit'
    same "$(ours LIMIT_DOCKER_GB)" "$(limit docker)" 'Docker limit'
    same "$(ours GAP_GB)" "$(theirs MinReclaimGB)" 'gap'
    same "$(ours STATE_MAX_DAYS)" "$(theirs UsedMaxDays)" 'age of the used figure'
    same "$(ours SMALL_GAIN_GB)" "$(theirs SmallGainGB)" 'small gain'
    same "$(ours SMALL_STALE_DAYS_UBUNTU)" "$(( $(theirs SmallRetryDays) + 1 ))" 'wait after a small gain, Ubuntu'
    same "$(ours SMALL_STALE_DAYS_DOCKER)" "$(( $(theirs SmallProbeDays) + 1 ))" 'wait after a small gain, Docker'
}

@test "Docker over the limit: not red at 8 days, not at 30 days, red from 31 days" {
    docker_disk 40
    compacted 2026-01-19 2026-01-11   # the record is 23:33, now is 12:00: 8 full days
    boot
    not_red
    compacted 2026-01-19 2025-12-20   # 30 full days: the run of that day is due, not missed
    boot
    not_red
    compacted 2026-01-19 2025-12-19
    boot
    red
    [[ "$output" == *"Docker の仮想ディスクが上限 30GB を超えたまま、31 日縮んでいない"* ]]
}

@test "the leftovers of .work, .keep and .trials are not listed (the ledger of kept copies has them)" {
    mkdir -p "$R/.keep/wsl-20251201" "$R/.trials/one"
    daily
    [ "$status" -eq 0 ]
    lacks '\.work の残り'
    lacks '\.keep'
    lacks '\.trials'
}

@test "not over but long without compaction: told, not red" {
    compacted 2026-01-01 2026-01-01
    daily
    block | grep -q '^> - Ubuntu の仮想ディスクは 18 日縮んでいない$'
    lacks '手が要る'
}

@test "the limit itself is not over; 0.1GB above it is" {
    ubuntu 100; docker_disk 30
    daily
    lacks '超え'
    ubuntu 100.1
    daily
    block | grep -q 'Ubuntu の仮想ディスクが上限 100GB を超えている(100.1GB)'
}

@test "a log with no compaction line says so" {
    printf '2026-01-20 01:55:46 skip: Ubuntu is running\r\n' > "$W/WSL/compact.log"
    boot
    [[ "$output" == *"縮めた日 記録に無い"* ]]
    not_red
}

@test "compact.FAILED: red" {
    : > "$W/WSL/compact.FAILED"
    boot
    red
    [[ "$output" == *"compact.FAILED"* ]]
    daily
    block | grep -q '手が要る: .*compact.FAILED'
}

@test "the Windows side cannot be read: it says so, without red and without silence" {
    export STORAGE_NOTICE_WIN="$T/nowhere"
    unset STORAGE_NOTICE_C_FREE
    boot
    [[ "$output" == *"Ubuntu の仮想ディスク 読めない"* ]]
    [[ "$output" == *"Docker の仮想ディスク 読めない"* ]]
    [[ "$output" == *"縮めた日 読めない"* ]]
    [[ "$output" == *"C: の空き 読めない"* ]]
    not_red
    daily
    block | grep -q '^> - C: の空きは読めない$'
    block | grep -q '縮めが失敗した印の有無も分からない'
    block | grep -q '^> - Ubuntu の仮想ディスクの大きさは読めない$'
}

@test "the used size inside cannot be read: it says so" {
    mv "$W/WSL/wsl-state.txt" "$W/WSL/wsl-state.gone"
    daily
    block | grep -q '^> - Ubuntu の中の使用(C:\\WSL\\wsl-state.txt)は読めない$'
}

@test "C: below the line: red, and one notice in 3 plain lines" {
    cfree 149.9
    boot
    red
    [ ! -e "$T/notices" ]
    daily
    [ "$(notices)" -eq 1 ]
    [ "$(sed -n 1p "$T/notices")" = "済んだこと: C: の空きが 149.9GB まで減ったのを見つけました(知らせの線は 150GB)。" ]
    grep -q '^頼むこと: ' "$T/notices"
    grep -q '^急ぎ: .*あと約 5 日分です。$' "$T/notices"
}

@test "C: exactly on the line: no notice, not red" {
    cfree 150
    boot
    not_red
    daily
    [ ! -e "$T/notices" ]
}

@test "C: stays low: not repeated the next day, again after 7 days; after a recovery, at once" {
    cfree 100
    daily
    at 2026-01-21; daily
    at 2026-01-26; daily
    [ "$(notices)" -eq 1 ]
    at 2026-01-27; daily
    [ "$(notices)" -eq 2 ]
    cfree 400; at 2026-01-28; daily
    cfree 100; at 2026-01-29; daily
    [ "$(notices)" -eq 3 ]
}

@test "a notice that could not be sent is tried again" {
    cfree 100
    echo 1 > "$T/ntfy_rc"
    daily
    grep -q 'notice could not be sent' "$S/daily.log"
    echo 0 > "$T/ntfy_rc"
    at 2026-01-21; daily
    [ "$(notices)" -eq 2 ]
    at 2026-01-22; daily
    [ "$(notices)" -eq 2 ]
}

@test "nothing left to tell: the block is taken off the board" {
    ubuntu 110
    daily
    [ "$(blocks)" -eq 1 ]
    ubuntu 90
    daily
    [ "$status" -eq 0 ]
    [ "$(blocks)" -eq 0 ]
    cmp "$B" "$T/board.orig"
}

@test "broken marks on the board: not written, and it fails" {
    printf '<!-- STORAGE_NOTICE_START -->\nhand written\n' >> "$B"
    cp "$B" "$T/board.broken"
    daily
    [ "$status" -eq 1 ]
    cmp "$B" "$T/board.broken"
}

@test "it only tells: every watched file is still there with the same size" {
    : > "$W/WSL/compact.FAILED"
    cfree 1; ubuntu 250; inner 100
    before="$(snapshot)"
    daily
    boot
    [ "$(snapshot)" = "$before" ]
    [ ! -e "$T/called" ]
}

@test "the script has no line that removes, shrinks or stops anything" {
    run grep -vE '^[[:space:]]*#' "$SCRIPT"
    [ "$status" -eq 0 ]
    code="$output"
    run grep -nE '(^|[^A-Za-z_-])(rm|rmdir|shred|truncate|unlink|fstrim|diskpart|kill)([^A-Za-z_-]|$)|-delete|--shutdown|wsl\.exe' <<< "$code"
    [ "$status" -eq 1 ]
}

@test "bad arguments: exit 2" {
    run bash "$SCRIPT"
    [ "$status" -eq 2 ]
    run bash "$SCRIPT" prune
    [ "$status" -eq 2 ]
}

# ── Docker の仮想ディスク・片づけ・Go の部品の線 ──────────────────────
usage_rec() { # 日 go-workspace の GB  go の GB  [Docker の中の 1 つ分の GB]
    mkdir -p "$R/logs/usage_daily"
    {
        printf '# date=%s\n' "$1"
        printf '# go_workspace_mod_bytes=%s\n# go_home_mod_bytes=%s\n' "$(bytes "$2")" "$(bytes "$3")"
        for k in images containers volumes build_cache; do printf '# docker_%s_bytes=%s\n' "$k" "$(bytes "${4:-1}")"; done
        printf 'place\tbytes\tcmd\tseat\n# complete=yes\n'
    } > "$R/logs/usage_daily/$1.tsv"
}
gc_line() { # 日 ok|ng 訳
    mkdir -p "$R/logs/docker_gc"
    printf '%sT07:40:00\t%s\t%s\ttext\n' "$1" "$2" "${3:--}" >> "$R/logs/docker_gc/runs.tsv"
}
last_notice() { awk '/^---$/ { last = cur; cur = ""; next } { cur = cur $0 "\n" } END { printf "%s", last }' "$T/notices"; }
three_lines() {
    [ "$(last_notice | wc -l)" -eq 3 ]
    last_notice | sed -n 1p | grep -q '^済んだこと: '
    last_notice | sed -n 2p | grep -q '^頼むこと: '
    last_notice | sed -n 3p | grep -q '^急ぎ: '
}

@test "Docker disk: 30GB is quiet, 30.1GB is told once, again after 7 days, and at once after a recovery" {
    docker_disk 30
    daily
    [ ! -e "$T/notices" ]
    docker_disk 30.1; at 2026-01-21; daily
    [ "$(notices)" -eq 1 ]
    three_lines
    last_notice | grep -q 'Docker の仮想ディスクが 30.1GB になった.*知らせの線は 30GB)'
    at 2026-01-22; daily
    at 2026-01-27; daily
    [ "$(notices)" -eq 1 ]
    at 2026-01-28; daily
    [ "$(notices)" -eq 2 ]
    docker_disk 21; at 2026-01-29; daily
    docker_disk 31; at 2026-01-30; daily
    [ "$(notices)" -eq 3 ]
}

@test "Docker disk: the figure inside comes from the usage record; an unreadable disk says nothing and keeps the mark" {
    docker_disk 31
    usage_rec 2026-01-20 0 0 3
    daily
    last_notice | grep -q '中の使用は 12.0GB'
    mv "$W/Users/someone" "$W/Users.gone"
    at 2026-01-21; daily
    mv "$W/Users.gone" "$W/Users/someone"
    at 2026-01-22; daily
    [ "$(notices)" -eq 1 ]
}

@test "Docker cleanup: two days are quiet, three recorded days are told once with the reason, ok clears it" {
    gc_line 2026-01-15 ng running
    gc_line 2026-01-18 ng running
    at 2026-01-18; daily
    [ ! -e "$T/notices" ]
    gc_line 2026-01-20 ng running
    at 2026-01-20; daily
    [ "$(notices)" -eq 1 ]
    three_lines
    last_notice | grep -q '3 日続けてできていない.*動いているコンテナが在る'
    last_notice | grep -q '^頼むこと: .*Docker Desktop で止めてください'
    block | grep -q '手が要る: Docker の片づけが 3 日続けてできていない'
    gc_line 2026-01-21 ng running
    at 2026-01-21; daily
    [ "$(notices)" -eq 1 ]
    gc_line 2026-01-22 ok
    at 2026-01-22; daily
    lacks '片づけが'
    for d in 23 24 25; do gc_line 2026-01-$d ng docker; done
    at 2026-01-25; daily
    [ "$(notices)" -eq 2 ]
    last_notice | grep -q '訳: Docker が答えない'
}

@test "Docker cleanup: a day with one ok run counts as done" {
    gc_line 2026-01-18 ng running
    gc_line 2026-01-19 ng running
    gc_line 2026-01-19 ok
    gc_line 2026-01-20 ng running
    daily
    [ ! -e "$T/notices" ]
}

@test "Docker cleanup: an old record is not judged, odd lines are told, no record is silent" {
    daily
    lacks '片づけ'
    for d in 10 11 12; do gc_line 2026-01-$d ng running; done
    daily
    [ ! -e "$T/notices" ]
    printf 'broken line\n' >> "$R/logs/docker_gc/runs.tsv"
    daily
    block | grep -q 'Docker の片づけの記録に読めない行が 1 行'
    [ ! -e "$T/notices" ]
}

@test "Go parts: 5GB is quiet, above it the lord is asked once, then after 7 days" {
    usage_rec 2026-01-20 3 2
    daily
    [ ! -e "$T/notices" ]
    lacks 'Go の部品'
    usage_rec 2026-01-21 3 2.2
    at 2026-01-21; daily
    [ "$(notices)" -eq 1 ]
    three_lines
    last_notice | grep -q '合わせて 5.2GB になった.*伺う線は 5GB'
    last_notice | grep -q '返事が無ければ消しません'
    block | grep -q 'Go の部品が合わせて 5.2GB'
    usage_rec 2026-01-22 3 2.2
    at 2026-01-22; daily
    [ "$(notices)" -eq 1 ]
    usage_rec 2026-01-28 3 2.2
    at 2026-01-28; daily
    [ "$(notices)" -eq 2 ]
}

@test "Go parts: an unreadable or old record says 読めない and asks nothing; a half-written one is not used" {
    usage_rec 2026-01-20 3 3
    sed -i 's/^# go_home_mod_bytes=.*/# go_home_mod_bytes=読めない/' "$R/logs/usage_daily/2026-01-20.tsv"
    daily
    block | grep -q 'Go の部品の量は読めない(直近の使用の記録に無い)'
    [ ! -e "$T/notices" ]
    at 2026-01-25; daily
    block | grep -q 'Go の部品の量は読めない(3 日以内の使用の記録が無い)'
    usage_rec 2026-01-25 9 9
    sed -i '/^# complete=yes$/d' "$R/logs/usage_daily/2026-01-25.tsv"
    daily
    [ ! -e "$T/notices" ]
}

@test "the record usage_daily.py writes is the one this script reads" {
    mkdir -p "$T/home/go/pkg/mod" "$T/d"
    printf '#!/usr/bin/env bash\nprintf "Images\\t2GB\\nContainers\\t1GB\\nLocal Volumes\\t1GB\\nBuild Cache\\t0B\\n"\n' > "$T/d/docker"
    chmod +x "$T/d/docker"
    USAGE_DAILY_DOCKER="$T/d/docker" USAGE_DAILY_DOCKER_VHDX="$T/d/none" python3 -I "$BATS_TEST_DIRNAME/../../scripts/usage_daily.py" \
        --root "$R" --home "$T/home" --top "$T/home" --vhdx "$T/none" --today 2026-01-20 --force
    docker_disk 31
    daily
    [ "$(notices)" -eq 1 ]
    last_notice | grep -q '中の使用は 3.7GB'
    lacks 'Go の部品'
}
