#!/usr/bin/env bats
# request_attest.bats — tests for scripts/factory/request-attest
#
# The real sudo, the real review tool, GitHub and the real mailbox are never
# touched. Each test runs a COPY of the script inside a throwaway tree under the
# git-ignored .work/ directory, in which only the `SUDO_BIN=` line and the four
# lines of seconds are rewritten (a test below checks that the copy differs in
# exactly those). The gh-factory beside the copy, scripts/inbox_write.sh and
# config/projects.yaml of that tree are made up here.
#
# Run: bats tests/factory/request_attest.bats

bats_require_minimum_version 1.5.0

SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
CALL=$'-n\n-u\nfactory-review\n/usr/local/lib/shogun-factory/review-run'

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SOURCE="${REQUEST_ATTEST_UNDER_TEST:-$REPO/scripts/factory/request-attest}"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_request_attest_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    ROOT="$BASE/root"
    export FAKE="$BASE/fake"
    mkdir -p "$ROOT/scripts/factory" "$ROOT/config" "$FAKE"
    TOOL="$ROOT/scripts/factory/request-attest"
    mkcopy 1 8 2 5

    # fake sudo: keeps argv and standard input, prints $FAKE/stdout, exits with $FAKE/rc
    cat > "$BASE/fake-sudo" <<'EOF'
#!/usr/bin/env bash
echo call >> "$FAKE/sudo.calls"
printf '%s\n' "$@" > "$FAKE/argv"
cat > "$FAKE/stdin"
[ ! -e "$FAKE/stderr" ] || cat "$FAKE/stderr" >&2
[ ! -e "$FAKE/stdout" ] || cat "$FAKE/stdout"
exit "$(cat "$FAKE/rc" 2>/dev/null || echo 0)"
EOF
    chmod +x "$BASE/fake-sudo"

    # fake gh-factory: $FAKE/plan holds one word per poll; the last one repeats
    cat > "$ROOT/scripts/factory/gh-factory" <<'EOF'
#!/usr/bin/python3 -I
import json, os, sys, time
fake = os.environ["FAKE"]
log = os.path.join(fake, "gh.log")
with open(log, "a") as handle:
    handle.write(" ".join(sys.argv[1:]) + "\n")
path = sys.argv[-1]
polls = sum(1 for line in open(log) if "/pulls/" in line)
plan = open(os.path.join(fake, "plan")).read().split()
word = plan[min(polls, len(plan)) - 1]
sha = ("b" if word == "moved" else "a") * 40
if word == "fail":
    print("made-up GitHub trouble", file=sys.stderr)
    sys.exit(1)
if word == "hang":
    time.sleep(30)
if word == "garbage":
    print("<html>")
    sys.exit(0)
if "/pulls/" in path:
    print(json.dumps({"number": 14, "head": {"sha": "zz" if word == "badhead" else sha}}))
    sys.exit(0)


def run(name, status="completed", conclusion="success"):
    return {"path": ".github/workflows/%s.yml" % name, "status": status, "conclusion": conclusion}


runs = {
    "done": [run("ci"), run("security")],
    "moved": [run("ci"), run("security")],
    "failed": [run("ci", conclusion="failure"), run("security", conclusion="cancelled")],
    "others": [run("ci"), run("security"), run("nightly", "queued", None)],
    "running": [run("ci"), run("security", "in_progress", None)],
    "queued": [run("ci", "queued", None), run("security")],
    "rerun": [run("ci"), run("ci", "queued", None), run("security")],
    "missing_ci": [run("security")],
    "missing_security": [run("ci", "in_progress", None)],
    "none": [],
    "toomany": [run("ci"), run("security")],
}.get(word, [])
total = 101 if word == "toomany" else len(runs)
if word == "nolist":
    print(json.dumps({"message": "x"}))
    sys.exit(0)
print(json.dumps({"total_count": total, "workflow_runs": runs}))
EOF
    chmod +x "$ROOT/scripts/factory/gh-factory"

    # fake mailbox: one argument per line
    cat > "$ROOT/scripts/inbox_write.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$#" "$@" >> "$FAKE/inbox"
[ ! -e "$FAKE/inbox.fail" ] || exit 1
EOF

    cat > "$ROOT/config/projects.yaml" <<'EOF'
