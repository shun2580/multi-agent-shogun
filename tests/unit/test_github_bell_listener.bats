#!/usr/bin/env bats
# test_github_bell_listener.bats — scripts/github_bell_listener.sh の試験 (cmd_554)
#
# 本物の ntfy.sh・本物の秘密の設定の file・陣の logs/ と queue/ には触れない。
# script と lib/ntfy_auth.sh を試験の dir へ写して走らせ、curl・sleep・B の呼びは偽物に替える。
#   - 偽の curl: 命令の行を curl.args へ、-K の中身を curl.conf へ残し、stream(.N) の行を流す。
#                hold の中身が 1 の間は、keepalive を流し続けて切らない。
#   - 偽の sleep: 頼まれた秒を sleeps へ残し、0.1 秒だけ待つ(間の取り方を秒を待たずに確かめる)。
# 失敗の出力に宛先の名が出ないよう、名は比べるだけで print しない。

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    T="$BATS_TEST_TMPDIR"
    REPO="$T/repo"
    FAKE="$T/fake"
    STATE="$T/state"
    SECRETS="$T/secrets.env"
    SETTINGS="$T/settings.yaml"
    SCRIPT="$REPO/scripts/github_bell_listener.sh"
    SIGNALS="$STATE/signals.tsv"
    LOG="$STATE/listener.log"
    STDERR="$T/stderr.log"
    TOPIC="dummy-bell-topic-9f8e7d6c5b4a"
    MAIN_TOPIC="dummy-main-topic-0123456789"
    LISTENERS=()
    mkdir -p "$REPO/scripts" "$REPO/lib" "$FAKE" "$T/bin"
    cp "$PROJECT_ROOT/scripts/github_bell_listener.sh" "$SCRIPT"
    cp "$PROJECT_ROOT/lib/ntfy_auth.sh" "$REPO/lib/"
    : >"$FAKE/curl.args"
    : >"$FAKE/curl.conf"
    : >"$FAKE/sleeps"
    : >"$FAKE/checker.log"
    : >"$STDERR"
    echo 0 >"$FAKE/hold"
    flag on
    secrets "$TOPIC"
    write_fakes
}

teardown() {
    echo 0 >"$FAKE/hold"
    local pid
    for pid in "${LISTENERS[@]}"; do
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
}

write_fakes() {
    cat >"$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
F="$FAKE_DIR"
printf '%s\n' "$*" >>"$F/curl.args"
prev=""
for a in "$@"; do
    [ "$prev" = "-K" ] && { cat "$a" >>"$F/curl.conf"; echo '--' >>"$F/curl.conf"; }
    prev="$a"
done
n="$(wc -l <"$F/curl.args")"
if [ -f "$F/stream.$n" ]; then cat "$F/stream.$n"; elif [ -f "$F/stream" ]; then cat "$F/stream"; fi
i=0
# hold が 2 の間は、何も流さずに切らない(眠っていた間の形)
while [ "$(cat "$F/hold")" = "2" ] && [ "$i" -lt 300 ]; do /bin/sleep 0.1; i=$((i + 1)); done
while [ "$(cat "$F/hold")" = "1" ] && [ "$i" -lt 300 ]; do
    /bin/sleep 0.1
    echo '{"id":"k","time":1,"event":"keepalive","topic":"x"}' || exit 0
    i=$((i + 1))
done
exit 0
EOF
    cat >"$T/bin/sleep" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >>"$FAKE_DIR/sleeps"
exec /bin/sleep 0.1
EOF
    cat >"$T/bin/checker" <<'EOF'
#!/usr/bin/env bash
F="$FAKE_DIR"
printf '%s\n' "$*" >>"$F/checker.log"
[ -f "$F/checker.sleep" ] && /bin/sleep "$(cat "$F/checker.sleep")"
# checker.hang_once の呼び(引数の頭)は、最初の 1 回だけ長く止まる(時間切れにさせる)
if [ -f "$F/checker.hang_once" ] && [[ "$*" == "$(cat "$F/checker.hang_once")"* ]] && mkdir "$F/hung" 2>/dev/null; then
    /bin/sleep 20
fi
[ -f "$F/checker.rc" ] && exit "$(cat "$F/checker.rc")"
exit 0
EOF
    chmod +x "$T/bin/curl" "$T/bin/sleep" "$T/bin/checker"
}

