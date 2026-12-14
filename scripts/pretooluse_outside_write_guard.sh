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
#     brace list, a relative target after a cd that cannot be read, a quote that does not close,
#     heredoc bodies, comparisons ([[ a > b ]], (( a > b ))), a command not listed above.
#     The commands INSIDE $(...), `...`, <(...) and >(...) are walked and judged like the top level (cmd_458d), e.g.
#     tee >(cat > /tmp/x) is judged by its > /tmp/x; only the substitution used AS a target stays unreadable.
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
import sys

# The lexer, the command walk, the variable and cwd state, the reading of a word, the cd of the same call, the folding of
# ".." and the work tree root are shared with pretooluse_rm_guard.sh: lib/worktree_path_lex.py (cmd_458). What is judged
# stays here: where a write lands, by the letters of the path (no symlink is resolved).
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), "..", "lib"))
import worktree_path_lex as L

DEV_OK = {"/dev/null", "/dev/stdout", "/dev/stderr", "/dev/stdin", "/dev/tty", "/dev/zero", "/dev/full",
          "/dev/random", "/dev/urandom"}
DEV_PREFIX = ("/dev/fd/", "/proc/self/fd/")
DEFAULT_ALLOW = ["{root}", "~/.local/share/multi-agent-shogun", "~/worktrees", "~/.claude/projects/{slug}/memory",
                 "/tmp/claude-{uid}"]
WRAPPERS = {"env", "command", "builtin", "nohup", "exec", "time", "sudo", "nice", "stdbuf", "setsid"}
WRITE_OPS = {">", ">>", ">|", "&>", "&>>"}
AMP_OPS = {">&", ">>&"}
# stage 2: options of each command that take a value in the next word
STAGE2_VALUE_OPTS = {
    "cp": {"-t", "-S"},
    "mv": {"-t", "-S"},
    "install": {"-t", "-m", "-o", "-g", "-S"},
    "ln": {"-t", "-S"},
    "touch": {"-d", "-t", "-r"},
    "mkdir": {"-m"},
}


def fold(p):
    return re.sub(r"^/{2,}", "/", os.path.normpath(p))


# ---------------------------------------------------------------- paths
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


# ---------------------------------------------------------------- bash
def after_eq(word):
    """The word after the first = of a word that starts with a literal, or None."""
    first = word[0]
    if first[0] != "lit" or "=" not in first[1]:
        return None
    rest = first[1][first[1].index("=") + 1:]
    return ([("lit", rest, first[2])] if rest else []) + list(word[1:])


