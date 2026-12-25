#!/usr/bin/env bash
# Says whether a change is a dependency update of lock files and version text only, in patch or minor steps.
#
#   scripts/ci/check-lock-only.sh [--json=<file>] <base> <head>
#
# The change is the one from the merge base of <base> and <head> to <head>. It passes when all of these hold:
#   - Every changed file is modified (not added, removed, renamed or given another mode) and is one of composer.json,
#     composer.lock, package.json, package-lock.json, go.mod and go.sum. A version file (composer.json, package.json)
#     does not change without its lock file beside it, and go.sum does not change without go.mod.
#   - <base> still has, for each of these files, what the merge base has: otherwise the merged tree would not be <head>'s.
#   - In a version file only the numbers of the version constraints of packages change.
#   - No package is added or removed, none moves to another section or changes its flags, and a package whose version
#     is the same has the same entry (the same hashes in go.sum).
#   - Every raised package goes up by a patch or a minor step (for 0.x a patch only) between versions written N.N.N,
#     and keeps where it comes from, its type, autoload, bin and install script marks. The archive of a composer
#     package says its type. The v before a version is neither added nor dropped.
#   - In a raised npm entry only the keys that a new release is known to change differ.
#   - The dependency lists of npm entries are maps.
#   - At least one package is raised.
# What cannot be read (a file that does not parse, a key written twice, a form this script does not know) does not pass.
#
# It reads git objects only: it installs nothing, runs nothing of the change and uses no network.
# --json=<file> also writes {"ok": ..., "reasons": [<code>], "packages": [{"lock","node","name","from","to"}]}.
# "node" is the place in the lock file for npm, and the name of the package for the others.
#
# Exit status: 0 the change is of this kind; 1 it is not, or it cannot be judged; 2 usage.
set -euo pipefail

json=""
revs=()
for arg in "$@"; do
    case $arg in
        --json=*) json=${arg#--json=} ;;
        -*) echo "check-lock-only: unknown argument: $arg" >&2; exit 2 ;;
        *) revs+=("$arg") ;;
    esac
done
if [ "${#revs[@]}" -ne 2 ]; then
    echo "usage: check-lock-only.sh [--json=<file>] <base> <head>" >&2
    exit 2
fi

exec python3 -I - "$json" "${revs[0]}" "${revs[1]}" <<'PYTHON'
import json
import re
import subprocess
import sys

NAME = "check-lock-only"
MAX_BYTES = 20 * 1024 * 1024
MAX_LINES = 100
LOCKS = {"composer.lock": "composer", "package-lock.json": "npm", "go.mod": "go"}
SIBLINGS = {"composer.json": "composer.lock", "package.json": "package-lock.json", "go.sum": "go.mod"}
MANIFEST_KEYS = {
    "composer.json": ("require", "require-dev"),
    "package.json": ("dependencies", "devDependencies", "optionalDependencies", "peerDependencies"),
}
VERSION = re.compile(r"(v?)([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})")
CONSTRAINT = re.compile(r"[0-9A-Za-z^~<>=*.|, -]{1,200}")
GO_REQUIRE = re.compile(r'([^\s"`()]+)[ \t]+(v[^\s"`()]+)([ \t]*//.*)?')
NPM_MOVING = {
    "version", "resolved", "integrity", "dependencies", "optionalDependencies", "peerDependencies",
    "peerDependenciesMeta", "devDependencies", "engines", "license", "funding", "deprecated"}
NPM_EDGES = ("dependencies", "optionalDependencies", "peerDependencies")
ORIGIN_KEYS = {"source": {"type", "url", "reference"}, "dist": {"type", "url", "reference", "shasum"}}
COMPOSER_MOVING = {
    "version", "source", "dist", "require", "require-dev", "autoload-dev", "conflict", "suggest", "time",
    "published-time", "support", "funding", "authors", "description", "keywords", "homepage", "license", "extra"}


class Stop(Exception):
    def __init__(self, code, detail):
        super().__init__(detail)
        self.code = code
        self.detail = detail


