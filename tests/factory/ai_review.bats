#!/usr/bin/env bats
# ai_review.bats — tests for scripts/factory/ai-review
#
# GitHub is never contacted: a fake 'gh' at the head of PATH answers the reads,
# keeps the writes, and a fake token issuer stands in for the real one behind
# gh-factory. The registry and the words list are throwaway ones under the
# git-ignored .work/ directory. All names and words are made up.
#
# The tool runs as a copy inside a throwaway tree, in which only the
# 'WRITE_PATH_RETIRED = …' line is set: False for the tests of the write path (so
# they keep holding after that line is switched, until the write path is
# removed), True for the tests of the retired state.
#
# Run: bats tests/factory/ai_review.bats

bats_require_minimum_version 1.5.0

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
REPO_NAME="example-owner/demo-app"
APP="demo-factory-bot[bot]"

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SOURCE="$REPO/scripts/factory/ai-review"

    mkdir -p "$REPO/.work/cmd375"
    BASE="$(mktemp -d "$REPO/.work/cmd375/ai_review_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/zz-fixture-dir" "$BASE/bin" "$BASE/api"
    TREE="$BASE/tree"
    mkdir -p "$TREE/scripts/factory" "$TREE/scripts/githooks/common"
    cp "$REPO/scripts/factory/gh-factory" "$TREE/scripts/factory/gh-factory"
    cp "$REPO/scripts/githooks/common/leak_gate.py" "$TREE/scripts/githooks/common/leak_gate.py"
    TOOL="$TREE/scripts/factory/ai-review"
    write_path_retired False
    export HOME="$BASE/zz-fixture-dir"
    export XDG_CONFIG_HOME="$HOME/.config"

    cat > "$BASE/projects.yaml" <<EOF
projects:
  - id: demo
    path: "$BASE/demo-app"
    factory: true
    remote: "https://github.com/$REPO_NAME.git"
    app_login: "$APP"
  - id: plain
    path: "$BASE/demo-app"
    factory: false
    remote: "https://github.com/$REPO_NAME.git"
    app_login: "$APP"
  - id: noapp
    path: "$BASE/demo-app"
    factory: true
    remote: "https://github.com/$REPO_NAME.git"
  - id: badapp
    path: "$BASE/demo-app"
    factory: true
    remote: "https://github.com/$REPO_NAME.git"
    app_login: "somebody"
  - id: sshremote
    path: "$BASE/demo-app"
    factory: true
    remote: "git@github.com:$REPO_NAME.git"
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
    # fake gh. Reads: the n-th GET answers $FAKE_API/pull.<n>.json if it exists,
    # else $FAKE_API/pull.json. Writes: kept as comment.json / status.json.
    # $FAKE_API/fail.<get|comment|status> makes that call fail;
    # $FAKE_API/raw.<get|comment|status> is answered as it is instead.
    cat > "$BASE/bin/gh" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
api = os.environ["FAKE_API"]
args = sys.argv[1:]
with open(os.path.join(api, "calls.log"), "a") as log:
    log.write(" ".join(args) + "\n")

def have(name):
    return os.path.exists(os.path.join(api, name))

def answer(kind, text, head=""):
    if have("fail." + kind):
        sys.stderr.write("gh: Bad Gateway (HTTP 502)\n")
        sys.exit(1)
    if have("raw." + kind):
        sys.stdout.write(open(os.path.join(api, "raw." + kind)).read())
        sys.exit(0)
    sys.stdout.write(head + text)
    sys.exit(0)

repo = "repos/example-owner/demo-app"
if args[:4] == ["api", "--include", "--method", "GET"] and args[4:] == [repo + "/pulls/7"]:
    count = sum(1 for line in open(os.path.join(api, "calls.log")) if " GET " in line)
    name = "pull.%d.json" % count if have("pull.%d.json" % count) else "pull.json"
    answer("get", open(os.path.join(api, name)).read(),
           "HTTP/2.0 200 OK\r\nContent-Type: application/json\r\n\r\n")
if args[:3] == ["api", "--method", "POST"] and args[4:] == ["--input", "-"]:
    sent = json.load(sys.stdin)
    if args[3] == repo + "/issues/7/comments":
        json.dump(sent, open(os.path.join(api, "comment.json"), "w"))
        answer("comment", json.dumps({"id": 11,
               "html_url": "https://github.com/example-owner/demo-app/pull/7#issuecomment-11"}))
    if args[3].startswith(repo + "/statuses/"):
        json.dump(sent, open(os.path.join(api, "status.json"), "w"))
        answer("status", json.dumps({"state": sent.get("state"), "context": sent.get("context")}))
