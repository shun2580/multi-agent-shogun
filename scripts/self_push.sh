#!/usr/bin/env bash
# self_push.sh — push this base repository's main to GitHub with the App identity, then send one
# short notice: what was applied, and whether the pushed range touches a guarded file.
#
# Usage:
#   bash scripts/self_push.sh [--dry-run] --cmd=<ids> --purpose=<text> [--lord-decision=<text>]
#                             [--expect-tip=<40 hex characters>]
#
#   --cmd=<ids>             required; cmd_<number>[suffix], several joined with commas
#   --purpose=<text>        required; the purpose in Japanese, one line, 1 to 100 characters
#   --lord-decision=<text>  optional; the owner's decision behind a guarded change, one line,
#                           up to 200 characters (an empty value counts as not given)
#   --expect-tip=<sha>      the 40-character lowercase hexadecimal sha of the commit that was
#                           reviewed and is meant to be pushed. Required for a real run (without it
#                           nothing is checked or pushed: exit 2). A dry-run may leave it out; given,
#                           it is compared the same way. When local main is any other commit at the
#                           moment this script reads it, nothing is pushed or sent: one ERROR line
#                           with both shas, exit 1. What is pushed is that sha itself, never "main",
#                           so a commit added to main after the review cannot go out with it.
#   --dry-run               check and print the commits, verdicts, guard hits and the notice;
#                           no push, no notice sent, nothing written (reads the remote with
#                           ls-remote)
#   A dry-run ends with a line `tip: <40 characters>`: the commit a real run would push.
#   Arguments come in any order, each at most once. A missing or malformed one ends with exit 2
#   before any check.
#
# Steps:
#   1. flag features.git_push_self_allow in config/settings.yaml must be `on` (default off)
#   2. exactly one registry entry (config/projects.yaml) has push_via_app: true and this root as
#      path, with leak_scan: true and default_branch: main; its remote is the push target
#   3. the effective git config holds nothing that redirects or widens the push (same rules as
#      scripts/pretooluse_git_push_block.sh) and core.hooksPath is scripts/githooks
#   4. read the list of guarded paths, config/self_push_guards.tsv: one `<pattern><TAB><name>` per
#      line, `#` lines and empty lines skipped. A pattern ending in / covers everything below it,
#      one holding * ? [ is matched with fnmatchcase (* crosses /), any other is an exact path.
#      Refused when the list is missing, unreadable, empty or malformed, or when no entry covers
#      this script or the list itself. Refused also when, in the working tree, this script or the list
#      is not byte for byte the file of the commit to push (the tip of local main)
#   5a. local main must be the commit given by --expect-tip (read once, here; every later step and
#       the push use that one sha)
#   5. read the remote main (no credential helper) and require local main to be a fast-forward of it
#   6. list the commits to push (hash and title) on the terminal
#  6b. improvement trailers: a cmd in --cmd that has an `improvements:` field (a list of IMP-<3 digits>
#      ids, read from queue/shogun_to_karo.yaml, else queue/archive/cmds/<cmd>.yaml) needs a commit in
#      that range with the trailer `Improvement: IMP-<id>` for each id. Missing, a cmd found in
#      neither file, or a malformed field stops with exit 5, before the leak gate and the notice
#      (a dry-run prints the same verdict and exits 5). A cmd without the field passes as before.
#  6c. improvement records: scripts/check_improvements.py, taken from the commit to push, checks the
#      records mandate/improvements/IMP-*.md of that commit's tree (a copy of the tree, not the
#      working tree). Every `Improvement: IMP-<id>` trailer of the range also needs the file
#      mandate/improvements/IMP-<id>.md in that tree. A record outside the format or a missing file
#      stops with exit 5 (a dry-run too), with the checker's ERROR lines as they are. A missing
#      directory is fine (no records); a checker that is missing or cannot run stops with exit 1.
#   7. run the leak gate on exactly that range; require that it really guards this repository
#   8. push the reviewed sha with this one form (the pre-push hook runs the secret-value check and the
#      leak gate again; this form is used only here, inside the script, not by a hand-typed push):
#        git -c credential.helper= -c credential.helper=<root>/scripts/factory/git-credential-shogun-factory
#            -c credential.useHttpPath=true push <remote URL> <sha read in 5a>:refs/heads/main
#      .git/config is not rewritten; the URL is passed literally (origin's push URL is not used)
#   9. update refs/remotes/origin/main (a push to a literal URL does not do it) when origin's
#      fetch URL is that same remote
#  10. match every path changed by any commit of the pushed range (both sides of a rename, and
#      files changed and then changed back) against the list, and print each hit
#  11. send one notice with scripts/ntfy.sh: the ids and the purpose; only when something was hit,
#      the names of the hit entries and the owner's decision (or that none is attached); and the
#      compare page of the pushed range. Commit titles are not in it.
#
# Nothing is notified unless the push succeeded. Every failure prints its reason to stderr.
# Exit codes: 0 pushed and notified (or nothing to push; or dry-run would push) /
#             1 refused by a check (this includes local main not being the --expect-tip commit) /
#             2 wrong use / 3 git push failed /
#             4 pushed, but the notice or reading back failed (do NOT push again) /
#             5 stopped by the improvement trailer check (step 6b) or the improvement record check
#               (step 6c); nothing was pushed or sent
set -uo pipefail

