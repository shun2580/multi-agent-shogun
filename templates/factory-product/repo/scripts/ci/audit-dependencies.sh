#!/usr/bin/env bash
# Requires a tracked lock file for every tracked dependency manifest (test data of UNLOCKED_TEST_DATA below excepted)
# and audits the locked packages against the published advisories.
#
#   scripts/ci/audit-dependencies.sh [--list] [--base=<commit>] [--report=<file>]
#
# Without --base (a push to main, the daily run, a run by hand) one advisory fails the check. With --base (a pull
# request) the check fails only on an advisory that the base commit does not have; see "With --base" below.
#
# The ecosystems are chosen by the tracked files:
#   - composer.json  needs composer.lock beside it. "composer audit --locked" runs on copies of the two files, with
#     the "config" and "repositories" keys removed from the copy, so that no setting of the project silences an
#     advisory and the advisories come from packagist.org.
#   - package.json   needs package-lock.json beside it. "npm audit --package-lock-only --audit-level=high" runs on
#     copies of the two files, development, optional and peer dependencies included, against registry.npmjs.org.
#     No .npmrc takes part.
#   - go.mod         is audited with govulncheck by dependency-class/go-advisories.sh. Only an advisory whose code is
#     called fails the check; the others are listed.
#   - a manifest or lock file of another ecosystem fails the check: add its audit to this script first.
# Nothing is installed and no package script runs. The audits run in images referenced by tag and digest.
# HTTPS_PROXY, HTTP_PROXY and NO_PROXY are passed into the containers when they are set. The names and versions of
# the locked packages are what the audits send to the registries.
#
# There are no exceptions to an advisory: update the package. The one thing a product may set is
# DEVELOPMENT_NOT_FAILING below: lock files whose development-only packages do not fail the check.
#
# Every run that audits prints one line with every advisory of the checkout, the development packages and every
# severity included, whether it fails the check or not:
#   advisory-pairs: {"schema":1,"head":[[<lock file>,<package>,<advisory>,<severity>,<fails: true|false>],...],
#                    "refused":[<text>,...]}
# "refused" holds what could not be judged and the packages that fail for another reason than an advisory: with an
# entry there, "head" is not the whole truth. --report=<file> writes the same, and the pairs of the base commit, as
#   {"schema":1,"base":[...],"head":[...],"refused":[...]}
#
# With --base: the lock files of the base commit and of the checkout are audited in the same run, with the same tool
# and the same advisory database, and compared per lock file. A finding is a package and an advisory (the composer
# advisoryId; the advisory URL of npm, high or critical only; the id of govulncheck, called code only). It is added when the base commit does not have it in
# the lock file of the same directory, or when more installed copies of the package carry it than at the base commit,
# or more copies that are not development only. So a package moved to another lock file, a lock file that the base
# commit does not have, and a vulnerable development package that becomes a production one all count as added.
# What the base commit already has does not fail the check, and it is listed as a warning and in the job summary:
# main stays red until it is fixed. A composer package that is abandoned, or that composer flags by another of its
# dependency policies (malware for one), fails the check as it does without --base, also when the base commit has it.
# Everything that cannot be judged fails: a base commit that cannot be read, a lock or manifest file of the base
# commit that is not a plain file, an audit of either side that does not complete, output of an unknown form (a list
# in the report of composer that this script does not know included).
# An empty --base or one made only of zeros means no base commit.
#
# --list prints the checks that would run, one "<ecosystem> <directory>" per line, after the lock file checks.
#
# Needs bash, git and python3 (standard library only) on the host, and Docker to audit.
# Exit status: 0 every manifest has its lock file and no audit failed (with --base: no advisory was added); 1
# otherwise, also when an audit cannot be completed; 2 usage.
set -euo pipefail

