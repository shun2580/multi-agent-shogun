#!/usr/bin/env bats

# decision の欄 contracts・stage (scripts/lord_reports.sh append)
# 本物の台帳は触らぬ: LORD_REPORTS_FILE を $BATS_TEST_TMPDIR の下にする。

setup() {
  export LORD_REPORTS_FILE="$BATS_TEST_TMPDIR/queue/lord_reports.yaml"
  SCRIPT="$BATS_TEST_DIRNAME/../../scripts/lord_reports.sh"
  export BODY=$'済んだこと。\nなし\n急ぎではない。'
}

lr() { bash "$SCRIPT" "$@"; }

# put <append の引数...> — 本文を渡して append し、status と出力(stdout+stderr)を run に残す
put() {
  run bash -c 'printf "%s\n" "$BODY" | bash "$0" append "${@}" 2>&1' "$SCRIPT" "$@"
}

# field <id> <欄> — 台帳のその件の欄を JSON で 1 行
field() {
  python3 -I - "$LORD_REPORTS_FILE" "$1" "$2" <<'EOF'
import json, sys, yaml
r = [x for x in yaml.safe_load(open(sys.argv[1]))["reports"] if x["id"] == sys.argv[2]][0]
print(json.dumps(r.get(sys.argv[3], "<欄なし>"), ensure_ascii=False))
EOF
}

count() {
  python3 -I -c 'import sys, yaml; print(len((yaml.safe_load(open(sys.argv[1])) or {}).get("reports") or []))' "$LORD_REPORTS_FILE"
}

# 台帳が変わらぬことの確かめ用
ledger_sig() { if [ -e "$LORD_REPORTS_FILE" ]; then cksum < "$LORD_REPORTS_FILE"; else echo none; fi; }

@test "decision: contracts と stage の両方が有れば書け、台帳に list と key で残る" {
  put --cmd=c --kind=decision --contracts=peak-sim#48,portforio-v2#3 --stage=ci
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^lr_[0-9]{8}_[0-9]{6}_[0-9]{4}$ ]]
  [ "$(field "$output" contracts)" = '["peak-sim#48", "portforio-v2#3"]' ]
  [ "$(field "$output" stage)" = '"ci"' ]
  [ "$(field "$output" kind)" = '"decision"' ]
}

@test "decision: 契約が 1 つでも list で残る・欄は close_on の次に並ぶ" {
  put --cmd=c --kind=decision --close-on=answer --contracts=peak-sim#48 --stage=task_description
  [ "$status" -eq 0 ]
  [ "$(field "$output" contracts)" = '["peak-sim#48"]' ]
  run python3 -I -c 'import sys, yaml; print(" ".join(yaml.safe_load(open(sys.argv[1]))["reports"][0]))' "$LORD_REPORTS_FILE"
  [ "$output" = "id cmd kind status created_at told_at close_on contracts stage answered_at answered_by answer_source answer_note body" ]
}

@test "decision: 空の list(--contracts=)が書ける。値を分けて渡す形(--contracts '')も同じ" {
  put --cmd=c --kind=decision --contracts= --stage=other
  [ "$status" -eq 0 ]
  [ "$(field "$output" contracts)" = '[]' ]
  grep -q '^  contracts: \[\]$' "$LORD_REPORTS_FILE"
  put --cmd=c --kind=decision --contracts '' --stage other
  [ "$status" -eq 0 ]
  [ "$(field "$output" contracts)" = '[]' ]
  [ "$(count)" -eq 2 ]
}

@test "decision: 5 つの stage の key が全部通る" {
  for st in task_description ai_review ci agent_implementation other; do
    put --cmd=c --kind=decision --contracts= --stage="$st"
    [ "$status" -eq 0 ] || { echo "$st: $output"; false; }
    [ "$(field "$output" stage)" = "\"$st\"" ]
  done
  [ "$(count)" -eq 5 ]
}

@test "decision: --contracts が欠ければ書かず exit 1・ERROR: の 1 行・台帳は変わらぬ" {
  put --cmd=c --kind=decision --contracts= --stage=other
  [ "$status" -eq 0 ]
  before="$(ledger_sig)"
  put --cmd=c --kind=decision --stage=ci
  [ "$status" -eq 1 ]
  [[ "$output" == ERROR:*--contracts* ]]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ]
  [ "$(ledger_sig)" = "$before" ]
}

