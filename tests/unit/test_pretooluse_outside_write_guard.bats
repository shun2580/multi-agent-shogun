#!/usr/bin/env bats
# Tests for scripts/pretooluse_outside_write_guard.sh (subtask_458b / cmd_458).
#
# The guard is judged by feeding it the PreToolUse JSON on stdin. Nothing is written by the guard
# except its own log line, which goes to a fixture log under .work/ inside the repository (never /tmp).
# The fixtures (a settings file, a log, two symlinks) live under .work/cmd458_ashigaru4/ and are
# removed with python's os.unlink / os.rmdir at the end.

bats_require_minimum_version 1.5.0

setup_file() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO
    FIX="$REPO/.work/cmd458_ashigaru4/bats_$$"
    export FIX
    mkdir -p "$FIX/inside"
    ln -s /usr "$FIX/inside/to_usr"
    ln -s /nonexistent_outside_write_guard_target "$FIX/inside/dangling"
    printf 'features:\n  outside_write_guard_mode: off\n' >"$FIX/settings_off.yaml"
    printf 'features:\n  outside_write_guard_mode: enforce\n  outside_write_guard_fail: closed\n' >"$FIX/settings_enforce_closed.yaml"
    printf 'features:\n  outside_write_guard_mode: enforce\n' >"$FIX/settings_enforce.yaml"
    printf 'features:\n  outside_write_guard_mode: observe\n' >"$FIX/settings_observe.yaml"
    printf 'features:\n  outside_write_guard_mode: enforce\n  outside_write_guard_allow:\n    - "{root}"\n    - "/var/tmp/extra_allowed_458"\n' >"$FIX/settings_custom.yaml"
    printf 'features:\n  outside_write_guard_mode: bogus\n' >"$FIX/settings_bogus.yaml"
}

teardown_file() {
    python3 - "$FIX" <<'PYEOF'
import os, sys
d = sys.argv[1]
for dirpath, dirnames, filenames in os.walk(d, topdown=False):
    for n in filenames + [x for x in dirnames if os.path.islink(os.path.join(dirpath, x))]:
        p = os.path.join(dirpath, n)
        if os.path.lexists(p) and not os.path.isdir(p) or os.path.islink(p):
            os.unlink(p)
    for n in dirnames:
        p = os.path.join(dirpath, n)
        if not os.path.islink(p) and os.path.isdir(p):
            os.rmdir(p)
os.rmdir(d)
PYEOF
}

setup() {
    GUARD="$REPO/scripts/pretooluse_outside_write_guard.sh"
    export CLAUDE_PROJECT_DIR="$REPO"
    export OUTSIDE_WRITE_GUARD_LOG="$FIX/guard.log"
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_enforce.yaml"
    unset OUTSIDE_WRITE_GUARD_MODE OUTSIDE_WRITE_GUARD_PYTHON OUTSIDE_WRITE_GUARD_FAIL
    python3 -c 'import os,sys; open(sys.argv[1],"w").close()' "$FIX/guard.log"
    UID_NUM="$(id -u)"
}

# tool_payload <tool> <file_path> [cwd]
tool_payload() {
    python3 -c 'import json,sys; print(json.dumps({"tool_name": sys.argv[1], "cwd": sys.argv[3], "tool_input": {"file_path": sys.argv[2], "content": "x"}}))' \
        "$1" "$2" "${3:-$REPO}"
}

# bash_payload <command> [cwd]
bash_payload() {
    python3 -c 'import json,sys; print(json.dumps({"tool_name": "Bash", "cwd": sys.argv[2], "tool_input": {"command": sys.argv[1]}}))' \
        "$1" "${2:-$REPO}"
}

# judge <payload-json>: sets status / output / stderr
judge() {
    run --separate-stderr bash "$GUARD" <<<"$1"
}

assert_denied() {
    judge "$1"
    if [ "$status" -ne 2 ]; then
        echo "expected deny (exit 2), got $status for: $1" >&2
        return 1
    fi
    [[ "$stderr" == *"outside_write_guard:"* ]] || { echo "no reason on stderr: $stderr" >&2; return 1; }
    [[ "$stderr" == *".work/"* ]] || { echo "reason does not point to .work/: $stderr" >&2; return 1; }
}

assert_passed() {
    judge "$1"
    if [ "$status" -ne 0 ]; then
        echo "expected pass (exit 0), got $status for: $1 ; stderr: $stderr" >&2
        return 1
    fi
}

# ---------------------------------------------------------------- Write / Edit
@test "enforce: Write outside the work tree (/tmp/x) is denied with a reason" {
    assert_denied "$(tool_payload Write /tmp/x)"
}

