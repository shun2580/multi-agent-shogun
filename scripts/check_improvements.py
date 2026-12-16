#!/usr/bin/env python3
"""Validate the improvement records under mandate/improvements/.

Usage:
    check_improvements.py [--dir DIR]

Reads only DIR/IMP-*.md (README.md and any other file are ignored). Each record is a
Markdown file that starts with a YAML front matter block (see DIR/README.md for the
format). Nothing is written anywhere.

Exit status (this is a contract other scripts rely on):
    0  every record is valid (or the directory is missing / has no records).
       Prints exactly one line: "OK: <N> improvement records"
       (a missing directory or zero records adds a note in parentheses on the same line).
    1  at least one problem was found. Prints one line per problem:
       "ERROR: <file>: <reason>"   (all problems are listed, not only the first)
    2  usage error (unknown option, --dir without a value, --dir is not a directory).

Needs only the Python standard library and PyYAML.
"""

import argparse
import datetime
import glob
import os
import re
import sys

import yaml

DEFAULT_DIR = "mandate/improvements"

FIELDS = ("id", "stages", "purpose", "cmds", "effective_at", "effective_basis")
STAGES = ("task_description", "ai_review", "ci", "agent_implementation")

FILE_RE = re.compile(r"^IMP-\d{3}\.md$")
ID_RE = re.compile(r"^IMP-\d{3}$")
TIME_RE = re.compile(
    r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}:\d{2})$"
)

TIMESTAMP_TAG = "tag:yaml.org,2002:timestamp"


class _Loader(yaml.SafeLoader):
    """SafeLoader that keeps timestamps as plain strings and rejects duplicate keys."""


# Do not let YAML turn an ISO 8601 value into a datetime: the checker validates the text.
_Loader.yaml_implicit_resolvers = {
    first: [(tag, rx) for tag, rx in resolvers if tag != TIMESTAMP_TAG]
    for first, resolvers in yaml.SafeLoader.yaml_implicit_resolvers.items()
}


def _construct_mapping(loader, node, deep=False):
    seen = set()
    for key_node, _ in node.value:
        key = loader.construct_object(key_node, deep=True)
        try:
            dup = key in seen
        except TypeError:  # unhashable key: let the normal constructor complain
            break
        if dup:
            raise yaml.constructor.ConstructorError(
                None, None, "duplicate key %r" % (key,), key_node.start_mark
            )
        seen.add(key)
    return yaml.SafeLoader.construct_mapping(loader, node, deep=deep)


_Loader.add_constructor(
    yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _construct_mapping
)


def split_front_matter(text):
    """Return the front matter text, or raise ValueError with a reason."""
    if text.startswith("﻿"):
        text = text[1:]
    lines = text.splitlines()
    if not lines or lines[0].rstrip() != "---":
        raise ValueError("front matter is missing (the file must start with a '---' line)")
    for i in range(1, len(lines)):
        if lines[i].rstrip() == "---":
            return "\n".join(lines[1:i])
    raise ValueError("front matter is not closed (no second '---' line)")


def is_empty(value):
    return value is None or (isinstance(value, str) and not value.strip())


def check_time(value):
    """Return a reason string if value is not an ISO 8601 time with an offset, else None."""
    if not isinstance(value, str) or not TIME_RE.match(value.strip()):
        return "effective_at must look like 2026-01-31T09:30:00+09:00 (ISO 8601 with an offset) or be empty"
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        datetime.datetime.fromisoformat(text)
    except ValueError:
        return "effective_at is not a real date and time"
    return None


