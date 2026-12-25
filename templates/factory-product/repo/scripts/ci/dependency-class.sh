#!/usr/bin/env bash
# Says whether a dependency update can be merged without the owner, and prints that as one line of the log.
#
#   <copy of the base commit>/scripts/ci/dependency-class.sh --base=<commit> --head=<commit> [--github-output <file>]
#
# The workflow runs the copy of this script that the base commit has, in the checkout of the pull request: the script,
# the scripts it calls and the declaration .github/dependency-class.json are those beside it. The repository is the one
# of the current directory. Nothing of the head commit is run: only the text of its lock and version files is read.
#
# Steps:
#   1. check-lock-only.sh: only lock files and version text change, in patch or minor steps. If not, 2 and 3 are not run.
#   2. audit-dependencies.sh --base --report, in a copy of the base commit that has the lock and version files of the
#      head: at least one advisory is gone, none is added, and every raised package is one that had a gone advisory or
#      one that such a package requires in the lock file of the head (Go: only the former).
#   3. dependency-class/{php,go,js}.sh, once for each changed lock file: the raised packages are not part of what the
#      product ships. It is given a plain copy of the base commit and the lock and version files of the head.
#   4. One line, written after everything above has ended:
#        dependency-class: {"schema":1,"base":...,"head":...,"applies":...,"verdict":"auto|owner","reasons":[...],
#                           "packages":[...],"advisories":{"before":[...],"fixed":[...],"added":[...]}}
# Each package has the "reason" its language script gave, also when a control of that script did not hold (then
# "controls_failed" stands in "reasons" too, and the package is not class "A"); "not_judged" when no answer came.
# Whatever the called scripts print is copied to the log with "| " before every line, so that none of it can pass for
# that line or for a command of the workflow. Anything that is missing, cannot be read, fails or takes too long (30
# minutes in all) makes the verdict "owner". A line longer than 32000 bytes, or more than 100 packages, too.
#
# A pull request that changes no dependency file gets a line with "applies": false.
# --github-output appends "applies=true|false" and "verdict=auto|owner".
# DEPENDENCY_CLASS_SECONDS (at most 1800) exists for the tests of this script.
#
# Needs bash, git, tar and python3 (standard library only), and Docker for what it calls.
# Exit status: 0 the line was written (also when the verdict is "owner"); 1 it could not be written; 2 usage.
set -euo pipefail

base="" head="" output=""
while [ $# -gt 0 ]; do
    case $1 in
        --base=*) base=${1#--base=} ;;
        --head=*) head=${1#--head=} ;;
        --github-output) [ $# -ge 2 ] || { echo "dependency-class.sh: --github-output needs a file" >&2; exit 2; }; output=$2; shift ;;
        *) echo "dependency-class.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done
if [ -z "$base" ] || [ -z "$head" ]; then
    echo "usage: dependency-class.sh --base=<commit> --head=<commit> [--github-output <file>]" >&2
    exit 2
fi

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

exec python3 -I - "$here" "$base" "$head" "$output" <<'PYTHON'
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time

NAME = "dependency-class.sh"
LINE = "dependency-class"
MAX_LINE_BYTES = 32000
MAX_PACKAGES = 100
MAX_ECHO_BYTES = 200_000
MAX_ANSWER = 8 * 1024 * 1024
FILES = {
    "composer.lock": ("composer.json", "composer.lock"),
    "package-lock.json": ("package.json", "package-lock.json"),
    "go.mod": ("go.mod", "go.sum"),
}
LANGUAGE = {"composer.lock": "php.sh", "package-lock.json": "js.sh", "go.mod": "go.sh"}
DEPENDENCY_FILES = {name for names in FILES.values() for name in names}
PUBLISHED = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|\+00:00)")
CODE = re.compile(r"[a-z][a-z0-9_]{0,39}")


class Owner(Exception):
    """The verdict is "owner" for this reason (and for those in also). kept: {(node, name): the reason to write for
    that package}."""

    def __init__(self, code, also=(), kept=None):
        super().__init__(code)
        self.code = code
        self.also = list(also)
        self.kept = kept or {}


def say(text):
    print("%s: %s" % (NAME, re.sub(r"[^ -~]", "?", text)[:500]), flush=True)


