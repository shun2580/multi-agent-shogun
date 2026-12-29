#!/usr/bin/env bats
# test_ntfy_listener_since.bats — ntfy_listener の since= 追従 (cmd_449 / subtask_449a)
#
# 落ちていた間・つなぎ直しの間に殿が送った文を取りこぼさぬよう、つなぐ時に since= を付ける。
# curl は偽に替える(本物の ntfy.sh へはつながぬ)。
#
#   T-SINCE-001: 初回(id の file 無し)は since=12h
#   T-SINCE-002: 文を受けて書けた後の 2 度目は since=<最後の id>
#   T-SINCE-003: 書けなかった文の後は id を進めぬ(前の id のまま)
#   T-SINCE-004: 壊れた id の file は初回の形(since=12h)
#   T-SINCE-005: 既に ntfy_inbox にある id は足さず・起こさず・id だけ進める(二重を弾く)
#   T-SINCE-006: topic・認証の値が stderr に出ない(since の行を足しても)
#   T-SINCE-007: 1 つの流れで A(書けぬ)→B(書ける)でも id は前のまま・B を足さず・
#                つなぎ直しは前の id から(A から受け直す)

setup_file() {
    export PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    [ -x "$PROJECT_ROOT/.venv/bin/python3" ] || skip "python3 not found in .venv"
}

setup() {
    export TEST_TMPDIR="$(mktemp -d "$BATS_TMPDIR/ntfy_since_test.XXXXXX")"
    export MOCK_PROJECT="$TEST_TMPDIR/mock_project"
    export MOCK_BIN="$TEST_TMPDIR/mock_bin"
    export INBOX_LOG="$TEST_TMPDIR/inbox.log"
    export MOCK_CURL_OUTPUT="$TEST_TMPDIR/curl_output.json"
    export CURL_ARGS_LOG="$TEST_TMPDIR/curl_args.log"
    export CURL_CONF_LOG="$TEST_TMPDIR/curl_conf.log"
    export LAST_ID_FILE="$MOCK_PROJECT/logs/ntfy_listener.last_id"

    mkdir -p "$MOCK_PROJECT"/{config,lib,scripts,queue,logs/ntfy_inbox_corrupt}
    mkdir -p "$MOCK_PROJECT/.venv/bin" "$MOCK_BIN"

    export SHOGUN_SECRETS_FILE="$TEST_TMPDIR/secrets.env"
    export DUMMY_TOPIC="test-since-topic-12345"
    export DUMMY_TOKEN="tk_dummy_since_token_0001"
    printf 'NTFY_TOPIC=%s\nNTFY_TOKEN=%s\n' "$DUMMY_TOPIC" "$DUMMY_TOKEN" > "$SHOGUN_SECRETS_FILE"

    cp "$PROJECT_ROOT/lib/ntfy_auth.sh" "$MOCK_PROJECT/lib/"

    # FAIL_MSG_ID と同じ id の文を書く呼び(python3 -  と MSG_ID)だけ失敗させる仕掛け(T-SINCE-007 用)
    cat > "$MOCK_PROJECT/.venv/bin/python3" << WRAPPER
#!/bin/sh
if [ "\$1" = "-" ] && [ -n "\${FAIL_MSG_ID:-}" ] && [ "\${MSG_ID:-}" = "\$FAIL_MSG_ID" ]; then
    cat > /dev/null
    exit 1
fi
exec "$PROJECT_ROOT/.venv/bin/python3" "\$@"
WRAPPER
    chmod +x "$MOCK_PROJECT/.venv/bin/python3"

    echo "inbox:" > "$MOCK_PROJECT/queue/ntfy_inbox.yaml"

    # 偽の curl: 命令の行と -K の設定(1 呼び 1 行)を記録し、MOCK_CURL_OUTPUT があれば流す
    cat > "$MOCK_BIN/curl" << 'CURL_MOCK'
#!/bin/bash
echo "$@" >> "$CURL_ARGS_LOG"
conf="" prev=""
for a in "$@"; do
    [ "$prev" = "-K" ] && conf="$(cat "$a")"
    prev="$a"
done
printf '%s\n' "${conf//$'\n'/ }" >> "$CURL_CONF_LOG"
if [ -f "$MOCK_CURL_OUTPUT" ]; then
    cat "$MOCK_CURL_OUTPUT"
fi
CURL_MOCK
    chmod +x "$MOCK_BIN/curl"

    cat > "$MOCK_PROJECT/scripts/inbox_write.sh" << 'INBOX_MOCK'
#!/bin/bash
echo "$@" >> "$INBOX_LOG"
INBOX_MOCK
    chmod +x "$MOCK_PROJECT/scripts/inbox_write.sh"

    sed "s|^SCRIPT_DIR=.*|SCRIPT_DIR=\"$MOCK_PROJECT\"|" \
        "$PROJECT_ROOT/scripts/ntfy_listener.sh" \
        > "$MOCK_PROJECT/ntfy_listener_test.sh"
    chmod +x "$MOCK_PROJECT/ntfy_listener_test.sh"

    touch "$INBOX_LOG" "$CURL_ARGS_LOG" "$CURL_CONF_LOG"
    export PATH="$MOCK_BIN:$PATH"
}

