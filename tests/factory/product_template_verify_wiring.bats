#!/usr/bin/env bats
# product_template_verify_wiring.bats — 雛形の ci.yml に、契約の verify の打ち直し(job contract・verify)が正しく繋がれておるかの試験
#
# 縛り:
#   - 雛形の file を読むだけ。書き換えぬ。GitHub へ繋がぬ。網に出ぬ。
#   - job の step の run: の字を取り出して、使い捨ての repo(BATS_TEST_TMPDIR の下)で実際に打つ。
#     contract-of-pr.sh と rerun-verify.sh の中身の試験は、それぞれの bats(product_template_contract_of_pr・
#     product_template_rerun_verify)が受け持つ。ここは「繋ぎ」だけを見る。
#
# 実行: bats tests/factory/product_template_verify_wiring.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    PRODUCT="$REPO/templates/factory-product/repo"
    CI_YML="$PRODUCT/.github/workflows/ci.yml"
}

# ci.yml から値を引く。引数: python の式(doc が読んだ yaml)。値は JSON で出す。
ci_query() {
    python3 - "$CI_YML" "$1" <<'PY'
import json
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)
print(json.dumps(eval(sys.argv[2], {"doc": doc})))
PY
}

# 名前を持つ step の run: の字を file に書く。引数: job の id、step の名前の頭、書き先
extract_run() {
    python3 - "$CI_YML" "$1" "$2" "$3" <<'PY'
import sys

import yaml

path, job, prefix, out = sys.argv[1:5]
with open(path, encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)
steps = [s for s in doc["jobs"][job]["steps"] if str(s.get("name", "")).startswith(prefix) and "run" in s]
if len(steps) != 1:
    sys.exit(f"expected one run step of {job} named {prefix!r}, found {len(steps)}")
with open(out, "w", encoding="utf-8") as fh:
    fh.write(steps[0]["run"])
PY
}

@test "1) job contract と verify が在り、集約の ci の needs に入っておる" {
    run ci_query 'sorted(doc["jobs"])'
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = '["ci", "contract", "test", "verify"]' ]
    run ci_query 'sorted(doc["jobs"]["ci"]["needs"])'
    echo "$output"
    [ "$output" = '["contract", "test", "verify"]' ]
    # 集約の job は今までどおり always() で、名は ci
    run ci_query '[doc["jobs"]["ci"]["name"], "always()" in doc["jobs"]["ci"]["if"]]'
    [ "$output" = '["ci", true]' ]
}

@test "2) contract は read の 3 つだけ、verify は contents: read だけ(issues・pull-requests を持たぬ)" {
    run ci_query 'doc["jobs"]["contract"]["permissions"]'
    echo "$output"
    [ "$output" = '{"contents": "read", "issues": "read", "pull-requests": "read"}' ]
    run ci_query 'doc["jobs"]["verify"]["permissions"]'
    echo "$output"
    [ "$output" = '{"contents": "read"}' ]
    # 全体の権は空のまま、secret を使わぬ
    run ci_query 'doc["permissions"]'
    [ "$output" = '{}' ]
    run grep -nE 'secrets\.' "$CI_YML"
    echo "$output"
    [ "$status" -eq 1 ]
}

@test "3) verify の checkout は PR の head の sha・fetch-depth 0・persist-credentials false" {
    run ci_query '[s["with"] for s in doc["jobs"]["verify"]["steps"] if str(s.get("uses", "")).startswith("actions/checkout@")]'
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = '[{"ref": "${{ github.event.pull_request.head.sha || github.sha }}", "fetch-depth": 0, "persist-credentials": false}]' ]
}

@test "4) contract と verify の run: の字に \${{ が無い(全部 env で渡す)" {
    run ci_query '[s["run"] for j in ("contract", "verify") for s in doc["jobs"][j]["steps"] if "run" in s]'
    echo "$output"
    [ "$status" -eq 0 ]
    # 2 つの job に run の step が在り(空振りでない)、どれにも式が無い
    run python3 - "$CI_YML" <<'PY'
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)
runs = [s["run"] for j in ("contract", "verify") for s in doc["jobs"][j]["steps"] if "run" in s]
print(len(runs), "run step(s)")
assert len(runs) == 2, runs
bad = [r for r in runs if "${{" in r]
assert not bad, bad
PY
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "5) 契機は今のまま(pull_request に types・paths・branches が無い)、job を if: で飛ばさぬ" {
    run ci_query '[doc.get("on", doc.get(True))["pull_request"], doc.get("on", doc.get(True))["push"]]'
    echo "$output"
    [ "$output" = '[null, {"branches": ["main"]}]' ]
    run ci_query '["if" in doc["jobs"]["contract"], "if" in doc["jobs"]["verify"], "if" in doc["jobs"]["test"]]'
    [ "$output" = '[false, false, false]' ]
    # 全ての step にも if: を付けておらぬ(契約に当たらぬ PR でも、検査を打つ道は 1 本)
    run ci_query '[s for j in ("contract", "verify") for s in doc["jobs"][j]["steps"] if "if" in s]'
    [ "$output" = '[]' ]
}

