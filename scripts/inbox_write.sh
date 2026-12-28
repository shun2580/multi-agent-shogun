#!/usr/bin/env bash
# inbox_write.sh — メールボックスへのメッセージ書き込み（排他ロック付き）
# Usage: bash scripts/inbox_write.sh <target_agent> <content> <type> <from> [--cmd_id=X] [--task_id=Y] [--qc_result=pass|fail]
# 終了の値: 0=送った・1=失敗・3=週の使用の門が止めた・4=未読が在るので報告を送っていない(features.report_unread_gate)
# >>> night_stop
# 5=夜の配り止めが止めた(cmd_541・features.night_stop が on の時だけ・家老から足軽か軍師への便り・2:00〜5:15)。便りは控えて
# 解けた後に届ける(clear_command と model_switch は控えず断る)。急ぎは --urgent=<種類>:<訳>。lib が無い・壊れている時は送る
# <<< night_stop
# Example: bash scripts/inbox_write.sh karo "足軽5号、任務完了" report_received ashigaru5
# Example (明示引数): bash scripts/inbox_write.sh karo "足軽5号、任務完了" report_received ashigaru5 --cmd_id=cmd_054 --task_id=subtask_054b2
# Example (QC結果付き): bash scripts/inbox_write.sh karo "足軽5号QC完了" report_received gunshi --cmd_id=cmd_054 --task_id=subtask_054b2 --qc_result=pass

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="$1"
CONTENT="$2"
TYPE="$3"
FROM="$4"
shift 4 2>/dev/null || true

INBOX="$SCRIPT_DIR/queue/inbox/${TARGET}.yaml"
LOCKFILE="${INBOX}.lock"

# Validate arguments
if [ -z "$TARGET" ] || [ -z "$CONTENT" ] || [ -z "$TYPE" ] || [ -z "$FROM" ]; then
    echo "Usage: inbox_write.sh <target_agent> <content> <type> <from> [--cmd_id=X] [--task_id=Y] [--qc_result=pass|fail]" >&2
    exit 1
fi

# Optional explicit --cmd_id=/--task_id= args (fix2: preferred over CONTENT regex extraction)
_ARG_CMD_ID=""
_ARG_TASK_ID=""
_ARG_REDO_OF=""
_ARG_QC_RESULT=""
_ARG_URGENT=""  # night_stop
for arg in "$@"; do
    case "$arg" in
        --cmd_id=*) _ARG_CMD_ID="${arg#--cmd_id=}" ;;
        --task_id=*) _ARG_TASK_ID="${arg#--task_id=}" ;;
        --redo_of=*) _ARG_REDO_OF="${arg#--redo_of=}" ;;
        --qc_result=*) _ARG_QC_RESULT="${arg#--qc_result=}" ;;
        --urgent=*) _ARG_URGENT="${arg#--urgent=}" ;;  # night_stop
    esac
done

# Fix5 (cmd_072): resolve cmd_id/task_id BEFORE writing the message object,
# so they can be embedded as fields on the message itself. Previously these
# were computed only after the write succeeded (for log_timing_event.sh), so
# inbox_watcher.sh had no choice but to regex-parse CONTENT for agent_started
# events — which fails because task_assigned notification text never
# contains subtask_id. Calculation logic is unchanged, only moved earlier.
#
# Fix (cmd_160-A): determine the base event from $TYPE FIRST, then only let
# --redo_of upgrade it to redo_dispatched when $TYPE is a dispatch-direction
# type (task_assigned/clear_command — karo→agent redo command). Previously
# any --redo_of unconditionally forced redo_dispatched regardless of $TYPE,
# which silently mislabeled ashigaru's completion reports (report_received,
# which conventionally carries --redo_of=<original_task_id> per the redo
# report-back convention) as redo_dispatched instead of report_submitted.
# That made the redo task's own completion invisible to
# the (since removed) in-flight/stall detectors, which treat "no
# report_submitted after the latest assigned/redo_dispatched" as in-flight
# — so completed+QC-passed redo tasks stayed flagged as stalled forever
# (real incidents: subtask_158_B2/H2/E2, 2026-08-08).
case "$TYPE" in
    cmd_new) _TIMING_EVENT="cmd_received" ;;
    task_assigned) _TIMING_EVENT="assigned" ;;
    report_received) _TIMING_EVENT="report_submitted" ;;
    clear_command) _TIMING_EVENT="assigned" ;;
    *) _TIMING_EVENT="" ;;
