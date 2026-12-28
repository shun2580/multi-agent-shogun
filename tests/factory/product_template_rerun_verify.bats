#!/usr/bin/env bats
# product_template_rerun_verify.bats — tests of templates/factory-product/repo/scripts/ci/rerun-verify.sh
#
# The script reruns the "run:" commands of a contract in a checkout and compares the exit code and the output with the
# verify-output blocks pasted into a pull request body. Every test builds a throwaway git repository under
# BATS_TEST_TMPDIR; nothing here touches the network, Docker or the real repository.
#
# Run: bats tests/factory/product_template_rerun_verify.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO/templates/factory-product/repo/scripts/ci/rerun-verify.sh"
    C="$BATS_TEST_TMPDIR/contract.yaml"
    BODY="$BATS_TEST_TMPDIR/body.md"
    BLOCKS="$BATS_TEST_TMPDIR/blocks.md"
    JSON="$BATS_TEST_TMPDIR/contract.json"
    export RERUN_VERIFY_SECONDS_PER_MINUTE=60
    mkrepo
}

g() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=tester -c user.email=tester@example.invalid "$@"
}

# main has one commit; the branch ctr-1-x adds b.txt on top of it. The shell stays on the branch.
mkrepo() {
    R="$(cd "$BATS_TEST_TMPDIR" && pwd -P)/repo"
    mkdir -p "$R"
    g init -q -b main "$R"
    echo one >"$R/a.txt"
    g -C "$R" add a.txt
    g -C "$R" commit -q -m one
    MAIN="$(g -C "$R" rev-parse main)"
    g -C "$R" checkout -q -b ctr-1-x
    echo two >"$R/b.txt"
    g -C "$R" add b.txt
    g -C "$R" commit -q -m two
    HEADSHA="$(g -C "$R" rev-parse HEAD)"
}

# rv <args>: runs the script at the root of the throwaway repository, with the caller's secrets in the environment
rv() {
    (cd "$R" && GITHUB_TOKEN=secret-token-value GH_TOKEN=secret-token-value bash "$SCRIPT" "$@")
}

# contract <run text>: a contract with one rerun criterion C1 (the text is indented under "run: |-") and a test criterion C2.
# C1 says why no test holds it; C2 names its test, and evidence: (written before criteria:, so that a test can append
# criteria) shows that the test can fail.
contract() {
    {
        printf 'id: ctr_1\nevidence:\n  - "C2: TestY fails when broken"\ncriteria:\n  - id: C1\n    rule: x\n    verify: command\n'
        printf '    no_test_reason: the command is the check\n'
        [ -z "${EXTRA:-}" ] || printf '%s\n' "$EXTRA"
        printf '    run: |-\n'
        printf '%s\n' "$1" | sed 's/^/      /'
        printf '  - id: C2\n    rule: y\n    verify: test\n    tests: [TestY]\n'
    } >"$C"
}

# emit: the blocks for the current contract into $BLOCKS
emit() {
    rv --emit --contract "$C" --base-ref main >"$BLOCKS"
}

# mkbody: a pull request body that holds the blocks in $BLOCKS
mkbody() {
    { printf '## Summary\n\nsomething\n\n## Result and evidence\n\n'; cat "$BLOCKS"; printf '\n'; } >"$BODY"
}

# mkjson [number]: the file the check form reads (the keys that contract-of-pr.sh prints)
mkjson() {
    python3 -I - "$C" "$BODY" "${1:-1}" "${JHEAD:-$HEADSHA}" "${JBASE:-$MAIN}" >"$JSON" <<'PY'
import json
import sys

contract, body, number, head, base = sys.argv[1:6]
print(json.dumps({
    "applicable": True,
    "contract_yaml": open(contract, encoding="utf-8").read(),
    "pr_body": open(body, encoding="utf-8", newline="").read(),
    "contract_number": int(number),
    "head_sha": head,
    "base_sha": base,
}))
PY
}

check() {
    mkjson "$@"
    rv --check --contract-json "$JSON"
}

@test "1) a block made by --emit passes --check" {
    contract 'git diff --name-status "$BASE...$HEAD"
echo done'
    emit
    grep -q "^\`\`\`verify-output C1 head=$HEADSHA base=$MAIN exit=0\$" "$BLOCKS"
    grep -q '^A	b.txt$' "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ok: 1 criterion(s) rerun"* ]]
}

@test "2) one changed character in the output fails and names the first differing line" {
    contract 'echo alpha
echo beta
echo gamma'
    emit
    sed -i 's/beta/bexa/' "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"differs from the rerun at line 2"* ]]
    [[ "$output" == *"pasted: 'bexa'"* ]]
    [[ "$output" == *"rerun: 'beta'"* ]]
}

@test "3) a changed exit code fails" {
    contract 'echo x
exit 3'
    emit
    grep -q 'exit=3$' "$BLOCKS"
    sed -i 's/exit=3/exit=0/' "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the block says exit=0 but the rerun exited with 3"* ]]
}

@test "4) a rerun criterion without a block fails" {
    contract 'echo x'
    emit
    printf '## Summary\n\nno block here\n' >"$BODY"
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"criterion C1 has no verify-output block"* ]]
}

