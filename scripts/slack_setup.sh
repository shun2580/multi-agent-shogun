#!/usr/bin/env bash
# slack_setup.sh — Slack の窓口の鍵を、秘密の設定の file に足す (cmd_556)
#
# 使い方(持ち主が、素の Ubuntu の端末で打つ。tmux の外):
#   bash scripts/slack_setup.sh                    鍵 2 つを受けて確かめ、5 つの欄を足し、続けて名乗りの試し
#   bash scripts/slack_setup.sh --renew            入れ直す(先に y を聞く)
#   bash scripts/slack_setup.sh --trial            名乗りの試しだけをする
#   bash scripts/slack_setup.sh --check            値を出さずに、足りているか・つながるかを見る
#   bash scripts/slack_setup.sh --copy-manifest [trial]  アプリの設定を JSON にしてクリップボードに写す
#   bash scripts/slack_setup.sh --remove-hint      鍵が漏れた時にする事を出す
#
# 足す欄: SLACK_BOT_TOKEN・SLACK_APP_TOKEN・SLACK_OWNER_USER_ID・SLACK_TEAM_ID・SLACK_CHANNEL_ID
# 守り(scripts/github_bell_setup.sh と同じ型):
#   - 鍵を受ける打ち方は、端末の上だけ。パイプ・file・tmux・screen の中では何もせず止まる。
#   - 鍵は画面に映さずに受ける。値と番号を、外の命令の引数・環境変数に渡さない(呼び口へは標準入力)。
#   - 記録(ログ)に値を書かない。控えの写しを残さない。set -x は切る。
#   - 今ある行は 1 byte も変えない。同じ置き場の一時の file を作ってから置き換える。
#   - Slack で確かめ終わる前に止まったら、何も足さない。
#   - 自分のほかに人が見える Slack の場所では、何も足さず、試しの鍵も聞かずに止まる(--check は NG を出す)。
#   - 試し用の利用者の鍵 (xoxp-) は file に書かず、使ったらすぐ無効にする。
#     試しの途中で止まる時 (Ctrl-C・TERM・HUP) は、shogun-trial を消す案内を出し、鍵の無効化も試みる。
{ set +x +v +a; } 2>/dev/null
set -uo pipefail
export LC_ALL=C
umask 077

readonly KEYS=(SLACK_BOT_TOKEN SLACK_APP_TOKEN SLACK_OWNER_USER_ID SLACK_TEAM_ID SLACK_CHANNEL_ID)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly API="$SCRIPT_DIR/scripts/slack_setup_api.py"
# 受けの部品は本陣の .venv の python の版に合わせて入る(scripts/slack_env_setup.sh)。同じ python で呼ぶ
PY="$SCRIPT_DIR/.venv/bin/python3"
[ -x "$PY" ] || PY="python3"
readonly PY
readonly RESULT="$SCRIPT_DIR/logs/slack/identity_trial.json"

# 呼び手の環境に同じ名が在ると export の印が残るので、先に外す
unset S_BOT S_APP S_USER S_OWNER S_TEAM S_CHANNEL SECRET OLD OUT

say() { printf '%s\n' "$1"; }
stop() {
    printf '止めました: %s\n' "$1" >&2
    exit 1
}
usage() {
    say "使い方: bash scripts/slack_setup.sh [--renew | --trial | --check | --copy-manifest [trial] | --remove-hint]"
}

MODE="create"
WHICH="main"
case "${1:-}" in
    "") [ "$#" -eq 0 ] || { usage >&2; exit 2; } ;;
    --renew) MODE="renew" ;;
    --trial) MODE="trial" ;;
    --check) MODE="check" ;;
    --remove-hint) MODE="hint" ;;
    --copy-manifest)
        MODE="manifest"
        if [ "$#" -eq 2 ] && [ "$2" = "trial" ]; then WHICH="trial"; set -- "$1"; fi
        ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { usage >&2; exit 2; }

# ---------------------------------------------------------------- 値を扱わない打ち方

