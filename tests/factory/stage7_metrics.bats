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

@test "rule: a filing message that also answers a question is counted" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"origin","answers":"lr_q"}]}'
    [ "$status" -eq 0 ]
    [ "$(field 'd["total"]')" = "1" ]
    [ "$(field 'd["not_counted"]')" = "[]" ]
}

@test "rule: one message that answers two contracts counts once in each" {
    local entries='[{"id":"m1","contracts":[9,10],"action":"origin","answers":"lr_q"}]'
    count "{\"contract\":9,\"github_events\":[],\"message_entries\":$entries}"
    [ "$(field 'd["total"]')" = "1" ]
    count "{\"contract\":10,\"github_events\":[],\"message_entries\":$entries}"
    [ "$(field 'd["total"]')" = "1" ]
    count "{\"contract\":11,\"github_events\":[],\"message_entries\":$entries}"
    [ "$(field 'd["total"]')" = "0" ]
}

@test "rule: one message with two actions for one contract is one hand" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"origin","answers":"lr_q"},{"id":"m1","contracts":[5],"action":"decision"}]}'
    [ "$(field 'd["total"]')" = "1" ]
}

@test "rule: an approval and a merge within 5 minutes are one hand, later ones two" {
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approve","at":"2026-01-05T01:00:00Z"},{"kind":"merge","at":"2026-01-05T01:05:00Z"}]}'
    [ "$(field 'd["total"]')" = "1" ]
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approve","at":"2026-01-05T01:00:00Z"},{"kind":"merge","at":"2026-01-05T01:05:01Z"}]}'
    [ "$(field 'd["total"]')" = "2" ]
}

@test "rule: every push and every approved label is a hand" {
    count '{"contract":5,"message_entries":[],"github_events":[{"kind":"approved","at":"2026-01-05T01:00:00Z"},{"kind":"push","at":"2026-01-05T01:00:10Z"},{"kind":"push","at":"2026-01-05T01:00:20Z"}]}'
    [ "$(field 'd["total"]')" = "3" ]
}

@test "rule: boundary messages are listed and not counted, base messages are ignored" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"boundary","note":"n"},{"id":"m2","contracts":[5],"action":"base"}]}'
    [ "$(field 'd["total"]')" = "0" ]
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
    # approved + approve and merge + the answering filing message + the send-back
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "4" ]
    [ "$(field 'd["contracts"][0]["duration"]["state"]')" = "merged" ]
    [ "$(field 'd["contracts"][0]["duration"]["minutes"]')" = "60.0" ]
    [ "$(field 'd["contracts"][0]["reviews"]["value"][0]["verdict"]')" = "pass" ]
    [ "$(field 'd["contracts"][0]["reviews"]["value"][0]["afterwards"]')" = "pass, merged without a request for changes" ]
    [ "$(field 'len(d["contracts"][0]["reviews"]["value"])')" = "1" ]
}

@test "values: the message that answers two contracts counts in the other one too" {
    measure --ledger "$BASE/ledger.yaml" --json 7
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "1" ]
}

@test "unknown: without a ledger the hands are '?' with the reason, the GitHub part is shown" {
    measure --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "?" ]
    [ "$(field 'd["contracts"][0]["hands"]["github_only"]')" = "2" ]
    [[ "$(field 'd["contracts"][0]["hands"]["missing"][0]')" == "no ledger classifies"* ]]
}

@test "unknown: a later message that the ledger has not read makes the hands '?'" {
    cat >> "$BASE/root/queue/inbox/shogun.yaml" <<'EOF'
- {id: msg_late, from: lord, timestamp: '2026-01-07T10:00:00', content: 'one more thing on #5', read: false}
EOF
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "?" ]
    [ "$(field 'd["contracts"][0]["hands"]["counted_so_far"]')" = "4" ]
    [[ "$(field 'd["contracts"][0]["hands"]["missing"][0]')" == *"msg_late"* ]]
}