projects:
  - id: demo
    factory: true
    remote: "https://github.com/example-owner/demo-app.git"
  - id: off
    factory: false
    remote: "https://github.com/example-owner/off-app.git"
  - id: ssh
    factory: true
    remote: "git@github.com:example-owner/ssh-app.git"
  - id: dup
    factory: true
    remote: "https://github.com/example-owner/d1.git"
  - id: dup
    factory: true
    remote: "https://github.com/example-owner/d2.git"
EOF
    plan done
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# mkcopy <poll> <max wait> <no run> <gh timeout>
mkcopy() {
    sed -e "s|^SUDO_BIN=.*\$|SUDO_BIN=\"$BASE/fake-sudo\"|" \
        -e "s|^POLL_SEC=.*\$|POLL_SEC=$1|" -e "s|^MAX_WAIT_SEC=.*\$|MAX_WAIT_SEC=$2|" \
        -e "s|^NO_RUN_SEC=.*\$|NO_RUN_SEC=$3|" -e "s|^GH_TIMEOUT_SEC=.*\$|GH_TIMEOUT_SEC=$4|" \
        "$SOURCE" > "$TOOL"
    chmod +x "$TOOL"
    grep -qx "SUDO_BIN=\"$BASE/fake-sudo\"" "$TOOL" || { echo "the copy does not call the fake sudo" >&2; return 1; }
}

plan() { printf '%s\n' "$@" > "$FAKE/plan"; }

# attest <arguments…> — call the copy, keep stdout and stderr apart
attest() {
    run --separate-stderr timeout 60 "$TOOL" "$@"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

# result_line <outcome> [python statement changing r]
result_line() {
    python3 - "$1" "${2:-}" "$SHA" <<'PY'
import json, sys
outcome, change, SHA = sys.argv[1:4]
ids = ["P1", "P2", "P3", "P4", "P5", "W1", "W2", "W3", "C1", "C2", "M1", "M2", "R"]
judged = outcome in ("attested", "refused", "pending", "unreadable")
conditions = {i: "ok" for i in ids} if judged else None
if outcome == "refused":
    conditions["W2"] = "ng"
elif outcome == "pending":
    conditions["W2"] = "pending"
elif outcome == "unreadable":
    conditions["R"] = "unread"
r = {"type": "attest_result", "version": 1, "mode": "attest", "project": "demo", "pr": 14,
     "outcome": outcome, "head_sha": SHA if judged else None, "conditions": conditions,
     "forged": False, "status_written": "success" if outcome == "attested" else None,
     "error": None if judged else "made-up stop",
     "started_at": "2026-01-02T03:04:05+09:00", "finished_at": "2026-01-02T03:04:25+09:00"}
exec(change)
print(json.dumps(r))
PY
}

answers() {  # <exit code of review-run> <outcome> [change]
    echo "$1" > "$FAKE/rc"
    result_line "$2" "${3:-}" > "$FAKE/stdout"
}

RESULT() { printf '%s\n' "$ROOT/queue/reports/attest_demo_pr14.yaml"; }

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
    [ "$(sed -n 5p "$FAKE/inbox")" = "request-attest" ]
}

polls() { grep -c '/pulls/' "$FAKE/gh.log" 2>/dev/null || true; }

sudo_calls() { if [ -e "$FAKE/sudo.calls" ]; then wc -l < "$FAKE/sudo.calls"; else echo 0; fi; }

called_once() {
    [ "$(sudo_calls)" -eq 1 ]
    [ "$(cat "$FAKE/argv")" = "$CALL" ]
    [ "$(wc -l < "$FAKE/stdin")" -eq 1 ]
    [ "$(cat "$FAKE/stdin")" = "{\"mode\":\"${1:-attest}\",\"project\":\"demo\",\"pr\":14}" ]
}

# timed_out — nothing was asked of review-run, pending is recorded and told
timed_out() {
    [ "$status" -eq 4 ]
    [ "$(sudo_calls)" -eq 0 ]
    [ "$(field "$(RESULT)" outcome)" = '"pending"' ]
    [ "$(field "$(RESULT)" conditions)" = "null" ]
    [ "$(field "$(RESULT)" head_sha)" = "null" ]
    [ "$(field "$(RESULT)" forged)" = "false" ]
    [ "$(field "$(RESULT)" status_written)" = "null" ]
    [[ "$(field "$(RESULT)" error)" == *"review-run was not called"* ]]
    told_karo
    [[ "$(message)" == *"outcome=pending forged=false head=- status_written=-"* ]]
    [[ "$(message)" == *"照らしは呼ばなんだ"* ]]
}

