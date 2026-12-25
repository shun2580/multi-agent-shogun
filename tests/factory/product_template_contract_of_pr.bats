#!/usr/bin/env bats
# Tests for templates/factory-product/repo/scripts/ci/contract-of-pr.sh against a fake GitHub API on 127.0.0.1.
# Nothing here reaches the real API, a real token or the network. Work files live in the temporary directory of bats, outside the repository.
#
# The world of one test is a python dict `w` (pulls, issues, events, graphql) that a small python snippet changes
# before the script runs; the fake API answers from it.
# Run these tests one after the other, not with "bats --jobs": they share one fake API.

bats_require_minimum_version 1.5.0

FAKE_TOKEN="fake-read-token-3f9a7c21d0"
MARKER="RESPONSE_BODY_MARKER_9d41"
HEAD_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
BASE_SHA="cccccccccccccccccccccccccccccccccccccccc"

setup_file() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  export REPO
  # CONTRACT_OF_PR_UNDER_TEST lets a changed copy be tested, to show that these tests bite
  SCRIPT="${CONTRACT_OF_PR_UNDER_TEST:-$REPO/templates/factory-product/repo/scripts/ci/contract-of-pr.sh}"
  export SCRIPT
  # the per-file temporary directory of bats: bats removes it when the run ends
  WORK="$(mktemp -d "$BATS_FILE_TMPDIR/run.XXXXXX")"
  export WORK
  SRV="$WORK/srv"
  export SRV
  mkdir -p "$SRV"
  : > "$SRV/requests.jsonl"
  python3 "$BATS_TEST_DIRNAME/contract_of_pr_fake_api.py" "$SRV" > "$SRV/server.log" 2>&1 < /dev/null 3>&- &
  disown
  local i
  for i in $(seq 100); do
    [ -s "$SRV/port" ] && break
    sleep 0.1
  done
  PORT="$(cat "$SRV/port")"
  export PORT
}

teardown_file() {
  : > "$SRV/stop"
  sleep 0.5
}

setup() {
  : > "$SRV/requests.jsonl"
  : > "$SRV/mode"
  world ''
  event_file ''
}

# world <python statements>: the baseline world, changed by the statements (a dict w).
world() {
  python3 - "$SRV/world.json" "$PORT" "$HEAD_SHA" "$BASE_SHA" "$1" <<'PY'
import json
import sys

path, port, head, base, change = sys.argv[1:6]
repo = {"id": 11, "full_name": "fake-owner/fake-repo"}
body = "## Summary\n\nChanges one thing.\n\n## Contract\n\nCloses #5\n"
contract = (
    "# Contract 5\n\n```yaml\n"
    "id: ctr_5\n"
    "product: fake-repo\n"
    "criteria:\n"
    "  - id: C1\n"
    "    rule: The thing works.\n"
    "    verify: command\n"
    "    run: |-\n"
    "      echo hello\n"
    "```\n\nMore text.\n"
)
w = {
    "pulls": {"7": {
        "number": 7, "state": "open", "title": "A change", "body": body,
        "user": {"login": "fake-owner", "type": "User"},
        "head": {"sha": head, "ref": "ctr-5-thing", "repo": dict(repo)},
        "base": {"sha": base, "ref": "main", "repo": dict(repo)},
    }},
    "issues": {"5": {
        "number": 5, "state": "open", "body": contract,
        "repository_url": "http://127.0.0.1:%s/repos/fake-owner/fake-repo" % port,
        "labels": [{"name": "contract"}, {"name": "approved"}],
    }},
    "events": {"5": [
        {"id": 100, "event": "labeled", "created_at": "2026-12-01T10:00:00Z", "label": {"name": "contract"},
         "actor": {"login": "fake-writer[bot]", "type": "Bot"}, "performed_via_github_app": {"id": 1}},
        {"id": 101, "event": "labeled", "created_at": "2026-12-01T10:05:00Z", "label": {"name": "approved"},
         "actor": {"login": "fake-owner", "type": "User"}, "performed_via_github_app": None},
    ]},
    "graphql": {"data": {"repository": {"issue": {"lastEditedAt": None}}}},
}
exec(change)
with open(path, "w") as handle:
    json.dump(w, handle)
PY
}

# event_file <python statements>: the event payload of a pull request run (a dict e), changed by the statements.
event_file() {
  python3 - "$WORK/event.json" "$HEAD_SHA" "$BASE_SHA" "$1" <<'PY'
import json
import sys

path, head, base, change = sys.argv[1:5]
e = {"pull_request": {"number": 7, "body": "Closes #5", "head": {"sha": head}, "base": {"sha": base}}}
exec(change)
with open(path, "w") as handle:
    json.dump(e, handle)
PY
}

# go [VAR=value ...]: run the script with a clean environment, the usual variables of a run and the given changes.
go() {
  run --separate-stderr env -i PATH="$PATH" \
    GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$WORK/event.json" GITHUB_HEAD_REF=ctr-5-thing \
    GITHUB_REPOSITORY=fake-owner/fake-repo GITHUB_REPOSITORY_OWNER=fake-owner \
    GITHUB_API_URL="http://127.0.0.1:$PORT" GH_TOKEN="$FAKE_TOKEN" "$@" bash "$SCRIPT"
}

# ng <python statements> <text of the reason>: with that world the script fails and says why.
ng() {
  world "$1"
  go
  if [ "$status" -ne 1 ]; then
    echo "expected a failure for: $1 (status $status)"
    echo "$output"
    return 1
  fi
  if [[ "$stderr" != *"$2"* ]]; then
    echo "expected the reason '$2' for: $1"
    echo "$stderr"
    return 1
  fi
}

