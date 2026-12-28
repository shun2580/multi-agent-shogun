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
    approver: "example-owner"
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
    # $FAKE_API/fail.<get|write|readback|checkruns> makes that call fail ('readback':
    # a read after a write; 'checkruns': the read of the check runs of a head commit).
    # $FAKE_API/checkruns.json is the answer for those check runs (a missing file:
    # none). $FAKE_API/change.after holds a python statement that
    # changes the object p of a read after a write. Every request body is also kept, one
    # per line, in $FAKE_API/sent.log. $FAKE_API/events.<n>.json is the list of events of
    # issue <n> and $FAKE_API/edited.json the last edit of the contract (both may be
    # missing: none / never edited); fail.events, fail.lastedit and fail.reopen (the PATCH
    # that opens the pull request again) make those calls fail. $FAKE_API/issue.<n>.json is
    # issue <n> (a missing file: a 404; fail.issue: the read fails) and
    # $FAKE_API/edited.<n>.json, when it is there, the last edit of issue <n>.
    cat > "$BASE/bin/gh" <<'EOF'
#!/usr/bin/env python3
import json, os, re, sys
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

if args[:3] == ["api", "graphql", "-f"] and args[3].startswith("query=query("):
    fail_if("lastedit")
    name = "edited.%s.json" % args[-1].split("=")[1]
    if not os.path.exists(path_of(name)):
        name = "edited.json"
    value = load(name) if os.path.exists(path_of(name)) else None
    if value == "ERRORS":
        answer({"data": None, "errors": [{"message": "made-up refusal"}]})
    answer({"data": {"repository": {"issue": {"lastEditedAt": value}}}})

if args[:3] == ["api", "--method", "GET"] and len(args) == 4:
    wrote = os.path.exists(path_of("sent.json"))
    fail_if("get")
    if wrote:
        fail_if("readback")
    if args[3] == repo + "/git/ref/heads/ctr-1-thing":
        # the head commit of the branch: $FAKE_API/ref.sha (a missing file: a 404)
        if not os.path.exists(path_of("ref.sha")):
            sys.stderr.write("gh: Not Found (HTTP 404)\n")
            sys.exit(1)
        answer({"object": {"sha": open(path_of("ref.sha")).read().strip()}})
    issue = re.fullmatch(re.escape(repo) + r"/issues/([0-9]+)", args[3])
    if issue:
        fail_if("issue")
        name = "issue.%s.json" % issue.group(1)
        if not os.path.exists(path_of(name)):
            sys.stderr.write("gh: Not Found (HTTP 404)\n")
            sys.exit(1)
        answer(load(name))
    events = re.fullmatch(re.escape(repo) + r"/issues/([0-9]+)/events\?per_page=100&page=([0-9]+)", args[3])
    if events:
        fail_if("events")
        name = "events.%s.json" % events.group(1)
        items = load(name) if os.path.exists(path_of(name)) else []
        page = int(events.group(2))
        answer(items[(page - 1) * 100:page * 100])
    if args[3].startswith(repo + "/commits/") and args[3].endswith("/check-runs?filter=all&per_page=100"):
        fail_if("checkruns")
        if os.path.exists(path_of("checkruns.json")):
            answer(load("checkruns.json"))
        answer({"total_count": 0, "check_runs": []})
    if args[3].startswith(repo + "/commits/") and args[3].endswith("/statuses?per_page=100"):
        # the statuses of a head commit: $FAKE_API/statuses.json, a list (a missing file: none)
        fail_if("statuses")
        answer(load("statuses.json") if os.path.exists(path_of("statuses.json")) else [])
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
    with open(path_of("sent.log"), "a") as log:
        log.write(json.dumps(sent) + "\n")
    fail_if("write")
    if sent == {"state": "open"}:
        fail_if("reopen")
    if (method, path) == ("POST", repo + "/pulls"):
        p = {"number": 7, "html_url": url, "user": app, "title": sent.get("title"), "body": sent.get("body"),
             "draft": sent.get("draft", False),
             "base": {"ref": sent.get("base"), "repo": {"full_name": "example-owner/demo-app"}}}
        if os.path.exists(path_of("open.notdraft")):
            p["draft"] = False  # the server did not make a draft
        save("pull.json", p)
        answer(p)
    if (method, path) == ("POST", "graphql"):
        # markPullRequestReadyForReview: the stored pull request becomes a non-draft
        # ($FAKE_API/graphql.errors: an answer with errors; graphql.nochange: nothing changes;
        # graphql.newhead: the head commit changes with it)
        if os.path.exists(path_of("graphql.errors")):
            answer({"data": None, "errors": [{"message": "made-up refusal"}]})
        p = load("pull.json")
        if sent.get("variables", {}).get("id") != p.get("node_id"):
            answer({"data": None, "errors": [{"message": "no such node"}]})
        if not os.path.exists(path_of("graphql.nochange")):
            p["draft"] = False
        if os.path.exists(path_of("graphql.newhead")):
            p["head"] = {"sha": "e" * 40}
        save("pull.json", p)
        answer({"data": {"markPullRequestReadyForReview": {"pullRequest": {"number": 7, "isDraft": p["draft"]}}}})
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
    put_body '## Change\n\nAdds a thing.\n'
    printf 'Closed: replaced by another change.\n' > "$BASE/note.md"
    pull
    # contract #1 of the branch ctr-1-thing: a contract with its own approval
    contract_body 1 $'id: ctr_1\nproduct: demo'
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# contract_body <issue number> <yaml> — issue <n> as the API returns it, its body one yaml block
contract_body() {
    python3 - "$FAKE_API/issue.$1.json" "$1" "$2" <<'PY'
import json, sys
path, number, text = sys.argv[1:4]
json.dump({"number": int(number), "state": "open", "labels": [{"name": "contract"}],
           "repository_url": "https://api.github.com/repos/example-owner/demo-app",
           "body": "## Summary\n\n```yaml\n%s\n```\n" % text}, open(path, "w"))
PY
}