@test "enforce: Write to a sibling directory of the work tree is denied" {
    assert_denied "$(tool_payload Write "$(dirname "$REPO")/multi-agent_shogun_placeholder")"
}

@test "enforce: Write to a directory whose name only starts like the work tree is denied" {
    assert_denied "$(tool_payload Write "${REPO}-other/file.txt")"
}

@test "enforce: Edit / MultiEdit / NotebookEdit outside the work tree are denied" {
    assert_denied "$(tool_payload Edit /tmp/x)"
    assert_denied "$(tool_payload MultiEdit /tmp/x)"
    judge "$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"NotebookEdit","cwd":sys.argv[1],"tool_input":{"notebook_path":"/tmp/n.ipynb"}}))' "$REPO")"
    [ "$status" -eq 2 ]
}

@test "enforce: Write inside the work tree passes" {
    assert_passed "$(tool_payload Write "$REPO/docs/new_note.md")"
}

@test "enforce: Write under .work/ passes" {
    assert_passed "$(tool_payload Write "$REPO/.work/cmd458_ashigaru4/note.txt")"
}

@test "enforce: a relative path is read from the payload cwd (inside passes, outside is denied)" {
    assert_passed "$(tool_payload Write ".work/x.txt" "$REPO")"
    assert_denied "$(tool_payload Write "x.txt" /tmp)"
}

@test "enforce: Write under the product worktree root (~/worktrees/) passes" {
    assert_passed "$(tool_payload Write "$HOME/worktrees/peak-sim/ctr-1-x/file.php")"
}

@test "enforce: Write under Claude's memory directory passes" {
    assert_passed "$(tool_payload Write "$HOME/.claude/projects/-home-nishikawa-projects-multi-agent-shogun/memory/note.md")"
}

@test "enforce: Write under the scratchpad /tmp/claude-<uid>/ passes" {
    assert_passed "$(tool_payload Write "/tmp/claude-$UID_NUM/s/abc/scratchpad/out.txt")"
}

@test "enforce: a different /tmp/claude-<other uid>/ is denied" {
    assert_denied "$(tool_payload Write "/tmp/claude-99999/s/abc/scratchpad/out.txt")"
}

@test "enforce: .. that leaves the work tree is denied" {
    assert_denied "$(tool_payload Write "$REPO/../escaped_file.txt")"
    assert_denied "$(tool_payload Write "$REPO/.work/../../escaped_file.txt")"
}

@test "enforce: .. that stays inside the work tree passes" {
    assert_passed "$(tool_payload Write "$REPO/docs/../.work/ok.txt")"
}

@test "enforce: a symlink inside the work tree that leads out is denied" {
    assert_denied "$(tool_payload Write "$FIX/inside/to_usr/escaped_file.txt")"
    assert_denied "$(tool_payload Write "$FIX/inside/dangling/escaped_file.txt")"
}

@test "enforce: ~/.claude outside the memory directory is denied" {
    assert_denied "$(tool_payload Write "$HOME/.claude/settings.json")"
}

# ---------------------------------------------------------------- flag
@test "off (explicit in the settings): everything passes and nothing is logged" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_off.yaml"
    assert_passed "$(tool_payload Write /tmp/x)"
    assert_passed "$(bash_payload 'echo hi > /tmp/x')"
    [ ! -s "$FIX/guard.log" ]
}

@test "off (no settings file): everything passes" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/no_such_settings.yaml"
    assert_passed "$(tool_payload Write /tmp/x)"
}

@test "off (unknown value in the settings): everything passes" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_bogus.yaml"
    assert_passed "$(tool_payload Write /tmp/x)"
}

@test "off (the real settings file as committed): everything passes" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$REPO/config/settings.yaml"
    run grep -E '^[[:space:]]*outside_write_guard_mode:[[:space:]]*off\b' "$REPO/config/settings.yaml"
    [ "$status" -eq 0 ]
    assert_passed "$(tool_payload Write /tmp/x)"
}

@test "off by the env override beats an enforce setting" {
    export OUTSIDE_WRITE_GUARD_MODE=off
    assert_passed "$(tool_payload Write /tmp/x)"
}

@test "observe: a call that would be denied passes and one WOULD-DENY line is logged" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_observe.yaml"
    assert_passed "$(tool_payload Write /tmp/x)"
    [ "$(wc -l <"$FIX/guard.log")" -eq 1 ]
    run grep -c 'WOULD-DENY tool=Write .*/tmp/x' "$FIX/guard.log"
    [ "$output" = "1" ]
}

