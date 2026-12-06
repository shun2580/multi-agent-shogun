#!/usr/bin/env bats
# product_template_code_scan.bats — 雛形の code の走査(scan-code.sh・check-code-exceptions.sh・例外の文書)の試験
#
# 雛形(templates/factory-product)を読むだけで、本物の製品の repo には触れぬ。Docker も網も使わぬ(Semgrep の JSON は
# 試験の中で書く)。使い捨ての repo は BATS_TEST_TMPDIR の下だけ。Semgrep を実際に呼ぶ所(rules の取得と本物の出力)は
# bats に入れておらぬ: 実走は雛形を変える時の手で行う(雛形の workflows/README.md の Notes)。
# 内部語の関門は product_template.bats の 8)が雛形の全 file に当てる。
#
# 実行: bats tests/factory/product_template_code_scan.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TPL="$REPO/templates/factory-product"
    PRODUCT="$TPL/repo"
    WORKFLOWS="$PRODUCT/.github/workflows"
    GATE="$REPO/scripts/githooks/common/leak_gate.py"
}

make_product() {
    local work
    work="$(mktemp -d "$BATS_TEST_TMPDIR/product.XXXXXX")"
    cp -a "$PRODUCT/." "$work/"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q -b main "$work"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    echo "$work"
}

run_check() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 TMPDIR="$BATS_TEST_TMPDIR" \
        bash "$1/scripts/ci/$2" "${@:3}"
}

# 試験用の例外の文書を書く。引数: 写し、entry を替える python の式(e=entry, d=文書。省略で替えぬ)。
# 基の entry は src/a.php の 2 行目の exec に当たる有効な物で、timestamp は今から 1 日前。
write_exceptions() {
    python3 - "$1" "${2:-pass}" <<'PY'
import datetime
import json
import sys

work, change = sys.argv[1:3]
now = datetime.datetime.now(datetime.timezone.utc)


def ago(days):
    return (now - datetime.timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")


e = {
    "rule": "rules.php.lang.security.exec-use",
    "path": "src/a.php",
    "code": "exec('git -C ' . escapeshellarg($path) . ' rev-parse HEAD', $out);",
    "status": "not_affected",
    "justification": "inline_mitigations_already_exist",
    "impact_statement": "The one value in the command is quoted by escapeshellarg.",
    "timestamp": ago(1),
}
d = {"version": 1, "exceptions": [e]}
exec(change)
with open(work + "/.github/code-scan-exceptions.json", "w", encoding="utf-8") as handle:
    json.dump(d, handle, indent=2)
PY
}

# 試験用の木と、その木への Semgrep の JSON を書く。引数: 写し、findings を替える python の式(f=findings の list, d=report, t=file の行 list)。
# 基は src/a.php(3 行)の 2 行目に exec-use の finding が 1 つ。
write_run() {
    python3 - "$1" "${2:-pass}" <<'PY'
import json
import os
import sys

work, change = sys.argv[1:3]
t = ["<?php", "    exec('git -C ' . escapeshellarg($path) . ' rev-parse HEAD', $out);", "echo 'done';"]
f = [{
    "check_id": "rules.php.lang.security.exec-use",
    "path": "src/a.php",
    "start": {"line": 2, "col": 5, "offset": 10},
    "end": {"line": 2, "col": 60, "offset": 70},
    "extra": {"message": "m", "severity": "ERROR", "lines": "requires login", "fingerprint": "requires login"},
}]
d = {"version": "1.188.0", "results": f, "errors": [], "paths": {"scanned": ["src/a.php"], "skipped": []}}
exec(change)
os.makedirs(work + "/src", exist_ok=True)
with open(work + "/src/a.php", "w", encoding="utf-8") as handle:
    handle.write("\n".join(t) + "\n")
d["results"] = f
with open(work + "/semgrep.json", "w", encoding="utf-8") as handle:
    json.dump(d, handle)
PY
}

ago_day() {
    date -u -d "$1 days ago" +%Y-%m-%dT%H:%M:%SZ
}

@test "c1) 雛形に例外の文書が在り、空で、検査を通る" {
    [ -s "$PRODUCT/.github/code-scan-exceptions.json" ]
    [ -s "$PRODUCT/scripts/ci/check-code-exceptions.sh" ]
    local work
    work="$(make_product)"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"0 valid exception(s)"* ]]
}

