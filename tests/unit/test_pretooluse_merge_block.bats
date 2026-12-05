#!/usr/bin/env bats
# scripts/pretooluse_merge_block.sh: direct pull request merge calls typed into the shell are denied.
# Every case only feeds a command string to the hook; no merge call is ever executed and no network
# is used. The ntfy script is replaced by a stub.

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    HOOK="$PROJECT_ROOT/scripts/pretooluse_merge_block.sh"
    SETTINGS_JSON="$PROJECT_ROOT/.claude/settings.json"
    PY="$PROJECT_ROOT/.venv/bin/python3"
    TEST_TMP="$(mktemp -d)"
    LOG_FILE="$TEST_TMP/logs/merge_block.log"
    NTFY_LOG="$TEST_TMP/ntfy.log"
    NTFY_STUB="$TEST_TMP/ntfy_stub.sh"
    printf '#!/usr/bin/env bash\necho "NOTIFIED $1" >> "%s"\n' "$NTFY_LOG" > "$NTFY_STUB"
    for v in enforce observe off; do
        printf 'features:\n  pr_merge_block_enabled: %s\n' "$v" > "$TEST_TMP/$v.yaml"
    done
    SETTINGS="$TEST_TMP/enforce.yaml"
    PYTHON_FOR_HOOK="$PY"
}

teardown() {
    rm -rf "${TEST_TMP:?}"
}

payload() { # command [tool_name]
    "$PY" -I -c 'import json, sys; print(json.dumps({"session_id": "t1", "tool_name": sys.argv[2], "tool_input": {"command": sys.argv[1]}}))' "$1" "${2:-Bash}"
}

hook() { # command [tool_name]
    payload "$1" "${2:-Bash}" > "$TEST_TMP/p.json"
    run env MERGE_BLOCK_SETTINGS="$SETTINGS" MERGE_BLOCK_LOG="$LOG_FILE" \
        MERGE_BLOCK_NTFY_SCRIPT="$NTFY_STUB" MERGE_BLOCK_PYTHON="$PYTHON_FOR_HOOK" \
        bash -c 'bash "$1" < "$2"' _ "$HOOK" "$TEST_TMP/p.json"
}

denied() { # command...
    local c failed=0
    for c in "$@"; do
        hook "$c"
        if [ "$status" -ne 0 ] || [[ "$output" != *'"permissionDecision": "deny"'* ]]; then
            echo "NOT DENIED (status=$status): $c -> $output"
            failed=1
        fi
    done
    return "$failed"
}

allowed() { # command...
    local c failed=0
    for c in "$@"; do
        hook "$c"
        if [ "$status" -ne 0 ] || [ -n "$output" ]; then
            echo "NOT ALLOWED (status=$status): $c -> $output"
            failed=1
        fi
    done
    return "$failed"
}

# ---- denied: the five forms with gh, gh-factory and curl ----

@test "deny: gh pr merge with gh" {
    denied 'gh pr merge 14' \
        'gh pr merge --squash --auto 14' \
        'gh -R owner/repo pr merge 14' \
        'gh pr --repo owner/repo merge 14' \
        '/usr/bin/gh pr merge 14' \
        'gh pr "merge" 14'
}

@test "deny: gh pr merge with gh-factory" {
    denied 'scripts/factory/gh-factory demo pr merge 14' \
        'bash scripts/factory/gh-factory demo pr merge 14 --squash' \
        '"$ROOT/scripts/factory/gh-factory" demo pr -R owner/repo merge 14'
}

@test "deny: REST pulls/<n>/merge with gh, gh-factory and curl" {
    denied 'gh api -X PUT repos/owner/repo/pulls/14/merge' \
        'gh api --method PUT /repos/{owner}/{repo}/pulls/14/merge -f merge_method=squash' \
        'scripts/factory/gh-factory demo api -X PUT repos/owner/repo/pulls/14/merge' \
        'scripts/factory/gh-factory demo api "repos/owner/repo/pulls/${PR}/merge" -X PUT' \
        'gh api -X PUT repos/owner/repo/pulls/$(cat n.txt)/merge' \
        'curl -X PUT https://api.github.com/repos/owner/repo/pulls/14/merge' \
        'curl -sS --request PUT "https://api.github.com/repos/owner/repo/pulls/14/merge" -d @body.json' \
        'wget --method=PUT https://api.github.com/repos/owner/repo/pulls/14/merge'
}

