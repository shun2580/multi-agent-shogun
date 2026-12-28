#!/usr/bin/env bats
# dark_merge.bats — tests for scripts/factory/dark-merge and dark-sample
#
# GitHub is never contacted. Each test copies the two tools into a throwaway
# root under the git-ignored .work/ directory and puts a fake gh-factory and a
# fake dark-judge next to them. All names are made up.
#
# Run: bats tests/factory/dark_merge.bats

bats_require_minimum_version 1.5.0

HEAD_SHA=1111111111111111111111111111111111111111
MERGE_SHA=2222222222222222222222222222222222222222

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    FIXTURES="$REPO/tests/factory/dark_merge_fixtures"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/dark_merge_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    export HOME="$BASE/home"
    export XDG_CONFIG_HOME="$BASE/home/.config"
    export GIT_CONFIG_GLOBAL="$BASE/home/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid
    export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
    export GIT_TERMINAL_PROMPT=0
    mkdir -p "$HOME"

    ROOT="$BASE/root"
    mkdir -p "$ROOT/scripts/factory" "$ROOT/config" "$ROOT/mandate" "$ROOT/fake"
    cp "$REPO/scripts/factory/dark-merge" "$REPO/scripts/factory/dark-sample" "$REPO/scripts/factory/dark_category.py" "$REPO/scripts/factory/dep_update.py" \
        "$ROOT/scripts/factory/"
    cp "$FIXTURES/fake-gh-factory" "$ROOT/scripts/factory/gh-factory-base"
    cp "$FIXTURES/fake-dark-judge" "$ROOT/scripts/factory/dark-judge"
    write_commit_front "$ROOT/scripts/factory/gh-factory"
    chmod +x "$ROOT/scripts/factory/"*
    MERGE="$ROOT/scripts/factory/dark-merge"
    SAMPLE="$ROOT/scripts/factory/dark-sample"
    RULES="$ROOT/scripts/factory/dark-rules.yaml"
    LEDGER="$ROOT/mandate/dark_ledger.yaml"
    STOP="$ROOT/.work/dark/STOP"

    cat > "$ROOT/config/projects.yaml" <<'EOF'
projects:
  - id: demo
    factory: true
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
    approver: "example-approver"
    app_login: "demo-factory-bot[bot]"
  - id: plain
    factory: false
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
    app_login: "demo-factory-bot[bot]"
EOF
    git init -q -b main "$ROOT"
    write_rules
    commit_rules
    fresh
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        [ ! -d "$BASE/root/mandate" ] || chmod u+w "$BASE/root/mandate"
        rm -rf -- "${BASE:?}"
    fi
}

# write_commit_front <path> — the fake gh-factory plus the merge commit: it keeps
# the title and message of the PUT and serves them back for GET git/commits/<sha>.
# s['commit'] may replace the 'message' or the 'sha' served. The rest is the fixture.
write_commit_front() {
    cat > "$1" <<'EOF'
#!/usr/bin/python3 -I
import json, os, re, sys

here = os.path.dirname(os.path.realpath(__file__))
fake = os.path.join(os.path.dirname(os.path.dirname(here)), "fake")
arguments = sys.argv[1:]
method, path = arguments[4], arguments[5]
sent = os.path.join(fake, "sent.json")
if method == "PUT":
    fields = dict(a.split("=", 1) for a in arguments[7::2])
    with open(sent, "w") as handle:
        json.dump(fields, handle)
match = re.search(r"/git/commits/([0-9a-f]{40})$", path)
if method != "GET" or match is None:
    base = os.path.join(here, "gh-factory-base")
    os.execv(base, [base] + arguments)
with open(os.path.join(fake, "calls.jsonl"), "a") as handle:
    handle.write(json.dumps(arguments) + "\n")
state = json.load(open(os.path.join(fake, "state.json")))
if any(re.search(p, "git/commits/" + match.group(1)) for p in state["fail"]):
    sys.stdout.write("HTTP/2.0 502 Bad Gateway\r\n\r\n{}")
    sys.exit(1)
fields = json.load(open(sent))
body = {"sha": match.group(1), "message": fields["commit_title"] + "\n\n" + fields["commit_message"]}
body.update(state.get("commit", {}))
sys.stdout.write("HTTP/2.0 200 OK\r\n\r\n" + json.dumps(body))
EOF
}

# write_rules [enabled] [audit_since] [variant]
#   plain:     the three categories of the real rules
#   renamed:   the same categories under other names (nothing in the tools knows a name)
#   extra:     a product kind 'config' (candidate_paths) and two candidate categories that use it
#   no_both:   no category for tests and docs together
#   demoted:   tests_only is only a candidate
#   empty:     no category at all
#   deps:      a category 'deps_only' for the dependency files (the kind 'dep', told by their names)
write_rules() {
    local variant="${3:-plain}" candidate_paths="" categories
    categories=$'categories:\n  - {name: tests_only, dark: true, kinds: [test]}\n  - {name: docs_only, dark: true, kinds: [doc]}\n  - {name: tests_and_docs, dark: true, kinds: [test, doc]}\n'
    case "$variant" in
        renamed) categories=$'categories:\n  - {name: unit_tests, dark: true, kinds: [test]}\n  - {name: reading_matter, dark: true, kinds: [doc]}\n  - {name: both_kinds, dark: true, kinds: [test, doc]}\n' ;;
        extra)
            candidate_paths=$'    candidate_paths:\n      - {kind: config, dir: config, recursive: true, extensions: [yml]}\n'
            categories+=$'  - {name: config_only, dark: false, kinds: [config]}\n  - {name: tests_and_config, dark: false, kinds: [test, config]}\n' ;;
        no_both) categories=$'categories:\n  - {name: tests_only, dark: true, kinds: [test]}\n  - {name: docs_only, dark: true, kinds: [doc]}\n' ;;
        demoted) categories=$'categories:\n  - {name: tests_only, dark: false, kinds: [test]}\n  - {name: docs_only, dark: true, kinds: [doc]}\n  - {name: tests_and_docs, dark: true, kinds: [test, doc]}\n' ;;
        empty) categories=$'categories: []\n' ;;
        deps)
            categories=$'categories:\n  - {name: tests_only, dark: true, kinds: [test]}\n  - {name: deps_only, dark: true, kinds: [dep]}\n' ;;
    esac
    cat > "$RULES" <<EOF
version: 1
enabled: ${1:-true}
audit_since: "${2:-}"
daily_merge_limit: 5
reviewer:
  login: "demo-reviewer[bot]"
  user_id: 1
  app_id: 2
ci_app_id: 3
required_checks:
  - {context: ci, integration_id: 3}
dependencies:
  enabled: false
  cooldown_days: 3
  class_check: dependency-class
product_traits:
  demo: {deploy_on_merge: false, required_checks_run_tests: true}
products:
  demo:
    allow:
      - {kind: test, dir: tests, recursive: true, extensions: [php]}
      - {kind: doc, path: README.md}
    deny_paths: [docs/spec.md]
    deny_names: [CLAUDE.md]
    deny_dirs: [.claude]
${candidate_paths}${categories}
EOF
}

commit_rules() {
    git -C "$ROOT" add scripts/factory/dark-rules.yaml
    git -C "$ROOT" commit -q --allow-empty -m "rules"
}

# a clean world: the fixture state, an empty ledger, no stop file, no call log
fresh() {
    cp "$FIXTURES/github.json" "$ROOT/fake/state.json"
    printf 'version: 1\nentries: []\n' > "$LEDGER"
    rm -f -- "${ROOT:?}/fake/calls.jsonl" "${ROOT:?}/fake/judge.log" "${ROOT:?}/fake/judge_hook" "${ROOT:?}/fake/checks_hook" "${ROOT:?}/fake/checks_hook.ran" "${ROOT:?}/fake/sent.json" "${STOP:?}" "${ROOT:?}/.work/dark/watched"
}

# state <python statements on the dict s>
state() {
    /usr/bin/python3 -I -c '
import json, sys
path = sys.argv[1]
s = json.load(open(path))
exec(sys.argv[2])
json.dump(s, open(path, "w"))' "$ROOT/fake/state.json" "$1"
}

# hook <shell text> — run by the fake judge, after it was asked, from the root
hook() {
    printf 'set -eu\n%s\n' "$1" > "$ROOT/fake/judge_hook"
}

dm() {
    run --separate-stderr "$MERGE" demo 14 "$@"
}

ds() {
    run --separate-stderr "$SAMPLE" "$@"
}

# field <key> — a field of the one JSON line on standard output
field() {
    /usr/bin/python3 -I -c '
import json, sys
value = json.loads(sys.argv[1])[sys.argv[2]]
print(value if isinstance(value, str) else json.dumps(value))' "$output" "$1"
}

show() {
    printf 'case: %s\nstatus: %s\nstdout: %s\nstderr: %s\n' "${1:-}" "$status" "$output" "${stderr:-}"
}

# expect <exit status> <outcome> [case name]
expect() {
    [ "$status" -eq "$1" ] || { show "${3:-}"; return 1; }
    [ "${#lines[@]}" -eq 1 ] || { show "${3:-}"; return 1; }
    [ "$(field outcome)" = "$2" ] || { show "${3:-}"; return 1; }
}

# count <METHOD> — calls of that method that reached the fake gh-factory
count() {
    [ -f "$ROOT/fake/calls.jsonl" ] || { echo 0; return 0; }
    /usr/bin/python3 -I -c '
import json, sys
print(sum(1 for line in open(sys.argv[1]) if json.loads(line)[4] == sys.argv[2]))' "$ROOT/fake/calls.jsonl" "$1"
}

no_write() {
    [ "$(count PUT)" -eq 0 ] || { show "${1:-} (a PUT was sent)"; return 1; }
    [ "$(count POST)" -eq 0 ] || { show "${1:-} (a POST was sent)"; return 1; }
}

# entries <python expression on the list e>
entries() {
    /usr/bin/python3 -I -c '
import sys, yaml
e = yaml.safe_load(open(sys.argv[1]))["entries"]
print(eval(sys.argv[2]))' "$LEDGER" "$1"
}

# seed <count> [python statements on the list e] — a ledger of n = 1..count
seed() {
    /usr/bin/python3 -I -c '
import sys, yaml
e = []
for n in range(1, int(sys.argv[2]) + 1):
    e.append(dict(n=n, project="demo", pr=100 + n, issue=200 + n, head_sha="a" * 40,
                  merge_sha=format(n, "040x"), merged_at="2026-12-01T00:00:00Z",
                  judged_at="2026-12-01T09:00:00+09:00", rules_commit="b" * 40,
                  sample="yes" if n == 1 else "pending", reported=None,
                  result="unread" if n == 1 else None, result_basis=None))
exec(sys.argv[3])
yaml.safe_dump({"version": 1, "entries": e}, open(sys.argv[1], "w"), sort_keys=False)' \
        "$LEDGER" "$1" "${2:-}"
}

ANSWERED='e[0].update(result="ok", result_basis="msg_1")'

merge_sha_is() {
    state "s['merge']['apply']['merge_commit_sha'] = '$1'"
}

closed() {
    # closed <number> <merged_at> <merger login>
    state "s['closed_pages'][0].append({'number': $1, 'merged_at': '$2'})
s['pulls']['$1'] = {'number': $1, 'merged': True, 'merged_by': {'login': '$3'}}"
}

# --- usage -------------------------------------------------------------------

@test "dark-merge: wrong usage exits 2, prints nothing on stdout and calls nothing" {
    for args in "" "demo" "demo 0" "demo 014" "demo x" "../demo 14" "demo 14 --force" \
                "--dry-run demo 14" "demo 14 --dry-run extra" "demo 1234567890"; do
        # shellcheck disable=SC2086
        run --separate-stderr "$MERGE" $args
        [ "$status" -eq 2 ] || { show "$args"; return 1; }
        [ -z "$output" ] || { show "$args"; return 1; }
    done
    [ ! -e "$ROOT/fake/calls.jsonl" ]
    [ ! -e "$ROOT/fake/judge.log" ]
}

@test "dark-merge: a project that is not a factory one, or unknown, is unreadable and nothing is written" {
    for project in plain nobody; do
        run --separate-stderr "$MERGE" "$project" 14
        expect 1 unreadable "$project"
        no_write "$project"
    done
}

# --- the passing run ---------------------------------------------------------

@test "dark-merge: a dark pull request is merged with exactly one PUT, recorded and labelled" {
    export SHOGUN_FACTORY_REGISTRY=/nonexistent
    dm
    expect 0 merged
    [ "$(field ledger_n)" = 1 ]
    [ "$(count PUT)" -eq 1 ]
    [ "$(count POST)" -eq 2 ]
    [ "$(cat "$ROOT/fake/judge.log")" = '["demo", "14"]' ]
    [ ! -e "$STOP" ]
    [ "$(entries 'len(e), e[0]["n"], e[0]["sample"], e[0]["result"], e[0]["pr"], e[0]["issue"]')" = "(1, 1, 'yes', 'unread', 14, 13)" ]
    [ "$(entries 'e[0]["head_sha"], e[0]["merge_sha"], e[0]["merged_at"]')" = "('$HEAD_SHA', '$MERGE_SHA', '2026-12-05T09:00:00Z')" ]
    [ "$(entries 'e[0]["judged_at"], e[0]["rules_commit"], e[0]["reported"], e[0]["result_basis"]')" = "('2026-12-05T18:00:00+09:00', '3333333333333333333333333333333333333333', None, None)" ]
    [ "$(entries 'list(e[0])')" = "['n', 'project', 'pr', 'issue', 'head_sha', 'merge_sha', 'merged_at', 'judged_at', 'rules_commit', 'sample', 'reported', 'result', 'result_basis', 'record_version', 'category', 'category_rules_commit']" ]
    [ "$(entries 'e[0]["record_version"], e[0]["category"]')" = "(2, 'tests_only')" ]
    [ "$(entries 'e[0]["category_rules_commit"]')" = "$(git -C "$ROOT" rev-parse HEAD)" ]
    [ "$(field category)" = tests_only ]
    [ "$(field notices)" = '["sample: demo #1 https://github.com/example-owner/demo-app/pull/14"]' ]
}

@test "dark-merge: the PUT carries the judged head, squash and a fixed commit title and message without any word of the pull request" {
    dm
    expect 0 merged
    /usr/bin/python3 -I -c '
import json, sys
calls = [json.loads(line) for line in open(sys.argv[1])]
put = [c for c in calls if c[4] == "PUT"]
assert len(put) == 1, put
expected = ["demo", "api", "--include", "--method", "PUT", "repos/example-owner/demo-app/pulls/14/merge",
            "-f", "sha=" + "1" * 40, "-f", "merge_method=squash",
            "-f", "commit_title=chore: merge contract #13 (#14)", "-f", "commit_message=Closes #13"]
assert put[0] == expected, put[0]
text = " ".join(put[0])
for word in ("MARK", "#999", "#998"):
    assert word not in text, word
order = [(c[4], c[5].replace("repos/example-owner/demo-app/", "").split("?")[0].split("...")[0]) for c in calls]
assert order == [("GET", "pulls"), ("GET", "compare/main"), ("GET", "pulls/14"), ("GET", "pulls/14/files"),
                 ("PUT", "pulls/14/merge"), ("GET", "pulls/14"),
                 ("GET", "git/commits/" + "2" * 40),
                 ("POST", "issues/14/labels"), ("POST", "issues/14/labels")], order
labels = [c[7] for c in calls if c[4] == "POST"]
assert labels == ["labels[]=dark", "labels[]=dark-sample"], labels
' "$ROOT/fake/calls.jsonl"
}

@test "dark-merge: --dry-run says would_merge and writes nothing at all" {
    before="$(cat "$LEDGER")"
    dm --dry-run
    expect 0 would_merge
    no_write
    [ "$(cat "$LEDGER")" = "$before" ]
    [ ! -e "$STOP" ]
    [ "$(field dry_run)" = true ]
    [ "$(field ledger_n)" = null ]
    [ "$(field category)" = tests_only ]
}

@test "dark-merge: the category follows the kinds of the changed paths and is recorded with the record version and the commit of the rules" {
    local name category code
    while IFS='|' read -r name category code; do
        [ -n "$name" ] || continue
        fresh
        state "$code"
        dm
        expect 0 merged "$name"
        [ "$(field category)" = "$category" ] || { show "$name"; return 1; }
        [ "$(entries 'len(e), e[0]["record_version"], e[0]["category"]')" = "(1, 2, '$category')" ] || { show "$name"; return 1; }
        [ "$(entries 'e[0]["category_rules_commit"]')" = "$(git -C "$ROOT" rev-parse HEAD)" ] || { show "$name"; return 1; }
        [ "$(count PUT)" -eq 1 ] || { show "$name"; return 1; }
        judge_reads_ledger
        ds verify demo
        [ "$status" -eq 0 ] || { show "$name"; return 1; }
    done <<'EOF'
one test file|tests_only|s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php'}]]
two test files, one in a subdirectory|tests_only|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'tests/A.php'}, {'filename': 'tests/Unit/Deep/B.php'}]]
the readme only|docs_only|s['files_pages'] = [[{'filename': 'README.md'}]]
a test and the readme|tests_and_docs|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php'}, {'filename': 'README.md'}]]
the readme first, then a test on a second page|tests_and_docs|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'README.md'}], [{'filename': 'tests/Unit/NewTest.php'}]]
EOF
}

