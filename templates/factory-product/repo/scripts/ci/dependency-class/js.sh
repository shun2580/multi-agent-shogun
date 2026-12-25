#!/usr/bin/env bash
# Says, for each changed npm package, whether it stays out of the finished product (class "A") or not ("owner").
#
#   scripts/ci/dependency-class/js.sh <request.json> <answer.json>
#
# The request:
#   {"repo": "<copy of the tree of the base side (writable)>", "headdir": "<the lock and version files of the head>",
#    "lock": "<path of the changed package-lock.json>", "declaration": <content of .github/dependency-class.json>,
#    "packages": [{"node": "<place in the lock file>", "name": "<name>", "from": "<version>", "to": "<version>"}]}
# The answer:
#   {"packages": [{"node", "name", "class", "reason", "published", "emptied", "read"}],
#    "controls": {"compare": "ok", "read": "ok"}}
# Exit status 0 only says that the answer was written. Every other status, a missing package or a control that is
# not "ok" means that the owner decides. "published" is always null: the waiting time of npm is counted elsewhere.
#
# The entry of the lock in the declaration:
#   {"lock": "package-lock.json", "image": "node:24-alpine@sha256:…", "build": "npm run build", "ship": ["dist"],
#    "server_runs": false, "build_id_file": null}
# "build", "ship" and "build_id_file" are relative to the directory of the lock file. "ship" is the output that is
# delivered: it is removed before every build, so it must be what the build writes and not a source. A product whose
# server code runs after delivery ("server_runs") is left to the owner.
#
# Nothing of the new versions is installed or run: the head is read as text only. The packages of the base side are
# installed with "npm ci --ignore-scripts" and the product is built twice from them without network. Then the changed
# packages are all moved out of node_modules at once, the product is built again and the files of "ship" are compared.
# A link in "ship" must end at a file of "ship", or the comparison says nothing about what it points at.
# A package is not class A when the unchanged build reads one of its files: the access times of its files are set to
# 1970 before the build and looked at after it, and a file that the build must read shows that the record works.
#
# Needs bash, python3 (standard library only) and docker on the host.
set -euo pipefail

