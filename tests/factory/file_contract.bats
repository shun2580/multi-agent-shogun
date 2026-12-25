#!/usr/bin/env bats
# file_contract.bats — tests for scripts/factory/file-contract
#
# GitHub is never contacted: a fake 'gh' at the head of PATH keeps the requests
# and answers them, and a fake token issuer stands in for the real one behind
# gh-factory. The registry and the words list are throwaway ones under the
# git-ignored .work/ directory. All names and words are made up.
#
# Run: bats tests/factory/file_contract.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/file-contract"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_file_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/zz-fixture-dir" "$BASE/bin" "$BASE/api"
    export HOME="$BASE/zz-fixture-dir"
    export XDG_CONFIG_HOME="$HOME/.config"

    cat > "$BASE/projects.yaml" <<EOF
projects:
  - id: demo
    path: "$BASE/demo-app"
    factory: true
    remote: "https://github.com/example-owner/demo-app.git"
    main_flow_check: "none 2026-12-25 806c53ae"
  - id: plain
    path: "$BASE/demo-app"
    factory: false
    remote: "https://github.com/example-owner/demo-app.git"
  - id: pushonly
    path: "$BASE/demo-app"
    push_via_app: true
    leak_scan: true
    remote: "https://github.com/example-owner/demo-app.git"
EOF
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
    evidence
    export SHOGUN_MAIN_FLOW_EVIDENCE="$BASE/evidence.yaml"

    printf 'zebrafruit\n' > "$BASE/words.txt"
    export SHOGUN_LEAK_WORDS_FILE="$BASE/words.txt"

    cat > "$BASE/bin/fake-issue-token" <<'EOF'
#!/usr/bin/env bash
echo "fake_token_for_tests"
EOF
    # fake gh: keeps each request as <method>.json and answers like the API.
    # $FAKE_API/fail.<method> makes that call fail; $FAKE_API/nolabel drops the labels.
    cat > "$BASE/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_API/calls.log"
[ "$1 $2 $5 $6 $#" = "api --method --input - 6" ] || { echo "fake gh: unexpected call: $*" >&2; exit 64; }
method="$3"
path="$4"
case "$method $path" in
    "POST repos/example-owner/demo-app/issues") ;;
    "PATCH repos/example-owner/demo-app/issues/7") ;;
    *) echo "fake gh: unknown call: $method $path" >&2; exit 64 ;;
esac
cat > "$FAKE_API/$method.json"
if [ -f "$FAKE_API/fail.$method" ]; then
    echo "gh: Bad Gateway (HTTP 502)" >&2
    exit 1
fi
python3 - "$FAKE_API" "$method" <<'PY'
import json, os, sys
api, method = sys.argv[1], sys.argv[2]
sent = json.load(open(os.path.join(api, method + ".json"), encoding="utf-8"))
labels = [] if os.path.exists(os.path.join(api, "nolabel")) else [{"name": "contract"}]
print(json.dumps({"number": 7, "html_url": "https://github.com/example-owner/demo-app/issues/7",
                  "body": sent.get("body"), "labels": labels}))
PY
EOF
    chmod +x "$BASE/bin/fake-issue-token" "$BASE/bin/gh"
    export FAKE_API="$BASE/api"
    export PATH="$BASE/bin:$PATH"
    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$BASE/bin/fake-issue-token"
    export SHOGUN_FACTORY_GH_CONFIG_DIR="$BASE/ghcfg"
    [ "$(command -v gh)" = "$BASE/bin/gh" ] || { echo "the fake gh is not first on PATH" >&2; return 1; }

    printf 'Add a thing\n' > "$BASE/title.txt"
    body 'id: "ctr_<issue number>"   # the number of this issue'
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# evidence [value] — the entry of the product demo in the evidence file of the main flow (default none)
evidence() {
    printf 'products:\n  demo: {value: %s, read_at: 2026-12-25, commit: 806c53ae00000000000000000000000000000001, flow: f, watch: [], reason: r}\n' \
        "${1:-none}" > "$BASE/evidence.yaml"
}

# The summary section a contract body must begin with (7 lines: heading, blank, 4 items, blank).
SUMMARY_CONTRACT=$'## 判断のための要約\n\n- **何を変えるか**: 小さな機能を一つ足す。\n- **なぜ**: 使う人が増えたため。\n- **気にすべき点**: 本番には出ない。守りにも個人情報にも触れず、費用も増えない。\n- **直す対象**: なし\n\n'
SUMMARY_LINES=7

