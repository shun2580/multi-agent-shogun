#!/usr/bin/env bash
# Says, for a change of go.mod and go.sum only, whether every module that changes stays outside the finished product.
#
#   scripts/ci/dependency-class/go.sh <request.json> <answer.json>
#
# Request: {"repo":"<writable copy of the main side tree>","headdir":"<go.mod and go.sum of the pull request, at the
# same relative paths as in the repository>","lock":"<path of go.mod>","declaration":{<the whole
# .github/dependency-class.json of the main side>},"packages":[{"node","name","from","to"}]}
# The entry of declaration.locks whose "lock" is the requested one has to be
#   {"lock":"go.mod","image":"<golang image>@sha256:<digest>",
#    "builds":[{"goos":"linux","goarch":"amd64","cgo":false,"tags":[],"packages":["./cmd/x"]}]}
# Answer: {"packages":[{"node","name","class":"A"|"owner","reason","published":null,"emptied":n,"read":n}],
# "controls":{"compare":"ok"|"failed","read":"ok"|"failed"}}
#
# A module is of class A when "go list -deps" of the declared builds shows it on neither side, nothing uses it as a
# tool, and the executables built from the pull request's go.mod with the source of these modules
# taken away are bit for bit the executables of the main side. "emptied" is the number of files taken away (both
# versions); "read" is the number of source files of the module that the declared builds compile.
# Used as a tool: a "tool" line or a "go:generate" line runs it; a .go file that is not a test imports a package of
# it for its side effect only (import _, as in tools.go); or its module path appears in any file of the repository
# other than .go, go.mod, go.sum and .md (a Makefile, a Dockerfile, a workflow, a script).
# Reasons: shipped, build_tool, read_while_building (the build fails without the module), output_differs,
# output_unstable, nothing_removed, not_declared, cannot_tell, timeout.
#
# Nothing of a module is run: the go command only downloads, lists and builds, with CGO_ENABLED=0 and
# GOTOOLCHAIN=local, inside the declared image. Only the download has a network.
#
# Needs bash, python3 (standard library only) and Docker. Exit status 0: the answer is written (it says nothing about
# the classes); anything else: no answer. DEPENDENCY_CLASS_TIMEOUT (seconds) can only shorten the time limit.
set -euo pipefail

if [ $# -ne 2 ]; then
    echo "usage: go.sh <request.json> <answer.json>" >&2
    exit 2
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/dependency-class-go.XXXXXX")
trap 'rm -rf -- "${work:?}"' EXIT

python3 -I - "$1" "$2" "$work" <<'PYTHON'
import filecmp
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time

request_path, answer_path, WORK = sys.argv[1], sys.argv[2], os.path.realpath(sys.argv[3])

LIMIT = 1500
if re.fullmatch(r"[0-9]{1,6}", os.environ.get("DEPENDENCY_CLASS_TIMEOUT", "")):
    LIMIT = min(LIMIT, int(os.environ["DEPENDENCY_CLASS_TIMEOUT"]))
DEADLINE = time.monotonic() + LIMIT

MODULE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._~+-]*(/[A-Za-z0-9._~+-]+)*")
VERSION = re.compile(r"v[0-9][0-9A-Za-z.+-]*")


class Stop(Exception):
    def __init__(self, reason, what):
        super().__init__(what)
        self.reason = reason


class Failed(Exception):
    """A go command ended with a status other than 0."""


def need(condition, what, reason="cannot_tell"):
    if not condition:
        raise Stop(reason, what)


def say(text):
    # Everything that may hold text of a module goes to the log behind "| ", so that no line of it is taken for a
    # line of this pipeline.
    for line in text.splitlines():
        print("| " + line[:500], flush=True)


request = json.load(open(request_path, encoding="utf-8"))
packages = request["packages"]
need(isinstance(packages, list) and packages, "no package in the request")
answer = {
    "packages": [
        {"node": p["node"], "name": p["name"], "class": "owner", "reason": "cannot_tell", "published": None,
         "emptied": 0, "read": 0}
        for p in packages
    ],
    "controls": {"compare": "failed", "read": "failed"},
}


