#!/usr/bin/env bats
# dep_update.bats — tests for scripts/factory/dep_update.py
#
# The library is loaded by its path and called with made-up files, lines and logs. Nothing is read
# from GitHub, nothing is written outside the temporary directory of the test.
# The cases of the "versions and lock only" check are in dep_shape_cases.yaml, which the reader of
# the product CI reads too.
#
# Run: bats tests/factory/dep_update.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    LIB="$REPO/scripts/factory/dep_update.py"
    CASES="$REPO/tests/factory/dep_shape_cases.yaml"
    HARNESS="$BATS_TEST_TMPDIR/harness.py"
    cat > "$HARNESS" <<'PYTHON'
import copy, datetime, importlib.machinery, importlib.util, json, sys, yaml

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("dep_update", sys.argv[1])
lib = importlib.util.module_from_spec(importlib.util.spec_from_loader("dep_update", loader))
loader.exec_module(lib)
TABLE = yaml.safe_load(open(sys.argv[2], encoding="utf-8"))
CASES = {case["name"]: case for case in TABLE["cases"]}


def apply(files, edits):
    for path, pairs in edits.items():
        for old, new in pairs:
            assert old in files[path], (path, old)
            files[path] = files[path].replace(old, new)


def sides(case):
    base = dict(TABLE["bases"][case["base"]])
    apply(base, case.get("base_edit", {}))
    head = dict(base)
    apply(head, case.get("edit", {}))
    head.update(case.get("add", {}))
    for path in case.get("remove", []):
        del head[path]
    return base, head


def changed(base, head):
    rows = []
    for path in sorted(set(base) | set(head)):
        if base.get(path) == head.get(path):
            continue
        status = "added" if path not in base else "removed" if path not in head else "modified"
        rows.append((path, status) + tuple(None if side.get(path) is None else side[path].encode()
                                           for side in (base, head)))
    return rows


def shape_of(name, edit=None):
    base, head = sides(CASES[name])
    if edit:
        apply(head, edit)
    return lib.check_shape(changed(base, head))


def ok(function):
    return function()


def refused(function, words, unreadable=False):
    try:
        function()
    except lib.Refused as error:
        assert words in str(error), "another reason: %s" % error
        assert isinstance(error, lib.Unreadable) is unreadable, "unreadable is not %s: %s" % (unreadable, error)
        return
    raise AssertionError("not refused (wanted: %s)" % words)


def rows(shape):
    return [[c.lock, c.node, c.name, c.old, c.new] for c in shape.changes]


# ---- the line of the CI
BASE_SHA, HEAD_SHA, APP = "a" * 40, "b" * 40, 4242
PUBLISHED = "2026-01-01T00:00:00+00:00"


def line_for(shape, fixed=None, **more):
    packages = [{"lock": c.lock, "node": c.node, "name": c.name, "from": c.old, "to": c.new, "class": "A",
                 "reason": "", "published": c.published or PUBLISHED} for c in shape.changes]
    if fixed is None:
        fixed = [[c.lock, c.name, "ADV-1"] for c in shape.changes]
    line = {"schema": 1, "base": BASE_SHA, "head": HEAD_SHA, "applies": True, "verdict": "auto", "reasons": [],
            "packages": packages, "advisories": {"before": list(fixed), "fixed": list(fixed), "added": []}}
    line.update(more)
    return line


def log_of(*lines, prefix="dependency-class: "):
    out = ["2026-01-01T00:00:00.0000000Z ##[group]Run scripts/ci/dependency-class.sh"]
    out += ["2026-01-01T00:00:01.0000000Z %s%s" % (prefix, json.dumps(line)) for line in lines]
    return "\n".join(out + ["2026-01-01T00:00:02.0000000Z done", ""])


def check_run(**more):
    run = {"id": 100, "name": "dependency-class", "app": {"id": APP}, "head_sha": HEAD_SHA,
           "status": "completed", "conclusion": "success"}
    run.update(more)
    return run


def job(**more):
    value = {"id": 100, "run_id": 900, "head_sha": HEAD_SHA}
    value.update(more)
    return value


def workflow_run(**more):
    run = {"id": 900, "path": ".github/workflows/ci.yml", "event": "pull_request", "head_sha": HEAD_SHA}
    run.update(more)
    return run


def now(text="2026-03-01T00:00:00+00:00"):
    return datetime.datetime.fromisoformat(text)
PYTHON
}

