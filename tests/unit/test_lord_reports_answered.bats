#!/usr/bin/env bats

# 殿の返事待ち(🚨)の開き閉じ: scripts/lord_reports.sh の sweep / open / answered / migrate /
# append --close-on --supersedes / dashboard の塊 (cmd_420)
# 本物の台帳・inbox・dashboard は触らぬ: LORD_REPORTS_FILE を $BATS_TEST_TMPDIR の下にする
# (殿の文と dashboard は台帳の場所から辿る)。別の版を試すときは LORD_REPORTS_SH で指す。

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="${LORD_REPORTS_SH:-$ROOT/scripts/lord_reports.sh}"
  export LORD_REPORTS_FILE="$BATS_TEST_TMPDIR/queue/lord_reports.yaml"
  INBOX="$BATS_TEST_TMPDIR/queue/inbox/shogun.yaml"
  DASH="$BATS_TEST_TMPDIR/dashboard.md"
  mkdir -p "$BATS_TEST_TMPDIR/queue/inbox" "$BATS_TEST_TMPDIR/queue/archive"
  A=lr_20261208_100000_0001
  B=lr_20261208_100100_0002
  C=lr_20261208_100200_0003
}

lr() { bash "$SCRIPT" "$@"; }

# mk <id> <kind> [close_on|-] [answered_at] [body] — 台帳に 1 件足す。close_on が - なら 5 欄を持たぬ古い形
mk() {
  python3 -I - "$LORD_REPORTS_FILE" "$1" "$2" "${3--}" "${4:-}" "${5:-本文の一行目 $1}" <<'EOF'
import os, sys, yaml
p, rid, kind, close_on, at, body = sys.argv[1:]
d = yaml.safe_load(open(p)) if os.path.exists(p) else {"reports": []}
r = {"id": rid, "cmd": "cmd_test", "kind": kind, "status": "unread",
     "created_at": "2026-12-08T10:00:00+09:00", "told_at": ""}
if close_on != "-":
    r.update(close_on=close_on, answered_at=at, answered_by="", answer_source="", answer_note="")
r["body"] = body + "\n"
d["reports"].append(r)
yaml.safe_dump(d, open(p, "w"), allow_unicode=True, sort_keys=False)
EOF
}

# say <msg_id> <content> [from] [file] — 殿の文(既定)を 1 通足す
say() {
  python3 -I - "${4:-$INBOX}" "$1" "$2" "${3:-lord}" <<'EOF'
import os, sys, yaml
p, mid, content, sender = sys.argv[1:]
d = yaml.safe_load(open(p)) if os.path.exists(p) else {"messages": []}
d["messages"].append({"id": mid, "from": sender, "content": content, "via": "試験の印", "read": False,
                      "timestamp": "2026-12-08T11:00:00"})
yaml.safe_dump(d, open(p, "w"), allow_unicode=True, sort_keys=False)
EOF
}

field() {
  python3 -I - "$LORD_REPORTS_FILE" "$1" "$2" <<'EOF'
import sys, yaml
r = [x for x in yaml.safe_load(open(sys.argv[1]))["reports"] if x["id"] == sys.argv[2]][0]
print(r.get(sys.argv[3], "<欄なし>"))
EOF
}

open_ids() { lr open 2>/dev/null | cut -f1 | tr '\n' ' '; }

# closes <close_on> <本文> — 1 件の開きに 1 通を当て、閉じたら closed、開きのままなら open を出す
closes() {
  rm -f "$LORD_REPORTS_FILE" "$INBOX"
  mk "$A" decision "$1"
  say msg_1 "$2"
  lr sweep >/dev/null
  if [ -n "$(field "$A" answered_at)" ] && [ "$(field "$A" answered_at)" != "<欄なし>" ]; then
    echo closed
  else
    echo open
  fi
}

stamp() { stat -c '%y %i %s' "$1"; }

mkdash() {
  printf '# dash\n前の行  \n## 🚨 要対応\n<!-- lr-open:begin (lord_reports.sh が作る。手で書かぬ) -->\n古い塊\n<!-- lr-open:end -->\n### 記録(数えぬ)\n- ✅ 後の行\r\n末尾に改行なし' > "$DASH"
}

outside() { python3 -I - "$DASH" <<'EOF'
import sys
d = open(sys.argv[1], "rb").read()
b = d.index(b"<!-- lr-open:begin"); b = d.index(b"\n", b) + 1
e = d.index(b"<!-- lr-open:end -->")
sys.stdout.buffer.write(d[:b] + b"|" + d[e:])
EOF
}

