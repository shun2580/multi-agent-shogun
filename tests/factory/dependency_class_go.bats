#!/usr/bin/env bats
# dependency_class_go.bats: the Go module classifier and the Go advisory list of the product template
# (templates/factory-product/repo/scripts/ci/dependency-class/go.sh and go-advisories.sh).
# docker is faked: the fake runs the go command on this host, with a module proxy made of fixture modules in place of
# proxy.golang.org, and takes the network away from a container that was started without one. No network, no Docker.
# Needs python3 and a Go toolchain 1.24 or later (GO_FIXTURE_TOOLCHAIN, default go1.27.5, already downloaded).

setup_file() {
    export MARK="$BATS_FILE_TMPDIR/mark" PROXY="$BATS_FILE_TMPDIR/proxy" SHARED_GOCACHE="$BATS_FILE_TMPDIR/gocache"
    local goroot
    goroot=$(GOTOOLCHAIN="${GO_FIXTURE_TOOLCHAIN:-go1.27.5}" GOPROXY=off go env GOROOT) || {
        echo "no Go toolchain ${GO_FIXTURE_TOOLCHAIN:-go1.27.5}" >&2
        return 1
    }
    export REAL_GO="$goroot/bin/go"
    write_proxy
}

write_proxy() {
    python3 -I - "$PROXY" "$MARK" <<'PY'
import json
import os
import sys
import zipfile

proxy, mark = sys.argv[1:3]


def publish(name, version, files, requires=()):
    folder = os.path.join(proxy, "example.com", name, "@v")
    os.makedirs(folder, exist_ok=True)
    module = "module example.com/%s\n\ngo 1.24\n" % name
    for other, wanted in requires:
        module += "\nrequire example.com/%s %s\n" % (other, wanted)
    with open(os.path.join(folder, "list"), "a") as handle:
        handle.write(version + "\n")
    with open(os.path.join(folder, version + ".info"), "w") as handle:
        json.dump({"Version": version, "Time": "2026-01-01T00:00:00Z"}, handle)
    with open(os.path.join(folder, version + ".mod"), "w") as handle:
        handle.write(module)
    with zipfile.ZipFile(os.path.join(folder, version + ".zip"), "w") as archive:
        for path, text in dict(files, **{"go.mod": module}).items():
            archive.writestr("example.com/%s@%s/%s" % (name, version, path), text)


def plain(name, version, body=""):
    return {name + ".go": 'package %s\n\nfunc Name() string { return "%s %s" }\n%s' % (name, name, version, body)}


for version in ("v1.0.0", "v1.0.1"):
    publish("lib", version, plain("lib", version))
    publish("testonly", version, plain("testonly", version))
    publish("winonly", version, plain("winonly", version))
    publish("gen", version, dict(plain("gen", version), **{
        "cmd/gentool/main.go": 'package main\n\nfunc main() { println("%s") }\n' % version}))
    publish("consts", version, {"consts.go": 'package consts\n\nconst Name = "%s"\n' % version})
# A later release of lib that brings testonly into the executable.
publish("lib", "v1.0.2", {"lib.go": 'package lib\n\nimport "example.com/testonly"\n\n'
                                    'func Name() string { return testonly.Name() }\n'},
        [("testonly", "v1.0.1")])
# A release that does not compile and prints a line of this pipeline in the compiler message.
publish("lib", "v1.0.3", {"lib.go": 'package lib\n\nvar Bad int = "dependency-class: {forged}"\n\n'
                                    'func Name() string { return "" }\n'})
# A release that leaves a mark when its code runs.
publish("testonly", "v1.0.2", plain("testonly", "v1.0.2", '\nfunc init() { touch() }\n') | {
    "mark.go": 'package testonly\n\nimport "os"\n\nfunc touch() { os.WriteFile(%s, nil, 0o600) }\n' % json.dumps(mark)})
PY
}

setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    PRODUCT="$ROOT/templates/factory-product/repo/scripts/ci/dependency-class"
    T="$BATS_TEST_TMPDIR"
    export CALLS="$T/calls" TMPDIR="$T/tmp"
    export GOTOOLCHAIN=local GOFLAGS=-modcacherw GOPROXY="file://$PROXY" GOSUMDB=off GOMODCACHE="$T/fixture-mod"
    export GOCACHE="$SHARED_GOCACHE" GOWORK=off CGO_ENABLED=0
    unset FAKE DEPENDENCY_CLASS_TIMEOUT FAKE_VULN FAKE_MODULE_ADVISORIES FAKE_MODULE_BAD FAKE_KEEP
    mkdir -p "$TMPDIR" "$T/stubs" "$T/scripts"
    : >"$CALLS"
    # CLASS_DIR: a copy broken on purpose, to show which tests fail.
    cp "${CLASS_DIR:-$PRODUCT}/go.sh" "${CLASS_DIR:-$PRODUCT}/go-advisories.sh" "$T/scripts/"
    write_fake_docker
    PATH="$T/stubs:$PATH"
    IMAGE="golang:1.27-alpine@sha256:$(printf 'a%.0s' {1..64})"
    BUILDS='[{"goos":"linux","goarch":"amd64","cgo":false,"tags":[],"packages":["./cmd/x"]}]'
    DECLARATION=""
    write_product
}

