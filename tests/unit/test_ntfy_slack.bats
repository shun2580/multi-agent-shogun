#!/usr/bin/env bats
# test_ntfy_slack.bats — cmd_556 部品 C の scripts/ntfy.sh への差。
# ntfy の側は偽の curl、Slack の側は偽の Slack(127.0.0.1)。本物へは何も出ない。

setup_file() {
    export PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
}

setup() {
    export M="$BATS_TEST_TMPDIR/mock"
    export D="$BATS_TEST_TMPDIR/fake"
    export BIN="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$M"/{config,lib,logs,queue,scripts/githooks/common} "$BIN"
    cp "$PROJECT_ROOT"/scripts/{ntfy.sh,slack_post.py,slack_api.py} "$M/scripts/"
    cp "$PROJECT_ROOT/scripts/githooks/common/leak_gate.py" "$M/scripts/githooks/common/"
    cp "$PROJECT_ROOT"/lib/{ntfy_auth.sh,night_quiet.sh,night_stop.sh} "$M/lib/"
    printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "$(dirname "$0")/../logs/karo_letters"\n' > "$M/scripts/inbox_write.sh"
    # 偽の curl: 呼びを 1 回ずつ残す。CURL_MODE= ok / 400 / fail / hang(--max-time まで黙って 28)
    cat > "$BIN/curl" << 'CURL'
#!/bin/bash
n=$(( $(cat "$M/curl_count" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$M/curl_count"
printf '%s\n' "$@" > "$M/curl_args.$n"
prev=""; max=10; body=""
for a in "$@"; do
    case "$prev" in
        -K) cat "$a" > "$M/curl_conf.$n" ;;
        --max-time) max="$a" ;;
        --data-raw) body="$a" ;;
    esac
    prev="$a"
done
printf '%s' "$body" > "$M/curl_body.$n"
case "${CURL_MODE:-ok}" in
    ok) echo 200 ;;
    400) echo 400 ;;
    fail) exit 6 ;;
    hang) sleep "$max"; exit 28 ;;
esac
CURL
    chmod +x "$BIN/curl"
    export PATH="$BIN:$PATH"
    [ "$(command -v curl)" = "$BIN/curl" ]
    FAKE="$PROJECT_ROOT/tests/helpers/fake_slack.py"
    export FAKE
    python3 -B "$FAKE" serve --dir "$D" 3>&- > /dev/null 2>&1 &
    python3 -B "$FAKE" wait --dir "$D"
    python3 -B "$FAKE" secrets "$D/secrets.env"
    printf 'NTFY_TOPIC=dummy-topic-for-test\n' >> "$D/secrets.env"
    export SLACK_QUEUE_DIR="$M/queue" SLACK_STATE_DIR="$M/logs/slack"
    export SLACK_TEST=1 SLACK_TEST_SLEEP_SCALE=0
    export SLACK_API_BASE="$(cat "$D/base_url")"
    export SHOGUN_SECRETS_FILE="$D/secrets.env"
    export SHOGUN_LEAK_WORDS_FILE="$BATS_TEST_TMPDIR/words"
    printf 'zzcorpname\n' > "$SHOGUN_LEAK_WORDS_FILE"
    export LORD_REPORTS_FILE="$M/queue/lord_reports.yaml"
    printf 'reports: []\n' > "$LORD_REPORTS_FILE"
    # 送りの道を試すので抑止の印を外す(curl は偽、topic も偽)
    unset NTFY_DRY_RUN __PREFLIGHT_TESTING__ __INBOX_WATCHER_TESTING__ SLACK_SETTINGS_FILE SLACK_NOW
}

teardown() {
    python3 -B "$FAKE" ctl --dir "$D" stop > /dev/null 2>&1 || true
}

flags() {
    printf 'features:\n  slack_send: %s\n  slack_receive: off\n  slack_main: %s\n' "$1" "${2:-off}" > "$M/config/settings.yaml"
}

send() { env -C "$M" bash "$M/scripts/ntfy.sh" "$@"; }

ctl() { python3 -B "$FAKE" ctl --dir "$D" "$@"; }

slack_texts() { ctl messages | python3 -c 'import json,sys
for m in json.load(sys.stdin): print(m["text"].replace("\n","\\n"))'; }

nslack() { ctl calls '{"method":"chat.postMessage"}' | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))'; }

ncurl() { cat "$M/curl_count" 2>/dev/null || echo 0; }

# the background sender may still be working when ntfy.sh has returned
wait_slack() {
    for _ in $(seq 1 50); do
        [ "$(nslack)" -ge "$1" ] && return 0
        sleep 0.1
    done
    return 1
}

