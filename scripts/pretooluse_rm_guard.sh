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
import subprocess
import sys


class Unparsable(Exception):
    pass


SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "ash"}
KEYWORDS = {"if", "then", "else", "elif", "while", "until", "do", "!", "{", "}", "time"}
DECLS = {"export", "declare", "typeset", "local", "readonly"}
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
ASSIGN_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)(\+?)=")
COARSE_RE = re.compile(r"\brm\b[^\n;&|]*(\s-[A-Za-z]*[rR]|\s--r)")
MAX_DEPTH = 8


# ---------------------------------------------------------------- lexer
def match_close(s, i, o, c):
    """s[i] is the opening char o; return the index of its matching c (quotes aware)."""
    n = len(s)
    depth = 0
    j = i
    while j < n:
        ch = s[j]
        if ch == "\\":
            j += 2
            continue
        if ch == "'":
            k = s.find("'", j + 1)
            if k < 0:
                raise Unparsable("quote")
            j = k + 1
            continue
        if ch == '"':
            j += 1
            while j < n and s[j] != '"':
                if s[j] == "\\":
                    j += 2
                    continue
                if s.startswith("$(", j):
                    j = match_close(s, j + 1, "(", ")") + 1
                    continue
                j += 1
            if j >= n:
                raise Unparsable("quote")
            j += 1
            continue
        if ch == o:
            depth += 1
        elif ch == c:
            depth -= 1
            if depth == 0:
                return j
        j += 1
    raise Unparsable("unbalanced")


def parse_dollar(s, i):
    """s[i] == '$'. Return (piece or None, new index). None piece = a literal '$'."""
    n = len(s)
    if s.startswith("$((", i):
        j = match_close(s, i + 1, "(", ")")
        return ("unk",), j + 1
    if s.startswith("$(", i):
        j = match_close(s, i + 1, "(", ")")
        return ("sub", s[i + 2:j]), j + 1
    if s.startswith("${", i):
        j = match_close(s, i + 1, "{", "}")
        inner = s[i + 2:j]
        m = re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*)(:\?.*)?", inner, re.S)
        if m:
            return ("var", m.group(1)), j + 1
        return ("unk",), j + 1
    if s.startswith("$'", i):
        j = i + 2
        while j < n and s[j] != "'":
            j += 2 if s[j] == "\\" else 1
        if j >= n:
            raise Unparsable("quote")
        return ("unk",), j + 1
    m = re.compile(r"[A-Za-z_][A-Za-z0-9_]*").match(s, i + 1)
    if m:
        return ("var", m.group(0)), m.end()
    if i + 1 < n and (s[i + 1].isdigit() or s[i + 1] in "@*#?$!-"):
        return ("unk",), i + 2
    return None, i + 1


def parse_backtick(s, i):
    j = i + 1
    n = len(s)
    while j < n and s[j] != "`":
        j += 2 if s[j] == "\\" else 1
    if j >= n:
        raise Unparsable("backtick")
    return ("sub", s[i + 1:j].replace("\\`", "`")), j + 1


def find_subs(body):
    """Command substitutions inside a heredoc body whose delimiter was not quoted."""
    out = []
    i = 0
    n = len(body)
    while i < n:
        ch = body[i]
        if ch == "\\":
            i += 2
            continue
        if ch == "$" and body.startswith("$(", i) and not body.startswith("$((", i):
            j = match_close(body, i + 1, "(", ")")
            out.append(body[i + 2:j])
            i = j + 1
            continue
        if ch == "`":
            p, i = parse_backtick(body, i)
            out.append(p[1])
            continue
        i += 1
    return out