# py <program> — the program sees what the harness defines
py() {
    run /usr/bin/python3 -I -c 'import sys; exec(open(sys.argv.pop(), encoding="utf-8").read()); exec(sys.argv.pop(3))' \
        "$LIB" "$CASES" "$1" "$HARNESS"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# owner_group <group> <name=words[!]>... — every case of the group, no more and no less, is refused with these words;
# a '!' at the end of the words: refused because it cannot be read
owner_group() {
    local group="$1"
    shift
    py "
wanted = dict(item.split('=', 1) for item in '''$(printf '%s\n' "$@")'''.strip().split('\n'))
names = {c['name'] for c in TABLE['cases'] if c['group'] == '$group'}
assert names == set(wanted), 'the cases of the group and the tests differ: %s' % sorted(names ^ set(wanted))
bad = []
for name, words in sorted(wanted.items()):
    assert CASES[name]['expect'] == 'owner', name
    try:
        refused(lambda: shape_of(name), words.rstrip('!'), words.endswith('!'))
    except AssertionError as error:
        bad.append('%s: %s' % (name, error))
assert not bad, '\n'.join(bad)
"
}

# ------------------------------------------------------------------- shape

@test "shape ok: patch and minor raises of the three kinds of lock, with and without the version file text" {
    py '
names = [c["name"] for c in TABLE["cases"] if c["expect"] == "ok"]
assert names == [c["name"] for c in TABLE["cases"] if c["group"] == "ok"] and len(names) >= 10
for name in names:
    shape = ok(lambda: shape_of(name))
    wanted = sorted(CASES[name]["changes"], key=lambda r: (r[0], r[1]))
    assert rows(shape) == wanted, (name, rows(shape))
'
}

@test "shape owner 1: another file, or a version file or go.sum that moved alone" {
    owner_group other_file \
        "other_file_added=src/Extra.php is not a modified file" \
        "other_file_modified=README.md is not a lock or a version file" \
        "other_file_version_file_alone=a version file changed without its lock" \
        "other_file_go_sum_alone=a version file changed without its lock" \
        "other_file_lock_removed=composer.lock is not a modified file" \
        "other_file_lock_added=app/composer.lock is not a modified file" \
        "other_file_composer_json_of_another_directory=a version file changed without its lock"
}

@test "shape owner 2: scripts, config, replace, toolchain, overrides and other settings" {
    owner_group settings \
        "settings_composer_scripts=composer.json changed outside the versions" \
        "settings_composer_config=composer.json changed outside the versions" \
        "settings_composer_constraint_is_an_address=not a plain constraint" \
        "settings_composer_platform_requirement=changes the version of php, which is not raised" \
        "settings_composer_lock_outside_packages=composer.lock differs outside the package lists" \
        "settings_composer_content_hash_alone=composer.lock differs outside the package lists" \
        "settings_go_replace=go.mod changed its lines" \
        "settings_go_toolchain=go.mod changed its lines" \
        "settings_go_directive=go.mod changed outside its require lines" \
        "settings_npm_overrides=package.json changed in more than version text" \
        "settings_npm_lock_outside_packages=package-lock.json differs outside its packages" \
        "settings_npm_root_key_added=the root of package-lock.json changed in more than version text" \
        "settings_npm_root_value_changed=the root of package-lock.json changed in more than version text" \
        "settings_npm_scripts=package.json changed outside the versions" \
        "settings_composer_manifest_package_added=composer.json changed outside the versions" \
        "settings_composer_lock_root_key_added=composer.lock differs outside the package lists" \
        "settings_composer_replace_added='replace' of acme/http changed" \
        "settings_npm_workspace_changed_with_manifest=the root or a workspace of package-lock.json changed"
}

@test "shape owner 3: a package appears or disappears" {
    owner_group set_changed \
        "set_changed_composer_added=a package is added to or removed from composer.lock" \
        "set_changed_composer_replaced=a package is added to or removed from composer.lock" \
        "set_changed_go_added=a module is added to or removed from go.mod" \
        "set_changed_go_removed=a module is added to or removed from go.mod" \
        "set_changed_go_module_path=a module is added to or removed from go.mod" \
        "set_changed_npm_node_added=a package is added to or removed from package-lock.json" \
        "set_changed_npm_workspace_added=a workspace is added to or removed from package-lock.json"
}

@test "shape owner 4: a major step, a minor step of 0.x, a step down, a version that is not N.N.N" {
    owner_group step \
        "step_composer_major=acme/http is raised by a major step" \
        "step_composer_minor_of_zero=acme/log is raised by a major step" \
        "step_composer_down=acme/http is not raised" \
        "step_composer_dated=not of the form N.N.N" \
        "step_composer_prerelease=not of the form N.N.N" \
        "step_go_minor_of_zero=example.test/net is raised by a major step" \
        "step_go_pseudo_version=not of the form N.N.N" \
        "step_npm_major=sub is raised by a major step" \
        "step_composer_v_dropped=not of the form N.N.N"
}

@test "shape owner 5: the version stays and the content changes" {
    owner_group same_version \
        "same_version_composer_other_commit=acme/http changed without a new version" \
        "same_version_go_hash=changes the sum of a module version that stays" \
        "same_version_go_new_version_without_hash=go.mod changed without go.sum" \
        "same_version_go_sum_lacks_new_version=go.sum lacks the sums of example.test/net" \
        "same_version_go_sum_of_another_module=adds the sum of a module that go.mod does not require" \
        "same_version_npm_integrity=tool changed without a new version" \
        "same_version_go_sum_lacks_go_mod_hash=lacks the sums of example.test/net"
}

@test "shape owner 6: where a package comes from, its kind, what it loads and runs" {
    owner_group origin \
        "origin_composer_dist_host=comes from another place than before" \
        "origin_composer_dist_other_repository=comes from another place than before" \
        "origin_composer_source_url=the repository of acme/http changed" \
        "origin_composer_type_plugin='type' of acme/http changed" \
        "origin_composer_autoload='autoload' of acme/http changed" \
        "origin_composer_bin='bin' of acme/phar changed" \
        "origin_composer_extra='extra' of acme/http changed" \
        "origin_composer_dist_not_the_commit=the archive of acme/http does not name its commit" \
        "origin_composer_source_commit=name different commits" \
        "origin_composer_source_gone=the source of acme/http appeared or disappeared" \
        "origin_composer_dist_mirrors=has a key in its archive that the rules do not know" \
        "origin_composer_dist_type=the kind of archive of acme/http changed" \
        "origin_composer_source_mirrors=has a key in its source that the rules do not know" \
        "origin_npm_integrity_stays=sub has no new sha512" \
        "origin_npm_integrity_weaker=sub has no new sha512" \
        "origin_npm_resolved_host=sub does not come from the registry" \
        "origin_npm_install_script='hasInstallScript' of sub changed" \
        "origin_npm_bin='bin' of tool changed" \
        "origin_npm_link=sub is a link" \
        "origin_npm_has_shrinkwrap='hasShrinkwrap' of sub changed" \
        "origin_npm_resolved_other_package=does not come from the registry under its own name and version" \
        "origin_composer_dist_query=is not a plain https address" \
        "origin_composer_notification_url='notification-url' of acme/http changed"
}

@test "shape owner 7: a package moves to another section" {
    owner_group section \
        "section_composer_moved_entry=acme/dev-only moved to another section" \
        "section_go_indirect=a require line of go.mod changed in more than its version" \
        "section_npm_dev_flag=sub moved to another section"
}

@test "shape owner 8: broken text, the same key twice, a form that is not known" {
    owner_group unreadable \
        "unreadable_composer_broken_json=composer.lock is not strict JSON!" \
        "unreadable_composer_duplicate_key=composer.lock is not strict JSON!" \
        "unreadable_composer_package_twice=composer.lock lists a package twice!" \
        "unreadable_composer_json_duplicate_key=composer.json is not strict JSON!" \
        "unreadable_npm_lockfile_version=not a lock file of version 3!" \
        "unreadable_go_mod_twice=requires a module twice!" \
        "unreadable_go_sum_twice=names a module version twice!" \
        "unreadable_composer_dist_without_type=the field 'type' is missing!" \
        "unreadable_npm_dependencies_list=is not a map!" \
        "unreadable_composer_nan=composer.lock is not strict JSON!"
}

@test "shape: a content that was not read, and a lock that moved without raising a package, are refused" {
    py '
base, head = sides(CASES["composer_lock_patch"])
refused(lambda: lib.check_shape([("composer.lock", "modified", base["composer.lock"].encode(), None)]),
        "composer.lock was not read", unreadable=True)
refused(lambda: lib.check_shape([]), "a version file changed without its lock")
moved = base["composer.lock"].replace("2.6.0", "2.7.0").encode()
refused(lambda: lib.check_shape([("composer.lock", "modified", base["composer.lock"].encode(), moved)]),
        "raises no package")
twice = [("composer.lock", "modified", base["composer.lock"].encode(), head["composer.lock"].encode())] * 2
refused(lambda: lib.check_shape(twice), "is not a lock or a version file")
'
}

@test "shape: a lock in a directory is read with its own version file, and two locks are read together" {
    py '
base, head = sides(CASES["composer_manifest_constraint_text"])
a = {"app/" + k: v for k, v in base.items()}
b = {"app/" + k: v for k, v in head.items()}
go_base, go_head = sides(CASES["go_patch"])
a.update(go_base); b.update(go_head)
shape = ok(lambda: lib.check_shape(changed(a, b)))
assert [r[0] for r in rows(shape)] == ["app/composer.lock", "go.mod"], rows(shape)
# the version file of another directory is not the neighbour of the lock
c, d = dict(go_base), dict(go_head)
c["app/go.sum"] = c.pop("go.sum"); d["app/go.sum"] = d.pop("go.sum")
refused(lambda: lib.check_shape(changed(c, d)), "a version file changed without its lock")
'
}

@test "shape: the version file may not say more than the raised versions" {
    py '
# the root of the lock must repeat package.json
refused(lambda: shape_of("npm_manifest_range_text", edit={"package-lock.json": [["\"tool\": \"^3.2.0\"", "\"tool\": \"^3.9.0\""]]}),
        "package.json do not agree")
# without package.json the root of the lock stays
refused(lambda: shape_of("npm_patch_scoped", edit={"package-lock.json": [["\"tool\": \"^3.1.0\"", "\"tool\": \"^3.1.1\""]]}),
        "changed without its package.json")
# the same JSON written in other lines
refused(lambda: shape_of("composer_manifest_constraint_text", edit={"composer.json": [["\"config\"", "\n    \"config\""]]}),
        "composer.json changed its lines")
refused(lambda: shape_of("composer_manifest_constraint_text", edit={"composer.json": [["\"autoload\": {", "\"autoload\":  {"]]}),
        "composer.json changed in more than version text")
# a long text is judged at once
refused(lambda: shape_of("composer_manifest_constraint_text", edit={"composer.json": [["^1.3", "1" * 5000 + "a"]]}),
        "not a plain constraint")
'
}

@test "shape: a composer reference that is not a commit id is refused, also when the address names it" {
    py '
commit = "aaa124" + "0" * 34
for other in ("main", commit[:12], commit.upper(), commit + "0"):
    refused(lambda: shape_of("composer_lock_patch", edit={"composer.lock": [[commit, other]]}),
            "the reference of acme/http is not a commit id")
'
}

@test "shape: requires of the head, for the three kinds" {
    py '
assert shape_of("composer_lock_minor_with_dependency").requires["composer.lock"]["acme/http"] == {"acme/log"}
npm = shape_of("npm_nested_copy").requires["package-lock.json"]
assert npm["node_modules/tool"] == {"node_modules/tool/node_modules/sub"}, npm
assert npm["node_modules/@scope/left"] == {"node_modules/sub"}, npm
assert not any(shape_of("go_patch").requires["go.mod"].values())
'
}

@test "read_lock: the packages and versions of each kind" {
    py '
base = {name: {p: t.encode() for p, t in files.items()} for name, files in TABLE["bases"].items()}
got = {n: p.version for n, p in lib.read_lock("x/composer.lock", base["composer"]["composer.lock"]).items()}
assert got == {"acme/http": "1.2.3", "acme/log": "0.3.1", "acme/phar": "1.0.0", "acme/unit": "v2.0.0"}, got
got = {n: p.version for n, p in lib.read_lock("go.mod", base["go"]["go.mod"]).items()}
assert got == {"example.test/net": "v0.1.0", "example.test/text": "v1.2.0", "example.test/uuid": "v1.6.0"}, got
got = {n: p.version for n, p in lib.read_lock("package-lock.json", base["npm"]["package-lock.json"]).items()}
assert got["node_modules/tool/node_modules/sub"] == "1.0.0" and len(got) == 4, got
refused(lambda: lib.read_lock("yarn.lock", b""), "not a lock file that is known", unreadable=True)
assert lib.lock_kind("a/go.mod") == "go" and lib.lock_kind("go.sum") is None
assert lib.is_dependency_file("a/go.sum") and not lib.is_dependency_file("a/composer.lock.bak")
'
}

# ------------------------------------------------------------------- the line of the CI

@test "line ok: the one line, the check run of this head and the list of the raised packages" {
    py '
shape = shape_of("composer_lock_minor_with_dependency")
line = ok(lambda: lib.parse_class_line(log_of(line_for(shape))))
ok(lambda: lib.check_line(line, shape, BASE_SHA, HEAD_SHA))
older = check_run(id=50, conclusion="failure")
picked = ok(lambda: lib.pick_check_run([older, check_run(), check_run(id=10, name="ci")], HEAD_SHA, APP))
assert picked["id"] == 100
ok(lambda: lib.check_workflow_run(picked, job(), workflow_run(), HEAD_SHA))
'
}

@test "line: a package is missing from the list" {
    py '
shape = shape_of("composer_lock_minor_with_dependency")
line = line_for(shape); del line["packages"][1]
refused(lambda: lib.check_line(line, shape, BASE_SHA, HEAD_SHA), "are not the raised packages")
'
}

@test "line: the list has one package too many, or one twice" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape); line["packages"].append(dict(line["packages"][0], name="acme/other", node="acme/other"))
refused(lambda: lib.check_line(line, shape, BASE_SHA, HEAD_SHA), "are not the raised packages")
line = line_for(shape); line["packages"].append(dict(line["packages"][0]))
refused(lambda: lib.check_line(line, shape, BASE_SHA, HEAD_SHA), "are not the raised packages")
'
}

