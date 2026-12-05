#!/usr/bin/env bash
# PreToolUse hook (Bash): deny direct pull request merge calls typed into the shell.
#
# Denied forms, whether sent with gh, scripts/factory/gh-factory, curl or another program:
#   - gh pr merge (also with --auto, and with -R/--repo before or after "pr")
#   - REST pulls/<n>/merge (every method: read the merge state from pulls/<n> instead)
#   - REST repos/<owner>/<repo>/merges (the branch merge API)
#   - GraphQL mergePullRequest and enablePullRequestAutoMerge
#
# Not denied: commands that only read or carry text (grep, cat, git log, echo, gh pr view,
# gh pr comment, the repository's message scripts and so on). Those words are executed after all
# when they reach a shell, eval, "$( )", backticks, a pipe into a shell or into xargs, or a request
# body read from stdin, and are then judged. A program that is not on the read-only list is judged
# (closed side).
#
# Limits: this is a guard against mistakes, not a boundary. Only the command string of the Bash tool
# is inspected. A call made inside a script file, a request body or query read from a file, a name
# assembled from variables, and other tools are not seen. The boundary is the separation of
# credentials and the server side rules. A script that merges after its own checks calls the API
# from inside the script and is therefore not affected.
#
# features.pr_merge_block_enabled is off|observe|enforce:
#   off     ... disabled (early return, python is not started)
#   observe ... judge and log WOULD-DENY, but let the call through
#   enforce ... deny
# Closed side: a settings file that is missing, unreadable or not a regular file, and a flag that is
# missing, empty or unknown, all mean enforce. Only an explicit off or observe relaxes it. In enforce
# mode an internal failure (python error or timeout) still denies calls that look like a merge call
# by a plain text match, which then also catches commands that merely quote those words.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETTINGS="${MERGE_BLOCK_SETTINGS:-$SCRIPT_DIR/config/settings.yaml}"
PYTHON_BIN="${MERGE_BLOCK_PYTHON:-$SCRIPT_DIR/.venv/bin/python3}"
NTFY_SCRIPT="${MERGE_BLOCK_NTFY_SCRIPT:-$SCRIPT_DIR/scripts/ntfy.sh}"
LOG_FILE="${MERGE_BLOCK_LOG:-$SCRIPT_DIR/logs/merge_block.log}"

INPUT="$(cat)"

log_line() {
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
    echo "[$(date -Iseconds)] $*" >> "$LOG_FILE" 2>/dev/null || true
}

# ---- early return 1: the flag (no python) ----
RAW_VALUE=""
if [ -f "$SETTINGS" ] && [ -r "$SETTINGS" ]; then
    RAW_VALUE=$(grep -E '^[[:space:]]*pr_merge_block_enabled:' "$SETTINGS" 2>/dev/null | head -1 | sed -E \
        -e 's/^[[:space:]]*pr_merge_block_enabled:[[:space:]]*//' \
        -e 's/[[:space:]]*#.*$//' -e 's/[[:space:]]*$//' \
        -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\1/")
fi
case "$RAW_VALUE" in
    off) exit 0 ;;
    observe) MODE="observe" ;;
    *) MODE="enforce" ;;
esac

# ---- early return 2: only the Bash tool ----
TOOL_NAME=$(printf '%s' "$INPUT" | grep -oE '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed -E 's/^"tool_name"[[:space:]]*:[[:space:]]*"(.*)"$/\1/')
if [ -n "$TOOL_NAME" ] && [ "$TOOL_NAME" != "Bash" ]; then
    exit 0
fi

# ---- early return 3: every denied form contains "merge" or "Merge" ----
case "$INPUT" in
    *merge*|*Merge*) ;;
    *) exit 0 ;;
esac

