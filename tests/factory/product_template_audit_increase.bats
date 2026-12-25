#!/usr/bin/env bats
# product_template_audit_increase.bats: the dependency audit of the product template with --base fails only on what
# the change adds (templates/factory-product/repo/scripts/ci/audit-dependencies.sh and its step in security.yml).
# docker is faked: the fake reads the lock file it is given and answers from a small advisory list in the shape of
# "composer audit --format=json" and "npm audit --json". No network, no Docker.

setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    PRODUCT="$ROOT/templates/factory-product/repo"
    W="$BATS_TEST_TMPDIR/product"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
    export CALLS="$BATS_TEST_TMPDIR/calls" DB="$BATS_TEST_TMPDIR/db.json" SUMMARY="$BATS_TEST_TMPDIR/summary.md"
    unset BREAK_TOOL GITHUB_STEP_SUMMARY
    : >"$CALLS"
    mkdir -p "$BATS_TEST_TMPDIR/stubs" "$W/scripts/ci"
    # AUDIT_SCRIPT: a copy broken on purpose, to show which tests fail.
    cp "${AUDIT_SCRIPT:-$PRODUCT/scripts/ci/audit-dependencies.sh}" "$W/scripts/ci/audit-dependencies.sh"
    write_fake_docker
    PATH="$BATS_TEST_TMPDIR/stubs:$PATH"
    cat >"$DB" <<'JSON'
{
  "composer": {
    "acme/http": {"1.0.0": ["PKSA-aaaa"], "1.0.1": ["PKSA-aaaa"], "3.0.0": ["PKSA-cccc"]},
    "acme/mail": {"1.0.0": ["PKSA-bbbb"]},
    "acme/old": {"1.0.0": ["abandoned"]},
    "acme/bad": {"1.0.0": ["flagged"]}
  },
  "npm": {
    "lodash": [{"url": "https://github.com/advisories/GHSA-lode-lode-lode", "range": "<4.17.21", "severity": "high"}],
    "minimist": [
      {"url": "https://github.com/advisories/GHSA-mini-mini-mini", "range": "<0.2.4", "severity": "critical"},
      {"url": "https://github.com/advisories/GHSA-mini-mini-mini", "range": ">=1.0.0 <1.2.6", "severity": "critical"},
      {"url": "https://github.com/advisories/GHSA-newr-newr-newr", "range": ">=1.0.0 <1.2.8", "severity": "high"}
    ],
    "ms": [{"url": "https://github.com/advisories/GHSA-mode-mode-mode", "range": "<2.0.0", "severity": "moderate"}],
    "odd": [{"url": "https://github.com/advisories/GHSA-oddd-oddd-oddd", "range": "1.0.0 - 2.0.0", "severity": "high"}]
  }
}
JSON
    git -C "$W" init -q -b main
}