@test "6) verify は base の commit の rerun-verify.sh を git show で取り出して打つ" {
    run ci_query '[s["env"]["BASE_SHA"] for s in doc["jobs"]["verify"]["steps"] if "run" in s]'
    echo "$output"
    [ "$output" = '["${{ github.event.pull_request.base.sha }}"]' ]
    local run_file="$BATS_TEST_TMPDIR/verify.sh"
    extract_run verify "Rerun" "$run_file"
    run grep -nE 'git show "\$BASE_SHA:\$script"' "$run_file"
    echo "$output"
    [ "$status" -eq 0 ]
    run grep -nE -- '--check --contract-json' "$run_file"
    [ "$status" -eq 0 ]
}

# 使い捨ての repo: base の commit と head の commit。第 1 引数が base の commit に置く rerun-verify.sh の字(空なら置かぬ)。
make_repo() {
    W="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$W/scripts/ci" "$BATS_TEST_TMPDIR/runner"
    git -C "$W" init -q .
    git -C "$W" config user.email t@example.invalid
    git -C "$W" config user.name t
    git -C "$W" config commit.gpgsign false
    echo base > "$W/a.txt"
    if [ -n "$1" ]; then
        printf '%s\n' "$1" > "$W/scripts/ci/rerun-verify.sh"
        git -C "$W" add scripts/ci/rerun-verify.sh
    fi
    git -C "$W" add a.txt
    git -C "$W" commit -q -m base
    BASE=$(git -C "$W" rev-parse HEAD)
    # head の commit では rerun-verify.sh を head の物に替える(base の物とは別の字)
    printf '%s\n' 'echo "HEAD-COPY $*"' > "$W/scripts/ci/rerun-verify.sh"
    git -C "$W" add scripts/ci/rerun-verify.sh
    git -C "$W" commit -q -m head
}

@test "7) verify の step: 契約に当たらぬ PR(applicable が true でない)は何も打たず 0 で終わる" {
    make_repo 'echo BASE-COPY "$@"'
    extract_run verify "Rerun" "$BATS_TEST_TMPDIR/verify.sh"
    cd "$W"
    run env APPLICABLE=false CONTRACT="" BASE_SHA="$BASE" RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" bash "$BATS_TEST_TMPDIR/verify.sh"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"::notice::"* ]]
    [[ "$output" != *"BASE-COPY"* && "$output" != *"HEAD-COPY"* ]]
    # applicable が空(contract が落ちて出力が無い)でも、打たずに通す物ではなく、この step には来ぬ(needs で落ちる)が、
    # 少なくとも script は打たれぬ
    run env APPLICABLE="" CONTRACT="" BASE_SHA="$BASE" RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" bash "$BATS_TEST_TMPDIR/verify.sh"
    [[ "$output" != *"BASE-COPY"* && "$output" != *"HEAD-COPY"* ]]
}

@test "8) verify の step: 契約のある PR は base の rerun-verify.sh を --check で打ち、その終了コードで落ちる" {
    make_repo 'echo "BASE-COPY $*"; cat "${@: -1}"; exit "${STUB_EXIT:-0}"'
    extract_run verify "Rerun" "$BATS_TEST_TMPDIR/verify.sh"
    cd "$W"
    local json='{"applicable": true}'
    run env APPLICABLE=true CONTRACT="$(printf '%s' "$json" | base64 -w0)" BASE_SHA="$BASE" RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" bash "$BATS_TEST_TMPDIR/verify.sh"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"BASE-COPY --check --contract-json "* ]]
    # head の写しではなく base の写し。契約の JSON がそのまま file で渡る
    [[ "$output" != *"HEAD-COPY"* ]]
    [[ "$output" == *'{"applicable": true}'* ]]
    # 打った script が 1 で落ちれば step も落ちる
    run env STUB_EXIT=1 APPLICABLE=true CONTRACT="$(printf '%s' "$json" | base64 -w0)" BASE_SHA="$BASE" RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" bash "$BATS_TEST_TMPDIR/verify.sh"
    echo "$output"
    [ "$status" -eq 1 ]
}