@test "5) a block for another head fails even with the same output" {
    contract 'echo x'
    emit
    sed -i "s/head=$HEADSHA/head=$MAIN/" "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the block is for head"* ]]
}

@test "6) a block for another base fails" {
    contract 'echo x'
    emit
    sed -i "s/base=$MAIN/base=$HEADSHA/" "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the block is for base"* ]]
}

@test "7a) a second block with the same id fails" {
    contract 'echo x'
    emit
    { cat "$BLOCKS"; printf '\n'; cat "$BLOCKS"; } >"$BLOCKS.2"
    mv "$BLOCKS.2" "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"a second verify-output block for C1"* ]]
}

@test "7b) a block with an id the contract does not have fails" {
    contract 'echo x'
    emit
    { cat "$BLOCKS"; printf '\n'; sed 's/verify-output C1/verify-output C9/' "$BLOCKS"; } >"$BLOCKS.2"
    mv "$BLOCKS.2" "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"block C9 names no criterion"* ]]
}

@test "7c) a block for a rerun: false criterion fails, and that criterion is only named" {
    contract 'echo x'
    cat >>"$C" <<'EOF'
  - id: C3
    rule: z
    verify: command
    rerun: false
    rerun_reason: It reads a run of a service.
EOF
    emit
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"criterion C3 is not rerun"* ]]
    { cat "$BLOCKS"; printf '\n'; sed 's/verify-output C1/verify-output C3/' "$BLOCKS"; } >"$BLOCKS.2"
    mv "$BLOCKS.2" "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"block C3 is for a criterion that is not rerun"* ]]
}

@test "7d) a malformed verify-output header and an unclosed block fail" {
    contract 'echo x'
    emit
    sed -i "s/ exit=0/ exit=zero/" "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"has a header that is not"* ]]
    emit
    head -n -1 "$BLOCKS" >"$BLOCKS.2"
    mv "$BLOCKS.2" "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not closed"* ]]
}

@test "8) a criterion must have run: or rerun: false with a reason, exactly one of them" {
    contract 'echo x'
    # both
    sed -i 's/^    rule: x$/    rule: x\n    rerun: false\n    rerun_reason: because/' "$C"
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs exactly one of run: and rerun: false"* ]]
    # neither
    printf 'id: ctr_1\ncriteria:\n  - id: C1\n    rule: x\n    verify: command\n' >"$C"
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs exactly one of run: and rerun: false"* ]]
    # empty reason
    printf 'id: ctr_1\ncriteria:\n  - id: C1\n    rule: x\n    verify: command\n    rerun: false\n    rerun_reason: "  "\n' >"$C"
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"non-empty rerun_reason"* ]]
    # rerun: true written out
    printf 'id: ctr_1\ncriteria:\n  - id: C1\n    rule: x\n    verify: command\n    rerun: true\n    rerun_reason: because\n' >"$C"
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"rerun must be written false"* ]]
    # a run: field on a test criterion
    printf 'id: ctr_1\ncriteria:\n  - id: C1\n    rule: x\n    verify: test\n    run: echo x\n' >"$C"
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"only belong to a verify: command criterion"* ]]
    # a contract that is not readable stops --check too
    printf 'id: ctr_1\ncriteria:\n  - id: C1\n    rule: x\n    verify: command\n' >"$C"
    printf 'x\n' >"$BODY"
    run check
    echo "$output"
    [ "$status" -eq 1 ]
}

@test "8b) the lint accepts a good contract, a yaml block inside an issue body, and the placeholder id" {
    contract 'echo x'
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"2 criteria, 1 to rerun, 0 marked rerun: false"* ]]
    { printf 'summary line\n\n```yaml\n'; sed 's/^id: ctr_1$/id: ctr_<issue number>/' "$C"; printf '```\n\nmore text\n'; } >"$BODY"
    run rv --lint-contract "$BODY"
    echo "$output"
    [ "$status" -eq 0 ]
    # two yaml blocks, an unclosed one, a duplicate key
    { cat "$BODY"; printf '```yaml\nid: x\n```\n'; } >"$BODY.2"
    run rv --lint-contract "$BODY.2"
    [ "$status" -eq 1 ]
    [[ "$output" == *"exactly one is needed"* ]]
    printf '```yaml\nid: ctr_1\n' >"$BODY.3"
    run rv --lint-contract "$BODY.3"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not closed"* ]]
    printf 'id: ctr_1\nid: ctr_2\ncriteria: [{id: C1, rule: x, verify: test}]\n' >"$BODY.4"
    run rv --lint-contract "$BODY.4"
    [ "$status" -eq 1 ]
    [[ "$output" == *"duplicate key"* ]]
}

