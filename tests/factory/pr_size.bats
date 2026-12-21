#!/usr/bin/env bats
# Tests for scripts/factory/pr-size, the script that counts in advance what the contract job of a product counts.
#
# Nothing here reaches GitHub or the network: GET requests go to a fake gh-factory that answers from files, and the
# comparison with the product template runs templates/factory-product/repo/scripts/ci/contract-of-pr.sh against the
# fake API on 127.0.0.1 (tests/factory/contract_of_pr_fake_api.py). Inputs are made in setup (no fixture files).
# Work files live in a git-ignored directory of this repository.

bats_require_minimum_version 1.5.0

FAKE_TOKEN="fake-read-token-3f9a7c21d0"
HEAD_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
BASE_SHA="cccccccccccccccccccccccccccccccccccccccc"

setup_file() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  export REPO
  TOOL="$REPO/scripts/factory/pr-size"
  TEMPLATE="${CONTRACT_OF_PR_UNDER_TEST:-$REPO/templates/factory-product/repo/scripts/ci/contract-of-pr.sh}"
  export TOOL TEMPLATE
  # the per-file temporary directory of bats: bats removes it when the run ends
  WORK="$(mktemp -d "$BATS_FILE_TMPDIR/run.XXXXXX")"
  export WORK
  SRV="$WORK/srv"
  export SRV
  mkdir -p "$SRV"
  : > "$SRV/requests.jsonl"
  : > "$SRV/mode"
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
  CASE="$WORK/case_$BATS_TEST_NUMBER"
  mkdir -p "$CASE/answers"
  export CASE
  # a fake gh-factory: answers a GET from a file named after the path; a missing file is a failed GET
  cat > "$CASE/fake-gh" <<'FAKEGH'
#!/usr/bin/env bash
# usage: fake-gh <project> api --method GET <path>
printf '%s\n' "$*" >> "$CASE/gh.log"
[ "$2" = "api" ] && [ "$3" = "--method" ] && [ "$4" = "GET" ] || exit 64
name="$(printf '%s' "$5" | tr '/' '_')"
[ -f "$CASE/answers/$name" ] || exit 1
cat "$CASE/answers/$name"
FAKEGH
  chmod +x "$CASE/fake-gh"
  cat > "$CASE/projects.yaml" <<'REGISTRY'
projects:
  - id: fake-prod
    remote: "https://github.com/fake-owner/fake-repo.git"
    factory: true
REGISTRY
  export SHOGUN_PR_SIZE_GH="$CASE/fake-gh"
  export SHOGUN_FACTORY_REGISTRY="$CASE/projects.yaml"
}

# mkinput <body bytes about> <yaml filler lines>: writes $CASE/body.txt (the description) and $CASE/issue.md (the contract
# issue body) with characters that the JSON has to escape and that are more than one byte long.
mkinput() {
  python3 - "$CASE" "$1" "$2" <<'PY'
import sys

case, body_size, filler = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
unit = "line with \"quotes\", a back\\slash, a\ttab, 日本語の文, and an emoji 🙂\r\n"
body = "## Summary\n\nChanges one thing.\n\n## Contract\n\nCloses #5\n\n"
while len(body.encode("utf-8")) < body_size:
    body += unit
yaml = "id: ctr_5\nproduct: fake-repo\ncriteria:\n  - id: C1\n    rule: The thing works.\n    verify: command\n    run: |-\n      echo hello\n"
for i in range(filler):
    yaml += "  # 補足 %d: a comment line with \"quotes\"\n" % i
issue = "# Contract 5\n\n```yaml\n" + yaml + "```\n\nMore text.\n"
with open(case + "/body.txt", "w", encoding="utf-8", newline="") as handle:
    handle.write(body)
with open(case + "/issue.md", "w", encoding="utf-8", newline="") as handle:
    handle.write(issue)
PY
}

# room: the room of the last line of the output
room_of() { printf '%s\n' "$output" | tail -n 1 | sed -n 's/.* room=\(-\{0,1\}[0-9]*\) .*/\1/p'; }
field_of() { printf '%s\n' "$output" | tail -n 1 | sed -n "s/.* $1=\\([0-9]*\\) .*/\\1/p"; }

