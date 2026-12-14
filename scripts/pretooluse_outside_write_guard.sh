#!/usr/bin/env bash
# PreToolUse hook (Write|Edit|MultiEdit|NotebookEdit|Bash): stop a file from being created or changed
# outside this repository's work tree (cmd_458).
#
# Checked (stage 1):
#   - Write / Edit / MultiEdit: tool_input.file_path; NotebookEdit: tool_input.notebook_path
#     (a relative path is read from the payload's cwd).
#   - Bash, only the forms that can be read for certain:
#       > file, >> file, >| file, &> file, &>> file, >&file, N> file (not 2>&1, >&2, >&-, <, <<, <<<)
#       tee [-a] file..., a non-recursive rm (the operands)
#     A cd that appears earlier in the same call (and the end of a ( ... ) group) is followed. A variable that was
#     assigned a fixed path earlier in the same call is read by its value.
#   - Stage 2 (features.outside_write_guard_stage2: on, default off; judge by the log first):
#       cp / mv / install / ln (the destination, or -t DIR), install -d DIR, touch / mkdir (every operand), dd of=file
#   A recursive rm is not judged here: pretooluse_rm_guard.sh is in charge of it.
#
# Paths are judged by their text: made absolute from the cwd (and the cd of the same call) and with ".." folded.
# A symlink is NEVER resolved (queue/inbox is a symlink into ~/.local/share/multi-agent-shogun/inbox: resolving it would
# stop every inbox write). So a path that goes out through a symlink inside the work tree is not seen. That is a limit.
#
# Passed (never stopped):
#   - a path inside an allowed place (default list; replace it with features.outside_write_guard_allow in config/settings.yaml;
#     {root} {uid} {slug} and ~ are expanded, * matches any characters):
#       {root}                           the work tree (CLAUDE_PROJECT_DIR, else the git toplevel of the cwd; .work/ is in it)
#       ~/.local/share/multi-agent-shogun   the real place of queue/inbox
#       ~/worktrees                      the product worktrees (a sibling such as ~/worktreesX is not passed)
#       ~/.claude/projects/{slug}/memory this repository's Claude memory directory
#       /tmp/claude-{uid}                the scratchpad of this user (another uid is not passed)
#   - /dev/null /dev/stdout /dev/stderr /dev/stdin /dev/tty /dev/fd/* and the like.
#   - a form that cannot be read: a target with $(...), `...`, a variable that was not assigned in the call, a glob or a
#     brace list, a relative target after a cd that cannot be read, a quote that does not close, process substitution,
#     heredoc bodies, comparisons ([[ a > b ]], (( a > b ))), a command not listed above.
#     (Wrongly stopping a call is worse than missing one.) In observe mode such a target is written to the log as
#     WOULD-DENY (unreadable), so that the unreadable forms can be counted before enforce; in enforce it passes quietly.
#
# Mode (OUTSIDE_WRITE_GUARD_MODE, else config/settings.yaml features.outside_write_guard_mode, else off):
#   off      do nothing (exit 0 at once, python is not started)
#   observe  judge fully, write WOULD-DENY to logs/outside_write_guard.log, let the call pass
#   enforce  deny with exit code 2 and one line of reason on stderr
# Anything else (unknown value, empty, no key, no settings file) is off.
#
# If the checker itself fails (python missing, time out, payload that is not JSON) the call passes in every mode
# (fail-open) and FAIL-OPEN is written to the log. Register it in settings.json WITHOUT `|| exit 2` and WITHOUT
# onFailure: block, with a short timeout: only the guard's own exit 2 may deny.
#
# Limits: a guard against mistakes, not a boundary. A file written by a script that is run (bash x.sh), python's
# open(), sed -i, curl -o, git, rsync, a command name that is a variable and other tools are not seen.
# The boundary is the separation of credentials and the server side rules.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETTINGS="${OUTSIDE_WRITE_GUARD_SETTINGS:-$SCRIPT_DIR/config/settings.yaml}"
LOG_FILE="${OUTSIDE_WRITE_GUARD_LOG:-$SCRIPT_DIR/logs/outside_write_guard.log}"
PYTHON_BIN="${OUTSIDE_WRITE_GUARD_PYTHON:-python3}"

