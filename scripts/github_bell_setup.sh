#!/usr/bin/env bash
# github_bell_setup.sh — GitHub の Webhook を受ける ntfy の専用の宛先を用意する (cmd_554)
#
# 使い方(持ち主が、素の Ubuntu の端末で打つ。tmux の外):
#   bash scripts/github_bell_setup.sh           宛先が無ければ作り、貼る URL を 1 度だけ出す
#   bash scripts/github_bell_setup.sh --show    今の URL をもう一度出す
#   bash scripts/github_bell_setup.sh --renew   作り直す(先に y を聞く)
#
# 秘密の設定の file(lib/ntfy_auth.sh の ntfy_secrets_file)へ GITHUB_BELL_TOPIC の 1 行を足す。
# 守り:
#   - 宛先の名と URL は、端末の画面にだけ出す。パイプ・file・tmux・screen の中では何もせず止まる。
#   - 名と URL を外の命令の引数に渡さない(process の一覧に出るため)。扱うのは bash の組み込みだけ。
#   - 記録(ログ)は書かない。控えの写しを残さない。set -x は切る。
#   - 今ある行は 1 byte も変えない。同じ置き場の一時の file を作ってから置き換える。
#   - 今の指示の宛先(NTFY_TOPIC)とは別の名にする。
{ set +x +v; } 2>/dev/null
set -uo pipefail
export LC_ALL=C
umask 077

readonly BELL_KEY="GITHUB_BELL_TOPIC"
readonly BELL_SERVER="https://ntfy.sh"
# URL の後ろに付ける字。替える時はここだけを直す(試験の固定の値も合わせる)。
# poll-id=bell は ntfy の公式の文書が内部用としている指定。いつか変わりうる。GitHub の本文は ntfy に残らず、合図だけが届く(cmd_554)。
# firebase=no を外さない。外すと、秘密の値である宛先の名が Google の配信の仕組みへ渡る。
readonly BELL_URL_QUERY='?poll-id=bell&firebase=no'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

say() { printf '%s\n' "$1"; }
stop() {
    printf '止めました: %s\n' "$1" >&2
    exit 1
}
usage() {
    say "使い方: bash scripts/github_bell_setup.sh [--show | --renew]"
}

MODE="create"
if [ "$#" -gt 1 ]; then usage >&2; exit 2; fi
case "${1:-}" in
    "") ;;
    --show) MODE="show" ;;
    --renew) MODE="renew" ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

# ---- 画面の確かめ(設定の file に触れる前に)----
again="cd $SCRIPT_DIR && bash scripts/github_bell_setup.sh${1:+ $1}"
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
if [ ! -t 1 ]; then
    printf '%s\n' \
        "止めました: 端末の画面へ直に出せない打ち方です。URL が記録に残らないよう、何もしていません。" \
        "素の Ubuntu の端末で、後ろに | や > を付けずに次の 1 行を打ってください。" \
        "  $again" >&2
    exit 1
fi

# shellcheck source=../lib/ntfy_auth.sh
source "$SCRIPT_DIR/lib/ntfy_auth.sh" || stop "lib/ntfy_auth.sh を読めません。何もしていません。"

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
[ -w "$FILE" ] || stop "設定の file に書けません: $FILE (何もしていません)"
DIR="$(dirname -- "$FILE")"
[ -w "$DIR" ] || stop "設定の file の置き場に書けません: $DIR (何もしていません)"

# 同時に 2 つ打っても片方だけが動く(置き場の dir を錠にする。錠の file は作らない)
exec {LOCK_FD}<"$DIR" || stop "置き場を開けません: $DIR"
flock -n "$LOCK_FD" || stop "このスクリプトがもう 1 つ動いています。そちらが終わってから打ってください。"

size_all="$(wc -c <"$FILE")"
size_text="$(tr -d '\000' <"$FILE" | wc -c)"
[ "$size_all" = "$size_text" ] || stop "設定の file に文字でない byte があります。何もしていません。陣に知らせてください。"

# 前の回が途中で落ちて残った一時の file(秘密の値の写し)を消す
for leftover in "$DIR"/.github_bell_setup.*; do
    if [ -f "$leftover" ]; then rm -f -- "$leftover"; fi
done

