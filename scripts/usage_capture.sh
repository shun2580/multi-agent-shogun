#!/usr/bin/env bash
# usage_capture.sh - keep the latest usage-limit windows that Claude Code hands to the status line.
#
# Wired as the `statusLine` command in .claude/settings.json (cmd_448).
# Official reference: https://code.claude.com/docs/en/statusline
#
# READS  (stdin): the status line JSON. Only these fields are used:
#          rate_limits.five_hour.{used_percentage,resets_at}   percent 0-100, resets_at = Unix epoch seconds
#          rate_limits.seven_day.{used_percentage,resets_at}
#          rate_limits.spend_limit.{used_percentage,resets_at,...}   (only behind a Claude apps gateway)
#          model.id, session_id
#        `rate_limits` appears only for Pro/Max/Ultra subscribers, only after the first API response of the
#        session, and each window may be absent on its own. Every other field (transcript_path, cwd,
#        workspace, cost, ...) is dropped and never written.
# WRITES: one JSON file, replaced atomically (temp file in the same dir, then rename), so ten seats
#        writing at once never leave a half-written file:
#          {"captured_at": <local ISO 8601>, "model_id": ..., "session_id": ..., "rate_limits": {...}}
#        Default path: <repo>/logs/usage/rate_limits.json (untracked). Override with USAGE_CAPTURE_FILE.
#        When the input has no usable `rate_limits` (bad JSON, empty input, no key), the file is left
#        untouched so an old value is never overwritten with an empty one.
# PRINTS: at most one short line for the status line, e.g. `5h 23% 7d 41% (resets 02-05 08:00)`;
#        nothing when there is no rate_limits.
# ALWAYS exits 0 and never touches the network: a failure here must not stop or slow a seat.

command -v python3 >/dev/null 2>&1 || exit 0

if [ -z "${USAGE_CAPTURE_FILE:-}" ]; then
  USAGE_CAPTURE_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)/logs/usage/rate_limits.json"
fi
export USAGE_CAPTURE_FILE

python3 -I -S -c '
import datetime, json, os, sys, tempfile

def main():
    try:
        data = json.loads(sys.stdin.read())
    except Exception:
        return
    if not isinstance(data, dict):
        return
    rl = data.get("rate_limits")
    if not isinstance(rl, dict) or not rl:
        return
    model = data.get("model")
    model_id = model.get("id") if isinstance(model, dict) else None
    out = {
        "captured_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
        "model_id": model_id,
        "session_id": data.get("session_id"),
        "rate_limits": rl,
    }
    dest = os.environ.get("USAGE_CAPTURE_FILE", "")
    if dest:
        try:
            d = os.path.dirname(dest) or "."
            os.makedirs(d, exist_ok=True)
            fd, tmp = tempfile.mkstemp(prefix=".rate_limits.", suffix=".tmp", dir=d)
            try:
                with os.fdopen(fd, "w") as f:
                    json.dump(out, f, ensure_ascii=False, indent=2)
                    f.write("\n")
                os.chmod(tmp, 0o644)
                os.replace(tmp, dest)
            except Exception:
                try:
                    os.unlink(tmp)
                except Exception:
                    pass
        except Exception:
            pass
    parts = []
    for key, label in (("five_hour", "5h"), ("seven_day", "7d")):
        w = rl.get(key)
        if isinstance(w, dict) and isinstance(w.get("used_percentage"), (int, float)):
            parts.append("%s %d%%" % (label, round(w["used_percentage"])))
    line = " ".join(parts)
    w7 = rl.get("seven_day")
    if line and isinstance(w7, dict) and isinstance(w7.get("resets_at"), (int, float)):
        line += " (resets %s)" % datetime.datetime.fromtimestamp(w7["resets_at"]).strftime("%m-%d %H:%M")
    if line:
        sys.stdout.write(line + "\n")

try:
    main()
except Exception:
    pass
' 2>/dev/null

exit 0
