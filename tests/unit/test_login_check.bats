#!/usr/bin/env bats
# test_login_check.bats — cmd_235 工程B: 出陣時ログイン判定(lib/login_check.sh)の試験
#
# 背景: 出陣ログで login unknown が毎回8件出ていた。判定の時点で multiagent セッションに誰も繋がず、
#       tmux 既定の小さな画面(80x24)を9つに割っていたため、狭い pane では claude の最下行
#       「⏵⏵ bypass permissions on (shift+tab to cycle)」が右端で切れ、目印が見つからなかった(偽unknown)。
#       直し = multiagent を `-x 200 -y 50` で作る + 判定関数を lib/login_check.sh へ切り出す。
#
# 隔離の作法(受入基準4・D006):
#   - 専用ソケット(-L bats_login_<pid>_<n>)の別 tmux サーバで全てを行う。tmux は関数 tmux() で差し替え、
#     lib の判定関数が呼ぶ素の `tmux` も同じ隔離サーバへ向く。-f /dev/null で利用者の tmux.conf も読まぬ。
#   - 生きた陣の shogun / multiagent には触れぬ(別ソケットゆえ名前が同じでも別サーバ。socket_path で確認する)。
#   - 停止系の命令は使わぬ。teardown は各 pane のスクリプトに Enter を送って自然終了させ、
#     サーバが空になって落ちるのを待つ。残ったソケットファイルだけ realpath で確かめて rm する。
#
# cmd_484: pane ごとの判定は「CLI が起きたか(started)」と「Not logged in か」に改めた。
#       ログインは claude auth status の 1 度だけ。旧版の authenticated(pane)は started に当たる。
#       T6=実の 3 pane の写し / T7=1 度の確かめ(cmd_176) / T8=まとめての見回し / T9=STEP 6.55 の結線
#
# T1: 誰も繋がぬ 200x50 の 3x3 で 9 pane 全て authenticated           (受入基準1)
# T2: 既定 80x24 では旧判定が偽unknownを出し、新版(200x50)は出さぬ     (受入基準1の裏)
# T3: Not logged in は unauthenticated・同居なら優先                  (受入基準2)
# T4: 判定できる pane は待ち時間を使い切らぬ・目印なしは unknown      (受入基準3)
# T5: shutsujin_departure.sh の静的確認

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    LOGIN_LIB="${LOGIN_CHECK_LIB:-$PROJECT_ROOT/lib/login_check.sh}"   # 上書きは試験自身の検証(変異版)用
    SHUTSUJIN="$PROJECT_ROOT/shutsujin_departure.sh"
    OLD_COMMIT="1789acb"   # cmd_235 着手前の shutsujin_departure.sh(旧判定)。HEAD が進んでも固定
    TEST_TMP="$(mktemp -d)"
    ISO_SOCK="bats_login_$$_${BATS_TEST_NUMBER}"
    ISO_SESSION="multiagent"
    ISO_WINDOW="agents"
    unset TMUX TMUX_PANE
    export ISO_SOCK

    # 全 tmux 呼び出しを隔離サーバへ向ける(lib の判定関数が呼ぶ素の tmux も同じ)
    tmux() { command tmux -L "$ISO_SOCK" -f /dev/null "$@"; }

    # pane に出す「claude の画面」の写し。右端で切れる(折り返さぬ)ところまで claude の TUI に倣う。
    #   $1 = 最下行の文言(空なら目印なしの画面)  $2 = 最下行の前に出す行(任意)  $3 = 描き終えたら作るファイル
    cat > "$TEST_TMP/screen.sh" <<'SCREEN'
#!/usr/bin/env bash
# claude TUI の写し: 画面を消し、折り返しを止め、最下行に文言を置く。Enter で終わる。
#   $1=最下行 $2=その少し上の行 $3=描き終えたら作るファイル $4=pane の行数
#   行数は tmux の #{pane_height} を試験側から渡す(pane 内の stty size は分割直後に古い値を返すことがある)
bottom="$1"
above="${2:-}"
rows="${4:-24}"
printf '\033[2J\033[?7l'
if [ -n "$above" ]; then
    printf '\033[%d;1H%s' $((rows - 2)) "$above"
fi
if [ -n "$bottom" ]; then
    printf '\033[%d;1H%s' "$rows" "$bottom"
