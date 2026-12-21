#!/usr/bin/env bats
# stage7_metrics.bats — tests for scripts/factory/stage7-metrics
#
# GitHub is never contacted: a fake 'gh' at the head of PATH answers from
# stage7_metrics_fixtures/github.json and a fake token issuer stands in for the
# real one behind gh-factory. The registry, the inbox, the reports, the logs and
# the ledger are throwaway ones under the git-ignored .work/ directory. All
# names and records are made up.
#
# Run: bats tests/factory/stage7_metrics.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/stage7-metrics"
    FIXTURES="$BATS_TEST_DIRNAME/stage7_metrics_fixtures"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_stage7_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/home" "$BASE/bin" "$BASE/root/queue/inbox" "$BASE/root/queue/archive" \
        "$BASE/root/queue/reports" "$BASE/root/logs/review"
    export HOME="$BASE/home"
    export XDG_CONFIG_HOME="$HOME/.config"

    cp "$FIXTURES/fake-gh" "$BASE/bin/gh"
    chmod +x "$BASE/bin/gh"
    printf '#!/usr/bin/env bash\necho fake_token\n' > "$BASE/bin/fake-issue-token"
    chmod +x "$BASE/bin/fake-issue-token"
    export PATH="$BASE/bin:$PATH"
    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$BASE/bin/fake-issue-token"
    export SHOGUN_FACTORY_GH_CONFIG_DIR="$BASE/ghcfg"
    export FAKE_GH_DATA="$FIXTURES/github.json"
    export FAKE_GH_LOG="$BASE/gh.log"
    export SHOGUN_STAGE7_ROOT="$BASE/root"
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"

    cat > "$BASE/projects.yaml" <<'EOF'
projects:
  - id: demo
    factory: true
    remote: "https://github.com/example-owner/demo-app.git"
    approver: "demo-owner"
    app_login: "demo-factory-bot[bot]"
EOF
    cat > "$BASE/root/queue/inbox/shogun.yaml" <<'EOF'
messages:
- {id: msg_file_both, from: lord, timestamp: '2026-01-05T09:55:00', content: 'answer: B. file both', read: true}
- {id: msg_start, from: lord, timestamp: '2026-01-05T09:56:00', content: 'start the stage', read: true}
- {id: msg_sendback, from: lord, timestamp: '2026-01-05T10:20:00', content: 'not like this', read: true}
- {id: msg_agent, from: karo, timestamp: '2026-01-06T10:00:00', content: 'about #5', read: true}
EOF
    cat > "$BASE/root/queue/lord_reports.yaml" <<'EOF'
reports:
- {id: lr_question, body: 'A or B?'}
EOF
    cat > "$BASE/ledger.yaml" <<'EOF'
project: demo
classified_through: '2026-01-05T10:30:00'
contracts: [5, 7]
messages:
- {id: msg_file_both, contracts: [5, 7], action: origin, answers: lr_question}
- {id: msg_start, contracts: [5], action: origin}
- {id: msg_sendback, contracts: [5], action: sendback}
EOF
    NOW="2026-01-05T12:00:00+09:00"
}

teardown() {
    case "$BASE" in
        "$REPO"/.work/factory_stage7_test.*) rm -rf -- "$BASE" ;;
    esac
}

# count <json of {contract, github_events, message_entries}>
count() {
    printf '%s' "$1" > "$BASE/count.json"
    run "$TOOL" --count-hands "$BASE/count.json"
}

# field <python expression on d>  (d = the JSON in $output)
field() {
    printf '%s' "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"
}

measure() {
    run --separate-stderr "$TOOL" --project demo --now "$NOW" "$@"
}

# ---------------------------------------------------------------- the rule

@test "rule: a filing message that answers no question is not counted" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"origin"}]}'
    [ "$status" -eq 0 ]
    [ "$(field 'd["total"]')" = "0" ]
    [ "$(field 'd["not_counted"][0]["ref"]')" = "m1" ]
}

@test "rule: a filing message that also answers a question is counted as a message, not as a hand" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"origin","answers":"lr_q"}]}'
    [ "$status" -eq 0 ]
    [ "$(field 'd["total"]')" = "0" ]
    [ "$(field 'd["hands"]')" = "[]" ]
    [ "$(field 'd["messages_total"]')" = "1" ]
    [ "$(field 'd["not_counted"]')" = "[]" ]
}

@test "rule: one message that answers two contracts counts once in each" {
    local entries='[{"id":"m1","contracts":[9,10],"action":"origin","answers":"lr_q"}]'
    count "{\"contract\":9,\"github_events\":[],\"message_entries\":$entries}"
    [ "$(field 'd["messages_total"]')" = "1" ]
    count "{\"contract\":10,\"github_events\":[],\"message_entries\":$entries}"
    [ "$(field 'd["messages_total"]')" = "1" ]
    count "{\"contract\":11,\"github_events\":[],\"message_entries\":$entries}"
    [ "$(field 'd["messages_total"]')" = "0" ]
}

@test "rule: one message with two actions for one contract is one message" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"origin","answers":"lr_q"},{"id":"m1","contracts":[5],"action":"decision"}]}'
    [ "$(field 'd["messages_total"]')" = "1" ]
    [ "$(field 'd["total"]')" = "0" ]
}

@test "rule: every kind of writing operation that GitHub keeps is one hand, and the messages are not added to them" {
    count '{"contract":5,"message_entries":[{"id":"m1","contracts":[5],"action":"sendback"},{"id":"m2","contracts":[5],"action":"decision"}],"github_events":[{"kind":"approved","at":"2026-01-05T01:00:00Z"},{"kind":"approve","at":"2026-01-05T01:00:01Z"},{"kind":"merge","at":"2026-01-05T01:00:02Z"},{"kind":"push","at":"2026-01-05T01:00:03Z"},{"kind":"review","at":"2026-01-05T01:00:04Z"},{"kind":"close","at":"2026-01-05T01:00:05Z"}]}'
    [ "$(field 'd["total"]')" = "6" ]
    [ "$(field '[h["kind"] for h in d["hands"]]')" = "['approved', 'approve', 'merge', 'push', 'review', 'close']" ]
    [ "$(field 'set(h["source"] for h in d["hands"])')" = "{'github'}" ]
    [ "$(field 'd["messages_total"]')" = "2" ]
    [ "$(field '[m["source"] for m in d["messages"]]')" = "['message', 'message']" ]
}

@test "rule: an approval and a merge are two hands, however close in time" {
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approve","at":"2026-01-05T01:00:00Z"},{"kind":"merge","at":"2026-01-05T01:05:00Z"}]}'
    [ "$(field 'd["total"]')" = "2" ]
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approve","at":"2026-01-05T01:00:00Z"},{"kind":"merge","at":"2026-01-05T01:00:00Z"}]}'
    [ "$(field 'd["total"]')" = "2" ]
    [ "$(field '[h["kind"] for h in d["hands"]]')" = "['approve', 'merge']" ]
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approve","at":"2026-01-05T01:00:00Z"},{"kind":"merge","at":"2026-01-05T01:05:01Z"}]}'
    [ "$(field 'd["total"]')" = "2" ]
}

@test "rule: each approved label, approval and merge is one hand, nothing is merged into another" {
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approved","at":"2026-01-05T01:00:00Z"},{"kind":"approve","at":"2026-01-05T01:00:01Z"},{"kind":"merge","at":"2026-01-05T01:00:02Z"}]}'
    [ "$(field 'd["total"]')" = "3" ]
    [ "$(field '[h["kind"] for h in d["hands"]]')" = "['approved', 'approve', 'merge']" ]
}

@test "rule: every push and every approved label is a hand" {
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approved","at":"2026-01-05T01:00:00Z"},{"kind":"push","at":"2026-01-05T01:00:10Z"},{"kind":"push","at":"2026-01-05T01:00:20Z"}]}'
    [ "$(field 'd["total"]')" = "3" ]
}

@test "rule: boundary messages are listed and not counted, base messages are ignored" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"boundary","note":"n"},{"id":"m2","contracts":[5],"action":"base"}]}'
    [ "$(field 'd["total"]')" = "0" ]
    [ "$(field 'd["messages_total"]')" = "0" ]
    [ "$(field 'len(d["boundary"])')" = "1" ]
    [ "$(field 'd["not_counted"]')" = "[]" ]
}

@test "rule: what GitHub records cannot be written as a message entry" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"approved"}]}'
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown action"* ]]
}

# --------------------------------------------------------------- the values

@test "values: a merged contract with a ledger" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    # the hands are approved + approve + merge; the answering filing message and the send-back are
    # two messages of the owner, listed apart and not added to the hands
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    [ "$(field 'd["contracts"][0]["owner_messages"]["value"]')" = "2" ]
    [ "$(field 'd["contracts"][0]["duration"]["state"]')" = "merged" ]
    [ "$(field 'd["contracts"][0]["duration"]["minutes"]')" = "60.0" ]
    [ "$(field 'd["contracts"][0]["reviews"]["value"][0]["verdict"]')" = "pass" ]
    [ "$(field 'd["contracts"][0]["reviews"]["value"][0]["afterwards"]')" = "pass, merged without a request for changes" ]
    [ "$(field 'len(d["contracts"][0]["reviews"]["value"])')" = "1" ]
}

@test "values: the message that answers two contracts counts in the other one too" {
    measure --ledger "$BASE/ledger.yaml" --json 7
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["owner_messages"]["value"]')" = "1" ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "0" ]
}

@test "unknown: without a ledger the owner messages are '?' with the reason, the hands do not need it" {
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["owner_messages"]["value"]')" = "?" ]
    [ "$(field 'd["contracts"][0]["owner_messages"]["counted_so_far"]')" = "0" ]
    [[ "$(field 'd["contracts"][0]["owner_messages"]["missing"][0]')" == "no ledger classifies"* ]]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    [ "$(field 'd["contracts"][0]["hands"]["missing"]')" = "[]" ]
}

@test "unknown: a later message that the ledger has not read makes the owner messages '?'" {
    cat >> "$BASE/root/queue/inbox/shogun.yaml" <<'EOF'
- {id: msg_late, from: lord, timestamp: '2026-01-07T10:00:00', content: 'one more thing on #5', read: false}
EOF
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["owner_messages"]["value"]')" = "?" ]
    [ "$(field 'd["contracts"][0]["owner_messages"]["counted_so_far"]')" = "2" ]
    [[ "$(field 'd["contracts"][0]["owner_messages"]["missing"][0]')" == *"msg_late"* ]]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
}

@test "unknown: an unreadable inbox record makes the owner messages '?'" {
    printf 'messages: [\n' > "$BASE/root/queue/inbox/other.yaml"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["owner_messages"]["value"]')" = "?" ]
    [[ "$(field 'd["contracts"][0]["owner_messages"]["missing"][0]')" == *"queue/inbox/other.yaml"* ]]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
}

@test "unknown: no pull request and no launch log give '?', never 0" {
    measure --ledger "$BASE/ledger.yaml" --json 7
    [ "$(field 'd["contracts"][0]["reviews"]["value"]')" = "?" ]
    [ "$(field 'd["contracts"][0]["launches"]["value"]')" = "?" ]
    [[ "$(field 'd["contracts"][0]["launches"]["missing"][0]')" == "no pull request"* ]]
    measure --json 5
    [ "$(field 'd["contracts"][0]["launches"]["value"]')" = "?" ]
    [[ "$(field 'd["contracts"][0]["launches"]["missing"][0]')" == "PR #6: no launch log"* ]]
}

@test "values: launch logs are counted and a result file without a status is a round" {
    : > "$BASE/root/logs/review/demo-pr6-r1-20260105T100000.jsonl"
    : > "$BASE/root/logs/review/demo-pr6-r1-20260105T100000.txt"
    : > "$BASE/root/logs/review/demo-pr6-r2-20260105T102900.jsonl"
    : > "$BASE/root/logs/review/demo-pr66-r1-20260105T100000.jsonl"
    cat > "$BASE/root/queue/reports/review_demo_pr6_r1.yaml" <<'EOF'
{round: 1, outcome: not_posted, verdict: null, head_sha: aaaa000000000000000000000000000000000001,
 started_at: '2026-01-05T10:00:00+09:00', finished_at: '2026-01-05T10:01:00+09:00'}
EOF
    cat > "$BASE/root/queue/reports/review_demo_pr6.yaml" <<'EOF'
{round: 2, outcome: posted, verdict: pass, head_sha: aaaa000000000000000000000000000000000001,
 started_at: '2026-01-05T10:29:00+09:00', finished_at: '2026-01-05T10:30:30+09:00'}
EOF
    measure --json 5
    [ "$(field 'd["contracts"][0]["launches"]["value"]')" = "2" ]
    [ "$(field '[(r["round"], r["verdict"], r["outcome"]) for r in d["contracts"][0]["reviews"]["value"]]')" \
        = "[(1, '?', 'not_posted'), (2, 'pass', 'posted')]" ]
    [ "$(field 'd["contracts"][0]["reviews"]["value"][1]["source"]')" = "result file + status" ]
}