@test "unknown: an unreadable inbox record makes the hands '?'" {
    printf 'messages: [\n' > "$BASE/root/queue/inbox/other.yaml"
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "?" ]
    [[ "$(field 'd["contracts"][0]["hands"]["missing"][0]')" == *"queue/inbox/other.yaml"* ]]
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
    [[ "$output" == *"| #7 | - | ? (0 seen on GitHub) |"* ]]
}

@test "table: values and the boundary of one run" {
    measure --ledger "$BASE/ledger.yaml" 5 7
    [ "$status" -eq 0 ]
    [[ "$output" == *"| #5 | #6 | 4 | 60.0 min | PR #6 round ?: pass/posted | ? |"* ]]
    [[ "$output" == *"not counted: msg_start"* ]]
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

@test "version: --json starts with schema_version 2" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'list(d)[0]')" = "schema_version" ]
    [ "$(field 'd["schema_version"]')" = "2" ]
    [ "$(field 'type(d["schema_version"]).__name__')" = "int" ]
}

@test "version: the --count-hands JSON starts with schema_version 2 too" {
    count '{"contract":5,"github_events":[],"message_entries":[]}'
    [ "$status" -eq 0 ]
    [ "$(field 'list(d)[0]')" = "schema_version" ]
    [ "$(field 'd["schema_version"]')" = "2" ]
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

# ai_marks <lines>: the ledger of the fixture with an 'ai_on_owner_account' list
ai_marks() {
    cp "$BASE/ledger.yaml" "$BASE/ledger_ai.yaml"
    printf 'ai_on_owner_account:\n%s\n' "$1" >> "$BASE/ledger_ai.yaml"
}

@test "rules_version: an integer right after schema_version, 1 now, in both outputs" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'list(d)[:2]')" = "['schema_version', 'rules_version']" ]
    [ "$(field 'd["rules_version"]')" = "1" ]
    [ "$(field 'type(d["rules_version"]).__name__')" = "int" ]
    count '{"contract":5,"github_events":[],"message_entries":[]}'
    [ "$(field 'd["rules_version"]')" = "1" ]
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
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "4" ]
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

@test "hands: the time of a hand from a message is the time of the message in the inbox" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field '[(h["ref"], h["at"]) for h in d["contracts"][0]["hands"]["hands"] if h["source"]=="message"]')" \
        = "[('msg_file_both', '2026-01-05T09:55:00+09:00'), ('msg_sendback', '2026-01-05T10:20:00+09:00')]" ]
    # no hand has a null time any more
    [ "$(field 'sum(1 for h in d["contracts"][0]["hands"]["hands"] if h["at"] is None)')" = "0" ]
}

@test "hands: a message entry that carries no time gives the unknown word, not null or empty" {
    count '{"contract":5,"github_events":[],"message_entries":[{"id":"m1","contracts":[5],"action":"sendback"},{"id":"m2","contracts":[5],"action":"sendback","at":"2026-01-05T10:20:00+09:00"}]}'
    [ "$status" -eq 0 ]
    [ "$(field '[(h["ref"], h["at"]) for h in d["hands"]]')" = "[('m2', '2026-01-05T10:20:00+09:00'), ('m1', '不明')]" ]
}

@test "ids: each AI review round, CI round and hand has one, in the form the document gives" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$status" -eq 0 ]
    run python3 - "$output" <<'PY'
import json, re, sys
c = json.loads(sys.argv[1])["contracts"][0]
rows = {"ai_review": c["reviews"]["value"], "ci_run": c["ci"]["value"], "hand": c["hands"]["hands"]}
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
    [ "$(field '[h["id"] for h in d["contracts"][0]["hands"]["hands"] if h["ref"]=="msg_sendback"][0]')" \
        = "$(expected_id hand 5 message sendback 2026-01-05T10:20:00+09:00 msg_sendback)" ]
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
    out = [x["id"] for x in c["reviews"]["value"] + c["ci"]["value"] + c["hands"]["hands"]]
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