ms() { echo $(( $(date +%s%N) / 1000000 )); }

# timed <limit ms> <command...>: run it, keep status, fail when it took longer
timed() {
    local limit="$1" start took
    shift
    start=$(ms)
    run "$@"
    took=$(( $(ms) - start ))
    echo "# took ${took} ms (limit ${limit}) status=$status" >&3
    [ "$took" -le "$limit" ]
}

ARGS_OF_TODAY() {
    printf '%s\n' -s -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 -K PATH -H 'Tags: outbound' --data-raw "$1"
}

@test "NS-01 flag off: the curl call is today's, extra arguments are ignored, Slack is never touched" {
    for word in off true ON; do
        flags "$word" on
        rm -f "$M/curl_count"
        send "🚨 hello" --ref=lr_20261231_100000_0001
        [ "$(sed '/^-K$/{n;s|.*|PATH|}' "$M/curl_args.1")" = "$(ARGS_OF_TODAY '🚨 hello')" ]
    done
    rm "$M/config/settings.yaml"
    send "no settings"
    [ "$(ctl calls | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')" -eq 0 ]
    [ ! -e "$M/logs/slack" ]
}

@test "NS-02 flag off: python3 is not started at all" {
    flags off
    printf '#!/bin/bash\ntouch "$M/python_was_started"\nexit 1\n' > "$BIN/python3"
    chmod +x "$BIN/python3"
    run send "x"
    rm "$BIN/python3"
    [ "$status" -eq 0 ]
    [ ! -e "$M/python_was_started" ]
}

@test "NS-03 a caller's while-read loop keeps its input, flag off and on" {
    for word in off on; do
        flags "$word"
        rm -f "$M/curl_count"
        printf 'one\ntwo\nthree\n' | while read -r line; do send "$line"; done
        [ "$(ncurl)" -eq 3 ]
    done
    wait_slack 3
}

@test "NS-04 both: the same text goes to ntfy (today's call) and to Slack" {
    flags on
    send "plain notice"
    wait_slack 1
    [ "$(sed '/^-K$/{n;s|.*|PATH|}' "$M/curl_args.1")" = "$(ARGS_OF_TODAY 'plain notice')" ]
    [ "$(slack_texts)" = "plain notice" ]
}

@test "NS-05 Slack refuses, is down or says 429: ntfy still sends, exit 0" {
    flags on
    for rule in '{"error":"channel_not_found"}' '{"status":500}' '{"status":429,"retry_after":120}'; do
        rm -f "$M/curl_count"
        ctl respond "{\"method\":\"chat.postMessage\",\"rules\":[$rule]}" > /dev/null
        run send "🚨 urgent"
        [ "$status" -eq 0 ]
        [ "$(ncurl)" -eq 1 ]
    done
    wait_slack 3
}

@test "NS-06 Slack does not answer: the caller does not wait for it, pipe and lock are not kept" {
    flags on
    ctl respond '{"method":"chat.postMessage","rules":[{"hang":30}]}' > /dev/null
    capture() { local out; exec 9> "$M/lock"; flock 9; out="$(send "quick one" 2>&1)"; exec 9>&-; flock -n "$M/lock" true; }
    timed 3000 capture
    [ "$status" -eq 0 ]
    [ "$(ncurl)" -eq 1 ]
}

@test "NS-07 ntfy fails, Slack takes it: exit 0" {
    flags on
    CURL_MODE=fail run send "x"
    [ "$status" -eq 0 ]
    CURL_MODE=400 run send "y"
    [ "$status" -eq 0 ]
    [ "$(nslack)" -eq 2 ]
}

@test "NS-08 ntfy hangs: Slack has the message long before ntfy gives up, total within 12s" {
    flags on
    CURL_MODE=hang timed 12000 send "x"
    [ "$status" -eq 0 ]
    python3 - "$(ctl calls '{"method":"chat.postMessage"}')" "$(stat -c %Y "$M/curl_args.1")" << 'EOF'
import json, sys
assert json.loads(sys.argv[1])[0]["t"] - int(sys.argv[2]) < 4
EOF
}

@test "NS-09 both channels hang: exit 1 within 12s" {
    flags on
    ctl respond '{"method":"chat.postMessage","rules":[{"hang":30}]}' > /dev/null
    CURL_MODE=hang timed 12000 send "🚨 x"
    [ "$status" -eq 1 ]
}

