#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
# ntfy Input Listener
# Streams messages from ntfy topic, writes to inbox YAML, wakes shogun.
# NOT polling — uses ntfy's streaming endpoint (long-lived HTTP connection).
# FR-066: ntfy認証対応 (Bearer token / Basic auth)
# cmd_213: topic/認証は ~/.config/multi-agent-shogun/secrets.env から読む。
#          topic・トークンの値はログ(stderr)に出さない。
# cmd_449: つなぎ直す時に since= を付け、落ちていた間・つなぎ直しの間の文を拾う。
#          最後に ntfy_inbox へ書けた文の id を logs/ntfy_listener.last_id(追われぬ)に残す。
#          id が無い・壊れておれば初回の形(since=12h。ntfy.sh の既定の預かり=12h の範囲内)。
# cmd_541: つながったまま何も来なくなる相手に気づく上限を付ける。ntfy は既定で 45 秒ごとに
#          keepalive を送る(docs.ntfy.sh の keepalive-interval)。3 回分より長く何も来なければ
#          切ってつなぎ直す。切れた間の文は since= で取り直す。すぐ切れる事が続く時は間を空ける。
# ═══════════════════════════════════════════════════════════════

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INBOX="$SCRIPT_DIR/queue/ntfy_inbox.yaml"
LOCKFILE="${INBOX}.lock"
CORRUPT_DIR="$SCRIPT_DIR/logs/ntfy_inbox_corrupt"
LAST_ID_FILE="$SCRIPT_DIR/logs/ntfy_listener.last_id"
FIRST_SINCE="12h"
CONNECT_TIMEOUT=30      # つながるまでの上限(秒)
STALL_SECONDS=150       # この秒の間 何も届かねば切る(keepalive 45 秒の 3 回分より長く)
RETRY_MIN=5             # つなぎ直しの初めの間(秒)
RETRY_MAX=60            # 短い切れが続く時の間の上限(秒)
RETRY_STABLE=60         # これ以上つながっていた後の切れは、間を RETRY_MIN へ戻す

# ntfy_auth.sh読み込み
# shellcheck source=../lib/ntfy_auth.sh
source "$SCRIPT_DIR/lib/ntfy_auth.sh"

# fail-loud: secrets.env が無い/NTFY_TOPIC が空なら理由(パスのみ)をstderrへ出して非0終了
TOPIC="$(ntfy_get_topic)" || { echo "[ntfy_listener] cannot start: topic unavailable" >&2; exit 1; }

# トピック名セキュリティ検証
ntfy_validate_topic "$TOPIC" || true

# Initialize inbox if not exists
if [ ! -f "$INBOX" ]; then
    echo "inbox:" > "$INBOX"
fi

# 認証引数を取得（設定がなければ空 = 後方互換）
AUTH_ARGS=()
while IFS= read -r line; do
    [ -n "$line" ] && AUTH_ARGS+=("$line")
done < <(ntfy_get_auth_args)

# 認証方式の表示用ラベル(値は出さない)
case "${AUTH_ARGS[0]:-}" in
    -H) AUTH_LABEL="token" ;;
    -u) AUTH_LABEL="basic" ;;
    *)  AUTH_LABEL="none" ;;
esac

# JSON field extractor (python3 — jq not available)
parse_json() {
    "$SCRIPT_DIR/.venv/bin/python3" -c "import sys,json; print(json.load(sys.stdin).get('$1',''))" 2>/dev/null
}

parse_tags() {
    "$SCRIPT_DIR/.venv/bin/python3" -c "import sys,json; print(','.join(json.load(sys.stdin).get('tags',[])))" 2>/dev/null
}

# 最後に受けた文の id を返す。file が無い・壊れている(ntfy の id の形でない)なら空=初回の形。
# id は URL に載るゆえ [A-Za-z0-9_-]{1,64} だけを通す。
read_last_id() {
    local id=""
    [ -f "$LAST_ID_FILE" ] && IFS= read -r id < "$LAST_ID_FILE" 2>/dev/null
    if [[ "$id" =~ ^[A-Za-z0-9_-]{1,64}$ ]]; then
        printf '%s' "$id"
    fi
    return 0
}

