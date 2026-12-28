#!/usr/bin/env bats
# Tests for scripts/pretooluse_ashigaru_rm_guard.sh.
#
# The guard is judged by feeding it the PreToolUse JSON of a Bash call on stdin. No test runs a real rm: the guard
# only reads the command text. The seat is replaced by ASHIGARU_RM_GUARD_AGENT_ID and the tmux command by
# ASHIGARU_RM_GUARD_TMUX (both are test hooks), so no test reads a real tmux pane. The log, the settings file and the
# fake tmux live under BATS_TEST_TMPDIR; the real logs/ is never written.

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    GUARD="$REPO/scripts/pretooluse_ashigaru_rm_guard.sh"
    export ASHIGARU_RM_GUARD_LOG="$BATS_TEST_TMPDIR/ashigaru_rm_guard.log"
    export ASHIGARU_RM_GUARD_SETTINGS="$BATS_TEST_TMPDIR/no_such_settings.yaml"
    unset ASHIGARU_RM_GUARD_MODE ASHIGARU_RM_GUARD_PYTHON ASHIGARU_RM_GUARD_TMUX TMUX_PANE
    export ASHIGARU_RM_GUARD_AGENT_ID=ashigaru1
    export ASHIGARU_RM_GUARD_MODE=enforce
}

# payload <command>
payload() {
    python3 -c 'import json,sys; print(json.dumps({"tool_name": sys.argv[3], "cwd": sys.argv[2], "tool_input": {"command": sys.argv[1]}}))' \
        "$1" "$REPO" "${2:-Bash}"
}

judge() {
    run --separate-stderr bash "$GUARD" <<<"$(payload "$@")"
}

assert_denied() {
    judge "$@"
    if [ "$status" -ne 2 ]; then
        echo "expected deny (exit 2), got $status for: $1" >&2
        return 1
    fi
    [[ "$stderr" == ashigaru_rm_guard:* ]]
}

assert_allowed() {
    judge "$@"
    if [ "$status" -ne 0 ]; then
        echo "expected pass (exit 0), got $status for: $1 -- $stderr" >&2
        return 1
    fi
    [ -z "$stderr" ]
}

# observe: pass, nothing on stderr, one WOULD-DENY line in the log
assert_observed() {
    export ASHIGARU_RM_GUARD_MODE=observe
    : >"$ASHIGARU_RM_GUARD_LOG"
    assert_allowed "$@"
    [ -f "$ASHIGARU_RM_GUARD_LOG" ]
    [ "$(grep -c 'WOULD-DENY' "$ASHIGARU_RM_GUARD_LOG")" -eq 1 ]
}

# ───────────────────────── ashigaru seat: enforce denies every rm ─────────────────────────

@test "enforce: plain rm with one target" {
    assert_denied 'rm x'
}

@test "enforce: rm without a recursive flag and several targets" {
    assert_denied 'rm -f a b'
}

@test "enforce: rm after cd and &&" {
    assert_denied 'cd d && rm x'
}

@test "enforce: rm joined by ; || and a pipe" {
    assert_denied 'echo a; rm x'
    assert_denied 'false || rm x'
    assert_denied 'echo a | rm x'
}

@test "enforce: bash -c payload" {
    assert_denied "bash -c 'rm x'"
}

@test "enforce: eval payload" {
    assert_denied "eval 'rm x'"
}

@test "enforce: find -exec rm" {
    assert_denied 'find . -name y -exec rm {} \;'
}

@test "enforce: xargs rm" {
    assert_denied 'ls | xargs rm'
}

@test "enforce: sudo, env, command, nice, timeout wrappers" {
    assert_denied 'sudo rm x'
    assert_denied 'env FOO=1 rm x'
    assert_denied 'command rm x'
    assert_denied 'nice -n 5 rm x'
    assert_denied 'timeout 5 rm x'
}

@test "enforce: absolute path of rm and a recursive rm are denied the same way" {
    assert_denied '/bin/rm x'
    assert_denied 'rm -rf .work/x'
}

@test "enforce: heredoc body run by a shell" {
    assert_denied $'bash <<EOF\nrm x\nEOF'
}

@test "enforce: rm inside \$(...) of another command" {
    assert_denied 'echo $(rm x)'
}

@test "enforce: reason carries the meaning: no deleting, names go into the report" {
    judge 'rm x'
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"do not delete it"* ]]
    [[ "$stderr" == *"write its name in the report"* ]]
    [[ "$stderr" == *"work_gc"* ]]
}

@test "enforce: the denial is logged as DENY with the seat and the command head" {
    judge 'rm some_temp_file'
    [ "$status" -eq 2 ]
    [[ "$(cat "$ASHIGARU_RM_GUARD_LOG")" == *" ashigaru1 DENY cmd: rm some_temp_file"* ]]
}

