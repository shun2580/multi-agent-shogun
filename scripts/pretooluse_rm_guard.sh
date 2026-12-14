#!/usr/bin/env bash
# PreToolUse hook (Bash): deny a recursive rm whose target resolves outside this repository's
# work tree (D002), and a recursive rm of the work tree's own .git.
#
# Denied:
#   - rm with a recursive flag (-r -R -rf -fr -Rf --recursive, also the abbreviations --r ... --recursive,
#     also when the flag stands after the targets) where at least one target
#       * resolves outside the work tree (/tmp, $HOME, ~, /, /mnt/*, ".." that leaves the tree,
#         a path after a cd in the same call, a symlink parent that leads out), or
#       * is the work tree root itself, or the .git of the work tree, or
#       * cannot be resolved: an unknown variable, $(...), `...`, $((...)), a loop variable,
#         a target that comes from stdin (xargs rm -r) or from find -exec ... {} (closed side).
#   - also when the rm is wrapped: sudo/env/command/nice/timeout..., bash -c '...', eval '...',
#     xargs rm, find -exec rm, a heredoc body run by a shell, $(...) inside another command.
# Passed:
#   - rm without a recursive flag; a recursive rm whose targets all resolve inside the work tree;
#     a call without rm; "rm" only inside a string (echo "rm -rf /", grep "rm -rf").
#   - a variable assigned earlier in the same call to a fixed path (W=.work/x; rm -rf -- "$W"),
#     and the form "${L:?}"/*.log with L assigned that way, are resolved and judged by their value
#     (instructions/common/forbidden_actions.md, "rm を含む呼びの書き方の作法").
#
# Mode (RM_GUARD_MODE, else config/settings.yaml features.rm_guard_mode, else enforce):
#   off      do nothing
#   observe  judge fully, write WOULD-DENY to logs/rm_guard.log, let the call pass
#   enforce  deny with exit code 2 and one line of reason on stderr (settings: `|| exit 2`, onFailure: block)
#
# Work tree: CLAUDE_PROJECT_DIR when set, else git toplevel of the hook's cwd, else this script's repository.
# The directory the command starts in is the "cwd" of the hook payload.
#
# Limits: a guard against mistakes, not a boundary. Only the command string of the Bash tool is read.
# An rm inside a script file that is run (bash x.sh), python's shutil.rmtree, find -delete, rsync --delete,
# a command name that is itself a variable, and other tools are not seen. A name assembled at run time is
# judged only as far as the call shows its value. The boundary is the separation of credentials
# and the server side rules.
# If the checker itself fails, a call that looks like a recursive rm is denied and any other call passes.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETTINGS="${RM_GUARD_SETTINGS:-$SCRIPT_DIR/config/settings.yaml}"
LOG_FILE="${RM_GUARD_LOG:-$SCRIPT_DIR/logs/rm_guard.log}"
PYTHON_BIN="${RM_GUARD_PYTHON:-python3}"

mode="${RM_GUARD_MODE:-}"
if [[ -z "$mode" && -r "$SETTINGS" ]]; then
    mode="$(sed -n 's/^[[:space:]]*rm_guard_mode:[[:space:]]*"\{0,1\}\([a-z]*\).*/\1/p' "$SETTINGS" 2>/dev/null | head -1)"
fi
case "$mode" in
    off) exit 0 ;;
    observe) ;;
    *) mode=enforce ;;
esac

input="$(cat)"

# Cheap pre-filter: the word rm must be somewhere (also after a JSON-escaped \n or \t).
rm_re='(^|[^A-Za-z0-9_.-]|\\[nt])rm($|[^A-Za-z0-9_-])'
[[ "$input" =~ $rm_re ]] || exit 0

read -r -d '' PYCODE <<'PYEOF' || true
import fnmatch
import glob
import json
import os
import re
import sys

# The lexer, the command walk, the variable and cwd state, the reading of a word and the cd of the same call are
# shared with pretooluse_outside_write_guard.sh: lib/worktree_path_lex.py (cmd_458). What is judged stays here:
# the targets of a recursive rm, with the parent directories of a target resolved through symlinks.
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), "..", "lib"))
from worktree_path_lex import (ASSIGN_RE, DECLS, KEYWORDS, SHELLS, State, Unparsable, apply_assign, apply_cd, assign_value,
                               find_root as lib_find_root, is_assign, lit_text, resolve, show, unq_text, value_of)