@test "9) CRLF, trailing blanks, colour codes and the root and scratch paths do not matter" {
    contract 'printf "a  \r\n"
printf "\033[31mred\033[0m\n"
pwd
echo "$TMPDIR"'
    emit
    cat "$BLOCKS"
    grep -q '^<ROOT>$' "$BLOCKS"
    grep -q '^<TMP>/tmp$' "$BLOCKS"
    # a body written by hand with CRLF line ends, trailing blanks, colours and the real path of the checkout
    {
        printf '## Evidence\r\n\r\n'
        printf '```verify-output C1 head=%s base=%s exit=0\r\n' "$HEADSHA" "$MAIN"
        printf 'a   \r\n\033[1;32mred\033[0m  \r\n%s\r\n<TMP>/tmp\r\n\r\n\r\n' "$R"
        printf '```\r\n'
    } >"$BODY"
    run check
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "10a) a mask hides what changes between runs; without it the check fails" {
    contract 'date +%N'
    emit
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    EXTRA="    mask: ['[0-9]+']"
    contract 'date +%N'
    emit
    grep -q '^<MASK>$' "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "10b) a mask that matches everything, the empty text, or is not an expression is refused" {
    local bad
    for bad in "'.*'" "'x*'" "'('" "'.+'" "''" "'\\S+'" "'[a-z]+'"; do
        EXTRA="    mask: [$bad]"
        contract 'echo x'
        run rv --lint-contract "$C"
        echo "mask $bad: $output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"mask"* ]]
    done
    EXTRA="    mask: [a, b, c, d, e, f, g, h, i, j, k]"
    contract 'echo x'
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"at most 10 patterns"* ]]
}

@test "11) a run that exceeds timeout_minutes fails (a minute is one second here)" {
    EXTRA="    timeout_minutes: 1"
    contract 'sleep 5'
    export RERUN_VERIFY_SECONDS_PER_MINUTE=1
    SECONDS=0
    run rv --emit --contract "$C" --base-ref main
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"did not finish within 1 minute(s)"* ]]
    [ "$SECONDS" -lt 4 ]
}

@test "11b) timeout_minutes must be 1 to 30 and the limits must add up to at most 50" {
    local bad
    for bad in 0 31 1.5 "'5'" true; do
        EXTRA="    timeout_minutes: $bad"
        contract 'echo x'
        run rv --lint-contract "$C"
        echo "timeout_minutes $bad: $output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"timeout_minutes must be a whole number from 1 to 30"* ]]
    done
    cat >"$C" <<'EOF'
id: ctr_1
criteria:
  - {id: C1, rule: x, verify: command, run: echo 1, timeout_minutes: 30}
  - {id: C2, rule: x, verify: command, run: echo 2, timeout_minutes: 21}
EOF
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"add up to 51 minutes"* ]]
}

@test "12) an output of 201 lines fails, 200 lines pass" {
    contract 'seq 1 201'
    run rv --emit --contract "$C" --base-ref main
    echo "$output" | head -n 5
    [ "$status" -eq 1 ]
    [[ "$output" == *"more than 200 lines or 16 KiB"* ]]
    contract 'seq 1 200'
    emit
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 0 ]
    contract 'head -c 17000 /dev/zero | tr "\0" "x"; echo'
    run rv --emit --contract "$C" --base-ref main
    [ "$status" -eq 1 ]
    [[ "$output" == *"more than 200 lines or 16 KiB"* ]]
}

@test "13) output with a run of backticks gets a longer fence and survives the round trip" {
    contract 'printf "%s\n" "text" "\`\`\`" "\`\`\`\`" "\`\`\`verify-output C1 head=x" "end"'
    emit
    cat "$BLOCKS"
    head -n 1 "$BLOCKS" | grep -q '^`````verify-output C1 '
    [ "$(tail -n 1 "$BLOCKS")" = '`````' ]
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "14) the run sees only the fixed variables, never the caller's token" {
    contract 'env | sort'
    emit
    cat "$BLOCKS"
    ! grep -q 'GITHUB_TOKEN\|GH_TOKEN\|secret-token-value' "$BLOCKS" || false
    grep -q "^BASE=$MAIN\$" "$BLOCKS"
    grep -q "^HEAD=$HEADSHA\$" "$BLOCKS"
    grep -q '^HOME=<TMP>/home$' "$BLOCKS"
    grep -q '^TMPDIR=<TMP>/tmp$' "$BLOCKS"
    grep -q '^TZ=UTC$' "$BLOCKS"
    grep -q '^LC_ALL=C.UTF-8$' "$BLOCKS"
    grep -q '^NO_COLOR=1$' "$BLOCKS"
    grep -q '^TERM=dumb$' "$BLOCKS"
    grep -q '^PATH=' "$BLOCKS"
    # the variables the script gets from its caller and does not list are not passed on
    local names
    names="$(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$BLOCKS" | sort | tr '\n' ' ')"
    echo "names: $names"
    [ "$names" = "BASE GIT_CONFIG_NOSYSTEM HEAD HOME LANG LC_ALL NO_COLOR PATH PWD SHLVL TERM TMPDIR TZ _ " ]
}

@test "14b) the run reads nothing from standard input and runs at the root of the checkout" {
    contract 'cat; pwd; ls'
    emit
    cat "$BLOCKS"
    grep -q '^<ROOT>$' "$BLOCKS"
    grep -q '^a.txt$' "$BLOCKS"
    grep -q '^b.txt$' "$BLOCKS"
}

@test "15) a contract with no command criterion passes with a notice" {
    printf 'id: ctr_1\ncriteria:\n  - {id: C1, rule: x, verify: test}\n  - {id: C2, rule: y, verify: manual}\n' >"$C"
    printf '## Summary\n' >"$BODY"
    run check
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"no criterion to rerun"* ]]
    # a block with nothing to belong to still fails
    printf '```verify-output C1 head=%s base=%s exit=0\nx\n```\n' "$HEADSHA" "$MAIN" >"$BODY"
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is for a criterion that is not rerun"* ]]
}