# ───────────────────────── observe: log and pass ─────────────────────────

@test "observe: every denied form above is logged and passes" {
    assert_observed 'rm x'
    assert_observed 'rm -f a b'
    assert_observed 'cd d && rm x'
    assert_observed "bash -c 'rm x'"
    assert_observed 'find . -name y -exec rm {} \;'
    assert_observed 'ls | xargs rm'
    assert_observed 'sudo rm x'
    assert_observed $'bash <<EOF\nrm x\nEOF'
}

@test "observe: the log line has the time, the seat, WOULD-DENY and the command head of 200 characters" {
    export ASHIGARU_RM_GUARD_MODE=observe
    long="rm $(printf 'a%.0s' $(seq 1 300))"
    judge "$long"
    [ "$status" -eq 0 ]
    line="$(cat "$ASHIGARU_RM_GUARD_LOG")"
    [[ "$line" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+[+-][0-9]{4}\ ashigaru1\ WOULD-DENY\ cmd:\ rm\ a+$ ]]
    cmdpart="${line#*cmd: }"
    [ "${#cmdpart}" -eq 200 ]
}

@test "observe is the default when neither the env nor the settings file says anything" {
    unset ASHIGARU_RM_GUARD_MODE
    judge 'rm x'
    [ "$status" -eq 0 ]
    [[ "$(cat "$ASHIGARU_RM_GUARD_LOG")" == *WOULD-DENY* ]]
}

@test "an unknown mode value is observe, not enforce" {
    export ASHIGARU_RM_GUARD_MODE=enfroce
    judge 'rm x'
    [ "$status" -eq 0 ]
    [[ "$(cat "$ASHIGARU_RM_GUARD_LOG")" == *WOULD-DENY* ]]
}

# ───────────────────────── flag: settings.yaml ─────────────────────────

@test "flag: features.ashigaru_rm_guard_mode in the settings file is read when the env is empty" {
    unset ASHIGARU_RM_GUARD_MODE
    printf 'features:\n  ashigaru_rm_guard_mode: enforce  # comment\n' >"$BATS_TEST_TMPDIR/settings.yaml"
    export ASHIGARU_RM_GUARD_SETTINGS="$BATS_TEST_TMPDIR/settings.yaml"
    assert_denied 'rm x'
    printf 'features:\n  ashigaru_rm_guard_mode: off\n' >"$BATS_TEST_TMPDIR/settings.yaml"
    : >"$ASHIGARU_RM_GUARD_LOG"
    assert_allowed 'rm x'
    [ ! -s "$ASHIGARU_RM_GUARD_LOG" ]
}

@test "flag: the env wins over the settings file" {
    printf 'features:\n  ashigaru_rm_guard_mode: off\n' >"$BATS_TEST_TMPDIR/settings.yaml"
    export ASHIGARU_RM_GUARD_SETTINGS="$BATS_TEST_TMPDIR/settings.yaml"
    export ASHIGARU_RM_GUARD_MODE=enforce
    assert_denied 'rm x'
}

@test "flag off: nothing is done, nothing is logged" {
    export ASHIGARU_RM_GUARD_MODE=off
    assert_allowed 'rm x'
    assert_allowed 'sudo rm -rf /tmp/x'
    [ ! -e "$ASHIGARU_RM_GUARD_LOG" ]
}

# ───────────────────────── other seats ─────────────────────────

@test "karo, gunshi and shogun seats: the same calls pass and are not logged" {
    for seat in karo gunshi shogun; do
        export ASHIGARU_RM_GUARD_AGENT_ID="$seat"
        assert_allowed 'rm x'
        assert_allowed 'rm -f a b'
        assert_allowed "bash -c 'rm x'"
        assert_allowed 'sudo rm x'
    done
    [ ! -e "$ASHIGARU_RM_GUARD_LOG" ]
}

@test "every ashigaru number is judged" {
    for seat in ashigaru1 ashigaru4 ashigaru7; do
        export ASHIGARU_RM_GUARD_AGENT_ID="$seat"
        assert_denied 'rm x'
    done
}

# ───────────────────────── seat cannot be read: pass and log ─────────────────────────

@test "seat unreadable: an empty id passes and one SEAT-UNKNOWN line is logged" {
    export ASHIGARU_RM_GUARD_AGENT_ID=""
    assert_allowed 'rm x'
    [ "$(grep -c 'SEAT-UNKNOWN' "$ASHIGARU_RM_GUARD_LOG")" -eq 1 ]
}

@test "seat unreadable: no TMUX_PANE passes and is logged" {
    unset ASHIGARU_RM_GUARD_AGENT_ID TMUX_PANE
    assert_allowed 'rm x'
    [ "$(grep -c 'SEAT-UNKNOWN' "$ASHIGARU_RM_GUARD_LOG")" -eq 1 ]
}

