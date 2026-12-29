#!/usr/bin/env bats
# lord_reports.sh append: 殿の gh を使わせる decision に、認証の前後の手順 5 つが順に無ければ書かない (cmd_551)

setup() {
  ROOT="$BATS_TEST_TMPDIR"
  export LORD_REPORTS_FILE="$ROOT/queue/lord_reports.yaml"
  SCRIPT="$BATS_TEST_DIRNAME/../../scripts/lord_reports.sh"
  TEMPLATE="$BATS_TEST_DIRNAME/../../templates/lord-gh-steps.md"
  mkdir -p "$ROOT/queue/reports" "$ROOT/scripts/factory" "$ROOT/work"

  # 殿の gh を呼ぶ script
  cat >"$ROOT/work/h1.sh" <<'EOF'
#!/usr/bin/env bash
main() (
  set -euo pipefail
  for c in gh sha256sum; do command -v "$c" >/dev/null; done
  check "ログイン名" "$(gh api user --jq .login)" "x"
)
main "$@"
EOF
  # gh を呼ばない script(注の行・echo の字・引用の字・here-document の字・gh-factory・pr-write だけ)
  cat >"$ROOT/scripts/factory/setup.sh" <<'EOF'
#!/usr/bin/env bash
# gh api を打つ前に読む
echo "次に gh auth login を打つ"
echo 'x; gh pr view'
printf '%s\n' "端末で | gh api"
for profile in git gh; do :; done
command -v gh >/dev/null
gh --version
gh help
cat <<'MSG'
gh auth status
MSG
scripts/factory/gh-factory api repos/o/r
scripts/factory/pr-write open
EOF

  ALL='export GH_TELEMETRY=false → gh auth login → gh auth status(利用者を確認)→ bash work/h1.sh → gh auth logout'
}

# put <2 行目> [kind] — 3 行の本文にして append し、status と出力(stdout+stderr)を run に残す
put() {
  local body kind="${2:-decision}" extra=()
  body="$(printf '済んだこと。\n殿へのお願い: %s\n急ぎではありません。' "$1")"
  [ "$kind" = decision ] && extra=(--contracts= --stage=other)
  run bash -c 'b="$1"; s="$2"; shift 2; printf "%s\n" "$b" | bash "$s" append "$@" 2>&1' _ \
    "$body" "$SCRIPT" --cmd=cmd_t "--kind=$kind" "${extra[@]}"
}

written() { [ "$status" -eq 0 ] && [[ "$output" =~ ^lr_[0-9]{8}_[0-9]{6}_[0-9]{4}$ ]]; }

# refused <含むはずの字> — 終了 1・ERROR: の 1 行・台帳に書いていない
refused() {
  [ "$status" -eq 1 ] || { echo "status=$status output=$output"; return 1; }
  [ "${#lines[@]}" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == ERROR:* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"$1"* ]] || { echo "$output"; return 1; }
  [ ! -e "$LORD_REPORTS_FILE" ] || { echo "台帳が書かれた"; return 1; }
}

paper() { cat >"$ROOT/queue/reports/p.md"; }

paper_five() {
  paper <<'EOF'
# 打つ物
```bash
export GH_TELEMETRY=false
gh auth login
gh auth status
bash work/h1.sh
gh auth logout
```
EOF
}

@test "5 つが順に在れば書く" {
  put "端末で $ALL"
  written
}

@test "1 つ欠け: export GH_TELEMETRY=false" {
  put "${ALL/export GH_TELEMETRY=false → /}"
  refused "無い: 1 export GH_TELEMETRY=false。"
}

@test "1 つ欠け: gh auth login" {
  put "${ALL/gh auth login → /}"
  refused "無い: 2 gh auth login。"
}

@test "1 つ欠け: gh auth status" {
  put "${ALL/gh auth status(利用者を確認)→ /}"
  refused "無い: 3 gh auth status。"
}

@test "1 つ欠け: 打つ行" {
  put "export GH_TELEMETRY=false → gh auth login → gh auth status → gh auth logout"
  refused "無い: 4 打つ行。"
}

@test "1 つ欠け: gh auth logout" {
  put "${ALL/ → gh auth logout/}"
  refused "無い: 5 gh auth logout。"
}

