#!/usr/bin/env bash
# self_push.sh — push this base repository's main to GitHub with the App identity, then tell
# the lord which commits were pushed.
#
# Usage:
#   bash scripts/self_push.sh             check, push, notify
#   bash scripts/self_push.sh --dry-run   check and print the commits and verdicts; no push, no
#                                         notice, nothing written (reads the remote with ls-remote)
#
# Steps:
#   1. flag features.git_push_self_allow in config/settings.yaml must be `on` (default off)
#   2. exactly one registry entry (config/projects.yaml) has push_via_app: true and this root as
#      path, with leak_scan: true and default_branch: main; its remote is the push target
#   3. the effective git config holds nothing that redirects or widens the push (same rules as
#      scripts/pretooluse_git_push_block.sh) and core.hooksPath is scripts/githooks
#   4. read the remote main (no credential helper) and require local main to be a fast-forward of it
#   5. list the commits to push (hash and title)
#   6. run the leak gate on exactly that range; require that it really guards this repository
#   7. push with the one allowed form (the pre-push hook runs the secret-value check and the leak
#      gate again):
#        git -c credential.helper= -c credential.helper=<root>/scripts/factory/git-credential-shogun-factory
#            -c credential.useHttpPath=true push <remote URL> main:main
#      .git/config is not rewritten; the URL is passed literally (origin's push URL is not used)
#   8. update refs/remotes/origin/main (a push to a literal URL does not do it) when origin's
#      fetch URL is that same remote
#   9. send the commit list with scripts/ntfy.sh. A long list is split into numbered messages of
#      at most 3500 bytes each, at most 5; commits beyond that are counted, with the range to look up.
#      Titles longer than 100 characters are cut.
#
# Nothing is notified unless the push succeeded. Every failure prints its reason to stderr.
# Exit codes: 0 pushed and notified (or nothing to push; or dry-run would push) /
#             1 refused by a check / 2 wrong use / 3 git push failed /
#             4 pushed, but the notice or reading back failed (do NOT push again)
set -uo pipefail

PART_BYTES=3500
MAX_PARTS=5
TITLE_CHARS=100

usage() { echo "usage: bash scripts/self_push.sh [--dry-run]" >&2; }

DRY=0
case "$#:${1:-}" in
    0:) ;;
    1:--dry-run) DRY=1 ;;
    *) usage; exit 2 ;;
esac

ROOT="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.." && pwd -P)" || exit 1
SETTINGS="$ROOT/config/settings.yaml"
REGISTRY="$ROOT/config/projects.yaml"
HELPER="$ROOT/scripts/factory/git-credential-shogun-factory"
GATE="$ROOT/scripts/githooks/common/leak_gate.py"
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

