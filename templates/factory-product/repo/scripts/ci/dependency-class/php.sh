#!/usr/bin/env bash
# Says, for each changed Composer package, whether it stays out of the finished product (class "A") or not ("owner").
#
#   scripts/ci/dependency-class/php.sh <request.json> <answer.json>
#
# The request:
#   {"repo": "<copy of the tree of the base side (writable)>", "headdir": "<the lock and version files of the head>",
#    "lock": "<path of the changed composer.lock>", "declaration": <content of .github/dependency-class.json>,
#    "packages": [{"node": "<name>", "name": "<name>", "from": "<version>", "to": "<version>"}]}
# The answer:
#   {"packages": [{"node", "name", "class", "reason", "published", "emptied", "read"}],
#    "controls": {"compare": "ok", "read": "ok"}}
# Exit status 0 only says that the answer was written. Every other status, a missing package or a control that is
# not "ok" means that the owner decides.
#
# Nothing of the new versions is installed or run: the head is read as text only. Packages are installed from the lock
# files of the base side, with no script and no plugin. The candidates (packages of a lock that ships nothing, or the
# development packages of a lock that ships without them) are all emptied at once, the product is built again without
# network, and the files of the product are compared. A candidate file that the build of the product reads is not
# class A: the access times of the candidate files are set to 1970 before the build and looked at after it, and a file
# that the build must read shows that the record works. A link in the product must end at a file of the product, or the
# comparison says nothing about what it points at.
#
# Needs bash, python3 (standard library only), docker and curl on the host.
set -euo pipefail

