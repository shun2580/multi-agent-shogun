#!/usr/bin/env bash
# PreToolUse / PostToolUse(Read) hook: after compaction or /clear, a command seat must read its own
# instruction file to the last line before any other tool call goes through (cmd_526).
#
#   pre   PreToolUse (no matcher). While the mark of the seat exists, deny every call except: Read of
#         instructions/<seat>.md, Read of memory/MEMORY.md and the identity check command.
#   post  PostToolUse(Read). Add up the line ranges the Read of the instruction file returned, and
#         remove the mark once every line has been returned.
#   mark  Called by scripts/session_start_hook.sh with its own hook input (source compact or clear).
#         Places the mark for a seat named in the flag.
#
# Flag: features.reread_guard in config/settings.yaml. `off` or a comma list of karo, gunshi, shogun.
# A missing, empty, unreadable or unknown value means off. env REREAD_GUARD wins over the file.
# Turning it off lets the next call through, even with a mark left behind.
# Marks: logs/reread_guard/<seat>.json (env REREAD_GUARD_DIR). Log: the same path plus ".log".
#
# This only ever denies or stays silent: it never answers allow or ask. It always exits 0, so that a
# broken hook cannot stop a seat (exit 2 would block the call). Every failure lets the call through.
set -u

MODE="${1:-}"
case "$MODE" in
    pre|post|mark) ;;
    *) exit 0 ;;
esac

# End early without a word. The hook input is still drained: a writer must not get a broken pipe.
# exec, so that this costs one program and no extra process.
finish() {
    [ -t 0 ] || exec cat > /dev/null 2>&1
    exit 0
}