write_fake_docker() {
    cat >"$BATS_TEST_TMPDIR/stubs/docker" <<'PY'
#!/usr/bin/env python3
import json
import os
import re
import sys

args = sys.argv[1:]
folder = args[args.index("--volume") + 1].rsplit(":/input:ro", 1)[0]
command = args[args.index("-euc") + 3:]
with open(os.environ["CALLS"], "a") as handle:
    handle.write(" ".join(command) + "\n")
with open(os.environ["DB"]) as handle:
    database = json.load(handle)
tool = command[0]
lock_name = "composer.lock" if tool == "composer" else "package-lock.json"
with open(os.path.join(folder, lock_name)) as handle:
    lock = json.load(handle)

# BREAK_TOOL=<how>:<word in the lock file>: the tool misbehaves on the side whose lock file holds the word.
how, _, word = os.environ.get("BREAK_TOOL", "::").partition(":")
if how and word in json.dumps(lock):
    if how == "crash":
        sys.exit(255)
    if how == "garbage":
        print("Fatal error: something")
        sys.exit(1)
    if how == "error":
        print(json.dumps({"error": {"code": "ENOTFOUND"}, "message": "no network"}))
        sys.exit(1)
    if how == "silent":  # an answer with no advisory and a failing status
        if tool == "composer":
            print(json.dumps({"advisories": [], "abandoned": [], "filter": [], "cooldown": []}))
        else:
            print(json.dumps({"auditReportVersion": 2, "vulnerabilities": {},
                              "metadata": {"vulnerabilities": {"high": 0, "critical": 0}}}))
        sys.exit(1)

    if how == "unknown-list":  # a kind of finding that the script does not know
        print(json.dumps({"advisories": [], "abandoned": [], "filter": [], "new-kind": {"a/b": []}}))
        sys.exit(1)
    if how == "no-filter":
        print(json.dumps({"advisories": [], "abandoned": []}))
        sys.exit(0)

if tool == "composer":
    advisories, abandoned, flagged = {}, {}, {}
    for package in lock.get("packages", []) + lock.get("packages-dev", []):
        for found in database["composer"].get(package["name"], {}).get(package["version"], []):
            if found == "abandoned":
                abandoned[package["name"]] = None
            elif found == "flagged":
                flagged[package["name"]] = [{"filter": "malware"}]
            else:
                advisories.setdefault(package["name"], []).append(
                    {"advisoryId": found, "packageName": package["name"], "cve": None, "title": "::error::x"})
    if "--format=json" in command:
        print(json.dumps({"advisories": advisories or [], "abandoned": abandoned or [],
                          "filter": flagged or [], "cooldown": []}, indent=4))
    else:
        print("Found %d advisories" % len(advisories))
    sys.exit(1 if advisories or abandoned or flagged else 0)  # composer 2.11: 1 for every kind


def number(text):
    return tuple(int(x) for x in text.split("."))


def within(version, ranges):
    if " - " in ranges:
        return True
    result = True
    for operator, bound in re.findall(r"(<=|>=|<|>)(\S+)", ranges):
        a, b = number(version), number(bound)
        result = result and {"<": a < b, "<=": a <= b, ">": a > b, ">=": a >= b}[operator]
    return result


vulnerabilities = {}
for node, entry in lock["packages"].items():
    name = node.rsplit("node_modules/", 1)[-1]
    for advisory in database["npm"].get(name, []):
        if not within(entry.get("version", "0.0.0"), advisory["range"]):
            continue
        found = vulnerabilities.setdefault(name, {"name": name, "severity": "low", "via": [], "nodes": []})
        via = dict(advisory, name=name, source=len(found["via"]))
        if via["url"] + via["range"] not in [v["url"] + v["range"] for v in found["via"]]:
            found["via"].append(via)
        if node not in found["nodes"]:
            found["nodes"].append(node)
counts = {"info": 0, "low": 0, "moderate": 0, "high": 0, "critical": 0}
order = list(counts)
for found in vulnerabilities.values():
    found["severity"] = max((v["severity"] for v in found["via"]), key=order.index)
    counts[found["severity"]] += 1
if "--json" in command:
    print(json.dumps({"auditReportVersion": 2, "vulnerabilities": vulnerabilities,
                      "metadata": {"vulnerabilities": counts}}, indent=2))
else:
    print("%d vulnerabilities" % len(vulnerabilities))
sys.exit(1 if counts["high"] + counts["critical"] else 0)
PY
    chmod +x "$BATS_TEST_TMPDIR/stubs/docker"
}

# composer_lock <directory> <name@version>... [-- <name@version> of packages-dev]...
composer_lock() {
    mkdir -p "$W/$1"
    printf '{"require": {}}\n' >"$W/$1/composer.json"
    python3 - "$W/$1/composer.lock" "${@:2}" <<'PY'
import json
import sys

lock = {"packages": [], "packages-dev": []}
key = "packages"
for item in sys.argv[2:]:
    if item == "--":
        key = "packages-dev"
        continue
    name, version = item.rsplit("@", 1)
    lock[key].append({"name": name, "version": version})
with open(sys.argv[1], "w") as handle:
    json.dump(lock, handle)
PY
}

# npm_lock <directory> <node path>@<version>[,dev]...
npm_lock() {
    mkdir -p "$W/$1"
    printf '{"name": "t"}\n' >"$W/$1/package.json"
    python3 - "$W/$1/package-lock.json" "${@:2}" <<'PY'
import json
import sys

packages = {"": {"name": "t"}}
for item in sys.argv[2:]:
    node, rest = item.rsplit("@", 1)
    version, _, flag = rest.partition(",")
    packages[node] = {"version": version}
    if flag == "dev":
        packages[node]["dev"] = True
with open(sys.argv[1], "w") as handle:
    json.dump({"lockfileVersion": 3, "packages": packages}, handle)
PY
}