def clean(value):
    return re.sub(r"[^A-Za-z0-9@/_.:=+-]", "?", str(value))[:200]


def git(*args):
    done = subprocess.run(["git", *args], stdin=subprocess.DEVNULL, capture_output=True)
    if done.returncode != 0:
        raise Stop("unreadable", "git %s failed" % args[0])
    return done.stdout


def commit(rev):
    return git("rev-parse", "--verify", "--quiet", "--end-of-options", rev + "^{commit}").decode().strip()


def blob(sha):
    size = int(git("cat-file", "-s", sha))
    if size > MAX_BYTES:
        raise Stop("unreadable", "a file is too large")
    try:
        return git("cat-file", "blob", sha).decode("utf-8")
    except UnicodeDecodeError:
        raise Stop("unreadable", "a file is not UTF-8")


def strict_json(text, path):
    def pairs(items):
        out = dict(items)
        if len(out) != len(items):
            raise ValueError("duplicate key")
        return out

    def constant(_):
        raise ValueError("NaN and Infinity are not allowed")

    try:
        value = json.loads(text, object_pairs_hook=pairs, parse_constant=constant)
    except (ValueError, RecursionError):
        raise Stop("unreadable", "%s is not strict JSON" % clean(path))
    if type(value) is not dict:
        raise Stop("unreadable", "%s is not a JSON object" % clean(path))
    return value


def same(a, b):
    """Two parsed JSON values are the same, types included (true is not 1, 1 is not 1.0)."""
    return json.dumps(a, sort_keys=True) == json.dumps(b, sort_keys=True)


def numbers(version, path, name, prefix):
    match = VERSION.fullmatch(version) if type(version) is str else None
    # a first number that is a year is a date, not a version
    if match is None or (not prefix and match.group(1)) or int(match.group(2)) >= 1900:
        raise Stop("bad_version", "%s: %s: a version is not written N.N.N" % (clean(path), clean(name)))
    return tuple(int(match.group(i)) for i in (2, 3, 4))


def step(path, name, old, new, prefix=True):
    before, after = numbers(old, path, name, prefix), numbers(new, path, name, prefix)
    if old.startswith("v") != new.startswith("v"):
        raise Stop("bad_version", "%s: %s: the v before the version is added or dropped" % (clean(path), clean(name)))
    if after <= before or after[0] != before[0] or (before[0] == 0 and after[1] != before[1]):
        raise Stop("not_patch_or_minor", "%s: %s: %s -> %s" % (clean(path), clean(name), clean(old), clean(new)))


def constraint_change(path, name, old, new):
    """Only the numbers of a version constraint change."""
    for value in (old, new):
        if type(value) is not str or not CONSTRAINT.fullmatch(value):
            raise Stop("manifest_change", "%s: %s: a constraint is not a plain version" % (clean(path), clean(name)))
    if old != new and re.sub(r"[0-9]+", "N", old) != re.sub(r"[0-9]+", "N", new):
        raise Stop("manifest_change", "%s: %s: more than the numbers of the constraint change" % (clean(path), clean(name)))


def dependency_maps(path, old, new, keys):
    """Everything but the numbers of the constraints under these keys is the same."""
    if set(old) != set(new):
        raise Stop("manifest_change", "%s: a key is added or removed" % clean(path))
    for key in old:
        if key not in keys:
            if not same(old[key], new[key]):
                raise Stop("manifest_change", "%s: %s changed" % (clean(path), clean(key)))
            continue
        a, b = old[key], new[key]
        if type(a) is not dict or type(b) is not dict:
            if same(a, b):
                continue
            raise Stop("manifest_change", "%s: %s is not a map" % (clean(path), clean(key)))
        if set(a) != set(b):
            raise Stop("set_changed", "%s: %s: a package is added or removed" % (clean(path), clean(key)))
        for name in a:
            if a[name] != b[name]:
                # php, ext-* and the like are the platform, not a package
                if path.rsplit("/", 1)[-1] == "composer.json" and "/" not in name:
                    raise Stop("manifest_change", "%s: the platform requirement %s changed" % (clean(path), clean(name)))
                constraint_change(path, name, a[name], b[name])