@test "1) a small description and contract: exit 0 and the fixed last line" {
  mkinput 2000 0
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/issue.md"
  [ "$status" -eq 0 ]
  last="$(printf '%s\n' "$output" | tail -n 1)"
  [[ "$last" =~ ^pr-size:\ body=[0-9]+\ yaml=[0-9]+\ line=[0-9]+\ output=[0-9]+\ limit=100000\ room=[0-9]+\ verdict=ok\ EXIT=0$ ]]
  [ "$(room_of)" -ge 20000 ]
}

@test "2) room of 10000 to 19999: exit 5, a warning, verdict warn" {
  mkinput 62000 0
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/issue.md"
  [ "$status" -eq 5 ]
  r="$(room_of)"
  [ "$r" -ge 10000 ] && [ "$r" -lt 20000 ]
  [[ "$output" == *"WARNING"* ]]
  [[ "$output" == *"verdict=warn EXIT=5" ]]
}

@test "3) room under 10000: exit 1, the pull request is not to be opened" {
  mkinput 70000 0
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/issue.md"
  [ "$status" -eq 1 ]
  r="$(room_of)"
  [ "$r" -ge 0 ] && [ "$r" -lt 10000 ]
  [[ "$output" == *"NOT ENOUGH ROOM"* ]]
  [[ "$output" == *"verdict=shrink EXIT=1" ]]
}

@test "4) a description over the limit: exit 1 and a room below zero" {
  mkinput 90000 0
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/issue.md"
  [ "$status" -eq 1 ]
  [ "$(room_of)" -lt 0 ]
  [[ "$output" == *"verdict=shrink EXIT=1" ]]
}

@test "5) no yaml block, two yaml blocks or an open block: exit 3, never counted as passed" {
  mkinput 2000 0
  printf '# Contract 5\n\nNo block here.\n' > "$CASE/none.md"
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/none.md"
  [ "$status" -eq 3 ]
  [[ "$output" == *"verdict=unreadable EXIT=3" ]]
  cat "$CASE/issue.md" "$CASE/issue.md" > "$CASE/two.md"
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/two.md"
  [ "$status" -eq 3 ]
  printf '# Contract 5\n\n```yaml\nid: ctr_5\n' > "$CASE/open.md"
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/open.md"
  [ "$status" -eq 3 ]
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/missing.txt" --contract-file="$CASE/issue.md"
  [ "$status" -eq 3 ]
  printf '\xff\xfe not utf-8' > "$CASE/bad.txt"
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/bad.txt" --contract-file="$CASE/issue.md"
  [ "$status" -eq 3 ]
}

@test "6) a wrong way of calling: exit 2" {
  mkinput 2000 0
  run --separate-stderr python3 "$TOOL"
  [ "$status" -eq 2 ]
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt"
  [ "$status" -eq 2 ]
  run --separate-stderr python3 "$TOOL" --nonsense
  [ "$status" -eq 2 ]
  run --separate-stderr python3 "$TOOL" fake-prod notanumber
  [ "$status" -eq 2 ]
  run --separate-stderr python3 "$TOOL" fake-prod 7 --body-file="$CASE/body.txt"
  [ "$status" -eq 2 ]
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/issue.md" --pr-number=x
  [ "$status" -eq 2 ]
  run --separate-stderr python3 "$TOOL" fake-prod --body-file="$CASE/body.txt"
  [ "$status" -eq 2 ]
  [[ "$output" == *"verdict=usage EXIT=2" ]]
}

