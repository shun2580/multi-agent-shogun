#!/usr/bin/env bats

# Tests for scripts/push_notice.sh (cmd_279: push 待ちの知らせを、知らせるべき時だけ1行出す)
# 本物の状態・本物の repo は触らない: 使い捨ての git repo を BATS_TEST_TMPDIR に作り、
# origin/main の ref は `git update-ref` で動かして作る(送り出し=push の操作は打たぬ)。

setup() {
  export SCRIPT="${PUSH_NOTICE_SCRIPT_UNDER_TEST:-$BATS_TEST_DIRNAME/../../scripts/push_notice.sh}"
  export PUSH_NOTICE_STATE="$BATS_TEST_TMPDIR/state/push_notice_state.txt"
  export PUSH_NOTICE_TODAY="2026-11-15"
  unset PUSH_NOTICE_LIMIT
  A="$BATS_TEST_TMPDIR/repo_a"
  B="$BATS_TEST_TMPDIR/repo_b"
  mkrepo "$A"
  mkrepo "$B"
  export PUSH_NOTICE_REPOS="本陣=$A peak-sim=$B"
}

# mkrepo <path>: main に初期 commit を1つ置き、origin/main をそこへ向ける(未 push = 0)
mkrepo() {
  git init -q -b main "$1"
  git -C "$1" config user.email t@example.invalid
  git -C "$1" config user.name t
  git -C "$1" commit -q --allow-empty -m "feat: base"
  git -C "$1" update-ref refs/remotes/origin/main "$(git -C "$1" rev-parse main)"
}

# commits <path> <n>: main に空 commit を n 個足す(未 push が n 増える)
commits() {
  local i
  for ((i = 0; i < $2; i++)); do git -C "$1" commit -q --allow-empty -m "feat: c$i"; done
}

# fake_push <path>: origin/main を main に追いつかせる(未 push = 0)。本物の push は打たぬ
fake_push() {
  git -C "$1" update-ref refs/remotes/origin/main "$(git -C "$1" rev-parse main)"
}

# seed_today [over]: 「今日の (a) は済み」の状態を置く
seed_today() {
  bash "$SCRIPT" seed --daily="$PUSH_NOTICE_TODAY" ${1:+--over="$1"}
}

@test "(a) その日の初回は1行出る(数は git の実数)" {
  commits "$A" 3
  commits "$B" 7
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "push 待ち: 本陣 3 本・peak-sim 7 本" ]
}

@test "(a) 同じ日の2回目は何も出ない" {
  commits "$A" 3
  run bash "$SCRIPT"
  [ -n "$output" ]
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "(a) 日が変われば再び1行出る(同じ日に戻れば出ない)" {
  commits "$A" 2
  run bash "$SCRIPT"
  [ -n "$output" ]
  PUSH_NOTICE_TODAY="2026-11-16" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "push 待ち: 本陣 2 本・peak-sim 0 本" ]
  PUSH_NOTICE_TODAY="2026-11-16" run bash "$SCRIPT"
  [ -z "$output" ]
}

@test "(b) 50 本ちょうどでは出ない・51 本を超えた最初の1回で出る" {
  seed_today
  commits "$A" 50
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  commits "$A" 1
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "push 待ち: 本陣 51 本・peak-sim 0 本(50 本超: 本陣)" ]
}

@test "(b) 超えたままの2回目は出ない(さらに本数が増えても出ない)" {
  seed_today
  commits "$B" 51
  run bash "$SCRIPT"
  [ -n "$output" ]
  run bash "$SCRIPT"
  [ -z "$output" ]
  commits "$B" 10
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "(b) push で数が戻った後に再び超えたら、また出る" {
  seed_today
  commits "$B" 51
  run bash "$SCRIPT"
  [[ "$output" == *"(50 本超: peak-sim)"* ]]
  fake_push "$B"
  run bash "$SCRIPT"
  [ -z "$output" ]
  commits "$B" 51
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"peak-sim 51 本(50 本超: peak-sim)"* ]]
}