@test "dark-merge: the names of the categories come from the rules, and a category that is added or renamed needs no change of the tools" {
    local variant expected
    for variant in renamed extra; do
        write_rules true "" "$variant"
        commit_rules
        fresh
        dm
        expect 0 merged "$variant"
        if [ "$variant" = renamed ]; then expected=unit_tests; else expected=tests_only; fi
        [ "$(field category)" = "$expected" ] || { show "$variant"; return 1; }
        [ "$(entries 'e[0]["category"], e[0]["category_rules_commit"]')" = "('$expected', '$(git -C "$ROOT" rev-parse HEAD)')" ] || { show "$variant"; return 1; }
        judge_reads_ledger
    done
    # the rules of the moment: a commit that renames a category is used by the next merge only
    write_rules
    commit_rules
    fresh
    dm
    expect 0 merged first
    first="$(git -C "$ROOT" rev-parse HEAD)"
    write_rules true "" renamed
    commit_rules
    state "s['pulls']['15'] = dict(s['pulls']['14'], number=15, merged=False)
s['judge']['object']['pr'] = 15"
    run --separate-stderr "$MERGE" demo 15
    expect 0 merged second
    [ "$(entries '[(x["category"], x["category_rules_commit"]) for x in e]')" = "[('tests_only', '$first'), ('unit_tests', '$(git -C "$ROOT" rev-parse HEAD)')]" ]
    [ "$first" != "$(git -C "$ROOT" rev-parse HEAD)" ]
}

@test "dark-merge: a pull request that fits no category, a category that is only a candidate, or rules without categories send no PUT" {
    local name variant code reason
    while IFS='|' read -r name variant code reason; do
        [ -n "$name" ] || continue
        write_rules true "" "$variant"
        commit_rules
        fresh
        state "$code"
        dm
        expect 1 stopped "$name"
        [[ "$(field reason)" == *"$reason"* ]] || { show "$name"; return 1; }
        no_write "$name"
        [ "$(field category)" = null ] || { show "$name"; return 1; }
        [ "$(entries 'len(e)')" = 0 ] || { show "$name"; return 1; }
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
    done <<'EOF'
the kinds fit no category|no_both|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php'}, {'filename': 'README.md'}]]|fit no category
no category at all|empty|pass|fit no category
a candidate category only|demoted|pass|candidate
a path of a candidate kind only|extra|s['files_pages'] = [[{'filename': 'config/app.yml'}]]|candidate
a candidate kind with a test|extra|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php'}, {'filename': 'config/app.yml'}]]|candidate
a kind that no category has|extra|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'README.md'}, {'filename': 'config/app.yml'}]]|fit no category
a path of no kind beside a candidate kind|extra|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'src/App.php'}, {'filename': 'config/app.yml'}]]|fit no category
EOF
}

# --- the flag and the stop file ----------------------------------------------

@test "dark-merge: a committed 'enabled: false' sends no PUT even when the judge says dark" {
    write_rules false
    commit_rules
    dm
    expect 1 stopped
    [[ "$(field reason)" == *"flag is off"* ]]
    no_write
}

@test "dark-merge: 'enabled: true' written only in the work tree sends no PUT" {
    write_rules false
    commit_rules
    write_rules true
    dm
    expect 1 stopped "uncommitted"
    [[ "$(field reason)" == *"committed"* ]]
    no_write "uncommitted"
    git -C "$ROOT" add scripts/factory/dark-rules.yaml
    dm
    expect 1 stopped "staged only"
    no_write "staged only"
}

@test "dark-merge: a work tree change hidden from git diff by assume-unchanged sends no PUT" {
    write_rules false
    commit_rules
    git -C "$ROOT" update-index --assume-unchanged scripts/factory/dark-rules.yaml
    write_rules true
    git -C "$ROOT" diff --quiet HEAD -- scripts/factory/dark-rules.yaml
    dm
    expect 1 stopped
    no_write
}

@test "dark-merge: an untracked rules file sends no PUT" {
    git -C "$ROOT" rm -q --cached scripts/factory/dark-rules.yaml
    git -C "$ROOT" commit -q -m "untrack"
    dm
    expect 1 stopped
    no_write
}

@test "dark-merge: a project that the rules do not list sends no PUT" {
    sed -i 's/^  demo:$/  other:/' "$RULES"
    commit_rules
    dm
    expect 1 stopped
    no_write
}

@test "dark-merge: a stop file of any kind sends no PUT and a link is not written through" {
    for kind in file directory link; do
        fresh
        mkdir -p "$ROOT/.work/dark"
        case "$kind" in
            file) echo stop > "$STOP" ;;
            directory) mkdir "$STOP" ;;
            link) ln -s "$BASE/elsewhere" "$STOP" ;;
        esac
        dm
        expect 1 stopped "$kind"
        no_write "$kind"
        [ ! -e "$BASE/elsewhere" ]
        [ "$kind" != directory ] || rmdir "$STOP"
    done
}

# --- the judge ---------------------------------------------------------------

@test "dark-merge: a judge that says not_dark or unreadable ends there and its object is passed on" {
    for verdict in not_dark unreadable; do
        fresh
        state "s['judge']['exit'] = 1
o = s['judge']['object']; o['result'] = '$verdict'; o['dark'] = False
o['checks'][0]['result'] = 'ng'"
        dm
        expect 1 "$verdict" "$verdict"
        no_write "$verdict"
        [[ "$(field reason)" == *G1* ]]
        [[ "$(field judge)" == *'"tool": "dark-judge"'* ]]
        [ ! -e "$STOP" ]
    done
}

@test "dark-merge: every departure from the judge's contract is unreadable and sends no PUT" {
    local name code
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        fresh
        state "import json
j = s['judge']; o = j['object']; line = json.dumps(o)
$code"
        dm
        expect 1 unreadable "$name"
        no_write "$name"
        [ "$(field judge)" = null ] || { show "$name"; return 1; }
    done <<'EOF'
exit 2|j['exit'] = 2
exit 5|j['exit'] = 5
two lines|j['raw'] = line + '\n' + line + '\n'
trailing blank line|j['raw'] = line + '\n\n'
no newline|j['raw'] = line
nothing|j['raw'] = ''
not json|j['raw'] = 'dark\n'
a list|j['raw'] = '[1]\n'
duplicate key|j['raw'] = line[:-1] + ', "dark": true}\n'
NaN|j['raw'] = line[:-1] + ', "extra": NaN}\n'
version text|o['version'] = '1'
version true|o['version'] = True
tool|o['tool'] = 'other'
project|o['project'] = 'other'
pr text|o['pr'] = '14'
pr other|o['pr'] = 15
result unknown|o['result'] = 'maybe'
dark text|o['dark'] = 'true'
exit 0 with not_dark|o['result'] = 'not_dark'; o['dark'] = False
exit 1 with dark|j['exit'] = 1
dark false with result dark|o['dark'] = False
checks missing|del o['checks']
id missing|del o['checks'][3]
id twice|o['checks'][3] = dict(o['checks'][4])
id extra|o['checks'].append({'id': 'G9', 'result': 'ok'})
one check ng|o['checks'][18]['result'] = 'ng'
one check unreadable|o['checks'][18]['result'] = 'unreadable'
reviewed_sha differs|o['reviewed_sha'] = '4' * 40
reviewed_sha null|o['reviewed_sha'] = None
head_sha upper case|o['head_sha'] = 'A' * 40; o['reviewed_sha'] = 'A' * 40
head_sha short|o['head_sha'] = '1' * 39; o['reviewed_sha'] = '1' * 39
rules_commit null|o['rules_commit'] = None
issue zero|o['issue'] = 0
issue true|o['issue'] = True
issue null|o['issue'] = None
base_ref other|o['base_ref'] = 'develop'
judged_at without offset|o['judged_at'] = '2026-12-05T18:00:00'
judged_at null|o['judged_at'] = None
EOF
}

@test "dark-merge: a missing judge is unreadable; an unknown extra field is read" {
    state "s['judge']['object']['extra'] = 1"
    dm --dry-run
    expect 0 would_merge
    rm -- "${ROOT:?}/scripts/factory/dark-judge"
    dm
    expect 1 unreadable
    no_write
}

# --- the last reads before the PUT -------------------------------------------

@test "dark-merge: what changes after the judging stops the PUT" {
    local name outcome text
    edit="/usr/bin/python3 -I -c 'import json
p = \"fake/state.json\"; s = json.load(open(p)); exec(open(\"fake/edit.py\").read()); json.dump(s, open(p, \"w\"))'"
    while IFS='|' read -r name outcome text; do
        [ -n "$name" ] || continue
        write_rules
        commit_rules
        fresh
        case "$text" in
            py:*) printf '%s\n' "${text#py:}" > "$ROOT/fake/edit.py"; hook "$edit" ;;
            *) hook "$text" ;;
        esac
        dm
        expect 1 "$outcome" "$name"
        no_write "$name"
        [ "$(cat "$ROOT/fake/judge.log" | wc -l)" -eq 1 ] || { show "$name"; return 1; }
    done <<'EOF'
stop file placed|stopped|mkdir -p .work/dark && echo stop > .work/dark/STOP
flag committed off|stopped|sed -i 's/^enabled: true/enabled: false/' scripts/factory/dark-rules.yaml && git add scripts/factory/dark-rules.yaml && git commit -q -m off
flag off in the work tree|stopped|sed -i 's/^enabled: true/enabled: false/' scripts/factory/dark-rules.yaml
rules broken|unreadable|echo 'enabled: true' >> scripts/factory/dark-rules.yaml
rules gone|unreadable|mv scripts/factory/dark-rules.yaml fake/moved-rules
behind by one|stopped|py:s["compare"] = {"behind_by": 1}
behind_by missing|unreadable|py:s["compare"] = {}
behind_by text|unreadable|py:s["compare"] = {"behind_by": "0"}
behind_by false|unreadable|py:s["compare"] = {"behind_by": False}
compare fails|unreadable|py:s["fail"] = ["^compare/"]
head moved|stopped|py:s["pulls"]["14"]["head"]["sha"] = "9" * 40
pull read fails|unreadable|py:s["fail"] = ["^pulls/14$"]
file outside the allowed paths|stopped|py:s["files_pages"] = [[{"filename": "src/App.php"}]]
file of a denied name|stopped|py:s["files_pages"] = [[{"filename": "tests/CLAUDE.md"}]]
file in a denied directory|stopped|py:s["files_pages"] = [[{"filename": "tests/.claude/NewTest.php"}]]
one file outside among allowed|stopped|py:s["pulls"]["14"]["changed_files"] = 2; s["files_pages"] = [[{"filename": "README.md"}, {"filename": "composer.json"}]]
no changed file|stopped|py:s["pulls"]["14"]["changed_files"] = 0; s["files_pages"] = [[]]
too many files|stopped|py:s["pulls"]["14"]["changed_files"] = 101
changed_files missing|stopped|py:del s["pulls"]["14"]["changed_files"]
changed_files text|stopped|py:s["pulls"]["14"]["changed_files"] = "1"
changed_files true|stopped|py:s["pulls"]["14"]["changed_files"] = True
file count differs|unreadable|py:s["pulls"]["14"]["changed_files"] = 2
same file twice|unreadable|py:s["pulls"]["14"]["changed_files"] = 2; s["files_pages"] = [[{"filename": "README.md"}, {"filename": "README.md"}]]
path with a dot dot|unreadable|py:s["files_pages"] = [[{"filename": "tests/../NewTest.php"}]]
path with an empty part|unreadable|py:s["files_pages"] = [[{"filename": "tests//NewTest.php"}]]
files body not a list|unreadable|py:s["files_pages"] = [{}]
file without a name|unreadable|py:s["files_pages"] = [[{"status": "added"}]]
file name not text|unreadable|py:s["files_pages"] = [[{"filename": 7}]]
files read fails|unreadable|py:s["fail"] = ["/files"]
a page that never ends|unreadable|py:s["files_pages"] = [[{"filename": "README.md"}]] * 21; s["pulls"]["14"]["changed_files"] = 21
EOF
}

# --- the strict reading of the rules -----------------------------------------

@test "dark-merge and dark-sample audit: a rules file with a refused form is unreadable, nothing is sent and no flag is cut" {
    local name code
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        rm -f -- "${RULES:?}"
        write_rules
        fresh
        /usr/bin/python3 -I -c '
import sys
path = sys.argv[1]
t = open(path).read()
exec(sys.argv[2])
open(path, "w").write(t)' "$RULES" "$code"
        commit_rules
        dm
        expect 1 unreadable "$name"
        no_write "$name"
        ds audit demo
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
    done <<'EOF'
duplicate key|t += 'enabled: true\n'
nested duplicate key|t = t.replace('  user_id: 1\n', '  user_id: 1\n  user_id: 1\n')
yes|t = t.replace('enabled: true', 'enabled: yes')
on|t = t.replace('enabled: true', 'enabled: on')
True|t = t.replace('enabled: true', 'enabled: True')
no product_traits|t = t.replace('product_traits:\n  demo: {deploy_on_merge: false, required_checks_run_tests: true}\n', '')
a trait missing|t = t.replace('deploy_on_merge: false, ', '')
a trait as text|t = t.replace('deploy_on_merge: false', 'deploy_on_merge: "false"')
a trait as a number|t = t.replace('required_checks_run_tests: true', 'required_checks_run_tests: 1')
anchor|t = t.replace('ci_app_id: 3', 'ci_app_id: &c 3')
alias|t = t.replace('ci_app_id: 3', 'ci_app_id: &c 3').replace('user_id: 1', 'user_id: *c')
merge key|t = t.replace('  user_id: 1\n', '  <<: {user_id: 1}\n')
two documents|t += '---\nversion: 1\n'
integer key|t += '1: x\n'
unknown key|t += 'extra: 1\n'
missing key|t = t.replace('daily_merge_limit: 5\n', '')
version text|t = t.replace('version: 1', 'version: "1"')
limit negative|t = t.replace('daily_merge_limit: 5', 'daily_merge_limit: -1')
limit bool|t = t.replace('daily_merge_limit: 5', 'daily_merge_limit: true')
audit_since without offset|t = t.replace('audit_since: ""', 'audit_since: "2026-12-05T00:00:00"')
product key missing|t = t.replace('    deny_dirs: [.claude]\n', '')
allow shape|t = t.replace('path: README.md', 'path: README.md, recursive: true')
extension with a dot|t = t.replace('[php]', '[.php]')
broken text|t += '  - [\n'
EOF
}

@test "dark-merge: a rules file that is a link or missing is unreadable" {
    mv "$RULES" "$ROOT/fake/real-rules"
    dm
    expect 1 unreadable missing
    ln -s "$ROOT/fake/real-rules" "$RULES"
    dm
    expect 1 unreadable link
    no_write
}

# --- the ledger --------------------------------------------------------------

@test "dark-merge: a broken ledger is unreadable, sends no PUT and is not recreated" {
    local name code before
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        fresh
        case "$code" in
            text:*) printf '%b' "${code#text:}" > "$LEDGER" ;;
            seed:*) seed 3 "${code#seed:}" ;;
        esac
        before="$(cat "$LEDGER")"
        dm
        expect 1 unreadable "$name"
        no_write "$name"
        [ ! -e "$ROOT/fake/judge.log" ] || { show "$name"; return 1; }
        [ "$(cat "$LEDGER")" = "$before" ] || { show "$name"; return 1; }
    done <<'EOF'
