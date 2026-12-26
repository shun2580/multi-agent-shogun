#!/usr/bin/env bats
# dark_judge.bats — tests for scripts/factory/dark-judge
#
# GitHub is never contacted: the tool is copied into a throwaway root under the
# git-ignored .work/ directory and a fake gh-factory, put next to the copy,
# serves a file. The rules, registry and ledger of that root are made up, as are
# all logins. Nothing of the real set-up is reachable from the copy.
#
# Run: bats tests/factory/dark_judge.bats

bats_require_minimum_version 1.5.0

HEAD_SHA=1111111111111111111111111111111111111111

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    FIXTURES="$BATS_TEST_DIRNAME/dark_judge_fixtures"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_dark_judge_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/home"
    export HOME="$BASE/home"
    export XDG_CONFIG_HOME="$BASE/home/.config"
    export GIT_CONFIG_GLOBAL="$BASE/home/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid
    export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
    export GIT_TERMINAL_PROMPT=0

    ROOT="$BASE/root"
    mkdir -p "$ROOT/scripts/factory" "$ROOT/config" "$ROOT/mandate" "$ROOT/fake"
    cp "$REPO/scripts/factory/dark-judge" "$ROOT/scripts/factory/dark-judge"
    cp "$REPO/scripts/factory/dark_category.py" "$ROOT/scripts/factory/dark_category.py"
    cp "$REPO/scripts/factory/dep_update.py" "$ROOT/scripts/factory/dep_update.py"
    cp "$REPO/scripts/factory/main_flow.py" "$ROOT/scripts/factory/main_flow.py"
    cp "$FIXTURES/fake-gh-factory" "$ROOT/scripts/factory/gh-factory"
    chmod +x "$ROOT/scripts/factory/dark-judge" "$ROOT/scripts/factory/gh-factory"
    TOOL="$ROOT/scripts/factory/dark-judge"
    RULES="$ROOT/scripts/factory/dark-rules.yaml"
    LEDGER="$ROOT/mandate/dark_ledger.yaml"

    cat > "$ROOT/config/projects.yaml" <<'EOF'
projects:
  - id: demo
    factory: true
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
    approver: "example-approver"
    app_login: "example-bot[bot]"
  - id: plain
    factory: false
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
EOF

    git init -q -b main "$ROOT"
    write_rules
    commit_rules
    printf 'version: 1\nentries: []\n' > "$LEDGER"
    write_flow
    reset_github
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# write_rules [plain|candidate|empty|flipped]
#   candidate: one product kind 'config' that allow does not know, and two candidate categories
#   empty:     no category at all
#   flipped:   other names and no category used
write_rules() {
    local variant="${1:-plain}" candidate_paths="" categories
    categories=$'categories:\n  - {name: tests_only, dark: true, kinds: [test]}\n  - {name: docs_only, dark: true, kinds: [doc]}\n  - {name: tests_and_docs, dark: true, kinds: [test, doc]}\n'
    case "$variant" in
        candidate)
            candidate_paths=$'    candidate_paths:\n      - {kind: config, dir: config, recursive: true, extensions: [yml, json]}\n'
            categories+=$'  - {name: config_only, dark: false, kinds: [config]}\n  - {name: tests_and_config, dark: false, kinds: [test, config]}\n' ;;
        empty) categories=$'categories: []\n' ;;
        flipped) categories=$'categories:\n  - {name: a_tests, dark: false, kinds: [test]}\n  - {name: b_docs, dark: false, kinds: [doc]}\n' ;;
    esac
    cat > "$RULES" <<EOF
version: 1
enabled: true
audit_since: ""
daily_merge_limit: 5
reviewer:
  login: "example-reviewer[bot]"
  user_id: 111
  app_id: 222
ci_app_id: 333
required_checks:
  - {context: ci, integration_id: 333}
  - {context: security, integration_id: 333}
  - {context: ai-review, integration_id: 222}
dependencies: {enabled: false, cooldown_days: 3, class_check: dependency-class}
product_traits:
  demo: {deploy_on_merge: false, required_checks_run_tests: true}
products:
  demo:
    allow:
      - {kind: test, dir: tests, recursive: true, extensions: [php, json, md, txt]}
      - {kind: doc, path: README.md}
      - {kind: doc, dir: docs, recursive: false, extensions: [md]}
    deny_paths: [docs/spec.md]
    deny_names: [CLAUDE.md, AGENTS.md]
    deny_dirs: [.claude]
${candidate_paths}${categories}
EOF
}

commit_rules() {
    git -C "$ROOT" add scripts/factory/dark-rules.yaml
    git -C "$ROOT" commit -q --allow-empty -m rules
}

# flow <line of the registry, or empty for none> — the record of the main flow in the registry
flow() {
    sed -i '/main_flow_check:/d' "$ROOT/config/projects.yaml"
    [ -z "$1" ] || sed -i "s/^  - id: demo\$/&\n    main_flow_check: \"$1\"/" "$ROOT/config/projects.yaml"
}

# write_flow — both parts of the record say that a test checks the main flow of the product
write_flow() {
    flow 'auto 2026-12-20 aaaaaaaa'
    cat > "$ROOT/config/main_flow_evidence.yaml" <<EOF
products:
  demo:
    value: auto
    read_at: 2026-12-20
    commit: $(printf 'a%.0s' {1..40})
    flow: a reservation is made and shows in the list
    watch: [src/Reservation.php]
    tests: [tests/Feature/ReservationTest.php]
    breaks:
      - {change: the list is not saved, test: ReservationTest, line: the list is empty}
EOF
    commit_flow
}

# commit_flow — the record of the main flow counts only as it is committed
commit_flow() {
    git -C "$ROOT" add config/main_flow_evidence.yaml
    git -C "$ROOT" commit -q --allow-empty -m flow
}

reset_github() {
    cp "$FIXTURES/github.json" "$ROOT/fake/github.json"
    : > "$ROOT/fake/calls.log"
    printf '{}' > "$ROOT/fake/counts.json"
}

# mut <python statements> — change the answers of the fake GitHub
mut() {
    python3 - "$ROOT/fake/github.json" "$1" <<'EOF'
import copy, json, sys
path = sys.argv[1]
with open(path) as handle:
    document = json.load(handle)
r = document["responses"]
P = "repos/example-owner/demo-app/"
H = "1" * 40
T = "2" * 40
page = "per_page=100&page=1"
names = {
    "RULES": P + "rules/branches/main?" + page,
    "PR": P + "pulls/5",
    "PR_EVENTS": P + "issues/5/events?" + page,
    "REVIEWS": P + "pulls/5/reviews?" + page,
    "LINES": P + "pulls/5/comments?" + page,
    "TALK": P + "issues/5/comments?" + page,
    "ISSUE": P + "issues/7",
    "EVENTS": P + "issues/7/events?" + page,
    "NOTES": P + "issues/7/comments?" + page,
    "QUERY": "graphql",
    "PULLQUERY": "graphql_pull",
    "FILES": P + "pulls/5/files?" + page,
    "COMMIT": P + "git/commits/" + H,
    "TREE": P + "git/trees/" + T + "?recursive=1",
    "OWNERS": P + "contents/.github/CODEOWNERS?ref=main",
    "COMPARE": P + "compare/main..." + H,
    "RUNS": P + "commits/" + H + "/check-runs?filter=all&" + page,
    "STATUSES": P + "commits/" + H + "/statuses?" + page,
    "COMMITS": P + "pulls/5/commits?" + page,
}
scope = dict(names, r=r, P=P, H=H, copy=copy, page=page)
scope["b"] = lambda key: r[key]["body"]


def contract(old, new):
    body = r[names["ISSUE"]]["body"]
    assert old in body["body"], old
    body["body"] = body["body"].replace(old, new)


def add_file(name, status="added", additions=1, deletions=0, mode="100644"):
    r[names["FILES"]]["body"].append(
        {"filename": name, "status": status, "additions": additions, "deletions": deletions})
    r[names["TREE"]]["body"]["tree"].append({"path": name, "mode": mode, "type": "blob"})
    r[names["PR"]]["body"]["changed_files"] += 1


scope.update(contract=contract, add_file=add_file)
exec(sys.argv[2], scope)
with open(path, "w") as handle:
    json.dump(document, handle)
EOF
}

judge() {
    run --separate-stderr "$TOOL" "${1:-demo}" "${2:-5}"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

# expect <exact|has> <overall result|not_ok> [ID=result ...]
#   exact: every condition not named is ok
#   has:   only the named conditions are looked at
expect() {
    python3 - "$status" "$output" "$@" <<'EOF'
import json, sys
status, text, mode, overall = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
wanted = dict(item.split("=") for item in sys.argv[5:])
assert text.count("\n") == 0 and text, "not exactly one line"
out = json.loads(text)
got = {c["id"]: c["result"] for c in out["checks"]}
ids = "G1 G2 G3 G4 P1 P2 P3 C1 C2 N1 C3 C4 C5 F1 F1b F1c F1d F1e F2 S1 S2 S3 S4 S5 S6 L1".split()
assert [c["id"] for c in out["checks"]] == ids, "ids or order differ"
if mode == "exact":
    full = {i: "ok" for i in ids}
    full.update(wanted)
    wanted = full
wrong = {i: (got[i], w) for i, w in wanted.items() if got[i] != w}
assert not wrong, "got, wanted: %s\n%s" % (wrong, [c for c in out["checks"] if c["id"] in wrong])
if overall == "not_ok":
    assert out["result"] != "dark", out["result"]
else:
    assert out["result"] == overall, out["result"]
assert out["dark"] is (out["result"] == "dark")
assert status == (0 if out["dark"] else 1), status
EOF
}

# breaks <result> <ID[,ID...]> <python statements> — one change of the answers
breaks() {
    local result="$1" ids="$2" id wanted=()
    echo "--- $ids must be $result after: $3"
    reset_github
    mut "$3"
    judge
    for id in ${ids//,/ }; do
        wanted+=("$id=$result")
    done
    expect has not_ok "${wanted[@]}"
}

# value <field> — one field of the output
value() {
    python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])[sys.argv[2]]))' "$output" "$1"
}

# ---------------------------------------------------------------- the base case

