#!/usr/bin/env bash
# PreToolUse hook: git push機械ブロック (cmd_159)
#
# `git push` をPreToolUseでdenyし、フック自身のプロセス環境に
# `PUSH_APPROVED=1` が立っている場合**のみ**通す(殿がセッション起動時・
# シェルで設定する)。コマンド文字列に前置した`PUSH_APPROVED=1 git push`や
# 旧方式の`PUSH_APPROVED_ID=P-nn`接頭辞では通らない(エージェント自身が
# 承認を自己発行できないようにするため)。承認台帳(decisions_journal.md)への
# 依存は持たない(cmd_210で除去)。環境変数が無い・値が"1"以外は必ずdeny側へ
# 倒す(judgment_model原則2: 破壊的操作はunknown時に保留)。
#
# 🔴適用範囲の限界: 本フックが検査するのはBashツール経由のトップレベル
# コマンド文字列のみである。scripts/*.sh内部から呼ばれる`git push`
# (例: 将来的な自動化スクリプトが内部でpushする場合)は検査対象外
# (gunshi_audit_144議題1・CLAUDE.md D006注記と同型の限界)。
# 「pushは機械的に不可能になった」という意味ではない。
# 検出は文字列照合であり、bash -c で包む・スクリプト経由等で迂回できる。止めるのは
# 『うっかり』であり、境界は GitHub 側(Rulesets)と資格情報の分離が担う(journal S-13)。
# 大域オプション(-C/-c/--no-pager/--git-dir 等)を挟んだ形は検出する(cmd_218)。
#
# 🔴D003との関係: `--force`/`-f`付きpushは既に`.claude/settings.json`の
# 静的permission deny(`Bash(git push --force*)`・`Bash(git push -f *)`)で
# 別レイヤーとして塞がれている。本フックはforce系の再実装を行わず、
# force無しの通常pushを`PUSH_APPROVED=1`環境変数経由でのみ通す機構にとどめる
# (D003の迂回路を新設しない)。
#
# Exception for this base repository (features.git_push_self_allow: off|on, default off):
# when on, exactly one command form that pushes the base's main to the registry entry carrying
# push_via_app: true passes (conditions: see self_push_allowed below). scripts/self_push.sh
# reads the same flag; its own internal `git push` is not inspected by this hook (limit above).
#
# features.git_push_block_enabled は off|observe|enforce の3値
# (pretooluse_yaml_guard.shと同方針):
#   off      … 完全無効化(早期リターン、python起動なし)
#   observe … 検証は完全実行するがdenyせず、WOULD-DENYをlogs/へ記録して通す
#   enforce … 未承認push(環境変数PUSH_APPROVED=1なし)を実際にdeny
# 設定が読めぬ・旗が読み違いの時の倒れ方(features.git_push_fail_mode: open|closed):
#   設定ファイルが無い・読めぬ・通常のファイルでない
#       … fail_mode の指定に関わらず closed。enforce となり、git push に見える呼びを止める
#   設定は読め、fail_mode が closed で、上の旗が欠落・空・未知値
#       … enforce に倒す(明示の off だけは off のまま)
#   設定は読め、fail_mode が closed でない(欠落・open・打ち違い)で、上の旗が欠落・空・未知値
#       … off
# closed の時は、内側の失敗(pythonの異常終了・時間切れ)でも git push に見える呼びを止める。
# git push に見えぬ呼びは、どの場合も止めない。内側の失敗の時の「見える」は呼びの字面だけの
# 照合ゆえ、引用の中に git push と書いた呼びも止まる。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETTINGS="${GIT_PUSH_BLOCK_SETTINGS:-$SCRIPT_DIR/config/settings.yaml}"
PYTHON_BIN="${GIT_PUSH_BLOCK_PYTHON:-$SCRIPT_DIR/.venv/bin/python3}"
NTFY_SCRIPT="${GIT_PUSH_BLOCK_NTFY_SCRIPT:-$SCRIPT_DIR/scripts/ntfy.sh}"
LOG_FILE="${GIT_PUSH_BLOCK_LOG:-$SCRIPT_DIR/logs/git_push_block.log}"

