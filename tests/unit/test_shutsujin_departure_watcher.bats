#!/usr/bin/env bats
# subtask_113_part1: lib/watcher_lifecycle.sh (shutsujin_departure.sh STEP 6.6.5 が
# source する watcher_supervisor.sh 冪等起動ロジック) の隔離テスト。
# 実プロセス(watcher_supervisor.sh)は一切起動しない。
# nohup/pgrep をスタブして「未起動→起動する」「起動済み→重複しない」の両ケースを検証する。

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    LIFECYCLE_SCRIPT="$PROJECT_ROOT/lib/watcher_lifecycle.sh"
    TEST_TMP="$(mktemp -d)"
    SPAWN_LOG="$TEST_TMP/spawn.log"
    LOG_FILE="$TEST_TMP/dummy.log"
    : > "$SPAWN_LOG"
    BASELINE_SUPERVISOR_PIDS="$(pgrep -f 'scripts/watcher_supervisor.sh' | sort -n | tr '\n' ' ')"
}

teardown() {
    rm -rf "$TEST_TMP"
}

# 実プロセス(watcher_supervisor.sh)がテストによって増えていない(漏れていない)ことを確認する。
# 稼働中の本番 supervisor が一時的に fork する子や、他者の `bash -c "...pgrep -f scripts/watcher_supervisor.sh..."`
# のような一瞬だけ現れる別物は、前後のPID集合の単純比較では「増えた」ように見える。
# そこで数えるのは次の全てを満たす PID だけ(=テストが起こした supervisor の実体):
#   (1) テスト開始時点(BASELINE_SUPERVISOR_PIDS)に居なかった
#   (2) 祖先にテスト開始前の supervisor が居ない
#   (3) コマンドラインが `bash <path>/scripts/watcher_supervisor.sh` の起動形そのもの
#   (4) 少し待っても生きている(一時の子ではない)
assert_no_supervisor_process_leak() {
    local ps_snapshot after pid cur ppid_of args seen leaked=""
    local candidates=""
    ps_snapshot="$(ps -eo pid=,ppid=)"
    after="$(pgrep -f 'scripts/watcher_supervisor.sh' | sort -n | tr '\n' ' ')"
    for pid in $after; do
        case " $BASELINE_SUPERVISOR_PIDS " in *" $pid "*) continue ;; esac
        cur="$pid"
        seen=0
        while :; do
            ppid_of="$(printf '%s\n' "$ps_snapshot" | awk -v p="$cur" '$1 == p { print $2; exit }')"
            if [ -z "$ppid_of" ]; then
                seen=1
                break
            fi
            case " $BASELINE_SUPERVISOR_PIDS " in *" $ppid_of "*) seen=1; break ;; esac
            [ "$ppid_of" -le 1 ] && break
            cur="$ppid_of"
        done
        [ "$seen" -eq 1 ] && continue
        args="$(ps -p "$pid" -o args= 2>/dev/null)"
        [[ "$args" =~ ^(/[^[:space:]]*/)?bash[[:space:]]+[^[:space:]]*scripts/watcher_supervisor\.sh([[:space:]]|$) ]] || continue
        candidates="$candidates $pid"
    done
    if [ -n "$candidates" ]; then
        sleep 0.5
        for pid in $candidates; do
            args="$(ps -p "$pid" -o args= 2>/dev/null)"
            [[ "$args" =~ scripts/watcher_supervisor\.sh ]] && leaked="$leaked $pid"
        done
    fi
    if [ -n "$leaked" ]; then
        echo "supervisor process leaked:$leaked" >&2
        return 1
    fi
}

run_start_supervisor_case() {
    local fake_proclist="$1"

    run timeout 5 env \
        SPAWN_LOG="$SPAWN_LOG" \
        FAKE_PROCLIST="$fake_proclist" \
        bash -c '
            source "'"$LIFECYCLE_SCRIPT"'" >/dev/null 2>&1

            nohup() { echo "SPAWNED $*" >> "$SPAWN_LOG"; }
            disown() { :; }
            pgrep() {
                local pattern="${!#}"
                printf "%s\n" "$FAKE_PROCLIST" | grep -Eq -- "$pattern"
            }

            start_watcher_supervisor_if_missing "'"$PROJECT_ROOT"'" "'"$LOG_FILE"'"
        '
}

@test "source lib/watcher_lifecycle.sh は副作用なく関数定義のみ読み込む" {
    run timeout 3 bash -c 'source "'"$LIFECYCLE_SCRIPT"'" >/dev/null 2>&1; echo SOURCED_OK'
    [ "$status" -eq 0 ]
    [[ "$output" == *"SOURCED_OK"* ]]
    assert_no_supervisor_process_leak
}

