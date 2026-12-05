#!/usr/bin/env bats
# check_reviewer_clear.bats — tests for scripts/factory/check-reviewer-clear
#
# Every watcher log here is a fake one, written under the git-ignored .work/
# directory of the repo. The live logs are never read or written.
#
# Run: bats tests/factory/check_reviewer_clear.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/check-reviewer-clear"
    # the fixtures carry JST stamps, so pin the local zone
    export TZ=Asia/Tokyo

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_clear_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }
    LOG="$BASE/inbox_watcher_gunshi.log"
    : > "$LOG"
    SINCE="2026-12-03T10:00:00"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# log <HH:MM:SS> <rest of line> — one watcher line stamped on 2026-12-03
log() { printf '[Thu Dec  3 %s JST 2026] %s\n' "$1" "$2" >> "$LOG"; }

send()  { log "$1" "[SEND-KEYS] Sending CLI command to ${2:-gunshi} (claude): /clear"; }
ok()    { log "$1" "[DELIVERY-OK] agent=${2:-gunshi} port=cli-command:/clear box=empty busy_line=0 read=1 — sent"; }
defer() { log "$1" "[CLEAR-DEFER] agent=gunshi — the agent is working"; }

run_tool() { run "$TOOL" --since "$SINCE" --log "$LOG" "$@"; }

assert_pass() {
    echo "$output"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "$output" == "PASS: "* ]]
}

# assert_fail <text expected in the reason>
assert_fail() {
    echo "$output"
    [ "$status" -eq 1 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "$output" == "FAIL: "*"$1"* ]]
}

@test "pass: a send followed by its delivery confirmation" {
    log "10:00:01" "1 unread for gunshi (0s)"
    send "10:00:05"
    ok "10:00:09"
    run_tool
    assert_pass
    [[ "$output" == *"10:00:05"*"10:00:09"* ]]
}

@test "pass: a send in the same second as the given time counts" {
    send "10:00:00"
    ok "10:00:04"
    run_tool
    assert_pass
}

@test "pass: a deferred and overdue clear that is delivered later" {
    defer "10:00:05"
    log "10:20:05" "[CLEAR-OVERDUE] agent=gunshi held=1200s — reported"
    log "10:25:00" "[CLEAR-RESEND] agent=gunshi held=1495s — sending now"
    send "10:25:00"
    ok "10:25:04"
    run_tool
    assert_pass
}

@test "pass: --since with an offset names the same instant" {
    send "10:00:05"
    ok "10:00:09"
    run "$TOOL" --since "2026-12-03T01:00:00+00:00" --log "$LOG"
    assert_pass
}

@test "pass: stamps made by date itself in the C.UTF-8 locale are readable" {
    s="$(LC_ALL=C.UTF-8 date -d '2026-12-03 10:00:05')"
    o="$(LC_ALL=C.UTF-8 date -d '2026-12-03 10:00:09')"
    printf '[%s] [SEND-KEYS] Sending CLI command to gunshi (claude): /clear\n' "$s" >> "$LOG"
    printf '[%s] [DELIVERY-OK] agent=gunshi port=cli-command:/clear box=empty\n' "$o" >> "$LOG"
    run_tool
    assert_pass
}

@test "fail: a send with no delivery confirmation" {
    send "10:00:05"
    run_tool
    assert_fail "has no [DELIVERY-OK]"
}

@test "fail: the only delivery is older than the given time" {
    send "09:59:50"
    ok "09:59:54"
    run_tool
    assert_fail "no /clear send to gunshi"
}

@test "fail: the latest send is unconfirmed although an earlier one was delivered" {
    send "10:00:05"
    ok "10:00:09"
    send "10:10:00"
    run_tool
    assert_fail "10:10:00"
}

@test "fail: a deferred clear skipped by the watcher is not a delivery" {
    log "10:00:09" "[SKIP] Agent gunshi is busy — /clear (clear_command) deferred to next cycle"
    run_tool
    assert_fail "no /clear send to gunshi"
}

@test "fail: overdue with no delivery after it" {
    log "10:20:05" "[CLEAR-OVERDUE] agent=gunshi held=1200s — reported"
    run_tool
    assert_fail "[CLEAR-OVERDUE]"
}

@test "fail: overdue after an earlier delivery" {
    send "10:00:05"
    ok "10:00:09"
    log "10:30:00" "[CLEAR-OVERDUE] agent=gunshi held=1200s — reported"
    run_tool
    assert_fail "[CLEAR-OVERDUE]"
}

