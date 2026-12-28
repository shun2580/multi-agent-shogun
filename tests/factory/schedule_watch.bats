#!/usr/bin/env bats
# schedule_watch.bats — tests for scripts/factory/schedule-watch
#
# GitHub and ntfy are never contacted: a fake gh-factory answers from a JSON file written by
# schedule_watch_fixtures/make-data.py and a fake ntfy appends the message to a file. The registry, the state and
# the log are throwaway ones under the git-ignored .work/ directory. All names are made up.
#
# Run: bats tests/factory/schedule_watch.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/schedule-watch"
    FIXTURES="$BATS_TEST_DIRNAME/schedule_watch_fixtures"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_schedule_watch_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    export TZ=UTC
    export SHOGUN_SCHEDULE_WATCH_ROOT="$BASE/root"
    export SHOGUN_SCHEDULE_WATCH_GH="$FIXTURES/fake-gh-factory"
    export SHOGUN_SCHEDULE_WATCH_NTFY="$FIXTURES/fake-ntfy"
    export SHOGUN_SCHEDULE_WATCH_NOW="2026-12-06T12:00:00Z"
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
    export FAKE_GHF_DATA="$BASE/data.json"
    export FAKE_GHF_LOG="$BASE/ghf.log"
    export FAKE_NTFY_LOG="$BASE/ntfy.log"
    # cmd_457 public road: a fake curl and a throwaway list. The flag is off unless a test turns it on.
    export SHOGUN_SCHEDULE_WATCH_CURL="$FIXTURES/fake-curl"
    export SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST="$BASE/public.yaml"
    export FAKE_CURL_LOG="$BASE/curl.log"
    cat > "$BASE/public.yaml" <<'PUBYAML'
repos:
  - id: pubtool
    repo: example-owner/pubtool-app
    workflow: security.yml
    branch: main
    schedule_read_at: "13:45"
PUBYAML
    # A secret that must never come out anywhere
    export NTFY_TOPIC="SECRET_TOPIC_VALUE_xyz"
    export GH_TOKEN="ghs_SECRETTOKENVALUE"
    mkdir -p "$BASE/root"

    # cmd_457: the settings file and the ledger script are throwaway ones (the real settings may hold the flag on;
    # the real ledger and the real queue are never touched). The flag is off unless a test turns it on.
    export SHOGUN_SCHEDULE_WATCH_SETTINGS="$BASE/settings.yaml"
    printf 'features:\n  schedule_red_ledger: off\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    export SHOGUN_SCHEDULE_WATCH_LORD_REPORTS="$BASE/fake-lord-reports"
    export FAKE_LR_LOG="$BASE/lr.log"
    export FAKE_LR_BODIES="$BASE/lr_bodies.txt"
    cat > "$SHOGUN_SCHEDULE_WATCH_LORD_REPORTS" <<'FAKELR'
#!/usr/bin/env bash
# A fake scripts/lord_reports.sh: logs the arguments, saves the body (stdin) between marks; fails when FAKE_LR_FAIL=1.
printf '%s\n' "$*" >> "$FAKE_LR_LOG"
{ echo "---BODY---"; cat; } >> "$FAKE_LR_BODIES"
[ "${FAKE_LR_FAIL:-0}" = "1" ] && exit 1
exit 0
FAKELR

    cat > "$BASE/projects.yaml" <<'YAML'
projects:
  - id: demo
    factory: true
    remote: "https://github.com/example-owner/demo-app.git"
    default_branch: main
  - id: other
    status: active
YAML
}

teardown() {
    cd "$REPO" && [ -n "${BASE:-}" ] && [ -d "$BASE" ] && rm -r "${BASE:?}"
    true
}

scenario() { python3 "$FIXTURES/make-data.py" "$FAKE_GHF_DATA" "$@"; }
ntfy_count() { if [ -f "$FAKE_NTFY_LOG" ]; then wc -l < "$FAKE_NTFY_LOG"; else echo 0; fi; }
LOG() { echo "$SHOGUN_SCHEDULE_WATCH_ROOT/logs/schedule-watch.log"; }
STATE() { echo "$SHOGUN_SCHEDULE_WATCH_ROOT/.work/schedule-watch/state.json"; }

# set_workflow_file '<yaml text>': the text becomes the workflow file the fake contents API serves for demo.
set_workflow_file() {
    WF_TEXT="$1" python3 - "$FAKE_GHF_DATA" <<'PY'
import base64, json, os, sys
path = sys.argv[1]
data = json.load(open(path))
key = "repos/example-owner/demo-app/contents/.github/workflows/security.yml"
data["demo"][key] = {"type": "file", "encoding": "base64",
                     "content": base64.encodebytes(os.environ["WF_TEXT"].encode()).decode()}
json.dump(data, open(path, "w"))
PY
}

# set_contents_answer '<json>': the contents API answers with this JSON (or, with {"__fail__": ...}, fails).
set_contents_answer() {
    ANSWER="$1" python3 - "$FAKE_GHF_DATA" <<'PY'
import json, os, sys
path = sys.argv[1]
data = json.load(open(path))
key = "repos/example-owner/demo-app/contents/.github/workflows/security.yml"
data["demo"][key] = json.loads(os.environ["ANSWER"])
json.dump(data, open(path, "w"))
PY
}

add_second_product() {
    cat > "$BASE/projects.yaml" <<'YAML'
projects:
  - id: demo
    factory: true
    remote: "https://github.com/example-owner/demo-app.git"
  - id: second
    factory: true
    remote: "https://github.com/example-owner/second-app.git"
  - id: other
    status: active
YAML
}

@test "green: silent, exit 0, one log line, no state" {
    scenario demo green
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    grep -q "demo green" "$(LOG)"
    [ ! -e "$(STATE)" ] || [ "$(grep -c '"demo"' "$(STATE)")" -eq 0 ]
}

@test "red: one ntfy with the product, the conclusion and the run URL; exit 1" {
    scenario demo red:failure
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "RED" "$FAKE_NTFY_LOG"
    grep -q "demo" "$FAKE_NTFY_LOG"
    grep -q "failure" "$FAKE_NTFY_LOG"
    grep -q "https://github.com/example-owner/demo-app/actions/runs/203" "$FAKE_NTFY_LOG"
}

@test "red: cancelled, timed_out, startup_failure and action_required are red too" {
    for conclusion in cancelled timed_out startup_failure action_required; do
        rm -f "$FAKE_NTFY_LOG" "$(STATE)"
        scenario demo "red:$conclusion"
        run "$TOOL"
        [ "$status" -eq 1 ]
        [ "$(ntfy_count)" -eq 1 ]
        grep -q "$conclusion" "$FAKE_NTFY_LOG"
    done
}

@test "no run: the newest run is older than 26 hours" {
    scenario demo old
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "NO RUN" "$FAKE_NTFY_LOG"
    grep -q "40 hours" "$FAKE_NTFY_LOG"
}

@test "no run: --max-age-hours moves the limit" {
    scenario demo old
    run "$TOOL" --max-age-hours 48
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
}

@test "no run: no schedule run has ever happened" {
    scenario demo none
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "NO RUN" "$FAKE_NTFY_LOG"
    grep -q "no schedule run has happened" "$FAKE_NTFY_LOG"
}

@test "no run: the workflow is disabled for inactivity" {
    scenario demo disabled
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "NO RUN" "$FAKE_NTFY_LOG"
    grep -q "disabled_inactivity" "$FAKE_NTFY_LOG"
}

@test "no run: a run that has not finished for 10 hours is stuck" {
    scenario demo stuck
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "NO RUN" "$FAKE_NTFY_LOG"
    grep -q "not finished" "$FAKE_NTFY_LOG"
}