@test "deny: pulls/<n>/merge without an explicit method (closed side, GET included)" {
    denied 'gh api repos/owner/repo/pulls/14/merge'
}

@test "deny: REST branch merge API repos/<owner>/<repo>/merges" {
    denied 'gh api repos/owner/repo/merges -f base=main -f head=x' \
        'scripts/factory/gh-factory demo api -X POST repos/owner/repo/merges --input body.json' \
        'curl -X POST https://api.github.com/repos/owner/repo/merges -d "{}"' \
        'gh api repos/$REPO/merges -f base=main'
}

@test "deny: GraphQL mergePullRequest with gh, gh-factory and curl" {
    denied "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"X\"}) { clientMutationId } }'" \
        "scripts/factory/gh-factory demo api graphql -f query='mutation{mergePullRequest(input:{pullRequestId:\"X\"}){clientMutationId}}'" \
        "curl -X POST https://api.github.com/graphql -d '{\"query\":\"mutation{mergePullRequest(input:{})}\"}'"
}

@test "deny: GraphQL enablePullRequestAutoMerge with gh, gh-factory and curl" {
    denied "gh api graphql -f query='mutation{enablePullRequestAutoMerge(input:{pullRequestId:\"X\"}){clientMutationId}}'" \
        "scripts/factory/gh-factory demo api graphql -f query='mutation{enablePullRequestAutoMerge(input:{})}'" \
        "curl https://api.github.com/graphql --data '{\"query\":\"mutation{enablePullRequestAutoMerge(input:{})}\"}'"
}

@test "deny: calls behind compound commands, wrappers and nested shells" {
    denied 'cd /tmp && gh pr merge 14' \
        'gh pr view 14; gh pr merge 14' \
        $'echo start\ngh pr merge 14' \
        $'gh pr \\\n merge 14' \
        'GH_TOKEN=x gh pr merge 14' \
        'env GH_TOKEN=x timeout 60 gh pr merge 14' \
        'nohup gh pr merge 14 &' \
        '( gh pr merge 14 )' \
        'if true; then gh pr merge 14; fi' \
        'bash -c "gh pr merge 14"' \
        "sh -lc 'curl -X PUT https://api.github.com/repos/o/r/pulls/1/merge'" \
        'eval "gh pr merge 14"' \
        'echo "$(gh pr merge 14)"' \
        'echo `gh pr merge 14`' \
        'x=$(gh api -X PUT repos/o/r/pulls/1/merge)' \
        'find . -maxdepth 0 -exec gh pr merge 14 \;' \
        '$GH pr merge 14'
}

@test "deny: text that reaches a shell, xargs or a request body through stdin or a variable" {
    denied 'echo "gh pr merge 14" | bash' \
        "printf '%s' 'gh pr merge 14' | sh" \
        'bash <<< "gh pr merge 14"' \
        $'bash <<\'EOF\'\ngh pr merge 14\nEOF' \
        $'cat <<\'EOF\' | bash\ngh pr merge 14\nEOF' \
        'echo repos/o/r/pulls/1/merge | xargs gh api -X PUT' \
        'echo 14 | xargs gh pr merge' \
        "echo '{\"query\":\"mutation{mergePullRequest(input:{})}\"}' | gh api graphql --input -" \
        $'gh api graphql --input - <<EOF\n{"query":"mutation{mergePullRequest(input:{})}"}\nEOF' \
        $'curl -d @- https://api.github.com/graphql <<EOF\n{"query":"mutation{enablePullRequestAutoMerge(input:{})}"}\nEOF' \
        "Q='mutation{mergePullRequest(input:{})}'; gh api graphql -f query=\"\$Q\"" \
        $'cat > /dev/null <<EOF\n$(gh pr merge 14)\nEOF'
}

