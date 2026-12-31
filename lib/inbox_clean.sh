#!/usr/bin/env bash
# inbox_clean.sh — empty the agent inboxes of a clean start (shutsujin_departure.sh --clean), keeping a copy (cmd_556).
# Function definitions only: sourcing has no effect.
#
# clean_inboxes <queue dir> <agent>...
#   An inbox that holds anything (read or unread) is first copied to <queue dir>/archive/inbox_<agent>_<time>_clean.yaml,
#   then emptied. The shogun's inbox keeps one kind of message: the lord's that are not read yet (from: lord). A copy
#   in the archive counts as delivered for the Slack side, so an emptied one would never be read. When that inbox cannot
#   be read, or the locks are not held while the lord's messages wait, it is left as it is. Copy and reset are made under the two locks of scripts/inbox_write.sh (<file>.lock.d, then flock on
#   <file>.lock), so that a message of a listener that is still running cannot fall between the two. One inbox is locked
#   at a time. An inbox that cannot be copied is left as it is. When the locks cannot be taken within
#   INBOX_CLEAN_LOCK_TIMEOUT seconds (a lock left behind by a seat this departure has just ended), copy and reset are
#   made anyway and this is said. Always returns 0: a departure goes on.
#   INBOX_CLEAN_PYTHON (needs PyYAML) replaces <repository>/.venv/bin/python3.

clean_inboxes() {
    local queue="$1" stamp agent
    shift
    stamp="$(date '+%Y%m%d%H%M%S')"
    for agent in "$@"; do
        _clean_one_inbox "$queue" "$agent" "$stamp" || true
    done
    return 0
}

# The shogun's inbox, under the locks. 0 = nothing of the lord's is waiting, the caller empties it.
# Anything else = the caller leaves it alone: it was rewritten here, or it stays as it was.
_clean_keep_lord() { # <inbox file> <1 when the locks are held>
    local python="${INBOX_CLEAN_PYTHON:-}"
    if [ -z "$python" ]; then
        python="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.venv/bin/python3"
        [ -x "$python" ] || python=python3
    fi
    "$python" -I - "$1" "$2" <<'PY'
import os
import sys
import tempfile

path, locked = sys.argv[1], sys.argv[2]


def leave(why):
    print("  └─ shogun の inbox は%s。空にしない" % why)
    sys.exit(1)


try:
    import yaml
    real = os.path.realpath(path)
    with open(real, encoding="utf-8") as f:
        data = yaml.safe_load(f)
    data = {} if data is None else data
    messages = data.get("messages") or []
    if not isinstance(messages, list) or not all(isinstance(m, dict) for m in messages):
        raise ValueError("shape")
except Exception:
    leave("読めないか、壊れている")

keep = [m for m in messages if m.get("from") == "lord" and not m.get("read", False)]
if not keep:
    sys.exit(0)
if not locked:
    leave("錠が取れず、殿の未読 %d 件が在る" % len(keep))
try:
    data["messages"] = keep
    handle, temporary = tempfile.mkstemp(dir=os.path.dirname(real), suffix=".tmp")
    with os.fdopen(handle, "w", encoding="utf-8") as f:
        yaml.safe_dump(data, f, allow_unicode=True, sort_keys=False, default_flow_style=False, indent=2)
    os.chmod(temporary, os.stat(real).st_mode & 0o777)
    os.replace(temporary, real)
except Exception:
    leave("書き直せない")
print("  └─ shogun の inbox に殿の未読 %d 件を残した(控えにも在る)" % len(keep))
sys.exit(1)
PY
}

_clean_one_inbox() { # <queue dir> <agent> <time>
    local queue="$1" agent="$2" stamp="$3"
    local file="$queue/inbox/$agent.yaml" wait="${INBOX_CLEAN_LOCK_TIMEOUT:-5}" held="" i=0
    local lock="$queue/inbox/$agent.yaml.lock"

    [[ "$wait" =~ ^[0-9]+$ ]] || wait=5
    while :; do
        if mkdir "$lock.d" 2>/dev/null; then held=1; break; fi
        [ "$i" -lt $((wait * 10)) ] || break
        sleep 0.1
        i=$((i + 1))
    done

    (
        locked="$held"
        if command -v flock >/dev/null 2>&1; then
            exec 200>>"$lock"
            flock -w "$wait" 200 || locked=""
        fi
        [ -n "$locked" ] || echo "  └─ ${agent} の inbox の錠が取れないまま、控えてから空にする"

        # anything but blank lines and an empty message list
        if [ -f "$file" ] && grep -qvE '^(messages:([[:space:]]*\[\])?)?[[:space:]]*$' "$file"; then
            dest="$queue/archive/inbox_${agent}_${stamp}_clean.yaml"
            n=1
            while [ -e "$dest" ]; do n=$((n + 1)); dest="$queue/archive/inbox_${agent}_${stamp}_clean_$n.yaml"; done
            if ! { mkdir -p "$queue/archive" && cp "$file" "$dest"; }; then
                echo "  └─ ${agent} の inbox を控えられないので、空にしない"
                exit 0
            fi
            unread="$(grep -cE '(^|[{,[:space:]])read: false([,}[:space:]]|$)' "$dest" || true)"
            echo "  └─ ${agent} の inbox を控えた(未読 ${unread} 件): $dest"
            if [ "$agent" = shogun ]; then
                _clean_keep_lord "$file" "$locked" || exit 0
            fi
        fi
        echo "messages:" > "$file"
    )

    [ -z "$held" ] || rmdir "$lock.d" 2>/dev/null || true
}