def composer_packages(lock, path):
    out = {}
    for section in ("packages", "packages-dev"):
        items = lock.get(section)
        if type(items) is not list:
            raise Stop("unreadable", "%s: %s is not a list" % (clean(path), section))
        for item in items:
            if type(item) is not dict or type(item.get("name")) is not str or type(item.get("version")) is not str:
                raise Stop("unreadable", "%s: a package has no name or version" % clean(path))
            if item["name"] in out:
                raise Stop("unreadable", "%s: a package is listed twice" % clean(path))
            out[item["name"]] = (section, item)
    return out


def origin(item):
    """Where a composer package comes from, without the parts that name the version."""
    found = [item.get("notification-url"), item.get("transport-options")]
    refs = []
    for key in ("source", "dist"):
        part = item.get(key)
        if type(part) is dict and type(part.get("reference")) is str and part["reference"]:
            refs.append(part["reference"])
    for key in ("source", "dist"):
        part = item.get(key)
        if part is None:
            found.append(None)
            continue
        if type(part) is not dict or type(part.get("url")) is not str:
            raise Stop("unreadable", "composer.lock: a source or dist has no url")
        if key == "dist" and type(part.get("type")) is not str:
            raise Stop("unreadable", "composer.lock: %s: its dist has no type" % clean(item["name"]))
        # composer also downloads from "mirrors": a key that is not known may name another place
        if set(part) - ORIGIN_KEYS[key]:
            raise Stop("source_changed", "composer.lock: %s: its %s has a key that is not known" % (clean(item["name"]), key))
        url = part["url"]
        if key == "dist":
            # only where the reference or the version stands as a whole part of the address
            for ref in refs:
                url = re.sub(r"(?<=[/=])%s(?=$|[./?&#])" % re.escape(ref), "<ref>", url)
            url = re.sub(r"(?<=[/=_v-])%s(?=$|[./?&#_-])" % re.escape(item["version"].lstrip("v")), "<version>", url)
        found.append((part.get("type"), url))
    return found


def composer(path, old_text, new_text, manifest_changed):
    old, new = strict_json(old_text, path), strict_json(new_text, path)
    if set(old) != set(new):
        raise Stop("lock_change", "%s: a key is added or removed" % clean(path))
    # plugin-api-version is the version of the tool that wrote the file; content-hash is the hash of composer.json
    # and moves only with it
    free = ("packages", "packages-dev", "plugin-api-version") + (("content-hash",) if manifest_changed else ())
    for key in old:
        if key not in free and not same(old[key], new[key]):
            raise Stop("lock_change", "%s: %s changed" % (clean(path), clean(key)))
    before, after = composer_packages(old, path), composer_packages(new, path)
    if set(before) != set(after):
        names = ", ".join(clean(n) for n in sorted(set(before) ^ set(after))[:5])
        raise Stop("set_changed", "%s: a package is added or removed: %s" % (clean(path), names))
    raised = []
    for name in sorted(before):
        (section_a, a), (section_b, b) = before[name], after[name]
        if section_a != section_b:
            raise Stop("section_changed", "%s: %s moved to %s" % (clean(path), clean(name), section_b))
        if a["version"] == b["version"]:
            if not same(a, b):
                raise Stop("same_version_changed", "%s: %s changed without a new version" % (clean(path), clean(name)))
            continue
        step(path, name, a["version"], b["version"])
        if not same(origin(a), origin(b)):
            raise Stop("source_changed", "%s: %s: where it comes from changed" % (clean(path), clean(name)))
        parts = [b.get(key) for key in ("source", "dist")]
        if all(type(part) is dict for part in parts) and parts[0].get("reference") != parts[1].get("reference"):
            raise Stop("source_changed", "%s: %s: source and dist name different commits" % (clean(path), clean(name)))
        # what a new version may change is listed; any other key, a new one such as "replace" included, stays
        for key in sorted((set(a) | set(b)) - COMPOSER_MOVING):
            if key not in a or key not in b or not same(a[key], b[key]):
                raise Stop("kind_changed", "%s: %s: %s changed" % (clean(path), clean(name), clean(key)))
        x, y = [{k: v for k, v in e.items() if k != "branch-alias"} if type(e) is dict else e
                for e in (a.get("extra"), b.get("extra"))]
        if not same(x or None, y or None):
            raise Stop("kind_changed", "%s: %s: extra changed" % (clean(path), clean(name)))
        raised.append((name, name, a["version"], b["version"]))
    return raised


