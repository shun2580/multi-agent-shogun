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

# ── cmd_556: Slack の受け手の起こし方(start_slack_bridge_if_missing と出陣の呼び) ──

# 偽の受け手: 境の A と同じく flock で 1 つだけ動く。起きた回と引数を starts に残し、少しで自分から終わる
fake_slack_camp() {
    CAMP="$BATS_TEST_TMPDIR/camp"
    export SLACK_TEST=1 NTFY_DRY_RUN=1 SLACK_QUEUE_DIR="$CAMP/slack_queue" SLACK_STATE_DIR="$CAMP/slack_state"
    mkdir -p "$CAMP/scripts" "$CAMP/logs" "$CAMP/.venv/bin"
    ln -s "$(command -v python3)" "$CAMP/.venv/bin/python3"
    cat > "$CAMP/scripts/slack_bridge.py" <<'FAKE'
import fcntl, os, sys, time
d = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
lock = open(os.path.join(d, 'logs', 'bridge.lock'), 'a')
try:
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    sys.exit(0)
with open(os.path.join(d, 'starts'), 'a') as f:
    f.write('start %s\n' % ' '.join(sys.argv[1:]))
time.sleep(4)
open(os.path.join(d, 'ended'), 'w').close()
FAKE
}
call_slack() { bash -c 'source "$1"; line=$(start_slack_bridge_if_missing "$2") || true; echo "$line"' _ "$LIFECYCLE_SCRIPT" "$CAMP"; }
wait_slack_end() {
    local i
    for i in $(seq 1 100); do [ -e "$CAMP/ended" ] && return 0; sleep 0.1; done
    return 1
}

@test "slack_bridge: 受け手の file か本陣の python が無ければ何も起こさず rc 0" {
    CAMP="$BATS_TEST_TMPDIR/camp"
    mkdir -p "$CAMP/scripts"
    run call_slack
    [ "$status" -eq 0 ]
    [[ "$output" == *"[SKIP]"*"slack_bridge.py"* ]]
    : > "$CAMP/scripts/slack_bridge.py"
    run call_slack
    [ "$status" -eq 0 ]
    [[ "$output" == *"[SKIP]"*"python3"* ]]
    [ ! -e "$CAMP/logs" ]
}

@test "slack_bridge: 本陣の python で run を付けて起こす。2 度呼んでも 1 つ。呼び手は終わりを待たない" {
    fake_slack_camp
    local t0 took
    t0=$(date +%s%N)
    run call_slack
    took=$((($(date +%s%N) - t0) / 1000000))
    [ "$status" -eq 0 ]
    [[ "$output" == *"[START]"* ]]
    echo "first call took ${took}ms"
    [ "$took" -lt 2000 ]
    run call_slack
    [ "$status" -eq 0 ]
    sleep 0.7
    run call_slack
    [[ "$output" == *"[OK]"* ]]
    wait_slack_end
    [ "$(cat "$CAMP/starts")" = "start run" ]
}

@test "slack_bridge: 出陣は github_bell の次に呼び、起こしが失敗しても set -e の出陣は進む。部品が無ければ何も出さない" {
    local dep="$PROJECT_ROOT/shutsujin_departure.sh" bell slack block
    bell=$(grep -n '_github_bell_line=$(start_github_bell_if_missing' "$dep" | head -1 | cut -d: -f1)
    slack=$(grep -n '_slack_bridge_line=$(start_slack_bridge_if_missing' "$dep" | head -1 | cut -d: -f1)
    [ -n "$bell" ] && [ -n "$slack" ] && [ "$slack" -gt "$bell" ]
    [[ "$(sed -n "$((slack - 1))p" "$dep")" == '    if [ -f "$SCRIPT_DIR/scripts/slack_bridge.py" ]; then' ]]
    block="$(sed -n "$((slack - 1)),$((slack + 2))p" "$dep")"
    local camp="$BATS_TEST_TMPDIR/dep"
    mkdir -p "$camp/scripts"
    : > "$camp/scripts/slack_bridge.py"
    run bash -c 'set -e; SCRIPT_DIR="$2"; start_slack_bridge_if_missing() { echo failed; return 1; }; eval "$1"; echo after' _ "$block" "$camp"
    [ "$status" -eq 0 ]
    [[ "$output" == *"failed"*"after"* ]]
    run bash -c 'set -e; SCRIPT_DIR=/nowhere; start_slack_bridge_if_missing() { echo called; }; eval "$1"; echo after' _ "$block"
    [ "$output" = "after" ]
}