# pull [python statement changing p] — write the stored pull request #7
pull() {
    python3 - "$FAKE_API/pull.json" "${1:-}" "$APP" "$REPO_NAME" "$PR_URL" <<'PY'
import json, sys
path, change, APP, name, url = sys.argv[1:6]
p = {"number": 7, "html_url": url, "state": "open", "merged": False, "title": "Add a thing", "body": "old body",
     "user": {"login": APP, "type": "Bot"}, "head": {"sha": "d" * 40},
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
    grep -v -- '--method GET' "$FAKE_API/calls.log" | grep -c -v -- '^api graphql -f query=query(' || true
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

# The summary section a body of a pull request must begin with (7 lines: heading, blank, 4 items, blank).
SUMMARY_PULL=$'## 判断のための要約\n\n- **何を変えるか**: 小さな機能を一つ足す。\n- **なぜ**: 契約の基準 C1 を満たすため。\n- **気にすべき点**: 本番には出ない。守りにも個人情報にも触れず、費用も増えない。\n- **AI レビューと確認の結果**: マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。\n\n'
SUMMARY_LINES=7

# put_body <printf format and arguments> — the body file: the summary section, then the printf text
put_body() {
    { printf '%s' "$SUMMARY_PULL"; printf "$@"; } > "$BASE/body.md"
}

# put_summary_only <sed script> — the body file: the summary with the script applied to it, then a detail section
put_summary_only() {
    { printf '%s' "$SUMMARY_PULL" | sed "$1"; printf '## Change\n\nAdds a thing.\n'; } > "$BASE/body.md"
}

# ── open and edit-body ───────────────────────────────────────────────────────────

@test "open sends title, head, base of the registry and body, then reads the pull request back" {
    open_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    [ -z "$stderr" ]
    sent_is '{"title": "Add a thing", "head": "ctr-1-thing", "base": "trunk", "body": body, "draft": True}'
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method POST repos/$REPO_NAME/pulls --input -" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
}

@test "edit-body checks the author, replaces only the body and reads it back" {
    edit_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    sent_is '{"body": body}'
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 4 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/commits/$(repeat d 40)/check-runs?filter=all&per_page=100" ]
    [ "$(sed -n 3p "$FAKE_API/calls.log")" = "api --method PATCH repos/$REPO_NAME/pulls/7 --input -" ]
    [ "$(sed -n 4p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
}

@test "line ends changed by the server do not count as a difference" {
    put_body 'one\r\ntwo\r\n'
    printf 'p["body"] = p["body"].replace("\\r\\n", "\\n")\n' > "$FAKE_API/change.after"
    edit_it
    [ "$status" -eq 0 ]
    sent_is '{"body": body}'
}

# ── the verify-output blocks of a body ───────────────────────────────────────

SHA_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SHA_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
SHA_BASE=cccccccccccccccccccccccccccccccccccccccc

# block_text <id> <head> <output line> — one verify-output block as scripts/ci/rerun-verify.sh --emit makes it
block_text() {
    printf '```verify-output %s head=%s base=%s exit=0\n%s\n```\n' "$1" "$2" "$SHA_BASE" "$3"
}

# put_blocks <head> [output line] — the body file: the summary, a detail section and one block C1 of that head
put_blocks() {
    { printf '%s' "$SUMMARY_PULL"; printf '## Result\n\n'; block_text C1 "$1" "${2:-ok}"; } > "$BASE/body.md"
}

# pull_with <present body file or text> <head sha> — the stored pull request: its body and its head commit
pull_with() {
    pull "p['body'] = open('$BASE/present.md', encoding='utf-8', newline='').read(); p['head'] = {'sha': '$2'}"
}

@test "blocks: edit-body refuses new blocks that name the present head" {
    printf 'Present body without blocks.\n' > "$BASE/present.md"
    pull_with x "$SHA_A"
    put_blocks "$SHA_A"
    edit_it
    stopped "name the present head of the pull request"
}

@test "blocks: edit-body refuses a block that is changed while it names the present head" {
    { block_text C1 "$SHA_A" ok; } > "$BASE/present.md"
    pull_with x "$SHA_A"
    put_blocks "$SHA_A" "changed output"
    edit_it
    stopped "name the present head of the pull request"
}

@test "blocks: edit-body refuses an added block of the present head next to a block that stays" {
    { block_text C1 "$SHA_A" ok; } > "$BASE/present.md"
    pull_with x "$SHA_A"
    { printf '%s' "$SUMMARY_PULL"; block_text C1 "$SHA_A" ok; block_text C2 "$SHA_A" ok; } > "$BASE/body.md"
    edit_it
    stopped "name the present head of the pull request"
}

@test "blocks: edit-body writes blocks of a new head (made before the push)" {
    { block_text C1 "$SHA_A" ok; } > "$BASE/present.md"
    pull_with x "$SHA_A"
    put_blocks "$SHA_B" "new output"
    edit_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    sent_is '{"body": body}'
}

@test "blocks: edit-body writes a change outside the blocks while the blocks stay as they are" {
    { printf 'Old summary.\n\n'; block_text C1 "$SHA_A" ok; } > "$BASE/present.md"
    pull_with x "$SHA_A"
    put_blocks "$SHA_A" ok
    edit_it
    [ "$status" -eq 0 ]
    sent_is '{"body": body}'
}

@test "blocks: edit-body writes a body without blocks over a body with blocks of the present head" {
    { block_text C1 "$SHA_A" ok; } > "$BASE/present.md"
    pull_with x "$SHA_A"
    put_body '## Change\n\nNo blocks.\n'
    edit_it
    [ "$status" -eq 0 ]
    sent_is '{"body": body}'
}

@test "blocks: edit-body compares the head without regard to the case of the letters" {
    printf 'Present body without blocks.\n' > "$BASE/present.md"
    pull_with x "$SHA_A"
    put_blocks "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    edit_it
    stopped "name the present head of the pull request"
}

@test "blocks: edit-body refuses changed blocks when the head commit of the pull request cannot be read" {
    printf 'Present body without blocks.\n' > "$BASE/present.md"
    pull_with x "$SHA_A"
    pull "p['body'] = 'Present body without blocks.'; del p['head']"
    put_blocks "$SHA_B"
    edit_it
    stopped "the head commit of the pull request cannot be read"
}

@test "blocks: edit-body does not read a block that sits inside another fenced block" {
    printf 'Present body without blocks.\n' > "$BASE/present.md"
    pull_with x "$SHA_A"
    { printf '%s' "$SUMMARY_PULL"; printf '````text\n'; block_text C1 "$SHA_A" ok; printf '````\n'; } > "$BASE/body.md"
    edit_it
    [ "$status" -eq 0 ]
}

@test "blocks: edit-body reads a block with a longer fence and with tildes" {
    printf 'Present body without blocks.\n' > "$BASE/present.md"
    pull_with x "$SHA_A"
    { printf '%s' "$SUMMARY_PULL"; printf '~~~~verify-output C1 head=%s base=%s exit=0\nok\n~~~~\n' "$SHA_A" "$SHA_BASE"; } > "$BASE/body.md"
    edit_it
    stopped "name the present head of the pull request"
}

@test "blocks: open writes blocks that name the head of the branch" {
    printf '%s\n' "$SHA_A" > "$FAKE_API/ref.sha"
    put_blocks "$SHA_A"
    open_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/git/ref/heads/ctr-1-thing" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method POST repos/$REPO_NAME/pulls --input -" ]
}

@test "blocks: open refuses a block that names another head than the branch has" {
    printf '%s\n' "$SHA_A" > "$FAKE_API/ref.sha"
    put_blocks "$SHA_B"
    open_it
    stopped "does not name the present head of the branch"
}

@test "blocks: open refuses a body of which one block of two names another head" {
    printf '%s\n' "$SHA_A" > "$FAKE_API/ref.sha"
    { printf '%s' "$SUMMARY_PULL"; block_text C1 "$SHA_A" ok; block_text C2 "$SHA_B" ok; } > "$BASE/body.md"
    open_it
    stopped "does not name the present head of the branch"
}

@test "blocks: open refuses blocks when the head commit of the branch cannot be read" {
    put_blocks "$SHA_A"
    open_it
    stopped "Not Found"
}

@test "blocks: open without blocks does not read the branch" {
    open_it
    [ "$status" -eq 0 ]
    ! grep -q 'git/ref' "$FAKE_API/calls.log" || false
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
    put_body 'fine\nabout zebrafruit\n'
    open_it
    stopped "body line $((SUMMARY_LINES + 2)): internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "edit-body sends nothing when the gate matches the body" {
    put_body 'about zebrafruit\n'
    edit_it
    stopped "body line $((SUMMARY_LINES + 1)): internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "sends nothing when the body holds the shape of a user name" {
    # the name of the throwaway home directory counts as a user name
    put_body 'the log is in /home/zz-fixture-dir/log\n'
    edit_it
    stopped "body line $((SUMMARY_LINES + 1)): user-or-host"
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
    sent_is '{"title": "Add a thing", "head": "ctr-1-thing", "base": "ctr-2-other", "body": body, "draft": True}'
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
    put_body 'about zebrafruit\n'
    open_into ctr-2-other
    stopped "body line $((SUMMARY_LINES + 1)): internal-word"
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

# ── the summary section at the head of the body ───────────────────────────────

# refused_summary <text expected in the message> — open and edit-body both stop, nothing is sent
refused_summary() {
    open_it
    stopped "$1"
    [[ "$stderr" == *"the body does not begin with a valid summary: "* ]]
    [ ! -e "$FAKE_API/calls.log" ]
    edit_it
    stopped "$1"
    [[ "$stderr" == *"the body does not begin with a valid summary: "* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "summary: a body with the summary section first is sent by open" {
    put_body '## Change\n\nAdds a thing.\n'
    open_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 https://github.com/example-owner/demo-app/pull/7" ]
}

@test "summary: a body with the summary section first is sent by edit-body" {
    put_body '## Change\n\nAdds a thing.\n'
    edit_it
    [ "$status" -eq 0 ]
    sent_is '{"body": body}'
}

@test "summary: a body without the summary section is refused" {
    printf '## Change\n\nAdds a thing.\n' > "$BASE/body.md"
    refused_summary "the body has no summary section '## 判断のための要約'"
}

@test "summary: the old body of a pull request without it cannot be written back either" {
    printf 'old body\n' > "$BASE/body.md"
    refused_summary "the body has no summary section"
}

@test "summary: a summary that is the second section is refused" {
    { printf '## Change\n\nAdds a thing.\n\n'; printf '%s' "$SUMMARY_PULL"; } > "$BASE/body.md"
    refused_summary "is not the first section of the body"
}

@test "summary: a heading of the summary written twice is refused" {
    { printf '%s' "$SUMMARY_PULL"; printf '%s' "$SUMMARY_PULL"; } > "$BASE/body.md"
    refused_summary "is written more than once"
}

@test "summary: each of the 4 items that is missing is refused" {
    local label
    for label in 何を変えるか なぜ 気にすべき点 'AI レビューと確認の結果'; do
        put_summary_only "/\*\*${label}\*\*/d"
        refused_summary "the summary has no item '$label'"
    done
}

@test "summary: the 3 items of a contract are not enough for a pull request" {
    put_summary_only '/AI レビューと確認の結果/d'
    refused_summary "the summary has no item 'AI レビューと確認の結果'"
}

@test "summary: an item written twice or an item that is not in the format is refused" {
    put_summary_only 's/^- \*\*なぜ\*\*:/- **なぜ**: 二つ目 \n- **なぜ**:/'
    refused_summary "exactly these, in this order, once each"
    put_summary_only 's/^- \*\*なぜ\*\*:/- **理由**:/'
    refused_summary "the summary has no item 'なぜ'"
    put_summary_only 's/^- \*\*なぜ\*\*:/- **なぜ**/'
    refused_summary "the summary has no item 'なぜ'"
}

@test "summary: items in another order are refused" {
    { printf '## 判断のための要約\n\n- **なぜ**: 訳。\n- **何を変えるか**: 変え。\n'
      printf -- '- **気にすべき点**: 点。\n- **AI レビューと確認の結果**: マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。\n\n## Change\n\nx\n'; } > "$BASE/body.md"
    refused_summary "exactly these, in this order, once each"
}

@test "summary: the fourth item written as the fixed pointer sentence is sent" {
    put_summary_only 's/^X//'
    open_it
    [ "$status" -eq 0 ]
}

@test "summary: the fourth item that is not the fixed pointer sentence is refused (one changed character, a dropped full stop, a result, an added line)" {
    # one character changed (見て → 観て)
    put_summary_only 's/見てください/観てください/'
    refused_summary "the item 'AI レビューと確認の結果' of the summary is not the fixed sentence"
    # the full stop dropped
    put_summary_only 's/書きません)。$/書きません)/'
    refused_summary "the item 'AI レビューと確認の結果' of the summary is not the fixed sentence"
    # a result written in it (pass)
    put_summary_only 's/書きません)。$/書きません)。pass/'
    refused_summary "the item 'AI レビューと確認の結果' of the summary is not the fixed sentence"
    # a result written instead of it
    put_summary_only 's/^\(- \*\*AI レビューと確認の結果\*\*:\).*/\1 試験は全て通った。/'
    refused_summary "the item 'AI レビューと確認の結果' of the summary is not the fixed sentence"
    # a line added under it
    put_summary_only 's/^\(- \*\*AI レビューと確認の結果\*\*:.*\)$/\1\n  ai-review: pass/'
    refused_summary "the item 'AI レビューと確認の結果' of the summary is not the fixed sentence"
}

@test "summary: the old name of the fourth item is refused" {
    put_summary_only 's/\*\*AI レビューと確認の結果\*\*/**レビューと確認の結果**/'
    refused_summary "the summary has no item 'AI レビューと確認の結果'"
}

@test "summary: an empty item is refused, also one that holds only a comment, a mark or the next item's lines" {
    local label
    for label in 何を変えるか なぜ 気にすべき点 'AI レビューと確認の結果'; do
        put_summary_only "s/^\(- \*\*${label}\*\*:\).*/\1/"
        refused_summary "the item '$label' of the summary is empty"
    done
    put_summary_only 's/^\(- \*\*なぜ\*\*:\).*/\1 <!-- write the reason here -->/'
    refused_summary "the item 'なぜ' of the summary is empty"
    put_summary_only 's/^\(- \*\*なぜ\*\*:\).*/\1 -/'
    refused_summary "the item 'なぜ' of the summary is empty"
}

@test "summary: an item may run on to the next lines, an empty one is not filled by the section after the summary" {
    printf '## 判断のための要約\n\n- **何を変えるか**: 変える。\n- **なぜ**:\n  訳は次の行に書く。\n- **気にすべき点**:\n  - 本番: 出ない\n  - 費用: 増えない\n- **AI レビューと確認の結果**:\n\n## Change\n\nAdds a thing.\n' > "$BASE/body.md"
    refused_summary "the item 'AI レビューと確認の結果' of the summary is empty"
    printf '## 判断のための要約\n\n- **何を変えるか**: 変える。\n- **なぜ**:\n  訳は次の行に書く。\n- **気にすべき点**:\n  - 本番: 出ない\n  - 費用: 増えない\n- **AI レビューと確認の結果**:\n  マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。\n\n## Change\n\nAdds a thing.\n' > "$BASE/body.md"
    open_it
    [ "$status" -eq 0 ]
}

@test "summary: an empty last item is not filled by a code fence that follows" {
    printf '## 判断のための要約\n\n- **何を変えるか**: 変える。\n- **なぜ**: 訳。\n- **気にすべき点**: 点。\n- **AI レビューと確認の結果**:\n```text\nsome output\n```\n' > "$BASE/body.md"
    refused_summary "the item 'AI レビューと確認の結果' of the summary is empty"
}

@test "summary: a comment before the heading is fine" {
    { printf '<!-- the summary comes first -->\n\n'; printf '%s' "$SUMMARY_PULL"; printf '## Change\n\nx\n'; } > "$BASE/body.md"
    open_it
    [ "$status" -eq 0 ]
}

@test "summary: line ends of CRLF are fine" {
    { printf '%s' "$SUMMARY_PULL"; printf '## Change\n\nx\n'; } | sed 's/$/\r/' > "$BASE/body.md"
    printf 'p["body"] = p["body"].replace("\\r\\n", "\\n")\n' > "$FAKE_API/change.after"
    edit_it
    [ "$status" -eq 0 ]
}

@test "summary: the reason never shows the text of the body" {
    printf 'a-distinct-sentence-of-the-body\n## Change\n' > "$BASE/body.md"
    open_it
    [ "$status" -eq 1 ]
    [[ "$stderr" != *"a-distinct-sentence-of-the-body"* ]]
    put_summary_only 's/^\(- \*\*なぜ\*\*:\).*/\1/'
    printf 'a-distinct-sentence-of-the-body\n' >> "$BASE/body.md"
    edit_it
    [ "$status" -eq 1 ]
    [[ "$stderr" != *"a-distinct-sentence-of-the-body"* ]]
}

@test "summary: close is not asked for a summary (the note is only added to the body)" {
    pr_write demo close 7 "$BASE/note.md"
    [ "$status" -eq 0 ]
}

@test "summary: it is checked before the gate and before any read of GitHub" {
    printf 'about zebrafruit\n' > "$BASE/body.md"
    open_it
    stopped "the body has no summary section"
    [[ "$stderr" != *"leak gate"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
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
    local head
    head="$(printf '%s' "$SUMMARY_PULL" | wc -c)"
    { printf '%s' "$SUMMARY_PULL"; repeat x $((60001 - head)); } > "$BASE/body.md"
    edit_it
    stopped "longer than 60000 bytes"
    { printf '%s' "$SUMMARY_PULL"; repeat x $((60000 - head)); } > "$BASE/body.md"
    edit_it
    [ "$status" -eq 0 ]
}

@test "open: a pull request body of 60000 bytes is sent, one of 60001 is not" {
    local head
    head="$(printf '%s' "$SUMMARY_PULL" | wc -c)"
    { printf '%s' "$SUMMARY_PULL"; repeat x $((60001 - head)); } > "$BASE/body.md"
    open_it
    stopped "longer than 60000 bytes"
    { printf '%s' "$SUMMARY_PULL"; repeat x $((60000 - head)); } > "$BASE/body.md"
    open_it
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

# ── edit-body after the checks started ───────────────────────────────────────

# checkruns <python expression for the runs> [total] — the check runs of the head commit that the fake gh answers
checkruns() {
    python3 - "$FAKE_API/checkruns.json" "$1" "${2:-}" <<'PY'
import json, sys
path, runs, total = sys.argv[1:4]
runs = eval(runs)
json.dump({"total_count": int(total) if total else len(runs), "check_runs": runs}, open(path, "w"))
PY
}

RUN_STARTED='{"name": "ci", "app": {"id": 15368}, "started_at": "2026-12-10T10:00:00Z"}'
RUN_QUEUED='{"name": "ci", "app": {"id": 15368}, "started_at": None}'

# stopped_after_ci — the edit was refused because the checks started: exit 1, one ERROR line, nothing written
stopped_after_ci() {
    stopped "the checks of the head commit already started"
    [[ "$stderr" == *"--after-ci"* ]]
    [ "$(printf '%s\n' "$stderr" | grep -c '^ERROR: ')" -eq 1 ]
    [ "$(grep -c 'check-runs' "$FAKE_API/calls.log")" -eq 1 ]
}

@test "after-ci: edit-body writes while no check run of the head exists" {
    checkruns '[]'
    edit_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    [ -z "$stderr" ]
    sent_is '{"body": body}'
}

@test "after-ci: edit-body writes while the check runs are queued and none has started" {
    checkruns "[$RUN_QUEUED, $RUN_QUEUED]"
    edit_it
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    sent_is '{"body": body}'
}

@test "after-ci: edit-body stops with one ERROR line when a check run of the head has started" {
    checkruns "[$RUN_STARTED]"
    edit_it
    stopped_after_ci
}

@test "after-ci: one started run among queued ones stops, whatever its name and app" {
    checkruns "[$RUN_QUEUED, {\"name\": \"other\", \"app\": {\"id\": 1}, \"started_at\": \"2026-12-10T10:00:00Z\"}]"
    edit_it
    stopped_after_ci
}

@test "after-ci: the check runs are read for the head commit of the pull request" {
    pull "p['head'] = {'sha': '$SHA_A'}"
    checkruns "[$RUN_STARTED]"
    edit_it
    stopped_after_ci
    grep -q -- "commits/$SHA_A/check-runs?filter=all" "$FAKE_API/calls.log"
}

@test "after-ci: --after-ci writes the body, warns on standard error and does not read the check runs" {
    checkruns "[$RUN_STARTED]"
    pr_write demo edit-body 7 "$BASE/body.md" --after-ci
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]
    [[ "$stderr" == "WARNING: pr-write: "* ]]
    [[ "$stderr" == *"cannot be merged as dark"* ]]
    sent_is '{"body": body}'
    ! grep -q 'check-runs' "$FAKE_API/calls.log" || false
}

@test "after-ci: --after-ci still keeps the other checks of edit-body" {
    pull "p['head'] = {'sha': '$SHA_A'}"
    printf 'Present body without blocks.\n' > "$BASE/present.md"
    pull_with x "$SHA_A"
    put_blocks "$SHA_A"
    pr_write demo edit-body 7 "$BASE/body.md" --after-ci
    stopped "name the present head of the pull request"
    pull 'p["user"]["login"] = "other-bot[bot]"'
    pr_write demo edit-body 7 "$BASE/body.md" --after-ci
    stopped "was not opened by $APP"
}

@test "after-ci: the check runs cannot be read, so nothing is written" {
    : > "$FAKE_API/fail.checkruns"
    edit_it
    stopped "HTTP 502"
}

@test "after-ci: an answer that is not a list of check runs stops" {
    printf '{"total_count": 1}\n' > "$FAKE_API/checkruns.json"
    edit_it
    stopped "the check runs of the head commit cannot be read"
    printf '{"check_runs": []}\n' > "$FAKE_API/checkruns.json"
    edit_it
    stopped "the check runs of the head commit cannot be read"
    printf '{"total_count": 1, "check_runs": [3]}\n' > "$FAKE_API/checkruns.json"
    edit_it
    stopped "the check runs of the head commit cannot be read"
}

@test "after-ci: a list that is shorter than its total stops when none of the listed has started" {
    checkruns "[$RUN_QUEUED]" 2
    edit_it
    stopped "are not all read (1 of 2)"
}

@test "after-ci: the head commit cannot be read, so nothing is written" {
    pull 'del p["head"]'
    edit_it
    stopped "the head commit of the pull request cannot be read"
    pull 'p["head"] = {"sha": "xyz"}'
    edit_it
    stopped "the head commit of the pull request cannot be read"
}

@test "after-ci: --after-ci is accepted only after the last argument of edit-body" {
    pr_write demo edit-body 7 --after-ci "$BASE/body.md"
    wrong_usage "--after-ci may follow the last argument of edit-body only"
    pr_write demo close 7 "$BASE/note.md" --after-ci
    wrong_usage "--after-ci may follow the last argument of edit-body only"
    pr_write demo open ctr-1-thing "$BASE/title.txt" "$BASE/body.md" --after-ci
    wrong_usage "--after-ci may follow the last argument of edit-body only"
    pr_write demo retarget 7 --after-ci
    wrong_usage "--after-ci may follow the last argument of edit-body only"
    pr_write demo edit-body 7 "$BASE/body.md" --after-ci --after-ci
    wrong_usage "--after-ci may follow the last argument of edit-body only"
}

# ── edit-body --before-push: the body is written before the new head is pushed ────

# before_push_it <sha> — edit-body with the flag
before_push_it() { pr_write demo edit-body 7 "$BASE/body.md" --before-push "$1"; }

# the pull request: head SHA_A, whose checks have started, with the blocks of SHA_A in its body
old_head_ran() {
    { block_text C1 "$SHA_A" ok; } > "$BASE/present.md"
    pull_with x "$SHA_A"
    checkruns "[$RUN_STARTED]"
}

@test "before-push: the body of a new head is written although the checks of the old head ran, and a NOTE says to push" {
    old_head_ran
    put_blocks "$SHA_B" "new output"
    before_push_it "$SHA_B"
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL" ]
    [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]
    [[ "$stderr" == "NOTE: pr-write: "* ]]
    [[ "$stderr" == *"$SHA_B"* ]]
    [[ "$stderr" == *"push that commit next"* ]]
    sent_is '{"body": body}'
    ! grep -q 'check-runs' "$FAKE_API/calls.log" || false
}

@test "before-push: the same body is stopped without the flag (the stop of the started checks stays)" {
    old_head_ran
    put_blocks "$SHA_B" "new output"
    edit_it
    stopped_after_ci
    [[ "$stderr" == *"--before-push"* ]]
}

@test "before-push: a sha that is the present head of the pull request stops" {
    old_head_ran
    put_blocks "$SHA_A" "new output"
    before_push_it "$SHA_A"
    stopped "names the present head of the pull request"
}

@test "before-push: a block that does not name the sha stops" {
    old_head_ran
    put_blocks "$SHA_B" "new output"
    before_push_it "cccccccccccccccccccccccccccccccccccccccc"
    stopped "does not name the commit of --before-push"
}

@test "before-push: one block of two that does not name the sha stops" {
    old_head_ran
    { printf '%s' "$SUMMARY_PULL"; block_text C1 "$SHA_B" ok; block_text C2 "$SHA_A" ok; } > "$BASE/body.md"
    before_push_it "$SHA_B"
    stopped "does not name the commit of --before-push"
}

@test "before-push: a block without head= stops" {
    old_head_ran
    { printf '%s' "$SUMMARY_PULL"; printf '```verify-output C1 exit=0\nok\n```\n'; } > "$BASE/body.md"
    before_push_it "$SHA_B"
    stopped "does not name the commit of --before-push"
}

@test "before-push: a body without blocks is written for a new sha" {
    old_head_ran
    put_body 'A body that has no verify-output block.\n'
    before_push_it "$SHA_B"
    [ "$status" -eq 0 ]
    [[ "$stderr" == "NOTE: pr-write: "* ]]
    sent_is '{"body": body}'
}

@test "before-push: the head commit of the pull request cannot be read, so nothing is written" {
    old_head_ran
    pull 'del p["head"]'
    put_body 'A body that has no verify-output block.\n'
    before_push_it "$SHA_B"
    stopped "the head commit of the pull request cannot be read"
}

@test "before-push: a sha that is not 40 lower case hexadecimal characters is a wrong command line" {
    old_head_ran
    put_blocks "$SHA_B" "new output"
    before_push_it "${SHA_B:0:39}"
    wrong_usage "--before-push takes the commit id of the new head"
    before_push_it "${SHA_B^^}"
    wrong_usage "--before-push takes the commit id of the new head"
    before_push_it "main"
    wrong_usage "--before-push takes the commit id of the new head"
    pr_write demo edit-body 7 "$BASE/body.md" --before-push
    wrong_usage "--before-push <sha> may follow the last argument of edit-body only"
}

@test "before-push: with --after-ci in the same call it is a wrong command line (exit 2)" {
    old_head_ran
    put_blocks "$SHA_B" "new output"
    pr_write demo edit-body 7 "$BASE/body.md" --before-push "$SHA_B" --after-ci
    wrong_usage "--before-push and --after-ci cannot be given together"
    pr_write demo edit-body 7 "$BASE/body.md" --after-ci --before-push "$SHA_B"
    wrong_usage "--before-push and --after-ci cannot be given together"
}

@test "before-push: the flag is accepted only after the last argument of edit-body" {
    pr_write demo edit-body 7 --before-push "$SHA_B" "$BASE/body.md"
    wrong_usage "--before-push <sha> may follow the last argument of edit-body only"
    pr_write demo close 7 "$BASE/note.md" --before-push "$SHA_B"
    wrong_usage "--before-push <sha> may follow the last argument of edit-body only"
    pr_write demo edit-body 7 "$BASE/body.md" --before-push "$SHA_B" --before-push "$SHA_B"
    wrong_usage "--before-push <sha> may follow the last argument of edit-body only"
}

@test "before-push: the other checks of edit-body stay (author, leak gate)" {
    old_head_ran
    put_blocks "$SHA_B" "new output"
    pull 'p["user"]["login"] = "other-bot[bot]"'
    before_push_it "$SHA_B"
    stopped "was not opened by $APP"
}

@test "after-ci: without the flag the warning of --after-ci is unchanged and no NOTE is written" {
    old_head_ran
    put_blocks "$SHA_B" "new output"
    pr_write demo edit-body 7 "$BASE/body.md" --after-ci
    [ "$status" -eq 0 ]
    [[ "$stderr" == "WARNING: pr-write: "* ]]
    [[ "$stderr" != *"NOTE:"* ]]
}

@test "after-ci: retarget does not read the check runs" {
    checkruns "[$RUN_STARTED]"
    retarget_to ctr-2-other
    [ "$status" -eq 0 ]
    ! grep -q 'check-runs' "$FAKE_API/calls.log" || false
}

@test "after-ci: close does not read the check runs" {
    checkruns "[$RUN_STARTED]"
    close_it
    [ "$status" -eq 0 ]
    ! grep -q 'check-runs' "$FAKE_API/calls.log" || false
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

# ── close of a Dependabot pull request ───────────────────────────────────────

sha_of_text() {
    python3 -c 'import hashlib, sys; t = sys.argv[1].replace("\r\n", "\n").rstrip("\n"); print(hashlib.sha256(t.encode()).hexdigest())' "$1"
}

@test "close takes an open Dependabot pull request: note at the end of the body, sha256 before and after, author kept" {
    pull 'p["user"]["login"] = "dependabot[bot]"; p["body"] = "bump a from 1 to 2"'
    close_it
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    local note after before
    note="$(cat "$BASE/note.md")"
    after="bump a from 1 to 2"$'\n\n---\n\n'"$note"
    before="$(sha_of_text "bump a from 1 to 2")"
    [ "$(sha_of_text "$after")" != "$before" ]
    [ "$(printf '%s\n' "$output" | wc -l)" -eq 3 ]
    [ "$(printf '%s\n' "$output" | sed -n 1p)" = "7 $PR_URL closed" ]
    [ "$(printf '%s\n' "$output" | sed -n 2p)" = "body-before $before" ]
    [ "$(printf '%s\n' "$output" | sed -n 3p)" = "body-after $(sha_of_text "$after")" ]
    sent_is '{"body": "bump a from 1 to 2\n\n---\n\n" + note, "state": "closed"}'
    [ "$(writes)" -eq 1 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 3 ]
}

@test "close of a Dependabot pull request without a body hashes the empty body before" {
    pull 'p["user"]["login"] = "dependabot[bot]"; p["body"] = None'
    close_it
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | sed -n 2p)" = "body-before $(sha_of_text "")" ]
}

@test "close of a pull request of the App prints the one line only" {
    close_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL closed" ]
}

@test "close writes nothing to a merged Dependabot pull request" {
    pull 'p["user"]["login"] = "dependabot[bot]"; p["state"] = "closed"; p["merged"] = True'
    close_it
    stopped "pull request #7 is not open"
    pull 'p["user"]["login"] = "dependabot[bot]"; p["merged"] = True'
    close_it
    stopped "pull request #7 is merged"
}

@test "close writes nothing to a Dependabot pull request that is not open" {
    pull 'p["user"]["login"] = "dependabot[bot]"; p["state"] = "closed"'
    close_it
    stopped "pull request #7 is not open"
}

@test "close stops on a pull request of a person, also one named like Dependabot" {
    pull 'p["user"] = {"login": "example-owner", "type": "User"}'
    close_it
    stopped "was not opened by $APP or dependabot[bot]"
    pull 'p["user"] = {"login": "dependabot[bot]", "type": "User"}'
    close_it
    stopped "was not opened by $APP or dependabot[bot]"
}

@test "close stops on a pull request of another bot or without an author" {
    pull 'p["user"]["login"] = "other-bot[bot]"'
    close_it
    stopped "was not opened by $APP or dependabot[bot]"
    pull 'del p["user"]'
    close_it
    stopped "was not opened by"
}

@test "close of a Dependabot pull request sends nothing when the gate matches the note, and does not show it" {
    pull 'p["user"]["login"] = "dependabot[bot]"'
    printf 'about ZebraFruit\n' > "$BASE/note.md"
    close_it
    stopped "internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
}

@test "close of a Dependabot pull request fails when the author read back is not Dependabot" {
    pull 'p["user"]["login"] = "dependabot[bot]"'
    printf 'p["user"]["login"] = "other-bot[bot]"\n' > "$FAKE_API/change.after"
    close_it
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not as expected: author"* ]]
    [[ "$stderr" == *"the write was made"* ]]
}

@test "the other commands still stop on a Dependabot pull request" {
    pull 'p["user"]["login"] = "dependabot[bot]"'
    edit_it
    stopped "was not opened by $APP"
    retarget_to ctr-2-other
    stopped "was not opened by $APP"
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

# ── open as a draft, and ready ───────────────────────────────────────────────

@test "open asks for a draft and reads draft true back" {
    open_it
    [ "$status" -eq 0 ]
    python3 - "$FAKE_API/sent.json" <<'PY'
import json, sys
assert json.load(open(sys.argv[1]))["draft"] is True
PY
    [ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["draft"])' "$FAKE_API/pull.json")" = "True" ]
}

@test "open fails when the pull request read back is not a draft" {
    : > "$FAKE_API/open.notdraft"
    open_it
    incomplete "not as expected: draft"
}

@test "open has no option that turns the draft off" {
    pr_write demo open ctr-1-thing "$BASE/title.txt" "$BASE/body.md" --draft=false
    wrong_usage "after the 3 arguments of open only '--base <branch>' may follow"
    [ ! -e "$FAKE_API/sent.json" ]
}

# draft_pull [head sha] — the stored pull request #7: a draft with a node id, the head commit
# of the contract branch of issue #1, approved before the contract check of the head started
# (and before the statuses of gate_statuses)
draft_pull() {
    pull "p['draft'] = True; p['node_id'] = 'PR_kwDOexample7'; p['head'] = {'sha': '${1:-$SHA_A}', 'ref': 'ctr-1-thing'}; p['body'] = 'Closes #1'"
    events 1 '[lab("2025-12-31T23:00:00Z", 11)]'
    runs '[run("2025-12-31T23:30:00Z")]'
}

# events <issue number> <python list expression> — the events of an issue. In the expression:
# lab(time, id[, actor[, app]]) / unlab(…) add or remove the label 'approved', closed(time,
# id, actor) closes; OWNER is the approver, APPBOT the GitHub App.
events() {
    python3 - "$FAKE_API/events.$1.json" "$2" "$APP" <<'PY'
import json, sys
path, expression, app = sys.argv[1:4]
OWNER = {"login": "example-owner", "type": "User"}
APPBOT = {"login": app, "type": "Bot"}

def lab(time, ident, actor=OWNER, via=None, event="labeled", label="approved"):
    return {"event": event, "id": ident, "created_at": time, "actor": actor, "label": {"name": label},
            "performed_via_github_app": via}

def unlab(time, ident, actor=OWNER):
    return lab(time, ident, actor, event="unlabeled")

def closed(time, ident, actor):
    return {"event": "closed", "id": ident, "created_at": time, "actor": actor}

json.dump(eval(expression), open(path, "w"))
PY
}

# runs <python list expression> — the check runs of the head commit. run(started_at[, name[, slug]])
runs() {
    python3 - "$FAKE_API/checkruns.json" "$1" <<'PY'
import json, sys
path, expression = sys.argv[1:3]

def run(started, name="contract", slug="github-actions"):
    return {"name": name, "started_at": started, "app": {"slug": slug}}

items = eval(expression)
json.dump({"total_count": len(items), "check_runs": items}, open(path, "w"))
PY
}

# gate_statuses <python list expression> — the statuses of the head commit the fake gh answers.
# In the expression: ai(state, minute, id[, description[, creator]]) and ci(state, minute, id)
# make one status of ai-review / ci-attest; REVIEWER is the creator that the rules file
# names as the reviewer.
gate_statuses() {
    python3 - "$FAKE_API/statuses.json" "$1" "$REPO/scripts/factory/dark-rules.yaml" <<'PY'
import json, sys, yaml
path, expression, rules = sys.argv[1:4]
reviewer = yaml.safe_load(open(rules, encoding="utf-8"))["reviewer"]
REVIEWER = {"login": reviewer["login"], "id": reviewer["user_id"], "type": "Bot"}

def status(context, state, minute, ident, description, creator):
    return {"context": context, "state": state, "description": description, "id": ident,
            "created_at": "2026-01-01T00:%02d:00Z" % minute, "creator": creator}

def ai(state, minute, ident, description=None, creator=REVIEWER):
    if description is None:
        description = "AI review: pass" if state == "success" else "AI review: fail"
    return status("ai-review", state, minute, ident, description, creator)

def ci(state, minute, ident):
    return status("ci-attest", state, minute, ident, "CI attestation", REVIEWER)

json.dump(eval(expression), open(path, "w"))
PY
}

# both_pass — an ai-review and a ci-attest status, both a success
both_pass() {
    gate_statuses '[ci("success", 2, 102), ai("success", 1, 101)]'
}

ready_it() { pr_write demo ready 7 "${1:-$SHA_A}"; }

@test "ready: with an open draft, a success of ai-review and a success of ci-attest it marks the pull request ready" {
    draft_pull
    both_pass
    ready_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL ready" ]
    [ -z "$stderr" ]
    [ "$(writes)" -eq 1 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 8 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/commits/$SHA_A/statuses?per_page=100" ]
    [ "$(sed -n 3p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/issues/1" ]
    [ "$(sed -n 4p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/issues/1/events?per_page=100&page=1" ]
    [[ "$(sed -n 5p "$FAKE_API/calls.log")" == "api graphql -f query=query("*"lastEditedAt"*"number=1" ]]
    [ "$(sed -n 6p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/commits/$SHA_A/check-runs?filter=all&per_page=100" ]
    [ "$(sed -n 7p "$FAKE_API/calls.log")" = "api --method POST graphql --input -" ]
    [ "$(sed -n 8p "$FAKE_API/calls.log")" = "api --method GET repos/$REPO_NAME/pulls/7" ]
    python3 - "$FAKE_API/sent.json" <<'PY'
import json, sys
sent = json.load(open(sys.argv[1]))
assert sorted(sent) == ["query", "variables"], sent
assert sent["variables"] == {"id": "PR_kwDOexample7"}, sent
assert "markPullRequestReadyForReview" in sent["query"] and sent["query"].startswith("mutation"), sent
PY
    [ "$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["draft"], p["head"]["sha"])' "$FAKE_API/pull.json")" = "False $SHA_A" ]
}

@test "ready: the context names of the statuses are read without regard to the case of the letters" {
    draft_pull
    gate_statuses '[dict(ci("success", 2, 102), context="CI-Attest"), dict(ai("success", 1, 101), context="AI-review")]'
    ready_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL ready" ]
}

@test "ready: a head that is not the sha given stops before anything is sent" {
    draft_pull "$SHA_B"
    both_pass
    ready_it "$SHA_A"
    stopped "is not the sha given"
}

@test "ready: a pull request that is not a draft stops" {
    draft_pull
    pull "p['draft'] = False; p['node_id'] = 'PR_kwDOexample7'; p['head'] = {'sha': '$SHA_A'}"
    both_pass
    ready_it
    stopped "is not a draft"
}

@test "ready: a pull request whose draft state is not said stops" {
    pull "p['node_id'] = 'PR_kwDOexample7'; p['head'] = {'sha': '$SHA_A'}"
    both_pass
    ready_it
    stopped "is not a draft"
}

@test "ready: a pull request that is not open stops" {
    pull "p['draft'] = True; p['state'] = 'closed'; p['node_id'] = 'PR_kwDOexample7'; p['head'] = {'sha': '$SHA_A'}"
    both_pass
    ready_it
    stopped "is not open"
}

@test "ready: a pull request that the App did not open stops" {
    pull "p['draft'] = True; p['user'] = {'login': 'someone', 'type': 'User'}; p['node_id'] = 'PR_kwDOexample7'; p['head'] = {'sha': '$SHA_A'}"
    both_pass
    ready_it
    stopped "was not opened by"
}

@test "ready: a pull request without a node id stops" {
    pull "p['draft'] = True; p['head'] = {'sha': '$SHA_A'}"
    both_pass
    ready_it
    stopped "no usable node id"
}

@test "ready: a head without an ai-review status stops" {
    draft_pull
    gate_statuses '[ci("success", 1, 101)]'
    ready_it
    stopped "has no 'ai-review' status"
}

@test "ready: a head without a ci-attest status stops" {
    draft_pull
    gate_statuses '[ai("success", 1, 101)]'
    ready_it
    stopped "has no 'ci-attest' status"
}

@test "ready: a head with no status at all stops" {
    draft_pull
    ready_it
    stopped "has no 'ai-review' status"
}

@test "ready: an ai-review status that is not a success stops" {
    draft_pull
    gate_statuses '[ci("success", 2, 102), ai("failure", 1, 101)]'
    ready_it
    stopped "latest 'ai-review' status of the head commit is not a pass"
}

@test "ready: a ci-attest status that is not a success stops" {
    draft_pull
    gate_statuses '[ci("pending", 2, 102), ai("success", 1, 101)]'
    ready_it
    stopped "'ci-attest' status that is not a success"
}

@test "ready: older failures of ai-review followed by a pass of the same head mark it ready" {
    draft_pull
    gate_statuses '[ai("success", 5, 105), ci("success", 6, 106), ai("error", 3, 103), ai("failure", 1, 101)]'
    ready_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL ready" ]
    [ -z "$stderr" ]
    [ "$(writes)" -eq 1 ]
}

@test "ready: a failure of ai-review after a pass stops" {
    draft_pull
    gate_statuses '[ai("failure", 3, 103), ci("success", 2, 102), ai("success", 1, 101)]'
    ready_it
    stopped "latest 'ai-review' status of the head commit is not a pass"
}

@test "ready: a latest success of ai-review that does not say 'AI review: pass' stops" {
    draft_pull
    for said in '"AI review: passed"' '"AI review: pass "' '"ai review: pass"' '""' 'None'; do
        gate_statuses "[ai('failure', 1, 101), ci('success', 2, 102), dict(ai('success', 3, 103), description=$said)]"
        ready_it
        stopped "latest 'ai-review' status of the head commit is not a pass"
    done
}

@test "ready: one ai-review status that the reviewer did not write stops" {
    draft_pull
    for creator in 'dict(REVIEWER, login="someone[bot]")' 'dict(REVIEWER, id=REVIEWER["id"] + 1)' \
        'dict(REVIEWER, type="User")' 'dict(REVIEWER, id=str(REVIEWER["id"]))' 'None'; do
        # an older one, next to a later pass of the reviewer
        gate_statuses "[ai('success', 1, 101, creator=$creator), ci('success', 2, 102), ai('success', 3, 103)]"
        ready_it
        stopped "that the reviewer did not write"
    done
}

@test "ready: of two ai-review statuses of the same time the greater id is the latest (a pass)" {
    draft_pull
    gate_statuses '[ai("failure", 1, 101), ai("success", 1, 102), ci("success", 2, 103)]'
    ready_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 $PR_URL ready" ]
}

@test "ready: of two ai-review statuses of the same time the greater id is the latest (a failure)" {
    draft_pull
    gate_statuses '[ai("success", 1, 101), ai("failure", 1, 102), ci("success", 2, 103)]'
    ready_it
    stopped "latest 'ai-review' status of the head commit is not a pass"
}

@test "ready: an ai-review status whose time or id cannot be read stops" {
    draft_pull
    for broken in 'created_at="yesterday"' 'created_at=None' 'id="101"' 'id=None'; do
        gate_statuses "[dict(ai('success', 1, 101), $broken), ci('success', 2, 102)]"
        ready_it
        stopped "the time or the id of an 'ai-review' status cannot be read"
    done
}

@test "ready: an older ci-attest that is not a success still stops" {
    draft_pull
    gate_statuses '[ci("success", 3, 103), ai("success", 2, 102), ci("failure", 1, 101)]'
    ready_it
    stopped "'ci-attest' status that is not a success"
}

@test "ready: three ai-review statuses that are not a success stop even with a later pass" {
    draft_pull
    gate_statuses '[ai("failure", 1, 101), ai("error", 2, 102), ai("failure", 3, 103), ai("success", 4, 104), ci("success", 5, 105)]'
    ready_it
    stopped "3 'ai-review' statuses that are not a success"
}

@test "ready: statuses that cannot be read stop it" {
    draft_pull
    both_pass
    : > "$FAKE_API/fail.statuses"
    ready_it
    stopped "failed (exit 1)"
}

@test "ready: a pull request that cannot be read stops it" {
    : > "$FAKE_API/fail.get"
    ready_it
    stopped "failed (exit 1)"
}

@test "ready: a list of 100 statuses is not all read and stops it" {
    draft_pull
    gate_statuses '[{"context": "other", "state": "success"}] * 100'
    ready_it
    stopped "are not all read"
}

@test "ready: a wrong command line is exit 2 and nothing is called" {
    pr_write demo ready 7
    wrong_usage "ready takes 2 arguments (found 1)"
    pr_write demo ready 7 abc123
    wrong_usage "the head sha must be the 40 lower case hexadecimal characters"
    pr_write demo ready 7 "$(repeat A 40)"
    wrong_usage "the head sha must be the 40 lower case hexadecimal characters"
    pr_write demo ready seven "$SHA_A"
    wrong_usage "the PR number must be a positive integer"
    pr_write demo ready 7 "$SHA_A" --after-ci
    wrong_usage "may follow the last argument of edit-body only"
}

@test "ready: a project without an approver stops before GitHub is read" {
    sed -i '/approver:/d' "$BASE/projects.yaml"
    ready_it
    stopped "no usable 'approver'"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "ready: a project that is not a factory project stops" {
    pr_write plain ready 7 "$SHA_A"
    stopped "is not a factory project"
}

@test "ready: an answer of GraphQL with errors says that the write may have been made" {
    draft_pull
    both_pass
    : > "$FAKE_API/graphql.errors"
    ready_it
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: pr-write: "* ]]
    [[ "$stderr" == *"the response has errors"* ]]
    [[ "$stderr" == *"the write may have been made"* ]]
    [ "$(writes)" -eq 1 ]
}

@test "ready: a pull request that is still a draft when read back fails and says that the write was made" {
    draft_pull
    both_pass
    : > "$FAKE_API/graphql.nochange"
    ready_it
    incomplete "not as expected: draft"
    [[ "$stderr" == *"pull request #7 was marked ready for review ($PR_URL)"* ]]
}

@test "ready: a head that changed when read back fails and says that the write was made" {
    draft_pull
    both_pass
    : > "$FAKE_API/graphql.newhead"
    ready_it
    incomplete "not as expected: head sha"
}

@test "ready: an author that is not the App when read back fails" {
    draft_pull
    both_pass
    printf 'p["user"] = {"login": "example-owner", "type": "User"}\n' > "$FAKE_API/change.after"
    ready_it
    incomplete "not as expected: author"
}

@test "ready: a read back that cannot be read says that the write was made" {
    draft_pull
    both_pass
    : > "$FAKE_API/fail.readback"
    ready_it
    incomplete "failed (exit 1)"
}

# ── ready: condition K and the age of the pass ───────────────────────────────

K_TEXT="the contract was approved after the last run of the contract check started"
OLD_PASS_TEXT="the latest pass of the review is older than the approval of the contract"

# at <time of the approval> <time of the start of the contract check> <time of the pass>
at() {
    draft_pull
    gate_statuses "[ci('success', 2, 102), dict(ai('success', 1, 101), created_at='$3')]"
    events 1 "[lab('$1', 11)]"
    runs "[run('$2')]"
}

@test "ready: K holds when the approval is before the start of the contract check" {
    at 2026-01-01T00:00:00Z 2026-01-01T00:00:01Z 2026-01-01T00:00:02Z
    ready_it
    [ "$status" -eq 0 ]
}

@test "ready: K stops when the approval and the start of the contract check are the same second" {
    at 2026-01-01T00:00:01Z 2026-01-01T00:00:01Z 2026-01-01T00:00:02Z
    ready_it
    stopped "$K_TEXT"
}

@test "ready: K stops when the contract was approved after the contract check started" {
    at 2026-01-01T00:00:02Z 2026-01-01T00:00:01Z 2026-01-01T00:00:03Z
    ready_it
    stopped "$K_TEXT"
}

@test "ready: K stops when A or S cannot be read" {
    draft_pull
    both_pass
    events 1 '[]'
    ready_it
    stopped "no event shows who approved contract #1"
    events 1 '[unlab("2025-12-31T23:00:00Z", 11)]'
    ready_it
    stopped "was removed after it was last added"
    events 1 '[lab("yesterday", 11)]'
    ready_it
    stopped "the time or the id of an 'approved' event cannot be read"
    : > "$FAKE_API/fail.events"
    ready_it
    stopped "failed (exit 1)"
    rm -- "${FAKE_API:?}/fail.events"
    draft_pull
    for none in '[]' '[run("2025-12-31T23:30:00Z", name="verify")]' '[run("2025-12-31T23:30:00Z", slug="other-app")]'; do
        runs "$none"
        ready_it
        stopped "no run of the contract check"
    done
    for broken in None '"yesterday"'; do
        runs "[run('2025-12-31T23:30:00Z'), run($broken)]"
        ready_it
        stopped "the start of a run of the contract check cannot be read"
    done
    : > "$FAKE_API/fail.checkruns"
    ready_it
    stopped "failed (exit 1)"
}

@test "ready: K takes the latest labeling, of any case, and the latest run of the contract check" {
    at 2026-01-01T00:00:00Z 2026-01-01T00:00:01Z 2026-01-01T00:00:09Z
    events 1 '[lab("2026-01-01T00:00:00Z", 11), lab("2026-01-01T00:00:05Z", 12, label="Approved"), lab("2026-01-01T00:00:06Z", 13, label="light")]'
    runs '[run("2026-01-01T00:00:01Z"), run("2026-01-01T00:00:08Z", name="verify")]'
    ready_it
    stopped "$K_TEXT"
    runs '[run("2026-01-01T00:00:01Z"), run("2026-01-01T00:00:06Z")]'
    ready_it
    [ "$status" -eq 0 ]
}

@test "ready: the events of the contract are read over more than one page" {
    draft_pull
    both_pass
    events 1 '[lab("2025-12-31T22:00:00Z", n, label="x") for n in range(100)] + [lab("2025-12-31T23:00:00Z", 200)]'
    ready_it
    [ "$status" -eq 0 ]
    grep -q -- 'issues/1/events?per_page=100&page=2' "$FAKE_API/calls.log"
}

@test "ready: a pass of the review after the approval marks it ready" {
    at 2026-01-01T00:00:00Z 2026-01-01T00:00:05Z 2026-01-01T00:00:01Z
    ready_it
    [ "$status" -eq 0 ]
}

@test "ready: a pass of the review in the same second as the approval stops" {
    at 2026-01-01T00:00:01Z 2026-01-01T00:00:05Z 2026-01-01T00:00:01Z
    ready_it
    stopped "$OLD_PASS_TEXT"
}

@test "ready: a pass of the review before the approval stops" {
    at 2026-01-01T00:00:03Z 2026-01-01T00:00:05Z 2026-01-01T00:00:01Z
    ready_it
    stopped "$OLD_PASS_TEXT"
}

@test "ready: a pass of the review whose time cannot be read stops" {
    at 2026-01-01T00:00:00Z 2026-01-01T00:00:05Z yesterday
    ready_it
    stopped "the time or the id of an 'ai-review' status cannot be read"
}

@test "ready: a contract approved again after the run of the contract check stops with K" {
    # the run of the contract check read the old body; the contract was approved again later
    at 2026-12-14T22:39:24Z 2026-12-14T15:56:02Z 2026-12-14T16:30:00Z
    ready_it
    stopped "$K_TEXT"
}

# approved, checked and reviewed in this order: ready passes unless the approval no longer stands
approved_checked_reviewed() {
    at 2026-12-14T15:37:00Z 2026-12-14T15:56:00Z 2026-12-14T16:07:00Z
}

@test "ready: an approval removed after the check and the review stops before the contract is approved again" {
    approved_checked_reviewed
    events 1 '[lab("2026-12-14T15:37:00Z", 11), unlab("2026-12-14T16:23:00Z", 12, APPBOT)]'
    printf '"2026-12-14T16:23:01Z"' > "$FAKE_API/edited.json"
    ready_it
    stopped "the approval of contract #1 was removed after it was last added"
}

@test "ready: a latest 'approved' event that is unlabeled stops" {
    approved_checked_reviewed
    events 1 '[lab("2026-12-14T15:37:00Z", 11), unlab("2026-12-14T16:23:00Z", 12)]'
    ready_it
    stopped "was removed after it was last added"
}

@test "ready: an approval that the approver did not add stops" {
    approved_checked_reviewed
    events 1 '[lab("2026-12-14T15:37:00Z", 11, {"login": "someone", "type": "User"})]'
    ready_it
    stopped "was not added by the approver"
}

@test "ready: an approval added through a GitHub App stops" {
    approved_checked_reviewed
    events 1 '[lab("2026-12-14T15:37:00Z", 11, via={"slug": "x"})]'
    ready_it
    stopped "added through a GitHub App"
}

@test "ready: a contract edited after its approval stops" {
    approved_checked_reviewed
    printf '"2026-12-14T16:23:00Z"' > "$FAKE_API/edited.json"
    ready_it
    stopped "was edited after it was approved"
}

@test "ready: a description that names no single contract of the branch stops" {
    draft_pull
    both_pass
    for change in "p['body'] = 'nothing'" "p['body'] = 'Closes #2'" "p['body'] = 'Closes #1 and fixes #2'" \
        "p['body'] = 'closes #1'" "p['head']['ref'] = 'feature/x'"; do
        pull "p['draft'] = True; p['node_id'] = 'PR_kwDOexample7'; p['head'] = {'sha': '$SHA_A', 'ref': 'ctr-1-thing'}; p['body'] = 'Closes #1'; $change"
        ready_it
        stopped "pull request #7"
    done
}

# ── recheck: close and reopen ────────────────────────────────────────────────

# open_pull_of_contract [python statement] — an open pull request of contract #1 with an approval
open_pull_of_contract() {
    pull "p['draft'] = False; p['head'] = {'sha': '$SHA_A', 'ref': 'ctr-1-thing'}; p['body'] = 'Closes #1'; ${1:-}"
    events 1 '[lab("2026-01-01T00:00:00Z", 11)]'
}

recheck_it() { pr_write demo recheck 7 "${1:-$SHA_A}"; }

# sent_log <line>… — the request bodies, in order, and nothing else
sent_log() {
    [ "$(cat "$FAKE_API/sent.log")" = "$(printf '%s\n' "$@")" ]
}

stored() {
    python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$FAKE_API/pull.json" "$1"
}

@test "recheck: closes and reopens, sends the state only and reads both back" {
    open_pull_of_contract
    recheck_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 rechecked $SHA_A" ]
    [ -z "$stderr" ]
    sent_log '{"state": "closed"}' '{"state": "open"}'
    [ "$(writes)" -eq 2 ]
    [ "$(stored 'p["state"], p["body"], p["title"], p["draft"]')" = "('open', 'Closes #1', 'Add a thing', False)" ]
    diff <(sed 's/query=query(.*}}}/query=Q/' "$FAKE_API/calls.log") - <<EOF
api --method GET repos/$REPO_NAME/pulls/7
api --method GET repos/$REPO_NAME/issues/1
api --method GET repos/$REPO_NAME/issues/1/events?per_page=100&page=1
api graphql -f query=Q -f owner=example-owner -f repo=demo-app -F number=1
api --method PATCH repos/$REPO_NAME/pulls/7 --input -
api --method GET repos/$REPO_NAME/pulls/7
api --method PATCH repos/$REPO_NAME/pulls/7 --input -
api --method GET repos/$REPO_NAME/pulls/7
EOF
}

@test "recheck: a draft stays a draft" {
    open_pull_of_contract "p['draft'] = True"
    recheck_it
    [ "$status" -eq 0 ]
    [ "$(stored 'p["draft"]')" = "True" ]
}

@test "recheck: a close that does not show when read back stops before the reopening" {
    open_pull_of_contract
    printf 'p["state"] = "open"\n' > "$FAKE_API/change.after"
    recheck_it
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"not as expected: state"* ]]
    [[ "$stderr" == *"may be left closed"* ]]
    sent_log '{"state": "closed"}'
}

@test "recheck: a failed close says so and does not reopen" {
    open_pull_of_contract
    : > "$FAKE_API/fail.write"
    recheck_it
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"the write may have been made"* ]]
    [ "$(writes)" -eq 1 ]
}

@test "recheck: a reopening that fails says that the pull request is left closed, and a second run only reopens" {
    open_pull_of_contract
    : > "$FAKE_API/fail.reopen"
    recheck_it
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"pull request #7 is left closed"* ]]
    [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]
    [ "$(stored 'p["state"]')" = "closed" ]

    rm -- "${FAKE_API:?}/fail.reopen" "${FAKE_API:?}/sent.log" "${FAKE_API:?}/sent.json"
    events 7 '[closed("2026-01-02T00:00:00Z", 21, APPBOT)]'
    recheck_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 rechecked $SHA_A" ]
    sent_log '{"state": "open"}'
}

@test "recheck: a pull request that is still closed when read back after the reopening is left closed" {
    open_pull_of_contract
    printf 'p["state"] = "closed"\n' > "$FAKE_API/change.after"
    recheck_it
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"pull request #7 is left closed"* ]]
    sent_log '{"state": "closed"}' '{"state": "open"}'
}

@test "recheck: a head, draft flag or author that changed over the reopening fails" {
    for pair in 'head sha|p["head"] = {"sha": "e" * 40}' 'draft|p["draft"] = True' \
        'author|p["user"] = {"login": "example-owner", "type": "User"}'; do
        open_pull_of_contract
        printf 'if p["state"] == "open": %s\n' "${pair#*|}" > "$FAKE_API/change.after"
        rm -f -- "${FAKE_API:?}/sent.log" "${FAKE_API:?}/sent.json"
        recheck_it
        [ "$status" -eq 1 ]
        [ -z "$output" ]
        [[ "$stderr" == *"not as expected: ${pair%%|*}"* ]]
        sent_log '{"state": "closed"}' '{"state": "open"}'
    done
}

@test "recheck: a closed pull request is taken only when the App closed it last" {
    open_pull_of_contract "p['state'] = 'closed'"
    for closings in '[]' '[closed("2026-01-02T00:00:00Z", 21, OWNER)]' \
        '[closed("2026-01-02T00:00:00Z", 21, APPBOT), closed("2026-01-03T00:00:00Z", 22, OWNER)]' \
        '[closed("2026-01-02T00:00:00Z", 21, {"login": "other-bot[bot]", "type": "Bot"})]' \
        '[closed("2026-01-02T00:00:00Z", 21, None)]'; do
        events 7 "$closings"
        recheck_it
        stopped "was not closed last by"
    done
}

@test "recheck: a closed pull request that is merged stops" {
    open_pull_of_contract "p['state'] = 'closed'; p['merged'] = True"
    events 7 '[closed("2026-01-02T00:00:00Z", 21, APPBOT)]'
    recheck_it
    stopped "is merged"
}

@test "recheck: a closed pull request with an approval that no longer stands stays closed" {
    open_pull_of_contract "p['state'] = 'closed'"
    events 7 '[closed("2026-01-02T00:00:00Z", 21, APPBOT)]'
    events 1 '[lab("2026-01-01T00:00:00Z", 11), unlab("2026-01-01T00:00:01Z", 12)]'
    recheck_it
    stopped "was removed after it was last added"
}

@test "recheck: the approval must be the latest labeling, by the approver, not through an App" {
    open_pull_of_contract
    events 1 '[]'
    recheck_it
    stopped "no event shows who approved"
    events 1 '[lab("2026-01-01T00:00:00Z", 11), unlab("2026-01-01T00:00:01Z", 12)]'
    recheck_it
    stopped "was removed after it was last added"
    for actor in APPBOT '{"login": "someone", "type": "User"}' '{"login": "example-owner", "type": "Bot"}' None; do
        events 1 "[lab('2026-01-01T00:00:00Z', 11, $actor)]"
        recheck_it
        stopped "was not added by the approver"
    done
    events 1 '[lab("2026-01-01T00:00:00Z", 11, via={"slug": "x"})]'
    recheck_it
    stopped "added through a GitHub App"
    events 1 '[{k: v for k, v in lab("2026-01-01T00:00:00Z", 11).items() if k != "performed_via_github_app"}]'
    recheck_it
    stopped "added through a GitHub App"
}

@test "recheck: a contract edited at or after its approval stops" {
    open_pull_of_contract
    for edited in '"2026-01-01T00:00:00Z"' '"2026-01-01T00:00:01Z"'; do
        printf '%s' "$edited" > "$FAKE_API/edited.json"
        recheck_it
        stopped "was edited after it was approved"
    done
    for broken in '"yesterday"' '7' '"ERRORS"'; do
        printf '%s' "$broken" > "$FAKE_API/edited.json"
        recheck_it
        stopped "the last edit of issue #1"
    done
    : > "$FAKE_API/fail.lastedit"
    recheck_it
    stopped "failed (exit 1)"
}

@test "recheck: a contract edited before its approval passes" {
    open_pull_of_contract
    printf '"2025-12-31T23:59:59Z"' > "$FAKE_API/edited.json"
    recheck_it
    [ "$status" -eq 0 ]
}

@test "recheck: a pull request that the App did not open stops" {
    open_pull_of_contract "p['user'] = {'login': 'someone', 'type': 'User'}"
    recheck_it
    stopped "was not opened by"
}

@test "recheck: a head branch that is not a contract branch stops" {
    open_pull_of_contract "p['head']['ref'] = 'feature/x'"
    recheck_it
    stopped "is not a contract branch"
}

@test "recheck: a description that names another contract stops" {
    open_pull_of_contract "p['body'] = 'Closes #2'"
    recheck_it
    stopped "name different contracts"
}

@test "recheck: a head that is not the sha given stops" {
    open_pull_of_contract
    recheck_it "$SHA_B"
    stopped "is not the sha given"
}

@test "recheck: a pull request whose draft state is not said stops" {
    open_pull_of_contract "del p['draft']"
    recheck_it
    stopped "does not say whether it is a draft"
}

@test "recheck: a project without an approver stops before GitHub is read" {
    sed -i '/approver:/d' "$BASE/projects.yaml"
    recheck_it
    stopped "no usable 'approver'"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "recheck: a wrong command line is exit 2 and nothing is called" {
    pr_write demo recheck 7
    wrong_usage "recheck takes 2 arguments (found 1)"
    pr_write demo recheck 7 abc123
    wrong_usage "the head sha must be the 40 lower case hexadecimal characters"
    pr_write demo recheck 7 "$SHA_A" --after-ci
    wrong_usage "may follow the last argument of edit-body only"
    [[ "$stderr" == *"pr-write <project_id> recheck <PR number> <head sha>"* ]]
}

@test "the usage and the list of commands name ready" {
    pr_write demo merge 7 "$BASE/body.md"
    wrong_usage "ready"
    [[ "$stderr" == *"pr-write <project_id> ready <PR number> <head sha>"* ]]
}

# ── standing contracts: a dependency contract without an approval of its own ─────

CASES_REL=tests/factory/standing_contract_cases.yaml

# world <case> — the issues of one case: the dependency contract #1 and the standing contract #5
world() {
    python3 "$REPO/tests/factory/standing_contract_world.py" "$REPO/$CASES_REL" "$1" "$FAKE_API" \
        1 5 example-owner demo
}

# names <pass|stop> — the names of the cases of the shared table
names() {
    python3 "$REPO/tests/factory/standing_contract_world.py" "$REPO/$CASES_REL" --names "$1"
}

# standing_ready [approved at] [check started] [pass minute] — a draft to be marked ready: the
# contract check after the approval of #5 (00:00:10) and the pass of the review after it
standing_ready() {
    draft_pull
    [ -z "${1:-}" ] || events 5 "[lab('$1', 1)]"
    runs "[run('${2:-2026-01-01T00:00:20Z}')]"
    gate_statuses "[ci('success', 2, 102), ai('success', ${3:-1}, 101)]"
}

# expected <case> — a text of the reason that pr-write gives for a case that stops
expected() {
    case $1 in
        standing_missing) echo "failed (exit 1)" ;;
        standing_is_a_pull_request) echo "#5 is a pull request" ;;
        standing_closed) echo "#5 is not open" ;;
        standing_without_contract_label) echo "does not have the 'contract' label" ;;
        standing_without_approved_label) echo "does not have the 'approved' label" ;;
        standing_approval_removed) echo "contract #5 was removed" ;;
        standing_approved_by_a_bot | standing_approved_by_another_user) echo "#5 was not added by the approver" ;;
        standing_approved_through_an_app) echo "#5 was added through a GitHub App" ;;
        standing_edited_after_the_approval | standing_edited_in_the_second_of_the_approval)
            echo "contract #5 was edited after it was approved" ;;
        standing_with_another_id | standing_without_standing_for | standing_for_something_else | \
            standing_of_another_product | standing_that_names_a_standing_approval)
            echo "#5 is not the standing contract of this product" ;;
        key_is_text | key_is_true | key_is_zero | key_is_its_own_number) echo "does not name another issue" ;;
        dependency_has_both_keys) echo "a standing contract is not the contract of a change" ;;
        criteria_*) echo "are not those of the standing contract #5" ;;
        dependency_with_after_merge) echo "has an 'after_merge' list" ;;
        dependency_of_another_product) echo "is not that of the standing contract" ;;
        dependency_with_another_id) echo "does not match the issue" ;;
        *) echo "no expected text for $1" ;;
    esac
}

