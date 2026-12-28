"""Path and lexical analysis shared by the two "outside the work tree" guards (cmd_458, subtask_458c).

  scripts/pretooluse_rm_guard.sh             a recursive rm whose target is outside the work tree (cmd_446)
  scripts/pretooluse_outside_write_guard.sh  a Write / Edit / redirect / tee / non-recursive rm outside it (cmd_458)

Both guards count as ONE guard ("outside_worktree_guard") only while they use this one module for the same
things: the shell lexer (quotes, escapes, $(...), heredocs, redirections), the command walk (pipes, subshells,
loop and if blocks), the variable and cwd state, the reading of a word into a value, the cd of the same call,
the folding of "..", and the work tree root. What each guard judges stays in its own script:
the rm guard judges what a recursive rm would remove (symlink parents ARE resolved there), the outside-write
guard judges where a write lands by the letters of the path (symlinks are NOT resolved there: queue/inbox is
a symlink). The rule that a recursive rm belongs to the rm guard and everything else to the outside-write guard
is in the two scripts.

Nothing here reads or writes a file of the work tree or starts a process except `git rev-parse` in find_root.
Moved here unchanged from the rm guard: the lexer, State, resolve and the assignment helpers (the 446 tests run
against them). Added: lex(redirects=True), analyze(), apply_cd(), fold_path(), find_root(norm=...).
"""
import fnmatch
import glob
import os
import re
import subprocess
import sys


class Unparsable(Exception):
    pass


SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "ash"}
KEYWORDS = {"if", "then", "else", "elif", "while", "until", "do", "!", "{", "}", "time"}
DECLS = {"export", "declare", "typeset", "local", "readonly"}
ASSIGN_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)(\+?)=")
# first words that open or close a group or a block, or re-point descriptors: see heredoc_readers()
BLOCK_WORDS = {"{", "}", "do", "done", "then", "else", "elif", "fi", "if", "while", "until", "for", "case", "esac",
               "select", "coproc", "function", "exec"}
MAX_DEPTH = 8
# the only readers a heredoc may have when a closed ( ) group on its line is looked past: they never run their input
PLAIN_READERS = {"cat", "tee"}
# commands that run the file they are given without being a shell by name
SOURCERS = {"source", "."}
# the names a command can give its own stdin as a file
STDIN_PATHS = {"/dev/stdin", "/dev/fd/0", "/proc/self/fd/0"}
# a text that cannot be lexed: stands for "there is something here that was not read"
UNREADABLE = "'"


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


def runs_shell(words):
    """True when one of the words of a command is a shell or eval."""
    for w in words:
        t = "".join(p[1] for p in w if p[0] == "lit") if all(p[0] == "lit" for p in w) else None
        if t is not None and (os.path.basename(t) in SHELLS or t == "eval"):
            return True
    return False


def procsub_runs_shell(text, depth=0):
    """True when the commands of a >( text ) have a shell or eval among them, also inside a $( ), <( ) or >( ) there:
    each of those has the stdin of the substitution, which is what a heredoc of the line can be written into.
    A text that cannot be read, or one nested deeper than MAX_DEPTH, counts as a shell."""
    if depth > MAX_DEPTH:
        return True
    try:
        items = lex(text, redirects=True)
    except Unparsable:
        return True
    for it in items:
        if it[0] == "cmd":
            if runs_shell(it[1]):
                return True
            words = it[1]
        elif it[0] == "redir":
            words = [it[2]]
        else:
            continue
        if any(procsub_runs_shell(t, depth + 1) for w in words for t in sub_texts(w)):
            return True
    return False


def after_prefix(words):
    """The words from the command name on: assignments, keywords, builtin and command in front are dropped."""
    for k, w in enumerate(words):
        if not (is_assign(w) or lit_text(w) in KEYWORDS or lit_text(w) in ("builtin", "command")):
            return words[k:]
    return []


def sources_stdin(words):
    """True when a command is source or . of its own stdin."""
    rest = after_prefix(words)
    if not rest or lit_text(rest[0]) not in SOURCERS:
        return False
    args = rest[1:]
    if args and lit_text(args[0]) == "--":
        args = args[1:]
    return bool(args) and lit_text(args[0]) in STDIN_PATHS


def code_words(words):
    """The words of a command that are run as shell text: the arguments of eval, the string after -c of a shell.
    Other arguments, such as those of a script or of git commit, are data and are not here."""
    rest = after_prefix(words)
    if rest and lit_text(rest[0]) == "eval":
        return rest[1:]
    for i, w in enumerate(words):
        t = lit_text(w)
        if t is None or os.path.basename(t) not in SHELLS:
            continue
        k = i + 1
        dash_c = False
        while k < len(words):
            a = lit_text(words[k])
            if a == "--":
                k += 1
                break
            if a is None or len(a) < 2 or a[0] not in "-+":
                break
            if not a.startswith("--"):
                dash_c = dash_c or (a[0] == "-" and "c" in a)
                k += 2 if a[-1] in "oO" else 1
            else:
                k += 2 if a in ("--rcfile", "--init-file") else 1
        if dash_c and k < len(words):
            return [words[k]]
    return []


