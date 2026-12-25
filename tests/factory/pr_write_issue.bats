#!/usr/bin/env bats
# pr_write_issue.bats — tests for 'edit-issue-body' of scripts/factory/pr-write
#
# GitHub is never contacted: a fake 'gh' at the head of PATH keeps an issue in
# $FAKE_API/issue.json, applies the writes to it and answers the reads from it,
# and a fake token issuer stands in for the real one behind gh-factory. The
# registry and the words list are throwaway ones under the git-ignored .work/
# directory. All names and words are made up.
#
# Run: bats tests/factory/pr_write_issue.bats

bats_require_minimum_version 1.5.0

REPO_NAME="example-owner/demo-app"
APP="demo-factory-bot[bot]"
ISSUE_URL="https://github.com/example-owner/demo-app/issues/5"

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/pr-write"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_pr_write_issue_test.XXXXXX")"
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
  - id: plain
    path: "$BASE/demo-app"
    factory: false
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
    # fake gh. Every call is logged. The stored issue is $FAKE_API/issue.json.
    #   fail.get / fail.delete / fail.patch / fail.readback: that call fails
    #   stuck.label: DELETE answers but the label stays on the issue
    #   labels.broken: a read after the DELETE (before the PATCH) shows labels that are not a list
    #   change.after: a python statement that changes the object p of a read after the PATCH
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
    if os.path.exists(path_of("fail." + kind)):
        sys.stderr.write("gh: Bad Gateway (HTTP 502)\n")
        sys.exit(1)

def load():
    return json.load(open(path_of("issue.json")))

def save(value):
    json.dump(value, open(path_of("issue.json"), "w"))

def answer(value):
    json.dump(value, sys.stdout)
    sys.exit(0)

def unexpected():
    sys.stderr.write("fake gh: unexpected call: %s\n" % " ".join(args))
    sys.exit(64)

repo = "repos/example-owner/demo-app"

if args[:3] == ["api", "--method", "GET"] and len(args) == 4:
    fail_if("get")
    patched = os.path.exists(path_of("patched"))
    if patched:
        fail_if("readback")
    if args[3] != repo + "/issues/5":
        unexpected()
    p = load()
    if os.path.exists(path_of("deleted")) and not patched and os.path.exists(path_of("labels.broken")):
        p["labels"] = "none"
    if patched and os.path.exists(path_of("change.after")):
        exec(open(path_of("change.after")).read())
    answer(p)

if args[:3] == ["api", "--method", "DELETE"] and len(args) == 4:
    fail_if("delete")
    if args[3] != repo + "/issues/5/labels/approved":
        unexpected()
    p = load()
    open(path_of("deleted"), "w").close()
    if not os.path.exists(path_of("stuck.label")):
        p["labels"] = [l for l in p["labels"] if l["name"] != "approved"]
        save(p)
    answer(p["labels"])

if args[:2] == ["api", "--method"] and args[4:] == ["--input", "-"]:
    method, path = args[2], args[3]
    sent = json.load(sys.stdin)
    with open(path_of("sent.log"), "a") as log:
        log.write(json.dumps(sent) + "\n")
    fail_if("patch")
    if (method, path) == ("PATCH", repo + "/issues/5"):
        p = load()
        p.update(sent)
        save(p)
        open(path_of("patched"), "w").close()
        answer(p)
unexpected()
SH
    chmod +x "$BASE/bin/fake-issue-token" "$BASE/bin/gh"
    export FAKE_API="$BASE/api"
    export PATH="$BASE/bin:$PATH"
    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$BASE/bin/fake-issue-token"
    export SHOGUN_FACTORY_GH_CONFIG_DIR="$BASE/ghcfg"
    [ "$(command -v gh)" = "$BASE/bin/gh" ] || { echo "the fake gh is not first on PATH" >&2; return 1; }

    put_body '## Contract\n\nThe new text.\n'
    issue '"approved"'
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# issue <extra label names, as python list items> [python statement changing p]
# — write the stored issue #5 (labels: contract and the extra ones)
issue() {
    python3 - "$FAKE_API/issue.json" "$1" "${2:-}" "$APP" "$REPO_NAME" "$ISSUE_URL" <<'PY'
import json, sys
path, extra, change, APP, name, url = sys.argv[1:7]
names = ["contract"] + (eval("[" + extra + "]") if extra else [])
p = {"number": 5, "html_url": url, "state": "open", "title": "A contract", "body": "old text",
     "user": {"login": APP, "type": "Bot"},
     "labels": [{"name": n} for n in names]}
exec(change)
json.dump(p, open(path, "w"))
PY
}

