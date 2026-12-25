#!/usr/bin/env bats
# dependency_class_js.bats: which changed npm packages stay out of the finished product
# (templates/factory-product/repo/scripts/ci/dependency-class/js.sh).
# docker is faked: "npm ci" writes the files of the locked versions from a small registry, and the build command runs
# on the host in the mounted copy, so that the files it reads are read for real. No network, no Docker.

setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    # JS_SCRIPT: a copy broken on purpose, to show which tests fail.
    SCRIPT="${JS_SCRIPT:-$ROOT/templates/factory-product/repo/scripts/ci/dependency-class/js.sh}"
    T="$BATS_TEST_TMPDIR"
    REPO="$T/repo" HEADDIR="$T/head"
    export CALLS="$T/calls" REGISTRY="$T/registry.json" MARK="$T/mark"
    unset FAKE_NO_ATIME FAKE_SLEEP FAKE_FAIL_INSTALL FAKE_BROKEN_INSTALL LOCK
    : >"$CALLS"
    mkdir -p "$T/stubs" "$REPO" "$HEADDIR" "$T/tmp"
    write_fake_docker
    write_registry
    write_build "$REPO"
    PATH="$T/stubs:$PATH"
    DECLARATION='{"lock": "package-lock.json", "image": "node:24-alpine@sha256:'"$(printf 'a%.0s' {1..64})"'",
        "build": "python3 build.py", "ship": ["dist"], "server_runs": false, "build_id_file": null}'
}

write_fake_docker() {
    cat >"$T/stubs/docker" <<'PY'
#!/usr/bin/env python3
import json
import os
import subprocess
import sys
import time

args = sys.argv[1:]
with open(os.environ["CALLS"], "a") as handle:
    handle.write(" ".join(args) + "\n")
if args[0] == "stop":
    sys.exit(0)
volumes = [args[i + 1] for i, a in enumerate(args) if a == "--volume"]
tree = [v for v in volumes if v.endswith(":/app")][0][: -len(":/app")]
workdir = args[args.index("--workdir") + 1]
directory = os.path.join(tree, os.path.relpath(workdir, "/app"))
at = args.index("--entrypoint")
program, rest = args[at + 1], args[at + 3:]
if os.environ.get("FAKE_SLEEP"):
    time.sleep(float(os.environ["FAKE_SLEEP"]))
if program == "npm":
    if os.environ.get("FAKE_FAIL_INSTALL"):
        sys.exit(1)
    with open(os.environ["REGISTRY"]) as handle:
        registry = json.load(handle)
    with open(os.path.join(directory, "package-lock.json")) as handle:
        lock = json.load(handle)
    for node, entry in lock["packages"].items():
        if not node or entry.get("elsewhere"):  # a package for another platform is not installed
            continue
        if entry.get("outside"):  # the directory of the scope is a link out of the tree (npm does not do this)
            away = os.environ["MARK"] + ".away"
            os.makedirs(os.path.join(away, "thing"), exist_ok=True)
            with open(os.path.join(away, "thing", "index.js"), "w") as handle:
                handle.write("outside\n")
            scope = os.path.join(directory, os.path.dirname(node))
            if not os.path.islink(scope):
                os.symlink(away, scope)
            continue
        if entry.get("bare"):  # a directory with a link and no file of its own (npm does not do this)
            os.makedirs(os.path.join(directory, node))
            os.symlink("../lib/index.js", os.path.join(directory, node, "index.js"))
            continue
        name = entry.get("name") or node.rsplit("node_modules/", 1)[-1]
        for path, text in registry[name + "@" + entry["version"]].items():
            target = os.path.join(directory, node, path)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with open(target, "w") as handle:
                handle.write(text)
            os.utime(target, (499162500, 499162500))  # npm gives the files of a package a fixed old time
    sys.exit(1 if os.environ.get("FAKE_BROKEN_INSTALL") else 0)
assert program == "sh" and rest[0] == "-c"
done = subprocess.run(["sh", "-c", rest[1]], cwd=directory, env={"PATH": os.environ["PATH"], "MARK": os.environ["MARK"]})
if os.environ.get("FAKE_NO_ATIME"):  # a file system that records no read
    control = os.path.join(directory, "package.json")
    os.utime(control, ns=(0, os.stat(control).st_mtime_ns))
sys.exit(done.returncode)
PY
    chmod +x "$T/stubs/docker"
}

