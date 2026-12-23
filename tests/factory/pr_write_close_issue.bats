#!/usr/bin/env bats
# pr_write_close_issue.bats — tests for 'close-issue' of scripts/factory/pr-write
#
# GitHub is never contacted: a fake 'gh' at the head of PATH keeps the issues, the pull
# requests and the comments of a made-up repository in $FAKE_API, applies the writes to
# them and answers the reads from them, and a fake token issuer stands in for the real one
# behind gh-factory. The registry and the words list are throwaway ones under the
# git-ignored .work/ directory. All names and words are made up.
#
# Run: bats tests/factory/pr_write_close_issue.bats

bats_require_minimum_version 1.5.0

REPO_NAME="example-owner/demo-app"
APP="demo-factory-bot[bot]"

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/pr-write"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_pr_write_close_issue_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/zz-fixture-dir" "$BASE/bin" "$BASE/api"
    export HOME="$BASE/zz-fixture-dir"
    export XDG_CONFIG_HOME="$HOME/.config"

    cat > "$BASE/projects.yaml" <<YAML
projects:
  - id: demo
    path: "$BASE/demo-app"
    factory: true
    remote: "https://github.com/$REPO_NAME.git"
    default_branch: trunk
    app_login: "$APP"
YAML
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"

    printf 'zebrafruit\n' > "$BASE/words.txt"
    export SHOGUN_LEAK_WORDS_FILE="$BASE/words.txt"

    cat > "$BASE/bin/fake-issue-token" <<'SH'
#!/usr/bin/env bash
echo "fake_token_for_tests"
SH
    # fake gh. Every call is logged ($FAKE_API/calls.log). The state is three files:
    #   issues.json (a dict: number -> issue), pulls.json (a list), comments.json (a list)
    #   FAKE_FAIL (in the environment): a list of kinds of call that fail: get, post, patch, and readback (a
    #   read after the PATCH)
    #   change.after: a python statement that changes the issue p of a read after the PATCH
    cat > "$BASE/bin/gh" <<'SH'
#!/usr/bin/env python3
import json, os, sys
api = os.environ["FAKE_API"]
args = sys.argv[1:]
with open(os.path.join(api, "calls.log"), "a") as log:
    log.write(" ".join(args) + "\n")

def path_of(name):
    return os.path.join(api, name)

def fail_if(kind):
    if kind in os.environ.get("FAKE_FAIL", "").split(","):
        sys.stderr.write("gh: Bad Gateway (HTTP 502)\n")
        sys.exit(1)

def load(name):
    return json.load(open(path_of(name)))

def save(name, value):
    json.dump(value, open(path_of(name), "w"))

def answer(value):
    json.dump(value, sys.stdout)
    sys.exit(0)

def unexpected():
    sys.stderr.write("fake gh: unexpected call: %s\n" % " ".join(args))
    sys.exit(64)

repo = "repos/example-owner/demo-app"
site = "https://github.com/example-owner/demo-app"
patched = os.path.exists(path_of("patched"))

if args[:3] == ["api", "--method", "GET"] and len(args) == 4:
    path = args[3]
    fail_if("get")
    if patched:
        fail_if("readback")
    if path.startswith(repo + "/pulls?"):
        query = dict(part.split("=") for part in path.split("?", 1)[1].split("&"))
        if query.get("state") != "all":
            unexpected()
        page, size = int(query["page"]), int(query["per_page"])
        answer(load("pulls.json")[(page - 1) * size: page * size])
    if path.startswith(repo + "/issues/") and "/comments?" in path:
        query = dict(part.split("=") for part in path.split("?", 1)[1].split("&"))
        number = path.split("/")[2 + 1 + 1]
        page, size = int(query["page"]), int(query["per_page"])
        mine = [c for c in load("comments.json") if str(c["issue"]) == number]
        answer(mine[(page - 1) * size: page * size])
    if path.startswith(repo + "/issues/comments/"):
        ident = int(path.rsplit("/", 1)[1])
        for c in load("comments.json"):
            if c["id"] == ident:
                answer(c)
        unexpected()
    if path.startswith(repo + "/issues/"):
        number = path.rsplit("/", 1)[1]
        issues = load("issues.json")
        if number not in issues:
            sys.stderr.write("gh: Not Found (HTTP 404)\n")
            sys.exit(1)
        p = issues[number]
        if patched and number == "5" and os.path.exists(path_of("change.after")):
            exec(open(path_of("change.after")).read())
        answer(p)
    unexpected()

