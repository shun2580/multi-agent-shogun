#!/usr/bin/env bats
# scripts/pretooluse_reread_guard.sh and the marks placed by scripts/session_start_hook.sh (cmd_526).
# Every test runs in a throwaway tree with a fake tmux; no running seat is touched.
# REREAD_GUARD_SRC points the suite at another copy of the guard (to show that a weakened copy fails).

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    GUARD_SRC="${REREAD_GUARD_SRC:-$REPO/scripts/pretooluse_reread_guard.sh}"
    REAL_PY="$(command -v python3)"
    T="$BATS_TEST_TMPDIR/tree"
    BIN="$BATS_TEST_TMPDIR/bin"
    OUTPUTS="$BATS_TEST_TMPDIR/all.out"
    mkdir -p "$T/scripts" "$T/config" "$T/instructions" "$T/memory" "$BIN"
    : > "$OUTPUTS"
    cp "$GUARD_SRC" "$T/scripts/pretooluse_reread_guard.sh"
    cp "$REPO/scripts/session_start_hook.sh" "$T/scripts/session_start_hook.sh"
    GUARD="$T/scripts/pretooluse_reread_guard.sh"
    for seat in karo gunshi shogun ashigaru1; do
        seq 1 30 > "$T/instructions/$seat.md"
    done
    echo memory > "$T/memory/MEMORY.md"
    set_flag karo
    cat > "$BIN/tmux" <<'EOF'
#!/usr/bin/env bash
echo "$FAKE_AGENT"
EOF
    chmod +x "$BIN/tmux"
    PATH="$BIN:$PATH"
    export PATH TMUX_PANE="%999" FAKE_AGENT=karo
    unset REREAD_GUARD REREAD_GUARD_DIR
    INSTR="$T/instructions/karo.md"
    MARK="$T/logs/reread_guard/karo.json"
    LOG="$T/logs/reread_guard.log"
    IDENT="tmux display-message -t \"\$TMUX_PANE\" -p '#{@agent_id}'"
}

# Whatever a test did, the guard never answered allow or ask.
teardown() {
    ! grep -Eq '"permissionDecision": *"(allow|ask|defer)"' "$OUTPUTS" || false
}

set_flag() { printf 'features:\n  yaml_guard_enabled: enforce\n  reread_guard: %s\n' "$1" > "$T/config/settings.yaml"; }

# hook_json TOOL TOOL_INPUT_JSON [SESSION] [EXTRA_JSON]
hook_json() {
    "$REAL_PY" - "$1" "$2" "${3:-S1}" "${4:-}" "$T" <<'PY'
import json, sys
tool, tool_input, session, extra, root = sys.argv[1:6]
data = {"session_id": session, "cwd": root, "tool_name": tool, "tool_input": json.loads(tool_input)}
if extra:
    data.update(json.loads(extra))
print(json.dumps(data))
PY
}

json_str() { "$REAL_PY" -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }

guard() { bash "$GUARD" "$1" | tee -a "$OUTPUTS"; }
pre() { hook_json "$@" | guard pre; }
pre_bash() { pre Bash "{\"command\": $(json_str "$1")}" "${2:-S1}" "${3:-}"; }
pre_read() { pre Read "{\"file_path\": $(json_str "$1")}" "${2:-S1}" "${3:-}"; }
place() { printf '{"session_id":"%s","source":"%s"}' "${1:-S1}" "${2:-compact}" | guard mark; }

# post_read START NUM TOTAL [SESSION] [FILE] [TOOL_INPUT_EXTRA] [EXTRA_JSON]
post_read() {
    local file="${5:-$INSTR}" response
    response="{\"tool_response\": {\"type\": \"text\", \"file\": {\"filePath\": $(json_str "$file"), \"content\": \"\", \"startLine\": $1, \"numLines\": $2, \"totalLines\": $3}}}"
    if [ -n "${7:-}" ]; then
        response="$("$REAL_PY" -c 'import json,sys; a=json.loads(sys.argv[1]); a.update(json.loads(sys.argv[2])); print(json.dumps(a))' "$response" "$7")"
    fi
    hook_json Read "{\"file_path\": $(json_str "$file")${6:-}}" "${4:-S1}" "$response" | guard post
}

decision() {
    printf '%s' "$1" | "$REAL_PY" -c 'import json,sys
t = sys.stdin.read()
print(json.loads(t).get("hookSpecificOutput", {}).get("permissionDecision", "none") if t.strip() else "silent")'
}
assert_denied() { [ "$(decision "$output")" = deny ] || { echo "expected deny, got: $output"; [ ! -f "$LOG" ] || cat "$LOG"; return 1; }; }
assert_silent() { [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "expected silence, got($status): $output"; return 1; }; }