@test "7) the count equals the output of the template contract-of-pr.sh on the same input" {
  local size filler
  for size in 3000 40000 66000; do
    for filler in 0 400; do
      mkinput "$size" "$filler"
      python3 - "$CASE" "$SRV/world.json" "$PORT" "$HEAD_SHA" "$BASE_SHA" <<'PY'
import json
import sys

case, path, port, head, base = sys.argv[1:6]
repo = {"id": 11, "full_name": "fake-owner/fake-repo"}
with open(case + "/body.txt", encoding="utf-8", newline="") as handle:
    body = handle.read()
with open(case + "/issue.md", encoding="utf-8", newline="") as handle:
    issue = handle.read()
w = {
    "pulls": {"7": {
        "number": 7, "state": "open", "title": "A change", "body": body,
        "user": {"login": "fake-owner", "type": "User"},
        "head": {"sha": head, "ref": "ctr-5-thing", "repo": dict(repo)},
        "base": {"sha": base, "ref": "main", "repo": dict(repo)},
    }},
    "issues": {"5": {
        "number": 5, "state": "open", "body": issue,
        "repository_url": "http://127.0.0.1:%s/repos/fake-owner/fake-repo" % port,
        "labels": [{"name": "contract"}, {"name": "approved"}],
    }},
    "events": {"5": [
        {"id": 101, "event": "labeled", "created_at": "2026-12-01T10:05:00Z", "label": {"name": "approved"},
         "actor": {"login": "fake-owner", "type": "User"}, "performed_via_github_app": None},
    ]},
    "graphql": {"data": {"repository": {"issue": {"lastEditedAt": None}}}},
}
with open(path, "w") as handle:
    json.dump(w, handle)
with open(case + "/event.json", "w") as handle:
    json.dump({"pull_request": {"number": 7, "body": "Closes #5", "head": {"sha": head}, "base": {"sha": base}}}, handle)
PY
      : > "$CASE/template_output"
      env -i PATH="$PATH" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$CASE/event.json" GITHUB_HEAD_REF=ctr-5-thing \
        GITHUB_REPOSITORY=fake-owner/fake-repo GITHUB_REPOSITORY_OWNER=fake-owner \
        GITHUB_API_URL="http://127.0.0.1:$PORT" GH_TOKEN="$FAKE_TOKEN" \
        bash "$TEMPLATE" --github-output "$CASE/template_output"
      template_bytes="$(wc -c < "$CASE/template_output")"
      run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/issue.md" \
        --contract-issue=5 --pr-number=7
      [ "$(field_of output)" -eq "$template_bytes" ]
      [ "$(room_of)" -eq "$((100000 - template_bytes))" ]
    done
  done
}

@test "8) a pull request read by number: the branch names the contract, only GET is made" {
  mkinput 5000 0
  python3 - "$CASE" <<'PY'
import json
import sys

case = sys.argv[1]
body = open(case + "/body.txt", encoding="utf-8", newline="").read()
issue = open(case + "/issue.md", encoding="utf-8", newline="").read()
json.dump({"number": 7, "body": body, "head": {"ref": "ctr-5-thing"}}, open(case + "/answers/repos_fake-owner_fake-repo_pulls_7", "w"))
json.dump({"number": 5, "body": issue}, open(case + "/answers/repos_fake-owner_fake-repo_issues_5", "w"))
PY
  run --separate-stderr python3 "$TOOL" fake-prod 7
  [ "$status" -eq 0 ]
  from_pull="$(field_of output)"
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/issue.md" --contract-issue=5 --pr-number=7
  [ "$(field_of output)" -eq "$from_pull" ]
  ! grep -qv -e ' api --method GET repos/fake-owner/fake-repo/' "$CASE/gh.log" || false
  [ "$(wc -l < "$CASE/gh.log")" -eq 2 ]
}

@test "9) the draft form: the body from a file, the contract from a GET" {
  mkinput 5000 0
  python3 - "$CASE" <<'PY'
import json
import sys

case = sys.argv[1]
issue = open(case + "/issue.md", encoding="utf-8", newline="").read()
json.dump({"number": 5, "body": issue}, open(case + "/answers/repos_fake-owner_fake-repo_issues_5", "w"))
PY
  run --separate-stderr python3 "$TOOL" fake-prod --body-file="$CASE/body.txt" --contract-issue=5
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$CASE/gh.log")" -eq 1 ]
}

@test "10) a failed GET, a branch that is not ctr-<N>-<name>, an unknown product: exit 3" {
  mkinput 5000 0
  run --separate-stderr python3 "$TOOL" fake-prod 7
  [ "$status" -eq 3 ]
  python3 - "$CASE" <<'PY'
import json
import sys

case = sys.argv[1]
json.dump({"number": 7, "body": "text", "head": {"ref": "feature-x"}}, open(case + "/answers/repos_fake-owner_fake-repo_pulls_7", "w"))
PY
  run --separate-stderr python3 "$TOOL" fake-prod 7
  [ "$status" -eq 3 ]
  run --separate-stderr python3 "$TOOL" no-such-product 7
  [ "$status" -eq 3 ]
}

@test "11) the form with two files makes no call to gh-factory" {
  mkinput 5000 0
  run --separate-stderr python3 "$TOOL" --body-file="$CASE/body.txt" --contract-file="$CASE/issue.md"
  [ "$status" -eq 0 ]
  [ ! -e "$CASE/gh.log" ]
}