read_flag() { # read_flag <key>: the lower-case word after "key:" in the settings file (empty if none)
    [[ -r "$SETTINGS" ]] || return 0
    sed -n "s/^[[:space:]]*$1:[[:space:]]*\"\{0,1\}\([a-z]*\).*/\1/p" "$SETTINGS" 2>/dev/null | head -1
}

mode="${OUTSIDE_WRITE_GUARD_MODE:-}"
[[ -z "$mode" ]] && mode="$(read_flag outside_write_guard_mode)"
case "$mode" in
    observe | enforce) ;;
    *) exit 0 ;; # off, empty, unknown
esac

input="$(cat)"

# Cheap pre-filter: the tools that can write, and for Bash a word or sign that can write.
tool_re='"tool_name"[[:space:]]*:[[:space:]]*"([^"]*)"'
tool=""
[[ "$input" =~ $tool_re ]] && tool="${BASH_REMATCH[1]}"
case "$tool" in
    Write | Edit | MultiEdit | NotebookEdit) ;;
    Bash | "")
        write_re='>|\\u003e|(^|[^A-Za-z0-9_.-]|\\[nt])(tee|rm|cp|mv|install|ln|touch|mkdir|dd)($|[^A-Za-z0-9_-])'
        [[ "$input" =~ $write_re ]] || exit 0
        ;;
    *) exit 0 ;;
esac

stage2="${OUTSIDE_WRITE_GUARD_STAGE2:-}"
[[ -z "$stage2" ]] && stage2="$(read_flag outside_write_guard_stage2)"
[[ "$stage2" == on ]] || stage2=off

read -r -d '' PYCODE <<'PYEOF' || true
import fnmatch
import json
import os
import re
import subprocess
import sys


class Unreadable(Exception):
    pass


DEV_OK = {"/dev/null", "/dev/stdout", "/dev/stderr", "/dev/stdin", "/dev/tty", "/dev/zero", "/dev/full",
          "/dev/random", "/dev/urandom"}
DEV_PREFIX = ("/dev/fd/", "/proc/self/fd/")
DEFAULT_ALLOW = ["{root}", "~/.local/share/multi-agent-shogun", "~/worktrees", "~/.claude/projects/{slug}/memory",
                 "/tmp/claude-{uid}"]
WRAPPERS = {"env", "command", "builtin", "nohup", "exec", "time", "sudo", "nice", "stdbuf", "setsid"}
DECLS = {"export", "declare", "typeset", "local", "readonly"}
WRITE_OPS = {">", ">>", ">|", "&>", "&>>"}
SKIP_OPS = {"<", "<<", "<<-", "<<<", "<&", "<>"}
OP_CHARS = ";&|<>"
ASSIGN_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)=(.*)$", re.S)
VAR_RE = re.compile(r"\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))")
HEREDOC_RE = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|([A-Za-z0-9_]+))")
# stage 2: options of each command that take a value in the next word
STAGE2_VALUE_OPTS = {
    "cp": {"-t", "-S"},
    "mv": {"-t", "-S"},
    "install": {"-t", "-m", "-o", "-g", "-S"},
    "ln": {"-t", "-S"},
    "touch": {"-d", "-t", "-r"},
    "mkdir": {"-m"},
}


# ---------------------------------------------------------------- lexer
def skip_paren(s, i):
    """s[i] is "(" ; return the index just after its matching ")". Quotes, backticks and heredoc bodies are skipped."""
    n = len(s)
    depth = 0
    pending = []  # (delimiter, strip_tabs) heredocs whose body starts after the next newline
    while i < n:
        c = s[i]
        if c == "\\":
            i += 2
        elif c == "'":
            k = s.find("'", i + 1)
            i = n if k < 0 else k + 1
        elif c == '"':
            i += 1
            while i < n and s[i] != '"':
                if s[i] == "\\":
                    i += 2
                elif s.startswith("$(", i):
                    i = skip_paren(s, i + 1)
                else:
                    i += 1
            i += 1
        elif c == "`":
            k = s.find("`", i + 1)
            i = n if k < 0 else k + 1
        elif c == "\n" and pending:
            i += 1
            while pending:
                delim, strip = pending.pop(0)
                while i < n:
                    e = s.find("\n", i)
                    line = s[i:] if e < 0 else s[i:e]
                    i = n if e < 0 else e + 1
                    if (line.lstrip("\t") if strip else line) == delim:
                        break
        elif s.startswith("<<", i) and not s.startswith("<<<", i):
            m = HEREDOC_RE.match(s, i)
            if m:
                pending.append((m.group(2) or m.group(3) or m.group(4), bool(m.group(1))))
                i = m.end()
            else:
                i += 2
        else:
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
    return n