# ---- mark present / absent ----

@test "no mark: every call passes in silence" {
    run pre_bash "ls"
    assert_silent
}

@test "mark: another call is denied, with the next Read and the way back" {
    place
    [ -f "$MARK" ]
    run pre_bash "ls"
    assert_denied
    [[ "$output" == *"Read file_path=\\\"$INSTR\\\" offset=1 limit=30"* ]]
    [[ "$output" == *"残りの行: 1-30"* ]]
    [[ "$output" == *"features.reread_guard を off"* ]]
}

@test "mark: Edit, Write, Agent and an unrelated Read are denied" {
    place
    run pre Edit '{"file_path": "/x"}'
    assert_denied
    run pre Write '{"file_path": "/x"}'
    assert_denied
    run pre Agent '{"prompt": "x"}'
    assert_denied
    run pre_read "$T/instructions/gunshi.md"
    assert_denied
}

@test "mark: the Read of the own instruction file and of memory/MEMORY.md pass" {
    place
    run pre_read "$INSTR"
    assert_silent
    run pre_read "instructions/karo.md"
    assert_silent
    run pre_read "$T/memory/MEMORY.md"
    assert_silent
}

@test "mark: the identity check passes" {
    place
    run pre_bash "$IDENT"
    assert_silent
}

@test "mark: an identity check with another command added is denied" {
    place
    for command in "$IDENT; ls" "$IDENT && cat x" "$IDENT"$'\n'"ls" "ls; $IDENT" "$IDENT > /tmp/x"; do
        run pre_bash "$command"
        assert_denied
    done
}

# ---- counting the lines ----

@test "one Read of every line removes the mark" {
    place
    run post_read 1 31 31
    assert_silent
    [ ! -e "$MARK" ]
    run pre_bash "ls"
    assert_silent
}

@test "the empty line after the trailing newline is not required" {
    place
    run post_read 1 30 31
    [ ! -e "$MARK" ]
}

@test "a partial Read keeps the mark and names what is left" {
    place
    run post_read 1 10 31
    [ -f "$MARK" ]
    run pre_bash "ls"
    assert_denied
    [[ "$output" == *"offset=11 limit=20"* ]]
    [[ "$output" == *"残りの行: 11-30"* ]]
}

@test "split Reads add up" {
    place
    run post_read 1 10 31
    run post_read 21 10 31
    run pre_bash "ls"
    [[ "$output" == *"残りの行: 11-20"* ]]
    run post_read 11 10 31
    [ ! -e "$MARK" ]
}

@test "overlapping Reads are not counted twice" {
    place
    run post_read 1 20 31
    run post_read 1 20 31
    run post_read 5 20 31
    [ -f "$MARK" ]
    run post_read 15 16 31
    [ ! -e "$MARK" ]
}

@test "the returned lines count, not the requested range" {
    place
    run post_read 1 10 31 S1 "$INSTR" ', "offset": 1, "limit": 2000'
    [ -f "$MARK" ]
    run pre_bash "ls"
    assert_denied
}

@test "a Read of another file does not count" {
    place
    run post_read 1 31 31 S1 "$T/instructions/gunshi.md"
    run post_read 1 31 31 S1 "$T/memory/MEMORY.md"
    [ -f "$MARK" ]
}

@test "a changed total starts the count again" {
    place
    run post_read 1 20 31
    seq 1 40 > "$INSTR"
    run post_read 21 20 41
    [ -f "$MARK" ]
    run post_read 1 20 41
    [ ! -e "$MARK" ]
}

@test "parallel Reads all count" {
    place
    for start in 1 6 11 16 21 26; do
        post_read "$start" 5 31 &
    done
    wait
    [ ! -e "$MARK" ]
}

@test "parallel denials are all counted" {
    place
    for i in 1 2 3 4 5; do
        pre_bash "ls $i" > "$BATS_TEST_TMPDIR/deny.$i" &
    done
    wait
    [ "$(cat "$BATS_TEST_TMPDIR"/deny.* | grep -c '"deny"')" -eq 5 ]
    grep -q '"denies": 5' "$MARK"
}

# ---- who is guarded ----

@test "an ashigaru gets no mark and is never stopped, even when the flag names one" {
    FAKE_AGENT=ashigaru1
    set_flag "karo"
    place
    [ ! -e "$T/logs/reread_guard/ashigaru1.json" ]
    set_flag "karo,ashigaru1"
    place
    [ ! -e "$T/logs/reread_guard/ashigaru1.json" ]
    run pre_bash "ls"
    assert_silent
}