@test "deny: an unlisted program that carries the words (closed side)" {
    denied "python3 -c 'import os; os.system(\"gh pr merge 14\")'" \
        $'python3 - <<\'EOF\'\nurl = "https://api.github.com/repos/o/r/pulls/1/merge"\nEOF' \
        'bash scripts/some_tool.sh repos/o/r/pulls/1/merge'
}

@test "deny reason names the matched form and the log records DENY" {
    hook 'gh pr merge 14'
    [[ "$output" == *"direct pull request merge blocked (gh pr merge)"* ]]
    run grep -c '^\[.*\] DENY mode=enforce session=t1 ' "$LOG_FILE"
    [ "$output" -eq 1 ]
}

# ---- denied: definitions, sed that runs commands, list items and the neighbouring APIs ----

@test "deny: gh alias set whose definition holds a merge call" {
    denied "gh alias set pm 'pr merge'" \
        'gh alias set pm "pr merge --squash"' \
        "gh alias set --clobber pm 'pr -R owner/repo merge'" \
        "gh alias set --shell pm 'gh pr merge \"\$1\"'" \
        "gh alias set pm '!gh pr \"merge\" \$1'" \
        "gh alias set mg 'api -X PUT repos/{owner}/{repo}/pulls/\$1/merge'" \
        "gh alias set mb 'api repos/owner/repo/merges -f base=main'" \
        "gh alias set gq 'api graphql -f query=mutation{mergePullRequest(input:{})}'" \
        "scripts/factory/gh-factory demo alias set pm 'pr merge'" \
        "\$GH alias set pm 'pr merge'" \
        "bash -c \"gh alias set pm 'pr merge'\"" \
        "echo 'pr merge' | gh alias set pm -" \
        $'gh alias set pm - <<EOF\npr merge\nEOF' \
        $'gh alias import - <<EOF\npm: pr merge\nEOF' \
        "D='pr merge'; gh alias set pm \"\$D\""
}

@test "deny: GNU sed that runs commands when the word merge is there" {
    denied "sed -n '1e gh pr merge 14' notes.txt" \
        "sed 's/.*/gh pr merge 14/e' notes.txt" \
        "sed -E 's#x#gh pr merge 14#ge' notes.txt" \
        "sed -ne '\$e gh pr merge 14' notes.txt" \
        "sed -n -e p -e '/^go/{e gh pr merge 14' -e '}' notes.txt" \
        "sed --expression='1e gh pr merge 14' notes.txt" \
        "echo 'gh pr merge 14' | sed -n e" \
        "sed -n e <<< 'gh pr merge 14'" \
        "echo 'merge 14' | sed 's/^/gh pr /e'" \
        "sed 's/^/gh pr /e' <<< 'merge 14'" \
        "V=merge; echo 14 | sed \"s/^/gh pr \$V /e\"" \
        "echo '1e gh pr merge 14' | sed -f - notes.txt" \
        "find . -name x -exec sed '1e gh pr merge 14' {} \\;"
}

@test "deny: the words as separate list items for another program" {
    denied "python3 -c \"import subprocess; subprocess.run(['gh','pr','merge','14'])\"" \
        "python3 -c 'import subprocess; subprocess.run([\"gh\", \"pr\", \"merge\"])'" \
        $'python3 - <<\'EOF\'\nsubprocess.check_call([\n    "gh", "pr",\n    "merge", "14",\n])\nEOF' \
        "python3 -c \"run(['gh', 'pr', '-R', 'owner/repo', 'merge', '14'])\"" \
        "python3 -c \"run(['gh', 'pr', '--repo=owner/repo', 'merge'])\"" \
        "node -e \"spawnSync('gh', ['pr', 'merge', '14'])\"" \
        $'cat <<\'EOF\' | python3\nrun(["gh", "pr", "merge"])\nEOF'
}

