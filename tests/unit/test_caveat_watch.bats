#!/usr/bin/env bats
# test_caveat_watch.bats — tests for scripts/caveat_watch.py (the weekly look at the list of put-off items)
#
# A root of its own with a fake inbox_write.sh: nothing is sent and the real list is never read.
# Run: bats tests/unit/test_caveat_watch.bats
# 2026-12-28 is a Monday (week 2026-W53), 2027-01-04 the next Monday.

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="${CAVEAT_WATCH_UNDER_TEST:-$REPO/scripts/caveat_watch.py}"
    export CAVEAT_WATCH_ROOT="$BATS_TEST_TMPDIR/root"
    unset CAVEAT_WATCH_SETTINGS
    LEDGER="$CAVEAT_WATCH_ROOT/mandate/open_caveats.md"
    SENT="$BATS_TEST_TMPDIR/sent"
    mkdir -p "$CAVEAT_WATCH_ROOT/mandate" "$CAVEAT_WATCH_ROOT/config" "$CAVEAT_WATCH_ROOT/scripts"
    printf 'features:\n  caveat_review: on\n' > "$CAVEAT_WATCH_ROOT/config/settings.yaml"
    cat > "$CAVEAT_WATCH_ROOT/scripts/inbox_write.sh" <<EOF
rc=\$(cat "$BATS_TEST_TMPDIR/send_rc" 2>/dev/null || echo 0)
[ "\$rc" = 0 ] || exit "\$rc"
printf '=== to=%s type=%s from=%s\n%s\n' "\$1" "\$3" "\$4" "\$2" >> "$SENT"
EOF
}

run_on() { run python3 -I "$TOOL" --today "$1"; }
sends() { if [ -f "$SENT" ]; then grep -c '^=== ' "$SENT"; else echo 0; fi; }
ledger() { printf '%s\n' "$@" > "$LEDGER"; }

@test "flag off or absent: nothing is read, written or sent" {
    ledger '- 控え 2026-01-01 測った cmd_1: a'
    cp "$LEDGER" "$BATS_TEST_TMPDIR/before"
    local body
    for body in 'features:\n  caveat_review: off\n' 'features:\n' 'features:\n  caveat_review: yes\n' 'other:\n  caveat_review: on\n'; do
        printf "$body" > "$CAVEAT_WATCH_ROOT/config/settings.yaml"
        run_on 2026-12-29
        [ "$status" -eq 0 ]
    done
    [ "$(sends)" = 0 ]
    [ ! -e "$CAVEAT_WATCH_ROOT/logs" ]
    cmp "$LEDGER" "$BATS_TEST_TMPDIR/before"
}

@test "one message a week to the karo: not twice on a day nor in a week, again after Monday" {
    ledger '- 控え 2026-12-28 測った cmd_546: a'
    run_on 2026-12-29
    [ "$status" -eq 0 ]
    [ "$(sends)" = 1 ]
    grep -q '^=== to=karo type=caveat_review from=caveat_watch$' "$SENT"
    grep -q '開いている控えは 1 件' "$SENT"
    run_on 2026-12-29
    run_on 2027-01-03          # Sunday of the same week
    [ "$(sends)" = 1 ]
    run_on 2027-01-04          # Monday
    [ "$(sends)" = 2 ]
}

@test "weeks with nothing running are made up by one message on the next day that runs" {
    ledger '- 控え 2027-01-20 測った cmd_546: a'
    run_on 2026-12-29
    run_on 2027-01-27
    [ "$(sends)" = 2 ]
    run_on 2027-01-28
    [ "$(sends)" = 2 ]
}

@test "30 days: day 29 stays open, day 30 is closed with the date and the reason, the line is kept" {
    ledger '- 控え 2026-12-06 見立て cmd_546: day29' '- 控え 2026-12-05 測った cmd_546: day30'
    run_on 2027-01-04
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$LEDGER")" = '- 控え 2026-12-06 見立て cmd_546: day29' ]
    [ "$(sed -n 2p "$LEDGER")" = '- 閉じた 2026-12-05 測った cmd_546: day30 [閉 2027-01-04 対応しない: 30 日動かず]' ]
    [ "$(wc -l < "$LEDGER")" -eq 2 ]
    grep -q '開いている控えは 1 件' "$SENT"
    grep -q '閉じた行は 1 件' "$SENT"
    grep -q '2 行目: 2026-12-05 測った cmd_546: day30' "$SENT"
}

@test "the newest [動き] counts: a moved line is not closed, an old movement does not save it" {
    ledger '- 控え 2026-10-01 測った cmd_1: moved [動き 2026-11-01 直す] [動き 2026-12-20 直す]' \
           '- 控え 2026-10-01 測った cmd_1: stale [動き 2026-11-01 直す]'
    run_on 2026-12-29
    grep -q '^- 控え .*: moved ' "$LEDGER"
    grep -q '^- 閉じた .*: stale .*\[閉 2026-12-29 対応しない: 30 日動かず\]$' "$LEDGER"
}

@test "lines that reach 30 days before the next look are listed beforehand" {
    ledger '- 控え 2026-12-06 測った cmd_1: soon' '- 控え 2026-12-28 測った cmd_1: fresh'
    run_on 2026-12-29
    grep -q '30 日になる行は 1 件' "$SENT"
    grep -q '1 行目: 2026-12-06 測った cmd_1: soon' "$SENT"
    ! grep -q '2 行目' "$SENT" || false
}

