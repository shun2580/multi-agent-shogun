#!/usr/bin/env bats
# assign_contract.bats — tests for scripts/factory/assign-contract
#
# GitHub is never contacted: a fake 'gh' at the head of PATH serves files, and
# a fake token issuer stands in for the real one behind gh-factory. The product
# repo, registry and worktree root are throwaway ones under the git-ignored
# .work/ directory. All logins are made up.
#
# Run: bats tests/factory/assign_contract.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/assign-contract"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_assign_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/home" "$BASE/repos" "$BASE/root" "$BASE/bin" "$BASE/api"
    export HOME="$BASE/home"
    export XDG_CONFIG_HOME="$BASE/home/.config"
    export GIT_CONFIG_GLOBAL="$BASE/home/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid
    export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
    export GIT_TERMINAL_PROMPT=0

    DEMO="$BASE/repos/demo-app"
    git init -q -b main "$DEMO"
    printf 'hello\n' > "$DEMO/README.md"
    git -C "$DEMO" add README.md
    git -C "$DEMO" commit -q -m "init"

    cat > "$BASE/projects.yaml" <<EOF
projects:
  - id: demo
    path: "$DEMO"
    factory: true
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
    approver: "example-approver"
  - id: noapprover
    path: "$DEMO"
    factory: true
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
  - id: plain
    path: "$DEMO"
    factory: false
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
    approver: "example-approver"
  - id: pushonly
    path: "$DEMO"
    push_via_app: true
    leak_scan: true
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
    approver: "example-approver"
  - id: elsewhere
    path: "$DEMO"
    factory: true
    default_branch: main
    remote: "git@example.invalid:example-owner/demo-app.git"
    approver: "example-approver"
EOF
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
    export SHOGUN_FACTORY_WORKTREE_ROOT="$BASE/root"

    # the start record goes under a throwaway root; the installed tools it reads
    # are throwaway files under a throwaway prefix (never the real install)
    export SHOGUN_STAGE7_ROOT="$BASE/stage7"
    export SHOGUN_FACTORY_INSTALL_ROOT="$BASE/inst"
    LIBDIR="$BASE/inst/usr/local/lib/shogun-factory"
    mkdir -p "$LIBDIR"
    for f in issue-token review-gh review-run review-mcp review-mcp.json review-prompt.md \
        review-settings.json review_leak_gate.py; do
        printf 'content of %s\n' "$f" > "$LIBDIR/$f"
    done
    STARTS="$BASE/stage7/queue/factory_starts/demo/7"

    # fake token issuer used by gh-factory instead of the real one
    cat > "$BASE/bin/fake-issue-token" <<'EOF'
#!/usr/bin/env bash
echo "fake_token_for_tests"
EOF
    # fake gh: serves $FAKE_API/issue.json and $FAKE_API/events.<page>.json of issue 7, and for any
    # other issue <n> $FAKE_API/issue.<n>.json, $FAKE_API/events.<n>.json (one page) and the last
    # edit $FAKE_API/edited.<n>.json (a GraphQL query; a missing file: a 502, 'ERRORS': errors)
    cat > "$BASE/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_API/calls.log"
link=""
if [[ "$1 $2 $3 $4 $5" == "api --include graphql -f query=query("*"lastEditedAt"* ]]; then
    path="graphql"
    file="$FAKE_API/edited.${!#}"
    file="${file/edited.number=/edited.}.json"
    if [ -f "$file" ]; then
        printf 'HTTP/2.0 200 OK\n\r\n'
        if [ "$(cat "$file")" = '"ERRORS"' ]; then
            printf '{"data":null,"errors":[{"message":"made-up refusal"}]}'
        else
            printf '{"data":{"repository":{"issue":{"lastEditedAt":%s}}}}' "$(cat "$file")"
        fi
        exit 0
    fi
else
    [ "$1 $2 $3 $4" = "api --include --method GET" ] || { echo "fake gh: unexpected call: $*" >&2; exit 64; }
    path="$5"