# The criteria list of a valid contract: a command criterion that carries 'run:' and says why no test holds it.
CRITERIA_OK=$'criteria:\n  - id: C1\n    rule: The script prints ok.\n    verify: command\n    run: echo ok\n    no_test_reason: the command is the check'

# body <id line> [extra line] — write the body file: the summary section, then the contract.
# The yaml block ends with $FIXES_LINE (default 'fixes_pr: []'; set it to an empty string to leave the key out)
# and then $CRITERIA_TEXT (default $CRITERIA_OK; set it to something else to change the criteria).
body() {
    { printf '%s' "$SUMMARY_CONTRACT"
      printf 'A contract.\n\n```yaml\n%s\nproduct: demo\nintent: add a thing\n%s\n' \
        "$1" "${2:-class_hint: light}"
      if [ -n "${FIXES_LINE-fixes_pr: []}" ]; then printf '%s\n' "${FIXES_LINE-fixes_pr: []}"; fi
      printf '%s\n' "${CRITERIA_TEXT-$CRITERIA_OK}"
      printf '```\n'; } > "$BASE/body.md"
}

file_it() {
    run --separate-stderr "$TOOL" "${1:-demo}" "$BASE/title.txt" "$BASE/body.md"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
}

# nothing_sent <text expected in the message> — exit 1, GitHub never called
nothing_sent() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"ERROR: "* ]]
    [[ "$stderr" == *"$1"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}

# sent <method> <field> — print a field of the request, as JSON
sent() {
    python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))[sys.argv[2]]))' \
        "$FAKE_API/$1.json" "$2"
}

# incomplete <text> — the issue exists but the id was not replaced
incomplete() {
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"issue #7 was created"* ]]
    [[ "$stderr" == *"the id in its body was not replaced"* ]]
    [[ "$stderr" == *"$1"* ]]
}

@test "creates the issue, replaces the id and updates the body" {
    file_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 https://github.com/example-owner/demo-app/issues/7" ]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
    [ "$(sed -n 1p "$FAKE_API/calls.log")" = "api --method POST repos/example-owner/demo-app/issues --input -" ]
    [ "$(sed -n 2p "$FAKE_API/calls.log")" = "api --method PATCH repos/example-owner/demo-app/issues/7 --input -" ]
    [ "$(sent POST title)" = '"Add a thing"' ]
    python3 - "$BASE" <<'PY'
import json, sys
base = sys.argv[1]
before = open(base + "/body.md", encoding="utf-8").read()
posted = json.load(open(base + "/api/POST.json"))["body"]
patch = json.load(open(base + "/api/PATCH.json"))
assert posted == before
assert list(patch) == ["body"]
assert patch["body"] == before.replace('id: "ctr_<issue number>"', 'id: "ctr_7"')
assert patch["body"] != before
PY
}

@test "replaces an id line without quotes and leaves other mentions alone" {
    body 'id: ctr_<issue number>' 'intent_note: the id is ctr_<issue number>'
    file_it
    [ "$status" -eq 0 ]
    [[ "$(sent PATCH body)" == *'\nid: ctr_7\n'* ]]
    [[ "$(sent PATCH body)" == *'the id is ctr_<issue number>'* ]]
}

@test "sends the contract label and never approved" {
    file_it
    [ "$status" -eq 0 ]
    [ "$(sent POST labels)" = '["contract"]' ]
    run grep -c approved "$FAKE_API/POST.json" "$FAKE_API/PATCH.json" "$FAKE_API/calls.log"
    [ "$status" -eq 1 ]
}

@test "creates nothing when the gate matches in the body" {
    body 'id: ctr_<issue number>' 'note: ZebraFruit'
    file_it
    nothing_sent "leak gate found 1 match"
    [[ "$stderr" == *"body line $((SUMMARY_LINES + 7)): internal-word"* ]]
    [[ "${stderr,,}" != *"zebrafruit"* ]]
}

@test "creates nothing when the gate matches in the title" {
    printf 'Add zebrafruit\n' > "$BASE/title.txt"
    file_it
    nothing_sent "title line 1: internal-word"
}

@test "creates nothing when the gate cannot judge" {
    export SHOGUN_LEAK_WORDS_FILE="$BASE/no-such-file"
    file_it
    nothing_sent "the leak gate cannot judge"
}

@test "stops for a project that is not a factory product" {
    file_it plain
    nothing_sent "not a factory project"
}