fi
# 描き終えた合図(試験側が、プロンプトやコマンドのエコーでなく本当の画面を読むための待ち合わせ)
[ -n "${3:-}" ] && : > "$3"
read -r _
SCREEN
    chmod +x "$TEST_TMP/screen.sh"
}

teardown() {
    # 各 pane のスクリプトは read で待っている。Enter を送って自然終了させる(停止系の命令は使わぬ)。
    if tmux has-session -t "$ISO_SESSION" 2>/dev/null; then
        local p
        for p in $(tmux list-panes -a -F '#{pane_id}' 2>/dev/null); do
            tmux send-keys -t "$p" Enter 2>/dev/null || true
        done
        # 最後の pane が閉じればセッションが消え、サーバも空で終わる。最大3秒待つ。
        local _i
        for _i in $(seq 1 30); do
            tmux has-session -t "$ISO_SESSION" 2>/dev/null || break
            sleep 0.1
        done
        # 画面を出す前に試験が落ちた場合など、素の shell のまま残った pane は exit で閉じる
        for p in $(tmux list-panes -a -F '#{pane_id}' 2>/dev/null); do
            tmux send-keys -t "$p" 'exit' Enter 2>/dev/null || true
        done
        for _i in $(seq 1 30); do
            tmux has-session -t "$ISO_SESSION" 2>/dev/null || break
            sleep 0.1
        done
    fi
    # サーバが落ちた後に残る専用ソケットのファイルだけを、実体を確かめてから消す
    local sock_dir sock_path
    sock_dir="/tmp/tmux-$(id -u)"
    sock_path="$(realpath -m "$sock_dir/$ISO_SOCK")"
    case "$sock_path" in
        "$sock_dir"/bats_login_*) [ -S "$sock_path" ] && ! command tmux -L "$ISO_SOCK" has-session 2>/dev/null && rm -f "$sock_path" ;;
    esac
    rm -rf "$TEST_TMP"
    return 0
}

# ─── 補助 ───

# 隔離サーバに繋がっていること(生きた陣のソケットではないこと)を確かめる
assert_isolated() {
    local sp
    sp="$(tmux display-message -p -t "$ISO_SESSION:$ISO_WINDOW" '#{socket_path}')"
    [[ "$sp" == *"/bats_login_"* ]] || { echo "NOT ISOLATED: $sp"; return 1; }
}

# build_grid [WxH]
#   shutsujin_departure.sh と同じ作り(new-session -d → split-window -h x2 → 各列を split-window -v x2)で 3x3=9 pane。
#   WxH を渡すと `-x W -y H` を付ける。渡さねば既定サイズ(80x24。旧版の作り)。
build_grid() {
    local size="${1:-}"
    local -a dims=()
    if [ -n "$size" ]; then
        dims=(-x "${size%x*}" -y "${size#*x}")
    fi
    tmux new-session -d -s "$ISO_SESSION" -n "$ISO_WINDOW" "${dims[@]}"
    assert_isolated
    local base
    base="$(tmux show-options -gv pane-base-index)"
    tmux split-window -h -t "$ISO_SESSION:$ISO_WINDOW"
    tmux split-window -h -t "$ISO_SESSION:$ISO_WINDOW"
    tmux select-pane -t "$ISO_SESSION:$ISO_WINDOW.${base}"
    tmux split-window -v
    tmux split-window -v
    tmux select-pane -t "$ISO_SESSION:$ISO_WINDOW.$((base + 3))"
    tmux split-window -v
    tmux split-window -v
    tmux select-pane -t "$ISO_SESSION:$ISO_WINDOW.$((base + 6))"
    tmux split-window -v
    tmux split-window -v
    PANE_BASE="$base"
    [ "$(tmux list-panes -t "$ISO_SESSION:$ISO_WINDOW" | wc -l)" -eq 9 ]
}

# show_screen IDX BOTTOM [ABOVE]: pane IDX の shell を screen.sh に置き換えて画面を出す
show_screen() {
    local idx="$1" bottom="$2" above="${3:-}"
    local target="$ISO_SESSION:$ISO_WINDOW.$((PANE_BASE + idx))" cmd rows
    rows="$(tmux display-message -p -t "$target" '#{pane_height}')"
    rm -f "$TEST_TMP/ready_$idx"
    cmd="$(printf 'exec bash %q %q %q %q %q' "$TEST_TMP/screen.sh" "$bottom" "$above" "$TEST_TMP/ready_$idx" "$rows")"
    tmux send-keys -t "$target" "$cmd" Enter
}