NAME="audit-dependencies"
COMPOSER_IMAGE="composer:2@sha256:e9b7acaf51666397cca0df2e570b7e1bf01a3bb8154737244025b6e215baaa0e"
NODE_IMAGE="node:24-alpine@sha256:da569d43a16b0fb87cfd57abdbf55e8bf7175a19683ebca4328bbddb68061a4c"
NPM_REGISTRY="https://registry.npmjs.org/"
# product: directories of npm workspace members, whose packages are locked by the lock file of the workspace root,
# for example NPM_WORKSPACE_MEMBERS=(packages/a packages/b).
NPM_WORKSPACE_MEMBERS=()
# product: lock files of an application that only the tests run. A package that only their development section has
# (packages-dev of composer, "dev" of npm) does not fail the check, for example
# DEVELOPMENT_NOT_FAILING=(tests/app/composer.lock). Its advisories are still in the advisory-pairs line.
DEVELOPMENT_NOT_FAILING=()
# product: directories of test data, for example UNLOCKED_TEST_DATA=(tests). A composer.json or package.json under one
# of them that has no lock file beside it is left out: it is neither audited nor a failure. Nothing else is left out: a
# manifest with its lock file is audited as before, and go.mod and the files of other ecosystems are treated as
# everywhere else. An entry is a directory under the root ("a" or "a/b"); one with nothing to leave out fails.
UNLOCKED_TEST_DATA=()

fail() {
    echo "::error::$NAME: $1"
    echo "$NAME: $1" >&2
    exit "${2:-1}"
}

list=0
base_commit=""
report=""
for arg in "$@"; do
    case $arg in
        --list) list=1 ;;
        --base=*) base_commit=${arg#--base=} ;;
        --report=?*) report=${arg#--report=} ;;
        *) fail "unknown argument: $arg" 2 ;;
    esac
done
[ -z "$report" ] || [[ "$report" = /* ]] || report="$PWD/$report"

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$here/../.." && pwd)
cd "$ROOT"

# The line "advisory-pairs:" and the report file are written however the run ends (--list excepted). What the run
# could not judge is in "refused"; a run that stops before the last audit always has an entry there.
work=$(mktemp -d "${TMPDIR:-/tmp}/$NAME.XXXXXX") || fail "no temporary directory"
: >"$work/pairs-base"
: >"$work/pairs-head"
: >"$work/refused"
complete=0
finish() {
    if [ "$list" = 0 ]; then
        python3 -I -c '
import json
import sys

work, report, complete = sys.argv[1:4]


def lines(name):
    with open(work + "/" + name, encoding="utf-8", errors="replace") as handle:
        return [line for line in handle.read().split("\n") if line]


base, head = (sorted(json.loads(line) for line in set(lines("pairs-" + side))) for side in ("base", "head"))
refused = lines("refused")
if complete != "1" and not refused:
    refused = ["the audit did not finish"]
text = json.dumps({"schema": 1, "head": head, "refused": refused}, separators=(",", ":"))
print("\nadvisory-pairs: " + text, flush=True)
if report:
    with open(report, "w", encoding="utf-8") as handle:
        json.dump({"schema": 1, "base": base, "head": head, "refused": refused}, handle)
' "$work" "$report" "$complete" || echo "::error::$NAME: the advisory pairs cannot be written"
    fi
    rm -rf -- "${work:?}"
}
trap finish EXIT

tracked() {
    git ls-files --error-unmatch -- ":(literal)$1" >/dev/null 2>&1
}

is_workspace_member() {
    local member
    for member in "${NPM_WORKSPACE_MEMBERS[@]}"; do
        [ "$member" != "$1" ] || return 0
    done
    return 1
}

unlocked=() # per entry of UNLOCKED_TEST_DATA, the number of manifests left out
for dir in "${UNLOCKED_TEST_DATA[@]}"; do
    case "/$dir/" in
        *//* | */./* | */../*) fail "UNLOCKED_TEST_DATA: not a directory under the root: '$dir'" ;;
    esac
    unlocked+=(0)
done

# left_out <path of a manifest that has no lock file>: true, and counted, when it is test data of UNLOCKED_TEST_DATA.
left_out() {
    local index
    for index in "${!UNLOCKED_TEST_DATA[@]}"; do
        if [[ $1 == "${UNLOCKED_TEST_DATA[$index]}"/* ]]; then
            unlocked[index]=$((unlocked[index] + 1))
            return 0
        fi
    done
    return 1
}

files=()
while IFS= read -r -d '' path; do
    files+=("$path")
done < <(git ls-files -z)
[ ${#files[@]} -gt 0 ] || fail "no tracked file; run this in a checkout of the repository"

checks=()
problems=0
problem() {
    echo "::error file=$1::$NAME: $2"
    problems=$((problems + 1))
}

for path in "${files[@]}"; do
    base=${path##*/}
    prefix=${path%"$base"} # "" at the root, otherwise "<directory>/"
    dir=${prefix%/}
    dir=${dir:-.}
    case $base in
        composer.json)
            if tracked "${prefix}composer.lock"; then
                checks+=("composer $dir")
            elif ! left_out "$path"; then
                problem "$path" "composer.lock is not tracked beside this file"
            fi
            ;;
        package.json)
            if tracked "${prefix}package-lock.json"; then
                checks+=("npm $dir")
            elif ! is_workspace_member "$dir" && ! left_out "$path"; then
                problem "$path" "package-lock.json is not tracked beside this file"
            fi
            ;;
        go.mod)
            checks+=("go $dir")
            ;;
        # product: replace a line of this list by a lock file check and an audit when the product uses it.
        yarn.lock | pnpm-lock.yaml | Cargo.toml | Gemfile | pyproject.toml | Pipfile | setup.py | \
            requirements*.txt | pom.xml | build.gradle | build.gradle.kts | *.csproj | mix.exs | pubspec.yaml)
            problem "$path" "no audit is set up for this kind of file; add it to scripts/ci/$NAME.sh"
            ;;
    esac