@test "standing table: ready marks every case that passes" {
    local name
    for name in $(names pass); do
        echo "case $name"
        rm -f -- "${FAKE_API:?}/sent.json" "${FAKE_API:?}/calls.log"
        standing_ready
        world "$name"
        ready_it
        [ "$status" -eq 0 ]
        [ "$output" = "7 $PR_URL ready" ]
    done
}

@test "standing table: ready stops every case that stops, for its reason" {
    local name count=0
    for name in $(names stop); do
        echo "case $name"
        rm -f -- "${FAKE_API:?}/calls.log"
        standing_ready
        world "$name"
        ready_it
        stopped "$(expected "$name")"
        count=$((count + 1))
    done
    [ "$count" -ge 20 ]
}

@test "standing table: recheck closes and reopens every case that passes" {
    local name
    for name in $(names pass); do
        echo "case $name"
        rm -f -- "${FAKE_API:?}/sent.json" "${FAKE_API:?}/sent.log" "${FAKE_API:?}/calls.log"
        open_pull_of_contract
        world "$name"
        recheck_it
        [ "$status" -eq 0 ]
        sent_log '{"state": "closed"}' '{"state": "open"}'
    done
}

@test "standing table: recheck stops every case that stops, for its reason" {
    local name
    for name in $(names stop); do
        echo "case $name"
        rm -f -- "${FAKE_API:?}/calls.log"
        open_pull_of_contract
        world "$name"
        recheck_it
        stopped "$(expected "$name")"
    done
}

