#!/usr/bin/env bash
# usage_gate.sh - the weekly usage notice (95%) and the gate before work is handed out (cmd_448).
#
# The weekly usage is ONE number shared by all models (the Lord's answer, factory148). The only source is
# logs/usage/rate_limits.json, which scripts/usage_capture.sh writes from the status line:
#   rate_limits.seven_day.used_percentage (0-100) and .resets_at (Unix epoch seconds), plus captured_at.
# This script never reads credentials and never touches the network.
#
# Sub-commands:
#   notify95
#       When seven_day.used_percentage >= 95 and notice95.mark does not already hold this week's resets_at,
#       tell the Lord once (scripts/ntfy.sh + scripts/lord_reports.sh append --kind=result), then write
#       resets_at into the mark. A new week has a new resets_at, so the mark lifts by itself. Two seats at the
#       same time are serialised with flock (notice95.lock). Works whatever the feature flag says.
#       If both channels fail the mark is not written, but a retry is held back for 10 minutes (notice95.fail).
#   check --kind=<L1..L6|cmd> [--id=<task or cmd id>]
#       exit 0 = pass. exit 1 = HOLD, one line on stderr:
#         HOLD: used=<%> estimate=<%> kind=<kind> resets_at=<JST ISO>
#       HOLD when used + estimate > 100. Unreadable input (no file, broken JSON, missing field, captured_at
#       older than 60 minutes) also holds:  HOLD: unreadable (<reason>) kind=<kind>.
#       exit 2 = bad arguments. The flag features.usage_gate must be `on`; otherwise it passes at once.
#   record-open  --id=<id> --kind=<kind>     add a "handed out" row to task_usage.tsv   (flag on only)
#   record-close --id=<id>                   add a "closed" row                          (flag on only)
#       Best effort: they always exit 0 and never print. Rows are skipped when the usage file is unreadable.
#   estimate --kind=<kind>                   print the estimate (%) used by `check`
#
# Estimate per kind = the largest real difference of THIS week only (close % minus open % of the same id, never
# negative; both rows must carry the same resets_at as the week now in rate_limits.json, rows without a
# resets_at are dropped), capped at default x cap (the `cap` row of the table, 2 if absent) and never below the
# default:  estimate = max(default, min(largest difference, default x cap)).  If this week has no real
# difference for that kind, the default from the table in docs/factory-design.md (between the
# usage-gate-defaults markers). Overlapping work makes a difference larger, which is the strict side; the cap
# stops one big difference (a day-long cmd holds every seat's use) from holding every cmd for the rest of the
# week. A kind that is not in the table uses the largest default.
#
# Files (all untracked): <root>/logs/usage/{rate_limits.json,notice95.mark,notice95.lock,notice95.fail,
#   task_usage.tsv,task_usage.lock}.   task_usage.tsv columns: event(open|close) id kind used resets_at epoch
# Feature flag: config/settings.yaml  features.usage_gate: off|on  (default off; a missing key is off).
#
# Environment (tests): USAGE_GATE_ROOT (repo root; default = this script's parent), USAGE_GATE_RATE_FILE,
#   USAGE_GATE_NTFY, USAGE_GATE_LORD_REPORTS, USAGE_GATE_NOW (epoch seconds).
# Paths come from this file's location, never from the current directory.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export UG_ROOT="${USAGE_GATE_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export UG_RATE_FILE="${USAGE_GATE_RATE_FILE:-$UG_ROOT/logs/usage/rate_limits.json}"
export UG_DIR="${USAGE_GATE_DIR:-$UG_ROOT/logs/usage}"
export UG_NTFY="${USAGE_GATE_NTFY:-$UG_ROOT/scripts/ntfy.sh}"
export UG_LORD_REPORTS="${USAGE_GATE_LORD_REPORTS:-$UG_ROOT/scripts/lord_reports.sh}"
export UG_DESIGN="${USAGE_GATE_DESIGN:-$UG_ROOT/docs/factory-design.md}"
SETTINGS="${USAGE_GATE_SETTINGS:-$UG_ROOT/config/settings.yaml}"

sub="${1:-}"

flag_on() {
  local v
  [ -f "$SETTINGS" ] || return 1
  v="$(awk '/^features:/ {f=1; next} f && /^[^ #\t]/ {f=0} f && /^  usage_gate:/ {print $2; exit}' "$SETTINGS" 2>/dev/null | tr -d "\"'")"
  [ "$v" = "on" ]
}

case "$sub" in
  check|record-open|record-close)
    flag_on || exit 0
    ;;
  notify95|estimate) ;;
  *)
    echo "usage: usage_gate.sh notify95 | check --kind=<kind> [--id=<id>] | record-open --id=<id> --kind=<kind> | record-close --id=<id> | estimate --kind=<kind>" >&2
    exit 2
    ;;
