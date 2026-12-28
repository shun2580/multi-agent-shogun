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
    */contents/.github/workflows/ci.yml\?*) kind=workflow ;;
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
    workflow_file "$1" "$REPO/templates/factory-product/repo/.github/workflows/ci.yml"
}
workflow_file() {  # workflow_file <product> <file>: what GitHub answers for ci.yml
    printf '{"encoding":"base64","content":"%s"}' "$(base64 -w0 < "$2")" > "$BASE/data/$1/workflow"
}
workflow_run() {  # workflow_run <run block> [product]: a ci.yml with one job whose one step runs that block
    {
        printf 'on: [push, pull_request]\njobs:\n  test:\n    steps:\n      - name: count\n        run: |\n'
        printf '%s\n' "$1" | sed 's/^/          /'
    } > "$BASE/ci.yml"
    workflow_file "${2:-app}" "$BASE/ci.yml"
}
compare_of() {  # compare_of <run block>: the word of the compare line of app, from a dry-run
    workflow_run "$1"
    "$TOOL" --dry-run | sed -n 's/^test-duty-watch: app compare \([a-z]*\).*/\1/p'
}
ledger_body() {  # ledger_body <index>
    python3 -c 'import sys,yaml; print(yaml.safe_load(open(sys.argv[1]))["reports"][int(sys.argv[2])]["body"].strip())' "$LORD_REPORTS_FILE" "$1"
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
    [ "$(wc -l < "$BASE/calls" | tr -d ' ')" = "6" ]
    [ "$(grep -c '/logs' "$BASE/calls")" = "1" ]
    grep -q 'app compare ok 本数の比べは在り$' "$BASE/logs/test_duty_watch/watch.log"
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
    ! grep -q '/logs' "$BASE/calls" || false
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
    # every notice ends with 急ぎではありません; the missing-thing messages all say がありません
    ! grep -q 'がありません' "$BASE/notices" || false
    ! grep -q '入っていません' "$BASE/notices" || false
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
    ! grep -qi 'authorization' "$BASE/curls" || false
    ! grep -q '^tool ' "$BASE/calls" || false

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
    [ "$(wc -l < "$BASE/calls" | tr -d ' ')" = "12" ]   # 6 a run: no call for the missing line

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

NOTE_LINE='app compare note 本数の検査はあります。本数の比べは無し(前より減っても落ちません)'

@test "compare: no --base is a note: on every line, told once, not counted as a gap" {
    workflow_run 'bash scripts/ci/check-test-count.sh'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [[ "$output" == *"$NOTE_LINE"* ]]
    [ "$(open_gaps)" = "app:compare" ]
    [ "$(entries)" = "1" ]
    [ "$(notices)" = "1" ]
    mapfile -t body < <(ledger_body 0)
    [ "${#body[@]}" = "3" ]
    [[ "${body[0]}" == "app: 本数の比べは無し。"* ]]
    [ "${body[1]}" = "頼むこと: なし" ]
    [[ "${body[2]}" == "急ぎではありません。"* ]]
    ! grep -q '気になる所' "$LORD_REPORTS_FILE" || false

    run "$TOOL"
    [ "$status" -eq 0 ]
    [[ "$output" == *"$NOTE_LINE"* ]]
    [ "$(grep -c 'app compare note' "$BASE/logs/test_duty_watch/watch.log")" = "2" ]
    [ "$(entries)" = "1" ]
    [ "$(notices)" = "1" ]
}

@test "compare: when the comparison appears the note is dropped; when it is lost again it is told again" {
    workflow_run 'bash scripts/ci/check-test-count.sh'
    run "$TOOL"
    workflow_run 'bash scripts/ci/check-test-count.sh --base="$BASE_SHA"'
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "" ]
    [ "$(entries)" = "1" ]
    workflow_run 'bash scripts/ci/check-test-count.sh'
    run "$TOOL"
    [ "$(entries)" = "2" ]
    [ "$(notices)" = "2" ]
}

@test "compare: a note and a gap of one run go into one entry and one notice" {
    registry app b
    healthy b
    workflow_run 'bash scripts/ci/check-test-count.sh'
    echo "lint ok" > "$BASE/data/b/log"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "app:compare b:count" ]
    [ "$(entries)" = "1" ]
    [ "$(notices)" = "1" ]
    mapfile -t body < <(ledger_body 0)
    [ "${#body[@]}" = "3" ]
    [[ "${body[0]}" == "テストの確かめで、気になる所が 1 件あります。b: "*"別に、app: 本数の比べは無し。" ]]
    [[ "${body[1]}" == "頼むこと: なし"* ]]
}

