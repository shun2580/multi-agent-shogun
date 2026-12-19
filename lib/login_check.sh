#!/usr/bin/env bash
# login_check.sh — 出陣のログイン判定ライブラリ (cmd_176 / cmd_235 / cmd_484)
#
# 9 体は同じ OS ユーザーの 1 つの資格情報を共にする。ゆえに
#   - 「ログインしておるか」は 1 度だけ確かめる: `claude auth status --json`
#   - pane ごとには「CLI が起きたか」と「'Not logged in' が出ておらぬか」だけを見る
#
# 1 度の確かめに claude auth status を選んだ訳 (cmd_484):
#   - 資格情報の file の有無と更新の刻では、中身が有効かは分からぬ(古い file が残れば「在る」)。
#     更新の刻は起動した CLI が token を更新するたびに変わり、判定の目印にならぬ。
#   - auth status は claude 自身の答え。file を読まず、loggedIn の 1 語だけを取り出せる。
#   - 約 5 秒かかるので、裏で起こして後で受ける。
#   - 起こすのは CLI を召喚する直前。起動した時点の状態を映すゆえ、資格情報が召喚の後に
#     書かれた形(cmd_176)も loggedIn=false として拾える。
#   - 出力には email 等が含まれる。pipe で loggedIn の行だけを抜き、変数にも file にも残さぬ
#     (殿が `bash -x` で測るので、trace にも出さぬ)。
#
# 提供関数:
#   login_once_start            裏で 1 度の確かめを起こす(fd 7 を使う)
#   login_once_result           LOGIN_ONCE_STATUS に authenticated / unauthenticated / unknown
#   login_ready_pattern <cli>   「CLI が起きた」と見る目印(ERE)
#   classify_pane_output <画面> <目印>   unauthenticated / started / unknown
#   wait_panes_started <target> <目印> [<target> <目印> ...]
#       全 pane をまとめて見回し、組の順に 1 行ずつ status を出す。
#       「Not logged in」は unauthenticated(起動の目印より優先)。
#       どちらも出ぬまま上限に達すれば unknown(観測失敗を unauthenticated と断定せぬ)。
#
# 環境変数 (試験で待ち時間を短縮するための上書き用):
#   LOGIN_CHECK_DEADLINE        pane の見回し全体の上限秒 (既定 20)
#   LOGIN_CHECK_POLL_INTERVAL   見回しの間隔秒 (既定 0.5)
#   LOGIN_CHECK_STATUS_TIMEOUT  claude auth status の上限秒 (既定 15)
#
# 注意: tmux は素の `tmux` コマンドで呼ぶ (試験が関数 tmux() で差し替える)。
#       破壊的動作は一切行わない (D006): capture-pane の読み取りのみ。

_login_status_query() {
    local limit="$1" line=""
    command -v claude >/dev/null 2>&1 || { echo unknown; return 0; }
    if command -v timeout >/dev/null 2>&1; then
        line=$(timeout -k 2 "$limit" claude auth status --json 2>/dev/null </dev/null \
            | grep -oE '"loggedIn"[[:space:]]*:[[:space:]]*(true|false)') || true
    else
        line=$(claude auth status --json 2>/dev/null </dev/null \
            | grep -oE '"loggedIn"[[:space:]]*:[[:space:]]*(true|false)') || true
    fi
    case "$line" in
        *true)  echo authenticated ;;
        *false) echo unauthenticated ;;
        *)      echo unknown ;;
    esac
}

login_once_start() {
    exec 7< <(_login_status_query "${LOGIN_CHECK_STATUS_TIMEOUT:-15}")
}

login_once_result() {
    local verdict=""
    # timeout コマンドが無い環境でも、ここで待つ秒は上限で切れる
    read -r -t "${LOGIN_CHECK_STATUS_TIMEOUT:-15}" -u 7 verdict 2>/dev/null || true
    exec 7<&-
    LOGIN_ONCE_STATUS="${verdict:-unknown}"
}

login_ready_pattern() {
    case "$1" in
        # 画面の頭の版の行。最下行が使用量の表示で "bypass permissions" が出ぬ pane がある(cmd_484)
        claude) echo 'Claude Code v[0-9]|bypass permissions' ;;
        codex|opencode|antigravity) cli_ready_pattern "$1" ;;
        *)      echo 'bypass permissions' ;;
    esac
}

classify_pane_output() {
    local output="$1" ready="$2"
    if grep -q "Not logged in" <<<"$output"; then
        echo unauthenticated
    elif grep -qE -- "$ready" <<<"$output"; then
        echo started
    else
        echo unknown
    fi
}

wait_panes_started() {
    local -a targets=() patterns=() results=()
    local deadline="${LOGIN_CHECK_DEADLINE:-20}"
    local interval="${LOGIN_CHECK_POLL_INTERVAL:-0.5}"
    local begin=$SECONDS i pending output

    while [ $# -ge 2 ]; do
        targets+=("$1")
        patterns+=("$2")
        results+=(unknown)
        shift 2
    done

    while :; do
        pending=0
        for i in "${!targets[@]}"; do
            output=$(tmux capture-pane -t "${targets[$i]}" -p 2>/dev/null || true)
            # 一度起きた pane は、版の行が流れても起きたまま。Not logged in は後から出ても拾う
            case "$(classify_pane_output "$output" "${patterns[$i]}")" in
                unauthenticated) results[$i]=unauthenticated ;;
                started) [ "${results[$i]}" = unauthenticated ] || results[$i]=started ;;
            esac
            if [ "${results[$i]}" = unknown ]; then
                pending=$((pending + 1))
            fi
        done
        [ "$pending" -eq 0 ] && break
        [ $((SECONDS - begin)) -ge "$deadline" ] && break
        sleep "$interval"
    done
    printf '%s\n' "${results[@]}"
}