@test "values: a contract that is not merged is shown as in progress with the time of the measurement" {
    measure 7
    [ "$status" -eq 0 ]
    [[ "$output" == *"in progress: 120.0 min as of 2026-01-05T12:00:00+09:00"* ]]
    [[ "$output" == *"| #7 | - | 0 |"* ]]
    [[ "$output" == *"| ? (0 counted so far) |"* ]]
}

@test "table: values and the boundary of one run" {
    measure --ledger "$BASE/ledger.yaml" 5 7
    [ "$status" -eq 0 ]
    [[ "$output" == *"| #5 | #6 | 3 | 60.0 min | PR #6 round ?: pass/posted | ? | 0 | 2 |"* ]]
    [[ "$output" == *"owner messages (apart)"* ]]
    [[ "$output" == *"not counted: msg_start"* ]]
}

# --------------------------------------------------------------- requests

# decisions of the lord report ledger: the requests are counted apart from the hands
write_decisions() {
    cat > "$BASE/root/queue/lord_reports.yaml" <<'YAML'
reports:
- {id: lr_question, body: 'A or B?'}
- {id: lr_r1, kind: decision, cmd: cmd_1, contracts: ['demo#5'], stage: other, created_at: '2026-01-05T01:10:00+09:00', answered_by: superseded}
- {id: lr_r2, kind: decision, cmd: cmd_1, contracts: ['demo#5'], stage: other, created_at: '2026-01-05T01:20:00+09:00'}
- {id: lr_r3, kind: decision, cmd: cmd_1, contracts: ['demo#5', 'demo#7'], stage: other, created_at: '2026-01-05T01:30:00+09:00'}
- {id: lr_other, kind: decision, cmd: cmd_1, contracts: ['other-product#5'], stage: other, created_at: '2026-01-05T01:40:00+09:00'}
- {id: lr_free, kind: decision, cmd: cmd_1, contracts: [], stage: other, created_at: '2026-01-05T01:50:00+09:00'}
- {id: lr_res, kind: result, cmd: cmd_1, contracts: ['demo#5'], created_at: '2026-01-05T01:55:00+09:00'}
YAML
}

@test "requests: each decision that names the contract is one request, counted apart from the hands" {
    write_decisions
    measure --ledger "$BASE/ledger.yaml" --json 5 7
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["requests"]["value"]')" = "3" ]
    [ "$(field 'd["contracts"][1]["requests"]["value"]')" = "1" ]
    [ "$(field '[e["id"] for e in d["contracts"][0]["requests"]["entries"]]')" = "['lr_r1', 'lr_r2', 'lr_r3']" ]
    # the request asked once more (lr_r1 was closed by a later one) counts, and the hands do not change
    [ "$(field '[e["superseded"] for e in d["contracts"][0]["requests"]["entries"]]')" = "[True, False, False]" ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    [ "$(field 'd["contracts"][0]["owner_messages"]["value"]')" = "2" ]
}

@test "requests: a decision with no contracts field filed while the contract was open makes the value unknown" {
    write_decisions
    cat >> "$BASE/root/queue/lord_reports.yaml" <<'YAML'
- {id: lr_old, kind: decision, cmd: cmd_0, created_at: '2026-01-05T10:30:00+09:00'}
YAML
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["requests"]["value"]')" = "不明" ]
    [ "$(field 'd["contracts"][0]["requests"]["counted_so_far"]')" = "3" ]
    [[ "$(field 'd["contracts"][0]["requests"]["missing"][0]')" == *"lr_old"* ]]
    measure --ledger "$BASE/ledger.yaml" 5
    [[ "$output" == *"不明 (3 so far)"* ]]
}

@test "requests: a decision with no contracts field filed before the contract is not a reason for unknown" {
    write_decisions
    cat >> "$BASE/root/queue/lord_reports.yaml" <<'YAML'
- {id: lr_old, kind: decision, cmd: cmd_0, created_at: '2025-12-01T01:15:00+09:00'}
YAML
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field 'd["contracts"][0]["requests"]["value"]')" = "3" ]
}

@test "requests: no decision at all is 0, an archive of the ledger is read too" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field 'd["contracts"][0]["requests"]["value"]')" = "0" ]
    cat > "$BASE/root/queue/archive/lord_reports_old.yaml" <<'YAML'
reports:
- {id: lr_arch, kind: decision, contracts: ['demo#5'], created_at: '2026-01-05T01:12:00+09:00'}
YAML
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field 'd["contracts"][0]["requests"]["value"]')" = "1" ]
}

# ------------------------------------------------------------ read-only use

@test "GitHub: every call is a GET without a field or a body" {
    measure --ledger "$BASE/ledger.yaml" 5 7
    [ "$status" -eq 0 ]
    [ -s "$FAKE_GH_LOG" ]
    run python3 - "$FAKE_GH_LOG" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    args = json.loads(line)
    assert args[:3] == ["api", "--method", "GET"], args
    assert args[3].startswith("repos/example-owner/demo-app/"), args
    assert not {"-f", "-F", "-X", "--field", "--raw-field", "--input"} & set(args), args
PY
    [ "$status" -eq 0 ]
}

@test "GitHub: the tool refuses another method and a path outside the repository" {
    run python3 - "$TOOL" <<'PY'
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("stage7", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("stage7", loader))
loader.exec_module(module)
refused = 0
for method in ("POST", "PATCH", "PUT", "DELETE", "get"):
    try:
        module.GitHub("demo", "example-owner/demo-app").get("issues/5", method=method)
    except module.Stop:
        refused += 1
for path in ("graphql", "repos/other/repo/issues", "repos/example-owner/demo-app/../../x", "-XPOST"):
    try:
        module.check_request("GET", path, "example-owner/demo-app")
    except module.Stop:
        refused += 1
print(refused)
PY
    [ "$status" -eq 0 ]
    [ "$output" = "9" ]
    [ ! -e "$FAKE_GH_LOG" ]
}

@test "stop: a failed GET stops the run without a value" {
    measure --json 99
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == "ERROR: stage7-metrics: GET issues/99 failed"* ]]
}

@test "stop: a ledger that names a message or a question that is in no record" {
    sed -i 's/id: msg_sendback/id: msg_nowhere/' "$BASE/ledger.yaml"
    measure --ledger "$BASE/ledger.yaml" 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"in no inbox record"* ]]
    sed -i 's/id: msg_nowhere/id: msg_sendback/; s/answers: lr_question/answers: lr_nowhere/' "$BASE/ledger.yaml"
    measure --ledger "$BASE/ledger.yaml" 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"in no report record"* ]]
}

@test "usage: no issue number" {
    run "$TOOL" --project demo
    [ "$status" -eq 2 ]
}

# ------------------------------------------------- version and start records

# start_record <issue> <file name> <commit> <sha of the first tool or the unknown word> [why]
# writes a start record the way assign-contract does (two tools: one read, one as given)
start_record() {
    local dir="$BASE/root/queue/factory_starts/demo/$1"
    mkdir -p "$dir"
    {
        printf 'record_version: 1\nproject: demo\nissue: %s\n' "$1"
        printf "recorded_at: '2026-01-05T09:00:00+09:00'\n"
        printf "shogun_head:\n  commit: '%s'\n" "$3"
        printf 'tools:\n'
        printf '  - {name: issue-token, path: /usr/local/lib/shogun-factory/issue-token, sha256: %s}\n' \
            "$(printf 'a%.0s' $(seq 64))"
        if [ "$4" = "不明" ]; then
            printf "  - {name: review-mcp, path: /usr/local/lib/shogun-factory/review-mcp, sha256: 不明, why: '%s'}\n" "${5:-no such file or directory}"
        else
            printf '  - {name: review-mcp, path: /usr/local/lib/shogun-factory/review-mcp, sha256: %s}\n' "$4"
        fi
    } > "$dir/$2"
}

COMMIT_A="$(printf '1%.0s' $(seq 40))"
COMMIT_B="$(printf '2%.0s' $(seq 40))"
HASH_B="$(printf 'b%.0s' $(seq 64))"

@test "version: --json starts with schema_version 4" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'list(d)[0]')" = "schema_version" ]
    [ "$(field 'd["schema_version"]')" = "4" ]
    [ "$(field 'type(d["schema_version"]).__name__')" = "int" ]
}

@test "version: the --count-hands JSON starts with schema_version 4 too" {
    count '{"contract":5,"github_events":[],"message_entries":[]}'
    [ "$status" -eq 0 ]
    [ "$(field 'list(d)[0]')" = "schema_version" ]
    [ "$(field 'd["schema_version"]')" = "4" ]
    [ "$(field 'd["total"]')" = "0" ]
}

@test "start: a record is carried into the JSON of its contract" {
    start_record 5 20260105T000000000000Z-01.yaml "$COMMIT_A" "$HASH_B"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'len(d["contracts"][0]["start"]["value"])')" = "1" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["recorded_at"]')" = "2026-01-05T09:00:00+09:00" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["shogun_head"]["commit"]')" = "$COMMIT_A" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["tools"][1]["sha256"]')" = "$HASH_B" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["tools"][1]["name"]')" = "review-mcp" ]
    [ "$(field 'd["contracts"][0]["start"]["missing"]')" = "[]" ]
    # another contract's record is not carried into this one
    [ "$(field 'd["contracts"][0]["issue"]')" = "5" ]
}

@test "start: a tool that could not be read is the unknown word with its reason, not 0 or empty" {
    start_record 5 20260105T000000000000Z-01.yaml "$COMMIT_A" "不明" "permission denied"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["tools"][1]["sha256"]')" = "不明" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["tools"][1]["why"]')" = "permission denied" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["tools"][0]["sha256"]')" = "$(printf 'a%.0s' $(seq 64))" ]
}

@test "start: a HEAD that could not be read keeps its reason" {
    start_record 5 20260105T000000000000Z-01.yaml "$COMMIT_A" "$HASH_B"
    sed -i "s/commit: '$COMMIT_A'/commit: 不明\n  why: 'HEAD cannot be read (git exit 128)'/" \
        "$BASE/root/queue/factory_starts/demo/5/20260105T000000000000Z-01.yaml"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["shogun_head"]["commit"]')" = "不明" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["shogun_head"]["why"]')" = "HEAD cannot be read (git exit 128)" ]
}

@test "start: a contract without a record is the unknown word with the reason, never empty" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["start"]["value"]')" = "不明" ]
    [[ "$(field 'd["contracts"][0]["start"]["missing"][0]')" == "no start record in queue/factory_starts/demo/5"* ]]
    # a record of another contract does not stand in for it
    start_record 7 20260105T000000000000Z-01.yaml "$COMMIT_A" "$HASH_B"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field 'd["contracts"][0]["start"]["value"]')" = "不明" ]
}

@test "start: a record that cannot be read or has an unknown version is reported, the others are kept" {
    start_record 5 20260105T000000000000Z-01.yaml "$COMMIT_A" "$HASH_B"
    printf 'record_version: 99\n' > "$BASE/root/queue/factory_starts/demo/5/20260105T000100000000Z-01.yaml"
    printf '{ not yaml' > "$BASE/root/queue/factory_starts/demo/5/20260105T000200000000Z-01.yaml"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'len(d["contracts"][0]["start"]["value"])')" = "3" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["shogun_head"]["commit"]')" = "$COMMIT_A" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][1]["recorded_at"]')" = "不明" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][2]["shogun_head"]["commit"]')" = "不明" ]
    [ "$(field 'len(d["contracts"][0]["start"]["missing"])')" = "2" ]
    [[ "$(field 'd["contracts"][0]["start"]["missing"][0]')" == *"record_version 99"* ]]
}

@test "start: two starts of one contract are both listed, oldest first" {
    start_record 5 20260105T000000000000Z-01.yaml "$COMMIT_A" "$HASH_B"
    start_record 5 20260105T010000000000Z-01.yaml "$COMMIT_B" "$HASH_B"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'len(d["contracts"][0]["start"]["value"])')" = "2" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][0]["shogun_head"]["commit"]')" = "$COMMIT_A" ]
    [ "$(field 'd["contracts"][0]["start"]["value"][1]["shogun_head"]["commit"]')" = "$COMMIT_B" ]
}