fi
case "$path" in
    graphql) ;;
    repos/example-owner/demo-app/issues/7) file="$FAKE_API/issue.json" ;;
    "repos/example-owner/demo-app/issues/7/events?per_page=100&page="*)
        page="${path##*page=}"
        file="$FAKE_API/events.$page.json"
        if [ -f "$FAKE_API/endless" ]; then
            file="$FAKE_API/events.1.json"
            link='Link: <https://api.example.invalid/x?page=999>; rel="next"'
        elif [ -f "$FAKE_API/events.$((page + 1)).json" ] || [ -f "$FAKE_API/next_after.$page" ]; then
            link='Link: <https://api.example.invalid/x?page=0>; rel="next", <https://api.example.invalid/x?page=0>; rel="last"'
        fi
        ;;
    "repos/example-owner/demo-app/issues/"[0-9]*"/events?per_page=100&page=1")
        number="${path#repos/example-owner/demo-app/issues/}"
        file="$FAKE_API/events.${number%%/*}.json"
        ;;
    repos/example-owner/demo-app/issues/[0-9]*) file="$FAKE_API/issue.${path##*/}.json" ;;
    *) echo "fake gh: unknown path: $path" >&2; exit 64 ;;
esac
if [ ! -f "$file" ]; then
    printf 'HTTP/2.0 502 Bad Gateway\n\r\n{}'
    echo "gh: Bad Gateway (HTTP 502)" >&2
    exit 1
fi
printf 'HTTP/2.0 200 OK\n'
printf 'Content-Type: application/json\r\n'
[ -z "$link" ] || printf '%s\r\n' "$link"
printf '\r\n'
cat "$file"
EOF
    chmod +x "$BASE/bin/fake-issue-token" "$BASE/bin/gh"
    export FAKE_API="$BASE/api"
    export PATH="$BASE/bin:$PATH"
    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$BASE/bin/fake-issue-token"
    export SHOGUN_FACTORY_GH_CONFIG_DIR="$BASE/ghcfg"
    [ "$(command -v gh)" = "$BASE/bin/gh" ] || { echo "the fake gh is not first on PATH" >&2; return 1; }

    issue contract approved
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# issue <label>... — write the issue as the API would return it
issue() {
    local labels="" l
    for l in "$@"; do
        labels="$labels${labels:+,}{\"name\":\"$l\"}"
    done
    printf '{"number":7,"state":"open","repository_url":"https://api.github.com/repos/example-owner/demo-app","labels":[%s]}' \
        "$labels" > "$BASE/api/issue.json"
}

# ev <id> <labeled|unlabeled> <label> <login> [actor type] [app json]
ev() {
    printf '{"id":%d,"event":"%s","created_at":"2026-01-01T00:00:%02dZ","label":{"name":"%s"},"actor":{"login":"%s","type":"%s"},"performed_via_github_app":%s}' \
        "$1" "$2" "$1" "$3" "$4" "${5:-User}" "${6:-null}"
}

# events <page> <event json>...
events() {
    local page="$1" all="" e
    shift
    for e in "$@"; do
        all="$all${all:+,}$e"
    done
    printf '[%s]' "$all" > "$BASE/api/events.$page.json"
}

assign() {
    run --separate-stderr "$TOOL" "${1:-demo}" "${2:-7}" add-thing
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

# stopped <text expected in the message> — exit 1, nothing created
stopped() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: "* ]]
    [[ "$stderr" == *"$1"* ]]
    [ ! -e "$BASE/root/demo-app/ctr-7" ]
    [ -z "$(git -C "$DEMO" for-each-ref 'refs/heads/ctr-*')" ]
}

passed() {
    [ "$status" -eq 0 ]
    [ "$output" = "$BASE/root/demo-app/ctr-7" ]
    [ -d "$BASE/root/demo-app/ctr-7" ]
    [ "$(git -C "$BASE/root/demo-app/ctr-7" symbolic-ref --short HEAD)" = "ctr-7-add-thing" ]
}

