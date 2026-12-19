#!/usr/bin/env bash
# step_timing.sh — 出陣の各段の始めと終わりの刻を tsv に残す (cmd_484)
#
# 列: 刻(EPOCHREALTIME) TAB 始め|終わり TAB STEP の名
# 画面には何も足さぬ。書けぬ時は 1 行だけ知らせて記録を止め、陣立ては続ける。
#
#   timing_init <dir>     <dir>/<日時>.tsv を作る
#   timing_step <名>      前の段の「終わり」を書き、<名> の「始め」を書く
#   timing_end            今の段の「終わり」を書く

TIMING_FILE=""
TIMING_CURRENT=""

_timing_fail() {
    echo "【報】段の刻を書けぬ: $1 (陣立ては続ける)"
    TIMING_FILE=""
}

_timing_write() {
    local now="${EPOCHREALTIME:-}"
    [ -n "$TIMING_FILE" ] || return 0
    [ -n "$now" ] || now=$(date +%s)   # bash 5 より前
    { printf '%s\t%s\t%s\n' "$now" "$1" "$2" >> "$TIMING_FILE"; } 2>/dev/null \
        || _timing_fail "$TIMING_FILE"
}

timing_init() {
    local dir="$1"
    TIMING_CURRENT=""
    TIMING_FILE="$dir/$(date '+%Y%m%d_%H%M%S').tsv"
    { mkdir -p "$dir" && : >> "$TIMING_FILE"; } 2>/dev/null || _timing_fail "$TIMING_FILE"
}

timing_end() {
    [ -n "$TIMING_CURRENT" ] || return 0
    _timing_write 終わり "$TIMING_CURRENT"
    TIMING_CURRENT=""
}

timing_step() {
    timing_end
    TIMING_CURRENT="$1"
    _timing_write 始め "$1"
}
