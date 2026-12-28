#!/usr/bin/env bash
# dispatch.sh — task YAMLの書込とinbox通知を1コマンドで行う（家老の配信手順の一本化 / cmd_210 E-1）
#
# Usage:
#   bash scripts/dispatch.sh <agent_id> [--cmd_id=<id>] [--task_id=<id>] [--type=<inbox type>] [--message="<本文>"] <<'EOF'
#   task:
#     task_id: ...
#     ...
#   EOF
#
# - <agent_id>: ashigaru1〜7 | gunshi
# - 標準入力 = task YAML本体。書込先は queue/tasks/<agent_id>.yaml
# - 順序は「task YAML書込 → inbox通知」固定（逆順だとwatcherが前タスクのYAMLを足軽に読ませる）
# - 書込前に入力検証（空/YAML構文/トップレベルtask:マップ+task_id/--task_id一致）。違反は何も書かず exit 1
# - 書込は同ディレクトリの一時ファイル→mv で原子的
# - task_id が「英字+2 以上の数」で終わる(例 subtask_541r2)のに redo_of が無い時は、stderr へ注意を1行出す(cmd_541)。
#   止めず・書き換えもしない。作業 1 件ごとの片づけは末の数を読まず、redo_of と軍師の supersedes だけで前の物を済みと見る
# - inbox_write.sh が失敗したら exit 非0 + 「YAMLは書込済みだが通知失敗」をstderrに明示（サイレント片側成功を許さない）
# - 送信元(from)は karo 固定。scripts/inbox_write.sh は無改変で呼ぶ
# - 週の使用量の関門(cmd_448): task YAML を書く前に scripts/usage_gate.sh check --kind=<task の bloom_level> を通す。
#   止まれば task YAML も inbox も書かず、HOLD の1行を stderr へ出して exit 3(他の失敗は 1・2)。通れば書いた後に
#   配った時の記録(record-open)を足す。旗 features.usage_gate が off(既定)の時は関門も記録も何もせず通す。
# >>> night_stop
# - 夜の配り止め(cmd_541・lib/night_stop.sh): 旗 features.night_stop が on の時だけ、夜の詰め直しの前の配りを止める。
#   止めた時は task YAML も inbox も書かず exit 4。要る夜の 0:00〜2:00 は task の est_minutes(分)を読み、2:00 を
#   超える物(欄が無ければ 1:00 から)を止める。2:00〜5:15 は全部止める。--urgent=<種類>:<訳> で通せる(inbox_write.sh へも
#   渡す)。lib が無い・壊れている時は配る。刻は NS_NOW(epoch 秒)で差し替えられる(試験用)
# <<< night_stop
# - task.timestamp は常に date の実値で書く(cmd_331 件H)。無ければ task の末尾へ足し、手で入れた値(仮・先の刻を含む)は
#   date の値で置き換えて stderr に旧値を1行知らせる(止めはせぬ)。task の他の行は不変。刻を手で打つ余地を無くすための措置
# - 全ての task に効く決まり(instructions/common/task_common.txt)を task.common_rules として task の末に書き足す(cmd_541)。
#   家老が同じ鍵を書いていれば道具の字で置き換える。file が読めぬ・空・書き足すと YAML の読みが変わる時は、
#   警告を 1 行出して書き足さず配る(配りは止めぬ)
#
# テスト用の差し替え:
#   DISPATCH_ROOT  リポジトリルート（既定=このスクリプトの1つ上）。queue/tasks はここ基準
#   INBOX_WRITE    inbox_write.sh のパス（既定=$DISPATCH_ROOT/scripts/inbox_write.sh）
#   USAGE_GATE     usage_gate.sh のパス（既定=$DISPATCH_ROOT/scripts/usage_gate.sh。無ければ関門は何もせず通す）
#   (timestamp は呼出時の date を使う。試験は呼出の前後の date で挟んで検める)

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${DISPATCH_ROOT:-$SCRIPT_DIR}"
INBOX_WRITE="${INBOX_WRITE:-$ROOT/scripts/inbox_write.sh}"
USAGE_GATE="${USAGE_GATE:-$ROOT/scripts/usage_gate.sh}"
PYTHON="${DISPATCH_PYTHON:-}"
if [ -z "$PYTHON" ]; then
    if [ -x "$ROOT/.venv/bin/python3" ]; then
        PYTHON="$ROOT/.venv/bin/python3"
    else
        PYTHON="python3"
    fi
fi

DEFAULT_MESSAGE="タスクYAMLを読んで作業開始せよ。"
FROM="karo"

