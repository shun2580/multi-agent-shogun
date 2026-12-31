#!/usr/bin/env bats

load "../test_helper/bats-support/load"
load "../test_helper/bats-assert/load"

setup() {
    export PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    export TEST_TMPDIR="$(mktemp -d "$BATS_TMPDIR/slim_yaml.XXXXXX")"
    export SHOGUN_QUEUE_DIR="$TEST_TMPDIR/queue"
    export TEST_PYTHON="$PROJECT_ROOT/.venv/bin/python3"
    [ -x "$TEST_PYTHON" ] || TEST_PYTHON="python3"
    mkdir -p "$SHOGUN_QUEUE_DIR"/{tasks,reports,inbox}

    # Fail-loud parse-error alerts (cmd_111 Part B) call ntfy.sh and append
    # to dashboard.md. Override both so tests never fire a real push
    # notification and can assert on what would have been sent.
    export SLIM_YAML_NTFY_LOG="$TEST_TMPDIR/ntfy.log"
    export SLIM_YAML_NTFY_SCRIPT="$TEST_TMPDIR/fake_ntfy.sh"
    cat > "$SLIM_YAML_NTFY_SCRIPT" <<'EOS'
#!/bin/bash
echo "$*" >> "$SLIM_YAML_NTFY_LOG"
EOS
    chmod +x "$SLIM_YAML_NTFY_SCRIPT"
    export SLIM_YAML_DASHBOARD_MD="$TEST_TMPDIR/dashboard.md"
    printf '## 🚨 要対応\n' > "$SLIM_YAML_DASHBOARD_MD"
}

teardown() {
    rm -rf "$TEST_TMPDIR"
}

write_yaml() {
    local file="$1" value="$2"
    mkdir -p "$(dirname "$file")"
    printf '%s\n' "$value" > "$file"
}

run_slim() {
    "$TEST_PYTHON" "$PROJECT_ROOT/scripts/slim_yaml.py" "$@"
}

run_slim_wrapper() {
    bash "$PROJECT_ROOT/scripts/slim_yaml.sh" "$@"
}

yaml_value() {
    local file="$1" expr="$2"
    "$TEST_PYTHON" - "$file" "$expr" <<'PY'
import sys
import yaml

path, expr = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fh:
    data = yaml.safe_load(fh) or {}

value = data
for key in expr.split("."):
    if isinstance(value, dict):
        value = value.get(key)
    else:
        value = None
        break
print("" if value is None else value)
PY
}

@test "dry-run does not mutate commands tasks reports inbox migration or create archive dir" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n- id: cmd_done\n  status: done\n- id: cmd_pending\n  status: pending\n'
    write_yaml "$SHOGUN_QUEUE_DIR/tasks/ashigaru1.yaml" $'worker_id: ashigaru1\nstatus: done\n'
    write_yaml "$SHOGUN_QUEUE_DIR/reports/ashigaru1_cmd_done.yaml" $'parent_cmd: cmd_done\nstatus: done\n'
    touch -d "2 days ago" "$SHOGUN_QUEUE_DIR/reports/ashigaru1_cmd_done.yaml"
    write_yaml "$SHOGUN_QUEUE_DIR/inbox/karo.yaml" $'messages:\n- id: m1\n  read: true\n- id: m2\n  read: false\n'
    mkdir -p "$SHOGUN_QUEUE_DIR/reports/archive"
    write_yaml "$SHOGUN_QUEUE_DIR/reports/archive/old.yaml" "status: done"

    before="$(find "$SHOGUN_QUEUE_DIR" -type f -print0 | sort -z | xargs -0 sha256sum)"

    run run_slim karo --dry-run
    assert_success
    assert_output --partial "[DRY-RUN] would archive"

    after="$(find "$SHOGUN_QUEUE_DIR" -type f -print0 | sort -z | xargs -0 sha256sum)"
    [ "$before" = "$after" ]
    [ ! -d "$SHOGUN_QUEUE_DIR/archive" ]
    [ -f "$SHOGUN_QUEUE_DIR/reports/archive/old.yaml" ]
}