@test "line: a version, a node or a lock of the list differs" {
    py '
shape = shape_of("composer_lock_patch")
for key in ("lock", "node", "name", "from", "to"):
    line = line_for(shape); line["packages"][0][key] += "x"
    refused(lambda: lib.check_line(line, shape, BASE_SHA, HEAD_SHA), "are not the raised packages")
'
}

@test "line: two lines in the log, also one hidden behind a carriage return" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape)
refused(lambda: lib.parse_class_line(log_of(line, line)), "2 lines")
hidden = log_of(line) + "| harmless\rdependency-class: " + json.dumps(line) + "\n"
refused(lambda: lib.parse_class_line(hidden), "2 lines")
'
}

@test "line: no line in the log, a prefixed line of a container does not count, an unread log" {
    py '
shape = shape_of("composer_lock_patch")
refused(lambda: lib.parse_class_line(log_of()), "0 lines")
refused(lambda: lib.parse_class_line(log_of(line_for(shape), prefix="| dependency-class: ")), "0 lines")
both = log_of(line_for(shape)) + "| dependency-class: {\"verdict\": \"auto\"}\n"
assert ok(lambda: lib.parse_class_line(both))["head"] == HEAD_SHA
refused(lambda: lib.parse_class_line(None), "was not read", unreadable=True)
'
}