def echo(path):
    """The output of a called script, marked so that no line of it is read as anything else."""
    with open(path, "rb") as handle:
        handle.seek(0, os.SEEK_END)
        size = handle.tell()
        handle.seek(max(0, size - MAX_ECHO_BYTES))
        text = handle.read(MAX_ECHO_BYTES).decode("utf-8", "replace")
    if size > MAX_ECHO_BYTES:
        print("| (%d bytes of output before these are left out)" % (size - MAX_ECHO_BYTES))
    for line in text.splitlines():
        print("| " + re.sub(r"[\x00-\x08\x0a-\x1f\x7f-\x9f\u2028\u2029]", "?", line)[:2000])
    sys.stdout.flush()


def clean_environment():
    """No file or token of the workflow is handed to a called script."""
    return {
        key: value for key, value in os.environ.items()
        if not key.startswith(("GITHUB_", "ACTIONS_", "INPUT_", "GH_"))
        and "TOKEN" not in key and "SECRET" not in key
    }


class Run:
    def __init__(self, work, seconds):
        self.work = work
        self.deadline = time.monotonic() + seconds
        self.count = 0

    def left(self):
        left = self.deadline - time.monotonic()
        if left <= 0:
            raise Owner("timeout")
        return left

    def call(self, command, cwd):
        """Runs a command within the time left, copies its output to the log and returns its exit status."""
        self.count += 1
        log = os.path.join(self.work, "log-%d" % self.count)
        left = self.left()
        with open(log, "wb") as out:
            process = subprocess.Popen(command, cwd=cwd, env=clean_environment(), stdin=subprocess.DEVNULL,
                                       stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
            try:
                status = process.wait(timeout=left)
            except subprocess.TimeoutExpired:
                status = None
            finally:
                # nothing the command left running may go on
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    pass
                process.wait()
        echo(log)
        if status is None:
            raise Owner("timeout")
        return status


def git(*args):
    done = subprocess.run(["git", *args], stdin=subprocess.DEVNULL, capture_output=True)
    if done.returncode != 0:
        raise Owner("unreadable")
    return done.stdout


def strict_json(path):
    def pairs(items):
        out = dict(items)
        if len(out) != len(items):
            raise ValueError("duplicate key")
        return out

    def constant(_):
        raise ValueError("NaN and Infinity are not allowed")

    if os.path.islink(path) or not os.path.isfile(path) or os.path.getsize(path) > MAX_ANSWER:
        raise ValueError("not a plain file of a readable size")
    with open(path, encoding="utf-8") as handle:
        return json.loads(handle.read(), object_pairs_hook=pairs, parse_constant=constant)


def plain_tree(run, commit, directory):
    """The files of a commit, with no .git."""
    os.makedirs(directory)
    archive = directory + ".tar"
    git("archive", "--format=tar", "-o", archive, commit)
    if run.call(["tar", "-xf", archive, "-C", directory], run.work) != 0:
        raise Owner("unreadable")
    os.remove(archive)


def put(commit, path, directory):
    """The file a commit has at path, written under directory. False when the commit has none."""
    entry = git("ls-tree", commit, "--", ":(literal)" + path).decode().split()
    if not entry:
        return False
    if entry[0] not in ("100644", "100755"):
        raise Owner("unreadable")
    target = os.path.join(directory, path)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    if os.path.islink(target):
        raise Owner("unreadable")
    with open(target, "wb") as handle:
        handle.write(git("cat-file", "blob", entry[2]))
    return True


def beside(lock, name):
    return lock.rsplit("/", 1)[0] + "/" + name if "/" in lock else name


# ----------------------------------------------------------------- 1. the form
def check_form(run, here, base, head):
    result = os.path.join(run.work, "form.json")
    status = run.call(["bash", os.path.join(here, "check-lock-only.sh"), "--json=" + result, base, head], os.getcwd())
    try:
        found = strict_json(result)
        ok, reasons, packages = found["ok"], found["reasons"], found["packages"]
        assert type(reasons) is list and all(CODE.fullmatch(code) for code in reasons)
        assert type(packages) is list
        for item in packages:
            assert sorted(item) == ["from", "lock", "name", "node", "to"] and all(type(v) is str for v in item.values())
            assert item["lock"].rsplit("/", 1)[-1] in FILES
        assert (status == 0 and ok is True and not reasons and packages) or (status == 1 and ok is False and reasons)
    except (OSError, ValueError, KeyError, TypeError, AssertionError, AttributeError, RecursionError):
        raise Owner("shape_failed")
    return reasons, packages


# ------------------------------------------------------------- 2. the advisories
def audit(run, base, head, changed):
    """The audit of the base commit and of its copy with the lock and version files of the head."""
    tree = os.path.join(run.work, "audit")
    top = git("rev-parse", "--show-toplevel").decode().rstrip("\n")
    if run.call(["git", "clone", "-q", "--shared", "--no-checkout", top, tree], run.work) != 0:
        raise Owner("audit_failed")
    if run.call(["git", "-C", tree, "checkout", "-q", "--detach", base], run.work) != 0:
        raise Owner("audit_failed")
    for path in changed:
        put(head, path, tree)
    report = os.path.join(run.work, "report.json")
    script = os.path.join(tree, "scripts", "ci", "audit-dependencies.sh")
    status = run.call(["bash", script, "--base=" + base, "--report=" + report], tree)
    try:
        found = strict_json(report)
        assert type(found) is dict and type(found.get("schema")) is int and found["schema"] == 1
        sides = []
        for side in ("base", "head"):
            assert type(found[side]) is list
            for row in found[side]:
                assert type(row) is list and len(row) == 5 and all(type(v) is str for v in row[:4]) and type(row[4]) is bool
            sides.append({(row[0], row[1], row[2]) for row in found[side]})
        assert type(found["refused"]) is list
    except (OSError, ValueError, KeyError, TypeError, AssertionError, RecursionError):
        raise Owner("audit_failed")
    return status, sides[0], sides[1], found["refused"]


def required_by(head, lock, fixed_names):
    """The packages (composer: names, npm: places in the lock file) that the fixed ones require at the head."""
    kind = lock.rsplit("/", 1)[-1]
    if kind == "go.mod":
        return set()
    text = git("cat-file", "blob", "%s:%s" % (head, lock)).decode("utf-8")
    document = json.loads(text)
    if kind == "composer.lock":
        requires = {
            item["name"].lower(): [name.lower() for name in item.get("require") or {}]
            for section in ("packages", "packages-dev") for item in document.get(section) or []
        }
        todo, seen = [name for name in fixed_names if name in requires], set()
        while todo:
            for name in requires[todo.pop()]:
                if name in requires and name not in seen:
                    seen.add(name)
                    todo.append(name)
        return seen
    nodes = document["packages"]

    def package(node):
        return nodes[node].get("name") or node.rsplit("node_modules/", 1)[-1]

    def resolve(node, name):
        # the nearest node_modules above the node, as Node.js looks a package up
        while True:
            candidate = (node + "/" if node else "") + "node_modules/" + name
            if candidate in nodes:
                return candidate
            if not node:
                return None
            cut = node.rfind("/node_modules/")
            node = node[:cut] if cut >= 0 else ""

    todo, seen = [node for node in nodes if node and package(node) in fixed_names], set()
    while todo:
        node = todo.pop()
        for key in ("dependencies", "optionalDependencies", "peerDependencies"):
            for name in nodes[node].get(key) or {}:
                found = resolve(node, name)
                if found is not None and found not in seen:
                    seen.add(found)
                    todo.append(found)
    return seen


def check_fix(head, packages, status, before, after, refused):
    reasons = []
    if status != 0:
        reasons.append("audit_failed")
    if refused:
        reasons.append("refused_package")
    if after - before:
        reasons.append("advisory_added")
    fixed = before - after
    if not fixed:
        reasons.append("no_advisory_fixed")
        return reasons
    try:
        for lock in sorted({item["lock"] for item in packages}):
            composer = lock.rsplit("/", 1)[-1] == "composer.lock"
            names = {name.lower() if composer else name for where, name, _ in fixed if where == lock}
            reached = required_by(head, lock, names) if names else set()
            for item in packages:
                if item["lock"] != lock:
                    continue
                name = item["name"].lower() if composer else item["name"]
                if name not in names and (name if composer else item["node"]) not in reached:
                    reasons.append("unrelated_package")
                    return reasons
    except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
        reasons.append("unreadable")
    return reasons


# ------------------------------------------------------- 3. what is shipped
def read_declaration(here):
    try:
        document = strict_json(os.path.join(here, "..", "..", ".github", "dependency-class.json"))
        assert type(document) is dict and type(document.get("schema")) is int and document["schema"] == 1
    except (OSError, ValueError, AssertionError, UnicodeDecodeError, RecursionError):
        raise Owner("not_declared")
    return document


def kept_reasons(rows, packages):
    """Why the script kept each package from class "A", for the line, when a control of it does not hold. The verdict
    is "owner" whatever stands here. An answer that does not name exactly the packages of the request gives nothing."""
    keys = {(item["node"], item["name"]) for item in packages}
    if (type(rows) is not list or len(rows) != len(packages) or not all(
            type(row) is dict and type(row.get("node")) is str and type(row.get("name")) is str for row in rows)
            or {(row["node"], row["name"]) for row in rows} != keys):
        return {}
    out = {}
    for row in rows:
        reason = row.get("reason")
        known = type(reason) is str and CODE.fullmatch(reason)
        out[(row["node"], row["name"])] = reason if known else "controls_failed"
    return out


def classify(run, here, base, head, lock, declaration, packages, number):
    """The answer of the script of the language for the raised packages of one lock file."""
    repo = os.path.join(run.work, "repo-%d" % number)
    headdir = os.path.join(run.work, "head-%d" % number)
    plain_tree(run, base, repo)
    os.makedirs(headdir)
    for name in FILES[lock.rsplit("/", 1)[-1]]:
        put(head, beside(lock, name), headdir)
    request = os.path.join(run.work, "request-%d.json" % number)
    answer = os.path.join(run.work, "answer-%d.json" % number)
    with open(request, "w", encoding="utf-8") as handle:
        json.dump({"repo": repo, "headdir": headdir, "lock": lock, "declaration": declaration,
                   "packages": [{k: item[k] for k in ("node", "name", "from", "to")} for item in packages]}, handle)
    script = os.path.join(here, "dependency-class", LANGUAGE[lock.rsplit("/", 1)[-1]])
    if not os.path.isfile(script):
        raise Owner("tool_missing")
    if run.call(["bash", script, request, answer], run.work) != 0:
        raise Owner("tool_failed")
    try:
        found = strict_json(answer)
        controls, rows = found["controls"], found["packages"]
    except (OSError, ValueError, KeyError, TypeError, UnicodeDecodeError, RecursionError):
        raise Owner("bad_answer")
    if type(controls) is not dict or not {"compare", "read"} <= set(controls) or any(v != "ok" for v in controls.values()):
        given = rows if type(rows) is list else []
        raise Owner("controls_failed", [
            row["reason"] for row in given
            if type(row) is dict and type(row.get("reason")) is str and CODE.fullmatch(row["reason"])
        ], kept_reasons(rows, packages))
    if type(rows) is not list or len(rows) != len(packages):
        raise Owner("answer_mismatch")
    by_key = {}
    for row in rows:
        if type(row) is not dict or type(row.get("node")) is not str or type(row.get("name")) is not str:
            raise Owner("bad_answer")
        by_key[(row["node"], row["name"])] = row
    if set(by_key) != {(item["node"], item["name"]) for item in packages}:
        raise Owner("answer_mismatch")
    out = {}
    for key, row in by_key.items():
        published = row.get("published")
        if (row.get("class") not in ("A", "owner") or type(row.get("reason")) is not str
                or "published" not in row or not (published is None
                or (type(published) is str and PUBLISHED.fullmatch(published)))
                or any(type(row.get(k)) is not int or row[k] < 0 for k in ("emptied", "read"))):
            raise Owner("bad_answer")
        kind, reason = row["class"], row["reason"]
        if kind == "A" and row["emptied"] < 1:
            kind, reason = "owner", "nothing_removed"
        elif kind == "A" and row["read"] != 0:
            kind, reason = "owner", "read_while_building"
        elif kind == "owner" and not CODE.fullmatch(reason):
            reason = "cannot_tell"
        out[key] = {"class": kind, "reason": reason if kind == "owner" else "", "published": published}
    return out


# ------------------------------------------------------------------- the line
def rows_of(triples):
    return [list(t) for t in sorted(triples)]


def judge(run, here, base, head, line):
    bases = git("merge-base", "--all", base, head).decode().split()
    if len(bases) != 1:
        raise Owner("unreadable")
    names = git("diff", "--name-only", "-z", "--no-renames", "--ignore-submodules=none", bases[0], head)
    changed = [p.decode("utf-8", "surrogateescape") for p in names.split(b"\0") if p]
    if not any(path.rsplit("/", 1)[-1] in DEPENDENCY_FILES for path in changed):
        line["applies"] = False
        raise Owner("not_a_dependency_update")

    reasons, packages = check_form(run, here, base, head)
    if reasons:
        line["reasons"] += reasons
        return
    line["packages"] = [
        {"lock": p["lock"], "node": p["node"], "name": p["name"], "from": p["from"], "to": p["to"],
         "class": "owner", "reason": "not_judged", "published": None}
        for p in packages
    ]
    if len(packages) > MAX_PACKAGES:
        raise Owner("too_large")

    try:
        status, before, after, refused = audit(run, base, head, changed)
        line["advisories"] = {"before": rows_of(before), "fixed": rows_of(before - after), "added": rows_of(after - before)}
        line["reasons"] += check_fix(head, packages, status, before, after, refused)
    except Owner as error:
        if error.code == "timeout":
            raise
        line["reasons"].append(error.code)

    declaration = read_declaration(here)
    for number, lock in enumerate(sorted({p["lock"] for p in packages})):
        mine = [p for p in packages if p["lock"] == lock]
        try:
            answers = classify(run, here, base, head, lock, declaration, mine, number)
        except Owner as error:
            for row in line["packages"]:
                if row["lock"] == lock:
                    row["reason"] = error.kept.get((row["node"], row["name"]), row["reason"])
            raise
        for row in line["packages"]:
            if row["lock"] == lock:
                row.update(answers[(row["node"], row["name"])])
                if row["class"] != "A":
                    line["reasons"].append(row["reason"])


def main(here, base, head, output):
    for value in (base, head):
        if not re.fullmatch(r"[0-9a-f]{40}", value):
            say("a commit is not written with 40 hex digits")
            return 1
        if subprocess.run(["git", "cat-file", "-e", value + "^{commit}"], stdin=subprocess.DEVNULL).returncode != 0:
            say("the commit %s cannot be read here" % value)
            return 1
    try:
        seconds = min(1800.0, float(os.environ.get("DEPENDENCY_CLASS_SECONDS", "1800")))
    except ValueError:
        seconds = 1800.0
    line = {"schema": 1, "base": base, "head": head, "applies": True, "verdict": "owner", "reasons": [],
            "packages": [], "advisories": {"before": [], "fixed": [], "added": []}}
    with tempfile.TemporaryDirectory(prefix="classify.", dir=os.environ.get("RUNNER_TEMP") or None,
                                     ignore_cleanup_errors=True) as work:
        try:
            judge(Run(work, seconds), here, base, head, line)
        except Owner as error:
            line["reasons"] += [error.code, *error.also]
        except Exception as error:  # whatever goes wrong, the owner decides
            say("the judgement did not finish (%s)" % type(error).__name__)
            line["reasons"].append("tool_failed")

    line["reasons"] = sorted(set(line["reasons"]))
    if not line["reasons"] and line["packages"] and all(p["class"] == "A" for p in line["packages"]):
        line["verdict"] = "auto"

    def written():
        return "%s: %s" % (LINE, json.dumps(line, separators=(",", ":"), ensure_ascii=True))

    if len(line["packages"]) > MAX_PACKAGES or len(written().encode()) > MAX_LINE_BYTES:
        line["verdict"] = "owner"
        line["reasons"] = sorted(set(line["reasons"]) | {"too_large"})
        line["packages"] = []
        line["advisories"] = {"before": [], "fixed": [], "added": []}
    sys.stderr.flush()
    print(written(), flush=True)
    if output:
        with open(output, "a", encoding="utf-8") as handle:
            handle.write("applies=%s\nverdict=%s\n" % ("true" if line["applies"] else "false", line["verdict"]))
    return 0


sys.exit(main(*sys.argv[1:5]))
PYTHON
