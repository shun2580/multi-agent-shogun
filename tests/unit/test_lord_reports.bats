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

# ── cmd_554: 殿の GitHub の動き(oe_)を同じ口に混ぜる(owner_events.py は偽物) ──

# 偽物の owner_events.py。動きは隣の mode の字で決める。呼ばれた引数は calls に残す
fake_oe() {
  OE_DIR="$BATS_TEST_TMPDIR/oe"
  mkdir -p "$OE_DIR"
  cat > "$OE_DIR/owner_events.py" <<'PY'
import os, subprocess, sys, time
d = os.path.dirname(os.path.abspath(__file__))
def read(name):
    try:
        with open(os.path.join(d, name), encoding="utf-8") as f:
            return f.read().strip()
    except FileNotFoundError:
        return ""
with open(os.path.join(d, "calls"), "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
mode, sub = read("mode") or "ok", sys.argv[1]
ids = ["oe_20261230_120000_00aa", "oe_20261230_120100_00bb"]
if mode == "crash":
    print("\t".join([ids[0], "1"]))
    raise RuntimeError("fake crash")
if mode == "slow":
    print("\t".join([ids[0], "1"]), flush=True)
    time.sleep(8)
if mode == "grandchild":  # 子を残して返る。子は stdout を握ったまま
    subprocess.Popen(["sleep", "8"])
    sys.exit(0)
if mode == "escaped":     # 組を抜けた子が stdout を握る
    subprocess.Popen(["sleep", "8"], start_new_session=True)
    time.sleep(8)
if mode == "empty":
    sys.exit(0)
if mode == "garbage":
    sys.stdout.buffer.write(b"\x00\xff\xfe junk\nTraceback (most recent call last):\nlr_x\t1\noe_bad\t2\n")
    sys.exit(0)
if mode == "rc1":
    print("\t".join([ids[0], "1"]))
    sys.stderr.write("fake error\n")
    sys.exit(1)
if sub == "pending":
    for n, i in enumerate(ids):
        print("%s\t%d" % (i, 1800000000 + n))
elif sub == "unread":
    print("● %s approved_added sample#3\n  \x1b[31mred\x1b[0m の字" % ids[0])
elif sub == "told":
    bad = [i for i in sys.argv[2:] if i not in ids]
    if bad:
        sys.stderr.write("no such id\n")
        sys.exit(1)
PY
  export LORD_REPORTS_OWNER_EVENTS="$OE_DIR/owner_events.py"
}
oe_mode() { printf '%s\n' "$1" > "$OE_DIR/mode"; }
# 出力(stdout・stderr を別に)と終了コードを file に取る
capture() { # <名> <引数...>
  local name="$1" rc=0; shift
  bash "$SCRIPT" "$@" > "$BATS_TEST_TMPDIR/$name.out" 2> "$BATS_TEST_TMPDIR/$name.err" || rc=$?
  echo "$rc" > "$BATS_TEST_TMPDIR/$name.rc"
}
same() { # <名> <名>
  local k
  for k in out err rc; do
    cmp "$BATS_TEST_TMPDIR/$1.$k" "$BATS_TEST_TMPDIR/$2.$k" || { echo "differs: $k"; cat "$BATS_TEST_TMPDIR/$2.$k"; return 1; }
  done
}
oe_calls() { cat "$OE_DIR/calls" 2>/dev/null || true; }

@test "owner events: pending は lr_ の行の後に oe_ の行を足す(台帳が無くても足す)" {
  fake_oe
  run bash "$SCRIPT" pending
  [ "$status" -eq 0 ]
  [ "$output" = $'oe_20261230_120000_00aa\t1800000000\noe_20261230_120100_00bb\t1800000001' ]
  id="$(add test_lr_a result A)"
  run bash "$SCRIPT" pending
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [[ "${lines[0]}" == "$id"$'\t'* ]]
}

@test "owner events: unread は別の塊を末尾に足す。前の部分は 1 字も変わらず、制御の字は空白になる" {
  add test_lr_a result A >/dev/null
  export LORD_REPORTS_OWNER_EVENTS=""
  capture base unread
  fake_oe
  capture with unread
  [ "$(cat "$BATS_TEST_TMPDIR/with.rc")" = 0 ]
  head -c "$(stat -c %s "$BATS_TEST_TMPDIR/base.out")" "$BATS_TEST_TMPDIR/with.out" | cmp - "$BATS_TEST_TMPDIR/base.out"
  grep -q '^── 殿の動き' "$BATS_TEST_TMPDIR/with.out"
  grep -q 'oe_20261230_120000_00aa approved_added' "$BATS_TEST_TMPDIR/with.out"
  run grep -c $'\x1b' "$BATS_TEST_TMPDIR/with.out"
  [ "$output" = 0 ]
}

@test "owner events: lord の件が無くても unread は oe_ の塊を出す" {
  fake_oe
  run bash "$SCRIPT" unread
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "── 殿の動き"* ]]
}

