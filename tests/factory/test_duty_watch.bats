#!/usr/bin/env bats
# test_duty_watch.bats — tests for scripts/factory/test-duty-watch (did the CI of each product really run its tests?)
#
# GitHub, curl and ntfy are fakes under the git-ignored .work/ directory. The ledger script is the real one, writing to
# a ledger of the test, so that the form of the notices is checked too. Nothing is sent and nothing is contacted.
#
# Run: bats tests/factory/test_duty_watch.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/test-duty-watch"
    mkdir -p "$REPO/.work/test_duty"
    BASE="$(mktemp -d "$REPO/.work/test_duty/t.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }
    mkdir -p "$BASE/config" "$BASE/queue/inbox" "$BASE/data"

    export TEST_DUTY_ROOT="$BASE"
    export TEST_DUTY_GH="$BASE/gh"
    export TEST_DUTY_CURL="$BASE/curl"
    export TEST_DUTY_NTFY="$BASE/ntfy"
    export TEST_DUTY_LORD_REPORTS="$REPO/scripts/lord_reports.sh"
    export TEST_DUTY_TEMPLATE="$BASE/template.sh"
    export LORD_REPORTS_FILE="$BASE/queue/lord_reports.yaml"
    unset SHOGUN_FACTORY_REGISTRY TEST_DUTY_PUBLIC_LIST SHOGUN_MAIN_FLOW_EVIDENCE
    export FAKE_DATA="$BASE/data" FAKE_BASE="$BASE"

    printf 'features:\n  test_duty_watch: on\n' > "$BASE/config/settings.yaml"
    printf 'new count script\n' > "$BASE/template.sh"
    printf 'repos: []\n' > "$BASE/config/schedule_public_watch.yaml"
    registry app

    # fake gh-factory: <project> api [--allow-escape-sequences] --method GET <path>; the answer is the file
    # data/<project>/<kind>; data/<project>/<kind>.fail holds a stderr text and makes the call fail
    cat > "$BASE/gh" <<'EOF'
#!/usr/bin/env bash
project="$1"; shift
echo "$project $*" >> "$FAKE_BASE/calls"
[ "$1" = api ] || exit 9
shift
escape=""
[ "$1" = --allow-escape-sequences ] && { escape=1; shift; }
[ "$1 $2" = "--method GET" ] || exit 9
path="$3"
case "$path" in
    */rules/branches/*) kind=rules ;;
    */actions/workflows/*/runs\?*) kind=runs ;;
    */actions/runs/*/jobs\?*) kind=jobs ;;
    */actions/jobs/*/logs) kind=log; [ -n "$escape" ] || { echo "escape sequences" >&2; exit 1; } ;;
    */contents/scripts/ci/check-test-count.sh\?*) kind=script ;;
    */compare/*) kind=compare ;;
    *) exit 9 ;;
esac
file="$FAKE_DATA/$project/$kind"
if [ -f "$file.fail" ]; then cat "$file.fail" >&2; exit 1; fi
[ -f "$file" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
cat "$file"
EOF
    cat > "$BASE/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${*//$'\n'/ }" >> "$FAKE_BASE/curls"
[ -f "$FAKE_DATA/public.fail" ] && { printf '{}\n403'; exit 0; }
cat "$FAKE_DATA/public"
printf '\n200'
EOF
    cat > "$BASE/ntfy" <<'EOF'
#!/usr/bin/env bash
[ -f "$FAKE_BASE/ntfy_fail" ] && exit 1
printf '%s\n' "$1" >> "$FAKE_BASE/notices"
EOF
    chmod +x "$BASE/gh" "$BASE/curl"
    healthy app
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

registry() {  # registry <factory product id>...; `tool` is always a product that is not of the factory
    {
        echo "projects:"
        for id in "$@"; do
            printf '  - id: %s\n    factory: true\n    remote: "https://github.com/o/%s.git"\n    default_branch: main\n' "$id" "$id"
            printf '    main_flow_check: "none 2026-12-25 806c53ae"\n'
        done
        printf '  - id: tool\n    name: not a factory product\n'
    } > "$BASE/config/projects.yaml"
    {
        echo "products:"
        for id in "$@"; do
            printf '  %s: {value: none, read_at: 2026-12-25, commit: 806c53ae00000000000000000000000000000001, flow: f, watch: [], reason: r}\n' "$id"
        done
    } > "$BASE/config/main_flow_evidence.yaml"
}