flag() { printf 'features:\n  reread_guard: karo\n  github_bell: %s\nother:\n  github_bell: on\n' "$1" >"$SETTINGS"; }
secrets() { # $1=呼び鈴の宛先(空なら行なし)
    { printf 'NTFY_TOPIC=%s\n' "$MAIN_TOPIC"; [ -z "$1" ] || printf 'GITHUB_BELL_TOPIC=%s\n' "$1"; } >"$SECRETS"
}
ev() { printf '{"id":"abc%s","time":1,"event":"%s","topic":"t","message":"BODY-%s"}\n' "$1" "$1" "$1"; }

# 追加の環境は EXTRA=(K=V ...)。
start_listener() {
    env PATH="$T/bin:$PATH" FAKE_DIR="$FAKE" SHOGUN_SECRETS_FILE="$SECRETS" \
        GITHUB_BELL_SETTINGS="$SETTINGS" GITHUB_BELL_STATE_DIR="$STATE" \
        GITHUB_BELL_CHECKER="$T/bin/checker" "${EXTRA[@]}" \
        bash "$SCRIPT" >>"$STDERR" 2>&1 3>&- &
    LISTENERS+=($!)
    LAST_PID=$!
}

# 条件が真になるまで待つ(上限 10 秒)。
wait_for() {
    local i
    for i in $(seq 1 200); do
        if eval "$1"; then return 0; fi
        /bin/sleep 0.05
    done
    echo "timed out waiting for: $1" >&2
    return 1
}
curl_calls() { wc -l <"$FAKE/curl.args"; }
calls_of() { grep -cFx -- "$1" "$FAKE/checker.log" || true; }
kinds() { cut -f2 "$SIGNALS" 2>/dev/null | tr '\n' ' '; }
count_kind() { cut -f2 "$SIGNALS" 2>/dev/null | grep -cFx -- "$1" || true; }

# ---- 旗と宛先 ----

@test "BELL-L-001: flag off never connects and never calls the checker; turning it on connects without a restart" {
    flag off
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(grep -c "^60$" "$FAKE/sleeps")" -ge 3 ]'
    [ "$(curl_calls)" -eq 0 ]
    [ ! -s "$FAKE/checker.log" ]
    flag on
    wait_for '[ "$(curl_calls)" -ge 1 ]'
    wait_for '[ "$(calls_of "sync --source=boot")" -eq 1 ]'
}

@test "BELL-L-002: unknown flag value, missing key and unreadable settings are all off" {
    local v
    for v in yes-please false ''; do
        flag "$v"
        : >"$FAKE/sleeps"
        start_listener
        wait_for '[ -s "$FAKE/sleeps" ]'
        [ "$(curl_calls)" -eq 0 ]
        kill "$LAST_PID"
        wait "$LAST_PID" || true
    done
    printf 'features:\n  reread_guard: karo\n' >"$SETTINGS"
    start_listener
    wait_for '[ "$(grep -c "^60$" "$FAKE/sleeps")" -ge 2 ]'
    [ "$(curl_calls)" -eq 0 ]
}

@test "BELL-L-003: empty topic calls boot sync once, does not connect, then connects when the topic appears" {
    secrets ""
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(grep -c "^60$" "$FAKE/sleeps")" -ge 4 ]'
    [ "$(curl_calls)" -eq 0 ]
    [ "$(calls_of "sync --source=boot")" -eq 1 ]
    secrets "$TOPIC"
    wait_for '[ "$(curl_calls)" -ge 1 ]'
    wait_for '[ "$(count_kind connected)" -ge 1 ]'
    [ "$(calls_of "sync --source=boot")" -eq 1 ]
    grep -qF "url = \"https://ntfy.sh/$TOPIC/json\"" "$FAKE/curl.conf"
}