@test "wrapper dry-run does not create queue lock file" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n- id: cmd_done\n  status: done\n'

    run run_slim_wrapper karo --dry-run
    assert_success

    [ ! -e "$SHOGUN_QUEUE_DIR/.slim_yaml.lock" ]
    [ "$(yaml_value "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue.0.id")" = "" ]
    "$TEST_PYTHON" - "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" <<'PY'
import sys, yaml
data = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
assert data["queue"][0]["id"] == "cmd_done"
PY
}

@test "archives terminal commands using canonical statuses and keeps non-terminal commands" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n- id: cmd_done\n  status: done\n- id: cmd_cancelled\n  status: cancelled\n- id: cmd_paused\n  status: paused\n- id: cmd_pending\n  status: pending\n- id: cmd_in_progress\n  status: in_progress\n- id: cmd_blocked\n  status: blocked\n'

    run run_slim karo
    assert_success

    [ "$(yaml_value "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue.0.id")" = "" ]
    "$TEST_PYTHON" - "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" <<'PY'
import sys, yaml
data = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
ids = [item["id"] for item in data["queue"]]
assert ids == ["cmd_pending", "cmd_in_progress", "cmd_blocked"], ids
PY
    archive_count="$(find "$SHOGUN_QUEUE_DIR/archive" -name 'shogun_to_karo_*.yaml' | wc -l)"
    [ "$archive_count" -eq 1 ]
}

@test "blocked_on_lord / waiting / blocked commands are kept, never archived, and not reported as non-canonical (close_when / blocked_on / waiting_on fields survive)" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n- id: cmd_done\n  status: done\n- id: cmd_lord\n  status: blocked_on_lord\n  blocked_on: a key only the Lord holds\n  close_when: the key is set\n- id: cmd_wait\n  status: waiting\n  waiting_on: cmd_lord\n  close_when: cmd_lord is done\n- id: cmd_old\n  status: blocked\n'

    run run_slim karo
    assert_success
    echo "$output"
    [[ "$output" != *"non-canonical command status"* ]]

    "$TEST_PYTHON" - "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" <<'PY'
import sys, yaml
data = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
ids = [item["id"] for item in data["queue"]]
assert ids == ["cmd_lord", "cmd_wait", "cmd_old"], ids
assert data["queue"][0]["blocked_on"] == "a key only the Lord holds"
assert data["queue"][1]["waiting_on"] == "cmd_lord"
assert data["queue"][1]["close_when"] == "cmd_lord is done"
PY
}

@test "a made-up command status is still reported as non-canonical (the new values are not a catch-all)" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n- id: cmd_weird\n  status: waiting_for_nothing\n'

    run run_slim karo
    assert_success
    [[ "$output" == *"non-canonical command status: cmd_weird:waiting_for_nothing"* ]]
}

@test "supports current top-level task status and resets canonical task to top-level idle" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue: []"
    write_yaml "$SHOGUN_QUEUE_DIR/tasks/ashigaru1.yaml" $'worker_id: ashigaru1\ntask_id: subtask_done\nstatus: done\n'
    write_yaml "$SHOGUN_QUEUE_DIR/tasks/subtask_done.yaml" $'task_id: subtask_done\nstatus: done\n'

    run run_slim karo
    assert_success

    [ "$(yaml_value "$SHOGUN_QUEUE_DIR/tasks/ashigaru1.yaml" "status")" = "idle" ]
    [ "$(yaml_value "$SHOGUN_QUEUE_DIR/tasks/ashigaru1.yaml" "worker_id")" = "ashigaru1" ]
    [ ! -f "$SHOGUN_QUEUE_DIR/tasks/subtask_done.yaml" ]
    [ -f "$SHOGUN_QUEUE_DIR/archive/tasks/subtask_done.yaml" ]
}