@test "standing: ready reads the approval of the standing contract and never that of the contract" {
    standing_ready
    world good_pair
    ready_it
    [ "$status" -eq 0 ]
    diff <(sed 's/query=query(.*}}}/query=Q/' "$FAKE_API/calls.log") - <<EOF
api --method GET repos/$REPO_NAME/pulls/7
api --method GET repos/$REPO_NAME/commits/$SHA_A/statuses?per_page=100
api --method GET repos/$REPO_NAME/issues/1
api --method GET repos/$REPO_NAME/issues/5
api --method GET repos/$REPO_NAME/issues/5/events?per_page=100&page=1
api graphql -f query=Q -f owner=example-owner -f repo=demo-app -F number=5
api --method GET repos/$REPO_NAME/commits/$SHA_A/check-runs?filter=all&per_page=100
api graphql -f query=Q -f owner=example-owner -f repo=demo-app -F number=1
api --method POST graphql --input -
api --method GET repos/$REPO_NAME/pulls/7
EOF
}

@test "standing: ready wants the approval before the contract check, strictly" {
    standing_ready
    world good_pair
    for approved in 2026-01-01T00:00:20Z 2026-01-01T00:00:21Z; do
        events 5 "[lab('$approved', 1)]"
        ready_it
        stopped "the standing contract was approved after the last run of the contract check started"
    done
}