@test "decision: --stage が欠ければ書かず exit 1・ERROR: の 1 行・台帳は変わらぬ" {
  put --cmd=c --kind=decision --contracts= --stage=other
  before="$(ledger_sig)"
  put --cmd=c --kind=decision --contracts=peak-sim#48
  [ "$status" -eq 1 ]
  [[ "$output" == ERROR:*--stage* ]]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ]
  [ "$(ledger_sig)" = "$before" ]
}

@test "decision: 両方が欠ければ exit 1 で、台帳の file を作りもせぬ" {
  put --cmd=c --kind=decision
  [ "$status" -eq 1 ]
  [[ "$output" == ERROR:* ]]
  [ ! -e "$LORD_REPORTS_FILE" ]
}

@test "decision: 契約の形の誤りは exit 1・台帳は変わらぬ(# が無い・番号が数でない・0・空の要素・製品 id が不正)" {
  put --cmd=c --kind=decision --contracts= --stage=other
  before="$(ledger_sig)"
  for bad in peak-sim 48 peak-sim# '#48' peak-sim#x peak-sim#0 peak-sim#048 'peak-sim#4 8' 'peak sim#48' peak-sim#48, ,peak-sim#48 'peak-sim#48,,portforio-v2#3' '../x#1' 'peak-sim#48#2'; do
    put --cmd=c --kind=decision --contracts="$bad" --stage=ci
    [ "$status" -eq 1 ] || { echo "通ってしまった: [$bad] status=$status $output"; false; }
    [[ "$output" == ERROR:*--contracts* ]] || { echo "[$bad]: $output"; false; }
    [ "$(ledger_sig)" = "$before" ]
  done
}

@test "decision: 同じ契約の重ねは exit 1" {
  put --cmd=c --kind=decision --contracts=peak-sim#48,peak-sim#48 --stage=ci
  [ "$status" -eq 1 ]
  [[ "$output" == ERROR:*重なって* ]]
  [ ! -e "$LORD_REPORTS_FILE" ]
}

@test "decision: 知らぬ stage は exit 1・台帳は変わらぬ(大文字・ハイフン・空・前の 4 つ以外の字)" {
  put --cmd=c --kind=decision --contracts= --stage=other
  before="$(ledger_sig)"
  for bad in CI ai-review review implementation tests ''; do
    put --cmd=c --kind=decision --contracts=peak-sim#48 --stage="$bad"
    [ "$status" -eq 1 ] || { echo "通ってしまった: [$bad] status=$status $output"; false; }
    [[ "$output" == ERROR:*--stage* ]] || { echo "[$bad]: $output"; false; }
    [ "$(ledger_sig)" = "$before" ]
  done
}

@test "decision: 本文の様式の誤りは今までどおり exit 1(欄が正しくても)" {
  run bash -c 'printf "%s\n" "$(printf "あ\n%.0s" 1 2 3 4)" | bash "$0" append --cmd=c --kind=decision --contracts= --stage=other 2>&1' "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == ERROR:*行以内* ]]
  [ ! -e "$LORD_REPORTS_FILE" ]
}

@test "--supersedes の新しい件にも必須。欠ければ旧は閉じぬまま・揃えば旧が閉じて欄が付く" {
  put --cmd=c --kind=decision --contracts=peak-sim#1 --stage=ci
  old="$output"
  before="$(ledger_sig)"
  put --cmd=c --kind=decision --supersedes="$old"
  [ "$status" -eq 1 ]
  [[ "$output" == ERROR:* ]]
  [ "$(ledger_sig)" = "$before" ]
  put --cmd=c --kind=decision --supersedes="$old" --contracts=peak-sim#1 --stage=ai_review
  [ "$status" -eq 0 ]
  new="$output"
  [ "$(field "$old" answered_by)" = '"superseded"' ]
  [ "$(field "$new" stage)" = '"ai_review"' ]
  [ "$(field "$new" contracts)" = '["peak-sim#1"]' ]
}

