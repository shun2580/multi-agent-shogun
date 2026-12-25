#!/usr/bin/env bats
# dark_category.bats — tests for scripts/factory/dark_category.py
#
# The library is loaded by its path and called with made-up rules and files. Nothing is
# read from GitHub and nothing is written. The shipped rules file is only read.
#
# Run: bats tests/factory/dark_category.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    LIB="$REPO/scripts/factory/dark_category.py"
    RULES="$REPO/scripts/factory/dark-rules.yaml"
}

# run_python <program> — the program sees `lib`, `rules` (the shipped rules) and `synthetic` (made-up rules)
run_python() {
    run /usr/bin/python3 -I -c '
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("dark_category", sys.argv[1])
lib = importlib.util.module_from_spec(importlib.util.spec_from_loader("dark_category", loader))
loader.exec_module(lib)
import yaml
rules = yaml.safe_load(open(sys.argv[2], encoding="utf-8"))
synthetic = {
    "products": {
        "demo": {
            "allow": [{"kind": "test", "dir": "tests", "recursive": True, "extensions": ["php"]},
                      {"kind": "doc", "path": "README.md"},
                      {"kind": "doc", "dir": "docs", "recursive": False, "extensions": ["md"]}],
            "deny_paths": ["docs/spec.md"], "deny_names": ["CLAUDE.md"], "deny_dirs": [".claude"],
            "candidate_paths": [{"kind": "config", "dir": "config", "recursive": True, "extensions": ["yml", "json"]},
                                {"kind": "style", "dir": "assets", "recursive": False, "extensions": ["css"]},
                                {"kind": "config", "path": "settings.ini"}],
        },
        "plain": {"allow": [{"kind": "test", "dir": "tests", "recursive": True, "extensions": ["php"]}],
                  "deny_paths": [], "deny_names": [], "deny_dirs": []},
    },
    "categories": [
        {"name": "tests_only", "dark": True, "kinds": ["test"]},
        {"name": "docs_only", "dark": True, "kinds": ["doc"]},
        {"name": "tests_and_docs", "dark": True, "kinds": ["test", "doc"]},
        {"name": "config_only", "dark": False, "kinds": ["config"]},
        {"name": "tests_and_config", "dark": False, "kinds": ["config", "test"]},
        {"name": "look", "dark": False, "kinds": ["style"]},
    ],
}
def files(*names):
    return [{"filename": n, "status": "modified"} for n in names]
'"$1"'
' "$LIB" "$RULES"
    [ "$status" -eq 0 ] || { printf 'status: %s\n%s\n' "$status" "$output"; return 1; }
}

@test "path_kind: the reading of the paths is the one dark-judge always had (a table taken from the reading before it moved)" {
    run_python '
paths = ["tests/Unit/A.php", "tests/a.json", "tests/x/y.md", "tests/x.exe", "tests/", "tests", "README.md", "readme.md",
         "Readme.md", "docs/a.md", "docs/sub/a.md", "docs/a.txt", "docs/spec.md", "DOCS/Spec.md", "docs/decisions.md",
         "docs/simulator-spec.md", "CLAUDE.md", "tests/CLAUDE.md", "docs/AGENTS.md", ".claude/a.md", "tests/.claude/a.php",
         "src/a.php", "app/Models/A.php", "composer.json", ""]
peak = ["test", "test", "test", None, None, None, "doc", None, None, "doc", None, None, None, None, None, None, None, None,
        None, None, None, None, None, "dep", None]
both = {"allow": [{"kind": "doc", "dir": "tests", "recursive": True, "extensions": ["md"]},
                  {"kind": "test", "dir": "tests", "recursive": True, "extensions": ["md"]}],
        "deny_paths": [], "deny_names": [], "deny_dirs": []}
both_expected = [None, None, "test", None, None, None, None, None, None, None, None, None, None, None, None, None, None,
                 "test", None, None, None, None, None, "dep", None]
product = rules["products"]["peak-sim"]
assert [lib.path_kind(p, product) for p in paths] == peak, [lib.path_kind(p, product) for p in paths]
assert [lib.path_kind(p, both) for p in paths] == both_expected
# a candidate path never gives an allow kind, so path_kind does not see it
assert lib.path_kind("config/app.yml", synthetic["products"]["demo"]) is None
assert lib.path_kind("settings.ini", synthetic["products"]["demo"]) is None
assert lib.path_class("config/app.yml", synthetic["products"]["demo"]) == "config"
'
}