esac
if [ -n "$_ARG_REDO_OF" ]; then
    case "$TYPE" in
        task_assigned|clear_command) _TIMING_EVENT="redo_dispatched" ;;
    esac
fi
_TIMING_CMD_ID="${_ARG_CMD_ID:-$(printf '%s' "$CONTENT" | grep -oE 'cmd_[0-9]+[a-zA-Z]*' | head -1)}"
_TIMING_TASK_ID="${_ARG_TASK_ID:-$(printf '%s' "$CONTENT" | grep -oE 'subtask_[0-9]+[a-zA-Z0-9]*' | head -1)}"

# Fix (cmd_206 工程1): the documented clear_command dispatch
# (`inbox_write.sh ashigaru{N} "タスクYAMLを読んで作業開始せよ。" clear_command karo`,
# instructions/karo.md STEP4) passes neither --cmd_id=/--task_id= nor CONTENT text that
# matches the regexes above, so _TIMING_CMD_ID/_TIMING_TASK_ID stay empty and the
# resulting timing_events.jsonl row is recorded with task_id=None. That row is silently
# unusable: deadman_watcher.sh's own get_in_flight_tasks() requires a non-empty task_id
# key to arm a task (the stall_watcher.sh path is unaffected — cmd_194
# already made it read queue/tasks/*.yaml status directly instead of timing_events.jsonl,
# but that change explicitly left deadman_watcher.sh's separate function out of scope).
# karo.md's dispatch STEP2 ("YAML-first principle") always writes queue/tasks/{TARGET}.yaml
# with the new task_id/parent_cmd BEFORE STEP4 sends clear_command, so when both ids are
# still unresolved for a dispatch-direction event, fall back to reading them from the
# target's own task YAML. Only fires when the base event will actually be logged, and only
# fills in whichever id is still missing — never overrides an explicitly resolved one.
if [ -z "$_TIMING_CMD_ID" ] || [ -z "$_TIMING_TASK_ID" ]; then
    case "$_TIMING_EVENT" in
        assigned|redo_dispatched)
            _TASK_YAML="$SCRIPT_DIR/queue/tasks/${TARGET}.yaml"
            if [ -f "$_TASK_YAML" ]; then
                _FALLBACK_IDS=$("$SCRIPT_DIR/.venv/bin/python3" -c "
import yaml
try:
    with open('$_TASK_YAML') as f:
        doc = yaml.safe_load(f) or {}
    task = doc.get('task') or {}
    print(task.get('task_id') or '')
    print(task.get('parent_cmd') or '')
except Exception:
    print('')
    print('')
" 2>/dev/null)
                _FB_TASK_ID=$(printf '%s\n' "$_FALLBACK_IDS" | sed -n '1p')
                _FB_CMD_ID=$(printf '%s\n' "$_FALLBACK_IDS" | sed -n '2p')
                [ -z "$_TIMING_TASK_ID" ] && [ -n "$_FB_TASK_ID" ] && _TIMING_TASK_ID="$_FB_TASK_ID"
                [ -z "$_TIMING_CMD_ID" ] && [ -n "$_FB_CMD_ID" ] && _TIMING_CMD_ID="$_FB_CMD_ID"
            fi
            ;;
    esac
fi

# Self-send guard: reject messages where sender == target
# Exception: clear_command type is allowed for self-send (karo self-/clear use case)
if [ "$FROM" = "$TARGET" ] && [ "$TYPE" != "clear_command" ]; then
    echo "[inbox_write] REJECTED: self-send detected (from=$FROM, target=$TARGET)" >&2
    exit 1
fi

# >>> night_stop
# 夜の配り止め(cmd_541)。家老から足軽・軍師への便りだけ。別の shell で読むので、lib が無い・壊れていても送る(止めるのは 4 だけ)。
if [ "$FROM" = "karo" ] && [[ "$TARGET" =~ ^(ashigaru[0-9]+|gunshi)$ ]]; then
    _ns_rc=0
    (
        set +eu
        . "$SCRIPT_DIR/lib/night_stop.sh" 2>/dev/null || exit 0
        declare -F ns_msg_gate >/dev/null || exit 0
        _ns_extra=()
        for arg in "$@"; do
            [[ "$arg" == --urgent=* ]] || _ns_extra+=("$arg")
        done
        ns_msg_gate "$SCRIPT_DIR" "${NS_NOW:-$(date +%s)}" "$TARGET" "$FROM" "$TYPE" "$CONTENT" "$_ARG_URGENT" \
            ${_ns_extra[@]+"${_ns_extra[@]}"}
    ) || _ns_rc=$?
    [ "$_ns_rc" -ne 4 ] || exit 5
fi
# <<< night_stop

# cmd_541: 足軽の報告は、自分の inbox に家老か軍師の未読が在る間は送らない(終了の値 4)。作業中に届いた足しを
# 読まずに報告すると作り直しになる。旗 features.report_unread_gate (on の時だけ。欄が無い・空・未知の値は off)。
# 詰まらせない: 同じ文を同じ未読のままもう 1 度送れば通し、文の末に未読の数を付ける。inbox が読めない・記しが
# 書けない・道具の誤りの時は通す。
_report_gate() {
    [ "$TYPE" = "report_received" ] || return 0
    case "$FROM" in ashigaru[1-7]) ;; *) return 0 ;; esac
    local flag n rc=0
    flag=$(awk '
        /^features:/ { f = 1; next }
        f && /^[^[:space:]#]/ { f = 0 }
        f && /^[[:space:]]+report_unread_gate:/ {
            sub(/^[[:space:]]+report_unread_gate:[[:space:]]*/, "")
            sub(/[[:space:]]*#.*$/, "")
            gsub(/["\047[:space:]]/, "")
            print
            exit
        }
    ' "$SCRIPT_DIR/config/settings.yaml" 2>/dev/null) || return 0
    [ "$flag" = "on" ] || return 0
    # python の終了の値: 3=止める・5=2 度目ゆえ通す(stdout に未読の数)・ほか(誤りを含む)=通す
    n=$(IW_OWN="$SCRIPT_DIR/queue/inbox/${FROM}.yaml" IW_STATE="$SCRIPT_DIR/logs/report_unread_gate/${FROM}" \
        IW_TARGET="$TARGET" IW_CONTENT="$CONTENT" "$SCRIPT_DIR/.venv/bin/python3" - <<'PYEOF'
import hashlib, os, sys, yaml

own, state = os.environ['IW_OWN'], os.environ['IW_STATE']
with open(own, encoding='utf-8') as f:
    data = yaml.safe_load(f) or {}
unread = [m for m in data.get('messages') or []
          if not m.get('read', False) and m.get('from') in ('karo', 'gunshi')]
if not unread:
    sys.exit(0)
ids = sorted(str(m.get('id')) for m in unread)


def key(kind, *parts):
    return kind + ' ' + hashlib.sha256('\0'.join(parts + tuple(ids)).encode('utf-8', 'surrogateescape')).hexdigest()


# blocked は宛先ごと。forced は文と未読が同じなら宛先を問わない(軍師へ通した同じ文は家老へもそのまま通す)
blocked = key('blocked', os.environ['IW_TARGET'], os.environ['IW_CONTENT'])
forced = key('forced', os.environ['IW_CONTENT'])
try:
    with open(state, encoding='utf-8') as f:
        seen = f.read().split('\n')
except FileNotFoundError:
    seen = []


def note(line):
    os.makedirs(os.path.dirname(state), exist_ok=True)
    with open(state, 'w', encoding='utf-8') as f:
        f.write('\n'.join([x for x in seen if x and x != line][-19:] + [line]) + '\n')


if blocked in seen or forced in seen:
    try:
        note(forced)
    except OSError:
        pass
    print(len(unread))
    sys.exit(5)
note(blocked)  # 書けなければ誤りで抜けて通る(記せないまま止めると、2 度目も止まる)
print('[inbox_write] まだ送っていない: 自分の inbox(queue/inbox/%s.yaml)に家老か軍師からの未読が %d 件ある。'
      % (os.path.basename(own)[:-len('.yaml')], len(unread)), file=sys.stderr)
for m in unread:
    head = (str(m.get('content') or '').strip().splitlines() or [''])[0]
    print('  %s (%s): %s' % (m.get('id'), m.get('from'), head[:200]), file=sys.stderr)
print('[inbox_write] 読んで既読にしてから、もう 1 度送る。', file=sys.stderr)
sys.exit(3)
PYEOF
    ) || rc=$?
    case "$rc" in
        3) exit 4 ;;
        5) CONTENT="${CONTENT}(未読 ${n} 件のまま)" ;;
    esac
    return 0
}
_report_gate

# Weekly usage gate (cmd_448): only a cmd the shogun hands to the karo (target karo, type cmd_new, from shogun).
# scripts/usage_gate.sh check holds (exit 1, one HOLD line on stderr) when this week's usage plus the estimate for a
# cmd goes past 100%. A hold writes nothing and exits 3 (the other failures here use 1). Every other target/type
# and any other gate exit value pass unchanged. With features.usage_gate off (the default) the gate passes at once.
_UG_CMD_GATED=0
_USAGE_GATE="${USAGE_GATE:-$SCRIPT_DIR/scripts/usage_gate.sh}"
if [ "$TARGET" = "karo" ] && [ "$TYPE" = "cmd_new" ] && [ "$FROM" = "shogun" ] && [ -f "$_USAGE_GATE" ]; then
    _ug_rc=0
    bash "$_USAGE_GATE" check --kind=cmd --id="${_TIMING_CMD_ID:-}" || _ug_rc=$?
    if [ "$_ug_rc" -eq 1 ]; then
        echo "[inbox_write] HELD by the weekly usage gate (see HOLD above): nothing written, the cmd was not handed to karo" >&2
        exit 3
    elif [ "$_ug_rc" -ne 0 ]; then
        echo "[inbox_write] WARN: usage gate returned $_ug_rc; passing" >&2
    else
        _UG_CMD_GATED=1
    fi
fi

# Initialize inbox if not exists
# dangling symlink recovery: queue/inbox が壊れたシンボリックリンクならリンク先を再生成
_inbox_parent="$(dirname "$INBOX")"
if [ -L "$_inbox_parent" ] && [ ! -d "$_inbox_parent" ]; then
    mkdir -p "$(readlink "$_inbox_parent")"
fi
if [ ! -f "$INBOX" ]; then
    mkdir -p "$_inbox_parent"
    # bare key (null value): an entry appended later as plain text stays valid YAML
    echo "messages:" > "$INBOX"
fi

# Generate unique message ID (timestamp + 4 random bytes).
# Use `od` instead of `xxd` because `od` is available on both GNU/Linux and macOS runners by default.
MSG_ID="msg_$(date +%Y%m%d_%H%M%S)_$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
TIMESTAMP=$(date "+%Y-%m-%dT%H:%M:%S")

# Cross-process lock: mkdir coordinates with OpenCode tools; flock is added when available.
LOCK_DIR="${LOCKFILE}.d"

_acquire_lock() {
    local i=0
    while ! mkdir "$LOCK_DIR" 2>/dev/null; do
        sleep 0.1
        i=$((i + 1))
        [ $i -ge 50 ] && return 1  # 5s timeout
    done

    if command -v flock &>/dev/null; then
        exec 200>"$LOCKFILE"
        flock -w 5 200 || {
            rmdir "$LOCK_DIR" 2>/dev/null
            return 1
        }
    fi
    return 0
}

_release_lock() {
    if command -v flock &>/dev/null; then
        exec 200>&-
    fi
    rmdir "$LOCK_DIR" 2>/dev/null || true
}

# cmd_222: 報告を出したのに送信者自身の task YAML が assigned のまま残る事故を構造的に無くす。
# 足軽・軍師が report_received を出し、本文が自分の task_id を名指しし、かつ報告ファイルの当該 task の
# 最後の記録が done のときだけ、done.sh task が status を done にする (blocked/failed 報告は触らない)。
# 配信は既に成功しているため、ここの失敗は警告に留めて終了コードに影響させない。
_auto_close_task() {
    [ "$TYPE" = "report_received" ] || return 0
    case "$FROM" in ashigaru[1-7]|gunshi) ;; *) return 0 ;; esac
    [ -f "$SCRIPT_DIR/scripts/done.sh" ] || return 0
    DONE_ROOT="$SCRIPT_DIR" bash "$SCRIPT_DIR/scripts/done.sh" task "$FROM" \
        --if-reported --mentioned-in "$CONTENT" >&2 \
        || echo "[inbox_write] WARN: task YAML auto-close skipped for $FROM (message was delivered)" >&2
    return 0
}

