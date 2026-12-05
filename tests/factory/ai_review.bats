#!/usr/bin/env bats
# ai_review.bats — tests for scripts/factory/ai-review
#
# GitHub is never contacted: a fake 'gh' at the head of PATH answers the reads
# and refuses everything else, and a fake token issuer stands in for the real one
# behind gh-factory. The registry and the words list are throwaway ones under the
# git-ignored .work/ directory. All names and words are made up.
#
# The tool writes nothing, so every judgement is tested through --dry-run.
#
# Run: bats tests/factory/ai_review.bats

bats_require_minimum_version 1.5.0

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
REPO_NAME="example-owner/demo-app"
APP="demo-factory-bot[bot]"

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/ai-review"

    mkdir -p "$REPO/.work/cmd375"
    BASE="$(mktemp -d "$REPO/.work/cmd375/ai_review_test.XXXXXX")"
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
    # fake gh. Reads only: the n-th GET answers $FAKE_API/pull.<n>.json if it
    # exists, else $FAKE_API/pull.json. $FAKE_API/fail.get makes the read fail;
    # $FAKE_API/raw.get is answered as it is instead. Every other call is logged
    # and refused.
    cat > "$BASE/bin/gh" <<'EOF'
#!/usr/bin/env python3
import os, sys
api = os.environ["FAKE_API"]
args = sys.argv[1:]
with open(os.path.join(api, "calls.log"), "a") as log:
    log.write(" ".join(args) + "\n")

def have(name):
    return os.path.exists(os.path.join(api, name))

repo = "repos/example-owner/demo-app"
if args[:4] == ["api", "--include", "--method", "GET"] and args[4:] == [repo + "/pulls/7"]:
    if have("fail.get"):
        sys.stderr.write("gh: Bad Gateway (HTTP 502)\n")
        sys.exit(1)
    if have("raw.get"):
        sys.stdout.write(open(os.path.join(api, "raw.get")).read())
        sys.exit(0)
    count = sum(1 for line in open(os.path.join(api, "calls.log")) if " GET " in line)
    name = "pull.%d.json" % count if have("pull.%d.json" % count) else "pull.json"
    sys.stdout.write("HTTP/2.0 200 OK\r\nContent-Type: application/json\r\n\r\n")
    sys.stdout.write(open(os.path.join(api, name)).read())
    sys.exit(0)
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

# dry <arguments…> — the same with --dry-run
dry() {
    review "$@" --dry-run
}

# writes — number of calls to the fake gh that were not a read
writes() {
    [ -e "$FAKE_API/calls.log" ] || { echo 0; return; }
    grep -c -v -- '--method GET' "$FAKE_API/calls.log" || true
}

# stopped <text expected in the message> — exit 1, nothing printed, nothing written
stopped() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: ai-review: "* ]]
    [[ "$stderr" == *"$1"* ]]
    [ "$(writes)" -eq 0 ]
}

