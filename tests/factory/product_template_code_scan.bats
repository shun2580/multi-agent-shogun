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

# diff の走り(--mode=diff は --base を要する)。基の commit は使い捨ての repo の今の木で、例外の文書だけは空にして
# 取る(entry は『この変更が足した新しい物』になる)。第 3 引数が old なら、今の例外の文書のまま取る(entry は基に既に在った物)。
# 出力と status は run と同じに $output・$status に入る。
diff_check() {
    local work=$1 json=${2:-semgrep.json} keep=${3:-} base kept=""
    local doc="$work/.github/code-scan-exceptions.json"
    if [ "$keep" != old ] && [ -f "$doc" ]; then
        kept="$(cat "$doc")"
        printf '{"version": 1, "exceptions": []}\n' > "$doc"
    fi
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" -c user.name=tester -c user.email=tester@example.invalid \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m base
    base="$(git -C "$work" rev-parse HEAD)"
    if [ -n "$kept" ]; then printf '%s\n' "$kept" > "$doc"; fi
    run run_check "$work" check-code-exceptions.sh --results="$work/$json" --mode=diff --base="$base"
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
        if [ "$mode" = diff ]; then
            diff_check "$work"
        else
            run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
        fi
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
        diff_check "$work" semgrep.json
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

@test "c6g) diff: 基に在った entry は新しい copy を覆わず、足した entry(1 つ多い)は覆う。基に無い entry は覆う" {
    local work
    work="$(make_product)"
    # 木は同じ字の行が 2 つ。diff の出力は新しい 3 行目だけ。entry は基(old)にも 1 つ在る
    write_exceptions "$work"
    write_run "$work" "t.insert(2, t[1]); f[0]['start']['line'] = f[0]['end']['line'] = 3"
    diff_check "$work" semgrep.json old
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no exception covers the finding of rules.php.lang.security.exec-use at line 3"* ]]
    [[ "$output" == *"new copy of a line that an exception of the base commit covers"* ]]
    # 基は entry 1 つ。変更で 2 つにすれば(1 つは基に在った物・1 つは足した物)、新しい copy は足した entry が覆う
    local base
    base="$(commit_all "$work" "one entry")"
    write_exceptions "$work" "d['exceptions'] = [e, dict(e)]"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff --base="$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"excepted until"*"src/a.php:3"* ]]
    # 基に entry が無ければ(足した物)、1 つで覆う
    write_exceptions "$work"
    diff_check "$work"
    echo "$output"
    [ "$status" -eq 0 ]
    # 基の文書が読めぬ・基が commit でないなら、新旧が分からぬので落ちる
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff --base=0000000000000000000000000000000000000000
    echo "$output"
    [ "$status" -eq 1 ]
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
    diff_check "$work" semgrep.json
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 exception(s) not used in this run (diff)"* ]]
}

@test "c7b) 期限切れの entry は、finding を覆っていても落ちる" {
    local work
    work="$(make_product)"
    write_exceptions "$work" "e['timestamp'] = '$(ago_day 120)'"
    write_run "$work"
    diff_check "$work" semgrep.json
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
    write_run "$work" "d['errors'] = [{'code': 3, 'level': 'warn', 'type': 'Lexical error', 'path': 'src/a.php'}]"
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
    diff_check "$work" semgrep.json
    echo "$output"
    [ "$status" -eq 0 ]
    echo '{"hello": 1}' > "$work/semgrep.json"
    diff_check "$work" semgrep.json
    echo "$output"
    [ "$status" -eq 1 ]
    printf 'not json' > "$work/semgrep.json"
    diff_check "$work" semgrep.json
    [ "$status" -eq 1 ]
    diff_check "$work" nothing.json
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
    # diff は新旧の entry を分けるので --base を要する
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff
    [ "$status" -eq 2 ]
    [[ "$output" == *"--mode=diff needs --base"* ]]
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

@test "c11b) 走査は semgrep へ --disable-nosem・--x-ignore-semgrepignore-files・--max-target-bytes=0・--verbose を渡し、--error を渡さぬ" {
    # scan-code.sh を丸ごと打ち、偽の docker と semgrep が実に受けた引数を読む(字の在りは見ぬ)。
    # 規則の repo は手元の使い捨てに差し替える(網も Docker も使わぬ)
    local work rules sha bin="$BATS_TEST_TMPDIR/bin" flag
    work="$(make_product)"
    rules="$(mktemp -d "$BATS_TEST_TMPDIR/rules.XXXXXX")"
    mkdir -p "$rules/lang" "$bin"
    printf 'rules: []\n' > "$rules/lang/rule.yaml"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q -b main "$rules"
    sha="$(commit_all "$rules" rules)"
    sed -i -e "s|^RULES_REPOSITORY=.*|RULES_REPOSITORY=\"$rules\"|" -e "s|^RULES_COMMIT=.*|RULES_COMMIT=\"$sha\"|" \
        -e 's|^RULE_DIRS=()|RULE_DIRS=(lang)|' "$work/scripts/ci/scan-code.sh"
    cat > "$bin/docker" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_DIR/docker.args"
while [ $# -gt 0 ] && [ "$1" != semgrep ]; do
    case $1 in *:/out) export FAKE_OUT=${1%:/out} ;; esac
    shift
done
exec "$@"
SH
    cat > "$bin/semgrep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_DIR/semgrep.args"
printf '{"results": [], "errors": [], "paths": {"scanned": ["scripts/ci/scan-code.sh"], "skipped": []}}\n' \
    > "$FAKE_OUT/semgrep.json"
SH
    chmod +x "$bin/docker" "$bin/semgrep"
    export FAKE_DIR="$BATS_TEST_TMPDIR" PATH="$bin:$PATH"
    run run_check "$work" scan-code.sh
    echo "$output"
    [ "$status" -eq 0 ]
    cat "$FAKE_DIR/semgrep.args"
    for flag in --disable-nosem --x-ignore-semgrepignore-files --max-target-bytes=0 --verbose --metrics=off; do
        grep -qxF -e "$flag" "$FAKE_DIR/semgrep.args" || { echo "missing: $flag"; false; }
    done
    [ "$(grep -c -e '^--error' "$FAKE_DIR/semgrep.args")" -eq 0 ]
    [ "$(grep -A1 -xF -e --network "$FAKE_DIR/docker.args" | tail -n 1)" = none ]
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

@test "c15b) 時間切れ・メモリ切れの警告は、skipped の一覧に載らずとも落ちる(warn でも)。他の警告は通る" {
    local work type
    work="$(make_product)"
    write_exceptions "$work"
    for type in 'Timeout' 'Out of memory' 'OutOfMemory' 'Out_of_memory' 'timeout'; do
        write_run "$work" "d['errors'] = [{'code': 28, 'level': 'warn', 'type': '$type', 'path': 'src/a.php', 'message': 'Semgrep exceeded timeout'}]"
        run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
        echo "$type: $output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"Semgrep gave up on this file ($type, level warn)"* ]]
        diff_check "$work" semgrep.json
        [ "$status" -eq 1 ]
        [[ "$output" == *"Semgrep gave up on this file ($type, level warn)"* ]]
    done
    # skipped にも載る本物の形でも落ちる(重ねの守り。載らぬ形でも上で落ちた)
    write_run "$work" "d['errors'] = [{'code': 28, 'level': 'warn', 'type': 'Timeout', 'path': 'src/a.php'}]; d['paths']['skipped'] = [{'path': 'src/a.php', 'reason': 'analysis_failed_parser_or_internal_error'}]"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    [ "$status" -eq 1 ]
    # 'PartialParsing' の範囲に timeout の字が在る path があっても、時間切れとは読まれぬ(型の頭だけを見る)
    write_exceptions "$work" "e['rule'] = 'semgrep.partial-parsing'; e['path'] = 'src/a.php'; e['code'] = \"exec('git -C ' . escapeshellarg(\$path) . ' rev-parse HEAD', \$out);\\necho 'done';\""
    write_run "$work" "d['errors'] = [{'code': 3, 'level': 'warn', 'type': ['PartialParsing', [{'path': 'src/a.php', 'start': {'line': 2, 'col': 1, 'offset': 0}, 'end': {'line': 3, 'col': 1, 'offset': 9}}]], 'path': 'src/timeout.php'}]; f.clear()"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
}

# diff の走り: 構文の error は、触れた file ごとに毎回出る。基が既に覆っていた物(例外か負債)は新しくない。
# 基に無い新しい構文の error は今どおり落ちる。
@test "c15c) diff: 基が既に覆っていた構文の error は、file に触れても通る。新しい構文の error は落ちる" {
    local work
    work="$(make_product)"
    local syntax="d['errors'] = [{'code': 3, 'level': 'warn', 'type': 'Syntax error', 'path': 'src/a.php', 'message': 'Syntax error at line src/a.php:3:\\n \`}\` was unexpected'}]; d['paths']['skipped'] = [{'path': 'src/a.php', 'reason': 'analysis_failed_parser_or_internal_error'}]; f.clear()"
    # (1) 基の例外が覆っていた構文の error: 通る
    write_exceptions "$work" "e['rule'] = 'semgrep.syntax-error'; e['code'] = \"echo 'done';\""
    write_run "$work" "$syntax"
    diff_check "$work" semgrep.json old
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"known since the base commit (exception 1): src/a.php:3 semgrep.syntax-error"* ]]
    [[ "$output" == *"0 exception(s) not used"* ]]
    # (2) 基に例外が無い(新しい構文の error)は落ちる
    write_exceptions "$work"
    write_run "$work" "$syntax"
    diff_check "$work" semgrep.json old
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no exception covers the finding of semgrep.syntax-error"* ]]
    # (3) 基の例外があっても、同じ字の 2 つ目(新しい物)は、足した entry が無ければ落ちる
    write_exceptions "$work" "e['rule'] = 'semgrep.syntax-error'; e['code'] = \"echo 'done';\""
    write_run "$work" "$syntax; d['errors'].append(dict(d['errors'][0]))"
    diff_check "$work" semgrep.json old
    echo "$output"
    [ "$status" -eq 1 ]
    # (4) 基の例外があっても、行の字が変われば(新しい誤り)落ちる
    write_exceptions "$work" "e['rule'] = 'semgrep.syntax-error'; e['code'] = \"echo 'other';\""
    write_run "$work" "$syntax"
    diff_check "$work" semgrep.json old
    echo "$output"
    [ "$status" -eq 1 ]
    # (5) 基の負債が覆っていた構文の error: 通る(負債の件数は変えぬ)
    write_exceptions "$work" "d['exceptions'] = []"
    write_debt "$work" "e['rule'] = 'semgrep.syntax-error'; e['code'] = \"echo 'done';\""
    write_run "$work" "$syntax"
    diff_check "$work" semgrep.json old
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"known since the base commit (debt 1): src/a.php:3 semgrep.syntax-error"* ]]
    # (6) 基に負債が無ければ(基の後で足した負債は)落ちる
    write_debt "$work" "d['debts'] = []; d['limit'] = 0"
    write_run "$work" "$syntax"
    diff_check "$work" semgrep.json old
    write_debt "$work" "e['rule'] = 'semgrep.syntax-error'; e['code'] = \"echo 'done';\""
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=diff --base="$(git -C "$work" rev-parse HEAD)"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the debt lists a finding that the debt of the base commit did not"* ]]
    # (7) 普通の finding は変わらず新しい物として落ちる(基の例外は新しい copy を覆わぬ)
    write_exceptions "$work"
    write_debt "$work" "d['debts'] = []; d['limit'] = 0"
    write_run "$work"
    diff_check "$work" semgrep.json old
    [ "$status" -eq 1 ]
}