@test "seat unreadable: tmux that fails passes and is logged (fake tmux, no real pane read)" {
    unset ASHIGARU_RM_GUARD_AGENT_ID
    printf '#!/usr/bin/env bash\nexit 1\n' >"$BATS_TEST_TMPDIR/fake_tmux_fail"
    chmod +x "$BATS_TEST_TMPDIR/fake_tmux_fail"
    export ASHIGARU_RM_GUARD_TMUX="$BATS_TEST_TMPDIR/fake_tmux_fail" TMUX_PANE=%99
    assert_allowed 'rm x'
    [ "$(grep -c 'SEAT-UNKNOWN' "$ASHIGARU_RM_GUARD_LOG")" -eq 1 ]
}

@test "seat from tmux: the id read from a fake tmux decides (ashigaru denied, karo passed)" {
    unset ASHIGARU_RM_GUARD_AGENT_ID
    printf '#!/usr/bin/env bash\necho "$FAKE_SEAT"\n' >"$BATS_TEST_TMPDIR/fake_tmux"
    chmod +x "$BATS_TEST_TMPDIR/fake_tmux"
    export ASHIGARU_RM_GUARD_TMUX="$BATS_TEST_TMPDIR/fake_tmux" TMUX_PANE=%99
    FAKE_SEAT=ashigaru3 assert_denied 'rm x'
    FAKE_SEAT=karo assert_allowed 'rm x'
}

@test "a call without rm does not even read the seat or write a log" {
    export ASHIGARU_RM_GUARD_AGENT_ID=""
    assert_allowed 'ls -la'
    [ ! -e "$ASHIGARU_RM_GUARD_LOG" ]
}

# ───────────────────────── passed forms on an ashigaru seat ─────────────────────────

@test "pass: rm only inside a string" {
    assert_allowed 'echo "rm -rf /"'
    assert_allowed 'grep "rm -rf" f'
    assert_allowed "echo 'rm x'"
}

@test "pass: git rm is an edit of the tracked tree and is not judged (decision)" {
    assert_allowed 'git rm --cached x'
    assert_allowed 'git rm x'
    assert_allowed 'git -C wt rm --cached x'
}

@test "pass: calls without rm, and names that only contain rm" {
    assert_allowed 'ls -la'
    assert_allowed 'git status'
    assert_allowed 'bash scripts/work_gc.sh --help'
    assert_allowed 'echo format_rm_thing; cat rm_notes.txt'
}

@test "pass: a tool other than Bash" {
    judge 'rm x' Write
    [ "$status" -eq 0 ]
}

# ───────────────────────── who reads a heredoc ─────────────────────────
#
# A heredoc body is shell text only when the command that reads it, or a command it is piped into, is a shell. A shell
# somewhere else on the same line does not count. When the reader cannot be told, the whole line is looked at.

@test "heredoc: a shell elsewhere on the line does not turn a python body into shell text" {
    assert_allowed "$(cat <<'CMD'
bash scripts/report_skeleton.sh a b > f && python3 -I - <<'EOF'
summary = "commit 0, rm 0"
quote = '\''
EOF
CMD
)"
}

@test "heredoc: a written text with an rm line passes when the shell on the line does not read it" {
    assert_allowed $'bash s.sh; cat > f <<\'EOF\'\nrm -f a\nEOF'
    assert_allowed $'cat <<\'EOF\' > f; bash s.sh\nrm -f a\nEOF'
    assert_allowed $'cat <<\'EOF\' | grep a && bash s.sh\nrm -f a\nEOF'
}

@test "heredoc: the narrow reading also holds inside bash -c, \$(...) and an outer heredoc" {
    assert_allowed "$(cat <<'CMD'
bash -c 'bash s.sh; cat > f <<EOF
rm -f a
EOF
'
CMD
)"
    assert_allowed $'echo $(bash s.sh; cat <<\'EOF\'\nrm -f a\nEOF\n)'
    assert_allowed $'bash <<\'OUT\'\nbash s.sh; cat > f <<\'IN\'\nrm -f a\nIN\nOUT'
}

@test "heredoc: still denied when a shell reads it, directly or through pipes" {
    assert_denied $'cat <<EOF | bash\nrm x\nEOF'
    assert_denied $'cat <<EOF | tee f | bash\nrm x\nEOF'
    assert_denied $'cat <<EOF 2>/dev/null | sudo bash -s\nrm x\nEOF'
    assert_denied $'bash s.sh; bash <<EOF\nrm x\nEOF'
    assert_denied $'cat <<A; bash <<B\ntext\nA\nrm x\nB'
}

