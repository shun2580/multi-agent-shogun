#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
# inbox_watcher.sh — メールボックス監視＆起動シグナル配信
# Usage: bash scripts/inbox_watcher.sh <agent_id> <pane_target> [cli_type]
# Example: bash scripts/inbox_watcher.sh karo multiagent:0.0 claude
#
# 設計思想:
#   メッセージ本体はファイル（inbox YAML）に書く = 確実
#   起動シグナルは tmux send-keys（テキストとEnterを分離送信）
#   エージェントが自分でinboxをReadして処理する
#   冪等: 2回届いてもunreadがなければ何もしない
#
# inotifywait でファイル変更を検知（イベント駆動、ポーリングではない）
# Fallback 1: 30秒タイムアウト（WSL2 inotify不発時の安全網）
# Fallback 2: rc=1処理（Claude Code atomic write = tmp+rename でinode変更時）
#
# エスカレーション（未読メッセージが放置されている場合）:
#   0〜2分: 通常nudge（send-keys）。ただしWorking中はスキップ
#   2〜4分: Copilot/Kimi は Escape×2 + Ctrl-C + nudge。
#            Claude/Codex/OpenCode は通常nudgeへフォールバック
#   4分〜 : /clear送信（5分に1回まで。強制リセット+YAML再読）
#   ただし (cmd_231/殿命S-19) 画面が働き中と見える足軽には、未読の古さを問わず /clear を
#   送らない(stale busy recoveryは撤去)。働き中が長く続くときは /clear せず殿へntfyで知らせる
#   (busy_guard。目安は config/settings.yaml の busy_guard: ブロック)。
# ═══════════════════════════════════════════════════════════════

# An empty inbox is the single key with a null value: an entry appended below it as plain text still
# parses, which it does not below an empty flow list. Every reader here treats null as an empty list.
write_empty_inbox() { echo "messages:" > "$1"; }

# ─── Testing guard ───
# When __INBOX_WATCHER_TESTING__=1, only function definitions are loaded.
# Argument parsing, inotifywait check, and main loop are skipped.
# Test code sets variables (AGENT_ID, PANE_TARGET, CLI_TYPE, INBOX) externally.
if [ "${__INBOX_WATCHER_TESTING__:-}" != "1" ]; then
    set -euo pipefail

    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    AGENT_ID="$1"
    PANE_TARGET="$2"
    CLI_TYPE="${3:-claude}"  # CLI種別（claude/codex/copilot/kimi/opencode/antigravity）。未指定→claude（後方互換）
    case "$CLI_TYPE" in
        gemini|agy) CLI_TYPE="antigravity" ;;
    esac

    INBOX="$SCRIPT_DIR/queue/inbox/${AGENT_ID}.yaml"
    LOCKFILE="${INBOX}.lock"

    if [ -z "$AGENT_ID" ] || [ -z "$PANE_TARGET" ]; then
        echo "Usage: inbox_watcher.sh <agent_id> <pane_target> [cli_type]" >&2
        exit 1
    fi

    # One watcher per agent and pane. watcher_supervisor.sh and switch_cli.sh can both start
    # one within the same few seconds, and two of them type the same command into the pane twice.
    # The lock is held on fd 8 for the life of this process. A command that can outlive this
    # process (the file watch, switch_cli.sh) has to be run with 8>&-.
    # The key uses the tmux pane id, so two spellings of one pane share it, while a watcher left
    # on another pane does not keep the right one from starting.
    # The short wait covers a child of a watcher that was stopped a moment ago.
    _ws_pane="$(timeout 2 tmux display-message -p -t "$PANE_TARGET" '#{pane_id}' 2>/dev/null || true)"
    _ws_dir="$SCRIPT_DIR/logs/watcher_single"
    _ws_lock="$_ws_dir/${AGENT_ID}${_ws_pane:+_${_ws_pane#%}}.lock"
    if command -v flock >/dev/null 2>&1 && mkdir -p "$_ws_dir" 2>/dev/null && { : >> "$_ws_lock"; } 2>/dev/null; then
        exec 8>>"$_ws_lock"
        if ! flock -w "${WATCHER_SINGLE_WAIT_SEC:-5}" 8; then
            echo "[$(date)] [WATCHER-SINGLE] agent=$AGENT_ID pane=$PANE_TARGET pid=$$ — a watcher already runs, exiting" >&2
            exit 0
        fi
    else
        echo "[$(date)] [WATCHER-SINGLE] WARN agent=$AGENT_ID — no single-instance lock (flock missing or $_ws_lock not writable)" >&2
    fi
    unset _ws_pane _ws_dir _ws_lock

    # Initialize inbox if not exists
    if [ ! -f "$INBOX" ]; then
        mkdir -p "$(dirname "$INBOX")"
        write_empty_inbox "$INBOX"
    fi

    echo "[$(date)] inbox_watcher started — agent: $AGENT_ID, pane: $PANE_TARGET, cli: $CLI_TYPE" >&2

    # cmd_309 J: 起動の時にどの版かをログへ 1 行(HEAD の短い hash と、本ファイルに未 commit の差分があるか)。
    # 見張り役を起こし直した後、新しい版が入ったことをこの行で確かめる。git が読めぬ時も止まらぬ(unknown と記す)。
    _wc_head="$(GIT_OPTIONAL_LOCKS=0 timeout 5 git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null)" || _wc_head=""
    _wc_st=0; _wc_diff="$(GIT_OPTIONAL_LOCKS=0 timeout 5 git -C "$SCRIPT_DIR" status --porcelain -- scripts/inbox_watcher.sh 2>/dev/null)" || _wc_st=$?
    if [ "$_wc_st" -ne 0 ]; then _wc_dirty=unknown; elif [ -n "$_wc_diff" ]; then _wc_dirty=1; else _wc_dirty=0; fi
    echo "[$(date)] [WATCHER-COMMIT] agent=$AGENT_ID head=${_wc_head:-unknown} dirty=${_wc_dirty} pid=$$ — 起動した見張り役の版(dirty=1 は scripts/inbox_watcher.sh に未 commit の差分あり)" >&2
    unset _wc_head _wc_st _wc_diff _wc_dirty

    # Fix: CLI starts at welcome screen = idle. Create idle flag so watcher
    # doesn't false-busy deadlock waiting for a stop_hook that never fires.
    if [[ "$CLI_TYPE" == "claude" ]]; then
        touch "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}"
        echo "[$(date)] Created initial idle flag for $AGENT_ID (CLI starts idle)" >&2
    fi

    # Source cli_adapter for get_startup_prompt() (Codex needs startup prompt after /new)
    _cli_adapter="${SCRIPT_DIR}/lib/cli_adapter.sh"
    if [ -f "$_cli_adapter" ]; then
        source "$_cli_adapter"
        echo "[$(date)] cli_adapter.sh loaded (get_startup_prompt available)" >&2
    fi

    # Source shared agent status library (busy/idle detection)
    _agent_status_lib="${SCRIPT_DIR}/lib/agent_status.sh"
    if [ -f "$_agent_status_lib" ]; then
        source "$_agent_status_lib"
    fi


    # Detect OS and select file-watching backend
    INBOX_WATCHER_OS="$(uname -s)"
    if [ "$INBOX_WATCHER_OS" = "Darwin" ]; then
        # macOS: use fswatch instead of inotifywait
        if ! command -v fswatch &>/dev/null; then
            echo "[inbox_watcher] ERROR: fswatch not found. Install: brew install fswatch" >&2
            exit 1
        fi
        WATCH_BACKEND="fswatch"
        if ! command -v gtimeout &>/dev/null; then
            echo "[inbox_watcher] WARN: gtimeout not found. Using sleep-based fallback (higher CPU). Recommended: brew install coreutils" >&2
        fi
    else
        # Linux: use inotifywait
        if ! command -v inotifywait &>/dev/null; then
            echo "[inbox_watcher] ERROR: inotifywait not found. Install: sudo apt install inotify-tools" >&2
            exit 1
        fi
        WATCH_BACKEND="inotifywait"
    fi
    echo "[$(date)] File watch backend: $WATCH_BACKEND" >&2
fi

# ─── timeout command compatibility wrapper (macOS support) ───
if ! command -v timeout &>/dev/null; then
  if command -v gtimeout &>/dev/null; then
    timeout() { gtimeout "$@"; }
  else
    # Pure bash fallback: timeout DURATION COMMAND [ARGS...]
    timeout() {
      local duration="$1"; shift
      "$@" &
      local pid=$!
      ( sleep "$duration" && kill "$pid" 2>/dev/null ) &
      local watcher=$!
      wait "$pid" 2>/dev/null
      local rc=$?
      kill "$watcher" 2>/dev/null
      wait "$watcher" 2>/dev/null
      return $rc
    }
  fi
fi

# ─── Escalation state ───
# Time-based escalation: track how long unread messages have been waiting
FIRST_UNREAD_SEEN=${FIRST_UNREAD_SEEN:-0}
LAST_CLEAR_TS=${LAST_CLEAR_TS:-0}
LAST_ASSIGNMENT_TS=${LAST_ASSIGNMENT_TS:-0}
ESCALATE_PHASE1=${ESCALATE_PHASE1:-120}
ESCALATE_PHASE2=${ESCALATE_PHASE2:-240}
ESCALATE_COOLDOWN=${ESCALATE_COOLDOWN:-300}
# Local LLM (opencode/ollama) responds legitimately slowly (observed 150-300s).
# The default 120s/240s thresholds misjudge slow-but-working inference as
# "unresponsive" and bombard the TUI with send-keys mid-render, corrupting the
# PTY → setRawMode errno5 crash. Use generous thresholds for opencode.
ESCALATE_PHASE1_OPENCODE=${ESCALATE_PHASE1_OPENCODE:-600}
ESCALATE_PHASE2_OPENCODE=${ESCALATE_PHASE2_OPENCODE:-900}

# ─── Auto-heal watchdog (cmd_xxx: self-recovery for crashed TUI CLIs) ───
# A TUI crash (e.g. opencode setRawMode errno5) leaves the pane at a bare shell.
# Detect that state and relaunch the configured CLI via switch_cli.sh.
ASW_AUTO_HEAL=${ASW_AUTO_HEAL:-1}
HEAL_COOLDOWN_SEC=${HEAL_COOLDOWN_SEC:-120}
DEAD_CLI_STREAK=0
LAST_HEAL_TS=0

# ─── Auto-heal escalation config (cmd_052d) ───
# config/settings.yaml `auto_heal:` block, read via python3+yaml (this script's
# existing convention for structured config; matches switch_cli.sh/inbox_write.sh).
# Env vars override for ops/testing without editing settings.yaml.
_read_auto_heal_setting() {
    local key="$1" default="$2"
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import yaml
try:
    with open('${SCRIPT_DIR}/config/settings.yaml', encoding='utf-8') as f:
        data = yaml.safe_load(f) or {}
    v = (data.get('auto_heal') or {}).get('$key')
    if v is None:
        v = '$default'
    if isinstance(v, bool):
        v = str(v).lower()
    print(v)
except Exception:
    print('$default')
" 2>/dev/null
}
AUTO_HEAL_SILENT_ENABLED=${AUTO_HEAL_SILENT_ENABLED:-$(_read_auto_heal_setting silent_heal_enabled true)}
AUTO_HEAL_ESCALATION_WINDOW_MIN=${AUTO_HEAL_ESCALATION_WINDOW_MIN:-$(_read_auto_heal_setting escalation_window_minutes 10)}
AUTO_HEAL_ESCALATION_THRESHOLD=${AUTO_HEAL_ESCALATION_THRESHOLD:-$(_read_auto_heal_setting escalation_threshold_count 3)}
AUTO_HEAL_ESCALATION_COOLDOWN_MIN=${AUTO_HEAL_ESCALATION_COOLDOWN_MIN:-$(_read_auto_heal_setting cooldown_after_escalation_minutes 30)}

# ─── Assignment grace window config (cmd_066) ───
# config/settings.yaml `assignment_grace:` block. Right after a nudge/task
# assignment is delivered, the PreToolUse hook (scripts/pretooluse_clear_idle.sh)
# needs a moment to fire before the idle flag is actually cleared. This grace
# window holds the escalation age at 0 during that lag so a real Phase1/2/3
# false-positive isn't triggered on an agent that just started working.
_read_assignment_grace_setting() {
    local key="$1" default="$2"
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import yaml
try:
    with open('${SCRIPT_DIR}/config/settings.yaml', encoding='utf-8') as f:
        data = yaml.safe_load(f) or {}
    v = (data.get('assignment_grace') or {}).get('$key')
    if v is None:
        v = '$default'
    if isinstance(v, bool):
        v = str(v).lower()
    print(v)
except Exception:
    print('$default')
" 2>/dev/null
}
ASSIGNMENT_GRACE_SECONDS=${ASSIGNMENT_GRACE_SECONDS:-$(_read_assignment_grace_setting after_nudge_seconds 30)}

# ─── Busy guard config (cmd_231 / 殿命 S-19) ───
# 働き中と見える足軽へ /clear を送らぬ。働き中が長く続くときは /clear せず殿へ ntfy で知らせる。
# config/settings.yaml `busy_guard:` ブロック(無ければ下記の既定=将軍案)。env でも上書き可。
#   unread_notify_minutes     働き中のまま未読が残る分数 → 知らせ(既定30)
#   continuous_notify_minutes 未読の有無を問わず働き中が連続する分数 → 知らせ(既定60)
#   repeat_notify_minutes     知らせた後、続く間の再通知間隔(既定60)
# 試験用の口(本番では使わぬ):
#   INBOX_WATCHER_TEST_NOW    process_unread / busy_guard_tick の「いま」(epoch秒)を注入する
#   BUSYGUARD_NOTIFY_CMD      ntfy の送り先を写しに替える実行ファイル(引数1=本文)。空なら scripts/ntfy.sh
#   BUSYGUARD_STATE_DIR       足軽ごとの状態ファイルの置場(既定: <repo>/logs/watcher_busy。logs/ は追跡外)
_read_busy_guard_setting() {
    local key="$1" default="$2"
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import yaml
try:
    with open('${SCRIPT_DIR}/config/settings.yaml', encoding='utf-8') as f:
        data = yaml.safe_load(f) or {}
    v = (data.get('busy_guard') or {}).get('$key')
    if v is None:
        v = '$default'
    if isinstance(v, bool):
        v = str(v).lower()
    print(v)
except Exception:
    print('$default')
" 2>/dev/null
}
# 正の整数でなければ既定へ戻す(設定の誤記で知らせが暴走・沈黙せぬように)
_bg_posint() {
    case "${1:-}" in
        ''|*[!0-9]*) echo "$2" ;;
        *) if [ "$1" -gt 0 ]; then echo "$1"; else echo "$2"; fi ;;
    esac
}
BUSYGUARD_UNREAD_MIN=$(_bg_posint "${BUSYGUARD_UNREAD_MIN:-$(_read_busy_guard_setting unread_notify_minutes 30)}" 30)
BUSYGUARD_CONTINUOUS_MIN=$(_bg_posint "${BUSYGUARD_CONTINUOUS_MIN:-$(_read_busy_guard_setting continuous_notify_minutes 60)}" 60)
BUSYGUARD_REPEAT_MIN=$(_bg_posint "${BUSYGUARD_REPEAT_MIN:-$(_read_busy_guard_setting repeat_notify_minutes 60)}" 60)
# cmd_267 / 殿裁定 2026-11-08: 『待機と言い切れぬまま未読が残る』(①)は、まず家老へ inbox(キーは送らぬ)、
# 家老へ知らせてから unread_ntfy_after_minutes 分たっても解けなければ殿へ ntfy する(既定30分)。
# 閾値(unread_notify_minutes=30・continuous_notify_minutes=60・repeat_notify_minutes=60)は変えない。
# 誤記(正の整数でない)は既定へ戻る。env での上書き: BUSYGUARD_UNREAD_NTFY_AFTER_MIN
BUSYGUARD_UNREAD_NTFY_AFTER_MIN=$(_bg_posint "${BUSYGUARD_UNREAD_NTFY_AFTER_MIN:-$(_read_busy_guard_setting unread_ntfy_after_minutes 30)}" 30)
# 観測がこれ以上途切れたら(見張り役の停止等)、働き中の連続は数え直す
BUSYGUARD_RESUME_GAP_SEC=${BUSYGUARD_RESUME_GAP_SEC:-300}
# ntfy が失敗したときの再試行間隔(毎tick叩かぬ)
BUSYGUARD_RETRY_SEC=${BUSYGUARD_RETRY_SEC:-300}
BUSYGUARD_STATE_DIR=${BUSYGUARD_STATE_DIR:-${SCRIPT_DIR}/logs/watcher_busy}
BUSYGUARD_NOTIFY_CMD=${BUSYGUARD_NOTIFY_CMD:-}
# ─── Held special commands (/clear, /model) ───
# A clear_command / model_switch that cannot be sent right away is kept in
# <BUSYGUARD_STATE_DIR>/<agent>.<clear|model>_pending (untracked) until it has really been sent.
#   clear_pending_notify_minutes  minutes a command may stay unsent before the coordinator is told (default 15)
#                                 settings: busy_guard.clear_pending_notify_minutes / env: HELD_NOTIFY_MIN
#                                 env CLEAR_DEFER_OVERDUE_SEC gives the same limit in seconds (for tests)
#   HELD_RETRY_SEC                wait before trying again after a send that pressed keys and failed
#                                 (default 300, the same spacing as ESCALATE_COOLDOWN for /clear). When the
#                                 failure was a leftover on the input line, an empty input line ends the wait
HELD_NOTIFY_MIN=$(_bg_posint "${HELD_NOTIFY_MIN:-$(_read_busy_guard_setting clear_pending_notify_minutes 15)}" 15)
HELD_NOTIFY_SEC=$(_bg_posint "${CLEAR_DEFER_OVERDUE_SEC:-}" "$((HELD_NOTIFY_MIN * 60))")
HELD_RETRY_SEC=${HELD_RETRY_SEC:-300}
WK_KEYS_TYPED=0     # 1 = the latest send_cli_command typed the command text into the pane
SEND_BUSY_SKIPPED=0 # 1 = the latest send_cli_command returned 0 but sent nothing because the agent is busy
HELD_RESENDING=0    # 1 = a pending command is being resent (its failure is reported once, by _held_send)

# Flag features.held_clear_drop: off | on (default off; a missing key and unknown values are off).
# on: a pending /clear is dropped, not sent, once the seat has provably started the task it came with
# (see _held_clear_obsolete). The mark comes from scripts/pretooluse_clear_idle.sh.
_held_drop_mode() {
    if grep -qE '^[[:space:]]+held_clear_drop:[[:space:]]+on([[:space:]]|$)' "${SCRIPT_DIR}/config/settings.yaml" 2>/dev/null; then
        echo on
    else
        echo off
    fi
}

# ─── Key gate config (cmd_231 工程B / 殿命 S-19 追補 00:20) ───
# 見張り役がキー(起こしの文字・Enter・Escape・C-u・/clear・起動の口上 ほか全て)を送ってよいのは、
# 送る直前に画面(pane の capture)を見て『待機中のプロンプト』と言い切れるときのみ(wk_screen_class)。
#   confirm_screen_regex            確認画面の検出文言(ERE・大小無視)。Claude Code の画面文言が変わったら
#                                   config/settings.yaml の busy_guard.confirm_screen_regex で差し替える。
#                                   ※ 実機未確認: 既定値は模擬画面(偽ペイン)で確かめたもの。実 Claude Code の確認画面の文言は未確認。
#   confirm_repeat_notify_minutes   同じ確認画面が続く間の再通知間隔(既定30分)。確認画面と判じたときは待たず即時に1回知らせる。
# 画面の窓: WK_PROMPT_WINDOW 行(空行除く)の中の最後の入力欄を『入力欄』とみなす。
_BUSYGUARD_CONFIRM_RE_DEFAULT='Esc to cancel|Do you want to |\(y/n\)|\[Y/n\]|\[y/N\]|^[[:space:]]*((❯|›|>|│|┃|\|)[[:space:]]*)*[0-9]+\.[[:space:]]+(Yes|No)([[:space:]]|,|$)|Press Enter to|Enter to confirm'
_read_busy_guard_regex() {
    # 文字列値をそのまま(YAMLのパース結果として)出す。空・誤記・読めぬときは何も出さない(呼び側で既定へ)。
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import yaml
try:
    with open('${SCRIPT_DIR}/config/settings.yaml', encoding='utf-8') as f:
        data = yaml.safe_load(f) or {}
    v = (data.get('busy_guard') or {}).get('confirm_screen_regex')
    if isinstance(v, str) and v.strip():
        print(v.strip())
except Exception:
    pass
" 2>/dev/null
}
BUSYGUARD_CONFIRM_RE=${BUSYGUARD_CONFIRM_RE:-$(_read_busy_guard_regex)}
BUSYGUARD_CONFIRM_RE=${BUSYGUARD_CONFIRM_RE:-$_BUSYGUARD_CONFIRM_RE_DEFAULT}
# 誤記の ERE(grep が構文エラーを返す)は既定へ戻す: 検出が黙って無効になるのを防ぐ
if printf 'x\n' | grep -qiE -- "$BUSYGUARD_CONFIRM_RE" 2>/dev/null; [ $? -eq 2 ]; then
    BUSYGUARD_CONFIRM_RE=$_BUSYGUARD_CONFIRM_RE_DEFAULT
fi
BUSYGUARD_CONFIRM_REPEAT_MIN=$(_bg_posint "${BUSYGUARD_CONFIRM_REPEAT_MIN:-$(_read_busy_guard_setting confirm_repeat_notify_minutes 30)}" 30)
# cmd_317 A3/B2(K317-2): 確認画面が途切れずに続いてから、この分数たって初めて1回知らせる(猶予 G)。続けば上の分ごとに再通知し、
#   知らせを出していた時だけ閉じた時に1行(「閉じた(継続 N 分)」)を同じ殿の ntfy へ出す。0 は猶予なし(従来どおり見た時にすぐ)。
#   ※ 既定の 3 分は、足軽5 の件(Claude Code の許可の画面が 2 分で時間切れになり自ら閉じた・2026-11-30)から置いた値で、
#     Claude Code の時間切れの長さを公式の頁で確かめた値ではない。誤記(0 以上の整数でない)は既定へ戻る。
#   settings: busy_guard.confirm_grace_minutes / env: BUSYGUARD_CONFIRM_GRACE_MIN
_bg_nonneg() {
    case "${1:-}" in
        ''|*[!0-9]*) echo "$2" ;;
        *) echo "$1" ;;
    esac
}
BUSYGUARD_CONFIRM_GRACE_MIN=$(_bg_nonneg "${BUSYGUARD_CONFIRM_GRACE_MIN:-$(_read_busy_guard_setting confirm_grace_minutes 3)}" 3)

# ─── Stalled-task wake-up config (cmd_252 / 殿命 2026-11-02) ───
# task を持ったまま待機が続く agent(例: 裏の長い処理を待つと言ったまま誰にも起こされない足軽)を2段で起こす。
#   stalled_task_minutes          task が assigned/in_progress のまま、待機(画面idle+idleフラグ)が続く分数 → 1段目(本人へ inbox)(既定20)
#   stalled_first_repeat_minutes  同じ task への1段目を再送する最短間隔(既定30)
#   stalled_ntfy_after_minutes    1段目の後さらに待機のままなら殿へ ntfy する分数(既定20。続く間の再通知は repeat_notify_minutes)
# 誤記(正の整数でない)は既定へ戻る。env での上書き: BUSYGUARD_STALLED_MIN / _FIRST_REPEAT_MIN / _NTFY_AFTER_MIN
BUSYGUARD_STALLED_MIN=$(_bg_posint "${BUSYGUARD_STALLED_MIN:-$(_read_busy_guard_setting stalled_task_minutes 20)}" 20)
BUSYGUARD_STALLED_FIRST_REPEAT_MIN=$(_bg_posint "${BUSYGUARD_STALLED_FIRST_REPEAT_MIN:-$(_read_busy_guard_setting stalled_first_repeat_minutes 30)}" 30)
BUSYGUARD_STALLED_NTFY_AFTER_MIN=$(_bg_posint "${BUSYGUARD_STALLED_NTFY_AFTER_MIN:-$(_read_busy_guard_setting stalled_ntfy_after_minutes 20)}" 20)

# ─── All-idle wake-up config (cmd_255 / 殿命 2026-11-02) ───
# 進行中の cmd が1つ以上あるのに、家老・軍師・足軽1〜7の全員が待機(画面idle+idleフラグ)のまま続くのを、
# 家老の見張り役だけが2段で起こす。1段目=家老へ inbox(殿の一文入り)、2段目=1段目が未読のままなら殿へ ntfy。
#   all_idle_minutes             全員待機が続く分数 → 1段目(既定20)
#   all_idle_repeat_minutes      同じ cmd への1段目を再送する最短間隔(既定30)
#   all_idle_ntfy_after_minutes  1段目の後さらに未読のままなら殿へ ntfy する分数(既定20。続く間の再通知は repeat_notify_minutes)
# 誤記(正の整数でない)は既定へ戻る。env での上書き: BUSYGUARD_ALLIDLE_MIN / _REPEAT_MIN / _NTFY_AFTER_MIN
# 『全員』の名簿は BUSYGUARD_ALLIDLE_AGENTS(試験用の口。既定は下記の9体。将軍は殿の pane ゆえ含めぬ)。
BUSYGUARD_ALLIDLE_MIN=$(_bg_posint "${BUSYGUARD_ALLIDLE_MIN:-$(_read_busy_guard_setting all_idle_minutes 20)}" 20)
BUSYGUARD_ALLIDLE_REPEAT_MIN=$(_bg_posint "${BUSYGUARD_ALLIDLE_REPEAT_MIN:-$(_read_busy_guard_setting all_idle_repeat_minutes 30)}" 30)
BUSYGUARD_ALLIDLE_NTFY_AFTER_MIN=$(_bg_posint "${BUSYGUARD_ALLIDLE_NTFY_AFTER_MIN:-$(_read_busy_guard_setting all_idle_ntfy_after_minutes 20)}" 20)
BUSYGUARD_ALLIDLE_AGENTS=${BUSYGUARD_ALLIDLE_AGENTS:-"karo gunshi ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7"}

# ─── Idle-seats notice config ───
# Some of the worker seats have no task while commands are open: one inbox message to the coordinator.
# Flag features.idle_seats_notify: off | observe | on (default off; missing, empty and unknown values are off).
#   idle_seats_minutes         how long the condition has to hold (default 15)
#   idle_seats_min_count       how many of the counted seats have to be without a task (default 4)
#   idle_seats_repeat_minutes  shortest gap between two notices of one run; also the window in which a
#                              recent all-idle notice keeps this one quiet (default 30)
# Not a positive integer = the default. env: BUSYGUARD_IDLESEATS_MIN / _COUNT / _REPEAT_MIN / _UNKNOWN_MIN
# The counted seats: BUSYGUARD_IDLESEATS_AGENTS (all seven worker seats).
BUSYGUARD_IDLESEATS_MIN=$(_bg_posint "${BUSYGUARD_IDLESEATS_MIN:-$(_read_busy_guard_setting idle_seats_minutes 15)}" 15)
BUSYGUARD_IDLESEATS_COUNT=$(_bg_posint "${BUSYGUARD_IDLESEATS_COUNT:-$(_read_busy_guard_setting idle_seats_min_count 4)}" 4)
BUSYGUARD_IDLESEATS_REPEAT_MIN=$(_bg_posint "${BUSYGUARD_IDLESEATS_REPEAT_MIN:-$(_read_busy_guard_setting idle_seats_repeat_minutes 30)}" 30)
BUSYGUARD_IDLESEATS_UNKNOWN_MIN=$(_bg_posint "${BUSYGUARD_IDLESEATS_UNKNOWN_MIN:-}" 10)
BUSYGUARD_IDLESEATS_AGENTS=${BUSYGUARD_IDLESEATS_AGENTS:-"ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7"}
IDLESEATS_ACK_MAX_SEC=10800   # an acknowledgement silences for three hours at most
# Waiting commands (scripts/wait_check.py, cmd_550). Not settings: env only (for tests).
BUSYGUARD_WAITS_CHECK_SEC=$(_bg_posint "${BUSYGUARD_WAITS_CHECK_SEC:-}" 600)       # every command waits: at most one look in this time
BUSYGUARD_WAITS_TIMEOUT_SEC=$(_bg_posint "${BUSYGUARD_WAITS_TIMEOUT_SEC:-}" 10)    # the tool is cut after this
# ─── Silence notify config (cmd_410 P1) ───
# 陣が待ちに入ったまま殿へ何も上がらぬ時、殿へ 1 通知らせる(_ai_silence_notify。_ai_tick の not_karo の return の直後から呼ばれる)。
# 旗: config/settings.yaml の features.silence_notify_enabled(off|on・既定 off。節も鍵も無ければ off=一切入らぬ)。
# 試験用の口(env。既定は括弧の値): SILENCE_NOTIFY_AFTER_HOURS(3) 無音の時間 / SILENCE_NOTIFY_REPEAT_HOURS(6) 同じ最後の lord_report への再送の最短間隔 /
#   SILENCE_NOTIFY_FROM_HOUR(7)・SILENCE_NOTIFY_TO_HOUR(23) 知らせてよい JST の時(FROM 以上 TO 未満) / SILENCE_NOTIFY_LORD_REPORTS_FILE 読む台帳
SILENCE_NOTIFY_AFTER_HOURS=$(_bg_posint "${SILENCE_NOTIFY_AFTER_HOURS:-3}" 3)
SILENCE_NOTIFY_REPEAT_HOURS=$(_bg_posint "${SILENCE_NOTIFY_REPEAT_HOURS:-6}" 6)
SILENCE_NOTIFY_FROM_HOUR=$(_bg_nonneg "${SILENCE_NOTIFY_FROM_HOUR:-7}" 7)
SILENCE_NOTIFY_TO_HOUR=$(_bg_nonneg "${SILENCE_NOTIFY_TO_HOUR:-23}" 23)
WK_PROMPT_WINDOW=${WK_PROMPT_WINDOW:-7}      # 入力欄を探す範囲(末尾から数えた空行を除く行数)
WK_PENDING_WINDOW=${WK_PENDING_WINDOW:-10}   # 文字を打ちかけの入力欄(折り返しで下へ伸びる)を探す範囲
WK_ABOVE_LINES=${WK_ABOVE_LINES:-4}          # 入力欄の上で作業中の目印を探す行数
WK_BELOW_MAX=${WK_BELOW_MAX:-4}              # 入力欄の下に許す行数(罫線・状態行)
WK_STARTUP_WAIT_TRIES=${WK_STARTUP_WAIT_TRIES:-6}   # /clear 後に待機のプロンプトを待つ回数(5秒ごと)

# ─── Delivery verify config (cmd_309) ───
# 送った文(起動の口上・合図・/clear)が入力欄に残って黙って止まる事故への備え。flag は config/settings.yaml の
# delivery_verify: 節(tick ごとに読む)。節が無い・読めぬ・誤記は off=この節の関数に一切入らず、今の版と同じ振る舞い。
#   mode: off | observe(検知・記録・知らせ。キーは送らぬ) | enforce(予防と、陣の文だけの時の C-u の消しと送り直しも)
#   agents: 空=全員(将軍は mode に関わらず常に除外) / [ashigaru3, ...]=その足軽だけ
#   foreign_karo_minutes(既定10) / foreign_lord_minutes(既定20) / cu_max(既定40)
# 試験用の口(本番では使わぬ。環境変数 または settings.yaml の delivery_verify.test の鍵。どちらかが真なら有効=OR。
# 鍵・環境変数が無ければ全て偽。settings の鍵は tick ごとに読む=見張り役の起こし直し不要):
#   DV_TEST_DISABLE_PREVENT=1  / test.disable_prevent: true   予防(pending の Enter を ours で許す)を切る(検知と送り直しだけを試す)
#   DV_TEST_DROP_RETRY_ENTER=1 / test.drop_retry_enter: true  送り直しの合図の Enter を落とす(送り直しの失敗を試す)
#   DV_TEST_NTFY_TAG=1         / test.ntfy_tag: true          殿への ntfy の本文の頭に [試験] を付ける
DV_MODE=off
DV_AGENTS=-
DV_FOREIGN_KARO_MIN=10
DV_FOREIGN_LORD_MIN=20
DV_CU_MAX=40
DV_T=000   # settings の test 鍵(disable_prevent・drop_retry_enter・ntfy_tag の順に 0/1)。_dv_load が毎回入れ直す

_now_epoch() { echo "${INBOX_WATCHER_TEST_NOW:-$(date +%s)}"; }

# ─── Nudge throttle ───
# Avoid spamming the same "inboxN" into the pane every timeout tick.
LAST_NUDGE_TS=${LAST_NUDGE_TS:-0}
LAST_NUDGE_COUNT=${LAST_NUDGE_COUNT:-""}
NUDGE_COOLDOWN_SEC=${NUDGE_COOLDOWN_SEC:-60}
# Codex は「思考中に入力が入ると即拾う」挙動があり、思考がループすることがあるため長めにする。
NUDGE_COOLDOWN_SEC_CODEX=${NUDGE_COOLDOWN_SEC_CODEX:-300}
# OpenCode/局所LLM は応答が遅く、推論中の send-keys 連打が TUI の PTY を壊す。長めに間引く。
NUDGE_COOLDOWN_SEC_OPENCODE=${NUDGE_COOLDOWN_SEC_OPENCODE:-300}

reset_nudge_throttle() {
    LAST_NUDGE_TS=0
    LAST_NUDGE_COUNT=""
}

acquire_inbox_lock() {
    local lock_dir="${LOCKFILE}.d"
    local i=0

    while ! mkdir "$lock_dir" 2>/dev/null; do
        sleep 0.1
        i=$((i + 1))
        [ "$i" -ge 300 ] && return 1
    done

    if command -v flock &>/dev/null; then
        flock -x 200 || {
            rmdir "$lock_dir" 2>/dev/null
            return 1
        }
    fi
}

release_inbox_lock() {
    rmdir "${LOCKFILE}.d" 2>/dev/null || true
}

# ─── Context reset tracking ───
# Tracks whether we've sent /new or /clear for the current task_assigned batch.
# Resets to 0 when all messages are read (FIRST_UNREAD_SEEN → 0).
NEW_CONTEXT_SENT=${NEW_CONTEXT_SENT:-0}
# cmd_542: since when the context reset of a new task has been waiting for a busy seat (0 = not waiting). After
# CTX_RESET_GIVE_UP_SEC it is given up: a seat busy that long has most likely taken up the new task already, and a
# late /clear would wipe that work. The nudge still goes.
CTX_BUSY_SINCE=0
CTX_RESET_GIVE_UP_SEC=${BUSYGUARD_CTXRESET_GIVE_UP_SEC:-600}
[[ "$CTX_RESET_GIVE_UP_SEC" =~ ^[1-9][0-9]*$ ]] || CTX_RESET_GIVE_UP_SEC=600
# Tracks whether we sent a startup prompt (Codex) that includes full recovery.
# When set, skip follow-up nudge for this cycle (agent already knows what to do).
STARTUP_PROMPT_SENT=${STARTUP_PROMPT_SENT:-0}

# ─── Phase feature flags (cmd_107 Phase 1/2/3) ───
# ASW_PHASE:
#   1 = self-watch base (compatible)
#   2 = disable normal nudge by default
#   3 = FINAL_ESCALATION_ONLY (send-keys is fallback only)
ASW_PHASE=${ASW_PHASE:-2}
ASW_DISABLE_NORMAL_NUDGE=${ASW_DISABLE_NORMAL_NUDGE:-$([ "${ASW_PHASE}" -ge 2 ] && echo 1 || echo 0)}
ASW_FINAL_ESCALATION_ONLY=${ASW_FINAL_ESCALATION_ONLY:-$([ "${ASW_PHASE}" -ge 3 ] && echo 1 || echo 0)}
FINAL_ESCALATION_ONLY=${FINAL_ESCALATION_ONLY:-$ASW_FINAL_ESCALATION_ONLY}
ASW_NO_IDLE_FULL_READ=${ASW_NO_IDLE_FULL_READ:-1}
# Optional safety toggles:
# - ASW_DISABLE_ESCALATION=1: disable phase2/phase3 escalation actions
# - ASW_PROCESS_TIMEOUT=0: do not process unread on timeout ticks (event-only)
ASW_DISABLE_ESCALATION=${ASW_DISABLE_ESCALATION:-0}
ASW_PROCESS_TIMEOUT=${ASW_PROCESS_TIMEOUT:-1}

# ─── Metrics hooks (FR-006 / NFR-003) ───
# unread_latency_sec / read_count / estimated_tokens are intentionally explicit
READ_COUNT=${READ_COUNT:-0}
READ_BYTES_TOTAL=${READ_BYTES_TOTAL:-0}
ESTIMATED_TOKENS_TOTAL=${ESTIMATED_TOKENS_TOTAL:-0}
METRICS_FILE=${METRICS_FILE:-${SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}/queue/metrics/${AGENT_ID:-unknown}_selfwatch.yaml}

update_metrics() {
    local bytes_read="${1:-0}"
    local now
    now=$(date +%s)

    READ_COUNT=$((READ_COUNT + 1))
    READ_BYTES_TOTAL=$((READ_BYTES_TOTAL + bytes_read))
    ESTIMATED_TOKENS_TOTAL=$((ESTIMATED_TOKENS_TOTAL + ((bytes_read + 3) / 4)))

    local unread_latency_sec=0
    if [ "$FIRST_UNREAD_SEEN" -gt 0 ] 2>/dev/null; then
        unread_latency_sec=$((now - FIRST_UNREAD_SEEN))
    fi

    mkdir -p "$(dirname "$METRICS_FILE")" 2>/dev/null || true
    cat > "$METRICS_FILE" <<EOF
agent_id: "${AGENT_ID:-unknown}"
timestamp: "$(date '+%Y-%m-%dT%H:%M:%S%z')"
unread_latency_sec: $unread_latency_sec
read_count: $READ_COUNT
bytes_read: $READ_BYTES_TOTAL
estimated_tokens: $ESTIMATED_TOKENS_TOTAL
EOF
    # cmd_085 Phase2 item3: append-only history for cross-session/cross-cmd analysis.
    local hist_file="${SCRIPT_DIR}/queue/metrics/${AGENT_ID:-unknown}_selfwatch_history.jsonl"
    mkdir -p "$(dirname "$hist_file")" 2>/dev/null || true
    printf '{"ts":"%s","agent_id":"%s","unread_latency_sec":%s,"read_count":%s,"bytes_read":%s}\n' \
        "$(date -Iseconds)" "${AGENT_ID:-unknown}" "$unread_latency_sec" "$READ_COUNT" "$READ_BYTES_TOTAL" \
        >> "$hist_file" 2>/dev/null || true
}

disable_normal_nudge() {
    # Phase 2+: suppress nudge ONLY when agent is busy.
    # If agent is idle, nudge is needed (stop hook won't fire for idle agents).
    if [ "${ASW_DISABLE_NORMAL_NUDGE:-0}" != "1" ]; then
        return 1  # Phase 1: never suppress
    fi
    # Phase 2+: check if agent is idle via flag file
    if [ -f "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}" ]; then
        return 1  # Agent is IDLE → don't suppress, send nudge
    fi
    return 0  # Agent is BUSY → suppress, stop hook will deliver
}

should_throttle_nudge() {
    local unread_count="${1:-0}"
    local now
    now=$(date +%s)

    local effective_cli
    effective_cli=$(get_effective_cli_type)

    local cooldown_sec="${NUDGE_COOLDOWN_SEC:-60}"
    if [[ "$effective_cli" == "codex" ]]; then
        cooldown_sec="${NUDGE_COOLDOWN_SEC_CODEX:-300}"
    elif [[ "$effective_cli" == "opencode" ]]; then
        # OpenCode/local LLM: slow inference; throttle send-keys hard to protect the TUI PTY.
        cooldown_sec="${NUDGE_COOLDOWN_SEC_OPENCODE:-300}"
    elif [[ "$effective_cli" == "claude" ]]; then
        # Claude Code: same cooldown as default (60s).
        # Stop hook is supplementary, not primary — nudge immediately.
        cooldown_sec="${NUDGE_COOLDOWN_SEC_CLAUDE:-60}"
    fi

    # Standard throttle: skip if same count within cooldown window.
    if [ "${LAST_NUDGE_COUNT:-}" = "$unread_count" ] && [ "${LAST_NUDGE_TS:-0}" -gt 0 ]; then
        local age=$((now - LAST_NUDGE_TS))
        if [ "$age" -lt "${cooldown_sec}" ]; then
            echo "[$(date)] [SKIP] Throttling nudge for $AGENT_ID: inbox${unread_count} (${age}s < ${cooldown_sec}s, cli=$effective_cli)" >&2
            return 0
        fi
    fi

    LAST_NUDGE_COUNT="$unread_count"
    LAST_NUDGE_TS="$now"
    return 1
}

is_valid_cli_type() {
    case "${1:-}" in
        claude|codex|copilot|kimi|opencode|antigravity|gemini|agy) return 0 ;;
        *) return 1 ;;
    esac
}

normalize_watcher_cli_type() {
    case "${1:-}" in
        gemini|agy) echo "antigravity" ;;
        *) echo "${1:-}" ;;
    esac
}

get_effective_cli_type() {
    local pane_cli_raw=""
    local pane_cli=""

    pane_cli_raw=$(timeout 2 tmux show-options -p -t "$PANE_TARGET" -v @agent_cli 2>/dev/null || true)
    pane_cli=$(echo "$pane_cli_raw" | tr -d '\r' | head -n1 | tr -d '[:space:]')

    if is_valid_cli_type "$pane_cli"; then
        pane_cli=$(normalize_watcher_cli_type "$pane_cli")
        local arg_cli
        arg_cli=$(normalize_watcher_cli_type "${CLI_TYPE:-}")
        if is_valid_cli_type "${CLI_TYPE:-}" && [ "$pane_cli" != "$arg_cli" ]; then
            echo "[$(date)] [WARN] CLI drift detected for $AGENT_ID: arg=${CLI_TYPE}, pane=${pane_cli}. Using pane value." >&2
        fi
        echo "$pane_cli"
        return 0
    fi

    if is_valid_cli_type "${CLI_TYPE:-}"; then
        if [ -n "$pane_cli" ]; then
            echo "[$(date)] [WARN] Invalid pane @agent_cli for $AGENT_ID: '${pane_cli}'. Falling back to arg=${CLI_TYPE}." >&2
        fi
        normalize_watcher_cli_type "${CLI_TYPE}"
        return 0
    fi

    # Fail-closed: when CLI is unknown, take codex-safe path (no C-c, /clear->/new)
    echo "[$(date)] [WARN] CLI unresolved for $AGENT_ID (pane='${pane_cli:-<empty>}', arg='${CLI_TYPE:-<empty>}'). Fallback=codex-safe." >&2
    echo "codex"
}

normalize_special_command() {
    local msg_type="${1:-}"
    local raw_content="${2:-}"

    case "$msg_type" in
        clear_command)
            echo "/clear"
            ;;
        model_switch)
            if [[ "$raw_content" =~ ^/model[[:space:]]+[^[:space:]].* ]]; then
                echo "$raw_content"
            else
                echo "[$(date)] [SKIP] Invalid model_switch payload for $AGENT_ID: ${raw_content:-<empty>}" >&2
            fi
            ;;
        cli_restart)
            # cli_restart is handled externally by switch_cli.sh, not via send_cli_command.
            # Emit a marker so the main loop can call switch_cli.sh.
            echo "__CLI_RESTART__:${raw_content}"
            ;;
    esac
}

enqueue_recovery_task_assigned() {
    (
        # acquire_inbox_lock also takes flock when available.
        if ! acquire_inbox_lock; then
            echo "ERROR"
            exit 0
        fi
        trap release_inbox_lock EXIT
        INBOX_PATH="$INBOX" AGENT_ID="$AGENT_ID" "$SCRIPT_DIR/.venv/bin/python3" - << 'PY'
import datetime
import os
import uuid
import yaml

inbox = os.environ.get("INBOX_PATH", "")
agent_id = os.environ.get("AGENT_ID", "agent")

try:
    with open(inbox, "r", encoding="utf-8") as f:
        data = yaml.safe_load(f) or {}

    messages = data.get("messages", []) or []

    # Dedup guard: keep only one pending auto-recovery hint at a time.
    for m in reversed(messages):
        if (
            m.get("from") == "inbox_watcher"
            and m.get("type") == "task_assigned"
            and m.get("read", False) is False
            and "[auto-recovery]" in (m.get("content") or "")
        ):
            print("SKIP_DUPLICATE")
            raise SystemExit(0)

    # Task YAML status guard: a done, cancelled or idle task leaves nothing to resume, so no message (cmd_541).
    # This also prevents restarting a task that Karo intentionally cancelled via clear_command.
    # Task files keep status under task: (cmd_541); the older top-level status is still read when that one is absent.
    task_yaml_path = os.path.join(
        os.path.dirname(os.path.dirname(inbox)), "tasks", f"{agent_id}.yaml"
    )
    if os.path.exists(task_yaml_path):
        try:
            with open(task_yaml_path, "r", encoding="utf-8") as tf:
                task_data = yaml.safe_load(tf) or {}
            task = task_data.get("task")
            raw_status = task.get("status") if isinstance(task, dict) else None
            if raw_status is None:
                raw_status = task_data.get("status")
            task_status = str(raw_status or "").strip().strip("'\"")
            if task_status in ("done", "cancelled", "idle"):
                print(f"SKIP_CANCELLED:{task_status}")
                raise SystemExit(0)
        except SystemExit:
            raise
        except Exception:
            pass  # If task YAML is unreadable, proceed with auto-recovery as safety net

    now = datetime.datetime.now(datetime.timezone.utc).astimezone()
    # Persona re-establishment on /clear is handled by SessionStart hook
    # (scripts/session_start_hook.sh, matcher=clear). Auto-recovery message only
    # ensures task resumption after the /clear inbox nudge is consumed.
    # The coordinator has no task file (queue/tasks/karo.yaml does not exist): point it at its state file instead.
    if agent_id == "karo":
        recovery_text = (
            "[auto-recovery] /clear 後の再着手通知。"
            "queue/karo_state.yaml と queue/inbox/karo.yaml を再読し、動いている cmd を再開せよ。"
        )
    else:
        recovery_text = (
            f"[auto-recovery] /clear 後の再着手通知。"
            f"queue/tasks/{agent_id}.yaml を再読し、assigned タスクを即時再開せよ。"
        )
    msg = {
        "content": recovery_text,
        "from": "inbox_watcher",
        "id": f"msg_auto_recovery_{now.strftime('%Y%m%d_%H%M%S')}_{uuid.uuid4().hex[:8]}",
        "read": False,
        "timestamp": now.replace(microsecond=0).isoformat(),
        "type": "task_assigned",
    }
    messages.append(msg)
    data["messages"] = messages

    tmp_path = f"{inbox}.tmp.{os.getpid()}"
    with open(tmp_path, "w", encoding="utf-8") as f:
        yaml.safe_dump(
            data,
            f,
            default_flow_style=False,
            allow_unicode=True,
            sort_keys=False,
        )
    os.replace(tmp_path, inbox)
    print(msg["id"])
except Exception:
    # Best-effort safety net only. Primary /clear delivery must not fail here.
    print("ERROR")
PY
    ) 200>"$LOCKFILE" 2>/dev/null
}

no_idle_full_read() {
    local trigger="${1:-timeout}"
    [ "${ASW_NO_IDLE_FULL_READ:-1}" = "1" ] || return 1
    [ "$trigger" = "timeout" ] || return 1
    [ "${FIRST_UNREAD_SEEN:-0}" -eq 0 ] || return 1
    return 0
}

# summary-first: unread_count fast-path before full read
# cmd_126 Part 1: read/parse failure must NOT be collapsed into "count: 0"
# (0 is indistinguishable from "all read" and drives escalation-reset /
# idle-flag logic downstream). On failure we emit count:null + error:true
# and log a diagnostic to stderr; the caller (process_unread) must treat
# this as "unknown" and fall back to the full read, never as unread=0.
get_unread_count_fast() {
    INBOX_PATH="$INBOX" "$SCRIPT_DIR/.venv/bin/python3" - << 'PY'
import json
import os
import sys
import yaml

inbox = os.environ.get("INBOX_PATH", "")
try:
    with open(inbox, "r", encoding="utf-8") as f:
        data = yaml.safe_load(f) or {}
    messages = data.get("messages", []) or []
    latest = messages[-1] if messages else {}
    unread_count = sum(1 for m in messages if not m.get("read", False))
    latest_content = latest.get("content", "")
    print(json.dumps({
        "count": unread_count,
        "latest_content": latest_content,
        "latest_cmd_id": latest.get("cmd_id") or "",
        "latest_task_id": latest.get("task_id") or "",
        "error": False,
    }))
except Exception as e:
    print(f"[ERROR] [unread_count_fast] read/parse failed for {inbox!r}: {type(e).__name__}: {e}", file=sys.stderr)
    print(json.dumps({
        "count": None,
        "latest_content": "",
        "latest_cmd_id": "",
        "latest_task_id": "",
        "error": True,
        "error_reason": type(e).__name__,
    }))
PY
}

# ─── Extract unread message info ───
# Returns JSON lines: {"count": N, "has_special": true/false, "specials": [...]}
# Test anchor for bats awk pattern: get_unread_info\\(\\)
get_unread_info() {
    (
        # acquire_inbox_lock also takes flock when available.
        # cmd_126 Part 1: lock-acquire failure is a read failure, not "all read".
        # count:null + error:true signals this to process_unread(), which must
        # not perform escalation-reset or idle-flag work on this result.
        if ! acquire_inbox_lock; then
            echo "[$(date)] [ERROR] get_unread_info: failed to acquire inbox lock for ${AGENT_ID:-unknown} — NOT treating as unread=0" >&2
            echo '{"count": null, "specials": [], "error": true, "error_reason": "lock_failed"}'
            exit 0
        fi
        trap release_inbox_lock EXIT
        INBOX_PATH="$INBOX" HELD_DIR="$BUSYGUARD_STATE_DIR" HELD_AGENT="${AGENT_ID:-}" HELD_NOW="$(_now_epoch)" \
            HELD_DROP="$(_held_drop_mode)" \
            "$SCRIPT_DIR/.venv/bin/python3" - << 'PY'
import datetime
import json
import os
import re
import sys
import yaml

inbox = os.environ.get("INBOX_PATH", "")
held_dir = os.environ.get("HELD_DIR", "")
agent = os.environ.get("HELD_AGENT", "")


def hold(kind, command):
    # Keep one pending entry per kind. A newer request joins it: the start time and the
    # "already notified" marks stay, and the retry wait is dropped.
    os.makedirs(held_dir, exist_ok=True)
    path = os.path.join(held_dir, f"{agent}.{kind}_pending")
    kv = {}
    if os.path.exists(path):
        with open(path, "r", encoding="utf-8") as f:
            kv = dict(line.rstrip("\n").split("=", 1) for line in f if "=" in line)
    kv.setdefault("since", os.environ.get("HELD_NOW", "0"))
    kv["cmd"] = command
    kv["fail_at"] = "0"
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write("".join(f"{k}={v}\n" for k, v in kv.items()))
    os.replace(tmp, path)


def note_clear_task(message):
    # features.held_clear_drop: which task the newest clear_command hands over, and since when. Without
    # this file the pending /clear is always sent, so every failure here is left as "no file".
    path = os.path.join(held_dir, f"{agent}.clear_task")
    try:
        if os.path.exists(path):
            os.unlink(path)
        if os.environ.get("HELD_DROP") != "on":
            return
        task_id = str(message.get("task_id") or "").strip()
        # armed = when the request was sent: the seat can see the new task before this watcher reads it
        now = int(os.environ.get("HELD_NOW", "0"))
        try:
            now = min(now, int(datetime.datetime.fromisoformat(str(message.get("timestamp"))).timestamp()))
        except ValueError:
            pass
        with open(path, "w", encoding="utf-8") as f:
            f.write(f"task_id={task_id}\narmed={now}\n")
    except (OSError, ValueError) as e:
        print(f"[HELD-STATE-FAIL] agent={agent} could not note the task of the pending /clear: {e}", file=sys.stderr)


try:
    with open(inbox, "r", encoding="utf-8") as f:
        data = yaml.safe_load(f) or {}

    messages = data.get("messages", []) or []
    unread = [m for m in messages if not m.get("read", False)]
    special_types = ("clear_command", "model_switch", "cli_restart")
    specials = [m for m in unread if m.get("type") in special_types]

    # Persist what has to be sent BEFORE the message is marked read: if this fails, the
    # inbox stays untouched and the next cycle tries again. The shogun pane is never driven.
    if agent != "shogun":
        for m in specials:
            if m.get("type") == "clear_command":
                hold("clear", "/clear")
                note_clear_task(m)
            elif m.get("type") == "model_switch":
                text = (m.get("content", "") or "").replace("\t", " ").replace("\n", " ").strip()
                if re.match(r"/model\s+\S", text):
                    hold("model", text)

    if specials:
        for m in messages:
            if not m.get("read", False) and m.get("type") in special_types:
                m["read"] = True

        tmp_path = f"{inbox}.tmp.{os.getpid()}"
        with open(tmp_path, "w", encoding="utf-8") as f:
            yaml.safe_dump(
                data,
                f,
                default_flow_style=False,
                allow_unicode=True,
                sort_keys=False,
            )
        os.replace(tmp_path, inbox)

    normal_count = len(unread) - len(specials)
    normal_msgs = [m for m in unread if m.get("type") not in special_types]
    has_task_assigned = any(m.get("type") == "task_assigned" for m in normal_msgs)
    # cmd_252: 見張り役自身が出した『待機停滞の1段目』(info / from=inbox_watcher)の未読数
    stall_notice_count = sum(1 for m in normal_msgs if m.get("type") == "info" and m.get("from") == "inbox_watcher")
    latest = messages[-1] if messages else {}
    latest_content = latest.get("content", "")
    payload = {
        "count": normal_count,
        "has_task_assigned": has_task_assigned,
        "stall_notice_count": stall_notice_count,
        "specials": [{"type": m.get("type", ""), "content": m.get("content", "")} for m in specials],
        "latest_content": latest_content,
        "latest_cmd_id": latest.get("cmd_id") or "",
        "latest_task_id": latest.get("task_id") or "",
        "error": False,
    }
    print(json.dumps(payload))
except Exception as e:
    print(f"[ERROR] [unread_info] read/parse failed for {inbox!r}: {type(e).__name__}: {e}", file=sys.stderr)
    print(json.dumps({
        "count": None,
        "specials": [],
        "error": True,
        "error_reason": type(e).__name__,
    }))
PY
    ) 200>"$LOCKFILE"
}

# cmd_126 Part 1: shared error-signal check for get_unread_count_fast /
# get_unread_info JSON payloads. Prints "0" only when the payload parses
# AND explicitly says error:false. Any parse failure or missing/true error
# field prints "1" (fail-safe: unknown is treated as a failure, never as
# "no error").
json_is_error() {
    echo "$1" | "$SCRIPT_DIR/.venv/bin/python3" -c "
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    print(1)
else:
    print(1 if d.get('error') else 0)
" 2>/dev/null
}

# ─── Key gate (cmd_231 工程B / 殿命 S-19 追補 00:20) ───────────────────────────────────────
# 見張り役がキー(起こしの文字・Enter・Escape・C-u・C-c・/clear・起動の口上 ほか全て)を送ってよいのは、
# 『送る直前に画面を見て、待機中のプロンプトと言い切れるとき』だけ。許すものだけを数える形で、
# 確認画面を見分けて避ける形ではない。待機の目印ファイル(idle flag)は参考にとどめ、根拠にしない。
# 送信口は全て wk_send_keys を通る(この関数群の外に tmux send-keys を書かぬこと。T-KG-S1 が数える)。

# wk_screen_class [empty|pending] — 画面の分類。待機と言い切れる条件はここ1箇所に集約する。
#   idle         待機中のプロンプト。次を全て満たす:
#                 ①画面を取れた  ②末尾 WK_PROMPT_WINDOW 行(空行除く)に入力欄(❯ / › / 枠内の >)がある
#                 ③入力欄の上 WK_ABOVE_LINES 行と下の全行に、作業中の目印(WK_WORKING_RE)も確認画面の文言
#                  (BUSYGUARD_CONFIRM_RE)も無く、最終行が『esc to interrupt』等の作業中の状態行でない
#                 ④入力欄の下が WK_BELOW_MAX 行以内(罫線・状態行だけ)
#                 ⑤mode=empty: 入力欄が空、または自分が打った nudge の打ち残し(inboxN)のみ
#                  mode=pending: 自分が打った列の途中(入力欄に文字があってよい。下へ折り返す分だけ窓を広げる)
#   confirm      確認画面(許可待ち・Dangerous 確認 ほか): BUSYGUARD_CONFIRM_RE に合い、最終行が作業中の状態行でない
#   working      作業中の目印(WK_WORKING_RE / 最終行の状態行)
#   undetermined 画面は取れたが待機と言い切れぬ(空画面・入力欄が無い・入力欄に見慣れぬ文字・余計な行・見慣れぬ状態)
# 薄字の例外(S-23/S-24): 待機中の Claude Code は入力欄に薄字(SGR 2)の提案文『Try "…"』等を出す。画面は -e つきで取り、
#   入力欄の文字が『見える字の全てが薄字(SGR 2・属性が読める)』と証明できるときに限り、その提案文を空と見なす。
#   通常の字が1字でも混じる・属性が読めぬ(コロン区切りの SGR・未知の制御列)・薄字の字が無い は従来どおり undetermined=送らぬ。
#   確認画面・作業中の判定は薄字の判定より先に行う(提案文があっても確認画面・作業中は送らぬ)。
#   failed       画面を取れなかった(pane不在・capture失敗・timeout)
# idle 以外は全て『送らない』。判別不能・取得失敗は送らない側に倒れる。
# wk_strip_ansi — 標準入力の制御列(SGR ほかの CSI・OSC)を落とし、NBSP を空白にして出す(行数は変えぬ)
wk_strip_ansi() {
    LC_ALL=C sed -E $'s/\x1b\\[[0-9;:?<=>]*[ -/]*[@-~]//g; s/\x1b\\][^\x07\x1b]*(\x07|\x1b\\\\)//g; s/\xc2\xa0/ /g'
}

# wk_prompt_is_dim_placeholder <入力欄の行(属性つきの生)> — 0=入力欄の見える字が全て薄字(SGR 2)と証明できた。
# 先頭の入力欄の印(❯ ›)までは読み飛ばし、以降の字を1字ずつ見る。薄字でない字が1字でもある・見える字が無い・
# 読めぬ属性(コロン区切りの SGR)や未知の制御列がある、のいずれかなら 1(=証明できぬ=従来どおり送らぬ)。
wk_prompt_is_dim_placeholder() {
    local s="$1" nb=$'\xc2\xa0'
    s="${s//$nb/ }"
    local glyph_re='(❯|›)'
    if [[ "$s" =~ $glyph_re ]]; then
        s="${s#*"${BASH_REMATCH[1]}"}"
    else
        return 1
    fi
    local dim=0 saw=0 i=0 k n=${#s} ch rest params
    local -a P
    local sgr_re=$'^\x1b\\[([0-9;:]*)m' csi_re=$'^\x1b\\[[0-9;:?]*[ -/]*[@-~]'
    while [ "$i" -lt "$n" ]; do
        ch="${s:i:1}"
        if [ "$ch" = $'\x1b' ]; then
            rest="${s:i}"
            if [[ "$rest" =~ $sgr_re ]]; then
                params="${BASH_REMATCH[1]}"
                i=$((i + ${#BASH_REMATCH[0]}))
                if [[ "$params" == *:* ]]; then return 1; fi
                IFS=';' read -ra P <<< "$params"
                if [ "${#P[@]}" -eq 0 ]; then dim=0; fi
                k=0
                while [ "$k" -lt "${#P[@]}" ]; do
                    case "${P[k]:-0}" in
                        0) dim=0 ;;
                        2) dim=1 ;;
                        22) dim=0 ;;
                        38|48|58)   # 色の指定。後ろの 5;n(2つ)・2;r;g;b(4つ)は色の引数ゆえ、薄字の 2 と取り違えぬ
                            if [ "${P[k+1]:-}" = "5" ]; then k=$((k + 2))
                            elif [ "${P[k+1]:-}" = "2" ]; then k=$((k + 4)); fi ;;
                    esac
                    k=$((k + 1))
                done
                continue
            elif [[ "$rest" =~ $csi_re ]]; then
                i=$((i + ${#BASH_REMATCH[0]}))
                continue
            fi
            return 1
        fi
        if [[ "$ch" != [[:space:]] ]]; then
            if [ "$dim" -ne 1 ]; then return 1; fi
            saw=1
        fi
        i=$((i + 1))
    done
    [ "$saw" -eq 1 ]
}

WK_PROMPT_RE='^([[:space:]]|│|\|)*(❯|›)(.*)$'
WK_PROMPT_BOX_RE='^[[:space:]]*│[[:space:]]*>(.*)$'
WK_BUSYBAR_RE='esc to interrupt|ctrl\+c to (stop|interrupt)'
WK_WORKING_RE='esc to |ctrl\+c to |…[[:space:]]*\(|\.\.\.[[:space:]]*\(|Compacting conversation|background terminal running'
# _wk_prompt_above_frame <row> — 0 when row (an index into the caller's L array of non-blank plain rows) lies above
# the upper rule of the input box. Uses the same two-rule reading as wk_input_box: the lower rule is the last rule
# among the final 4 rows, the upper rule the first one above it within 14 rows, each a run of 8 or more box-drawing
# dashes (an optional `↑ N more` may sit in the upper rule). 1 when no frame can be read.
_wk_prompt_above_frame() {
    local row="$1" n=${#L[@]} i l d b=-1 u=-1 lo
    lo=$((n - 4)); if [ "$lo" -lt 0 ]; then lo=0; fi
    for ((i = n - 1; i >= lo; i--)); do
        l="${L[i]//─/$'\x01'}"; l="${l//↑/$'\x02'}"; l="${l//↓/$'\x03'}"
        if [[ "$l" =~ $_WK_BOX_BORDER_RE ]]; then
            d="${l//[^$'\x01']/}"
            if [ "${#d}" -ge 8 ]; then b=$i; break; fi
        fi
    done
    [ "$b" -ge 0 ] || return 1
    lo=$((b - 14)); if [ "$lo" -lt 0 ]; then lo=0; fi
    for ((i = b - 1; i >= lo; i--)); do
        l="${L[i]//─/$'\x01'}"; l="${l//↑/$'\x02'}"; l="${l//↓/$'\x03'}"
        if [[ "$l" =~ $_WK_BOX_BORDER_RE ]]; then
            d="${l//[^$'\x01']/}"
            if [ "${#d}" -ge 8 ]; then u=$i; break; fi
        fi
    done
    [ "$u" -ge 0 ] || return 1
    [ "$row" -lt "$u" ]
}
_wk_classify() {
    local mode="${1:-empty}"
    WK_PLACEHOLDER=0
    WK_CLASS_RESULT=undetermined
    WK_PROMPT_TEXT=""
    WK_PROMPT_RAW=""
    local cap rc=0
    # 1回の取得(-e つき)から、属性を落とした文字列と属性つきの生の行を同じ画面で得る(取得の間のずれを避ける)
    cap=$(timeout 2 tmux capture-pane -t "$PANE_TARGET" -p -e 2>/dev/null) || rc=$?
    if [ "$rc" -ne 0 ]; then WK_CLASS_RESULT=failed; return 0; fi

    local -a L=() RAWL=() RAWALL=() PLNALL=()
    local line i2 rawline
    mapfile -t RAWALL <<< "$cap"
    mapfile -t PLNALL < <(wk_strip_ansi <<< "$cap")
    for ((i2 = 0; i2 < ${#PLNALL[@]}; i2++)); do
        line="${PLNALL[i2]}"
        rawline="${RAWALL[i2]:-}"
        line="${line%"${line##*[![:space:]]}"}"
        if [ -n "$line" ]; then L+=("$line"); RAWL+=("$rawline"); fi
    done
    local n=${#L[@]}
    if [ "$n" -eq 0 ]; then WK_CLASS_RESULT=undetermined; return 0; fi

    local window="$WK_PROMPT_WINDOW" below_max="$WK_BELOW_MAX"
    if [ "$mode" = "pending" ]; then window="$WK_PENDING_WINDOW"; below_max=12; fi

    # 入力欄: 窓の中で最後にある行
    local pi=-1 i lo=$((n - window)) text=""
    if [ "$lo" -lt 0 ]; then lo=0; fi
    for ((i = n - 1; i >= lo; i--)); do
        if [[ "${L[i]}" =~ $WK_PROMPT_RE ]]; then text="${BASH_REMATCH[3]}"; pi=$i; break; fi
        if [[ "${L[i]}" =~ $WK_PROMPT_BOX_RE ]]; then text="${BASH_REMATCH[1]}"; pi=$i; break; fi
    done

    local last="${L[n-1]}" region="" start
    if [ "$pi" -lt 0 ]; then
        # 入力欄が見えぬ: 待機とは言えぬ。知らせ分けのため、末尾8行から確認画面/作業中/不明を見分ける
        start=$((n - 8)); if [ "$start" -lt 0 ]; then start=0; fi
        region=$(printf '%s\n' "${L[@]:$start}")
        if grep -qiE -- "$WK_BUSYBAR_RE" <<< "$last"; then WK_CLASS_RESULT=working; return 0; fi
        if grep -qiE -- "$BUSYGUARD_CONFIRM_RE" <<< "$region"; then WK_CLASS_RESULT=confirm; return 0; fi
        if grep -qiE -- "$WK_WORKING_RE" <<< "$region"; then WK_CLASS_RESULT=working; return 0; fi
        WK_CLASS_RESULT=undetermined; return 0
    fi

    # 入力欄の文字を整える(前後の空白・枠線を落とす)
    text="${text#"${text%%[![:space:]]*}"}"
    local t2
    while :; do
        t2="${text%[[:space:]]}"; t2="${t2%│}"; t2="${t2%|}"
        if [ "$t2" = "$text" ]; then break; fi
        text="$t2"
    done
    WK_PROMPT_TEXT="$text"   # cmd_274: 入力欄の文字(整えた後)。合図の Enter の直前の確かめが読む
    WK_PROMPT_RAW="${RAWL[pi]}"   # cmd_309 J: 入力欄の行(属性つきの生)。打つ前の読みが薄字の提案文かを後から判じる

    # 入力欄の上 WK_ABOVE_LINES 行 + 入力欄の文字 + 入力欄より下の全行
    start=$((pi - WK_ABOVE_LINES)); if [ "$start" -lt 0 ]; then start=0; fi
    if [ "$start" -lt "$pi" ]; then region=$(printf '%s\n' "${L[@]:$start:$((pi - start))}"); fi
    region+=$'\n'"$text"
    if [ "$((n - 1))" -gt "$pi" ]; then region+=$'\n'"$(printf '%s\n' "${L[@]:$((pi + 1))}")"; fi

    if grep -qiE -- "$WK_BUSYBAR_RE" <<< "$last"; then WK_CLASS_RESULT=working; return 0; fi
    if grep -qiE -- "$BUSYGUARD_CONFIRM_RE" <<< "$region"; then WK_CLASS_RESULT=confirm; return 0; fi
    if grep -qiE -- "$WK_WORKING_RE" <<< "$region"; then WK_CLASS_RESULT=working; return 0; fi
    if [ "$((n - 1 - pi))" -gt "$below_max" ]; then WK_CLASS_RESULT=undetermined; return 0; fi
    # The input box sits between two horizontal rules. A prompt row above the upper rule is conversation history,
    # not the input box (the box's own prompt is folded out of view): never read it as the input line.
    # No readable frame (other CLIs, bare test panes) keeps the reading above. This only turns idle into undetermined.
    if _wk_prompt_above_frame "$pi"; then WK_CLASS_RESULT=undetermined; return 0; fi
    if [ "$mode" = "pending" ]; then WK_CLASS_RESULT=idle; return 0; fi
    if [ -z "$text" ] || [[ "$text" =~ ^inbox[0-9]+$ ]]; then WK_CLASS_RESULT=idle; return 0; fi
    # cmd_274: lord_reports の合図の打ち残し(Enter が落ちて文面だけが残った)。30分 ntfy の『待機中か』の判定だけが
    # WK_ALLOW_LR_NUDGE=1 で許す(キーを送る側 wk_gate・wk_send_keys は許さぬ=合図の再送はせぬ)
    if [ "${WK_ALLOW_LR_NUDGE:-0}" = "1" ] && [ -n "${LORD_REPORTS_NUDGE:-}" ] && [ "$text" = "$LORD_REPORTS_NUDGE" ]; then
        WK_CLASS_RESULT=idle; return 0
    fi
    # 薄字の例外: 入力欄の文字が全て薄字(SGR 2)と証明できるときだけ、提案文として空と見なす
    if wk_prompt_is_dim_placeholder "${RAWL[pi]}"; then WK_PLACEHOLDER=1; WK_CLASS_RESULT=idle; return 0; fi
    WK_CLASS_RESULT=undetermined
}

# 分類の結果は WK_CLASS_RESULT、薄字の例外で idle にしたかは WK_PLACEHOLDER(1/0)。サブシェルを介さず現在の shell に残す。
WK_CLASS_RESULT=""
WK_PLACEHOLDER=0
WK_PROMPT_TEXT=""        # 直近の分類で読んだ入力欄の文字(整えた後。入力欄が見えねば空)
WK_PROMPT_RAW=""         # 直近の分類で読んだ入力欄の行(属性つきの生。入力欄が見えねば空)
WK_ALLOW_LR_NUDGE=0      # 1=入力欄が lord_reports の合図の文面だけでも idle と見なす(30分 ntfy の判定専用)
# wk_screen_class [empty|pending] — 分類を標準出力へ(試験・知らせ用)
wk_screen_class() { _wk_classify "$@"; echo "$WK_CLASS_RESULT"; }

# _wk_save_screen_copy — before an escalation /clear, keep a copy of the pane (capture-pane -p -e; read only, no key is sent)
# under logs/watcher_screens/<agent>_<YYYYMMDD_HHMMSS>.ansi so the screen that was judged idle can be looked at afterwards.
# Only the newest WK_SCREEN_COPY_KEEP copies of this agent are kept (older ones are removed). Never fails the caller.
WK_SCREEN_COPY_DIR=${WK_SCREEN_COPY_DIR:-${SCRIPT_DIR}/logs/watcher_screens}
WK_SCREEN_COPY_KEEP=$(_bg_posint "${WK_SCREEN_COPY_KEEP:-10}" 10)
_wk_save_screen_copy() {
    local dir="$WK_SCREEN_COPY_DIR" f cap rc=0 stamp
    cap=$(timeout 2 tmux capture-pane -t "$PANE_TARGET" -p -e 2>/dev/null) || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "[$(date)] [SCREEN-COPY] agent=$AGENT_ID not saved (capture failed)" >&2
        return 0
    fi
    mkdir -p -- "$dir" 2>/dev/null || return 0
    stamp=$(date +%Y%m%d_%H%M%S)
    f="${dir}/${AGENT_ID}_${stamp}.ansi"
    if ! ( umask 077; printf '%s\n' "$cap" > "$f" ) 2>/dev/null; then
        echo "[$(date)] [SCREEN-COPY] agent=$AGENT_ID not saved (write failed)" >&2
        return 0
    fi
    echo "[$(date)] [SCREEN-COPY] agent=$AGENT_ID saved=${f##*/} before escalation /clear" >&2
    local -a old=()
    local g
    for g in "$dir/${AGENT_ID}"_[0-9]*.ansi; do [ -f "$g" ] && old+=("$g"); done
    local total=${#old[@]}
    if [ "$total" -gt "$WK_SCREEN_COPY_KEEP" ]; then
        # names sort by time; the glob is already in that order, so drop from the front
        local drop=$((total - WK_SCREEN_COPY_KEEP)) k
        for ((k = 0; k < drop; k++)); do rm -f -- "${old[k]}" 2>/dev/null || true; done
    fi
    return 0
}

# wk_pane_ready [empty|pending] — idle と言い切れるときだけ 0。結果の分類を WK_LAST_CLASS に残す。
WK_LAST_CLASS=""
WK_SEQ_OPEN=0       # 1=この列で既に1キー送った(以降は pending で判定する)
WK_RESIDUE=0        # cmd_309: 1=残りを消す・送り直す間(関門は residue 型で判定する)
WK_SENT_TEXT=""     # cmd_309: この列で打つ陣の文(口上・合図・/clear)。予防の判定が読む
WK_REFUSED=0        # 直近の列で見送りがあったか
WK_PORT=""          # 送信口の名前(ログ用)
wk_pane_ready() {
    # cmd_309: residue 型(入力欄が ours/empty の時だけ idle)。wk_recover_residue の間(WK_RESIDUE=1)だけ使われる
    if [ "${1:-empty}" = "residue" ]; then _dv_residue_ready; return; fi
    _wk_classify "${1:-empty}"
    WK_LAST_CLASS="$WK_CLASS_RESULT"
    [ "$WK_LAST_CLASS" = "idle" ]
}

# wk_begin_seq <送信口> — キー列の頭。以降の wk_send_keys の最初の1キーは mode=empty で判定する。
wk_begin_seq() { WK_PORT="${1:-?}"; WK_SEQ_OPEN=0; WK_REFUSED=0; WK_SENT_TEXT=""; }

# wk_log_withheld — 見送りの記録(秘匿値なし。待機の目印は参考として併記)
wk_log_withheld() {
    local flag=absent
    if [ -f "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}" ]; then flag=present; fi
    echo "[$(date)] [KEY-WITHHELD] agent=$AGENT_ID port=${WK_PORT:-?} screen=${WK_LAST_CLASS:-?} seq=${1:-empty} idle_flag=${flag}(参考のみ) — 待機中のプロンプトと言い切れぬためキーを送らない" >&2
}

# wk_send_keys <tmux send-keys の引数...> — 全ての送信口の唯一の出口。
# 送る直前に画面を見て、idle と言い切れなければ送らず 1 を返す(WK_REFUSED=1)。送れたら tmux の戻り値。
WK_CALL_REFUSED=0   # 直近の1回の呼び出しが見送られたか
wk_send_keys() {
    local mode=empty
    WK_CALL_REFUSED=0
    if [ "${WK_SEQ_OPEN:-0}" = "1" ]; then mode=pending; fi
    if [ "${WK_RESIDUE:-0}" = "1" ]; then mode=residue; fi   # cmd_309: 残りを消す・送り直す間だけ
    # cmd_309 J: delivery_verify が止まりを知らせた後は、入力の行が空になるまで全ての口のキーを見送る(observe/enforce のみ)
    if _dv_hold_keys; then
        WK_REFUSED=1; WK_CALL_REFUSED=1
        wk_log_dv_hold
        return 1
    fi
    if ! wk_pane_ready "$mode"; then
        # cmd_309 §2.3 の予防: 列の途中の Enter だけ、❯ が見えなくても入力欄が陣の文だけなら許す(enforce の時だけ)
        if ! { [ "$mode" = "pending" ] && _dv_prevent_allows "$@"; }; then
            WK_REFUSED=1; WK_CALL_REFUSED=1
            wk_log_withheld "$mode"
            return 1
        fi
    fi
    WK_SEQ_OPEN=1
    timeout 5 tmux send-keys -t "$PANE_TARGET" "$@" 2>/dev/null
}

# wk_send_soft <tmux send-keys の引数...> — 従来の『tmux が失敗しても続ける(|| true)』キーの送り方。
# 見送り(待機と言い切れぬ)のときだけ 1 を返す。tmux 自体の失敗は従来どおり無視する(戻り値 0)。
wk_send_soft() {
    wk_send_keys "$@" || true
    if [ "${WK_CALL_REFUSED:-0}" = "1" ]; then return 1; fi
    return 0
}

# wk_gate <送信口> — 列を始める前の事前確認(副作用の前に見送れるように)。0=送ってよい
wk_gate() {
    wk_begin_seq "$1"
    # cmd_309 J: 止まりを知らせた後は、入力の行が空になるまで全ての口を見送る(副作用の前に。observe/enforce のみ)
    if _dv_hold_keys; then
        WK_REFUSED=1
        wk_log_dv_hold
        return 1
    fi
    if wk_pane_ready empty; then
        if [ "$WK_PLACEHOLDER" = "1" ]; then
            echo "[$(date)] [KEY-GATE] agent=$AGENT_ID port=$1 screen=idle placeholder=dim — 入力欄は薄字の提案文のみ(全字が SGR 2)ゆえ空と見なして送る" >&2
        elif [[ "$WK_PROMPT_TEXT" =~ ^inbox[0-9]+$ ]]; then
            # cmd_309 J: 関門は入力の行の inboxN を『合図の残り=待機』と読んで通す(合図の口は打つ前に C-u で消すゆえ)。何が残っていたかを記す
            echo "[$(date)] [KEY-GATE] agent=$AGENT_ID port=$1 screen=idle prompt=${WK_PROMPT_TEXT} — 入力欄は合図の残りだけ。待機と読んで通す(打つ口はこの後に残りを確かめる)" >&2
        fi
        return 0
    fi
    WK_REFUSED=1
    wk_log_withheld empty
    return 1
}

# ─── 穴 J: /clear ほかの CLI の文を打つ口の安全(cmd_309 J) ───
# 関門(_wk_classify)は入力の行が inboxN だけなら『待機』と読んで通す(合図の口は打つ前に C-u で消すので困らぬ)。ところが
# /clear を打つ二つの口(send_context_reset・send_cli_command)は打つ前に行を消さず、残りの inbox1 に /clear が継ぎ足されて
# 『inbox1/clear』の一文が送られる(off でも起き、送った後は行が空になるので確かめでも拾えぬ)。直しは殿の字:
#   ① 打つ前に入力の行を読み、空(薄字の提案文を含む)でなければ打たず 1 で戻す(wk_cmd_pre_check・全ての mode)。
#   ② 打った後、Enter の直前に入力の行が打った文と一字違わぬかを確かめ、違えば Enter を送らず 1 で戻す(wk_enter_precheck・全ての mode)。
#   ③ 止まりを知らせた後は、入力の行が空になるまで全ての口のキーを見送る(_dv_hold_keys・observe/enforce のみ)。
# 新しく足すキーは無い(読むだけ)。C-u・C-c・Escape も足さぬ。
WK_CMD_RESIDUE_KEY=""   # 家老へ知らせた見送り(口の名|残りの先頭)。同じ止まりで重ねて知らせぬ
WK_CMD_RESIDUE_TS=0
WK_CMD_RESIDUE_REPEAT=${WK_CMD_RESIDUE_REPEAT:-600}   # 同じ見送りを家老へ知らせ直すまでの秒
# 穴 J-c: wk_cmd_pre_check が残りを理由に /clear を見送った周期は 1。process_unread は呼び手の直後にこの印を見て、同じ周期に
# 合図の口(send_wakeup・段上げ)へ進まず戻る(進むと C-u→inbox1→Enter が残りを消して送り、家老への『キーは一つも送っておらぬ』が嘘になる)。
# 残りが消えて pre_check が空を読んだ時・process_unread の周期の頭で 0 に戻る。
WK_CMD_HELD=0

# _dv_hold_keys — 0=今は全ての口のキーを見送る(delivery_verify が止まりを家老か殿へ知らせた後で、入力の行がまだ空でない)。
# off・対象外・将軍・Claude 以外・止まりを知らせておらぬ時・残りを消す送り直しの間(WK_RESIDUE=1)は常に 1(=止めぬ・従来どおり)。
_dv_hold_keys() {
    if [ "${WK_RESIDUE:-0}" = "1" ]; then return 1; fi
    _dv_notified_stop || return 1
    wk_input_box >/dev/null
    if [ "$WK_BOX_CLASS" = "empty" ]; then return 1; fi
    return 0
}
wk_log_dv_hold() {
    echo "[$(date)] [KEY-WITHHELD] agent=$AGENT_ID port=${WK_PORT:-?} reason=dv_notified box=${WK_BOX_CLASS:-?} — delivery_verify が止まりを知らせた後。入力の行が空になるまで全ての口のキーを送らない" >&2
}

# wk_cmd_pre_check <口の名> <打つ文> — 打つ前に入力の行を読む(キーは送らぬ)。
#   0=空(薄字の提案文を含む)・または入力の行が読めぬ=従来どおり打ってよい。1=残りがあり、打たず見送った
#   (ログ 1 行・家老へ inbox 1 通=同じ止まりでは重ねて送らぬ・呼び手は 1 で戻り NEW_CONTEXT_SENT・clear_sent・LAST_CLEAR_TS を立てぬ)。
wk_cmd_pre_check() {
    local port="$1" cmd="$2" text head now key
    WK_CMD_HELD=0
    _wk_classify empty
    text="$WK_PROMPT_TEXT"
    if [ -z "$text" ] || { [ -n "$WK_PROMPT_RAW" ] && wk_prompt_is_dim_placeholder "$WK_PROMPT_RAW"; }; then
        WK_CMD_RESIDUE_KEY=""   # 残りは無い。次に残りが出れば新しい止まり
        return 0
    fi
    head="${text:0:40}"
    echo "[$(date)] [CMD-RESIDUE] agent=$AGENT_ID port=$port head=\"${head}\" len=${#text} — 入力の行に残りがあるゆえ ${cmd} を打たず見送った(残りに継ぎ足すと一文に化ける)" >&2
    WK_REFUSED=1
    WK_CMD_HELD=1   # J-c: 同じ周期に合図の口へ進ませぬ(process_unread が見る)
    if [ "${HELD_RESENDING:-0}" = "1" ]; then return 1; fi   # a resend reports its own failure, once
    now=$(_now_epoch)
    key="${port}|${head}"
    if [ "$WK_CMD_RESIDUE_KEY" != "$key" ] || [ "$((now - WK_CMD_RESIDUE_TS))" -ge "$WK_CMD_RESIDUE_REPEAT" ]; then
        if _dv_karo_inbox "見張り役より: ${AGENT_ID}の入力の行に残り「${head}」があるゆえ、送り口 ${port} の ${cmd} を打たず見送った(キーは一つも送っておらぬ)。家老が残りを片付けてから clear_command を出し直せ(残りが陣の文だけなら S-53 の C-u で消す・他人の字が混じれば消さず殿へ・出し直しは 1 回まで)。"; then
            WK_CMD_RESIDUE_KEY="$key"; WK_CMD_RESIDUE_TS=$now
        fi
    fi
    return 1
}

# wk_enter_precheck <口の名> <打った文> — Enter の直前に入力の行を読み直す(キーは送らぬ)。
#   0=Enter を送ってよい(入力の行が打った文と一字違わぬ・または画面が待機と読めぬ=従来どおり Enter の関門が判じる)。
#   1=入力の行が待機の画面で、打った文と違う字が入っている(最初の 1 字が落ちた・他の字が混じった。空・薄字のみは対象外)=Enter を送らず見送った(ログ 1 行)。
wk_enter_precheck() {
    local port="$1" typed="$2"
    _wk_classify pending
    # 入力の行が空(打った字が見えぬ=画面が文を映さぬ)・薄字の提案文のみ、は『違う字が入った』ではない=従来どおり Enter の関門に任せる
    if [ "$WK_CLASS_RESULT" = "idle" ] && [ -n "$WK_PROMPT_TEXT" ] && [ "$WK_PROMPT_TEXT" != "$typed" ] \
        && ! { [ -n "$WK_PROMPT_RAW" ] && wk_prompt_is_dim_placeholder "$WK_PROMPT_RAW"; }; then
        echo "[$(date)] [CMD-MISMATCH] agent=$AGENT_ID port=$port typed_len=${#typed} prompt_len=${#WK_PROMPT_TEXT} prompt=\"${WK_PROMPT_TEXT:0:40}\" — 入力の行が打った文と一字違わぬと言えぬゆえ Enter を送らず見送った" >&2
        WK_REFUSED=1
        return 1
    fi
    return 0
}

# ─── Delivery verify (cmd_309) ───
# 見張り役の三つの送り口(起動の口上・合図・/clear)が『送った後に入力欄が空になったか』を確かめず、止められても黙って
# 終わる穴(2026-11-27: 足軽3・6 は口上が入力欄に残って 1 時間半止まり、軍師は他人の字が残って 31 分止まった)を塞ぐ。
#   wk_input_box          入力欄を❯の印でなく『上下二本の横罫線の枠』で読む → empty|ours|foreign|unknown
#   wk_verify_delivered   Enter の後に 2 回(1.0 秒おき)読み、届いた/陣の文だけ残る/他人の字/読めぬ を分ける
#   wk_recover_residue    陣の文だけが残る時、C-u を『空になるまで』(上限 cu_max)送り、inboxN を 1 回だけ打ち直す
#   _dv_tick              busy_guard_tick の末尾から。他人の字・読めぬ・残りが居座るのを、設定の分数で家老・殿へ知らせる
# 全て config/settings.yaml の delivery_verify.mode が observe/enforce の時だけ動く(既定 off=ここへ一切入らぬ)。
# 将軍の pane・Claude 以外の CLI には入らぬ。新しい関数が送るキーは C-u と Enter だけ(中断・強制終了・pane の作り直しの類は
# 使わぬ)。送り口は wk_send_keys の 1 本のまま。他人の字は触らず知らせるだけ。
# 状態は busy_guard の状態ファイルに同居(dv_* の鍵。0 の鍵は書かぬ=off の時に状態ファイルの中身も変わらぬ)。

# _read_delivery_verify_settings — 『<mode> <agents(カンマ区切り・無ければ -)> <家老分> <殿分> <cu_max> <test の 3 桁>』を1行で出す。
# test の 3 桁 = test.disable_prevent・test.drop_retry_enter・test.ntfy_tag の順の 0/1(真偽値の true だけが 1。既定 000)。
# 節が無い・読めぬ・mode が observe/enforce 以外・agents の型が不正は『off - 10 20 40 000』(安全側)。
_read_delivery_verify_settings() {
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import re, yaml
def posint(v, d, cap=None):
    if isinstance(v, int) and not isinstance(v, bool) and v > 0:
        return min(v, cap) if cap else v
    return d
mode, agents, k, l, c, t = 'off', '-', 10, 20, 40, '000'
try:
    with open('${SCRIPT_DIR}/config/settings.yaml', encoding='utf-8') as f:
        data = yaml.safe_load(f) or {}
    sec = data.get('delivery_verify')
    if isinstance(sec, dict):
        m = sec.get('mode')
        mode = m if isinstance(m, str) and m in ('observe', 'enforce') else 'off'
        ag = sec.get('agents')
        if ag is None:
            ag = []
        if isinstance(ag, list) and all(isinstance(a, str) and re.fullmatch(r'[A-Za-z0-9_]+', a) for a in ag):
            agents = ','.join(ag) or '-'
        else:
            mode = 'off'
        k = posint(sec.get('foreign_karo_minutes'), 10)
        l = posint(sec.get('foreign_lord_minutes'), 20)
        c = posint(sec.get('cu_max'), 40, 100)
        tst = sec.get('test')
        if isinstance(tst, dict):
            t = ''.join('1' if tst.get(key) is True else '0' for key in ('disable_prevent', 'drop_retry_enter', 'ntfy_tag'))
except Exception:
    mode, agents, k, l, c, t = 'off', '-', 10, 20, 40, '000'
print(mode, agents, k, l, c, t)
" 2>/dev/null || echo "off - 10 20 40 000"
}

# _dv_load — 設定を読み DV_* に入れる。0=この agent で有効(observe/enforce)。1=無効(off・対象外・将軍・Claude 以外)。
# 無効のときは何も出さず何もせぬ。settings.yaml に delivery_verify: 節が無ければ python を起こさず即 1。
_dv_load() {
    DV_MODE=off; DV_AGENTS=-; DV_FOREIGN_KARO_MIN=10; DV_FOREIGN_LORD_MIN=20; DV_CU_MAX=40; DV_T=000
    if [ "${AGENT_ID:-}" = "shogun" ]; then return 1; fi
    grep -qE '^delivery_verify:' "$SCRIPT_DIR/config/settings.yaml" 2>/dev/null || return 1
    local line m a k l c t
    line=$(_read_delivery_verify_settings) || line="off - 10 20 40 000"
    read -r m a k l c t <<< "$line" || true
    case "${t:-000}" in [01][01][01]) DV_T=${t:-000} ;; *) DV_T=000 ;; esac
    case "${m:-off}" in observe|enforce) DV_MODE=$m ;; *) DV_MODE=off ;; esac
    DV_AGENTS="${a:--}"
    DV_FOREIGN_KARO_MIN=$(_bg_posint "${k:-10}" 10)
    DV_FOREIGN_LORD_MIN=$(_bg_posint "${l:-20}" 20)
    DV_CU_MAX=$(_bg_posint "${c:-40}" 40)
    if [ "$DV_MODE" = "off" ]; then return 1; fi
    if [ "$DV_AGENTS" != "-" ]; then
        case ",${DV_AGENTS}," in *",${AGENT_ID},"*) ;; *) return 1 ;; esac
    fi
    if [ "$(get_effective_cli_type 2>/dev/null)" != "claude" ]; then return 1; fi
    return 0
}
_dv_active() { _dv_load; }

# _dv_test_flag <環境変数名> <位置 1-3> — 試験の口が有効なら 0。環境変数が 1、または settings の test 鍵(DV_T の該当桁)が 1 の時(OR)。
# DV_T は直近の _dv_load の値。鍵が無ければ 000 なので、環境変数だけが効く(従来どおり)。
_dv_test_flag() {
    [ "${!1:-0}" = "1" ] && return 0
    [ "${DV_T:$(($2 - 1)):1}" = "1" ]
}

# _wk_startup_prompt_text — 起動の口上の文(send_startup_prompt と同じ文。送らずに読み出す用)
_wk_startup_prompt_text() {
    local t=""
    if type get_startup_prompt &>/dev/null; then
        t=$(get_startup_prompt "$AGENT_ID" 2>/dev/null || true)
    fi
    if [[ -z "$t" ]]; then
        # The prompt stays a short sentence that only says "read your own task file". Self-identification, the inbox steps and the
        # persona come from CLAUDE.md and the SessionStart hook. Why short: an older 330-character sentence wrapped to 8 rows in a
        # 52-column pane and folded into `↑ 1 more`, so the input box's leading ❯ vanished from the screen (KEY-WITHHELD
        # screen=undetermined); its tail `Keep working` also matched the busy marker in lib/agent_status.sh (Working) and the
        # /clear was withheld. The narrowest pane now is 49 columns (45 is the figure to design for). Wrapped at 39 columns (45 minus
        # 2 for the leading "❯ " and 4 of slack), the prompt must stay within 3 rows: input rows + the bottom rule + up to 3 status
        # rows then fit WK_PROMPT_WINDOW (7 rows). Test T-KG-C1e wraps every agent's sentence at 39 columns to show it.
        # Keep (1) a length that fits 3 rows of 39 columns, (2) no busy-marker words (Working, Thinking, Planning, Sending ...).
        # A CLI whose get_startup_prompt returns its own sentence (codex) keeps that one (also within 3 rows).
        # A seat with no task file (karo, shogun) must not point at a missing file: read the state file / own inbox instead.
        case "$AGENT_ID" in
            karo)   t="Session Start: read queue/karo_state.yaml and queue/inbox/karo.yaml." ;;
            shogun) t="Session Start: read queue/inbox/${AGENT_ID}.yaml." ;;
            *)      t="Session Start: read queue/tasks/${AGENT_ID}.yaml and do the task." ;;
        esac
    fi
    printf '%s' "$t"
}

# ─── wk_input_box ───
# 一度の capture-pane -p -e から、画面の一番下の入力欄の『枠』を読む。❯ の印・行の数・幅・`↑ N more` の文言には頼らず、
# 「入力欄は二本の横罫線に挟まれ、その下に状態行(3行まで)がある」ことだけに頼る。枠が読めぬ型の画面は unknown に倒れる
# (=キーは送らず知らせる側)。下から最初の二本の罫線の間しか読まぬので、会話の履歴の `❯ /clear` は入らぬ。
#   wk_input_box [<陣が打った文>...]  — 標準出力に 4 値の 1 つ(empty|ours|foreign|unknown)。現在の shell に次を残す:
#     WK_BOX_CLASS    同じ 4 値
#     WK_BOX_WHY      unknown の訳(capfail=画面を取れぬ・noframe=枠が二本そろわぬ・toolong=枠の間が12行超・confirm=確認画面の文言)
#     WK_BOX_TEXT     入力欄の中身(空白を全て抜いて一続き)  WK_BOX_HEAD  その先頭 40 字(空白は 1 つに畳む・知らせ用)
#     WK_BOX_SCROLLED 1=上の枠に `↑ N more`(見えぬ行がある)  WK_BOX_HIDDEN  その N  WK_BOX_ROWS  枠の間の行数
#     WK_BOX_BUSY     1=画面の最終行に `esc to interrupt` 等(働き始めている)  WK_BOX_PLACEHOLDER  1=薄字の提案文だけ(=empty)
#   ours = 中身(空白抜き)が、渡された文(空白抜き)・`inboxN`・`/clear` `/new` `/new-chat` `x` のいずれかに
#          (a)一字違わず合う (b)3 字以上の先頭の一部 (c)12 字以上の連続した一部、のとき。
#   foreign = 中身があり ours でも empty でもない(他人の字・陣の文に他の字が混じる)。
WK_BOX_CLASS=""; WK_BOX_WHY=""; WK_BOX_TEXT=""; WK_BOX_HEAD=""; WK_BOX_SCROLLED=0; WK_BOX_HIDDEN=0
WK_BOX_ROWS=0; WK_BOX_BUSY=0; WK_BOX_PLACEHOLDER=0
# 罫線: 属性を落とした行で、─(→\x01)が 3 つ以上続き、間に `↑ N more`/`↓ N more`(↑→\x02 ↓→\x03)を含んでよい。合計 8 本以上は別に数える
_WK_BOX_BORDER_RE=$'^[[:space:]]*\x01{3,}([[:space:]]*([\x02\x03])[[:space:]]*([0-9]+)[[:space:]]*more[[:space:]]*\x01*)?[[:space:]]*$'
wk_input_box() {
    WK_BOX_CLASS=unknown; WK_BOX_WHY=""; WK_BOX_TEXT=""; WK_BOX_HEAD=""; WK_BOX_SCROLLED=0; WK_BOX_HIDDEN=0
    WK_BOX_ROWS=0; WK_BOX_BUSY=0; WK_BOX_PLACEHOLDER=0
    local cap rc=0
    cap=$(timeout 2 tmux capture-pane -t "$PANE_TARGET" -p -e 2>/dev/null) || rc=$?
    if [ "$rc" -ne 0 ]; then WK_BOX_WHY=capfail; echo "$WK_BOX_CLASS"; return 0; fi

    local -a RAW=() PLN=()
    mapfile -t RAW <<< "$cap"
    mapfile -t PLN < <(wk_strip_ansi <<< "$cap" | LC_ALL=C sed $'s/\xe2\x94\x80/\x01/g; s/\xe2\x86\x91/\x02/g; s/\xe2\x86\x93/\x03/g')
    local i n=${#PLN[@]} l
    for ((i = 0; i < n; i++)); do l="${PLN[i]}"; PLN[i]="${l%"${l##*[![:space:]]}"}"; done
    while [ "$n" -gt 0 ] && [ -z "${PLN[n-1]}" ]; do n=$((n - 1)); done
    if [ "$n" -eq 0 ]; then WK_BOX_WHY=noframe; echo "$WK_BOX_CLASS"; return 0; fi

    if grep -qiE -- "$WK_BUSYBAR_RE" <<< "${PLN[n-1]}"; then WK_BOX_BUSY=1; fi

    # 下の枠: 末尾から(状態行 3 行まで許して)最初の罫線の行
    local b=-1 u=-1 d lo
    lo=$((n - 4)); if [ "$lo" -lt 0 ]; then lo=0; fi
    for ((i = n - 1; i >= lo; i--)); do
        if [[ "${PLN[i]}" =~ $_WK_BOX_BORDER_RE ]]; then
            d="${PLN[i]//[^$'\x01']/}"
            if [ "${#d}" -ge 8 ]; then b=$i; break; fi
        fi
    done
    if [ "$b" -lt 0 ]; then WK_BOX_WHY=noframe; echo "$WK_BOX_CLASS"; return 0; fi
    # 上の枠: 下の枠の上の最初の罫線の行(12 行を超える所までは探す)
    lo=$((b - 14)); if [ "$lo" -lt 0 ]; then lo=0; fi
    for ((i = b - 1; i >= lo; i--)); do
        if [[ "${PLN[i]}" =~ $_WK_BOX_BORDER_RE ]]; then
            d="${PLN[i]//[^$'\x01']/}"
            if [ "${#d}" -ge 8 ]; then
                u=$i
                if [ "${BASH_REMATCH[2]}" = $'\x02' ]; then WK_BOX_SCROLLED=1; WK_BOX_HIDDEN="${BASH_REMATCH[3]:-0}"; fi
                break
            fi
        fi
    done
    if [ "$u" -lt 0 ]; then WK_BOX_WHY=noframe; echo "$WK_BOX_CLASS"; return 0; fi
    WK_BOX_ROWS=$((b - u - 1))
    if [ "$WK_BOX_ROWS" -lt 1 ]; then WK_BOX_WHY=noframe; echo "$WK_BOX_CLASS"; return 0; fi
    if [ "$WK_BOX_ROWS" -gt 12 ]; then WK_BOX_WHY=toolong; echo "$WK_BOX_CLASS"; return 0; fi

    # 入力欄の中身: 1 行目の頭の印(❯ › >)を落とし、空白を全て抜いて一続きにする(折り返しの切れ目・字下げを消す)
    local r t all="" joined="" nonblank=0
    for ((r = u + 1; r < b; r++)); do
        t="${PLN[r]}"
        if [ "$r" -eq $((u + 1)) ]; then
            t="${t#"${t%%[![:space:]]*}"}"
            case "$t" in
                "❯"*) t="${t#❯}" ;;
                "›"*) t="${t#›}" ;;
                "> "*) t="${t#>}" ;;
            esac
        fi
        if [[ "$t" =~ [^[:space:]] ]]; then nonblank=$((nonblank + 1)); fi
        t="${t#"${t%%[![:space:]]*}"}"
        joined+="${joined:+ }${t}"
        all+="${t//[[:space:]]/}"
    done
    # 薄字の提案文だけ(1 行・全字が SGR 2)なら空と見なす
    if [ -n "$all" ] && [ "$nonblank" -eq 1 ] && wk_prompt_is_dim_placeholder "${RAW[u+1]:-}"; then
        WK_BOX_PLACEHOLDER=1; all=""
    fi
    WK_BOX_TEXT="$all"
    joined="${joined//\"/\'}"; joined="${joined//[[:cntrl:]]/ }"
    WK_BOX_HEAD="${joined:0:40}"

    # 確認画面: 枠の外の末尾 8 行(空行を除く)に確認の文言。確認画面は枠が別の形ゆえ触らず unknown
    local -a OUT=(); local k=0
    for ((i = n - 1; i >= 0 && k < 8; i--)); do
        if [ "$i" -gt "$u" ] && [ "$i" -lt "$b" ]; then continue; fi
        if [ -n "${PLN[i]}" ]; then OUT+=("${PLN[i]}"); k=$((k + 1)); fi
    done
    if grep -qiE -- "$BUSYGUARD_CONFIRM_RE" < <(printf '%s\n' "${OUT[@]}"); then
        WK_BOX_CLASS=unknown; WK_BOX_WHY=confirm; echo "$WK_BOX_CLASS"; return 0
    fi

    if [ -z "$all" ]; then WK_BOX_CLASS=empty; echo "$WK_BOX_CLASS"; return 0; fi

    # ours: 陣が打った決まった文の(空白抜きの)一部か
    local s cand ours=0
    if [[ "$all" =~ ^inbox[0-9]+$ ]] || [[ "$all" == "/clear" || "$all" == "/new" || "$all" == "/new-chat" || "$all" == "x" ]]; then ours=1; fi
    if [ "$ours" -eq 0 ]; then
        for s in "$@"; do
            cand="${s//[[:space:]]/}"
            [ -n "$cand" ] || continue
            if [ "$cand" = "$all" ]; then ours=1; break; fi
            if [ "${#all}" -ge 3 ] && [[ "$cand" == "$all"* ]]; then ours=1; break; fi
            if [ "${#all}" -ge 12 ] && [[ "$cand" == *"$all"* ]]; then ours=1; break; fi
        done
    fi
    if [ "$ours" -eq 1 ]; then WK_BOX_CLASS=ours; echo "$WK_BOX_CLASS"; return 0; fi
    # 他人の字: 字そのものに確認の文言があるなら確認画面を疑って触らぬ(どちらでも送らぬ側)
    if grep -qiE -- "$BUSYGUARD_CONFIRM_RE" <<< "$joined"; then
        WK_BOX_CLASS=unknown; WK_BOX_WHY=confirm; echo "$WK_BOX_CLASS"; return 0
    fi
    WK_BOX_CLASS=foreign
    echo "$WK_BOX_CLASS"
    return 0
}

# _wk_cleanup_needless — 0 only when the idle cycle's clean-up C-u has nothing to clean: a Claude pane whose input box
# is provably empty (a readable frame of one row, nothing folded above it, blank or a dim suggestion only). A C-u there
# deletes nothing but makes the pane repaint, and a repaint every cycle keeps wsl_state.sh from ever seeing a quiet
# pane (cmd_541). Text left in the box, an unreadable screen and other CLIs keep the key.
_wk_cleanup_needless() {
    [ "$(get_effective_cli_type)" = "claude" ] || return 1
    wk_input_box >/dev/null
    [ "$WK_BOX_CLASS" = "empty" ] && [ "$WK_BOX_ROWS" -eq 1 ] && [ "$WK_BOX_SCROLLED" -eq 0 ]
}

# ─── 状態(busy_guard の状態ファイルに同居・0 の鍵は書かぬ) ───
#   dv_stuck   送りの止まりを記録した時刻(STALLED-TASK が時計を捨てぬ目印)
#   dv_retry   この止まりで送り直しをした時刻(同じ止まりにつき 1 回。見張り役の再起動をまたいで重ねぬ)
#   dv_imm     この止まりで即時の知らせ(家老 inbox + 殿 ntfy)を出した時刻(同じ止まりにつき 1 通)
#   dv_since / dv_sig  他人の字・読めぬ・居座る残りが同じ中身で続く開始時刻・中身の署名
#   dv_karo_sent / dv_lord_sent / dv_karo_attempt / dv_lord_attempt  分数の知らせの送信・試行の時刻
# _bg_load / _bg_save(別所)が上の BG_DV_* を読み書きする。以下は『読む→変える→書く』を1回で行う小さな口。
_dv_state_zero() {
    BG_DV_STUCK=0; BG_DV_RETRY=0; BG_DV_IMM=0; BG_DV_SINCE=0; BG_DV_SIG=0
    BG_DV_KARO_SENT=0; BG_DV_LORD_SENT=0; BG_DV_KARO_ATTEMPT=0; BG_DV_LORD_ATTEMPT=0
}
_dv_state_any() {
    [ "$((BG_DV_STUCK + BG_DV_RETRY + BG_DV_IMM + BG_DV_SINCE + BG_DV_KARO_SENT + BG_DV_LORD_SENT))" -gt 0 ]
}
# _dv_cfg_code — 今の設定の目印(dv_cfg に置く数)を出す(cmd_317 W1b・K317-7)。mode(observe=1・enforce=2・それ以外=0)に、
#   試験の鍵の 3 桁(DV_T=disable_prevent・drop_retry_enter・ntfy_tag の 0/1)が 000 でなければ、その 3 桁を後ろに足す(例: enforce+disable_prevent=2100)。
#   試験の鍵が全て 0(既定)の間は mode の 1 桁のまま=従来の値と同じ(W3 で付いた記録をそのまま読める)。
#   試験の鍵だけを変えても目印が変わり、前の設定の止まりの記録(試験の送り直し済み・知らせ済み)が次の周期で戻る。呼ぶ前に _dv_load 済み(DV_MODE・DV_T が今の設定)。
_dv_cfg_code() {
    local m
    case "${DV_MODE:-off}" in observe) m=1 ;; enforce) m=2 ;; *) echo 0; return 0 ;; esac
    if [ "${DV_T:-000}" = 000 ]; then echo "$m"; else echo "${m}${DV_T}"; fi
}
# _dv_stamp_cfg — 止まりの記録を新しく付ける直前(dv_stuck・dv_retry・dv_imm を 0 から立てる前)に呼ぶ(cmd_317 W3)。
#   記録に設定の目印(dv_cfg)を付け、_dv_tick の『mode が違う記録は戻す』が、今の設定で付けた記録を戻さぬようにする。
#   目印が無いのに他の記録が残っている(古い版・試験の残り)なら、その残りは今の止まりの物ではないゆえ先に戻す。
#   呼ぶ前に _dv_load 済み(DV_MODE が今の設定)・_bg_load 済みであること。
_dv_stamp_cfg() {
    [ "${BG_DV_CFG:-0}" = 0 ] || return 0
    if _dv_state_any; then _dv_state_zero; fi
    BG_DV_CFG=$(_dv_cfg_code)
    return 0
}
# _dv_mark_stuck — 止まりを記す(STALLED-TASK の目印)
_dv_mark_stuck() {
    _bg_load
    if [ "$BG_DV_STUCK" -eq 0 ]; then _dv_stamp_cfg; BG_DV_STUCK=$(_now_epoch); _bg_save; fi
    return 0
}
# _dv_episode_clear — 入力欄が空になった(届いた・直った)。止まりの記録を全て戻す
_dv_episode_clear() {
    _bg_load
    if _dv_state_any; then
        _dv_state_zero
        _bg_save
        echo "[$(date)] [DELIVERY-CLEAR] agent=$AGENT_ID port=${WK_PORT:-tick} — 入力欄が空になった。止まりの記録を戻した" >&2
    fi
    return 0
}

# _dv_state_stale_reset <理由> — 止まりの記録(dv_* の全ての鍵)を戻して保存し、[DELIVERY-RESET] を 1 行出す(cmd_317 W3)。
#   古い試験・前の設定の記録(dv_retry=送り直し済み・dv_imm=知らせ済み)が、後の enforce の送り直しと知らせを黙って止める穴を塞ぐ
#   (2026-11-30 足軽6: 昨日 20:39 の cmd_309 の試験の dv_retry・dv_imm が off の間も残り、今朝の enforce で _dv_tick が何もせず抜けた)。
#   呼ぶ前に _bg_load 済みであること。dv_cfg(設定の目印)は呼び手が置く。
#   時刻で古い記録を見限る形は採らぬ: 1 つの止まりは何時間も続きうる(送り直しの後も残る・知らせは出し済み)。時刻で捨てれば同じ止まりへ
#   送り直しが重なり(1 つの止まりに 1 回の約束が崩れる)、止まりが本当に終われば入力欄が空になって _dv_episode_clear が戻す。
_dv_state_stale_reset() {
    _dv_state_zero
    BG_DV_CFG=0
    _bg_save
    echo "[$(date)] [DELIVERY-RESET] agent=$AGENT_ID reason=${1:-unknown} — 古い止まりの記録(dv_*)を戻した" >&2
    return 0
}
# _dv_inactive_reset — delivery_verify が無効(off・対象外・Claude 以外)の周期に、状態に dv_* が残っておれば戻す(1 回だけ。戻した後は鍵が無いゆえ
#   次の周期から状態ファイルを読みも書きもせぬ=off の時に状態ファイルが変わらぬ従来の性質は、残りが無い限り保つ)
_dv_inactive_reset() {
    local f
    f=$(_bg_state_file)
    [ -f "$f" ] || return 0
    grep -q '^dv_' "$f" 2>/dev/null || return 0
    _bg_load
    _dv_state_stale_reset inactive
}

# ─── 知らせ ───
# _dv_karo_inbox <本文> — 家老へ inbox(from=inbox_watcher・type=info。キーは打たぬ)。0=送れた。家老自身の見張り役は送らぬ(1)
_dv_karo_inbox() {
    if [ "$AGENT_ID" = "karo" ]; then return 1; fi
    local rc=0
    # A notice that asks for a re-issue is corrected when the watcher still holds the command
    if [[ "$1" == *clear_command* ]] && _held_any; then
        set -- "$1 追記: この送りは保留に残してある。待機になれば見張り役が送り直すゆえ、出し直しは要らぬ。"
    fi
    timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" karo "$1" info inbox_watcher \
        --task_id="deliveryverify_${AGENT_ID}" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "[$(date)] [DELIVERY-NOTICE] agent=$AGENT_ID to=karo rc=0 — inbox_write.sh で家老へ送った(from=inbox_watcher type=info)" >&2
    else
        echo "[$(date)] [DELIVERY-NOTICE] agent=$AGENT_ID to=karo rc=$rc — 家老への inbox_write.sh が失敗した" >&2
    fi
    return "$rc"
}
# _dv_lord_ntfy <種別> <本文> — 殿へ ntfy(既存の _bg_notify 経由)。DV_TEST_NTFY_TAG=1 なら本文の頭に [試験]。0=送れた
_dv_lord_ntfy() {
    local kind="$1" msg="$2"
    if _dv_test_flag DV_TEST_NTFY_TAG 3; then msg="[試験] ${msg}"; fi
    _bg_notify "dv_${kind}" "$msg"
}
# _dv_journal_line <結果> <残った字の先頭> — decisions_journal に写す 1 行(見張り役は journal を直に書かず、家老の inbox に入れる)
_dv_journal_line() {
    printf '%s %s %s port=%s 残った字の先頭「%s」 結果=%s' "$(date '+%Y-%m-%d %H:%M:%S')" "${AGENT_ID}" "${PANE_TARGET}" "${WK_PORT:-?}" "$2" "$1"
}
# _dv_report <結果> <残った字の先頭> <C-u の回数> — wk_recover_residue の結果の記帳と知らせ(§2.4・§2.5)
#   ok / aborted_foreign : 家老へ記録の inbox(journal 用の 1 行つき)だけ。aborted_foreign の殿への知らせは _dv_tick の分数で。
#   retry_failed / aborted_noprogress : 家老 inbox + 殿 ntfy を即座に・同じ止まりにつき 1 通。
_dv_report() {
    local result="$1" head="$2" cu="${3:-0}" jl now notice=0
    jl=$(_dv_journal_line "$result" "$head")
    echo "[$(date)] [DELIVERY-RECOVER] agent=$AGENT_ID port=${WK_PORT:-?} head=\"${head}\" cu=${cu} result=${result}" >&2
    case "$result" in
        retry_failed|aborted_noprogress|observed_residue) notice=1 ;;
        clear_undelivered)
            # /clear ほかが届かなかった(C-u で消したのみ)。家老へ 1 通だけ(殿へは出さぬ・同じ止まりの既出の知らせとは別の事柄ゆえ抑えぬ)
            if [ "$cu" -eq 0 ]; then
                # C-u を送る前に入力欄がもう空(2 秒の確かめの後に /clear が遅れて通った形)。C-u で消した事実は無い
                _dv_karo_inbox "見張り役より: ${AGENT_ID}の入力欄は C-u の前に空になっていた(送り口 ${WK_PORT:-?}・残り「${head}」)。/clear が遅れて通った見込み。口上は送っておらぬ。必要なら clear_command を出し直せ(害なし)。見張り役は /clear を打ち直さず、inboxN も打たぬ。journal 用の 1 行: ${jl}" || true
            else
                _dv_karo_inbox "見張り役より: ${AGENT_ID}の入力欄に居座った「${head}」を C-u で消した(送り口 ${WK_PORT:-?})。CLI の文が届かず、文脈は消えておらぬ。必要なら clear_command を出し直せ。見張り役は /clear を打ち直さず、inboxN も打たぬ。journal 用の 1 行: ${jl}" || true
            fi
            return 0 ;;
    esac
    if [ "$notice" -eq 0 ]; then
        _dv_karo_inbox "見張り役より(記録): ${AGENT_ID}の入力欄に残りがあった(${result})。journal 用の 1 行: ${jl}" || true
        return 0
    fi
    now=$(_now_epoch)
    _bg_load
    if [ "$BG_DV_IMM" -gt 0 ]; then
        echo "[$(date)] [DELIVERY-NOTICE] agent=$AGENT_ID kind=$result suppressed — 同じ止まりで既に知らせた" >&2
        return 0
    fi
    local sent=0 karo_msg lord_msg
    karo_msg="見張り役より: ${AGENT_ID}への送りが入力欄に残ったまま直らぬ(${result}・C-u ${cu}回)。キーはこれ以上送らぬ。画面を読み(読むだけ)、S-53 で人の手を入れてよい。journal 用の 1 行: ${jl}"
    lord_msg="🚨 ${AGENT_ID}の入力欄に送りが残ったまま直りません(${WK_PORT:-?}・${result}・残り「${head}」)。家老へ inbox で知らせました"
    if _dv_karo_inbox "$karo_msg"; then sent=1; fi
    if _dv_lord_ntfy "$result" "$lord_msg"; then sent=1; fi
    if [ "$sent" -eq 1 ]; then _dv_stamp_cfg; BG_DV_IMM=$now; _bg_save; fi
    return 0
}

# ─── wk_verify_delivered ───
# wk_verify_delivered <送った文> [<送信口>] [enter_withheld] — 送った後に入力欄が空になったかを確かめる。
#   Enter の 1.0 秒後・2.0 秒後に wk_input_box を最大 2 回読み(描きの遅れの誤検知を避ける)、
#     どちらかで empty、または最終行が働き始め(esc to interrupt)  → 届いた  [DELIVERY-OK]
#     どちらかで foreign                                              → 届かず・他人の字(触らぬ。分数の知らせは _dv_tick)
#     2 回とも ours                                                    → 届かず・陣の文だけ(enforce なら wk_recover_residue)
#     それ以外(unknown が絡む)                                         → 読めぬ(触らぬ。分数の知らせは _dv_tick)
#   第3引数 enter_withheld = 列の途中で Enter を関門に止められた(文字は入ったが Enter が出ぬ)。stage=enter_withheld と記す。
# 返り値(結果は WK_DV_RESULT にも): 0=届いた(または無効) 1=陣の文だけ残った(送り直しの成否は問わぬ) 2=他人の字 3=読めぬ
# mode が off・対象外・将軍・Claude 以外では何もせず 0 を返す。呼び側は set -e に備え `|| true` か戻り値の case で受ける。
WK_DV_RESULT=""
wk_verify_delivered() {
    local sent="${1:-}" port="${2:-${WK_PORT:-?}}" how="${3:-after_enter}"
    WK_DV_RESULT=""
    _dv_active || return 0
    [ -n "$port" ] && WK_PORT="$port"
    local startup i nours=0 nforeign=0 nunk=0 head=""
    startup=$(_wk_startup_prompt_text)
    for i in 1 2; do
        sleep 1.0
        wk_input_box "$sent" "$startup" >/dev/null
        if [ "$WK_BOX_CLASS" = "empty" ] || [ "$WK_BOX_BUSY" = "1" ]; then
            WK_DV_RESULT=ok
            echo "[$(date)] [DELIVERY-OK] agent=$AGENT_ID port=$port box=$WK_BOX_CLASS busy_line=$WK_BOX_BUSY read=$i — 送りは入力欄から出た" >&2
            _dv_episode_clear
            return 0
        fi
        head="$WK_BOX_HEAD"
        case "$WK_BOX_CLASS" in
            ours) nours=$((nours + 1)) ;;
            foreign) nforeign=$((nforeign + 1)) ;;
            *) nunk=$((nunk + 1)) ;;
        esac
    done
    local kind=unreadable rc=3
    if [ "$nforeign" -gt 0 ]; then kind=foreign; rc=2
    elif [ "$nours" -eq 2 ]; then kind=ours; rc=1
    fi
    WK_DV_RESULT="$kind"
    echo "[$(date)] [DELIVERY-STUCK] agent=$AGENT_ID port=$port stage=$how kind=$kind box=${WK_BOX_CLASS}${WK_BOX_WHY:+($WK_BOX_WHY)} scrolled=$WK_BOX_SCROLLED rows=$WK_BOX_ROWS head=\"${head}\" mode=$DV_MODE" >&2
    _dv_mark_stuck
    if [ "$kind" = "ours" ]; then
        if [ "$DV_MODE" = "enforce" ]; then
            wk_recover_residue "$port" "$sent" || true
        else
            _dv_report observed_residue "$head" 0
        fi
    fi
    return "$rc"
}

# _dv_unread_n — 未読の件数(1 以上。読めぬ・0 のときは 1。合図 inboxN の N)
_dv_unread_n() {
    local info n
    info=$(get_unread_count_fast 2>/dev/null) || info=""
    n=$(printf '%s' "$info" | "$SCRIPT_DIR/.venv/bin/python3" -c "
import sys, json
try:
    c = json.load(sys.stdin).get('count')
    print(c if isinstance(c, int) and c > 0 else 1)
except Exception:
    print(1)
" 2>/dev/null) || n=1
    case "$n" in ''|*[!0-9]*) n=1 ;; esac
    echo "$n"
}

# ─── 関門の residue 型 ───
# 入力欄が empty か ours の時だけ idle(WK_RESIDUE=1 の間の全てのキー=C-u・合図・Enter に使う)。それ以外(foreign・unknown・
# 最終行が働き始め)は idle でない=キーを送らぬ。既存の empty/pending の判定は変えぬ。
WK_OURS=()
_dv_residue_ready() {
    wk_input_box ${WK_OURS[@]+"${WK_OURS[@]}"} >/dev/null
    case "$WK_BOX_CLASS" in
        empty|ours)
            if [ "$WK_BOX_BUSY" = "1" ]; then WK_LAST_CLASS=working; return 1; fi
            WK_LAST_CLASS=idle
            return 0 ;;
        *) WK_LAST_CLASS="box:${WK_BOX_CLASS}"; return 1 ;;
    esac
}

# ─── 予防(§2.3) ───
# 列の途中(pending)の Enter が『❯ が見えぬ=undetermined』で止められた時、入力欄が陣の文だけなら Enter を許す。
# enforce の時だけ。DV_TEST_DISABLE_PREVENT=1 で切れる(検知と送り直しだけを試す)。0=許す。
_dv_prevent_allows() {
    if [ "${1:-}" != "Enter" ] || [ "$#" -ne 1 ]; then return 1; fi
    if [ -z "${WK_SENT_TEXT:-}" ]; then return 1; fi
    if [ "${WK_LAST_CLASS:-}" != "undetermined" ]; then return 1; fi
    _dv_load || return 1
    if [ "$DV_MODE" != "enforce" ]; then return 1; fi
    if _dv_test_flag DV_TEST_DISABLE_PREVENT 1; then return 1; fi   # settings の鍵を読むため _dv_load の後
    wk_input_box "$WK_SENT_TEXT" >/dev/null
    if [ "$WK_BOX_CLASS" != "ours" ] || [ "$WK_BOX_BUSY" = "1" ]; then return 1; fi
    echo "[$(date)] [DELIVERY-PREVENT] agent=$AGENT_ID port=${WK_PORT:-?} screen=undetermined box=ours scrolled=$WK_BOX_SCROLLED rows=$WK_BOX_ROWS — ❯ は見えぬが入力欄は陣の文だけ。Enter を許す" >&2
    return 0
}

# ─── wk_recover_residue ───
# wk_recover_residue <送信口> <送った文> — 入力欄に陣の決まった文だけが残る時の S-53 を機械で行う(enforce の時だけ呼ばれる)。
#   1. wk_input_box が ours の間、C-u を 1 回ずつ送り、そのたびに読み直す。empty になれば消し終わり。
#      foreign/unknown が見えたら即座にやめる(他人の字は消さぬ)=aborted_foreign。上限 cu_max 回、
#      字数も `↑ N` も減らぬ回が 3 回続けば打ち切る=aborted_noprogress。
#   2. 空になったら、合図 inbox<未読数> を打ち(wk_send_keys)、0.5 秒後に**別の呼び出しで** Enter を 1 回だけ。
#      その後 2 回読んで、空か働き始めなら result=ok。残れば result=retry_failed(重ねて送らぬ)。
#   同じ止まりにつき送り直しは 1 回(dv_retry を状態ファイルに残す)。C-u・合図・Enter は全て wk_send_keys(residue 型の関門)を通る。
# 返り値: 0=ok 1=ok 以外。結果は WK_DV_RESULT と [DELIVERY-RECOVER] の行・_dv_report に残る。
wk_recover_residue() {
    local port="${1:-${WK_PORT:-?}}" sent="${2:-}"
    WK_PORT="$port"
    _dv_load || return 1
    if [ "$DV_MODE" != "enforce" ]; then return 1; fi
    _bg_load
    if [ "$BG_DV_RETRY" -gt 0 ]; then
        echo "[$(date)] [DELIVERY-RECOVER] agent=$AGENT_ID port=$port result=skipped reason=already_retried — この止まりでは送り直し済み。重ねて送らぬ" >&2
        WK_DV_RESULT=retry_failed
        return 1
    fi
    WK_OURS=("$sent" "$(_wk_startup_prompt_text)")
    WK_RESIDUE=1
    local rc=0
    _dv_recover_inner "$port" "$sent" || rc=$?
    WK_RESIDUE=0
    WK_OURS=()
    return "$rc"
}

_dv_recover_inner() {
    local port="$1" sent="$2" cu=0 noprog=0 prev_len=-1 prev_hid=-1 head="" cu_max="$DV_CU_MAX" res
    wk_begin_seq "$port"   # (送信口の名前は元の口のまま。見送りのログも元の口で出る)
    WK_SENT_TEXT="$sent"
    while :; do
        wk_input_box ${WK_OURS[@]+"${WK_OURS[@]}"} >/dev/null
        case "$WK_BOX_CLASS" in
            empty) break ;;
            ours) ;;
            *)
                WK_DV_RESULT=aborted_foreign
                _dv_report aborted_foreign "${WK_BOX_HEAD:-$head}" "$cu"
                return 1 ;;
        esac
        if [ -z "$head" ] && [ -n "$WK_BOX_HEAD" ]; then head="$WK_BOX_HEAD"; fi   # 残った字の先頭は最初に見えた形で記す
        if [ "$prev_len" -ge 0 ]; then
            if [ "${#WK_BOX_TEXT}" -lt "$prev_len" ] || [ "$WK_BOX_HIDDEN" -lt "$prev_hid" ]; then noprog=0; else noprog=$((noprog + 1)); fi
        fi
        prev_len=${#WK_BOX_TEXT}; prev_hid=$WK_BOX_HIDDEN
        if [ "$noprog" -ge 3 ] || [ "$cu" -ge "$cu_max" ]; then
            WK_DV_RESULT=aborted_noprogress
            echo "[$(date)] [DELIVERY-RECOVER] agent=$AGENT_ID port=$port cu=$cu noprog=$noprog cu_max=$cu_max — C-u が効かぬ・上限。打ち切る" >&2
            _dv_report aborted_noprogress "$head" "$cu"
            return 1
        fi
        if ! wk_send_soft C-u; then
            WK_DV_RESULT=aborted_foreign
            _dv_report aborted_foreign "$head" "$cu"
            return 1
        fi
        cu=$((cu + 1))
        sleep 0.6
    done
    # cmd_309 T1b-1: /clear ほかの送り口(cli-command:*)は C-u の消しまでで止める。inboxN を打つと /clear の代わりに
    # 合図が入り、文脈の消去が黙って抜ける(QC1 指摘 1)。家老へ『届かず・出し直しを』と 1 通。/clear は打ち直さぬ(S-53 の外)。
    # cmd_309 G: 送り口の名(tick 等)に依らず、最初に見えた残りが CLI の文(/clear・/new・/new-chat・/model…)でも同じ道へ。
    # tick の居座りの口が居座った /clear を ours と見て inboxN を打ち、result=ok と記す穴を塞ぐ(QC2 指摘 G)。
    local cmd_residue=0
    case "$head" in
        "/clear"|"/clear "*|"/new"|"/new "*|"/new-chat"|"/new-chat "*|"/model"|"/model "*) cmd_residue=1 ;;
    esac
    if [ "$cmd_residue" -eq 1 ]; then
        WK_DV_RESULT=clear_undelivered
        _dv_report clear_undelivered "$head" "$cu"
        _dv_episode_clear
        return 1
    fi
    case "$port" in
        cli-command:*)
            WK_DV_RESULT=clear_undelivered
            _dv_report clear_undelivered "$head" "$cu"
            _dv_episode_clear
            return 1 ;;
    esac
    # 空になった: 合図 inboxN を 1 回だけ(文字と Enter は別の呼び出し)
    local n
    n=$(_dv_unread_n)
    _bg_load
    _dv_stamp_cfg
    BG_DV_RETRY=$(_now_epoch)
    _bg_save
    if ! wk_send_keys "inbox${n}"; then
        WK_DV_RESULT=retry_failed
        _dv_report retry_failed "$head" "$cu"
        return 1
    fi
    sleep 0.5
    if _dv_test_flag DV_TEST_DROP_RETRY_ENTER 2; then
        echo "[$(date)] [DELIVERY-RECOVER] agent=$AGENT_ID port=$port — drop_retry_enter(DV_TEST_DROP_RETRY_ENTER=1 または settings の test 鍵): 送り直しの Enter を落とす(試験)" >&2
    else
        wk_send_soft Enter || true
    fi
    # 送り直しの確かめ(1 回): 2 回読んで空か働き始めなら ok
    local i
    for i in 1 2; do
        sleep 1.0
        wk_input_box "inbox${n}" ${WK_OURS[@]+"${WK_OURS[@]}"} >/dev/null
        if [ "$WK_BOX_CLASS" = "empty" ] || [ "$WK_BOX_BUSY" = "1" ]; then
            WK_DV_RESULT=ok
            _dv_report ok "$head" "$cu"
            _dv_episode_clear
            return 0
        fi
    done
    WK_DV_RESULT=retry_failed
    _dv_report retry_failed "${WK_BOX_HEAD:-$head}" "$cu"
    return 1
}

# _dv_notified_stop — 0=delivery_verify が今の止まりを既に家老か殿へ知らせている(dv_karo_sent/dv_lord_sent/dv_imm が立つ)。
# busy_guard の 30/60 分の知らせ(同じ止まりの二重の知らせ)を止めるのに使う(§2.4)。off・無効では常に 1(=止めぬ・従来どおり)。
# 状態の値が 0 なら _dv_active(設定の読み)も呼ばず即 1。
_dv_notified_stop() {
    [ "$((${BG_DV_KARO_SENT:-0} + ${BG_DV_LORD_SENT:-0} + ${BG_DV_IMM:-0}))" -gt 0 ] || return 1
    _dv_active
}

# ─── _dv_tick ───
# busy_guard_tick の最後(状態を保存した後)から 1 周期に 1 回。入力欄を読み、
#   ・empty なら止まりの記録を戻す  ・未読が無い/働き始め/確認画面なら何もせぬ(数え直す)
#   ・foreign・unknown(枠が読めぬ)・居座る ours が同じ中身で続くとき、未読があれば
#       foreign_karo_minutes 分で家老へ inbox・foreign_lord_minutes 分で殿へ ntfy(同じ止まりにつき各 1 通)
#   ・enforce で ours が 60 秒居座り、まだ送り直していなければ wk_recover_residue(見張り役の再起動後・打ちかけの取りこぼしを拾う)
# 他人の字には一切キーを送らぬ。busy_guard の 30/60 分の知らせとは別(早い方が先に出る)。
_dv_tick() {
    local unread="${1:-}" now="${2:-}"
    if ! _dv_active; then _dv_inactive_reset; return 0; fi
    [ -n "$now" ] || now=$(_now_epoch)
    local startup cls why busy head sig cfg
    startup=$(_wk_startup_prompt_text)
    wk_input_box "$startup" >/dev/null
    cls="$WK_BOX_CLASS"; why="$WK_BOX_WHY"; busy="$WK_BOX_BUSY"; head="$WK_BOX_HEAD"
    sig=$(printf '%s:%s' "$cls" "$WK_BOX_TEXT" | cksum | cut -d' ' -f1)
    case "$sig" in ''|*[!0-9]*) sig=1 ;; esac

    _bg_load
    # cmd_317 W3: 設定の mode(W1b: と試験の鍵の 3 桁)が前の周期と違う(入れ替わり・記録が付いた時の設定が不明=古い版・試験の残り)なら、前の止まりの記録を戻す
    cfg=$(_dv_cfg_code)
    if [ "$BG_DV_CFG" != "$cfg" ]; then
        if _dv_state_any; then _dv_state_stale_reset mode_changed; fi
        BG_DV_CFG=$cfg
        _bg_save
    fi
    if [ "$cls" = "empty" ]; then
        if _dv_state_any; then _dv_state_zero; _bg_save; echo "[$(date)] [DELIVERY-CLEAR] agent=$AGENT_ID port=tick — 入力欄は空。止まりの記録を戻した" >&2; fi
        return 0
    fi
    # 画面を取れぬ・確認画面(別の知らせがある)・働き始め: 保持して何もせぬ
    if [ "$why" = "capfail" ] || [ "$why" = "confirm" ] || [ "$busy" = "1" ]; then return 0; fi
    # 未読が無い: 知らせる相手がおらぬ。分数の数えは戻す(未読が読めぬ=空のときは保持)
    if [ "$unread" = "0" ]; then
        if [ "$BG_DV_SINCE" -gt 0 ]; then
            BG_DV_SINCE=0; BG_DV_SIG=0; BG_DV_KARO_SENT=0; BG_DV_LORD_SENT=0; BG_DV_KARO_ATTEMPT=0; BG_DV_LORD_ATTEMPT=0
            _bg_save
        fi
        return 0
    fi
    [ -n "$unread" ] || return 0

    local changed=0 elapsed mins
    if [ "$BG_DV_SINCE" -eq 0 ] || [ "$BG_DV_SIG" != "$sig" ]; then
        BG_DV_SINCE=$now; BG_DV_SIG=$sig
        BG_DV_KARO_SENT=0; BG_DV_LORD_SENT=0; BG_DV_KARO_ATTEMPT=0; BG_DV_LORD_ATTEMPT=0
        changed=1
    fi
    elapsed=$((now - BG_DV_SINCE)); mins=$((elapsed / 60))
    if [ "$elapsed" -ge 60 ] && [ "$BG_DV_STUCK" -eq 0 ]; then BG_DV_STUCK=$now; changed=1; fi

    local do_recover=0 do_karo=0 do_lord=0
    if [ "$cls" = "ours" ] && [ "$DV_MODE" = "enforce" ] && [ "$elapsed" -ge 60 ] && [ "$BG_DV_RETRY" -eq 0 ]; then
        do_recover=1
    fi
    if [ "$elapsed" -ge "$((DV_FOREIGN_KARO_MIN * 60))" ] && [ "$BG_DV_KARO_SENT" -eq 0 ] && [ "$do_recover" -eq 0 ] && [ "$BG_DV_IMM" -eq 0 ] \
       && { [ "$BG_DV_KARO_ATTEMPT" -eq 0 ] || [ "$((now - BG_DV_KARO_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
        do_karo=1; BG_DV_KARO_ATTEMPT=$now; changed=1
    fi
    if [ "$elapsed" -ge "$((DV_FOREIGN_LORD_MIN * 60))" ] && [ "$BG_DV_LORD_SENT" -eq 0 ] && [ "$do_recover" -eq 0 ] && [ "$BG_DV_IMM" -eq 0 ] \
       && { [ "$BG_DV_LORD_ATTEMPT" -eq 0 ] || [ "$((now - BG_DV_LORD_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
        do_lord=1; BG_DV_LORD_ATTEMPT=$now; changed=1
    fi
    if [ "$changed" -eq 1 ]; then _bg_save; fi

    local label="$cls${why:+($why)}"
    if [ "$do_recover" -eq 1 ]; then
        echo "[$(date)] [DELIVERY-STUCK] agent=$AGENT_ID port=tick stage=lingering kind=ours box=$cls head=\"${head}\" lingered=${elapsed}s mode=$DV_MODE" >&2
        wk_recover_residue tick "$startup" || true
        return 0
    fi
    if [ "$do_karo" -eq 1 ]; then
        local jl
        WK_PORT=tick
        jl=$(_dv_journal_line "${label}_${mins}min" "$head")
        if _dv_karo_inbox "見張り役より: ${AGENT_ID}の入力欄に送られぬ字が${mins}分残っている(${label})。未読${unread}件。見張り役はキーを送っていない(他人の字は触らぬ)。画面を読み(読むだけ)、人の字なら殿へ・陣の文だけなら S-53 で消す。journal 用の 1 行: ${jl}"; then
            _bg_load; BG_DV_KARO_SENT=$now; _bg_save
        fi
    fi
    if [ "$do_lord" -eq 1 ]; then
        if _dv_lord_ntfy foreign "⏳ ${AGENT_ID}の入力欄に送られていない字が${mins}分残っています(${label}・未読${unread}件・残り「${head}」)。キーは送っていません"; then
            _bg_load; BG_DV_LORD_SENT=$now; _bg_save
        fi
    fi
    return 0
}

# ─── Send CLI command via pty direct write ───
# For /clear and /model only. These are CLI commands, not conversation messages.
# CLI_TYPE別分岐: claude→そのまま, codex→/clear対応・/modelスキップ,
#                  copilot→Ctrl-C+再起動・/modelスキップ, opencode→/clear→/new・/modelスキップ,
#                  antigravity→/clearそのまま・/modelスキップ
# 実行時にtmux paneの @agent_cli を再確認し、ドリフト時はpane値を優先する。
send_cli_command() {
    local cmd="$1"
    WK_KEYS_TYPED=0
    SEND_BUSY_SKIPPED=0
    local effective_cli
    effective_cli=$(get_effective_cli_type)

    # cli_restart: delegate to switch_cli.sh (full /exit → relaunch cycle)
    if [[ "$cmd" == __CLI_RESTART__:* ]]; then
        local restart_args="${cmd#__CLI_RESTART__:}"
        echo "[$(date)] [CLI-RESTART] Delegating to switch_cli.sh for $AGENT_ID: ${restart_args}" >&2
        local restart_rc=0
        if bash "${SCRIPT_DIR}/scripts/switch_cli.sh" "$AGENT_ID" $restart_args 2>&1 8>&- | while IFS= read -r line; do  # SCRIPT_DIR=project_root
            echo "[$(date)] [switch_cli] $line" >&2
        done; then restart_rc=${PIPESTATUS[0]}; else restart_rc=${PIPESTATUS[0]}; fi
        # Update effective CLI type after restart
        CLI_TYPE=$(tmux show-options -p -t "$PANE_TARGET" -v @agent_cli 2>/dev/null || echo "$CLI_TYPE")
        if [ "$restart_rc" -ne 0 ]; then
            # Not retried automatically: a restart is not safe to repeat blindly. Say so loudly instead.
            echo "[$(date)] [CLI-RESTART-FAIL] agent=$AGENT_ID rc=$restart_rc — switch_cli.sh failed; not retried" >&2
            _held_notify "見張り役より: ${AGENT_ID} の CLI の起こし直し(switch_cli.sh ${restart_args})が失敗した(rc=${restart_rc})。見張り役は自動でやり直さぬ。画面を読んで(読むだけ)確かめ、要れば出し直せ。" || true
            return 1
        fi
        return 0
    fi

    # Safety: never inject CLI commands into the shogun pane.
    # Shogun is controlled by the Lord; keystroke injection can clobber human input.
    if [ "$AGENT_ID" = "shogun" ]; then
        echo "[$(date)] [SKIP] shogun: suppressing CLI command injection ($cmd)" >&2
        return 1
    fi

    # Busy guard: never send /clear when agent is actively processing.
    # clear_command inbox processor also checks busy, but this is a defense-in-depth guard.
    # Sending /clear during Working destroys in-progress context and causes data loss.
    # OpenCode startup can leave capture-pane blank before the first frame renders,
    # so only apply this guard after we can actually observe pane text.
    local pane_snapshot=""
    if [[ "$cmd" == "/clear" ]]; then
        pane_snapshot=$(timeout 2 tmux capture-pane -t "$PANE_TARGET" -p 2>/dev/null || true)
    fi
    if [[ "$cmd" == "/clear" ]] && ! [[ "$effective_cli" == "opencode" && -z "${pane_snapshot//[[:space:]]/}" ]] && agent_is_busy_for_clear; then
        echo "[$(date)] [SKIP] Agent is busy — /clear deferred to next cycle (agent=$AGENT_ID)" >&2
        SEND_BUSY_SKIPPED=1   # nothing was sent: the caller must not count it as sent
        return 0
    fi

    # cmd_231 工程B / 殿命 S-19 追補: /clear に限らず全ての CLI コマンド(/new・/model・再起動の口上 ほか)は、
    # 画面が『待機中のプロンプト』と言い切れるときだけ送る。見送りは return 1(呼び側は送った扱いにしない)。
    if ! wk_gate "cli-command:${cmd%% *}"; then
        echo "[$(date)] [KEY-WITHHELD] $cmd deferred to next cycle (agent=$AGENT_ID)" >&2
        return 1
    fi

    # CLI別コマンド変換
    local actual_cmd="$cmd"
    case "$effective_cli" in
        codex)
            # Codex: /clear不存在→/newで新規会話開始, /model非対応→スキップ
            # /clearはCodexでは未定義コマンドでCLI終了してしまうため、/newに変換
            if [[ "$cmd" == "/clear" ]]; then
                # Guard: skip duplicate /new if already sent for this batch
                if [ "${NEW_CONTEXT_SENT:-0}" -eq 1 ]; then
                    echo "[$(date)] [SKIP] Codex /new already sent for $AGENT_ID — skipping duplicate clear_command" >&2
                    return 0
                fi
                echo "[$(date)] [SEND-KEYS] Codex /clear→/new: starting new conversation for $AGENT_ID" >&2
                # Dismiss suggestion UI first (typing "x" clears autocomplete prompt)
                wk_send_soft "x" || return 1
                sleep 0.3
                wk_send_soft C-u || return 1
                sleep 0.3
                wk_send_soft "/new" || return 1
                sleep 0.3
                wk_send_soft Enter || return 1
                sleep 3
                # Send startup prompt immediately (don't defer to context-reset cycle)
                send_startup_prompt
                NEW_CONTEXT_SENT=1
                return 0
            fi
            if [[ "$cmd" == /model* ]]; then
                echo "[$(date)] Skipping $cmd (not supported on codex)" >&2
                return 0
            fi
            ;;
        opencode)
            # OpenCode: /clear is normalized to /new, /model changes are restart-only.
            if [[ "$cmd" == "/clear" ]]; then
                if [ "${NEW_CONTEXT_SENT:-0}" -eq 1 ]; then
                    echo "[$(date)] [SKIP] OpenCode /new already sent for $AGENT_ID — skipping duplicate clear_command" >&2
                    return 0
                fi
                echo "[$(date)] [SEND-KEYS] OpenCode /new for clear_command: starting new conversation for $AGENT_ID" >&2
                wk_send_soft C-u || return 1
                sleep 0.3
                wk_send_soft "/new" || return 1
                sleep 0.3
                wk_send_soft Enter || return 1
                sleep 3
                NEW_CONTEXT_SENT=1
                return 0
             fi
            if [[ "$cmd" == /model* ]]; then
                echo "[$(date)] Skipping $cmd (OpenCode model changes are restart-only)" >&2
                return 0
            fi
            ;;
        copilot)
            # Copilot: /clearはCtrl-C+再起動, /model非対応→スキップ
            if [[ "$cmd" == "/clear" ]]; then
                echo "[$(date)] [SEND-KEYS] Copilot /clear: sending Ctrl-C + restart for $AGENT_ID" >&2
                wk_send_soft C-c || return 1
                sleep 2
                wk_send_soft "copilot --yolo" || return 1
                sleep 0.3
                wk_send_soft Enter || return 1
                sleep 3
                return 0
            fi
            if [[ "$cmd" == /model* ]]; then
                echo "[$(date)] Skipping $cmd (not supported on copilot)" >&2
                return 0
            fi
            ;;
        cursor)
            # Cursor: /clear不存在→/new-chatで新規会話開始, /modelは対応
            if [[ "$cmd" == "/clear" ]]; then
                if [ "${NEW_CONTEXT_SENT:-0}" -eq 1 ]; then
                    echo "[$(date)] [SKIP] Cursor /new-chat already sent for $AGENT_ID — skipping duplicate clear_command" >&2
                    return 0
                fi
                echo "[$(date)] [SEND-KEYS] Cursor /clear→/new-chat: starting new conversation for $AGENT_ID" >&2
                wk_cmd_pre_check "cli-command:${cmd%% *}" "/new-chat" || return 1   # cmd_309 J(休眠の枝・残りに継ぎ足さぬ)
                wk_send_soft "/new-chat" || return 1
                sleep 0.3
                wk_enter_precheck "cli-command:${cmd%% *}" "/new-chat" || return 1
                wk_send_soft Enter || return 1
                sleep 3
                NEW_CONTEXT_SENT=1
                return 0
            fi
            ;;
        antigravity)
            if [[ "$cmd" == /model* ]]; then
                echo "[$(date)] Skipping $cmd (Antigravity model changes are restart-only)" >&2
                return 0
            fi
            ;;
        # claude: commands pass through as-is
    esac

    echo "[$(date)] [SEND-KEYS] Sending CLI command to $AGENT_ID ($effective_cli): $actual_cmd" >&2
    # Clear stale input first, then send command (text and Enter separated for Codex TUI)
    # Codex CLI: C-c when idle causes CLI to exit — skip it
    if [[ "$effective_cli" != "codex" ]]; then
        wk_send_soft C-c || return 1
        sleep 0.5
    fi
    # cmd_309 J: C-c の後に入力の行を読み、残りがあれば打たず見送る(働き中の C-c は行を消さず、残りの inbox1 に /clear が継ぎ足される)
    wk_cmd_pre_check "cli-command:${cmd%% *}" "$actual_cmd" || return 1
    WK_SENT_TEXT="$actual_cmd"   # cmd_309: 予防・確かめが読む(陣が打つ文)
    wk_send_soft "$actual_cmd" || return 1
    WK_KEYS_TYPED=1
    # /clear needs longer gap before Enter — CLI prompt may not be ready at 0.3s
    if [[ "$actual_cmd" == "/clear" || "$actual_cmd" == "/new" ]]; then
        sleep 1.0
    else
        sleep 0.3
    fi
    # cmd_309 J: Enter の直前に入力の行が打った文と一字違わぬかを確かめる(違えば Enter を送らず 1 で戻す)
    wk_enter_precheck "cli-command:${cmd%% *}" "$actual_cmd" || return 1
    if ! wk_send_soft Enter; then
        # cmd_309: 打ちかけで Enter を関門に止められた(delivery_verify が有効のときだけ記録・知らせ。off では何もせず従来どおり)
        wk_verify_delivered "$actual_cmd" "cli-command:${cmd%% *}" enter_withheld || true
        return 1
    fi
    # cmd_309: 送った後に入力欄が空になったかを確かめる(off では即戻り)。残りが陣の文だけ・他人の字・読めぬ時は、
    # 後続(3秒待ち・起動の口上)へ進まぬ: いずれも 1 で戻す(clear_sent を立てぬ・次の周期で再判定)
    local dv_rc=0
    wk_verify_delivered "$actual_cmd" "cli-command:${cmd%% *}" || dv_rc=$?
    # T1b-1: 陣の文だけ残(dv_rc=1)でも 1 で戻す。呼び手が clear_sent を立てて AUTO-RECOVERY を積むと、/clear されぬまま起こされる
    case "$dv_rc" in
        0) ;;
        *) return 1 ;;
    esac

    # /clear needs extra wait time before follow-up
    if [[ "$actual_cmd" == "/clear" ]]; then
        LAST_CLEAR_TS=$(date +%s)
        sleep 3
        # Claude: send startup prompt so agent re-runs Session Start after /clear
        if [[ "$effective_cli" == "claude" ]]; then
            send_startup_prompt
        fi
    else
        sleep 1
    fi
}

# ─── Send startup prompt after context reset ───
# Waits for agent to become idle, then sends a startup prompt that includes
# full recovery steps (identify, read task YAML, read inbox, start work).
# Codex uses a typed `x` to dismiss its suggestion UI.
# Called from both send_cli_command (clear_command) and send_context_reset.
# _startup_enter_withheld_notice — the startup text was typed but Enter was withheld. Where the delivery check
# is off for this agent nothing else will tell anybody, so send one notice (no key is sent). Where the check is
# on, its own path stays as it is (no second notice).
_startup_enter_withheld_notice() {
    [ "$AGENT_ID" != "shogun" ] || return 0
    if _dv_active; then return 0; fi
    if _held_notify "見張り役より: ${AGENT_ID} の起動の口上を入力欄に打ったが、Enter を送る関門が閉じていて送れなかった。口上が入力欄に残る見込み。画面を読んで(読むだけ)確かめよ。見張り役はこれ以上キーを送らぬ。"; then
        echo "[$(date)] [STARTUP-ENTER-WITHHELD] agent=$AGENT_ID — startup text is left on the input line; notice sent" >&2
    else
        echo "[$(date)] [STARTUP-ENTER-WITHHELD] agent=$AGENT_ID — startup text is left on the input line; notice failed" >&2
    fi
}

send_startup_prompt() {
    # Poll until agent becomes idle (prompt ready) instead of fixed sleep.
    # Max 15s (3 attempts × 5s). If still busy after 15s, proceed anyway.
    # cmd_231 工程B / 殿命 S-19 追補: 『待機中のプロンプト』と言い切れるまで待つ。最後まで言い切れなければ
    # 送らない(旧: 15秒待って "proceeding anyway" で送っていた)。送らなかった分は、次の周期の nudge(同じ関門)が起こす。
    local attempt ready=0
    for attempt in $(seq 1 "$WK_STARTUP_WAIT_TRIES"); do
        sleep 5
        if wk_pane_ready empty; then
            echo "[$(date)] [STARTUP] $AGENT_ID at idle prompt after ${attempt}×5s — sending startup prompt" >&2
            ready=1
            break
        fi
        echo "[$(date)] [STARTUP] $AGENT_ID not at idle prompt (screen=${WK_LAST_CLASS}) after ${attempt}×5s — waiting" >&2
    done
    if [ "$ready" -ne 1 ]; then
        WK_PORT="startup-prompt"; WK_REFUSED=1
        wk_log_withheld empty
        echo "[$(date)] [STARTUP] $AGENT_ID: startup prompt withheld (no idle prompt within $((WK_STARTUP_WAIT_TRIES * 5))s)" >&2
        return 0
    fi
    wk_begin_seq "startup-prompt"

    local startup_prompt=""
    startup_prompt=$(_wk_startup_prompt_text)   # cmd_309: 文は 1 か所(get_startup_prompt、無ければ既定)。内容は従来と同じ
    WK_SENT_TEXT="$startup_prompt"
    local effective_cli
    effective_cli=$(get_effective_cli_type)
    echo "[$(date)] [STARTUP] Sending startup prompt to $AGENT_ID (${effective_cli}): ${startup_prompt:0:80}..." >&2
    # Dismiss suggestion UI, then send startup prompt
    if [[ "$effective_cli" != "opencode" ]]; then
        wk_send_soft "x" || return 0
        sleep 0.3
        wk_send_soft C-u || return 0
        sleep 0.3
    fi
    wk_send_soft -l "$startup_prompt" || return 0
    sleep 0.3
    if ! wk_send_soft Enter; then
        # cmd_309: 口上は打ったが Enter を関門に止められた(2026-11-27 足軽3・6)。有効のときだけ記録・送り直し・知らせ
        wk_verify_delivered "$startup_prompt" "startup-prompt" enter_withheld || true
        _startup_enter_withheld_notice
        return 0
    fi
    STARTUP_PROMPT_SENT=1
    wk_verify_delivered "$startup_prompt" "startup-prompt" || true   # off では即戻り
}

# ─── Send context reset before new task ───
# Called when task_assigned is detected in unread messages.
# Sends the appropriate "new conversation" command per CLI type to clear
# stale context from the previous task.
# CLI mapping: claude→/clear, codex→/new, opencode→/new, cursor→/new-chat, copilot→/clear, kimi→/clear
# CLI mapping: claude→/clear, codex→/new, opencode→/new, copilot→/clear, kimi→/clear, antigravity→/clear

send_context_reset() {
    local effective_cli
    effective_cli=$(get_effective_cli_type)

    # Safety: never auto-reset context for command-layer agents.
    # Only ashigaru should receive automatic context resets (clear stale task context).
    # Shogun (human-controlled), Karo (coordinator state), Gunshi (strategic state)
    # all maintain complex running context that should not be wiped automatically.
    if [ "$AGENT_ID" = "shogun" ] || [ "$AGENT_ID" = "karo" ] || [ "$AGENT_ID" = "gunshi" ]; then
        echo "[$(date)] [SKIP] $AGENT_ID: suppressing context reset (command-layer agent)" >&2
        return 0
    fi

    # cmd_231 / 殿命S-19: 働き中と見える足軽には /clear・/new を送らぬ(観測不能もbusy側=従来の向き)。
    # 見送った場合は return 1 — 呼び出し側は NEW_CONTEXT_SENT を立てず、idleになってから送り直す。
    if agent_is_busy_for_clear; then
        [ "${CTX_BUSY_SINCE:-0}" -gt 0 ] || CTX_BUSY_SINCE=$(_now_epoch)
        echo "[$(date)] [BUSY-GUARD] $AGENT_ID: context reset withheld (agent working or not observable)" >&2
        return 1
    fi
    # cmd_231 工程B: 待機中のプロンプトと言い切れぬ画面(確認画面・判別不能 ほか)には /clear・/new も送らない
    if ! wk_gate "context-reset"; then return 1; fi

    local reset_cmd
    case "$effective_cli" in
        codex)    reset_cmd="/new" ;;
        opencode) reset_cmd="/new" ;;
        cursor)   reset_cmd="/new-chat" ;;
        claude)   reset_cmd="/clear" ;;
        copilot)  reset_cmd="/clear" ;;
        kimi)     reset_cmd="/clear" ;;
        antigravity) reset_cmd="/clear" ;;
        *)        reset_cmd="/new" ;;  # safe default (codex-safe)
    esac

    # cmd_309 J: 打つ前に入力の行を読み、残りがあれば打たず見送る(Codex/OpenCode は下で C-u を打つゆえ対象外。
    # Claude ほか・休眠の Cursor は打つ前に消さず、関門が通す inboxN の残りに継ぎ足されていた)
    if [[ "$effective_cli" != "codex" && "$effective_cli" != "opencode" ]]; then
        wk_cmd_pre_check "context-reset" "$reset_cmd" || return 1
    fi

    echo "[$(date)] [CONTEXT-RESET] Sending $reset_cmd before task_assigned for $AGENT_ID ($effective_cli)" >&2

    # Codex/OpenCode/Cursor: send new-context command as a single atomic operation.
    # When called from clear_command path, NEW_CONTEXT_SENT=1 prevents reaching here.
    # When called for standalone task_assigned, this is the only send.
    if [[ "$effective_cli" == "codex" || "$effective_cli" == "opencode" || "$effective_cli" == "cursor" ]]; then
        # Dismiss suggestion UI (Codex only) + send reset command
        if [[ "$effective_cli" == "codex" ]]; then
            wk_send_soft "x" || return 1
            sleep 0.3
        fi
        if [[ "$effective_cli" != "cursor" ]]; then
            wk_send_soft C-u || return 1
            sleep 0.3
        fi
        wk_send_soft "$reset_cmd" || return 1
        sleep 0.3
        if [[ "$effective_cli" == "cursor" ]]; then wk_enter_precheck "context-reset" "$reset_cmd" || return 1; fi   # cmd_309 J(休眠の枝)
        wk_send_soft Enter || return 1
        sleep 3
        # Codex: send startup prompt (agent has no auto-loaded instructions).
        # OpenCode: skip — agent definition is auto-loaded via --agent flag.
        if [[ "$effective_cli" == "codex" ]]; then
            send_startup_prompt
        fi
        return 0
    fi

    # Non-Codex CLIs: send /clear and wait for idle
    # Send the command (text and Enter separated for TUI compatibility)
    WK_SENT_TEXT="$reset_cmd"   # cmd_309 J: 予防・確かめが読む(陣が打つ文)
    wk_send_soft "$reset_cmd" || return 1
    # Longer gap for /clear — CLI prompt rendering needs time
    sleep 1.0
    # cmd_309 J: Enter の直前に入力の行が打った文と一字違わぬかを確かめる(違えば Enter を送らず 1 で戻す)
    wk_enter_precheck "context-reset" "$reset_cmd" || return 1
    if ! wk_send_soft Enter; then
        # 打ちかけで Enter を関門に止められた(delivery_verify が有効のときだけ記録・知らせ。off では何もせず従来どおり)
        wk_verify_delivered "$reset_cmd" "cli-command:${reset_cmd%% *}" enter_withheld || true
        return 1
    fi
    # cmd_309 J: 送った後に入力の行が空になったかを確かめる(cli-command:/clear の道・off では即戻り)。残りが陣の文だけ・他人の字・
    # 読めぬ時は 1 で戻す(LAST_CLEAR_TS を立てず、呼び手は NEW_CONTEXT_SENT を立てぬ=次の周期で再判定)
    local dv_rc=0
    wk_verify_delivered "$reset_cmd" "cli-command:${reset_cmd%% *}" || dv_rc=$?
    if [ "$dv_rc" -ne 0 ]; then return 1; fi
    # Mark /clear timestamp so agent_is_busy() treats it as busy during processing
    if [[ "$reset_cmd" == "/clear" ]]; then
        LAST_CLEAR_TS=$(date +%s)
    fi

    # Poll until agent becomes idle (prompt ready) instead of fixed sleep.
    # Max 15s (3 attempts × 5s). If still busy after 15s, proceed anyway.
    local attempt
    for attempt in 1 2 3; do
        sleep 5
        if ! agent_is_busy; then
            echo "[$(date)] [CONTEXT-RESET] $AGENT_ID idle after ${attempt}×5s — ready for nudge" >&2
            break
        fi
        echo "[$(date)] [CONTEXT-RESET] $AGENT_ID still busy after ${attempt}×5s — retrying" >&2
    done
    if agent_is_busy; then
        echo "[$(date)] [CONTEXT-RESET] $AGENT_ID still busy after 15s — proceeding anyway" >&2
    fi
}

# ─── Agent self-watch detection ───
# Check if the agent has an active inotifywait on its inbox.
# If yes, the agent will self-wake — no nudge needed.
agent_has_self_watch() {
    # Codex/Copilot/Kimi/OpenCode CLIs cannot run self-watch. Only Claude Code agents can.
    local effective_cli
    effective_cli=$(get_effective_cli_type)
    if [[ "$effective_cli" != "claude" ]]; then
        return 1  # non-Claude CLIs never have self-watch
    fi
    # For Claude Code agents: check if an inotifywait exists that is NOT
    # a child of this inbox_watcher process (exclude our own watcher).
    local my_pgid
    my_pgid=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')
    local found=1  # default: not found
    while IFS= read -r pid; do
        local pid_pgid
        pid_pgid=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')
        if [[ "$pid_pgid" != "$my_pgid" ]]; then
            found=0  # found an inotifywait NOT from our process group
            break
        fi
    done < <(pgrep -f "inotifywait.*inbox/${AGENT_ID}.yaml" 2>/dev/null)
    return $found
}

# ─── Agent busy detection (three-valued) ───
# Check if the agent's CLI is currently processing (Working/thinking/etc).
# Sending nudge during Working causes text to queue but Enter to be lost.
# Returns 0=busy(観測成功), 1=idle(観測成功), 2=unknown(観測失敗)。
# Implementation: delegates to lib/agent_status.sh (shared library) for the
# pane-based path.
#
# cmd_123 Part A / Fable裁定20260728 Q8: 「観測できなかった」(unknown) を
# 「観測してidleだった」と同一視しない。呼び出し側は自身の動作の破壊性に
# 応じて正しいfail-safeの向きを選べ — agent_is_busy() / agent_is_busy_for_clear()
# を参照。
#
# cmd_126 Part 2 / Fable裁定20260729 Q11: idleフラグの「不在」は
# 「busyの観測」ではなく「判定未了」である（Stop hook未発火・フラグ
# ディレクトリ喪失・エージェント未起動を畳み込み得る＝観測失敗側を含む）。
# フラグ不在から即busy確定する二値潰しをやめ、既存のpane解析三値経路へ
# 縦続する（不在→unknown読替ではなく、不在→本物の観測を追加する）。
agent_is_busy_tri() {
    AGENT_STATUS_UNKNOWN_REASON=""

    # /clear cooldown: treat agent as busy for 30s after /clear was sent.
    # Claude Code's /clear takes 10-30s (CLAUDE.md reload + context init).
    # Without this, nudges sent during /clear processing queue up at the prompt
    # and cause race conditions (inbox1 arrives before /clear completes).
    # This is a known state (not an observation failure), so busy, not unknown.
    local now_busy
    now_busy=$(date +%s)
    if [ "${LAST_CLEAR_TS:-0}" -gt 0 ] && [ "$((now_busy - LAST_CLEAR_TS))" -lt 30 ]; then
        echo "[$(date)] [BUSY-DETERMINATION] agent=$AGENT_ID path=cooldown verdict=busy" >&2
        return 0  # busy — /clear still processing
    fi

    local effective_cli
    effective_cli=$(get_effective_cli_type)
    if [[ "$effective_cli" == "claude" ]]; then
        # フラグ存在 = idle確定（陽性証拠として信頼。従来どおり）。
        if [ -f "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}" ]; then
            echo "[$(date)] [BUSY-DETERMINATION] agent=$AGENT_ID path=flag verdict=idle" >&2
            return 1  # idle
        fi
        # フラグ不在 = 判定未了 → pane解析へ縦続（下記の共通処理へ）。
    fi

    # pane解析。claude型はフラグ不在時の第二観測として、非claude型
    # (Codex/OpenCode等)は元来の唯一の判定経路として使う。rc=0/1/2を
    # そのまま透過する。
    agent_is_busy_check "$PANE_TARGET" "$effective_cli"
    local rc=$?
    local verdict="unknown"
    case "$rc" in
        0) verdict="busy" ;;
        1) verdict="idle" ;;
    esac
    if [ "$rc" -eq 2 ]; then
        echo "[$(date)] [UNKNOWN] Busy observation failed for $AGENT_ID: ${AGENT_STATUS_UNKNOWN_REASON:-<no reason recorded>}" >&2
        echo "[$(date)] [BUSY-DETERMINATION] agent=$AGENT_ID path=pane verdict=unknown reason=${AGENT_STATUS_UNKNOWN_REASON:-<no reason recorded>}" >&2
    else
        echo "[$(date)] [BUSY-DETERMINATION] agent=$AGENT_ID path=pane verdict=$verdict" >&2
    fi
    return "$rc"
}

# ─── Non-destructive fail-safe direction (nudge / delivery actions) ───
# unknown → treated as NOT busy (proceed with delivery). Wrong-guess loss is
# minor: one extra short nudge into a working agent's input; the inbox
# read-flag makes reprocessing idempotent (see T-NUDGE-IDEMPOTENT).
# This preserves the existing agent_is_busy() contract used throughout this
# file (0=true/busy, non-zero=false/not-busy in `if agent_is_busy; then`).
agent_is_busy() {
    agent_is_busy_tri
    local rc=$?
    [ "$rc" -eq 0 ]
}

# ─── Destructive fail-safe direction (/clear, forced-reset-class actions) ───
# unknown → treated as busy (block/defer). Wrong-guess loss is severe: /clear
# (or Escape/Ctrl-C forced interrupt) destroys an in-progress agent's context.
# Only a KNOWN idle observation (rc=1) is allowed to proceed.
agent_is_busy_for_clear() {
    agent_is_busy_tri
    local rc=$?
    [ "$rc" -ne 1 ] && return 0
    # cmd_231 / 殿命S-19: idle判定が idleフラグ由来だと、画面が働き中でも idle と読まれ得る
    # (watcher自身が未読0のtickごとにフラグを置き直し、PreToolUseが消すまで残るため)。
    # /clear系の破壊的動作では、フラグがidleでも画面が働き中なら busy とする(陽性の働き中証拠を優先)。
    # 画面が idle / 観測不能のときは従来どおり(フラグのidleを尊重)。
    local effective_cli pane_rc=0
    effective_cli=$(get_effective_cli_type)
    agent_is_busy_check "$PANE_TARGET" "$effective_cli" || pane_rc=$?
    if [ "$pane_rc" -eq 0 ]; then
        echo "[$(date)] [BUSY-GUARD] agent=$AGENT_ID idle verdict overridden: pane shows working — busy for /clear" >&2
        return 0
    fi
    return 1
}

# ─── Pane focus detection (human safety) ───
# If the target pane is currently active, avoid injecting keystrokes.
pane_is_active() {
    local active=""
    active=$(timeout 2 tmux display-message -p -t "$PANE_TARGET" '#{pane_active}' 2>/dev/null || true)
    [ "$active" = "1" ]
}

# ─── Session attach detection ───
# Function: session_has_client
# Description: Checks if the tmux session containing PANE_TARGET has at least
#   one client attached. Used to avoid suppressing send-keys when no human is
#   watching (e.g. single-pane shogun session where pane_is_active is always true).
# Arguments: none (uses global PANE_TARGET)
# Returns: 0 if at least one client is attached, 1 otherwise
session_has_client() {
    local session_name
    session_name=$(timeout 2 tmux display-message -p -t "$PANE_TARGET" '#{session_name}' 2>/dev/null || true)
    [ -n "$session_name" ] && [ "$(tmux list-clients -t "$session_name" 2>/dev/null | wc -l)" -gt 0 ]
}

# ─── Send wake-up nudge ───
# Layered approach:
#   1. If agent has active inotifywait self-watch → skip (agent wakes itself)
#   2. If agent is busy (Working) → skip (nudge during Working loses Enter)
#   3. tmux send-keys (短いnudgeのみ、timeout 5s)
send_wakeup() {
    local unread_count="$1"
    local nudge="inbox${unread_count}"

    if [ "${FINAL_ESCALATION_ONLY:-0}" = "1" ]; then
        echo "[$(date)] [SKIP] FINAL_ESCALATION_ONLY=1, suppressing normal nudge for $AGENT_ID" >&2
        return 0
    fi

    # 優先度1: Agent self-watch — nudge不要（エージェントが自分で気づく）
    if agent_has_self_watch; then
        echo "[$(date)] [SKIP] Agent $AGENT_ID has active self-watch, no nudge needed" >&2
        return 0
    fi

    # 優先度2: Agent busy — nudge送信するとEnterが消失するためスキップ
    # Claude Code: Stop hook catches unread at turn end. Skip nudge to avoid Enter loss.
    # Exception: shogun — ntfy must be delivered immediately regardless of busy state.
    if agent_is_busy && [[ "$AGENT_ID" != "shogun" ]]; then
        local busy_cli_wakeup
        busy_cli_wakeup=$(get_effective_cli_type)
        if [[ "$busy_cli_wakeup" == "claude" ]]; then
            echo "[$(date)] [SKIP] Agent $AGENT_ID is busy (claude) — Stop hook will deliver, no nudge" >&2
        else
            echo "[$(date)] [SKIP] Agent $AGENT_ID is busy ($busy_cli_wakeup), deferring nudge" >&2
        fi
        return 0
    fi

    # cmd_231 工程B / 殿命 S-19 追補: 起こし(nudge)も、画面が『待機中のプロンプト』と言い切れるときだけ送る。
    # 旧: idle flag(または未観測)だけを根拠に送り、確認画面・作業中の足軽にも inboxN+Enter が入った(今宵 20件)。
    # 見送ったら throttle も記帳しない(待機に戻った最初の周期で送る)。長く言い切れぬときは busy_guard_tick が殿へ知らせる。
    if ! wk_gate "nudge"; then
        return 0
    fi

    if should_throttle_nudge "$unread_count"; then
        return 0
    fi

    # cmd_321: 関門と間引きを通り、キーを打つ列に入った印(shogun_inbox_guard_tick が「合図を打った」と記帳する根拠)
    WK_NUDGE_ATTEMPTED=1

    # Shogun: deliver nudge via send-keys like other agents.
    # ntfy messages must reach Claude Code directly.

    # 優先度3: tmux send-keys（テキストとEnterを分離 — Codex TUI対策）
    echo "[$(date)] [SEND-KEYS] Sending nudge to $PANE_TARGET for $AGENT_ID" >&2

    # Codex suggestion UI dismissal: typing any character dismisses the autocomplete
    # suggestion prompt (› Implement {feature} etc.) that traps idle agents.
    # Sequence: "x" (dismiss suggestion) → C-u (clear input) → nudge → Enter
    local effective_cli_for_nudge
    effective_cli_for_nudge=$(get_effective_cli_type)

    # OpenCode/Gemini agents: use explicit instruction instead of terse "inboxN"
    # These agents cannot parse "inbox2" as a protocol trigger
    if [[ "$effective_cli_for_nudge" == "opencode" ]] || [[ "$effective_cli_for_nudge" == "gemini" ]] || [[ "$effective_cli_for_nudge" == "antigravity" ]]; then
        nudge="queue/inbox/${AGENT_ID}.yaml と queue/tasks/${AGENT_ID}.yaml を Read してタスクを実行せよ。完了後 scripts/inbox_write.sh で軍師に報告すること。"
    fi

    # 非Claudeエージェント（gemini/opencode）は inbox を自律的に read:true にできない
    # inbox_watcher 側で自動既読にすることで重複 nudge を防ぐ
    if [[ "$effective_cli_for_nudge" == "gemini" ]] || [[ "$effective_cli_for_nudge" == "antigravity" ]] || [[ "$effective_cli_for_nudge" == "opencode" ]]; then
        python3 -c "
import sys, re
path = '${INBOX}'
try:
    with open(path, 'r') as f:
        content = f.read()
    updated = re.sub(r'^(\s+read: )false', r'\1true', content, flags=re.MULTILINE)
    with open(path, 'w') as f:
        f.write(updated)
    print('[auto-mark] Marked all messages as read for ${AGENT_ID}', file=sys.stderr)
except Exception as e:
    print(f'[auto-mark] Failed: {e}', file=sys.stderr)
" 2>&1 >&2 || true
    fi

    if [[ "$effective_cli_for_nudge" == "codex" ]]; then
        wk_send_soft "x" || return 0
        sleep 0.3
        wk_send_soft C-u || return 0
        sleep 0.3
    fi

    WK_SENT_TEXT="$nudge"   # cmd_309: 予防・確かめが読む(陣が打つ文)
    # 行クリア（残存テキスト除去）→ nudge送信 → Enter → 確認 → 最大2回リトライ
    local max_retries=2
    local attempt=0
    while [ $attempt -le $max_retries ]; do
        # C-u で行をクリア(見送ったら以降のキーも送らず終える)
        wk_send_soft C-u || return 0
        sleep 0.3
        # nudge 送信
        if ! wk_send_keys "$nudge"; then
            if [ "$WK_REFUSED" -eq 1 ]; then return 0; fi
            echo "[$(date)] WARNING: send-keys nudge failed for $AGENT_ID (attempt $((attempt+1)))" >&2
            attempt=$((attempt+1))
            continue
        fi
        sleep 0.3
        if ! wk_send_soft Enter; then
            # cmd_309: 打ちかけで Enter を関門に止められた(有効のときだけ記録・知らせ。off では何もせず従来どおり)
            wk_verify_delivered "$nudge" "nudge" enter_withheld || true
            return 0
        fi
        sleep 0.5
        if [[ "$effective_cli_for_nudge" == "codex" ]]; then
            # Codex echoes submitted text in the transcript; seeing inboxN after
            # Enter does not mean it is still stuck in the input field.
            LAST_ASSIGNMENT_TS=$(date +%s)
            echo "[$(date)] Wake-up sent to $AGENT_ID (${unread_count} unread, attempt $((attempt+1)), cli=codex)" >&2
            return 0
        fi
        # 送信確認
        if _dv_active; then
            # cmd_309: delivery_verify が有効 — 入力欄の枠で確かめる(下の旧い確かめ=末尾5行に文字列があるか、は使わぬ)。
            # 届かなかった(陣の文だけ・他人の字・読めぬ)時は、重ねて送らず呼び側へ戻る(送り直しは wk_recover_residue が 1 回だけ)
            local dv_rc=0
            wk_verify_delivered "$nudge" "nudge" || dv_rc=$?
            if [ "$dv_rc" -ne 0 ]; then return 0; fi
        else
        # 送信確認: capture-pane でプロンプトにnudgeテキストが残っていないか確認
        local pane_content
        pane_content=$(timeout 3 tmux capture-pane -t "$PANE_TARGET" -p 2>/dev/null | tail -5 || echo "")
        if echo "$pane_content" | grep -qF "$nudge"; then
            # nudgeテキストが残存 → 送信失敗 → C-u クリアしてリトライ
            echo "[$(date)] WARNING: nudge text still visible in pane, retrying (attempt $((attempt+1)))" >&2
            wk_send_soft C-u || return 0
            sleep 0.3
            attempt=$((attempt+1))
            continue
        fi
        fi
        # 送信成功
        # NOTE: アイドルフラグは削除しない。nudge送信≠エージェント起動確認。
        # フラグを消すと agent_is_busy()=true → 以降のnudge全スキップ → デッドロック。
        # フラグはエージェントが実際に作業開始した時に自然消滅する（stop_hook設計と整合）。
        LAST_ASSIGNMENT_TS=$(date +%s)
        echo "[$(date)] Wake-up sent to $AGENT_ID (${unread_count} unread, attempt $((attempt+1)))" >&2
        return 0
    done
    echo "[$(date)] WARNING: send-keys failed after $max_retries retries for $AGENT_ID" >&2
    return 0  # Never return 1 — set -euo pipefail would kill the watcher daemon
}

# ─── Send wake-up nudge with Escape prefix ───
# Phase 2 escalation: Copilot/Kimi get Escape×2 + single Ctrl-C + nudge.
# Claude/Codex/OpenCode fall back to a plain nudge.
send_wakeup_with_escape() {
    local unread_count="$1"
    local nudge="inbox${unread_count}"
    local effective_cli
    effective_cli=$(get_effective_cli_type)

    # Safety: never send Escape escalation to shogun. It can wipe the Lord's input.
    if [ "$AGENT_ID" = "shogun" ]; then
        echo "[$(date)] [SKIP] shogun: suppressing Escape escalation; sending plain nudge" >&2
        send_wakeup "$unread_count"
        return 0
    fi

    # Codex CLI: ESC は「中断」になりやすく、人間操作中の事故も多い。
    # Phase 2 の Escape エスカレーションは無効化し、通常 nudge のみに落とす。
    if [[ "$effective_cli" == "codex" ]]; then
        echo "[$(date)] [SKIP] codex: suppressing Escape escalation for $AGENT_ID; sending plain nudge" >&2
        send_wakeup "$unread_count"
        return 0
    fi

    # Claude Code: Stop hookがturn終了時にinbox未読を検出→自動処理する。
    # Escape送信は処理中のturnを中断させるため有害。Phase 2は通常nudgeに落とす。
    if [[ "$effective_cli" == "claude" ]]; then
        echo "[$(date)] [SKIP] claude: suppressing Escape escalation for $AGENT_ID (Stop hook handles delivery); sending plain nudge" >&2
        send_wakeup "$unread_count"
        return 0
    fi

    # OpenCode: Escape is bound to session_interrupt in the pinned TUI config.
    # Phase 2 must not interrupt the session; fall back to a plain nudge.
    if [[ "$effective_cli" == "opencode" || "$effective_cli" == "antigravity" ]]; then
        echo "[$(date)] [SKIP] opencode: suppressing Escape escalation for $AGENT_ID (Escape interrupts the session); sending plain nudge" >&2
        send_wakeup "$unread_count"
        return 0
    fi

    if [ "${FINAL_ESCALATION_ONLY:-0}" = "1" ]; then
        echo "[$(date)] [SKIP] FINAL_ESCALATION_ONLY=1, suppressing phase2 nudge for $AGENT_ID" >&2
        return 0
    fi

    if agent_has_self_watch; then
        return 0
    fi

    # Phase 2 still skips if agent is busy — Escape during Working would interrupt.
    # Escape/Ctrl-C is a forced-interrupt-class action (強制リセット類), so unknown
    # observation must fail toward NOT sending it (agent_is_busy_for_clear direction).
    if agent_is_busy_for_clear; then
        echo "[$(date)] [SKIP] Agent $AGENT_ID is busy (Working), deferring Phase 2 nudge" >&2
        return 0
    fi

    # cmd_231 工程B: Escape も『待機中のプロンプト』と言い切れる画面にだけ送る
    if ! wk_gate "escape-nudge"; then return 0; fi

    echo "[$(date)] [SEND-KEYS] ESCALATION Phase 2: Escape×2 + nudge for $AGENT_ID (cli=$effective_cli)" >&2
    # Escape×2 to exit any mode
    wk_send_soft Escape Escape || return 0
    sleep 0.5
    if [[ "$effective_cli" == "copilot" || "$effective_cli" == "kimi" ]]; then
        wk_send_soft C-c || return 0
        sleep 0.5
    fi
    if wk_send_keys "$nudge"; then
        sleep 0.3
        wk_send_soft Enter || return 0
        echo "[$(date)] Escape+nudge sent to $AGENT_ID (${unread_count} unread, cli=$effective_cli)" >&2
        return 0
    fi
    if [ "$WK_REFUSED" -eq 1 ]; then return 0; fi

    echo "[$(date)] WARNING: send-keys failed for Escape+nudge ($AGENT_ID)" >&2
    return 0  # Never return 1 — set -euo pipefail would kill the watcher daemon
}

# ─── Busy guard: 待機と言い切れぬ状態が長く続くときの知らせ (cmd_231 / 殿命 S-19・追補 00:20) ───
# キー(/clear・nudge ほか)は送らず、殿へ ntfy で知らせる。足軽ごとの状態ファイル(<BUSYGUARD_STATE_DIR>/<agent>.state,
# key=value)に「待機と言い切れぬ画面が連続して観測された開始時刻」を持つ。idle が1度観測されたら止まる。
#   busy_since        待機と言い切れぬ画面(作業中・確認画面・判別不能)が観測され続けている開始時刻
#   unread_since      その間に未読が残り続けている開始時刻
#   last_seen         最後に観測した時刻(途切れたら数え直す)
#   unread_notified / long_notified   各知らせを最後に出した時刻   *_attempt  最後に試みた時刻
#   confirm_since / confirm_sig / confirm_notified / confirm_attempt   確認画面(同じ画面の署名=末尾8行の cksum)
# 判定は wk_screen_class(画面のみ)。idleフラグは watcher が置き直すので『待機』の証拠に使えない。
# 画面を取れなかった(failed)ときは、連続を始めも止めもしない(保持)。
_bg_state_file() { echo "${BUSYGUARD_STATE_DIR}/${AGENT_ID}.state"; }
# cmd_274: lord_reports の合図済み・ntfy 済みの id → 時刻(epoch)。状態ファイルの lr_woke_<id> / lr_ntfy_<id> 行
declare -A BG_LR_WOKE=() BG_LR_NTFY=()
BG_LR_NTFY_ATTEMPT=0
# cmd_321: 将軍の受信箱の見張り(shogun_inbox_guard_tick)の状態。si_seen_<id>=その未読 id を最初に観測した epoch /
#   si_recheck=数え直しの合図を最後に打った epoch / si_notified=殿へ最後に ntfy した epoch / si_ep_first=知らせた止まりの始め /
#   si_attempt=ntfy 失敗の最後の試み。将軍の state だけが持つ(0 の鍵・空は 1 行も書かぬ)
declare -A BG_SI_SEEN=()
# cmd_550: 全部の cmd が待ちの時に知らせ済みの BAD・DONE の行(cksum → 知らせた epoch)。状態ファイルの wt_sent_<cksum> 行
declare -A BG_WT_SENT=()
BG_SI_RECHECK=0; BG_SI_NOTIFIED=0; BG_SI_EP_FIRST=0; BG_SI_ATTEMPT=0

# ─── cmd_449 直し1: 止まりをまたいだ数え直し(A1 無音・A2 将軍の未読 30 分・A3 lord_reports 30 分・A4 保留 15 分) ───
# 陣は毎日止まり(WSL を落とす)起き直す。止まっていた間の壁時計を「無音」「未読のまま」「保留のまま」に入れると、出陣の直後に誤った知らせが飛ぶ。
# 見張り役の process の最初の周期で 1 度だけ、前の process が最後に動いておった刻(WATCHER_LAST_ALIVE)を読み、今まで 300 秒(BUSYGUARD_RESUME_GAP_SEC)
# より空いておれば『起き直し』とし、その刻(今)を WATCHER_RESUME_EPOCH に置く。数え始めの刻が WATCHER_RESUME_EPOCH より前なら、そこへ寄せて数える
# (知らせを消す向きは止まりの時間の分だけ。見張り役が動いておる間の無音・未読・保留は今までどおり鳴る)。
#   最後に動いておった刻: 将軍=logs/shogun_inbox_audit の最新の日の最後の行の刻(30 秒の周期ごとに書かれる)/ 将軍以外=状態 file の last_seen
#   起き直しの刻は <agent>.resume.state に残す(300 秒より早い 2 度目の起動でも、最初の起き直しの刻を引き継ぐ)
#   読むだけの口: 状態 file(last_seen)・audit log は読むだけで書き換えぬ。書くのは <agent>.resume.state だけ。
#   process の中の長い途切れ(スリープ)は扱わぬ(A6 の型。busy_guard_tick の 300 秒の数え直しは別)
WATCHER_RESUME_CHECKED=0
WATCHER_RESUME_EPOCH=0
_resume_file() { echo "${BUSYGUARD_STATE_DIR}/${AGENT_ID}.resume.state"; }
# _resume_last_alive — 前の process が最後に動いておった epoch(分からねば 0)
_resume_last_alive() {
    local v=0 x newest line k val f
    if [ "$AGENT_ID" = "shogun" ]; then
        for x in "${SCRIPT_DIR}"/logs/shogun_inbox_audit/*.log; do [ -f "$x" ] && newest=$x; done
        if [ -n "${newest:-}" ]; then
            line=$(tail -n 1 "$newest" 2>/dev/null || true)
            v=$(date -d "${line%% *}" +%s 2>/dev/null || echo 0)
        fi
    else
        f=$(_bg_state_file)
        if [ -f "$f" ]; then
            while IFS='=' read -r k val; do
                if [ "$k" = "last_seen" ]; then v=$val; break; fi
            done < "$f"
        fi
    fi
    case "$v" in ''|*[!0-9]*) v=0 ;; esac
    echo "$v"
}
# _resume_probe [今(epoch秒)] — process の最初の呼びだけが働く(2 度目以降は何もせぬ)。戻り値は常に 0
_resume_probe() {
    [ "${WATCHER_RESUME_CHECKED:-0}" = 1 ] && return 0
    WATCHER_RESUME_CHECKED=1
    local now="${1:-$(_now_epoch)}" last f v="" prev=0 tmp
    f=$(_resume_file)
    if [ -f "$f" ]; then read -r v < "$f" 2>/dev/null || true; fi
    case "$v" in ''|*[!0-9]*) ;; *) prev=$v ;; esac
    WATCHER_RESUME_EPOCH=$prev
    last=$(_resume_last_alive)
    if [ "$last" -gt 0 ] && [ "$((now - last))" -gt "$BUSYGUARD_RESUME_GAP_SEC" ]; then
        WATCHER_RESUME_EPOCH=$now
        tmp="${f}.tmp.$$"
        if mkdir -p "$BUSYGUARD_STATE_DIR" 2>/dev/null && printf '%s\n' "$now" > "$tmp" 2>/dev/null && mv -f "$tmp" "$f" 2>/dev/null; then :; fi
        echo "[$(date)] [RESUME] agent=$AGENT_ID gap=$((now - last))s — 見張り役が止まっておった(前に動いた刻から ${BUSYGUARD_RESUME_GAP_SEC}s 超)。無音・未読・保留の数え始めを今に寄せる" >&2
    fi
    return 0
}
# _resume_floor <数え始めの epoch> — 起き直しの刻より前なら起き直しの刻へ寄せた値を返す
_resume_floor() {
    if [ "${WATCHER_RESUME_EPOCH:-0}" -gt "$1" ]; then echo "$WATCHER_RESUME_EPOCH"; else echo "$1"; fi
}

_bg_load() {
    BG_BUSY_SINCE=0; BG_UNREAD_SINCE=0; BG_LAST_SEEN=0
    BG_UNREAD_NOTIFIED=0; BG_LONG_NOTIFIED=0; BG_UNREAD_ATTEMPT=0; BG_LONG_ATTEMPT=0
    BG_CONFIRM_SINCE=0; BG_CONFIRM_SIG=0; BG_CONFIRM_NOTIFIED=0; BG_CONFIRM_ATTEMPT=0
    BG_ST_SINCE=0; BG_ST_SIG=0; BG_ST_SENT=0; BG_ST_SENT_SIG=0; BG_ST_RUN_FIRST=0
    BG_ST_NTFY_SENT=0; BG_ST_ATTEMPT=0; BG_ST_NTFY_ATTEMPT=0; BG_ST_STATE=0
    BG_AI_SINCE=0; BG_AI_SENT=0; BG_AI_SENT_SIG=0; BG_AI_RUN_FIRST=0
    BG_AI_NTFY_SENT=0; BG_AI_ATTEMPT=0; BG_AI_NTFY_ATTEMPT=0; BG_AI_STATE=0
    BG_AI_SIL_SENT=0; BG_AI_SIL_LR=0   # cmd_410: 無音の知らせ(P1)。最後に知らせた時刻・その時の最後の lord_report の時刻
    _is_state_zero   # idle-seats notice (is_* keys)
    BG_UNREAD_KARO=0; BG_UNREAD_KARO_ATTEMPT=0
    BG_LR_WOKE=(); BG_LR_NTFY=(); BG_LR_NTFY_ATTEMPT=0
    BG_SI_SEEN=(); BG_SI_RECHECK=0; BG_SI_NOTIFIED=0; BG_SI_EP_FIRST=0; BG_SI_ATTEMPT=0
    _fz_state_zero   # frozen-screen watch (fz_* keys)
    _dv_state_zero   # cmd_309: delivery_verify の状態(dv_* の鍵)
    BG_DV_CFG=0      # cmd_317 W3: 止まりの記録を付けた時の設定(1=observe・2=enforce・0=記録なし/不明)。_dv_state_zero では戻さぬ(止まりの記録ではないゆえ)
    local f k v
    f=$(_bg_state_file)
    [ -f "$f" ] || return 0
    while IFS='=' read -r k v; do
        case "$v" in ''|*[!0-9]*) continue ;; esac
        case "$k" in
            busy_since) BG_BUSY_SINCE=$v ;;
            unread_since) BG_UNREAD_SINCE=$v ;;
            last_seen) BG_LAST_SEEN=$v ;;
            unread_notified) BG_UNREAD_NOTIFIED=$v ;;
            long_notified) BG_LONG_NOTIFIED=$v ;;
            unread_attempt) BG_UNREAD_ATTEMPT=$v ;;
            long_attempt) BG_LONG_ATTEMPT=$v ;;
            confirm_since) BG_CONFIRM_SINCE=$v ;;
            confirm_sig) BG_CONFIRM_SIG=$v ;;
            confirm_notified) BG_CONFIRM_NOTIFIED=$v ;;
            confirm_attempt) BG_CONFIRM_ATTEMPT=$v ;;
            stall_since) BG_ST_SINCE=$v ;;
            stall_sig) BG_ST_SIG=$v ;;
            stall_sent) BG_ST_SENT=$v ;;
            stall_sent_sig) BG_ST_SENT_SIG=$v ;;
            stall_run_first) BG_ST_RUN_FIRST=$v ;;
            stall_ntfy_sent) BG_ST_NTFY_SENT=$v ;;
            stall_attempt) BG_ST_ATTEMPT=$v ;;
            stall_ntfy_attempt) BG_ST_NTFY_ATTEMPT=$v ;;
            stall_state) BG_ST_STATE=$v ;;
            ai_since) BG_AI_SINCE=$v ;;
            ai_sent) BG_AI_SENT=$v ;;
            ai_sent_sig) BG_AI_SENT_SIG=$v ;;
            ai_run_first) BG_AI_RUN_FIRST=$v ;;
            ai_ntfy_sent) BG_AI_NTFY_SENT=$v ;;
            ai_attempt) BG_AI_ATTEMPT=$v ;;
            ai_ntfy_attempt) BG_AI_NTFY_ATTEMPT=$v ;;
            ai_state) BG_AI_STATE=$v ;;
            ai_sil_sent) BG_AI_SIL_SENT=$v ;;
            ai_sil_lr) BG_AI_SIL_LR=$v ;;
            is_since) BG_IS_SINCE=$v ;;
            is_sent) BG_IS_SENT=$v ;;
            is_attempt) BG_IS_ATTEMPT=$v ;;
            is_unk_since) BG_IS_UNK_SINCE=$v ;;
            is_unk_sent) BG_IS_UNK_SENT=$v ;;
            is_unk_attempt) BG_IS_UNK_ATTEMPT=$v ;;
            is_ack_ts) BG_IS_ACK_TS=$v ;;
            is_ack_sig) BG_IS_ACK_SIG=$v ;;
            is_ack_log) BG_IS_ACK_LOG=$v ;;
            is_state) BG_IS_STATE=$v ;;
            wt_at) BG_WT_AT=$v ;;
            wt_sent_*) if [[ "${k#wt_sent_}" =~ ^[0-9]+$ ]]; then BG_WT_SENT[${k#wt_sent_}]=$v; fi ;;
            unread_karo) BG_UNREAD_KARO=$v ;;
            unread_karo_attempt) BG_UNREAD_KARO_ATTEMPT=$v ;;
            lr_ntfy_attempt) BG_LR_NTFY_ATTEMPT=$v ;;
            si_recheck) BG_SI_RECHECK=$v ;;
            si_notified) BG_SI_NOTIFIED=$v ;;
            si_ep_first) BG_SI_EP_FIRST=$v ;;
            si_attempt) BG_SI_ATTEMPT=$v ;;
            fz_since) BG_FZ_SINCE=$v ;;
            fz_sig) BG_FZ_SIG=$v ;;
            fz_obs) BG_FZ_OBS=$v ;;
            fz_sent) BG_FZ_SENT=$v ;;
            fz_ntfy) BG_FZ_NTFY=$v ;;
            fz_attempt) BG_FZ_ATTEMPT=$v ;;
            dv_stuck) BG_DV_STUCK=$v ;;
            dv_retry) BG_DV_RETRY=$v ;;
            dv_imm) BG_DV_IMM=$v ;;
            dv_since) BG_DV_SINCE=$v ;;
            dv_sig) BG_DV_SIG=$v ;;
            dv_karo_sent) BG_DV_KARO_SENT=$v ;;
            dv_lord_sent) BG_DV_LORD_SENT=$v ;;
            dv_karo_attempt) BG_DV_KARO_ATTEMPT=$v ;;
            dv_lord_attempt) BG_DV_LORD_ATTEMPT=$v ;;
            dv_cfg) BG_DV_CFG=$v ;;
            lr_woke_*) if [[ "${k#lr_woke_}" =~ ^[A-Za-z0-9_]+$ ]]; then BG_LR_WOKE[${k#lr_woke_}]=$v; fi ;;
            lr_ntfy_*) if [[ "${k#lr_ntfy_}" =~ ^[A-Za-z0-9_]+$ ]]; then BG_LR_NTFY[${k#lr_ntfy_}]=$v; fi ;;
            si_seen_*) if [[ "${k#si_seen_}" =~ ^[A-Za-z0-9_]+$ ]]; then BG_SI_SEEN[${k#si_seen_}]=$v; fi ;;
        esac
    done < "$f"
    return 0
}

_bg_save() {
    local f tmp
    f=$(_bg_state_file)
    mkdir -p "$BUSYGUARD_STATE_DIR" 2>/dev/null || return 0
    tmp="${f}.tmp.$$"
    {
        echo "busy_since=$BG_BUSY_SINCE"
        echo "unread_since=$BG_UNREAD_SINCE"
        echo "last_seen=$BG_LAST_SEEN"
        echo "unread_notified=$BG_UNREAD_NOTIFIED"
        echo "long_notified=$BG_LONG_NOTIFIED"
        echo "unread_attempt=$BG_UNREAD_ATTEMPT"
        echo "long_attempt=$BG_LONG_ATTEMPT"
        echo "confirm_since=$BG_CONFIRM_SINCE"
        echo "confirm_sig=$BG_CONFIRM_SIG"
        echo "confirm_notified=$BG_CONFIRM_NOTIFIED"
        echo "confirm_attempt=$BG_CONFIRM_ATTEMPT"
        echo "stall_since=$BG_ST_SINCE"
        echo "stall_sig=$BG_ST_SIG"
        echo "stall_sent=$BG_ST_SENT"
        echo "stall_sent_sig=$BG_ST_SENT_SIG"
        echo "stall_run_first=$BG_ST_RUN_FIRST"
        echo "stall_ntfy_sent=$BG_ST_NTFY_SENT"
        echo "stall_attempt=$BG_ST_ATTEMPT"
        echo "stall_ntfy_attempt=$BG_ST_NTFY_ATTEMPT"
        echo "stall_state=$BG_ST_STATE"
        echo "ai_since=$BG_AI_SINCE"
        echo "ai_sent=$BG_AI_SENT"
        echo "ai_sent_sig=$BG_AI_SENT_SIG"
        echo "ai_run_first=$BG_AI_RUN_FIRST"
        echo "ai_ntfy_sent=$BG_AI_NTFY_SENT"
        echo "ai_attempt=$BG_AI_ATTEMPT"
        echo "ai_ntfy_attempt=$BG_AI_NTFY_ATTEMPT"
        echo "ai_state=$BG_AI_STATE"
        # cmd_410: 無音の知らせ。0 の鍵は書かぬ(旗 off の間は状態ファイルの中身が変わらぬ)
        if [ "${BG_AI_SIL_SENT:-0}" != 0 ]; then echo "ai_sil_sent=$BG_AI_SIL_SENT"; fi
        if [ "${BG_AI_SIL_LR:-0}" != 0 ]; then echo "ai_sil_lr=$BG_AI_SIL_LR"; fi
        # idle-seats notice: keys with a 0 value are not written (flag off leaves the file as it was)
        if [ "${BG_IS_SINCE:-0}" != 0 ]; then echo "is_since=$BG_IS_SINCE"; fi
        if [ "${BG_IS_SENT:-0}" != 0 ]; then echo "is_sent=$BG_IS_SENT"; fi
        if [ "${BG_IS_ATTEMPT:-0}" != 0 ]; then echo "is_attempt=$BG_IS_ATTEMPT"; fi
        if [ "${BG_IS_UNK_SINCE:-0}" != 0 ]; then echo "is_unk_since=$BG_IS_UNK_SINCE"; fi
        if [ "${BG_IS_UNK_SENT:-0}" != 0 ]; then echo "is_unk_sent=$BG_IS_UNK_SENT"; fi
        if [ "${BG_IS_UNK_ATTEMPT:-0}" != 0 ]; then echo "is_unk_attempt=$BG_IS_UNK_ATTEMPT"; fi
        if [ "${BG_IS_ACK_TS:-0}" != 0 ]; then echo "is_ack_ts=$BG_IS_ACK_TS"; fi
        if [ "${BG_IS_ACK_SIG:-0}" != 0 ]; then echo "is_ack_sig=$BG_IS_ACK_SIG"; fi
        if [ "${BG_IS_ACK_LOG:-0}" != 0 ]; then echo "is_ack_log=$BG_IS_ACK_LOG"; fi
        if [ "${BG_IS_STATE:-0}" != 0 ]; then echo "is_state=$BG_IS_STATE"; fi
        if [ "${BG_WT_AT:-0}" != 0 ]; then echo "wt_at=$BG_WT_AT"; fi
        local _wt_key
        for _wt_key in "${!BG_WT_SENT[@]}"; do echo "wt_sent_${_wt_key}=${BG_WT_SENT[$_wt_key]}"; done
        echo "unread_karo=$BG_UNREAD_KARO"
        echo "unread_karo_attempt=$BG_UNREAD_KARO_ATTEMPT"
        # cmd_274: 殿への報告(lord_reports)の合図済み・ntfy 済みの id(将軍の state だけが持つ。空なら1行も出さぬ)
        local _lr_id
        for _lr_id in "${!BG_LR_WOKE[@]}"; do echo "lr_woke_${_lr_id}=${BG_LR_WOKE[$_lr_id]}"; done
        for _lr_id in "${!BG_LR_NTFY[@]}"; do echo "lr_ntfy_${_lr_id}=${BG_LR_NTFY[$_lr_id]}"; done
        if [ "${BG_LR_NTFY_ATTEMPT:-0}" != 0 ]; then echo "lr_ntfy_attempt=$BG_LR_NTFY_ATTEMPT"; fi
        # cmd_321: 将軍の受信箱の見張り(si_*)。0・空は書かぬ
        local _si_id
        for _si_id in "${!BG_SI_SEEN[@]}"; do echo "si_seen_${_si_id}=${BG_SI_SEEN[$_si_id]}"; done
        if [ "${BG_SI_RECHECK:-0}" != 0 ]; then echo "si_recheck=$BG_SI_RECHECK"; fi
        if [ "${BG_SI_NOTIFIED:-0}" != 0 ]; then echo "si_notified=$BG_SI_NOTIFIED"; fi
        if [ "${BG_SI_EP_FIRST:-0}" != 0 ]; then echo "si_ep_first=$BG_SI_EP_FIRST"; fi
        if [ "${BG_SI_ATTEMPT:-0}" != 0 ]; then echo "si_attempt=$BG_SI_ATTEMPT"; fi
        # frozen-screen watch: keys with a 0 value are not written
        if [ "${BG_FZ_SINCE:-0}" != 0 ]; then echo "fz_since=$BG_FZ_SINCE"; fi
        if [ "${BG_FZ_SIG:-0}" != 0 ]; then echo "fz_sig=$BG_FZ_SIG"; fi
        if [ "${BG_FZ_OBS:-0}" != 0 ]; then echo "fz_obs=$BG_FZ_OBS"; fi
        if [ "${BG_FZ_SENT:-0}" != 0 ]; then echo "fz_sent=$BG_FZ_SENT"; fi
        if [ "${BG_FZ_NTFY:-0}" != 0 ]; then echo "fz_ntfy=$BG_FZ_NTFY"; fi
        if [ "${BG_FZ_ATTEMPT:-0}" != 0 ]; then echo "fz_attempt=$BG_FZ_ATTEMPT"; fi
        # cmd_309: delivery_verify の状態(0 の鍵は書かぬ=off の時に状態ファイルの中身は変わらぬ)
        # (if 文で書く: 最後の行が偽でも、この波括弧の戻り値を 1 にして状態ファイルの更新を落とさぬため)
        if [ "${BG_DV_STUCK:-0}" != 0 ]; then echo "dv_stuck=$BG_DV_STUCK"; fi
        if [ "${BG_DV_RETRY:-0}" != 0 ]; then echo "dv_retry=$BG_DV_RETRY"; fi
        if [ "${BG_DV_IMM:-0}" != 0 ]; then echo "dv_imm=$BG_DV_IMM"; fi
        if [ "${BG_DV_SINCE:-0}" != 0 ]; then echo "dv_since=$BG_DV_SINCE"; fi
        if [ "${BG_DV_SIG:-0}" != 0 ]; then echo "dv_sig=$BG_DV_SIG"; fi
        if [ "${BG_DV_KARO_SENT:-0}" != 0 ]; then echo "dv_karo_sent=$BG_DV_KARO_SENT"; fi
        if [ "${BG_DV_LORD_SENT:-0}" != 0 ]; then echo "dv_lord_sent=$BG_DV_LORD_SENT"; fi
        if [ "${BG_DV_KARO_ATTEMPT:-0}" != 0 ]; then echo "dv_karo_attempt=$BG_DV_KARO_ATTEMPT"; fi
        if [ "${BG_DV_LORD_ATTEMPT:-0}" != 0 ]; then echo "dv_lord_attempt=$BG_DV_LORD_ATTEMPT"; fi
        if [ "${BG_DV_CFG:-0}" != 0 ]; then echo "dv_cfg=$BG_DV_CFG"; fi
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$f" 2>/dev/null || rm -f "$tmp" 2>/dev/null
    return 0
}

_bg_reset_confirm() { BG_CONFIRM_SINCE=0; BG_CONFIRM_SIG=0; BG_CONFIRM_NOTIFIED=0; BG_CONFIRM_ATTEMPT=0; }

_bg_reset_run() {
    BG_BUSY_SINCE=0; BG_UNREAD_SINCE=0
    BG_UNREAD_NOTIFIED=0; BG_LONG_NOTIFIED=0; BG_UNREAD_ATTEMPT=0; BG_LONG_ATTEMPT=0
    BG_UNREAD_KARO=0; BG_UNREAD_KARO_ATTEMPT=0
    _bg_reset_confirm
}

# 足軽の現在の task_id(取れなければ "不明")。秘匿値は載らぬ値のみ。
_bg_task_id() {
    local tf="${SCRIPT_DIR}/queue/tasks/${AGENT_ID}.yaml" t=""
    if [ -f "$tf" ]; then
        t=$(grep -m1 -E '^[[:space:]]*task_id:' "$tf" 2>/dev/null | sed -E 's/^[[:space:]]*task_id:[[:space:]]*//; s/^["'"'"']//; s/["'"'"'][[:space:]]*$//; s/[[:space:]]+#.*$//' || true)
    fi
    echo "${t:-不明}"
}

# _bg_confirm_closed <now> <task_id> — cmd_317 B2: 確認画面が閉じた(確認画面でない回が来た)。知らせを出していた時だけ
#   「閉じた(継続 N 分)」を1行、知らせた先と同じ殿の ntfy へ出す。出していなければ黙る(猶予の内に閉じた=2分で自ら閉じた型は 0 通)。
#   どちらでも確認画面の状態は戻す(数え直し)。送りに失敗しても再送せぬ(ログに [NOTIFY-FAIL] が残る)。
_bg_confirm_closed() {
    local now="$1" task_id="$2" mins
    if [ "$BG_CONFIRM_SINCE" -gt 0 ] && [ "$BG_CONFIRM_NOTIFIED" -gt 0 ]; then
        mins=$(( (now - BG_CONFIRM_SINCE) / 60 ))
        echo "[$(date)] [BUSY-GUARD] notify(confirm-closed) agent=$AGENT_ID confirm_for=${mins}m task=$task_id" >&2
        _bg_notify confirm_closed "✅ ${AGENT_ID}の確認画面が閉じた(継続${mins}分、task=${task_id})" || true
    fi
    _bg_reset_confirm
}

# _bg_notify <種別> <本文> — 0=送れた。送り先は BUSYGUARD_NOTIFY_CMD(試験の写し)、無ければ scripts/ntfy.sh。
# cmd_231 工程B(軍師指摘1): 戻り値(終了コード)を必ずログに残す。失敗は [NOTIFY-FAIL] で見えるようにし、黙って捨てぬ。
# ログに載せるのは 種別・足軽名・終了コード・失敗の分類のみ(本文・topic・認証・ntfy.sh の生のエラー文は載せない)。
# 失敗しても watcher は落とさぬ(戻り値で返すだけ)。再試行は呼び側が BUSYGUARD_RETRY_SEC 間隔で行う。
_bg_notify() {
    local kind="$1" msg="$2" rc=0 err="" reason="unclassified"
    # 標準出力は捨て、標準エラーだけを分類のために受ける(生の文言はログに載せない)
    if [ -n "$BUSYGUARD_NOTIFY_CMD" ]; then
        err=$({ timeout 20 "$BUSYGUARD_NOTIFY_CMD" "$msg" >/dev/null; } 2>&1) || rc=$?
    else
        err=$({ timeout 20 bash "${SCRIPT_DIR}/scripts/ntfy.sh" "$msg" >/dev/null; } 2>&1) || rc=$?
    fi
    if [ "$rc" -eq 0 ]; then
        echo "[$(date)] [NOTIFY-OK] kind=$kind agent=$AGENT_ID rc=0" >&2
        return 0
    fi
    if [ "$rc" -eq 124 ]; then
        reason="timeout"
    else
        case "$err" in
            *"secrets.env not found"*) reason="secrets_file_missing" ;;
            *"NTFY_TOPIC is not set"*) reason="topic_unset" ;;
            *"curl exit"*) reason="curl_error" ;;
            *"HTTP status"*) reason="http_error" ;;
        esac
    fi
    echo "[$(date)] [NOTIFY-FAIL] kind=$kind agent=$AGENT_ID rc=$rc reason=$reason — 殿に届いていない。${BUSYGUARD_RETRY_SEC}秒後に再試行する" >&2
    return "$rc"
}

# ─── Lord reports: 将軍を起こす・30分の fail-loud (cmd_274 工程2・4 / 殿命 2026-11-09) ───
# 家老が queue/lord_reports.yaml に積んだ『殿への報告』(scripts/lord_reports.sh)が将軍に読まれぬまま残るのを防ぐ。
#   工程2: 将軍が待機中(idle)かつ入力欄が空と判じたときだけ、短い合図『lord_reports を確認』を1回打つ(1件に1回)。
#   工程4: 将軍が待機中のまま、最も古い unread の created_at から notify_after_minutes 分以上たったら殿へ ntfy(1件に1通)。
# 呼ばれる所: メインループの timeout 枝(check_and_heal_dead_cli の隣)。AGENT_ID=shogun のときだけ・flag が on のときだけ入る。
#   ASW_PROCESS_TIMEOUT=0(将軍の process_unread を timeout で回さぬ)は外さぬ。busy_guard_tick(将軍は除外)も通さぬ。
# YAML は自分で解かぬ・書かぬ。入口は `lord_reports.sh pending`(行=<id><TAB><created_at の epoch 秒>)の出力だけ。
# 合図済み・ntfy 済みの id は logs/watcher_busy/shogun.state(lr_woke_<id> / lr_ntfy_<id>)に残し、watcher の再起動をまたぐ。
# flag(既定 off): config/settings.yaml の lord_reports: 節。節が無ければ両方 off=今と同じ振る舞い。tick ごとに読む。
#   wake_enabled(既定 false) / notify_enabled(既定 false) / notify_after_minutes(既定 30)。wake と notify は別々に切れる。
# 試験用の口: LORD_REPORTS_CMD(pending を出す実行ファイル。空なら scripts/lord_reports.sh) / LORD_REPORTS_NUDGE(合図の文面)
LORD_REPORTS_CMD=${LORD_REPORTS_CMD:-}
LORD_REPORTS_NUDGE=${LORD_REPORTS_NUDGE:-"lord_reports を確認"}

# _read_lord_reports_settings — 『<wake> <notify> <分>』を1行で出す。読めぬ・節が無い・誤記は false false 30(安全側)
_read_lord_reports_settings() {
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import yaml
w, n, m = 'false', 'false', 30
try:
    with open('${SCRIPT_DIR}/config/settings.yaml', encoding='utf-8') as f:
        data = yaml.safe_load(f) or {}
    sec = data.get('lord_reports')
    if isinstance(sec, dict):
        if sec.get('wake_enabled') is True: w = 'true'
        if sec.get('notify_enabled') is True: n = 'true'
        v = sec.get('notify_after_minutes')
        if isinstance(v, int) and not isinstance(v, bool) and v > 0: m = v
except Exception:
    pass
print(w, n, m)
" 2>/dev/null || echo "false false 30"
}

# _lr_pending — pending を読み、LR_IDS / LR_EPOCHS に積む。コマンドが失敗したら 1(掃除も合図もせぬ)
_lr_pending() {
    local out rc=0 id ep
    LR_IDS=(); LR_EPOCHS=()
    if [ -n "$LORD_REPORTS_CMD" ]; then
        out=$(timeout 10 "$LORD_REPORTS_CMD" pending 2>/dev/null) || rc=$?
    else
        out=$(timeout 10 bash "${SCRIPT_DIR}/scripts/lord_reports.sh" pending 2>/dev/null) || rc=$?
    fi
    [ "$rc" -eq 0 ] || return 1
    while IFS=$'\t' read -r id ep; do
        [[ "$id" =~ ^[A-Za-z0-9_]+$ ]] || continue
        [[ "$ep" =~ ^[0-9]+$ ]] || continue
        LR_IDS+=("$id"); LR_EPOCHS+=("$ep")
    done <<< "$out"
    return 0
}

# _lr_send_wakeup — 合図を1回打つ。送信口は wk_gate → wk_send_keys/wk_send_soft の1本だけ(send_wakeup には相乗りせぬ)。
# 0=打った。1=見送った(待機と言い切れぬ・入力欄が空と言い切れぬ・tmux 失敗)=記帳せず次の周期で再判定(fail-safe)。
# 2=文面は打ったが Enter の直前の確かめで見送った(殿の打ちかけが混ざった・画面を読めぬ)=Enter は送らず、
#   殿の入力欄に追い打ち(C-u 等)もせぬ。合図済みとして記帳する(1件に1回の禁止を守る。取りこぼしは30分 ntfy が拾う)。
_lr_send_wakeup() {
    wk_gate "lord_reports" || return 1
    wk_send_soft C-u || return 1
    sleep 0.3
    wk_send_keys "$LORD_REPORTS_NUDGE" || return 1
    sleep 0.3
    # Enter の直前に入力欄を読み直す。入力欄が合図の文面と一字違わぬときだけ Enter を送る
    _wk_classify pending
    if [ "$WK_CLASS_RESULT" != idle ] || [ "$WK_PROMPT_TEXT" != "$LORD_REPORTS_NUDGE" ]; then
        echo "[$(date)] [LORD-REPORTS] Enter withheld screen=${WK_CLASS_RESULT:-?} prompt_len=${#WK_PROMPT_TEXT} — 入力欄が合図の文面と一致せぬ(殿の打ちかけの混入か読めぬ)ゆえ Enter を送らず、入力欄にも触れぬ" >&2
        return 2
    fi
    wk_send_soft Enter || return 1
    return 0
}

lord_reports_tick() {
    [ "$AGENT_ID" = "shogun" ] || return 0
    local wake notify mins
    read -r wake notify mins < <(_read_lord_reports_settings) || true
    if [ "${wake:-false}" != true ] && [ "${notify:-false}" != true ]; then return 0; fi
    mins=$(_bg_posint "${mins:-30}" 30)

    if ! _lr_pending; then
        echo "[$(date)] [LORD-REPORTS] pending を読めぬ(lord_reports.sh の失敗)— この周期は何もせぬ" >&2
        return 0
    fi
    _bg_load
    local now changed=0 i id n_new=0
    now=$(_now_epoch)
    _resume_probe "$now"   # cmd_449 直し1(A3)
    # night stop: the owner is asleep and urgent things have the phone notices of their own
    if _ns_held "$now"; then
        BG_NS_HELD_LAST=$now
        if [ "$BG_NS_HELD_LOGGED" != 1 ] && [ "${#LR_IDS[@]}" -gt 0 ]; then
            BG_NS_HELD_LOGGED=1
            echo "[$(date)] [NIGHT-STOP] lord_reports wake held unread=${#LR_IDS[@]}" >&2
        fi
        wake=false; notify=false
    else
        BG_NS_HELD_LOGGED=0
    fi
    local -A present=()
    for id in "${LR_IDS[@]}"; do present[$id]=1; done

    # told になった(pending から消えた)id は状態から掃除する
    for id in "${!BG_LR_WOKE[@]}"; do
        if [ -z "${present[$id]:-}" ]; then unset "BG_LR_WOKE[$id]"; changed=1; fi
    done
    for id in "${!BG_LR_NTFY[@]}"; do
        if [ -z "${present[$id]:-}" ]; then unset "BG_LR_NTFY[$id]"; changed=1; fi
    done

    # 工程2: 合図済みでない id があるとき合図1回。その時の unread の id をすべて合図済みにする
    if [ "$wake" = true ] && [ "${#LR_IDS[@]}" -gt 0 ]; then
        for id in "${LR_IDS[@]}"; do
            if [ -z "${BG_LR_WOKE[$id]:-}" ]; then n_new=$((n_new + 1)); fi
        done
        if [ "$n_new" -gt 0 ]; then
            local wrc=0
            _lr_send_wakeup || wrc=$?
            if [ "$wrc" -eq 0 ]; then
                for id in "${LR_IDS[@]}"; do BG_LR_WOKE[$id]=$now; done
                changed=1
                echo "[$(date)] [LORD-REPORTS] wake sent unread=${#LR_IDS[@]} new=$n_new" >&2
            elif [ "$wrc" -eq 2 ]; then
                # 文面は打った・Enter は見送った: 再送せぬよう合図済みと記す(30分 ntfy が取りこぼしを拾う)
                for id in "${LR_IDS[@]}"; do BG_LR_WOKE[$id]=$now; done
                changed=1
                echo "[$(date)] [LORD-REPORTS] wake Enter withheld unread=${#LR_IDS[@]} new=$n_new — 合図済みと記す(再送せぬ)" >&2
            else
                echo "[$(date)] [LORD-REPORTS] wake withheld unread=${#LR_IDS[@]} screen=${WK_LAST_CLASS:-?} — 次の周期で再判定する" >&2
            fi
        fi
    fi

    # 工程4: 将軍が待機中のまま、unread が notify_after_minutes 分以上 → 殿へ ntfy(1件に1通)
    if [ "$notify" = true ] && [ "${#LR_IDS[@]}" -gt 0 ]; then
        local -a aged=()
        local since
        for ((i = 0; i < ${#LR_IDS[@]}; i++)); do
            id="${LR_IDS[i]}"
            since=$(_resume_floor "${LR_EPOCHS[i]}")
            if [ "$since" -lt "$BG_NS_HELD_LAST" ]; then since=$BG_NS_HELD_LAST; fi
            if [ -z "${BG_LR_NTFY[$id]:-}" ] && [ $((now - since)) -ge $((mins * 60)) ]; then aged+=("$id"); fi
        done
        if [ "${#aged[@]}" -gt 0 ] \
           && { [ "${BG_LR_NTFY_ATTEMPT:-0}" -eq 0 ] || [ $((now - BG_LR_NTFY_ATTEMPT)) -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
            # 待機中か: 入力欄に合図の文面だけが残る(Enter が落ちた)画面も待機中と見る(WK_ALLOW_LR_NUDGE。合図は再送せぬ)
            WK_ALLOW_LR_NUDGE=1
            _wk_classify empty
            WK_ALLOW_LR_NUDGE=0
            if [ "$WK_CLASS_RESULT" = idle ]; then
                if _bg_notify lord_reports "🚨 将軍への報告が${mins}分読まれていません(${#aged[@]}件)"; then
                    for id in "${aged[@]}"; do BG_LR_NTFY[$id]=$now; done
                    BG_LR_NTFY_ATTEMPT=0
                else
                    BG_LR_NTFY_ATTEMPT=$now
                fi
                changed=1
            fi
        fi
    fi

    if [ "$changed" -eq 1 ]; then _bg_save; fi
    return 0
}

# ─── 将軍の受信箱の見張り: 記録・数え直し・30分の知らせ (cmd_321 / 殿裁定 2026-11-30 12:14 の A1-3・A2-1・A2-3) ───
# 将軍の受信箱(queue/inbox/shogun.yaml)への書き込みの取りこぼし・未読の放置を、見張り役が自分で追えるようにする。
#   A1-3 記録(常に on・読み専用): 受信箱の変更の事象ごと(trigger=event)と 30 秒の周期ごと(trigger=tick)に、
#        項の id の一覧と hash を logs/shogun_inbox_audit/YYYYMMDD.log へ 1 行追記する(1 日 1 ファイル・30 日より古い日の分は消す)。
#        対象は将軍の受信箱だけ(殿の名の文 from: lord が入るのは将軍の受信箱だけ。全員にすると量と読みが 9 倍になるだけで正確さは上がらぬ)。
#        受信箱は読むだけ(ロックも取らず書き換えぬ)。読めぬ・解けぬときは probe-failed の 1 行(0 件とは書かぬ)。
#   A2-1 数え直し(flag shogun_guard.recheck_enabled・既定 off): timeout の周期で未読の数だけを読み、1 件以上なら send_wakeup へ進む。
#        process_unread・check_auto_heal・/clear・入力欄の掃除には入らぬ。殿の字が入力欄にある・働き中・確認画面・読めぬ画面は、
#        send_wakeup の中の KEY-GATE(wk_gate)が 1 キーも送らず戻す。連打せぬよう最短 SHOGUN_GUARD_NUDGE_INTERVAL 秒(既定 120)あける。
#   A2-3 30 分の知らせ(flag shogun_guard.notify_enabled・既定 off): 未読が notify_after_minutes(既定 30)分残ったら殿へ ntfy、続けば同じ間隔ごと、
#        既読で閉じたら知らせていた時だけ 1 行(cmd_317 K317-2 の形)。経過は見張り役が観測した時刻(受信箱の手書きの timestamp は使わぬ)。
# 呼ばれる所: メインループ。timeout の枝(lord_reports_tick の次)=記録+数え直し+知らせ / event の枝(process_unread の前)=記録だけ。AGENT_ID=shogun のときだけ入る。
# flag は config/settings.yaml の shogun_guard: 節(tick ごとに読む)。節が無い・誤記・読めぬは両方 false(安全側)。off の間は未読の判定にも入らぬ。
SHOGUN_GUARD_NUDGE_INTERVAL=${SHOGUN_GUARD_NUDGE_INTERVAL:-120}
SHOGUN_AUDIT_KEEP_DAYS=${SHOGUN_AUDIT_KEEP_DAYS:-30}
WK_NUDGE_ATTEMPTED=0
SI_LAST_SKIP=""   # 数え直しを見送った理由(変わった時だけログに出す)

# _read_shogun_guard_settings — 『<recheck> <notify> <分>』を 1 行で出す。読めぬ・節が無い・誤記は false false 30(安全側)
_read_shogun_guard_settings() {
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import yaml
r, n, m = 'false', 'false', 30
try:
    with open('${SCRIPT_DIR}/config/settings.yaml', encoding='utf-8') as f:
        data = yaml.safe_load(f) or {}
    sec = data.get('shogun_guard')
    if isinstance(sec, dict):
        if sec.get('recheck_enabled') is True: r = 'true'
        if sec.get('notify_enabled') is True: n = 'true'
        v = sec.get('notify_after_minutes')
        if isinstance(v, int) and not isinstance(v, bool) and v > 0: m = v
except Exception:
    pass
print(r, n, m)
" 2>/dev/null || echo "false false 30"
}

# _si_fmt_epoch <epoch> <date の書式> — GNU date と BSD date の両方で epoch を整形する
_si_fmt_epoch() {
    date -d "@$1" "+$2" 2>/dev/null || date -r "$1" "+$2" 2>/dev/null || echo "unknown"
}

# _si_probe — 将軍の受信箱を読み専用で読む(ロックを取らぬ)。成功なら 0 とし SI_N / SI_UNREAD / SI_HASH / SI_IDS(配列=id:from:r|u) /
#   SI_UNREAD_IDS(配列=未読の id)を埋める。読めぬ・解けぬなら 1(SI_ERR に分類)。0 件と取り違えぬ(cmd_126 の決め)。
#   hash=各項(全ての鍵)を整列した JSON にして連ねた sha1 の先頭 16 字。id は ^[A-Za-z0-9_]+$ に整える(状態の鍵に使うため)。
_si_probe() {
    local out rc=0 kind a b c d
    SI_N=0; SI_UNREAD=0; SI_HASH=""; SI_IDS=(); SI_UNREAD_IDS=(); SI_ERR=""
    out=$(INBOX_PATH="$INBOX" timeout 10 "$SCRIPT_DIR/.venv/bin/python3" - 2>/dev/null << 'PY'
import hashlib, json, os, re, sys
import yaml
try:
    with open(os.environ.get("INBOX_PATH", ""), "r", encoding="utf-8") as f:
        data = yaml.safe_load(f) or {}
    msgs = data.get("messages", []) or []
    if not isinstance(msgs, list):
        raise ValueError("messages is not a list")
    h = hashlib.sha1()
    rows = []
    unread = 0
    for i, m in enumerate(msgs):
        if not isinstance(m, dict):
            m = {"_raw": str(m)}
        h.update(json.dumps(m, sort_keys=True, ensure_ascii=False, default=str).encode("utf-8"))
        h.update(b"\n")
        mid = re.sub(r"[^A-Za-z0-9_]", "_", str(m.get("id") or "noid%d" % i))
        frm = re.sub(r"[^A-Za-z0-9_]", "_", str(m.get("from") or "-"))[:12]
        is_read = bool(m.get("read", False))
        if not is_read:
            unread += 1
        rows.append((mid, frm, "r" if is_read else "u"))
    print("OK\t%d\t%d\t%s" % (len(rows), unread, h.hexdigest()[:16]))
    for mid, frm, st in rows:
        print("M\t%s\t%s\t%s" % (mid, frm, st))
except Exception as e:
    print("ERR\t%s" % type(e).__name__)
PY
    ) || rc=$?
    if [ "$rc" -ne 0 ] || [ -z "$out" ]; then SI_ERR="probe_failed"; return 1; fi
    while IFS=$'\t' read -r kind a b c d; do
        case "$kind" in
            OK)
                [[ "$a" =~ ^[0-9]+$ ]] && [[ "$b" =~ ^[0-9]+$ ]] || { SI_ERR="bad_output"; return 1; }
                SI_N=$a; SI_UNREAD=$b; SI_HASH=$c ;;
            M)
                SI_IDS+=("${a}:${b}:${c}")
                if [ "$c" = "u" ]; then SI_UNREAD_IDS+=("$a"); fi ;;
            ERR) SI_ERR="${a:-parse_failed}"; return 1 ;;
        esac
    done <<< "$out"
    if [ -z "$SI_HASH" ]; then SI_ERR="no_header"; return 1; fi
    return 0
}

# _si_audit <trigger> <now> — A1-3: 1 行追記する。書けなくても戻り値は 0(見張り役を落とさぬ)。受信箱には触れぬ。
_si_audit() {
    local trig="$1" now="$2" dir day file iso line prev="" lasth
    dir="${SCRIPT_DIR}/logs/shogun_inbox_audit"
    mkdir -p "$dir" 2>/dev/null || return 0
    day=$(_si_fmt_epoch "$now" %Y%m%d); iso=$(_si_fmt_epoch "$now" %Y-%m-%dT%H:%M:%S%z)
    file="${dir}/${day}.log"
    if [ -n "$SI_ERR" ]; then
        line="${iso} trigger=${trig} probe-failed reason=${SI_ERR}"
    else
        lasth="${dir}/.last_hash"
        [ -f "$lasth" ] && prev=$(head -c 64 "$lasth" 2>/dev/null || true)
        local ids_csv="" x
        for x in "${SI_IDS[@]}"; do ids_csv+="${ids_csv:+,}${x}"; done
        line="${iso} trigger=${trig} n=${SI_N} unread=${SI_UNREAD} hash=${SI_HASH}"
        if [ -n "$prev" ] && [ "$prev" != "$SI_HASH" ]; then line+=" changed=1"; fi
        line+=" ids=${ids_csv:--}"
        if [ "$prev" != "$SI_HASH" ]; then printf '%s\n' "$SI_HASH" > "$lasth" 2>/dev/null || true; fi
    fi
    printf '%s\n' "$line" >> "$file" 2>/dev/null || true
    # 30 日より古い日の分(*.log だけ)を消す。1 日 1 本ゆえ 1 回に高々 1 本。日が替わった最初の書き込みの時だけ走らせる
    if [ ! -e "${dir}/.pruned_${day}" ]; then
        : > "${dir}/.pruned_${day}" 2>/dev/null || true
        find "$dir" -maxdepth 1 -type f \( -name '*.log' -o -name '.pruned_*' \) -mtime +"$SHOGUN_AUDIT_KEEP_DAYS" -delete 2>/dev/null || true
    fi
    return 0
}

# _si_log_skip <理由> <本文> — 見送りの理由が変わった時だけログに出す(30 秒ごとに同じ行を出さぬ)
_si_log_skip() {
    if [ "$SI_LAST_SKIP" != "$1" ]; then
        SI_LAST_SKIP="$1"
        echo "[$(date)] [SHOGUN-GUARD] $2" >&2
    fi
}

shogun_inbox_guard_tick() {
    [ "$AGENT_ID" = "shogun" ] || return 0
    local trig="${1:-tick}" now
    now=$(_now_epoch)
    _resume_probe "$now"   # cmd_449 直し1: 必ず _si_audit(この周期の audit 行)より前。前の process の最後の行を読むため
    local probe_ok=1
    _si_probe || probe_ok=0
    _si_audit "$trig" "$now"
    [ "$trig" = "tick" ] || return 0

    local recheck notify mins
    read -r recheck notify mins < <(_read_shogun_guard_settings) || true
    if [ "${recheck:-false}" != true ] && [ "${notify:-false}" != true ]; then return 0; fi
    mins=$(_bg_posint "${mins:-30}" 30)
    if [ "$probe_ok" -ne 1 ]; then
        _si_log_skip "probe_failed" "受信箱を読めぬ(${SI_ERR})— この周期は数え直しも知らせもせぬ(0 件とは読まぬ)"
        return 0
    fi

    _bg_load
    local changed=0 id i
    local -A present=()
    for id in "${SI_UNREAD_IDS[@]}"; do present[$id]=1; done

    # A2-3: 観測時刻の記帳(未読の id ごとに最初に見た epoch)。既読になった id は掃除する
    if [ "$notify" = true ]; then
        for id in "${SI_UNREAD_IDS[@]}"; do
            if [ -z "${BG_SI_SEEN[$id]:-}" ]; then BG_SI_SEEN[$id]=$now; changed=1; fi
        done
        for id in "${!BG_SI_SEEN[@]}"; do
            if [ -z "${present[$id]:-}" ]; then unset "BG_SI_SEEN[$id]"; changed=1; fi
        done
        if [ "$SI_UNREAD" -eq 0 ]; then
            if [ "$BG_SI_NOTIFIED" -gt 0 ]; then
                local cmins=$(( (now - (BG_SI_EP_FIRST > 0 ? BG_SI_EP_FIRST : BG_SI_NOTIFIED)) / 60 ))
                [ "$cmins" -lt 0 ] && cmins=0
                echo "[$(date)] [SHOGUN-GUARD] notify(closed) unread=0 held_for=${cmins}m" >&2
                _bg_notify shogun_inbox_closed "✅ 将軍の受信箱の未読が既読になった(継続${cmins}分)" || true
                BG_SI_NOTIFIED=0; BG_SI_EP_FIRST=0; BG_SI_ATTEMPT=0; changed=1
            fi
        else
            local oldest=$now s
            for id in "${SI_UNREAD_IDS[@]}"; do
                s=$(_resume_floor "${BG_SI_SEEN[$id]:-$now}")   # cmd_449 直し1(A2): 止まりの時間は未読に数えぬ
                [ "$s" -lt "$oldest" ] && oldest=$s
            done
            local age=$((now - oldest))
            local due=0
            if [ "$age" -ge $((mins * 60)) ]; then
                if [ "$BG_SI_NOTIFIED" -eq 0 ] || [ $((now - BG_SI_NOTIFIED)) -ge $((mins * 60)) ]; then due=1; fi
            fi
            if [ "$due" -eq 1 ] && { [ "$BG_SI_ATTEMPT" -eq 0 ] || [ $((now - BG_SI_ATTEMPT)) -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
                local amins=$((age / 60))
                echo "[$(date)] [SHOGUN-GUARD] notify unread=${SI_UNREAD} oldest_for=${amins}m" >&2
                if _bg_notify shogun_inbox "🚨 将軍の受信箱の未読が${amins}分残っています(${SI_UNREAD}件)"; then
                    [ "$BG_SI_EP_FIRST" -eq 0 ] && BG_SI_EP_FIRST=$oldest
                    BG_SI_NOTIFIED=$now; BG_SI_ATTEMPT=0
                else
                    BG_SI_ATTEMPT=$now
                fi
                changed=1
            fi
        fi
    fi

    # A2-1: 数え直し。未読 1 件以上のとき send_wakeup(KEY-GATE を通る既存の口)へ進む。最短の間をあける
    if [ "$recheck" = true ]; then
        if [ "$SI_UNREAD" -eq 0 ]; then
            SI_LAST_SKIP=""
        elif [ "$BG_SI_RECHECK" -gt 0 ] && [ $((now - BG_SI_RECHECK)) -lt "$SHOGUN_GUARD_NUDGE_INTERVAL" ]; then
            _si_log_skip "interval" "recheck unread=${SI_UNREAD} skipped reason=interval(最短 ${SHOGUN_GUARD_NUDGE_INTERVAL} 秒)"
        else
            WK_NUDGE_ATTEMPTED=0
            send_wakeup "$SI_UNREAD" || true
            if [ "${WK_NUDGE_ATTEMPTED:-0}" = "1" ]; then
                BG_SI_RECHECK=$now; changed=1; SI_LAST_SKIP=""
                echo "[$(date)] [SHOGUN-GUARD] recheck unread=${SI_UNREAD} → send_wakeup" >&2
            else
                _si_log_skip "gate:${WK_LAST_CLASS:-?}" "recheck unread=${SI_UNREAD} skipped reason=gate/throttle screen=${WK_LAST_CLASS:-?} — 待機と入力欄の空を言い切れぬ(または間引き・self-watch)ゆえキーは送らぬ"
            fi
        fi
    fi

    if [ "$changed" -eq 1 ]; then _bg_save; fi
    return 0
}

# _bg_screen_sig — 確認画面の署名(末尾8行の cksum・数字のみ)。同じ確認画面かどうかの判定用。
_bg_screen_sig() {
    local sig
    sig=$(timeout 2 tmux capture-pane -t "$PANE_TARGET" -p 2>/dev/null | grep -v '^[[:space:]]*$' | tail -8 | cksum | cut -d' ' -f1) || sig=""
    case "$sig" in ''|*[!0-9]*) sig=1 ;; esac
    echo "$sig"
}

# ─── Stalled-task wake-up (cmd_252) ───
# task YAML が assigned / in_progress のまま、agent が待機(画面idle + idleフラグ)で居続けるのを見張り、2段で起こす。
#   1段目: 本人へ scripts/inbox_write.sh(from=inbox_watcher, type=info)。キーは直接打たず、既存の inbox の経路
#          (nudge → 待機中のプロンプトと言い切れるときだけ送る KEY-GATE)に乗せる。同じ task へは stalled_first_repeat_minutes に1回まで。
#   2段目: 1段目の後さらに stalled_ntfy_after_minutes 待機のままなら、既存の reporting(scripts/ntfy.sh)で殿へ ntfy。
# 『待機』の判定は新しく作らず、既存の2つを併せて使う:
#   - 画面: busy_guard_tick が取る wk_screen_class(idle のときだけ)  - idleフラグ: ${IDLE_FLAG_DIR:-/tmp}/shogun_idle_<agent>
#   フラグだけでは足りない(watcher 自身が未読0の周期ごとに置き直すので、働き中でも立っている)ため、画面が idle であることも要る。
# 対象: shogun 以外。task YAML(queue/tasks/<agent>.yaml)を持たない agent は対象外(家老・軍師が持たぬ場合)。
# 黙って何もしない分岐を作らぬ: 判定の結果(追跡開始・見送りの理由・間引き・送信・失敗)は [STALLED-TASK] でログに残す。
#   見送り・間引きは理由が変わったときだけ(毎tickは出さない)。状態は busy_guard の状態ファイルに同居(stall_* の鍵)。
_st_active_status() { case "${1:-}" in assigned|in_progress) return 0 ;; *) return 1 ;; esac; }

# _st_log_state <状態の鍵> <本文...> — 鍵が前回と変わったときだけログに出す
_st_log_state() {
    local key="$1" sig
    shift
    sig=$(printf '%s' "$key" | cksum | cut -d' ' -f1)
    if [ "${BG_ST_STATE:-0}" != "$sig" ]; then
        BG_ST_STATE=$sig
        echo "[$(date)] [STALLED-TASK] $*" >&2
    fi
    return 0
}

# 待機の時計(と、その時計に紐づく送信の記録)を捨てる。1段目の最終送信時刻(間引き用・task ごと)は残す。
_st_reset_run() {
    BG_ST_SINCE=0; BG_ST_SIG=0; BG_ST_RUN_FIRST=0
    BG_ST_NTFY_SENT=0; BG_ST_ATTEMPT=0; BG_ST_NTFY_ATTEMPT=0
}

# _st_read_task — ST_TASK_FILE_OK(1=読めた/0=無い/2=読めない)・ST_TASK_ID(安全な文字のみ)・ST_TASK_STATUS を埋める
_st_read_task() {
    local tf="${SCRIPT_DIR}/queue/tasks/${AGENT_ID}.yaml" out
    ST_TASK_FILE_OK=0; ST_TASK_ID=""; ST_TASK_STATUS=""
    [ -f "$tf" ] || return 0
    out=$("$SCRIPT_DIR/.venv/bin/python3" -c "
import sys, yaml
try:
    with open(sys.argv[1], encoding='utf-8') as f:
        d = yaml.safe_load(f) or {}
    t = d.get('task') or {}
    print(str(t.get('task_id') or '').strip())
    print(str(t.get('status') or '').strip())
except Exception:
    print('__ERR__')
" "$tf" 2>/dev/null) || out="__ERR__"
    # 読めない(YAMLの誤り・task が空)は fail-loud の対象(呼び側が task_unreadable をログに残す)
    if [ -z "$out" ] || [ "$(printf '%s\n' "$out" | sed -n '1p')" = "__ERR__" ]; then
        ST_TASK_FILE_OK=2
        return 0
    fi
    ST_TASK_FILE_OK=1
    ST_TASK_ID=$(printf '%s\n' "$out" | sed -n '1p' | tr -cd 'A-Za-z0-9_.-' | cut -c1-64)
    ST_TASK_STATUS=$(printf '%s\n' "$out" | sed -n '2p' | tr -cd 'A-Za-z0-9_-' | cut -c1-32)
    [ -n "$ST_TASK_ID" ] || ST_TASK_ID="不明"
    return 0
}

# _st_send_stage1 <task_id> — 1段目。0=送れた。キーは打たず inbox_write.sh を通す(戻り値と失敗はログに残す)。
_st_send_stage1() {
    local tid="$1" rc=0
    timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" "$AGENT_ID" \
        "task ${tid} が未完了のまま待機している。裏の処理の状態を確かめて続けよ。裏の処理がまだ動いているなら、何も始めずにそのまま手番を終えてよい。計測や作業をやり直さない(二重に走らせない)。終わっていれば結果を読んで続きを進めよ。この通知を既読(read: true)にしてから手番を終えよ。" info inbox_watcher \
        --task_id="$tid" >/dev/null 2>&1 || rc=$?
    return "$rc"
}

# _st_stage1_state <task_id> — この task への最新の1段目(from=inbox_watcher の info)の既読状態: unread / read / none
# 既存の read フラグ(inbox の read:)で判定する。読めない・見つからないときは none(呼び側が理由つきで扱う)。
_st_stage1_state() {
    INBOX_PATH="$INBOX" ST_TID="$1" "$SCRIPT_DIR/.venv/bin/python3" -c "
import os, yaml
try:
    with open(os.environ['INBOX_PATH'], encoding='utf-8') as f:
        d = yaml.safe_load(f) or {}
    ms = [m for m in (d.get('messages') or [])
          if m.get('from') == 'inbox_watcher' and m.get('type') == 'info' and m.get('task_id') == os.environ['ST_TID']]
    print('none' if not ms else ('read' if ms[-1].get('read', False) else 'unread'))
except Exception:
    print('none')
" 2>/dev/null || echo none
}

# _st_tick <画面の分類> <いま(epoch秒)> — busy_guard_tick から1サイクルに1回
_st_tick() {
    local cls="$1" now="$2"
    local reason st tid sig elapsed mins since_sent msg s1
    # 画面を取れなかった: 時計を始めも止めもしない(保持)
    case "$cls" in
        idle) ;;
        failed)
            _st_log_state "screen_failed" "skip agent=$AGENT_ID reason=screen_failed — 画面を取れず待機か判じられぬ。時計は保持する"
            return 0 ;;
        *)
            # cmd_309: 送りの止まり(dv_stuck)を記録済みなら、判別不能の画面でも待機の時計を捨てぬ(入力欄に残った字が
            # 『待機でない』に見せて止まりの追跡を塞ぐのを防ぐ)。delivery_verify が有効のときだけ
            if [ "$cls" = "undetermined" ] && [ "${BG_DV_STUCK:-0}" -gt 0 ] && _dv_active; then
                _st_log_state "dv_stuck_hold" "hold agent=$AGENT_ID reason=delivery_stuck screen=$cls — 送りの止まりを記録済み。待機の時計を捨てずに数え続ける"
            else
                _st_reset_run
                _st_log_state "not_idle_screen:$cls" "skip agent=$AGENT_ID reason=not_idle_screen screen=$cls — 待機でない(働き中/確認画面/判別不能)。待機の時計は捨てた"
                return 0
            fi ;;
    esac
    if [ ! -f "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}" ]; then
        _st_reset_run
        _st_log_state "no_idle_flag" "skip agent=$AGENT_ID reason=no_idle_flag — 画面はidleだがidleフラグが無い。待機の時計は捨てた"
        return 0
    fi
    _st_read_task
    if [ "$ST_TASK_FILE_OK" = 0 ]; then
        _st_reset_run
        _st_log_state "no_task" "skip agent=$AGENT_ID reason=no_task — queue/tasks/${AGENT_ID}.yaml が無い(task を持たぬ agent は対象外)"
        return 0
    fi
    if [ "$ST_TASK_FILE_OK" = 2 ]; then
        _st_reset_run
        _st_log_state "task_unreadable" "skip agent=$AGENT_ID reason=task_unreadable — queue/tasks/${AGENT_ID}.yaml を読めぬ。待機の時計は捨てた"
        return 0
    fi
    st="${ST_TASK_STATUS:-empty}"
    if ! _st_active_status "$st"; then
        _st_reset_run
        _st_log_state "status_$st" "skip agent=$AGENT_ID reason=status_$st task=$ST_TASK_ID — task が未完了でない(assigned/in_progress のみ対象)。待機の時計は捨てた"
        return 0
    fi

    # cmd_309 §2.4: delivery_verify が同じ止まりを家老・殿へ知らせた間は、待機停滞の1段目・2段目を重ねぬ(時計は動かさず保持)。
    # 止まりの印(dv_karo_sent/dv_lord_sent/dv_imm)は入力欄が空になれば全て戻る=別の訳で止まれば今どおり出る。off・無効では素通り。
    if _dv_notified_stop; then
        _st_log_state "dv_notified" "hold agent=$AGENT_ID reason=delivery_verify_notified — 送りの止まりを家老・殿へ知らせ済み。待機停滞の知らせは重ねず時計を保持する"
        return 0
    fi
    tid="$ST_TASK_ID"
    sig=$(printf '%s' "$tid" | cksum | cut -d' ' -f1)
    # task が替わったら時計は数え直す
    if [ "$BG_ST_SINCE" -gt 0 ] && [ "$BG_ST_SIG" != "$sig" ]; then
        _st_reset_run
    fi
    if [ "$BG_ST_SINCE" -eq 0 ]; then
        BG_ST_SINCE=$now; BG_ST_SIG=$sig
        BG_ST_STATE=0
        _st_log_state "track:$tid" "track agent=$AGENT_ID task=$tid status=$st — 待機の追跡を始めた(${BUSYGUARD_STALLED_MIN}分で1段目)"
    fi
    elapsed=$((now - BG_ST_SINCE))
    mins=$((elapsed / 60))

    # 1段目: 本人へ inbox
    if [ "$elapsed" -ge "$((BUSYGUARD_STALLED_MIN * 60))" ]; then
        if [ "$BG_ST_SENT" -gt 0 ] && [ "$BG_ST_SENT_SIG" = "$sig" ] \
           && [ "$((now - BG_ST_SENT))" -lt "$((BUSYGUARD_STALLED_FIRST_REPEAT_MIN * 60))" ]; then
            since_sent=$(( (now - BG_ST_SENT) / 60 ))
            _st_log_state "throttled:$tid" "stage1-throttled agent=$AGENT_ID task=$tid stalled_for=${mins}m last_sent=${since_sent}m前 — 同じ task への1段目は${BUSYGUARD_STALLED_FIRST_REPEAT_MIN}分に1回まで"
        elif [ "$BG_ST_ATTEMPT" -eq 0 ] || [ "$((now - BG_ST_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; then
            BG_ST_ATTEMPT=$now
            if _st_send_stage1 "$tid"; then
                BG_ST_SENT=$now; BG_ST_SENT_SIG=$sig
                [ "$BG_ST_RUN_FIRST" -eq 0 ] && BG_ST_RUN_FIRST=$now
                echo "[$(date)] [STALLED-TASK] stage1 agent=$AGENT_ID task=$tid stalled_for=${mins}m — inbox_write.sh で本人へ送った(from=inbox_watcher type=info)" >&2
            else
                echo "[$(date)] [STALLED-TASK] stage1-FAIL agent=$AGENT_ID task=$tid stalled_for=${mins}m — inbox_write.sh が失敗した。${BUSYGUARD_RETRY_SEC}秒後に再試行する" >&2
            fi
        fi
    fi

    # 2段目: 1段目の後さらに待機のままで、かつ1段目の inbox が未読のままなら殿へ ntfy(続く間は repeat_notify_minutes ごと)。
    # 殿の修正(2026-11-02 10:02): 本人が読んだ(read: true)なら ntfy は出さず計時を戻す。長い計測を正当に待つ足軽は、
    # 確かめて待機に戻るので、読んだのに知らせると殿の携帯に誤報が届く。待機が続けば1段目は間引き間隔で繰り返される。
    if [ "$BG_ST_RUN_FIRST" -gt 0 ] \
       && [ "$((now - BG_ST_RUN_FIRST))" -ge "$((BUSYGUARD_STALLED_NTFY_AFTER_MIN * 60))" ]; then
        s1=$(_st_stage1_state "$tid")
        if [ "$s1" = "read" ]; then
            echo "[$(date)] [STALLED-TASK] stage2-skipped agent=$AGENT_ID task=$tid stalled_for=${mins}m reason=stage1_read — 1段目は既読。ntfy は出さず計時を戻す(待機が続けば1段目を${BUSYGUARD_STALLED_FIRST_REPEAT_MIN}分間隔で繰り返す)" >&2
            BG_ST_RUN_FIRST=0; BG_ST_NTFY_SENT=0; BG_ST_NTFY_ATTEMPT=0
        elif { [ "$BG_ST_NTFY_SENT" -eq 0 ] || [ "$((now - BG_ST_NTFY_SENT))" -ge "$((BUSYGUARD_REPEAT_MIN * 60))" ]; } \
             && { [ "$BG_ST_NTFY_ATTEMPT" -eq 0 ] || [ "$((now - BG_ST_NTFY_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
            msg="💤 ${AGENT_ID}が task ${tid} 未完了のまま待機しています(${mins}分。本人へ送った inbox が未読のまま動きません)。裏の処理の状態を確かめてください"
            echo "[$(date)] [STALLED-TASK] stage2 agent=$AGENT_ID task=$tid stalled_for=${mins}m stage1=$s1 — 殿へ ntfy する" >&2
            BG_ST_NTFY_ATTEMPT=$now
            if _bg_notify stalled "$msg"; then BG_ST_NTFY_SENT=$now; fi
        fi
    fi
    return 0
}

# ─── All-idle wake-up (cmd_255) ───
# 進行中の cmd があるのに全員が待機のまま時間を失う(例: 報告漏れで done にされた足軽を誰も拾えず約1時間止まった cmd_253)のを、
# 家老の見張り役だけが2段で起こす。足軽ごとの停滞(cmd_252)は『task を持つ本人』を起こすが、これは『陣全体の沈黙』を起こす。
#   条件(すべて): ①自分(家老)の画面が idle かつ idleフラグあり ②BUSYGUARD_ALLIDLE_AGENTS の他の全員も 画面idle かつ idleフラグあり
#                 ③進行中の cmd が1つ以上 — かつ ①〜③が all_idle_minutes 続く
#   進行中の定義は新しく作らず既存に合わせる: 終端 = scripts/done.sh の TERMINAL_STATUSES/TERMINAL_PREFIXES
#     (= mods/status/hooks/lib.js の CMD_TERMINAL を含む)、進行中 = lib.js の CMD_ACTIVE のうち blocked を除く(pending/in_progress/assigned)。
#     status=blocked / blocked_on_lord / waiting の cmd は進行中に数えない(cmd_256 / 殿裁定『殿の裁定待ちの cmd は進行中に数えない』。
#     blocked は古い名・blocked_on_lord は殿か画面の Claude の手待ち・waiting は他の cmd や CI の待ち。ここだけの判定で、
#     mods/status の数え方・CMD_TERMINAL・done.sh は変えない)。これらしか無いときは reason=all_blocked でログに残す(fail-loud)。
#     どれでもない値は進行中に数えず、ログに unknown_status として残す。
#   1段目: 家老へ scripts/inbox_write.sh(from=inbox_watcher・type=info・task_id=allidle_<cmd>。キーは直接打たない)。
#          同じ進行 cmd の組へは all_idle_repeat_minutes に1回まで。
#   2段目: 1段目が all_idle_ntfy_after_minutes 未読(read: false)のままのときだけ、既存の reporting(scripts/ntfy.sh)で殿へ ntfy。
#          既読なら出さず計時を戻す(cmd_252 の修正①と同じ)。
#   足軽ごとの条件との重なり: 他の agent(軍師・足軽)に assigned/in_progress の task があれば、その agent への1段目(cmd_252)を優先し、
#          家老へは『その agent への1段目の最終送信 + stalled_ntfy_after_minutes』= その agent の2段目の時刻まで送らぬ。
#          ただし全員待機が (all_idle_minutes + stalled_ntfy_after_minutes) 続いたら、足軽側が送れていなくても送る(上限。永久に待たぬ)。
#   評価するのは AGENT_ID=karo の見張り役だけ。新しい常駐プロセス・cron は作らず、busy_guard_tick の1周期に乗るだけ。
#   黙って何もしない分岐を作らぬ: 判定の結果は [ALL-IDLE] でログに残す。見送り・間引きは理由が変わったときだけ(毎tickは出さない)。
#   状態は busy_guard の状態ファイルに同居(ai_* の鍵。家老の分だけ使う)。
# ─── Night quiet (features.night_quiet, lib/night_quiet.sh) ───
# While the night run waits for a quiet camp, the "nothing to do" prompts (all-idle, idle seats) are held. The
# silence notice has its own hours (07-23) and never falls in the window.
# Stalled and frozen seats, confirm screens, unread and delivery failures and seat-to-seat messages are not.
if [ -f "${SCRIPT_DIR}/lib/night_quiet.sh" ]; then
    # shellcheck source=/dev/null
    source "${SCRIPT_DIR}/lib/night_quiet.sh"
fi
BG_NQ_AI=0; BG_NQ_IS=0; BG_NQ_ATTEMPT=0

_nq_active() { declare -F night_quiet_active >/dev/null && night_quiet_active "$SCRIPT_DIR" "$1"; }

# _nq_flush <now> — after the window (or with the flag off) one message with everything that was held. The coordinator
# watcher only. The lines are moved aside under the lock first and kept there until inbox_write.sh took them.
_nq_flush() {
    local now="$1" f body n had_allidle=0 had_seats=0
    [ "$AGENT_ID" = "karo" ] && declare -F night_quiet_file >/dev/null || return 0
    f=$(night_quiet_file "$SCRIPT_DIR")
    [ -s "$f" ] || [ -s "$f.sending" ] || return 0
    if [ "$(night_quiet_flag "$SCRIPT_DIR")" = on ] && night_quiet_in_window "$now" \
       && ! night_quiet_over "$SCRIPT_DIR" "$now"; then return 0; fi
    if [ "$BG_NQ_ATTEMPT" -gt 0 ] && [ "$((now - BG_NQ_ATTEMPT))" -lt "$BUSYGUARD_RETRY_SEC" ]; then return 0; fi
    BG_NQ_ATTEMPT=$now
    ( flock -w 5 9 || exit 1
      if [ -s "$f" ]; then cat "$f" >> "$f.sending" && : > "$f"; fi ) 9> "$f.lock" || return 0
    n=$(wc -l < "$f.sending")
    body="夜の間(${NIGHT_QUIET_FROM}〜${NIGHT_QUIET_TO})は詰め直しの静けさのため黙っていた知らせ ${n} 件:"
    local ts kind text shown=0
    while IFS=$'\t' read -r ts kind text; do
        case "$kind" in allidle) had_allidle=1 ;; idleseats) had_seats=1 ;; esac
        [ "$shown" -lt 12 ] || continue
        shown=$((shown + 1))
        body="${body} [$(date -d "@$ts" +%H:%M 2>/dev/null || echo '?')] ${text:0:300}"
    done < "$f.sending"
    [ "$n" -le "$shown" ] || body="${body} ほか $((n - shown)) 件(logs/night_quiet/ の held の記録を読め)。"
    body=$(printf '%s' "$body" | tr -d '`\\"'"'")
    if ! timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" karo "$body" info inbox_watcher \
        --task_id=nightquiet >/dev/null 2>&1; then
        echo "[$(date)] [NIGHT-QUIET] summary-FAIL n=$n — inbox_write.sh failed; retry in ${BUSYGUARD_RETRY_SEC}s" >&2
        return 0
    fi
    cat "$f.sending" >> "$f.sent" && : > "$f.sending"
    BG_NQ_ATTEMPT=0; BG_NQ_AI=0; BG_NQ_IS=0
    echo "[$(date)] [NIGHT-QUIET] summary sent n=$n" >&2
    # the summary stands for the held prompt: the normal one comes again only after its repeat gap
    if [ "$had_allidle" -eq 1 ]; then
        _ai_read_cmds
        if [ "$AI_CMDS_OK" = 1 ] && [ -n "$AI_CMDS_ACTIVE" ]; then
            BG_AI_SENT=$now; BG_AI_SENT_SIG=$(printf '%s' "$AI_CMDS_ACTIVE" | cksum | cut -d' ' -f1)
        fi
    fi
    if [ "$had_seats" -eq 1 ]; then BG_IS_SENT=$now; fi
    return 0
}

# ─── Night stop, the watcher's side (features.night_stop, lib/night_stop.sh) ───
# The doors (dispatch.sh, inbox_write.sh) stop new work by themselves. The coordinator watcher does the rest: judges
# tonight, keeps why the camp was not quiet, tells karo what was stopped, delivers the held messages and counts the
# nights in the morning. With the flag off and no record on disk none of this does anything.
if [ -f "${SCRIPT_DIR}/lib/night_stop.sh" ]; then
    # shellcheck source=/dev/null
    source "${SCRIPT_DIR}/lib/night_stop.sh"
fi
NS_REASON_EVERY_SEC=${NS_REASON_EVERY_SEC:-600}
NS_NOTICE_CMD=cmd_541
BG_NS_REASON_AT=0; BG_NS_ATTEMPT=0; BG_NS_HELD_LAST=0; BG_NS_HELD_LOGGED=0

_ns_ready() { declare -F ns_hold_state >/dev/null; }
# 0 = the flag is on and new work is stopped right now
_ns_held() { _ns_ready && ns_active "$SCRIPT_DIR" "$1"; }

# keep why the camp is not quiet (read only), every 10 minutes while the run may still start
_ns_reason() {
    local now="$1" hm why
    [ "$((now - BG_NS_REASON_AT))" -ge "$NS_REASON_EVERY_SEC" ] || return 0
    hm=$(_ns_date "$now" %H:%M) || return 0
    [[ ! "$hm" < "$NS_REASON_FROM" && "$hm" < "$NS_REASON_TO" ]] || return 0
    BG_NS_REASON_AT=$now
    why=$(timeout 60 bash "${SCRIPT_DIR}/scripts/wsl_state.sh" --check 2>/dev/null) || return 0
    ns_reason_add "$SCRIPT_DIR" "$now" "$why"
}

_ns_reason_words() { # <reason of wsl_state.sh> — the words for the owner
    case "$1" in
        "a person typed recently") echo "人が打っていた" ;;
        "a pane wrote output recently") echo "画面に出力が続いた" ;;
        "open task") echo "終わっていない作業が残った" ;;
        "unread inbox") echo "未読の便りが残った" ;;
        "cmd not yet taken") echo "手を付けていない指示が残った" ;;
        "load is not low") echo "機械が忙しかった" ;;
        "containers are running") echo "コンテナが動いていた" ;;
        "docker does not answer") echo "Docker が応えなかった" ;;
        "hold file") echo "止めの印の file が在った" ;;
        *unreadable) echo "記録が読めなかった" ;;
        *) echo "記録なし" ;;
    esac
}

_ns_notice_text() { # <notquiet|norun> <n> <reason> — three lines, the format of the notices to the owner
    local kind="$1" n="$2" free
    free=$(df -B1 "${NS_C_DRIVE:-/mnt/c}" 2>/dev/null | awk 'NR==2 { printf "%d", $4 / 1073741824 }')
    if [ "$kind" = notquiet ]; then
        printf '仮想ディスクの詰め直しが、要る夜に %s 回続けて見送りになりました。夜中に陣が静かにならなかったためです(多かった訳: %s)。\n' \
            "$n" "$(_ns_reason_words "$3")"
    else
        printf '詰め直しの道具が %s 晩走っていません。PC が寝ていたか、道具が止まっています。\n' "$n"
    fi
    printf 'お願いすることは今はありません。陣で訳を調べて直します。\n'
    printf '急ぎではありません(C ドライブの空き %sGB)。\n' "${free:-不明}"
}

# what is over: one message to karo, then the held messages, then the morning count and its notice. A send that
# fails stays on disk and is tried again.
_ns_after() {
    local now="$1" base="$2" told body kind n dd reason
    # the claim prints a night only once: its words go straight to disk, and are sent from there
    ns_release_claim "$SCRIPT_DIR" "$now" >> "$base/karo.pending" || true
    told=$(ns_count "$SCRIPT_DIR" "$now")
    [ -z "$told" ] || printf '%s\n' "$told" >> "$base/notice.pending"

    if [ "$BG_NS_ATTEMPT" -eq 0 ] || [ "$((now - BG_NS_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; then
        BG_NS_ATTEMPT=0
        if [ -s "$base/karo.pending" ]; then
            body=$(tr -d '`\\"'"'" < "$base/karo.pending" | tr '\n' ' ')
            if timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" karo "$body" info inbox_watcher \
                --task_id=nightstop >/dev/null 2>&1; then
                : > "$base/karo.pending"
                echo "[$(date)] [NIGHT-STOP] released — karo told" >&2
            else
                BG_NS_ATTEMPT=$now
                echo "[$(date)] [NIGHT-STOP] release-FAIL — inbox_write.sh failed; retry in ${BUSYGUARD_RETRY_SEC}s" >&2
            fi
        fi
    fi

    # held messages go to their own addressee, with their own type, once (the library keeps the marks)
    ns_held_deliver "$SCRIPT_DIR" "$now" timeout 30 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" >/dev/null 2>&1

    [ "$BG_NS_ATTEMPT" -eq 0 ] || return 0
    if [ -s "$base/notice.pending" ]; then
        read -r kind n dd reason < "$base/notice.pending" || true
        body=$(_ns_notice_text "$kind" "$n" "$reason")
        if printf '%s\n' "$body" | timeout 20 bash "${SCRIPT_DIR}/scripts/lord_reports.sh" append \
            "--cmd=$NS_NOTICE_CMD" --kind=result >/dev/null 2>&1; then
            printf '%s\n' "$body" > "$base/notice.phone"
            sed -i 1d "$base/notice.pending"
            echo "[$(date)] [NIGHT-STOP] notice written kind=$kind n=$n night=$dd" >&2
        else
            BG_NS_ATTEMPT=$now
            echo "[$(date)] [NIGHT-STOP] notice-FAIL — lord_reports.sh append failed; retry in ${BUSYGUARD_RETRY_SEC}s" >&2
            return 0
        fi
    fi
    if [ -s "$base/notice.phone" ]; then
        if _bg_notify night_stop "$(cat "$base/notice.phone")"; then
            : > "$base/notice.phone"
        else
            BG_NS_ATTEMPT=$now
        fi
    fi
}

_ns_tick() {
    local now="$1" st base
    [ "$AGENT_ID" = "karo" ] && _ns_ready || return 0
    base=$(_ns_base "$SCRIPT_DIR")
    if [ "$(ns_mode "$SCRIPT_DIR")" != off ]; then
        st=$(ns_hold_state "$SCRIPT_DIR" "$now")   # judges tonight and writes down the release
        if [ "$st" = stop ]; then _ns_reason "$now" || true; fi
    fi
    [ -d "$base" ] || return 0
    _ns_after "$now" "$base"
}

_ai_log_state() {
    local key="$1" sig
    shift
    sig=$(printf '%s' "$key" | cksum | cut -d' ' -f1)
    if [ "${BG_AI_STATE:-0}" != "$sig" ]; then
        BG_AI_STATE=$sig
        echo "[$(date)] [ALL-IDLE] $*" >&2
    fi
    return 0
}

# 全員待機の時計(と、その時計に紐づく送信の記録)を捨てる。1段目の最終送信時刻(間引き用・cmd の組ごと)は残す。
_ai_reset_run() {
    BG_AI_SINCE=0; BG_AI_RUN_FIRST=0
    BG_AI_NTFY_SENT=0; BG_AI_ATTEMPT=0; BG_AI_NTFY_ATTEMPT=0
}

# _ai_peer_screen <agent> — 他の agent の画面の分類を標準出力へ: idle / working / confirm / undetermined / failed / nopane
# ペインは同じ tmux サーバの @agent_id で探す(見つからねば nopane)。分類は自分の画面と同じ _wk_classify(PANE_TARGET を一時的に差し替える)。
# 呼び側がサブシェル($(...))で呼ぶので、PANE_TARGET も WK_* も本体には漏れない。キーは一切送らぬ(読むだけ)。
_ai_peer_screen() {
    local agent="$1" pane=""
    pane=$(timeout 2 tmux list-panes -a -F '#{pane_id} #{@agent_id}' 2>/dev/null | awk -v a="$agent" '$2 == a { print $1; exit }') || pane=""
    if [ -z "$pane" ]; then echo nopane; return 0; fi
    PANE_TARGET="$pane"
    _wk_classify empty
    echo "$WK_CLASS_RESULT"
}

# _ai_check_peers — 他の全員が待機かを AI_PEERS_RESULT(idle / busy / unknown)・AI_PEERS_DETAIL に。
# 安い順(idleフラグ → 画面)に見て、1人でも待機でなければ即 busy(残りは見ない)。画面を取れぬ・ペインが無い者がいて、
# かつ働き中の者がいなければ unknown(呼び側は時計を保持する)。
_ai_check_peers() {
    AI_PEERS_RESULT=idle; AI_PEERS_DETAIL=""
    local a cls unknown=""
    for a in $BUSYGUARD_ALLIDLE_AGENTS; do
        [ "$a" = "$AGENT_ID" ] && continue
        if [ ! -f "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${a}" ]; then
            AI_PEERS_RESULT=busy; AI_PEERS_DETAIL="peer=$a detail=no_idle_flag"
            return 0
        fi
    done
    for a in $BUSYGUARD_ALLIDLE_AGENTS; do
        [ "$a" = "$AGENT_ID" ] && continue
        cls=$(_ai_peer_screen "$a")
        case "$cls" in
            idle) ;;
            failed|nopane) [ -n "$unknown" ] || unknown="peer=$a detail=screen_$cls" ;;
            *) AI_PEERS_RESULT=busy; AI_PEERS_DETAIL="peer=$a detail=screen_$cls"; return 0 ;;
        esac
    done
    if [ -n "$unknown" ]; then AI_PEERS_RESULT=unknown; AI_PEERS_DETAIL="$unknown"; fi
    return 0
}

# _ai_read_cmds — queue/shogun_to_karo.yaml の cmd の status から進行中を数える。
#   AI_CMDS_OK: 1=読めた 0=ファイルが無い 2=読めない  AI_CMDS_ACTIVE: 進行中の id(ファイルの順・空白区切り・blocked は含めない)
#   AI_CMDS_BLOCKED: status=blocked / blocked_on_lord / waiting の id(数えない・ログ用)  AI_CMDS_UNKNOWN: 想定外の status の id:値
# 結果はファイルの mtime-size で覚え、変わらぬ間は読み直さぬ(大きなファイルを毎tick解析せぬ)。
_ai_read_cmds() {
    local f="${SCRIPT_DIR}/queue/shogun_to_karo.yaml" msig out
    if [ ! -f "$f" ]; then
        AI_CMDS_OK=0; AI_CMDS_ACTIVE=""; AI_CMDS_BLOCKED=""; AI_CMDS_UNKNOWN=""; AI_CMDS_SIG=""
        return 0
    fi
    msig=$(stat -c '%Y-%s' "$f" 2>/dev/null || echo "")
    if [ -n "$msig" ] && [ "${AI_CMDS_SIG:-}" = "$msig" ]; then return 0; fi
    out=$("$SCRIPT_DIR/.venv/bin/python3" -c "
import re, sys, yaml
TERM = {'done', 'done_with_caveat', 'superseded', 'cancelled', 'failed'}   # scripts/done.sh TERMINAL_STATUSES
PREF = ('superseded_', 'cancelled_', 'failed_')                            # scripts/done.sh TERMINAL_PREFIXES / lib.js CMD_TERMINAL
ACTIVE = {'pending', 'in_progress', 'assigned'}                            # mods/status/hooks/lib.js CMD_ACTIVE のうち陣が動ける値(cmd_256)
BLOCKED = {'blocked', 'blocked_on_lord', 'waiting'}                        # 殿・画面の Claude の手待ち(blocked は古い名)・他の cmd や CI の待ち。進行中に数えない
try:
    loader = getattr(yaml, 'CSafeLoader', yaml.SafeLoader)
    with open(sys.argv[1], encoding='utf-8') as f:
        d = yaml.load(f, Loader=loader)
    cmds = d['commands']
    if not isinstance(cmds, list):
        raise ValueError('commands is not a list')
    act, blk, unk = [], [], []
    for e in cmds:
        i = re.sub(r'[^A-Za-z0-9_.-]', '', str(e['id']))[:64]
        s = re.sub(r'[^A-Za-z0-9_.-]', '', str(e.get('status', '')))[:64]
        if s in TERM or s.startswith(PREF):
            continue
        if s in ACTIVE:
            act.append(i)
        elif s in BLOCKED:
            blk.append(i)
        else:
            unk.append(i + ':' + (s or 'none'))
    print('OK')
    print(' '.join(act))
    print(' '.join(unk))
    print(' '.join(blk))
except Exception:
    print('ERR')
" "$f" 2>/dev/null) || out="ERR"
    if [ "$(printf '%s\n' "$out" | sed -n '1p')" != "OK" ]; then
        AI_CMDS_OK=2; AI_CMDS_ACTIVE=""; AI_CMDS_BLOCKED=""; AI_CMDS_UNKNOWN=""; AI_CMDS_SIG=""
        return 0
    fi
    AI_CMDS_OK=1
    AI_CMDS_ACTIVE=$(printf '%s\n' "$out" | sed -n '2p')
    AI_CMDS_UNKNOWN=$(printf '%s\n' "$out" | sed -n '3p')
    AI_CMDS_BLOCKED=$(printf '%s\n' "$out" | sed -n '4p')
    AI_CMDS_SIG=$msig
    return 0
}

# _ai_ids_disp <空白区切りの id> — 文面・ログ用。「・」区切り、5件を超えたら『ほかN件』
_ai_ids_disp() {
    local n=0 id out="" extra=0
    for id in $1; do
        n=$((n + 1))
        if [ "$n" -le 5 ]; then out="${out:+${out}・}${id}"; else extra=$((extra + 1)); fi
    done
    [ "$extra" -gt 0 ] && out="${out}・ほか${extra}件"
    printf '%s' "$out"
}

# _ai_send_stage1 <進行 cmd の id(空白区切り)> <待機の分数> — 1段目。0=送れた。キーは打たず inbox_write.sh を通す。
# 文面の初めは殿の一文(cmd_255)。末尾の『既読にしてから手番を終えよ』は cmd_252 と同じ(既読で2段目の ntfy を止めるため)。
_ai_send_stage1() {
    local ids="$1" mins="$2" primary rc=0 disp
    primary=${ids%% *}
    disp=$(_ai_ids_disp "$ids")
    timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" "$AGENT_ID" \
        "${disp} が進行中なのに、全員が ${mins} 分待機している。各足軽の task の status・report・裏の処理の出力を確かめ、報告漏れ・通知漏れがあれば拾って次へ進めよ。裏の処理がまだ動いているなら、何も始めずに手番を終えてよい(やり直さない)。殿の裁定待ちなら、そのまま手番を終えてよい。この通知を既読(read: true)にしてから手番を終えよ。" info inbox_watcher \
        --cmd_id="$primary" --task_id="allidle_${primary}" >/dev/null 2>&1 || rc=$?
    return "$rc"
}

# _ai_stage1_state — 家老の inbox の、最新の全員待機の1段目(from=inbox_watcher・type=info・task_id が allidle_ で始まる)の既読状態:
# unread / read / none。既存の read フラグで判定する。読めない・見つからないときは none。
_ai_stage1_state() {
    INBOX_PATH="$INBOX" "$SCRIPT_DIR/.venv/bin/python3" -c "
import os, yaml
try:
    with open(os.environ['INBOX_PATH'], encoding='utf-8') as f:
        d = yaml.safe_load(f) or {}
    ms = [m for m in (d.get('messages') or [])
          if m.get('from') == 'inbox_watcher' and m.get('type') == 'info' and str(m.get('task_id') or '').startswith('allidle_')]
    print('none' if not ms else ('read' if ms[-1].get('read', False) else 'unread'))
except Exception:
    print('none')
" 2>/dev/null || echo none
}

# _ai_defer_until <上限の時刻(epoch)> — 足軽ごとの条件(cmd_252)を優先するための、家老への1段目を送ってよい最早の時刻を
# AI_DEFER_UNTIL(epoch。上限を超えぬ)・AI_DEFER_AGENT(待つ相手)に。
# 他の agent(BUSYGUARD_ALLIDLE_AGENTS)の task YAML が assigned/in_progress なら、その agent の状態ファイルの stall_sent(同じ task への
# 1段目の最終送信)+ stalled_ntfy_after_minutes = その agent の2段目の時刻。まだ送れていなければ上限まで待つ。
_ai_defer_until() {
    local cap="$1" a tf out st tid sig sf sent sent_sig gate max=0 who=""
    for a in $BUSYGUARD_ALLIDLE_AGENTS; do
        [ "$a" = "$AGENT_ID" ] && continue
        tf="${SCRIPT_DIR}/queue/tasks/${a}.yaml"
        [ -f "$tf" ] || continue
        out=$("$SCRIPT_DIR/.venv/bin/python3" -c "
import sys, yaml
try:
    with open(sys.argv[1], encoding='utf-8') as f:
        d = yaml.safe_load(f) or {}
    t = d.get('task') or {}
    print(str(t.get('status') or '').strip())
    print(str(t.get('task_id') or '').strip())
except Exception:
    print('__ERR__')
" "$tf" 2>/dev/null) || out="__ERR__"
        st=$(printf '%s\n' "$out" | sed -n '1p' | tr -cd 'A-Za-z0-9_-' | cut -c1-32)
        _st_active_status "$st" || continue
        tid=$(printf '%s\n' "$out" | sed -n '2p' | tr -cd 'A-Za-z0-9_.-' | cut -c1-64)
        [ -n "$tid" ] || tid="不明"
        sig=$(printf '%s' "$tid" | cksum | cut -d' ' -f1)
        sf="${BUSYGUARD_STATE_DIR}/${a}.state"
        sent=0; sent_sig=0
        if [ -f "$sf" ]; then
            sent=$(grep -m1 '^stall_sent=' "$sf" 2>/dev/null | cut -d= -f2) || sent=0
            sent_sig=$(grep -m1 '^stall_sent_sig=' "$sf" 2>/dev/null | cut -d= -f2) || sent_sig=0
            case "$sent" in ''|*[!0-9]*) sent=0 ;; esac
            case "$sent_sig" in ''|*[!0-9]*) sent_sig=0 ;; esac
        fi
        if [ "$sent" -gt 0 ] && [ "$sent_sig" = "$sig" ]; then
            gate=$((sent + BUSYGUARD_STALLED_NTFY_AFTER_MIN * 60))
        else
            gate=$cap   # その agent への1段目がまだ。上限まで待つ
        fi
        if [ "$gate" -gt "$max" ]; then max=$gate; who=$a; fi
    done
    [ "$max" -gt "$cap" ] && max=$cap
    AI_DEFER_UNTIL=$max; AI_DEFER_AGENT=$who
    return 0
}

# ─── 無音の知らせ (cmd_410 P1) ───
# 陣が待ち(waiting / blocked_on_lord 等)に入ったまま殿へ何も上がらぬ時、殿へ ntfy を 1 通。_ai_tick の not_karo の return の直後(全員待機の関門の前)から呼ぶ。
# 条件(すべて): 旗 features.silence_notify_enabled が on / JST の FROM 時以上 TO 時未満 / 非終端の cmd が 1 つ以上 /
#   queue/lord_reports.yaml の最後の created_at から N 時間(既定 3)以上 / 同じ最後の lord_report には M 時間(既定 6)に 1 度まで。
# lord_reports には書かぬ(読むだけ)。state は busy_guard の状態ファイル(ai_sil_sent / ai_sil_lr)。旗 off の時は何も読まず何も書かず即 return。
# 呼ばれる道は _ai_tick の既存の分岐だけ(新しい呼びの道は作らぬ)。

# _silence_flag_on — 0=旗が on。settings.yaml の features: 節の silence_notify_enabled が on / true の時だけ(無い・読めぬ・誤記は off)
_silence_flag_on() {
    local f="${SCRIPT_DIR}/config/settings.yaml"
    [ -f "$f" ] || return 1
    awk '
        /^features:/ { inf = 1; next }
        inf && /^[^ #\t]/ { inf = 0 }
        inf && /^[ \t]+silence_notify_enabled:[ \t]*(on|true)[ \t]*(#.*)?$/ { found = 1 }
        END { exit(found ? 0 : 1) }
    ' "$f" 2>/dev/null
}

# _silence_last_lr — 台帳の最後の created_at(最大)の epoch を SIL_LR_EPOCH に。読めた=0 / 台帳が無い・空・読めぬ=1(その時は知らせぬ)
# 台帳の mtime-size で覚え、変わらぬ間は読み直さぬ。epoch の取り方は scripts/lord_reports.sh の epoch() と同じ(時差なしはローカル時刻)。
_silence_last_lr() {
    local f="${SILENCE_NOTIFY_LORD_REPORTS_FILE:-${SCRIPT_DIR}/queue/lord_reports.yaml}" msig out
    SIL_LR_EPOCH=0
    [ -f "$f" ] || return 1
    msig=$(stat -c '%Y-%s' "$f" 2>/dev/null || echo "")
    if [ -n "$msig" ] && [ "${SIL_LR_SIG:-}" = "$msig" ]; then
        SIL_LR_EPOCH=${SIL_LR_CACHE:-0}
        [ "$SIL_LR_EPOCH" -gt 0 ] && return 0 || return 1
    fi
    out=$("$SCRIPT_DIR/.venv/bin/python3" -c "
import sys, yaml, datetime
try:
    with open(sys.argv[1], encoding='utf-8') as f:
        d = yaml.safe_load(f) or {}
    best = 0
    for r in (d.get('reports') or []):
        c = r.get('created_at')
        try:
            dt = c if isinstance(c, datetime.datetime) else datetime.datetime.fromisoformat(str(c))
            if dt.tzinfo is None:
                dt = dt.astimezone()
            best = max(best, int(dt.timestamp()))
        except Exception:
            pass
    print(best)
except Exception:
    print(0)
" "$f" 2>/dev/null) || out=0
    case "$out" in ''|*[!0-9]*) out=0 ;; esac
    SIL_LR_SIG=$msig; SIL_LR_CACHE=$out; SIL_LR_EPOCH=$out
    [ "$out" -gt 0 ]
}

# _silence_waiting_lines — 非終端の cmd を『<id>\t<status>\t<待ちの text の頭 60 字>』で 1 行ずつ(読めぬ時は何も出さず 1)
# text は waiting_on、無ければ blocked_on(どちらも文字列・リスト・辞書を字にして空白をつぶす)。終端の定義は _ai_read_cmds と同じ。
_silence_waiting_lines() {
    "$SCRIPT_DIR/.venv/bin/python3" -c "
import re, sys, yaml
TERM = {'done', 'done_with_caveat', 'superseded', 'cancelled', 'failed'}
PREF = ('superseded_', 'cancelled_', 'failed_')
def clean(v, n):
    t = re.sub(r'[\x00-\x1f\x7f]+', ' ', str(v)).strip()
    t = re.sub(r'\s+', ' ', t)
    return t[:n]
try:
    loader = getattr(yaml, 'CSafeLoader', yaml.SafeLoader)
    with open(sys.argv[1], encoding='utf-8') as f:
        d = yaml.load(f, Loader=loader)
    out = []
    for e in d['commands']:
        i = re.sub(r'[^A-Za-z0-9_.-]', '', str(e['id']))[:64]
        s = re.sub(r'[^A-Za-z0-9_.-]', '', str(e.get('status', '')))[:64]
        if s in TERM or s.startswith(PREF):
            continue
        w = e.get('waiting_on')
        if w in (None, '', [], {}):
            w = e.get('blocked_on')
        out.append(i + '\t' + (s or 'none') + '\t' + (clean(w, 60) if w not in (None, '', [], {}) else ''))
    print('\n'.join(out))
except Exception:
    sys.exit(1)
" "${SCRIPT_DIR}/queue/shogun_to_karo.yaml" 2>/dev/null
}

# _ai_silence_notify <いま(epoch秒)> — 戻り値は常に 0。送ったら ai_sil_sent / ai_sil_lr を記録する(状態の保存は busy_guard_tick の _bg_save)
_ai_silence_notify() {
    local now="$1" hour last_lr silent_sec hours lines n=0 extra=0 id st tx part="" msg
    _silence_flag_on || return 0
    # JST の時刻(env の時間帯。FROM 以上 TO 未満)
    hour=$(TZ=Asia/Tokyo date -d "@${now}" +%H 2>/dev/null) || return 0
    hour=$((10#${hour:-0}))
    if [ "$hour" -lt "$SILENCE_NOTIFY_FROM_HOUR" ] || [ "$hour" -ge "$SILENCE_NOTIFY_TO_HOUR" ]; then return 0; fi
    _silence_last_lr || return 0
    last_lr=$SIL_LR_EPOCH
    # cmd_449 直し1(A1): 無音は『見張り役が動いておった時間』で数える。止まりをまたいだ時は数え始めを起き直しの刻へ寄せる
    _resume_probe "$now"
    silent_sec=$((now - $(_resume_floor "$last_lr")))
    if [ "$silent_sec" -lt "$((SILENCE_NOTIFY_AFTER_HOURS * 3600))" ]; then return 0; fi
    # 同じ最後の lord_report には M 時間に 1 度まで。失敗の再試行は BUSYGUARD_RETRY_SEC 間隔
    if [ "${BG_AI_SIL_SENT:-0}" -gt 0 ] && [ "${BG_AI_SIL_LR:-0}" = "$last_lr" ] \
       && [ "$((now - BG_AI_SIL_SENT))" -lt "$((SILENCE_NOTIFY_REPEAT_HOURS * 3600))" ]; then
        return 0
    fi
    if [ "${BG_AI_SIL_ATTEMPT:-0}" -gt 0 ] && [ "$((now - BG_AI_SIL_ATTEMPT))" -lt "$BUSYGUARD_RETRY_SEC" ]; then return 0; fi
    lines=$(_silence_waiting_lines) || return 0
    [ -n "$lines" ] || return 0   # 非終端の cmd が無い
    while IFS=$'\t' read -r id st tx; do
        [ -n "$id" ] || continue
        n=$((n + 1))
        if [ "$n" -le 3 ]; then
            part="${part:+${part}、}${id}(${st}${tx:+: ${tx}})"
        else
            extra=$((extra + 1))
        fi
    done <<< "$lines"
    [ "$extra" -gt 0 ] && part="${part}、ほか${extra}件"
    hours=$((silent_sec / 3600))
    msg="🔇 ${hours} 時間、殿への報告が出ていません。待っている物: ${part}"
    BG_AI_SIL_ATTEMPT=$now
    echo "[$(date)] [SILENCE] agent=$AGENT_ID silent=${hours}h cmds=${n} — 殿へ ntfy する(lord_reports へは書かぬ)" >&2
    if _bg_notify silence "$msg"; then
        BG_AI_SIL_SENT=$now; BG_AI_SIL_LR=$last_lr
    fi
    return 0
}

# _ai_tick <画面の分類> <いま(epoch秒)> — busy_guard_tick から1サイクルに1回(家老の見張り役だけが評価する)
_ai_tick() {
    local cls="$1" now="$2"
    local ids disp sig elapsed mins since_sent cap s1 msg
    if [ "$AGENT_ID" != "karo" ]; then
        if [ "${_AI_NOTKARO_LOGGED:-0}" != 1 ]; then
            _AI_NOTKARO_LOGGED=1
            echo "[$(date)] [ALL-IDLE] skip agent=$AGENT_ID reason=not_karo_watcher — 全員待機の起こしは家老の見張り役だけが評価する" >&2
        fi
        return 0
    fi

    # cmd_410 P1: 待ちに入ったまま殿へ何も上がらぬ無音の知らせ(旗 off なら即 return)。
    # 全員待機の関門(家老の画面・idle フラグ・peer・cmds の読み)の前に置く: 誰かが working・busy・unknown でも無音なら知らせる。
    _ai_silence_notify "$now" || true

    # ①自分(家老)が待機か。画面を取れなかったときは時計を始めも止めもしない(保持)
    case "$cls" in
        idle) ;;
        failed)
            _ai_log_state "self_screen_failed" "skip agent=$AGENT_ID reason=self_screen_failed — 自分の画面を取れず待機か判じられぬ。時計は保持する"
            return 0 ;;
        *)
            _ai_reset_run
            _ai_log_state "self_not_idle:$cls" "skip agent=$AGENT_ID reason=self_not_idle screen=$cls — 家老が待機でない。全員待機の時計は捨てた"
            return 0 ;;
    esac
    if [ ! -f "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}" ]; then
        _ai_reset_run
        _ai_log_state "self_no_idle_flag" "skip agent=$AGENT_ID reason=self_no_idle_flag — 家老の画面はidleだがidleフラグが無い。全員待機の時計は捨てた"
        return 0
    fi

    # ②他の全員が待機か
    _ai_check_peers
    case "$AI_PEERS_RESULT" in
        busy)
            _ai_reset_run
            _ai_log_state "peer_not_idle:$AI_PEERS_DETAIL" "skip agent=$AGENT_ID reason=peer_not_idle $AI_PEERS_DETAIL — 全員は待機でない。全員待機の時計は捨てた"
            return 0 ;;
        unknown)
            _ai_log_state "peer_unknown:$AI_PEERS_DETAIL" "skip agent=$AGENT_ID reason=peer_unknown $AI_PEERS_DETAIL — 待機か判じられぬ者がいる(画面を取れぬ/ペインが無い)。時計は保持する(進行中でも発火しない)"
            return 0 ;;
    esac

    # ③進行中の cmd
    _ai_read_cmds
    case "$AI_CMDS_OK" in
        0)
            _ai_log_state "cmds_missing" "skip agent=$AGENT_ID reason=cmds_missing — queue/shogun_to_karo.yaml が無い。進行中か判じられぬ。時計は保持する"
            return 0 ;;
        2)
            _ai_log_state "cmds_unreadable" "skip agent=$AGENT_ID reason=cmds_unreadable — queue/shogun_to_karo.yaml を読めぬ(YAMLの誤り)。進行中とはみなさず、時計は保持する"
            return 0 ;;
    esac
    ids="$AI_CMDS_ACTIVE"
    if [ -z "$ids" ] && [ -n "${AI_CMDS_BLOCKED:-}" ]; then
        _ai_reset_run
        _ai_log_state "all_blocked:${AI_CMDS_BLOCKED}:${AI_CMDS_UNKNOWN}" "skip agent=$AGENT_ID reason=all_blocked blocked=$(_ai_ids_disp "$AI_CMDS_BLOCKED")${AI_CMDS_UNKNOWN:+ unknown_status=$AI_CMDS_UNKNOWN} — 進行中の cmd が無く blocked / blocked_on_lord / waiting(殿や他の手待ち)だけ。これらは進行中に数えない。全員待機の時計は捨てた"
        return 0
    fi
    if [ -z "$ids" ]; then
        _ai_reset_run
        _ai_log_state "no_active_cmd:${AI_CMDS_UNKNOWN}" "skip agent=$AGENT_ID reason=no_active_cmd${AI_CMDS_UNKNOWN:+ unknown_status=$AI_CMDS_UNKNOWN} — 進行中の cmd が無い。全員待機の時計は捨てた"
        return 0
    fi
    disp=$(_ai_ids_disp "$ids")
    sig=$(printf '%s' "$ids" | cksum | cut -d' ' -f1)

    if [ "$BG_AI_SINCE" -eq 0 ]; then
        BG_AI_SINCE=$now
        BG_AI_STATE=0
        _ai_log_state "track:$ids" "track agent=$AGENT_ID cmds=$disp${AI_CMDS_UNKNOWN:+ unknown_status=$AI_CMDS_UNKNOWN} — 全員待機の追跡を始めた(${BUSYGUARD_ALLIDLE_MIN}分で家老へ1段目)"
    fi
    elapsed=$((now - BG_AI_SINCE))
    mins=$((elapsed / 60))

    # 1段目: 家老へ inbox
    if [ "$elapsed" -ge "$((BUSYGUARD_ALLIDLE_MIN * 60))" ]; then
        if [ "$BG_AI_SENT" -gt 0 ] && [ "$BG_AI_SENT_SIG" = "$sig" ] \
           && [ "$((now - BG_AI_SENT))" -lt "$((BUSYGUARD_ALLIDLE_REPEAT_MIN * 60))" ]; then
            since_sent=$(( (now - BG_AI_SENT) / 60 ))
            _ai_log_state "throttled:$ids" "stage1-throttled agent=$AGENT_ID cmds=$disp idle_for=${mins}m last_sent=${since_sent}m前 — 同じ cmd への1段目は${BUSYGUARD_ALLIDLE_REPEAT_MIN}分に1回まで"
        else
            if _nq_active "$now"; then
                # one line for one stretch and set of commands
                if [ "$BG_NQ_AI" != "$BG_AI_SINCE:$sig" ] \
                   && night_quiet_hold "$SCRIPT_DIR" "$now" allidle "全員待機(${mins} 分)。開いた cmd: ${disp}。止まっている所が無いか確かめよ。"; then
                    BG_NQ_AI="$BG_AI_SINCE:$sig"
                    echo "[$(date)] [NIGHT-QUIET] held all-idle cmds=$disp idle_for=${mins}m" >&2
                fi
                return 0
            fi
            cap=$((BG_AI_SINCE + (BUSYGUARD_ALLIDLE_MIN + BUSYGUARD_STALLED_NTFY_AFTER_MIN) * 60))
            _ai_defer_until "$cap"
            if [ "$now" -lt "$AI_DEFER_UNTIL" ]; then
                _ai_log_state "deferred:$AI_DEFER_AGENT" "deferred agent=$AGENT_ID cmds=$disp idle_for=${mins}m wait_for_agent=$AI_DEFER_AGENT until=$(( (AI_DEFER_UNTIL - BG_AI_SINCE) / 60 ))m — 足軽ごとの停滞(cmd_252)の1段目を優先し、その2段目の時刻まで家老へは送らぬ(上限は全員待機$(( (cap - BG_AI_SINCE) / 60 ))分)"
            elif [ "$BG_AI_ATTEMPT" -eq 0 ] || [ "$((now - BG_AI_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; then
                BG_AI_ATTEMPT=$now
                if _ai_send_stage1 "$ids" "$mins"; then
                    BG_AI_SENT=$now; BG_AI_SENT_SIG=$sig
                    [ "$BG_AI_RUN_FIRST" -eq 0 ] && BG_AI_RUN_FIRST=$now
                    echo "[$(date)] [ALL-IDLE] stage1 agent=$AGENT_ID cmds=$disp idle_for=${mins}m — inbox_write.sh で家老へ送った(from=inbox_watcher type=info)" >&2
                else
                    echo "[$(date)] [ALL-IDLE] stage1-FAIL agent=$AGENT_ID cmds=$disp idle_for=${mins}m — inbox_write.sh が失敗した。${BUSYGUARD_RETRY_SEC}秒後に再試行する" >&2
                fi
            fi
        fi
    fi

    # 2段目: 1段目の後さらに待機のままで、かつ1段目の inbox が未読のままなら殿へ ntfy(続く間は repeat_notify_minutes ごと)。
    if _nq_active "$now"; then return 0; fi
    # 既読(read: true)なら出さず計時を戻す(cmd_252 の修正①と同じ。確かめて待機に戻った家老に知らせると誤報になる)。
    if [ "$BG_AI_RUN_FIRST" -gt 0 ] \
       && [ "$((now - BG_AI_RUN_FIRST))" -ge "$((BUSYGUARD_ALLIDLE_NTFY_AFTER_MIN * 60))" ]; then
        s1=$(_ai_stage1_state)
        if [ "$s1" = "read" ]; then
            echo "[$(date)] [ALL-IDLE] stage2-skipped agent=$AGENT_ID cmds=$disp idle_for=${mins}m reason=stage1_read — 1段目は既読。ntfy は出さず計時を戻す(全員待機が続けば1段目を${BUSYGUARD_ALLIDLE_REPEAT_MIN}分間隔で繰り返す)" >&2
            BG_AI_RUN_FIRST=0; BG_AI_NTFY_SENT=0; BG_AI_NTFY_ATTEMPT=0
        elif { [ "$BG_AI_NTFY_SENT" -eq 0 ] || [ "$((now - BG_AI_NTFY_SENT))" -ge "$((BUSYGUARD_REPEAT_MIN * 60))" ]; } \
             && { [ "$BG_AI_NTFY_ATTEMPT" -eq 0 ] || [ "$((now - BG_AI_NTFY_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
            msg="💤 ${disp} が進行中なのに、全員が${mins}分待機しています(家老へ送った inbox が未読のまま動きません)。止まっている所を確かめてください"
            echo "[$(date)] [ALL-IDLE] stage2 agent=$AGENT_ID cmds=$disp idle_for=${mins}m stage1=$s1 — 殿へ ntfy する" >&2
            BG_AI_NTFY_ATTEMPT=$now
            if _bg_notify allidle "$msg"; then BG_AI_NTFY_SENT=$now; fi
        fi
    fi
    return 0
}

# ─── Idle-seats notice ───
# The all-idle wake-up needs every seat to be idle. This one looks at the worker seats only: when at least
# BUSYGUARD_IDLESEATS_COUNT of them have had no task for BUSYGUARD_IDLESEATS_MIN minutes while a command is
# open, the coordinator (karo) gets one inbox message. Evaluated by the karo watcher only, inside
# busy_guard_tick. No new process, no keys, no ntfy, nothing to any other inbox.
# A seat is "without a task" when queue/tasks/<seat>.yaml says a status other than assigned / in_progress.
# A file that cannot be read or has no status is neither (undecidable); so is an unreadable command ledger.
# The coordinator silences the notice with scripts/idle_seats_ack.sh (reason and time; three hours at most;
# void as soon as the set of open commands changes). State: is_* keys of the busy_guard state file.

# _is_flag — off / observe / on on stdout (features.idle_seats_notify; anything else is off)
_is_flag() {
    local f="${SCRIPT_DIR}/config/settings.yaml" v=""
    if [ -f "$f" ]; then
        v=$(awk '
            /^features:/ { inf = 1; next }
            inf && /^[^ #\t]/ { inf = 0 }
            inf && /^[ \t]+idle_seats_notify:/ {
                sub(/^[ \t]+idle_seats_notify:[ \t]*/, ""); sub(/[ \t]*#.*$/, ""); sub(/[ \t\r]+$/, "")
                gsub(/["\047]/, ""); print; exit
            }
        ' "$f" 2>/dev/null) || v=""
    fi
    case "$v" in on|observe) echo "$v" ;; *) echo off ;; esac
}

_is_state_zero() {
    BG_IS_SINCE=0; BG_IS_SENT=0; BG_IS_ATTEMPT=0
    BG_IS_UNK_SINCE=0; BG_IS_UNK_SENT=0; BG_IS_UNK_ATTEMPT=0
    BG_IS_ACK_TS=0; BG_IS_ACK_SIG=0; BG_IS_ACK_LOG=0; BG_IS_STATE=0
    BG_WT_AT=0; BG_WT_SENT=()
}

# _is_reset_run — the watcher was away: every clock starts again (the acknowledgement stays)
_is_reset_run() {
    BG_IS_SINCE=0; BG_IS_SENT=0; BG_IS_ATTEMPT=0
    BG_IS_UNK_SINCE=0; BG_IS_UNK_SENT=0; BG_IS_UNK_ATTEMPT=0
}

# _is_log_state <key> <text...> — log only when the key changes
_is_log_state() {
    local key="$1" sig
    shift
    sig=$(printf '%s' "$key" | cksum | cut -d' ' -f1)
    if [ "${BG_IS_STATE:-0}" != "$sig" ]; then
        BG_IS_STATE=$sig
        echo "[$(date)] [IDLE-SEATS] $*" >&2
    fi
    return 0
}

# _is_read_seats — IS_IDLE (seats without a task) and IS_UNKNOWN (seat:reason), space separated.
# The task files are parsed again only when one of them changes (mtime, size).
_is_read_seats() {
    local a msig="" out
    local -a files=()
    for a in $BUSYGUARD_IDLESEATS_AGENTS; do files+=("${SCRIPT_DIR}/queue/tasks/${a}.yaml"); done
    msig=$(stat -c '%n %.9Y %s' "${files[@]}" 2>/dev/null) || msig=""
    if [ -n "$msig" ] && [ "${IS_SEATS_SIG:-}" = "$msig" ]; then return 0; fi
    out=$("$SCRIPT_DIR/.venv/bin/python3" -c "
import os, sys, yaml
loader = getattr(yaml, 'CSafeLoader', yaml.SafeLoader)
idle, unknown = [], []
for p in sys.argv[1:]:
    seat = os.path.basename(p)[:-len('.yaml')]
    try:
        with open(p, encoding='utf-8') as f:
            d = yaml.load(f, Loader=loader)
        t = d.get('task')
        s = str(t.get('status') or '').strip()
        if not s:
            unknown.append(seat + ':no_status')
        elif s not in ('assigned', 'in_progress'):
            idle.append(seat)
    except FileNotFoundError:
        unknown.append(seat + ':no_file')
    except Exception:
        unknown.append(seat + ':unreadable')
print('OK')
print(' '.join(idle))
print(' '.join(unknown))
" "${files[@]}" 2>/dev/null) || out="ERR"
    if [ "$(printf '%s\n' "$out" | sed -n '1p')" != "OK" ]; then
        IS_IDLE=""; IS_UNKNOWN="all:reader_failed"; IS_SEATS_SIG=""
        return 0
    fi
    IS_IDLE=$(printf '%s\n' "$out" | sed -n '2p')
    IS_UNKNOWN=$(printf '%s\n' "$out" | sed -n '3p')
    IS_SEATS_SIG=$msig
    return 0
}

# _is_read_ack <now> — the last line of the acknowledgement file: IS_ACK_TS / IS_ACK_UNTIL (0 = none).
# A damaged line is no reason to stay quiet. It is logged once per line, with a mark of its own: sharing the
# mark of _is_log_state would log both lines again every cycle.
_is_read_ack() {
    local now="$1" f="${BUSYGUARD_STATE_DIR}/idle_seats_ack.tsv" line ts until_ rest sig
    IS_ACK_TS=0; IS_ACK_UNTIL=0
    [ -f "$f" ] || return 0
    line=$(tail -n 1 "$f" 2>/dev/null) || return 0
    IFS=$'\t' read -r ts until_ rest <<< "$line" || true
    if ! [[ "${ts:-}" =~ ^[0-9]{1,12}$ && "${until_:-}" =~ ^[0-9]{1,12}$ && -n "${rest:-}" ]]; then
        sig=$(printf '%s' "$line" | cksum | cut -d' ' -f1)
        if [ "${BG_IS_ACK_LOG:-0}" != "$sig" ]; then
            BG_IS_ACK_LOG=$sig
            echo "[$(date)] [IDLE-SEATS] ack-ignored agent=$AGENT_ID reason=damaged_line — the last line of idle_seats_ack.tsv cannot be read; it silences nothing" >&2
        fi
        return 0
    fi
    ts=$((10#$ts)); until_=$((10#$until_))
    [ "$ts" -le "$((now + 60))" ] || return 0
    [ "$until_" -le "$((ts + IDLESEATS_ACK_MAX_SEC))" ] || until_=$((ts + IDLESEATS_ACK_MAX_SEC))
    IS_ACK_TS=$ts; IS_ACK_UNTIL=$until_
    return 0
}

# _is_read_inbox — IS_UNREAD_ALLIDLE / IS_UNREAD_SEATS: 1 = the newest all-idle / idle-seats message in the
# coordinator's inbox is still unread. Parsed again only when the inbox changes (mtime, size).
_is_read_inbox() {
    local msig out
    msig=$(stat -c '%.9Y %s' "$INBOX" 2>/dev/null) || msig=""
    if [ -n "$msig" ] && [ "${IS_INBOX_SIG:-}" = "$msig" ]; then return 0; fi
    out=$(INBOX_PATH="$INBOX" "$SCRIPT_DIR/.venv/bin/python3" -c "
import os, yaml
loader = getattr(yaml, 'CSafeLoader', yaml.SafeLoader)
with open(os.environ['INBOX_PATH'], encoding='utf-8') as f:
    d = yaml.load(f, Loader=loader) or {}
last = {}
for m in (d.get('messages') or []):
    if m.get('from') == 'inbox_watcher' and m.get('type') == 'info':
        last[str(m.get('task_id') or '').split('_')[0]] = 0 if m.get('read', False) else 1
print(last.get('allidle', 0), last.get('idleseats', 0))
" 2>/dev/null) || out=""
    IS_INBOX_SIG=$msig
    if ! read -r IS_UNREAD_ALLIDLE IS_UNREAD_SEATS <<< "$out" || [ -z "${IS_UNREAD_SEATS:-}" ]; then
        IS_UNREAD_ALLIDLE=0; IS_UNREAD_SEATS=0; IS_INBOX_SIG=""   # unreadable: nothing is known to be unread
    fi
    return 0
}

# _is_review_line <now> — one line about the reviewer: what the screen says, and how many finished-task
# messages of the last three hours have no review report yet (an estimate, read from inbox and reports).
_is_review_line() {
    local now="$1" cls word n
    cls=$(_ai_peer_screen gunshi 2>/dev/null) || cls=failed
    case "$cls" in
        idle) word="空いている" ;;
        working|confirm) word="働き中" ;;
        *) word="判じられない" ;;
    esac
    n=$("$SCRIPT_DIR/.venv/bin/python3" -c "
import datetime, glob, os, re, sys, yaml
root, now = sys.argv[1], int(sys.argv[2])
try:
    with open(os.path.join(root, 'queue/inbox/gunshi.yaml'), encoding='utf-8') as f:
        d = yaml.safe_load(f) or {}
    want = {}
    for m in (d.get('messages') or []):
        tid = str(m.get('task_id') or '')
        if m.get('type') != 'report_received' or not str(m.get('from') or '').startswith('ashigaru') or not tid:
            continue
        ts = m.get('timestamp')
        ts = ts if isinstance(ts, datetime.datetime) else datetime.datetime.fromisoformat(str(ts))
        ts = (ts if ts.tzinfo else ts.astimezone()).timestamp()
        if now - 10800 <= ts <= now + 60:
            want[tid] = ts
    if want:
        oldest = min(want.values())
        for p in glob.glob(os.path.join(root, 'queue/reports/gunshi_report*.yaml')):
            if os.path.getmtime(p) < oldest:
                continue
            with open(p, encoding='utf-8', errors='replace') as f:
                for value in re.findall(r'^[ \t]*ashigaru_task_id:(.*(?:\n[ \t]*-[ \t].*)*)', f.read(), re.M):
                    for got in re.findall(r'[A-Za-z0-9_.-]+', value):
                        want.pop(got, None)
    print(len(want))
except Exception:
    print('?')
" "$SCRIPT_DIR" "$now" 2>/dev/null) || n="?"
    case "$n" in ''|*[!0-9]*) n="不明" ;; *) n="${n} 件" ;; esac
    printf '軍師: %s。点検待ち: %s(見当)。' "$word" "$n"
}

# _is_send <task_id の後ろ> <本文> — 0 = written to the coordinator's inbox
_is_send() {
    local rc=0
    timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" "$AGENT_ID" "$2" info inbox_watcher \
        --cmd_id="$1" --task_id="idleseats_$1" >/dev/null 2>&1 || rc=$?
    return "$rc"
}

# _is_unknown_notice <now> <mode> <what cannot be decided, empty = nothing>
_is_unknown_notice() {
    local now="$1" mode="$2" what="$3" mins primary
    if [ -z "$what" ]; then
        BG_IS_UNK_SINCE=0; BG_IS_UNK_SENT=0; BG_IS_UNK_ATTEMPT=0
        return 0
    fi
    if [ "$BG_IS_UNK_SINCE" -eq 0 ]; then
        BG_IS_UNK_SINCE=$now
        echo "[$(date)] [IDLE-SEATS] undecidable agent=$AGENT_ID what=$what — neither counted as idle nor as busy" >&2
    fi
    [ "$((now - BG_IS_UNK_SINCE))" -ge "$((BUSYGUARD_IDLESEATS_UNKNOWN_MIN * 60))" ] || return 0
    [ "$BG_IS_UNK_SENT" -eq 0 ] || return 0   # one notice for one stretch
    [ "$BG_IS_UNK_ATTEMPT" -eq 0 ] || [ "$((now - BG_IS_UNK_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ] || return 0
    mins=$(( (now - BG_IS_UNK_SINCE) / 60 ))
    if [ "$mode" = "observe" ]; then
        echo "[$(date)] [IDLE-SEATS] observe agent=$AGENT_ID undecidable_for=${mins}m what=$what — flag is observe: log only" >&2
        BG_IS_UNK_SENT=$now
        return 0
    fi
    BG_IS_UNK_ATTEMPT=$now
    primary=${AI_CMDS_ACTIVE%% *}
    if _is_send "${primary:-unknown}" "足軽の空きを判じられない状態が ${mins} 分続いている(${what})。task の file と queue/shogun_to_karo.yaml を確かめよ。この通知を既読(read: true)にしてから手番を終えよ。"; then
        BG_IS_UNK_SENT=$now
        echo "[$(date)] [IDLE-SEATS] notify(undecidable) agent=$AGENT_ID for=${mins}m what=$what" >&2
    else
        echo "[$(date)] [IDLE-SEATS] notify-FAIL agent=$AGENT_ID — inbox_write.sh failed; retry in ${BUSYGUARD_RETRY_SEC}s" >&2
    fi
    return 0
}

# ── Waiting commands (cmd_550) ──
# scripts/wait_check.py reads the ledger and prints one wait per line, six tab separated fields:
# kind (BAD / DONE / WAIT / ERR), number, why, part, for, note. The watcher only reads and shows them.
# A tool that is missing, fails or does not end in time changes nothing else: the notice gets one line saying so.

# _is_waits_run — WT_ROWS = what the tool printed, WT_ERR = why it could not be read (empty = read)
_is_waits_run() {
    local tool="${SCRIPT_DIR}/scripts/wait_check.py" rc=0
    WT_ROWS=""; WT_ERR=""
    if [ ! -f "$tool" ]; then WT_ERR="道具が無い"; return 0; fi
    WT_ROWS=$(timeout "$BUSYGUARD_WAITS_TIMEOUT_SEC" "$SCRIPT_DIR/.venv/bin/python3" "$tool" 2>/dev/null) || rc=$?
    case "$rc" in
        0) ;;
        124) WT_ERR="${BUSYGUARD_WAITS_TIMEOUT_SEC} 秒で終わらない" ;;
        *) WT_ERR="終わりの値 ${rc}" ;;
    esac
    [ -z "$WT_ERR" ] || WT_ROWS=""
    return 0
}

# _is_waits_format <rows> <active cmd ids> [bare] — the rows as notice lines, each with a newline in front:
# every BAD, every DONE, at most five WAIT and the number of the rest. With active ids, one more line names the
# open commands that no seat holds a task for and that have no wait written. bare = the rows only, no header.
_is_waits_format() {
    printf '%s\n' "$1" | "$SCRIPT_DIR/.venv/bin/python3" -c "
import glob, os, sys, yaml
root, active, bare = sys.argv[1], sys.argv[2].split(), sys.argv[3] == 'bare'
rows = {'BAD': [], 'DONE': [], 'WAIT': []}
waiting, odd = set(), 0
for line in sys.stdin.read().split('\\n'):
    if not line.strip():
        continue
    f = line.split('\\t')
    if f[0] not in rows or len(f) < 5:
        odd += 1
        continue
    rows[f[0]].append(f + [''] * (6 - len(f)))
    waiting.add(f[1])

def cut(s):
    s = ' '.join(s.split())
    return s if len(s) <= 80 else s[:80] + '…'

def show(f):
    kind, num, why, part, on, note = f[:6]
    text = '%s %s(why=%s・part=%s・for=%s)' % (kind, cut(num), cut(why), cut(part), cut(on))
    return text + (' ' + cut(note) if note.strip() else '')

out = [show(f) for f in rows['BAD'] + rows['DONE'] + rows['WAIT'][:5]]
if len(rows['WAIT']) > 5:
    out.append('WAIT ほか %d 件' % (len(rows['WAIT']) - 5))
if out and not bare:
    out.insert(0, '待ちの一覧(BAD %d・DONE %d・WAIT %d):' % tuple(len(rows[k]) for k in ('BAD', 'DONE', 'WAIT')))
if active:
    loader = getattr(yaml, 'CSafeLoader', yaml.SafeLoader)
    held = set()
    for p in glob.glob(os.path.join(root, 'queue/tasks/*.yaml')):
        try:
            with open(p, encoding='utf-8') as fh:
                t = yaml.load(fh, Loader=loader)['task']
            if str(t.get('status') or '') in ('assigned', 'in_progress') or str(t.get('task_id')) in waiting:
                held.add(str(t.get('parent_cmd')))
        except Exception:
            pass
    lost = [c for c in active if c not in held and c not in waiting]
    if lost:
        out.append('任も待ちの欄も無い: ' + '・'.join(lost))
if odd:
    out.append('待ちの一覧に読めない行が %d 行ある。' % odd)
print(''.join(chr(10) + x for x in out))
" "$SCRIPT_DIR" "$2" "${3:-}" 2>/dev/null || printf '\n待ちの一覧は読めなかった(整形の失敗)。'
}

# _is_waits_block — the waits for the idle-seats notice (starts with a newline; empty when there is nothing to say)
_is_waits_block() {
    _is_waits_run
    if [ -n "$WT_ERR" ]; then printf '\n待ちの一覧は読めなかった(%s)。' "$WT_ERR"; return 0; fi
    _is_waits_format "$WT_ROWS" "$AI_CMDS_ACTIVE"
}

# _is_waits_alone <now> <mode> — no command is open for work and some wait. Nobody finishes a task then, so
# done.sh is not called: the watcher looks itself, at most once in BUSYGUARD_WAITS_CHECK_SEC, and sends one
# message for BAD or DONE lines that it has not sent yet. A line that is gone is forgotten.
# done.sh sends the same waits and writes them down in logs/wait_check/sent.tsv (kind, number, why, part, for,
# and for BAD the note, tab separated). A line written there is not sent a second time. Read only.
_is_waits_alone() {
    local now="$1" mode="$2" due row key primary body done_key
    local done_record="${SCRIPT_DIR}/logs/wait_check/sent.tsv"
    local -a rows=() keys=()
    local -A seen=()
    [ -n "$AI_CMDS_BLOCKED" ] || return 0
    [ "$BG_WT_AT" -eq 0 ] || [ "$((now - BG_WT_AT))" -ge "$BUSYGUARD_WAITS_CHECK_SEC" ] || return 0
    BG_WT_AT=$now
    _is_waits_run
    if [ -n "$WT_ERR" ]; then
        echo "[$(date)] [IDLE-SEATS] waits-unread agent=$AGENT_ID every command waits and the waits cannot be read: $WT_ERR" >&2
        return 0
    fi
    due=$(printf '%s\n' "$WT_ROWS" | awk -F'\t' '$1 == "BAD" || $1 == "DONE"')
    while IFS= read -r row; do
        [ -n "$row" ] || continue
        key=$(printf '%s' "$row" | cut -f1-5 | cksum | cut -d' ' -f1)
        seen[$key]=1
        [ -z "${BG_WT_SENT[$key]:-}" ] || continue
        case "$row" in
            BAD*) done_key=$(printf '%s' "$row" | cut -f1-6) ;;
            *) done_key=$(printf '%s' "$row" | cut -f1-5) ;;
        esac
        if [ -f "$done_record" ] && grep -Fxq -- "$done_key" "$done_record"; then continue; fi
        rows+=("$row"); keys+=("$key")
    done <<< "$due"
    for key in "${!BG_WT_SENT[@]}"; do
        [ -n "${seen[$key]:-}" ] || unset "BG_WT_SENT[$key]"
    done
    [ "${#keys[@]}" -gt 0 ] || return 0

    if [ "$mode" = "observe" ]; then
        echo "[$(date)] [IDLE-SEATS] observe agent=$AGENT_ID waits new=${#keys[@]} — flag is observe: log only, nothing sent" >&2
        for key in "${keys[@]}"; do BG_WT_SENT[$key]=$now; done
        return 0
    fi
    if _nq_active "$now"; then
        # one held line for each row: the summary cuts a long line, a row is not lost in it
        local i
        for i in "${!keys[@]}"; do
            night_quiet_hold "$SCRIPT_DIR" "$now" waits "開いた cmd は全部が待ち。$(_is_waits_format "${rows[$i]}" "" bare)" || continue
            BG_WT_SENT[${keys[$i]}]=$now
            echo "[$(date)] [NIGHT-QUIET] held waits key=${keys[$i]}" >&2
        done
        return 0
    fi
    primary=${AI_CMDS_BLOCKED%% *}
    body="開いた cmd は全部が待ちで、終わった待ちか欄の無い待ちがある。DONE は待ちを解いて配り、BAD は waits を直せ。この通知を既読(read: true)にしてから手番を終えよ。$(_is_waits_format "$WT_ROWS" "")"
    if timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" "$AGENT_ID" "$body" info inbox_watcher \
        --cmd_id="$primary" --task_id="waits_${primary}" >/dev/null 2>&1; then
        for key in "${keys[@]}"; do BG_WT_SENT[$key]=$now; done
        echo "[$(date)] [IDLE-SEATS] notify(waits) agent=$AGENT_ID new=${#keys[@]} cmds=$(_ai_ids_disp "$AI_CMDS_BLOCKED")" >&2
    else
        echo "[$(date)] [IDLE-SEATS] notify-FAIL agent=$AGENT_ID waits — inbox_write.sh failed; next look in ${BUSYGUARD_WAITS_CHECK_SEC}s" >&2
    fi
    return 0
}

# _is_tick <いま(epoch秒)> — once per cycle from busy_guard_tick, after _ai_tick
_is_tick() {
    local now="$1" mode a count=0 unknown=0 names="" ids="" disp sig mins primary what="" body review
    [ "$AGENT_ID" = "karo" ] || return 0
    mode=$(_is_flag)
    if [ "$mode" = "off" ]; then
        _is_state_zero
        return 0
    fi

    _is_read_seats
    _ai_read_cmds
    for a in $IS_IDLE; do count=$((count + 1)); names="${names:+${names}・}${a}"; done
    for a in $IS_UNKNOWN; do unknown=$((unknown + 1)); done
    case "$AI_CMDS_OK" in
        0) what="cmds_missing" ;;
        2) what="cmds_unreadable" ;;
    esac
    [ "$unknown" -eq 0 ] || what="${what:+${what} }${IS_UNKNOWN}"
    _is_unknown_notice "$now" "$mode" "$what"

    # open commands: without the ledger nothing is decided and the clock is kept
    [ "$AI_CMDS_OK" = 1 ] || return 0
    ids="$AI_CMDS_ACTIVE"
    sig=$(printf '%s' "$ids" | cksum | cut -d' ' -f1)

    # acknowledgement: bound to the set of open commands seen when it is first read
    _is_read_ack "$now"
    if [ "$IS_ACK_TS" -gt 0 ]; then
        if [ "$BG_IS_ACK_TS" != "$IS_ACK_TS" ]; then
            BG_IS_ACK_TS=$IS_ACK_TS; BG_IS_ACK_SIG=$sig
        elif [ "$BG_IS_ACK_SIG" != "$sig" ]; then
            BG_IS_ACK_SIG=1   # void for good, even if the same set comes back
        fi
    fi

    if [ -z "$ids" ]; then
        _is_waits_alone "$now" "$mode" || true
        BG_IS_SINCE=0; BG_IS_SENT=0; BG_IS_ATTEMPT=0
        _is_log_state "no_open_cmd" "skip agent=$AGENT_ID reason=seats_no_open_cmd"
        return 0
    fi
    if [ "$count" -lt "$BUSYGUARD_IDLESEATS_COUNT" ]; then
        if [ "$((count + unknown))" -lt "$BUSYGUARD_IDLESEATS_COUNT" ]; then
            BG_IS_SINCE=0; BG_IS_SENT=0; BG_IS_ATTEMPT=0
            _is_log_state "few_idle" "skip agent=$AGENT_ID reason=few_idle_seats — fewer than ${BUSYGUARD_IDLESEATS_COUNT} seats without a task"
        fi
        return 0   # could be enough with the undecidable ones: keep the clock
    fi

    if [ "$BG_IS_SINCE" -eq 0 ]; then
        BG_IS_SINCE=$now
        _is_log_state "track:$now" "track agent=$AGENT_ID idle=$count seats=$names — notice after ${BUSYGUARD_IDLESEATS_MIN}m"
    fi
    [ "$((now - BG_IS_SINCE))" -ge "$((BUSYGUARD_IDLESEATS_MIN * 60))" ] || return 0
    mins=$(( (now - BG_IS_SINCE) / 60 ))
    disp=$(_ai_ids_disp "$ids")

    if [ "$IS_ACK_TS" -gt 0 ] && [ "$BG_IS_ACK_SIG" = "$sig" ] && [ "$now" -lt "$IS_ACK_UNTIL" ]; then
        _is_log_state "acked:$IS_ACK_TS" "skip agent=$AGENT_ID reason=acknowledged for=$(( (IS_ACK_UNTIL - now) / 60 ))m more"
        return 0
    fi
    # repeat gap. An acknowledgement written after the last notice has ended (time or command set): no gap
    if [ "$BG_IS_SENT" -gt 0 ] && [ "$((now - BG_IS_SENT))" -lt "$((BUSYGUARD_IDLESEATS_REPEAT_MIN * 60))" ] \
       && ! { [ "$IS_ACK_TS" -gt 0 ] && [ "$IS_ACK_TS" -ge "$BG_IS_SENT" ]; }; then
        return 0
    fi
    # the all-idle wake-up covers the case where everybody is idle: never both
    _is_read_inbox
    if [ "${BG_AI_SINCE:-0}" -gt 0 ] \
       || { [ "${BG_AI_SENT:-0}" -gt 0 ] && [ "$((now - BG_AI_SENT))" -lt "$((BUSYGUARD_IDLESEATS_REPEAT_MIN * 60))" ]; } \
       || [ "$IS_UNREAD_ALLIDLE" = 1 ]; then
        _is_log_state "allidle_covers" "skip agent=$AGENT_ID reason=all_idle_covers — the all-idle wake-up is running, recent or unread"
        return 0
    fi
    if [ "$mode" = "on" ] && [ "$IS_UNREAD_SEATS" = 1 ]; then
        _is_log_state "prev_unread" "skip agent=$AGENT_ID reason=previous_notice_unread"
        return 0
    fi
    [ "$BG_IS_ATTEMPT" -eq 0 ] || [ "$((now - BG_IS_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ] || return 0

    review=$(_is_review_line "$now")
    if [ "$mode" = "observe" ]; then
        echo "[$(date)] [IDLE-SEATS] observe agent=$AGENT_ID idle=$count seats=$names for=${mins}m cmds=$disp ${review} — flag is observe: log only, nothing sent$(_is_waits_block)" >&2
        BG_IS_SENT=$now
        return 0
    fi
    if _nq_active "$now"; then
        # one line for one stretch and set of commands
        if [ "$BG_NQ_IS" != "$BG_IS_SINCE:$sig" ] \
           && night_quiet_hold "$SCRIPT_DIR" "$now" idleseats "足軽の空き: ${count} 席(${names})が ${mins} 分、任を持っていない。開いた cmd: ${disp}。$(_is_waits_block)"; then
            BG_NQ_IS="$BG_IS_SINCE:$sig"
            echo "[$(date)] [NIGHT-QUIET] held idle-seats idle=$count seats=$names for=${mins}m" >&2
        fi
        return 0
    fi
    BG_IS_ATTEMPT=$now
    primary=${ids%% *}
    body="足軽の空き: ${count} 席(${names})が ${mins} 分、任を持っていない。開いた cmd: ${disp}。${review}配れる仕事を配るか、bash scripts/idle_seats_ack.sh で配れない訳と次に配れる刻(HH:MM)を記せ。この通知を既読(read: true)にしてから手番を終えよ。$(_is_waits_block)"
    if _is_send "$primary" "$body"; then
        BG_IS_SENT=$now; BG_IS_ATTEMPT=0
        echo "[$(date)] [IDLE-SEATS] notify agent=$AGENT_ID idle=$count seats=$names for=${mins}m cmds=$disp" >&2
    else
        echo "[$(date)] [IDLE-SEATS] notify-FAIL agent=$AGENT_ID — inbox_write.sh failed; retry in ${BUSYGUARD_RETRY_SEC}s" >&2
    fi
    return 0
}

# _st_only_stall_notices <get_unread_info の JSON> — 未読がすべて 1段目(from=inbox_watcher の info)なら 1 を出す
_st_only_stall_notices() {
    printf '%s' "$1" | "$SCRIPT_DIR/.venv/bin/python3" -c "
import sys, json
try:
    d = json.load(sys.stdin)
    n = d.get('count') or 0
    print(1 if n > 0 and d.get('stall_notice_count', 0) == n else 0)
except Exception:
    print(0)
" 2>/dev/null || echo 0
}


# _bg_send_karo_unread <本文> — ①の1段目。家老へ scripts/inbox_write.sh(from=inbox_watcher, type=info)。0=送れた。
# type は既存の info(cmd_252 の待機停滞・cmd_255 の全員待機の1段目と同じ。家老は command-layer ゆえ /clear の対象外で、
# 未読が info(inbox_watcher)だけでも Phase3 の /clear は起きぬ)。task_id=busyguard_<足軽名>(allidle_ とも足軽の task_id とも衝突せぬ)。
# キーは打たない。既存の inbox の経路に乗せるだけ。戻り値はログに残す(呼び側)。
_bg_send_karo_unread() {
    local rc=0
    timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" karo "$1" info inbox_watcher \
        --task_id="busyguard_${AGENT_ID}" >/dev/null 2>&1 || rc=$?
    return "$rc"
}

# ─── Working marks that hold the escalation /clear (cmd_542) ───
# agent_is_busy() reads a Claude screen with an empty input box as idle even while a turn runs, so the unread age
# keeps running and /clear goes out at the first cycle the key gate reads idle: at a turn end with a background shell,
# or when queued messages push the spinner above the lines the gate looks at. While one of these marks is there the
# escalation /clear is not sent; the coordinator is told once per seat and task.
# A live spinner line or the queued-messages hint is not a mark here: agent_is_busy_for_clear() already reads them
# as busy (lib/agent_status.sh, agent_status_live_screen).
#   recent : the screen was judged working within the last RECENT seconds
#   shell  : the line of the finished turn, or the status bar, reports a background shell or monitor still running
#            (read in the last lines of the screen only: the same words quoted in a message are no mark)
#   files  : the seat wrote under .work/*_<seat>/ or its report within the last RECENT seconds
# The marks stop holding once the unread age reaches MAX, so a stuck seat is still reset.
BUSYGUARD_CLEAR_HOLD_RECENT_SEC=$(_bg_posint "${BUSYGUARD_CLEAR_HOLD_RECENT_SEC:-}" 600)
BUSYGUARD_CLEAR_HOLD_MAX_SEC=$(_bg_posint "${BUSYGUARD_CLEAR_HOLD_MAX_SEC:-}" 3600)
WK_LAST_WORKING_TS=0   # set by busy_guard_tick (this process only; a restarted watcher starts from 0)
CH_MARK=""
_CH_SHELL_RE='^(·|✢|✳|✶|✻|✽|\*)[[:space:]].*[0-9]+ (shell|monitor)s? still running|bypass permissions on · [0-9]+ (shell|monitor)'
_CH_SHELL_TAIL=8   # non-blank lines from the bottom: the turn line, the input box and the status bar

# _ch_hold <unread age> <now> — 0=hold the /clear; CH_MARK names the mark
_ch_hold() {
    local age="$1" now="$2" cap="" tail="" d hit=""
    local -a places=()
    CH_MARK=""
    cap=$(timeout 2 tmux capture-pane -t "$PANE_TARGET" -p 2>/dev/null | sed $'s/\xc2\xa0/ /g') || cap=""
    [ "$age" -lt "$BUSYGUARD_CLEAR_HOLD_MAX_SEC" ] || return 1
    if [ "${WK_LAST_WORKING_TS:-0}" -gt 0 ] && [ "$((now - WK_LAST_WORKING_TS))" -lt "$BUSYGUARD_CLEAR_HOLD_RECENT_SEC" ]; then
        CH_MARK=recent; return 0
    fi
    tail=$(grep -v '^[[:space:]]*$' <<< "$cap" | tail -n "$_CH_SHELL_TAIL") || tail=""
    if grep -qE -- "$_CH_SHELL_RE" <<< "$tail"; then CH_MARK=shell; return 0; fi
    for d in "${SCRIPT_DIR}"/.work/*_"${AGENT_ID}" "${SCRIPT_DIR}"/queue/reports/"${AGENT_ID}"_report*; do
        if [ -e "$d" ]; then places+=("$d"); fi
    done
    if [ "${#places[@]}" -gt 0 ]; then
        # file times are wall-clock times, so the limit is counted from the real clock, not from <now>
        hit=$(timeout 5 find "${places[@]}" -maxdepth 4 -type f \
            -newermt "@$(($(date +%s) - BUSYGUARD_CLEAR_HOLD_RECENT_SEC))" -print -quit 2>/dev/null) || true
        if [ -n "$hit" ]; then CH_MARK=files; return 0; fi
    fi
    return 1
}

# _ch_long_live <unread count> <now> — a turn can hang behind a ticking timer. No /clear or nudge helps there (both
# only queue behind the turn), so after MAX seconds of a live screen with unread messages karo is told (ashigaru only).
# Only where busy_guard_tick reads the screen as idle (spinner pushed far up): otherwise it already tells karo.
_ch_long_live() {
    local d
    [[ "$AGENT_ID" == ashigaru* ]] && [ -n "${_AS_LIVE_KEY:-}" ] && [ "${BG_BUSY_SINCE:-0}" -eq 0 ] || return 0
    d=$(($2 - _AS_LIVE_FIRST))
    [ "$d" -ge "$BUSYGUARD_CLEAR_HOLD_MAX_SEC" ] || return 0
    CH_MARK=screen
    _ch_notice "$1" "$d" || true
}

# _ch_notice <unread count> <seconds> — one message to karo per seat and task; a failed send is tried again
_ch_notice() {
    local unread="$1" age="$2" task f="${BUSYGUARD_STATE_DIR}/${AGENT_ID}.clear_hold"
    task=$(_bg_task_id)
    [ "$(head -n 1 "$f" 2>/dev/null)" != "$task" ] || return 0
    if _bg_send_karo_unread "見張り役より: ${AGENT_ID} への段3の /clear を見送っている(task=${task}、未読${unread}件・$((age / 60))分・働いている印=${CH_MARK})。席が固まっていると見えれば、画面を読んで(読むだけ)確かめ、clear_command を出せ。この task の知らせは1度だけ。"; then
        mkdir -p -- "$BUSYGUARD_STATE_DIR" 2>/dev/null || true
        printf '%s\n' "$task" > "$f" 2>/dev/null || true
        echo "[$(date)] [CLEAR-HOLD] agent=$AGENT_ID task=$task — karo told" >&2
    else
        echo "[$(date)] [CLEAR-HOLD] agent=$AGENT_ID task=$task — message to karo failed; tried again next cycle" >&2
    fi
}

# _bg_lord_recent <いま> <他方の殿への⏳の最終送信時刻> — 0=他方が repeat_notify_minutes 以内に殿へ出している(cmd_268)。
#   殿へ ⏳ を出す2経路(①未読が残る・②連続)は、同じ止まりで同時に満ちると2通届いた。先に出した方が持ち、
#   もう一方は出さずに自分の『最終送信』を相手の時刻へ揃える(now にすると周期がずれて後の再通知が止まり続けるため)。
#   送信に失敗した側は NOTIFIED が 0 のままゆえ、他方が出す(殿への道を塞がぬ)。確認画面の🛑は別の知らせで対象外。
_bg_lord_recent() {
    local now="$1" other="$2"
    [ "$other" -gt 0 ] && [ "$((now - other))" -lt "$((BUSYGUARD_REPEAT_MIN * 60))" ]
}

# _bg_unread_stage <いま> <未読件数> <task_id> <未読の分> <待機でない分> <what> <画面の分類> — ①の2段
#   1段目: 未読が unread_notify_minutes 残ったら、まず家老へ inbox で知らせる(殿へは出さぬ)。家老が画面を読んで判断する。
#   2段目: 家老へ知らせてから unread_ntfy_after_minutes 分たっても解けなければ殿へ ntfy(従来どおり repeat_notify_minutes ごとに再通知)。
#   『解けた』= 既存の判定そのまま: 未読が0になった(BG_UNREAD_SINCE を戻す)/待機の画面に戻った(_bg_reset_run)。
#     どちらも状態を戻すので、この関数が呼ばれなくなり ntfy は出ない。家老の inbox の既読は『解けた』に使わぬ
#     (家老自身が止まっていて未読のままでも、既読にして動かぬままでも、30分で殿へ出す)。
#   家老の見張り役(AGENT_ID=karo)は自分へ知らせても意味が無いので、1段目を飛ばして従来どおり直接 ntfy する(ログに理由を残す)。
#   家老への inbox_write が失敗したときは、殿へ知らせる道を塞がぬよう、その場で従来どおり ntfy する(fail-safe)。
_bg_unread_stage() {
    local now="$1" unread="$2" task_id="$3" mins="$4" busy_mins="$5" what="$6" cls="${7:-?}"
    local repeat_sec=$((BUSYGUARD_REPEAT_MIN * 60)) after_sec=$((BUSYGUARD_UNREAD_NTFY_AFTER_MIN * 60))
    local do_ntfy=0 msg karo_msg
    local pane_note="tmux capture-pane -t ${PANE_TARGET:-?} -p で画面を読む(読むだけ。キーは送るな)"

    if [ "$AGENT_ID" = "karo" ]; then
        do_ntfy=1
        if [ "$BG_UNREAD_NOTIFIED" -eq 0 ]; then
            echo "[$(date)] [BUSY-GUARD] stage1-skip agent=$AGENT_ID reason=self_is_karo — 家老自身の止まりは家老へ知らせても読まれぬ。従来どおり殿へ直接知らせる" >&2
        fi
    elif [ "$BG_UNREAD_KARO" -eq 0 ] && [ "$BG_UNREAD_NOTIFIED" -eq 0 ]; then
        # 1段目がまだ。再試行は BUSYGUARD_RETRY_SEC 間隔
        if [ "$BG_UNREAD_KARO_ATTEMPT" -eq 0 ] || [ "$((now - BG_UNREAD_KARO_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; then
            BG_UNREAD_KARO_ATTEMPT=$now
            karo_msg="${AGENT_ID}が${what}まま未読${unread:-?}件が${mins}分残っている(task=${task_id}、待機でない状態${busy_mins}分)。見張り役はキーを送っていない。家老は ${pane_note} → 確認の画面で止まっているなら、答えが安全(破壊的な操作・push・秘匿値に関わらない)なら答える/危ういなら答えずに殿へ上げる。コマンドが前面で回ったまま止まっているなら Escape を送って止める。それ以外は何もせず画面の内容を殿へ上げる。この通知を既読(read: true)にしてよい。${BUSYGUARD_UNREAD_NTFY_AFTER_MIN}分たっても解けなければ見張り役が殿へ ntfy する(家老の既読では止まらぬ)。"
            if _bg_send_karo_unread "$karo_msg"; then
                BG_UNREAD_KARO=$now
                echo "[$(date)] [BUSY-GUARD] stage1(karo) agent=$AGENT_ID screen_unread_for=${mins}m task=$task_id — inbox_write.sh で家老へ送った(from=inbox_watcher type=info)。殿へは${BUSYGUARD_UNREAD_NTFY_AFTER_MIN}分後に解けていなければ出す" >&2
            else
                echo "[$(date)] [BUSY-GUARD] stage1-FAIL agent=$AGENT_ID task=$task_id — 家老への inbox_write.sh が失敗した。知らせの道を塞がぬよう、その場で殿へ ntfy する" >&2
                do_ntfy=1
            fi
        fi
    elif [ "$BG_UNREAD_KARO" -gt 0 ] && [ "$((now - BG_UNREAD_KARO))" -lt "$after_sec" ]; then
        :  # 家老へ知らせた後の猶予の間。殿へはまだ出さぬ
    else
        do_ntfy=1  # 家老へ知らせて猶予が過ぎた(または既に ntfy 済みで再通知の周期)
    fi

    if [ "$do_ntfy" -eq 1 ] \
       && { [ "$BG_UNREAD_NOTIFIED" -eq 0 ] || [ "$((now - BG_UNREAD_NOTIFIED))" -ge "$repeat_sec" ]; } \
       && _bg_lord_recent "$now" "$BG_LONG_NOTIFIED"; then
        # cmd_268: ②(連続)が repeat_notify_minutes 以内に殿へ出している → 同じ止まりで重ねて出さぬ。周期は②に揃える
        echo "[$(date)] [BUSY-GUARD] notify(unread) suppressed agent=$AGENT_ID reason=lord_notified_by_continuous — 同じ止まりで殿へは②が出した。重ねて出さぬ" >&2
        BG_UNREAD_NOTIFIED=$BG_LONG_NOTIFIED
    elif [ "$do_ntfy" -eq 1 ] \
       && { [ "$BG_UNREAD_NOTIFIED" -eq 0 ] || [ "$((now - BG_UNREAD_NOTIFIED))" -ge "$repeat_sec" ]; } \
       && { [ "$BG_UNREAD_ATTEMPT" -eq 0 ] || [ "$((now - BG_UNREAD_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
        msg="⏳ ${AGENT_ID}が${what}まま未読${unread:-?}件が${mins}分残っている(task=${task_id}、待機でない状態${busy_mins}分)。キーは送っていない"
        if [ "$BG_UNREAD_KARO" -gt 0 ]; then
            msg="${msg}。家老へ inbox で知らせて$(( (now - BG_UNREAD_KARO) / 60 ))分たっても解けません"
        fi
        echo "[$(date)] [BUSY-GUARD] notify(unread) agent=$AGENT_ID screen=$cls unread_for=${mins}m busy_for=${busy_mins}m task=$task_id karo_notified=$([ "$BG_UNREAD_KARO" -gt 0 ] && echo yes || echo no)" >&2
        BG_UNREAD_ATTEMPT=$now
        if _bg_notify unread "$msg"; then BG_UNREAD_NOTIFIED=$now; fi
    fi
    return 0
}

# ─── Frozen undetermined screen ───
# A screen the watcher cannot judge (screen=undetermined) that stays the same while the agent has work
# (task assigned / in_progress) or a pending command: the keys are all withheld, so nothing else moves.
# Conditions (all): screen undetermined / _bg_screen_sig unchanged for FROZEN_SCREEN_MIN minutes /
#   task assigned or in_progress, or a pending command text exists.
# Flag: config/settings.yaml features.frozen_screen_notify = off | observe | on (key missing = observe; any other value = off).
#   observe: one [FROZEN-SCREEN] log line per screen, no inbox, no ntfy.   on: one inbox message to the
#   coordinator per screen (task_id=frozen_<agent>); when that message is still unread after
#   BUSYGUARD_UNREAD_NTFY_AFTER_MIN minutes, one ntfy.
# No key is sent. While the pending-command notice (_held_overdue) went out for the current pending record
# no inbox message is added for the same stop. State: fz_* keys of the busy_guard state file (0 = not written).
FROZEN_SCREEN_MIN=$(_bg_posint "${FROZEN_SCREEN_MIN:-15}" 15)
_fz_state_zero() { BG_FZ_SINCE=0; BG_FZ_SIG=0; BG_FZ_OBS=0; BG_FZ_SENT=0; BG_FZ_NTFY=0; BG_FZ_ATTEMPT=0; }
_fz_state_zero

# _fz_mode — off | observe | on
_fz_mode() {
    local f="${SCRIPT_DIR}/config/settings.yaml" v
    [ -f "$f" ] || { echo observe; return 0; }
    v=$(awk '
        /^features:/ { inf = 1; next }
        inf && /^[^ #\t]/ { inf = 0 }
        inf && /^[ \t]+frozen_screen_notify:/ {
            s = $0; sub(/^[ \t]+frozen_screen_notify:[ \t]*/, "", s); sub(/[ \t]*(#.*)?$/, "", s); print s; exit
        }
    ' "$f" 2>/dev/null) || v=""
    case "$v" in
        on|true) echo on ;;
        off|false) echo off ;;
        observe|'') echo observe ;;
        *) echo off ;;
    esac
}

# _fz_karo_msg_state — unread | read | none: the latest frozen_<agent> message from the watcher in the coordinator's inbox
_fz_karo_msg_state() {
    INBOX_PATH="${SCRIPT_DIR}/queue/inbox/karo.yaml" FZ_TID="frozen_${AGENT_ID}" "$SCRIPT_DIR/.venv/bin/python3" -c "
import os, yaml
try:
    with open(os.environ['INBOX_PATH'], encoding='utf-8') as f:
        d = yaml.safe_load(f) or {}
    ms = [m for m in (d.get('messages') or [])
          if m.get('from') == 'inbox_watcher' and m.get('task_id') == os.environ['FZ_TID']]
    print('none' if not ms else ('read' if ms[-1].get('read', False) else 'unread'))
except Exception:
    print('none')
" 2>/dev/null || echo none
}

# _fz_tick <screen class> <now> — called once per busy_guard_tick. Always returns 0.
_fz_tick() {
    local cls="$1" now="$2" mode sig mins task_id box active=0 hk
    mode=$(_fz_mode)
    if [ "$mode" = "off" ]; then return 0; fi
    case "$cls" in
        undetermined) ;;
        failed) return 0 ;;                  # the screen could not be read: change nothing
        *) _fz_state_zero; return 0 ;;       # judged now: the stop is over
    esac
    sig=$(_bg_screen_sig)
    if [ "$BG_FZ_SINCE" -eq 0 ] || [ "$BG_FZ_SIG" != "$sig" ]; then
        BG_FZ_SINCE=$now; BG_FZ_SIG=$sig; BG_FZ_OBS=0; BG_FZ_SENT=0; BG_FZ_NTFY=0; BG_FZ_ATTEMPT=0
        return 0
    fi
    [ "$((now - BG_FZ_SINCE))" -ge "$((FROZEN_SCREEN_MIN * 60))" ] || return 0

    _st_read_task
    case "${ST_TASK_STATUS:-}" in assigned|in_progress) active=1 ;; esac
    if [ "$active" -eq 0 ] && _held_any; then active=1; fi
    [ "$active" -eq 1 ] || return 0

    mins=$(( (now - BG_FZ_SINCE) / 60 ))
    task_id="${ST_TASK_ID:-不明}"

    if [ "$mode" = "observe" ]; then
        if [ "$BG_FZ_OBS" -eq 0 ]; then
            box=$(_held_box_note)
            echo "[$(date)] [FROZEN-SCREEN] observe agent=$AGENT_ID screen=undetermined frozen_for=${mins}m task=$task_id ${box} — flag is observe: log only, nothing sent" >&2
            BG_FZ_OBS=$now
        fi
        return 0
    fi

    # on
    if [ "$BG_FZ_SENT" -eq 0 ]; then
        for hk in clear model; do
            if _held_load "$hk" && [ "$HP_OVERDUE_NOTIFIED" -gt 0 ]; then
                if [ "$BG_FZ_OBS" -eq 0 ]; then
                    echo "[$(date)] [FROZEN-SCREEN] suppressed agent=$AGENT_ID reason=held_notice_sent kind=$hk — the pending-command notice already went out for this stop" >&2
                    BG_FZ_OBS=$now
                fi
                return 0
            fi
        done
        [ "$BG_FZ_ATTEMPT" -eq 0 ] || [ "$((now - BG_FZ_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ] || return 0
        BG_FZ_ATTEMPT=$now
        box=$(_held_box_note)
        echo "[$(date)] [FROZEN-SCREEN] notify agent=$AGENT_ID screen=undetermined frozen_for=${mins}m task=$task_id ${box}" >&2
        local body="見張り役より: ${AGENT_ID} の画面が待機と判じられぬまま ${mins} 分変わらぬ(task=${task_id})。${box}。見張り役は全てのキーを控えている。画面を読んで(読むだけ)止まりの訳を確かめよ。この通知は同じ画面につき 1 度だけ。"
        if [ "$AGENT_ID" = "karo" ]; then
            if _bg_notify frozen_screen "⏳ ${AGENT_ID}の画面が待機と判じられぬまま${mins}分変わらぬ(task=${task_id})。${box}"; then BG_FZ_SENT=$now; BG_FZ_NTFY=$now; fi
            return 0
        fi
        if timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" karo "$body" info inbox_watcher \
            --task_id="frozen_${AGENT_ID}" >/dev/null 2>&1; then
            BG_FZ_SENT=$now; BG_FZ_ATTEMPT=0
        else
            echo "[$(date)] [FROZEN-SCREEN] notify-FAIL agent=$AGENT_ID — inbox_write.sh failed; retry in ${BUSYGUARD_RETRY_SEC}s" >&2
        fi
        return 0
    fi

    # second stage: the inbox message stays unread for BUSYGUARD_UNREAD_NTFY_AFTER_MIN minutes
    [ "$BG_FZ_NTFY" -eq 0 ] || return 0
    [ "$((now - BG_FZ_SENT))" -ge "$((BUSYGUARD_UNREAD_NTFY_AFTER_MIN * 60))" ] || return 0
    [ "$(_fz_karo_msg_state)" = "unread" ] || return 0
    [ "$BG_FZ_ATTEMPT" -eq 0 ] || [ "$((now - BG_FZ_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ] || return 0
    BG_FZ_ATTEMPT=$now
    box=$(_held_box_note)
    echo "[$(date)] [FROZEN-SCREEN] notify(phone) agent=$AGENT_ID frozen_for=${mins}m task=$task_id — inbox message unread for $(( (now - BG_FZ_SENT) / 60 ))m" >&2
    if _bg_notify frozen_screen "⏳ ${AGENT_ID}の画面が待機と判じられぬまま${mins}分変わらず、担当への知らせも$(( (now - BG_FZ_SENT) / 60 ))分未読(task=${task_id})。${box}"; then
        BG_FZ_NTFY=$now
    fi
    return 0
}

# busy_guard_tick <未読件数(不明なら空)>
# 1サイクルに1回呼ぶ。画面を観測して状態ファイルを更新し、目安を超えていれば殿へ知らせる。
busy_guard_tick() {
    local unread="${1:-}"
    # shogun は殿の操作する pane。見張り役はここへ手を出さぬ(従来どおり)。
    # cmd_252: 待機停滞の起こしも shogun は対象外(1回だけログに残す)
    if [ "$AGENT_ID" = "shogun" ]; then
        if [ "${_ST_SHOGUN_LOGGED:-0}" != 1 ]; then
            _ST_SHOGUN_LOGGED=1
            echo "[$(date)] [STALLED-TASK] skip agent=shogun reason=shogun_excluded — 将軍は殿の操作する pane。待機停滞の起こしの対象外" >&2
        fi
        return 0
    fi

    local now cls
    now=$(_now_epoch)
    _resume_probe "$now"   # cmd_449 直し1: 状態を保存する前に(前の process の last_seen を読むため)
    cls=$(wk_screen_class empty)
    if [ "$cls" = "working" ]; then WK_LAST_WORKING_TS=$now; fi   # cmd_542: mark "recent"

    _bg_load
    # 観測が長く途切れていた(見張り役が止まっていた等)なら、古い連続は信用せず数え直す
    if [ "$BG_LAST_SEEN" -gt 0 ] && [ "$((now - BG_LAST_SEEN))" -gt "$BUSYGUARD_RESUME_GAP_SEC" ]; then
        _bg_reset_run
        _st_reset_run
        _ai_reset_run
        _fz_state_zero
        _is_reset_run
    fi

    case "$cls" in
        working|confirm|undetermined)  # 待機と言い切れぬ — 連続の対象
            [ "$BG_BUSY_SINCE" -eq 0 ] && BG_BUSY_SINCE=$now
            if [ "$unread" = "0" ]; then
                BG_UNREAD_SINCE=0; BG_UNREAD_NOTIFIED=0; BG_UNREAD_ATTEMPT=0
                BG_UNREAD_KARO=0; BG_UNREAD_KARO_ATTEMPT=0
            elif [ -n "$unread" ] && [ "$BG_UNREAD_SINCE" -eq 0 ]; then
                BG_UNREAD_SINCE=$now
            fi
            ;;
        idle)  # 待機 — 連続はここで止まる
            _bg_confirm_closed "$now" "$(_bg_task_id)"   # cmd_317 B2: 知らせを出していた確認画面が閉じたなら1行
            _bg_reset_run
            ;;
        *)  : ;;  # failed — 保持
    esac
    BG_LAST_SEEN=$now

    # cmd_252: task を持ったまま待機が続く agent の2段の起こし(状態は同じ状態ファイルに同居)
    _st_tick "$cls" "$now" || true
    # night stop: judge tonight, record, release (before the flush below, which reads the release)
    _ns_tick "$now" || true
    # what was held at night goes out in one message before the prompts are judged again
    _nq_flush "$now" || true
    # cmd_255: 進行中の cmd があるのに全員が待機のまま続く陣全体の沈黙を、家老の見張り役だけが2段で起こす
    _ai_tick "$cls" "$now" || true
    # some worker seats without a task while commands are open (flag features.idle_seats_notify)
    _is_tick "$now" || true
    # a screen that cannot be judged and does not change while work or a pending command waits
    _fz_tick "$cls" "$now" || true

    local what="働き中の"
    case "$cls" in
        confirm) what="確認画面で止まった" ;;
        undetermined) what="待機と判じられぬ画面の" ;;
    esac

    if [ "$BG_BUSY_SINCE" -gt 0 ]; then
        local repeat_sec=$((BUSYGUARD_REPEAT_MIN * 60))
        local task_id msg mins busy_mins
        task_id=$(_bg_task_id)

        # ⓪ 確認画面(cmd_317 A1/A3/B2): 途切れずに続いて猶予 BUSYGUARD_CONFIRM_GRACE_MIN 分たってから1回。続く間は
        #   BUSYGUARD_CONFIRM_REPEAT_MIN 分ごとに1回(毎tick送らぬ)。確認画面でない回を挟んだ時だけ数え直す。
        #   画面の印(_bg_screen_sig)が変わっても数え直さぬ(末尾に回る数・経過の字が入ると毎回別の画面に見え、間引きが効かなかった)
        if [ "$cls" = "confirm" ]; then
            if [ "$BG_CONFIRM_SINCE" -eq 0 ]; then
                # 確認画面の始まり → 数え始める(まだ知らせぬ。猶予の後に出す)
                BG_CONFIRM_SINCE=$now; BG_CONFIRM_NOTIFIED=0; BG_CONFIRM_ATTEMPT=0
            fi
            BG_CONFIRM_SIG=$(_bg_screen_sig)   # 記録のみ(判定には使わぬ)
            if [ "$((now - BG_CONFIRM_SINCE))" -ge "$((BUSYGUARD_CONFIRM_GRACE_MIN * 60))" ] \
               && { [ "$BG_CONFIRM_NOTIFIED" -eq 0 ] || [ "$((now - BG_CONFIRM_NOTIFIED))" -ge "$((BUSYGUARD_CONFIRM_REPEAT_MIN * 60))" ]; } \
               && { [ "$BG_CONFIRM_ATTEMPT" -eq 0 ] || [ "$((now - BG_CONFIRM_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
                mins=$(( (now - BG_CONFIRM_SINCE) / 60 ))
                msg="🛑 ${AGENT_ID}が確認画面で止まっている(task=${task_id}、継続${mins}分、未読${unread:-?}件)。キーは一切送っていない。人の手で答えが要る"
                echo "[$(date)] [BUSY-GUARD] notify(confirm) agent=$AGENT_ID confirm_for=${mins}m task=$task_id" >&2
                BG_CONFIRM_ATTEMPT=$now
                if _bg_notify confirm "$msg"; then BG_CONFIRM_NOTIFIED=$now; fi
            fi
        elif [ "$cls" != "failed" ]; then
            _bg_confirm_closed "$now" "$task_id"
        fi
        # cls=failed(画面を読めなかった回): 確認画面でない証ではない。時計・知らせ済みの記録は何も変えず保持する
        # (cmd_317 W1b: 戻すと読み取りの失敗が続く間、知らせも閉じた時の 1 行も出ず黙って止まった)

        # ① 待機と言い切れぬまま未読が残る(cmd_267: まず家老へ inbox、30分で解けなければ殿へ ntfy)
        if [ "$BG_UNREAD_SINCE" -gt 0 ] && [ "$((now - BG_UNREAD_SINCE))" -ge "$((BUSYGUARD_UNREAD_MIN * 60))" ] \
           && ! _dv_notified_stop; then
            mins=$(( (now - BG_UNREAD_SINCE) / 60 ))
            busy_mins=$(( (now - BG_BUSY_SINCE) / 60 ))
            _bg_unread_stage "$now" "$unread" "$task_id" "$mins" "$busy_mins" "$what" "$cls"
        fi

        # ② 未読の有無を問わず待機と言い切れぬ状態が連続(判別不能だけは未読が無ければ知らせぬ=無害な見慣れぬ画面で騒がぬ)
        if _dv_notified_stop; then
            :  # cmd_309 §2.4: delivery_verify が同じ止まりを家老・殿へ知らせた間は、30/60 分の汎用の知らせを重ねぬ
        elif [ "$cls" != "undetermined" ] \
           && [ "$((now - BG_BUSY_SINCE))" -ge "$((BUSYGUARD_CONTINUOUS_MIN * 60))" ] \
           && { [ "$BG_LONG_NOTIFIED" -eq 0 ] || [ "$((now - BG_LONG_NOTIFIED))" -ge "$repeat_sec" ]; } \
           && _bg_lord_recent "$now" "$BG_UNREAD_NOTIFIED"; then
            # cmd_268: ①(未読)が repeat_notify_minutes 以内に殿へ出している → 同じ止まりで重ねて出さぬ。周期は①に揃える
            echo "[$(date)] [BUSY-GUARD] notify(continuous) suppressed agent=$AGENT_ID reason=lord_notified_by_unread — 同じ止まりで殿へは①が出した。重ねて出さぬ" >&2
            BG_LONG_NOTIFIED=$BG_UNREAD_NOTIFIED
        elif [ "$cls" != "undetermined" ] \
           && [ "$((now - BG_BUSY_SINCE))" -ge "$((BUSYGUARD_CONTINUOUS_MIN * 60))" ] \
           && { [ "$BG_LONG_NOTIFIED" -eq 0 ] || [ "$((now - BG_LONG_NOTIFIED))" -ge "$repeat_sec" ]; } \
           && { [ "$BG_LONG_ATTEMPT" -eq 0 ] || [ "$((now - BG_LONG_ATTEMPT))" -ge "$BUSYGUARD_RETRY_SEC" ]; }; then
            mins=$(( (now - BG_BUSY_SINCE) / 60 ))
            msg="⏳ ${AGENT_ID}が${what}まま${mins}分連続している(task=${task_id}、未読${unread:-?}件)。キーは送っていない"
            echo "[$(date)] [BUSY-GUARD] notify(continuous) agent=$AGENT_ID screen=$cls busy_for=${mins}m task=$task_id" >&2
            BG_LONG_ATTEMPT=$now
            if _bg_notify continuous "$msg"; then BG_LONG_NOTIFIED=$now; fi
        fi
    fi

    _bg_save
    # cmd_309: 送りが入力欄に残る・他人の字が居座る止まりの早い知らせ(delivery_verify が有効のときだけ。off では即戻り)。
    # 状態を保存した後に呼ぶ(中で状態を読み直し・書き直すため)
    _dv_tick "$unread" "$now" || true
    return 0
}

# ─── Held special commands ───
# State of one pending command: since / cmd / fail_at / residue / fail_notified / overdue_notified / notify_attempt
_held_file() { echo "${BUSYGUARD_STATE_DIR}/${AGENT_ID}.$1_pending"; }
_held_exists() { [ -f "$(_held_file "$1")" ]; }
_held_any() { _held_exists clear || _held_exists model; }

# _held_load <kind> — 1 when nothing is pending (the HP_* values are then empty defaults)
_held_load() {
    HP_SINCE=0; HP_CMD=""; HP_FAIL_AT=0; HP_RESIDUE=0; HP_FAIL_NOTIFIED=0; HP_OVERDUE_NOTIFIED=0; HP_NOTIFY_ATTEMPT=0
    local f k v
    f=$(_held_file "$1")
    [ -f "$f" ] || return 1
    while IFS='=' read -r k v; do
        if [ "$k" = "cmd" ]; then HP_CMD=$v; continue; fi
        case "$v" in ''|*[!0-9]*) continue ;; esac
        case "$k" in
            since) HP_SINCE=$v ;;
            fail_at) HP_FAIL_AT=$v ;;
            residue) HP_RESIDUE=$v ;;
            fail_notified) HP_FAIL_NOTIFIED=$v ;;
            overdue_notified) HP_OVERDUE_NOTIFIED=$v ;;
            notify_attempt) HP_NOTIFY_ATTEMPT=$v ;;
        esac
    done < "$f"
    # A damaged file must not lose the command: fall back to what the kind itself says
    if [ -z "$HP_CMD" ] && [ "$1" = "clear" ]; then HP_CMD="/clear"; fi
    if [ "$HP_SINCE" -eq 0 ]; then HP_SINCE=$(_now_epoch); fi
    return 0
}

_held_save() {
    local f tmp
    f=$(_held_file "$1")
    tmp="${f}.tmp.$$"
    if mkdir -p "$BUSYGUARD_STATE_DIR" 2>/dev/null \
        && printf 'since=%s\ncmd=%s\nfail_at=%s\nresidue=%s\nfail_notified=%s\noverdue_notified=%s\nnotify_attempt=%s\n' \
            "$HP_SINCE" "$HP_CMD" "$HP_FAIL_AT" "$HP_RESIDUE" "$HP_FAIL_NOTIFIED" "$HP_OVERDUE_NOTIFIED" "$HP_NOTIFY_ATTEMPT" > "$tmp" 2>/dev/null \
        && mv -f "$tmp" "$f" 2>/dev/null; then
        return 0
    fi
    echo "[$(date)] [HELD-STATE-FAIL] agent=$AGENT_ID kind=$1 — could not write the pending state" >&2
    return 0
}

# _held_done <kind> — only after the command has really gone out
_held_done() {
    local f
    f=$(_held_file "$1")
    rm -f "$f" 2>/dev/null || echo "[$(date)] [HELD-STATE-FAIL] agent=$AGENT_ID kind=$1 — could not remove the pending state" >&2
}

# _held_notify <body> — 0 = somebody was told. The coordinator gets an inbox message; when that is
# impossible (this is the coordinator's own watcher, or the write failed) the phone notice is used.
_held_notify() {
    local rc=0
    if [ "$AGENT_ID" != "karo" ]; then
        timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" karo "$1" info inbox_watcher \
            --task_id="heldcommand_${AGENT_ID}" >/dev/null 2>&1 || rc=$?
        if [ "$rc" -eq 0 ]; then return 0; fi
        echo "[$(date)] [HELD-NOTICE-FAIL] agent=$AGENT_ID rc=$rc — inbox_write.sh failed; using ntfy" >&2
    fi
    _bg_notify held_command "$1"
}

# _held_box_note — one line on the input box, read only (class and the first 40 characters). For notices.
_held_box_note() {
    local sp
    sp=$(_wk_startup_prompt_text 2>/dev/null || true)
    wk_input_box "$sp" >/dev/null 2>&1 || true
    printf '入力欄の型=%s・先頭=「%s」' "${WK_BOX_CLASS:-unknown}" "${WK_BOX_HEAD:-}"
}

# _held_overdue <kind> — once per notice window: a pending record opens one, and a new fresh request that
# arrives after the notice went out opens the next (see _held_send)
_held_overdue() {
    local kind="$1" now held
    _held_load "$kind" || return 0
    now=$(_now_epoch)
    _resume_probe "$now"
    # cmd_449 直し1(A4): 起き直しより前の保留は、数え始めを起き直しの刻へ寄せる(保留は消さず、待機になれば送り直す。知らせは動いた時間が閾値を超えた時だけ)
    held=$((now - $(_resume_floor "$HP_SINCE")))
    [ "$held" -ge "$HELD_NOTIFY_SEC" ] || return 0
    [ "$HP_OVERDUE_NOTIFIED" -eq 0 ] || return 0
    if [ "$HP_NOTIFY_ATTEMPT" -gt 0 ] && [ "$((now - HP_NOTIFY_ATTEMPT))" -lt "$BUSYGUARD_RETRY_SEC" ]; then return 0; fi
    HP_NOTIFY_ATTEMPT=$now
    if _held_notify "見張り役より: ${AGENT_ID} への ${HP_CMD} を送れぬまま $((held / 60)) 分たった。保留に残してあり、待機になれば送り直す。画面を読んで(読むだけ)止まりの訳を確かめよ。$(_held_box_note)"; then
        HP_OVERDUE_NOTIFIED=$now
        echo "[$(date)] [${kind^^}-OVERDUE] agent=$AGENT_ID held=${held}s — over ${HELD_NOTIFY_SEC}s and still unsent; notice sent" >&2
    fi
    _held_save "$kind"
}

# _held_may_retry <now> — called right after wk_pane_ready read the pane. 0 = no wait is running, or the
# last failure was a leftover on the input line and that line is empty now
_held_may_retry() {
    [ "$HP_FAIL_AT" -gt 0 ] && [ "$(($1 - HP_FAIL_AT))" -lt "$HELD_RETRY_SEC" ] || return 0
    [ "$HP_RESIDUE" -eq 1 ] || return 1
    [ -z "$WK_PROMPT_TEXT" ] || { [ -n "$WK_PROMPT_RAW" ] && wk_prompt_is_dim_placeholder "$WK_PROMPT_RAW"; }
}

# _held_clear_obsolete — 0 = the pending /clear would only wipe the work it was meant to prepare (the task id
# is left in HELD_OBSOLETE_TASK). All of these have to hold; anything missing or unreadable means 1 (send it):
#   - the newest clear_command named a task, and the task file still holds that task, assigned or in progress
#   - the task is not a redo (redo_of): there the point of /clear is to drop the old memory
#   - the seat first touched that task file no earlier than 60s before the request was sent (dispatch writes
#     the task, then the message; a task the seat knew longer than that = a reset of a running seat)
#   - the seat made 5 or more tool calls after that (a glance at the file is not a start)
HELD_OBSOLETE_TASK=""
_held_clear_obsolete() {
    HELD_OBSOLETE_TASK=""
    [ "$(_held_drop_mode)" = "on" ] || return 1
    local base="${BUSYGUARD_STATE_DIR}/${AGENT_ID}" found
    [ -f "${base}.clear_task" ] && [ -f "${base}.task_seen" ] || return 1
    found=$("$SCRIPT_DIR/.venv/bin/python3" - "${base}.clear_task" "${base}.task_seen" \
        "${SCRIPT_DIR}/queue/tasks/${AGENT_ID}.yaml" 2>/dev/null <<'PY'
import sys
import yaml


def marks(path):
    with open(path, encoding="utf-8") as f:
        return dict(line.rstrip("\n").split("=", 1) for line in f if "=" in line)


want, seen = marks(sys.argv[1]), marks(sys.argv[2])
with open(sys.argv[3], encoding="utf-8") as f:
    task = yaml.safe_load(f)["task"]
task_id = want["task_id"]
armed = int(want["armed"])
if (task_id
        and str(task.get("task_id") or "").strip() == task_id
        and str(task.get("status") or "").strip() in ("assigned", "in_progress")
        and not task.get("redo_of")
        and seen["task_id"] == task_id
        and int(seen["first"]) >= armed - 60
        and int(seen["calls"]) >= 5):
    print(task_id)
PY
    ) || return 1
    [ -n "$found" ] || return 1
    HELD_OBSOLETE_TASK=$found
    return 0
}

# _held_send <kind> <fresh|held> [command] — try to send a pending command.
#   fresh = the request was read in this cycle / held = left over from an earlier cycle
#   0 = sent (pending state removed) / 1 = still pending / 2 = dropped unsent (features.held_clear_drop)
_held_send() {
    local kind="$1" origin="$2" now held rc=0 prev_context_sent="${NEW_CONTEXT_SENT:-0}"
    now=$(_now_epoch)
    if ! _held_load "$kind"; then
        HP_SINCE=$now; HP_CMD="${3:-}"
        _held_save "$kind"
    elif [ "$origin" = "fresh" ] && [ "$HP_OVERDUE_NOTIFIED" -gt 0 ]; then
        # A new request on top of a record whose notice is already used up: open a new notice window
        # (clock to now, notice marks to 0). The pending command text stays as it was. A repeat of the
        # same request never gets here (_held_log_duplicate merges it before this function).
        HP_SINCE=$now; HP_OVERDUE_NOTIFIED=0; HP_NOTIFY_ATTEMPT=0
        _held_save "$kind"
        echo "[$(date)] [${kind^^}-RENOTIFY-WINDOW] agent=$AGENT_ID — new request on a pending record; notice window restarted" >&2
    fi
    held=$((now - HP_SINCE))

    if [ "$origin" = "held" ] && [ "$kind" = "clear" ] && _held_clear_obsolete; then
        echo "[$(date)] [CLEAR-DROP] agent=$AGENT_ID held=${held}s task=$HELD_OBSOLETE_TASK — the seat has started this task; the pending ${HP_CMD} is dropped, not sent" >&2
        _held_done "$kind"
        NEW_CONTEXT_SENT=1   # and the same batch asks for no context reset either
        return 2
    fi

    if [ "$origin" = "fresh" ]; then
        # Busy guard: /clear during active work destroys in-progress context.
        if [ "$kind" = "clear" ] && agent_is_busy_for_clear; then
            echo "[$(date)] [SKIP] Agent $AGENT_ID is busy — /clear (clear_command) deferred to next cycle" >&2
            echo "[$(date)] [CLEAR-DEFER] agent=$AGENT_ID — busy; /clear is kept as pending" >&2
            _held_overdue "$kind"
            return 1
        fi
    else
        # Wait quietly until the pane is really idle (the overdue notice covers a long wait)
        if agent_is_busy_for_clear || _dv_hold_keys || ! wk_pane_ready empty || ! _held_may_retry "$now"; then
            _held_overdue "$kind"
            return 1
        fi
        echo "[$(date)] [${kind^^}-RESEND] agent=$AGENT_ID held=${held}s — idle now; sending the pending ${HP_CMD}" >&2
        # A context reset sent before the agent got busy does not make this one a duplicate
        if [ "$kind" = "clear" ]; then NEW_CONTEXT_SENT=0; fi
    fi

    if [ "$origin" = "held" ]; then HELD_RESENDING=1; fi
    send_cli_command "$HP_CMD" || rc=$?
    HELD_RESENDING=0
    # Only the CLIs that mark their own new context leave it set; otherwise the batch mark is unchanged
    if [ "${NEW_CONTEXT_SENT:-0}" -eq 0 ]; then NEW_CONTEXT_SENT=$prev_context_sent; fi
    if [ "$rc" -eq 0 ] && [ "$SEND_BUSY_SKIPPED" = "1" ]; then rc=3; fi   # 3 = busy, nothing sent
    if [ "$rc" -eq 0 ]; then
        _held_done "$kind"
        return 0
    fi

    _held_load "$kind" || return 1
    # Keys went out (a resend presses at least C-c): do not repeat them on every cycle
    if [ "$rc" -ne 3 ] && { [ "$origin" = "held" ] || [ "$WK_KEYS_TYPED" = "1" ] || [ "${WK_CMD_HELD:-0}" = "1" ]; }; then
        HP_FAIL_AT=$now
        HP_RESIDUE=0
        if [ "${WK_CMD_HELD:-0}" = "1" ]; then HP_RESIDUE=1; fi
    fi
    if [ "$origin" = "fresh" ] || [ "$rc" -eq 3 ]; then
        echo "[$(date)] [${kind^^}-DEFER] agent=$AGENT_ID — not sent (rc=$rc); ${HP_CMD} is kept as pending" >&2
    else
        local told="notice already sent"
        if [ "$HP_FAIL_NOTIFIED" -eq 0 ]; then
            local why=""
            if [ "$HP_RESIDUE" -eq 1 ]; then why="入力の行に残りがあり、打たなかった(残りが消えれば送り直す)。"; fi
            if _held_notify "見張り役より: ${AGENT_ID} への保留の ${HP_CMD} の送り直しが失敗した(rc=${rc})。${why}保留は残し、後で送り直す。画面を読んで(読むだけ)確かめよ。"; then
                HP_FAIL_NOTIFIED=$now; told="notice sent"
            else
                told="notice failed"
            fi
        fi
        echo "[$(date)] [${kind^^}-RESEND-FAIL] agent=$AGENT_ID rc=$rc — resend failed, kept as pending; $told" >&2
    fi
    _held_save "$kind"
    _held_overdue "$kind"
    return 1
}

# _held_log_duplicate <1 = the first one went out> — a further clear_command of the same batch
_held_log_duplicate() {
    if [ "$1" -ne 1 ]; then
        echo "[$(date)] [SKIP] $AGENT_ID: duplicate clear_command merged into the pending one" >&2
        return 0
    fi
    case "$(get_effective_cli_type)" in
        codex)    echo "[$(date)] [SKIP] Codex /new already sent for $AGENT_ID — skipping duplicate clear_command" >&2 ;;
        opencode) echo "[$(date)] [SKIP] OpenCode /new already sent for $AGENT_ID — skipping duplicate clear_command" >&2 ;;
        *)        echo "[$(date)] [SKIP] $AGENT_ID: duplicate clear_command merged into the one just sent" >&2 ;;
    esac
}

# ─── Unreadable inbox: tell somebody instead of skipping every cycle in silence ───
# An inbox that does not parse hides every message in it. One notice per broken episode: for the
# shogun and the coordinator it goes to the phone, for any other agent to the coordinator's inbox (the
# phone when that write fails). A successful read closes the episode. A missing or unopenable file is
# not judged here. No wake-up is sent meanwhile: the unread count is unknown.
# State: ${BUSYGUARD_STATE_DIR}/<agent>.inbox_unreadable (survives a watcher restart).
INBOX_UNREADABLE_SETTLE_SEC=${INBOX_UNREADABLE_SETTLE_SEC:-2}
IB_NOTIFIED=0   # in-memory copy, so a state file that cannot be written does not repeat the notice

_ib_state_file() { echo "${BUSYGUARD_STATE_DIR}/${AGENT_ID}.inbox_unreadable"; }

# _ib_probe — read only. Prints "ok", "unknown" (could not be opened) or "broken <reason> <line|0>"
_ib_probe() {
    INBOX_PATH="$INBOX" "$SCRIPT_DIR/.venv/bin/python3" - 2>/dev/null << 'PY' || echo unknown
import os
import yaml

try:
    with open(os.environ.get("INBOX_PATH", ""), "r", encoding="utf-8") as f:
        data = yaml.safe_load(f) or {}
    if not isinstance(data, dict):
        print("broken NotAMapping 0")
    else:
        messages = data.get("messages") or []
        if not isinstance(messages, list):
            print("broken MessagesNotAList 0")
        elif not all(isinstance(m, dict) for m in messages):
            print("broken EntryNotAMapping 0")
        else:
            print("ok")
except OSError:
    print("unknown")
except Exception as e:
    mark = getattr(e, "problem_mark", None)
    print("broken %s %d" % (type(e).__name__, mark.line + 1 if mark else 0))
PY
}

# _ib_recovered — the inbox was read: close the episode, so the next breakage is reported again
_ib_recovered() {
    local f
    f=$(_ib_state_file)
    if [ "$IB_NOTIFIED" -eq 0 ] && [ ! -f "$f" ]; then return 0; fi
    IB_NOTIFIED=0
    if ! rm -f "$f" 2>/dev/null; then
        echo "[$(date)] [INBOX-STATE-FAIL] agent=$AGENT_ID — could not remove the unreadable-inbox state" >&2
    fi
    echo "[$(date)] [INBOX-READABLE] agent=$AGENT_ID — the inbox parses again" >&2
    return 0
}

_ib_save() {
    local f
    f=$(_ib_state_file)
    if mkdir -p "$BUSYGUARD_STATE_DIR" 2>/dev/null \
        && printf 'notified=%s\nattempt=%s\n' "$1" "$2" 2>/dev/null > "$f"; then
        return 0
    fi
    echo "[$(date)] [INBOX-STATE-FAIL] agent=$AGENT_ID — could not write the unreadable-inbox state" >&2
    return 0
}

# _ib_unreadable — called when a read failed. Reports once per episode; a notice that could not be
# delivered is tried again after BUSYGUARD_RETRY_SEC.
_ib_unreadable() {
    local f k v notified="$IB_NOTIFIED" attempt=0 now verdict reason line where text rc=0 via=""
    f=$(_ib_state_file)
    if [ -f "$f" ]; then
        while IFS='=' read -r k v; do
            case "$v" in ''|*[!0-9]*) continue ;; esac
            case "$k" in
                notified) if [ "$v" -eq 1 ]; then notified=1; fi ;;
                attempt) attempt=$v ;;
            esac
        done < "$f"
    fi
    if [ "$notified" -eq 1 ]; then return 0; fi
    now=$(_now_epoch)
    if [ "$attempt" -gt 0 ] && [ $((now - attempt)) -lt "$BUSYGUARD_RETRY_SEC" ]; then return 0; fi
    verdict=$(_ib_probe)
    [[ "$verdict" == broken* ]] || return 0
    # a writer may be in the middle of the file: look once more before telling anybody
    sleep "$INBOX_UNREADABLE_SETTLE_SEC"
    verdict=$(_ib_probe)
    [[ "$verdict" == broken* ]] || return 0
    read -r _ reason line <<< "$verdict"
    where="$reason"
    if [ "${line:-0}" -gt 0 ] 2>/dev/null; then where="${reason}・${line}行目"; fi
    text="queue/inbox/${AGENT_ID}.yaml が YAML として読めません(${where})。直るまで中の文は数えられず、起こしの合図も出ません。文を消さずに形を直してください(空の一覧は messages: の 1 行だけ)"

    if [ "$AGENT_ID" != "shogun" ] && [ "$AGENT_ID" != "karo" ]; then
        timeout 20 bash "${SCRIPT_DIR}/scripts/inbox_write.sh" karo "見張り役より: ${text}。この通知は既読にしてよい。" info inbox_watcher \
            --task_id="inboxunreadable_${AGENT_ID}" >/dev/null 2>&1 || rc=$?
        if [ "$rc" -eq 0 ]; then via=karo; fi
    fi
    if [ -z "$via" ]; then
        rc=0
        _bg_notify inbox_unreadable "🚨 ${text}" || rc=$?
        if [ "$rc" -eq 0 ]; then via=ntfy; fi
    fi

    if [ -n "$via" ]; then
        IB_NOTIFIED=1
        _ib_save 1 "$now"
        echo "[$(date)] [INBOX-UNREADABLE] agent=$AGENT_ID — reason=$reason line=${line:-0} told=$via" >&2
    else
        _ib_save 0 "$now"
        echo "[$(date)] [INBOX-UNREADABLE] agent=$AGENT_ID — reason=$reason line=${line:-0} told=nobody rc=$rc; retry in ${BUSYGUARD_RETRY_SEC}s" >&2
    fi
    return 0
}

# inbox_health_tick — for a watcher whose timeout cycle does not run process_unread (the shogun's)
inbox_health_tick() {
    case "$(_ib_probe)" in
        ok) _ib_recovered ;;
        broken*) _ib_unreadable ;;
    esac
    return 0
}

# ─── Process cycle ───
process_unread() {
    local trigger="${1:-event}"
    WK_CMD_HELD=0   # cmd_309 J-c: 見送りの印は周期ごとに戻す(この周期で立つのは wk_cmd_pre_check だけ)

    # summary-first: unread_count fast-path (Phase 2/3 optimization)
    # unread_count fast-path lets us skip expensive full reads when idle.
    local fast_info
    fast_info=$(get_unread_count_fast)
    local fast_err
    fast_err=$(json_is_error "$fast_info")
    local fast_count
    fast_count=$(echo "$fast_info" | "$SCRIPT_DIR/.venv/bin/python3" -c "
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
c = d.get('count')
print(c if c is not None else '')
" 2>/dev/null)

    # cmd_126 Part 1: fail-loud — a read/parse failure must never be treated
    # as unread=0. On failure, fast_count is empty (never "0"), so the
    # no_idle_full_read short-circuit below naturally falls through to the
    # full read (get_unread_info) instead of assuming "all read".
    if [ "$fast_err" != "0" ]; then
        echo "[$(date)] [ERROR] $AGENT_ID: get_unread_count_fast failed to read/parse inbox — NOT assuming unread=0, falling back to full read" >&2
    fi

    if [ "$fast_err" = "0" ] && no_idle_full_read "$trigger" && ! _held_any && [ "$fast_count" -eq 0 ] 2>/dev/null; then
        # no_idle_full_read guard: unread=0 and timeout path → no full inbox read
        _ib_recovered || true
        if [ "$FIRST_UNREAD_SEEN" -ne 0 ]; then
            echo "[$(date)] All messages read for $AGENT_ID — escalation reset (fast-path)" >&2
        fi
        FIRST_UNREAD_SEEN=0
        NEW_CONTEXT_SENT=0
        reset_nudge_throttle
        # cmd_231: 働き中の連続を数える(未読0の周期も観測する)
        busy_guard_tick 0 || true
        # Ensure idle flag exists (fast-path recovery)
        touch "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}" 2>/dev/null || true
        if ! agent_is_busy; then
            # Shogun: only clear input when pane is not active (Lord is away)
            if [ "$AGENT_ID" = "shogun" ] && pane_is_active; then
                : # Lord may be typing — skip C-u
            elif ! _wk_cleanup_needless; then
                # cmd_231 工程B: 入力欄の打ち残し掃除の C-u も、待機中のプロンプトと言い切れるときだけ
                wk_begin_seq "clear-input"
                wk_send_soft C-u || true
            fi
        fi
        return 0
    fi

    local info
    info=$(get_unread_info)
    local info_err
    info_err=$(json_is_error "$info")
    if [ "$info_err" != "0" ]; then
        # cmd_126 Part 1: fail-loud — do not perform escalation-reset or
        # idle-flag work on a failed read. Safe default: skip this cycle
        # (no destructive action either way) and retry on the next poll.
        echo "[$(date)] [ERROR] $AGENT_ID: get_unread_info failed to read/parse inbox — skipping this cycle (no escalation reset, unread NOT assumed 0)" >&2
        _ib_unreadable || true
        return 0
    fi
    _ib_recovered || true

    local read_bytes=0
    if [ -f "$INBOX" ]; then
        read_bytes=$(wc -c < "$INBOX" 2>/dev/null || echo 0)
    fi
    update_metrics "${read_bytes:-0}"

    # Handle special CLI commands first (/clear, /model)
    local specials
    specials=$(echo "$info" | "$SCRIPT_DIR/.venv/bin/python3" -c "
import sys, json
data = json.load(sys.stdin)
for s in data.get('specials', []):
    t = s.get('type', '')
    c = (s.get('content', '') or '').replace('\t', ' ').replace('\n', ' ').strip()
    print(f'{t}\t{c}')
" 2>/dev/null)

    local clear_seen=0
    local clear_sent=0  # tracks if /clear was actually sent (not just seen)
    local model_seen=0 residue_stop="" kind origin
    if [ -n "$specials" ]; then
        local msg_type msg_content cmd
        while IFS=$'\t' read -r msg_type msg_content; do
            [ -n "$msg_type" ] || continue
            kind=""
            if [ "$msg_type" = "clear_command" ]; then
                # Several clear requests are one pending command
                if [ "$clear_seen" -eq 1 ] && [ "$AGENT_ID" != "shogun" ]; then _held_log_duplicate "$clear_sent"; continue; fi
                clear_seen=1
                kind=clear
            fi
            cmd=$(normalize_special_command "$msg_type" "$msg_content")
            if [ -z "$cmd" ]; then
                if [ "$msg_type" = "model_switch" ]; then
                    _held_notify "見張り役より: ${AGENT_ID} 宛の model_switch の中身が不正ゆえ送れなかった。正しい /model の文で出し直せ。" || true
                fi
                continue
            fi
            if [ "$msg_type" = "model_switch" ]; then
                if [ "$model_seen" -eq 1 ] && [ "$AGENT_ID" != "shogun" ]; then
                    echo "[$(date)] [SKIP] $AGENT_ID: duplicate model_switch merged; only the latest one is sent" >&2
                    continue
                fi
                model_seen=1
                kind=model
            fi
            if [ -n "$kind" ] && [ "$AGENT_ID" != "shogun" ]; then
                if _held_send "$kind" fresh "$cmd" && [ "$kind" = "clear" ]; then clear_sent=1; fi
            else
                # cli_restart, and the shogun pane (CLI injection stays suppressed there)
                send_cli_command "$cmd" || true
            fi
            # A residue on the input line stopped this send: do not go on to the nudge, which would
            # erase the residue and send
            if [ "${WK_CMD_HELD:-0}" = "1" ]; then residue_stop="$cmd"; break; fi
        done <<< "$specials"
    fi

    # Commands left pending by earlier cycles (or by an earlier run of this watcher)
    if [ -z "$residue_stop" ] && [ "$AGENT_ID" != "shogun" ]; then
        for kind in clear model; do
            if [ "$kind" = "clear" ]; then origin=$clear_seen; else origin=$model_seen; fi
            if [ "$origin" -eq 1 ] || ! _held_exists "$kind"; then continue; fi
            # A pending /clear also stands in for the context reset of a new task
            if [ "$kind" = "clear" ]; then clear_seen=1; fi
            if _held_send "$kind" held && [ "$kind" = "clear" ]; then clear_sent=1; fi
            if [ "${WK_CMD_HELD:-0}" = "1" ]; then residue_stop="/$kind"; break; fi
        done
    fi
    if [ -n "$residue_stop" ]; then
        echo "[$(date)] [CMD-HELD] agent=$AGENT_ID — ${residue_stop%% *} を残りゆえ見送った周期。合図の口へ進まず戻る(次の周期で残りを読み直す)" >&2
        if [ "$clear_sent" -ne 1 ]; then return 0; fi
    fi

    # /clear は Codex で /new へ変換される。再起動直後の取りこぼし防止として
    # 追加 task_assigned を自動投入し、次サイクルで確実に wake-up 可能にする。
    # 案B+待機: Karo がタスク YAML を cancelled に更新するまでの猶予を確保してから
    # status チェックを行い、cancelled/idle の場合はスキップする。
    # clear_sent（実際に送信）のみauto-recoveryを起動。busy時スキップは対象外。
    if [ "$clear_sent" -eq 1 ]; then
        # cmd_542: the context is fresh now. Without this the recovery message below (task_assigned) asks for a
        # second /clear in the next cycle, typed onto the turn that has just started.
        NEW_CONTEXT_SENT=1
        # Wait for Karo to update task YAML status (cancellation race condition mitigation).
        # send_cli_command already slept 3s for /clear; add 5s more = ~8s total before check.
        sleep 5
        local recovery_id
        recovery_id=$(enqueue_recovery_task_assigned)
        if [[ "$recovery_id" == SKIP_CANCELLED:* ]]; then
            echo "[$(date)] [AUTO-RECOVERY] skipped for $AGENT_ID — task is ${recovery_id#SKIP_CANCELLED:} (not restarting)" >&2
        elif [ -n "$recovery_id" ] && [ "$recovery_id" != "SKIP_DUPLICATE" ] && [ "$recovery_id" != "ERROR" ]; then
            echo "[$(date)] [AUTO-RECOVERY] queued task_assigned for $AGENT_ID ($recovery_id)" >&2
        fi
        info=$(get_unread_info)
        local info_err2
        info_err2=$(json_is_error "$info")
        if [ "$info_err2" != "0" ]; then
            echo "[$(date)] [ERROR] $AGENT_ID: get_unread_info failed after /clear dispatch — skipping remainder of cycle (no escalation reset)" >&2
            return 0
        fi
    fi

    # A /clear went out but a later command met a residue: stop here, after the recovery message
    if [ -n "$residue_stop" ]; then return 0; fi

    # Send wake-up nudge for normal messages (with escalation)
    local normal_count
    normal_count=$(echo "$info" | "$SCRIPT_DIR/.venv/bin/python3" -c "import sys,json; print(json.load(sys.stdin).get('count',0))" 2>/dev/null)

    # cmd_231: 働き中の連続を観測し、目安を超えたら /clear せず殿へ知らせる(下の経路とは独立)
    busy_guard_tick "$normal_count" || true

    # Check if unread messages include task_assigned (for context reset)
    local has_task_assigned
    has_task_assigned=$(echo "$info" | "$SCRIPT_DIR/.venv/bin/python3" -c "import sys,json; print(1 if json.load(sys.stdin).get('has_task_assigned') else 0)" 2>/dev/null)

    [ "$has_task_assigned" = "1" ] || CTX_BUSY_SINCE=0

    if [ "$normal_count" -gt 0 ] 2>/dev/null; then
        local now
        now=$(_now_epoch)

        # When the agent is busy/thinking, do NOT escalate. Interrupting with Escape or /clear
        # can terminate the current thought. Also pause the escalation timer while busy so we
        # don't immediately jump to Phase 2/3 once it becomes idle.
        # Exception: shogun — ntfy must be delivered immediately.
        #
        # cmd_231 / 殿命S-19: 旧「stale busy recovery」(busyが5分続くと idle フラグを強制作成して
        # 下の nudge/escalation へ落とす)は撤去した。あれは『画面が働き中の足軽』を idle と見なし直し、
        # 続く Phase 3 で /clear を送って作業を壊した(2026-10-12 22:08・23:26 足軽1)。
        # 働き中のまま長く続くときは /clear せず、busy_guard_tick(上)が殿へ ntfy で知らせる。
        if agent_is_busy && [[ "$AGENT_ID" != "shogun" ]]; then
            local busy_cli
            busy_cli=$(get_effective_cli_type)
            # 段階の時計は働き中のあいだ止める(idleに戻った時点から数え直す)。
            FIRST_UNREAD_SEEN=$now
            _ch_long_live "$normal_count" "$now"   # cmd_542
            # cmd_542: a context reset is waiting from here on (see CTX_RESET_GIVE_UP_SEC)
            if [ "$has_task_assigned" = "1" ] && [ "$NEW_CONTEXT_SENT" -eq 0 ] && [ "$CTX_BUSY_SINCE" -eq 0 ]; then
                CTX_BUSY_SINCE=$now
            fi
            if [[ "$busy_cli" == "claude" ]]; then
                # Claude Code: Stop hook will catch unread messages when the agent's
                # turn ends. No nudge needed at all — just log and skip completely.
                echo "[$(date)] $normal_count unread for $AGENT_ID but agent is busy (claude) — Stop hook will deliver" >&2
            else
                # Codex/Copilot/Kimi/OpenCode: No Stop hook. Pause escalation timer while busy.
                echo "[$(date)] $normal_count unread for $AGENT_ID but agent is busy ($busy_cli) — pausing escalation timer" >&2
            fi
            return 0
        fi

        # A command that is still unsent goes first: a wake-up now would start the next task in the old
        # context (or on the old model), and the late command would then land in the middle of that work.
        # The Stop hook may still deliver; the overdue notice reports a long wait.
        if [ "$AGENT_ID" != "shogun" ] && _held_any; then
            FIRST_UNREAD_SEEN=$now  # the escalation clock does not run while waiting
            echo "[$(date)] [HELD-NUDGE-WAIT] agent=$AGENT_ID unread=$normal_count — a command is still pending; no wake-up or escalation this cycle" >&2
            return 0
        fi

        # ─── Context reset before new task ───
        # Send /new or /clear once when task_assigned is first detected,
        # to clear stale context from the previous task.
        # Skip if: (1) already sent this batch, (2) clear_command already handled above,
        #          (3) agent is shogun (human-controlled).
        if [ "$has_task_assigned" = "1" ] && [ "$NEW_CONTEXT_SENT" -eq 0 ] && [ "$clear_seen" -eq 0 ]; then
            # cmd_231: 働き中と見えるあいだは見送る(NEW_CONTEXT_SENT を立てず、idleになってから送る)
            if [ "$CTX_BUSY_SINCE" -gt 0 ] && [ "$((now - CTX_BUSY_SINCE))" -ge "$CTX_RESET_GIVE_UP_SEC" ]; then
                echo "[$(date)] [CTX-RESET-GIVEUP] agent=$AGENT_ID waited=$((now - CTX_BUSY_SINCE))s — the seat was busy too long; no context reset for this batch, nudge only" >&2
                NEW_CONTEXT_SENT=1
                CTX_BUSY_SINCE=0
            elif send_context_reset; then
                NEW_CONTEXT_SENT=1
                CTX_BUSY_SINCE=0
                LAST_ASSIGNMENT_TS=$(date +%s)
            fi
            # cmd_309 J-c: /clear を入力の行の残りゆえ見送った周期は、同じ周期に合図の口へ進まず戻る
            if [ "${WK_CMD_HELD:-0}" = "1" ]; then
                echo "[$(date)] [CMD-HELD] agent=$AGENT_ID — /clear を残りゆえ見送った周期。合図の口へ進まず戻る(次の周期で残りを読み直す)" >&2
                return 0
            fi
        fi

        # If startup prompt was just sent (Codex), skip follow-up nudge this cycle.
        # The prompt itself contains full recovery instructions (identify + read YAML + work).
        if [ "$STARTUP_PROMPT_SENT" -eq 1 ]; then
            STARTUP_PROMPT_SENT=0
            echo "[$(date)] [SKIP] Startup prompt just sent to $AGENT_ID — skipping nudge this cycle" >&2
            FIRST_UNREAD_SEEN=$now
            return 0
        fi

        # Track when we first saw unread messages
        if [ "$FIRST_UNREAD_SEEN" -eq 0 ]; then
            FIRST_UNREAD_SEEN=$now
        fi

        if [ "${ASW_DISABLE_ESCALATION:-0}" = "1" ]; then
            echo "[$(date)] $normal_count unread for $AGENT_ID (escalation disabled)" >&2
            if disable_normal_nudge; then
                echo "[$(date)] [SKIP] disable_normal_nudge=1, no normal nudge for $AGENT_ID" >&2
            else
                send_wakeup "$normal_count"
            fi
            return 0
        fi

        local age=$((now - FIRST_UNREAD_SEEN))

        # Assignment grace window (cmd_066): right after a nudge/task_assigned is
        # delivered, the PreToolUse hook needs a moment to fire and clear the idle
        # flag. Hold age at 0 during that lag so Phase1/2/3 doesn't misfire on an
        # agent that just started working.
        if [ "${LAST_ASSIGNMENT_TS:-0}" -gt 0 ] && \
           [ "$((now - LAST_ASSIGNMENT_TS))" -lt "$ASSIGNMENT_GRACE_SECONDS" ]; then
            age=0
        fi

        # CLI-aware escalation thresholds. Local LLMs (opencode) respond slowly;
        # the default 120s/240s windows misjudge active inference as unresponsive
        # and corrupt the TUI PTY with mid-render send-keys (setRawMode errno5).
        local phase1=$ESCALATE_PHASE1
        local phase2=$ESCALATE_PHASE2
        if [[ "$(get_effective_cli_type)" == "opencode" ]]; then
            phase1=${ESCALATE_PHASE1_OPENCODE:-600}
            phase2=${ESCALATE_PHASE2_OPENCODE:-900}
        fi

        if [ "$age" -lt "$phase1" ]; then
            # Phase 1 (0-2 min): Standard nudge
            echo "[$(date)] $normal_count unread for $AGENT_ID (${age}s)" >&2
            if disable_normal_nudge; then
                echo "[$(date)] [SKIP] disable_normal_nudge=1, deferring to escalation-only path" >&2
            else
                send_wakeup "$normal_count"
            fi
        elif [ "$age" -lt "$phase2" ]; then
            # Phase 2 (2-4 min): Escape + nudge
            echo "[$(date)] $normal_count unread for $AGENT_ID (${age}s — escalating: Escape+nudge)" >&2
            send_wakeup_with_escape "$normal_count"
        else
            # Phase 3 (4+ min): /clear (throttled to once per 5 min)
            # cmd_252: 未読が見張り役自身の『待機停滞の1段目』だけなら /clear しない。1段目は待機中の agent を
            # 起こすための促しで、読まれなかった(=動かぬ)のを理由に会話を消すのは意図に反する。再度 nudge するだけにし、
            # それでも動かぬときは2段目(殿への ntfy)が知らせる。
            if [ "$(_st_only_stall_notices "$info")" = "1" ]; then
                echo "[$(date)] [STALLED-TASK] phase3-withheld agent=$AGENT_ID unread=$normal_count age=${age}s — 未読は待機停滞の1段目のみ。/clear は送らず nudge し直す" >&2
                FIRST_UNREAD_SEEN=$now
                send_wakeup "$normal_count"
                return 0
            fi
            if [ "$LAST_CLEAR_TS" -lt "$((now - ESCALATE_COOLDOWN))" ]; then
                local effective_cli
                effective_cli=$(get_effective_cli_type)
                if [[ "$effective_cli" == "codex" ]]; then
                    # Codex /clear -> /new は会話を切ってしまうため、安全側に倒す。
                    echo "[$(date)] ESCALATION Phase 3: $AGENT_ID unresponsive for ${age}s, but cli=codex — skipping /clear." >&2
                    FIRST_UNREAD_SEEN=$now  # Reset timer (no destructive action)
                    send_wakeup "$normal_count"
                elif [ "$AGENT_ID" = "shogun" ] || [ "$AGENT_ID" = "karo" ] || [ "$AGENT_ID" = "gunshi" ]; then
                    # Command-layer agents (karo/gunshi/shogun): suppress /clear even in Phase 3
                    echo "[$(date)] [SKIP] ESCALATION Phase 3: $AGENT_ID suppressed (command-layer agent, ${age}s). Using Escape+nudge." >&2
                    FIRST_UNREAD_SEEN=$now  # Reset timer
                    send_wakeup_with_escape "$normal_count"
                else
                    # cmd_231 / 殿命S-19: 働き中と見えるなら /clear しない。何も記帳せず(時計も cooldown も
                    # 動かさず)次の周期で見直す。長く続けば busy_guard_tick が殿へ知らせる。
                    if agent_is_busy_for_clear; then
                        echo "[$(date)] [BUSY-GUARD] ESCALATION Phase 3 withheld for $AGENT_ID (${age}s): agent working — no /clear" >&2
                        _ch_long_live "$normal_count" "$now"   # cmd_542
                        return 0
                    fi
                    # cmd_542: while a working mark is there, no /clear; the plain nudge still goes (key gate applies)
                    if _ch_hold "$age" "$now"; then
                        echo "[$(date)] [CLEAR-HOLD] ESCALATION Phase 3 withheld for $AGENT_ID (${age}s): mark=$CH_MARK — no /clear" >&2
                        _ch_notice "$normal_count" "$age" || true
                        send_wakeup "$normal_count"
                        return 0
                    fi
                    echo "[$(date)] ESCALATION Phase 3: Agent $AGENT_ID unresponsive for ${age}s. Sending /clear." >&2
                    _wk_save_screen_copy || true   # read only: a copy of the screen the judgement is made on
                    # cmd_231 工程B: 画面が待機中のプロンプトと言い切れず見送られた(return 1)ときは、送った扱いにしない
                    # (時計も cooldown も動かさず、次の周期で見直す。長く続けば busy_guard_tick が殿へ知らせる)。
                    if send_cli_command "/clear" && [ "$SEND_BUSY_SKIPPED" != "1" ]; then
                        LAST_CLEAR_TS=$now
                        FIRST_UNREAD_SEEN=0  # Reset — will re-detect on next cycle
                        NEW_CONTEXT_SENT=1   # cmd_542: fresh context; the unread task must not ask for another /clear
                    fi
                fi
            else
                # Cooldown active — fall back to Escape+nudge
                echo "[$(date)] $normal_count unread for $AGENT_ID (${age}s — /clear cooldown, using Escape+nudge)" >&2
                send_wakeup_with_escape "$normal_count"
            fi
        fi
    else
        # No unread messages — reset escalation tracker
        if [ "$FIRST_UNREAD_SEEN" -ne 0 ]; then
            echo "[$(date)] All messages read for $AGENT_ID — escalation reset" >&2
        fi
        FIRST_UNREAD_SEEN=0
        NEW_CONTEXT_SENT=0
        reset_nudge_throttle
        # Ensure idle flag exists when all messages are read.
        # Recovers from stop_hook_inbox.sh flag loss during block cycles.
        touch "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}" 2>/dev/null || true
        # Clear stale nudge text from input field (Codex CLI prefills last input on idle).
        # Only send C-u when agent is idle — during Working it would be disruptive.
        if ! agent_is_busy; then
            # Shogun: only clear input when pane is not active (Lord is away)
            if [ "$AGENT_ID" = "shogun" ] && pane_is_active; then
                : # Lord may be typing — skip C-u
            elif ! _wk_cleanup_needless; then
                wk_begin_seq "clear-input"
                wk_send_soft C-u || true
            fi
        fi
    fi
}

process_unread_once() {
    process_unread "startup"
}

# ─── Startup: process any existing unread messages (skipped in testing mode) ───
if [ "${__INBOX_WATCHER_TESTING__:-}" != "1" ]; then
    process_unread_once
fi

# ─── Function definitions below are always loaded, even in testing mode ───
# (so they stay unit-testable via bats; only the main loop itself stays gated — see below)

# ─── Escalation threshold check (cmd_052d) ───
# Counts this agent's auto_heal events in logs/auto_heal_events.jsonl within the
# last AUTO_HEAL_ESCALATION_WINDOW_MIN minutes (the ts field is compared via
# python3 datetime, not date(1), since jsonl already carries ISO8601+offset).
# Prints one of: FIRE:<count> / COOLDOWN:<count> / BELOW:<count> / ERROR.
check_auto_heal_escalation() {
    local agent_id="$1"
    local jsonl="${SCRIPT_DIR}/logs/auto_heal_events.jsonl"
    [ -f "$jsonl" ] || { echo "BELOW:0"; return 0; }

    AGENT_ID_FOR_ESC="$agent_id" \
    WINDOW_MIN="$AUTO_HEAL_ESCALATION_WINDOW_MIN" \
    THRESHOLD="$AUTO_HEAL_ESCALATION_THRESHOLD" \
    COOLDOWN_MIN="$AUTO_HEAL_ESCALATION_COOLDOWN_MIN" \
    JSONL_PATH="$jsonl" \
    timeout 2 "$SCRIPT_DIR/.venv/bin/python3" -c "
import datetime, json, os

agent = os.environ['AGENT_ID_FOR_ESC']
window_min = float(os.environ['WINDOW_MIN'])
threshold = int(os.environ['THRESHOLD'])
cooldown_min = float(os.environ['COOLDOWN_MIN'])
path = os.environ['JSONL_PATH']

now = datetime.datetime.now().astimezone()
window_start = now - datetime.timedelta(minutes=window_min)
cooldown_start = now - datetime.timedelta(minutes=cooldown_min)

heal_count = 0
last_escalation_ts = None
try:
    with open(path, encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rec = json.loads(line)
            except Exception:
                continue
            if rec.get('agent') != agent:
                continue
            ts_raw = rec.get('ts')
            if not ts_raw:
                continue
            try:
                ts = datetime.datetime.fromisoformat(ts_raw)
            except Exception:
                continue
            if rec.get('event') == 'auto_heal' and ts >= window_start:
                heal_count += 1
            elif rec.get('event') == 'auto_heal_escalated':
                if last_escalation_ts is None or ts > last_escalation_ts:
                    last_escalation_ts = ts
except Exception:
    print('ERROR')
    raise SystemExit

if heal_count < threshold:
    print(f'BELOW:{heal_count}')
elif last_escalation_ts is not None and last_escalation_ts >= cooldown_start:
    print(f'COOLDOWN:{heal_count}')
else:
    print(f'FIRE:{heal_count}')
" 2>/dev/null || echo "ERROR"
}

# ─── Auto-heal watchdog ───
# If the CLI's TUI process has crashed, the pane drops back to a bare login
# shell. Detect that (requiring 2 consecutive observations to avoid catching the
# brief shell window during a normal switch_cli relaunch) and revive the agent.
check_and_heal_dead_cli() {
    [ "${ASW_AUTO_HEAL:-1}" = "1" ] || return 0
    [ -f "${SCRIPT_DIR}/logs/auto_heal_paused/${AGENT_ID}" ] && return 0

    local pane_cmd
    pane_cmd=$(timeout 2 tmux display-message -t "$PANE_TARGET" -p '#{pane_current_command}' 2>/dev/null || echo "")

    case "$pane_cmd" in
        bash|sh|zsh|fish|-bash|-sh|-zsh)
            DEAD_CLI_STREAK=$((DEAD_CLI_STREAK + 1))
            ;;
        *)
            DEAD_CLI_STREAK=0
            return 0
            ;;
    esac

    # Require 2 consecutive dead detections (~30-60s of confirmed shell) before acting.
    [ "$DEAD_CLI_STREAK" -ge 2 ] || return 0

    local now
    now=$(date +%s)
    if [ "$LAST_HEAL_TS" -gt "$((now - HEAL_COOLDOWN_SEC))" ]; then
        return 0  # cooldown active — relaunch already in progress
    fi

    local configured_cli
    configured_cli=$(get_effective_cli_type)
    echo "[$(date)] [AUTO-HEAL] $AGENT_ID CLI ($configured_cli) appears dead (pane_cmd=$pane_cmd, streak=$DEAD_CLI_STREAK). Relaunching via switch_cli.sh." >&2
    local heal_event_ts
    heal_event_ts=$(date +%Y-%m-%dT%H:%M:%S%:z)
    mkdir -p "${SCRIPT_DIR}/logs" 2>/dev/null || true

    # ─── Root cause snapshot (cmd_052c) ───
    # Collected here — the last moment before switch_cli.sh overwrites the pane
    # by relaunching the CLI. All sub-commands are timeout-guarded (2s) so this
    # never delays revival.
    local rc_pane_tail rc_pane_tail_40 rc_errno5_found rc_pane_size
    local rc_backend_alive rc_backend_method rc_snapshot_json

    rc_pane_tail=$(timeout 2 tmux capture-pane -t "$PANE_TARGET" -p -S -200 2>/dev/null || echo "")
    rc_pane_tail_40=$(printf '%s' "$rc_pane_tail" | tail -n 40)

    if printf '%s' "$rc_pane_tail" | grep -aEq 'setRawMode|errno[ :]?5|EIO|ENOTTY'; then
        rc_errno5_found=true
    else
        rc_errno5_found=false
    fi

    rc_pane_size=$(timeout 2 tmux display-message -t "$PANE_TARGET" -p '#{pane_width}x#{pane_height}' 2>/dev/null || echo "unknown")

    # Backend health check: connection reachability only (curl "000" = unreachable).
    # A non-"000" HTTP code (even 401/404) means the backend process is up.
    case "$AGENT_ID" in
        ashigaru3)
            rc_backend_method="curl openrouter models endpoint (2s timeout)"
            local rc_http_code
            rc_http_code=$(timeout 2 curl -s -o /dev/null -w '%{http_code}' https://openrouter.ai/api/v1/models 2>/dev/null || echo "000")
            [ -n "$rc_http_code" ] && [ "$rc_http_code" != "000" ] && rc_backend_alive=true || rc_backend_alive=false
            ;;
        ashigaru4)
            rc_backend_method="curl ollama tags endpoint (2s timeout)"
            local rc_http_code
            rc_http_code=$(timeout 2 curl -s -o /dev/null -w '%{http_code}' http://localhost:11434/api/tags 2>/dev/null || echo "000")
            [ -n "$rc_http_code" ] && [ "$rc_http_code" != "000" ] && rc_backend_alive=true || rc_backend_alive=false
            ;;
        *)
            rc_backend_method="n/a (Claude-family agent, not applicable)"
            rc_backend_alive="not_applicable"
            ;;
    esac

    # JSON escaping (jq非依存): python3 json.dumps()に一任し、制御文字含む全エッジケースをカバーする。
    local rc_pane_tail_escaped
    rc_pane_tail_escaped=$(printf '%s' "$rc_pane_tail_40" | "$SCRIPT_DIR/.venv/bin/python3" -c \
        "import json,sys; print(json.dumps(sys.stdin.read())[1:-1])")

    local rc_backend_alive_json
    if [ "$rc_backend_alive" = "true" ] || [ "$rc_backend_alive" = "false" ]; then
        rc_backend_alive_json="$rc_backend_alive"
    else
        rc_backend_alive_json="\"$rc_backend_alive\""
    fi

    rc_snapshot_json=$(printf '"root_cause_snapshot":{"pane_tail_last_40":"%s","errno5_signature_found":%s,"pane_size":"%s","backend_alive":%s,"backend_check_method":"%s"}' \
        "$rc_pane_tail_escaped" "$rc_errno5_found" "$rc_pane_size" "$rc_backend_alive_json" "$rc_backend_method")

    printf '{"ts":"%s","agent":"%s","event":"auto_heal","cli":"%s","pane_cmd_before":"%s","cooldown_sec":%s,%s}\n' \
        "$heal_event_ts" "$AGENT_ID" "$configured_cli" "$pane_cmd" "$HEAL_COOLDOWN_SEC" "$rc_snapshot_json" \
        >> "${SCRIPT_DIR}/logs/auto_heal_events.jsonl" 2>/dev/null || true

    # ─── Escalation ntfy + auto-heal pause (cmd_052d / cmd_069) ───
    # Runs BEFORE the relaunch below: switch_cli.sh's inbox_watcher restart
    # (Step 7 pkill) self-terminates this very watcher process, so anything
    # placed after the switch_cli.sh call never executes. This block — ntfy,
    # jsonl logging, and pause-marker creation — must land on disk first.
    # silent_heal_enabled=false → skip entirely, preserving pre-052d silent behavior.
    if [ "${AUTO_HEAL_SILENT_ENABLED}" = "true" ]; then
        local esc_result
        esc_result=$(check_auto_heal_escalation "$AGENT_ID")
        case "$esc_result" in
            FIRE:*)
                local esc_count="${esc_result#FIRE:}"
                echo "[$(date)] [AUTO-HEAL-ESCALATION] $AGENT_ID reached ${esc_count} auto_heal(s) within ${AUTO_HEAL_ESCALATION_WINDOW_MIN}min — firing ntfy." >&2
                bash "${SCRIPT_DIR}/scripts/ntfy.sh" "🚨 auto_heal閾値到達: ${AGENT_ID}が${AUTO_HEAL_ESCALATION_WINDOW_MIN}分内${esc_count}回蘇生。以後のauto-healを一時停止した" >&2 || true
                local esc_ts
                esc_ts=$(date +%Y-%m-%dT%H:%M:%S%:z)
                printf '{"ts":"%s","agent":"%s","event":"auto_heal_escalated","window_minutes":%s,"count":%s}\n' \
                    "$esc_ts" "$AGENT_ID" "$AUTO_HEAL_ESCALATION_WINDOW_MIN" "$esc_count" \
                    >> "${SCRIPT_DIR}/logs/auto_heal_events.jsonl" 2>/dev/null || true
                mkdir -p "${SCRIPT_DIR}/logs/auto_heal_paused" 2>/dev/null || true
                touch "${SCRIPT_DIR}/logs/auto_heal_paused/${AGENT_ID}" 2>/dev/null || true
                printf '{"ts":"%s","agent":"%s","event":"auto_heal_paused","reason":"escalation_threshold_reached","count":%s,"window_minutes":%s}\n' \
                    "$esc_ts" "$AGENT_ID" "$esc_count" "$AUTO_HEAL_ESCALATION_WINDOW_MIN" \
                    >> "${SCRIPT_DIR}/logs/auto_heal_events.jsonl" 2>/dev/null || true
                ;;
            COOLDOWN:*)
                echo "[$(date)] [AUTO-HEAL-ESCALATION] $AGENT_ID over threshold but cooldown active — skipping ntfy." >&2
                ;;
            BELOW:*) ;;  # under threshold — no-op
            *)
                echo "[$(date)] WARNING: check_auto_heal_escalation failed for $AGENT_ID (result=$esc_result)" >&2
                ;;
        esac
    fi

    LAST_HEAL_TS=$now
    DEAD_CLI_STREAK=0
    bash "${SCRIPT_DIR}/scripts/switch_cli.sh" "$AGENT_ID" 2>&1 8>&- | while IFS= read -r line; do
        echo "[$(date)] [switch_cli] $line" >&2
    done
    return 0
}

# ─── Main loop: event-driven via inotifywait (skipped in testing mode) ───
if [ "${__INBOX_WATCHER_TESTING__:-}" != "1" ]; then
# Timeout 30s: WSL2 /mnt/c/ can miss inotify events.
# Shorter timeout = faster escalation retry for stuck agents.
INOTIFY_TIMEOUT="${INOTIFY_TIMEOUT:-30}"

# cmd_449 直し1: 起動の直後・最初の周期の前に、起き直しか(前の process が動いておった刻から 300 秒超か)を 1 度だけ判じる
_resume_probe "$(_now_epoch)" || true

while true; do
    # Block until file is modified OR timeout
    # Backend-specific file watching: inotifywait (Linux) or fswatch (macOS)
    set +e
    if [ "${WATCH_BACKEND:-inotifywait}" = "fswatch" ]; then
        # macOS: fswatch -1 exits after one event. Use timeout for safety net.
        # gtimeout (from coreutils) or perl fallback for macOS timeout
        if command -v gtimeout &>/dev/null; then
            gtimeout "$INOTIFY_TIMEOUT" fswatch -1 --event Updated --event Renamed "$INBOX" 2>/dev/null 8>&-
            rc=$?
            # gtimeout returns 124 on timeout
            if [ "$rc" -eq 124 ]; then rc=2; else rc=0; fi
        else
            # Fallback: use background fswatch + sleep timeout
            fswatch -1 --event Updated --event Renamed "$INBOX" &>/dev/null 8>&- &
            FSWATCH_PID=$!
            WAITED=0
            while [ "$WAITED" -lt "$INOTIFY_TIMEOUT" ] && kill -0 "$FSWATCH_PID" 2>/dev/null; do
                sleep 2
                WAITED=$((WAITED + 1))
            done
            if kill -0 "$FSWATCH_PID" 2>/dev/null; then
                kill "$FSWATCH_PID" 2>/dev/null
                wait "$FSWATCH_PID" 2>/dev/null
                rc=2  # timeout
            else
                wait "$FSWATCH_PID" 2>/dev/null
                rc=0  # event
            fi
        fi
    else
        # Linux: inotifywait (original behavior)
        inotifywait -q -t "$INOTIFY_TIMEOUT" -e modify -e close_write "$INBOX" 2>/dev/null 8>&-
        rc=$?
    fi
    set -e

    # rc=0: event fired (instant delivery)
    # rc=1: watch invalidated — Claude Code uses atomic write (tmp+rename),
    #        which replaces the inode. inotifywait sees DELETE_SELF → rc=1.
    #        File still exists with new inode. Treat as event, re-watch next loop.
    # rc=2: timeout (30s safety net for WSL2 inotify gaps / macOS fswatch timeout)
    # All cases: check for unread, then loop back (re-watches new inode)
    sleep 0.3

    if [ "$rc" -eq 2 ]; then
        check_and_heal_dead_cli
        # cmd_274: 殿への報告(lord_reports)の合図・30分の fail-loud。将軍かつ flag on のときだけ中で動く(既定 off)
        lord_reports_tick || true
        # cmd_321: 将軍の受信箱の記録(常に)・数え直し・30分の知らせ(flag on のときだけ)。将軍だけ。process_unread には入らぬ
        shogun_inbox_guard_tick tick || true
        if [ "${ASW_PROCESS_TIMEOUT:-1}" = "1" ]; then
            process_unread "timeout"
        else
            # no unread processing on this cycle, but an unreadable inbox must still be reported
            inbox_health_tick || true
        fi
    else
        # cmd_321: 受信箱の変更の事象ごとの記録だけ(数え直し・知らせは timeout の周期でだけ)
        shogun_inbox_guard_tick event || true
        process_unread "event"
    fi
done

fi  # end testing guard

# Source shared agent status library outside the testing guard so that
# agent_is_busy_check() is available in test mode too.
# In normal mode it was already sourced above; double-sourcing is harmless.
_agent_status_lib="${SCRIPT_DIR}/lib/agent_status.sh"
if [ -f "$_agent_status_lib" ] && ! type agent_is_busy_check &>/dev/null; then
    source "$_agent_status_lib"
fi