@test "stops when the approved label is not on the issue" {
    issue contract
    events 1 "$(ev 1 labeled contract example-approver)"
    assign
    stopped "does not have the 'approved' label"
}

@test "stops when the contract label is not on the issue" {
    issue approved
    events 1 "$(ev 1 labeled approved example-approver)"
    assign
    stopped "does not have the 'contract' label"
}

@test "stops when another user added approved" {
    events 1 "$(ev 1 labeled approved someone-else)"
    assign
    stopped "who is not the approver"
}

@test "stops when a bot added approved" {
    events 1 "$(ev 1 labeled approved 'example-bot[bot]' Bot)"
    assign
    stopped "not by a user"
}

@test "stops when the actor type is Bot even if the login matches" {
    events 1 "$(ev 1 labeled approved example-approver Bot)"
    assign
    stopped "not by a user"
}

@test "stops when a bot removed and re-added approved after the approver" {
    events 1 "$(ev 1 labeled approved example-approver)" \
             "$(ev 2 unlabeled approved 'example-bot[bot]' Bot)" \
             "$(ev 3 labeled approved 'example-bot[bot]' Bot)"
    assign
    stopped "not by a user"
}

@test "stops when approved was added through a GitHub App in the approver's name" {
    events 1 "$(ev 1 labeled approved example-approver User '{"slug":"some-app"}')"
    assign
    stopped "through a GitHub App"
}

@test "stops when the approver added approved and it was removed (label gone)" {
    issue contract
    events 1 "$(ev 1 labeled approved example-approver)" "$(ev 2 unlabeled approved example-approver)"
    assign
    stopped "does not have the 'approved' label"
}

@test "stops when the latest approved event is a removal, even if the issue still shows the label" {
    events 1 "$(ev 1 labeled approved example-approver)" "$(ev 2 unlabeled approved example-approver)"
    assign
    stopped "was removed after"
}

@test "judges by time, not by the order of the list" {
    events 1 "$(ev 2 unlabeled approved example-approver)" "$(ev 1 labeled approved example-approver)"
    assign
    stopped "was removed after"
}

@test "stops when no event shows who added approved" {
    events 1 "$(ev 1 labeled contract example-approver)"
    assign
    stopped "no event shows who added"
}

@test "passes when the approver re-added approved, and creates the worktree" {
    events 1 "$(ev 1 labeled approved someone-else)" \
             "$(ev 2 unlabeled approved example-approver)" \
             "$(ev 3 labeled approved example-approver)" \
             "$(ev 4 labeled escalated 'example-bot[bot]' Bot)"
    assign
    passed
    # reads only
    run ! grep -v '^api --include --method GET ' "$BASE/api/calls.log"
}

@test "stops when worktree.sh refuses (the worktree already exists)" {
    events 1 "$(ev 1 labeled approved example-approver)"
    assign
    passed
    assign
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: assign-contract: worktree.sh create failed"* ]]
}

@test "stops when the events cannot be read" {
    assign
    stopped "cannot read repos/example-owner/demo-app/issues/7/events"
}

@test "stops when the events body is not JSON" {
    printf 'oops' > "$BASE/api/events.1.json"
    assign
    stopped "not JSON"
}

@test "stops when the events body is not a list" {
    printf '{"message":"Not Found"}' > "$BASE/api/events.1.json"
    assign
    stopped "not a list of events"
}

@test "stops when the issue cannot be read" {
    mv "$BASE/api/issue.json" "$BASE/api/issue.gone"
    assign
    stopped "cannot read repos/example-owner/demo-app/issues/7"
}

@test "follows the next page and finds the approval there" {
    events 1 "$(ev 1 labeled contract example-approver)"
    events 2 "$(ev 2 labeled approved example-approver)"
    assign
    passed
    grep -q 'per_page=100&page=2' "$BASE/api/calls.log"
}