def dollar(cmd, i):
    """cmd[i] is "$" outside single quotes. Return (text to keep in the word, next index, kind): kind 1 = a plain variable
    (kept as $NAME so that it can be read by its value later), kind 2 = something that cannot be read."""
    n = len(cmd)
    if cmd.startswith("$(", i):
        return "", skip_paren(cmd, i + 1), 2
    m = VAR_RE.match(cmd, i)
    if m:
        return m.group(0), m.end(), 1
    if cmd.startswith("${", i):
        k = cmd.find("}", i)
        return "", (n if k < 0 else k + 1), 2
    if i + 1 < n and cmd[i + 1] in "0123456789?$!@#*-":
        return "", i + 2, 2
    return "$", i + 1, 2


def tokenize(cmd):
    """Return a list of ("w", text, kind, start, end) and ("o", text, start). kind: 0 plain, 1 holds $NAME references,
    2 cannot be read (substitution, glob, brace list, ...). Raises Unreadable on a quote that does not close."""
    toks = []
    n = len(cmd)
    i = 0
    cur = []
    st = {"has": False, "kind": 0, "start": 0}
    heredocs = []  # (delimiter, strip_tabs) waiting for the next newline
    expect_delim = [None]  # strip_tabs flag while the next word is a heredoc delimiter

    def flush(end):
        if st["has"]:
            text = "".join(cur)
            toks.append(("w", text, st["kind"], st["start"], end))
            if expect_delim[0] is not None:
                heredocs.append((text, expect_delim[0]))
                expect_delim[0] = None
        cur.clear()
        st["has"] = False
        st["kind"] = 0

    def begin(pos):
        if not st["has"]:
            st["start"] = pos
            st["has"] = True

    def mark(kind):
        if kind > st["kind"]:
            st["kind"] = kind

    while i < n:
        ch = cmd[i]
        if ch in " \t":
            flush(i)
            i += 1
        elif ch == "\n":
            flush(i)
            toks.append(("o", ";", i))
            i += 1
            while heredocs:
                delim, strip = heredocs.pop(0)
                while i < n:
                    j = cmd.find("\n", i)
                    line = cmd[i:] if j < 0 else cmd[i:j]
                    i = n if j < 0 else j + 1
                    if (line.lstrip("\t") if strip else line) == delim:
                        break
        elif ch == "\\":
            if i + 1 < n and cmd[i + 1] == "\n":
                i += 2
                continue
            begin(i)
            if i + 1 < n:
                cur.append(cmd[i + 1])
            i += 2
        elif ch == "'":
            k = cmd.find("'", i + 1)
            if k < 0:
                raise Unreadable("quote")
            begin(i)
            cur.append(cmd[i + 1:k])
            i = k + 1
        elif ch == '"':
            begin(i)
            j = i + 1
            while j < n and cmd[j] != '"':
                c = cmd[j]
                if c == "\\" and j + 1 < n:
                    nxt = cmd[j + 1]
                    cur.append(nxt if nxt in '$`"\\' else "\\" + nxt)
                    j += 2
                elif c == "`":
                    k = cmd.find("`", j + 1)
                    if k < 0:
                        raise Unreadable("backtick")
                    mark(2)
                    j = k + 1
                elif c == "$":
                    keep, j, kind = dollar(cmd, j)
                    cur.append(keep)
                    mark(kind)
                else:
                    cur.append(c)
                    j += 1
            if j >= n:
                raise Unreadable("quote")
            i = j + 1
        elif ch == "`":
            k = cmd.find("`", i + 1)
            if k < 0:
                raise Unreadable("backtick")
            begin(i)
            mark(2)
            i = k + 1
        elif ch == "$":
            begin(i)
            keep, i, kind = dollar(cmd, i)
            cur.append(keep)
            mark(kind)
        elif ch == "#" and not st["has"]:
            k = cmd.find("\n", i)
            i = n if k < 0 else k
        elif ch in OP_CHARS:
            flush(i)
            j = i
            while j < n and cmd[j] in OP_CHARS:
                j += 1
            op = cmd[i:j]
            toks.append(("o", op, i))
            if op in ("<<", "<<-"):
                expect_delim[0] = op == "<<-"
            i = j
        elif ch in "()":
            flush(i)
            toks.append(("o", ch, i))
            i += 1
        else:
            begin(i)
            if ch in "*?[":
                mark(2)
            if ch == "{" and re.match(r"\{[^{}\s]*(,|\.\.)[^{}\s]*\}", cmd[i:]):
                mark(2)
            cur.append(ch)
            i += 1
    flush(n)
    return toks