@test "c2) code の job は BASE_SHA に github.sha を使わず、手動の run があり、走査の step は飛ばされぬ" {
    run python3 - "$WORKFLOWS/security.yml" <<'PY'
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)
jobs = doc["jobs"]
on = doc.get("on", doc.get(True))
if "workflow_dispatch" not in on:
    sys.exit("no workflow_dispatch: a run by hand is not possible")
steps = [s for s in jobs["code"]["steps"] if "scan-code.sh" in str(s.get("run", ""))]
if len(steps) != 1:
    sys.exit(f"exactly one step must run scan-code.sh: found {len(steps)}")
if "if" in jobs["code"] or "if" in steps[0]:
    sys.exit("the code scan must not be skipped")
want = "${{ github.event_name == 'pull_request' && github.event.pull_request.base.sha || github.event.before }}"
got = str(steps[0].get("env", {}).get("BASE_SHA", ""))
if got != want:
    sys.exit(f"BASE_SHA differs: {got}")
if "github.sha" in got:
    sys.exit("BASE_SHA falls back to the commit itself: the daily run would read nothing")
if str(steps[0]["run"]).strip() != 'bash scripts/ci/scan-code.sh --base="$BASE_SHA"':
    sys.exit(f"the scan does not take BASE_SHA: {steps[0]['run']}")
PY
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "c3) 有効な entry は通る(古さは 0・1・60・89 日)" {
    local work days
    for days in 0 1 60 89; do
        work="$(make_product)"
        write_exceptions "$work" "e['timestamp'] = '$(ago_day "$days")'"
        run run_check "$work" check-code-exceptions.sh
        echo "-$days -> $status"
        echo "$output"
        [ "$status" -eq 0 ]
        [[ "$output" == *"1 valid exception(s)"* ]]
    done
}

@test "c3b) 期限が 14 日以内の entry は警告で、通る" {
    local work
    work="$(make_product)"
    write_exceptions "$work" "e['timestamp'] = '$(ago_day 80)'"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"::warning"*"expires on"* ]]
}

@test "c3c) 訳の語は code に意味を成す 3 つだけが通る" {
    local work word
    for word in vulnerable_code_not_in_execute_path vulnerable_code_cannot_be_controlled_by_adversary inline_mitigations_already_exist; do
        work="$(make_product)"
        write_exceptions "$work" "e['justification'] = '$word'"
        run run_check "$work" check-code-exceptions.sh
        echo "$word -> $status"
        echo "$output"
        [ "$status" -eq 0 ]
    done
}

@test "c4) 壊れた entry は落ちる(期限切れ・未来・時刻の形・status・justification・空の訳)" {
    local work label change
    while IFS='|' read -r label change; do
        work="$(make_product)"
        write_exceptions "$work" "$change"
        run run_check "$work" check-code-exceptions.sh
        echo "$label -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
    done <<EOF
91 日前|e['timestamp'] = '$(ago_day 91)'
未来|e['timestamp'] = '2999-01-01T00:00:00Z'
zone なし|e['timestamp'] = '2026-12-01T00:00:00'
日付だけ|e['timestamp'] = '2026-12-01'
status が affected|e['status'] = 'affected'
status が under_investigation|e['status'] = 'under_investigation'
status が fixed|e['status'] = 'fixed'
justification が無い|del e['justification']
justification が三つの外|e['justification'] = 'false_positive'
code に意味を成さぬ訳(component_not_present)|e['justification'] = 'component_not_present'
code に意味を成さぬ訳(vulnerable_code_not_present)|e['justification'] = 'vulnerable_code_not_present'
訳が空|e['impact_statement'] = '   '
訳が数|e['impact_statement'] = 5
余分な鍵|e['until'] = '2999-01-01'
鍵が足りぬ|del e['code']
rule が glob|e['rule'] = 'rules.php.*'
rule に空白|e['rule'] = 'rules.php exec-use'
path が glob|e['path'] = 'src/*.php'
path が絶対|e['path'] = '/src/a.php'
path に ..|e['path'] = 'src/../src/a.php'
path が dir|e['path'] = 'src/'
code が空|e['code'] = ''
code の頭に空白|e['code'] = '  exec(\$x);'
code に二重の空白|e['code'] = 'exec(\$x,  \$y);'
code に tab|e['code'] = 'exec(\$x,\\t\$y);'
version が 2|d['version'] = 2
文書に余分な鍵|d['note'] = 'x'
exceptions が list でない|d['exceptions'] = {}
EOF
}