SESSION_ID=$(printf '%s' "$INPUT" | grep -oE '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed -E 's/^"session_id"[[:space:]]*:[[:space:]]*"(.*)"$/\1/')
SESSION_ID="${SESSION_ID:-unknown}"

read -r -d '' PYCODE <<'PYEOF' || true
import json
import re
import sys

PULL_MERGE_RE = re.compile(r"pulls/[^/\s]+/merge(?![\w-])")
BRANCH_MERGES_RE = re.compile(r"(?:repos/(?:[^/\s]+/){1,2}|repositories/[^/\s]+/)merges(?![\w-])")
GRAPHQL_RE = re.compile(r"\b(mergePullRequest|enablePullRequestAutoMerge)\b")
_REPO_FLAG = r"(?:\s+(?:-R|--repo)(?:\s+|=)?\S+)*"
PR_MERGE_RE = re.compile(r"\bgh(?:-factory\s+\S+)?" + _REPO_FLAG + r"\s+pr" + _REPO_FLAG + r"\s+merge(?![\w-])")


def api_form(text):
    if PULL_MERGE_RE.search(text):
        return "REST pulls/<n>/merge"
    if BRANCH_MERGES_RE.search(text):
        return "REST repos/<owner>/<repo>/merges"
    m = GRAPHQL_RE.search(text)
    if m:
        return "GraphQL " + m.group(1)
    return None


def any_form(text):
    if PR_MERGE_RE.search(text):
        return "gh pr merge"
    return api_form(text)


# ---- a small shell reader: words per command, commands per pipeline ----
SUB = "$SUB"  # stands in the outer word for a command or process substitution
MAX_DEPTH = 40
OPERATORS = ("<<<", "<<-", "&>>", "<<", "<(", ">(", ">>", ">|", ">&", "<&", "<>", "&>",
             "&&", "||", "|&", ";;", "<", ">", "|", "&", ";", "(", ")")


class Cmd:
    def __init__(self):
        self.words = []
        self.stdin_texts = []  # here-document and here-string bodies
        self.procsub = False
        self.redirected = False
        self.piped_in = False


def read_substitutions(text, out, depth):
    """Commands that run while an unquoted here-document body is expanded."""
    i = 0
    while i < len(text):
        if text[i] == "\\":
            i += 2
        elif text.startswith("$(", i):
            i = read_shell(text, i + 2, True, out, depth + 1)
        elif text[i] == "`":
            i = read_backtick(text, i, out, depth)
        else:
            i += 1


def read_backtick(src, i, out, depth):
    j = i + 1
    while j < len(src) and src[j] != "`":
        j += 2 if src[j] == "\\" else 1
    if j >= len(src):
        return i + 1
    read_shell(src[i + 1:j], 0, False, out, depth + 1)
    return j + 1


def read_shell(src, i, closing, out, depth):
    """Read from src[i] to the end, or to the unmatched ")" when closing. Appends pipelines to out."""
    if depth > MAX_DEPTH:
        raise RuntimeError("command is nested too deeply")
    n = len(src)
    state = {"cmd": Cmd(), "pipeline": [], "word": None, "redirect": None, "piped": False}
    heredocs = []
    parens = 0

    def add(text):
        if state["word"] is None:
            state["word"] = []
        state["word"].append(text)

    def end_word():
        if state["word"] is None:
            return
        w = "".join(state["word"])
        if state["redirect"] == "herestring":
            state["cmd"].stdin_texts.append(w)
        elif state["redirect"] is None:
            state["cmd"].words.append(w)
        state["word"] = None
        state["redirect"] = None

    def end_cmd():
        end_word()
        c = state["cmd"]
        if c.words or c.stdin_texts or c.procsub or c.redirected:
            c.piped_in = state["piped"]
            state["pipeline"].append(c)
            state["cmd"] = Cmd()
            state["piped"] = False

    def end_pipeline():
        end_cmd()
        if state["pipeline"]:
            out.append(state["pipeline"])
            state["pipeline"] = []
        state["piped"] = False

    while i < n:
        ch = src[i]
        if ch in " \t\r":
            end_word()
            i += 1
        elif ch == "\\":
            if i + 1 < n and src[i + 1] != "\n":
                add(src[i + 1])
            i += 2
        elif ch == "'":
            j = src.find("'", i + 1)
            j = n if j < 0 else j
            add(src[i + 1:j])
            i = j + 1
        elif src.startswith("$'", i):
            j = i + 2
            add("")
            while j < n and src[j] != "'":
                if src[j] == "\\" and j + 1 < n:
                    add({"n": "\n", "t": "\t"}.get(src[j + 1], src[j + 1]))
                    j += 2
                else:
                    add(src[j])
                    j += 1
            i = j + 1
        elif ch == '"' or src.startswith('$"', i):
            j = i + (1 if ch == '"' else 2)
            add("")
            while j < n and src[j] != '"':
                if src[j] == "\\" and j + 1 < n and src[j + 1] in '$`"\\\n':
                    if src[j + 1] != "\n":
                        add(src[j + 1])
                    j += 2
                elif src.startswith("$(", j):
                    j = read_shell(src, j + 2, True, out, depth + 1)
                    add(SUB)
                elif src[j] == "`":
                    j = read_backtick(src, j, out, depth)
                    add(SUB)
                else:
                    add(src[j])
                    j += 1
            i = j + 1
        elif src.startswith("$(", i):
            i = read_shell(src, i + 2, True, out, depth + 1)
            add(SUB)
        elif ch == "`":
            i = read_backtick(src, i, out, depth)
            add(SUB)
        elif ch == "#" and state["word"] is None:
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif ch == "\n":
            end_word()
            # a newline right after "|" continues the pipeline
            if not (state["piped"] and not state["cmd"].words):
                end_pipeline()
            i += 1
            for delim, strip_tabs, quoted, target in heredocs:
                term = re.compile((r"^\t*" if strip_tabs else r"^") + re.escape(delim) + r"$", re.MULTILINE)
                m = term.search(src, i)
                body = src[i:m.start()] if m else src[i:]
                target.stdin_texts.append(body)
                if not quoted:
                    read_substitutions(body, out, depth)
                i = min(n, m.end() + 1) if m else n
            heredocs = []
        else:
            op = next((o for o in OPERATORS if src.startswith(o, i)), None)
            if op is None:
                add(ch)
                i += 1
                continue
            i += len(op)
            if op[0] in "<>" or op.startswith("&>"):
                if state["word"] is not None and "".join(state["word"]).isdigit():
                    state["word"] = None  # the descriptor number of a redirection
                end_word()
                state["cmd"].redirected = True
                if op in ("<(", ">("):
                    state["cmd"].procsub = True
                    i = read_shell(src, i, True, out, depth + 1)
                    add(SUB)
                elif op == "<<<":
                    state["redirect"] = "herestring"
                elif op in ("<<", "<<-"):
                    m = re.compile(r"[ \t]*((?:'[^']*'|\"[^\"]*\"|\\.|[^\s;&|<>()'\"\\])+)").match(src, i)
                    if m:
                        raw = m.group(1)
                        quoted = any(c in raw for c in "'\"\\")
                        heredocs.append((re.sub(r"['\"\\]", "", raw), op == "<<-", quoted, state["cmd"]))
                        i = m.end()
                else:
                    state["redirect"] = "file"
            elif op in ("|", "|&"):
                end_cmd()
                state["piped"] = True
            elif op == "(":
                end_word()
                if state["cmd"].words:
                    end_pipeline()
                parens += 1
            elif op == ")":
                end_cmd()
                if parens > 0:
                    parens -= 1
                elif closing:
                    end_pipeline()
                    return i
            else:
                end_pipeline()
    end_pipeline()
    return n


# ---- judging the commands ----
SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
KEYWORDS = {"if", "then", "elif", "else", "fi", "do", "done", "while", "until", "!", "{", "}", "time", "coproc"}
# wrapper -> (its flags that take a value, its own positional arguments before the wrapped command)
WRAPPERS = {
    "env": ({"-u", "--unset", "-C", "--chdir"}, 0),
    "command": (set(), 0),
    "builtin": (set(), 0),
    "exec": ({"-a"}, 0),
    "nohup": (set(), 0),
    "setsid": (set(), 0),
    "nice": ({"-n", "--adjustment"}, 0),
    "ionice": ({"-c", "-n", "-p"}, 0),
    "stdbuf": ({"-i", "-o", "-e"}, 0),
    "timeout": ({"-s", "--signal", "-k", "--kill-after"}, 1),
    "flock": ({"-w", "--timeout", "-E"}, 1),
    "sudo": ({"-u", "-g"}, 0),
    "xargs": ({"-I", "-n", "-P", "-L", "-d", "-E", "-s", "-a"}, 0),
}
# programs that only read or carry text: their arguments are not calls
TEXT_ONLY = {
    "grep", "egrep", "fgrep", "rg", "ag", "cat", "head", "tail", "less", "more", "wc", "ls",
    "echo", "printf", "diff", "cmp", "sort", "uniq", "cut", "tr", "nl", "stat", "file", "jq",
    "sed", "awk", "tee", "find", "cd", "test", "[", "[[", "git",
    "inbox_write.sh", "ntfy.sh", "self_push.sh",
}
TEXT_ONLY_SUFFIX = "_reports.sh"  # the repository's report writers take free text
ASSIGN_RE = re.compile(r"[A-Za-z_]\w*(?:\[[^\]]*\])?\+?=")


def is_text_only(name):
    return name in TEXT_ONLY or name.endswith(TEXT_ONLY_SUFFIX)


def positionals(args):
    found = []
    skip = False
    for a in args:
        if skip:
            skip = False
        elif a in ("-R", "--repo"):
            skip = True
        elif not a.startswith("-"):
            found.append(a)
    return found


def reads_body_from_stdin(args):
    for k, a in enumerate(args):
        if a.endswith("@-") or a in ("--input=-", "--data=@-"):
            return True
        if a in ("--input", "--body-file", "-K", "--config", "-T", "--upload-file") and args[k + 1:k + 2] == ["-"]:
            return True
    return False


def judge_text(text, seen, depth):
    if depth > MAX_DEPTH:
        raise RuntimeError("command is nested too deeply")
    pipelines = []
    read_shell(text, 0, False, pipelines, depth)
    for pipeline in pipelines:
        for cmd in pipeline:
            seen["all"].append(cmd)
            hit = judge_command(cmd, list(cmd.words), seen, depth)
            if hit:
                return hit
    return None


def judge_command(cmd, words, seen, depth):
    via_xargs = False
    while words:
        w = words[0]
        if ASSIGN_RE.match(w):
            hit = api_form(w)  # an endpoint or mutation kept in a variable for a later call
            if hit:
                return hit
            words.pop(0)
            continue
        if w in KEYWORDS:
            words.pop(0)
            continue
        name = w.rsplit("/", 1)[-1]
        if name not in WRAPPERS:
            break
        valued, own = WRAPPERS[name]
        words.pop(0)
        while words and words[0].startswith("-") and words[0] != "-":
            flag = words.pop(0)
            if flag == "--":
                break
            if words and ((name == "env" and flag in ("-S", "--split-string")) or (name == "flock" and flag == "-c")):
                return judge_text(words[0], seen, depth + 1)
            if flag in valued and words:
                words.pop(0)
        del words[:own]
        if name == "flock" and words[:1] == ["-c"] and len(words) > 1:
            return judge_text(words[1], seen, depth + 1)
        via_xargs = via_xargs or name == "xargs"
    if not words:
        return None

    name = words[0].rsplit("/", 1)[-1]
    args = words[1:]

    if name in SHELLS:
        j = 0
        dash_c = False
        while j < len(args) and len(args[j]) > 1 and args[j][0] in "-+":
            if re.fullmatch(r"-[A-Za-z]*c[A-Za-z]*", args[j]):
                dash_c = True
            if args[j] in ("-o", "+o", "-O", "+O"):
                j += 1
            j += 1
        if cmd.procsub:
            seen["stdin_runs"] = True
        if dash_c:
            return judge_text(args[j], seen, depth + 1) if j < len(args) else None
        if j >= len(args) or args[j] == "-":
            # a shell that reads its script from stdin
            if cmd.piped_in:
                seen["stdin_runs"] = True
            for body in cmd.stdin_texts:
                hit = judge_text(body, seen, depth + 1)
                if hit:
                    return hit
            return None
        words = args[j:]
        name = words[0].rsplit("/", 1)[-1]
        args = words[1:]
    elif name == "eval":
        return judge_text(" ".join(args), seen, depth + 1)
    elif name in ("source", ".") and cmd.procsub:
        seen["stdin_runs"] = True

    if via_xargs and cmd.piped_in and not is_text_only(name):
        seen["stdin_runs"] = True

    if name == "find":
        for k, a in enumerate(args):
            if a in ("-exec", "-execdir", "-ok", "-okdir"):
                hit = judge_command(cmd, args[k + 1:], seen, depth + 1)
                if hit:
                    return hit
        return None

    if name in ("gh", "gh-factory"):
        gh_args = args[1:] if name == "gh-factory" else args
        pos = positionals(gh_args)
        if pos[:2] == ["pr", "merge"]:
            return "gh pr merge"
        if pos and "$" in pos[0] and "merge" in pos[1:]:
            return "gh <variable> merge"
        # only "gh api" (or an unknown subcommand) can reach an arbitrary endpoint
        if pos and pos[0] != "api" and "$" not in pos[0]:
            return None
    else:
        if words[0].startswith("$"):
            pos = positionals(args)
            if any(pos[k:k + 2] == ["pr", "merge"] for k in (0, 1)):
                return "<variable> pr merge"
        runs_text = (name == "awk" and any("system(" in a or "getline" in a for a in args)) or (
            name == "git" and any("alias." in a for a in args))
        if is_text_only(name) and not runs_text:
            return None

    if cmd.piped_in and reads_body_from_stdin(args):
        seen["stdin_runs"] = True
    texts = words + cmd.stdin_texts
    if name not in ("gh", "gh-factory"):
        texts.append(" ".join(words))
        check = any_form
    else:
        check = api_form
    for text in texts:
        hit = check(text)
        if hit:
            return hit
    return None


def judge(command):
    seen = {"all": [], "stdin_runs": False}
    hit = judge_text(command, seen, 0)
    if hit or not seen["stdin_runs"]:
        return hit
    # some text is executed or sent from stdin: judge everything that could have produced it
    return any_form(" ".join(" ".join(c.words + c.stdin_texts) for c in seen["all"]))


payload = json.load(sys.stdin)
if payload.get("tool_name") != "Bash":
    sys.exit(0)
command = (payload.get("tool_input") or {}).get("command") or ""
form = judge(command)
if form:
    print(json.dumps({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": (
                "direct pull request merge blocked (" + form + "): merging is not done by hand from "
                "the shell. To only read text that contains these words, use grep or cat."
            ),
        }
    }))