@test "順の違い: status が login の前" {
  put "export GH_TELEMETRY=false → gh auth status → gh auth login → bash work/h1.sh → gh auth logout"
  refused "順が違う: 3 gh auth status"
}

@test "順の違い: 打つ行が logout の後" {
  put "export GH_TELEMETRY=false → gh auth login → gh auth status → gh auth logout → bash work/h1.sh"
  refused "順が違う"
}

@test "本文に gh の命令が在るだけで検める" {
  put "端末で gh api user を打ってください"
  refused "本文に gh の命令が在る"
}

@test "script の名指しだけ: 中身が gh を呼ぶなら断る" {
  put "端末で bash work/h1.sh を打ってください"
  refused "work/h1.sh が gh を呼ぶ"
}

@test "script の名指し: 絶対の路でも同じ" {
  put "端末で bash $ROOT/work/h1.sh を打ってください"
  refused "が gh を呼ぶ"
}

@test "script の名指し: 打つ行が「打つ行」の字でも 5 つ順なら書く" {
  put "work/h1.sh を使います。export GH_TELEMETRY=false → gh auth login → gh auth status → 打つ行 → gh auth logout"
  written
}

@test "script の注・echo・引用・here-document の字、版の表示、gh-factory・pr-write は数えない" {
  put "端末で bash scripts/factory/setup.sh を打ってください"
  written
}

@test "gh-factory と pr-write を本文に書くだけなら通る" {
  put "scripts/factory/gh-factory api と scripts/factory/pr-write の結果を見て A か B を選んでください"
  written
}

@test "sudo の 1 行だけは通る" {
  put "端末で sudo bash scripts/factory/setup.sh --add-project x を打ってください"
  written
}

@test "名指した script が無ければ断る" {
  put "端末で bash work/none.sh を打ってください"
  refused "名指した script work/none.sh が無いか読めず"
}

@test "無い script: bash か sh の後の路なら断る" {
  put "端末で sh none.sh を使ってください"
  refused "名指した script none.sh が無いか読めず"
}

@test "無い script: .work/ で始まる路なら断る" {
  put ".work/x/none.sh をお願いします"
  refused "名指した script .work/x/none.sh が無いか読めず"
}

@test "無い script: 絶対の路と ~/ の路なら断る" {
  put "$ROOT/work/none.sh をお願いします"
  refused "名指した script $ROOT/work/none.sh が無いか読めず"
  put "~/no-such-dir-551/none.sh をお願いします"
  refused "名指した script ~/no-such-dir-551/none.sh が無いか読めず"
}

@test "無い script: 名の直後が打て・走らせ・実行の形なら断る" {
  local tail
  for tail in "を打つだけです" "を打ってください" "を走らせる手です" "を走らせてください" " を実行してください"; do
    put "none.sh$tail"
    refused "名指した script none.sh が無いか読めず" || return 1
  done
  put "「none.sh」を打ってください"
  refused "名指した script none.sh が無いか読めず"
}

@test "無い script: 名を挙げただけなら通る" {
  put "製品の repo の scripts/ci/none.sh が落ちました。none.sh の直しを A か B で選んでください"
  written
}

@test "無い script: 同じ名が 1 か所でも頼む形なら断る" {
  put "none.sh が落ちました。直した後に none.sh を打ってください"
  refused "名指した script none.sh が無いか読めず"
}

@test "在る script が gh を呼べば、名を挙げただけでも断る" {
  put "work/h1.sh の中身を確かめてください"
  refused "work/h1.sh が gh を呼ぶ"
}

@test "名指した紙が無ければ断る" {
  put "queue/reports/none.md の行を打ってください"
  refused "名指した紙 queue/reports/none.md が無いか読めず"
}

@test "紙の名指しだけ: 打つ行の塊に gh が在れば本文にも 5 つが要る" {
  paper_five
  put "queue/reports/p.md の打つ行を打ってください"
  refused "本文は、無い: 1 export GH_TELEMETRY=false / 2 gh auth login / 3 gh auth status / 5 gh auth logout。"
}

@test "紙も本文も 5 つ順なら書く" {
  paper_five
  put "export GH_TELEMETRY=false → gh auth login → gh auth status → queue/reports/p.md の打つ行 → gh auth logout"
  written
}