@test "16) BASE...HEAD is aligned to the merge base when the base branch has moved on" {
    contract 'git diff --name-status "$BASE...$HEAD"
git diff --name-only "$BASE" "$HEAD"'
    emit
    cat "$BLOCKS"
    [ "$(grep -c '^A	b.txt$' "$BLOCKS")" -eq 1 ]
    # main moves on after the blocks were made; the event's base commit is the new tip of main
    g -C "$R" checkout -q main
    echo three >"$R/c.txt"
    g -C "$R" add c.txt
    g -C "$R" commit -q -m three
    NEWMAIN="$(g -C "$R" rev-parse main)"
    g -C "$R" checkout -q ctr-1-x
    [ "$NEWMAIN" != "$MAIN" ]
    mkbody
    JBASE="$NEWMAIN" run check
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "17) the checkout must be at the pull request head, and the contract id must match the issue" {
    contract 'echo x'
    emit
    mkbody
    JHEAD="$MAIN" run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"check out the head commit"* ]]
    run check 2
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the contract says ctr_1 but the pull request closes issue #2"* ]]
}

@test "18) a fence inside another fence is not read as a block, and a tilde fence is ignored" {
    contract 'echo x'
    emit
    {
        printf '~~~\n'
        cat "$BLOCKS"
        printf '\n~~~\n'
    } >"$BODY"
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"has no verify-output block"* ]]
}

@test "19) a failing run is recorded with its exit code and its error output" {
    contract 'echo out
echo err >&2
no_such_command_here
exit 7'
    emit
    cat "$BLOCKS"
    head -n 1 "$BLOCKS" | grep -q 'exit=7$'
    grep -q '^out$' "$BLOCKS"
    grep -q '^err$' "$BLOCKS"
    grep -q '^<TMP>/run.sh: line 3: no_such_command_here: command not found$' "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "20) usage errors exit 2, and the log never carries more than the differing lines" {
    run rv
    [ "$status" -eq 2 ]
    run rv --emit --contract "$C"
    [ "$status" -eq 2 ]
    run rv --nonsense
    [ "$status" -eq 2 ]
    contract 'echo "::set-output name=x::y"
echo line2'
    emit
    sed -i 's/^line2$/line3/' "$BLOCKS"
    mkbody
    run check
    echo "$output"
    [ "$status" -eq 1 ]
    # every line of the log that starts with :: is one of our own error or notice lines
    ! printf '%s\n' "$output" | grep -E '^::' | grep -vE '^::(error|notice)::rerun-verify: ' || false
}

@test "21) the script is executable, has no local path or secret, and the stray scratch directories are removed" {
    [ -x "$SCRIPT" ]
    run grep -nE "/ho""me/|$(id -un)" "$SCRIPT"
    [ "$status" -eq 1 ]
    contract 'echo x'
    local before after
    before="$(ls -d "${TMPDIR:-/tmp}"/rerun-verify.* 2>/dev/null | wc -l)"
    emit
    after="$(ls -d "${TMPDIR:-/tmp}"/rerun-verify.* 2>/dev/null | wc -l)"
    [ "$after" -le "$before" ]
}

@test "22) the JSON that contract-of-pr.sh really prints (from a fake API) is read by --check as it is" {
    local cop="$REPO/templates/factory-product/repo/scripts/ci/contract-of-pr.sh"
    local srv="$BATS_TEST_TMPDIR/srv" port i
    mkdir -p "$srv"
    : >"$srv/requests.jsonl"
    : >"$srv/mode"
    contract 'echo hello'
    emit
    # the pull request body: the one closing line, then the blocks --emit made
    { printf 'Closes #1\n\n'; cat "$BLOCKS"; printf '\n'; } >"$BODY"
    python3 -I - "$srv/world.json" "$C" "$BODY" "$HEADSHA" "$MAIN" <<'PY'
import json
import sys

path, contract_file, body_file, head, base = sys.argv[1:6]
contract = open(contract_file, encoding="utf-8").read()
body = open(body_file, encoding="utf-8", newline="").read()
repo = {"id": 11, "full_name": "fake-owner/fake-repo"}
world = {
    "pulls": {"7": {
        "number": 7, "state": "open", "title": "A change", "body": body,
        "user": {"login": "fake-owner", "type": "User"},
        "head": {"sha": head, "ref": "ctr-1-x", "repo": dict(repo)},
        "base": {"sha": base, "ref": "main", "repo": dict(repo)},
    }},
    "issues": {"1": {
        "number": 1, "state": "open", "body": "# Contract 1\n\n```yaml\n" + contract + "```\n",
        "repository_url": "http://127.0.0.1:PORT/repos/fake-owner/fake-repo",
        "labels": [{"name": "contract"}, {"name": "approved"}],
    }},
    "events": {"1": [
        {"id": 100, "event": "labeled", "created_at": "2026-12-01T10:00:00Z", "label": {"name": "contract"},
         "actor": {"login": "fake-writer[bot]", "type": "Bot"}, "performed_via_github_app": {"id": 1}},
        {"id": 101, "event": "labeled", "created_at": "2026-12-01T10:05:00Z", "label": {"name": "approved"},
         "actor": {"login": "fake-owner", "type": "User"}, "performed_via_github_app": None},
    ]},
    "graphql": {"data": {"repository": {"issue": {"lastEditedAt": None}}}},
}
json.dump(world, open(path, "w"))
PY
    python3 "$REPO/tests/factory/contract_of_pr_fake_api.py" "$srv" >"$srv/server.log" 2>&1 </dev/null 3>&- &
    disown
    for i in $(seq 100); do
        [ -s "$srv/port" ] && break
        sleep 0.1
    done
    port="$(cat "$srv/port")"
    sed -i "s/PORT/$port/" "$srv/world.json"
    echo '{"pull_request":{"number":7,"body":"Closes #1","head":{"sha":"'"$HEADSHA"'"},"base":{"sha":"'"$MAIN"'"}}}' >"$BATS_TEST_TMPDIR/event.json"
    run --separate-stderr env -i PATH="$PATH" \
        GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/event.json" GITHUB_HEAD_REF=ctr-1-x \
        GITHUB_REPOSITORY=fake-owner/fake-repo GITHUB_REPOSITORY_OWNER=fake-owner \
        GITHUB_API_URL="http://127.0.0.1:$port" GH_TOKEN="fake-read-token-3f9a7c21d0" bash "$cop"
    : >"$srv/stop"
    echo "$stderr"
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" >"$JSON"
    # the file is exactly what contract-of-pr.sh printed, not one that this test shaped
    [[ "$output" == *'"contract_yaml"'* && "$output" == *'"head_sha"'* && "$output" == *'"contract_number": 1'* ]]
    run rv --check --contract-json "$JSON"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"criterion C1: the rerun gives the pasted exit code and output"* ]]
}