# wait_rendered IDX: screen.sh が描き終えるまで待つ。最大5秒。
#   合図のファイルを待った上で、打ち込んだコマンドのエコーが画面に残っていないことも確かめる
#   (エコーには目印の文字列が含まれ、判定を偽の authenticated / unauthenticated にしてしまう)。
wait_rendered() {
    local idx="$1" target="$ISO_SESSION:$ISO_WINDOW.$((PANE_BASE + $1))" _i
    for _i in $(seq 1 50); do
        if [ -f "$TEST_TMP/ready_$idx" ] \
            && ! tmux capture-pane -t "$target" -p 2>/dev/null | grep -q 'exec bash'; then
            return 0
        fi
        sleep 0.1
    done
    echo "pane $target did not render" >&2
    return 1
}

# fill_all_panes BOTTOM [ABOVE]: 9 pane 全てに同じ画面を出し、描画を待つ
fill_all_panes() {
    local bottom="$1" above="${2:-}" i
    for i in $(seq 0 8); do
        show_screen "$i" "$bottom" "$above"
    done
    for i in $(seq 0 8); do
        wait_rendered "$i"
    done
}

# load_new_lib: 新版の判定関数を読み込む(無ければ SKIP でなく失敗にする)
load_new_lib() {
    [ -f "$LOGIN_LIB" ] || { echo "lib/login_check.sh がない: $LOGIN_LIB" >&2; return 1; }
    # shellcheck source=/dev/null
    source "$LOGIN_LIB"
    declare -F wait_panes_started >/dev/null
    CLAUDE_READY="$(login_ready_pattern claude)"
}

# load_old_func: 旧版(commit 1789acb の shutsujin_departure.sh)の check_pane_login_status を取り出して定義する。
#   旧版は max_retries=5・retry_interval=2 を関数内に直書きしている。判定ロジックは変えず、
#   待ち時間だけ関数 sleep() で潰す(unknown の pane ごとに10秒待たぬため)。
load_old_func() {
    local src
    src="$(git -C "$PROJECT_ROOT" show "${OLD_COMMIT}:shutsujin_departure.sh" \
        | sed -n '/^    check_pane_login_status() {$/,/^    }$/p')"
    [ -n "$src" ] || { echo "旧関数を ${OLD_COMMIT} から取り出せない" >&2; return 1; }
    # 取り出したものが旧ロジックそのものであることの確認(bypass permissions を探すだけの作り)
    grep -q 'local max_retries=5' <<<"$src"
    grep -q 'grep -q "bypass permissions"' <<<"$src"
    eval "$src"
    sleep() { :; }
}

# assert_all_panes_show TEXT: 9 pane の画面すべてに TEXT が出ていること(試験の画面が狙い通りに描けている証明)
assert_all_panes_show() {
    local text="$1" i
    for i in $(seq 0 8); do
        tmux capture-pane -t "$ISO_SESSION:$ISO_WINDOW.$((PANE_BASE + i))" -p | grep -qF "$text" \
            || { echo "pane $i の画面に '$text' が無い"; return 1; }
    done
}

# 全 pane の判定を "idx=status" で並べて出す
statuses_of_all_panes() {
    local i
    if declare -F check_pane_login_status >/dev/null; then   # 旧版(load_old_func)
        for i in $(seq 0 8); do
            printf '%s=%s\n' "$i" "$(check_pane_login_status "$ISO_SESSION:$ISO_WINDOW.$((PANE_BASE + i))")"
        done
        return 0
    fi
    local -a pairs=()
    for i in $(seq 0 8); do
        pairs+=("$ISO_SESSION:$ISO_WINDOW.$((PANE_BASE + i))" "$CLAUDE_READY")
    done
    wait_panes_started "${pairs[@]}" | awk '{ printf "%d=%s\n", NR - 1, $0 }'
}

BYPASS_LINE='⏵⏵ bypass permissions on (shift+tab to cycle)'

# ═══════════════════════════════════════════════════════════════════════════
# T1: 受入基準1 — 誰も繋がぬ 200x50 の 3x3 で、ログイン済み9 pane が全て authenticated
# ═══════════════════════════════════════════════════════════════════════════