done

[ "$problems" -eq 0 ] || fail "$problems manifest(s) cannot be audited (see above)"
for index in "${!UNLOCKED_TEST_DATA[@]}"; do
    dir=${UNLOCKED_TEST_DATA[$index]}
    [ "${unlocked[$index]}" -gt 0 ] ||
        fail "UNLOCKED_TEST_DATA: no manifest without a lock file under '$dir'; take the entry out"
    line="$NAME: not audited: ${unlocked[$index]} manifest(s) with no lock file under $dir (UNLOCKED_TEST_DATA)"
    # the output of --list is read line by line: nothing but the checks goes there
    if [ "$list" = 1 ]; then echo "$line" >&2; else echo "$line"; fi
done
if [ "$list" = 1 ]; then
    [ ${#checks[@]} -eq 0 ] || printf '%s\n' "${checks[@]}"
    exit 0
fi
# --base is judged before the first audit. An empty value or one made only of zeros (the "before" of a push that
# creates a branch) means no earlier commit: one advisory fails. Anything else has to be a commit of this clone.
if [[ "$base_commit" =~ ^0*$ ]]; then
    base_commit=""
else
    git cat-file -e "${base_commit}^{commit}" 2>/dev/null || fail "the base commit cannot be read: $base_commit"
fi
if [ ${#checks[@]} -eq 0 ]; then
    echo "$NAME: no dependency manifest is tracked; nothing to audit"
    complete=1
    exit 0
fi

# run_in <image> <directory with the two copies> <command>...
run_in() {
    local image=$1 input=$2
    shift 2
    docker run --rm --user "$(id -u):$(id -g)" --env HOME=/tmp --env COMPOSER_HOME=/tmp/composer \
        --env HTTPS_PROXY --env HTTP_PROXY --env NO_PROXY \
        --volume "$input:/input:ro" --entrypoint sh "$image" -euc '
            mkdir /tmp/audit
            cp /input/* /tmp/audit/
            cd /tmp/audit
            exec "$@"
        ' sh "$@"
}

# prepare <ecosystem> <manifest> <lock file> <empty directory>: the two copies that the audit reads.
prepare() {
    local ecosystem=$1 manifest=$2 lock=$3 input=$4
    case $ecosystem in
        composer)
            cp -- "$lock" "$input/composer.lock" || return 1
            python3 -I -c '
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    document = json.load(handle)
for key in ("config", "repositories"):
    document.pop(key, None)
with open(sys.argv[2], "w", encoding="utf-8") as handle:
    json.dump(document, handle)
' "$manifest" "$input/composer.json"
            ;;
        npm)
            cp -- "$manifest" "$input/package.json" && cp -- "$lock" "$input/package-lock.json"
            ;;
    esac
}

# audit <ecosystem> <directory with the two copies> [<option of the tool>...]
audit() {
    local ecosystem=$1 input=$2
    shift 2
    case $ecosystem in
        composer)
            run_in "$COMPOSER_IMAGE" "$input" composer audit --locked --no-interaction --no-plugins --no-scripts "$@"
            ;;
        npm)
            run_in "$NODE_IMAGE" "$input" npm audit --package-lock-only --audit-level=high \
                --include=dev --include=optional --include=peer \
                "--registry=$NPM_REGISTRY" --update-notifier=false \
                --fetch-retries=2 --fetch-retry-mintimeout=1000 --fetch-retry-maxtimeout=5000 --fetch-timeout=60000 "$@"
            ;;
    esac
}

# base_file <path> <destination>: 0 written; 1 the base commit does not have the file; 2 it cannot be read.
base_file() {
    local entry
    entry=$(git --literal-pathspecs ls-tree "$base_commit" -- "$1") || return 2
    [ -n "$entry" ] || return 1
    case $entry in
        "100644 blob "* | "100755 blob "*) ;;
        *) return 2 ;;
    esac
    git cat-file blob "$base_commit:$1" >"$2" || return 2
}

# judge <mode> <ecosystem> <directory> <path of the lock file> <development does not fail: 0|1> \
#       <head: lock output status> [<base: lock output status>]
# For go the lock and the status are not read: <output> is what go-advisories.sh wrote.
# mode "compare" (with --base): exit status 0 when no advisory is added and no package is refused.
# mode "judge" (no base, the report decides): exit status 0 when no advisory and no package fails the check.
# mode "list" (no base, the tool has decided): the pairs only, exit status 0.
judge() {
    python3 -I -c "$COMPARE" "$work" "$@"
}

# unjudged <check> <what>: the check fails, and the pairs are not the whole truth.
unjudged() {
    failed+=("$1 ($2)")
    printf '%s: %s\n' "$1" "$2" >>"$work/refused"
}

COMPARE=$(cat <<'PYTHON'
import json
import os
import re
import sys

NAME = "audit-dependencies"


class Unreadable(Exception):
    pass


def clean(value):
    # Names and ids come from lock files and registries: nothing in them may start a workflow command or a new line.
    return re.sub(r"[^A-Za-z0-9@/_.:=+-]", "?", str(value))[:200]


def need(condition, what):
    if not condition:
        raise Unreadable(what)


def load(path):
    try:
        with open(path, encoding="utf-8") as handle:
            document = json.load(handle)
    except (OSError, ValueError) as error:
        raise Unreadable("%s is not JSON (%s)" % (os.path.basename(path), type(error).__name__))
    need(isinstance(document, dict), "%s is not a JSON object" % os.path.basename(path))
    return document


def entries(value, what):
    # PHP writes an empty map as [].
    if value == []:
        return {}
    need(isinstance(value, dict), "%s is not a map" % what)
    return value


def add(findings, package, advisory, label, node, production):
    finding = findings.setdefault((package, advisory),
                                  {"label": label, "nodes": set(), "production": set(), "id": "", "severity": "unknown"})
    finding["nodes"].add(node)
    if production:
        finding["production"].add(node)


SEVERITIES = ("unknown", "info", "low", "moderate", "medium", "high", "critical")


def composer(lock_path, output_path, status):
    lock = load(lock_path)
    report = load(output_path)
    need(all(key in report for key in ("advisories", "abandoned", "filter")), "the report lacks a list")
    known = ("advisories", "abandoned", "filter", "cooldown", "unreachable-repositories")
    need(not [key for key in report if key not in known and report[key]], "the report has a list that is not known")
    need(not report.get("unreachable-repositories"), "a repository could not be reached")
    advisories = entries(report["advisories"], "advisories")
    abandoned = entries(report["abandoned"], "abandoned")
    flagged = set(entries(report["filter"], "filter")) | set(entries(report.get("cooldown", []), "cooldown"))
    # composer 2.11 ends with 1 for every kind of finding; earlier releases added 2 for an abandoned package.
    need(status in (0, 1, 2, 3), "composer audit ended with status %d" % status)
    need(bool(status) == bool(advisories or abandoned or flagged),
         "the status and the report of composer audit do not agree")
    development = set()
    production = set()
    for key, target in (("packages", production), ("packages-dev", development)):
        need(isinstance(lock.get(key, []), list), "composer.lock: %s is not a list" % key)
        for package in lock.get(key) or []:
            need(isinstance(package, dict) and isinstance(package.get("name"), str), "composer.lock: a package has no name")
            target.add(package["name"].lower())
    findings = {}
    for package, items in advisories.items():
        if isinstance(items, dict):
            items = list(items.values())
        need(isinstance(items, list) and items, "advisories of a package are not a list")
        for item in items:
            need(isinstance(item, dict), "an advisory is not a map")
            advisory = item.get("advisoryId")
            need(isinstance(advisory, str) and advisory, "an advisory has no advisoryId")
            label = advisory
            if isinstance(item.get("cve"), str) and item["cve"]:
                label += " " + item["cve"]
            name = package.lower()
            add(findings, name, advisory, label, "", name in production or name not in development)
            severity = item.get("severity")
            severity = severity if severity in SEVERITIES else "unknown"
            note(findings[(name, advisory)], advisory, severity)
    development_only = development - production
    refused = [("abandoned", sorted(abandoned)), ("flagged by a composer policy", sorted(flagged))]
    return findings, {}, refused, development_only, False


def note(finding, advisory, severity):
    finding["id"] = advisory
    if SEVERITIES.index(severity) > SEVERITIES.index(finding["severity"]):
        finding["severity"] = severity


VERSION = r"v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?"


def version_key(match, first=1):
    core = tuple(int(match.group(first + i)) for i in range(3))
    pre = match.group(first + 3)
    if pre is None:
        return core, 1, ()
    return core, 0, tuple((0, int(part), "") if part.isdigit() else (1, 0, part) for part in pre.split("."))


def satisfies(version, ranges):
    match = re.fullmatch(VERSION, version)
    need(match, "a version of the lock file cannot be read: %s" % clean(version))
    have = version_key(match)
    result = False
    for part in ranges.split("||"):
        part = part.strip()
        if part in ("", "*"):
            result = True
            continue
        comparator = r"(<=|>=|<|>|=)?\s*" + VERSION
        need(
            re.fullmatch(r"(?:(?:<=|>=|<|>|=)?\s*%s(?:\s+|$))+" % re.sub(r"\((?!\?)", "(?:", VERSION), part),
            "a version range cannot be read: %s" % clean(part),
        )
        holds = True
        for found in re.finditer(comparator, part):
            operator = found.group(1) or "="
            want = version_key(found, 2)
            holds = holds and {
                "<": have < want,
                "<=": have <= want,
                ">": have > want,
                ">=": have >= want,
                "=": have == want,
            }[operator]
        result = result or holds
    return result


def npm(lock_path, output_path, status):
    lock = load(lock_path)
    report = load(output_path)
    need("error" not in report, "npm audit reports an error")
    need(report.get("auditReportVersion") == 2, "the report of npm audit has an unknown version")
    vulnerabilities = report.get("vulnerabilities")
    counts = (report.get("metadata") or {}).get("vulnerabilities")
    need(isinstance(vulnerabilities, dict) and isinstance(counts, dict), "the report of npm audit is incomplete")
    need(all(type(counts.get(level)) is int for level in ("high", "critical")), "the report has no counts")
    packages = lock.get("packages")
    need(isinstance(packages, dict), "package-lock.json has no packages map (lockfileVersion 2 or later is needed)")
    high = counts["high"] + counts["critical"]
    need(status in (0, 1), "npm audit ended with status %d" % status)
    need(bool(status) == bool(high), "the status and the counts of npm audit do not agree")
    findings = {}
    others = {}  # below high: listed in the pairs, never a reason to fail
    incomplete = False  # an advisory below high could not be listed
    for entry in vulnerabilities.values():
        need(isinstance(entry, dict) and isinstance(entry.get("via"), list), "an entry of npm audit has no via")
        nodes = entry.get("nodes")
        need(isinstance(nodes, list), "an entry of npm audit has no nodes")
        for via in entry["via"]:
            if isinstance(via, str):
                need(via in vulnerabilities, "an entry of npm audit points to nothing")
                continue
            need(isinstance(via, dict), "a via of npm audit is not a map")
            need(via.get("severity") in ("info", "low", "moderate", "high", "critical"), "an unknown severity")
            if via["severity"] not in ("high", "critical"):
                low = via.get("url") or via.get("source")
                if not (isinstance(via.get("name"), str) and via["name"] and low):
                    incomplete = True
                    continue
                key = (via["name"], str(low))
                add(others, key[0], key[1], "", "", False)
                note(others[key], str(low).rsplit("/", 1)[-1], via["severity"])
                continue
            package = via.get("name")
            advisory = via.get("url") or via.get("source")
            need(isinstance(package, str) and package and advisory, "an advisory of npm audit has no name or id")
            need(isinstance(via.get("range"), str), "an advisory of npm audit has no range")
            label = str(advisory).rsplit("/", 1)[-1] + " " + via["severity"]
            carried = 0
            for node in nodes:
                installed = packages.get(node) if isinstance(node, str) else None
                need(isinstance(installed, dict) and isinstance(installed.get("version"), str),
                     "a node of npm audit is not in package-lock.json: %s" % clean(node))
                if satisfies(installed["version"], via["range"]):
                    add(findings, package, str(advisory), label, node, not installed.get("dev"))
                    note(findings[(package, str(advisory))], str(advisory).rsplit("/", 1)[-1], via["severity"])
                    carried += 1
            need(carried, "no installed copy is in the range of an advisory: %s" % clean(package))
    need(bool(findings) == bool(high), "the advisories and the counts of npm audit do not agree")
    return findings, others, [], set(), incomplete


def go(lock_name, output_path):
    document = load(output_path)
    rows = document.get("findings")
    need(document.get("schema") == 1 and isinstance(rows, list), "the list of go-advisories has an unknown form")
    findings = {}
    for row in rows:
        need(isinstance(row, list) and len(row) == 5 and all(isinstance(v, str) and v for v in row[:4])
             and isinstance(row[4], bool) and row[0] == lock_name, "a row of go-advisories has an unknown form")
        _, module, advisory, severity, called = row
        need(severity in SEVERITIES, "a severity of go-advisories is not known")
        add(findings, module, advisory, advisory, "", called)
        note(findings[(module, advisory)], advisory, severity)
    return findings, {}, [], set(), False


def show(finding_key, finding):
    nodes = sorted(node for node in finding["nodes"] if node)
    text = "%s %s" % (clean(finding_key[0]), " ".join(clean(word) for word in finding["label"].split()))
    if nodes:
        text += " [%s]" % ", ".join(clean(node) for node in nodes)
    return text


def pairs(work, side, lock_name, findings, others, production_only):
    merged = {}
    for found, can_fail in ((findings, True), (others, False)):
        for (package, _), finding in found.items():
            fails = can_fail and (bool(finding["production"]) or not production_only)
            row = merged.setdefault((package, finding["id"]), [lock_name, package, finding["id"], "unknown", False])
            if SEVERITIES.index(finding["severity"]) > SEVERITIES.index(row[3]):
                row[3] = finding["severity"]
            row[4] = row[4] or fails
    with open(os.path.join(work, "pairs-" + side), "a", encoding="utf-8") as handle:
        for row in merged.values():
            handle.write(json.dumps(row) + "\n")
    return list(merged.values())


def parse(ecosystem, lock_name, lock_path, output_path, status):
    if ecosystem == "go":
        return go(lock_name, output_path)
    return {"composer": composer, "npm": npm}[ecosystem](lock_path, output_path, int(status))


def note_refused(work, lines):
    with open(os.path.join(work, "refused"), "a", encoding="utf-8") as handle:
        for line in lines:
            handle.write(line + "\n")


def main(arguments):
    work, mode, ecosystem, directory, lock_name, exempt = arguments[:6]
    where = "%s %s" % (ecosystem, clean(directory))
    # Only a package of a production copy fails the check: a lock file of DEVELOPMENT_NOT_FAILING, and go, where
    # "production" stands for "the code calls it".
    production_only = exempt == "1" or ecosystem == "go"
    sides = arguments[6:]
    head, others, refused, development_only, incomplete = parse(ecosystem, lock_name, *sides[:3])
    if incomplete:
        note_refused(work, ["%s: an advisory below high has no name or id" % where])
    if exempt == "1":
        refused = [(what, [p for p in packages if p.lower() not in development_only]) for what, packages in refused]
    refused = [(what, packages) for what, packages in refused if packages]
    rows = pairs(work, "head", lock_name, head, others, production_only)
    note_refused(work, ["%s: packages %s: %s" % (where, what, ", ".join(clean(p) for p in names))
                        for what, names in refused])
    if mode == "list":
        status = int(sides[3])
        if status and not refused and not any(row[4] for row in rows):
            note_refused(work, ["%s: the audit failed without a finding" % where])
        return 0
    base = {}
    if len(sides) == 6:
        base, base_others, _, _, incomplete = parse(ecosystem, lock_name, *sides[3:])
        if incomplete:
            note_refused(work, ["%s: an advisory of the base commit below high has no name or id" % where])
        pairs(work, "base", lock_name, base, base_others, production_only)

    def failing(finding):
        return bool(finding["production"]) or not production_only

    added = []
    remaining = []
    quiet = []
    for key in sorted(head):
        finding = head[key]
        before = base.get(key)
        if not failing(finding):
            quiet.append(show(key, finding))
        elif (before is None or not failing(before)
                or (not production_only and len(finding["nodes"]) > len(before["nodes"]))
                or len(finding["production"]) > len(before["production"])):
            added.append(show(key, finding))
        else:
            remaining.append(show(key, finding))
    summary = []
    if quiet:
        reason = "not called by the code" if ecosystem == "go" else "of development packages only"
        print("%s: %s: listed, %s, does not fail the check:" % (NAME, where, reason))
        for line in quiet:
            print("  - " + line)
    if added:
        title = "added by this change" if mode == "compare" else "advisories"
        print("%s: %s: %s:" % (NAME, where, title))
        for line in added:
            print("  - " + line)
        print("::error::%s: %s: %d advisories%s: %s"
              % (NAME, where, len(added), " added by this change" if mode == "compare" else "", "; ".join(added)))
        summary += ["", "%s (%s):" % (title.capitalize(), where)] + ["- `%s`" % line for line in added]
    if remaining:
        print("%s: %s: NOT FIXED, in the base commit and still here:" % (NAME, where))
        for line in remaining:
            print("  - " + line)
        print("::warning::%s: %s: %d advisories of the base commit are not fixed: %s"
              % (NAME, where, len(remaining), "; ".join(remaining)))
        summary += ["", "**Not fixed**, already in the base commit (%s):" % where]
        summary += ["- `%s`" % line for line in remaining]
    for what, packages in refused:
        print("::error::%s: %s: packages %s: %s" % (NAME, where, what, ", ".join(clean(p) for p in packages)))
    if summary and os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as handle:
            handle.write("\n".join(["### " + NAME] + summary) + "\n")
    with open(os.path.join(work, "remaining"), "a", encoding="utf-8") as handle:
        handle.write("%d\n" % len(remaining))
    return 1 if added or refused else 0


try:
    sys.exit(main(sys.argv[1:]))
except Exception as error:  # an output of an unexpected form ends the same way as one that says so
    if not isinstance(error, Unreadable):
        error = Unreadable(type(error).__name__)
    where = "%s %s" % (sys.argv[3], clean(sys.argv[4]))
    note_refused(sys.argv[1], ["%s: the audit output cannot be judged" % where])
    if sys.argv[2] == "list":
        print("::warning::%s: %s: the advisories cannot be listed: %s" % (NAME, where, clean(str(error).replace(" ", "_"))))
        sys.exit(0)
    print("::error::%s: the audit output cannot be judged: %s" % (NAME, clean(str(error).replace(" ", "_"))))
    sys.exit(4)
PYTHON
)

# copy_tree <base|head> <empty directory>: the whole source of one side, which the analysis of go reads.
copy_tree() {
    if [ "$1" = base ]; then
        git archive --format=tar "$base_commit" | tar -xf - -C "$2"
    else
        # the tracked files of the checkout, as it is now
        git ls-files -z | tar --null --verbatim-files-from -T - -cf - | tar -xf - -C "$2"
    fi
}

# go_side <base|head> <path of go.mod> <output>
go_side() {
    local tree="$work/tree-$1"
    if [ ! -d "$tree" ]; then
        mkdir "$tree.partial" && copy_tree "$1" "$tree.partial" && mv "$tree.partial" "$tree" || return 1
    fi
    bash "$here/dependency-class/go-advisories.sh" "$tree" "$2" "$3"
}

exempt_lock() {
    local path
    for path in "${DEVELOPMENT_NOT_FAILING[@]}"; do
        [ "$path" != "$1" ] || return 0
    done
    return 1
}

failed=()
number=0
: >"$work/remaining"
for check in "${checks[@]}"; do
    ecosystem=${check%% *}
    dir=${check#* }
    number=$((number + 1))
    input="$work/$number"
    mkdir "$input"
    echo "$NAME: auditing the $ecosystem packages locked in $dir"
    case $ecosystem in
        composer) manifest=composer.json lock=composer.lock json=--format=json ;;
        npm) manifest=package.json lock=package-lock.json json=--json ;;
        go) manifest=go.mod lock=go.mod json="" ;;
    esac
    prefix=${dir#.}
    prefix=${prefix:+$dir/}
    exempt=0
    ! exempt_lock "$prefix$lock" || exempt=1
    before="$work/$number-base"
    mkdir "$before" "$before/files"

    if [ "$ecosystem" != go ] && ! prepare "$ecosystem" "$dir/$manifest" "$dir/$lock" "$input"; then
        unjudged "$check" "$manifest or $lock cannot be read"
        continue
    fi

    # The base commit first: without a lock file there, every advisory of the checkout is added.
    mode=judge
    sides=()
    if [ -n "$base_commit" ]; then
        mode=compare
        lock_read=0
        base_file "$prefix$lock" "$before/files/$lock" || lock_read=$?
        if [ "$lock_read" != 0 ] && [ "$lock_read" != 1 ]; then
            unjudged "$check" "$lock of the base commit cannot be read"
            continue
        fi
        if [ "$lock_read" = 0 ] && [ "$ecosystem" = go ]; then
            if ! go_side base "$prefix$lock" "$before/audit.json"; then
                unjudged "$check" "the base commit cannot be audited"
                continue
            fi
            sides=("$before/files/$lock" "$before/audit.json" 0)
        elif [ "$lock_read" = 0 ]; then
            mkdir "$before/input"
            if ! base_file "$prefix$manifest" "$before/files/$manifest" ||
                ! prepare "$ecosystem" "$before/files/$manifest" "$before/files/$lock" "$before/input"; then
                unjudged "$check" "$manifest of the base commit cannot be read"
                continue
            fi
            status=0
            audit "$ecosystem" "$before/input" "$json" >"$before/audit.json" || status=$?
            sides=("$before/input/$lock" "$before/audit.json" "$status")
        fi
    fi

    status=0
    if [ "$ecosystem" = go ]; then
        if ! go_side head "$prefix$lock" "$input.json"; then
            unjudged "$check" "it cannot be audited"
            continue
        fi
    elif [ -z "$base_commit" ] && [ "$exempt" = 0 ]; then
        # The exit status of the tool decides; a second run gives the list.
        audit "$ecosystem" "$input" || status=$?
        [ "$status" = 0 ] || failed+=("$check")
        listed=0
        audit "$ecosystem" "$input" "$json" >"$input.json" || listed=$?
        judge list "$ecosystem" "$dir" "$prefix$lock" 0 "$input/$lock" "$input.json" "$listed" "$status" ||
            printf '%s: the advisories cannot be listed\n' "$check" >>"$work/refused"
        continue
    else
        audit "$ecosystem" "$input" "$json" >"$input.json" || status=$?
    fi
    judge "$mode" "$ecosystem" "$dir" "$prefix$lock" "$exempt" "$input/$lock" "$input.json" "$status" "${sides[@]}" ||
        failed+=("$check")
done
complete=1

if [ ${#failed[@]} -gt 0 ]; then
    printf '%s\n' "${failed[@]}" >&2
    if [ -n "$base_commit" ]; then
        fail "${#failed[@]} audit(s) did not pass: an added advisory, an abandoned or flagged package, or the audit could not be completed (see above)"
    fi
    fail "${#failed[@]} audit(s) did not pass: an advisory, or the audit could not be completed (see above)"
fi
remaining=0
while IFS= read -r count; do
    remaining=$((remaining + count))
done <"$work/remaining"
if [ "$remaining" -gt 0 ]; then
    echo "$NAME: ${#checks[@]} audit(s): this change adds no advisory; $remaining advisories of the base commit are NOT FIXED (listed above)"
else
    echo "$NAME: ${#checks[@]} audit(s) passed"
fi
