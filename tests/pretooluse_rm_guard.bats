#!/usr/bin/env bats
# Tests for scripts/pretooluse_rm_guard.sh (subtask_446a / cmd_446).
#
# The guard is judged by feeding it the PreToolUse JSON of a Bash call on stdin. No test runs a real
# rm: the guard only reads the command text. Fixtures (a dangling symlink and a fake work tree) live
# under .work/ inside the repository, never under /tmp, and are removed with rm -f / rmdir only.

bats_require_minimum_version 1.5.0

setup_file() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    export REPO
    FIX="$REPO/.work/rm_guard_bats_$$"
    export FIX
    mkdir -p "$FIX/tree/.work" "$FIX/inside"
    ln -s /nonexistent_rm_guard_target "$FIX/inside/outlink"
}

teardown_file() {
    rm -f "$FIX/inside/outlink"
    rmdir "$FIX/inside" "$FIX/tree/.work" "$FIX/tree" 2>/dev/null || true
    rm -f "$FIX/rm_guard.log" "$FIX/settings.yaml"
    rmdir "$FIX" 2>/dev/null || true
}

setup() {
    GUARD="$REPO/scripts/pretooluse_rm_guard.sh"
    export CLAUDE_PROJECT_DIR="$REPO"
    export RM_GUARD_LOG="$FIX/rm_guard.log"
    unset RM_GUARD_MODE RM_GUARD_PYTHON RM_GUARD_SETTINGS
    export RM_GUARD_SETTINGS="$FIX/no_such_settings.yaml"
}

# payload <command> [cwd] [tool_name]
payload() {
    python3 -c 'import json,sys; print(json.dumps({"tool_name": sys.argv[3], "cwd": sys.argv[2], "tool_input": {"command": sys.argv[1]}}))' \
        "$1" "${2:-$REPO}" "${3:-Bash}"
}

# judge <command> [cwd]: sets status / output / stderr via bats run
judge() {
    run --separate-stderr bash "$GUARD" <<<"$(payload "$@")"
}

assert_denied() {
    judge "$@"
    if [ "$status" -ne 2 ]; then
        echo "expected deny (exit 2), got $status for: $1" >&2
        return 1
    fi
    [[ "$stderr" == rm_guard:* ]]
}

assert_allowed() {
    judge "$@"
    if [ "$status" -ne 0 ]; then
        echo "expected pass (exit 0), got $status for: $1 -- $stderr" >&2
        return 1
    fi
    [ -z "$stderr" ]
}

# ───────────────────────── denied forms ─────────────────────────

@test "deny: absolute path under /tmp" {
    assert_denied 'rm -rf /tmp/x'
    [[ "$stderr" == *"/tmp/x"* && "$stderr" == *"D002"* ]]
}

@test "deny: tilde and \$HOME" {
    assert_denied 'rm -r ~/foo'
    assert_denied 'rm -rf $HOME/x'
    assert_denied 'rm -rf "$HOME"'
    assert_denied 'rm -rf ~'
}

@test "deny: root and /mnt" {
    assert_denied 'rm -rf /'
    assert_denied 'rm -rf -- /'
    assert_denied 'rm -rf /*'
    assert_denied 'rm -Rf /mnt/c/Users'
}

@test "deny: a relative path that leaves the work tree" {
    assert_denied 'rm -rf ../outside'
    assert_denied 'rm -rf .work/../../x'
}

@test "deny: a relative path when the starting directory is outside the tree" {
    assert_denied 'rm -rf x' /tmp
}

@test "deny: every spelling of the recursive flag" {
    assert_denied 'rm -R /tmp/x'
    assert_denied 'rm -fr /tmp/x'
    assert_denied 'rm -Rf /tmp/x'
    assert_denied 'rm --recursive --force /tmp/x'
    assert_denied 'rm --rec /tmp/x'
    assert_denied 'rm /tmp/x -r'
    assert_denied 'rm -f -v -r -- /tmp/x'
    assert_denied 'rm "-rf" /tmp/x'
}

@test "deny: one outside target among inside ones" {
    assert_denied 'rm -rf .work/a /tmp/b .work/c'
}

@test "deny: cd to the outside in the same call" {
    assert_denied 'cd /tmp && rm -rf x'
    assert_denied 'cd ..; rm -rf x'
    assert_denied '(cd /tmp && rm -rf x); rm -rf .work/ok'
}

@test "deny: a cd that cannot be resolved makes a relative target unjudgeable" {
    assert_denied 'cd $SOMEWHERE && rm -rf x'
    assert_denied 'cd .work; for d in x y; do cd $d; done; rm -rf z'
}