if args[:2] == ["api", "--method"] and args[4:] == ["--input", "-"]:
    method, path = args[2], args[3]
    sent = json.load(sys.stdin)
    with open(path_of("sent.log"), "a") as log:
        log.write(json.dumps([method, path, sent]) + "\n")
    if method == "POST" and path.startswith(repo + "/issues/") and path.endswith("/comments"):
        fail_if("post")
        number = path.split("/")[4]
        comments = load("comments.json")
        ident = 9000 + len(comments) + 1
        comment = {"id": ident, "issue": int(number), "body": sent["body"],
                   "html_url": "%s/issues/%s#issuecomment-%d" % (site, number, ident),
                   "user": {"login": "demo-factory-bot[bot]", "type": "Bot"}}
        comments.append(comment)
        save("comments.json", comments)
        answer(comment)
    if method == "PATCH" and path.startswith(repo + "/issues/"):
        fail_if("patch")
        number = path.rsplit("/", 1)[1]
        issues = load("issues.json")
        issues[number].update(sent)
        save("issues.json", issues)
        open(path_of("patched"), "w").close()
        answer(issues[number])
unexpected()
SH
    chmod +x "$BASE/bin/fake-issue-token" "$BASE/bin/gh"
    export FAKE_API="$BASE/api"
    export PATH="$BASE/bin:$PATH"
    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$BASE/bin/fake-issue-token"
    export SHOGUN_FACTORY_GH_CONFIG_DIR="$BASE/ghcfg"
    [ "$(command -v gh)" = "$BASE/bin/gh" ] || { echo "the fake gh is not first on PATH" >&2; return 1; }

    # the state: issue 5 is the contract to close, issue 7 the contract that started again from it,
    # pull request 12 comes from the branch ctr-7-demo
    python3 - "$FAKE_API" "$APP" "$REPO_NAME" <<'PY'
import json, sys
api, app, name = sys.argv[1:4]
def issue(number, labels):
    return {"number": number, "html_url": "https://github.com/%s/issues/%d" % (name, number),
            "state": "open", "state_reason": None, "title": "A contract", "body": "approved text\r\nline two\n",
            "user": {"login": app, "type": "Bot"}, "labels": [{"name": n} for n in labels]}
def pull(number, ref, state="open", merged_at=None, head_repo=name):
    return {"number": number, "state": state, "merged_at": merged_at,
            "head": {"ref": ref, "repo": {"full_name": head_repo}}, "base": {"repo": {"full_name": name}}}
json.dump({"5": issue(5, ["contract", "approved"]), "7": issue(7, ["contract"])}, open(api + "/issues.json", "w"))
json.dump([pull(12, "ctr-7-demo")], open(api + "/pulls.json", "w"))
json.dump([], open(api + "/comments.json", "w"))
PY
    printf 'The contract was filed again with a smaller scope.\n' > "$BASE/note.md"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# state <python statement> — change the state: i (issues), pl (pulls), cm (comments) are in scope
state() {
    python3 - "$FAKE_API" "$1" <<'PY'
import json, sys
api, change = sys.argv[1:3]
i = json.load(open(api + "/issues.json"))
pl = json.load(open(api + "/pulls.json"))
cm = json.load(open(api + "/comments.json"))
exec(change)
json.dump(i, open(api + "/issues.json", "w"))
json.dump(pl, open(api + "/pulls.json", "w"))
json.dump(cm, open(api + "/comments.json", "w"))
PY
}

# stored <python expression over i, pl, cm>
stored() {
    python3 - "$FAKE_API" "$1" <<'PY'
import json, sys
api, expr = sys.argv[1:3]
i = json.load(open(api + "/issues.json"))
pl = json.load(open(api + "/pulls.json"))
cm = json.load(open(api + "/comments.json"))
print(eval(expr))
PY
}

# close_issue [issue] [superseding] — call the tool, keep stdout and stderr apart
close_issue() {
    run --separate-stderr "$TOOL" demo close-issue "${1:-5}" "${2:-7}" "$BASE/note.md"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

# lines of the call log that are not reads
writes() {
    [ -e "$FAKE_API/calls.log" ] || return 0
    grep -v -- '--method GET' "$FAKE_API/calls.log" || true
}

# stopped <text> — exit 1, an ERROR line, and nothing written to GitHub
stopped() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == "ERROR: pr-write: "* ]]
    [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]
    [[ "$stderr" == *"$1"* ]]
    [ -z "$(writes)" ]
    [ ! -e "$FAKE_API/sent.log" ]
    [ "$(stored 'i["5"]["state"]')" = "open" ]
    [ "$(stored 'len(cm)')" -eq 0 ]
}

# ── the write ─────────────────────────────────────────────────────────────────

