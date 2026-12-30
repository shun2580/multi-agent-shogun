#!/usr/bin/env bash
# github_bell_listener.sh — 呼び鈴の「A 気づく部分」(cmd_554)
#
# GitHub の Webhook が鳴らす ntfy の専用の宛先(GITHUB_BELL_TOPIC)につないだまま待ち、
# 合図が来たら「B 確かめて知らせる部分」を裏で呼ぶ。GitHub は読まない。将軍や殿へは何も送らない。
# 常に動くループで、引数は取らない。境は docs/factory-design.md の「GitHub の呼び鈴」。
#
# 守り:
#   - 宛先の名と、名を含む URL は秘密の値。引数に出さず(curl へは -K の設定で渡す)、記録にも書かない。
#   - 届いた文の中身は読まない・記録しない。見るのは event の種類だけ。
#   - 二重に起きない(flock)。旗が off か宛先が空の間は、見直して待つだけ(起こし直しは要らない)。
#   - 切れた・何も来ない時は間を空けてつなぎ直す(scripts/ntfy_listener.sh と同じ考え)。
#
# 呼び(B):
#   sync --source=boot        起きた時に旗が on なら 1 度、旗が off から on に変わるたびに 1 度(宛先が空でも)
#   sync --source=reconnect   つながるたび(初めても含む。open の行を受けた後。預かりが無いので、ここまでの分は読んで拾う)
#   request --source=github_bell   合図ごと(待たない)。どの呼びでも時間切れで切った時は、もう 1 度
#
# 記録(置き場は logs/github_bell/。大きさの上限を超えたら古い分を落とす):
#   signals.tsv   <epoch>\t<connected|disconnected|signal|odd>   (B が読む。odd= event が message の合図)
#   listener.log  受け手の動きと、B の呼びが失敗した事
#   alive         最後に行を受けた刻(epoch)。落ちて disconnected を書けなかった時は、次に起きる時にこの刻で足す
#
# この file を直した時は、次のつなぎ直しか待ちの見直しで入れ替わる(bash -n が通る時だけ。起こし直しは要らない)。
#
# 環境変数(任意。試験が使う):
#   GITHUB_BELL_CHECKER        B の呼び(空白で区切る。既定 .venv/bin/python3 scripts/owner_events.py)
#   GITHUB_BELL_SETTINGS       旗を読む file(既定 config/settings.yaml の features.github_bell: off|on)
#   GITHUB_BELL_STATE_DIR      記録と錠の置き場(既定 logs/github_bell)
#   GITHUB_BELL_RETRY_STABLE   これ以上つながっていた後の切れは、間を初めへ戻す(秒・60)
#   GITHUB_BELL_CHECK_TIMEOUT  B の 1 回の呼びの上限(秒・900)
#   GITHUB_BELL_LOG_MAX_BYTES  記録 1 つの大きさの上限(byte・262144)
#   SHOGUN_SECRETS_FILE        秘密の設定の file(lib/ntfy_auth.sh)
{ set +x +v; } 2>/dev/null
set -uo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/ntfy_auth.sh
source "$SCRIPT_DIR/lib/ntfy_auth.sh" || { echo "[github_bell] cannot start: lib/ntfy_auth.sh" >&2; exit 1; }

readonly BELL_KEY="GITHUB_BELL_TOPIC"
readonly BELL_SERVER="https://ntfy.sh"
SETTINGS="${GITHUB_BELL_SETTINGS:-$SCRIPT_DIR/config/settings.yaml}"
STATE_DIR="${GITHUB_BELL_STATE_DIR:-$SCRIPT_DIR/logs/github_bell}"
SIGNALS="$STATE_DIR/signals.tsv"
ALIVE="$STATE_DIR/alive"
SELF="$SCRIPT_DIR/scripts/github_bell_listener.sh"
LOG_FILE="$STATE_DIR/listener.log"
readonly IDLE_WAIT=60      # 旗が off・宛先が空の時の見直しの間(秒)
readonly RETRY_MIN=5       # つなぎ直しの間の初め(秒)
readonly RETRY_MAX=60      # 短い切れが続く時の間の上限(秒)
readonly STALL_SECONDS=150 # この秒の間 何も届かねば切る(keepalive 45 秒の 3 回分より長く)
RETRY_STABLE="${GITHUB_BELL_RETRY_STABLE:-60}"
CHECK_TIMEOUT="${GITHUB_BELL_CHECK_TIMEOUT:-900}"
LOG_MAX_BYTES="${GITHUB_BELL_LOG_MAX_BYTES:-262144}"
CONNECT_TIMEOUT=30
# 同時に生かす request の呼びの上限。超える分は「あとで 1 回呼ぶ」にまとめる(子を溜めない)。
readonly REQUEST_MAX=3