@test "pending: a young run under way and no completed one is silent, exit 0" {
    scenario demo pending
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    grep -q "demo pending" "$(LOG)"
}

@test "unreadable: the end of the page (runs exist, the page is empty)" {
    scenario demo pageend
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "page is empty" "$FAKE_NTFY_LOG"
}

@test "unreadable: no workflow (HTTP 404)" {
    scenario demo wf404
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "HTTP 404" "$FAKE_NTFY_LOG"
}

@test "unreadable: a missing field, a missing conclusion, a bad time" {
    for scene in nofield noconclusion badtime; do
        rm -f "$FAKE_NTFY_LOG" "$(STATE)"
        scenario demo "$scene"
        run "$TOOL"
        [ "$status" -eq 1 ]
        [ "$(ntfy_count)" -eq 1 ]
        grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    done
}

@test "unreadable: the registry cannot be read" {
    printf 'projects: [unclosed\n' > "$BASE/projects.yaml"
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "registry cannot be read" "$FAKE_NTFY_LOG"
}

@test "unreadable: a product without a github remote" {
    printf 'projects:\n  - id: demo\n    factory: true\n    remote: "git@example.com:x/y.git"\n' > "$BASE/projects.yaml"
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
}

@test "repeat: the same red on the same day is told once" {
    scenario demo red:failure
    run "$TOOL"
    [ "$status" -eq 1 ]
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    [[ "$output" == *"told today already"* ]]
}

@test "repeat: the same red the next day is told again as day 2" {
    scenario demo red:failure
    run "$TOOL"
    [ "$(ntfy_count)" -eq 1 ]
    [ "$(grep -c "day " "$FAKE_NTFY_LOG")" -eq 0 ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 2 ]
    tail -1 "$FAKE_NTFY_LOG" | grep -q "(day 2)"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    tail -1 "$FAKE_NTFY_LOG" | grep -q "(day 3)"
}

@test "repeat: a different red run is told at once on the same day" {
    scenario demo red:failure
    run "$TOOL"
    [ "$(ntfy_count)" -eq 1 ]
    python3 - "$FAKE_GHF_DATA" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
key = "repos/example-owner/demo-app/actions/workflows/security.yml/runs"
data["demo"][key]["workflow_runs"][0]["id"] = 299
data["demo"][key]["workflow_runs"][0]["html_url"] = "https://github.com/example-owner/demo-app/actions/runs/299"
json.dump(data, open(path, "w"))
PY
    run "$TOOL"
    [ "$(ntfy_count)" -eq 2 ]
    tail -1 "$FAKE_NTFY_LOG" | grep -q "runs/299"
    [ "$(tail -1 "$FAKE_NTFY_LOG" | grep -c "(day ")" -eq 0 ]
}

@test "repeat: a green run forgets the red, so the next red is fresh" {
    scenario demo red:failure
    run "$TOOL"
    [ "$(ntfy_count)" -eq 1 ]
    scenario demo green
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-06T13:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    run ! grep -q '"key"' "$(STATE)"
    scenario demo red:failure
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-06T14:00:00Z" run "$TOOL"
    [ "$(ntfy_count)" -eq 2 ]
    [ "$(tail -1 "$FAKE_NTFY_LOG" | grep -c "(day ")" -eq 0 ]
}

@test "ntfy failure: exit 3, the state is not updated, the next run tells again" {
    scenario demo red:failure
    FAKE_NTFY_FAIL=1 run "$TOOL"
    [ "$status" -eq 3 ]
    [ ! -e "$(STATE)" ] || [ "$(grep -c '"demo"' "$(STATE)")" -eq 0 ]
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 2 ]
}

@test "dry-run: prints what would be sent, sends nothing, keeps no state" {
    scenario demo red:failure
    run "$TOOL" --dry-run
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 0 ]
    [[ "$output" == *"DRY-RUN would send: [RED] demo"* ]]
    [ ! -e "$(STATE)" ]
    run "$TOOL"
    [ "$(ntfy_count)" -eq 1 ]
}

@test "--project reads only that product" {
    add_second_product
    scenario demo green
    scenario second red:failure
    run "$TOOL" --project demo
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    run ! grep -q '"second"' "$FAKE_GHF_LOG"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "second" "$FAKE_NTFY_LOG"
}

@test "a product that is not factory:true is not read" {
    scenario demo green
    run "$TOOL"
    run ! grep -q '"other"' "$FAKE_GHF_LOG"
    run "$TOOL" --project other
    [ "$status" -eq 2 ]
}

@test "one unreadable product does not hide the others" {
    add_second_product
    scenario demo wf404
    scenario second red:failure
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 2 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "RED" "$FAKE_NTFY_LOG"
}

@test "usage: a wrong option, a bad workflow name and a bad age end with 2" {
    run "$TOOL" --nonsense
    [ "$status" -eq 2 ]
    run "$TOOL" --workflow '../x'
    [ "$status" -eq 2 ]
    run "$TOOL" --max-age-hours 0
    [ "$status" -eq 2 ]
}

@test "a schedule_workflow of the registry changes the workflow that is read" {
    printf 'projects:\n  - id: demo\n    factory: true\n    remote: "https://github.com/example-owner/demo-app.git"\n    schedule_workflow: nightly.yml\n' > "$BASE/projects.yaml"
    scenario demo green
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "workflows/nightly.yml" "$FAKE_GHF_LOG"
    grep -q "HTTP 404" "$FAKE_NTFY_LOG"
}

@test "only GET requests are made (the fake refuses anything else)" {
    scenario demo red:failure
    run "$TOOL"
    [ -s "$FAKE_GHF_LOG" ]
    run python3 - "$FAKE_GHF_LOG" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    a = json.loads(line)
    assert a[1:4] == ["api", "--method", "GET"], a
PY
    [ "$status" -eq 0 ]
}

@test "secrets: no topic, token or failed-request text in output, log, state or message" {
    scenario demo runsfail
    run "$TOOL"
    [ "$status" -eq 1 ]
    all="$output$(cat "$(LOG)" "$FAKE_NTFY_LOG" "$(STATE)")"
    [[ "$all" != *SECRET_TOPIC_VALUE_xyz* ]]
    [[ "$all" != *ghs_SECRETTOKENVALUE* ]]
    [[ "$all" != *ghs_FAKETOKEN0123456789* ]]
    grep -q "HTTP 502" "$FAKE_NTFY_LOG"
}

@test "the state and the log are in git-ignored places of the real tree" {
    run git -C "$REPO" check-ignore -q .work/schedule-watch/state.json
    [ "$status" -eq 0 ]
    run git -C "$REPO" check-ignore -q logs/schedule-watch.log
    [ "$status" -eq 0 ]
}

# --- the workflow file has no schedule: skipped (log only), never a NO RUN -------------------------------------

@test "skipped: no schedule in the workflow file is silent, exit 0, one log line, no runs request" {
    scenario demo none
    set_workflow_file $'name: security\non:\n  push:\n  pull_request:\njobs: {}\n'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    [[ "$output" == *"demo: no schedule in security.yml on main; skipped"* ]]
    grep -q "demo: no schedule in security.yml on main; skipped" "$(LOG)"
    run ! grep -q '/runs' "$FAKE_GHF_LOG"
}

@test "skipped: the file is read on the default branch of the product, with a GET" {
    scenario demo none
    set_workflow_file $'on: push\n'
    run "$TOOL"
    [ "$status" -eq 0 ]
    grep -q 'contents/.github/workflows/security.yml?ref=main' "$FAKE_GHF_LOG"
}