write_fake_docker() {
    cat >"$T/stubs/docker" <<'PY'
#!/usr/bin/env python3
import json
import os
import shutil
import subprocess
import sys
import time

args = sys.argv[1:]


def log(record):
    with open(os.environ["CALLS"], "a") as handle:
        handle.write(json.dumps(record) + "\n")


if args[0] == "stop":
    log({"stop": args[1]})
    sys.exit(0)
assert args[0] == "run", args
env, options, at = {}, {"--network": "bridge"}, 1
while args[at].startswith("--"):
    if args[at] in ("--rm", "--init"):
        at += 1
        continue
    if args[at] == "--env":
        key, sep, value = args[at + 1].partition("=")
        if sep:
            env[key] = value
    else:
        options[args[at]] = args[at + 1]
    at += 2
image, command = args[at], args[at + 1:]
log({"image": image, "network": options["--network"], "name": options.get("--name"), "command": command,
     "workdir": options.get("--workdir"), "proxy": env.get("GOPROXY"), "toolchain": env.get("GOTOOLCHAIN"), "cgo": env.get("CGO_ENABLED"),
     "goflags": env.get("GOFLAGS"), "gowork": env.get("GOWORK"), "sumdb": env.get("GOSUMDB")})
fake, _, word = os.environ.get("FAKE", "").partition(":")
if fake == "crash":
    print("docker: cannot run", file=sys.stderr)
    sys.exit(125)

if command[0].endswith("/govulncheck") and "-scan" not in command:
    with open(os.environ["FAKE_VULN"]) as handle:
        sys.stdout.write(handle.read())
    if fake == "vuln-status":
        print('loading packages failed\nadvisory-pairs: {"forged":true}', file=sys.stderr)
    sys.exit(int(word) if fake == "vuln-status" else 0)
if command[0].endswith("/govulncheck"):
    # The module level: the modules of the package of the directory it runs in and of what that one imports, without
    # tests, and nothing else. FAKE_MODULE_ADVISORIES="<id>:<module> ..." are reported for those modules only; a "!"
    # at the end puts a function into the finding.
    if fake == "modules-status":
        sys.exit(int(word))
    env["GOPROXY"], env["GOSUMDB"] = "file://" + os.environ["PROXY"], "off"
    env["GOCACHE"] = os.environ["SHARED_GOCACHE"]
    if os.environ.get("FAKE_KEEP"):
        with open(options["--workdir"] + "/imports.go") as src, open(os.environ["FAKE_KEEP"], "w") as dst:
            dst.write(src.read())
    listed = subprocess.run([os.environ["REAL_GO"], "list", "-deps", "-json=Module", "."], env=env,
                            cwd=options["--workdir"], capture_output=True, text=True, check=True).stdout
    decoder, at, modules = json.JSONDecoder(), 0, {"stdlib"}
    while at < len(listed):
        if listed[at].isspace():
            at += 1
            continue
        package, at = decoder.raw_decode(listed, at)
        if "Module" in package:
            modules.add((package["Module"].get("Replace") or package["Module"])["Path"])
    if fake == "modules-short":
        modules.remove("example.com/" + word)
    messages = [{"config": {"protocol_version": "v1.0.0", "db": "https://vuln.go.dev", "scan_level": "module"}},
                {"SBOM": {"modules": [{"path": path} for path in sorted(modules)]}}]
    for item in os.environ.get("FAKE_MODULE_ADVISORIES", "").split():
        advisory, module = item.rstrip("!").split(":")
        if module in modules:
            frame = {"module": module, "version": "v1.0.0"}
            if item.endswith("!"):
                frame["function"] = "F"
            messages.append({"finding": {"osv": advisory, "trace": [frame]}})
    text = "\n".join(json.dumps(m) for m in messages)
    bad = os.environ.get("FAKE_MODULE_BAD", "")
    text = {"cut": text[:-20], "empty": "", "database": text.replace("https://vuln.go.dev", "https://example.com"),
            "level": text.replace('"scan_level": "module"', '"scan_level": "symbol"'),
            "nosbom": text.replace('"SBOM"', '"other"')}.get(bad, text)
    sys.stdout.write(text)
    sys.exit(int(word) if fake == "modules-late" else 0)
assert command[0] == "go", command
if command[1] == "list" and fake == "list-fails":
    sys.exit(1)
if command[1] == "install":
    sys.exit(0)

# The network of the container: the fixture proxy stands for proxy.golang.org, and nothing is reached without it.
if env.get("GOPROXY", "").startswith("https:"):
    if options["--network"] == "none":
        env["GOPROXY"] = "file:///nonexistent"
    else:
        env["GOPROXY"] = "file://" + os.environ["PROXY"]
        env["GOSUMDB"] = "off"
build = command[1] == "build"
modcache, gocache = env["GOMODCACHE"], os.path.basename(env["GOCACHE"])
env["GOCACHE"] = os.environ["SHARED_GOCACHE"]  # the same results, only sooner
env["PATH"] = os.path.dirname(os.environ["REAL_GO"]) + ":/usr/bin:/bin"
if fake == "sleep" and build:
    time.sleep(30)
if fake == "cut-fails" and build and modcache.endswith("/cut"):
    sys.exit(1)
if fake == "broken-builds" and build and modcache.endswith("/broken"):
    env["GOMODCACHE"] = modcache[:-len("broken")] + "mod"
if fake == "absent-builds" and build and "/out/absent/" in " ".join(command):
    env["GOMODCACHE"] = modcache[:-len("cut")] + "mod"
status = subprocess.run([os.environ["REAL_GO"]] + command[1:], env=env, cwd=options["--workdir"],
                        stdout=subprocess.PIPE if command[1] == "version" else None).stdout \
    if command[1] == "version" else \
    subprocess.run([os.environ["REAL_GO"]] + command[1:], env=env, cwd=options["--workdir"]).returncode
if command[1] == "version":
    sys.stdout.write(status.decode())
    if fake == "version-m":
        print("\tdep\texample.com/ghost\tv1.0.0\th1:x=")
    sys.exit(0)
if status == 0 and fake == "no-download" and command[1:3] == ["mod", "download"]:
    base = os.path.join(modcache, "example.com")
    for name in os.listdir(base):
        if name == word or name.startswith(word + "@"):
            shutil.rmtree(os.path.join(base, name))
if status == 0 and build:
    output = command[command.index("-o") + 1]
    if fake == "blind-probe" and "/out/probe/" in output:
        # The build with the extra file gives the executable of the head side: a comparison that sees nothing.
        shutil.copyfile(output.replace("/out/probe/", "/out/head/"), output)
    extra = b""
    if fake == "noisy":
        extra = os.urandom(8)
    if fake == "cut-differs" and modcache.endswith("/cut"):
        extra = b"cut"
    if fake == "base-differs" and "base" in gocache:
        extra = b"base"
    if extra:
        with open(output, "ab") as handle:
            handle.write(extra)
sys.exit(status)
PY
    chmod +x "$T/stubs/docker"
}

# The product: lib and consts are in the executable, testonly and gen only in tests, winonly only on Windows.
write_product() {
    P="$T/product"
    mkdir -p "$P/cmd/x" "$P/internal/p" "$P/internal/w"
    cat >"$P/go.mod" <<'EOF'
module example.com/app

go 1.24

require (
	example.com/consts v1.0.0
	example.com/gen v1.0.0
	example.com/lib v1.0.0
	example.com/testonly v1.0.0
	example.com/winonly v1.0.0
)
EOF
    cat >"$P/cmd/x/main.go" <<'EOF'
package main

import (
	"example.com/consts"
	"example.com/lib"
)

func main() { println(lib.Name(), consts.Name) }
EOF
    echo 'package p' >"$P/internal/p/p.go"
    cat >"$P/internal/p/p_test.go" <<'EOF'
package p

import (
	"testing"

	"example.com/gen"
	"example.com/testonly"
)

func TestNames(t *testing.T) { t.Log(testonly.Name(), gen.Name()) }
EOF
    echo 'package w' >"$P/internal/w/w.go"
    printf 'package w\n\nimport "example.com/winonly"\n\nvar _ = winonly.Name\n' >"$P/internal/w/w_windows.go"
}

tidy() {
    (cd "$1" && GOFLAGS="-modcacherw -mod=mod" "$REAL_GO" mod tidy)
}