@test "all conditions are ok: dark, exit 0, every field filled" {
    judge
    expect exact dark
    [ -z "$stderr" ]
    [ "$(value version)" = 1 ]
    [ "$(value tool)" = '"dark-judge"' ]
    [ "$(value project)" = '"demo"' ]
    [ "$(value pr)" = 5 ]
    [ "$(value issue)" = 7 ]
    [ "$(value head_sha)" = "\"$HEAD_SHA\"" ]
    [ "$(value reviewed_sha)" = "\"$HEAD_SHA\"" ]
    [ "$(value base_ref)" = '"main"' ]
    [ "$(value rules_commit)" = "\"$(git -C "$ROOT" rev-parse HEAD)\"" ]
    [[ "$(value judged_at)" =~ ^\"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\+09:00\"$ ]]
    python3 -c 'import json,sys; assert len(json.loads(sys.argv[1])) == 13' "$output"
}

@test "reads only: every call is a GET or the one fixed query, and nothing local is written" {
    before="$(git -C "$ROOT" status --porcelain --untracked-files=all | grep -v ' fake/')"
    judge
    expect exact dark
    python3 - "$ROOT/fake/calls.log" <<'EOF'
import json, sys
calls = [json.loads(line) for line in open(sys.argv[1])]
assert len(calls) > 15
queries = 0
for call in calls:
    assert call[0] == "demo"
    if call[1:4] == ["api", "--include", "graphql"]:
        queries += 1
        assert call[5].startswith("query=query(")
        assert "mutation" not in " ".join(call)
        continue
    assert call[1:5] == ["api", "--include", "--method", "GET"] and len(call) == 6, call
    assert call[5].startswith("repos/example-owner/demo-app/"), call
assert queries == 2, queries
EOF
    [ "$before" = "$(git -C "$ROOT" status --porcelain --untracked-files=all | grep -v ' fake/')" ]
    [ ! -e "$ROOT/.work" ]
}

@test "wrong usage is exit 2 with nothing on standard output and no call" {
    for args in "" "demo" "demo 5 x" "../x 5" "a..b 5" "-demo 5" "demo 0" "demo 05" "demo 1234567890" "demo abc"; do
        # shellcheck disable=SC2086
        run --separate-stderr "$TOOL" $args
        echo "args=[$args] status=$status stdout=[$output]"
        [ "$status" -eq 2 ]
        [ -z "$output" ]
        [[ "$stderr" == usage:* ]]
    done
    [ ! -s "$ROOT/fake/calls.log" ]
}

# --------------------------------------------------------------- G1, G2, rules

@test "G1: the committed flag off is ng" {
    sed -i 's/^enabled: true/enabled: false/' "$RULES"
    commit_rules
    judge
    expect exact not_dark G1=ng
}

@test "G1: a stop file of any kind is ng" {
    mkdir -p "$ROOT/.work/dark"
    : > "$ROOT/.work/dark/STOP"
    judge
    expect exact not_dark G1=ng
    mv "$ROOT/.work/dark/STOP" "$ROOT/.work/dark/was"
    ln -s /nonexistent-target "$ROOT/.work/dark/STOP"
    judge
    expect exact not_dark G1=ng
    mv "$ROOT/.work/dark/STOP" "$ROOT/.work/dark/was-link"
    mkdir "$ROOT/.work/dark/STOP"
    judge
    expect exact not_dark G1=ng
}

@test "G1: enabled true only in the work tree is unreadable" {
    sed -i 's/^enabled: true/enabled: false/' "$RULES"
    commit_rules
    sed -i 's/^enabled: false/enabled: true/' "$RULES"
    judge
    expect exact unreadable G1=unreadable
    # staged but not committed is no better
    git -C "$ROOT" add scripts/factory/dark-rules.yaml
    judge
    expect exact unreadable G1=unreadable
}

@test "G1: an edit hidden from git diff by an index flag is unreadable" {
    sed -i 's/^enabled: true/enabled: false/' "$RULES"
    commit_rules
    sed -i 's/^enabled: false/enabled: true/' "$RULES"
    git -C "$ROOT" update-index --assume-unchanged scripts/factory/dark-rules.yaml
    git -C "$ROOT" diff --quiet HEAD -- scripts/factory/dark-rules.yaml
    judge
    expect exact unreadable G1=unreadable
}

@test "G1: untracked rules are unreadable" {
    git -C "$ROOT" rm -q --cached scripts/factory/dark-rules.yaml
    git -C "$ROOT" commit -q -m untrack
    judge
    expect exact unreadable G1=unreadable
}

@test "G1: a root that is not its own git repository is unreadable and has no rules_commit" {
    mv "$ROOT/.git" "$BASE/git-away"
    judge
    expect exact unreadable G1=unreadable
    [ "$(value rules_commit)" = null ]
}

@test "G1: rules that only a repository around the root has committed are unreadable" {
    mv "$ROOT/.git" "$BASE/git-away"
    git init -q -b main "$BASE"
    mkdir -p "$BASE/scripts/factory"
    cp "$RULES" "$BASE/scripts/factory/dark-rules.yaml"
    git -C "$BASE" add scripts/factory/dark-rules.yaml root/scripts/factory/dark-rules.yaml
    git -C "$BASE" commit -q -m rules
    judge
    expect has not_ok G1=unreadable
}

# rules_refused <label> — the rules file as it is now must be unreadable everywhere it is read
rules_refused() {
    echo "--- rules refused: $1"
    commit_rules
    reset_github
    judge
    expect has not_ok G1=unreadable G2=unreadable G3=unreadable G4=unreadable F1=unreadable F1c=unreadable \
        S1=unreadable S3=unreadable L1=unreadable
}

@test "rules: duplicate key, yes, alias, merge key and a second document are refused" {
    write_rules; printf 'enabled: true\n' >> "$RULES"; rules_refused "duplicate key"
    write_rules; sed -i 's/^enabled: true/enabled: yes/' "$RULES"; rules_refused "yes"
    write_rules; sed -i 's/^ci_app_id: 333/ci_app_id: \&app 333/' "$RULES"; rules_refused "anchor"
    write_rules; sed -i 's/^  demo:/  demo: \&p/' "$RULES"; printf '  other: *p\n' >> "$RULES"; rules_refused "alias"
    write_rules; sed -i 's/^  app_id: 222/  <<: {app_id: 222}/' "$RULES"; rules_refused "merge key"
    write_rules; printf -- '---\nversion: 1\n' >> "$RULES"; rules_refused "second document"
}

@test "rules: unknown, missing and mistyped values are refused" {
    write_rules; printf 'extra: 1\n' >> "$RULES"; rules_refused "unknown key"
    write_rules; sed -i '/^ci_app_id:/d' "$RULES"; rules_refused "missing key"
    write_rules; sed -i 's/^enabled: true/enabled: "true"/' "$RULES"; rules_refused "enabled as text"
    write_rules; sed -i 's/^version: 1/version: true/' "$RULES"; rules_refused "version as bool"
    write_rules; sed -i 's/^audit_since: ""/audit_since: "2026-01-01T00:00:00"/' "$RULES"; rules_refused "time without offset"
    write_rules; sed -i 's/^daily_merge_limit: 5/daily_merge_limit: -1/' "$RULES"; rules_refused "negative limit"
    write_rules; sed -i 's/kind: test,/kind: code,/' "$RULES"; rules_refused "unknown kind"
    write_rules; sed -i 's/extensions: \[md\]}/extensions: [.md]}/' "$RULES"; rules_refused "extension with a dot"
    write_rules; printf '\xff\n' >> "$RULES"; rules_refused "not utf-8"
}

@test "rules: a symbolic link is refused" {
    mv "$RULES" "$ROOT/other.yaml"
    ln -s ../../other.yaml "$RULES"
    rules_refused "symlink"
}

@test "the shipped rules file reads, and its flag is on" {
    sed 's/^  peak-sim:/  demo:/' "$REPO/scripts/factory/dark-rules.yaml" > "$RULES"
    grep -Eq '^enabled: true( |$)' "$REPO/scripts/factory/dark-rules.yaml"
    commit_rules
    judge
    expect has not_dark G1=ok G2=ok G4=ok L1=ok
    # the same file with the flag turned off
    sed -i 's/^enabled: true/enabled: false/' "$RULES"
    commit_rules
    reset_github
    judge
    expect has not_dark G1=ng G2=ok L1=ok
    [[ "$output" == *'"note":"the flag is off"'* ]]
}

@test "G2: a product that the rules do not name is ng, F1 and F1c are unreadable" {
    sed -i 's/^  demo:/  elsewhere:/' "$RULES"
    commit_rules
    judge
    expect has not_dark G1=ok G2=ng F1=unreadable F1c=unreadable
}

@test "G2: not in the registry, or not a factory project, is ng without any GitHub read" {
    for project in nosuch plain; do
        judge "$project"
        expect has not_dark G2=ng G3=unreadable P1=unreadable S3=unreadable
        [ "$(value head_sha)" = null ]
    done
    [ ! -s "$ROOT/fake/calls.log" ]
}

@test "G2: an unreadable registry is unreadable" {
    printf 'projects: []\nprojects: []\n' > "$ROOT/config/projects.yaml"
    judge
    expect has unreadable G2=unreadable P1=unreadable
    [ ! -s "$ROOT/fake/calls.log" ]
}

# -------------------------------------------------------------------------- G3

@test "G3: a weaker ruleset is ng, an unknown shape is unreadable" {
    breaks ng G3 'b(RULES).pop(0)'
    breaks ng G3 'b(RULES).pop(1)'
    breaks ng G3 'b(RULES)[2]["parameters"]["require_code_owner_review"] = False'
    breaks ng G3 'b(RULES)[2]["parameters"]["dismiss_stale_reviews_on_push"] = False'
    breaks ng G3 'b(RULES)[3]["parameters"]["required_status_checks"].pop(2)'
    breaks ng G3 'b(RULES)[3]["parameters"]["required_status_checks"][2]["integration_id"] = 333'
    breaks ng G3 'del b(RULES)[3]["parameters"]["required_status_checks"][0]["integration_id"]'
    breaks unreadable G3 'del b(RULES)[2]["parameters"]["require_code_owner_review"]'
    breaks unreadable G3 'r[RULES]["body"] = {"message": "x"}'
}

# -------------------------------------------------------------------------- G4

# traits <value> — the rules with this value as the traits line of the product
traits() {
    write_rules
    sed -i "s/^  demo: {.*}$/  demo: $1/" "$RULES"
    grep -qxF "  demo: $1" "$RULES"
}

@test "G4: only a product that a merge does not deploy and whose required checks run tests is dark" {
    local deploy tests wanted
    while read -r deploy tests wanted; do
        echo "--- deploy_on_merge=$deploy required_checks_run_tests=$tests must be $wanted"
        traits "{deploy_on_merge: $deploy, required_checks_run_tests: $tests}"
        commit_rules
        reset_github
        judge
        if [ "$wanted" = ok ]; then
            expect exact dark
        else
            expect exact not_dark G4=ng
        fi
    done <<'EOF'
false true ok
true true ng
true false ng
false false ng
EOF
}

@test "G4: the note says which trait stops the product" {
    traits "{deploy_on_merge: true, required_checks_run_tests: true}"
    commit_rules
    judge
    [[ "$output" == *'"id":"G4","result":"ng","note":"a merge of the product goes to production"'* ]]
    traits "{deploy_on_merge: false, required_checks_run_tests: false}"
    commit_rules
    judge
    [[ "$output" == *'"id":"G4","result":"ng","note":"the required checks of the product run no automatic test"'* ]]
}

@test "G4: a product without a traits line is ng, and nothing else is" {
    sed -i 's/^  demo: {/  elsewhere: {/' "$RULES"
    commit_rules
    judge
    expect exact not_dark G4=ng
    [[ "$output" == *'"note":"the rules give no traits of the product"'* ]]
    write_rules
    sed -i -e 's/^product_traits:$/product_traits: {}/' -e '/^  demo: {/d' "$RULES"
    commit_rules
    reset_github
    judge
    expect exact not_dark G4=ng
}

@test "G4: the shipped traits line of portforio-v2 keeps it out of the dark merge" {
    cp "$REPO/scripts/factory/dark-rules.yaml" "$RULES"
    commit_rules
    sed -i 's/^  - id: demo$/  - id: portforio-v2/' "$ROOT/config/projects.yaml"
    judge portforio-v2
    # the GitHub answers are made up, so only the conditions about the product are looked at
    expect has not_dark G2=ng G4=ng
    [[ "$output" == *'"id":"G4","result":"ng","note":"the required checks of the product run no automatic test"'* ]]
    # with the tests said to run, the same line is still refused: a merge goes to production
    sed -i '/^  portforio-v2: {/s/required_checks_run_tests: false/required_checks_run_tests: true/' "$RULES"
    grep -qxF '  portforio-v2: {deploy_on_merge: true, required_checks_run_tests: true}' "$RULES"
    commit_rules
    reset_github
    judge portforio-v2
    expect has not_dark G4=ng
    [[ "$output" == *'"id":"G4","result":"ng","note":"a merge of the product goes to production"'* ]]
}

@test "G4: a missing field, a value that is not true or false, or no product_traits is unreadable" {
    local value
    while IFS= read -r value; do
        traits "$value"
        rules_refused "$value"
        expect has unreadable G4=unreadable
    done <<'EOF'
{required_checks_run_tests: true}
{deploy_on_merge: false}
{}
{deploy_on_merge: yes, required_checks_run_tests: true}
{deploy_on_merge: false, required_checks_run_tests: yes}
{deploy_on_merge: False, required_checks_run_tests: true}
{deploy_on_merge: "false", required_checks_run_tests: true}
{deploy_on_merge: false, required_checks_run_tests: "true"}
{deploy_on_merge: false, required_checks_run_tests: "yes"}
{deploy_on_merge: 0, required_checks_run_tests: true}
{deploy_on_merge: false, required_checks_run_tests: 1}
{deploy_on_merge: null, required_checks_run_tests: true}
{deploy_on_merge: false, required_checks_run_tests: true, extra: true}
[false, true]
true
null
EOF
    write_rules; sed -i '/^product_traits:$/,/^  demo: {/d' "$RULES"; rules_refused "no product_traits"
    expect has unreadable G4=unreadable
    write_rules; sed -i '/^  demo: {/d' "$RULES"; rules_refused "product_traits without a value"
    expect has unreadable G4=unreadable
    # a broken line of another product stops this one too
    write_rules; sed -i 's/^product_traits:$/product_traits:\n  other: {deploy_on_merge: false}/' "$RULES"
    rules_refused "broken line of another product"
    expect has unreadable G4=unreadable
}

# ------------------------------------------------------------------ P1, P2, P3

@test "P1: state, branches, author" {
    breaks ng P1 'b(PR)["state"] = "closed"'
    breaks ng P1 'b(PR)["draft"] = True'
    breaks ng P1 'b(PR)["merged"] = True'
    breaks ng P1 'b(PR)["base"]["ref"] = "other"'
    breaks ng P1 'b(PR)["head"]["repo"] = {"id": 901, "full_name": "someone/demo-app"}'
    breaks ng P1 'b(PR)["head"]["repo"] = None'
    breaks ng P1 'b(PR)["head"]["ref"] = "feature/x"'
    breaks ng P1 'b(PR)["head"]["ref"] = "ctr-07-x"'
    breaks ng P1 'b(PR)["user"]["login"] = "someone-else"'
    breaks ng P1 'b(PR)["user"]["type"] = "User"'
    breaks unreadable P1 'del b(PR)["draft"]'
    breaks unreadable P1 'b(PR)["draft"] = 0'
}

@test "P1: a changed base is found in the issue events, on any page" {
    breaks ng P1 'b(PR_EVENTS).append({"id": 2, "event": "base_ref_changed"})'
    breaks ng P1 'b(PR_EVENTS).append({"id": 2, "event": "automatic_base_change_succeeded"})'
    breaks ng P1 'b(PR_EVENTS).append({"id": 2, "event": "automatic_base_change_failed"})'
    breaks ng P1 'r[PR_EVENTS]["next"] = True; r[PR_EVENTS.replace("&page=1", "&page=2")] = {"body": [{"id": 3, "event": "base_ref_changed"}]}'
    grep -q 'issues/5/events?per_page=100&page=2' "$ROOT/fake/calls.log"
    # the timeline is not the source
    run ! grep -q 'timeline' "$ROOT/fake/calls.log"
}

@test "P1 and S5: events that cannot be read to the end are unreadable" {
    breaks unreadable P1,S5 'r[PR_EVENTS]["endless"] = True'
    grep -q 'issues/5/events?per_page=100&page=20' "$ROOT/fake/calls.log"
    run ! grep -q 'issues/5/events?per_page=100&page=21' "$ROOT/fake/calls.log"
    breaks unreadable P1,S5 'r[PR_EVENTS] = {"exit": 1}'
    breaks unreadable P1,S5 'r[PR_EVENTS]["next"] = True'
    breaks unreadable P1,S5 'b(PR_EVENTS).append({"id": 2})'
}

@test "P2: auto-merge, blocking labels and review requests are ng" {
    breaks ng P2 'b(PR)["auto_merge"] = {"merge_method": "squash"}'
    breaks ng P2 'b(PR)["labels"] = [{"name": "light"}]'
    breaks ng P2 'b(PR)["labels"] = [{"name": "Escalated"}]'
    breaks ng P2 'b(PR)["requested_reviewers"] = [{"login": "x"}]'
    breaks ng P2 'b(PR)["requested_teams"] = [{"slug": "x"}]'
    breaks unreadable P2 'del b(PR)["auto_merge"]'
    breaks unreadable P2 'b(PR)["labels"] = [{}]'
}

@test "P3: any trace of a person is ng" {
    breaks ng P3 'b(REVIEWS).append({"id": 1})'
    breaks ng P3 'b(LINES).append({"id": 1})'
    breaks ng P3 'b(TALK).append({"id": 2, "user": {"login": "example-approver", "id": 5, "type": "User"}})'
    breaks ng P3 'b(TALK)[0]["user"]["id"] = 112'
    breaks ng P3 'b(TALK)[0]["user"]["login"] = "example-bot[bot]"'
    breaks unreadable P3 'del b(TALK)[0]["user"]'
    breaks unreadable P3 'r[REVIEWS] = {"exit": 1}'
}

# ---------------------------------------------------------------- the contract

@test "C1: the contract issue and its approval" {
    breaks ng C1 'b(ISSUE)["state"] = "closed"'
    breaks ng C1 'b(ISSUE)["pull_request"] = {}'
    breaks ng C1 'b(ISSUE)["labels"] = [{"name": "contract"}]'
    breaks ng C1 'b(ISSUE)["labels"] = [{"name": "approved"}]'
    breaks ng C1 'b(ISSUE)["labels"].append({"name": "escalated"})'
    breaks ng C1 'b(ISSUE)["repository_url"] = "https://api.github.com/repos/example-owner/other"'
    breaks ng C1 'b(EVENTS)[1]["actor"]["login"] = "someone-else"'
    breaks ng C1 'b(EVENTS)[1]["actor"]["type"] = "Bot"'
    breaks ng C1 'b(EVENTS)[1]["performed_via_github_app"] = {"slug": "x"}'
    breaks ng C1 'b(EVENTS).append({"id": 13, "event": "unlabeled", "created_at": "2026-01-01T00:00:06Z", "label": {"name": "approved"}})'
    breaks ng C1,N1 'b(PR)["body"] += "\nalso fixes #9\n"'
    breaks unreadable C1 'b(EVENTS).pop(1)'
    breaks unreadable C1 'r[EVENTS] = {"exit": 1}'
}

@test "C2: the yaml block of the contract" {
    breaks ng C2 'contract("class_hint: dark", "class_hint: light")'
    breaks ng C2 'contract("class_hint: dark", "class_hint: Dark")'
    breaks ng C2 'contract("product: demo", "product: other")'
    breaks ng C2 'contract("id: ctr_7", "id: ctr_8")'
    breaks ng C2 'contract("```yaml", "```text")'
    breaks ng C2 'b(ISSUE)["body"] += "\n```yaml\nid: ctr_7\n```\n"'
    breaks ng C2 'b(ISSUE)["body"] = None'
    breaks ng C2 'contract("class_hint: dark\n```\n", "class_hint: dark\n")'
}

@test "C2: duplicate key, yes, alias, merge key and a second document in the contract are refused" {
    breaks unreadable C2,C3,F1e 'contract("class_hint: dark", "class_hint: light\nclass_hint: dark")'
    breaks unreadable C2 'contract("class_hint: dark", "class_hint: dark\nflag: yes")'
    breaks unreadable C2 'contract("product: demo", "product: &p demo\ncopy: *p")'
    breaks unreadable C2 'contract("product: demo", "<<: {product: demo}")'
    breaks unreadable C2 'contract("class_hint: dark", "class_hint: dark\n---\nid: ctr_7")'
}

@test "N1: the three numbers must be the same" {
    breaks ng N1 'b(PR)["head"]["ref"] = "ctr-8-add-tests"'
    breaks ng N1 'b(PR)["body"] = "Closes #8\n"'
    breaks ng N1 'contract("id: ctr_7", "id: ctr_8")'
    [ "$(value issue)" = null ]
    breaks unreadable N1 'r[ISSUE] = {"exit": 1}'
    breaks unreadable N1 'b(ISSUE)["number"] = 8'
}

@test "N1: only one closing reference, written 'Closes #N'" {
    breaks ng N1,C1 'b(PR)["body"] = "Closes #07\n"'
    breaks ng N1,C1 'b(PR)["body"] = "closes #7\n"'
    breaks ng N1,C1 'b(PR)["body"] = "Fixes #7\n"'
    breaks ng N1,C1 'b(PR)["body"] = "Closes: #7\n"'
    breaks ng N1,C1 'b(PR)["body"] = "Closes example-owner/demo-app#7\n"'
    breaks ng N1,C1 'b(PR)["body"] = "Closes https://github.com/example-owner/demo-app/issues/7\n"'
    breaks ng N1,C1 'b(PR)["body"] = "Closes #7\nCloses #7\n"'
    breaks ng N1,C1 'b(PR)["body"] += "RESOLVED: other/repo#3\n"'
    for text in 'fixes (#9)' 'fixes [#9]' 'test_fix #9' 'fix: https://example.com/page'; do
        breaks ng N1,C1 "b(PR)['body'] += '$text\n'"
    done
    breaks ng N1,C1 'b(PR)["body"] = "Closes #7abc\n"'
    breaks ng N1,C1 'b(PR)["body"] = "Part of #7\n"'
    breaks ng N1,C1 'b(PR)["body"] = None'
    breaks unreadable C2,C3,C4,F1e 'b(PR)["body"] = "no reference\n"'
    reset_github
    mut 'b(PR)["body"] = "Closes #7\n\nA prefix #3 and the suffixes #4 are not closing words.\n"'
    judge
    expect exact dark
}

@test "N1 and C1: the title and the commit messages close nothing" {
    breaks ng N1,C1 'b(PR)["title"] = "Closes #7"'
    breaks ng N1,C1 'b(PR)["title"] = "fix: #9 in the usage document"'
    breaks ng N1,C1 'b(PR)["title"] = "docs: resolved owner/repo#3"'
    for word in close closes closed fix fixes fixed resolve resolves resolved; do
        breaks ng N1,C1 "b(COMMITS)[0]['commit']['message'] = 'test: add tests\n\n${word^} #9\n'"
    done
    breaks ng N1,C1 'b(COMMITS)[0]["commit"]["message"] = "x\n\nfixes https://github.com/example-owner/demo-app/issues/9"'
    # brackets, an underscore before the word and any URL, as the merge commit is read
    for text in 'fixes (#9)' 'fixes [#9]' 'Closes: <owner/repo#9>' 'test_fix #9' 'fix: https://example.com/page' \
                'resolves (https://docs.example.org/x)'; do
        breaks ng N1,C1 "b(PR)['title'] = '$text'"
        breaks ng N1,C1 "b(COMMITS)[0]['commit']['message'] = 'test: add tests\n\n$text'"
    done
    # on a commit that is not the head
    two='old = "5" * 40; b(PR)["commits"] = 2; r[P + "commits/" + old + "/statuses?" + page] = {"body": []}'
    breaks ng N1,C1 "$two; b(COMMITS).insert(0, {'sha': old, 'commit': {'message': 'closes #9'}})"
    breaks unreadable N1,C1 'del b(PR)["title"]'
    breaks unreadable N1,C1 'del b(COMMITS)[0]["commit"]'
    breaks unreadable N1,C1,S5 'b(PR)["commits"] = 2'
    breaks unreadable N1,C1 'r[COMMITS] = {"exit": 1}'
    reset_github
    mut 'b(PR)["title"] = "fix: correct the prefix of #7"; b(COMMITS)[0]["commit"]["message"] = "fix: the usage line\n\nSee #7."'
    judge
    expect exact dark
}

@test "C3: every criterion is verified by a test or a command" {
    breaks ng C3 'contract("verify: command", "verify: manual")'
    breaks ng C3 'contract("    verify: command\n", "")'
    breaks ng C3 'contract("verify: command", "verify: Test")'
    breaks ng C3 'contract("criteria:", "criteria: []\nold:")'
    breaks ng C3 'contract("criteria:", "other:")'
}

@test "C3: a criterion marked as not rerun is never dark" {
    breaks ng C3 'contract("verify: command", "verify: command\n    rerun: false\n    rerun_reason: the output depends on the network")'
    breaks ng C3 'contract("verify: command", "verify: command\n    rerun: true")'
    breaks ng C3 'contract("verify: test", "verify: test\n    rerun: false\n    rerun_reason: x")'
    # a command that the CI reruns is judged as before
    reset_github
    mut 'contract("verify: command", "verify: command\n    run: grep -c usage README.md")'
    judge
    expect exact dark
}

@test "C3: every verify-output block of the description names the head of the pull request" {
    reset_github
    mut 'b(PR)["body"] += "\n```verify-output C2 head=" + H + " base=" + "3" * 40 + " exit=0\n1\n```\n"'
    judge
    expect exact dark
    breaks ng C3 'b(PR)["body"] += "\n```verify-output C2 head=" + "3" * 40 + " base=" + "3" * 40 + " exit=0\n1\n```\n"'
    # one block of two is another head
    breaks ng C3 'b(PR)["body"] += "\n```verify-output C1 head=" + H + " base=" + "3" * 40 + " exit=0\n1\n```\n\n```verify-output C2 head=" + "3" * 40 + " base=" + "3" * 40 + " exit=0\n1\n```\n"'
    # a longer fence and a tilde fence are blocks as well
    breaks ng C3 'b(PR)["body"] += "\n````verify-output C2 head=" + "3" * 40 + " base=" + "3" * 40 + " exit=0\n```\n````\n"'
    breaks ng C3 'b(PR)["body"] += "\n~~~verify-output C2 head=" + "3" * 40 + " base=" + "3" * 40 + " exit=0\n1\n~~~\n"'
    # a header that cannot be read, a block that is not closed, a short head
    breaks ng C3 'b(PR)["body"] += "\n```verify-output C2\n1\n```\n"'
    breaks ng C3 'b(PR)["body"] += "\n```verify-output C2 head=" + H + " base=" + "3" * 40 + " exit=0\n1\n"'
    breaks ng C3 'b(PR)["body"] += "\n```verify-output C2 head=" + H[:39] + " base=" + "3" * 40 + " exit=0\n1\n```\n"'
    breaks ng C3 'b(PR)["body"] += "\n```verify-output C2 head=" + "A" * 40 + " base=" + "3" * 40 + " exit=0\n1\n```\n"'
    # a block that the other fence of the description holds as plain text is not a block
    reset_github
    mut 'b(PR)["body"] += "\n````text\n```verify-output C2 head=" + "3" * 40 + " base=" + "3" * 40 + " exit=0\n```\n````\n"'
    judge
    expect exact dark
}

@test "C3: a verify-output block with an exit code other than 0 is never dark" {
    breaks ng C3 'b(PR)["body"] += "\n```verify-output C1 head=" + H + " base=" + "3" * 40 + " exit=1\n1\n```\n"'
    # one block of two is enough, wherever it stands
    breaks ng C3 'b(PR)["body"] += "\n```verify-output C1 head=" + H + " base=" + "3" * 40 + " exit=127\n1\n```\n\n```verify-output C2 head=" + H + " base=" + "3" * 40 + " exit=0\n1\n```\n"'
}

@test "C3: verify-output blocks that all have the exit code 0 are judged as before" {
    reset_github
    mut 'b(PR)["body"] += "\n```verify-output C1 head=" + H + " base=" + "3" * 40 + " exit=0\n1\n```\n\n```verify-output C2 head=" + H + " base=" + "3" * 40 + " exit=0\n1\n```\n"'
    judge
    expect exact dark
}

@test "C3: a verify-output block whose exit code cannot be read is never dark" {
    local field
    for field in '' ' exit=' ' exit=x' ' exit=-1' ' exit=00' ' exit=0 exit=1'; do
        breaks ng C3 'b(PR)["body"] += "\n```verify-output C1 head=" + H + " base=" + "3" * 40 + "'"$field"'\n1\n```\n"'
    done
}

@test "C3: a description changed after the last run of the CI is never dark" {
    # the time of the last edit against the start of the last run of the CI on the head
    breaks ng C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:31Z"'
    # the same second cannot be told apart, so it is no pass
    breaks ng C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:30Z"'
    # a later run of the CI that read the changed description is the one that counts
    reset_github
    mut 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:40Z"; b(RUNS)["check_runs"].append({"name": "ci", "status": "completed", "conclusion": "success", "started_at": "2026-01-01T00:01:50Z", "app": {"id": 333}}); b(RUNS)["total_count"] = 4'
    judge
    expect exact dark
    # a run of the same name by another app does not count
    breaks ng C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:40Z"; b(RUNS)["check_runs"].append({"name": "ci", "status": "completed", "conclusion": "success", "started_at": "2026-01-01T00:01:50Z", "app": {"id": 9}}); b(RUNS)["total_count"] = 4'
}

@test "C3: a description changed before the last run of the CI is judged as before" {
    reset_github
    mut 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:29Z"'
    judge
    expect exact dark
    reset_github
    mut 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = None'
    judge
    expect exact dark
    # before the run, but another condition of C3 does not hold
    breaks ng C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:29Z"; b(PR)["body"] += "\n```verify-output C2 head=" + "3" * 40 + " base=" + "3" * 40 + " exit=0\n1\n```\n"'
}

@test "C3: a time of the last edit that cannot be read is no pass" {
    breaks unreadable C3 'r[PULLQUERY] = {"exit": 1}'
    breaks unreadable C3 'b(PULLQUERY)["errors"] = [{"message": "x"}]'
    breaks unreadable C3 'del b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"]'
    breaks unreadable C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"] = None'
    breaks unreadable C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "yesterday"'
    # an edited description and no usable start of the run of the CI
    breaks unreadable C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:00Z"; del b(RUNS)["check_runs"][0]["started_at"]'
    breaks unreadable C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:00Z"; b(RUNS)["check_runs"][0]["started_at"] = None'
    breaks unreadable C3 'b(PULLQUERY)["data"]["repository"]["pullRequest"]["lastEditedAt"] = "2026-01-01T00:01:00Z"; b(RUNS).update(total_count=1, check_runs=[b(RUNS)["check_runs"][1]])'
}

@test "C4: nothing changed after the approval" {
    breaks ng C4 'b(QUERY)["data"]["repository"]["issue"]["lastEditedAt"] = "2026-01-01T00:00:06Z"'
    breaks ng C4 'b(NOTES).append({"id": 1, "created_at": "2026-01-01T00:00:06Z"})'
    breaks unreadable C4 'r[QUERY] = {"exit": 1}'
    breaks unreadable C4 'b(QUERY)["errors"] = [{"message": "x"}]'
    breaks unreadable C4 'del b(QUERY)["data"]["repository"]["issue"]["lastEditedAt"]'
    breaks unreadable C4 'b(QUERY)["data"]["repository"]["issue"] = None'
    breaks unreadable C4 'r[NOTES] = {"exit": 1}'
    reset_github
    mut 'b(QUERY)["data"]["repository"]["issue"]["lastEditedAt"] = None; b(NOTES).append({"id": 1, "created_at": "2026-01-01T00:00:03Z"})'
    judge
    expect exact dark
}

# the times of a contract approved again after the run of the contract check: the check
# started at 15:56:02, the approval was removed and added again at 22:39:24
REAPPROVED='b(RUNS)["check_runs"][2]["started_at"] = "2026-12-14T15:56:02Z"; b(EVENTS).extend([{"id": 13, "event": "unlabeled", "created_at": "2026-12-14T22:39:00Z", "label": {"name": "approved"}}, {"id": 14, "event": "labeled", "created_at": "2026-12-14T22:39:24Z", "label": {"name": "approved"}, "actor": {"login": "example-approver", "type": "User"}, "performed_via_github_app": None}])'

# contract_run <started_at> — one more run of the contract check on the head
contract_run() {
    printf 'b(RUNS)["check_runs"].append({"name": "contract", "status": "completed", "conclusion": "success", "started_at": "%s", "app": {"id": 333, "slug": "github-actions"}}); b(RUNS)["total_count"] = 4' "$1"
}

@test "C4: an approval after the start of the last run of the contract check is never dark" {
    reset_github
    mut "$REAPPROVED"
    judge
    expect exact not_dark C4=ng
    [[ "$output" == *"the contract was approved after the last run of the contract check started"* ]]
    # a label of another case is the same label
    breaks ng C4 "$REAPPROVED"'; b(EVENTS)[-1]["label"]["name"] = "Approved"'
}

@test "C4: a run of the contract check started after the last approval is dark again" {
    reset_github
    mut "$REAPPROVED; $(contract_run 2026-12-14T22:41:00Z)"
    judge
    expect exact dark
    # the latest start counts, whatever the order of the runs
    reset_github
    mut "$REAPPROVED; $(contract_run 2026-12-14T22:39:25Z)"'; b(RUNS)["check_runs"].reverse()'
    judge
    expect exact dark
}

@test "C4: the approval and the start of the contract check in the same second is no pass" {
    breaks ng C4 'b(RUNS)["check_runs"][2]["started_at"] = "2026-01-01T00:00:05Z"'
    breaks ng C4 "$REAPPROVED; $(contract_run 2026-12-14T22:39:24Z)"
}

@test "C4: no readable start of a run of the contract check is no pass" {
    breaks unreadable C4 'b(RUNS)["check_runs"].pop(2); b(RUNS)["total_count"] = 2'
    breaks unreadable C4 'b(RUNS)["check_runs"][2]["name"] = "lint"'
    breaks unreadable C4 'b(RUNS)["check_runs"][2]["app"]["slug"] = "other-app"'
    breaks unreadable C4 'del b(RUNS)["check_runs"][2]["app"]["slug"]'
    breaks unreadable C4 'del b(RUNS)["check_runs"][2]["started_at"]'
    breaks unreadable C4 'b(RUNS)["check_runs"][2]["started_at"] = None'
    breaks unreadable C4 'b(RUNS)["check_runs"][2]["started_at"] = "yesterday"'
    breaks unreadable C4 'r[RUNS] = {"exit": 1}'
}

# ----------------------------------------------------------------------- files

@test "F1: only the allowed paths" {
    breaks ng F1 'add_file("src/a.php")'
    breaks ng F1 'add_file("docs/spec.md")'
    breaks ng F1 'add_file("docs/SPEC.md")'
    breaks ng F1 'add_file("tests/CLAUDE.md")'
    breaks ng F1 'add_file("tests/a/agents.md")'
    breaks ng F1 'add_file("tests/.claude/a.md")'
    breaks ng F1 'add_file("docs/deep/a.md")'
    breaks ng F1 'add_file("tests/run.sh")'
    breaks ng F1 'add_file("Tests/a.php")'
    breaks ng F1 'add_file("readme.md")'
    breaks ng F1 'b(PR)["changed_files"] = 101'
    breaks ng F1 'b(PR)["changed_files"] = 0; r[FILES]["body"] = []'
    breaks unreadable F1,F1b,F1c,F1d,F1e 'b(PR)["changed_files"] = 4'
    breaks unreadable F1 'add_file("tests/../src/a.php")'
    breaks unreadable F1 'r[FILES] = {"exit": 1}'
    reset_github
    mut 'add_file("README.md"); add_file("tests/fixtures/deep/a.json")'
    judge
    expect has not_ok F1=ok
}

# factory_lens <path>... — the shipped rules with the product factory-lens standing for the made-up 'demo', the
# CODEOWNERS lines of that product that name a path of the decision, and a pull request that changes only these paths
factory_lens() {
    local name statements='r[FILES]["body"] = []; r[TREE]["body"]["tree"] = [{"path": "x", "mode": "040000", "type": "tree"}]; b(PR)["changed_files"] = 0;'
    # (the reviewer, the CI app and the fourth required check are those of the made-up GitHub; the flag, the traits,
    # the allow and deny lists and the categories are the shipped ones)
    sed -e 's/^  factory-lens:/  demo:/' -e 's/shun2580-factory-reviewer\[bot\]/example-reviewer[bot]/' \
        -e 's/user_id: 364679995/user_id: 111/' -e 's/app_id: 6052903/app_id: 222/' -e 's/ci_app_id: 15368/ci_app_id: 333/' \
        -e 's/integration_id: 15368/integration_id: 333/' -e 's/integration_id: 6052903/integration_id: 222/' \
        -e '/context: ci-attest/d' "$REPO/scripts/factory/dark-rules.yaml" > "$RULES"
    grep -Eq '^enabled: true( |$)' "$RULES"
    commit_rules
    reset_github
    for name in "$@"; do
        statements+=" add_file(\"$name\", \"modified\", 1, 1);"
    done
    statements+=' contract("    - docs/*.md\n", "    - docs/*.md\n    - README.md\n    - schema/**\n    - docs/design/**\n    - internal/**\n    - main.go\n");'
    statements+=' r[OWNERS]["text"] = "/.github/ @example-approver\n/scripts/ci/ @example-approver\n/docs/review-checklist.md @example-approver\n/docs/spec.md @example-approver\n/schema/ @example-approver\n/docs/design/ @example-approver\ngo.mod @example-approver\n"'
    mut "$statements"
    judge
}

@test "factory-lens (shipped rules): a pull request of README.md or docs/<name>.md only is the target of the dark merge" {
    factory_lens README.md
    expect exact dark
    factory_lens docs/guide.md
    expect exact dark
    factory_lens README.md docs/guide.md docs/usage.md
    expect exact dark
}

@test "factory-lens (shipped rules): code and tests (a Go test lives beside the code) are not the target" {
    factory_lens internal/lens/lens.go
    expect has not_dark F1=ng G2=ok G4=ok
    factory_lens internal/lens/lens_test.go
    expect has not_dark F1=ng
    factory_lens README.md internal/lens/lens_test.go
    expect has not_dark F1=ng
    factory_lens main.go
    expect has not_dark F1=ng
    factory_lens docs/guide.txt
    expect has not_dark F1=ng
    factory_lens docs/sub/guide.md
    expect has not_dark F1=ng
}

@test "factory-lens (shipped rules): the paths of the decision are not the target, by the rules and by the code owner" {
    local path
    for path in docs/spec.md DOCS/Spec.md docs/review-checklist.md docs/design/adr-1.md schema/lens.json; do
        factory_lens "$path"
        expect has not_dark F1=ng
        # a change of a file of the decision beside a document stops the whole pull request
        factory_lens README.md "$path"
        expect has not_dark F1=ng
    done
    # the lines of the code owner and the denial of the rules say the same: each path has both
    for path in docs/spec.md docs/review-checklist.md docs/design/adr-1.md schema/lens.json; do
        factory_lens "$path"
        expect has not_dark F1=ng F1d=ng
    done
    # the names that steer an agent are denied beside the allowed directory
    factory_lens docs/CLAUDE.md
    expect has not_dark F1=ng
    factory_lens docs/AGENTS.md
    expect has not_dark F1=ng
}

@test "factory-lens (shipped rules): the traits are the ones that its main was read with" {
    factory_lens README.md
    expect exact dark
    grep -qxF '  factory-lens: {deploy_on_merge: false, required_checks_run_tests: true}' "$REPO/scripts/factory/dark-rules.yaml"
    # the same line with the tests said not to run, or a deploy said to follow, is refused
    sed -i '/^  demo: {/s/required_checks_run_tests: true/required_checks_run_tests: false/' "$RULES"
    commit_rules
    judge
    expect has not_dark G4=ng
    sed -i '/^  demo: {/s/required_checks_run_tests: false/required_checks_run_tests: true/; /^  demo: {/s/deploy_on_merge: false/deploy_on_merge: true/' "$RULES"
    commit_rules
    judge
    expect has not_dark G4=ng
}

# peak_sim <path>... — the shipped rules with the product peak-sim standing for the made-up 'demo', the CODEOWNERS lines
# of that product (the owners are made up) and a pull request that changes only these paths
# The answers asked here are those of the shipped rules while the dependency switch is off, so the copy is read with it off.
peak_sim() {
    local name statements='r[FILES]["body"] = []; r[TREE]["body"]["tree"] = [{"path": "x", "mode": "040000", "type": "tree"}]; b(PR)["changed_files"] = 0;'
    sed -e 's/^  peak-sim:/  demo:/' -e 's/shun2580-factory-reviewer\[bot\]/example-reviewer[bot]/' \
        -e 's/user_id: 364679995/user_id: 111/' -e 's/app_id: 6052903/app_id: 222/' -e 's/ci_app_id: 15368/ci_app_id: 333/' \
        -e 's/integration_id: 15368/integration_id: 333/' -e 's/integration_id: 6052903/integration_id: 222/' \
        -e 's/^  enabled: true /  enabled: false /' -e '/context: ci-attest/d' "$REPO/scripts/factory/dark-rules.yaml" > "$RULES"
    grep -Eq '^enabled: true( |$)' "$RULES"
    commit_rules
    reset_github
    for name in "$@"; do
        statements+=" add_file(\"$name\", \"modified\", 1, 0);"
    done
    statements+=' contract("    - docs/*.md\n", "    - docs/*.md\n    - README.md\n    - docs/**\n    - docker/**\n    - poc/**\n    - scripts/**\n    - .github/**\n    - newdir/**\n    - benchmarks/**\n    - fixtures/**\n");'
    statements+=' r[OWNERS]["text"] = "/.github/ @example-approver\n/docs/review-checklist.md @example-approver\n/scripts/ci/ @example-approver\n/docker/Dockerfile @example-approver\n/docker/compose.yaml @example-approver\n/poc/lab/compose/Dockerfile.fpm @example-approver\n/composer.json @example-approver\n"'
    mut "$statements"
    judge
}

@test "peak-sim (shipped rules): a README.md of a directory that no code owner line owns is the target of the dark merge" {
    local path
    for path in docker/README.md poc/lab/README.md poc/runtime/README.md fixtures/laravel-app/README.md benchmarks/real-apps/README.md \
                docs/research/lab-data/estimate/README.md docs/research/lab-data/diagnosis/backtest-5-item4/170k/README.md; do
        peak_sim "$path"
        expect exact dark
    done
    peak_sim docker/README.md README.md docs/guide.md
    expect exact dark
}

@test "peak-sim (shipped rules): a README.md under a code owner line, or in .github, is not the target" {
    # a directory of a code owner line: the rules do not list it, and the code owner stops it as well
    peak_sim scripts/ci/README.md
    expect has not_dark F1=ng F1d=ng
    peak_sim .github/workflows/README.md
    expect has not_dark F1=ng F1d=ng
    peak_sim .github/README.md
    expect has not_dark F1=ng F1d=ng
    # beside an allowed document the whole pull request stops
    peak_sim docker/README.md .github/workflows/README.md
    expect has not_dark F1=ng F1d=ng
    # a file that is not named README.md, or a README.md of a directory that the rules do not list, is not the target
    peak_sim docker/NOTES.md
    expect has not_dark F1=ng
    peak_sim docker/readme.md
    expect has not_dark F1=ng
    peak_sim newdir/README.md
    expect has not_dark F1=ng
    # a code owner line of a directory that the rules list still stops the pull request (the live CODEOWNERS is read, F1d)
    peak_sim docker/README.md
    expect exact dark
    mut 'r[OWNERS]["text"] += "/docker/ @example-approver\n"'
    judge
    expect has not_dark F1=ok F1d=ng
}

@test "peak-sim (shipped rules): what was the target before still is, and the denied paths still are not" {
    local path
    for path in README.md docs/guide.md docs/output-schema.md tests/Unit/a.php tests/fixtures/deep/a.json; do
        peak_sim "$path"
        expect exact dark
    done
    peak_sim README.md docs/guide.md tests/Unit/a.php
    expect exact dark
    for path in docs/spec.md docs/simulator-spec.md docs/decisions.md docs/review-checklist.md docs/CLAUDE.md docs/AGENTS.md docker/CLAUDE.md \
                docs/sub/guide.md docs/research/lab-data/estimate/data.md src/a.php docker/Dockerfile; do
        peak_sim "$path"
        expect has not_dark F1=ng
    done
    # a dependency file is one by its name, so F1 lets it through: what keeps it from the dark merge is the
    # switch of the dependency updates, the missing standing approval and, where one is named, the code owner
    for path in composer.json composer.lock fixtures/laravel-app/composer.lock; do
        peak_sim "$path"
        expect_deps has not_dark G1=ng C1=ng F1=ok
    done
    peak_sim composer.json
    expect_deps has not_dark F1d=ng
    # factory-lens is not widened: the decision of 2026-12-14 names README.md at the top and docs/<name>.md only
    factory_lens docker/README.md
    expect has not_dark F1=ng
    factory_lens poc/lab/README.md
    expect has not_dark F1=ng
}

@test "peak-sim (shipped rules): no README.md of the allow list has a code owner line of the live CODEOWNERS of 2026-12-17" {
    # the CODEOWNERS of peak-sim read at main 418741ed (blob b2dbec47), the owners made up
    local owners='/.github/ x
/docs/review-checklist.md x
/composer.json x
/composer.lock x
/fixtures/laravel-app/composer.json x
/fixtures/laravel-app/composer.lock x
/fixtures/laravel-app/package.json x
/fixtures/laravel-app/package-lock.json x
/scripts/ci/ x
/scripts/ci/expected-diff/ x
/docker/Dockerfile x
/docker/compose.yaml x
/poc/lab/compose/Dockerfile.fpm x
/poc/lab/compose/lab.compose.yaml x
/poc/runtime/compose/Dockerfile.measure x
/poc/runtime/compose/measure.compose.yaml x
/poc/runtime/compose/measure.compose.cap.yaml x
/poc/runtime/compose/measure.leaky.compose.yaml x
/.gitignore x
/fixtures/laravel-app/.gitignore x
/fixtures/laravel-app/.env.example x
/fixtures/laravel-app/.npmrc x
/poc/runtime/src/Capture/SecretBindings.php x
/poc/runtime/src/Route/RequestCredentials.php x
'
    run python3 -I - "$REPO" "$owners" <<'PYEOF'
import importlib.machinery, importlib.util, sys, yaml
repo, owners = sys.argv[1], sys.argv[2]
loader = importlib.machinery.SourceFileLoader("dj", repo + "/scripts/factory/dark-judge")
spec = importlib.util.spec_from_loader("dj", loader)
dj = importlib.util.module_from_spec(spec)
loader.exec_module(dj)
patterns = dj.codeowners_patterns(owners)
rules = yaml.safe_load(open(repo + "/scripts/factory/dark-rules.yaml"))
paths = [e["path"] for e in rules["products"]["peak-sim"]["allow"] if "path" in e]
readmes = [p for p in paths if p.endswith("/README.md")]
owned = [p for p in readmes if any(dj.codeowners_hit(p, q) for q in patterns)]
print("README paths:", len(readmes), "owned:", owned)
assert len(readmes) == len(set(readmes)) and len(readmes) > 50
assert all(p.split("/")[-1] == "README.md" for p in readmes)
assert not owned and ".github/workflows/README.md" not in readmes
PYEOF
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "F1b: only added or modified plain files" {
    breaks ng F1b 'b(FILES)[0]["status"] = "renamed"'
    breaks ng F1b 'b(FILES)[0]["status"] = "removed"'
    breaks ng F1b 'b(FILES)[0]["status"] = "copied"'
    breaks ng F1b 'b(TREE)["tree"][1]["mode"] = "100755"'
    breaks ng F1b 'b(TREE)["tree"][1]["mode"] = "120000"'
    breaks ng F1b 'b(TREE)["tree"][1] = {"path": "tests/Unit/NewTest.php", "mode": "160000", "type": "commit"}'
    breaks unreadable F1b 'b(TREE)["truncated"] = True'
    breaks unreadable F1b 'b(TREE)["tree"].pop(1)'
    breaks unreadable F1b 'b(COMMIT)["sha"] = "3" * 40'
    breaks unreadable F1b 'r[TREE] = {"exit": 1}'
}

@test "F1c: an existing test file loses no line" {
    breaks ng F1c 'b(FILES)[1]["deletions"] = 1'
    breaks unreadable F1c 'b(FILES)[1]["additions"] = 0'
    breaks unreadable F1c 'del b(FILES)[1]["deletions"]'
}

@test "F1d: a path with a code owner is ng" {
    breaks ng F1d 'r[OWNERS]["text"] = "/docs/ @a\n"'
    breaks ng F1d 'r[OWNERS]["text"] = "*.md @a\n"'
    breaks ng F1d 'r[OWNERS]["text"] = "Unit @a\n"'
    breaks ng F1d 'r[OWNERS]["text"] = "/tests/* @a\n"'
    breaks ng F1d 'r[OWNERS]["text"] = "tests/Unit @a\n"'
    breaks ng F1d 'r[OWNERS]["text"] = "Unit/ @a\n"'
    breaks ng F1d 'r[OWNERS]["text"] = "/docs/usage.md\n"'
    breaks ng F1d 'r[OWNERS]["text"] = "* @a\n/docs/ \n"'
}

@test "F1d: patterns that do not reach the changed paths are ok" {
    reset_github
    mut 'r[OWNERS]["text"] = "/test @a\nusage.md/ @a\n/Unit @a\ndocs/usage @a\n/src/*.md @a\r\n"'
    judge
    expect exact dark
}

@test "F1d: an unknown way of writing, or no CODEOWNERS, is unreadable" {
    breaks unreadable F1d 'r[OWNERS]["text"] = "/src/**/x @a\n"'
    breaks unreadable F1d 'r[OWNERS]["text"] = "!/src @a\n"'
    breaks unreadable F1d 'r[OWNERS]["text"] = "/src/[ab] @a\n"'
    breaks unreadable F1d 'r[OWNERS]["text"] = "/src/a\\ b @a\n"'
    breaks unreadable F1d 'r[OWNERS]["text"] = "/src//a @a\n"'
    breaks unreadable F1d 'r[OWNERS] = {"exit": 1}'
    breaks unreadable F1d 'r[OWNERS] = {"body": {"type": "dir"}}'
    breaks unreadable F1d 'r[OWNERS] = {"body": {"type": "file", "encoding": "base64", "content": "@@@"}}'
}

@test "F1d: a CODEOWNERS that the contents answer does not carry, or that is not a file, is unreadable" {
    breaks unreadable F1d 'r[OWNERS] = {"body": {"type": "file", "encoding": "none", "content": ""}}'
    breaks unreadable F1d 'r[OWNERS] = {"body": {"type": "symlink", "encoding": "base64", "content": ""}}'
}

@test "F1e: the changed paths are inside the scope of the contract" {
    breaks ng F1e 'contract("    - docs/*.md\n", "")'
    breaks ng F1e 'contract("- src/**", "- tests/Unit/Old*")'
    breaks ng F1e 'contract("- src/**", "- \"**/NewTest.php\"")'
    breaks ng F1e 'contract("- tests/**", "- tests/*")'
    breaks ng F1e 'contract("- docs/*.md", "- docs/usage.md/**")'
    breaks unreadable F1e 'contract("- src/**", "- src/?")'
    breaks unreadable F1e 'contract("- src/**", "- src**")'
    breaks unreadable F1e 'contract("- src/**", "- /src/**")'
    breaks unreadable F1e 'contract("- src/**", "- src/")'
    breaks unreadable F1e 'contract("  deny:\n    - src/**\n", "")'
    breaks unreadable F1e 'contract("  allow:\n    - tests/**\n    - docs/*.md\n", "  allow: []\n")'
    reset_github
    mut 'contract("  deny:\n    - src/**\n", "  deny: []\n"); contract("- tests/**", "- \"**/Unit/*.php\"")'
    judge
    expect exact dark
}

# -------------------------------------------------------------- base and checks

@test "F2: the head must not be behind" {
    breaks ng F2 'b(COMPARE)["behind_by"] = 1'
    breaks unreadable F2 'del b(COMPARE)["behind_by"]'
    breaks unreadable F2 'b(COMPARE)["behind_by"] = False'
    breaks unreadable F2 'r[COMPARE] = {"exit": 1}'
}

@test "S1: every check run succeeded, and ci and security come from the CI app" {
    breaks ng S1 'b(RUNS)["check_runs"][0]["conclusion"] = "failure"'
    breaks ng S1 'b(RUNS)["check_runs"][0]["conclusion"] = "skipped"'
    breaks ng S1 'b(RUNS)["check_runs"][0]["conclusion"] = "neutral"'
    breaks ng S1 'b(RUNS)["check_runs"][0].update(status="in_progress", conclusion=None)'
    breaks ng S1 'b(RUNS)["check_runs"].append({"name": "ci", "status": "completed", "conclusion": "failure", "app": {"id": 9}}); b(RUNS)["total_count"] = 4'
    breaks ng S1 'b(RUNS)["check_runs"].pop(1); b(RUNS)["total_count"] = 2'
    breaks ng S1 'b(RUNS)["check_runs"][0]["app"]["id"] = 9'
    breaks ng S1 'b(RUNS).update(total_count=0, check_runs=[])'
    breaks unreadable S1 'b(RUNS)["total_count"] = 4'
    breaks unreadable S1 'r[RUNS]["endless"] = True'
    breaks unreadable S1 'r[RUNS] = {"exit": 1}'
}

# --------------------------------------------------- S2, the attestation of the CI

@test "S2: dark with the attestation success of the reviewer on the head, read from the one status list" {
    judge
    expect exact dark
    [ "$(grep -c "commits/$HEAD_SHA/statuses" "$ROOT/fake/calls.log")" -eq 1 ]
    # the attestation is only read: the runs are not matched again and nothing is asked for
    run ! grep -qE 'actions/|attest' "$ROOT/fake/calls.log"
    # more successes of the reviewer and statuses of other contexts change nothing
    reset_github
    mut 'b(STATUSES).append(dict(b(STATUSES)[1], id=52, created_at="2026-01-01T00:03:00Z")); b(STATUSES).append({"id": 60, "context": "other", "state": "failure"})'
    judge
    expect exact dark
    # on a later page as well
    reset_github
    mut 'r[STATUSES.replace("&page=1", "&page=2")] = {"body": [b(STATUSES).pop(1)]}; r[STATUSES]["next"] = True'
    judge
    expect exact dark
    grep -q "commits/$HEAD_SHA/statuses?per_page=100&page=2" "$ROOT/fake/calls.log"
}

@test "S2: a head without an attestation is ng, and nothing else is" {
    mut 'b(STATUSES).pop(1)'
    judge
    expect exact not_dark S2=ng
    [[ "$output" == *'"note":"the head has no CI attestation"'* ]]
    [ "$(value reviewed_sha)" = "\"$HEAD_SHA\"" ]
}

@test "S2: another context is not the attestation" {
    breaks ng S2 'b(STATUSES)[1]["context"] = "ci-attested"'
    breaks ng S2 'b(STATUSES)[1]["context"] = "ci/attest"'
    breaks ng S2 'b(STATUSES)[1]["context"] = "ci"'
    breaks ng S2 'b(STATUSES)[1]["context"] = "ci-attest "'
    breaks ng S2 'b(STATUSES)[1]["context"] = "CI-Attest"'
}

@test "S2: an attestation of another commit does not count for the head" {
    older='old = "5" * 40; b(PR)["commits"] = 2; b(COMMITS).insert(0, {"sha": old, "commit": {"message": "test: first"}}); moved = b(STATUSES).pop(1); moved["url"] = moved["url"].replace(H, old); r[P + "commits/" + old + "/statuses?" + page] = {"body": [moved]}'
    breaks ng S2 "$older"
    # listed under the head but naming another commit or another repository
    breaks unreadable S2 'b(STATUSES)[1]["url"] = b(STATUSES)[1]["url"].replace(H, "5" * 40)'
    breaks unreadable S2 'b(STATUSES)[1]["url"] = b(STATUSES)[1]["url"].replace("demo-app", "other-app")'
    breaks unreadable S2 'b(STATUSES)[1]["url"] += "/x"'
}

@test "S2: an attestation that the reviewer did not write is ng, even beside one that it wrote" {
    breaks ng S2 'b(STATUSES)[1]["creator"]["login"] = "example-bot[bot]"'
    breaks ng S2 'b(STATUSES)[1]["creator"]["id"] = 112'
    breaks ng S2 'b(STATUSES)[1]["creator"]["type"] = "User"'
    breaks ng S2 'b(STATUSES)[1]["creator"] = {"login": "example-bot[bot]", "id": 10, "type": "Bot"}'
    other='extra = copy.deepcopy(b(STATUSES)[1]); extra["id"] = 52; extra["creator"] = {"login": "example-bot[bot]", "id": 10, "type": "Bot"}'
    breaks ng S2 "$other; b(STATUSES).append(extra)"
    breaks ng S2 "$other; extra['context'] = 'CI-ATTEST'; b(STATUSES).insert(0, extra); b(STATUSES).insert(0, b(STATUSES).pop(1))"
    breaks ng S2 "$other; r[STATUSES.replace('&page=1', '&page=2')] = {'body': [extra]}; r[STATUSES]['next'] = True"
}

@test "S2: a state other than success is ng, also before or after a success" {
    breaks ng S2 'b(STATUSES)[1]["state"] = "failure"'
    breaks ng S2 'b(STATUSES)[1]["state"] = "pending"'
    breaks ng S2 'b(STATUSES)[1]["state"] = "error"'
    breaks ng S2 'b(STATUSES)[1]["state"] = "Success"'
    breaks ng S2 'b(STATUSES).append(dict(b(STATUSES)[1], id=52, state="failure", created_at="2026-01-01T00:03:00Z"))'
    breaks ng S2 'b(STATUSES).append(dict(b(STATUSES)[1], id=50, state="failure", created_at="2026-01-01T00:02:10Z"))'
}

@test "S2: an attestation that cannot be read is unreadable" {
    breaks unreadable S2,S3,S4 'r[STATUSES] = {"exit": 1}'
    breaks unreadable S2,S3 'r[STATUSES]["status"] = "403 Forbidden"'
    breaks unreadable S2,S3 'r[STATUSES] = {"raw": "oops"}'
    breaks unreadable S2,S3 'r[STATUSES]["body"] = {"message": "x"}'
    breaks unreadable S2,S3 'r[STATUSES]["next"] = True'
    breaks unreadable S2,S3 'r[STATUSES]["endless"] = True'
    breaks unreadable S2,S3 'del b(STATUSES)[1]["context"]'
    breaks unreadable S2 'del b(STATUSES)[1]["url"]'
    breaks unreadable S2 'b(STATUSES)[1]["url"] = None'
    breaks unreadable S2 'del b(STATUSES)[1]["state"]'
    breaks unreadable S2 'del b(STATUSES)[1]["creator"]'
    breaks unreadable S2 'b(STATUSES)[1]["creator"] = None'
    breaks unreadable S2 'del b(STATUSES)[1]["creator"]["id"]'
    breaks unreadable S2 'b(STATUSES)[1]["creator"]["id"] = "111"'
    reset_github
    mut 'del b(STATUSES)[1]["state"]'
    judge
    expect exact unreadable S2=unreadable
}

@test "S3: the review status of the head" {
    breaks ng S3,S4 'r[STATUSES]["body"] = []'
    breaks ng S3 'b(STATUSES).append(dict(b(STATUSES)[0], id=40, state="failure", created_at="2026-01-01T00:01:00Z"))'
    breaks ng S3 'b(STATUSES).append(dict(b(STATUSES)[0], id=40, context="AI-Review", state="pending"))'
    breaks ng S3 'b(STATUSES)[0]["description"] = "AI review: pass "'
    breaks ng S3 'b(STATUSES).append(dict(b(STATUSES)[0], id=42, description="other"))'
    breaks ng S3 'b(STATUSES)[0]["creator"]["login"] = "example-bot[bot]"'
    breaks ng S3 'b(STATUSES)[0]["creator"]["id"] = 112'
    breaks ng S3 'b(STATUSES)[0]["creator"]["type"] = "User"'
    [ "$(value reviewed_sha)" = null ]
    breaks unreadable S3,S4 'r[STATUSES] = {"exit": 1}'
    breaks unreadable S3 'del b(STATUSES)[0]["creator"]'
}

@test "S4: nothing moved while judging" {
    breaks ng S4 'first = r[PR]; second = copy.deepcopy(first); second["body"]["head"]["sha"] = "4" * 40; r[PR] = {"sequence": [first, second]}'
    [ "$(value head_sha)" = "\"$HEAD_SHA\"" ]
    breaks ng S4 'first = r[PR]; second = copy.deepcopy(first); second["body"]["state"] = "closed"; r[PR] = {"sequence": [first, second]}'
    breaks ng S4 'first = r[PR]; second = copy.deepcopy(first); second["body"]["base"]["ref"] = "other"; r[PR] = {"sequence": [first, second]}'
    breaks unreadable S4 'r[PR] = {"sequence": [r[PR], {"exit": 1}]}'
}

@test "S5: force pushes and repeated failed reviews" {
    breaks ng S5 'b(PR_EVENTS).append({"id": 2, "event": "head_ref_force_pushed"})'
    older='old = "5" * 40; b(PR)["commits"] = 2; b(COMMITS).insert(0, {"sha": old, "commit": {"message": "test: first"}}); bad = {"context": "ai-review", "state": "failure"}'
    breaks ng S5 "$older; r[P + 'commits/' + old + '/statuses?' + page] = {'body': [bad, bad, bad]}"
    breaks unreadable S5 'b(PR)["commits"] = 2'
    breaks unreadable S5 'b(PR)["commits"] = 251'
    breaks unreadable S5 'b(COMMITS)[0]["sha"] = "5" * 40'
    breaks unreadable S5 "$older"
    reset_github
    mut "$older; r[P + 'commits/' + old + '/statuses?' + page] = {'body': [bad, bad]}"
    judge
    expect exact dark
}

@test "S6: the mergeable state" {
    breaks ng S6 'b(PR)["mergeable_state"] = "blocked"'
    breaks ng S6 'b(PR)["mergeable_state"] = "behind"'
    breaks unreadable S6 'del b(PR)["mergeable_state"]'
}

@test "S6: unknown is read again, and stays unreadable when it does not settle" {
    reset_github
    mut 'unknown = copy.deepcopy(r[PR]); unknown["body"]["mergeable_state"] = "unknown"; r[PR] = {"sequence": [unknown, r[PR]]}'
    judge
    expect exact dark
    reset_github
    mut 'b(PR)["mergeable_state"] = "unknown"'
    started=$SECONDS
    judge
    expect has unreadable S6=unreadable
    [ $((SECONDS - started)) -ge 14 ]
    # the first read, three more, and the last one of S4
    [ "$(grep -c '"repos/example-owner/demo-app/pulls/5"\]' "$ROOT/fake/calls.log")" -eq 5 ]
}

@test "C5: a contract with an after_merge field is never dark, whatever the field holds" {
    local value
    for value in '\n  - the check run on the merge commit of main' ' []' '' ' not-a-list' ' {a: 1}' ' false'; do
        echo "--- after_merge:$value"
        reset_github
        mut "contract('class_hint: dark', 'class_hint: dark\nafter_merge:$value')"
        judge
        expect exact not_dark C5=ng
    done
    [[ "$output" == *"the contract has an after_merge list: a person reads it after the merge"* ]]
}

@test "C5: a contract without the field is judged as before, and one that cannot be read is no pass" {
    judge
    expect exact dark
    # only the key itself counts, not a word that contains it or a text that names it
    reset_github
    mut 'contract("class_hint: dark", "class_hint: dark\nafter_merge_note: x\nnote: after_merge")'
    judge
    expect exact dark
    breaks unreadable C5 'contract("class_hint: dark", "class_hint: dark\nafter_merge: [a]\nafter_merge: [b]")'
    breaks unreadable C5 'r[ISSUE] = {"exit": 1}'
    breaks ng C5 'contract("```yaml", "```text")'
}

# ----------------------------------------------------------------------- unknown fields

@test "C2: a field of the contract that the tool does not know, such as fixes_pr, stops nothing" {
    local text
    for text in 'contract("class_hint: dark", "class_hint: dark\nfixes_pr: [12]")' \
                'contract("class_hint: dark", "class_hint: dark\nfixes_pr: []")' \
                'contract("id: ctr_7", "id: ctr_7\nfixes_pr: [3, 4]")' \
                'contract("class_hint: dark", "class_hint: dark\nfixes_pr: not-a-list\nother: {a: 1, b: [2]}")'; do
        echo "--- $text"
        reset_github
        mut "$text"
        judge
        expect exact dark
        [ "$(value result)" = '"dark"' ]
    done
    # a known field written twice, or a duplicate of the new one, is still refused
    breaks unreadable C2,C3,F1e 'contract("class_hint: dark", "class_hint: dark\nfixes_pr: [1]\nfixes_pr: [2]")'
}

# --------------------------------------------------------------------- categories

# rules_edit <python statements on the dict d> — change the committed rules
rules_edit() {
    python3 - "$RULES" "$1" <<'EOF'
import sys, yaml
path = sys.argv[1]
d = yaml.safe_load(open(path))
exec(sys.argv[2])
with open(path, "w") as handle:
    yaml.safe_dump(d, handle, sort_keys=False)
EOF
    commit_rules
}

@test "rules: the categories are checked for their shape, and a rules file with a broken one is unreadable" {
    local name code
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        echo "--- $name"
        write_rules candidate
        commit_rules
        reset_github
        rules_edit "$code"
        judge
        expect has not_ok G1=unreadable G2=unreadable
        [ "$(value result)" != '"dark"' ]
    done <<'EOF'
no categories key|del d["categories"]
categories a mapping|d["categories"] = {}
categories text|d["categories"] = "x"
categories null|d["categories"] = None
a category that is a text|d["categories"][0] = "tests_only"
a category with another key|d["categories"][0]["extra"] = 1
a category without a name|del d["categories"][0]["name"]
a category without dark|del d["categories"][0]["dark"]
a category without kinds|del d["categories"][0]["kinds"]
a name twice|d["categories"][1]["name"] = "tests_only"
a name that is the mark outside_categories|d["categories"][1]["name"] = "outside_categories"
a name that is the mark product_not_in_rules|d["categories"][1]["name"] = "product_not_in_rules"
a name with a capital|d["categories"][1]["name"] = "Docs_only"
a name empty|d["categories"][1]["name"] = ""
a name not a text|d["categories"][1]["name"] = 5
dark as text|d["categories"][1]["dark"] = "true"
dark null|d["categories"][1]["dark"] = None
kinds empty|d["categories"][1]["kinds"] = []
kinds not a list|d["categories"][1]["kinds"] = "doc"
kinds with a kind twice|d["categories"][2]["kinds"] = ["test", "test"]
kinds with a kind that nothing gives|d["categories"][1]["kinds"] = ["styles"]
kinds with a capital|d["categories"][3]["kinds"] = ["Config"]
a used category with a candidate kind|d["categories"][3]["dark"] = True
two categories with the same kinds|d["categories"][1]["kinds"] = ["test"]
two categories with the same kinds in another order|d["categories"].append(dict(name="again", dark=False, kinds=["doc", "test"]))
candidate_paths a mapping|d["products"]["demo"]["candidate_paths"] = {}
candidate_paths empty|d["products"]["demo"]["candidate_paths"] = []
a candidate path of the kind test|d["products"]["demo"]["candidate_paths"][0]["kind"] = "test"
a candidate path of the kind doc|d["products"]["demo"]["candidate_paths"][0]["kind"] = "doc"
a candidate path of a kind with a capital|d["products"]["demo"]["candidate_paths"][0]["kind"] = "Config"
a candidate path without a kind|del d["products"]["demo"]["candidate_paths"][0]["kind"]
a candidate path with another key|d["products"]["demo"]["candidate_paths"][0]["more"] = 1
a candidate path with a dot in an extension|d["products"]["demo"]["candidate_paths"][0]["extensions"] = [".yml"]
a candidate path with no extension|d["products"]["demo"]["candidate_paths"][0]["extensions"] = []
a candidate path with recursive as text|d["products"]["demo"]["candidate_paths"][0]["recursive"] = "true"
a candidate path with a directory ending in a slash|d["products"]["demo"]["candidate_paths"][0]["dir"] = "config/"
a candidate path with an absolute directory|d["products"]["demo"]["candidate_paths"][0]["dir"] = "/config"
a product with another key|d["products"]["demo"]["other"] = []
EOF
}

# verdict — the checks and the result of the last judging, without the time and the rules commit
verdict() {
    python3 -c '
import json, sys
out = json.loads(sys.argv[1])
print(json.dumps([out["result"], out["dark"], out["issue"], out["head_sha"], [[c["id"], c["result"], c["note"]] for c in out["checks"]]]))' "$output"
}

@test "range: the categories, the candidates and the candidate paths change nothing that is judged" {
    local scenario variant first
    # each scenario is the same pull request judged under four rules files
    for scenario in \
        'pass' \
        'add_file("config/app.yml")' \
        'add_file("tests/Unit/Another.php"); add_file("config/app.json")' \
        'r[FILES]["body"] = [{"filename": "config/app.yml", "status": "added", "additions": 1, "deletions": 0}]; r[TREE]["body"]["tree"] = [{"path": "config/app.yml", "mode": "100644", "type": "blob"}]; b(PR)["changed_files"] = 1' \
        'add_file("docs/spec.md")' \
        'add_file("src/App.php")'; do
        first=""
        for variant in plain candidate empty flipped; do
            write_rules "$variant"
            commit_rules
            reset_github
            mut "$scenario"
            judge
            [ -n "$first" ] || { first="$(verdict)"; echo "--- $scenario: $first"; continue; }
            [ "$(verdict)" = "$first" ] || { echo "the rules '$variant' changed the verdict of: $scenario"; echo "was:  $first"; echo "now:  $(verdict)"; return 1; }
        done
    done
}

@test "range: a pull request that fits only a candidate category is not dark, and one of the used categories stays dark" {
    write_rules candidate
    commit_rules
    reset_github
    mut 'add_file("config/app.yml")'
    judge
    expect has not_dark F1=ng
    [ "$(value result)" = '"not_dark"' ]
    reset_github
    mut 'r[FILES]["body"] = [{"filename": "config/app.yml", "status": "added", "additions": 1, "deletions": 0}]; r[TREE]["body"]["tree"] = [{"path": "config/app.yml", "mode": "100644", "type": "blob"}]; b(PR)["changed_files"] = 1'
    judge
    expect has not_dark F1=ng
    reset_github
    judge
    expect exact dark
}

# ----------------------------------------------------------------------- ledger

# ledger <count> <days ago> [project] [first pr] — write that many merges
ledger() {
    python3 - "$LEDGER" "$@" <<'EOF'
import datetime, sys
path, count, days = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
project = sys.argv[4] if len(sys.argv) > 4 else "other"
first = int(sys.argv[5]) if len(sys.argv) > 5 else 100
jst = datetime.timezone(datetime.timedelta(hours=9))
day = datetime.datetime.now(jst).date() - datetime.timedelta(days=days)
noon = datetime.datetime.combine(day, datetime.time(12), jst).astimezone(datetime.timezone.utc)
lines = ["version: 1", "entries:"]
for n in range(1, count + 1):
    lines += ["- n: %d" % n, "  project: %s" % project, "  pr: %d" % (first + n - 1), "  issue: 1",
              "  head_sha: '%s'" % ("a" * 40), "  merge_sha: '%040x'" % n,
              "  merged_at: '%s'" % noon.strftime("%Y-%m-%dT%H:%M:%SZ"),
              "  judged_at: '2026-01-01T09:00:00+09:00'", "  rules_commit: '%s'" % ("b" * 40),
              "  sample: %s" % ("'yes'" if n == 1 else "pending"), "  reported: null",
              "  result: %s" % ("unread" if n == 1 else "null"), "  result_basis: null"]
with open(path, "w") as handle:
    handle.write("\n".join(lines) + "\n")
EOF
}

@test "L1: the daily limit counts the merges of today of all products" {
    ledger 5 0
    judge
    expect exact not_dark L1=ng
    ledger 4 0
    judge
    expect exact dark
    ledger 5 1
    judge
    expect exact dark
}

@test "L1: a pull request already in the ledger is ng, and a limit of 0 is ng" {
    ledger 1 3 demo 5
    judge
    expect exact not_dark L1=ng
    ledger 1 3 other 5
    judge
    expect exact dark
    sed -i 's/^daily_merge_limit: 5/daily_merge_limit: 0/' "$RULES"
    commit_rules
    judge
    expect exact not_dark L1=ng
}

# adopted <ledger arguments> — the same entries, recorded after the fact
adopted() {
    ledger "$@"
    sed -i -e 's/^  judged_at: .*/  judged_at: null/' \
        -e "s/^  rules_commit: .*/  rules_commit: null\n  adopted: true\n  adopted_at: '2026-01-02T09:00:00+09:00'/" "$LEDGER"
}

@test "L1: an entry adopted after the fact is read and counted; any other form of it is unreadable" {
    adopted 1 3 other 5
    judge
    expect exact dark
    adopted 1 3 demo 5
    judge
    expect exact not_dark L1=ng
    adopted 5 0
    judge
    expect exact not_dark L1=ng
    local name code
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        adopted 1 3
        sed -i "$code" "$LEDGER"
        ledger_refused "$name"
    done <<'EOF'
adopted false|s/^  adopted: true/  adopted: false/
adopted text|s/^  adopted: true/  adopted: 'true'/
adopted with judged_at|s/^  judged_at: null/  judged_at: '2026-01-01T09:00:00+09:00'/
adopted with rules_commit|s/^  rules_commit: null/  rules_commit: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'/
adopted_at null|s/^  adopted_at: .*/  adopted_at: null/
adopted_at without offset|s/^  adopted_at: .*/  adopted_at: '2026-01-02T09:00:00'/
adopted without adopted_at|/^  adopted_at:/d
adopted_at without adopted|/^  adopted: true/d
EOF
    ledger 1 3; sed -i 's/^  judged_at: .*/  judged_at: null/' "$LEDGER"; ledger_refused "judged_at null, not adopted"
    ledger 1 3; sed -i 's/^  rules_commit: .*/  rules_commit: null/' "$LEDGER"; ledger_refused "rules_commit null, not adopted"
}

# ledger_versions <word>... — rewrite the ledger just written, one word per entry:
# "old" leaves the entry as it is, a category name makes it an entry of record version 2
ledger_versions() {
    python3 - "$LEDGER" "$@" <<'EOF'
import sys, yaml
path, words = sys.argv[1], sys.argv[2:]
document = yaml.safe_load(open(path))
for entry, word in zip(document["entries"], words):
    if word != "old":
        entry["record_version"] = 2
        entry["category"] = word
        entry["category_rules_commit"] = "c" * 40
with open(path, "w") as handle:
    yaml.safe_dump(document, handle, sort_keys=False)
EOF
}

@test "L1: entries of record version 2 are read and counted, old and new ones may be mixed, and an old entry stays as it is" {
    local words
    for words in "old old old" "old old tests_only" "old docs_only tests_and_docs" "tests_only docs_only tests_and_docs" \
                 "docs_only docs_only docs_only" "old a_category_the_rules_never_had old"; do
        ledger 3 3 other 5
        # shellcheck disable=SC2086
        ledger_versions $words
        echo "--- $words"
        judge
        if [ "$words" = "old a_category_the_rules_never_had old" ]; then
            # an old entry after a version 2 one
            expect exact unreadable L1=unreadable
        else
            expect exact dark
        fi
    done
    # the name is history: a name the rules do not have now is read as long as it has the form
    ledger 2 3 other 5
    ledger_versions old a_category_the_rules_never_had
    judge
    expect exact dark
    ledger 5 0
    ledger_versions old old tests_only docs_only tests_and_docs
    judge
    expect exact not_dark L1=ng
    ledger 1 3 demo 5
    ledger_versions tests_only
    judge
    expect exact not_dark L1=ng
    adopted 1 3 other 5
    ledger_versions tests_only
    judge
    expect exact dark
}

@test "L1: a version 2 entry without a category of the right form, a commit, or the right version, or an old entry after it, is unreadable" {
    local name code
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        ledger 3 3
        python3 - "$LEDGER" "$code" <<'EOF'
import sys, yaml
path, code = sys.argv[1], sys.argv[2]
e = yaml.safe_load(open(path))["entries"]
V = dict(record_version=2, category="tests_only", category_rules_commit="c" * 40)
document = {"version": 1, "entries": e}
exec(code)
with open(path, "w") as handle:
    yaml.safe_dump(document, handle, sort_keys=False)
EOF
        ledger_refused "$name"
    done <<'EOF'
record_version only|e[1]["record_version"] = 2
record_version and category without a commit|e[1].update(record_version=2, category="tests_only")
category and commit without record_version|e[1].update(category="tests_only", category_rules_commit="c" * 40)
the commit only|e[1]["category_rules_commit"] = "c" * 40
category null|e[1].update(V, category=None)
category empty|e[1].update(V, category="")
category with a capital|e[1].update(V, category="Tests_only")
category with a hyphen|e[1].update(V, category="tests-only")
category starting with a digit|e[1].update(V, category="1tests")
category with a space|e[1].update(V, category="tests only")
category a list|e[1].update(V, category=["tests_only"])
the mark outside_categories|e[1].update(V, category="outside_categories")
the mark product_not_in_rules|e[1].update(V, category="product_not_in_rules")
commit null|e[1].update(V, category_rules_commit=None)
commit short|e[1].update(V, category_rules_commit="c" * 39)
commit upper case|e[1].update(V, category_rules_commit="C" * 40)
commit a number|e[1].update(V, category_rules_commit=12345)
record_version 1|e[1].update(V, record_version=1)
record_version 3|e[1].update(V, record_version=3)
record_version true|e[1].update(V, record_version=True)
record_version text|e[1].update(V, record_version="2")
record_version null|e[1].update(V, record_version=None)
an old entry after a version 2 one|e[1].update(V)
the last entry of version 2 without a commit|e[2].update(record_version=2, category="tests_only")
EOF
}

# ledger_refused <label>
ledger_refused() {
    echo "--- ledger refused: $1"
    judge
    expect exact unreadable L1=unreadable
}

@test "L1: a missing or broken ledger is unreadable" {
    mv "$LEDGER" "$LEDGER.away"
    ledger_refused "missing"
    [ ! -e "$LEDGER" ]
    printf 'version: 1\nentries: []\nentries: []\n' > "$LEDGER"; ledger_refused "duplicate key"
    printf 'version: 1\nentries: []\nextra: yes\n' > "$LEDGER"; ledger_refused "yes"
    printf 'version: &v 1\nentries: []\n' > "$LEDGER"; ledger_refused "anchor"
    printf 'version: 1\n<<: {entries: []}\n' > "$LEDGER"; ledger_refused "merge key"
    printf 'version: 1\nentries: []\n---\nversion: 1\n' > "$LEDGER"; ledger_refused "second document"
    ledger 2 3; sed -i 's/^- n: 2/- n: 3/' "$LEDGER"; ledger_refused "gap in the numbers"
    ledger 2 3; sed -i 's/^  pr: 101/  pr: 100/' "$LEDGER"; ledger_refused "same pull request twice"
    ledger 1 3; sed -i 's/^  result: unread/  result: null/' "$LEDGER"; ledger_refused "sampled without result"
    ledger 1 3; sed -i 's/^  result: unread/  result: ok/' "$LEDGER"; ledger_refused "ok without basis"
    ledger 1 3; sed -i "s/^  sample: 'yes'/  sample: yes/" "$LEDGER"; ledger_refused "bare yes"
    ledger 1 3; sed -i '/^  reported:/d' "$LEDGER"; ledger_refused "missing field"
    ledger 1 3; sed -i "s/^  merged_at: .*/  merged_at: '2026-01-01T00:00:00'/" "$LEDGER"; ledger_refused "time without offset"
}

# ------------------------------------------------------------------- bad answers

@test "a gh-factory that always fails: every GitHub condition is unreadable" {
    printf '#!/bin/sh\nexit 1\n' > "$ROOT/scripts/factory/gh-factory"
    judge
    expect exact unreadable G3=unreadable P1=unreadable P2=unreadable P3=unreadable C1=unreadable \
        C2=unreadable C3=unreadable C4=unreadable C5=unreadable N1=unreadable F1=unreadable F1b=unreadable \
        F1c=unreadable F1d=unreadable F1e=unreadable F2=unreadable S1=unreadable S2=unreadable S3=unreadable \
        S4=unreadable S5=unreadable S6=unreadable
    [ "$(value head_sha)" = null ]
    [ "$(value issue)" = null ]
    [ "$(value base_ref)" = null ]
}

@test "a missing gh-factory is unreadable, not a crash" {
    mv "$ROOT/scripts/factory/gh-factory" "$BASE/gh-factory.away"
    judge
    expect has unreadable P1=unreadable S1=unreadable
}

@test "answers that are not a clean 200 JSON are unreadable" {
    breaks unreadable P1,S1 'r[PR] = {"raw": "oops"}'
    breaks unreadable P1 'r[PR] = {"raw": "{\"number\": 5, \"number\": 5}"}'
    breaks unreadable P1 'r[PR] = {"raw": "{\"number\": NaN}"}'
    breaks unreadable P1 'r[PR]["status"] = "404 Not Found"'
    breaks unreadable P1 'r[PR]["body"]["number"] = 6'
    breaks unreadable P1 'r[PR]["next"] = True'
    breaks unreadable P1 'r[PR]["body"] = []'
}

@test "an unexpected failure inside the judge still prints one line and exits 1" {
    mut 'b(PR)["labels"] = [{"name": "x"}]; b(EVENTS)[1]["label"] = None'
    judge
    expect has not_ok C1=unreadable C4=unreadable
}

# ------------------------------------------------------- dependency updates (D1 to D7)

# deps_rules [off] — the made-up product with the dependency updates switched on (or off)
deps_rules() {
    write_rules
    python3 - "$RULES" "${1:-on}" <<'EOF'
import sys
path, flag = sys.argv[1], sys.argv[2]
text = open(path).read()
old = "dependencies: {enabled: false,"
assert old in text
if flag == "on":
    text = text.replace(old, "dependencies: {enabled: true,")
text = text.replace("  - {name: tests_and_docs, dark: true, kinds: [test, doc]}\n",
                    "  - {name: tests_and_docs, dark: true, kinds: [test, doc]}\n"
                    "  - {name: deps_only, dark: true, kinds: [dep]}\n")
open(path, "w").write(text)
EOF
    commit_rules
}

# What every dependency update of the fake GitHub has: the contracts, the CI run of the job
# 'dependency-class' and its line, the record of the main flow.
#   put(path, base, head) the two sides of a file, changed(paths...) the files of the pull request,
#   rows(...) the body of the pull request, raised(...) one row of the line of the CI,
#   fixes(lock, package) its advisories, standing(old, new) and dep(old, new) edit the contract bodies.
#   'line' is written into the log of the job after the statements of a case; 'log', when set,
#   is the log instead.
DEPS_PREAMBLE='
import base64, datetime, json
M = "3" * 40
def moment(days):
    return datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=days)
def ago(days):
    return moment(days).strftime("%Y-%m-%dT%H:%M:%S+00:00")
def zulu(days):
    return moment(days).strftime("%Y-%m-%dT%H:%M:%SZ")
def content(data):
    return {"body": {"type": "file", "encoding": "base64", "content": base64.encodebytes(data.encode()).decode()}}
def put(path, base, head):
    r[P + "contents/%s?ref=%s" % (path, M)] = content(base)
    r[P + "contents/%s?ref=%s" % (path, H)] = content(head)
def changed(*paths):
    r[FILES]["body"] = [{"filename": p, "status": "modified", "additions": 4, "deletions": 4} for p in paths]
    r[TREE]["body"]["tree"] = [{"path": p, "mode": "100644", "type": "blob"} for p in paths]
    b(PR)["changed_files"] = len(paths)
def rows(*lines, extra=""):
    table = "".join("| %s | %s | %s | https://github.com/vendor/x/releases | none |\n" % row for row in lines)
    b(PR)["body"] = ("Closes #7\n\n## Changes in the updated packages\n\n"
                     "| package | from | to | release notes | what changes for the calls the product makes |\n"
                     "| --- | --- | --- | --- | --- |\n" + table + extra)
CRITERIA = ("criteria:\n  - id: C1\n    rule: only the dependency files change\n    verify: command\n"
            "  - id: C2\n    rule: the tests pass\n    verify: command\n    rerun: false\n    rerun_reason: needs docker\n")
SCOPE = ("scope:\n  allow:\n    - \"**/composer.lock\"\n    - composer.lock\n    - go.mod\n    - go.sum\n"
         "    - package-lock.json\n    - tests/**\n  deny:\n    - src/**\n")
def body(number, extra):
    return "```yaml\nid: ctr_%d\nproduct: demo\n%s%s%sclass_hint: dark\n```\n" % (number, extra, CRITERIA, SCOPE)
b(ISSUE)["labels"] = [{"name": "contract"}]
b(ISSUE)["created_at"] = zulu(10)
r[EVENTS]["body"] = []
standing_issue = {"number": 8, "state": "open", "repository_url": b(ISSUE)["repository_url"],
                  "labels": [{"name": "contract"}, {"name": "approved"}],
                  "body": body(8, "standing_for: deps_only\n")}
r[P + "issues/8"] = {"body": standing_issue}
r[P + "issues/8/events?" + page] = {"body": [
    {"id": 81, "event": "labeled", "created_at": "2025-12-01T00:00:00Z", "label": {"name": "approved"},
     "actor": {"login": "example-approver", "type": "User"}, "performed_via_github_app": None}]}
r["graphql_standing"] = {"body": {"data": {"repository": {"issue": {"lastEditedAt": "2025-11-30T00:00:00Z"}}}}}
def standing(old, new):
    assert old in standing_issue["body"], old
    standing_issue["body"] = standing_issue["body"].replace(old, new)
def dep(old, new):
    contract(old, new)
r[P + "git/ref/heads/main"] = {"body": {"ref": "refs/heads/main", "object": {"type": "commit", "sha": M}}}
job_run = {"name": "dependency-class", "id": 901, "head_sha": H, "status": "completed", "conclusion": "success",
           "started_at": "2026-01-01T00:01:30Z", "app": {"id": 333}}
b(RUNS)["check_runs"].append(job_run)
b(RUNS)["total_count"] = 4
job = {"id": 901, "run_id": 77, "head_sha": H}
workflow = {"id": 77, "path": ".github/workflows/ci.yml", "event": "pull_request", "head_sha": H}
r[P + "actions/jobs/901"] = {"body": job}
r[P + "actions/runs/77"] = {"body": workflow}
r[P + "compare/" + "a" * 40 + "...main?per_page=1"] = {
    "body": {"status": "ahead", "files": [{"filename": "composer.lock"}]}, "next": True}
COMPARE_FLOW = r[P + "compare/" + "a" * 40 + "...main?per_page=1"]["body"]
def raised(lock, node, old, new, published=None, name=None, cls="A"):
    return {"lock": lock, "node": node, "name": name or node, "from": old, "to": new, "class": cls,
            "reason": "", "published": published}
line = {"schema": 1, "base": M, "head": H, "applies": True, "verdict": "auto", "reasons": [],
        "packages": [], "advisories": {"before": [], "fixed": [], "added": []}}
FIXED, LEFT = "GHSA-1111-2222-3333", "GHSA-4444-5555-6666"
def fixes(lock, package):
    line["advisories"] = {"before": [[lock, package, FIXED], [lock, "vendor/left-over", LEFT]],
                          "fixed": [[lock, package, FIXED]], "added": []}
STAMP = "2026-12-25T00:00:00.0000000Z "
def line_text():
    return STAMP + "dependency-class: " + json.dumps(line, separators=(",", ":")) + "\n"
log = None
'

DEPS_EPILOGUE='
r[P + "actions/jobs/901/logs"] = {"raw": STAMP + "##[group]Run the check\n" + (line_text() if log is None else log)}
'

# composer: vendor/a 1.2.3 -> 1.3.0, which requires vendor/b, raised 2.0.0 -> 2.0.1; published 30 days ago
DEPS_COMPOSER='
def pkg(name, version, days=30, **more):
    ref = "%040d" % (abs(hash((name, version))) % 10**12)
    slug = name.split("/")[1]
    entry = {"name": name, "version": version,
             "source": {"type": "git", "url": "https://github.com/vendor/%s.git" % slug, "reference": ref},
             "dist": {"type": "zip", "url": "https://api.github.com/repos/vendor/%s/zipball/%s" % (slug, ref),
                      "reference": ref, "shasum": ""},
             "type": "library", "published-time": ago(days)}
    entry.update(more)
    return entry
def lock(packages, dev=(), **top):
    doc = {"_readme": ["x"], "content-hash": "abc", "packages": list(packages), "packages-dev": list(dev),
           "minimum-stability": "stable", "plugin-api-version": "2.6.0"}
    doc.update(top)
    return doc
A0, B0, F = pkg("vendor/a", "1.2.3", 300), pkg("vendor/b", "2.0.0", 300), pkg("vendor/framework", "11.0.0", 300)
A1 = pkg("vendor/a", "1.3.0", require={"vendor/b": "^2.0", "php": "^8.3"})
B1 = pkg("vendor/b", "2.0.1")
DEV = pkg("tool/dev", "0.3.1", 300)
BASE_LOCK = lock([A0, B0, F], [DEV])
HEAD_LOCK = lock([A1, B1, F], [DEV])
def set_locks(base=BASE_LOCK, head=HEAD_LOCK, path="composer.lock"):
    put(path, json.dumps(base), json.dumps(head))
set_locks()
changed("composer.lock")
ROWS = (("vendor/a", "1.2.3", "1.3.0"), ("vendor/b", "2.0.0", "2.0.1"))
rows(*ROWS)
def listed(path):
    return [raised(path, "vendor/a", "1.2.3", "1.3.0", A1["published-time"]),
            raised(path, "vendor/b", "2.0.0", "2.0.1", B1["published-time"])]
line["packages"] = listed("composer.lock")
fixes("composer.lock", "vendor/a")
b(ISSUE)["body"] = body(7, "standing_approval: 8\nintent: raise vendor/a to 1.3.0.\n")
'

# go: example.com/lib v1.2.3 -> v1.3.0, another module stays
DEPS_GO='
def gomod(version):
    return ("module example.com/demo\n\ngo 1.23\n\nrequire (\n\texample.com/lib %s\n"
            "\texample.com/other v0.4.0\n)\n" % version)
def gosum(*versions):
    return "".join("%s %s%s h1:%s=\n" % (name, version, kind, "A" * 43)
                   for name, version in versions for kind in ("", "/go.mod"))
OLD_SUMS = gosum(("example.com/lib", "v1.2.3"), ("example.com/other", "v0.4.0"))
put("go.mod", gomod("v1.2.3"), gomod("v1.3.0"))
put("go.sum", OLD_SUMS, OLD_SUMS + gosum(("example.com/lib", "v1.3.0")))
changed("go.mod", "go.sum")
rows(("example.com/lib", "v1.2.3", "v1.3.0"))
line["packages"] = [raised("go.mod", "example.com/lib", "v1.2.3", "v1.3.0")]
fixes("go.mod", "example.com/lib")
b(ISSUE)["body"] = body(7, "standing_approval: 8\nintent: raise example.com/lib v1.3.0.\n")
'

# npm: left 1.0.0 -> 1.0.1; a second copy of left under x stays when 'copy' is asked for
DEPS_NPM='
def entry(name, version, mark):
    return {"version": version, "resolved": "https://registry.npmjs.org/%s/-/%s-%s.tgz" % (name, name, version),
            "integrity": "sha512-%s==" % (mark * 4), "license": "MIT"}
def npm_lock(version, mark, copy=False):
    packages = {"": {"name": "demo", "version": "1.0.0", "dependencies": {"left": "^1.0.0"}},
                "node_modules/left": entry("left", version, mark)}
    if copy:
        packages["node_modules/x"] = entry("x", "2.0.0", "x")
        packages["node_modules/x/node_modules/left"] = entry("left", "1.0.0", "A")
    return json.dumps({"name": "demo", "version": "1.0.0", "lockfileVersion": 3, "requires": True,
                       "packages": packages}, indent=2)
def set_npm(copy=False):
    put("package-lock.json", npm_lock("1.0.0", "A", copy), npm_lock("1.0.1", "B", copy))
set_npm()
changed("package-lock.json")
rows(("left", "1.0.0", "1.0.1"))
line["packages"] = [raised("package-lock.json", "node_modules/left", "1.0.0", "1.0.1", name="left")]
fixes("package-lock.json", "left")
b(ISSUE)["body"] = body(7, "standing_approval: 8\nintent: raise left 1.0.1.\n")
'

# deps [composer|go|npm] <python statements> — a dependency update, then the statements
deps() {
    local kind=composer set
    case "$1" in composer | go | npm) kind="$1"; shift ;; esac
    case "$kind" in composer) set="$DEPS_COMPOSER" ;; go) set="$DEPS_GO" ;; npm) set="$DEPS_NPM" ;; esac
    reset_github
    mut "$DEPS_PREAMBLE$set$1$DEPS_EPILOGUE"
}