@test "categorize: the shipped rules give a name from the rules, with the mark of use, and the fixed marks otherwise" {
    run_python '
lib.check_categories(rules)
named = {frozenset(c["kinds"]): (c["name"], "dark" if c["dark"] else "candidate") for c in rules["categories"]}
assert named, "the shipped rules have no category"
for a, kinds in (("tests/Unit/A.php", {"test"}), ("README.md", {"doc"})):
    assert lib.categorize(rules, "peak-sim", files(a)) == named[frozenset(kinds)], a
assert lib.categorize(rules, "peak-sim", files("tests/Unit/A.php", "README.md")) == named[frozenset({"test", "doc"})]
assert lib.categorize(rules, "peak-sim", files("tests/Unit/A.php", "tests/b/C.json", "docs/a.md")) == named[frozenset({"test", "doc"})]
for names in (["src/a.php"], ["tests/Unit/A.php", "src/a.php"], ["docs/spec.md"], ["CLAUDE.md"], ["tests/.claude/a.php"], []):
    assert lib.categorize(rules, "peak-sim", files(*names)) == ("outside_categories", None), names
assert lib.categorize(rules, "nobody", files("tests/Unit/A.php")) == ("product_not_in_rules", None)
assert lib.categorize(rules, "nobody", []) == ("product_not_in_rules", None)
assert lib.OUTSIDE == "outside_categories" and lib.NOT_IN_RULES == "product_not_in_rules"
'
}

@test "categorize: the names and the marks of use come from the rules, so a category added or renamed needs no change of the code" {
    run_python '
r = synthetic
cases = [
    (["tests/Unit/A.php"], ("tests_only", "dark")),
    (["README.md", "docs/a.md"], ("docs_only", "dark")),
    (["README.md", "tests/a/b.php"], ("tests_and_docs", "dark")),
    (["config/app.yml"], ("config_only", "candidate")),
    (["config/app.yml", "config/sub/x.json", "settings.ini"], ("config_only", "candidate")),
    (["tests/Unit/A.php", "settings.ini"], ("tests_and_config", "candidate")),
    (["assets/site.css"], ("look", "candidate")),
    (["assets/sub/site.css"], ("outside_categories", None)),
    (["config/app.yml", "README.md"], ("outside_categories", None)),
    (["config/app.yml", "src/App.php"], ("outside_categories", None)),
    (["tests/Unit/A.php", "README.md", "config/app.yml"], ("outside_categories", None)),
    (["docs/spec.md", "config/app.yml"], ("outside_categories", None)),
    (["config/CLAUDE.md"], ("outside_categories", None)),
    (["config/.claude/a.yml"], ("outside_categories", None)),
]
for names, expected in cases:
    got = lib.categorize(r, "demo", files(*names))
    assert got == expected, (names, got, expected)
    assert lib.categorize(r, "demo", files(*reversed(names))) == expected, names
    assert lib.categorize(r, "demo", files(*names)) == expected, "not the same twice"
# a product without candidate paths: a candidate kind is nothing for it
assert lib.categorize(r, "plain", files("config/app.yml")) == ("outside_categories", None)
assert lib.categorize(r, "plain", files("tests/a.php")) == ("tests_only", "dark")
# renaming a category changes the name that comes out and nothing else
import copy
renamed = copy.deepcopy(r)
renamed["categories"][0]["name"] = "unit_tests"
assert lib.categorize(renamed, "demo", files("tests/Unit/A.php")) == ("unit_tests", "dark")
# a category whose use is turned off is a candidate for the same files
demoted = copy.deepcopy(r)
demoted["categories"][0]["dark"] = False
assert lib.categorize(demoted, "demo", files("tests/Unit/A.php")) == ("tests_only", "candidate")
# a category taken away: the same files fit no category
smaller = copy.deepcopy(r)
del smaller["categories"][2]
assert lib.categorize(smaller, "demo", files("README.md", "tests/a.php")) == ("outside_categories", None)
smaller["categories"] = []
assert lib.categorize(smaller, "demo", files("tests/a.php")) == ("outside_categories", None)
'
}