# change <module>=<version>...: the main side tree (tidied product) and the head side go.mod and go.sum.
change() {
    tidy "$P"
    mkdir -p "$T/head" "$T/headdir"
    cp -a "$P/." "$T/head/"
    local spec name version
    for spec in "$@"; do
        name=${spec%=*} version=${spec#*=}
        sed -i -E "s#^(\s*(require )?example.com/$name )v[0-9.]+#\1$version#" "$T/head/go.mod"
    done
    tidy "$T/head"
    cp "$T/head/go.mod" "$T/head/go.sum" "$T/headdir/"
}

request() {
    python3 -I - "$P" "$T/headdir" "$IMAGE" "$BUILDS" "$DECLARATION" "$T/request.json" <<'PY'
import json
import re
import sys

repo, headdir, image, builds, declaration, out = sys.argv[1:7]


def requires(folder):
    with open(folder + "/go.mod") as handle:
        return dict(re.findall(r"(example\.com/\S+) (v\S+)", handle.read()))


before, after = requires(repo), requires(headdir)
packages = [{"node": n, "name": n, "from": before.get(n, ""), "to": after.get(n, "")}
            for n in sorted(set(before) | set(after)) if before.get(n) != after.get(n)]
declared = json.loads(declaration) if declaration else {
    "schema": 1, "locks": [{"lock": "go.mod", "image": image, "builds": json.loads(builds)}]}
with open(out, "w") as handle:
    json.dump({"repo": repo, "headdir": headdir, "lock": "go.mod", "declaration": declared, "packages": packages}, handle)
PY
}

classify() {
    request
    run bash "$T/scripts/go.sh" "$T/request.json" "$T/answer.json"
    echo "$output"
    [ "$status" -eq 0 ]
}

# of <module>: "<class> <reason> <emptied> <read>"
of() {
    python3 -I -c '
import json, sys
for p in json.load(open(sys.argv[1]))["packages"]:
    if p["name"] == "example.com/" + sys.argv[2]:
        print(p["class"], p["reason"] or "-", p["emptied"], p["read"])
        assert p["node"] == p["name"] and p["published"] is None
' "$T/answer.json" "$1"
}

verdict() { of "$1" | cut -d' ' -f1,2; }

controls() {
    python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1]))["controls"]; print(c["compare"], c["read"])' \
        "$T/answer.json"
}

# calls <python expression over the list "calls" of docker runs>
calls() {
    python3 -I -c '
import json, sys
calls = [r for r in map(json.loads, open(sys.argv[1])) if "command" in r]
stops = [r for r in map(json.loads, open(sys.argv[1])) if "stop" in r]
assert eval(sys.argv[2]), calls
' "$CALLS" "$1"
}

@test "go: a module that only the tests use is class A" {
    change testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "A -" ]
    [ "$(of testonly | cut -d' ' -f4)" = 0 ]
    [ "$(of testonly | cut -d' ' -f3)" -gt 0 ]
    [ "$(controls)" = "ok ok" ]
}

@test "go: a module that this OS does not build is class A" {
    change winonly=v1.0.1
    classify
    [ "$(verdict winonly)" = "A -" ]
    [ "$(controls)" = "ok ok" ]
}

@test "go: several modules outside the executable are taken away together and all are class A" {
    change testonly=v1.0.1 winonly=v1.0.1 gen=v1.0.1
    classify
    [ "$(verdict testonly)" = "A -" ]
    [ "$(verdict winonly)" = "A -" ]
    [ "$(verdict gen)" = "A -" ]
}

@test "go: only the download has a network and every other go command runs with GOPROXY=off and without cgo" {
    change testonly=v1.0.1
    classify
    calls 'all(c["network"] == "bridge" and c["proxy"] == "https://proxy.golang.org" for c in calls if c["command"][1:3] == ["mod", "download"])'
    calls 'all(c["network"] == "none" and c["proxy"] == "off" and "-mod=readonly" in c["goflags"] for c in calls if c["command"][1:3] != ["mod", "download"])'
    calls 'all(c["toolchain"] == "local" and c["cgo"] == "0" and "@sha256:aaaa" in c["image"] for c in calls)'
    calls 'sum(c["command"][1:3] == ["mod", "download"] for c in calls) == 2'
    calls 'all("-trimpath" in c["command"] and "-buildvcs=false" in c["command"] for c in calls if c["command"][1] == "build")'
    calls 'not [c for c in calls if c["command"][1] in ("run", "test", "generate")]'
}

@test "go: a module that is in the executable goes to the owner" {
    change lib=v1.0.1
    classify
    [ "$(verdict lib)" = "owner shipped" ]
    [ "$(of lib | cut -d' ' -f4)" -gt 0 ]
}

@test "go: a module of constants only that the executable imports goes to the owner" {
    change consts=v1.0.1
    classify
    [ "$(verdict consts)" = "owner shipped" ]
}

@test "go: a module that only a declared build for another system compiles goes to the owner" {
    BUILDS='[{"goos":"linux","goarch":"amd64","cgo":false,"tags":[],"packages":["./cmd/x"]},{"goos":"windows","goarch":"amd64","cgo":false,"tags":[],"packages":["./internal/w","./cmd/x"]}]'
    printf 'package main\n\nimport _ "example.com/app/internal/w"\n' >"$P/cmd/x/w.go"
    change winonly=v1.0.1
    classify
    [ "$(verdict winonly)" = "owner shipped" ]
}

@test "go: a module that reaches the executable only on the pull request side goes to the owner" {
    change lib=v1.0.2 testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "owner shipped" ]
    [ "$(verdict lib)" = "owner shipped" ]
}

@test "go: beside a module of the executable a module of the tests is still told apart" {
    change lib=v1.0.1 testonly=v1.0.1
    classify
    [ "$(verdict lib)" = "owner shipped" ]
    [ "$(verdict testonly)" = "A -" ]
    [ "$(controls)" = "ok ok" ]
}

@test "go: a module of a tool line goes to the owner" {
    printf '\ntool example.com/gen/cmd/gentool\n' >>"$P/go.mod"
    change gen=v1.0.1
    classify
    [ "$(verdict gen)" = "owner build_tool" ]
}

@test "go: a module that go:generate runs with go run goes to the owner" {
    printf 'package p\n\n//go:generate go run example.com/gen/cmd/gentool\n' >"$P/internal/p/p.go"
    change gen=v1.0.1 testonly=v1.0.1
    classify
    [ "$(verdict gen)" = "owner build_tool" ]
    [ "$(verdict testonly)" = "A -" ]
}

@test "go: a module behind a local generator of go:generate goes to the owner" {
    mkdir -p "$P/internal/p/maker"
    printf 'package main\n\nimport "example.com/gen"\n\nfunc main() { println(gen.Name()) }\n' >"$P/internal/p/maker/main.go"
    printf 'package p\n\n//go:generate go run ./maker\n' >"$P/internal/p/p.go"
    change gen=v1.0.1
    classify
    [ "$(verdict gen)" = "owner build_tool" ]
}