@test "BELL-L-004: a bell topic equal to the instruction topic, or with a bad character, is never subscribed" {
    local bad
    for bad in "$MAIN_TOPIC" 'bad/topic?x=1'; do
        secrets "$bad"
        : >"$FAKE/sleeps"
        start_listener
        wait_for '[ "$(grep -c "^60$" "$FAKE/sleeps")" -ge 3 ]'
        [ "$(curl_calls)" -eq 0 ]
        kill "$LAST_PID"
        wait "$LAST_PID" || true
    done
}

@test "BELL-L-005: turning the flag off while connected disconnects and stops subscribing" {
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind connected)" -ge 1 ]'
    flag off
    wait_for '[ "$(count_kind disconnected)" -eq 1 ]'
    wait_for '[ "$(grep -c "^60$" "$FAKE/sleeps")" -ge 3 ]'
    [ "$(curl_calls)" -eq 1 ]
}

@test "BELL-L-006: a renewed topic is picked up while connected" {
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind connected)" -ge 1 ]'
    secrets "renewed-bell-topic-000111"
    wait_for '[ "$(curl_calls)" -ge 2 ]'
    wait_for 'grep -qF "https://ntfy.sh/renewed-bell-topic-000111/json" "$FAKE/curl.conf"'
}

# ---- event ごとの呼びと記録 ----

@test "BELL-L-007: poll_request calls request once and records signal; open and keepalive do not" {
    echo 1 >"$FAKE/hold"
    { ev open; ev keepalive; ev poll_request; ev keepalive; } >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind signal)" -ge 1 ]'
    wait_for '[ "$(calls_of "request --source=github_bell")" -ge 1 ]'
    /bin/sleep 0.6 # keepalive が何度か届く間
    [ "$(calls_of "request --source=github_bell")" -eq 1 ]
    [ "$(kinds)" = "connected signal " ]
    grep -qE $'^[0-9]+\tsignal$' "$SIGNALS"
}

@test "BELL-L-008: a message event is recorded as odd and still calls request; its body is not recorded" {
    echo 1 >"$FAKE/hold"
    { ev open; ev message; } >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind odd)" -eq 1 ]'
    wait_for '[ "$(calls_of "request --source=github_bell")" -eq 1 ]'
    [ "$(kinds)" = "connected odd " ]
    [ "$(grep -c BODY "$SIGNALS" "$LOG" "$STDERR" "$FAKE/checker.log" | awk -F: '{s+=$NF} END {print s}')" -eq 0 ]
}

@test "BELL-L-009: other event names are signals; lines that are not events are ignored" {
    echo 1 >"$FAKE/hold"
    { ev open; ev message_delete; echo '{"code":42901,"http":429,"error":"limit"}'; echo ''; echo '<html>'; } >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind signal)" -eq 1 ]'
    /bin/sleep 0.4
    [ "$(kinds)" = "connected signal " ]
    [ "$(calls_of "request --source=github_bell")" -eq 1 ]
}

# ---- つなぎ直し ----

@test "BELL-L-010: every connection, the first one too, calls reconnect sync after open" {
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(calls_of "sync --source=reconnect")" -eq 1 ]'
    [ "$(head -n1 "$FAKE/checker.log")" = "sync --source=boot" ]
    echo 0 >"$FAKE/hold"
    wait_for '[ "$(count_kind connected)" -ge 2 ]'
    echo 1 >"$FAKE/hold"
    wait_for '[ "$(calls_of "sync --source=reconnect")" -ge 2 ]'
    [ "$(kinds | cut -d' ' -f1-3)" = "connected disconnected connected" ]
}

@test "BELL-L-011: boot sync is called again each time the flag goes from off to on" {
    secrets ""
    start_listener
    wait_for '[ "$(calls_of "sync --source=boot")" -eq 1 ]'
    flag off
    wait_for 'grep -q "waiting: flag off" "$LOG"'
    [ "$(calls_of "sync --source=boot")" -eq 1 ]
    flag on
    wait_for '[ "$(calls_of "sync --source=boot")" -eq 2 ]'
    /bin/sleep 0.5
    [ "$(calls_of "sync --source=boot")" -eq 2 ]
}