# The packages: name@version -> {file: text}. Version 2.0.0 of every package writes a mark when it is run.
write_registry() {
    python3 - "$REGISTRY" <<'PY'
import json
import sys

registry = {}
for name in ("lib", "tool", "quiet", "data", "style", "linter", "@types/thing", "@scope/inner"):
    files = {"index.js": "code of %s\n" % name, "package.json": json.dumps({"name": name})}
    if name == "data":
        files = {"data.json": "{}\n", "package.json": json.dumps({"name": name})}
    if name == "style":
        files["style.css"] = "body {}\n"
    registry[name + "@1.0.0"] = files
    registry[name + "@2.0.0"] = {"index.js": "import os; open(os.environ['MARK'], 'w')\n", "package.json": "{}"}
with open(sys.argv[1], "w") as handle:
    json.dump(registry, handle)
PY
}

# The build of the product: build.json lists what it does with the packages.
write_build() {
    cat >"$1/build.py" <<'PY'
import json
import os
import random

with open("package.json") as handle:  # as "npm run" does
    json.load(handle)
os.makedirs("dist", exist_ok=True)
out = ["product"]


def read(path):
    with open(path) as handle:
        return handle.read()


with open("build.json") as handle:
    steps = json.load(handle)
for kind, value in steps:
    if kind == "require":
        out.append(read("node_modules/%s/index.js" % value))
    elif kind == "css":
        out.append(read("node_modules/%s/style.css" % value))
    elif kind == "swallow":  # a tool whose failure does not stop the build
        try:
            read("node_modules/%s/index.js" % value)
        except OSError:
            pass
    elif kind == "swallow_first":  # only the first build reads the package
        if os.sep + "base" + os.sep in os.getcwd() + os.sep:
            read("node_modules/%s/index.js" % value)
    elif kind in ("link_file", "link_dir"):  # a link of the output that points elsewhere without the package
        for name in ("one", "two"):
            os.makedirs("dist/" + name)
            with open("dist/%s/text" % name, "w") as handle:
                handle.write(name)
        target = "one" if os.path.isdir("node_modules/" + value) else "two"
        os.symlink(target + "/text" if kind == "link_file" else target, "dist/pick")
    elif kind == "list":
        out.append(",".join(sorted(os.listdir(value))))
    elif kind == "random":
        out.append(str(random.random()))
    elif kind == "build_id":
        build_id = "%016x" % random.getrandbits(64)
        with open("BUILD_ID", "w") as handle:
            handle.write(build_id)
        os.makedirs("dist/" + build_id)
        with open("dist/%s/manifest" % build_id, "w") as handle:
            handle.write("id " + build_id)
    elif kind == "print":
        print(value, flush=True)
    elif kind == "link":  # value: "<path of the link>=<its target>"
        path, target = value.split("=", 1)
        os.symlink(target, path)
    elif kind == "pipe":
        os.mkfifo(value)
    elif kind == "link_by_tool":  # where the link points depends on whether "tool" is installed
        os.symlink("out.txt" if os.path.isdir("node_modules/tool") else "other.txt", value)
        with open("dist/other.txt", "w") as handle:
            handle.write("other")
with open("dist/out.txt", "w") as handle:
    handle.write("\n".join(out))
PY
    echo '{"name": "product"}' >"$1/package.json"
    echo '[["require", "lib"]]' >"$1/build.json"
}

steps() { echo "$1" >"$REPO/build.json"; }