@test "c4b) 文書が読めぬ・JSON でない・鍵の重なり・UTF-8 でない・無い、は落ちる" {
    local work
    for body in '{"version": 1, "exceptions": [' '{"version": 1, "version": 1, "exceptions": []}' '[]' ''; do
        work="$(make_product)"
        printf '%s' "$body" > "$work/.github/code-scan-exceptions.json"
        run run_check "$work" check-code-exceptions.sh
        echo "$body -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
    done
    work="$(make_product)"
    printf '\377\376' > "$work/.github/code-scan-exceptions.json"
    run run_check "$work" check-code-exceptions.sh
    [ "$status" -eq 1 ]
    work="$(make_product)"
    rm "$work/.github/code-scan-exceptions.json"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot be read"* ]]
}

@test "c4c) entry の中の鍵の重なりも落ちる" {
    local work
    work="$(make_product)"
    cat > "$work/.github/code-scan-exceptions.json" <<'EOF'
{"version": 1, "exceptions": [{"rule": "rules.a", "rule": "rules.b", "path": "x", "code": "y", "status": "not_affected",
 "justification": "inline_mitigations_already_exist", "impact_statement": "z", "timestamp": "2026-12-01T00:00:00Z"}]}
EOF
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"twice"* ]]
}

@test "c5) .semgrepignore は、どの深さでも、追われても追われずとも落ちる" {
    local work name
    for name in .semgrepignore sub/.semgrepignore a/b/.semgrepignore; do
        work="$(make_product)"
        mkdir -p "$(dirname "$work/$name")"
        echo "tests/" > "$work/$name"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
        run run_check "$work" check-code-exceptions.sh
        echo "$name -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"a .semgrepignore would change"* ]]
    done
    # 根の追われぬ .semgrepignore も Semgrep は読む
    work="$(make_product)"
    echo "tests/" > "$work/.semgrepignore"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
}

@test "c6) 例外の無い finding は落ち、entry に要る字(rule・path・code)を出す" {
    local work
    work="$(make_product)"
    write_exceptions "$work" "d['exceptions'] = []"
    write_run "$work"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *'no exception covers the finding of rules.php.lang.security.exec-use at line 2'* ]]
    [[ "$output" == *'"exec('\''git -C '\'' . escapeshellarg($path)'* ]]
}

@test "c6b) 例外のある finding は通り、期限を出す(whole と diff の両方)" {
    local work mode
    for mode in whole diff; do
        work="$(make_product)"
        write_exceptions "$work"
        write_run "$work"
        run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=$mode
        echo "$mode -> $status"
        echo "$output"
        [ "$status" -eq 0 ]
        [[ "$output" == *"excepted until"*"src/a.php:2"* ]]
        [[ "$output" == *"1 finding(s), all excepted (1)"* ]]
    done
}

@test "c6c) 行が動いても entry は効き、行の字が変われば効かぬ" {
    local work
    work="$(make_product)"
    write_exceptions "$work"
    # 上に 2 行足した: finding の行は 4
    write_run "$work" "t[1:1] = ['// a', '// b', t[1]]; f[0]['start']['line'] = f[0]['end']['line'] = 4"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
    # 字が変わった(引数の quoting を外した)
    write_run "$work" "t[1] = '    exec(\"git -C \" . \$path . \" rev-parse HEAD\", \$out);'"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no exception covers"* ]]
    # 字の違いが空白の数と tab だけなら、同じ物として効く(normal の形にすると同じ)
    write_run "$work" "t[1] = \"\\texec('git -C '   .  escapeshellarg(\$path) . ' rev-parse HEAD',  \$out);\""
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "c6d) 同じ字の finding が 2 つで entry が 1 つなら、2 つ目は落ちる" {
    local work
    work="$(make_product)"
    write_exceptions "$work"
    write_run "$work" "t.insert(2, t[1]); f.append(dict(f[0], start={'line': 3, 'col': 5, 'offset': 80}, end={'line': 3, 'col': 60, 'offset': 140}))"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"at line 3"* ]]
    [[ "$output" != *"at line 2"* ]]
    # entry を 2 つにすれば通る
    write_exceptions "$work" "d['exceptions'] = [e, dict(e)]"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "c6e) 別の rule・別の file の entry は効かぬ" {
    local work change
    for change in "e['rule'] = 'rules.php.lang.security.unlink-use'" "e['path'] = 'src/b.php'"; do
        work="$(make_product)"
        write_exceptions "$work" "$change"
        write_run "$work"
        run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff
        echo "$change -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"no exception covers"* ]]
    done
}

@test "c6f) 複数行の finding は、行の範囲の字を改行でつないだ形で効く" {
    local work
    work="$(make_product)"
    write_exceptions "$work" "e['code'] = 'exec(\$a,\n\$b);'"
    write_run "$work" "t[1:2] = ['    exec(\$a,', '        \$b);']; f[0]['end']['line'] = 3"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "c7) 何にも当たらぬ entry は、whole なら落ち、diff なら数えるだけ" {
    local work
    work="$(make_product)"
    write_exceptions "$work"
    write_run "$work" "f.clear()"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"covers no finding"* ]]
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 exception(s) not used in this run (diff)"* ]]
}