# ---------------------------------------------------------------- paths
def find_root(cwd):
    p = os.environ.get("CLAUDE_PROJECT_DIR")
    if p and os.path.isdir(p):
        return os.path.normpath(os.path.abspath(p))
    try:
        r = subprocess.run(["git", "-C", cwd, "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=2)
        if r.returncode == 0 and r.stdout.strip():
            return os.path.normpath(r.stdout.strip())
    except Exception:
        pass
    return os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), ".."))


def load_allow(settings, root):
    entries = None
    try:
        import yaml
        with open(settings, encoding="utf-8") as f:
            data = yaml.safe_load(f) or {}
        val = (data.get("features") or {}).get("outside_write_guard_allow")
        if isinstance(val, list) and val and all(isinstance(x, str) for x in val):
            entries = val
    except Exception:
        entries = None
    if entries is None:
        entries = DEFAULT_ALLOW
    slug = re.sub(r"[^A-Za-z0-9]", "-", root)
    out = []
    for e in entries:
        e = e.replace("{root}", root).replace("{uid}", str(os.getuid())).replace("{slug}", slug)
        e = os.path.normpath(os.path.expanduser(e))
        if e and e != "/":
            out.append(e)
    return out


def is_allowed(p, allow):
    if p in DEV_OK or p.startswith(DEV_PREFIX):
        return True
    for e in allow:
        if p == e or fnmatch.fnmatchcase(p, e + "/*") or ("*" in e and fnmatch.fnmatchcase(p, e)):
            return True
    return False


def resolve(text, cwd):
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