# ---- 4. remote main and fast-forward ----
# Reading needs no identity: no credential helper, so no token is issued for it.
remote_main() {
    local out
    out="$(timeout 60 git -C "$ROOT" -c credential.helper= ls-remote "$URL" refs/heads/main)" || return 1
    awk '$2 == "refs/heads/main" { print $1 }' <<<"$out"
}
LOCAL="$(G rev-parse --verify -q 'refs/heads/main^{commit}')" || die 1 "refused: there is no local branch main"
OLD="$(remote_main)" || die 1 "refused: cannot read the remote main (git ls-remote failed)"
[[ "$OLD" =~ ^[0-9a-f]{40,64}$ ]] || die 1 "refused: the remote has no branch main"
if [ "$OLD" = "$LOCAL" ]; then
    echo "self_push: nothing to push (the remote main is ${LOCAL:0:10})"
    (( ${#REFUSALS[@]} == 0 )) || exit 1
    exit 0
fi
G cat-file -e "${OLD}^{commit}" 2>/dev/null \
    || die 1 "refused: the remote main ${OLD:0:10} is not known locally (not a fast-forward; someone else pushed)"
G merge-base --is-ancestor "$OLD" "$LOCAL" \
    || die 1 "refused: local main ${LOCAL:0:10} is not a fast-forward of the remote main ${OLD:0:10}"
(( DRY )) && echo "check: ok — fast-forward ${OLD:0:10}..${LOCAL:0:10}"

# ---- 5. the commits ----
commit_lines() { # old new
    G -c core.quotepath=off log --reverse --abbrev=10 --format='%h %s' "$1..$2"
}
LIST="$(commit_lines "$OLD" "$LOCAL")" || die 1 "refused: cannot list the commits"
COUNT="$(G rev-list --count "$OLD..$LOCAL")" || die 1 "refused: cannot count the commits"
echo "commits to push (oldest first): $COUNT"
printf '%s\n' "$LIST"

# ---- 6. leak gate ----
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
    if (( ${#REFUSALS[@]} == 0 )); then
        echo "dry-run: a real run would push $COUNT commits (nothing was pushed or sent)"
        exit 0
    fi
    echo "dry-run: a real run would be refused (${#REFUSALS[@]} reason(s) above; nothing was pushed or sent)"
    exit 1
fi

# ---- 7. push ----
timeout 300 git -C "$ROOT" -c credential.helper= -c "credential.helper=$HELPER" -c credential.useHttpPath=true \
    push "$URL" main:main
rc=$?
(( rc == 0 )) || die 3 "git push failed (exit $rc); nothing was notified"

# ---- read back what was pushed (main may have moved between the listing and the push) ----
AFTER=0
NEW="$LOCAL"
TIP="$(remote_main)" || TIP=""
if [ -n "$TIP" ] && G merge-base --is-ancestor "$LOCAL" "$TIP" 2>/dev/null; then
    NEW="$TIP"
else
    echo "self_push: warning: could not confirm the remote main after the push; reporting ${LOCAL:0:10}" >&2
    AFTER=4
fi
if [ "$NEW" != "$LOCAL" ]; then
    echo "self_push: main moved before the push; the pushed tip is ${NEW:0:10}"
    LIST="$(commit_lines "$OLD" "$NEW")"
    COUNT="$(G rev-list --count "$OLD..$NEW")"
    printf '%s\n' "$LIST"
fi

# ---- 8. tracking ref ----
if [ "$(G remote get-url origin 2>/dev/null)" = "$URL" ]; then
    G update-ref refs/remotes/origin/main "$NEW" \
        || { echo "self_push: warning: could not update refs/remotes/origin/main" >&2; AFTER=4; }
else
    echo "self_push: note: origin's fetch URL differs from the pushed remote; refs/remotes/origin/main is left as it is"
fi

# ---- 9. notice ----
read -r -d '' SPLIT <<'PY' || true
import sys
old, new, count, part_bytes, max_parts, title_chars = sys.argv[1:7]
count, part_bytes, max_parts, title_chars = map(int, (count, part_bytes, max_parts, title_chars))
lines = []
for raw in sys.stdin.buffer.read().decode("utf-8", "replace").splitlines():
    h, _, title = raw.partition(" ")
    if len(title) > title_chars:
        title = title[:title_chars - 3] + "..."
    lines.append("%s %s" % (h, title))
room = part_bytes - 300  # header and the closing line
parts, cur, size = [], [], 0
for line in lines:
    n = len(line.encode("utf-8")) + 1
    if cur and size + n > room:
        parts.append(cur)
        cur, size = [], 0
    cur.append(line)
    size += n
if cur:
    parts.append(cur)
dropped = sum(len(p) for p in parts[max_parts:])
parts = parts[:max_parts]
if dropped:
    parts[-1].append("... and %d more: git log --oneline %s..%s" % (dropped, old, new))
for i, p in enumerate(parts, 1):
    head = "multi-agent-shogun: pushed %d commits to main (%s..%s)" % (count, old, new)
    if len(parts) > 1:
        head += " [%d/%d]" % (i, len(parts))
    sys.stdout.buffer.write(("\n".join([head, *p])).encode("utf-8") + b"\0")
PY
PARTS=()
while IFS= read -r -d '' part; do
    PARTS+=("$part")
done < <(printf '%s\n' "$LIST" | "$PYTHON" -I -B -c "$SPLIT" "${OLD:0:10}" "${NEW:0:10}" "$COUNT" "$PART_BYTES" "$MAX_PARTS" "$TITLE_CHARS")
(( ${#PARTS[@]} > 0 )) || die 4 "pushed ${OLD:0:10}..${NEW:0:10}, but the notice could not be built (do NOT push again)"

failed=0
for part in "${PARTS[@]}"; do
    # ntfy.sh sends only when called from inside the repository
    (cd "$ROOT" && bash scripts/ntfy.sh "$part") || failed=$((failed + 1))
done
(( failed == 0 )) \
    || die 4 "pushed ${OLD:0:10}..${NEW:0:10}, but $failed of ${#PARTS[@]} notice(s) failed (do NOT push again; send the list above by hand)"

echo "self_push: pushed $COUNT commits (${OLD:0:10}..${NEW:0:10}) and sent ${#PARTS[@]} notice(s)"
exit "$AFTER"