def lex(s):
    """Return items: ('cmd', [word...]) | ('op', str) | ('nested', str). A word is a list of pieces:
    ('lit', text, quoted) | ('var', name, quoted) | ('sub', text) | ('unk',)."""
    items = []
    words = []
    pieces = None
    skip_next = False
    hd_next = None
    pending = []
    line_start = 0
    i = 0
    n = len(s)

    def addlit(text, quoted):
        nonlocal pieces
        if pieces is None:
            pieces = []
        if pieces and pieces[-1][0] == "lit" and pieces[-1][2] == quoted:
            pieces[-1] = ("lit", pieces[-1][1] + text, quoted)
        else:
            pieces.append(("lit", text, quoted))

    def addpiece(p, quoted=False):
        nonlocal pieces
        if pieces is None:
            pieces = []
        if p[0] == "var":
            p = ("var", p[1], quoted)
        pieces.append(p)

    def flush_word():
        nonlocal pieces, skip_next, hd_next
        if pieces is None:
            return
        w = pieces
        pieces = None
        if hd_next is not None:
            strip = hd_next
            hd_next = None
            quoted = any(p[0] == "lit" and p[2] for p in w)
            delim = "".join(p[1] for p in w if p[0] == "lit")
            pending.append((delim, strip, quoted, line_start))
            return
        if skip_next:
            skip_next = False
            return
        words.append(w)

    def end_cmd():
        nonlocal words
        flush_word()
        if words:
            items.append(("cmd", words))
        words = []

    while i < n:
        c = s[i]
        if c == "\\":
            if i + 1 < n and s[i + 1] == "\n":
                i += 2
                continue
            if i + 1 < n:
                addlit(s[i + 1], True)
                i += 2
            else:
                addlit("\\", True)
                i += 1
            continue
        if c == "'":
            j = s.find("'", i + 1)
            if j < 0:
                raise Unparsable("quote")
            addlit(s[i + 1:j], True)
            i = j + 1
            continue
        if c == '"':
            addlit("", True)
            i += 1
            buf = []
            while True:
                if i >= n:
                    raise Unparsable("quote")
                ch = s[i]
                if ch == '"':
                    i += 1
                    break
                if ch == "\\" and i + 1 < n and s[i + 1] in '$`"\\\n':
                    if s[i + 1] != "\n":
                        buf.append(s[i + 1])
                    i += 2
                    continue
                if ch == "$":
                    p, ni = parse_dollar(s, i)
                    if p is None:
                        buf.append("$")
                        i += 1
                        continue
                    if buf:
                        addlit("".join(buf), True)
                        buf = []
                    addpiece(p, True)
                    i = ni
                    continue
                if ch == "`":
                    p, ni = parse_backtick(s, i)
                    if buf:
                        addlit("".join(buf), True)
                        buf = []
                    addpiece(p, True)
                    i = ni
                    continue
                buf.append(ch)
                i += 1
            if buf:
                addlit("".join(buf), True)
            continue
        if c == "$":
            p, ni = parse_dollar(s, i)
            if p is None:
                addlit("$", False)
                i += 1
            else:
                addpiece(p, False)
                i = ni
            continue
        if c == "`":
            p, i = parse_backtick(s, i)
            addpiece(p, False)
            continue
        if c == "#" and pieces is None:
            j = s.find("\n", i)
            i = n if j < 0 else j
            continue
        if c in " \t":
            flush_word()
            i += 1
            continue
        if c == "\n":
            end_cmd()
            items.append(("op", "\n"))
            i += 1
            for delim, strip, quoted, lcs in pending:
                body_lines = []
                while i < n:
                    eol = s.find("\n", i)
                    line = s[i:] if eol < 0 else s[i:eol]
                    i = n if eol < 0 else eol + 1
                    if (line.lstrip("\t") if strip else line) == delim:
                        break
                    body_lines.append(line)
                body = "\n".join(body_lines)
                shell_sink = False
                for it in items[lcs:]:
                    if it[0] != "cmd":
                        continue
                    for w in it[1]:
                        t = "".join(p[1] for p in w if p[0] == "lit") if all(p[0] == "lit" for p in w) else None
                        if t is not None and (os.path.basename(t) in SHELLS or t == "eval"):
                            shell_sink = True
                if shell_sink:
                    items.append(("nested", body))
                elif not quoted:
                    for sub in find_subs(body):
                        items.append(("nested", sub))
            pending = []
            line_start = len(items)
            continue
        if c == ";":
            end_cmd()
            items.append(("op", ";"))
            i += 1
            continue
        if c == "&" and i + 1 < n and s[i + 1] == ">":
            flush_word()
            i += 2
            if i < n and s[i] == ">":
                i += 1
            skip_next = True
            continue
        if c == "&":
            end_cmd()
            if i + 1 < n and s[i + 1] == "&":
                items.append(("op", "&&"))
                i += 2
            else:
                items.append(("op", "&"))
                i += 1
            continue
        if c == "|":
            end_cmd()
            if i + 1 < n and s[i + 1] == "|":
                items.append(("op", "||"))
                i += 2
            elif i + 1 < n and s[i + 1] == "&":
                items.append(("op", "|"))
                i += 2
            else:
                items.append(("op", "|"))
                i += 1
            continue
        if c in "()":
            end_cmd()
            items.append(("op", c))
            i += 1
            continue
        if c in "<>":
            if pieces is not None and all(p[0] == "lit" and not p[2] and p[1].isdigit() for p in pieces):
                pieces = None
            elif pieces is not None:
                flush_word()
            if i + 1 < n and s[i + 1] == "(":
                j = match_close(s, i + 1, "(", ")")
                addpiece(("sub", s[i + 2:j]), False)
                i = j + 1
                continue
            if s.startswith("<<<", i):
                skip_next = True
                i += 3
                continue
            if s.startswith("<<", i):
                i += 2
                strip = False
                if i < n and s[i] == "-":
                    strip = True
                    i += 1
                hd_next = strip
                continue
            i += 1
            if i < n and s[i] in "&>|<" and not (c == "<" and s[i] == "<"):
                i += 1
            skip_next = True
            continue
        addlit(c, False)
        i += 1
    end_cmd()
    if pending:
        raise Unparsable("heredoc without newline")
    return items