def runs_its_input(words):
    """True when a command may run what it is handed as a file or on stdin: a shell or eval among its words, or
    source / . as its name."""
    rest = after_prefix(words)
    return runs_shell(words) or bool(rest) and lit_text(rest[0]) in SOURCERS


def heredoc_bodies(text, depth=0):
    """Every heredoc body written inside the text of a substitution, also inside a $( ), <( ) or >( ) there. What cannot be read, or is
    nested deeper than MAX_DEPTH, comes back as UNREADABLE."""
    if depth > MAX_DEPTH:
        return [UNREADABLE]
    bodies = []
    try:
        items = lex(text, redirects=True, bodies=bodies)
    except Unparsable:
        return [UNREADABLE]
    for it in items:
        if it[0] == "cmd":
            words = it[1]
        elif it[0] == "redir":
            words = [it[2]]
        else:
            continue
        for w in words:
            for t in sub_texts(w):
                bodies += heredoc_bodies(t, depth + 1)
    return bodies


def heredoc_readers(items, start, owner, closed_groups=False):
    """The commands a heredoc can reach: items[owner], the one it is written on, and the ones a | leads to from there.
    items[start:] is the line that opens it. None when this cannot be told (a group or a block on the line, exec, a |
    that ends the line, no command, a command name that is not plain text): the caller then looks at the whole line.
    closed_groups=True looks past a ( ) group of the line only when nothing on the line can take the body but the
    readers: the group opens and closes on that line without holding the heredoc or a shell, no f() is defined anywhere
    before, the line has no &, every reader is in PLAIN_READERS and nothing runs after the readers on that line."""
    level = 0
    grouped = False
    aside = False  # a shell inside a group, or a command sent to the background: it may read what a reader writes
    for it in items[start:]:
        if it[0] == "op" and it[1] in ("(", ")"):
            if not closed_groups:
                return None
            grouped = True
            level += 1 if it[1] == "(" else -1
            if level < 0:
                return None
        if it == ("op", "&") or (level and it[0] == "cmd" and runs_shell(it[1])):
            aside = True
        if it[0] == "cmd":
            for w in it[1]:
                t = unq_text(w)
                if t in BLOCK_WORDS:
                    return None
                if t not in ("!", "time"):
                    break
    if level or (grouped and (aside or any(a == ("op", "(") and b == ("op", ")") for a, b in zip(items, items[1:])))):
        return None
    readers = []
    k = owner
    while k < len(items) and items[k][0] == "cmd":
        words = items[k][1]
        name = next((w for w in words if not is_assign(w)), None)
        if name is None or lit_text(name) is None or (grouped and lit_text(name) not in PLAIN_READERS):
            return None
        readers.append(words)
        k += 1
        while k < len(items) and items[k][0] in ("redir", "nested"):
            k += 1
        if k >= len(items) or items[k] != ("op", "|"):
            if grouped and any(x not in (("op", ";"), ("op", "\n")) for x in items[k:]):
                return None
            return readers
        k += 1
    return None


