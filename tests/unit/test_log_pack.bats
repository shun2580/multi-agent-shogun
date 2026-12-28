#!/usr/bin/env bats
# cmd_541: scripts/log_pack.py packs cleanup records older than 7 days, and the daily run calls it behind features.log_pack.

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    R="$BATS_TEST_TMPDIR/r"
    W="$R/logs/work_gc"
    F="$R/logs/finished_copies"
    mkdir -p "$R/scripts" "$R/config" "$W" "$F" "$R/queue/reports"
    cp "$REPO/scripts/log_pack.py" "$REPO/scripts/work_gc_boot.sh" "$R/scripts/"
    export LOG_PACK_ROOT="$R"
    # ten newer names in each dir, so that the files under test are not among the newest ten
    local i
    for i in 0 1 2 3 4 5 6 7 8 9; do
        printf 'new\n' >"$W/20990101_00000$i.tsv"
        printf 'new\n' >"$F/20990101_00000$i.tsv"
    done
}

# mk <path> [days old]
mk() {
    printf '# rec %s\na\tb\tc\n' "${1##*/}" >"$1"
    touch -d "${2:-20} days ago" "$1"
}
pack() { python3 -I -B "$R/scripts/log_pack.py"; }
old() { mk "$W/20200101_000000.tsv"; }
kept() { [ -f "$1" ] && [ ! -e "$1.gz" ]; }

@test "an old record is packed: the same bytes are in the .gz, with the same time, and the original is gone" {
    old
    mk "$F/20200102_000000_77.tsv"
    cp -p "$W/20200101_000000.tsv" "$BATS_TEST_TMPDIR/orig"
    run pack
    [ "$status" -eq 0 ]
    [ ! -e "$W/20200101_000000.tsv" ]
    [ ! -e "$F/20200102_000000_77.tsv" ]
    gzip -dc "$W/20200101_000000.tsv.gz" | cmp - "$BATS_TEST_TMPDIR/orig"
    [ "$(stat -c %Y "$W/20200101_000000.tsv.gz")" = "$(stat -c %Y "$BATS_TEST_TMPDIR/orig")" ]
    [ -z "$(find "$R/logs" -name '*.tmp.*')" ]
    grep -q 'log_pack: 固めた 2 個' "$W/log_pack.log"
}

@test "a record written within 7 days, today included, is left alone" {
    mk "$W/20200101_000000.tsv" 0
    mk "$W/20200101_000001.tsv" 6
    mk "$W/$(date +%Y%m%d)_000000.tsv" 20
    run pack
    [ "$status" -eq 0 ]
    kept "$W/20200101_000000.tsv"
    kept "$W/20200101_000001.tsv"
    kept "$W/$(date +%Y%m%d)_000000.tsv"
}

@test "names of another shape are left alone" {
    local n
    for n in state.tsv archive_20200101_000000.tsv 20200101_000000.err.log settle.log 20200101_000000.tsv.bak x20200101_000000.tsv; do
        mk "$W/$n"
        mk "$F/$n"
    done
    run pack
    [ "$status" -eq 0 ]
    [ -z "$(find "$R/logs" -name '*.gz')" ]
    [ -f "$F/state.tsv" ]
}

@test "links and files with two names are left alone" {
    mk "$BATS_TEST_TMPDIR/outside"
    ln -s "$BATS_TEST_TMPDIR/outside" "$W/20200101_000000.tsv"
    mk "$W/20200101_000001.tsv"
    ln "$W/20200101_000001.tsv" "$BATS_TEST_TMPDIR/second_name"
    run pack
    [ "$status" -eq 0 ]
    [ -L "$W/20200101_000000.tsv" ]
    [ -z "$(find "$R/logs" -name '*.gz')" ]
}

@test "the newest ten records of a dir stay readable however old they are" {
    old
    # a clock far ahead, so that the 2099 names are old as well
    LOG_PACK_NOW="$(date -d 2100-01-01 +%s)" run pack
    [ "$status" -eq 0 ]
    [ -f "$W/20200101_000000.tsv.gz" ]
    [ "$(find "$W" -name '2099*.tsv' | wc -l)" -eq 10 ]
    [ "$(find "$F" -name '2099*.tsv' | wc -l)" -eq 10 ]
}

@test "a record that a process holds open is left alone" {
    old
    exec 5<"$W/20200101_000000.tsv"
    run pack
    exec 5<&-
    [ "$status" -eq 0 ]
    kept "$W/20200101_000000.tsv"
}

@test "when open files cannot be counted, nothing is done" {
    old
    mkdir "$BATS_TEST_TMPDIR/noproc"
    LOG_PACK_PROC="$BATS_TEST_TMPDIR/noproc" run pack
    [ "$status" -eq 1 ]
    kept "$W/20200101_000000.tsv"
    grep -q '数えられない' "$W/log_pack.log"
}

@test "the number of files of one run is limited, oldest first" {
    old
    mk "$W/20200101_000001.tsv"
    LOG_PACK_MAX_FILES=1 run pack
    [ "$status" -eq 0 ]
    [ -f "$W/20200101_000000.tsv.gz" ]
    kept "$W/20200101_000001.tsv"
    grep -q '数の上限 1' "$W/log_pack.log"
}

@test "the time of one run is limited" {
    old
    LOG_PACK_MAX_SECONDS=0 run pack
    [ "$status" -eq 0 ]
    kept "$W/20200101_000000.tsv"
    grep -q '時間の上限' "$W/log_pack.log"
}

@test "a record over the size limit is left and named" {
    old
    LOG_PACK_MAX_BYTES=1 run pack
    kept "$W/20200101_000000.tsv"
    grep -q '大きすぎる' "$W/log_pack.log"
}

