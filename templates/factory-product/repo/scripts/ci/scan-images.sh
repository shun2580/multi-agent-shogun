#!/usr/bin/env bash
# Scans container images for known vulnerabilities with Grype.
#
#   scripts/ci/scan-images.sh [--base=<commit>] [--image=<reference>]
#
# Without --image: every image the tracked Dockerfiles and compose files take from a registry (the list that
# scripts/ci/check-image-pins.sh --list reads from them, so a new one is scanned without editing a list), and every
# image of BUILDS below. A tracked Dockerfile that BUILDS does not name fails the scan; which files are Dockerfiles is
# decided by scripts/ci/check-image-pins.sh --dockerfiles, the code that also decides which Dockerfiles have their pins
# checked, so a name that is read for pins and not scanned cannot exist. With --image only that reference is pulled and
# scanned.
#
# The exceptions, the OpenVEX document .github/image-scan.openvex.json, are checked first
# (scripts/ci/check-image-exceptions.sh) and then given to Grype with --vex. A statement of status not_affected that
# matches a finding takes it out of the failure; the finding is still listed, marked as excepted. A statement names the
# image by its digest (pkg:oci/<name>@sha256:<digest>, which the exceptions check enforces), and a finding is excepted
# only when the digest of the image that was scanned is one the statement names: whatever Grype itself matched, a
# statement does not cover another image. An image the scan builds (BUILDS) has no digest to name, so nothing excepts
# its findings. With no --image, a statement that names the digest of no scanned image fails the scan: it would
# except nothing.
#
# Without --base, and with a --base that is empty or all zeros (the daily run, a run started by hand, a push to main),
# the scan fails on every vulnerability of severity Critical with a published fix. With --base (a pull request) it fails
# only on those the base commit did not have; the ones the base commit already had are listed in a warning and in the
# summary, and they stay vulnerabilities of this repository. --base and --image cannot be used together. A --base that
# cannot be read as a commit stops the run; it never falls back to the other rule.
#   - A finding is (vulnerability id, package type, package name, path inside the image) in one image. The installed
#     version is not part of it, so an image updated to a newer digest that still has an old finding does not fail; a
#     second installed version at the same path does. The id is the one Grype reports: aliases are shown and never used
#     to call two ids the same, because that could only hide a finding.
#   - A finding is carried only when the base commit would have failed on it too, with the same Grype and the same
#     database, in the same run. An exception of the base commit (every statement of its OpenVEX document, expired or
#     not) takes it out of the base, so a change that drops an exception or lets it stop matching fails.
#   - The image of the base that a registry image is compared with: the same reference; else the only one of the same
#     repository and tag that the change replaced (a new digest); else the only one of the same repository that the
#     change replaced (a new tag). Otherwise there is none, and every finding of the image counts as added.
#   - An image of BUILDS is compared with the entry of the same tag in BUILDS of the base commit, built from the files
#     of the base commit (one build serves both when the entry, the context and the Dockerfile are unchanged). To be
#     read from the base commit, BUILDS has to be one list of literal strings, without variables. A new tag has no
#     partner, so every finding of it counts as added.
#   - The images of the base commit are read, pulled, built and scanned only for the images that have a finding the scan
#     would fail on; when there is none, the result does not depend on the base. Anything that cannot be read, pulled,
#     built or scanned on the base side fails the scan.
#
# Grype is the release archive of the version below, checked against its sha256; it needs no account. Its
# vulnerability database is downloaded anew by every run (it has to be current, so it has no fixed digest). The images
# are catalogued and matched on this machine: no image and no package list is sent to a service. No configuration
# file and no GRYPE_* or SYFT_* variable of the caller takes part, and nothing is excluded from the result: a match
# Grype sets aside by one of its own default rules is listed and judged like any other, unless a statement names the
# vulnerability and the digest of the image.
#
# The findings of severity High and Critical, fixed or not, are printed with the build date of the database, and are
# appended to the file named by GITHUB_STEP_SUMMARY when that variable is set. The pulled and built images are left
# on the machine (the built ones as ci-scan:<tag>).
#
# Needs bash, git, curl, tar, sha256sum, python3 and Docker on a linux x86_64 host, and several GB of free disk space
# in TMPDIR for the database. --base needs the objects of that commit (a checkout that holds it) and git 2.31 or later.
# Exit status: 0 the scan completed and found no vulnerability of severity Critical for which a fixed version is
# published, exceptions aside (with --base: none that the base commit did not have); 1 it found one, the exceptions
# document did not pass, or a statement names no scanned image; 2 usage, or the scan could not be completed (the Grype
# archive or the database cannot be downloaded, the archive does not match its sha256, the base commit or a file of it
# cannot be read, an image cannot be pulled, built or scanned).
set -euo pipefail