import worktree_path_lex as lexlib

READERS = {"read", "mapfile", "readarray", "getopts"}
WRAPPERS = {
    "sudo": {"-u", "-g", "-h", "-p", "-C", "-T", "-r", "-t", "-D", "-U"},
    "env": {"-u", "-C", "-S"},
    "command": set(),
    "builtin": set(),
    "nice": {"-n"},
    "nohup": set(),
    "exec": {"-a"},
    "stdbuf": set(),
    "ionice": {"-c", "-n", "-p"},
    "setsid": set(),
    "timeout": {"-s", "-k"},
    "chronic": set(),
}
XARGS_VALUE_OPTS = {"-I", "-L", "-n", "-P", "-s", "-d", "-E", "-a", "-J", "-R", "-S"}
COARSE_RE = re.compile(r"\brm\b[^\n;&|]*(\s-[A-Za-z]*[rR]|\s--r)")



# ---------------------------------------------------------------- target judgement
def inside(p, root):
    return p == root or p.startswith(root + "/")


def real_noleaf(full):
    """realpath of the parent; the last name is kept as is (rm removes a symlink, not its target)."""
    last = full.rsplit("/", 1)[-1]
    if last in ("", ".", ".."):
        return os.path.realpath(full)
    return os.path.join(os.path.realpath(os.path.dirname(full) or "/"), last)


def judge_path(p, shown, root):
    git = root + "/.git"
    if p == root:
        return f'target {shown} is the work tree root itself ({root}) (D002)'
    if not inside(p, root):
        return f'target {shown} resolves to {p}, outside the work tree {root} (D002)'
    if p == git or p.startswith(git + "/"):
        return f'target {shown} is inside the .git of the work tree; a recursive rm of .git is refused'
    return None


def check_target(plain, pat, globby, st, root, shown):
    if plain == "":
        return None
    if not os.path.isabs(plain):
        if st.cwd is None:
            return f'target {shown} is relative and the directory is unknown after a cd that cannot be resolved'
        full = os.path.join(st.cwd, plain)
        fpat = os.path.join(glob.escape(st.cwd), pat)
    else:
        full = plain
        fpat = pat
    if not globby:
        return judge_path(real_noleaf(full), shown, root)
    comps = fpat.split("/")
    fm = next((k for k, x in enumerate(comps) if re.search(r"[*?\[]", x)), len(comps))
    prefix = "/".join(comps[:fm]) or "/"
    prefix_plain = re.sub(r"\[([*?\[])\]", r"\1", prefix)
    pp = os.path.realpath(prefix_plain)
    if not inside(pp, root):
        return f'target {shown} has the directory {pp} outside the work tree {root} (D002)'
    cands = []
    if fm < len(comps):
        comp = comps[fm]
        if comp.startswith("."):
            if fnmatch.fnmatchcase("..", comp):
                cands.append(os.path.realpath(pp + "/.."))
            if fnmatch.fnmatchcase(".", comp):
                cands.append(pp)
    try:
        for k, mt in enumerate(glob.iglob(fpat)):
            if k >= 20000:
                return f'target {shown} matches too many paths to judge'
            cands.append(real_noleaf(mt))
    except Exception:
        return f'target {shown} cannot be expanded to judge'
    for c in cands:
        r = judge_path(c, shown, root)
        if r:
            return r
    return None


# ---------------------------------------------------------------- command analysis
class Ctx:
    def __init__(self, root, coarse):
        self.root = root
        self.coarse = coarse


def rm_check(args, st, ctx, extra):
    recursive = False
    ambiguous = False
    after_dd = False
    targets = []
    for w in args:
        r = resolve(w, st)
        if r is None:
            if not after_dd and all(p[0] in ("var", "unk") and not (p[0] == "var" and p[2]) for p in w):
                ambiguous = True
            targets.append((show(w), None))
            continue
        for plain, pat, g in r:
            if not after_dd and plain == "--":
                after_dd = True
                continue
            if not after_dd and plain.startswith("-") and len(plain) > 1:
                if plain.startswith("--"):
                    if len(plain) >= 3 and "--recursive".startswith(plain):
                        recursive = True
                elif re.search(r"[rR]", plain):
                    recursive = True
                continue
            targets.append((show(w) if plain == "" else (show(w) if len(r) == 1 else plain), (plain, pat, g)))
    if ambiguous:
        recursive = True
    if not recursive:
        return []
    out = []
    for shown, t in targets:
        if t is None:
            out.append(f'recursive rm target {shown} cannot be resolved (unknown variable, command substitution or cd); '
                       f'write a fixed relative path, or assign it at the head of the same call (W=.work/x; rm -rf -- "$W")')
            continue
        r = check_target(t[0], t[1], t[2], st, ctx.root, shown)
        if r:
            out.append("recursive rm: " + r)
    if extra:
        out.append("recursive rm: the targets come from stdin or find -exec and cannot be judged")
    return out