# unusable <why> — the result line cannot be used: treated as stopped
unusable() {
    [ "$status" -eq 5 ]
    [ "$(field "$(RESULT)" outcome)" = '"stopped"' ]
    [ "$(field "$(RESULT)" conditions)" = "null" ]
    [ "$(field "$(RESULT)" head_sha)" = "null" ]
    [ "$(field "$(RESULT)" forged)" = "false" ]
    [ "$(field "$(RESULT)" status_written)" = "null" ]
    [ "$(field "$(RESULT)" pr)" = "14" ]
    [[ "$(field "$(RESULT)" error)" == *"$1"* ]]
    told_karo
    [[ "$(message)" == *"outcome=stopped forged=false head=- status_written=-"* ]]
    [[ "$(message)" == *"最後の結果の行が無いか使えぬ"* ]]
}

# ── the production file ──────────────────────────────────────────────────────

@test "the script in the repository is executable and holds the first values of section 9-8" {
    [ -x "$REPO/scripts/factory/request-attest" ]
    grep -qx 'SUDO_BIN="/usr/bin/sudo"' "$SOURCE"
    grep -qx 'REVIEW_RUN="/usr/local/lib/shogun-factory/review-run"' "$SOURCE"
    grep -qx 'POLL_SEC=60' "$SOURCE"
    grep -qx 'MAX_WAIT_SEC=1800' "$SOURCE"
    grep -qx 'NO_RUN_SEC=300' "$SOURCE"
}

@test "the copy under test differs from the script in the SUDO_BIN line and the four lines of seconds only" {
    run diff "$SOURCE" "$TOOL"
    [ "$(printf '%s\n' "$output" | grep -c '^>')" -eq 5 ]
    [ "$(printf '%s\n' "$output" | grep -c '^<')" -eq 5 ]
    [ "$(printf '%s\n' "$output" | grep -cE '^< (SUDO_BIN|POLL_SEC|MAX_WAIT_SEC|NO_RUN_SEC|GH_TIMEOUT_SEC)=')" -eq 5 ]
}

@test "the script reads GitHub only: no write of a status or a comment is in it" {
    run ! grep -qE -- '--method (POST|PATCH|PUT|DELETE)|/statuses|/comments|dark-merge|dark-sample' "$SOURCE"
}

# ── the words ────────────────────────────────────────────────────────────────

# refused <text> — exit 2, nothing read, nothing started, nothing written
refused() {
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: request-attest: "*"$1"* ]]
    [[ "$stderr" == *"usage: request-attest"* ]]
    [ ! -e "$FAKE/argv" ]
    [ ! -e "$FAKE/gh.log" ]
    [ ! -e "$FAKE/inbox" ]
    [ ! -e "$ROOT/queue" ]
}

@test "one or four arguments stop" {
    attest demo
    refused "two or three arguments are required (found 1)"
    attest demo 14 --check extra
    refused "two or three arguments are required (found 4)"
}

@test "a project or a pr outside the rule stops" {
    local bad
    for bad in "" Demo -demo .demo "de/mo" "de mo" 'de"mo' $'demo\nx' "$(printf 'a%.0s' $(seq 65))"; do
        attest "$bad" 14
        refused "invalid project"
    done
    for bad in "" 0 -1 014 1000000000 1.5 14a ' 14' $'14\n15' '14}'; do
        attest demo "$bad"
        refused "the pr must be"
    done
}

@test "a third argument other than --check stops" {
    local bad
    for bad in "" check --Check "--check " --wait 1; do
        attest demo 14 "$bad"
        refused "the third argument can only be --check"
    done
}

# ── waiting ──────────────────────────────────────────────────────────────────

@test "both runs completed at the first read: review-run is called once with the request of section 9-3" {
    answers 0 attested
    attest demo 14
    [ "$status" -eq 0 ]
    [ "$(polls)" -eq 1 ]
    called_once
}

