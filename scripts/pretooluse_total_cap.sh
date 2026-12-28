#!/usr/bin/env bash
# PreToolUse hook (Bash): 中の使用が止める線を超えた時、足軽と軍師の新しい写しを作る呼びを止める (cmd_541 足し 3)。
# 判じは scripts/total_cap.py hook。ここは、呼びごとの重さを抑える 3 つの前置き (字・旗・席) だけ。
# 止める時だけ exit 2。この script や判じが壊れた時は通す (容量の守りで、境界ではない)。
# 旗 config/settings.yaml の features.total_cap = off (既定) | observe | on。
input="$(cat)"
[[ "$input" =~ (clone|worktree|archive|cp|rsync|local-scan|total_cap) ]] || exit 0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
settings="${TOTAL_CAP_ROOT:-$SCRIPT_DIR}/config/settings.yaml"
[[ -r "$settings" ]] || exit 0
[[ "$(<"$settings")" =~ $'\n'\ \ total_cap:[[:space:]]*[\"\']?(on|observe) ]] || exit 0

if [[ -n "${TOTAL_CAP_SEAT+x}" ]]; then
    seat="$TOTAL_CAP_SEAT"
elif [[ -n "${TMUX_PANE:-}" ]]; then
    seat="$(timeout 3 tmux display-message -t "$TMUX_PANE" -p '#{@agent_id}' 2>/dev/null || true)"
else
    seat=""
fi
[[ "$seat" == ashigaru* || "$seat" == gunshi ]] || exit 0

# 判じの file が無ければ通す (python3 は無い file を開くと 2 で終わり、「止めろ」と読めてしまう)
[[ -f "$SCRIPT_DIR/scripts/total_cap.py" ]] || exit 0

TOTAL_CAP_SEAT="$seat" timeout 25 python3 -I "$SCRIPT_DIR/scripts/total_cap.py" hook <<<"$input"
[[ $? -eq 2 ]] && exit 2
exit 0