if [ -n "${GITHUB_BELL_CHECKER:-}" ]; then
    read -r -a CHECKER <<<"$GITHUB_BELL_CHECKER"
else
    CHECKER=("$SCRIPT_DIR/.venv/bin/python3" "$SCRIPT_DIR/scripts/owner_events.py")
fi

mkdir -p "$STATE_DIR" || { echo "[github_bell] cannot start: state dir" >&2; exit 1; }

# 二重に起きない。fd 9 は子(curl・sleep・B)へ渡さない(渡すと、受け手が落ちた後も錠が残る)。
exec 9>>"$STATE_DIR/listener.lock" || { echo "[github_bell] cannot start: lock file" >&2; exit 1; }
if ! flock -n 9; then
    echo "[github_bell] already running" >&2
    exit 0
fi

# ---- 記録 ----

# 大きさが上限を超えたら、後ろの半分(行の切れ目から)だけを残す。直近の記録は消えない。
trim_file() {
    local file="$1" size
    size="$(stat -c %s -- "$file" 2>/dev/null)" || return 0
    [ "$size" -gt "$LOG_MAX_BYTES" ] || return 0
    tail -c "$((LOG_MAX_BYTES / 2))" -- "$file" 9>&- | tail -n +2 9>&- >"$file.tmp" && mv -f -- "$file.tmp" "$file"
}

log_line() {
    printf '[%(%Y-%m-%dT%H:%M:%S%z)T] %s\n' -1 "$1" >>"$LOG_FILE"
    trim_file "$LOG_FILE"
}

# 同じ理由を毎回は書かない(待ちの周期ごとに行が増えないように)。
LAST_STATE=""
log_state() {
    [ "$1" != "$LAST_STATE" ] || return 0
    LAST_STATE="$1"
    log_line "$1"
}

record() { # $1 = connected|disconnected|signal|odd, $2 = 刻(epoch。省けば今)
    local at="${2:-}"
    [ -n "$at" ] || printf -v at '%(%s)T' -1
    printf '%s\t%s\n' "$at" "$1" >>"$SIGNALS"
    trim_file "$SIGNALS"
}

# ---- 旗と宛先 ----

