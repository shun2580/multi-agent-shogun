#!/usr/bin/env bats
# Tests for scripts/pretooluse_outside_write_guard.sh (subtask_458b / 458b2, cmd_458).
#
# The guard is judged by feeding it the PreToolUse JSON on stdin. Nothing is written by the guard except its
# own log line, which goes to a fixture log under .work/ inside the repository (never /tmp).
# Fixtures (settings files, a fake work tree with a queue/inbox symlink, a log) live under
# .work/cmd458_ashigaru4/ and are removed at the end by a python snippet limited to that directory.
# The ten groups of the analysis (queue/reports/gunshi_report_analysis_458a.yaml, "4. 推しの 1 枚") are marked [G1]..[G10].

bats_require_minimum_version 1.5.0

setup_file() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO
    FIXBASE="$REPO/.work/cmd458_ashigaru4"
    mkdir -p "$FIXBASE"
    FIX="$FIXBASE/bats_$$"
    export FIX
    mkdir -p "$FIX/root/queue" "$FIX/root/.work" "$FIX/real_inbox"
    ln -s "$FIX/real_inbox" "$FIX/root/queue/inbox"   # like queue/inbox -> ~/.local/share/multi-agent-shogun/inbox
    printf 'features:\n  outside_write_guard_mode: off\n' >"$FIX/settings_off.yaml"
    printf 'features:\n  outside_write_guard_mode: enforce\n' >"$FIX/settings_enforce.yaml"
    printf 'features:\n  outside_write_guard_mode: observe\n' >"$FIX/settings_observe.yaml"
    printf 'features:\n  outside_write_guard_mode: "bogus"\n' >"$FIX/settings_bogus.yaml"
    printf 'features:\n  outside_write_guard_mode:\n' >"$FIX/settings_empty.yaml"
    printf 'features:\n  outside_write_guard_mode: enforce\n  outside_write_guard_stage2: on\n' >"$FIX/settings_stage2.yaml"
    printf 'features:\n  outside_write_guard_mode: enforce\n  outside_write_guard_allow:\n    - "{root}"\n    - "/var/tmp/extra_allowed_458"\n' >"$FIX/settings_custom.yaml"
}

teardown_file() {
    python3 - "$FIX" "$REPO/.work/cmd458_ashigaru4/" <<'PYEOF'
import os, shutil, sys
d, base = sys.argv[1], sys.argv[2]
if d.startswith(base) and os.path.isdir(d):
    shutil.rmtree(d)
PYEOF
}

setup() {
    GUARD="$REPO/scripts/pretooluse_outside_write_guard.sh"
    export CLAUDE_PROJECT_DIR="$REPO"
    export OUTSIDE_WRITE_GUARD_LOG="$FIX/guard.log"
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_enforce.yaml"
    unset OUTSIDE_WRITE_GUARD_MODE OUTSIDE_WRITE_GUARD_PYTHON OUTSIDE_WRITE_GUARD_STAGE2
    python3 -c 'import sys; open(sys.argv[1],"w").close()' "$FIX/guard.log"
    UID_NUM="$(id -u)"
    SLUG="${REPO//[^A-Za-z0-9]/-}"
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

judge() { # judge <payload-json>: sets status / output / stderr
    run --separate-stderr bash "$GUARD" <<<"$1"
}

assert_denied() {
    judge "$1"
    if [ "$status" -ne 2 ]; then
        echo "expected deny (exit 2), got $status for: $1" >&2
        return 1
    fi
    [[ "$stderr" == "outside_write_guard: "*"作業木の外("* ]] || { echo "no reason on stderr: $stderr" >&2; return 1; }
    [[ "$stderr" == *".work/"* ]] || { echo "reason does not point to .work/: $stderr" >&2; return 1; }
}

assert_passed() {
    judge "$1"
    if [ "$status" -ne 0 ]; then
        echo "expected pass (exit 0), got $status for: $1 ; stderr: $stderr" >&2
        return 1
    fi
}

# ================================================================ [G1] flag off / none / unknown
@test "[G1] off (explicit): every input passes, nothing is logged" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_off.yaml"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    assert_passed "$(bash_payload 'echo hi > /tmp/x')"
    [ ! -s "$FIX/guard.log" ]
}

@test "[G1] off (no settings file, empty value, unknown value): every input passes" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/no_such_settings.yaml"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_empty.yaml"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_bogus.yaml"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    [ ! -s "$FIX/guard.log" ]
}