@test "deny: unresolvable targets (variable, command substitution, backtick)" {
    assert_denied 'rm -rf $X'
    assert_denied 'rm -rf "${X:?}"'
    assert_denied 'rm -rf "$(realpath .work/x)"'
    assert_denied 'rm -rf `ls`'
    assert_denied 'rm -rf $(ls)'
    assert_denied 'T=$(mktemp -d); rm -rf "${T:?}"'
    [[ "$stderr" == *"cannot be resolved"* ]]
}

@test "deny: an unresolved word that could be the flag" {
    assert_denied 'rm $FLAGS /tmp/x'
}

@test "deny: variable assigned to an outside path, also the \${L:?} form" {
    assert_denied 'W=/tmp/y; rm -rf -- "$W"'
    assert_denied 'L=/tmp/logs; rm -rf "${L:?}"/*.log'
    assert_denied 'W=/tmp/y && rm -rf "$W/sub"'
}

@test "deny: an assignment that is only conditional is not trusted" {
    assert_denied 'W=.work/x; if true; then W=/tmp/y; fi; rm -rf -- "$W"'
    assert_denied 'W=.work/x; true || W=/tmp/y; rm -rf -- "$W"'
    assert_denied 'case $1 in a) W=/tmp/y;; *) W=.work/x;; esac; rm -rf "$W"'
    assert_denied 'for d in a b; do W=.work/x_$d; done; rm -rf "$W"'
}

@test "deny: glob outside the tree" {
    assert_denied 'rm -rf /tmp/*'
    assert_denied 'rm -rf /home/*'
    assert_denied 'rm -rf .*'
}

@test "deny: the work tree root and its .git" {
    assert_denied 'rm -rf .'
    assert_denied 'rm -rf "$PWD"'
    assert_denied 'rm -rf .git'
    assert_denied 'rm -rf .work/../.git/hooks'
    assert_denied 'cd .work && rm -rf ../.git'
    [[ "$stderr" == *".git"* ]]
}

@test "deny: a symlink in the tree that leads outside, used as a parent" {
    assert_denied "rm -rf -- ${FIX#$REPO/}/inside/outlink/sub"
    assert_denied "rm -rf -- ${FIX#$REPO/}/inside/outlink/"
}

@test "deny: loop over values with one outside value, and a loop variable of unknown value" {
    assert_denied 'for d in .work/a /tmp/b; do rm -rf -- "$d"; done'
    assert_denied 'ls | while read f; do rm -rf "$f"; done'
}

@test "deny: find -exec and xargs take their targets from elsewhere" {
    assert_denied 'find .work -name x -exec rm -rf {} +'
    assert_denied 'find .work -name x -execdir rm -rf {} \;'
    assert_denied 'ls | xargs rm -rf'
    assert_denied 'xargs -I{} rm -rf {} < list.txt'
}

@test "deny: wrappers and a shell inside the call" {
    assert_denied 'sudo rm -rf /var/x'
    assert_denied 'env FOO=1 rm -rf /tmp/x'
    assert_denied 'command rm -rf /tmp/x'
    assert_denied '\rm -rf /tmp/x'
    assert_denied '/bin/rm -rf /tmp/x'
    assert_denied 'nice -n 5 rm -rf /tmp/x'
    assert_denied 'timeout 5 rm -rf /tmp/x'
    assert_denied "bash -c 'rm -rf /tmp/x'"
    assert_denied 'eval "rm -rf /tmp/$X"'
    assert_denied 'echo $(rm -rf /tmp/x)'
    assert_denied 'if true; then rm -rf /tmp/x; fi'
    assert_denied 'true && { rm -rf /tmp/x; }'
}

@test "deny: a heredoc body that a shell runs" {
    assert_denied $'cat <<EOF | bash\nrm -rf /tmp/x\nEOF'
    assert_denied $'bash <<\'EOF\'\nrm -rf /tmp/x\nEOF'
}

@test "deny: a heredoc with an unquoted delimiter runs its command substitutions" {
    assert_denied $'cat <<EOF\n$(rm -rf /tmp/x)\nEOF'
}

@test "deny: a recursive rm inside a process substitution used as a redirection target (cmd_458e)" {
    assert_denied 'echo a > >(rm -rf /tmp/x)'
    assert_denied 'echo a 2> >(rm -rf /tmp/x)'
    assert_denied 'echo a &> >(rm -rf /tmp/x)'
    assert_denied 'exec 3> >(rm -rf /tmp/x)'
    assert_denied 'echo a > >(sudo rm -rf /tmp/x)'
    assert_denied "bash -c 'echo a > >(rm -rf /tmp/x)'"
}

@test "deny: a nested substitution and a cd inside the substitution are judged like the top level (cmd_458e)" {
    assert_denied 'echo a > >(cat > >(rm -rf /tmp/x))'
    assert_denied 'echo a > >(cd /tmp; rm -rf x)'
    assert_denied 'echo a > >(rm -rf "$UNKNOWN_DIR")'
}