@test "(b) 本陣と peak-sim は別々に数える(片方を知らせても、もう片方が超えたら出る)" {
  seed_today
  commits "$A" 51
  run bash "$SCRIPT"
  [[ "$output" == *"(50 本超: 本陣)"* ]]
  commits "$B" 51
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"(50 本超: peak-sim)"* ]]
  [[ "$output" != *"(50 本超: 本陣"* ]]
}

@test "(a)(b) が同時でも1行だけ出る" {
  commits "$B" 60
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ "$output" = "push 待ち: 本陣 0 本・peak-sim 60 本(50 本超: peak-sim)" ]
}

@test "初めの状態: 本日の (a) 済み・peak-sim の超えも知らせ済みなら、222 本のままでは何も出ない" {
  commits "$A" 8
  commits "$B" 222
  seed_today peak-sim
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # 翌日の初回は (a) が出るが、超えの注記は付かない(知らせ済みゆえ)
  PUSH_NOTICE_TODAY="2026-11-16" run bash "$SCRIPT"
  [ "$output" = "push 待ち: 本陣 8 本・peak-sim 222 本" ]
}

@test "状態は会話の外(ファイル)にある: 別プロセスからでも二重に知らせない" {
  commits "$B" 60
  run bash "$SCRIPT"
  [ -n "$output" ]
  [ -f "$PUSH_NOTICE_STATE" ]
  grep -q '^daily 2026-11-15$' "$PUSH_NOTICE_STATE"
  grep -q '^over peak-sim$' "$PUSH_NOTICE_STATE"
  run env -i PATH="$PATH" HOME="$HOME" PUSH_NOTICE_STATE="$PUSH_NOTICE_STATE" PUSH_NOTICE_TODAY="$PUSH_NOTICE_TODAY" PUSH_NOTICE_REPOS="$PUSH_NOTICE_REPOS" bash "$SCRIPT"
  [ -z "$output" ]
}

@test "status は状態を変えない" {
  commits "$A" 4
  run bash "$SCRIPT" status
  [ "$status" -eq 0 ]
  [[ "$output" == *"本陣: 4 本"* ]]
  [ ! -e "$PUSH_NOTICE_STATE" ]
  run bash "$SCRIPT"
  [ -n "$output" ]
}

@test "PUSH_NOTICE_LIMIT で閾値を変えられる(超えた時だけ)" {
  seed_today
  commits "$A" 3
  PUSH_NOTICE_LIMIT=2 run bash "$SCRIPT"
  [ "$output" = "push 待ち: 本陣 3 本・peak-sim 0 本(2 本超: 本陣)" ]
}

@test "origin/main が無い repo は警告して外し、取れる repo だけで判定する" {
  git -C "$B" update-ref -d refs/remotes/origin/main
  commits "$A" 2
  run bash -c 'bash "$1" 2>"$2"' _ "$SCRIPT" "$BATS_TEST_TMPDIR/err"
  [ "$status" -eq 0 ]
  [ "$output" = "push 待ち: 本陣 2 本" ]
  grep -q "peak-sim の未 push 数が取れぬ" "$BATS_TEST_TMPDIR/err"
}

@test "どの repo も数えられなければ exit 4(黙って知らせなしにしない)" {
  git -C "$A" update-ref -d refs/remotes/origin/main
  git -C "$B" update-ref -d refs/remotes/origin/main
  run bash "$SCRIPT"
  [ "$status" -eq 4 ]
}

@test "壊れた状態ファイルは書き換えず exit 3" {
  mkdir -p "$(dirname "$PUSH_NOTICE_STATE")"
  printf 'garbage line\n' >"$PUSH_NOTICE_STATE"
  run bash "$SCRIPT"
  [ "$status" -eq 3 ]
  [ "$(cat "$PUSH_NOTICE_STATE")" = "garbage line" ]
}

@test "使い方の誤りは exit 2" {
  run bash "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  run bash "$SCRIPT" seed
  [ "$status" -eq 2 ]
}

@test "試験は送り出しをしない: 実行後も origin/main の ref は試験が置いた所のまま" {
  commits "$B" 60
  before="$(git -C "$B" rev-parse origin/main)"
  run bash "$SCRIPT"
  [ "$(git -C "$B" rev-parse origin/main)" = "$before" ]
}