@test "[G1] off does not start python (a missing python does not even log)" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_off.yaml"
    export OUTSIDE_WRITE_GUARD_PYTHON="$FIX/no_such_python"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    [ ! -s "$FIX/guard.log" ]
}

@test "[G1] the settings file of this checkout (if any) holds a known mode word, and a write inside the tree passes with it" {
    # The file is not tracked (a worktree has none): the flag is off, observe or enforce depending on the stage, so the
    # test does not pin the word. A write inside the work tree passes in all three; the word is checked when the file exists.
    S="$REPO/config/settings.yaml"
    if [ -f "$S" ]; then
        run grep -E '^[[:space:]]*outside_write_guard_mode:[[:space:]]*(off|observe|enforce)\b' "$S"
        [ "$status" -eq 0 ]
    else
        S="$FIX/no_such_settings.yaml"
    fi
    export OUTSIDE_WRITE_GUARD_SETTINGS="$S"
    assert_passed "$(tool_payload Write "$REPO/.work/cmd458_ashigaru4/x_unused.txt")"
}

@test "[G1] the env override beats the settings in both directions" {
    export OUTSIDE_WRITE_GUARD_MODE=off
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    export OUTSIDE_WRITE_GUARD_MODE=enforce
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_off.yaml"
    assert_denied "$(tool_payload Write /tmp/x_unused)"
}

# ================================================================ [G2] Write inside / outside, enforce and observe
@test "[G2] enforce: Write to /tmp/x_unused is denied with a one-line reason that points to .work/" {
    assert_denied "$(tool_payload Write /tmp/x_unused)"
    [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]
}

@test "[G2] enforce: Write to the sibling multi-agent_shogun_placeholder is denied" {
    assert_denied "$(tool_payload Write "$(dirname "$REPO")/multi-agent_shogun_placeholder")"
}

@test "[G2] enforce: a directory whose name only starts like the work tree is denied" {
    assert_denied "$(tool_payload Write "${REPO}-other/file.txt")"
}

@test "[G2] enforce: Edit, MultiEdit and NotebookEdit outside the work tree are denied" {
    assert_denied "$(tool_payload Edit /tmp/x_unused)"
    assert_denied "$(tool_payload MultiEdit /tmp/x_unused)"
    judge "$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"NotebookEdit","cwd":sys.argv[1],"tool_input":{"notebook_path":"/tmp/n.ipynb"}}))' "$REPO")"
    [ "$status" -eq 2 ]
}

@test "[G2] enforce: Write inside the work tree and under .work/ passes" {
    assert_passed "$(tool_payload Write "$REPO/docs/new_note.md")"
    assert_passed "$(tool_payload Write "$REPO/.work/cmd458_ashigaru4/note.txt")"
    assert_passed "$(tool_payload Edit "$REPO/queue/reports/x.yaml")"
}

@test "[G2] enforce: a relative path is read from the payload cwd" {
    assert_passed "$(tool_payload Write ".work/x.txt" "$REPO")"
    assert_denied "$(tool_payload Write "x.txt" /tmp)"
}

@test "[G2] observe: the two real cases (/tmp/x_unused, the placeholder) pass and each logs one WOULD-DENY line" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_observe.yaml"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    assert_passed "$(tool_payload Write "$(dirname "$REPO")/multi-agent_shogun_placeholder")"
    [ "$(wc -l <"$FIX/guard.log")" -eq 2 ]
    [ "$(grep -c ' WOULD-DENY tool=Write ' "$FIX/guard.log")" -eq 2 ]
    [ -z "$stderr" ]
}

@test "[G2] observe: a call that would pass logs nothing" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_observe.yaml"
    assert_passed "$(tool_payload Write "$REPO/.work/ok.txt")"
    [ ! -s "$FIX/guard.log" ]
}

@test "[G2] enforce: a denied call writes one DENY line to the log" {
    judge "$(tool_payload Write /tmp/x_unused)"
    [ "$status" -eq 2 ]
    [ "$(wc -l <"$FIX/guard.log")" -eq 1 ]
    [ "$(grep -c ' DENY tool=Write ' "$FIX/guard.log")" -eq 1 ]
}

