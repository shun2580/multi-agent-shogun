#!/usr/bin/env bats
# test_wsl_cleanup.bats — scripts/wsl_cleanup.sh
# Everything runs on a made-up root with three fake tools. No real cleanup tool is started.

setup() {
    SCRIPT="${WSL_CLEANUP_UNDER_TEST:-$BATS_TEST_DIRNAME/../../scripts/wsl_cleanup.sh}"
    R="$BATS_TEST_TMPDIR/root"; CALLS="$BATS_TEST_TMPDIR/calls"
    mkdir -p "$R/scripts" "$R/logs/work_gc" "$R/logs/docker_gc"
    export WSL_CLEANUP_ROOT="$R" CALLS
    cat > "$R/scripts/work_gc_boot.sh" <<'T'
echo "work $*" >> "$CALLS"
[ -z "${WORK_SAYS:-}" ] || echo "$WORK_SAYS" >&2
exit "${WORK_RC:-0}"
T
    local t
    for t in docker_gc tmp_clean; do
        cat > "$R/scripts/$t.py" <<T
import os, sys
with open(os.environ['CALLS'], 'a') as f:
    f.write('$t ' + ' '.join(sys.argv[1:]) + ' wait=' + os.environ.get('DOCKER_GC_LOCK_WAIT', '-') + '\n')
sys.exit(int(os.environ.get('${t^^}_RC', '0')))
T
    done
}
cleanup() { run env -u DOCKER_GC_LOCK_WAIT "$@" bash "$SCRIPT"; }
record() { cut -f2,3,4 "$R/logs/wsl_cleanup/runs.tsv" | tr '\t' ' ' | paste -sd, -; }

@test "the three tools are called in order with --daily, and all ok gives 0" {
    cleanup
    [ "$status" -eq 0 ]
    [ "$(cat "$CALLS")" = "work --daily
docker_gc --daily wait=0
tmp_clean --daily wait=-" ]
    [ "$(record)" = "work ok 0,docker ok 0,tmp ok 0" ]
    cut -f1 "$R/logs/wsl_cleanup/runs.tsv" | grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}$' | grep -qx 3
}

@test "one tool failing does not stop the others, and gives 1" {
    cleanup DOCKER_GC_RC=1
    [ "$status" -eq 1 ]
    [ "$(wc -l < "$CALLS")" -eq 3 ]
    [ "$(record)" = "work ok 0,docker ng 1,tmp ok 0" ]
    cleanup TMP_CLEAN_RC=2
    [ "$status" -eq 1 ]
    cleanup WORK_RC=1
    [ "$status" -eq 1 ]
}

@test "the warning of the daily work cleanup counts as a failure although it ends with 0" {
    cleanup WORK_SAYS='【警告】work_gc 失敗(日の片づけ)rc=1'
    [ "$status" -eq 1 ]
    [ "$(record)" = "work ng 0,docker ok 0,tmp ok 0" ]
    [[ "$output" == *"【警告】work_gc 失敗"* ]]
}

@test "a tool that says it is locked is recorded as locked" {
    cleanup DOCKER_GC_RC=3 TMP_CLEAN_RC=3
    [ "$status" -eq 1 ]
    [ "$(record)" = "work ok 0,docker locked 3,tmp locked 3" ]
}

@test "a lock held by another run: not waited for, the tool is not started, the rest run" {
    local f
    for f in work_gc/.daily.lock work_gc/.archive.lock; do
        : > "$CALLS"; rm_log
        exec 8> "$R/logs/$f"; flock -n 8
        SECONDS=0
        cleanup 8>&-
        exec 8>&-
        [ "$SECONDS" -lt 30 ]
        [ "$status" -eq 1 ]
        [ "$(record)" = "work locked -,docker ok 0,tmp ok 0" ] || { echo "$f: $(record)"; return 1; }
        [ "$(grep -c '^work' "$CALLS")" -eq 0 ]
    done
    : > "$CALLS"; rm_log
    exec 8> "$R/logs/docker_gc/lock"; flock -n 8
    cleanup 8>&-
    exec 8>&-
    [ "$(record)" = "work ok 0,docker locked -,tmp ok 0" ]
    [ "$(grep -c '^docker' "$CALLS")" -eq 0 ]
    : > "$CALLS"; rm_log      # 錠の file が残っているだけなら走る
    cleanup
    [ "$status" -eq 0 ]
}
rm_log() { [ ! -e "$R/logs/wsl_cleanup/runs.tsv" ] || : > "$R/logs/wsl_cleanup/runs.tsv"; }

@test "a tool that is not there is recorded, and the rest run" {
    mv "$R/scripts/docker_gc.py" "$R/scripts/docker_gc.gone"
    cleanup
    [ "$status" -eq 1 ]
    [ "$(record)" = "work ok 0,docker missing -,tmp ok 0" ]
}

@test "it takes no arguments" {
    run bash "$SCRIPT" --force
    [ "$status" -eq 2 ]
    [ ! -e "$CALLS" ]
}

@test "the script has no line that removes, shrinks or stops anything itself" {
    run grep -vE '^[[:space:]]*#' "$SCRIPT"
    [ "$status" -eq 0 ]
    code="$output"
    run grep -nE '(^|[^A-Za-z_-])(rm|rmdir|shred|truncate|unlink|fstrim|diskpart|kill|sudo|prune)([^A-Za-z_-]|$)|-delete|--shutdown|wsl\.exe' <<< "$code"
    [ "$status" -eq 1 ]
}

@test "the three tools of the repo take --daily and leave the lock files named here" {
    repo="$BATS_TEST_DIRNAME/../.."
    grep -q -- '--daily)' "$repo/scripts/work_gc_boot.sh"
    grep -q '\.daily\.lock' "$repo/scripts/work_gc_boot.sh"
    grep -q '\.archive\.lock' "$repo/scripts/work_gc_boot.sh"
    grep -q -- '--daily' "$repo/scripts/docker_gc.py"
    grep -q 'DOCKER_GC_LOCK_WAIT' "$repo/scripts/docker_gc.py"
    grep -q -- '--daily' "$repo/scripts/tmp_clean.py"
}