@test "fail: a failed resend with no delivery after it" {
    send "10:00:05"
    ok "10:00:09"
    log "10:30:00" "[CLEAR-RESEND-FAIL] agent=gunshi rc=1 — reported"
    run_tool
    assert_fail "[CLEAR-RESEND-FAIL]"
}

@test "fail: another clear is still pending after a delivery" {
    send "10:00:05"
    ok "10:00:09"
    defer "10:05:00"
    run_tool
    assert_fail "[CLEAR-DEFER]"
}

@test "fail: a key of the send was held back before the confirmation" {
    send "10:00:05"
    log "10:00:06" "[KEY-WITHHELD] agent=gunshi port=cli-command:/clear screen=working seq=pending"
    ok "10:00:09"
    run_tool
    assert_fail "had a key held back"
}

@test "fail: lines of another agent or another port do not count" {
    send "10:00:05" ashigaru1
    ok "10:00:09" ashigaru1
    send "10:01:00"
    log "10:01:04" "[DELIVERY-OK] agent=gunshi port=startup-prompt box=empty busy_line=1 read=1"
    log "10:01:05" "[DELIVERY-OK] agent=gunshi port=nudge box=empty busy_line=1 read=1"
    ok "10:01:06" ashigaru1
    run_tool
    assert_fail "has no [DELIVERY-OK]"
}

@test "fail: event text quoted inside another line does not count" {
    send "10:00:05"
    log "10:00:07" "[DELIVERY-STUCK] agent=gunshi head=\"[DELIVERY-OK] agent=gunshi port=cli-command:/clear \""
    printf 'note [Thu Dec  3 10:00:08 JST 2026] [DELIVERY-OK] agent=gunshi port=cli-command:/clear \n' >> "$LOG"
    run_tool
    assert_fail "has no [DELIVERY-OK]"
}

@test "fail: the log does not exist" {
    run "$TOOL" --since "$SINCE" --log "$BASE/absent.log"
    assert_fail "watcher log not found"
}

@test "fail: the log cannot be read" {
    send "10:00:05"
    ok "10:00:09"
    chmod 000 "$LOG"
    run_tool
    chmod 600 "$LOG"
    assert_fail "cannot read watcher log"
}

@test "fail: the default log path is built from the agent id" {
    run "$TOOL" --since "$SINCE" --agent nosuchagent
    assert_fail "$REPO/logs/inbox_watcher_nosuchagent.log"
}

@test "fail: a stamp written in another locale" {
    send "10:00:05"
    printf '[2026年 12月  3日 木曜日 10:00:09 JST] [DELIVERY-OK] agent=gunshi port=cli-command:/clear box=empty\n' >> "$LOG"
    run_tool
    assert_fail "cannot read the time on log line 2"
}

@test "fail: a stamp in a zone other than the local one" {
    printf '[Thu Dec  3 10:00:05 UTC 2026] [SEND-KEYS] Sending CLI command to gunshi (claude): /clear\n' >> "$LOG"
    run_tool
    assert_fail "cannot read the time on log line 1"
}

@test "fail: an unreadable --since value" {
    send "10:00:05"
    ok "10:00:09"
    for bad in "yesterday" "2026-12-03" "2026-13-03T10:00:00" ""; do
        run "$TOOL" --since "$bad" --log "$LOG"
        assert_fail "cannot read --since time"
    done
}

@test "fail: no --since at all is a usage error that still says FAIL" {
    run "$TOOL" --log "$LOG"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == "FAIL: usage: "* ]]
}

@test "watcher: the two lines this check relies on are still written in that form" {
    grep -qF '[SEND-KEYS] Sending CLI command to $AGENT_ID ($effective_cli): $actual_cmd' "$REPO/scripts/inbox_watcher.sh"
    grep -qF '[DELIVERY-OK] agent=$AGENT_ID port=$port box=' "$REPO/scripts/inbox_watcher.sh"
}

@test "repo: the tool is executable in the git index too" {
    [ -x "$TOOL" ]
    run git -C "$REPO" ls-files -s -- scripts/factory/check-reviewer-clear
    echo "$output"
    [[ "$output" == "100755 "* ]]
}

@test "wiring: the factory design names the tool, the reviewer instructions no longer call it" {
    grep -qF 'scripts/factory/check-reviewer-clear' "$REPO/docs/factory-design.md"
    run grep -F 'scripts/factory/check-reviewer-clear' "$REPO/instructions/gunshi.md"
    [ "$status" -eq 1 ]
}