# The summary section a contract body must begin with (7 lines: heading, blank, 4 items, blank).
SUMMARY_CONTRACT=$'## 判断のための要約\n\n- **何を変えるか**: 小さな機能を一つ足す。\n- **なぜ**: 使う人が増えたため。\n- **気にすべき点**: 本番には出ない。守りにも個人情報にも触れず、費用も増えない。\n- **直す対象**: なし\n\n'

# The criteria list of a valid contract: a command criterion that carries 'run:' and says why no test holds it.
CRITERIA_OK=$'criteria:\n  - id: C1\n    rule: The script prints ok.\n    verify: command\n    run: echo ok\n    no_test_reason: the command is the check'

# yaml_block <the value of fixes_pr> — the one yaml block a contract body has
yaml_block() {
    printf '\n```yaml\nid: ctr_5\nproduct: demo\nfixes_pr: %s\n%s\n```\n' "$1" "$CRITERIA_OK"
}

# put_body <printf format and arguments> — the body file: the summary section, the printf text, the yaml block
put_body() {
    { printf '%s' "$SUMMARY_CONTRACT"; printf "$@"; yaml_block '[]'; } > "$BASE/body.md"
}

# put_fixes <text of the item 直す対象> <yaml text after 'fixes_pr:'> — a body whose two places are as given
put_fixes() {
    { printf '%s' "$SUMMARY_CONTRACT" | sed "s/^\(- \*\*直す対象\*\*:\).*/\1 $1/"; printf '## 詳細\n'; \
      printf '\n```yaml\nid: ctr_5\nfixes_pr:%s\n%s\n```\n' "$2" "$CRITERIA_OK"; } > "$BASE/body.md"
}

# edit_issue [number] — call the tool, keep stdout and stderr apart
edit_issue() {
    run --separate-stderr "$TOOL" demo edit-issue-body "${1:-5}" "$BASE/body.md"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

# lines of the call log that are not reads
writes() {
    [ -e "$FAKE_API/calls.log" ] || return 0
    grep -v -- '--method GET' "$FAKE_API/calls.log" || true
}

body_sha() {
    python3 - "$BASE/body.md" <<'PY'
import hashlib, sys
t = open(sys.argv[1], encoding="utf-8", newline="").read().replace("\r\n", "\n").rstrip("\n")
print(hashlib.sha256(t.encode("utf-8")).hexdigest())
PY
}

stored() { python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$FAKE_API/issue.json" "$1"; }

# stopped <text> — exit 1, nothing written at all
stopped() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: pr-write: "* ]]
    [[ "$stderr" == *"$1"* ]]
    [ -z "$(writes)" ]
    [ ! -e "$FAKE_API/sent.log" ]
    [ "$(stored 'p["body"]')" = "old text" ]
}

# ── the writes ────────────────────────────────────────────────────────────────

@test "an issue with approved: the label is removed first, then the body is written and read back" {
    edit_issue
    [ "$status" -eq 0 ]
    [ "$output" = "5 $(body_sha) approved-removed=yes" ]
    [ -z "$stderr" ]
    [ "$(stored 'p["body"]')" = "$(cat "$BASE/body.md")" ]
    [ "$(stored '[l["name"] for l in p["labels"]]')" = "['contract']" ]
    # the order of the calls: read, remove the label, read, change the body, read
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 5 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/issues/5" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method DELETE repos/$REPO_NAME/issues/5/labels/approved" ]
    [ "$(sed -n 3p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/issues/5" ]
    [ "$(sed -n 4p "$FAKE_API/calls.log")" = "api --method PATCH repos/$REPO_NAME/issues/5 --input -" ]
    [ "$(sed -n 5p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/issues/5" ]
    # only the body is sent
    [ "$(python3 -c 'import json; print(sorted(json.loads(open("'"$FAKE_API"'/sent.log").read())))')" = "['body']" ]
}

@test "an issue without approved: no label is touched and the line says approved-removed=no" {
    issue ''
    edit_issue
    [ "$status" -eq 0 ]
    [ "$output" = "5 $(body_sha) approved-removed=no" ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 3 ]
    [ "$(writes)" = "api --method PATCH repos/$REPO_NAME/issues/5 --input -" ]
    [ "$(stored '[l["name"] for l in p["labels"]]')" = "['contract']" ]
}