def check_record(path):
    """Return (errors, id_or_None) for one record file."""
    errors = []
    name = os.path.basename(path)
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError) as exc:
        return ["cannot read the file (%s)" % exc.__class__.__name__], None

    if not FILE_RE.match(name):
        errors.append("file name must be IMP-<3 digits>.md")

    try:
        raw = split_front_matter(text)
    except ValueError as exc:
        return errors + [str(exc)], None
    try:
        data = yaml.load(raw, Loader=_Loader)
    except yaml.YAMLError as exc:
        reason = getattr(exc, "problem", None) or exc.__class__.__name__
        return errors + ["front matter is not readable YAML (%s)" % reason], None
    if not isinstance(data, dict):
        return errors + ["front matter must be a mapping of fields"], None

    for key in FIELDS:
        if key not in data:
            errors.append("missing field: %s" % key)
    for key in data:
        if key not in FIELDS:
            errors.append("unknown field: %s" % key)

    rec_id = None
    if "id" in data:
        value = data["id"]
        if not isinstance(value, str) or not ID_RE.match(value):
            errors.append("id must look like IMP-<3 digits>")
        else:
            rec_id = value
            if value + ".md" != name:
                errors.append("id %s does not match the file name %s" % (value, name))

    if "stages" in data:
        stages = data["stages"]
        if not isinstance(stages, list) or not stages:
            errors.append("stages must be a non-empty list")
        else:
            for item in stages:
                if not isinstance(item, str) or item not in STAGES:
                    errors.append(
                        "unknown stage %r (allowed: %s)" % (item, ", ".join(STAGES))
                    )
            # IMP-001 keeps two stages only while not in effect; once in effect: the one clear stage, else not passed on.
            exempt = data.get("id") == "IMP-001" and all(
                key in data and is_empty(data[key])
                for key in ("effective_at", "effective_basis")
            )
            if len(stages) != 1 and not exempt:
                errors.append("stages must have exactly one item (it has %d)" % len(stages))

    if "purpose" in data:
        purpose = data["purpose"]
        if not isinstance(purpose, str) or not purpose.strip():
            errors.append("purpose must be a non-empty string")

    if "cmds" in data:
        cmds = data["cmds"]
        if not isinstance(cmds, list) or not cmds:
            errors.append("cmds must be a non-empty list")
        else:
            for item in cmds:
                if not isinstance(item, str) or not item.strip() or re.search(r"\s", item.strip()):
                    errors.append("each item of cmds must be a non-empty id without spaces")
                    break

    at_set = basis_set = False
    if "effective_at" in data:
        value = data["effective_at"]
        if not is_empty(value):
            at_set = True
            reason = check_time(value)
            if reason:
                errors.append(reason)
    if "effective_basis" in data:
        value = data["effective_basis"]
        if not is_empty(value):
            basis_set = True
            if not isinstance(value, str):
                errors.append("effective_basis must be text or empty")
    if "effective_at" in data and "effective_basis" in data and at_set != basis_set:
        errors.append(
            "effective_at and effective_basis must be filled together "
            "(%s is empty); both empty means not yet in effect"
            % ("effective_basis" if at_set else "effective_at")
        )
    return errors, rec_id


def main(argv):
    parser = argparse.ArgumentParser(
        prog="check_improvements.py",
        description="Validate improvement records (IMP-*.md) in a directory.",
    )
    parser.add_argument("--dir", default=DEFAULT_DIR, help="directory of records (default: %(default)s)")
    args = parser.parse_args(argv)  # argparse exits with 2 on a usage error

    directory = args.dir
    if not os.path.exists(directory):
        print("OK: 0 improvement records (directory not found: %s)" % directory)
        return 0
    if not os.path.isdir(directory):
        print("usage error: --dir is not a directory: %s" % directory, file=sys.stderr)
        return 2

    files = sorted(p for p in glob.glob(os.path.join(glob.escape(directory), "IMP-*.md")) if os.path.isfile(p))
    if not files:
        print("OK: 0 improvement records (no IMP-*.md files in %s)" % directory)
        return 0

    problems = []
    ids = {}
    for path in files:
        errors, rec_id = check_record(path)
        problems.extend((path, reason) for reason in errors)
        if rec_id:
            ids.setdefault(rec_id, []).append(path)
    for rec_id, paths in sorted(ids.items()):
        if len(paths) > 1:
            for path in paths:
                others = ", ".join(os.path.basename(p) for p in paths if p != path)
                problems.append((path, "duplicate id %s (also in %s)" % (rec_id, others)))

    if problems:
        for path, reason in sorted(problems, key=lambda item: item[0]):
            print("ERROR: %s: %s" % (path, reason))
        return 1
    print("OK: %d improvement records" % len(files))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
