#!/usr/bin/env bats
# pr_write.bats — tests for scripts/factory/pr-write
#
# GitHub is never contacted: a fake 'gh' at the head of PATH keeps the writes and
# answers the reads from what was written, and a fake token issuer stands in for
# the real one behind gh-factory. The registry and the words list are throwaway
# ones under the git-ignored .work/ directory. All names and words are made up.
#
# Run: bats tests/factory/pr_write.bats

bats_require_minimum_version 1.5.0

REPO_NAME="example-owner/demo-app"
APP="demo-factory-bot[bot]"
PR_URL="https://github.com/example-owner/demo-app/pull/7"

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/pr-write"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_pr_write_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/zz-fixture-dir" "$BASE/bin" "$BASE/api"
    export HOME="$BASE/zz-fixture-dir"
    export XDG_CONFIG_HOME="$HOME/.config"

    cat > "$BASE/projects.yaml" <<EOF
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
  - id: noapp
    path: "$BASE/demo-app"
    factory: true
    remote: "https://github.com/$REPO_NAME.git"
    default_branch: trunk
  - id: nobranch
    path: "$BASE/demo-app"
    factory: true
    remote: "https://github.com/$REPO_NAME.git"
    app_login: "$APP"
EOF
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"

    printf 'zebrafruit\n' > "$BASE/words.txt"
    export SHOGUN_LEAK_WORDS_FILE="$BASE/words.txt"

    cat > "$BASE/bin/fake-issue-token" <<'EOF'
#!/usr/bin/env bash
[ ! -e "$FAKE_API/fail.token" ] || { echo "issue-token: made-up refusal" >&2; exit 1; }
echo "fake_token_for_tests"
EOF
    # fake gh. Writes are kept as sent.json and change the stored pull request
    # ($FAKE_API/pull.json), so that reads show what was written.
    # $FAKE_API/fail.<get|write|readback> makes that call fail ('readback': a
    # read after a write). $FAKE_API/change.after holds a python statement that
    # changes the object p of a read after a write.
    cat > "$BASE/bin/gh" <<'EOF'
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
url = "https://github.com/example-owner/demo-app/pull/7"
app = {"login": "demo-factory-bot[bot]", "type": "Bot"}

if args[:3] == ["api", "--method", "GET"] and len(args) == 4:
    wrote = os.path.exists(path_of("sent.json"))
    fail_if("get")
    if wrote:
        fail_if("readback")
    if args[3] != repo + "/pulls/7":
        unexpected()
    p = load("pull.json")
    if wrote and os.path.exists(path_of("change.after")):
        exec(open(path_of("change.after")).read())
    answer(p)

if args[:2] == ["api", "--method"] and args[4:] == ["--input", "-"]:
    method, path = args[2], args[3]
    sent = json.load(sys.stdin)
    save("sent.json", sent)
    fail_if("write")
    if (method, path) == ("POST", repo + "/pulls"):
        p = {"number": 7, "html_url": url, "user": app, "title": sent.get("title"), "body": sent.get("body"),
             "base": {"ref": sent.get("base"), "repo": {"full_name": "example-owner/demo-app"}}}
        save("pull.json", p)
        answer(p)
    if (method, path) == ("PATCH", repo + "/pulls/7"):
        p = load("pull.json")
        if "base" in sent:
            p["base"]["ref"] = sent.pop("base")
        p.update(sent)
        save("pull.json", p)
        answer(p)
unexpected()
EOF
    chmod +x "$BASE/bin/fake-issue-token" "$BASE/bin/gh"
    export FAKE_API="$BASE/api"
    export PATH="$BASE/bin:$PATH"
    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$BASE/bin/fake-issue-token"
    export SHOGUN_FACTORY_GH_CONFIG_DIR="$BASE/ghcfg"
    [ "$(command -v gh)" = "$BASE/bin/gh" ] || { echo "the fake gh is not first on PATH" >&2; return 1; }

    printf 'Add a thing\n' > "$BASE/title.txt"
    printf '## Change\n\nAdds a thing.\n' > "$BASE/body.md"
    printf 'Closed: replaced by another change.\n' > "$BASE/note.md"
    pull
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# pull [python statement changing p] — write the stored pull request #7
pull() {
    python3 - "$FAKE_API/pull.json" "${1:-}" "$APP" "$REPO_NAME" "$PR_URL" <<'PY'
import json, sys
path, change, APP, name, url = sys.argv[1:6]
p = {"number": 7, "html_url": url, "state": "open", "merged": False, "title": "Add a thing", "body": "old body",
     "user": {"login": APP, "type": "Bot"},
     "base": {"ref": "trunk", "repo": {"full_name": name}}}
exec(change)
json.dump(p, open(path, "w"))
PY
}