def write_answer():
    with open(answer_path, "w", encoding="utf-8") as handle:
        json.dump(answer, handle)


counter = [0]


def go(image, side, arguments, network=False, cache="gocache", modcache="mod", output=None):
    """Runs "go <arguments>" in the tree of one side, in the declared image. Returns the standard output."""
    counter[0] += 1
    name = "dependency-class-go-%d-%d" % (os.getpid(), counter[0])
    environment = {
        "HOME": WORK + "/home", "GOPATH": WORK + "/gopath", "GOMODCACHE": WORK + "/" + modcache,
        "GOCACHE": WORK + "/" + cache, "GOTMPDIR": WORK + "/tmp", "GOTOOLCHAIN": "local", "CGO_ENABLED": "0",
        "GOWORK": "off", "GOENV": "off", "GOTELEMETRY": "off", "GOVCS": "*:off",
        "GOPRIVATE": "", "GONOPROXY": "", "GONOSUMDB": "",
        "GOFLAGS": "-modcacherw" if network else "-modcacherw -mod=readonly",
        "GOPROXY": "https://proxy.golang.org" if network else "off",
        "GOSUMDB": "sum.golang.org" if network else "off",
    }
    if side.get("goos"):
        environment["GOOS"] = side["goos"]
        environment["GOARCH"] = side["goarch"]
    command = ["docker", "run", "--rm", "--init", "--name", name,
               "--user", "%d:%d" % (os.getuid(), os.getgid()),
               "--network", "bridge" if network else "none",
               "--volume", "%s:%s" % (WORK, WORK), "--workdir", side["dir"]]
    for key in sorted(environment):
        command += ["--env", "%s=%s" % (key, environment[key])]
    if network:
        for key in ("HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY"):
            command += ["--env", key]
    command += [image, "go"] + arguments
    out_path, err_path = WORK + "/logs/%d.out" % counter[0], WORK + "/logs/%d.err" % counter[0]
    left = DEADLINE - time.monotonic()
    need(left > 0, "out of time", "timeout")
    with open(out_path, "wb") as out, open(err_path, "wb") as err:
        try:
            status = subprocess.run(command, stdout=out, stderr=err, timeout=left).returncode
        except subprocess.TimeoutExpired:
            subprocess.run(["docker", "stop", name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            raise Stop("timeout", "go %s took too long" % arguments[0])
    text = open(out_path, encoding="utf-8", errors="replace").read()
    errors = open(err_path, encoding="utf-8", errors="replace").read()
    if status != 0:
        say("go %s ended with status %d" % (" ".join(arguments[:3]), status))
        say(errors[-4000:])
        raise Failed("go %s failed" % arguments[0])
    return text


def objects(text):
    decoder, found, at = json.JSONDecoder(), [], 0
    while at < len(text):
        if text[at].isspace():
            at += 1
            continue
        value, at = decoder.raw_decode(text, at)
        found.append(value)
    return found


def escape(path):
    return re.sub("[A-Z]", lambda m: "!" + m.group(0).lower(), path)


def count_files(folder):
    return sum(len(files) for _, _, files in os.walk(folder))


def copy_side(source, head_files, side_dir, module_dir):
    """The tree of one side: the main side tree, with go.mod and go.sum of the pull request on the head side."""
    shutil.copytree(source, side_dir, symlinks=True, ignore=shutil.ignore_patterns(".git"))
    if head_files is None:
        return
    for name in ("go.mod", "go.sum"):
        target = os.path.join(side_dir, module_dir, name)
        origin = os.path.join(head_files, module_dir, name)
        if os.path.lexists(target):
            os.remove(target)
        if os.path.lexists(origin):
            need(os.path.isfile(origin) and not os.path.islink(origin), "%s of the head side is not a file" % name)
            shutil.copyfile(origin, target)


def read_declaration():
    declaration = request.get("declaration")
    lock = request.get("lock")
    need(isinstance(declaration, dict) and declaration.get("schema") == 1 and isinstance(declaration.get("locks"), list),
         "no declaration of the finished product", "not_declared")
    entries = [e for e in declaration["locks"] if isinstance(e, dict) and e.get("lock") == lock]
    need(len(entries) == 1, "the lock file is not declared once", "not_declared")
    entry = entries[0]
    image = entry.get("image")
    need(isinstance(image, str) and re.fullmatch(r"[a-z0-9][A-Za-z0-9._/:-]*@sha256:[0-9a-f]{64}", image),
         "the image is not pinned by a digest", "not_declared")
    builds = entry.get("builds")
    need(isinstance(builds, list) and builds, "no build is declared", "not_declared")
    for build in builds:
        need(isinstance(build, dict), "a build is not a map", "not_declared")
        for key in ("goos", "goarch"):
            need(isinstance(build.get(key), str) and re.fullmatch(r"[a-z0-9]+", build[key]),
                 "a build lacks " + key, "not_declared")
        need(build.get("cgo") is False, "only builds with cgo=false can be judged", "not_declared")
        tags = build.get("tags")
        need(isinstance(tags, list) and all(isinstance(t, str) and re.fullmatch(r"[A-Za-z0-9_.]+", t) for t in tags),
             "the tags of a build are not a list of names", "not_declared")
        wanted = build.get("packages")
        need(isinstance(wanted, list) and wanted
             and all(isinstance(w, str) and re.fullmatch(r"\.(/[A-Za-z0-9._~+-]+)*", w) and ".." not in w.split("/")
                     for w in wanted),
             "the packages of a build are not paths of the repository", "not_declared")
    return lock, image, builds


def modules_of(image, side, build, targets):
    """{(module path, version): number of compiled files} of "go list -deps" for one build."""
    arguments = ["list", "-deps", "-json=ImportPath,Module,GoFiles,SFiles,CFiles,EmbedFiles,SysoFiles"]
    if build["tags"]:
        arguments.append("-tags=" + ",".join(build["tags"]))
    found = {}
    for package in objects(go(image, dict(side, goos=build["goos"], goarch=build["goarch"]), arguments + targets)):
        module = package.get("Module")
        if not module or module.get("Main"):
            continue
        need(not module.get("Replace"), "a module is replaced")
        key = (module["Path"], module.get("Version"))
        files = sum(len(package.get(k) or []) for k in ("GoFiles", "SFiles", "CFiles", "EmbedFiles", "SysoFiles"))
        found[key] = found.get(key, 0) + files
    return found


def build_product(image, side, builds, label, cache, modcache="mod"):
    """Builds every declared package from an empty build cache; returns the paths of the executables."""
    made = []
    for i, build in enumerate(builds):
        for j, package in enumerate(build["packages"]):
            output = "%s/out/%s/%d-%d" % (WORK, label, i, j)
            arguments = ["build", "-trimpath", "-buildvcs=false", "-o", output]
            if build["tags"]:
                arguments.append("-tags=" + ",".join(build["tags"]))
            go(image, dict(side, goos=build["goos"], goarch=build["goarch"]), arguments + [package],
               cache=cache, modcache=modcache)
            need(os.path.isfile(output), "the build of %s made no executable" % package)
            made.append(output)
    return made


def linked_modules(image, side, path):
    linked = set()
    for line in go(image, side, ["version", "-m", path]).splitlines():
        fields = line.strip().split("\t")
        need(fields[0] != "=>", "a linked module is replaced")
        if fields[0] == "dep":
            linked.add((fields[1], fields[2]))
    return linked


def same(first, second):
    return len(first) == len(second) and all(filecmp.cmp(a, b, shallow=False) for a, b in zip(first, second))


def generate_lines(root):
    for folder, folders, files in os.walk(root):
        folders.sort()
        for name in sorted(files):
            path = os.path.join(folder, name)
            if not name.endswith(".go") or os.path.islink(path):
                continue
            with open(path, encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    if line.startswith("//go:generate") and line[13:14] in (" ", "\t"):
                        yield folder, line[14:].strip()


def command_names(folder, module):
    """The names under which the commands of a module get installed."""
    found = set()
    for where, _, files in os.walk(folder):
        for name in files:
            if not name.endswith(".go") or name.endswith("_test.go"):
                continue
            with open(os.path.join(where, name), encoding="utf-8", errors="replace") as handle:
                if re.search(r"(?m)^package main\b", handle.read()):
                    if where == folder:
                        parts = [p for p in module.split("/") if not re.fullmatch(r"v[0-9]+", p)]
                        found.add(parts[-1])
                    else:
                        found.add(os.path.basename(where))
                    break
    return found


OPAQUE = re.compile(r"(sh|bash|dash|zsh|env|make|python[0-9.]*|perl|ruby|node|xargs|awk)|.*\.sh")


TOKEN = re.compile(r'''\s+|//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\\n])*"|`[^`]*`|\w+|.''', re.S)


def blank_imports(text):
    """The paths that a Go file imports for their side effect only."""
    tokens = [t for t in TOKEN.findall(text.lstrip("\ufeff")) if not (t.isspace() or t.startswith(("//", "/*")))]
    need(tokens[:1] == ["package"], "a Go file does not start with its package clause")
    found, at = [], 2

    def one(at):
        alias = None
        if tokens[at][0] not in '"`':
            alias, at = tokens[at], at + 1
        literal = tokens[at]
        need(len(literal) > 1 and literal[0] in '"`' and "\\" not in literal, "an import cannot be read")
        if alias == "_":
            found.append(literal[1:-1])
        return at + 1

    while at < len(tokens) and tokens[at] in (";", "import"):
        if tokens[at] == ";":
            at += 1
        elif tokens[at + 1] == "(":
            at += 2
            while tokens[at] != ")":
                at = at + 1 if tokens[at] == ";" else one(at)
            at += 1
        else:
            at = one(at + 1)
    return found


def named_in_files(root, candidates):
    """The candidates that a file other than Go source, go.mod, go.sum and Markdown names, and those that a Go file
    which is not a test imports for their side effect."""
    used = set()
    # The whole module path: neither the end of a longer name nor the start of one.
    patterns = {name: re.compile(rb"(?<![A-Za-z0-9._~-])" + re.escape(name.encode())
                                 + rb"(?![A-Za-z0-9_~+-]|\.[A-Za-z0-9])") for name in candidates}
    top = os.path.realpath(root)
    for folder, folders, files in os.walk(root):
        for name in folders + files:
            path = os.path.join(folder, name)
            if os.path.islink(path):
                target = os.path.realpath(path)
                need(target.startswith(top + os.sep) and os.path.exists(target), "a link leaves the repository")
        for name in files:
            if name in ("go.mod", "go.sum") or name.lower().endswith((".md", "_test.go")):
                continue
            with open(os.path.join(folder, name), "rb") as handle:
                data = handle.read()
            if name.endswith(".go"):
                for path in blank_imports(data.decode("utf-8", errors="replace")):
                    used |= {n for n in candidates if path == n or path.startswith(n + "/")}
            else:
                used |= {n for n, pattern in patterns.items() if pattern.search(data)}
    return used


def build_tools(image, side, candidates):
    """The candidates that a "tool" line or a "go:generate" line uses."""
    used = set()
    document = json.loads(go(image, side, ["mod", "edit", "-json"]))
    targets = [t["Path"] for t in document.get("Tool") or []]
    words_of_lines = []
    for folder, line in generate_lines(side["root"]):
        try:
            words = shlex.split(line)
        except ValueError:
            raise Stop("cannot_tell", "a go:generate line cannot be read")
        if words[:1] == ["-command"]:
            words = words[2:]
        if words:
            words_of_lines.append((folder, words))
    for folder, words in words_of_lines:
        for name in candidates:
            if any(re.search(r"(^|[=\s])%s($|[/@\s])" % re.escape(name), w) for w in words):
                used.add(name)
        need("$" not in words[0], "the command of a go:generate line is a variable")
        command = os.path.basename(words[0])
        need(not OPAQUE.fullmatch(command), "a go:generate line runs a shell or a script")
        if command == "go":
            rest = words[1:]
            need(rest and rest[0] in ("run", "tool"), "a go:generate line runs a go command that is not known")
            rest = rest[1:]
            while rest and rest[0].startswith("-"):
                need("=" in rest[0] or rest[0] in ("-race", "-v", "-x"), "a flag of go:generate cannot be read")
                rest = rest[1:]
            need(rest, "a go:generate line names no package")
            target = rest[0]
            # A target with a version does not come from go.mod; a plain name is a "tool" line.
            need("$" not in target, "the package of a go:generate line is a variable")
            if target.startswith("."):
                # go generate runs a line in the directory of its file.
                need(not target.endswith(".go"), "a go:generate line runs a file")
                inside = os.path.relpath(os.path.join(folder, target), side["dir"])
                need(inside != ".." and not inside.startswith("../"), "a go:generate line leaves the module")
                targets.append("./" + inside)
            elif "@" not in target and "." in target.split("/")[0]:
                need(not target.endswith(".go"), "a go:generate line runs a file")
                targets.append(target)
        else:
            for name, folder in candidates.items():
                if command in command_names(folder, name):
                    used.add(name)
    if targets:
        for package in objects(go(image, side, ["list", "-deps", "-json=ImportPath,Module"] + sorted(set(targets)))):
            module = package.get("Module")
            if module and not module.get("Main") and module["Path"] in candidates:
                used.add(module["Path"])
    return used


def importable(folder, module):
    """The import paths of the packages of a module that another module may import."""
    for where, folders, files in os.walk(folder):
        folders[:] = sorted(f for f in folders
                            if f not in ("internal", "testdata", "vendor") and not f.startswith((".", "_")))
        if not any(n.endswith(".go") and not n.endswith("_test.go") for n in files):
            continue
        inside = os.path.relpath(where, folder)
        path = module if inside == "." else module + "/" + inside
        if MODULE.fullmatch(path):
            yield path


def check_absence(image, side, builds, present):
    """For a product without a module from outside: a build that imports a candidate works with the whole module
    cache and fails with the cut one."""
    first = builds[0]["packages"][0]
    probe = os.path.join(side["dir"], first, "zz_dependency_class_probe.go")
    need(not os.path.lexists(probe), "the probe file exists")
    one = [dict(builds[0], packages=[first])]
    tried = 0
    try:
        for name, folder in sorted(present.items()):
            for package in importable(folder, name):
                if tried == 5:
                    break
                tried += 1
                with open(probe, "w", encoding="utf-8") as handle:
                    handle.write('package main\n\nimport _ "%s"\n' % package)
                try:
                    build_product(image, side, one, "present", "cache-head")
                except Failed:
                    continue  # a command, or nothing for this system: another package
                try:
                    build_product(image, side, one, "absent", "cache-absent", modcache="cut")
                except Failed:
                    return
                raise Stop("cannot_tell", "a build that imports a removed module did not fail")
    finally:
        if os.path.lexists(probe):
            os.remove(probe)
    raise Stop("cannot_tell", "nothing shows that the removal takes effect")


def classify():
    lock, image, builds = read_declaration()
    need(isinstance(lock, str) and os.path.basename(lock) == "go.mod" and not lock.startswith("/")
         and ".." not in lock.split("/"), "the lock file is not a go.mod of the repository")
    module_dir = os.path.dirname(lock) or "."
    repo, headdir = request["repo"], request["headdir"]
    # The builds here run with GOWORK=off. A go.work anywhere may put other modules into the product's own build.
    for _, folders, files in os.walk(repo):
        need("go.work" not in folders and "go.work" not in files, "the repository has a go.work", "not_declared")
        folders[:] = [name for name in folders if name != ".git"]
    need(not os.path.lexists(os.path.join(repo, module_dir, "vendor")), "the module has a vendor")

    for folder in ("home", "gopath", "tmp", "logs", "out", "mod"):
        os.makedirs(os.path.join(WORK, folder), exist_ok=True)
    sides = {}
    for label, head_files in (("base", None), ("head", headdir)):
        root = os.path.join(WORK, "side", label)
        copy_side(repo, head_files, root, module_dir)
        # "go mod download" may add lines to go.sum: it works on a copy of its own.
        copy_side(repo, head_files, os.path.join(WORK, "download", label), module_dir)
        sides[label] = {"root": root, "dir": os.path.normpath(os.path.join(root, module_dir))}

    documents = {label: json.loads(go(image, sides[label], ["mod", "edit", "-json"])) for label in sides}
    keys = set(documents["base"]) | set(documents["head"])
    for key in sorted(keys - {"Require"}):
        need(documents["base"].get(key) == documents["head"].get(key), "go.mod differs in %s" % key)
    need(not documents["head"].get("Replace"), "go.mod has a replace line")
    required = {label: {r["Path"]: r["Version"] for r in documents[label].get("Require") or []} for label in sides}
    changed = {name for name in set(required["base"]) | set(required["head"])
               if required["base"].get(name) != required["head"].get(name)}
    need(sorted(changed) == sorted(p["name"] for p in packages), "the request does not name the changed modules")
    for package in packages:
        name = package["name"]
        need(MODULE.fullmatch(name) and ".." not in name.split("/") and package["node"] == name,
             "a module name cannot be read")
        for key, label in (("from", "base"), ("to", "head")):
            version = required[label].get(name)
            need((package.get(key) or None) == version, "a version of the request is not the one of go.mod")
            need(version is None or VERSION.fullmatch(version), "a version cannot be read")

    for label in sides:
        go(image, {"dir": os.path.normpath(os.path.join(WORK, "download", label, module_dir))},
           ["mod", "download"], network=True)

    lists, shipped = {}, {}
    for label, side in sides.items():
        lists[label] = []
        for build in builds:
            found = modules_of(image, side, build, build["packages"])
            lists[label].append(found)
            for (name, _), files in found.items():
                shipped[name] = max(shipped.get(name, 0), files)

    names = [p["name"] for p in packages]
    folders = {}  # name -> the directories of its versions in the module cache
    for package in packages:
        name = package["name"]
        folders[name] = [(os.path.join(escape(name) + "@" + escape(v)),
                          os.path.join("cache/download", escape(name), "@v", escape(v) + ".zip"))
                         for v in (package.get("from"), package.get("to")) if v]
    candidates = [n for n in names if n not in shipped]
    present = {n: os.path.join(WORK, "mod", folders[n][-1][0]) for n in candidates}
    tools = named_in_files(sides["base"]["root"], candidates) if candidates else set()
    for side in sides.values():
        tools |= build_tools(image, side, present)
    emptied = {n: sum(count_files(os.path.join(WORK, "mod", d)) for d, _ in folders[n]) for n in candidates}

    reasons = {}
    for name in names:
        if name in shipped:
            reasons[name] = "shipped"
        elif name in tools:
            reasons[name] = "build_tool"
        elif emptied[name] == 0 or count_files(present[name]) == 0:
            reasons[name] = "nothing_removed"
    candidates = [n for n in candidates if n not in reasons]
    for entry in answer["packages"]:
        entry["read"] = shipped.get(entry["name"], 0)
        entry["emptied"] = emptied.get(entry["name"], 0)
        entry["reason"] = reasons.get(entry["name"], "cannot_tell")
    if not candidates:
        return

    # The module cache without the source of the candidates: hard links, then the candidates are removed.
    cut = os.path.join(WORK, "cut")
    shutil.copytree(os.path.join(WORK, "mod"), cut, symlinks=True, copy_function=os.link)
    for name in candidates:
        for folder, archive in folders[name]:
            if os.path.isdir(os.path.join(cut, folder)):
                shutil.rmtree(os.path.join(cut, folder))
            if os.path.exists(os.path.join(cut, archive)):
                os.remove(os.path.join(cut, archive))

    # "go version -m" of each side has to name the modules that "go list -deps" named.
    made = {}
    for label, side in sides.items():
        made[label] = build_product(image, side, builds, label, "cache-" + label)
        at = 0
        for build, found in zip(builds, lists[label]):
            for package in build["packages"]:
                linked = linked_modules(image, side, made[label][at])
                if len(build["packages"]) > 1:
                    found_here = set(modules_of(image, side, build, [package]))
                else:
                    found_here = set(found)
                need(linked == found_here, "go version -m and go list do not agree")
                at += 1

    # Control of the reading: the candidates are absent for the go command that uses the cut cache, and a build
    # without one of the modules of the product fails.
    listed = objects(go(image, sides["head"], ["list", "-m", "-json"] + [n for n in candidates if n in required["head"]],
                        modcache="cut")) if any(n in required["head"] for n in candidates) else []
    need(not [m for m in listed if m.get("Dir")], "a candidate is still in the cut module cache")
    used = sorted({key for found in lists["head"] for key in found})
    if used:
        name, version = used[0]
        broken = os.path.join(WORK, "broken")
        shutil.copytree(cut, broken, symlinks=True, copy_function=os.link)
        shutil.rmtree(os.path.join(broken, escape(name) + "@" + escape(version)))
        archive = os.path.join(broken, "cache/download", escape(name), "@v", escape(version) + ".zip")
        if os.path.exists(archive):
            os.remove(archive)
        try:
            build_product(image, sides["head"], builds, "broken", "cache-broken", modcache="broken")
        except Failed:
            pass
        else:
            raise Stop("cannot_tell", "a build without a module of the product did not fail")
    else:
        check_absence(image, sides["head"], builds, {n: present[n] for n in candidates if n in required["head"]})
    answer["controls"]["read"] = "ok"

    try:
        made["cut"] = build_product(image, sides["head"], builds, "cut", "cache-cut", modcache="cut")
    except Failed:
        for entry in answer["packages"]:
            if entry["name"] in candidates:
                entry["reason"] = "read_while_building"
        return

    # Control of the comparison: one more file in the first package has to change its executable.
    first = builds[0]["packages"][0]
    probe = os.path.join(sides["head"]["dir"], first, "zz_dependency_class_probe.go")
    need(not os.path.lexists(probe), "the probe file exists")
    with open(probe, "w", encoding="utf-8") as handle:
        handle.write('package main\n\nfunc init() { println("dependency class probe") }\n')
    try:
        changed_build = build_product(image, sides["head"], [dict(builds[0], packages=[first])], "probe", "cache-head")
    finally:
        os.remove(probe)
    need(not same(changed_build, made["head"][:1]), "the comparison does not see a change")
    answer["controls"]["compare"] = "ok"

    # A change that leaves the product alone gives the executables of the main side. With a module of the product
    # among the changes this cannot hold, and the candidates are compared with the head side only.
    wanted = [made["head"]]
    if len(candidates) == len(names):
        wanted.append(made["base"])
    reason = None
    if not all(same(made["cut"], other) for other in wanted):
        again = {label: build_product(image, sides[label], builds, "again-" + label, "cache-again-" + label)
                 for label in sides}
        stable = all(same(again[label], made[label]) for label in sides)
        reason = "output_differs" if stable else "output_unstable"
    for entry in answer["packages"]:
        if entry["name"] in candidates:
            entry["class"] = "owner" if reason else "A"
            entry["reason"] = reason or ""


try:
    classify()
except Stop as error:
    say("cannot judge: %s" % error)
    for entry in answer["packages"]:
        entry["class"], entry["reason"] = "owner", error.reason
except Exception as error:  # anything unforeseen goes to the owner
    say("cannot judge: %s: %s" % (type(error).__name__, error))
    for entry in answer["packages"]:
        entry["class"], entry["reason"] = "owner", "cannot_tell"
for entry in answer["packages"]:
    say("%s %s %s" % (entry["name"], entry["class"], entry["reason"]))
write_answer()
PYTHON