usage() {
    echo "usage: bash scripts/self_push.sh [--dry-run] --cmd=<ids> --purpose=<text> [--lord-decision=<text>] [--expect-tip=<40 hex>]" >&2
}
bad_use() { echo "self_push: $*" >&2; usage; exit 2; }

DRY=0
CMD=""
PURPOSE=""
DECISION=""
EXPECT_TIP=""
SEEN=" "
for arg in "$@"; do
    case "$arg" in
        --dry-run|--cmd=*|--purpose=*|--lord-decision=*|--expect-tip=*) ;;
        *) bad_use "unknown argument" ;;
    esac
    name="${arg%%=*}"
    [[ "$SEEN" != *" $name "* ]] || bad_use "$name is given more than once"
    SEEN+="$name "
    case "$name" in
        --dry-run) DRY=1 ;;
        --cmd) CMD="${arg#*=}" ;;
        --purpose) PURPOSE="${arg#*=}" ;;
        --lord-decision) DECISION="${arg#*=}" ;;
        --expect-tip) EXPECT_TIP="${arg#*=}" ;;
    esac
done
[[ "$SEEN" == *" --cmd "* ]] || bad_use "--cmd is required"
[[ "$SEEN" == *" --purpose "* ]] || bad_use "--purpose is required"
if [[ "$SEEN" == *" --expect-tip "* ]]; then
    [[ "$EXPECT_TIP" =~ ^[0-9a-f]{40}$ ]] || bad_use "--expect-tip is not 40 lowercase hexadecimal characters"
elif (( ! DRY )); then
    bad_use "--expect-tip is required for a real run (take it from the 'tip:' line of a dry-run)"
fi

read -r -d '' ARGCHECK <<'PY' || true
import re, sys

cmd, purpose, decision = sys.argv[1:4]

def fail(msg):
    print("self_push: " + msg, file=sys.stderr)
    sys.exit(1)

def one_line(name, value, limit):
    try:
        value.encode("utf-8")
    except UnicodeError:
        fail(name + " is not valid UTF-8")
    if value and value.splitlines() != [value]:
        fail(name + " must be one line")
    if len(value) > limit:
        fail("%s is longer than %d characters" % (name, limit))

if not re.fullmatch(r"cmd_[0-9]+[a-z0-9_]*(,cmd_[0-9]+[a-z0-9_]*)*", cmd):
    fail("--cmd is not in the form cmd_<number>[suffix][,...]")
if not purpose.strip():
    fail("--purpose is empty")
one_line("--purpose", purpose, 100)
one_line("--lord-decision", decision, 200)
PY
python3 -I -B -c "$ARGCHECK" "$CMD" "$PURPOSE" "$DECISION" || { usage; exit 2; }
[[ "$DECISION" =~ [^[:space:]] ]] || DECISION=""

ROOT="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.." && pwd -P)" || exit 1
SETTINGS="$ROOT/config/settings.yaml"
REGISTRY="$ROOT/config/projects.yaml"
HELPER="$ROOT/scripts/factory/git-credential-shogun-factory"
GATE="$ROOT/scripts/githooks/common/leak_gate.py"
GUARDS_NAME="config/self_push_guards.tsv"
PYTHON="$ROOT/.venv/bin/python3"
[ -x "$PYTHON" ] || PYTHON="python3"

