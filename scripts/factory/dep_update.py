"""dep_update: the readings an unattended dependency update is judged by.

This file is a library. It has no entry point, reads no file, writes nothing, calls no tool
and no network, and asks no clock: every answer comes from what the caller passes in.
dark-judge, dark-merge and dark-sample load it by its path.

A function that cannot say yes raises. It never returns a half answer:
  Refused      the update goes to the owner
  Unreadable   (a Refused) something could not be read, so it goes to the owner as well
A caller that tells "no" from "cannot read" catches Unreadable first.
Nothing else comes out of the calls below that read or judge: whatever else goes wrong inside
them (a number too long to convert, a nesting too deep to compare, an argument of another form)
is raised as Unreadable.

Words
  lock      the repository path of composer.lock, go.mod or package-lock.json. The kind of the
            package manager is the file name.
  node      npm: the key of the package in 'packages' of the lock ("node_modules/a/node_modules/b").
            composer and go: the name of the package.
  version   the literal text of the lock ("1.2.3", "v1.2.3").

Calls (bytes are the raw content of a file; times are datetime with a zone)

  name               arguments                                    returns
  -----------------  -------------------------------------------  ------------------------------------
  lock_kind          path                                         "composer" | "go" | "npm" | None
  is_dependency_file path                                         bool: a lock or its version file
  read_lock          lock path, bytes                             {node: Package(name, version,
                                                                  section, published, entry)}
  check_shape        [(path, status, base bytes, head bytes)]     Shape(changes, requires)
                     one row per changed file of the pull         changes: [Change(lock, node, name,
                     request, every one of them                   old, new, published)], sorted
                                                                  requires: {lock: {node: {nodes}}}
                                                                  of the head; kept: {(lock, name,
                                                                  version)} of those not raised
  parse_class_line   text of the log of the dependency-class job  dict (the one 'dependency-class: '
                                                                  line)
  pick_check_run     check runs of the head (GitHub dicts),       the check run to read
                     head sha, app id of the CI
  check_workflow_run check run, job, workflow run (GitHub         None
                     dicts), head sha
  check_line         line, Shape, base sha, head sha              None
                     base sha: the head of the main branch now
  check_wait         Shape, line, now, days, intent,              None
                     contract created, contract last edited
                     (the last three are used for go and npm
                     only; 'edited' may be None: never edited)
  check_fix          line, Shape                                  None
  red_is_covered     text of the log of the red dependency job,   None
                     before [[lock, package, id]], fixed

The line of the CI job (schema 1):
  dependency-class: {"schema":1,"base":"<sha>","head":"<sha>","applies":true,"verdict":"auto|owner",
    "reasons":[...],"packages":[{"lock","node","name","from","to","class","reason","published"}],
    "advisories":{"before":[[lock,package,id]],"fixed":[...],"added":[...]}}
The line of the audit:
  advisory-pairs: {"schema":1,"head":[[lock,package,id,severity,red]],"refused":[...]}
  'red' is true when the pair makes the audit fail. 'refused' is what fails it for another reason.
  Anything but exactly one such line with an empty 'refused' is unreadable.
A pair is counted per lock: the same advisory left in another lock does not stop a fix.

What check_shape holds to (the same cases as tests/factory/dep_shape_cases.yaml):
  only lock files and their version files are changed, each 'modified'; a changed lock raises at
  least one package; no package appears, disappears or changes its section; every raise is a patch
  or minor step (0.x: a patch step) of a N.N.N version; where a package comes from, its kind, what
  it loads and what it runs stay; a package whose version stays is the same; a version file differs
  in the version text of a raised package only.
The judge alone also holds the reference of a raised composer package to a commit id (40 hex).
"""
import collections
import datetime
import functools
import json
import re

LOCK_NAMES = {"composer.lock": "composer", "go.mod": "go", "package-lock.json": "npm"}
VERSION_FILE_NAMES = {"composer.lock": "composer.json", "go.mod": "go.sum", "package-lock.json": "package.json"}

CLASS_PREFIX = "dependency-class: "
PAIRS_PREFIX = "advisory-pairs: "
CHECK_NAME = "dependency-class"
WORKFLOW_PATH = ".github/workflows/ci.yml"
WORKFLOW_EVENT = "pull_request"
MAX_LINE_BYTES = 32000
MAX_PACKAGES = 100
LINE_KEYS = {"schema", "base", "head", "applies", "verdict", "reasons", "packages", "advisories"}
PACKAGE_KEYS = {"lock", "node", "name", "from", "to", "class", "reason", "published"}
ADVISORY_KEYS = {"before", "fixed", "added"}
AUTO_CLASS = "A"