# deps_case <result> <ID[,ID...]> [composer|go|npm] <python statements> — one change of a dependency update
deps_case() {
    local result="$1" ids="$2" id wanted=()
    shift 2
    echo "--- $ids must be $result after: $*"
    deps "$@"
    judge
    for id in ${ids//,/ }; do
        wanted+=("$id=$result")
    done
    expect_deps has not_ok "${wanted[@]}"
}

# deps_dark [composer|go|npm] <python statements> — every condition is ok
deps_dark() {
    echo "--- dark after: $*"
    deps "$@"
    judge
    expect_deps exact dark
}

# expect_deps <exact|has> <overall result|not_ok> [ID=result ...] — like expect, with D1 to D7 after S6
expect_deps() {
    python3 - "$status" "$output" "$@" <<'EOF'
import json, sys
status, text, mode, overall = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
wanted = dict(item.split("=") for item in sys.argv[5:])
out = json.loads(text)
got = {c["id"]: c["result"] for c in out["checks"]}
ids = ("G1 G2 G3 G4 P1 P2 P3 C1 C2 N1 C3 C4 C5 F1 F1b F1c F1d F1e F2 S1 S2 S3 S4 S5 S6 L1 "
       "D1 D2 D3 D4 D5 D6 D7").split()
assert [c["id"] for c in out["checks"]] == ids, "ids or order differ: %s" % [c["id"] for c in out["checks"]]
if mode == "exact":
    full = {i: "ok" for i in ids}
    full.update(wanted)
    wanted = full
wrong = {i: (got[i], w) for i, w in wanted.items() if got[i] != w}
assert not wrong, "got, wanted: %s\n%s" % (wrong, [c for c in out["checks"] if c["id"] in wrong])
if overall == "not_ok":
    assert out["result"] != "dark", out["result"]
else:
    assert out["result"] == overall, out["result"]
assert status == (0 if out["dark"] else 1), status
EOF
}

# ------------------------------------------------------------ the three languages

@test "dependency update: composer, all conditions and D1 to D7 are ok, with GET reads only" {
    deps_rules
    deps_dark ''
    python3 - "$ROOT/fake/calls.log" <<'EOF'
import json, sys
calls = [json.loads(line) for line in open(sys.argv[1])]
assert all("mutation" not in " ".join(c) for c in calls)
assert all(c[3:5] == ["--method", "GET"] or c[3] == "graphql" for c in calls)
logs = [c for c in calls if c[-1].endswith("/logs")]
assert len(logs) == 1 and "--allow-escape-sequences" in logs[0], logs
assert all("--allow-escape-sequences" not in c for c in calls if c not in logs)
EOF
}

@test "dependency update: go, all conditions are ok" {
    deps_rules
    deps_dark go ''
}

@test "dependency update: npm, all conditions are ok" {
    deps_rules
    deps_dark npm ''
}

@test "dependency update: a product without an entry of 'products' is judged by the names of the files" {
    deps_rules
    sed -i 's/^  demo:$/  other:/' "$RULES"
    commit_rules
    deps_dark ''
    deps_dark go ''
    # a test or a document pull request of such a product is answered as before
    reset_github
    judge
    expect has not_ok G2=ng F1=unreadable F1c=unreadable
    # any other file beside the lock: no dependency update, so the product needs its entry again
    deps 'add_file("README.md", "modified")'
    judge
    expect has not_ok G2=ng F1=unreadable
}

@test "dependency update: G2 asks for a line of product_traits, also of a product that 'products' names" {
    deps_rules
    sed -i 's/^  demo: {deploy_on_merge/  other: {deploy_on_merge/' "$RULES"
    commit_rules
    deps_case ng G2,G4 ''
    reset_github
    judge
    expect has not_ok G2=ok G4=ng
}

@test "dependency update: a product without an entry of 'products' whose merge goes to production is G4 ng" {
    deps_rules
    sed -i 's/^  demo:$/  other:/' "$RULES"
    sed -i 's/^  demo: {deploy_on_merge: false/  demo: {deploy_on_merge: true/' "$RULES"
    commit_rules
    deps ''
    judge
    expect_deps has not_ok G2=ok G4=ng
}

@test "dependency update: a product that neither 'products' nor 'product_traits' names is read by nothing" {
    deps_rules
    sed -i -e 's/^  demo:$/  other:/' -e 's/^  demo: {deploy_on_merge/  other: {deploy_on_merge/' "$RULES"
    commit_rules
    deps ''
    judge
    expect has not_ok G2=ng F1=unreadable F1c=unreadable
}

@test "dependency update: the product is read by the one function of dark_category.py" {
    deps_rules
    sed -i 's/^  demo:$/  other:/' "$RULES"
    commit_rules
    deps_dark ''
    # the copy of the library that names no product: the judge has no reading of its own left
    printf '\ndef dependency_product(rules, project):\n    return None\n' >> "$ROOT/scripts/factory/dark_category.py"
    deps ''
    judge
    expect has not_ok G2=ng F1=unreadable F1c=unreadable
}

# ------------------------------------------------------------ the switch and the gates

@test "gate: the switch of the dependency updates off is G1 ng, the rest is still judged" {
    deps_rules off
    deps ''
    judge
    expect_deps exact not_dark G1=ng
}

@test "gate: a test or a document pull request is judged as before, without D1 to D7" {
    deps_rules
    judge
    expect exact dark
    reset_github
    mut 'add_file("composer.lock", "modified")'
    judge
    expect has not_ok F1=ng
    [ "$(python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])["checks"]))' "$output")" = 26 ]
}

# flow_value <manual|none> — both parts of the record say the value
flow_value() {
    flow "$1 2026-12-20 aaaaaaaa"
    sed -i "s/^    value: .*/    value: $1/" "$ROOT/config/main_flow_evidence.yaml"
    if [ "$1" = manual ]; then
        printf '    procedure: docs/flow.md, the list comes out\n' >> "$ROOT/config/main_flow_evidence.yaml"
    else
        printf '    reason: no flow yet\n' >> "$ROOT/config/main_flow_evidence.yaml"
    fi
    commit_flow
}

@test "gate: D7 is ng when the main flow is checked by hand or by nothing" {
    deps_rules
    flow_value manual
    deps_case ng D7 ''
    write_flow
    flow_value none
    deps_case ng D7 ''
}

@test "gate: D7 is ng without a record and unreadable with a broken one" {
    deps_rules
    flow ''
    deps_case ng D7 ''
    write_flow
    rm -- "${ROOT:?}/config/main_flow_evidence.yaml"
    deps_case unreadable D7 ''
    write_flow
    sed -i 's/^  demo:$/  other:/' "$ROOT/config/main_flow_evidence.yaml"
    commit_flow
    deps_case ng D7 ''
    write_flow
    flow 'auto 2026-12-20 bbbbbbbb'
    deps_case unreadable D7 ''
    write_flow
    sed -i '/^    breaks:/,$d' "$ROOT/config/main_flow_evidence.yaml"
    commit_flow
    deps_case unreadable D7 ''
    write_flow
    printf 'products: []\n' > "$ROOT/config/main_flow_evidence.yaml"
    commit_flow
    deps_case unreadable D7 ''
}

@test "gate: D7 is unreadable when the record of the main flow is not the committed one" {
    deps_rules
    local evidence="$ROOT/config/main_flow_evidence.yaml"
    # an edit that says more than the committed record, in the work tree only, then staged
    flow_value manual
    write_flow
    flow_value manual
    flow 'auto 2026-12-20 aaaaaaaa'
    cp "$evidence" "$BATS_TEST_TMPDIR/manual.yaml"
    sed -i -e 's/^    value: manual/    value: auto/' -e '/^    procedure:/d' "$evidence"
    deps_case unreadable D7 ''
    git -C "$ROOT" add config/main_flow_evidence.yaml
    deps_case unreadable D7 ''
    # hidden from git diff by a flag of the index
    cp "$BATS_TEST_TMPDIR/manual.yaml" "$evidence"
    commit_flow
    sed -i -e 's/^    value: manual/    value: auto/' -e '/^    procedure:/d' "$evidence"
    git -C "$ROOT" update-index --assume-unchanged config/main_flow_evidence.yaml
    git -C "$ROOT" diff --quiet HEAD -- config/main_flow_evidence.yaml
    deps_case unreadable D7 ''
    git -C "$ROOT" update-index --no-assume-unchanged config/main_flow_evidence.yaml
    # not tracked at all
    write_flow
    git -C "$ROOT" rm -q --cached config/main_flow_evidence.yaml
    git -C "$ROOT" commit -q -m untrack
    deps_case unreadable D7 ''
}

@test "gate: D7 is ng when the record of the test is old today, and unreadable when that cannot be told" {
    deps_rules
    deps_case ng D7 'COMPARE_FLOW["files"].append({"filename": "src/Reservation.php"})'
    deps_case ng D7 'COMPARE_FLOW["files"].append({"filename": "src/Moved.php", "previous_filename": "src/Reservation.php"})'
    deps_case ng D7 'COMPARE_FLOW["status"] = "diverged"'
    deps_case unreadable D7 'COMPARE_FLOW["status"] = "strange"'
    deps_case unreadable D7 'del r[P + "compare/" + "a" * 40 + "...main?per_page=1"]'
}

@test "gate: a product whose merge goes to production, or that runs no test, is G4 ng" {
    deps_rules
    sed -i 's/^  demo: {deploy_on_merge: false/  demo: {deploy_on_merge: true/' "$RULES"
    commit_rules
    deps_case ng G4 ''
    deps_rules
    sed -i 's/required_checks_run_tests: true/required_checks_run_tests: false/' "$RULES"
    commit_rules
    deps_case ng G4 ''
}

@test "gate: without the standing approval the update is not dark" {
    deps_rules
    deps 'dep("standing_approval: 8\n", ""); b(ISSUE)["labels"].append({"name": "approved"}); r[EVENTS]["body"] = [{"id": 12, "event": "labeled", "created_at": "2026-01-01T00:00:05Z", "label": {"name": "approved"}, "actor": {"login": "example-approver", "type": "User"}, "performed_via_github_app": None}]'
    judge
    expect_deps exact not_dark C1=ng
}

@test "gate: a dependency file that has a code owner is F1d ng" {
    deps_rules
    deps_case ng F1d 'r[OWNERS]["text"] = "composer.lock @example-approver\n"'
    deps_case ng F1d go 'r[OWNERS]["text"] = "/go.sum @example-approver\n"'
}

@test "gate: the values of the dependency updates change no answer of a test or a document pull request" {
    local variant
    for variant in off on; do
        deps_rules "$variant"
        flow ''
        reset_github
        judge
        expect exact dark
        write_flow
        flow_value manual
        reset_github
        judge
        expect exact dark
        write_flow
        rm -- "${ROOT:?}/config/main_flow_evidence.yaml"
        reset_github
        judge
        expect exact dark
        write_flow
    done
}

# ------------------------------------------------------------ the line of the CI

@test "line: a package is missing from the list" {
    deps_rules
    deps_case ng D5 'del line["packages"][1]'
}

@test "line: the list has one package too many" {
    deps_rules
    deps_case ng D5 'line["packages"].append(raised("composer.lock", "vendor/framework", "11.0.0", "11.0.1"))'
}

@test "line: a version, a node or a lock of the list differs" {
    deps_rules
    deps_case ng D5 'line["packages"][0]["to"] = "1.3.1"'
    deps_case ng D5 'line["packages"][0]["from"] = "1.2.2"'
    deps_case ng D5 npm 'line["packages"][0]["node"] = "node_modules/x/node_modules/left"'
    deps_case ng D5 'line["packages"][0]["lock"] = "app/composer.lock"'
}

@test "line: two lines in the log" {
    deps_rules
    deps_case ng D5,D6,D1 'log = line_text() + line_text()'
    deps_case ng D5 'log = line_text() + "x\r" + STAMP + "dependency-class: {}\n"'
}

@test "line: no line in the log, or one that is not of the known form" {
    deps_rules
    deps_case ng D5,D6,D1 'log = "nothing was written\n"'
    deps_case unreadable D5 'line["schema"] = 2'
    deps_case unreadable D5 'log = STAMP + "dependency-class: {\n"'
}

@test "line: a check run of another app, or one that did not succeed" {
    deps_rules
    deps_case ng D5,D6 'job_run["app"] = {"id": 999}'
    deps_case ng D5 'job_run["conclusion"] = "failure"'
    deps_case ng D5 'job_run["name"] = "dependency-class-x"'
    # a newer run of the name by another app is not passed over
    deps_case ng D5 'b(RUNS)["check_runs"].append(dict(job_run, id=999, app={"id": 999})); b(RUNS)["total_count"] = 5'
}

@test "line: a run of another workflow" {
    deps_rules
    deps_case ng D5,D6 'workflow["path"] = ".github/workflows/other.yml"'
}

@test "line: a push run, or a job or a run of another check" {
    deps_rules
    deps_case ng D5,D6 'workflow["event"] = "push"'
    deps_case ng D5 'job["id"] = 902'
    deps_case ng D5 'workflow["id"] = 78'
}

@test "line: another head" {
    deps_rules
    deps_case ng D5 'line["head"] = "5" * 40'
    deps_case ng D5 'workflow["head_sha"] = "5" * 40'
    deps_case ng D5 'job["head_sha"] = "5" * 40'
    deps_case ng D5 'job_run["head_sha"] = "5" * 40'
}

@test "line: an old main" {
    deps_rules
    deps_case ng D5 'line["base"] = "6" * 40'
}

@test "line: what cannot be read of the run, the job, the log or the head of main is unreadable" {
    deps_rules
    deps_case unreadable D5 'del r[P + "actions/jobs/901"]'
    deps_case unreadable D5 'del r[P + "actions/runs/77"]'
    deps_case unreadable D5 'job_run["id"] = 902; job["id"] = 902; r[P + "actions/jobs/902"] = {"body": job}'
    deps_case unreadable D5,D2,D3 'del r[P + "git/ref/heads/main"]'
    deps_case unreadable D5 'r[P + "git/ref/heads/main"]["body"]["ref"] = "refs/heads/main-old"'
    deps_case unreadable D5 'r[P + "git/ref/heads/main"]["body"]["object"]["type"] = "tag"'
}

@test "line: the rules may name no other job than the one that is read" {
    deps_rules
    sed -i 's/class_check: dependency-class/class_check: another-job/' "$RULES"
    commit_rules
    deps_case unreadable D5,D6 ''
}

# ------------------------------------------------------------ the answer of the CI

@test "common: an answer of the CI that is not 'auto' stops" {
    deps_rules
    deps_case ng D5 'line["verdict"] = "owner"; line["reasons"] = ["no_script_at_base"]'
    deps_case ng D5 'line["reasons"] = ["timeout"]'
    deps_case ng D5 'line["applies"] = False'
}

@test "common: one package of another class than A stops the whole update" {
    deps_rules
    deps_case ng D5 'line["packages"][1]["class"] = "owner"'
}

@test "common: a line that the build of a package printed, marked by the runner step, is not counted" {
    deps_rules
    deps_dark 'log = STAMP + "| dependency-class: {\"schema\":1,\"verdict\":\"auto\"}\n" + line_text()'
}

# ------------------------------------------------------------ the waiting time

# young <days of the lock> <days of the line> — composer, vendor/a raised with these publication times
young() {
    printf 'set_locks(head=lock([pkg("vendor/a", "1.3.0", %s, require={"vendor/b": "^2.0"}), B1, F], [DEV])); line["packages"][0]["published"] = ago(%s)' "$1" "$2"
}

@test "wait: 2.9 days is not enough, 3.0 days is" {
    deps_rules
    deps_case ng D1 "$(young 2.9 2.9)"
    deps_dark "$(young 3.0 3.0)"
}

@test "wait: composer takes the later of the time of the lock and the time of the line" {
    deps_rules
    deps_case ng D1 "$(young 30 1)"
    deps_case ng D1 "$(young 1 30)"
    deps_case ng D1 "$(young -1 30)"
}

@test "wait: go and npm count from the creation of the contract" {
    deps_rules
    deps_case ng D1 go 'b(ISSUE)["created_at"] = zulu(2.9)'
    deps_case ng D1 npm 'b(ISSUE)["created_at"] = zulu(2.9)'
    deps_dark go 'b(ISSUE)["created_at"] = zulu(3.0)'
}

@test "wait: an edit of the contract counts the days anew for go and npm" {
    deps_rules
    deps_case ng D1 go 'r[QUERY]["body"]["data"]["repository"]["issue"]["lastEditedAt"] = zulu(1)'
    deps_case ng D1 npm 'r[QUERY]["body"]["data"]["repository"]["issue"]["lastEditedAt"] = zulu(1)'
}

@test "wait: the intent of the contract says every raised package with its new version, for go and npm" {
    deps_rules
    deps_case ng D1 go 'dep("lib v1.3.0.", "lib v1.3.1.")'
    deps_case ng D1 go 'dep("lib v1.3.0.", "lib.")'
    deps_case ng D1 npm 'dep("left 1.0.1.", "left-pad 1.0.1.")'
}

@test "wait: a time that is missing or cannot be read" {
    deps_rules
    deps_case unreadable D1 'del A1["published-time"]; set_locks()'
    deps_case unreadable D1 'A1["published-time"] = "yesterday"; set_locks()'
    deps_case unreadable D1 'A1["published-time"] = "2026-01-01T00:00:00"; set_locks()'
    deps_case unreadable D1 'line["packages"][0]["published"] = None'
    deps_case unreadable D1 go 'del b(ISSUE)["created_at"]'
    deps_case unreadable D1 npm 'r[QUERY]["body"]["data"]["repository"]["issue"]["lastEditedAt"] = "today"'
}

@test "wait: the days are those of the rules" {
    deps_rules
    deps_dark "$(young 4 4)"
    sed -i 's/cooldown_days: 3,/cooldown_days: 5,/' "$RULES"
    commit_rules
    deps_case ng D1 "$(young 4 4)"
}

# ------------------------------------------------------------ the fix

@test "adv: one pair goes away and another stays" {
    deps_rules
    deps_dark ''
    # also when the same advisory stays in another lock
    deps_dark 'line["advisories"]["before"].append(["app/composer.lock", "vendor/a", FIXED])'
}

@test "adv: nothing goes away" {
    deps_rules
    deps_case ng D6 'line["advisories"]["fixed"] = []'
}

@test "adv: a pair is added" {
    deps_rules
    deps_case ng D6 'line["advisories"]["added"] = [["composer.lock", "vendor/b", LEFT]]'
}

@test "adv: a fixed pair that was not there before, or of a package that is not raised" {
    deps_rules
    deps_case ng D6 'line["advisories"]["before"] = line["advisories"]["before"][1:]'
    deps_case ng D6 'fixes("composer.lock", "vendor/framework")'
}

@test "adv: npm, a copy of the fixed package stays at the old version" {
    deps_rules
    deps_case ng D6 npm 'set_npm(copy=True)'
}

@test "adv: the line has no advisories of the two sides" {
    deps_rules
    deps_case unreadable D6 'line["advisories"] = {}'
    deps_case unreadable D6 'line["advisories"]["fixed"] = None'
}

@test "adv: a package that the fix does not need goes up too" {
    deps_rules
    deps_case ng D6 'fixes("composer.lock", "vendor/b")'
    # go.mod does not say which module needs which: every raised module must be a fixed one
    deps_case ng D6 go 'put("go.mod", gomod("v1.2.3"), gomod("v1.3.0").replace("other v0.4.0", "other v0.4.1")); put("go.sum", OLD_SUMS, OLD_SUMS + gosum(("example.com/lib", "v1.3.0"), ("example.com/other", "v0.4.1")))'
}

# ------------------------------------------------------------ versions and locks only (D2)

@test "shape: a patch step is as good as a minor one, and the version of the tool may differ" {
    deps_rules
    deps_dark 'A1["version"] = "1.2.4"; set_locks(head=lock([A1, B1, F], [DEV], **{"plugin-api-version": "2.9.0"})); rows(("vendor/a", "1.2.3", "1.2.4"), ROWS[1]); line["packages"][0]["to"] = "1.2.4"; dep("vendor/a to 1.3.0.", "vendor/a to 1.2.4.")'
}

@test "shape: a major step, a step down, a branch and a 0.x minor step stop" {
    deps_rules
    deps_case ng D2 'A1["version"] = "2.0.0"; set_locks()'
    deps_case ng D2 'A1["version"] = "1.2.2"; set_locks()'
    deps_case ng D2 'A1["version"] = "dev-main"; set_locks()'
    deps_case ng D2 'set_locks(head=lock([A1, B1, F], [pkg("tool/dev", "0.4.0")]))'
}

@test "shape: an added or removed package, a moved section and a change without a new version stop" {
    deps_rules
    deps_case ng D2 'set_locks(head=lock([A1, B1, F, pkg("vendor/new", "1.0.0")], [DEV]))'
    deps_case ng D2 'set_locks(head=lock([A1, B1], [DEV]))'
    deps_case ng D2 'set_locks(head=lock([A1, B1, F, DEV], []))'
    deps_case ng D2 'set_locks(head=lock([A1, B1, pkg("vendor/framework", "11.0.0", 300, type="project")], [DEV]))'
    deps_case ng D2 'set_locks(head=lock([A1, B1, F], [DEV], **{"content-hash": "other"}))'
    deps_case ng D2 'set_locks(head=lock([A1, B1, F], [DEV], repositories=[{"type": "vcs"}]))'
}

@test "shape: a package from another place, another kind of package or a command stops" {
    deps_rules
    deps_case ng D2 'A1["dist"]["url"] = "https://evil.example/repos/vendor/a/zipball/" + A1["dist"]["reference"]; set_locks()'
    deps_case ng D2 'A1["dist"]["url"] = "http://api.github.com/repos/vendor/a/zipball/" + A1["dist"]["reference"]; set_locks()'
    deps_case ng D2 'A1["dist"]["url"] = "https://api.github.com/repos/other/a/zipball/" + A1["dist"]["reference"]; set_locks()'
    deps_case ng D2 'A1["dist"]["url"] = "https://api.github.com/repos/vendor/a/zipball/ffff"; set_locks()'
    deps_case ng D2 'A1["source"]["url"] = "https://github.com/other/a.git"; set_locks()'
    deps_case ng D2 'A1["dist"]["type"] = "path"; set_locks()'
    deps_case ng D2 'A1["type"] = "composer-plugin"; set_locks()'
    deps_case ng D2 'A1["bin"] = ["run"]; set_locks()'
    deps_case ng D2 'A1["replace"] = {"vendor/b": "*"}; set_locks()'
    deps_case ng D2 'A1["dist"]["mirrors"] = [{"url": "https://evil.example/%package%/%reference%.%type%", "preferred": True}]; set_locks()'
    deps_case ng D2 'A1["source"]["mirrors"] = [{"url": "https://evil.example/%package%.git", "preferred": True}]; set_locks()'
    deps_case ng D2 'A1["transport-options"] = {"ssl": {"verify_peer": False}}; set_locks()'
    deps_case unreadable D2 'del A1["dist"]; set_locks()'
    deps_case ng D2 'b(FILES)[0]["status"] = "added"'
}

@test "shape: a lock that cannot be read, or is too large for the contents answer, is unreadable" {
    deps_rules
    deps_case unreadable D2,D3 'put("composer.lock", json.dumps(BASE_LOCK), "{")'
    deps_case unreadable D2,D3 'r[P + "contents/composer.lock?ref=" + H] = {"body": {"type": "file", "encoding": "none", "content": ""}}'
    deps_case unreadable D2,D3 'del r[P + "contents/composer.lock?ref=" + M]'
}

@test "shape: a changed path that cannot be put into an address is unreadable" {
    deps_rules
    local path
    for path in 'we?ird/composer.lock' 'a#b/composer.lock' 'a%2e/composer.lock' 'a b/composer.lock'; do
        deps_case unreadable D2,D3 "changed(\"$path\"); set_locks(path=\"$path\")"
        [ "$(grep -c 'contents/.*composer.lock' "$ROOT/fake/calls.log")" = 0 ]
    done
}

@test "shape: a second lock file is judged too, and a mix with another path stops" {
    deps_rules
    local both='changed("composer.lock", "app/composer.lock"); set_locks(path="app/composer.lock"); line["packages"] = listed("composer.lock") + listed("app/composer.lock"); [line["advisories"][side].append(["app/composer.lock", "vendor/a", FIXED]) for side in ("before", "fixed")]'
    deps_dark "$both"
    deps_case ng D2 "$both"'; set_locks(path="app/composer.lock", head=lock([A1, B1, pkg("vendor/framework", "12.0.0")], [DEV]))'
    deps_case ng D5 "$both"'; del line["packages"][3]'
    # mixed with another allowed path: not a dependency update, and never dark
    reset_github
    deps 'add_file("tests/Unit/X.php")'
    judge
    expect has not_ok F1=ng
}

# ------------------------------------------------------------ what is read of the two sides

@test "shape: the side before is read at the head of the main branch now, not at the base that the pull request records" {
    deps_rules
    # the recorded base is old and holds another lock there: it is not what the merge changes
    deps_dark 'b(PR)["base"]["sha"] = "6" * 40; r[P + "contents/composer.lock?ref=" + "6" * 40] = content(json.dumps(lock([A0, B0], [DEV])))'
}

@test "shape: a side of go.sum that the contents answer does not carry is not read as an empty file" {
    deps_rules
    # a file above the size limit comes back with the encoding 'none' and no content: as an empty file, the sum of a
    # module that stays could change unseen
    deps_case unreadable D2 go 'r[P + "contents/go.sum?ref=" + M] = {"body": {"type": "file", "encoding": "none", "content": ""}}; r[P + "contents/go.sum?ref=" + H] = content(gosum(("example.com/lib", "v1.3.0"), ("example.com/other", "v0.4.0")).replace("example.com/other v0.4.0 h1:AAAA", "example.com/other v0.4.0 h1:BBBB"))'
}

@test "wait: a dependency contract that was never edited counts from its creation" {
    deps_rules
    local never='r[QUERY]["body"]["data"]["repository"]["issue"]["lastEditedAt"] = None'
    deps_dark go "$never"
    deps_dark npm "$never"
}

# ------------------------------------------------------------ the change notes, the day, the contracts

@test "D3: the change notes are one row per raised package with the versions of the lock" {
    deps_rules
    deps_case ng D3 'b(PR)["body"] = "Closes #7\n"'
    deps_case ng D3 'rows(ROWS[0])'
    deps_case ng D3 'rows(ROWS[0], ROWS[1], ("vendor/framework", "11.0.0", "11.0.1"))'
    deps_case ng D3 'rows(ROWS[0], ("vendor/b", "2.0.0", "2.0.2"))'
    deps_case ng D3 'rows(ROWS[0], ROWS[1], ROWS[1])'
    deps_case ng D3 'rows(*ROWS, extra="\n## Changes in the updated packages\n")'
    deps_case ng D3 'b(PR)["body"] = b(PR)["body"].replace("https://github.com/vendor/x/releases", "see upstream")'
    deps_case ng D3 'b(PR)["body"] = b(PR)["body"].replace("| none |", "|  |")'
    # a section inside a fenced block is not the section
    deps_case ng D3 'b(PR)["body"] = "Closes #7\n```\n" + b(PR)["body"][11:] + "```\n"'
    deps_case ng D3 go 'rows(("example.com/lib", "v1.2.3", "v1.3.1"))'
    deps_case ng D3 npm 'rows(("left", "1.0.0", "1.0.2"))'
}

@test "D4: one dependency update of a product in 24 hours" {
    deps_rules
    deps_ledger() {
        python3 - "$LEDGER" "$1" "$2" <<'EOF'
import datetime, sys
path, project, hours = sys.argv[1], sys.argv[2], float(sys.argv[3])
when = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=hours)).strftime("%Y-%m-%dT%H:%M:%SZ")
open(path, "w").write("""version: 1
entries:
- {n: 1, project: %s, pr: 3, issue: 2, head_sha: '%s', merge_sha: '%s', merged_at: '%s', judged_at: '%s',
   rules_commit: '%s', sample: 'yes', reported: null, result: unread, result_basis: null, record_version: 2,
   category: deps_only, category_rules_commit: '%s', upgrades: 'vendor/a 1.0.0 -> 1.0.1'}
""" % (project, "a" * 40, "b" * 40, when, when, "c" * 40, "d" * 40))
EOF
    }
    deps ''
    deps_ledger demo 23
    judge
    expect_deps exact not_dark D4=ng
    deps ''
    deps_ledger demo 25
    judge
    expect_deps exact dark
    deps ''
    deps_ledger other 1
    judge
    expect_deps exact dark
    # a merge of another category does not count against the day of the dependency updates
    deps ''
    deps_ledger demo 1
    sed -i "s/category: deps_only/category: docs_only/; s/, upgrades: '[^']*'}/}/" "$LEDGER"
    judge
    expect_deps exact dark
}

