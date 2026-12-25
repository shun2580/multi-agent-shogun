#!/usr/bin/env bats
# dependency_class_php.bats: the Composer part of the classification of a dependency update in the product template
# (templates/factory-product/repo/scripts/ci/dependency-class/php.sh). docker is faked: the fake writes and removes
# vendor/ from the lock file as "composer install" does, and reads what a test tells it to read. curl is faked and
# answers as the metadata of Packagist from files. No network, no Docker.

setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    # PHP_SCRIPT: a copy broken on purpose, to show which tests fail.
    SCRIPT="${PHP_SCRIPT:-$ROOT/templates/factory-product/repo/scripts/ci/dependency-class/php.sh}"
    T="$BATS_TEST_TMPDIR"
    W="$T/world"
    export CALLS="$T/calls" PACKAGIST_DIR="$T/packagist" TMPDIR="$T/tmp"
    unset FAKE_READ FAKE_STAT FAKE_NEEDS FAKE_UNSTABLE FAKE_NO_RECORD FAKE_FAIL FAKE_SLEEP FAKE_SAY \
        FAKE_LINK FAKE_DIRLINK FAKE_LATE DEPENDENCY_CLASS_STEP_TIMEOUT
    : >"$CALLS"
    mkdir -p "$T/stubs" "$TMPDIR" "$W" "$PACKAGIST_DIR"
    write_fake_docker
    write_fake_curl
    PATH="$T/stubs:$PATH"
    write_world
}

write_fake_docker() {
    cat >"$T/stubs/docker" <<'PY'
#!/usr/bin/env python3
import json
import os
import shutil
import sys
import time

args = sys.argv[1:]
with open(os.environ["CALLS"], "a") as handle:
    handle.write("docker " + " ".join(args) + "\n")
if args[0] != "run":
    sys.exit(0)
volumes = [args[i + 1] for i, a in enumerate(args) if a == "--volume"]
tree = [v[:-len(":/app")] for v in volumes if v.endswith(":/app")][0]
here = os.path.normpath(tree + args[args.index("--workdir") + 1][len("/app"):])
offline = "--network" in args
dev = "--no-dev" not in args

if os.environ.get("FAKE_SAY"):
    print('dependency-class: {"schema":1,"verdict":"auto"}')
    print("::add-mask::x")
    print("::error::y", file=sys.stderr)
if os.environ.get("FAKE_SLEEP"):
    time.sleep(float(os.environ["FAKE_SLEEP"]))
if os.environ.get("FAKE_FAIL") == ("build" if offline else "install"):
    sys.exit(2)

if not os.environ.get("FAKE_NO_RECORD"):
    with open(os.path.join(here, "composer.json")) as handle:
        handle.read()
if offline:
    # what the build of the product does with the files of the tree, before it removes the development packages
    if os.environ.get("FAKE_READ"):
        with open(os.path.join(tree, os.environ["FAKE_READ"]), "rb") as handle:
            handle.read()
    os.makedirs(os.path.join(here, "vendor", "composer"), exist_ok=True)
    if os.environ.get("FAKE_STAT"):  # the product depends on a file without reading it
        size = os.stat(os.path.join(tree, os.environ["FAKE_STAT"])).st_size
        with open(os.path.join(here, "vendor", "composer", "size"), "w") as handle:
            handle.write(str(size))
    if os.environ.get("FAKE_NEEDS") and os.stat(os.path.join(tree, os.environ["FAKE_NEEDS"])).st_size == 0:
        sys.exit(1)
    if os.environ.get("FAKE_UNSTABLE"):
        with open(os.path.join(here, "vendor", "composer", "stamp"), "w") as handle:
            handle.write(str(time.time_ns()))
with open(os.path.join(here, "composer.lock")) as handle:
    lock = json.load(handle)
# looked at before a build without development packages removes them
emptied = {v: offline and bool(os.environ.get(v)) and os.path.getsize(os.path.join(tree, os.environ[v])) == 0
           for v in ("FAKE_LINK", "FAKE_DIRLINK", "FAKE_LATE")}
installed = []
for section in ("packages", "packages-dev"):
    for package in lock[section]:
        folder = os.path.join(here, "vendor", package["name"])
        if section == "packages-dev" and not dev:
            if os.path.islink(folder):
                os.unlink(folder)
            else:
                shutil.rmtree(folder, ignore_errors=True)
            continue
        installed.append([package["name"], package["version"]])
        if os.path.isdir(folder) or package.get("type") == "metapackage":
            continue
        if package.get("fake-link-to"):  # as a package of a "path" repository: the folder is a link into the tree
            source = os.path.join(here, "packages", package["name"])
            os.makedirs(source)
            with open(os.path.join(source, "src.php"), "w") as handle:
                handle.write(package["name"] + "\n")
            os.makedirs(os.path.dirname(folder), exist_ok=True)
            os.symlink(os.path.relpath(source, os.path.dirname(folder)), folder)
            continue
        os.makedirs(os.path.join(folder, "tests"))
        for name in package.get("fake-files", ["composer.json", "src.php", "tests/a.php"]):
            with open(os.path.join(folder, name), "w") as handle:
                handle.write(package["name"] + " " + package["version"] + " " + name + "\n")
        for name, target in package.get("fake-links", {}).items():
            os.symlink(target, os.path.join(folder, name))
with open(os.environ["CALLS"], "a") as handle:
    handle.write("installed " + " ".join(f"{n}={v}" for n, v in installed) + "\n")
os.makedirs(os.path.join(here, "vendor", "composer"), exist_ok=True)
with open(os.path.join(here, "vendor", "composer", "installed.json"), "w") as handle:
    json.dump(installed, handle)
if offline:
    # links of the product whose target depends on whether a file of the tree is empty
    for variable, targets in (("FAKE_LINK", ("installed.json", "../../src/App.php")),
                              ("FAKE_DIRLINK", (None, "../acme/inc"))):
        if os.environ.get(variable) and targets[emptied[variable]]:
            os.symlink(targets[emptied[variable]], os.path.join(here, "vendor", "composer", variable.lower()))
    # a build that writes everything and only then fails
    if emptied["FAKE_LATE"]:
        sys.exit(1)

PY
    chmod +x "$T/stubs/docker"
}