# ================================================================ [G3] R1: queue/inbox is a symlink out of the tree
@test "[G3] enforce: Edit of queue/inbox/gunshi.yaml (symlink to a place outside) passes" {
    export CLAUDE_PROJECT_DIR="$FIX/root"
    assert_passed "$(tool_payload Edit "$FIX/root/queue/inbox/gunshi.yaml" "$FIX/root")"
    assert_passed "$(tool_payload Edit "queue/inbox/gunshi.yaml" "$FIX/root")"
    assert_passed "$(bash_payload 'echo x >> queue/inbox/karo.yaml' "$FIX/root")"
}

@test "[G3] enforce: the real place of the symlink, written by its own name, is still outside" {
    export CLAUDE_PROJECT_DIR="$FIX/root"
    assert_denied "$(tool_payload Write "$FIX/real_inbox/x.yaml" "$FIX/root")"
}

@test "[G3] the real queue/inbox of this repository is a symlink and its Edit passes" {
    [ -L "$REPO/queue/inbox" ]
    assert_passed "$(tool_payload Edit "$REPO/queue/inbox/ashigaru4.yaml")"
}

# ================================================================ [G4] allowed and not allowed places
@test "[G4] enforce: ~/worktrees, the memory directory of this repository, the scratchpad and ~/.local/share/multi-agent-shogun pass" {
    assert_passed "$(tool_payload Write "$HOME/worktrees/peak-sim/ctr-1-x/file.php")"
    assert_passed "$(tool_payload Write "$HOME/.claude/projects/$SLUG/memory/note.md")"
    assert_passed "$(tool_payload Write "/tmp/claude-$UID_NUM/s/abc/scratchpad/out.txt")"
    assert_passed "$(tool_payload Write "$HOME/.local/share/multi-agent-shogun/inbox/x.yaml")"
}

@test "[G4] enforce: another uid's scratchpad, a sibling of worktrees, another memory directory and global-memory are denied" {
    assert_denied "$(tool_payload Write "/tmp/claude-99999/s/abc/scratchpad/out.txt")"
    assert_denied "$(tool_payload Write "$HOME/worktreesX/peak-sim/a.txt")"
    assert_denied "$(tool_payload Write "$HOME/.claude/projects/-home-nishikawa-projects-other/memory/note.md")"
    assert_denied "$(tool_payload Write "$HOME/.claude/global-memory/note.md")"
    assert_denied "$(tool_payload Write "$HOME/.claude/settings.json")"
}

@test "[G4] enforce: the product work trees of the lord are denied" {
    assert_denied "$(tool_payload Write "$HOME/projects/peak-sim/app/x.php")"
    assert_denied "$(tool_payload Write "$HOME/projects/portforio-v2/src/x.ts")"
}

@test "[G4] enforce with a custom allow list: the listed place passes and the defaults no longer do" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_custom.yaml"
    assert_passed "$(tool_payload Write /var/tmp/extra_allowed_458/a.txt)"
    assert_passed "$(tool_payload Write "$REPO/.work/a.txt")"
    assert_denied "$(tool_payload Write "$HOME/worktrees/peak-sim/a.txt")"
}

# ================================================================ [G5] .. that leaves the tree
@test "[G5] enforce: .. that leaves the work tree is denied (by its letters)" {
    assert_denied "$(tool_payload Write "$REPO/../escaped_file.txt")"
    assert_denied "$(tool_payload Write "$REPO/.work/../../escaped_file.txt")"
    assert_denied "$(bash_payload 'echo hi > ../escaped.txt')"
}

@test "[G5] enforce: .. that stays inside the work tree passes" {
    assert_passed "$(tool_payload Write "$REPO/docs/../.work/ok.txt")"
}

# ================================================================ [G6] Bash that must be stopped
@test "[G6] enforce: the real cases, sed ... > /tmp/x and rm -f /tmp/x, are denied" {
    assert_denied "$(bash_payload 'sed s/a/b/ in.txt > /tmp/x')"
    assert_denied "$(bash_payload 'rm -f /tmp/x')"
}

@test "[G6] enforce: >> , >| , &> , no-space and N> forms outside are denied" {
    assert_denied "$(bash_payload 'echo a >> ~/x')"
    assert_denied "$(bash_payload 'echo hi >| /tmp/x')"
    assert_denied "$(bash_payload 'ls &> /tmp/x')"
    assert_denied "$(bash_payload 'echo hi >/tmp/x')"
    assert_denied "$(bash_payload 'ls 2>/tmp/err')"
}