# ── cmd_556: --clean は inbox を空にする前に控える(lib/inbox_clean.sh) ──

clean_camp() {
    CAMP="$BATS_TEST_TMPDIR/clean"
    mkdir -p "$CAMP/queue/inbox" "$CAMP/queue/tasks" "$CAMP/queue/reports" "$CAMP/lib"
    cp "$PROJECT_ROOT/lib/inbox_clean.sh" "$CAMP/lib/"
    printf 'messages:\n- content: from the lord, not read yet\n  id: msg_a\n  read: false\n- content: old\n  id: msg_b\n  read: true\n' \
        > "$CAMP/queue/inbox/shogun.yaml"
    echo "messages:" > "$CAMP/queue/inbox/karo.yaml"
    printf 'messages: []\n' > "$CAMP/queue/inbox/gunshi.yaml"
    # the camp's own python, where the lib looks for it first (it notes that it was asked)
    mkdir -p "$CAMP/.venv/bin"
    printf '#!/usr/bin/env bash\necho asked >> "%s"\nexec "%s" "$@"\n' "$CAMP/python_asked" "$PROJECT_ROOT/.venv/bin/python3" \
        > "$CAMP/.venv/bin/python3"
    chmod +x "$CAMP/.venv/bin/python3"
}
run_clean() { timeout 30 bash -c 'set -e; source "$1"; shift; clean_inboxes "$@"; echo "rc=$?"' _ "$PROJECT_ROOT/lib/inbox_clean.sh" "$CAMP/queue" "$@"; }

@test "clean: 未読も含めて queue/archive へ写してから空にする。空の inbox は写さない。錠は残さない" {
    clean_camp
    cp "$CAMP/queue/inbox/shogun.yaml" "$BATS_TEST_TMPDIR/shogun.before"
    run run_clean shogun karo ashigaru1 gunshi
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [[ "$output" == *"shogun の inbox を控えた(未読 1 件)"* ]] || { echo "$output"; false; }
    [ "$(ls "$CAMP/queue/archive" | wc -l)" -eq 1 ]
    cmp "$BATS_TEST_TMPDIR/shogun.before" "$CAMP"/queue/archive/inbox_shogun_*_clean.yaml
    local a
    for a in shogun karo ashigaru1 gunshi; do
        [ "$(cat "$CAMP/queue/inbox/$a.yaml")" = "messages:" ]
    done
    [ -z "$(find "$CAMP/queue/inbox" -name '*.lock.d')" ]
    # 同じ秒にもう 1 度でも、前の控えは上書きしない
    printf 'messages:\n- {id: msg_c, content: second, read: false}\n' > "$CAMP/queue/inbox/shogun.yaml"
    run run_clean shogun
    [ "$(ls "$CAMP/queue/archive" | wc -l)" -eq 2 ]
    grep -q 'msg_a' "$CAMP"/queue/archive/inbox_shogun_*_clean.yaml
}

@test "clean: 書き手が錠を持っている間は待ち、その間に足された文も控えに入る" {
    clean_camp
    local lock="$CAMP/queue/inbox/shogun.yaml.lock" cleaner
    mkdir "$lock.d"
    exec 7>> "$lock"
    flock -x 7
    run_clean shogun > "$BATS_TEST_TMPDIR/out" 2>&1 7>&- &
    cleaner=$!
    sleep 0.6
    [ ! -e "$CAMP/queue/archive" ]   # まだ何もしていない
    printf -- '- {id: msg_late, content: written under the lock, read: false}\n' >> "$CAMP/queue/inbox/shogun.yaml"
    exec 7>&-
    rmdir "$lock.d"
    wait "$cleaner"
    grep -q 'msg_late' "$CAMP"/queue/archive/inbox_shogun_*_clean.yaml
    [ "$(cat "$CAMP/queue/inbox/shogun.yaml")" = "messages:" ]
    [ ! -e "$lock.d" ]
}

