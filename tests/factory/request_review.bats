#!/usr/bin/env bats
# request_review.bats — tests for scripts/factory/request-review
#
# The real sudo, the real review and the real mailbox are never touched. Each
# test runs a COPY of the script inside a throwaway tree under the git-ignored
# .work/ directory, in which only the `SUDO_BIN=...` line is rewritten to a fake
# sudo (a test below checks that the copy differs in exactly that line). The
# copy finds logs/, queue/reports/ and scripts/inbox_write.sh in that tree; the
# inbox_write.sh there is a fake that records its arguments, and so is the
# request-attest beside the copy (the real one is never started from here).
#
# Run: bats tests/factory/request_review.bats

bats_require_minimum_version 1.5.0

SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SOURCE="$REPO/scripts/factory/request-review"

    mkdir -p "$REPO/.work/cmd389s5"
    BASE="$(mktemp -d "$REPO/.work/cmd389s5/request_review_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    ROOT="$BASE/root"
    export FAKE="$BASE/fake"
    mkdir -p "$ROOT/scripts/factory" "$FAKE"
    TOOL="$ROOT/scripts/factory/request-review"
    sed "s|^SUDO_BIN=.*\$|SUDO_BIN=\"$BASE/fake-sudo\"|" "$SOURCE" > "$TOOL"
    chmod +x "$TOOL"
    grep -qx "SUDO_BIN=\"$BASE/fake-sudo\"" "$TOOL" || { echo "the copy does not call the fake sudo" >&2; return 1; }

    # fake sudo: keeps argv and standard input, prints $FAKE/stdout, exits with $FAKE/rc
    cat > "$BASE/fake-sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE/argv"
cat > "$FAKE/stdin"
[ ! -e "$FAKE/stderr" ] || cat "$FAKE/stderr" >&2
[ ! -e "$FAKE/stdout" ] || cat "$FAKE/stdout"
exit "$(cat "$FAKE/rc" 2>/dev/null || echo 0)"
EOF
    chmod +x "$BASE/fake-sudo"

    # fake mailbox: one argument per line
    cat > "$ROOT/scripts/inbox_write.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$#" "$@" >> "$FAKE/inbox"
[ ! -e "$FAKE/inbox.fail" ] || exit 1
EOF

    # fake request-attest: keeps its words and how much the karo had been told by then
    cat > "$ROOT/scripts/factory/request-attest" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$#" "$@" "inbox=$(wc -l < "$FAKE/inbox" 2>/dev/null || echo none)" >> "$FAKE/attest"
exit "$(cat "$FAKE/attest.rc" 2>/dev/null || echo 0)"
EOF
    chmod +x "$ROOT/scripts/factory/request-attest"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# review <arguments…> — call the copy, keep stdout and stderr apart
review() {
    run --separate-stderr "$TOOL" "$@"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

# result_line <outcome> [python statement changing r]
result_line() {
    python3 - "$1" "${2:-}" "$SHA" <<'PY'
import json, sys
outcome, change, SHA = sys.argv[1:4]
posted = outcome == "posted"
r = {"type": "review_result", "version": 1, "project": "demo", "pr": 12, "issue": 10, "round": 1,
     "outcome": outcome, "verdict": "pass" if posted else None, "reason": None,
     "head_sha": SHA if posted else None,
     "comment_url": "https://github.com/o/r/pull/12#issuecomment-1" if posted else None,
     "status_state": "success" if posted else None,
     "post_line": "posted-line" if posted else None,
     "error": None if posted else "made-up stop",
     "started_at": "2026-01-02T03:04:05+09:00", "finished_at": "2026-01-02T03:14:05+09:00"}
exec(change)
print(json.dumps(r))
PY
}

# story — a stream like the one of claude --output-format stream-json
story() {
    cat <<'EOF'
{"type":"system","subtype":"init","note":"SYSTEM-LINE"}
{"type":"assistant","message":{"content":[{"type":"text","text":"いざ、差分を改める。　以上"}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__review__read_diff","input":{"secretive":"TOOL-INPUT"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","content":"TOOL-RESULT"}]}}
this line is not JSON
{"type":"assistant","message":{"content":[{"type":"text","text":"red \u001b[31mtext\u0007 end"}]}}
EOF
}