def payload_text(word, st):
    """The text a shell -c / eval will run; unknown pieces become an unresolvable variable."""
    out = []
    unknown = True
    for p in word:
        if p[0] == "lit":
            out.append(p[1])
            unknown = False
        elif p[0] == "var":
            v = st.cwd if (p[1] == "PWD" and st.cwd is not None) else st.vars.get(p[1])
            if v is None or isinstance(v, list):
                out.append("$__RMGUARD_UNK")
            else:
                out.append(v)
                unknown = False
        else:
            out.append("$__RMGUARD_UNK")
    return "".join(out), unknown


def dispatch(words, st, ctx, extra, depth):
    i = 0
    while i < len(words):
        t = lit_text(words[i])
        if t is None:
            return []
        b = os.path.basename(t)
        if b not in WRAPPERS:
            break
        spec = WRAPPERS[b]
        i += 1
        while i < len(words):
            w = lit_text(words[i])
            if w is None:
                break
            if b == "env" and ASSIGN_RE.match(w):
                i += 1
                continue
            if w.startswith("-") and len(w) > 1:
                i += 1
                if w in spec and i < len(words):
                    i += 1
                continue
            break
        if b == "timeout" and i < len(words):
            i += 1
    if i >= len(words):
        return []
    t = lit_text(words[i])
    if t is None:
        return []
    b = os.path.basename(t)
    args = words[i + 1:]
    if b == "rm":
        return rm_check(args, st, ctx, extra)
    if b in SHELLS:
        for k, w in enumerate(args):
            a = lit_text(w)
            if a is not None and a.startswith("-") and not a.startswith("--") and "c" in a:
                if k + 1 < len(args):
                    text, unknown = payload_text(args[k + 1], st)
                    if unknown:
                        return ["unresolvable shell -c payload next to a recursive rm"] if ctx.coarse else []
                    return analyze(text, State(st.cwd, {}), ctx, depth + 1)
                break
        return []
    if b == "eval":
        parts = [payload_text(w, st) for w in args]
        if not parts or all(u for _, u in parts):
            return ["unresolvable eval payload next to a recursive rm"] if ctx.coarse else []
        return analyze(" ".join(t for t, _ in parts), st.copy(), ctx, depth + 1)
    if b == "xargs":
        k = 0
        while k < len(args):
            a = lit_text(args[k])
            if a is None or not a.startswith("-") or a == "-":
                break
            k += 2 if a in XARGS_VALUE_OPTS else 1
        return dispatch(args[k:], st, ctx, True, depth)
    if b == "find":
        out = []
        k = 0
        while k < len(args):
            a = lit_text(args[k])
            if a in ("-exec", "-execdir", "-ok", "-okdir"):
                sub = []
                k += 1
                while k < len(args) and lit_text(args[k]) not in (";", "+"):
                    sub.append(args[k])
                    k += 1
                out += dispatch(sub, st, ctx, True, depth)
            k += 1
        return out
    return []