esac

command -v python3 >/dev/null 2>&1 || {
  # Without python the gate cannot read anything: hold on the check, stay silent elsewhere.
  if [ "$sub" = "check" ]; then echo "HOLD: unreadable (no python3)" >&2; exit 1; fi
  exit 0
}

IFS= read -r -d '' PY <<'PYEOF'
import datetime
import fcntl
import json
import os
import re
import subprocess
import sys
import time

ROOT = os.environ["UG_ROOT"]
RATE_FILE = os.environ["UG_RATE_FILE"]
DIR = os.environ["UG_DIR"]
MARK = os.path.join(DIR, "notice95.mark")
FAIL = os.path.join(DIR, "notice95.fail")
TSV = os.path.join(DIR, "task_usage.tsv")
KINDS = ("L1", "L2", "L3", "L4", "L5", "L6", "cmd")
FALLBACK_DEFAULTS = {"L1": 3, "L2": 3, "L3": 3, "L4": 5, "L5": 5, "L6": 5, "cmd": 10}
FALLBACK_CAP = 2.0
JST = datetime.timezone(datetime.timedelta(hours=9))
STALE_SECONDS = 3600


def now():
    v = os.environ.get("USAGE_GATE_NOW", "")
    try:
        return float(v) if v else time.time()
    except ValueError:
        return time.time()


class Unreadable(Exception):
    pass


def num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def read_rate(require_fresh):
    """Return (used_percentage, resets_at) of the seven-day window or raise Unreadable(reason)."""
    try:
        with open(RATE_FILE, encoding="utf-8") as f:
            d = json.load(f)
    except FileNotFoundError:
        raise Unreadable("no file")
    except Exception:
        raise Unreadable("broken JSON")
    if not isinstance(d, dict):
        raise Unreadable("broken JSON")
    w = (d.get("rate_limits") or {}).get("seven_day") if isinstance(d.get("rate_limits"), dict) else None
    if not isinstance(w, dict) or not num(w.get("used_percentage")) or not num(w.get("resets_at")):
        raise Unreadable("no seven_day field")
    if require_fresh:
        try:
            cap = datetime.datetime.fromisoformat(str(d.get("captured_at")))
            if cap.tzinfo is None:
                cap = cap.astimezone()
            age = now() - cap.timestamp()
        except Exception:
            raise Unreadable("no captured_at")
        if age > STALE_SECONDS:
            raise Unreadable("captured_at older than 60 minutes")
    return float(w["used_percentage"]), int(w["resets_at"])


def iso_jst(epoch):
    return datetime.datetime.fromtimestamp(epoch, JST).strftime("%Y-%m-%dT%H:%M+09:00")


def plain_jst(epoch):
    t = datetime.datetime.fromtimestamp(epoch, JST)
    return "%d 月 %d 日 %d:%02d" % (t.month, t.day, t.hour, t.minute)


def fmt(x):
    return "%g" % x


def defaults():
    """Return the table: the kinds, plus the key "cap" (the multiplier on the default; default 2)."""
    out = dict(FALLBACK_DEFAULTS)
    out["cap"] = FALLBACK_CAP
    try:
        with open(os.environ["UG_DESIGN"], encoding="utf-8") as f:
            text = f.read()
        m = re.search(r"<!-- usage-gate-defaults:begin -->(.*?)<!-- usage-gate-defaults:end -->", text, re.S)
        if m:
            for line in m.group(1).splitlines():
                r = re.match(r"^\|\s*(L[1-6]|cmd|cap)\s*\|\s*([0-9]+(?:\.[0-9]+)?)\s*\|", line)
                if r:
                    out[r.group(1)] = float(r.group(2))
    except Exception:
        pass
    return out


def rows():
    try:
        with open(TSV, encoding="utf-8") as f:
            for line in f:
                p = line.rstrip("\n").split("\t")
                if len(p) >= 6 and p[0] in ("open", "close"):
                    try:
                        yield p[0], p[1], p[2], float(p[3]), p[4], p[5]
                    except ValueError:
                        continue
    except OSError:
        return


def observed_max(kind, week):
    """Largest real difference for this kind in the week whose resets_at is `week`, or None."""
    opens = {}
    best = None
    for ev, tid, k, used, resets, _ts in rows():
        if ev == "open":
            opens[tid] = (k, used, resets)
        else:
            o = opens.pop(tid, None)
            if o is None or o[0] != kind:
                continue
            diff = used - o[1]
            if o[2] != week or resets != week or diff < 0:
                continue  # another week, an old row without resets_at, or a turnover between the rows: drop it
            if best is None or diff > best:
                best = diff
    return best


