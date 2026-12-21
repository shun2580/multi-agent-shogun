#!/usr/bin/env bats
# Tests for templates/factory-product/repo/scripts/ci/contract-of-pr.sh against a fake GitHub API on 127.0.0.1.
# Nothing here reaches the real API, a real token or the network. Work files live in the temporary directory of bats, outside the repository.
#
# The world of one test is a python dict `w` (pulls, issues, events, graphql) that a small python snippet changes
# before the script runs; the fake API answers from it.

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
  [ "$(wc -l < "$WORK/gh_output")" -eq 2 ]
  [ "$(sed -n 1p "$WORK/gh_output")" = "applicable=true" ]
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