def run_cmd(words, st, ctx, prev_op, depth):
    out = []
    i = 0
    cond = prev_op == "||"
    while i < len(words):
        t = unq_text(words[i])
        if t in KEYWORDS:
            i += 1
            continue
        break
    words = words[i:]
    if not words:
        return out
    j = 0
    assigns = []
    while j < len(words) and is_assign(words[j]):
        assigns.append(assign_value(words[j], st))
        j += 1
    rest = words[j:]
    if not rest:
        for name, val in assigns:
            apply_assign(name, val, st, cond)
        return out
    c0 = lit_text(rest[0])
    b = os.path.basename(c0) if c0 is not None else None
    if b in ("cd", "pushd"):
        apply_cd(st, rest[1:], cond, os.path.realpath)
        return out
    if b == "popd":
        st.cwd = None
        return out
    if b in DECLS:
        for w in rest[1:]:
            if is_assign(w):
                name, val = assign_value(w, st)
                apply_assign(name, val, st, cond)
        return out
    if b == "unset":
        for w in rest[1:]:
            t = lit_text(w)
            if t and not t.startswith("-"):
                st.vars[t] = None
        return out
    if b in READERS:
        for w in rest[1:]:
            t = lit_text(w)
            if t and not t.startswith("-"):
                st.vars[t] = None
        return out
    if b == "for" and len(rest) > 1:
        t = lit_text(rest[1])
        if t:
            vals = None
            if len(rest) > 3 and lit_text(rest[2]) == "in":
                vals = []
                for w in rest[3:]:
                    r = resolve(w, st)
                    if r is None or any(x[2] for x in r):
                        vals = None
                        break
                    vals += [x[0] for x in r]
                if vals is not None and (not vals or len(vals) > 64):
                    vals = None
            st.vars[t] = vals
        return out
    return out + dispatch(rest, st, ctx, False, depth)





def analyze(text, st, ctx, depth=0):
    # walk_subs: the commands inside $(...), `...`, <(...) and >(...) of every word and of every redirection target are
    # judged like the top level (cmd_458e); a redirection target such as the >(rm -rf x) of  echo a > >(rm -rf x)  is
    # only seen when the lexer returns redirections, so on_redir is given although the rm guard judges no target itself.
    return lexlib.analyze(text, st, lambda words, s, prev_op, d: run_cmd(words, s, ctx, prev_op, d), depth,
                          on_redir=lambda op, word, s: [], walk_subs=True)


def find_root(cwd):
    return lib_find_root(cwd, sys.argv[1], os.path.realpath)


def main():
    raw = sys.stdin.read()
    command = ""
    cwd = os.getcwd()
    try:
        payload = json.loads(raw)
        if payload.get("tool_name") not in (None, "Bash"):
            return 0
        command = (payload.get("tool_input") or {}).get("command") or ""
        cwd = payload.get("cwd") or cwd
    except Exception:
        command = raw
    try:
        if not re.search(r"(^|[^A-Za-z0-9_.-])rm($|[^A-Za-z0-9_-])", command):
            return 0
        root = find_root(cwd)
        ctx = Ctx(root, bool(COARSE_RE.search(command)))
        st = State(os.path.realpath(cwd) if os.path.isdir(cwd) else cwd)
        reasons = analyze(command, st, ctx)
    except Exception as e:
        if COARSE_RE.search(command):
            print(f"rm_guard: could not judge this call ({type(e).__name__}: {e}); a recursive rm that cannot be judged is refused (D002)", file=sys.stderr)
            return 2
        return 0
    if reasons:
        print("rm_guard: " + reasons[0] + (f" (+{len(reasons) - 1} more)" if len(reasons) > 1 else ""), file=sys.stderr)
        return 2
    return 0


sys.exit(main())
PYEOF

TIMEOUT_BIN="$(command -v timeout || true)"
if [[ -n "$TIMEOUT_BIN" ]]; then
    out="$("$TIMEOUT_BIN" 5 "$PYTHON_BIN" -c "$PYCODE" "$SCRIPT_DIR/scripts/pretooluse_rm_guard.sh" <<<"$input" 2>&1)"
else
    out="$("$PYTHON_BIN" -c "$PYCODE" "$SCRIPT_DIR/scripts/pretooluse_rm_guard.sh" <<<"$input" 2>&1)"
fi
rc=$?

case "$rc" in
    0) exit 0 ;;
    2) ;;
    *)
        # The checker itself failed (missing python, time out, crash): closed side for what looks like
        # a recursive rm, open for everything else.
        coarse_re='rm[^|;&]*[[:space:]]-[A-Za-z]*[rR]|rm[^|;&]*[[:space:]]--r'
        if [[ "$input" =~ $coarse_re ]]; then
            out="rm_guard: the checker failed (exit $rc); a call that looks like a recursive rm is refused (D002)"
        else
            exit 0
        fi
        ;;
esac

{
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null &&
        printf '%s %s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$([[ $mode == observe ]] && echo WOULD-DENY || echo DENY)" "${out:0:300}" >>"$LOG_FILE"
} 2>/dev/null || true

if [[ "$mode" == observe ]]; then
    exit 0
fi
printf '%s; put temporary things under .work/ inside the work tree\n' "$out" >&2
exit 2
