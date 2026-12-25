#!/usr/bin/env python3
"""main_flow: what checks the main flow of a factory product: a test (auto), a procedure by hand (manual) or nothing (none).

Usage: main_flow.py [--recorded] <project_id>

The record has two parts, and both are needed:
  config/projects.yaml (not in git), one line in the entry of the product
      main_flow_check: "<auto|manual|none> <YYYY-MM-DD> <first 8 characters of the commit that was read>"
  config/main_flow_evidence.yaml (in git), under products: <project_id>:
      value, read_at, commit (40 characters)  the same as the line of the registry
      flow     the main flow of the product, one sentence
      watch    the files of the product whose change makes the record old (paths from the root of its repository);
               it may be empty only for none
      auto     tests (names) and breaks (at least one {change, test, line}: what was broken, the test that fell and
               the line it fell on)
      manual   procedure (the file and section, and what must come out)
      none     reason

Output, one line that begins with the answer:
  auto | manual | none     the value that holds today
  missing <why>            the registry has no line, or the evidence file has no entry
  unreadable <why>         the two do not agree, the form is broken, or a read failed
A recorded auto holds only while no file of `watch` differs between the recorded commit and the default branch of the
product; otherwise the line begins with `manual`, until the record is read again. That comparison is the only read of
GitHub (one GET through scripts/factory/gh-factory). --recorded prints the recorded value and reads no GitHub.

Environment (differences for the tests; not boundaries):
  SHOGUN_FACTORY_REGISTRY     the registry (default: config/projects.yaml of this script's repo)
  SHOGUN_MAIN_FLOW_EVIDENCE   the evidence file (default: config/main_flow_evidence.yaml of this script's repo)
  MAIN_FLOW_GH                the gh wrapper (default: scripts/factory/gh-factory beside this script)

Exit: 0 = a value / 1 = missing or unreadable / 2 = wrong usage.
"""
import datetime
import json
import os
import re
import subprocess
import sys

import yaml

SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
REPO = os.path.dirname(os.path.dirname(SCRIPT_DIR))
FIELD = "main_flow_check"
LINE_RE = re.compile(r"(auto|manual|none) (\d{4}-\d\d-\d\d) ([0-9a-f]{8})")
COMMIT_RE = re.compile(r"[0-9a-f]{40}")
REMOTE_RE = re.compile(r"https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?/?")
BRANCH_RE = re.compile(r"[A-Za-z0-9._/-]+")
ID_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]*")
COMPARE_FILE_LIMIT = 300  # the compare API of GitHub lists at most this many changed files
GH_TIMEOUT = 60


class Missing(Exception):
    """The line of the registry or the entry of the evidence file is not there. The text says which."""


class Broken(Exception):
    """The record is there and cannot be used: a broken form, two parts that differ, or a failed read."""


def registry_path(root=REPO):
    return os.environ.get("SHOGUN_FACTORY_REGISTRY") or os.path.join(root, "config", "projects.yaml")


def evidence_path(root=REPO):
    return os.environ.get("SHOGUN_MAIN_FLOW_EVIDENCE") or os.path.join(root, "config", "main_flow_evidence.yaml")


