#!/usr/bin/env bash
# PreToolUse hook (Write|Edit|MultiEdit|NotebookEdit|Bash): stop a file from being created or changed
# outside this repository's work tree (cmd_458).
#
# Checked:
#   - Write / Edit / MultiEdit: tool_input.file_path; NotebookEdit: tool_input.notebook_path
#     (a relative path is read from the payload's cwd).
#   - Bash, only the forms that can be read for certain:
#       > file, >> file, >| file, &> file, &>> file, >&file (not 2>&1, >&2, >&-)
#       tee [-a] file..., cp / mv / install / ln (the destination, or -t DIR), install -d DIR...,
#       touch / mkdir (every operand), dd of=file
#     A cd that appears earlier in the same call (and the end of a ( ... ) group) is followed.
# Passed (never stopped):
#   - a path that resolves (realpath: ".." and symlinks are followed) inside an allowed place:
#       the work tree (CLAUDE_PROJECT_DIR, else the git toplevel of the cwd, else this repository; .work/ is in it),
#       ~/worktrees, ~/.claude/projects/*/memory, ~/.claude/global-memory, /tmp/claude-<uid> (the scratchpad)
#     The list can be replaced in config/settings.yaml: features.outside_write_guard_allow (a list; {root},
#     {uid} and ~ are expanded; * matches any characters).
#   - /dev/null /dev/stdout /dev/stderr /dev/stdin /dev/tty /dev/fd/* and the like.
#   - a form that cannot be read: a target with $VAR, $(...), `...`, a glob or a brace list, a relative target after
#     a cd that cannot be read, a quote that does not close, process substitution, heredoc bodies, an unknown command.
#     (Wrongly stopping a call is worse than missing one.)
#
# Mode (OUTSIDE_WRITE_GUARD_MODE, else config/settings.yaml features.outside_write_guard_mode, else off):
#   off      do nothing (exit 0 at once, python is not started)
#   observe  judge fully, write WOULD-DENY to logs/outside_write_guard.log, let the call pass
#   enforce  deny with exit code 2 and one line of reason on stderr
# Anything else (unknown value, no key, no settings file) is off.
#
# If the checker itself fails (python missing, time out, payload that is not JSON):
#   fail mode (OUTSIDE_WRITE_GUARD_FAIL, else features.outside_write_guard_fail, else open)
#   open    the call passes; the failure is written to the log as FAIL-OPEN
#   closed  in enforce only: the call that reaches the checker is denied (it can stop every Write); logged as FAIL-CLOSED
#   off and observe always pass.
#
# Limits: a guard against mistakes, not a boundary. A file written by a script that is run (bash x.sh), python's
# open(), sed -i, curl -o, git, rsync and other tools are not seen. The rm guard (pretooluse_rm_guard.sh) is a
# separate guard for rm and is not touched. The boundary is the separation of credentials and the server side rules.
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
        write_re='>|\\u003e|(^|[^A-Za-z0-9_.-]|\\[nt])(tee|cp|mv|install|ln|touch|mkdir|dd)($|[^A-Za-z0-9_-])'
        [[ "$input" =~ $write_re ]] || exit 0
        ;;
    *) exit 0 ;;
esac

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
DEFAULT_ALLOW = ["{root}", "~/worktrees", "~/.claude/projects/*/memory", "~/.claude/global-memory", "/tmp/claude-{uid}"]
WRAPPERS = {"env", "command", "builtin", "nohup", "exec", "time", "sudo", "nice", "stdbuf", "setsid"}
WRITE_OPS = {">", ">>", ">|", "&>", "&>>"}
SKIP_OPS = {"<", "<<", "<<-", "<<<", "<&", "<>"}
OP_CHARS = ";&|<>"
# options of each command that take a value in the next word
VALUE_OPTS = {
    "tee": set(),
    "cp": {"-t", "-S"},
    "mv": {"-t", "-S"},
    "install": {"-t", "-m", "-o", "-g", "-S"},
    "ln": {"-t", "-S"},
    "touch": {"-d", "-t", "-r"},
    "mkdir": {"-m"},
}