# ── a draft's placeholder in angle brackets ────────────────────────────

# lint_refuses <text expected in the message>: the lint of $C exits 1 and names the field
lint_refuses() {
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"still holds the placeholder"* ]]
    [[ "$output" == *"$1"* ]]
}

@test "23) the lint refuses a placeholder left in run:, in capitals or not, and names the field and the text" {
    contract 'want=<BLOB ID OF THE AFTER FILE>'
    lint_refuses "criteria[C1].run still holds the placeholder <BLOB ID OF THE AFTER FILE>"
    contract 'echo ok
want=<blob id>'
    lint_refuses "criteria[C1].run line 2 still holds the placeholder <blob id>"
    contract 'echo <...>'
    lint_refuses "<...>"
    contract 'echo <番号>'
    lint_refuses "<番号>"
    contract 'echo <名>'
    lint_refuses "<名>"
    # one finding: one error line
    [ "$(printf '%s\n' "$output" | grep -c '^::error::')" -eq 1 ]
}

@test "24) the lint refuses a placeholder left in the rule and in other values" {
    contract 'echo ok'
    sed -i 's/^    rule: x$/    rule: fill in <the id>/' "$C"
    lint_refuses "criteria[C1].rule still holds the placeholder <the id>"
    contract 'echo ok'
    printf 'intent: add <Thing>\n' >>"$C"
    lint_refuses "intent still holds the placeholder <Thing>"
    contract 'echo ok'
    sed -i 's/^id: ctr_1$/id: ctr_<number>/' "$C"
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no id of the form ctr_<number>"* ]]
    # rerun_reason is a value too
    printf 'id: ctr_1\ncriteria:\n  - id: C1\n    rule: x\n    verify: command\n    rerun: false\n    rerun_reason: <reason>\n' >"$C"
    lint_refuses "criteria[C1].rerun_reason still holds the placeholder <reason>"
}

@test "25) the lint lets through angle brackets that are not a placeholder" {
    contract 'sort < in.txt > out.txt
cat <<HERE >o
hello
HERE
cat <<-"END"
	plain text
END
[ 1 < 2 ] && echo "a<b && c>d"
if [ "$i"<"$n" ]; then :; fi
while read -r l; do :; done <in.txt >out.txt
diff <(echo a) <(echo b)
echo "<div>x</div><br/><p>y</p>"
awk "$1<$2 && $3>0" x
echo a >&2 <&0'
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the contract is readable"* ]]
}

@test "26) the lint does not read a mask pattern: a named group is a regular expression, not a placeholder" {
    EXTRA="    mask: ['(?P<hash>[0-9a-f]{7})']" contract 'echo ok'
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "27) the placeholder id is accepted for a draft and refused with --filed; a filed id passes both" {
    contract 'echo ok'
    sed -i 's/^id: ctr_1$/id: ctr_<issue number>/' "$C"
    run rv --lint-contract "$C"
    [ "$status" -eq 0 ]
    run rv --lint-contract --filed "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no id of the form ctr_<number>"* ]]
    contract 'echo ok'
    run rv --lint-contract --filed "$C"
    [ "$status" -eq 0 ]
    # text around the yaml block of an issue body is not read; a placeholder inside the block is
    { printf 'A summary with <anything> in it.\n\n```yaml\n'; cat "$C"; printf '```\n'; } >"$BODY"
    run rv --lint-contract --filed "$BODY"
    [ "$status" -eq 0 ]
    sed -i 's/echo ok/want=<BLOB ID>/' "$C"
    { printf 'A summary.\n\n```yaml\n'; cat "$C"; printf '```\n'; } >"$BODY"
    run rv --lint-contract --filed "$BODY"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"criteria[C1].run still holds the placeholder <BLOB ID>"* ]]
}