@test "deny: merge-upstream, GraphQL mergeBranch and enqueuePullRequest" {
    denied 'gh api -X POST repos/owner/repo/merge-upstream -f branch=main' \
        'curl -X POST https://api.github.com/repos/owner/repo/merge-upstream' \
        'scripts/factory/gh-factory demo api repos/$REPO/merge-upstream -f branch=main' \
        "gh api graphql -f query='mutation{mergeBranch(input:{})}'" \
        "gh api graphql -f query='mutation{enqueuePullRequest(input:{pullRequestId:\"X\"}){clientMutationId}}'" \
        "curl https://api.github.com/graphql -d '{\"query\":\"mutation{enqueuePullRequest(input:{})}\"}'" \
        "gh alias set up 'api -X POST repos/owner/repo/merge-upstream'" \
        "gh alias set q 'api graphql -f query=mutation{enqueuePullRequest(input:{})}'"
}

# ---- allowed ----

@test "allow: look-alikes of the definition, sed and list forms" {
    allowed 'gh alias list' \
        'gh alias list | grep merge' \
        'gh alias delete merge-helper' \
        "gh alias set mine 'pr list --state merged'" \
        "gh alias set st 'pr view --json mergeable'" \
        "grep -rn \"alias set pm 'pr merge'\" docs" \
        "sed 's/merge/join/g' docs/a.md" \
        "sed -i 's/merge/join/' docs/a.md" \
        "sed -i.bak -E 's|(merge) me|\\1 e|2' docs/a.md" \
        "sed -n '/gh pr merge/,/^end/p' docs/a.md" \
        "sed -e 's/e/E/' -e '/merge/d' docs/a.md" \
        "sed '/merge/a text here' docs/a.md" \
        "sed -n '/merge/{p;q}' docs/a.md" \
        "sed 's/merge/x/w out.e' docs/a.md" \
        "git log --merges | sed -n '1,5p'" \
        "sed -n '1e date' notes.txt; git log --merges" \
        "grep -n \"['gh','pr','merge']\" tests/a.py" \
        "python3 -c \"run(['gh','pr','view','14','--json','mergeable'])\"" \
        "python3 -c \"run(['gh','pr','list','--state','merged'])\"" \
        "cat docs/merges.json | python3 -m json.tool" \
        "git log --merges | python3 -c 'import sys; print(sys.stdin.read())'" \
        "grep -rn 'mergeBranch\\|enqueuePullRequest\\|merge-upstream' docs" \
        'git log --grep enqueuePullRequest' \
        'gh api repos/owner/repo/pulls/14 --jq .merge_commit_sha'
}

@test "allow: reading documents with grep, rg, cat, sed and git" {
    allowed 'grep -n "pulls/14/merge" docs/factory-design.md' \
        "grep -rn 'gh pr merge' docs/ instructions/" \
        'rg -n "mergePullRequest|enablePullRequestAutoMerge" docs' \
        'cat docs/factory/merges.md' \
        'cat docs/a.md | grep -c "repos/o/r/merges"' \
        "sed -n '/pulls\\/14\\/merge/p' docs/a.md" \
        'git log --oneline --grep "gh pr merge"' \
        'git log -5 --merges' \
        'git merge-base main HEAD' \
        'if grep -q "gh pr merge" docs/a.md; then echo found; fi' \
        'ls docs | head -5 # gh pr merge'
}

@test "allow: carrying the words as text (echo, commit message, message scripts, file writes)" {
    allowed 'echo "do not run gh pr merge"' \
        'git commit -m "docs: explain why gh pr merge is blocked" -- docs/a.md' \
        $'git commit -m "$(cat <<\'EOF\'\ndocs: note (pulls/14/merge)\n\ngh pr merge isn\'t allowed\nEOF\n)" -- docs/a.md' \
        $'cat > notes.md <<\'EOF\'\ngh pr merge 14\ncurl -X PUT https://api.github.com/repos/o/r/pulls/1/merge\nEOF' \
        'bash scripts/inbox_write.sh reviewer "gh pr merge and pulls/14/merge are now blocked" report_received worker' \
        'bash scripts/status_reports.sh append "gh pr merge is now blocked"' \
        'bash scripts/self_push.sh --dry-run --purpose="block gh pr merge"' \
        'gh pr comment 14 --body "merging by gh pr merge or pulls/14/merge is blocked"'
}