# on は素の on だけ(後ろの注記は可)。true・yes・ON・引用符つきは off(B と fleet_check も同じ読み)。
flag_on() {
    [ -f "$SETTINGS" ] && [ -r "$SETTINGS" ] || return 1
    awk '
        /^features:/ { inf = 1; next }
        inf && /^[^ #\t\r]/ { inf = 0 }
        inf && /^[ \t]+github_bell:/ { v = $0; sub(/^[ \t]+github_bell:/, "", v); found = v }
        END { exit(found ~ /^[ \t]+on([ \t]+#.*)?[ \t\r]*$/ ? 0 : 1) }
    ' "$SETTINGS" 2>/dev/null 9>&-
}

# 宛先を TOPIC に入れる。0=使える / 1=空 / 2=使えない字・指示の宛先と同じ
TOPIC=""
read_topic() {
    local main=""
    TOPIC="$(ntfy_secret_get "$BELL_KEY")" || TOPIC=""
    [ -n "$TOPIC" ] || return 1
    [[ "$TOPIC" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || { TOPIC=""; return 2; }
    main="$(ntfy_secret_get NTFY_TOPIC)" || main=""
    [ "$TOPIC" != "$main" ] || { TOPIC=""; return 2; }
    return 0
}

# ---- B の呼び(裏で。待たない)----

SYNC_PID=""
SYNC_PENDING=""
REQUEST_PIDS=()
REQUEST_PENDING=0
declare -A CALL_NAME=()
SPAWNED=""

spawn_checker() { # $1 = sync|request, $2 = source
    # setsid で離す(受け手の側の合図や終わりに巻き込まない)。標準入力は合図の流れゆえ渡さない。
    setsid -w timeout -k 5 "$CHECK_TIMEOUT" "${CHECKER[@]}" "$1" "--source=$2" </dev/null >/dev/null 2>&1 9>&- &
    SPAWNED=$!
    CALL_NAME[$SPAWNED]="$1 --source=$2"
}

# 終わった子の終了の値を拾い、失敗は 1 行残す。
harvest() { # $1 = pid
    local rc=0
    wait "$1" 2>/dev/null || rc=$?
    case "$rc" in
        0) ;;
        124 | 137)
            log_line "checker timed out: ${CALL_NAME[$1]:-?} (limit ${CHECK_TIMEOUT}s)"
            # B の走り手は、切られると読み残しの印を残して終わる。読む者が居なくなるので、もう 1 度呼ぶ。
            # 切れ続けても、時間切れ 1 つにつき多くて 1 回で、同時の request は REQUEST_MAX まで。旗が off なら呼ばない。
            if flag_on; then REQUEST_PENDING=1; fi
            ;;
        *) log_line "checker failed: ${CALL_NAME[$1]:-?} rc=$rc" ;;
    esac
    unset "CALL_NAME[$1]"
}

alive() { # $1 = pid
    local pid
    for pid in $(jobs -rp); do
        [ "$pid" != "$1" ] || return 0
    done
    return 1
}

# 終わった呼びを片づけ、待たせている呼びがあれば出す。行が届くたび・見直しのたびに打つ。
drain() {
    local pid still=()
    for pid in "${REQUEST_PIDS[@]}"; do
        if alive "$pid"; then still+=("$pid"); else harvest "$pid"; fi
    done
    REQUEST_PIDS=("${still[@]}")
    if [ -n "$SYNC_PID" ] && ! alive "$SYNC_PID"; then
        harvest "$SYNC_PID"
        SYNC_PID=""
    fi
    if [ -n "$SYNC_PENDING" ] && [ -z "$SYNC_PID" ]; then
        spawn_checker sync "$SYNC_PENDING"
        SYNC_PID="$SPAWNED"
        SYNC_PENDING=""
    fi
    if [ "$REQUEST_PENDING" -eq 1 ] && [ "${#REQUEST_PIDS[@]}" -lt "$REQUEST_MAX" ]; then
        spawn_checker request github_bell
        REQUEST_PIDS+=("$SPAWNED")
        REQUEST_PENDING=0
    fi
}

call_sync() { SYNC_PENDING="$1"; drain; }
call_request() { REQUEST_PENDING=1; drain; }

# ---- つなぎ ----

CONNECTED=0       # open を受けて、まだ切れていない
BOOTED=0          # 旗が on になってから boot を呼んだか(off で 0 へ戻す)

mark_disconnected() {
    local at="" now
    if [ "$CONNECTED" -eq 1 ]; then
        CONNECTED=0
        # 長く何も受けていない(PC が眠っていた等)時は、最後に行を受けた刻で書く。
        # 今の刻で書くと、受けていなかった間が「つながっていた」に見える。
        printf -v now '%(%s)T' -1
        [ -f "$ALIVE" ] && IFS= read -r at <"$ALIVE"
        [[ "$at" =~ ^[0-9]+$ ]] && ((now - at > STALL_SECONDS)) || at=""
        record disconnected "$at"
        log_line "disconnected"
    fi
}
# 前の回が disconnected を書けずに終わった(PC を落とした等)時は、最後に行を受けた刻で 1 行足す。
# 足さないと、落ちていた間が「つながっていた」に見える。
close_dangling_connection() {
    local last_kind="" last_at="" at kind alive_at=""
    [ -f "$SIGNALS" ] || return 0
    while IFS=$'\t' read -r at kind; do
        case "$kind" in
            connected | disconnected) last_kind="$kind" last_at="$at" ;;
        esac
    done <"$SIGNALS"
    [ "$last_kind" = "connected" ] || return 0
    [ -f "$ALIVE" ] && IFS= read -r alive_at <"$ALIVE"
    if [[ "$alive_at" =~ ^[0-9]+$ && "$last_at" =~ ^[0-9]+$ ]] && ((alive_at > last_at)); then
        last_at="$alive_at"
    fi
    printf '%s\tdisconnected\n' "$last_at" >>"$SIGNALS"
    log_line "the last run ended while connected: disconnected written at the last received line"
}

# この file が直っていて、構文が通るなら、入れ替わる。待たせている呼びは、入れ替わった後の boot が読む。
self_sum() { cksum <"$SELF" 2>/dev/null 9>&-; }
BAD_SUM="" # 構文が通らないと 1 度書いた版(見直しのたびに行が増えないように)
reload_if_changed() {
    local now_sum
    now_sum="$(self_sum)"
    [ -n "$now_sum" ] && [ "$now_sum" != "$SELF_SUM" ] || return 0
    if ! bash -n "$SELF" 2>/dev/null 9>&-; then
        [ "$now_sum" = "$BAD_SUM" ] || log_line "the script file changed but does not parse: keep running the old one"
        BAD_SUM="$now_sum"
        return 0
    fi
    log_line "the script file changed: reloading"
    exec bash "$SELF"
}

# 見直しの間の待ち。
pause() {
    sleep "$1" 9>&-
    drain
}

# 1 行 = 1 つの event。中身は読まない。
handle_line() {
    local line="$1" re='"event"[[:space:]]*:[[:space:]]*"([^"]*)"' event
    [[ "$line" =~ $re ]] || return 0
    event="${BASH_REMATCH[1]}"
    printf '%(%s)T\n' -1 >"$ALIVE"
    case "$event" in
        open)
            CONNECTED=1
            record connected
            log_line "connected"
            call_sync reconnect
            ;;
        keepalive) ;;
        message)
            # 今の指定(poll-id)では来ない形。来たら ntfy の動きが変わった印。合図としては扱う。
            record odd
            call_request
            ;;
        *)
            record signal
            call_request
            ;;
    esac
}