@test "stops for a push-only registry entry" {
    file_it pushonly
    nothing_sent "not a factory project"
}

@test "stops for a project that is not in the registry" {
    file_it unknown
    nothing_sent "is not in the registry"
}

@test "main flow: no line, no evidence, a difference or a broken record creates nothing" {
    cp "$BASE/projects.yaml" "$BASE/projects.ok"
    sed -i '/main_flow_check/d' "$BASE/projects.yaml"
    file_it
    nothing_sent "cannot get a new contract until what checks its main flow is recorded: no main_flow_check line"
    nothing_sent "scripts/factory/main_flow.py --help"
    [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]

    cp "$BASE/projects.ok" "$BASE/projects.yaml"
    echo "products: {}" > "$BASE/evidence.yaml"
    file_it
    nothing_sent "no entry in the evidence file"
    evidence manual
    file_it
    nothing_sent "value differs between the registry and the evidence file"
    echo ": [" > "$BASE/evidence.yaml"
    file_it
    nothing_sent "evidence.yaml cannot be read"
    sed -i 's/"none /"auto /' "$BASE/projects.yaml"
    evidence auto
    file_it
    nothing_sent "watch of the evidence"
    sed -i 's/"auto 2026-12-25 806c53ae"/"broken"/' "$BASE/projects.yaml"
    file_it
    nothing_sent "main_flow_check of the registry is not"
}

@test "main flow: a recorded value of each kind files the contract, and GitHub is not asked about it" {
    local rest='commit: 806c53ae00000000000000000000000000000001, flow: f, watch: [a], reason: r, procedure: p'
    for value in none manual auto; do
        sed -i "s/main_flow_check: \"[a-z]* /main_flow_check: \"$value /" "$BASE/projects.yaml"
        printf 'products:\n  demo: {value: %s, read_at: 2026-12-25, %s, tests: [T], breaks: [{change: c, test: T, line: l}]}\n' \
            "$value" "$rest" > "$BASE/evidence.yaml"
        file_it
        [ "$status" -eq 0 ]
        run grep -c compare "$FAKE_API/calls.log"
        [ "$output" = "0" ]
    done
}

@test "creates nothing when the body has no id placeholder line" {
    body 'id: ctr_3'
    file_it
    nothing_sent "exactly one line"
}

@test "creates nothing when the body has two id placeholder lines" {
    body 'id: ctr_<issue number>' 'id: ctr_<issue number>'
    file_it
    nothing_sent "(found 2)"
}

@test "creates nothing when the title has two lines" {
    printf 'one\ntwo\n' > "$BASE/title.txt"
    file_it
    nothing_sent "exactly one non-empty line"
}

@test "says an issue may exist when the creation fails" {
    : > "$FAKE_API/fail.POST"
    file_it
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"HTTP 502"* ]]
    [[ "$stderr" == *"check the issue list"* ]]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 1 ]
}

@test "fails with the number and the reason when the second write fails" {
    : > "$FAKE_API/fail.PATCH"
    file_it
    incomplete "HTTP 502"
}

@test "does not send the second write when the gate matches the replaced body" {
    printf 'ctr_7\n' > "$BASE/words.txt"
    file_it
    incomplete "leak gate found 1 match"
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 1 ]
    [ ! -e "$FAKE_API/PATCH.json" ]
}

@test "fails when the new issue did not get the contract label" {
    : > "$FAKE_API/nolabel"
    file_it
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"its id was replaced, but it does not have the 'contract' label"* ]]
    [ -e "$FAKE_API/PATCH.json" ]
}

@test "prints the usage on a wrong number of arguments" {
    run --separate-stderr "$TOOL" demo
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"usage: file-contract"* ]]
}

# ── the summary section at the head of the body ───────────────────────────────

# no_summary <text expected in the message> — nothing is created
no_summary() {
    nothing_sent "the body does not begin with a valid summary"
    [[ "$stderr" == *"$1"* ]]
}

@test "summary: a body without the summary section creates nothing" {
    printf 'A contract.\n\n```yaml\nid: ctr_<issue number>\nproduct: demo\n```\n' > "$BASE/body.md"
    file_it
    no_summary "the body has no summary section"
}

@test "summary: the summary as the second section creates nothing" {
    { printf 'A contract.\n\n## Detail\n\nx\n\n'; printf '%s' "$SUMMARY_CONTRACT"; } > "$BASE/body.md"
    file_it
    no_summary "is not the first section of the body"
}