flow_auto() {  # flow_auto <auto|manual>: the product app has a record with two watched files
    sed -i "s/main_flow_check: \"none/main_flow_check: \"$1/" "$BASE/config/projects.yaml"
    cat > "$BASE/config/main_flow_evidence.yaml" <<EOF
products:
  app:
    value: $1
    read_at: 2026-12-25
    commit: 806c53ae00000000000000000000000000000001
    flow: f
    watch: [tests/flow_test.go, README.md]
    tests: [TestFlow]
    breaks: [{change: c, test: TestFlow, line: l}]
    procedure: README.md, the mail arrives
EOF
    changed docs/other.md
}
changed() {  # changed <file>: what differs on main since the recorded commit
    printf '{"status":"ahead","files":[{"filename":"%s"}]}' "$1" > "$BASE/data/app/compare"
}

runs_json() {  # runs_json <conclusion>
    printf '{"total_count":1,"workflow_runs":[{"id":7,"status":"completed","conclusion":"%s","created_at":"2026-12-24T00:00:00Z","html_url":"https://github.com/o/a/actions/runs/7"}]}' "$1"
}
count_log() {  # count_log <product> <executed> <skipped>
    printf '2026-12-24T00:00:00.0000000Z check-test-count: head: %s executed (%s test cases, %s skipped) in 1 result file(s)\n' \
        "$2" "$(($2 + $3))" "$3" > "$BASE/data/$1/log"
}
script_is() { printf '{"encoding":"base64","content":"%s"}' "$(printf '%s\n' "$1" | base64)" > "$BASE/data/app/script"; }
healthy() {  # healthy <product>: every check holds
    mkdir -p "$BASE/data/$1"
    printf '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"ci"},{"context":"security"}]}}]' > "$BASE/data/$1/rules"
    runs_json success > "$BASE/data/$1/runs"
    printf '{"jobs":[{"id":11,"name":"test","steps":[{"name":"Check the number of executed tests"}]},{"id":12,"name":"ci","steps":[]}]}' > "$BASE/data/$1/jobs"
    count_log "$1" 5 0
    printf '{"encoding":"base64","content":"%s"}' "$(base64 < "$BASE/template.sh")" > "$BASE/data/$1/script"
}

entries() { if [ -f "$LORD_REPORTS_FILE" ]; then grep -c '^- id:' "$LORD_REPORTS_FILE"; else echo 0; fi; }
notices() { if [ -f "$BASE/notices" ]; then wc -l < "$BASE/notices" | tr -d ' '; else echo 0; fi; }
open_gaps() { python3 -c 'import json,sys; print(" ".join(sorted(json.load(open(sys.argv[1]))["gaps"])))' "$BASE/logs/test_duty_watch/state.json"; }

@test "all three hold: nothing is told, a few GETs and one log" {
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "0" ]
    [ "$(notices)" = "0" ]
    [ "$(open_gaps)" = "" ]
    [ "$(wc -l < "$BASE/calls" | tr -d ' ')" = "5" ]
    [ "$(grep -c '/logs' "$BASE/calls")" = "1" ]
}

@test "gap 1: the check ci is not required" {
    printf '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"security"}]}}]' > "$BASE/data/app/rules"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "app:required" ]
    [ "$(entries)" = "1" ]
    grep -q '必須の検査に ci が入っていません' "$LORD_REPORTS_FILE"
    grep -q '必須の検査に ci が入っていません' "$BASE/notices"
}

@test "gap 2: the run of main did not succeed (urgent; the log is not read)" {
    runs_json failure > "$BASE/data/app/runs"
    run "$TOOL"
    [ "$(open_gaps)" = "app:run" ]
    grep -q 'main の直近の ci が成功していません(結果 失敗)' "$BASE/notices"
    grep -q '急ぎです' "$BASE/notices"
    ! grep -q '/logs' "$BASE/calls"
}

@test "gap 2: main has never run the CI" {
    printf '{"total_count":0,"workflow_runs":[]}' > "$BASE/data/app/runs"
    run "$TOOL"
    [ "$(open_gaps)" = "app:run" ]
}

@test "gap 2: a successful run whose log has no count line, zero tests, or skipped tests" {
    echo "lint ok" > "$BASE/data/app/log"
    run "$TOOL"
    [ "$(open_gaps)" = "app:count" ]
    grep -q 'テストを実行した本数がありません' "$BASE/notices"

    count_log app 0 0
    run "$TOOL"
    grep -q '"text": "ci の記録で、実行したテストが 0 本です"' "$BASE/logs/test_duty_watch/state.json"

    count_log app 4 2
    run "$TOOL"
    grep -q '飛ばしたテストが 2 本あります' "$BASE/logs/test_duty_watch/state.json"
    [ "$(entries)" = "1" ]   # the same gap (the same check): told once
}