VERSION_RE = re.compile(r"v?([0-9]+)\.([0-9]+)\.([0-9]+)")
SHA_RE = re.compile(r"[0-9a-f]{40}")
LOG_STAMP_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z ")
TIME_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})")

# The keys of a package entry that a raise may change. Any other key, a new one included, must stay.
COMPOSER_MOVING = frozenset((
    "version", "source", "dist", "require", "require-dev", "autoload-dev", "conflict", "suggest", "time",
    "published-time", "support", "funding", "authors", "description", "keywords", "homepage", "license", "extra"))
NPM_MOVING = frozenset((
    "version", "resolved", "integrity", "dependencies", "optionalDependencies", "peerDependencies",
    "peerDependenciesMeta", "devDependencies", "engines", "license", "funding", "deprecated"))
NPM_EDGES = ("dependencies", "optionalDependencies", "peerDependencies")
NPM_SECTIONS = ("dependencies", "devDependencies", "optionalDependencies", "peerDependencies")
NPM_REGISTRY_HOST = "registry.npmjs.org"
COMPOSER_LISTS = ("packages", "packages-dev")
SOURCE_KEYS = frozenset(("type", "url", "reference"))
DIST_KEYS = frozenset(("type", "url", "reference", "shasum"))

# A version constraint: numbers, x, * and operators. No branch name, no address, no alias.
CONSTRAINT_RE = re.compile(r"(?=[^0-9]*[0-9])[0-9vxX.*^~<>=|, -]+")  # one class: no backtracking on a long text

GO_REQUIRE_RE = re.compile(
    r"(?P<head>[ \t]*(?P<single>require[ \t]+)?)(?P<path>[A-Za-z0-9._~/+-]+)(?P<gap>[ \t]+)"
    r"(?P<version>v[A-Za-z0-9.+-]+)(?P<tail>[ \t]*(?://.*)?)")
GO_BLOCK_RE = re.compile(r"[ \t]*([a-z]+)[ \t]*\([ \t]*(//.*)?")
GO_BLOCK_END_RE = re.compile(r"[ \t]*\)[ \t]*(//.*)?")
GO_INDIRECT_RE = re.compile(r"//[ \t]*indirect\b")
GO_SUM_RE = re.compile(r"(\S+) (v[^\s/]+)(/go\.mod)? (h1:[A-Za-z0-9+/]+={0,2})")

Package = collections.namedtuple("Package", "name version section published entry")
Change = collections.namedtuple("Change", "lock node name old new published")
Shape = collections.namedtuple("Shape", "changes requires kept")


class Refused(Exception):
    """The update goes to the owner."""


class Unreadable(Refused):
    """Something could not be read; the update goes to the owner."""


def answers(function):
    """Lets nothing but Refused (and Unreadable) out of 'function'."""
    @functools.wraps(function)
    def held(*args, **kwargs):
        try:
            return function(*args, **kwargs)
        except Refused:
            raise
        except Exception as error:
            raise Unreadable("%s could not judge its input (%s)" % (function.__name__, type(error).__name__))
    return held


# ------------------------------------------------------------------- reading

def lock_kind(path):
    return LOCK_NAMES.get(path.rsplit("/", 1)[-1])


def beside(path, name):
    return path[:len(path) - len(path.rsplit("/", 1)[-1])] + name


def is_dependency_file(path):
    return path.rsplit("/", 1)[-1] in set(LOCK_NAMES) | set(VERSION_FILE_NAMES.values())


def decode(raw, path):
    if type(raw) is not bytes:
        raise Unreadable("%s was not read" % path)
    try:
        text = raw.decode("utf-8")
    except UnicodeError:
        raise Unreadable("%s is not UTF-8" % path)
    if text.startswith("\ufeff") or "\x00" in text:
        raise Unreadable("%s holds bytes that are not expected in it" % path)
    return text


def strict_json(text, path):
    def pairs(items):
        out = dict(items)
        if len(out) != len(items):
            raise ValueError("duplicate key")
        return out

    def constant(_):
        raise ValueError("NaN and Infinity are not allowed")

    try:
        return json.loads(text, object_pairs_hook=pairs, parse_constant=constant)
    except (ValueError, RecursionError):
        raise Unreadable("%s is not strict JSON" % path)


def same(a, b):
    """Two parsed values are the same: same types, same keys, same order of lists."""
    if type(a) is not type(b):
        return False
    if type(a) is dict:
        return set(a) == set(b) and all(same(a[k], b[k]) for k in a)
    if type(a) is list:
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    return a == b