sys.stderr.write("fake gh: unexpected call: %s\n" % " ".join(args))
sys.exit(64)
EOF
    chmod +x "$BASE/bin/fake-issue-token" "$BASE/bin/gh"
    export FAKE_API="$BASE/api"
    export PATH="$BASE/bin:$PATH"
    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$BASE/bin/fake-issue-token"
    export SHOGUN_FACTORY_GH_CONFIG_DIR="$BASE/ghcfg"
    [ "$(command -v gh)" = "$BASE/bin/gh" ] || { echo "the fake gh is not first on PATH" >&2; return 1; }

    printf '## Review\n\nLooks consistent.\n' > "$BASE/comment.md"
    pull
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# write_path_retired <True|False> — (re)make the copy of the tool in that state
write_path_retired() {
    sed "s/^WRITE_PATH_RETIRED = .*\$/WRITE_PATH_RETIRED = $1/" "$SOURCE" > "$TOOL"
    chmod +x "$TOOL"
    grep -qx "WRITE_PATH_RETIRED = $1" "$TOOL"
}

# pull [file name] [python statement changing p] — write a pull request answer
pull() {
    python3 - "$FAKE_API/${1:-pull.json}" "${2:-}" "$SHA_A" "$SHA_B" "$APP" "$REPO_NAME" <<'PY'
import json, sys
path, change, SHA_A, SHA_B, APP, name = sys.argv[1:7]
p = {"number": 7, "state": "open", "merged": False,
     "user": {"login": APP, "type": "Bot"},
     "base": {"ref": "main", "repo": {"full_name": name}},
     "head": {"ref": "ctr-1-thing", "sha": SHA_A, "repo": {"full_name": name}}}
exec(change)
json.dump(p, open(path, "w"))
PY
}

# review <arguments…> — call the tool, keep stdout and stderr apart
review() {
    run --separate-stderr "$TOOL" "$@"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

# writes — number of write requests the fake gh received
writes() {
    [ -e "$FAKE_API/calls.log" ] || { echo 0; return; }
    grep -c -v -- '--method GET' "$FAKE_API/calls.log" || true
}

# stopped <text expected in the message> — exit 1, nothing written
stopped() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: ai-review: "* ]]
    [[ "$stderr" == *"$1"* ]]
    [ "$(writes)" -eq 0 ]
    [ ! -e "$FAKE_API/comment.json" ]
    [ ! -e "$FAKE_API/status.json" ]
}

