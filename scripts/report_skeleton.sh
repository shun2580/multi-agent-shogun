#!/usr/bin/env bash
# report_skeleton.sh — 報告YAMLの骨組みを出す。timestamp は呼出時の date の実値で入る (cmd_331 件H)
#
# 目的: 報告の timestamp を手で打つと実の刻より先になる誤りが繰り返された。刻の欄を道具が date で埋め、
#       手で打つ余地を無くす。
#
# Usage:
#   bash scripts/report_skeleton.sh <agent_id> [task_id] [parent_cmd] > queue/reports/<agent_id>_report.yaml
#   bash scripts/report_skeleton.sh --md <agent_id> [task_id] [title] > queue/reports/<name>.md   (md の報告の頭。cmd_336)
#
# - --md          : markdown の報告の頭(題名・担当・刻の 3 行)を出す。刻の行は date の実値。
#                   md の報告は書式が自由で、刻を手で打つ余地が残っていたため、この道具で頭だけを作る。
#                   --md では karo も agent_id に使える(家老の最終報告など)。task_id を省くと、karo 以外は
#                   queue/tasks/<agent_id>.yaml から読む。karo で省くと「task:」を出さず担当だけにする。
#                   gunshi も、task が idle 等で task_id が空なら止めず、同じく担当だけにする(足軽は止める)。
#                   title を省くと「<題名を書く>」の穴を出す。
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
usage() { echo "Usage: report_skeleton.sh <ashigaru1-7|gunshi> [task_id] [parent_cmd] | --md <ashigaru1-7|gunshi|karo> [task_id] [title]" >&2; }

MD=0
if [ "${1:-}" = "--md" ]; then
    MD=1
    shift
fi

AGENT_ID="${1:-}"
TASK_ID="${2:-}"
PARENT_CMD="${3:-}"
TITLE=""
if [ "$MD" = 1 ]; then
    # md の形: <agent_id> [task_id] [title]。3 つ目は parent_cmd でなく題名
    TITLE="$PARENT_CMD"
    PARENT_CMD=""
fi

[ -n "$AGENT_ID" ] || { usage; die "agent_id is required"; }
case "$AGENT_ID" in
    ashigaru[1-7]|gunshi) ;;
    karo) [ "$MD" = 1 ] || die "invalid agent_id '$AGENT_ID' (karo is allowed only with --md)" ;;
    *) die "invalid agent_id '$AGENT_ID' (allowed: ashigaru1-7, gunshi; karo with --md)" ;;
esac

if [ "$MD" = 1 ]; then
    if [ -z "$TASK_ID" ] && [ "$AGENT_ID" != "karo" ]; then
        TASK_FILE="$ROOT/queue/tasks/${AGENT_ID}.yaml"
        [ -f "$TASK_FILE" ] || die "task_id not given and $TASK_FILE not found"
        TASK_ID="$(python3 - "$TASK_FILE" <<'PY'
import sys
import yaml
with open(sys.argv[1], encoding="utf-8") as f:
    doc = yaml.safe_load(f)
t = (doc or {}).get("task") or {}
print(str(t.get("task_id") or "").strip())
PY
)" || die "cannot read $TASK_FILE"
        # 軍師は task を持たずに md の報告を書くことがある(task が idle で task_id が空)。家老と同じく止めず、
        # 「task:」を出さず担当だけにする。足軽は task を持つ前提ゆえ従来どおり止める。
        [ -n "$TASK_ID" ] || [ "$AGENT_ID" = "gunshi" ] || die "task_id is empty"
    fi
    TS="$(date '+%Y-%m-%dT%H:%M:%S')"
    printf '# %s\n\n' "${TITLE:-<題名を書く>}"
    if [ -n "$TASK_ID" ]; then
        printf -- '- task: %s / 担当: %s\n' "$TASK_ID" "$AGENT_ID"
    else
        printf -- '- 担当: %s\n' "$AGENT_ID"
    fi
    printf -- '- 刻: %s(report_skeleton.sh --md が date で入れた値。手で打たぬ)\n' "$TS"
    exit 0
fi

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