write_fake_curl() {
    cat >"$T/stubs/curl" <<'SH'
#!/usr/bin/env bash
url=${!#}
echo "curl $url" >>"$CALLS"
cat "$PACKAGIST_DIR/${url#https://repo.packagist.org/p2/}" 2>/dev/null || exit 22
SH
    chmod +x "$T/stubs/curl"
}

# The base side in $W/repo, the head side in $W/head, the declaration, and Packagist for the head versions.
# The product: composer.lock (prod) with one shipped and two development packages; fixtures/app (none).
write_world() {
    python3 - "$W" "$PACKAGIST_DIR" <<'PY'
import json
import os
import sys

world, packagist = sys.argv[1:3]


def entry(name, version, **more):
    reference = f"{name}-{version}"
    return {"name": name, "version": version, "type": "library",
            "source": {"type": "git", "url": f"https://github.com/{name}.git", "reference": reference},
            "dist": {"type": "zip", "url": f"https://api.github.com/repos/{name}/zipball/{reference}",
                     "reference": reference}, **more}


def write(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as handle:
        json.dump(value, handle)


locks = {
    "composer.lock": {
        "packages": [("acme/lib", {}), ("acme/license", {}), ("acme/inc", {})],
        "packages-dev": [("acme/dev", {}), ("acme/tool", {"fake-files": ["tool.phar"]})],
    },
    "fixtures/app/composer.lock": {
        "packages": [("acme/web", {})],
        "packages-dev": [("acme/lint", {})],
    },
}
for lock, sections in locks.items():
    for side, version in (("repo", "1.0.0"), ("head", "1.0.1")):
        write(f"{world}/{side}/{lock}",
              {section: [entry(name, version, **more) for name, more in packages]
               for section, packages in sections.items()})
    write(f"{world}/repo/{os.path.dirname(lock) or '.'}/composer.json", {"name": "acme/app"})
    for packages in sections.values():
        for name, more in packages:
            versions = [{**entry(name, "1.0.1", **more), "time": "2026-01-01T00:00:00+00:00",
                         "published-time": "2026-01-02T03:00:00+00:00"},
                        {"version": "1.0.0", "published-time": "__unset", "time": "2025-01-01T00:00:00+00:00"}]
            write(f"{packagist}/{name}.json", {"minified": "composer/2.0", "packages": {name: versions}})
os.makedirs(f"{world}/repo/src")
with open(f"{world}/repo/src/App.php", "w") as handle:
    handle.write("<?php\n")
write(f"{world}/declaration.json", {
    "schema": 1,
    "products": {"composer": {"image": "composer:2@sha256:" + "a" * 64, "files": ["src", "vendor"],
                              "exclude": ["vendor/bin/*", "*/tests/*", "*/Tests/*"]}},
    "locks": [{"lock": "composer.lock", "ships": "prod"}, {"lock": "fixtures/app/composer.lock", "ships": "none"},
              {"lock": "go.mod", "image": "golang"}],
})
PY
}

# edit <json file> <python statement on "d">
edit() {
    python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
exec(sys.argv[2])
json.dump(d, open(sys.argv[1], "w"))' "$1" "$2"
}

# classify <lock> <package name>...   -> $T/answer.json, $output
classify() {
    local lock=$1
    shift
    python3 -c 'import json,sys
world, lock, names = sys.argv[1], sys.argv[2], sys.argv[3:]
json.dump({"repo": world + "/repo", "headdir": world + "/head", "lock": lock,
           "declaration": json.load(open(world + "/declaration.json")),
           "packages": [{"node": n, "name": n, "from": "1.0.0", "to": "1.0.1"} for n in names]},
          open(world + "/request.json", "w"))' "$W" "$lock" "$@"
    rm -f -- "$T/answer.json" # an answer of an earlier call of the same test must not be read
    run bash "$SCRIPT" "$W/request.json" "$T/answer.json"
    echo "$output"
}

# classes   -> "name=class:reason" of every package of the answer, sorted
classes() {
    python3 -c 'import json,sys
print(" ".join(sorted("%s=%s:%s" % (p["name"], p["class"], p["reason"]) for p in json.load(open(sys.argv[1]))["packages"])))' "$T/answer.json"
}

# field <python expression on "d", the answer>
field() {
    python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
p = {x["name"]: x for x in d["packages"]}
print(eval(sys.argv[2]))' "$T/answer.json" "$1"
}

controls() {
    field '"compare=%s read=%s" % (d["controls"]["compare"], d["controls"]["read"])'
}

@test "php: development packages of a lock that ships without them are class A, a phar only one too" {
    classify composer.lock acme/dev acme/tool
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=A: acme/tool=A:" ]
    [ "$(controls)" = "compare=ok read=ok" ]
    [ "$(field 'p["acme/dev"]["emptied"], p["acme/dev"]["read"], p["acme/tool"]["emptied"]')" = "(3, 0, 1)" ]
    [ "$(field 'p["acme/dev"]["published"], p["acme/dev"]["node"]')" = "('2026-01-02T03:00:00Z', 'acme/dev')" ]
}

@test "php: the packages of a lock that ships nothing are class A" {
    classify fixtures/app/composer.lock acme/web acme/lint
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/lint=A: acme/web=A:" ]
    [ "$(field 'p["acme/web"]["emptied"]')" = "3" ]
}

@test "php: a package that ships is the owner's, whatever changed in it" {
    classify composer.lock acme/lib acme/license acme/inc
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/inc=owner:shipped acme/lib=owner:shipped acme/license=owner:shipped" ]
}

@test "php: every package of a lock that ships all of it is the owner's" {
    edit "$W/declaration.json" 'd["locks"][0]["ships"] = "all"'
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:shipped" ]
}

@test "php: a development package that the head moves into the shipped ones is the owner's" {
    edit "$W/head/composer.lock" 'd["packages"].append(d["packages-dev"].pop(0))'
    classify composer.lock acme/dev acme/tool
    [ "$(classes)" = "acme/dev=owner:shipped acme/tool=A:" ]
}

@test "php: a plugin is the owner's, on either side" {
    edit "$W/repo/composer.lock" 'd["packages-dev"][0]["type"] = "composer-plugin"'
    edit "$W/head/composer.lock" 'd["packages-dev"][1]["type"] = "composer-installer"'
    classify composer.lock acme/dev acme/tool
    [ "$(classes)" = "acme/dev=owner:plugin acme/tool=owner:plugin" ]
}

@test "php: a lock declared to ship nothing but read while building is the owner's" {
    FAKE_READ=fixtures/app/vendor/acme/web/src.php classify fixtures/app/composer.lock acme/web acme/lint
    [ "$(classes)" = "acme/lint=A: acme/web=owner:read_while_building" ]
    [ "$(field 'p["acme/web"]["read"]')" = "1" ]
}

@test "php: a development package that the build reads and then removes is the owner's" {
    FAKE_READ=vendor/acme/dev/src.php classify composer.lock acme/dev acme/tool
    [ "$(classes)" = "acme/dev=owner:read_while_building acme/tool=A:" ]
}

@test "php: a different product without the candidates sends all of them to the owner" {
    FAKE_STAT=vendor/acme/dev/src.php classify composer.lock acme/dev acme/tool
    [ "$(classes)" = "acme/dev=owner:output_differs acme/tool=owner:output_differs" ]
    [ "$(field 'p["acme/dev"]["read"]')" = "0" ]
}

@test "php: a build that fails without the candidates sends them to the owner" {
    FAKE_NEEDS=vendor/acme/dev/src.php classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:output_differs" ]
}

@test "common: a package with no file to empty is the owner's" {
    edit "$W/repo/composer.lock" 'd["packages-dev"][0]["type"] = "metapackage"'
    classify composer.lock acme/dev acme/tool
    [ "$(classes)" = "acme/dev=owner:nothing_removed acme/tool=A:" ]
    [ "$(field 'p["acme/dev"]["emptied"]')" = "0" ]
}

@test "common: without a record of reads nothing is class A" {
    FAKE_NO_RECORD=1 classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
    [ "$(controls)" = "compare=not_run read=failed" ]
}

@test "common: a product with a missing part or no file cannot be compared" {
    edit "$W/declaration.json" 'd["products"]["composer"]["files"] = ["src", "nothing"]'
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
    mkdir "$W/repo/empty"
    edit "$W/declaration.json" 'd["products"]["composer"]["files"] = ["empty"]'
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
}

@test "common: a comparison that sees no change sends the candidates to the owner" {
    # no input makes the comparison blind, so a copy of the script is made blind here
    sed 's/hashlib\.sha256(handle\.read())\.hexdigest()/"same"/' "$SCRIPT" >"$T/blind.sh"
    grep -q 'found\[relative\] = "same"' "$T/blind.sh"
    SCRIPT="$T/blind.sh"
    classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
    [ "$(controls)" = "compare=failed read=ok" ]
}

@test "common: two builds that differ send the candidates to the owner" {
    FAKE_UNSTABLE=1 classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:output_unstable" ]
}

@test "common: a declaration that is missing or broken is not_declared" {
    cp "$W/declaration.json" "$T/good.json"
    local change
    for change in 'd.clear()' 'd["schema"] = 2' 'd["products"] = {}' \
        'd["products"]["composer"]["image"] = "composer:2"' 'd["products"]["composer"]["files"] = []' \
        'd["products"]["composer"]["files"] = ["../x"]' 'd["locks"] = d["locks"][1:]' \
        'd["locks"].append(dict(d["locks"][0]))' 'd["locks"][0]["ships"] = "some"' 'd["locks"] = 3'; do
        cp "$T/good.json" "$W/declaration.json"
        edit "$W/declaration.json" "$change"
        classify composer.lock acme/dev
        echo "change: $change"
        [ "$status" -eq 0 ]
        [ "$(classes)" = "acme/dev=owner:not_declared" ]
    done
    ! grep -q '^docker run' "$CALLS" || false
}

@test "common: a tool that fails on either step sends the candidates to the owner" {
    local step
    for step in install build; do
        FAKE_FAIL=$step classify composer.lock acme/dev
        [ "$status" -eq 0 ]
        [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
    done
}

@test "common: a tool that does not end is stopped and reported as timeout" {
    FAKE_SLEEP=5 DEPENDENCY_CLASS_STEP_TIMEOUT=1 classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:timeout" ]
    grep -q '^docker stop dependency-class-php-' "$CALLS"
}

@test "common: a lock that cannot be read and a version that is not the lock's are cannot_tell" {
    cp "$W/repo/composer.lock" "$T/base.lock"
    edit "$W/repo/composer.lock" 'd["packages-dev"][0]["version"] = "0.9.0"'
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
    cp "$T/base.lock" "$W/repo/composer.lock"
    # Packagist has this version too: only the version of the request tells that the lock does not
    edit "$W/head/composer.lock" 'd["packages-dev"][0]["version"] = "1.0.0"'
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
    printf '{"packages": [], "packages": [], "packages-dev": []}' >"$W/head/composer.lock"
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
}

@test "common: a version that Packagist does not publish as the lock says is cannot_tell" {
    edit "$W/head/composer.lock" 'd["packages-dev"][0]["dist"]["reference"] = "other"'
    rm "$PACKAGIST_DIR/acme/tool.json"
    classify composer.lock acme/dev acme/tool
    [ "$(classes)" = "acme/dev=owner:cannot_tell acme/tool=owner:cannot_tell" ]
    [ "$(field 'p["acme/dev"]["published"]')" = "None" ]
}

@test "common: nothing of the new versions is installed, and no script or plugin runs" {
    classify composer.lock acme/dev acme/tool
    [ "$(classes)" = "acme/dev=A: acme/tool=A:" ]
    grep -q '^installed .*acme/dev=1.0.0' "$CALLS"
    ! grep -q '1\.0\.1' <(grep '^installed' "$CALLS") || false
    local runs
    runs=$(grep -c '^docker run' "$CALLS")
    # one install with network, then three builds without it
    [ "$runs" -eq 4 ]
    [ "$(grep '^docker run' "$CALLS" | grep -c -- ' install .*--no-scripts --no-plugins')" -eq 4 ]
    [ "$(grep '^docker run' "$CALLS" | grep -c -- '--network none .* install .*--no-dev$')" -eq 3 ]
    [ "$(grep '^docker run' "$CALLS" | grep -c -- '--cap-drop ALL --security-opt no-new-privileges')" -eq 4 ]
    ! grep '^docker run' "$CALLS" | grep -q -e 'docker\.sock' -e GITHUB_ || false
    # the tree of the request is left as it was
    [ ! -e "$W/repo/vendor" ]
}

@test "common: what a build prints never starts a line of the log" {
    FAKE_SAY=1 classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    grep -q '^| dependency-class: ' <<<"$output"
    ! grep -q -e '^dependency-class:' -e '^::' <<<"$output" || false
}

@test "common: a product that needs a script or a plugin to be built is the owner's" {
    edit "$W/repo/composer.json" 'd["scripts"] = {"post-autoload-dump": ["x"]}'
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:install_script" ]
    edit "$W/repo/composer.json" 'd["scripts"] = {"test": "x"}; d["config"] = {"allow-plugins": {"acme/lib": True}}'
    edit "$W/repo/composer.lock" 'd["packages"][0]["type"] = "composer-plugin"'
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:plugin" ]
    edit "$W/repo/composer.json" 'd["config"] = {"vendor-dir": "lib"}'
    classify composer.lock acme/dev
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
}

@test "common: a bad call writes no answer and does not end with 0" {
    run bash "$SCRIPT" "$W/request.json"
    [ "$status" -eq 2 ]
    run bash "$SCRIPT" "$T/absent.json" "$T/answer.json"
    [ "$status" -ne 0 ]
    echo '{"packages": []}' >"$W/request.json"
    run bash "$SCRIPT" "$W/request.json" "$T/answer.json"
    [ "$status" -ne 0 ]
    [ ! -e "$T/answer.json" ]
}

# metadata <package name> <python statement on "v", the versions of Packagist (the head version first)>
metadata() {
    python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
v = d["packages"][sys.argv[2]]
exec(sys.argv[3])
json.dump(d, open(sys.argv[1], "w"))' "$PACKAGIST_DIR/$1.json" "$1" "$2"
}

@test "common: the time of a version is the later one, also when its tag was moved after the first publication" {
    metadata acme/dev 'v[0]["time"] = "2026-12-24T00:00:00+00:00"'
    classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=A:" ]
    [ "$(field 'p["acme/dev"]["published"]')" = "2026-12-24T00:00:00Z" ]
}

@test "common: a time that the minified metadata takes over from the entry before counts" {
    # 1.0.1 has no "published-time" of its own: in the minified form it has the one of the entry before it
    metadata acme/dev 'v.insert(0, dict(v[0], version="1.0.2", **{"published-time": "2026-12-24T00:00:00+00:00"}))
del v[1]["published-time"]'
    classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(field 'p["acme/dev"]["published"]')" = "2026-12-24T00:00:00Z" ]
}

@test "common: a url of the lock that Packagist does not publish is cannot_tell" {
    cp "$W/head/composer.lock" "$T/head.lock"
    local field n=0
    for field in dist source; do
        cp "$T/head.lock" "$W/head/composer.lock"
        edit "$W/head/composer.lock" "d['packages-dev'][0]['$field']['url'] = 'https://elsewhere.example/x'"
        classify composer.lock acme/dev
        echo "field: $field"
        [ "$status" -eq 0 ]
        [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
        n=$((n + 1))
    done
    [ "$n" -eq 2 ]
}

@test "common: a link inside a candidate is not followed when the files are emptied" {
    printf 'keep me\n' >"$T/outside"
    edit "$W/repo/composer.lock" "d['packages-dev'][0]['fake-links'] = {'out': '$T/outside'}"
    classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(cat "$T/outside")" = "keep me" ]
    [ "$(classes)" = "acme/dev=A:" ]
    [ "$(field 'p["acme/dev"]["emptied"]')" = "3" ]
}

@test "common: a link of the product that points elsewhere without the candidates is a different product" {
    FAKE_LINK=vendor/acme/dev/src.php classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:output_differs" ]
    [ "$(field 'p["acme/dev"]["read"]')" = "0" ]
}

@test "common: a link to a folder in the product is compared as well" {
    FAKE_DIRLINK=vendor/acme/dev/src.php classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:output_differs" ]
    [ "$(field 'p["acme/dev"]["read"]')" = "0" ]
}

# links <path>=<target>...: tracked links of the base tree, in place of the ones of an earlier call.
links() {
    find "$W/repo" -type l -delete
    local item
    for item in "$@"; do
        ln -s -- "${item#*=}" "$W/repo/${item%%=*}"
    done
}

@test "common: a link of the product that does not end at a file of the product sends everything to the owner" {
    local row n=0
    for row in \
        'src/part=../fixtures/app/vendor/acme/web/src.php' \
        'src/part=../fixtures/app/vendor/acme/web' \
        'src/part=other src/other=../fixtures/app/vendor/acme/web/src.php' \
        'src/part=../../src/App.php' \
        'src/part=nothing.php' \
        'src/part=/App.php' \
        'alias=fixtures/app/vendor/acme/web src/part=../alias/../src/App.php' \
        'src/part=App.php/' \
        'src/part=../vendor/composer' \
        'src/part=../vendor/acme/lib/tests/a.php' \
        'src/part=other src/other=part'; do
        # shellcheck disable=SC2086  # one word per link
        links $row
        echo "== $row"
        classify fixtures/app/composer.lock acme/web acme/lint
        [ "$status" -eq 0 ]
        [ "$(classes)" = "acme/lint=owner:cannot_tell acme/web=owner:cannot_tell" ]
        n=$((n + 1))
    done
    [ "$n" -eq 11 ]
}

@test "common: a declared part of the product that is a link, or that sits under one, sends everything to the owner" {
    links 'public=fixtures/app/vendor/acme/web'
    edit "$W/declaration.json" 'd["products"]["composer"]["files"] = ["src", "vendor", "public"]'
    classify fixtures/app/composer.lock acme/web
    [ "$(classes)" = "acme/web=owner:cannot_tell" ]
    links 'web=fixtures/app/vendor/acme'
    edit "$W/declaration.json" 'd["products"]["composer"]["files"] = ["src", "vendor", "web/web"]'
    classify fixtures/app/composer.lock acme/web
    [ "$(classes)" = "acme/web=owner:cannot_tell" ]
}

@test "common: a link of the product that ends at a file of the product is compared as a link" {
    links 'src/alias=App.php' 'src/chain=alias' 'src/up=../vendor/composer/installed.json' 'public=src/App.php'
    edit "$W/declaration.json" 'd["products"]["composer"]["files"] = ["src", "vendor", "public"]'
    classify fixtures/app/composer.lock acme/web acme/lint
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/lint=A: acme/web=A:" ]
    [ "$(controls)" = "compare=ok read=ok" ]
}

@test "common: a part of the product that is a single file is compared" {
    edit "$W/declaration.json" 'd["products"]["composer"]["files"] = ["src", "vendor/composer/size"]'
    FAKE_STAT=vendor/acme/dev/src.php classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:output_differs" ]
}

@test "common: a pattern of exclude leaves out whole paths only, not a part of a path" {
    cp "$W/declaration.json" "$T/good.json"
    local row pattern expected n=0
    # the file of the product that differs is vendor/composer/size
    for row in 'vendor/composer/size|A:' 'composer/size|owner:output_differs' \
        'vendor/composer/si|owner:output_differs'; do
        pattern=${row%%|*} expected=${row#*|}
        cp "$T/good.json" "$W/declaration.json"
        edit "$W/declaration.json" "d['products']['composer']['exclude'] = ['$pattern']"
        FAKE_STAT=vendor/acme/dev/src.php classify composer.lock acme/dev
        echo "exclude: $pattern"
        [ "$status" -eq 0 ]
        [ "$(classes)" = "acme/dev=$expected" ]
        n=$((n + 1))
    done
    [ "$n" -eq 3 ]
}

@test "php: a candidate whose folder is a link has nothing to empty and is the owner's" {
    edit "$W/repo/composer.lock" 'd["packages-dev"][0]["fake-link-to"] = True'
    classify composer.lock acme/dev acme/tool
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:nothing_removed acme/tool=A:" ]
    [ "$(field 'p["acme/dev"]["emptied"]')" = "0" ]
}

@test "common: with no lock of the product there is nothing to build and nothing is class A" {
    # "src" alone is there without any build, so only the lack of a build can stop this
    edit "$W/declaration.json" 'd["locks"][0]["ships"] = "none"; d["products"]["composer"]["files"] = ["src"]'
    classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:cannot_tell" ]
    [ "$(grep -c '^docker run' "$CALLS")" -eq 0 ]
}

@test "common: a product with a script for any event of an installation is the owner's" {
    local event n=0
    for event in pre-install-cmd post-install-cmd pre-autoload-dump post-autoload-dump pre-package-install \
        post-package-install pre-package-uninstall post-package-uninstall pre-operations-exec \
        pre-file-download post-file-download init command pre-command-run pre-pool-create; do
        edit "$W/repo/composer.json" "d['scripts'] = {'$event': ['x']}"
        classify composer.lock acme/dev
        echo "event: $event"
        [ "$status" -eq 0 ]
        [ "$(classes)" = "acme/dev=owner:install_script" ]
        n=$((n + 1))
    done
    [ "$n" -eq 15 ]
}

@test "php: a product that allows every plugin is the owner's when a plugin takes part" {
    edit "$W/repo/composer.json" 'd["config"] = {"allow-plugins": True}'
    edit "$W/repo/composer.lock" 'd["packages"][0]["type"] = "composer-plugin"'
    classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:plugin" ]
}

@test "php: a development plugin of a lock that ships all of it takes part in the build" {
    edit "$W/declaration.json" 'd["locks"][1]["ships"] = "all"'
    edit "$W/repo/fixtures/app/composer.json" 'd["config"] = {"allow-plugins": {"acme/lint": True}}'
    edit "$W/repo/fixtures/app/composer.lock" 'd["packages-dev"][0]["type"] = "composer-plugin"'
    classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:plugin" ]
}

@test "common: a build that fails at its end without the candidates sends them to the owner" {
    FAKE_LATE=vendor/acme/dev/src.php classify composer.lock acme/dev
    [ "$status" -eq 0 ]
    [ "$(classes)" = "acme/dev=owner:output_differs" ]
    [ "$(field 'p["acme/dev"]["read"]')" = "0" ]
}