@test "28) --emit and --check do not look for a placeholder: only the lint does" {
    contract 'echo <name>'
    emit
    mkbody
    mkjson
    run rv --check --contract-json "$JSON"
    echo "$output"
    [ "$status" -eq 0 ]
}

# ── after_merge: evidence that is read after the merge ─────────────────

READABLE="rerun-verify: the contract is readable: 2 criteria, 1 to rerun, 0 marked rerun: false"

# after_merge <yaml of the value>: a good contract with the key after_merge added
after_merge() {
    contract 'echo ok'
    printf 'after_merge:%s\n' "$1" >>"$C"
}

after_merge_refused() {
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"after_merge must be a non-empty list of non-empty texts"* ]]
}

@test "29) a contract without after_merge lints as before" {
    contract 'echo ok'
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = "$READABLE" ]
}

@test "30) an empty after_merge list, or the key without a value, is refused" {
    after_merge ' []'
    after_merge_refused
    after_merge ''
    after_merge_refused
}

@test "31) after_merge as a list of texts passes, filed or not, and inside an issue body" {
    after_merge $'\n  - The check run on the merge commit of main\n  - "The run of the next day: its conclusion"'
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = "$READABLE" ]
    run rv --lint-contract --filed "$C"
    [ "$status" -eq 0 ]
    { printf 'A summary.\n\n```yaml\n'; cat "$C"; printf '```\n'; } >"$BODY"
    run rv --lint-contract --filed "$BODY"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "32) after_merge with an item that is not a text, or is blank, is refused" {
    local item
    for item in '1' 'true' 'null' '{a: b}' '[a]' '""' '"  "' 'the check run: success'; do
        after_merge $'\n  - a good text\n  - '"$item"
        echo "item: $item"
        after_merge_refused
    done
}

@test "33) after_merge that is not a list is refused" {
    local value
    for value in ' a text' ' 1' ' false' ' {a: b}'; do
        after_merge "$value"
        echo "value: $value"
        after_merge_refused
    done
}

@test "34) a placeholder left in after_merge is refused by the lint" {
    after_merge $'\n  - the run of <workflow name>'
    lint_refuses "after_merge[1] still holds the placeholder <workflow name>"
}

@test "35) --emit and --check do not read after_merge" {
    after_merge ' []'
    emit
    mkbody
    mkjson
    run rv --check --contract-json "$JSON"
    echo "$output"
    [ "$status" -eq 0 ]
}

# ── a run: whose output order differs between machines ─────────────────

# order_refuses <run text> [<command text in the message>]: the lint of a contract with this run: exits 1
order_refuses() {
    contract "$1"
    run rv --lint-contract "$C"
    echo "run: $1 => $output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"criterion C1: run: prints in an order that differs between machines"* ]]
    [[ "$output" == *"${2:-$1}"* ]]
    [[ "$output" == *"git grep or git ls-files, or pipe into | LC_ALL=C sort"* ]]
}

# order_accepts <run text>
order_accepts() {
    contract "$1"
    run rv --lint-contract "$C"
    echo "run: $1 => $output"
    [ "$status" -eq 0 ]
}

# The run: of a filed contract whose pasted output CI could not repeat, and the same run: after the fix.
ROUTES_HEAD="grep -nE 'NewQueryService|queries: ' cmd/api/main.go
f='internal/repository/reader.go internal/usecase/query.go'
ls \$f && { grep -nE 'FOR (UPDATE|SHARE)|BeginTx' \$f; [ \$? -eq 1 ] && echo 'no lock'; }"

@test "36) the run: of a real contract is refused before the fix and accepted after it" {
    local before="grep -rn 'Protected(\"GET ' --include='*.go' --exclude='*_test.go' internal cmd"
    order_refuses "$before
$ROUTES_HEAD" "(a recursive grep): $before --"
    [ "$(printf '%s\n' "$output" | grep -c '^::error::')" -eq 1 ]
    order_accepts "git grep -n 'Protected(\"GET ' -- 'internal/*.go' 'cmd/*.go' ':!*_test.go'
$ROUTES_HEAD"
}

