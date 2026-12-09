#!/usr/bin/env bats

# Tests for scripts/lord_reports.sh (cmd_274: 殿への報告台帳 queue/lord_reports.yaml)
# 本物の queue/lord_reports.yaml は触らない: LORD_REPORTS_FILE を BATS_TEST_TMPDIR 配下に差し替える。

setup() {
  export LORD_REPORTS_FILE="$BATS_TEST_TMPDIR/queue/lord_reports.yaml"
  export SCRIPT="$BATS_TEST_DIRNAME/../../scripts/lord_reports.sh"
}

# append <cmd> <kind> <body> → id を stdout へ
# 殿への字は 2 行目が要る(cmd_422)。本文が 1 行なら 2 行目に「なし」を足す。複数行ならそのまま渡す。
add() {
  local body="$3"
  [[ "$body" == *$'\n'* ]] || body+=$'\nなし'
  local extra=()
  [ "$2" = decision ] && extra=(--contracts= --stage=other)  # decision は contracts・stage が要る(欄の試験は test_lord_reports_fields.bats)
  printf '%s\n' "$body" | bash "$SCRIPT" append --cmd="$1" --kind="$2" "${extra[@]}"
}

@test "append: ファイルが無くても作り、id を lr_<日付>_<時刻>_<乱4桁> で1行返す" {
  [ ! -e "$LORD_REPORTS_FILE" ]
  run add test_lr_a result "終わった"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^lr_[0-9]{8}_[0-9]{6}_[0-9]{4}$ ]]
  [ -f "$LORD_REPORTS_FILE" ]
  grep -q "status: unread" "$LORD_REPORTS_FILE"
}

@test "append→unread に出る(見出しに id・種類・cmd、本文)" {
  id="$(add test_lr_a result "本文その一")"
  run bash "$SCRIPT" unread
  [ "$status" -eq 0 ]
  [[ "$output" == *"$id"* ]]
  [[ "$output" == *"[result]"* ]]
  [[ "$output" == *"test_lr_a"* ]]
  [[ "$output" == *"本文その一"* ]]
}