@test "close-issue: one comment, then a close with state and state_reason only, then a read back" {
    close_issue
    [ "$status" -eq 0 ]
    [ "$output" = "5 closed not_planned superseded-by=7 comment=https://github.com/$REPO_NAME/issues/5#issuecomment-9001 body-unchanged=yes" ]
    [ -z "$stderr" ]
    # the comment: the note, a blank line, the fixed line
    [ "$(stored 'len(cm)')" -eq 1 ]
    [ "$(stored 'cm[0]["body"]')" = "$(printf 'The contract was filed again with a smaller scope.\n\nSuperseded by #7.')" ]
    # two writes only, in this order; the PATCH holds state and state_reason and nothing else
    [ "$(writes)" = "$(printf 'api --method POST repos/%s/issues/5/comments --input -\napi --method PATCH repos/%s/issues/5 --input -' "$REPO_NAME" "$REPO_NAME")" ]
    [ "$(sed -n 2p "$FAKE_API/sent.log")" = "[\"PATCH\", \"repos/$REPO_NAME/issues/5\", {\"state\": \"closed\", \"state_reason\": \"not_planned\"}]" ]
    # the issue: closed as not planned, the body and the labels as they were
    [ "$(stored 'i["5"]["state"]')" = "closed" ]
    [ "$(stored 'i["5"]["state_reason"]')" = "not_planned" ]
    [ "$(stored 'repr(i["5"]["body"])')" = "'approved text\\r\\nline two\\n'" ]
    [ "$(stored '[l["name"] for l in i["5"]["labels"]]')" = "['contract', 'approved']" ]
    # the other contract is not touched
    [ "$(stored 'i["7"]["state"]')" = "open" ]
}

@test "close-issue: the number of the fixed line is the argument, not a number in the note" {
    printf 'This replaces #99 and not #7.\n' > "$BASE/note.md"
    close_issue
    [ "$status" -eq 0 ]
    [ "$(stored 'cm[0]["body"]')" = "$(printf 'This replaces #99 and not #7.\n\nSuperseded by #7.')" ]
}

@test "close-issue: a pull request that is merged counts, and so does the label in capital letters" {
    state 'pl[0].update(state="closed", merged_at="2026-12-20T10:00:00Z"); i["5"]["labels"] = [{"name": "Contract"}]; i["7"]["labels"] = [{"name": "CONTRACT"}]'
    close_issue
    [ "$status" -eq 0 ]
    [ "$(stored 'i["5"]["state_reason"]')" = "not_planned" ]
}

@test "close-issue: the pull request is found on the second page of the list" {
    state 'pl[:0] = [{"number": 100 + n, "state": "open", "merged_at": None, "head": {"ref": "other-%d" % n, "repo": {"full_name": "example-owner/demo-app"}}, "base": {"repo": {"full_name": "example-owner/demo-app"}}} for n in range(100)]'
    close_issue
    [ "$status" -eq 0 ]
    [ "$(grep -c 'pulls?state=all&per_page=100&page=' "$FAKE_API/calls.log")" -eq 2 ]
}

@test "close-issue: a branch whose name only looks like the contract branch is not it (ctr-70-..., ctr-7 without the dash)" {
    state 'pl[0]["head"]["ref"] = "ctr-70-demo"; pl.append(dict(pl[0], number=13, head={"ref": "ctr-7", "repo": {"full_name": "example-owner/demo-app"}}))'
    close_issue
    stopped "no pull request from a branch 'ctr-7-...' is open or merged"
}

# ── the stops: the superseding contract ───────────────────────────────────────

@test "stop: the superseding contract has no pull request at all" {
    state 'pl.clear()'
    close_issue
    stopped "no pull request from a branch 'ctr-7-...' is open or merged"
}

@test "stop: the pull request of the superseding contract was closed and not merged" {
    state 'pl[0].update(state="closed", merged_at=None)'
    close_issue
    stopped "no pull request from a branch 'ctr-7-...' is open or merged"
}

@test "stop: the pull request with that branch name comes from a fork" {
    state 'pl[0]["head"]["repo"]["full_name"] = "someone-else/demo-app"'
    close_issue
    stopped "no pull request from a branch 'ctr-7-...' is open or merged"
}

@test "stop: the superseding issue does not exist" {
    state 'del i["7"]'
    close_issue
    stopped "GET repos/$REPO_NAME/issues/7 failed"
}

@test "stop: the superseding issue has no contract label" {
    state 'i["7"]["labels"] = [{"name": "bug"}]'
    close_issue
    stopped "the superseding issue #7 does not have the 'contract' label"
}

@test "stop: the superseding issue is a pull request" {
    state 'i["7"]["pull_request"] = {}'
    close_issue
    stopped "#7 is a pull request, not an issue"
}

@test "stop: the superseding number is the number of the issue to close (no GitHub call at all)" {
    close_issue 5 5
    stopped "the superseding issue is the issue to close"
    [ ! -e "$FAKE_API/calls.log" ]
}

# ── the stops: the issue to close ─────────────────────────────────────────────

@test "stop: the issue to close has no contract label" {
    state 'i["5"]["labels"] = [{"name": "approved"}]'
    close_issue
    stopped "issue #5 does not have the 'contract' label"
}