empty file|text:
duplicate key|text:version: 1\nversion: 1\nentries: []\n
yes|text:version: 1\nentries: yes\n
anchor|text:version: 1\nentries: &e []\n
alias|text:version: &v 1\nentries: [*v]\n
merge key|text:version: 1\nentries: []\n<<: {a: 1}\n
two documents|text:version: 1\nentries: []\n---\nversion: 1\n
unknown top key|text:version: 1\nentries: []\nextra: 1\n
version text|text:version: "1"\nentries: []\n
unquoted no|text:version: 1\nentries:\n- {n: 1, sample: no}\n
numbers with a gap|seed:e[2]["n"] = 4
numbers twice|seed:e[2]["n"] = 2
pull request twice|seed:e[2]["pr"] = e[1]["pr"]
field extra|seed:e[1]["extra"] = 1
field missing|seed:del e[1]["reported"]
pr true|seed:e[1]["pr"] = True
sha upper case|seed:e[1]["merge_sha"] = "A" * 40
judged_at null, not adopted|seed:e[1]["judged_at"] = None
rules_commit null, not adopted|seed:e[1]["rules_commit"] = None
adopted false|seed:e[1].update(adopted=False, adopted_at="2026-12-02T09:00:00+09:00", judged_at=None, rules_commit=None)
adopted text|seed:e[1].update(adopted="true", adopted_at="2026-12-02T09:00:00+09:00", judged_at=None, rules_commit=None)
adopted with judged_at|seed:e[1].update(adopted=True, adopted_at="2026-12-02T09:00:00+09:00", rules_commit=None)
adopted with rules_commit|seed:e[1].update(adopted=True, adopted_at="2026-12-02T09:00:00+09:00", judged_at=None)
adopted_at null|seed:e[1].update(adopted=True, adopted_at=None, judged_at=None, rules_commit=None)
adopted_at without offset|seed:e[1].update(adopted=True, adopted_at="2026-12-02T09:00:00", judged_at=None, rules_commit=None)
adopted without adopted_at|seed:e[1].update(adopted=True, judged_at=None, rules_commit=None)
adopted_at without adopted|seed:e[1].update(adopted_at="2026-12-02T09:00:00+09:00")
merged_at without Z|seed:e[1]["merged_at"] = "2026-12-01T00:00:00"
sample unknown|seed:e[1]["sample"] = "maybe"
result without sample|seed:e[1]["result"] = "unread"
sample without result|seed:e[1]["sample"] = "yes"
ok without basis|seed:e[0]["result"] = "ok"
basis with unread|seed:e[0]["result_basis"] = "msg_1"
record_version only|seed:e[1]["record_version"] = 2
record_version and category without a commit|seed:e[1].update(record_version=2, category="tests_only")
category and commit without record_version|seed:e[1].update(category="tests_only", category_rules_commit="c" * 40)
the commit only|seed:e[1]["category_rules_commit"] = "c" * 40
category null|seed:e[1].update(record_version=2, category=None, category_rules_commit="c" * 40)
category empty|seed:e[1].update(record_version=2, category="", category_rules_commit="c" * 40)
category with a capital|seed:e[1].update(record_version=2, category="Tests_only", category_rules_commit="c" * 40)
category with a hyphen|seed:e[1].update(record_version=2, category="tests-only", category_rules_commit="c" * 40)
category a list|seed:e[1].update(record_version=2, category=["tests_only"], category_rules_commit="c" * 40)
the mark outside_categories|seed:e[1].update(record_version=2, category="outside_categories", category_rules_commit="c" * 40)
the mark product_not_in_rules|seed:e[1].update(record_version=2, category="product_not_in_rules", category_rules_commit="c" * 40)
commit null|seed:e[1].update(record_version=2, category="tests_only", category_rules_commit=None)
commit short|seed:e[1].update(record_version=2, category="tests_only", category_rules_commit="c" * 39)
commit upper case|seed:e[1].update(record_version=2, category="tests_only", category_rules_commit="C" * 40)
record_version 1|seed:e[1].update(record_version=1, category="tests_only", category_rules_commit="c" * 40)
record_version 3|seed:e[1].update(record_version=3, category="tests_only", category_rules_commit="c" * 40)
record_version true|seed:e[1].update(record_version=True, category="tests_only", category_rules_commit="c" * 40)
record_version text|seed:e[1].update(record_version="2", category="tests_only", category_rules_commit="c" * 40)
record_version null|seed:e[1].update(record_version=None, category="tests_only", category_rules_commit="c" * 40)
an older entry after a version 2 one|seed:e[1].update(record_version=2, category="tests_only", category_rules_commit="c" * 40)
the last entry of version 2 without a commit|seed:e[2].update(record_version=2, category="tests_only")
EOF
    mv "$LEDGER" "$ROOT/fake/real-ledger"
    dm
    expect 1 unreadable missing
    [ ! -e "$LEDGER" ]
    printf 'version: 1\nentries: []\n' > "$ROOT/fake/real-ledger"
    ln -s "$ROOT/fake/real-ledger" "$LEDGER"
    dm
    expect 1 unreadable link
    no_write
}

@test "dark-merge: a pull request already in the ledger, or a sampling that does not recompute, sends no PUT" {
    seed 3 'e[2]["pr"] = 14'
    dm
    expect 1 stopped recorded
    no_write recorded
    fresh
    seed 3 'e[1]["sample"] = "no"'
    dm
    expect 1 stopped tampered
    no_write tampered
}

@test "dark-merge: a held lock stops the run before anything is called" {
    mkdir -p "$ROOT/.work/dark"
    run --separate-stderr flock -n "$ROOT/.work/dark/lock" "$MERGE" demo 14
    expect 1 stopped
    [[ "$(field reason)" == *lock* ]]
    [ ! -e "$ROOT/fake/calls.jsonl" ]
    run --separate-stderr flock -n "$ROOT/.work/dark/lock" "$SAMPLE" audit demo
    [ "$status" -eq 1 ]
    [ ! -e "$ROOT/fake/calls.jsonl" ]
}

# --- what comes back from the PUT --------------------------------------------

@test "dark-merge: a 4xx with an unmerged read back is rejected, not retried, and cuts no flag" {
    for status_line in "405 Method Not Allowed" "409 Conflict" "422 Unprocessable Entity" "403 Forbidden"; do
        fresh
        state "s['merge'].update(status='$status_line', exit=1, body={'message': 'no'}, apply=None)"
        before="$(cat "$LEDGER")"
        dm
        expect 1 rejected "$status_line"
        [ "$(count PUT)" -eq 1 ] || { show "$status_line"; return 1; }
        [ "$(count POST)" -eq 0 ] || { show "$status_line"; return 1; }
        [ ! -e "$STOP" ] || { show "$status_line"; return 1; }
        [ "$(cat "$LEDGER")" = "$before" ] || { show "$status_line"; return 1; }
    done
}

@test "dark-merge: every unclear result of the PUT is uncertain: exit 3, flag cut, one PUT, nothing recorded" {
    local name code before
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        fresh
        state "m = s['merge']; a = m['apply']
$code"
        before="$(cat "$LEDGER")"
        dm
        expect 3 uncertain "$name"
        [ "$(count PUT)" -eq 1 ] || { show "$name"; return 1; }
        [ "$(count POST)" -eq 0 ] || { show "$name"; return 1; }
        [ -f "$STOP" ] || { show "$name"; return 1; }
        [[ "$stderr" == *"the merge call was sent"* ]] || { show "$name"; return 1; }
        [[ "$(field notices)" == *"the flag was cut"* ]] || { show "$name"; return 1; }
        [ "$(cat "$LEDGER")" = "$before" ] || { show "$name"; return 1; }
    done <<'EOF'
5xx|m.update(status='502 Bad Gateway', exit=1, apply=None)
200 but unmerged|m['apply'] = None
nothing came back and unmerged|m.update(status=None, apply=None)
read back fails|m['fail_after'] = ['^pulls/14$']
405 and read back fails|m.update(status='405 Method Not Allowed', exit=1, apply=None, fail_after=['^pulls/14$'])
merged by someone else|a['merged_by'] = {'login': 'example-approver'}
409 and merged by someone else|m.update(status='409 Conflict', exit=1); a['merged_by'] = {'login': 'example-approver'}
another head merged|a['head'] = {'sha': '4' * 40}
no merge_commit_sha|a['merge_commit_sha'] = None
no merged_at|a['merged_at'] = None
EOF
}

@test "dark-merge: when the read back shows the app merged the judged head, it is merged whatever the PUT said" {
    for status_line in none "405 Method Not Allowed"; do
        fresh
        if [ "$status_line" = none ]; then
            state "s['merge']['status'] = None"
        else
            state "s['merge'].update(status='$status_line', exit=1)"
        fi
        dm
        expect 0 merged "$status_line"
        [ "$(count PUT)" -eq 1 ]
        [ "$(entries 'len(e)')" = 1 ]
    done
}

@test "dark-merge: a ledger that cannot be written after the merge is uncertain" {
    [ "$(id -u)" -ne 0 ]
    chmod u-w "$ROOT/mandate"
    dm
    chmod u+w "$ROOT/mandate"
    expect 3 uncertain
    [ "$(count PUT)" -eq 1 ]
    [ -f "$STOP" ]
    [ "$(entries 'len(e)')" = 0 ]
    [[ "$stderr" == *"the merge call was sent"* ]]
}

@test "dark-merge: a label that cannot be added is a notice and the exit stays 0" {
    state "s['labels_status'] = '422 Unprocessable Entity'"
    dm
    expect 0 merged
    [[ "$(field notices)" == *"label: could not add 'dark' to demo PR #14"* ]]
    [[ "$(field notices)" == *"label: could not add 'dark-sample' to demo PR #14"* ]]
    [ ! -e "$STOP" ]
    [ "$(entries 'len(e)')" = 1 ]
}

# --- the words of the merge commit -------------------------------------------

@test "merge commit: the fixed title with the one closing reference, other words beside it, cuts no flag" {
    local name code
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        fresh
        state "t = 'chore: merge contract #13 (#14)'
$code"
        dm
        expect 0 merged "$name"
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
        [ "$(entries 'len(e)')" = 1 ] || { show "$name"; return 1; }
        [[ "$(field notices)" != *"uncertain:"* ]] || { show "$name"; return 1; }
        grep -q "git/commits/$MERGE_SHA\"" "$ROOT/fake/calls.jsonl" || { show "$name"; return 1; }
    done <<'EOF'
as sent|pass
trailing newline|s['commit'] = {'message': t + '\n\nCloses #13\n'}
plain words appended|s['commit'] = {'message': t + '\n\n* add a test (see #999)\n* prefix #998 and a fixture\n\nCloses #13\n\nCo-authored-by: someone <someone@example.invalid>'}
EOF
}

@test "merge commit: another title, another closing reference or an unreadable commit cuts the flag, exit 3, one notice, the merge stays recorded" {
    local name why code
    while IFS='|' read -r name why code; do
        [ -n "$name" ] || continue
        fresh
        state "t = 'chore: merge contract #13 (#14)'
ok = t + '\n\nCloses #13'
def m(text): s['commit'] = {'message': text}
$code"
        dm
        expect 3 uncertain "$name"
        [ -f "$STOP" ] || { show "$name"; return 1; }
        [ "$(wc -l < "$STOP")" -eq 1 ] || { show "$name"; return 1; }
        [ "$(count PUT)" -eq 1 ] || { show "$name"; return 1; }
        [ "$(count POST)" -eq 2 ] || { show "$name"; return 1; }
        [ "$(field ledger_n)" = 1 ] || { show "$name"; return 1; }
        [ "$(entries 'len(e), e[0]["merge_sha"]')" = "(1, '$MERGE_SHA')" ] || { show "$name"; return 1; }
        [[ "$(field reason)" == "merged and recorded, but "*"$why"* ]] || { show "$name"; return 1; }
        [[ "$stderr" == *"the merge call was sent"* ]] || { show "$name"; return 1; }
        /usr/bin/python3 -I -c '
import json, sys
notices = json.loads(sys.argv[1])["notices"]
hits = [n for n in notices if n.startswith("uncertain:")]
assert len(hits) == 1, notices
for part in ("demo PR #14", "/pull/14", sys.argv[2], "see whether an issue outside the check was closed", "the flag was cut"):
    assert part in hits[0], (part, hits[0])
' "$output" "$why" || { show "$name"; return 1; }
    done <<'EOF'
title of the pull request|title is not the fixed one|m('TITLE-MARK (#14)\n\nCloses #13')
title with a suffix|title is not the fixed one|m(t + ' closes #999\n\nCloses #13')
title of another issue|title is not the fixed one|m('chore: merge contract #12 (#14)\n\nCloses #13')
appended close|body does not close|m(t + '\n\n* close #999\n\nCloses #13')
appended closes|body does not close|m(ok + '\ncloses #999')
appended closed|body does not close|m(ok + '\nClosed #999')
appended fix|body does not close|m(ok + '\nfix #999')
appended fixes with a colon|body does not close|m(ok + '\nFixes: #999')
appended fixed|body does not close|m(ok + '\nFIXED #999')
appended resolve|body does not close|m(ok + '\nresolve #999')
appended resolves|body does not close|m(ok + '\nresolves other-owner/other-repo#999')
appended resolved by url|body does not close|m(ok + '\nresolved https://github.com/example-owner/demo-app/issues/999')
appended in parentheses|body does not close|m(ok + '\nfixes (#999)')
appended in square brackets|body does not close|m(ok + '\nfixes [#999]')
appended in angle brackets|body does not close|m(ok + '\nCloses: <other-owner/other-repo#999>')
appended after an underscore|body does not close|m(ok + '\ntest_fix #999')
appended any url|body does not close|m(ok + '\nfix: https://example.com/page')
appended url in parentheses|body does not close|m(ok + '\nresolves (https://docs.example.org/x)')
reference on the next line|body does not close|m(ok + '\nfixes\n#999')
the judged one twice|body does not close|m(ok + '\n\nCloses #13')
another number only|body does not close|m(t + '\n\nCloses #130')
no closing reference|body does not close|m(t)
other letters for the judged one|body does not close|m(t + '\n\ncloses #13')
read fails|cannot be read|s['merge']['fail_after'] = ['^git/commits/']
another sha served|cannot be read|s['commit'] = {'sha': '4' * 40}
no message|cannot be read|s['commit'] = {'message': None}
EOF
}

@test "conditions and rules: dark-merge waits for the ids of dark-judge, and both readers take the shipped rules" {
    /usr/bin/python3 -I -c '
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module
judge = load("dark_judge", sys.argv[1])
merge = load("dark_merge", sys.argv[2])
sample = load("dark_sample", sys.argv[3])
assert judge.CHECK_IDS == merge.CHECK_IDS, (judge.CHECK_IDS, merge.CHECK_IDS)
# a judge that knows the dependency conditions names the same ones
assert judge.DEP_CHECK_IDS == merge.DEP_CHECK_IDS == ("D1", "D2", "D3", "D4", "D5", "D6", "D7")
# with nothing to read, none of these conditions holds (a placeholder that passes would)
for name in ("D5", "D6", "D7"):
    assert judge.Judge("demo", 5).evaluate(name)[0] != "ok", name
assert judge.TRAIT_KEYS == sample.TRAIT_KEYS
rules = judge.strict_yaml(open(sys.argv[4], encoding="utf-8").read())
judge.check_rules(rules)
sample.check_rules(rules)
assert rules["product_traits"]["peak-sim"] == {"deploy_on_merge": False, "required_checks_run_tests": True}
' "$REPO/scripts/factory/dark-judge" "$REPO/scripts/factory/dark-merge" "$REPO/scripts/factory/dark-sample" \
        "$REPO/scripts/factory/dark-rules.yaml"
}

@test "closing words: dark-judge and dark-sample hold one pattern and read the same forms" {
    /usr/bin/python3 -I -c '
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module
judge = load("dark_judge", sys.argv[1]).CLOSING_RE
back = load("dark_sample", sys.argv[2]).CLOSING_RE
assert (judge.pattern, judge.flags) == (back.pattern, back.flags), (judge.pattern, back.pattern)
closing = ["Closes #7", "closes#7", "FIXED: #7", "fix :  #7", "resolves owner/repo#3", "close GH-3",
           "fixes (#12)", "fixes [#12]", "fixes <#12>", "fixes ( #12", "test_fix #12", "_closes (GH-3)",
           "fix: https://example.com/page", "fixes http://docs.example.org/x",
           "resolved https://github.com/owner/repo/issues/9", "fixes <https://github.com/owner/repo/pull/9>",
           "fixes\n#9"]
other = ["fix: correct the sum", "prefix #3", "the suffixes #4", "fix2 #5", "see #7",
         "* fix: handle #12 rows", "see https://example.com/page"]
for text in closing:
    assert judge.search(text) and back.search(text), text
for text in other:
    assert not judge.search(text) and not back.search(text), text
' "$REPO/scripts/factory/dark-judge" "$REPO/scripts/factory/dark-sample"
}

@test "ledger: a new entry needs the record version, a category of the right form and the commit of the rules; an older entry reads as unknown and the order of versions is kept" {
    /usr/bin/python3 -I -c '
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("dark_sample", sys.argv[1])
lib = importlib.util.module_from_spec(importlib.util.spec_from_loader("dark_sample", loader))
loader.exec_module(lib)
fields = dict(project="demo", pr=14, issue=13, head_sha="1" * 40, merge_sha="2" * 40,
              merged_at="2026-12-05T09:00:00Z", judged_at="2026-12-05T18:00:00+09:00", rules_commit="3" * 40)
good = {"record_version": 2, "category": "tests_only", "category_rules_commit": "4" * 40}
refused = [{}, {"record_version": 2}, {"category": "tests_only"}, {"category_rules_commit": "4" * 40},
           {"record_version": 2, "category": "tests_only"},
           dict(good, category=None), dict(good, category=""), dict(good, category="Tests_Only"),
           dict(good, category="tests-only"), dict(good, category=["tests_only"]),
           dict(good, category="outside_categories"), dict(good, category="product_not_in_rules"),
           dict(good, category_rules_commit=None), dict(good, category_rules_commit="4" * 39),
           dict(good, category_rules_commit="4" * 41), dict(good, category_rules_commit="F" * 40),
           dict(good, record_version=1), dict(good, record_version=3), dict(good, record_version=True),
           dict(good, record_version="2"), dict(good, record_version=2.0), dict(good, record_version=None)]
for extra in refused:
    try:
        lib.add_entry([], dict(fields, **extra))
    except lib.Unreadable:
        continue
    raise SystemExit("a new entry was accepted: %r" % (extra,))
# the names are not a list of the tools: any name of the right form is taken
for category in ("tests_only", "unit_tests", "a", "config_only", "x1_y2"):
    entries, entry, _, _ = lib.add_entry([], {**fields, **good, "category": category})
    assert entry["category"] == category and lib.entry_category(entry) == category
    lib.check_ledger({"version": 1, "entries": entries})
# the reader refuses what the writer refuses: a version 2 entry without the fields
for key in ("category", "category_rules_commit"):
    broken = dict(entry)
    del broken[key]
    try:
        lib.check_ledger({"version": 1, "entries": [broken]})
    except lib.Unreadable:
        continue
    raise SystemExit("a bad entry was read")
# an older entry has none of the three: it reads as unknown, and is read as it is
old = {key: value for key, value in entry.items() if key not in good}
assert lib.entry_category(old) == "unknown"
lib.check_ledger({"version": 1, "entries": [old]})
# older first, then version 2: fine. Version 2 first, then an older one: refused
newer, _, _, _ = lib.add_entry([old], {**fields, **good, "pr": 15, "category": "docs_only"})
lib.check_ledger({"version": 1, "entries": newer})
assert "category" not in newer[0] and newer[1]["category"] == "docs_only"
later = dict(old, n=2, pr=15, sample="no", result=None)
try:
    lib.check_ledger({"version": 1, "entries": [entry, later]})
except lib.Unreadable:
    pass
else:
    raise SystemExit("an older entry after a version 2 one was read")
' "$REPO/scripts/factory/dark-sample"
}