@test "other labels stay when approved is removed" {
    issue '"approved", "needs-info"'
    edit_issue
    [ "$status" -eq 0 ]
    [ "$(stored 'sorted(l["name"] for l in p["labels"])')" = "['contract', 'needs-info']" ]
}

@test "the sha256 is that of the body read back, line ends as LF" {
    put_body 'one\r\ntwo\r\n'
    printf 'p["body"] = p["body"].replace("\\r\\n", "\\n")\n' > "$FAKE_API/change.after"
    edit_issue
    [ "$status" -eq 0 ]
    [ "$output" = "5 $(body_sha) approved-removed=yes" ]
}

# ── the gate ──────────────────────────────────────────────────────────────────

@test "a body that the leak gate matches is not written, nor is the label touched" {
    put_body 'some zebrafruit text\n'
    edit_issue
    stopped "the leak gate found"
    [[ "$stderr" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
    [ "$(stored 'len(p["labels"])')" -eq 2 ]
}

@test "an empty body file is not written" {
    : > "$BASE/body.md"
    edit_issue
    stopped "the body file is empty"
}

@test "edit-issue-body: a body of 65536 bytes is written, one of 65537 bytes is not" {
    local fixed pad
    fixed="$({ printf '%s' "$SUMMARY_CONTRACT"; yaml_block '[]'; } | wc -c)"
    pad() { python3 -c 'import sys; sys.stdout.write("x" * int(sys.argv[1]))' "$1"; }
    { printf '%s' "$SUMMARY_CONTRACT"; pad $((65537 - fixed)); yaml_block '[]'; } > "$BASE/body.md"
    edit_issue
    stopped "the body is longer than 65536 bytes"
    { printf '%s' "$SUMMARY_CONTRACT"; pad $((65536 - fixed)); yaml_block '[]'; } > "$BASE/body.md"
    edit_issue
    [ "$status" -eq 0 ]
    [ "$(stored 'p["body"]')" = "$(cat "$BASE/body.md")" ]
}

# ── the summary section at the head of the body ───────────────────────────────

# not_written <text expected in the message> — stopped before anything was sent: GitHub was not called and the label stays
not_written() {
    stopped "the body does not begin with a valid summary"
    [[ "$stderr" == *"$1"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
    [ "$(stored 'len(p["labels"])')" -eq 2 ]
    [ "$(stored 'p["body"]')" = "old text" ]
}

@test "summary: a body without the summary section is not written, nor is the label touched" {
    printf '## Contract\n\nThe new text.\n' > "$BASE/body.md"
    edit_issue
    not_written "the body has no summary section"
}

@test "summary: the summary as the second section is refused" {
    { printf '## Contract\n\nThe new text.\n\n'; printf '%s' "$SUMMARY_CONTRACT"; } > "$BASE/body.md"
    edit_issue
    not_written "is not the first section of the body"
}

@test "summary: each of the 4 items that is missing is refused" {
    local label
    for label in 何を変えるか なぜ 気にすべき点 直す対象; do
        { printf '%s' "$SUMMARY_CONTRACT" | sed "/\*\*${label}\*\*/d"; printf '## Contract\n\nx\n'; } > "$BASE/body.md"
        edit_issue
        not_written "the summary has no item '$label'"
    done
}

@test "summary: an empty item is refused" {
    local label
    for label in 何を変えるか なぜ 気にすべき点 直す対象; do
        { printf '%s' "$SUMMARY_CONTRACT" | sed "s/^\(- \*\*${label}\*\*:\).*/\1/"; printf '## Contract\n\nx\n'; } > "$BASE/body.md"
        edit_issue
        not_written "the item '$label' of the summary is empty"
    done
}

@test "summary: the item that only a pull request has is not accepted in a contract" {
    { printf '%s' "$SUMMARY_CONTRACT" | sed 's/^\(- \*\*気にすべき点.*\)$/\1\n- **AI レビューと確認の結果**: マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。/'; printf '## Contract\n\nx\n'; } > "$BASE/body.md"
    edit_issue
    not_written "exactly these, in this order, once each"
}

@test "summary: the item 直す対象 in the form 'なし', '#12' or '#12・#15' is written" {
    local pair
    for pair in 'なし|[]' '#12|[12]' '#12・#15|[15, 12]'; do
        put_fixes "${pair%%|*}" " ${pair#*|}"
        edit_issue
        [ "$status" -eq 0 ]
    done
}

@test "summary: an item 直す対象 in another form is refused" {
    local text
    for text in 'ありません' '12' '#0' '#12・#12' '#12 と #15'; do
        { printf '%s' "$SUMMARY_CONTRACT" | sed "s/^\(- \*\*直す対象\*\*:\).*/\1 $text/"; printf '## Contract\n\nx\n'; } > "$BASE/body.md"
        edit_issue
        not_written "the item '直す対象' of the summary must be"
    done
}

@test "summary: a contract with the summary, then a yaml block, is written" {
    put_body '## 詳細\n'
    edit_issue
    [ "$status" -eq 0 ]
    [ "$(stored 'p["body"]')" = "$(cat "$BASE/body.md")" ]
}

# ── fixes_pr (the pull requests a contract fixes): the same check as file-contract ──

# fixes_refused <text expected in the message> — stopped before anything was sent: GitHub was not called, the label stays
fixes_refused() {
    stopped "$1"
    [ ! -e "$FAKE_API/calls.log" ]
    [ "$(stored 'len(p["labels"])')" -eq 2 ]
}

@test "fixes_pr: a missing key is refused, nothing is written and approved stays" {
    { printf '%s' "$SUMMARY_CONTRACT"; printf '## 詳細\n\n```yaml\nid: ctr_5\n```\n'; } > "$BASE/body.md"
    edit_issue
    fixes_refused "the yaml block has no 'fixes_pr'"
}

@test "fixes_pr: a value that is not a list is refused" {
    local value
    for value in '12' '"12"' 'null' '' '{a: 1}'; do
        put_fixes 'なし' " $value"
        edit_issue
        fixes_refused "'fixes_pr' must be a list"
    done
}

@test "fixes_pr: a member that is not a positive integer is refused" {
    local value
    for value in '[0]' '[-3]' '["12"]' '[1.5]' '[true]' '[null]' '[[12]]' '[12, abc]'; do
        put_fixes '#12' " $value"
        edit_issue
        fixes_refused "'fixes_pr' must hold only positive integers"
    done
}

@test "fixes_pr: a number twice is refused" {
    put_fixes '#12' ' [12, 12]'
    edit_issue
    fixes_refused "lists a number twice"
}

@test "fixes_pr: the key written twice is refused" {
    put_fixes 'なし' ' []'$'\n''fixes_pr: [12]'
    edit_issue
    fixes_refused "a key written twice"
}

@test "fixes_pr: a body without exactly one yaml block is refused" {
    { printf '%s' "$SUMMARY_CONTRACT"; printf '## 詳細\n\nNo block.\n'; } > "$BASE/body.md"
    edit_issue
    fixes_refused "exactly one yaml block"
    { printf '%s' "$SUMMARY_CONTRACT"; printf '## 詳細\n'; yaml_block '[]'; yaml_block '[]'; } > "$BASE/body.md"
    edit_issue
    fixes_refused "exactly one yaml block"
}

@test "fixes_pr: the summary and the yaml naming different pull requests is refused" {
    local pair
    for pair in 'なし|[12]' '#12|[]' '#12|[13]' '#12・#15|[12]' '#12|[12, 15]'; do
        put_fixes "${pair%%|*}" " ${pair#*|}"
        edit_issue
        fixes_refused "name different pull requests"
    done
}

@test "fixes_pr: the numbers in both places, in any order, are written and approved is removed" {
    put_fixes '#15・#12' ' [12, 15]'
    edit_issue
    [ "$status" -eq 0 ]
    [ "$output" = "5 $(body_sha) approved-removed=yes" ]
    [ "$(stored 'p["body"]')" = "$(cat "$BASE/body.md")" ]
}

@test "fixes_pr: the reasons never show the text of the body" {
    put_fixes '#12' ' [zzdistinctzz]'
    edit_issue
    fixes_refused "positive integers"
    [[ "$stderr" != *"zzdistinctzz"* ]]
}

@test "fixes_pr: pr-write has no copy of the check, it calls summary_gate" {
    ! grep -q "UniqueKeyLoader\|def fixes_pr_of\|def yaml_block" "$TOOL" || false
    grep -q "gate.fixes_problem(body)" "$TOOL"
    grep -q "gate.fixes_problem(body)" "$REPO/scripts/factory/file-contract"
}

# ── the approved label that cannot be removed ─────────────────────────────────

@test "when the label cannot be removed the body is not written" {
    touch "$FAKE_API/fail.delete"
    edit_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"could not be removed, so the body was not written"* ]]
    [ ! -e "$FAKE_API/sent.log" ]
    [ "$(stored 'p["body"]')" = "old text" ]
    [ "$(writes | grep -c PATCH || true)" -eq 0 ]
}

@test "when the read back still shows the label the body is not written" {
    touch "$FAKE_API/stuck.label"
    edit_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"could not be removed, so the body was not written"* ]]
    [ ! -e "$FAKE_API/sent.log" ]
    [ "$(stored 'p["body"]')" = "old text" ]
}