remove_hint() {
    printf '%s\n' \
        "鍵が漏れたと思ったら、次の順にしてください。画面の字は少し違うかもしれません。" \
        "" \
        "1. https://api.slack.com/apps を開き、アプリ shogun を選ぶ。" \
        "2. いちばん確かな止め方: Basic Information の下の Delete App で、アプリを消す。鍵は 2 つとも使えなくなります。" \
        "3. アプリを残す場合:" \
        "   - xoxb- の鍵: OAuth & Permissions で Revoke(無効にする)してから、入れ直す(Reinstall)。" \
        "   - xapp- の鍵: Basic Information の App-Level Tokens でその鍵を開き、Revoke(または Delete)して作り直す。" \
        "4. 試しのアプリ shogun-trial が残っていれば、Delete App で消す。" \
        "5. 陣に「Slack の鍵が漏れた」とだけ伝える(値は貼らない)。陣は Slack の旗を off にします。" \
        "6. 作り直した鍵は、この端末で bash scripts/slack_setup.sh --renew で入れ直す。" \
        "7. 心配なら Slack のパスワードも変える。"
}

copy_manifest() {
    local src="$SCRIPT_DIR/config/slack-app-manifest.yaml" name="shogun" body
    if [ "$WHICH" = "trial" ]; then
        src="$SCRIPT_DIR/config/slack-trial-app-manifest.yaml"
        name="shogun-trial"
    fi
    [ -r "$src" ] || stop "アプリの設定の file がありません: $src"
    [ -r "$API" ] || stop "scripts/slack_setup_api.py がありません。何もしていません。"
    # 正本は YAML。貼り先の欄が JSON で開くので、JSON に直して写す。直せない時は呼び口が訳を 1 行出す
    body="$("$PY" -I -X utf8 "$API" manifest "$src")" || exit 1
    if command -v clip.exe >/dev/null 2>&1 && printf '%s\n' "$body" | clip.exe; then
        say "アプリ $name の設定を、クリップボードに写しました。ブラウザの JSON の欄で、全部を消してから Ctrl+V で貼ってください。"
    else
        say "クリップボードに写せないので、下に出します。--- の間の行を全部コピーしてください。"
        printf -- '---\n%s\n---\n' "$body"
    fi
}

case "$MODE" in
    hint) remove_hint; exit 0 ;;
    manifest) copy_manifest; exit 0 ;;
esac

# ---- 画面の確かめ(鍵を受ける打ち方だけ。設定の file に触れる前に)----
if [ "$MODE" != "check" ]; then
    again="cd $SCRIPT_DIR && bash scripts/slack_setup.sh${1:+ $1}"
    in_mux=0
    [ -n "${TMUX:-}" ] && in_mux=1
    [ -n "${STY:-}" ] && in_mux=1
    case "${TERM:-}" in tmux* | screen*) in_mux=1 ;; esac
    if [ "$in_mux" -eq 1 ]; then
        printf '%s\n' \
            "止めました: tmux(陣の画面)の中では打てません。画面の写しが取れるためです。何もしていません。" \
            "Windows のメニューから Ubuntu を新しく開き、tmux に入らずに次の 1 行を打ってください。" \
            "  $again" >&2
        exit 1
    fi
    if [ ! -t 0 ] || [ ! -t 1 ]; then
        printf '%s\n' \
            "止めました: 端末に直に打てない・出せない打ち方です。何もしていません。" \
            "素の Ubuntu の端末で、後ろに | や > や < を付けずに次の 1 行を打ってください。" \
            "  $again" >&2
        exit 1
    fi
fi

# shellcheck source=../lib/ntfy_auth.sh
source "$SCRIPT_DIR/lib/ntfy_auth.sh" || stop "lib/ntfy_auth.sh を読めません。何もしていません。"
[ -r "$API" ] || stop "scripts/slack_setup_api.py がありません。何もしていません。"

# ---- 設定の file の確かめ ----
FILE="$(ntfy_secrets_file)"
if [ -L "$FILE" ]; then
    # リンクは保ち、リンクの先を置き換える
    FILE="$(realpath -e -- "$FILE" 2>/dev/null)" || stop "設定の file のリンクの先がありません。何もしていません。"
fi
[ -e "$FILE" ] || stop "設定の file がありません: $FILE (何も作っていません。陣に知らせてください)"
[ -f "$FILE" ] || stop "設定の file が普通の file ではありません: $FILE (何もしていません)"
[ -O "$FILE" ] || stop "設定の file の持ち主が、今の利用者と違います: $FILE (何もしていません)"
[ -r "$FILE" ] || stop "設定の file を読めません: $FILE (何もしていません)"
DIR="$(dirname -- "$FILE")"