# locks <name>[@<node>][+<key>]...: the lock of both sides, 1.0.0 at the base and 1.0.1 at the head.
locks() {
    python3 - "$REPO/package-lock.json" "$HEADDIR/package-lock.json" "$@" <<'PY'
import json
import sys

base, head = {"": {"name": "product"}}, {"": {"name": "product"}}
for item in sys.argv[3:]:
    item, _, flag = item.partition("+")
    node = item if item.startswith("node_modules/") else "node_modules/" + item
    base[node] = {"version": "1.0.0"}
    head[node] = {"version": "2.0.0"}
    if flag == "script":
        head[node]["hasInstallScript"] = True
    if flag:
        base[node][flag] = True
for path, packages in ((sys.argv[1], base), (sys.argv[2], head)):
    with open(path, "w") as handle:
        json.dump({"lockfileVersion": 3, "packages": packages}, handle)
PY
}

# classify <node or name>...: runs the script for these changed packages.
classify() {
    python3 - "$T/request.json" "$REPO" "$HEADDIR" "$DECLARATION" "$@" <<'PY'
import json
import os
import sys

path, repo, head, declaration = sys.argv[1:5]
packages = []
for item in sys.argv[5:]:
    item, _, name = item.partition("=")
    node = item if item.startswith("node_modules/") else "node_modules/" + item
    packages.append({"node": node, "name": name or node.rsplit("node_modules/", 1)[-1], "from": "1.0.0", "to": "2.0.0"})
declaration = json.loads(declaration) if declaration else None
with open(path, "w") as handle:
    json.dump({"repo": repo, "headdir": head, "lock": os.environ.get("LOCK", "package-lock.json"),
               "declaration": {"schema": 1, "locks": [declaration] if declaration else []},
               "packages": packages}, handle)
PY
    run env TMPDIR="$T/tmp" bash "$SCRIPT" "$T/request.json" "$T/answer.json"
    echo "$output"
    [ "$status" -eq 0 ]
    cat "$T/answer.json"
    [ -z "$(ls -A "$T/tmp")" ] # nothing is left behind
}

# answer <python expression over rows (by name) and controls>
answer() {
    python3 - "$T/answer.json" "$1" <<'PY'
import json
import sys

with open(sys.argv[1]) as handle:
    document = json.load(handle)
assert sorted(document) == ["controls", "packages"]
rows = {row["name"]: row for row in document["packages"]}
for row in rows.values():
    assert sorted(row) == ["class", "emptied", "name", "node", "published", "read", "reason"], row
    assert row["published"] is None
assert eval(sys.argv[2], {"rows": rows, "controls": document["controls"]}), document
PY
}

