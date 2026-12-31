#!/usr/bin/env bash
# SayTask通知 — ntfy.sh経由でスマホにプッシュ通知
# FR-066: ntfy認証対応 (Bearer token / Basic auth)
# cmd_213: topic/認証は ~/.config/multi-agent-shogun/secrets.env (SHOGUN_SECRETS_FILEで上書き可)
#          から読む。topic値は画面にもlogs/ntfy.logにも出さない。

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ntfy_auth.sh読み込み
# shellcheck source=../lib/ntfy_auth.sh
source "$SCRIPT_DIR/lib/ntfy_auth.sh"

# cmd_556: Slack にも送る。旗 features.slack_send が素の on の時だけで、off なら送りの形は変わらない。
# 使い方: ntfy.sh "<本文>" [--no-slack] [--ref=<lr_id>]   本文は 1 つ目の引数のまま。
#   --no-slack  Slack へ回さない / --ref  その件のスレッドが知らせを兼ねる
NO_SLACK=0
SLACK_REF=""
# 前に置いた形(--no-slack "本文")でも、本文を取り違えない
while [ "$#" -ge 2 ]; do
    case "$1" in
        --no-slack) NO_SLACK=1; shift ;;
        --ref=lr_*) SLACK_REF="${1#--ref=}"; shift ;;
        *) break ;;
    esac
done
for arg in "${@:2}"; do
    case "$arg" in
        --no-slack) NO_SLACK=1 ;;
        --ref=lr_*) SLACK_REF="${arg#--ref=}" ;;
    esac
done