@test "when the labels cannot be read after the removal the body is not written" {
    touch "$FAKE_API/labels.broken"
    edit_issue
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"could not be removed, so the body was not written"* ]]
    [ ! -e "$FAKE_API/sent.log" ]
}

# ── what is refused ───────────────────────────────────────────────────────────

@test "a pull request number is refused" {
    issue '"approved"' 'p["pull_request"] = {"url": "x"}'
    edit_issue
    stopped "is a pull request"
}

@test "an issue without the contract label is refused" {
    issue '' 'p["labels"] = [{"name": "approved"}, {"name": "bug"}]'
    edit_issue
    stopped "does not have the 'contract' label"
}

@test "an issue that is closed is refused" {
    issue '"approved"' 'p["state"] = "closed"'
    edit_issue
    stopped "is not open"
}

@test "an issue created by a person is refused" {
    issue '"approved"' 'p["user"] = {"login": "someone", "type": "User"}'
    edit_issue
    stopped "was not created by $APP"
}

@test "an issue created by another bot is refused" {
    issue '"approved"' 'p["user"] = {"login": "other-bot[bot]", "type": "Bot"}'
    edit_issue
    stopped "was not created by $APP"
}

@test "an issue of another repository is refused" {
    issue '"approved"' 'p["html_url"] = "https://github.com/other-owner/other-app/issues/5"'
    edit_issue
    stopped "does not belong to"
}