@test "pass: a rm inside a redirection-target substitution that stays in the work tree or is not recursive (cmd_458e)" {
    assert_allowed 'echo a > >(rm -rf .work/x)'
    assert_allowed 'echo a > >(cd .work; rm -rf x)'
    assert_allowed 'echo a > >(cat > >(rm -rf .work/x))'
    assert_allowed 'echo a > >(rm -f /tmp/x)'
    assert_allowed 'echo a > >(cat)'
    assert_allowed 'exec 3> >(rm -rf .work/x)'
}

@test "pass: rm text in a heredoc or a string next to a redirection substitution is not an rm (cmd_458e)" {
    assert_allowed $'cat > >(cat) <<\'EOF\'\nrm -rf /tmp/x\nEOF'
    assert_allowed $'cat <<EOF > .work/f\nrm -rf /tmp/x\nEOF'
    assert_allowed 'echo "rm -rf /tmp/x" > >(cat)'
}

@test "deny: the reason is one line on stderr and names the rule" {
    judge 'rm -rf /tmp/x'
    [ "$status" -eq 2 ]
    [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]
    [[ "$stderr" == *"/tmp/x"* && "$stderr" == *"outside the work tree"* && "$stderr" == *"D002"* ]]
}

# ───────────────────────── passed forms ─────────────────────────

@test "pass: recursive rm inside the work tree (relative, ./, absolute)" {
    assert_allowed 'rm -rf .work/x'
    assert_allowed 'rm -rf -- .work/x/y'
    assert_allowed 'rm -r -f -- ./.work/x'
    assert_allowed "rm -rf -- $REPO/.work/x"
    assert_allowed 'rm -Rf queue/reports/tmp_x'
    assert_allowed 'rm --recursive .work/x'
}

@test "pass: the forms of the rm-writing manner (forbidden_actions.md)" {
    # 1. a fixed path assigned at the head of the same call, used as "$W"
    assert_allowed 'W=.work/subtask_314_T4b2/mut && rm -rf -- "$W"'
    # 1. a variable with a glob, in the "${L:?}" form
    assert_allowed 'L=.work/logs; rm -rf "${L:?}"/*.log'
    assert_allowed 'L=.work/logs && rm -rf -- "${L:?}"/*.log'
    # 2. step out of the target first, then remove (the call starts inside the target)
    assert_allowed 'W=.work/qc_314_batch2; cd ../..; rm -r -- $W; test -e $W || echo removed' "$REPO/.work/qc_314_batch2"
    # 2. the absolute path of a directory in the tree, the call starting in it
    assert_allowed "rm -r -- $REPO/.work/qc_321m" "$REPO/.work/qc_321m"
    # 3. realpath alone in its own call, then the fixed form
    assert_allowed 'realpath .work/subtask_314_T4b'
    assert_allowed 'W=.work/subtask_314_T4b && rm -rf -- "$W" && ls -A .work'
    # the forbidden forms are not recursive when stopped forms are non-recursive: rm -f $L/*.log
    assert_allowed 'rm -f $L/*.log'
}

@test "pass: rm without a recursive flag, wherever the target is" {
    assert_allowed 'rm file.txt'
    assert_allowed 'rm -f /tmp/x'
    assert_allowed 'rm -v /tmp/x'
    assert_allowed 'rm -d -f /tmp/emptydir'
    assert_allowed 'rm -f "$X" "$Y"'
    assert_allowed 'rm -- -r'
}

@test "pass: rm only inside a string or as data" {
    assert_allowed 'echo "rm -rf /"'
    assert_allowed "grep 'rm -rf' file.txt"
    assert_allowed 'git commit -m "docs: rm -rf /tmp/x is forbidden"'
    assert_allowed "printf 'rm -rf /\\n' | cat"
    assert_allowed "python3 -c \"print('rm -rf /tmp/x')\""
}

@test "pass: rm text in a heredoc that no shell runs" {
    assert_allowed $'cat <<\'EOF\'\nrm -rf /tmp/x\nEOF'
    assert_allowed $'cat > .work/f.sh <<\'EOF\'\nrm -rf /tmp/x\nEOF'
    assert_allowed $'git commit -F - <<EOF\nrm -rf /tmp/x\nEOF'
}

@test "pass: other commands that carry the word rm" {
    assert_allowed 'git rm -r --cached foo'
    assert_allowed 'git rm -rf docs/old'
    assert_allowed 'ls /tmp; confirm; form --rf'
    assert_allowed 'rmdir .work/x'
}

@test "pass: a call without rm, wherever it points" {
    assert_allowed 'ls /tmp'
    assert_allowed 'cd /tmp && ls'
}