@test "c16) 文書(README)は、全て読む・nosemgrep を落とす・構文の error・毎朝の読みを言う" {
    local readme="$WORKFLOWS/README.md"
    grep -q 'tests included' "$readme"
    grep -q 'a scanned file has an inline Semgrep suppression comment' "$readme"
    grep -q 'inline Semgrep suppression comment is ignored and fails the check' "$readme"
    grep -q 'semgrep.syntax-error' "$readme"
    grep -q 'every morning' "$readme"
    # 訳の語は code に意味を成す 3 つ(OpenVEX の他の 2 つは code の finding に当たらぬ)
    grep -q 'vulnerable_code_not_in_execute_path' "$readme"
    grep -q 'vulnerable_code_cannot_be_controlled_by_adversary' "$readme"
    grep -q 'inline_mitigations_already_exist' "$readme"
    ! grep -q 'one of the five of OpenVEX' "$readme" || false
    # Semgrep の版を上げる時の e2e のやり直し(内部の旗・timeout は未確認)
    grep -q 'Semgrep image' "$readme"
    grep -q -- '--x-ignore-semgrepignore-files' "$readme"
    grep -q 'timeout' "$readme"
}

@test "c17) 雛形の観点表と ADD-PRODUCT は、登録簿の image を持つ製品に REQUIRE_REGISTRY_IMAGE=1 の点検を言う" {
    grep -q 'REQUIRE_REGISTRY_IMAGE=1' "$PRODUCT/docs/review-checklist.md"
    grep -q 'scripts/ci/scan-images.sh' "$PRODUCT/docs/review-checklist.md"
    grep -q 'REQUIRE_REGISTRY_IMAGE' "$TPL/ADD-PRODUCT.md"
    grep -q "grep -nE '^REQUIRE_REGISTRY_IMAGE=' scripts/ci/scan-images.sh" "$TPL/ADD-PRODUCT.md"
    # 共通の節(Common rules)は字を変えぬ: 点検は製品の節の側に在る
    local common
    common="$(sed -n '/^## Common rules$/,/^## Rules of this product$/p' "$PRODUCT/docs/review-checklist.md")"
    [[ "$common" != *REQUIRE_REGISTRY_IMAGE* ]]
}