def field(obj, key, kind, what):
    if type(obj) is not dict or type(obj.get(key)) is not kind:
        raise Unreadable("%s: the field '%s' is missing or of another type" % (what, key))
    return obj[key]


def without(mapping, keys):
    return {k: v for k, v in mapping.items() if k not in keys}


def read_composer(path, raw):
    document = strict_json(decode(raw, path), path)
    if type(document) is not dict:
        raise Unreadable("%s is not an object" % path)
    packages = {}
    for section in COMPOSER_LISTS:
        for entry in field(document, section, list, path):
            name = field(entry, "name", str, path)
            version = field(entry, "version", str, path)
            if name in packages:
                raise Unreadable("%s lists a package twice" % path)
            packages[name] = Package(name, version, section, entry.get("published-time"), entry)
    return packages, without(document, COMPOSER_LISTS)


def npm_name(node, path):
    name = node.rsplit("node_modules/", 1)[1]
    if not re.fullmatch(r"(@[A-Za-z0-9._~-]+/)?[A-Za-z0-9._~-]+", name):
        raise Unreadable("%s has a package path that is not a name" % path)
    return name


def read_npm(path, raw):
    document = strict_json(decode(raw, path), path)
    if type(document) is not dict or document.get("lockfileVersion") != 3:
        raise Unreadable("%s is not a lock file of version 3" % path)
    packages = {}
    others = {}
    for node, entry in field(document, "packages", dict, path).items():
        if type(entry) is not dict:
            raise Unreadable("%s has a package that is not an object" % path)
        if not node.startswith("node_modules/") and "/node_modules/" not in node:
            others[node] = entry
            continue
        name = npm_name(node, path)
        if "name" in entry:
            name = field(entry, "name", str, path)
        section = tuple(entry.get(flag) for flag in ("dev", "optional", "peer", "devOptional"))
        version = entry.get("version", "")
        if type(version) is not str:
            raise Unreadable("%s has a version that is not text" % path)
        packages[node] = Package(name, version, section, None, entry)
    return packages, {"top": without(document, ("packages",)), "others": others}


def read_go_mod(path, raw):
    """({module: Package}, lines, {line number: (match, module)}) of a go.mod."""
    lines = decode(raw, path).split("\n")
    packages, places, block = {}, {}, None
    for number, line in enumerate(lines):
        if block is None:
            opened = GO_BLOCK_RE.fullmatch(line)
            if opened:
                block = opened.group(1)
                continue
            if not line.lstrip().startswith("require"):
                continue
        else:
            if GO_BLOCK_END_RE.fullmatch(line):
                block = None
                continue
            if block != "require" or not line.strip() or line.lstrip().startswith("//"):
                continue
        found = GO_REQUIRE_RE.fullmatch(line)
        if not found or bool(found.group("single")) != (block is None):
            raise Unreadable("%s has a require line that cannot be read" % path)
        name = found.group("path")
        if name in packages:
            raise Unreadable("%s requires a module twice" % path)
        indirect = bool(GO_INDIRECT_RE.search(found.group("tail")))
        packages[name] = Package(name, found.group("version"), indirect, None, {})
        places[number] = (found, name)
    if block is not None:
        raise Unreadable("%s has a block that does not end" % path)
    return packages, lines, places


def read_go_sum(path, raw):
    sums = {}
    for line in decode(raw, path).split("\n"):
        if not line:
            continue
        found = GO_SUM_RE.fullmatch(line)
        if not found:
            raise Unreadable("%s has a line that cannot be read" % path)
        key = found.group(1), found.group(2), found.group(3) or ""
        if key in sums:
            raise Unreadable("%s names a module version twice" % path)
        sums[key] = found.group(4)
    return sums


@answers
def read_lock(path, raw):
    """{node: Package} of one lock file."""
    kind = lock_kind(path)
    if kind == "composer":
        return read_composer(path, raw)[0]
    if kind == "npm":
        return read_npm(path, raw)[0]
    if kind == "go":
        return read_go_mod(path, raw)[0]
    raise Unreadable("%s is not a lock file that is known" % path)


# --------------------------------------------------------------------- shape