@test "heredoc: the whole line is looked at when the reader cannot be told" {
    assert_denied $'while read -r l; do bash -c "$l"; done <<EOF\nrm x\nEOF'
    assert_denied $'{ cat <<EOF; } | bash\nrm x\nEOF'
    assert_denied $'(cat <<EOF) | sh\nrm x\nEOF'
    assert_denied $'if true; then cat <<EOF; fi | bash\nrm x\nEOF'
    assert_denied $'cat <<EOF | while read -r l; do bash -c "$l"; done\nrm x\nEOF'
    assert_denied $'exec 3<<EOF; bash <&3\nrm x\nEOF'
    assert_denied $'bash s.sh; cat <<EOF |\nrm x\nEOF\nbash'
    assert_denied $'B=/bin/bash; $B <<EOF\nrm x\nEOF'
    assert_denied $'bash s.sh; cat <<EOF > >(cat)\nrm x\nEOF'
}

# ───────────────────────── the checker itself breaks ─────────────────────────

@test "checker broken: enforce refuses a call with the word rm, passes one without" {
    export ASHIGARU_RM_GUARD_PYTHON=/nonexistent/python3
    assert_denied 'rm x'
    [[ "$stderr" == *"the checker failed"* ]]
    assert_allowed 'ls -la'
}

@test "checker broken: observe logs the call and passes" {
    export ASHIGARU_RM_GUARD_PYTHON=/nonexistent/python3
    assert_observed 'rm x'
}

@test "checker broken on a karo seat: passes" {
    export ASHIGARU_RM_GUARD_PYTHON=/nonexistent/python3 ASHIGARU_RM_GUARD_AGENT_ID=karo
    assert_allowed 'rm x'
}

@test "heredoc: a body that goes into a shell inside >( ) is denied, plain text into >( ) passes" {
    assert_denied $'cat <<\'E\' > >(bash)\nrm x\nE'
    assert_denied $'cat <<\'E\' | tee >(sh) >f\nrm x\nE'
    assert_denied $'cat <<\'E\' > >(tee >(bash))\nrm x\nE'
    assert_denied $'cat <<\'E\' > >(bash)\nrm x\necho "\nE'
    assert_denied $'rm x; cat <<\'E\' > >(bash)\necho "\nE'
    assert_allowed $'cat <<\'E\' > >(tee log)\nrm x\nE'
    assert_allowed $'echo ">(bash)"; cat <<\'E\' >f\nrm x\nE'
}

@test "heredoc: a body that a shell or source takes through <( ) is denied, plain text through <( ) passes" {
    assert_denied $'bash <(cat <<\'E\'\nrm x\nE\n)'
    assert_denied $'source <(cat <<\'E\'\nrm x\nE\n)'
    assert_denied $'. <(cat <<\'E\'\nrm x\nE\n)'
    assert_denied $'bash < <(cat <<\'E\'\nrm x\nE\n)'
    assert_denied $'bash <(echo "$(cat <<\'E\'\nrm x\nE\n)")'
    assert_denied $'cat <<\'E\' | source <(cat <<\'F\'\ntrue\nF\n) | bash\nrm x\nE'
    assert_denied $'rm x; bash <(cat <<\'E\'\ncat <<X\nE\n)'
    assert_allowed $'diff <(cat <<\'E\'\nrm x\nE\n) <(bash y)'
    assert_allowed $'find . -newer <(cat <<\'E\'\nrm x\nE\n)'
    assert_allowed $'while read x; do echo "$x"; done < <(cat <<\'E\'\nrm x\nE\n)'
}

@test "heredoc: a body that reaches a shell through \$( ) or stdin is denied, one passed as data passes" {
    assert_denied $'bash -c "$(cat <<\'E\'\nrm x\nE\n)"'
    assert_denied $'eval "$(cat <<\'E\'\nrm x\nE\n)"'
    assert_denied $'env bash -eo pipefail -c "$(cat <<\'E\'\nrm x\nE\n)"'
    assert_denied $'sh -lc "`cat <<\'E\'\nrm x\nE\n`"'
    assert_denied $'source /dev/stdin <<\'E\'\nrm x\nE'
    assert_denied $'cat <<\'E\' | . /proc/self/fd/0\nrm x\nE'
    assert_allowed $'git commit -m "$(cat <<\'E\'\nrm x\nE\n)"'
    assert_allowed $'bash scripts/inbox_write.sh karo "$(cat <<\'E\'\nrm x\nE\n)" t ashigaru1'
    assert_allowed $'bash -c \'echo "$1"\' _ "$(cat <<\'E\'\nrm x\nE\n)"'
    assert_allowed $'source .venv/bin/activate && cat <<\'E\' >f\nrm x\nE'
    assert_allowed $'. ./lib.sh\ncat <<\'E\' >f\nrm x\nE'
}
