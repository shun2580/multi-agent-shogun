#!/usr/bin/env bats
# test_volume_sweep_alert.bats — scripts/volume_sweep_alert.sh (cmd_485)
#
# 全て一時の root の下の偽の settings・表・板で動かす。本物の config・dashboard.md・~/.cache は読まない。

setup() {
    SCRIPT="$BATS_TEST_DIRNAME/../../scripts/volume_sweep_alert.sh"
    R="$BATS_TEST_TMPDIR/root"
    mkdir -p "$R/config" "$R/logs"
    export VOLUME_SWEEP_ALERT_ROOT="$R"
    export PEAK_SIM_LOG_DIR="$R/logs"
    T="$R/logs/volume-sweep.tsv"
    B="$R/dashboard.md"
    printf '# board\n最終更新: now\n\n## section\ntext\n' >"$B"
    cp "$B" "$R/board.orig"
    set_flag on
}

set_flag() { printf 'features:\n  volume_sweep_alert: %s\n' "$1" >"$R/config/settings.yaml"; }
row() { printf 'at\t%s\t%s\t%s\treason\n' "$1" "${3:-1.5GB}" "$2" >>"$T"; }
marks() { grep -c '^<!-- VOLUME_SWEEP_STATUS_START -->$' "$B" || true; }
untouched() { cmp "$B" "$R/board.orig"; }

@test "flag off: nothing is read or written, even with a failed row and a broken table" {
    set_flag off
    row peak-a-dbdata failed
    printf 'broken\n' >>"$T"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    untouched
}

@test "flag missing, empty, unknown, outside features, or no settings file: off" {
    row peak-a-dbdata failed
    for body in 'features:\n  work_gc: on\n' 'features:\n  volume_sweep_alert:\n' \
        'features:\n  volume_sweep_alert: yes\n' 'features:\n  work_gc: on\nother:\n  volume_sweep_alert: on\n' \
        'features:\n  # volume_sweep_alert: on\n'; do
        printf "$body" >"$R/config/settings.yaml"
        run bash "$SCRIPT"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
        untouched
    done
    mv "$R/config/settings.yaml" "$R/config/settings.gone"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    untouched
}

@test "a failed removal shows on one marked line under the last-update line, once, also when run twice" {
    row peak-a-dbdata failed
    bash "$SCRIPT"
    cp "$B" "$R/board.first"
    bash "$SCRIPT"
    cmp "$B" "$R/board.first"
    [ "$(marks)" -eq 1 ]
    [ "$(sed -n 3p "$B")" = '<!-- VOLUME_SWEEP_STATUS_START -->' ]
    [ "$(sed -n 4p "$B")" = "> 🚨 Docker volume の片づけ: 消せなかった 1 件: peak-a-dbdata (1.5GB) (表: $T)" ]
    [ "$(sed -n 5p "$B")" = '<!-- VOLUME_SWEEP_STATUS_END -->' ]
}

@test "needs-decision is counted too; kept, not-measurement and in-use are not; the latest row of a name wins" {
    row x_measure-dbdata needs-decision
    row sub_check_all not-measurement -
    row peak-b-dbdata kept
    row peak-c-dbdata in-use -
    row peak-d-dbdata failed 2GB
    row peak-e-dbdata failed
    row peak-e-dbdata removed
    bash "$SCRIPT"
    grep -q -F '消せなかった 1 件: peak-d-dbdata (2GB) / 決めが要る 1 件: x_measure-dbdata (1.5GB)' "$B"
    run grep -q -E 'sub_check_all|peak-b-dbdata|peak-c-dbdata|peak-e-dbdata' "$B"
    [ "$status" -eq 1 ]
}

@test "a later removal takes the block away and leaves the board as it was" {
    row peak-a-dbdata failed
    bash "$SCRIPT"
    [ "$(marks)" -eq 1 ]
    row peak-a-dbdata removed
    bash "$SCRIPT"
    untouched
}

@test "the block follows a change of the table and the other lines of the board stay" {
    row peak-a-dbdata failed
    bash "$SCRIPT"
    printf 'added later\n' >>"$B"
    row peak-b-dbdata failed
    bash "$SCRIPT"
    [ "$(marks)" -eq 1 ]
    grep -q '消せなかった 2 件: peak-a-dbdata (1.5GB), peak-b-dbdata (1.5GB)' "$B"
    grep -q '^added later$' "$B"
    grep -q '^## section$' "$B"
}