@test "result は今のまま: 欄無しで書け、contracts・stage の欄は付かぬ" {
  put --cmd=c --kind=result
  [ "$status" -eq 0 ]
  [ "$(field "$output" contracts)" = '"<欄なし>"' ]
  [ "$(field "$output" stage)" = '"<欄なし>"' ]
}

@test "result に --contracts・--stage を付ければ exit 2 で書かぬ(--close-on と同じ扱い)" {
  put --cmd=c --kind=result --contracts=peak-sim#48
  [ "$status" -eq 2 ]
  [ ! -e "$LORD_REPORTS_FILE" ]
  put --cmd=c --kind=result --stage=ci
  [ "$status" -eq 2 ]
  [ ! -e "$LORD_REPORTS_FILE" ]
}

@test "--contracts・--stage を 2 度渡せば exit 2" {
  put --cmd=c --kind=decision --contracts=a#1 --contracts=b#2 --stage=ci
  [ "$status" -eq 2 ]
  put --cmd=c --kind=decision --contracts= --stage=ci --stage=other
  [ "$status" -eq 2 ]
  [ ! -e "$LORD_REPORTS_FILE" ]
}

# --- 古い記録(欄の無い件)と新しい件が混ざった台帳を、読み系の全部が読める

seed_old() {
  mkdir -p "$(dirname "$LORD_REPORTS_FILE")"
  cat > "$LORD_REPORTS_FILE" <<'EOF'
reports:
- id: lr_20261101_100000_0001
  cmd: cmd_old1
  kind: decision
  status: unread
  created_at: '2026-11-01T10:00:00+09:00'
  told_at: ''
  close_on: done
  answered_at: ''
  answered_by: ''
  answer_source: ''
  answer_note: ''
  body: |
    古い頼みの済んだこと。
    古い頼み。
- id: lr_20261101_110000_0002
  cmd: cmd_old2
  kind: decision
  status: told
  created_at: '2026-11-01T11:00:00+09:00'
  told_at: '2026-11-01T11:30:00+09:00'
  body: |
    さらに古い(close_on も無い)頼み。
    なし
- id: lr_20261101_120000_0003
  cmd: cmd_old3
  kind: result
  status: unread
  created_at: '2026-11-01T12:00:00+09:00'
  told_at: ''
  body: |
    古い結果。
    なし
EOF
}

@test "読み系: 欄の無い古い decision と新しい件が混ざっても unread・open・pending・sweep・answered・told が通る" {
  seed_old
  put --cmd=c --kind=decision --contracts=peak-sim#48 --stage=ci
  new="$output"
  run lr unread
  [ "$status" -eq 0 ]
  [[ "$output" == *lr_20261101_100000_0001* && "$output" == *"$new"* && "$output" == *lr_20261101_120000_0003* ]]
  run lr open
  [ "$status" -eq 0 ]
  [[ "$output" == *lr_20261101_100000_0001* && "$output" == *"$new"* ]]
  run lr pending
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 3 ]
  run lr sweep --dry-run
  [ "$status" -eq 0 ]
  run lr answered lr_20261101_100000_0001 --by=shogun --note="試験の要旨"
  [ "$status" -eq 0 ]
  run lr answered "$new" --by=shogun --note="試験の要旨"
  [ "$status" -eq 0 ]
  [ "$(field "$new" contracts)" = '["peak-sim#48"]' ]
  run lr told "$new" lr_20261101_100000_0001
  [ "$status" -eq 0 ]
  # 古い件は直されておらぬ(欄を足さぬ)
  [ "$(field lr_20261101_100000_0001 contracts)" = '"<欄なし>"' ]
  [ "$(field lr_20261101_110000_0002 stage)" = '"<欄なし>"' ]
}

@test "dashboard の塊: 新しい欄の件と古い件が混ざっても開きだけを作り、新しい欄は塊に出ぬ" {
  seed_old
  printf '前\n<!-- lr-open:begin (lord_reports.sh が作る。手で書かぬ) -->\n<!-- lr-open:end -->\n後\n' > "$BATS_TEST_TMPDIR/dashboard.md"
  put --cmd=cmd_new --kind=decision --contracts=peak-sim#48,portforio-v2#3 --stage=agent_implementation
  [ "$status" -eq 0 ]
  new="$output"
  run cat "$BATS_TEST_TMPDIR/dashboard.md"
  [[ "$output" == *"【cmd_old1】古い頼みの済んだこと。"* ]]
  [[ "$output" == *"【cmd_new】済んだこと。"*"$new"* ]]
  [[ "$output" != *"peak-sim#48"* && "$output" != *agent_implementation* ]]
  [[ "${lines[0]}" == 前 && "${lines[-1]}" == 後 ]]
}