# ---------------------------------------------------------------- lexer
def tokenize(cmd):
    """Return a list of ("w", text, dynamic, start, end) and ("o", text, start). Raises Unreadable on a quote that does not close."""
    toks = []
    n = len(cmd)
    i = 0
    cur = []
    state = {"has": False, "dyn": False, "start": 0}
    heredocs = []  # (delimiter, strip_tabs) waiting for the next newline
    expect_delim = [None]  # strip_tabs flag while the next word is a heredoc delimiter

    def flush(end):
        if state["has"]:
            text = "".join(cur)
            toks.append(("w", text, state["dyn"], state["start"], end))
            if expect_delim[0] is not None:
                heredocs.append((text, expect_delim[0]))
                expect_delim[0] = None
        cur.clear()
        state["has"] = False
        state["dyn"] = False

    def begin(pos):
        if not state["has"]:
            state["start"] = pos
            state["has"] = True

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
                    continue
                if c == "`":
                    k = cmd.find("`", j + 1)
                    if k < 0:
                        raise Unreadable("backtick")
                    state["dyn"] = True
                    j = k + 1
                    continue
                if c == "$":
                    state["dyn"] = True
                    if cmd.startswith("$(", j):
                        j = skip_paren(cmd, j + 1)
                        continue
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
            state["dyn"] = True
            i = k + 1
        elif ch == "$":
            begin(i)
            state["dyn"] = True
            if cmd.startswith("$(", i):
                i = skip_paren(cmd, i + 1)
            elif cmd.startswith("${", i):
                k = cmd.find("}", i)
                i = n if k < 0 else k + 1
            else:
                cur.append(ch)
                i += 1
        elif ch == "#" and not state["has"]:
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
                state["dyn"] = True
            if ch == "{" and re.match(r"\{[^{}\s]*(,|\.\.)[^{}\s]*\}", cmd[i:]):
                state["dyn"] = True
            cur.append(ch)
            i += 1
    flush(n)
    return toks


def skip_paren(s, i):
    """s[i] is "(" ; return the index just after its matching ")" (quotes are not understood: a rough skip)."""
    depth = 0
    n = len(s)
    while i < n:
        if s[i] == "(":
            depth += 1
        elif s[i] == ")":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return n


# ---------------------------------------------------------------- paths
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


def load_allow(settings, root):
    entries = None
    try:
        import yaml
        with open(settings, encoding="utf-8") as f:
            data = yaml.safe_load(f) or {}
        val = (data.get("features") or {}).get("outside_write_guard_allow")
        if isinstance(val, list) and all(isinstance(x, str) for x in val):
            entries = val
    except Exception:
        entries = None
    if entries is None:
        entries = DEFAULT_ALLOW
    out = []
    for e in entries:
        e = e.replace("{root}", root).replace("{uid}", str(os.getuid()))
        e = os.path.realpath(os.path.expanduser(e)).rstrip("/")
        if e:
            out.append(e)
    return out


def is_allowed(rp, allow):
    if rp in DEV_OK or rp.startswith(DEV_PREFIX):
        return True
    for e in allow:
        if rp == e or fnmatch.fnmatchcase(rp, e + "/*") or ("*" in e and fnmatch.fnmatchcase(rp, e)):
            return True
    return False


def resolve(text, cwd):
    """Absolute real path of text, or None when it cannot be known (relative path with an unknown cwd)."""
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
    plain = os.path.normpath(text)
    if plain in DEV_OK or plain.startswith(DEV_PREFIX):
        return plain  # /dev/stderr is a symlink into /proc: judge the name, not where it leads
    return os.path.realpath(text)