@test "stops when a later page removes the approval" {
    events 1 "$(ev 1 labeled approved example-approver)"
    events 2 "$(ev 2 unlabeled approved 'example-bot[bot]' Bot)"
    assign
    stopped "was removed after"
}

@test "stops when the next page cannot be read" {
    events 1 "$(ev 1 labeled approved example-approver)"
    : > "$BASE/api/next_after.1"
    assign
    stopped "page=2"
}

@test "stops when the pages do not end" {
    events 1 "$(ev 1 labeled approved example-approver)"
    : > "$BASE/api/endless"
    assign
    stopped "more than 20 pages"
}

@test "stops on a closed issue" {
    sed -i 's/"state":"open"/"state":"closed"/' "$BASE/api/issue.json"
    events 1 "$(ev 1 labeled approved example-approver)"
    assign
    stopped "is not open"
}

@test "stops on a pull request" {
    sed -i 's/"state":"open"/"state":"open","pull_request":{}/' "$BASE/api/issue.json"
    events 1 "$(ev 1 labeled approved example-approver)"
    assign
    stopped "is a pull request"
}

@test "stops when the issue was moved to another repository" {
    sed -i 's#repos/example-owner/demo-app"#repos/example-owner/other"#' "$BASE/api/issue.json"
    events 1 "$(ev 1 labeled approved example-approver)"
    assign
    stopped "does not belong to"
}

@test "stops without an approver in the registry, before calling GitHub" {
    assign noapprover
    stopped "has no usable 'approver'"
    [ ! -e "$BASE/api/calls.log" ]
}

@test "stops for a project that is not in the registry" {
    assign nosuch
    stopped "is not in the registry"
    [ ! -e "$BASE/api/calls.log" ]
}

@test "stops for a project that is not a factory project" {
    assign plain
    stopped "not a factory project"
    [ ! -e "$BASE/api/calls.log" ]
}

@test "stops for a push_via_app project: it takes no contracts" {
    assign pushonly
    stopped "not a factory project"
    [ ! -e "$BASE/api/calls.log" ]
    [ -z "$(ls -A "$BASE/root")" ]
}

@test "stops when the remote is not a GitHub https URL" {
    assign elsewhere
    stopped "needs a 'remote'"
    [ ! -e "$BASE/api/calls.log" ]
}

@test "stops on an issue number that is not a positive integer" {
    assign demo '7/../8'
    stopped "invalid issue number"
    [ ! -e "$BASE/api/calls.log" ]
}

@test "wrong number of arguments is a usage error" {
    run "$TOOL" demo 7
    [ "$status" -eq 2 ]
}

# ------------------------------------------------------------ start records

# records — the start record files of the contract, one per line
records() {
    ls -1 "$STARTS" 2>/dev/null || true
}

# rfield <file> <python expression on d>
rfield() {
    python3 -c "import sys,yaml; d=yaml.safe_load(open(sys.argv[1], encoding='utf-8')); print($2)" "$1"
}