@test "ledger: the upgrades line belongs to the dependency entries and only to them" {
    deps_rules
    entry() {  # entry <category> <extra>
        printf "version: 1\nentries:\n- {n: 1, project: demo, pr: 3, issue: 2, head_sha: '%040d', merge_sha: '%040d', merged_at: '2026-01-01T00:00:00Z', judged_at: '2026-01-01T00:00:00Z', rules_commit: '%040d', sample: 'no', reported: null, result: null, result_basis: null, record_version: 2, category: %s, category_rules_commit: '%040d'%s}\n" 1 2 3 "$1" 4 "$2" > "$LEDGER"
    }
    deps ''
    entry deps_only ""
    judge
    expect_deps has unreadable L1=unreadable D4=unreadable
    entry deps_only ", upgrades: ''"
    judge
    expect_deps has unreadable L1=unreadable
    entry docs_only ", upgrades: 'x'"
    judge
    expect_deps has unreadable L1=unreadable
    entry deps_only ", upgrades: 'vendor/a 1.0.0 -> 1.0.1'"
    judge
    expect_deps exact dark
}

@test "C1: the dependency contract names a standing contract that the approver approved and that did not change" {
    deps_rules
    deps_case ng C1 'dep("standing_approval: 8\n", "")'
    deps_case ng C1 'dep("standing_approval: 8", "standing_approval: 7")'
    deps_case ng C1 'standing_issue["state"] = "closed"'
    deps_case ng C1 'standing_issue["labels"] = [{"name": "contract"}]'
    deps_case ng C1 'standing_issue["labels"].append({"name": "escalated"})'
    deps_case ng C1 'r[P + "issues/8/events?" + page]["body"].append({"id": 82, "event": "unlabeled", "created_at": "2025-12-02T00:00:00Z", "label": {"name": "approved"}})'
    deps_case ng C1 'r[P + "issues/8/events?" + page]["body"][0]["actor"] = {"login": "example-bot[bot]", "type": "Bot"}'
    deps_case ng C1 'r[P + "issues/8/events?" + page]["body"][0]["performed_via_github_app"] = {"id": 5}'
    deps_case ng C1 'r["graphql_standing"]["body"]["data"]["repository"]["issue"]["lastEditedAt"] = "2025-12-01T00:00:00Z"'
    deps_case ng C1 'standing("standing_for: deps_only\n", "")'
    deps_case ng C1 'standing("product: demo", "product: other")'
    deps_case ng C1 'standing("only the dependency files change", "anything may change")'
    deps_case ng C1 'dep("    rerun_reason: needs docker\n", "    rerun_reason: other\n")'
    deps_case unreadable C1 'r.pop(P + "issues/8")'
}