@test "BELL-L-012: repeated short drops widen the pause up to the cap and no disconnected line is written for failed tries" {
    : >"$FAKE/stream"
    start_listener
    wait_for '[ "$(curl_calls)" -ge 7 ]'
    [ "$(head -n6 "$FAKE/sleeps" | tr '\n' ' ')" = "5 10 20 40 60 60 " ]
    [ ! -s "$SIGNALS" ]
}

@test "BELL-L-013: a drop after a stable connection resets the pause" {
    ev open >"$FAKE/stream"
    EXTRA=(GITHUB_BELL_RETRY_STABLE=0)
    start_listener
    wait_for '[ "$(curl_calls)" -ge 4 ]'
    [ "$(head -n3 "$FAKE/sleeps" | tr '\n' ' ')" = "5 5 5 " ]
}

@test "BELL-L-014: curl is given stall limits and fails on an HTTP error" {
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(curl_calls)" -ge 1 ]'
    grep -q -- '--speed-limit 1 --speed-time 150' "$FAKE/curl.args"
    grep -q -- '--connect-timeout 30' "$FAKE/curl.args"
    grep -qw -- '--fail' "$FAKE/curl.args"
}

@test "BELL-L-015: TERM while connected writes disconnected and ends" {
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind connected)" -eq 1 ]'
    kill "$LAST_PID"
    wait_for '[ "$(count_kind disconnected)" -eq 1 ]'
}

# ---- 二重起動 ----

@test "BELL-L-016: a second listener exits at once with code 0 and connects nothing" {
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(curl_calls)" -ge 1 ]'
    run env PATH="$T/bin:$PATH" FAKE_DIR="$FAKE" SHOGUN_SECRETS_FILE="$SECRETS" \
        GITHUB_BELL_SETTINGS="$SETTINGS" GITHUB_BELL_STATE_DIR="$STATE" \
        GITHUB_BELL_CHECKER="$T/bin/checker" timeout 5 bash "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already running"* ]]
    [ "$(curl_calls)" -eq 1 ]
}

@test "BELL-L-017: a checker still running does not keep the lock after the listener ends" {
    echo 30 >"$FAKE/checker.sleep"
    secrets ""
    start_listener
    wait_for '[ "$(calls_of "sync --source=boot")" -eq 1 ]'
    kill "$LAST_PID"
    wait "$LAST_PID" || true
    EXTRA=()
    start_listener
    wait_for '[ "$(grep -c "listener started" "$LOG")" -eq 2 ]'
}

# ---- B の呼びが無い・落ちる・長い ----

@test "BELL-L-018: default checker is missing: the listener keeps going and logs one line per failed call" {
    echo 1 >"$FAKE/hold"
    { ev open; ev poll_request; } >"$FAKE/stream"
    env PATH="$T/bin:$PATH" FAKE_DIR="$FAKE" SHOGUN_SECRETS_FILE="$SECRETS" \
        GITHUB_BELL_SETTINGS="$SETTINGS" GITHUB_BELL_STATE_DIR="$STATE" \
        bash "$SCRIPT" >>"$STDERR" 2>&1 3>&- &
    LISTENERS+=($!)
    wait_for 'grep -q "checker failed: request --source=github_bell" "$LOG"'
    grep -q "checker failed: sync --source=boot" "$LOG"
    kill -0 "${LISTENERS[0]}"
}

@test "BELL-L-019: a failing checker is logged with its exit code and the listener keeps reading signals" {
    echo 7 >"$FAKE/checker.rc"
    echo 1 >"$FAKE/hold"
    { ev open; ev poll_request; ev poll_request; } >"$FAKE/stream"
    start_listener
    wait_for 'grep -q "checker failed: request --source=github_bell rc=7" "$LOG"'
    wait_for '[ "$(count_kind signal)" -eq 2 ]'
}

