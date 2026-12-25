#!/usr/bin/env bats
# product_template_audit_increase.bats: the dependency audit of the product template with --base fails only on what
# the change adds (templates/factory-product/repo/scripts/ci/audit-dependencies.sh and its step in security.yml).
# docker is faked: the fake reads the lock file it is given and answers from a small advisory list in the shape of
# "composer audit --format=json" and "npm audit --json". No network, no Docker.

bats_require_minimum_version 1.5.0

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
hit = how if how and word in json.dumps(lock) else ""  # also read below, where the ordinary answer is changed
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

    if how == "plain-only" and "--format=json" not in command:
        sys.exit(2)
    if how == "unknown-list":  # a kind of finding that the script does not know
        print(json.dumps({"advisories": [], "abandoned": [], "filter": [], "new-kind": {"a/b": []}}))
        sys.exit(1)
    if how == "unreachable":
        print(json.dumps({"advisories": [], "abandoned": [], "filter": [], "unreachable-repositories": ["x"]}))
        sys.exit(0)
    if how == "unknown-quiet":  # a list that is not known, with the status of a clean audit
        print(json.dumps({"advisories": [], "abandoned": [], "filter": [], "new-kind": {"a/b": []}}))
        sys.exit(0)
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
    if hit == "stranger":  # an advisory for a name that no section of the lock file has
        advisories["acme/ghost"] = [{"advisoryId": "PKSA-gggg", "packageName": "acme/ghost", "cve": None}]
    with open(os.path.join(folder, "composer.json")) as handle:
        settings = json.load(handle)
    if "config" in settings or "repositories" in settings:  # a project can silence an advisory or name its own source
        advisories, abandoned, flagged = {}, {}, {}
    if "--format=json" in command:
        print(json.dumps({"advisories": advisories or [], "abandoned": abandoned or [],
                          "filter": flagged or [], "cooldown": []}, indent=4))
    else:
        print("Found %d advisories" % len(advisories))
    if hit == "odd-status":
        sys.exit(100)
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
version = 3 if hit == "v3" else 2
for found in vulnerabilities.values():
    if hit == "new-severity":  # a severity that the script does not know, and that npm does not count as high
        found["via"] = [dict(via, severity="blocker") for via in found["via"]]
        counts = dict.fromkeys(counts, 0)
    if hit == "noid-high":
        found["via"] = [dict(via, url="", source=0) for via in found["via"]]
    if hit == "stray-range":  # an advisory that no installed copy is in the range of
        found["via"].append(dict(found["via"][0], url="https://github.com/advisories/GHSA-stry", range="<0.0.1"))
    if hit == "dangling-via":
        found["via"].append("nowhere")
if hit == "counts-only":
    vulnerabilities = {}
if "--json" in command:
    print(json.dumps({"auditReportVersion": version, "vulnerabilities": vulnerabilities,
                      "metadata": {"vulnerabilities": counts}}, indent=2))
else:
    print("%d vulnerabilities" % len(vulnerabilities))
if hit == "odd-status":
    sys.exit(100)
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