# ---- 殿の命 factory67(subtask_399f): 既知の負債(訳が書けぬ指摘を別の file で持つ) ----

# 試験用の負債の文書を書く。引数: 写し、替える python の式(e=entry, d=文書。省略で替えぬ)。
# 基は limit 1・entry 1 つ(src/a.php の 2 行目の exec)・timestamp は今から 1 日前。
write_debt() {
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
}
d = {"version": 1, "limit": 1, "timestamp": ago(1), "debts": [e]}
exec(change)
with open(work + "/.github/code-scan-debt.json", "w", encoding="utf-8") as handle:
    json.dump(d, handle, indent=2)
PY
}

# 使い捨ての repo の全 file を 1 commit にして、その hash を出す(試験の repo の中だけ)
commit_all() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$1" add -A -f
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$1" -c user.name=tester -c user.email=tester@example.invalid \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m "$2"
    git -C "$1" rev-parse HEAD
}

# 負債だけが finding を覆う木(例外は空)。引数: 写し、write_run の式、write_debt の式
debt_product() {
    write_exceptions "$1" "d['exceptions'] = []"
    write_run "$1" "${2:-pass}"
    write_debt "$1" "${3:-pass}"
}

@test "d1) 雛形に負債の文書が在り、limit 0・空で、検査を通り、黙らせた件数の一行を出す" {
    [ -s "$PRODUCT/.github/code-scan-debt.json" ]
    python3 - "$PRODUCT/.github/code-scan-debt.json" <<'PY'
import json
import sys

d = json.load(open(sys.argv[1]))
assert d["limit"] == 0 and d["debts"] == [] and d["version"] == 1, d
PY
    local work
    work="$(make_product)"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"0 valid exception(s)"* ]]
    [[ "$output" == *"silenced: excepted with a reason 0 (none); known debt 0 (limit 0)"* ]]
}