if [ $# -ne 2 ]; then
    echo "usage: ${0##*/} <request.json> <answer.json>" >&2
    exit 2
fi

request=$(realpath -e -- "$1")
answer=$(realpath -m -- "$2")

work=$(mktemp -d "${TMPDIR:-/tmp}/dependency-class-php.XXXXXX")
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
from datetime import datetime, timezone

request_path, answer_path, work = sys.argv[1:4]

# Seconds for one container, and the number of characters of its output that are copied to the log.
STEP_TIMEOUT = int(os.environ.get("DEPENDENCY_CLASS_STEP_TIMEOUT", "600"))
LOG_LIMIT = 20000
PACKAGIST = "https://repo.packagist.org/p2/"
PLUGIN_TYPES = ("composer-plugin", "composer-installer")
# Events of composer.json that run while a product is installed or its autoloader is written.
BUILD_EVENTS = (
    "pre-install-cmd", "post-install-cmd", "pre-autoload-dump", "post-autoload-dump", "pre-package-install",
    "post-package-install", "pre-package-uninstall", "post-package-uninstall", "pre-operations-exec",
    "pre-file-download", "post-file-download", "init", "command", "pre-command-run", "pre-pool-create",
)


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


def directory_of(lock):
    return os.path.dirname(lock)


def composer_lock(path):
    return isinstance(path, str) and plain_path(path) and os.path.basename(path) == "composer.lock"


def read_declaration(declaration):
    """(image, files, exclude, {lock: ships}) of the composer part of .github/dependency-class.json."""
    try:
        if declaration["schema"] != 1:
            raise ValueError("schema")
        product = declaration["products"]["composer"]
        image, files, exclude = product["image"], product["files"], product.get("exclude", [])
        if not re.fullmatch(r"[a-z0-9./_-]+(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}", image):
            raise ValueError("image without a digest")
        if not files or not all(plain_path(entry) for entry in files):
            raise ValueError("files")
        if not all(isinstance(entry, str) for entry in exclude):
            raise ValueError("exclude")
        locks = {}
        for entry in declaration["locks"]:
            if not composer_lock(entry.get("lock")):
                continue
            if entry["lock"] in locks or entry.get("ships") not in ("prod", "all", "none"):
                raise ValueError("locks")
            locks[entry["lock"]] = entry["ships"]
    except (KeyError, TypeError, ValueError, AttributeError) as error:
        raise Stop("not_declared", f"the declaration cannot be used: {error!r}") from None
    return image, files, exclude, locks


def entries(lock):
    """{name: (section, entry)} of a composer.lock."""
    found = {}
    for section in ("packages", "packages-dev"):
        for entry in lock[section]:
            name = entry["name"]
            if not re.fullmatch(r"[a-z0-9]([_.-]?[a-z0-9]+)*/[a-z0-9](([_.]|-{1,2})?[a-z0-9]+)*", name) or name in found:
                raise ValueError("name")
            found[name] = (section, entry)
    return found


def published_time(name, entry):
    """The later of "time" and "published-time" of Packagist for this version, after comparing where it comes from."""
    run = subprocess.run(
        ["curl", "--silent", "--show-error", "--fail", "--max-time", "60", "--proto", "=https",
         f"{PACKAGIST}{name}.json"],
        capture_output=True, timeout=90)
    if run.returncode != 0:
        raise ValueError(f"Packagist cannot be read for {name}")
    document = json.loads(run.stdout)
    current, found = {}, None
    for version in document["packages"][name]:
        if document.get("minified"):
            current = {key: value for key, value in {**current, **version}.items() if value != "__unset"}
        else:
            current = version
        if current["version"] == entry["version"]:
            found = dict(current)
    if found is None:
        raise ValueError(f"{name} {entry['version']} is not on Packagist")
    for field in ("dist", "source"):
        ours, theirs = entry.get(field) or {}, found.get(field) or {}
        for key in ("reference", "url"):
            if ours.get(key) != theirs.get(key):
                raise ValueError(f"{name}: {field} {key} differs from Packagist")
    moments = []
    for key in ("time", "published-time"):
        if found.get(key):
            moment = datetime.fromisoformat(found[key].replace("Z", "+00:00"))
            if moment.tzinfo is None:
                moment = moment.replace(tzinfo=timezone.utc)
            moments.append(moment.astimezone(timezone.utc))
    if not moments:
        raise ValueError(f"{name}: no time on Packagist")
    return max(moments).strftime("%Y-%m-%dT%H:%M:%SZ")


counter = 0


def composer(image, tree, cache, directory, dev, network):
    """composer install in <tree>/<directory>. No script, no plugin, nothing of the runner in the container."""
    global counter
    counter += 1
    name = f"dependency-class-php-{os.getpid()}-{counter}"
    command = ["docker", "run", "--rm", "--name", name, "--user", f"{os.getuid()}:{os.getgid()}",
               "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
               "--env", "HOME=/tmp", "--env", "COMPOSER_HOME=/tmp/composer", "--env", "COMPOSER_CACHE_DIR=/cache"]
    if not network:
        command += ["--network", "none", "--env", "COMPOSER_DISABLE_NETWORK=1"]
    command += ["--volume", f"{tree}:/app", "--volume", f"{cache}:/cache",
                "--workdir", os.path.join("/app", directory) if directory else "/app",
                "--entrypoint", "composer", image,
                "install", "--no-interaction", "--no-progress", "--no-scripts", "--no-plugins", "--ignore-platform-reqs"]
    if not dev:
        command.append("--no-dev")
    log = os.path.join(work, f"composer-{counter}.log")
    with open(log, "wb") as handle:
        try:
            status = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=handle, stderr=subprocess.STDOUT,
                                    timeout=STEP_TIMEOUT).returncode
        except subprocess.TimeoutExpired:
            subprocess.run(["docker", "stop", name], capture_output=True, timeout=60)
            raise Stop("timeout", f"composer install did not end in {STEP_TIMEOUT} seconds") from None
    with open(log, encoding="utf-8", errors="replace") as handle:
        say(handle.read()[-LOG_LIMIT:])
    return status


def regular_files(directory):
    """The regular files under a directory, not following links."""
    for folder, _, names in os.walk(directory):
        for name in names:
            path = os.path.join(folder, name)
            if stat.S_ISREG(os.lstat(path).st_mode):
                yield path