@test "[G6] enforce: tee outside is denied, also in the middle of a pipeline" {
    assert_denied "$(bash_payload 'cmd | tee /tmp/y')"
    assert_denied "$(bash_payload 'cmd | tee -a /tmp/y')"
    assert_denied "$(bash_payload 'ls && echo ok && echo hi > /tmp/x')"
    assert_denied "$(bash_payload 'ls; echo hi > /tmp/x')"
}

@test "[G6] enforce: a relative target after a cd outside is denied; after a cd inside it passes" {
    assert_denied "$(bash_payload 'cd /tmp && echo a > b')"
    assert_passed "$(bash_payload 'cd .work && echo a > b')"
    assert_denied "$(bash_payload 'echo hi > x.txt' /tmp)"
}

@test "[G6] enforce: a cd inside a ( ) group does not leak out of it" {
    assert_passed "$(bash_payload '(cd /tmp && ls); echo hi > x')"
    assert_denied "$(bash_payload '(cd /tmp && echo hi > x)')"
}

@test "[G6] enforce: a variable assigned a fixed path in the same call is judged by its value" {
    assert_denied "$(bash_payload 'OUT=/tmp/o; echo a > "$OUT"')"
    assert_denied "$(bash_payload 'export OUT=/tmp/o && echo a > ${OUT}')"
    assert_passed "$(bash_payload 'OUT=.work/o; echo a > "$OUT"')"
    assert_denied "$(bash_payload 'D=/tmp; echo a > "$D/f"')"
    assert_denied "$(bash_payload 'echo a > "$HOME/x"')"
    assert_passed "$(bash_payload 'echo a > "$CLAUDE_PROJECT_DIR/.work/x"')"
}

@test "[G6] enforce: a redirect that follows a heredoc start is judged (the target comes before the body)" {
    assert_denied "$(bash_payload $'cat > /tmp/x <<EOF\nbody\nEOF')"
}

# ================================================================ [G7] Bash that must pass
@test "[G7] enforce: fd duplication, /dev outputs and input redirects pass" {
    assert_passed "$(bash_payload 'ls 2>&1')"
    assert_passed "$(bash_payload 'ls >/dev/null 2>&1')"
    assert_passed "$(bash_payload 'ls &>/dev/null')"
    assert_passed "$(bash_payload 'echo oops >&2')"
    assert_passed "$(bash_payload 'echo oops 1>&2')"
    assert_passed "$(bash_payload 'exec 3>&-')"
    assert_passed "$(bash_payload 'echo x > /dev/stderr')"
    assert_passed "$(bash_payload 'cat < /tmp/in.txt')"
    assert_passed "$(bash_payload 'grep a <<< "b > c"')"
}

@test "[G7] enforce: a > inside a heredoc body, quotes, a comment or a comparison is not a redirect" {
    assert_passed "$(bash_payload $'cat <<EOF\n> /tmp/x\nEOF')"
    assert_passed "$(bash_payload $'cat <<\'EOF\'\nsed s/a/b/ f > /tmp/x\nEOF')"
    assert_passed "$(bash_payload 'echo "a > /tmp/b"')"
    assert_passed "$(bash_payload "echo 'a > /tmp/b'")"
    assert_passed "$(bash_payload 'echo ">" /tmp/x')"
    assert_passed "$(bash_payload '[[ a > b ]]')"
    assert_passed "$(bash_payload 'if [[ a > b ]]; then echo hi; fi')"
    assert_passed "$(bash_payload '(( a > b )); echo ok')"
    assert_passed "$(bash_payload "python3 -c 'print(1>0)'")"
    assert_passed "$(bash_payload 'ls # > /tmp/x')"
}

@test "[G7] enforce: writes inside the work tree pass" {
    assert_passed "$(bash_payload 'echo a > .work/x')"
    assert_passed "$(bash_payload 'echo a >> queue/reports/x.yaml')"
    assert_passed "$(bash_payload 'echo hi > out.txt')"
    assert_passed "$(bash_payload "echo hi > $HOME/worktrees/peak-sim/x.txt")"
    assert_passed "$(bash_payload "echo hi > /tmp/claude-$UID_NUM/s/a/scratchpad/x.txt")"
    assert_passed "$(bash_payload 'ls | tee .work/out.txt')"
    assert_passed "$(bash_payload 'rm -f .work/x')"
}

@test "[G7] enforce: a commit message that holds ) and > inside a heredoc in \$( ) is not read as a redirect" {
    assert_passed "$(bash_payload $'git commit -m "$(cat <<\'EOF\'\nfix: a (b) 1) c -> d > /tmp/e\nEOF\n)" -- x.md')"
    assert_passed "$(bash_payload 'git commit -m "feat: a > b" -- docs/x.md')"
}

