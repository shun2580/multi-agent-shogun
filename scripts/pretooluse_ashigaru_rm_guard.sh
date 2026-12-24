#!/usr/bin/env bash
# PreToolUse hook (Bash): refuse any rm typed from an ashigaru seat, recursive or not, whatever the target.
# Temporary files are not deleted by the ashigaru either: the names go into the report and the
# cleanup is done by the fleet's own scripts (work_gc), which are not typed from an ashigaru seat.
#
# This is a separate guard from scripts/pretooluse_rm_guard.sh (D002, recursive rm outside the work tree).
# That script and its tests are not shared with this one; only the lexer in lib/worktree_path_lex.py is.
#
# Seat: the tmux pane of the hook's environment (TMUX_PANE) -> tmux display-message '#{@agent_id}'.
#   - an id that starts with "ashigaru" is judged; karo, gunshi, shogun (any other id) pass and are not logged.
#   - when the seat cannot be read (no TMUX_PANE, tmux does not answer, empty id) the call PASSES and
#     one SEAT-UNKNOWN line is logged: a wrong guess must never stop a karo call.
#   - test hooks (never set outside tests): ASHIGARU_RM_GUARD_AGENT_ID replaces the tmux reading (an empty value
#     means "cannot be read"); ASHIGARU_RM_GUARD_TMUX replaces the tmux command.
#
# Judged (same range of forms as pretooluse_rm_guard.sh, but every rm counts, flags and targets do not matter):
#   rm alone, joined by ; && || |, wrapped by sudo/env/command/nice/timeout..., bash -c '...', eval '...',
#   xargs rm, find -exec rm, a heredoc body run by a shell, $(...) inside another command.
# Passed:
#   - a call without rm; "rm" only inside a string (echo "rm -rf /", grep "rm -rf" f).
#   - git rm: it is an edit of the tracked tree, recoverable from git, not the habit of deleting a temporary
#     file; the guard is aimed at the second. (Decision recorded in docs/factory/ashigaru-rm-guard.md.)
#
# Mode (ASHIGARU_RM_GUARD_MODE, else config/settings.yaml features.ashigaru_rm_guard_mode, else observe):
#   off      do nothing
#   observe  judge fully, write WOULD-DENY to logs/ashigaru_rm_guard.log, let the call pass
#   enforce  deny with exit code 2 and one line of reason on stderr (settings: `|| exit 2`, onFailure: block)
#   an empty or unknown value is observe (a typo must not start refusing calls).
#
# Limits: a guard against mistakes, not a boundary. Only the command string of the Bash tool is read.
# An rm inside a script file that is run (bash x.sh), python's shutil.rmtree, rmdir, unlink, find -delete,
# a command name that is itself a variable, and other tools are not seen.
# If the checker itself fails on an ashigaru seat: enforce refuses a call that has the word rm, observe logs
# it and passes; a call without the word rm passes.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETTINGS="${ASHIGARU_RM_GUARD_SETTINGS:-$SCRIPT_DIR/config/settings.yaml}"
LOG_FILE="${ASHIGARU_RM_GUARD_LOG:-$SCRIPT_DIR/logs/ashigaru_rm_guard.log}"
PYTHON_BIN="${ASHIGARU_RM_GUARD_PYTHON:-python3}"
TMUX_BIN="${ASHIGARU_RM_GUARD_TMUX:-tmux}"

mode="${ASHIGARU_RM_GUARD_MODE:-}"
if [[ -z "$mode" && -r "$SETTINGS" ]]; then
    mode="$(sed -n 's/^[[:space:]]*ashigaru_rm_guard_mode:[[:space:]]*"\{0,1\}\([a-z]*\).*/\1/p' "$SETTINGS" 2>/dev/null | head -1)"
fi
case "$mode" in
    off) exit 0 ;;
    enforce) ;;
    *) mode=observe ;;
esac

input="$(cat)"

# Cheap pre-filter: the word rm must be somewhere (also after a JSON-escaped \n or \t).
rm_re='(^|[^A-Za-z0-9_.-]|\\[nt])rm($|[^A-Za-z0-9_-])'
[[ "$input" =~ $rm_re ]] || exit 0

log_line() {
    # log_line <label> <seat> <text>
    {
        mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null &&
            printf '%s %s %s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$2" "$1" "$3" >>"$LOG_FILE"
    } 2>/dev/null || true
}

# One line of the command head for the log, taken from the raw payload when the checker could not give it.
raw_head() {
    local t="${input//$'\n'/ }"
    printf '%s' "${t:0:200}"
}