@test "an issue whose labels cannot be read is refused" {
    issue '"approved"' 'p["labels"] = None'
    edit_issue
    stopped "labels of issue #5 cannot be read"
}

@test "a response for another number is refused" {
    issue '"approved"' 'p["number"] = 6'
    edit_issue
    stopped "is not issue #5"
}

@test "a project that is not a factory project is refused" {
    run --separate-stderr "$TOOL" plain edit-issue-body 5 "$BASE/body.md"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not a factory project"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "a read that fails stops before any write" {
    touch "$FAKE_API/fail.get"
    edit_issue
    [ "$status" -eq 1 ]
    [ -z "$(writes)" ]
    [ ! -e "$FAKE_API/sent.log" ]
}

@test "a wrong command line is exit 2 and GitHub is never called" {
    local number
    for number in 0 -1 5a 5/../6; do
        run --separate-stderr "$TOOL" demo edit-issue-body "$number" "$BASE/body.md"
        [ "$status" -eq 2 ]
        [[ "$stderr" == *"issue number must be a positive integer"* ]]
    done
    run --separate-stderr "$TOOL" demo edit-issue-body 5
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"edit-issue-body takes 2 arguments (found 1)"* ]]
    [[ "$stderr" == *"usage: pr-write"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

# ── the read back ─────────────────────────────────────────────────────────────

@test "a body read back that differs fails and says the write was made" {
    printf 'p["body"] = "something else"\n' > "$FAKE_API/change.after"
    edit_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"not as expected: body"* ]]
    [[ "$stderr" == *"the write was made"* ]]
    [ "$(writes | grep -c PATCH)" -eq 1 ]
}

@test "an author read back that is not the App fails" {
    printf 'p["user"] = {"login": "someone", "type": "User"}\n' > "$FAKE_API/change.after"
    edit_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"not as expected: author"* ]]
    [[ "$stderr" == *"the write was made"* ]]
}

@test "the approved label back on the issue after the write fails" {
    printf 'p["labels"].append({"name": "approved"})\n' > "$FAKE_API/change.after"
    edit_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"label is on the issue again"* ]]
    [[ "$stderr" == *"the write was made"* ]]
}

@test "a read that fails after the write says the write was made" {
    touch "$FAKE_API/fail.readback"
    edit_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"the write was made"* ]]
    [ "$(writes | grep -c PATCH)" -eq 1 ]
}