# unread が「足す前の字 + 読めないの 1 行」であること(stderr と終了コードは足す前と同じ)
base_plus_unreadable() { # <足す前> <後>
  cmp "$BATS_TEST_TMPDIR/$1.err" "$BATS_TEST_TMPDIR/$2.err" && cmp "$BATS_TEST_TMPDIR/$1.rc" "$BATS_TEST_TMPDIR/$2.rc" || return 1
  { cat "$BATS_TEST_TMPDIR/$1.out"; printf '\n%s\n' "⚠ GitHub の側の件を読めない(owner_events.py unread の失敗)"; } |
    cmp - "$BATS_TEST_TMPDIR/$2.out" || { cat "$BATS_TEST_TMPDIR/$2.out"; return 1; }
}

@test "owner events: 無い・落ちる・終了 1・変な字・子が残る(写しが無い)時、pending の出力と終了コードは足す前と同じ。unread は読めないの 1 行だけ増える" {
  id="$(add test_lr_a result A)"
  add test_lr_a decision D >/dev/null
  export LORD_REPORTS_OWNER_EVENTS=""
  capture base_p pending
  capture base_u unread
  export LORD_REPORTS_OWNER_EVENTS="$BATS_TEST_TMPDIR/no_such_owner_events.py"
  capture p pending; same base_p p
  capture u unread; same base_u u
  fake_oe
  local m
  for m in crash rc1 garbage grandchild; do
    oe_mode "$m"
    echo "mode=$m"
    capture p pending; same base_p p
    capture u unread; base_plus_unreadable base_u u
  done
  [ ! -s "$BATS_TEST_TMPDIR/logs/owner_events/pending.last" ]
}

@test "owner events: 返らない owner_events は 3 秒で切る。写しが無ければ pending は足す前と同じ(組を抜けた子が残っても)" {
  add test_lr_a result A >/dev/null
  export LORD_REPORTS_OWNER_EVENTS=""
  capture base_p pending
  capture base_u unread
  fake_oe
  local m t0 took
  for m in slow escaped; do
    oe_mode "$m"
    t0=$(date +%s%N); capture p pending; took=$((($(date +%s%N) - t0) / 1000000))
    echo "mode=$m pending took ${took}ms"
    same base_p p
    [ "$took" -ge 2900 ] && [ "$took" -lt 5500 ]
    t0=$(date +%s%N); capture u unread; took=$((($(date +%s%N) - t0) / 1000000))
    echo "mode=$m unread took ${took}ms"
    base_plus_unreadable base_u u
    [ "$took" -lt 5500 ]
  done
}

@test "owner events: told は oe_ の id を owner_events へ回し、lr_ と混ざってよい" {
  fake_oe
  id="$(add test_lr_a result A)"
  run bash "$SCRIPT" told oe_20261230_120000_00aa "$id" oe_20261230_120100_00bb
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  grep -q 'status: told' "$LORD_REPORTS_FILE"
  [ "$(oe_calls | grep -c '^told ')" -eq 2 ]
  [[ "$(oe_calls)" != *"$id"* ]]
  run bash "$SCRIPT" told oe_20261230_120000_00aa
  [ "$status" -eq 0 ]
}

@test "owner events: told で owner_events が知らない oe_ の id は、今までと同じ形の「無い id」で終了 1" {
  fake_oe
  id="$(add test_lr_a result A)"
  run bash "$SCRIPT" told oe_20261230_999999_ffff "$id" oe_20261230_120000_00aa
  [ "$status" -eq 1 ]
  [ "$output" = "lord_reports.sh: told: 無い id: oe_20261230_999999_ffff" ]
  grep -q 'status: told' "$LORD_REPORTS_FILE"
}