@test "T1: 200x50で作った3x3の9paneは、最下行が bypass permissions なら全て started" {
    load_new_lib
    build_grid 200x50
    fill_all_panes "$BYPASS_LINE"
    assert_all_panes_show 'bypass permissions on (shift+tab to cycle)'

    # 狭くても切れぬ幅であること(前提の確認: 最も狭い pane でも最下行の目印が丸ごと入る)
    local min_w
    min_w="$(tmux list-panes -t "$ISO_SESSION:$ISO_WINDOW" -F '#{pane_width}' | sort -n | head -1)"
    echo "min pane width = $min_w"
    [ "$min_w" -ge 46 ]

    export LOGIN_CHECK_DEADLINE=2 LOGIN_CHECK_POLL_INTERVAL=0.2
    run statuses_of_all_panes
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(grep -c '=started$' <<<"$output")" -eq 9 ]
    [ "$(grep -vc '=started$' <<<"$output")" -eq 0 ]
}

# ═══════════════════════════════════════════════════════════════════════════
# T2: 受入基準1の裏 — 既定80x24では旧判定が偽unknownを出す。新版の作り(200x50)は出さぬ。
# ═══════════════════════════════════════════════════════════════════════════

@test "T2a: 既定80x24の9paneでは、狭いpaneの最下行が切れて旧判定は偽unknownを出す(再現)" {
    load_old_func
    build_grid
    fill_all_panes "$BYPASS_LINE"

    # 再現の前提: 画面が既定の 80x24 で、最下行の目印が入りきらぬ pane がある
    [ "$(tmux display-message -p -t "$ISO_SESSION:$ISO_WINDOW" '#{window_width}x#{window_height}')" = "80x24" ]
    local narrow
    narrow="$(tmux list-panes -t "$ISO_SESSION:$ISO_WINDOW" -F '#{pane_width}' | awk '$1 < 36' | wc -l)"
    echo "narrow panes (<36 cols) = $narrow"
    [ "$narrow" -ge 1 ]

    run statuses_of_all_panes
    echo "$output"
    [ "$status" -eq 0 ]
    # 全員ログイン済みなのに、旧判定は unknown を出す(偽陽性。実事象は8件)
    [ "$(grep -c '=unknown$' <<<"$output")" -ge 1 ]
    # 切れなかった pane は旧判定でも通る(家老の pane が通ったという実測と整合)
    [ "$(grep -c '=authenticated$' <<<"$output")" -ge 1 ]
    [ "$(grep -c '=unauthenticated$' <<<"$output")" -eq 0 ]
}

@test "T2b: 同じ画面を200x50で作ると、旧判定でも新判定でも偽unknownは出ない(対の片割れ)" {
    load_new_lib
    build_grid 200x50
    fill_all_panes "$BYPASS_LINE"

    export LOGIN_CHECK_DEADLINE=2 LOGIN_CHECK_POLL_INTERVAL=0.2
    run statuses_of_all_panes
    echo "new: $output"
    [ "$(grep -c '=unknown$' <<<"$output")" -eq 0 ]
    [ "$(grep -c '=started$' <<<"$output")" -eq 9 ]

    # 旧判定を同じ 9 pane に当てても unknown は出ない(= 偽unknownの原因は画面の狭さであって、判定語ではない)
    load_old_func
    run statuses_of_all_panes
    echo "old: $output"
    [ "$(grep -c '=unknown$' <<<"$output")" -eq 0 ]
    [ "$(grep -c '=authenticated$' <<<"$output")" -eq 9 ]
}

# ═══════════════════════════════════════════════════════════════════════════
# T3: 受入基準2 — Not logged in は unauthenticated(どの幅でも)・同居なら優先
# ═══════════════════════════════════════════════════════════════════════════

@test "T3a: 200x50のpaneに Not logged in が出ていれば unauthenticated" {
    load_new_lib
    build_grid 200x50
    fill_all_panes '' 'Not logged in · Run /login'

    export LOGIN_CHECK_DEADLINE=2 LOGIN_CHECK_POLL_INTERVAL=0.2
    run statuses_of_all_panes
    echo "$output"
    [ "$(grep -c '=unauthenticated$' <<<"$output")" -eq 9 ]
}