def bash_targets(command, cwd0, root, stage2):
    """Return (targets, unreadable): targets = list of (text, absolute path) the call would write;
    unreadable = list of texts of write targets that could not be read."""
    found = []
    unreadable = []
    st = L.State(cwd0, {"HOME": os.path.expanduser("~"), "CLAUDE_PROJECT_DIR": root})
    in_test = {"open": False, "skip": False}  # [[ ... ]] may span several simple commands (a || b)

    def text(word):
        return L.lit_text(word)

    def value(word, s):
        """The one plain value of a word, or None when it cannot be read (substitution, glob, brace list, unknown variable)."""
        first = word[0] if word else None
        if first and first[0] == "lit" and not first[2] and first[1].startswith("~") and first[1] != "~" \
                and not first[1].startswith("~/"):
            return None  # ~user: not read
        r = L.resolve(word, s)
        if r is None or len(r) != 1:
            return None
        plain, _pat, globby = r[0]
        if globby or plain == "":
            return None
        return plain

    def add(word, s):
        v = value(word, s)
        p = None if v is None else L.fold_path(v, s.cwd)
        if p is None:
            unreadable.append(L.show(word))
            return
        found.append((v, p))

    def run_cmd(words, s, prev_op, depth):
        i = 0
        while i < len(words) and L.unq_text(words[i]) in L.KEYWORDS:
            i += 1
        words = words[i:]
        if not words:
            return []
        if in_test["open"]:
            if any(L.unq_text(w) == "]]" for w in words):
                in_test["open"] = False
            in_test["skip"] = True
            return []
        if L.unq_text(words[0]) == "[[":
            in_test["skip"] = True
            in_test["open"] = not any(L.unq_text(w) == "]]" for w in words[1:])
            return []
        in_test["skip"] = False
        j = 0
        assigns = []
        while j < len(words) and L.is_assign(words[j]):
            assigns.append(L.assign_value(words[j], s))
            j += 1
        rest = words[j:]
        if not rest:
            for name, val in assigns:
                L.apply_assign(name, val, s, False)
            return []
        while rest and os.path.basename(text(rest[0]) or "") in WRAPPERS:
            rest = rest[1:]
            while rest and ((text(rest[0]) or "").startswith("-") or L.ASSIGN_RE.match(text(rest[0]) or "")):
                rest = rest[1:]
        if not rest:
            return []
        name = os.path.basename(text(rest[0]) or "")
        args = rest[1:]
        if name in L.DECLS:
            for a in args:
                if L.is_assign(a):
                    n, v = L.assign_value(a, s)
                    L.apply_assign(n, v, s, False)
            return []
        if name == "cd":
            L.apply_cd(s, args, False, fold, home=os.path.expanduser("~"))
            return []
        if name in ("pushd", "popd"):
            s.cwd = None
            return []
        if name == "tee":
            opts_done = False
            for a in args:
                t = text(a)
                if not opts_done and t == "--":
                    opts_done = True
                elif not opts_done and t is not None and t.startswith("-") and t != "-":
                    continue
                else:
                    add(a, s)
            return []
        if name == "rm":
            opts_done = False
            operands = []
            recursive = False
            for a in args:
                t = text(a)
                if not opts_done and t == "--":
                    opts_done = True
                elif not opts_done and t is not None and t.startswith("--"):
                    if t == "--recursive" or (len(t) > 2 and "--recursive".startswith(t) and t[2] == "r"):
                        recursive = True
                elif not opts_done and t is not None and t.startswith("-") and t != "-":
                    if re.search(r"[rR]", t[1:]):
                        recursive = True
                else:
                    operands.append(a)
            if not recursive:  # a recursive rm belongs to pretooluse_rm_guard.sh
                for a in operands:
                    add(a, s)
            return []
        if not stage2:
            return []
        if name == "dd":
            for a in args:
                if a[0][0] == "lit" and a[0][1].startswith("of="):
                    add(after_eq(a), s)
            return []
        if name not in STAGE2_VALUE_OPTS:
            return []
        value_opts = STAGE2_VALUE_OPTS[name]
        operands = []
        target_dir = None
        make_dirs = False
        k = 0
        opts_done = False
        while k < len(args):
            t = text(args[k])
            if t is None and args[k][0][0] == "lit":
                t = args[k][0][1]  # a word that starts with a literal option and goes on with a variable
            if not opts_done and t == "--":
                opts_done = True
            elif not opts_done and t is not None and t.startswith("--target-directory="):
                target_dir = after_eq(args[k])
            elif not opts_done and t == "--target-directory" and k + 1 < len(args):
                target_dir = args[k + 1]
                k += 1
            elif not opts_done and t in value_opts and k + 1 < len(args):
                if t == "-t" and name in ("cp", "mv", "install", "ln"):
                    target_dir = args[k + 1]
                k += 1
            elif not opts_done and t is not None and t.startswith("-") and t != "-":
                if name == "install" and re.match(r"^-[A-Za-z]*d", t):
                    make_dirs = True
            else:
                operands.append(args[k])
            k += 1
        if name in ("touch", "mkdir") or (name == "install" and make_dirs):
            for a in operands:
                add(a, s)
        elif target_dir is not None:
            add(target_dir, s)
        elif len(operands) >= 2:
            add(operands[-1], s)
        return []

    def on_redir(op, word, s):
        if in_test["skip"]:
            return []
        if op in WRITE_OPS:
            add(word, s)
        elif op in AMP_OPS:
            t = text(word)
            if not (t is not None and re.fullmatch(r"[0-9]+-?|-", t)):
                add(word, s)
        return []  # < << <<< <& <> read or only duplicate a descriptor

    L.analyze(command, st, run_cmd, 0, on_redir, follow_nested=False, walk_subs=True)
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
    root = L.find_root(cwd, sys.argv[1], fold)
    if tool in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        p = inp.get("file_path") or inp.get("notebook_path")
        if not isinstance(p, str) or not p:
            return 0
        candidates.append((p, L.fold_path(p, cwd)))
    elif tool == "Bash":
        command = inp.get("command")
        if not isinstance(command, str):
            return 0
        try:
            candidates, unreadable = bash_targets(command, cwd, root, stage2)
        except L.Unparsable:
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