# id を file へ残す(別 file に書いて mv で置き替え)。ntfy_inbox へ書けた後にだけ呼ぶ。
save_last_id() {
    local id="$1" tmp
    [[ "$id" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || return 0
    mkdir -p "$(dirname "$LAST_ID_FILE")" 2>/dev/null || return 0
    tmp="${LAST_ID_FILE}.tmp.$$"
    if printf '%s\n' "$id" > "$tmp" 2>/dev/null && mv -f "$tmp" "$LAST_ID_FILE" 2>/dev/null; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    return 0
}

# 戻り値: 0=追記した / 1=失敗 / 3=同じ id が既に ntfy_inbox にある(二重を弾いた)
append_ntfy_inbox() {
    local msg_id="$1"
    local ts="$2"
    local msg="$3"

    (
        if command -v flock &>/dev/null; then
            flock -w 5 200 || exit 1
        else
            _ld="${LOCKFILE}.d"; _i=0
            while ! mkdir "$_ld" 2>/dev/null; do sleep 0.1; _i=$((_i+1)); [ $_i -ge 50 ] && exit 1; done
            trap "rmdir '$_ld' 2>/dev/null" EXIT
        fi
        NTFY_INBOX_PATH="$INBOX" \
        NTFY_CORRUPT_DIR="$CORRUPT_DIR" \
        MSG_ID="$msg_id" \
        MSG_TS="$ts" \
        MSG_TEXT="$msg" \
        "$SCRIPT_DIR/.venv/bin/python3" - << 'PY'
import datetime
import os
import shutil
import sys
import tempfile
import yaml

path = os.environ["NTFY_INBOX_PATH"]
corrupt_dir = os.environ.get("NTFY_CORRUPT_DIR", "")
entry = {
    "id": os.environ.get("MSG_ID", ""),
    "timestamp": os.environ.get("MSG_TS", ""),
    "message": os.environ.get("MSG_TEXT", ""),
    "status": "pending",
}

data = {}
parse_error = False

if os.path.exists(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            loaded = yaml.safe_load(f)
        if isinstance(loaded, dict):
            data = loaded
        elif loaded is None:
            data = {}
        else:
            parse_error = True
    except Exception:
        parse_error = True

if parse_error and os.path.exists(path):
    try:
        if corrupt_dir:
            os.makedirs(corrupt_dir, exist_ok=True)
            backup = os.path.join(
                corrupt_dir,
                f"ntfy_inbox_corrupt_{datetime.datetime.now().strftime('%Y%m%d_%H%M%S')}.yaml",
            )
            shutil.copy2(path, backup)
    except Exception:
        pass
    data = {}

items = data.get("inbox")
if not isinstance(items, list):
    items = []
# cmd_449: since= で同じ文が戻りうる。同じ id が既にあれば足さず exit 3 (bash 側が二重と読む)。
if entry["id"] and any(isinstance(i, dict) and i.get("id") == entry["id"] for i in items):
    sys.exit(3)
items.append(entry)
data["inbox"] = items

tmp_fd, tmp_path = tempfile.mkstemp(dir=os.path.dirname(path), suffix=".tmp")
try:
    with os.fdopen(tmp_fd, "w", encoding="utf-8") as f:
        yaml.safe_dump(
            data,
            f,
            default_flow_style=False,
            allow_unicode=True,
            sort_keys=False,
        )
    os.replace(tmp_path, path)
except Exception as e:
    try:
        os.unlink(tmp_path)
    except Exception:
        pass
    print(f"[ntfy_listener] failed to write inbox: {e}", file=sys.stderr)
    sys.exit(1)
PY
    ) 200>"$LOCKFILE"
}

echo "[$(date)] ntfy listener started — topic: <設定済み> (auth: $AUTH_LABEL)" >&2

RETRY_WAIT="$RETRY_MIN"

while true; do
    # cmd_449: つなぐたびに since を決める。id があれば since=<最後の id>、無ければ since=12h。
    LAST_ID="$(read_last_id)"
    if [ -n "$LAST_ID" ]; then
        SINCE="$LAST_ID"
        echo "[$(date)] subscribing (since: last message id)" >&2
    else
        SINCE="$FIRST_SINCE"
        echo "[$(date)] subscribing (since: $FIRST_SINCE)" >&2
    fi
    # Stream new messages (long-lived connection, blocks until message arrives)
    # --speed-limit/--speed-time: STALL_SECONDS の間 1 byte/秒 を下回り続けたら curl が終わる。
    CONNECTED_AT=$SECONDS
    curl -s --no-buffer --connect-timeout "$CONNECT_TIMEOUT" --speed-limit 1 --speed-time "$STALL_SECONDS" \
        "${AUTH_ARGS[@]}" "https://ntfy.sh/$TOPIC/json?since=$SINCE" 2>/dev/null | while IFS= read -r line; do
        # Skip keepalive pings and non-message events
        EVENT=$(echo "$line" | parse_json event)
        [ "$EVENT" != "message" ] && continue

        # Skip outbound messages (sent by our own scripts/ntfy.sh)
        TAGS=$(echo "$line" | parse_tags)
        echo "$TAGS" | grep -q "outbound" && continue

        # Extract message content
        MSG=$(echo "$line" | parse_json message)
        [ -z "$MSG" ] && continue

        MSG_ID=$(echo "$line" | parse_json id)
        TIMESTAMP=$(date "+%Y-%m-%dT%H:%M:%S%:z")

        echo "[$(date)] Received: $MSG" >&2

        # Append to inbox YAML (flock + atomic write; multiline-safe)
        append_ntfy_inbox "$MSG_ID" "$TIMESTAMP" "$MSG"
        APPEND_RC=$?
        if [ "$APPEND_RC" -eq 3 ]; then
            # 同じ id が既に ntfy_inbox にある(since= の取り直し)。足さず・起こさず、id だけ進める。
            echo "[$(date)] [ntfy_listener] duplicate message id skipped" >&2
            save_last_id "$MSG_ID"
            continue
        elif [ "$APPEND_RC" -ne 0 ]; then
            # 書けておらぬ文では id を進めぬ。同じ流れで次の文 B を書いて id が B へ進むと、
            # 書けなかった文 A を取りこぼす。ゆえに流れを断ち(break)、5 秒の後に
            # 最後に書けた id から since= でつなぎ直して A から受け直す。
            echo "[$(date)] [ntfy_listener] WARNING: failed to append ntfy_inbox entry; reconnecting from last stored id" >&2
            break
        fi
        # ntfy_inbox へ書けた後にだけ id を進める
        save_last_id "$MSG_ID"

        # Auto-reply removed — shogun replies directly after processing.

        # Wake shogun via inbox (ntfy処理は将軍が直接受信)
        bash "$SCRIPT_DIR/scripts/inbox_write.sh" shogun \
            "ntfyから新しいメッセージ受信。queue/ntfy_inbox.yaml を確認し処理せよ。" \
            ntfy_received ntfy_listener
    done

    # Connection dropped or stalled — reconnect after a pause that grows while drops keep coming
    if (( SECONDS - CONNECTED_AT >= RETRY_STABLE )); then
        RETRY_WAIT="$RETRY_MIN"
    fi
    echo "[$(date)] Connection lost, reconnecting in ${RETRY_WAIT}s..." >&2
    sleep "$RETRY_WAIT"
    RETRY_WAIT=$(( RETRY_WAIT * 2 < RETRY_MAX ? RETRY_WAIT * 2 : RETRY_MAX ))
done