@test "start: the table shows one line, with the tools that could not be read" {
    start_record 5 20260105T000000000000Z-01.yaml "$COMMIT_A" "不明"
    measure --ledger "$BASE/ledger.yaml" 5
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c '^- start: ')" = "1" ]
    [[ "$output" == *"- start: recorded 2026-01-05T09:00:00+09:00, HEAD ${COMMIT_A:0:12}, tools read 1, 不明 1 (review-mcp)"* ]]
}

@test "start: the table says the unknown word when there is no record" {
    measure --ledger "$BASE/ledger.yaml" 5
    [ "$status" -eq 0 ]
    [[ "$output" == *"- start: 不明"* ]]
    [[ "$output" == *"- ? start: no start record in queue/factory_starts/demo/5"* ]]
}

# ------------------------------------------- version 2: rules, CI, times, ids, AI marks

SHA_A="aaaa000000000000000000000000000000000001"
SHA_B="bbbb000000000000000000000000000000000002"
SHA_C="cccc000000000000000000000000000000000003"
REVIEWER="shun2580-factory-reviewer[bot]"

# edit_gh <python statements on d>: a private copy of the fixture, changed, used from now on
# (R is the path head of the repository in the keys of d)
edit_gh() {
    cp "$FIXTURES/github.json" "$BASE/github.json"
    python3 - "$BASE/github.json" "$1" <<'PY'
import json, sys
path = sys.argv[1]
d = json.load(open(path))
R = "repos/example-owner/demo-app/"
exec(sys.argv[2])
json.dump(d, open(path, "w"))
PY
    export FAKE_GH_DATA="$BASE/github.json"
}

# expected_id <kind> <part>...: the id as docs/factory/stage7-metrics.md builds it (project demo)
expected_id() {
    python3 - "$@" <<'PY'
import hashlib, sys
kind, parts = sys.argv[1], sys.argv[2:]
text = "\x1f".join([kind, "demo"] + parts)
print("%s-%s" % (kind, hashlib.sha256(text.encode()).hexdigest()[:16]))
PY
}

# ci_field <check> <source> <subscript>: a field of the row of one check of contract 5
ci_field() {
    field "[r for r in d['contracts'][0]['ci']['value'] if r['check']=='$1' and r['source']=='$2'][0]$3"
}

@test "rules_version: an integer right after schema_version, 4 now, in both outputs" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'list(d)[:2]')" = "['schema_version', 'rules_version']" ]
    [ "$(field 'd["rules_version"]')" = "4" ]
    [ "$(field 'type(d["rules_version"]).__name__')" = "int" ]
    count '{"contract":5,"github_events":[],"message_entries":[]}'
    [ "$(field 'd["rules_version"]')" = "4" ]
}

@test "ci: each required check of the head with result, time and role from the issuer" {
    edit_gh 'd[R+"commits/'$SHA_A'/statuses"] = [
      {"context": "ai-review", "state": "success", "creator": {"login": "'$REVIEWER'"}, "created_at": "2026-01-05T01:30:00Z"},
      {"context": "ci-attest", "state": "success", "creator": {"login": "'$REVIEWER'"}, "created_at": "2026-01-05T01:50:00Z"}]
d[R+"issues/6/comments"] = [{"user": {"login": "'$REVIEWER'"}, "created_at": "2026-01-05T01:30:01Z"}]'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field '[(r["check"], r["role"], r["result"], r["at"]) for r in d["contracts"][0]["ci"]["value"]]')" \
        = "[('ai-review', 'ai_review', 'success', '2026-01-05T10:30:00+09:00'), ('ci', 'ci', 'success', '2026-01-05T10:41:00+09:00'), ('ci-attest', 'ci_attestation', 'success', '2026-01-05T10:50:00+09:00')]" ]
    [ "$(field 'd["contracts"][0]["ci"]["required_checks"]')" \
        = "[{'context': 'ai-review', 'integration_id': 6052903}, {'context': 'ci', 'integration_id': 15368}, {'context': 'ci-attest', 'integration_id': 6052903}]" ]
    [ "$(ci_field ci check_run '["issuer"]')" = "{'kind': 'check_run', 'app_id': 15368, 'app_slug': 'github-actions'}" ]
    [ "$(ci_field ai-review status '["issuer"]')" = "{'kind': 'status', 'creator': '$REVIEWER'}" ]
    [ "$(field 'd["contracts"][0]["ci"]["missing"]')" = "[]" ]
}

@test "ci: a check whose issuer is in no row of the table has the role unknown, never a guess" {
    # the fixture's own statuses come from a bot that is not in the table
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(ci_field ai-review status '["role"]')" = "不明" ]
    [ "$(ci_field ci status '["role"]')" = "不明" ]
    [ "$(ci_field ci status '["result"]')" = "failure" ]
    # a check run of an app other than the required one is not the required check
    edit_gh 'd[R+"commits/'$SHA_A'/check-runs"] = [
      {"id": 9, "name": "ci", "status": "completed", "conclusion": "success", "completed_at": "2026-01-05T01:41:00Z", "app": {"id": 99, "slug": "other-app"}}]'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field '[r for r in d["contracts"][0]["ci"]["value"] if r["source"]=="check_run"]')" = "[]" ]
}

@test "ci: a rerun gives the last result as the value, and a pass after a failure is marked" {
    # fixture: ci failed at 10:21, passed at 10:41
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(ci_field ci check_run '["result"]')" = "success" ]
    [ "$(ci_field ci check_run '["attempts"]')" = "2" ]
    [ "$(ci_field ci check_run '["passed_on_rerun"]')" = "True" ]
    # passed first, failed on the rerun: the value is the failure, no mark
    edit_gh 'for run in d[R+"commits/'$SHA_A'/check-runs"]:
    if run["id"] == 1: run["conclusion"] = "success"
    if run["id"] == 2: run["conclusion"] = "failure"'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(ci_field ci check_run '["result"]')" = "failure" ]
    [ "$(ci_field ci check_run '["passed_on_rerun"]')" = "False" ]
    # passed at the first try: no mark
    edit_gh 'd[R+"commits/'$SHA_A'/check-runs"] = d[R+"commits/'$SHA_A'/check-runs"][1:]'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(ci_field ci check_run '["attempts"]')" = "1" ]
    [ "$(ci_field ci check_run '["passed_on_rerun"]')" = "False" ]
    # a rerun that is still running is the value as it is
    edit_gh 'd[R+"commits/'$SHA_A'/check-runs"][1].update(status="in_progress", conclusion=None, completed_at=None)'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(ci_field ci check_run '["result"]')" = "in_progress" ]
    [ "$(ci_field ci check_run '["passed_on_rerun"]')" = "False" ]
}

@test "ci: every commit that was the head counts, a commit that only sits in the history does not" {
    edit_gh 'd[R+"activity"].insert(1, {"activity_type": "force_push", "ref": "refs/heads/ctr-5-add-list", "actor": {"login": "demo-factory-bot[bot]"}, "timestamp": "2026-01-05T01:20:00Z", "before": "'$SHA_B'", "after": "'$SHA_A'"})
d[R+"pulls/6/commits"] = [{"sha": "'$SHA_A'"}, {"sha": "'$SHA_C'"}]
d[R+"commits/'$SHA_B'/statuses"] = []
d[R+"commits/'$SHA_B'/check-runs"] = [{"id": 5, "name": "ci", "status": "completed", "conclusion": "failure", "completed_at": "2026-01-05T01:05:00Z", "app": {"id": 15368, "slug": "github-actions"}}]
d[R+"commits/'$SHA_C'/statuses"] = []'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field '[(h["sha"][:4], h["since"]) for h in d["contracts"][0]["ci"]["heads"]]')" \
        = "[('aaaa', '2026-01-05T10:10:00+09:00'), ('bbbb', '不明')]" ]
    [ "$(field 'sorted({r["sha"][:4] for r in d["contracts"][0]["ci"]["value"]})')" = "['aaaa', 'bbbb']" ]
    [ "$(field '[r["result"] for r in d["contracts"][0]["ci"]["value"] if r["sha"][:4]=="bbbb"]')" = "['failure']" ]
    # no check run of the commit that only sits in the history was asked for
    run grep -c "commits/$SHA_C/check-runs" "$FAKE_GH_LOG"
    [ "$output" = "0" ]
}

@test "unknown: rules that cannot be read make the CI value the unknown word, with the reason" {
    edit_gh 'del d[R+"rules/branches/main"]'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["ci"]["value"]')" = "不明" ]
    [ "$(field 'd["contracts"][0]["ci"]["required_checks"]')" = "不明" ]
    [[ "$(field 'd["contracts"][0]["ci"]["missing"][0]')" == "the rules of branch main cannot be read"* ]]
    # the other values are still there
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    # rules that require no status check are not read as 'nothing to measure'
    edit_gh 'd[R+"rules/branches/main"] = [{"type": "deletion"}]'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field 'd["contracts"][0]["ci"]["value"]')" = "不明" ]
    [[ "$(field 'd["contracts"][0]["ci"]["missing"][0]')" == *"require no status check"* ]]
}

@test "unknown: check runs that cannot be read make that result the unknown word, the rest stays" {
    edit_gh 'del d[R+"commits/'$SHA_A'/check-runs"]'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(ci_field ci check_run '["result"]')" = "不明" ]
    [ "$(ci_field ci check_run '["at"]')" = "不明" ]
    [ "$(ci_field ci check_run '["role"]')" = "不明" ]
    [[ "$(field 'd["contracts"][0]["ci"]["missing"][0]')" == "check runs of aaaa00000000 cannot be read"* ]]
    # the statuses of the same commit are shown, and no check run row is made for a status-only check
    [ "$(ci_field ci status '["result"]')" = "failure" ]
    [ "$(field '[r["check"] for r in d["contracts"][0]["ci"]["value"] if r["source"]=="check_run"]')" = "['ci']" ]
}

@test "unknown: a contract without a pull request has no CI value" {
    measure --ledger "$BASE/ledger.yaml" --json 7
    [ "$(field 'd["contracts"][0]["ci"]["value"]')" = "不明" ]
    [[ "$(field 'd["contracts"][0]["ci"]["missing"][0]')" == "no pull request"* ]]
}

@test "ci: the table shows the rounds with their roles and ids" {
    measure --ledger "$BASE/ledger.yaml" 5
    [ "$status" -eq 0 ]
    [[ "$output" == *"| #6 | aaaa00000000 | ci | ci | success | 2026-01-05T10:41:00+09:00 | 2 | yes | check_run | ci_run-"* ]]
}

@test "hands: the time of an owner message is the time of the message in the inbox, and no hand is a message" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field '[(m["ref"], m["at"]) for m in d["contracts"][0]["owner_messages"]["messages"]]')" \
        = "[('msg_file_both', '2026-01-05T09:55:00+09:00'), ('msg_sendback', '2026-01-05T10:20:00+09:00')]" ]
    [ "$(field 'set(h["source"] for h in d["contracts"][0]["hands"]["hands"])')" = "{'github'}" ]
    # no hand and no message has a null time
    [ "$(field 'sum(1 for h in d["contracts"][0]["hands"]["hands"] + d["contracts"][0]["owner_messages"]["messages"] if h["at"] is None)')" = "0" ]
}

@test "hands: a message entry that carries no time gives the unknown word, not null or empty" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"sendback"},{"id":"m2","contracts":[5],"action":"sendback","at":"2026-01-05T10:20:00+09:00"}]}'
    [ "$status" -eq 0 ]
    [ "$(field '[(h["ref"], h["at"]) for h in d["messages"]]')" = "[('m2', '2026-01-05T10:20:00+09:00'), ('m1', '不明')]" ]
    [ "$(field 'd["hands"]')" = "[]" ]
}

# a second approval of the owner, pressed after the merge of pull request 6 (merged at 02:00:00Z)
late_review() {
    edit_gh 'd[R+"pulls/6/reviews"][0]["id"] = 6290245000; d[R+"pulls/6/reviews"].append({"id": 6290245665, "state": "APPROVED", "user": {"login": "demo-owner"}, "submitted_at": "2026-01-05T02:00:32Z"})'
}

@test "after merge: an approval before the merge is a hand, as before" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field '[h["kind"] for h in d["contracts"][0]["hands"]["hands"]]')" = "['approved', 'approve', 'merge']" ]
    [ "$(field 'd["contracts"][0]["hands"]["after_merge"]')" = "[]" ]
}