@test "unread: 無ければ何も出さず exit 0(ファイルが無い時も、全件 told の時も)" {
  run bash "$SCRIPT" unread
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  id="$(add test_lr_a result x)"
  bash "$SCRIPT" told "$id"
  run bash "$SCRIPT" unread
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "unread: decision が先・同じ種類の中は古い順" {
  r1="$(add test_lr_a result R1)"
  d1="$(add test_lr_a decision D1)"
  r2="$(add test_lr_b result R2)"
  d2="$(add test_lr_b decision D2)"
  run bash "$SCRIPT" unread
  [ "$status" -eq 0 ]
  order="$(printf '%s\n' "$output" | grep '^■' | awk '{print $2}' | tr '\n' ' ')"
  [ "$order" = "$d1 $d2 $r1 $r2 " ]
}

@test "unread: ファイル全体は出さぬ(told の件の本文は出ない)" {
  old="$(add test_lr_a result 既に語った件)"
  bash "$SCRIPT" told "$old"
  add test_lr_b result 未報告の件 >/dev/null
  run bash "$SCRIPT" unread
  [[ "$output" == *"未報告の件"* ]]
  [[ "$output" != *"既に語った件"* ]]
  [[ "$output" != *"reports:"* ]]
}

@test "told: unread から消え pending からも消え、ファイルには status: told で残る" {
  a="$(add test_lr_a result A)"
  b="$(add test_lr_a decision B)"
  run bash "$SCRIPT" told "$a"
  [ "$status" -eq 0 ]
  run bash "$SCRIPT" unread
  [[ "$output" != *"$a"* ]]
  [[ "$output" == *"$b"* ]]
  run bash "$SCRIPT" pending
  [[ "$output" != *"$a"* ]]
  [[ "$output" == *"$b"* ]]
  # 記録として残る
  python3 - "$LORD_REPORTS_FILE" "$a" <<'EOF'
import sys, yaml
reports = yaml.safe_load(open(sys.argv[1]))["reports"]
r = [x for x in reports if x["id"] == sys.argv[2]][0]
assert r["status"] == "told", r
assert r["told_at"], r
assert r["body"].strip() == "A\nなし", r
assert len(reports) == 2
EOF
  grep -q "status: told" "$LORD_REPORTS_FILE"
}

@test "told: 複数 id を一度に改められる" {
  a="$(add test_lr_a result A)"
  b="$(add test_lr_a result B)"
  run bash "$SCRIPT" told "$a" "$b"
  [ "$status" -eq 0 ]
  run bash "$SCRIPT" pending
  [ -z "$output" ]
}

@test "told: 無い id は exit 非0(有る分は改め、無い id を stderr に挙げる)" {
  a="$(add test_lr_a result A)"
  run bash "$SCRIPT" told lr_00000000_000000_0000
  [ "$status" -ne 0 ]
  [[ "$output" == *"lr_00000000_000000_0000"* ]]
  run bash "$SCRIPT" told "$a" lr_00000000_000000_0000
  [ "$status" -ne 0 ]
  run bash "$SCRIPT" pending
  [ -z "$output" ]   # 有る分は改まっている
}

@test "told: すでに told の件は told_at を変えず成功(冪等)" {
  a="$(add test_lr_a result A)"
  bash "$SCRIPT" told "$a"
  t1="$(grep told_at "$LORD_REPORTS_FILE")"
  sleep 1
  run bash "$SCRIPT" told "$a"
  [ "$status" -eq 0 ]
  [ "$(grep told_at "$LORD_REPORTS_FILE")" = "$t1" ]
}

@test "told: id を渡さねば使い方の誤り(exit 2)" {
  run bash "$SCRIPT" told
  [ "$status" -eq 2 ]
}

@test "並行の append(10本同時)で件が失われず YAML が壊れぬ" {
  for i in 1 2 3 4 5 6 7 8 9 10; do
    ( printf '並行本文 %s\nなし\n' "$i" | bash "$SCRIPT" append --cmd="test_lr_$i" --kind=result >"$BATS_TEST_TMPDIR/id_$i" ) &
  done
  wait
  python3 - "$LORD_REPORTS_FILE" <<'EOF'
import sys, yaml
reports = yaml.safe_load(open(sys.argv[1]))["reports"]
assert len(reports) == 10, len(reports)
assert len({r["id"] for r in reports}) == 10
assert {r["cmd"] for r in reports} == {"test_lr_%d" % i for i in range(1, 11)}
for r in reports:
    n = r["cmd"].split("_")[-1]
    assert r["body"] == "並行本文 %s\nなし\n" % n, r
EOF
  # 返した id と台帳の id が一致する
  cat "$BATS_TEST_TMPDIR"/id_* | sort > "$BATS_TEST_TMPDIR/returned"
  run bash "$SCRIPT" pending
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | cut -f1 | sort > "$BATS_TEST_TMPDIR/stored"
  diff "$BATS_TEST_TMPDIR/returned" "$BATS_TEST_TMPDIR/stored"
  # 一時ファイルが残らぬ
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/queue" | grep '\.tmp$' || true)" ]
}

@test "並行の append と told が混ざっても件が失われぬ" {
  a="$(add test_lr_a result A)"
  for i in 1 2 3 4 5; do
    ( printf 'X%s\nなし\n' "$i" | bash "$SCRIPT" append --cmd=test_lr_x --kind=result >/dev/null ) &
  done
  ( bash "$SCRIPT" told "$a" ) &
  wait
  python3 - "$LORD_REPORTS_FILE" "$a" <<'EOF'
import sys, yaml
reports = yaml.safe_load(open(sys.argv[1]))["reports"]
assert len(reports) == 6, len(reports)
assert [r for r in reports if r["id"] == sys.argv[2]][0]["status"] == "told"
EOF
}

