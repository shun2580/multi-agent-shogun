#!/usr/bin/env bats
# The two doors of the night stop: scripts/dispatch.sh and scripts/inbox_write.sh (cmd_541).
# Runs copies of the two scripts in a root under BATS_TEST_TMPDIR; nothing outside it is written.

setup() {
    export TZ=Asia/Tokyo
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    W="$BATS_TEST_TMPDIR/win"
    mkdir -p "$W/tool" "$BATS_TEST_TMPDIR/bin"
    printf '#!/bin/sh\necho "$0 $*" >> "%s/called"\nexit 1\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/docker"
    cp "$BATS_TEST_TMPDIR/bin/docker" "$BATS_TEST_TMPDIR/bin/curl"
    chmod +x "$BATS_TEST_TMPDIR/bin/docker" "$BATS_TEST_TMPDIR/bin/curl"
    PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    cp "$REPO/scripts/windows/compact-wsl.ps1" "$W/tool/compact-wsl.ps1"
    export NS_TOOL="$W/tool/compact-wsl.ps1" NS_STATE_FILE="$W/wsl-state.txt" NS_DISK="$W/ext4.vhdx" NS_COMPACT_LOG="$W/compact.log"
    unset NS_DIR
    GB=1073741824
    D=2030-01-10
    printf '%s 0 1 125 %s\n' $((100 * GB)) $((150 * GB)) > "$NS_STATE_FILE"
    touch -d "$D 00:00" "$NS_STATE_FILE"
    truncate -s $((200 * GB)) "$NS_DISK"
    R="$BATS_TEST_TMPDIR/root"
    mkroot "$R"
    flag on
}

mkroot() {
    mkdir -p "$1/scripts" "$1/lib" "$1/config" "$1/queue/tasks" "$1/queue/inbox" "$1/instructions/common"
    cp "$REPO/scripts/dispatch.sh" "$REPO/scripts/inbox_write.sh" "$1/scripts/"
    cp "$REPO/lib/night_stop.sh" "$1/lib/"
    cp "$REPO/instructions/common/task_common.txt" "$1/instructions/common/"
    ln -s "$REPO/.venv" "$1/.venv"
}