die() {
    echo "[dispatch] ERROR: $*" >&2
    exit 1
}

usage() {
    echo "Usage: dispatch.sh <agent_id> [--cmd_id=<id>] [--task_id=<id>] [--type=<inbox type>] [--message=\"<本文>\"] < task.yaml" >&2
}

AGENT_ID=""
ARG_CMD_ID=""
ARG_TASK_ID=""
MSG_TYPE="task_assigned"
MESSAGE="$DEFAULT_MESSAGE"
URGENT=""  # night_stop

for arg in "$@"; do
    case "$arg" in
        --cmd_id=*) ARG_CMD_ID="${arg#--cmd_id=}" ;;
        --task_id=*) ARG_TASK_ID="${arg#--task_id=}" ;;
        --type=*) MSG_TYPE="${arg#--type=}" ;;
        --message=*) MESSAGE="${arg#--message=}" ;;
        --urgent=*) URGENT="${arg#--urgent=}" ;;  # night_stop
        -h|--help) usage; exit 0 ;;
        --*) usage; die "unknown option: $arg" ;;
        *)
            if [ -n "$AGENT_ID" ]; then
                usage
                die "unexpected extra argument: $arg"
            fi
            AGENT_ID="$arg"
            ;;
    esac
done

if [ -z "$AGENT_ID" ]; then
    usage
    die "agent_id is required"
fi

case "$AGENT_ID" in
    ashigaru[1-7]|gunshi) ;;
    *) die "invalid agent_id '$AGENT_ID' (allowed: ashigaru1-7, gunshi)" ;;
esac

[ -n "$MSG_TYPE" ] || die "--type must not be empty"
[ -n "$MESSAGE" ] || die "--message must not be empty"
# inbox_write.sh は本文を python の '''...''' に直埋めするため ''' を含むと3回失敗する
case "$MESSAGE" in
    *"'''"*) die "--message must not contain ''' (inbox_write.sh embeds it in a python literal)" ;;
esac

TASKS_DIR="$ROOT/queue/tasks"
TARGET="$TASKS_DIR/${AGENT_ID}.yaml"
mkdir -p "$TASKS_DIR" || die "cannot create $TASKS_DIR"

TMP_FILE="$(mktemp "$TASKS_DIR/.dispatch.${AGENT_ID}.XXXXXX")" || die "cannot create temp file in $TASKS_DIR"
cleanup() { rm -f "$TMP_FILE"; }
trap cleanup EXIT

# 標準入力を一時ファイルへ（検証と書込で同一内容を使う）
cat > "$TMP_FILE" || die "failed to read stdin"

if ! grep -q '[^[:space:]]' "$TMP_FILE"; then
    die "stdin is empty (task YAML required); nothing written"
fi

# 検証: YAML構文 / トップレベル task: マップ / task_id。stdoutに task_id と parent_cmd を1行ずつ返す
VALIDATE_OUT="$("$PYTHON" - "$TMP_FILE" <<'PY'
import re
import sys
import yaml

path = sys.argv[1]
try:
    with open(path, encoding="utf-8") as f:
        doc = yaml.safe_load(f)
except Exception as e:
    print("invalid YAML syntax: %s" % str(e).replace("\n", " "), file=sys.stderr)
    sys.exit(2)
if not isinstance(doc, dict) or not isinstance(doc.get("task"), dict):
    print("top level must be a 'task:' mapping", file=sys.stderr)
    sys.exit(3)
task = doc["task"]
tid = task.get("task_id")
if tid is None or str(tid).strip() == "":
    print("task.task_id is missing", file=sys.stderr)
    sys.exit(4)
suffix = re.search(r"[A-Za-z]([0-9]+)\Z", str(tid).strip())
if suffix and int(suffix.group(1)) >= 2 and not str(task.get("redo_of") or "").strip():
    print("[dispatch] NOTE: task_id '%s' has no redo_of; if it replaces an earlier task, add redo_of "
          "(the cleanup does not read the trailing number)" % str(tid).strip(), file=sys.stderr)
pc = task.get("parent_cmd")
print(str(tid).strip())
print("" if pc is None else str(pc).strip())
bl = task.get("bloom_level")
print("" if bl is None else str(bl).strip())
# >>> night_stop
em = task.get("est_minutes")
print("" if em is None else str(em).strip())
# <<< night_stop
PY
)" || die "task YAML validation failed (see above); nothing written"