ok() {
  world "$1"
  go
  if [ "$status" -ne 0 ]; then
    echo "expected success for: $1"
    echo "$stderr"
    return 1
  fi
}

# json_field <name>: a field of the JSON the script printed.
json_field() {
  python3 -c 'import json,sys; v=json.loads(sys.argv[1])[sys.argv[2]]; print(v if isinstance(v,str) else json.dumps(v))' "$output" "$1"
}

@test "1) the contract is approved by the owner and not edited since: the script prints what a later step needs" {
  go
  echo "$stderr"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ]
  [ "$(json_field applicable)" = "true" ]
  [ "$(json_field contract_number)" = "5" ]
  [ "$(json_field pr_number)" = "7" ]
  [ "$(json_field head_sha)" = "$HEAD_SHA" ]
  [ "$(json_field base_sha)" = "$BASE_SHA" ]
  [[ "$(json_field contract_yaml)" == "id: ctr_5"* ]]
  [[ "$(json_field contract_yaml)" == *"echo hello" ]]
  [[ "$(json_field pr_body)" == *"Closes #5"* ]]
  # nothing is printed to the log with the token in it
  [[ "$output$stderr" != *"$FAKE_TOKEN"* ]]
}

@test "1b) --github-output appends applicable and the base64 of the same JSON, and prints no JSON" {
  : > "$WORK/gh_output"
  run --separate-stderr env -i PATH="$PATH" \
    GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$WORK/event.json" GITHUB_HEAD_REF=ctr-5-thing \
    GITHUB_REPOSITORY=fake-owner/fake-repo GITHUB_REPOSITORY_OWNER=fake-owner \
    GITHUB_API_URL="http://127.0.0.1:$PORT" GH_TOKEN="$FAKE_TOKEN" bash "$SCRIPT" --github-output "$WORK/gh_output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(wc -l < "$WORK/gh_output")" -eq 3 ]
  [ "$(sed -n 1p "$WORK/gh_output")" = "applicable=true" ]
  [ "$(sed -n 3p "$WORK/gh_output")" = "standing=false" ]
  run python3 - "$WORK/gh_output" <<'PY'
import base64
import json
import sys

lines = open(sys.argv[1]).read().splitlines()
assert lines[1].startswith("contract="), lines[1]
doc = json.loads(base64.b64decode(lines[1][len("contract="):]).decode())
assert doc["contract_number"] == 5 and doc["applicable"] is True
assert doc["contract_yaml"].startswith("id: ctr_5")
print("decoded")
PY
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "decoded" ]
}

@test "1c) it only reads: every request is a GET, or the one query of the last edit, and all carry the token" {
  go
  [ "$status" -eq 0 ]
  run python3 - "$SRV/requests.jsonl" <<'PY'
import json
import sys

rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
assert rows, "no request"
for row in rows:
    assert row["auth"] == "token", row
    if row["method"] == "POST":
        assert row["path"] == "/graphql", row
    else:
        assert row["method"] == "GET", row
print(len(rows), "requests:", sorted({(r["method"], r["path"]) for r in rows}))
PY
  echo "$output"
  [ "$status" -eq 0 ]
  # and the text of the script holds no other verb of the API
  run grep -nE '"(PUT|PATCH|DELETE)"|--method|-X ' "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "2) the approval: missing, removed, by a bot, through an app, or by someone else's account fails" {
  ng 'w["issues"]["5"]["labels"]=[{"name":"contract"}]' "the 'approved' label"
  ng 'w["issues"]["5"]["labels"]=[{"name":"approved"}]' "the 'contract' label"
  ng 'w["events"]["5"]=[w["events"]["5"][0]]' "no event shows who approved"
  ng 'w["events"]["5"].append({"id":102,"event":"unlabeled","created_at":"2026-12-01T10:06:00Z","label":{"name":"approved"},"actor":{"login":"fake-owner","type":"User"},"performed_via_github_app":None})' "removed after"
  ng 'w["events"]["5"][1]["actor"]={"login":"fake-owner","type":"Bot"}' "not added by the owner"
  ng 'w["events"]["5"][1]["actor"]={"login":"someone-else","type":"User"}' "not added by the owner"
  ng 'w["events"]["5"][1]["performed_via_github_app"]={"id":3}' "through a GitHub App"
  ng 'del w["events"]["5"][1]["performed_via_github_app"]' "performed_via_github_app"
  ng 'w["events"]["5"][1]["actor"]=None' "the field 'actor'"
}

@test "2b) approving again after a removal is read as the newest event" {
  ok 'w["events"]["5"]=[w["events"]["5"][1], {"id":102,"event":"unlabeled","created_at":"2026-12-01T10:06:00Z","label":{"name":"approved"},"actor":{"login":"fake-owner","type":"User"},"performed_via_github_app":None}, {"id":103,"event":"labeled","created_at":"2026-12-01T10:07:00Z","label":{"name":"approved"},"actor":{"login":"fake-owner","type":"User"},"performed_via_github_app":None}]'
  # the order of the list does not decide: the newest time does
  ok 'e=w["events"]["5"]; w["events"]["5"]=[e[1], e[0], {"id":99,"event":"unlabeled","created_at":"2026-12-01T09:00:00Z","label":{"name":"approved"},"actor":{"login":"x","type":"User"},"performed_via_github_app":None}]'
  # case of a label name and of the owner's login is not a difference
  ok 'w["issues"]["5"]["labels"]=[{"name":"Contract"},{"name":"APPROVED"}]; w["events"]["5"][1]["label"]["name"]="Approved"; w["events"]["5"][1]["actor"]["login"]="Fake-Owner"'
}