@test "categorize: a pull request fits at most one category, so it never fits a used and a candidate one together" {
    run_python '
r = synthetic
# every non-empty set of kinds that the made-up product can give is looked up: at most one category has it
import itertools
kinds = ["test", "doc", "config", "style"]
for size in range(1, 5):
    for combo in itertools.combinations(kinds, size):
        hits = [c for c in r["categories"] if set(c["kinds"]) == set(combo)]
        assert len(hits) <= 1, (combo, hits)
# the check refuses two categories with the same kinds, in whatever order
import copy
twice = copy.deepcopy(r)
twice["categories"].append({"name": "again", "dark": False, "kinds": ["config", "test"]})
try:
    lib.check_categories(twice)
except ValueError:
    pass
else:
    raise SystemExit("two categories with the same kinds were accepted")
'
}

@test "check_categories: every broken form is a ValueError, and categorize raises nothing else" {
    run_python '
import copy
good = synthetic
lib.check_categories(good)
def broken(code):
    r = copy.deepcopy(good)
    exec(code)
    return r
forms = [
    "del r[\"categories\"]", "r[\"categories\"] = None", "r[\"categories\"] = {}", "r[\"categories\"] = \"x\"",
    "r[\"categories\"][0] = \"tests_only\"", "r[\"categories\"][0][\"extra\"] = 1", "del r[\"categories\"][0][\"name\"]",
    "del r[\"categories\"][0][\"dark\"]", "del r[\"categories\"][0][\"kinds\"]",
    "r[\"categories\"][1][\"name\"] = \"tests_only\"", "r[\"categories\"][1][\"name\"] = \"outside_categories\"",
    "r[\"categories\"][1][\"name\"] = \"product_not_in_rules\"", "r[\"categories\"][1][\"name\"] = \"Docs\"",
    "r[\"categories\"][1][\"name\"] = \"\"", "r[\"categories\"][1][\"name\"] = 5", "r[\"categories\"][1][\"name\"] = \"1docs\"",
    "r[\"categories\"][1][\"dark\"] = \"true\"", "r[\"categories\"][1][\"dark\"] = 1", "r[\"categories\"][1][\"dark\"] = None",
    "r[\"categories\"][1][\"kinds\"] = []", "r[\"categories\"][1][\"kinds\"] = \"doc\"", "r[\"categories\"][1][\"kinds\"] = [\"doc\", \"doc\"]",
    "r[\"categories\"][1][\"kinds\"] = [\"nothing\"]", "r[\"categories\"][3][\"kinds\"] = [\"Config\"]",
    "r[\"categories\"][3][\"dark\"] = True",
    "r[\"categories\"][1][\"kinds\"] = [\"test\"]",
    "r[\"products\"][\"demo\"][\"candidate_paths\"] = {}", "r[\"products\"][\"demo\"][\"candidate_paths\"] = []",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"kind\"] = \"test\"",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"kind\"] = \"doc\"",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"kind\"] = \"Config\"",
    "del r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"kind\"]",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"more\"] = 1",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"extensions\"] = [\".yml\"]",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"extensions\"] = []",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"recursive\"] = \"true\"",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"dir\"] = \"config/\"",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][0][\"dir\"] = \"/config\"",
    "r[\"products\"][\"demo\"][\"candidate_paths\"][2][\"path\"] = \"\"",
    "r[\"products\"] = []", "r[\"products\"][\"demo\"] = []",
]
for code in forms:
    r = broken(code)
    try:
        lib.check_categories(r)
    except ValueError:
        pass
    else:
        raise SystemExit("accepted: " + code)
    try:
        lib.categorize(r, "demo", files("tests/a.php"))
    except ValueError:
        pass
    else:
        raise SystemExit("categorize accepted: " + code)
# rules from before the categories
old = {"products": good["products"]}
for call in (lambda: lib.categorize(old, "demo", files("tests/a.php")),
             lambda: lib.categorize(good, "demo", "tests/a.php"),
             lambda: lib.categorize(good, "demo", [{"status": "added"}]),
             lambda: lib.categorize(good, "demo", [{"filename": 7}]),
             lambda: lib.categorize(good, "demo", ["tests/a.php"]),
             lambda: lib.categorize(good, "demo", None),
             lambda: lib.categorize(None, "demo", [])):
    try:
        call()
    except ValueError:
        continue
    raise SystemExit("an unreadable input was accepted")
# a product that is cut down is a ValueError, not a KeyError
cut = copy.deepcopy(good)
del cut["products"]["demo"]["deny_paths"]
try:
    lib.categorize(cut, "demo", files("tests/a.php"))
except ValueError:
    pass
else:
    raise SystemExit("a product without deny_paths was accepted")
'
}