# task.timestamp を date の実値で埋める(cmd_331 件H)。手で打った刻は先の刻になる誤りが繰り返されたため、道具が書く。
# 検証を通った YAML だけが対象。task が flow 形式などで行を特定できぬ時は警告して素通し(配信は止めぬ)。
STAMP_TS="$(date '+%Y-%m-%dT%H:%M:%S')"
STAMP_NOTE="$("$PYTHON" - "$TMP_FILE" "$STAMP_TS" <<'PY'
import sys
import yaml

path, ts = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    text = f.read()
root = yaml.compose(text)
task = None
for k, v in root.value:
    if k.value == "task":
        task = v
if task is None or task.flow_style or not task.value:
    print("WARN: task is not a block mapping; timestamp not stamped")
    sys.exit(0)
lines = text.splitlines(keepends=True)
indent = task.value[0][0].start_mark.column
new = " " * indent + 'timestamp: "%s"\n' % ts
old_pair = None
for k, v in task.value:
    if k.value == "timestamp":
        old_pair = (k, v)
if old_pair is not None:
    k, v = old_pair
    first = k.start_mark.line
    last = v.end_mark.line
    if v.end_mark.column == 0 and last > first:
        last -= 1
    old = "" if v.value is None else str(v.value)
    lines[first:last + 1] = [new]
    print("REPLACED:%s" % old)
else:
    v = task.value[-1][1]
    pos = v.end_mark.line if (v.end_mark.column == 0 and v.end_mark.line > task.value[-1][0].start_mark.line) else v.end_mark.line + 1
    if pos > len(lines):
        pos = len(lines)
    if pos > 0 and not lines[pos - 1].endswith("\n"):
        lines[pos - 1] += "\n"
    lines.insert(pos, new)
    print("ADDED")
with open(path, "w", encoding="utf-8") as f:
    f.write("".join(lines))
PY
)" || die "timestamp stamping failed; nothing written"
case "$STAMP_NOTE" in
    REPLACED:*)
        OLD_TS="${STAMP_NOTE#REPLACED:}"
        if [ "$OLD_TS" != "$STAMP_TS" ]; then
            echo "[dispatch] NOTE: task.timestamp '$OLD_TS' replaced by date value '$STAMP_TS' (do not type timestamps by hand)" >&2
        fi
        ;;
    WARN:*) echo "[dispatch] $STAMP_NOTE" >&2 ;;
esac

# 全ての task に効く決まりを task の末に書き足す(cmd_541)。書き足した後の YAML を読み直し、common_rules の他が
# 1 つも変わらぬ時だけ書く。どの失敗も配りは止めぬ。
"$PYTHON" - "$TMP_FILE" "$ROOT/instructions/common/task_common.txt" <<'PY' \
    || echo "[dispatch] WARN: common rules not added (unexpected error)" >&2
import sys
import yaml

path, rules_path = sys.argv[1], sys.argv[2]


def skip(why):
    print("[dispatch] WARN: common rules not added (%s)" % why, file=sys.stderr)
    sys.exit(0)


try:
    with open(rules_path, encoding="utf-8") as f:
        rules = f.read().strip("\n")
except (OSError, UnicodeError):
    skip("cannot read %s" % rules_path)
if not rules.strip():
    skip("%s is empty" % rules_path)
rules += "\n"

with open(path, encoding="utf-8") as f:
    text = f.read()
if not text.endswith("\n"):
    text += "\n"
before = yaml.safe_load(text)
task_key = task = None
for k, v in yaml.compose(text).value:
    if k.value == "task":
        task_key, task = k, v
if task is None or task.flow_style or not task.value:
    skip("task is not a block mapping")
lines = text.split("\n")[:-1]
indent = task.value[0][0].start_mark.column


def depth(line):
    return len(line) - len(line.lstrip(" "))


# an existing common_rules key is replaced by the text of the file
for k, _ in task.value:
    if k.value == "common_rules":
        first = k.start_mark.line
        last = first + 1
        while last < len(lines) and (not lines[last].strip() or depth(lines[last]) > indent
                                     or (depth(lines[last]) == indent and lines[last].lstrip().startswith("- "))):
            last += 1
        del lines[first:last]

# the end of the task mapping: the next line shallower than its keys, or the end of the file
pos = task_key.start_mark.line + 1
while pos < len(lines) and (not lines[pos].strip() or lines[pos].lstrip().startswith("#") or depth(lines[pos]) >= indent):
    pos += 1
block = [" " * indent + "common_rules: |"]
block += [" " * (indent + 2) + r if r else "" for r in rules.split("\n")[:-1]]
lines[pos:pos] = block
out = "\n".join(lines) + "\n"

