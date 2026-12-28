#!/usr/bin/env bash
# PreToolUse hook: ツール呼び出し直前にidleフラグを削除する。
# agent_is_busy()のclaude分岐はフラグの存在有無のみで判定するため、
# 作業再開時に削除しない限りフラグは永久に残り「非busy」誤判定を招く
# (cmd_066根因)。本フックがその唯一の削除箇所となる。
set -euo pipefail

# features.held_clear_drop: leave a note that the seat has seen its task and has kept working since. The
# note is <agent>.task_seen: task_id, first (when it first touched its own task file with that id) and
# calls (tool calls after that one, counted up to 5). inbox_watcher.sh drops a late /clear on the strength
# of this. It only ever writes the note: every failure leaves it out or short, and the /clear is sent.
note_task_work() {
    local root dir file input task_id="" id="" first="" calls=0 k v
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || return 0
    grep -qE '^[[:space:]]+held_clear_drop:[[:space:]]+on([[:space:]]|$)' "$root/config/settings.yaml" 2>/dev/null || return 0
    [ -t 0 ] && return 0
    input="$(cat)" || return 0
    dir="${BUSYGUARD_STATE_DIR:-$root/logs/watcher_busy}"
    file="$dir/${AGENT_ID}.task_seen"
    if [ -f "$file" ]; then
        while IFS='=' read -r k v; do
            case "$k" in
                task_id) id=$v ;;
                first) first=$v ;;
                calls) calls=$v ;;
            esac
        done < "$file"
    fi
    [[ "$calls" =~ ^[0-9]$ ]] || calls=0

    # a Read, or a shell command, that names this seat's own task file (not a copy of it elsewhere)
    input="${input//"$root/"/}"
    if grep -qE '"tool_name"[[:space:]]*:[[:space:]]*"(Read|Bash)"' <<< "$input" \
        && grep -qE "([\"' =;(<|]|\\\\[nt])queue/tasks/${AGENT_ID}\\.yaml" <<< "$input"; then
        task_id="$(sed -n 's/^  task_id:[[:space:]]*//p' "$root/queue/tasks/${AGENT_ID}.yaml" 2>/dev/null | head -n 1 | tr -d "\r\"'" | sed 's/[[:space:]].*//')"
    fi

    if [ -n "$task_id" ] && [ "$task_id" != "$id" ]; then
        id=$task_id first="$(date +%s)" calls=0
    elif [ -n "$id" ] && [ "$calls" -lt 5 ]; then
        calls=$((calls + 1))
    else
        return 0
    fi
    mkdir -p "$dir" 2>/dev/null || return 0
    printf 'task_id=%s\nfirst=%s\ncalls=%s\n' "$id" "$first" "$calls" > "$file.tmp.$$" && mv -f "$file.tmp.$$" "$file"
}

AGENT_ID=$(tmux display-message -t "${TMUX_PANE:-}" -p '#{@agent_id}' 2>/dev/null || true)
if [ -n "$AGENT_ID" ] && [ "$AGENT_ID" != "shogun" ]; then
    rm -f "${IDLE_FLAG_DIR:-/tmp}/shogun_idle_${AGENT_ID}" 2>/dev/null || true
    note_task_work 2>/dev/null || true
fi
exit 0