@test "observe: a call that would pass logs nothing" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_observe.yaml"
    assert_passed "$(tool_payload Write "$REPO/.work/ok.txt")"
    [ ! -s "$FIX/guard.log" ]
}

@test "enforce: a denied call writes one DENY line to the log" {
    judge "$(tool_payload Write /tmp/x)"
    [ "$status" -eq 2 ]
    [ "$(wc -l <"$FIX/guard.log")" -eq 1 ]
    run grep -c ' DENY tool=Write ' "$FIX/guard.log"
    [ "$output" = "1" ]
}

@test "enforce with a custom allow list in the settings: the listed place passes, the default places no longer do" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_custom.yaml"
    assert_passed "$(tool_payload Write /var/tmp/extra_allowed_458/a.txt)"
    assert_passed "$(tool_payload Write "$REPO/.work/a.txt")"
    assert_denied "$(tool_payload Write "$HOME/worktrees/peak-sim/a.txt")"
}

# ---------------------------------------------------------------- Bash
@test "enforce: Bash > /tmp/x is denied" {
    assert_denied "$(bash_payload 'echo hi > /tmp/x')"
}

@test "enforce: Bash >> , >| , &> and no-space forms outside are denied" {
    assert_denied "$(bash_payload 'echo hi >> /tmp/x')"
    assert_denied "$(bash_payload 'echo hi >| /tmp/x')"
    assert_denied "$(bash_payload 'ls &> /tmp/x')"
    assert_denied "$(bash_payload 'echo hi >/tmp/x')"
    assert_denied "$(bash_payload 'ls 2>/tmp/err')"
}

@test "enforce: Bash tee, cp, mv, touch, mkdir, install and dd of= outside are denied" {
    assert_denied "$(bash_payload 'ls | tee /tmp/x')"
    assert_denied "$(bash_payload 'ls | tee -a /tmp/x')"
    assert_denied "$(bash_payload 'cp a.txt /tmp/a.txt')"
    assert_denied "$(bash_payload 'mv a.txt /tmp/')"
    assert_denied "$(bash_payload 'cp -t /tmp a.txt b.txt')"
    assert_denied "$(bash_payload 'touch /tmp/x')"
    assert_denied "$(bash_payload 'mkdir -p /tmp/x_dir')"
    assert_denied "$(bash_payload 'install -m 755 a.sh /tmp/a.sh')"
    assert_denied "$(bash_payload 'dd if=a of=/tmp/x')"
}

@test "enforce: Bash redirect to /dev/null, /dev/stderr and 2>&1 passes" {
    assert_passed "$(bash_payload 'ls > /dev/null')"
    assert_passed "$(bash_payload 'ls >/dev/null 2>&1')"
    assert_passed "$(bash_payload 'ls 2>&1 | head -3')"
    assert_passed "$(bash_payload 'echo oops >&2')"
    assert_passed "$(bash_payload 'echo oops 1>&2')"
    assert_passed "$(bash_payload 'ls &>/dev/null')"
    assert_passed "$(bash_payload 'echo x > /dev/stderr')"
}

@test "enforce: Bash writes inside the work tree, .work, worktrees and scratchpad pass" {
    assert_passed "$(bash_payload 'echo hi > out.txt')"
    assert_passed "$(bash_payload 'echo hi > .work/cmd458/out.txt')"
    assert_passed "$(bash_payload "echo hi > $HOME/worktrees/peak-sim/x.txt")"
    assert_passed "$(bash_payload "echo hi > /tmp/claude-$UID_NUM/s/a/scratchpad/x.txt")"
    assert_passed "$(bash_payload 'cp a.txt .work/b.txt')"
    assert_passed "$(bash_payload 'mkdir -p .work/cmd458/x')"
    assert_passed "$(bash_payload 'ls | tee .work/out.txt')"
}

@test "enforce: Bash relative redirect after a cd outside is denied, after a cd inside it passes" {
    assert_denied "$(bash_payload 'cd /tmp && echo hi > x')"
    assert_passed "$(bash_payload 'cd .work && echo hi > x')"
}

@test "enforce: a cd inside a ( ) group does not leak out of it" {
    assert_passed "$(bash_payload '(cd /tmp && ls); echo hi > x')"
    assert_denied "$(bash_payload '(cd /tmp && echo hi > x)')"
}

@test "enforce: Bash relative path in a cwd outside is denied" {
    assert_denied "$(bash_payload 'echo hi > x.txt' /tmp)"
}

@test "enforce: Bash .. that leaves the work tree is denied" {
    assert_denied "$(bash_payload 'echo hi > ../escaped.txt')"
}