@test "summary: each of the 4 items that is missing creates nothing" {
    local label
    for label in 何を変えるか なぜ 気にすべき点 直す対象; do
        body 'id: ctr_<issue number>'
        { sed "/\*\*${label}\*\*/d" "$BASE/body.md"; } > "$BASE/body2.md"
        mv "$BASE/body2.md" "$BASE/body.md"
        file_it
        no_summary "the summary has no item '$label'"
    done
}

@test "summary: an empty item creates nothing" {
    local label
    for label in 何を変えるか なぜ 気にすべき点 直す対象; do
        body 'id: ctr_<issue number>'
        sed "s/^\(- \*\*${label}\*\*:\).*/\1/" "$BASE/body.md" > "$BASE/body2.md"
        mv "$BASE/body2.md" "$BASE/body.md"
        file_it
        no_summary "the item '$label' of the summary is empty"
    done
}

@test "summary: an item that only a pull request has creates nothing" {
    body 'id: ctr_<issue number>'
    sed 's/^\(- \*\*気にすべき点.*\)$/\1\n- **AI レビューと確認の結果**: マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。/' "$BASE/body.md" > "$BASE/body2.md"
    mv "$BASE/body2.md" "$BASE/body.md"
    file_it
    no_summary "exactly these, in this order, once each"
}

# ── fixes_pr (the pull requests a contract fixes) ─────────────────────────────

# fixes <summary text> <yaml line> — body with the item 直す対象 and the 'fixes_pr' line as given
fixes() {
    FIXES_LINE="$2" body 'id: ctr_<issue number>'
    sed "s/^\(- \*\*直す対象\*\*:\).*/\1 $1/" "$BASE/body.md" > "$BASE/body2.md"
    mv "$BASE/body2.md" "$BASE/body.md"
    file_it
}

@test "fixes_pr: an empty list with 'なし' is filed" {
    fixes 'なし' 'fixes_pr: []'
    [ "$status" -eq 0 ]
}

@test "fixes_pr: one number in both places is filed" {
    fixes '#12' 'fixes_pr: [12]'
    [ "$status" -eq 0 ]
    [[ "$(sent POST body)" == *'fixes_pr: [12]'* ]]
}

@test "fixes_pr: several numbers are filed, in a block list and in any order" {
    fixes '#15・#12' $'fixes_pr:\n  - 12\n  - 15'
    [ "$status" -eq 0 ]
    fixes '#12 ・ #15' 'fixes_pr: [15, 12]'
    [ "$status" -eq 0 ]
}

@test "fixes_pr: a missing key creates nothing" {
    fixes 'なし' ''
    nothing_sent "the yaml block has no 'fixes_pr'"
}

@test "fixes_pr: a value that is not a list creates nothing" {
    local value
    for value in '12' '"12"' 'null' '' '{a: 1}'; do
        rm -f "$FAKE_API/calls.log"
        fixes '#12' "fixes_pr: $value"
        nothing_sent "'fixes_pr' must be a list"
    done
}

@test "fixes_pr: a member that is not a positive integer creates nothing" {
    local value
    for value in '[0]' '[-3]' '["12"]' '[1.5]' '[true]' '[null]' '[[12]]' '[12, abc]'; do
        rm -f "$FAKE_API/calls.log"
        fixes '#12' "fixes_pr: $value"
        nothing_sent "'fixes_pr' must hold only positive integers"
    done
}

@test "fixes_pr: a number twice creates nothing" {
    fixes '#12' 'fixes_pr: [12, 12]'
    nothing_sent "lists a number twice"
}

@test "fixes_pr: the key written twice creates nothing" {
    fixes 'なし' $'fixes_pr: []\nfixes_pr: [12]'
    nothing_sent "a key written twice"
}

@test "fixes_pr: a body without exactly one yaml block creates nothing" {
    { printf '%s' "$SUMMARY_CONTRACT"; printf 'No block.\nid: ctr_<issue number>\n'; } > "$BASE/body.md"
    file_it
    nothing_sent "exactly one yaml block"
}

@test "fixes_pr: the summary and the yaml naming different pull requests creates nothing" {
    local pair
    for pair in 'なし|fixes_pr: [12]' '#12|fixes_pr: []' '#12|fixes_pr: [13]' '#12・#15|fixes_pr: [12]' '#12|fixes_pr: [12, 15]'; do
        rm -f "$FAKE_API/calls.log"
        fixes "${pair%%|*}" "${pair#*|}"
        nothing_sent "name different pull requests"
    done
}