@test "dark-merge: a merge into a ledger of older entries appends a version 2 entry and rewrites no older one; verify, audit and dark-judge read the mixed ledger" {
    seed 3
    before="$(entries 'e[:3]')"
    dm
    expect 0 merged
    [ "$(entries 'e[:3]')" = "$before" ]
    [ "$(entries 'len(e), [("category" in x) for x in e], [("record_version" in x) for x in e]')" = "(4, [False, False, False, True], [False, False, False, True])" ]
    [ "$(entries 'e[3]["n"], e[3]["record_version"], e[3]["category"]')" = "(4, 2, 'tests_only')" ]
    ds verify demo
    [ "$status" -eq 0 ] || { show verify; return 1; }
    ds audit demo
    [ "$status" -eq 0 ] || { show audit; return 1; }
    judge_reads_ledger
}

@test "ledger record and categories: dark-judge and dark-sample hold the same record values and load the one dark_category.py" {
    /usr/bin/python3 -I -c '
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module
judge = load("dark_judge", sys.argv[1])
sample = load("dark_sample", sys.argv[2])
assert judge.RECORD_VERSION == sample.RECORD_VERSION == 2
assert judge.RECORD_KEYS == set(sample.RECORD_KEYS) == {"record_version", "category", "category_rules_commit"}
# both tools load the same file, and the kinds of the paths are read by that file only
assert judge.dark_category.__file__ == sample.dark_category.__file__ == sys.argv[3]
assert judge.path_kind is judge.dark_category.path_kind
assert not hasattr(sample, "path_kind")
rules = judge.strict_yaml(open(sys.argv[4], encoding="utf-8").read())
judge.check_rules(rules)
sample.check_rules(rules)
# a rules file in the form of the tools passes both readers, a broken category stops both
for broken in ({"categories": None}, {"categories": [{"name": "x", "dark": True, "kinds": ["nothing"]}]},
               {"categories": [{"name": "outside_categories", "dark": False, "kinds": ["test"]}]}):
    bad = dict(rules, **broken)
    for check, unreadable in ((judge.check_rules, judge.Unread), (sample.check_rules, sample.Unreadable)):
        try:
            check(bad)
        except unreadable:
            continue
        raise SystemExit("a broken category was read: %r" % (broken,))
' "$REPO/scripts/factory/dark-judge" "$REPO/scripts/factory/dark-sample" "$REPO/scripts/factory/dark_category.py" \
        "$REPO/scripts/factory/dark-rules.yaml"
}

@test "merge commit: the flag is cut even when the ledger cannot be written" {
    [ "$(id -u)" -ne 0 ]
    state "s['commit'] = {'message': 'TITLE-MARK'}"
    chmod u-w "$ROOT/mandate"
    dm
    chmod u+w "$ROOT/mandate"
    expect 3 uncertain
    [ -f "$STOP" ]
    [[ "$(field notices)" == *"see whether an issue outside the check was closed"* ]]
    [[ "$(field notices)" == *"the outcome is not recorded"* ]]
}

# --- sampling ----------------------------------------------------------------

@test "sampling: the reference value of the contract (n=2..11 gives position 5, n=7)" {
    run /usr/bin/python3 -I -c '
import hashlib
digest = hashlib.sha256("".join(format(n, "040x") for n in range(2, 12)).encode()).hexdigest()
print(digest, int(digest, 16) % 10)'
    [ "$output" = "efa1c3ea557c8a068617ac11897c17fd774d15261a2fa2f0203ecb604fda6c75 5" ]
    seed 10 "$ANSWERED"
    merge_sha_is "$(printf '%040x' 11)"
    dm
    expect 0 merged
    [ "$(field ledger_n)" = 11 ]
    [ "$(entries '[x["n"] for x in e if x["sample"] == "yes"]')" = "[1, 7]" ]
    [ "$(entries '[x["n"] for x in e if x["sample"] == "no"]')" = "[2, 3, 4, 5, 6, 8, 9, 10, 11]" ]
    [ "$(entries 'e[6]["result"], e[10]["result"]')" = "('unread', None)" ]
    [ "$(field notices)" = '["sample: demo #7 https://github.com/example-owner/demo-app/pull/107"]' ]
    [ ! -e "$STOP" ]
    grep -q '"repos/example-owner/demo-app/issues/107/labels", "-f", "labels\[\]=dark-sample"' "$ROOT/fake/calls.jsonl"
    grep -q '"repos/example-owner/demo-app/issues/14/labels", "-f", "labels\[\]=dark"' "$ROOT/fake/calls.jsonl"
    [ "$(count POST)" -eq 2 ]
    ds verify demo
    [ "$status" -eq 0 ] || { show verify; return 1; }
}

@test "sampling: the new entry itself can be the one drawn" {
    seed 10 "$ANSWERED"
    sha="$(/usr/bin/python3 -I -c '
import hashlib
head = "".join(format(n, "040x") for n in range(2, 11))
for i in range(1000):
    sha = format(i, "040x")
    if int(hashlib.sha256((head + sha).encode()).hexdigest(), 16) % 10 == 9:
        print(sha); break')"
    merge_sha_is "$sha"
    dm
    expect 0 merged
    [ "$(entries '[x["n"] for x in e if x["sample"] == "yes"], e[10]["result"]')" = "([1, 11], 'unread')" ]
    [[ "$(field notices)" == *"sample: demo #11 https://github.com/example-owner/demo-app/pull/14"* ]]
}

@test "sampling: before a group is full the entry stays pending, and after it the next one is pending" {
    seed 1
    dm
    expect 0 merged second
    [ "$(entries 'e[1]["n"], e[1]["sample"], e[1]["result"]')" = "(2, 'pending', None)" ]
    [ "$(field notices)" = '[]' ]
    [ "$(count POST)" -eq 1 ]
    [ ! -e "$STOP" ]
    fresh
    seed 11 "$ANSWERED
for x in e[1:]: x['sample'] = 'no'
e[6].update(sample='yes', result='unread')"
    dm
    expect 0 merged twelfth
    [ "$(entries 'e[11]["n"], e[11]["sample"]')" = "(12, 'pending')" ]
    [ ! -e "$STOP" ]
}

@test "sampling: an unread sample left at the next draw cuts the flag with one notice, and the merge stays recorded" {
    seed 10
    merge_sha_is "$(printf '%040x' 11)"
    dm
    expect 0 merged
    [ -f "$STOP" ]
    [ "$(wc -l < "$STOP")" -eq 1 ]
    [[ "$(field notices)" == *"unread samples (#1)"*"the flag was cut"* ]]
    [ "$(entries 'len(e), e[0]["result"], e[6]["result"]')" = "(11, 'unread', 'unread')" ]
    fresh_calls="$(count PUT)"
    state "s['pulls']['15'] = dict(s['pulls']['14'], number=15, merged=False)
s['judge']['object']['pr'] = 15"
    run --separate-stderr "$MERGE" demo 15
    expect 1 stopped "after the cut"
    [ "$(count PUT)" -eq "$fresh_calls" ]
}

# --- the watch on merges outside the ledger ----------------------------------

@test "audit in dark-merge: a merge by the app that the ledger lacks cuts the flag before the judge is asked" {
    closed 3 2026-12-01T00:00:00Z "demo-factory-bot[bot]"
    dm
    expect 1 stopped
    no_write
    [ -f "$STOP" ]
    grep -q '#3' "$STOP"
    [[ "$(field notices)" == *"https://github.com/example-owner/demo-app/pull/3"* ]]
    [ ! -e "$ROOT/fake/judge.log" ]
}

@test "audit in dark-merge: with --dry-run the same finding writes no stop file" {
    closed 3 2026-12-01T00:00:00Z "demo-factory-bot[bot]"
    dm --dry-run
    expect 1 stopped
    no_write
    [ ! -e "$STOP" ]
    [[ "$(field notices)" == *"pull/3"* ]]
}

@test "audit in dark-merge: merges by people, unmerged, recorded and older ones pass" {
    closed 3 2026-12-01T00:00:00Z "example-approver"
    state "s['closed_pages'][0].append({'number': 4, 'merged_at': None})"
    closed 101 2026-12-01T00:00:00Z "demo-factory-bot[bot]"
    closed 5 2026-11-01T00:00:00Z "demo-factory-bot[bot]"
    seed 1
    write_rules true 2026-11-02T00:00:00+09:00
    commit_rules
    dm --dry-run
    expect 0 would_merge
    ! grep -qE 'pulls/(4|5|101)"' "$ROOT/fake/calls.jsonl" || false
    write_rules true 2026-11-01T09:00:00+09:00
    commit_rules
    dm --dry-run
    expect 1 stopped "a merge at the very time of audit_since"
}

@test "audit: a number that the ledger holds for another product is no record of this product's merge" {
    closed 101 2026-12-01T00:00:00Z "demo-factory-bot[bot]"
    seed 1 "e[0].update(project='other')"
    ds audit demo
    [ "$status" -eq 1 ] || { show; return 1; }
    [[ "$output" == *"demo PR #101 "*"not in the ledger"* ]] || { show; return 1; }
    [ -f "$STOP" ] || { show; return 1; }
}

@test "dark-merge: a stop file that cannot be looked for counts as in place" {
    hook 'mkdir -p .work/dark; chmod 600 .work/dark'
    dm
    chmod 700 "$ROOT/.work/dark"
    expect 1 stopped || return 1
    [[ "$(field reason)" == *"stop file"* ]] || { show; return 1; }
    no_write
}

@test "audit in dark-merge: a read that fails sends no PUT and cuts no flag" {
    local name code
    while IFS='|' read -r name code; do
        [ -n "$name" ] || continue
        fresh
        state "$code"
        dm
        expect 1 unreadable "$name"
        no_write "$name"
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
        [ ! -e "$ROOT/fake/judge.log" ] || { show "$name"; return 1; }
    done <<'EOF'
list fails|s['fail'] = ['state=closed']
next never ends|s['endless'] = True
not a list|s['closed_pages'] = [{}]
item without merged_at|s['closed_pages'] = [[{'number': 3}]]
detail fails|s['closed_pages'] = [[{'number': 3, 'merged_at': '2026-12-01T00:00:00Z'}]]
merger unknown|s['closed_pages'] = [[{'number': 3, 'merged_at': '2026-12-01T00:00:00Z'}]]; s['pulls']['3'] = {'number': 3, 'merged_by': None}
EOF
}

# --- dark-sample -------------------------------------------------------------

@test "dark-sample: wrong usage exits 2 and writes nothing" {
    seed 1
    before="$(cat "$LEDGER")"
    for args in "" "audit" "result demo 1 ok" "result demo 0 ok msg" "result demo 1 maybe msg" \
                "result demo 1 ok bad/id" "reported demo 1" "reported demo x lr" "audit demo extra" \
                "adopt demo" "adopt demo 0" "adopt demo 014" "adopt demo x" "adopt demo 14 extra" \
                "adopt ../demo 14" "verify ../demo" "other demo"; do
        # shellcheck disable=SC2086
        run --separate-stderr "$SAMPLE" $args
        [ "$status" -eq 2 ] || { show "$args"; return 1; }
        [ -z "$output" ] || { show "$args"; return 1; }
    done
    run --separate-stderr "$SAMPLE" result demo 1 ok "$(printf 'a%.0s' {1..81})"
    [ "$status" -eq 2 ]
    [ "$(cat "$LEDGER")" = "$before" ]
    [ ! -e "$STOP" ]
}

@test "dark-sample result: ok is recorded once, is never rewritten, and only for a sampled entry" {
    seed 2
    ds result demo 1 ok msg_1
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "$(entries 'e[0]["result"], e[0]["result_basis"]')" = "('ok', 'msg_1')" ]
    [ ! -e "$STOP" ]
    before="$(cat "$LEDGER")"
    for args in "demo 1 ng msg_2" "demo 1 ok msg_2" "demo 2 ok msg_2" "demo 9 ok msg_2" "other 1 ok msg_2"; do
        # shellcheck disable=SC2086
        ds result $args
        [ "$status" -eq 1 ] || { show "$args"; return 1; }
    done
    [ "$(cat "$LEDGER")" = "$before" ]
    [ ! -e "$STOP" ]
}

@test "dark-sample result: ng is recorded and cuts the flag" {
    seed 1
    ds result demo 1 ng msg_9
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "$(entries 'e[0]["result"], e[0]["result_basis"]')" = "('ng', 'msg_9')" ]
    [ -f "$STOP" ]
    [[ "$output" == *"the flag was cut"* ]]
}

@test "dark-sample reported: the lord report id is written once, for a sampled entry" {
    seed 2
    ds reported demo 1 lr_20261205_000000_abcd
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "$(entries 'e[0]["reported"], e[0]["result"]')" = "('lr_20261205_000000_abcd', 'unread')" ]
    before="$(cat "$LEDGER")"
    ds reported demo 1 lr_other
    [ "$status" -eq 1 ]
    ds reported demo 2 lr_other
    [ "$status" -eq 1 ]
    [ "$(cat "$LEDGER")" = "$before" ]
    [ ! -e "$STOP" ]
}

@test "dark-sample audit: clean exits 0; a finding on a later page cuts the flag; a failed read cuts nothing" {
    ds audit demo
    [ "$status" -eq 0 ] || { show clean; return 1; }
    [ ! -e "$STOP" ]
    state "s['closed_pages'] = [[], [{'number': 3, 'merged_at': '2026-12-01T00:00:00Z'}]]
s['pulls']['3'] = {'number': 3, 'merged_by': {'login': 'demo-factory-bot[bot]'}}"
    ds audit demo
    [ "$status" -eq 1 ] || { show found; return 1; }
    [ -f "$STOP" ]
    [[ "$output" == *"audit: demo PR #3 https://github.com/example-owner/demo-app/pull/3"* ]]
    fresh
    state "s['fail'] = ['state=closed']"
    ds audit demo
    [ "$status" -eq 1 ] || { show unreadable; return 1; }
    [ ! -e "$STOP" ]
    no_write
}

@test "dark-sample audit: what was found counts even when another detail cannot be read" {
    state "s['closed_pages'] = [[{'number': 2, 'merged_at': '2026-12-01T00:00:00Z'}, {'number': 3, 'merged_at': '2026-12-01T00:00:00Z'}]]
s['pulls']['3'] = {'number': 3, 'merged_by': {'login': 'demo-factory-bot[bot]'}}"
    ds audit demo
    [ "$status" -eq 1 ]
    [ -f "$STOP" ]
    [[ "$output" == *"PR #3"* ]]
}

@test "dark-sample audit: a rules file that is not the committed one stops it before any call and cuts no flag" {
    closed 3 2026-12-01T00:00:00Z "demo-factory-bot[bot]"
    refused() {
        ds audit demo
        [ "$status" -eq 1 ] || { show "$1"; return 1; }
        [ -z "$output" ] || { show "$1"; return 1; }
        [[ "$stderr" == *"ERROR:"*"$2"* ]] || { show "$1"; return 1; }
        [ ! -e "$STOP" ] || { show "$1"; return 1; }
        [ ! -e "$ROOT/fake/calls.jsonl" ] || { show "$1"; return 1; }
    }
    write_rules true 2027-01-01T00:00:00+09:00
    refused "work tree only" committed
    git -C "$ROOT" add scripts/factory/dark-rules.yaml
    refused "staged only" committed
    write_rules
    commit_rules
    git -C "$ROOT" update-index --assume-unchanged scripts/factory/dark-rules.yaml
    write_rules true 2027-01-01T00:00:00+09:00
    git -C "$ROOT" diff --quiet HEAD -- scripts/factory/dark-rules.yaml
    refused "assume-unchanged" "differs from the version in HEAD"
    git -C "$ROOT" update-index --no-assume-unchanged scripts/factory/dark-rules.yaml
    git -C "$ROOT" checkout -q HEAD -- scripts/factory/dark-rules.yaml
    git -C "$ROOT" rm -q --cached scripts/factory/dark-rules.yaml
    git -C "$ROOT" commit -q -m "untrack"
    refused "untracked" committed
}

