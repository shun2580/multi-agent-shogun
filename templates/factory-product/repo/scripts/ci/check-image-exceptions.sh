#!/usr/bin/env bash
# Checks the exceptions to the image scan, .github/image-scan-exceptions.yaml, and refuses configuration files of
# the scanner.
#
#   scripts/ci/check-image-exceptions.sh [--out=<file>]
#
# The exceptions file is either "exceptions: []" or a list in exactly this form (comments and blank lines aside):
#
#   exceptions:
#     - id: <vulnerability id as the scan prints it>
#       image: <image as the scan prints it>
#       reason: <why it cannot be fixed now>
#       expires: <YYYY-MM-DD, the last day the exception is valid, in UTC>
#
# The check fails when the file is missing or cannot be read, when an entry lacks one of the four keys or has another
# one, when an exception has expired, and when it expires more than 90 days after today. An exception that expires
# within 14 days is reported as a warning.
#
# A Grype or Syft configuration file anywhere in the repository (.grype.yaml, .grype.yml, .grype/, .syft.yaml,
# .syft.yml, .syft/) fails the check: it would change what the scan reports.
#
# --out writes the valid exceptions to <file>, one "<id> TAB <image> TAB <expires>" per line.
#
# Needs bash, git and python3 (standard library only). Nothing is fetched.
# Exit status: 0 passed; 1 failed; 2 usage.
set -euo pipefail

NAME="check-image-exceptions"
FILE=".github/image-scan-exceptions.yaml"
MAXIMUM_DAYS=90
WARNING_DAYS=14

usage() {
    echo "usage: scripts/ci/$NAME.sh [--out=<file>]" >&2
}

out=""
for arg in "$@"; do
    case $arg in
        --out=?*) out=${arg#--out=} ;;
        -h | --help) usage; exit 0 ;;
        *) usage; echo "::error::$NAME: unknown argument: $arg" >&2; exit 2 ;;
    esac
done
case $out in
    "" | /*) ;;
    *) out="$PWD/$out" ;;
esac

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$here/../.." && pwd)

exec python3 -I - "$ROOT" "$FILE" "$MAXIMUM_DAYS" "$WARNING_DAYS" "$out" <<'PYTHON'
import datetime
import os
import re
import subprocess
import sys

NAME = "check-image-exceptions"
ROOT, FILE = sys.argv[1:3]
MAXIMUM, WARNING = int(sys.argv[3]), int(sys.argv[4])
OUT = sys.argv[5]
KEYS = ("id", "image", "reason", "expires")
OVERRIDES = re.compile(r"(^|/)\.(grype|syft)(\.ya?ml$|/|$)")

problems = []  # (path, line or None, message)


def value_of(text):
    """A plain or quoted value on one line, with an optional comment after it."""
    text = text.strip()
    if text[:1] in ("\"", "'"):
        match = re.fullmatch(r"(\"[^\"\\]*\"|'[^']*')(\s+#.*)?", text)
        return match.group(1)[1:-1].strip() if match else None
    text = re.split(r"(?:^|\s+)#", text)[0].strip()
    if text[:1] in tuple("&*|>{[!%@`"):
        return None
    return text


def read_entries(text):
    """The entries as (line, dict). Anything outside the documented form is a problem."""
    lines = [(number, line.rstrip()) for number, line in enumerate(text.splitlines(), 1)
             if line.strip() and not line.lstrip().startswith("#")]
    if not lines:
        problems.append((FILE, None, "the file has no 'exceptions' key"))
        return []
    number, head = lines[0]
    if re.fullmatch(r"exceptions:\s*\[\s*\](\s+#.*)?", head):
        for extra, _ in lines[1:]:
            problems.append((FILE, extra, "nothing may follow 'exceptions: []'"))
        return []
    if not re.fullmatch(r"exceptions:(\s+#.*)?", head):
        problems.append((FILE, number, "the file has to start with 'exceptions:' or 'exceptions: []'"))
        return []
    if len(lines) == 1:
        problems.append((FILE, number, "write 'exceptions: []' when there is no exception"))
    entries = []
    for number, line in lines[1:]:
        first = re.fullmatch(r"  - ([a-z]+):(?: (.*))?", line)
        following = re.fullmatch(r"    ([a-z]+):(?: (.*))?", line)
        match = first or following
        if not match or (following and not entries):
            problems.append((FILE, number, "this line is not in the documented form"))
            continue
        if first:
            entries.append((number, {}))
        key, value = match.group(1), value_of(match.group(2) or "")
        if key not in KEYS:
            problems.append((FILE, number, "unknown key: %s" % key))
        elif key in entries[-1][1]:
            problems.append((FILE, number, "the key %s is written twice" % key))
        elif value is None or "\t" in value:
            problems.append((FILE, number, "the value of %s cannot be read" % key))
        else:
            entries[-1][1][key] = value
    return entries


def main():
    listing = subprocess.run(["git", "-C", ROOT, "ls-files", "-z"], check=True, capture_output=True).stdout
    overrides = {p for p in listing.decode("utf-8", "surrogateescape").split("\0") if OVERRIDES.search(p)}
    overrides |= {n for n in (".grype.yaml", ".grype.yml", ".grype", ".syft.yaml", ".syft.yml", ".syft")
                  if os.path.lexists(os.path.join(ROOT, n))}
    for path in sorted(overrides):
        problems.append((path, None, "a configuration file of the scanner would change what the scan reports"))

    entries = []
    try:
        with open(os.path.join(ROOT, FILE), encoding="utf-8") as handle:
            entries = read_entries(handle.read())
    except (OSError, UnicodeError) as error:
        problems.append((FILE, None, "the file cannot be read: %s" % type(error).__name__))

    today = datetime.datetime.now(datetime.timezone.utc).date()
    valid, warnings = [], []
    for number, entry in entries:
        missing = [key for key in KEYS if not entry.get(key)]
        if missing:
            problems.append((FILE, number, "the entry lacks: %s" % ", ".join(missing)))
            continue
        written = entry["expires"]
        try:
            if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", written):
                raise ValueError
            expires = datetime.date.fromisoformat(written)
        except ValueError:
            problems.append((FILE, number, "expires is not a date written as YYYY-MM-DD: %s" % written))
            continue
        left = (expires - today).days
        if left < 0:
            problems.append((FILE, number, "the exception for %s expired on %s" % (entry["id"], written)))
        elif left > MAXIMUM:
            problems.append((FILE, number, "the exception for %s expires more than %d days ahead: %s"
                             % (entry["id"], MAXIMUM, written)))
        else:
            if left <= WARNING:
                warnings.append((number, "the exception for %s expires on %s (%d day(s) left)"
                                 % (entry["id"], written, left)))
            valid.append((entry["id"], entry["image"], written))

    for number, message in warnings:
        print("::warning file=%s,line=%d::%s: %s" % (FILE, number, NAME, message))
    for path, number, message in problems:
        place = "file=%s" % path if number is None else "file=%s,line=%d" % (path, number)
        print("::error %s::%s: %s" % (place, NAME, message))
    if problems:
        print("%s: %d problem(s)" % (NAME, len(problems)), file=sys.stderr)
        return 1
    if OUT:
        with open(OUT, "w", encoding="utf-8") as handle:
            for row in valid:
                handle.write("\t".join(row) + "\n")
    print("%s: %d valid exception(s)" % (NAME, len(valid)))
    return 0


sys.exit(main())
PYTHON