if [ $# -ne 2 ]; then
    echo "usage: ${0##*/} <request.json> <answer.json>" >&2
    exit 2
fi

request=$(realpath -e -- "$1")
answer=$(realpath -m -- "$2")

work=$(mktemp -d "${TMPDIR:-/tmp}/dependency-class-js.XXXXXX")
trap 'chmod -R u+w -- "${work:?}" 2>/dev/null || true; rm -rf -- "${work:?}"' EXIT
cd "$work"

python3 -I - "$request" "$answer" "$work" <<'PYTHON'
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys

request_path, answer_path, work = sys.argv[1:4]

# Seconds for one container, and the number of characters of its output that are copied to the log.
STEP_TIMEOUT = int(os.environ.get("DEPENDENCY_CLASS_STEP_TIMEOUT", "600"))
LOG_LIMIT = 20000
REGISTRY = "https://registry.npmjs.org/"


class Stop(Exception):
    """The candidates cannot be judged; the reason is one of the codes of the interface."""

    def __init__(self, reason, message):
        super().__init__(message)
        self.reason = reason


def say(text):
    # Text that comes from a file or a container never starts a line of the log, so that it cannot pose as a command
    # of the runner or as the line of the classification.
    for line in str(text).splitlines() or [""]:
        print("| " + line, flush=True)


def load(path):
    def pairs(items):
        keys = [key for key, _ in items]
        if len(set(keys)) != len(keys):
            raise ValueError("a key occurs twice")
        return dict(items)

    with open(path, encoding="utf-8") as handle:
        return json.load(handle, object_pairs_hook=pairs)


def plain_path(path):
    """A relative path inside the tree, with no "..". """
    if not isinstance(path, str) or not path or path.startswith("/") or "\\" in path or "\0" in path:
        return False
    return all(part not in ("", ".", "..") for part in path.split("/"))


def read_declaration(declaration, lock):
    """The entry of the changed lock file in .github/dependency-class.json."""
    try:
        if declaration["schema"] != 1:
            raise ValueError("schema")
        found = [entry for entry in declaration["locks"] if entry.get("lock") == lock]
        if len(found) != 1:
            raise ValueError("the lock file has %d entries" % len(found))
        entry = found[0]
        if not re.fullmatch(r"[a-z0-9./_-]+(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}", entry["image"]):
            raise ValueError("image without a digest")
        if not isinstance(entry["build"], str) or not entry["build"].strip():
            raise ValueError("build")
        ship = entry["ship"]
        if (not isinstance(ship, list) or not ship
                or not all(plain_path(path) and "node_modules" not in path.split("/") for path in ship)):
            raise ValueError("ship")
        if not isinstance(entry["server_runs"], bool):
            raise ValueError("server_runs")
        build_id = entry["build_id_file"]
        if build_id is not None and not (plain_path(build_id) and "node_modules" not in build_id.split("/")):
            raise ValueError("build_id_file")
    except (KeyError, TypeError, ValueError, AttributeError) as error:
        raise Stop("not_declared", f"the declaration cannot be used: {error!r}") from None
    return entry


def nodes_of(path):
    """The "packages" map of a package-lock.json."""
    document = load(path)
    nodes = document["packages"]
    if document["lockfileVersion"] not in (2, 3) or not isinstance(nodes, dict):
        raise ValueError("lockfileVersion 2 or 3 is needed")
    return nodes


def reason_of(package, before, after):
    """Why a package of the request is not a candidate, or ""."""
    node = package["node"]
    sides = [before.get(node), after.get(node)]
    if not all(isinstance(side, dict) for side in sides) or not plain_path(node):
        return "cannot_tell"
    if any(side.get("hasInstallScript") for side in sides):
        return "install_script"
    parts = node.split("/")
    name = package["name"].split("/")
    if (parts[-len(name) - 1:] != ["node_modules"] + name
            and sides[0].get("name") != package["name"]) or any(side.get("link") for side in sides):
        return "cannot_tell"
    if sides[0].get("version") != package["from"] or sides[1].get("version") != package["to"]:
        return "cannot_tell"
    return ""


counter = 0


def container(image, tree, directory, cache, command, network):
    """One container on <tree> mounted at /app, in <directory> of it. Nothing of the runner is passed in."""
    global counter
    counter += 1
    name = f"dependency-class-js-{os.getpid()}-{counter}"
    full = ["docker", "run", "--rm", "--init", "--name", name, "--user", f"{os.getuid()}:{os.getgid()}",
            "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
            "--env", "HOME=/tmp", "--env", "npm_config_update_notifier=false"]
    if network:
        for key in ("HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY"):
            full += ["--env", key]
        full += ["--env", "npm_config_cache=/cache", "--volume", f"{cache}:/cache"]
    else:
        full += ["--network", "none", "--env", "npm_config_offline=true"]
    full += ["--volume", f"{tree}:/app", "--workdir", os.path.join("/app", directory) if directory else "/app",
             "--entrypoint", command[0], image] + command[1:]
    log = os.path.join(work, f"container-{counter}.log")
    with open(log, "wb") as handle:
        try:
            status = subprocess.run(full, stdin=subprocess.DEVNULL, stdout=handle, stderr=subprocess.STDOUT,
                                    timeout=STEP_TIMEOUT).returncode
        except subprocess.TimeoutExpired:
            subprocess.run(["docker", "stop", name], capture_output=True, timeout=60)
            raise Stop("timeout", f"a container did not end in {STEP_TIMEOUT} seconds") from None
    with open(log, "rb") as handle:
        handle.seek(max(0, os.path.getsize(log) - LOG_LIMIT))
        say(handle.read().decode("utf-8", "replace"))
    return status


def own_files(directory):
    """The regular files of one installed package: not the packages in its own node_modules, no link followed."""
    for folder, folders, names in os.walk(directory):
        if "node_modules" in folders:
            folders.remove("node_modules")
        for name in names:
            path = os.path.join(folder, name)
            if stat.S_ISREG(os.lstat(path).st_mode):
                yield path


def fresh(installed, label):
    """A copy of the installed tree for one build."""
    tree = os.path.join(work, label, "app")
    shutil.copytree(installed, tree, symlinks=True)
    return tree


def clear_output(base, entry):
    """Removes what the build is expected to write, so that a file of the repository is never taken for its output."""
    for path in entry["ship"] + ([entry["build_id_file"]] if entry["build_id_file"] else []):
        target = os.path.join(base, path)
        if os.path.islink(target) or os.path.isfile(target):
            os.unlink(target)
        elif os.path.isdir(target):
            shutil.rmtree(target)


def manifest(base, entry, listed=None):
    """{relative path: digest} of the files that are delivered. None when a part of "ship" is missing.

    "listed" takes the paths of these files as they are on disk.
    """
    build_id = b""
    if entry["build_id_file"]:
        try:
            with open(os.path.join(base, entry["build_id_file"]), "rb") as handle:
                build_id = handle.read().strip()
        except OSError:
            return None
        # A short or odd value would also replace ordinary text.
        if not re.fullmatch(rb"[A-Za-z0-9_-]{8,128}", build_id):
            raise Stop("cannot_tell", "the build id is not a plain word of 8 characters or more")
    found = {}

    def add(path):
        relative = os.path.relpath(path, base)
        if listed is not None:
            listed.add(relative)
        if build_id:
            relative = relative.replace(build_id.decode(), "BUILD_ID")
        if os.path.islink(path):
            found[relative] = "link " + os.readlink(path)
        elif not stat.S_ISREG(os.lstat(path).st_mode):
            found[relative] = "not a file"
        else:
            with open(path, "rb") as handle:
                data = handle.read()
            if build_id:
                data = data.replace(build_id, b"BUILD_ID")
            found[relative] = hashlib.sha256(data).hexdigest()

    for part in entry["ship"]:
        start = os.path.join(base, part)
        if os.path.isfile(start) or os.path.islink(start):
            add(start)
            continue
        if not os.path.isdir(start):
            return None
        for folder, folders, names in os.walk(start):
            for name in names + [f for f in folders if os.path.islink(os.path.join(folder, f))]:
                add(os.path.join(folder, name))
    return found


def loose_link(root, parts, listed):
    """A link of the product that does not end at a file of the product, or None.

    Of a link only its text is compared. A link to something that is not compared reads the same when a package is
    away, so "no difference" would say nothing about it. Every step of a link stays in the tree and goes through real
    directories only, and the chain ends at a plain file that is compared itself. A directory is never such a file.
    """

    def real_directory(steps):
        path = os.path.join(root, *steps)
        return os.path.isdir(path) and not os.path.islink(path)

    def ends_at_a_file(relative):
        # 40 links: what Linux follows. A circle of links ends here as well.
        for _ in range(40):
            if relative not in listed:
                return False
            path = os.path.join(root, relative)
            if not os.path.islink(path):
                return stat.S_ISREG(os.lstat(path).st_mode)
            target = os.readlink(path)
            # an absolute path, or one that asks for a directory
            if target.startswith("/") or target.split("/")[-1] in ("", "."):
                return False
            at = relative.split("/")[:-1]
            steps = [step for step in target.split("/") if step not in ("", ".")]
            for number, step in enumerate(steps):
                if step == "..":
                    if not at:
                        return False
                    at.pop()
                else:
                    at.append(step)
                    if number < len(steps) - 1 and not real_directory(at):
                        return False
            relative = "/".join(at)
        return False

    # a part that is reached through a link
    for part in parts:
        above = part.split("/")[:-1]
        for end in range(1, len(above) + 1):
            if os.path.islink(os.path.join(root, *above[:end])):
                return "/".join(above[:end])
    for relative in sorted(listed):
        if os.path.islink(os.path.join(root, relative)) and not ends_at_a_file(relative):
            return relative
    return None


def judge(request, entry, candidates, results, controls):
    """Fills the results of the candidates from the three builds. candidates: {node: name}."""
    directory = os.path.dirname(request["lock"])
    installed = os.path.join(work, "installed")
    shutil.copytree(request["repo"], installed, symlinks=True, ignore=shutil.ignore_patterns(".git", "node_modules"))
    cache = os.path.join(work, "cache")
    os.mkdir(cache)
    install = ["npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund", "--registry=" + REGISTRY]
    if container(entry["image"], installed, directory, cache, install, network=True) != 0:
        raise Stop("cannot_tell", "the packages of the base side cannot be installed")

    # Two builds of the unchanged tree: they give the product and show which files of the candidates are read.
    products = []
    read = {node: set() for node in candidates}
    for label in ("base", "again"):
        tree = fresh(installed, label)
        base = os.path.join(tree, directory)
        clear_output(base, entry)
        witnesses = {}
        for number, node in enumerate(sorted(candidates)):
            package = os.path.join(base, node)
            kept = []
            if os.path.isdir(package) and not os.path.islink(package):
                for index, path in enumerate(own_files(package)):
                    # A hard link shares the access time and survives when the build removes the file.
                    link = os.path.join(work, label, "links", str(number), str(index))
                    os.makedirs(os.path.dirname(link), exist_ok=True)
                    os.link(path, link)
                    os.utime(link, ns=(0, os.stat(link).st_mtime_ns))
                    kept.append((path, link))
            witnesses[node] = kept
        # A file that every build reads: without it the record of reads says nothing.
        control = os.path.join(base, "package.json")
        os.utime(control, ns=(0, os.stat(control).st_mtime_ns))

        status = container(entry["image"], tree, directory, cache, ["sh", "-c", entry["build"]], network=False)
        # The access times are read before anything here reads a file.
        recorded = os.stat(control).st_atime_ns > 0
        for node, kept in witnesses.items():
            read[node].update(os.path.relpath(path, base) for path, link in kept if os.stat(link).st_atime_ns > 0)
            results[node]["read"] = len(read[node])
        if status != 0:
            raise Stop("cannot_tell", "the product cannot be built from the base side")
        if not recorded:
            controls["read"] = "failed"
            raise Stop("cannot_tell", "reading a file leaves no record here")
        listed = set()
        product = manifest(base, entry, listed)
        if not product:
            raise Stop("cannot_tell", "a declared part of the output is not there after the build")
        loose = loose_link(base, entry["ship"], listed)
        if loose is not None:
            raise Stop("cannot_tell", f"a link of the output does not end at a file of the output: {loose!r}")
        products.append((base, product))
    controls["read"] = "ok"
    (base, product), (_, second) = products
    if product != second:
        raise Stop("output_unstable", "two builds of the same tree give different files")

    # Every candidate leaves node_modules: the whole directory, and the directories that this leaves empty.
    tree = fresh(installed, "removed")
    target = os.path.join(tree, directory)
    clear_output(target, entry)
    away = os.path.join(work, "removed", "away")
    os.makedirs(away)
    # The deepest first: a candidate inside another one is counted before the outer one leaves.
    for number, node in enumerate(sorted(candidates, key=lambda n: (-n.count("/"), n))):
        package = os.path.join(target, node)
        if not os.path.isdir(package) or os.path.islink(package):
            continue
        real = os.path.realpath(package)
        if not real.startswith(os.path.realpath(tree) + os.sep):
            raise Stop("cannot_tell", "a package lies outside the copy of the tree")
        results[node]["emptied"] = sum(1 for _ in own_files(package))
        shutil.move(package, os.path.join(away, str(number)))
        parent = os.path.dirname(package)
        while parent != target and not os.listdir(parent):
            os.rmdir(parent)
            parent = os.path.dirname(parent)
    built = container(entry["image"], tree, directory, cache, ["sh", "-c", entry["build"]], network=False) == 0
    after = manifest(target, entry) if built else None

    # The comparison must see one changed byte of one file of the product.
    plain = sorted(path for path, digest in product.items() if re.fullmatch(r"[0-9a-f]{64}", digest))
    changed = [name for name in plain if os.path.isfile(os.path.join(base, name))]
    if not changed:
        raise Stop("cannot_tell", "the product has no plain file")
    with open(os.path.join(base, changed[0]), "ab") as handle:
        handle.write(b"\0")
    if manifest(base, entry) == product:
        controls["compare"] = "failed"
        raise Stop("cannot_tell", "the comparison does not see a changed byte")
    controls["compare"] = "ok"

    for node in candidates:
        result = results[node]
        if result["emptied"] == 0:
            result["reason"] = "nothing_removed"
        elif result["read"] > 0:
            result["reason"] = "read_while_building"
        elif after != product:
            result["reason"] = "output_differs"
    if after is None:
        say("the product cannot be built without the candidate packages")
    elif after != product:
        for path in sorted(set(product) | set(after)):
            if product.get(path) != after.get(path):
                say(f"differs: {path!r}")


def main():
    request = load(request_path)
    wanted = request["packages"]
    keys = [package["node"] for package in wanted]
    if not keys or len(set(keys)) != len(keys):
        raise ValueError("the packages of the request are empty or repeated")
    results = {package["node"]: {"node": package["node"], "name": package["name"], "class": "owner", "reason": "",
                                 "published": None, "emptied": 0, "read": 0}
               for package in wanted}
    controls = {"compare": "not_run", "read": "not_run"}
    candidates = {}
    try:
        lock = request["lock"]
        if not plain_path(lock) or os.path.basename(lock) != "package-lock.json":
            raise Stop("not_declared", "the changed lock is not a package-lock.json")
        entry = read_declaration(request.get("declaration"), lock)
        if entry["server_runs"]:
            raise Stop("server_runs", "code of the server runs after delivery")
        try:
            before = nodes_of(os.path.join(request["repo"], lock))
            after = nodes_of(os.path.join(request["headdir"], lock))
        except (OSError, KeyError, TypeError, ValueError) as error:
            raise Stop("cannot_tell", f"a lock file cannot be read: {error!r}") from None
        for package in wanted:
            reason = reason_of(package, before, after)
            results[package["node"]]["reason"] = reason
            if not reason:
                candidates[package["node"]] = package["name"]
        if candidates:
            judge(request, entry, candidates, results, controls)
    except Stop as stop:
        say(stop)
        for result in results.values():
            if not result["reason"]:
                result["reason"] = stop.reason
    except (OSError, KeyError, TypeError, ValueError, AttributeError, shutil.Error) as error:
        say(f"cannot tell: {error!r}")
        for result in results.values():
            if not result["reason"]:
                result["reason"] = "cannot_tell"

    for result in results.values():
        # every control that fails gives a reason to every candidate
        if not result["reason"]:
            result["class"] = "A"
        say(f"{result['node']!r}: {result['class']} {result['reason']} emptied={result['emptied']} read={result['read']}")
    with open(answer_path, "w", encoding="utf-8") as handle:
        json.dump({"packages": [results[node] for node in keys], "controls": controls}, handle)


main()
PYTHON
