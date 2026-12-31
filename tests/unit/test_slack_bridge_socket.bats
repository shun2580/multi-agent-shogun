#!/usr/bin/env bats
# test_slack_bridge_socket.bats — cmd_556 部品 A(scripts/slack_bridge.py) 本体を process で起こす試験
# 本物の Slack にはつながない(SLACK_TEST=1・127.0.0.1 の偽の Slack だけ)。ntfy は偽物。
# 公式の部品の環境が要る(.venv-slack か SLACK_VENV_DIR)。無ければ飛ばさず落ちる(bash scripts/slack_env_setup.sh)。
setup() {
    HARNESS="$BATS_TEST_DIRNAME/../helpers/slack_bridge_harness.py"
    export SLACK_TEST=1 NTFY_DRY_RUN=1
    export SLACK_STATE_DIR="$BATS_TEST_TMPDIR/state" SLACK_QUEUE_DIR="$BATS_TEST_TMPDIR/queue"
}

scenario() {
    run timeout 90 python3 -B "$HARNESS" "$BATS_TEST_TMPDIR/w" "$1"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "つなぐ→読む・accept の後に返事・張り替え・予告なしの切れ・旗 off・SIGTERM・記録" {
    scenario sock_flow
}

@test "入れ替わり: 直した file はつなぎ直しの時に読み込む・戻らなければ process ごと起き直す" {
    scenario sock_restart
}

@test "旗 off の process: 呼び 0・status・once・1 つだけ・SIGTERM" {
    scenario proc_off
}

@test "once: 1 回だけ読む・boot は上限の内" {
    scenario proc_once
}

@test "部品が無い process: 知らせ 1 通・送りは続く" {
    scenario proc_no_sdk
}

@test "送る部品を壊した process: 知らせと記録が出て、直せば送りが戻る" {
    scenario proc_bad_post
}

@test "once: 渡し終えてから終わる・止まっていた知らせも出す" {
    scenario proc_once_drain
}

@test "回りが落ち続けたら知らせる" {
    scenario proc_tick_fail
}