@test "[G6] enforce: a write inside a process substitution or a command substitution is judged like the top level" {
    assert_denied "$(bash_payload 'echo a | tee >(cat > /tmp/x)')"
    assert_denied "$(bash_payload 'tee >(cat > /tmp/x) < /dev/null')"
    assert_denied "$(bash_payload 'echo a > >(tee /tmp/x)')"
    assert_denied "$(bash_payload 'cat <(echo a > /tmp/x)')"
    assert_denied "$(bash_payload 'echo $(echo a > /tmp/x)')"
    assert_denied "$(bash_payload 'echo `echo a > /tmp/x`')"
    assert_denied "$(bash_payload 'X=$(echo a > /tmp/x); echo done')"
    assert_denied "$(bash_payload 'echo a > "$(echo b > /tmp/x; echo .work/y)"')"
    assert_denied "$(bash_payload 'cd /tmp && echo a | tee >(cat > rel.txt)')"
    assert_denied "$(bash_payload 'echo a | tee >(tee >(cat > /tmp/x))')"
    assert_passed "$(bash_payload 'echo a | tee >(cat > .work/x)')"
    assert_passed "$(bash_payload 'echo $(echo a > .work/x)')"
    assert_passed "$(bash_payload 'diff <(sort a) <(sort b)')"
    assert_passed "$(bash_payload 'cd /tmp && echo $(cd /w 2>/dev/null; echo a) > /dev/null')"
}

@test "[G6] enforce: a cd inside a substitution does not leak out of it" {
    assert_denied "$(bash_payload 'echo $(cd .work; echo a) > rel_after_sub.txt' /tmp)"
    assert_passed "$(bash_payload 'cd .work && echo $(cd /tmp; echo a) > rel_after_sub.txt')"
}

@test "[G6] observe: a write inside a process substitution is recorded as WOULD-DENY and the call passes" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_observe.yaml"
    assert_passed "$(bash_payload 'echo a | tee >(cat > /tmp/x458d)')"
    [ "$(wc -l <"$FIX/guard.log")" -eq 1 ]
    [ "$(grep -c 'WOULD-DENY tool=Bash' "$FIX/guard.log")" -eq 1 ]
    grep -q '/tmp/x458d' "$FIX/guard.log"
}

@test "[G7] enforce: forms that cannot be read pass quietly (substitution, glob, brace list, unset variable, odd quote)" {
    assert_passed "$(bash_payload 'echo hi > $(mktemp)')"
    assert_passed "$(bash_payload 'echo hi > `mktemp`')"
    assert_passed "$(bash_payload 'echo hi > "$UNSET_VARIABLE_458"')"
    assert_passed "$(bash_payload 'ls | tee /tmp/*.log')"
    assert_passed "$(bash_payload 'echo hi > /tmp/{a,b}')"
    assert_passed "$(bash_payload 'cd "$X" && echo hi > rel.txt')"
    assert_passed "$(bash_payload 'echo "unterminated > /tmp/x')"
    assert_passed "$(bash_payload 'tee >(cat) < /dev/null')"
    assert_passed "$(bash_payload 'sed -i s/a/b/ /tmp/x')"
    [ ! -s "$FIX/guard.log" ]
}

@test "[G7] observe: a target that cannot be read passes and is counted as WOULD-DENY(unreadable)" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_observe.yaml"
    assert_passed "$(bash_payload 'echo hi > "$UNSET_VARIABLE_458"')"
    [ "$(wc -l <"$FIX/guard.log")" -eq 1 ]
    [ "$(grep -c 'WOULD-DENY(unreadable) tool=Bash' "$FIX/guard.log")" -eq 1 ]
}

@test "[G7] a call without a writer word, and other tools, are not examined" {
    assert_passed "$(bash_payload 'ls -la /tmp')"
    assert_passed "$(python3 -c 'import json; print(json.dumps({"tool_name":"Read","tool_input":{"file_path":"/tmp/x"}}))')"
}