# ------------------------------------------------------------ 自動の閉じ

@test "id 入りの殿の文で閉じ、文の id と印が残り open が 0 行" {
  mk "$A" decision answer
  say msg_x "$A への返事。A にする。"
  run lr open
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(field "$A" answered_by)" = lord_inbox ]
  [ "$(field "$A" answer_source)" = msg_x ]
  [ "$(field "$A" answer_note)" = 試験の印 ]
  [[ "$(field "$A" answered_at)" =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{2}:[0-9]{2}$ ]]
  [ "$(field "$A" status)" = unread ]
}

@test "id の無い殿の文では閉じぬ" {
  mk "$A" decision answer
  say msg_x "打った。済んだ。A にする。"
  lr sweep
  [ "$(open_ids)" = "$A " ]
}

@test "別の id・桁の欠け・台帳に無い id では閉じず ⚠ を出す(一致の 1 件だけ閉じる)" {
  mk "$A" decision answer
  mk "$B" decision answer
  say msg_x "$A は A。${B%_*} も A。lr_20990101_000000_9999 も。${B}9 も。x${B} も。"
  run lr sweep
  [ "$status" -eq 0 ]
  [[ "$output" == *"閉じた: $A / 文 msg_x"* ]]
  [[ "$output" == *"⚠ 閉じず(桁が欠ける): $B / 文 msg_x"* ]]
  [[ "$output" == *"⚠ 台帳に無い id: lr_20990101_000000_9999 / 文 msg_x"* ]]
  [ "$(open_ids)" = "$B " ]
}

@test "from が lord でない文の id では閉じぬ" {
  mk "$A" decision answer
  say msg_k "$A は済んだ" karo
  say msg_l "$A は済んだ" Lord
  lr sweep
  [ "$(open_ids)" = "$A " ]
}

@test "保留の行の id は閉じず ⚠ を出し、後の済みの文で閉じる(done)" {
  mk "$A" decision done
  say msg_105 "■ 殿の sudo($A)は殿の帰宅の後。待て。"
  run lr sweep
  [[ "$output" == *"⚠ 閉じず(保留の言): $A / 文 msg_105"* ]]
  [ "$(open_ids)" = "$A " ]
  say msg_108 "■ sudo($A): RESULT: PASS。sudo -k 済み。"
  lr sweep
  [ -z "$(open_ids)" ]
  [ "$(field "$A" answer_source)" = msg_108 ]
}

@test "result の id の入った文は台帳を byte で変えぬ" {
  mk "$A" result
  say msg_x "$A への返事。打った。"
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  run lr sweep
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
}

@test "退避(archive)にだけ在る文でも閉じる" {
  mk "$A" decision answer
  say msg_arc "$A は A" lord "$BATS_TEST_TMPDIR/queue/archive/inbox_shogun_20261208120000.yaml"
  lr sweep
  [ -z "$(open_ids)" ]
  [ "$(field "$A" answer_source)" = msg_arc ]
}

@test "pending を呼ぶと閉じ、stdout は id<TAB>epoch の行だけ" {
  mk "$A" decision answer
  mk "$B" decision done
  say msg_x "$A は A。lr_20990101_000000_9999。$B"
  out="$(lr pending 2>/dev/null)"
  [ "$(printf '%s\n' "$out" | wc -l)" -eq 2 ]
  [ -z "$(printf '%s\n' "$out" | grep -vE $'^lr_[0-9]{8}_[0-9]{6}_[0-9]{4}\t[0-9]+$' || true)" ]
  [ "$(field "$A" answered_by)" = lord_inbox ]
  [ -z "$(field "$B" answered_at)" ]
}

@test "unread と append の頭でも閉じる(append の stdout は id だけ)" {
  mk "$A" decision answer
  say msg_x "$A は A"
  run lr unread
  [[ "$output" == *"$A [decision] cmd_test"*"(答え済み)"* ]]
  mk "$B" decision answer
  say msg_y "$B は B"
  run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --cmd=c --kind=result"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^lr_[0-9]{8}_[0-9]{6}_[0-9]{4}$ ]]
  [ "$(field "$B" answered_by)" = lord_inbox ]
}

