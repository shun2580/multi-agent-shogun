#!/usr/bin/env bats
# cmd_541: `done.sh task` says in one line when big things were left outside tmp/ of the seat's own place.

setup() {
    export DONE_ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$DONE_ROOT/queue/tasks" "$DONE_ROOT/.work/cmd900_ashigaru1"
    P="$DONE_ROOT/.work/cmd900_ashigaru1"
    DONE="$BATS_TEST_DIRNAME/../../scripts/done.sh"
}

task() {  # $1 = timestamp line (empty = none)
    { printf 'task:\n  task_id: subtask_900_A\n  parent_cmd: cmd_900\n  status: assigned\n'
      [ -z "$1" ] || printf '  timestamp: "%s"\n' "$1"; } >"$DONE_ROOT/queue/tasks/ashigaru1.yaml"
}
start() { task "$(date +%Y-%m-%dT%H:%M:%S)"; }
big() { mkdir -p "$(dirname "$1")"; head -c "$(( ${2:-4} * 1048576 ))" /dev/urandom >"$1"; }
run_done() { run bash "$DONE" task ashigaru1 subtask_900_A; }
closed() { [ "$status" -eq 0 ] && grep -q '^  status: done$' "$DONE_ROOT/queue/tasks/ashigaru1.yaml"; }
quiet() { closed && [[ "$output" != *注意* ]]; }

@test "more than 10MB made during the task: one line with the three largest names, and the task still closes" {
    start
    big "$P/a.bin" 6
    big "$P/x/b.bin" 5
    big "$P/c.bin" 3
    big "$P/d.bin" 1
    run_done
    closed
    [ "$(grep -c '注意' <<<"$output")" -eq 1 ]
    [[ "$output" == *"15.0MB 増えた"* ]]
    [[ "$output" == *"cmd900_ashigaru1/a.bin (6.0MB)・cmd900_ashigaru1/x/b.bin (5.0MB)・cmd900_ashigaru1/c.bin (3.0MB)"* ]]
    [[ "$output" != *d.bin* ]]
    [[ "$output" == *"tmp/ へ移せ"* ]]
    [ ! -e "$DONE_ROOT/queue/inbox/karo.yaml" ]
}

@test "10MB or less: nothing is said" {
    start
    big "$P/a.bin" 10
    run_done
    quiet
}

@test "what is under tmp/, _evidence/, tree/ of the place, or a git copy is not counted" {
    start
    big "$P/tmp/a.bin" 11
    big "$P/x/tmp/a.bin" 11
    big "$P/_evidence/a.bin" 11
    big "$P/tree/a.bin" 11
    big "$P/clone/a.bin" 11
    mkdir "$P/clone/.git"
    big "$P/bare.git/pack.bin" 11
    mkdir "$P/bare.git/objects" "$P/bare.git/refs"
    : >"$P/bare.git/HEAD"
    run_done
    quiet
}

@test "a second place of the seat for the same cmd is counted, places of other seats and cmds are not" {
    start
    big "$DONE_ROOT/.work/cmd900_ashigaru2/a.bin" 11
    big "$DONE_ROOT/.work/cmd901_ashigaru1/a.bin" 11
    big "$DONE_ROOT/.work/cmd900_ashigaru10/a.bin" 11
    run_done
    quiet
    start
    big "$DONE_ROOT/.work/cmd900_ashigaru1_b/a.bin" 11
    run_done
    [[ "$output" == *cmd900_ashigaru1_b/a.bin* ]]
}

@test "files that were there before the task do not count" {
    big "$P/old.bin" 11
    sleep 1.1
    start
    run_done
    quiet
}

@test "without a task time the present size is used" {
    big "$P/old.bin" 11
    task ""
    run_done
    closed
    [[ "$output" == *"今 11.0MB ある"* ]]
}

@test "when the count takes longer than the limit, it is cut off: the task closes, nothing is said, no long wait" {
    start
    big "$P/a.bin" 11
    mkdir "$BATS_TEST_TMPDIR/slow"
    printf '#!/bin/sh\nsleep 8\nexec %s "$@"\n' "$(command -v python3)" >"$BATS_TEST_TMPDIR/slow/python3"
    chmod +x "$BATS_TEST_TMPDIR/slow/python3"
    local began=$SECONDS
    PATH="$BATS_TEST_TMPDIR/slow:$PATH" DONE_PLACE_TIMEOUT=1 run_done
    quiet
    [ $((SECONDS - began)) -lt 6 ]
}
