#!/usr/bin/env bats

# 殿への字の様式の検査: scripts/lord_reports.sh append (cmd_422・殿の決め factory115 ②)
# 3 行以内・2 行目が在る・400 字以内・古風な言い回し無し・陣の内の略語無し。外れれば台帳に書かず exit 1 と ERROR: の 1 行。
# 本物の台帳は触らぬ: LORD_REPORTS_FILE を $BATS_TEST_TMPDIR の下にする。ntfy は送らぬ(append は ntfy を呼ばぬ)。

setup() {
  export LORD_REPORTS_FILE="$BATS_TEST_TMPDIR/queue/lord_reports.yaml"
  SCRIPT="$BATS_TEST_DIRNAME/../../scripts/lord_reports.sh"
}

# put <kind> <本文> — append して status と出力(stdout+stderr)を run に残す
put() {
  local extra=""
  [ "$1" = decision ] && extra="--contracts= --stage=other"
  run bash -c 'printf "%s\n" "$2" | bash "$0" append --cmd=cmd_t --kind="$1" $3 2>&1' "$SCRIPT" "$1" "$2" "$extra"
}

ok() {
  put "${2:-result}" "$1"
  [ "$status" -eq 0 ] || { echo "拒まれた: $output"; false; }
  [[ "$output" =~ ^lr_[0-9]{8}_[0-9]{6}_[0-9]{4}$ ]]
}

# ng <本文> <出力に含む字> [kind] — exit 1・ERROR: の 1 行だけ・台帳を作らぬ
ng() {
  put "${3:-result}" "$1"
  [ "$status" -eq 1 ] || { echo "status=$status output=$output"; false; }
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ]
  [[ "$output" == "ERROR: "* ]]
  [[ "$output" == *"$2"* ]] || { echo "出力に「$2」が無い: $output"; false; }
  [ ! -e "$LORD_REPORTS_FILE" ]
}

# --------------------------------------------------------------- 行数

@test "3 行の本文は通る(1 行目=済んだこと・2 行目=頼み・3 行目=急ぎか)" {
  ok $'設定の直しが済みました。\nなし\n急ぎではありません。止まっている物もありません。'
}

@test "2 行(頼みが「なし」)も通る・空行は数えぬ" {
  ok $'設定の直しが済みました。\nなし'
  ok $'設定の直しが済みました。\n\n  \nなし\n\n急ぎではありません。'
}

@test "4 行は拒む(行数の決まり)" {
  ng $'1 行目\n2 行目\n3 行目\n4 行目' "3 行以内"
}

@test "2 行目が無い(1 行だけ)は拒む・空白だけの 2 行目も拒む" {
  ng $'設定の直しが済みました。' "2 行目"
  ng $'設定の直しが済みました。\n   \n' "2 行目"
}

# --------------------------------------------------------------- 400 字

@test "400 字は通る・401 字は拒む(前後の空白は数えず・改行は 1 字)" {
  line1="$(python3 -c 'print("あ" * 200)')"
  # 200 + 改行 1 + 199 = 400
  ok "$line1"$'\n'"$(python3 -c 'print("い" * 199)')"
  rm -f "$LORD_REPORTS_FILE"
  ng "$line1"$'\n'"$(python3 -c 'print("い" * 200)')" "400 字以内"
}

# --------------------------------------------------------------- 古風な言い回し

@test "ござる系は拒む" {
  ng $'済んだ。\nなし\n急ぎではござらぬ。' "古風な言い回し"
  ng $'済んだ。\n殿の御裁可を仰ぎとうござる' "ござる"
  ng $'済んだ。\nなし\n止まってござった。' "ござった"
}

@test "候(文末・読点の前)は拒む" {
  ng $'済んだ。\n確認いたし候。' "候"
  ng $'済んだ。\nなし\n以上にて候' "候"
  ng $'済んだ。\n確かめ候、よろしく。' "候"
}

@test "文末と読点の前の「ぬ」は拒む" {
  ng $'済んだ。\nなし\n動かぬ。' "動かぬ"
  ng $'済んだ。\n知らぬ、と言う。' "知らぬ"
  ng $'済んだ。\nなし\n急ぎではありませぬ' "ませぬ"
}

@test "その他の古風な言い回し(ておる・ゆえ・たし・べし・られよ・仕った・御意)は拒む" {
  ng $'済んだ。\n止まっておる。' "ておる"
  ng $'済んだ。\n壊れたゆえ直した。' "ゆえ"
  ng $'済んだ。\n確かめられたし。' "たし"
  ng $'済んだ。\n早く直すべし。' "べし"
  ng $'済んだ。\nお確かめられよ。' "られよ"
  ng $'済んだ。\n直し仕った。' "仕った"
  ng $'済んだ。\n御意。' "御意"
}