@test "clean: 錠が残ったままなら、そう言ってから控えて空にする(出陣は止めない)" {
    clean_camp
    mkdir "$CAMP/queue/inbox/shogun.yaml.lock.d"
    INBOX_CLEAN_LOCK_TIMEOUT=1 run run_clean shogun
    [ "$status" -eq 0 ]
    [[ "$output" == *"錠が取れないまま"* ]]
    [[ "$output" == *"rc=0"* ]]
    grep -q 'msg_a' "$CAMP"/queue/archive/inbox_shogun_*_clean.yaml
    [ "$(cat "$CAMP/queue/inbox/shogun.yaml")" = "messages:" ]
    [ -d "$CAMP/queue/inbox/shogun.yaml.lock.d" ]   # 自分の物でない錠は触らない
}

@test "clean: 控えが作れない時は、その inbox を空にしない" {
    clean_camp
    : > "$CAMP/queue/archive"   # dir の在る所に file
    cp "$CAMP/queue/inbox/shogun.yaml" "$BATS_TEST_TMPDIR/shogun.before"
    run run_clean shogun karo
    [ "$status" -eq 0 ]
    [[ "$output" == *"控えられないので、空にしない"* ]]
    cmp "$BATS_TEST_TMPDIR/shogun.before" "$CAMP/queue/inbox/shogun.yaml"
}

@test "clean: 出陣の --clean の塊そのもの(STEP 2)が、控えてから空にする" {
    clean_camp
    local dep="$PROJECT_ROOT/shutsujin_departure.sh" block
    block="$(awk '/^# STEP 2: /{s=1} s && /^if \[ "\$CLEAN_MODE" = true \]; then$/{b=1} b && /^else$/{exit} b' "$dep")"$'\nfi'
    [[ "$block" == *"clean_inboxes ./queue shogun karo"* ]]
    run bash -c 'set -e; cd "$2"; SCRIPT_DIR="$2"; CLEAN_MODE=true; _ASHIGARU_COUNT=2; _ASHIGARU_IDS_STR="ashigaru1 ashigaru2"
                 log_info() { echo "$1"; }; log_success() { echo "$1"; }; eval "$1"; echo after' _ "$block" "$CAMP"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [[ "$output" == *"after"* ]]
    grep -q 'msg_a' "$CAMP"/queue/archive/inbox_shogun_*_clean.yaml
    [ "$(cat "$CAMP/queue/inbox/shogun.yaml")" = "messages:" ]
    [ "$(cat "$CAMP/queue/inbox/ashigaru2.yaml")" = "messages:" ]
    grep -q 'status: idle' "$CAMP/queue/tasks/ashigaru2.yaml"
}

# 将軍の受け箱: 殿の未読 2・殿の既読 1・家老の未読 1
lord_inbox() { # <file>
    cat > "$1" <<'YAML'
messages:
- {id: msg_lord_new, from: lord, content: 返事は明日, read: false, type: ntfy_received, timestamp: '2026-12-31T09:00:00'}
- {id: msg_lord_read, from: lord, content: 読んだ文, read: true, type: ntfy_received, timestamp: '2026-12-31T08:00:00'}
- {id: msg_karo_new, from: karo, content: 家老の文, read: false, type: info, timestamp: '2026-12-31T09:10:00'}
- {id: msg_lord_new2, from: lord, content: もう 1 通, read: false, type: ntfy_received, timestamp: '2026-12-31T09:20:00'}
YAML
}
ids_of() { # <inbox or archive file>: 文の id を 1 行に
    "$PROJECT_ROOT/.venv/bin/python3" -I -c 'import sys, yaml
print(" ".join(m["id"] for m in (yaml.safe_load(open(sys.argv[1], encoding="utf-8")) or {}).get("messages") or []))' "$1"
}

