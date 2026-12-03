#!/usr/bin/env bats

# Tests for scripts/push_notice.sh (cmd_279: push 待ちの知らせを、知らせるべき時だけ1行出す)
# cmd_315(殿の命 2026-11-30): peak-sim の push は不要=既定の repo は本陣だけ。複数 repo の数え方は
# PUSH_NOTICE_REPOS で渡す口(試験では2つ目に『別repo』を渡す)で確かめ、既定に peak-sim が無いことは末尾の試験で確かめる。
# 本物の状態・本物の repo は触らない: 使い捨ての git repo を BATS_TEST_TMPDIR に作り、
# origin/main の ref は `git update-ref` で動かして作る(送り出し=push の操作は打たぬ)。

setup() {
  export SCRIPT="${PUSH_NOTICE_SCRIPT_UNDER_TEST:-$BATS_TEST_DIRNAME/../../scripts/push_notice.sh}"
  export PUSH_NOTICE_STATE="$BATS_TEST_TMPDIR/state/push_notice_state.txt"
  export PUSH_NOTICE_TODAY="2026-11-15"
  unset PUSH_NOTICE_LIMIT
  # the counting tests below treat every repo as one the Lord pushes; fleet-pushed wording is tested at the end
  export PUSH_NOTICE_SELF_REPOS=""
  A="$BATS_TEST_TMPDIR/repo_a"
  B="$BATS_TEST_TMPDIR/repo_b"
  mkrepo "$A"
  mkrepo "$B"
  export PUSH_NOTICE_REPOS="本陣=$A 別repo=$B"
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
  [ "$output" = "push 待ち: 本陣 3 本・別repo 7 本" ]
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
  [ "$output" = "push 待ち: 本陣 2 本・別repo 0 本" ]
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
  [ "$output" = "push 待ち: 本陣 51 本・別repo 0 本(50 本超: 本陣)" ]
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
  [[ "$output" == *"(50 本超: 別repo)"* ]]
  fake_push "$B"
  run bash "$SCRIPT"
  [ -z "$output" ]
  commits "$B" 51
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"別repo 51 本(50 本超: 別repo)"* ]]
}

@test "(b) 本陣と 別repo は別々に数える(片方を知らせても、もう片方が超えたら出る)" {
  seed_today
  commits "$A" 51
  run bash "$SCRIPT"
  [[ "$output" == *"(50 本超: 本陣)"* ]]
  commits "$B" 51
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"(50 本超: 別repo)"* ]]
  [[ "$output" != *"(50 本超: 本陣"* ]]
}

@test "(a)(b) が同時でも1行だけ出る" {
  commits "$B" 60
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ "$output" = "push 待ち: 本陣 0 本・別repo 60 本(50 本超: 別repo)" ]
}

@test "初めの状態: 本日の (a) 済み・別repo の超えも知らせ済みなら、222 本のままでは何も出ない" {
  commits "$A" 8
  commits "$B" 222
  seed_today 別repo
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # 翌日の初回は (a) が出るが、超えの注記は付かない(知らせ済みゆえ)
  PUSH_NOTICE_TODAY="2026-11-16" run bash "$SCRIPT"
  [ "$output" = "push 待ち: 本陣 8 本・別repo 222 本" ]
}

@test "状態は会話の外(ファイル)にある: 別プロセスからでも二重に知らせない" {
  commits "$B" 60
  run bash "$SCRIPT"
  [ -n "$output" ]
  [ -f "$PUSH_NOTICE_STATE" ]
  grep -q '^daily 2026-11-15$' "$PUSH_NOTICE_STATE"
  grep -q '^over 別repo$' "$PUSH_NOTICE_STATE"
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
  [ "$output" = "push 待ち: 本陣 3 本・別repo 0 本(2 本超: 本陣)" ]
}

@test "origin/main が無い repo は警告して外し、取れる repo だけで判定する" {
  git -C "$B" update-ref -d refs/remotes/origin/main
  commits "$A" 2
  run bash -c 'bash "$1" 2>"$2"' _ "$SCRIPT" "$BATS_TEST_TMPDIR/err"
  [ "$status" -eq 0 ]
  [ "$output" = "push 待ち: 本陣 2 本" ]
  grep -q "別repo の未 push 数が取れぬ" "$BATS_TEST_TMPDIR/err"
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

@test "既定の repo は本陣だけ: PUSH_NOTICE_REPOS を渡さねば peak-sim は数えず、知らせの行にも出ない(cmd_315)" {
  # スクリプトを使い捨ての木(<tmp>/scripts/)へ写し、その親(=既定の本陣)を使い捨ての repo にする
  local T="$BATS_TEST_TMPDIR/default_root"
  mkrepo "$T"
  mkdir -p "$T/scripts"
  cp "$SCRIPT" "$T/scripts/push_notice.sh"
  commits "$T" 4
  run env -u PUSH_NOTICE_REPOS -u PUSH_NOTICE_SELF_REPOS bash "$T/scripts/push_notice.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "陣が押す未 push: 本陣 4 本(self_push.sh で押す・殿の push は不要)" ]
  [[ "$output" != *peak-sim* ]]
  # status の表示にも peak-sim は出ない
  run env -u PUSH_NOTICE_REPOS bash "$T/scripts/push_notice.sh" status
  [ "$status" -eq 0 ]
  [[ "$output" == *"本陣: 4 本"* ]]
  [[ "$output" != *peak-sim* ]]
}

@test "既定の repo の定義に peak-sim が無い(cmd_315・殿の命 2026-11-30)" {
  run bash -c 'grep -E "^REPOS=" "$1"' _ "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *peak-sim* ]]
}

@test "fleet-pushed repo only: the line never asks the Lord to push" {
  unset PUSH_NOTICE_SELF_REPOS
  export PUSH_NOTICE_REPOS="本陣=$A"
  commits "$A" 3
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "陣が押す未 push: 本陣 3 本(self_push.sh で押す・殿の push は不要)" ]
  [[ "$output" != *"push 待ち"* ]]
}

@test "mixed repos: the Lord's part and the fleet's part stay apart on one line" {
  unset PUSH_NOTICE_SELF_REPOS
  commits "$A" 3
  commits "$B" 7
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ "$output" = "push 待ち: 別repo 7 本。陣が押す未 push: 本陣 3 本(self_push.sh で押す・殿の push は不要)" ]
}

@test "fleet-pushed repo over the limit: reported once, still without asking the Lord" {
  unset PUSH_NOTICE_SELF_REPOS
  export PUSH_NOTICE_REPOS="本陣=$A"
  seed_today
  commits "$A" 51
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "陣が押す未 push: 本陣 51 本(self_push.sh で押す・殿の push は不要)(50 本超: 本陣)" ]
  run bash "$SCRIPT"
  [ -z "$output" ]
}