@test "2 度目の sweep は台帳を書かぬ・--dry-run は何も書かぬ" {
  mk "$A" decision answer
  say msg_x "$A は A"
  before="$(stamp "$LORD_REPORTS_FILE")"
  run lr sweep --dry-run
  [[ "$output" == *"閉じる(dry-run): $A / 文 msg_x"* ]]
  [ "$(stamp "$LORD_REPORTS_FILE")" = "$before" ]
  lr sweep
  after="$(stamp "$LORD_REPORTS_FILE")"
  [ "$after" != "$before" ]
  lr sweep
  lr pending
  [ "$(stamp "$LORD_REPORTS_FILE")" = "$after" ]
}

@test "壊れた inbox では閉じず、pending は従来どおりで unread に ⚠" {
  mk "$A" decision answer
  printf 'messages: [unclosed\n  - : :\n' > "$INBOX"
  out="$(lr pending 2>/dev/null)"
  [[ "$out" =~ ^${A}$'\t'[0-9]+$ ]]
  run lr pending
  [ "$status" -eq 0 ]
  run lr unread
  [ "$status" -eq 0 ]
  [[ "$output" == *"⚠ 殿の文を読めぬ"* ]]
  [ -z "$(field "$A" answered_at)" ]
}

@test "壊れた台帳は黙って閉じず exit 3 で byte のまま(open・sweep・answered・migrate・pending)" {
  printf 'reports: [unclosed\n  - : :\n' > "$LORD_REPORTS_FILE"
  say msg_x "$A は A"
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  mkdash
  cp "$DASH" "$BATS_TEST_TMPDIR/dash.orig"
  run lr open; [ "$status" -eq 3 ]
  run lr sweep; [ "$status" -eq 3 ]
  run lr pending; [ "$status" -eq 3 ]
  run lr answered "$A" --by=shogun --note=x; [ "$status" -eq 3 ]
  run lr migrate --before=2026-12-08T00:00:00+09:00; [ "$status" -eq 3 ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  cmp "$DASH" "$BATS_TEST_TMPDIR/dash.orig"
}

# ------------------------------------------------------------ close_on と言の一覧

@test "close_on の欠け・空・知らぬ値は done(id だけの文では閉じぬ)" {
  for v in - "" bogus Answer; do
    [ "$(closes "$v" "$A への返事。A にする。")" = open ]
  done
  mk "$B" decision -
  [[ "$(lr open 2>/dev/null)" == *$'\t'done$'\t'* ]]
}

@test "append: --close-on は省けば done・result に付ければ exit 2・知らぬ値は exit 2" {
  d="$(printf '済んだ。\nなし\n' | lr append --cmd=c --kind=decision --contracts= --stage=other)"
  [ "$(field "$d" close_on)" = done ]
  [ -z "$(field "$d" answered_at)" ]
  a="$(printf '済んだ。\nなし\n' | lr append --cmd=c --kind=decision --contracts= --stage=other --close-on=answer)"
  [ "$(field "$a" close_on)" = answer ]
  r="$(printf '済んだ。\nなし\n' | lr append --cmd=c --kind=result)"
  [ "$(field "$r" close_on)" = "<欄なし>" ]
  [ "$(field "$r" answered_at)" = "<欄なし>" ]
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --cmd=c --kind=result --close-on=done"
  [ "$status" -eq 2 ]
  run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --cmd=c --kind=decision --contracts= --stage=other --close-on=later"
  [ "$status" -eq 2 ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
}

@test "answer の件は id だけの文で閉じる" {
  [ "$(closes answer "$A への返事。A にする。")" = closed ]
}

@test "言の一覧は固定(保留 18・済み 9・否定の済みの正規表現 1)" {
  got="$(python3 -I - "$SCRIPT" <<'EOF'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
for name in ("HOLD_WORDS", "DONE_WORDS"):
    body = re.search(name + r" = \((.*?)\)\n", t, re.S).group(1)
    print("|".join(re.findall(r'"([^"]*)"', body)))
print(re.search(r'^NEG_DONE_PATTERN = r"([^"]*)"$', t, re.M).group(1))
EOF
)"
  [ "$got" = "待て|待ち|待つ|帰宅の後|帰宅後|後で|後ほど|保留|まだ|未だ|打っておらぬ|済んでおらぬ|済みとしない|済み としない|済みとせぬ|済み とせぬ|この後に|この後。
打った|打ち済み|済んだ|済み|入れた|付けた|押した|Import した|据えた
済み[\s　]*[とに][\s　]*(?:は[\s　]*)?(?:しない|せぬ|せず|しません)" ]
}

@test "保留の言はどれも、id の行に在れば answer も done も閉じぬ(済みの言と並んでも)" {
  for w in 待て 待ち 待つ 帰宅の後 帰宅後 後で 後ほど 保留 まだ 未だ 打っておらぬ 済んでおらぬ 済みとしない "済み としない" 済みとせぬ "済み とせぬ" この後に この後。; do
    [ "$(closes answer "$A は $w")" = open ] || { echo "answer: $w"; false; }
    [ "$(closes done "$A は打った。残りは $w")" = open ] || { echo "done: $w"; false; }
  done
}

@test "done: 済みの言はどれも、id の行に在れば閉じる" {
  for w in 打った 打ち済み 済んだ 済み 入れた 付けた 押した "Import した" 据えた; do
    [ "$(closes done "■ 手の件($A): $w。")" = closed ] || { echo "$w"; false; }
  done
}

@test "done: id だけ・言の無い返事・条件の形(打ったら/済み次第/未済み)では閉じぬ" {
  for t in "$A" "$A への返事。A(今当てる)。" "$A は打ったら知らせる" "$A は済んだら言う" "$A は打ったなら教えよ" \
           "$A は済み次第" "$A は未済み" "$A は夜に打つ"; do
    [ "$(closes done "$t")" = open ] || { echo "$t"; false; }
  done
  closes done "$A は打ったら知らせる" >/dev/null
  run lr sweep
  [[ "$output" == *"⚠ 閉じず(済みの言なし): $A / 文 msg_1"* ]]
}

@test "done: 別の行の済みの言では閉じぬ(見出しの形でない文)" {
  [ "$(closes done "$A の件。
別の件は打った。")" = open ]
  [ "$(closes done "■ $A の件。
■ 別の件は打った。")" = open ]
}

@test "見出しの名指し: id が 1 つ・返事の行・保留なし・最初の ■ の塊に済み、で閉じる" {
  [ "$(closes done "殿の命。$A への返事。
■ #1 に approved を画面で付けた(20:19 頃)。
■ 作りへ進めよ。")" = closed ]
}

@test "見出しの名指し: 条件が 1 つでも欠ければ閉じぬ" {
  # lr の id が 2 つ(どの件の済みか割れる)
  [ "$(closes done "$A・$B への返事。
■ 座りの前半は済んだ。")" = open ]
  [ "$(closes done "$A への返事。
■ 付けた。
■ ${B%_*} は別。")" = open ]
  # 文のどこかに保留の言
  [ "$(closes done "$A への返事。
■ 1 つ目は Import した。
■ 2 つ目は帰宅の後。")" = open ]
  # 済みの言が 2 つ目の塊にしか無い
  [ "$(closes done "$A への返事。
■ 外すことにする。
■ 確かめ済み。")" = open ]
  # 見出しの行に『返事』が無い
  [ "$(closes done "$A の件。
■ 付けた。")" = open ]
  # ■ が無い
  [ "$(closes done "$A への返事。
付けた。")" = open ]
}

@test "done: 否定と引用の形では閉じぬ" {
  for t in "$A: 済みではない" "$A: 打ったら「打った」と言え" "$A: 「済み」と書け" \
           "$A: 『打った』と言え" "$A: 「打った。」と言え" "$A: 済んだわけではない"; do
    rm -f "$LORD_REPORTS_FILE" "$INBOX"
    mk "$A" decision done
    say msg_1 "$t"
    cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
    run lr sweep
    [ "$status" -eq 0 ]
    [[ "$output" == *"⚠ 閉じず(済みの言なし): $A / 文 msg_1"* ]] || { echo "$t: $output"; false; }
    cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig" || { echo "$t"; false; }
    [ "$(open_ids)" = "$A " ] || { echo "$t"; false; }
  done
}

@test "done: 済み: <id> の 1 行は、他の行に保留の言や他の id があっても、その id だけを閉じる" {
  mk "$A" decision done
  mk "$B" decision done
  say msg_1 "$A・$B への返事。
$B は帰宅の後。待て。
済み: $A"
  lr sweep
  [ "$(field "$A" answered_by)" = lord_inbox ]
  [ "$(field "$A" answer_source)" = msg_1 ]
  [ "$(open_ids)" = "$B " ]
}

@test "done: 一覧に無い『した』の形では閉じぬ(一覧を広げぬ決めの固め)" {
  mk "$A" decision done
  say msg_1 "$A: Squash and merge した"
  run lr sweep
  [ "$status" -eq 0 ]
  [[ "$output" == *"⚠ 閉じず(済みの言なし): $A / 文 msg_1"* ]]
  [ "$(open_ids)" = "$A " ]
}

# ------------------------------------------------------------ answered

@test "answered --by=shogun は answer も done も閉じ、note と by が残る" {
  mk "$A" decision answer
  mk "$B" decision done
  run lr answered "$A" "$B" --by=shogun --note="端末で A と仰せ"
  [ "$status" -eq 0 ]
  [ -z "$(open_ids)" ]
  [ "$(field "$B" answered_by)" = shogun ]
  [ "$(field "$B" answer_note)" = "端末で A と仰せ" ]
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  run lr answered "$A" --by=shogun --note=again
  [ "$status" -eq 0 ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
}

@test "answered --by=karo は done の件だけ。answer の件が混じれば何も変えず exit 1" {
  mk "$A" decision answer
  mk "$B" decision done
  mk "$C" decision -
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  run lr answered "$A" --by=karo --note="GET で確かめた"
  [ "$status" -eq 1 ]
  run lr answered "$B" "$A" --by=karo --note="GET で確かめた"
  [ "$status" -eq 1 ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  run lr answered "$B" "$C" --by=karo --note="--check が PASS"
  [ "$status" -eq 0 ]
  [ "$(field "$B" answered_by)" = karo ]
  [ "$(open_ids)" = "$A " ]
}

@test "answered は無い id・result・桁の欠けが混じれば何も変えず exit 1、使い方の誤りは exit 2" {
  mk "$A" decision done
  mk "$B" result
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  for bad in lr_20990101_000000_9999 "$B" "${A%_*}"; do
    run lr answered "$A" "$bad" --by=shogun --note=x
    [ "$status" -eq 1 ] || { echo "$bad: $status"; false; }
  done
  run lr answered "$A" --by=shogun; [ "$status" -eq 2 ]
  run lr answered "$A" --by=shogun --note="  "; [ "$status" -eq 2 ]
  run lr answered "$A" --note=x; [ "$status" -eq 2 ]
  run lr answered "$A" --by=lord --note=x; [ "$status" -eq 2 ]
  run lr answered --by=shogun --note=x; [ "$status" -eq 2 ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
}

# ------------------------------------------------------------ supersedes・open・migrate・unread

@test "append --supersedes は旧を閉じ新を開く(開きの数は変わらぬ)" {
  mk "$A" decision done
  n="$(printf '頼み直し\nなし\n' | lr append --cmd=c --kind=decision --contracts= --stage=other --supersedes="$A")"
  [ "$(open_ids)" = "$n " ]
  [ "$(field "$A" answered_by)" = superseded ]
  [ "$(field "$A" answer_source)" = "$n" ]
  [ "$(field "$n" close_on)" = done ]
}

@test "append --supersedes は旧が無い・result・閉じ済みなら何も足さず exit 1、result の新は exit 2" {
  mk "$A" decision done
  mk "$B" result
  mk "$C" decision done 2026-12-08T10:00:00+09:00
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  for old in lr_20990101_000000_9999 "$B" "$C"; do
    run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --cmd=c --kind=decision --contracts= --stage=other --supersedes=$old"
    [ "$status" -eq 1 ] || { echo "$old: $status"; false; }
  done
  run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --cmd=c --kind=result --supersedes=$A"
  [ "$status" -eq 2 ]
  run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --cmd=c --kind=decision --contracts= --stage=other --supersedes=$A --supersedes=$C"
  [ "$status" -eq 2 ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
}

@test "open の行数は開きの decision の数に一致(開き 2・閉じ 1・result 1)" {
  mk "$A" decision answer
  mk "$B" decision done
  mk "$C" decision done 2026-12-08T10:00:00+09:00
  mk lr_20261208_100300_0004 result
  run lr open
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[0]}" == "$A"$'\t'cmd_test$'\t'answer$'\t'*"本文の一行目 $A" ]]
  [[ "${lines[1]}" == "$B"$'\t'cmd_test$'\t'done$'\t'* ]]
}

@test "unread: 語り済みでも開きの🚨は末尾に控えが出る・開き 0 なら控えは出ぬ" {
  mk "$A" decision done
  lr told "$A"
  run lr unread
  [[ "$output" == *"開きの🚨 1 件"* ]]
  [[ "$output" == *"- $A cmd_test [done] 本文の一行目 $A"* ]]
  [ -z "$(printf '%s\n' "$output" | grep '^■' || true)" ]
  lr answered "$A" --by=shogun --note=x
  run lr unread
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "migrate は before より前だけを閉じ、keep と後の件を残し、close-on を付ける" {
  mk "$A" decision -
  mk "$B" decision -
  mk "$C" decision -
  python3 -I - "$LORD_REPORTS_FILE" "$C" <<'EOF'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
[r for r in d["reports"] if r["id"] == sys.argv[2]][0]["created_at"] = "2026-12-09T00:00:00+09:00"
yaml.safe_dump(d, open(sys.argv[1], "w"), allow_unicode=True, sort_keys=False)
EOF
  run lr migrate --before=2026-12-08T23:00:00+09:00 --keep="$B" --close-on="$C=answer"
  [ "$status" -eq 0 ]
  [[ "$output" == *"閉じた 1 件 / close_on を付けた 1 件 / 開きの decision 2 件"* ]]
  [ "$(open_ids)" = "$B $C " ]
  [ "$(field "$A" answered_by)" = migration ]
  [ "$(field "$C" close_on)" = answer ]
  # 欄は body より前(字下げ 2 つの行で読める)
  [ "$(grep -n '^  answered_at:' "$LORD_REPORTS_FILE" | head -1 | cut -d: -f1)" -lt "$(grep -n '^  body:' "$LORD_REPORTS_FILE" | head -1 | cut -d: -f1)" ]
}

@test "migrate は無い id・使い方の誤りがあれば何も変えぬ" {
  mk "$A" decision -
  mk "$B" result
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
  run lr migrate --before=2026-12-09T00:00:00+09:00 --keep=lr_20990101_000000_9999; [ "$status" -eq 1 ]
  run lr migrate --before=2026-12-09T00:00:00+09:00 --close-on="$B=done"; [ "$status" -eq 1 ]
  run lr migrate --before=2026-12-09T00:00:00+09:00 --close-on="$A=later"; [ "$status" -eq 2 ]
  run lr migrate --keep="$A"; [ "$status" -eq 2 ]
  run lr migrate --before=yesterday; [ "$status" -eq 2 ]
  cmp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/orig"
}

# ------------------------------------------------------------ dashboard の塊

@test "塊: 印の間だけを台帳から作り、印の外は byte で同じ・権も保つ" {
  mk "$A" decision done "" "頼みの一行目 <!-- lr-open:end --> と <!<!----"
  mk "$B" decision done 2026-12-08T10:00:00+09:00
  mk "$C" result
  mkdash
  chmod 600 "$DASH"
  outside > "$BATS_TEST_TMPDIR/out.before"
  lr pending
  outside > "$BATS_TEST_TMPDIR/out.after"
  cmp "$BATS_TEST_TMPDIR/out.before" "$BATS_TEST_TMPDIR/out.after"
  [ "$(grep -c "^- 【cmd_test】" "$DASH")" -eq 1 ]
  grep -qF "(2026-12-08 10:00・$A)" "$DASH"
  [ "$(grep -c 'lr-open:end -->' "$DASH")" -eq 1 ]
  [ "$(grep -c '古い塊' "$DASH")" -eq 0 ]
  [ "$(stat -c %a "$DASH")" = 600 ]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR" | grep '\.tmp$' || true)" ]
}

@test "塊: 開き 0 は（なし）・append と answered で追随する" {
  mkdash
  lr open
  grep -qx '（なし）' "$DASH"
  d="$(printf '%s\n' $'新しい頼み\nなし' | lr append --cmd=c9 --kind=decision --contracts= --stage=other)"
  grep -qF "【c9】新しい頼み(" "$DASH"
  lr answered "$d" --by=shogun --note=x
  grep -qx '（なし）' "$DASH"
  [ "$(grep -c "$d" "$DASH")" -eq 0 ]
}

@test "塊: 中身が変わらねば書かぬ" {
  mk "$A" decision done
  mkdash
  lr pending
  before="$(stamp "$DASH")"
  lr pending
  lr open
  lr unread
  lr sweep
  [ "$(stamp "$DASH")" = "$before" ]
}

@test "塊: 印が無い・片方だけ・重なる・逆順の dashboard には一切書かぬ" {
  mk "$A" decision done
  b='<!-- lr-open:begin (x) -->'
  e='<!-- lr-open:end -->'
  for t in "印なし" "$b"$'\n'"中" "中"$'\n'"$e" "$b"$'\n'"$b"$'\n'"$e" "$e"$'\n'"$b" "文中の $b と $e"; do
    printf '%s\n' "$t" > "$DASH"
    before="$(stamp "$DASH")"
    lr pending >/dev/null 2>&1
    [ "$(stamp "$DASH")" = "$before" ] || { echo "$t"; false; }
  done
}

@test "塊: 置き換えの直前に他の書き手が動いておれば書かぬ(次の呼びで書く)" {
  mk "$A" decision done
  mkdash
  python3 -I - "$SCRIPT" "$DASH" <<'EOF'
import os, sys
src = open(sys.argv[1], encoding="utf-8").read()
code = src.split("IFS= read -r -d '' PY <<'PYEOF'\n", 1)[1].split("\nPYEOF\n", 1)[0]
g = {"__name__": "lr_test"}
exec(compile(code, "lr", "exec"), g)
real = os.fsync
def other_writer(fd):
    real(fd)
    with open(sys.argv[2], "a") as f:
        f.write("\n他の書き手の行")
os.fsync = other_writer
g["update_dashboard"]()
os.fsync = real
data = open(sys.argv[2], encoding="utf-8").read()
assert "古い塊" in data and "他の書き手の行" in data, data
EOF
  [ -z "$(ls -A "$BATS_TEST_TMPDIR" | grep '\.tmp$' || true)" ]
  lr pending
  grep -qF "$A" "$DASH"
  grep -qF "他の書き手の行" "$DASH"
}

@test "塊の失敗は pending の stdout と終了コードを変えぬ" {
  mk "$A" decision done
  mkdir "$DASH"
  out="$(lr pending 2>/dev/null)"
  [[ "$out" =~ ^${A}$'\t'[0-9]+$ ]]
  run lr pending
  [ "$status" -eq 0 ]
}

# ------------------------------------------------------------ 境界でない

@test "answered_at を読むのは lord_reports.sh と表示に使う slack_post.py だけ(許しの根拠にせぬ)と字で注記してある" {
  # 除くのは名指しの 2 file だけ。slack_post.py は件が開いているかの表示と閉じた後のスレッドを見るためだけに読む(cmd_556)
  run bash -c "grep -rIl 'answered_at' '$ROOT/scripts' '$ROOT/lib' | grep -v -e '/scripts/lord_reports\.sh$' -e '/scripts/slack_post\.py$'"
  [ -z "$output" ]
  grep -q 'answered_at を何かを許す根拠にするな' "$SCRIPT"
  grep -q 'answered_at を何かを許す根拠にするな' "$ROOT/scripts/slack_post.py"
  # file ごと除いて終わりにせず、slack_post.py で読む所を数で照らす(注の行を除いて 2 行・どちらも get。増えれば落ちる)
  [ "$(grep -o 'get("answered_at")' "$ROOT/scripts/slack_post.py" | wc -l)" -eq 2 ]
  [ "$(grep -v '^[[:space:]]*#' "$ROOT/scripts/slack_post.py" | grep -c 'answered_at')" -eq 2 ]
}

# ------------------------------------------------------------ 否定の済み・先の手(cmd_489)

@test "実の文: 一部だけ済み・残りは「この後に」「済み としない」の知らせでは閉じぬ" {
  body="$(cat <<'FACTORY_EOF'
殿の知らせ(殿が打ち、Claude が殿の代わりに書いておる)。cmd_480 の殿の手 H1(h1_paste.sh)を殿が打った。lr_20261218_132539_5695 のうち H1 の分。H2・H3(App の入れ先の追加)はこの後に殿が行い、済めば別に知らせる。それまでは 済み としない。
■ 前後: export GH_TELEMETRY=false の後、gh auth login(SSH・鍵は Skip・期限つき token)。打った後に gh auth logout で「Revoked GitHub CLI OAuth token」=token は失効済み。
■ 出力(殿の貼りのまま要点):
  - 段 0: ログイン名 shun2580・repo shun2580 time-slot-reservation-api public false main・main の先頭 aa524ea1eadf8702522c875e909fedd5d43569dc・ルールセット 0・従来型の守り 404・secrets 0・ラベル 4 つとも 404・ruleset-ctr.json OK・ruleset-tag.json OK
  - 段 1: Actions の権限 read false・外部の PR の承認 all_external_contributors・allow_squash_merge=true allow_merge_commit=false allow_rebase_merge=false delete_branch_on_merge=true・Dependabot の警告 204・自動の更新 enabled true
  - 段 2: contract #0e8a16・approved #1d76db・light #fbca04・escalated #d93f0b を作った(色の確かめも ok)
  - 段 3: ctr-no-force / active・tag-protection / active・ルールセットの数 2
  - 段 4: ルールセット ctr-no-force / branch / active・tag-protection / tag / active。ラベルは上の 4 つに加え GitHub の初めからの 10(accessibility・bug・documentation・duplicate・enhancement・good first issue・help wanted・invalid・question・wontfix)。secrets(書いた後) 0。「済み。次の手はありません」で終わった。
■ 命: 陣の側で GET で読み返し、上と合うことを確かめよ(陣の自己申告でなく実の値で)。H2・H3 の知らせを待って据え付けの続きへ。
FACTORY_EOF
)"
  [ "$(P=lr_20261218_132539_5695; mk "$P" decision done; say msg_224 "$body"; lr sweep >/dev/null; open_ids)" = "lr_20261218_132539_5695 " ]
}

@test "実の文: 続く「済み: <id>」の知らせでは、本文に「済みとせぬ」「待て」が他の行に在っても閉じる" {
  body="$(cat <<'FACTORY_EOF'
済み: lr_20261218_132539_5695
殿の知らせ(殿が行い、Claude が殿の代わりに書いておる)。cmd_480 の殿の手 H2・H3 を殿が行った=書き手の App と AI レビューの App の入れ先に time-slot-reservation-api を足した。H1 は factory224 のとおり済み。
■ 命:
  - 両 App の身元で、この repo が入れ先に入ったことを実の値で確かめよ(token が出せること・GET が通ること。自己申告で済みとせぬ)。入っておらねば殿へ上げよ。
  - 確かめが通れば、据え付けの続き(install-guided の前の準備・factory222 の答えの実装=Semgrep の例外・nosniff と試験・image の例外・立ち上げの契約の起票の用意)を進めてよい。殿は今夜はもう作業せぬ。殿の手(H4 install-guided・H5 approved・H6 Ready・H7 マージ)が要る所に来たら、そこで止めて 1 枚にまとめ、朝に読める形で知らせよ。急ぎの知らせとせぬ。
  - 寝ている間に殿の手が要らぬ物は進めてよい: 移行の後の確かめの紙(factory223。まだなら最初に)・cmd_481 の worktree の片づけの仕組みを動かし始める件・残った手元の ctr-* の枝は「消す候補の一覧」まで(消さぬ)。本陣の守りに触る変更は、本陣に入れる前に殿の済み/待てを求め、そこで止まれ。
FACTORY_EOF
)"
  mk lr_20261218_132539_5695 decision done
  say msg_225 "$body"
  lr sweep >/dev/null
  [ -z "$(open_ids)" ]
  [ "$(field lr_20261218_132539_5695 answer_source)" = msg_225 ]
}

@test "足した保留の言の最小の例: 済みの言が同じ行に在っても閉じぬ" {
  [ "$(closes done "$A は打った。済みとしない")" = open ]
  [ "$(closes done "$A は打った。済み としない")" = open ]
  [ "$(closes done "$A は打った。済みとせぬ")" = open ]
  [ "$(closes done "$A は打った。済み とせぬ")" = open ]
  [ "$(closes done "$A は打った。残りはこの後に行う")" = open ]
  [ "$(closes done "$A は打った。残りはこの後。")" = open ]
}

@test "足した保留の言は、先の手を言わぬ「この後は」と「済み」の行を止めぬ" {
  [ "$(closes done "$A は済み。この後は陣で進めよ")" = closed ]
  [ "$(closes answer "$A は A。この後は任せる")" = closed ]
}

@test "否定の済みの言い回しの揺れは、済みの言が同じ行に在っても閉じぬ" {
  for t in "$A は打った。H2 はこの後行い、済みとはしない" "$A を打った。済みにしない" \
           "$A を打った。それまで済み　としない" "$A を打った。済みとしません"; do
    [ "$(closes done "$t")" = open ] || { echo "done: $t"; false; }
    [ "$(closes answer "$t")" = open ] || { echo "answer: $t"; false; }
  done
}