# ─── 反復DENY警報 (pretooluse_yaml_guard.sh check_repeated_deny_alert()の
# 一般化流用) ───
# git pushには「同一ファイル」という対象概念が無いため、判定軸を
# 「直近600秒間の実DENY総数」という汎用カウンタへ一般化する。3件以上で
# ntfy警報(10分に1回まで抑制)。
check_repeated_deny_alert() {
    local now_epoch window_start count ts ts_epoch
    now_epoch=$(date +%s)
    window_start=$((now_epoch - 600))
    count=0
    while IFS= read -r ts; do
        ts_epoch=$(date -d "$ts" +%s 2>/dev/null) || continue
        [ "$ts_epoch" -ge "$window_start" ] && count=$((count + 1))
    done < <(grep -F -- " DENY " "$LOG_FILE" 2>/dev/null | sed -E 's/^\[([^]]+)\].*/\1/')

    if [ "$count" -ge 3 ]; then
        local marker="${LOG_FILE}.repeated_deny_alert"
        local last_alert=0
        [ -f "$marker" ] && last_alert="$(cat "$marker" 2>/dev/null || echo 0)"
        case "$last_alert" in ''|*[!0-9]*) last_alert=0 ;; esac
        if [ $((now_epoch - last_alert)) -ge 600 ]; then
            echo "$now_epoch" > "$marker" 2>/dev/null || true
            (bash "$NTFY_SCRIPT" "🔁 pretooluse_git_push_block.sh: 直近10分で実DENYが${count}件 — 未承認push試行の反復の可能性" >/dev/null 2>&1 &) || true
        fi
    fi
}

INPUT="$(cat)"

# ─── 早期リターン1: feature flag (grep-based, python起動なし) ───
RAW_LINE=$(grep -E '^[[:space:]]*git_push_block_enabled:' "$SETTINGS" 2>/dev/null | head -1)
RAW_VALUE=$(printf '%s' "$RAW_LINE" | sed -E \
    -e 's/^[[:space:]]*git_push_block_enabled:[[:space:]]*//' \
    -e 's/[[:space:]]*#.*$//' \
    -e 's/[[:space:]]*$//' \
    -e 's/^"(.*)"$/\1/' \
    -e "s/^'(.*)'\$/\1/")

case "$RAW_VALUE" in
    enforce) MODE="enforce" ;;
    observe) MODE="observe" ;;
    *) MODE="off" ;;  # off/空/未知値はすべてfail-safeでoff
esac

# cmd_334 件K 案Q: 新しい2つの旗(どちらも既定は現行と同じ挙動)。
#   git_push_factory_allow: off|on     … on の時だけ「ファクトリーの作業場所からの
#                                         ctr-* ブランチの push」を通す(既定 off)
#   git_push_fail_mode:     open|closed … closed の時、hook 内側の失敗や旗の読み違いで
#                                         『git push に見える呼び』を通さず止める(既定 open)
read_flag() {
    grep -E "^[[:space:]]*$1:" "$SETTINGS" 2>/dev/null | head -1 | sed -E \
        -e "s/^[[:space:]]*$1:[[:space:]]*//" \
        -e 's/[[:space:]]*#.*$//' -e 's/[[:space:]]*$//' \
        -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\1/"
}
FAIL_MODE="open"
[ "$(read_flag git_push_fail_mode)" = "closed" ] && FAIL_MODE="closed"
# 設定ファイルそのものが読めない時(無い・読む権限が無い・通常のファイルでない)は、旗も読めぬ。
# 異常とみなして closed に倒す。
{ [ -f "$SETTINGS" ] && [ -r "$SETTINGS" ]; } || FAIL_MODE="closed"
FACTORY_ALLOW="off"
[ "$(read_flag git_push_factory_allow)" = "on" ] && FACTORY_ALLOW="on"
SELF_ALLOW="off"
[ "$(read_flag git_push_self_allow)" = "on" ] && SELF_ALLOW="on"
REGISTRY="${GIT_PUSH_BLOCK_REGISTRY:-$SCRIPT_DIR/config/projects.yaml}"
FACTORY_ROOT="${GIT_PUSH_BLOCK_FACTORY_ROOT:-/home/nishikawa/worktrees}"
# closed の時は、明示の `off` 以外(旗の欠落・空・打ち間違い・設定ファイルの欠落)を enforce に
# 倒す。止めるのは push に見える呼びだけ(下の早期リターン3が bash だけで先に通すため、
# push を含まぬ Bash には何も起きない)。
if [ "$FAIL_MODE" = "closed" ] && [ "$MODE" = "off" ] && [ "$RAW_VALUE" != "off" ]; then
    MODE="enforce"