@test "supports legacy task.status and preserves legacy idle shape" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue: []"
    write_yaml "$SHOGUN_QUEUE_DIR/tasks/ashigaru2.yaml" $'task:\n  task_id: subtask_legacy\n  status: done\n'

    run run_slim karo
    assert_success

    [ "$(yaml_value "$SHOGUN_QUEUE_DIR/tasks/ashigaru2.yaml" "task.status")" = "idle" ]
    [ "$(yaml_value "$SHOGUN_QUEUE_DIR/tasks/ashigaru2.yaml" "status")" = "" ]
}

@test "archives read inbox messages and preserves unread messages" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue: []"
    write_yaml "$SHOGUN_QUEUE_DIR/inbox/karo.yaml" $'messages:\n- id: read-msg\n  read: true\n- id: unread-msg\n  read: false\n'

    run run_slim karo
    assert_success

    "$TEST_PYTHON" - "$SHOGUN_QUEUE_DIR/inbox/karo.yaml" <<'PY'
import sys, yaml
data = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
ids = [item["id"] for item in data["messages"]]
assert ids == ["unread-msg"], ids
PY
    archive_count="$(find "$SHOGUN_QUEUE_DIR/archive" -name 'inbox_karo_*.yaml' | wc -l)"
    [ "$archive_count" -eq 1 ]
}

@test "ntfy inbox old pending entries are inventoried but not deleted" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue: []"
    write_yaml "$SHOGUN_QUEUE_DIR/ntfy_inbox.yaml" $'inbox:\n- id: pending-old\n  status: pending\n  timestamp: "2000-01-01T00:00:00+09:00"\n- id: done-old\n  status: done\n  timestamp: "2000-01-01T00:00:00+09:00"\n'

    run run_slim karo --dry-run
    assert_success
    assert_output --partial "old ntfy pending/non-terminal entries kept"
    assert_output --partial "old ntfy terminal entries available for explicit cleanup"

    [ "$(yaml_value "$SHOGUN_QUEUE_DIR/ntfy_inbox.yaml" "inbox.0.id")" = "" ]
    "$TEST_PYTHON" - "$SHOGUN_QUEUE_DIR/ntfy_inbox.yaml" <<'PY'
import sys, yaml
data = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
ids = [item["id"] for item in data["inbox"]]
assert ids == ["pending-old", "done-old"], ids
PY
}

# --- cmd_111 Part B: load_yaml() fail-loud on parse failure ---

@test "corrupt shogun_to_karo.yaml fires the fail-loud alert path (ntfy + dashboard) and exits non-zero" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n  bad: [unclosed\n'

    run run_slim karo
    assert_failure
    assert_output --partial "Error: failed to parse"

    # ntfy.sh (stubbed) was invoked with a parse-failure alert
    assert [ -f "$SLIM_YAML_NTFY_LOG" ]
    run cat "$SLIM_YAML_NTFY_LOG"
    assert_output --partial "YAML破損検知"
    assert_output --partial "shogun_to_karo.yaml"

    # dashboard.md 🚨要対応 section got an entry a deadman/human can see
    run cat "$SLIM_YAML_DASHBOARD_MD"
    assert_output --partial "YAMLパース失敗検知"
    assert_output --partial "shogun_to_karo.yaml"
}

@test "corrupt single task file is skipped without blocking other agents' task files, exit non-zero" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue: []"
    write_yaml "$SHOGUN_QUEUE_DIR/tasks/ashigaru1.yaml" $'worker_id: ashigaru1\nstatus: done\n'
    write_yaml "$SHOGUN_QUEUE_DIR/tasks/ashigaru2.yaml" $'worker_id: ashigaru2\nstatus: [unclosed\n'

    run run_slim karo
    assert_failure
    assert_output --partial "failed to parse task file ashigaru2.yaml"

    # Healthy file still processed (reset to idle) despite the sibling's corruption
    [ "$(yaml_value "$SHOGUN_QUEUE_DIR/tasks/ashigaru1.yaml" "status")" = "idle" ]
    # Corrupt file left untouched, not silently emptied or archived
    run cat "$SHOGUN_QUEUE_DIR/tasks/ashigaru2.yaml"
    assert_output --partial "[unclosed"
}