@test "3) a contract edited after the approval fails; edited before or at the same second passes" {
  ng 'w["graphql"]["data"]["repository"]["issue"]["lastEditedAt"]="2026-12-01T10:05:01Z"' "edited after the approval"
  ok 'w["graphql"]["data"]["repository"]["issue"]["lastEditedAt"]="2026-12-01T10:05:00Z"'
  ok 'w["graphql"]["data"]["repository"]["issue"]["lastEditedAt"]="2026-12-01T10:04:59Z"'
  # edited, then approved again: valid again
  ok 'w["graphql"]["data"]["repository"]["issue"]["lastEditedAt"]="2026-12-01T10:05:01Z"; w["events"]["5"].append({"id":102,"event":"labeled","created_at":"2026-12-01T10:09:00Z","label":{"name":"approved"},"actor":{"login":"fake-owner","type":"User"},"performed_via_github_app":None})'
}

@test "4) the branch and the closing line must name the same contract, once" {
  ng 'w["pulls"]["7"]["body"]="Closes #6\n"' "different contracts"
  ng 'w["pulls"]["7"]["body"]="no closing line\n"' "exactly one closing reference"
  ng 'w["pulls"]["7"]["body"]="Closes #5\nFixes #5\n"' "exactly one closing reference"
  ng 'w["pulls"]["7"]["body"]="Closes #5 and Closes #5\n"' "exactly one closing reference"
  ng 'w["pulls"]["7"]["body"]="closes #5\n"' "not written 'Closes #N'"
  ng 'w["pulls"]["7"]["body"]="Closes #5x\n"' "not written 'Closes #N'"
  ng 'w["pulls"]["7"]["body"]="Closes #55\n"' "different contracts"
  ng 'w["pulls"]["7"]["body"]="Resolves owner/repo#5\n"' "not written 'Closes #N'"
  ng 'w["pulls"]["7"]["body"]=None' "exactly one closing reference"
}

@test "4b) the description is read from the API now, not taken from the event payload" {
  # the event still says "Closes #5" (see event_file); the description now says another number
  world 'w["pulls"]["7"]["body"]="Closes #6\n"'
  go
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"different contracts"* ]]
  # and the other way: the event is wrong, the API is right
  world ''
  event_file 'e["pull_request"]["body"]="Closes #6"'
  go
  [ "$status" -eq 0 ]
}

@test "5) a pull request that is not about a contract passes only from the owner or dependabot" {
  local branch='w["pulls"]["7"]["head"]["ref"]="feature-x"'
  world "$branch"
  go GITHUB_HEAD_REF=feature-x
  echo "$stderr"
  [ "$status" -eq 0 ]
  [ "$(json_field applicable)" = "false" ]
  [[ "$stderr" == *"::notice::contract-of-pr: "* ]]
  [[ "$stderr" == *"nothing to check"* ]]
  # no contract is read for it
  run grep -c '/issues/' "$SRV/requests.jsonl"
  [ "$output" = "0" ]

  world "$branch; "'w["pulls"]["7"]["user"]={"login":"dependabot[bot]","type":"Bot"}'
  go GITHUB_HEAD_REF=feature-x
  [ "$status" -eq 0 ]
  [ "$(json_field applicable)" = "false" ]

  # any other author fails: an App of the fleet on a branch that is not ctr-..., a bot named like the owner, a look-alike
  world "$branch; "'w["pulls"]["7"]["user"]={"login":"fake-writer[bot]","type":"Bot"}'
  go GITHUB_HEAD_REF=feature-x
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"neither the owner nor dependabot"* ]]
  world "$branch; "'w["pulls"]["7"]["user"]={"login":"fake-owner","type":"Bot"}'
  go GITHUB_HEAD_REF=feature-x
  [ "$status" -eq 1 ]
  world "$branch; "'w["pulls"]["7"]["user"]={"login":"dependabot[bot]","type":"User"}'
  go GITHUB_HEAD_REF=feature-x
  [ "$status" -eq 1 ]
  world "$branch; "'w["pulls"]["7"]["user"]={"login":"dependabot-x","type":"Bot"}'
  go GITHUB_HEAD_REF=feature-x
  [ "$status" -eq 1 ]
}

@test "5b) a branch that starts with ctr- but is not ctr-<N>-<name> fails, whoever wrote it" {
  for name in ctr-x ctr-5 ctr-0-thing ctr-05-thing ctr--thing "ctr-5-"; do
    world "w['pulls']['7']['head']['ref']='$name'"
    go GITHUB_HEAD_REF="$name"
    echo "$name: $status $stderr"
    [ "$status" -eq 1 ]
  done
}

@test "5c) the branch of the event and the branch the API reports must be the same" {
  ng 'w["pulls"]["7"]["head"]["ref"]="ctr-6-other"' "not the one this run is about"
}

@test "6) a push to main has no pull request: it passes with a notice and the API is not asked" {
  go GITHUB_EVENT_NAME=push GITHUB_HEAD_REF=
  echo "$stderr"
  [ "$status" -eq 0 ]
  [ "$(json_field applicable)" = "false" ]
  [[ "$stderr" == *"::notice::"* ]]
  [ ! -s "$SRV/requests.jsonl" ]
  # without a token too: nothing is read
  go GITHUB_EVENT_NAME=push GH_TOKEN=
  [ "$status" -eq 0 ]
}

