#!/usr/bin/env bats
# scripts/run_box.sh (cmd_541)。本物の bwrap を使う (無ければ赤)。置き場は作り物の root の下。

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="${RUN_BOX_SCRIPT:-$REPO/scripts/run_box.sh}"
    R="$(realpath "$BATS_TEST_TMPDIR")/root"
    P="$R/.work/cmd1_ashigaru1"
    mkdir -p "$P"
    export RUN_BOX_ROOT="$R"
}

box() { run timeout 60 bash "$TOOL" --mem 256 --size 64 "$@"; }

@test "the place is the only disk that keeps what the box wrote; the rest is read-only" {
    box "$P" -- sh -c 'findmnt -no OPTIONS /; echo in >kept.txt; echo out >"$1/outside.txt"; true' sh "$R"
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == ro,* ]]
    [ "$(cat "$P/kept.txt")" = in ]
    [ ! -e "$R/outside.txt" ]
}

@test "what is written under /tmp, HOME and /dev/shm is gone when the box closes" {
    name="runbox-$$-$BATS_TEST_NUMBER"
    box "$P" -- sh -c 'echo x >"/tmp/$1"; echo x >"/dev/shm/$1"; echo x >"$HOME/$1"; echo "$HOME $TMPDIR"' sh "$name"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "/tmp/home /tmp" ]
    [ ! -e "/tmp/$name" ]
    [ ! -e "/dev/shm/$name" ]
}

@test "a process left behind stops with the box" {
    mark="$((30 + BATS_TEST_NUMBER)).$$"
    box "$P" -- sh -c 'sleep "$1" >/dev/null 2>&1 & echo started' sh "$mark"
    [ "$status" -eq 0 ]
    sleep 1
    ! ps -eo args= | grep -qx "sleep $mark" || false
}

@test "over the memory limit the box closes with 137 and says so" {
    box --mem 64 "$P" -- python3 -c 'import time; b = bytearray(300 * 1048576); b[::4096] = b"1" * len(b[::4096]); time.sleep(30); print("survived")'
    [ "$status" -eq 137 ]
    [[ "$output" == *"メモリの上限"* ]]
    [[ "$output" != *survived* ]]
}

@test "a full tmpfs fails the run even when the command ignores it" {
    box --size 8 "$P" -- sh -c 'head -c 20000000 /dev/zero >/tmp/big 2>/dev/null; exit 0'
    [ "$status" -eq 90 ]
    [[ "$output" == *"一杯"* ]]
    [ ! -e "$P/big" ]
}

@test "the exit code of the command and the output in the log outside are kept" {
    box --log out.tap "$P" -- sh -c 'echo "ok 1 hello"; echo err >&2; exit 7'
    [ "$status" -eq 7 ]
    grep -qx 'ok 1 hello' "$P/out.tap"
    grep -qx 'err' "$P/out.tap"
    grep -q '^run_box: rc=7 peak_mem_MB=' "$P/out.tap"
}

@test "--copy runs in a copy that is a git repository, and the source does not change" {
    mkdir -p "$BATS_TEST_TMPDIR/src"
    echo one >"$BATS_TEST_TMPDIR/src/a.txt"
    box --copy "$BATS_TEST_TMPDIR/src" "$P" -- sh -c 'pwd; git rev-parse --is-inside-work-tree; git ls-files; echo two >a.txt'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = /tmp/tree ]
    [ "${lines[1]}" = true ]
    [ "${lines[2]}" = a.txt ]
    [ "$(cat "$BATS_TEST_TMPDIR/src/a.txt")" = one ]
    [ ! -e "$BATS_TEST_TMPDIR/src/.git" ]
}

@test "variables of the caller do not reach the box, and /mnt is empty" {
    RUN_BOX_PROBE=leak box "$P" -- sh -c 'echo "[${RUN_BOX_PROBE:-}][${TMUX:-}]"; ls -A /mnt | wc -l'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "[][]" ]
    [ "${lines[1]}" = 0 ]
}

@test "the Go module cache of the host is used, not one under the HOME of the box" {
    GOMODCACHE="$BATS_TEST_TMPDIR/mods" box "$P" -- sh -c 'echo "$GOMODCACHE"'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "$BATS_TEST_TMPDIR/mods" ]
}

@test "the command has a process group of its own, not group 0" {
    box "$P" -- sh -c 'ps -o pgid= -p $$ | tr -d " "; ps -o pgid= -p 1 | tr -d " "'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" -gt 0 ]
    [ "${lines[0]}" != "${lines[1]}" ]
}