@test "after merge: an approval after the merge is not a hand and is listed apart with its time and review id" {
    late_review
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    [ "$(field 'd["contracts"][0]["hands"]["total"]')" = "3" ]
    [ "$(field '[h["kind"] for h in d["contracts"][0]["hands"]["hands"]]')" = "['approved', 'approve', 'merge']" ]
    [ "$(field '[(x["kind"], x["at"], x["ref"], x["review_id"], x["merged_at"]) for x in d["contracts"][0]["hands"]["after_merge"]]')" \
        = "[('approve', '2026-01-05T11:00:32+09:00', 'PR #6', 6290245665, '2026-01-05T11:00:00+09:00')]" ]
    # it carries the id of its GitHub event, the same in every run
    [ "$(field 'd["contracts"][0]["hands"]["after_merge"][0]["id"].startswith("gh_event-")')" = "True" ]
    first="$output"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field 'd["contracts"][0]["hands"]["after_merge"][0]["id"]')" = "$(printf '%s' "$first" | python3 -c 'import json,sys; print(json.load(sys.stdin)["contracts"][0]["hands"]["after_merge"][0]["id"])')" ]
}

@test "after merge: a review that is not an approval is listed apart too, one just at the merge time is a hand" {
    edit_gh 'd[R+"pulls/6/reviews"].append({"id": 31, "state": "COMMENTED", "user": {"login": "demo-owner"}, "submitted_at": "2026-01-05T02:10:00Z"}); d[R+"pulls/6/reviews"].append({"id": 32, "state": "APPROVED", "user": {"login": "demo-owner"}, "submitted_at": "2026-01-05T02:00:00Z"})'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "4" ]
    [ "$(field '[(x["kind"], x["review_id"]) for x in d["contracts"][0]["hands"]["after_merge"]]')" = "[('review', 31)]" ]
}

@test "after merge: a review of a pull request that was not merged is counted as before" {
    edit_gh 'd[R+"pulls/6"]["merged_at"] = None; d[R+"pulls/6"]["merged_by"] = None; d[R+"pulls/6/reviews"].append({"id": 6290245665, "state": "APPROVED", "user": {"login": "demo-owner"}, "submitted_at": "2026-01-05T02:00:32Z"})'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field '[h["kind"] for h in d["contracts"][0]["hands"]["hands"] if h["ref"] == "PR #6"]')" = "['approve', 'approve']" ]
    [ "$(field 'd["contracts"][0]["hands"]["after_merge"]')" = "[]" ]
}

@test "after merge: the rule of --count-hands lists it apart and does not count it" {
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approve","at":"2026-01-05T01:59:40Z","ref":"PR #6"},{"kind":"merge","at":"2026-01-05T02:00:00Z","ref":"PR #6"},{"kind":"approve","at":"2026-01-05T02:00:32Z","ref":"PR #6","after_merge":true,"review_id":7,"merged_at":"2026-01-05T02:00:00Z","id":"gh_event-x"}]}'
    [ "$status" -eq 0 ]
    [ "$(field 'd["total"]')" = "2" ]
    [ "$(field '[h["kind"] for h in d["hands"]]')" = "['approve', 'merge']" ]
    [ "$(field '[(x["kind"], x["review_id"], x["event_ids"]) for x in d["after_merge"]]')" = "[('approve', 7, ['gh_event-x'])]" ]
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"merge","at":"2026-01-05T02:00:00Z","after_merge":true}]}'
    [ "$status" -eq 1 ]
}

@test "after merge: a review after the merge that a record names is excluded as AI, not listed apart; the table shows the line otherwise" {
    late_review
    ops "$(op op_late pr_approval 6 2026-01-05T11:00:40+09:00 | sed "s/}\$/, review_id: '6290245665'}/")"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field '[x["operation_id"] for x in d["contracts"][0]["hands"]["excluded_as_ai"]]')" = "['op_late']" ]
    [ "$(field 'd["contracts"][0]["hands"]["after_merge"]')" = "[]" ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    measure --ledger "$BASE/ledger.yaml" 5
    [ "$status" -eq 0 ]
    [[ "$output" == *"- after the merge, not a hand: approve 2026-01-05T11:00:32+09:00 PR #6 (gh_event-"*"review 6290245665, merged 2026-01-05T11:00:00+09:00)"* ]]
}

@test "ids: each AI review round, CI round, hand and owner message has one, in the form the document gives" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    run python3 - "$output" <<'PY'
import json, re, sys
c = json.loads(sys.argv[1])["contracts"][0]
rows = {"ai_review": c["reviews"]["value"], "ci_run": c["ci"]["value"], "hand": c["hands"]["hands"],
        "owner_message": c["owner_messages"]["messages"]}
seen = []
for kind, items in rows.items():
    assert items, kind
    for item in items:
        assert re.fullmatch(kind + "-[0-9a-f]{16}", item["id"]), item["id"]
        seen.append(item["id"])
for hand in c["hands"]["hands"]:
    for event in hand.get("event_ids", []):
        assert re.fullmatch("gh_event-[0-9a-f]{16}", event), event
        seen.append(event)
assert len(seen) == len(set(seen)), seen
PY
    [ "$status" -eq 0 ]
}

@test "ids: the id is the hash the document gives of the values that name the event" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(ci_field ci check_run '["id"]')" = "$(expected_id ci_run 5 6 "$SHA_A" ci check_run)" ]
    [ "$(ci_field ci status '["id"]')" = "$(expected_id ci_run 5 6 "$SHA_A" ci status)" ]
    # a round that reached GitHub is named by its status, the others by the result file
    [ "$(field '[r["id"] for r in d["contracts"][0]["reviews"]["value"] if r["outcome"]=="posted"][0]')" \
        = "$(expected_id ai_review 5 6 status "$SHA_A" 2026-01-05T10:30:00+09:00)" ]
    [ "$(field '[h["id"] for h in d["contracts"][0]["owner_messages"]["messages"] if h["ref"]=="msg_sendback"][0]')" \
        = "$(expected_id owner_message 5 sendback 2026-01-05T10:20:00+09:00 msg_sendback)" ]
    [ "$(field '[h["event_ids"][0] for h in d["contracts"][0]["hands"]["hands"] if h["kind"]=="approved"][0]')" \
        = "$(expected_id gh_event 5 approved 2026-01-05T10:05:00+09:00 'issue #5 label')" ]
    : > "$BASE/root/logs/review/demo-pr6-r1-20260105T100000.jsonl"
    cat > "$BASE/root/queue/reports/review_demo_pr6_r1.yaml" <<'EOF'
{round: 1, outcome: not_posted, verdict: null, head_sha: aaaa000000000000000000000000000000000001,
 started_at: '2026-01-05T10:00:00+09:00', finished_at: '2026-01-05T10:01:00+09:00'}
EOF
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field '[r["id"] for r in d["contracts"][0]["reviews"]["value"] if r["outcome"]=="not_posted"][0]')" \
        = "$(expected_id ai_review 5 6 result 1 2026-01-05T10:00:00+09:00)" ]
}

@test "ids: a second run gives the same ids, whatever the time of the run or the order GitHub lists" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    local first="$output"
    NOW="2026-02-01T00:00:00+09:00"
    edit_gh 'for key, value in d.items():
    if isinstance(value, list):
        value.reverse()'
    measure --ledger "$BASE/ledger.yaml" --json 5
    run python3 - "$first" "$output" <<'PY'
import json, sys
def ids(text):
    c = json.loads(text)["contracts"][0]
    out = [x["id"] for x in c["reviews"]["value"] + c["ci"]["value"] + c["hands"]["hands"] + c["owner_messages"]["messages"]]
    out += [e for h in c["hands"]["hands"] for e in h.get("event_ids", [])]
    return sorted(out)
a, b = ids(sys.argv[1]), ids(sys.argv[2])
assert a and a == b, (a, b)
PY
    [ "$status" -eq 0 ]
}

@test "ids: two events that give the same values still get two ids, the same in every run" {
    edit_gh 'd[R+"activity"] += [
      {"activity_type": "push", "ref": "refs/heads/ctr-5-add-list", "actor": {"login": "demo-owner"}, "timestamp": "2026-01-05T01:20:00Z", "before": "0000000000000000000000000000000000000000", "after": "'$SHA_A'"},
      {"activity_type": "push", "ref": "refs/heads/ctr-5-add-list", "actor": {"login": "demo-owner"}, "timestamp": "2026-01-05T01:20:00Z", "before": "0000000000000000000000000000000000000000", "after": "'$SHA_A'"}]'
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    local first="$output"
    [ "$(field 'len([h for h in d["contracts"][0]["hands"]["hands"] if h["kind"]=="push"])')" = "2" ]
    [ "$(field 'len({h["id"] for h in d["contracts"][0]["hands"]["hands"]})')" = "$(field 'len(d["contracts"][0]["hands"]["hands"])')" ]
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$output" = "$first" ]
}

@test "ids: the whole JSON of two runs at the same time is the same" {
    measure --ledger "$BASE/ledger.yaml" --json 5 7
    local first="$output"
    measure --ledger "$BASE/ledger.yaml" --json 5 7
    [ "$output" = "$first" ]
}

# ------------------------------------------- the AI operations file (what the assistant did)

# ops <record lines>: an AI operations file with the records (flow mappings, one per line)
ops() {
    printf '# header comment\noperations:\n%s\n' "$1" > "$BASE/ops.yaml"
}

# op <id> <kind> <ref> <time>: one record line as it should be written
op() {
    printf "  - {id: %s, at: '%s', actor: claude_screen, repo: example-owner/demo-app, kind: %s, ref: %s, basis: msg_x}" \
        "$1" "$4" "$2" "$3"
}

# with_ops <args>...: measure contract 5 with the operations file of the test
with_ops() {
    measure --ledger "$BASE/ledger.yaml" --ai-operations "$BASE/ops.yaml" --json "$@"
}

@test "operations: each record is matched with one event of the owner, the matched events are not hands" {
    ops "$(op op1 approved_label 5 2026-01-05T10:06:00+09:00)
$(op op2 pr_approval 6 2026-01-05T10:59:50+09:00)
$(op op3 merge 6 2026-01-05T11:00:10+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    # every operation on GitHub is marked as the assistant's: no hand is left
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "0" ]
    # the two messages of the owner are not hands and stay in their own block
    [ "$(field 'd["contracts"][0]["owner_messages"]["value"]')" = "2" ]
    [ "$(field '[(x["operation_id"], x["kind"], x["at"], x["ref"], x["basis"]) for x in d["contracts"][0]["hands"]["excluded_as_ai"]]')" \
        = "[('op1', 'approved', '2026-01-05T10:05:00+09:00', 'issue #5 label', 'msg_x'), ('op2', 'approve', '2026-01-05T10:59:40+09:00', 'PR #6', 'msg_x'), ('op3', 'merge', '2026-01-05T11:00:00+09:00', 'PR #6', 'msg_x')]" ]
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"][0]["id"]')" \
        = "$(expected_id gh_event 5 approved 2026-01-05T10:05:00+09:00 'issue #5 label')" ]
    [ "$(field 'd["ai_operations"]["records"], d["ai_operations"]["matched"], d["ai_operations"]["not_of_measured_contracts"], d["ai_operations"]["present"]')" \
        = "3 3 0 True" ]
}

@test "operations: an event of the owner with no record stays a hand, one without a record next to marked ones too" {
    # only the approval is a record: the label and the merge are the owner's
    ops "$(op op2 pr_approval 6 2026-01-05T10:59:50+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "2" ]
    [ "$(field '[h["kind"] for h in d["contracts"][0]["hands"]["hands"] if h["source"]=="github"]')" = "['approved', 'merge']" ]
    [ "$(field '[x["kind"] for x in d["contracts"][0]["hands"]["excluded_as_ai"]]')" = "['approve']" ]
    # no records at all: the 3 operations on GitHub
    ops ""
    with_ops 5
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"]')" = "[]" ]
}

@test "operations: the hands that are left keep their ids" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    local before
    before="$(field 'sorted(h["id"] for h in d["contracts"][0]["hands"]["hands"] if h["kind"]!="approved")')"
    ops "$(op op1 approved_label 5 2026-01-05T10:05:00+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'sorted(h["id"] for h in d["contracts"][0]["hands"]["hands"])')" = "$before" ]
}