@test "line: a line that is broken, has another form or is too long" {
    py '
shape = shape_of("composer_lock_patch")
refused(lambda: lib.parse_class_line("dependency-class: {\n"), "not strict JSON", unreadable=True)
refused(lambda: lib.parse_class_line("dependency-class: {\"schema\": 1, \"schema\": 1}\n"), "not strict JSON", unreadable=True)
for bad in (line_for(shape, schema=2), line_for(shape, schema=True), line_for(shape, extra=1)):
    refused(lambda: lib.parse_class_line(log_of(bad)), "known form", unreadable=True)
refused(lambda: lib.parse_class_line(log_of(line_for(shape, reasons=["x" * 32000]))), "too long")
row = line_for(shape); row["packages"][0]["more"] = 1
refused(lambda: lib.check_line(row, shape, BASE_SHA, HEAD_SHA), "known form", unreadable=True)
many = line_for(shape); many["packages"] = many["packages"] * 101
refused(lambda: lib.check_line(many, shape, BASE_SHA, HEAD_SHA), "too many packages")
'
}

@test "line: the verdict is not auto, a reason is given, a class is not A, it does not apply" {
    py '
shape = shape_of("composer_lock_patch")
for line in (line_for(shape, verdict="owner"), line_for(shape, reasons=["timeout"]), line_for(shape, applies=False),
             line_for(shape, applies=1)):
    refused(lambda: lib.check_line(line, shape, BASE_SHA, HEAD_SHA), "did not answer")
line = line_for(shape); line["packages"][0]["class"] = "owner"
refused(lambda: lib.check_line(line, shape, BASE_SHA, HEAD_SHA), "not of the class")
'
}

