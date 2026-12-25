#!/usr/bin/env bash
# Lists every advisory that govulncheck reports for one side of a Go module. It judges nothing about a change: the
# caller (scripts/ci/audit-dependencies.sh) audits the base commit and the checkout and compares the two lists.
#
#   scripts/ci/dependency-class/go-advisories.sh <tree> <path of go.mod in the tree> <out.json>
#
# <tree> is the whole source tree of the side (the analysis reads the code, not only the lock file); it is copied and
# not changed. The output is
#   {"schema":1,"findings":[["<path of go.mod>","<module>","<advisory id>","<severity>",<fails the check>]]}
# sorted, one row per module and advisory. All three levels of a govulncheck finding count (module, package, symbol).
# The last value is true only when the code calls a vulnerable symbol: only that fails a check. The severity is
# "unknown", because the Go vulnerability database states none. "stdlib" and "toolchain" are modules of the list too.
# govulncheck runs with -test, so test dependencies are in the list.
#
# Nothing of a module is run. The source of the modules comes from proxy.golang.org, the advisories from vuln.go.dev.
# Needs bash, python3 (standard library only) and Docker. Exit status: 0 the list is complete (with or without
# findings); 1 the audit could not be completed (no output file); 2 usage.
set -euo pipefail

# product: the image holds the Go release whose standard library is audited; keep it at the release the product uses.
GO_IMAGE="golang:1.27.5-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa"
GOVULNCHECK="golang.org/x/vuln/cmd/govulncheck@v1.11.0"

if [ $# -ne 3 ]; then
    echo "usage: go-advisories.sh <tree> <path of go.mod> <out.json>" >&2
    exit 2
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/go-advisories.XXXXXX")
trap 'rm -rf -- "${work:?}"' EXIT

python3 -I - "$1" "$2" "$3" "$work" "$GO_IMAGE" "$GOVULNCHECK" <<'PYTHON'
import json
import os
import re
import shutil
import subprocess
import sys

NAME = "go-advisories"
tree, lock, out_path, WORK, IMAGE, TOOL = sys.argv[1:7]
WORK = os.path.realpath(WORK)


def stop(what):
    print("::error::%s: %s" % (NAME, what), flush=True)
    sys.exit(1)


def say(text):
    # Text of the tools may hold text of a module: no line of it is taken for a line of the pipeline.
    for line in text.splitlines():
        print("| " + line[:500], flush=True)


def run(label, directory, command):
    environment = {
        "HOME": WORK + "/home", "GOPATH": WORK + "/gopath", "GOMODCACHE": WORK + "/mod", "GOCACHE": WORK + "/gocache",
        "GOTMPDIR": WORK + "/tmp", "GOBIN": WORK + "/bin", "GOTOOLCHAIN": "local", "CGO_ENABLED": "0",
        "GOWORK": "off", "GOENV": "off", "GOTELEMETRY": "off", "GOVCS": "*:off", "GOPRIVATE": "", "GONOPROXY": "",
        "GONOSUMDB": "", "GOPROXY": "https://proxy.golang.org", "GOSUMDB": "sum.golang.org",
        "GOFLAGS": "-modcacherw",
    }
    if label == "scan":
        environment["GOFLAGS"] = "-modcacherw -mod=readonly"
    container = "go-advisories-%d-%s" % (os.getpid(), label)
    full = ["docker", "run", "--rm", "--init", "--name", container, "--user", "%d:%d" % (os.getuid(), os.getgid()),
            "--volume", "%s:%s" % (WORK, WORK), "--workdir", directory]
    for key in sorted(environment):
        full += ["--env", "%s=%s" % (key, environment[key])]
    for key in ("HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY"):
        full += ["--env", key]
    out, err = "%s/%s.out" % (WORK, label), "%s/%s.err" % (WORK, label)
    with open(out, "wb") as out_file, open(err, "wb") as err_file:
        try:
            status = subprocess.run(full + [IMAGE] + command, stdout=out_file, stderr=err_file, timeout=900).returncode
        except (OSError, subprocess.TimeoutExpired) as error:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            stop("%s did not end (%s)" % (label, type(error).__name__))
    if status != 0:
        say(open(err, encoding="utf-8", errors="replace").read()[-4000:])
        stop("%s ended with status %d" % (label, status))
    return open(out, encoding="utf-8", errors="replace").read()


if os.path.basename(lock) != "go.mod" or lock.startswith("/") or ".." in lock.split("/"):
    stop("not a go.mod of the tree")
if not os.path.isfile(os.path.join(tree, lock)):
    stop("the tree has no %s" % re.sub(r"[^A-Za-z0-9/_.-]", "?", lock))
for folder in ("home", "gopath", "mod", "gocache", "tmp", "bin"):
    os.mkdir(os.path.join(WORK, folder))
side = os.path.join(WORK, "side")
shutil.copytree(tree, side, symlinks=True, ignore=shutil.ignore_patterns(".git"))
module_dir = os.path.normpath(os.path.join(side, os.path.dirname(lock)))

run("install", WORK, ["go", "install", TOOL])
# govulncheck ends with 0 in the json format whatever it finds; every other status means it did not finish.
text = run("scan", module_dir, [WORK + "/bin/govulncheck", "-format", "json", "-test", "./..."])

try:
    decoder, messages, at = json.JSONDecoder(), [], 0
    while at < len(text):
        if text[at].isspace():
            at += 1
            continue
        message, at = decoder.raw_decode(text, at)
        messages.append(message)
    configs = [m["config"] for m in messages if "config" in m]
    if len(configs) != 1 or configs[0].get("scan_level") != "symbol" or not str(
            configs[0].get("protocol_version", "")).startswith("v1."):
        stop("the output of govulncheck has no known configuration")
    if configs[0].get("db") != "https://vuln.go.dev":
        stop("govulncheck read another database")
    if not any("SBOM" in m for m in messages):
        stop("govulncheck did not say what it scanned")
    found = {}
    for message in messages:
        if "finding" not in message:
            continue
        finding = message["finding"]
        advisory, frame = finding["osv"], finding["trace"][0]
        module = frame["module"]
        if not all(isinstance(v, str) and re.fullmatch(r"[A-Za-z0-9@/_.~+-]+", v) for v in (advisory, module)):
            stop("a finding has a name that cannot be read")
        found[(module, advisory)] = found.get((module, advisory), False) or bool(frame.get("function"))
except (ValueError, KeyError, IndexError, TypeError, AttributeError) as error:
    stop("the output of govulncheck cannot be read (%s)" % type(error).__name__)

rows = [[lock, module, advisory, "unknown", found[(module, advisory)]] for module, advisory in sorted(found)]
with open(out_path, "w", encoding="utf-8") as handle:
    json.dump({"schema": 1, "findings": rows}, handle)
print("%s: %s: %d advisories, %d of them called" % (NAME, lock, len(rows), sum(row[4] for row in rows)))
PYTHON