@test "6b) any other event fails" {
  for name in workflow_dispatch pull_request_target schedule merge_group ""; do
    go GITHUB_EVENT_NAME="$name"
    echo "'$name': $status"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"is not a pull request or a push"* ]]
  done
}

@test "7) a contract issue that cannot be read, or is not what it must be, fails" {
  ng 'w["issues"]["5"]["state"]="closed"' "is not open"
  ng 'w["issues"]["5"]["pull_request"]={"url":"x"}' "is a pull request"
  ng 'del w["issues"]["5"]' "the API answered 404"
  ng 'w["issues"]["5"]["number"]=6' "not the contract issue"
  ng 'w["issues"]["5"]["repository_url"]="http://127.0.0.1/repos/other-owner/fake-repo"' "does not belong"
  ng 'del w["issues"]["5"]["labels"]' "the field 'labels'"
  ng 'w["issues"]["5"]["body"]=None' "exactly one yaml block"
  ng 'del w["pulls"]["7"]' "the API answered 404"
  ng 'del w["events"]["5"]' "the API answered 404"
  ng 'w["events"]["5"]={"not":"a list"}' "unexpected answer"
  ng 'del w["events"]["5"][1]["created_at"]' "the field 'created_at'"
  ng 'w["events"]["5"][1]["created_at"]="yesterday"' "not a time"
  ng 'del w["graphql"]' "the API answered 404"
  ng 'w["graphql"]={"errors":[{"message":"x"}]}' "failed"
  ng 'w["graphql"]={"data":{"repository":{"issue":{}}}}' "the field 'lastEditedAt'"
  ng 'w["graphql"]={"data":{"repository":{"issue":{"lastEditedAt":"later"}}}}' "not a time"
  ng 'w["graphql"]={"data":{"repository":None}}' "unexpected type"
}

@test "7b) answers that are failures or not JSON fail, and the body of a failure is not copied to the log" {
  local mode
  for mode in pull500 pull_not_json pull_redirect issue500 issue_not_json events500 events_not_json graphql500 graphql_not_json; do
    echo "$mode" > "$SRV/mode"
    go
    echo "$mode: $status"
    [ "$status" -eq 1 ]
    [[ "$output$stderr" != *"$MARKER"* ]]
    [[ "$output$stderr" != *"$FAKE_TOKEN"* ]]
  done
}

@test "7c) a redirect is not followed and the token is not sent on" {
  echo pull_redirect > "$SRV/mode"
  go
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"the API answered 302"* ]]
  [ "$(wc -l < "$SRV/requests.jsonl")" -eq 1 ]
}

@test "7d) the list of events that never ends fails, after ten pages" {
  echo events_endless > "$SRV/mode"
  go
  echo "$stderr"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"does not end within 10 pages"* ]]
  run grep -c '/events' "$SRV/requests.jsonl"
  [ "$output" = "10" ]
}

@test "7e) a long list is read to its end: the approval is on the third page" {
  world 'a=w["events"]["5"][1]; pad=[{"id":1000+i,"event":"commented","created_at":"2026-12-01T10:01:00Z"} for i in range(230)]; w["events"]["5"]=pad+[a]'
  go
  echo "$stderr"
  [ "$status" -eq 0 ]
  run grep -c 'page=3' "$SRV/requests.jsonl"
  [ "$output" = "1" ]
  # exactly one full page and then an empty one
  world 'a=w["events"]["5"][1]; pad=[{"id":1000+i,"event":"commented","created_at":"2026-12-01T10:01:00Z"} for i in range(99)]; w["events"]["5"]=pad+[a]'
  : > "$SRV/requests.jsonl"
  go
  [ "$status" -eq 0 ]
  run grep -c 'page=2' "$SRV/requests.jsonl"
  [ "$output" = "1" ]
}