# The checks must look at this repository and this registry, not at whatever the caller exported.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_NAMESPACE
unset SHOGUN_PROJECTS_FILE SHOGUN_LEAK_WORDS_FILE SHOGUN_SECRETS_FILE SHOGUN_FACTORY_REGISTRY
export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=''

die() { # exit-code message...
    local code="$1"; shift
    echo "self_push: $*" >&2
    exit "$code"
}

G() { git -C "$ROOT" "$@"; }

REFUSALS=()
refuse() { # a check that a dry-run reports and goes on from; a real run stops
    if (( DRY )); then
        REFUSALS+=("$1")
        echo "check: NG — $1"
    else
        die 1 "refused: $1"
    fi
}

# ---- 1. flag ----
FLAG="$(grep -E '^[[:space:]]*git_push_self_allow:' "$SETTINGS" 2>/dev/null | head -1 | sed -E \
    -e 's/^[[:space:]]*git_push_self_allow:[[:space:]]*//' -e 's/[[:space:]]*#.*$//' \
    -e 's/[[:space:]]*$//' -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\1/")"
if [ "$FLAG" = "on" ]; then
    (( DRY )) && echo "check: ok — flag git_push_self_allow is on"
else
    refuse "flag features.git_push_self_allow is not 'on' in config/settings.yaml"
fi

# ---- 2 and 3. registry entry, repository shape, effective config ----
read -r -d '' PREFLIGHT <<'PY' || true
import os, re, subprocess, sys
import yaml

root, registry = sys.argv[1], sys.argv[2]

def fail(msg):
    print("self_push: " + msg, file=sys.stderr)
    sys.exit(1)

def git(*a):
    r = subprocess.run(["git", "-C", root, *a], capture_output=True, text=True, timeout=10)
    if r.returncode != 0:
        fail("git %s failed" % a[0])
    return r.stdout.strip()

if os.path.realpath(git("rev-parse", "--show-toplevel")) != root:
    fail("this script's directory is not the root of a repository")
if os.path.realpath(os.path.join(root, git("rev-parse", "--git-common-dir"))) != os.path.join(root, ".git"):
    fail("run it in the base repository itself, not in a linked worktree")
try:
    with open(registry, encoding="utf-8") as f:
        projects = yaml.safe_load(f)["projects"]
    hits = [p for p in projects
            if p.get("push_via_app") is True and p.get("path")
            and os.path.realpath(os.path.expanduser(p["path"])) == root]
except Exception as e:
    fail("the registry cannot be read (%s)" % type(e).__name__)
if len(hits) != 1:
    fail("the registry needs exactly one entry with push_via_app: true for this root (found %d)" % len(hits))
entry = hits[0]
if entry.get("leak_scan") is not True:
    fail("the registry entry has no leak_scan: true")
if entry.get("default_branch") != "main":
    fail("the registry entry's default_branch is not main")
url = entry.get("remote")
# plain http only toward this machine (the same rule as the credential helper; used by the tests)
if not isinstance(url, str) or not re.fullmatch(
        r"(https://github\.com|http://(127\.0\.0\.1|localhost):[0-9]+)/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git", url):
    fail("the registry entry's remote is not an HTTPS GitHub URL")
hooks_path = None
for item in git("config", "--list", "-z").split("\0"):
    if not item:
        continue
    key, _, value = item.partition("\n")
    bad = None
    if key.startswith("url.") and key.endswith((".insteadof", ".pushinsteadof")) and url.startswith(value):
        bad = "a url.*.insteadOf / pushInsteadOf rewrites the remote URL"
    elif key.startswith("remote." + url + "."):
        bad = "a remote section is named after the URL"
    elif key.startswith("credential.") and key.count(".") >= 2 and key.endswith(".helper"):
        bad = "a URL-scoped credential helper is configured"
    elif key.startswith("http.") and key.endswith(".extraheader"):
        bad = "an http extra header is configured"
    elif key in ("push.followtags", "push.recursesubmodules", "submodule.recurse"):
        bad = "%s is configured" % key
    if bad:
        fail("the effective git config would change the push: " + bad)
    if key == "core.hookspath":
        hooks_path = value