commit() {
    git -C "$W" add . >/dev/null
    git -C "$W" commit -q --allow-empty -m "$1"
    git -C "$W" rev-parse HEAD
}

audit() {
    run env GITHUB_STEP_SUMMARY="$SUMMARY" bash "$W/scripts/ci/audit-dependencies.sh" "$@"
    echo "$output"
}

passes() { [ "$status" -eq 0 ]; }
fails() { [ "$status" -eq 1 ]; }
says() { [[ "$output" == *"$1"* ]]; }
silent_on() { [[ "$output" != *"$1"* ]]; }

# ---- composer ----

@test "composer: an advisory that the change adds fails and is named" {
    composer_lock . acme/http@2.0.0
    base=$(commit base)
    composer_lock . acme/http@1.0.0
    commit head
    audit --base="$base"
    fails
    says "added by this change"
    says "acme/http PKSA-aaaa"
}

@test "composer: advisories of the base that the change does not touch pass and are listed as not fixed" {
    composer_lock . acme/http@1.0.0 acme/mail@1.0.0
    base=$(commit base)
    echo text >"$W/README.md"
    commit head
    audit --base="$base"
    passes
    says "::warning::audit-dependencies: composer .: 2 advisories of the base commit are not fixed"
    says "acme/http PKSA-aaaa"
    says "acme/mail PKSA-bbbb"
    says "2 advisories of the base commit are NOT FIXED"
    silent_on "passed"
    grep -q 'Not fixed' "$SUMMARY"
    grep -q 'acme/mail PKSA-bbbb' "$SUMMARY"
}

@test "composer: a partial fix that keeps an advisory of the base passes" {
    composer_lock . acme/http@1.0.0 acme/mail@1.0.0
    base=$(commit base)
    composer_lock . acme/http@1.0.1 acme/mail@2.0.0
    commit head
    audit --base="$base"
    passes
    says "1 advisories of the base commit are NOT FIXED"
}

@test "composer: the same number of advisories with other content fails" {
    composer_lock . acme/http@1.0.0
    base=$(commit base)
    composer_lock . acme/http@3.0.0
    commit head
    audit --base="$base"
    fails
    says "acme/http PKSA-cccc"
}

@test "composer: a vulnerable development package that becomes a production one is added" {
    composer_lock . -- acme/mail@1.0.0
    base=$(commit base)
    composer_lock . acme/mail@1.0.0
    commit head
    audit --base="$base"
    fails
    says "acme/mail PKSA-bbbb"
}

@test "composer: the same advisory in another lock file is added" {
    composer_lock app acme/mail@1.0.0
    composer_lock tool acme/safe@1.0.0
    base=$(commit base)
    composer_lock tool acme/mail@1.0.0
    commit head
    audit --base="$base"
    fails
    says "composer tool: 1 advisories added by this change"
    says "composer app: 1 advisories of the base commit are not fixed"
}

@test "composer: a lock file that the base does not have counts every advisory as added" {
    echo text >"$W/README.md"
    base=$(commit base)
    composer_lock . acme/mail@1.0.0
    commit head
    audit --base="$base"
    fails
    says "acme/mail PKSA-bbbb"
}

@test "composer: a new lock file with no advisory passes" {
    echo text >"$W/README.md"
    base=$(commit base)
    composer_lock . acme/safe@1.0.0
    commit head
    audit --base="$base"
    passes
    says "1 audit(s) passed"
}

@test "composer: an abandoned package fails with --base as it does without it" {
    composer_lock . acme/old@1.0.0
    base=$(commit base)
    audit
    fails
    audit --base="$base"
    fails
    says "packages abandoned: acme/old"
    silent_on "cannot be judged"
}

@test "composer: a flagged package fails with --base also when the base has advisories and the flagged package" {
    composer_lock . acme/mail@1.0.0
    base=$(commit base)
    composer_lock . acme/mail@1.0.0 acme/bad@1.0.0
    bad=$(commit added)
    audit --base="$base"
    fails
    says "packages flagged by a composer policy: acme/bad"
    silent_on "cannot be judged"
    audit --base="$bad"
    fails
    says "packages flagged by a composer policy: acme/bad"
}