fi

if [ "$MODE" = "off" ]; then
    echo "[$(date -Iseconds)] OFF mode=off" >> "$LOG_FILE" 2>/dev/null || true
    exit 0
fi

# ─── 早期リターン2: tool_nameの軽量抽出(python起動なし) ───
TOOL_NAME=$(printf '%s' "$INPUT" | grep -oE '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed -E 's/^"tool_name"[[:space:]]*:[[:space:]]*"(.*)"$/\1/')

SESSION_ID=$(printf '%s' "$INPUT" | grep -oE '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed -E 's/^"session_id"[[:space:]]*:[[:space:]]*"(.*)"$/\1/')
SESSION_ID="${SESSION_ID:-unknown}"

if [ "$TOOL_NAME" != "Bash" ]; then
    exit 0
fi

# ─── 早期リターン3: "push"文字列を含まないBashコマンドは即通過(python起動
# なし・yaml_guard.shの対象パスフィルタと同様の性能最適化)。最終判定は
# python側の正規なJSONパース+正規表現マッチで行うため、ここでの粗い
# フィルタが誤って対象を除外しても実害は無い(pushという文字列を含まない
# コマンドに`git push`は含まれ得ない)。
case "$INPUT" in
    *push*) ;;
    *) exit 0 ;;
esac

mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true

# ─── ここから先はcommandのフルJSONパース+検出+承認判定(pythonを起動) ───
read -r -d '' PYCODE <<'PYEOF' || true
import json
import os
import re
import subprocess
import sys


def fail_open(msg):
    print(msg, file=sys.stderr)
    sys.exit(1)


# cmd_194 工程6'(a): mask_quoted_nonexec_stringsはpretooluse_reversibility_
# check.shと共有するためlib/quote_masking.pyへ抽出した(lib/evidence_checks.py
# と同型、二重実装を避ける)。
sys.path.insert(0, "__LIB_DIR__")
try:
    from quote_masking import mask_quoted_nonexec_strings
except Exception as e:
    fail_open(f"failed to import quote_masking module: {type(e).__name__}: {e}")


try:
    payload = json.load(sys.stdin)
except Exception as e:
    fail_open(f"failed to parse hook stdin JSON: {type(e).__name__}: {e}")

tool_name = payload.get("tool_name")
tool_input = payload.get("tool_input") or {}

if tool_name != "Bash":
    sys.exit(0)

command = tool_input.get("command") or ""

# ─── heredoc本体マスキング(cmd_181-A): heredocの受け側コマンドが
# `bash`/`sh`/`zsh`等のシェル実行系でない場合(`cat`/`tee`/リダイレクト等)、
# heredoc本体は実行されない単なるデータである。そこに「git push」という
# 文字列が(バッククォートによるMarkdown引用等の形で)リテラルに現れても、
# 下記SPLIT_REがバッククォートを分割境界として扱うため誤って独立断片化され
# 実コマンドと誤認DENYされる(実例: cmd_180下達コマンドの
# `` `git push --force`はD003で絶対禁止 `` というheredoc内の地の文)。
# 受け側がシェル実行系の場合(`bash <<'EOF' ... EOF`)はheredoc本体が実際に
# 実行されるため、その場合は本体を保持しマスクしない。
HEREDOC_START_RE = re.compile(r"<<(-|~)?[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")
SHELL_EXEC_BASENAMES = {"bash", "sh", "zsh", "dash", "ksh", "eval"}
CMD_BOUNDARY_RE = re.compile(r"[;\n]|&&|\|\|?")