@test "standing: ready stops for a contract edited in or after the second of the contract check" {
    standing_ready
    world good_pair
    for edited in 2026-01-01T00:00:20Z 2026-01-01T00:00:21Z; do
        printf '"%s"' "$edited" > "$FAKE_API/edited.1.json"
        ready_it
        stopped "contract #1 was edited after the last run of the contract check started"
    done
}

@test "standing: ready wants the pass of the review after the approval and after the last edit, strictly" {
    local old="the latest pass of the review is older than the approval of the standing contract or"
    standing_ready "" 2026-01-01T00:02:00Z 1
    world good_pair
    # the pass (00:01:00) in the second of the approval, then before it
    for approved in 2026-01-01T00:01:00Z 2026-01-01T00:01:30Z; do
        events 5 "[lab('$approved', 1)]"
        ready_it
        stopped "$old"
    done
    # the contract edited in the second of the pass, then after it (both before the contract check)
    events 5 "[lab('2026-01-01T00:00:10Z', 1)]"
    for edited in 2026-01-01T00:01:00Z 2026-01-01T00:01:30Z; do
        printf '"%s"' "$edited" > "$FAKE_API/edited.1.json"
        ready_it
        stopped "$old"
    done
    # edited before the pass: it is marked
    printf '"2026-01-01T00:00:59Z"' > "$FAKE_API/edited.1.json"
    ready_it
    [ "$status" -eq 0 ]
}