@test "skipped: the shapes of on without a schedule (string, list, map, quoted key, dispatch only)" {
    scenario demo none
    for text in $'on: push\n' $'on: [push, pull_request]\n' $'on:\n  - push\n  - workflow_dispatch\n' \
                $'"on":\n  push:\n' $'on:\n  workflow_dispatch:\n' $'on:\n  push:\n    branches: [main]\n  pull_request:\n'; do
        rm -f "$FAKE_NTFY_LOG"
        set_workflow_file "$text"
        run "$TOOL"
        [ "$status" -eq 0 ]
        [ "$(ntfy_count)" -eq 0 ]
        [[ "$output" == *"; skipped"* ]]
    done
}

@test "schedule in the file but no run is still NO RUN (string, list, map, quoted key)" {
    scenario demo none
    for text in $'on: schedule\n' $'on: [push, schedule]\n' $'on:\n  - schedule\n' \
                $'"on":\n  schedule:\n    - cron: "0 0 * * *"\n' $'on:\n  push:\n  schedule:\n    - cron: "0 0 * * *"\n'; do
        rm -f "$FAKE_NTFY_LOG" "$(STATE)"
        set_workflow_file "$text"
        run "$TOOL"
        [ "$status" -eq 1 ]
        [ "$(ntfy_count)" -eq 1 ]
        grep -q "NO RUN" "$FAKE_NTFY_LOG"
        grep -q "no schedule run has happened" "$FAKE_NTFY_LOG"
    done
}

@test "skipped: --dry-run says skipped and sends nothing" {
    scenario demo none
    set_workflow_file $'on: push\n'
    run "$TOOL" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"demo: no schedule in security.yml on main; skipped"* ]]
    [ "$(ntfy_count)" -eq 0 ]
    [ ! -e "$(STATE)" ]
}

@test "skipped: it forgets an earlier NO RUN, so a schedule that comes back is told afresh" {
    scenario demo none
    run "$TOOL"
    [ "$(ntfy_count)" -eq 1 ]
    set_workflow_file $'on: push\n'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 1 ]
    run ! grep -q '"key"' "$(STATE)"
    set_workflow_file $'on:\n  schedule:\n    - cron: "0 0 * * *"\n'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 2 ]
}

@test "a schedule in the file and a green run is green as before" {
    scenario demo green
    run "$TOOL"
    [ "$status" -eq 0 ]
    grep -q "demo green" "$(LOG)"
    grep -q '/runs' "$FAKE_GHF_LOG"
}

@test "unreadable: the workflow file cannot be read (HTTP 404) is told, not skipped" {
    scenario demo none
    set_contents_answer '{"__fail__": "gh: Not Found (HTTP 404)"}'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "HTTP 404" "$FAKE_NTFY_LOG"
    run ! grep -q 'skipped' "$(LOG)"
}

@test "unreadable: the contents answer is not a file, not base64, or not UTF-8" {
    scenario demo none
    for answer in '[{"name": "x"}]' '{"type": "dir"}' '{"type": "file", "encoding": "none", "content": ""}' \
                  '{"type": "file", "encoding": "base64", "content": "!!!not base64!!!"}' \
                  '{"type": "file", "encoding": "base64", "content": "/w=="}' \
                  '{"type": "file", "encoding": "base64"}'; do
        rm -f "$FAKE_NTFY_LOG" "$(STATE)"
        set_contents_answer "$answer"
        run "$TOOL"
        [ "$status" -eq 1 ]
        [ "$(ntfy_count)" -eq 1 ]
        grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    done
}

@test "unreadable: a workflow file that is broken YAML is told, not skipped" {
    scenario demo none
    set_workflow_file $'on: [push\njobs: {a: }}\n'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "not readable YAML" "$FAKE_NTFY_LOG"
}

@test "unreadable: an on of an unknown form, no on, a doubled on, or a file that is not a mapping" {
    scenario demo none
    for text in $'on:\njobs: {}\n' $'on: 5\n' $'on: [push, {schedule: x}]\n' $'name: security\njobs: {}\n' \
                $'on: push\n"on": push\n' $'- on\n- push\n' $'just a string\n' ''; do
        rm -f "$FAKE_NTFY_LOG" "$(STATE)"
        set_workflow_file "$text"
        run "$TOOL"
        [ "$status" -eq 1 ]
        [ "$(ntfy_count)" -eq 1 ]
        grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    done
}

@test "a disabled workflow is told even when its file has no schedule (the state is read first)" {
    scenario demo disabled
    set_workflow_file $'on: push\n'
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "NO RUN" "$FAKE_NTFY_LOG"
    grep -q "disabled_inactivity" "$FAKE_NTFY_LOG"
}

# --- schedule_expected of the registry: a product that is to have a schedule is told when it has none ----------

# set_expected '<line>': the registry holds demo with this extra line (empty: no mark at all).
set_expected() {
    {
        printf 'projects:\n  - id: demo\n    factory: true\n    remote: "https://github.com/example-owner/demo-app.git"\n    default_branch: main\n'
        [ -n "$1" ] && printf '    %s\n' "$1"
        true
    } > "$BASE/projects.yaml"
}

@test "expected true + no schedule in the file: NO SCHEDULE is told once, exit 1, no runs request" {
    scenario demo none
    set_workflow_file $'on:\n  push:\n  pull_request:\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "\[NO SCHEDULE\] demo daily run" "$FAKE_NTFY_LOG"
    grep -q "schedule_expected" "$FAKE_NTFY_LOG"
    grep -q "https://github.com/example-owner/demo-app/blob/main/.github/workflows/security.yml" "$FAKE_NTFY_LOG"
    run ! grep -q '/runs' "$FAKE_GHF_LOG"
}

@test "expected true + no schedule: the same condition is told once per day, as day N later" {
    scenario demo none
    set_workflow_file $'on: push\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    [ "$(ntfy_count)" -eq 1 ]
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    [ "$(ntfy_count)" -eq 2 ]
    tail -1 "$FAKE_NTFY_LOG" | grep -q "(day 2)"
}

@test "expected true + no schedule: --dry-run prints the message and sends nothing" {
    scenario demo none
    set_workflow_file $'on: push\n'
    set_expected 'schedule_expected: true'
    run "$TOOL" --dry-run
    [ "$status" -eq 1 ]
    [[ "$output" == *"DRY-RUN would send: [NO SCHEDULE] demo daily run"* ]]
    [ "$(ntfy_count)" -eq 0 ]
    [ ! -e "$(STATE)" ]
}

@test "expected true + a schedule in the file: the runs are read as before (green is silent, no run is NO RUN)" {
    scenario demo green
    set_expected 'schedule_expected: true'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    grep -q '/runs' "$FAKE_GHF_LOG"
    scenario demo none
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "NO RUN" "$FAKE_NTFY_LOG"
}

@test "expected true: a schedule that comes back clears the NO SCHEDULE state" {
    scenario demo green
    set_workflow_file $'on: push\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    [ "$(ntfy_count)" -eq 1 ]
    set_workflow_file $'on:\n  schedule:\n    - cron: "0 0 * * *"\n'
    run "$TOOL"
    [ "$status" -eq 0 ]
    run ! grep -q '"key"' "$(STATE)"
}

@test "expected false + no schedule: skipped as before, silent, exit 0" {
    scenario demo none
    set_workflow_file $'on: push\n'
    set_expected 'schedule_expected: false'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    [[ "$output" == *"demo: no schedule in security.yml on main; skipped"* ]]
}

@test "expected false + a schedule in the file: the runs are read as before" {
    scenario demo green
    set_expected 'schedule_expected: false'
    run "$TOOL"
    [ "$status" -eq 0 ]
    grep -q '/runs' "$FAKE_GHF_LOG"
}

@test "no mark + no schedule: skipped as before (absent is read as false)" {
    scenario demo none
    set_workflow_file $'on: push\n'
    set_expected ''
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    [[ "$output" == *"; skipped"* ]]
}