def estimate(kind):
    d = defaults()
    cap = d.pop("cap")
    base = d[kind] if kind in d else max(d.values())
    try:
        week = str(read_rate(False)[1])
    except Unreadable:
        return base  # this week is unknown: no row can be called this week's
    obs = observed_max(kind, week)
    if obs is None:
        return base
    return max(base, min(obs, base * cap))


def arg(name):
    pre = "--%s=" % name
    for a in sys.argv[2:]:
        if a.startswith(pre):
            return a[len(pre):]
    return ""


def append_row(event, tid, kind):
    try:
        used, resets = read_rate(True)
    except Unreadable:
        return
    os.makedirs(DIR, exist_ok=True)
    line = "\t".join((event, tid, kind or "-", fmt(used), str(resets), str(int(now())))) + "\n"
    lock = os.open(os.path.join(DIR, "task_usage.lock"), os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        fd = os.open(TSV, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
        try:
            os.write(fd, line.encode("utf-8"))
        finally:
            os.close(fd)
    finally:
        os.close(lock)


def cmd_check():
    kind = arg("kind")
    if not kind:
        sys.stderr.write("usage_gate.sh check: --kind is required\n")
        return 2
    try:
        used, resets = read_rate(True)
    except Unreadable as e:
        sys.stderr.write("HOLD: unreadable (%s) kind=%s\n" % (e, kind))
        return 1
    est = estimate(kind)
    if used + est > 100:
        sys.stderr.write("HOLD: used=%s estimate=%s kind=%s resets_at=%s\n" % (fmt(used), fmt(est), kind, iso_jst(resets)))
        return 1
    return 0


def read_text(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""


def cmd_notify95():
    try:
        used, resets = read_rate(False)
    except Unreadable:
        return 0
    if used < 95 or read_text(MARK) == str(resets):
        return 0
    os.makedirs(DIR, exist_ok=True)
    lock = os.open(os.path.join(DIR, "notice95.lock"), os.O_CREAT | os.O_RDWR, 0o644)
    try:
        deadline = time.time() + 5
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if time.time() > deadline:
                    return 0
                time.sleep(0.1)
        if read_text(MARK) == str(resets):  # the other seat already told
            return 0
        try:
            if now() - os.path.getmtime(FAIL) < 600:
                return 0
        except OSError:
            pass
        back = plain_jst(resets)
        shown = int(used)
        short = "今週の Claude の使用量が %d%% に達しました。枠は %s に戻ります。" % (shown, back)
        body = ("今週の Claude の使用量が 95%% に達しました(今は %d%%)。\n"
                "お願いはありません(なし)。\n"
                "急ぎ: 上限が近いです。枠は %s に戻ります。\n") % (shown, back)
        ok = False
        try:
            r = subprocess.run(["bash", os.environ["UG_NTFY"], short], cwd=ROOT, stdin=subprocess.DEVNULL,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
            ok = ok or r.returncode == 0
        except Exception:
            pass
        try:
            r = subprocess.run(["bash", os.environ["UG_LORD_REPORTS"], "append", "--cmd=cmd_448", "--kind=result"],
                               cwd=ROOT, input=body.encode("utf-8"), stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=60)
            ok = ok or r.returncode == 0
        except Exception:
            pass
        try:
            if ok:
                tmp = MARK + ".tmp.%d" % os.getpid()
                with open(tmp, "w", encoding="utf-8") as f:
                    f.write(str(resets) + "\n")
                os.replace(tmp, MARK)
            else:
                with open(FAIL, "w", encoding="utf-8") as f:
                    f.write(str(int(now())) + "\n")
        except OSError:
            pass
    finally:
        os.close(lock)
    return 0


def main():
    sub = sys.argv[1]
    if sub == "check":
        return cmd_check()
    if sub == "notify95":
        return cmd_notify95()
    if sub == "estimate":
        kind = arg("kind")
        if not kind:
            return 2
        print(fmt(estimate(kind)))
        return 0
    if sub == "record-open":
        tid, kind = arg("id"), arg("kind")
        if tid and kind:
            append_row("open", tid, kind)
        return 0
    if sub == "record-close":
        tid = arg("id")
        if tid:
            append_row("close", tid, "")
        return 0
    return 2


try:
    rc = main()
except Exception as e:
    if len(sys.argv) > 1 and sys.argv[1] == "check":
        sys.stderr.write("HOLD: unreadable (%s)\n" % type(e).__name__)
        rc = 1
    else:
        rc = 0
sys.exit(rc)
PYEOF

python3 -I -S -c "$PY" "$@"
rc=$?
case "$sub" in
  check|estimate) exit "$rc" ;;
  *) exit 0 ;;
esac