@test "allow: gh and curl reads, local git and the future merge script" {
    allowed 'gh pr view 14 --json mergeable,mergeStateStatus' \
        'gh pr list --state merged' \
        'gh pr checks 14' \
        'gh api repos/owner/repo/pulls/14' \
        'gh api repos/owner/repo/pulls/14 --jq .merged' \
        'scripts/factory/gh-factory demo api repos/owner/repo/pulls/14/files' \
        'scripts/factory/gh-factory demo pr view 14 --json mergedBy' \
        'curl -s https://api.github.com/repos/owner/repo/pulls/14 | jq .merge_commit_sha' \
        'echo 14 | xargs gh pr view --json mergeable' \
        'scripts/factory/dark-merge demo 14' \
        'bash scripts/factory/dark-merge demo 14 --dry-run' \
        'git merge --ff-only origin/main' \
        'bats tests/unit/test_pretooluse_merge_block.bats'
}

@test "allow: a non-Bash tool is not judged" {
    hook 'gh pr merge 14' Write
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# ---- flag ----

@test "flag off: nothing is denied and nothing is logged" {
    SETTINGS="$TEST_TMP/off.yaml"
    allowed 'gh pr merge 14' 'gh api -X PUT repos/o/r/pulls/1/merge'
    [ ! -e "$LOG_FILE" ]
}

@test "flag observe: lets the call through and logs WOULD-DENY" {
    SETTINGS="$TEST_TMP/observe.yaml"
    allowed 'gh pr merge 14'
    run grep -c '^\[.*\] WOULD-DENY mode=observe session=t1 ' "$LOG_FILE"
    [ "$output" -eq 1 ]
}

@test "flag enforce with quotes and a trailing comment is read as enforce" {
    printf 'features:\n  pr_merge_block_enabled: "enforce"  # note\n' > "$TEST_TMP/q.yaml"
    SETTINGS="$TEST_TMP/q.yaml"
    denied 'gh pr merge 14'
}

@test "closed: missing settings file, directory as settings, missing, empty or unknown flag all deny" {
    printf 'features:\n  other: on\n' > "$TEST_TMP/noflag.yaml"
    printf 'features:\n  pr_merge_block_enabled:\n' > "$TEST_TMP/empty.yaml"
    printf 'features:\n  pr_merge_block_enabled: of\n' > "$TEST_TMP/typo.yaml"
    mkdir "$TEST_TMP/dir.yaml"
    for f in absent.yaml dir.yaml noflag.yaml empty.yaml typo.yaml; do
        SETTINGS="$TEST_TMP/$f"
        denied 'gh pr merge 14' || { echo "settings case: $f"; return 1; }
        allowed 'git log --oneline' || { echo "settings case: $f"; return 1; }
    done
}

@test "closed: unreadable settings file denies" {
    cp "$TEST_TMP/off.yaml" "$TEST_TMP/locked.yaml"
    chmod 000 "$TEST_TMP/locked.yaml"
    [ ! -r "$TEST_TMP/locked.yaml" ]
    SETTINGS="$TEST_TMP/locked.yaml"
    denied 'gh pr merge 14'
}

# ---- internal failure ----

@test "internal failure in enforce: calls that look like a merge are denied, others pass, ntfy fires" {
    PYTHON_FOR_HOOK="$TEST_TMP/no-such-python"
    for c in 'gh pr merge 14' \
             'gh api -X PUT repos/o/r/pulls/14/merge' \
             'scripts/factory/gh-factory demo pr "merge" 14' \
             'curl -X POST https://api.github.com/repos/o/r/merges' \
             'gh api graphql -f query=mergePullRequest' \
             'gh api graphql -f query=enablePullRequestAutoMerge' \
             'gh api repos/o/r/merge-upstream -f branch=main' \
             'gh api graphql -f query=mergeBranch' \
             'gh api graphql -f query=enqueuePullRequest' \
             "gh alias set pm 'pr merge'" \
             "python3 -c \"run(['gh', 'pr', 'merge'])\""; do
        hook "$c"
        [[ "$output" == *'"permissionDecision":"deny"'* ]] || { echo "not denied: $c -> $output"; return 1; }
    done
    allowed 'git log --merges' 'gh pr view 14 --json mergeable' 'gh alias list | grep merge'
    run grep -c 'FAIL-CLOSED-DENY' "$LOG_FILE"
    [ "$output" -eq 11 ]
    run grep -c 'FAIL-OPEN' "$LOG_FILE"
    [ "$output" -eq 3 ]
}

@test "internal failure in observe: lets the call through" {
    SETTINGS="$TEST_TMP/observe.yaml"
    PYTHON_FOR_HOOK="$TEST_TMP/no-such-python"
    allowed 'gh pr merge 14'
    run grep -c 'FAIL-OPEN mode=observe' "$LOG_FILE"
    [ "$output" -eq 1 ]
}

@test "broken hook input that mentions a merge call is denied" {
    printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr merge 14"' > "$TEST_TMP/p.json"
    run env MERGE_BLOCK_SETTINGS="$SETTINGS" MERGE_BLOCK_LOG="$LOG_FILE" \
        MERGE_BLOCK_NTFY_SCRIPT="$NTFY_STUB" MERGE_BLOCK_PYTHON="$PY" \
        bash -c 'bash "$1" < "$2"' _ "$HOOK" "$TEST_TMP/p.json"
    [ "$status" -eq 0 ]
    [[ "$output" == *'"permissionDecision":"deny"'* ]]
}

# ---- wiring ----

wired() { # field
    "$PY" -I - "$SETTINGS_JSON" "$1" <<'PYEOF'
import json, sys
settings = json.load(open(sys.argv[1], encoding="utf-8"))
hits = [(e.get("matcher"), h) for e in settings["hooks"]["PreToolUse"] for h in e["hooks"]
        if "pretooluse_merge_block.sh" in h["command"]]
assert len(hits) == 1, hits
matcher, hook = hits[0]
print(matcher if sys.argv[2] == "matcher" else hook.get(sys.argv[2], "MISSING"))
PYEOF
}

@test "wiring: registered once in settings.json under the Bash matcher, fail-closed" {
    [ "$(wired matcher)" = "Bash" ]
    [ "$(wired command)" = 'bash "${CLAUDE_PROJECT_DIR}"/scripts/pretooluse_merge_block.sh || exit 2' ]
    [ "$(wired timeout)" = "30" ]
    [ "$(wired onFailure)" = "block" ]
}

@test "wiring: the registered command reaches the real hook from another directory and denies" {
    mkdir "$TEST_TMP/elsewhere"
    payload 'gh pr merge 14' > "$TEST_TMP/p.json"
    cmd="$(wired command)"
    run env CLAUDE_PROJECT_DIR="$PROJECT_ROOT" MERGE_BLOCK_SETTINGS="$SETTINGS" MERGE_BLOCK_LOG="$LOG_FILE" \
        MERGE_BLOCK_NTFY_SCRIPT="$NTFY_STUB" MERGE_BLOCK_PYTHON="$PY" \
        bash -c 'cd "$1" && sh -c "$2" < "$3"' _ "$TEST_TMP/elsewhere" "$cmd" "$TEST_TMP/p.json"
    [ "$status" -eq 0 ]
    [[ "$output" == *'"permissionDecision": "deny"'* ]]
}

@test "wiring: the registered command exits 2 when the script cannot be reached" {
    cmd="$(wired command)"
    run env CLAUDE_PROJECT_DIR="$TEST_TMP/none" sh -c "$cmd" </dev/null
    [ "$status" -eq 2 ]
}