teardown() {
    chmod 755 "$MOCK_PROJECT/queue" 2>/dev/null || true
    rm -rf "$TEST_TMPDIR"
}

run_listener() {
    timeout 3 bash "$MOCK_PROJECT/ntfy_listener_test.sh" 2>"$TEST_TMPDIR/listener_stderr.log" || true
}

# 1 行目の curl 呼びの引数(1 回目)・2 回目の呼びを取り出す補助
first_curl_call() { sed -n '1p' "$CURL_ARGS_LOG"; }
first_curl_conf() { sed -n '1p' "$CURL_CONF_LOG"; }

write_message() {
    # $1=id $2=message
    printf '{"event":"message","id":"%s","time":1234567890,"message":"%s","tags":[]}\n' "$1" "$2" > "$MOCK_CURL_OUTPUT"
}

@test "T-SINCE-001: first start without an id file subscribes with since=12h" {
    [ ! -e "$LAST_ID_FILE" ]
    run_listener
    first_curl_conf | grep -qF "https://ntfy.sh/$DUMMY_TOPIC/json?since=12h"
}

@test "T-SINCE-002: after a stored message the next start subscribes with since=<last id>" {
    write_message "abcDEF123456" "first message"
    run_listener
    # 1 回目の購読は初回の形
    first_curl_conf | grep -qF "json?since=12h"
    # 書けた後に id が残る
    [ "$(cat "$LAST_ID_FILE")" = "abcDEF123456" ]
    grep -qF "first message" "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
    # 2 度目の出陣(2 度目の process)は since=<最後の id>
    : > "$CURL_CONF_LOG"
    rm -f "$MOCK_CURL_OUTPUT"
    run_listener
    first_curl_conf | grep -qF "https://ntfy.sh/$DUMMY_TOPIC/json?since=abcDEF123456"
}

@test "T-SINCE-003: a message that could not be written does not advance the id" {
    printf 'oldID0000001\n' > "$LAST_ID_FILE"
    write_message "newID0000002" "could not be stored"
    # ntfy_inbox を dir に替えて書けぬ形にする(root でも効く)
    rm "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
    mkdir "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
    run_listener
    # 前の id から取り直しておる
    first_curl_conf | grep -qF "json?since=oldID0000001"
    # id は進まぬ・起こしも出ぬ
    [ "$(cat "$LAST_ID_FILE")" = "oldID0000001" ]
    [ ! -s "$INBOX_LOG" ]
    rmdir "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
    echo "inbox:" > "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
}