def lex(s, redirects=False, heredoc_owner_only=False, heredoc_closed_groups=False, bodies=None):
    """Return items: ('cmd', [word...]) | ('op', str) | ('nested', str). A word is a list of pieces:
    ('lit', text, quoted) | ('var', name, quoted) | ('sub', text) | ('unk',).
    redirects=True (the outside-write guard) also returns ('redir', op, word) right after the command it belongs to
    (the target word of > >> >| &> &>> >& <& < <> <<<; the rm guard leaves it False and the word is dropped), and drops
    a bare (( ... )) arithmetic command.
    A heredoc body becomes ('nested', body) when it is shell text. By default that is when any command on the line that
    opens it is a shell or eval. heredoc_owner_only=True (the ashigaru rm guard) asks only the command that reads the
    heredoc and the ones it is piped into, and falls back to the default when heredoc_readers() cannot tell them or the
    line writes into a >(...). A shell inside a >(...) of the line makes the body shell text in every form: that is
    ('nested', body, 'procsub'), added after whatever the body gave already. The same item follows a command that runs
    its input (runs_its_input) for every heredoc body inside a <( ) of that command, and for every heredoc body inside a
    substitution of a word it runs as shell text (code_words). It also follows a body whose reader sources its stdin.
    bodies, when given, collects every heredoc body of s (heredoc_bodies).
    heredoc_closed_groups=True (the total cap only) is handed to heredoc_readers as closed_groups."""
    items = []
    words = []
    redirs = []
    pieces = None
    skip_next = None
    hd_next = None
    pending = []
    line_start = 0
    line_procs = []  # the texts of the >( ) of the line
    cmd_feeds = []  # the texts of the <( ) of the command being read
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
            pending.append((delim, strip, quoted, line_start, len(items)))  # len(items): where its command will be
            return
        if skip_next is not None:
            op = skip_next
            skip_next = None
            if redirects:
                redirs.append(("redir", op, w))
            return
        words.append(w)

    def end_cmd():
        nonlocal words
        flush_word()
        feeds = list(cmd_feeds) if cmd_feeds and runs_its_input(words) else []
        feeds += [t for w in code_words(words) for t in sub_texts(w) if t not in feeds]
        if words:
            items.append(("cmd", words))
        words = []
        if redirs:
            items.extend(redirs)
            redirs.clear()
        for t in feeds:
            items.extend(("nested", body, "procsub") for body in heredoc_bodies(t))
        cmd_feeds.clear()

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
            for delim, strip, quoted, lcs, owner in pending:
                body_lines = []
                while i < n:
                    eol = s.find("\n", i)
                    line = s[i:] if eol < 0 else s[i:eol]
                    i = n if eol < 0 else eol + 1
                    if (line.lstrip("\t") if strip else line) == delim:
                        break
                    body_lines.append(line)
                body = "\n".join(body_lines)
                if bodies is not None:
                    bodies.append(body)
                readers = None
                if heredoc_owner_only and not line_procs:
                    readers = heredoc_readers(items, lcs, owner, heredoc_closed_groups)
                if readers is None:
                    readers = [it[1] for it in items[lcs:] if it[0] == "cmd"]
                if any(runs_shell(words) for words in readers):
                    items.append(("nested", body))
                else:
                    if not quoted:
                        for sub in find_subs(body):
                            items.append(("nested", sub))
                    if any(procsub_runs_shell(t) for t in line_procs) or any(sources_stdin(w) for w in readers):
                        items.append(("nested", body, "procsub"))  # one more reading: see analyze()
            pending = []
            line_start = len(items)
            line_procs = []
            continue
        if c == ";":
            end_cmd()
            items.append(("op", ";"))
            i += 1
            continue
        if c == "&" and i + 1 < n and s[i + 1] == ">":
            flush_word()
            i += 2
            op = "&>"
            if i < n and s[i] == ">":
                i += 1
                op = "&>>"
            skip_next = op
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
        if redirects and c == "(" and s.startswith("((", i) and pieces is None and not words:
            i = match_close(s, i, "(", ")") + 1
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
                (line_procs if c == ">" else cmd_feeds).append(s[i + 2:j])
                addpiece(("sub", s[i + 2:j]), False)
                i = j + 1
                continue
            if s.startswith("<<<", i):
                skip_next = "<<<"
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
            op_start = i
            i += 1
            if i < n and s[i] in "&>|<" and not (c == "<" and s[i] == "<"):
                i += 1
            skip_next = s[op_start:i]
            continue
        addlit(c, False)
        i += 1
    end_cmd()
    if pending:
        raise Unparsable("heredoc without newline")
    return items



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



# ---------------------------------------------------------------- assignments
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



# ---------------------------------------------------------------- paths and the work tree
def fold_path(text, cwd):
    """Absolute path of text by its letters (".." folded, symlinks NOT followed), or None when it cannot be known."""
    if text == "":
        return None
    if text == "~" or text.startswith("~/"):
        text = os.path.expanduser(text)
    elif text.startswith("~"):
        return None  # ~user: not read
    if not os.path.isabs(text):
        if cwd is None:
            return None
        text = os.path.join(cwd, text)
    return re.sub(r"^/{2,}", "/", os.path.normpath(text))