log_file() {
    local files=("$ROOT"/logs/review/*."$1")
    [ "${#files[@]}" -eq 1 ] && [ -f "${files[0]}" ] && printf '%s\n' "${files[0]}"
}

RESULT() { printf '%s\n' "$ROOT/queue/reports/review_demo_pr12.yaml"; }

# field <file> <key> — print the value as JSON
field() {
    python3 -c 'import json,sys,yaml; print(json.dumps(yaml.safe_load(open(sys.argv[1]))[sys.argv[2]]))' "$1" "$2"
}

message() { sed -n 3p "$FAKE/inbox"; }

told_karo() {
    [ "$(wc -l < "$FAKE/inbox")" -eq 5 ]
    [ "$(sed -n 1p "$FAKE/inbox")" = "4" ]
    [ "$(sed -n 2p "$FAKE/inbox")" = "karo" ]
    [ "$(sed -n 4p "$FAKE/inbox")" = "report_received" ]
    [ "$(sed -n 5p "$FAKE/inbox")" = "request-review" ]
}

# refused <text> — exit 2, nothing started, nothing written
refused() {
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: request-review: "*"$1"* ]]
    [[ "$stderr" == *"usage: request-review"* ]]
    [ ! -e "$FAKE/argv" ]
    [ ! -e "$FAKE/inbox" ]
    [ ! -e "$FAKE/attest" ]
    [ ! -e "$ROOT/logs" ]
    [ ! -e "$ROOT/queue" ]
}

# attested_once — request-attest was started exactly once, for demo PR #12, without --check
attested_once() {
    [ "$(sed -n 1,3p "$FAKE/attest")" = $'2\ndemo\n12' ]
    [ "$(wc -l < "$FAKE/attest")" -eq 4 ]
}

# unusable <why> — the result line cannot be used: treated as stopped
unusable() {
    [ "$status" -eq 1 ]
    [ "$(field "$(RESULT)" outcome)" = '"stopped"' ]
    [ "$(field "$(RESULT)" verdict)" = "null" ]
    [ "$(field "$(RESULT)" head_sha)" = "null" ]
    [ "$(field "$(RESULT)" pr)" = "12" ]
    [[ "$(field "$(RESULT)" error)" == *"$1"* ]]
    told_karo
    [[ "$(message)" == *"outcome=stopped verdict=- head=-"* ]]
    [[ "$(message)" == *"最後の結果の行が無いか使えぬ"* ]]
}

@test "the copy under test differs from the script in the SUDO_BIN line only" {
    run diff "$SOURCE" "$TOOL"
    [ "$(printf '%s\n' "$output" | grep -c '^>')" -eq 1 ]
    [ "$(printf '%s\n' "$output" | grep -c '^<')" -eq 1 ]
    [[ "$output" == *'< SUDO_BIN="/usr/bin/sudo"'* ]]
}

@test "the script in the repository is executable" {
    [ -x "$SOURCE" ]
}

# ── the four words ───────────────────────────────────────────────────────────

@test "three or five arguments stop" {
    review demo 12 10
    refused "four arguments are required (found 3)"
    review demo 12 10 1 extra
    refused "four arguments are required (found 5)"
}

@test "a project with a character outside the rule stops" {
    local bad
    for bad in "" Demo -demo .demo _demo "de/mo" "de mo" 'de"mo' $'demo\nx' "$(printf 'a%.0s' $(seq 65))"; do
        review "$bad" 12 10 1
        refused "invalid project"
    done
}

@test "a pr outside 1 to 999999999 stops" {
    local bad
    for bad in "" 0 -1 012 1000000000 1.5 12a ' 12' $'12\n13'; do
        review demo "$bad" 10 1
        refused "the pr must be"
    done
}

@test "an issue outside 1 to 999999999 stops" {
    local bad
    for bad in "" 0 -1 010 1000000000 x '10}'; do
        review demo 12 "$bad" 1
        refused "the issue must be"
    done
}

@test "a round outside 1 to 99 stops" {
    local bad
    for bad in "" 0 -1 01 100 one; do
        review demo 12 10 "$bad"
        refused "the round must be"
    done
}

@test "the largest accepted words are passed on" {
    local name
    name="9$(printf 'a%.0s' $(seq 60))._-"
    review "$name" 999999999 999999999 99
    [ "$(cat "$FAKE/stdin")" = "{\"project\":\"$name\",\"pr\":999999999,\"issue\":999999999,\"round\":99}" ]
}

# ── the call ─────────────────────────────────────────────────────────────────

@test "sudo is called for review-run without arguments, the request goes to standard input" {
    result_line posted > "$FAKE/stdout"
    review demo 12 10 1
    [ "$(cat "$FAKE/argv")" = $'-n\n-u\nfactory-review\n/usr/local/lib/shogun-factory/review-run' ]
    [ "$(wc -l < "$FAKE/stdin")" -eq 1 ]
    [ "$(cat "$FAKE/stdin")" = '{"project":"demo","pr":12,"issue":10,"round":1}' ]
}

# ── log, story, result, message ──────────────────────────────────────────────

@test "posted: exit 0, the log is the stream as it came, named with the time from date" {
    { story; result_line posted; } > "$FAKE/stdout"
    local before after stamp
    before="$(date +%Y%m%dT%H%M%S)"
    review demo 12 10 1
    after="$(date +%Y%m%dT%H%M%S)"
    [ "$status" -eq 0 ]
    cmp "$FAKE/stdout" "$(log_file jsonl)"
    stamp="$(basename "$(log_file jsonl)" .jsonl)"
    [[ "$stamp" =~ ^demo-pr12-r1-[0-9]{8}T[0-9]{6}$ ]]
    stamp="${stamp##*-}"
    [[ ! "$stamp" < "$before" && ! "$stamp" > "$after" ]]
    [ "$(basename "$(log_file txt)" .txt)" = "$(basename "$(log_file jsonl)" .jsonl)" ]
    [[ "$output" == *"tail -f $(log_file txt)"* ]]
}

@test "the story holds only what the reviewer said and the names of the tools, without control characters" {
    { story; result_line posted; } > "$FAKE/stdout"
    review demo 12 10 1
    printf '%s\n' 'いざ、差分を改める。　以上' '[tool] mcp__review__read_diff' 'red [31mtext end' > "$FAKE/want.txt"
    diff "$FAKE/want.txt" "$(log_file txt)"
}

@test "the story is written while the review is still running" {
    cat > "$BASE/fake-sudo" <<EOF
#!/usr/bin/env bash
cat > /dev/null
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"early words"}]}}'
for _ in \$(seq 100); do
    if grep -qs 'early words' "$ROOT"/logs/review/*.txt; then : > "$FAKE/seen"; break; fi
    sleep 0.1
done
EOF
    review demo 12 10 1
    [ -e "$FAKE/seen" ]
}

@test "posted: the result file holds the fields of the result line" {
    result_line posted > "$FAKE/stdout"
    review demo 12 10 1
    python3 - "$(RESULT)" "$FAKE/stdout" <<'PY'
import json, sys, yaml
written = yaml.safe_load(open(sys.argv[1]))
sent = json.loads(open(sys.argv[2]).read())
assert written == sent, written
assert list(written) == ["type", "version", "project", "pr", "issue", "round", "outcome", "verdict",
                         "reason", "head_sha", "comment_url", "status_state", "post_line", "error",
                         "started_at", "finished_at"]
PY
    grep -q "^# written by scripts/factory/request-review; log: logs/review/demo-pr12-r1-" "$(RESULT)"
    [[ "$output" == *"outcome=posted verdict=pass head=$SHA result=queue/reports/review_demo_pr12.yaml"* ]]
}

@test "posted: the karo is told once, from request-review" {
    result_line posted > "$FAKE/stdout"
    review demo 12 10 1
    told_karo
    [[ "$(message)" == *"demo PR #12(契約の issue #10・回 1) outcome=posted verdict=pass head=$SHA"* ]]
    [[ "$(message)" == *"queue/reports/review_demo_pr12.yaml"* ]]
    [[ "$(message)" == *"logs/review/$(basename "$(log_file jsonl)")"* ]]
}

@test "free text of the result line is kept in the result file and never put into the message" {
    result_line posted 'r["verdict"] = "fail"; r["reason"] = "FREE \x27\x27\x27 \\ words"; r["post_line"] = "POSTLINE"; r["error"] = "ERRTEXT"' > "$FAKE/stdout"
    review demo 12 10 1
    [ "$status" -eq 0 ]
    python3 - "$(RESULT)" <<'PY'
import sys, yaml
assert yaml.safe_load(open(sys.argv[1]))["reason"] == "FREE ''' \\ words"
PY
    told_karo
    [[ "$(message)" == *"verdict=fail"* ]]
    [[ "$(message)" != *FREE* && "$(message)" != *POSTLINE* && "$(message)" != *ERRTEXT* ]]
}

@test "a verdict and a head that are not of the expected form are not put into the message" {
    result_line posted 'r["verdict"] = "yes\x27\x27\x27"; r["head_sha"] = "zzz\x27"' > "$FAKE/stdout"
    review demo 12 10 1
    [[ "$(message)" == *"verdict=- head=-"* ]]
    [[ "$(message)" != *"'"* ]]
}

# ── outcomes ─────────────────────────────────────────────────────────────────

@test "not_posted and stopped exit 1, bad_request 2, limit 3; each is recorded and told" {
    local pair outcome code
    for pair in not_posted:1 stopped:1 bad_request:2 limit:3; do
        outcome="${pair%:*}" code="${pair#*:}"
        result_line "$outcome" > "$FAKE/stdout"
        echo "$code" > "$FAKE/rc"
        : > "$FAKE/inbox"
        review demo 12 10 1
        [ "$status" -eq "$code" ]
        [ "$(field "$(RESULT)" outcome)" = "\"$outcome\"" ]
        [ "$(field "$(RESULT)" error)" = '"made-up stop"' ]
        told_karo
        [[ "$(message)" == *"outcome=$outcome verdict=-"* ]]
        [[ "$(message)" != *"最後の結果の行"* ]]
        sleep 1.1   # the name of a log holds the time to the second
    done
}

@test "a refusal that does not name the request is still taken, with the words of the request" {
    result_line bad_request 'r["project"] = None; r["pr"] = None; r["issue"] = None; r["round"] = None' > "$FAKE/stdout"
    review demo 12 10 1
    [ "$status" -eq 2 ]
    [ "$(field "$(RESULT)" project)" = '"demo"' ]
    [ "$(field "$(RESULT)" round)" = "1" ]
}

# ── no usable last line ──────────────────────────────────────────────────────

@test "no output at all is stopped; the message of sudo is passed through" {
    echo 1 > "$FAKE/rc"
    echo "sudo: made-up refusal" > "$FAKE/stderr"
    review demo 12 10 1
    unusable "no result line (review-run exit 1)"
    [[ "$stderr" == *"sudo: made-up refusal"* ]]
}

@test "a last line that is not JSON is stopped" {
    { result_line posted; echo "trailing words"; } > "$FAKE/stdout"
    review demo 12 10 1
    unusable "the last line is not JSON"
}

@test "a last line of another type is stopped, even after a result line" {
    { result_line posted; echo '{"type":"assistant","message":{"content":[]}}'; } > "$FAKE/stdout"
    review demo 12 10 1
    unusable "the last line is not a review_result"
}

@test "a last line that is not an object is stopped" {
    echo '[1, 2]' > "$FAKE/stdout"
    review demo 12 10 1
    unusable "the last line is not a review_result"
}

@test "an unknown outcome is stopped" {
    result_line posted 'r["outcome"] = "done"' > "$FAKE/stdout"
    review demo 12 10 1
    unusable "the outcome of the result line is unknown"
}

@test "a result for another pull request is stopped" {
    result_line posted 'r["pr"] = 13' > "$FAKE/stdout"
    review demo 12 10 1
    unusable "not for this request (pr)"
}

@test "a posted result that does not name the round is stopped" {
    result_line posted 'del r["round"]' > "$FAKE/stdout"
    review demo 12 10 1
    unusable "not for this request (round)"
}

@test "a result line followed by empty lines is used" {
    { result_line posted; printf '\n\n'; } > "$FAKE/stdout"
    review demo 12 10 1
    [ "$status" -eq 0 ]
}

# ── earlier results and failures of the wrapper ──────────────────────────────

@test "the earlier result is copied under its round before it is replaced" {
    result_line not_posted > "$FAKE/stdout"
    review demo 12 10 1
    cp "$(RESULT)" "$FAKE/first.yaml"
    result_line posted 'r["round"] = 2' > "$FAKE/stdout"
    review demo 12 10 2
    [ "$status" -eq 0 ]
    cmp "$FAKE/first.yaml" "$ROOT/queue/reports/review_demo_pr12_r1.yaml"
    [ "$(field "$(RESULT)" round)" = "2" ]
    [ "$(field "$(RESULT)" outcome)" = '"posted"' ]
}

@test "an earlier result that cannot be read is kept under a name with the time" {
    mkdir -p "$ROOT/queue/reports"
    echo ': : broken' > "$(RESULT)"
    result_line posted > "$FAKE/stdout"
    review demo 12 10 1
    [ "$status" -eq 0 ]
    grep -q 'broken' "$ROOT"/queue/reports/review_demo_pr12_r0-*.yaml
}

@test "exit 4 when the karo cannot be told; the result file stays" {
    result_line posted > "$FAKE/stdout"
    : > "$FAKE/inbox.fail"
    review demo 12 10 1
    [ "$status" -eq 4 ]
    [ "$(field "$(RESULT)" outcome)" = '"posted"' ]
    [[ "$stderr" == *"the message to the karo was not delivered"* ]]
}

@test "exit 4 when the result file cannot be written; the karo is still told" {
    mkdir -p "$(RESULT)"
    result_line posted > "$FAKE/stdout"
    review demo 12 10 1
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"the result file was not written"* ]]
    told_karo
    [[ "$(message)" == *"outcome=unrecorded"* ]]
}

@test "nothing is started when the place for the log cannot be made" {
    : > "$ROOT/logs"
    review demo 12 10 1
    [ "$status" -eq 1 ]
    [ ! -e "$FAKE/argv" ]
    [ ! -e "$FAKE/inbox" ]
    [ ! -e "$FAKE/attest" ]
}

# ── the attestation of CI at the end (section 9-8) ───────────────────────────

@test "request-attest is started once after every outcome of the review, after the karo was told" {
    local pair outcome code
    for pair in posted:0 not_posted:1 stopped:1 bad_request:2 limit:3; do
        outcome="${pair%:*}" code="${pair#*:}"
        result_line "$outcome" > "$FAKE/stdout"
        echo "$code" > "$FAKE/rc"
        rm -f -- "${FAKE:?}/inbox" "${FAKE:?}/attest"
        review demo 12 10 1
        [ "$status" -eq "$code" ]
        attested_once
        [ "$(sed -n 4p "$FAKE/attest")" = "inbox=5" ]
        told_karo
        sleep 1.1   # the name of a log holds the time to the second
    done
}

@test "a verdict fail and an unusable result line start request-attest as well" {
    result_line posted 'r["verdict"] = "fail"; r["reason"] = "x"' > "$FAKE/stdout"
    review demo 12 10 1
    attested_once
    rm -f -- "${FAKE:?}/attest" "${FAKE:?}/stdout"
    echo 1 > "$FAKE/rc"
    sleep 1.1
    review demo 12 10 1
    [ "$status" -eq 1 ]
    attested_once
}

@test "the exit code of the review is not changed by the exit code of request-attest" {
    local attest
    for attest in 1 2 3 4 5; do
        result_line posted > "$FAKE/stdout"
        echo "$attest" > "$FAKE/attest.rc"
        rm -f -- "${FAKE:?}/inbox" "${FAKE:?}/attest"
        review demo 12 10 1
        [ "$status" -eq 0 ]
        attested_once
        told_karo
        sleep 1.1
    done
    result_line limit > "$FAKE/stdout"
    echo 3 > "$FAKE/rc"
    echo 0 > "$FAKE/attest.rc"
    review demo 12 10 1
    [ "$status" -eq 3 ]
}

@test "request-attest that could not tell the karo, or died: the karo is told by request-review" {
    local attest
    for attest in 6 126 137; do
        result_line posted > "$FAKE/stdout"
        echo "$attest" > "$FAKE/attest.rc"
        rm -f -- "${FAKE:?}/inbox" "${FAKE:?}/attest"
        review demo 12 10 1
        [ "$status" -eq 0 ]
        [ "$(wc -l < "$FAKE/inbox")" -eq 10 ]
        [ "$(sed -n 7p "$FAKE/inbox")" = "karo" ]
        [[ "$(sed -n 8p "$FAKE/inbox")" == *"demo PR #12 request-attest の終了=$attest。"* ]]
        [ "$(sed -n 10p "$FAKE/inbox")" = "request-review" ]
        sleep 1.1
    done
}

@test "request-attest that is not there: the exit code stays and the karo is told" {
    rm -f -- "${ROOT:?}/scripts/factory/request-attest"
    result_line posted > "$FAKE/stdout"
    review demo 12 10 1
    [ "$status" -eq 0 ]
    [[ "$(sed -n 8p "$FAKE/inbox")" == *"request-attest の終了=127。"* ]]
}

@test "request-attest is started even when the review could not be recorded or told" {
    mkdir -p "$(RESULT)"
    result_line posted > "$FAKE/stdout"
    review demo 12 10 1
    [ "$status" -eq 4 ]
    attested_once
    rm -f -- "${FAKE:?}/attest"
    : > "$FAKE/inbox.fail"
    sleep 1.1
    review demo 12 10 1
    [ "$status" -eq 4 ]
    attested_once
}
