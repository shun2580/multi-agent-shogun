#!/usr/bin/env bash
# Runs the guards of this directory on made-up cases and fails when one does not answer as it should.
#
#   scripts/ci/check-guards.sh
#
# What is tried is what decides whether a pull request passes: the image scan and the dependency audit with a base
# commit (and the steps of the workflows that give it to them), the classification of a dependency update, and the gate
# of a standing approval. It is not run by a workflow of its own.
#
# Every case is a throwaway repository with the guard files of this repository as they are in the working tree (scripts,
# workflows, container and dependency definitions; the header of the output names their blob ids), a commit for the base
# and one for the change, checked out as the workflows do it. No guard is rewritten, but where a case is about a base or
# a change that has another script in its place. docker, curl, sha256sum,
# uname, the vulnerability scanner, the package registry and the GitHub API are small stand-ins with fixed answers: no
# Docker, no database of the day, and no network but a server of this script on 127.0.0.1. The guards get an
# environment of their own: no token, proxy or GITHUB_ variable of the caller reaches them.
#
# A group is one of: image scan, audit, classifier, standing gate. Every case prints "ok" or "NOT OK". A case of a
# package manager that this repository does not use is printed as "skipped" and counted (a repository with no
# composer.json, package.json or go.mod at all runs every case). "not tried" names what no case covers.
#
# The classifier can answer "auto" only where the file system records that a file was read (not with noatime): a case
# of its own says so.
#
# Needs bash, git, tar and python3 with its yaml module. Exit status: 0 every case that ran answered as listed; 1 one
# did not; 2 usage.
set -euo pipefail