@test "T3b: 既定80x24の狭いpaneでも、Not logged in の画面は unauthenticated(幅に依らぬ)" {
    load_new_lib
    build_grid
    # 狭い pane でも入る短い文言(右端で切れない長さ)
    fill_all_panes '' 'Not logged in'
    assert_all_panes_show 'Not logged in'

    local min_w
    min_w="$(tmux list-panes -t "$ISO_SESSION:$ISO_WINDOW" -F '#{pane_width}' | sort -n | head -1)"
    echo "min pane width = $min_w"
    [ "$min_w" -lt 36 ]   # 狭い pane を含む画面であること

    export LOGIN_CHECK_DEADLINE=2 LOGIN_CHECK_POLL_INTERVAL=0.2
    run statuses_of_all_panes
    echo "$output"
    [ "$(grep -c '=unauthenticated$' <<<"$output")" -eq 9 ]
}

@test "T3c: Not logged in と bypass permissions が同居したら unauthenticated を優先する" {
    load_new_lib
    build_grid 200x50
    fill_all_panes "$BYPASS_LINE" 'Not logged in · Run /login'
    # 同居の前提: 全 pane に両方の文言が実際に出ている
    assert_all_panes_show 'Not logged in'
    assert_all_panes_show 'bypass permissions'

    export LOGIN_CHECK_DEADLINE=2 LOGIN_CHECK_POLL_INTERVAL=0.2
    run statuses_of_all_panes
    echo "$output"
    [ "$(grep -c '=unauthenticated$' <<<"$output")" -eq 9 ]
    [ "$(grep -c '=started$' <<<"$output")" -eq 0 ]
}

# ═══════════════════════════════════════════════════════════════════════════
# T4: 受入基準3 — 判定できる pane は待ち時間を使い切らぬ。目印なしは unknown
# ═══════════════════════════════════════════════════════════════════════════

# 全 pane の見回し 1 回の所要秒を $ELAPSED、結果を $RESULT に入れる
time_sweep() {
    local t0 t1
    t0=$(date +%s.%N)
    RESULT="$(statuses_of_all_panes)"
    t1=$(date +%s.%N)
    ELAPSED="$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.2f", b - a }')"
}

@test "T4a: 全 pane が起きておれば、上限30秒でも3秒未満で返る" {
    load_new_lib
    build_grid 200x50
    fill_all_panes "$BYPASS_LINE"

    export LOGIN_CHECK_DEADLINE=30 LOGIN_CHECK_POLL_INTERVAL=10
    time_sweep
    echo "$RESULT elapsed=${ELAPSED}s"
    [ "$(grep -c '=started$' <<<"$RESULT")" -eq 9 ]
    awk -v e="$ELAPSED" 'BEGIN { exit !(e < 3) }'
}

@test "T4b: 全 pane が Not logged in なら、上限30秒でも3秒未満で返る" {
    load_new_lib
    build_grid 200x50
    fill_all_panes '' 'Not logged in · Run /login'

    export LOGIN_CHECK_DEADLINE=30 LOGIN_CHECK_POLL_INTERVAL=10
    time_sweep
    echo "$RESULT elapsed=${ELAPSED}s"
    [ "$(grep -c '=unauthenticated$' <<<"$RESULT")" -eq 9 ]
    awk -v e="$ELAPSED" 'BEGIN { exit !(e < 3) }'
}

@test "T4d: 目印のない 9 pane は unknown。待つのは全体の上限分だけ(pane の数は掛からぬ)" {
    load_new_lib
    build_grid 200x50
    fill_all_panes 'Welcome to a shell with no marker'

    export LOGIN_CHECK_DEADLINE=3 LOGIN_CHECK_POLL_INTERVAL=0.2
    time_sweep
    echo "$RESULT elapsed=${ELAPSED}s"
    [ "$(grep -c '=unknown$' <<<"$RESULT")" -eq 9 ]
    awk -v e="$ELAPSED" 'BEGIN { exit !(e >= 2 && e < 6) }'
}

@test "T4e: 後から起きた pane は、見回しの中で started になる" {
    load_new_lib
    build_grid 200x50
    local i
    for i in $(seq 0 7); do show_screen "$i" "$BYPASS_LINE"; done
    for i in $(seq 0 7); do wait_rendered "$i"; done
    ( sleep 1; show_screen 8 "$BYPASS_LINE" ) &

    export LOGIN_CHECK_DEADLINE=15 LOGIN_CHECK_POLL_INTERVAL=0.2
    time_sweep
    wait
    echo "$RESULT elapsed=${ELAPSED}s"
    [ "$(grep -c '=started$' <<<"$RESULT")" -eq 9 ]
    awk -v e="$ELAPSED" 'BEGIN { exit !(e >= 0.8 && e < 8) }'
}