@test "dark-sample verify: matching exits 0, a moved sample or a broken ledger exits 1, and nothing is written" {
    seed 11 "for x in e[1:]: x['sample'] = 'no'
e[6].update(sample='yes', result='unread')"
    before="$(cat "$LEDGER")"
    ds verify demo
    [ "$status" -eq 0 ] || { show match; return 1; }
    [ "$(cat "$LEDGER")" = "$before" ]
    seed 11 "for x in e[1:]: x['sample'] = 'no'
e[7].update(sample='yes', result='unread')"
    before="$(cat "$LEDGER")"
    ds verify demo
    [ "$status" -eq 1 ] || { show moved; return 1; }
    [[ "$output" == *"demo #7 is 'no' but recomputes to 'yes'"* ]]
    [ "$(cat "$LEDGER")" = "$before" ]
    printf 'version: 1\nentries: yes\n' > "$LEDGER"
    ds verify demo
    [ "$status" -eq 1 ] || { show broken; return 1; }
    [ ! -e "$STOP" ]
    [ ! -e "$ROOT/.work/dark/lock" ]
    [ ! -e "$ROOT/fake/calls.jsonl" ]
}

# --- dark-sample adopt -------------------------------------------------------

# app_merged [merge sha] — the app merged pull request 14 and nothing was recorded
app_merged() {
    state "s['pulls']['14'].update(s['merge']['apply'])
s['pulls']['14']['merge_commit_sha'] = '${1:-$MERGE_SHA}'
s['closed_pages'][0].append({'number': 14, 'merged_at': '2026-12-05T09:00:00Z'})"
    printf '%s' '{"commit_title": "chore: merge contract #13 (#14)", "commit_message": "Closes #13"}' \
        > "$ROOT/fake/sent.json"
}

# judge_reads_ledger — the ledger reader of the real dark-judge accepts the ledger
judge_reads_ledger() {
    /usr/bin/python3 -I -c '
import importlib.machinery, importlib.util, sys, yaml
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("dark_judge", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(module)
module.check_ledger(yaml.safe_load(open(sys.argv[2])))' "$REPO/scripts/factory/dark-judge" "$LEDGER"
}

@test "dark-sample adopt: the app's merge that the ledger lacks is recorded once, the flag stays cut and the audit is clean after it" {
    app_merged
    ds audit demo
    [ "$status" -eq 1 ] || { show audit; return 1; }
    [ "$(wc -l < "$STOP")" -eq 1 ]
    ds adopt demo 14
    [ "$status" -eq 0 ] || { show adopt; return 1; }
    [[ "$output" == *"adopt: demo #1 recorded PR #14 https://github.com/example-owner/demo-app/pull/14"* ]]
    [[ "$output" == *"sample: demo #1 https://github.com/example-owner/demo-app/pull/14"* ]]
    [[ "$output" == *"the flag is cut"* ]]
    [ "$(entries 'len(e), e[0]["n"], e[0]["pr"], e[0]["issue"], e[0]["sample"], e[0]["result"]')" = "(1, 1, 14, 13, 'yes', 'unread')" ]
    [ "$(entries 'e[0]["head_sha"], e[0]["merge_sha"], e[0]["merged_at"]')" = "('$HEAD_SHA', '$MERGE_SHA', '2026-12-05T09:00:00Z')" ]
    [ "$(entries 'e[0]["judged_at"], e[0]["rules_commit"], e[0]["adopted"]')" = "(None, None, True)" ]
    [ "$(entries 'e[0]["record_version"], e[0]["category"]')" = "(2, 'tests_only')" ]
    # categorized with the rules of the adoption, and the commit of those rules is kept
    [ "$(entries 'e[0]["category_rules_commit"]')" = "$(git -C "$ROOT" rev-parse HEAD)" ]
    [[ "$(entries 'e[0]["adopted_at"]')" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\+09:00$ ]]
    judge_reads_ledger
    # the earlier line stays and one is appended
    [ "$(wc -l < "$STOP")" -eq 2 ]
    grep -q 'audit: demo merged by the app' "$STOP"
    grep -q 'adopt: demo PR #14 was recorded after the fact' "$STOP"
    grep -q '^enabled: true$' "$RULES"
    no_write
    ds audit demo
    [ "$status" -eq 0 ] || { show "audit after"; return 1; }
    ds verify demo
    [ "$status" -eq 0 ] || { show verify; return 1; }
    before="$(cat "$LEDGER")"
    ds adopt demo 14
    [ "$status" -eq 1 ] || { show again; return 1; }
    [[ "$stderr" == *"already has PR #14"* ]]
    [ "$(cat "$LEDGER")" = "$before" ]
    state "s['pulls']['15'] = dict(s['pulls']['14'], number=15, merged=False)
s['judge']['object']['pr'] = 15"
    run --separate-stderr "$MERGE" demo 15
    expect 1 stopped "the next merge"
    [[ "$(field reason)" == *"stop file"* ]]
    no_write
}

@test "dark-sample adopt: the category comes from the changed paths, like for any merge" {
    local name category code
    while IFS='|' read -r name category code; do
        [ -n "$name" ] || continue
        fresh
        app_merged
        state "$code"
        ds adopt demo 14
        [ "$status" -eq 0 ] || { show "$name"; return 1; }
        [ "$(entries 'len(e), e[0]["record_version"], e[0]["category"], e[0]["adopted"]')" = "(1, 2, '$category', True)" ] || { show "$name"; return 1; }
        [ "$(entries 'e[0]["category_rules_commit"]')" = "$(git -C "$ROOT" rev-parse HEAD)" ] || { show "$name"; return 1; }
        judge_reads_ledger
        ds verify demo
        [ "$status" -eq 0 ] || { show "$name"; return 1; }
    done <<'EOF'
one test file|tests_only|s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php'}]]
two test files, one in a subdirectory|tests_only|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'tests/A.php'}, {'filename': 'tests/Unit/Deep/B.php'}]]
the readme only|docs_only|s['files_pages'] = [[{'filename': 'README.md'}]]
a test and the readme|tests_and_docs|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php'}, {'filename': 'README.md'}]]
the readme first, then a test on a second page|tests_and_docs|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'README.md'}], [{'filename': 'tests/Unit/NewTest.php'}]]
EOF
}

@test "dark-sample adopt: the names come from the rules, and a category that is only a candidate, no category, or rules without categories refuse it" {
    local name variant code reason before
    while IFS='|' read -r name variant code reason; do
        [ -n "$name" ] || continue
        write_rules true "" "$variant"
        commit_rules
        fresh
        app_merged
        state "$code"
        before="$(cat "$LEDGER")"
        ds adopt demo 14
        if [ -z "$reason" ]; then
            [ "$status" -eq 0 ] || { show "$name"; return 1; }
            [ "$(entries 'e[0]["category"]')" = unit_tests ] || { show "$name"; return 1; }
        else
            [ "$status" -eq 1 ] || { show "$name"; return 1; }
            [[ "$stderr" == "ERROR: "*"$reason"* ]] || { show "$name"; return 1; }
            [ "$(cat "$LEDGER")" = "$before" ] || { show "$name"; return 1; }
            [ ! -e "$STOP" ] || { show "$name"; return 1; }
        fi
        no_write "$name"
    done <<'EOF'
renamed categories|renamed|pass|
the kinds fit no category|no_both|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php'}, {'filename': 'README.md'}]]|fit no category
no category at all|empty|pass|fit no category
a candidate category only|demoted|pass|candidate
a path of a candidate kind only|extra|s['files_pages'] = [[{'filename': 'config/app.yml'}]]|candidate
a candidate kind with a test|extra|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php'}, {'filename': 'config/app.yml'}]]|candidate
a kind that no category has|extra|s['pulls']['14']['changed_files'] = 2; s['files_pages'] = [[{'filename': 'README.md'}, {'filename': 'config/app.yml'}]]|fit no category
EOF
}

@test "dark-sample adopt: without a stop file it places one, so a clean audit does not leave the flag on" {
    app_merged
    [ ! -e "$STOP" ]
    ds adopt demo 14
    [ "$status" -eq 0 ] || { show; return 1; }
    [ -f "$STOP" ]
}

@test "dark-sample adopt: what does not read back as the app's merge with the fixed commit text is not recorded" {
    local name why code before
    while IFS='|' read -r name why code; do
        [ -n "$name" ] || continue
        fresh
        app_merged
        state "t = 'chore: merge contract #13 (#14)'
ok = t + '\n\nCloses #13'
p = s['pulls']['14']
def m(text): s['commit'] = {'message': text}
$code"
        before="$(cat "$LEDGER")"
        ds adopt demo 14
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [ -z "$output" ] || { show "$name"; return 1; }
        [[ "$stderr" == "ERROR: "*"$why"* ]] || { show "$name"; return 1; }
        [ "$(cat "$LEDGER")" = "$before" ] || { show "$name"; return 1; }
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
        no_write "$name"
    done <<'EOF'
not merged|is not merged|p['merged'] = False
merged missing|is not merged|del p['merged']
merged text|is not merged|p['merged'] = 'true'
merged by a person|not merged by the app|p['merged_by'] = {'login': 'example-approver'}
merged_by null|not merged by the app|p['merged_by'] = None
no merge_commit_sha|a bad head|p['merge_commit_sha'] = None
no merged_at|a bad head|p['merged_at'] = None
no head|a bad head|p['head'] = None
another number|not that pull request|p['number'] = 15
pull read fails|cannot read|s['fail'] = ['^pulls/14$']
commit read fails|cannot read|s['fail'] = ['^git/commits/']
another sha served|the merge commit cannot be read|s['commit'] = {'sha': '4' * 40}
no message|the merge commit cannot be read|s['commit'] = {'message': None}
title of the pull request|title is not the fixed one|m('TITLE-MARK (#14)\n\nCloses #13')
title with a suffix|title is not the fixed one|m(t + ' x\n\nCloses #13')
title of another pull request|title is not the fixed one|m('chore: merge contract #13 (#15)\n\nCloses #13')
title with a leading zero|title is not the fixed one|m('chore: merge contract #013 (#14)\n\nCloses #13')
extra closing reference|body does not close|m(ok + '\nfixes #999')
the closing one twice|body does not close|m(ok + '\nCloses #13')
closes another issue|body does not close|m(t + '\n\nCloses #12')
no closing reference|body does not close|m(t)
a path outside the allowed ones|fit no category|s['files_pages'] = [[{'filename': 'src/App.php'}]]
a path of a denied name|fit no category|s['files_pages'] = [[{'filename': 'tests/CLAUDE.md'}]]
no changed file|out of range|p['changed_files'] = 0; s['files_pages'] = [[]]
changed_files missing|out of range|del p['changed_files']
the file list does not match|does not match|p['changed_files'] = 2
the file list read fails|cannot read|s['fail'] = ['/files']
EOF
}

@test "dark-sample adopt: a pull request already in the ledger, a sampling that does not recompute or a broken ledger stops it before any call" {
    local before
    for case in recorded tampered broken; do
        fresh
        app_merged
        case "$case" in
            recorded) seed 3 'e[2]["pr"] = 14' ;;
            tampered) seed 3 'e[1]["sample"] = "no"' ;;
            broken) printf 'version: 1\nentries: yes\n' > "$LEDGER" ;;
        esac
        before="$(cat "$LEDGER")"
        ds adopt demo 14
        [ "$status" -eq 1 ] || { show "$case"; return 1; }
        [ "$(cat "$LEDGER")" = "$before" ] || { show "$case"; return 1; }
        [ ! -e "$STOP" ] || { show "$case"; return 1; }
        [ ! -e "$ROOT/fake/calls.jsonl" ] || { show "$case"; return 1; }
    done
    mv "$LEDGER" "$ROOT/fake/moved-ledger"
    ds adopt demo 14
    [ "$status" -eq 1 ]
    [ ! -e "$LEDGER" ]
}

@test "dark-sample adopt: a rules file that is not the committed one, or a held lock, stops it before any call" {
    app_merged
    refused() {
        ds adopt demo 14
        [ "$status" -eq 1 ] || { show "$1"; return 1; }
        [[ "$stderr" == *"ERROR:"*"$2"* ]] || { show "$1"; return 1; }
        [ "$(entries 'len(e)')" = 0 ] || { show "$1"; return 1; }
        [ ! -e "$STOP" ] || { show "$1"; return 1; }
        [ ! -e "$ROOT/fake/calls.jsonl" ] || { show "$1"; return 1; }
    }
    write_rules false
    refused "work tree only" committed
    git -C "$ROOT" add scripts/factory/dark-rules.yaml
    refused "staged only" committed
    write_rules
    commit_rules
    git -C "$ROOT" update-index --assume-unchanged scripts/factory/dark-rules.yaml
    write_rules false
    refused "assume-unchanged" "differs from the version in HEAD"
    git -C "$ROOT" update-index --no-assume-unchanged scripts/factory/dark-rules.yaml
    git -C "$ROOT" checkout -q HEAD -- scripts/factory/dark-rules.yaml
    git -C "$ROOT" rm -q --cached scripts/factory/dark-rules.yaml
    git -C "$ROOT" commit -q -m "untrack"
    refused "untracked" committed
    git -C "$ROOT" add scripts/factory/dark-rules.yaml
    git -C "$ROOT" commit -q -m "track"
    mkdir -p "$ROOT/.work/dark"
    run --separate-stderr flock -n "$ROOT/.work/dark/lock" "$SAMPLE" adopt demo 14
    [ "$status" -eq 1 ]
    [[ "$stderr" == *lock* ]]
    [ ! -e "$ROOT/fake/calls.jsonl" ]
}

@test "dark-sample adopt: an adopted entry is numbered and sampled like any other, and an unread older sample is told" {
    seed 10
    app_merged "$(printf '%040x' 11)"
    ds adopt demo 14
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "$(entries 'len(e), e[10]["n"], e[10]["sample"], e[10]["adopted"]')" = "(11, 11, 'no', True)" ]
    [ "$(entries '[x["n"] for x in e if x["sample"] == "yes"]')" = "[1, 7]" ]
    [ "$(entries 'sum(1 for x in e if "adopted" in x)')" = 1 ]
    [[ "$output" == *"sample: demo #7 https://github.com/example-owner/demo-app/pull/107"* ]]
    [[ "$output" == *"unread samples (#1) at the next draw"* ]]
    judge_reads_ledger
    ds verify demo
    [ "$status" -eq 0 ] || { show verify; return 1; }
    ds result demo 7 ok msg_7
    [ "$status" -eq 0 ] || { show result; return 1; }
    no_write
}

@test "the tracked ledger mandate/dark_ledger.yaml is readable by the tools" {
    cp "$REPO/mandate/dark_ledger.yaml" "$LEDGER"
    ds verify demo
    [ "$status" -eq 0 ] || { show; return 1; }
}

# --- the watch after a dependency merge, its ledger field and its samples -----

BASE_SHA=4444444444444444444444444444444444444444
LATER_SHA=5555555555555555555555555555555555555555

ago() { date -u -d "$1 ago" +%Y-%m-%dT%H:%M:%SZ; }

# dep_ledger <age> [python statements] — one dependency merge of that age ('1 hour'), merge commit MERGE_SHA
dep_ledger() {
    seed 1 "e[0].update(record_version=2, category='deps_only', category_rules_commit='c'*40,
upgrades='composer.lock: a/b 1.0.0->1.0.1', merge_sha='$MERGE_SHA', merged_at='$(ago "$1")')
${2:-}"
}

# checks <sha> <ci> <security> [app id] — the check runs of a commit; 'running' is a run not finished yet,
# '-' is no run; STARTED is the start of the runs (default: now)
checks() {
    state "
runs = []
for name, how in (('ci', '$2'), ('security', '$3')):
    if how == '-':
        continue
    run = {'name': name, 'app': {'id': ${4:-3}}, 'started_at': '${STARTED:-$(ago '1 second')}',
           'status': 'completed', 'conclusion': how}
    if how == 'running':
        run.update(status='in_progress', conclusion=None)
    runs.append(run)
s.setdefault('check_runs', {})['$1'] = runs"
}

# green_main — the merge commit is the head of main and its checks passed
green_main() {
    state "s['head'] = '$MERGE_SHA'"
    checks "$MERGE_SHA" success success
}

# later_commit [parent sha] [status of the compare] — one commit on main after the merge commit
later_commit() {
    state "s['head'] = '$LATER_SHA'
s['since'] = {'status': '${2:-ahead}', 'total_commits': 1, 'commits': [{'sha': '$LATER_SHA',
    'parents': [{'sha': '${1:-$MERGE_SHA}'}], 'commit': {'committer': {'date': '$(ago '10 minutes')'}}}]}"
}

stop_lines() { if [ -f "$STOP" ]; then wc -l < "$STOP" | tr -d ' '; else echo 0; fi; }

@test "watch: passed checks after a dependency merge are clean and write nothing" {
    dep_ledger '1 hour'
    green_main
    later_commit
    checks "$LATER_SHA" success success
    ds watch demo
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "$output" = "watch: demo clean (1 dependency merges of the last 24 hours or with no verdict yet)" ] || { show; return 1; }
    [ ! -e "$STOP" ]
    no_write
}