@test "T-SINCE-004: a corrupt id file falls back to the first-start form" {
    printf 'bad id; echo pwn\n' > "$LAST_ID_FILE"
    run_listener
    first_curl_conf | grep -qF "json?since=12h"
    [ -z "$(cat "$CURL_ARGS_LOG" "$CURL_CONF_LOG" | grep -F "pwn" || true)" ]
}

@test "T-SINCE-005: an id already in ntfy_inbox is not added twice and does not wake shogun" {
    write_message "dupID0000003" "same message"
    run_listener
    [ "$(grep -c 'dupID0000003' "$MOCK_PROJECT/queue/ntfy_inbox.yaml")" -eq 1 ]
    [ "$(wc -l < "$INBOX_LOG")" -eq 1 ]
    # 同じ文がもう一度流れてきた(since= の取り直し)
    rm -f "$LAST_ID_FILE"
    run_listener
    [ "$(grep -c 'dupID0000003' "$MOCK_PROJECT/queue/ntfy_inbox.yaml")" -eq 1 ]
    [ "$(wc -l < "$INBOX_LOG")" -eq 1 ]
    # 二重でも id は進む
    [ "$(cat "$LAST_ID_FILE")" = "dupID0000003" ]
}

@test "T-SINCE-006: the since lines in stderr leak neither topic nor auth value" {
    write_message "leakChk00004" "x"
    run_listener
    grep -q "subscribing" "$TEST_TMPDIR/listener_stderr.log"
    [ "$(grep -cF "$DUMMY_TOPIC" "$TEST_TMPDIR/listener_stderr.log" || true)" -eq 0 ]
    [ "$(grep -cF "$DUMMY_TOKEN" "$TEST_TMPDIR/listener_stderr.log" || true)" -eq 0 ]
}

@test "T-SINCE-007: after an unwritable message A, a writable message B in the same stream does not advance the id; reconnect resumes from the last stored id" {
    printf 'oldID0000001\n' > "$LAST_ID_FILE"
    {
        printf '{"event":"message","id":"failA0000007","time":1234567890,"message":"message A cannot be stored","tags":[]}\n'
        printf '{"event":"message","id":"goodB0000008","time":1234567891,"message":"message B can be stored","tags":[]}\n'
    } > "$MOCK_CURL_OUTPUT"
    export FAIL_MSG_ID="failA0000007"
    # つなぎ直し(5 秒の後)まで見るため 8 秒走らせる
    timeout 8 bash "$MOCK_PROJECT/ntfy_listener_test.sh" 2>"$TEST_TMPDIR/listener_stderr.log" || true
    # id は前のまま(B へ進まぬ)
    [ "$(cat "$LAST_ID_FILE")" = "oldID0000001" ]
    # A は書けず、B も足さぬ(流れを断つ)・起こしも出ぬ
    [ "$(grep -c 'message A' "$MOCK_PROJECT/queue/ntfy_inbox.yaml" || true)" -eq 0 ]
    [ "$(grep -c 'message B' "$MOCK_PROJECT/queue/ntfy_inbox.yaml" || true)" -eq 0 ]
    [ ! -s "$INBOX_LOG" ]
    # つなぎ直しが起きており、どの購読も前の id から(A から受け直す)
    [ "$(wc -l < "$CURL_CONF_LOG")" -ge 2 ]
    [ "$(grep -c 'since=oldID0000001' "$CURL_CONF_LOG")" -eq "$(wc -l < "$CURL_CONF_LOG")" ]
    grep -q "reconnecting" "$TEST_TMPDIR/listener_stderr.log"
}

# ── cmd_541: つながったまま何も来なくなる相手に気づく・つなぎ直しの間 ──
#   T-STALL-001: 購読の curl に上限が付く(STALL は keepalive 45 秒の 3 回分より長い)
#   T-STALL-002: 何も来なくなった相手は切ってつなぎ直す(本物の curl・手元の偽の server)
#   T-STALL-003: keepalive が来続ける間は切らない
#   T-STALL-004: 止まった後のつなぎ直しは最後の id から。落とさず・二重に受けない
#   T-STALL-005: すぐ切れる事が続く時は間を倍にして上限で止め、長くつながった後は戻す