@test "line: an old main" {
    py '
shape = shape_of("composer_lock_patch")
refused(lambda: lib.check_line(line_for(shape), shape, "c" * 40, HEAD_SHA), "another commit than the head of the main")
refused(lambda: lib.check_line(line_for(shape), shape, None, HEAD_SHA), "commit id is missing", unreadable=True)
'
}

@test "line: another head, in the line, the check run, the job or the workflow run" {
    py '
shape = shape_of("composer_lock_patch")
refused(lambda: lib.check_line(line_for(shape), shape, BASE_SHA, "c" * 40), "judged another commit")
refused(lambda: lib.pick_check_run([check_run(head_sha="c" * 40)], HEAD_SHA, APP), "of another commit")
refused(lambda: lib.check_workflow_run(check_run(), job(head_sha="c" * 40), workflow_run(), HEAD_SHA), "the job is of another commit")
refused(lambda: lib.check_workflow_run(check_run(), job(), workflow_run(head_sha="c" * 40), HEAD_SHA),
        "the workflow run is of another commit")
'
}

@test "line: a check run of another app, also when an older one of the CI is there" {
    py '
refused(lambda: lib.pick_check_run([check_run(app={"id": 1})], HEAD_SHA, APP), "not the one of the CI")
refused(lambda: lib.pick_check_run([check_run(), check_run(id=200, app={"id": 1})], HEAD_SHA, APP), "not the one of the CI")
refused(lambda: lib.pick_check_run([check_run()], HEAD_SHA, None), "not the one of the CI")
'
}

@test "line: no check run of the name, one that did not succeed, a newer one that failed" {
    py '
refused(lambda: lib.pick_check_run([check_run(name="ci")], HEAD_SHA, APP), "no check run")
refused(lambda: lib.pick_check_run([check_run(conclusion="skipped")], HEAD_SHA, APP), "did not succeed")
refused(lambda: lib.pick_check_run([check_run(status="in_progress")], HEAD_SHA, APP), "did not succeed")
refused(lambda: lib.pick_check_run([check_run(), check_run(id=200, conclusion="failure")], HEAD_SHA, APP), "did not succeed")
refused(lambda: lib.pick_check_run(None, HEAD_SHA, APP), "were not read", unreadable=True)
'
}

@test "line: a run of another workflow" {
    py '
for path in (".github/workflows/other.yml", ".github/workflows/ci.yml@refs/pull/1/merge"):
    refused(lambda: lib.check_workflow_run(check_run(), job(), workflow_run(path=path), HEAD_SHA), "another workflow")
'
}

@test "line: a push run, a job of another check run, a run of another job" {
    py '
refused(lambda: lib.check_workflow_run(check_run(), job(), workflow_run(event="push"), HEAD_SHA), "not come from a pull request")
refused(lambda: lib.check_workflow_run(check_run(), job(id=101), workflow_run(), HEAD_SHA), "not the one of the check run")
refused(lambda: lib.check_workflow_run(check_run(), job(), workflow_run(id=901), HEAD_SHA), "not the one of the job")
'
}

# ------------------------------------------------------------------- wait

# the dependency contract of the go case
GO='shape = shape_of("go_patch"); line = line_for(shape); INTENT = "raise example.test/net v0.1.1 to fix GHSA"'

@test "wait: 2.9 days is not enough, 3.0 days is" {
    py "$GO"'
def judge(at):
    return lambda: lib.check_wait(shape, line, now(at), 3, INTENT, "2026-02-01T00:00:00Z", None)
refused(judge("2026-02-03T21:36:00+00:00"), "has not waited 3 days")
ok(judge("2026-02-04T00:00:00+00:00"))
'
}

@test "wait: composer takes the later of the time of the lock and of the line" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape)
ok(lambda: lib.check_wait(shape, line, now("2026-01-05T00:00:00+00:00"), 3))
line["packages"][0]["published"] = "2026-02-27T00:00:00+00:00"
refused(lambda: lib.check_wait(shape, line, now(), 3), "has not waited 3 days")
newer = shape_of("composer_lock_patch", edit={"composer.lock": [["2026-01-01T00:00:00+00:00", "2026-02-27T00:00:00+00:00"]]})
refused(lambda: lib.check_wait(newer, line_for(shape), now(), 3), "has not waited 3 days")
'
}

@test "wait: an edit of the contract after it was filed counts from the edit" {
    py "$GO"'
ok(lambda: lib.check_wait(shape, line, now(), 3, INTENT, "2026-02-01T00:00:00Z", "2026-02-02T00:00:00Z"))
refused(lambda: lib.check_wait(shape, line, now(), 3, INTENT, "2026-02-01T00:00:00Z", "2026-02-27T00:00:00Z"),
        "has not waited 3 days")
'
}

@test "wait: a time that is missing or cannot be read" {
    py "$GO"'
refused(lambda: lib.check_wait(shape, line, now(), 3, INTENT, None, None), "no time that can be read", unreadable=True)
refused(lambda: lib.check_wait(shape, line, now(), 3, INTENT, "2026-02-01T00:00:00Z", "yesterday"),
        "no time that can be read", unreadable=True)
composer = shape_of("composer_lock_patch")
bare = line_for(composer); bare["packages"][0]["published"] = None
refused(lambda: lib.check_wait(composer, bare, now(), 3), "no time that can be read", unreadable=True)
missing = shape_of("composer_lock_patch", edit={"composer.lock": [["\"published-time\": \"2026-01-01T00:00:00+00:00\"", "\"homepage\": \"\""]]})
refused(lambda: lib.check_wait(missing, line_for(composer), now(), 3), "no time that can be read", unreadable=True)
zoneless = shape_of("composer_lock_patch", edit={"composer.lock": [["2026-01-01T00:00:00+00:00", "2026-01-01T00:00:00"]]})
refused(lambda: lib.check_wait(zoneless, line_for(composer), now(), 3), "no time that can be read", unreadable=True)
refused(lambda: lib.check_wait(composer, line_for(composer), datetime.datetime(2026, 3, 1), 3), "cannot be judged", unreadable=True)
refused(lambda: lib.check_wait(composer, line_for(composer), now(), 0), "cannot be judged", unreadable=True)
'
}