# wrong_usage <text> — exit 2, GitHub never called
wrong_usage() {
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [[ "$stderr" == *"$1"* ]]
    [[ "$stderr" == *"usage: ai-review"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

# sent <comment|status> <field>
sent() {
    python3 -c 'import json,sys; sys.stdout.write(str(json.load(open(sys.argv[1]))[sys.argv[2]]))' \
        "$FAKE_API/$1.json" "$2"
}

# written <state> <description>
written() {
    [ "$status" -eq 0 ]
    [ "$(sent status state)" = "$1" ]
    [ "$(sent status context)" = "ai-review" ]
    [ "$(sent status description)" = "$2" ]
    [ "$(writes)" -eq 2 ]
}

reason_of_length() {
    printf 'x%.0s' $(seq "$1")
}

# ── the three verdicts ───────────────────────────────────────────────────────

@test "pass writes the comment, then a success status on the head commit" {
    review demo 7 pass "$BASE/comment.md"
    written success "AI review: pass"
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 4 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --include --method GET repos/$REPO_NAME/pulls/7" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --include --method GET repos/$REPO_NAME/pulls/7" ]
    [ "$(sed -n 3p "$FAKE_API/calls.log")" = "api --method POST repos/$REPO_NAME/issues/7/comments --input -" ]
    [ "$(sed -n 4p "$FAKE_API/calls.log")" = "api --method POST repos/$REPO_NAME/statuses/$SHA_A --input -" ]
    python3 - "$BASE" <<'PY'
import json, sys
base = sys.argv[1]
assert json.load(open(base + "/api/comment.json")) == {"body": open(base + "/comment.md").read()}
assert sorted(json.load(open(base + "/api/status.json"))) == ["context", "description", "state"]
PY
    [[ "$output" == "ai-review success on $SHA_A (pull request #7), comment https://"* ]]
}

@test "fail writes a failure status with the reason" {
    review demo 7 fail "$BASE/comment.md" --reason "a test is missing"
    written failure "AI review: changes requested: a test is missing"
}

@test "unsure writes a failure status, never pending" {
    review demo 7 unsure "$BASE/comment.md" --reason "the intent is unclear"
    written failure "AI review: cannot decide: the intent is unclear"
}

@test "a Dependabot pull request is accepted" {
    pull pull.json 'p["user"]["login"] = "dependabot[bot]"'
    review demo 7 pass "$BASE/comment.md"
    written success "AI review: pass"
}

# ── usage ────────────────────────────────────────────────────────────────────

@test "fail without --reason stops" {
    review demo 7 fail "$BASE/comment.md"
    wrong_usage "--reason is required for fail"
}

@test "unsure without --reason stops" {
    review demo 7 unsure "$BASE/comment.md"
    wrong_usage "--reason is required for unsure"
}

@test "an empty --reason stops" {
    review demo 7 fail "$BASE/comment.md" --reason "   "
    wrong_usage "--reason is required for fail"
}

@test "a --reason of two lines stops" {
    review demo 7 fail "$BASE/comment.md" --reason $'one\ntwo'
    wrong_usage "must be one line"
}

@test "--reason does not swallow --dry-run" {
    review demo 7 fail "$BASE/comment.md" --reason --dry-run
    wrong_usage "--reason needs a value"
}

@test "--reason with pass stops" {
    review demo 7 pass "$BASE/comment.md" --reason "fine"
    wrong_usage "not accepted for pass"
}

@test "an unknown verdict stops" {
    review demo 7 pending "$BASE/comment.md"
    wrong_usage "the verdict must be one of: pass, fail, unsure"
}

@test "an unknown option stops" {
    review demo 7 pass "$BASE/comment.md" --dryrun
    wrong_usage "unknown option"
}

@test "a PR number that is not a positive integer stops" {
    review demo 7/../8 pass "$BASE/comment.md"
    wrong_usage "positive integer"
}

@test "too few arguments stop" {
    review demo 7 pass
    wrong_usage "four arguments are required"
}

# ── description length ───────────────────────────────────────────────────────

@test "a description of exactly 140 characters is written" {
    local reason
    reason="$(reason_of_length 110)"
    review demo 7 fail "$BASE/comment.md" --reason "$reason"
    written failure "AI review: changes requested: $reason"
    [ "$(sent status description | wc -m)" -eq 140 ]
}

@test "a description over 140 characters stops" {
    review demo 7 fail "$BASE/comment.md" --reason "$(reason_of_length 111)"
    stopped "the description would be 141 characters"
    [ ! -e "$FAKE_API/calls.log" ]
}

# ── author, fork, state, head ────────────────────────────────────────────────

@test "a pull request opened by a person stops" {
    pull pull.json 'p["user"] = {"login": "example-owner", "type": "User"}'
    review demo 7 pass "$BASE/comment.md"
    stopped "neither $APP nor dependabot[bot]"
}

@test "a user account that carries the name of the App stops" {
    pull pull.json 'p["user"]["type"] = "User"'
    review demo 7 pass "$BASE/comment.md"
    stopped "neither"
}

@test "a pull request of another bot stops" {
    pull pull.json 'p["user"]["login"] = "other-bot[bot]"'
    review demo 7 pass "$BASE/comment.md"
    stopped "neither"
}

@test "a pull request from a fork stops" {
    pull pull.json 'p["user"] = {"login": "stranger", "type": "User"}; p["head"]["repo"]["full_name"] = "stranger/demo-app"'
    review demo 7 pass "$BASE/comment.md"
    stopped "a fork"
}

@test "a fork stops even when the author looks right" {
    pull pull.json 'p["head"]["repo"]["full_name"] = "stranger/demo-app"'
    review demo 7 pass "$BASE/comment.md"
    stopped "a fork"
}

@test "a pull request whose head repository is gone stops" {
    pull pull.json 'p["head"]["repo"] = None'
    review demo 7 pass "$BASE/comment.md"
    stopped "a fork, or unreadable"
}

@test "a closed pull request stops" {
    pull pull.json 'p["state"] = "closed"'
    review demo 7 pass "$BASE/comment.md"
    stopped "is not open"
}

@test "a merged pull request stops" {
    pull pull.json 'p["state"] = "closed"; p["merged"] = True'
    review demo 7 pass "$BASE/comment.md"
    stopped "is not open (state 'closed', merged True)"
}

@test "a head that moved between the two reads stops" {
    pull pull.2.json 'p["head"]["sha"] = SHA_B'
    review demo 7 pass "$BASE/comment.md"
    stopped "moved from $SHA_A to $SHA_B"
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
}

@test "a pull request closed between the two reads stops" {
    pull pull.2.json 'p["state"] = "closed"'
    review demo 7 pass "$BASE/comment.md"
    stopped "is not open"
}

@test "an answer for another repository stops" {
    pull pull.json 'p["base"]["repo"]["full_name"] = "example-owner/other-app"'
    review demo 7 pass "$BASE/comment.md"
    stopped "does not belong to"
}

@test "an answer without a head commit stops" {
    pull pull.json 'del p["head"]["sha"]'
    review demo 7 pass "$BASE/comment.md"
    stopped "no readable head commit"
}

# ── leak gate ────────────────────────────────────────────────────────────────

@test "stops when the gate matches in the comment and does not show the text" {
    printf 'fine\nabout ZebraFruit\n' > "$BASE/comment.md"
    review demo 7 pass "$BASE/comment.md"
    stopped "leak gate found 1 match"
    [[ "$stderr" == *"comment line 2: internal-word"* ]]
    [[ "${stderr,,}" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops when the gate matches in the reason and does not show the text" {
    review demo 7 fail "$BASE/comment.md" --reason "see zebrafruit"
    stopped "description line 1: internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
}

@test "a dry run does not print a comment that the gate matches" {
    printf 'about zebrafruit\n' > "$BASE/comment.md"
    review demo 7 pass "$BASE/comment.md" --dry-run
    stopped "leak gate found 1 match"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
}

@test "stops when the gate cannot judge" {
    export SHOGUN_LEAK_WORDS_FILE="$BASE/no-such-file"
    review demo 7 pass "$BASE/comment.md"
    stopped "the leak gate cannot judge"
}

@test "an empty comment file stops" {
    : > "$BASE/comment.md"
    review demo 7 pass "$BASE/comment.md"
    stopped "the comment file is empty"
}

@test "a missing comment file stops" {
    review demo 7 pass "$BASE/none.md"
    stopped "cannot read the comment file"
}

# ── registry ─────────────────────────────────────────────────────────────────

@test "stops for a project that is not in the registry" {
    review unknown 7 pass "$BASE/comment.md"
    stopped "is not in the registry"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops for a project with factory false" {
    review plain 7 pass "$BASE/comment.md"
    stopped "not a factory project"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops for a remote that is not https://github.com" {
    review sshremote 7 pass "$BASE/comment.md"
    stopped "needs a 'remote' of the form"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops for an entry without app_login" {
    review noapp 7 pass "$BASE/comment.md"
    stopped "no usable 'app_login'"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops for an app_login that is not a bot login" {
    review badapp 7 pass "$BASE/comment.md"
    stopped "no usable 'app_login'"
}

# ── dry run ──────────────────────────────────────────────────────────────────

@test "dry run reads, sends no write and prints what it would write" {
    review demo 7 fail "$BASE/comment.md" --reason "a test is missing" --dry-run
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
    [ "$(writes)" -eq 0 ]
    run grep -c -E 'POST|PATCH|PUT|DELETE|--input' "$FAKE_API/calls.log"
    [ "$output" = "0" ]
    [ ! -e "$FAKE_API/comment.json" ]
    [ ! -e "$FAKE_API/status.json" ]
    review demo 7 fail "$BASE/comment.md" --reason "a test is missing" --dry-run
    [[ "$output" == "DRY-RUN: nothing was written"* ]]
    [[ "$output" == *"would POST https://api.github.com/repos/$REPO_NAME/issues/7/comments"* ]]
    [[ "$output" == *"would POST https://api.github.com/repos/$REPO_NAME/statuses/$SHA_A"* ]]
    [[ "$output" == *"state: failure"* ]]
    [[ "$output" == *"context: ai-review"* ]]
    [[ "$output" == *"description: AI review: changes requested: a test is missing"* ]]
    [[ "$output" == *"| ## Review"* ]]
}

@test "dry run prints only the beginning of a long comment" {
    seq -f 'line-%g' 1 40 > "$BASE/comment.md"
    review demo 7 pass "$BASE/comment.md" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"| line-5"* ]]
    [[ "$output" != *"line-6"* ]]
    [[ "$output" == *"| ..."* ]]
}

@test "dry run stops on a pull request that is not open" {
    pull pull.json 'p["state"] = "closed"'
    review demo 7 pass "$BASE/comment.md" --dry-run
    stopped "is not open"
}

# ── token and API failures ───────────────────────────────────────────────────

@test "stops when no token can be issued" {
    : > "$FAKE_API/fail.token"
    review demo 7 pass "$BASE/comment.md"
    stopped "made-up refusal"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops when the pull request cannot be read" {
    : > "$FAKE_API/fail.get"
    review demo 7 pass "$BASE/comment.md"
    stopped "HTTP 502"
}

@test "stops when the answer is not 200" {
    printf 'HTTP/2.0 304 Not Modified\r\n\r\n{}' > "$FAKE_API/raw.get"
    review demo 7 pass "$BASE/comment.md"
    stopped "is not '200'"
}

@test "stops when the answer is not JSON" {
    printf 'HTTP/2.0 200 OK\r\n\r\n<html>' > "$FAKE_API/raw.get"
    review demo 7 pass "$BASE/comment.md"
    stopped "the body is not JSON"
}

@test "stops when the answer is not a pull request" {
    printf 'HTTP/2.0 200 OK\r\n\r\n[]' > "$FAKE_API/raw.get"
    review demo 7 pass "$BASE/comment.md"
    stopped "is not pull request #7"
}

@test "writes no status when the comment cannot be posted" {
    : > "$FAKE_API/fail.comment"
    review demo 7 pass "$BASE/comment.md"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"HTTP 502"* ]]
    [[ "$stderr" == *"no status was written"* ]]
    [ ! -e "$FAKE_API/status.json" ]
}