@test "composer: text of the registry cannot start a workflow command" {
    composer_lock . acme/mail@1.0.0
    base=$(commit base)
    audit --base="$base"
    passes
    silent_on "::error::x"
}

# ---- without a base ----

@test "without --base one advisory fails as before, and the tool is called as before" {
    composer_lock . acme/mail@1.0.0
    commit head
    for option in "" "--base=" "--base=0000000000000000000000000000000000000000"; do
        audit $option
        fails
        says "an advisory, or the audit could not be completed"
    done
    ! grep -q -- '--format=json' "$CALLS"
}

# ---- what cannot be judged fails ----

@test "a base commit that cannot be read fails before any audit" {
    composer_lock . acme/safe@1.0.0
    commit head
    audit --base=1111111111111111111111111111111111111111
    fails
    says "the base commit cannot be read"
    [ ! -s "$CALLS" ]
}

@test "a lock file of the base that is not a plain file fails" {
    composer_lock real acme/safe@1.0.0
    mv "$W/real/composer.lock" "$W/lock.real"
    printf '{"require": {}}\n' >"$W/composer.json"
    ln -s lock.real "$W/composer.lock"
    rm -r "${W:?}/real"
    base=$(commit base)
    rm "$W/composer.lock"
    composer_lock . acme/safe@1.0.0
    commit head
    audit --base="$base"
    fails
    says "composer.lock of the base commit cannot be read"
}

@test "a lock file of the base without its manifest fails" {
    composer_lock . acme/safe@1.0.0
    mv "$W/composer.json" "$BATS_TEST_TMPDIR/composer.json"
    base=$(commit base)
    mv "$BATS_TEST_TMPDIR/composer.json" "$W/composer.json"
    commit head
    audit --base="$base"
    fails
    says "composer.json of the base commit cannot be read"
}

@test "a tool that fails or answers in another form fails, on the base side and on the head side" {
    composer_lock . acme/mail@1.0.0 acme/marker-base@1.0.0
    base=$(commit base)
    composer_lock . acme/mail@1.0.0 acme/marker-head@1.0.0
    commit head
    audit --base="$base"
    passes
    for side in marker-base marker-head; do
        for how in crash garbage error silent unknown-list no-filter; do
            echo "== $how on $side"
            BREAK_TOOL="$how:$side" audit --base="$base"
            fails
            says "the audit output cannot be judged"
        done
    done
}

# ---- npm ----

@test "npm: a high advisory that the change adds fails and is named with its place" {
    npm_lock . node_modules/lodash@4.17.21
    base=$(commit base)
    npm_lock . node_modules/lodash@4.17.0
    commit head
    audit --base="$base"
    fails
    says "lodash GHSA-lode-lode-lode high [node_modules/lodash]"
}

@test "npm: advisories of the base pass and are listed; the copy may move inside the lock file" {
    npm_lock . node_modules/lodash@4.17.0 node_modules/a@1.0.0
    base=$(commit base)
    npm_lock . node_modules/a/node_modules/lodash@4.17.0 node_modules/a@1.0.0
    commit head
    audit --base="$base"
    passes
    says "1 advisories of the base commit are NOT FIXED"
}

@test "npm: one more copy of a vulnerable package is added" {
    npm_lock . node_modules/lodash@4.17.0 node_modules/a@1.0.0
    base=$(commit base)
    npm_lock . node_modules/lodash@4.17.0 node_modules/a@1.0.0 node_modules/a/node_modules/lodash@4.17.1
    commit head
    audit --base="$base"
    fails
}

@test "npm: one more development copy of a vulnerable package is added" {
    # No production copy on either side: only the number of installed copies can show the addition.
    npm_lock . node_modules/lodash@4.17.0,dev node_modules/a@1.0.0,dev
    base=$(commit base)
    npm_lock . node_modules/lodash@4.17.0,dev node_modules/a@1.0.0,dev node_modules/a/node_modules/lodash@4.17.1,dev
    commit head
    audit --base="$base"
    fails
    says "added by this change"
    says "lodash GHSA-lode-lode-lode high [node_modules/a/node_modules/lodash, node_modules/lodash]"
}

@test "npm: a development copy that becomes a production one is added" {
    npm_lock . node_modules/lodash@4.17.0,dev
    base=$(commit base)
    npm_lock . node_modules/lodash@4.17.0
    commit head
    audit --base="$base"
    fails
}