def find_root(cwd, script_path, norm=os.path.realpath):
    """Work tree root: CLAUDE_PROJECT_DIR when set, else the git toplevel of cwd, else the repository of script_path.
    norm is os.path.realpath for the rm guard and a letters-only fold for the outside-write guard."""
    p = os.environ.get("CLAUDE_PROJECT_DIR")
    if p and os.path.isdir(p):
        return norm(os.path.abspath(p))
    try:
        r = subprocess.run(["git", "-C", cwd, "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=2)
        if r.returncode == 0 and r.stdout.strip():
            return norm(r.stdout.strip())
    except Exception:
        pass
    return norm(os.path.join(os.path.dirname(os.path.abspath(script_path)), ".."))


def apply_cd(st, args, cond, norm, home=None):
    """The cd of the same call. args = the words after cd. norm = realpath (rm guard) or a letters-only fold.
    A bare cd goes to home when home is given, else the directory becomes unknown."""
    args = [w for w in args if not (lit_text(w) or "").startswith("-") or lit_text(w) == "-"]
    new = None
    if not args and home is not None:
        new = norm(home)
    elif len(args) == 1:
        v = value_of(args[0], st)
        if v is not None and v != "-":
            if os.path.isabs(v):
                new = norm(v)
            elif st.cwd is not None:
                new = norm(os.path.join(st.cwd, v))
    if cond and new != st.cwd:
        new = None
    st.cwd = new


# ---------------------------------------------------------------- the command walk
def sub_texts(word):
    """The texts of the substitutions in a word: $(...), `...`, <(...) and >(...) (lex gives all four as a 'sub' piece)."""
    return [p[1] for p in word if p[0] == "sub"]


def analyze(text, st, run_cmd, depth=0, on_redir=None, follow_nested=True, walk_subs=False, heredoc_owner_only=False,
            heredoc_closed_groups=False):
    """Walk a command string: operators, ( ) groups, pipes (a pipeline stage cannot change the cwd or the variables
    of the caller), do/then/case blocks (what they set is unknown afterwards) and, when follow_nested, heredoc
    bodies that a shell runs. run_cmd(words, st, prev_op, depth) judges one simple command and returns a list
    of reasons; on_redir(op, word, st) judges one redirection target (only when on_redir is given, lex returns them).
    walk_subs=True (the outside-write guard) also walks the commands inside $(...), `...`, <(...) and >(...) of every
    word and redirection target, on a copy of the state (a substitution runs in a subshell), with the same run_cmd and
    on_redir; the rm guard leaves it False because its run_cmd already walks the substitutions of its words itself.
    heredoc_owner_only and heredoc_closed_groups are handed to every lex, also of nested texts (see lex).
    A body read only for a >(...) may be plain text that cannot be read as shell. It must not take away what the rest
    of the call showed: the rest is walked, and Unparsable is raised at the end only when there is no reason and the
    caller is not the total cap (heredoc_closed_groups), which passes a call that raises.
    The variable named in depth: more than MAX_DEPTH levels of nesting raise Unparsable."""
    if depth > MAX_DEPTH:
        raise Unparsable("depth")
    items = lex(text, redirects=on_redir is not None, heredoc_owner_only=heredoc_owner_only,
                heredoc_closed_groups=heredoc_closed_groups)
    out = []

    def walk(word, base):
        res = []
        if walk_subs:
            for sub in sub_texts(word):
                res += analyze(sub, base.copy(), run_cmd, depth + 1, on_redir, follow_nested, walk_subs,
                               heredoc_owner_only, heredoc_closed_groups)
        return res

    stack = []
    blocks = []
    unread = None  # a >( ) body that could not be read
    prev_op = None
    last_st = st
    for k, it in enumerate(items):
        if it[0] == "op":
            op = it[1]
            if op == "(":
                stack.append(st.copy())
            elif op == ")":
                if stack:
                    st.restore(stack.pop())
            prev_op = op
            last_st = st
            continue
        if it[0] == "nested":
            if follow_nested:
                try:
                    out += analyze(it[1], st.copy(), run_cmd, depth + 1, on_redir, follow_nested, walk_subs,
                                   heredoc_owner_only, heredoc_closed_groups)
                except Unparsable as e:
                    if len(it) < 3:
                        raise
                    unread = e
            continue
        if it[0] == "redir":
            out += walk(it[2], last_st)
            out += on_redir(it[1], it[2], last_st) or []
            continue
        nxt = items[k + 1][1] if k + 1 < len(items) and items[k + 1][0] == "op" else None
        piped = prev_op in ("|", "&") or nxt in ("|", "&")
        local = st.copy() if piped else st
        last_st = local
        for w in it[1]:
            out += walk(w, local)
        first = unq_text(it[1][0])
        if first in ("do", "then") or (first == "case" and len(it[1]) > 1):
            blocks.append(st.copy())
        out += run_cmd(it[1], local, prev_op, depth)
        if first in ("done", "fi", "esac") and blocks:
            # what a loop body, an if branch or a case arm set may not have run: judge it as unknown afterwards
            before = blocks.pop()
            for name in set(st.vars) | set(before.vars):
                if st.vars.get(name) != before.vars.get(name):
                    st.vars[name] = None
            if st.cwd != before.cwd:
                st.cwd = None
        prev_op = None
    if unread is not None and not out and not heredoc_closed_groups:
        raise unread
    return out