# ---------------------------------------------------------------- bash
def bash_targets(command, cwd0, root, stage2):
    """Return (targets, unreadable): targets = list of (text, absolute path) the call would write;
    unreadable = list of texts of write targets that could not be read."""
    toks = tokenize(command)
    found = []
    unreadable = []
    state = {"cwd": cwd0}
    env = {"HOME": os.path.expanduser("~"), "PWD": cwd0, "CLAUDE_PROJECT_DIR": root}
    stack = []
    seg = []  # words of the current simple command: (text, kind)
    pending = None  # "w" write target next, "amp" the word after >&, "skip" a word to ignore
    skipping = None  # "test" until a word ]] ; an int: depth of (( ... ))
    last_word_end = -1

    def value(word):
        text, kind = word
        if kind == 0:
            return text
        if kind == 2:
            return None
        bad = []

        def sub(m):
            v = env.get(m.group(1) or m.group(2))
            if v is None:
                bad.append(1)
                return ""
            return v

        out = VAR_RE.sub(sub, text)
        return None if bad or "$" in out else out

    def add(word):
        v = value(word)
        if v is None:
            unreadable.append(word[0])
            return
        p = resolve(v, state["cwd"])
        if p is None:
            unreadable.append(word[0])
            return
        found.append((v, p))

    def split_assign(word):
        m = ASSIGN_RE.match(word[0])
        return m.group(1), (m.group(2), word[1])

    def run_segment():
        words = list(seg)
        seg.clear()
        assigns = []
        while words and ASSIGN_RE.match(words[0][0]):
            name, val = split_assign(words.pop(0))
            assigns.append((name, val))
        if not words:
            for name, val in assigns:
                env[name] = value(val)
            return
        while words and os.path.basename(words[0][0]) in WRAPPERS:
            words.pop(0)
            while words and (words[0][0].startswith("-") or ASSIGN_RE.match(words[0][0])):
                words.pop(0)
        if not words:
            return
        name = os.path.basename(words[0][0])
        args = words[1:]
        if name in DECLS:
            for a in args:
                m = ASSIGN_RE.match(a[0])
                if m:
                    env[m.group(1)] = value((m.group(2), a[1]))
            return
        if name == "cd":
            plain = [a for a in args if not a[0].startswith("-") or a[0] == "-"]
            if not plain:
                state["cwd"] = os.path.expanduser("~")
            elif plain[0][0] == "-":
                state["cwd"] = None
            else:
                v = value(plain[0])
                state["cwd"] = None if v is None else resolve(v, state["cwd"])
            return
        if name in ("pushd", "popd"):
            state["cwd"] = None
            return
        if name == "tee":
            opts_done = False
            for a in args:
                if not opts_done and a[0] == "--":
                    opts_done = True
                elif not opts_done and a[0].startswith("-") and a[0] != "-":
                    continue
                else:
                    add(a)
            return
        if name == "rm":
            opts_done = False
            operands = []
            recursive = False
            for a in args:
                t = a[0]
                if not opts_done and t == "--":
                    opts_done = True
                elif not opts_done and t.startswith("--"):
                    if t == "--recursive" or (len(t) > 2 and "--recursive".startswith(t) and t[2] == "r"):
                        recursive = True
                elif not opts_done and t.startswith("-") and t != "-":
                    if re.search(r"[rR]", t[1:]):
                        recursive = True
                else:
                    operands.append(a)
            if not recursive:  # a recursive rm belongs to pretooluse_rm_guard.sh
                for a in operands:
                    add(a)
            return
        if not stage2:
            return
        if name == "dd":
            for a in args:
                if a[0].startswith("of="):
                    add((a[0][3:], a[1]))
            return
        if name not in STAGE2_VALUE_OPTS:
            return
        value_opts = STAGE2_VALUE_OPTS[name]
        operands = []
        target_dir = None
        make_dirs = False
        i = 0
        opts_done = False
        while i < len(args):
            text, kind = args[i]
            if not opts_done and text == "--":
                opts_done = True
            elif not opts_done and text.startswith("--target-directory="):
                target_dir = (text.split("=", 1)[1], kind)
            elif not opts_done and text == "--target-directory" and i + 1 < len(args):
                target_dir = args[i + 1]
                i += 1
            elif not opts_done and text in value_opts and i + 1 < len(args):
                if text == "-t" and name in ("cp", "mv", "install", "ln"):
                    target_dir = args[i + 1]
                i += 1
            elif not opts_done and text.startswith("-") and text != "-":
                if name == "install" and re.match(r"^-[A-Za-z]*d", text):
                    make_dirs = True
            else:
                operands.append(args[i])
            i += 1
        if name in ("touch", "mkdir") or (name == "install" and make_dirs):
            for a in operands:
                add(a)
        elif target_dir is not None:
            add(target_dir)
        elif len(operands) >= 2:
            add(operands[-1])

    for idx, tok in enumerate(toks):
        if tok[0] == "w":
            _, text, kind, start, end = tok
            last_word_end = end
            if skipping is not None:
                if skipping == "test" and text == "]]":
                    skipping = None
                continue
            if pending == "w":
                add((text, kind))
                pending = None
            elif pending == "amp":
                if not (kind == 0 and re.fullmatch(r"[0-9]+-?|-", text)):
                    add((text, kind))
                pending = None
            elif pending == "skip":
                pending = None
            else:
                if not seg and text == "[[" and kind == 0:
                    skipping = "test"
                    continue
                seg.append((text, kind))
            continue
        _, op, start = tok
        if isinstance(skipping, int):
            if op == "(":
                skipping += 1
            elif op == ")":
                skipping -= 1
                if skipping <= 0:
                    skipping = None
            continue
        if skipping == "test":
            continue
        if pending is not None:
            pending = None  # an operator where a target was expected: not readable
        if op == "(" and not seg and idx + 1 < len(toks) and toks[idx + 1][0] == "o" and toks[idx + 1][1] == "(" \
                and toks[idx + 1][2] == start + 1:
            skipping = 2  # (( arithmetic ))
            continue
        is_redirect = ">" in op or op in SKIP_OPS
        if is_redirect and seg and re.fullmatch(r"[0-9]+", seg[-1][0]) and seg[-1][1] == 0 and last_word_end == start:
            seg.pop()  # the fd number of 2>file
        if op in WRITE_OPS:
            pending = "w"
        elif op in (">&", ">>&"):
            pending = "amp"
        elif op in SKIP_OPS:
            pending = "skip"
        elif op == "(":
            run_segment()
            stack.append(state["cwd"])
        elif op == ")":
            run_segment()
            if stack:
                state["cwd"] = stack.pop()
        elif ">" not in op:
            run_segment()  # ; & | && || |& ;;
    run_segment()
    return found, unreadable