def mask_non_shell_heredoc_bodies(cmd):
    out = []
    pos = 0
    search_start = 0
    while True:
        m = HEREDOC_START_RE.search(cmd, search_start)
        if m is None:
            out.append(cmd[pos:])
            break
        prefix = cmd[pos:m.start()]
        segs = CMD_BOUNDARY_RE.split(prefix)
        words = segs[-1].strip().split()
        sink = words[0].rsplit("/", 1)[-1] if words else ""
        delim = m.group(3)
        strip_tabs = m.group(1) == "-"
        nl = cmd.find("\n", m.end())
        if nl == -1:
            out.append(cmd[pos:])
            break
        body_start = nl + 1
        term_pattern = (r"^\t*" if strip_tabs else r"^") + re.escape(delim) + r"[ \t]*$"
        term_m = re.compile(term_pattern, re.MULTILINE).search(cmd, body_start)
        if term_m is None:
            out.append(cmd[pos:])
            break
        body_end = term_m.start()
        out.append(cmd[pos:body_start])
        if sink not in SHELL_EXEC_BASENAMES:
            out.append("\n" * cmd.count("\n", body_start, body_end))
        else:
            out.append(cmd[body_start:body_end])
        pos = body_end
        search_start = term_m.end()
    return "".join(out)


command_for_detection = mask_non_shell_heredoc_bodies(command)

# ─── 引用符内非実行文字列マスキング(cmd_194 工程5、工程6'(a)でlib/
# quote_masking.pyへ抽出): heredocマスキングでは救えない偽陽性(`bash
# scripts/inbox_write.sh <agent> "地の文にgit pushという語句を含む
# メッセージ"`等、実行されないただの引数文字列内のリテラル「git push」)を、
# 実行される経路(bash -c/sh -c/evalの引数)は保護したまま是正する。既存の
# mask_non_shell_heredoc_bodies・後続のsplit+GIT_PUSH_RE検出ロジックは
# 一切変更しない(本ブロックはその間に追加する専用ステップ)。実装は
# scripts/pretooluse_reversibility_check.shと共有するためlib/quote_
# masking.pyへ抽出した(import箇所は本ファイル冒頭)。挙動は抽出前と不変。
command_for_detection = mask_quoted_nonexec_strings(command_for_detection)

# ─── 複合コマンド分割(pretooluse_reversibility_check.shの_DANGER_CHARS_RE型
# 分割ロジックを一般化): 改行・`;`・`&&`・`||`・コマンド置換($( ) とバック
# クォート)の境界で分割し、各断片に対し\bgit\s+push\bを適用する。分割自体は
# 単純な字句分割であり、クォート内文字列の除外等の高度な構文解析は行わない
# (既存reversibility_check.shと同水準、過剰な精緻化はscope超過と判断)。
SPLIT_RE = re.compile(r"\n|;|&&|\|\||\$\(|\)|`")
segments = SPLIT_RE.split(command_for_detection)

# git の大域オプション(-C <dir> / -c <k=v> / --no-pager / --git-dir=... 等)を挟んだ
# 送信も検出する(2026-10-11 実測で旧正規表現 \bgit\s+push\b は素通しだった)。
GIT_PUSH_RE = re.compile(
    r"\bgit(?:\s+(?:-[Cc]\s*\S+|--[A-Za-z][\w-]*(?:=\S+)?|-[pPh]))*\s+push\b"
)

if not any(GIT_PUSH_RE.search(seg) for seg in segments):
    sys.exit(0)

# ─── ファクトリー通し条件(cmd_334 件K 案Q) ───
# 通すのは次を『すべて』満たす呼びだけ。1つでも欠ける・読めない・例外が出れば通さない
# (下の deny へ落ちる=fail-closed)。
#  (1) 呼び全体が `git [-C <dir>] push [-u] origin ctr-<N>-<名>` の1文だけ(&& ; | $ " 等を含めば不一致)
#  (2) 実効の作業場所(-C の dir、無ければ payload の cwd)の git toplevel が
#      <FACTORY_ROOT>/<repo>/ctr-<N> であり、ブランチ名が ctr-<N>-… で今の HEAD と一致
#  (3) その repo の push 先(`git remote get-url --push --all origin`)がちょうど1つで、登録簿の
#      factory: true の project の remote(HTTPS)とちょうど1件一致し、URL の repo 名が <repo> と一致
#  (4) 将軍の本陣 repo(SCRIPT_DIR の .git)は、登録簿に何と書いてあっても通さない
#  (5) 実効の credential.helper の並びが、最後の空値(並びの消去)の後に shogun-factory の helper 1つだけ
#  (6) 実効の設定(system/global/local/worktree/include の全層)に、push の行き先を替え得る
#      remote.origin.push・branch.<今の枝>.pushRemote・remote.pushDefault・push.default が1つも無い
#      (値は問わない。在るだけで通さない)
# 時間の上限: git の呼び1回は _git の timeout、python 全体は下の `timeout` が切る。呼びの合計は
# 全体の上限を超え得る。超えた時は内側の失敗となり、closed なら止まり、open なら通る。
FACTORY_PUSH_RE = re.compile(
    r"git(?:\s+-C\s+(?P<dir>[A-Za-z0-9_./-]+))?\s+push"
    r"(?:\s+(?:-u|--set-upstream))?\s+origin\s+(?P<br>ctr-[0-9]+-[a-z0-9][a-z0-9-]*)"
)