# pr_write <arguments…> — call the tool, keep stdout and stderr apart
pr_write() {
    run --separate-stderr "$TOOL" "$@"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

open_it() { pr_write demo open "${1:-ctr-1-thing}" "$BASE/title.txt" "$BASE/body.md"; }
edit_it() { pr_write demo edit-body 7 "$BASE/body.md"; }
close_it() { pr_write demo close 7 "$BASE/note.md"; }
open_into() { pr_write demo open ctr-1-thing "$BASE/title.txt" "$BASE/body.md" --base "$1"; }
retarget_to() { pr_write demo retarget 7 "$1"; }

# writes — number of write requests the fake gh received
writes() {
    [ -e "$FAKE_API/calls.log" ] || { echo 0; return; }
    grep -c -v -- '--method GET' "$FAKE_API/calls.log" || true
}

# stopped <text expected in the message> — exit 1, nothing written
stopped() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: pr-write: "* ]]
    [[ "$stderr" == *"$1"* ]]
    [ "$(writes)" -eq 0 ]
    [ ! -e "$FAKE_API/sent.json" ]
}

# wrong_usage <text> — exit 2, GitHub never called
wrong_usage() {
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [[ "$stderr" == *"$1"* ]]
    [[ "$stderr" == *"usage: pr-write"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

# incomplete <text> — one write was sent and the tool says so
incomplete() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"$1"* ]]
    [[ "$stderr" == *"the write was made"* ]]
    [ "$(writes)" -eq 1 ]
}

# sent_is <python expression for the expected JSON> — compare the whole request
sent_is() {
    python3 - "$BASE" "$1" <<'PY'
import json, sys
base, expected = sys.argv[1:3]
body = open(base + "/body.md", encoding="utf-8", newline="").read()
note = open(base + "/note.md", encoding="utf-8", newline="").read()
sent = json.load(open(base + "/api/sent.json"))
assert sent == eval(expected), sent
PY
}

# repeat <character> <count>
repeat() {
    python3 -c 'import sys; sys.stdout.write(sys.argv[1] * int(sys.argv[2]))' "$1" "$2"
}

# ── open and edit-body ───────────────────────────────────────────────────────────

@test "open sends title, head, base of the registry and body, then reads the pull request back" {
    open_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    [ -z "$stderr" ]
    sent_is '{"title": "Add a thing", "head": "ctr-1-thing", "base": "trunk", "body": body}'
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method POST repos/$REPO_NAME/pulls --input -" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
}