secret_of() { ntfy_secret_get "$1" "$FILE"; }
S_BOT="$(secret_of SLACK_BOT_TOKEN)" || S_BOT=""
S_APP="$(secret_of SLACK_APP_TOKEN)" || S_APP=""
S_OWNER="$(secret_of SLACK_OWNER_USER_ID)" || S_OWNER=""
S_TEAM="$(secret_of SLACK_TEAM_ID)" || S_TEAM=""
S_CHANNEL="$(secret_of SLACK_CHANNEL_ID)" || S_CHANNEL=""
present=0
for v in "$S_BOT" "$S_APP" "$S_OWNER" "$S_TEAM" "$S_CHANNEL"; do
    [ -n "$v" ] && present=$((present + 1))
done

# ---------------------------------------------------------------- --check

if [ "$MODE" = "check" ]; then
    bad=0
    shape() { # $1=鍵名 $2=値 $3=形
        if [ -z "$2" ]; then
            say "NG  $1 (ありません)"
            bad=1
        elif [[ ! "$2" =~ $3 ]]; then
            say "NG  $1 (形が違います)"
            bad=1
        else
            say "OK  $1 (あります)"
        fi
    }
    shape SLACK_BOT_TOKEN "$S_BOT" '^xoxb-[A-Za-z0-9-]+$'
    shape SLACK_APP_TOKEN "$S_APP" '^xapp-[A-Za-z0-9-]+$'
    shape SLACK_OWNER_USER_ID "$S_OWNER" '^[UW][A-Z0-9]+$'
    shape SLACK_TEAM_ID "$S_TEAM" '^T[A-Z0-9]+$'
    shape SLACK_CHANNEL_ID "$S_CHANNEL" '^D[A-Z0-9]+$'
    perm="$(stat -c %a -- "$FILE")"
    if ((8#$perm & 8#177)); then
        say "注意: 設定の file の権が $perm で、600 より広くなっています。"
    fi
    if [ "$bad" -ne 0 ]; then
        say "足りない・違う欄があるので、Slack へはつないでいません。"
        exit 1
    fi
    printf '%s\n' "$S_BOT" "$S_APP" "$S_OWNER" "$S_TEAM" "$S_CHANNEL" | "$PY" -I -X utf8 "$API" check
    exit $?
fi

# ---------------------------------------------------------------- 鍵を受ける打ち方

[ -w "$FILE" ] || stop "設定の file に書けません: $FILE (何もしていません)"
[ -w "$DIR" ] || stop "設定の file の置き場に書けません: $DIR (何もしていません)"

# 名乗りの試しに使う公式の部品。鍵を聞く前に確かめる(途中で止めて、手をやり直させない)
"$PY" -I -X utf8 "$API" sdk 2>/dev/null ||
    stop "受けの部品(slack-sdk)がまだ入っていません。先に bash scripts/slack_env_setup.sh を打つか、陣に知らせてください。何もしていません。"

# 同時に 2 つ打っても片方だけが動く(置き場の dir を錠にする。錠の file は作らない)
exec {LOCK_FD}<"$DIR" || stop "置き場を開けません: $DIR"
flock -n "$LOCK_FD" || stop "設定の file を書くスクリプトがもう 1 つ動いています。そちらが終わってから打ってください。"

size_all="$(wc -c <"$FILE")"
size_text="$(tr -d '\000' <"$FILE" | wc -c)"
[ "$size_all" = "$size_text" ] || stop "設定の file に文字でない byte があります。何もしていません。陣に知らせてください。"

# 前の回が途中で落ちて残った一時の file(秘密の値の写し)を消す
for leftover in "$DIR"/.slack_setup.*; do
    if [ -f "$leftover" ]; then rm -f -- "$leftover"; fi
done

perm="$(stat -c %a -- "$FILE")"
if ((8#$perm & 8#177)); then
    say "注意: 設定の file の権が $perm で、600 より広くなっています(直していません)。"
fi

STTY_SAVED="$(stty -g)" || stop "端末の設定を読めません。何もしていません。"
TMP=""
TRIAL_OPEN=0 # 試しの鍵を聞き始めてから、呼び口が終わるまで 1
drain_input() { # 貼り付けの残りが、後で打つ欄(端末の履歴)へ流れないように捨てる
    local junk=""
    while IFS= read -r -t 0.05 junk; do :; done
}
# 試しの途中で止まった時の後始末。案内を先に出し、鍵を受け取っていれば無効にする呼びも試みる
# (呼び口が既に無効にしていても、もう一度呼んで困らない)。鍵は標準入力でだけ渡す。
close_trial() {
    local key="${S_USER:-}"
    # 貼った直後は、まだ S_USER へ移す前のことがある
    if [ -z "$key" ] && [[ "${SECRET:-}" == xoxp-* ]]; then key="$SECRET"; fi
    printf '%s\n' "" \
        "!!! 試しの途中で止まりました。https://api.slack.com/apps で shogun-trial を開き、Delete App で消してください。"
    [ -n "$key" ] || return 0
    say "試し用の鍵を無効にする呼びも試します。少し待ってください…"
    printf '%s\n' "$key" | "$PY" -I -X utf8 "$API" revoke
}
cleanup() {
    trap '' HUP INT TERM # 後始末の途中の 2 度目の信号で、案内を落とさない
    if [ -n "$TMP" ] && [ -f "$TMP" ]; then rm -f -- "$TMP"; fi
    drain_input 2>/dev/null
    stty "$STTY_SAVED" 2>/dev/null
    if [ "$TRIAL_OPEN" -eq 1 ]; then close_trial; fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# 鍵を聞く前に貼られても映らないように、ここで映しを切る
stty -echo

# $1=欲しい頭の字 $2=欄の呼び名。結果は SECRET。空の Enter は「やめる」(戻り値 1)
ask_secret() {
    local want="$1" label="$2" line="" try
    SECRET=""
    for try in 1 2 3; do
        printf '%s を貼って Enter を押してください(画面には何も出ません。やめる時は、何も貼らずに Enter): ' "$label"
        line=""
        IFS= read -r line || line=""
        printf '\n'
        line="${line//$'\e[200~'/}"
        line="${line//$'\e[201~'/}"
        line="${line//[[:space:]]/}"
        [ -n "$line" ] || return 1
        if [[ "$line" == "$want"-* && "$line" =~ ^[A-Za-z0-9-]{13,300}$ ]]; then
            SECRET="$line"
            say "受け取りました。"
            return 0
        fi
        case "$line" in
            "$want"-*) say "途中で切れているか、余分な字が混じっています。コピーのボタンで写して、もう一度。" ;;
            xoxb-*) say "それは bot の鍵(xoxb- で始まる方)です。ここには $want- で始まる鍵を貼ってください。" ;;
            xapp-*) say "それは app の鍵(xapp- で始まる方)です。ここには $want- で始まる鍵を貼ってください。" ;;
            xoxp-*) say "それは試し用の鍵(xoxp- で始まる方)です。ここには $want- で始まる鍵を貼ってください。" ;;
            *) say "鍵の形ではありません。$want- で始まる鍵を貼ってください。" ;;
        esac
    done
    return 1
}