@test "未起動時: watcher_supervisor.sh が存在しなければ nohup 経由で起動される" {
    run_start_supervisor_case ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"[START]"* ]]
    run timeout 5 cat "$SPAWN_LOG"
    [[ "$output" == *"SPAWNED bash $PROJECT_ROOT/scripts/watcher_supervisor.sh"* ]]
    assert_no_supervisor_process_leak
}

@test "起動済み時: watcher_supervisor.sh が既存なら二重起動しない" {
    run_start_supervisor_case "scripts/watcher_supervisor.sh"
    [ "$status" -eq 0 ]
    [[ "$output" == *"[OK]"* ]]
    [[ "$output" == *"二重起動せず"* ]]
    [ ! -s "$SPAWN_LOG" ]
    assert_no_supervisor_process_leak
}

@test "wait_for_process_pid: 対象プロセスが即座に存在すればPIDを返す" {
    run timeout 5 env FAKE_PROCLIST="scripts/dummy_watcher.sh" bash -c '
        source "'"$LIFECYCLE_SCRIPT"'" >/dev/null 2>&1
        pgrep() {
            local pattern="${!#}"
            if printf "%s\n" "$FAKE_PROCLIST" | grep -Eq -- "$pattern"; then
                echo 12345
            fi
        }
        wait_for_process_pid "scripts/dummy_watcher.sh" 3
    '
    [ "$status" -eq 0 ]
    [ "$output" = "12345" ]
}