def npm(path, old_text, new_text):
    old, new = strict_json(old_text, path), strict_json(new_text, path)
    if old.get("lockfileVersion") != 3 or new.get("lockfileVersion") != 3:
        raise Stop("unreadable", "%s: only lockfileVersion 3 is read" % clean(path))
    if set(old) != set(new):
        raise Stop("lock_change", "%s: a key is added or removed" % clean(path))
    for key in old:
        if key != "packages" and not same(old[key], new[key]):
            raise Stop("lock_change", "%s: %s changed" % (clean(path), clean(key)))
    before, after = old.get("packages"), new.get("packages")
    if type(before) is not dict or type(after) is not dict:
        raise Stop("unreadable", "%s has no packages map" % clean(path))
    if set(before) != set(after):
        names = ", ".join(clean(n) for n in sorted(set(before) ^ set(after))[:5])
        raise Stop("set_changed", "%s: a package is added or removed: %s" % (clean(path), names))
    raised = []
    for node in sorted(before):
        a, b = before[node], after[node]
        if type(a) is not dict or type(b) is not dict:
            raise Stop("unreadable", "%s: an entry is not a map" % clean(path))
        if node == "":
            dependency_maps(path, a, b, MANIFEST_KEYS["package.json"])
            continue
        if same(a, b):
            continue
        if "node_modules/" not in node or a.get("link") or b.get("link"):
            raise Stop("lock_change", "%s: the workspace entry %s changed" % (clean(path), clean(node)))
        for key in ("dev", "optional", "peer", "devOptional", "inBundle"):
            if not same(a.get(key), b.get(key)):
                raise Stop("section_changed", "%s: %s: %s changed" % (clean(path), clean(node), key))
        if a.get("version") == b.get("version"):
            raise Stop("same_version_changed", "%s: %s changed without a new version" % (clean(path), clean(node)))
        step(path, node, a.get("version"), b.get("version"), prefix=False)
        # what a new version may change is listed; any other key, a new one such as "hasShrinkwrap" included, stays
        for key in sorted((set(a) | set(b)) - NPM_MOVING):
            if key not in a or key not in b or not same(a[key], b[key]):
                raise Stop("kind_changed", "%s: %s: %s changed" % (clean(path), clean(node), clean(key)))
        x, y = a.get("resolved"), b.get("resolved")
        if type(x) is not str or type(y) is not str or x.replace(a["version"], "<v>") != y.replace(b["version"], "<v>"):
            raise Stop("source_changed", "%s: %s: where it comes from changed" % (clean(path), clean(node)))
        x, y = a.get("integrity"), b.get("integrity")
        if type(y) is not str or not re.fullmatch(r"sha512-[A-Za-z0-9+/]+={0,2}", y) or x == y:
            raise Stop("source_changed", "%s: %s: no new sha512 of the archive" % (clean(path), clean(node)))
        name = a.get("name") or node.rsplit("node_modules/", 1)[1]
        if type(name) is not str:
            raise Stop("unreadable", "%s: a name is not a text" % clean(path))
        raised.append((node, name, a["version"], b["version"]))
    # who needs what is read from these lists, of the entries that are not raised too
    for node, entry in after.items():
        if node.startswith("node_modules/") or "/node_modules/" in node:
            for key in NPM_EDGES:
                if type(entry.get(key, {})) is not dict:
                    raise Stop("unreadable", "%s: %s: %s is not a map" % (clean(path), clean(node), key))
    return raised