@test "empty file and inbox: with no value are normal-empty, do not fire the fail-loud alert" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue: []"
    : > "$SHOGUN_QUEUE_DIR/ntfy_inbox.yaml"

    run run_slim karo --dry-run
    assert_success
    refute_output --partial "failed to parse"
    [ ! -s "$SLIM_YAML_NTFY_LOG" ]
    run cat "$SLIM_YAML_DASHBOARD_MD"
    refute_output --partial "YAMLパース失敗検知"

    # `inbox:` present with no value parses to {'inbox': None} -- syntactically
    # valid YAML, not a parse failure, so the fail-loud path must not fire.
    write_yaml "$SHOGUN_QUEUE_DIR/ntfy_inbox.yaml" $'inbox:\n'
    run run_slim karo --dry-run
    assert_success
    refute_output --partial "failed to parse"
    refute_output --partial "ntfy inbox is not a list"
}

@test "regression: queue/ntfy_inbox.yaml 'inbox:' empty-value no longer reports 'not a list' (the cmd_111 incident case)" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue: []"
    # Exact real-world shape that broke for ~2 months: `inbox:` key present
    # with no value -> yaml.safe_load gives {'inbox': None}. The old
    # `data.get('inbox', [])` only substitutes the default when the key is
    # ABSENT, so it returned None -> isinstance(None, list) is False ->
    # "ntfy inbox is not a list" -> return False -> exit 1, silently, forever.
    write_yaml "$SHOGUN_QUEUE_DIR/ntfy_inbox.yaml" $'inbox:\n'

    run run_slim karo
    assert_success
    refute_output --partial "ntfy inbox is not a list"
}

# --- cmd_350: the dashboard alert must be one item the status band can count ---

# Print parseAlerts(dashboard) as JSON. lib.js is copied to .mjs so any node version loads it as a module.
band_alerts() {
    cp "$PROJECT_ROOT/mods/status/hooks/lib.js" "$TEST_TMPDIR/lib.mjs"
    node --input-type=module -e '
        import { readFileSync } from "node:fs"
        const { parseAlerts } = await import(process.argv[1])
        console.log(JSON.stringify(parseAlerts(readFileSync(process.argv[2], "utf8"))))
    ' "$TEST_TMPDIR/lib.mjs" "$SLIM_YAML_DASHBOARD_MD"
}

alert_items() {
    grep -c '^- 🚨 \*\*【YAMLパース失敗検知: ' "$SLIM_YAML_DASHBOARD_MD"
}

@test "parse alert is written as a single dashboard item that parseAlerts counts" {
    printf '# dashboard\n## 🚨 要対応\n- open item\n\n## next\n' > "$SLIM_YAML_DASHBOARD_MD"
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n  bad: [unclosed\n'

    run run_slim karo
    assert_failure

    [ "$(alert_items)" -eq 1 ]
    # header, alert, old item, blank, next header: the multi-line parser error adds no extra line
    [ "$(wc -l < "$SLIM_YAML_DASHBOARD_MD")" -eq 6 ]
    run sed -n 3p "$SLIM_YAML_DASHBOARD_MD"
    assert_output --regexp '^- 🚨 \*\*【YAMLパース失敗検知: .*/shogun_to_karo\.yaml】\([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\)\*\* .*エラー内容: '
    run band_alerts
    assert_success
    assert_output '{"ok":true,"count":2}'
}

@test "repeated failure of the same file refreshes the time instead of adding an item" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n  bad: [unclosed\n'
    run run_slim karo
    assert_failure
    sed -i -E 's/】\([0-9: -]+\)/】(2000-01-01 00:00)/' "$SLIM_YAML_DASHBOARD_MD"
    printf '  note added by hand\n' >> "$SLIM_YAML_DASHBOARD_MD"

    run run_slim karo
    assert_failure

    [ "$(alert_items)" -eq 1 ]
    run cat "$SLIM_YAML_DASHBOARD_MD"
    refute_output --partial "2000-01-01 00:00"
    assert_output --partial "note added by hand"
    run band_alerts
    assert_output '{"ok":true,"count":1}'
}

@test "failures of different files get their own items" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" "queue: []"
    write_yaml "$SHOGUN_QUEUE_DIR/tasks/ashigaru1.yaml" $'status: [unclosed\n'
    write_yaml "$SHOGUN_QUEUE_DIR/tasks/ashigaru2.yaml" $'status: [unclosed\n'

    run run_slim karo
    assert_failure
    run run_slim karo
    assert_failure

    [ "$(alert_items)" -eq 2 ]
    run band_alerts
    assert_output '{"ok":true,"count":2}'
}