@test "stop: the issue to close is closed already" {
    state 'i["5"]["state"] = "closed"'
    close_issue
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"issue #5 is not open"* ]]
    [ -z "$(writes)" ]
    [ ! -e "$FAKE_API/sent.log" ]
    [ "$(stored 'len(cm)')" -eq 0 ]
}

@test "stop: the issue to close is a pull request" {
    state 'i["5"]["pull_request"] = {}'
    close_issue
    stopped "#5 is a pull request, not an issue"
}

@test "stop: the issue to close was not created by the App" {
    state 'i["5"]["user"] = {"login": "someone", "type": "User"}'
    close_issue
    stopped "issue #5 was not created by $APP"
}

@test "stop: the issue to close does not exist" {
    close_issue 6
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"ERROR: pr-write: GET repos/$REPO_NAME/issues/6 failed"* ]]
    [ -z "$(writes)" ]
}

# ── the stops: the note ───────────────────────────────────────────────────────

@test "stop: an empty note file (no GitHub call at all)" {
    : > "$BASE/note.md"
    close_issue
    stopped "the note file is empty"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stop: a note that the leak gate matches (the matched text is not shown, no GitHub call at all)" {
    printf 'a zebrafruit reason\n' > "$BASE/note.md"
    close_issue
    stopped "the leak gate found"
    [[ "$stderr" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stop: a note of more than 2000 bytes" {
    python3 -c 'print("x" * 2001)' > "$BASE/note.md"
    close_issue
    stopped "the note is longer than 2000 bytes"
}

@test "usage: a missing argument and a number that is not a number are exit 2" {
    run --separate-stderr "$TOOL" demo close-issue 5 7
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"close-issue takes 3 arguments"* ]]
    run --separate-stderr "$TOOL" demo close-issue 5 seven "$BASE/note.md"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"the superseding issue number must be a positive integer"* ]]
    [[ "$stderr" == *"close-issue <issue number> <superseding issue number> <note file>"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

# ── a write that fails half way, and the read back ────────────────────────────

@test "the comment cannot be written: nothing is closed" {
    FAKE_FAIL=post close_issue
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"the write may have been made: check the comments of issue #5"* ]]
    [ "$(stored 'i["5"]["state"]')" = "open" ]
    [ "$(stored 'len(cm)')" -eq 0 ]
}

@test "the comment is written and the close fails: the URL is on stderr, and a second run writes no second comment" {
    FAKE_FAIL=patch close_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"the comment is on the issue: https://github.com/$REPO_NAME/issues/5#issuecomment-9001"* ]]
    [[ "$stderr" == *"the comment is not written twice"* ]]
    [ "$(stored 'len(cm)')" -eq 1 ]
    [ "$(stored 'i["5"]["state"]')" = "open" ]
    # the same command again, with the same note file
    : > "$FAKE_API/calls.log"
    close_issue
    [ "$status" -eq 0 ]
    [ "$output" = "5 closed not_planned superseded-by=7 comment=https://github.com/$REPO_NAME/issues/5#issuecomment-9001 body-unchanged=yes" ]
    [ "$(stored 'len(cm)')" -eq 1 ]
    [ "$(writes)" = "api --method PATCH repos/$REPO_NAME/issues/5 --input -" ]
    [ "$(stored 'i["5"]["state"]')" = "closed" ]
}

@test "a comment of the same text by someone else is not taken as the comment of the App" {
    state 'cm.append({"id": 8000, "issue": 5, "body": "The contract was filed again with a smaller scope.\n\nSuperseded by #7.", "html_url": "https://github.com/example-owner/demo-app/issues/5#issuecomment-8000", "user": {"login": "someone", "type": "User"}})'
    close_issue
    [ "$status" -eq 0 ]
    [ "$(stored 'len(cm)')" -eq 2 ]
    [[ "$output" == *"comment=https://github.com/$REPO_NAME/issues/5#issuecomment-9002 "* ]]
}

@test "read back: a body that is not the body before the close fails and says that the write was made" {
    printf 'p = dict(p, body="another text")\n' > "$FAKE_API/change.after"
    close_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"was closed"* ]]
    [[ "$stderr" == *"not as expected: body (not the body as it was before the close)"* ]]
    [[ "$stderr" == *"the write was made"* ]]
}

@test "read back: a state_reason that is not not_planned fails" {
    printf 'p = dict(p, state_reason="completed")\n' > "$FAKE_API/change.after"
    close_issue
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not as expected: state_reason"* ]]
    [[ "$stderr" == *"the write was made"* ]]
}

@test "read back: a read that fails after the write fails and says that the write was made" {
    FAKE_FAIL=readback close_issue
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"reading it back failed"* ]]
    [[ "$stderr" == *"the write was made"* ]]
    [ "$(stored 'i["5"]["state"]')" = "closed" ]
}