def go_mod(path, text):
    """The required modules, and the text with their versions taken out."""
    modules, skeleton, block = {}, [], None
    for line in text.split("\n"):
        code = line.split("//", 1)[0].strip()
        entry = None
        if block is None:
            opening = re.fullmatch(r"([a-z]+)[ \t]*\(", code)
            if opening:
                block = opening.group(1)
            elif re.match(r"require[ \t]", code):
                entry = line.strip()[len("require"):].strip()
        elif code == ")":
            block = None
        elif block == "require" and code:
            entry = line.strip()
        if entry is None:
            skeleton.append(line)
            continue
        found = GO_REQUIRE.fullmatch(entry)
        if not found:
            raise Stop("unreadable", "%s: a require line cannot be read" % clean(path))
        module, version, comment = found.group(1), found.group(2), found.group(3) or ""
        if module in modules:
            raise Stop("unreadable", "%s: a module is required twice" % clean(path))
        modules[module] = (version, comment.strip().startswith("// indirect"))
        skeleton.append(line.replace(" " + version, " <v>", 1).replace("\t" + version, "\t<v>", 1))
    if block is not None:
        raise Stop("unreadable", "%s: a block is not closed" % clean(path))
    return modules, skeleton


def go(path, old_text, new_text):
    (before, old_rest), (after, new_rest) = go_mod(path, old_text), go_mod(path, new_text)
    if set(before) != set(after):
        names = ", ".join(clean(n) for n in sorted(set(before) ^ set(after))[:5])
        raise Stop("set_changed", "%s: a module is added or removed: %s" % (clean(path), names))
    raised = []
    for name in sorted(before):
        (a, indirect_a), (b, indirect_b) = before[name], after[name]
        if indirect_a != indirect_b:
            raise Stop("section_changed", "%s: %s: the indirect mark changed" % (clean(path), clean(name)))
        if a == b:
            continue
        if not a.startswith("v") or not b.startswith("v"):
            raise Stop("bad_version", "%s: %s: a version is not written vN.N.N" % (clean(path), clean(name)))
        step(path, name, a, b)
        raised.append((name, name, a, b))
    if old_rest != new_rest:
        raise Stop("manifest_change", "%s: more than the required versions change" % clean(path))
    return raised


def go_sum(path, text):
    out = {}
    for line in text.split("\n"):
        if not line:
            continue
        fields = line.split(" ")
        if len(fields) != 3 or not fields[2].startswith("h1:") or (fields[0], fields[1]) in out:
            raise Stop("unreadable", "%s: a line cannot be read, or is written twice" % clean(path))
        out[(fields[0], fields[1])] = fields[2]
    return out


def check_sum(path, old_text, new_text, raised, required):
    before, after = go_sum(path, old_text), go_sum(path, new_text)
    for key in set(before) & set(after):
        if before[key] != after[key]:
            raise Stop("same_version_changed", "%s: the hash of %s %s changed" % (clean(path), clean(key[0]), clean(key[1])))
    new_versions = {(name, to) for _, name, _, to in raised}
    for name, to in sorted(new_versions):
        if (name, to) not in after or (name, to + "/go.mod") not in after:
            raise Stop("same_version_changed", "%s: %s %s has no hash" % (clean(path), clean(name), clean(to)))
    for module, version in set(after) - set(before):
        # a hash of a go.mod alone belongs to the module graph; a hash of the source has to be of a required module
        if not version.endswith("/go.mod") and (module, version) not in required:
            raise Stop("set_changed", "%s: the source of %s %s is new" % (clean(path), clean(module), clean(version)))