@test "standing: a standing contract is never the contract of a pull request (ready and recheck)" {
    world good_pair
    pull "p['draft'] = True; p['node_id'] = 'PR_kwDOexample7'; p['head'] = {'sha': '$SHA_A', 'ref': 'ctr-5-x'}; p['body'] = 'Closes #5'"
    events 5 '[lab("2025-12-31T23:00:00Z", 11)]'
    runs '[run("2025-12-31T23:30:00Z")]'
    both_pass
    ready_it
    stopped "a standing contract is not the contract of a change"
    pull "p['draft'] = False; p['head'] = {'sha': '$SHA_A', 'ref': 'ctr-5-x'}; p['body'] = 'Closes #5'"
    recheck_it
    stopped "a standing contract is not the contract of a change"
}

@test "standing: an escalated standing or dependency contract stops" {
    standing_ready
    world good_pair
    sed -i 's/{"name": "approved"}/{"name": "approved"}, {"name": "Escalated"}/' "$FAKE_API/issue.5.json"
    ready_it
    stopped "the standing contract #5 has the 'escalated' label"
    world good_pair
    sed -i 's/{"name": "contract"}/{"name": "contract"}, {"name": "escalated"}/' "$FAKE_API/issue.1.json"
    ready_it
    stopped "contract #1 has the 'escalated' label"
}