@test "NS-09b a Slack side whose own limits are far too long is still cut by ntfy.sh" {
    flags on
    export SLACK_CALL_TIMEOUT=60 SLACK_HARD_TIMEOUT=60 SLACK_TEST_TIMEOUT=60
    ctl respond '{"method":"chat.postMessage","rules":[{"hang":40}]}' > /dev/null
    CURL_MODE=fail timed 12000 send "🚨 x"
    [ "$status" -eq 1 ]
}

@test "NS-10 main: an everyday notice goes to Slack only, urgent ones to both" {
    flags on on
    send "everyday"
    [ "$(ncurl)" -eq 0 ]
    [ "$(nslack)" -eq 1 ]
    grep -q 'OK (slack) msg=everyday' "$M/logs/ntfy.log"
    n=0
    for head in 🚨 ❌ 🛑 '⚠️'; do
        n=$((n + 1))
        send "$head urgent $n"
        [ "$(ncurl)" -eq "$n" ]
    done
    wait_slack 5
}

@test "NS-11 main: Slack refuses, so ntfy gets it with a shorter limit" {
    flags on on
    ctl respond '{"method":"chat.postMessage","rules":[{"error":"channel_not_found"}]}' > /dev/null
    run send "everyday"
    [ "$status" -eq 0 ]
    [ "$(ncurl)" -eq 1 ]
    grep -A1 -x -- '--max-time' "$M/curl_args.1" | grep -qx 5
    [ "$(cat "$M/curl_body.1")" = everyday ]
}

@test "NS-12 main: Slack hangs and ntfy hangs: exit 1 within 12s" {
    flags on on
    ctl respond '{"method":"chat.postMessage","rules":[{"hang":30}]}' > /dev/null
    CURL_MODE=hang timed 12000 send "everyday"
    [ "$status" -eq 1 ]
    [ "$(ncurl)" -eq 1 ]
}

@test "NS-13 --no-slack (after or before the text) keeps it on ntfy only" {
    flags on on
    send "one" --no-slack
    send --no-slack "two"
    [ "$(ncurl)" -eq 2 ]
    [ "$(cat "$M/curl_body.1")" = one ]
    [ "$(cat "$M/curl_body.2")" = two ]
    sleep 0.5
    [ "$(nslack)" -eq 0 ]
    send --no-slack          # one argument alone is a message, as before
    [ "$(nslack)" -eq 1 ]
}

@test "NS-14 --ref: the item goes out once, each notice text is added under it" {
    flags on on
    python3 - "$LORD_REPORTS_FILE" << 'EOF'
import sys, datetime
now = datetime.datetime.now().astimezone().replace(microsecond=0).isoformat()
open(sys.argv[1], "w").write("""reports:
- id: lr_20261231_100000_0001
  cmd: cmd_1
  kind: decision
  status: unread
  created_at: '%s'
  answered_at: ''
  close_on: answer
  body: |
    done
    choose A or B
    no
""" % now)
EOF
    send "please look" --ref=lr_20261231_100000_0001
    send "please look again" --ref=lr_20261231_100000_0001
    [ "$(nslack)" -eq 3 ]
    [ "$(slack_texts | grep -c '番号: lr_20261231_100000_0001')" -eq 1 ]
    slack_texts | grep -qx 'please look'
    slack_texts | grep -qx 'please look again'
    [ "$(ncurl)" -eq 0 ]
}

@test "NS-15 a secret value in the text: both channels get the fixed text, no log has the value" {
    flags on on
    token="$(sed -n 's/^SLACK_APP_TOKEN=//p' "$SHOGUN_SECRETS_FILE")"
    send "leaked $token now"
    wait_slack 1
    [[ "$(cat "$M/curl_body.1")" == 知らせが\ 1\ 件ありますが* ]]
    [ "$(slack_texts)" = "$(cat "$M/curl_body.1")" ]
    ! grep -rqF -- "$token" "$M/logs" "$M"/curl_args.* "$M"/curl_body.* || false
}

@test "NS-16 no ntfy topic: off stops as before; on still tries Slack" {
    sed -i '/^NTFY_TOPIC=/d' "$SHOGUN_SECRETS_FILE"
    flags off
    run send "x"
    [ "$status" -eq 1 ]
    [[ "$output" == *"NTFY_TOPIC is not set"* ]]
    [ "$(nslack)" -eq 0 ]
    flags on
    run send "x"
    [ "$status" -eq 0 ]
    [ "$(nslack)" -eq 1 ]
    [ "$(ncurl)" -eq 0 ]
}

@test "NS-17 dry run and calls from outside the repo send nothing on either channel" {
    flags on
    NTFY_DRY_RUN=1 send "x"
    env -C "$BATS_TEST_TMPDIR" bash "$M/scripts/ntfy.sh" "y"
    sleep 0.5
    [ "$(ncurl)" -eq 0 ]
    [ "$(nslack)" -eq 0 ]
}