@test "c7b) 期限切れの entry は、finding を覆っていても落ちる" {
    local work
    work="$(make_product)"
    write_exceptions "$work" "e['timestamp'] = '$(ago_day 120)'"
    write_run "$work"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"older than 90 days"* ]]
}

@test "c8) Semgrep の error・走査 0 件・形の違う出力は落ちる(warn は通る)" {
    local work
    work="$(make_product)"
    write_exceptions "$work"
    write_run "$work" "d['errors'] = [{'code': 3, 'level': 'error', 'type': 'Rule parse error', 'path': 'src/a.php'}]"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Semgrep reported an error"* ]]
    write_run "$work" "d['errors'] = [{'code': 3, 'level': 'warn', 'type': 'Timeout', 'path': 'src/a.php'}]"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"::warning"*"Semgrep reported a warn"* ]]
    write_run "$work" "d['paths'] = {'scanned': [], 'skipped': []}; f.clear()"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"scanned no file"* ]]
    # 変更が code に触れぬ run(diff)は 0 件を読む。それは正しい
    write_run "$work" "d['paths'] = {'scanned': [], 'skipped': []}; f.clear()"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff
    echo "$output"
    [ "$status" -eq 0 ]
    echo '{"hello": 1}' > "$work/semgrep.json"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff
    echo "$output"
    [ "$status" -eq 1 ]
    printf 'not json' > "$work/semgrep.json"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff
    [ "$status" -eq 1 ]
    run run_check "$work" check-code-exceptions.sh --results="$work/nothing.json" --mode=diff
    [ "$status" -eq 1 ]
}

@test "c8b) 使い方の誤りは 2" {
    local work
    work="$(make_product)"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json"
    [ "$status" -eq 2 ]
    run run_check "$work" check-code-exceptions.sh --mode=whole
    [ "$status" -eq 2 ]
    run run_check "$work" check-code-exceptions.sh --nope
    [ "$status" -eq 2 ]
}

@test "c9) scan-code.sh は、壊れた例外・.semgrepignore のとき、rules を取りに行く前に落ちる" {
    local work
    work="$(make_product)"
    # この試験は網を使わぬ: rules の取得より前の関門だけを見る。RULE_DIRS は試験の写しの中でだけ入れる
    sed -i 's|^RULE_DIRS=()|RULE_DIRS=(php/lang)|' "$work/scripts/ci/scan-code.sh"
    # rules の取得(git fetch)だけ、呼ばれたら印を残して落とす(PATH の先頭の偽の git。他の呼びは本物へ通す)
    mkdir "$work/fakebin"
    printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = fetch ] && { echo fetch >> "%s/git-called"; exit 1; }; done\nexec /usr/bin/git "$@"\n' \
        "$BATS_TEST_TMPDIR" > "$work/fakebin/git"
    chmod +x "$work/fakebin/git"
    write_exceptions "$work" "e['status'] = 'affected'"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    rm -f "$BATS_TEST_TMPDIR/git-called"
    run env PATH="$work/fakebin:$PATH" TMPDIR="$BATS_TEST_TMPDIR" bash "$work/scripts/ci/scan-code.sh" --base=
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the exceptions of the code scan did not pass"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/git-called" ] || { cat "$BATS_TEST_TMPDIR/git-called"; false; }
}

