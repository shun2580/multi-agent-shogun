#!/usr/bin/env bats
# scripts/tmp_clean.py (cmd_541, extra 5). Everything happens in made-up roots under the test's own folder:
# the copy under test has its DEFAULT_ROOT pointed there too, so no run can reach the real /tmp.

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)"
    BASE="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"
    mkdir -p "$BASE/repo/scripts" "$BASE/repo/config" "$BASE/realroot" "$BASE/root" "$BASE/logs" "$BASE/outside" \
        "$BASE/proc/self" "$BASE/proc/net"
    TOOL="$BASE/repo/scripts/tmp_clean.py"
    sed "s|^DEFAULT_ROOT = \"/tmp\"\$|DEFAULT_ROOT = \"$BASE/realroot\"|" \
        "${TMP_CLEAN_UNDER_TEST:-$REPO/scripts/tmp_clean.py}" > "$TOOL"
    grep -qxF "DEFAULT_ROOT = \"$BASE/realroot\"" "$TOOL"    # or no test may run
    R="$BASE/root"
    : > "$R/.tmp_clean_test_root"
    export TMP_CLEAN_ROOT="$R" TMP_CLEAN_SETTINGS="$BASE/settings.yaml" TMP_CLEAN_LOG_DIR="$BASE/logs" \
        TMP_CLEAN_PROC="$BASE/proc"
    export TMP_CLEAN_NOW=$(( $(date +%s) + 10 * 86400 ))
    printf '40 30 0:30 / / rw - ext4 /dev/x rw\n' > "$BASE/proc/self/mountinfo"
    printf 'Num RefCount Protocol Flags Type St Inode Path\n' > "$BASE/proc/net/unix"
    flag on
    open_gate
}

# a mark of the gunshi: list file, then how to spoil it: decision, checker, sha
mark() { # list [decision] [checker] [sha] [name of the mark file]
    mkdir -p "$BASE/repo/queue/reports"
    printf 'worker_id: gunshi\nresult:\n  note: x\nlist: %s\nsha256: %s\nqa_decision: %s\nchecked_by: %s\n' \
        "$1" "${4:-$(sha256sum "$1" | cut -d' ' -f1)}" "${2:-pass}" "${3:-gunshi}" \
        > "$BASE/repo/queue/reports/tmp_clean_pass_${5:-$(basename "$1" .tsv)}.yaml"
}

# a day list as the tool writes it (only the first line matters to the gate)
day_list() { # date [folder] [blind]
    local d="${2:-$BASE/logs}"
    mkdir -p "$d"
    printf '# tmp_clean の一覧 date=%s at=x mode=observe blind=%s\n' "$1" "${3:-no}" > "$d/list_$1.tsv"
}

# three days passed by the gunshi: without this "on" removes nothing
open_gate() { # [folder]
    local d="${1:-$BASE/logs}" day
    for day in 2000-01-01 2000-01-02 2000-01-03; do
        day_list "$day" "$d"
        mark "$d/list_$day.tsv" pass gunshi "" "$day"
    done
}

close_gate() { mv "$BASE/repo/queue/reports" "$BASE/marks.off"; }

today() { date -d "@$TMP_CLEAN_NOW" +%Y-%m-%d; }