@test "every read is a GET through gh-factory of this project: the pull request, then the runs of its head" {
    answers 0 attested
    attest demo 14
    [ "$(cat "$FAKE/gh.log")" = "demo api --method GET repos/example-owner/demo-app/pulls/14
demo api --method GET repos/example-owner/demo-app/actions/runs?head_sha=$SHA&per_page=100" ]
}

@test "runs that completed with a failure are completed: the judgement is not made here" {
    plan failed
    answers 1 refused
    attest demo 14
    [ "$status" -eq 1 ]
    [ "$(polls)" -eq 1 ]
    called_once
}

@test "a queued run of another workflow does not hold the call back" {
    plan others
    answers 0 attested
    attest demo 14
    [ "$(polls)" -eq 1 ]
    called_once
}

@test "runs that are not completed are waited for" {
    plan running queued rerun done
    answers 0 attested
    attest demo 14
    [ "$status" -eq 0 ]
    [ "$(polls)" -eq 4 ]
    called_once
}

@test "a run that is not there yet is waited for, and the call comes when it has completed" {
    mkcopy 1 8 6 5
    plan none missing_ci done
    answers 0 attested
    attest demo 14
    [ "$status" -eq 0 ]
    [ "$(polls)" -eq 3 ]
    called_once
}

@test "a run that is still missing after NO_RUN_SEC: review-run is called once, not before" {
    local word t0
    mkcopy 1 20 3 5
    answers 1 refused
    for word in missing_ci missing_security none; do
        rm -f -- "${FAKE:?}/gh.log" "${FAKE:?}/sudo.calls" "${FAKE:?}/inbox"
        plan "$word"
        t0="$(date +%s)"
        attest demo 14
        [ "$status" -eq 1 ]
        [ "$(( $(date +%s) - t0 ))" -ge 2 ]
        [ "$(polls)" -ge 3 ]
        called_once
    done
}

@test "runs that do not finish in MAX_WAIT_SEC: review-run is not called, pending, exit 4" {
    mkcopy 1 3 1 5
    plan running
    answers 0 attested
    attest demo 14
    timed_out
    [ "$(polls)" -ge 3 ]
}

@test "a read that fails is waited through and never counts as a missing run" {
    local word
    mkcopy 1 3 1 5
    answers 0 attested
    for word in fail garbage badhead toomany nolist; do
        rm -f -- "${FAKE:?}/gh.log" "${FAKE:?}/inbox"
        plan "$word"
        attest demo 14
        echo "$word"
        timed_out
        [ "$(polls)" -ge 3 ]
        [[ "$stderr" == *"a read of the runs failed"* ]]
        [[ "$stderr" != *"made-up GitHub trouble"* ]]
    done
}

@test "a read that fails and then works: the call follows" {
    plan fail garbage done
    answers 0 attested
    attest demo 14
    [ "$status" -eq 0 ]
    [ "$(polls)" -eq 3 ]
    called_once
}

@test "a read that hangs is given up after GH_TIMEOUT_SEC" {
    mkcopy 1 8 2 1
    plan hang done
    answers 0 attested
    local t0
    t0="$(date +%s)"
    attest demo 14
    [ "$status" -eq 0 ]
    [ "$(( $(date +%s) - t0 ))" -lt 15 ]
    called_once
}

@test "a head that moves: the runs of the new head are read" {
    plan running moved
    answers 0 attested
    attest demo 14
    grep -q "actions/runs?head_sha=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb&" "$FAKE/gh.log"
    called_once
}

@test "a project that the registry does not allow: nothing is read or called, stopped, exit 5" {
    local id
    answers 0 attested
    for id in unknown off ssh dup; do
        rm -f -- "${FAKE:?}/inbox"
        attest "$id" 14
        echo "$id"
        [ "$status" -eq 5 ]
        [ ! -e "$FAKE/gh.log" ]
        [ "$(sudo_calls)" -eq 0 ]
        [ "$(field "$ROOT/queue/reports/attest_${id}_pr14.yaml" outcome)" = '"stopped"' ]
        told_karo
        [[ "$(message)" == *"登録簿でこの製品を使えず、照らしは呼ばなんだ"* ]]
    done
}

# ── --check ──────────────────────────────────────────────────────────────────

@test "--check: no waiting and no read, attest_check once, a result file of its own" {
    plan running
    answers 0 attested 'r["mode"] = "attest_check"; r["status_written"] = None'
    attest demo 14 --check
    [ "$status" -eq 0 ]
    [ ! -e "$FAKE/gh.log" ]
    called_once attest_check
    [ "$(field "$ROOT/queue/reports/attest_demo_pr14_check.yaml" mode)" = '"attest_check"' ]
    [ ! -e "$(RESULT)" ]
    told_karo
    [[ "$(message)" == *"mode=attest_check outcome=attested forged=false head=$SHA status_written=-"* ]]
}

@test "--check: an answer that says a status was written is not used" {
    answers 0 attested 'r["mode"] = "attest_check"'
    attest demo 14 --check
    [ "$status" -eq 5 ]
    [[ "$(field "$ROOT/queue/reports/attest_demo_pr14_check.yaml" error)" == *"'status_written'"* ]]
}

# ── record and message ───────────────────────────────────────────────────────

@test "attested: the result file holds the fields of section 9-7, the karo is told once" {
    answers 0 attested
    attest demo 14
    [ "$status" -eq 0 ]
    python3 - "$(RESULT)" "$FAKE/stdout" <<'PY'
import json, sys, yaml
written = yaml.safe_load(open(sys.argv[1]))
sent = json.loads(open(sys.argv[2]).read())
assert written == sent, written
assert list(written) == ["type", "version", "mode", "project", "pr", "outcome", "head_sha", "conditions",
                         "forged", "status_written", "error", "started_at", "finished_at"]
PY
    told_karo
    [[ "$(message)" == *"demo PR #14 mode=attest outcome=attested forged=false head=$SHA status_written=success。結果 queue/reports/attest_demo_pr14.yaml"* ]]
    [[ "$(message)" != *"急ぎの異変"* ]]
    [[ "$output" == *"outcome=attested forged=false head=$SHA status_written=success result=queue/reports/attest_demo_pr14.yaml"* ]]
}

@test "forged: the karo is told as an urgent trouble, with forged=true" {
    answers 1 refused 'r["forged"] = True; r["conditions"]["C1"] = "ng"'
    attest demo 14
    [ "$status" -eq 1 ]
    told_karo
    [[ "$(message)" == "【急ぎの異変・偽りの緑の疑い】"* ]]
    [[ "$(message)" == *"outcome=refused forged=true head=$SHA"* ]]
    [ "$(field "$(RESULT)" forged)" = "true" ]
}

@test "forged is told even when the result file cannot be written (exit 6)" {
    mkdir -p "$(RESULT)"
    answers 1 refused 'r["forged"] = True'
    attest demo 14
    [ "$status" -eq 6 ]
    told_karo
    [[ "$(message)" == "【急ぎの異変・偽りの緑の疑い】"* ]]
    [[ "$(message)" == *"forged=true"* ]]
    [[ "$(message)" == *"the result file was not written"* ]]
}

@test "forged with unreadable (the pull request moved while read): the urgent trouble is in the message" {
    answers 5 unreadable 'r["forged"] = True; r["conditions"]["R"] = "ng"; r["conditions"]["M1"] = "ng"'
    attest demo 14
    [ "$status" -eq 5 ]
    told_karo
    [[ "$(message)" == "【急ぎの異変・偽りの緑の疑い】"* ]]
    [[ "$(message)" == *"outcome=unreadable forged=true head=$SHA"* ]]
    [ "$(field "$(RESULT)" outcome)" = '"unreadable"' ]
    [ "$(field "$(RESULT)" forged)" = "true" ]
}

@test "free text of the answer is kept in the result file and never put into the message" {
    answers 5 stopped 'r["error"] = "ERRTEXT \x27\x27\x27 \\ words"; r["extra"] = "EXTRATEXT"'
    attest demo 14
    [ "$status" -eq 5 ]
    [[ "$(field "$(RESULT)" error)" == *ERRTEXT* ]]
    told_karo
    [[ "$(message)" != *ERRTEXT* && "$(message)" != *EXTRATEXT* && "$(message)" != *"'"* ]]
    [[ "$(cat "$(RESULT)")" != *EXTRATEXT* ]]
}

@test "refused 1, bad_request 2, limit 3, pending 4, unreadable and stopped 5; each is recorded and told" {
    local pair outcome code rc
    for pair in refused:1:1 bad_request:2:2 limit:3:3 pending:4:4 unreadable:5:5 stopped:5:5; do
        IFS=: read -r outcome rc code <<< "$pair"
        answers "$rc" "$outcome"
        rm -f -- "${FAKE:?}/inbox" "${FAKE:?}/sudo.calls"
        attest demo 14
        [ "$status" -eq "$code" ]
        [ "$(field "$(RESULT)" outcome)" = "\"$outcome\"" ]
        told_karo
        [[ "$(message)" == *"outcome=$outcome forged=false"* ]]
        [[ "$(message)" != *"最後の結果の行"* ]]
        [ "$(sudo_calls)" -eq 1 ]
    done
}

@test "a refusal that does not name the request is still taken, with the words of the request" {
    answers 2 bad_request 'r["mode"] = None; r["project"] = None; r["pr"] = None'
    attest demo 14
    [ "$status" -eq 2 ]
    [ "$(field "$(RESULT)" project)" = '"demo"' ]
    [ "$(field "$(RESULT)" mode)" = '"attest"' ]
}

# ── no usable last line ──────────────────────────────────────────────────────

@test "no output at all is stopped; the message of sudo is passed through; it is not called again" {
    echo 1 > "$FAKE/rc"
    echo "sudo: made-up refusal" > "$FAKE/stderr"
    attest demo 14
    unusable "no result line (review-run exit 1)"
    [[ "$stderr" == *"sudo: made-up refusal"* ]]
    [ "$(sudo_calls)" -eq 1 ]
}

@test "a last line that is not a usable attest_result is stopped, whatever it claims" {
    local rc outcome change why n=0
    while IFS='|' read -r rc outcome change why; do
        rm -f -- "${FAKE:?}/inbox"
        answers "$rc" "$outcome" "$change"
        attest demo 14
        n=$((n + 1))
        echo "case $n: $change"
        unusable "$why"
    done <<'CASES'
0|attested|r["type"] = "review_result"|not an attest_result
0|attested|r = [r]|not an attest_result
0|attested|r["outcome"] = "posted"|outcome of the result line is unknown
0|attested|r["pr"] = 15|not for this request (pr)
0|attested|r["pr"] = "14"|not for this request (pr)
0|attested|r["project"] = "other"|not for this request (project)
0|attested|r["mode"] = "attest_check"|not for this request (mode)
0|attested|del r["mode"]|not for this request (mode)
0|attested|r["forged"] = "false"|'forged'
1|refused|del r["forged"]|'forged'
0|attested|r["head_sha"] = "zzz\x27"|'head_sha'
0|attested|r["status_written"] = "yes\x27"|'status_written'
1|refused|r["conditions"] = None|'conditions'
0|attested|del r["conditions"]["R"]|'conditions'
0|attested|r["conditions"]["C1"] = "ng"|not borne out
0|attested|r["head_sha"] = None|not borne out
1|attested|pass|not borne out
CASES
    [ "$n" -eq 17 ]
}

@test "a last line that is not JSON is stopped, even after a result line" {
    { result_line attested; echo "trailing words"; } > "$FAKE/stdout"
    attest demo 14
    unusable "the last line is not JSON"
}

# ── earlier results and failures of the wrapper ──────────────────────────────

@test "the earlier result is copied under a name with the time from date before it is replaced" {
    answers 1 refused
    attest demo 14
    cp "$(RESULT)" "$FAKE/first.yaml"
    local before after kept stamp
    before="$(date +%Y%m%dT%H%M%S)"
    answers 0 attested
    attest demo 14
    after="$(date +%Y%m%dT%H%M%S)"
    kept=("$ROOT"/queue/reports/attest_demo_pr14_2*.yaml)
    [ "${#kept[@]}" -eq 1 ]
    cmp "$FAKE/first.yaml" "${kept[0]}"
    stamp="$(basename "${kept[0]}" .yaml)"
    stamp="${stamp##*_}"
    [[ ! "$stamp" < "$before" && ! "$stamp" > "$after" ]]
    [ "$(field "$(RESULT)" outcome)" = '"attested"' ]
}

@test "several calls within a second lose none of the earlier results" {
    answers 1 refused
    local i
    for i in 1 2 3 4; do attest demo 14; done
    local kept=("$ROOT"/queue/reports/attest_demo_pr14_2*.yaml)
    [ "${#kept[@]}" -eq 3 ]
}

@test "exit 6 when the karo cannot be told; the result file stays" {
    answers 0 attested
    : > "$FAKE/inbox.fail"
    attest demo 14
    [ "$status" -eq 6 ]
    [ "$(field "$(RESULT)" outcome)" = '"attested"' ]
    [[ "$stderr" == *"the message to the karo was not delivered"* ]]
}

@test "exit 6 when the result file cannot be written; the karo is still told" {
    mkdir -p "$(RESULT)"
    answers 0 attested
    attest demo 14
    [ "$status" -eq 6 ]
    [[ "$stderr" == *"the result file was not written"* ]]
    told_karo
    [[ "$(message)" == *"outcome=attested"* ]]
}

@test "nothing is read or called when the place for the result cannot be made" {
    : > "$ROOT/queue"
    answers 0 attested
    attest demo 14
    [ "$status" -eq 6 ]
    [ ! -e "$FAKE/gh.log" ]
    [ "$(sudo_calls)" -eq 0 ]
    [ ! -e "$FAKE/inbox" ]
}