# 1 回つないで、切れるまで読む。旗が off になった・宛先が替わった時は自分から切る。
listen_once() {
    local topic="$1" line auth_args=()
    while IFS= read -r line; do
        [ -n "$line" ] && auth_args+=("$line")
    done < <(ntfy_get_auth_args 9>&-)

    # URL(名を含む)と認証は命令の行に載せず、-K の設定で渡す。
    # --speed-limit/--speed-time: STALL_SECONDS の間 1 byte/秒 を下回り続けたら curl が終わる。
    while IFS= read -r line; do
        handle_line "$line"
        drain
        flag_on || break
        read_topic || break
        [ "$TOPIC" = "$topic" ] || break
    done < <(exec curl -s --fail --no-buffer --connect-timeout "$CONNECT_TIMEOUT" \
        --speed-limit 1 --speed-time "$STALL_SECONDS" \
        -K <(ntfy_curl_config "$BELL_SERVER/$topic/json" "${auth_args[@]}") 2>/dev/null 9>&-)
}

main() {
    local RETRY_WAIT="$RETRY_MIN" CONNECTED_AT
    trap 'mark_disconnected; exit 129' HUP
    trap 'mark_disconnected; exit 130' INT
    trap 'mark_disconnected; exit 143' TERM
    SELF_SUM="$(self_sum)"
    log_line "listener started"
    close_dangling_connection

    while true; do
        drain
        if ! flag_on; then
            log_state "waiting: flag off"
            REQUEST_PENDING=0
            SYNC_PENDING=""
            BOOTED=0
            reload_if_changed
            pause "$IDLE_WAIT"
            continue
        fi
        if [ "$BOOTED" -eq 0 ]; then
            BOOTED=1
            call_sync boot
        fi
        read_topic
        case "$?" in
            0) ;;
            1)
                log_state "waiting: $BELL_KEY is empty"
                reload_if_changed
                pause "$IDLE_WAIT"
                continue
                ;;
            *)
                log_state "waiting: $BELL_KEY cannot be used (bad form, or same as NTFY_TOPIC)"
                reload_if_changed
                pause "$IDLE_WAIT"
                continue
                ;;
        esac

        log_state "subscribing"
        CONNECTED_AT=$SECONDS
        listen_once "$TOPIC"
        mark_disconnected
        # 短い切れが続く間は、間を倍にしていく(上限 RETRY_MAX)
        if ((SECONDS - CONNECTED_AT >= RETRY_STABLE)); then
            RETRY_WAIT="$RETRY_MIN"
        fi
        log_line "reconnecting in ${RETRY_WAIT}s"
        LAST_STATE=""
        pause "$RETRY_WAIT"
        reload_if_changed
        RETRY_WAIT=$((RETRY_WAIT * 2 < RETRY_MAX ? RETRY_WAIT * 2 : RETRY_MAX))
    done
}

# 1 つの塊で読ませる(走っている間に file が書き替わっても、続きを読みに行かない)。
{
    main "$@"
    exit
}
