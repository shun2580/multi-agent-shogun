#!/usr/bin/env bats
# test_slack_bridge_stall.bats — cmd_556 部品 A(scripts/slack_bridge.py) つながったまま黙る 3 つの形(偽の ws)
# 本物の Slack にはつながない(SLACK_TEST=1・127.0.0.1 の偽の Slack だけ)。ntfy は偽物。
# 公式の部品の環境が要る(.venv-slack か SLACK_VENV_DIR)。無ければ飛ばさず落ちる(bash scripts/slack_env_setup.sh)。
setup() {
    HARNESS="$BATS_TEST_DIRNAME/../helpers/slack_bridge_harness.py"
    export SLACK_TEST=1 NTFY_DRY_RUN=1
    export SLACK_STATE_DIR="$BATS_TEST_TMPDIR/state" SLACK_QUEUE_DIR="$BATS_TEST_TMPDIR/queue"
}

scenario() {
    run timeout 150 python3 -B "$HARNESS" "$BATS_TEST_TMPDIR/w" "$1"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "黙る(イ): 送った文の合図が来ない → つなぎ直し → ntfy 1 通" {
    scenario sock_stall_echo
}

@test "黙る(ア): ping に答えない → つなぎ直し → ntfy 1 通 → 直ったら 1 通" {
    scenario sock_stall_ping
}

@test "黙る(ウ): 読みで合図の無い文 → つなぎ直し → ntfy 1 通" {
    scenario sock_stall_missed
}