@test "a PATCH that fails after the removal says that the label was removed" {
    touch "$FAKE_API/fail.patch"
    edit_issue
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"may have been made"* ]]
    [[ "$stderr" == *"'approved' label was removed before this write"* ]]
    [ "$(writes | grep -c PATCH)" -eq 1 ]
    [ "$(stored 'p["body"]')" = "old text" ]
}

@test "a PATCH that fails on an issue without approved is sent once only" {
    issue ''
    touch "$FAKE_API/fail.patch"
    edit_issue
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"may have been made"* ]]
    [[ "$stderr" != *"was removed before"* ]]
    [ "$(writes | grep -c PATCH)" -eq 1 ]
}

# ── the rerun fields of the criteria (rerun-verify.sh --lint-contract) ────────

# criteria_refused <criteria text> <text expected in the message> — stopped before anything was sent, approved stays
criteria_refused() {
    { printf '%s' "$SUMMARY_CONTRACT"; printf '## 詳細\n\n```yaml\nid: ctr_5\nproduct: demo\nfixes_pr: []\n%s\n```\n' "$1"; } > "$BASE/body.md"
    edit_issue
    stopped "the criteria of the contract are not valid for rerun-verify"
    [[ "$stderr" == *"$2"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
    [ "$(stored 'len(p["labels"])')" -eq 2 ]
}

@test "rerun: a command criterion with neither run nor rerun: false is refused, nothing is written and approved stays" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command' "criterion C1: a command criterion needs exactly one of run:"
}

@test "rerun: a mask that matches the empty text is refused" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: echo ok\n    mask: [\'x*\']' "criterion C1"
}

@test "rerun: a contract that has no criteria list is refused" {
    criteria_refused 'note: none' "the contract has no criteria list"
}

@test "rerun: the message of the check never shows the text of the body" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: a-distinct-rule-text\n    verify: command' "criterion C1"
    [[ "$stderr" != *"a-distinct-rule-text"* ]]
}

@test "rerun: a placeholder left in run: or in the rule is refused, nothing is written and approved stays" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: |\n      want=<BLOB ID OF THE AFTER FILE>' \
        "criteria[C1].run still holds the placeholder <BLOB ID OF THE AFTER FILE>"
    criteria_refused $'criteria:\n  - id: C1\n    rule: fill in <the id>\n    verify: test' \
        "criteria[C1].rule still holds the placeholder <the id>"
}

@test "rerun: an id line that went back to the placeholder is refused" {
    { printf '%s' "$SUMMARY_CONTRACT"; printf '## 詳細\n\n```yaml\nid: ctr_<issue number>\nproduct: demo\nfixes_pr: []\n%s\n```\n' "$CRITERIA_OK"; } > "$BASE/body.md"
    edit_issue
    stopped "the criteria of the contract are not valid for rerun-verify"
    [[ "$stderr" == *"no id of the form ctr_<number>"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
    [ "$(stored 'len(p["labels"])')" -eq 2 ]
}

@test "rerun: a redirect and a comparison in run: are not read as a placeholder" {
    { printf '%s' "$SUMMARY_CONTRACT"; printf '## 詳細\n\n```yaml\nid: ctr_5\nproduct: demo\nfixes_pr: []\ncriteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: |\n      sort < in.txt > out.txt\n      [ 1 < 2 ] && echo "a<b && c>d"\n    no_test_reason: the command is the check\n```\n'; } > "$BASE/body.md"
    edit_issue
    [ "$status" -eq 0 ]
}

@test "rerun: a recursive grep that nothing sorts is refused, nothing is written and approved stays" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: grep -rn x internal cmd' \
        "criterion C1: run: prints in an order that differs between machines (a recursive grep): grep -rn x internal cmd"
}

@test "rerun: a criterion that says nothing about its test is refused, nothing is written and approved stays" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: test' "criterion C1: has neither tests: nor no_test_reason:"
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: test\n    tests: [TestX]' \
        "criterion C1: has tests:, so an item of the top-level evidence: list must name C1"
}

@test "rerun: a command criterion with rerun: false and a reason is written" {
    { printf '%s' "$SUMMARY_CONTRACT"; printf '## 詳細\n\n```yaml\nid: ctr_5\nproduct: demo\nfixes_pr: []\ncriteria:\n  - id: C1\n    rule: x\n    verify: command\n    rerun: false\n    rerun_reason: it reads the CI run itself\n    no_test_reason: the command is the check\n```\n'; } > "$BASE/body.md"
    edit_issue
    [ "$status" -eq 0 ]
    [ "$(stored 'p["body"]')" = "$(cat "$BASE/body.md")" ]
}
