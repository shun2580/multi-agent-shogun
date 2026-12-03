#!/usr/bin/env bats
# test_inbox_empty_form.bats — shape of an emptied inbox file
#
# An empty inbox must be a bare `messages:` line (null value), so that a tool
# which appends `- id: ...` to the file as plain text still leaves valid YAML.
# `messages: []` closes the list and the appended entry breaks the whole file.
# scripts/inbox_watcher.sh is covered by its own tests.
#
#   T-IEF-001: inbox_write.sh creating a new inbox leaves the appendable form
#   T-IEF-002: watcher_supervisor.sh ensure_inbox_file leaves the appendable form
#   T-IEF-003: slim_yaml.py emptying an inbox leaves the appendable form
#   T-IEF-004: slim_yaml.py emptying an inbox keeps other top-level keys
#   T-IEF-005: slim_yaml.py accepts an inbox whose messages value is null
#   T-IEF-006: slim_yaml.py karo run goes past a null inbox and slims the next one
#   T-IEF-007: agent_status.sh unread count reads a null inbox as 0
#   T-IEF-008: stop_hook_inbox.sh summary reads a null inbox as an empty list

PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"

setup() {
    PY="$PROJECT_ROOT/.venv/bin/python3"
    ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$ROOT/scripts" "$ROOT/queue/inbox"
    cp "$PROJECT_ROOT/scripts/inbox_write.sh" "$ROOT/scripts/inbox_write.sh"

    export SHOGUN_QUEUE_DIR="$ROOT/queue"
    export SLIM_YAML_NTFY_SCRIPT="$BATS_TEST_TMPDIR/fake_ntfy.sh"
    printf '#!/bin/sh\nexit 0\n' > "$SLIM_YAML_NTFY_SCRIPT"
    chmod +x "$SLIM_YAML_NTFY_SCRIPT"
    export SLIM_YAML_DASHBOARD_MD="$BATS_TEST_TMPDIR/dashboard.md"
}

use_real_python() {
    ln -s "$PROJECT_ROOT/.venv" "$ROOT/.venv"
}

# append one entry the way an outside tool does: plain text at the end of the file
append_entry() {
    printf -- "- id: msg_appended\n  from: outside\n  type: note\n  content: appended as text\n  read: false\n" >> "$1"
}

# prints the ids in the file, space separated; fails if the file is not valid YAML
ids_of() {
    "$PY" -c '
import sys, yaml
with open(sys.argv[1]) as f:
    data = yaml.safe_load(f)
print(" ".join(m["id"] for m in (data.get("messages") or [])))
' "$1"
}

count_of() {
    ids_of "$1" | wc -w | tr -d ' '
}

# the emptied file takes a text append, and inbox_write.sh can still write to it
assert_appendable() {
    local file="$1" agent="$2"
    append_entry "$file"
    run ids_of "$file"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = "msg_appended" ]

    [ -e "$ROOT/.venv" ] || use_real_python
    run bash "$ROOT/scripts/inbox_write.sh" "$agent" "next message" note outside_sender
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(count_of "$file")" = "2" ]
}

@test "T-IEF-001: new inbox created by inbox_write.sh takes a text append" {
    # the message write fails, so only the freshly created file remains
    mkdir -p "$ROOT/.venv/bin"
    printf '#!/bin/sh\nexit 1\n' > "$ROOT/.venv/bin/python3"
    chmod +x "$ROOT/.venv/bin/python3"
    run bash "$ROOT/scripts/inbox_write.sh" target_a "first message" note outside_sender
    [ "$status" -ne 0 ]
    [ "$(cat "$ROOT/queue/inbox/target_a.yaml")" = "messages:" ]

    mv "$ROOT/.venv" "$BATS_TEST_TMPDIR/stub_venv"
    assert_appendable "$ROOT/queue/inbox/target_a.yaml" target_a
}

@test "T-IEF-002: new inbox created by watcher_supervisor.sh takes a text append" {
    eval "$(sed -n '/^ensure_inbox_file() {/,/^}/p' "$PROJECT_ROOT/scripts/watcher_supervisor.sh")"
    (cd "$ROOT" && ensure_inbox_file target_b)
    [ "$(cat "$ROOT/queue/inbox/target_b.yaml")" = "messages:" ]
    assert_appendable "$ROOT/queue/inbox/target_b.yaml" target_b
}

@test "T-IEF-003: inbox emptied by slim_yaml.py takes a text append" {
    local file="$ROOT/queue/inbox/target_c.yaml"
    printf -- "messages:\n- id: old\n  read: true\n" > "$file"
    run "$PY" "$PROJECT_ROOT/scripts/slim_yaml.py" target_c
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(cat "$file")" = "messages:" ]
    assert_appendable "$file" target_c
}

@test "T-IEF-004: other top-level keys survive and messages stays the last line" {
    local file="$ROOT/queue/inbox/target_d.yaml"
    printf -- "note: keep me\nmessages:\n- id: old\n  read: true\n" > "$file"
    run "$PY" "$PROJECT_ROOT/scripts/slim_yaml.py" target_d
    [ "$status" -eq 0 ]
    [ "$(cat "$file")" = $'note: keep me\nmessages:' ]
    assert_appendable "$file" target_d
    grep -q '^note: keep me$' "$file"
}

@test "T-IEF-005: slim_yaml.py accepts a null inbox and leaves it unchanged" {
    local file="$ROOT/queue/inbox/target_e.yaml"
    printf 'messages:\n' > "$file"
    run "$PY" "$PROJECT_ROOT/scripts/slim_yaml.py" target_e
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(cat "$file")" = "messages:" ]
}

@test "T-IEF-006: slim_yaml.py karo run goes past a null inbox" {
    printf 'messages:\n' > "$ROOT/queue/inbox/aaa.yaml"
    printf -- "messages:\n- id: old\n  read: true\n" > "$ROOT/queue/inbox/zzz.yaml"
    printf 'commands: []\n' > "$ROOT/queue/shogun_to_karo.yaml"
    run "$PY" "$PROJECT_ROOT/scripts/slim_yaml.py" karo
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(cat "$ROOT/queue/inbox/zzz.yaml")" = "messages:" ]
}

@test "T-IEF-007: agent_status.sh counts a null inbox as 0 unread" {
    printf 'messages:\n' > "$ROOT/queue/inbox/target_g.yaml"
    eval "$(sed -n '/^get_unread_count() {/,/^}/p' "$PROJECT_ROOT/scripts/agent_status.sh")"
    SCRIPT_DIR="$ROOT" PYTHON="$PY" PYTHON_AVAILABLE=true
    run get_unread_count target_g
    [ "$status" -eq 0 ]
    [ "$output" = "0" ]
}

@test "T-IEF-008: stop_hook_inbox.sh reads a null inbox as an empty list" {
    # the grep based counter sees the comment, so the summary code runs on a null list
    printf 'messages:\n# read: false\n' > "$ROOT/queue/inbox/target_h.yaml"
    __STOP_HOOK_SCRIPT_DIR="$ROOT" __STOP_HOOK_AGENT_ID=target_h \
        run bash "$PROJECT_ROOT/scripts/stop_hook_inbox.sh" <<< '{"stop_hook_active": false, "last_assistant_message": ""}'
    echo "$output"
    [ "$status" -eq 0 ]
    reason="$(printf '%s' "$output" | "$PY" -c 'import json,sys; print(json.load(sys.stdin)["reason"])')"
    [[ "$reason" == *"内容: " ]]
}