@test "a board with no last-update line: the block goes under the first line" {
    printf '# board\ntext\n' >"$B"
    row peak-a-dbdata failed
    bash "$SCRIPT"
    [ "$(sed -n 2p "$B")" = '<!-- VOLUME_SWEEP_STATUS_START -->' ]
    [ "$(sed -n 5p "$B")" = 'text' ]
}

@test "no table: silent, exit 0, the board is not touched (also a board that has a block)" {
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    untouched
    row peak-a-dbdata failed
    bash "$SCRIPT"
    cp "$B" "$R/board.first"
    mv "$T" "$T.gone"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    cmp "$B" "$R/board.first"
}

@test "a tab inside the reason (the last column) does not make the table unreadable" {
    printf 'at\tpeak-a-dbdata\t1GB\tfailed\tError:\tin use\n' >"$T"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -q '消せなかった 1 件: peak-a-dbdata (1GB)' "$B"
}

@test "an unreadable table (wrong columns, unknown action, a directory): one line, exit 1, board untouched" {
    row peak-a-dbdata failed
    printf 'not a row\n' >>"$T"
    run bash "$SCRIPT"
    [ "$status" -eq 1 ]
    [ "${#lines[@]}" -eq 1 ]
    untouched
    printf 'at\tpeak-a-dbdata\t1GB\texploded\treason\n' >"$T"
    run bash "$SCRIPT"
    [ "$status" -eq 1 ]
    [ "${#lines[@]}" -eq 1 ]
    untouched
    mv "$T" "$T.old"
    mkdir "$T"
    run bash "$SCRIPT"
    [ "$status" -eq 1 ]
    [ "${#lines[@]}" -eq 1 ]
    untouched
}

@test "broken markers on the board (a start with no end): not written, nothing is lost" {
    printf '# board\n<!-- VOLUME_SWEEP_STATUS_START -->\nkeep me\n' >"$B"
    cp "$B" "$R/board.orig"
    row peak-a-dbdata failed
    run bash "$SCRIPT"
    [ "$status" -eq 1 ]
    [ "${#lines[@]}" -eq 1 ]
    untouched
}

@test "the file mode of the board stays and no temporary file is left" {
    chmod 644 "$B"
    row peak-a-dbdata failed
    bash "$SCRIPT"
    [ "$(stat -c %a "$B")" = "644" ]
    [ -z "$(find "$R" -maxdepth 1 -name 'dashboard.md.*')" ]
}

@test "no board: quiet when there is nothing to show, one line and exit 1 when there is" {
    mv "$B" "$B.gone"
    row peak-a-dbdata removed
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    row peak-b-dbdata failed
    run bash "$SCRIPT"
    [ "$status" -eq 1 ]
    [ "${#lines[@]}" -eq 1 ]
    [ ! -e "$B" ]
}

@test "the table and the board can be given as two arguments; one argument is a usage error" {
    row peak-a-dbdata failed
    mv "$T" "$R/other.tsv"
    printf '# other\n' >"$R/other.md"
    bash "$SCRIPT" "$R/other.tsv" "$R/other.md"
    grep -q 'peak-a-dbdata' "$R/other.md"
    untouched
    run bash "$SCRIPT" "$R/other.tsv"
    [ "$status" -eq 2 ]
}

@test "a gone row settles a failed and a needs-decision name, and the block goes away" {
    cp "$R/dashboard.md" "$R/before.md"
    row peak-a-dbdata failed 1GB
    row peak-b-dbdata needs-decision 2GB
    bash "$SCRIPT"
    grep -q '消せなかった 1 件' "$R/dashboard.md"
    row peak-a-dbdata gone -
    bash "$SCRIPT"
    ! grep -q 'peak-a-dbdata' "$R/dashboard.md" || false
    grep -q 'peak-b-dbdata' "$R/dashboard.md"
    row peak-b-dbdata gone -
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    cmp "$R/dashboard.md" "$R/before.md"
}