@test "fixes_pr: a summary item that is not 'なし' or numbers creates nothing" {
    local text
    for text in 'ありません' '12' '#0' '#12、#15' '#12 と #15' '#12・#12' '#12・' '#12(前の直し)' '#abc'; do
        rm -f "$FAKE_API/calls.log"
        fixes "$text" 'fixes_pr: []'
        nothing_sent "the item '直す対象' of the summary must be"
    done
}

@test "fixes_pr: the old 3-item summary creates nothing" {
    body 'id: ctr_<issue number>'
    sed '/\*\*直す対象\*\*/d' "$BASE/body.md" > "$BASE/body2.md"
    mv "$BASE/body2.md" "$BASE/body.md"
    file_it
    no_summary "the summary has no item '直す対象'"
}

@test "fixes_pr: the reasons never show the text of the body" {
    fixes '#12' 'fixes_pr: [zzdistinctzz]'
    nothing_sent "positive integers"
    [[ "$stderr" != *"zzdistinctzz"* ]]
}

@test "summary: the reason never shows the text of the body" {
    printf 'a-distinct-sentence-of-the-body\n' > "$BASE/body.md"
    file_it
    no_summary "the body has no summary section"
    [[ "$stderr" != *"a-distinct-sentence-of-the-body"* ]]
}

@test "summary: the summary stays at the head and the id line is replaced below it" {
    file_it
    [ "$status" -eq 0 ]
    python3 - "$BASE" <<'PY'
import json, sys
patched = json.load(open(sys.argv[1] + "/api/PATCH.json"))["body"]
assert patched.startswith("## 判断のための要約\n\n- **何を変えるか**"), patched[:40]
assert '\nid: "ctr_7"' in patched
PY
}

# ── the rerun fields of the criteria (rerun-verify.sh --lint-contract) ────────

# criteria_refused <criteria text> <text expected in the message> — nothing is created
criteria_refused() {
    CRITERIA_TEXT="$1" body 'id: ctr_<issue number>'
    file_it
    nothing_sent "the criteria of the contract are not valid for rerun-verify"
    [[ "$stderr" == *"$2"* ]]
}

@test "rerun: a command criterion with neither run nor rerun: false creates nothing" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: The script prints ok.\n    verify: command' \
        "criterion C1: a command criterion needs exactly one of run:"
}

@test "rerun: a command criterion with both run and rerun: false creates nothing" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: echo ok\n    rerun: false\n    rerun_reason: it cannot be rerun' \
        "criterion C1"
}

@test "rerun: rerun: false without a reason creates nothing" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    rerun: false' "criterion C1"
}

@test "rerun: a mask that hides every word creates nothing" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: echo ok\n    mask: [\'\\S+\']' "criterion C1"
}

@test "rerun: a body without a criteria list creates nothing" {
    criteria_refused 'intent_two: nothing' "the contract has no criteria list"
}

@test "rerun: the message of the check never shows the text of the body" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: a-distinct-rule-text\n    verify: command' "criterion C1"
    [[ "$stderr" != *"a-distinct-rule-text"* ]]
}

@test "rerun: a placeholder left in run: or in the rule creates nothing, and the message names the field" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: |\n      want=<BLOB ID OF THE AFTER FILE>' \
        "criteria[C1].run still holds the placeholder <BLOB ID OF THE AFTER FILE>"
    criteria_refused $'criteria:\n  - id: C1\n    rule: fill in <the id>\n    verify: test' \
        "criteria[C1].rule still holds the placeholder <the id>"
}

@test "rerun: angle brackets that are not a placeholder (a redirect, a comparison) are filed" {
    CRITERIA_TEXT=$'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: |\n      sort < in.txt > out.txt\n      [ 1 < 2 ] && echo "a<b && c>d"\n    no_test_reason: the command is the check' \
        body 'id: ctr_<issue number>'
    file_it
    [ "$status" -eq 0 ]
}

@test "rerun: a recursive grep that nothing sorts creates nothing, and the message names the criterion and the command" {
    criteria_refused $'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    run: grep -rn x internal cmd' \
        "criterion C1: run: prints in an order that differs between machines (a recursive grep): grep -rn x internal cmd"
}