@test "operations: no file, an empty file and an empty list are 'no records' and say so" {
    rm -f "$BASE/ops.yaml"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    [ "$(field 'd["ai_operations"]')" \
        = "{'path': '$BASE/ops.yaml', 'present': False, 'records': 0, 'matched': 0, 'not_of_measured_contracts': 0}" ]
    printf '# header only\noperations:\n' > "$BASE/ops.yaml"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["ai_operations"]["present"], d["ai_operations"]["records"]')" = "True 0" ]
    printf 'operations: []\n' > "$BASE/ops.yaml"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["ai_operations"]["present"], d["ai_operations"]["records"]')" = "True 0" ]
    : > "$BASE/ops.yaml"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["ai_operations"]["records"]')" = "0" ]
}

@test "operations: the default file is queue/metrics/ai_operations.yaml under the root, shown as that path" {
    mkdir -p "$BASE/root/queue/metrics"
    printf 'operations:\n' > "$BASE/root/queue/metrics/ai_operations.yaml"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["ai_operations"]["path"], d["ai_operations"]["present"]')" = "queue/metrics/ai_operations.yaml True" ]
    printf 'operations:\n%s\n' "$(op op1 approved_label 5 2026-01-05T10:05:00+09:00)" > "$BASE/root/queue/metrics/ai_operations.yaml"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field 'len(d["contracts"][0]["hands"]["excluded_as_ai"])')" = "1" ]
}

@test "operations: a record in the block style of the file's description is read" {
    cat > "$BASE/ops.yaml" <<'EOF'
# AI operations (header comment)
operations:
  - id: op_block
    at: 2026-01-05T10:06:00+09:00
    actor: claude_screen
    repo: example-owner/demo-app
    kind: approved_label
    ref: 5
    basis: lr_20260105_100000_0001
EOF
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field '[(x["operation_id"], x["operation_at"], x["basis"]) for x in d["contracts"][0]["hands"]["excluded_as_ai"]]')" \
        = "[('op_block', '2026-01-05T10:06:00+09:00', 'lr_20260105_100000_0001')]" ]
}

@test "operations: a record that matches no event stops the run with its id and the reason" {
    ops "$(op op_late merge 6 2026-01-05T15:00:00+09:00)"
    with_ops 5
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == "ERROR: stage7-metrics: AI operation op_late: no event of the owner's account on GitHub matches it"* ]]
    # the right kind but for another number, and a kind that has no event
    ops "$(op op_ref pr_approval 5 2026-01-05T10:59:50+09:00)"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation op_ref: no event"* ]]
    ops "$(op op_push push 6 2026-01-05T10:10:00+09:00)"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation op_push: no event"* ]]
}

@test "operations: ten minutes apart still match, one second more does not" {
    ops "$(op op1 approved_label 5 2026-01-05T10:15:00+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    ops "$(op op1 approved_label 5 2026-01-05T10:15:01+09:00)"
    with_ops 5
    [ "$status" -eq 1 ]
    ops "$(op op1 approved_label 5 2026-01-05T09:55:00+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    ops "$(op op1 approved_label 5 2026-01-05T09:54:59+09:00)"
    with_ops 5
    [ "$status" -eq 1 ]
}

@test "operations: a record that fits two events stops, a review id or a merge sha tells them apart" {
    edit_gh 'd[R+"pulls/6/reviews"] = [
      {"id": 11, "state": "APPROVED", "user": {"login": "demo-owner"}, "submitted_at": "2026-01-05T01:59:40Z"},
      {"id": 12, "state": "APPROVED", "user": {"login": "demo-owner"}, "submitted_at": "2026-01-05T01:59:50Z"}]
d[R+"pulls/6"]["merge_commit_sha"] = "abcdef0123456789abcdef0123456789abcdef01"'
    ops "$(op op2 pr_approval 6 2026-01-05T10:59:45+09:00)"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == "ERROR: stage7-metrics: AI operation op2: 2 events of the owner's account match it"* ]]
    ops "$(op op2 pr_approval 6 2026-01-05T10:59:45+09:00 | sed 's/}$/, review_id: 12}/')"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"][0]["at"]')" = "2026-01-05T10:59:50+09:00" ]
    # the review id written in quotes is the same number; a text that is no number is refused
    ops "$(op op2 pr_approval 6 2026-01-05T10:59:45+09:00 | sed "s/}\$/, review_id: '12'}/")"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"][0]["at"]')" = "2026-01-05T10:59:50+09:00" ]
    ops "$(op op2 pr_approval 6 2026-01-05T10:59:45+09:00 | sed "s/}\$/, review_id: 'abc'}/")"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation op2: the review_id is not a review number"* ]]
    # a merge sha (any prefix of 7 or more digits) that is not the merge's matches nothing
    ops "$(op op3 merge 6 2026-01-05T11:00:00+09:00 | sed 's/}$/, merge_sha: abcdef0}/')"
    with_ops 5
    [ "$status" -eq 0 ]
    ops "$(op op3 merge 6 2026-01-05T11:00:00+09:00 | sed "s/}\$/, merge_sha: '1234567'}/")"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation op3: no event"* ]]
    # a sha of digits only, not in quotes, is a number for YAML: refused, not guessed
    ops "$(op op3 merge 6 2026-01-05T11:00:00+09:00 | sed 's/}$/, merge_sha: 1234567}/')"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation op3: the merge_sha is not a text of 7 to 64 hex digits"* ]]
}

@test "operations: two records for one event stop the run" {
    ops "$(op op1 approved_label 5 2026-01-05T10:04:00+09:00)
$(op op2 approved_label 5 2026-01-05T10:06:00+09:00)"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation op2: the event gh_event-"*"is also the one of AI operation op1"* ]]
}

# blk: one record in the block style, one key per line (a line is easy to drop or change)
blk() {
    printf '  -\n    id: op1\n    at: 2026-01-05T10:06:00+09:00\n    actor: claude_screen\n    repo: example-owner/demo-app\n    kind: approved_label\n    ref: 5\n    basis: msg_x'
}

@test "operations: a record that is not written as the document says stops the run, each way" {
    printf 'operations:\n%s\n' "$(blk)" > "$BASE/ops.yaml"
    with_ops 5
    [ "$status" -eq 0 ]
    # a missing field (each of the seven)
    local field
    for field in id at actor repo kind ref basis; do
        printf 'operations:\n%s\n' "$(blk | sed "/^    $field:/d")" > "$BASE/ops.yaml"
        with_ops 5
        [ "$status" -eq 1 ] || { echo "field $field: status $status"; return 1; }
        [ -z "$output" ]
        [[ "$stderr" == "ERROR: stage7-metrics: AI operation "*"the field '$field' is missing"* ]] || { echo "field $field: $stderr"; return 1; }
    done
    # an unknown kind, another actor, a time without an offset (quoted and not), not a time, a ref that is not a number
    local -a bad=(
        "s/kind: approved_label/kind: label/|the kind is not one of"
        "s/actor: claude_screen/actor: owner/|the actor is not 'claude_screen'"
        "s/\\+09:00//|has no time zone offset"
        "s/at: .*/at: '2026-01-05T10:06:00'/|has no time zone offset"
        "s/at: .*/at: yesterday/|is not an ISO 8601 time"
        "s/at: .*/at: 2026-01-05/|is not an ISO 8601 time"
        "s/ref: 5/ref: '5'/|the ref is not an issue or pull request number"
        "s/ref: 5/ref: 0/|the ref is not an issue or pull request number"
        "s#example-owner/demo-app#demo-app#|the repo is not written owner/name"
    )
    local one
    for one in "${bad[@]}"; do
        printf 'operations:\n%s\n' "$(blk | sed -E "${one%%|*}")" > "$BASE/ops.yaml"
        with_ops 5
        [ "$status" -eq 1 ] || { echo "$one: status $status"; return 1; }
        [[ "$stderr" == *"AI operation op1: "*"${one#*|}"* ]] || { echo "$one: $stderr"; return 1; }
    done
}

@test "operations: a repeated id, a record that is no mapping and a wrong shape of the file stop the run" {
    ops "$(op dup approved_label 5 2026-01-05T10:06:00+09:00)
$(op dup approved_label 5 2026-01-05T10:07:00+09:00)"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation dup: the id is used twice"* ]]
    ops "  - just text"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation #1 (it has no usable id): is not a mapping"* ]]
    printf 'operations: nope\n' > "$BASE/ops.yaml"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"'operations' in the AI operations file is not a list"* ]]
    printf 'operations: []\nother: 1\n' > "$BASE/ops.yaml"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"must hold only the key 'operations'"* ]]
    printf 'operations: [\n' > "$BASE/ops.yaml"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"cannot read the AI operations file"* ]]
}

@test "operations: a malformed record stops the run even when it is for a contract that is not measured" {
    ops "$(op bad approved_label 7 2026-01-05T10:06:00 )"
    with_ops 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"AI operation bad: "* ]]
}

@test "operations: a well-written record of another contract or repository is not used, only counted" {
    ops "$(op op_other merge 99 2026-01-05T11:00:00+09:00)
$(op op_repo merge 6 2026-01-05T11:00:00+09:00 | sed 's#example-owner/demo-app#example-owner/other-app#')
$(op op1 approved_label 5 2026-01-05T10:06:00+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["ai_operations"]["records"], d["ai_operations"]["matched"], d["ai_operations"]["not_of_measured_contracts"]')" = "3 1 2" ]
    [ "$(field '[x["operation_id"] for x in d["contracts"][0]["hands"]["excluded_as_ai"]]')" = "['op1']" ]
}

@test "operations: a close of the issue that did not come with a merge, and a push of the owner, are matched too" {
    edit_gh 'd[R+"issues/5/events"][1]["created_at"] = "2026-01-05T05:00:00Z"
d[R+"activity"].append({"activity_type": "push", "ref": "refs/heads/ctr-5-add-list", "actor": {"login": "demo-owner"}, "timestamp": "2026-01-05T01:20:00Z", "before": "0000000000000000000000000000000000000000", "after": "'$SHA_A'"})'
    ops "$(op op_close close 5 2026-01-05T14:00:00+09:00)
$(op op_push push 6 2026-01-05T10:20:00+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field '[(x["operation_id"], x["kind"], x["ref"]) for x in d["contracts"][0]["hands"]["excluded_as_ai"]]')" \
        = "[('op_close', 'close', 'issue #5 closed'), ('op_push', 'push', 'push ctr-5-add-list')]" ]
    # the issue number names the same push
    ops "$(op op_push push 5 2026-01-05T10:20:00+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field 'len(d["contracts"][0]["hands"]["excluded_as_ai"])')" = "1" ]
}

@test "operations: a review that is not an approval is matched with kind review" {
    edit_gh 'd[R+"pulls/6/reviews"].append({"id": 13, "state": "CHANGES_REQUESTED", "user": {"login": "demo-owner"}, "submitted_at": "2026-01-05T01:40:00Z"})'
    ops "$(op op_review review 6 2026-01-05T10:41:00+09:00)"
    with_ops 5
    [ "$status" -eq 0 ]
    [ "$(field '[(x["operation_id"], x["kind"]) for x in d["contracts"][0]["hands"]["excluded_as_ai"]]')" = "[('op_review', 'review')]" ]
}

@test "operations: the table says how many records were read and lists what was excluded" {
    ops "$(op op1 approved_label 5 2026-01-05T10:06:00+09:00)"
    measure --ledger "$BASE/ledger.yaml" --ai-operations "$BASE/ops.yaml" 5
    [ "$status" -eq 0 ]
    [[ "$output" == *"AI operations: 1 records, 1 matched"* ]]
    [[ "$output" == *"- excluded as done by the AI on the owner's account: approved 2026-01-05T10:05:00+09:00 issue #5 label (gh_event-"*", record op1, basis msg_x)"* ]]
    rm -f "$BASE/ops.yaml"
    measure --ledger "$BASE/ledger.yaml" --ai-operations "$BASE/ops.yaml" 5
    [[ "$output" == *"AI operations: no file"* ]]
}

@test "operations: the ledger has no list for marking events any more, and the file is not written by the tool" {
    cp "$BASE/ledger.yaml" "$BASE/ledger_old.yaml"
    printf 'ai_on_owner_account:\n- {ref: gh_event-0000000000000000, contract: 5}\n' >> "$BASE/ledger_old.yaml"
    measure --ledger "$BASE/ledger_old.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"]')" = "[]" ]
    ops "$(op op1 approved_label 5 2026-01-05T10:06:00+09:00)"
    local before
    before="$(cksum < "$BASE/ops.yaml")"
    with_ops 5
    [ "$(cksum < "$BASE/ops.yaml")" = "$before" ]
}

