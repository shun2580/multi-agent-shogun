#!/usr/bin/env bats
# test_task_origin_count.bats — tests for scripts/task_origin_count.py (how many tasks of a cmd came from noticing)
# Run: bats tests/unit/test_task_origin_count.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/task_origin_count.py"
    export TASK_ORIGIN_ROOT="$BATS_TEST_TMPDIR/root"
    R="$TASK_ORIGIN_ROOT/queue"
    mkdir -p "$R/reports" "$R/inbox" "$R/archive" "$R/metrics"
}

report() { # seat task cmd [origin]
    { printf 'worker_id: %s\ntask_id: %s\nparent_cmd: %s\n' "$1" "$2" "$3"; [ -z "${4:-}" ] || printf 'origin: %s\n' "$4"; } \
        > "$R/reports/${1}_report_${2}.yaml"
}

@test "tasks are counted once from the reports, the outcomes and the inboxes; unmarked ones are said to be unmarked" {
    report ashigaru1 subtask_900a cmd_900 cmd
    report ashigaru2 subtask_900b cmd_900 noticed
    report ashigaru3 subtask_900c cmd_900 redo
    report ashigaru4 subtask_900d cmd_900
    printf 't\tcmd_900\tsubtask_900d\tashigaru4\nt\tcmd_900\tsubtask_900e\tashigaru4\nt\tcmd_900\tqc_900a\tgunshi\n' > "$R/outcomes.tsv"
    printf 'task_id: subtask_900f\ntask_id: subtask_9000a\n' > "$R/inbox/ashigaru5.yaml"
    printf 'task_id: subtask_900a\ntask_id: subtask_900g2\ntask_id: subtask_900g2_v2\n' > "$R/archive/inbox_ashigaru5_1.yaml"
    run python3 -I "$TOOL" cmd_900
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'cmd_900\t全=8\t気づきから=1\tcmd=1\tredo=1\t分けられない=5')" ]
}

@test "reports moved to the archive are read too, and a task in both places is counted once" {
    mkdir -p "$R/archive/reports"
    report ashigaru1 subtask_900a cmd_900 noticed
    report ashigaru2 subtask_900b cmd_900 cmd
    mv "$R/reports/ashigaru1_report_subtask_900a.yaml" "$R/archive/reports/"
    cp "$R/reports/ashigaru2_report_subtask_900b.yaml" "$R/archive/reports/"
    run python3 -I "$TOOL" cmd_900
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'cmd_900\t全=2\t気づきから=1\tcmd=1\tredo=0\t分けられない=0')" ]
}

@test "the table made by hand wins over the report and names no task of its own" {
    report ashigaru1 subtask_900a cmd_900 cmd
    report ashigaru2 subtask_900b cmd_900
    printf 'subtask_900a\tnoticed\nsubtask_900b\tnoticed\nsubtask_900z\tnoticed\n' > "$R/metrics/task_origin.tsv"
    run python3 -I "$TOOL" cmd_900
    [ "$output" = "$(printf 'cmd_900\t全=2\t気づきから=2\tcmd=0\tredo=0\t分けられない=0')" ]
}

@test "one line for each cmd asked, and nothing is written" {
    report ashigaru1 subtask_900a cmd_900 cmd
    before="$(find "$TASK_ORIGIN_ROOT" | sort)"
    run python3 -I "$TOOL" cmd_900 cmd_901
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[1]}" == "cmd_901"*"全=0"* ]]
    [ "$(find "$TASK_ORIGIN_ROOT" | sort)" = "$before" ]
}

@test "bad arguments end 2" {
    run python3 -I "$TOOL"
    [ "$status" -eq 2 ]
    run python3 -I "$TOOL" 900
    [ "$status" -eq 2 ]
}