@test "a resolved item does not hide a new failure of the same file" {
    write_yaml "$SHOGUN_QUEUE_DIR/shogun_to_karo.yaml" $'queue:\n  bad: [unclosed\n'
    run run_slim karo
    assert_failure
    sed -i 's/^- 🚨 /- ✅ /' "$SLIM_YAML_DASHBOARD_MD"

    run run_slim karo
    assert_failure

    [ "$(alert_items)" -eq 1 ]
    [ "$(grep -c '^- ✅ ' "$SLIM_YAML_DASHBOARD_MD")" -eq 1 ]
    run band_alerts
    assert_output '{"ok":true,"count":1}'
}

# ---- cmd_556: slim_yaml rewrites an inbox under the same locks as inbox_write.sh -----------------
# A root of its own for inbox_write.sh (it writes <its root>/queue/inbox): the queue of this test.
race_setup() {
    mkdir -p "$TEST_TMPDIR/scripts" "$TEST_TMPDIR/.venv/bin" "$TEST_TMPDIR/race"
    cp "$PROJECT_ROOT/scripts/inbox_write.sh" "$TEST_TMPDIR/scripts/"
    printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$TEST_PYTHON" > "$TEST_TMPDIR/.venv/bin/python3"
    chmod +x "$TEST_TMPDIR/.venv/bin/python3"
}

seed_inbox() { # <agent>: one read message (to be archived) and one unread
    write_yaml "$SHOGUN_QUEUE_DIR/inbox/$1.yaml" "messages:
- {id: msg_old_read, from: lord, content: old read, read: true}
- {id: msg_old_unread, from: lord, content: old unread, read: false}"
}

send_to() { # <agent> <text>
    timeout 30 bash "$TEST_TMPDIR/scripts/inbox_write.sh" "$1" "$2" note tester
}

# slim_yaml.py for <agent>, stopped just after it has read the inbox file $RACE_FILE, until the writer is done
# (or $RACE_HOLD seconds: a writer that waits for the lock is not done before slim_yaml lets go of it)
slim_paused() {
    "$TEST_PYTHON" - "$PROJECT_ROOT/scripts" "$TEST_TMPDIR/race" "$1" <<'PY'
import os
import signal
import sys
import time
from pathlib import Path

sys.path.insert(0, sys.argv[1])
race = Path(sys.argv[2])
import slim_yaml

real_load = slim_yaml.load_yaml


def load(path):
    data = real_load(path)
    if Path(path).name == os.environ['RACE_FILE']:
        (race / 'read').touch()
        if os.environ.get('RACE_SIGNAL'):  # this process gets the signal while it holds the lock
            signal.raise_signal(getattr(signal, os.environ['RACE_SIGNAL']))
        end = time.monotonic() + float(os.environ.get('RACE_HOLD', '2'))
        while not (race / 'written').exists() and time.monotonic() < end:
            time.sleep(0.05)
    return data


slim_yaml.load_yaml = load
sys.argv = ['slim_yaml.py', sys.argv[3]]
slim_yaml.main()
PY
}