flag() { printf 'features:\n  night_stop: %s\n' "$1" > "$R/config/settings.yaml"; }
at() { date -d "${2:-$D} $1" +%s; }
# task_yaml [est_minutes]
task_yaml() {
    printf 'task:\n  task_id: subtask_9a\n  parent_cmd: cmd_9\n  bloom_level: L2\n'
    [ -z "${1:-}" ] || printf '  est_minutes: %s\n' "$1"
    printf '  description: x\n'
}
# send_task <HH:MM> [est] [dispatch args ...]
send_task() {
    local t="$1" est="${2:-}"
    shift; [ $# -eq 0 ] || shift
    run env NS_NOW="$(at "$t")" bash "$R/scripts/dispatch.sh" ashigaru1 "$@" < <(task_yaml "$est")
}
# write <HH:MM> <to> <type> <from> [content] [args ...]
write() {
    local t="$1" to="$2" type="$3" from="$4" content="${5:-text}"
    shift 4; [ $# -eq 0 ] || shift
    run env NS_NOW="$(at "$t")" bash "$R/scripts/inbox_write.sh" "$to" "$content" "$type" "$from" "$@"
}
# the bytes of the task file and the inbox
snapshot() { cat "$R/queue/tasks/ashigaru1.yaml" "$R/queue/inbox/ashigaru1.yaml" 2>/dev/null | sha256sum; }
count_in() { grep -c "$2" "$R/queue/inbox/$1.yaml" 2>/dev/null || true; }
prior() {
    printf 'task:\n  task_id: subtask_old\n  status: done\n' > "$R/queue/tasks/ashigaru1.yaml"
    printf 'messages:\n' > "$R/queue/inbox/ashigaru1.yaml"
}

@test "dispatch: stopped at night with exit 4, and the task file and inbox do not change" {
    prior
    local before
    before=$(snapshot)
    send_task 02:30
    [ "$status" -eq 4 ]
    [[ "$output" == *"status"* ]]
    [ "$(snapshot)" = "$before" ]
    [ ! -e "$R/logs/usage_gate" ]
    grep -q "ashigaru1	subtask_9a" "$R/logs/night_stop/$D/blocked.tsv"
}

@test "dispatch: by day it writes and notifies as before" {
    send_task 12:00
    [ "$status" -eq 0 ]
    grep -q subtask_9a "$R/queue/tasks/ashigaru1.yaml"
    [ "$(count_in ashigaru1 task_assigned)" -eq 1 ]
}

@test "dispatch: at 1:30 est_minutes of the task decides" {
    send_task 01:30 40
    [ "$status" -eq 4 ]
    send_task 01:30
    [ "$status" -eq 4 ]
    [ ! -e "$R/queue/tasks/ashigaru1.yaml" ]
    send_task 01:30 30
    [ "$status" -eq 0 ]
    [ "$(count_in ashigaru1 task_assigned)" -eq 1 ]
}

@test "dispatch: each of the six urgent kinds passes both doors; an unknown kind does not" {
    local k
    printf -- 'commands:\n- id: cmd_9\n' > "$R/queue/shogun_to_karo.yaml"
    for k in data-loss secret money fleet-stop main-red lord; do
        prior
        send_task 02:30 "" "--urgent=$k:cmd_9 cannot wait"
        [ "$status" -eq 0 ] || { echo "$k: $output"; false; }
        grep -q subtask_9a "$R/queue/tasks/ashigaru1.yaml"
        [ "$(count_in ashigaru1 task_assigned)" -eq 1 ]
    done
    prior
    local before
    before=$(snapshot)
    send_task 02:30 "" "--urgent=hurry:cmd_9"
    [ "$status" -eq 4 ]
    [ "$(snapshot)" = "$before" ]
    run env NS_NOW="$(at 05:15)" bash -c '. "$1/lib/night_stop.sh"; ns_release_claim "$1" "$NS_NOW"' _ "$R"
    [[ "$output" == *"急ぎで通した物"* ]]
    [ "$(grep -o 'money:cmd_9' <<< "$output" | wc -l)" -eq 1 ]
}

@test "inbox: karo's message is held with exit 5 and the inbox does not change" {
    prior
    local before
    before=$(snapshot)
    write 02:30 ashigaru1 info karo "hello" --task_id=subtask_9a
    [ "$status" -eq 5 ]
    [[ "$output" == *"status"* ]]
    [ "$(snapshot)" = "$before" ]
    [ "$(wc -l < "$R/logs/night_stop/$D/held.tsv")" -eq 1 ]
    write 02:30 gunshi task_assigned karo
    [ "$status" -eq 5 ]
    [ ! -e "$R/queue/inbox/gunshi.yaml" ]
}

@test "inbox: a message that cannot be kept is sent, not lost" {
    mkdir -p "$R/logs/night_stop/$D/held.tsv"
    write 02:30 ashigaru1 info karo "do not lose me"
    [ "$status" -eq 0 ] || { echo "$status $output"; false; }
    grep -q "do not lose me" "$R/queue/inbox/ashigaru1.yaml"
}

@test "inbox: reports, verdicts and other senders pass at night; urgent passes" {
    write 02:30 gunshi report_received ashigaru1
    [ "$status" -eq 0 ]
    write 02:30 karo report_received gunshi "verdict" --qc_result=pass
    [ "$status" -eq 0 ]
    write 02:30 ashigaru1 info inbox_watcher
    [ "$status" -eq 0 ]
    write 02:30 ashigaru1 info karo "t" "--urgent=secret:leak"
    [ "$status" -eq 0 ]
    [ "$(count_in ashigaru1 'from: karo')" -eq 1 ]
    write 02:30 ashigaru1 info karo "t" "--urgent=nope:leak"
    [ "$status" -eq 5 ]
}

@test "inbox: clear_command and model_switch are refused, never delivered, and named in the summary" {
    prior
    local before t
    before=$(snapshot)
    for t in clear_command model_switch; do
        write 02:30 ashigaru1 "$t" karo "go"
        [ "$status" -eq 5 ] || { echo "$t: $status"; false; }
        [[ "$output" == *"打ち直せ"* && "$output" == *"status"* ]]
        [[ "$output" == *"05:15 までに解ける"* && "$output" != *"02:00"* ]]
    done
    [ "$(snapshot)" = "$before" ]
    [ ! -e "$R/logs/night_stop/$D/held.tsv" ]
    [ "$(wc -l < "$R/logs/night_stop/$D/refused.tsv")" -eq 2 ]
    run bash -c '. "$1/lib/night_stop.sh"; ns_release_claim "$1" "$2"; ns_held_deliver "$1" "$2" bash "$1/scripts/inbox_write.sh"' _ "$R" "$(at 05:15)"
    [[ "$output" == *"打ち直せ): ashigaru1 clear_command, ashigaru1 model_switch"* ]]
    [ "$(snapshot)" = "$before" ]
}

@test "inbox: outside the stop a clear_command goes through" {
    write 01:30 ashigaru1 clear_command karo
    [ "$status" -eq 0 ]
    write 05:15 ashigaru1 model_switch karo
    [ "$status" -eq 0 ]
}

@test "inbox: a held message arrives after the release with its type and task id" {
    write 02:30 ashigaru1 task_assigned karo $'go\nnow' --cmd_id=cmd_9 --task_id=subtask_9a
    [ "$status" -eq 5 ]
    printf '%s 03:00:00 RESULT ok reason=done est=-\n' "$D" > "$NS_COMPACT_LOG"
    run bash -c '. "$1/lib/night_stop.sh"; NS_NOW=$2 ns_held_deliver "$1" "$2" env NS_NOW=$2 bash "$1/scripts/inbox_write.sh"' _ "$R" "$(at 03:30)"
    [ "$status" -eq 0 ]
    "$REPO/.venv/bin/python3" - "$R/queue/inbox/ashigaru1.yaml" <<'PY'
import sys, yaml
m = yaml.safe_load(open(sys.argv[1]))['messages']
assert len(m) == 1, m
assert (m[0]['type'], m[0]['from'], m[0]['task_id'], m[0]['cmd_id'], m[0]['content']) == ('task_assigned', 'karo', 'subtask_9a', 'cmd_9', 'go\nnow'), m
PY
}

# both doors in a second root without any night_stop line, for the same inputs
old_root() {
    O="$BATS_TEST_TMPDIR/old"
    mkroot "$O"
    local f
    for f in dispatch.sh inbox_write.sh; do
        # the marked blocks and lines are all this change added
        sed -e '/# >>> night_stop/,/# <<< night_stop/d' -e '/# night_stop$/d' "$REPO/scripts/$f" > "$O/scripts/$f"
    done
    rm "$O/lib/night_stop.sh"
}
norm() {
    sed -E "s#$BATS_TEST_TMPDIR/(old|root)#ROOT#g; s/msg_[0-9]{8}_[0-9]{6}_[0-9a-f]+/MSG/g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}/TS/g; s/\.dispatch\.[A-Za-z0-9._]+/TMP/g"
}
# trace <root> <HH:MM> — status, output and written files of a fixed set of calls
trace() {
    local root="$1" t="$2" now rc a
    now=$(at "$t")
    rm -rf "${root:?}/queue"
    mkdir -p "$root/queue/tasks" "$root/queue/inbox"
    for a in dispatch info clear report refused-self usage; do
        rc=0
        case "$a" in
            dispatch) task_yaml 40 | NS_NOW=$now bash "$root/scripts/dispatch.sh" ashigaru1 2>&1 || rc=$? ;;
            info) NS_NOW=$now bash "$root/scripts/inbox_write.sh" ashigaru2 "a b" info karo --task_id=subtask_9a 2>&1 || rc=$? ;;
            clear) NS_NOW=$now bash "$root/scripts/inbox_write.sh" gunshi "c" clear_command karo 2>&1 || rc=$? ;;
            report) NS_NOW=$now bash "$root/scripts/inbox_write.sh" gunshi "r" report_received ashigaru1 2>&1 || rc=$? ;;
            refused-self) NS_NOW=$now bash "$root/scripts/inbox_write.sh" karo "s" info karo 2>&1 || rc=$? ;;
            usage) NS_NOW=$now bash "$root/scripts/inbox_write.sh" ashigaru1 "" info karo 2>&1 || rc=$? ;;
        esac
        echo "$a rc=$rc"
    done
    (cd "$root/queue" && find . -type f ! -name '*.lock' | LC_ALL=C sort | while read -r f; do echo "== $f"; cat "$f"; done)
}
same_as_old() { # <HH:MM>
    trace "$O" "$1" | norm > "$BATS_TEST_TMPDIR/old.out"
    trace "$R" "$1" | norm > "$BATS_TEST_TMPDIR/new.out"
    diff "$BATS_TEST_TMPDIR/old.out" "$BATS_TEST_TMPDIR/new.out"
    [ "$(grep -c ' rc=0$' "$BATS_TEST_TMPDIR/new.out")" -eq 4 ]
}