@test "d2) 上限ちょうどの負債は whole の finding を覆って通る・件数と期限の一行。diff の finding は覆わぬ" {
    local work
    work="$(make_product)"
    debt_product "$work"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"known debt (debt 1): src/a.php:2 rules.php.lang.security.exec-use"* ]]
    [[ "$output" == *"1 finding(s), all settled (excepted 0, known debt 1)"* ]]
    [[ "$output" == *"known debt 1 (limit 1, until 20"* ]]
    # diff の run の finding は全部新しい(古い物は run に無い)。負債は元の行の物ゆえ、diff では何も覆わぬ
    diff_check "$work"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no exception covers the finding of rules.php.lang.security.exec-use at line 2"* ]]
    [[ "$output" == *"new copy of a line that the known debt carries"* ]]
}

@test "d2b) diff: 負債のある行の同じ字の 2 つ目(新しい finding だけの出力)は落ち、whole は 2 件目を落とす" {
    local work
    work="$(make_product)"
    # 木は同じ字の行が 2 つ(2 行目と 3 行目)。負債は元の 1 件。diff の出力は新しい 3 行目だけ
    debt_product "$work" "t.insert(2, t[1]); f[0]['start']['line'] = f[0]['end']['line'] = 3"
    diff_check "$work"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"at line 3"* ]]
    [[ "$output" == *"new copy of a line"* ]]
    [[ "$output" != *"known debt (debt"* ]]
    # whole は 2 件とも読むので、負債が 1 件目を覆い、2 つ目は落ちる(毎日の走りの守りは変わらぬ)
    debt_product "$work" "t.insert(2, t[1]); f.append(dict(f[0], start={'line': 3, 'col': 5, 'offset': 80}, end={'line': 3, 'col': 60, 'offset': 140}))"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"at line 3"* ]]
    [[ "$output" != *"at line 2"* ]]
}

@test "d3) 負債の数が上限を超えれば落ち、下回っても落ちる(上限は常に実の数と同じ)" {
    local work
    work="$(make_product)"
    write_debt "$work" "d['debts'] = [e, dict(e, code='exec(\$x);')]"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the debt lists 2 finding(s) but the limit is 1"* ]]
    write_debt "$work" "d['limit'] = 2"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the limit is 2 but the debt lists 1 finding(s): lower the limit to 1"* ]]
    write_debt "$work" "d['limit'] = 0; d['debts'] = []"
    run run_check "$work" check-code-exceptions.sh
    [ "$status" -eq 0 ]
    # 上限 0 に負債が 1 つ
    write_debt "$work" "d['limit'] = 0"
    run run_check "$work" check-code-exceptions.sh
    [ "$status" -eq 1 ]
}