@test "gap 2: without the step name the jobs named test are read; the last line of a log is the one that counts" {
    printf '{"jobs":[{"id":11,"name":"test (8.3)","steps":[]},{"id":12,"name":"lint","steps":[]}]}' > "$BASE/data/app/jobs"
    printf 'check-test-count: head: 0 executed (0 test cases, 0 skipped) in 1 result file(s)\n\033[36mx\033[0m\ncheck-test-count: head: 9 executed (9 test cases, 0 skipped) in 2 result file(s)\n' > "$BASE/data/app/log"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "" ]
    [ "$(grep -c '/logs' "$BASE/calls")" = "1" ]
}

@test "gap 3: the count script differs from the template" {
    script_is "old count script"
    run "$TOOL"
    [ "$(open_gaps)" = "app:script" ]
    grep -q '今の雛形と違う中身です' "$BASE/notices"
}

@test "gap 3: the count script is not there" {
    rm -f "$BASE/data/app/script"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "app:script" ]
    grep -q '本数を数える検査がありません' "$BASE/notices"
}

@test "unreadable is told as unreadable, never as missing, and is not green" {
    echo "gh: Server Error (HTTP 502)" > "$BASE/data/app/rules.fail"
    echo "gh-factory: token failed (HTTP 404)" > "$BASE/data/app/script.fail"
    echo "gh: Not Found (HTTP 404)" > "$BASE/data/app/log.fail"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(open_gaps)" = "app:count:unreadable app:required:unreadable app:script:unreadable" ]
    [ "$(entries)" = "1" ]
    grep -q '読めませんでした' "$BASE/notices"
    ! grep -q 'ありません' "$BASE/notices"
    ! grep -q '入っていません' "$BASE/notices"
}

@test "unreadable keeps the gap that was known, and nothing is told twice after it can be read again" {
    script_is "old count script"
    run "$TOOL"
    echo "gh: Server Error (HTTP 502)" > "$BASE/data/app/script.fail"
    run "$TOOL"
    [ "$(open_gaps)" = "app:script app:script:unreadable" ]
    [ "$(entries)" = "2" ]
    rm -f "$BASE/data/app/script.fail"
    run "$TOOL"
    [ "$(open_gaps)" = "app:script" ]
    [ "$(entries)" = "2" ]
}

@test "a gap is told once; when it is mended it is dropped, and a new one is told again" {
    script_is "old count script"
    run "$TOOL"
    run "$TOOL"
    [ "$(entries)" = "1" ]
    [ "$(notices)" = "1" ]
    script_is "new count script"
    run "$TOOL"
    [ "$(open_gaps)" = "" ]
    [ "$(entries)" = "1" ]
    script_is "old count script"
    run "$TOOL"
    [ "$(entries)" = "2" ]
    [ "$(notices)" = "2" ]
}

@test "bundle: the gaps of several products go into one entry and one notice of at most 400 characters" {
    ids=(app b c d e f g h)
    registry "${ids[@]}"
    for id in "${ids[@]}"; do
        healthy "$id"
        echo "lint ok" > "$BASE/data/$id/log"
        rm -f "$BASE/data/$id/script"
    done
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    [ "$(notices)" = "1" ]
    grep -q '気になる所が 16 件' "$BASE/notices"
    grep -q 'ほか .* 件は記録にあります' "$BASE/notices"
    python3 -c 'import sys,yaml; b=yaml.safe_load(open(sys.argv[1]))["reports"][0]["body"]; assert len(b.strip()) <= 400, len(b)' "$LORD_REPORTS_FILE"
}

@test "a notice that fails is tried again; the ledger entry is not repeated" {
    script_is "old count script"
    touch "$BASE/ntfy_fail"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
    rm -f "$BASE/ntfy_fail"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    [ "$(notices)" = "1" ]
}

@test "flag off, or no flag: nothing is read or written" {
    script_is "old count script"
    for settings in 'features:\n  test_duty_watch: off\n' 'features:\n  other: on\n' 'other:\n  test_duty_watch: on\n'; do
        printf "$settings" > "$BASE/config/settings.yaml"
        run "$TOOL"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
    [ ! -e "$BASE/calls" ]
    [ ! -e "$BASE/logs" ]
    [ ! -e "$LORD_REPORTS_FILE" ]
}

