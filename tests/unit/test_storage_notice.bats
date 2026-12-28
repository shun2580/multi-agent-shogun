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
    export STORAGE_NOTICE_ROOT_GB=251 STORAGE_NOTICE_ROOT_FREE="$(bytes 120)"   # 本物の / は読まない
    B="$R/dashboard.md"
    printf '# board\n最終更新: now\n\n## section\ntext\n' > "$B"
    cp "$B" "$T/board.orig"
    S="$R/logs/storage_notice"
    set_flag on
    at 2026-01-20
    ubuntu 90
    docker_disk 14
    estimate 70 85   # 90GB の disk から 5GB 戻る見込み = 線より下
    cfree 400
    compacted 2026-01-19 2026-01-19
}

set_flag() { printf 'features:\n  storage_notice: %s\n' "$1" > "$R/config/settings.yaml"; }
at() { export STORAGE_NOTICE_NOW="$1 ${2:-12:00:00}"; }
bytes() { awk -v g="$1" 'BEGIN { printf "%.0f", g * 1073741824 }'; }
ubuntu() { truncate -s "$(bytes "$1")" "$W/WSL/Ubuntu/ext4.vhdx"; }
docker_disk() { truncate -s "$(bytes "$1")" "$W/Users/someone/AppData/Local/Docker/wsl/disk/docker_data.vhdx"; }
# 見張り (wsl_state.sh) が書く wsl-state.txt の形。$2 は file の刻(古さは file の刻で見る)
inner() { state_line "$(bytes "$1") 0 0" "${2:-}"; }                       # 3 つの形 (見込みなし)
estimate() { state_line "$(bytes "$1") 0 0 80 $(bytes "$2")" "${3:-}"; }   # 中の使用 GB・詰め直しの後 GB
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
compact() { run bash "$SCRIPT" compact; [ "$status" -eq 0 ]; }
# compact.log を Windows の形 (BOM・CRLF) で書く。$@=行
winlog() { printf '\xef\xbb\xbf' > "$W/WSL/compact.log"; printf '%s\r\n' "$@" >> "$W/WSL/compact.log"; }
result() { # $1=日と刻 $2=ok|skip|fail $3=訳 $4=前後の欄 (省けば実の形の例)
    printf '%s RESULT %s reason=%s est=41.2 %s' "$1" "$2" "$3" \
        "${4:-ubuntu=122.0/80.4 docker=21.2/20.9 cfree=426.7/468.6}"
}
mark() { # $1=file の刻 $2..=行
    local when="$1"; shift
    printf '\xef\xbb\xbf' > "$W/WSL/compact.FAILED"; printf '%s\r\n' "$@" >> "$W/WSL/compact.FAILED"
    touch -d "@$(date -d "$when" +%s)" "$W/WSL/compact.FAILED"
}

@test "flag off: nothing is read, written or said, in both modes" {
    set_flag off
    : > "$W/WSL/compact.FAILED"
    cfree 1
    winlog "$(result '2026-01-20 04:12:09' ok done)"
    for m in boot daily compact; do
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
    docker_disk 31
    daily
    [ "$status" -eq 0 ]
    [ "$(blocks)" -eq 1 ]
    [ "$(sed -n 3p "$B")" = '<!-- STORAGE_NOTICE_START -->' ]
    block | grep -q '^> - Docker の仮想ディスクが上限 30GB を超えている(31.0GB)$'
    cp "$B" "$T/board.first"
    daily
    [ "$status" -eq 0 ]
    cmp "$B" "$T/board.first"
    [ "$(sed '/^<!-- STORAGE_NOTICE_START -->$/,/^<!-- STORAGE_NOTICE_END -->$/d' "$B")" = "$(cat "$T/board.orig")" ]
    [ "$(notices)" -eq 1 ]     # Docker が線を越えた 1 通だけ
    [ ! -e "$T/called" ]
}