@test "go: a module whose command go:generate calls by name goes to the owner" {
    printf 'package p\n\n//go:generate gentool -out x.go\n' >"$P/internal/p/p.go"
    change gen=v1.0.1 testonly=v1.0.1
    classify
    [ "$(verdict gen)" = "owner build_tool" ]
    [ "$(verdict testonly)" = "A -" ]
}

@test "go: a go:generate line that runs a shell cannot be judged" {
    printf 'package p\n\n//go:generate sh -c "make code"\n' >"$P/internal/p/p.go"
    change testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
}

@test "go: a module that a tools file imports for its side effect goes to the owner" {
    mkdir -p "$P/internal/tools"
    printf '//go:build tools\n\n// Package tools pins the tools.\npackage tools\n\nimport (\n\t_ "example.com/gen/cmd/gentool" // the generator\n)\n' \
        >"$P/internal/tools/tools.go"
    change gen=v1.0.1 testonly=v1.0.1
    classify
    [ "$(verdict gen)" = "owner build_tool" ]
    [ "$(verdict testonly)" = "A -" ]
}

@test "go: a module that a command outside the declared builds imports for its side effect goes to the owner" {
    mkdir -p "$P/cmd/other"
    printf 'package main\n\nimport _ "example.com/gen"\n\nfunc main() {}\n' >"$P/cmd/other/main.go"
    change gen=v1.0.1
    classify
    [ "$(verdict gen)" = "owner build_tool" ]
}

@test "go: a module that a test imports for its side effect stays class A" {
    printf 'package p\n\nimport _ "example.com/gen"\n' >"$P/internal/p/side_test.go"
    change gen=v1.0.1
    classify
    [ "$(verdict gen)" = "A -" ]
}

@test "go: a module that a Makefile runs with go run goes to the owner" {
    printf 'generate:\n\tgo run example.com/gen/cmd/gentool\n' >"$P/Makefile"
    change gen=v1.0.1 testonly=v1.0.1
    classify
    [ "$(verdict gen)" = "owner build_tool" ]
    [ "$(verdict testonly)" = "A -" ]
}

@test "go: a module that a Dockerfile or a workflow installs goes to the owner" {
    mkdir -p "$P/.github/workflows"
    printf 'FROM scratch\nRUN go install example.com/gen/cmd/gentool@v1.0.0\n' >"$P/Dockerfile"
    printf 'jobs:\n  a:\n    steps:\n      - run: "go run example.com/testonly"\n' >"$P/.github/workflows/ci.yml"
    change gen=v1.0.1 testonly=v1.0.1
    classify
    [ "$(verdict gen)" = "owner build_tool" ]
    [ "$(verdict testonly)" = "owner build_tool" ]
}

@test "go: a module that only a Markdown file names stays class A" {
    printf 'Run `go run example.com/gen/cmd/gentool` now and then. See example.com/gen.\n' >"$P/README.md"
    change gen=v1.0.1
    classify
    [ "$(verdict gen)" = "A -" ]
}

@test "go: a path that only begins or ends like a module does not name it" {
    printf 'a:\n\tgo run example.com/general/x example.com/gen-extra example.com/gen.v2 my.example.com/gen xexample.com/gen\n' \
        >"$P/Makefile"
    mkdir -p "$P/testdata"
    printf 'package x\n\nimport _ "example.com/generator"\n' >"$P/testdata/x.go"
    change gen=v1.0.1
    classify
    [ "$(verdict gen)" = "A -" ]
}

@test "go: a module that a file of another system imports by name stays class A" {
    printf 'package w\n\nimport alias "example.com/winonly"\n\nvar _ = alias.Name\n' >"$P/internal/w/w_windows.go"
    change winonly=v1.0.1
    classify
    [ "$(verdict winonly)" = "A -" ]
}

@test "common: a link that leaves the repository cannot be judged" {
    echo nothing >"$T/outside.txt"
    ln -s "$T/outside.txt" "$P/settings"
    change testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: a link leaves the repository' <<<"$output"
}

@test "go: a list of go version -m that differs from go list cannot be judged" {
    change testonly=v1.0.1
    export FAKE=version-m
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: go version -m and go list do not agree' <<<"$output"
}

@test "common: a module of which no file could be taken away goes to the owner" {
    change testonly=v1.0.1
    export FAKE=no-download:testonly
    classify
    [ "$(verdict testonly)" = "owner nothing_removed" ]
}

@test "common: a build without a module of the product that does not fail spoils the reading control" {
    change testonly=v1.0.1
    export FAKE=broken-builds
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    [ "$(controls)" = "failed failed" ]
}

# A product whose executable holds no module from outside: the tests alone use lib and consts.
without_modules() {
    printf 'package main\n\nfunc main() { println("x") }\n' >"$P/cmd/x/main.go"
    printf 'package p\n\nimport (\n\t_ "example.com/consts"\n\t_ "example.com/lib"\n)\n' >"$P/internal/p/q_test.go"
}

@test "common: a product without a module from outside proves the removal with an import of a candidate" {
    without_modules
    change testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "A -" ]
    [ "$(controls)" = "ok ok" ]
    calls 'sum("/out/absent/" in " ".join(c["command"]) for c in calls) == 1'
}

@test "common: an import of a removed module that still builds spoils the reading control" {
    without_modules
    change testonly=v1.0.1
    export FAKE=absent-builds
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    [ "$(controls)" = "failed failed" ]
}

@test "common: a comparison that does not see a change spoils the comparison control" {
    change testonly=v1.0.1
    export FAKE=blind-probe
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    [ "$(controls)" = "failed ok" ]
}

@test "go: a build without the modules that fails means they are read while building" {
    change testonly=v1.0.1
    export FAKE=cut-fails
    classify
    [ "$(verdict testonly)" = "owner read_while_building" ]
}

@test "go: an executable that differs without the modules goes to the owner" {
    change testonly=v1.0.1
    export FAKE=cut-differs
    classify
    [ "$(verdict testonly)" = "owner output_differs" ]
}

@test "go: an executable that differs from the one of the main side goes to the owner" {
    change testonly=v1.0.1
    export FAKE=base-differs
    classify
    [ "$(verdict testonly)" = "owner output_differs" ]
}

@test "go: a build that does not repeat itself goes to the owner as unstable" {
    change testonly=v1.0.1
    export FAKE=noisy
    classify
    [ "$(verdict testonly)" = "owner output_unstable" ]
}