@test "compare: many products and gaps stay within the 400 characters" {
    ids=(product-with-a-long-name-1 product-with-a-long-name-2 product-with-a-long-name-3 product-with-a-long-name-4 product-with-a-long-name-5 product-with-a-long-name-6)
    registry "${ids[@]}"
    for id in "${ids[@]}"; do
        healthy "$id"
        workflow_run 'bash scripts/ci/check-test-count.sh' "$id"
        echo "lint ok" > "$BASE/data/$id/log"
    done
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    grep -q '製品も同じです' "$BASE/notices"
    python3 -c 'import sys,yaml; b=yaml.safe_load(open(sys.argv[1]))["reports"][0]["body"]; assert len(b.strip()) <= 400, len(b)' "$LORD_REPORTS_FILE"
}

@test "compare: a --base written only in a comment is not there" {
    [ "$(compare_of '# bash scripts/ci/check-test-count.sh --base="$BASE_SHA"
bash scripts/ci/check-test-count.sh   # later: --base="$BASE_SHA"')" = "note" ]
    [ "$(compare_of 'bash scripts/ci/check-test-count.sh --base=')" = "note" ]
}

@test "compare: the forms that are read as present" {
    [ "$(compare_of 'bash scripts/ci/check-test-count.sh --base="$BASE_SHA"')" = "ok" ]
    [ "$(compare_of 'bash scripts/ci/check-test-count.sh \
  --base="${{ github.event.pull_request.base.sha }}"')" = "ok" ]
    [ "$(compare_of 'script=scripts/ci/check-test-count.sh
if [ -n "$BASE_SHA" ]; then
  script=scripts/ci/check-test-count.base.sh
fi
bash "${script}" --base="$BASE_SHA"')" = "ok" ]
}

@test "compare: a form that is not known is unreadable, neither there nor absent" {
    call='bash scripts/ci/check-test-count.sh'
    for block in \
        "if [ -n \"\$B\" ]; then
  $call --base=\"\$B\"
else
  $call
fi" \
        "if [ -n \"\$B\" ]; then $call --base=\"\$B\"; fi" \
        "[ -n \"\$B\" ] && $call --base=\"\$B\"" \
        "$call --base=\"\$B\" || true" \
        "$call --base=\"\$B\" | tee log" \
        "$call \"\${ARGS[@]}\"" \
        "$call \$EXTRA" \
        "timeout 60 $call --base=\"\$B\"" \
        "set +e
$call --base=\"\$B\"" \
        "$call --base=\"\$B\"
$call" \
        "echo no call of check-test-count here"; do
        [ "$(compare_of "$block")" = "unreadable" ] || { echo "read as known: $block" >&2; return 1; }
    done
}

@test "compare: an if on the step, or the script named in env, is unreadable" {
    workflow_run 'bash scripts/ci/check-test-count.sh --base="$B"'
    sed -i 's/      - name: count/      - name: count\n        if: false/' "$BASE/ci.yml"
    workflow_file app "$BASE/ci.yml"
    run "$TOOL" --dry-run
    [[ "$output" == *"app compare unreadable 本数の比べは読めませんでした the job or step of the call has"* ]]

    printf 'jobs:\n  test:\n    env:\n      S: scripts/ci/check-test-count.sh\n    steps:\n      - run: bash "$S"\n' > "$BASE/ci.yml"
    workflow_file app "$BASE/ci.yml"
    run "$TOOL" --dry-run
    [[ "$output" == *"app compare unreadable"*"env"* ]]
}

@test "compare: ci.yml that is not there is unreadable, told as such, and keeps the note" {
    workflow_run 'bash scripts/ci/check-test-count.sh'
    run "$TOOL"
    rm -f "$BASE/data/app/workflow"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(open_gaps)" = "app:compare app:compare:unreadable" ]
    [ "$(entries)" = "2" ]
    [[ "$(ledger_body 1)" == *"本数の比べを読めませんでした"* ]]
    [[ "$(ledger_body 1)" != *"本数の比べは無し"* ]]
}

@test "compare: without a count script only the gap of the script is told, and ci.yml is not read" {
    workflow_run 'bash scripts/ci/check-test-count.sh'
    run "$TOOL"
    rm -f "$BASE/data/app/script" "$BASE/calls"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [[ "$output" == *"app compare none 本数の検査そのものがありません"* ]]
    [ "$(open_gaps)" = "app:script" ]
    ! grep -q 'workflows/ci.yml?' "$BASE/calls" || false
    [[ "$(ledger_body 1)" != *"本数の比べ"* ]]
}

@test "compare: a state file written before this check is read and nothing in it is told again" {
    mkdir -p "$BASE/logs/test_duty_watch"
    printf '{"gaps":{"app:script":{"since":"2026-12-25","product":"app","check":"script","ledger":true,"ntfy":true,"text":"x"}}}' > "$BASE/logs/test_duty_watch/state.json"
    script_is "old count script"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(open_gaps)" = "app:script" ]
    [ "$(entries)" = "0" ]
}

@test "a wrong argument is refused" {
    run "$TOOL" --force
    [ "$status" -eq 2 ]
}