PYEOF

ERR_TMP="$(mktemp)"
trap 'rm -f "${ERR_TMP:?}"' EXIT

OUTPUT="$(printf '%s' "$INPUT" | timeout "${MERGE_BLOCK_PY_TIMEOUT:-4}" "$PYTHON_BIN" -I -c "$PYCODE" 2>"$ERR_TMP")"
PY_EXIT=$?

if [ "$PY_EXIT" -ne 0 ]; then
    ERR_MSG="$(tail -1 "$ERR_TMP" 2>/dev/null)"
    # the input is raw JSON here: turn escaped tabs and newlines into blanks and drop quotes
    FLAT="$(printf '%s' "$INPUT" | sed -e 's/\\[tn]/ /g' -e 's/\\"//g' -e "s/'//g")"
    FALLBACK_RE='pulls/[^/"[:space:]]+/merge([^[:alnum:]_-]|$)'
    FALLBACK_RE+='|(repos|repositories)/([^/"[:space:]]+/){1,2}merges([^[:alnum:]_-]|$)'
    FALLBACK_RE+='|mergePullRequest|enablePullRequestAutoMerge'
    FALLBACK_RE+='|gh(-factory[[:space:]]+[^[:space:]]+)?([[:space:]]+(-R|--repo)[=[:space:]]*[^[:space:]]+)*[[:space:]]+pr([[:space:]]+(-R|--repo)[=[:space:]]*[^[:space:]]+)*[[:space:]]+merge([^[:alnum:]_-]|$)'
    if [ "$MODE" = "enforce" ] && printf '%s' "$FLAT" | grep -qE "$FALLBACK_RE"; then
        log_line "FAIL-CLOSED-DENY mode=$MODE session=$SESSION_ID exit=$PY_EXIT err=$ERR_MSG"
        (bash "$NTFY_SCRIPT" "⚠️ pretooluse_merge_block.sh fail-closed: exit=$PY_EXIT err=$ERR_MSG" >/dev/null 2>&1 &) || true
        printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"direct pull request merge blocked: the merge-block hook failed internally and the call looks like a merge call"}}'
        exit 0
    fi
    log_line "FAIL-OPEN mode=$MODE session=$SESSION_ID exit=$PY_EXIT err=$ERR_MSG"
    (bash "$NTFY_SCRIPT" "⚠️ pretooluse_merge_block.sh fail-open: exit=$PY_EXIT err=$ERR_MSG" >/dev/null 2>&1 &) || true
    exit 0
fi

if [ -n "$OUTPUT" ]; then
    if [ "$MODE" = "observe" ]; then
        log_line "WOULD-DENY mode=$MODE session=$SESSION_ID reason=$OUTPUT"
        exit 0
    fi
    log_line "DENY mode=$MODE session=$SESSION_ID reason=$OUTPUT"
    printf '%s\n' "$OUTPUT"
    exit 0
fi

log_line "ALLOW mode=$MODE session=$SESSION_ID"
exit 0