@test "edit-body checks the author, replaces only the body and reads it back" {
    edit_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    sent_is '{"body": body}'
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 3 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method PATCH repos/$REPO_NAME/pulls/7 --input -" ]
    [ "$(sed -n 3p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
}

@test "line ends changed by the server do not count as a difference" {
    printf 'one\r\ntwo\r\n' > "$BASE/body.md"
    printf 'p["body"] = "one\\ntwo"\n' > "$FAKE_API/change.after"
    edit_it
    [ "$status" -eq 0 ]
    sent_is '{"body": "one\r\ntwo\r\n"}'
}

# ── leak gate ────────────────────────────────────────────────────────────────

@test "open sends nothing when the gate matches a word in the title, and does not show it" {
    printf 'Add ZebraFruit\n' > "$BASE/title.txt"
    open_it
    stopped "leak gate found 1 match"
    [[ "$stderr" == *"title line 1: internal-word"* ]]
    [[ "${stderr,,}" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "open sends nothing when the gate matches a word in the body, and does not show it" {
    printf 'fine\nabout zebrafruit\n' > "$BASE/body.md"
    open_it
    stopped "body line 2: internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "edit-body sends nothing when the gate matches the body" {
    printf 'about zebrafruit\n' > "$BASE/body.md"
    edit_it
    stopped "body line 1: internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "sends nothing when the body holds the shape of a user name" {
    # the name of the throwaway home directory counts as a user name
    printf 'the log is in /home/zz-fixture-dir/log\n' > "$BASE/body.md"
    edit_it
    stopped "body line 1: user-or-host"
    [[ "$stderr" != *"zz-fixture-dir/log"* ]]
}

@test "sends nothing when the title holds the shape of a secret, and does not show it" {
    # built here so that this file holds no string that looks like a token
    local fake
    fake="gh""p_$(repeat Q 30)"
    printf 'Use %s\n' "$fake" > "$BASE/title.txt"
    open_it
    stopped "title line 1: secret-shape (github-token)"
    [[ "$stderr" != *"$fake"* ]]
    [[ "$stderr" != *"QQQQ"* ]]
}

@test "sends nothing when the gate cannot judge" {
    export SHOGUN_LEAK_WORDS_FILE="$BASE/no-such-file"
    open_it
    stopped "the leak gate cannot judge"
    edit_it
    stopped "the leak gate cannot judge"
    [ ! -e "$FAKE_API/calls.log" ]
}

# ── usage ────────────────────────────────────────────────────────────────────

@test "open stops for a head that is not a contract branch" {
    local head
    for head in main trunk feature-1 ctr-thing ctr-1 ctr-1- ctr-1--x ctr-1-Thing ctr-1-a_b ctr-1-a/b \
        refs/heads/ctr-1-thing example-owner:ctr-1-thing $'ctr-1-thing\n'; do
        open_it "$head"
        wrong_usage "must be a contract branch"
    done
}

@test "an unknown command stops" {
    pr_write demo merge 7 "$BASE/body.md"
    wrong_usage "the command must be one of: open, edit-body, close, retarget"
}

@test "comment is not a command: exit 2 and nothing is sent" {
    pr_write demo comment 7 "$BASE/body.md"
    wrong_usage "the command must be one of: open, edit-body, close"
    [ ! -e "$FAKE_API/sent.json" ]
}

@test "a wrong number of arguments stops" {
    pr_write demo
    wrong_usage "a project_id and a command are required"
    pr_write demo open ctr-1-thing "$BASE/body.md"
    wrong_usage "open takes 3 arguments (found 2)"
    pr_write demo edit-body 7 "$BASE/body.md" extra
    wrong_usage "edit-body takes 2 arguments (found 3)"
    pr_write demo close 7
    wrong_usage "close takes 2 arguments (found 1)"
}

@test "a PR number that is not a positive integer stops" {
    local number
    for number in 0 -1 7a 7/../8; do
        pr_write demo edit-body "$number" "$BASE/body.md"
        wrong_usage "positive integer"
        pr_write demo close "$number" "$BASE/note.md"
        wrong_usage "positive integer"
    done
}

# ── open --base ──────────────────────────────────────────────────────────────

@test "open --base sends the contract branch as the base and reads it back" {
    open_into ctr-2-other
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    [ -z "$stderr" ]
    sent_is '{"title": "Add a thing", "head": "ctr-1-thing", "base": "ctr-2-other", "body": body}'
    [ "$(writes)" -eq 1 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
}

@test "open --base stops for the default branch, main and any other name that is not a contract branch" {
    local base
    for base in trunk main develop "" feature-1 ctr-thing ctr-1 ctr-1- ctr-1-Thing ctr-1-a/b \
        refs/heads/ctr-1-thing example-owner:ctr-1-thing $'ctr-1-thing\n'; do
        open_into "$base"
        wrong_usage "--base takes a contract branch only"
    done
}

@test "open stops for an unknown or incomplete argument after the three" {
    local files=("$BASE/title.txt" "$BASE/body.md")
    pr_write demo open ctr-1-thing "${files[@]}" extra
    wrong_usage "only '--base <branch>' may follow"
    pr_write demo open ctr-1-thing "${files[@]}" --base
    wrong_usage "only '--base <branch>' may follow"
    pr_write demo open ctr-1-thing "${files[@]}" --onto ctr-2-other
    wrong_usage "only '--base <branch>' may follow"
    pr_write demo open ctr-1-thing "${files[@]}" --base=ctr-2-other extra
    wrong_usage "only '--base <branch>' may follow"
    pr_write demo open ctr-1-thing "${files[@]}" --base ctr-2-other extra
    wrong_usage "only '--base <branch>' may follow"
}

@test "--base is not taken by the other commands" {
    pr_write demo edit-body 7 "$BASE/body.md" --base ctr-2-other
    wrong_usage "edit-body takes 2 arguments (found 4)"
    pr_write demo close 7 "$BASE/note.md" --base ctr-2-other
    wrong_usage "close takes 2 arguments (found 4)"
}

@test "open --base still stops on the leak gate" {
    printf 'about zebrafruit\n' > "$BASE/body.md"
    open_into ctr-2-other
    stopped "body line 1: internal-word"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "open --base sends nothing for a project that is not a factory project" {
    pr_write plain open ctr-1-thing "$BASE/title.txt" "$BASE/body.md" --base ctr-2-other
    stopped "not a factory project"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "open fails when the base read back differs" {
    printf 'p["base"]["ref"] = "trunk"\n' > "$FAKE_API/change.after"
    open_into ctr-2-other
    incomplete "not as expected: base"
}

# ── retarget ─────────────────────────────────────────────────────────────────

@test "retarget sends only the base, reads it back and prints the base before and after" {
    retarget_to ctr-2-other
    [ "$status" -eq 0 ]
    [ "$output" = $'before trunk\nafter ctr-2-other' ]
    [ -z "$stderr" ]
    sent_is '{"base": "ctr-2-other"}'
    [ "$(writes)" -eq 1 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 3 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method PATCH repos/$REPO_NAME/pulls/7 --input -" ]
    [ "$(sed -n 3p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
}

@test "retarget takes the default branch of the registry as the new base" {
    pull 'p["base"]["ref"] = "ctr-2-other"'
    retarget_to trunk
    [ "$status" -eq 0 ]
    [ "$output" = $'before ctr-2-other\nafter trunk' ]
    sent_is '{"base": "trunk"}'
}

@test "retarget stops for a branch that is neither a contract branch nor the default branch" {
    local base
    for base in main develop "" Trunk feature-1 ctr-thing ctr-1 ctr-1- ctr-1-Thing ctr-1-a/b \
        refs/heads/trunk refs/heads/ctr-1-thing example-owner:ctr-1-thing $'trunk\n' $'ctr-1-thing\n'; do
        retarget_to "$base"
        stopped "retarget takes only a contract branch"
        [ ! -e "$FAKE_API/calls.log" ]
    done
}

@test "retarget stops on a wrong number of arguments, an unknown argument or a wrong PR number" {
    pr_write demo retarget 7
    wrong_usage "retarget takes 2 arguments (found 1)"
    pr_write demo retarget 7 ctr-2-other extra
    wrong_usage "retarget takes 2 arguments (found 3)"
    pr_write demo retarget 7 --base ctr-2-other
    wrong_usage "retarget takes 2 arguments (found 3)"
    local number
    for number in 0 -1 7a 7/../8; do
        pr_write demo retarget "$number" ctr-2-other
        wrong_usage "positive integer"
    done
}

@test "retarget writes nothing to a pull request that the App did not open or that is not open" {
    pull 'p["user"] = {"login": "example-owner", "type": "User"}'
    retarget_to ctr-2-other
    stopped "was not opened by $APP"
    pull 'p["base"]["repo"]["full_name"] = "example-owner/other-app"'
    retarget_to ctr-2-other
    stopped "does not belong to"
    pull 'p["state"] = "closed"'
    retarget_to ctr-2-other
    stopped "pull request #7 is not open"
}

@test "retarget writes nothing when the present base cannot be read from the answer" {
    pull 'del p["base"]["ref"]'
    retarget_to ctr-2-other
    stopped "has no usable base"
}

@test "retarget sends nothing for a project that is not usable in the registry" {
    pr_write unknown retarget 7 ctr-2-other
    stopped "is not in the registry"
    pr_write plain retarget 7 ctr-2-other
    stopped "not a factory project"
    pr_write noapp retarget 7 ctr-2-other
    stopped "no usable 'app_login'"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "retarget fails when the base read back differs and tells the base before" {
    printf 'p["base"]["ref"] = "trunk"\n' > "$FAKE_API/change.after"
    retarget_to ctr-2-other
    incomplete "not as expected: base"
    [[ "$stderr" == *"the base of pull request #7 was changed ($PR_URL)"* ]]
    [[ "$stderr" == *"the base before this write: trunk"* ]]
}

@test "retarget says a write may have been made when the write fails, and does not repeat it" {
    : > "$FAKE_API/fail.write"
    retarget_to ctr-2-other
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"the write may have been made"* ]]
    [[ "$stderr" == *"the base before this write: trunk"* ]]
    [ "$(writes)" -eq 1 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
}

# ── title and body ───────────────────────────────────────────────────────────

@test "sends nothing when the title has two lines" {
    printf 'one\ntwo\n' > "$BASE/title.txt"
    open_it
    stopped "exactly one non-empty line"
}

@test "sends nothing when the title is empty" {
    printf '  \n' > "$BASE/title.txt"
    open_it
    stopped "exactly one non-empty line"
}

@test "a title of 200 characters is sent, one of 201 is not" {
    repeat x 201 > "$BASE/title.txt"
    open_it
    stopped "longer than 200 characters"
    repeat x 200 > "$BASE/title.txt"
    open_it
    [ "$status" -eq 0 ]
}

@test "sends nothing when the body is empty" {
    printf ' \n\n' > "$BASE/body.md"
    open_it
    stopped "the body file is empty"
    edit_it
    stopped "the body file is empty"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "a body of 60000 bytes is sent, one of 60001 is not" {
    repeat x 60001 > "$BASE/body.md"
    edit_it
    stopped "longer than 60000 bytes"
    repeat x 60000 > "$BASE/body.md"
    edit_it
    [ "$status" -eq 0 ]
}

@test "the limit of the body counts bytes, not characters" {
    repeat é 30001 > "$BASE/body.md"
    edit_it
    stopped "longer than 60000 bytes"
}

@test "sends nothing when the body file is missing" {
    pr_write demo edit-body 7 "$BASE/none.md"
    stopped "cannot read the body file"
}

# ── registry ─────────────────────────────────────────────────────────────────

@test "sends nothing for a project that is not usable in the registry" {
    pr_write unknown edit-body 7 "$BASE/body.md"
    stopped "is not in the registry"
    pr_write plain edit-body 7 "$BASE/body.md"
    stopped "not a factory project"
    pr_write noapp edit-body 7 "$BASE/body.md"
    stopped "no usable 'app_login'"
    pr_write nobranch open ctr-1-thing "$BASE/title.txt" "$BASE/body.md"
    stopped "no usable 'default_branch'"
    [ ! -e "$FAKE_API/calls.log" ]
}

# ── the target of edit-body ──────────────────────────────────────────────────

@test "edit-body stops on a pull request of a person" {
    pull 'p["user"] = {"login": "example-owner", "type": "User"}'
    edit_it
    stopped "was not opened by $APP"
}

@test "edit-body stops on a Dependabot pull request" {
    pull 'p["user"]["login"] = "dependabot[bot]"'
    edit_it
    stopped "was not opened by $APP"
}

@test "edit-body stops on a pull request of another bot" {
    pull 'p["user"]["login"] = "other-bot[bot]"'
    edit_it
    stopped "was not opened by $APP"
}

@test "a user account that carries the name of the App stops" {
    pull 'p["user"]["type"] = "User"'
    edit_it
    stopped "was not opened by"
}

@test "stops on an answer for another repository or another number" {
    pull 'p["base"]["repo"]["full_name"] = "example-owner/other-app"'
    edit_it
    stopped "does not belong to"
    pull 'p["number"] = 8'
    edit_it
    stopped "is not pull request #7"
}

@test "edit-body writes nothing to a pull request that is not open" {
    pull 'p["state"] = "closed"'
    edit_it
    stopped "pull request #7 is not open"
    pull 'del p["state"]'
    edit_it
    stopped "pull request #7 is not open"
}

# ── close ────────────────────────────────────────────────────────────────────

@test "close sends the body with the note and the state in one request, then reads it back" {
    close_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL closed" ]
    [ -z "$stderr" ]
    sent_is '{"body": "old body\n\n---\n\n" + note, "state": "closed"}'
    [ "$(writes)" -eq 1 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 3 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method PATCH repos/$REPO_NAME/pulls/7 --input -" ]
    [ "$(sed -n 3p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
}

@test "close of a pull request without a body sends the separator and the note" {
    pull 'p["body"] = None'
    close_it
    [ "$status" -eq 0 ]
    sent_is '{"body": "\n\n---\n\n" + note, "state": "closed"}'
}

@test "close sends nothing when the present body cannot be read from the answer" {
    pull 'del p["body"]'
    close_it
    stopped "has no usable body"
}

@test "close sends nothing when the gate matches the note, and does not show it" {
    printf 'about ZebraFruit\n' > "$BASE/note.md"
    close_it
    stopped "body line 5: internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
}

@test "close sends nothing when the gate matches the present body" {
    pull 'p["body"] = "about zebrafruit"'
    close_it
    stopped "body line 1: internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
}

@test "close sends nothing when the gate cannot judge" {
    export SHOGUN_LEAK_WORDS_FILE="$BASE/no-such-file"
    close_it
    stopped "the leak gate cannot judge"
}

@test "close writes nothing to a pull request that the App did not open" {
    pull 'p["user"] = {"login": "example-owner", "type": "User"}'
    close_it
    stopped "was not opened by $APP"
}

@test "close writes nothing to a pull request that is not open" {
    pull 'p["state"] = "closed"'
    close_it
    stopped "pull request #7 is not open"
}

@test "close writes nothing to a merged pull request" {
    pull 'p["state"] = "closed"; p["merged"] = True'
    close_it
    stopped "pull request #7 is not open"
    pull 'p["merged"] = True'
    close_it
    stopped "pull request #7 is merged"
    pull 'del p["merged"]'
    close_it
    stopped "pull request #7 is merged, or the response does not say"
}

@test "close sends nothing when the note is empty or missing" {
    printf ' \n\n' > "$BASE/note.md"
    close_it
    stopped "the note file is empty"
    pr_write demo close 7 "$BASE/none.md"
    stopped "cannot read the note file"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "a note of 2000 bytes is sent, one of 2001 is not" {
    repeat x 2001 > "$BASE/note.md"
    close_it
    stopped "the note is longer than 2000 bytes"
    repeat é 1001 > "$BASE/note.md"
    close_it
    stopped "the note is longer than 2000 bytes"
    [ ! -e "$FAKE_API/calls.log" ]
    repeat x 2000 > "$BASE/note.md"
    close_it
    [ "$status" -eq 0 ]
}

@test "close fails when the state read back is not closed" {
    printf 'p["state"] = "open"\n' > "$FAKE_API/change.after"
    close_it
    incomplete "not as expected: state"
    [[ "$stderr" == *"pull request #7 was closed ($PR_URL)"* ]]
}

@test "close fails when the pull request read back is merged" {
    printf 'p["merged"] = True\n' > "$FAKE_API/change.after"
    close_it
    incomplete "not as expected: merged"
}

@test "close fails when the body read back differs" {
    printf 'p["body"] = "old body"\n' > "$FAKE_API/change.after"
    close_it
    incomplete "not as expected: body"
}

@test "close says a write may have been made when the write fails, and does not repeat it" {
    : > "$FAKE_API/fail.write"
    close_it
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"HTTP 502"* ]]
    [[ "$stderr" == *"the write may have been made"* ]]
    [ "$(writes)" -eq 1 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
}

# ── read back ────────────────────────────────────────────────────────────────

@test "open fails when the author read back is not the App" {
    printf 'p["user"] = {"login": "example-owner", "type": "User"}\n' > "$FAKE_API/change.after"
    open_it
    incomplete "not as expected: author"
    [[ "$stderr" == *"pull request #7 was opened ($PR_URL)"* ]]
}

@test "open fails when the title or the body read back differ" {
    printf 'p["title"] = "other"; p["body"] = "other"\n' > "$FAKE_API/change.after"
    open_it
    incomplete "not as expected: title, body"
}

@test "edit-body fails when the body read back differs" {
    printf 'p["body"] = "old body"\n' > "$FAKE_API/change.after"
    edit_it
    incomplete "not as expected: body"
}

@test "edit-body fails when the author read back is not the App" {
    printf 'p["user"]["login"] = "other-bot[bot]"\n' > "$FAKE_API/change.after"
    edit_it
    incomplete "not as expected: author"
    [[ "$stderr" == *"$PR_URL"* ]]
}

@test "fails and says the write was made when it cannot be read back" {
    : > "$FAKE_API/fail.readback"
    edit_it
    incomplete "HTTP 502"
}

# ── token and API failures ───────────────────────────────────────────────────

@test "sends nothing when no token can be issued" {
    : > "$FAKE_API/fail.token"
    edit_it
    stopped "made-up refusal"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "sends nothing when the pull request cannot be read" {
    : > "$FAKE_API/fail.get"
    edit_it
    stopped "HTTP 502"
}

@test "says a write may have been made when the write fails, and does not repeat it" {
    : > "$FAKE_API/fail.write"
    open_it
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"HTTP 502"* ]]
    [[ "$stderr" == *"the write may have been made"* ]]
    [ "$(writes)" -eq 1 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 1 ]
}

@test "does not print the token" {
    edit_it
    [ "$status" -eq 0 ]
    [[ "$output$stderr" != *"fake_token_for_tests"* ]]
}