# 0 = features.<名> が素の on。読みは scripts/slack_api.py の flags() と同じ(他の字・欄なし・読めないは off)。
# file を名指して読み、標準入力には触れない(呼び手の while read を食わない)。
slack_flag() {
    local file="${SLACK_SETTINGS_FILE:-$SCRIPT_DIR/config/settings.yaml}"
    [ -f "$file" ] && [ -r "$file" ] || return 1
    [ "$(awk -v want="$1" '
        BEGIN { indent = -1 }
        { sub(/\r$/, "") }
        /^[ \t]*$/ || /^[ \t]*#/ { next }
        /^[^ \t]/ { inside = ($0 ~ /^features:[ \t]*(#.*)?$/); indent = -1; next }
        !inside { next }
        {
            match($0, /^[ \t]*/); depth = RLENGTH
            if (indent < 0) indent = depth
            if (depth != indent) next
            rest = substr($0, depth + 1)
            if (index(rest, want ":") != 1) next
            v = substr(rest, length(want) + 2)
            if (v != "" && v !~ /^[ \t]/) next
            sub(/[ \t]#.*$/, "", v); gsub(/^[ \t]+|[ \t]+$/, "", v)
            value = v
        }
        END { print value }
    ' "$file" 2>/dev/null)" = on ]
}

SLACK_ON=0
if [ "$NO_SLACK" -eq 0 ] && slack_flag slack_send; then SLACK_ON=1; fi

# fail-loud: secrets.env が無い/NTFY_TOPIC が空なら理由(パスのみ)をstderrへ出して非0終了
# (サイレントに通知が消える状態を作らない)
# 旗が on なら、ntfy の宛先が無くても Slack は試してから終わる
TOPIC="$(ntfy_get_topic)" || { [ "$SLACK_ON" -eq 1 ] || exit 1; TOPIC=""; }

# 送信抑止(dry-run)判定 (cmd_119/cmd_117欠陥2、cmd_122で設計反転):
# - 明示指定: NTFY_DRY_RUN=1 (または true)
# - 既存の隔離テスト環境マーカーを継承した場合の自動抑止
#   (preflight_check.sh/inbox_watcher.shのテストが実プロセスとして本スクリプトを
#    起動すると、export済みのこれらの変数は子プロセスへそのまま継承される)
DRY_RUN=0
case "${NTFY_DRY_RUN:-}" in
  1|true|TRUE|True) DRY_RUN=1 ;;
esac
if [ "${__PREFLIGHT_TESTING__:-}" = "1" ] || [ "${__INBOX_WATCHER_TESTING__:-}" = "1" ]; then
  DRY_RUN=1
fi

# cmd_122: 実行コンテキスト判定(列挙方式→既定抑止方式への反転)。
# 背景: 上記のマーカー列挙方式は、マーカーを立てない新しいテスト経路が
# 増えるたびに既定で漏れる。実例: yaml_guardの隔離セッション試験(mktemp -dで
# 作った一時プロジェクトへcdして実行)がどちらのマーカーも立てないまま
# 本番のscripts/ntfy.shを直接叩き、fail-open警報が本番ntfyトピックへ実送信
# された(2026-07-27 21:53、logs/ntfy.log参照)。この試験ではNTFY_SCRIPT自体は
# 常に本番リポジトリ実体を指す(pretooluse_yaml_guard.shのSCRIPT_DIRはBASH_SOURCE
# 由来で不変)ため、ntfy.sh自身の設置場所チェックでは検知できない。異常の実体は
# 「呼び出し元のカレントディレクトリが本番リポジトリの外にある」ことなので、
# 判定基準もそこに置く: CWDが本番リポジトリ(SCRIPT_DIR)配下でなければ、
# マーカーの有無を問わず既定でdry-runとする(列挙方式→包含方式への反転)。
CALLER_CWD="$(pwd)"
case "$CALLER_CWD" in
  "$SCRIPT_DIR"|"$SCRIPT_DIR"/*) ;;
  *) DRY_RUN=1 ;;
esac

# 認証引数を取得（設定がなければ空 = 後方互換）
AUTH_ARGS=()
while IFS= read -r line; do
    [ -n "$line" ] && AUTH_ARGS+=("$line")
done < <(ntfy_get_auth_args)

LOG_FILE="$SCRIPT_DIR/logs/ntfy.log"
mkdir -p "$SCRIPT_DIR/logs"
TIMESTAMP=$(date '+%Y-%m-%dT%H:%M:%S')
MSG_SUMMARY="${1:0:80}"

if [ "$DRY_RUN" -eq 1 ]; then
    echo "[$TIMESTAMP] DRY-RUN (no send) msg=$MSG_SUMMARY" >> "$LOG_FILE"
    exit 0
fi

# cmd_541: 時間の上限。網が詰まっても呼び手の待ちの上限より先に返る(時間切れは curl の終了 28 で下の失敗になる)。
# URL(topic を含む)と認証は命令の行に載せず、-K の設定で渡す。
# 本文は --data-raw で字のまま送る(-d は @ で始まる本文をその名の file と読む)。
# $1 = 全体の上限の秒 / $2 = 本文。0 = 届いた。
ntfy_send() {
    HTTP_STATUS=$(curl -s -o /dev/null -w "%{http_code}" \
        --connect-timeout 5 --max-time "$1" \
        -K <(ntfy_curl_config "https://ntfy.sh/$TOPIC" "${AUTH_ARGS[@]}") \
        -H "Tags: outbound" \
        --data-raw "$2" 2>/dev/null)
    CURL_EXIT=$?

    if [ $CURL_EXIT -ne 0 ]; then
        echo "[$TIMESTAMP] FAIL (curl error=$CURL_EXIT) msg=$MSG_SUMMARY" >> "$LOG_FILE"
        echo "ntfy送信失敗: curl exit=$CURL_EXIT" >&2
        return 1
    fi

    if [[ "$HTTP_STATUS" != 2* ]]; then
        echo "[$TIMESTAMP] FAIL (HTTP $HTTP_STATUS) msg=$MSG_SUMMARY" >> "$LOG_FILE"
        echo "ntfy送信失敗: HTTP status=$HTTP_STATUS" >&2
        return 1
    fi

    echo "[$TIMESTAMP] OK (HTTP $HTTP_STATUS) msg=$MSG_SUMMARY" >> "$LOG_FILE"
}

if [ "$SLACK_ON" -ne 1 ]; then
    ntfy_send 10 "$1"
    exit $?
fi

# ここから下は旗 slack_send が on の時だけ(cmd_556)。全体を 12 秒の内に収める(呼び手に 15 秒で切る物が在る)。
# 本文は Slack の側へ標準入力で渡す(命令の行に載せない)。
slack_post() {   # $1 = 上限の秒 / 残り = slack_post.py の引数
    timeout -k 1 "$1" python3 -I "$SCRIPT_DIR/scripts/slack_post.py" "${@:2}"
}

BODY="$1"
# 秘密の値と同じ字が在れば、両方へ代わりの字を出す。判じられない時は今までどおりの本文(急ぎを失わない)。
SLACK_BLOCKED=0
REPLACEMENT="$(printf '%s' "$BODY" | timeout -k 0.5 1 python3 -I "$SCRIPT_DIR/scripts/slack_post.py" check 2>/dev/null)"
if [ $? -eq 3 ] && [ -n "$REPLACEMENT" ]; then
    SLACK_BLOCKED=1
    BODY="$REPLACEMENT"
    MSG_SUMMARY="${BODY:0:80}"
fi

URGENT=0
case "$BODY" in 🚨*|❌*|🛑*|⚠*) URGENT=1 ;; esac
[ "$SLACK_BLOCKED" -eq 0 ] || URGENT=1

SLACK_ARGS=(notice)
[ "$URGENT" -eq 1 ] && SLACK_ARGS+=(--urgent)
[ -n "$SLACK_REF" ] && [ "$SLACK_BLOCKED" -eq 0 ] && SLACK_ARGS+=("--ref=$SLACK_REF")

if [ "$URGENT" -eq 1 ] || ! slack_flag slack_main; then
    # 両方へ。Slack を先に裏で起こし、ntfy が成れば待たずに返る。呼び手の pipe と錠は持ち越さない。
    (
        for fd in /proc/"$BASHPID"/fd/*; do   # 番号が 10 以上の錠も閉じる
            fd="${fd##*/}"
            case "$fd" in *[!0-9]*) continue ;; esac   # /proc の無い機械では何も閉じない
            [ "$fd" -le 2 ] || eval "exec $fd>&-"
        done
        printf '%s' "$BODY" | slack_post 9 "${SLACK_ARGS[@]}"
    ) </dev/null >/dev/null 2>&1 &
    SLACK_PID=$!
    if [ -n "$TOPIC" ] && ntfy_send 10 "$BODY"; then
        exit 0
    fi
    wait "$SLACK_PID" && exit 0
    exit 1
fi

# ふだんの知らせは Slack だけ。届かなければ ntfy へ。
if printf '%s' "$BODY" | slack_post 4 "${SLACK_ARGS[@]}" >/dev/null 2>&1; then
    echo "[$TIMESTAMP] OK (slack) msg=$MSG_SUMMARY" >> "$LOG_FILE"
    exit 0
fi
[ -n "$TOPIC" ] || exit 1
ntfy_send 5 "$BODY"