teardown() {
    chmod u+rwx "$BASE"/root/*/locked 2>/dev/null || true
}

flag() { printf 'features:\n  work_gc: off\n  tmp_clean: %s  # note\nother:\n  tmp_clean: on\n' "$1" > "$BASE/settings.yaml"; }

tool() { run python3 -I "$TOOL" "$@"; }

# the four kinds of leftovers
leftovers() {
    mkdir -p "$R/bats-run-abc123/test/1" "$R/go-build123456/b001" "$R/node-compile-cache/v1"
    echo a > "$R/bats-run-abc123/test/1/out"
    echo b > "$R/go-build123456/b001/exe"
    echo c > "$R/node-compile-cache/v1/x"
    echo d > "$R/.79ec2bcfe73dffff-00000000.so"
}

all_there() {
    [ -e "$R/bats-run-abc123/test/1/out" ] && [ -e "$R/go-build123456/b001/exe" ] \
        && [ -e "$R/node-compile-cache/v1/x" ] && [ -e "$R/.79ec2bcfe73dffff-00000000.so" ]
}

# a made-up process: pid [real uid] [state]
proc() {
    local p="$BASE/proc/$1"
    mkdir -p "$p/fd"
    printf 'Name:\tfake%s\nState:\t%s (x)\nUid:\t%s\t0\t0\t0\n' "$1" "${3:-S}" "${2:-$(id -u)}" > "$p/status"
    printf '%s (fake) %s 1\n' "$1" "${3:-S}" > "$p/stat"
    ln -s / "$p/cwd"; ln -s / "$p/root"; ln -s /usr/bin/true "$p/exe"
    : > "$p/maps"; : > "$p/cmdline"
}

# hold one thing under bats-run-abc123 and expect only that entry to stay
expect_held() {
    tool
    [ "$status" -eq 0 ]
    [ -e "$R/bats-run-abc123/test/1/out" ]
    [ ! -e "$R/go-build123456" ]
    grep -q $'^bats-run-abc123\t.*\t残した\t動いている process が掴んでいる$' "$BASE/logs/last.tsv"
}

@test "off, missing and unknown values do nothing and write nothing" {
    leftovers
    before="$(ls -A "$BASE/logs")"
    for v in off yes ON '' ; do
        flag "$v"
        tool
        [ "$status" -eq 0 ]
        [ "$output" = "tmp-clean: off" ]
    done
    : > "$BASE/settings.yaml"; tool; [ "$output" = "tmp-clean: off" ]
    export TMP_CLEAN_SETTINGS="$BASE/none"; tool; [ "$output" = "tmp-clean: off" ]
    tool --daily; [ "$output" = "tmp-clean: off" ]
    all_there
    [ "$(ls -A "$BASE/logs")" = "$before" ]
}

@test "observe lists and removes nothing; --observe removes nothing even when the flag is on" {
    leftovers
    flag observe; tool
    [ "$status" -eq 0 ]
    all_there
    [[ "$output" == *"mode=observe eligible=4 "*"removed=0 "* ]]
    [ "$(grep -c $'\t消してよい\t' "$BASE/logs/list_$(today).tsv")" -eq 4 ]
    [ "$(grep -c '消す予定' "$BASE/logs/last.tsv")" -eq 4 ]
    flag on; tool --observe
    all_there
    [[ "$output" == *"mode=observe eligible=4 "* ]]
    flag off; tool --observe
    all_there
    [[ "$output" == *"mode=observe eligible=4 "* ]]
}

@test "there is no option that turns removing on" {
    leftovers
    flag off
    tool --on; [ "$status" -eq 2 ]
    tool --apply; [ "$status" -eq 2 ]
    all_there
}

@test "on removes the four kinds and writes what it removed" {
    leftovers
    tool
    [ "$status" -eq 0 ]
    [ ! -e "$R/bats-run-abc123" ]
    [ ! -e "$R/go-build123456" ]
    [ ! -e "$R/node-compile-cache" ]
    [ ! -e "$R/.79ec2bcfe73dffff-00000000.so" ]
    [[ "$output" == *"removed=4 "* ]]
    [ "$(grep -c ' removed ' "$BASE/logs/tmp_clean.log")" -eq 4 ]
    [ "$(grep -c $'\t消した\t' "$BASE/logs/last.tsv")" -eq 4 ]
}

@test "names that are not on the list stay, and big ones are named" {
    mkdir -p "$R/claude-1000/a/b" "$R/bats-run-short" "$R/bats-run-abc1234" "$R/go-build" "$R/tmp.Ab12Cd34" \
        "$R/xbats-run-abc123" "$R/node-compile-cache.bak"
    head -c 53000000 /dev/zero > "$R/go.tar.gz"
    echo x > "$R/x.so"; echo x > "$R/.79ec2bcfe73dffff-00000000.so.bak"; echo x > "$R/.zz-00000000.so"
    before="$(cd "$R" && find . | sort)"
    tool
    [ "$status" -eq 0 ]
    [ "$(cd "$R" && find . | sort)" = "$before" ]
    [[ "$output" == *"not on the list: go.tar.gz 50.5 MiB"* ]]
    [[ "$output" != *"not on the list: x.so"* ]]
}

@test "a listed name of the wrong type stays" {
    echo x > "$R/go-build1"; echo x > "$R/bats-run-abc123"; mkdir "$R/.79ec2bcfe73dffff-00000000.so"
    tool
    [ -f "$R/go-build1" ]
    [ -f "$R/bats-run-abc123" ]
    [ -d "$R/.79ec2bcfe73dffff-00000000.so" ]
    [ "$(grep -c '種類が違う' "$BASE/logs/last.tsv")" -eq 3 ]
}

@test "one new file deep inside keeps the whole entry (mtime)" {
    leftovers
    touch -m -d "@$((TMP_CLEAN_NOW - 2 * 86400))" "$R/bats-run-abc123/test/1/out"
    tool
    all_there_bats() { [ -e "$R/bats-run-abc123/test/1/out" ]; }
    all_there_bats
    [ ! -e "$R/go-build123456" ]
    grep -q '3 日より新しい' "$BASE/logs/last.tsv"
}

@test "a new folder time keeps the entry, and a file read lately keeps it too (atime)" {
    leftovers
    touch -m -d "@$((TMP_CLEAN_NOW - 3600))" "$R/go-build123456/b001"
    touch -a -d "@$((TMP_CLEAN_NOW - 3600))" "$R/.79ec2bcfe73dffff-00000000.so"
    tool
    [ -d "$R/go-build123456/b001" ]
    [ -f "$R/.79ec2bcfe73dffff-00000000.so" ]
    [ ! -e "$R/bats-run-abc123" ]
}

@test "older than the age by a little goes, younger by a little stays" {
    mkdir "$R/go-build1"
    TMP_CLEAN_NOW=$(( $(date +%s) + 3 * 86400 - 600 )) tool
    [ -d "$R/go-build1" ]
    TMP_CLEAN_NOW=$(( $(date +%s) + 3 * 86400 + 600 )) tool
    [ ! -e "$R/go-build1" ]
}

@test "a time that touch put in the future does not keep an entry for ever" {
    leftovers
    touch -m -d "@$((TMP_CLEAN_NOW + 30 * 86400))" "$R/bats-run-abc123/test/1/out"
    touch -a -d "@$((TMP_CLEAN_NOW + 30 * 86400))" "$R/bats-run-abc123/test/1/out"
    tool
    [ ! -e "$R/bats-run-abc123" ]
}

@test "an old mtime does not make a new thing old (ctime counts)" {
    leftovers
    touch -d '30 days ago' "$R/bats-run-abc123/test/1/out" "$R/.79ec2bcfe73dffff-00000000.so" \
        "$R/bats-run-abc123/test/1" "$R/bats-run-abc123/test" "$R/bats-run-abc123"
    unset TMP_CLEAN_NOW
    tool
    [ "$status" -eq 0 ]
    all_there
}

@test "a ctime ahead of the clock keeps the entry" {
    leftovers
    export TMP_CLEAN_NOW=$(( $(date +%s) - 86400 ))
    tool
    all_there
    grep -q '時計を信じられぬ' "$BASE/logs/last.tsv"
}

@test "symlinks are neither removed as entries nor followed" {
    mkdir -p "$BASE/outside/d" "$R/go-build1"; echo keep > "$BASE/outside/d/f"
    ln -s "$BASE/outside/d" "$R/bats-run-link01"
    ln -s "$BASE/outside/d" "$R/go-build1/to-dir"
    ln -s "$BASE/outside/d/f" "$R/go-build1/to-file"
    ln -s "$BASE/outside/nothing" "$R/go-build1/dangling"
    tool
    [ "$status" -eq 0 ]
    [ -L "$R/bats-run-link01" ]
    grep -q $'^bats-run-link01\t.*\tsymlink$' "$BASE/logs/last.tsv"
    [ ! -e "$R/go-build1" ]
    [ "$(cat "$BASE/outside/d/f")" = keep ]
}

@test "an open file keeps its entry" {
    leftovers; proc 100
    ln -s "$R/bats-run-abc123/test/1/out" "$BASE/proc/100/fd/3"
    expect_held
}

@test "an open file that was deleted still keeps its entry" {
    leftovers; proc 100
    ln -s "$R/bats-run-abc123/gone (deleted)" "$BASE/proc/100/fd/3"
    expect_held
}

@test "a working folder keeps its entry" {
    leftovers; proc 100
    ln -sfn "$R/bats-run-abc123" "$BASE/proc/100/cwd"
    expect_held
}

@test "a root folder keeps its entry" {
    leftovers; proc 100
    ln -sfn "$R/bats-run-abc123/test" "$BASE/proc/100/root"
    expect_held
}

@test "a running program keeps its entry" {
    leftovers; proc 100
    ln -sfn "$R/bats-run-abc123/test/1/out" "$BASE/proc/100/exe"
    expect_held
}

@test "a mapped file keeps its entry" {
    leftovers; proc 100
    printf '7f00-7f01 r-xp 00000000 08:20 12 %s\n' "$R/bats-run-abc123/test/1/out" > "$BASE/proc/100/maps"
    expect_held
}

@test "a command line that names it keeps the entry" {
    leftovers; proc 100
    printf 'bats\0--tmp=%s\0' "$R/bats-run-abc123" > "$BASE/proc/100/cmdline"
    expect_held
}

@test "a command line that names a longer name does not keep the entry" {
    leftovers; proc 100
    printf 'x\0%s\0' "$R/bats-run-abc123extra" > "$BASE/proc/100/cmdline"
    tool
    [ ! -e "$R/bats-run-abc123" ]
}

@test "a bound socket keeps its entry" {
    leftovers
    printf '0000: 00000002 00000000 00010000 0001 01 99 %s\n' "$R/bats-run-abc123/test/s.sock" >> "$BASE/proc/net/unix"
    expect_held
}

@test "a process of another user and an ended process are not looked into" {
    leftovers
    proc 100 0; ln -s "$R/bats-run-abc123/test/1/out" "$BASE/proc/100/fd/3"
    proc 101 "$(id -u)" Z; mv "$BASE/proc/101/fd" "$BASE/proc/101/nofd"
    tool
    [ ! -e "$R/bats-run-abc123" ]
}

@test "one process of this user that cannot be read keeps everything" {
    leftovers; proc 100; mv "$BASE/proc/100/fd" "$BASE/proc/100/nofd"
    tool
    [ "$status" -eq 0 ]
    all_there
    [[ "$output" == *"nothing can be removed, cannot read: Unreadable: pid 100: FileNotFoundError"* ]]
}

@test "a process that cannot be read only for a moment does not keep everything" {
    leftovers; proc 100
    ln -s "$R/bats-run-abc123/test/1/out" "$BASE/proc/100/fd/3"
    harness '
n = [0]; real = t.look
def flaky(base, me):
    n[0] += 1
    if n[0] % 3:
        raise FileNotFoundError("exe")
    return real(base, me)
t.look = flaky
sys.exit(t.main([]))'
    [ "$status" -eq 0 ]
    [ -e "$R/bats-run-abc123/test/1/out" ]
    [[ "$output" == *"removed=3 "* ]]
}

@test "when the sockets or the mounts cannot be read everything stays" {
    leftovers
    mv "$BASE/proc/net/unix" "$BASE/proc/net/unix.no"
    tool; all_there
    mv "$BASE/proc/net/unix.no" "$BASE/proc/net/unix"
    mv "$BASE/proc/self/mountinfo" "$BASE/proc/self/mountinfo.no"
    tool; all_there
    [[ "$output" == *"nothing can be removed"* ]]
}

@test "a mount point at or under an entry keeps it" {
    leftovers
    printf '41 40 0:31 / %s rw - tmpfs t rw\n' "$R/bats-run-abc123/test" >> "$BASE/proc/self/mountinfo"
    printf '42 40 0:32 / %s rw - tmpfs t rw\n' "$R/go-build123456" >> "$BASE/proc/self/mountinfo"
    tool
    [ -d "$R/bats-run-abc123/test" ]
    [ -d "$R/go-build123456/b001" ]
    [ ! -e "$R/node-compile-cache" ]
    [ "$(grep -c 'mount 点が在る' "$BASE/logs/last.tsv")" -eq 2 ]
}

@test "a folder that cannot be read keeps the entry" {
    leftovers; mkdir "$R/go-build123456/locked"; chmod 000 "$R/go-build123456/locked"
    tool
    [ -d "$R/go-build123456/b001" ]
    grep -q '読めない所が在る' "$BASE/logs/last.tsv"
    [ ! -e "$R/bats-run-abc123" ]
}

# guards that need another owner or another device are called directly (no root here to make real ones)
harness() {
    run python3 -I - "$TOOL" "$R" <<EOF
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("t", sys.argv[1]); t = importlib.util.module_from_spec(spec)
spec.loader.exec_module(t)
R = sys.argv[2]
$1
EOF
    echo "$output"
}

@test "another owner and another device keep an entry, and removal refuses them" {
    mkdir -p "$R/go-build1/a"; echo x > "$R/go-build1/a/f"
    harness '
p = R + "/go-build1"; dev = os.lstat(R).st_dev
assert t.scan(p, dev)[2] is None
assert "device" in t.scan(p, dev + 1)[2]
fd = os.open(R, os.O_RDONLY)
for bad in ("dev", "uid"):
    try:
        if bad == "uid":
            real = os.getuid(); t.os.getuid = lambda: real + 1
            assert "別の利用者" in t.scan(p, dev)[2]
        t.remove_at(fd, "go-build1", dev + 1 if bad == "dev" else dev, 1e18)
        raise SystemExit("removed")
    except OSError:
        pass
print("ok")'
    [ "$status" -eq 0 ]
    [ -f "$R/go-build1/a/f" ]
}

@test "what starts to be held after the listing is not removed (looked at again)" {
    leftovers
    harness '
n = [0]; real = t.holders
def later(proc, root):
    n[0] += 1
    return real(proc, root) if n[0] == 1 else ({R + "/bats-run-abc123/test"}, [])
t.holders = later
sys.exit(t.main([]))'
    [ "$status" -eq 0 ]
    [ -e "$R/bats-run-abc123/test/1/out" ]
    [[ "$output" == *"removed=3 "* ]]
    grep -q '直前の照らし: 動いている process が掴んでいる' "$BASE/logs/last.tsv"
}

@test "a process that cannot be read at the second look stops the run" {
    leftovers
    harness '
n = [0]; real = t.holders
def later(proc, root):
    n[0] += 1
    if n[0] == 1:
        return real(proc, root)
    raise t.Unreadable("pid 7")
t.holders = later
sys.exit(t.main([]))'
    [ "$status" -eq 1 ]
    all_there
    [[ "$output" == *"stopped=process が読めない: pid 7"* ]]
}

@test "one run removes no more than the limit" {
    mkdir "$R/go-build1" "$R/go-build2" "$R/go-build3"
    TMP_CLEAN_MAX_ENTRIES=2 tool
    [ "$(ls "$R" | wc -l)" -eq 1 ]
    [[ "$output" == *"removed=2 "*"stopped=数か時間の上限"* ]]
}

@test "one run stops at the time limit" {
    leftovers
    TMP_CLEAN_MAX_SECONDS=-1 tool
    all_there
    [[ "$output" == *"removed=0 "*"stopped="* ]]
}

@test "on the real root the test seams are not honoured" {
    mkdir "$BASE/realroot/go-build1"
    export TMP_CLEAN_ROOT="$BASE/realroot"
    open_gate "$BASE/repo/logs/tmp_clean"
    # the settings seam says on; the real settings file of this copy has no flag
    tool
    [ "$output" = "tmp-clean: off" ]
    printf 'features:\n  tmp_clean: on\n' > "$BASE/repo/config/settings.yaml"
    # the clock seam says ten days later; the real clock says the folder is new
    tool
    [ "$status" -eq 0 ]
    [ -d "$BASE/realroot/go-build1" ]
    [[ "$output" == *"mode=on eligible=0 "* ]]
    [[ "$output" == *"合格の記し 3/3 日分"* ]]
    [ -f "$BASE/repo/logs/tmp_clean/last.tsv" ]
    [ ! -e "$BASE/logs/last.tsv" ]
}

@test "a root that holds the home folder, a link or a relative path is refused" {
    mkdir -p "$BASE/h/user" "$BASE/h/go-build1"; ln -s "$R" "$BASE/rootlink"; mkdir "$R/go-build1"
    : > "$BASE/h/.tmp_clean_test_root"    # so that only the guard under test refuses it
    HOME="$BASE/h/user" TMP_CLEAN_ROOT="$BASE/h" tool
    [ "$status" -eq 2 ]
    [ -d "$BASE/h/go-build1" ]
    TMP_CLEAN_ROOT="$BASE/rootlink" tool
    [ "$status" -eq 2 ]
    [ -d "$R/go-build1" ]
    cd "$BASE" && TMP_CLEAN_ROOT="root" tool
    [ "$status" -eq 2 ]
    [ -d "$R/go-build1" ]
}

@test "a root other than the real one is refused without the test mark" {
    mkdir -p "$BASE/other/go-build1"
    TMP_CLEAN_ROOT="$BASE/other" tool
    [ "$status" -eq 2 ]
    [ -d "$BASE/other/go-build1" ]
}

@test "a second run while one is going does nothing" {
    leftovers
    exec 7>"$BASE/logs/.lock"; flock -n 7
    tool
    exec 7>&-
    [ "$status" -eq 3 ]
    all_there
}

@test "the log keeps only its last lines" {
    seq 1 2500 > "$BASE/logs/tmp_clean.log"
    tool
    [ "$(wc -l < "$BASE/logs/tmp_clean.log")" -eq 2000 ]
    tail -n 1 "$BASE/logs/tmp_clean.log" | grep -q 'mode=on eligible=0'
}

@test "with the real /proc a file held by a running process stays until it ends" {
    leftovers
    unset TMP_CLEAN_PROC
    sleep 6 < "$R/bats-run-abc123/test/1/out" 3>&- &
    holder=$!
    tool
    [ "$status" -eq 0 ]
    [ -e "$R/bats-run-abc123/test/1/out" ]
    wait "$holder"
    tool
    echo "$output"
    [ ! -e "$R/bats-run-abc123" ]
}

# ---- the gate: the flag alone removes nothing

@test "on with no mark removes nothing and only writes the list" {
    close_gate; leftovers
    tool
    [ "$status" -eq 0 ]
    all_there
    [[ "$output" == *"mode=on eligible=4 "*"removed=0 "*"一覧だけ(合格の記し 0/3 日分)"* ]]
    [ "$(grep -c $'\t消してよい\t-\t' "$BASE/logs/list_$(today).tsv")" -eq 4 ]
    [ "$(grep -c '消す予定' "$BASE/logs/last.tsv")" -eq 4 ]
}

@test "two days are not enough, and two marks of one day are one day" {
    close_gate; leftovers
    day_list 2000-01-01; day_list 2000-01-02
    mark "$BASE/logs/list_2000-01-01.tsv"
    mark "$BASE/logs/list_2000-01-02.tsv"
    mark "$BASE/logs/list_2000-01-02.tsv" pass gunshi "" again
    tool
    all_there
    [[ "$output" == *"合格の記し 2/3 日分"* ]]
}

# two good days and a third one that is spoilt: nothing may be removed
third_day_does_not_count() {
    tool
    [ "$status" -eq 0 ]
    all_there
    [[ "$output" == *"removed=0 "*"合格の記し 2/3 日分"* ]]
}

two_good_days() {
    close_gate; leftovers
    day_list 2000-01-01; day_list 2000-01-02
    mark "$BASE/logs/list_2000-01-01.tsv"; mark "$BASE/logs/list_2000-01-02.tsv"
}

@test "a mark that is not from the gunshi does not count" {
    two_good_days; day_list 2000-01-03
    mark "$BASE/logs/list_2000-01-03.tsv" pass karo
    third_day_does_not_count
}

@test "a list changed after its mark does not count" {
    two_good_days; day_list 2000-01-03
    mark "$BASE/logs/list_2000-01-03.tsv"
    echo more >> "$BASE/logs/list_2000-01-03.tsv"
    third_day_does_not_count
}

@test "a list that could not be judged does not count" {
    two_good_days; day_list 2000-01-03 "$BASE/logs" yes
    mark "$BASE/logs/list_2000-01-03.tsv"
    third_day_does_not_count
}

@test "a list outside the log folder, a missing list and a file of another name do not count" {
    two_good_days
    day_list 2000-01-03 "$BASE/outside"
    mark "$BASE/outside/list_2000-01-03.tsv" pass gunshi "" outside
    mark "$BASE/logs/list_2000-01-04.tsv" pass gunshi 0 missing
    printf '# blind=no\n' > "$BASE/logs/other.tsv"
    mark "$BASE/logs/other.tsv" pass gunshi "" other
    third_day_does_not_count
}

@test "one mark of the gunshi that is not a pass stops all removing" {
    leftovers; day_list 2000-01-04
    mark "$BASE/logs/list_2000-01-04.tsv" fail
    tool
    [ "$status" -eq 0 ]
    all_there
    [[ "$output" == *"removed=0 "*"軍師の合格でない記しが在る: tmp_clean_pass_list_2000-01-04.yaml"* ]]
    mark "$BASE/logs/list_2000-01-04.tsv" fail karo    # not the gunshi: says nothing
    tool
    [[ "$output" == *"removed=4 "* ]]
}

@test "a mark that cannot be read stops all removing" {
    leftovers
    mkdir "$BASE/repo/queue/reports/tmp_clean_pass_folder.yaml"
    tool
    all_there
    [[ "$output" == *"記しが読めない"* ]]
}

@test "three days of lists, each passed by the gunshi, then on removes" {
    close_gate; leftovers
    base=$TMP_CLEAN_NOW
    flag observe
    for i in 0 1 2; do
        export TMP_CLEAN_NOW=$(( base + i * 86400 ))
        tool --daily
        [ "$status" -eq 0 ]
        mark "$BASE/logs/list_$(today).tsv"
    done
    all_there
    export TMP_CLEAN_NOW=$(( base + 3 * 86400 ))
    flag on; tool --daily
    [[ "$output" == *"mode=on eligible=4 "*"removed=4 "* ]]
    [ "$(grep -c $'\t消してよい\t消した\t' "$BASE/logs/list_$(today).tsv")" -eq 4 ]
}

# ---- the day list

@test "the day list has name, size, verdict and reason on one line each, removable first" {
    leftovers; mkdir "$R/go-build9"
    touch -m -d "@$((TMP_CLEAN_NOW - 3600))" "$R/go-build9"
    head -c 53000000 /dev/zero > "$R/go.tar.gz"; echo small > "$R/note"
    flag observe; tool
    f="$BASE/logs/list_$(today).tsv"
    head -n 1 "$f" | grep -q " mode=observe blind=no$"
    grep -q '^# 消してよい 4 個 ' "$f"
    grep -q $'^名\t大きさ\t判じ\tした事\t訳\t前の一覧から$' "$f"
    grep -q $'^bats-run-abc123\t[0-9.]* MiB\t消してよい\t-\tbats-run-\*.*3 日より古い(一番新しい変化 [0-9-]* [0-9:]*).*使っていない\t増えた$' "$f"
    grep -q $'^go-build9\t.*\t残す\t-\t3 日より新しい\t-$' "$f"
    grep -q $'^go.tar.gz\t50.5 MiB\t残す\t-\t一覧に無い名(消さない)\t-$' "$f"
    ! grep -q $'^note\t' "$f" || false
    # the four removable lines come before the others
    [ "$(sed -n '/^名\t/,$p' "$f" | sed 1d | head -n 4 | grep -c $'\t消してよい\t')" -eq 4 ]
}

@test "the list says what is new and what has gone since the previous list" {
    flag observe
    mkdir "$R/go-build1" "$R/go-build2"
    base=$TMP_CLEAN_NOW
    tool
    mkdir "$R/go-build3"; rmdir "$R/go-build2"
    export TMP_CLEAN_NOW=$(( base + 86400 ))
    tool
    f="$BASE/logs/list_$(today).tsv"
    grep -q '^# 前の一覧 list_.*tsv と比べて: 増えた 1 個・無くなった 1 個(go-build2)$' "$f"
    grep -q $'^go-build1\t.*\t前から$' "$f"
    grep -q $'^go-build3\t.*\t増えた$' "$f"
}

@test "three day lists are kept, and a list that a mark names is neither dropped nor written again" {
    close_gate; flag observe; mkdir "$R/go-build1"
    base=$TMP_CLEAN_NOW
    tool; first="$BASE/logs/list_$(today).tsv"
    mark "$first"
    sum="$(sha256sum "$first")"
    mkdir "$R/go-build2"
    tool
    [ "$(sha256sum "$first")" = "$sum" ]
    [[ "$output" == *"記しが在るので書き直さない"* ]]
    for i in 1 2 3 4; do
        export TMP_CLEAN_NOW=$(( base + i * 86400 ))
        tool
        [ "$i" -ne 1 ] || second="$BASE/logs/list_$(today).tsv"
    done
    [ -f "$first" ]
    [ ! -e "$second" ]
    [ "$(ls "$BASE/logs" | grep -c '^list_')" -eq 4 ]    # the marked one and the newest three
}

# ---- runs.tsv: one line a day for the watcher

one_line() { # ok|ng code
    [ "$(wc -l < "$BASE/logs/runs.tsv")" -eq 1 ]
    awk -F '\t' -v a="$1" -v b="$2" 'NF != 4 || $1 !~ /^[0-9-]+T[0-9:]+$/ || $2 != a || $3 != b || $4 == "" { exit 1 }' \
        "$BASE/logs/runs.tsv"
}

@test "only --daily writes a run line, four columns" {
    leftovers
    flag observe
    tool; tool --observe
    [ ! -e "$BASE/logs/runs.tsv" ]
    tool --daily
    [ "$status" -eq 0 ]
    one_line ok -
    grep -q 'mode=observe eligible=4' "$BASE/logs/runs.tsv"
}

@test "--daily follows the flag: on with the gate open removes" {
    leftovers
    tool --daily
    [[ "$output" == *"mode=on eligible=4 "*"removed=4 "* ]]
    one_line ok -
}

@test "a run that could not read the processes is ng" {
    leftovers; proc 100; mv "$BASE/proc/100/fd" "$BASE/proc/100/nofd"
    tool --daily
    [ "$status" -eq 0 ]
    one_line ng other
    head -n 1 "$BASE/logs/list_$(today).tsv" | grep -q ' blind=yes$'
}

@test "a run that finds another one going is ng" {
    exec 7>"$BASE/logs/.lock"; flock -n 7
    tool --daily
    exec 7>&-
    [ "$status" -eq 3 ]
    one_line ng other
}

@test "a run with a failed removal is ng" {
    leftovers
    harness '
def bad(*a):
    raise PermissionError("no")
t.remove_at = bad
sys.exit(t.main(["--daily"]))'
    [ "$status" -eq 1 ]
    all_there
    one_line ng other
}

@test "a run that stops on an error is ng" {
    leftovers
    harness '
def bad(*a):
    raise RuntimeError("boom")
t.write_day_list = bad
sys.exit(t.main(["--daily"]))'
    [ "$status" -ne 0 ]
    one_line ng other
    grep -q 'RuntimeError' "$BASE/logs/runs.tsv"
}