@test "watch: a check that did not succeed, on the merge commit or after it, cuts the flag with one line" {
    local name where ci security
    while IFS='|' read -r name where ci security; do
        fresh
        dep_ledger '1 hour'
        green_main
        if [ "$where" = later ]; then
            later_commit
            checks "$LATER_SHA" "$ci" "$security"
        else
            checks "$MERGE_SHA" "$ci" "$security"
        fi
        ds watch demo
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [[ "$output" == *"watch: demo PR #101 https://github.com/example-owner/demo-app/pull/101 red: "* ]] || { show "$name"; return 1; }
        [[ "$output" == *"stop: the flag was cut"* ]] || { show "$name"; return 1; }
        [ "$(stop_lines)" = 1 ] || { show "$name"; return 1; }
        grep -q 'watch: after a dependency merge: demo PR #101 red' "$STOP"
    done <<'EOF'
ci failed|merge|failure|success
security failed|merge|success|failure
ci cancelled|merge|cancelled|success
security skipped|merge|success|skipped
a later commit failed|later|failure|success
a failure beside a run that is not finished|later|running|failure
EOF
}

@test "watch: what cannot be read cuts the flag" {
    local name setup
    while IFS='|' read -r name setup; do
        fresh
        dep_ledger '3 hours'
        green_main
        eval "$setup"
        ds watch demo
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [[ "$output" == *" unreadable: "* ]] || { show "$name"; return 1; }
        [ "$(stop_lines)" = 1 ] || { show "$name"; return 1; }
    done <<'EOF'
the check runs|state "s['fail'] = ['check-runs']"
the head of main|state "s['fail'] = ['^commits/main$']"
the commits after the merge|later_commit; checks "$LATER_SHA" success success; state "del s['since']"
a main that does not hold the merge commit|later_commit "$MERGE_SHA" diverged
a merge commit off the first parent line|later_commit 9999999999999999999999999999999999999999
a list that is not whole|later_commit; state "s['since']['total_commits'] = 2"
no run hours after the merge|checks "$MERGE_SHA" - -
one of the two runs missing|checks "$MERGE_SHA" success -
runs of another app only|checks "$MERGE_SHA" success success 99
a run that never ends|STARTED="$(ago '3 hours')" checks "$MERGE_SHA" running success
a run without a start|state "s['check_runs']['$MERGE_SHA'][0].update(status='queued', started_at=None)"
EOF
}

@test "watch: a run that is not finished, or not there yet, is pending: exit 1 and no flag" {
    local name setup
    while IFS='|' read -r name setup; do
        fresh
        dep_ledger '5 minutes'
        green_main
        eval "$setup"
        ds watch demo
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [[ "$output" == *" pending: "* ]] || { show "$name"; return 1; }
        [[ "$output" != *"stop:"* ]] || { show "$name"; return 1; }
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
    done <<'EOF'
running|checks "$MERGE_SHA" running success
queued without a start|checks "$MERGE_SHA" running success; state "s['check_runs']['$MERGE_SHA'][0].update(status='queued', started_at=None)"
no run yet|checks "$MERGE_SHA" - -
EOF
}

@test "watch: a judged merge older than 24 hours, or one of another category, is not looked at and nothing is read" {
    local name age more
    while IFS='|' read -r name age more; do
        fresh
        dep_ledger "$age" "$more"
        judged "demo $MERGE_SHA clean"
        ds watch demo
        [ "$status" -eq 0 ] || { show "$name"; return 1; }
        [[ "$output" == *"clean (0 dependency merges"* ]] || { show "$name"; return 1; }
        [ ! -e "$ROOT/fake/calls.jsonl" ] || { show "$name"; return 1; }
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
    done <<'EOF'
older|25 hours|
tests only|1 hour|e[0].pop('upgrades'); e[0].update(category='tests_only')
EOF
}

@test "watch: rules that are not the committed ones stop it before any call" {
    dep_ledger '1 hour'
    write_rules false
    ds watch demo
    [ "$status" -eq 1 ] || { show; return 1; }
    [ ! -e "$ROOT/fake/calls.jsonl" ]
}

@test "dark-merge: a red default branch after a dependency merge stops before the judge and cuts the flag, except in a dry run" {
    dep_ledger '1 hour'
    green_main
    checks "$MERGE_SHA" failure success
    dm --dry-run
    expect 1 stopped "dry run"
    [ ! -e "$STOP" ]
    [ ! -e "$ROOT/fake/judge.log" ]
    dm
    expect 1 stopped
    [[ "$(field reason)" == *"watch after a dependency merge"* ]]
    [[ "$(field notices)" == *"demo PR #101"*"red"*"the flag was cut"* ]]
    [ "$(stop_lines)" = 1 ]
    [ ! -e "$ROOT/fake/judge.log" ]
    no_write
}

@test "dark-merge: a check still running after a dependency merge stops without cutting; once it passed the merge goes on" {
    dep_ledger '5 minutes'
    green_main
    checks "$MERGE_SHA" running success
    dm
    expect 1 stopped
    [[ "$(field reason)" == *"not finished"*"demo PR #101"* ]]
    [ "$(field notices)" = "[]" ]
    [ ! -e "$STOP" ]
    no_write
    checks "$MERGE_SHA" success success
    dm
    expect 0 merged
}

@test "dark-merge: the watch looks at the dependency merges of every project, and one it cannot look at cuts the flag" {
    dep_ledger '1 hour' "e[0].update(project='gone')"
    dm
    expect 1 stopped
    [[ "$(field notices)" == *"gone PR #101"*"unreadable"* ]]
    [ "$(stop_lines)" = 1 ]
    no_write
}

# dep_ids [ids] — the judge also answers these conditions of a dependency change (default D1 to D7)
dep_ids() {
    state "s['judge']['object']['checks'] += [{'id': i, 'result': 'ok', 'note': ''} for i in '${1-D1 D2 D3 D4 D5 D6 D7}'.split()]"
}

# lock_world — pull request 14 raises a/b in composer.lock, from BASE_SHA to HEAD_SHA
lock_world() {
    write_rules true "" deps
    deps_switch true
    commit_rules
    dep_ids
    state "
s['compare'] = {'behind_by': 0, 'merge_base_commit': {'sha': '$BASE_SHA'}}
s['files_pages'] = [[{'filename': 'composer.lock', 'status': 'modified'}]]
lock = lambda v: {'packages': [{'name': 'a/b', 'version': v}], 'packages-dev': [{'name': 'c/d', 'version': '2.1.0'}]}
s['contents'] = {'$BASE_SHA': {'composer.lock': lock('1.0.0')}, '$HEAD_SHA': {'composer.lock': lock('1.0.1')}}"
    # the default branch is at the merge base and its checks passed
    state "s['head'] = '$BASE_SHA'"
    checks "$BASE_SHA" success success
}

# deps_switch <true|false> — 'dependencies: enabled' in the rules file of the work tree (not committed here)
deps_switch() {
    sed -i "/^dependencies:\$/,/^  cooldown_days:/s/^  enabled: .*/  enabled: $1/" "$RULES"
}

# old_dep_merge — a read dependency merge of 25 hours ago that already got its verdict: the watch does not
# look at it any more
old_dep_merge() {
    dep_ledger '25 hours' 'e[0].update(result="ok", result_basis="msg_1")'
    judged "demo $MERGE_SHA clean"
}

@test "dark-merge: a red or unreadable default branch holds a dependency merge long after the last one, and cuts no flag" {
    local name setup
    while IFS='|' read -r name setup; do
        fresh
        lock_world
        old_dep_merge
        eval "$setup"
        dm
        expect 1 stopped "$name" || return 1
        [[ "$(field reason)" == *"default branch"* ]] || { show "$name"; return 1; }
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
        no_write "$name" || return 1
    done <<'EOF'
ci failed|checks "$BASE_SHA" failure success
security failed|checks "$BASE_SHA" success failure
ci skipped|checks "$BASE_SHA" skipped success
still running|checks "$BASE_SHA" success running
queued without a start|checks "$BASE_SHA" running success; state "s['check_runs']['$BASE_SHA'][0].update(status='queued', started_at=None)"
no run|checks "$BASE_SHA" - -
one of the two missing|checks "$BASE_SHA" success -
runs of another app only|checks "$BASE_SHA" success success 99
the check runs cannot be read|state "s['fail'] = ['check-runs']"
the head cannot be read|state "s['fail'] = ['^commits/main$']"
a newer red run after a green one|STARTED="$(ago '1 hour')" checks "$BASE_SHA" success success; state "s['check_runs']['$BASE_SHA'].append(dict(s['check_runs']['$BASE_SHA'][0], conclusion='failure', started_at='$(ago '1 minute')'))"
EOF
}

@test "dark-merge: a dry run of a dependency merge on a red default branch says stopped too" {
    lock_world
    old_dep_merge
    checks "$BASE_SHA" failure success
    dm --dry-run
    expect 1 stopped
    [[ "$(field reason)" == *"'ci' run"*"is not a success"* ]]
    [ ! -e "$STOP" ]
    no_write
}

@test "dark-merge: a newer green run after a red one lets the dependency merge go on" {
    lock_world
    old_dep_merge
    state "s['check_runs']['$BASE_SHA'].append(dict(s['check_runs']['$BASE_SHA'][0], conclusion='failure', started_at='$(ago '1 hour')'))"
    dm
    expect 0 merged
}

@test "dark-merge: a change of tests does not ask for a green default branch" {
    old_dep_merge
    state "s['head'] = '$MERGE_SHA'"
    checks "$MERGE_SHA" failure failure
    dm
    expect 0 merged
}

@test "dark-merge: a dependency merge records the parts and versions on one line, is sampled, and can be watched" {
    lock_world
    state "s['merge']['apply']['merged_at'] = '$(ago '1 minute')'"
    dm
    expect 0 merged
    [ "$(entries 'e[0]["category"], e[0]["upgrades"]')" = "('deps_only', 'composer.lock: a/b 1.0.0->1.0.1')" ]
    [ "$(entries 'e[0]["sample"], e[0]["result"]')" = "('yes', 'unread')" ]
    ds verify demo
    [ "$status" -eq 0 ] || { show verify; return 1; }
    green_main
    ds watch demo
    [ "$status" -eq 0 ] || { show watch; return 1; }
    [[ "$output" == *"clean (1 dependency merges"* ]]
}

@test "dark-merge: a dependency change whose parts cannot be read or named sends no PUT" {
    local name change
    while IFS='|' read -r name change; do
        fresh
        lock_world
        state "$change"
        dm
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [ "$(count PUT)" -eq 0 ] || { show "$name"; return 1; }
    done <<EOF
no version moved|s['contents']['$HEAD_SHA'] = s['contents']['$BASE_SHA']
the lock of the head is missing|del s['contents']['$HEAD_SHA']
the base commit is not told|del s['compare']['merge_base_commit']
another kind of dependency file|s['files_pages'] = [[{'filename': 'go.sum', 'status': 'modified'}]]
a version with a line break|s['contents']['$HEAD_SHA']['composer.lock']['packages'][0]['version'] = '1.0.1\\nstop: x'
a name of another form|s['contents']['$HEAD_SHA']['composer.lock']['packages'][0]['name'] = 'a/b and more'
a part listed twice|s['contents']['$HEAD_SHA']['composer.lock']['packages'] *= 2
a lock without a list|del s['contents']['$HEAD_SHA']['composer.lock']['packages-dev']
EOF
}

@test "dark-merge: the dependency conditions go with a dependency change, all of them, and with nothing else" {
    lock_world
    state "s['judge']['object']['checks'] = [c for c in s['judge']['object']['checks'] if c['id'][0] != 'D']"
    dm
    expect 1 stopped "a dependency change the judge did not judge as one"
    [[ "$(field reason)" == *"do not fit the category"* ]]
    no_write
    fresh
    lock_world
    state "s['judge']['object']['checks'] = [c for c in s['judge']['object']['checks'] if c['id'] != 'D4']"
    dm
    expect 1 unreadable "one of the seven is missing"
    no_write
    fresh
    lock_world
    state "s['judge']['object']['checks'] = [c for c in s['judge']['object']['checks'] if c['id'] not in ('D5', 'D6', 'D7')]"
    dm
    expect 1 unreadable "the four of before alone"
    no_write
    fresh
    write_rules
    commit_rules
    dep_ids
    dm
    expect 1 stopped "a change of tests judged as a dependency change"
    no_write
}

@test "dark-sample adopt: a dependency merge gets its line from the parent of the merge commit, or is refused" {
    lock_world
    app_merged
    ds adopt demo 14
    [ "$status" -eq 1 ] || { show "no parent"; return 1; }
    [[ "$stderr" == *"parent of the merge commit"* ]] || { show "no parent"; return 1; }
    state "s['commit'] = {'parents': [{'sha': '$BASE_SHA'}]}"
    ds adopt demo 14
    [ "$status" -eq 0 ] || { show adopt; return 1; }
    [ "$(entries 'e[0]["adopted"], e[0]["upgrades"]')" = "(True, 'composer.lock: a/b 1.0.0->1.0.1')" ]
}

@test "ledger: the upgrades line is on every dependency entry and on no other" {
    local name change
    while IFS='|' read -r name change; do
        dep_ledger '1 hour' "$change"
        ds verify demo
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
    done <<'EOF'
no line on a dependency entry|e[0].pop('upgrades')
a line on another entry|e[0].update(category='tests_only')
an empty line|e[0]['upgrades'] = ''
two lines|e[0]['upgrades'] = 'a\nb'
not a text|e[0]['upgrades'] = ['a']
EOF
    dep_ledger '1 hour'
    ds verify demo
    [ "$status" -eq 0 ] || { show good; return 1; }
}

@test "sampling: the first three dependency merges of a project are all sampled, on top of the one in ten" {
    /usr/bin/python3 -I -c '
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("dark_sample", sys.argv[1])
lib = importlib.util.module_from_spec(importlib.util.spec_from_loader("dark_sample", loader))
loader.exec_module(lib)

def add(entries, project, sha, category):
    fields = dict(project=project, pr=len(entries) + 1, issue=1, head_sha="a" * 40, merge_sha=sha,
                  merged_at="2026-12-01T00:00:00Z", judged_at="2026-12-01T09:00:00+09:00", rules_commit="b" * 40,
                  record_version=2, category=category, category_rules_commit="c" * 40)
    if category == "deps_only":
        fields["upgrades"] = "composer.lock: a/b 1->2"
    updated, entry, drawn, older = lib.add_entry(entries, fields)
    lib.check_ledger({"version": 1, "entries": updated})
    return updated, sorted(e["n"] for e in drawn if e["project"] == project)

entries, entries_drawn = [], []
deps = {2, 3, 5, 7, 13}
for n in range(1, 22):
    entries, drawn = add(entries, "demo", "%040x" % n, "deps_only" if n in deps else "tests_only")
    entries_drawn.append(drawn)
first = lib.sampled_number(0, ["%040x" % n for n in range(2, 12)])
second = lib.sampled_number(1, ["%040x" % n for n in range(12, 22)])
sampled = {e["n"] for e in entries if e["sample"] == "yes"}
assert sampled == {1, 2, 3, 5, first, second}, sampled
assert entries_drawn[1] == [2] and entries_drawn[2] == [3] and entries_drawn[4] == [5], entries_drawn
assert entries_drawn[6] == [], entries_drawn
assert lib.sampling_mismatches(entries, "demo") == []

# another project counts its own three
entries, drawn = add(entries, "other", "%040x" % 99, "deps_only")
assert drawn == [1]

# the draw of a full group and a first dependency merge can fall on two entries at once
entries = []
for n in range(1, 11):
    entries, _ = add(entries, "demo", "%040x" % n, "tests_only")
value = 11
while lib.sampled_number(0, ["%040x" % n for n in range(2, 11)] + ["%040x" % value]) == 11:
    value += 1
picked = lib.sampled_number(0, ["%040x" % n for n in range(2, 11)] + ["%040x" % value])
entries, drawn = add(entries, "demo", "%040x" % value, "deps_only")
assert drawn == sorted([picked, 11]), (drawn, picked)
assert lib.sampling_mismatches(entries, "demo") == []
' "$SAMPLE"
}

@test "rules: both readers take one 'dependencies' for all products and refuse the forms of before" {
    /usr/bin/python3 -I -c '
import copy, importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module
judge = load("dark_judge", sys.argv[1])
sample = load("dark_sample", sys.argv[2])
rules = sample.load_strict(open(sys.argv[3], "rb").read(), "rules")
def put(value, *keys):
    def change(doc):
        for key in keys[:-1]:
            doc = doc[key]
        doc[keys[-1]] = value
    return change
def drop(*keys):
    def change(doc):
        for key in keys[:-1]:
            doc = doc[key]
        del doc[keys[-1]]
    return change
def allow(entry):
    def change(doc):
        doc["products"]["demo"]["allow"].append(entry)
    return change
broken = {
    "no dependencies": drop("dependencies"),
    "not a mapping": put([], "dependencies"),
    "a key missing": drop("dependencies", "class_check"),
    "a key too many": put([], "dependencies", "hosts"),
    "enabled as text": put("false", "dependencies", "enabled"),
    "enabled as a number": put(0, "dependencies", "enabled"),
    "no day": put(0, "dependencies", "cooldown_days"),
    "days as a truth value": put(True, "dependencies", "cooldown_days"),
    "days with a fraction": put(2.5, "dependencies", "cooldown_days"),
    "days of before": put({"version": 7, "security": 3}, "dependencies", "cooldown_days"),
    "no name of the check": put("", "dependencies", "class_check"),
    "a check as a number": put(1, "dependencies", "class_check"),
    "dependencies of a product": put({"enabled": False}, "products", "demo", "dependencies"),
    "a dep entry": allow({"kind": "dep", "path": "composer.lock"}),
    "a dep directory": allow({"kind": "dep", "dir": "a", "recursive": False, "extensions": ["lock"]}),
}
for reader, refused in ((judge, judge.Unread), (sample, sample.Unreadable)):
    reader.check_rules(copy.deepcopy(rules))
    for name, change in broken.items():
        doc = copy.deepcopy(rules)
        change(doc)
        try:
            reader.check_rules(doc)
        except refused:
            continue
        raise SystemExit("%s accepted: %s" % (reader.__name__, name))
' "$REPO/scripts/factory/dark-judge" "$SAMPLE" "$RULES"
}