# ---------------------------------------------------------------- state and resolution
class State:
    def __init__(self, cwd, variables=None):
        self.cwd = cwd
        self.vars = dict(variables or {})

    def copy(self):
        return State(self.cwd, self.vars)

    def restore(self, other):
        self.cwd = other.cwd
        self.vars = dict(other.vars)


def lit_text(word):
    if all(p[0] == "lit" for p in word):
        return "".join(p[1] for p in word)
    return None


def unq_text(word):
    if len(word) == 1 and word[0][0] == "lit" and not word[0][2]:
        return word[0][1]
    return None


def show(word):
    out = []
    for p in word:
        if p[0] == "lit":
            out.append(p[1])
        elif p[0] == "var":
            out.append("$" + p[1])
        elif p[0] == "sub":
            out.append("$(...)")
        else:
            out.append("$?")
    t = "".join(out)
    return t if len(t) <= 60 else t[:57] + "..."


def brace_expand(s, limit=64):
    m = None
    depth = 0
    start = -1
    for idx, ch in enumerate(s):
        if ch == "{":
            if depth == 0:
                start = idx
            depth += 1
        elif ch == "}" and depth > 0:
            depth -= 1
            if depth == 0:
                inner = s[start + 1:idx]
                parts = []
                d = 0
                cur = ""
                for x in inner:
                    if x == "{":
                        d += 1
                    elif x == "}":
                        d -= 1
                    if x == "," and d == 0:
                        parts.append(cur)
                        cur = ""
                    else:
                        cur += x
                parts.append(cur)
                if len(parts) > 1:
                    m = (start, idx, parts)
                    break
                rng = re.fullmatch(r"(-?\d+)\.\.(-?\d+)", inner)
                if rng:
                    a, b = int(rng.group(1)), int(rng.group(2))
                    if abs(b - a) + 1 > limit:
                        raise Unparsable("brace range")
                    step = 1 if b >= a else -1
                    m = (start, idx, [str(x) for x in range(a, b + step, step)])
                    break
    if m is None:
        return [s]
    start, idx, parts = m
    out = []
    for p in parts:
        for tail in brace_expand(s[idx + 1:], limit):
            for head in brace_expand(p, limit):
                out.append(s[:start] + head + tail)
                if len(out) > limit:
                    raise Unparsable("brace size")
    return out