NAME="scan-images"
SCANNER_VERSION="0.122.1"
SCANNER_SHA256="f1ba7e2917ee1395618de20a98da0aa7c0fb1788927797651047c50502a37538"
SCANNER_URL="https://github.com/anchore/grype/releases/download/v${SCANNER_VERSION}/grype_${SCANNER_VERSION}_linux_amd64.tar.gz"
# product: one entry for every image this repository builds: "<tag> <build context> <Dockerfile> [NAME=value ...]",
# the last part being build arguments. For example BUILDS=("app . Dockerfile" "tool docker docker/tool.Dockerfile").
BUILDS=()
# product: 1 when the repository already takes at least one image from a registry. The list that check-image-pins.sh
# --list prints being empty then means the pin check lost sight of them, and the scan fails instead of passing on the
# built images alone. 0 (the default) lets a repository that takes no image from a registry pass.
REQUIRE_REGISTRY_IMAGE=0

usage() {
    echo "usage: scripts/ci/$NAME.sh [--base=<commit>] [--image=<reference>]" >&2
}

fail() {
    echo "::error::$NAME: $1"
    echo "$NAME: $1" >&2
    exit "${2:-2}"
}

only=""
base=""
for arg in "$@"; do
    case $arg in
        --base=*) base=${arg#--base=} ;;
        --image=?*) only=${arg#--image=} ;;
        -h | --help) usage; exit 0 ;;
        *) usage; fail "unknown argument: $arg" ;;
    esac
done
case $only in
    -*) usage; fail "not an image reference: $only" ;;
esac

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$here/../.." && pwd)

# An empty value or one made only of zeros means there is no earlier commit to compare with.
[[ ! $base =~ ^0+$ ]] || base=""
if [ -n "$base" ]; then
    [ -z "$only" ] || { usage; fail "--base cannot be used with --image"; }
    base_commit=$(git -C "$ROOT" rev-parse --verify --quiet --end-of-options "$base^{commit}") ||
        fail "the base commit cannot be read: $base"
    base=$base_commit
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/$NAME.XXXXXX") || fail "no temporary directory"
trap 'rm -rf -- "${work:?}"' EXIT
trap 'exit 2' INT TERM

VEX_FILE=".github/image-scan.openvex.json"
bash "$here/check-image-exceptions.sh" --out="$work/exceptions.tsv" ||
    fail "the exceptions of the image scan did not pass (see above)" 1
# Grype reads the copy that was checked.
cp -- "$ROOT/$VEX_FILE" "$work/vex.json" || fail "the exceptions document could not be copied"

refs=()
builds=()
if [ -n "$only" ]; then
    refs=("$only")
else
    listed=$(bash "$here/check-image-pins.sh" --list) || fail "the images cannot be read from the tracked files (see above)"
    if [ -n "$listed" ]; then
        mapfile -t refs <<<"$listed"
    elif [ "$REQUIRE_REGISTRY_IMAGE" = 1 ]; then
        fail "no image found in the tracked files"
    fi
    builds=("${BUILDS[@]}")
    dockerfiles=$(bash "$here/check-image-pins.sh" --dockerfiles) || fail "the Dockerfiles cannot be listed"
    unlisted=0
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        named=0
        for entry in "${builds[@]}"; do
            read -r _ _ dockerfile _ <<<"$entry"
            [ "$dockerfile" != "$path" ] || named=1
        done
        if [ "$named" = 0 ]; then
            echo "::error file=$path::$NAME: this Dockerfile is not in BUILDS of scripts/ci/$NAME.sh"
            unlisted=$((unlisted + 1))
        fi
    done <<<"$dockerfiles"
    [ "$unlisted" = 0 ] || fail "$unlisted Dockerfile(s) would not be scanned"