if [ $# -ne 0 ]; then
    echo "usage: scripts/ci/check-guards.sh" >&2
    exit 2
fi

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/check-guards.XXXXXX")
trap 'chmod -R u+w -- "${work:?}" 2>/dev/null || true; rm -rf -- "${work:?}"' EXIT

python3 -I - "$root" "$work" <<'PYTHON'
import hashlib
import http.server
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
import urllib.parse

try:
    import yaml
except ImportError:
    print("NOT OK: check-guards: the yaml module of python3 is needed")
    sys.exit(1)

root, work = sys.argv[1:3]
A, B, C = ("sha256:" + letter * 64 for letter in "abc")
count = {"ok": 0, "NOT OK": 0, "skipped": 0}

# ------------------------------------------------------------------ stand-ins
FAKES = {
    # docker: "pull" and "build" succeed (a pull fails for a reference that holds $PULL_FAILS). A "run" answers for
    # composer audit and npm audit from the lock file it is given, installs vendor/ as composer.lock says, and answers
    # for go from go.mod. Anything else is refused.
    "docker": r'''#!/usr/bin/env python3
import json, os, shutil, sys
args = sys.argv[1:]
with open(os.environ["CALLS"], "a") as log:
    log.write("docker " + args[0] + "\n")
def record(*words):
    with open(os.environ["CALLS"], "a") as log:
        log.write(" ".join(words) + "\n")
if args[0] in ("pull", "build", "stop"):
    failing = os.environ.get("PULL_FAILS" if args[0] == "pull" else "BUILD_FAILS")
    named = args[args.index("--tag") + 1] if args[0] == "build" else args[-1]
    sys.exit(1 if failing and failing in named else 0)
volumes = [args[i + 1] for i, a in enumerate(args) if a == "--volume"]

if "-euc" in args:
    folder, command = volumes[0].rsplit(":/input:ro", 1)[0], args[args.index("-euc") + 3:]
    if command[:2] == ["npm", "audit"]:
        lock = json.load(open(os.path.join(folder, "package-lock.json")))
        found = {}
        for node, package in lock["packages"].items():
            name = node.rsplit("node_modules/", 1)[-1]
            if name.startswith("made-up-") and package.get("version") == "1.0.0":
                found[name] = {"name": name, "nodes": [node], "via": [{"name": name, "severity": "high",
                    "range": "<1.0.1", "url": "https://github.com/advisories/GHSA-made-up"}]}
        print(json.dumps({"auditReportVersion": 2, "vulnerabilities": found, "metadata": {"vulnerabilities": {
            "info": 0, "low": 0, "moderate": 0, "high": len(found), "critical": 0}}}))
        sys.exit(1 if found else 0)
    if command[:2] == ["composer", "audit"]:
        record("asked", "composer audit")
        lock = json.load(open(os.path.join(folder, "composer.lock")))
        packages = lock["packages"] + lock["packages-dev"]
        if any(p["name"] == "made-up/no-answer" for p in packages):
            print("no answer")
            sys.exit(1)
        found = {p["name"]: [{"advisoryId": "PKSA-made-up", "packageName": p["name"], "cve": None, "severity": "high"}]
                 for p in packages if p["name"].startswith("made-up/") and p["version"] == "1.0.0"}
        abandoned = {p["name"]: None for p in packages if p["name"] == "made-up/abandoned"}
        flagged = {p["name"]: [] for p in packages if p["name"] == "made-up/flagged"}
        print(json.dumps({"advisories": found or [], "abandoned": abandoned or [], "filter": flagged or [],
                          "cooldown": []}))
        sys.exit(1 if found or abandoned or flagged else 0)

if "composer" in args and "install" in args:
    tree = [v[:-len(":/app")] for v in volumes if v.endswith(":/app")][0]
    here = os.path.normpath(tree + args[args.index("--workdir") + 1][len("/app"):])
    open(os.path.join(here, "composer.json")).read()
    lock = json.load(open(os.path.join(here, "composer.lock")))
    plain = "--no-scripts" in args and "--no-plugins" in args
    record("asked", "composer install" + (" without scripts and plugins" if plain else ""))
    for section in ("packages", "packages-dev"):
        for package in lock[section]:
            record("installed", package["name"] + "@" + package["version"])
            folder = os.path.join(here, "vendor", package["name"])
            code = os.path.join(folder, "code.php")
            if package["name"].endswith("/read-by-build") and os.path.isfile(code):
                open(code).read()
            # changes what is built from the size of a file, without reading it
            if package["name"].endswith("/seen-by-size") and os.path.isfile(code):
                open(os.path.join(here, "src", "size.txt"), "w").write(str(os.path.getsize(code)))
            if section == "packages-dev" and "--no-dev" in args:
                shutil.rmtree(folder, ignore_errors=True)
            elif not os.path.isdir(folder):
                os.makedirs(folder)
                open(code, "w").write(package["name"])
    sys.exit(0)

images = [i for i, a in enumerate(args) if a.startswith("golang:")]
if images:
    command, directory = args[images[0] + 1:], args[args.index("--workdir") + 1]
    if command[:2] == ["go", "install"]:
        sys.exit(0)
    if command[:2] == ["go", "list"]:
        print(json.dumps({"ImportPath": "example.invalid/made-up/app", "Imports": [],
                          "Module": {"Path": "example.invalid/made-up/app", "Main": True}}))
        sys.exit(0)
    if command[0].endswith("/govulncheck"):
        module = open(os.path.join(directory, "go.mod")).read()
        if "made-up/no-answer" in module:
            sys.exit(1)
        print(json.dumps({"config": {"scan_level": "symbol", "protocol_version": "v1.0.0",
                                     "db": "https://vuln.go.dev"}}))
        print(json.dumps({"SBOM": {"modules": [{"path": "example.invalid/made-up/app"}]}}))
        if "example.invalid/made-up/lib v1.0.0" in module:
            print(json.dumps({"finding": {"osv": "GO-0000-0000", "trace": [
                {"module": "example.invalid/made-up/lib", "function": "F"}]}}))
        sys.exit(0)

record("asked", "something else")
print("the stand-in of docker does not know this call: %s" % args, file=sys.stderr)
sys.exit(97)
''',
    # curl: the metadata of a made-up package, or (-o) the archive of the scanner
    "curl": r'''#!/usr/bin/env bash
echo "curl ${!#}" >>"$CALLS"
if [[ ${!#} == https://repo.packagist.org/p2/* ]]; then exec cat "$FAKES/packagist/$(basename "${!#}")"; fi
while [ $# -gt 0 ]; do
    if [ "$1" = "-o" ]; then exec tar -czf "$2" -C "$FAKES/pack" grype; fi
    shift
done
exit 97
''',
    # reads what is piped to it: one that ends without reading breaks the pipe of the caller on a busy machine
    "sha256sum": "#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n",
    "uname": '#!/usr/bin/env bash\ncase ${1:-} in -m) echo x86_64 ;; *) echo Linux ;; esac\n',
    # the scanner: the findings of an image are those of $FINDINGS, "<text in the reference>=<id>" each
    "pack/grype": r'''#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
if "status" in args:
    print('{"valid": true, "built": "2000-01-01T00:00:00Z"}')
if "db" in args:
    sys.exit(0)
reference = [a for a in args if a.startswith("docker:")][0]
if os.environ.get("SCAN_FAILS") and os.environ["SCAN_FAILS"] in reference:
    sys.exit(1)
matches = [{"vulnerability": {"id": identifier, "severity": "Critical", "fix": {"state": "fixed", "versions": ["2"]}},
            "artifact": {"name": "openssl", "version": "1", "type": "deb", "locations": [{"path": "/lib/x"}]}}
           for text, identifier in (item.split("=") for item in os.environ["FINDINGS"].split()) if text in reference]
json.dump({"matches": matches, "ignoredMatches": []}, open(args[args.index("--file") + 1], "w"))
''',
}


def write(path, text, mode=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)
    if mode is not None:
        os.chmod(path, mode)


fakes = os.path.join(work, "fakes")
calls = os.path.join(work, "calls")
for name, text in FAKES.items():
    write(os.path.join(fakes, name), text, 0o755)
for folder in ("home", "tmp"):
    os.mkdir(os.path.join(work, folder))
write(calls, "")

# Only these reach a guard: nothing of the caller's environment but PATH.
environment = {
    "PATH": fakes + os.pathsep + os.environ.get("PATH", os.defpath),
    "HOME": os.path.join(work, "home"), "TMPDIR": os.path.join(work, "tmp"), "LANG": "C.UTF-8",
    "FAKES": fakes, "CALLS": calls, "FINDINGS": "",
    "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "file",
    **{"GIT_%s_%s" % (who, what): value for who in ("AUTHOR", "COMMITTER") for what, value in
       (("NAME", "ci"), ("EMAIL", "ci@example.invalid"), ("DATE", "2000-01-01T00:00:00Z"))},
}
for name in ("docker", "curl", "sha256sum", "uname"):
    if shutil.which(name, path=environment["PATH"]) != os.path.join(fakes, name):
        print("NOT OK: check-guards: the stand-in of %s is not the one that would be run; nothing was tried" % name)
        sys.exit(1)


class Setup(Exception):
    """A case could not be set up."""


def run(command, cwd, **more):
    done = subprocess.run(command, cwd=cwd, env={**environment, **more}, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    return done.returncode, done.stdout


def git(cwd, *args):
    status, out = run(["git", "-c", "core.hooksPath=/dev/null", *args], cwd)
    if status:
        raise Setup("git %s: %s" % (args[0], out.strip()[-500:]))
    return out.strip()


def step(script, cwd, **more):
    """The text of a "run:" of a workflow, run as the runner runs it."""
    return run(["bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script], cwd, **more)


def workflow(name):
    with open(os.path.join(root, ".github/workflows", name), encoding="utf-8") as handle:
        return yaml.safe_load(handle)["jobs"]


def one_step(jobs, what, wanted):
    found = [s for job in jobs.values() for s in job.get("steps", []) if wanted(s)]
    if len(found) != 1:
        raise Setup("the workflow has %d steps that %s, not one" % (len(found), what))
    return found[0]["run"]


# ------------------------------------------------------------------ the throwaway repositories
def tracked(*patterns):
    status, out = run(["git", "-c", "core.quotePath=false", "ls-files", "-z", "--", *patterns], root)
    if status:
        sys.exit("check-guards: the tracked files cannot be listed: " + out)
    return [path for path in out.split("\0") if path]


def one_repository(place, files):
    """A commit with the given tracked files of this repository, as they are in the working tree."""
    git(work, "init", "--quiet", "-b", "base", place)
    for path in files:
        target = os.path.join(place, path)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        shutil.copy2(os.path.join(root, path), target, follow_symlinks=False)
    git(place, "add", "--all", "--force")
    git(place, "commit", "--quiet", "--allow-empty", "-m", "seed")


GUARD_FILES = tracked("scripts/ci", ".github", "*Dockerfile*", "*Containerfile*", "*compose*.y*ml", "*override*.y*ml",
                      "*composer.json", "*composer.lock", "*package.json", "*package-lock.json")
seed = os.path.join(work, "seed")
numbers = iter(range(10000))


def depth_of(jobs, script):
    """The fetch-depth of the checkout of the job that runs the script (0: everything)."""
    for job in jobs.values():
        if any(script in s.get("run", "") for s in job.get("steps", [])):
            found = [s for s in job["steps"] if str(s.get("uses", "")).startswith("actions/checkout@")]
            return int(found[0].get("with", {}).get("fetch-depth", 1))
    raise Setup("no job of the workflow runs %s" % script)


def checkout(base, head, depth=2):
    """The merge commit of a change, as actions/checkout leaves it, and the two commits. base and head are
    {path: text, or None to remove the file}, on the files of this repository."""
    place = os.path.join(work, "case-%d" % next(numbers))
    origin = place + "-origin"
    git(work, "clone", "--quiet", "--no-tags", seed, origin)
    for branch, files in (("base", base), ("change", head)):
        if branch == "change":
            git(origin, "checkout", "--quiet", "-b", branch)
        for path, text in files.items():
            if text is None:
                os.remove(os.path.join(origin, path))
            else:
                write(os.path.join(origin, path), text)
        git(origin, "add", "--all", "--force")
        git(origin, "commit", "--quiet", "--allow-empty", "-m", branch)
    commits = git(origin, "rev-parse", "base"), git(origin, "rev-parse", "change")
    git(origin, "checkout", "--quiet", "base")
    git(origin, "merge", "--quiet", "--no-ff", "-m", "merge", "change")
    git(work, "clone", "--quiet", "--no-tags", *(["--depth", str(depth)] if depth else []), "--branch", "base",
        "file://" + origin, place)
    return (place,) + commits


# ------------------------------------------------------------------ the cases
MANIFESTS = {"Composer": ("composer.json", "composer.lock"), "npm": ("package.json", "package-lock.json"),
             "Go": ("go.mod",)}
used = {manager for manager, names in MANIFESTS.items()
        if any(path.rsplit("/", 1)[-1] in names for path in tracked())}
current = {"group": "", "ok": 0, "NOT OK": 0, "skipped": 0}


def tally(word):
    count[word] += 1
    current[word] += 1


def skip(name, why):
    tally("skipped")
    print("skipped: %s: %s (%s)" % (current["group"], name, why), flush=True)


def case(name, attempt, status, *texts, needs=None, stand_in=None):
    """attempt() returns (exit status, output). The case is ok when the status and every text are as listed, and
    when the stand-in it has to go through was called."""
    if needs is not None and used and needs not in used:
        skip(name, "this product has no %s" % needs)
        return
    with open(calls, "w"):
        pass
    try:
        got, out = attempt()
        problems = []
    except (Setup, OSError, KeyError, ValueError, IndexError, TypeError, yaml.YAMLError) as error:
        got, out, problems = None, "", ["the case cannot be set up: %s: %s" % (type(error).__name__, error)]
    if not problems:
        if got != status:
            problems.append("exit %s, wanted %s" % (got, status))
        problems += ["the output lacks %r" % text for text in texts if text not in out]
        with open(calls) as handle:
            called = {line.split()[0] for line in handle if line.strip()}
        if stand_in is not None and stand_in not in called:
            problems.append("the stand-in of %s was not called" % stand_in)
    word = "NOT OK" if problems else "ok"
    tally(word)
    print("%s: %s: %s" % (word, current["group"], name), flush=True)
    if problems:
        print("  " + "; ".join(problems))
        lines = out.splitlines()
        reasons = [line for line in lines[:-15] if "leaves no record" in line or "cannot" in line][-5:]
        for line in reasons + lines[-15:]:
            print("  | " + line[:600])
        sys.stdout.flush()


# ------------------------------------------------------- the image scan: only what a change adds fails a pull request
def compose(*references):
    return "services:\n" + "".join("  s%d:\n    image: %s\n" % pair for pair in enumerate(references))


def image_scan():
    old, new = "registry.example/madeup-one:1@" + A, "registry.example/madeup-one:1@" + B
    other = "registry.example/madeup-two:1@" + C
    both = "madeup-one:1=CVE-1"
    scan = ["bash", "scripts/ci/scan-images.sh"]
    kept = {}

    def changed(head, depth=2):
        if (head, depth) not in kept:
            kept[head, depth] = checkout({"made-up/compose.yaml": compose(old)},
                                         {"made-up/compose.yaml": compose(*head)}, depth=depth)
        return kept[head, depth]

    def scanned(head, findings, with_base=True, **more):
        def attempt():
            place, base, _ = changed(head)
            base = base if with_base is True else with_base
            return run(scan + (["--base=" + base] if base else []), place, FINDINGS=findings, **more)
        return attempt

    case("a finding that the base has too passes and is listed", scanned((new,), both), 0,
         "0 added by this change, 1 already in the base", stand_in="docker")
    case("the same finding fails without a base", scanned((new,), both, with_base=False), 1,
         "vulnerabilities of severity Critical with a published fix: 1", stand_in="docker")
    case("a finding that only the change has fails", scanned((new,), both + " %s=CVE-2" % B), 1,
         "added since the base commit: CVE-2", stand_in="docker")
    case("a finding of a new image fails, that of the unchanged one is listed",
         scanned((old, other), both + " madeup-two:1=CVE-1"), 1, "1 added by this change, 1 already in the base",
         stand_in="docker")
    case("a base that is not in the checkout fails", scanned((new,), both, with_base="1" * 40), 2,
         "the base commit cannot be read")
    case("an image of the base that cannot be pulled fails", scanned((new,), both, PULL_FAILS=A), 2,
         "the image of the base commit could not be pulled", stand_in="docker")

    name = "a finding of an image built here from unchanged files passes and is listed"
    with open(os.path.join(root, "scripts/ci/scan-images.sh"), encoding="utf-8") as handle:
        builds = re.search(r"(?ms)^BUILDS=\((.*?)\)[ \t]*$", handle.read())
    entries = re.findall(r'"([^" ]+) ([^" ]+) ([^" ]+)', builds.group(1)) if builds else []
    rebuilt = "an image built again from changed files passes on a finding that the base image has too"
    unbuilt = "an image of the base that cannot be built fails"
    added = "a finding of an image built here fails when a file is added to what it is built from"
    if entries:
        tag, context, dockerfile = entries[0]
        built = "ci-scan:%s=CVE-3 ci-scan-base:%s=CVE-3" % (tag, tag)
        case(name, scanned((old,), built), 0, "0 added by this change, 1 already in the base", stand_in="docker")

        def touched(**more):
            def attempt():
                with open(os.path.join(root, dockerfile), encoding="utf-8") as handle:
                    text = handle.read()
                place, base, _ = checkout({"made-up/compose.yaml": compose(old)}, {dockerfile: text + "# changed\n"})
                return run(scan + ["--base=" + base], place, FINDINGS=built, **more)
            return attempt

        case(rebuilt, touched(), 0, "base: building the image built:%s" % tag, "0 added by this change",
             stand_in="docker")
        case(unbuilt, touched(BUILD_FAILS="ci-scan-base:"), 2, "the image of the base commit could not be built",
             stand_in="docker")

        def context_file():
            path = os.path.normpath(os.path.join(context, "made-up-added.txt"))
            place, base, _ = checkout({"made-up/compose.yaml": compose(old)}, {path: "added\n"})
            return run(scan + ["--base=" + base], place, FINDINGS="ci-scan:%s=CVE-3" % tag)

        case(added, context_file, 1, "added since the base commit: CVE-3", stand_in="docker")
    else:
        for each in (name, rebuilt, unbuilt, added):
            skip(each, "BUILDS is empty: this product builds no image")

    case("an image that cannot be scanned fails", scanned((old, other), "", SCAN_FAILS="madeup-two"), 2,
         "the image could not be scanned", stand_in="docker")
    case("an image of the change that cannot be pulled fails", scanned((new,), "", PULL_FAILS=B), 2,
         "the image could not be pulled", stand_in="docker")

    def unlisted():
        place, base, _ = checkout({"made-up/compose.yaml": compose(old)}, {"made-up/Dockerfile": "FROM %s\n" % old})
        return run(scan + ["--base=" + base], place)

    case("a Dockerfile that BUILDS does not name fails", unlisted, 2, "Dockerfile(s) would not be scanned")

    def job(change, head_sha, findings=both):
        def attempt():
            jobs = workflow("security.yml")
            script = one_step(jobs, "run scripts/ci/scan-images.sh",
                              lambda s: "scripts/ci/scan-images.sh" in s.get("run", ""))
            place, _, head = changed(change, depth_of(jobs, "scripts/ci/scan-images.sh"))
            return step(script, place, PR_HEAD={"head": head, "": "", "other": "2" * 40}[head_sha], FINDINGS=findings)
        return attempt

    case("the workflow gives the base on a pull request", job((new,), "head"), 0,
         "0 added by this change, 1 already in the base", stand_in="docker")
    case("the workflow fails a pull request that adds a finding",
         job((old, other), "head", findings="madeup-two:1=CVE-4"), 1, "added since the base commit: CVE-4",
         stand_in="docker")
    case("the workflow gives no base on a push or a daily run", job((new,), ""), 1,
         "vulnerabilities of severity Critical with a published fix: 1", stand_in="docker")
    case("the workflow stops on a checkout that is not this pull request", job((new,), "other"), 1,
         "the checkout is not the merge commit of this pull request")


# ------------------------------------------------------- the audit and the made-up projects
def package(name, version):
    return {"name": "made-up/" + name, "version": version, "type": "library",
            "source": {"type": "git", "url": "https://example.invalid/" + name, "reference": name + version},
            "dist": {"type": "zip", "url": "https://example.invalid/%s.zip" % name, "reference": name + version}}


def lock(lib="1.0.0", tool="1.0.0", tool_name="tool"):
    return json.dumps({"content-hash": "x", "packages": [package("lib", lib)],
                       "packages-dev": [package(tool_name, tool)]}, indent=1) + "\n"


def project(composer_lock):
    """A Composer project of one package that ships (lib) and one that does not, with its declaration."""
    return {"made-up/composer.json": '{"name": "made-up/app"}\n', "made-up/composer.lock": composer_lock,
            "made-up/src/app.php": "<?php\n",
            ".github/dependency-class.json": json.dumps({"schema": 1, "products": {"composer": {
                "image": "composer:2@" + A, "files": ["made-up/src", "made-up/vendor"], "exclude": []}},
                "locks": [{"lock": "made-up/composer.lock", "ships": "prod"}]}) + "\n"}


def npm_project(version):
    manifest = {"name": "made-up-app", "version": "1.0.0", "dependencies": {"made-up-lib": "^1.0.0"}}
    return {"made-up-npm/package.json": json.dumps(manifest) + "\n",
            "made-up-npm/package-lock.json": json.dumps({"name": "made-up-app", "lockfileVersion": 3, "packages": {
                "": manifest, "node_modules/made-up-lib": {"version": version}}}, indent=1) + "\n"}


def go_project(requirement):
    return {"made-up-go/go.mod": "module example.invalid/made-up/app\n\ngo 1.25\n\nrequire %s\n" % requirement,
            "made-up-go/main.go": "package main\n\nfunc main() {}\n"}


def audit():
    command = ["bash", "scripts/ci/audit-dependencies.sh"]

    def audited(base_files, head_files, with_base=True):
        def attempt():
            place, base, _ = checkout(base_files, head_files)
            base = base if with_base is True else with_base
            return run(command + (["--base=" + base] if base else []), place)
        return attempt

    other = {"made-up/other.txt": "x\n"}
    vulnerable, fixed = project(lock()), project(lock("1.0.1", "1.0.1"))
    case("Composer: advisories that the base has too pass and are listed", audited(vulnerable, other), 0, "NOT FIXED",
         needs="Composer", stand_in="docker")
    case("Composer: the same advisories fail without a base", audited(vulnerable, other, with_base=False), 1,
         "audit(s) did not pass: an advisory", needs="Composer", stand_in="docker")
    case("Composer: an advisory that the change adds fails and is named",
         audited(project(lock("1.0.1", "1.0.1")), {"made-up/composer.lock": lock("1.0.0", "1.0.1")}), 1,
         "added by this change: made-up/lib PKSA-made-up", needs="Composer", stand_in="docker")
    case("Composer: a tree without an advisory passes without a base", audited(fixed, other, with_base=False), 0,
         "audit(s) passed", needs="Composer", stand_in="docker")
    case("Composer: a base that is not in the checkout fails", audited(fixed, other, with_base="1" * 40), 1,
         "the base commit cannot be read", needs="Composer")
    case("Composer: an audit of the base that gives no answer fails",
         audited(project(lock(tool_name="no-answer")), {"made-up/composer.lock": lock("1.0.1", "1.0.1")}), 1,
         "the audit output cannot be judged", needs="Composer", stand_in="docker")
    case("Composer: an advisory that the change adds to a package that does not ship fails as well",
         audited(fixed, {"made-up/composer.lock": lock("1.0.1", "1.0.0")}), 1,
         "added by this change: made-up/tool PKSA-made-up", needs="Composer", stand_in="docker")
    case("Composer: an abandoned package fails",
         audited(fixed, {"made-up/composer.lock": lock("1.0.1", "1.0.1", tool_name="abandoned")}), 1,
         "packages abandoned: made-up/abandoned", needs="Composer", stand_in="docker")
    case("Composer: a package that a composer policy flags fails",
         audited(fixed, {"made-up/composer.lock": lock("1.0.1", "1.0.1", tool_name="flagged")}), 1,
         "packages flagged by a composer policy: made-up/flagged", needs="Composer", stand_in="docker")

    # The lock files of DEVELOPMENT_NOT_FAILING are named by the product: the case is made at the first such path.
    with open(os.path.join(root, "scripts/ci/audit-dependencies.sh"), encoding="utf-8") as handle:
        listed = re.search(r"(?ms)^DEVELOPMENT_NOT_FAILING=\((.*?)\)[ \t]*$", handle.read())
    marked = [path for path in (shlex.split(listed.group(1), comments=True) if listed else [])
              if path.rsplit("/", 1)[-1] in ("composer.lock", "package-lock.json")]
    name = "an advisory of a package that ships fails without a base in a lock file of DEVELOPMENT_NOT_FAILING"
    if marked:
        folder, lock_name = os.path.split(marked[0])
        if lock_name == "composer.lock":
            manager, found = "Composer", "made-up/lib PKSA-made-up"
            made = {"composer.json": '{"name": "made-up/app"}\n', "composer.lock": lock("1.0.0", "1.0.1")}
        else:
            manager, found = "npm", "made-up-lib GHSA-made-up high"
            made = {path.rsplit("/", 1)[-1]: text for path, text in npm_project("1.0.0").items()}
        files = {os.path.join(folder, path): text for path, text in made.items()}
        case(name, audited(files, other, with_base=False), 1, found, needs=manager, stand_in="docker")
    else:
        skip(name, "DEVELOPMENT_NOT_FAILING names no Composer or npm lock file")
    case("npm: advisories that the base has too pass and are listed", audited(npm_project("1.0.0"), other), 0,
         "NOT FIXED", needs="npm", stand_in="docker")
    case("npm: a high advisory that the change adds fails and is named",
         audited(npm_project("1.0.1"), npm_project("1.0.0")), 1, "added by this change: made-up-lib GHSA-made-up high",
         needs="npm", stand_in="docker")
    case("npm: an advisory fails without a base", audited(npm_project("1.0.0"), other, with_base=False), 1,
         "audit(s) did not pass: an advisory", needs="npm", stand_in="docker")
    lib = "example.invalid/made-up/lib "
    case("Go: an advisory that the base has too passes and is listed",
         audited(go_project(lib + "v1.0.0"), other), 0, "NOT FIXED", needs="Go", stand_in="docker")
    case("Go: a called advisory that the change adds fails and is named",
         audited(go_project(lib + "v1.0.1"), go_project(lib + "v1.0.0")), 1,
         "added by this change: example.invalid/made-up/lib GO-0000-0000", needs="Go", stand_in="docker")
    case("Go: a base that cannot be audited fails",
         audited(go_project("example.invalid/made-up/no-answer v1.0.0"), go_project(lib + "v1.0.1")), 1,
         "the base commit cannot be audited", needs="Go", stand_in="docker")
    case("Go: a change that cannot be audited fails",
         audited(go_project(lib + "v1.0.1"), go_project("example.invalid/made-up/no-answer v1.0.0")), 1,
         "it cannot be audited", needs="Go", stand_in="docker")

    def job(base_files, head_files, head_sha):
        def attempt():
            jobs = workflow("security.yml")
            script = one_step(jobs, "run scripts/ci/audit-dependencies.sh",
                              lambda s: "scripts/ci/audit-dependencies.sh" in s.get("run", ""))
            place, _, head = checkout(base_files, head_files,
                                      depth=depth_of(jobs, "scripts/ci/audit-dependencies.sh"))
            return step(script, place, PR_HEAD={"head": head, "": "", "other": "2" * 40}[head_sha])
        return attempt

    # whichever of the three the product uses
    first = next((m for m in ("Composer", "npm", "Go") if not used or m in used), "Composer")
    bad = {"Composer": vulnerable, "npm": npm_project("1.0.0"), "Go": go_project(lib + "v1.0.0")}[first]
    good = {"Composer": fixed, "npm": npm_project("1.0.1"), "Go": go_project(lib + "v1.0.1")}[first]
    case("the workflow gives the base on a pull request", job(bad, other, "head"), 0, "NOT FIXED", stand_in="docker")
    case("the workflow fails a pull request that adds an advisory", job(good, bad, "head"), 1,
         "added by this change: ", stand_in="docker")
    case("the workflow gives no base on a push or a daily run", job(bad, other, ""), 1,
         "audit(s) did not pass: an advisory", stand_in="docker")
    case("the workflow stops on a checkout that is not this pull request", job(bad, other, "other"), 1,
         "the checkout is not the merge commit of this pull request")


# ------------------------------------------------------- the classification of a dependency update
def classifier():
    for name, versions in (("lib", ("1.0.0", "1.0.1", "1.0.2")), ("tool", ("1.0.0", "1.0.1", "2.0.0")),
                           ("read-by-build", ("1.0.0", "1.0.1")), ("seen-by-size", ("1.0.0", "1.0.1")),
                           ("helper", ("1.0.1", "1.0.2"))):
        write(os.path.join(fakes, "packagist", name + ".json"), json.dumps({"packages": {"made-up/" + name: [
            {**package(name, version), "time": "2000-01-01T00:00:00+00:00"} for version in versions]}}))

    def classified(base_files, head_files, pull_request=True):
        """The step "classify" of ci.yml. The output ends with what its one line says."""
        def attempt():
            script = one_step(workflow("ci.yml"), "have the id classify", lambda s: s.get("id") == "classify")
            place, _, head = checkout(base_files, head_files, depth=None)
            runner = place + "-runner"
            os.mkdir(runner)
            output = os.path.join(runner, "output")
            write(output, "")
            status, out = step(script, place, HEAD_SHA=head if pull_request else "", RUNNER_TEMP=runner,
                               GITHUB_OUTPUT=output)
            lines = [line for line in out.split("\n") if line.startswith("dependency-class: ")]
            answer = json.loads(lines[0].split(": ", 1)[1]) if len(lines) == 1 else {}
            with open(output) as handle:
                written = " ".join(handle.read().split())
            said = "applies=%s verdict=%s reasons=%s packages=%s" % (
                answer.get("applies"), answer.get("verdict"), ",".join(answer.get("reasons", [])),
                " ".join("%s:%s:%s" % (p["name"], p["class"], p["reason"]) for p in answer.get("packages", [])))
            with open(calls) as handle:
                record = [line.split(" ", 1) for line in handle.read().splitlines()]
            for title, word in (("installed", "installed"), ("docker was asked for", "asked"), ("fetched", "curl")):
                seen = sorted({line[1] for line in record if line[0] == word and len(line) == 2})
                said += "\n%s: %s;" % (title, ", ".join(seen))
            return status, "%s\n%s\noutputs: %s" % (out, said, written)
        return attempt

    def reading():
        path = os.path.join(environment["TMPDIR"], "read-record")
        write(path, "x")
        os.utime(path, ns=(0, os.stat(path).st_mtime_ns))
        with open(path, "rb") as handle:
            handle.read()
        if os.stat(path).st_atime_ns > 0:
            return 0, ""
        return 1, ("reading a file leaves no record on the file system of TMPDIR (mounted noatime?): the classifier "
                   "can never answer auto here")

    case("reading a file leaves a record here, without which no update is auto", reading, 0, needs="Composer")
    case("a fix of a package that does not ship is auto",
         classified(project(lock()), {"made-up/composer.lock": lock(tool="1.0.1")}), 0,
         "verdict=auto reasons= packages=made-up/tool:A:", "outputs: applies=true verdict=auto",
         needs="Composer", stand_in="docker")
    # the other raised package does not ship, so the one that does is the only reason
    case("a fix of a package that ships is for the owner",
         classified(project(lock()), {"made-up/composer.lock": lock("1.0.1", "1.0.1")}), 0,
         "verdict=owner reasons=shipped packages=made-up/lib:owner:shipped made-up/tool:A:",
         "outputs: applies=true verdict=owner", needs="Composer", stand_in="docker")
    case("only the packages of the base lock are installed, and nothing of a new version is fetched or run",
         classified(project(lock()), {"made-up/composer.lock": lock(tool="1.0.1")}), 0,
         "\ninstalled: made-up/lib@1.0.0, made-up/tool@1.0.0;",
         "\ndocker was asked for: composer audit, composer install without scripts and plugins;",
         "\nfetched: https://repo.packagist.org/p2/made-up/tool.json;", needs="Composer", stand_in="docker")
    case("a fix of a package that the build reads is for the owner",
         classified(project(lock(tool_name="read-by-build")),
                    {"made-up/composer.lock": lock(tool="1.0.1", tool_name="read-by-build")}), 0,
         "verdict=owner", "made-up/read-by-build:owner:read_while_building", needs="Composer", stand_in="docker")
    case("an update that fixes no advisory is for the owner",
         classified(project(lock("1.0.1", "1.0.1")), {"made-up/composer.lock": lock("1.0.2", "1.0.1")}), 0,
         "verdict=owner", "no_advisory_fixed", needs="Composer", stand_in="docker")
    case("a package that the registry cannot say anything about is for the owner",
         classified(project(lock(tool_name="unlisted")),
                    {"made-up/composer.lock": lock(tool="1.0.1", tool_name="unlisted")}), 0,
         "verdict=owner", "made-up/unlisted:owner:cannot_tell", needs="Composer", stand_in="curl")
    undeclared = {"made-up-other/composer.json": '{"name": "made-up/other"}\n', "made-up-other/composer.lock": lock()}
    case("an update of a lock that the declaration does not name is for the owner",
         classified({**project(lock()), **undeclared}, {"made-up-other/composer.lock": lock(tool="1.0.1")}), 0,
         "verdict=owner", "made-up/tool:owner:not_declared", needs="Composer", stand_in="docker")
    case("a change of no dependency file does not apply",
         classified({}, {"made-up/other.txt": "x\n"}), 0, "applies=False verdict=owner reasons=not_a_dependency_update",
         "outputs: applies=false verdict=owner")
    case("a base branch without the classifier leaves the update to the owner",
         classified({"scripts/ci/dependency-class.sh": None}, {"made-up/other.txt": "x\n"}), 0,
         "verdict=owner reasons=no_script_at_base", "outputs: applies=true verdict=owner no_script=true")
    case("a push has no update to classify", classified({}, {"made-up/other.txt": "x\n"}, pull_request=False), 0,
         "no dependency update to classify")

    def two(tool, helper):
        """A project whose lock has two packages that do not ship."""
        return project(json.dumps({"content-hash": "x", "packages": [package("lib", "1.0.1")],
                                   "packages-dev": [package("tool", tool), package("helper", helper)]},
                                  indent=1) + "\n")

    def altered(change):
        """The head lock of the fix of the package that does not ship, with its entry changed by change(entry)."""
        document = json.loads(lock(tool="1.0.1"))
        change(document["packages-dev"][0])
        return {"made-up/composer.lock": json.dumps(document, indent=1) + "\n"}

    fix = {"made-up/composer.lock": lock(tool="1.0.1")}
    case("a fix that also raises a package without an advisory is for the owner",
         classified(two("1.0.0", "1.0.1"), {"made-up/composer.lock": two("1.0.1", "1.0.2")["made-up/composer.lock"]}),
         0, "verdict=owner reasons=unrelated_package", needs="Composer", stand_in="docker")
    case("a fix that raises the major version is for the owner",
         classified(project(lock("1.0.1", "1.0.0")), {"made-up/composer.lock": lock("1.0.1", "2.0.0")}), 0,
         "verdict=owner reasons=not_patch_or_minor", needs="Composer")
    case("a fix that comes with a change of another file is for the owner",
         classified(project(lock()), {**fix, "made-up/src/app.php": "<?php echo 'changed';\n"}), 0,
         "verdict=owner reasons=other_file", needs="Composer")
    case("a fix that changes where a package comes from is for the owner",
         classified(project(lock()), altered(lambda entry: entry["dist"].update(type="tar"))), 0,
         "verdict=owner reasons=source_changed", needs="Composer")
    case("a fix whose lock entry is not what the registry says is for the owner",
         classified(project(lock()), altered(lambda entry: [entry[key].update(reference="another-commit")
                                                            for key in ("source", "dist")])), 0,
         "verdict=owner", "made-up/tool:owner:cannot_tell", needs="Composer", stand_in="curl")
    case("a fix that changes the built product without being read is for the owner",
         classified(project(lock(tool_name="seen-by-size")),
                    {"made-up/composer.lock": lock(tool="1.0.1", tool_name="seen-by-size")}), 0,
         "verdict=owner", "made-up/seen-by-size:owner:output_differs", needs="Composer", stand_in="docker")
    own_classifier = ('#!/usr/bin/env bash\nfor last in "$@"; do :; done\n'
                      "echo 'dependency-class: {\"reasons\": []}'\n"
                      "printf 'applies=true\\nverdict=auto\\n' >>\"$last\"\n")
    case("a pull request cannot replace the classifier with its own",
         classified(project(lock()), {"made-up/composer.lock": lock("1.0.1", "1.0.1"),
                                      "scripts/ci/dependency-class.sh": own_classifier}), 0,
         "verdict=owner", "outputs: applies=true verdict=owner", needs="Composer")
    # the audit of the base branch is replaced here by one that stops before it writes anything
    case("an audit that leaves no report leaves the update to the owner",
         classified({**project(lock()), "scripts/ci/audit-dependencies.sh": "#!/usr/bin/env bash\nexit 1\n"}, fix), 0,
         "verdict=owner reasons=audit_failed", needs="Composer")

    # the base of the next three: only the package that does not ship has an advisory
    one_advisory = project(lock("1.0.1", "1.0.0"))
    case("a fix that also adds a package is for the owner",
         classified(one_advisory, {"made-up/composer.lock": two("1.0.1", "1.0.1")["made-up/composer.lock"]}), 0,
         "verdict=owner reasons=set_changed", needs="Composer")
    rewritten = json.loads(lock("1.0.1", "1.0.1"))
    rewritten["packages"][0]["autoload"] = {"files": ["made-up.php"]}
    case("a fix that also rewrites a package without a new version of it is for the owner",
         classified(one_advisory, {"made-up/composer.lock": json.dumps(rewritten, indent=1) + "\n"}), 0,
         "verdict=owner reasons=same_version_changed", needs="Composer")
    scripted = {"made-up/composer.json": '{"name": "made-up/app", "scripts": {"post-install-cmd": "true"}}\n'}
    case("a fix in a product that runs a script while it is installed is for the owner",
         classified({**one_advisory, **scripted}, {"made-up/composer.lock": lock("1.0.1", "1.0.1")}), 0,
         "verdict=owner", "made-up/tool:owner:install_script", needs="Composer")


# ------------------------------------------------------- the gate of a standing approval
OWNER = "made-up-owner"
REPOSITORY = OWNER + "/made-up-repo"
world = {}


class Api(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, document):
        body = json.dumps(document).encode()
        self.send_response(404 if document is None else 200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        split = urllib.parse.urlsplit(self.path)
        found = world.get(split.path.split(REPOSITORY + "/", 1)[-1])
        if type(found) is list and urllib.parse.parse_qs(split.query).get("page", ["1"]) != ["1"]:
            found = []
        self.send(found)

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", "0")))
        self.send({"data": {"repository": {"issue": {"lastEditedAt": world.get("edited")}}}})


def contract_world(head, standing, allowed="made-up/composer.lock", changed=None):
    """The pull request 7 of the contract 5. standing: the contract names the standing contract 40 and has no
    approval of its own; else it is approved itself."""
    criteria = [{"id": "C1", "rule": "the audit passes"}]
    mine = {"id": "ctr_5", "product": "made-up", "criteria": criteria}
    theirs = {"id": "ctr_40", "product": "made-up", "standing_for": "deps_only", "criteria": criteria,
              "scope": {"allow": [allowed]}}
    if standing:
        mine["standing_approval"] = 40

    def issue(number, document, labels):
        return {"number": number, "state": "open", "repository_url": "http://127.0.0.1/repos/" + REPOSITORY,
                "labels": [{"name": name} for name in labels],
                "body": "```yaml\n%s```\n" % yaml.safe_dump(document, default_flow_style=None, sort_keys=False)}

    approved = [{"event": "labeled", "id": 1, "label": {"name": "approved"}, "created_at": "2000-01-02T00:00:00Z",
                 "actor": {"type": "User", "login": OWNER}, "performed_via_github_app": None}]
    repo = {"id": 1, "full_name": REPOSITORY}
    world.clear()
    world.update({
        "pulls/7": {"number": 7, "head": {"sha": head, "ref": "ctr-5-made-up", "repo": repo}, "base": {"repo": repo},
                    "user": {"login": OWNER, "type": "User"}, "body": "Closes #5\n", "changed_files": 1},
        "pulls/7/files": [{"filename": changed or allowed, "status": "modified"}],
        "issues/5": issue(5, mine, ["contract"] if standing else ["contract", "approved"]),
        "issues/5/events": [] if standing else approved,
        "issues/40": issue(40, theirs, ["contract", "approved"]),
        "issues/40/events": approved,
    })


def standing_gate():
    server = http.server.HTTPServer(("127.0.0.1", 0), Api)
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def found(standing=True, change=None, event="pull_request", head_files=None, **files):
        """The step "find" of the job contract of ci.yml. The output ends with the words it wrote."""
        def attempt():
            script = one_step(workflow("ci.yml"), "have the id find", lambda s: s.get("id") == "find")
            place, base, head = checkout({"made-up/composer.lock": lock()},
                                         {"made-up/composer.lock": lock(tool="1.0.1"), **(head_files or {})},
                                         depth=None)
            runner = place + "-runner"
            os.mkdir(runner)
            output, happening = os.path.join(runner, "output"), os.path.join(runner, "event.json")
            write(output, "")
            write(happening, json.dumps({"pull_request": {"number": 7, "head": {"sha": head}, "base": {"sha": base}}}))
            contract_world(head, standing, **files)
            if change:
                change()
            status, out = step(script, place, RUNNER_TEMP=runner, GITHUB_OUTPUT=output, GITHUB_EVENT_NAME=event,
                               GITHUB_EVENT_PATH=happening, GITHUB_HEAD_REF="ctr-5-made-up",
                               GITHUB_REPOSITORY=REPOSITORY, GITHUB_REPOSITORY_OWNER=OWNER,
                               GITHUB_API_URL="http://127.0.0.1:%d" % server.server_port,
                               GH_TOKEN="made-up-token", BASE_SHA=base if event == "pull_request" else "")
            with open(output) as handle:
                words = [line for line in handle.read().split("\n") if line and not line.startswith("contract=")]
            return status, "%s\noutputs: %s" % (out, " ".join(words) or "(none)")
        return attempt

    case("a contract that names a standing approval is written standing=true", found(), 0,
         "outputs: applicable=true standing=true")
    case("a contract with its own approval is written standing=false", found(standing=False), 0,
         "outputs: applicable=true standing=false")
    case("a push is written standing=false", found(event="push"), 0, "outputs: applicable=false standing=false")
    case("a standing contract that cannot be read stops the job", found(change=lambda: world.pop("issues/40")), 1,
         "the standing contract: the API answered 404", "outputs: (none)")
    case("a standing contract edited after its approval stops the job",
         found(change=lambda: world.update(edited="2000-01-03T00:00:00Z")), 1,
         "the standing contract was edited after the approval", "outputs: (none)")
    for name in ("composer.lock", "package-lock.json", "go.mod", "go.sum"):
        case("a standing approval can be used for %s" % name, found(allowed="made-up/" + name), 0,
             "outputs: applicable=true standing=true")
    case("a standing contract that lists a file other than a lock file stops the job",
         found(allowed="made-up/composer.json"), 1,
         "an allowed path of the standing contract is not a lock file", "outputs: (none)")
    case("a file that the standing contract does not list stops the job",
         found(changed="made-up/package-lock.json"), 1,
         "a changed file is not one the standing contract allows", "outputs: (none)")

    def approved_by_another(number):
        def change():
            event = dict(world["issues/%d/events" % number][0] if world["issues/%d/events" % number]
                         else world["issues/40/events"][0])
            event["actor"] = {"type": "User", "login": "made-up-other"}
            world["issues/%d/events" % number] = [event]
        return change

    def other_criteria():
        world["issues/5"] = {**world["issues/5"],
                             "body": world["issues/5"]["body"].replace("the audit passes", "anything at all")}

    def escalated():
        world["issues/40"] = {**world["issues/40"], "labels": world["issues/40"]["labels"] + [{"name": "escalated"}]}

    case("a standing contract that somebody else than the owner approved stops the job",
         found(change=approved_by_another(40)), 1,
         "the approval of the standing contract was not added by the owner", "outputs: (none)")
    case("a contract that somebody else than the owner approved stops the job",
         found(standing=False, change=approved_by_another(5)), 1, "the approval was not added by the owner",
         "outputs: (none)")
    case("a contract with other criteria than its standing contract stops the job", found(change=other_criteria), 1,
         "the criteria are not those of the standing contract", "outputs: (none)")
    case("a standing contract with the label escalated stops the job", found(change=escalated), 1,
         "the standing contract issue has the 'escalated' label", "outputs: (none)")
    own_gate = ('#!/usr/bin/env bash\n'
                'printf "applicable=false\\ncontract=e30=\\nstanding=false\\n" >>"$2"\n')
    case("a pull request cannot replace the script of the gate with its own",
         found(head_files={"scripts/ci/contract-of-pr.sh": own_gate}), 0, "outputs: applicable=true standing=true")
    server.shutdown()

    def gate(standing, verdict, no_script):
        def attempt():
            script = one_step(workflow("ci.yml"), "read STANDING", lambda s: "STANDING" in s.get("env", {}))
            return step(script, work, STANDING=standing, VERDICT=verdict, NO_SCRIPT=no_script)
        return attempt

    for name, standing, verdict, no_script, status in (
            ("a standing approval with verdict auto passes", "true", "auto", "", 0),
            ("a standing approval with verdict owner fails", "true", "owner", "", 1),
            ("a standing approval without a verdict fails", "true", "", "", 1),
            ("a standing approval fails also while the base has no classifier", "true", "owner", "true", 1),
            ("a contract without a standing approval passes with verdict owner", "false", "owner", "", 0),
            ("no word about a standing approval passes only while the base has no classifier", "", "owner", "true", 0),
            ("no word about a standing approval fails otherwise", "", "auto", "", 1)):
        case(name, gate(standing, verdict, no_script), status)


# ------------------------------------------------------------------ all of them
GROUPS = (
    ("image scan", image_scan, ("scripts/ci/scan-images.sh", "scripts/ci/check-image-pins.sh",
                                ".github/workflows/security.yml")),
    ("audit", audit, ("scripts/ci/audit-dependencies.sh", "scripts/ci/dependency-class/go-advisories.sh",
                      ".github/workflows/security.yml")),
    ("classifier", classifier, ("scripts/ci/dependency-class.sh", "scripts/ci/check-lock-only.sh",
                                "scripts/ci/dependency-class/php.sh", ".github/workflows/ci.yml")),
    ("standing gate", standing_gate, ("scripts/ci/contract-of-pr.sh", ".github/workflows/ci.yml")),
)

print("check-guards: stand-ins for docker, curl, sha256sum, uname, the scanner, the registry and the GitHub API")
try:
    one_repository(seed, GUARD_FILES)
except (Setup, OSError) as error:
    print("NOT OK: check-guards: the files of the guards cannot be copied: %s" % error)
    sys.exit(1)

for group, cases, files in GROUPS:
    current.update({"group": group, "ok": 0, "NOT OK": 0, "skipped": 0})
    under_test = []
    for path in files:
        try:
            with open(os.path.join(root, path), "rb") as handle:
                data = handle.read()
            under_test.append("%s %s" % (path, hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()[:12]))
        except OSError:
            under_test.append("%s (missing)" % path)
    print("\ncheck-guards: %s: under test: %s" % (group, ", ".join(under_test)), flush=True)
    try:
        cases()
    except Exception as error:  # a group that stops half-way has not answered
        tally("NOT OK")
        print("NOT OK: %s: the cases stopped: %s: %s" % (group, type(error).__name__, error))
    print("check-guards: %s: %s (%d ok, %d NOT OK, %d skipped)" % (
        group, "NOT OK" if current["NOT OK"] else "ok" if current["ok"] else "nothing was tried",
        current["ok"], current["NOT OK"], current["skipped"]), flush=True)
    if not current["ok"] and not current["NOT OK"]:
        count["NOT OK"] += 1

print()
for manager in ("npm", "Go"):
    if not used or manager in used:
        print("not tried: classifier: no case of an update with %s (verdict auto or owner)" % manager)
print("check-guards: %d ok, %d NOT OK, %d skipped (not in this product)" % (
    count["ok"], count["NOT OK"], count["skipped"]))
sys.exit(1 if count["NOT OK"] else 0)
PYTHON