def check_step(name, old, new):
    """new is a later patch or minor release of old (for 0.x: a later patch)."""
    before, after = VERSION_RE.fullmatch(old), VERSION_RE.fullmatch(new)
    if not before or not after or old.startswith("v") != new.startswith("v"):
        raise Refused("the version of %s is not of the form N.N.N" % name)
    before = tuple(int(n) for n in before.groups())
    after = tuple(int(n) for n in after.groups())
    if after <= before:
        raise Refused("%s is not raised" % name)
    if after[0] != before[0] or (before[0] == 0 and after[1] != before[1]):
        raise Refused("%s is raised by a major step" % name)


def address(value, name):
    found = re.fullmatch(r"https://([A-Za-z0-9.-]+)(/[A-Za-z0-9._~/@+-]*)", value) if type(value) is str else None
    if not found or "/../" in found.group(2) + "/":
        raise Refused("an address of %s is not a plain https address" % name)
    return found.group(1), found.group(2)


def check_composer_origin(name, old, new):
    """The package comes from the same place as before, and the two addresses name one commit."""
    if ("source" in old) != ("source" in new):
        raise Refused("the source of %s appeared or disappeared" % name)
    old_dist, new_dist = field(old, "dist", dict, name), field(new, "dist", dict, name)
    if not set(new_dist) <= DIST_KEYS:
        raise Refused("%s has a key in its archive that the rules do not know" % name)
    if field(old_dist, "type", str, name) != field(new_dist, "type", str, name):
        raise Refused("the kind of archive of %s changed" % name)
    old_host, old_path = address(old_dist.get("url"), name)
    new_host, new_path = address(new_dist.get("url"), name)
    reference = field(new_dist, "reference", str, name)
    if not SHA_RE.fullmatch(reference):  # the source names the same text, see below
        raise Refused("the reference of %s is not a commit id" % name)
    if new_host != old_host or old_path.rsplit("/", 1)[0] != new_path.rsplit("/", 1)[0]:
        raise Refused("the archive of %s comes from another place than before" % name)
    if new_path.rsplit("/", 1)[1] != reference:
        raise Refused("the archive of %s does not name its commit" % name)
    if "source" in new:
        old_source, new_source = field(old, "source", dict, name), field(new, "source", dict, name)
        if not set(new_source) <= SOURCE_KEYS:
            raise Refused("%s has a key in its source that the rules do not know" % name)
        for key in ("type", "url"):
            if field(old_source, key, str, name) != field(new_source, key, str, name):
                raise Refused("the repository of %s changed" % name)
        if field(new_source, "reference", str, name) != reference:
            raise Refused("the archive and the repository of %s name different commits" % name)


def check_composer_entry(name, old, new):
    for key in (set(old) | set(new)) - COMPOSER_MOVING:
        if key not in old or key not in new or not same(old[key], new[key]):
            raise Refused("'%s' of %s changed" % (key, name))
    extras = [entry.get("extra", {}) for entry in (old, new)]
    if not all(type(extra) in (dict, list) for extra in extras):
        raise Unreadable("'extra' of %s is not a map" % name)
    extras = [without(extra, ("branch-alias",)) if type(extra) is dict else extra or {} for extra in extras]
    if not same(extras[0], extras[1]):
        raise Refused("'extra' of %s changed" % name)
    check_composer_origin(name, old, new)


def check_npm_entry(name, old_version, new_version, old, new):
    # the CI side refuses a link too: such an entry points into the repository and takes nothing from the registry
    if old.get("link") or new.get("link"):
        raise Refused("%s is a link, not a package of the registry" % name)
    for key in (set(old) | set(new)) - NPM_MOVING:
        if key not in old or key not in new or not same(old[key], new[key]):
            raise Refused("'%s' of %s changed" % (key, name))
    short = name.rsplit("/", 1)[-1]
    for entry, version in ((old, old_version), (new, new_version)):
        wanted = "/%s/-/%s-%s.tgz" % (name, short, version)
        if address(entry.get("resolved"), name) != (NPM_REGISTRY_HOST, wanted):
            raise Refused("%s does not come from the registry under its own name and version" % name)
    integrity = field(new, "integrity", str, name)
    if not re.fullmatch(r"sha512-[A-Za-z0-9+/]+={0,2}", integrity) or integrity == old.get("integrity"):
        raise Refused("%s has no new sha512 of its archive" % name)


def compare_sets(lock, base, head):
    """The names of one lock stay, in their sections; yields (node, old, new) of the raised ones."""
    if set(base) != set(head):
        raise Refused("a package is added to or removed from %s" % lock)
    for node in sorted(head):
        old, new = base[node], head[node]
        if old.name != new.name or old.section != new.section:
            raise Refused("%s moved to another section or name in %s" % (new.name, lock))
        if old.version == new.version:
            if not same(old.entry, new.entry):
                raise Refused("%s changed without a new version" % new.name)
            continue
        check_step(new.name, old.version, new.version)
        yield node, old, new