def _git(top, *args):
    r = subprocess.run(
        ["git", "-C", top, *args], capture_output=True, text=True, timeout=2,
        env={**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"},
    )
    if r.returncode != 0:
        raise RuntimeError(f"git {args[0]} failed")
    return r.stdout.strip()


def factory_push_allowed(cmd, pl):
    if os.environ.get("GP_FACTORY_ALLOW") != "on":
        return False
    try:
        m = FACTORY_PUSH_RE.fullmatch(cmd.strip())
        if not m:
            return False
        base = pl.get("cwd") or ""
        d = m.group("dir") or base
        if d and not os.path.isabs(d):
            d = os.path.join(base, d)
        if not d or not os.path.isabs(d):
            return False
        root = os.path.realpath(os.environ["GP_ROOT"])
        self_dir = os.path.realpath(os.environ["GP_SELF"])
        top = os.path.realpath(_git(os.path.realpath(d), "rev-parse", "--show-toplevel"))
        mm = re.fullmatch(re.escape(root) + r"/([A-Za-z0-9._-]+)/(ctr-[0-9]+)", top)
        if not mm:
            return False
        repo, wt = mm.groups()
        common = os.path.realpath(os.path.join(top, _git(top, "rev-parse", "--git-common-dir")))
        if common == os.path.join(self_dir, ".git") or top.startswith(self_dir + "/"):
            return False
        # --all: git pushes to every push URL, so a second one (e.g. an SSH one) must not slip through
        urls = _git(top, "remote", "get-url", "--push", "--all", "origin").split("\n")
        if len(urls) != 1:
            return False
        url = urls[0]
        if not url.startswith("https://github.com/") or url.rsplit("/", 1)[-1] != repo + ".git":
            return False
        import yaml
        with open(os.environ["GP_REGISTRY"], encoding="utf-8") as f:
            reg = yaml.safe_load(f)
        hits = [p for p in reg["projects"] if p.get("factory") is True and p.get("remote") == url]
        if len(hits) != 1:
            return False
        br = m.group("br")
        if br != _git(top, "symbolic-ref", "--short", "-q", "HEAD") or not br.startswith(wt + "-"):
            return False
        # push の行き先の上書き。`--name-only` の鍵名は節と変数名が小文字になる(枝名の部分はそのまま)
        keys = set(_git(top, "config", "--list", "--name-only", "-z").split("\0"))
        if keys & {"remote.origin.push", "remote.pushdefault", "push.default",
                   f"branch.{br}.pushremote"}:
            return False
        # helper の並びは「空で並びを消した後に、shogun-factory の物だけ」(helper の設計の雛形と同じ形)
        hs = _git(top, "config", "--get-all", "credential.helper").split("\n")
        tail = hs[len(hs) - 1 - hs[::-1].index(""):][1:] if "" in hs else hs
        if len(tail) != 1 or not tail[0].endswith("/scripts/factory/git-credential-shogun-factory"):
            return False
        return True
    except Exception:
        return False


# ─── Pass condition for the base repository's own main ───
# Passes only when ALL of the following hold; anything missing, unreadable or raising an
# exception falls through to the deny below.
#  (1) the whole command is exactly one statement, words separated by blanks only (no newline):
#        git [-C <dir>] -c credential.helper= -c credential.helper=<base>/scripts/factory/git-credential-shogun-factory
#            -c credential.useHttpPath=true push https://github.com/<owner>/<repo>.git main:main
#      so no force, +refspec, --force-with-lease, --mirror, --tags, --delete, other ref or other remote
#  (2) the effective directory (-C, else the payload cwd) is the root of the base repository itself
#      (not a subdirectory, not a linked worktree, not another repository)
#  (3) exactly one registry entry has push_via_app: true and a path that is the base root; it has
#      leak_scan: true and default_branch: main, and its remote equals the URL in the command
#  (4) the effective git config holds nothing that could redirect or widen the push, or bypass the
#      checks: url.*.insteadOf/pushInsteadOf matching the URL, remote.<URL>.*, URL-scoped credential
#      helpers, http extra headers, push.followTags / push.recurseSubmodules / submodule.recurse,
#      and core.hooksPath must be <base>/scripts/githooks (secret-value check and leak gate)
# Fast-forward is enforced by git itself: the form carries no way to force.
SELF_PUSH_RE = re.compile(
    r"git(?:[ \t]+-C[ \t]+(?P<dir>[A-Za-z0-9_./-]+))?"
    r"[ \t]+-c[ \t]+credential\.helper="
    r"[ \t]+-c[ \t]+credential\.helper=(?P<helper>[A-Za-z0-9_./-]+)"
    r"[ \t]+-c[ \t]+credential\.useHttpPath=true"
    r"[ \t]+push[ \t]+(?P<url>https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git)"
    r"[ \t]+main:main"
)


def self_push_allowed(cmd, pl):
    if os.environ.get("GP_SELF_ALLOW") != "on":
        return False
    try:
        m = SELF_PUSH_RE.fullmatch(cmd.strip())
        if not m:
            return False
        self_dir = os.path.realpath(os.environ["GP_SELF"])
        if m.group("helper") != self_dir + "/scripts/factory/git-credential-shogun-factory":
            return False
        base = pl.get("cwd") or ""
        d = m.group("dir") or base
        if d and not os.path.isabs(d):
            d = os.path.join(base, d)
        if not d or not os.path.isabs(d) or os.path.realpath(d) != self_dir:
            return False
        if os.path.realpath(_git(self_dir, "rev-parse", "--show-toplevel")) != self_dir:
            return False
        common = os.path.realpath(os.path.join(self_dir, _git(self_dir, "rev-parse", "--git-common-dir")))
        if common != os.path.join(self_dir, ".git"):
            return False
        url = m.group("url")
        import yaml
        with open(os.environ["GP_REGISTRY"], encoding="utf-8") as f:
            reg = yaml.safe_load(f)
        hits = [
            p for p in reg["projects"]
            if p.get("push_via_app") is True and p.get("path")
            and os.path.realpath(os.path.expanduser(p["path"])) == self_dir
        ]
        if len(hits) != 1:
            return False
        e = hits[0]
        if e.get("remote") != url or e.get("leak_scan") is not True or e.get("default_branch") != "main":
            return False
        hooks_path = None
        for item in _git(self_dir, "config", "--list", "-z").split("\0"):
            if not item:
                continue
            key, _, value = item.partition("\n")
            if key.startswith("url.") and key.endswith((".insteadof", ".pushinsteadof")) and url.startswith(value):
                return False
            if key.startswith("remote." + url + "."):
                return False
            if key.startswith("credential.") and key.count(".") >= 2 and key.endswith(".helper"):
                return False
            if key.startswith("http.") and key.endswith(".extraheader"):
                return False
            if key in ("push.followtags", "push.recursesubmodules", "submodule.recurse"):
                return False
            if key == "core.hookspath":
                hooks_path = value
        if not hooks_path:
            return False
        hooks_dir = os.path.realpath(os.path.join(self_dir, os.path.expanduser(hooks_path)))
        if hooks_dir != os.path.join(self_dir, "scripts", "githooks"):
            return False
        return os.access(os.path.join(hooks_dir, "pre-push"), os.X_OK)
    except Exception:
        return False


# ─── 承認判定 ───
# フック自身のプロセス環境(os.environ)に PUSH_APPROVED=1 が立っているときのみ
# 承認扱い。command文字列は一切見ない(前置された`PUSH_APPROVED=1`や旧
# `PUSH_APPROVED_ID=`接頭辞では通らない)。
if os.environ.get("PUSH_APPROVED") == "1":
    sys.exit(0)

if factory_push_allowed(command, payload):
    sys.exit(0)

if self_push_allowed(command, payload):
    sys.exit(0)

reason = "PUSH_APPROVED=1 is not set in the hook process environment (only the Lord may set it; a command-string prefix does not count)"

print(json.dumps({
    "hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": f"git push blocked (cmd_159): {reason}",
    }
}))
sys.exit(0)
PYEOF