# --- a merge that never got a verdict is looked at however old it is ----------

# judged [line ...] — the list of the verdicts the watch already gave
judged() {
    mkdir -p "$ROOT/.work/dark"
    printf '%s\n' "$@" > "$ROOT/.work/dark/watched"
}

watched_list() { cat "$ROOT/.work/dark/watched" 2>/dev/null || true; }

# commit_after <hours ago> — one commit on main after the merge commit, committed that long ago
commit_after() {
    later_commit
    state "s['since']['commits'][0]['commit']['committer']['date'] = '$(ago "$1 hours")'"
}

@test "watch: an old merge with no verdict is looked at; a clean look is noted and it is dropped after that" {
    dep_ledger '72 hours'
    green_main
    ds watch demo
    [ "$status" -eq 0 ] || { show first; return 1; }
    [[ "$output" == *"clean (1 dependency merges"* ]] || { show first; return 1; }
    [ "$(watched_list)" = "demo $MERGE_SHA clean" ]
    rm -f -- "${ROOT:?}/fake/calls.jsonl"
    ds watch demo
    [[ "$output" == *"clean (0 dependency merges"* ]] || { show second; return 1; }
    [ ! -e "$ROOT/fake/calls.jsonl" ]
    [ ! -e "$STOP" ]
}

@test "watch: an old merge with no verdict whose checks failed cuts the flag once, and is noted" {
    dep_ledger '72 hours'
    green_main
    checks "$MERGE_SHA" failure success
    ds watch demo
    [ "$status" -eq 1 ] || { show first; return 1; }
    [[ "$output" == *"demo PR #101"*"red"*"stop: the flag was cut"* ]] || { show first; return 1; }
    [ "$(watched_list)" = "demo $MERGE_SHA red" ]
    ds watch demo
    [ "$status" -eq 0 ] || { show second; return 1; }
    [ "$(stop_lines)" = 1 ]
}

@test "watch: a merge stays in the look for its 24 hours, and a clean look in them is no verdict" {
    dep_ledger '1 hour'
    green_main
    ds watch demo
    ds watch demo
    [ "$status" -eq 0 ] || { show; return 1; }
    [[ "$output" == *"clean (1 dependency merges"* ]] || { show; return 1; }
    [ -z "$(watched_list)" ] || { show noted; return 1; }
    checks "$MERGE_SHA" failure success
    ds watch demo
    [ "$status" -eq 1 ] || { show red; return 1; }
    [[ "$output" == *"stop: the flag was cut"* ]] || { show red; return 1; }
    [ "$(watched_list)" = "demo $MERGE_SHA red" ]
}

@test "watch: pending and unreadable are no verdict: the merge is still looked at when it is old" {
    local name age setup
    while IFS='|' read -r name age setup; do
        fresh
        rm -rf -- "${ROOT:?}/.work"
        dep_ledger "$age"
        green_main
        eval "$setup"
        ds watch demo
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [ -z "$(watched_list)" ] || { show "$name noted"; return 1; }
    done <<'EOF'
pending|5 minutes|checks "$MERGE_SHA" running success
unreadable|3 hours|state "s['fail'] = ['check-runs']"
old and unreadable|72 hours|state "s['fail'] = ['check-runs']"
EOF
}

@test "watch: for an old merge only the commits of its 24 hours are judged; for a recent one every commit" {
    # 72 hours old: a red commit 60 hours ago is inside its day, one 10 hours ago is not
    dep_ledger '72 hours'
    green_main
    commit_after 10
    checks "$LATER_SHA" failure success
    ds watch demo
    [ "$status" -eq 0 ] || { show outside; return 1; }
    [ ! -e "$STOP" ]
    rm -rf -- "${ROOT:?}/.work"
    commit_after 60
    ds watch demo
    [ "$status" -eq 1 ] || { show inside; return 1; }
    [[ "$output" == *"red"*"stop: the flag was cut"* ]] || { show inside; return 1; }
    # a recent merge: a commit dated ahead of its day is still judged
    fresh
    rm -rf -- "${ROOT:?}/.work"
    dep_ledger '1 hour'
    green_main
    commit_after -48
    checks "$LATER_SHA" failure success
    ds watch demo
    [ "$status" -eq 1 ] || { show recent; return 1; }
}

@test "watch: a list of verdicts that does not read counts as no verdict" {
    local name setup
    dep_ledger '72 hours'
    green_main
    while IFS='|' read -r name setup; do
        rm -rf -- "${ROOT:?}/.work"
        mkdir -p "$ROOT/.work/dark"
        eval "$setup"
        ds watch demo
        [[ "$output" == *"clean (1 dependency merges"* ]] || { show "$name"; return 1; }
    done <<'EOF'
a line cut short|printf 'demo %s clean' "$MERGE_SHA" > "$ROOT/.work/dark/watched"
another project|judged "other $MERGE_SHA clean"
an unknown verdict|judged "demo $MERGE_SHA pending"
a link|printf 'demo %s clean\n' "$MERGE_SHA" > "$ROOT/real"; ln -s "$ROOT/real" "$ROOT/.work/dark/watched"
bytes|printf '\377\n' > "$ROOT/.work/dark/watched"; printf 'demo %s clean\n' "$MERGE_SHA" >> "$ROOT/.work/dark/watched"
EOF
}

@test "watch: a red merge is not noted while the stop file cannot be written" {
    dep_ledger '72 hours'
    green_main
    checks "$MERGE_SHA" failure success
    mkdir -p "$ROOT/.work/dark"
    : > "$ROOT/.work/dark/lock"
    : > "$ROOT/.work/dark/watched"
    chmod u-w "$ROOT/.work/dark"
    ds watch demo
    chmod u+w "$ROOT/.work/dark"
    [ "$status" -eq 1 ] || { show; return 1; }
    [[ "$output" == *"stop: COULD NOT write the stop file"* ]] || { show; return 1; }
    [ -z "$(watched_list)" ] || { show noted; return 1; }
}

@test "watch: a verdict that cannot be noted is told and the verdict stands" {
    dep_ledger '72 hours'
    green_main
    mkdir -p "$ROOT/.work/dark/watched"
    ds watch demo
    [ "$status" -eq 0 ] || { show; return 1; }
    [[ "$output" == *"watch: could not write .work/dark/watched"* ]] || { show; return 1; }
}

@test "dark-merge: an old dependency merge with no verdict is judged before the next merge; a dry run notes nothing" {
    dep_ledger '72 hours'
    green_main
    checks "$MERGE_SHA" failure success
    dm --dry-run
    expect 1 stopped "dry run"
    [ -z "$(watched_list)" ]
    [ ! -e "$STOP" ]
    dm
    expect 1 stopped
    [[ "$(field notices)" == *"demo PR #101"*"red"*"the flag was cut"* ]]
    [ ! -e "$ROOT/fake/judge.log" ]
    no_write
}

# --- merges by the app with no record of a passing judge ----------------------

ADOPTED='e[0].update(judged_at=None, rules_commit=None, adopted=True, adopted_at="2026-12-02T09:00:00+09:00")'

@test "dark-sample audit: an entry recorded after the fact is listed, exits 0 and cuts nothing; another project's is not" {
    seed 1 "$ADOPTED"
    ds audit demo
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "${lines[0]}" = "no-record: demo PR #101 https://github.com/example-owner/demo-app/pull/101 was merged by the app with no record of a passing judge (recorded after the fact)" ] || { show; return 1; }
    [ "${lines[1]}" = "audit: demo clean" ]
    [ ! -e "$STOP" ]
    seed 1 "$ADOPTED; e[0].update(project='other')"
    ds audit demo
    [ "$output" = "audit: demo clean" ] || { show other; return 1; }
    seed 1
    ds audit demo
    [ "$output" = "audit: demo clean" ] || { show judged; return 1; }
}

@test "dark-sample audit: a finding beside a read that failed says both" {
    state "s['closed_pages'] = [[{'number': 2, 'merged_at': '2026-12-01T00:00:00Z'}, {'number': 3, 'merged_at': '2026-12-01T00:00:00Z'}]]
s['pulls']['3'] = {'number': 3, 'merged_by': {'login': 'demo-factory-bot[bot]'}}"
    ds audit demo
    [ "$status" -eq 1 ]
    [[ "$output" == *"PR #3"* ]]
    [[ "$stderr" == "ERROR: not every pull request could be read: "* ]] || { show; return 1; }
}

@test "dark-sample product: 0 for a factory project, 3 for one that is not, 1 for a registry that does not read" {
    local id want
    while IFS='|' read -r id want; do
        ds product "$id"
        [ "$status" -eq "$want" ] || { show "$id"; return 1; }
        [ -z "$output" ] || { show "$id"; return 1; }
    done <<'EOF'
demo|0
plain|3
public-tool|3
EOF
    printf 'projects: 3\n' > "$ROOT/config/projects.yaml"
    ds product demo
    [ "$status" -eq 1 ] || { show broken; return 1; }
    [ ! -e "$ROOT/fake/calls.jsonl" ]
}

# daily <date> — one tick of the real time-keeper over the tools of this root; the reader and the notice are fakes
daily() {
    cp "$REPO/scripts/factory/schedule-daily" "$ROOT/scripts/factory/"
    printf '#!/usr/bin/env bash\nif [ "${1:-}" = --times ]; then echo "demo 07:30"; fi\n' > "$ROOT/fake/reader"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\n' "$ROOT/fake/notices" > "$ROOT/fake/ntfy"
    chmod +x "$ROOT/fake/reader" "$ROOT/fake/ntfy"
    printf 'features:\n  dark_watch: on\n' > "$ROOT/config/settings.yaml"
    SCHEDULE_DAILY_NOW="$1 07:30" SCHEDULE_DAILY_STATE="$ROOT/state" SCHEDULE_DAILY_READER="$ROOT/fake/reader" \
        SCHEDULE_DAILY_TIMES="$ROOT/fake/reader" SCHEDULE_DAILY_NTFY="$ROOT/fake/ntfy" \
        SCHEDULE_DAILY_DARK_WATCH="$ROOT/scripts/factory/dark-sample" \
        "$ROOT/scripts/factory/schedule-daily" --tick
}

notices_told() { if [ -f "$ROOT/fake/notices" ]; then wc -l < "$ROOT/fake/notices" | tr -d ' '; else echo 0; fi; }

@test "daily look with the real dark-sample: a merge by the app with no record is found, the flag is cut, the owner is told once" {
    closed 3 2026-12-01T00:00:00Z "demo-factory-bot[bot]"
    closed 4 2026-12-01T00:00:00Z "example-approver"
    daily 2026-12-07
    [ -f "$STOP" ] || { cat "$ROOT/state/schedule_daily.log"; return 1; }
    [ "$(notices_told)" = 1 ] || { cat "$ROOT/state/schedule_daily.log"; return 1; }
    grep -q 'https://github.com/example-owner/demo-app/pull/3。自動マージを止めました' "$ROOT/fake/notices"
    ! grep -q 'pull/4' "$ROOT/fake/notices" || false
    daily 2026-12-08
    [ "$(notices_told)" = 1 ]
    state "s['fail'] = ['state=closed']"
    daily 2026-12-09
    [ "$(notices_told)" = 2 ]
    grep -q '読めなかったため確かめきれていません(demo)' "$ROOT/fake/notices"
}

# unlisted_world — the rules name no paths for demo; its traits alone name it
unlisted_world() {
    fresh
    lock_world
    old_dep_merge
    sed -i '/^products:$/,/^categories:$/{/^categories:$/!d}' "$RULES"
    sed -i 's/^categories:$/products: {}\ncategories:/' "$RULES"
    commit_rules
}

@test "dark-merge: a dependency change of a product that only its traits name is merged; another change or another product is not" {
    unlisted_world
    dm
    expect 0 merged || return 1
    [ "$(entries 'e[-1]["category"] + " " + e[-1]["upgrades"]')" = "deps_only composer.lock: a/b 1.0.0->1.0.1" ] || { show "$(entries 'e[-1]')"; return 1; }
    local name setup
    while IFS='|' read -r name setup; do
        unlisted_world
        eval "$setup"
        dm
        expect 1 stopped "$name" || return 1
        [[ "$(field reason)" == *"do not list the project"* ]] || { show "$name"; return 1; }
        no_write "$name" || return 1
    done <<'EOF'
a test|state "s['files_pages'] = [[{'filename': 'tests/Unit/NewTest.php', 'status': 'added'}]]"
a lock and a document|state "s['files_pages'] = [[{'filename': 'composer.lock', 'status': 'modified'}, {'filename': 'README.md', 'status': 'modified'}]]; s['pulls']['14']['changed_files'] = 2"
no traits either|sed -i 's/^  demo: {deploy_on_merge.*/  other: {deploy_on_merge: false, required_checks_run_tests: true}/' "$RULES"; commit_rules
EOF
}

@test "switch: a dependency merge stops when a switch is cut, or the rules are rewritten, or a stop file is placed after the judging" {
    local name why text on="deps_switch false" commit="git add scripts/factory/dark-rules.yaml && git commit -q -m cut"
    while IFS='|' read -r name why text; do
        fresh
        lock_world
        old_dep_merge
        hook "$(declare -f deps_switch); RULES=scripts/factory/dark-rules.yaml; $text"
        dm
        expect 1 stopped "$name" || return 1
        [[ "$(field reason)" == *"$why"* ]] || { show "$name"; return 1; }
        no_write "$name" || return 1
    done <<EOF
the top level switch cut and committed|the flag is off|sed -i 's/^enabled: true/enabled: false/' scripts/factory/dark-rules.yaml && $commit
the switch of the dependency updates alone, cut and committed|the switch of the dependency updates is off|$on && $commit
the switch of the dependency updates cut and not committed|not the committed one|$on
cut in a commit and put back in the work tree only|not the committed one|$on && $commit && deps_switch true
a stop file|the stop file is in place|mkdir -p .work/dark && echo stop > .work/dark/STOP
EOF
}

# late_hook <shell text> — run once by the fake gh-factory, from the root, while the default branch is read
late_hook() {
    printf 'set -eu\n%s\n' "$1" > "$ROOT/fake/checks_hook"
}

@test "switch: a dependency merge stops when a switch is cut, the rules are rewritten or a stop file is placed while the default branch is read" {
    local name why text on="deps_switch false" commit="git add scripts/factory/dark-rules.yaml && git commit -q -m cut"
    while IFS='|' read -r name why text; do
        fresh
        lock_world
        old_dep_merge
        late_hook "$(declare -f deps_switch); RULES=scripts/factory/dark-rules.yaml; $text"
        dm
        [ -f "$ROOT/fake/checks_hook.ran" ] || { show "$name (the hook did not run)"; return 1; }
        expect 1 stopped "$name" || return 1
        [[ "$(field reason)" == *"$why"* ]] || { show "$name"; return 1; }
        no_write "$name" || return 1
    done <<EOF
the top level switch cut and committed|the flag is off|sed -i 's/^enabled: true/enabled: false/' scripts/factory/dark-rules.yaml && $commit
the switch of the dependency updates alone, cut and committed|the switch of the dependency updates is off|$on && $commit
the switch of the dependency updates cut and not committed|not the committed one|$on
cut in a commit and put back in the work tree only|not the committed one|$on && $commit && deps_switch true
a stop file|the stop file is in place|mkdir -p .work/dark && echo stop > .work/dark/STOP
EOF
}

@test "switch: with no cut while the default branch is read the dependency merge goes on, also on a red one with known advisories" {
    local name world
    while IFS='|' read -r name world; do
        eval "$world"
        late_hook ':'
        dm
        [ -f "$ROOT/fake/checks_hook.ran" ] || { show "$name (the hook did not run)"; return 1; }
        expect 0 merged "$name" || return 1
        [ "$(count PUT)" = 1 ] || { show "$name"; return 1; }
    done <<'EOF'
a green default branch|fresh; lock_world; old_dep_merge
red only by known advisories|red_merge_world; audit_red "$BASE_SHA" "a/b:GHSA-1 c/d:GHSA-2 e/f:GHSA-9:green"
EOF
}

@test "switch: a change of tests or documents is merged when the switch of the dependency updates alone is cut" {
    local name files
    while IFS='|' read -r name files; do
        fresh
        write_rules
        deps_switch true
        commit_rules
        hook "$(declare -f deps_switch); RULES=scripts/factory/dark-rules.yaml; deps_switch false; git add scripts/factory/dark-rules.yaml && git commit -q -m cut"
        [ -z "$files" ] || state "$files"
        dm
        expect 0 merged "$name" || return 1
        [ "$(count PUT)" = 1 ] || { show "$name"; return 1; }
    done <<'EOF'
a test|
a document|s['files_pages'] = [[{'filename': 'README.md', 'status': 'modified'}]]; s['pulls']['14']['changed_files'] = 1
EOF
}