@test "T4f: 存在しない pane は例外にならず unknown(観測失敗を unauthenticated へ断定せぬ)" {
    load_new_lib
    build_grid 200x50
    fill_all_panes "$BYPASS_LINE"

    export LOGIN_CHECK_DEADLINE=1 LOGIN_CHECK_POLL_INTERVAL=0.2
    run wait_panes_started "$ISO_SESSION:$ISO_WINDOW.99" "$CLAUDE_READY"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = "unknown" ]
}

# ═══════════════════════════════════════════════════════════════════════════
# T5: 静的確認 — shutsujin_departure.sh が直しを実際に使っていること(配線)
# ═══════════════════════════════════════════════════════════════════════════

@test "T5a: shutsujin_departure.sh の multiagent の new-session 行に -x 200 -y 50 がある" {
    run grep -nE 'tmux new-session -d -s multiagent .*-x 200 -y 50' "$SHUTSUJIN"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
}

@test "T5b: shutsujin_departure.sh が lib/login_check.sh を source している" {
    run grep -nE '^[[:space:]]*(source|\.)[[:space:]]+"?\$(\{)?SCRIPT_DIR(\})?/lib/login_check\.sh"?' "$SHUTSUJIN"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "T5c: shutsujin_departure.sh に判定関数の定義が残っていない(lib 側が唯一の定義)" {
    run grep -nE '^[[:space:]]*(check_pane_login_status|wait_panes_started|classify_pane_output|login_once_start)\(\)' "$SHUTSUJIN"
    echo "$output"
    [ "$status" -ne 0 ]
    run grep -cE '^(wait_panes_started|classify_pane_output|login_once_start)\(\)' "$LOGIN_LIB"
    [ "$output" = "3" ]
}

@test "T5d: 見回しの上限(20秒)が lib に残り、旧版の上限(10pane×5回×2秒=100秒)以下" {
    run grep -nE 'LOGIN_CHECK_DEADLINE:-20' "$LOGIN_LIB"
    [ "$status" -eq 0 ]
    run grep -nE 'LOGIN_CHECK_STATUS_TIMEOUT:-15' "$LOGIN_LIB"
    [ "$status" -eq 0 ]
}

@test "T5e: 1度の確かめは、最初の CLI の召喚より前に起こし、STEP 6.55 で1度だけ受ける" {
    local start launch result
    start="$(grep -nE '^[[:space:]]*login_once_start$' "$SHUTSUJIN" | cut -d: -f1)"
    launch="$(grep -nF 'tmux send-keys -t shogun:main "$_shogun_cmd"' "$SHUTSUJIN" | cut -d: -f1)"
    result="$(grep -nE '^[[:space:]]*login_once_result$' "$SHUTSUJIN" | cut -d: -f1)"
    echo "start=$start launch=$launch result=$result"
    [ -n "$start" ] && [ -n "$launch" ] && [ -n "$result" ]
    [ "$(wc -w <<<"$start")" -eq 1 ]
    [ "$(wc -w <<<"$result")" -eq 1 ]
    [ "$start" -lt "$launch" ]
    [ "$launch" -lt "$result" ]
}

# ═══════════════════════════════════════════════════════════════════════════
# T6: 2026-12-18 の陣立てで unknown になった実の 3 pane の写し(~/shutsujin_trace.log)
#     3 つともログイン済み(「Claude Max」)だが "bypass permissions" が出ていなかった。
# ═══════════════════════════════════════════════════════════════════════════

real_pane_ashigaru2() {
    cat <<'PANE'

 ▐▛███▛█   Claude Code v2.1.352
▝▜██████▀  Sonnet 5.5 with high effort · Claude Max
 ▝▝   ▝▝   ~/projects/multi-agent-shogun


                            You've used 86% of your weekly limit · resets Dec 21, 8am (Asia/Tokyo)
────────────────────────────────────────────────────────────────────────────────────────────────────
❯ Try "create a util logging.py that…"
────────────────────────────────────────────────────────────────────────────────────────────────────
  5h 6% 7d 86% (resets 12-21 08:00)
PANE
}

real_pane_ashigaru5() {
    cat <<'PANE'

           Claude Code v2.1.352
 ▐▛███▛█   Sonnet 5.5 with high effort
▝▜██████▀  Claude Max
 ▝▝   ▝▝   ~/projects/multi-agent-shogun


─────────────────────────────────────────────────
❯ Try "fix typecheck errors"
─────────────────────────────────────────────────
  5h 6% 7d 86% (resets 12-21 08:00)
PANE
}

real_pane_gunshi() {
    cat <<'PANE'

           Claude Code v2.1.352
 ▐▛███▛█   Opus 5.5 with high effort
▝▜██████▀  Claude Max
 ▝▝   ▝▝   ~/projects/multi-agent-shogun


─────────────────────────────────────────────────
❯ Try "edit test_inbox_watcher_delivery_verify.b…
─────────────────────────────────────────────────
  5h 6% 7d 86% (resets 12-21 08:00)
PANE
}

@test "T6a: 実の3paneは、旧判定の目印(bypass permissions)を持たぬ(再現)" {
    local name
    for name in ashigaru2 ashigaru5 gunshi; do
        run real_pane_"$name"
        [[ "$output" == *"Claude Max"* ]]
        [[ "$output" != *"bypass permissions"* ]]
        [[ "$output" != *"Not logged in"* ]]
    done
}

@test "T6b: 実の3paneは、新しい判定で started になる" {
    load_new_lib
    local name
    for name in ashigaru2 ashigaru5 gunshi; do
        run classify_pane_output "$(real_pane_"$name")" "$CLAUDE_READY"
        echo "$name=$output"
        [ "$output" = "started" ]
    done
}

@test "T6c: 実の3paneに Not logged in が混じれば unauthenticated" {
    load_new_lib
    run classify_pane_output "$(real_pane_gunshi; echo 'Not logged in · Run /login')" "$CLAUDE_READY"
    [ "$output" = "unauthenticated" ]
}

@test "T6d: CLI を打っただけの shell の画面は unknown(起きたと断じぬ)" {
    load_new_lib
    run classify_pane_output '(karo) ~/projects/multi-agent-shogun$ claude --model claude-opus-5-5 --effort high --dangerously-skip-permissions' "$CLAUDE_READY"
    echo "$output"
    [ "$output" = "unknown" ]
}

# ═══════════════════════════════════════════════════════════════════════════
# T7: 1 度の確かめ(claude auth status)。claude と資格情報の file は試験の中の偽物。
# ═══════════════════════════════════════════════════════════════════════════

# 偽の claude: $FAKE_CRED が在れば loggedIn=true。読み終えたら $TEST_TMP/asked を作る
install_fake_claude() {
    mkdir -p "$TEST_TMP/bin"
    cat > "$TEST_TMP/bin/claude" <<'FAKE'
#!/usr/bin/env bash
[ "$1 $2 $3" = "auth status --json" ] || exit 64
echo x >> "$TEST_TMP/calls"
if [ -n "${FAKE_RAW:-}" ]; then printf '%s\n' "$FAKE_RAW"; : > "$TEST_TMP/asked"; exit 0; fi
if [ -f "$FAKE_CRED" ]; then v=true; rc=0; else v=false; rc=1; fi
printf '{\n  "loggedIn": %s,\n  "email": "someone@example.invalid",\n  "orgName": "secret-org"\n}\n' "$v"
: > "$TEST_TMP/asked"
exit $rc
FAKE
    chmod +x "$TEST_TMP/bin/claude"
    export TEST_TMP FAKE_CRED="$TEST_TMP/credentials.json"
    PATH="$TEST_TMP/bin:$PATH"
}

wait_asked() {
    local _i
    for _i in $(seq 1 100); do
        [ -f "$TEST_TMP/asked" ] && return 0
        sleep 0.05
    done
    echo "fake claude was not called" >&2
    return 1
}

@test "T7a: 資格情報が召喚の後に書かれた形(cmd_176)は unauthenticated のまま拾う" {
    load_new_lib
    install_fake_claude
    login_once_start            # 召喚の直前: 資格情報はまだ無い
    wait_asked
    : > "$FAKE_CRED"            # 召喚の後に書かれる
    login_once_result
    echo "$LOGIN_ONCE_STATUS"
    [ "$LOGIN_ONCE_STATUS" = "unauthenticated" ]
}

@test "T7b: 資格情報が在れば authenticated。claude を呼ぶのは1度だけ" {
    load_new_lib
    install_fake_claude
    : > "$FAKE_CRED"
    login_once_start
    login_once_result
    [ "$LOGIN_ONCE_STATUS" = "authenticated" ]
    [ "$(wc -l < "$TEST_TMP/calls")" -eq 1 ]
}

@test "T7c: 読めぬ答えは unknown(未認証と断定せぬ)" {
    load_new_lib
    install_fake_claude
    export FAKE_RAW='error: something went wrong'
    login_once_start
    login_once_result
    [ "$LOGIN_ONCE_STATUS" = "unknown" ]
}

@test "T7d: claude が返らぬ時は上限で切って unknown" {
    load_new_lib
    install_fake_claude
    printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$TEST_TMP/bin/claude"
    local t0=$SECONDS
    export LOGIN_CHECK_STATUS_TIMEOUT=1
    login_once_start
    login_once_result
    echo "$LOGIN_ONCE_STATUS elapsed=$((SECONDS - t0))"
    [ "$LOGIN_ONCE_STATUS" = "unknown" ]
    [ $((SECONDS - t0)) -lt 10 ]
}

@test "T7e: bash -x で追っても email・orgName は trace にも出力にも出ぬ" {
    install_fake_claude
    : > "$FAKE_CRED"
    run bash -c 'set -ex; source "$1"; login_once_start; login_once_result; echo "verdict=$LOGIN_ONCE_STATUS"' _ "$LOGIN_LIB"
    [ "$status" -eq 0 ]
    [[ "$output" == *"verdict=authenticated"* ]]
    [[ "$output" != *"example.invalid"* ]]
    [[ "$output" != *"secret-org"* ]]
}

# ═══════════════════════════════════════════════════════════════════════════
# T9: STEP 6.55 の塊を shutsujin_departure.sh から抜き出して set -e で走らせる(結線)
#     tmux・claude・色付きの出力は偽物。陣立て本体は走らせぬ。
# ═══════════════════════════════════════════════════════════════════════════

run_step_655() {
    sed -n '/timing_step "STEP 6.55 /,/timing_step "STEP 6.6 /p' "$SHUTSUJIN" | sed '1d;$d' > "$TEST_TMP/step655.sh"
    [ -s "$TEST_TMP/step655.sh" ]
    cat > "$TEST_TMP/drive.sh" <<'DRIVE'
set -e
SCRIPT_DIR="$1"
log_info() { echo "INFO $1"; }
log_success() { echo "OK $1"; }
tmux() {
    case "$1" in
        show-options) echo claude ;;
        capture-pane)
            if [ "$3" = "${BAD_PANE:-none}" ]; then echo "$BAD_SCREEN"; else echo "Claude Code v2.1.352"; fi ;;
    esac
}
AGENT_IDS=(karo ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7 gunshi)
PANE_BASE=0
source "$SCRIPT_DIR/lib/login_check.sh"
login_once_start
source "$2"
DRIVE
    run env LOGIN_CHECK_DEADLINE=1 LOGIN_CHECK_POLL_INTERVAL=0.2 bash "$TEST_TMP/drive.sh" "$PROJECT_ROOT" "$TEST_TMP/step655.sh"
    echo "$output"
}