@test "a seat outside the flag gets no mark and is not stopped" {
    FAKE_AGENT=gunshi
    place
    [ ! -e "$T/logs/reread_guard/gunshi.json" ]
    run pre_bash "ls"
    assert_silent
}

@test "a list in the flag guards each named seat with its own file" {
    set_flag "karo,gunshi,shogun"
    for seat in gunshi shogun; do
        FAKE_AGENT=$seat
        place
        run pre_read "$T/instructions/$seat.md"
        assert_silent
        run pre_read "$INSTR"
        assert_denied
    done
}

@test "a subagent call passes and is not counted" {
    place
    run pre_bash "ls" S1 '{"agent_id": "a1", "agent_type": "Explore"}'
    assert_silent
    grep -q '"denies": 0' "$MARK"
    run post_read 1 31 31 S1 "$INSTR" "" '{"agent_id": "a1"}'
    [ -f "$MARK" ]
}

# ---- the flag ----

@test "flag off lets the call through although the mark is left" {
    place
    set_flag off
    run pre_bash "ls"
    assert_silent
    [ -f "$MARK" ]
}

@test "a missing, empty or unknown flag value means off" {
    place
    for value in "" "off" "on" "karo,off" "karo,ashigaru1" "karo," ",karo" "karo gunshi" "[karo]" "KARO" "# karo"; do
        set_flag "$value"
        run pre_bash "ls"
        assert_silent || { echo "value: $value"; return 1; }
    done
}

@test "a missing field, a field elsewhere, a double field or no settings file means off" {
    place
    for body in 'features:\n  other: on\n' 'other:\n  reread_guard: karo\nfeatures:\n  x: 1\n' \
        'features:\n  nested:\n    reread_guard: karo\n' 'reread_guard: karo\n' \
        'features:\n  reread_guard: karo\n  reread_guard: karo\n' 'features:\n  reread_guard:karo\n' \
        'features:\n  # reread_guard: karo\n'; do
        printf "$body" > "$T/config/settings.yaml"
        run pre_bash "ls"
        assert_silent || { echo "body: $body"; return 1; }
    done
    mv "$T/config/settings.yaml" "$T/config/settings.yaml.gone"
    run pre_bash "ls"
    assert_silent
    mkdir "$T/config/settings.yaml"
    run pre_bash "ls"
    assert_silent
}

@test "quotes, spaces, a comment and CRLF are read as written" {
    place
    for value in '"karo"' "'karo, gunshi'" "karo # note" "gunshi , karo"; do
        set_flag "$value"
        run pre_bash "ls"
        assert_denied || { echo "value: $value"; return 1; }
        place
    done
    printf 'features:\r\n  reread_guard: karo\r\n' > "$T/config/settings.yaml"
    run pre_bash "ls"
    assert_denied
}

@test "env REREAD_GUARD wins over the file" {
    place
    export REREAD_GUARD=off
    run pre_bash "ls"
    assert_silent
    export REREAD_GUARD=
    run pre_bash "ls"
    assert_silent
    set_flag off
    export REREAD_GUARD=karo
    run pre_bash "ls"
    assert_denied
}

@test "env REREAD_GUARD_DIR moves the mark and the log" {
    export REREAD_GUARD_DIR="$BATS_TEST_TMPDIR/marks"
    place
    [ -f "$BATS_TEST_TMPDIR/marks/karo.json" ]
    [ ! -e "$MARK" ]
    run pre_bash "ls"
    assert_denied
    grep -q 'deny 1/5' "$BATS_TEST_TMPDIR/marks.log"
}

@test "flag off and no mark: neither tmux nor python is started" {
    printf '#!/usr/bin/env bash\ntouch "%s/started"\n' "$BATS_TEST_TMPDIR" > "$BIN/python3"
    cp "$BIN/python3" "$BIN/tmux"
    chmod +x "$BIN/python3" "$BIN/tmux"
    set_flag off
    run bash "$GUARD" pre < /dev/null
    assert_silent
    set_flag karo
    run bash "$GUARD" pre < /dev/null
    assert_silent
    [ ! -e "$BATS_TEST_TMPDIR/started" ]
}

@test "an early end drains a large hook input, so the writer sees no broken pipe" {
    for flag in off karo; do
        set_flag "$flag"
        run bash -c 'set -o pipefail; head -c 2000000 /dev/zero | bash "$1" pre' _ "$GUARD"
        assert_silent || { echo "flag: $flag"; return 1; }
    done
}