@test "common: without a declaration, a digest or a build without cgo nothing is judged" {
    change testonly=v1.0.1
    local bad
    for bad in '{"schema":1,"locks":[]}' \
        '{"schema":1,"locks":[{"lock":"go.mod","image":"golang:1.27-alpine","builds":[{"goos":"linux","goarch":"amd64","cgo":false,"tags":[],"packages":["./cmd/x"]}]}]}' \
        "{\"schema\":1,\"locks\":[{\"lock\":\"go.mod\",\"image\":\"$IMAGE\",\"builds\":[]}]}" \
        "{\"schema\":1,\"locks\":[{\"lock\":\"go.mod\",\"image\":\"$IMAGE\",\"builds\":[{\"goos\":\"linux\",\"goarch\":\"amd64\",\"cgo\":true,\"tags\":[],\"packages\":[\"./cmd/x\"]}]}]}" \
        "{\"schema\":1,\"locks\":[{\"lock\":\"go.mod\",\"image\":\"$IMAGE\",\"builds\":[{\"goos\":\"linux\",\"goarch\":\"amd64\",\"cgo\":false,\"tags\":[],\"packages\":[\"-exec=x\"]}]}]}" \
        '[]'; do
        DECLARATION=$bad
        classify
        [ "$(verdict testonly)" = "owner not_declared" ]
    done
    calls 'calls == []'
}

@test "common: a tool that fails to run sends every module to the owner" {
    change testonly=v1.0.1 winonly=v1.0.1
    export FAKE=crash
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    [ "$(verdict winonly)" = "owner cannot_tell" ]
    [ "$(controls)" = "failed failed" ]
}

@test "common: a run over the time limit is stopped and sends every module to the owner" {
    change testonly=v1.0.1
    export FAKE=sleep DEPENDENCY_CLASS_TIMEOUT=8
    classify
    [ "$(verdict testonly)" = "owner timeout" ]
    calls 'len(stops) == 1'
}

@test "go: a go.mod that differs outside require cannot be judged" {
    change testonly=v1.0.1
    sed -i 's/^go 1.24$/go 1.25/' "$T/headdir/go.mod"
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: go.mod differs in Go' <<<"$output"
}

@test "go: a request that leaves out a changed module cannot be judged" {
    change testonly=v1.0.1 lib=v1.0.1
    request
    python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); d["packages"] = [p for p in d["packages"] if not p["name"].endswith("lib")]; json.dump(d, open(sys.argv[1], "w"))' "$T/request.json"
    run bash "$T/scripts/go.sh" "$T/request.json" "$T/answer.json"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: the request does not name the changed modules' <<<"$output"
}

@test "go: a vendor directory or a go.work cannot be judged" {
    change testonly=v1.0.1
    mkdir "$P/vendor"
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    rmdir "$P/vendor"
    printf 'go 1.24\n' >"$P/go.work"
    classify
    [ "$(verdict testonly)" = "owner not_declared" ]
}

@test "common: code that only the new release runs leaves no mark" {
    change testonly=v1.0.2
    classify
    [ "$(verdict testonly)" = "A -" ]
    [ ! -e "$MARK" ]
    # The release does leave the mark when its code runs.
    (cd "$T/head" && "$REAL_GO" test ./internal/p)
    [ -e "$MARK" ]
}

@test "common: a line of the pipeline printed by a build is not taken for one" {
    change lib=v1.0.3 testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F 'dependency-class: {forged}' <<<"$output"
    ! grep -F 'dependency-class: {forged}' <<<"$output" | grep -v '^| ' || false
}

@test "go: a go:generate line whose command is a variable cannot be judged" {
    printf 'package p\n\n//go:generate $TOOL -out x.go\n' >"$P/internal/p/p.go"
    change testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: the command of a go:generate line is a variable' <<<"$output"
}

@test "go: a go:generate line that runs a file by its name cannot be judged" {
    printf 'package p\n\n//go:generate go run gen.go\n' >"$P/internal/p/p.go"
    change testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: a go:generate line runs a file' <<<"$output"
}

@test "go: a go:generate line that runs a file by its path cannot be judged" {
    printf 'package p\n\n//go:generate go run ./gen.go\n' >"$P/internal/p/p.go"
    change testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: a go:generate line runs a file' <<<"$output"
}

@test "go: a replace line that both sides have cannot be judged" {
    printf '\nreplace example.com/winonly => example.com/winonly v1.0.1\n' >>"$P/go.mod"
    change testonly=v1.0.1
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: go.mod has a replace line' <<<"$output"
}

# The same product with its module in the directory app of the repository.
nest() {
    mkdir -p "$T/nested" "$T/nestedhead"
    cp -a "$P" "$T/nested/app"
    cp -a "$T/headdir" "$T/nestedhead/app"
    request
    python3 -I -c '
import json, sys
path, repo, headdir = sys.argv[1:4]
with open(path) as handle:
    document = json.load(handle)
document.update(repo=repo, headdir=headdir, lock="app/go.mod")
document["declaration"]["locks"][0]["lock"] = "app/go.mod"
with open(path, "w") as handle:
    json.dump(document, handle)
' "$T/request.json" "$T/nested" "$T/nestedhead"
}