@test "T9a: ログイン済みで全 pane が起きておれば警告0(10pane)" {
    install_fake_claude
    : > "$FAKE_CRED"
    run_step_655
    [ "$status" -eq 0 ]
    [[ "$output" != *"【警告】"* ]]
    [[ "$output" == *"全10paneログイン状態チェック完了（異常なし）"* ]]
}

@test "T9b: cmd_176 の形(未ログイン)は、pane に何も出ておらずとも警告する" {
    install_fake_claude
    run_step_655
    [ "$status" -eq 0 ]
    [[ "$output" == *"claude auth status): unauthenticated"* ]]
    [[ "$output" == *"1件の未認証/判定不能"* ]]
}

@test "T9c: 1 pane の Not logged in と起きぬ pane は、その pane の名で警告する" {
    install_fake_claude
    : > "$FAKE_CRED"
    export BAD_PANE="multiagent:agents.2" BAD_SCREEN="Claude Code v2.1.352
Not logged in · Run /login"
    run_step_655
    [ "$status" -eq 0 ]
    [[ "$output" == *"ashigaru2(multiagent:agents.2)のログイン状態: unauthenticated"* ]]
    [[ "$output" == *"1件の未認証/判定不能"* ]]

    export BAD_PANE="shogun:main" BAD_SCREEN='$ claude: command not found'
    run_step_655
    [ "$status" -eq 0 ]
    [[ "$output" == *"将軍(shogun:main)のログイン状態: unknown"* ]]
}