@test "d4) 負債の束の期限は 90 日: 89 日は通り・91 日と未来は落ち・14 日以内は警告・空の束は切れぬ" {
    local work days
    for days in 0 1 60 89; do
        work="$(make_product)"
        write_debt "$work" "d['timestamp'] = '$(ago_day "$days")'"
        run run_check "$work" check-code-exceptions.sh
        echo "-$days -> $status"
        [ "$status" -eq 0 ]
    done
    work="$(make_product)"
    write_debt "$work" "d['timestamp'] = '$(ago_day 80)'"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"::warning"*"the debt expires on"* ]]
    write_debt "$work" "d['timestamp'] = '$(ago_day 91)'"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the debt is older than 90 days"* ]]
    write_debt "$work" "d['timestamp'] = '2999-01-01T00:00:00Z'"
    run run_check "$work" check-code-exceptions.sh
    [ "$status" -eq 1 ]
    [[ "$output" == *"timestamp lies in the future"* ]]
    for stamp in 2026-12-01T00:00:00 2026-12-01 5; do
        write_debt "$work" "d['timestamp'] = '$stamp'"
        run run_check "$work" check-code-exceptions.sh
        echo "$stamp -> $status"
        [ "$status" -eq 1 ]
    done
    # 空の束(limit 0)は古い timestamp でも切れぬ
    write_debt "$work" "d['limit'] = 0; d['debts'] = []; d['timestamp'] = '$(ago_day 400)'"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "d5) 同じ rule の新しい場所は負債に数えず落ちる(字が違う・同じ字の 2 つ目)" {
    local work
    work="$(make_product)"
    # 字の違う場所の finding(負債は元の 1 件だけ): 新しい指摘として落ち、負債は未使用
    debt_product "$work" "t[1] = '    exec(\$other);'"
    diff_check "$work" semgrep.json
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no exception covers the finding of rules.php.lang.security.exec-use at line 2"* ]]
    [[ "$output" == *"the debt takes no new finding"* ]]
    # 同じ字が 2 か所で負債は 1 件: 2 つ目は落ちる
    debt_product "$work" "t.insert(2, t[1]); f.append(dict(f[0], start={'line': 3, 'col': 5, 'offset': 80}, end={'line': 3, 'col': 60, 'offset': 140}))"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"at line 3"* ]]
    [[ "$output" != *"at line 2"* ]]
    # 別の file・別の rule の負債は効かぬ
    local change
    for change in "e['path'] = 'src/b.php'" "e['rule'] = 'rules.php.lang.security.unlink-use'"; do
        debt_product "$work" pass "$change"
        diff_check "$work" semgrep.json
        echo "$change -> $status"
        [ "$status" -eq 1 ]
        [[ "$output" == *"no exception covers"* ]]
    done
}

@test "d6) 訳つきの例外と負債に同じ指摘が重なれば落ちる。別の指摘なら両方持てる" {
    local work
    work="$(make_product)"
    write_exceptions "$work"
    write_debt "$work"
    write_run "$work"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is in the exceptions and in the debt"* ]]
    # 重なりは finding が無くても(file だけでも)落ちる
    run run_check "$work" check-code-exceptions.sh
    [ "$status" -eq 1 ]
    # 別の指摘(字が違う): 例外が元の 1 件・負債が別の 1 件。2 つの finding をそれぞれが覆う
    write_run "$work" "t.insert(2, 'exec(\$x);'); f.append(dict(f[0], start={'line': 3, 'col': 5, 'offset': 80}, end={'line': 3, 'col': 12, 'offset': 90}))"
    write_debt "$work" "e['code'] = 'exec(\$x);'"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"2 finding(s), all settled (excepted 1, known debt 1)"* ]]
    [[ "$output" == *"excepted with a reason 1 (inline_mitigations_already_exist 1); known debt 1 (limit 1"* ]]
}

@test "d7) 壊れた負債の文書は落ちる(読めぬ・鍵・型・形・負債に訳を書く)" {
    local work label change
    while IFS='|' read -r label change; do
        work="$(make_product)"
        write_debt "$work" "$change"
        run run_check "$work" check-code-exceptions.sh
        echo "$label -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
    done <<EOF
負債に訳(impact_statement)|e['impact_statement'] = 'safe'
負債に justification|e['justification'] = 'inline_mitigations_already_exist'
負債に timestamp|e['timestamp'] = '2026-12-01T00:00:00Z'
鍵が足りぬ|del e['code']
rule が glob|e['rule'] = 'rules.php.*'
rule に空白|e['rule'] = 'rules.php exec-use'
path が glob|e['path'] = 'src/*.php'
path が絶対|e['path'] = '/src/a.php'
path に ..|e['path'] = 'src/../src/a.php'
code が空|e['code'] = ''
code の頭に空白|e['code'] = '  exec(\$x);'
code に二重の空白|e['code'] = 'exec(\$x,  \$y);'
負債が object でない|d['debts'] = ['x']; 
debts が list でない|d['debts'] = {}
limit が文字|d['limit'] = '1'
limit が真偽|d['limit'] = True
limit が負|d['limit'] = -1
limit が小数|d['limit'] = 1.5
limit が無い|del d['limit']
timestamp が無い|del d['timestamp']
version が 2|d['version'] = 2
文書に余分な鍵|d['note'] = 'x'
文書が list|d = []
EOF
}