# Atomic write with lock (3 retries)
attempt=0
max_attempts=3

while [ $attempt -lt $max_attempts ]; do
    if _acquire_lock; then
        trap _release_lock EXIT
        # cmd_541: 文は python の字に埋めず環境で渡す(逆斜線で落ちる・\n が改行に化ける)
        if IW_INBOX="$INBOX" IW_ID="$MSG_ID" IW_FROM="$FROM" IW_TIME="$TIMESTAMP" IW_TYPE="$TYPE" \
            IW_CONTENT="$CONTENT" IW_CMD_ID="$_TIMING_CMD_ID" IW_TASK_ID="$_TIMING_TASK_ID" \
            "$SCRIPT_DIR/.venv/bin/python3" - <<'PYEOF'
import os, sys, yaml

env = os.environ
try:
    inbox = env['IW_INBOX']
    # Load existing inbox
    with open(inbox) as f:
        data = yaml.safe_load(f)

    # Initialize if needed
    if not data:
        data = {}
    if not data.get('messages'):
        data['messages'] = []

    # Add new message
    new_msg = {
        'id': env['IW_ID'],
        'from': env['IW_FROM'],
        'timestamp': env['IW_TIME'],
        'type': env['IW_TYPE'],
        'content': env['IW_CONTENT'],
        'read': False,
        # null when empty, matching log_timing_event.sh's none_if_empty() convention
        'cmd_id': env['IW_CMD_ID'] or None,
        'task_id': env['IW_TASK_ID'] or None
    }
    data['messages'].append(new_msg)

    # Overflow protection: keep max 50 messages
    if len(data['messages']) > 50:
        msgs = data['messages']
        unread = [m for m in msgs if not m.get('read', False)]
        read = [m for m in msgs if m.get('read', False)]
        # Keep all unread + newest 30 read messages
        data['messages'] = unread + read[-30:]

    # Atomic write: tmp file + rename (prevents partial reads)
    import tempfile
    tmp_fd, tmp_path = tempfile.mkstemp(dir=os.path.dirname(inbox), suffix='.tmp')
    try:
        with os.fdopen(tmp_fd, 'w') as f:
            yaml.dump(data, f, default_flow_style=False, allow_unicode=True, indent=2)
        os.replace(tmp_path, inbox)
    except:
        os.unlink(tmp_path)
        raise

except Exception as e:
    print(f'ERROR: {e}', file=sys.stderr)
    sys.exit(1)
PYEOF
        then
            STATUS=0
        else
            STATUS=$?
        fi
        _release_lock
        trap - EXIT
        if [ $STATUS -eq 0 ]; then
            if [ "$_UG_CMD_GATED" = "1" ] && [ -n "${_TIMING_CMD_ID:-}" ]; then
                bash "$_USAGE_GATE" record-open --id="$_TIMING_CMD_ID" --kind=cmd >/dev/null 2>&1 || true
            fi
            _auto_close_task
            exit 0
        fi
        attempt=$((attempt + 1))
        [ $attempt -lt $max_attempts ] && sleep 1
    else
        # Lock timeout
        attempt=$((attempt + 1))
        if [ $attempt -lt $max_attempts ]; then
            echo "[inbox_write] Lock timeout for $INBOX (attempt $attempt/$max_attempts), retrying..." >&2
            sleep 1
        else
            echo "[inbox_write] Failed to acquire lock after $max_attempts attempts for $INBOX" >&2
            exit 1
        fi
    fi
done