@test "places outside a seat place, links and bad log names are refused without running" {
    mkdir -p "$R/.work/other" "$BATS_TEST_TMPDIR/out"
    ln -s "$BATS_TEST_TMPDIR/out" "$R/.work/cmd1_ashigaru2"
    ln -s "$BATS_TEST_TMPDIR/out/log" "$P/run_box.log"
    for bad in "$BATS_TEST_TMPDIR/out" "$R/.work/other" "$R" "$R/.work/cmd1_ashigaru2" "$P/../other"; do
        box "$bad" -- sh -c 'echo ran'
        [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
    done
    box "$P" -- sh -c 'echo ran'
    [ "$status" -eq 2 ]
    box "$R/.work/cmd1_ashigaru2" -- sh -c 'echo ran'
    [[ "$output" == *"置き場の路に symlink"* ]]
    box --log ../x "$P" -- sh -c 'echo ran'
    [ "$status" -eq 2 ]
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/out")" ]
}

@test "not enough free memory: it does not start" {
    box --mem 900000 "$P" -- sh -c 'echo ran'
    [ "$status" -eq 2 ]
    [[ "$output" == *"空きメモリ"* ]]
    [[ "$output" != *ran ]]
}

@test "a command that does not exist: one run_box line and 127" {
    run -127 timeout 60 bash "$TOOL" --mem 256 --size 64 "$P" -- no-such-command-541
    [[ "$output" == *"命令を打てない: no-such-command-541"* ]]
    [[ "$output" == *"run_box: rc=127 peak_mem_MB="* ]]
    [[ "$output" != *Traceback* ]]
}

@test "a command stopped by a signal gives 128 plus its number" {
    box "$P" -- python3 -c 'import signal; signal.raise_signal(signal.SIGTERM)'
    [ "$status" -eq 143 ]
}

@test "shared anonymous memory counts toward the limit" {
    box --mem 64 "$P" -- python3 -c '
import mmap, time
m = mmap.mmap(-1, 200 * 1048576)
for i in range(0, len(m), 4096):
    m[i] = 1
time.sleep(30)
print("survived")'
    [ "$status" -eq 137 ]
    [[ "$output" != *survived* ]]
}

@test "a mapped file in /dev/shm is counted once, not twice" {
    box --mem 90 "$P" -- python3 -c '
import mmap, time
with open("/dev/shm/f", "w+b") as f:
    f.write(b"1" * (50 * 1048576))
    f.flush()
    m = mmap.mmap(f.fileno(), 0)
    sum(m[i] for i in range(0, len(m), 4096))
    time.sleep(1)
print("done")'
    [ "$status" -eq 0 ]
    [[ "$output" == *done* ]]
}

# 網と HOME の隠しは、組んだ bwrap の引数の字で見る (--print-args は何も走らせない。作り物の HOME だけを使う)
print_args() { # HOME=$h で引数を出し、$args に 1 行にまとめる
    h="$(realpath "$BATS_TEST_TMPDIR")/home"
    mkdir -p "$h/.ssh" "$h/.config/gh" "$h/.claude" "$h/.local" "$h/go" "$h/mods" "$h/other"
    HOME="$h" GOMODCACHE="$h/mods" box --print-args "$P" -- touch "$P/ran"
    [ "$status" -eq 0 ]
    args=" $(printf '%s ' "${lines[@]}")"
}

@test "--print-args only prints: the command does not run and no log is made" {
    print_args
    [ ! -e "$P/ran" ]
    [ ! -e "$P/run_box.log" ]
    [ "${lines[0]}" = --die-with-parent ]
}

@test "bwrap is told to cut the network" {
    print_args
    [[ "$args" == *" --unshare-net "* ]]
}

@test "bwrap is told to show HOME as empty, and to give back only what is needed, read-only" {
    print_args
    [[ "$args" == *" --tmpfs $h "* ]] || { echo "HOME is not emptied"; return 1; }
    [[ "$args" == *" --remount-ro $h "* ]]
    # HOME の下を指す bind を全部拾う。戻すのは .local と Go の module の置き場だけ (この repo は HOME の外)
    back=""
    for ((i = 0; i < ${#lines[@]}; i++)); do
        case "${lines[i]}" in
        --*bind*) [[ "${lines[i + 1]}" == "$h"* ]] && back="$back ${lines[i]}:${lines[i + 1]#"$h"}" ;;
        esac
    done
    [[ "$back" == " --ro-bind:/.local --ro-bind:/mods"* ]] || { echo "given back: $back"; return 1; }
    [[ "$back" != *ssh* && "$back" != *config* && "$back" != *claude* && "$back" != *other* ]]
    # HOME を空にするのは、書ける置き場の bind より前
    [[ "${args%%" --bind $P "*}" == *" --tmpfs $h "* ]]
}