# run log_pack with gzip.compress replaced by the python expression $1 (real = the true function, d = the bytes)
pack_with() {
    python3 -B -c "
import gzip, sys
sys.path.insert(0, '$R/scripts')
import log_pack
real = gzip.compress
gzip.compress = lambda d, level=6: $1
sys.exit(log_pack.run())
"
}

@test "a packed file that does not open to the same SHA-256 keeps the original and leaves no .gz" {
    old
    run pack_with "real(d[:-1], level)"
    [ "$status" -eq 1 ]
    kept "$W/20200101_000000.tsv"
    [ -z "$(find "$R/logs" -name '*.tmp.*')" ]
    grep -q '固められない.*合わない' "$W/log_pack.log"
}

@test "a record that changes while it is packed is kept" {
    old
    run pack_with "(open('$W/20200101_000000.tsv', 'a').write('more\\\\n'), real(d, level))[1]"
    [ "$status" -eq 1 ]
    [ -f "$W/20200101_000000.tsv" ]
    grep -q '書き換わった' "$W/log_pack.log"
}

@test "a record that is opened while it is packed is kept" {
    old
    run pack_with "(globals().setdefault('held', open('$W/20200101_000000.tsv')), real(d, level))[1]"
    [ "$status" -eq 1 ]
    [ -f "$W/20200101_000000.tsv" ]
    grep -q '開かれた' "$W/log_pack.log"
}

@test "a .gz of the same name with other bytes is not written over, and the original stays" {
    old
    printf 'other\n' | gzip >"$W/20200101_000000.tsv.gz"
    run pack
    [ "$status" -eq 1 ]
    [ -f "$W/20200101_000000.tsv" ]
    [ "$(gzip -dc "$W/20200101_000000.tsv.gz")" = other ]
}

@test "a list that a gunshi pass mark points to stays as it is" {
    mk "$F/20200101_000000.tsv"
    printf 'qa_decision: pass\nlist: logs/finished_copies/20200101_000000.tsv\n' >"$R/queue/reports/finished_copies_pass_1.yaml"
    run pack
    [ "$status" -eq 0 ]
    kept "$F/20200101_000000.tsv"
}

@test "a record that a report names is packed and its new name is written down" {
    old
    printf 'evidence: logs/work_gc/20200101_000000.tsv\n' >"$R/queue/reports/r.yaml"
    run pack
    [ -f "$W/20200101_000000.tsv.gz" ]
    grep -q '中身は .gz.*logs/work_gc/20200101_000000.tsv.gz' "$W/log_pack.log"
}

boot() {
    WORK_GC_STAMP="$BATS_TEST_TMPDIR/stamp" WORK_GC_TODAY=2026-03-01 WORK_GC_SCRIPT="$BATS_TEST_TMPDIR/gc.sh" \
        bash "$R/scripts/work_gc_boot.sh" --daily
}
flags() { { printf 'features:\n'; printf '  %s\n' "$@"; } >"$R/config/settings.yaml"; }

@test "boot --daily: without features.log_pack nothing is packed" {
    old
    printf 'echo ran\n' >"$BATS_TEST_TMPDIR/gc.sh"
    flags 'kept_copies: on'
    run boot
    [ "$status" -eq 0 ]
    kept "$W/20200101_000000.tsv"
    flags 'log_pack: off'
    run boot
    kept "$W/20200101_000000.tsv"
}

@test "boot --daily: log_pack alone packs and stamps the day" {
    old
    flags 'log_pack: on'
    run boot
    [ "$status" -eq 0 ]
    [ -f "$W/20200101_000000.tsv.gz" ]
    [ "$(cat "$BATS_TEST_TMPDIR/stamp")" = 2026-03-01 ]
}

@test "boot --daily: after the sweep, records are packed" {
    old
    printf 'echo ran\n' >"$BATS_TEST_TMPDIR/gc.sh"
    flags 'kept_copies: on' 'log_pack: on'
    run boot
    [ "$status" -eq 0 ]
    [[ "$output" == *ran* ]]
    [ -f "$W/20200101_000000.tsv.gz" ]
}

@test "boot --daily: a failure of the packing does not stop the daily run" {
    old
    flags 'log_pack: on'
    mkdir "$BATS_TEST_TMPDIR/noproc"
    LOG_PACK_PROC="$BATS_TEST_TMPDIR/noproc" run boot
    [ "$status" -eq 0 ]
    [[ "$output" == *固める段に失敗* ]]
    [ "$(cat "$BATS_TEST_TMPDIR/stamp")" = 2026-03-01 ]
}

@test "a log dir that is a link to another dir is not packed: the files there keep their names and SHA-256" {
    local out="$BATS_TEST_TMPDIR/outside_logs"
    mkdir "$out"
    local i
    for i in 0 1 2 3 4 5 6 7 8 9; do
        printf 'new\n' >"$out/20990101_00000$i.tsv"
    done
    mk "$out/20200101_000000.tsv"
    mk "$out/20200101_000001.tsv"
    mv "$W" "$BATS_TEST_TMPDIR/real_work_gc"
    ln -s "$out" "$W"
    sha256sum "$out/20200101_000000.tsv" "$out/20200101_000001.tsv" >"$BATS_TEST_TMPDIR/before"
    run pack
    [ "$status" -eq 0 ]
    sha256sum "$out/20200101_000000.tsv" "$out/20200101_000001.tsv" >"$BATS_TEST_TMPDIR/after"
    cmp "$BATS_TEST_TMPDIR/before" "$BATS_TEST_TMPDIR/after"
    [ -f "$out/20200101_000000.tsv" ] && [ -f "$out/20200101_000001.tsv" ]
    [ -z "$(find "$out" -name '*.gz')" ]
    [ -L "$W" ]
}