@test "9) verify の step: base に rerun-verify.sh が無ければ、head の物を注記つきで使う" {
    make_repo ''
    extract_run verify "Rerun" "$BATS_TEST_TMPDIR/verify.sh"
    cd "$W"
    run env APPLICABLE=true CONTRACT="$(printf '%s' '{}' | base64 -w0)" BASE_SHA="$BASE" RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" bash "$BATS_TEST_TMPDIR/verify.sh"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"::notice::scripts/ci/rerun-verify.sh is not at the base commit"* ]]
    [[ "$output" == *"HEAD-COPY --check --contract-json scripts/ci/rerun-verify.sh"* || "$output" == *"HEAD-COPY --check --contract-json "* ]]
}

@test "10) contract の step: 出力を GITHUB_OUTPUT へ足し、長すぎれば理由を言って落ちる" {
    local d="$BATS_TEST_TMPDIR/c"
    mkdir -p "$d/scripts/ci" "$BATS_TEST_TMPDIR/runner"
    # 偽の contract-of-pr.sh: --github-output の file へ、長さを変えられる contract の行を足す
    cat > "$d/scripts/ci/contract-of-pr.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = --github-output ] || exit 2
{
    echo "applicable=true"
    printf 'contract=%s\n' "$(head -c "$STUB_BYTES" /dev/zero | tr '\0' x)"
} >> "$2"
EOF
    extract_run contract "Find" "$BATS_TEST_TMPDIR/contract.sh"
    : > "$BATS_TEST_TMPDIR/gh_output"
    cd "$d"
    run env STUB_BYTES=500 GH_TOKEN=unused RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/gh_output" bash "$BATS_TEST_TMPDIR/contract.sh"
    echo "$output"
    [ "$status" -eq 0 ]
    run grep -c '^applicable=true$' "$BATS_TEST_TMPDIR/gh_output"
    [ "$output" = 1 ]
    : > "$BATS_TEST_TMPDIR/gh_output"
    run env STUB_BYTES=200000 GH_TOKEN=unused RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/gh_output" bash "$BATS_TEST_TMPDIR/contract.sh"
    echo "${output:0:300}"
    [ "$status" -eq 1 ]
    [[ "$output" == *"too long to hand to the next job"* ]]
    # 長すぎる時は何も GITHUB_OUTPUT へ足さぬ
    [ ! -s "$BATS_TEST_TMPDIR/gh_output" ]
}

@test "11) contract の step は GH_TOKEN に github.token を渡し、scripts/ci/contract-of-pr.sh を打つ" {
    run ci_query '[s["env"] for s in doc["jobs"]["contract"]["steps"] if s.get("id") == "find"]'
    echo "$output"
    [ "$output" = '[{"GH_TOKEN": "${{ github.token }}"}]' ]
    run ci_query '[doc["jobs"]["contract"]["outputs"], doc["jobs"]["verify"]["needs"]]'
    [ "$output" = '[{"applicable": "${{ steps.find.outputs.applicable }}", "contract": "${{ steps.find.outputs.contract }}"}, ["contract"]]' ]
    local run_file="$BATS_TEST_TMPDIR/contract.sh"
    extract_run contract "Find" "$run_file"
    run grep -c 'bash scripts/ci/contract-of-pr.sh --github-output' "$run_file"
    [ "$output" = 1 ]
}

@test "12) 文書: workflows/README.md の節・PR の雛形の注記・観点表の C5 の 1 文" {
    run grep -c '^## What the `ci` job checks about the contract'"'"'s commands$' "$PRODUCT/.github/workflows/README.md"
    [ "$output" = 1 ]
    run grep -c 'verify-output' "$PRODUCT/.github/workflows/README.md"
    [ "$output" -ge 1 ]
    run grep -c 'rerun-verify.sh --emit' "$PRODUCT/.github/pull_request_template.md"
    [ "$output" -ge 1 ]
    run grep -nE '^- \*\*C5 Evidence\.\*\*.*verify-output.*rerun: false' "$PRODUCT/docs/review-checklist.md"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "13) 変えた file に守りの禁を破る物が無い(権・secret・workflow_run・pull_request_target)" {
    # 行の頭が # の注記は読まぬ(注記は禁の語を言ってよい)
    run bash -c 'grep -vE "^[[:space:]]*#" "$1" | grep -nE "pull_request_target|workflow_run|contents: write|issues: write|pull-requests: write|statuses: write"' _ "$CI_YML"
    echo "$output"
    [ "$status" -eq 1 ]
}