@test "no mark + a schedule in the file: the runs are read as before" {
    scenario demo green
    set_expected ''
    run "$TOOL"
    [ "$status" -eq 0 ]
    grep -q '/runs' "$FAKE_GHF_LOG"
}

@test "a broken mark (string, number, empty, list) is told as UNREADABLE, with a schedule or without" {
    for mark in 'schedule_expected: "true"' 'schedule_expected: yes_please' 'schedule_expected: 1' \
                'schedule_expected:' 'schedule_expected: [true]'; do
        for text in $'on: push\n' $'on:\n  schedule:\n    - cron: "0 0 * * *"\n'; do
            rm -f "$FAKE_NTFY_LOG" "$(STATE)"
            scenario demo green
            set_workflow_file "$text"
            set_expected "$mark"
            run "$TOOL"
            [ "$status" -eq 1 ]
            [ "$(ntfy_count)" -eq 1 ]
            grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
            grep -q "schedule_expected of the registry is not true or false" "$FAKE_NTFY_LOG"
        done
    done
}

@test "a broken mark makes no request to GitHub at all" {
    scenario demo green
    set_expected 'schedule_expected: maybe'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ ! -s "$FAKE_GHF_LOG" ]
}

# The real scripts/ntfy.sh has no execute bit, so the reader must run the ntfy script through bash.
@test "ntfy without the execute bit: sent through bash, the mark is left, exit 1" {
    scenario demo red:failure
    printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$1" >> "$FAKE_NTFY_LOG"' > "$BASE/plain-ntfy"
    chmod 644 "$BASE/plain-ntfy"
    [ ! -x "$BASE/plain-ntfy" ]
    SHOGUN_SCHEDULE_WATCH_NTFY="$BASE/plain-ntfy" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "RED" "$FAKE_NTFY_LOG"
    grep -q "demo" "$FAKE_NTFY_LOG"
    grep -q " sent: " "$(LOG)"
}

@test "ntfy that ends non-zero without the execute bit: exit 3, no traceback, state not updated" {
    scenario demo red:failure
    printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$1" >> "$FAKE_NTFY_LOG"' 'exit 7' > "$BASE/failing-ntfy"
    chmod 644 "$BASE/failing-ntfy"
    SHOGUN_SCHEDULE_WATCH_NTFY="$BASE/failing-ntfy" run --separate-stderr "$TOOL"
    [ "$status" -eq 3 ]
    [ "$(ntfy_count)" -eq 1 ]
    [[ "$stderr" != *Traceback* ]]
    [ ! -e "$(STATE)" ] || [ "$(grep -c '"demo"' "$(STATE)")" -eq 0 ]
    grep -q "ntfy FAILED" "$(LOG)"
}

@test "ntfy path that does not exist: exit 3, no traceback, state not updated" {
    scenario demo red:failure
    SHOGUN_SCHEDULE_WATCH_NTFY="$BASE/no-such-ntfy" run --separate-stderr "$TOOL"
    [ "$status" -eq 3 ]
    [ "$(ntfy_count)" -eq 0 ]
    [[ "$stderr" != *Traceback* ]]
    [ ! -e "$(STATE)" ] || [ "$(grep -c '"demo"' "$(STATE)")" -eq 0 ]
    grep -q "ntfy FAILED" "$(LOG)"
}

@test "ntfy that cannot be started (a directory): exit 3, no traceback" {
    scenario demo red:failure
    mkdir "$BASE/dir-ntfy"
    SHOGUN_SCHEDULE_WATCH_NTFY="$BASE/dir-ntfy" run --separate-stderr "$TOOL"
    [ "$status" -eq 3 ]
    [[ "$stderr" != *Traceback* ]]
    grep -q "ntfy FAILED" "$(LOG)"
}

# ---- schedule_read_at: the reading time of the registry against the cron of the workflow ----

CRON_1223=$'on:\n  schedule:\n    - cron: "23 3 * * *"\n'   # 03:23 UTC = 12:23 JST

@test "read_at 13:30 against cron 12:23 JST: consistent, the runs are read, exit 0" {
    scenario demo green
    set_workflow_file "$CRON_1223"
    set_expected 'schedule_read_at: "13:30"'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    grep -q '/runs' "$FAKE_GHF_LOG"
}

@test "read_at exactly cron + 60 minutes (13:23) is consistent" {
    scenario demo green
    set_workflow_file "$CRON_1223"
    set_expected 'schedule_read_at: "13:23"'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
}

@test "read_at one minute before cron + 60 (13:22): UNREADABLE is told, naming both times, no runs request" {
    scenario demo green
    set_workflow_file "$CRON_1223"
    set_expected 'schedule_read_at: "13:22"'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "schedule_read_at 13:22 is earlier than the cron 12:23 JST plus 60 minutes" "$FAKE_NTFY_LOG"
    run ! grep -q '/runs' "$FAKE_GHF_LOG"
}

@test "read_at 07:30 against cron 12:23 JST (the morning reading before the run): UNREADABLE" {
    scenario demo green
    set_workflow_file "$CRON_1223"
    set_expected 'schedule_read_at: "07:30"'
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
}

@test "no read_at: the cron is not compared (the default time is the time-keeper's), runs are read as before" {
    scenario demo green
    set_workflow_file "$CRON_1223"
    set_expected ''
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    grep -q '/runs' "$FAKE_GHF_LOG"
}

@test "two crons: the later one decides" {
    scenario demo green
    set_workflow_file $'on:\n  schedule:\n    - cron: "23 3 * * *"\n    - cron: "0 9 * * *"\n'   # 12:23 and 18:00 JST
    set_expected 'schedule_read_at: "13:30"'
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "plus 60 minutes" "$FAKE_NTFY_LOG"
    grep -q "18:00 JST" "$FAKE_NTFY_LOG"
}

@test "a cron that is not one fixed time of day cannot be checked: UNREADABLE (closed side)" {
    for cron in '*/15 * * * *' '0 3,15 * * *' '0 * * * *' '30 3-5 * * *'; do
        rm -f "$FAKE_NTFY_LOG" "$(STATE)"
        scenario demo green
        set_workflow_file $'on:\n  schedule:\n    - cron: "'"$cron"$'"\n'
        set_expected 'schedule_read_at: "13:30"'
        run "$TOOL"
        [ "$status" -eq 1 ]
        grep -q "not one fixed time of day" "$FAKE_NTFY_LOG"
    done
}

@test "a cron near the end of the JST day leaves no valid read_at the same day: UNREADABLE" {
    scenario demo green
    set_workflow_file $'on:\n  schedule:\n    - cron: "30 14 * * *"\n'   # 23:30 JST
    set_expected 'schedule_read_at: "23:59"'
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "plus 60 minutes" "$FAKE_NTFY_LOG"
}

@test "a broken read_at (unquoted, number, word, 25:00, 7:30, empty) is told as UNREADABLE with no GitHub request" {
    for mark in 'schedule_read_at: 13:30' 'schedule_read_at: 810' 'schedule_read_at: noon' \
                'schedule_read_at: "25:00"' 'schedule_read_at: "7:30"' 'schedule_read_at:' 'schedule_read_at: ["13:30"]'; do
        rm -f "$FAKE_NTFY_LOG" "$(STATE)" "$FAKE_GHF_LOG"
        scenario demo green
        set_workflow_file "$CRON_1223"
        set_expected "$mark"
        run "$TOOL"
        [ "$status" -eq 1 ]
        [ "$(ntfy_count)" -eq 1 ]
        grep -q "schedule_read_at of the registry is not a quoted HH:MM" "$FAKE_NTFY_LOG"
        [ ! -s "$FAKE_GHF_LOG" ]
    done
}