@test "start record: written when the approval passed, with HEAD, time and the sha256 of each tool" {
    events 1 "$(ev 1 labeled approved example-approver)"
    assign
    passed
    [ "$(records | wc -l)" -eq 1 ]
    [[ "$stderr" == *"start record written: queue/factory_starts/demo/7/"* ]]
    f="$STARTS/$(records)"
    [[ "$(records)" =~ ^[0-9]{8}T[0-9]{12}Z-01\.yaml$ ]]
    [ "$(rfield "$f" 'd["record_version"]')" = "1" ]
    [ "$(rfield "$f" 'd["project"]')" = "demo" ]
    [ "$(rfield "$f" 'd["issue"]')" = "7" ]
    [ "$(rfield "$f" 'd["shogun_head"]["commit"]')" = "$(git -C "$REPO" rev-parse HEAD)" ]
    # ISO 8601 with the offset, from the clock
    [[ "$(rfield "$f" 'd["recorded_at"]')" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$ ]]
    [ "$(rfield "$f" '[t["name"] for t in d["tools"]]')" = \
      "['issue-token', 'review-gh', 'review-run', 'review-mcp', 'review-mcp.json', 'review-prompt.md', 'review-settings.json', 'review_leak_gate.py']" ]
    # where each is installed (the real path, not the test prefix) and its bytes
    [ "$(rfield "$f" 'd["tools"][0]["path"]')" = "/usr/local/lib/shogun-factory/issue-token" ]
    [ "$(rfield "$f" 'd["tools"][0]["sha256"]')" = "$(sha256sum "$LIBDIR/issue-token" | cut -d' ' -f1)" ]
    [ "$(rfield "$f" 'd["tools"][7]["sha256"]')" = "$(sha256sum "$LIBDIR/review_leak_gate.py" | cut -d' ' -f1)" ]
    [ "$(rfield "$f" 'any("why" in t for t in d["tools"])')" = "False" ]
    # no path of this machine in the record
    run ! grep -F "$BASE" "$f"
}

@test "start record: the folder of the records is a path that git does not track" {
    git -C "$REPO" check-ignore -q "$REPO/queue/factory_starts/demo/7/x.yaml"
}

@test "start record: a tool that cannot be read is the unknown word with a reason, not 0 or empty" {
    events 1 "$(ev 1 labeled approved example-approver)"
    rm -f -- "$LIBDIR/review-mcp.json"
    rm -f -- "$LIBDIR/review-settings.json"
    mkdir "$LIBDIR/review-settings.json"
    assign
    passed
    f="$STARTS/$(records)"
    [ "$(rfield "$f" 'd["tools"][4]["name"]')" = "review-mcp.json" ]
    [ "$(rfield "$f" 'd["tools"][4]["sha256"]')" = "不明" ]
    [ "$(rfield "$f" 'd["tools"][4]["why"]')" = "no such file or directory" ]
    [ "$(rfield "$f" 'd["tools"][6]["sha256"]')" = "不明" ]
    [ "$(rfield "$f" 'd["tools"][6]["why"]')" = "is a directory" ]
    # the others are read
    [ "$(rfield "$f" 'd["tools"][0]["sha256"]')" = "$(sha256sum "$LIBDIR/issue-token" | cut -d' ' -f1)" ]
    [ "$(rfield "$f" 'sum(1 for t in d["tools"] if t["sha256"] == "不明")')" = "2" ]
    [ "$(rfield "$f" 'any(t["sha256"] in ("", "0", 0, None) for t in d["tools"])')" = "False" ]
}

@test "start record: when nothing is installed every tool is the unknown word and the contract still starts" {
    events 1 "$(ev 1 labeled approved example-approver)"
    export SHOGUN_FACTORY_INSTALL_ROOT="$BASE/not-installed"
    assign
    passed
    f="$STARTS/$(records)"
    [ "$(rfield "$f" 'sum(1 for t in d["tools"] if t["sha256"] == "不明" and t["why"])')" = "8" ]
}

@test "start record: a HEAD that cannot be read is the unknown word with a reason" {
    events 1 "$(ev 1 labeled approved example-approver)"
    mkdir "$BASE/fakegit"
    REAL_GIT="$(command -v git)"
    cat > "$BASE/fakegit/git" <<FAKE
#!/usr/bin/env bash
if [ "\$3 \$4 \$5" = "rev-parse --verify HEAD" ]; then echo "fatal: simulated" >&2; exit 128; fi
exec "$REAL_GIT" "\$@"
FAKE
    chmod +x "$BASE/fakegit/git"
    PATH="$BASE/fakegit:$PATH" assign
    passed
    f="$STARTS/$(records)"
    [ "$(rfield "$f" 'd["shogun_head"]["commit"]')" = "不明" ]
    [ "$(rfield "$f" 'd["shogun_head"]["why"]')" = "HEAD cannot be read (git exit 128): fatal: simulated" ]
}