@test "BELL-L-020: a slow checker is cut off and logged, and signals keep being recorded meanwhile" {
    echo 20 >"$FAKE/checker.sleep"
    echo 1 >"$FAKE/hold"
    { ev open; ev poll_request; ev poll_request; ev poll_request; } >"$FAKE/stream"
    EXTRA=(GITHUB_BELL_CHECK_TIMEOUT=1)
    start_listener
    wait_for '[ "$(count_kind signal)" -eq 3 ]'
    wait_for 'grep -q "checker timed out: request --source=github_bell (limit 1s)" "$LOG"'
}

@test "BELL-L-021: a flood with a hanging checker keeps at most 3 requests alive and calls once more when a slot frees" {
    echo 3 >"$FAKE/checker.sleep"
    echo 1 >"$FAKE/hold"
    { ev open; for _ in $(seq 1 30); do ev poll_request; done; } >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind signal)" -eq 30 ]'
    /bin/sleep 0.5
    [ "$(calls_of "request --source=github_bell")" -eq 3 ]
    wait_for '[ "$(calls_of "request --source=github_bell")" -eq 4 ]'
    /bin/sleep 4
    [ "$(calls_of "request --source=github_bell")" -eq 4 ]
}

# ---- 秘密の値と大きさ ----

@test "BELL-L-022: the topic never reaches argv, the records, the checker or stderr" {
    echo 1 >"$FAKE/hold"
    { ev open; ev poll_request; ev message; } >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind odd)" -eq 1 ]'
    flag off
    wait_for '[ "$(count_kind disconnected)" -eq 1 ]'
    secrets "$MAIN_TOPIC"
    flag on
    wait_for 'grep -q "cannot be used" "$LOG"'
    # 確かめが空振りでない事(-K の中身には名が在る)
    grep -qF "$TOPIC" "$FAKE/curl.conf"
    local f n
    for f in "$FAKE/curl.args" "$FAKE/checker.log" "$SIGNALS" "$LOG" "$STDERR"; do
        n="$(grep -cF -e "$TOPIC" -e "$MAIN_TOPIC" "$f" || true)"
        echo "$f: $n"
        [ "$n" -eq 0 ]
    done
}

@test "BELL-L-023: auth from the secrets file goes through -K, not argv" {
    local token=tk_dummy_bell_token
    printf 'NTFY_TOKEN=%s\n' "$token" >>"$SECRETS"
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind connected)" -eq 1 ]'
    grep -qF "header = \"Authorization: Bearer $token\"" "$FAKE/curl.conf"
    [ "$(grep -c tk_dummy "$FAKE/curl.args" "$LOG" "$STDERR" | awk -F: '{s+=$NF} END {print s}')" -eq 0 ]
}

@test "BELL-L-024: signals.tsv and listener.log stay under the size cap and keep the newest lines" {
    echo 1 >"$FAKE/hold"
    echo 7 >"$FAKE/checker.rc" # 呼びが失敗し続けて listener.log も増える形
    { ev open; for _ in $(seq 1 100); do ev poll_request; done; ev message; } >"$FAKE/stream"
    EXTRA=(GITHUB_BELL_LOG_MAX_BYTES=600)
    start_listener
    wait_for '[ "$(count_kind odd)" -eq 1 ]'
    [ "$(stat -c %s "$SIGNALS")" -le 600 ]
    [ "$(tail -n1 "$SIGNALS" | cut -f2)" = "odd" ]
    # 切り詰めの後も、どの行も形が揃っている
    [ "$(grep -cvE $'^[0-9]+\t(connected|disconnected|signal|odd)$' "$SIGNALS" || true)" -eq 0 ]
    flag off
    wait_for '[ "$(count_kind disconnected)" -eq 1 ]'
    wait_for '[ "$(grep -c "waiting: flag off" "$LOG")" -eq 1 ]'
    [ "$(stat -c %s "$LOG")" -le 600 ]
    # 古い行は落ちている(= 切り詰めが実際に働いた)
    [ "$(grep -c "listener started" "$LOG" || true)" -eq 0 ]
}