@test "d7b) 負債の文書が読めぬ・JSON でない・鍵の重なり・UTF-8 でない・無い、は落ちる" {
    local work body
    for body in '{"version": 1, "limit": 0, "timestamp": "2026-12-01T00:00:00Z", "debts": [' \
        '{"version": 1, "limit": 0, "limit": 0, "timestamp": "2026-12-01T00:00:00Z", "debts": []}' '[]' ''; do
        work="$(make_product)"
        printf '%s' "$body" > "$work/.github/code-scan-debt.json"
        run run_check "$work" check-code-exceptions.sh
        echo "$body -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
    done
    work="$(make_product)"
    printf '\377\376' > "$work/.github/code-scan-debt.json"
    run run_check "$work" check-code-exceptions.sh
    [ "$status" -eq 1 ]
    work="$(make_product)"
    rm "$work/.github/code-scan-debt.json"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"code-scan-debt.json cannot be read"* ]]
    # entry の中の鍵の重なり
    work="$(make_product)"
    cat > "$work/.github/code-scan-debt.json" <<'EOF'
{"version": 1, "limit": 1, "timestamp": "2026-12-05T00:00:00Z", "debts": [{"rule": "rules.a", "rule": "rules.b", "path": "x", "code": "y"}]}
EOF
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"twice"* ]]
}

@test "d8) 何にも当たらぬ負債は、whole なら落ち(消して上限も下げよ)、diff なら数えるだけ" {
    local work
    work="$(make_product)"
    debt_product "$work" "f.clear()"
    run run_check "$work" check-code-exceptions.sh --results="$work/semgrep.json" --mode=whole
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"debt 1 (rules.php.lang.security.exec-use src/a.php) covers no finding"*"lower the limit"* ]]
    diff_check "$work" semgrep.json
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"0 finding(s), all excepted (0); 0 exception(s) not used in this run (diff)"* ]]
}

@test "d9) 期限切れの負債は finding を覆っていても落ちる" {
    local work
    work="$(make_product)"
    debt_product "$work" pass "d['timestamp'] = '$(ago_day 120)'"
    diff_check "$work" semgrep.json
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the debt is older than 90 days"* ]]
}

@test "d10) 黙らせた件数と訳の内訳(語ごと)・負債の件数と上限と期限の一行" {
    local work
    work="$(make_product)"
    write_exceptions "$work" "d['exceptions'] = [e, dict(e, justification='vulnerable_code_not_in_execute_path', code='exec(\$x);'), dict(e, code='exec(\$y);')]"
    write_debt "$work" "d['limit'] = 2; d['debts'] = [dict(e, code='exec(\$p);'), dict(e, code='exec(\$q);')]"
    run run_check "$work" check-code-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"silenced: excepted with a reason 3 (vulnerable_code_not_in_execute_path 1, inline_mitigations_already_exist 2); known debt 2 (limit 2, until 20"* ]]
}

@test "d11) --base: 同じ file・上限を下げて負債を減らす・新しい file は通る" {
    local work base
    work="$(make_product)"
    write_debt "$work" "d['limit'] = 2; d['timestamp'] = '$(ago_day 5)'; d['debts'] = [e, dict(e, code='exec(\$x);')]"
    base="$(commit_all "$work" base)"
    run run_check "$work" check-code-exceptions.sh --base="$base"
    echo "$output"
    [ "$status" -eq 0 ]
    # 1 件払い、上限を 1 に下げ、timestamp を新しくする(払った分が時を買う)
    write_debt "$work" "d['limit'] = 1; d['debts'] = [e]"
    run run_check "$work" check-code-exceptions.sh --base="$base"
    echo "$output"
    [ "$status" -eq 0 ]
    # 負債が無かった commit の上では、文書は新しく、比べぬ
    local empty
    empty="$(make_product)"
    rm "$empty/.github/code-scan-debt.json"
    base="$(commit_all "$empty" without)"
    cp "$work/.github/code-scan-debt.json" "$empty/.github/code-scan-debt.json"
    run run_check "$empty" check-code-exceptions.sh --base="$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the document is new and is not compared"* ]]
}

