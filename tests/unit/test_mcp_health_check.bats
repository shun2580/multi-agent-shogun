#!/usr/bin/env bats
# test_mcp_health_check.bats — cmd_484: STEP 6.9 の固定 10 秒待ちを見回しに替えた試験
# tmux は PATH に置いた偽物。script は試験の dir へ写して走らせる(log も試験の dir に出る)。

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    SHUTSUJIN="$PROJECT_ROOT/shutsujin_departure.sh"
    TEST_TMP="$(mktemp -d)"
    mkdir -p "$TEST_TMP/scripts" "$TEST_TMP/bin" "$TEST_TMP/logs"
    cp "$PROJECT_ROOT/scripts/mcp_health_check.sh" "$TEST_TMP/scripts/"
    cat > "$TEST_TMP/bin/tmux" <<'FAKE'
#!/usr/bin/env bash
# pane 0 だけ。CLI の種類は $FAKE_CLI、画面は $FAKE_DIR/screen
case "$1" in
    has-session) exit 0 ;;
    list-panes) echo 0 ;;
    display-message) case "$*" in *@agent_cli*) echo "$FAKE_CLI" ;; *) echo ashigaru1 ;; esac ;;
    capture-pane) cat "$FAKE_DIR/screen" ;;
esac
FAKE
    chmod +x "$TEST_TMP/bin/tmux"
    export FAKE_DIR="$TEST_TMP" FAKE_CLI=codex MCP_CHECK_INTERVAL=0.2
    PATH="$TEST_TMP/bin:$PATH"
    : > "$TEST_TMP/screen"
}

teardown() {
    rm -rf "$TEST_TMP"
}

check() {
    run bash "$TEST_TMP/scripts/mcp_health_check.sh" "$@"
    echo "$output"
}

@test "codex の pane が無ければ、--wait 10 でも待たずに通る" {
    export FAKE_CLI=claude
    local t0=$SECONDS
    check --wait 10
    [ "$status" -eq 0 ]
    [[ "$output" == *"(0 checked)"* ]]
    [ $((SECONDS - t0)) -lt 3 ]
}

@test "codex が起きておれば待たずに通る" {
    echo '? for shortcuts' > "$TEST_TMP/screen"
    local t0=$SECONDS
    check --wait 10
    [ "$status" -eq 0 ]
    [ $((SECONDS - t0)) -lt 3 ]
}

@test "後から起きた codex は、上限の前に通る" {
    ( sleep 1; echo '90% context left' > "$TEST_TMP/screen" ) &
    local t0=$SECONDS
    check --wait 10
    wait
    [ "$status" -eq 0 ]
    [ $((SECONDS - t0)) -lt 6 ]
}

@test "MCP の失敗が出れば 1(待ち切らぬ)" {
    echo 'MCP startup interrupted' > "$TEST_TMP/screen"
    local t0=$SECONDS
    check --wait 10
    [ "$status" -eq 1 ]
    [ $((SECONDS - t0)) -lt 3 ]
    [ "$(grep -c 'NG - MCP' "$TEST_TMP/logs/mcp_health.log")" -eq 1 ]
}

@test "上限まで起動を確かめられねば 2(黙って正常とせぬ)" {
    check --wait 2
    [ "$status" -eq 2 ]
    [[ "$output" == *"not confirmed within 2s"* ]]
}

@test "--wait なしは従来どおり 1 回見て 0" {
    check
    [ "$status" -eq 0 ]
}

# STEP 6.9 の塊を抜き出し、set -e で走らせる(健全性の script は終了コードだけの偽物)
run_step_69() {
    sed -n '/timing_step "STEP 6.9 /,/timing_step "STEP 7 /p' "$SHUTSUJIN" | sed '1d;$d' > "$TEST_TMP/step69.sh"
    [ -s "$TEST_TMP/step69.sh" ]
    printf 'echo fake-check "$@"\nexit %s\n' "$1" > "$TEST_TMP/scripts/mcp_health_check.sh"
    cat > "$TEST_TMP/drive.sh" <<'DRIVE'
set -e
SCRIPT_DIR="$1"
log_info() { echo "INFO $1"; }
log_success() { echo "OK $1"; }
log_war() { echo "WAR $1"; }
source "$SCRIPT_DIR/step69.sh"
echo DONE
DRIVE
    run bash "$TEST_TMP/drive.sh" "$TEST_TMP"
    echo "$output"
}

@test "STEP 6.9: 0 は全正常・1 は失敗・2 は判定不能を出し、どれも陣立ては続く(固定の sleep 10 は無い)" {
    run_step_69 0
    [ "$status" -eq 0 ]
    [[ "$output" == *"fake-check --wait 10"*"OK "*"全正常"*"DONE" ]]
    run_step_69 1
    [ "$status" -eq 0 ]
    [[ "$output" == *"WAR "*"MCP初期化失敗"*"DONE" ]]
    run_step_69 2
    [ "$status" -eq 0 ]
    [[ "$output" == *"WAR "*"判定不能"*"DONE" ]]
    run grep -nE '^[[:space:]]*sleep 10$' "$SHUTSUJIN"
    [ "$status" -ne 0 ]
}