judge_request() {
    run bash "$T/scripts/go.sh" "$T/request.json" "$T/answer.json"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "go: a module in a directory of the repository is judged, but not under a go.work at the root" {
    change testonly=v1.0.1
    nest
    judge_request
    [ "$(verdict testonly)" = "A -" ]
    printf 'go 1.24\n' >"$T/nested/go.work"
    judge_request
    [ "$(verdict testonly)" = "owner not_declared" ]
    grep -F '| cannot judge: the repository has a go.work' <<<"$output"
}

@test "go: a go.work anywhere in the repository is refused" {
    change testonly=v1.0.1
    nest
    mkdir -p "$T/nested/.git/refs/heads"
    printf '0\n' >"$T/nested/.git/refs/heads/go.work"
    judge_request
    [ "$(verdict testonly)" = "A -" ]
    # in the directory of the module
    printf 'go 1.24\n' >"$T/nested/app/go.work"
    judge_request
    [ "$(verdict testonly)" = "owner not_declared" ]
    rm "$T/nested/app/go.work"
    # in a directory that has nothing to do with the module
    mkdir -p "$T/nested/other/deeper"
    printf 'go 1.24\n' >"$T/nested/other/deeper/go.work"
    judge_request
    [ "$(verdict testonly)" = "owner not_declared" ]
    rm "$T/nested/other/deeper/go.work"
    # a directory and a link of that name count as well
    mkdir "$T/nested/other/go.work"
    judge_request
    [ "$(verdict testonly)" = "owner not_declared" ]
    rmdir "$T/nested/other/go.work"
    ln -s nothing "$T/nested/other/go.work"
    judge_request
    [ "$(verdict testonly)" = "owner not_declared" ]
}

@test "go: a go.work between the root and the module is refused" {
    # a/go.work makes a/b build with a local module that imports what only a test of a/b imports
    change testonly=v1.0.1
    nest
    mkdir -p "$T/nested/a/mylib" "$T/nestedhead/a"
    mv "$T/nested/app" "$T/nested/a/b"
    mv "$T/nestedhead/app" "$T/nestedhead/a/b"
    python3 -I -c '
import json, sys
with open(sys.argv[1]) as handle:
    document = json.load(handle)
document["lock"] = document["declaration"]["locks"][0]["lock"] = "a/b/go.mod"
with open(sys.argv[1], "w") as handle:
    json.dump(document, handle)
' "$T/request.json"
    printf 'module example.com/mylib\n\ngo 1.24\n' >"$T/nested/a/mylib/go.mod"
    printf 'package mylib\n\nimport "example.com/testonly"\n\nvar Name = testonly.Name\n' >"$T/nested/a/mylib/lib.go"
    printf 'go 1.24\n\nuse (\n\t./b\n\t./mylib\n)\n' >"$T/nested/a/go.work"
    judge_request
    [ "$(verdict testonly)" = "owner not_declared" ]
}

# The go:generate lines below each run a tool of a module in a form of its own.
@test "go: every form in which go:generate may run a module keeps it from class A" {
    mkdir -p "$P/internal/p/maker"
    printf 'package main\n\nimport "example.com/gen"\n\nfunc main() { println(gen.Name()) }\n' >"$P/internal/p/maker/main.go"
    printf 'gen:\n\tgentool -out x.go\n' >"$P/Makefile"
    printf '#!/bin/sh\ngentool -out x.go\n' >"$P/internal/p/gen.sh"
    change gen=v1.0.1
    local form line reason
    local forms=(
        $'//go:generate\tgo run example.com/gen/cmd/gentool|build_tool'
        '//go:generate make gen|cannot_tell'
        '//go:generate ./gen.sh|cannot_tell'
        '//go:generate mockgen -destination=m.go example.com/gen Namer|build_tool'
        '//go:generate go -C maker run .|cannot_tell'
        '//go:generate go run -tags x ./maker|cannot_tell'
        '//go:generate go run $MAKER|cannot_tell'
    )
    for form in "${forms[@]}"; do
        line=${form%|*} reason=${form##*|}
        printf 'package p\n\n%s\n' "$line" >"$P/internal/p/p.go"
        classify
        echo "form: $line"
        [ "$(verdict gen)" = "owner $reason" ]
    done
}

@test "go: every command that may run anything is refused in go:generate" {
    change testonly=v1.0.1
    local command
    for command in sh bash dash zsh env make python python3.12 perl ruby node xargs awk ./x.sh; do
        printf 'package p\n\n//go:generate %s code\n' "$command" >"$P/internal/p/p.go"
        classify
        echo "command: $command"
        [ "$(verdict testonly)" = "owner cannot_tell" ]
    done
}

@test "go: a command of a module of a later major version is found by its name without the version" {
    local version folder
    for version in v2.0.0 v2.0.1; do
        folder="$PROXY/example.com/tool/v2/@v"
        mkdir -p "$folder"
        python3 -I - "$folder" "$version" <<'PY'
import json
import sys
import zipfile

folder, version = sys.argv[1:3]
module = "module example.com/tool/v2\n\ngo 1.24\n"
with open(folder + "/list", "a") as handle:
    handle.write(version + "\n")
with open(folder + "/" + version + ".info", "w") as handle:
    json.dump({"Version": version, "Time": "2026-01-01T00:00:00Z"}, handle)
with open(folder + "/" + version + ".mod", "w") as handle:
    handle.write(module)
with zipfile.ZipFile(folder + "/" + version + ".zip", "w") as archive:
    for path, text in {"go.mod": module, "main.go": 'package main\n\nfunc main() { println("%s") }\n' % version,
                       "lib/lib.go": 'package lib\n\nconst Name = "%s"\n' % version}.items():
        archive.writestr("example.com/tool/v2@%s/%s" % (version, path), text)
PY
    done
    sed -i 's#example.com/winonly v1.0.0#example.com/winonly v1.0.0\n\texample.com/tool/v2 v2.0.0#' "$P/go.mod"
    printf 'package p\n\nimport (\n\t"testing"\n\n\t"example.com/tool/v2/lib"\n)\n\nfunc TestTool(t *testing.T) { t.Log(lib.Name) }\n' >"$P/internal/p/tool_test.go"
    printf 'package p\n\n//go:generate tool -out x.go\n' >"$P/internal/p/p.go"
    change tool/v2=v2.0.1
    classify
    [ "$(verdict tool/v2)" = "owner build_tool" ]
}

@test "go: an import path written with an escape in a tools file cannot be judged" {
    mkdir -p "$P/internal/tools"
    printf '//go:build tools\n\npackage tools\n\nimport _ "example.com/g\\x65n/cmd/gentool"\n' >"$P/internal/tools/tools.go"
    change gen=v1.0.1
    classify
    [ "$(verdict gen)" = "owner cannot_tell" ]
    grep -F '| cannot judge: an import cannot be read' <<<"$output"
}

@test "go: a lock file declared twice is not declared" {
    # the second entry ships testonly; reading only the first one would not see it
    mkdir -p "$P/cmd/y"
    printf 'package main\n\nimport "example.com/testonly"\n\nfunc main() { println(testonly.Name()) }\n' >"$P/cmd/y/main.go"
    change testonly=v1.0.1
    local entry="{\"lock\":\"go.mod\",\"image\":\"$IMAGE\",\"builds\":[{\"goos\":\"linux\",\"goarch\":\"amd64\",\"cgo\":false,\"tags\":[],\"packages\":"
    DECLARATION="{\"schema\":1,\"locks\":[$entry[\"./cmd/x\"]}]},$entry[\"./cmd/y\"]}]}]}"
    classify
    [ "$(verdict testonly)" = "owner not_declared" ]
}

@test "go: a build whose system or processor is empty is not declared" {
    change winonly=v1.0.1
    local goos goarch
    for goos in '|amd64' 'linux|'; do
        goarch=${goos#*|} goos=${goos%|*}
        BUILDS="[{\"goos\":\"$goos\",\"goarch\":\"$goarch\",\"cgo\":false,\"tags\":[],\"packages\":[\"./cmd/x\"]}]"
        classify
        [ "$(verdict winonly)" = "owner not_declared" ]
    done
}

@test "common: a new release that was not downloaded is not taken as removed" {
    change testonly=v1.0.1
    export FAKE=no-download:testonly@v1.0.1
    classify
    [ "$(verdict testonly)" = "owner nothing_removed" ]
}

@test "go: a lock path from the root of the system cannot be judged and nothing there is touched" {
    change testonly=v1.0.1
    request
    # without "..", which the path of a temporary directory may have and which is refused for its own reason
    local victim
    victim="$(realpath "$T")/victim"
    mkdir "$victim"
    cp "$P/go.mod" "$P/go.sum" "$victim/"
    edit_request "d['lock'] = d['declaration']['locks'][0]['lock'] = '$victim/go.mod'"
    judge_request
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: the lock file is not a go.mod of the repository' <<<"$output"
    cmp "$P/go.mod" "$victim/go.mod"
}

# edit_request <python statements over the dictionary "d">
edit_request() {
    python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(d, open(sys.argv[1], "w"))' \
        "$T/request.json" "$1"
}

@test "go: a version of the request that is not the one of go.mod cannot be judged" {
    change testonly=v1.0.1
    request
    edit_request 'd["packages"][0]["from"] = "v0.9.0"'
    judge_request
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: a version of the request is not the one of go.mod' <<<"$output"
}

@test "go: a lock path that leaves the repository cannot be judged" {
    change testonly=v1.0.1
    request
    edit_request 'd["lock"] = d["declaration"]["locks"][0]["lock"] = "../go.mod"'
    judge_request
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: the lock file is not a go.mod of the repository' <<<"$output"
}

@test "go: a go.mod of the head side that is a link cannot be judged" {
    change testonly=v1.0.1
    mv "$T/headdir/go.mod" "$T/elsewhere.mod"
    ln -s "$T/elsewhere.mod" "$T/headdir/go.mod"
    classify
    [ "$(verdict testonly)" = "owner cannot_tell" ]
    grep -F '| cannot judge: go.mod of the head side is not a file' <<<"$output"
}

# ---- go-advisories.sh ----

vuln_output() {
    export FAKE_VULN="$T/vuln.json"
    python3 -I - "$FAKE_VULN" "$@" <<'PY'
import json
import sys

out, findings = sys.argv[1], sys.argv[2:]
messages = [{"config": {"protocol_version": "v1.0.0", "scanner_name": "govulncheck", "db": "https://vuln.go.dev",
                        "scan_level": "symbol"}}, {"progress": {"message": "Scanning"}}, {"SBOM": {"modules": []}}]
for item in findings:
    level, advisory, module = item.split(":")
    frame = {"module": module, "version": "v1.0.0"}
    if level != "module":
        frame["package"] = module + "/p"
    if level == "symbol":
        frame["function"] = "F"
    messages.append({"finding": {"osv": advisory, "trace": [frame]}})
with open(out, "w") as handle:
    handle.write("\n".join(json.dumps(m, indent=2) for m in messages))
PY
}

advisories() {
    [ -f "$P/go.sum" ] || tidy "$P"
    run bash "$T/scripts/go-advisories.sh" "$P" go.mod "$T/advisories.json"
    echo "$output"
}

rows() {
    python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); assert d["schema"] == 1; [print(*r) for r in d["findings"]]' \
        "$T/advisories.json"
}

@test "adv: a finding of each of the three levels is listed and only a called one fails a check" {
    vuln_output module:GO-1:example.com/gen package:GO-2:example.com/testonly symbol:GO-3:example.com/lib \
        module:GO-4:stdlib
    advisories
    [ "$status" -eq 0 ]
    [ "$(rows)" = "go.mod example.com/gen GO-1 unknown False
go.mod example.com/lib GO-3 unknown True
go.mod example.com/testonly GO-2 unknown False
go.mod stdlib GO-4 unknown False" ]
}

@test "adv: one advisory reported at several levels is one row that fails when one level is called" {
    vuln_output module:GO-1:example.com/lib symbol:GO-1:example.com/lib package:GO-1:example.com/lib
    advisories
    [ "$status" -eq 0 ]
    [ "$(rows)" = "go.mod example.com/lib GO-1 unknown True" ]
}

@test "adv: an audit without findings is an empty list, run with the tests of the module" {
    vuln_output
    advisories
    [ "$status" -eq 0 ]
    [ -z "$(rows)" ]
    calls '[c["command"][1:] for c in calls if c["command"][0].endswith("/govulncheck")] == [["-format", "json", "-test", "./..."], ["-format", "json", "-scan", "module"]]'
    calls '[c["command"] for c in calls if c["command"][:2] == ["go", "install"]] == [["go", "install", "golang.org/x/vuln/cmd/govulncheck@v1.11.0"]]'
}

@test "adv: every step of the audit keeps to its own go settings" {
    # no workspace, no other toolchain, the checksum database, and go.mod left as it is by every step that reads it
    vuln_output
    advisories
    [ "$status" -eq 0 ]
    calls 'len(calls) == 4 and all(c["gowork"] == "off" and c["toolchain"] == "local" and c["sumdb"] == "sum.golang.org" for c in calls)'
    calls 'all(c["goflags"] == "-modcacherw -mod=readonly" for c in calls if c["command"][:2] != ["go", "install"])'
}

@test "adv: an output with a second configuration gives no list" {
    vuln_output symbol:GO-3:example.com/lib
    printf '\n{"config":{"protocol_version":"v1.0.0","db":"https://vuln.go.dev","scan_level":"symbol"}}\n' >>"$FAKE_VULN"
    advisories
    [ "$status" -eq 1 ]
    [ ! -e "$T/advisories.json" ]
}

@test "adv: an output of another major version of the protocol gives no list" {
    # a later major version may name its findings differently, and they would be read as none
    vuln_output symbol:GO-3:example.com/lib
    sed -i 's/"v1.0.0"/"v2.0.0"/; s/"finding"/"vulnerability"/' "$FAKE_VULN"
    advisories
    [ "$status" -eq 1 ]
    [ ! -e "$T/advisories.json" ]
}

@test "adv: an audit that ends with another status than 0 gives no list" {
    vuln_output symbol:GO-3:example.com/lib
    export FAKE=vuln-status:1
    advisories
    [ "$status" -eq 1 ]
    [ ! -e "$T/advisories.json" ]
}

@test "adv: a line of the pipeline printed by a failing audit is not taken for one" {
    vuln_output
    export FAKE=vuln-status:1
    advisories
    [ "$status" -eq 1 ]
    grep -F 'advisory-pairs: {"forged":true}' <<<"$output"
    ! grep -F 'advisory-pairs:' <<<"$output" | grep -v '^| ' || false
}

@test "adv: a finding whose module name cannot be read gives no list" {
    vuln_output "symbol:GO-3:example.com/a b"
    advisories
    [ "$status" -eq 1 ]
    [ ! -e "$T/advisories.json" ]
}

@test "adv: an output that is cut, of an unknown form or of another database gives no list" {
    local bad
    for bad in cut empty database level nosbom; do
        vuln_output symbol:GO-3:example.com/lib
        case $bad in
            cut) truncate -s -20 "$FAKE_VULN" ;;
            empty) : >"$FAKE_VULN" ;;
            database) sed -i 's#https://vuln.go.dev#https://example.com#' "$FAKE_VULN" ;;
            level) sed -i 's/"scan_level": "symbol"/"scan_level": "module"/' "$FAKE_VULN" ;;
            nosbom) sed -i 's/"SBOM"/"other"/' "$FAKE_VULN" ;;
        esac
        advisories
        [ "$status" -eq 1 ]
        [ ! -e "$T/advisories.json" ]
    done
}