@test "d12) --base: 上限が上がる・負債が増える(入れ替え)・払わずに timestamp を新しくする、は落ちる" {
    local work base
    work="$(make_product)"
    write_debt "$work" "d['limit'] = 2; d['timestamp'] = '$(ago_day 5)'; d['debts'] = [e, dict(e, code='exec(\$x);')]"
    base="$(commit_all "$work" base)"
    # 上限を上げて負債を足す
    write_debt "$work" "d['limit'] = 3; d['timestamp'] = '$(ago_day 5)'; d['debts'] = [e, dict(e, code='exec(\$x);'), dict(e, code='exec(\$z);')]"
    run run_check "$work" check-code-exceptions.sh --base="$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the limit rose from 2 to 3"* ]]
    [[ "$output" == *"a new finding is not added to the debt"* ]]
    # 件数は同じで 1 件を入れ替える(払って新しい指摘を足す)
    write_debt "$work" "d['limit'] = 2; d['timestamp'] = '$(ago_day 5)'; d['debts'] = [e, dict(e, code='exec(\$new);')]"
    run run_check "$work" check-code-exceptions.sh --base="$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"lists a finding that the debt of the base commit did not"* ]]
    # 同じ負債を 2 回に増やす(同じ字の重なり)
    write_debt "$work" "d['limit'] = 2; d['timestamp'] = '$(ago_day 5)'; d['debts'] = [e, dict(e)]"
    run run_check "$work" check-code-exceptions.sh --base="$base"
    echo "$output"
    [ "$status" -eq 1 ]
    # 何も払わずに timestamp だけ新しくする
    write_debt "$work" "d['limit'] = 2; d['debts'] = [e, dict(e, code='exec(\$x);')]"
    run run_check "$work" check-code-exceptions.sh --base="$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the timestamp was renewed without lowering the limit (2)"* ]]
    # 古い timestamp への書き戻し(期限を縮める)は通る
    write_debt "$work" "d['limit'] = 2; d['timestamp'] = '$(ago_day 6)'; d['debts'] = [e, dict(e, code='exec(\$x);')]"
    run run_check "$work" check-code-exceptions.sh --base="$base"
    [ "$status" -eq 0 ]
}

@test "d13) --base: commit でない・base の負債の文書が読めぬ、は落ちる" {
    local work base
    work="$(make_product)"
    run run_check "$work" check-code-exceptions.sh --base=0000000000000000000000000000000000000000
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"--base is not a commit"* ]]
    printf '{"version": 1' > "$work/.github/code-scan-debt.json"
    base="$(commit_all "$work" broken)"
    cp "$PRODUCT/.github/code-scan-debt.json" "$work/.github/code-scan-debt.json"
    run run_check "$work" check-code-exceptions.sh --base="$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the debt document of the base commit cannot be read"* ]]
}

@test "d14) scan-code.sh は有効な --base を検査へ渡し、上限が上がれば rules を取りに行く前に落ちる" {
    local work base
    work="$(make_product)"
    sed -i 's|^RULE_DIRS=()|RULE_DIRS=(php/lang)|' "$work/scripts/ci/scan-code.sh"
    mkdir "$work/fakebin"
    printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = fetch ] && { echo fetch >> "%s/git-called"; exit 1; }; done\nexec /usr/bin/git "$@"\n' \
        "$BATS_TEST_TMPDIR" > "$work/fakebin/git"
    chmod +x "$work/fakebin/git"
    base="$(commit_all "$work" base)"
    write_debt "$work" "d['timestamp'] = '$(ago_day 0)'"
    rm -f "$BATS_TEST_TMPDIR/git-called"
    run env PATH="$work/fakebin:$PATH" TMPDIR="$BATS_TEST_TMPDIR" bash "$work/scripts/ci/scan-code.sh" --base="$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the limit rose from 0 to 1"* ]]
    [[ "$output" == *"the exceptions of the code scan did not pass"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/git-called" ] || { cat "$BATS_TEST_TMPDIR/git-called"; false; }
    # base が無い(空)走りは比べぬ: 同じ負債の文書は、上限が合っているので次の関門(rules の取得)へ進む
    run env PATH="$work/fakebin:$PATH" TMPDIR="$BATS_TEST_TMPDIR" bash "$work/scripts/ci/scan-code.sh" --base=
    echo "$output"
    [ "$status" -eq 1 ]
    [ -e "$BATS_TEST_TMPDIR/git-called" ]
}

# scan-code.sh と --base: 空・全て 0 は whole、読める commit は diff、読めぬ値は止まる(whole へ落ちぬ)
scan_code_with_fake_fetch() {
    # $1: 使い捨ての製品の repo、残り: scan-code.sh へ渡す引数。rules の取得(git fetch)は呼ばれたら印を残して落とす
    local work="$1"
    shift
    sed -i 's|^RULE_DIRS=()|RULE_DIRS=(php/lang)|' "$work/scripts/ci/scan-code.sh"
    mkdir -p "$work/fakebin"
    printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = fetch ] && { echo fetch >> "%s/git-called"; exit 1; }; done\nexec /usr/bin/git "$@"\n' \
        "$BATS_TEST_TMPDIR" > "$work/fakebin/git"
    chmod +x "$work/fakebin/git"
    rm -f "$BATS_TEST_TMPDIR/git-called"
    run env PATH="$work/fakebin:$PATH" TMPDIR="$BATS_TEST_TMPDIR" bash "$work/scripts/ci/scan-code.sh" "$@"
    echo "$output"
}