def check_constraints(path, base_text, head_text, keys, names):
    """head differs from base only in the constraint text of raised packages, line by line."""
    base, head = strict_json(base_text, path), strict_json(head_text, path)
    if type(base) is not dict or type(head) is not dict or set(base) != set(head):
        raise Refused("%s changed in more than version text" % path)
    moved = {}
    for key in base:
        if same(base[key], head[key]):
            continue
        if key not in keys or type(base[key]) is not dict or type(head[key]) is not dict \
                or set(base[key]) != set(head[key]):
            raise Refused("%s changed outside the versions of its packages" % path)
        for name, value in head[key].items():
            if value == base[key][name]:
                continue
            if name not in names:
                raise Refused("%s changes the version of %s, which is not raised" % (path, name))
            for text in (base[key][name], value):
                if type(text) is not str or not CONSTRAINT_RE.fullmatch(text):
                    raise Refused("%s has a version of %s that is not a plain constraint" % (path, name))
            moved[name] = True
    before, after = base_text.split("\n"), head_text.split("\n")
    if len(before) != len(after):
        raise Refused("%s changed its lines" % path)
    for old, new in zip(before, after):
        if old == new:
            continue
        rest = [old, new]
        for name in moved:
            pattern = r'("%s"[ \t]*:[ \t]*")[^"\\]*(")' % re.escape(name)
            rest = [re.sub(pattern, r"\1\2", line) for line in rest]
        if rest[0] != rest[1]:
            raise Refused("%s changed in more than version text" % path)


def composer_shape(lock, files):
    base, base_rest = read_composer(lock, files[lock][0])
    head, head_rest = read_composer(lock, files[lock][1])
    version_file = beside(lock, "composer.json")
    # 'plugin-api-version' is the version of the tool that wrote the file; 'content-hash' follows composer.json
    ignored = {"plugin-api-version"} | ({"content-hash"} if version_file in files else set())
    if not same(without(base_rest, ignored), without(head_rest, ignored)):
        raise Refused("%s differs outside the package lists" % lock)
    changes = []
    for node, old, new in compare_sets(lock, base, head):
        check_composer_entry(new.name, old.entry, new.entry)
        changes.append(Change(lock, node, new.name, old.version, new.version, new.published))
    if version_file in files:
        check_constraints(version_file, decode(files[version_file][0], version_file),
                          decode(files[version_file][1], version_file),
                          ("require", "require-dev"), {c.name for c in changes})
    requires = {}
    for name, package in head.items():
        wanted = package.entry.get("require", {})
        if type(wanted) not in (dict, list):
            raise Unreadable("'require' of %s is not a map" % name)
        requires[name] = {other for other in wanted if other in head}
    return changes, requires, head


def npm_resolve(node, name, packages):
    """The node that 'name' means when it is asked for from 'node', or None."""
    parent = node
    while True:
        candidate = (parent + "/" if parent else "") + "node_modules/" + name
        if candidate in packages:
            return candidate
        if not parent:
            return None
        parent = parent[:parent.rfind("/node_modules/")] if "/node_modules/" in parent else ""


def npm_shape(lock, files):
    base, base_rest = read_npm(lock, files[lock][0])
    head, head_rest = read_npm(lock, files[lock][1])
    changes = []
    for node, old, new in compare_sets(lock, base, head):
        check_npm_entry(new.name, old.version, new.version, old.entry, new.entry)
        changes.append(Change(lock, node, new.name, old.version, new.version, None))
    if not same(base_rest["top"], head_rest["top"]):
        raise Refused("%s differs outside its packages" % lock)
    before, after = base_rest["others"], head_rest["others"]
    version_file = beside(lock, "package.json")
    if set(before) != set(after):
        raise Refused("a workspace is added to or removed from %s" % lock)
    for node in before:
        if node == "" and version_file in files:
            continue
        if not same(before[node], after[node]):
            raise Refused("the root or a workspace of %s changed without its package.json" % lock)
    if version_file in files:
        texts = [decode(files[version_file][side], version_file) for side in (0, 1)]
        names = {c.name for c in changes}
        check_constraints(version_file, texts[0], texts[1], NPM_SECTIONS, names)
        # the root of the lock repeats package.json: it must move exactly as package.json did
        manifests = [strict_json(text, version_file) for text in texts]
        roots = [before.get("", {}), after.get("", {})]
        if set(roots[0]) != set(roots[1]):
            raise Refused("the root of %s changed in more than version text" % lock)
        for key in roots[0]:
            if key in NPM_SECTIONS:
                for root, manifest in zip(roots, manifests):
                    if not same(root[key], manifest.get(key)):
                        raise Refused("the root of %s and package.json do not agree" % lock)
            elif not same(roots[0][key], roots[1][key]):
                raise Refused("the root of %s changed in more than version text" % lock)
    requires = {}
    for node, package in head.items():
        requires[node] = set()
        for key in NPM_EDGES:
            wanted = package.entry.get(key, {})
            if type(wanted) is not dict:
                raise Unreadable("'%s' of %s is not a map" % (key, node))
            requires[node].update(filter(None, (npm_resolve(node, name, head) for name in wanted)))
    return changes, requires, head