def _load_yaml(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return yaml.safe_load(handle)
    except (OSError, UnicodeError, ValueError, yaml.YAMLError) as error:  # ValueError: a date that does not exist
        raise Broken("%s cannot be read (%s)" % (os.path.basename(path), type(error).__name__))


def read_evidence(path):
    """{project_id: entry} of the evidence file."""
    document = _load_yaml(path)
    products = document.get("products") if isinstance(document, dict) else None
    if not isinstance(products, dict):
        raise Broken("%s has no 'products' mapping" % os.path.basename(path))
    return products


def _text(value):
    return isinstance(value, str) and bool(value.strip())


def _texts(value):
    return isinstance(value, list) and bool(value) and all(_text(item) for item in value)


def _day(value):
    """The date as YYYY-MM-DD, or None."""
    if isinstance(value, datetime.date) and not isinstance(value, datetime.datetime):
        return value.isoformat()
    if isinstance(value, str):
        try:
            return datetime.date.fromisoformat(value).isoformat()
        except ValueError:
            return None
    return None


def _watch_path(value):
    return _text(value) and value == value.strip() and not value.startswith("/") and not value.endswith("/") \
        and not {"", ".", ".."} & set(value.split("/"))


def record(entry, products, project_id):
    """The record of one product from its registry entry and the evidence: a dict with value, commit and watch."""
    line = entry.get(FIELD)
    if line is None:
        raise Missing("no %s line in the registry" % FIELD)
    found = LINE_RE.fullmatch(line) if isinstance(line, str) else None
    if found is None or _day(found.group(2)) is None:
        raise Broken("%s of the registry is not '<auto|manual|none> <YYYY-MM-DD> <8 hex>'" % FIELD)
    value, day, head = found.groups()
    proof = products.get(project_id)
    if proof is None:
        raise Missing("no entry in the evidence file")
    if not isinstance(proof, dict):
        raise Broken("the entry of the evidence file is not a mapping")
    commit = proof.get("commit")
    if not (isinstance(commit, str) and COMMIT_RE.fullmatch(commit)):
        raise Broken("commit of the evidence is not 40 hex characters")
    for name, ledger, told in (("value", value, proof.get("value")), ("read_at", day, _day(proof.get("read_at"))),
                               ("commit", head, commit[:8])):
        if told != ledger:
            raise Broken("%s differs between the registry and the evidence file" % name)
    if not _text(proof.get("flow")):
        raise Broken("flow of the evidence is empty")
    watch = proof.get("watch")
    if not (isinstance(watch, list) and all(_watch_path(item) for item in watch) and (watch or value == "none")):
        raise Broken("watch of the evidence is not a list of file paths (empty only for none)")
    if value == "auto":
        if not _texts(proof.get("tests")):
            raise Broken("auto needs tests (a list of names)")
        breaks = proof.get("breaks")
        if not (isinstance(breaks, list) and breaks and all(
                isinstance(item, dict) and all(_text(item.get(key)) for key in ("change", "test", "line"))
                for item in breaks)):
            raise Broken("auto needs breaks (at least one with change, test and line)")
    elif value == "manual":
        procedure = proof.get("procedure")
        if not (_text(procedure) or (isinstance(procedure, dict) and procedure and all(map(_text, procedure.values())))):
            raise Broken("manual needs procedure")
    elif not _text(proof.get("reason")):
        raise Broken("none needs reason")
    return {"value": value, "commit": commit, "watch": list(watch)}


def entry_of(registry, project_id):
    """The one entry of the registry with this id."""
    document = _load_yaml(registry)
    projects = document.get("projects") if isinstance(document, dict) else None
    if not isinstance(projects, list):
        raise Broken("the registry has no 'projects' list")
    hits = [p for p in projects if isinstance(p, dict) and str(p.get("id")) == project_id]
    if len(hits) != 1:
        raise Broken("the project is %s in the registry" % ("listed more than once" if hits else "not listed"))
    return hits[0]


def load(registry, evidence, project_id):
    """The recorded record of one product; Missing or Broken otherwise. Reads two files and nothing else."""
    return record(entry_of(registry, project_id), read_evidence(evidence), project_id)


def changed_since(fetch, repo, commit, branch, watch):
    """The watched paths that differ between commit and branch; None when commit is not in the history of branch.

    fetch(api path) returns the parsed answer of one GET and raises when it cannot. One request for any number of
    paths. A path that was never in the repository cannot be noticed: the record must name files that exist.
    """
    answer = fetch("repos/%s/compare/%s...%s?per_page=1" % (repo, commit, branch))
    status = answer.get("status") if isinstance(answer, dict) else None
    files = answer.get("files") if isinstance(answer, dict) else None
    if status not in ("identical", "ahead", "behind", "diverged") or not isinstance(files, list) \
            or not all(isinstance(item, dict) and isinstance(item.get("filename"), str) for item in files):
        raise Broken("the answer of the comparison has an unknown form")
    if status in ("behind", "diverged"):
        return None
    names = [item[key] for item in files for key in ("filename", "previous_filename") if isinstance(item.get(key), str)]
    hits = [path for path in watch if any(name == path or name.startswith(path + "/") for name in names)]
    if not hits and len(files) >= COMPARE_FILE_LIMIT:
        raise Broken("too many files changed since the record to tell")
    return hits


def _fetch(project_id):
    def fetch(path):
        command = [os.environ.get("MAIN_FLOW_GH") or os.path.join(SCRIPT_DIR, "gh-factory"), project_id,
                   "api", "--method", "GET", path]
        try:
            result = subprocess.run(command, capture_output=True, stdin=subprocess.DEVNULL, timeout=GH_TIMEOUT)
            if result.returncode != 0:
                raise Broken("the comparison with the default branch cannot be read (exit %d)" % result.returncode)
            return json.loads(result.stdout.decode("utf-8"))
        except (OSError, subprocess.TimeoutExpired, ValueError) as error:
            raise Broken("the comparison with the default branch cannot be read (%s)" % type(error).__name__)
    return fetch


def effective(registry, evidence, project_id):
    """(value that holds today, note). Reads GitHub only for a recorded auto."""
    entry = entry_of(registry, project_id)
    found = record(entry, read_evidence(evidence), project_id)
    if found["value"] != "auto":
        return found["value"], ""
    remote = REMOTE_RE.fullmatch(str(entry.get("remote", "")))
    branch = entry.get("default_branch")
    if not remote or not (isinstance(branch, str) and BRANCH_RE.fullmatch(branch)):
        raise Broken("remote or default_branch of the registry is not usable")
    hits = changed_since(_fetch(project_id), remote.group(1), found["commit"], branch, found["watch"])
    if hits == []:
        return "auto", ""
    why = "the recorded commit is not in %s" % branch if hits is None else "changed: %s" % ", ".join(hits)
    return "manual", "(recorded auto; %s since %s)" % (why, found["commit"][:8])


def main(argv):
    if argv and argv[0] in ("-h", "--help"):
        sys.stdout.write(__doc__)
        return 0
    recorded = argv[:1] == ["--recorded"]
    rest = argv[1:] if recorded else argv
    if len(rest) != 1 or not ID_RE.fullmatch(rest[0]):
        sys.stderr.write("Usage: main_flow.py [--recorded] <project_id>\n")
        return 2
    try:
        if recorded:
            value, note = load(registry_path(), evidence_path(), rest[0])["value"], ""
        else:
            value, note = effective(registry_path(), evidence_path(), rest[0])
    except Missing as problem:
        print("missing %s" % problem)
        return 1
    except Broken as problem:
        print("unreadable %s" % problem)
        return 1
    except Exception as problem:  # whatever went wrong, it is not a value
        print("unreadable unexpected: %s" % type(problem).__name__)
        return 1
    print(" ".join((value, note)).strip())
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