@test "start record: a second start of the same contract is added, nothing is overwritten" {
    events 1 "$(ev 1 labeled approved example-approver)"
    assign
    passed
    first="$(records)"
    cp "$STARTS/$first" "$BASE/first.copy"
    sleep 0.01
    assign
    [ "$status" -eq 1 ]          # the worktree exists already
    [ "$(records | wc -l)" -eq 2 ]
    [ "$(records | head -1)" = "$first" ]
    cmp "$STARTS/$first" "$BASE/first.copy"
    [ "$(records | head -1)" != "$(records | tail -1)" ]
}

@test "start record: not written when the approval check stops the contract" {
    events 1 "$(ev 1 labeled approved someone-else)"
    assign
    stopped "who is not the approver"
    [ ! -e "$BASE/stage7" ]
}

@test "start record: a record that cannot be written stops the start before the worktree" {
    events 1 "$(ev 1 labeled approved example-approver)"
    mkdir -p "$BASE/stage7"
    : > "$BASE/stage7/queue"      # queue is a file: the folder cannot be made
    assign
    stopped "cannot write the start record"
    [[ "$stderr" == *"no worktree is created"* ]]
}

# ------------------------------------------------------------ standing contracts

CASES_REL=tests/factory/standing_contract_cases.yaml

# world <case> — the issues of one case: the dependency contract #7 and the standing contract #5
world() {
    python3 "$REPO/tests/factory/standing_contract_world.py" "$REPO/$CASES_REL" "$1" "$BASE/api" \
        7 5 example-approver demo
    # the fake serves issue 7 and its events under the names of the other tests
    cp "$BASE/api/issue.7.json" "$BASE/api/issue.json"
    cp "$BASE/api/events.7.json" "$BASE/api/events.1.json"
}

# names <pass|stop> — the names of the cases of the shared table
names() {
    python3 "$REPO/tests/factory/standing_contract_world.py" "$REPO/$CASES_REL" --names "$1"
}

# body_change <issue number> <python statement changing b> — the body of an issue of the world
body_change() {
    local file="$BASE/api/issue.$1.json"
    [ "$1" -ne 7 ] || file="$BASE/api/issue.json"
    python3 - "$file" "$2" <<'PY'
import json, sys
path, change = sys.argv[1:3]
issue = json.load(open(path))
b = issue["body"]
exec(change)
issue["body"] = b
json.dump(issue, open(path, "w"))
PY
}

# removed_worktree — so that the next case may create it again
removed_worktree() {
    git -C "$DEMO" worktree remove "$BASE/root/demo-app/ctr-7"
    git -C "$DEMO" branch -q -D ctr-7-add-thing
}

# expected <case> — a text of the reason that assign-contract gives for a case that stops
expected() {
    case $1 in
        standing_missing) echo "cannot read repos/example-owner/demo-app/issues/5" ;;
        standing_is_a_pull_request) echo "#5 is a pull request" ;;
        standing_closed) echo "#5 is not open" ;;
        standing_without_contract_label) echo "does not have the 'contract' label" ;;
        standing_without_approved_label) echo "does not have the 'approved' label" ;;
        standing_approval_removed) echo "was removed after it was last added to issue #5" ;;
        standing_approved_by_a_bot) echo "not by a user" ;;
        standing_approved_through_an_app) echo "through a GitHub App" ;;
        standing_approved_by_another_user) echo "who is not the approver" ;;
        standing_edited_after_the_approval | standing_edited_in_the_second_of_the_approval)
            echo "issue #5 was edited after it was approved" ;;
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