# ---- the pass side ----

@test "after 5 denials the 6th call passes, shows one line and is logged" {
    place
    for i in 1 2 3 4 5; do
        run pre_bash "ls"
        assert_denied
    done
    run pre_bash "ls"
    [ "$status" -eq 0 ]
    [ "$(decision "$output")" = none ]
    [[ "$output" == *'"systemMessage"'* ]]
    [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ]
    grep -q 'released after 5 denials' "$LOG"
    run pre_bash "ls"
    assert_silent
}

@test "a new compaction starts the count again" {
    place
    for i in 1 2 3 4 5; do run pre_bash "ls"; done
    place
    run pre_bash "ls"
    assert_denied
    [[ "$output" == *"1/5"* ]]
}

@test "a broken mark passes and is logged" {
    for body in 'not json' '[]' '{}' '{"session_id":"S1","denies":"x","total":null,"ranges":[]}' \
        '{"session_id":"S1","denies":0,"total":null,"ranges":[[1]]}'; do
        place
        printf '%s' "$body" > "$MARK"
        run pre_bash "ls"
        assert_silent || { echo "body: $body"; return 1; }
    done
    grep -q 'broken mark' "$LOG"
}

@test "a mark of another session passes, is kept and is logged once" {
    place S1
    run pre_bash "ls" S2
    assert_silent
    run pre_bash "ls" S2
    assert_silent
    [ "$(grep -c 'another session' "$LOG")" -eq 1 ]
    run pre_bash "ls" S1
    assert_denied
}

@test "an unexpected hook input passes and is logged" {
    place
    for body in 'not json' '[1]' '{"tool_name":"Bash","tool_input":{}}' '{"session_id":"S1","tool_input":{}}' \
        '{"session_id":"S1","tool_name":"Bash","tool_input":"ls"}' ''; do
        : > "$LOG"
        run bash -c 'printf "%s" "$1" | bash "$2" pre' _ "$body" "$GUARD"
        assert_silent || { echo "body: $body"; return 1; }
        grep -q 'fail-open' "$LOG" || { echo "no log for: $body"; return 1; }
    done
}

@test "an unexpected Read result shape removes the mark and is logged" {
    for response in '"text"' '{"type":"file_unchanged","file":{"filePath":"x"}}' \
        '{"type":"text","file":{"startLine":1,"totalLines":31}}' \
        '{"type":"text","file":{"startLine":"1","numLines":31,"totalLines":31}}' '{}'; do
        place
        : > "$LOG"
        hook_json Read "{\"file_path\": $(json_str "$INSTR")}" S1 "{\"tool_response\": $response}" | guard post
        [ ! -e "$MARK" ] || { echo "response: $response"; return 1; }
        grep -q 'unexpected Read result shape' "$LOG"
    done
}

@test "a missing instruction file passes" {
    place
    mv "$INSTR" "$INSTR.gone"
    run pre_bash "ls"
    assert_silent
}

@test "python failing: the call passes and is logged" {
    place
    printf '#!/usr/bin/env bash\necho "{\\"hookSpecificOutput\\":{}}"\nexit 1\n' > "$BIN/python3"
    chmod +x "$BIN/python3"
    run bash "$GUARD" pre <<< '{}'
    assert_silent
    grep -q 'python exit 1' "$LOG"
}

@test "python too slow: the call passes and is logged" {
    place
    printf '#!/usr/bin/env bash\nexec sleep 10\n' > "$BIN/python3"
    chmod +x "$BIN/python3"
    run bash "$GUARD" pre <<< '{}'
    assert_silent
    grep -q 'python exit 124' "$LOG"
}

@test "tmux too slow: the call passes and is logged" {
    place
    printf '#!/usr/bin/env bash\nexec sleep 10\n' > "$BIN/tmux"
    chmod +x "$BIN/tmux"
    run bash "$GUARD" pre <<< '{}'
    assert_silent
    grep -q 'tmux did not answer' "$LOG"
}

@test "hook input that never ends: the call passes and is logged" {
    place
    run bash "$GUARD" pre < <(exec sleep 3)
    assert_silent
    grep -q 'no hook input in time' "$LOG"
}

@test "the mark staying locked: the call passes and is logged" {
    place
    exec 8>> "$MARK.lock"
    flock -x 8
    run pre_bash "ls"
    exec 8>&-
    assert_silent
    grep -q 'stayed locked' "$LOG"
}

# ---- the commands in settings.json ----