def resolve(word, st):
    """Return a list of (plain, pattern, globby) candidates, or None when it cannot be resolved."""
    pieces = list(word)
    if pieces and pieces[0][0] == "lit" and not pieces[0][2] and pieces[0][1].startswith("~"):
        m = re.match(r"~[^/]*", pieces[0][1])
        exp = os.path.expanduser(m.group(0))
        if exp.startswith("~"):
            return None
        pieces[0:1] = [("lit", exp, True), ("lit", pieces[0][1][m.end():], False)]
    alts = [("", "")]
    globby = False
    brace = False
    for p in pieces:
        k = p[0]
        if k == "lit":
            text, q = p[1], p[2]
            e = glob.escape(text) if q else text
            alts = [(x + text, y + e) for x, y in alts]
            if not q:
                if re.search(r"[*?\[]", text):
                    globby = True
                if "{" in text:
                    brace = True
        elif k == "var":
            name, q = p[1], p[2]
            if name == "PWD" and st.cwd is not None:
                val = st.cwd
            else:
                val = st.vars.get(name)
            if val is None:
                return None
            vals = val if isinstance(val, list) else [val]
            for v in vals:
                if not q and (re.search(r"\s", v) or re.search(r"[*?\[]", v)):
                    return None
            alts = [(x + v, y + glob.escape(v)) for x, y in alts for v in vals]
            if len(alts) > 64:
                return None
        else:
            return None
    if brace:
        out = []
        try:
            for plain, pat in alts:
                a = brace_expand(plain)
                b = brace_expand(pat)
                if len(a) != len(b):
                    return None
                out += [(x, y, globby) for x, y in zip(a, b)]
        except Unparsable:
            return None
        return out if len(out) <= 64 else None
    return [(x, y, globby) for x, y in alts]


def value_of(word, st):
    r = resolve(word, st)
    if r is None or len(r) != 1:
        return None
    return r[0][0]


def value_or_list(r):
    vals = [x[0] for x in r]
    return vals[0] if len(vals) == 1 else vals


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


def apply_assign(name, value, st, conditional):
    if conditional:
        st.vars[name] = value if (name in st.vars and st.vars[name] == value) else None
    else:
        st.vars[name] = value


def assign_value(word, st):
    first = word[0]
    m = ASSIGN_RE.match(first[1])
    rest = first[1][m.end():]
    w = ([("lit", rest, False)] if rest else []) + list(word[1:])
    if m.group(2):
        return m.group(1), None
    if not w:
        return m.group(1), ""
    r = resolve(w, st)
    if r is None:
        return m.group(1), None
    return m.group(1), value_or_list(r)


def is_assign(word):
    return word and word[0][0] == "lit" and not word[0][2] and ASSIGN_RE.match(word[0][1]) is not None


def run_cmd(words, st, ctx, prev_op, depth):
    out = []
    for w in words:
        for p in w:
            if p[0] == "sub":
                out += analyze(p[1], st.copy(), ctx, depth + 1)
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
        args = [w for w in rest[1:] if not (lit_text(w) or "").startswith("-") or lit_text(w) == "-"]
        new = None
        if len(args) == 1:
            v = value_of(args[0], st)
            if v is not None and v != "-":
                if os.path.isabs(v):
                    new = os.path.realpath(v)
                elif st.cwd is not None:
                    new = os.path.realpath(os.path.join(st.cwd, v))
        if cond and new != st.cwd:
            new = None
        st.cwd = new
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
    if depth > MAX_DEPTH:
        raise Unparsable("depth")
    items = lex(text)
    out = []
    stack = []
    blocks = []
    prev_op = None
    for k, it in enumerate(items):
        if it[0] == "op":
            op = it[1]
            if op == "(":
                stack.append(st.copy())
            elif op == ")":
                if stack:
                    st.restore(stack.pop())
            prev_op = op
            continue
        if it[0] == "nested":
            out += analyze(it[1], st.copy(), ctx, depth + 1)
            continue
        nxt = items[k + 1][1] if k + 1 < len(items) and items[k + 1][0] == "op" else None
        piped = prev_op in ("|", "&") or nxt in ("|", "&")
        local = st.copy() if piped else st
        first = unq_text(it[1][0])
        if first in ("do", "then") or (first == "case" and len(it[1]) > 1):
            blocks.append(st.copy())
        out += run_cmd(it[1], local, ctx, prev_op, depth)
        if first in ("done", "fi", "esac") and blocks:
            # what a loop body, an if branch or a case arm set may not have run: judge it as unknown afterwards
            before = blocks.pop()
            for name in set(st.vars) | set(before.vars):
                if st.vars.get(name) != before.vars.get(name):
                    st.vars[name] = None
            if st.cwd != before.cwd:
                st.cwd = None
        prev_op = None
    return out


def find_root(cwd):
    p = os.environ.get("CLAUDE_PROJECT_DIR")
    if p and os.path.isdir(p):
        return os.path.realpath(p)
    try:
        r = subprocess.run(["git", "-C", cwd, "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=2)
        if r.returncode == 0 and r.stdout.strip():
            return os.path.realpath(r.stdout.strip())
    except Exception:
        pass
    return os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), ".."))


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