@test "read_at set and the file has no schedule: skipped as before (nothing to compare)" {
    scenario demo none
    set_workflow_file $'on: push\n'
    set_expected 'schedule_read_at: "13:30"'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    [[ "$output" == *"; skipped"* ]]
}

@test "--times: one line per factory product, the time or a dash; no request, no log, no state" {
    cat > "$BASE/projects.yaml" <<'YAML'
projects:
  - id: demo
    factory: true
    remote: "https://github.com/example-owner/demo-app.git"
    schedule_read_at: "13:30"
  - id: second
    factory: true
    remote: "https://github.com/example-owner/second-app.git"
  - id: third
    factory: true
    remote: "https://github.com/example-owner/third-app.git"
    schedule_read_at: 13:30
  - id: other
    status: active
YAML
    run "$TOOL" --times
    [ "$status" -eq 0 ]
    [ "$output" = $'demo 13:30\nsecond -\nthird -' ]
    [ ! -e "$FAKE_GHF_LOG" ]
    [ ! -e "$(LOG)" ]
    [ ! -e "$(STATE)" ]
}

@test "--times --project: only that product; a registry that cannot be read ends with 4" {
    set_expected 'schedule_read_at: "13:30"'
    run "$TOOL" --times --project demo
    [ "$status" -eq 0 ]
    [ "$output" = "demo 13:30" ]
    printf 'not: [valid\n' > "$BASE/projects.yaml"
    run --separate-stderr "$TOOL" --times
    [ "$status" -eq 4 ]
    [ -z "$output" ]
}

# --- cmd_457: the red ledger (features.schedule_red_ledger) ---------------------------------------------------------
# The ledger script is a fake (setup) except in the last tests, which use the real scripts/lord_reports.sh on a
# throwaway ledger file under $BASE, to prove the body passes the form check of that script.

ledger_on() { printf 'features:\n  schedule_red_ledger: on\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"; }
lr_count() { if [ -f "$FAKE_LR_LOG" ]; then wc -l < "$FAKE_LR_LOG"; else echo 0; fi; }
MARKS() { echo "$SHOGUN_SCHEDULE_WATCH_ROOT/logs/schedule_daily/red_ledger_sent"; }

@test "ledger on, red: ONE append (cmd_457, result) with the run time in JST and the URL; ntfy in plain Japanese with both" {
    ledger_on
    scenario demo red:failure
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 1 ]
    [ "$(cat "$FAKE_LR_LOG")" = "append --cmd=cmd_457 --kind=result" ]
    # the run is 9 hours before 2026-12-06T12:00Z = 03:00Z = 12:00 JST
    grep -q "demo の main の毎日の検査が赤です" "$FAKE_LR_BODIES"
    grep -q "結果 失敗" "$FAKE_LR_BODIES"
    grep -q "2026-12-06 12:00 日本時間" "$FAKE_LR_BODIES"
    grep -q "https://github.com/example-owner/demo-app/actions/runs/203" "$FAKE_LR_BODIES"
    grep -q "なし(エージェント側が直しの契約を立てます)" "$FAKE_LR_BODIES"
    ! grep -q "陣" "$FAKE_LR_BODIES" "$FAKE_NTFY_LOG" || false
    [ "$(grep -v '^---BODY---$' "$FAKE_LR_BODIES" | wc -l)" -eq 3 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "【赤】" "$FAKE_NTFY_LOG"
    grep -q "2026-12-06 12:00 日本時間" "$FAKE_NTFY_LOG"
    grep -q "https://github.com/example-owner/demo-app/actions/runs/203" "$FAKE_NTFY_LOG"
    ! grep -q "RED" "$FAKE_NTFY_LOG" || false
    [ -s "$(MARKS)" ]
}

@test "ledger on: the same red a second time and on the next days is not put again (the ntfy repeats as day N)" {
    ledger_on
    scenario demo red:failure
    run "$TOOL"
    run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    [ "$(ntfy_count)" -eq 3 ]
    tail -1 "$FAKE_NTFY_LOG" | grep -q "(3 日目)"
    [ "$(lr_count)" -eq 1 ]
}

@test "ledger on: a different red run (a new run id) is put as a new entry" {
    ledger_on
    scenario demo red:failure
    run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    python3 - "$FAKE_GHF_DATA" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
key = "repos/example-owner/demo-app/actions/workflows/security.yml/runs"
data["demo"][key]["workflow_runs"].insert(0, {"id": 204, "event": "schedule", "status": "completed", "conclusion": "failure",
    "created_at": "2026-12-06T10:00:00Z", "html_url": "https://github.com/example-owner/demo-app/actions/runs/204"})
data["demo"][key]["total_count"] += 1
json.dump(data, open(path, "w"))
PY
    run "$TOOL"
    [ "$(lr_count)" -eq 2 ]
    grep -q "actions/runs/204" "$FAKE_LR_BODIES"
}

@test "ledger on, green and pending: nothing is put" {
    ledger_on
    scenario demo green
    run "$TOOL"
    [ "$status" -eq 0 ]
    scenario demo pending
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(lr_count)" -eq 0 ]
    [ ! -e "$(MARKS)" ]
}

@test "ledger on, ntfy fails: the entry is made once, the next try (ntfy ok) tells again without a second entry" {
    ledger_on
    scenario demo red:failure
    FAKE_NTFY_FAIL=1 run "$TOOL"
    [ "$status" -eq 3 ]
    [ "$(lr_count)" -eq 1 ]
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 2 ]
    [ "$(lr_count)" -eq 1 ]
}

@test "ledger on, the ledger fails: ntfy and exit status are as they would be (1), nothing is marked, the next reading tries again" {
    ledger_on
    scenario demo red:failure
    FAKE_LR_FAIL=1 run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "【赤】" "$FAKE_NTFY_LOG"
    [ ! -s "$(MARKS)" ] || ! grep -q "red:203" "$(MARKS)"
    grep -q "ledger append FAILED" "$(LOG)"
    [ "$(grep -c '"demo"' "$(STATE)")" -ge 1 ]
    # the ledger and ntfy mend: the same day, the ntfy is kept quiet but the ledger now takes the entry
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    [ "$(lr_count)" -eq 2 ]
    [ "$(grep -c "red:203" "$(MARKS)")" -eq 1 ]
}

@test "ledger on, the ledger script is missing: the same (exit 1, ntfy sent, no exception)" {
    ledger_on
    scenario demo red:failure
    SHOGUN_SCHEDULE_WATCH_LORD_REPORTS="$BASE/does-not-exist" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "ledger append FAILED" "$(LOG)"
    [[ "$output" != *Traceback* ]]
}

@test "ledger off: nothing is put, the ntfy text is the old English one" {
    scenario demo red:failure
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 0 ]
    [ ! -e "$(MARKS)" ]
    grep -q "^\[RED\] demo daily run: the daily run ended failure https://" "$FAKE_NTFY_LOG"
}

@test "ledger flag: a missing settings file, a missing key and any other value are all off" {
    scenario demo red:failure
    rm -f "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    run "$TOOL"
    [ "$(lr_count)" -eq 0 ]
    printf 'features:\n  other: on\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    printf 'features:\n  schedule_red_ledger: maybe\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 0 ]
    grep -q "RED" "$FAKE_NTFY_LOG"
    ! grep -q "【赤】" "$FAKE_NTFY_LOG" || false
}

@test "ledger on, a red read late (the camp was stopped when it happened): the entry carries the RUN's time, not the reading time" {
    ledger_on
    scenario demo red:failure
    # read 3 days after the run (2026-12-06 12:00 JST); the run is still the latest completed one
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-09T14:47:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 1 ]
    grep -q "2026-12-06 12:00 日本時間" "$FAKE_LR_BODIES"
    ! grep -q "2026-12-09" "$FAKE_LR_BODIES" || false
    ! grep -q "2026-12-09" "$FAKE_NTFY_LOG" || false
    grep -q "2026-12-06 12:00 日本時間" "$FAKE_NTFY_LOG"
}