@test "wait: go and npm need every raised package with its new version in the intent" {
    py '
shape = shape_of("go_minor_indirect_and_single_line")
line = line_for(shape)
def judge(intent):
    return lambda: lib.check_wait(shape, line, now(), 3, intent, "2026-02-01T00:00:00Z", None)
ok(judge("raise example.test/text v1.3.0 and example.test/uuid v1.6.1."))
for intent in ("raise example.test/text v1.3.0",
               "raise example.test/text v1.3.0 and example.test/uuid v1.6.10",
               "raise example.test/text v1.3.0 and example.test/uuid v1.6.1-rc1",
               "raise example.test/text v1.3.0 and forked.example.test/uuid v1.6.1",
               "raise example.test/text v1.3.0 and example.test/uuid to v1.6.1", None):
    refused(judge(intent), "does not say")
'
}

# ------------------------------------------------------------------- advisories

@test "adv ok: one pair goes away and others are left, whatever their weight" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape, fixed=[["composer.lock", "acme/http", "ADV-1"]])
line["advisories"]["before"] += [["composer.lock", "acme/http", "ADV-2"], ["composer.lock", "acme/log", "LOW-1"]]
ok(lambda: lib.check_fix(line, shape))
# a development package alone
dev = shape_of("composer_version_with_v")
ok(lambda: lib.check_fix(line_for(dev, fixed=[["composer.lock", "acme/unit", "ADV-DEV"]]), dev))
'
}

@test "adv ok: a package that the fixed one needs comes along" {
    py '
shape = shape_of("composer_lock_minor_with_dependency")
ok(lambda: lib.check_fix(line_for(shape, fixed=[["composer.lock", "acme/http", "ADV-1"]]), shape))
'
}

@test "adv owner: nothing goes away" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape, fixed=[])
line["advisories"]["before"] = [["composer.lock", "acme/http", "ADV-1"]]
refused(lambda: lib.check_fix(line, shape), "fixes no advisory")
'
}

@test "adv owner: a pair is added" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape)
line["advisories"]["added"] = [["composer.lock", "acme/http", "ADV-9"]]
refused(lambda: lib.check_fix(line, shape), "adds an advisory")
'
}

@test "adv ok: the same advisory left in another lock does not stop the fix" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape)
line["advisories"]["before"].append(["app/composer.lock", "acme/http", "ADV-1"])
ok(lambda: lib.check_fix(line, shape))
'
}

@test "adv owner: npm, a copy of the fixed package stays at the old version in the same lock" {
    py '
# two copies of sub at one version; the update raises only one of them
base, head = sides(CASES["npm_nested_copy"])
for side in (base, head):
    apply(side, {"package-lock.json": [["\"node_modules/sub\": {",
        "\"node_modules/other/node_modules/sub\": {\"version\": \"1.0.0\"}, \"node_modules/sub\": {"]]})
shape = ok(lambda: lib.check_shape(changed(base, head)))
line = line_for(shape, fixed=[["package-lock.json", "sub", "ADV-1"]])
refused(lambda: lib.check_fix(line, shape), "stays at the old version")
# a copy at another version (node_modules/sub is 2.0.0) does not stop it
alone = shape_of("npm_nested_copy")
ok(lambda: lib.check_fix(line_for(alone, fixed=[["package-lock.json", "sub", "ADV-1"]]), alone))
'
}

@test "adv owner: a fixed pair that is also added" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape)
line["advisories"]["added"] = list(line["advisories"]["fixed"])
refused(lambda: lib.check_fix(line, shape), "adds an advisory")
'
}

@test "adv owner: the audit gave no pairs of the two sides" {
    py '
shape = shape_of("composer_lock_patch")
for bad in (None, {}, {"before": [], "fixed": []}):
    refused(lambda: lib.check_fix(line_for(shape, advisories=bad), shape), "no advisories of the two sides", unreadable=True)
line = line_for(shape); line["advisories"]["fixed"] = [["composer.lock", "acme/http"]]
refused(lambda: lib.check_fix(line, shape), "not a list of", unreadable=True)
'
}

@test "adv owner: fixed pairs that were not there before, or of a package that does not move" {
    py '
shape = shape_of("composer_lock_patch")
line = line_for(shape)
line["advisories"]["before"] = [["composer.lock", "acme/http", "ADV-2"]]
refused(lambda: lib.check_fix(line, shape), "was not there before")
refused(lambda: lib.check_fix(line_for(shape, fixed=[["composer.lock", "acme/log", "ADV-1"]]), shape), "is not raised")
refused(lambda: lib.check_fix(line_for(shape, fixed=[["app/composer.lock", "acme/http", "ADV-1"]]), shape), "is not raised")
'
}

@test "adv owner: a package that the fix does not need goes up too" {
    py '
shape = shape_of("composer_lock_minor_with_dependency")
# the dependency is fixed: the package that needs it does not come along
refused(lambda: lib.check_fix(line_for(shape, fixed=[["composer.lock", "acme/log", "ADV-1"]]), shape),
        "acme/http is raised but no fix needs it")
go = shape_of("go_minor_indirect_and_single_line")
refused(lambda: lib.check_fix(line_for(go, fixed=[["go.mod", "example.test/text", "GO-1"]]), go),
        "example.test/uuid is raised but no fix needs it")
ok(lambda: lib.check_fix(line_for(go), go))
'
}