@test "37) the lint refuses a walk whose order can reach the output" {
    local run
    for run in \
        'grep -r x .' 'grep -R x .' 'grep -nr x .' 'grep x . --recursive' 'egrep -r x .' 'fgrep -rl x .' 'rgrep x .' \
        'grep -rc x .' 'grep -d recurse x .' 'LC_ALL=C grep -rn x .' 'env A=1 timeout 10 find .' \
        "find . -name '*.go'" 'ls -U' 'ls -lt docs' 'rg -n x src' \
        "awk '{a[\$1]=1} END {for (k in a) print k}' a.txt"; do
        order_refuses "$run"
    done
    # in a pipeline the message names the command that walks
    order_refuses 'find . | head -3 | sort' 'find .'
    order_refuses 'grep -r x . | uniq | sort' 'grep -r x .'
    order_refuses 'find . | sort -R' 'find .'
    order_refuses 'find . | sort -s -k1,1' 'find .'
    order_refuses 'git ls-files | xargs -P4 -n1 sha256sum' 'xargs -P4 -n1 sha256sum'
    order_refuses '! grep -rn x .' 'grep -rn x .'
    order_refuses 'echo "$(grep -rl x .)"' 'grep -rl x .'
    order_refuses 'for f in $(find .); do echo "$f"; done' 'find .'
    order_refuses 'while read -r f; do echo "$f"; done < <(find .)' 'find .'
    order_refuses 'echo $(find .) | sort' 'find .'
    order_refuses 'bash -c "grep -r x ."' 'grep -r x .'
    order_refuses 'ls a.txt | xargs grep -r x' 'xargs grep -r x'
    order_refuses 'echo ok
find . |
  grep go' 'find .'
    order_refuses 'grep -rn x \
  internal cmd' 'grep -rn x internal cmd'
}

@test "38) the lint lets through what cannot change the output, and text that is not a command" {
    local run
    for run in \
        "git grep -n 'grep -r'" 'git ls-files | grep x' "grep -n 'grep -r' a.txt" 'grep -e -r a.txt' "echo 'find .' # grep -r x ." \
        'grep -rq x .' 'grep -c x a.txt' 'grep -r x . >/dev/null' 'find . -maxdepth 0' 'ls -R' 'ls *.txt' \
        'grep -rn x . | LC_ALL=C sort' 'find . -type f | sort | head -1' 'grep -rl x . | wc -l' 'find . | grep -q .' \
        'find . | grep go | sed s/a/b/ | sort -u' '(cd a && find . -type f) | sort' '{ grep -r a .; find .; } | sort' \
        'for f in $(find .); do echo "$f"; done | sort' 'find . | while read -r f; do echo "$f"; done | sort' \
        'test -z "$(find . -name a)"' '[ -n "$(grep -rl x .)" ] && echo yes' 'echo "$(find . | sort)"' 'sort <(find .)' \
        'rg --sort path x .' 'cat a.txt | rg x' "awk '{a[\$1]=1} END {for (k in a) print k}' a.txt | sort"; do
        order_accepts "$run"
    done
    order_accepts 'cat <<"HERE"
find .
$(find .)
HERE'
    order_accepts 'grep -rn x . |
  # the order is made here
  sort'
}

@test "39) --emit and --check do not look at the order: a filed contract with a recursive grep still runs" {
    contract "grep -rn o --include='*.txt' ."
    emit
    mkbody
    mkjson
    run rv --check --contract-json "$JSON"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ok: 1 criterion(s) rerun"* ]]
    run rv --lint-contract "$C"
    [ "$status" -eq 1 ]
}

# ── the test that holds each criterion ─────────────────────────────────

# duty <yaml of the fields of C1 (4 spaces)> [yaml text put before criteria:]: a contract with one test criterion C1
duty() {
    {
        printf 'id: ctr_1\n'
        [ -z "${2:-}" ] || printf '%s\n' "$2"
        printf 'criteria:\n  - id: C1\n    rule: x\n    verify: test\n'
        [ -z "$1" ] || printf '%s\n' "$1"
    } >"$C"
}

# duty_refused <text expected in the message>: exit 1 with exactly one error line
duty_refused() {
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"$1"* ]]
    [ "$(printf '%s\n' "$output" | grep -c '^::error::')" -eq 1 ]
}

duty_accepted() {
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the contract is readable"* ]]
}

PROOF=$'evidence:\n  - "C1: TestX fails before the fix"'
NO_PROOF='criterion C1: has tests:, so an item of the top-level evidence: list must name C1 and hold "fails before the fix" or "fails when broken"'

@test "40) a criterion needs exactly one of tests: and no_test_reason:, whatever its verify kind" {
    duty ''
    duty_refused "criterion C1: has neither tests: nor no_test_reason: (write exactly one)"
    duty $'    tests: [TestX]\n    no_test_reason: docs only' "$PROOF"
    duty_refused "criterion C1: has both tests: and no_test_reason: (write exactly one)"
    duty ''
    sed -i 's/verify: test/verify: manual/' "$C"
    duty_refused "criterion C1: has neither tests: nor no_test_reason:"
    duty '    run: echo x'
    sed -i 's/verify: test/verify: command/' "$C"
    duty_refused "criterion C1: has neither tests: nor no_test_reason:"
    duty '    no_test_reason: docs only'
    duty_accepted
    duty '    tests: [TestX, "the page opens"]' "$PROOF"
    duty_accepted
}

@test "41) tests: must be a non-empty list of names, no_test_reason: one non-empty line" {
    local bad
    for bad in ' []' '' ' TestX' ' [""]' ' ["  "]' ' [1]' ' [TestX, null]' ' {a: b}'; do
        duty "    tests:$bad" "$PROOF"
        echo "tests:$bad"
        duty_refused "criterion C1: tests: must be a non-empty list of non-empty test names"
    done
    for bad in ' ""' ' "  "' '' ' 1' ' false' ' [docs only]' $' |\n      one\n      two'; do
        duty "    no_test_reason:$bad"
        echo "no_test_reason:$bad"
        duty_refused "criterion C1: no_test_reason: must be one line of non-empty text"
    done
    duty $'    no_test_reason: |\n      docs only'
    duty_accepted
}

