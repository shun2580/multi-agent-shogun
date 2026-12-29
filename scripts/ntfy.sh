#!/usr/bin/env bash
# SayTask通知 — ntfy.sh経由でスマホにプッシュ通知
# FR-066: ntfy認証対応 (Bearer token / Basic auth)
# cmd_213: topic/認証は ~/.config/multi-agent-shogun/secrets.env (SHOGUN_SECRETS_FILEで上書き可)
#          から読む。topic値は画面にもlogs/ntfy.logにも出さない。

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ntfy_auth.sh読み込み
# shellcheck source=../lib/ntfy_auth.sh
source "$SCRIPT_DIR/lib/ntfy_auth.sh"

# fail-loud: secrets.env が無い/NTFY_TOPIC が空なら理由(パスのみ)をstderrへ出して非0終了
# (サイレントに通知が消える状態を作らない)
TOPIC="$(ntfy_get_topic)" || exit 1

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
HTTP_STATUS=$(curl -s -o /dev/null -w "%{http_code}" \
    --connect-timeout 5 --max-time 10 \
    -K <(ntfy_curl_config "https://ntfy.sh/$TOPIC" "${AUTH_ARGS[@]}") \
    -H "Tags: outbound" \
    --data-raw "$1" 2>/dev/null)
CURL_EXIT=$?

if [ $CURL_EXIT -ne 0 ]; then
    echo "[$TIMESTAMP] FAIL (curl error=$CURL_EXIT) msg=$MSG_SUMMARY" >> "$LOG_FILE"
    echo "ntfy送信失敗: curl exit=$CURL_EXIT" >&2
    exit 1
fi

if [[ "$HTTP_STATUS" != 2* ]]; then
    echo "[$TIMESTAMP] FAIL (HTTP $HTTP_STATUS) msg=$MSG_SUMMARY" >> "$LOG_FILE"
    echo "ntfy送信失敗: HTTP status=$HTTP_STATUS" >&2
    exit 1
fi

echo "[$TIMESTAMP] OK (HTTP $HTTP_STATUS) msg=$MSG_SUMMARY" >> "$LOG_FILE"