leak_scan_tree() {
    local src="$1" words="$2" work
    work="$(mktemp -d "$BATS_TEST_TMPDIR/scan.XXXXXX")"
    cp -a "$src/." "$work/"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q -b main "$work"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        git -C "$work" -c user.name=tester -c user.email=tester@example.invalid -c core.hooksPath=/dev/null \
        commit -q -m "add files"
    [ "$(git -C "$work" ls-files | wc -l)" -eq "$(find "$src" -type f | wc -l)" ] || return 3
    python3 "$GATE" scan --repo "$work" --range HEAD --words-file "$words"
}

@test "c10) 雛形の全 file で leak_gate の当たりが 0(本物の試験 8 と同じ道)" {
    local words="${SHOGUN_LEAK_WORDS_FILE:-$HOME/.config/multi-agent-shogun/leak_words.txt}"
    run leak_scan_tree "$PRODUCT" "$words"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"commits=1 "*"findings=0 "* ]]
}

# ---- S-91(subtask_397m): 例外の file を素通りする道を塞ぐ ----

@test "c11) 走査した file の nosemgrep・nosem は落ちる。走査せぬ file は数えぬ" {
    local work
    work="$(make_product)"
    write_exceptions "$work"
    write_run "$work" "t[1] = t[1] + ' // nosemgrep'"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"line 2 has an inline nosemgrep comment"* ]]
    write_run "$work" "t[1] = t[1] + ' # nosem: rules.php.lang.security.exec-use'"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    [ "$status" -eq 1 ]
    [[ "$output" == *"inline nosemgrep comment"* ]]
    write_run "$work" "t.append('/* NoSemGrep */')"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    [ "$status" -eq 1 ]
    # 走査の一覧に無い file(例: 文書)の中の言及は数えぬ
    write_run "$work"
    printf 'The word nosemgrep in a document.\n' > "$work/NOTES.md"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "c11b) 走査の呼びは --disable-nosem・--x-ignore-semgrepignore-files・--max-target-bytes=0・--verbose を持ち、--error を持たぬ" {
    local call
    call="$(sed -n '/docker run/,/semgrep.json/p' "$PRODUCT/scripts/ci/scan-code.sh" | tr -d '\\\n')"
    echo "$call"
    for flag in --disable-nosem --x-ignore-semgrepignore-files --max-target-bytes=0 --verbose --metrics=off "--network none"; do
        [[ "$call" == *"$flag"* ]] || { echo "missing: $flag"; false; }
    done
    [[ "$call" != *" --error"* ]]
}

@test "c12) submodule(gitlink)は落ちる" {
    local work
    work="$(make_product)"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" update-index --add \
        --cacheinfo 160000,0123456789abcdef0123456789abcdef01234567,ext/sub
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"ext/sub"*"a submodule"* ]]
}

@test "c13) Semgrep が読まぬ名前の code は、--unread と --lowercase-only で落ちる" {
    local work
    work="$(make_product)"
    mkdir -p "$work/src"
    : > "$work/src/ok.php"; : > "$work/src/ok.phtml"; : > "$work/src/notes.txt"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    run run_check "$work" check-code-exceptions.sh '--unread=*.inc' '--unread=*.php[3-8]' '--lowercase-only=*.php' '--lowercase-only=*.phtml'
    echo "$output"
    [ "$status" -eq 0 ]
    local name
    for name in a.inc B.INC c.php5 d.php7 e.PHP f.Phtml; do
        : > "$work/src/$name"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
        run run_check "$work" check-code-exceptions.sh '--unread=*.inc' '--unread=*.php[3-8]' '--lowercase-only=*.php' '--lowercase-only=*.phtml'
        echo "$name -> $status"
        [ "$status" -eq 1 ]
        [[ "$output" == *"src/$name"*"the code scan does not read a file of this kind"* ]]
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" rm -q -f --cached "src/$name"
        rm -f "$work/src/$name"
    done
}