@test "standing table: every case that passes starts the contract, without its own approval" {
    local name
    for name in $(names pass); do
        echo "case $name"
        world "$name"
        : > "$BASE/api/calls.log"
        assign
        passed
        # its own events are never read
        run ! grep -F 'issues/7/events' "$BASE/api/calls.log"
        # reads only: GET requests and the query for the last edit of #5
        run ! grep -v -E '^api --include (--method GET |graphql -f query=query\()' "$BASE/api/calls.log"
        removed_worktree
    done
}

@test "standing table: every case that stops, stops for its reason" {
    local name count=0
    for name in $(names stop); do
        echo "case $name"
        world "$name"
        assign
        stopped "$(expected "$name")"
        count=$((count + 1))
    done
    [ "$count" -ge 20 ]
    [ ! -e "$BASE/stage7" ]
}

@test "standing: the scope of the contract has to be inside that of the standing contract" {
    world good_pair
    body_change 7 'b = b.replace("- composer.lock\n", "- composer.lock\n  - package-lock.json\n")'
    assign
    stopped "scope.allow of the contract is not inside"
    world good_pair
    body_change 7 'b = b.replace("- composer.lock\n", "- \"**\"\n")'
    assign
    stopped "scope.allow of the contract is not inside"
    world good_pair
    body_change 7 'b = b.replace("allow:\n  - composer.lock\n", "allow: []\n")'
    assign
    stopped "scope.allow of the contract cannot be read"
    world good_pair
    body_change 5 'b = b.replace("- composer.lock\n", "- \"**\"\n")'
    body_change 7 'b = b.replace("- composer.lock\n", "- \"**\"\n")'
    assign
    stopped "must name single files"
}

@test "standing: an entry of the standing scope that the contract leaves out is no stop" {
    world good_pair
    body_change 5 'b = b.replace("- composer.lock\n", "- composer.lock\n  - fixtures/app/composer.lock\n")'
    assign
    passed
}

@test "standing: an approval of the standing contract without the App field stops" {
    world good_pair
    sed -i 's/, "performed_via_github_app": null//' "$BASE/api/events.5.json"
    assign
    stopped "it cannot be read whether 'approved' of issue #5"
}

@test "standing: a last edit that cannot be read stops" {
    world good_pair
    rm -- "${BASE:?}/api/edited.5.json"
    assign
    stopped "cannot read the query for the last edit of issue #5"
    printf '"ERRORS"' > "$BASE/api/edited.5.json"
    assign
    stopped "the query for the last edit of issue #5 failed"
    printf '"yesterday"' > "$BASE/api/edited.5.json"
    assign
    stopped "the time cannot be read"
}

@test "standing: a standing contract is never assigned, even with its own approval" {
    world good_pair
    body_change 7 'b = b.replace("standing_approval: 5\n", "standing_for: deps_only\n")'
    sed -i 's/{"name": "contract"}/{"name": "contract"}, {"name": "approved"}/' "$BASE/api/issue.json"
    events 1 "$(ev 1 labeled approved example-approver)"
    assign
    stopped "a standing contract is not the contract of a change"
}

@test "standing: an escalated standing or dependency contract stops" {
    world good_pair
    sed -i 's/{"name": "approved"}/{"name": "approved"}, {"name": "Escalated"}/' "$BASE/api/issue.5.json"
    assign
    stopped "the standing contract #5 has the 'escalated' label"
    world good_pair
    sed -i 's/{"name": "contract"}/{"name": "contract"}, {"name": "escalated"}/' "$BASE/api/issue.json"
    assign
    stopped "contract #7 has the 'escalated' label"
}

@test "standing: an unreadable yaml that names a standing approval stops even with its own approval" {
    events 1 "$(ev 1 labeled approved example-approver)"
    python3 - "$BASE/api/issue.json" <<'PY'
import json, sys
issue = json.load(open(sys.argv[1]))
issue["body"] = "```yaml\nid: ctr_7\nid: ctr_7\nstanding_approval: 5\n```\n"
json.dump(issue, open(sys.argv[1], "w"))
PY
    assign
    stopped "mentions a standing approval, but its yaml cannot be read strictly"
}