PYCODE="${PYCODE//__LIB_DIR__/$SCRIPT_DIR/lib}"

ERR_TMP="$(mktemp)"
trap 'rm -f "$ERR_TMP"' EXIT

OUTPUT="$(printf '%s' "$INPUT" | GP_FACTORY_ALLOW="$FACTORY_ALLOW" GP_SELF_ALLOW="$SELF_ALLOW" GP_ROOT="$FACTORY_ROOT" GP_SELF="$SCRIPT_DIR" GP_REGISTRY="$REGISTRY" timeout 4 "$PYTHON_BIN" -c "$PYCODE" 2>"$ERR_TMP")"
PY_EXIT=$?

# ─── ログ形式(pretooluse_yaml_guard.shに倣う): 1評価1行・追記型・
# grep -cで機械集計可能な形式。VERDICT ∈ {ALLOW, WOULD-DENY, DENY, FAIL-OPEN}。
if [ "$PY_EXIT" -ne 0 ]; then
    ERR_MSG="$(tail -1 "$ERR_TMP" 2>/dev/null)"
    # git_push_fail_mode=closed の時: python が落ちても、bash だけの粗い照合で『git push に
    # 見える呼び』なら止める(push を含まぬ呼びは上の早期リターン3で既に通過済み=巻き込まぬ)。
    # INPUT は生の JSON ゆえ、語の区切りのタブは2文字の \t になっている。空白に直してから照合する。
    if [ "$FAIL_MODE" = "closed" ] && [ "$MODE" = "enforce" ] \
       && printf '%s' "$INPUT" | sed 's/\\t/ /g' | grep -qE 'git([[:space:]]+(-[A-Za-z][[:space:]]*[^[:space:]]*|--[^[:space:]]+))*[[:space:]]+push'; then
        echo "[$(date -Iseconds)] FAIL-CLOSED-DENY mode=$MODE session=$SESSION_ID tool=$TOOL_NAME exit=$PY_EXIT err=$ERR_MSG" >> "$LOG_FILE"
        (bash "$NTFY_SCRIPT" "⚠️ pretooluse_git_push_block.sh fail-closed: exit=$PY_EXIT err=$ERR_MSG" >/dev/null 2>&1 &) || true
        printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"git push blocked (cmd_334): the push-block hook failed internally; only the Lord can fix it"}}'
        exit 0
    fi
    echo "[$(date -Iseconds)] FAIL-OPEN mode=$MODE session=$SESSION_ID tool=$TOOL_NAME exit=$PY_EXIT err=$ERR_MSG" >> "$LOG_FILE"
    (bash "$NTFY_SCRIPT" "⚠️ pretooluse_git_push_block.sh fail-open: exit=$PY_EXIT err=$ERR_MSG" >/dev/null 2>&1 &) || true
    exit 0
fi

if [ -n "$OUTPUT" ]; then
    if [ "$MODE" = "observe" ]; then
        # observeモード: 検証は完全実行するがdenyせず、WOULD-DENYとしてログのみ
        # 記録して通す。
        echo "[$(date -Iseconds)] WOULD-DENY mode=$MODE session=$SESSION_ID tool=$TOOL_NAME reason=$OUTPUT" >> "$LOG_FILE"
        exit 0
    fi
    echo "[$(date -Iseconds)] DENY mode=$MODE session=$SESSION_ID tool=$TOOL_NAME reason=$OUTPUT" >> "$LOG_FILE"
    check_repeated_deny_alert
    printf '%s\n' "$OUTPUT"
    exit 0
fi

# 検証完了・通過(git push検出なし、または環境変数PUSH_APPROVED=1で承認済み)。
echo "[$(date -Iseconds)] ALLOW mode=$MODE session=$SESSION_ID tool=$TOOL_NAME" >> "$LOG_FILE"
exit 0