@test "本文の複数行・コロン・引用符・記号がそのまま往復する" {
  body=$'結論: 「決めてほしい」\n  - 案A: "quoted" と '"'"'single'"'"' - ハイフン\n\n#コメント風 key: value | パイプ > 山括弧 & 記号 {braces} [brackets]'
  id="$(printf '%s\n' "$body" | bash "$SCRIPT" append --cmd=test_lr_c --kind=decision --contracts= --stage=other)"
  python3 - "$LORD_REPORTS_FILE" "$id" "$body" <<'EOF'
import sys, yaml
reports = yaml.safe_load(open(sys.argv[1]))["reports"]
r = [x for x in reports if x["id"] == sys.argv[2]][0]
assert r["body"] == sys.argv[3] + "\n", repr(r["body"])
EOF
  run bash "$SCRIPT" unread
  [ "$status" -eq 0 ]
  [[ "$output" == *'結論: 「決めてほしい」'* ]]
  [[ "$output" == *'  - 案A: "quoted" と '"'"'single'"'"' - ハイフン'* ]]
  [[ "$output" == *'#コメント風 key: value | パイプ > 山括弧 & 記号 {braces} [brackets]'* ]]
}

@test "本文が status: や reports: を含んでも台帳の構造を壊さぬ" {
  id="$(add test_lr_d result $'status: told\nreports: []\n- id: lr_fake')"
  run bash "$SCRIPT" pending
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ]
  [[ "$output" == "$id"* ]]
}

@test "pending: <id><TAB><created_at の epoch 秒> を unread の件だけ1行ずつ" {
  a="$(add test_lr_a result A)"
  b="$(add test_lr_a decision B)"
  bash "$SCRIPT" told "$a"
  run bash "$SCRIPT" pending
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ]
  [[ "$output" =~ ^${b}$'\t'[0-9]{10}$ ]]
  epoch="${output##*$'\t'}"
  now="$(date +%s)"
  [ "$epoch" -le "$now" ]
  [ $((now - epoch)) -lt 60 ]
}

@test "pending: epoch は created_at(時差つき)から正しく引く" {
  mkdir -p "$(dirname "$LORD_REPORTS_FILE")"
  cat > "$LORD_REPORTS_FILE" <<'EOF'
reports:
- id: lr_20261109_190500_ab12
  cmd: test_lr_e
  kind: result
  status: unread
  created_at: '2026-11-09T19:05:00+09:00'
  told_at: ''
  body: |
    手書きの件
EOF
  run bash "$SCRIPT" pending
  [ "$status" -eq 0 ]
  [ "$output" = "lr_20261109_190500_ab12"$'\t'"$(date -d '2026-11-09T19:05:00+09:00' +%s)" ]
}

@test "pending: 無ければ空で exit 0(ファイルが無い時も)" {
  run bash "$SCRIPT" pending
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "append: --kind が不正・--cmd 欠落・本文が空は exit 2 で台帳に足さぬ" {
  run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --cmd=c --kind=bogus"
  [ "$status" -eq 2 ]
  run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --kind=result"
  [ "$status" -eq 2 ]
  run bash -c "printf '  \n\n' | bash '$SCRIPT' append --cmd=c --kind=result"
  [ "$status" -eq 2 ]
  [ ! -e "$LORD_REPORTS_FILE" ]
}

@test "壊れた台帳は何も書き換えず exit 3(append も told も)" {
  mkdir -p "$(dirname "$LORD_REPORTS_FILE")"
  printf 'reports: [unclosed\n  - : :\n' > "$LORD_REPORTS_FILE"
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/broken.orig"
  run bash -c "printf '済んだ。\nなし\n' | bash '$SCRIPT' append --cmd=c --kind=result"
  [ "$status" -eq 3 ]
  run bash "$SCRIPT" told lr_x
  [ "$status" -eq 3 ]
  run bash "$SCRIPT" unread
  [ "$status" -eq 3 ]
  diff "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/broken.orig"
}

@test "不明なサブコマンド・引数なしは exit 2" {
  run bash "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  run bash "$SCRIPT"
  [ "$status" -eq 2 ]
}

@test "env で差し替えた置き場にだけ書き、本番の台帳は作らぬ" {
  prod="$BATS_TEST_DIRNAME/../../queue/lord_reports.yaml"
  existed=0; [ -e "$prod" ] && existed=1
  add test_lr_a result A >/dev/null
  [ -f "$LORD_REPORTS_FILE" ]
  if [ "$existed" -eq 0 ]; then [ ! -e "$prod" ]; fi
}