@test "pass: braces and globs that stay inside the tree" {
    assert_allowed 'rm -rf .work/{a,b}'
    assert_allowed 'rm -rf .work/x_{1..3}'
    assert_allowed 'rm -rf .work/*.tmp'
    assert_allowed 'rm -rf *'
}

@test "pass: a loop over fixed values" {
    assert_allowed 'for d in .work/a .work/b; do rm -rf -- "$d"; done'
    assert_allowed 'for H in a b; do W=.work/x_$H; rm -rf -- "$W"; done'
}

@test "pass: cd inside the tree and back, a subshell cd does not leak" {
    assert_allowed 'cd .work && rm -rf x'
    assert_allowed '(cd /tmp && ls); rm -rf .work/x'
    assert_allowed 'ls /tmp | cat; rm -rf .work/x'
    assert_allowed 'cd .work/a && cd .. && rm -rf b'
}

@test "pass: \$PWD and the symlink itself" {
    assert_allowed 'rm -rf -- "$PWD/.work/x"'
    assert_allowed "rm -rf -- ${FIX#$REPO/}/inside/outlink"
}

@test "pass: a .git below the tree, which is not the base .git" {
    assert_allowed 'rm -rf .work/clone/.git'
}

@test "pass: redirections and background marks around a good rm" {
    assert_allowed 'rm -rf .work/x 2>/dev/null; echo ok'
    assert_allowed 'rm -rf .work/x >/dev/null 2>&1 && echo ok'
    assert_allowed 'true & rm -rf .work/x'
}

@test "pass: a tool that is not Bash" {
    run --separate-stderr bash "$GUARD" <<<"$(payload 'rm -rf /tmp/x' "$REPO" Read)"
    [ "$status" -eq 0 ]
}

# ───────────────────────── work tree and modes ─────────────────────────

@test "root: CLAUDE_PROJECT_DIR decides what the work tree is" {
    export CLAUDE_PROJECT_DIR="$FIX/tree"
    assert_allowed 'rm -rf .work/x' "$FIX/tree"
    assert_denied 'rm -rf ../x' "$FIX/tree"
    assert_denied "rm -rf $REPO/.work/x" "$FIX/tree"
}

@test "mode: observe lets the call pass and logs WOULD-DENY" {
    export RM_GUARD_MODE=observe
    : >"$RM_GUARD_LOG"
    judge 'rm -rf /tmp/x'
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    grep -q 'WOULD-DENY' "$RM_GUARD_LOG"
    grep -q '/tmp/x' "$RM_GUARD_LOG"
}

@test "mode: off does nothing; enforce logs DENY" {
    export RM_GUARD_MODE=off
    assert_allowed 'rm -rf /tmp/x'
    export RM_GUARD_MODE=enforce
    : >"$RM_GUARD_LOG"
    assert_denied 'rm -rf /tmp/x'
    grep -q ' DENY ' "$RM_GUARD_LOG"
}

@test "mode: read from config/settings.yaml style file when the env is unset" {
    printf 'features:\n  rm_guard_mode: observe\n' >"$FIX/settings.yaml"
    export RM_GUARD_SETTINGS="$FIX/settings.yaml"
    judge 'rm -rf /tmp/x'
    [ "$status" -eq 0 ]
    printf 'features:\n  rm_guard_mode: enforce\n' >"$FIX/settings.yaml"
    assert_denied 'rm -rf /tmp/x'
}

@test "mode: an unknown value or no key means enforce" {
    printf 'features:\n  rm_guard_mode: nonsense\n' >"$FIX/settings.yaml"
    export RM_GUARD_SETTINGS="$FIX/settings.yaml"
    assert_denied 'rm -rf /tmp/x'
}

@test "failure: if the checker cannot run, a recursive-looking rm is denied and the rest passes" {
    export RM_GUARD_PYTHON=/nonexistent/python3
    assert_denied 'rm -rf .work/x'
    [[ "$stderr" == *"checker failed"* ]]
    assert_allowed 'rm file.txt'
    assert_allowed 'ls /tmp'
}

@test "failure: a call that cannot be parsed and looks like a recursive rm is denied" {
    assert_denied 'rm -rf "unterminated'
    [[ "$stderr" == *"could not judge"* ]]
    assert_allowed 'echo "unterminated rm'
}

@test "speed: a call without the word rm costs no python start" {
    start=$(date +%s%N)
    for _ in 1 2 3 4 5; do
        bash "$GUARD" <<<"$(payload 'ls -la')" >/dev/null 2>&1
    done
    elapsed=$(( ($(date +%s%N) - start) / 1000000 ))
    [ "$elapsed" -lt 1500 ]
}