def go_shape(lock, files):
    sum_path = beside(lock, "go.sum")
    base, base_lines, base_places = read_go_mod(lock, files[lock][0])
    head, head_lines, head_places = read_go_mod(lock, files[lock][1])
    if set(base) != set(head):
        raise Refused("a module is added to or removed from %s" % lock)
    if len(base_lines) != len(head_lines) or set(base_places) != set(head_places):
        raise Refused("%s changed its lines" % lock)
    for number, (old, new) in enumerate(zip(base_lines, head_lines)):
        if old == new:
            continue
        if number not in base_places:
            raise Refused("%s changed outside its require lines" % lock)
        (before, name), (after, other) = base_places[number], head_places[number]
        if name != other or any(before.group(g) != after.group(g) for g in ("head", "gap", "tail")):
            raise Refused("a require line of %s changed in more than its version" % lock)
    changes = [Change(lock, node, new.name, old.version, new.version, None)
               for node, old, new in compare_sets(lock, base, head)]
    if sum_path not in files:
        raise Refused("%s changed without %s" % (lock, sum_path))
    old_sums, new_sums = read_go_sum(sum_path, files[sum_path][0]), read_go_sum(sum_path, files[sum_path][1])
    if any(old_sums[key] != new_sums[key] for key in set(old_sums) & set(new_sums)):
        raise Refused("%s changes the sum of a module version that stays" % sum_path)
    raised = {(c.name, c.new) for c in changes}
    for name, version in raised:
        if (name, version, "") not in new_sums or (name, version, "/go.mod") not in new_sums:
            raise Refused("%s lacks the sums of %s" % (sum_path, name))
    required = {(p.name, p.version) for p in head.values()}
    for name, version, kind in set(new_sums) - set(old_sums):
        if not kind and (name, version) not in required:
            raise Refused("%s adds the sum of a module that go.mod does not require" % sum_path)
    # go.mod does not say which module needs which: nothing comes along with a fixed module
    return changes, {node: set() for node in head}, head


SHAPES = {"composer": composer_shape, "npm": npm_shape, "go": go_shape}


@answers
def check_shape(changed):
    """Shape of a pull request that changes nothing but versions; see the head of this file."""
    files = {}
    for path, status, base, head in changed:
        if status != "modified":
            raise Refused("%s is not a modified file" % path)
        if not is_dependency_file(path) or path in files:
            raise Refused("%s is not a lock or a version file" % path)
        files[path] = (base, head)
    locks = sorted(path for path in files if lock_kind(path))
    used = set(locks) | {beside(lock, VERSION_FILE_NAMES[lock.rsplit("/", 1)[-1]]) for lock in locks}
    if not locks or set(files) - used:
        raise Refused("a version file changed without its lock")
    changes, requires, kept = [], {}, set()
    for lock in locks:
        found, requires[lock], head = SHAPES[lock_kind(lock)](lock, files)
        if not found:
            raise Refused("%s changed but raises no package" % lock)
        changes.extend(found)
        raised = {c.node for c in found}
        kept.update((lock, p.name, p.version) for node, p in head.items() if node not in raised)
    return Shape(sorted(changes, key=lambda c: (c.lock, c.node)), requires, frozenset(kept))


# ------------------------------------------------------------ the CI's line

def one_line(log, prefix, miscount=Refused):
    """The text after 'prefix' of the one line of a job log that starts with it."""
    if type(log) is not str:
        raise Unreadable("the log was not read")
    found = []
    # a carriage return ends a line too: it must not hide a second line behind a harmless start
    for line in re.split(r"\r\n|\r|\n", log):
        line = LOG_STAMP_RE.sub("", line.lstrip("\ufeff"))
        if line.startswith(prefix):
            found.append(line[len(prefix):])
    if len(found) != 1:
        raise miscount("the log holds %d lines '%s', not one" % (len(found), prefix.strip()))
    return found[0]