# ------------------------------------------------------------ 台帳の行の形(帯の読み手が読める 1 行の形)

# 台帳のその件の contracts の行(2 空白の字下げ)をそのまま出す
contracts_line() { awk -v id="$1" '$0 == "- id: " id {f=1; next} /^- id: /{f=0} f && /^  contracts:/ {print; exit}' "$LORD_REPORTS_FILE"; }

# 台帳に 2 字下げの並びの行(`  - x`)が 1 つも無いこと
no_dash_list_lines() { ! grep -qE '^  - ' "$LORD_REPORTS_FILE"; }

# node で帯の読み手 parseLedger に台帳を掛け、{ok,count} の JSON を 1 行で出す。node が無ければ落ちる(SKIP にせぬ)
band_reads() {
  command -v node >/dev/null 2>&1 || { echo "node is required" >&2; return 1; }
  node --input-type=module -e '
    import { readFileSync } from "node:fs"
    import { pathToFileURL } from "node:url"
    const { parseLedger } = await import(pathToFileURL(process.argv[1]).href)
    console.log(JSON.stringify(parseLedger(readFileSync(process.argv[2], "utf8"))))
  ' "$BATS_TEST_DIRNAME/../../mods/status/hooks/lib.js" "$LORD_REPORTS_FILE"
}

@test "行の形: contracts のある decision は 1 行の形 [a, b] で残り、並びの行は出ぬ" {
  put --cmd=c --kind=decision --contracts=peak-sim#48 --stage=ci
  a="$output"
  put --cmd=c --kind=decision --contracts=peak-sim#48,portforio-v2#3 --stage=ci
  b="$output"
  [ "$(contracts_line "$a")" = '  contracts: [peak-sim#48]' ]
  [ "$(contracts_line "$b")" = '  contracts: [peak-sim#48, portforio-v2#3]' ]
  no_dash_list_lines
}

@test "行の形: 空の並びの decision は contracts: [] の 1 行" {
  put --cmd=c --kind=decision --contracts= --stage=other
  [ "$(contracts_line "$output")" = '  contracts: []' ]
  no_dash_list_lines
}

@test "行の形: answered・told・別の append で台帳が書き直された後も 1 行の形のまま" {
  put --cmd=c --kind=decision --contracts=peak-sim#48 --stage=ci
  a="$output"
  put --cmd=c --kind=decision --contracts=peak-sim#1,peak-sim#2 --stage=other
  b="$output"
  run lr answered "$a" --by=shogun --note="確かめ"
  [ "$status" -eq 0 ]
  run lr told "$b"
  [ "$status" -eq 0 ]
  put --cmd=c --kind=decision --contracts= --stage=other
  [ "$(contracts_line "$a")" = '  contracts: [peak-sim#48]' ]
  [ "$(contracts_line "$b")" = '  contracts: [peak-sim#1, peak-sim#2]' ]
  no_dash_list_lines
  [ "$(field "$a" contracts)" = '["peak-sim#48"]' ]
}

@test "突き合わせ: 書き手が書いた台帳(contracts あり・空・answered 後)を帯の読み手 parseLedger が ok で読み、開きの数が open と同じ" {
  put --cmd=c --kind=decision --contracts=peak-sim#48 --stage=ci
  a="$output"
  put --cmd=c --kind=decision --contracts=peak-sim#1,portforio-v2#2 --stage=other
  put --cmd=c --kind=decision --contracts= --stage=other
  put --cmd=c --kind=result
  run lr answered "$a" --by=shogun --note="確かめ"
  [ "$status" -eq 0 ]
  run band_reads
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = '{"ok":true,"count":2}' ]
  [ "$(lr open | wc -l)" -eq 2 ]
}