@test "adv owner: in another lock, a package of the same name as a fixed one does not come along" {
    py '
base, head = sides(CASES["composer_lock_patch"])
a = dict(base); a.update({"app/" + k: v for k, v in base.items()})
b = dict(head); b.update({"app/" + k: v for k, v in head.items()})
shape = ok(lambda: lib.check_shape(changed(a, b)))
# only the lock of the root has a fix: the raise in app/ is not needed by any fix
line = line_for(shape, fixed=[["composer.lock", "acme/http", "ADV-1"]])
refused(lambda: lib.check_fix(line, shape), "acme/http is raised but no fix needs it")
both = [["composer.lock", "acme/http", "ADV-1"], ["app/composer.lock", "acme/http", "ADV-1"]]
ok(lambda: lib.check_fix(line_for(shape, fixed=both), shape))
'
}

@test "adv ok: each lock has its own fix, and a copy of a package that only comes along may stay" {
    py '
a, b = sides(CASES["composer_lock_patch"])
go_base, go_head = sides(CASES["go_patch"])
a.update(go_base); b.update(go_head)
shape = ok(lambda: lib.check_shape(changed(a, b)))
ok(lambda: lib.check_fix(line_for(shape), shape))
# the package that comes along with the fixed one has a copy that stays: it is not a fixed one
base, head = sides(CASES["npm_nested_copy"])
for side in (base, head):
    apply(side, {"package-lock.json": [["\"node_modules/sub\": {",
        "\"node_modules/other/node_modules/sub\": {\"version\": \"1.0.0\"}, \"node_modules/sub\": {"],
        ["\"dependencies\": {\"sub\": \"^1.0.0\"}", "\"dependencies\": {\"sub\": \"^1.0.0\"}"]]})
apply(head, {"package-lock.json": [["\"version\": \"3.1.0\"", "\"version\": \"3.1.1\""], ["tool-3.1.0.tgz", "tool-3.1.1.tgz"],
                                   ["sha512-tool310==", "sha512-tool311=="]]})
nested = ok(lambda: lib.check_shape(changed(base, head)))
ok(lambda: lib.check_fix(line_for(nested, fixed=[["package-lock.json", "tool", "ADV-1"]]), nested))
'
}

@test "adv owner: what a fixed package needs for its own development does not come along" {
    py '
base, head = sides(CASES["npm_patch_scoped"])
for side in (base, head):
    apply(side, {"package-lock.json": [["\"dependencies\": {\"sub\": \"^2.0.0\"}",
        "\"devDependencies\": {\"sub\": \"^2.0.0\"}"]]})
apply(head, {"package-lock.json": [["\"version\": \"2.0.0\"", "\"version\": \"2.0.1\""], ["sub-2.0.0.tgz", "sub-2.0.1.tgz"],
                                   ["sha512-sub200==", "sha512-sub201=="]]})
shape = ok(lambda: lib.check_shape(changed(base, head)))
line = line_for(shape, fixed=[["package-lock.json", "@scope/left", "ADV-1"]])
refused(lambda: lib.check_fix(line, shape), "sub is raised but no fix needs it")
'
}

@test "adv owner: a row of the advisories that is not three words cannot be read" {
    py '
shape = shape_of("composer_lock_patch")
good = ["composer.lock", "acme/http", "ADV-1"]
for row in ({"composer.lock": 1, "acme/http": 2, "ADV-1": 3}, ["composer.lock", "acme/http", ""],
            ["composer.lock", "acme/http", 7], "abc"):
    line = line_for(shape, fixed=[good])
    line["advisories"]["before"] = [good, row]
    refused(lambda: lib.check_fix(line, shape), "not a list of", unreadable=True)
'
}

@test "shape: forms that the judge refuses and that are not in the shared table" {
    # the reader of the product CI accepts these; the judge is the gate that holds them
    py '
def refuse(name, words, base_edit=None, head_edit=None, unreadable=False):
    base, head = sides(CASES[name])
    for side in (base, head):
        apply(side, base_edit or {})
    apply(head, head_edit or {})
    refused(lambda: lib.check_shape(changed(base, head)), words, unreadable)
refuse("composer_version_with_v", "is not of the form N.N.N",
       head_edit={"composer.lock": [["\"version\": \"v2.0.1\"", "\"version\": \"2.0.1\""]]})
refuse("npm_patch_scoped", "\x27hasShrinkwrap\x27 of @scope/left changed",
       head_edit={"package-lock.json": [["\"version\": \"1.0.1\",", "\"version\": \"1.0.1\", \"hasShrinkwrap\": true,"]]})
refuse("composer_lock_patch", "the field \x27type\x27 is missing", unreadable=True,
       base_edit={"composer.lock": [["{\"type\": \"zip\", \"url\": \"https://api.github.com/repos/acme/http/",
                                     "{\"url\": \"https://api.github.com/repos/acme/http/"]]})
refuse("npm_patch_scoped", "is not a map", unreadable=True,
       base_edit={"package-lock.json": [["\"dependencies\": {\"sub\": \"^2.0.0\"}", "\"dependencies\": [\"sub\"]"]]})
'
}

# ------------------------------------------------------------------- red