@test "owner events: told は owner_events が無い・返らない時も lr_ の側を改め、足す前と同じ出力と終了コード" {
  export LORD_REPORTS_OWNER_EVENTS=""
  id="$(add test_lr_a result A)"
  local oe1=oe_20261230_120000_00aa oe2=oe_20261230_120100_00bb oe3=oe_20261230_120200_00cc
  capture base told "$oe1" "$oe2" "$oe3" "$id"
  [ "$(cat "$BATS_TEST_TMPDIR/base.rc")" = 1 ]
  fake_oe
  oe_mode crash
  capture c told "$oe1" "$oe2" "$oe3" "$id"; same base c
  oe_mode slow
  : > "$OE_DIR/calls"
  local t0 took
  t0=$(date +%s%N); capture s told "$oe1" "$oe2" "$oe3" "$id"; took=$((($(date +%s%N) - t0) / 1000000))
  echo "took ${took}ms"
  same base s
  [ "$took" -lt 5500 ]           # 3 件でも待つのは 1 度だけ
  [ "$(oe_calls | grep -c .)" -eq 1 ]
}

@test "owner events: open と台帳と dashboard の🚨の節には入らない" {
  add test_lr_a decision D >/dev/null
  printf '%s\n' '<!-- lr-open:begin (test) -->' '<!-- lr-open:end -->' > "$BATS_TEST_TMPDIR/dashboard.md"
  export LORD_REPORTS_OWNER_EVENTS=""
  capture base open
  cp "$BATS_TEST_TMPDIR/dashboard.md" "$BATS_TEST_TMPDIR/dashboard.base"
  cp "$LORD_REPORTS_FILE" "$BATS_TEST_TMPDIR/ledger.base"
  fake_oe
  capture o open; same base o
  bash "$SCRIPT" pending >/dev/null
  bash "$SCRIPT" unread >/dev/null
  cmp "$BATS_TEST_TMPDIR/dashboard.base" "$BATS_TEST_TMPDIR/dashboard.md"
  cmp "$BATS_TEST_TMPDIR/ledger.base" "$LORD_REPORTS_FILE"
  [[ "$(oe_calls)" != *open* ]]
}

@test "owner events: B が失敗した周期は、前に成功した時の oe_ の行をそのまま出す。0 件の成功で写しも空になる" {
  fake_oe
  add test_lr_a result A >/dev/null
  capture ok pending
  [ "$(grep -c '^oe_' "$BATS_TEST_TMPDIR/ok.out")" -eq 2 ]
  local m
  for m in crash rc1 garbage slow; do
    oe_mode "$m"
    echo "mode=$m"
    capture p pending; same ok p
  done
  oe_mode empty
  capture e pending
  [ "$(grep -c '^oe_' "$BATS_TEST_TMPDIR/e.out")" -eq 0 ]
  oe_mode crash
  capture c pending; same e c
  export LORD_REPORTS_OWNER_EVENTS="$BATS_TEST_TMPDIR/no_such_owner_events.py"
  printf 'oe_20261230_120000_00aa\t1\n' > "$BATS_TEST_TMPDIR/logs/owner_events/pending.last"
  capture gone pending; same e gone     # owner_events.py が無ければ、写しが在っても足さない
}

@test "owner events: 台帳が既定の場所の時は隣の owner_events.py を呼び、差し替えた台帳では呼ばない。台帳が壊れた時も呼ばない" {
  fake_oe
  unset LORD_REPORTS_OWNER_EVENTS
  mkdir -p "$BATS_TEST_TMPDIR/camp/scripts" "$BATS_TEST_TMPDIR/camp/queue"
  cp "$SCRIPT" "$BATS_TEST_TMPDIR/camp/scripts/"
  cp "$OE_DIR/owner_events.py" "$BATS_TEST_TMPDIR/camp/scripts/"
  run env -u LORD_REPORTS_FILE bash "$BATS_TEST_TMPDIR/camp/scripts/lord_reports.sh" pending
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  run env LORD_REPORTS_FILE="$BATS_TEST_TMPDIR/camp/queue/other.yaml" bash "$BATS_TEST_TMPDIR/camp/scripts/lord_reports.sh" pending
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run env LORD_REPORTS_FILE="$BATS_TEST_TMPDIR/camp/queue/other.yaml" OWNER_EVENTS_LEDGER="$BATS_TEST_TMPDIR/oe_ledger.yaml" bash "$BATS_TEST_TMPDIR/camp/scripts/lord_reports.sh" pending
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  printf 'reports: {bad\n' > "$BATS_TEST_TMPDIR/camp/queue/lord_reports.yaml"
  : > "$BATS_TEST_TMPDIR/camp/scripts/calls"
  run env -u LORD_REPORTS_FILE bash "$BATS_TEST_TMPDIR/camp/scripts/lord_reports.sh" pending
  [ "$status" -eq 3 ]
  [ ! -s "$BATS_TEST_TMPDIR/camp/scripts/calls" ]
}