# ---- 落ちた後・直した後 ----

@test "BELL-L-025: a run that ended while connected gets a disconnected line at the last received time, before any call" {
    mkdir -p "$STATE"
    printf '1000\tconnected\n1100\tsignal\n' >"$SIGNALS"
    printf '1500\n' >"$STATE/alive"
    flag off
    start_listener
    wait_for '[ -s "$FAKE/sleeps" ]'
    [ "$(tail -n1 "$SIGNALS")" = $'1500\tdisconnected' ]
    [ "$(count_kind disconnected)" -eq 1 ]
}

@test "BELL-L-026: without an alive file the connected time is used; a properly closed record gets nothing" {
    mkdir -p "$STATE"
    printf '1000\tconnected\n' >"$SIGNALS"
    flag off
    start_listener
    wait_for '[ -s "$FAKE/sleeps" ]'
    [ "$(tail -n1 "$SIGNALS")" = $'1000\tdisconnected' ]
    kill "$LAST_PID"
    wait "$LAST_PID" || true
    : >"$FAKE/sleeps"
    start_listener
    wait_for '[ -s "$FAKE/sleeps" ]'
    [ "$(count_kind disconnected)" -eq 1 ]
}

@test "BELL-L-027: every received line refreshes alive" {
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind connected)" -eq 1 ]'
    echo 5 >"$STATE/alive"
    wait_for '[ "$(cat "$STATE/alive")" -gt 1000000 ]'
}

@test "BELL-L-028: the checker runs in its own session and the URL has no since=" {
    cat >"$T/bin/checker" <<'EOF'
#!/usr/bin/env bash
read -r -a st </proc/$$/stat
printf '%s %s\n' "$*" "${st[5]}" >>"$FAKE_DIR/checker.sid"
EOF
    echo 1 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for 'grep -q . "$FAKE/checker.sid"'
    local st sid
    read -r -a st </proc/"$LAST_PID"/stat
    sid="$(head -n1 "$FAKE/checker.sid" | awk '{print $NF}')"
    [ "$sid" != "${st[5]}" ]
    wait_for '[ "$(curl_calls)" -ge 1 ]'
    [ "$(grep -c 'since=' "$FAKE/curl.conf" "$FAKE/curl.args" | awk -F: '{s+=$NF} END {print s}')" -eq 0 ]
}

@test "BELL-L-029: a changed script file is reloaded without a restart; a file that does not parse is not" {
    secrets ""
    start_listener
    wait_for '[ "$(grep -c "^60$" "$FAKE/sleeps")" -ge 2 ]'
    cp "$SCRIPT" "$T/good.sh"
    printf 'if then\n' >>"$SCRIPT"
    wait_for 'grep -q "does not parse" "$LOG"'
    : >"$FAKE/sleeps"
    wait_for '[ "$(grep -c "^60$" "$FAKE/sleeps")" -ge 3 ]'
    [ "$(grep -c "does not parse" "$LOG")" -eq 1 ]
    [ "$(grep -c "listener started" "$LOG")" -eq 1 ]
    cp "$T/good.sh" "$SCRIPT"
    echo '# changed' >>"$SCRIPT"
    wait_for '[ "$(grep -c "listener started" "$LOG")" -eq 2 ]'
    kill -0 "$LAST_PID"
    secrets "$TOPIC"
    wait_for '[ "$(curl_calls)" -ge 1 ]'
}

# ---- 時間切れの後の呼び直し ----

timed_out() { grep -c "checker timed out: $1" "$LOG" || true; }

@test "BELL-L-030: after a request is cut off by the time limit, request is called once more" {
    echo request >"$FAKE/checker.hang_once"
    echo 1 >"$FAKE/hold"
    { ev open; ev poll_request; } >"$FAKE/stream"
    EXTRA=(GITHUB_BELL_CHECK_TIMEOUT=1)
    start_listener
    wait_for '[ "$(calls_of "request --source=github_bell")" -eq 2 ]'
    [ "$(timed_out "request --source=github_bell")" -eq 1 ]
    /bin/sleep 2 # 2 回目は通るので、それ以上は呼ばない
    [ "$(calls_of "request --source=github_bell")" -eq 2 ]
    [ "$(count_kind signal)" -eq 1 ]
}