@test "npm: copies are counted per advisory by its range, not by the package" {
    # Two vulnerable copies on both sides. GHSA-newr only covers 1.x: one copy carries it at the base, two at the head.
    npm_lock . node_modules/minimist@0.2.0 node_modules/a/node_modules/minimist@1.2.5
    base=$(commit base)
    npm_lock . node_modules/minimist@1.2.5 node_modules/a/node_modules/minimist@1.2.5
    commit head
    audit --base="$base"
    fails
    says "added by this change"
    says "GHSA-newr-newr-newr"
}

@test "npm: two ranges of one advisory are one finding" {
    npm_lock . node_modules/minimist@0.2.0
    base=$(commit base)
    npm_lock . node_modules/minimist@1.2.5
    commit head
    audit --base="$base"
    fails
    says "1 advisories added by this change: minimist GHSA-newr-newr-newr"
    says "1 advisories of the base commit are not fixed: minimist GHSA-mini-mini-mini"
}

@test "npm: an advisory below high does not count, as before" {
    npm_lock . node_modules/ms@2.0.0
    base=$(commit base)
    npm_lock . node_modules/ms@1.0.0
    commit head
    audit --base="$base"
    passes
}

@test "npm: a range in a form that is not known fails" {
    npm_lock . node_modules/odd@1.5.0
    base=$(commit base)
    audit --base="$base"
    fails
    says "the audit output cannot be judged"
}

@test "npm: a tool that fails or answers in another form fails on either side" {
    npm_lock . node_modules/lodash@4.17.0 node_modules/marker-base@1.0.0
    base=$(commit base)
    npm_lock . node_modules/lodash@4.17.0 node_modules/marker-head@1.0.0
    commit head
    audit --base="$base"
    passes
    for side in marker-base marker-head; do
        for how in crash garbage error silent; do
            echo "== $how on $side"
            BREAK_TOOL="$how:$side" audit --base="$base"
            fails
        done
    done
}

# ---- the workflow ----

step_script() {
    python3 - "$PRODUCT/.github/workflows/security.yml" "$1" "$2" <<'PY'
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as handle:
    job = yaml.safe_load(handle)["jobs"][sys.argv[2]]
steps = [s for s in job["steps"] if sys.argv[3] in str(s.get("run", ""))]
checkout = [s for s in job["steps"] if str(s.get("uses", "")).startswith("actions/checkout@")]
assert len(steps) == 1 and checkout[0]["with"]["fetch-depth"] == 2
assert steps[0]["env"] == {"PR_HEAD": "${{ github.event.pull_request.head.sha }}"}
print(steps[0]["run"])
PY
}

@test "security.yml: a pull request gives the first parent of its merge commit as the base, other runs give none" {
    mkdir -p "$W/bin"
    echo one >"$W/f"
    commit start >/dev/null
    git -C "$W" checkout -q -b topic
    echo two >"$W/g"
    head=$(commit topic)
    git -C "$W" checkout -q main
    echo three >"$W/h"
    base=$(commit main-moved)
    git -C "$W" merge -q --no-ff -m merge topic
    for pair in dependencies:audit-dependencies.sh images:scan-images.sh; do
        step_script "${pair%%:*}" "${pair#*:}" >"$BATS_TEST_TMPDIR/step.sh"
        printf 'echo "got:$*"\n' >"$W/scripts/ci/${pair#*:}"
        run env -C "$W" PR_HEAD="$head" bash -e "$BATS_TEST_TMPDIR/step.sh"
        echo "$output"
        [ "$output" = "got:--base=$base" ]
        run env -C "$W" PR_HEAD= bash -e "$BATS_TEST_TMPDIR/step.sh"
        [ "$output" = "got:--base=" ]
        run env -C "$W" PR_HEAD="$base" bash -e "$BATS_TEST_TMPDIR/step.sh"
        [ "$status" -ne 0 ]
        says "not the merge commit of this pull request"
        silent_on "got:"
        # A checkout of the head itself (no merge commit) stops as well.
        git -C "$W" checkout -q topic
        run env -C "$W" PR_HEAD="$head" bash -e "$BATS_TEST_TMPDIR/step.sh"
        git -C "$W" checkout -q main
        [ "$status" -ne 0 ]
        silent_on "got:"
    done
}