ask_yes() { # $1=問い → y の時だけ 0
    local answer=""
    drain_input
    stty "$STTY_SAVED"
    printf '%s [y なら y と Enter]: ' "$1"
    IFS= read -r answer || answer=""
    stty -echo
    [ "$answer" = "y" ] || [ "$answer" = "Y" ]
}

field_of() { # $1=名 $2=呼び口の出力(名=値 の行)。here-string は使わない(一時の file になる版の bash が在る)
    local rest="$2"$'\n' line=""
    while [ -n "$rest" ]; do
        line="${rest%%$'\n'*}"
        rest="${rest#*$'\n'}"
        if [ "${line%%=*}" = "$1" ]; then
            printf '%s' "${line#*=}"
            return 0
        fi
    done
    return 1
}

run_trial() {
    printf '%s\n' \
        "" \
        "―― 名乗りの試し ――" \
        "ほかのアプリがあなたの名前で書いた文を、見分けられるかを 1 回だけ確かめます。" \
        "試し用のアプリ shogun-trial の User OAuth Token(xoxp- で始まる)を使います。" \
        "この鍵は file に残さず、使った直後に無効にします。試しをしない時は、何も貼らずに Enter。"
    # 鍵を受け取る前に立てる(受け取った直後の信号との間に、隙間を作らない)
    TRIAL_OPEN=1
    if ! ask_secret xoxp "試し用の鍵"; then
        TRIAL_OPEN=0
        say "試しは飛ばしました。後でするには: bash scripts/slack_setup.sh --trial"
        return 1
    fi
    S_USER="$SECRET"
    SECRET=""
    printf '%s\n' "$S_USER" "$S_BOT" "$S_APP" "$S_OWNER" "$S_TEAM" "$S_CHANNEL" | "$PY" -I -X utf8 "$API" trial "$RESULT"
    local rc=$?
    # 0・1・3 は呼び口が終わりまで走り、無効にできたかを画面に出した。ほかは後始末が引き受ける
    case "$rc" in 0 | 1 | 3) TRIAL_OPEN=0; S_USER="" ;; esac
    say "終わったら https://api.slack.com/apps で shogun-trial を開き、Delete App で消してください。"
    return "$rc"
}