@test "Ubuntu has no upper limit: a big disk with little to give back is not told as too big" {
    ubuntu 250; estimate 200 245; docker_disk 33
    compacted 2026-01-01 2026-01-19
    boot
    [[ "$output" == *"Ubuntu の仮想ディスク 250.0GB("*"詰め直しの後の見込み 245.0GB・戻る見込み 5.0GB"* ]]
    not_red
    daily
    block | grep -q '^> - Ubuntu の仮想ディスクは 18 日縮んでいない$'
    block | grep -q '^> - Docker の仮想ディスクが上限 30GB を超えている(33.0GB)$'
    lacks 'Ubuntu の仮想ディスクが上限'
    lacks '手が要る'
}

@test "nothing to give back (zero or below) is told as almost none, never as a negative number" {
    ubuntu 52.5
    for after in 75.3 52.5 52.46; do      # -22.8・0・+0.04 (小数 1 桁で 0.0)
        estimate 54.2 "$after"
        boot
        not_red
        [[ "$output" == *"・戻る見込み ほぼ無し・"* ]] || { echo "after=$after: $output"; return 1; }
        [[ "$output" != *"戻る見込み -"* ]] || { echo "after=$after: $output"; return 1; }
    done
    estimate 54.2 52.4
    boot
    [[ "$output" == *"・戻る見込み 0.1GB・"* ]]
    estimate 54.2 75.3
    docker_disk 31     # 知らせる事が 1 つ無いと、dashboard の塊は出ない
    daily
    [ "$status" -eq 0 ]
    block | grep -q '詰め直しの後の見込み 75.3GB・戻る見込み ほぼ無し・'
    grep -q '戻る見込み ほぼ無し' "$S/latest.txt"
}

@test "10GB to give back and 7 days without compaction: red; 9.9GB or 6 days: not red" {
    ubuntu 120; estimate 70 110
    compacted 2026-01-13 2026-01-19
    at 2026-01-20 23:40:00
    boot
    red
    [[ "$output" == *"手が要る: Ubuntu の仮想ディスクは 10.0GB 戻る見込みのまま、7 日縮んでいない"* ]]
    estimate 70 110.1 "2026-01-20 23:39:00"
    boot
    not_red
    estimate 70 110 "2026-01-20 23:39:00"
    compacted 2026-01-14 2026-01-19
    boot
    not_red
    compacted 2026-01-13 2026-01-19
    printf '2026-01-20 01:55:46 skip: x\r\n' > "$W/WSL/compact.log"   # 縮めた行が無い
    boot
    red
}

@test "three numbers (no estimate): told, never red" {
    ubuntu 250; inner 70
    compacted 2026-01-01 2026-01-19
    boot
    not_red
    [[ "$output" == *"中の使用(1MB の区切りで数えた) 70.0GB・詰め直しの見込みなし"* ]]
    daily
    block | grep -q '^> - Ubuntu の詰め直しの見込みが出ていない$'
    block | grep -q '^> - Ubuntu の仮想ディスクは 18 日縮んでいない$'
    lacks '手が要る'
}

@test "the state line is read with three or five numbers, with BOM and CRLF too; anything else is unreadable" {
    ubuntu 250
    compacted 2026-01-01 2026-01-19
    for line in "$(bytes 70) 0 0 80 $(bytes 90)" $'\xef\xbb\xbf'"$(bytes 70) 0 0 80 $(bytes 90)"$'\r'; do
        state_line "$line"
        boot
        red
        [[ "$output" == *"戻る見込み 160.0GB"* ]]
    done
    state_line $'\xef\xbb\xbf'"$(bytes 70) 0 0"$'\r'
    boot
    [[ "$output" == *"中の使用(1MB の区切りで数えた) 70.0GB・詰め直しの見込みなし"* ]]
    for line in '' 'abc 0 0' '100 0' "$(bytes 70)" '1000 0 0' "$(bytes 70) 0 0 9" "$(bytes 70) 0 0 80 $(bytes 90) 7" \
        "$(bytes 70) 0 0 x $(bytes 90)"; do
        state_line "$line"
        boot
        not_red
        [[ "$output" == *"中の使用 読めない・詰め直しの見込みなし"* ]] || { echo "line=$line: $output"; return 1; }
    done
    state_line "$(bytes 70) 0 0 80 0"   # 見込みの数が 1GB に満たぬ
    boot
    not_red
    [[ "$output" == *"詰め直しの見込みなし"* ]]
}