@test "standing: a contract issue that cannot be read stops ready and recheck" {
    draft_pull
    both_pass
    : > "$FAKE_API/fail.issue"
    ready_it
    stopped "failed (exit 1)"
    open_pull_of_contract
    recheck_it
    stopped "failed (exit 1)"
    rm -- "${FAKE_API:?}/fail.issue"
    sed -i 's/"number": 1/"number": 2/' "$FAKE_API/issue.1.json"
    draft_pull
    ready_it
    stopped "is not issue #1"
}

@test "standing: an unreadable yaml that names a standing approval stops, one that does not is read as before" {
    draft_pull
    both_pass
    contract_body 1 $'id: ctr_1\nid: ctr_1\nstanding_approval: 5'
    ready_it
    stopped "mentions a standing approval, but its yaml cannot be read strictly"
    contract_body 1 $'standing_for: deps_only\nstanding_for: deps_only'
    ready_it
    stopped "mentions a standing approval, but its yaml cannot be read strictly"
    contract_body 1 $'id: ctr_1\nid: ctr_1'
    ready_it
    [ "$status" -eq 0 ]
}

@test "standing: ready stops for a base that is not the default branch" {
    standing_ready
    world good_pair
    python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); p["base"]["ref"]="ctr-9-other"; json.dump(p, open(sys.argv[1], "w"))' "$FAKE_API/pull.json"
    ready_it
    stopped "is not the 'default_branch' of the registry"
}