@test "8) the yaml block: none, two, not closed, repeated keys, an alias, another id, no criteria fail" {
  local pre='w["issues"]["5"]["body"]='
  ng "${pre}\"just text\"" "exactly one yaml block"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\ncriteria: [a]\n\`\`\`\nand\n\`\`\`yaml\nid: ctr_5\ncriteria: [a]\n\`\`\`\n\"" "exactly one yaml block"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\ncriteria: [a]\n\"" "is not closed"
  ng "${pre}\"\`\`\`yaml title\nid: ctr_5\ncriteria: [a]\n\`\`\`\n\"" "exactly one yaml block"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\nid: ctr_5\ncriteria: [a]\n\`\`\`\n\"" "cannot be read strictly"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\nx: &a [1]\ncriteria: *a\n\`\`\`\n\"" "cannot be read strictly"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\ncriteria: [a]\n---\nid: ctr_5\n\`\`\`\n\"" "cannot be read strictly"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\ncriteria: [a\n\`\`\`\n\"" "cannot be read strictly"
  ng "${pre}\"\`\`\`yaml\n- id: ctr_5\n\`\`\`\n\"" "not a mapping"
  ng "${pre}\"\`\`\`yaml\nid: ctr_6\ncriteria: [a]\n\`\`\`\n\"" "is not ctr_5"
  ng "${pre}\"\`\`\`yaml\nid: 5\ncriteria: [a]\n\`\`\`\n\"" "is not ctr_5"
  ng "${pre}\"\`\`\`yaml\ncriteria: [a]\n\`\`\`\n\"" "is not ctr_5"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\ncriteria: []\n\`\`\`\n\"" "no list of criteria"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\n\`\`\`\n\"" "no list of criteria"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\ncriteria: text\n\`\`\`\n\"" "no list of criteria"
  ng "${pre}\"\`\`\`yaml\nid: ctr_5\ncriteria: [a]\nok: yes\n\`\`\`\n\"" "cannot be read strictly"
}

@test "9) the head: another commit, a fork, a deleted fork, or another repository fails" {
  ng 'w["pulls"]["7"]["head"]["sha"]="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' "no longer the commit of this run"
  ng 'w["pulls"]["7"]["head"]["repo"]={"id":99,"full_name":"someone/fake-repo"}' "from a fork"
  ng 'w["pulls"]["7"]["head"]["repo"]["id"]=99' "from a fork"
  ng 'w["pulls"]["7"]["head"]["repo"]["full_name"]="someone/fake-repo"' "from a fork"
  ng 'w["pulls"]["7"]["head"]["repo"]=None' "the field 'repo'"
  ng 'w["pulls"]["7"]["base"]["repo"]["full_name"]="other-owner/other"' "from a fork"
  ng 'w["pulls"]["7"]["head"]["sha"]="not-a-sha"' "not a commit id"
  ng 'w["pulls"]["7"]["number"]=8' "not this pull request"
}

@test "10) what the run is given must be sound: token, event file, repository, API address" {
  go GH_TOKEN=
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"GH_TOKEN is not given"* ]]
  go GH_TOKEN="a b"
  [ "$status" -eq 1 ]
  go GITHUB_EVENT_PATH="$WORK/none.json"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"event file cannot be read"* ]]
  printf '{"pull_request":' > "$WORK/bad_event.json"
  go GITHUB_EVENT_PATH="$WORK/bad_event.json"
  [ "$status" -eq 1 ]
  event_file 'e["pull_request"]["head"]["sha"]="zz"'
  go
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"not a commit id"* ]]
  event_file 'del e["pull_request"]'
  go
  [ "$status" -eq 1 ]
  go GITHUB_REPOSITORY=nonsense
  [ "$status" -eq 1 ]
  go GITHUB_REPOSITORY_OWNER=
  [ "$status" -eq 1 ]
  go GITHUB_REPOSITORY_OWNER=other-owner
  [ "$status" -eq 1 ]
  go GITHUB_HEAD_REF=
  [ "$status" -eq 1 ]
  go GITHUB_API_URL=ftp://example.invalid
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"not an http(s) address"* ]]
}

@test "10b) a wrong token is refused by the API, and an API that cannot be reached fails" {
  go GH_TOKEN=some-other-token-value
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"the API answered 401"* ]]
  [[ "$output$stderr" != *"some-other-token-value"* ]]
  go GITHUB_API_URL=http://127.0.0.1:1
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not be reached"* ]]
}

@test "10c) a proxy in the environment is not used and the answer is read as it is" {
  go http_proxy=http://127.0.0.1:1 HTTP_PROXY=http://127.0.0.1:1 https_proxy=http://127.0.0.1:1
  echo "$stderr"
  [ "$status" -eq 0 ]
}

@test "11) the script is executable, parses, and holds no expression of the workflow language or a local path" {
  [ -x "$SCRIPT" ]
  run git -C "$REPO" ls-files -s -- templates/factory-product/repo/scripts/ci/contract-of-pr.sh
  # (not yet committed in the first run of this file: only the mode on disk is held then)
  [ -z "$output" ] || [[ "$output" == 100755* ]]
  run grep -nE '\$\{\{|/ho''me/' "$SCRIPT" "$BATS_TEST_DIRNAME/contract_of_pr_fake_api.py"
  [ "$status" -eq 1 ]
  run bash -n "$SCRIPT"
  [ "$status" -eq 0 ]
}

# ------------------------------------------------------------ the standing approval of a dependency contract
# The good pair of tests/factory/standing_contract_cases.yaml: the pull request 7 of the dependency contract 5, which
# names the standing contract 40. Contract 5 has no approval of its own here (no label, no event, no edit to ask for),
# so a script that looked for one would fail. CASE (JSON) is one case of the table, applied to the pair.
PAIR_PY=$(cat <<'PY'
import copy, os, yaml

criteria = [
    {"id": "C1", "rule": "Only the lock files change", "verify": "command", "run": "echo one"},
    {"id": "C2", "rule": "The tests pass", "verify": "command", "rerun": False, "rerun_reason": "ci runs them"},
]
S = {"id": "ctr_40", "product": "fake-repo", "standing_for": "deps_only", "criteria": copy.deepcopy(criteria),
     "scope": {"allow": ["composer.lock", "fixtures/laravel-app/composer.lock"], "deny": [".github/**"]}}
D = {"id": "ctr_5", "product": "fake-repo", "standing_approval": 40, "criteria": copy.deepcopy(criteria)}
case = json.loads(os.environ.get("CASE") or "{}")
sc, dc = case.get("standing", {}), case.get("dependency", {})
for doc, change in ((S, sc), (D, dc)):
    for key, value in change.get("set", {}).items():
        doc[key] = 5 if value == "self" else value
    for key in change.get("drop", []):
        del doc[key]
edit = dc.get("criteria")
if edit == "one_letter":
    D["criteria"][0]["rule"] += "."
elif edit == "reordered":
    D["criteria"].reverse()
elif edit == "added":
    D["criteria"].append({"id": "C3", "rule": "More", "verify": "command", "run": "true"})
elif edit is not None:
    raise SystemExit("unknown criteria change")

approval = {"id": 201, "event": "labeled", "created_at": "2026-12-01T10:05:00Z", "label": {"name": "approved"},
            "actor": {"login": "fake-owner", "type": "User"}, "performed_via_github_app": None}
w["events"] = {"40": [approval]}
del w["graphql"]
edited = {None: None, "before": "2026-12-01T10:04:59Z", "same_second": "2026-12-01T10:05:00Z",
          "after": "2026-12-01T10:05:01Z"}[sc.get("edited")]
w["graphql_of"] = {"40": {"data": {"repository": {"issue": {"lastEditedAt": edited}}}}}
how = sc.get("approval")
if how == "removed":
    w["events"]["40"].append(dict(approval, id=202, event="unlabeled", created_at="2026-12-01T10:06:00Z"))
elif how == "bot":
    approval["actor"]["type"] = "Bot"
elif how == "app":
    approval["performed_via_github_app"] = {"id": 3}
elif how == "other_user":
    approval["actor"]["login"] = "someone-else"
elif how is not None:
    raise SystemExit("unknown approval change")


def body(doc):
    return "# Contract\n\n```yaml\n" + yaml.safe_dump(doc, sort_keys=False) + "```\n"


w["issues"]["5"]["labels"] = [{"name": "contract"}]
w["issues"]["5"]["body"] = body(D)
w["issues"]["40"] = {"number": 40, "state": "open", "body": body(S),
                     "repository_url": w["issues"]["5"]["repository_url"],
                     "labels": [{"name": n} for n in sc.get("labels", ["contract", "approved"])]}
issue = sc.get("issue")
if issue == "missing":
    del w["issues"]["40"]
elif issue == "pull_request":
    w["issues"]["40"]["pull_request"] = {"url": "x"}
elif issue == "closed":
    w["issues"]["40"]["state"] = "closed"
elif issue is not None:
    raise SystemExit("unknown issue change")

allowed = S.get("scope", {}).get("allow", [])
w["files"] = {"7": [{"filename": p, "status": "modified"} for p in allowed]}
w["pulls"]["7"]["changed_files"] = len(allowed)
PY
)

# pair <python statements>: the good pair, changed by the statements (w, and S, D and body() of the pair)
pair() {
  world "import json
$PAIR_PY
$1"
}

# pair_ng <python statements> <text of the reason>
pair_ng() {
  pair "$1"
  go
  if [ "$status" -ne 1 ]; then
    echo "expected a failure for: $1 (status $status)"
    echo "$output"
    return 1
  fi
  if [[ "$stderr" != *"$2"* ]]; then
    echo "expected the reason '$2' for: $1"
    echo "$stderr"
    return 1
  fi
}

# files <path>[:<status>] ...: the python that sets these files of the pull request, and as many changed_files
files() {
  local code='w["files"]["7"]=[]' item state
  for item in "$@"; do
    state=modified
    [[ "$item" == *:* ]] && state=${item##*:}
    code+="; w['files']['7'].append({'filename': '${item%%:*}', 'status': '$state'})"
  done
  printf '%s' "$code; w['pulls']['7']['changed_files']=len(w['files']['7'])"
}

@test "12) every case of the shared table of a standing approval gives the answer the table says" {
  local table="$BATS_TEST_DIRNAME/standing_contract_cases.yaml" name expect case_json want rows=0 bad=0
  python3 -c 'import json,sys,yaml
for c in yaml.safe_load(open(sys.argv[1]))["cases"]:
    assert c["expect"] in ("pass","stop") and set(c) <= {"name","standing","dependency","expect"}, c
    print(c["name"], c["expect"], json.dumps(c), sep="\t")' "$table" > "$WORK/cases.tsv"
  while IFS=$'\t' read -r name expect case_json; do
    export CASE="$case_json"
    pair ''
    go
    want=1
    [ "$expect" = pass ] && want=0
    echo "$name: $expect, status $status $stderr"
    [ "$status" -eq "$want" ] || { echo "WRONG $name"; bad=$((bad + 1)); }
    rows=$((rows + 1))
  done < "$WORK/cases.tsv"
  unset CASE
  echo "rows=$rows bad=$bad"
  [ "$bad" -eq 0 ]
  [ "$rows" -eq "$(grep -c '^  - {name:' "$table")" ]
  [ "$rows" -ge 27 ]
}

@test "13) a dependency contract passes on the approval of the standing contract, and hands on the same fields" {
  pair ''
  go
  echo "$stderr"
  [ "$status" -eq 0 ]
  [ "$(json_field applicable)" = "true" ]
  [ "$(json_field contract_number)" = "5" ]
  [[ "$(json_field contract_yaml)" == "id: ctr_5"* ]]
  run python3 -c 'import json,sys; print(sorted(json.loads(sys.argv[1])))' "$output"
  [ "$output" = "['applicable', 'base_sha', 'contract_number', 'contract_yaml', 'head_sha', 'pr_body', 'pr_number']" ]
  # the dependency contract's own approval is not asked for; the head is read again after the files
  run grep -c '/issues/5/events' "$SRV/requests.jsonl"
  [ "$output" = "0" ]
  run python3 -c 'import json,sys
rows=[json.loads(l) for l in open(sys.argv[1])]
assert all(r["method"]=="GET" or r["path"]=="/graphql" for r in rows), rows
assert rows[-2]["path"].endswith("/pulls/7/files") and rows[-1]["path"].endswith("/pulls/7"), rows[-2:]' "$SRV/requests.jsonl"
  [ "$status" -eq 0 ]
  # only one of the two lock files changes
  pair "$(files composer.lock)"
  go
  [ "$status" -eq 0 ]
  # an approval of the dependency contract itself changes nothing: the standing contract still decides
  export CASE='{"standing": {"approval": "removed"}}'
  pair_ng 'w["issues"]["5"]["labels"].append({"name":"approved"})' "the approval of the standing contract was removed"
  unset CASE
}

@test "13b) why a standing approval does not hold is said" {
  pair_ng 'w["issues"]["5"]["labels"]=[]' "the contract issue does not have the 'contract' label"
  pair_ng 'D["standing_approval"]=5; w["issues"]["5"]["body"]=body(D)' "not the number of another issue"
  pair_ng 'D["after_merge"]=["x"]; w["issues"]["5"]["body"]=body(D)' "cannot have after_merge"
  pair_ng 'del w["issues"]["40"]' "the standing contract: the API answered 404"
  pair_ng 'w["issues"]["40"]["number"]=41' "not the standing contract issue"
  pair_ng 'w["issues"]["40"]["repository_url"]="http://127.0.0.1/repos/other-owner/fake-repo"' "the standing contract issue does not belong"
  pair_ng 'w["issues"]["40"]["state"]="closed"' "the standing contract issue is not open"
  pair_ng 'w["issues"]["40"]["labels"]=[{"name":"contract"}]' "the standing contract issue does not have the 'approved' label"
  pair_ng 'w["issues"]["40"]["labels"].append({"name":"escalated"})' "the standing contract issue has the 'escalated' label"
  pair_ng 'w["events"]["40"]=[]' "no event shows who approved the standing contract"
  pair_ng 'w["events"]["40"][0]["actor"]["type"]="Bot"' "the approval of the standing contract was not added by the owner"
  pair_ng 'w["events"]["40"][0]["performed_via_github_app"]={"id":1}' "the approval of the standing contract was added through a GitHub App"
  pair_ng 'w["graphql_of"]["40"]["data"]["repository"]["issue"]["lastEditedAt"]="2026-12-01T10:05:00Z"' "edited in the second of its approval"
  pair_ng 'w["graphql_of"]["40"]["data"]["repository"]["issue"]["lastEditedAt"]="2026-12-01T10:05:01Z"' "the standing contract was edited after the approval"
  pair_ng 'w["graphql_of"]["40"]={"errors":[{"message":"x"}]}' "the query for the last edit failed"
  pair_ng 'w["issues"]["40"]["body"]="no yaml"' "exactly one yaml block"
  pair_ng 'S["id"]="ctr_41"; w["issues"]["40"]["body"]=body(S)' "is not ctr_40"
  pair_ng 'del S["standing_for"]; w["issues"]["40"]["body"]=body(S)' "not a standing contract"
  pair_ng 'del S["product"]; del D["product"]; w["issues"]["40"]["body"]=body(S); w["issues"]["5"]["body"]=body(D)' "not one of the same product"
  # the same value of another type is not the same text
  pair_ng 'S["criteria"][0]["timeout_minutes"]=1; D["criteria"][0]["timeout_minutes"]=True; w["issues"]["40"]["body"]=body(S); w["issues"]["5"]["body"]=body(D)' "the criteria are not those"
}

@test "14) only modified lock files that the standing contract lists may change" {
  local lock=composer.lock
  pair_ng "$(files $lock src/Kernel.php)" "not one the standing contract allows"
  pair_ng "$(files src/Kernel.php)" "not one the standing contract allows"
  pair_ng "$(files other/composer.lock)" "not one the standing contract allows"
  pair_ng "$(files $lock:added)" "only modified files"
  pair_ng "$(files $lock:removed)" "only modified files"
  pair_ng "$(files $lock:renamed)" "only modified files"
  pair_ng "$(files $lock:changed)" "only modified files"
  pair_ng "$(files $lock $lock)" "listed twice"
  pair_ng "$(files)" "is not complete"
  pair_ng 'w["pulls"]["7"]["changed_files"]=3' "is not complete"
  pair_ng 'w["pulls"]["7"]["changed_files"]=1' "is not complete"
  pair_ng 'del w["pulls"]["7"]["changed_files"]' "the field 'changed_files'"
  pair_ng 'del w["files"]["7"][0]["status"]' "the field 'status'"
  pair_ng 'del w["files"]["7"]' "the API answered 404"
  pair_ng 'w["files"]["7"]={"not":"a list"}' "unexpected answer"
}

@test "14b) a head that moves while the files are read, and files that cannot be read, fail" {
  local mode
  pair_ng 'w["pulls_later"]={"7": copy.deepcopy(w["pulls"]["7"])}; w["pulls_later"]["7"]["head"]["sha"]="b"*40' "moved while its files were read"
  for mode in files500 files_not_json; do
    pair ''
    echo "$mode" > "$SRV/mode"
    go
    echo "$mode: $status $stderr"
    [ "$status" -eq 1 ]
    [[ "$output$stderr" != *"$MARKER"* ]]
  done
}

@test "14c) the scope of the standing contract lists plain paths of lock files only, whatever it was approved with" {
  local allow
  for allow in '["*"]' '["**/composer.lock"]' '["composer.*"]' '["fixtures/*/composer.lock"]' '["composer.lock","src/Kernel.php"]' \
    '["composer.json"]' '["package.json"]' '["yarn.lock"]' '["/composer.lock"]' '["a/../composer.lock"]' '["./composer.lock"]' \
    '["composer.lock/"]' '[1]' '[]' '"composer.lock"'; do
    pair "S['scope']['allow']=$allow; w['issues']['40']['body']=body(S); $(files composer.lock)"
    go
    echo "$allow: $status $stderr"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"of the standing contract"* || "$stderr" == *"the standing contract has no list"* ]]
  done
  pair_ng 'del S["scope"]; w["issues"]["40"]["body"]=body(S)' "no list of allowed files"
}

@test "14d) a long list of files is read to its end" {
  local many='names=["d%d/composer.lock" % i for i in range(100)]+["composer.lock"]; S["scope"]["allow"]=names; w["issues"]["40"]["body"]=body(S); w["files"]["7"]=[{"filename":n,"status":"modified"} for n in names]; w["pulls"]["7"]["changed_files"]=101'
  pair "$many"
  go
  echo "$stderr"
  [ "$status" -eq 0 ]
  run grep -c '/pulls/7/files.*page=2' "$SRV/requests.jsonl"
  [ "$output" = "1" ]
  pair_ng "$many"'; w["files"]["7"][100]["filename"]="src/Kernel.php"' "not one the standing contract allows"
}

# gh_output: run the script with --github-output into a new file.
gh_output() {
  : > "$WORK/gh_output"
  run --separate-stderr env -i PATH="$PATH" \
    GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$WORK/event.json" GITHUB_HEAD_REF=ctr-5-thing \
    GITHUB_REPOSITORY=fake-owner/fake-repo GITHUB_REPOSITORY_OWNER=fake-owner \
    GITHUB_API_URL="http://127.0.0.1:$PORT" GH_TOKEN="$FAKE_TOKEN" "$@" bash "$SCRIPT" --github-output "$WORK/gh_output"
}

@test "14e) the lock files of Go and npm can be listed by a standing contract as well" {
  local lock
  for lock in go.mod go.sum package-lock.json tools/go.mod web/package-lock.json; do
    pair "S['scope']['allow']=['$lock']; w['issues']['40']['body']=body(S); $(files "$lock")"
    go
    echo "$lock: $status $stderr"
    [ "$status" -eq 0 ]
  done
}

@test "14f) --github-output says whether a standing approval is named" {
  pair ''
  gh_output
  [ "$status" -eq 0 ]
  [ "$(grep '^standing=' "$WORK/gh_output")" = "standing=true" ]
  # a contract with its own approval
  world ''
  gh_output
  [ "$status" -eq 0 ]
  [ "$(grep '^standing=' "$WORK/gh_output")" = "standing=false" ]
  # nothing to check: a push, and a pull request that is not about a contract
  gh_output GITHUB_EVENT_NAME=push
  [ "$status" -eq 0 ]
  [ "$(grep '^standing=' "$WORK/gh_output")" = "standing=false" ]
  world 'w["pulls"]["7"]["head"]["ref"]="docs-thing"'
  gh_output GITHUB_HEAD_REF=docs-thing
  [ "$status" -eq 0 ]
  [ "$(grep '^standing=' "$WORK/gh_output")" = "standing=false" ]
  # a failure writes no word at all
  pair 'del w["issues"]["40"]'
  gh_output
  [ "$status" -eq 1 ]
  [ ! -s "$WORK/gh_output" ]
}

@test "15) a standing contract is never the contract of a pull request, approved or not" {
  # the branch ctr-40-... and "Closes #40", with any file
  local as_work='w["pulls"]["7"]["head"]["ref"]="ctr-40-anything"; w["pulls"]["7"]["body"]="Closes #40\n"; w["files"]["7"]=[{"filename":"src/Kernel.php","status":"modified"}]; w["pulls"]["7"]["changed_files"]=1'
  pair "$as_work"
  go GITHUB_HEAD_REF=ctr-40-anything
  echo "the standing contract as work: status $status $output $stderr"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"a standing contract is not the contract of a pull request"* ]]
  # it is said before anything about its approval or about the other key
  pair "$as_work"'; w["events"]["40"]=[]; S["standing_approval"]=5; w["issues"]["40"]["body"]=body(S)'
  go GITHUB_HEAD_REF=ctr-40-anything
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"a standing contract is not the contract of a pull request"* ]]
  pair_ng 'D["standing_for"]="deps_only"; w["issues"]["5"]["body"]=body(D)' "a standing contract is not the contract"
  # a contract with its own approval and standing_for is stopped as well
  ng 'w["issues"]["5"]["body"]=w["issues"]["5"]["body"].replace("id: ctr_5\n","id: ctr_5\nstanding_for: deps_only\n")' "a standing contract is not the contract"
}

@test "16) a contract without standing_approval is read as before: its own approval, and no file of the pull request" {
  go
  [ "$status" -eq 0 ]
  run grep -c '/files' "$SRV/requests.jsonl"
  [ "$output" = "0" ]
  run grep -c '/issues/5/events' "$SRV/requests.jsonl"
  [ "$output" = "1" ]
  # the reasons about its approval are written as before
  ng 'w["events"]["5"][1]["performed_via_github_app"]={"id":3}' "contract-of-pr: the approval was added through a GitHub App"
  ng 'w["events"]["5"][1]["actor"]={"login":"x","type":"User"}' "contract-of-pr: the approval was not added by the owner"
}