# No external command up to the flag check: this runs on every tool call of every seat.
SELF="${BASH_SOURCE[0]}"
case "$SELF" in
    */*) ROOT="${SELF%/*}/.." ;;
    *) ROOT=".." ;;
esac

SEATS=""
read_flag() {
    local raw="" line indent="" in_features=0 found=0 seat='(karo|gunshi|shogun)'
    if [ -n "${REREAD_GUARD+x}" ]; then
        raw="$REREAD_GUARD"
    else
        local settings="$ROOT/config/settings.yaml"
        [ -f "$settings" ] && [ -r "$settings" ] || return 0
        while IFS= read -r line || [ -n "$line" ]; do
            # Outside the features block only its opening line matters: skip the rest cheaply.
            if [ "$in_features" = 0 ]; then
                case "$line" in
                    features:*) ;;
                    *) continue ;;
                esac
            fi
            line="${line%$'\r'}"
            [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
            if [[ $line =~ ^[^[:space:]] ]]; then
                in_features=0
                indent=""
                [[ $line =~ ^features:[[:space:]]*(#.*)?$ ]] && in_features=1
                continue
            fi
            [ "$in_features" = 1 ] || continue
            [[ $line =~ ^([[:space:]]+) ]]
            [ -n "$indent" ] || indent="${BASH_REMATCH[1]}"
            [ "${BASH_REMATCH[1]}" = "$indent" ] || continue
            if [[ $line =~ ^[[:space:]]+reread_guard:([[:space:]].*)?$ ]]; then
                raw="${BASH_REMATCH[1]}"
                found=$((found + 1))
            fi
        done < "$settings"
        [ "$found" = 1 ] || return 0
        raw="${raw%%[[:space:]]#*}"
        raw="${raw#"${raw%%[![:space:]]*}"}"
        raw="${raw%"${raw##*[![:space:]]}"}"
        case "$raw" in
            \"*\") raw="${raw#\"}"; raw="${raw%\"}" ;;
            \'*\') raw="${raw#\'}"; raw="${raw%\'}" ;;
        esac
    fi
    [[ $raw =~ ^[[:space:]]*$seat([[:space:]]*,[[:space:]]*$seat)*[[:space:]]*$ ]] || return 0
    SEATS=",${raw//[[:space:]]/},"
}

read_flag
[ -n "$SEATS" ] || finish

MARK_DIR="${REREAD_GUARD_DIR:-$ROOT/logs/reread_guard}"
LOG_FILE="$MARK_DIR.log"

log_line() {
    mkdir -p "${LOG_FILE%/*}" 2>/dev/null
    echo "[$(date -Iseconds)] $*" >> "$LOG_FILE" 2>/dev/null
}

# With no mark at all there is nothing to do: skip tmux and python.
if [ "$MODE" != mark ]; then
    set -- "$MARK_DIR"/*.json
    [ -e "$1" ] || finish
fi

[ -n "${TMUX_PANE:-}" ] || finish
if ! SEAT=$(timeout 1 tmux display-message -t "$TMUX_PANE" -p '#{@agent_id}' 2>/dev/null); then
    log_line "fail-open mode=$MODE: tmux did not answer"
    finish
fi
case "$SEATS" in
    *",$SEAT,"*) ;;
    *) finish ;;
esac
MARK="$MARK_DIR/$SEAT.json"
[ "$MODE" = mark ] || [ -e "$MARK" ] || finish

read -r -d '' PYCODE <<'PYEOF'
import fcntl
import json
import os
import sys
import time

MAX_DENIES = 5
CHUNK = 500
IDENTITY = """tmux display-message -t "$TMUX_PANE" -p '#{@agent_id}'"""

mode, seat, mark_path, log_path, root = sys.argv[1:6]
root = os.path.abspath(root)
instructions = os.path.join(root, "instructions", seat + ".md")


def note(text):
    try:
        os.makedirs(os.path.dirname(log_path), exist_ok=True)
        with open(log_path, "a", encoding="utf-8") as log:
            log.write("[%s] seat=%s mode=%s %s\n" % (time.strftime("%Y-%m-%dT%H:%M:%S%z"), seat, mode, text))
    except OSError:
        pass


def done():
    sys.exit(0)


def save(mark):
    tmp = mark_path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as out:
        json.dump(mark, out)
    os.replace(tmp, mark_path)


def drop():
    try:
        os.remove(mark_path)
    except FileNotFoundError:
        pass


def is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def disk_lines():
    with open(instructions, "rb") as src:
        data = src.read()
    lines = data.count(b"\n")
    if data and not data.endswith(b"\n"):
        lines += 1
    return lines, data


def needed_lines(total):
    """Read counts the empty string after a trailing newline as one more line; that one is not needed."""
    lines, data = disk_lines()
    if data.endswith(b"\n") and total == lines + 1:
        return lines
    return total


def merge(ranges):
    merged = []
    for first, last in sorted(ranges):
        if merged and first <= merged[-1][1] + 1:
            merged[-1][1] = max(merged[-1][1], last)
        else:
            merged.append([first, last])
    return merged


def gaps(ranges, needed):
    missing = []
    next_line = 1
    for first, last in merge(ranges):
        if first > next_line:
            missing.append((next_line, min(first - 1, needed)))
        next_line = max(next_line, last + 1)
    if next_line <= needed:
        missing.append((next_line, needed))
    return [(a, b) for a, b in missing if a <= b]


try:
    data = json.load(sys.stdin)
except ValueError:
    data = None
if not isinstance(data, dict):
    note("fail-open: hook input is not a JSON object")
    done()
if data.get("agent_id"):
    done()
session = data.get("session_id")
if not isinstance(session, str) or not session:
    note("fail-open: hook input has no session_id")
    done()
if mode == "mark":
    if data.get("source") not in ("compact", "clear"):
        done()
else:
    tool = data.get("tool_name")
    tool_input = data.get("tool_input")
    if not isinstance(tool, str) or not isinstance(tool_input, dict):
        note("fail-open: unexpected hook input shape")
        done()

os.makedirs(os.path.dirname(mark_path), exist_ok=True)
lock = open(mark_path + ".lock", "a")
for attempt in range(100):
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        break
    except BlockingIOError:
        time.sleep(0.01)
else:
    note("fail-open: the mark stayed locked")
    done()

if mode == "mark":
    save({"session_id": session, "source": data["source"], "denies": 0, "total": None, "ranges": []})
    note("mark placed source=%s" % data["source"])
    done()

if not os.path.exists(mark_path):
    done()
try:
    with open(mark_path, encoding="utf-8") as src:
        mark = json.load(src)
    ok = (
        isinstance(mark, dict)
        and isinstance(mark.get("session_id"), str)
        and is_int(mark.get("denies"))
        and (mark.get("total") is None or is_int(mark.get("total")))
        and isinstance(mark.get("ranges"), list)
        and all(isinstance(r, list) and len(r) == 2 and all(map(is_int, r)) for r in mark["ranges"])
        and isinstance(mark.get("other_sessions", []), list)
    )
except (OSError, ValueError):
    ok = False
if not ok:
    note("fail-open: broken mark, removed")
    drop()
    done()

if mark["session_id"] != session:
    # Keep the mark (another claude in the same pane must not remove it) and log each session once.
    others = mark.setdefault("other_sessions", [])
    if session not in others:
        others.append(session)
        save(mark)
        note("fail-open: the mark belongs to another session")
    done()

file_path = tool_input.get("file_path")
target = None
if tool == "Read" and isinstance(file_path, str):
    target = os.path.realpath(os.path.join(data.get("cwd") or root, file_path))
reads_instructions = target == os.path.realpath(instructions)

if not os.path.isfile(instructions):
    note("fail-open: no instruction file, mark removed")
    drop()
    done()

if mode == "post":
    if not reads_instructions:
        done()
    response = data.get("tool_response")
    result = response.get("file") if isinstance(response, dict) and response.get("type") == "text" else None
    if not (
        isinstance(result, dict)
        and all(is_int(result.get(k)) for k in ("startLine", "numLines", "totalLines"))
        and result["startLine"] >= 1
        and result["numLines"] >= 0
        and result["totalLines"] >= 1
    ):
        note("fail-open: unexpected Read result shape, mark removed")
        drop()
        done()
    total = result["totalLines"]
    if mark["total"] != total:
        mark["total"] = total
        mark["ranges"] = []
    if result["numLines"]:
        mark["ranges"] = merge(mark["ranges"] + [[result["startLine"], result["startLine"] + result["numLines"] - 1]])
    if not gaps(mark["ranges"], needed_lines(total)):
        note("all lines read, mark removed")
        drop()
    else:
        save(mark)
    done()

if reads_instructions:
    done()
if target is not None and target == os.path.realpath(os.path.join(root, "memory", "MEMORY.md")):
    done()
command = tool_input.get("command")
if tool == "Bash" and isinstance(command, str) and command.strip() == IDENTITY:
    done()

name = "instructions/%s.md" % seat
if mark["denies"] >= MAX_DENIES:
    note("released after %d denials, mark removed tool=%s" % (MAX_DENIES, tool))
    drop()
    line = "reread_guard: %s を読み終えぬまま %d 回拒んだゆえ通す。%s を最後の行まで Read せよ。" % (name, MAX_DENIES, name)
    print(json.dumps({
        "systemMessage": line,
        "hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": line},
    }, ensure_ascii=False))
    done()

needed = needed_lines(mark["total"]) if mark["total"] is not None else disk_lines()[0]
missing = gaps(mark["ranges"], needed) or [(1, needed)]
first, last = missing[0]
mark["denies"] += 1
save(mark)
note("deny %d/%d tool=%s" % (mark["denies"], MAX_DENIES, tool))
reason = (
    "読み直しがまだゆえ、この呼びは止めた(reread_guard・%d/%d 回目)。compaction か /clear の後は %s を最後の行まで Read してから続けよ。"
    "次に打つ呼び: Read file_path=\"%s\" offset=%d limit=%d(残りの行: %s)。大きすぎると返ったら limit を小さくして続けよ。"
    "身元の確かめの 1 文と memory/MEMORY.md の Read は通る。戻し方: config/settings.yaml の features.reread_guard を off にする。"
) % (
    mark["denies"], MAX_DENIES, name, instructions, first, min(last - first + 1, CHUNK),
    ", ".join("%d-%d" % gap for gap in missing),
)
print(json.dumps({
    "hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason,
    }
}, ensure_ascii=False))
PYEOF

if ! INPUT=$(timeout 1 cat 2>/dev/null); then
    log_line "fail-open seat=$SEAT mode=$MODE: no hook input in time"
    exit 0
fi
OUTPUT=$(printf '%s' "$INPUT" | PYTHONIOENCODING=utf-8 timeout 2 python3 -c "$PYCODE" "$MODE" "$SEAT" "$MARK" "$LOG_FILE" "$ROOT" 2>/dev/null)
RC=$?
if [ "$RC" -ne 0 ]; then
    log_line "fail-open seat=$SEAT mode=$MODE: python exit $RC"
    exit 0
fi
[ -z "$OUTPUT" ] || printf '%s\n' "$OUTPUT"
exit 0
