#!/usr/bin/env bats
# test_slack_bridge.bats — cmd_556 部品 A(scripts/slack_bridge.py) 偽の刻の試験
# 本物の Slack にはつながない(SLACK_TEST=1・127.0.0.1 の偽の Slack だけ)。ntfy は偽物。
# 1 つの場面 = 1 つの process。
setup() {
    HARNESS="$BATS_TEST_DIRNAME/../helpers/slack_bridge_harness.py"
    export SLACK_TEST=1 NTFY_DRY_RUN=1
    export SLACK_STATE_DIR="$BATS_TEST_TMPDIR/state" SLACK_QUEUE_DIR="$BATS_TEST_TMPDIR/queue"
}

scenario() {
    run timeout 60 python3 -B "$HARNESS" "$BATS_TEST_TMPDIR/w" "$1"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "読み: 24 時間で 4 回(起きた時と 6 時間ごと)・短い間隔の読みが無い" {
    scenario idle24
}

@test "上限: つなぎ直し 1 時間 60 回でも読みは内・最後の文は必ず読む" {
    scenario flap
}

@test "取りこぼし: つなぎ直しの間と停止の間の 3 種類の文を 1 度ずつ拾う" {
    scenario three_kinds
}

@test "取りこぼし: 10 日止まった後は広く読み、知らせる" {
    scenario long_stop
}

@test "取りこぼし: 読みが途中で失敗した回は印を進めない・Retry-After を守る" {
    scenario half_read
}

@test "二重: 合図と読みの両方で同じ番号の accept・渡すのは 1 度" {
    scenario duplicates
}

@test "渡し残し: 控えに残った文は旗が off になった後も渡し切る(Slack への呼び 0)" {
    scenario drain_off
}

@test "読み直し: 知っている文も省かず accept に渡す(直しに気づくのは B)" {
    scenario known_again
}

@test "読み直し: 切れている間に直された古い投稿も accept に届く" {
    scenario edited_offline
}

@test "status: 段の確かめの欄(latest_reply・echo・つなぎ直し・受け取りの印の失敗)" {
    scenario status_fields
}

@test "受け取りの印: 渡した殿の文だけ・失敗しても渡した事は変えない" {
    scenario reactions
}

@test "落ち: accept の前" {
    scenario crash:before_accept
}

@test "落ち: accept の後・返事の前" {
    scenario crash:after_accept
}

@test "落ち: 返事を返す時" {
    scenario crash:before_ack
}

@test "落ち: drain の前" {
    scenario crash:before_drain
}

@test "落ち: inbox に書いた後・渡した印の前" {
    scenario crash:after_inbox
}

@test "落ち: 読みの accept の途中" {
    scenario crash:read_between
}

@test "落ち: 10 日の停止の後の読みの accept の途中" {
    scenario crash:read_between_long
}

@test "落ち: 読みの後・印を書く前" {
    scenario crash:read_before_mark
}

@test "落ち: 印を書いた後" {
    scenario crash:read_after_mark
}

@test "控えに書けなければ受け取りの返事をしない" {
    scenario accept_error
}

@test "止まり(ア): ping の途切れ → つなぎ直し → 10 分で ntfy 1 通 → 直ったら 1 通" {
    scenario stall_ping
}

@test "止まり: 作り直しても戻らなければ process ごと起き直す(1 日 3 回まで)" {
    scenario stall_restart
}

@test "止まり: ntfy が出せない間は「知らせた」にしない" {
    scenario stall_down
}

@test "止まり(イ): 送った文の合図が 120 秒戻らない" {
    scenario stall_echo
}

@test "止まり(イ): 自分の合図を 1 度も受けていない間は判じない" {
    scenario stall_echo_never_seen
}

@test "止まり(ウ): つながっていた間の文に合図が無かった" {
    scenario stall_missed
}

@test "接続用の鍵: 知らないつなぎが続けば知らせる・前の残りでは鳴らない" {
    scenario extra_connection
}

@test "旗 off: Slack への呼び 0・60 秒以内に閉じる・on で起こし直し不要" {
    scenario off_zero
}

@test "旗 off: 読みの途中でも呼びを止める" {
    scenario off_while_reading
}

@test "鍵なし: Slack への呼び 0" {
    scenario no_keys
}

@test "初めて: 前の文は渡さず件数を 1 度知らせる" {
    scenario first_time
}

@test "印が失われても控えの最後から読む" {
    scenario lost_state
}

@test "読みが失敗し続ける: 印を進めない・180 秒に 1 回まで・知らせる" {
    scenario read_fail
}

@test "送りの回り: 10 秒ごとに has_pending(off の間は 60 秒ごと)・失敗は間を空けて・旗 off の間は子も呼びも 0" {
    scenario send_loop
}

@test "公式の部品が読めない: 受けだけ止め、送りは続ける" {
    scenario no_sdk
}

@test "記録に本文・番号・鍵・URL が無い" {
    scenario records
}

@test "読み 1 回あたりの呼びの数(開いた用件 0〜5 × 変わったスレッド 0/3/30・7 日分 260 件)" {
    scenario table
}

@test "送る部品が読めない: send が on なら 1 日 1 度知らせ、間を空けて読み直す" {
    scenario post_missing
}

@test "送る部品が後で読めなくなる: 子の失敗の時に知らせる" {
    scenario post_broken_later
}

@test "出せなかった知らせ: 7 日超の停止は出せるまで残る" {
    scenario owed_gap
}

@test "出せなかった知らせ: 30 分に 1 回への落としは出せるまで残る" {
    scenario owed_degraded
}

@test "出せなかった知らせ: 読めない範囲は出せるまで残る" {
    scenario owed_limited
}

@test "状態が壊れ控えが空: 初めてと扱い、前の文は指示にしない" {
    scenario broken_state_empty
}

@test "例外の字に URL と鍵が混じっても記録に出ない" {
    scenario secret_errors
}

@test "送りの鍵だけ(2 つ)でも送りは動き、受けは始めない" {
    scenario send_only_keys
}

@test "送った直後の張り替え: 止まりと判じない" {
    scenario echo_across_swap
}

@test "印は読みで進める: 合図で受けた番号では進めない" {
    scenario mark_by_read_only
}

@test "つないだ直後と読みの直前の文は、合図が無いと数えない" {
    scenario missed_margins
}

@test "止まりの知らせは 1 日 3 通まで" {
    scenario stall_daily_limit
}

@test "送りが黙って止まる: post-pending が 10 分落ち続けたら知らせ、通れば数え直す" {
    scenario send_stuck_post
}

@test "送りが黙って止まる: has_pending が 10 分失敗し続けたら知らせる(send が on の時だけ)" {
    scenario send_stuck_check
}

@test "送りのふだんの形(夜の保留・上限の残り・1 件の断り・値 4)では知らせない" {
    scenario send_quiet
}

@test "出せなかった知らせ: 接続用の鍵の疑いは出せるまで残る" {
    scenario owed_extra_conn
}

@test "起きた直後の読み: 送る部品を先に読み、開いた用件の古いスレッドの返事を拾う" {
    scenario load_at_start
}

@test "受けの鍵: 利用者・場所・会話の番号が 1 つでも欠ければ受けを始めない" {
    scenario keys_missing
}

@test "時計が戻った直後も読み直す" {
    scenario clock_back
}

@test "時計が戻る: 旗の off と on がふだんと同じ秒で効く" {
    scenario clock_back_flags
}

@test "時計が戻る: 送りと渡しが止まらない" {
    scenario clock_back_send
}

@test "時計が戻る: 張り直しの待ちが止まらない" {
    scenario clock_back_connect
}

@test "時計が戻る: 知らないつなぎの確かめ直しが止まらない" {
    scenario clock_back_extra
}

@test "時計が戻る: 定期の読み・ntfy・送る部品の次の試しが止まらない" {
    scenario clock_back_retry
}

@test "時計が戻る: 公式の部品の次の試しが止まらない" {
    scenario clock_back_sdk
}

@test "時計が進む: 知らせや読みがまとめて何度も出ない" {
    scenario clock_forward
}