fi
if [ ${#refs[@]} -eq 0 ] && [ ${#builds[@]} -eq 0 ]; then
    echo "$NAME: the repository takes and builds no image; nothing to scan"
    exit 0
fi

[ "$(uname -s) $(uname -m)" = "Linux x86_64" ] || fail "only a linux x86_64 host is supported"
for tool in git curl tar sha256sum python3 docker; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool is needed"
done

for variable in $(compgen -e | grep -E '^(GRYPE|SYFT)_' || true); do
    unset "$variable"
done

curl -sSfL --proto '=https' --retry 3 -o "$work/grype.tar.gz" "$SCANNER_URL" ||
    fail "the Grype archive could not be downloaded"
printf '%s  %s\n' "$SCANNER_SHA256" "$work/grype.tar.gz" | sha256sum -c --status - ||
    fail "the Grype archive does not match its sha256"
tar -xzf "$work/grype.tar.gz" -C "$work" grype || fail "the Grype archive could not be unpacked"

# An explicit, empty configuration file keeps any configuration of the home directory out.
: >"$work/grype.yaml"
export GRYPE_DB_CACHE_DIR="$work/db"
export GRYPE_CHECK_FOR_APP_UPDATE=false
export GRYPE_EXTERNAL_SOURCES_ENABLE=false
export GRYPE_DB_REQUIRE_UPDATE_CHECK=true
grype() { (cd "$work" && ./grype -c "$work/grype.yaml" "$@" </dev/null); }

grype db update >&2 || fail "the vulnerability database could not be downloaded"
built=$(grype db status -o json | python3 -I -c 'import json, sys; s = json.load(sys.stdin); assert s["valid"]; print(s["built"])') ||
    fail "the vulnerability database could not be downloaded or is not valid"
export GRYPE_DB_AUTO_UPDATE=false
echo "$NAME: Grype $SCANNER_VERSION, vulnerability database built $built"

: >"$work/findings.tsv"
: >"$work/scanned.tsv"
: >"$work/used.tsv"
: >"$work/digests.txt"
: >"$work/head.tsv"
mkdir "$work/results" "$work/keys" || fail "no temporary directory"
incomplete=()

not_done() {
    incomplete+=("$1")
    echo "::error::$NAME: $1"
}

# judge <Grype result> <name in the output> <digest> <exceptions, "id TAB digest TAB last day"> <file the findings the
# scan fails on are written to> <head|base>. Both sides are judged by this one program; only the head side is reported.
judge() {
    python3 -I - "$work" "$@" <<'PYTHON'
import json
import sys

work, result, label, digest, exceptions, keys, side = sys.argv[1:8]
with open(result, encoding="utf-8") as handle:
    document = json.load(handle)
expires = {}
with open(exceptions, encoding="utf-8") as handle:
    for line in handle:
        identifier, named, last = line.rstrip("\n").split("\t")
        expires[identifier, named] = min(last, expires.get((identifier, named), last))


def set_aside_by_statement(match):
    """Grype set the match aside by a statement of the exceptions document; it names that in a rule of its own."""
    return any(rule.get("vex-status") == "not_affected" for rule in match.get("appliedIgnoreRules") or [])


def by_statement(match):
    """A statement names this vulnerability and the digest of this image. It covers a match that Grype set aside,
    whether by a statement or by one of its own default rules (the kernel header package linux-libc-dev is set aside
    that way, and Grype applies no statement to such a match). An image without a digest (a built one) is never
    covered."""
    return (match["vulnerability"]["id"], digest) in expires


# On the base side a statement of the base takes every match it names, whether or not Grype set it aside (the result of
# the base was not scanned with those statements): a smaller base is stricter.
matches = [(match, "", side == "base" and by_statement(match)) for match in document["matches"]]
for match in document.get("ignoredMatches") or []:
    if by_statement(match):
        matches.append((match, " (excepted until %s)" % expires[match["vulnerability"]["id"], digest], True))
    elif set_aside_by_statement(match):
        matches.append((match, " (set aside by a statement that does not name this image)", False))
    else:
        matches.append((match, " (set aside by a default rule of Grype)", False))
excepted = {match["vulnerability"]["id"] for match, _, covered in matches if covered}
rows = set()
failing = []
for match, note, covered in matches:
    vulnerability, artifact = match["vulnerability"], match["artifact"]
    severity = vulnerability.get("severity")
    if severity not in ("High", "Critical"):
        continue
    fix = vulnerability.get("fix") or {}
    versions = ",".join(fix.get("versions") or [])
    fixed = fix.get("state") == "fixed" or bool(versions)
    state = "fixed in " + versions if fixed else (fix.get("state") or "unknown")
    blocks = severity == "Critical" and fixed and not covered
    rows.add((severity, vulnerability["id"], artifact["name"], artifact["version"], state + note, blocks))
    if blocks:
        aliases = sorted({related["id"] for related in match.get("relatedVulnerabilities") or []} - {vulnerability["id"]})
        for path in sorted({place["path"] for place in artifact.get("locations") or []}) or [""]:
            failing.append({"vulnerability": vulnerability["id"], "aliases": aliases,
                            "type": artifact.get("type") or "", "package": artifact["name"],
                            "version": artifact["version"], "path": path})
with open(keys, "w", encoding="utf-8") as handle:
    for finding in failing:
        handle.write(json.dumps(finding) + "\n")
if side == "base":
    sys.exit(0)
rows = sorted(rows, key=lambda row: (row[0] != "Critical", row[1:]))
critical = sum(1 for row in rows if row[0] == "Critical")
blocking = sum(1 for row in rows if row[5])
with open(work + "/findings.tsv", "a", encoding="utf-8") as handle:
    for row in rows:
        handle.write("\t".join((label,) + row[:5]) + "\n")
with open(work + "/scanned.tsv", "a", encoding="utf-8") as handle:
    handle.write("%s\t%d\t%d\t%d\n" % (label, len(rows) - critical, critical, blocking))
with open(work + "/used.tsv", "a", encoding="utf-8") as handle:
    for identifier in sorted(excepted):
        handle.write("%s\t%s\n" % (identifier, digest))
print("scan-images: scanned %s: High %d, Critical %d (blocking: %d)" % (label, len(rows) - critical, critical, blocking))
PYTHON
}

# scan <reference in the local Docker> <name in the output> <ref|built> <reference or BUILDS tag>
#      [<the digest the reference is pinned to>]
scanned=0
scan() {
    local reference=$1 label=$2 kind=$3 name=$4 digest=${5:-} number result
    scanned=$((scanned + 1))
    number=$scanned
    result="$work/results/$number.json"
    [ -z "$digest" ] || printf '%s\n' "$digest" >>"$work/digests.txt"
    if ! grype "docker:$reference" --vex "$work/vex.json" -o json --file "$result" >"$work/scan.log" 2>&1; then
        tail -n 30 "$work/scan.log" >&2
        not_done "the image could not be scanned: $label"
        return 0
    fi
    if judge "$result" "$label" "$digest" "$work/exceptions.tsv" "$work/keys/head-$number.jsonl" head; then
        printf '%s\t%s\t%s\t%s\n' "$number" "$kind" "$name" "$label" >>"$work/head.tsv"
    else
        not_done "the result of the scan could not be read: $label"
    fi
}

for reference in "${refs[@]}"; do
    echo "$NAME: pulling $reference"
    if docker pull --quiet "$reference" >"$work/pull.log" 2>&1; then
        digest=""
        [[ $reference =~ @(sha256:[0-9a-f]{64})$ ]] && digest=${BASH_REMATCH[1]}
        scan "$reference" "$reference" ref "$reference" "$digest"
    else
        tail -n 10 "$work/pull.log" >&2
        not_done "the image could not be pulled: $reference"
    fi
done

for entry in "${builds[@]}"; do
    read -r -a fields <<<"$entry"
    [ ${#fields[@]} -ge 3 ] || fail "an entry of BUILDS needs a tag, a context and a Dockerfile: $entry"
    tag=${fields[0]}
    args=()
    for value in "${fields[@]:3}"; do
        args+=(--build-arg "$value")
    done
    echo "$NAME: building the image built:$tag from ${fields[2]}"
    if docker build "${args[@]}" --file "$ROOT/${fields[2]}" --tag "ci-scan:$tag" "$ROOT/${fields[1]}" \
        </dev/null >"$work/build.log" 2>&1; then
        scan "ci-scan:$tag" "built:$tag" built "$tag"
    else
        tail -n 30 "$work/build.log" >&2
        not_done "the image could not be built: built:$tag"
    fi
done

python3 -I - "$work" "$built" "$SCANNER_VERSION" <<'PYTHON'
import sys

work, built, version = sys.argv[1:4]
with open(work + "/findings.tsv", encoding="utf-8") as handle:
    rows = [line.rstrip("\n").split("\t") for line in handle]
with open(work + "/scanned.tsv", encoding="utf-8") as handle:
    images = [line.rstrip("\n").split("\t") for line in handle]

print()
print("Findings of severity High and Critical (Grype %s, vulnerability database built %s)" % (version, built))
print("image | severity | vulnerability | package | version | fix")
for row in rows:
    print(" | ".join(row))
print()
print("Scanned images: %d" % len(images))
for label, high, critical, blocking in images:
    print("  %s: High %s, Critical %s (blocking: %s)" % (label, high, critical, blocking))

# The summary of a workflow step has a size limit, so it holds one line per vulnerability with the packages and
# images it was found in; every finding is named in it.
grouped = {}
for label, severity, identifier, package, installed, fix in rows:
    entry = grouped.setdefault((severity != "Critical", severity, identifier), (set(), set()))
    entry[0].add("%s %s (%s)" % (package, installed, fix))
    entry[1].add(label)
numbers = {image[0]: str(number) for number, image in enumerate(images, 1)}
with open(work + "/summary.md", "w", encoding="utf-8") as handle:
    handle.write("### Image scan: findings of severity High and Critical\n\n")
    handle.write("Grype %s, vulnerability database built %s.\n\n" % (version, built))
    for label, high, critical, blocking in images:
        handle.write("- image %s: `%s`: High %s, Critical %s (blocking: %s)\n"
                     % (numbers[label], label, high, critical, blocking))
    handle.write("\n```\n")
    for (_, severity, identifier), (packages, labels) in sorted(grouped.items()):
        handle.write("%s %s: %s [images %s]\n" % (severity, identifier, "; ".join(sorted(packages)),
                     ",".join(sorted((numbers[label] for label in labels), key=int))))
    handle.write("```\n")
PYTHON

# The tree of the base commit, with the objects of this repository, so that the same tools read it as they read the
# head: $work/base. The pin check is the one of the head. $work/base-exceptions.tsv: every statement of its OpenVEX
# document. $work/base-builds.tsv: the entries of its BUILDS.
prepare_base() {
    local objects
    objects=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir) || return 1
    git init --quiet "$work/base" || return 1
    printf '%s\n' "$objects/objects" >"$work/base/.git/objects/info/alternates" || return 1
    git -C "$work/base" -c core.hooksPath=/dev/null checkout --quiet --detach "$base" || return 1
    mkdir -p "$work/base/scripts/ci" || return 1
    cp -- "$here/check-image-pins.sh" "$work/base/scripts/ci/check-image-pins.sh" || return 1
    python3 -I - "$work/base" "$VEX_FILE" "scripts/ci/$NAME.sh" "$work" <<'PYTHON'
import json
import os
import re
import shlex
import sys

tree, document, script, work = sys.argv[1:5]


def stop(message):
    print("scan-images: the base commit: " + message, file=sys.stderr)
    sys.exit(1)


# A statement of the base takes its finding out of the base whatever its status or age: a smaller base is stricter.
pairs = []
if os.path.lexists(os.path.join(tree, document)):
    with open(os.path.join(tree, document), encoding="utf-8") as handle:
        for statement in json.load(handle)["statements"]:
            for product in statement["products"]:
                for digest in re.findall(r"sha256:[0-9a-f]{64}", product["@id"]):
                    pairs.append("%s\t%s\t-\n" % (statement["vulnerability"]["name"], digest))
with open(work + "/base-exceptions.tsv", "w", encoding="utf-8") as handle:
    handle.write("".join(pairs))

# BUILDS is read as text, never run. A base without this script builds no image that was scanned.
entries = []
if os.path.lexists(os.path.join(tree, script)):
    with open(os.path.join(tree, script), encoding="utf-8") as handle:
        source = handle.read()
    found = list(re.finditer(r"(?m)^[ \t]*BUILDS(\+?)=", source))
    if len(found) != 1 or found[0].group(1) or source[found[0].end():][:1] != "(":
        stop("BUILDS of %s has to be written once, as BUILDS=(...)" % script)
    words = shlex.shlex(source[found[0].end() + 1:], posix=True, punctuation_chars="()")
    while True:
        word = words.get_token()
        if word == ")":
            break
        if word is None or word == "(" or "$" in word or "`" in word:
            stop("BUILDS of %s is not a list of literal strings" % script)
        fields = word.split()
        if len(fields) < 3:
            stop("an entry of BUILDS needs a tag, a context and a Dockerfile: %r" % word)
        entries.append(fields)
with open(work + "/base-builds.tsv", "w", encoding="utf-8") as handle:
    for fields in entries:
        handle.write(" ".join(fields) + "\n")
PYTHON
}

# partner <reference of the head>: prints the reference of the base it is compared with, or nothing.
partner() {
    python3 -I - "$1" "$work/head.tsv" "$work/base-refs.txt" <<'PYTHON'
import sys

wanted, head_file, base_file = sys.argv[1:4]
with open(head_file, encoding="utf-8") as handle:
    head = {line.split("\t")[2] for line in handle if line.split("\t")[1] == "ref"}
with open(base_file, encoding="utf-8") as handle:
    base = {line.strip() for line in handle if line.strip()}


def parts(reference):
    name = reference.split("@", 1)[0]
    last = name.rsplit("/", 1)[-1]
    tag = last.split(":", 1)[1] if ":" in last else ""
    return name[: len(name) - len(tag) - 1] if tag else name, tag


if wanted in base:
    print(wanted)
    sys.exit(0)
added, removed = head - base, base - head
# A new digest of the same name and tag, then a new tag of the same name: only when exactly one image left and exactly
# one came.
for same in (parts, lambda reference: parts(reference)[0]):
    old = [reference for reference in removed if same(reference) == same(wanted)]
    new = [reference for reference in added if same(reference) == same(wanted)]
    if len(old) == 1 and len(new) == 1:
        print(old[0])
        break
PYTHON
}

# base_scan <reference in the local Docker> <number of the head image> <digest> <name in the output>
base_scan() {
    local reference=$1 number=$2 digest=$3 label=$4
    if ! grype "docker:$reference" -o json --file "$work/base.json" >"$work/scan.log" 2>&1; then
        tail -n 30 "$work/scan.log" >&2
        not_done "the image of the base commit could not be scanned: $label"
        return 1
    fi
    judge "$work/base.json" "$label" "$digest" "$work/base-exceptions.tsv" "$work/keys/base-$number.jsonl" base || {
        not_done "the result of the scan of the base commit could not be read: $label"
        return 1
    }
}

# reuse <number of the head image> <digest>: the base has the very same image, so the result of the head is judged
# again with the exceptions of the base.
reuse() {
    judge "$work/results/$1.json" "$1" "$2" "$work/base-exceptions.tsv" "$work/keys/base-$1.jsonl" base || {
        not_done "the result of the scan of the base commit could not be read: image $1"
        return 1
    }
}

# compare_image <number> <ref|built> <reference or BUILDS tag> <name in the output>: writes the findings of the base
# side of this image to $work/keys/base-<number>.jsonl, and the image it used to $work/pairs.tsv.
compare_image() {
    local number=$1 kind=$2 name=$3 label=$4 other="" digest="" entry line fields now args context dockerfile value
    if [ "$kind" = ref ]; then
        if [ ! -e "$work/base-refs.txt" ]; then
            bash "$work/base/scripts/ci/check-image-pins.sh" --list >"$work/base-refs.tmp" || {
                not_done "the images of the base commit cannot be read (see above)"
                return 0
            }
            mv -- "$work/base-refs.tmp" "$work/base-refs.txt"
        fi
        other=$(partner "$name") || {
            not_done "no image of the base commit could be chosen for $label"
            return 0
        }
        if [ -n "$other" ]; then
            [[ $other =~ @(sha256:[0-9a-f]{64})$ ]] && digest=${BASH_REMATCH[1]}
            if [ "$other" = "$name" ]; then
                reuse "$number" "$digest" || return 0
            else
                echo "$NAME: base: pulling $other"
                if ! docker pull --quiet "$other" >"$work/pull.log" 2>&1; then
                    tail -n 10 "$work/pull.log" >&2
                    not_done "the image of the base commit could not be pulled: $other"
                    return 0
                fi
                base_scan "$other" "$number" "$digest" "$other" || return 0
            fi
        fi
    else
        entry=""
        while IFS= read -r line; do
            read -r -a fields <<<"$line"
            [ "${fields[0]}" != "$name" ] || entry=$line
        done <"$work/base-builds.tsv"
        if [ -n "$entry" ]; then
            read -r -a fields <<<"$entry"
            context=${fields[1]}
            dockerfile=${fields[2]}
            now=""
            for value in "${builds[@]}"; do
                read -r -a args <<<"$value"
                [ "${args[0]}" != "$name" ] || now=${args[*]}
            done
            other="built:$name"
            if [ "$entry" = "$now" ] && unchanged "$context" "$dockerfile"; then
                reuse "$number" "" || return 0
            else
                args=()
                for value in "${fields[@]:3}"; do
                    args+=(--build-arg "$value")
                done
                echo "$NAME: base: building the image built:$name from $dockerfile"
                if ! docker build "${args[@]}" --file "$work/base/$dockerfile" --tag "ci-scan-base:$name" \
                    "$work/base/$context" </dev/null >"$work/build.log" 2>&1; then
                    tail -n 30 "$work/build.log" >&2
                    not_done "the image of the base commit could not be built: built:$name"
                    return 0
                fi
                base_scan "ci-scan-base:$name" "$number" "" "built:$name" || return 0
            fi
        fi
    fi
    [ -n "$other" ] || : >"$work/keys/base-$number.jsonl"
    printf '%s\t%s\t%s\n' "$number" "$label" "$other" >>"$work/pairs.tsv"
}

# unchanged <context> <Dockerfile>: the files a build reads are those of the base commit, none added or changed.
unchanged() {
    local paths=("$1" "$2" "$2.dockerignore") others
    git -C "$ROOT" diff --quiet "$base" -- "${paths[@]}" || return 1
    others=$(git -C "$ROOT" ls-files --others -- "${paths[@]}") || return 1
    [ -z "$others" ]
}

# With --base: the images that have a finding the scan would fail on are looked up in the base commit.
if [ -n "$base" ] && [ ${#incomplete[@]} -eq 0 ]; then
    : >"$work/pairs.tsv"
    prepared=""
    while IFS=$'\t' read -r number kind name label <&3; do
        [ -s "$work/keys/head-$number.jsonl" ] || continue
        if [ -z "$prepared" ]; then
            echo "$NAME: comparing with the base commit $base"
            prepared=yes
            prepare_base || {
                not_done "the files of the base commit cannot be read: $base"
                break
            }
        fi
        compare_image "$number" "$kind" "$name" "$label"
    done 3<"$work/head.tsv"
fi

# What was added since the base commit, and what remains from it. $work/added.txt: the number of added findings.
added=0
if [ -n "$base" ] && [ ${#incomplete[@]} -eq 0 ] && [ -s "$work/pairs.tsv" ]; then
    python3 -I - "$work" "$base" <<'PYTHON' || fail "the findings could not be compared with the base commit"
import json
import sys

work, base = sys.argv[1:3]


def read(path):
    found = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            finding = json.loads(line)
            key = (finding["vulnerability"], finding["type"], finding["package"], finding["path"])
            entry = found.setdefault(key, (set(), set()))
            entry[0].add(finding["version"])
            entry[1].update(finding["aliases"])
    return found


added, carried = [], []
with open(work + "/pairs.tsv", encoding="utf-8") as handle:
    for line in handle:
        number, label, other = line.rstrip("\n").split("\t")
        head = read("%s/keys/head-%s.jsonl" % (work, number))
        before = read("%s/keys/base-%s.jsonl" % (work, number))
        for key, (versions, aliases) in sorted(head.items()):
            vulnerability, _, package, path = key
            text = "%s%s: %s %s%s in %s%s" % (
                vulnerability, " (%s)" % ", ".join(sorted(aliases)) if aliases else "", package,
                ", ".join(sorted(versions)), " at " + path if path else "", label,
                "" if other else " (no image of the base commit to compare with)")
            text = "".join(" " if ord(character) < 32 else character for character in text).replace("`", "'")
            (added if key not in before or len(versions) > len(before[key][0]) else carried).append(text)


def command(text):
    return text.replace("%", "%25")


lines = ["", "### Compared with the base commit %s" % base, "",
         "Vulnerabilities of severity Critical with a published fix: %d added by this change, %d already in the base "
         "commit. Those of the base commit do not fail this run and are still in this repository." %
         (len(added), len(carried))]
for title, items in (("Added by this change", added), ("Remaining from the base commit", carried)):
    if items:
        lines += ["", title + ":", "", "```"] + items + ["```"]
print("\n".join(lines))
with open(work + "/summary.md", "a", encoding="utf-8") as handle:
    handle.write("\n".join(lines) + "\n")
for text in added:
    print("::error::scan-images: added since the base commit: " + command(text))
if carried:
    print("::warning::scan-images: %d vulnerability finding(s) of severity Critical with a published fix remain from "
          "the base commit and are not fixed: %s" % (len(carried), command("; ".join(carried))))
with open(work + "/added.txt", "w", encoding="utf-8") as handle:
    handle.write("%d %d\n" % (len(added), len(carried)))
PYTHON
    read -r added remaining <"$work/added.txt" || fail "the findings could not be compared with the base commit"
fi

# A statement for an image that was not scanned excepts nothing: it fails the scan. A statement that matches no finding
# can be removed.
unnamed=0
if [ -z "$only" ] && [ ${#incomplete[@]} -eq 0 ]; then
    while IFS=$'\t' read -r identifier named _; do
        if ! grep -qxF -- "$named" "$work/digests.txt"; then
            echo "::error file=$VEX_FILE::$NAME: the statement for $identifier names the image $named, which no scanned image has; remove it, or write the digest the repository now uses (an image of BUILDS has no digest to name)"
            unnamed=$((unnamed + 1))
        elif ! grep -qxF -- "$identifier"$'\t'"$named" "$work/used.tsv"; then
            echo "::warning::$NAME: the statement for $identifier and the image $named matches no finding"
        fi
    done <"$work/exceptions.tsv"
fi

if [ ${#incomplete[@]} -gt 0 ]; then
    {
        echo
        echo "The scan is incomplete:"
        printf -- '- %s\n' "${incomplete[@]}"
    } | tee -a "$work/summary.md"
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    cat "$work/summary.md" >>"$GITHUB_STEP_SUMMARY" || fail "the findings could not be appended to GITHUB_STEP_SUMMARY"
fi

blocking=$(awk -F '\t' '{ n += $4 } END { print n + 0 }' "$work/scanned.tsv")
if [ ${#incomplete[@]} -gt 0 ]; then
    fail "the scan could not be completed (${#incomplete[@]} image(s))"
fi
carried=0
if [ "$blocking" -gt 0 ] && [ -n "$base" ]; then
    # Every image with a finding to fail on was compared; anything else is not a result.
    [ -s "$work/added.txt" ] || fail "the findings could not be compared with the base commit"
    carried=$remaining
    blocking=$added
    if [ "$blocking" -gt 0 ]; then
        echo "::error::$NAME: vulnerabilities of severity Critical with a published fix that the base commit does not have: $blocking (see the list above)"
    fi
elif [ "$blocking" -gt 0 ]; then
    echo "::error::$NAME: vulnerabilities of severity Critical with a published fix: $blocking (see the list above)"
fi
if [ "$unnamed" -gt 0 ]; then
    echo "::error::$NAME: $unnamed statement(s) name no scanned image (see above)"
fi
[ "$blocking" -eq 0 ] && [ "$unnamed" -eq 0 ] || exit 1
if [ "$carried" -gt 0 ]; then
    echo "$NAME: passed because this change adds none; $carried finding(s) of severity Critical with a published fix remain from the base commit (listed above)"
else
    echo "$NAME: no vulnerability of severity Critical with a published fix, exceptions aside"
fi