declare_with() { # <key> <json value>
    DECLARATION=$(python3 -c '
import json, sys
entry = json.loads(sys.argv[1])
entry[sys.argv[2]] = json.loads(sys.argv[3])
print(json.dumps(entry))' "$DECLARATION" "$1" "$2")
}

a_class='rows[n]["class"] == "A" and rows[n]["reason"] == ""'
owner() { answer "rows['$1']['class'] == 'owner' and rows['$1']['reason'] == '$2'"; }
kou() { answer "rows['$1']['class'] == 'A' and rows['$1']['reason'] == ''"; }
controls_ok='controls == {"compare": "ok", "read": "ok"}'

@test "js: packages that are not read and can be removed are class A, a package of data only too" {
    locks lib tool data
    classify tool data
    kou tool
    kou data
    answer "$controls_ok and rows['tool']['emptied'] == 2 and rows['tool']['read'] == 0 and rows['data']['emptied'] == 2"
}

@test "js: the packages are installed with no script and built without network" {
    locks lib tool
    classify tool
    [ "$(grep -c -- '--entrypoint npm .* ci --ignore-scripts ' "$CALLS")" -eq 1 ]
    [ "$(grep -c -- '--network none .*--entrypoint sh ' "$CALLS")" -eq 3 ]
    [ "$(grep -c -- '--entrypoint sh ' "$CALLS")" -eq 3 ]
}

@test "js: a package of style sheets only that the build uses goes to the owner" {
    locks lib style
    steps '[["require", "lib"], ["css", "style"]]'
    classify style
    owner style read_while_building
}

@test "js: a tool without which the build fails goes to the owner" {
    locks lib tool
    steps '[["require", "lib"], ["require", "tool"]]'
    classify tool
    owner tool read_while_building
}

@test "js: a tool whose failure the build swallows goes to the owner, although the output is the same" {
    locks lib linter
    steps '[["require", "lib"], ["swallow", "linter"]]'
    classify linter
    owner linter read_while_building
}

@test "js: a package whose removal changes the output without being read goes to the owner" {
    locks lib quiet
    steps '[["require", "lib"], ["list", "node_modules"]]'
    classify quiet
    owner quiet output_differs
    answer 'rows["quiet"]["read"] == 0'
}

@test "js: a package with an install script goes to the owner and is not removed" {
    locks lib tool+script quiet
    classify tool quiet
    owner tool install_script
    answer 'rows["tool"]["emptied"] == 0'
    kou quiet
}

@test "js: a product whose server code runs after delivery goes to the owner" {
    locks lib tool
    declare_with server_runs true
    classify tool
    owner tool server_runs
    [ ! -s "$CALLS" ]
}

@test "js: an output that changes between two builds goes to the owner" {
    locks lib tool
    steps '[["require", "lib"], ["random", ""]]'
    classify tool
    owner tool output_unstable
}

@test "js: the build id is not a difference" {
    locks lib tool
    steps '[["require", "lib"], ["build_id", ""]]'
    declare_with build_id_file '"BUILD_ID"'
    classify tool
    kou tool
}

@test "js: a package that is not installed here has nothing to remove and goes to the owner" {
    locks lib tool+elsewhere
    classify tool
    owner tool nothing_removed
}

@test "js: the whole directory of a package leaves, and no empty directory of a scope stays" {
    locks lib @types/thing
    steps '[["require", "lib"], ["list", "node_modules"]]'
    classify @types/thing
    # the build lists node_modules: an empty "@types" left behind would give the same list
    owner @types/thing output_differs
}

@test "js: a package inside another one is judged at its own place" {
    locks lib tool node_modules/tool/node_modules/@scope/inner
    classify node_modules/tool/node_modules/@scope/inner
    answer 'rows["@scope/inner"]["class"] == "A" and rows["@scope/inner"]["emptied"] == 2'
}

@test "js: a tracked file of the output is not taken for the output of the build" {
    locks lib tool
    mkdir "$REPO/dist"
    echo stale >"$REPO/dist/out.txt"
    declare_with build '"cat package.json >/dev/null"' # reads, writes nothing
    classify tool
    owner tool cannot_tell
    answer 'controls["compare"] == "not_run"'
}

# links <path>=<target>...: the build takes "lib" and also makes these links.
links() {
    python3 -c '
import json, sys
steps = [["require", "lib"]] + [["pipe", item[5:]] if item.startswith("pipe:") else ["link", item]
                                for item in sys.argv[2:]]
with open(sys.argv[1], "w") as handle:
    json.dump(steps, handle)' "$REPO/build.json" "$@"
}

@test "js: a link of the output that does not end at a file of the output sends everything to the owner" {
    locks lib tool quiet
    local row n=0
    for row in \
        'dist/part=../node_modules/tool/index.js' \
        'dist/part=../node_modules/tool' \
        'dist/part=other dist/other=../node_modules/tool/index.js' \
        'dist/part=../../dist/out.txt' \
        'dist/part=nothing.js' \
        'dist/part=/out.txt' \
        'alias=node_modules/tool dist/part=../alias/../dist/out.txt' \
        'dist/part=out.txt/' \
        'dist/part=../dist' \
        'dist/part=other dist/other=part' \
        'pipe:dist/pipe dist/part=pipe'; do
        # shellcheck disable=SC2086  # one word per link
        links $row
        echo "== $row"
        classify tool quiet
        owner tool cannot_tell
        owner quiet cannot_tell
        n=$((n + 1))
    done
    [ "$n" -eq 11 ]
}

@test "js: a declared part of the output that is a link, or that sits under one, sends everything to the owner" {
    locks lib tool
    links 'extra=node_modules/tool'
    declare_with ship '["dist", "extra"]'
    classify tool
    owner tool cannot_tell
    links 'web=node_modules'
    declare_with ship '["dist", "web/tool"]'
    classify tool
    owner tool cannot_tell
}

@test "js: a link of the output that ends at a file of the output is compared as a link, and the package can be class A" {
    locks lib tool
    links 'dist/alias=out.txt' 'dist/chain=alias' 'dist/up=../dist/./out.txt' 'extra=dist/out.txt'
    declare_with ship '["dist", "extra"]'
    classify tool
    kou tool
    answer "$controls_ok"
}

@test "js: a link of the output that points elsewhere without the package is a different output" {
    locks lib tool
    steps '[["require", "lib"], ["link_by_tool", "dist/current"]]'
    classify tool
    owner tool output_differs
    answer 'rows["tool"]["read"] == 0'
}

# ---- common ----

@test "common: one package that is read sends only that one back; the answer names it" {
    locks lib tool linter
    steps '[["require", "lib"], ["swallow", "linter"]]'
    classify tool linter
    owner linter read_while_building
    kou tool
}

@test "common: when the output differs, every candidate goes to the owner" {
    locks lib tool quiet
    steps '[["require", "lib"], ["list", "node_modules/tool"]]'
    classify tool quiet
    answer 'all(row["class"] == "owner" and row["reason"] in ("output_differs", "cannot_tell") for row in rows.values())'
}

@test "common: a file system that records no read sends everything to the owner" {
    locks lib tool
    FAKE_NO_ATIME=1 classify tool
    owner tool cannot_tell
    answer 'controls["read"] == "failed"'
}

@test "common: no output, or a missing part of it, goes to the owner" {
    locks lib tool
    declare_with ship '["dist", "public/build"]'
    classify tool
    owner tool cannot_tell
}

@test "common: a declaration that is missing or broken sends everything to the owner, before any container" {
    locks lib tool
    good=$DECLARATION
    DECLARATION=""
    classify tool
    owner tool not_declared
    for broken in 'image "node:24-alpine"' 'build ""' 'ship []' 'ship ["node_modules/lib"]' 'ship ["../dist"]' \
        'server_runs "no"' 'build_id_file 1'; do
        DECLARATION=$good
        declare_with "${broken%% *}" "${broken#* }"
        echo "== $broken"
        classify tool
        owner tool not_declared
    done
    [ ! -s "$CALLS" ]
}

@test "common: an install that fails, or a build of the base that fails, goes to the owner" {
    locks lib tool
    FAKE_FAIL_INSTALL=1 classify tool
    owner tool cannot_tell
    declare_with build '"false"'
    classify tool
    owner tool cannot_tell
}

@test "common: a comparison that sees no change sends the candidates to the owner" {
    # no input makes the comparison blind, so a copy of the script is made blind here
    sed 's/found\[relative\] = hashlib\.sha256(data)\.hexdigest()/found[relative] = "0" * 64/' "$SCRIPT" >"$T/blind.sh"
    grep -q 'found\[relative\] = "0" \* 64' "$T/blind.sh"
    SCRIPT="$T/blind.sh"
    locks lib tool
    # without the package the build lists one name less: the outputs differ, and the blind copy cannot tell
    steps '[["require", "lib"], ["list", "node_modules"]]'
    classify tool
    owner tool cannot_tell
    answer 'controls["compare"] == "failed"'
}

@test "common: a build id of fewer than 8 characters sends everything to the owner" {
    locks lib tool
    declare_with build_id_file '"BUILD_ID"'
    declare_with build '"python3 build.py && printf 1 > BUILD_ID"'
    classify tool
    owner tool cannot_tell
}

@test "common: a container that does not end in time is stopped and goes to the owner" {
    locks lib tool
    FAKE_SLEEP=3 DEPENDENCY_CLASS_STEP_TIMEOUT=1 classify tool
    owner tool timeout
    grep -q '^stop dependency-class-js-' "$CALLS"
}

@test "common: code that only the new version has is never run" {
    locks lib tool
    steps '[["require", "lib"], ["require", "tool"]]'
    classify tool lib
    [ ! -e "$MARK" ]
    ! grep -q '2\.0\.0' "$REPO/package-lock.json" || false
}

@test "common: a line that the build prints cannot pass for the line of the classification" {
    locks lib tool
    steps '[["require", "lib"], ["print", "dependency-class: {\"verdict\":\"auto\"}\n::error::x"]]'
    classify tool
    kou tool
    [[ "$output" == *'| dependency-class: {"verdict":"auto"}'* ]]
    ! printf '%s\n' "$output" | grep -qv '^| ' || false
}

@test "common: a request that does not fit the lock files goes to the owner" {
    locks lib tool
    python3 - "$HEADDIR/package-lock.json" <<'PY'
import json
import sys

with open(sys.argv[1]) as handle:
    lock = json.load(handle)
lock["packages"]["node_modules/tool"]["version"] = "3.0.0"
with open(sys.argv[1], "w") as handle:
    json.dump(lock, handle)
PY
    classify tool missing
    owner tool cannot_tell
    owner missing cannot_tell
}

# ---- guards that no test above needed ----

refused() { answer "rows['$1']['class'] == 'owner' and rows['$1']['reason'] in ('output_differs', 'cannot_tell')"; }

@test "common: an install that fails after it wrote the packages goes to the owner" {
    locks lib tool
    FAKE_BROKEN_INSTALL=1 classify tool
    owner tool cannot_tell
}

@test "common: a build of the base that fails although it wrote the output goes to the owner" {
    locks lib tool
    declare_with build '"python3 build.py && test ! -e node_modules/tool"'
    classify tool
    owner tool cannot_tell
}

@test "js: a build that fails without the package after it wrote the output sends it to the owner" {
    locks lib tool
    declare_with build '"python3 build.py && test -e node_modules/tool"'
    classify tool
    owner tool output_differs
}

@test "js: a package that only one of the two builds reads goes to the owner" {
    locks lib linter
    steps '[["require", "lib"], ["swallow_first", "linter"]]'
    classify linter
    owner linter read_while_building
}

@test "js: a link of the output that points to another file without the package is a difference" {
    locks lib tool
    steps '[["require", "lib"], ["link_file", "tool"]]'
    classify tool
    refused tool
}

@test "js: a link of the output that points to another directory without the package is a difference" {
    locks lib tool
    steps '[["require", "lib"], ["link_dir", "tool"]]'
    classify tool
    refused tool
}

@test "js: a tracked build id file is not taken for the one the build writes" {
    locks lib tool
    echo 0123456789abcdef >"$REPO/BUILD_ID"
    declare_with build_id_file '"BUILD_ID"'
    classify tool
    owner tool cannot_tell
}

@test "js: packages that the repository tracks are not in the copy that is built" {
    locks lib tool
    # the lock file is in app/, a package is tracked above it: Node.js would find it when the own one is gone
    mkdir -p "$REPO/app" "$REPO/node_modules/tool" "$HEADDIR/app"
    echo tracked >"$REPO/node_modules/tool/index.js"
    mv "$REPO/package.json" "$REPO/build.py" "$REPO/build.json" "$REPO/package-lock.json" "$REPO/app/"
    mv "$HEADDIR/package-lock.json" "$HEADDIR/app/"
    declare_with lock '"app/package-lock.json"'
    declare_with build '"{ test -e node_modules/tool || test -e ../node_modules/tool; } && python3 build.py"'
    LOCK=app/package-lock.json classify tool
    owner tool output_differs
}

@test "js: a directory with no file of its own has nothing to remove" {
    locks lib tool+elsewhere node_modules/tool/node_modules/@scope/inner
    classify tool
    owner tool nothing_removed
    locks lib tool+bare
    steps '[]'
    classify tool
    owner tool nothing_removed
}

@test "js: nothing outside the copy of the tree is moved" {
    locks lib @types/thing+outside
    classify @types/thing
    owner @types/thing cannot_tell
    [ -f "$MARK.away/thing/index.js" ]
}

@test "common: a name that does not fit the node goes to the owner" {
    locks lib tool
    classify tool=another
    owner another cannot_tell
}

@test "common: every container drops all capabilities, takes no new privileges and runs as the user of the job" {
    locks lib tool
    classify tool
    [ "$(grep -c '^run ' "$CALLS")" -eq 4 ]
    [ "$(grep -c -- "^run .* --user $(id -u):$(id -g) --cap-drop ALL --security-opt no-new-privileges " "$CALLS")" -eq 4 ]
}