@test "clean: 将軍の受け箱は、未読の殿の文だけを 1 度だけ残す。控えには全部。ほかの席は空にする" {
    clean_camp
    mv "$CAMP/queue/inbox" "$CAMP/linux_inbox"
    ln -s "$CAMP/linux_inbox" "$CAMP/queue/inbox"      # 出陣は inbox を link にする
    lord_inbox "$CAMP/queue/inbox/shogun.yaml"
    lord_inbox "$CAMP/queue/inbox/karo.yaml"
    chmod 640 "$CAMP/queue/inbox/shogun.yaml"
    run run_clean shogun karo
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [[ "$output" == *"殿の未読 2 件を残した"* ]] || { echo "$output"; false; }
    [ "$(ids_of "$CAMP/queue/inbox/shogun.yaml")" = "msg_lord_new msg_lord_new2" ]
    grep -q '返事は明日' "$CAMP/queue/inbox/shogun.yaml"
    [ "$(stat -c %a "$CAMP/queue/inbox/shogun.yaml")" = 640 ]
    [ -L "$CAMP/queue/inbox" ]
    [ "$(ids_of "$CAMP"/queue/archive/inbox_shogun_*_clean.yaml)" = "msg_lord_new msg_lord_read msg_karo_new msg_lord_new2" ]
    [ "$(cat "$CAMP/queue/inbox/karo.yaml")" = "messages:" ]
    [ -z "$(find -L "$CAMP/queue/inbox" -name '*.lock.d' -o -name '*.tmp')" ]
    # もう 1 度 --clean しても、残るのは同じ 2 通(増えない)
    run run_clean shogun
    [ "$(ids_of "$CAMP/queue/inbox/shogun.yaml")" = "msg_lord_new msg_lord_new2" ]
    # 残した受け箱は inbox_write でそのまま足せる形(陣の書き手が読める)
    [ "$(head -1 "$CAMP/queue/inbox/shogun.yaml")" = "messages:" ]
}

@test "clean: 将軍の受け箱が壊れている・形が違う時は、控えても空にしない" {
    clean_camp
    local broken
    for broken in $'messages:\n- {id: a, from: lord\n  read: false' 'messages: not-a-list' $'messages:\n- just words'; do
        printf '%s\n' "$broken" > "$CAMP/queue/inbox/shogun.yaml"
        cp "$CAMP/queue/inbox/shogun.yaml" "$BATS_TEST_TMPDIR/shogun.before"
        echo 'messages: [{id: k, read: true}]' > "$CAMP/queue/inbox/karo.yaml"
        run run_clean shogun karo
        [ "$status" -eq 0 ] || { echo "$output"; false; }
        [[ "$output" == *"読めないか、壊れている。空にしない"* ]] || { echo "$broken: $output"; false; }
        cmp "$BATS_TEST_TMPDIR/shogun.before" "$CAMP/queue/inbox/shogun.yaml"
        [ "$(cat "$CAMP/queue/inbox/karo.yaml")" = "messages:" ]
    done
}

@test "clean: 錠が取れず殿の未読が在る時は、将軍の受け箱に触らない" {
    clean_camp
    lord_inbox "$CAMP/queue/inbox/shogun.yaml"
    cp "$CAMP/queue/inbox/shogun.yaml" "$BATS_TEST_TMPDIR/shogun.before"
    mkdir "$CAMP/queue/inbox/shogun.yaml.lock.d"
    INBOX_CLEAN_LOCK_TIMEOUT=1 run run_clean shogun
    [ "$status" -eq 0 ]
    [[ "$output" == *"錠が取れず、殿の未読 2 件が在る。空にしない"* ]] || { echo "$output"; false; }
    cmp "$BATS_TEST_TMPDIR/shogun.before" "$CAMP/queue/inbox/shogun.yaml"
    grep -q 'msg_lord_new' "$CAMP"/queue/archive/inbox_shogun_*_clean.yaml
}

# B(556f2 の slack_intake.py)と重ねる: B は控えに在る文を「渡し済み」と見る。部品が無い木では落ちる(飛ばさない)
slack_b_camp() {
    clean_camp
    mkdir -p "$CAMP/scripts" "$CAMP/config"
    cp "$PROJECT_ROOT/scripts/slack_intake.py" "$PROJECT_ROOT/scripts/lord_reports.sh" "$CAMP/scripts/"
    cat > "$CAMP/scripts/slack_api.py" <<'FAKE'
import types
def load_config():
    return types.SimpleNamespace(owner_user_id="U0OWNER001", team_id="T0FAKETEAM", channel_id="D0FAKEDM01")
FAKE
    printf 'def lookup(thread_ts):\n    return None\n' > "$CAMP/scripts/slack_post.py"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$CAMP/ntfy.sh"
    chmod +x "$CAMP/ntfy.sh"
    export SLACK_TEST=1 NTFY_DRY_RUN=1 SLACK_NTFY_CMD="$CAMP/ntfy.sh" SHOGUN_SECRETS_FILE="$CAMP/no_secrets.env"
    export SLACK_QUEUE_DIR="$CAMP/queue" SLACK_STATE_DIR="$CAMP/slack_state" LORD_REPORTS_FILE="$CAMP/queue/lord_reports.yaml"
    echo "messages:" > "$CAMP/queue/inbox/shogun.yaml"
    SLACK_EVENT="{\"type\": \"message\", \"user\": \"U0OWNER001\", \"team\": \"T0FAKETEAM\", \"channel\": \"D0FAKEDM01\", \"channel_type\": \"im\", \"ts\": \"$(date +%s).000001\", \"text\": \"slack からの返事\"}"
}
intake() { "$CAMP/.venv/bin/python3" -I "$CAMP/scripts/slack_intake.py" "$@"; }
slack_copies() { grep -c 'content: slack からの返事' "$CAMP/queue/inbox/shogun.yaml" || true; }