@test "NS-18 the Slack part is broken: ntfy sends the text as before, also for everyday notices" {
    printf 'import sys\nraise SystemExit(sys.broken)\n' > "$M/scripts/slack_post.py"
    for main in off on; do
        flags on "$main"
        rm -f "$M/curl_count"
        run send "still here"
        [ "$status" -eq 0 ]
        [ "$(ncurl)" -eq 1 ]
        [ "$(cat "$M/curl_body.1")" = "still here" ]
    done
}

# 開いた件を 1 つ出しておく(main=on の知らせがその件を名指す形)
posted_item() {
    export LR=lr_20261231_100000_0001
    printf 'reports:\n- id: %s\n  cmd: cmd_1\n  kind: decision\n  status: unread\n  created_at: "%s"\n  body: |\n    report\n    choose A or B\n    no\n  close_on: answer\n  answered_at: ""\n  answered_by: ""\n' \
        "$LR" "$(date '+%Y-%m-%dT%H:%M:%S%:z')" > "$M/queue/lord_reports.yaml"
    env -C "$M" python3 -I "$M/scripts/slack_post.py" post-pending
}

@test "NS-19 main: a notice that names a posted item is in Slack; when nothing can be added ntfy gets it once" {
    flags on on
    posted_item
    send "$LR を見てください"
    [ "$(ncurl)" -eq 0 ]
    [ "$(nslack)" -eq 2 ]
    send "$LR を見てください"
    [ "$(nslack)" -eq 2 ]
    [ "$(ncurl)" -eq 1 ]
    [ "$(cat "$M/curl_body.1")" = "$LR を見てください" ]
}

@test "NS-20 main: a notice for a posted item while Slack refuses: ntfy gets it" {
    flags on on
    posted_item
    ctl respond '{"method":"chat.postMessage","rules":[{"error":"invalid_auth"}]}' > /dev/null
    send "$LR を見てください"
    [ "$(ncurl)" -eq 1 ]
}

@test "NS-21 a lock on a high descriptor (fd 200, fd 11) is free as soon as the caller is done" {
    flags on
    ctl respond '{"method":"chat.postMessage","rules":[{"hang":30},{"hang":30}]}' > /dev/null
    capture() {
        local n="$1"
        eval "exec $n> \"$M/lock$n\""; flock "$n"
        send "quick one" > /dev/null 2>&1
        eval "exec $n>&-"
        flock -n "$M/lock$n" true
    }
    timed 3000 capture 200
    [ "$status" -eq 0 ]
    timed 3000 capture 11
    [ "$status" -eq 0 ]
}

@test "NS-22 the secret check is stuck: ntfy waits about a second and sends the text as before" {
    flags on
    # the gate part of this mock never finishes loading, so the check before ntfy hangs
    printf 'import time\ntime.sleep(20)\n' > "$M/scripts/githooks/common/leak_gate.py"
    timed 4000 send "everyday words"
    [ "$status" -eq 0 ]
    [ "$(cat "$M/curl_body.1")" = "everyday words" ]
}

@test "NS-23 main: the urgent ask written out in one line gives one item in Slack and one ntfy" {
    flags on on
    export LR=lr_20261231_100000_0001
    printf 'reports:\n- id: %s\n  cmd: cmd_1\n  kind: decision\n  status: unread\n  created_at: "%s"\n  body: |\n    report line one\n    choose A or B please\n    not urgent\n  close_on: answer\n  answered_at: ""\n  answered_by: ""\n' \
        "$LR" "$(date '+%Y-%m-%dT%H:%M:%S%:z')" > "$M/queue/lord_reports.yaml"
    send "🚨 report line one choose A or B please not urgent"
    wait_slack 1
    sleep 1
    [ "$(nslack)" -eq 1 ]
    [ "$(ncurl)" -eq 1 ]
}

@test "NS-24 main: a notice names an item while another sender keeps the send lock: ntfy gets it once" {
    flags on on
    posted_item
    exec 8>> "$M/queue/slack_threads.json.lock"
    flock 8
    SLACK_CALL_TIMEOUT=0.5 send "$LR を見てください" 8>&-
    exec 8>&-
    echo "slack=$(nslack) ntfy=$(ncurl)"
    [ "$(nslack)" -eq 1 ]
    [ "$(ncurl)" -eq 1 ]
    [ "$(cat "$M/curl_body.1")" = "$LR を見てください" ]
}