# ================================================================ [G8] the checker itself fails
@test "[G8] python missing: passes in enforce and observe and logs FAIL-OPEN; in off it does not even log" {
    export OUTSIDE_WRITE_GUARD_PYTHON="$FIX/no_such_python"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    [ "$(grep -c 'FAIL-OPEN' "$FIX/guard.log")" -eq 1 ]
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_observe.yaml"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    [ "$(grep -c 'FAIL-OPEN' "$FIX/guard.log")" -eq 2 ]
    python3 -c 'import sys; open(sys.argv[1],"w").close()' "$FIX/guard.log"
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_off.yaml"
    assert_passed "$(tool_payload Write /tmp/x_unused)"
    [ ! -s "$FIX/guard.log" ]
}

@test "[G8] a payload that is not JSON passes and logs FAIL-OPEN, also with a stale closed setting" {
    printf 'features:\n  outside_write_guard_mode: enforce\n  outside_write_guard_fail: closed\n' >"$FIX/settings_old_closed.yaml"
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_old_closed.yaml"
    judge "this is not json but has > in it and Write"
    [ "$status" -eq 0 ]
    [ "$(grep -c 'FAIL-OPEN' "$FIX/guard.log")" -eq 1 ]
}

# ================================================================ [G9] recursive rm belongs to the rm guard
@test "[G9] a recursive rm is not judged here; a non-recursive rm of an outside file is" {
    assert_passed "$(bash_payload 'rm -rf /tmp/z')"
    assert_passed "$(bash_payload 'rm -r /tmp/z')"
    assert_passed "$(bash_payload 'rm -f -R /tmp/z')"
    assert_passed "$(bash_payload 'rm --recursive /tmp/z')"
    assert_denied "$(bash_payload 'rm -f /tmp/z')"
    assert_denied "$(bash_payload 'rm /tmp/z /tmp/y')"
    assert_passed "$(bash_payload 'rm -f .work/z')"
}

# ================================================================ [G10] the forms of the shogun, karo and others
@test "[G10] lord_reports told, self_push --dry-run, inbox_write, report_skeleton and done.sh calls pass" {
    assert_passed "$(bash_payload 'bash scripts/lord_reports.sh told --id lr_20261214_000000_0000')"
    assert_passed "$(bash_payload 'bash scripts/self_push.sh --cmd=cmd_458 --purpose="x" --dry-run')"
    assert_passed "$(bash_payload 'bash scripts/inbox_write.sh gunshi "done > ok" report_received ashigaru4')"
    assert_passed "$(bash_payload 'bash scripts/report_skeleton.sh ashigaru4 subtask_458b2 cmd_458 > queue/reports/x.yaml')"
    assert_passed "$(bash_payload 'bash scripts/done.sh task ashigaru4 subtask_458b2 2>&1 | tail -3')"
    assert_passed "$(bash_payload 'bats tests/unit/x.bats > .work/cmd458_ashigaru4/out.txt 2>&1')"
}

# ================================================================ stage 2 (cp, mv, touch, mkdir, ...)
@test "stage 2 off (default): cp, mv, touch, mkdir, install and dd to an outside place pass" {
    assert_passed "$(bash_payload 'cp a.txt /tmp/a.txt')"
    assert_passed "$(bash_payload 'mv a.txt /tmp/')"
    assert_passed "$(bash_payload 'touch /tmp/x')"
    assert_passed "$(bash_payload 'mkdir -p /tmp/x_dir')"
    assert_passed "$(bash_payload 'dd if=a of=/tmp/x')"
}

@test "stage 2 on: the same calls are denied and the forms inside the tree still pass" {
    export OUTSIDE_WRITE_GUARD_SETTINGS="$FIX/settings_stage2.yaml"
    assert_denied "$(bash_payload 'cp a.txt /tmp/a.txt')"
    assert_denied "$(bash_payload 'mv a.txt /tmp/')"
    assert_denied "$(bash_payload 'cp -t /tmp a.txt b.txt')"
    assert_denied "$(bash_payload 'touch /tmp/x')"
    assert_denied "$(bash_payload 'mkdir -p /tmp/x_dir')"
    assert_denied "$(bash_payload 'install -m 755 a.sh /tmp/a.sh')"
    assert_denied "$(bash_payload 'dd if=a of=/tmp/x')"
    assert_passed "$(bash_payload 'cp a.txt .work/b.txt')"
    assert_passed "$(bash_payload 'mkdir -p .work/cmd458/x')"
    assert_passed "$(bash_payload 'cp /tmp/a.txt .work/a.txt')"
}

@test "stage 2 by the env override" {
    export OUTSIDE_WRITE_GUARD_STAGE2=on
    assert_denied "$(bash_payload 'touch /tmp/x')"
}