def triples(value, what):
    if type(value) is not list or not all(
            type(row) is list and len(row) == 3 and all(type(v) is str and v for v in row) for row in value):
        raise Unreadable("%s is not a list of [lock, package, id]" % what)
    return {tuple(row) for row in value}


@answers
def parse_class_line(log):
    text = one_line(log, CLASS_PREFIX)
    if len(text.encode("utf-8", "replace")) > MAX_LINE_BYTES:
        raise Refused("the line of the CI job is too long")
    line = strict_json(text, "the line of the CI job")
    if type(line) is not dict or set(line) != LINE_KEYS or type(line["schema"]) is not int or line["schema"] != 1:
        raise Unreadable("the line of the CI job does not have the known form")
    return line


@answers
def pick_check_run(check_runs, head_sha, app_id):
    """The newest check run of the name, if it is the CI's, of this head, and it succeeded."""
    if type(check_runs) is not list:
        raise Unreadable("the check runs were not read")
    named = []
    for run in check_runs:
        if field(run, "name", str, "a check run") == CHECK_NAME:
            field(run, "id", int, "a check run")
            named.append(run)
    if not named:
        raise Refused("there is no check run '%s'" % CHECK_NAME)
    newest = max(named, key=lambda run: run["id"])
    if type(app_id) is not int or field(newest.get("app"), "id", int, "a check run") != app_id:
        raise Refused("the check run '%s' is not the one of the CI" % CHECK_NAME)
    if field(newest, "head_sha", str, "a check run") != head_sha:
        raise Refused("the check run '%s' is of another commit" % CHECK_NAME)
    if newest.get("status") != "completed" or newest.get("conclusion") != "success":
        raise Refused("the check run '%s' did not succeed" % CHECK_NAME)
    return newest


@answers
def check_workflow_run(check_run, job, run, head_sha):
    """The job behind the check run belongs to the pull request run of ci.yml for this head."""
    if field(job, "id", int, "the job") != field(check_run, "id", int, "the check run"):
        raise Refused("the job is not the one of the check run")
    if field(job, "run_id", int, "the job") != field(run, "id", int, "the workflow run"):
        raise Refused("the workflow run is not the one of the job")
    if field(run, "path", str, "the workflow run") != WORKFLOW_PATH:
        raise Refused("the check run comes from another workflow")
    if field(run, "event", str, "the workflow run") != WORKFLOW_EVENT:
        raise Refused("the check run does not come from a pull request")
    for what, holder in (("the workflow run", run), ("the job", job)):
        if field(holder, "head_sha", str, what) != head_sha:
            raise Refused("%s is of another commit" % what)


@answers
def check_line(line, shape, base_sha, head_sha):
    """The line of the CI is about these two commits and exactly these raises, all of them class A."""
    if not SHA_RE.fullmatch(base_sha or "") or not SHA_RE.fullmatch(head_sha or ""):
        raise Unreadable("a commit id is missing")
    if line.get("base") != base_sha:
        raise Refused("the CI compared with another commit than the head of the main branch")
    if line.get("head") != head_sha:
        raise Refused("the CI judged another commit")
    if line.get("applies") is not True or line.get("verdict") != "auto" or line.get("reasons") != []:
        raise Refused("the CI did not answer 'auto'")
    rows = field(line, "packages", list, "the line of the CI job")
    if len(rows) > MAX_PACKAGES:
        raise Refused("the line of the CI job lists too many packages")
    listed = []
    for row in rows:
        if type(row) is not dict or set(row) != PACKAGE_KEYS:
            raise Unreadable("a package of the line of the CI job does not have the known form")
        if row["class"] != AUTO_CLASS:
            raise Refused("a package is not of the class that is merged unattended")
        listed.append(tuple(field(row, key, str, "a package of the line")
                            for key in ("lock", "node", "name", "from", "to")))
    wanted = [(c.lock, c.node, c.name, c.old, c.new) for c in shape.changes]
    if not wanted or sorted(listed) != sorted(wanted):
        raise Refused("the packages of the CI are not the raised packages")


# ---------------------------------------------------------------------- wait

def moment(value, what):
    if type(value) is not str or not TIME_RE.fullmatch(value):
        raise Unreadable("%s has no time that can be read" % what)
    try:
        return datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        raise Unreadable("%s has no time that can be read" % what)