@test "writes no status when the answer to the comment is not usable" {
    printf '{}' > "$FAKE_API/raw.comment"
    review demo 7 pass "$BASE/comment.md"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"no comment id and URL"* ]]
    [ ! -e "$FAKE_API/status.json" ]
}

@test "fails and says the comment was posted when the status cannot be written" {
    : > "$FAKE_API/fail.status"
    review demo 7 pass "$BASE/comment.md"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"HTTP 502"* ]]
    [[ "$stderr" == *"the comment was posted: https://"* ]]
}

@test "fails when the answer does not show the new status" {
    printf '{"state": "pending", "context": "ai-review"}' > "$FAKE_API/raw.status"
    review demo 7 pass "$BASE/comment.md"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"does not show the new status"* ]]
}

# ── the write path and its retirement ────────────────────────────────────────

# the line below is switched together with this test when the write path is retired
@test "the write path of the tool in the repository is still open" {
    [ "$(grep -c '^WRITE_PATH_RETIRED = ' "$SOURCE")" -eq 1 ]
    grep -qx "WRITE_PATH_RETIRED = False" "$SOURCE"
    cmp "$SOURCE" "$TOOL"
}

@test "the copy in the retired state differs in that one line only" {
    write_path_retired True
    run diff "$SOURCE" "$TOOL"
    [ "$(printf '%s\n' "$output" | grep -c '^>')" -eq 1 ]
    [[ "$output" == *"> WRITE_PATH_RETIRED = True"* ]]
}

@test "retired: no verdict is written and GitHub is not called" {
    write_path_retired True
    review demo 7 pass "$BASE/comment.md"
    stopped "the write path is retired"
    review demo 7 fail "$BASE/comment.md" --reason "a test is missing"
    stopped "scripts/factory/request-review"
    review demo 7 unsure "$BASE/comment.md" --reason "the intent is unclear"
    stopped "the write path is retired"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "retired: a dry run still reads and sends no write" {
    write_path_retired True
    review demo 7 pass "$BASE/comment.md" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == "DRY-RUN: nothing was written"* ]]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
    [ "$(writes)" -eq 0 ]
}

@test "retired: no option opens the write path again" {
    write_path_retired True
    review demo 7 pass "$BASE/comment.md" --force
    wrong_usage "unknown option"
}