# 偽の server(127.0.0.1)。mode= silent / keepalive / resume。秒の上限で自分で終わる。
start_fake_ntfy() {
    local mode="$1"
    cat > "$TEST_TMPDIR/fake_ntfy.py" << 'PY'
import json, socket, sys, threading, time
port_file, req_log, mode = sys.argv[1:4]
count = [0]

def line(ev, mid, msg=""):
    return (json.dumps({"id": mid, "time": 1, "event": ev, "message": msg, "tags": []}) + "\n").encode()

def serve(conn):
    req = conn.recv(4096).decode("latin-1").split("\r\n")[0]
    count[0] += 1
    n = count[0]
    with open(req_log, "a") as f:
        f.write(req + "\n")
    try:
        conn.sendall(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" + line("open", "openEvent001"))
        if mode == "resume" and n == 1:
            conn.sendall(line("message", "msgAAAA00001", "message A"))
        if mode == "resume" and "since=msgAAAA00001" in req:
            conn.sendall(line("message", "msgAAAA00001", "message A"))
            conn.sendall(line("message", "msgBBBB00002", "message B"))
            conn.sendall(line("message", "msgCCCC00003", "message C"))
        while True:
            if mode == "keepalive":
                time.sleep(1)
                conn.sendall(line("keepalive", "keepAlive001"))
            elif not conn.recv(4096):
                break
    except OSError:
        pass

s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(16)
with open(port_file, "w") as f:
    f.write(str(s.getsockname()[1]))
while True:
    c, _ = s.accept()
    threading.Thread(target=serve, args=(c,), daemon=True).start()
PY
    : > "$TEST_TMPDIR/req.log"
    timeout 25 "$PROJECT_ROOT/.venv/bin/python3" -I "$TEST_TMPDIR/fake_ntfy.py" \
        "$TEST_TMPDIR/port" "$TEST_TMPDIR/req.log" "$mode" > /dev/null 2>&1 3>&- &
    local n=0
    while [ ! -s "$TEST_TMPDIR/port" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
    export FAKE_PORT="$(cat "$TEST_TMPDIR/port")"
    # 本物の curl を使い、-K の設定の宛先だけ手元の偽の server へ替える。ほかの宛先は拒む。
    export REAL_CURL="$(PATH="${PATH#"$MOCK_BIN":}" command -v curl)"
    cat > "$MOCK_BIN/curl" << 'CURL_REWRITE'
#!/bin/bash
echo "$@" >> "$CURL_ARGS_LOG"
args=(); conf=""; prev=""
for a in "$@"; do
    if [ "$prev" = "-K" ]; then
        conf="$(cat "$a")"
    else
        case "$a" in http://*|https://*) exit 97 ;; esac
        [ "$a" = "-K" ] || args+=("$a")
    fi
    prev="$a"
done
case "$conf" in *'url = "https://ntfy.sh/'*) ;; *) exit 97 ;; esac
exec "$REAL_CURL" --noproxy '*' "${args[@]}" \
    -K <(printf '%s\n' "$conf" | sed "s|^url = \"https://ntfy.sh/|url = \"http://127.0.0.1:${FAKE_PORT:?}/|")
CURL_REWRITE
    chmod +x "$MOCK_BIN/curl"
}

# 試験の時だけ上限の秒を縮める
shorten_listener() {
    local name value
    for name in "$@"; do
        value="${name#*=}"; name="${name%%=*}"
        grep -q "^${name}=" "$MOCK_PROJECT/ntfy_listener_test.sh" || return 1
        sed -i "s|^${name}=.*|${name}=${value}|" "$MOCK_PROJECT/ntfy_listener_test.sh"
    done
}

run_listener_for() {
    timeout "$1" bash "$MOCK_PROJECT/ntfy_listener_test.sh" 2>"$TEST_TMPDIR/listener_stderr.log" 3>&- || true
}

@test "T-STALL-001: the subscription has a connect limit and a no-data limit longer than three keepalives" {
    run_listener
    first_curl_call | grep -qF -- "--connect-timeout 30"
    first_curl_call | grep -qF -- "--speed-limit 1"
    local stall
    stall="$(first_curl_call | sed -n 's/.*--speed-time \([0-9]*\).*/\1/p')"
    [ "$stall" -gt $((45 * 3)) ]
}

@test "T-STALL-002: a connection that goes silent is cut and reconnected" {
    start_fake_ntfy silent
    shorten_listener STALL_SECONDS=2 RETRY_MIN=1
    run_listener_for 16
    [ "$(grep -c 'GET ' "$TEST_TMPDIR/req.log")" -ge 2 ]
    grep -q "reconnecting" "$TEST_TMPDIR/listener_stderr.log"
}

@test "T-STALL-003: a connection that keeps sending keepalives is not cut" {
    start_fake_ntfy keepalive
    shorten_listener STALL_SECONDS=3 RETRY_MIN=1
    run_listener_for 14
    [ "$(grep -c 'GET ' "$TEST_TMPDIR/req.log")" -eq 1 ]
    [ "$(grep -c 'reconnecting' "$TEST_TMPDIR/listener_stderr.log" || true)" -eq 0 ]
}

@test "T-STALL-004: after a stall the reconnect resumes from the last id; nothing is lost or taken twice" {
    start_fake_ntfy resume
    shorten_listener STALL_SECONDS=2 RETRY_MIN=1
    run_listener_for 18
    grep -q 'since=msgAAAA00001' "$TEST_TMPDIR/req.log"
    local m
    for m in A B C; do
        [ "$(grep -c "message: message $m" "$MOCK_PROJECT/queue/ntfy_inbox.yaml")" -eq 1 ]
    done
    [ "$(wc -l < "$INBOX_LOG")" -eq 3 ]
    [ "$(cat "$LAST_ID_FILE")" = "msgCCCC00003" ]
}

@test "T-STALL-005: quick drops back off to a cap, and a long connection resets the wait" {
    # 偽の curl: 4 回目の呼びだけ 3 秒つながり、ほかはすぐ終わる
    cat > "$MOCK_BIN/curl" << 'CURL_DROP'
#!/bin/bash
echo "$@" >> "$CURL_ARGS_LOG"
[ "$(wc -l < "$CURL_ARGS_LOG")" -eq 4 ] && sleep 3
exit 7
CURL_DROP
    chmod +x "$MOCK_BIN/curl"
    shorten_listener RETRY_MIN=1 RETRY_MAX=3 RETRY_STABLE=2
    run_listener_for 12
    local waits
    waits="$(sed -n 's/.*reconnecting in \([0-9]*\)s.*/\1/p' "$TEST_TMPDIR/listener_stderr.log" | head -5 | tr '\n' ' ')"
    [ "$waits" = "1 2 3 1 2 " ]
}

# ── cmd_541: 受けの記録(logs/ntfy_listener.log)──
#   T-LOG-001: 受けた文の本文は書かず、id と長さだけ(topic・認証の値も出ない)
#   T-LOG-002: 上限を超えた記録は .1 へ写して空にする。足して書く形のまま増え続けない
#   T-LOG-003: 陣立ては受けの出力を logs/ntfy_listener.log へ足して書く

@test "T-LOG-001: a received message is logged by id and length, never by its text" {
    write_message "logChk000009" "himitsu-no-honbun"
    run_listener
    grep -qF "Received: id=logChk000009 chars=17" "$TEST_TMPDIR/listener_stderr.log"
    [ "$(grep -cF "himitsu-no-honbun" "$TEST_TMPDIR/listener_stderr.log" || true)" -eq 0 ]
    [ "$(grep -cF "$DUMMY_TOPIC" "$TEST_TMPDIR/listener_stderr.log" || true)" -eq 0 ]
    [ "$(grep -cF "$DUMMY_TOKEN" "$TEST_TMPDIR/listener_stderr.log" || true)" -eq 0 ]
    grep -qF "himitsu-no-honbun" "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
}

@test "T-LOG-002: a log over the cap is copied to .1 and emptied while the listener appends to it" {
    local log="$MOCK_PROJECT/logs/ntfy_listener.log"
    sed -i 's|^LOG_MAX_BYTES=.*|LOG_MAX_BYTES=2000|' "$MOCK_PROJECT/ntfy_listener_test.sh"
    head -c 5000 /dev/zero | tr '\0' 'o' > "$log"
    timeout 3 bash "$MOCK_PROJECT/ntfy_listener_test.sh" >>"$log" 2>&1 || true
    [ "$(wc -c < "$log.1")" -ge 5000 ]
    [ "$(wc -c < "$log")" -lt 2200 ]
    grep -q "subscribing" "$log"
    [ "$(tr -cd '\000' < "$log" | wc -c)" -eq 0 ]
}

@test "T-LOG-003: the departure script appends the listener output to logs/ntfy_listener.log" {
    local line
    line="$(grep -F 'nohup bash "$SCRIPT_DIR/scripts/ntfy_listener.sh"' "$PROJECT_ROOT/shutsujin_departure.sh")"
    [[ "$line" == *'>>"$SCRIPT_DIR/logs/ntfy_listener.log" 2>&1 &'* ]]
    [[ "$line" != *'/dev/null'* ]]
}

# ── cmd_541: 秘匿値を命令の行に載せない ──
#   T-ARGV-001: 購読の curl の命令の行に topic・認証の値・URL が無く、-K の設定は元と同じ URL と認証
#   T-ARGV-002: basic 認証でも同じ(命令の行に user・password が無い)
#   T-ARGV-003: 認証なしは URL だけ

# 命令の行に、渡した字が 1 つも無い事を見る
argv_has_none() {
    local word
    [ -s "$CURL_ARGS_LOG" ] || return 1
    for word in "$@"; do
        [ "$(grep -cF -- "$word" "$CURL_ARGS_LOG" || true)" -eq 0 ] || return 1
    done
}

@test "T-ARGV-001: the subscription keeps topic and token off the command line and passes the same URL and header" {
    run_listener
    argv_has_none "$DUMMY_TOPIC" "$DUMMY_TOKEN" "Authorization" "Bearer" "ntfy.sh"
    first_curl_call | grep -qF -- "-K "
    [ "$(first_curl_conf)" = "header = \"Authorization: Bearer $DUMMY_TOKEN\" url = \"https://ntfy.sh/$DUMMY_TOPIC/json?since=12h\"" ]
}

@test "T-ARGV-002: basic auth is passed by config, not on the command line" {
    printf 'NTFY_TOPIC=%s\nNTFY_USER=dummyuser01\nNTFY_PASS=dummypass02\n' "$DUMMY_TOPIC" > "$SHOGUN_SECRETS_FILE"
    run_listener
    argv_has_none "$DUMMY_TOPIC" "dummyuser01" "dummypass02" "ntfy.sh"
    [ "$(first_curl_conf)" = "user = \"dummyuser01:dummypass02\" url = \"https://ntfy.sh/$DUMMY_TOPIC/json?since=12h\"" ]
    grep -q "auth: basic" "$TEST_TMPDIR/listener_stderr.log"
}

@test "T-ARGV-003: without auth the config holds only the URL" {
    printf 'NTFY_TOPIC=%s\n' "$DUMMY_TOPIC" > "$SHOGUN_SECRETS_FILE"
    unset NTFY_TOKEN NTFY_USER NTFY_PASS
    run_listener
    argv_has_none "$DUMMY_TOPIC" "ntfy.sh"
    [ "$(first_curl_conf)" = "url = \"https://ntfy.sh/$DUMMY_TOPIC/json?since=12h\"" ]
}