@test "e1) --base が読めぬ sha なら、::error:: を出して exit 1 で止まり、走査へ進まぬ" {
    local work
    work="$(make_product)"
    commit_all "$work" base > /dev/null
    scan_code_with_fake_fetch "$work" --base=1234567890abcdef1234567890abcdef12345678
    [ "$status" -eq 1 ]
    [[ "$output" == *"::error::scan-code: the base commit cannot be read: 1234567890abcdef1234567890abcdef12345678"* ]]
    [[ "$output" != *"judging"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/git-called" ] || { cat "$BATS_TEST_TMPDIR/git-called"; false; }
}

@test "e1b) --base が commit でない字・commit でない object も止まる" {
    local work blob
    work="$(make_product)"
    commit_all "$work" base > /dev/null
    scan_code_with_fake_fetch "$work" --base=not-a-commit
    [ "$status" -eq 1 ]
    [[ "$output" == *"::error::scan-code: the base commit cannot be read: not-a-commit"* ]]
    blob="$(git -C "$work" rev-parse HEAD:scripts/ci/scan-code.sh)"
    scan_code_with_fake_fetch "$work" --base="$blob"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the base commit cannot be read"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/git-called" ] || { cat "$BATS_TEST_TMPDIR/git-called"; false; }
}

@test "e2) --base が空なら whole として次の関門(rules の取得)へ進む" {
    local work
    work="$(make_product)"
    commit_all "$work" base > /dev/null
    scan_code_with_fake_fetch "$work" --base=
    [ "$status" -eq 1 ]
    [[ "$output" != *"the base commit cannot be read"* ]]
    [ -e "$BATS_TEST_TMPDIR/git-called" ]
    # --base を渡さぬ走りも同じ
    scan_code_with_fake_fetch "$work"
    [[ "$output" != *"the base commit cannot be read"* ]]
    [ -e "$BATS_TEST_TMPDIR/git-called" ]
}

@test "e3) --base が全て 0 の sha(新しい枝の push)なら whole として次の関門へ進む" {
    local work zeros
    work="$(make_product)"
    commit_all "$work" base > /dev/null
    for zeros in 0000000000000000000000000000000000000000 0 000; do
        scan_code_with_fake_fetch "$work" --base="$zeros"
        [ "$status" -eq 1 ]
        [[ "$output" != *"the base commit cannot be read"* ]]
        [ -e "$BATS_TEST_TMPDIR/git-called" ]
    done
}

@test "e4) --base が読める commit なら今と同じ: 負債の比べを検査へ渡し、通れば rules の取得へ進む" {
    local work base
    work="$(make_product)"
    base="$(commit_all "$work" base)"
    scan_code_with_fake_fetch "$work" --base="$base"
    [ "$status" -eq 1 ]
    [[ "$output" != *"the base commit cannot be read"* ]]
    [ -e "$BATS_TEST_TMPDIR/git-called" ]
}

@test "d15) 文書は、負債・上限・90 日・減らす契約・黙らせた件数を言う(README・ADD-PRODUCT・観点表・security.yml)" {
    local readme="$WORKFLOWS/README.md" add="$TPL/ADD-PRODUCT.md"
    grep -q 'code-scan-debt.json' "$readme"
    grep -q 'known debt' "$readme"
    grep -q 'limit' "$readme"
    grep -q 'contract' "$readme"
    grep -q 'silenced' "$readme"
    grep -q 'code-scan-debt.json' "$add"
    grep -q 'code-scan-debt.json' "$PRODUCT/docs/review-checklist.md"
    grep -q 'code-scan-debt.json' "$WORKFLOWS/security.yml"
    # 負債は例外ではない: 訳を書く欄を持たず、別の file
    ! grep -q 'justification' "$PRODUCT/.github/code-scan-debt.json" || false
}