# wrong_usage <text> — exit 2, GitHub never called
wrong_usage() {
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [[ "$stderr" == *"$1"* ]]
    [[ "$stderr" == *"usage: ai-review"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

# field <name> — the value of one indented line of the plan
field() {
    printf '%s\n' "$output" | sed -n "s/^  $1: //p"
}

# planned <state> <description> — the plan was printed after two reads
planned() {
    [ "$status" -eq 0 ]
    [[ "$output" == "DRY-RUN: nothing was written"* ]]
    [ "$(field state)" = "$1" ]
    [ "$(field context)" = "ai-review" ]
    [ "$(field description)" = "$2" ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
    [ "$(writes)" -eq 0 ]
}

reason_of_length() {
    printf 'x%.0s' $(seq "$1")
}

# ── the three verdicts ───────────────────────────────────────────────────────

@test "pass reads the pull request twice and shows a success status on the head commit" {
    dry demo 7 pass "$BASE/comment.md"
    planned success "AI review: pass"
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --include --method GET repos/$REPO_NAME/pulls/7" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --include --method GET repos/$REPO_NAME/pulls/7" ]
    [[ "$output" == *"comment for https://api.github.com/repos/$REPO_NAME/issues/7/comments"* ]]
    [[ "$output" == *"status for https://api.github.com/repos/$REPO_NAME/statuses/$SHA_A"* ]]
    [[ "$output" == *"| ## Review"* ]]
}

@test "fail shows a failure status with the reason" {
    dry demo 7 fail "$BASE/comment.md" --reason "a test is missing"
    planned failure "AI review: changes requested: a test is missing"
}

@test "unsure shows a failure status, never pending" {
    dry demo 7 unsure "$BASE/comment.md" --reason "the intent is unclear"
    planned failure "AI review: cannot decide: the intent is unclear"
}

@test "a Dependabot pull request is accepted" {
    pull pull.json 'p["user"]["login"] = "dependabot[bot]"'
    dry demo 7 pass "$BASE/comment.md"
    planned success "AI review: pass"
}

@test "only the beginning of a long comment is printed" {
    seq -f 'line-%g' 1 40 > "$BASE/comment.md"
    dry demo 7 pass "$BASE/comment.md"
    [ "$status" -eq 0 ]
    [[ "$output" == *"| line-5"* ]]
    [[ "$output" != *"line-6"* ]]
    [[ "$output" == *"| ..."* ]]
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

@test "a description of exactly 140 characters is accepted" {
    local reason
    reason="$(reason_of_length 110)"
    dry demo 7 fail "$BASE/comment.md" --reason "$reason"
    planned failure "AI review: changes requested: $reason"
    [ "$(field description | wc -m)" -eq 141 ]    # 140 and the newline
}

@test "a description over 140 characters stops" {
    dry demo 7 fail "$BASE/comment.md" --reason "$(reason_of_length 111)"
    stopped "the description would be 141 characters"
    [ ! -e "$FAKE_API/calls.log" ]
}

# ── author, fork, state, head ────────────────────────────────────────────────

@test "a pull request opened by a person stops" {
    pull pull.json 'p["user"] = {"login": "example-owner", "type": "User"}'
    dry demo 7 pass "$BASE/comment.md"
    stopped "neither $APP nor dependabot[bot]"
}

@test "a user account that carries the name of the App stops" {
    pull pull.json 'p["user"]["type"] = "User"'
    dry demo 7 pass "$BASE/comment.md"
    stopped "neither"
}

@test "a pull request of another bot stops" {
    pull pull.json 'p["user"]["login"] = "other-bot[bot]"'
    dry demo 7 pass "$BASE/comment.md"
    stopped "neither"
}

@test "a pull request from a fork stops" {
    pull pull.json 'p["user"] = {"login": "stranger", "type": "User"}; p["head"]["repo"]["full_name"] = "stranger/demo-app"'
    dry demo 7 pass "$BASE/comment.md"
    stopped "a fork"
}

@test "a fork stops even when the author looks right" {
    pull pull.json 'p["head"]["repo"]["full_name"] = "stranger/demo-app"'
    dry demo 7 pass "$BASE/comment.md"
    stopped "a fork"
}

@test "a pull request whose head repository is gone stops" {
    pull pull.json 'p["head"]["repo"] = None'
    dry demo 7 pass "$BASE/comment.md"
    stopped "a fork, or unreadable"
}

@test "a closed pull request stops" {
    pull pull.json 'p["state"] = "closed"'
    dry demo 7 pass "$BASE/comment.md"
    stopped "is not open"
}

@test "a merged pull request stops" {
    pull pull.json 'p["state"] = "closed"; p["merged"] = True'
    dry demo 7 pass "$BASE/comment.md"
    stopped "is not open (state 'closed', merged True)"
}

@test "a head that moved between the two reads stops" {
    pull pull.2.json 'p["head"]["sha"] = SHA_B'
    dry demo 7 pass "$BASE/comment.md"
    stopped "moved from $SHA_A to $SHA_B"
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
}

@test "a pull request closed between the two reads stops" {
    pull pull.2.json 'p["state"] = "closed"'
    dry demo 7 pass "$BASE/comment.md"
    stopped "is not open"
}

@test "an answer for another repository stops" {
    pull pull.json 'p["base"]["repo"]["full_name"] = "example-owner/other-app"'
    dry demo 7 pass "$BASE/comment.md"
    stopped "does not belong to"
}

@test "an answer without a head commit stops" {
    pull pull.json 'del p["head"]["sha"]'
    dry demo 7 pass "$BASE/comment.md"
    stopped "no readable head commit"
}

# ── leak gate ────────────────────────────────────────────────────────────────

@test "stops when the gate matches in the comment and does not show the text" {
    printf 'fine\nabout ZebraFruit\n' > "$BASE/comment.md"
    dry demo 7 pass "$BASE/comment.md"
    stopped "leak gate found 1 match"
    [[ "$stderr" == *"comment line 2: internal-word"* ]]
    [[ "${stderr,,}" != *"zebrafruit"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops when the gate matches in the reason and does not show the text" {
    dry demo 7 fail "$BASE/comment.md" --reason "see zebrafruit"
    stopped "description line 1: internal-word"
    [[ "${stderr,,}" != *"zebrafruit"* ]]
}

@test "stops when the gate cannot judge" {
    export SHOGUN_LEAK_WORDS_FILE="$BASE/no-such-file"
    dry demo 7 pass "$BASE/comment.md"
    stopped "the leak gate cannot judge"
}

@test "an empty comment file stops" {
    : > "$BASE/comment.md"
    dry demo 7 pass "$BASE/comment.md"
    stopped "the comment file is empty"
}

@test "a missing comment file stops" {
    dry demo 7 pass "$BASE/none.md"
    stopped "cannot read the comment file"
}

# ── registry ─────────────────────────────────────────────────────────────────

@test "stops for a project that is not in the registry" {
    dry unknown 7 pass "$BASE/comment.md"
    stopped "is not in the registry"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops for a project with factory false" {
    dry plain 7 pass "$BASE/comment.md"
    stopped "not a factory project"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops for a remote that is not https://github.com" {
    dry sshremote 7 pass "$BASE/comment.md"
    stopped "needs a 'remote' of the form"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops for an entry without app_login" {
    dry noapp 7 pass "$BASE/comment.md"
    stopped "no usable 'app_login'"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops for an app_login that is not a bot login" {
    dry badapp 7 pass "$BASE/comment.md"
    stopped "no usable 'app_login'"
}

# ── token and API failures ───────────────────────────────────────────────────

@test "stops when no token can be issued" {
    : > "$FAKE_API/fail.token"
    dry demo 7 pass "$BASE/comment.md"
    stopped "made-up refusal"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "stops when the pull request cannot be read" {
    : > "$FAKE_API/fail.get"
    dry demo 7 pass "$BASE/comment.md"
    stopped "HTTP 502"
}

@test "stops when the answer is not 200" {
    printf 'HTTP/2.0 304 Not Modified\r\n\r\n{}' > "$FAKE_API/raw.get"
    dry demo 7 pass "$BASE/comment.md"
    stopped "is not '200'"
}

@test "stops when the answer is not JSON" {
    printf 'HTTP/2.0 200 OK\r\n\r\n<html>' > "$FAKE_API/raw.get"
    dry demo 7 pass "$BASE/comment.md"
    stopped "the body is not JSON"
}

@test "stops when the answer is not a pull request" {
    printf 'HTTP/2.0 200 OK\r\n\r\n[]' > "$FAKE_API/raw.get"
    dry demo 7 pass "$BASE/comment.md"
    stopped "is not pull request #7"
}

# ── no write path ────────────────────────────────────────────────────────────

@test "without --dry-run no verdict gets anywhere and GitHub is not called" {
    review demo 7 pass "$BASE/comment.md"
    stopped "this tool writes nothing"
    review demo 7 fail "$BASE/comment.md" --reason "a test is missing"
    stopped "scripts/factory/request-review"
    review demo 7 unsure "$BASE/comment.md" --reason "the intent is unclear"
    stopped "this tool writes nothing"
    [ ! -e "$FAKE_API/calls.log" ]
}

@test "no option opens a write" {
    review demo 7 pass "$BASE/comment.md" --force
    wrong_usage "unknown option"
}

@test "the tool holds no write request and no switch" {
    run grep -n -w -E 'POST|PATCH|PUT|DELETE' "$TOOL"
    [ "$status" -eq 1 ]
    run grep -n -E -e '--input|--field|--raw-field|WRITE_PATH' "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(grep -c -F '"--method", "GET"' "$TOOL")" -eq 1 ]
}