# --- the default branch red by the audit alone --------------------------------

# the head of the merged (or to be merged) dependency update wrote, in its job 'dependency-class', the advisories
# that were there before it (two) and the one of them that it fixes
# class_line <head sha> [python statements on: run, job, workflow, line]
class_line() {
    state "
head = '$1'
line = {'schema': 1, 'base': '3' * 40, 'head': head, 'applies': True, 'verdict': 'auto', 'reasons': [], 'packages': [],
        'advisories': {'before': [['composer.lock', 'a/b', 'GHSA-1'], ['composer.lock', 'c/d', 'GHSA-2']],
                       'fixed': [['composer.lock', 'a/b', 'GHSA-1']], 'added': []}}
run = {'id': 501, 'name': 'dependency-class', 'app': {'id': 3}, 'head_sha': head, 'status': 'completed',
       'conclusion': 'success', 'started_at': '$(ago '2 hours')'}
job = {'id': 501, 'run_id': 900, 'head_sha': head}
workflow = {'id': 900, 'path': '.github/workflows/ci.yml', 'event': 'pull_request', 'head_sha': head}
log = None
${2:-}
s.setdefault('check_runs', {})[head] = [run]
s['jobs'] = {'501': job}
s['runs'] = {'900': workflow}
s.setdefault('logs', {})['501'] = log if log is not None else '2026-12-01T00:00:00.0000000Z dependency-class: ' + json.dumps(line) + chr(10)
" 
}

# audit_red <sha> [pairs] [python statements on: runs, text] — on that commit 'security' is red by the job of the
# dependencies, whose log lists the pairs '<package>:<id>[:green]' as the audit saw them
audit_red() {
    state "
def run(name, how, number):
    return {'id': number, 'name': name, 'app': {'id': 3}, 'status': 'completed', 'conclusion': how,
            'started_at': '${STARTED:-$(ago '1 minute')}'}
runs = [run('ci', 'success', 601), run('security', 'failure', 602),
        run('dependencies (lock files and audits)', 'failure', 603), run('secrets (gitleaks)', 'success', 604),
        run('images (digest pins and Grype)', 'skipped', 605)]
pairs = [p.split(':') for p in '${2-c/d:GHSA-2}'.split()]
audit = {'schema': 1, 'head': [['composer.lock', p[0], p[1], 'high', len(p) == 2] for p in pairs], 'refused': []}
text = None
${3:-}
s.setdefault('check_runs', {})['$1'] = runs
s.setdefault('logs', {})['603'] = text if text is not None else '2026-12-01T00:00:00.0000000Z advisory-pairs: ' + json.dumps(audit) + chr(10)
"
}

# red_merge_world [python statements for class_line] — a dependency merge waits while main is red by the audit
red_merge_world() {
    fresh
    lock_world
    old_dep_merge
    class_line "$HEAD_SHA" "${1:-}"
}

@test "red: a dependency merge goes on when main is red only by advisories that were there before the update" {
    red_merge_world
    # one that the update fixes, one that stays, one that does not make the audit fail and is new
    audit_red "$BASE_SHA" "a/b:GHSA-1 c/d:GHSA-2 e/f:GHSA-9:green"
    dm
    expect 0 merged || return 1
    [ "$(count PUT)" = 1 ]
}

@test "red: an advisory that was not listed before, another red job, a failure that is no advisory or an unreadable line holds it" {
    local name line red
    while IFS='|' read -r name line red; do
        red_merge_world "$line"
        eval "$red"
        dm
        expect 1 stopped "$name" || return 1
        [[ "$(field reason)" == *"default branch"* ]] || { show "$name"; return 1; }
        [ ! -e "$STOP" ] || { show "$name"; return 1; }
        no_write "$name" || return 1
    done <<'EOF'
one pair not listed||audit_red "$BASE_SHA" "c/d:GHSA-2 c/d:GHSA-3"
the pair of another lock||audit_red "$BASE_SHA" "c/d:GHSA-2" "audit['head'][0][0] = 'other/composer.lock'"
another job red||audit_red "$BASE_SHA" "c/d:GHSA-2" "runs[3]['conclusion'] = 'failure'"
ci red too||audit_red "$BASE_SHA" "c/d:GHSA-2" "runs[0]['conclusion'] = 'failure'"
no job of the dependencies is red||audit_red "$BASE_SHA" "c/d:GHSA-2" "runs[2]['conclusion'] = 'success'"
the job of the dependencies was cancelled||audit_red "$BASE_SHA" "c/d:GHSA-2" "runs[2]['conclusion'] = 'cancelled'"
security was cancelled||audit_red "$BASE_SHA" "c/d:GHSA-2" "runs[1]['conclusion'] = 'cancelled'"
a job still runs||audit_red "$BASE_SHA" "c/d:GHSA-2" "runs[3].update(status='in_progress', conclusion=None)"
a job without a start||audit_red "$BASE_SHA" "c/d:GHSA-2" "runs[3]['started_at'] = None"
abandoned||audit_red "$BASE_SHA" "c/d:GHSA-2" "audit['refused'] = ['abandoned c/d']"
red without an advisory||audit_red "$BASE_SHA" "c/d:GHSA-2:green"
no line of the audit||audit_red "$BASE_SHA" "c/d:GHSA-2" "text = 'audit failed'"
two lines of the audit||audit_red "$BASE_SHA" "c/d:GHSA-2" "text = ('advisory-pairs: ' + json.dumps(audit) + chr(10)) * 2"
the log of the audit cannot be read||audit_red "$BASE_SHA"; state "del s['logs']['603']"
no line of the classification|log = 'nothing here'|audit_red "$BASE_SHA"
the line is of another commit|line['head'] = '4' * 40|audit_red "$BASE_SHA"
the check of the line failed|run['conclusion'] = 'failure'|audit_red "$BASE_SHA"
the check of the line is of another app|run['app'] = {'id': 99}|audit_red "$BASE_SHA"
the line of another workflow|workflow['path'] = '.github/workflows/other.yml'|audit_red "$BASE_SHA"
the line of a push|workflow['event'] = 'push'|audit_red "$BASE_SHA"
the job cannot be read||audit_red "$BASE_SHA"; state "del s['jobs']['501']"
EOF
}

@test "red: a job of main that was cancelled, ended neutral or failed in its newest run, or a skipped summary, holds the merge" {
    local name red
    while IFS='|' read -r name red; do
        red_merge_world
        audit_red "$BASE_SHA" "c/d:GHSA-2" "$red"
        dm
        expect 1 stopped "$name" || return 1
        [[ "$(field reason)" == *"default branch"* ]] || { show "$name"; return 1; }
        no_write "$name" || return 1
    done <<'EOF'
cancelled|runs[3]['conclusion'] = 'cancelled'
neutral|runs[3]['conclusion'] = 'neutral'
failed in the second of two runs of one start|runs.append(dict(runs[3], id=704, conclusion='failure'))
passed before and failed in the newest run|runs.append(dict(runs[3], id=704, started_at='2026-01-01T00:00:00Z')); runs[3]['conclusion'] = 'failure'
the summary job was skipped|runs[1]['conclusion'] = 'skipped'
EOF
}

@test "skipped: a job of the dependencies of main that was skipped holds the merge, though another one is red only by the known advisory" {
    local name red
    while IFS='|' read -r name red; do
        red_merge_world
        audit_red "$BASE_SHA" "c/d:GHSA-2" "$red"
        dm
        expect 1 stopped "$name" || return 1
        [[ "$(field reason)" == *"default branch"* ]] || { show "$name"; return 1; }
        no_write "$name" || return 1
    done <<'EOF'
a second job of the dependencies|runs.append(dict(runs[2], id=704, name='dependencies (second)', conclusion='skipped'))
a second run of the same start|runs.append(dict(runs[2], id=704, conclusion='skipped'))
EOF
}

@test "skipped: another skipped job of main does not hold a merge that is red only by the known advisory" {
    red_merge_world
    audit_red "$BASE_SHA" "c/d:GHSA-2" "runs.append(dict(runs[4], id=704, name='workflows (actionlint and zizmor)'))"
    dm
    expect 0 merged || return 1
}

@test "red: a job of main that failed before and passed in its newest run does not hold the merge" {
    red_merge_world
    audit_red "$BASE_SHA" "c/d:GHSA-2" "runs.append(dict(runs[3], id=704, conclusion='failure', started_at='2026-01-01T00:00:00Z'))"
    dm
    expect 0 merged || return 1
}

@test "red: a newer green run on main ends the question, and a green main is read without any job or log" {
    red_merge_world
    audit_red "$BASE_SHA" "c/d:GHSA-3"
    state "s['check_runs']['$BASE_SHA'] += [dict(r, id=r['id'] + 100, conclusion='success', started_at='$(ago '1 second')') for r in s['check_runs']['$BASE_SHA']]"
    dm
    expect 0 merged || return 1
    run ! grep -q 'actions/' "$ROOT/fake/calls.jsonl"
}

# watched_merge [age] — a dependency merge in the ledger whose head wrote its line
watched_merge() {
    dep_ledger "${1:-1 hour}"
    green_main
    class_line "$(printf 'a%.0s' $(seq 40))"
}

@test "after: red only by what stayed after the update cuts nothing" {
    watched_merge
    audit_red "$MERGE_SHA" "c/d:GHSA-2"
    ds watch demo
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "$output" = "watch: demo clean (1 dependency merges of the last 24 hours or with no verdict yet)" ] || { show; return 1; }
    [ ! -e "$STOP" ]
    no_write
}

@test "after: red by what the update should have fixed, by a new advisory or for another reason cuts the flag" {
    local name line red
    while IFS='|' read -r name line red; do
        fresh
        rm -rf -- "${ROOT:?}/.work"
        watched_merge
        if [ -n "$line" ]; then class_line "$(printf 'a%.0s' $(seq 40))" "$line"; fi
        eval "$red"
        ds watch demo
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [[ "$output" == *"stop: the flag was cut"* ]] || { show "$name"; return 1; }
        [ "$(stop_lines)" = 1 ] || { show "$name"; return 1; }
    done <<'EOF'
the fixed one is still red||audit_red "$MERGE_SHA" "a/b:GHSA-1 c/d:GHSA-2"
a new advisory||audit_red "$MERGE_SHA" "c/d:GHSA-2 c/d:GHSA-3"
another job red||audit_red "$MERGE_SHA" "c/d:GHSA-2" "runs[3]['conclusion'] = 'failure'"
ci red too||audit_red "$MERGE_SHA" "c/d:GHSA-2" "runs[0]['conclusion'] = 'failure'"
a failure that is no advisory||audit_red "$MERGE_SHA" "c/d:GHSA-2" "audit['refused'] = ['abandoned c/d']"
the log of the audit cannot be read||audit_red "$MERGE_SHA"; state "del s['logs']['603']"
the line cannot be read|log = 'gone'|audit_red "$MERGE_SHA"
the line holds no list of advisories|line['advisories'] = {}|audit_red "$MERGE_SHA"
the advisories of the line are not an object|line['advisories'] = 'none'|audit_red "$MERGE_SHA"
an older red run of the dependencies that is not covered||audit_red "$MERGE_SHA"; state "s['check_runs']['$MERGE_SHA'].append(dict(s['check_runs']['$MERGE_SHA'][2], id=700)); s['logs']['700'] = s['logs']['603'].replace('GHSA-2', 'GHSA-3')"
EOF
}

@test "after: covered red with a job that still runs is not decided, and cuts the flag once it hangs" {
    watched_merge
    audit_red "$MERGE_SHA" "c/d:GHSA-2" "runs[3].update(status='in_progress', conclusion=None)"
    ds watch demo
    [ "$status" -eq 1 ] || { show pending; return 1; }
    [[ "$output" == *"pending"* ]] || { show pending; return 1; }
    [ ! -e "$STOP" ] || { show pending; return 1; }
    state "s['check_runs']['$MERGE_SHA'][3]['started_at'] = '$(ago '3 hours')'"
    ds watch demo
    [ "$status" -eq 1 ] || { show hung; return 1; }
    [[ "$output" == *"stop: the flag was cut"* ]] || { show hung; return 1; }
}

@test "skipped: after the merge, a job of the dependencies skipped beside a covered red one cuts the flag" {
    watched_merge
    audit_red "$MERGE_SHA" "c/d:GHSA-2" "runs.append(dict(runs[2], id=704, name='dependencies (second)', conclusion='skipped'))"
    ds watch demo
    [ "$status" -eq 1 ] || { show "a skipped job of the dependencies"; return 1; }
    [ "$(stop_lines)" = 1 ] || { show "a skipped job of the dependencies"; return 1; }
}

@test "after: beside covered red, a job with no start long after the merge, or one that cannot be read, cuts the flag" {
    local name red
    while IFS='|' read -r name red; do
        fresh
        rm -rf -- "${ROOT:?}/.work"
        watched_merge '3 hours'
        audit_red "$MERGE_SHA" "c/d:GHSA-2" "$red"
        ds watch demo
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        [[ "$output" == *"stop: the flag was cut"* ]] || { show "$name"; return 1; }
    done <<'EOF'
queued without a start|runs[3].update(status='queued', conclusion=None, started_at=None)
a start that cannot be read|runs[3].update(status='in_progress', conclusion=None, started_at='soon')
EOF
}

@test "after: what turns red late in the 24 hours is found by the one look after they closed" {
    # inside the window: clean, and no verdict
    watched_merge '23 hours'
    ds watch demo
    [ "$status" -eq 0 ] || { show inside; return 1; }
    [ -z "$(watched_list)" ] || { show "noted inside"; return 1; }
    # the machine was off; the window has closed and a commit of the window turned red meanwhile
    watched_merge '30 hours'
    commit_after 10
    checks "$MERGE_SHA" success success
    checks "$LATER_SHA" failure success
    ds watch demo
    [ "$status" -eq 1 ] || { show after; return 1; }
    [[ "$output" == *"stop: the flag was cut"* ]] || { show after; return 1; }
    [ "$(watched_list)" = "demo $MERGE_SHA red" ]
}

# adopt_world <lock> <text before> <text after> [other changed file]
adopt_world() {
    fresh
    lock_world
    app_merged
    /usr/bin/python3 -I - "$ROOT/fake/state.json" "$BASE_SHA" "$HEAD_SHA" "$@" <<'PY'
import json, sys
path, base, head, lock, old, new = sys.argv[1:7]
others = sys.argv[7:]
state = json.load(open(path))
state["files_pages"] = [[{"filename": name, "status": "modified"} for name in [lock] + others]]
state["pulls"]["14"]["changed_files"] = 1 + len(others)
state["contents"] = {base: {lock: old}, head: {lock: new}}
state["commit"] = {"parents": [{"sha": base}]}
json.dump(state, open(path, "w"))
PY
}

@test "upgrades: two places of a package lock that would get one name are refused" {
    local old='{"lockfileVersion":3,"packages":{"":{"name":"demo"},"a/node_modules/b":{"version":"1.0.0"},"node_modules/a/node_modules/b":{"version":"2.0.0"}}}'
    adopt_world package-lock.json "$old" "${old/2.0.0/2.0.1}"
    ds adopt demo 14
    [ "$status" -eq 1 ] || { show; return 1; }
    [[ "$stderr" == *"a part cannot be named"* ]] || { show; return 1; }
}

@test "upgrades: the parts of go.mod and package-lock.json are named like those of composer.lock" {
    local mod=$'module example.invalid/demo\n\ngo 1.24\n\nrequire (\n\texample.invalid/a v1.0.0\n\texample.invalid/b v0.3.0 // indirect\n)\n'
    adopt_world go.mod "$mod" "${mod/a v1.0.0/a v1.0.1}" go.sum
    ds adopt demo 14
    [ "$status" -eq 0 ] || { show go; return 1; }
    [ "$(entries 'e[0]["upgrades"]')" = "go.mod: example.invalid/a v1.0.0->v1.0.1" ] || { show "$(entries 'e[0]["upgrades"]')"; return 1; }
    local old='{"lockfileVersion":3,"packages":{"":{"name":"demo"},"node_modules/@s/a":{"version":"1.0.0"},"node_modules/b/node_modules/c":{"version":"2.0.0"}}}'
    adopt_world web/package-lock.json "$old" "${old/2.0.0/2.0.1}" web/package.json
    ds adopt demo 14
    [ "$status" -eq 0 ] || { show npm; return 1; }
    [ "$(entries 'e[0]["upgrades"]')" = "web/package-lock.json: b/node_modules/c 2.0.0->2.0.1" ] || { show "$(entries 'e[0]["upgrades"]')"; return 1; }
    # a version file whose lock is not of the change says nothing that could be recorded
    adopt_world go.mod "$mod" "${mod/a v1.0.0/a v1.0.1}" web/package.json
    ds adopt demo 14
    [ "$status" -eq 1 ] || { show "package.json alone"; return 1; }
    [[ "$stderr" == *"web/package.json cannot be read"* ]] || { show "package.json alone"; return 1; }
}