@test "closed lines and lines of the old form are not counted and not touched" {
    printf '%s\n' '# 残り物' '- 2026-12-07 cmd_395 / old item' '- 2026-10-01 本陣 控え(cmd_1): old form' \
        '- 閉じた 2026-10-01 測った cmd_1: done [閉 2026-10-05 直した: subtask_1a]' > "$LEDGER"
    cp "$LEDGER" "$BATS_TEST_TMPDIR/before"
    run_on 2027-06-01
    [ "$status" -eq 0 ]
    cmp "$LEDGER" "$BATS_TEST_TMPDIR/before"
    grep -q '開いている控えは 0 件' "$SENT"
    grep -q '閉じた行は 0 件' "$SENT"
}

@test "a line closed by the tool is told once, not again the next week" {
    ledger '- 控え 2026-10-01 測った cmd_1: gone'
    run_on 2026-12-29
    run_on 2027-01-04
    [ "$(grep -c '閉じた行は 1 件' "$SENT")" = 1 ]
    [ "$(grep -c '閉じた行は 0 件' "$SENT")" = 1 ]
}

@test "a line in a broken form is named and never closed" {
    ledger '- 控え 2026-10-01 cmd_1: no measure' '- 控え 2026-13-01 測った cmd_1: no such day' \
           '- 控え 2026-10-01 測った cmd_1: bad move [動き 2026-02-30 x]'
    cp "$LEDGER" "$BATS_TEST_TMPDIR/before"
    run_on 2026-12-29
    cmp "$LEDGER" "$BATS_TEST_TMPDIR/before"
    grep -q '形の崩れた行が 3 件.*1・2・3 行目' "$SENT"
}

@test "the list cannot be read: the karo is told once a day, and the week is looked at when it can" {
    printf '\xff\xfe broken\n' > "$LEDGER"
    run_on 2026-12-29
    [ "$status" -eq 0 ]
    run_on 2026-12-29
    [ "$(sends)" = 1 ]
    grep -q '読めない(UnicodeDecodeError)' "$SENT"
    run_on 2026-12-30
    [ "$(sends)" = 2 ]
    ledger '- 控え 2026-12-30 測った cmd_1: a'
    run_on 2026-12-31
    [ "$(sends)" = 3 ]
    grep -q '開いている控えは 1 件' "$SENT"
}

@test "the list is missing: told, not silent" {
    run_on 2026-12-29
    [ "$status" -eq 0 ]
    grep -q '読めない(FileNotFoundError)' "$SENT"
}

@test "a message that cannot be sent ends 1 and is sent later, still naming what was closed" {
    ledger '- 控え 2026-10-01 測った cmd_1: gone'
    echo 1 > "$BATS_TEST_TMPDIR/send_rc"
    run_on 2026-12-29
    [ "$status" -eq 1 ]
    [ "$(sends)" = 0 ]
    echo 0 > "$BATS_TEST_TMPDIR/send_rc"
    run_on 2026-12-30
    [ "$status" -eq 0 ]
    grep -q '閉じた行は 1 件' "$SENT"
}

@test "the week cannot be noted: nothing is sent (it would be sent again every day)" {
    ledger '- 控え 2026-12-28 測った cmd_1: a'
    mkdir -p "$CAVEAT_WATCH_ROOT/logs/caveat_watch/week"
    run_on 2026-12-29
    [ "$status" -eq 1 ]
    [ "$(sends)" = 0 ]
}

@test "closing keeps the other lines byte for byte, the line endings and the mode" {
    printf -- '# head\r\n- 控え 2026-10-01 測った cmd_1: crlf\r\n- old line' > "$LEDGER"
    chmod 640 "$LEDGER"
    run_on 2026-12-29
    printf -- '# head\r\n- 閉じた 2026-10-01 測った cmd_1: crlf [閉 2026-12-29 対応しない: 30 日動かず]\r\n- old line' > "$BATS_TEST_TMPDIR/want"
    cmp "$LEDGER" "$BATS_TEST_TMPDIR/want"
    [ "$(stat -c %a "$LEDGER")" = 640 ]
    [ "$(ls -A "$CAVEAT_WATCH_ROOT/mandate")" = open_caveats.md ]
}

@test "a line written between the read and the replace is kept" {
    ledger '- 控え 2026-10-01 測った cmd_1: gone'
    local other='- 控え 2026-12-29 測った cmd_1: written meanwhile'
    # another hand adds a line right after the tool has written its new copy, before it replaces the list
    cat > "$BATS_TEST_TMPDIR/meanwhile.py" <<EOF
import os, runpy, sys
_real, done = os.fsync, []
def fsync(fd):
    _real(fd)
    if not done:
        done.append(1)
        with open("$LEDGER", "a", encoding="utf-8") as f:
            f.write("$other\\n")
os.fsync = fsync
sys.argv = ["$TOOL", "--today", "2026-12-29"]
runpy.run_path("$TOOL", run_name="__main__")
EOF
    run python3 -I "$BATS_TEST_TMPDIR/meanwhile.py"
    [ "$status" -eq 0 ]
    [ "$(sed -n 2p "$LEDGER")" = "$other" ]
    grep -q '^- 閉じた .*: gone ' "$LEDGER"
    grep -q '開いている控えは 1 件' "$SENT"
}

@test "a long list is cut short and the message holds no backtick" {
    local i
    for i in $(seq 1 20); do printf -- '- 控え 2026-10-01 測った cmd_1: item %s `x` %0100d\n' "$i" 0; done > "$LEDGER"
    run_on 2026-12-29
    grep -q '閉じた行は 20 件' "$SENT"
    grep -q 'ほか 5 件' "$SENT"
    ! grep -q '`' "$SENT" || false
    [ "$(wc -L < "$SENT")" -lt 260 ]
}

@test "bad arguments end 2" {
    run python3 -I "$TOOL" --today 2026-99-99
    [ "$status" -eq 2 ]
    run python3 -I "$TOOL" --force
    [ "$status" -eq 2 ]
}