@test "ledger on, NO RUN: the time is the last run's; with no run at all the line says so; a NO RUN going on for 3 days is ONE entry" {
    ledger_on
    scenario demo old
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 1 ]
    # 40 hours before 12:00Z on 12-06 = 20:00Z on 12-04 = 05:00 JST on 12-05
    grep -q "毎日の検査が 40 時間走っていません(最後の実行は 2026-12-05 05:00 日本時間)" "$FAKE_LR_BODIES"
    run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    # the ntfy still repeats as day N (it is not changed)
    [ "$(ntfy_count)" -eq 3 ]
    tail -1 "$FAKE_NTFY_LOG" | grep -q "(3 日目)"
    # another state (no run at all) is another entry
    scenario demo none
    run "$TOOL"
    [ "$(lr_count)" -eq 2 ]
    grep -q "まだ 1 度も走っていません" "$FAKE_LR_BODIES"
}

# add a successful scheduled run <id> created at <time> to the runs of demo
add_run() {
    python3 - "$FAKE_GHF_DATA" "$1" "$2" <<'PY'
import json, sys
path, rid, created = sys.argv[1], int(sys.argv[2]), sys.argv[3]
data = json.load(open(path))
key = "repos/example-owner/demo-app/actions/workflows/security.yml/runs"
data["demo"][key]["workflow_runs"].insert(0, {"id": rid, "event": "schedule", "status": "completed", "conclusion": "success",
    "created_at": created, "html_url": "https://github.com/example-owner/demo-app/actions/runs/%d" % rid})
data["demo"][key]["total_count"] += 1
json.dump(data, open(path, "w"))
PY
}

@test "ledger on, NO RUN after a NEW run (a new last-run id) is one more entry, and then it going on is not" {
    ledger_on
    scenario demo old
    run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    grep -q "norun:303@2026-12-06" "$(MARKS)"
    # run 304 appears (and the product is read green), then no run again for more than 26 hours
    add_run 304 "2026-12-08T06:00:00Z"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(lr_count)" -eq 1 ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-10T12:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 2 ]
    grep -q "actions/runs/304" "$FAKE_LR_BODIES"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-11T12:00:00Z" run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-12T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 2 ]
}

@test "ledger on, NO RUN: a new last-run id on a later reading is one more entry even with no green read between" {
    ledger_on
    scenario demo old
    run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    add_run 304 "2026-12-07T06:00:00Z"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-09T12:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 2 ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-10T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 2 ]
}

@test "ledger on, NO RUN, then green, then the same NO RUN again: one more entry (the product mended and fell)" {
    ledger_on
    scenario demo old
    run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    # a green read forgets the state; the same old run read as NO RUN again is a new state (the product mended and fell)
    scenario demo green
    run "$TOOL"
    [ "$status" -eq 0 ]
    scenario demo old
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 2 ]
}

@test "ledger on, NO SCHEDULE: one entry" {
    ledger_on
    scenario demo none
    set_workflow_file $'on:\n  push:\n  pull_request:\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 1 ]
    grep -q "毎日の実行の設定が無くなっています" "$FAKE_LR_BODIES"
    grep -q "【定期の設定なし】" "$FAKE_NTFY_LOG"
}

@test "ledger on, NO SCHEDULE going on for 3 days is ONE entry (the ntfy repeats as day N)" {
    ledger_on
    scenario demo none
    set_workflow_file $'on:\n  push:\n  pull_request:\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 1 ]
    [ "$(ntfy_count)" -eq 3 ]
    tail -1 "$FAKE_NTFY_LOG" | grep -q "(3 日目)"
    grep -q "noschedule:expected@2026-12-06" "$(MARKS)"
}

@test "ledger on, NO SCHEDULE, the schedule comes back (green), then vanishes again: one more entry" {
    ledger_on
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    # the schedule is back: the default workflow of the scenario has one, and a green run
    scenario demo green
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-06T13:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(lr_count)" -eq 1 ]
    # it vanishes again
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-09T12:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 2 ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-10T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 2 ]
    grep -q "noschedule:expected@2026-12-06" "$(MARKS)"
    grep -q "noschedule:expected@2026-12-09" "$(MARKS)"
}

@test "ledger on, NO SCHEDULE, the schedule comes back but the run is pending, then vanishes again: one more entry" {
    ledger_on
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    scenario demo pending
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-06T13:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 2 ]
}

@test "ledger on, NO SCHEDULE with an unreadable reading between is still ONE entry" {
    ledger_on
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    scenario demo wf404
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
}

@test "ledger on, red: one entry per run id as before (the same red for 3 days is one, a red of a new run is one more)" {
    ledger_on
    scenario demo red:failure
    run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    grep -q "demo red:203" "$(MARKS)"
}

@test "ledger off: a NO RUN and a NO SCHEDULE for 3 days put nothing and keep no ledger state" {
    scenario demo old
    run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL"
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    set_expected 'schedule_expected: true'
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-09T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 0 ]
    [ ! -e "$(MARKS)" ]
    [ "$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1])).get("ledger",{})))' "$(STATE)")" -eq 0 ]
    grep -q "^\[NO RUN\]\|^\[NO SCHEDULE\]" "$FAKE_NTFY_LOG"
}

@test "ledger on, --dry-run changes no ledger state (a later real run still puts the entry)" {
    ledger_on
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    set_expected 'schedule_expected: true'
    run "$TOOL" --dry-run
    [ ! -e "$(STATE)" ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL"
    [ "$(lr_count)" -eq 1 ]
    grep -q "noschedule:expected@2026-12-07" "$(MARKS)"
}

@test "ledger on, UNREADABLE is not put into the ledger and its ntfy stays English" {
    ledger_on
    scenario demo wf404
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 0 ]
    grep -q "^\[UNREADABLE\] demo daily run" "$FAKE_NTFY_LOG"
}

@test "ledger on, --dry-run: prints what it would put, writes no entry and no mark" {
    ledger_on
    scenario demo red:failure
    run "$TOOL" --dry-run
    [ "$status" -eq 1 ]
    [[ "$output" == *"DRY-RUN would put into the ledger"* ]]
    [[ "$output" == *"2026-12-06 12:00 日本時間"* ]]
    [ "$(lr_count)" -eq 0 ]
    [ ! -e "$(MARKS)" ]
    [ "$(ntfy_count)" -eq 0 ]
}

# with the REAL lord_reports.sh on a throwaway ledger: the body passes its form check (3 lines, 400 characters, plain words)
real_ledger() {
    export SHOGUN_SCHEDULE_WATCH_LORD_REPORTS="$REPO/scripts/lord_reports.sh"
    export LORD_REPORTS_FILE="$BASE/queue/lord_reports.yaml"
    mkdir -p "$BASE/queue"
    git -C "$REPO" check-ignore -q "$LORD_REPORTS_FILE"
}
entries_in_ledger() { grep -c '^- id: lr_' "$LORD_REPORTS_FILE" 2>/dev/null || echo 0; }

@test "real lord_reports.sh: a red, a NO RUN of each kind and a NO SCHEDULE all pass the form check and are written" {
    ledger_on
    real_ledger
    scenario demo red:failure
    run "$TOOL"
    [ "$(entries_in_ledger)" -eq 1 ]
    scenario demo old
    run "$TOOL"
    scenario demo none
    run "$TOOL"
    scenario demo stuck
    run "$TOOL"
    scenario demo disabled
    run "$TOOL"
    set_workflow_file $'on:\n  push:\n'
    scenario demo none
    set_workflow_file $'on:\n  push:\n'
    set_expected 'schedule_expected: true'
    run "$TOOL"
    ! grep -q "ledger append FAILED" "$(LOG)" || false
    [ "$(entries_in_ledger)" -eq 6 ]
    grep -q "cmd: cmd_457" "$LORD_REPORTS_FILE"
    grep -q "kind: result" "$LORD_REPORTS_FILE"
    grep -q "2026-12-06 12:00 日本時間" "$LORD_REPORTS_FILE"
}