@test "ai marks: a marked event is not a hand, it is listed with its note, the other hands keep their ids" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    local before_ids
    before_ids="$(field 'sorted(h["id"] for h in d["contracts"][0]["hands"]["hands"] if h["kind"]!="approved")')"
    local label
    label="$(expected_id gh_event 5 approved 2026-01-05T10:05:00+09:00 'issue #5 label')"
    ai_marks "- {ref: $label, contract: 5, note: 'done by the assistant at the screen'}"
    measure --ledger "$BASE/ledger_ai.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "3" ]
    [ "$(field 'd["contracts"][0]["hands"]["github_only"]')" = "1" ]
    [ "$(field '[(x["id"], x["kind"], x["at"], x["ref"], x["note"]) for x in d["contracts"][0]["hands"]["excluded_as_ai"]]')" \
        = "[('$label', 'approved', '2026-01-05T10:05:00+09:00', 'issue #5 label', 'done by the assistant at the screen')]" ]
    [ "$(field '[h["kind"] for h in d["contracts"][0]["hands"]["hands"]]')" \
        = "['origin(answers a question)', 'sendback', 'approve+merge']" ]
    # the hands that are left have the ids they had
    [ "$(field 'sorted(h["id"] for h in d["contracts"][0]["hands"]["hands"])')" = "$before_ids" ]
}

@test "ai marks: marking only the approval of an approval-and-merge pair leaves the merge as a hand" {
    local approve
    approve="$(expected_id gh_event 5 approve 2026-01-05T10:59:40+09:00 'PR #6')"
    ai_marks "- {ref: $approve, contract: 5}"
    measure --ledger "$BASE/ledger_ai.yaml" --json 5
    [ "$status" -eq 0 ]
    [ "$(field '[h["kind"] for h in d["contracts"][0]["hands"]["hands"] if h["source"]=="github"]')" = "['approved', 'merge']" ]
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"][0]["kind"]')" = "approve" ]
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"][0]["note"]')" = "" ]
}

@test "ai marks: a ref that is no event of the contract stops the run, nothing is dropped silently" {
    ai_marks "- {ref: gh_event-0000000000000000, contract: 5, note: typo}"
    measure --ledger "$BASE/ledger_ai.yaml" --json 5
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"gh_event-0000000000000000"*"no GitHub event of the owner's account on this contract"* ]]
    # an entry of another contract is not looked for in this one
    local other
    other="$(expected_id gh_event 5 approved 2026-01-05T10:05:00+09:00 'issue #5 label')"
    ai_marks "- {ref: $other, contract: 5}"
    measure --ledger "$BASE/ledger_ai.yaml" --json 7
    [ "$status" -eq 0 ]
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"]')" = "[]" ]
}

@test "ai marks: an entry that is not written as the document says stops the run" {
    ai_marks "- {contract: 5}"
    measure --ledger "$BASE/ledger_ai.yaml" 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"needs a 'ref'"* ]]
    ai_marks "- {ref: gh_event-0000000000000001}"
    measure --ledger "$BASE/ledger_ai.yaml" 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"needs a 'ref'"* ]]
    ai_marks "- {ref: gh_event-0000000000000001, contract: 5}
- {ref: gh_event-0000000000000001, contract: 5}"
    measure --ledger "$BASE/ledger_ai.yaml" 5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"twice"* ]]
}

@test "ai marks: a ledger without the list works as before, the excluded list is empty" {
    measure --ledger "$BASE/ledger.yaml" --json 5
    [ "$(field 'd["contracts"][0]["hands"]["excluded_as_ai"]')" = "[]" ]
    [ "$(field 'd["contracts"][0]["hands"]["value"]')" = "4" ]
}

@test "ai marks: the table lists what was excluded" {
    ai_marks "- {ref: $(expected_id gh_event 5 approved 2026-01-05T10:05:00+09:00 'issue #5 label'), contract: 5, note: by the assistant}"
    measure --ledger "$BASE/ledger_ai.yaml" 5
    [ "$status" -eq 0 ]
    [[ "$output" == *"- excluded as done by the AI on the owner's account: approved 2026-01-05T10:05:00+09:00 issue #5 label"*"by the assistant"* ]]
}