hooks = os.path.join(root, "scripts", "githooks")
if not hooks_path or os.path.realpath(os.path.join(root, os.path.expanduser(hooks_path))) != hooks:
    fail("core.hooksPath is not scripts/githooks, so the pre-push checks would not run")
if not os.access(os.path.join(hooks, "pre-push"), os.X_OK):
    fail("scripts/githooks/pre-push is missing or not executable")
print(url)
PY
URL="$("$PYTHON" -I -B -c "$PREFLIGHT" "$ROOT" "$REGISTRY")" || die 1 "refused: registry or repository check failed"
[ -x "$HELPER" ] || die 1 "refused: the credential helper is missing or not executable"
(( DRY )) && echo "check: ok — registry entry, repository and git config (remote: $URL)"

# ---- 4. the list of guarded paths ----
read -r -d '' GUARD <<'PY' || true
import fnmatch, sys

def matches(pattern, path):
    if pattern.endswith("/"):
        return path.startswith(pattern)
    if any(c in pattern for c in "*?["):
        return fnmatch.fnmatchcase(path, pattern)
    return path == pattern

def parse(text):
    entries = []
    for number, line in enumerate(text.split("\n"), 1):
        if line == "" or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 2 or not fields[0] or not fields[1].strip() or fields[1].splitlines() != [fields[1]]:
            raise ValueError("line %d is not <pattern><TAB><name>" % number)
        entries.append((fields[0], fields[1]))
    return entries

def out(line):
    sys.stdout.buffer.write((line + "\n").encode("utf-8", "backslashreplace"))

# load <file> <required path>... : print the usable entries, or one line saying why there are none
def load(path, *required):
    try:
        with open(path, "rb") as f:
            entries = parse(f.read().decode("utf-8"))
    except OSError as exc:
        return "it cannot be read (%s)" % type(exc).__name__
    except UnicodeError:
        return "it is not valid UTF-8"
    except ValueError as exc:
        return str(exc)
    if not entries:
        return "it has no entry"
    for need in required:
        if not any(matches(pattern, need) for pattern, _ in entries):
            return "no entry covers " + need
    for entry in entries:
        out("\t".join(entry))
    return None

# match <entries> : NUL separated paths on stdin; print the hit names (first line), then each hit
def match(text):
    entries = parse(text)
    raw = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    paths = sorted({p.lstrip("\n") for p in raw.split("\0")} - {""})
    names, hits = set(), []
    for path in paths:
        shown = path if path.isprintable() else repr(path)
        for pattern, name in entries:
            if matches(pattern, path):
                names.add(name)
                line = "guard hit: %s -> %s" % (shown, name)
                if line not in hits:
                    hits.append(line)
    out("・".join(n for n in dict.fromkeys(name for _, name in entries) if n in names))
    for line in hits:
        out(line)

if sys.argv[1] == "load":
    why = load(*sys.argv[2:])
    if why:
        out(why)
        sys.exit(1)
else:
    match(sys.argv[2])
PY
if GUARDS="$("$PYTHON" -I -B -c "$GUARD" load "$ROOT/$GUARDS_NAME" scripts/self_push.sh "$GUARDS_NAME")"; then
    (( DRY )) && echo "check: ok — guard list $GUARDS_NAME"
else
    refuse "the guard list $GUARDS_NAME is unusable: $GUARDS"
    GUARDS=""
fi

# Both files are read from the working tree, so they must be those of the commit to push: the tip of
# local main, whatever is checked out. The bytes are compared directly, so that index flags
# (assume-unchanged, skip-worktree) cannot hide a change.
LOCAL="$(G rev-parse --verify -q 'refs/heads/main^{commit}')" || die 1 "refused: there is no local branch main"
# The one read of local main. Every later step and the push work on this sha, so what was reviewed
# (EXPECT_TIP) is exactly what goes out, whatever is committed to main afterwards.
if [ -n "$EXPECT_TIP" ] && [ "$LOCAL" != "$EXPECT_TIP" ]; then
    echo "ERROR: self_push: local main is $LOCAL but --expect-tip is $EXPECT_TIP; nothing was pushed or sent (run a dry-run again and review the new commits)" >&2
    exit 1