def manifest(tree, files, exclude, listed=None):
    """{relative path: digest} of the files of the product. "*" of an exclude pattern also matches "/".

    "listed" takes the paths of these files.
    """
    patterns = [re.compile(re.escape(pattern).replace(r"\*", ".*") + r"\Z", re.S) for pattern in exclude]
    found = {}

    def add(path):
        relative = os.path.relpath(path, tree)
        if any(pattern.match(relative) for pattern in patterns):
            return
        if listed is not None:
            listed.add(relative)
        if os.path.islink(path):
            found[relative] = "link " + os.readlink(path)
        else:
            with open(path, "rb") as handle:
                found[relative] = hashlib.sha256(handle.read()).hexdigest()

    for entry in files:
        start = os.path.join(tree, entry)
        if os.path.isfile(start) or os.path.islink(start):
            add(start)
            continue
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


def fresh(installed, label):
    """A copy of the installed tree for one build."""
    tree = os.path.join(work, label, "app")
    shutil.copytree(installed, tree, symlinks=True)
    return tree


def judge(request, candidates, results, controls, image, files, exclude, locks):
    """Fills results[name] of the candidates from the three builds."""
    lock = request["lock"]
    builds = [(directory_of(path), ships == "all") for path, ships in sorted(locks.items()) if ships != "none"]
    if not builds:
        raise Stop("cannot_tell", "no composer lock is declared as part of the product")

    installed = os.path.join(work, "installed")
    shutil.copytree(request["repo"], installed, symlinks=True, ignore=shutil.ignore_patterns(".git"))
    cache = os.path.join(work, "cache")
    os.mkdir(cache)

    directories = sorted({directory for directory, _ in builds} | {directory_of(lock)})
    for directory in directories:
        manifest_path = os.path.join(installed, directory, "composer.json")
        project = load(manifest_path)
        config = project.get("config") or {}
        if "vendor-dir" in config or "bin-dir" in config:
            raise Stop("cannot_tell", "composer.json moves the directory of the packages")
    for directory, dev in builds:
        # The build here runs no script and no plugin. A product that needs one to be built cannot be compared.
        project = load(os.path.join(installed, directory, "composer.json"))
        if any(event in BUILD_EVENTS for event in project.get("scripts") or {}):
            raise Stop("install_script", "composer.json of the product runs a script while it is installed")
        allowed = (project.get("config") or {}).get("allow-plugins")
        for name, (section, entry) in entries(load(os.path.join(installed, directory, "composer.lock"))).items():
            if entry.get("type") in PLUGIN_TYPES and (dev or section == "packages"):
                if allowed is True or (isinstance(allowed, dict) and any(allowed.values())):
                    raise Stop("plugin", "a plugin takes part in the build of the product")

    for directory in directories:
        # Everything of the base side, development packages included, with network and with no code of a package run.
        if composer(image, installed, cache, directory, dev=True, network=True) != 0:
            raise Stop("cannot_tell", "the packages of the base side cannot be installed")

    vendor = os.path.join(installed, directory_of(lock), "vendor")

    def build(tree):
        for directory, dev in builds:
            if composer(image, tree, cache, directory, dev=dev, network=False) != 0:
                return False
        return True

    # Base build: what is the product, and which candidate files does building it read?
    tree = fresh(installed, "base")
    packages = {name: os.path.join(tree, os.path.relpath(vendor, installed), name) for name in candidates}
    links = os.path.join(work, "links")
    witnesses = {}
    for number, name in enumerate(sorted(candidates)):
        kept = []
        if os.path.isdir(packages[name]) and not os.path.islink(packages[name]):
            for index, path in enumerate(regular_files(packages[name])):
                # A hard link shares the access time and survives when the build removes the package.
                link = os.path.join(links, str(number), str(index))
                os.makedirs(os.path.dirname(link), exist_ok=True)
                os.link(path, link)
                os.utime(link, ns=(0, os.stat(link).st_mtime_ns))
                kept.append(link)
        witnesses[name] = kept
    # A file that every build must read: without it the record of reads says nothing.
    control = [os.path.join(tree, directory, "composer.json") for directory, _ in builds]
    for path in control:
        os.utime(path, ns=(0, os.stat(path).st_mtime_ns))

    if not build(tree):
        raise Stop("cannot_tell", "the product cannot be built from the base side")
    # The access times are read before anything here reads a file.
    recorded = all(os.stat(path).st_atime_ns > 0 for path in control)
    for name in candidates:
        results[name]["read"] = sum(1 for link in witnesses[name] if os.stat(link).st_atime_ns > 0)
    if not recorded:
        controls["read"] = "failed"
        raise Stop("cannot_tell", "reading a file leaves no record here")
    controls["read"] = "ok"

    if not all(os.path.lexists(os.path.join(tree, entry)) for entry in files):
        raise Stop("cannot_tell", "a declared part of the product is not there after the build")
    listed = set()
    product = manifest(tree, files, exclude, listed)
    loose = loose_link(tree, files, listed)
    if loose is not None:
        raise Stop("cannot_tell", f"a link of the product does not end at a file of the product: {loose!r}")

    second = fresh(installed, "again")
    if not build(second) or manifest(second, files, exclude) != product:
        raise Stop("output_unstable", "two builds of the same tree give different files")

    emptied = fresh(installed, "emptied")
    for name in candidates:
        directory = os.path.join(emptied, os.path.relpath(vendor, installed), name)
        count = 0
        if os.path.isdir(directory) and not os.path.islink(directory):
            for path in regular_files(directory):
                os.chmod(path, os.stat(path).st_mode | stat.S_IWUSR)
                with open(path, "wb"):
                    pass
                count += 1
        results[name]["emptied"] = count
    built = build(emptied)
    after = manifest(emptied, files, exclude) if built else None

    # The comparison must see one changed byte of one file of the product.
    relative = sorted(path for path, digest in product.items() if not digest.startswith("link "))
    if not relative:
        raise Stop("cannot_tell", "the product has no plain file")
    with open(os.path.join(tree, relative[0]), "ab") as handle:
        handle.write(b"\0")
    if manifest(tree, files, exclude) == product:
        controls["compare"] = "failed"
        raise Stop("cannot_tell", "the comparison does not see a changed byte")
    controls["compare"] = "ok"

    for name in candidates:
        result = results[name]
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
    names = [package["name"] for package in wanted]
    if not names or len(set(names)) != len(names):
        raise ValueError("the packages of the request are empty or repeated")
    results = {package["name"]: {"node": package["node"], "name": package["name"], "class": "owner", "reason": "",
                                 "published": None, "emptied": 0, "read": 0}
               for package in wanted}
    controls = {"compare": "not_run", "read": "not_run"}
    candidates = []
    try:
        image, files, exclude, locks = read_declaration(request.get("declaration"))
        lock = request["lock"]
        if not composer_lock(lock) or lock not in locks:
            raise Stop("not_declared", "the changed lock is not in the declaration")
        try:
            before = entries(load(os.path.join(request["repo"], lock)))
            after = entries(load(os.path.join(request["headdir"], lock)))
        except (OSError, KeyError, TypeError, ValueError) as error:
            raise Stop("cannot_tell", f"a lock file cannot be read: {error!r}") from None
        for package in wanted:
            name = package["name"]
            sides = [before.get(name), after.get(name)]
            if any(side and side[1].get("type") in PLUGIN_TYPES for side in sides):
                results[name]["reason"] = "plugin"
            elif locks[lock] == "all" or (locks[lock] == "prod" and any(s and s[0] == "packages" for s in sides)):
                results[name]["reason"] = "shipped"
            elif (None in sides or package["node"] != name or sides[0][1].get("version") != package["from"]
                  or sides[1][1].get("version") != package["to"]):
                results[name]["reason"] = "cannot_tell"
            else:
                try:
                    results[name]["published"] = published_time(name, sides[1][1])
                except (OSError, KeyError, TypeError, ValueError, subprocess.SubprocessError) as error:
                    say(error)
                    results[name]["reason"] = "cannot_tell"
                candidates.append(name)
        if candidates:
            judge(request, candidates, results, controls, image, files, exclude, locks)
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
        say(f"{result['name']!r}: {result['class']} {result['reason']} emptied={result['emptied']} read={result['read']}")
    with open(answer_path, "w", encoding="utf-8") as handle:
        json.dump({"packages": [results[name] for name in names], "controls": controls}, handle)


main()
PYTHON