@test "decision でも同じ(2 行目の頼みに選択肢を収める・古風な字は拒む)" {
  ok $'設定の変更案が出ています。\nAかBを選んでください(おすすめはA。理由は費用が少ないため)。\n決まるまで公開が止まっています。' decision
  rm -f "$LORD_REPORTS_FILE"
  ng $'設定の変更案が出ておる。\nなし' "ておる" decision
}

# --------------------------------------------------------------- 普通の語は通す

@test "普通の語(必ず・ぬいぐるみ・気候・天候・候補・死ぬ・いぬ・あたし・わたし・ゆえん)は通る" {
  ok $'必ず直しました。ぬいぐるみの件ではありません。\n気候と天候の話もなし。候補は 2 つあります。\n死ぬほど急ぎではありません。いぬの散歩です。あたしとわたしの話。ゆえんは不明。'
}

@test "普通の語(丁寧な「ございます」「おります」・読点の前でない「ぬ」・「たしかめ」)は通る" {
  ok $'ありがとうございます。確認しております。\nなし\nたしかめました。ぬるいお湯を足しました。'
}

# --------------------------------------------------------------- 陣の内の略語

@test "陣の内の略語(座り・三照らし・照らしの結果・6 つの N・段階 N・内部番号)は拒む" {
  ng $'済んだ。\n端末の座りをお願いします。' "座り"
  ng $'済んだ。\n三照らしの結果は良好です。' "三照らし"
  ng $'済んだ。\n審と照らしの結果は良好です。' "照らしの"
  ng $'済んだ。\n6 つの 3 に当たります。' "6 つの 3"
  ng $'済んだ。\n段階 9 が終わりました。' "段階 9"
  ng $'済んだ。\nS-95 の件です。' "S-95"
  ng $'済んだ。\nfactory115 の件です。' "factory115"
  ng $'済んだ。\nD003 に当たります。' "D003"
}

@test "略語でない語(座る・基準に照らして・2 段階・cmd の番号)は通る" {
  ok $'済んだ。\n基準に照らして確かめました。2 段階で進めます。\ncmd_422(平易な報告の形への改め)は完了です。'
}

# --------------------------------------------------------------- 除外(lr の id・path・URL・commit の hash)

@test "lr の id・file の path・URL・commit の hash は略語・古風に数えぬ" {
  ok $'済んだ。詳細は queue/reports/座り_三照らし_候.md を見てください。\nlr_20261209_130000_1234 の返事をお願いします。\nhttps://github.com/x/y/compare/abcdef1...0123abc/座り も見てください(commit 0123abc9)。'
}

@test "英字・数字の後に空白なしで続く日本語は path と見なさず拒む(cmd_422の座りが済んだ/次へ)" {
  ng $'済んだ。\ncmd_422の座りが済んだ/次へ進みます。' "座り"
}

@test "英字・記号の後に空白なしで続く日本語は path と見なさず拒む(PR#7の照らしの結果は可/否)" {
  ng $'済んだ。\nPR#7の照らしの結果は可/否です。' "照らしの"
}

@test "path の中に古風な字があっても path は検めぬ・path の外の古風な字は拒む" {
  ok $'済んだ。\ndocs/factory/候補ぬ.md を見てください。'
  rm -f "$LORD_REPORTS_FILE"
  ng $'済んだ。\ndocs/x.md を見てください。止まってござる。' "ござる"
}

# --------------------------------------------------------------- 書かぬこと・既存の件

@test "拒んだ時は台帳に何も足さず・既存の台帳を変えず・id を出さぬ" {
  ok $'一つ目。\nなし'
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/before"
  put result $'済んだ。\nなし\n動かぬ。'
  [ "$status" -eq 1 ]
  [[ "$output" != lr_* ]]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/before"
}

@test "台帳に既にある古い様式の件は書き換えず、unread も今までどおり出る" {
  mkdir -p "$(dirname "$LORD_REPORTS_FILE")"
  cat > "$LORD_REPORTS_FILE" <<'EOF'
reports:
- id: lr_20261101_100000_0001
  cmd: cmd_old
  kind: result
  status: unread
  created_at: '2026-11-01T10:00:00+09:00'
  told_at: ''
  body: |
    結論: 古い様式の件でござる。
    変わったもの: a
    検証: b
    座りの件
EOF
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/before"
  put result $'済んだ。\nなし\n動かぬ。'
  [ "$status" -eq 1 ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/before"
  run bash "$SCRIPT" unread
  [ "$status" -eq 0 ]
  [[ "$output" == *"古い様式の件でござる"* ]]
  run bash "$SCRIPT" told lr_20261101_100000_0001
  [ "$status" -eq 0 ]
}

@test "使い方の誤り(--kind 欠け)は今までどおり exit 2(様式の検査より先)" {
  run bash -c "printf '動かぬ。\n' | bash '$SCRIPT' append --cmd=c"
  [ "$status" -eq 2 ]
  [[ "$output" != *"ERROR:"* ]]
}
