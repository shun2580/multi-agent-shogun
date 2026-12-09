#!/usr/bin/env bash
# karo_state.sh — write and verify the coordinator's state file (queue/karo_state.yaml).
#
# The coordinator agent clears its own context at the end of an order instead of leaving it to auto
# compaction. Before it does, it writes what it must not forget into this file; after the clear it reads the
# file back and checks it against the real repository state before it goes on. The file is never trusted
# on its own: the git log and the reports decide, and a difference means the file is wrong.
#
# Usage:
#   bash scripts/karo_state.sh write    write queue/karo_state.yaml from the machine-readable sources
#   bash scripts/karo_state.sh check    compare the file with the real state now; list differences
#
# Fields of the file:
#   (a) running_cmds  orders that are not closed       from queue/shogun_to_karo.yaml (id, status, close_when)
#   (b) unpushed      commits on main not on origin/main  from `git log origin/main..main`; `cmd` is hand-written
#   (c) qc            review verdict of each task of a running order  from queue/reports/ (PASS / FAIL / 未)
#   (d) promises      "I will do X later" notes          hand-written only; `check` reads them out loud
#   (e) written_at, head, origin_main                    from date and git at the time of writing
#
# `write` keeps what a person wrote: the `cmd` of a commit that is still unpushed and the whole `promises`
# list are carried over from the old file, and the old file is copied to queue/karo_state.yaml.prev first.
#
# `check` compares (a) (b) (c) and the head of (e). (d) cannot be compared, so it is only printed.
# It reads the local branch refs only: no fetch, no push, no network.
#
# Exit status: 0 = the file matches / 1 = at least one difference / 2 = usage error or unreadable state.
#
# Environment:
#   KARO_STATE_ROOT  root of the repository to read and write (default: the repository of this script).
#                    Tests point it at a throw-away git root so that the real queue/ is never touched.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${KARO_STATE_ROOT:-$(dirname "$SCRIPT_DIR")}"

usage() {
    echo "Usage: bash scripts/karo_state.sh write|check" >&2
    exit 2
}

[ $# -eq 1 ] || usage
case "$1" in
    write|check) MODE="$1" ;;
    *) usage ;;
esac

PY=""
for candidate in "$(dirname "$SCRIPT_DIR")/.venv/bin/python3" "$(command -v python3 2>/dev/null || true)"; do
    [ -n "$candidate" ] && [ -x "$candidate" ] || continue
    if "$candidate" -c 'import yaml' 2>/dev/null; then PY="$candidate"; break; fi
done
if [ -z "$PY" ]; then
    echo "karo_state: python3 with PyYAML is required" >&2
    exit 2
fi

NOW="$(date +%Y-%m-%dT%H:%M:%S)"

KS_ROOT="$ROOT" KS_NOW="$NOW" "$PY" - "$MODE" <<'PYEOF'
import glob
import os
import shutil
import subprocess
import sys

import yaml

mode = sys.argv[1]
root = os.environ["KS_ROOT"]
now = os.environ["KS_NOW"]
state_path = os.path.join(root, "queue", "karo_state.yaml")

TERMINAL = {"done", "done_with_caveat", "superseded", "cancelled", "failed"}
TERMINAL_PREFIXES = ("superseded_", "cancelled_", "failed_")
UNREVIEWED = "未"


def die(message):
    print(f"karo_state: {message}", file=sys.stderr)
    sys.exit(2)


def is_terminal(status):
    status = str(status or "").strip()
    return status in TERMINAL or status.startswith(TERMINAL_PREFIXES)


def load_yaml(path):
    with open(path, encoding="utf-8") as fh:
        return yaml.safe_load(fh)


def git(*args):
    return subprocess.run(["git", "-C", root, *args], capture_output=True, text=True)


def read_running_cmds():
    path = os.path.join(root, "queue", "shogun_to_karo.yaml")
    if not os.path.isfile(path):
        die(f"{path} not found")
    try:
        data = load_yaml(path) or {}
    except yaml.YAMLError as exc:
        die(f"{path} is not valid YAML: {exc}")
    cmds = []
    for entry in data.get("commands") or []:
        if not isinstance(entry, dict) or not entry.get("id"):
            continue
        if is_terminal(entry.get("status")):
            continue
        cmds.append({
            "id": str(entry["id"]),
            "status": str(entry.get("status") or ""),
            "close_when": " ".join(str(entry.get("close_when") or "").split()),
        })
    return cmds


def read_unpushed():
    """Commits on main that origin/main does not have (local refs only). Returns (list, origin sha or 'missing')."""
    ref = git("rev-parse", "--verify", "-q", "refs/remotes/origin/main")
    if ref.returncode != 0:
        die("refs/remotes/origin/main not found (the tracking branch is read locally; nothing is fetched)")
    log = git("log", "--format=%H%x09%s", "origin/main..main")
    if log.returncode != 0:
        die(f"git log origin/main..main failed: {log.stderr.strip()}")
    commits = []
    for line in log.stdout.splitlines():
        full, _, subject = line.partition("\t")
        commits.append({"hash": full[:7], "subject": subject})
    return commits, ref.stdout.strip()