write_during_slim() { # <agent whose slim_yaml runs> <inbox that is written meanwhile>
    local i slim
    RACE_FILE="$2.yaml" slim_paused "$1" > "$TEST_TMPDIR/race/slim.out" 2>&1 &
    slim=$!
    for i in $(seq 1 100); do [ -e "$TEST_TMPDIR/race/read" ] && break; sleep 0.05; done
    [ -e "$TEST_TMPDIR/race/read" ] || { cat "$TEST_TMPDIR/race/slim.out"; return 1; }
    send_to "$2" "written during slim" || return 1
    touch "$TEST_TMPDIR/race/written"
    wait "$slim" || { cat "$TEST_TMPDIR/race/slim.out"; return 1; }
}

contents_of() { # <inbox or archive files>: the content of every message, one per line
    "$TEST_PYTHON" - "$@" <<'PY'
import sys
import yaml

for path in sys.argv[1:]:
    with open(path, encoding='utf-8') as f:
        for m in (yaml.safe_load(f) or {}).get('messages') or []:
            print(m.get('content'))
PY
}

no_lock_left() { [ -z "$(find "$SHOGUN_QUEUE_DIR/inbox" -name '*.lock.d')" ]; }

@test "cmd_556: a message written to the shogun inbox while slim_yaml rewrites it is not lost" {
    race_setup
    seed_inbox shogun
    write_during_slim shogun shogun
    run contents_of "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
    assert_output $'old unread\nwritten during slim'
    run contents_of "$SHOGUN_QUEUE_DIR"/archive/inbox_shogun_*.yaml
    assert_output 'old read'
    no_lock_left
}

@test "cmd_556: the same for a seat inbox while the karo slims every inbox" {
    race_setup
    seed_inbox ashigaru3
    write_during_slim karo ashigaru3
    run contents_of "$SHOGUN_QUEUE_DIR/inbox/ashigaru3.yaml"
    assert_output $'old unread\nwritten during slim'
    no_lock_left
}

@test "cmd_556: an inbox whose lock directory is held is left as it is, the others are slimmed" {
    seed_inbox shogun
    seed_inbox gunshi
    cp "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml" "$TEST_TMPDIR/before"
    mkdir "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml.lock.d"
    SLIM_YAML_INBOX_LOCK_TIMEOUT=0.3 run run_slim karo
    assert_success
    assert_output --partial "Skipped shogun.yaml"
    cmp "$TEST_TMPDIR/before" "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
    [ -d "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml.lock.d" ]   # not ours: left to its owner
    run contents_of "$SHOGUN_QUEUE_DIR/inbox/gunshi.yaml"
    assert_output 'old unread'
}

@test "cmd_556: the flock alone held: the inbox is left as it is and no lock directory stays" {
    command -v flock > /dev/null
    seed_inbox shogun
    cp "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml" "$TEST_TMPDIR/before"
    exec 7> "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml.lock"
    flock -x 7
    SLIM_YAML_INBOX_LOCK_TIMEOUT=0.3 run run_slim shogun
    exec 7>&-
    assert_success
    assert_output --partial "Skipped shogun.yaml"
    cmp "$TEST_TMPDIR/before" "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
    no_lock_left
}

@test "cmd_556: slim_yaml told to end while it holds an inbox lock leaves no lock directory" {
    local name
    for name in SIGTERM SIGHUP; do
        race_setup
        seed_inbox shogun
        RACE_FILE=shogun.yaml RACE_SIGNAL="$name" run slim_paused shogun
        [ "$status" -ne 0 ]
        [ -e "$TEST_TMPDIR/race/read" ]   # it did hold the lock when the signal came
        no_lock_left
        run contents_of "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
        assert_output $'old read\nold unread'
    done
}

# one already read message, added under the same two locks, so that slim_yaml has something to rewrite
add_read() { # <n>
    local file="$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
    until mkdir "$file.lock.d" 2> /dev/null; do sleep 0.02; done
    { flock -x 7; printf -- '- {id: msg_read_%s, from: tester, content: read %s, read: true}\n' "$1" "$1" >> "$file"; } 7>> "$file.lock"
    rmdir "$file.lock.d"
}