fi
same_as_commit() { # path
    [ -f "$ROOT/$1" ] && [ ! -L "$ROOT/$1" ] \
        && G --no-replace-objects cat-file -e "$LOCAL:$1" 2>/dev/null \
        && cmp -s "$ROOT/$1" <(G --no-replace-objects cat-file blob "$LOCAL:$1")
}
CHANGED=()
for path in scripts/self_push.sh "$GUARDS_NAME"; do
    same_as_commit "$path" || CHANGED+=("$path")
done
if (( ${#CHANGED[@]} == 0 )); then
    (( DRY )) && echo "check: ok — this script and the guard list are those of the commit to push"
else
    refuse "not the same in the working tree as in the commit to push (local main): ${CHANGED[*]}"
fi

# Every path changed by any commit of old..new, merges compared with each parent; sets GUARD_NAMES.
GUARD_NAMES=""
guard_check() { # old new
    local found
    found="$(G --no-replace-objects -c log.diffMerges=separate log --format= --name-only --no-renames -m -z \
                 --no-show-signature --no-relative --ignore-submodules=none "$1..$2" \
             | "$PYTHON" -I -B -c "$GUARD" match "$GUARDS")" || return 1
    GUARD_NAMES="${found%%$'\n'*}"
    if [[ "$found" == *$'\n'* ]]; then
        printf '%s\n' "${found#*$'\n'}"
    fi
}

build_notice() { # new; sets NOTICE
    NOTICE="本陣に反映: ${CMD}(${PURPOSE})"
    if [ -n "$GUARD_NAMES" ]; then
        NOTICE+=$'\n'"⚠ 守りの変更あり: ${GUARD_NAMES}"
        if [ -n "$DECISION" ]; then
            NOTICE+=$'\n'"殿の決め: ${DECISION}"
        else
            NOTICE+=$'\n'"殿の決めと紐づかぬ"
        fi
    fi
    NOTICE+=$'\n'"${URL%.git}/compare/${OLD}...$1"
}

# ---- 5. remote main and fast-forward ----
# Reading needs no identity: no credential helper, so no token is issued for it.
remote_main() {
    local out
    out="$(timeout 60 git -C "$ROOT" -c credential.helper= ls-remote "$URL" refs/heads/main)" || return 1
    awk '$2 == "refs/heads/main" { print $1 }' <<<"$out"
}
OLD="$(remote_main)" || die 1 "refused: cannot read the remote main (git ls-remote failed)"
[[ "$OLD" =~ ^[0-9a-f]{40,64}$ ]] || die 1 "refused: the remote has no branch main"
if [ "$OLD" = "$LOCAL" ]; then
    echo "self_push: nothing to push (the remote main is ${LOCAL:0:10})"
    (( DRY )) && echo "tip: $LOCAL"
    (( ${#REFUSALS[@]} == 0 )) || exit 1
    exit 0
fi
G cat-file -e "${OLD}^{commit}" 2>/dev/null \
    || die 1 "refused: the remote main ${OLD:0:10} is not known locally (not a fast-forward; someone else pushed)"
G merge-base --is-ancestor "$OLD" "$LOCAL" \
    || die 1 "refused: local main ${LOCAL:0:10} is not a fast-forward of the remote main ${OLD:0:10}"
(( DRY )) && echo "check: ok — fast-forward ${OLD:0:10}..${LOCAL:0:10}"

# ---- 6. the commits ----
commit_lines() { # old new
    G -c core.quotepath=off log --reverse --abbrev=10 --format='%h %s' "$1..$2"
}
LIST="$(commit_lines "$OLD" "$LOCAL")" || die 1 "refused: cannot list the commits"
COUNT="$(G rev-list --count "$OLD..$LOCAL")" || die 1 "refused: cannot count the commits"
echo "commits to push (oldest first): $COUNT"
printf '%s\n' "$LIST"

# ---- 6b. improvement trailers ----
# A cmd with an `improvements:` field is an improvement: its commits must say so with trailers, so
# that what changed and when can be counted later. The trailers are read with git's own parser
# (the last paragraph of a message), not by searching the text.
read -r -d '' IMPCHECK <<'PY' || true
import os, re, sys
import yaml

root, cmds, old, new = sys.argv[1:5]
IMP = re.compile(r"IMP-[0-9]{3}")
LIVE = "queue/shogun_to_karo.yaml"
problems = []

def load(rel):
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        data = yaml.safe_load(f)
    items = data["commands"] if isinstance(data, dict) else None
    if not isinstance(items, list) or not all(isinstance(i, dict) for i in items):
        raise ValueError("no list of cmds")
    return items

def shown(value):
    text = repr(value)
    return text if len(text) <= 60 else text[:57] + "..."

live, live_ok = [], True
if os.path.exists(os.path.join(root, LIVE)):
    try:
        live = load(LIVE)
    except Exception as exc:
        live_ok = False
        problems.append("ERROR: improvement check: %s cannot be read as a list of cmds (%s)" % (LIVE, type(exc).__name__))

needed = []  # (cmd, id)
for cmd in cmds.split(",") if live_ok else []:
    rel = "queue/archive/cmds/%s.yaml" % cmd
    entry = None
    for source, loader in ((LIVE, lambda: live), (rel, lambda: load(rel) if os.path.exists(os.path.join(root, rel)) else [])):
        try:
            hits = [i for i in loader() if i.get("id") == cmd]
        except Exception as exc:
            problems.append("ERROR: improvement check: %s cannot be read as a list of cmds (%s)" % (source, type(exc).__name__))
            entry = False
            break
        if len(hits) > 1:
            problems.append("ERROR: improvement check: %s appears more than once in %s" % (cmd, source))
            entry = False
            break
        if hits:
            entry = hits[0]
            break
    if entry is None:
        problems.append("ERROR: improvement check: %s is in neither %s nor %s, so whether it lists an improvement cannot be told" % (cmd, LIVE, rel))
        continue
    if entry is False or "improvements" not in entry:
        continue
    ids = entry["improvements"]
    if not (isinstance(ids, list) and ids and all(isinstance(i, str) and IMP.fullmatch(i) for i in ids)):
        problems.append("ERROR: improvement check: %s: improvements must be a list of IMP-<3 digits> ids, one at least (found: %s)" % (cmd, shown(ids)))
        continue
    for i in dict.fromkeys(ids):
        needed.append((cmd, i))

have = {line.strip() for line in sys.stdin.buffer.read().decode("utf-8", "replace").split("\n")}
missing = [(c, i) for c, i in needed if i not in have]
span = "%s..%s" % (old, new)
for c, i in missing:
    problems.append('ERROR: improvement trailer missing: %s lists %s, but no commit in %s has the trailer "Improvement: %s"' % (c, i, span, i))
if missing:
    flags = " ".join('--trailer "Improvement: %s"' % i for i in dict.fromkeys(i for _, i in missing))
    problems.append('ERROR: fix: add a commit to the range with the trailer (history is not rewritten), for example: '
                    'git commit --allow-empty -m "docs: note the improvement" %s' % flags)
if problems:
    print("\n".join(problems))
    sys.exit(1)
if needed:
    print("improvement trailers: " + ", ".join("%s %s" % (c, i) for c, i in needed) + " found in " + span)
else:
    print("improvement trailers: no cmd lists improvements, nothing to check")
PY
TRAILERS="$(G --no-replace-objects log --no-show-signature --format='%(trailers:key=Improvement,valueonly,unfold)' "$OLD..$LOCAL")" \
    || die 1 "refused: the improvement trailer check could not run"
IMP_OUT="$(printf '%s\n' "$TRAILERS" | "$PYTHON" -I -B -c "$IMPCHECK" "$ROOT" "$CMD" "${OLD:0:10}" "${LOCAL:0:10}")"
IMP_RC=$?
case "$IMP_RC" in
    0) if (( DRY )); then echo "check: ok — $IMP_OUT"; else echo "$IMP_OUT"; fi ;;
    1) printf '%s\n' "$IMP_OUT" >&2
       if (( DRY )); then echo "dry-run: a real run would be refused (improvement trailer check, exit 5; nothing was pushed or sent)"; echo "tip: $LOCAL"; fi
       exit 5 ;;
    *) die 1 "refused: the improvement trailer check could not run" ;;
esac

# ---- 6c. improvement records ----
# The records are judged as the commit to push holds them: the checker and the records are read from
# the tree of local main (not the working tree) into a throw-away directory, and the checker runs
# there. Its output and exit status are the checker's own contract (0 ok, 1 ERROR lines).
read -r -d '' IMPREC <<'PY' || true
import os, re, subprocess, sys, tempfile

root, local = sys.argv[1:3]
DIR = "mandate/improvements"
CHECKER = "scripts/check_improvements.py"
ID = re.compile(r"IMP-[0-9]{3}")
SAFE = re.compile(r"[A-Za-z0-9._-]+")
REGULAR = ("100644", "100755")

def cannot(msg):
    print("self_push: improvement record check: " + msg, file=sys.stderr)
    sys.exit(2)

def git(*args):
    try:
        r = subprocess.run(["git", "-C", root, "--no-replace-objects", *args], capture_output=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        cannot("git could not be run")
    if r.returncode != 0:
        cannot("git %s failed" % args[0])
    return r.stdout

def entries(*args):
    out = []
    for rec in git("ls-tree", "-z", *args).split(b"\0"):
        if rec:
            meta, _, name = rec.partition(b"\t")
            mode, kind, sha = meta.decode("ascii").split(" ")
            out.append((mode, kind, sha, name.decode("utf-8", "backslashreplace")))
    return out

found = entries(local, "--", CHECKER)
if len(found) != 1 or found[0][1] != "blob" or found[0][0] not in REGULAR:
    cannot("%s is not in the commit to push as a regular file, so the records cannot be checked" % CHECKER)
checker = git("cat-file", "blob", found[0][2])

top = entries(local, "--", DIR)
children = []
if top:
    if top[0][1] != "tree":
        cannot("%s is not a directory in the commit to push" % DIR)
    children = entries(top[0][2])

problems, records = [], {}
for mode, kind, sha, name in children:
    if not (name.startswith("IMP-") and name.endswith(".md")):
        continue
    if kind != "blob" or mode not in REGULAR or not SAFE.fullmatch(name):
        problems.append("ERROR: %s/%s: not a regular file with a plain name" % (DIR, name))
    else:
        records[name] = sha

ids = sorted({line.strip() for line in sys.stdin.read().split("\n") if ID.fullmatch(line.strip())})
for i in ids:
    if i + ".md" not in records:
        problems.append('ERROR: improvement record missing: the range has the trailer "Improvement: %s", '
                        "but %s/%s.md is not a file of the commit to push" % (i, DIR, i))

with tempfile.TemporaryDirectory(prefix="self_push_imp_") as tmp:
    script = os.path.join(tmp, "check_improvements.py")
    with open(script, "wb") as fh:
        fh.write(checker)
    if top:
        os.makedirs(os.path.join(tmp, DIR))
        for name, sha in records.items():
            with open(os.path.join(tmp, DIR, name), "wb") as fh:
                fh.write(git("cat-file", "blob", sha))
    try:
        r = subprocess.run([sys.executable, "-I", "-B", script, "--dir", DIR], cwd=tmp,
                           capture_output=True, text=True, errors="replace", timeout=60)
    except (OSError, subprocess.SubprocessError):
        cannot("the checker could not be run")

if r.returncode not in (0, 1):
    sys.stderr.write(r.stderr)
    cannot("the checker ended with status %d (not 0 or 1)" % r.returncode)
lines = [l for l in r.stdout.split("\n") if l]
if r.returncode == 1 and not any(l.startswith("ERROR:") for l in lines):
    problems.append("ERROR: improvement record check: the checker ended with status 1 without an ERROR line")
if r.returncode == 1 or problems:
    if r.returncode == 0:
        lines = []
    print("\n".join(lines + problems))
    sys.exit(1)
print("improvement records: " + "; ".join(lines)
      + ("; every trailer of the range has its record: " + ", ".join(ids) if ids else ""))
PY
REC_OUT="$(printf '%s\n' "$TRAILERS" | "$PYTHON" -I -B -c "$IMPREC" "$ROOT" "$LOCAL")"
REC_RC=$?
case "$REC_RC" in
    0) if (( DRY )); then echo "check: ok — $REC_OUT"; else echo "$REC_OUT"; fi ;;
    1) printf '%s\n' "$REC_OUT" >&2
       if (( DRY )); then echo "dry-run: a real run would be refused (improvement record check, exit 5; nothing was pushed or sent)"; echo "tip: $LOCAL"; fi
       exit 5 ;;
    *) die 1 "refused: the improvement record check could not run" ;;
esac

# ---- 7. leak gate ----
# `check` passes silently for a repository it does not guard, so first require that it guards this one.
read -r -d '' GUARDED <<'PY' || true
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("leak_gate", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
sys.modules["leak_gate"] = mod
spec.loader.exec_module(mod)
os.chdir(sys.argv[2])
try:
    ok = mod.this_git_dir() in mod.guarded_git_dirs()
except mod.GateError as exc:
    print("self_push: leak gate: %s" % exc, file=sys.stderr)
    ok = False
sys.exit(0 if ok else 1)
PY
if ! python3 -I -B -c "$GUARDED" "$GATE" "$ROOT"; then
    refuse "the leak gate does not guard this repository"
elif printf 'refs/heads/main %s refs/heads/main %s\n' "$LOCAL" "$OLD" \
        | (cd "$ROOT" && python3 -I -B "$GATE" check "$URL" "$URL"); then
    (( DRY )) && echo "check: ok — leak gate passed on ${COUNT} commits"
else
    refuse "the leak gate blocked the push (see the report above)"
fi

if (( DRY )); then
    echo "note: the secret-value check runs in the pre-push hook at push time (not run by --dry-run)"
    if [ -z "$GUARDS" ]; then
        echo "notice: not built (the guard list is unusable)"
    elif guard_check "$OLD" "$LOCAL"; then
        build_notice "$LOCAL"
        printf 'notice (not sent):\n%s\n' "$NOTICE"
    else
        refuse "cannot match the changed paths against the guard list"
    fi
    if (( ${#REFUSALS[@]} == 0 )); then
        echo "dry-run: a real run would push $COUNT commits (nothing was pushed or sent)"
        echo "tip: $LOCAL"
        exit 0
    fi
    echo "dry-run: a real run would be refused (${#REFUSALS[@]} reason(s) above; nothing was pushed or sent)"
    echo "tip: $LOCAL"
    exit 1
fi

# ---- 8. push ----
timeout 300 git -C "$ROOT" -c credential.helper= -c "credential.helper=$HELPER" -c credential.useHttpPath=true \
    push "$URL" "$LOCAL:refs/heads/main"
rc=$?
(( rc == 0 )) || die 3 "git push failed (exit $rc); nothing was notified"

# ---- read back what was pushed ----
# What was pushed is exactly $LOCAL (the sha read once in 5a), so the range, the guard check and the
# notice are all about $LOCAL, even if main has moved on locally or the remote has since advanced.
# The read-back only confirms that the remote main now holds $LOCAL.
AFTER=0
NEW="$LOCAL"
TIP="$(remote_main)" || TIP=""
if ! { [ -n "$TIP" ] && G merge-base --is-ancestor "$LOCAL" "$TIP" 2>/dev/null; }; then
    echo "self_push: warning: could not confirm the remote main after the push; reporting ${LOCAL:0:10}" >&2
    AFTER=4
fi

# ---- 9. tracking ref ----
if [ "$(G remote get-url origin 2>/dev/null)" = "$URL" ]; then
    G update-ref refs/remotes/origin/main "$NEW" \
        || { echo "self_push: warning: could not update refs/remotes/origin/main" >&2; AFTER=4; }
else
    echo "self_push: note: origin's fetch URL differs from the pushed remote; refs/remotes/origin/main is left as it is"
fi

# ---- 10 and 11. guard hits and the notice ----
guard_check "$OLD" "$NEW" \
    || die 4 "pushed ${OLD:0:10}..${NEW:0:10}, but the guard check failed, so no notice was sent (do NOT push again)"
build_notice "$NEW"
# ntfy.sh sends only when called from inside the repository
if ! (cd "$ROOT" && bash scripts/ntfy.sh "$NOTICE"); then
    printf 'notice that failed:\n%s\n' "$NOTICE" >&2
    die 4 "pushed ${OLD:0:10}..${NEW:0:10}, but the notice failed (do NOT push again; send the notice above by hand)"
fi

echo "self_push: pushed $COUNT commits (${OLD:0:10}..${NEW:0:10}) and sent the notice"
exit "$AFTER"