# ------------------------------------- version 3: merge method, reverts and later fixes

# dark_ledger <version> <entry line>...: the ledger of the automatic merges, at the default place
dark_ledger() {
    local version="$1"
    shift
    mkdir -p "$BASE/root/mandate"
    { printf 'version: %s\nentries:\n' "$version"; printf '%s\n' "$@"; } > "$BASE/root/mandate/dark_ledger.yaml"
}

# dark_entry <pr>: one record of the ledger as dark-merge writes it
dark_entry() {
    printf -- "- {n: %s, project: demo, pr: %s, issue: 5, merge_sha: abc, merged_at: '2026-01-05T02:00:00Z'}" "$1" "$1"
}

# first merged pull request of contract 5: a field of it
mp() {
    field "d['contracts'][0]['merged_pulls'][0]$1"
}

# an issue (a contract) for the list of issues: issues_add <number> <title> <time> <yaml block text or '-' for none>
ISSUE_PY='
def add_issue(d, number, title, created, block, label="contract"):
    body = "## Summary\n\ntext\n" + ("" if block is None else "\n```yaml\n" + block + "\n```\n")
    d[R + "issues"].append({"number": number, "title": title, "created_at": created,
                            "labels": [{"name": label}], "body": body})
'

@test "merge method: the owner is human, the App with a record in the ledger is auto, the rest is unknown" {
    # the fixture: merged by the owner, no ledger file
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["merge_method"]')" = "{'value': 'human'}" ]
    [ "$(mp '["merged_by"]')" = "demo-owner" ]
    [ "$(field 'd["dark_ledger"]["present"]')" = "False" ]
    # the App, and the ledger holds the pull request
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "demo-factory-bot[bot]"'
    dark_ledger 1 "$(dark_entry 6)"
    measure --json 5
    [ "$(mp '["merge_method"]')" = "{'value': 'auto'}" ]
    [ "$(field 'd["dark_ledger"]["readable"], d["dark_ledger"]["records"], d["dark_ledger"]["version"]')" = "True 1 1" ]
    # the App, and the ledger does not hold it: unknown, with the reason
    dark_ledger 2 "$(dark_entry 99)"
    measure --json 5
    [ "$(mp '["merge_method"]["value"]')" = "不明" ]
    [[ "$(mp '["merge_method"]["why"]')" == *"has no record of it"* ]]
    # merged by someone else, and with no merged_by
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "someone-else"'
    dark_ledger 2 "$(dark_entry 6)"
    measure --json 5
    [ "$(mp '["merge_method"]["value"]')" = "不明" ]
    [[ "$(mp '["merge_method"]["why"]')" == *"neither the owner nor the App"* ]]
    edit_gh 'd[R+"pulls/6"]["merged_by"] = None'
    measure --json 5
    [ "$(mp '["merge_method"]["value"]')" = "不明" ]
    [ "$(mp '["merged_by"]')" = "不明" ]
    [[ "$(mp '["merge_method"]["why"]')" == *"no merged_by"* ]]
}

@test "merge method: a merge by the owner is human even when the ledger holds it, and the ledger is not needed" {
    dark_ledger 2 "$(dark_entry 6)"
    measure --json 5
    [ "$(mp '["merge_method"]["value"]')" = "human" ]
    printf 'not: [a, ledger\n' > "$BASE/root/mandate/dark_ledger.yaml"
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["merge_method"]["value"]')" = "human" ]
}

@test "merge method: a merge by the App with a ledger that cannot be read is unknown with the reason, never auto" {
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "demo-factory-bot[bot]"'
    local bad
    mkdir -p "$BASE/root/mandate"
    for bad in 'not: [a, ledger' 'version: 3
entries: []' 'version: 2
entries:
- {project: demo, pr: six}' 'entries: []'; do
        printf '%s\n' "$bad" > "$BASE/root/mandate/dark_ledger.yaml"
        measure --json 5
        [ "$status" -eq 0 ] || { echo "$bad"; return 1; }
        [ "$(mp '["merge_method"]["value"]')" = "不明" ] || { echo "$bad"; return 1; }
        [[ "$(mp '["merge_method"]["why"]')" == *"the ledger cannot be read"* ]] || { echo "$bad"; return 1; }
        [ "$(field 'd["dark_ledger"]["readable"]')" = "False" ]
    done
    rm -f "$BASE/root/mandate/dark_ledger.yaml"
    measure --json 5
    [ "$(mp '["merge_method"]["value"]')" = "不明" ]
    [[ "$(mp '["merge_method"]["why"]')" == *"does not exist"* ]]
    # two records of one pull request cannot be told apart
    dark_ledger 2 "$(dark_entry 6)" "$(dark_entry 6)"
    measure --json 5
    [ "$(mp '["merge_method"]["value"]')" = "不明" ]
    [[ "$(mp '["merge_method"]["why"]')" == *"2 records"* ]]
}

@test "merge method: without an app_login in the registry a merge by an account that is not the owner is unknown" {
    sed -i '/app_login/d' "$BASE/projects.yaml"
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "demo-factory-bot[bot]"'
    dark_ledger 2 "$(dark_entry 6)"
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["merge_method"]["value"]')" = "不明" ]
    [[ "$(mp '["merge_method"]["why"]')" == *"no app_login"* ]]
}

@test "dark ledger: --dark-ledger names another file, the default is mandate/dark_ledger.yaml under the root, and nothing is written" {
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "demo-factory-bot[bot]"'
    printf 'version: 2\nentries:\n%s\n' "$(dark_entry 6)" > "$BASE/other_ledger.yaml"
    local before
    before="$(cksum < "$BASE/other_ledger.yaml")"
    measure --dark-ledger "$BASE/other_ledger.yaml" --json 5
    [ "$(mp '["merge_method"]["value"]')" = "auto" ]
    [ "$(field 'd["dark_ledger"]["path"]')" = "$BASE/other_ledger.yaml" ]
    [ "$(cksum < "$BASE/other_ledger.yaml")" = "$before" ]
    measure --json 5
    [ "$(field 'd["dark_ledger"]["path"]')" = "mandate/dark_ledger.yaml" ]
    [ "$(mp '["merge_method"]["value"]')" = "不明" ]
}

@test "reverts: a revert contract names the pull request in fixes_pr, with the time its issue was filed" {
    edit_gh "$ISSUE_PY"'
add_issue(d, 20, "Contract: revert the change of pull request #6 (contract #5)", "2026-01-09T03:00:00Z", "id: ctr_20\nfixes_pr: [6]")'
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["reverts"]["value"]')" = "[{'kind': 'revert_contract', 'target_pr': 6, 'issue': 20, 'at': '2026-01-09T12:00:00+09:00'}]" ]
    [ "$(mp '["fixes"]["value"]')" = "[]" ]
    [ "$(mp '["reverts"]["missing"]')" = "[]" ]
}

@test "reverts: a pull request from the Revert button of GitHub is found by its body, with its created and merged times" {
    edit_gh 'd[R+"pulls"].append({"number": 30, "head": {"ref": "revert-6-add-list", "repo": {"full_name": "example-owner/demo-app"}}, "body": "Reverts example-owner/demo-app#6", "created_at": "2026-01-10T00:00:00Z", "merged_at": "2026-01-10T01:30:00Z"})
d[R+"pulls"].append({"number": 31, "head": {"ref": "revert-x", "repo": {"full_name": "example-owner/demo-app"}}, "body": "Reverts Example-Owner/Demo-App#6\n", "created_at": "2026-01-11T00:00:00Z", "merged_at": None})'
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["reverts"]["value"]')" = "[{'kind': 'revert_pr', 'target_pr': 6, 'pr': 30, 'at': '2026-01-10T09:00:00+09:00', 'merged_at': '2026-01-10T10:30:00+09:00'}, {'kind': 'revert_pr', 'target_pr': 6, 'pr': 31, 'at': '2026-01-11T09:00:00+09:00', 'merged_at': None}]" ]
}

@test "reverts: a body that names another pull request, another repository or no revert is not a revert of this one" {
    edit_gh 'd[R+"pulls"].append({"number": 30, "head": {"ref": "a", "repo": {"full_name": "example-owner/demo-app"}}, "body": "Reverts example-owner/demo-app#66", "created_at": "2026-01-10T00:00:00Z"})
d[R+"pulls"].append({"number": 31, "head": {"ref": "b", "repo": {"full_name": "example-owner/demo-app"}}, "body": "Reverts example-owner/other-app#6", "created_at": "2026-01-10T00:00:00Z"})
d[R+"pulls"].append({"number": 32, "head": {"ref": "c", "repo": {"full_name": "example-owner/demo-app"}}, "body": "Closes #6, and not Reverts example-owner/demo-app#6x", "created_at": "2026-01-10T00:00:00Z"})
d[R+"pulls"].append({"number": 33, "head": {"ref": "d", "repo": {"full_name": "example-owner/demo-app"}}, "body": None, "created_at": "2026-01-10T00:00:00Z"})'
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["reverts"]["value"]')" = "[]" ]
}

@test "reverts: neither a revert contract nor a Revert pull request is an empty list, not the unknown word" {
    measure --json 5
    [ "$(mp '["reverts"]["value"]')" = "[]" ]
    [ "$(mp '["reverts"]["found"]')" = "[]" ]
    [ "$(mp '["fixes"]["value"]')" = "[]" ]
    [ "$(mp '["fixes"]["unreadable_contracts"]')" = "[]" ]
}

@test "reverts: the pull request of a revert contract that is counted is not counted again as a Revert pull request" {
    edit_gh "$ISSUE_PY"'
add_issue(d, 20, "Contract: revert the change of pull request #6 (contract #5)", "2026-01-09T03:00:00Z", "id: ctr_20\nfixes_pr: [6]")
d[R+"pulls"].append({"number": 40, "head": {"ref": "ctr-20-revert-list", "repo": {"full_name": "example-owner/demo-app"}}, "body": "Closes #20\nReverts example-owner/demo-app#6", "created_at": "2026-01-09T04:00:00Z", "merged_at": "2026-01-09T05:00:00Z"})'
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["reverts"]["value"]')" = "[{'kind': 'revert_contract', 'target_pr': 6, 'issue': 20, 'at': '2026-01-09T12:00:00+09:00'}]" ]
}

@test "fixes: a contract that points at the pull request in fixes_pr is listed with the pull request and the time of its issue" {
    edit_gh "$ISSUE_PY"'
add_issue(d, 21, "Contract: fix the list", "2026-01-08T03:00:00Z", "id: ctr_21\nfixes_pr: [6]")
add_issue(d, 22, "Contract: fix two things", "2026-01-07T03:00:00Z", "id: ctr_22\nfixes_pr: [6, 9, 6]")
add_issue(d, 23, "Contract: fix another", "2026-01-08T03:00:00Z", "id: ctr_23\nfixes_pr: [9]")'
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["fixes"]["value"]')" = "[{'issue': 22, 'pr': 6, 'fixes_pr': [6, 9], 'at': '2026-01-07T12:00:00+09:00'}, {'issue': 21, 'pr': 6, 'fixes_pr': [6], 'at': '2026-01-08T12:00:00+09:00'}]" ]
    [ "$(mp '["reverts"]["value"]')" = "[]" ]
}

@test "fixes: no window of time is applied, a fix filed a year later is listed with its time" {
    edit_gh "$ISSUE_PY"'
add_issue(d, 21, "Contract: fix the list", "2027-02-01T03:00:00Z", "id: ctr_21\nfixes_pr: [6]")'
    measure --json 5
    [ "$(mp '["fixes"]["found"][0]["at"]')" = "2027-02-01T12:00:00+09:00" ]
}

@test "unknown: a later contract that has no fixes_pr makes the fixes and reverts unknown, never an empty list" {
    edit_gh "$ISSUE_PY"'
add_issue(d, 24, "Contract: an old one", "2026-01-08T03:00:00Z", "id: ctr_24\nproduct: demo")'
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["fixes"]["value"]')" = "不明" ]
    [ "$(mp '["reverts"]["value"]')" = "不明" ]
    [ "$(mp '["fixes"]["found"]')" = "[]" ]
    [ "$(mp '["fixes"]["unreadable_contracts"]')" = "[24]" ]
    [[ "$(mp '["fixes"]["missing"][0]')" == *"no readable fixes_pr"*"#24"* ]]
    [ "$(field 'd["later_records"]["contracts_without_fixes_pr"]')" = "[24]" ]
}