# ---------------------------------------------------------------------------------------------------------------
# cmd_457 (subtask_457h): the public road - a repository that is not a factory product, read with no credential.
# Flag features.schedule_public_watch (default off). The ledger stays under features.schedule_red_ledger.
# ---------------------------------------------------------------------------------------------------------------

public_on() { printf 'features:\n  schedule_public_watch: on\n  schedule_red_ledger: off\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"; }
public_and_ledger_on() { printf 'features:\n  schedule_public_watch: on\n  schedule_red_ledger: on\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"; }
curl_count() { if [ -f "$FAKE_CURL_LOG" ]; then wc -l < "$FAKE_CURL_LOG"; else echo 0; fi; }
ghf_pubtool_calls() { if [ -f "$FAKE_GHF_LOG" ]; then grep -c 'pubtool' "$FAKE_GHF_LOG" || true; else echo 0; fi; }

set_public_workflow_file() {
    WF_TEXT="$1" python3 - "$FAKE_GHF_DATA" <<'PY'
import base64, json, os, sys
path = sys.argv[1]
data = json.load(open(path))
key = "repos/example-owner/pubtool-app/contents/.github/workflows/security.yml"
data["pubtool"][key] = {"type": "file", "encoding": "base64",
                        "content": base64.encodebytes(os.environ["WF_TEXT"].encode()).decode()}
json.dump(data, open(path, "w"))
PY
}

@test "public road, flag key missing (the default settings): nothing is read, nothing listed, even with a list and a red repo" {
    scenario demo green
    scenario pubtool red:failure
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(curl_count)" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    [ "$(ghf_pubtool_calls)" -eq 0 ]
    run "$TOOL" --times
    [ "$status" -eq 0 ]
    [ "$output" = "demo -" ]
    run "$TOOL" --project pubtool
    [ "$status" -eq 2 ]
    [ "$(curl_count)" -eq 0 ]
}

@test "public road, a settings file with no features block, a missing settings file and other values are all off" {
    scenario demo green
    scenario pubtool red:failure
    printf 'other: 1\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    run "$TOOL"; [ "$status" -eq 0 ]
    printf 'features:\n  schedule_public_watch: off\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    run "$TOOL"; [ "$status" -eq 0 ]
    printf 'features:\n  schedule_public_watch: enforce\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    run "$TOOL"; [ "$status" -eq 0 ]
    printf 'features:\n  schedule_public_watch:\n' > "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    run "$TOOL"; [ "$status" -eq 0 ]
    rm "$SHOGUN_SCHEDULE_WATCH_SETTINGS"
    run "$TOOL"; [ "$status" -eq 0 ]
    [ "$(curl_count)" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
}

@test "public road, flag off: a broken list file is not even opened (no problem is told)" {
    scenario demo green
    printf 'not: [valid' > "$SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
}

@test "public road, flag on, green: silent, exit 0, 3 requests to the public API only, none through gh-factory" {
    public_on
    scenario pubtool green
    run "$TOOL" --project pubtool
    [ "$status" -eq 0 ]
    [ "$(ntfy_count)" -eq 0 ]
    [ "$(curl_count)" -eq 3 ]
    [ "$(ghf_pubtool_calls)" -eq 0 ]
    grep -q "pubtool green" "$(LOG)"
    python3 - "$FAKE_CURL_LOG" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    url = json.loads(line)["args"][-1]
    assert url.startswith("https://api.github.com/repos/example-owner/pubtool-app/"), url
PY
    grep -q 'actions/workflows/security.yml/runs?event=schedule&per_page=30&branch=main' "$FAKE_CURL_LOG"
}

@test "public road, no credential: curl -q first, no auth/netrc/config option, no Authorization header, no token in the environment" {
    public_on
    scenario pubtool green
    run "$TOOL" --project pubtool
    [ "$status" -eq 0 ]
    python3 - "$FAKE_CURL_LOG" <<'PY'
import json, re, sys
lines = [json.loads(l) for l in open(sys.argv[1])]
assert lines
for item in lines:
    args = item["args"]
    assert args[0] == "-q", args
    assert item["env_has_token"] is False
    text = " ".join(args).lower()
    for bad in ("authorization", "bearer", "token", "ghs_", "--netrc", "--user", "--config", "--oauth2-bearer"):
        assert bad not in text, (bad, args)
    for flag in ("-n", "-u", "-K", "-L", "--location"):
        assert flag not in args, (flag, args)
PY
    ! grep -q "ghs_SECRETTOKENVALUE" "$FAKE_CURL_LOG" "$(LOG)" || false
}

@test "public road, red: ONE ntfy with the repo, the conclusion and the run URL; exit 1; flag on for the ledger NOT set -> no ledger entry" {
    public_on
    scenario pubtool red:failure
    run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "RED" "$FAKE_NTFY_LOG"
    grep -q "pubtool" "$FAKE_NTFY_LOG"
    grep -q "failure" "$FAKE_NTFY_LOG"
    grep -q "https://github.com/example-owner/pubtool-app/actions/runs/203" "$FAKE_NTFY_LOG"
    [ "$(lr_count)" -eq 0 ]
}

@test "public road, red with the ledger flag on: ONE ledger entry with the run time in JST and the URL; the ntfy is in plain Japanese" {
    public_and_ledger_on
    scenario pubtool red:failure
    run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 1 ]
    [ "$(cat "$FAKE_LR_LOG")" = "append --cmd=cmd_457 --kind=result" ]
    grep -q "pubtool の main の毎日の検査が赤です" "$FAKE_LR_BODIES"
    grep -q "2026-12-06 12:00 日本時間" "$FAKE_LR_BODIES"
    grep -q "https://github.com/example-owner/pubtool-app/actions/runs/203" "$FAKE_LR_BODIES"
    [ "$(grep -v '^---BODY---$' "$FAKE_LR_BODIES" | wc -l)" -eq 3 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "【赤】" "$FAKE_NTFY_LOG"
    grep -q "2026-12-06 12:00 日本時間" "$FAKE_NTFY_LOG"
}

@test "public road, the same red a second time and on the next days is NOT put again; a red of a new run id is one more" {
    public_and_ledger_on
    scenario pubtool red:failure
    run "$TOOL" --project pubtool
    run "$TOOL" --project pubtool
    [ "$(lr_count)" -eq 1 ]
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-07T12:00:00Z" run "$TOOL" --project pubtool
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T12:00:00Z" run "$TOOL" --project pubtool
    [ "$(lr_count)" -eq 1 ]
    [ "$(ntfy_count)" -eq 3 ]
    tail -1 "$FAKE_NTFY_LOG" | grep -q "(3 日目)"
    # a new red run (another id): set the data again with a different id
    python3 - "$FAKE_GHF_DATA" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
key = "repos/example-owner/pubtool-app/actions/workflows/security.yml/runs"
data["pubtool"][key]["workflow_runs"][0]["id"] = 299
data["pubtool"][key]["workflow_runs"][0]["html_url"] = "https://github.com/example-owner/pubtool-app/actions/runs/299"
json.dump(data, open(path, "w"))
PY
    SHOGUN_SCHEDULE_WATCH_NOW="2026-12-08T13:00:00Z" run "$TOOL" --project pubtool
    [ "$(lr_count)" -eq 2 ]
}

@test "public road, green after a red forgets it: the next red is a fresh one (one more entry)" {
    public_and_ledger_on
    scenario pubtool red:failure
    run "$TOOL" --project pubtool
    [ "$(lr_count)" -eq 1 ]
    scenario pubtool green
    run "$TOOL" --project pubtool
    [ "$status" -eq 0 ]
    [ "$(lr_count)" -eq 1 ]
    scenario pubtool red:failure
    run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    [ "$(lr_count)" -eq 1 ]
}

@test "public road, a repository with no run for 40 hours is NO RUN: told once, one ledger entry" {
    public_and_ledger_on
    scenario pubtool old
    run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    [ "$(lr_count)" -eq 1 ]
    grep -q "pubtool の毎日の検査が" "$FAKE_LR_BODIES"
    run "$TOOL" --project pubtool
    [ "$(lr_count)" -eq 1 ]
}

@test "public road, a workflow file with no schedule is NO SCHEDULE (the list expects one): one ledger entry" {
    public_and_ledger_on
    scenario pubtool green
    set_public_workflow_file $'name: x\non:\n  push:\njobs: {}\n'
    run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "NO SCHEDULE\|定期の設定なし" "$FAKE_NTFY_LOG"
    [ "$(lr_count)" -eq 1 ]
}

@test "public road, unreadable is never green: HTTP 403 (the limit), HTTP 404 (no workflow), a curl failure, a bad body - told, not in the ledger" {
    public_and_ledger_on
    scenario pubtool green
    FAKE_CURL_STATUS=403 run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "HTTP 403" "$FAKE_NTFY_LOG"
    rm -f "$FAKE_NTFY_LOG" "$(STATE)"
    FAKE_CURL_STATUS=429 run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "HTTP 429" "$FAKE_NTFY_LOG"
    rm -f "$FAKE_NTFY_LOG" "$(STATE)"
    FAKE_CURL_EXIT=28 run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    rm -f "$FAKE_NTFY_LOG" "$(STATE)"
    scenario pubtool wf404
    run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "HTTP 404" "$FAKE_NTFY_LOG"
    rm -f "$FAKE_NTFY_LOG" "$(STATE)"
    scenario pubtool runsfail
    run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "HTTP 502" "$FAKE_NTFY_LOG"
    ! grep -q "ghs_FAKETOKEN" "$FAKE_NTFY_LOG" "$(LOG)" || false
    [ "$(lr_count)" -eq 0 ]
}

@test "public road, the answer of a request that is not JSON is unreadable" {
    public_on
    scenario pubtool green
    cat > "$BASE/curl-html" <<'SH'
#!/usr/bin/env bash
printf '<html>oops</html>\n200'
SH
    chmod +x "$BASE/curl-html"
    SHOGUN_SCHEDULE_WATCH_CURL="$BASE/curl-html" run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "answer is not JSON" "$FAKE_NTFY_LOG"
}

@test "public road, a missing curl is unreadable, not green and not an exception" {
    public_on
    scenario pubtool green
    SHOGUN_SCHEDULE_WATCH_CURL="$BASE/no-such-curl" run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "curl cannot be run" "$FAKE_NTFY_LOG"
}

@test "public road, a whole run reads the factory product through gh-factory and the public repo through curl, each its own way" {
    public_and_ledger_on
    scenario demo red:failure
    scenario pubtool red:failure
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 2 ]
    [ "$(lr_count)" -eq 2 ]
    [ "$(curl_count)" -eq 3 ]
    grep -q "demo" "$FAKE_GHF_LOG"
    [ "$(ghf_pubtool_calls)" -eq 0 ]
    ! grep -q "demo-app" "$FAKE_CURL_LOG" || false
}

@test "public road, the factory product behaves as before with the flag on (a green stays silent, only the public one is red)" {
    public_on
    scenario demo green
    scenario pubtool red:failure
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "pubtool" "$FAKE_NTFY_LOG"
    ! grep -q "demo" "$FAKE_NTFY_LOG" || false
}

@test "public road, an id that is also a factory product is ignored (the product wins, nothing goes by curl for it)" {
    public_on
    cat > "$SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST" <<'YAML'
repos:
  - id: demo
    repo: example-owner/other-app
    workflow: security.yml
    branch: main
YAML
    scenario demo green
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(curl_count)" -eq 0 ]
    run "$TOOL" --times
    [ "$output" = "demo -" ]
}

@test "public road, --times lists the public repo with its reading time (and a repo without one as -)" {
    public_on
    run "$TOOL" --times
    [ "$status" -eq 0 ]
    [ "$output" = $'demo -\npubtool 13:45' ]
    cat > "$SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST" <<'YAML'
repos:
  - id: pubtool
    repo: example-owner/pubtool-app
    workflow: security.yml
    branch: main
YAML
    run "$TOOL" --times
    [ "$output" = $'demo -\npubtool -' ]
    [ "$(curl_count)" -eq 0 ]
}

@test "public road, --project of an unknown id is still a usage error (2) with the flag on" {
    public_on
    run "$TOOL" --project nothing
    [ "$status" -eq 2 ]
}

@test "public road, schedule_read_at earlier than the cron + 60 minutes is told as unreadable (the same check as a product)" {
    public_on
    scenario pubtool green
    sed -i 's/13:45/07:00/' "$SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST"
    run "$TOOL" --project pubtool
    [ "$status" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "schedule_read_at" "$FAKE_NTFY_LOG"
}

@test "public road, a list that cannot be read is told (unreadable) and the factory product is still read" {
    public_on
    scenario demo green
    rm "$SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "UNREADABLE" "$FAKE_NTFY_LOG"
    grep -q "public road" "$FAKE_NTFY_LOG"
    grep -q "demo green" "$(LOG)"
    [ "$(curl_count)" -eq 0 ]
}

@test "public road, a bad entry (a repo with a space, a workflow with a slash, a missing id) is told and the good one is still read" {
    public_on
    cat > "$SHOGUN_SCHEDULE_WATCH_PUBLIC_LIST" <<'YAML'
repos:
  - id: bad1
    repo: "example-owner/has space"
    workflow: security.yml
    branch: main
  - id: bad2
    repo: example-owner/x
    workflow: ../security.yml
    branch: main
  - repo: example-owner/noid
    workflow: security.yml
    branch: main
  - id: pubtool
    repo: example-owner/pubtool-app
    workflow: security.yml
    branch: main
YAML
    scenario pubtool green
    run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "bad1" "$FAKE_NTFY_LOG"
    grep -q "bad2" "$FAKE_NTFY_LOG"
    grep -q "no valid id" "$FAKE_NTFY_LOG"
    grep -q "pubtool green" "$(LOG)"
    [ "$(curl_count)" -eq 3 ]
    ! grep -q "has%20space\|has space" "$FAKE_CURL_LOG" || false
}

@test "public road, --dry-run: prints, writes no state and no ledger entry, still reads (GET only)" {
    public_and_ledger_on
    scenario pubtool red:failure
    run "$TOOL" --dry-run --project pubtool
    [ "$status" -eq 1 ]
    [ "$(ntfy_count)" -eq 0 ]
    [ "$(lr_count)" -eq 0 ]
    [ ! -e "$(STATE)" ]
    echo "$output" | grep -q "DRY-RUN"
}

@test "public road, the message and the log never carry the token or the ntfy topic" {
    public_and_ledger_on
    scenario pubtool red:failure
    run "$TOOL" --project pubtool
    ! grep -rq "ghs_SECRETTOKENVALUE\|SECRET_TOPIC_VALUE_xyz" "$BASE/root" "$FAKE_NTFY_LOG" "$FAKE_LR_BODIES" "$FAKE_CURL_LOG" || false
    ! echo "$output" | grep -q "ghs_SECRETTOKENVALUE\|SECRET_TOPIC_VALUE_xyz" || false
}