@test "flag off, absent or observe: both scripts write, say and exit exactly as without the change" {
    old_root
    grep -q night_stop "$REPO/scripts/dispatch.sh"
    [ "$(grep -c night_stop "$O/scripts/dispatch.sh" "$O/scripts/inbox_write.sh" | cut -d: -f2 | paste -sd+)" = "0+0" ]
    flag off; cp "$R/config/settings.yaml" "$O/config/"; same_as_old 02:30
    printf 'features:\n  usage_gate: off\n' > "$R/config/settings.yaml"; same_as_old 02:30
    [ ! -e "$R/logs/night_stop" ]
    flag observe; same_as_old 02:30
    [ "$(wc -l < "$R/logs/night_stop/$D/would.tsv")" -eq 4 ]   # dispatch, its notice, info, clear
    same_as_old 12:00
}

@test "observe says nothing even when the record cannot be written" {
    old_root
    flag observe
    cp "$R/config/settings.yaml" "$O/config/"
    mkdir -p "$R/logs/night_stop/$D"
    printf 'need\t%s\t1\tx\n' "$(at 00:00)" > "$R/logs/night_stop/$D/verdict"
    mkdir "$R/logs/night_stop/$D/would.tsv" "$R/logs/night_stop/$D/.lock"
    same_as_old 02:30
}

@test "a missing or broken lib hands out and says nothing new" {
    old_root
    cp "$R/config/settings.yaml" "$O/config/"
    rm "$R/lib/night_stop.sh"
    same_as_old 02:30
    printf 'ns_gate() {\n' > "$R/lib/night_stop.sh"
    same_as_old 02:30
    printf 'exit 7\n' > "$R/lib/night_stop.sh"
    same_as_old 02:30
    printf '# empty\n' > "$R/lib/night_stop.sh"
    same_as_old 02:30
}