finish_note() {
    printf '%s\n' \
        "" \
        "この後にすること:" \
        " 1. クリップボードに別の字(何でもよい)をコピーして、鍵を上書きする。Win+V の履歴を使っていれば「すべてクリア」。" \
        " 2. この端末で clear と打つ。"
}

if [ "$MODE" = "trial" ]; then
    [ "$present" -eq 5 ] || stop "先に何も付けずに打って、鍵を入れてください。試しはしていません。"
    # 鍵を入れた後で人が増えていないかを、試し用の鍵を聞く前に見る
    printf '%s\n' "$S_BOT" | "$PY" -I -X utf8 "$API" alone
    rc=$?
    [ "$rc" -ne 4 ] || exit 1
    [ "$rc" -eq 0 ] || stop "Slack で確かめられなかったので、試しはしていません。上の NG の行を陣に伝えてください(値は貼らない)。"
    run_trial
    rc=$?
    finish_note
    exit "$rc"
fi

if [ "$present" -eq 5 ]; then
    if [ "$MODE" != "renew" ]; then
        say "設定済みです。何も変えていません。"
        say "確かめる: bash scripts/slack_setup.sh --check   入れ直す: --renew   試しだけ: --trial"
        exit 0
    fi
    if ! ask_yes "今の Slack の欄を入れ直しますか"; then
        say "やめました。何も変えていません。"
        exit 0
    fi
fi

say "Slack の鍵を 2 つ受けて、Slack に確かめてから設定の file に足します。"
ask_secret xoxb "1 つ目: Bot User OAuth Token(xoxb- で始まる)" || stop "鍵を受け取れないので、何も足していません。"
S_BOT="$SECRET"
ask_secret xapp "2 つ目: App-Level Token(xapp- で始まる)" || stop "鍵を受け取れないので、何も足していません。"
S_APP="$SECRET"
SECRET=""

explain_ng() {
    printf '%s\n' \
        "Slack で確かめられなかったので、何も足していません。上の NG の行を陣に伝えてください(値は貼らない)。" \
        "よくある形: invalid_auth = 鍵の写し間違い / missing_scope = アプリの設定の貼り忘れ / unreachable = 網につながらない" >&2
    exit 1
}

say "Slack に確かめています…"
# 終了 4 (ほかの人が見える)は、呼び口が訳を出し終えている。別の原因の案内は足さない
OUT="$(printf '%s\n' "$S_BOT" "$S_APP" | "$PY" -I -X utf8 "$API" prepare)" || { [ "$?" -ne 4 ] || exit 1; explain_ng; }
S_TEAM="$(field_of team_id "$OUT")" || S_TEAM=""
S_OWNER="$(field_of owner_id "$OUT")" || S_OWNER=""
owner_name="$(field_of owner_name "$OUT")" || owner_name=""
[[ "$S_TEAM" =~ ^T[A-Z0-9]+$ && "$S_OWNER" =~ ^[UW][A-Z0-9]+$ ]] ||
    stop "Slack の返りが想定と違うので、何も足していません。"

if ! ask_yes "${owner_name:-(名前なし)} さんで合っていますか"; then
    say "やめました。何も足していません。"
    exit 1
fi