def read_head():
    head = git("rev-parse", "HEAD")
    if head.returncode != 0:
        die(f"git rev-parse HEAD failed: {head.stderr.strip()}")
    return head.stdout.strip()


def read_qc(running_ids):
    """Verdict of every task that belongs to a running order. Returns (list, unreadable files)."""
    unreadable = []
    task_parent = {}

    for path in sorted(glob.glob(os.path.join(root, "queue", "tasks", "*.yaml"))):
        if os.path.basename(path) == "gunshi.yaml":
            continue
        try:
            task = (load_yaml(path) or {}).get("task") or {}
        except Exception:
            unreadable.append(os.path.relpath(path, root))
            continue
        if isinstance(task, dict) and task.get("task_id") and task.get("parent_cmd"):
            task_parent[str(task["task_id"])] = str(task["parent_cmd"])

    for path in sorted(glob.glob(os.path.join(root, "queue", "reports", "ashigaru*_report*.yaml"))):
        try:
            data = load_yaml(path) or {}
        except Exception:
            unreadable.append(os.path.relpath(path, root))
            continue
        if isinstance(data, dict) and data.get("task_id") and data.get("parent_cmd"):
            task_parent[str(data["task_id"])] = str(data["parent_cmd"])

    verdicts = {}
    for path in sorted(glob.glob(os.path.join(root, "queue", "reports", "gunshi_report*.yaml"))):
        try:
            data = load_yaml(path) or {}
        except Exception:
            unreadable.append(os.path.relpath(path, root))
            continue
        result = data.get("result") if isinstance(data, dict) else None
        if not isinstance(result, dict) or not result.get("ashigaru_task_id") or not result.get("qa_decision"):
            continue
        key = (str(data.get("timestamp") or ""), os.path.getmtime(path))
        task_id = str(result["ashigaru_task_id"])
        if task_id not in verdicts or key >= verdicts[task_id][0]:
            verdicts[task_id] = (key, str(result["qa_decision"]).strip().upper())

    qc = []
    for task_id, parent in sorted(task_parent.items(), key=lambda kv: (kv[1], kv[0])):
        if parent in running_ids:
            qc.append({"task": task_id, "cmd": parent, "result": verdicts.get(task_id, (None, UNREVIEWED))[1]})
    return qc, unreadable


def current_state():
    running = read_running_cmds()
    unpushed, origin_main = read_unpushed()
    qc, unreadable = read_qc({c["id"] for c in running})
    return {
        "running_cmds": running,
        "unpushed": unpushed,
        "qc": qc,
        "head": read_head(),
        "origin_main": origin_main,
    }, unreadable


HEADER = """\
# Coordinator state file. Written by `bash scripts/karo_state.sh write`, verified by `... check`.
# Not tracked by git. Never trust it on its own: the git log and the reports decide.
#   running_cmds / qc / written_at / head / origin_main : filled by the script.
#   unpushed[].cmd : write by hand which order each commit belongs to (kept by the next `write`).
#   promises       : write by hand what was promised to whom and by when (kept by the next `write`).
"""


def do_write():
    state, unreadable = current_state()
    previous = None
    if os.path.isfile(state_path):
        shutil.copyfile(state_path, state_path + ".prev")
        try:
            previous = load_yaml(state_path)
        except Exception:
            print(f"WARN: the old {os.path.relpath(state_path, root)} is not valid YAML; hand-written fields are not carried over "
                  f"(the old file is kept as {os.path.relpath(state_path, root)}.prev)", file=sys.stderr)

    carried_cmd = {}
    promises = []
    if isinstance(previous, dict):
        for item in previous.get("unpushed") or []:
            if isinstance(item, dict) and item.get("hash") and item.get("cmd"):
                carried_cmd[str(item["hash"])[:7]] = item["cmd"]
        promises = previous.get("promises") or []
        if not isinstance(promises, list):
            promises = []

    for item in state["unpushed"]:
        item["cmd"] = carried_cmd.get(item["hash"], "")

    out = {
        "written_at": now,
        "head": state["head"],
        "origin_main": state["origin_main"],
        "running_cmds": state["running_cmds"],
        "unpushed": state["unpushed"],
        "qc": state["qc"],
        "promises": promises,
    }
    os.makedirs(os.path.dirname(state_path), exist_ok=True)
    tmp = f"{state_path}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(HEADER)
        yaml.safe_dump(out, fh, allow_unicode=True, sort_keys=False, default_flow_style=False, width=100000)
    os.replace(tmp, state_path)

    for path in unreadable:
        print(f"WARN: unreadable report/task file skipped: {path}", file=sys.stderr)
    blank = sum(1 for item in out["unpushed"] if not item["cmd"])
    print(f"wrote {os.path.relpath(state_path, root)}: running_cmds={len(out['running_cmds'])} "
          f"unpushed={len(out['unpushed'])} (cmd not filled: {blank}) qc={len(out['qc'])} "
          f"promises={len(out['promises'])} head={out['head'][:7]} at {now}")