@test "紙の側に 5 つが無ければ、本文に在っても断る(gh の命令)" {
  paper <<'EOF'
```bash
gh api --method PATCH repos/o/r -F a=false
```
EOF
  put "export GH_TELEMETRY=false → gh auth login → gh auth status → queue/reports/p.md の打つ行 → gh auth logout"
  refused "紙 queue/reports/p.md の打つ行(\`\`\`bash の塊か番号の行の \`…\`)は、打つ行の前に無いか順が違う: 1 export GH_TELEMETRY=false / 2 gh auth login / 3 gh auth status"
}

@test "紙の側: 塊に script だけでも 5 つが要る" {
  paper <<'EOF'
```
bash work/h1.sh
```
EOF
  put "export GH_TELEMETRY=false → gh auth login → gh auth status → queue/reports/p.md の打つ行 → gh auth logout"
  refused "紙 queue/reports/p.md の打つ行("
}

@test "紙の側: logout が無ければ断る" {
  paper <<'EOF'
```bash
export GH_TELEMETRY=false
gh auth login
gh auth status
gh api user
```
EOF
  put "$ALL と queue/reports/p.md"
  refused "打つ行の後に無い: 5 gh auth logout"
}

@test "紙の側: logout の後の gh の行は login からやり直しが要る" {
  paper <<'EOF'
```bash
export GH_TELEMETRY=false
gh auth login
gh auth status
gh api user
gh auth logout
```
```bash
gh api user
```
EOF
  put "$ALL と queue/reports/p.md"
  refused "打つ行の前に無いか順が違う: 2 gh auth login / 3 gh auth status"
}

@test "紙の text の塊と地の文の gh は打つ行に数えない" {
  paper <<'EOF'
調べでは `gh api user` が使えます。
```text
gh api repos/o/r
# gh auth login
```
```bash
# gh auth login は要りません
sudo bash scripts/factory/setup.sh
echo "gh api"
```
EOF
  put "queue/reports/p.md の行を打ってください"
  written
}

@test "紙の番号の行の形: 5 つ順なら通り、本文には 5 つが要る" {
  paper <<'EOF'
1. `export GH_TELEMETRY=false`
2. `gh auth login`
3. `gh auth status`(利用者を確かめる)
4. `bash work/h1.sh`
5. `gh auth logout`
EOF
  put "queue/reports/p.md の手順を打ってください"
  refused "本文は、無い: 1 export GH_TELEMETRY=false"
  put "export GH_TELEMETRY=false → gh auth login → gh auth status → queue/reports/p.md の打つ行 → gh auth logout"
  written
}

@test "紙の番号の行の形: 欠けがあれば断る" {
  paper <<'EOF'
1. `gh auth login`
2. `bash work/h1.sh`
EOF
  put "$ALL と queue/reports/p.md"
  refused "打つ行の前に無いか順が違う: 1 export GH_TELEMETRY=false / 2 gh auth login / 3 gh auth status"
}

@test "result は検めない" {
  put "bash work/h1.sh と gh api user を使いました" result
  written
}

@test "見本の紙の塊と矢印の行は、道具の並びと同じ" {
  run python3 -I - "$SCRIPT" "$TEMPLATE" <<'EOF'
import ast, re, sys
src = open(sys.argv[1], encoding="utf-8").read()
steps = ast.literal_eval(re.search(r"^GH_STEPS = (\(.*\))$", src, re.M).group(1))
doc = open(sys.argv[2], encoding="utf-8").read()
block = re.search(r"^```bash\n(.*?)^```$", doc, re.M | re.S).group(1)
got = [re.sub(r"\s+#.*$", "", x).strip().strip("<>") for x in block.splitlines() if x.strip()]
assert got == list(steps), (got, steps)
arrow = re.search(r"^```text\n(.*?)\n```$", doc, re.M | re.S).group(1)
got = [re.sub(r"\(.*\)", "", x).strip().strip("<>") for x in arrow.split("→")]
assert got == list(steps), (got, steps)
EOF
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "見本の塊をそのまま使った紙は通る" {
  { sed -n '/^```bash$/,/^```$/p' "$TEMPLATE" | sed 's|^<打つ行>$|bash work/h1.sh|'; } >"$ROOT/queue/reports/p.md"
  put "export GH_TELEMETRY=false → gh auth login → gh auth status → queue/reports/p.md の打つ行 → gh auth logout"
  written
}