OUT="$(printf '%s\n' "$S_BOT" "$S_OWNER" | "$PY" -I -X utf8 "$API" connect)" || explain_ng
S_CHANNEL="$(field_of channel_id "$OUT")" || S_CHANNEL=""
[[ "$S_CHANNEL" =~ ^D[A-Z0-9]+$ ]] || stop "Slack の返りが想定と違うので、何も足していません。"

# ---- 一時の file に書いてから置き換える ----
key_of_line() { # Slack の欄の行なら、その鍵名を KEY_HIT に入れて 0
    local re='^[[:space:]]*(export[[:space:]]+)?(SLACK_BOT_TOKEN|SLACK_APP_TOKEN|SLACK_OWNER_USER_ID|SLACK_TEAM_ID|SLACK_CHANNEL_ID)='
    KEY_HIT=""
    [[ "${1%$'\r'}" =~ $re ]] || return 1
    KEY_HIT="${BASH_REMATCH[2]}"
}

# 欄の行が在れば、最後の行をその場で置き換え、同じ欄のほかの行は落とす。無ければ末尾に足す。
# 欄でない行は、改行の有無も含めて字のまま写す。
write_new_file() {
    local -A value=(
        [SLACK_BOT_TOKEN]="$S_BOT" [SLACK_APP_TOKEN]="$S_APP" [SLACK_OWNER_USER_ID]="$S_OWNER"
        [SLACK_TEAM_ID]="$S_TEAM" [SLACK_CHANNEL_ID]="$S_CHANNEL"
    )
    local -A target=()
    local line="" nl="" n=0 last_nl=$'\n' cr key
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        if key_of_line "$line"; then target[$KEY_HIT]=$n; fi
    done <"$FILE"

    n=0
    line=""
    while :; do
        if IFS= read -r line; then
            nl=$'\n'
        elif [ -n "$line" ]; then
            nl=""
        else
            break
        fi
        n=$((n + 1))
        if ! key_of_line "$line"; then
            printf '%s%s' "$line" "$nl" || return 1
            last_nl="$nl"
        elif [ "$n" -eq "${target[$KEY_HIT]}" ]; then
            cr=""
            [[ "$line" == *$'\r' ]] && cr=$'\r'
            printf '%s=%s%s%s' "$KEY_HIT" "${value[$KEY_HIT]}" "$cr" "$nl" || return 1
            last_nl="$nl"
        fi
        [ -n "$nl" ] || break
    done <"$FILE"

    for key in "${KEYS[@]}"; do
        [ -z "${target[$key]:-}" ] || continue
        [ -n "$last_nl" ] || printf '\n' || return 1
        last_nl=$'\n'
        printf '%s=%s\n' "$key" "${value[$key]}" || return 1
    done
}

main_topic="$(secret_of NTFY_TOPIC)" || main_topic=""
TMP="$(mktemp "$DIR/.slack_setup.XXXXXX")" || stop "一時の file を作れません。何も変えていません。"
cp -p -- "$FILE" "$TMP" || stop "一時の file を作れません。何も変えていません。"
write_new_file >"$TMP" || stop "一時の file に書けません。何も変えていません。"
for pair in "SLACK_BOT_TOKEN:S_BOT" "SLACK_APP_TOKEN:S_APP" "SLACK_OWNER_USER_ID:S_OWNER" \
    "SLACK_TEAM_ID:S_TEAM" "SLACK_CHANNEL_ID:S_CHANNEL"; do
    var="${pair#*:}"
    [ "$(ntfy_secret_get "${pair%%:*}" "$TMP")" = "${!var}" ] ||
        stop "書いた内容の確かめに失敗しました。何も変えていません。"
done
[ "$(ntfy_secret_get NTFY_TOPIC "$TMP")" = "$main_topic" ] ||
    stop "書いた内容の確かめに失敗しました。何も変えていません。"
mv -f -- "$TMP" "$FILE" || stop "設定の file を置き換えられません。何も変えていません。"
TMP=""

printf '%s\n' \
    "" \
    "できました: Slack の 5 つの欄を設定の file に足しました。ほかの行は変えていません。" \
    "スマホの Slack で shogun との会話に「設定を確かめています」の 1 通が届いていれば、書く方も通っています。"

run_trial
trial_rc=$?
finish_note
# 鍵の欄を足せたら 0。試しの鍵を無効にできたか分からない時だけは、目立つように 3 で終える。
[ "$trial_rc" -ne 3 ] || exit 3
exit 0