@test "42) a criterion with tests: needs an item of evidence: that names it and holds one of the two marks" {
    local evidence
    for evidence in \
        '' \
        'evidence: [the output of the tests]' \
        $'evidence:\n  - "C1: TestX passes"' \
        $'evidence:\n  - "TestX fails when broken"' \
        $'evidence:\n  - "C1: TestX passes"\n  - "the new test fails before the fix"' \
        $'evidence:\n  - "C10: TestX fails when broken"' \
        $'evidence:\n  - "C1.2 and XC1 and C1-a: TestX fails when broken"' \
        $'evidence:\n  - C1: TestX fails when broken' \
        'evidence: "C1: TestX fails when broken"'; do
        duty '    tests: [TestX]' "$evidence"
        echo "evidence: $evidence"
        duty_refused "$NO_PROOF"
    done
    for evidence in \
        "$PROOF" \
        $'evidence:\n  - "C1: TestX fails when broken"' \
        $'evidence:\n  - "A broken copy: TestX fails when broken (C1)."' \
        $'evidence:\n  - "C9, C1: TestX fails when broken"' \
        $'evidence:\n  - |-\n    For C1: the new test alone fails\n    before the fix, with the line it printed.' \
        $'evidence:\n  - "C1のテスト: TestX fails when broken"'; do
        duty '    tests: [TestX]' "$evidence"
        echo "evidence: $evidence"
        duty_accepted
    done
    # no proof is asked for a criterion without a test
    duty '    no_test_reason: docs only' 'evidence: []'
    duty_accepted
}

@test "43) a range of criteria in evidence: names none of them, a list names each" {
    local range
    for range in 'C1 to C3' 'C1 through C3' 'C1-C3' 'C1 - C3' 'C1〜C3' 'C1～C3' 'C1–C3' 'C1~C3' 'C1...C3' 'C1〜3'; do
        {
            printf 'id: ctr_1\nevidence:\n  - "%s: fails when broken"\ncriteria:\n' "$range"
            printf '  - {id: %s, rule: x, verify: test, tests: [TestX]}\n' C1 C2 C3
        } >"$C"
        run rv --lint-contract "$C"
        echo "$range: $output"
        [ "$status" -eq 1 ]
        [ "$(printf '%s\n' "$output" | grep -c '^::error::.*has tests:')" -eq 3 ]
    done
    sed -i 's/"C1〜3: /"C1, C2, C3: /' "$C"
    duty_accepted
}

@test "44) the lint names every criterion that lacks something, one line each" {
    {
        printf 'id: ctr_1\ncriteria:\n'
        printf '  - {id: C1, rule: x, verify: test}\n'
        printf '  - {id: C2, rule: x, verify: test, tests: []}\n'
        printf '  - {id: C3, rule: x, verify: test, no_test_reason: docs only}\n'
    } >"$C"
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [ "$(printf '%s\n' "$output" | grep -c '^::error::')" -eq 3 ]
    [[ "$output" == *"criterion C1: has neither"* ]]
    [[ "$output" == *"criterion C2: tests: must be"* ]]
    [[ "$output" == *"criterion C2: has tests:, so"* ]]
    [[ "$output" != *"criterion C3"* ]]
}

@test "45) a dependency contract that names a standing approval is not asked; the standing contract itself is" {
    # its criteria are those of the standing contract word for word, which may have been approved without the fields
    duty '' 'standing_approval: 100'
    duty_accepted
    sed -i 's/^id: ctr_1$/id: ctr_<issue number>/' "$C"
    duty_accepted
    duty '' 'standing_for: deps_only'
    duty_refused "criterion C1: has neither"
    # both keys, or a value that is not an issue number, do not take the contract out of the check
    local head
    for head in $'standing_for: deps_only\nstanding_approval: 100' 'standing_approval: "100"' 'standing_approval: true' \
        'standing_approval: 0' 'standing_approval:' 'standing_approval: [100]'; do
        duty '' "$head"
        echo "$head"
        duty_refused "criterion C1: has neither"
    done
}

@test "46) a placeholder left in tests: or no_test_reason: is refused" {
    duty '    tests: [<test name>]' "$PROOF"
    lint_refuses "criteria[C1].tests[1] still holds the placeholder <test name>"
    duty '    no_test_reason: <reason>'
    lint_refuses "criteria[C1].no_test_reason still holds the placeholder <reason>"
}

@test "47) --emit and --check do not ask for tests: or no_test_reason:, the lint does" {
    printf 'id: ctr_1\ncriteria:\n  - {id: C1, rule: x, verify: command, run: echo ok}\n  - {id: C2, rule: y, verify: test}\n' >"$C"
    emit
    mkbody
    mkjson
    run rv --check --contract-json "$JSON"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ok: 1 criterion(s) rerun"* ]]
    run rv --lint-contract "$C"
    echo "$output"
    [ "$status" -eq 1 ]
    [ "$(printf '%s\n' "$output" | grep -c '^::error::.*has neither')" -eq 2 ]
}