@test "without --base one advisory fails as before; the deciding call is the same and a second one lists" {
    composer_lock . acme/mail@1.0.0
    commit head
    for option in "" "--base=" "--base=0000000000000000000000000000000000000000"; do
        audit $option
        fails
        says "an advisory, or the audit could not be completed"
    done
    [ "$(grep -cx 'composer audit --locked --no-interaction --no-plugins --no-scripts' "$CALLS")" -eq 3 ]
    [ "$(grep -cx 'composer audit --locked --no-interaction --no-plugins --no-scripts --format=json' "$CALLS")" -eq 3 ]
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

# ---- the pairs: the line in the log and --report ----

# pairs_are <python expression over d, the document of the one "advisory-pairs:" line>
pairs_are() {
    printf '%s\n' "$output" | python3 -c '
import json
import sys

found = [line for line in sys.stdin.read().split("\n") if line.startswith("advisory-pairs: ")]
assert len(found) == 1, "%d lines" % len(found)
d = json.loads(found[0][len("advisory-pairs: "):])
assert d["schema"] == 1 and sorted(d) == ["head", "refused", "schema"], d
assert eval(sys.argv[1], {"d": d}), d
' "$1"
}

# report_is <python expression over d, the document of the report file>
report_is() {
    python3 -c '
import json
import sys

with open(sys.argv[1]) as handle:
    d = json.load(handle)
assert d["schema"] == 1 and sorted(d) == ["base", "head", "refused", "schema"], d
assert eval(sys.argv[2], {"d": d}), d
' "$BATS_TEST_TMPDIR/report.json" "$1"
}

product_line() { # <name>=(<value>): the line a product writes in its copy of the script
    sed -i "s|^$1=()\$|$1=($2)|" "$W/scripts/ci/audit-dependencies.sh"
    grep -qx "$1=($2)" "$W/scripts/ci/audit-dependencies.sh"
}

@test "adv: a run with no advisory prints one line with nothing in it" {
    composer_lock . acme/safe@1.0.0
    commit head
    audit --report="$BATS_TEST_TMPDIR/report.json"
    passes
    pairs_are 'd["head"] == [] and d["refused"] == []'
    report_is 'd["base"] == [] and d["head"] == [] and d["refused"] == []'
}

@test "adv: a repository with no manifest prints the line too" {
    echo text >"$W/README.md"
    commit head
    audit
    passes
    pairs_are 'd["head"] == [] and d["refused"] == []'
}

@test "adv: --list prints no line" {
    composer_lock . acme/safe@1.0.0
    commit head
    audit --list
    passes
    [ "$output" = "composer ." ]
}

@test "adv: the report has both sides, development advisories included, and the removed pair is gone at the head" {
    composer_lock app acme/http@1.0.0 -- acme/mail@1.0.0
    base=$(commit base)
    composer_lock app acme/http@2.0.0 -- acme/mail@1.0.0
    commit head
    audit --base="$base" --report="$BATS_TEST_TMPDIR/report.json"
    passes
    report_is 'd["base"] == [["app/composer.lock", "acme/http", "PKSA-aaaa", "unknown", True], ["app/composer.lock", "acme/mail", "PKSA-bbbb", "unknown", True]]'
    report_is 'd["head"] == [["app/composer.lock", "acme/mail", "PKSA-bbbb", "unknown", True]] and d["refused"] == []'
    pairs_are 'd["head"] == [["app/composer.lock", "acme/mail", "PKSA-bbbb", "unknown", True]]'
}

@test "adv: an npm advisory below high is in the pairs, does not fail, and its removal is seen" {
    npm_lock . node_modules/ms@1.0.0,dev
    base=$(commit base)
    audit
    passes
    pairs_are 'd["head"] == [["package-lock.json", "ms", "GHSA-mode-mode-mode", "moderate", False]] and d["refused"] == []'
    npm_lock . node_modules/ms@2.0.0,dev
    commit head
    audit --base="$base" --report="$BATS_TEST_TMPDIR/report.json"
    passes
    report_is 'd["base"] == [["package-lock.json", "ms", "GHSA-mode-mode-mode", "moderate", False]] and d["head"] == []'
}

@test "adv: a high advisory of npm is marked as failing, with the last part of its address" {
    npm_lock . node_modules/lodash@4.17.0,dev
    commit head
    audit
    fails
    pairs_are 'd["head"] == [["package-lock.json", "lodash", "GHSA-lode-lode-lode", "high", True]] and d["refused"] == []'
}

@test "adv: an audit that cannot be read is in refused, and the run fails with a base" {
    composer_lock . acme/mail@1.0.0
    base=$(commit base)
    BREAK_TOOL="garbage:acme/mail" audit --base="$base"
    fails
    pairs_are 'd["refused"] != []'
}

@test "adv: without --base a list that cannot be read is in refused, and the tool still decides" {
    composer_lock . acme/safe@1.0.0 acme/marker-head@1.0.0
    commit head
    BREAK_TOOL="unknown-list:marker-head" audit --report="$BATS_TEST_TMPDIR/report.json"
    fails # the deciding call of this fake ends with 1 too
    pairs_are 'd["refused"] != [] and d["head"] == []'
    BREAK_TOOL="no-filter:marker-head" audit
    passes # the deciding call passes: the check is the same as before
    pairs_are 'd["refused"] != []'
}

@test "adv: a failed audit with an empty list is in refused" {
    composer_lock . acme/safe@1.0.0 acme/marker-head@1.0.0
    commit head
    BREAK_TOOL="plain-only:marker-head" audit # the deciding call fails, the listing call answers with nothing
    fails
    pairs_are 'd["head"] == [] and d["refused"] == ["composer .: the audit failed without a finding"]'
}

@test "adv: an abandoned package is in refused" {
    composer_lock . acme/old@1.0.0
    commit head
    audit
    fails
    pairs_are 'd["head"] == [] and d["refused"] == ["composer .: packages abandoned: acme/old"]'
}

@test "adv: a run that stops early says so in refused" {
    composer_lock . acme/safe@1.0.0
    commit head
    audit --base=1111111111111111111111111111111111111111 --report="$BATS_TEST_TMPDIR/report.json"
    fails
    pairs_are 'd["head"] == [] and d["refused"] == ["the audit did not finish"]'
    report_is 'd["refused"] == ["the audit did not finish"]'
}

@test "adv: a report path that is relative is taken from where the script was called" {
    composer_lock . acme/safe@1.0.0
    commit head
    run env -C "$BATS_TEST_TMPDIR" bash "$W/scripts/ci/audit-dependencies.sh" --report=report.json
    passes
    report_is 'd["head"] == []'
}

@test "adv: an npm advisory that stays in one of two places is still in the pairs of the head" {
    npm_lock . node_modules/lodash@4.17.0 node_modules/a@1.0.0 node_modules/a/node_modules/lodash@4.17.1
    base=$(commit base)
    npm_lock . node_modules/lodash@4.17.21 node_modules/a@1.0.0 node_modules/a/node_modules/lodash@4.17.1
    commit head
    audit --base="$base" --report="$BATS_TEST_TMPDIR/report.json"
    passes
    report_is 'd["base"] == d["head"] == [["package-lock.json", "lodash", "GHSA-lode-lode-lode", "high", True]]'
}

@test "adv: an npm advisory below high with no address or id is in refused, on either side" {
    python3 - "$DB" <<'PY'
import json
import sys

with open(sys.argv[1]) as handle:
    database = json.load(handle)
# the fake numbers the advisories of a package from 0, so this one has neither an address nor an id
database["npm"]["nameless"] = [{"url": "", "range": "<2.0.0", "severity": "low"}]
with open(sys.argv[1], "w") as handle:
    json.dump(database, handle)
PY
    npm_lock . node_modules/nameless@1.0.0
    base=$(commit base)
    audit
    passes
    pairs_are 'd["head"] == [] and d["refused"] == ["npm .: an advisory below high has no name or id"]'
    npm_lock . node_modules/nameless@2.0.0
    commit head
    audit --base="$base"
    passes
    pairs_are 'd["refused"] == ["npm .: an advisory of the base commit below high has no name or id"]'
}

# ---- DEVELOPMENT_NOT_FAILING ----

@test "composer: a development package of a named lock file does not fail, and is in the pairs" {
    composer_lock app -- acme/mail@1.0.0 acme/old@1.0.0
    commit head
    audit
    fails
    product_line DEVELOPMENT_NOT_FAILING app/composer.lock
    audit --report="$BATS_TEST_TMPDIR/report.json"
    passes
    says "of development packages only, does not fail the check"
    pairs_are 'd["head"] == [["app/composer.lock", "acme/mail", "PKSA-bbbb", "unknown", False]] and d["refused"] == []'
}

@test "composer: a production package of a named lock file still fails, without and with --base" {
    composer_lock app acme/safe@1.0.0
    base=$(commit base)
    product_line DEVELOPMENT_NOT_FAILING app/composer.lock
    composer_lock app acme/mail@1.0.0
    commit head
    audit
    fails
    pairs_are 'd["head"] == [["app/composer.lock", "acme/mail", "PKSA-bbbb", "unknown", True]]'
    audit --base="$base"
    fails
    composer_lock app acme/old@1.0.0
    commit head2
    audit
    fails
    pairs_are 'd["refused"] == ["composer app: packages abandoned: acme/old"]'
}

@test "composer: another lock file than the named one still fails on its development packages" {
    composer_lock . -- acme/mail@1.0.0
    commit head
    product_line DEVELOPMENT_NOT_FAILING app/composer.lock
    audit
    fails
}

@test "composer: with --base a new development advisory of a named lock file passes, one that becomes production fails" {
    composer_lock app acme/safe@1.0.0
    base=$(commit base)
    product_line DEVELOPMENT_NOT_FAILING app/composer.lock
    composer_lock app acme/safe@1.0.0 -- acme/mail@1.0.0
    dev=$(commit dev)
    audit --base="$base"
    passes
    composer_lock app acme/safe@1.0.0 acme/mail@1.0.0
    commit production
    audit --base="$dev"
    fails
    says "added by this change"
}

@test "npm: a development package of a named lock file does not fail, a production one does" {
    npm_lock app node_modules/lodash@4.17.0,dev
    base=$(commit base)
    product_line DEVELOPMENT_NOT_FAILING app/package-lock.json
    audit
    passes
    pairs_are 'd["head"] == [["app/package-lock.json", "lodash", "GHSA-lode-lode-lode", "high", False]]'
    audit --base="$base"
    passes
    npm_lock app node_modules/lodash@4.17.0
    commit production
    audit
    fails
    audit --base="$base"
    fails
    says "added by this change"
}

# ---- UNLOCKED_TEST_DATA ----

manifest() { # <path>: a manifest, or another tracked file, with no lock file beside it
    mkdir -p "$W/$(dirname "$1")"
    printf '{}\n' >"$W/$1"
}

@test "test data: only the manifests with no lock file under a named directory are left out, and they are counted" {
    composer_lock . acme/safe@1.0.0
    manifest tests/a/composer.json
    manifest tests/b/deep/composer.json
    manifest tests/c/package.json
    manifest spec/composer.json
    commit head
    product_line UNLOCKED_TEST_DATA "tests spec"
    audit
    passes
    says "audit-dependencies: not audited: 3 manifest(s) with no lock file under tests (UNLOCKED_TEST_DATA)"
    says "audit-dependencies: not audited: 1 manifest(s) with no lock file under spec (UNLOCKED_TEST_DATA)"
    pairs_are 'd["head"] == [] and d["refused"] == []'
    run --separate-stderr bash "$W/scripts/ci/audit-dependencies.sh" --list
    [ "$status" -eq 0 ]
    [ "$output" = "composer ." ]
    [[ "$stderr" == *"not audited: 3 manifest(s)"* ]]
}

@test "test data: a manifest with its lock file under a named directory is audited as before" {
    manifest tests/a/composer.json
    composer_lock tests/app acme/mail@1.0.0
    npm_lock tests/web node_modules/lodash@4.17.0
    commit head
    product_line UNLOCKED_TEST_DATA tests
    audit
    fails
    pairs_are 'sorted(row[:2] for row in d["head"]) == [["tests/app/composer.lock", "acme/mail"], ["tests/web/package-lock.json", "lodash"]]'
    says "not audited: 1 manifest(s)"
}

@test "test data: a manifest with no lock file outside the named directories still fails" {
    manifest tests/a/composer.json
    manifest testsuite/composer.json
    manifest app/package.json
    commit head
    product_line UNLOCKED_TEST_DATA tests
    audit
    fails
    says "file=testsuite/composer.json::audit-dependencies: composer.lock is not tracked beside this file"
    says "file=app/package.json::audit-dependencies: package-lock.json is not tracked beside this file"
    says "2 manifest(s) cannot be audited"
}

@test "test data: go.mod and the files of other ecosystems are not left out" {
    manifest tests/a/composer.json
    fake_go
    go_mod tests/go
    commit head
    product_line UNLOCKED_TEST_DATA tests
    audit --list
    passes
    says "go tests/go"
    manifest tests/ruby/Gemfile
    commit head2
    audit
    fails
    says "file=tests/ruby/Gemfile::audit-dependencies: no audit is set up for this kind of file"
}

@test "test data: an entry that is not a directory under the root, or leaves nothing out, fails" {
    composer_lock locked acme/safe@1.0.0
    manifest tests/a/composer.json
    commit head
    cp "$W/scripts/ci/audit-dependencies.sh" "$BATS_TEST_TMPDIR/script"
    for bad in '""' . .. ./tests /tests tests/ tests/../tests tests//a; do
        cp "$BATS_TEST_TMPDIR/script" "$W/scripts/ci/audit-dependencies.sh"
        product_line UNLOCKED_TEST_DATA "$bad"
        audit
        echo "== $bad: $output"
        fails
        says "UNLOCKED_TEST_DATA: not a directory under the root"
    done
    for empty in nowhere locked tests/a/composer.json; do
        cp "$BATS_TEST_TMPDIR/script" "$W/scripts/ci/audit-dependencies.sh"
        product_line UNLOCKED_TEST_DATA "tests $empty"
        audit
        echo "== $empty: $output"
        fails
        says "UNLOCKED_TEST_DATA: no manifest without a lock file under '$empty'"
        pairs_are 'd["refused"] == ["the audit did not finish"]'
    done
}

# ---- go ----

# The fake of dependency-class/go-advisories.sh: it reads <tree>/<lock> and answers one row per line
# "// vuln <module> <id> <called: true|false>". A line "// broken" ends it with 1.
fake_go() {
    mkdir -p "$W/scripts/ci/dependency-class"
    cat >"$W/scripts/ci/dependency-class/go-advisories.sh" <<'SH'
#!/usr/bin/env bash
echo "go $2" >>"$CALLS"
! grep -qx '// broken' "$1/$2" || exit 1
python3 - "$1" "$2" "$3" <<'PY'
import json
import os
import sys

tree, lock, out = sys.argv[1:]
rows = []
schema = 1
with open(os.path.join(tree, lock)) as handle:
    for line in handle:
        word = line.split()
        if word[:2] == ["//", "vuln"]:
            rows.append([lock, word[2], word[3], "unknown", word[4] == "true"])
        if word[:2] == ["//", "row"]:  # a row as it is written here, in any form
            rows.append(json.loads(line.split(None, 2)[2]))
        if word[:2] == ["//", "schema"]:
            schema = int(word[2])
with open(out, "w") as handle:
    json.dump({"schema": schema, "findings": rows}, handle)
PY
SH
}

go_mod() { # <directory> <line>...
    mkdir -p "$W/$1"
    printf '%s\n' "module example.invalid/t" "${@:2}" >"$W/$1/go.mod"
}

@test "go: go.mod is listed as a check" {
    fake_go
    go_mod tool
    commit head
    audit --list
    passes
    [ "$output" = "go tool" ]
}

@test "go: a called advisory fails, one that is not called is listed and passes" {
    fake_go
    go_mod . "// vuln example.invalid/a GO-1 false"
    commit head
    audit
    passes
    pairs_are 'd["head"] == [["go.mod", "example.invalid/a", "GO-1", "unknown", False]] and d["refused"] == []'
    go_mod . "// vuln example.invalid/a GO-1 true"
    commit head2
    audit
    fails
    pairs_are 'd["head"] == [["go.mod", "example.invalid/a", "GO-1", "unknown", True]]'
}

@test "go: with --base the two sides are audited and only what becomes called is added" {
    fake_go
    go_mod . "// vuln example.invalid/a GO-1 false" "// vuln example.invalid/b GO-2 true"
    base=$(commit base)
    go_mod . "// vuln example.invalid/a GO-1 false"
    commit head
    audit --base="$base" --report="$BATS_TEST_TMPDIR/report.json"
    passes
    report_is 'len(d["base"]) == 2 and len(d["head"]) == 1 and d["refused"] == []'
    go_mod . "// vuln example.invalid/a GO-1 true"
    commit head2
    audit --base="$base"
    fails
    says "added by this change"
}

@test "go: the head side is the tracked files as they are now, the base side the base commit" {
    fake_go
    go_mod .
    base=$(commit base)
    go_mod . "// vuln example.invalid/a GO-1 true" # not committed
    audit --base="$base" --report="$BATS_TEST_TMPDIR/report.json"
    fails
    report_is 'd["base"] == [] and len(d["head"]) == 1'
}

@test "go: an audit that cannot be completed fails and is in refused, on either side" {
    fake_go
    go_mod . "// broken"
    base=$(commit base)
    audit
    fails
    pairs_are 'd["refused"] == ["go .: it cannot be audited"]'
    go_mod .
    commit head
    audit --base="$base"
    fails
    pairs_are 'd["refused"] == ["go .: the base commit cannot be audited"]'
}

@test "go: without go-advisories.sh the check fails" {
    go_mod .
    commit head
    audit
    fails
    pairs_are 'd["refused"] != []'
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

# ---- guards that no test above needed ----

@test "go: a row for another lock file, a called that is no bool, or another schema fails" {
    fake_go
    local line
    for line in '// row ["other/go.mod", "example.invalid/a", "GO-1", "unknown", false]' \
        '// row ["go.mod", "example.invalid/a", "GO-1", "unknown", 0]' '// schema 2'; do
        go_mod . "// vuln example.invalid/b GO-2 false" "$line"
        commit head
        audit
        echo "== $line"
        fails
        says "the audit output cannot be judged"
    done
}

@test "composer: a report that cannot be taken as whole fails, also when nothing in it is added" {
    composer_lock . acme/mail@1.0.0
    base=$(commit base)
    commit head
    audit --base="$base"
    passes
    local how
    for how in unreachable unknown-quiet odd-status; do
        BREAK_TOOL="$how:acme/mail" audit --base="$base"
        echo "== $how"
        fails
        says "the audit output cannot be judged"
    done
}

@test "npm: a report that cannot be taken as whole fails, also when nothing in it is added" {
    npm_lock . node_modules/lodash@4.17.0
    base=$(commit base)
    commit head
    audit --base="$base"
    passes
    local how
    for how in v3 new-severity noid-high stray-range dangling-via counts-only odd-status; do
        BREAK_TOOL="$how:lodash" audit --base="$base"
        echo "== $how"
        fails
        says "the audit output cannot be judged"
    done
}

@test "composer: an advisory for a name that the lock file does not list counts as production" {
    composer_lock app -- acme/mail@1.0.0
    commit head
    product_line DEVELOPMENT_NOT_FAILING app/composer.lock
    audit
    passes
    BREAK_TOOL="stranger:acme/mail" audit
    fails
}

@test "composer: a lock file whose path only ends with a named one is not named" {
    composer_lock other/app -- acme/mail@1.0.0
    commit head
    product_line DEVELOPMENT_NOT_FAILING app/composer.lock
    audit
    fails
}

@test "composer: the settings and the sources that a project names do not reach the audit" {
    local setting
    for setting in '"config": {"audit": {"ignore": ["PKSA-bbbb"]}}' '"repositories": []'; do
        composer_lock . acme/mail@1.0.0
        printf '{"require": {}, %s}\n' "$setting" >"$W/composer.json"
        commit head
        audit
        echo "== $setting"
        fails
    done
}

@test "composer: a name with a new line in it cannot start a workflow command" {
    local name
    name=$(printf 'acme/x\n::stop-commands::y')
    python3 - "$DB" "$name" <<'PY'
import json
import sys

with open(sys.argv[1]) as handle:
    database = json.load(handle)
database["composer"][sys.argv[2]] = {"1.0.0": ["PKSA-eeee"]}
with open(sys.argv[1], "w") as handle:
    json.dump(database, handle)
PY
    composer_lock . acme/safe@1.0.0
    base=$(commit base)
    composer_lock . "$name@1.0.0"
    commit head
    audit --base="$base"
    fails
    says "added by this change"
    ! printf '%s\n' "$output" | grep -q '^::stop-commands' || false
}

@test "adv: two ranges of one advisory with two severities keep the failing mark" {
    python3 - "$DB" <<'PY'
import json
import sys

with open(sys.argv[1]) as handle:
    database = json.load(handle)
url = "https://github.com/advisories/GHSA-twic-twic-twic"
database["npm"]["twice"] = [{"url": url, "range": "<2.0.0", "severity": "high"},
                            {"url": url, "range": "<3.0.0", "severity": "low"}]
with open(sys.argv[1], "w") as handle:
    json.dump(database, handle)
PY
    npm_lock . node_modules/twice@1.0.0
    commit head
    audit
    fails
    pairs_are 'd["head"] == [["package-lock.json", "twice", "GHSA-twic-twic-twic", "high", True]]'
}


@test "composer: a package that both sections of the lock file list counts as production" {
    composer_lock app acme/old@1.0.0 -- acme/old@1.0.0
    commit head
    product_line DEVELOPMENT_NOT_FAILING app/composer.lock
    audit
    fails
}