RED='
OLD = ["composer.lock", "acme/http", "ADV-1"]
OTHER = ["composer.lock", "acme/log", "ADV-2"]
def audit(*pairs, refused_list=(), **more):
    line = {"schema": 1, "head": [list(p[:3]) + ["high", p[3] if len(p) > 3 else True] for p in pairs], "refused": list(refused_list)}
    line.update(more)
    return log_of(line, prefix="advisory-pairs: ")
'

@test "red ok: red only with pairs that were known before, others that do not make it red aside" {
    py "$RED"'
ok(lambda: lib.red_is_covered(audit(OLD), [OLD, OTHER]))
ok(lambda: lib.red_is_covered(audit(OLD, ["composer.lock", "x/y", "LOW-9", False]), [OLD]))
ok(lambda: lib.red_is_covered(audit(OTHER), [OLD, OTHER], fixed=[OLD]))
'
}

@test "red: one pair that is not in the list" {
    py "$RED"'
refused(lambda: lib.red_is_covered(audit(OLD, OTHER), [OLD]), "was not known before")
'
}

@test "red after the merge: a pair that should be fixed is still red" {
    py "$RED"'
refused(lambda: lib.red_is_covered(audit(OLD), [OLD, OTHER], fixed=[OLD]), "was not known before")
'
}

@test "red: an abandoned package, or a red audit without a red pair" {
    py "$RED"'
refused(lambda: lib.red_is_covered(audit(OLD, refused_list=["abandoned acme/log"]), [OLD]), "not an advisory", unreadable=True)
refused(lambda: lib.red_is_covered(audit(), [OLD]), "without an advisory")
refused(lambda: lib.red_is_covered(audit(OLD + [False]), [OLD]), "without an advisory")
'
}

@test "red: a line that cannot be read" {
    py "$RED"'
refused(lambda: lib.red_is_covered(audit(OLD) + audit(OLD), [OLD]), "2 lines", unreadable=True)
refused(lambda: lib.red_is_covered("nothing", [OLD]), "0 lines", unreadable=True)
refused(lambda: lib.red_is_covered("advisory-pairs: {\n", [OLD]), "not strict JSON", unreadable=True)
refused(lambda: lib.red_is_covered(audit(OLD, more=1), [OLD]), "known form", unreadable=True)
refused(lambda: lib.red_is_covered(audit(OLD + ["yes"]), [OLD]), "known form", unreadable=True)
refused(lambda: lib.red_is_covered(None, [OLD]), "was not read", unreadable=True)
for more in ({"schema": 2}, {"schema": True}, {"refused": None}, {"refused": {}}):
    refused(lambda: lib.red_is_covered(audit(OLD, **more), [OLD]), "known form", unreadable=True)
six = audit(OLD).replace("true]]", "true, \"more\"]]")
assert six != audit(OLD)
refused(lambda: lib.red_is_covered(six, [OLD]), "known form", unreadable=True)
'
}

# ------------------------------------------------------------------- the library itself

@test "nothing but Refused or Unreadable comes out: a huge number, a deep nesting, arguments of a wrong form" {
    py '
base, head = sides(CASES["composer_lock_patch"])
def pull(change):
    a, b = dict(base), dict(head)
    change(a, b)
    return lambda: lib.check_shape(changed(a, b))
def huge(a, b):
    b["composer.lock"] = b["composer.lock"].replace("\"1.2.4\"", "\"1.2." + "4" * 5000 + "\"")
refused(pull(huge), "check_shape could not judge its input (ValueError)", unreadable=True)
def deep(a, b):
    for side in (a, b):
        side["composer.lock"] = side["composer.lock"].replace("\"aliases\": []", "\"aliases\": " + "[" * 2000 + "]" * 2000)
refused(pull(deep), "check_shape could not judge its input (RecursionError)", unreadable=True)
def unhashable(a, b):
    b["composer.lock"] = b["composer.lock"].replace("{\"php\": \"^8.1\", \"acme/log\": \"^0.3\"}", "[{}]")
refused(pull(unhashable), "check_shape could not judge its input (TypeError)", unreadable=True)
shape = shape_of("composer_lock_patch")
line = line_for(shape)
wrong = {
    "read_lock": lambda: lib.read_lock(None, b""),
    "check_shape": lambda: lib.check_shape([("composer.lock",)]),
    "check_line": lambda: lib.check_line(None, shape, BASE_SHA, HEAD_SHA),
    "check_wait": lambda: lib.check_wait(shape, line, now(), 10 ** 10),
    "check_fix": lambda: lib.check_fix(None, shape),
    "red_is_covered": lambda: lib.red_is_covered("advisory-pairs: {\"schema\":1,\"head\":[[\"a\",\"b\",\"c\",\"d\",true]],\"refused\":[]}", None),
}
for name, call in wrong.items():
    refused(call, "%s could not judge its input" % name, unreadable=True)
# every reading of the table of the head of the file is held the same way
for name in ("read_lock", "check_shape", "parse_class_line", "pick_check_run", "check_workflow_run",
             "check_line", "check_wait", "check_fix", "red_is_covered"):
    assert hasattr(getattr(lib, name), "__wrapped__"), name
'
}

@test "the library reads no file and no clock, and calls no tool" {
    run grep -nE '^(import|from) |\bopen\(|\.now\(|\.today\(|utcnow|\btime\.time\(' "$LIB"
    [ "$status" -eq 0 ]
    local found
    found="$(printf '%s\n' "$output" | sed 's/^[0-9]*://')"
    echo "$output"
    [ "$found" = $'import collections\nimport datetime\nimport functools\nimport json\nimport re' ]
}