hook_command() {
    "$REAL_PY" - "$REPO/.claude/settings.json" "$1" "$2" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1]))["hooks"][sys.argv[2]]
found = [h["command"] for e in hooks for h in e["hooks"] if h["command"].split("pretooluse_reread_guard.sh")[-1].startswith(" " + sys.argv[3])]
assert len(found) == 1, found
print(found[0])
PY
}

@test "the command written in settings.json denies" {
    place
    command="$(hook_command PreToolUse pre)"
    export CLAUDE_PROJECT_DIR="$T"
    run bash -c "$(printf '%s' "$command")" < <(hook_json Bash '{"command": "ls"}')
    [ "$status" -eq 0 ]
    assert_denied
}

@test "a guard with a syntax error still lets the call through the settings.json commands" {
    place
    sed -i '2i )' "$GUARD"
    run bash "$GUARD" pre < /dev/null
    [ "$status" -eq 2 ]
    export CLAUDE_PROJECT_DIR="$T"
    for event in "PreToolUse pre" "PostToolUse post"; do
        command="$(hook_command $event)"
        run bash -c "{ $command; } 2>/dev/null" < <(hook_json Bash '{"command": "ls"}' 2>/dev/null)
        assert_silent
    done
}

@test "settings.json: the guard runs before every tool and after Read, with a 5 second limit" {
    "$REAL_PY" - "$REPO/.claude/settings.json" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1]))["hooks"]
def mine(event):
    return [(e.get("matcher"), h["timeout"]) for e in hooks[event] for h in e["hooks"] if "reread_guard" in h["command"]]
assert mine("PreToolUse") == [(None, 5)], mine("PreToolUse")
assert mine("PostToolUse") == [("Read", 5)], mine("PostToolUse")
PY
}

# ---- SessionStart ----

session_start() {
    printf '{"session_id":"S1","source":"%s"}' "$1" | bash "$T/scripts/session_start_hook.sh"
}

@test "SessionStart: compact and clear place a mark, startup and resume do not" {
    for source in startup resume; do
        session_start "$source" > /dev/null
        [ ! -e "$MARK" ]
    done
    for source in compact clear; do
        session_start "$source" > /dev/null
        grep -q "\"source\": \"$source\"" "$MARK"
        mv "$MARK" "$MARK.$source"
    done
}

@test "SessionStart: flag off or a seat outside the flag places no mark" {
    set_flag off
    session_start compact > /dev/null
    set_flag karo
    FAKE_AGENT=gunshi
    session_start compact > /dev/null
    [ ! -e "$T/logs/reread_guard" ]
}

@test "SessionStart: compact adds one line with the time, whatever the flag" {
    for flag in off karo; do
        set_flag "$flag"
        for seat in shogun karo gunshi; do
            FAKE_AGENT=$seat
            session_start startup > "$BATS_TEST_TMPDIR/startup"
            session_start compact > "$BATS_TEST_TMPDIR/compact"
            added="$(diff "$BATS_TEST_TMPDIR/startup" "$BATS_TEST_TMPDIR/compact" | grep '^[<>]')"
            [ "$(printf '%s\n' "$added" | wc -l)" -eq 1 ]
            [[ "$added" =~ ^\>\ この区切り\(compaction\)は\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}\ に起きた。上に見える作業は、それより前に済ませた物。$ ]]
            [ "$(sed -n 2p "$BATS_TEST_TMPDIR/compact")" = "${added#> }" ]
            for source in resume clear; do
                session_start "$source" | cmp - "$BATS_TEST_TMPDIR/startup"
            done
        done
    done
}

@test "SessionStart: an ashigaru gets no time line" {
    FAKE_AGENT=ashigaru1
    run session_start compact
    [ "$status" -eq 0 ]
    [[ "$output" != *"この区切り"* ]]
}

@test "SessionStart: a failing mark step leaves the text and exit 0" {
    session_start clear > "$BATS_TEST_TMPDIR/good"
    for body in 'exit 1' ')' 'exec sleep 20' 'echo noise; echo noise >&2; exit 2'; do
        printf '#!/usr/bin/env bash\n%s\n' "$body" > "$GUARD"
        run session_start clear
        [ "$status" -eq 0 ]
        [ "$output" = "$(cat "$BATS_TEST_TMPDIR/good")" ] || { echo "body: $body -> $output"; return 1; }
    done
    mv "$GUARD" "$GUARD.gone"
    run session_start clear
    [ "$status" -eq 0 ]
    [ "$output" = "$(cat "$BATS_TEST_TMPDIR/good")" ]
}