@test "wait_for_process_pid: 対象プロセスが最終的に見つからなければタイムアウトしexit 1を返す" {
    run timeout 5 env FAKE_PROCLIST="" bash -c '
        source "'"$LIFECYCLE_SCRIPT"'" >/dev/null 2>&1
        pgrep() { return 1; }
        wait_for_process_pid "scripts/dummy_watcher.sh" 2
    '
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

# cmd_116 S-2: WATCHER_STATUS虚偽表示の根本原因は、wait_for_process_pid()の
# タイムアウトを呼び出し側が無条件で「未起動」という確定断定にフォールバック
# させていたこと(pgrep -f のパターン照合不一致は「見つからない」≠「本当に停止」)。
# watcher_status_display()は稼働中/停止中/unknown(判定不能)の三値を返す。
# 受け入れ条件: 「稼働中」ケースはモックではなく実プロセスに対する実pgrepで検証する
# (表示ロジック単体テストでは不可、という指示書要件に対応)。

@test "watcher_status_display 実機: 実際に起動中のダミープロセスに対して稼働中(PID=...)を返す" {
    local marker="test_dummy_watcher_process_cmd116_$$"
    ( exec -a "$marker" sleep 20 ) &
    local dummy_pid=$!
    # execで名前が付け替わるまでの猶予
    for _ in 1 2 3 4 5; do
        pgrep -f "$marker" >/dev/null 2>&1 && break
        sleep 0.2
    done

    # marker文字列をbash -cのスクリプト本文へ直接埋め込むと、その呼び出し自身の
    # argv(/proc/PID/cmdline)にmarkerが含まれてしまいpgrep -fが自己一致して
    # しまう(ダミープロセスを検出しなくても常に「稼働中」になる誤検証)。
    # `env VAR=value cmd`もVAR=valueがそのenvプロセス自身のargvに現れるため
    # 同じ穴に落ちる(実際に踏んで発見・修正した)。exportしたシェル変数は
    # execve()時にenvp経由で継承されargvには現れないため、これを使う。
    export MARKER="$marker"
    run timeout 5 bash -c '
        source "'"$LIFECYCLE_SCRIPT"'" >/dev/null 2>&1
        watcher_status_display "$MARKER" 3
    '
    unset MARKER

    kill "$dummy_pid" 2>/dev/null || true
    wait "$dummy_pid" 2>/dev/null || true

    [ "$status" -eq 0 ]
    [[ "$output" == "稼働中(PID="* ]]
}

@test "watcher_status_display 実機: 存在しないプロセス名では停止中を返す(実pgrep・モックなし)" {
    local marker="test_dummy_watcher_process_never_exists_cmd116_$$"

    # 上記と同じ自己一致回避のためexportしたシェル変数(argvに現れない)経由で渡す。
    export MARKER="$marker"
    run timeout 5 bash -c '
        source "'"$LIFECYCLE_SCRIPT"'" >/dev/null 2>&1
        watcher_status_display "$MARKER" 1
    '
    unset MARKER

    [ "$status" -eq 1 ]
    [ "$output" = "停止中" ]
}

@test "watcher_status_display: pgrep自体が異常終了(rc>=2)した場合はunknownを返し停止中と断定しない" {
    run timeout 5 bash -c '
        source "'"$LIFECYCLE_SCRIPT"'" >/dev/null 2>&1
        pgrep() { return 2; }
        watcher_status_display "scripts/dummy_watcher.sh" 2
    '
    [ "$status" -eq 2 ]
    [ "$output" = "unknown" ]
}

# ── cmd_554: github_bell の受け手の起こし方(start_github_bell_if_missing と出陣の呼び) ──

# 偽の受け手: 境の A と同じく flock で 1 つだけ動く。起きた回を starts に残し、少しで自分から終わる
fake_bell_camp() {
    BELL="$BATS_TEST_TMPDIR/camp"
    mkdir -p "$BELL/scripts" "$BELL/logs"
    cat > "$BELL/scripts/github_bell_listener.sh" <<'FAKE'
#!/usr/bin/env bash
d="$(cd "$(dirname "$0")/.." && pwd)"
exec 8>"$d/logs/bell.lock"
flock -n 8 || exit 0
echo start >> "$d/starts"
sleep 4
: > "$d/ended"
FAKE
}
wait_bell_end() {
    local i
    for i in $(seq 1 100); do [ -e "$BELL/ended" ] && return 0; sleep 0.1; done
    return 1
}
call_bell() { bash -c 'source "$1"; line=$(start_github_bell_if_missing "$2") || true; echo "$line"' _ "$LIFECYCLE_SCRIPT" "$BELL"; }

@test "github_bell: 受け手の file が無ければ何も起こさず rc 0" {
    mkdir -p "$BATS_TEST_TMPDIR/camp"
    BELL="$BATS_TEST_TMPDIR/camp"
    run call_bell
    [ "$status" -eq 0 ]
    [[ "$output" == *"[SKIP]"* ]]
    [ ! -e "$BELL/logs" ]
}

@test "github_bell: 2 度呼んでも 1 つしか起きない。呼び手は受け手の終わりを待たない" {
    fake_bell_camp
    local t0 took
    t0=$(date +%s%N)
    run call_bell
    took=$((($(date +%s%N) - t0) / 1000000))
    [ "$status" -eq 0 ]
    [[ "$output" == *"[START]"* ]]
    echo "first call took ${took}ms"
    [ "$took" -lt 2000 ]
    run call_bell          # 間を空けない 2 度目(pgrep が見落としても受け手の flock が 1 つに止める)
    [ "$status" -eq 0 ]
    sleep 0.7
    run call_bell          # 受け手が居る時の 3 度目
    [[ "$output" == *"[OK]"* ]]
    wait_bell_end
    [ "$(grep -c start "$BELL/starts")" -eq 1 ]
}

@test "github_bell: 出陣は schedule-guard の後に呼び、起こしが失敗しても set -e の出陣は進む" {
    local dep="$PROJECT_ROOT/shutsujin_departure.sh" guard bell block
    guard=$(grep -n 'schedule-guard" --at-start' "$dep" | head -1 | cut -d: -f1)
    bell=$(grep -n '_github_bell_line=$(start_github_bell_if_missing' "$dep" | head -1 | cut -d: -f1)
    [ -n "$guard" ] && [ -n "$bell" ] && [ "$bell" -gt "$guard" ]
    # 呼びは自分の if の塊(schedule-daily の if の外)に置く
    [[ "$(sed -n "$((bell - 1))p" "$dep")" == '    if [ -x "$SCRIPT_DIR/scripts/github_bell_listener.sh" ]; then' ]]
    block="$(sed -n "$((bell - 1)),$((bell + 2))p" "$dep")"
    local camp="$BATS_TEST_TMPDIR/dep"
    mkdir -p "$camp/scripts"
    : > "$camp/scripts/github_bell_listener.sh"
    chmod +x "$camp/scripts/github_bell_listener.sh"
    run bash -c 'set -e; SCRIPT_DIR="$2"; start_github_bell_if_missing() { echo failed; return 1; }; eval "$1"; echo after' _ "$block" "$camp"
    [ "$status" -eq 0 ]
    [[ "$output" == *"failed"*"after"* ]]
    run bash -c 'set -e; SCRIPT_DIR="$2"; eval "$1"; echo after' _ "$block" "$camp"   # 関数が無くても進む
    [ "$status" -eq 0 ]
    [[ "$output" == *"after"* ]]
    run bash -c 'set -e; SCRIPT_DIR=/nowhere; start_github_bell_if_missing() { echo called; }; eval "$1"; echo after' _ "$block"
    [ "$output" = "after" ]
}