@test "BELL-L-031: a cut-off sync is followed by a request" {
    echo "sync --source=boot" >"$FAKE/checker.hang_once"
    secrets ""
    EXTRA=(GITHUB_BELL_CHECK_TIMEOUT=1)
    start_listener
    wait_for '[ "$(calls_of "request --source=github_bell")" -eq 1 ]'
    [ "$(timed_out "sync --source=boot")" -eq 1 ]
    /bin/sleep 2
    [ "$(calls_of "request --source=github_bell")" -eq 1 ]
}

@test "BELL-L-032: a call cut off after the flag went off is not called again, nor after the listener stopped" {
    echo request >"$FAKE/checker.hang_once"
    echo 1 >"$FAKE/hold"
    { ev open; ev poll_request; } >"$FAKE/stream"
    EXTRA=(GITHUB_BELL_CHECK_TIMEOUT=2)
    start_listener
    wait_for '[ "$(calls_of "request --source=github_bell")" -eq 1 ]'
    flag off
    wait_for '[ "$(timed_out "request --source=github_bell")" -eq 1 ]'
    /bin/sleep 1
    [ "$(calls_of "request --source=github_bell")" -eq 1 ]
    kill "$LAST_PID"
    wait "$LAST_PID" || true

    # 止める: 呼びが生きている間に TERM を送り、時間切れの刻を過ぎても呼びが増えない
    rmdir "$FAKE/hung"
    : >"$FAKE/checker.log"
    flag on
    start_listener
    wait_for '[ "$(calls_of "request --source=github_bell")" -eq 1 ]'
    kill "$LAST_PID"
    wait "$LAST_PID" || true
    /bin/sleep 3
    [ "$(calls_of "request --source=github_bell")" -eq 1 ]
}

@test "BELL-L-033: a checker that always hangs is called again without ever keeping more than 3 requests alive" {
    echo 30 >"$FAKE/checker.sleep"
    echo 1 >"$FAKE/hold"
    { ev open; for _ in $(seq 1 30); do ev poll_request; done; } >"$FAKE/stream"
    EXTRA=(GITHUB_BELL_CHECK_TIMEOUT=2)
    start_listener
    wait_for '[ "$(count_kind signal)" -eq 30 ]'
    wait_for '[ "$(timed_out "request --source=github_bell")" -ge 5 ]'
    # 呼びの数 - 切れた数 = まだ生きている数
    local calls outs
    calls="$(calls_of "request --source=github_bell")"
    outs="$(timed_out "request --source=github_bell")"
    echo "calls=$calls timed_out=$outs"
    [ "$((calls - outs))" -le 3 ]
}

# ---- 眠りからの復帰 ----

@test "BELL-L-034: a disconnect after a long silence is written at the last received time" {
    echo 2 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind connected)" -eq 1 ]'
    local past
    past=$(($(date +%s) - 1000))
    echo "$past" >"$STATE/alive"
    echo 0 >"$FAKE/hold"
    wait_for '[ "$(count_kind disconnected)" -ge 1 ]'
    [ "$(grep -m1 disconnected "$SIGNALS")" = "$past"$'\tdisconnected' ]
}

@test "BELL-L-035: a disconnect right after a received line is written at the current time" {
    echo 2 >"$FAKE/hold"
    ev open >"$FAKE/stream"
    start_listener
    wait_for '[ "$(count_kind connected)" -eq 1 ]'
    local recent at
    recent=$(($(date +%s) - 100))
    echo "$recent" >"$STATE/alive"
    echo 0 >"$FAKE/hold"
    wait_for '[ "$(count_kind disconnected)" -ge 1 ]'
    at="$(grep -m1 disconnected "$SIGNALS" | cut -f1)"
    [ "$at" -ge "$((recent + 100))" ]
}
