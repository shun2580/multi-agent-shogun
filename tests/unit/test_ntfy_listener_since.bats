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

    # 偽の curl: 引数を記録し、MOCK_CURL_OUTPUT があれば流す
    cat > "$MOCK_BIN/curl" << 'CURL_MOCK'
#!/bin/bash
echo "$@" >> "$CURL_ARGS_LOG"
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

    touch "$INBOX_LOG" "$CURL_ARGS_LOG"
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

write_message() {
    # $1=id $2=message
    printf '{"event":"message","id":"%s","time":1234567890,"message":"%s","tags":[]}\n' "$1" "$2" > "$MOCK_CURL_OUTPUT"
}

@test "T-SINCE-001: first start without an id file subscribes with since=12h" {
    [ ! -e "$LAST_ID_FILE" ]
    run_listener
    first_curl_call | grep -qF "https://ntfy.sh/$DUMMY_TOPIC/json?since=12h"
}

@test "T-SINCE-002: after a stored message the next start subscribes with since=<last id>" {
    write_message "abcDEF123456" "first message"
    run_listener
    # 1 回目の購読は初回の形
    first_curl_call | grep -qF "json?since=12h"
    # 書けた後に id が残る
    [ "$(cat "$LAST_ID_FILE")" = "abcDEF123456" ]
    grep -qF "first message" "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
    # 2 度目の出陣(2 度目の process)は since=<最後の id>
    : > "$CURL_ARGS_LOG"
    rm -f "$MOCK_CURL_OUTPUT"
    run_listener
    first_curl_call | grep -qF "https://ntfy.sh/$DUMMY_TOPIC/json?since=abcDEF123456"
}

@test "T-SINCE-003: a message that could not be written does not advance the id" {
    printf 'oldID0000001\n' > "$LAST_ID_FILE"
    write_message "newID0000002" "could not be stored"
    # ntfy_inbox を dir に替えて書けぬ形にする(root でも効く)
    rm "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
    mkdir "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
    run_listener
    # 前の id から取り直しておる
    first_curl_call | grep -qF "json?since=oldID0000001"
    # id は進まぬ・起こしも出ぬ
    [ "$(cat "$LAST_ID_FILE")" = "oldID0000001" ]
    [ ! -s "$INBOX_LOG" ]
    rmdir "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
    echo "inbox:" > "$MOCK_PROJECT/queue/ntfy_inbox.yaml"
}

@test "T-SINCE-004: a corrupt id file falls back to the first-start form" {
    printf 'bad id; echo pwn\n' > "$LAST_ID_FILE"
    run_listener
    first_curl_call | grep -qF "json?since=12h"
    [ -z "$(first_curl_call | grep -F "pwn" || true)" ]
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
    [ "$(wc -l < "$CURL_ARGS_LOG")" -ge 2 ]
    [ "$(grep -c 'since=oldID0000001' "$CURL_ARGS_LOG")" -eq "$(wc -l < "$CURL_ARGS_LOG")" ]
    grep -q "reconnecting" "$TEST_TMPDIR/listener_stderr.log"
}