@test "c13b) scan-code.sh は UNREAD_CODE を検査へ渡し、rules を取りに行く前に落ちる" {
    local work
    work="$(make_product)"
    sed -i -e 's|^RULE_DIRS=()|RULE_DIRS=(php/lang)|' -e "s|^UNREAD_CODE=()|UNREAD_CODE=('*.inc')|" "$work/scripts/ci/scan-code.sh"
    mkdir -p "$work/fakebin"
    printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = fetch ] && { echo fetch >> "%s/git-called"; exit 1; }; done\nexec /usr/bin/git "$@"\n' \
        "$BATS_TEST_TMPDIR" > "$work/fakebin/git"
    chmod +x "$work/fakebin/git"
    : > "$work/src.inc"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    run env PATH="$work/fakebin:$PATH" TMPDIR="$BATS_TEST_TMPDIR" bash "$work/scripts/ci/scan-code.sh" --base=
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"src.inc"*"the code scan does not read a file of this kind"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/git-called" ] || { cat "$BATS_TEST_TMPDIR/git-called"; false; }
}

@test "c14) Semgrep が飛ばした file(size など)は落ちる。一覧が無い出力も落ちる" {
    local work
    work="$(make_product)"
    write_exceptions "$work"
    write_run "$work" "d['paths']['skipped'] = [{'path': 'src/big.php', 'reason': 'exceeded_size_limit'}]"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"src/big.php"*"Semgrep skipped this file (exceeded_size_limit)"* ]]
    write_run "$work" "del d['paths']['skipped']"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not list the skipped files"* ]]
}

@test "c15) 構文の error は finding になり、entry で覆える。error の無い飛ばしは落ちる" {
    local work
    work="$(make_product)"
    local syntax="d['errors'] = [{'code': 3, 'level': 'warn', 'type': 'Syntax error', 'path': 'src/a.php', 'message': 'Syntax error at line src/a.php:3:\\n \`}\` was unexpected'}]; d['paths']['skipped'] = [{'path': 'src/a.php', 'reason': 'analysis_failed_parser_or_internal_error'}]; f.clear()"
    write_exceptions "$work"
    write_run "$work" "$syntax"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *'rule "semgrep.syntax-error", path "src/a.php" and code "echo '"'"'done'"'"';"'* ]]
    # entry で覆うと通る(行の字が変われば、また落ちる)
    write_exceptions "$work" "e['rule'] = 'semgrep.syntax-error'; e['code'] = \"echo 'done';\""
    write_run "$work" "$syntax"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"semgrep.syntax-error"* ]]
    # PartialParsing は type の中の範囲で行を取る
    write_exceptions "$work" "e['rule'] = 'semgrep.partial-parsing'; e['code'] = \"exec('git -C ' . escapeshellarg(\$path) . ' rev-parse HEAD', \$out);\\necho 'done';\""
    write_run "$work" "d['errors'] = [{'code': 3, 'level': 'warn', 'type': ['PartialParsing', [{'path': 'src/a.php', 'start': {'line': 2, 'col': 1, 'offset': 0}, 'end': {'line': 3, 'col': 1, 'offset': 9}}]], 'path': 'src/a.php'}]; f.clear()"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
    # error が無いのに「解析に失敗」で飛ばされた file は覆えぬ
    write_run "$work" "d['paths']['skipped'] = [{'path': 'src/a.php', 'reason': 'analysis_failed_parser_or_internal_error'}]"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Semgrep skipped this file (analysis_failed_parser_or_internal_error)"* ]]
}

@test "c16) 文書(README)は、全て読む・nosemgrep を落とす・構文の error・毎朝の読みを言う" {
    local readme="$WORKFLOWS/README.md"
    grep -q 'tests included' "$readme"
    grep -q 'nosemgrep' "$readme"
    grep -q 'semgrep.syntax-error' "$readme"
    grep -q 'every morning' "$readme"
    # 訳の語は code に意味を成す 3 つ(OpenVEX の他の 2 つは code の finding に当たらぬ)
    grep -q 'vulnerable_code_not_in_execute_path' "$readme"
    grep -q 'vulnerable_code_cannot_be_controlled_by_adversary' "$readme"
    grep -q 'inline_mitigations_already_exist' "$readme"
    ! grep -q 'one of the five of OpenVEX' "$readme"
    # Semgrep の版を上げる時の e2e のやり直し(内部の旗・timeout は未確認)
    grep -q 'Semgrep image' "$readme"
    grep -q -- '--x-ignore-semgrepignore-files' "$readme"
    grep -q 'timeout' "$readme"
}