def states_raise(intent, name, version):
    """The text says '<name> <version>', as words of their own."""
    return re.search(r"(?<![A-Za-z0-9_@./-])%s %s(?![A-Za-z0-9_+-]|\.[A-Za-z0-9])"
                     % (re.escape(name), re.escape(version)), intent) is not None


@answers
def check_wait(shape, line, now, days, intent=None, created=None, edited=None):
    """Every raised version has been public for 'days' days.

    composer: the later of 'published-time' of the lock and 'published' of the CI's line.
    go, npm:  the later of the creation and the last edit of the dependency contract, whose
              intent must name every raised package with its new version.
    """
    if not shape.changes or type(days) is not int or days < 1 or now.tzinfo is None:
        raise Unreadable("the waiting time cannot be judged")
    wait = datetime.timedelta(days=days)
    published = {(row.get("lock"), row.get("node")): row.get("published")
                 for row in field(line, "packages", list, "the line of the CI job") if type(row) is dict}
    for change in shape.changes:
        if lock_kind(change.lock) == "composer":
            what = "the publication of %s" % change.name
            start = max(moment(change.published, what), moment(published.get((change.lock, change.node)), what))
        else:
            if type(intent) is not str or not states_raise(intent, change.name, change.new):
                raise Refused("the dependency contract does not say '%s %s'" % (change.name, change.new))
            start = moment(created, "the dependency contract")
            if edited is not None:
                start = max(start, moment(edited, "the dependency contract"))
        if now - start < wait:
            raise Refused("%s has not waited %d days" % (change.name, days))


# ----------------------------------------------------------------------- fix

@answers
def check_fix(line, shape):
    """The update fixes an advisory, adds none, and raises nothing that the fix does not need."""
    advisories = line.get("advisories")
    if type(advisories) is not dict or set(advisories) != ADVISORY_KEYS:
        raise Unreadable("the line of the CI job has no advisories of the two sides")
    before, fixed, added = (triples(advisories[key], "'%s'" % key) for key in ("before", "fixed", "added"))
    if not fixed:
        raise Refused("the update fixes no advisory")
    if added:
        raise Refused("the update adds an advisory")
    if not fixed <= before:
        raise Refused("an advisory counts as fixed that was not there before")
    raised = {(c.lock, c.name) for c in shape.changes}
    if not {(lock, package) for lock, package, _ in fixed} <= raised:
        raise Refused("an advisory counts as fixed of a package that is not raised")
    # npm: another copy of the fixed package stays at a version that was raised elsewhere in the lock
    fixed_names = {(lock, package) for lock, package, _ in fixed}
    if any((c.lock, c.name) in fixed_names and (c.lock, c.name, c.old) in shape.kept for c in shape.changes):
        raise Refused("a copy of a fixed package stays at the old version")
    for lock in {c.lock for c in shape.changes}:
        names = {package for where, package, _ in fixed if where == lock}
        edges = shape.requires[lock]
        wanted = [c.node for c in shape.changes if c.lock == lock and c.name in names]
        reached = set()
        while wanted:
            node = wanted.pop()
            if node in reached:
                continue
            reached.add(node)
            wanted.extend(edges.get(node, ()))
        for change in shape.changes:
            if change.lock == lock and change.node not in reached:
                raise Refused("%s is raised but no fix needs it" % change.name)


# ----------------------------------------------------------------------- red

@answers
def red_is_covered(log, before, fixed=()):
    """Every pair that makes the audit of the main branch red was known before the update.

    Before the merge: before = 'before' of the CI's line. After it: fixed = its 'fixed' too.
    """
    line = strict_json(one_line(log, PAIRS_PREFIX, miscount=Unreadable), "the line of the audit")
    if type(line) is not dict or set(line) != {"schema", "head", "refused"} \
            or type(line["schema"]) is not int or line["schema"] != 1 \
            or type(line["head"]) is not list or type(line["refused"]) is not list:
        raise Unreadable("the line of the audit does not have the known form")
    red = set()
    for row in line["head"]:
        if type(row) is not list or len(row) != 5 or type(row[4]) is not bool \
                or not all(type(v) is str for v in row[:4]):
            raise Unreadable("a pair of the line of the audit does not have the known form")
        if row[4]:
            red.add(tuple(row[:3]))
    if line["refused"]:
        raise Unreadable("the audit fails for something that is not an advisory")
    if not red:
        raise Refused("the audit is red without an advisory that makes it red")
    known = triples(list(before), "'before'") - triples(list(fixed), "'fixed'")
    if not red <= known:
        raise Refused("the audit is red with an advisory that was not known before")