# ---------------------------------------------------------------- bash
def bash_targets(command, cwd0):
    """List of (path text, resolved path) that the call would write, for the forms that can be read."""
    toks = tokenize(command)
    found = []
    state = {"cwd": cwd0}
    stack = []
    seg = []  # words of the current simple command: (text, dynamic)
    pending = None  # "w" write target next, "amp" the word after >&, "skip" a word to ignore
    last_word_end = -1

    def add(text, dyn):
        if dyn:
            return
        found.append((text, resolve(text, state["cwd"])))

    def run_segment():
        words = list(seg)
        seg.clear()
        while words and re.match(r"^[A-Za-z_][A-Za-z0-9_]*\+?=", words[0][0]):
            words.pop(0)
        while words and os.path.basename(words[0][0]) in WRAPPERS:
            words.pop(0)
            while words and (words[0][0].startswith("-") or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", words[0][0])):
                words.pop(0)
        if not words:
            return
        name = os.path.basename(words[0][0])
        args = words[1:]
        if name == "cd":
            plain = [a for a in args if not a[0].startswith("-") or a[0] == "-"]
            if not plain:
                state["cwd"] = os.path.expanduser("~")
            elif plain[0][1] or plain[0][0] == "-":
                state["cwd"] = None
            else:
                state["cwd"] = resolve(plain[0][0], state["cwd"])
            return
        if name in ("pushd", "popd"):
            state["cwd"] = None
            return
        if name == "dd":
            for text, dyn in args:
                if text.startswith("of="):
                    add(text[3:], dyn)
            return
        if name not in VALUE_OPTS:
            return
        value_opts = VALUE_OPTS[name]
        operands = []
        target_dir = None
        make_dirs = False
        i = 0
        opts_done = False
        while i < len(args):
            text, dyn = args[i]
            if not opts_done and text == "--":
                opts_done = True
            elif not opts_done and text.startswith("--target-directory="):
                target_dir = (text.split("=", 1)[1], dyn)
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
                operands.append((text, dyn))
            i += 1
        if name in ("tee", "touch", "mkdir") or (name == "install" and make_dirs):
            for text, dyn in operands:
                add(text, dyn)
        elif target_dir is not None:
            add(*target_dir)
        elif len(operands) >= 2:
            add(*operands[-1])

    for tok in toks:
        if tok[0] == "w":
            _, text, dyn, start, end = tok
            last_word_end = end
            if pending == "w":
                add(text, dyn)
                pending = None
            elif pending == "amp":
                if not (re.fullmatch(r"[0-9]+-?|-", text) and not dyn):
                    add(text, dyn)
                pending = None
            elif pending == "skip":
                pending = None
            else:
                seg.append((text, dyn))
            continue
        _, op, start = tok
        if pending is not None:
            pending = None  # an operator where a target was expected: not readable
        is_redirect = ">" in op or op in SKIP_OPS
        if is_redirect and seg and re.fullmatch(r"[0-9]+", seg[-1][0]) and last_word_end == start:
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
    return found


# ---------------------------------------------------------------- main
def main():
    settings = sys.argv[2]
    raw = sys.stdin.read()
    try:
        payload = json.loads(raw)
    except Exception:
        return 3
    if not isinstance(payload, dict):
        return 3
    tool = payload.get("tool_name")
    inp = payload.get("tool_input") or {}
    cwd = payload.get("cwd") or os.getcwd()
    if not os.path.isabs(cwd):
        cwd = os.path.abspath(cwd)
    cwd_real = os.path.realpath(cwd)
    candidates = []  # (path text, resolved)
    if tool in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        p = inp.get("file_path") or inp.get("notebook_path")
        if not isinstance(p, str) or not p:
            return 0
        candidates.append((p, resolve(p, cwd_real)))
    elif tool == "Bash":
        command = inp.get("command")
        if not isinstance(command, str):
            return 0
        try:
            candidates = bash_targets(command, cwd_real)
        except Unreadable:
            return 0
    else:
        return 0
    root = find_root(cwd_real)
    allow = load_allow(settings, root)
    for text, rp in candidates:
        if rp is None or is_allowed(rp, allow):
            continue
        shown = ", ".join(a for a in allow[:4])
        print(f"outside_write_guard: {tool} would write {text} (= {rp}), which is outside the work tree and the allowed places ({shown}); "
              f"put temporary files under .work/<name>/ inside the work tree", file=sys.stderr)
        return 2
    return 0


try:
    sys.exit(main())
except SystemExit:
    raise
except BaseException:
    sys.exit(3)
PYEOF

TIMEOUT_BIN="$(command -v timeout || true)"
if [[ -n "$TIMEOUT_BIN" ]]; then
    out="$("$TIMEOUT_BIN" 5 "$PYTHON_BIN" -c "$PYCODE" "$SCRIPT_DIR/scripts/pretooluse_outside_write_guard.sh" "$SETTINGS" <<<"$input" 2>&1)"
else
    out="$("$PYTHON_BIN" -c "$PYCODE" "$SCRIPT_DIR/scripts/pretooluse_outside_write_guard.sh" "$SETTINGS" <<<"$input" 2>&1)"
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
    *)
        fail="${OUTSIDE_WRITE_GUARD_FAIL:-}"
        [[ -z "$fail" ]] && fail="$(read_flag outside_write_guard_fail)"
        if [[ "$fail" == closed && "$mode" == enforce ]]; then
            out="outside_write_guard: the checker failed (exit $rc); in fail mode closed the call is refused"
            log_line FAIL-CLOSED "$out"
            printf '%s\n' "$out" >&2
            exit 2
        fi
        log_line FAIL-OPEN "the checker failed (exit $rc): ${out:0:200}"
        exit 0
        ;;
esac

if [[ "$mode" == observe ]]; then
    log_line WOULD-DENY "$out"
    exit 0
fi
log_line DENY "$out"
printf '%s\n' "$out" >&2
exit 2