@test "a state line older than 3 days is not used" {
    ubuntu 250
    compacted 2026-01-01 2026-01-19
    estimate 70 90 "2026-01-17 12:00:01"   # 3 days less a second: still used
    boot
    red
    estimate 70 90 "2026-01-17 11:59:59"
    boot
    not_red
    [[ "$output" == *"中の使用 3 日より古い"* ]]
    daily
    block | grep -q '^> - Ubuntu の中の使用(C:\\WSL\\wsl-state.txt)は3 日より古い$'
    mv "$W/WSL/wsl-state.txt" "$W/WSL/wsl-state.gone"
    boot
    not_red
    [[ "$output" == *"中の使用 読めない"* ]]
}

@test "after a small gain (under 5GB) the compaction side waits: no red until 31 days" {
    ubuntu 250; estimate 70 90
    compacted 2026-01-11 2026-01-19 "105 GB -> 100.1 GB"   # 8 full days, 4.9GB
    boot
    not_red
    daily
    block | grep -q '^> - Ubuntu は前の縮めの戻りが 4.9GB と小さく、縮めの側は間を空けている$'
    compacted 2025-12-20 2026-01-19 "105 GB -> 100.1 GB"   # 30 full days
    boot
    not_red
    compacted 2025-12-19 2026-01-19 "105 GB -> 100.1 GB"   # 31 full days
    boot
    red
    compacted 2026-01-11 2026-01-19 "105.1 GB -> 100.1 GB"   # 5.0GB is not little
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
    same "$(ours LIMIT_DOCKER_GB)" "$(limit docker)" 'Docker limit'
    same "$(ours START_GB)" "$(theirs MinReclaimGB)" 'start line'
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
    docker_disk 30
    daily
    lacks '超え'
    docker_disk 30.1
    daily
    block | grep -q 'Docker の仮想ディスクが上限 30GB を超えている(30.1GB)'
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
    block | grep -qF '手が要る: 仮想ディスクの詰め直しが失敗した印が在る(C:\WSL\compact.FAILED)'
}

