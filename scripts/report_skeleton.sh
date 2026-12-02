#!/usr/bin/env bash
# report_skeleton.sh — 報告YAMLの骨組みを出す。timestamp は呼出時の date の実値で入る (cmd_331 件H)
#
# 目的: 報告の timestamp を手で打つと実の刻より先になる誤りが繰り返された。刻の欄を道具が date で埋め、
#       手で打つ余地を無くす。
#
# Usage:
#   bash scripts/report_skeleton.sh <agent_id> [task_id] [parent_cmd] > queue/reports/<agent_id>_report.yaml
#
# - <agent_id>   : ashigaru1〜7 | gunshi
# - task_id / parent_cmd を省くと queue/tasks/<agent_id>.yaml の task.task_id / task.parent_cmd から読む
# - 標準出力へ骨組みを出す (既存の報告を勝手に上書きせぬ)。出した後、summary 等の中身だけを埋めよ
# - 骨組みの timestamp は触らぬこと。報告を直した時は、この道具を再度走らせて刻を取り直すか
#   `date "+%Y-%m-%dT%H:%M:%S"` の出力を貼る
#
# テスト用の差し替え:
#   REPORT_SKELETON_ROOT  リポジトリルート (既定=このスクリプトの1つ上)。queue/tasks はここ基準
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${REPORT_SKELETON_ROOT:-$SCRIPT_DIR}"

die() { echo "report_skeleton.sh: ERROR: $*" >&2; exit 1; }
usage() { echo "Usage: report_skeleton.sh <ashigaru1-7|gunshi> [task_id] [parent_cmd]" >&2; }

AGENT_ID="${1:-}"
TASK_ID="${2:-}"
PARENT_CMD="${3:-}"

[ -n "$AGENT_ID" ] || { usage; die "agent_id is required"; }
case "$AGENT_ID" in
    ashigaru[1-7]|gunshi) ;;
    *) die "invalid agent_id '$AGENT_ID' (allowed: ashigaru1-7, gunshi)" ;;
esac

if [ -z "$TASK_ID" ] || [ -z "$PARENT_CMD" ]; then
    TASK_FILE="$ROOT/queue/tasks/${AGENT_ID}.yaml"
    [ -f "$TASK_FILE" ] || die "task_id/parent_cmd not given and $TASK_FILE not found"
    FROM_TASK="$(python3 - "$TASK_FILE" <<'PY'
import sys
import yaml
with open(sys.argv[1], encoding="utf-8") as f:
    doc = yaml.safe_load(f)
t = (doc or {}).get("task") or {}
print(str(t.get("task_id") or "").strip())
print(str(t.get("parent_cmd") or "").strip())
PY
)" || die "cannot read $TASK_FILE"
    [ -n "$TASK_ID" ] || TASK_ID="$(printf '%s\n' "$FROM_TASK" | sed -n '1p')"
    [ -n "$PARENT_CMD" ] || PARENT_CMD="$(printf '%s\n' "$FROM_TASK" | sed -n '2p')"
fi
[ -n "$TASK_ID" ] || die "task_id is empty"
[ -n "$PARENT_CMD" ] || die "parent_cmd is empty"

TS="$(date '+%Y-%m-%dT%H:%M:%S')"

if [ "$AGENT_ID" = "gunshi" ]; then
    cat <<EOF
worker_id: gunshi
task_id: $TASK_ID
parent_cmd: $PARENT_CMD
timestamp: "$TS"   # report_skeleton.sh が date で入れた値。手で打ち直さぬ
status: done  # done | failed | blocked
result:
  type: quality_check  # quality_check | strategy | analysis | design | evaluation | decomposition
  summary: ""
skill_candidate:
  found: false  # MANDATORY — true/false
files_modified: []
EOF
else
    cat <<EOF
worker_id: $AGENT_ID
task_id: $TASK_ID
parent_cmd: $PARENT_CMD
timestamp: "$TS"   # report_skeleton.sh が date で入れた値。手で打ち直さぬ
status: done  # done | failed | blocked
result:
  summary: ""
  files_modified: []
  notes: ""
skill_candidate:
  found: false  # MANDATORY — true/false
EOF
fi