@test "factory-lens: only README.md and docs/*.md are dark, a test and a denied path are outside, and the decision paths are denied" {
    run_python '
product = rules["products"]["factory-lens"]
assert [e["kind"] for e in product["allow"]] == ["doc", "doc"], product["allow"]
docs_only = [c["name"] for c in rules["categories"] if c["dark"] and c["kinds"] == ["doc"]]
assert len(docs_only) == 1
# (a) a document: README.md and docs/<name>.md are dark, in the category of the documents
for a in ("README.md", "docs/guide.md", "docs/usage.md"):
    assert lib.path_kind(a, product) == "doc", a
    assert lib.categorize(rules, "factory-lens", files(a)) == (docs_only[0], "dark"), a
assert lib.categorize(rules, "factory-lens", files("README.md", "docs/guide.md")) == (docs_only[0], "dark")
# (b) code and tests (a Go test lives beside the code), even next to a document, are outside
for names in (["internal/lens/lens.go"], ["internal/lens/lens_test.go"], ["main.go"], ["go.work"], ["scripts/ci/test.sh"],
              ["README.md", "internal/lens/lens_test.go"], ["tests/a_test.go"], ["docs/guide.txt"], ["docs/sub/a.md"]):
    assert lib.categorize(rules, "factory-lens", files(*names)) == ("outside_categories", None), names
# (c) the four paths of the decision and the names that steer an agent are denied, with the case folded
for a in ("docs/spec.md", "DOCS/Spec.md", "docs/review-checklist.md", "docs/design/adr-1.md", "docs/design/a/b.md",
          "schema/a.json", "schema/a/b.md", "docs/CLAUDE.md", "docs/AGENTS.md", ".claude/a.md"):
    assert lib.path_kind(a, product) is None, a
    assert lib.categorize(rules, "factory-lens", files("README.md", a)) == ("outside_categories", None), a
# a directory of the denial stops at any depth, and the denial reads no glob: a literal star would match nothing
assert lib.denied("a/schema/b.md", product) and lib.denied("a/design/b.md", product)
assert not any("*" in item for key in ("deny_paths", "deny_names", "deny_dirs") for item in product[key])
# the other product is untouched by this one
assert lib.path_kind("tests/Unit/A.php", rules["products"]["peak-sim"]) == "test"
'
}

@test "the shipped rules: the categories are well formed, and no used category names a kind that allow does not give" {
    run_python '
lib.check_categories(rules)
# (a dependency file is told by its name, not by an allow entry)
allowed = {entry["kind"] for product in rules["products"].values() for entry in product["allow"]} | {"dep"}
for category in rules["categories"]:
    if category["dark"]:
        assert set(category["kinds"]) <= allowed, category
# the real products have no candidate path yet: nothing but allow gives a kind
assert not any("candidate_paths" in product for product in rules["products"].values())
'
}

@test "the library reads nothing, writes nothing and calls nothing" {
    run /usr/bin/python3 -I -c '
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
imported = set()
for node in ast.walk(tree):
    if isinstance(node, ast.Import):
        imported.update(alias.name for alias in node.names)
    elif isinstance(node, ast.ImportFrom):
        imported.add(node.module)
assert imported == {"re"}, imported
calls = {node.func.id for node in ast.walk(tree) if isinstance(node, ast.Call) and isinstance(node.func, ast.Name)}
assert not calls & {"open", "exec", "eval", "compile", "__import__", "print", "input"}, calls
' "$LIB"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output"; return 1; }
}

@test "the library has no entry point and is not executable" {
    [ ! -x "$LIB" ]
    [ -z "$(head -c2 "$LIB" | grep -F '#!' || true)" ]
}

@test "dep: a dependency file is told by its name, in any directory, and a denied one has no kind" {
    run_python '
product = synthetic["products"]["demo"]
names = ("composer.json", "composer.lock", "go.mod", "go.sum", "package.json", "package-lock.json")
assert set(names) == set(lib.DEP_FILE_NAMES), lib.DEP_FILE_NAMES
for name in names:
    for path in (name, "sub/dir/" + name):
        assert lib.path_kind(path, product) == "dep", path
for path in ("Composer.lock", "composer.lock.bak", "composer_lock", "go.work", "go.work.sum", "yarn.lock",
             "npm-shrinkwrap.json", "composer.lock/x", "xpackage.json"):
    assert lib.path_kind(path, product) is None, path
for path in (".claude/package.json", "a/.CLAUDE/go.mod"):
    assert lib.path_kind(path, product) is None, path
closed = dict(product, deny_paths=["app/composer.lock"], deny_names=["GO.SUM"])
for path in ("app/composer.lock", "go.sum", "x/go.sum"):
    assert lib.path_kind(path, closed) is None, path
'
}