@test "boot, red: who to tell is said once, at the end of the line, and only there" {
    : > "$W/WSL/compact.FAILED"
    cfree 149.9
    boot
    [[ "$output" == *'C: の空きが 149.9GB(知らせの線 150GB より下)(この行を将軍に伝えてください)'$'\033[0m' ]]
    [ "$(grep -o 'この行を将軍に伝えてください' <<< "$output" | wc -l)" -eq 1 ]
    daily
    lacks 'この行を将軍に伝えてください'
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
    block | grep -q '詰め直しが失敗した印の有無も分からない'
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
    [ "$(sed -n 2p "$T/notices")" = '頼むこと: 将軍に「C の空きを見て」と伝えてください。' ]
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
    docker_disk 31
    daily
    [ "$(blocks)" -eq 1 ]
    docker_disk 14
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

# ── 詰め直しの知らせ ─────────────────────────────────────────────────
@test "a run that passed: one notice with the sizes and C free, once; unknown figures say so" {
    winlog "$(result '2026-01-20 04:12:09' ok done)"
    compact
    [ "$(notices)" -eq 1 ]
    three_lines
    [ "$(last_notice | sed -n 1p)" = "済んだこと: 仮想ディスクの詰め直しが通りました。Ubuntu 122.0→80.4GB・Docker 21.2→20.9GB・C の空き 426.7→468.6GB。" ]
    compact
    daily
    [ "$(notices)" -eq 1 ]
    at 2026-01-21
    winlog "$(result '2026-01-21 04:00:00' ok done 'ubuntu=122.0/80.4 docker=-/- cfree=426.7/- stage1=130 stage2=106')"
    compact
    [ "$(notices)" -eq 2 ]
    last_notice | grep -q 'Ubuntu 122.0→80.4GB・Docker 分からない・C の空き 分からない'
}

@test "skip lines, broken lines and an old ok line are not told" {
    winlog "$(result '2026-01-20 04:12:09' skip below-line)"
    compact
    winlog "2026-01-20 04:12:09 RESULT okay reason=done ubuntu=1.0/1.0" "x 2026-01-20 04:12:09 RESULT ok reason=done "
    compact
    winlog "$(result '2026-01-16 04:12:09' ok done)"   # 4 日前
    compact
    [ ! -e "$T/notices" ]
    winlog "$(result '2026-01-17 04:12:09' ok done)"
    compact
    [ "$(notices)" -eq 1 ]
}

@test "only the last result counts: an ok followed by a failed check is one failure notice" {
    winlog "$(result '2026-01-20 04:12:09' ok done)" "$(result '2026-01-20 04:13:00' fail check)"
    compact
    [ "$(notices)" -eq 1 ]
    three_lines
    last_notice | grep -q '詰め直しの失敗を見つけました(訳: 起こした後の確かめに落ちた)'
}

@test "a mark made after the ok line: no word of success, one of failure" {
    winlog "$(result '2026-01-20 04:12:09' ok done)"
    mark '2026-01-20 04:13:00' '2026-01-20 04:13:00 fleet check failed: cannot find claude'
    compact
    [ "$(notices)" -eq 1 ]
    last_notice | grep -q '失敗を見つけました(訳: 印(C:\\WSL\\compact.FAILED)に書いてある)'
}

@test "an older mark that was left there does not hold back a later success" {
    mark '2026-01-19 04:00:00' 'old'
    winlog "$(result '2026-01-20 04:12:09' ok done)"
    compact
    [ "$(notices)" -eq 2 ]
    last_notice | grep -q '詰め直しが通りました'
}

@test "one failure is told once, also when the mark grows that day; a later change is told again" {
    mark '2026-01-20 04:00:00' 'first'
    compact; compact; daily
    [ "$(notices)" -eq 1 ]
    mark '2026-01-20 04:05:00' 'first' 'second'
    compact
    [ "$(notices)" -eq 1 ]
    at 2026-01-21; compact
    [ "$(notices)" -eq 1 ]
    mark '2026-01-21 04:00:00' 'first' 'second' 'third'
    compact
    [ "$(notices)" -eq 2 ]
    mv "$W/WSL/compact.FAILED" "$W/WSL/compact.gone"
    at 2026-01-22; compact
    mark '2026-01-22 04:00:00' 'first' 'second' 'third'   # 消えた後の同じ中身は新しい事
    compact
    [ "$(notices)" -eq 3 ]
}

@test "the mark reads the same with or without BOM and CRLF" {
    mark '2026-01-20 04:00:00' 'first' 'second'
    compact
    printf 'first\nsecond\n' > "$W/WSL/compact.FAILED"
    at 2026-01-21; compact
    [ "$(notices)" -eq 1 ]
}

@test "a failed result without a mark is told with its reason, also a reason not known here" {
    winlog "$(result '2026-01-20 04:12:09' fail grow)"
    compact; compact
    [ "$(notices)" -eq 1 ]
    last_notice | grep -q '訳: 元の大きさに戻すのに失敗した'
    at 2026-01-21
    winlog "$(result '2026-01-21 04:12:09' fail new-word)"
    compact
    [ "$(notices)" -eq 2 ]
    last_notice | grep -q '訳: new-word'
}

@test "a result notice that could not be sent is sent the next time" {
    echo 1 > "$T/ntfy_rc"
    winlog "$(result '2026-01-20 04:12:09' ok done)"
    compact
    mark '2026-01-19 04:00:00' 'x'
    compact
    echo 0 > "$T/ntfy_rc"
    : > "$T/notices"
    compact
    [ "$(notices)" -eq 2 ]
    compact
    [ "$(notices)" -eq 2 ]
    grep -q 'notice could not be sent (compact ok)' "$S/daily.log"
    grep -q 'notice could not be sent (compact failed)' "$S/daily.log"
}

@test "10GB to give back and no run for 7 days: told with the last reason, again 7 days later" {
    ubuntu 120
    for d in 20 21 22 23 24 25 26; do
        at 2026-01-$d; estimate 70 100 "2026-01-$d 11:00:00"
        winlog "$(result "2026-01-$d 04:00:00" skip in-use)"
        daily
    done
    [ ! -e "$T/notices" ]
    at 2026-01-27; estimate 70 100 "2026-01-27 11:00:00"; daily
    [ "$(notices)" -eq 1 ]
    three_lines
    last_notice | grep -q '詰め直しが 7 日走れていないのを見つけました(戻る見込み 20.0GB・訳: 使っている人が居た)'
    at 2026-01-28; estimate 70 100 "2026-01-28 11:00:00"; daily
    [ "$(notices)" -eq 1 ]
    at 2026-02-03; estimate 70 100 "2026-02-03 11:00:00"; daily
    [ "$(notices)" -eq 2 ]
}

@test "the count of days starts again after a run, or when there is little to give back" {
    ubuntu 120; estimate 70 100
    daily
    at 2026-01-26; estimate 70 100
    winlog "$(result '2026-01-26 04:00:00' ok done)"; : > "$T/notices"
    daily
    at 2026-01-28; estimate 70 100; daily
    lacks_in '走れていない' "$T/notices"
    at 2026-02-04; estimate 70 115; daily
    at 2026-02-05; estimate 70 100; daily
    at 2026-02-11; estimate 70 100; daily
    lacks_in '走れていない' "$T/notices"
    at 2026-02-12; estimate 70 100; daily
    grep -q '走れていない' "$T/notices"
}

@test "an ok run of the Docker disk alone does not start the count again" {
    ubuntu 120; estimate 70 100
    daily
    at 2026-01-26; estimate 70 100
    winlog "$(result '2026-01-26 04:00:00' ok done 'ubuntu=120.0/- docker=41.0/30.0 cfree=400.0/411.0')"
    daily
    at 2026-01-27; estimate 70 100; daily
    grep -q '詰め直しが 7 日走れていない' "$T/notices"
}

@test "no estimate for 7 days is told too" {
    for d in 20 27; do at 2026-01-$d; inner 70; daily; done
    [ "$(notices)" -eq 1 ]
    last_notice | grep -q '見込みが出ていない・訳: 走った記録が無い'
}

@test "a small / means it was not grown back: told every day, and red" {
    export STORAGE_NOTICE_ROOT_GB=199 STORAGE_NOTICE_ROOT_FREE="$(bytes 12.5)"
    winlog "$(result '2026-01-20 04:00:00' fail grow)"
    boot
    red
    [[ "$output" == *"Ubuntu の中の大きさが 199GB しかない(元の大きさに戻っていない・空き 12.5GB)"* ]]
    daily; daily
    grep -c '済んだこと: Ubuntu の中の大きさが 199GB のままで、元の大きさに戻っていないのを見つけました(' "$T/notices" | grep -qx 1
    at 2026-01-21; daily
    grep -c '済んだこと: Ubuntu の中の大きさが 199GB のままで、元の大きさに戻っていないのを見つけました(' "$T/notices" | grep -qx 2
    grep -q '空き 12.5GB・訳: 元の大きさに戻すのに失敗した' "$T/notices"
    grep -qFx '頼むこと: 将軍に「Ubuntu の大きさを見て」と伝えてください。' "$T/notices"
    export STORAGE_NOTICE_ROOT_GB=200
    : > "$T/notices"
    at 2026-01-22; daily
    boot
    not_red
    lacks_in '元の大きさに戻っていない' "$T/notices"
}

@test "given up growing back: the failure is told the first night only, the small / every day" {
    export STORAGE_NOTICE_ROOT_GB=88 STORAGE_NOTICE_ROOT_FREE="$(bytes 12.5)"
    for d in 20 21 22; do
        at 2026-01-$d
        winlog "$(result "2026-01-$d 04:00:00" fail grow-stopped)"
        compact; daily
    done
    grep -c '詰め直しの失敗を見つけました' "$T/notices" | grep -qx 1
    grep -qF '詰め直しの失敗を見つけました(訳: 元の大きさに戻す失敗が続き、自分では打たなくなった)' "$T/notices"
    grep -c 'Ubuntu の中の大きさが 88GB のまま' "$T/notices" | grep -qx 3
    # 通った回の後にまた諦めたら、新しい事
    at 2026-01-23; winlog "$(result '2026-01-23 04:00:00' ok done)"; compact
    at 2026-01-24; winlog "$(result '2026-01-24 04:00:00' fail grow-stopped)"; compact
    grep -c '詰め直しの失敗を見つけました' "$T/notices" | grep -qx 2
}

@test "reason=shrink-check: told in the words of the repack" {
    winlog "$(result '2026-01-20 04:00:00' fail shrink-check)"
    compact
    last_notice | grep -qF '詰め直しの失敗を見つけました(訳: 詰め直しの前の検査で止まった)'
}

@test "reason=shrink: the stage is told only as far as the stage fields say" {
    local d=20 fields want
    for fields in 'stage1=- stage2=-|詰め直しの、小さくする途中で失敗した' 'stage1=105 stage2=93|詰め直しの、元の大きさに戻す途中で失敗した' \
                  'stage1=80 stage2=-|詰め直しの途中で失敗した' '|詰め直しの途中で失敗した'; do
        want="${fields#*|}"; fields="${fields%|*}"
        at 2026-01-$d
        mkdir -p "$S"; : > "$S/compact_failed.sent"   # 同じ訳は続けて送らないので、1 件ごとに控えを空にする
        winlog "$(result "2026-01-$d 04:00:00" fail shrink "ubuntu=150.0/- docker=20.0/- cfree=600.0/- $fields")"
        compact
        last_notice | grep -qF "(訳: $want)"
        d=$((d + 1))
    done
    [ "$(notices)" -eq 4 ]
}

@test "a disk that was not touched says so, not that its size is unknown" {
    winlog "$(result '2026-01-20 04:12:09' ok done 'ubuntu=150.0/105.0 docker=20.0/- cfree=600.0/600.0')"
    compact
    last_notice | grep -q 'Ubuntu 150.0→105.0GB・Docker 触っていない・'
    at 2026-01-21
    winlog "$(result '2026-01-21 04:12:09' ok done 'ubuntu=105.0/- docker=40.0/28.0 cfree=600.0/-')"
    compact
    last_notice | grep -q 'Ubuntu 触っていない・Docker 40.0→28.0GB・C の空き 分からない'
}

@test "the new failure words are told in plain words" {
    local d=20 pair want
    for pair in 'selftest|試しが通らず、今夜は詰め直していない' 'size-unknown|大きさが読めず詰め直していない' \
                'disk-busy|ディスクが時間内に空かず、途中でやめた'; do
        want="${pair#*|}"
        at 2026-01-$d
        winlog "$(result "2026-01-$d 04:00:00" fail "${pair%|*}")"
        compact
        three_lines
        last_notice | grep -qF "詰め直しの失敗を見つけました(訳: $want)"
        d=$((d + 1))
    done
    [ "$(notices)" -eq 3 ]
}

@test "only ok done is told as passed: refused and unknown ok reasons are not" {
    winlog "$(result '2026-01-20 04:12:09' ok refused)"
    compact; compact
    [ "$(notices)" -eq 1 ]
    three_lines
    last_notice | grep -q 'これ以上小さくできないと断られたのを見つけました(失敗ではありません)。Ubuntu 122.0→80.4GB'
    at 2026-01-21
    winlog "$(result '2026-01-21 04:12:09' ok new-word)"
    compact
    last_notice | grep -q '記録を見つけました(訳: new-word)'
    lacks_in '通りました' "$T/notices"
    [ "$(notices)" -eq 2 ]
}


@test "a failed self test that left its disk: the notice gives the one line to type later, others do not" {
    winlog "$(result '2026-01-20 04:00:00' fail selftest)"
    compact
    lacks_in '試しが不合格と出た時' "$T/notices"
    mkdir -p "$W/WSL/shrinktest"; : > "$W/WSL/shrinktest/ext4.vhdx"
    at 2026-01-21; winlog "$(result '2026-01-21 04:00:00' fail selftest)"; compact
    three_lines
    last_notice | grep -qF '打っていただく行があります(C:\WSL\lord_sheet.md の「試しが不合格と出た時」)。今は打たなくてよいです。'
    # 控えから戻す確かめの写しだけが残った形も、残り
    mv "$W/WSL/shrinktest/ext4.vhdx" "$W/WSL/shrinktest/ext4.vhdx.before"
    : > "$S/compact_failed.sent"
    at 2026-01-23; winlog "$(result '2026-01-23 04:00:00' fail selftest)"; compact
    last_notice | grep -q '試しが不合格と出た時'
    mv "$W/WSL/shrinktest/ext4.vhdx.before" "$W/WSL/shrinktest/ext4.vhdx"
    at 2026-01-24; winlog "$(result '2026-01-24 04:00:00' fail compact)"; compact
    [ "$(notices)" -eq 4 ]
    if last_notice | grep -q '試しが不合格と出た時'; then return 1; fi
    [ -e "$W/WSL/shrinktest/ext4.vhdx" ]
}

@test "a night of the Docker disk alone, and a night without a target, are told in plain words" {
    winlog "$(result '2026-01-20 04:00:00' ok compact-only 'ubuntu=150.0/- docker=40.0/28.0 cfree=600.0/600.0')"
    compact
    three_lines
    last_notice | grep -q 'Ubuntu は詰め直さず、Docker の仮想ディスクだけを詰めました。Ubuntu 触っていない・Docker 40.0→28.0GB'
    lacks_in '通りました' "$T/notices"
    at 2026-01-21; winlog "$(result '2026-01-21 04:00:00' fail no-target)"; compact
    last_notice | grep -q '訳: 詰め直しの目安が出せず詰め直していない'
}



@test "the same failure night after night: the first one, then one every 7 days" {
    local seen=()
    for d in 20 21 22 23 24 25 26 27; do
        at 2026-01-$d
        seen+=("$(result "2026-01-$d 04:00:00" fail selftest)")
        winlog "${seen[@]}"
        mark "2026-01-$d 04:00:00" "${seen[@]}"      # 本体は晩ごとに印へ書き足す
        compact; daily
        # 走らない晩の行が最後でも、同じ失敗を送り直さない
        winlog "${seen[@]}" "$(result "2026-01-$d 05:30:00" skip cooldown)"
        compact
        [ "$d" != 26 ] || [ "$(grep -c '詰め直しの失敗を見つけました' "$T/notices")" -eq 1 ]
    done
    [ "$(grep -c '詰め直しの失敗を見つけました' "$T/notices")" -eq 2 ]
    # 通った回の後の同じ失敗は、すぐ知らせる
    at 2026-01-28; winlog "$(result '2026-01-28 04:30:00' ok done)"; compact
    at 2026-01-29; winlog "$(result '2026-01-29 04:00:00' fail selftest)"; compact
    [ "$(grep -c '詰め直しの失敗を見つけました' "$T/notices")" -eq 3 ]
    # 行が古いまま (本体が走っていない) なら、7 日ごとには送らない
    at 2026-02-08; compact
    [ "$(grep -c '詰め直しの失敗を見つけました' "$T/notices")" -eq 3 ]
}

@test "another reason is told at once, and a failure after the leftover was taken away is new" {
    mkdir -p "$W/WSL/shrinktest"; : > "$W/WSL/shrinktest/ext4.vhdx"
    winlog "$(result '2026-01-20 04:00:00' fail selftest)"; compact
    mv "$W/WSL/shrinktest/ext4.vhdx" "$W/WSL/shrinktest/gone"
    at 2026-01-21; winlog "$(result '2026-01-21 04:00:00' fail selftest)"; compact
    [ "$(notices)" -eq 2 ]
    at 2026-01-22; winlog "$(result '2026-01-22 04:00:00' fail no-target)"; compact
    at 2026-01-23; winlog "$(result '2026-01-23 04:00:00' fail no-target)"; compact
    [ "$(notices)" -eq 3 ]
}