perm="$(stat -c %a -- "$FILE")"
if ((8#$perm & 8#177)); then
    say "注意: 設定の file の権が $perm で、600 より広くなっています(直していません)。"
fi

current="$(ntfy_secret_get "$BELL_KEY" "$FILE")" || current=""
main_topic="$(ntfy_secret_get NTFY_TOPIC "$FILE")" || main_topic=""

show_url() {
    printf '%s\n' \
        "" \
        "下の 1 行が、GitHub の Webhook の URL の欄に貼る URL です。ほかの人に見せないでください。" \
        ""
    printf '%s/%s%s\n' "$BELL_SERVER" "$1" "$BELL_URL_QUERY"
    printf '%s\n' \
        "" \
        "次にすること(この PC のブラウザで):" \
        " 1. 上の URL を写して、GitHub の Webhook の URL の欄に貼り、保存します(欄の場所は紙のとおり)。" \
        " 2. 貼り終えたら、この端末で clear と打って画面を消します。" \
        " 3. URL はチャット・メモ・写真に残しません。もう一度見る時は、後ろに --show を付けて打ちます。"
}

if [ -n "$current" ]; then
    if [ "$MODE" != "renew" ]; then
        [ "$current" != "$main_topic" ] ||
            stop "新しい宛先の欄が、指示の宛先(NTFY_TOPIC)と同じになっています。--renew を付けて作り直してください。"
        [[ "$current" =~ ^[A-Za-z0-9_-]{1,64}$ ]] ||
            stop "$BELL_KEY の欄の字が、宛先の形ではありません。--renew を付けて作り直してください。"
    fi
    case "$MODE" in
        create)
            say "設定済みです。何も変えていません。"
            say "URL をもう一度見る時は、後ろに --show を付けて打ちます。"
            exit 0
            ;;
        show)
            show_url "$current"
            exit 0
            ;;
        renew)
            [ -t 0 ] || stop "y を聞けない打ち方です。何も変えていません。"
            printf '%s\n' \
                "作り直すと、前の宛先は使わなくなります。GitHub の Webhook の欄も貼り直しが要ります。" \
                "作り直しますか。作り直すなら y を打って Enter(それ以外はやめます):"
            answer=""
            read -r answer || answer=""
            if [ "$answer" != "y" ] && [ "$answer" != "Y" ]; then
                say "やめました。何も変えていません。"
                exit 0
            fi
            ;;
    esac
elif [ "$MODE" = "show" ]; then
    stop "まだ作られていません。何も付けずに打つと作ります。"
fi

# ---- 名を作る(/dev/urandom の 24 byte = 192 bit を 16 進の 48 字に)----
name=""
for _ in 1 2 3; do
    raw="$(od -An -v -N24 -tx1 /dev/urandom)" || raw=""
    raw="${raw//[[:space:]]/}"
    [[ "$raw" =~ ^[0-9a-f]{48}$ ]] || stop "宛先の名を作れません。何も変えていません。"
    if [ "$raw" != "$main_topic" ] && [ "$raw" != "$current" ]; then
        name="$raw"
        break
    fi
done
[ -n "$name" ] || stop "今ある値と違う名を作れません。何も変えていません。"

# ---- 一時の file に書いてから置き換える ----
is_bell_line() {
    [[ "${1%$'\r'}" =~ ^[[:space:]]*(export[[:space:]]+)?GITHUB_BELL_TOPIC= ]]
}

# 欄の行が在れば、最後の行をその場で置き換え、ほかの欄の行は落とす。無ければ末尾に足す。
# 欄でない行は、改行の有無も含めて字のまま写す。
write_new_file() {
    local line="" nl="" n=0 target=0 last_nl=$'\n' cr
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        if is_bell_line "$line"; then target=$n; fi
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
        if ! is_bell_line "$line"; then
            printf '%s%s' "$line" "$nl" || return 1
            last_nl="$nl"
        elif [ "$n" -eq "$target" ]; then
            cr=""
            [[ "$line" == *$'\r' ]] && cr=$'\r'
            printf '%s=%s%s%s' "$BELL_KEY" "$1" "$cr" "$nl" || return 1
            last_nl="$nl"
        fi
        [ -n "$nl" ] || break
    done <"$FILE"

    if [ "$target" -eq 0 ]; then
        [ -n "$last_nl" ] || printf '\n' || return 1
        printf '%s=%s\n' "$BELL_KEY" "$1" || return 1
    fi
}

TMP=""
cleanup() {
    if [ -n "$TMP" ] && [ -f "$TMP" ]; then rm -f -- "$TMP"; fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

TMP="$(mktemp "$DIR/.github_bell_setup.XXXXXX")" || stop "一時の file を作れません。何も変えていません。"
cp -p -- "$FILE" "$TMP" || stop "一時の file を作れません。何も変えていません。"
write_new_file "$name" >"$TMP" || stop "一時の file に書けません。何も変えていません。"
[ "$(ntfy_secret_get "$BELL_KEY" "$TMP")" = "$name" ] || stop "書いた内容の確かめに失敗しました。何も変えていません。"
[ "$(ntfy_secret_get NTFY_TOPIC "$TMP")" = "$main_topic" ] || stop "書いた内容の確かめに失敗しました。何も変えていません。"
mv -f -- "$TMP" "$FILE" || stop "設定の file を置き換えられません。何も変えていません。"
TMP=""

if [ "$MODE" = "renew" ] && [ -n "$current" ]; then
    say "宛先を作り直しました。前の宛先は、もう使いません。ほかの行は変えていません。"
else
    say "新しい宛先を作り、設定の file に 1 行を書きました。ほかの行は変えていません。"
fi
show_url "$name"