@test "C1: the standing contract is named by a positive number of another issue, with equal criteria in order" {
    deps_rules
    deps_case ng C1 'dep("standing_approval: 8", "standing_approval: \"8\"")'
    deps_case ng C1 'dep("standing_approval: 8", "standing_approval: 0")'
    deps_case ng C1 'dep("standing_approval: 8", "standing_approval: true")'
    deps_case ng C1 'standing("standing_for: deps_only\n", "standing_for: deps_only\nstanding_approval: 9\n")'
    deps_case ng C1 'standing("criteria:\n  - id: C1\n    rule: only the dependency files change\n    verify: command\n", "criteria:\n")'
}

@test "C1: a standing contract is never the contract of a pull request, whatever its kind" {
    deps_rules
    # a test or document change whose contract is a standing one, and one that names a standing contract
    breaks ng C1 'contract("class_hint: dark\n", "class_hint: dark\nstanding_for: deps_only\n")'
    breaks ng C1 'contract("class_hint: dark\n", "class_hint: dark\nstanding_approval: 8\n")'
    breaks ng C1 'contract("class_hint: dark\n", "class_hint: dark\nstanding_for: deps_only\nstanding_approval: 8\n")'
    # a dependency contract with both keys, and one that is a standing contract itself
    deps_case ng C1 'dep("standing_approval: 8\n", "standing_approval: 8\nstanding_for: deps_only\n")'
    deps_case ng C1 'dep("standing_approval: 8\n", "standing_for: deps_only\n")'
}

