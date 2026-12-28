#!/usr/bin/env bats
# product_template.bats — templates/factory-product/(新しい製品の守りの雛形)の形の試験(cmd_392 subtask_392c)
#
# 縛り:
#   - 雛形の file を読むだけ。書き換えぬ。GitHub へ繋がぬ。
#   - 使い捨ての repo と file は BATS_TEST_TMPDIR の下だけに作る。雛形の検査の script は、その中へ写して走らせる
#     (image も Dockerfile も無い写しゆえ、Docker も網も使わぬ)。
#   - 内部語の検査は共通の関門(scripts/githooks/common/leak_gate.py scan)をそのまま使う。出るのは件数だけ。
#     語の一覧が読めぬ時は落とす(飛ばさぬ)。
#
# 実行: bats tests/factory/product_template.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TPL="$REPO/templates/factory-product"
    PRODUCT="$TPL/repo"
    WORKFLOWS="$PRODUCT/.github/workflows"
    GATE="$REPO/scripts/githooks/common/leak_gate.py"
    # 試験の image の digest(64 桁の 16 進)。A は statement が名指す物、B は別の image の物
    DIGEST_A="sha256:$(printf 'a%.0s' $(seq 64))"
    DIGEST_B="sha256:$(printf 'b%.0s' $(seq 64))"
}

# workflow の守りの形を見る。引数: workflow の dir。違反を 1 行ずつ出し、違反があれば 1。
check_workflows() {
    python3 - "$1" <<'PY'
import pathlib
import re
import sys

import yaml

# write の権限を要る job があれば、ここに (file, job, 権限名) で名指しで足す。今は無し。
ALLOWED_WRITE: set[tuple[str, str, str]] = set()
PINNED = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}")
FORBIDDEN_EVENTS = {"pull_request_target", "workflow_run"}

root = pathlib.Path(sys.argv[1])
files = sorted([*root.glob("*.yml"), *root.glob("*.yaml")])
bad = []
checkouts = 0
if not files:
    bad.append("no workflow file")
for path in files:
    name = path.name
    doc = yaml.safe_load(path.read_text(encoding="utf-8"))
    if "permissions" not in doc or doc["permissions"] != {}:
        bad.append(f"{name}: top-level permissions is not {{}}")
    # YAML 1.1 では鍵の on が真偽値の True に読まれる
    on = doc.get("on", doc.get(True))
    events = {on} if isinstance(on, str) else set(on or [])
    if not events:
        bad.append(f"{name}: no trigger")
    for event in sorted(events & FORBIDDEN_EVENTS):
        bad.append(f"{name}: forbidden trigger {event}")
    jobs = doc.get("jobs") or {}
    if not jobs:
        bad.append(f"{name}: no job")
    for job_id, job in jobs.items():
        perms = job.get("permissions")
        if not isinstance(perms, dict):
            bad.append(f"{name}:{job_id}: job permissions missing or not a mapping")
        else:
            for scope, level in perms.items():
                if level not in ("read", "none") and (name, job_id, scope) not in ALLOWED_WRITE:
                    bad.append(f"{name}:{job_id}: permission {scope} is {level}")
        steps = job.get("steps") or []
        refs = [job["uses"]] if "uses" in job else []
        refs += [s["uses"] for s in steps if "uses" in s]
        for ref in refs:
            if not PINNED.fullmatch(str(ref)):
                bad.append(f"{name}:{job_id}: uses is not pinned to a 40-hex sha: {ref}")
        for step in steps:
            if str(step.get("uses", "")).startswith("actions/checkout@"):
                checkouts += 1
                if (step.get("with") or {}).get("persist-credentials") is not False:
                    bad.append(f"{name}:{job_id}: checkout without persist-credentials: false")
if files and checkouts == 0:
    bad.append("no checkout step found at all (the checkout rule was not exercised)")
for line in bad:
    print(line)
sys.exit(1 if bad else 0)
PY
}

# 集約の job を見る。引数: workflow の file、必須チェックの名。
check_aggregate() {
    python3 - "$1" "$2" <<'PY'
import sys

import yaml

path, want = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fh:
    jobs = yaml.safe_load(fh)["jobs"]
named = [job_id for job_id, job in jobs.items() if job.get("name", job_id) == want]
if len(named) != 1:
    sys.exit(f"exactly one job must be named {want}: found {named}")
agg_id = named[0]
agg = jobs[agg_id]
needs = agg.get("needs") or []
needs = {needs} if isinstance(needs, str) else set(needs)
others = set(jobs) - {agg_id}
if not others:
    sys.exit(f"{want}: there is no job to aggregate")
if needs != others:
    sys.exit(f"{want}: needs does not list every other job; missing {sorted(others - needs)}")
if "always()" not in str(agg.get("if", "")):
    sys.exit(f"{want}: if must use always()")
PY
}

@test "1) 必須の file が在る(割りの全 file と scripts/ci/ の script)" {
    local missing=0 f
    for f in \
        README.md \
        ADD-PRODUCT.md \
        ruleset-main.json \
        ruleset-tag.json \
        repo/.github/workflows/ci.yml \
        repo/.github/workflows/security.yml \
        repo/.github/workflows/README.md \
        repo/.github/dependabot.yml \
        repo/.github/image-scan.openvex.json \
        repo/.github/code-scan-exceptions.json \
        repo/.github/code-scan-debt.json \
        repo/.github/CODEOWNERS \
        repo/.github/pull_request_template.md \
        repo/docs/review-checklist.md; do
        if [ ! -s "$TPL/$f" ]; then
            echo "missing or empty: $f"
            missing=1
        fi
    done
    [ "$missing" -eq 0 ]
    [ -n "$(find "$PRODUCT/scripts/ci" -maxdepth 1 -type f 2>/dev/null)" ]
}