@test "clean: Slack で届いた未読の殿の文は --clean の後も将軍の受け箱に 1 度だけ在り、2 度は渡らない" {
    slack_b_camp
    [ "$(intake accept --source=socket <<< "$SLACK_EVENT")" = new ]
    intake drain
    [ "$(slack_copies)" = 1 ]
    run run_clean shogun
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [ "$(slack_copies)" = 1 ]
    intake drain                                       # 書いた後の見直し(10 分の内)
    [ "$(slack_copies)" = 1 ]
    [ "$(intake accept --source=read <<< "$SLACK_EVENT")" = dup ]
    export SLACK_STATE_DIR="$CAMP/slack_state_lost"    # B の控えが失われて、読み直しで同じ文が来た
    [ "$(intake accept --source=read <<< "$SLACK_EVENT")" = new ]
    intake drain
    [ "$(slack_copies)" = 1 ]
}

@test "clean: 既読にした Slack の殿の文は残らず、B も渡し直さない" {
    slack_b_camp
    [ "$(intake accept --source=socket <<< "$SLACK_EVENT")" = new ]
    intake drain
    sed -i 's/read: false/read: true/' "$CAMP/queue/inbox/shogun.yaml"
    run run_clean shogun
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [ "$(cat "$CAMP/queue/inbox/shogun.yaml")" = "messages:" ]
    intake drain
    [ "$(slack_copies)" = 0 ]
}

# ── cmd_556: 呼び手の錠の持ち越しと、flock だけの書き手 ──

@test "slack_bridge: 呼び手が fd 9 の錠を持ったまま起こしても、受け手は錠を持ち越さない" {
    fake_slack_camp
    local lock="$BATS_TEST_TMPDIR/caller.lock" i
    run bash -c 'source "$1"; exec 9>"$3"; flock -n 9 || exit 9; line=$(start_slack_bridge_if_missing "$2") || true; echo "$line"' \
        _ "$LIFECYCLE_SCRIPT" "$CAMP" "$lock"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [[ "$output" == *"[START]"* ]]
    for i in $(seq 1 30); do [ -e "$CAMP/starts" ] && break; sleep 0.1; done
    [ -e "$CAMP/starts" ]
    flock -n "$lock" true          # 呼び手は終わった: 錠はすぐ取れる
    [ ! -e "$CAMP/ended" ]         # 受け手が終わったので空いたのではない
    wait_slack_end
}

@test "clean: .lock の flock だけを持つ書き手が居る間は空にせず、その間に足された文も控えに入る" {
    clean_camp
    local box="$CAMP/queue/inbox/shogun.yaml" cleaner
    cp "$box" "$BATS_TEST_TMPDIR/shogun.before"
    exec 7>> "$box.lock"
    flock -x 7                      # .lock.d は作らない
    INBOX_CLEAN_LOCK_TIMEOUT=10 run_clean shogun > "$BATS_TEST_TMPDIR/out" 2>&1 7>&- &
    cleaner=$!
    sleep 1
    [ ! -e "$CAMP/queue/archive" ]
    cmp "$BATS_TEST_TMPDIR/shogun.before" "$box"
    printf -- '- {id: msg_late, content: written under the flock, read: false}\n' >> "$box"
    exec 7>&-
    wait "$cleaner"
    grep -q 'msg_late' "$CAMP"/queue/archive/inbox_shogun_*_clean.yaml
    [ "$(cat "$box")" = "messages:" ]
    [ ! -e "$box.lock.d" ]
}