# ---------------------------------------------------------------- main
def main():
    settings = sys.argv[2]
    stage2 = sys.argv[3] == "on"
    raw = sys.stdin.buffer.read().decode("utf-8", "replace")
    try:
        payload = json.loads(raw)
    except Exception:
        return 3
    if not isinstance(payload, dict):
        return 3
    tool = payload.get("tool_name")
    inp = payload.get("tool_input") or {}
    cwd = payload.get("cwd") or os.getcwd()
    cwd = os.path.normpath(cwd if os.path.isabs(cwd) else os.path.abspath(cwd))
    candidates = []  # (path text, absolute path)
    unreadable = []
    root = find_root(cwd)
    if tool in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        p = inp.get("file_path") or inp.get("notebook_path")
        if not isinstance(p, str) or not p:
            return 0
        candidates.append((p, resolve(p, cwd)))
    elif tool == "Bash":
        command = inp.get("command")
        if not isinstance(command, str):
            return 0
        try:
            candidates, unreadable = bash_targets(command, cwd, root, stage2)
        except Unreadable:
            unreadable = ["(the command could not be parsed)"]
    else:
        return 0
    allow = load_allow(settings, root)
    for text, p in candidates:
        if p is None or is_allowed(p, allow):
            continue
        print("\t".join(["DENY", str(tool), text.replace("\t", " "), p, root, ", ".join(allow)]), file=sys.stderr)
        return 2
    if unreadable:
        print("unreadable target: " + unreadable[0][:100], file=sys.stderr)
        return 4
    return 0


try:
    sys.stderr.reconfigure(errors="backslashreplace")
    sys.exit(main())
except SystemExit:
    raise
except BaseException:
    sys.exit(3)
PYEOF

TIMEOUT_BIN="$(command -v timeout || true)"
if [[ -n "$TIMEOUT_BIN" ]]; then
    out="$("$TIMEOUT_BIN" 5 "$PYTHON_BIN" -c "$PYCODE" "$SCRIPT_DIR/scripts/pretooluse_outside_write_guard.sh" "$SETTINGS" "$stage2" <<<"$input" 2>&1)"
else
    out="$("$PYTHON_BIN" -c "$PYCODE" "$SCRIPT_DIR/scripts/pretooluse_outside_write_guard.sh" "$SETTINGS" "$stage2" <<<"$input" 2>&1)"
fi
rc=$?

log_line() { # log_line <label> <text>
    {
        mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null &&
            printf '%s %s tool=%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" "${tool:-unknown}" "${2:0:300}" >>"$LOG_FILE"
    } 2>/dev/null || true
}

case "$rc" in
    0) exit 0 ;;
    2) ;;
    4)
        # passed, but a write target could not be read: only the observe window counts them
        [[ "$mode" == observe ]] && log_line "WOULD-DENY(unreadable)" "$out"
        exit 0
        ;;
    *)
        log_line FAIL-OPEN "the checker failed (exit $rc): ${out:0:200}"
        exit 0
        ;;
esac

# rc 2: one line "DENY<TAB>tool<TAB>path as written<TAB>absolute path<TAB>work tree<TAB>allowed places"
IFS=$'\t' read -r _ d_tool d_text d_path d_root d_allow <<<"${out%%$'\n'*}"
msg="outside_write_guard: 作業木の外(${d_path})には書けぬ(${d_tool}・書いた路: ${d_text})。通す所: ${d_allow}。一時の物は ${d_root}/.work/ の下に置け"
if [[ "$mode" == observe ]]; then
    log_line WOULD-DENY "$msg"
    exit 0
fi
log_line DENY "$msg"
printf '%s\n' "$msg" >&2
exit 2