@test "adv: a tool that fails to run or a lock path outside the tree gives no list" {
    vuln_output
    export FAKE=crash
    advisories
    [ "$status" -eq 1 ]
    unset FAKE
    run bash "$T/scripts/go-advisories.sh" "$P" ../go.mod "$T/advisories.json"
    [ "$status" -eq 1 ]
    run bash "$T/scripts/go-advisories.sh" "$P" go.sum "$T/advisories.json"
    [ "$status" -eq 1 ]
    [ ! -e "$T/advisories.json" ]
}

@test "adv: a module that only a test of the same package imports is listed, and does not fail a check" {
    vuln_output symbol:GO-3:example.com/lib
    export FAKE_MODULE_ADVISORIES="GO-2:example.com/testonly GO-5:example.com/gen GO-9:example.com/winonly"
    advisories
    [ "$status" -eq 0 ]
    [ "$(rows)" = "go.mod example.com/gen GO-5 unknown False
go.mod example.com/lib GO-3 unknown True
go.mod example.com/testonly GO-2 unknown False" ]
}

@test "adv: only the first scan says what fails a check, and a pair of both scans is one row" {
    vuln_output symbol:GO-3:example.com/lib package:GO-6:example.com/consts
    export FAKE_MODULE_ADVISORIES="GO-3:example.com/lib GO-6:example.com/consts! GO-7:example.com/lib!"
    advisories
    [ "$status" -eq 0 ]
    [ "$(rows)" = "go.mod example.com/consts GO-6 unknown False
go.mod example.com/lib GO-3 unknown True
go.mod example.com/lib GO-7 unknown False" ]
}

@test "adv: the second scan runs on a package that imports what the tests import, written into the copy only" {
    vuln_output
    advisories
    [ "$status" -eq 0 ]
    calls 'len([c for c in calls if "-scan" in c["command"]]) == 1 and all(c["workdir"].rsplit("/", 2)[-2] == "side" and c["workdir"].rsplit("/", 1)[-1].startswith("zzadvisories") for c in calls if "-scan" in c["command"])'
    calls 'all(c["goflags"] == "-modcacherw -mod=readonly" for c in calls if "-scan" in c["command"] or c["command"][:2] == ["go", "list"])'
    calls '[c["command"][:4] for c in calls if c["command"][:2] == ["go", "list"]] == [["go", "list", "-test", "-deps"]]'
    ! find "$P" -name 'zzadvisories*' | grep -q . || false
}

@test "adv: a second scan that cannot be run or read gives no list" {
    local bad
    for bad in modules-status:1 modules-late:1 list-fails; do
        vuln_output symbol:GO-3:example.com/lib
        export FAKE=$bad
        advisories
        [ "$status" -eq 1 ]
        [ ! -e "$T/advisories.json" ]
    done
    unset FAKE
    for bad in cut empty database level nosbom; do
        vuln_output symbol:GO-3:example.com/lib
        export FAKE_MODULE_BAD=$bad
        advisories
        [ "$status" -eq 1 ]
        [ ! -e "$T/advisories.json" ]
    done
}

@test "adv: a second scan that did not look at a module of the tests gives no list" {
    vuln_output
    export FAKE=modules-short:testonly
    advisories
    [ "$status" -eq 1 ]
    [ ! -e "$T/advisories.json" ]
    grep -F '| not looked at: example.com/testonly' <<<"$output"
}

@test "adv: a replaced module is looked for under the name of what replaces it" {
    mkdir -p "$P/third/lib"
    printf 'module example.com/lib\n\ngo 1.24\n' >"$P/third/lib/go.mod"
    printf 'package lib\n\nfunc Name() string { return "" }\n' >"$P/third/lib/lib.go"
    printf '\nreplace example.com/lib => ./third/lib\n' >>"$P/go.mod"
    vuln_output
    advisories
    [ "$status" -eq 0 ]
    [ -z "$(rows)" ]
}

@test "adv: a module directory that is a link out of the copy is not written to" {
    tidy "$P"
    mv "$P" "$T/outside"
    mkdir "$P"
    ln -s "$T/outside" "$P/sub"
    vuln_output
    run bash "$T/scripts/go-advisories.sh" "$P" sub/go.mod "$T/advisories.json"
    echo "$output"
    [ "$status" -eq 1 ]
    grep -F 'the module is not a directory of the tree' <<<"$output"
    [ ! -e "$T/advisories.json" ]
    ! find "$T/outside" -name 'zzadvisories*' | grep -q . || false
}

@test "adv: a module below the root of the tree is scanned as a module of its own" {
    tidy "$P"
    mv "$P" "$T/moved"
    mkdir "$P"
    mv "$T/moved" "$P/sub"
    vuln_output
    export FAKE_MODULE_ADVISORIES="GO-2:example.com/testonly"
    run bash "$T/scripts/go-advisories.sh" "$P" sub/go.mod "$T/advisories.json"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(rows)" = "sub/go.mod example.com/testonly GO-2 unknown False" ]
}

@test "adv: the package of the second scan imports only what a package or a test of the module imports itself" {
    # a package that only another module imports, and that could not be imported from here
    mkdir -p "$P/third/lib/internal/deep"
    printf 'module example.com/lib\n\ngo 1.24\n' >"$P/third/lib/go.mod"
    printf 'package lib\n\nimport "example.com/lib/internal/deep"\n\nfunc Name() string { return deep.Name }\n' >"$P/third/lib/lib.go"
    printf 'package deep\n\nconst Name = ""\n' >"$P/third/lib/internal/deep/deep.go"
    printf '\nreplace example.com/lib => ./third/lib\n' >>"$P/go.mod"
    vuln_output
    mkdir -p "$T/keep"
    export FAKE_KEEP="$T/keep/imports.go"
    advisories
    [ "$status" -eq 0 ]
    [ "$(cat "$T/keep/imports.go")" = 'package advisories

import _ "example.com/consts"
import _ "example.com/gen"
import _ "example.com/lib"
import _ "example.com/testonly"' ]
}

@test "adv: a module without an import from outside has no second scan" {
    printf 'module example.com/app\n\ngo 1.24\n' >"$P/go.mod"
    rm "$P/internal/p/p_test.go" "$P/internal/w/w_windows.go"
    printf 'package main\n\nfunc main() {}\n' >"$P/cmd/x/main.go"
    vuln_output module:GO-4:stdlib
    advisories
    [ "$status" -eq 0 ]
    [ "$(rows)" = "go.mod stdlib GO-4 unknown False" ]
    calls 'not any("-scan" in c["command"] for c in calls)'
}