@test "unknown: a contract older than the merge that has no fixes_pr cannot point at the pull request" {
    edit_gh "$ISSUE_PY"'
add_issue(d, 24, "Contract: an old one", "2026-01-01T03:00:00Z", "id: ctr_24\nproduct: demo")'
    measure --json 5
    [ "$(mp '["fixes"]["value"]')" = "[]" ]
    # it is still named as a contract without the field in the head of the output
    [ "$(field 'd["later_records"]["contracts_without_fixes_pr"]')" = "[24]" ]
}

@test "unknown: a fixes_pr that is not a list of positive integers, a body with no or two yaml blocks, and no body are unknown" {
    local n=24 block
    for block in 'fixes_pr: 6' 'fixes_pr: ["6"]' 'fixes_pr: [0]' 'fixes_pr: [true]' 'fixes_pr: [-1]' 'fixes_pr: [6.5]' 'fixes_pr:' '- fixes_pr' ': ['; do
        edit_gh "$ISSUE_PY"'
add_issue(d, 24, "Contract: odd", "2026-01-08T03:00:00Z", '"$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$block")"')'
        measure --json 5
        [ "$status" -eq 0 ] || { echo "$block"; return 1; }
        [ "$(mp '["fixes"]["value"]')" = "不明" ] || { echo "$block: $output"; return 1; }
        [ "$(mp '["fixes"]["unreadable_contracts"]')" = "[24]" ] || { echo "$block"; return 1; }
    done
    edit_gh "$ISSUE_PY"'
add_issue(d, 24, "Contract: no block", "2026-01-08T03:00:00Z", None)'
    measure --json 5
    [ "$(mp '["fixes"]["unreadable_contracts"]')" = "[24]" ]
    edit_gh "$ISSUE_PY"'
add_issue(d, 24, "Contract: two blocks", "2026-01-08T03:00:00Z", "fixes_pr: [6]\n```\n\n```yaml\nfixes_pr: [6]")'
    measure --json 5
    [ "$(mp '["fixes"]["value"]')" = "不明" ]
    edit_gh 'd[R+"issues"].append({"number": 24, "title": "Contract: no body", "created_at": "2026-01-08T03:00:00Z", "labels": [{"name": "contract"}], "body": None})'
    measure --json 5
    [ "$(mp '["fixes"]["unreadable_contracts"]')" = "[24]" ]
}

@test "unknown: a revert contract that names no pull request is a contract with no readable target" {
    edit_gh "$ISSUE_PY"'
add_issue(d, 20, "Contract: revert the change of pull request #6 (contract #5)", "2026-01-09T03:00:00Z", "id: ctr_20\nfixes_pr: []")'
    measure --json 5
    [ "$(mp '["reverts"]["value"]')" = "不明" ]
    [ "$(mp '["reverts"]["found"]')" = "[]" ]
    [ "$(mp '["fixes"]["unreadable_contracts"]')" = "[20]" ]
}

@test "unknown: what was found is kept when another contract cannot be read, and a pull request is not an issue" {
    edit_gh "$ISSUE_PY"'
add_issue(d, 21, "Contract: fix the list", "2026-01-08T03:00:00Z", "fixes_pr: [6]")
add_issue(d, 24, "Contract: an old one", "2026-01-08T03:00:00Z", "id: ctr_24")
d[R+"issues"].append({"number": 50, "title": "a pull request", "created_at": "2026-01-08T03:00:00Z", "pull_request": {}, "labels": [{"name": "contract"}], "body": "no block"})'
    measure --json 5
    [ "$(mp '["fixes"]["value"][0]["issue"]')" = "21" ]
    [ "$(mp '["fixes"]["unreadable_contracts"]')" = "[24]" ]
    [ "$(field 'd["later_records"]["contract_issues"]')" = "4" ]
}

@test "unknown: contract issues that cannot be read make the fixes unknown and keep the Revert pull requests that were seen" {
    edit_gh 'del d[R+"issues"]
d[R+"pulls"].append({"number": 30, "head": {"ref": "x", "repo": {"full_name": "example-owner/demo-app"}}, "body": "Reverts example-owner/demo-app#6", "created_at": "2026-01-10T00:00:00Z", "merged_at": None})'
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["later_records"]["read"]')" = "False" ]
    [ "$(field 'd["later_records"]["contract_issues"]')" = "不明" ]
    [ "$(mp '["fixes"]["value"]')" = "不明" ]
    [[ "$(mp '["fixes"]["missing"][0]')" == "the contract issues cannot be read: GET issues?state=all&labels=contract"* ]]
    [ "$(mp '["reverts"]["value"][0]["pr"]')" = "30" ]
    # the rest of the measurement is there
    [ "$(field 'd["contracts"][0]["duration"]["state"]')" = "merged" ]
}

@test "merged pulls: a contract that is not merged has none, and a pull request that is not merged has no row" {
    measure --json 7
    [ "$(field 'd["contracts"][0]["merged_pulls"]')" = "[]" ]
    edit_gh 'd[R+"pulls/6"]["merged_at"] = None
d[R+"pulls/6"]["merged_by"] = None'
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["merged_pulls"]')" = "[]" ]
}

@test "merged pulls: only GET requests ask for the contract issues, and the table shows the merge method, the rules commit and what was done later" {
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "demo-factory-bot[bot]"'"$ISSUE_PY"'
add_issue(d, 21, "Contract: fix the list", "2026-01-08T03:00:00Z", "fixes_pr: [6]")
add_issue(d, 20, "Contract: revert the change of pull request #6 (contract #5)", "2026-01-09T03:00:00Z", "fixes_pr: [6]")'
    dark_ledger 2 "$(dark_entry 6)"
    measure 5
    [ "$status" -eq 0 ]
    [[ "$output" == *"- PR #6 merged 2026-01-05T11:00:00+09:00 by demo-factory-bot[bot]: auto; rules 不明; category 不明; reverts: 1; fixes: 1"* ]]
    [[ "$output" == *"- revert of PR #6: kind revert_contract, issue 20, at 2026-01-09T12:00:00+09:00"* ]]
    [[ "$output" == *"- fix of PR #6: contract #21 filed 2026-01-08T12:00:00+09:00"* ]]
    grep -q 'issues?state=all&labels=contract' "$FAKE_GH_LOG"
    run python3 - "$FAKE_GH_LOG" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    args = json.loads(line)
    assert args[:3] == ["api", "--method", "GET"], args
PY
    [ "$status" -eq 0 ]
}

# ----------------------------- the commit of the rules that stood in main at the time of the merge

C_OLD="2026-01-04T00:00:00+09:00"    # before the merge of pull request 6 (2026-01-05T11:00:00+09:00)
C_AT="2026-01-05T10:00:00+09:00"     # the newest rules commit before it
C_NEW="2026-01-06T00:00:00+09:00"    # after it

# rules_commit <time> <text>: a commit of the rules file in the made-up repository, at that time; prints its sha
rules_commit() {
    local repo="$BASE/rules_repo"
    if [ ! -d "$repo/.git" ]; then
        mkdir -p "$repo"
        git -C "$repo" init -q -b main
    fi
    mkdir -p "$repo/scripts/factory"
    printf '%s\n' "$2" > "$repo/scripts/factory/dark-rules.yaml"
    git -C "$repo" add scripts/factory/dark-rules.yaml
    GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" git -C "$repo" -c user.name=tester -c user.email=tester@example.invalid \
        commit -q -m "rules $2"
    git -C "$repo" rev-parse HEAD
}

# push_main: the ref that stands for main as it was pushed now points at the head
push_main() {
    git -C "$BASE/rules_repo" update-ref refs/remotes/origin/main HEAD
}

rc_field() {
    mp '["rules_commit"]'"$1"
}

@test "rules commit: the newest commit of the rules made at or before the merge, with its time" {
    local old at new
    old="$(rules_commit "$C_OLD" one)"
    at="$(rules_commit "$C_AT" two)"
    new="$(rules_commit "$C_NEW" three)"
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$status" -eq 0 ]
    [ "$(rc_field '["value"]')" = "$at" ]
    [ "$(rc_field '["committed_at"]')" = "2026-01-05T10:00:00+09:00" ]
    [ "$(field 'd["rules_history"]["commits"], d["rules_history"]["ref"], d["rules_history"]["why"]')" = "3 refs/remotes/origin/main None" ]
    # a merge before the second commit sees the first, one after the third sees the third
    edit_gh 'd[R+"pulls/6"]["merged_at"] = "2026-01-04T12:00:00Z"'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(rc_field '["value"]')" = "$old" ]
    edit_gh 'd[R+"pulls/6"]["merged_at"] = "2026-01-20T12:00:00Z"'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(rc_field '["value"]')" = "$new" ]
}

@test "rules commit: a commit made at the very second of the merge counts, one a second later does not" {
    local before at_merge
    before="$(rules_commit "$C_OLD" one)"
    at_merge="$(rules_commit "2026-01-05T11:00:00+09:00" two)"
    rules_commit "2026-01-05T11:00:01+09:00" three > /dev/null
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(rc_field '["value"]')" = "$at_merge" ]
    edit_gh 'd[R+"pulls/6"]["merged_at"] = "2026-01-05T01:59:59Z"'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(rc_field '["value"]')" = "$before" ]
}

@test "rules commit: the same value every time, whatever main does later and whatever the time of the run" {
    local at
    rules_commit "$C_OLD" one > /dev/null
    at="$(rules_commit "$C_AT" two)"
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    local first="$output"
    # main moves on: a new rules commit, and the pushed ref follows it
    rules_commit "2026-02-01T00:00:00+09:00" four > /dev/null
    push_main
    NOW="2026-03-01T00:00:00+09:00"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(rc_field '["value"]')" = "$at" ]
    [ "$(printf '%s' "$first" | python3 -c 'import json,sys; print(json.load(sys.stdin)["contracts"][0]["merged_pulls"][0]["rules_commit"])')" \
        = "$(mp '["rules_commit"]')" ]
}

@test "rules commit: a commit that is only in the local branch (not pushed) is not counted" {
    local at
    rules_commit "$C_OLD" one > /dev/null
    at="$(rules_commit "$C_AT" two)"
    push_main
    # a later commit on the local main, dated before the merge, that the pushed ref does not hold
    rules_commit "2026-01-05T10:30:00+09:00" local_only > /dev/null
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(rc_field '["value"]')" = "$at" ]
    [ "$(field 'd["rules_history"]["commits"]')" = "2" ]
    # the ref can be named: the local branch then shows the commit that was not pushed
    measure --rules-repo "$BASE/rules_repo" --rules-ref refs/heads/main --json 5
    [ "$(rc_field '["value"]')" != "$at" ]
    [ "$(rc_field '["committed_at"]')" = "2026-01-05T10:30:00+09:00" ]
}

@test "rules commit: a history that cannot be read is the unknown word with the reason, never empty" {
    # the default place (the root of the test) is no git repository
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(rc_field '["value"]')" = "不明" ]
    [[ "$(rc_field '["why"]')" == *"not a git repository"* ]]
    [ "$(field 'd["rules_history"]["commits"]')" = "不明" ]
    # a ref that does not exist
    rules_commit "$C_AT" two > /dev/null
    push_main
    measure --rules-repo "$BASE/rules_repo" --rules-ref refs/remotes/origin/nothing --json 5
    [ "$(rc_field '["value"]')" = "不明" ]
    [[ "$(rc_field '["why"]')" == *"git cannot read the history"* ]]
    # a name that is not a ref name
    measure --rules-repo "$BASE/rules_repo" --rules-ref=-x --json 5
    [ "$(rc_field '["value"]')" = "不明" ]
    [[ "$(rc_field '["why"]')" == *"not a usable name"* ]]
    # the rest of the measurement stays
    [ "$(mp '["merge_method"]["value"]')" = "human" ]
}

@test "rules commit: no commit of the rules at or before the merge, and a history without the file, are unknown with the reason" {
    rules_commit "$C_NEW" three > /dev/null
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(rc_field '["value"]')" = "不明" ]
    [[ "$(rc_field '["why"]')" == *"was made at or before the merge"* ]]
    [ "$(field 'd["rules_history"]["commits"]')" = "1" ]
    # a repository whose main never touched the rules file
    local other="$BASE/other_repo"
    mkdir -p "$other"
    git -C "$other" init -q -b main
    printf 'x\n' > "$other/readme"
    git -C "$other" add readme
    GIT_AUTHOR_DATE="$C_OLD" GIT_COMMITTER_DATE="$C_OLD" git -C "$other" -c user.name=tester -c user.email=tester@example.invalid commit -q -m x
    git -C "$other" update-ref refs/remotes/origin/main HEAD
    measure --rules-repo "$other" --json 5
    [ "$(rc_field '["value"]')" = "不明" ]
    [ "$(field 'd["rules_history"]["commits"]')" = "0" ]
}