@test "dep: a dependency file that an allow entry gives as a test or a document stays that" {
    run_python '
product = rules["products"]["peak-sim"]
for path in ("tests/composer.json", "tests/fixtures/app/package.json", "tests/a/package-lock.json"):
    assert lib.path_kind(path, product) == "test", path
    assert lib.categorize(rules, "peak-sim", files(path)) == ("tests_only", "dark"), path
    assert lib.categorize(rules, "peak-sim", files(path, "composer.lock")) == (lib.OUTSIDE, None), path
# no entry gives these names there
assert lib.path_kind("tests/composer.lock", product) == "dep"
documents = {"allow": [{"kind": "doc", "path": "go.mod"}], "deny_paths": [], "deny_names": [], "deny_dirs": []}
assert lib.path_kind("go.mod", documents) == "doc"
'
}

@test "dep: only a change of dependency files is deps_only, for every product of the rules, and none lists them" {
    run_python '
assert lib.categorize(rules, "peak-sim", files("composer.lock")) == ("deps_only", "dark")
assert lib.categorize(rules, "peak-sim", files("composer.lock", "composer.json", "fixtures/laravel-app/composer.lock")) == ("deps_only", "dark")
assert lib.categorize(rules, "factory-lens", files("go.mod", "go.sum")) == ("deps_only", "dark")
for names in (("composer.lock", "README.md"), ("composer.lock", "tests/Unit/A.php"), ("composer.lock", "src/a.php")):
    assert lib.categorize(rules, "peak-sim", files(*names)) == (lib.OUTSIDE, None), names
assert not any(e["kind"] == "dep" for p in rules["products"].values() for e in p["allow"])
'
}

@test "dep: a 'dep' entry of the rules of before gives nothing of its own" {
    run_python '
old = {"allow": [{"kind": "dep", "path": "composer.lock"}, {"kind": "dep", "path": "docs/a.lock"},
                 {"kind": "dep", "path": "docs/b.lock"}, {"kind": "doc", "dir": "docs", "recursive": False, "extensions": ["lock"]}],
       "deny_paths": [], "deny_names": [], "deny_dirs": []}
old["allow"].append({"kind": "dep", "path": "only.lock"})
assert lib.path_kind("composer.lock", old) == "dep"
assert lib.path_kind("docs/a.lock", old) == "doc"
assert lib.path_kind("only.lock", old) is None
assert lib.path_kind("docs/b.lock", dict(old, allow=old["allow"][:3])) is None
'
}

@test "dep: a used category with 'dep' has no other kind" {
    run_python '
import copy
r = copy.deepcopy(synthetic)
r["categories"].append({"name": "deps_only", "dark": True, "kinds": ["dep"]})
lib.check_categories(r)
r["categories"].append({"name": "deps_and_docs", "dark": True, "kinds": ["dep", "doc"]})
try:
    lib.check_categories(r)
except ValueError:
    pass
else:
    raise SystemExit("a used category that mixes dep was accepted")
'
}

@test "dep: a product that only 'product_traits' names is read for a change of dependency files and for no other" {
    run_python '
import copy
r = copy.deepcopy(synthetic)
r["categories"].append({"name": "deps_only", "dark": True, "kinds": ["dep"]})
r["product_traits"] = {"demo": {}, "listed-nowhere": {}}
assert lib.dependency_product(r, "demo") is r["products"]["demo"]
assert lib.dependency_product(r, "listed-nowhere") == {"allow": [], "deny_paths": [], "deny_names": [], "deny_dirs": []}
assert lib.dependency_product(r, "nobody") is None
assert lib.categorize(r, "listed-nowhere", files("composer.lock", "a/go.sum")) == ("deps_only", "dark")
# nothing of the tests and documents: the same answer as for an unknown product
for names in (("tests/Unit/A.php",), ("README.md",), ("composer.lock", "README.md"), ("src/a.php",), ()):
    assert lib.categorize(r, "listed-nowhere", files(*names)) == (lib.NOT_IN_RULES, None), names
assert lib.categorize(r, "nobody", files("composer.lock")) == (lib.NOT_IN_RULES, None)
del r["product_traits"]
assert lib.categorize(r, "listed-nowhere", files("composer.lock")) == (lib.NOT_IN_RULES, None)
'
}