# ---------------------------------------------------------------- seat
seat=""
if [[ -n "${ASHIGARU_RM_GUARD_AGENT_ID+x}" ]]; then
    seat="$ASHIGARU_RM_GUARD_AGENT_ID"
elif [[ -n "${TMUX_PANE:-}" ]]; then
    seat="$(timeout 3 "$TMUX_BIN" display-message -t "$TMUX_PANE" -p '#{@agent_id}' 2>/dev/null || true)"
fi
if [[ -z "$seat" ]]; then
    log_line SEAT-UNKNOWN "-" "cmd: $(raw_head)"
    exit 0
fi
[[ "$seat" == ashigaru* ]] || exit 0

REASON="rm is not typed from an ashigaru seat, not even for a temporary file: do not delete it, write its name in the report (the cleanup is done by work_gc)"

read -r -d '' PYCODE <<'PYEOF' || true
import json
import os
import re
import sys

# The lexer, the command walk, the variable and cwd state, the reading of a word and the cd of the same call are
# shared with pretooluse_rm_guard.sh: lib/worktree_path_lex.py. What is judged stays here: every rm counts.
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), "..", "lib"))
from worktree_path_lex import (ASSIGN_RE, DECLS, KEYWORDS, SHELLS, State, apply_assign, apply_cd, assign_value,
                               is_assign, lit_text, resolve, show, unq_text)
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
RM_WORD_RE = re.compile(r"(^|[^A-Za-z0-9_.-])rm($|[^A-Za-z0-9_-])")
REASON = ("rm is not typed from an ashigaru seat, not even for a temporary file: do not delete it, "
          "write its name in the report (the cleanup is done by work_gc)")


class Ctx:
    def __init__(self, coarse):
        self.coarse = coarse


def rm_check(args, st, ctx, extra):
    shown = " ".join(show(w) for w in args)
    return [f"{REASON} [rm {shown[:60]}]"]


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
                        return [REASON + " [unresolvable shell -c payload next to the word rm]"] if ctx.coarse else []
                    return analyze(text, State(st.cwd, {}), ctx, depth + 1)
                break
        return []
    if b == "eval":
        parts = [payload_text(w, st) for w in args]
        if not parts or all(u for _, u in parts):
            return [REASON + " [unresolvable eval payload next to the word rm]"] if ctx.coarse else []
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
    # judged like the top level; on_redir is given so that a redirection target such as >(rm x) is walked.
    # heredoc_owner_only: a heredoc body is shell text only when its reader is a shell, not any shell on the line.
    return lexlib.analyze(text, st, lambda words, s, prev_op, d: run_cmd(words, s, ctx, prev_op, d), depth,
                          on_redir=lambda op, word, s: [], walk_subs=True, heredoc_owner_only=True)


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
    head = re.sub(r"\s+", " ", command)[:200]
    try:
        if not RM_WORD_RE.search(command):
            return 0
        ctx = Ctx(True)
        st = State(os.path.realpath(cwd) if os.path.isdir(cwd) else cwd)
        reasons = analyze(command, st, ctx)
    except Exception as e:
        print(f"{REASON} [the checker could not judge this call: {type(e).__name__}]")
        print(head)
        return 2
    if reasons:
        print(reasons[0] + (f" (+{len(reasons) - 1} more)" if len(reasons) > 1 else ""))
        print(head)
        return 2
    return 0


sys.exit(main())
PYEOF

TIMEOUT_BIN="$(command -v timeout || true)"
if [[ -n "$TIMEOUT_BIN" ]]; then
    out="$("$TIMEOUT_BIN" 5 "$PYTHON_BIN" -c "$PYCODE" "$SCRIPT_DIR/scripts/pretooluse_ashigaru_rm_guard.sh" <<<"$input" 2>/dev/null)"
else
    out="$("$PYTHON_BIN" -c "$PYCODE" "$SCRIPT_DIR/scripts/pretooluse_ashigaru_rm_guard.sh" <<<"$input" 2>/dev/null)"
fi
rc=$?

case "$rc" in
    0) exit 0 ;;
    2) ;;
    *)
        # The checker itself failed (missing python, time out, crash). The word rm is in the call (the pre-filter
        # passed): refuse it in enforce, log it in observe.
        out="$REASON [the checker failed (exit $rc)]"$'\n'"$(raw_head)"
        ;;
esac

reason="${out%%$'\n'*}"
head="${out#*$'\n'}"
log_line "$([[ $mode == observe ]] && echo WOULD-DENY || echo DENY)" "$seat" "cmd: ${head:0:200}"

if [[ "$mode" == observe ]]; then
    exit 0
fi
printf 'ashigaru_rm_guard: %s\n' "$reason" >&2
exit 2
