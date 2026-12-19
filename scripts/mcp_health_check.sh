#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOG_FILE="${PROJECT_ROOT}/logs/mcp_health.log"
TIMESTAMP="$(date '+%Y-%m-%dT%H:%M:%S')"

mkdir -p "${PROJECT_ROOT}/logs"

# --wait <秒>: 全 codex pane が起きて通るか、失敗が出るまで短い間隔で見回す (cmd_484)
#   終了コード 0=正常 / 1=失敗を検知 / 2=上限まで起動を確かめられぬ pane あり
#   --wait なしは 1 回だけ見る(従来どおり 0 / 1)
WAIT_SEC=""
if [ "${1:-}" = "--wait" ]; then
    WAIT_SEC="${2:-10}"
fi
INTERVAL="${MCP_CHECK_INTERVAL:-0.5}"
READY_PATTERN='context left|\? for shortcuts'

errors=0
checked=0
pending=0

echo "[${TIMESTAMP}] MCP Health Check Start" | tee -a "$LOG_FILE"

# multiagent:agents セッションの全ペインを走査
if ! tmux has-session -t multiagent 2>/dev/null; then
    echo "[${TIMESTAMP}] SKIP: multiagent session not found" | tee -a "$LOG_FILE"
    exit 0
fi

# 全 pane を 1 回見る。結果は errors / checked / pending と report に入る
scan_panes() {
    errors=0
    checked=0
    pending=0
    report=()
    local pane_id agent_cli agent_id capture
    while IFS= read -r pane_id; do
        agent_cli=$(tmux display-message -t "multiagent:agents.${pane_id}" -p '#{@agent_cli}' 2>/dev/null || echo "")
        agent_id=$(tmux display-message -t "multiagent:agents.${pane_id}" -p '#{@agent_id}' 2>/dev/null || echo "pane${pane_id}")

        if [ "$agent_cli" != "codex" ]; then
            continue
        fi

        checked=$((checked + 1))
        capture=$(tmux capture-pane -t "multiagent:agents.${pane_id}" -p -S -100 2>/dev/null || echo "")

        if echo "$capture" | grep -qiE 'MCP startup interrupted|servers were not initialized|MCP server .+ failed|MCP connection .+ timed out'; then
            report+=("[${TIMESTAMP}] ${agent_id} (codex): NG - MCP initialization error detected")
            errors=$((errors + 1))
        elif [ -n "$WAIT_SEC" ] && ! echo "$capture" | grep -qE "$READY_PATTERN"; then
            report+=("[${TIMESTAMP}] ${agent_id} (codex): UNKNOWN - not ready within ${WAIT_SEC}s")
            pending=$((pending + 1))
        else
            report+=("[${TIMESTAMP}] ${agent_id} (codex): OK")
        fi
    done < <(tmux list-panes -t "multiagent:agents" -F '#{pane_index}' 2>/dev/null || true)
}

report=()
begin=$SECONDS
while :; do
    scan_panes
    [ -n "$WAIT_SEC" ] || break
    [ "$errors" -eq 0 ] && [ "$pending" -eq 0 ] && break
    [ "$errors" -gt 0 ] && break
    [ $((SECONDS - begin)) -ge "$WAIT_SEC" ] && break
    sleep "$INTERVAL"
done
if [ "${#report[@]}" -gt 0 ]; then
    printf '%s\n' "${report[@]}" | tee -a "$LOG_FILE"
fi

echo "[${TIMESTAMP}] Result: ${errors} errors found (checked ${checked} codex panes)" | tee -a "$LOG_FILE"

if [ "$errors" -gt 0 ]; then
    echo "⚠️ MCP Health Check: ${errors} error(s) detected. Run 'bash scripts/switch_cli.sh <agent>' to restart affected agents."
    exit 1
elif [ "$pending" -gt 0 ]; then
    echo "⚠️ MCP Health Check: ${pending} codex pane(s) not confirmed within ${WAIT_SEC}s."
    exit 2
else
    echo "✅ MCP Health Check: All codex agents OK (${checked} checked)"
    exit 0
fi