@test "enforce: Bash write through a symlink that leads out is denied" {
    assert_denied "$(bash_payload "echo hi > $FIX/inside/to_usr/escaped.txt")"
}

@test "enforce: a call that is stopped in a later part of a pipeline or && list is denied" {
    assert_denied "$(bash_payload 'ls && echo ok && echo hi > /tmp/x')"
    assert_denied "$(bash_payload 'ls; echo hi > /tmp/x')"
}

@test "enforce: forms that cannot be read pass (variable, substitution, glob, brace, unknown command)" {
    assert_passed "$(bash_payload 'echo hi > "$OUT"')"
    assert_passed "$(bash_payload 'echo hi > $(mktemp)')"
    assert_passed "$(bash_payload 'echo hi > `mktemp`')"
    assert_passed "$(bash_payload 'cp a.txt /tmp/*.txt')"
    assert_passed "$(bash_payload 'touch /tmp/{a,b}')"
    assert_passed "$(bash_payload 'cd "$X" && echo hi > rel.txt')"
    assert_passed "$(bash_payload 'sed -i s/a/b/ /tmp/x')"
    assert_passed "$(bash_payload 'echo "unterminated > /tmp/x')"
    assert_passed "$(bash_payload 'tee >(cat) < /dev/null')"
}

@test "enforce: a sign inside quotes, a comment or a heredoc body is not a redirect" {
    assert_passed "$(bash_payload 'echo "a > /tmp/x"')"
    assert_passed "$(bash_payload "echo 'a > /tmp/x'")"
    assert_passed "$(bash_payload 'echo ">" /tmp/x')"
    assert_passed "$(bash_payload 'git commit -m "feat: a > b" -- docs/x.md')"
    assert_passed "$(bash_payload 'ls # > /tmp/x')"
    assert_passed "$(bash_payload $'cat <<EOF\n> /tmp/x\nEOF')"
    assert_passed "$(bash_payload 'grep -c "a" < /tmp/in.txt')"
}

@test "enforce: a heredoc redirect to an outside file is still denied (the target is before the body)" {
    assert_denied "$(bash_payload $'cat > /tmp/x <<EOF\nbody\nEOF')"
}

@test "enforce: a call without a writer word is not examined (and passes)" {
    assert_passed "$(bash_payload 'ls -la /tmp')"
}

@test "enforce: other tools are not examined" {
    assert_passed "$(python3 -c 'import json; print(json.dumps({"tool_name":"Read","tool_input":{"file_path":"/tmp/x"}}))')"
}

# ---------------------------------------------------------------- internal failures
@test "internal failure (payload is not JSON), enforce with fail mode open: passes and logs FAIL-OPEN" {
    judge "this is not json but has > in it and Write"
    [ "$status" -eq 0 ]
    run grep -c 'FAIL-OPEN' "$FIX/guard.log"
    [ "$output" = "1" ]
}

@test "internal failure (python missing), enforce with fail mode open: passes and logs FAIL-OPEN" {
    export OUTSIDE_WRITE_GUARD_PYTHON="$FIX/no_such_python"
    assert_passed "$(tool_payload Write /tmp/x)"
    run grep -c 'FAIL-OPEN' "$FIX/guard.log"
    [ "$output" = "1" ]
}

@test "internal failure, observe: passes" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_observe.yaml"
    export OUTSIDE_WRITE_GUARD_PYTHON="$FIX/no_such_python"
    assert_passed "$(tool_payload Write /tmp/x)"
}

@test "internal failure, off: passes without starting python" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_off.yaml"
    export OUTSIDE_WRITE_GUARD_PYTHON="$FIX/no_such_python"
    assert_passed "$(tool_payload Write /tmp/x)"
    [ ! -s "$FIX/guard.log" ]
}

@test "internal failure, enforce with fail mode closed: denied and logs FAIL-CLOSED" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_enforce_closed.yaml"
    export OUTSIDE_WRITE_GUARD_PYTHON="$FIX/no_such_python"
    judge "$(tool_payload Write "$REPO/.work/ok.txt")"
    [ "$status" -eq 2 ]
    run grep -c 'FAIL-CLOSED' "$FIX/guard.log"
    [ "$output" = "1" ]
}

@test "internal failure, observe with fail mode closed: still passes" {
    export OUTSIDE_WRITE_GUARD_MODE=observe
    export OUTSIDE_WRITE_GUARD_FAIL=closed
    export OUTSIDE_WRITE_GUARD_PYTHON="$FIX/no_such_python"
    assert_passed "$(tool_payload Write /tmp/x)"
}