try:
    after = yaml.safe_load(out)
    added = after["task"].pop("common_rules")
    before["task"].pop("common_rules", None)
    same = added == rules and after == before
except Exception:
    same = False
if not same:
    skip("adding them would change how the task reads")
with open(path, "w", encoding="utf-8") as f:
    f.write(out)
PY

YAML_TASK_ID="$(printf '%s\n' "$VALIDATE_OUT" | sed -n '1p')"
YAML_PARENT_CMD="$(printf '%s\n' "$VALIDATE_OUT" | sed -n '2p')"
YAML_BLOOM="$(printf '%s\n' "$VALIDATE_OUT" | sed -n '3p')"

if [ -n "$ARG_TASK_ID" ] && [ "$ARG_TASK_ID" != "$YAML_TASK_ID" ]; then
    die "--task_id=$ARG_TASK_ID does not match YAML task_id=$YAML_TASK_ID; nothing written"
fi

CMD_ID="${ARG_CMD_ID:-$YAML_PARENT_CMD}"
TASK_ID="${ARG_TASK_ID:-$YAML_TASK_ID}"

# >>> night_stop
# 夜の配り止め(cmd_541)。何も書く前に判じる。別の shell で読むので、lib が無い・壊れていても配りは止まらぬ(止めるのは 4 だけ)。
NS_RC=0
(
    set +u
    . "$SCRIPT_DIR/lib/night_stop.sh" 2>/dev/null || exit 0
    declare -F ns_gate >/dev/null || exit 0
    ns_gate "$ROOT" "${NS_NOW:-$(date +%s)}" "$AGENT_ID" "$TASK_ID" "$(printf '%s\n' "$VALIDATE_OUT" | sed -n '4p')" "$URGENT"
) || NS_RC=$?
[ "$NS_RC" -ne 4 ] || exit 4
# <<< night_stop

# 週の使用量の関門(cmd_448)。task を書く前だけ(走りかけの task は止めぬ)。HOLD(終了 1)の時だけ止める。
# 関門の他の終了値(引数の誤りなど)は警告に留めて通す。止めた時は task YAML も inbox も書かぬ。
if [ -f "$USAGE_GATE" ]; then
    bash "$USAGE_GATE" check --kind="${YAML_BLOOM:-unknown}" --id="$TASK_ID"
    GATE_RC=$?
    if [ "$GATE_RC" -eq 1 ]; then
        echo "[dispatch] HELD by the weekly usage gate (see HOLD above); nothing written, nobody notified: $AGENT_ID task_id=$TASK_ID" >&2
        exit 3
    elif [ "$GATE_RC" -ne 0 ]; then
        echo "[dispatch] WARN: usage gate returned $GATE_RC; passing" >&2
    fi
fi

# 原子的書込: 同ディレクトリの一時ファイルを mv（trap の rm -f は mv 後は無害）
chmod 644 "$TMP_FILE" 2>/dev/null || true
mv -f "$TMP_FILE" "$TARGET" || die "failed to move task YAML into place: $TARGET"

# 配った時の記録(旗 on の時だけ働く・最善の努め)
[ -f "$USAGE_GATE" ] && { bash "$USAGE_GATE" record-open --id="$TASK_ID" --kind="${YAML_BLOOM:-unknown}" >/dev/null 2>&1 || true; }

# 通知
NOTIFY_ARGS=()
[ -n "$CMD_ID" ] && NOTIFY_ARGS+=("--cmd_id=$CMD_ID")
[ -n "$TASK_ID" ] && NOTIFY_ARGS+=("--task_id=$TASK_ID")
[ -n "$URGENT" ] && NOTIFY_ARGS+=("--urgent=$URGENT")  # night_stop

if ! bash "$INBOX_WRITE" "$AGENT_ID" "$MESSAGE" "$MSG_TYPE" "$FROM" "${NOTIFY_ARGS[@]}"; then
    echo "[dispatch] WARNING: task YAMLは書込済みだが通知失敗: inbox_write.shを手動で再実行せよ" >&2
    echo "[dispatch]   task YAML: $TARGET (task_id=$TASK_ID)" >&2
    echo "[dispatch]   retry: bash scripts/inbox_write.sh $AGENT_ID \"$MESSAGE\" $MSG_TYPE $FROM ${NOTIFY_ARGS[*]}" >&2
    exit 2
fi

echo "[dispatch] wrote $TARGET (task_id=$TASK_ID)"
echo "[dispatch] notified $AGENT_ID via inbox_write.sh (type=$MSG_TYPE, cmd_id=${CMD_ID:-none})"
exit 0