def short(text, limit=60):
    text = str(text)
    return text if len(text) <= limit else text[: limit - 1] + "…"


def keyed(items, key, label):
    result = {}
    for item in items or []:
        if not isinstance(item, dict) or not item.get(key):
            die(f"{label}: an entry without `{key}` in {os.path.relpath(state_path, root)}")
        result[str(item[key])[:7] if key == "hash" else str(item[key])] = item
    return result


def do_check():
    if not os.path.isfile(state_path):
        die(f"{os.path.relpath(state_path, root)} not found; run `bash scripts/karo_state.sh write` first")
    try:
        saved = load_yaml(state_path)
    except yaml.YAMLError as exc:
        die(f"{os.path.relpath(state_path, root)} is not valid YAML: {exc}")
    if not isinstance(saved, dict):
        die(f"{os.path.relpath(state_path, root)} is not a mapping")
    for field in ("written_at", "head", "running_cmds", "unpushed", "qc"):
        if field not in saved:
            die(f"{os.path.relpath(state_path, root)} lacks the field `{field}`")

    now_state, unreadable = current_state()
    diffs = []

    # (a) running orders
    old = keyed(saved["running_cmds"], "id", "running_cmds")
    new = {c["id"]: c for c in now_state["running_cmds"]}
    for cid in sorted(old.keys() - new.keys()):
        diffs.append(f"DIFF (a) running_cmds: {cid} is in the file but is not running now (closed or removed)")
    for cid in sorted(new.keys() - old.keys()):
        diffs.append(f"DIFF (a) running_cmds: {cid} is running now but is missing from the file")
    for cid in sorted(old.keys() & new.keys()):
        if str(old[cid].get("status") or "") != new[cid]["status"]:
            diffs.append(f"DIFF (a) running_cmds: {cid} status file={old[cid].get('status')!r} now={new[cid]['status']!r}")
        if " ".join(str(old[cid].get("close_when") or "").split()) != new[cid]["close_when"]:
            diffs.append(f"DIFF (a) running_cmds: {cid} close_when differs from the file")

    # (b) unpushed commits
    old = keyed(saved["unpushed"], "hash", "unpushed")
    new = {c["hash"]: c for c in now_state["unpushed"]}
    for h in sorted(old.keys() - new.keys()):
        diffs.append(f"DIFF (b) unpushed: {h} is in the file but is not unpushed now ({short(old[h].get('subject') or '')})")
    for h in sorted(new.keys() - old.keys()):
        diffs.append(f"DIFF (b) unpushed: {h} is unpushed now but is missing from the file ({short(new[h]['subject'])})")

    # (c) review verdicts
    old = keyed(saved["qc"], "task", "qc")
    new = {c["task"]: c for c in now_state["qc"]}
    for t in sorted(old.keys() - new.keys()):
        diffs.append(f"DIFF (c) qc: {t} is in the file but is not a task of a running order now")
    for t in sorted(new.keys() - old.keys()):
        diffs.append(f"DIFF (c) qc: {t} ({new[t]['cmd']}) is a task of a running order now but is missing from the file")
    for t in sorted(old.keys() & new.keys()):
        if str(old[t].get("result") or "") != new[t]["result"]:
            diffs.append(f"DIFF (c) qc: {t} verdict file={old[t].get('result')!r} now={new[t]['result']!r}")

    # (e) head
    if str(saved["head"]) != now_state["head"]:
        diffs.append(f"DIFF (e) head: file={str(saved['head'])[:7]} now={now_state['head'][:7]}")

    for path in unreadable:
        print(f"WARN: unreadable report/task file skipped: {path}", file=sys.stderr)

    for line in diffs:
        print(line)

    # (d) promises cannot be compared: read them out
    promises = saved.get("promises") or []
    for item in promises:
        if isinstance(item, dict):
            print(f"PROMISE to={item.get('to', '')} what={item.get('what', '')} by={item.get('by', '')}")
        else:
            print(f"PROMISE {item}")
    if not promises:
        print("PROMISE none written")
    for item in saved["unpushed"]:
        if isinstance(item, dict) and not item.get("cmd"):
            print(f"NOTE unpushed {str(item.get('hash'))[:7]} has no cmd written ({short(item.get('subject') or '')})")

    if diffs:
        print(f"MISMATCH: {len(diffs)} difference(s) between {os.path.relpath(state_path, root)} (written {saved['written_at']}) and now; "
              "trust the git log and the reports, fix the file with `write`")
        sys.exit(1)
    print(f"OK: {os.path.relpath(state_path, root)} (written {saved['written_at']}) matches the state now")


if mode == "write":
    do_write()
else:
    do_check()
PYEOF
