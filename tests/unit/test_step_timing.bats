#!/usr/bin/env bats
# test_step_timing.bats — cmd_484: 出陣の段の刻(lib/step_timing.sh)の試験

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    LIB="$PROJECT_ROOT/lib/step_timing.sh"
    SHUTSUJIN="$PROJECT_ROOT/shutsujin_departure.sh"
    TEST_TMP="$(mktemp -d)"
}

teardown() {
    rm -rf "$TEST_TMP"
}

@test "段ごとに「始め」と「終わり」が 1 行ずつ、刻 TAB 始め|終わり TAB 名 で出る(画面には何も出さぬ)" {
    run bash -c 'set -e; source "$1"; timing_init "$2/t"; timing_step "STEP 1 a"; timing_step "STEP 2 b"; timing_end; timing_end' _ "$LIB" "$TEST_TMP"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    local file
    file=("$TEST_TMP"/t/*.tsv)
    [[ "$(basename "${file[0]}")" =~ ^[0-9]{8}_[0-9]{6}\.tsv$ ]]
    cat "${file[0]}"
    [ "$(cut -f2,3 "${file[0]}")" = "$(printf '始め\tSTEP 1 a\n終わり\tSTEP 1 a\n始め\tSTEP 2 b\n終わり\tSTEP 2 b')" ]
    [ "$(awk -F'\t' '$1 !~ /^[0-9]+\.[0-9]+$/ || NF != 3' "${file[0]}" | wc -l)" -eq 0 ]
    [ "$(cut -f1 "${file[0]}" | sort -c 2>&1)" = "" ]
}

@test "置き場が作れぬ時は 1 行だけ知らせ、set -e でも先へ進む" {
    : > "$TEST_TMP/notdir"
    run bash -c 'set -e; source "$1"; timing_init "$2/notdir/t"; timing_step a; timing_step b; timing_end; echo DONE' _ "$LIB" "$TEST_TMP"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" == *"段の刻を書けぬ"* ]]
    [ "${lines[1]}" = "DONE" ]
}

@test "途中で書けなくなっても 1 行だけ知らせて先へ進む" {
    run bash -c 'set -e; source "$1"; timing_init "$2/t"; timing_step a; TIMING_FILE="$2/t"; timing_step b; timing_step c; timing_end; echo DONE' _ "$LIB" "$TEST_TMP"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" == *"段の刻を書けぬ"* ]]
    [ "${lines[1]}" = "DONE" ]
}

@test "shutsujin_departure.sh の全 STEP に刻があり、attach の exec の前に終わりを書く" {
    local name
    for name in "STEP 0 " "STEP 1 " "STEP 1.5 " "STEP 2 " "STEP 3 " "STEP 3.5 " "STEP 4 " "STEP 5 " \
        "STEP 5.1 " "STEP 6 " "STEP 6.5 指示書" "STEP 6.5 依存" "STEP 6.55 " "STEP 6.6 " "STEP 6.6.5 " \
        "STEP 6.7.5 " "STEP 6.8 " "STEP 6.9 " "STEP 7 " "STEP 8 " "STEP 8.5 " "STEP 9 "; do
        [ "$(grep -cE "^[[:space:]]*timing_step \"${name}" "$SHUTSUJIN")" -eq 1 ] || { echo "no timing for $name"; return 1; }
    done
    run grep -B1 -E '^[[:space:]]*exec tmux attach-session -t shogun$' "$SHUTSUJIN"
    [[ "${lines[0]}" == *timing_end* ]]
}

@test "logs/shutsujin_timing/ は git で追われぬ" {
    run git -C "$PROJECT_ROOT" check-ignore -v logs/shutsujin_timing/20260101_000000.tsv
    echo "$output"
    [ "$status" -eq 0 ]
}