@test "1c) workflow が呼ぶ scripts/ci/ の script が全て在る" {
    local f n=0
    while IFS= read -r f; do
        n=$((n + 1))
        [ -s "$PRODUCT/$f" ] || { echo "missing: $f"; return 1; }
    done < <(grep -ohE 'bash scripts/ci/[A-Za-z0-9_.-]+\.sh' "$WORKFLOWS"/*.yml | awk '{print $2}' | sort -u)
    echo "referenced scripts: $n"
    [ "$n" -ge 1 ]
}

@test "1b) 雛形の全 file が本陣で追跡される(.gitignore に落ちぬ)" {
    local f ignored=0
    while IFS= read -r f; do
        if ! git -C "$REPO" ls-files --error-unmatch -- "$f" >/dev/null 2>&1; then
            echo "not tracked: $f"
            ignored=1
        fi
    done < <(cd "$REPO" && find templates/factory-product -type f -not -path '*/__pycache__/*')
    [ "$ignored" -eq 0 ]
}

@test "2) workflow の全て: permissions・checkout・契機・sha 固定" {
    run check_workflows "$WORKFLOWS"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "2b) workflow の検査は悪い例を落とす" {
    mkdir -p "$BATS_TEST_TMPDIR/bad"
    cat > "$BATS_TEST_TMPDIR/bad/bad.yml" <<'EOF'
on:
  pull_request_target:
  workflow_run:
    workflows: [ci]
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-24.04
    permissions:
      contents: write
    steps:
      - uses: actions/checkout@v4
  b:
    runs-on: ubuntu-24.04
    steps:
      - run: "true"
EOF
    run check_workflows "$BATS_TEST_TMPDIR/bad"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"top-level permissions is not {}"* ]]
    [[ "$output" == *"forbidden trigger pull_request_target"* ]]
    [[ "$output" == *"forbidden trigger workflow_run"* ]]
    [[ "$output" == *"a: permission contents is write"* ]]
    [[ "$output" == *"a: uses is not pinned"* ]]
    [[ "$output" == *"a: checkout without persist-credentials: false"* ]]
    [[ "$output" == *"b: job permissions missing"* ]]
}

@test "3) security.yml に毎日の schedule が在り、集約の job 名が security" {
    run python3 - "$WORKFLOWS/security.yml" <<'PY'
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)
on = doc.get("on", doc.get(True))
if not isinstance(on, dict) or not on.get("schedule"):
    sys.exit("no schedule trigger")
for entry in on["schedule"]:
    fields = str(entry["cron"]).split()
    # 日・月・曜が * なら毎日走る
    if len(fields) == 5 and fields[2:] == ["*", "*", "*"]:
        break
else:
    sys.exit("no daily cron in schedule")
for event in ("pull_request", "push"):
    if event not in on:
        sys.exit(f"missing trigger {event}")
PY
    echo "$output"
    [ "$status" -eq 0 ]
    run check_aggregate "$WORKFLOWS/security.yml" security
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "3a) 毎日の走り(schedule)では code の走査の BASE_SHA が github.sha になる" {
    run python3 - "$WORKFLOWS/security.yml" <<'PY'
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    jobs = yaml.safe_load(fh)["jobs"]
steps = [s for s in jobs["code"]["steps"] if "scan-code.sh" in str(s.get("run", ""))]
if len(steps) != 1:
    sys.exit(f"exactly one step must run scan-code.sh: found {len(steps)}")
# 集約の security は needs の全部の success を求めるので、code の job も走査の step も飛ばさぬ
if "if" in jobs["code"] or "if" in steps[0]:
    sys.exit("the code scan must not be skipped")
# schedule・workflow_dispatch では pull_request の枝が偽で github.event.before も空ゆえ、値は空になる。
# 空なら scan-code.sh は木の全体を読む(github.sha を足すと自分との差で 0 件になり、緑のまま何も読まぬ)
want = ("${{ github.event_name == 'pull_request' && github.event.pull_request.base.sha"
        " || github.event.before }}")
got = str(steps[0].get("env", {}).get("BASE_SHA", ""))
if got != want:
    sys.exit(f"BASE_SHA differs: {got}")
if str(steps[0]["run"]).strip() != 'bash scripts/ci/scan-code.sh --base="$BASE_SHA"':
    sys.exit(f"the scan does not take BASE_SHA: {steps[0]['run']}")
PY
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "3b) ci.yml の集約の job 名が ci" {
    run check_aggregate "$WORKFLOWS/ci.yml" ci
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "4) ruleset-main.json: 必須チェックは ci・security・ai-review・ci-attest の 4 つと出し手" {
    run python3 - "$TPL/ruleset-main.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    doc = json.load(fh)
rules = [r for r in doc["rules"] if r["type"] == "required_status_checks"]
if len(rules) != 1:
    sys.exit(f"exactly one required_status_checks rule expected, found {len(rules)}")
checks = rules[0]["parameters"]["required_status_checks"]
got = sorted((c["context"], c.get("integration_id")) for c in checks)
want = sorted([("ai-review", 6052903), ("ci", 15368), ("ci-attest", 6052903), ("security", 15368)])
if got != want:
    sys.exit(f"required checks differ: {got}")
if doc.get("enforcement") != "active":
    sys.exit("enforcement is not active")
PY
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "4b) ruleset-main.json: PR の規則・禁じる規則・迂回の欄が緩くない" {
    run python3 - "$TPL/ruleset-main.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    doc = json.load(fh)
bad = []
types = sorted(r["type"] for r in doc["rules"])
if types != ["deletion", "non_fast_forward", "pull_request", "required_status_checks"]:
    bad.append(f"rule types differ: {types}")
params = {r["type"]: r.get("parameters", {}) for r in doc["rules"]}
want = {
    "required_approving_review_count": 0,
    "dismiss_stale_reviews_on_push": True,
    "require_code_owner_review": True,
    "require_last_push_approval": False,
    "required_review_thread_resolution": False,
    "require_extra_approval_for_unattributed_changes": True,
    "required_reviewers": [],
    "allowed_merge_methods": ["squash"],
}
got = params.get("pull_request", {})
for key in sorted(set(want) | set(got)):
    if key not in got or key not in want or got[key] != want[key]:
        bad.append(f"pull_request.{key}: got {got.get(key)!r}, want {want.get(key)!r}")
if doc["conditions"]["ref_name"] != {"include": ["~DEFAULT_BRANCH"], "exclude": []}:
    bad.append("target branches differ")
admin_only = [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}]
if doc["bypass_actors"] != admin_only:
    bad.append(f"bypass actors differ: {doc['bypass_actors']}")
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "5) review-checklist.md: 共通の節と製品ごとの節の見出し" {
    run python3 - "$PRODUCT/docs/review-checklist.md" <<'PY'
import sys

sections: dict[str, list[str]] = {}
order = []
current = None
with open(sys.argv[1], encoding="utf-8") as fh:
    for line in fh:
        if line.startswith("## "):
            current = line[3:].strip()
            order.append(current)
            sections[current] = []
        elif line.startswith("### ") and current:
            sections[current].append(line[4:].strip())
if order != ["Common rules", "Rules of this product"]:
    sys.exit(f"second-level headings differ: {order}")
want = {
    "Common rules": ["Verdict", "Contract", "Security", "Dependencies", "Records"],
    "Rules of this product": ["promises", "Security in this product", "Dependencies in this product"],
}
bad = [f"{sec}: missing heading {w}" for sec, words in want.items() for w in words
       if not any(w in h for h in sections[sec])]
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "5b) pull_request_template.md: 頭の要約の節は検査(summary_gate)の形に合い、穴のままなら拒まれ、埋めれば通る" {
    run python3 -I - "$REPO/scripts/factory/summary_gate.py" "$PRODUCT/.github/pull_request_template.md" <<'PY'
import importlib.util
import re
import sys

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("summary_gate", sys.argv[1])
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
text = open(sys.argv[2], encoding="utf-8").read()
assert text.startswith(gate.HEADING + "\n"), "the first section is not the summary"
unfilled = gate.problem(text, gate.PULL_ITEMS)
assert unfilled and "is empty" in unfilled, "the unfilled template is not refused as empty: %r" % unfilled
filled = re.sub(r"(\*\*: )<!--.*?-->", r"\1内容を書いた。", text, flags=re.S)
assert gate.problem(filled, gate.PULL_ITEMS) is None, gate.problem(filled, gate.PULL_ITEMS)
# the criteria table of the template comes after the summary
assert text.index("## Contract") > text.index(gate.PULL_ITEMS[-1])
print("ok")
PY
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}

@test "5c) review-checklist.md: R1 が、頭の要約と差分・判定基準の食い違い(誇張・省略)を否にする" {
    line="$(grep -E '^- \*\*R1 Claims\.\*\*' "$PRODUCT/docs/review-checklist.md")"
    [[ "$line" == *"first section of the pull request body is a summary"* ]]
    [[ "$line" == *"overstates"* ]]
    [[ "$line" == *"leaves out"* ]]
    [[ "$line" == *"criteria of the contract"* ]]
}

@test "6) CODEOWNERS に守りの行があり、持ち主の無い行が無い" {
    run python3 - "$PRODUCT/.github/CODEOWNERS" <<'PY'
import sys

lines = []
with open(sys.argv[1], encoding="utf-8") as fh:
    for raw in fh:
        parts = raw.split("#", 1)[0].split()
        if parts:
            lines.append((parts[0], parts[1:]))
bad = []
# 後ろの行が勝つので、持ち主の無い行は守りを外す
bad += [f"no owner: {p}" for p, owners in lines if not any(o.startswith("@") for o in owners)]
patterns = {p.lstrip("/") for p, _ in lines}
for want in (".github/", "scripts/ci/", "docs/review-checklist.md", ".grype.yaml"):
    if want not in patterns:
        bad.append(f"missing line: {want}")
for kind in ("Dockerfile", "Containerfile"):
    if not any(kind in p for p in patterns):
        bad.append(f"missing line for {kind}")
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "6b) repo/ の下に Grype の設定 file が無い" {
    run find "$PRODUCT" \( -name .grype.yaml -o -name .grype.yml -o -name .grype \)
    echo "$output"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# repo/ を使い捨ての製品の repo に写す。写し先の path を出す。
make_product() {
    local work
    work="$(mktemp -d "$BATS_TEST_TMPDIR/product.XXXXXX")"
    cp -a "$PRODUCT/." "$work/"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q -b main "$work"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    echo "$work"
}

# 写しの中の検査の script を走らせる。引数: 写し、script の名、script への引数。
run_check() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 TMPDIR="$BATS_TEST_TMPDIR" GITHUB_STEP_SUMMARY= \
        bash "$1/scripts/ci/$2" "${@:3}"
}

# 試験用の OpenVEX の文書を書く。引数: 写し、statement の欄を替える python の式(s=statement, d=文書。省略で替えぬ)。
# 基の statement は有効で、timestamp は今から 1 日前。
write_vex() {
    python3 - "$1" "${2:-pass}" "$DIGEST_A" "$DIGEST_B" <<'PY'
import datetime
import json
import sys

work, change, DIGEST_A, DIGEST_B = sys.argv[1:5]
now = datetime.datetime.now(datetime.timezone.utc)


def ago(days):
    return (now - datetime.timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")


s = {
    "vulnerability": {"name": "CVE-0000-00000"},
    "products": [{"@id": "pkg:oci/app@" + DIGEST_A}],
    "status": "not_affected",
    "justification": "vulnerable_code_not_present",
    "impact_statement": "The affected function is not compiled into this build.",
    "timestamp": ago(1),
}
d = {
    "@context": "https://openvex.dev/ns/v0.2.0",
    "@id": "https://openvex.dev/docs/test",
    "author": "tester",
    "timestamp": ago(1),
    "version": 1,
    "statements": [s],
}
exec(change)
with open(work + "/.github/image-scan.openvex.json", "w", encoding="utf-8") as handle:
    json.dump(d, handle, indent=2)
PY
}

# 今日(UTC)から $1 日後の日付
utc_day() {
    date -u -d "$(date -u +%F) $1 days" +%F
}

@test "6c) security の images job が、例外と設定 file の検査を通る道で走査を呼ぶ" {
    run python3 - "$WORKFLOWS/security.yml" <<'PY'
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    jobs = yaml.safe_load(fh)["jobs"]
runs = [str(s.get("run", "")).strip() for s in jobs["images"]["steps"]]
lines = [line.strip() for run in runs for line in run.splitlines()]
if 'bash scripts/ci/scan-images.sh --base="$base"' not in lines:
    sys.exit("the images job does not run scan-images.sh")
if "images" not in jobs["security"]["needs"]:
    sys.exit("the security job does not need the images job")
PY
    echo "$output"
    [ "$status" -eq 0 ]
    local work
    work="$(make_product)"
    # 手を加えぬ雛形は通る(下の落ちる試験の対照)
    run run_check "$work" scan-images.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to scan"* ]]
}

@test "6d) security の検査は Grype の設定 file(.grype.yaml・.grype.yml・.grype/)が在れば落ちる" {
    local work name
    for name in .grype.yaml .grype.yml .grype/config.yaml sub/.grype.yaml .syft.yaml; do
        work="$(make_product)"
        mkdir -p "$(dirname "$work/$name")"
        echo "ignore: []" > "$work/$name"
        # 下の階の file は追跡された物を見るので、index に入れる
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
        run run_check "$work" scan-images.sh
        echo "$name -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"a configuration file of the scanner"* ]]
    done
}

@test "7) 雛形の例外の文書は statement が 0 の OpenVEX で、検査を通る" {
    local work
    work="$(make_product)"
    [ ! -e "$work/.github/image-scan-exceptions.yaml" ]
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"0 valid exception(s)"* ]]
}

@test "7b) 有効な statement は通る(古さは 0・1・60・89 日、zone つきの時刻も)" {
    local work days
    for days in 0 1 60 89; do
        work="$(make_product)"
        write_vex "$work" "s['timestamp'] = ago($days)"
        run run_check "$work" check-image-exceptions.sh
        echo "-$days -> $status"
        echo "$output"
        [ "$status" -eq 0 ]
        [[ "$output" == *"1 valid exception(s)"* ]]
    done
    work="$(make_product)"
    write_vex "$work" "s['timestamp'] = (now - datetime.timedelta(days=2)).astimezone(datetime.timezone(datetime.timedelta(hours=9))).isoformat()"
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    # 2 つ・justification の 5 語の全てが通る
    work="$(make_product)"
    write_vex "$work" "d['statements'] = [dict(s, justification=j) for j in ['component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist']]"
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"5 valid exception(s)"* ]]
}

@test "7b2) digest つきの purl は通る(repository_url は付けても付けなくてもよく、1 つの statement に複数の image も)" {
    local work
    work="$(make_product)"
    write_vex "$work" "s['products'] = [{'@id': 'pkg:oci/app@' + DIGEST_A + '?repository_url=docker.io/library/app'}, {'@id': 'pkg:oci/tool@' + DIGEST_B}]"
    run run_check "$work" check-image-exceptions.sh --out="$BATS_TEST_TMPDIR/rows.tsv"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 valid exception(s)"* ]]
    # 脆弱性 × image ごとに 1 行: id・digest・最後の日
    [ "$(wc -l <"$BATS_TEST_TMPDIR/rows.tsv")" -eq 2 ]
    cut -f1,2 "$BATS_TEST_TMPDIR/rows.tsv" | grep -qxF "$(printf 'CVE-0000-00000\t%s' "$DIGEST_A")"
    cut -f1,2 "$BATS_TEST_TMPDIR/rows.tsv" | grep -qxF "$(printf 'CVE-0000-00000\t%s' "$DIGEST_B")"
}

@test "7c) 期限(timestamp から 90 日)の近い statement は警告、過ぎた statement は落ちる(検査と走査の両方)" {
    local work
    work="$(make_product)"
    write_vex "$work" "s['timestamp'] = ago(80)"
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"::warning"*"expires on"* ]]
    for days in 91 400; do
        write_vex "$work" "s['timestamp'] = ago($days)"
        run run_check "$work" check-image-exceptions.sh
        echo "-$days -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"older than 90 days"* ]]
    done
    run run_check "$work" scan-images.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"older than 90 days"* ]]
}

# 落ちる文書。1 行 = 「訳 | 欄を替える式 | 出るはずの語」
@test "7d) 定めに外れる文書は全て落ちる(status・justification・impact_statement・timestamp・products・形)" {
    local work line label change want
    while IFS='|' read -r label change want; do
        [ -n "$label" ] || continue
        work="$(make_product)"
        write_vex "$work" "$change"
        run run_check "$work" check-image-exceptions.sh
        echo "[$label] -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"$want"* ]]
    done <<'CASES'
status affected|s['status'] = 'affected'|only not_affected is accepted
status under_investigation|s['status'] = 'under_investigation'|only not_affected is accepted
status fixed|s['status'] = 'fixed'|only not_affected is accepted
status missing|del s['status']|status is missing
status wrong case|s['status'] = 'Not_Affected'|only not_affected is accepted
justification missing|del s['justification']|justification is missing
justification outside the five|s['justification'] = 'we_accept_the_risk'|use one of
justification with a space|s['justification'] = 'component_not_present '|use one of
justification not a string|s['justification'] = ['component_not_present']|use one of
impact_statement missing|del s['impact_statement']|impact_statement is missing or empty
impact_statement empty|s['impact_statement'] = ''|impact_statement is missing or empty
impact_statement blank|s['impact_statement'] = '   '|impact_statement is missing or empty
timestamp missing|del s['timestamp']|timestamp is missing or not
timestamp unreadable|s['timestamp'] = 'yesterday'|timestamp is missing or not
timestamp date only|s['timestamp'] = ago(1)[:10]|timestamp is missing or not
timestamp without a zone|s['timestamp'] = ago(1)[:-1]|timestamp is missing or not
timestamp not a string|s['timestamp'] = 20261206|timestamp is missing or not
timestamp in the future|s['timestamp'] = ago(-2)|timestamp lies in the future
timestamp 91 days old|s['timestamp'] = ago(91)|older than 90 days
vulnerability missing|del s['vulnerability']|lacks vulnerability.name
vulnerability without a name|s['vulnerability'] = {}|lacks vulnerability.name
products missing|del s['products']|lists no product
products empty|s['products'] = []|lists no product
product without @id|s['products'] = [{}]|a product lacks @id
product with subcomponents|s['products'] = [{'@id': 'pkg:oci/app@' + DIGEST_A, 'subcomponents': [{'@id': 'pkg:deb/debian/zlib1g'}]}]|a product has subcomponents
product with identifiers|s['products'] = [{'@id': 'pkg:oci/app@' + DIGEST_A, 'identifiers': {'purl': 'pkg:oci/app'}}]|a product has the key identifiers
product with hashes|s['products'] = [{'@id': 'pkg:oci/app@' + DIGEST_A, 'hashes': {'sha-256': 'x'}}]|a product has the key hashes
statement with subcomponents|s['subcomponents'] = [{'@id': 'pkg:deb/debian/zlib1g'}]|subcomponents are not accepted
statement with aliases|s['aliases'] = ['CVE-0000-00001']|aliases are not accepted
vulnerability with aliases|s['vulnerability']['aliases'] = ['CVE-0000-00001']|aliases are not accepted
product without a version|s['products'] = [{'@id': 'pkg:oci/app'}]|is not of the form pkg:oci/<name>@sha256:
product with a tag|s['products'] = [{'@id': 'pkg:oci/app@1.2.3'}]|is not of the form pkg:oci/<name>@sha256:
product with a tag and a repository|s['products'] = [{'@id': 'pkg:oci/app@1.2.3?repository_url=docker.io/library/app'}]|is not of the form pkg:oci/<name>@sha256:
product as a plain reference|s['products'] = [{'@id': 'docker.io/library/app@' + DIGEST_A}]|is not of the form pkg:oci/<name>@sha256:
product as a digest alone|s['products'] = [{'@id': DIGEST_A}]|is not of the form pkg:oci/<name>@sha256:
product with a short digest|s['products'] = [{'@id': 'pkg:oci/app@sha256:' + 'a' * 63}]|is not of the form pkg:oci/<name>@sha256:
product with a capital letter in the digest|s['products'] = [{'@id': 'pkg:oci/app@sha256:' + 'A' * 64}]|is not of the form pkg:oci/<name>@sha256:
product with another qualifier|s['products'] = [{'@id': 'pkg:oci/app@' + DIGEST_A + '?tag=1'}]|is not of the form pkg:oci/<name>@sha256:
product with a trailing space|s['products'] = [{'@id': 'pkg:oci/app@' + DIGEST_A + ' '}]|is not of the form pkg:oci/<name>@sha256:
one bad product among good ones|s['products'] = [{'@id': 'pkg:oci/app@' + DIGEST_A}, {'@id': 'pkg:oci/app'}]|is not of the form pkg:oci/<name>@sha256:
statement not an object|d['statements'] = ['CVE-0000-00000']|is not an object
statements not a list|d['statements'] = {}|statements has to be a list
statements missing|del d['statements']|statements has to be a list
one bad statement among good ones|d['statements'] = [s, dict(s, status='affected')]|only not_affected is accepted
not OpenVEX|d['@context'] = 'https://example.invalid/ns'|not an OpenVEX document
context missing|del d['@context']|not an OpenVEX document
author missing|del d['author']|lacks author
document id missing|del d['@id']|lacks @id
version missing|del d['version']|version of the document
version not an integer|d['version'] = '1'|version of the document
document timestamp missing|del d['timestamp']|timestamp of the document
document timestamp in the future|d['timestamp'] = ago(-2)|timestamp of the document lies in the future
document not an object|d = ['x']|not a JSON object
CASES
}

@test "7e) 読めぬ文書・JSON でない文書・同じ鍵の重ね・無い文書は落ちる" {
    local work
    work="$(make_product)"
    printf '{"statements": [' > "$work/.github/image-scan.openvex.json"
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not valid JSON"* ]]
    printf '\377\376' > "$work/.github/image-scan.openvex.json"
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not UTF-8"* ]]
    : > "$work/.github/image-scan.openvex.json"
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not valid JSON"* ]]
    # 同じ鍵を 2 度書く(後の方だけが読まれて前の方が隠れる)
    write_vex "$work"
    sed -i 's/"status": "not_affected"/"status": "affected", "status": "not_affected"/' "$work/.github/image-scan.openvex.json"
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"writes the key status twice"* ]]
    mv "$work/.github/image-scan.openvex.json" "$BATS_TEST_TMPDIR/moved.json"
    run run_check "$work" check-image-exceptions.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot be read"* ]]
}

# 偽の道具で scan-images.sh を --image つきで走らせる。引数: 写し、Grype の結果の fixture。
# curl・sha256sum・uname・docker を偽にし、偽の grype が引数と --vex の文書を STUB_LOG に残す。網も Docker も使わぬ。
make_stubs() {
    local stubs="$BATS_TEST_TMPDIR/stubs"
    mkdir -p "$stubs/pack"
    cat > "$stubs/pack/grype" <<'SH'
#!/usr/bin/env bash
case "$*" in
    *"db update"*) exit 0 ;;
    *"db status"*) echo '{"valid": true, "built": "2026-01-01T00:00:00Z"}'; exit 0 ;;
esac
printf '%s\n' "$*" >> "$STUB_LOG"
previous=""
for argument in "$@"; do
    [ "$previous" != "--vex" ] || cp -- "$argument" "$STUB_LOG.vex"
    [ "$previous" != "--file" ] || cp -- "$STUB_RESULT" "$argument"
    previous=$argument
done
SH
    chmod +x "$stubs/pack/grype"
    cat > "$stubs/curl" <<'SH'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
    if [ "$1" = "-o" ]; then tar -czf "$2" -C "$STUB_PACK" grype; fi
    shift
done
SH
    printf '#!/usr/bin/env bash\nexit 0\n' > "$stubs/sha256sum"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$stubs/docker"
    cat > "$stubs/uname" <<'SH'
#!/usr/bin/env bash
case "$1" in -s) echo Linux ;; -m) echo x86_64 ;; *) echo Linux ;; esac
SH
    chmod +x "$stubs/curl" "$stubs/sha256sum" "$stubs/docker" "$stubs/uname"
    : > "$BATS_TEST_TMPDIR/grype.log"
    rm -f "$BATS_TEST_TMPDIR/grype.log.vex"
}

# 引数: 写し、Grype の結果の fixture、scan-images.sh への引数(省略で --image=<digest A の参照>、--full で引数なしの全体の走査)
run_scan() {
    local work="$1" result="$2" stubs="$BATS_TEST_TMPDIR/stubs"
    shift 2
    if [ "${1:-}" = "--full" ]; then
        set --
    elif [ $# -eq 0 ]; then
        set -- --image="${SCAN_REF:-registry.example/app:1@$DIGEST_A}"
    fi
    make_stubs
    PATH="$stubs:$PATH" STUB_PACK="$stubs/pack" STUB_LOG="$BATS_TEST_TMPDIR/grype.log" STUB_RESULT="$result" \
        run_check "$work" scan-images.sh "$@"
}

# Grype の結果の fixture を書く。引数: file、matches と ignoredMatches の中身(python の式 2 つ)
write_result() {
    python3 - "$1" "$2" "$3" <<'PY'
import json
import sys

path, matches, ignored = sys.argv[1:4]


def finding(vulnerability, severity, fixed, rules=None):
    found = {
        "vulnerability": {"id": vulnerability, "severity": severity,
                          "fix": {"state": "fixed", "versions": ["1.2.3"]} if fixed else {"state": "not-fixed", "versions": []}},
        "artifact": {"name": "zlib1g", "version": "1.2.0"},
    }
    if rules is not None:
        found["appliedIgnoreRules"] = rules
    return found


vex = [{"vulnerability": "x", "vex-status": "not_affected", "vex-justification": "vulnerable_code_not_present"}]
default = [{"vulnerability": "x", "namespace": "", "fix-state": "unknown"}]
with open(path, "w", encoding="utf-8") as handle:
    json.dump({"matches": eval(matches), "ignoredMatches": eval(ignored)}, handle)
PY
}

@test "7f) 走査: 検査を通った文書を --vex で Grype に渡し、--fail-on は足さぬ" {
    local work
    work="$(make_product)"
    write_vex "$work"
    write_result "$BATS_TEST_TMPDIR/none.json" "[]" "[]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/none.json"
    echo "$output"
    [ "$status" -eq 0 ]
    cat "$BATS_TEST_TMPDIR/grype.log"
    [ "$(grep -c -- ' --vex ' "$BATS_TEST_TMPDIR/grype.log")" -eq 1 ]
    ! grep -q -- '--fail-on' "$BATS_TEST_TMPDIR/grype.log" || false
    ! grep -q -- '--vex-add' "$BATS_TEST_TMPDIR/grype.log" || false
    cmp "$work/.github/image-scan.openvex.json" "$BATS_TEST_TMPDIR/grype.log.vex"
}

@test "7g) 走査: not_affected の statement が黙らせた物は列に残って落とさず、他は今までどおり落とす" {
    local work
    work="$(make_product)"
    write_vex "$work"
    # 黙らされた Critical・修正版つき(CVE-0000-00000)だけ: 通る・列には残る
    write_result "$BATS_TEST_TMPDIR/silenced.json" "[]" "[finding('CVE-0000-00000', 'Critical', True, vex)]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/silenced.json"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"CVE-0000-00000"*"excepted until"* ]]
    [[ "$output" == *"(blocking: 0)"* ]]
    [[ "$output" != *"the statement for CVE-0000-00000 matches no finding"* ]]
    # 黙らされていない Critical・修正版つき: 落ちる
    write_result "$BATS_TEST_TMPDIR/open.json" "[finding('CVE-0000-00001', 'Critical', True)]" "[]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/open.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"(blocking: 1)"* ]]
    # statement に無い id が Grype の既定の規則で外れた物: 今までどおり数えて落とす(statement の印が無い)
    write_result "$BATS_TEST_TMPDIR/default.json" "[]" "[finding('CVE-0000-00002', 'Critical', True, default)]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/default.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"set aside by a default rule of Grype"* ]]
    # 修正版の無い Critical・High は落とさぬ(定めのまま)
    write_result "$BATS_TEST_TMPDIR/soft.json" "[finding('CVE-0000-00003', 'Critical', False), finding('CVE-0000-00004', 'High', True)]" "[]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/soft.json"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"(blocking: 0)"* ]]
    # statement に当たる発見が無い: 通る(当たらぬ statement の警告は全体の走査だけで、--image では出ぬ)
    write_result "$BATS_TEST_TMPDIR/none.json" "[]" "[]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/none.json"
    [ "$status" -eq 0 ]
}

@test "7h) 走査: 文書が落ちれば Grype を呼ぶ前に落ちる" {
    local work
    work="$(make_product)"
    write_vex "$work" "s['status'] = 'under_investigation'"
    write_result "$BATS_TEST_TMPDIR/none.json" "[]" "[]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/none.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"only not_affected is accepted"* ]]
    [ ! -s "$BATS_TEST_TMPDIR/grype.log" ]
}

@test "7i) 走査: statement が名指す digest と走査した image の digest が合わねば、Grype が黙らせても数えて落とす" {
    local work
    work="$(make_product)"
    write_vex "$work"
    write_result "$BATS_TEST_TMPDIR/silenced.json" "[]" "[finding('CVE-0000-00000', 'Critical', True, vex)]"
    # 別の image(digest B)を走査: statement は digest A を名指す
    SCAN_REF="registry.example/app:1@$DIGEST_B" run run_scan "$work" "$BATS_TEST_TMPDIR/silenced.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"set aside by a statement that does not name this image"* ]]
    [[ "$output" == *"(blocking: 1)"* ]]
    # digest の無い参照(tag だけ)も同じ
    SCAN_REF="registry.example/app:1" run run_scan "$work" "$BATS_TEST_TMPDIR/silenced.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"(blocking: 1)"* ]]
    # 別の脆弱性の statement は、同じ image の他の脆弱性を黙らせぬ
    write_result "$BATS_TEST_TMPDIR/other.json" "[]" "[finding('CVE-0000-00009', 'Critical', True, vex)]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/other.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"(blocking: 1)"* ]]
    # 合えば通る
    run run_scan "$work" "$BATS_TEST_TMPDIR/silenced.json"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"excepted until"* ]]
}

# 2 件の statement(CVE-0000-00000 と CVE-0000-00005、どちらも digest A を名指す)を持つ文書を書く。
write_two_vex() {
    write_vex "$1" 'd["statements"].append(dict(s, vulnerability={"name": "CVE-0000-00005"}))'
}

@test "7n) 走査: statement が (脆弱性 id, digest) を名指した match だけを、Grype が既定の規則で外した物も含めて覆う" {
    local work
    work="$(make_product)"
    write_two_vex "$work"
    # 2 件とも Grype が自分の既定の規則で外した(statement の印が無い): 名指しの組だから覆う・列に残る
    write_result "$BATS_TEST_TMPDIR/default2.json" "[]" \
        "[finding('CVE-0000-00000', 'Critical', True, default), finding('CVE-0000-00005', 'Critical', True, default)]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/default2.json"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"CVE-0000-00000"*"excepted until"* ]]
    [[ "$output" == *"CVE-0000-00005"*"excepted until"* ]]
    [[ "$output" == *"(blocking: 0)"* ]]
    [[ "$output" != *"set aside by a default rule of Grype"* ]]
    # 名指しの無い id(CVE-0000-00002)は、同じ既定の規則で外れても覆わず落とす
    write_result "$BATS_TEST_TMPDIR/default3.json" "[]" \
        "[finding('CVE-0000-00000', 'Critical', True, default), finding('CVE-0000-00002', 'Critical', True, default)]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/default3.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"CVE-0000-00002"*"set aside by a default rule of Grype"* ]]
    [[ "$output" == *"(blocking: 1)"* ]]
    # digest の違う image(digest B)は、同じ id・同じ既定の規則でも覆わず落とす。digest の無い参照も同じ
    SCAN_REF="registry.example/app:1@$DIGEST_B" run run_scan "$work" "$BATS_TEST_TMPDIR/default2.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"set aside by a default rule of Grype"* ]]
    [[ "$output" == *"(blocking: 2)"* ]]
    SCAN_REF="registry.example/app:1" run run_scan "$work" "$BATS_TEST_TMPDIR/default2.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"(blocking: 2)"* ]]
    # statement の無い match(Grype が外さなかった)は、名指しの組でも今までどおり数える(外れた物だけを覆う)
    write_result "$BATS_TEST_TMPDIR/open2.json" "[finding('CVE-0000-00000', 'Critical', True)]" "[]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/open2.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"(blocking: 1)"* ]]
}

@test "7o) 走査: 1 件の statement を抜けば落ちる・90 日を過ぎた statement は効かぬ(既定の規則で外れた match でも)" {
    local work
    work="$(make_product)"
    write_result "$BATS_TEST_TMPDIR/default2.json" "[]" \
        "[finding('CVE-0000-00000', 'Critical', True, default), finding('CVE-0000-00005', 'Critical', True, default)]"
    # 2 件そろえば通る
    write_two_vex "$work"
    run run_scan "$work" "$BATS_TEST_TMPDIR/default2.json"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"(blocking: 0)"* ]]
    # 1 件(CVE-0000-00005)を抜く: 抜いた id の match だけが落ちる
    write_vex "$work"
    run run_scan "$work" "$BATS_TEST_TMPDIR/default2.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"CVE-0000-00005"*"set aside by a default rule of Grype"* ]]
    [[ "$output" == *"(blocking: 1)"* ]]
    # 全部抜く: 2 件とも落ちる
    write_vex "$work" 'd["statements"] = []'
    run run_scan "$work" "$BATS_TEST_TMPDIR/default2.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"(blocking: 2)"* ]]
    # 90 日を過ぎた statement(91 日前)は効かず、Grype を呼ぶ前に落ちる。89 日前は効く
    write_two_vex "$work"
    python3 - "$work/.github/image-scan.openvex.json" <<'PY'
import datetime
import json
import sys

path = sys.argv[1]
d = json.load(open(path, encoding="utf-8"))
old = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=91)).strftime("%Y-%m-%dT%H:%M:%SZ")
d["statements"][1]["timestamp"] = old
json.dump(d, open(path, "w", encoding="utf-8"), indent=2)
PY
    : > "$BATS_TEST_TMPDIR/grype.log"
    run run_scan "$work" "$BATS_TEST_TMPDIR/default2.json"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"older than 90 days"* ]]
    [ ! -s "$BATS_TEST_TMPDIR/grype.log" ]
    write_vex "$work" 'd["statements"].append(dict(s, vulnerability={"name": "CVE-0000-00005"}, timestamp=ago(89)))'
    run run_scan "$work" "$BATS_TEST_TMPDIR/default2.json"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"(blocking: 0)"* ]]
}

# 全体の走査(--image なし)を偽の道具で走らせる。引数: 写し、Grype の結果の fixture、compose の image の行。
run_full_scan() {
    local work="$1" result="$2" image="$3"
    printf 'services:\n  app:\n    image: %s\n' "$image" > "$work/compose.yaml"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -f compose.yaml
    run_scan "$work" "$result" --full
}

@test "7j) 走査(全体): どの走査した image の digest とも合わぬ statement は落ちる。合えば通る" {
    local work ref="registry.example/app:1@$DIGEST_A"
    work="$(make_product)"
    write_vex "$work"
    write_result "$BATS_TEST_TMPDIR/silenced.json" "[]" "[finding('CVE-0000-00000', 'Critical', True, vex)]"
    # 走査する image は digest B、statement は digest A: 効かぬ例外を残さず落とす
    run run_full_scan "$work" "$BATS_TEST_TMPDIR/silenced.json" "registry.example/app:1@$DIGEST_B"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the statement for CVE-0000-00000 names the image $DIGEST_A, which no scanned image has"* ]]
    # 合う image: 通る
    run run_full_scan "$work" "$BATS_TEST_TMPDIR/silenced.json" "$ref"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"excepted until"* ]]
    # 合う image だが当たる発見が無い: 通り、警告
    write_result "$BATS_TEST_TMPDIR/none.json" "[]" "[]"
    run run_full_scan "$work" "$BATS_TEST_TMPDIR/none.json" "$ref"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"::warning::scan-images: the statement for CVE-0000-00000 and the image $DIGEST_A matches no finding"* ]]
}

@test "7k) 走査(全体): BUILDS の image には digest が無く、statement で例外にできぬ" {
    local work
    work="$(make_product)"
    sed -i 's/^BUILDS=()/BUILDS=("app . Dockerfile")/' "$work/scripts/ci/scan-images.sh"
    printf 'FROM scratch\n' > "$work/Dockerfile"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -f Dockerfile
    write_vex "$work"
    # Grype が(例えば built image の RepoDigest で)黙らせても、数えて落とす
    write_result "$BATS_TEST_TMPDIR/silenced.json" "[]" "[finding('CVE-0000-00000', 'Critical', True, vex)]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/silenced.json" --full
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"set aside by a statement that does not name this image"* ]]
    [[ "$output" == *"(blocking: 1)"* ]]
    [[ "$output" == *"names the image $DIGEST_A, which no scanned image has"* ]]
    [[ "$output" == *"an image of BUILDS has no digest to name"* ]]
}

@test "7l) 走査(全体): pin の検査が Dockerfile と読む名は、大小の字・Containerfile・拡張でも、BUILDS に無ければ走査が落とす" {
    local work name
    for name in Dockerfile dockerfile DOCKERFILE Dockerfile.dev Containerfile Containerfile.dev containerfile.prod \
        app.dockerfile APP.Dockerfile sub/dir/dockerfile.Prod; do
        work="$(make_product)"
        mkdir -p "$(dirname "$work/$name")"
        printf 'FROM scratch\n' > "$work/$name"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -f "$name"
        # 手元の写しの pin の検査はその名を Dockerfile と読む(読んで pin を検べる名は、走査も数える)
        run run_check "$work" check-image-pins.sh --dockerfiles
        [ "$status" -eq 0 ]
        [ "$output" = "$name" ]
        write_result "$BATS_TEST_TMPDIR/none.json" "[]" "[]"
        run run_scan "$work" "$BATS_TEST_TMPDIR/none.json" --full
        echo "$name -> $status"
        echo "$output"
        [ "$status" -eq 2 ]
        [[ "$output" == *"::error file=$name::scan-images: this Dockerfile is not in BUILDS"* ]]
        [[ "$output" == *"1 Dockerfile(s) would not be scanned"* ]]
        [ ! -s "$BATS_TEST_TMPDIR/grype.log" ]
    done
    # 対照: Dockerfile と読まれぬ名(Dockerfile-dev・Dockerfile の語を含むだけの名)は pin の検査も走査も数えぬ
    work="$(make_product)"
    printf 'FROM scratch\n' > "$work/Dockerfile-dev"
    printf 'FROM scratch\n' > "$work/notes-about-Dockerfile.md"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -f Dockerfile-dev notes-about-Dockerfile.md
    run run_check "$work" check-image-pins.sh --dockerfiles
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run run_check "$work" scan-images.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to scan"* ]]
}

@test "7m) 走査(全体): REQUIRE_REGISTRY_IMAGE が 1 で pin の検査が image を 1 つも挙げねば、build する image が有っても落ちる" {
    local work
    work="$(make_product)"
    sed -i -e 's/^REQUIRE_REGISTRY_IMAGE=0/REQUIRE_REGISTRY_IMAGE=1/' -e 's/^BUILDS=()/BUILDS=("app . Dockerfile")/' \
        "$work/scripts/ci/scan-images.sh"
    printf 'FROM scratch\n' > "$work/Dockerfile"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -f Dockerfile
    write_vex "$work"
    write_result "$BATS_TEST_TMPDIR/none.json" "[]" "[]"
    run run_scan "$work" "$BATS_TEST_TMPDIR/none.json" --full
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"scan-images: no image found in the tracked files"* ]]
    [ ! -s "$BATS_TEST_TMPDIR/grype.log" ]
    # 対照: 同じ写しで image が 1 つ挙がれば先へ進んで通る
    run run_full_scan "$work" "$BATS_TEST_TMPDIR/none.json" "registry.example/app:1@$DIGEST_A"
    echo "$output"
    [ "$status" -eq 0 ]
    # 対照: 既定(0)では、image が無くても build する image が有れば先へ進む(7k と同じ形)
    work="$(make_product)"
    sed -i 's/^BUILDS=()/BUILDS=("app . Dockerfile")/' "$work/scripts/ci/scan-images.sh"
    printf 'FROM scratch\n' > "$work/Dockerfile"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -f Dockerfile
    write_vex "$work"
    run run_scan "$work" "$BATS_TEST_TMPDIR/none.json" --full
    echo "$output"
    [[ "$output" != *"no image found in the tracked files"* ]]
}

# repo/ の写しだけを持つ使い捨ての repo を作り、共通の関門の scan にかける。引数: 写す元の dir、語の一覧。
leak_scan_tree() {
    local src="$1" words="$2" work
    work="$(mktemp -d "$BATS_TEST_TMPDIR/scan.XXXXXX")"
    cp -a "$src/." "$work/"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q -b main "$work"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        git -C "$work" -c user.name=tester -c user.email=tester@example.invalid -c core.hooksPath=/dev/null \
        commit -q -m "add files"
    # 写した file の数と commit に入った数が同じこと(取りこぼしの無い確かめ)
    [ "$(git -C "$work" ls-files | wc -l)" -eq "$(find "$src" -type f | wc -l)" ] || return 3
    python3 "$GATE" scan --repo "$work" --range HEAD --words-file "$words"
}

@test "8) repo/ の下の全 file で leak_gate の当たりが 0" {
    local words="${SHOGUN_LEAK_WORDS_FILE:-$HOME/.config/multi-agent-shogun/leak_words.txt}"
    run leak_scan_tree "$PRODUCT" "$words"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"commits=1 "*"findings=0 "* ]]
}

@test "8b) leak_gate の走査は当たりを数える(空振りでない)" {
    mkdir -p "$BATS_TEST_TMPDIR/dirty/.github"
    echo "see zzleakword-alpha here" > "$BATS_TEST_TMPDIR/dirty/.github/note.md"
    echo "zzleakword-alpha" > "$BATS_TEST_TMPDIR/words.txt"
    run leak_scan_tree "$BATS_TEST_TMPDIR/dirty" "$BATS_TEST_TMPDIR/words.txt"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"findings=1 "* ]]
}

# ---------------------------------------------------------------------------------------------------------------------
# 9) 試験の件数の検査(scripts/ci/check-test-count.sh): 実行された試験が 1 件以上、飛ばしが 0、base の件数より減っておらぬ
# ---------------------------------------------------------------------------------------------------------------------

# 件数の検査の試験用の repo を作り、path を出す。写しの test.sh は、根の spec の file(行は「run N」か「skip N」)を
# 読み、その数の <testcase> を持つ JUnit XML を test-results/out.xml に書く。
make_count_repo() {
    local work
    work="$(mktemp -d "$BATS_TEST_TMPDIR/count.XXXXXX")"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q -b main "$work"
    mkdir -p "$work/scripts/ci"
    cp "$PRODUCT/scripts/ci/check-test-count.sh" "$work/scripts/ci/"
    write_fixture_test "$work" ""
    echo "$work"
}

# 写しの scripts/ci/test.sh を試験用の物に書く。第 2 引数の字は末尾に足す。
write_fixture_test() {
    cat >"$1/scripts/ci/test.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
mkdir -p "$root/test-results"
{
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<testsuites><testsuite name="suite">'
    i=0
    while read -r kind n; do
        for ((j = 0; j < n; j++)); do
            i=$((i + 1))
            if [ "$kind" = skip ]; then
                echo "<testcase classname=\"c\" name=\"t$i\"><skipped message=\"later\"/></testcase>"
            else
                echo "<testcase classname=\"c\" name=\"t$i\"/>"
            fi
        done
    done <"$root/spec"
    echo '</testsuite></testsuites>'
} >"$root/test-results/out.xml"
SH
    printf '%s\n' "$2" >>"$1/scripts/ci/test.sh"
}

# 写しに spec を書いて commit し、その commit の hash を出す。引数: 写し、spec の字(空でもよい)。
commit_spec() {
    printf '%s' "$2" >"$1/spec"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$1" add -A -f
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$1" -c user.name=tester -c user.email=tester@example.invalid \
        commit -q -m "chore: test fixture"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$1" rev-parse HEAD
}

# 写しの test.sh を走らせて(head の結果を書き)、検査を打つ。引数: 写し、検査への引数。
count_check() {
    (cd "$1" && bash scripts/ci/test.sh) && run_check "$1" check-test-count.sh "${@:2}"
}

@test "9a) 試験が 0 件(XML はあるが testcase が無い)なら落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    run count_check "$w"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no test was executed (0 test cases, 0 skipped)"* ]]
}

@test "9b) skip だけなら落ちる(skip は実行に数えぬ)" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" $'skip 4\n' >/dev/null
    run count_check "$w"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no test was executed (4 test cases, 4 skipped)"* ]]
}

@test "9c) 飛ばしが無く 1 件でも実行されれば通る(base 無し=main への push)" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" $'run 1\n' >/dev/null
    run count_check "$w"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"head: 1 executed (1 test cases, 0 skipped) in 1 result file(s)"* ]]
    [[ "$output" == *"no base commit given"* ]]
}

@test "9d) base より減れば落ちる" {
    local w base
    w="$(make_count_repo)"
    base="$(commit_spec "$w" $'run 3\n')"
    commit_spec "$w" $'run 2\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"base: 3 executed (3 test cases, 0 skipped) in 1 result file(s)"* ]]
    [[ "$output" == *"the head executed 2 tests and the base commit 3"* ]]
}

@test "9e) base と同じ数なら通る" {
    local w base
    w="$(make_count_repo)"
    base="$(commit_spec "$w" $'run 3\n')"
    commit_spec "$w" $'run 2\nrun 1\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ok: 3 executed at the head, 3 at the base commit"* ]]
}

@test "9f) base より増えれば通る" {
    local w base
    w="$(make_count_repo)"
    base="$(commit_spec "$w" $'run 3\n')"
    commit_spec "$w" $'run 4\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ok: 4 executed at the head, 3 at the base commit"* ]]
}

@test "9g) 結果の XML が無い(dir が無い・dir が空)なら落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" $'run 1\n' >/dev/null
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no result directory at"* ]]
    mkdir "$w/test-results"
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no *.xml result file under"* ]]
}

@test "9h) 壊れた XML・JUnit でない XML・DOCTYPE や entity を持つ XML は落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" $'run 1\n' >/dev/null
    mkdir "$w/test-results"
    printf '<testsuites><testsuite><testcase name="a">' >"$w/test-results/out.xml"
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not well-formed XML"* ]]
    printf '<html><testcase name="a"/></html>' >"$w/test-results/out.xml"
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not JUnit XML (its root element is <html>)"* ]]
    printf '<!DOCTYPE testsuites [<!ENTITY a "b">]><testsuites><testsuite><testcase name="a"/></testsuite></testsuites>' >"$w/test-results/out.xml"
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"declares a DOCTYPE or an entity"* ]]
}

@test "9i) 1 つでも読めぬ XML が混じれば、他が良くても落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" $'run 2\n' >/dev/null
    (cd "$w" && bash scripts/ci/test.sh)
    printf 'not xml' >"$w/test-results/other.xml"
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"other.xml is not well-formed XML"* ]]
}

@test "9j) 深い所にある複数の XML は足し合わせる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" $'run 2\n' >/dev/null
    (cd "$w" && bash scripts/ci/test.sh)
    mkdir -p "$w/test-results/deep/er"
    printf '<testsuite name="x"><testcase name="a"/><testcase name="b"><failure/></testcase></testsuite>' \
        >"$w/test-results/deep/er/more.xml"
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"head: 4 executed (4 test cases, 0 skipped) in 2 result file(s)"* ]]
}

@test "9k) 初めの PR: base に test.sh が無い・test.sh が結果を書かぬ時は、1 件以上だけを求めて通る(注記を出す)" {
    local w base
    w="$(make_count_repo)"
    # base: test.sh の無い commit
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$w" -c user.name=tester -c user.email=tester@example.invalid \
        commit -q --allow-empty -m "chore: empty start"
    base="$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$w" rev-parse HEAD)"
    commit_spec "$w" $'run 1\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the base commit has no scripts/ci/test.sh, so it has no test count"* ]]
    # base: 雛形の置き場の test.sh(結果を書かず、落ちる)
    w="$(make_count_repo)"
    cp "$PRODUCT/scripts/ci/test.sh" "$w/scripts/ci/test.sh"
    base="$(commit_spec "$w" "")"
    write_fixture_test "$w" ""
    commit_spec "$w" $'run 1\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the base commit has no readable test result"* ]]
    [[ "$output" == *"exited with 1"* ]]
}

@test "9l) 初めの PR: 雛形の置き場のままの test.sh は落ち、検査も結果が無くて落ちる(0 件で緑にならぬ)" {
    local w
    w="$(make_product)"
    run bash -c "cd '$w' && bash scripts/ci/test.sh"
    [ "$status" -eq 1 ]
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the head has no readable test result"* ]]
}

@test "9m) base の test.sh が落ちても、書いた XML は数える" {
    local w base
    w="$(make_count_repo)"
    write_fixture_test "$w" "exit 1"
    base="$(commit_spec "$w" $'run 3\n')"
    write_fixture_test "$w" ""
    commit_spec "$w" $'run 2\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"exited with 1; the result files it wrote are still counted"* ]]
    [[ "$output" == *"the head executed 2 tests and the base commit 3"* ]]
}

@test "9n) base の結果が壊れていれば、base の件数は無いとして 1 件以上だけを求める(直す PR を塞がぬ)" {
    local w base
    w="$(make_count_repo)"
    write_fixture_test "$w" 'printf broken >"$root/test-results/out.xml"'
    base="$(commit_spec "$w" $'run 3\n')"
    write_fixture_test "$w" ""
    commit_spec "$w" $'run 1\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the base commit has no readable test result"* ]]
}

@test "9o) base の commit が clone に無ければ落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" $'run 1\n' >/dev/null
    run count_check "$w" "--base=$(printf 'c%.0s' $(seq 40))"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not in this clone: check out the whole history (fetch-depth: 0)"* ]]
}

@test "9p) base の検査の後、base 用の worktree が残らぬ" {
    local w base
    w="$(make_count_repo)"
    base="$(commit_spec "$w" $'run 1\n')"
    commit_spec "$w" $'run 2\n' >/dev/null
    run count_check "$w" "--base=$base"
    [ "$status" -eq 0 ]
    [ "$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$w" worktree list | wc -l)" -eq 1 ]
}

@test "9q) 知らぬ引数は 2 で落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" $'run 1\n' >/dev/null
    run run_check "$w" check-test-count.sh --nope
    [ "$status" -eq 2 ]
}

@test "9r) 実の bats の JUnit 出力: 1 件実行なら通り、skip が 1 つでもあれば落ち、0 件なら落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    mkdir -p "$w/tests" "$w/test-results"
    printf '%s\n' '#!/usr/bin/env bats' '@test "runs" {' '  true' '}' >"$w/tests/a.bats"
    bats --report-formatter junit --output "$w/test-results" "$w/tests/a.bats" >/dev/null
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"head: 1 executed (1 test cases, 0 skipped) in 1 result file(s)"* ]]
    printf '%s\n' '#!/usr/bin/env bats' '@test "runs" {' '  true' '}' '@test "later" {' '  skip "later"' '}' >"$w/tests/a.bats"
    bats --report-formatter junit --output "$w/test-results" "$w/tests/a.bats" >/dev/null
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"head: 1 executed (2 test cases, 1 skipped) in 1 result file(s)"* ]]
    [[ "$output" == *"the head has skipped tests (1 skipped test case(s), 0 skipped suite(s) with no test case of their own)"* ]]
    [[ "$output" == *"skipped: report.xml: a.bats later"* ]]
    # file 全体を setup_file で飛ばしても、各 testcase に skipped が付く
    printf '%s\n' '#!/usr/bin/env bats' 'setup_file() { skip "whole file"; }' '@test "a" {' '  true' '}' >"$w/tests/b.bats"
    printf '%s\n' '#!/usr/bin/env bats' '@test "runs" {' '  true' '}' >"$w/tests/a.bats"
    bats --report-formatter junit --output "$w/test-results" "$w/tests/a.bats" "$w/tests/b.bats" >/dev/null
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the head has skipped tests (1 skipped test case(s), 0 skipped suite(s) with no test case of their own)"* ]]
    printf '%s\n' '#!/usr/bin/env bats' '@test "later" {' '  skip "later"' '}' >"$w/tests/a.bats"
    bats --report-formatter junit --output "$w/test-results" "$w/tests/a.bats" >/dev/null
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no test was executed (1 test cases, 1 skipped)"* ]]
    : >"$w/tests/a.bats"
    bats --report-formatter junit --output "$w/test-results" "$w/tests/a.bats" >/dev/null
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
}

@test "9s) pytest と node の実の JUnit 出力の形(skip と 0 件)を読める" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    mkdir -p "$w/test-results"
    # pytest --junitxml の出力(1 件実行・1 件 skip)
    printf '%s' '<?xml version="1.0" encoding="utf-8"?><testsuites name="pytest tests"><testsuite name="pytest" errors="0" failures="0" skipped="1" tests="2" time="0.008"><testcase classname="t.test_a" name="test_a" time="0.000"/><testcase classname="t.test_b" name="test_b" time="0.000"><skipped type="pytest.skip" message="later">t.py:2: later</skipped></testcase></testsuite></testsuites>' \
        >"$w/test-results/pytest.xml"
    # node --test --test-reporter=junit の出力(1 件 skip。末尾に注記の行)
    printf '%s\n' '<?xml version="1.0" encoding="utf-8"?>' '<testsuites>' \
        '	<testcase name="a" time="0.000473" classname="test" file="a.test.js">' '		<skipped type="skipped" message="true"/>' '	</testcase>' \
        '	<!-- tests 1 -->' '	<!-- skipped 1 -->' '</testsuites>' >"$w/test-results/node.xml"
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"head: 1 executed (3 test cases, 2 skipped) in 2 result file(s)"* ]]
    [[ "$output" == *"the head has skipped tests (2 skipped test case(s), 0 skipped suite(s) with no test case of their own)"* ]]
    # pytest の 0 件の出力(testsuite だけ・testcase 無し)
    printf '%s' '<?xml version="1.0" encoding="utf-8"?><testsuites name="pytest tests"><testsuite name="pytest" errors="0" failures="0" skipped="0" tests="0" time="0.004" /></testsuites>' \
        >"$w/test-results/pytest.xml"
    printf '%s' '<?xml version="1.0" encoding="UTF-8"?>
<testsuites time="0">
</testsuites>' >"$w/test-results/node.xml"
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no test was executed (0 test cases, 0 skipped)"* ]]
}

@test "9s2) git が追う結果の file が 1 つでも在れば落ちる(試験が走っておらずとも件数を満たす XML でも)" {
    local w
    w="$(make_count_repo)"
    mkdir -p "$w/test-results"
    printf '<testsuites><testsuite name="s"><testcase name="a"/></testsuite></testsuites>' >"$w/test-results/out.xml"
    commit_spec "$w" "" >/dev/null
    [ -n "$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$w" ls-files test-results)" ]
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"git tracks 1 file(s) under test-results/ (first: test-results/out.xml)"* ]]
    [[ "$output" != *"head:"* ]]
    # XML でない file(.gitkeep 等)でも、追われておれば落ちる
    w="$(make_count_repo)"
    mkdir -p "$w/test-results"
    : >"$w/test-results/.gitkeep"
    commit_spec "$w" $'run 2\n' >/dev/null
    run count_check "$w"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"git tracks 1 file(s) under test-results/ (first: test-results/.gitkeep)"* ]]
}

@test "9s3) 結果が追われておらねば今のまま通る(.gitignore に入れておく形・index に足しただけの物は追われた物)" {
    local w
    w="$(make_count_repo)"
    printf 'test-results/\n' >"$w/.gitignore"
    commit_spec "$w" $'run 2\n' >/dev/null
    run count_check "$w"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"head: 2 executed (2 test cases, 0 skipped) in 1 result file(s)"* ]]
    # commit せずとも index に足せば追われた物として落ちる
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$w" add -f test-results/out.xml
    run run_check "$w" check-test-count.sh
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"git tracks 1 file(s) under test-results/"* ]]
}

@test "9s4) git の repo の外・git が無い時は、黙って通さず落ちる" {
    local w bin
    w="$(mktemp -d "$BATS_TEST_TMPDIR/nogit.XXXXXX")"
    mkdir -p "$w/scripts/ci" "$w/test-results"
    cp "$PRODUCT/scripts/ci/check-test-count.sh" "$w/scripts/ci/"
    printf '<testsuites><testsuite name="s"><testcase name="a"/></testsuite></testsuites>' >"$w/test-results/out.xml"
    # git の repo の外(上の repo を探させぬ)
    run env GIT_CEILING_DIRECTORIES="$BATS_TEST_TMPDIR" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        bash "$w/scripts/ci/check-test-count.sh"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot ask git whether test-results/ is tracked"* ]]
    # git の無い PATH(git の repo の中でも落ちる)
    w="$(make_count_repo)"
    commit_spec "$w" $'run 1\n' >/dev/null
    (cd "$w" && bash scripts/ci/test.sh)
    bin="$BATS_TEST_TMPDIR/nogit-bin"
    mkdir -p "$bin"
    ln -s "$(command -v bash)" "$bin/bash"
    ln -s "$(command -v python3)" "$bin/python3"
    ln -s "$(command -v dirname)" "$bin/dirname"
    run env PATH="$bin" "$(command -v bash)" "$w/scripts/ci/check-test-count.sh"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot ask git whether test-results/ is tracked"* ]]
}

@test "9s5) base の commit が結果の file を追っていても、base の件数はその test.sh が書いた物だけ(注記を出し、直す変えを塞がぬ)" {
    local w base
    w="$(make_count_repo)"
    mkdir -p "$w/test-results"
    printf '<testsuites><testsuite name="old"><testcase name="a"/><testcase name="b"/><testcase name="c"/><testcase name="d"/><testcase name="e"/></testsuite></testsuites>' \
        >"$w/test-results/old.xml"
    base="$(commit_spec "$w" $'run 3\n')"
    [ -n "$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$w" ls-tree -r --name-only "$base" test-results)" ]
    # head: 追われた結果を外す(数は同じ 3)
    rm "$w/test-results/old.xml"
    commit_spec "$w" $'run 3\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the base commit tracks files under test-results/"* ]]
    [[ "$output" == *"base: 3 executed (3 test cases, 0 skipped) in 1 result file(s)"* ]]
    [[ "$output" == *"ok: 3 executed at the head, 3 at the base commit"* ]]
    # base の数は水増しされぬ: head が base の test.sh の数より少なければ、やはり落ちる(commit に結果を巻き込まぬよう先に消す)
    rm -r "$w/test-results"
    commit_spec "$w" $'run 2\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the head executed 2 tests and the base commit 3"* ]]
}

# 件数の検査に、XML の字 1 つを結果の file として読ませる。引数: 写し、XML の字。
check_xml() {
    mkdir -p "$1/test-results"
    printf '%s\n' "$2" >"$1/test-results/out.xml"
    run run_check "$1" check-test-count.sh
    echo "$output"
}

@test "9u) 飛ばしは 1 つでも落ちる(名を出し、base の試験は走らせぬ)" {
    local w base
    w="$(make_count_repo)"
    base="$(commit_spec "$w" $'run 3\n')"
    commit_spec "$w" $'run 5\nskip 1\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"head: 5 executed (6 test cases, 1 skipped) in 1 result file(s)"* ]]
    [[ "$output" == *"skipped: out.xml: c t6"* ]]
    [[ "$output" == *"::error::check-test-count: the head has skipped tests (1 skipped test case(s), 0 skipped suite(s) with no test case of their own): a check with a skipped test does not pass"* ]]
    [[ "$output" != *"running scripts/ci/test.sh of the base commit"* ]]
}

@test "9u2) 失敗は件数の検査では実行に数え、飛ばしが混じれば落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    check_xml "$w" '<testsuites><testsuite name="s" failures="1" skipped="0"><testcase name="a"/><testcase name="b"><failure/></testcase><testcase name="c"><error/></testcase></testsuite></testsuites>'
    [ "$status" -eq 0 ]
    [[ "$output" == *"head: 3 executed (3 test cases, 0 skipped)"* ]]
    check_xml "$w" '<testsuites><testsuite name="s" failures="1" skipped="1"><testcase name="a"/><testcase name="b"><failure/></testcase><testcase name="c"><skipped/></testcase></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"the head has skipped tests (1 skipped test case(s), 0 skipped suite(s) with no test case of their own)"* ]]
}

@test "9u3) base に飛ばしがあっても、head に無く実行の数が減らねば通る" {
    local w base
    w="$(make_count_repo)"
    base="$(commit_spec "$w" $'run 3\nskip 2\n')"
    commit_spec "$w" $'run 3\n' >/dev/null
    run count_check "$w" "--base=$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"base: 3 executed (5 test cases, 2 skipped) in 1 result file(s)"* ]]
    [[ "$output" == *"ok: 3 executed at the head, 3 at the base commit"* ]]
}

@test "9v) PHPUnit の飛ばしの形(skip・incomplete・setUpBeforeClass で class ごと)は落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    # PHPUnit 11.5: markTestSkipped・markTestIncomplete・#[Depends]・#[Requires...] はどれも <skipped/>
    check_xml "$w" '<testsuites><testsuite name="ATest" file="/t/ATest.php" tests="3" skipped="2"><testcase name="testRuns" class="ATest"/><testcase name="testSkip" class="ATest"><skipped/></testcase><testcase name="testIncomplete" class="ATest"><skipped/></testcase></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"the head has skipped tests (2 skipped test case(s), 0 skipped suite(s) with no test case of their own)"* ]]
    # setUpBeforeClass で markTestSkipped: 1 file の走り(属性も testcase も無い suite)。他の class の試験は走っている
    check_xml "$w" '<testsuites><testsuite name="all" tests="1" skipped="0"><testsuite name="ATest" file="/t/ATest.php" tests="1" skipped="0"><testcase name="testRuns" class="ATest"/></testsuite><testsuite name="CTest" file="/t/CTest.php"/></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"head: 1 executed (1 test cases, 0 skipped)"* ]]
    [[ "$output" == *"skipped: out.xml: suite CTest holds no test case of its class"* ]]
    [[ "$output" == *"the head has skipped tests (0 skipped test case(s), 1 skipped suite(s) with no test case of their own)"* ]]
    # 同じく directory の走り(tests="0" skipped="0" の suite)
    check_xml "$w" '<testsuites><testsuite name="all" tests="1"><testsuite name="ATest" file="/t/ATest.php" tests="1"><testcase name="testRuns" class="ATest"/></testsuite><testsuite name="CTest" file="/t/CTest.php" tests="0" assertions="0" errors="0" failures="0" skipped="0" time="0.000000"/></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"0 skipped test case(s), 1 skipped suite(s) with no test case"* ]]
    # data provider の入れ子の suite は testcase を持つので通る
    check_xml "$w" '<testsuites><testsuite name="ITest" file="/t/ITest.php" tests="2"><testsuite name="ITest::testP" tests="2"><testcase name="testP with data set #0" class="ITest"/><testcase name="testP with data set #1" class="ITest"/></testsuite></testsuite></testsuites>'
    [ "$status" -eq 0 ]
    [[ "$output" == *"head: 2 executed (2 test cases, 0 skipped)"* ]]

    # class ごとの飛ばしの後に別の class が走ると、PHPUnit は飛ばした suite を閉じず、次の class の suite を中へ入れ子で書く。
    # 下の 4 つは PHPUnit 11.5.57 の実の出力の形(属性は判じに使う物だけを残した)。
    local ran_a ran_c
    ran_a='<testsuite name="AOkTest" file="/t/AOkTest.php" tests="1" skipped="0"><testcase name="testR" file="/t/AOkTest.php" class="AOkTest" classname="AOkTest"/></testsuite>'
    ran_c='<testsuite name="COkTest" file="/t/COkTest.php" tests="3" skipped="0"><testsuite name="COkTest::testP" tests="2" skipped="0"><testcase name="testP with data set #0" file="/t/COkTest.php" class="COkTest" classname="COkTest"/><testcase name="testP with data set #1" file="/t/COkTest.php" class="COkTest" classname="COkTest"/></testsuite><testcase name="testR" file="/t/COkTest.php" class="COkTest" classname="COkTest"/></testsuite>'
    # 飛ばした class が初め
    check_xml "$w" '<testsuites><testsuite name="CLI Arguments"><testsuite name="BSkipTest" file="/t/BSkipTest.php" tests="3" skipped="0">'"$ran_c"'</testsuite></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"head: 3 executed (3 test cases, 0 skipped)"* ]]
    [[ "$output" == *"skipped: out.xml: suite BSkipTest holds no test case of its class"* ]]
    [[ "$output" == *"0 skipped test case(s), 1 skipped suite(s) with no test case of their own"* ]]
    # 中
    check_xml "$w" '<testsuites><testsuite name="CLI Arguments">'"$ran_a"'<testsuite name="BSkipTest" file="/t/BSkipTest.php" tests="3" skipped="0">'"$ran_c"'</testsuite></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"skipped: out.xml: suite BSkipTest holds no test case of its class"* ]]
    [[ "$output" == *"0 skipped test case(s), 1 skipped suite(s) with no test case of their own"* ]]
    # 2 つ続き(1 つ目の suite は属性を持たず、2 つ目を中に持つ)
    check_xml "$w" '<testsuites><testsuite name="CLI Arguments"><testsuite name="ASkipTest" file="/t/ASkipTest.php"><testsuite name="BSkipTest" file="/t/BSkipTest.php" tests="3" skipped="0">'"$ran_c"'</testsuite></testsuite></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"skipped: out.xml: suite ASkipTest holds no test case of its class"* ]]
    [[ "$output" == *"skipped: out.xml: suite BSkipTest holds no test case of its class"* ]]
    [[ "$output" == *"0 skipped test case(s), 2 skipped suite(s) with no test case of their own"* ]]
    # 最後
    check_xml "$w" '<testsuites><testsuite name="CLI Arguments">'"$ran_a"'<testsuite name="BSkipTest" file="/t/BSkipTest.php" tests="0" assertions="0" errors="0" failures="0" skipped="0" time="0.000000"/></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"skipped: out.xml: suite BSkipTest holds no test case of its class"* ]]
    [[ "$output" == *"0 skipped test case(s), 1 skipped suite(s) with no test case of their own"* ]]
    # 全ての class が走った並び(名前空間つきの class)は通る
    check_xml "$w" '<testsuites><testsuite name="CLI Arguments">'"$ran_a"'<testsuite name="Tests\Unit\DTest" file="/t/DTest.php" tests="1"><testcase name="testR" file="/t/DTest.php" class="Tests\Unit\DTest" classname="Tests.Unit.DTest"/></testsuite>'"$ran_c"'</testsuite></testsuites>'
    [ "$status" -eq 0 ]
    [[ "$output" == *"head: 5 executed (5 test cases, 0 skipped)"* ]]
}

@test "9v2) pytest の飛ばしの形(skip・xfail・module ごと)は落ちる" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    local head='<testsuites name="pytest tests"><testsuite name="pytest" skipped="1" tests="2"><testcase classname="t" name="test_runs"/>'
    check_xml "$w" "$head"'<testcase classname="t" name="test_skip"><skipped type="pytest.skip" message="later">later</skipped></testcase></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    check_xml "$w" "$head"'<testcase classname="t" name="test_xfail"><skipped type="pytest.xfail" message="" /></testcase></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    check_xml "$w" "$head"'<testcase classname="" name="test_b"><skipped message="collection skipped">whole module</skipped></testcase></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"the head has skipped tests (1 skipped test case(s), 0 skipped suite(s) with no test case of their own)"* ]]
}

@test "9v3) node --test の飛ばしの形(skip・todo・describe.skip)は落ち、試験の無い suite は落とさぬ" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    local head='<testsuites><testcase name="runs" classname="test" file="/t/a.test.js"/>'
    check_xml "$w" "$head"'<testcase name="skip" classname="test"><skipped type="skipped" message="true"/></testcase></testsuites>'
    [ "$status" -eq 1 ]
    check_xml "$w" "$head"'<testcase name="todo" classname="test"><skipped type="todo" message="true"/></testcase></testsuites>'
    [ "$status" -eq 1 ]
    # describe.skip は、その describe の名の testcase 1 つになる
    check_xml "$w" "$head"'<testcase name="dskip" classname="test"><skipped type="skipped" message="true"/></testcase></testsuites>'
    [ "$status" -eq 1 ]
    check_xml "$w" "$head"'<testsuite name="empty" tests="0" skipped="0" disabled="0"/></testsuites>'
    [ "$status" -eq 0 ]
}

@test "9v4) Go の JUnit の変換の出力の形(skip は落ち、試験の無い package は落とさぬ)" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    # gotestsum の形(message を持つ skipped)
    check_xml "$w" '<testsuites tests="2"><testsuite tests="2" name="example.invalid/p"><testcase classname="example.invalid/p" name="TestA"></testcase><testcase classname="example.invalid/p" name="TestB/sub"><skipped message="=== RUN   TestB/sub"></skipped></testcase></testsuite></testsuites>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"skipped: out.xml: example.invalid/p TestB/sub"* ]]
    # go test -json から自前で変える script の形(空の skipped)
    check_xml "$w" '<testsuite name="go test"><testcase classname="p" name="TestA"/><testcase classname="p" name="TestB"><skipped /></testcase></testsuite>'
    [ "$status" -eq 1 ]
    # 試験の file の無い package は testcase の無い suite(file 属性なし)
    check_xml "$w" '<testsuites><testsuite tests="1" name="example.invalid/p"><testcase classname="example.invalid/p" name="TestA"/></testsuite><testsuite tests="0" name="example.invalid/notests"/></testsuites>'
    [ "$status" -eq 0 ]
}

@test "9w) suite の skipped・disabled が 0 でないのに飛ばしを持つ testcase が無ければ落ちる" {
    local w attr
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    for attr in skipped disabled; do
        check_xml "$w" "<testsuites><testsuite name=\"s\" $attr=\"1\"><testcase name=\"a\"/></testsuite></testsuites>"
        [ "$status" -eq 1 ]
        [[ "$output" == *"suite s reports skipped tests that no test case names"* ]]
        check_xml "$w" "<testsuites $attr=\"2\"><testsuite name=\"s\"><testcase name=\"a\"/></testsuite></testsuites>"
        [ "$status" -eq 1 ]
        check_xml "$w" "<testsuites $attr=\"0\"><testsuite name=\"s\" $attr=\"\"><testcase name=\"a\"/></testsuite></testsuites>"
        [ "$status" -eq 0 ]
    done
}

@test "9x) 飛ばした試験の名に改行と CI の命令の字があっても、行の頭に出ぬ" {
    local w
    w="$(make_count_repo)"
    commit_spec "$w" "" >/dev/null
    check_xml "$w" '<testsuite name="s"><testcase name="a"/><testcase classname="c" name="x&#10;::add-mask::y&#13;::stop-commands::z"><skipped/></testcase></testsuite>'
    [ "$status" -eq 1 ]
    [[ "$output" == *"skipped: out.xml: c x ::add-mask::y ::stop-commands::z"* ]]
    ! grep -qE '^[[:space:]]*::(add-mask|stop-commands)' <<<"$output" || false
}

@test "9t) ci.yml: test の job は履歴を全部取り、test.sh の後に件数の検査を走らせ、検査は飛ばせぬ" {
    run python3 - "$WORKFLOWS/ci.yml" <<'PY'
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    job = yaml.safe_load(fh)["jobs"]["test"]
steps = job["steps"]
runs = [str(s.get("run", "")).strip() for s in steps]
# the step takes the script of the base commit (see the wiring test 16), and ends by running it with the base commit
hits = [i for i, r in enumerate(runs) if r.endswith('bash "$script" --base="$BASE_SHA"') and "check-test-count.sh" in r]
if len(hits) != 1:
    sys.exit(f"exactly one step must run the count check: {runs}")
at = hits[0]
if 'git show "$BASE_SHA:$script"' not in runs[at]:
    sys.exit("the count check must run the script of the base commit")
if "bash scripts/ci/test.sh" not in runs[:at]:
    sys.exit("the count check must run after scripts/ci/test.sh")
if "if" in job or "if" in steps[at] or steps[at].get("continue-on-error") or job.get("continue-on-error"):
    sys.exit("the count check must not be skipped or allowed to fail")
want_env = "${{ github.event_name == 'pull_request' && github.event.pull_request.base.sha || '' }}"
if str(steps[at].get("env", {}).get("BASE_SHA", "")) != want_env:
    sys.exit(f"BASE_SHA differs: {steps[at].get('env')}")
checkout = [s for s in steps if str(s.get("uses", "")).startswith("actions/checkout@")]
if len(checkout) != 1 or (checkout[0].get("with") or {}).get("fetch-depth") != 0:
    sys.exit("the checkout must take the whole history (fetch-depth: 0)")
PY
    echo "$output"
    [ "$status" -eq 0 ]
}