@test "rules commit: it is given for a merge by the owner and for one by the App alike, and the table shows it" {
    local at
    at="$(rules_commit "$C_AT" two)"
    push_main
    measure --rules-repo "$BASE/rules_repo" 5
    [[ "$output" == *"- PR #6 merged 2026-01-05T11:00:00+09:00 by demo-owner: human; rules ${at:0:12}; category 不明; reverts: 0; fixes: 0"* ]]
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "demo-factory-bot[bot]"'
    dark_ledger 1 "$(dark_entry 6)"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(mp '["merge_method"]["value"]')" = "auto" ]
    [ "$(rc_field '["value"]')" = "$at" ]
}

@test "rules commit: the tool writes nothing, neither in the repository of the rules nor in the ledger" {
    rules_commit "$C_AT" two > /dev/null
    push_main
    dark_ledger 1 "$(dark_entry 6)"
    local before_ledger before_head before_status
    before_ledger="$(cksum < "$BASE/root/mandate/dark_ledger.yaml")"
    before_head="$(git -C "$BASE/rules_repo" for-each-ref | cksum)"
    before_status="$(git -C "$BASE/rules_repo" status --porcelain | cksum)"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$status" -eq 0 ]
    [ "$(cksum < "$BASE/root/mandate/dark_ledger.yaml")" = "$before_ledger" ]
    [ "$(git -C "$BASE/rules_repo" for-each-ref | cksum)" = "$before_head" ]
    [ "$(git -C "$BASE/rules_repo" status --porcelain | cksum)" = "$before_status" ]
}

# ----------------------------- the category of a merged pull request, by the rules of the time of the merge

# the rules of a made-up product: the categories are those of the text, read from the commit of the merge's time
rules_a() {
    cat <<'EOF'
products:
  demo:
    allow:
      - {kind: test, dir: tests, recursive: true, extensions: [php]}
      - {kind: doc, dir: docs, recursive: false, extensions: [md]}
    deny_paths: []
    deny_names: [CLAUDE.md]
    deny_dirs: []
categories:
  - {name: tests_only, dark: true, kinds: [test]}
  - {name: docs_only, dark: true, kinds: [doc]}
EOF
}

# the same rules with one more category, a candidate made of a kind that only 'candidate_paths' gives
rules_b() {
    rules_a | sed 's|^    deny_paths: \[\]|    candidate_paths:\n      - {kind: settings, dir: config, recursive: false, extensions: [json]}\n    deny_paths: []|'
    printf '%s\n' '  - {name: settings_only, dark: false, kinds: [settings]}'
}

# the rules of a product other than the measured one
rules_other() {
    rules_a | sed 's|^  demo:|  another:|'
}

# files_of <filename>...: the changed files of pull request 6
files_of() {
    local list='' name
    for name in "$@"; do list="$list{\"filename\": \"$name\", \"status\": \"modified\"},"; done
    edit_gh 'd[R+"pulls/6/files"] = ['"${list%,}"']'
}

cat_field() {
    mp '["category"]'"$1"
}

@test "category: a merge by the owner is named by the rules of the time of the merge, with the commit and the mark" {
    local at
    rules_commit "$C_OLD" "$(rules_a)" > /dev/null
    at="$(rules_commit "$C_AT" "$(rules_a)"$'\n# a comment makes it another commit')"
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$status" -eq 0 ]
    [ "$(mp '["merge_method"]["value"]')" = "human" ]
    [ "$(cat_field '["value"]')" = "tests_only" ]
    [ "$(cat_field '["use"]')" = "dark" ]
    [ "$(cat_field '["source"]')" = "rules" ]
    [ "$(cat_field '["rules_commit"]')" = "$at" ]
    [ "$(cat_field '["rules_commit"]')" = "$(rc_field '["value"]')" ]
    [ "$(field '"why" in d["contracts"][0]["merged_pulls"][0]["category"]')" = "False" ]
    files_of docs/guide.md
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "docs_only" ]
    # the table shows the name and the mark
    measure --rules-repo "$BASE/rules_repo" 5
    [[ "$output" == *"human; rules ${at:0:12}; category docs_only (dark); reverts: 0; fixes: 0"* ]]
}

@test "category: a category the rules add later gives nothing to a merge before it, and the earlier value does not change" {
    local a b first
    a="$(rules_commit "$C_OLD" "$(rules_a)")"
    push_main
    files_of config/app.json
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "outside_categories" ]
    [ "$(cat_field '["rules_commit"]')" = "$a" ]
    first="$(cat_field '')"
    # the rules gain a candidate category after the merge, and main moves on
    b="$(rules_commit "$C_NEW" "$(rules_b)")"
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '')" = "$first" ]
    [ "$(cat_field '["rules_commit"]')" = "$a" ]
    [ "$(cat_field '["use"]')" = "None" ]
    # a merge after that commit sees it, and the new category is a candidate
    edit_gh 'd[R+"pulls/6"]["merged_at"] = "2026-01-20T12:00:00Z"
d[R+"pulls/6/files"] = [{"filename": "config/app.json", "status": "modified"}]'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "settings_only" ]
    [ "$(cat_field '["use"]')" = "candidate" ]
    [ "$(cat_field '["rules_commit"]')" = "$b" ]
    measure --rules-repo "$BASE/rules_repo" 5
    [[ "$output" == *"category settings_only (candidate);"* ]]
}

@test "category: a change that fits no category and a product the rules do not list get the fixed marks of the library" {
    rules_commit "$C_AT" "$(rules_a)" > /dev/null
    push_main
    files_of tests/ListTest.php docs/guide.md
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "outside_categories" ]
    [ "$(cat_field '["use"]')" = "None" ]
    files_of src/app.php
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "outside_categories" ]
    # a denied name, and a rename whose old path was denied
    files_of CLAUDE.md
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "outside_categories" ]
    edit_gh 'd[R+"pulls/6/files"] = [{"filename": "tests/A.php", "status": "renamed", "previous_filename": "CLAUDE.md"}]'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "outside_categories" ]
    # the rules of that time do not list the product
    rules_commit "2026-01-05T10:30:00+09:00" "$(rules_other)" > /dev/null
    push_main
    files_of tests/ListTest.php
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "product_not_in_rules" ]
    [ "$(cat_field '["use"]')" = "None" ]
    [ "$(cat_field '["source"]')" = "rules" ]
}

@test "category: rules of a time without categories, no rules history, unreadable files and a wrong count are the unknown word with the reason" {
    # rules from before the categories were defined: read as 'no category defined', not read by today's rules
    rules_commit "$C_AT" "$(rules_a | sed '/^categories:/,$d')" > /dev/null
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "不明" ]
    [ "$(cat_field '["use"]')" = "None" ]
    [[ "$(cat_field '["why"]')" == *"define no categories"* ]]
    [ "$(mp '["merge_method"]["value"]')" = "human" ]
    # rules that are not YAML
    rules_commit "2026-01-05T10:30:00+09:00" "a: [b" > /dev/null
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "不明" ]
    [[ "$(cat_field '["why"]')" == *"is not YAML"* ]]
    # no history of the rules at all
    measure --json 5
    [ "$(cat_field '["value"]')" = "不明" ]
    [[ "$(cat_field '["why"]')" == *"rules of the moment of the merge are not known"* ]]
    # the files cannot be read
    rules_commit "2026-01-05T10:40:00+09:00" "$(rules_a)" > /dev/null
    push_main
    edit_gh 'del d[R+"pulls/6/files"]'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$status" -eq 0 ]
    [ "$(cat_field '["value"]')" = "不明" ]
    [[ "$(cat_field '["why"]')" == *"changed files cannot be read"* ]]
    # the list does not match the count the pull request gives
    edit_gh 'd[R+"pulls/6"]["changed_files"] = 3'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "不明" ]
    [[ "$(cat_field '["why"]')" == *"has 1 files and the pull request says 3"* ]]
    # the reasons are in the table
    measure --rules-repo "$BASE/rules_repo" 5
    [[ "$output" == *"category 不明;"* ]]
    [[ "$output" == *"- ? merged PR #6: the changed files cannot be read"* ]]
    # the rest of the measurement stays
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(mp '["merge_method"]["value"]')" = "human" ]
}

@test "category: a merge by the App takes the category and the commit from the ledger, and reads no files" {
    local at later
    at="$(rules_commit "$C_AT" "$(rules_a)")"
    push_main
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "demo-factory-bot[bot]"
d[R+"pulls/6/files"] = [{"filename": "docs/guide.md", "status": "modified"}]'
    # the ledger and the files disagree: the ledger is what is shown
    dark_ledger 2 "- {n: 1, project: demo, pr: 6, issue: 5, merge_sha: abc, merged_at: '2026-01-05T02:00:00Z', record_version: 2, category: tests_only, category_rules_commit: $at}"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(mp '["merge_method"]["value"]')" = "auto" ]
    [ "$(cat_field '["value"]')" = "tests_only" ]
    [ "$(cat_field '["use"]')" = "dark" ]
    [ "$(cat_field '["source"]')" = "ledger" ]
    [ "$(cat_field '["rules_commit"]')" = "$at" ]
    ! grep -q 'pulls/6/files' "$FAKE_GH_LOG" || false
    # the commit of the ledger is shown, not the commit of the time of the merge
    later="$(rules_commit "2026-01-05T10:50:00+09:00" "$(rules_b)")"
    push_main
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(rc_field '["value"]')" = "$later" ]
    [ "$(cat_field '["rules_commit"]')" = "$at" ]
    # a record made before the category was kept
    dark_ledger 1 "$(dark_entry 6)"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "不明" ]
    [[ "$(cat_field '["why"]')" == *"has no category"* ]]
    # a category that the rules of its commit do not list: the name is shown, the mark is not read
    dark_ledger 2 "- {n: 1, project: demo, pr: 6, issue: 5, merge_sha: abc, merged_at: '2026-01-05T02:00:00Z', record_version: 2, category: settings_only, category_rules_commit: $at}"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "settings_only" ]
    [ "$(cat_field '["use"]')" = "None" ]
    [[ "$(cat_field '["why"]')" == *"do not list the category"* ]]
    # the commit of a candidate category: the mark is read from the rules of that commit
    dark_ledger 2 "- {n: 1, project: demo, pr: 6, issue: 5, merge_sha: abc, merged_at: '2026-01-05T02:00:00Z', record_version: 2, category: settings_only, category_rules_commit: $later}"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["use"]')" = "candidate" ]
    # a ledger commit of a form that cannot be a commit
    dark_ledger 2 "- {n: 1, project: demo, pr: 6, issue: 5, merge_sha: abc, merged_at: '2026-01-05T02:00:00Z', record_version: 2, category: tests_only, category_rules_commit: nothing}"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "不明" ]
}

@test "category: a merge by an unknown hand is the unknown word, and the files of a pull request are asked for with GET only" {
    rules_commit "$C_AT" "$(rules_a)" > /dev/null
    push_main
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "someone-else"'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(mp '["merge_method"]["value"]')" = "不明" ]
    [ "$(cat_field '["value"]')" = "不明" ]
    [[ "$(cat_field '["why"]')" == *"merge method is not known"* ]]
    edit_gh 'd[R+"pulls/6"]["merged_by"]["login"] = "demo-owner"'
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "tests_only" ]
    grep -q 'pulls/6/files' "$FAKE_GH_LOG"
    run python3 - "$FAKE_GH_LOG" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    assert json.loads(line)[:3] == ["api", "--method", "GET"], line
PY
    [ "$status" -eq 0 ]
}

@test "category: no name of a category is written in the tool, and the tool writes nothing" {
    run grep -nE 'tests_only|docs_only|tests_and_docs|settings_only' "$TOOL"
    [ "$status" -eq 1 ]
    rules_commit "$C_AT" "$(rules_a)" > /dev/null
    push_main
    local before_head before_status
    before_head="$(git -C "$BASE/rules_repo" for-each-ref | cksum)"
    before_status="$(git -C "$BASE/rules_repo" status --porcelain | cksum)"
    measure --rules-repo "$BASE/rules_repo" --json 5
    [ "$(cat_field '["value"]')" = "tests_only" ]
    [ "$(git -C "$BASE/rules_repo" for-each-ref | cksum)" = "$before_head" ]
    [ "$(git -C "$BASE/rules_repo" status --porcelain | cksum)" = "$before_status" ]
}