@test "C3: a criterion that is not rerun is accepted for the dependency update only" {
    deps_rules
    deps_dark ''
    reset_github
    mut 'contract("verify: command\n", "verify: command\n    rerun: false\n")'
    judge
    expect has not_ok C3=ng
}

@test "C4: the dependency contract does not change after the contract check started" {
    deps_rules
    deps_case ng C4 'r[QUERY]["body"]["data"]["repository"]["issue"]["lastEditedAt"] = "2026-01-01T00:01:30Z"'
    deps_case ng C4 'r[NOTES]["body"] = [{"created_at": "2026-01-01T00:01:31Z"}]'
    deps_case ng C4 'r[P + "issues/8/events?" + page]["body"][0]["created_at"] = "2026-01-01T00:01:31Z"'
    deps_case unreadable C4 'b(RUNS)["check_runs"].pop(2); b(RUNS)["total_count"] = 3'
    deps_dark 'r[NOTES]["body"] = [{"created_at": "2026-01-01T00:01:29Z"}]'
}

# ------------------------------------------------------------ the rules

@test "rules: the dependencies have one form, and a product holds no dependencies and no dep path" {
    local edit
    for edit in '/^dependencies:/d' 's/cooldown_days: 3,/cooldown_days: 0,/' 's/cooldown_days: 3,/cooldown_days: "3",/' \
        's/class_check: dependency-class}/class_check: ""}/' 's/class_check: dependency-class}/class_check: dependency-class, hosts: [a]}/' \
        's/dependencies: {enabled: true,/dependencies: {enabled: yes,/' \
        's/^    deny_dirs: \[.claude\]$/&\n    dependencies: {enabled: true}/' \
        's/      - {kind: doc, path: README.md}/&\n      - {kind: dep, path: composer.lock}/'; do
        echo "--- $edit"
        deps_rules
        sed -i "$edit" "$RULES"
        commit_rules
        reset_github
        judge
        expect has not_ok G1=unreadable
    done
}

@test "rules: dark-sample reads the rules as dark-judge does" {
    deps_rules
    /usr/bin/python3 -I -c '
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module
judge = load("dj", sys.argv[1]); sample = load("ds", sys.argv[2])
for path in sys.argv[3:]:
    rules = judge.strict_yaml(open(path, encoding="utf-8").read())
    judge.check_rules(rules)
    sample.check_rules(rules)
' "$REPO/scripts/factory/dark-judge" "$REPO/scripts/factory/dark-sample" "$RULES" \
        "$REPO/scripts/factory/dark-rules.yaml"
}