@test "cmd_556: writers and slim_yaml over and over side by side: no unread message lost, nobody stuck" {
    command -v flock > /dev/null
    race_setup
    seed_inbox shogun
    ( for i in $(seq 1 30); do add_read "$i" && send_to shogun "stress $i" || exit 1; done ) > "$TEST_TMPDIR/race/writer.out" 2>&1 &
    local writer=$! rounds=0
    while ps -p "$writer" > /dev/null 2>&1; do
        timeout 30 "$TEST_PYTHON" "$PROJECT_ROOT/scripts/slim_yaml.py" shogun > /dev/null 2>&1
        rounds=$((rounds + 1))
    done
    wait "$writer"
    echo "# slim rounds beside 30 writes: $rounds" >&3
    [ "$rounds" -ge 3 ]
    run contents_of "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
    [ "$(grep -c '^stress ' <<< "$output")" -eq 30 ]
    [ -n "$(ls "$SHOGUN_QUEUE_DIR"/archive/inbox_shogun_*.yaml)" ]
    no_lock_left
}

@test "cmd_556: a dry run takes no lock and creates no file beside the inbox" {
    seed_inbox shogun
    run run_slim shogun --dry-run
    assert_success
    [ "$(ls -A "$SHOGUN_QUEUE_DIR/inbox")" = "shogun.yaml" ]
}

# slim_yaml.py for the shogun; $1: cut = the process ends in the middle of writing the inbox, still = the clock stands
slim_hooked() {
    "$TEST_PYTHON" - "$PROJECT_ROOT/scripts" "$SHOGUN_QUEUE_DIR/inbox" "$1" <<'PY'
import io
import os
import sys

sys.path.insert(0, sys.argv[1])
import slim_yaml

inbox, how = os.path.realpath(sys.argv[2]), sys.argv[3]
if how == 'still':
    slim_yaml.get_timestamp = lambda: '20261231120000'
else:
    real_dump = slim_yaml.yaml.dump

    def dump(data, stream=None, **kwargs):
        name = getattr(stream, 'name', None)
        if isinstance(name, int):  # opened from a descriptor (a temporary file)
            name = os.readlink('/proc/self/fd/%d' % name)
        if name is None or os.path.dirname(os.path.realpath(name)) != inbox:
            return real_dump(data, stream, **kwargs)
        text = io.StringIO()
        real_dump(data, text, **kwargs)
        stream.write(text.getvalue()[:len(text.getvalue()) // 2])
        stream.flush()
        print('cut here', flush=True)
        os._exit(9)

    slim_yaml.yaml.dump = dump
sys.argv = ['slim_yaml.py', 'shogun']
slim_yaml.main()
PY
}

@test "cmd_556: slim_yaml ended in the middle of writing an inbox leaves the inbox whole" {
    seed_inbox shogun
    cp "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml" "$TEST_TMPDIR/before"
    run slim_hooked cut
    assert_failure 9
    assert_output --partial "cut here"
    run cmp "$TEST_TMPDIR/before" "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
    assert_success
    # what is left of the cut write is not a file the readers of queue/inbox/*.yaml take
    run bash -c 'ls "$1"/*.yaml' _ "$SHOGUN_QUEUE_DIR/inbox"
    assert_output "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
}

@test "cmd_556: the rewritten inbox keeps its mode" {
    seed_inbox shogun
    chmod 640 "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
    run run_slim shogun
    assert_success
    [ "$(stat -c %a "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml")" = 640 ]
    run contents_of "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml"
    assert_output 'old unread'
}

@test "cmd_556: two slims of one seat within the same second keep both archives" {
    seed_inbox shogun
    run slim_hooked still
    assert_success
    write_yaml "$SHOGUN_QUEUE_DIR/inbox/shogun.yaml" "messages:
- {id: msg_second, from: karo, content: second read, read: true}"
    run slim_hooked still
    assert_success
    run contents_of "$SHOGUN_QUEUE_DIR/archive/inbox_shogun_20261231120000.yaml"
    assert_output 'old read'
    run contents_of "$SHOGUN_QUEUE_DIR/archive/inbox_shogun_20261231120000_2.yaml"
    assert_output 'second read'
}