def judge(base, head):
    base, head = commit(base), commit(head)
    bases = git("merge-base", "--all", base, head).decode().split()
    if len(bases) != 1:
        raise Stop("unreadable", "there is not exactly one merge base")
    raw = git("diff", "--raw", "-z", "--no-renames", "--no-abbrev", "--ignore-submodules=none", bases[0], head)
    fields = raw.split(b"\0")
    if fields.pop() != b"" or len(fields) % 2:
        raise Stop("unreadable", "the list of changed files cannot be read")
    changed = {}
    for i in range(0, len(fields), 2):
        try:
            old_mode, new_mode, old_sha, new_sha, status = fields[i].decode().lstrip(":").split(" ")
            path = fields[i + 1].decode("utf-8")
        except (ValueError, UnicodeDecodeError):
            raise Stop("unreadable", "the list of changed files cannot be read")
        name = path.rsplit("/", 1)[-1]
        if name not in LOCKS and name not in SIBLINGS:
            raise Stop("other_file", "%s is not a lock or version file" % clean(path))
        if status != "M" or old_mode != new_mode or old_mode not in ("100644", "100755"):
            raise Stop("not_modified", "%s is not only modified" % clean(path))
        at_base = git("ls-tree", base, "--", ":(literal)" + path).decode().split()
        if len(at_base) < 3 or at_base[2] != old_sha or at_base[0] != old_mode:
            raise Stop("base_moved", "%s changed on the base branch since this branch left it" % clean(path))
        changed[path] = (old_sha, new_sha)
    for path in changed:
        name = path.rsplit("/", 1)[-1]
        if name in SIBLINGS and path[: -len(name)] + SIBLINGS[name] not in changed:
            raise Stop("lock_not_changed", "%s changed without %s" % (clean(path), SIBLINGS[name]))
    packages = []
    for path in sorted(changed):
        name = path.rsplit("/", 1)[-1]
        old_sha, new_sha = changed[path]
        if name in MANIFEST_KEYS:
            dependency_maps(path, strict_json(blob(old_sha), path), strict_json(blob(new_sha), path), MANIFEST_KEYS[name])
        if name not in LOCKS:
            continue
        if name == "composer.lock":
            raised = composer(path, blob(old_sha), blob(new_sha), path[: -len(name)] + "composer.json" in changed)
        elif name == "package-lock.json":
            raised = npm(path, blob(old_sha), blob(new_sha))
        else:
            raised = go(path, blob(old_sha), blob(new_sha))
            sums = path[: -len(name)] + "go.sum"
            if raised and sums not in changed:
                raise Stop("lock_not_changed", "%s changed without go.sum" % clean(path))
            if sums in changed:
                required = {(module, version) for module, (version, _) in go_mod(path, blob(new_sha))[0].items()}
                check_sum(sums, blob(changed[sums][0]), blob(changed[sums][1]), raised, required)
        packages += [{"lock": path, "node": node, "name": n, "from": a, "to": b} for node, n, a, b in raised]
    if not packages:
        raise Stop("nothing_raised", "no package is raised")
    return packages


def main(out, base, head):
    try:
        packages = judge(base, head)
        reasons, detail = [], None
    except Stop as error:
        packages, reasons, detail = [], [error.code], error.detail
    except (OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError) as error:
        packages, reasons, detail = [], ["unreadable"], "the files cannot be judged (%s)" % type(error).__name__
    if out:
        with open(out, "w", encoding="utf-8") as handle:
            json.dump({"ok": not reasons, "reasons": reasons, "packages": packages}, handle)
    if reasons:
        print("%s: not a lock-only update: %s: %s" % (NAME, reasons[0], detail))
        return 1
    for item in packages[:MAX_LINES]:
        print("%s: %s: %s %s -> %s" % (NAME, clean(item["lock"]), clean(item["node"]), clean(item["from"]), clean(item["to"])))
    if len(packages) > MAX_LINES:
        print("%s: ... and %d more" % (NAME, len(packages) - MAX_LINES))
    print("%s: only lock files and version text change: %d package(s) raised" % (NAME, len(packages)))
    return 0


sys.exit(main(*sys.argv[1:4]))
PYTHON