@test "rerun: a command criterion with rerun: false and a reason is filed" {
    CRITERIA_TEXT=$'criteria:\n  - id: C1\n    rule: x\n    verify: command\n    rerun: false\n    rerun_reason: it reads the CI run itself\n    no_test_reason: the command is the check' \
        body 'id: ctr_<issue number>'
    file_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 https://github.com/example-owner/demo-app/issues/7" ]
}

@test "rerun: criteria of the kinds test and manual need no run and are filed" {
    CRITERIA_TEXT=$'criteria:\n  - id: C1\n    rule: x\n    verify: test\n    tests: [TestX]\n  - id: C2\n    rule: y\n    verify: manual\n    no_test_reason: a person looks at it\nevidence:\n  - "C1: TestX fails before the fix"' \
        body 'id: ctr_<issue number>'
    file_it
    [ "$status" -eq 0 ]
}

@test "rerun: a criterion that says nothing about its test creates nothing, and every criterion is named" {
    CRITERIA_TEXT=$'criteria:\n  - id: C1\n    rule: x\n    verify: test\n  - id: C2\n    rule: y\n    verify: test\n  - id: C3\n    rule: x\n    verify: test\n  - id: C4\n    rule: y\n    verify: test\n  - id: C5\n    rule: x\n    verify: test\n    tests: [TestX]' \
        body 'id: ctr_<issue number>'
    file_it
    nothing_sent "the criteria of the contract are not valid for rerun-verify"
    local cid
    for cid in C1 C2 C3 C4; do
        [[ "$stderr" == *"criterion $cid: has neither tests: nor no_test_reason:"* ]]
    done
    # the last line is not cut off
    [[ "$stderr" == *"criterion C5: has tests:, so an item of the top-level evidence: list must name C5 and hold \"fails before the fix\" or \"fails when broken\""* ]]
}

@test "rerun: the leak gate speaks before the check of the criteria" {
    printf 'zebrafruit\n' > "$BASE/words.txt"
    CRITERIA_TEXT=$'criteria:\n  - id: C1\n    rule: zebrafruit\n    verify: command' body 'id: ctr_<issue number>'
    file_it
    nothing_sent "the leak gate found"
    [[ "$stderr" != *"rerun-verify"* ]]
}

# yaml_bytes <n> — pad the yaml block of body.md with one comment line so that the block is exactly n bytes (UTF-8)
yaml_bytes() {
    python3 - "$BASE/body.md" "$1" <<'PY'
import sys
path, target = sys.argv[1], int(sys.argv[2])
lines = open(path, encoding="utf-8").read().split("\n")
start = next(i for i, l in enumerate(lines) if l == "```yaml")
end = next(i for i in range(start + 1, len(lines)) if lines[i].startswith("```"))
size = len("\n".join(lines[start + 1:end]).encode("utf-8"))
fill = target - size - 3  # the new line is "# " + fill letters, and one more newline
assert fill >= 0, size
lines.insert(end, "# " + "a" * fill)
open(path, "w", encoding="utf-8").write("\n".join(lines))
block = "\n".join(lines[start + 1:end + 1])
assert len(block.encode("utf-8")) == target
PY
}

@test "size: a yaml block over 13000 bytes warns on stderr and is filed as before" {
    yaml_bytes 14000
    file_it
    [ "$status" -eq 0 ]
    [ "$output" = "7 https://github.com/example-owner/demo-app/issues/7" ]
    [[ "$stderr" == "WARNING: "* ]]
    [[ "$stderr" == *"is 14000 bytes"* ]]
    [[ "$stderr" == *"over 13000"* ]]
    [ "$(wc -l < "$FAKE_API/calls.log")" -eq 2 ]
    [ "$(sent POST labels)" = '["contract"]' ]
}

@test "size: a yaml block of 13000 bytes or less does not warn" {
    yaml_bytes 5000
    file_it
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"WARNING"* ]]
}

@test "size: the border is 13000 (no warning) and 13001 (warning)" {
    yaml_bytes 13000
    file_it
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"WARNING"* ]]
    body 'id: "ctr_<issue number>"   # the number of this issue'
    yaml_bytes 13001
    file_it
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"WARNING: "*"13001 bytes"* ]]
}

@test "size: no warning is printed when an earlier check refuses the body" {
    FIXES_LINE='' body 'id: ctr_<issue number>'
    yaml_bytes 14000
    file_it
    [ "$status" -eq 1 ]
    [[ "$stderr" != *"WARNING"* ]]
    [ ! -e "$FAKE_API/calls.log" ]
}