@test "dry-run reads with the flag off and writes nothing" {
    printf 'features:\n' > "$BASE/config/settings.yaml"
    script_is "old count script"
    run "$TOOL" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"app script gap"* ]]
    [[ "$output" == *"dry-run, would tell by ledger"* ]]
    [ ! -e "$BASE/logs" ]
    [ ! -e "$LORD_REPORTS_FILE" ]
    [ "$(notices)" = "0" ]
}

@test "a repository that is not of the factory: only the CI run, with no credential" {
    printf 'repos:\n  - id: tool\n    repo: o/tool\n    workflow: audit.yml\n    branch: main\n' > "$BASE/config/schedule_public_watch.yaml"
    runs_json failure > "$BASE/data/public"
    GH_TOKEN=dummy run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "tool:run" ]
    [ "$(wc -l < "$BASE/curls" | tr -d ' ')" = "1" ]
    grep -q 'repos/o/tool/actions/workflows/ci.yml/runs?branch=main&event=push' "$BASE/curls"
    ! grep -qi 'authorization' "$BASE/curls"
    ! grep -q '^tool ' "$BASE/calls"

    touch "$BASE/data/public.fail"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(open_gaps)" = "tool:run tool:run:unreadable" ]
}

@test "an unreadable registry is told and drops nothing" {
    script_is "old count script"
    run "$TOOL"
    echo ": [" > "$BASE/config/projects.yaml"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(open_gaps)" = "(registry):registry:unreadable app:script" ]
    grep -q '製品の一覧を読めませんでした' "$BASE/notices"
}

@test "main flow: a product without the line or without the evidence is told once; nothing else is" {
    sed -i '/main_flow_check/d' "$BASE/config/projects.yaml"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "app:main_flow" ]   # nothing for `tool`, which is not a factory product
    grep -q '主な流れを何で確かめるかの欄がありません' "$BASE/notices"
    grep -q '主な流れを何で確かめるかが分からないままです' "$BASE/notices"
    run "$TOOL"
    [ "$(entries)" = "1" ]
    [ "$(notices)" = "1" ]
    [ "$(wc -l < "$BASE/calls" | tr -d ' ')" = "10" ]   # 5 a run: no call for the missing line

    registry app
    echo "products: {}" > "$BASE/config/main_flow_evidence.yaml"
    run "$TOOL"
    grep -q '"text": "主な流れを何で確かめるかの根拠がありません"' "$BASE/logs/test_duty_watch/state.json"
    registry app
    run "$TOOL"
    [ "$(open_gaps)" = "" ]
}

@test "main flow: a line that differs from the evidence, and an evidence file that cannot be read" {
    sed -i 's/"none 2026-12-25/"none 2026-12-24/' "$BASE/config/projects.yaml"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "app:main_flow" ]
    grep -q '食い違うか形が崩れています' "$BASE/notices"
    echo ": [" > "$BASE/config/main_flow_evidence.yaml"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(open_gaps)" = "app:main_flow app:main_flow:unreadable" ]
    grep -q '主な流れの根拠を読めませんでした' "$BASE/notices"
}

@test "main flow: a watched file that changed is told once, with one GET for the two files" {
    flow_auto auto
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "" ]
    [ "$(grep -c '/compare/' "$BASE/calls")" = "1" ]

    changed tests/flow_test.go
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "app:stale" ]
    grep -q '主な流れを通すテストの記録が古くなりました(読み直すまで、手で確かめる扱いです)' "$BASE/notices"
    run "$TOOL"
    [ "$(entries)" = "1" ]
    [ "$(notices)" = "1" ]

    changed docs/other.md
    run "$TOOL"
    [ "$(open_gaps)" = "" ]
}

@test "main flow: a manual record gets old too; a comparison that fails is unreadable and keeps what was known" {
    flow_auto manual
    changed README.md
    run "$TOOL"
    [ "$(open_gaps)" = "app:stale" ]
    grep -q '確かめ方の記録が古くなりました(読み直しが要ります)' "$BASE/notices"
    echo "gh: Server Error (HTTP 502)" > "$BASE/data/app/compare.fail"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(open_gaps)" = "app:stale app:stale:unreadable" ]
}

@test "a wrong argument is refused" {
    run "$TOOL" --force
    [ "$status" -eq 2 ]
}
