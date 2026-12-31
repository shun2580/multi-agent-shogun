#!/usr/bin/env bash
# fleet_check.sh — did the camp come up properly after a departure? (cmd_554)
#
# Read only: it fixes nothing, sends no key and no message, starts no process.
# Usage: bash scripts/fleet_check.sh [--wait <seconds>]
#   one line per item:  OK <item>: <reason>   |   NG <item>: <reason> | <what to type / where to look>
#   last line:          fleet=ok ng=0         |   fleet=ng ng=<count>           exit status 0 / 1
#   --wait <seconds>    look again every few seconds until everything is OK (at most 600)
#
# The screen reading is not written here: _wk_classify and wk_input_box come from scripts/inbox_watcher.sh
# (sourced in its testing mode = function definitions only), the login reading from lib/login_check.sh and
# the line that starts a seat again from build_cli_command in lib/cli_adapter.sh.
# Never print the arguments of a process (some carry secret values): pids only.
# The text this script prints ends up on an agent's screen, so it must not contain the words the watcher
# reads as a confirmation screen, a running turn or a missing login.
#
# Environment (for tests): FLEET_ROOT (where logs/, config/ and the Slack parts are read), FLEET_DOCKER_TIMEOUT (10),
#   FLEET_SLACK_TIMEOUT (3), FLEET_WAIT_INTERVAL (5), FLEET_PROC (/proc), AGENT_REGISTRY_SETTINGS, CLI_ADAPTER_SETTINGS

FC_SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FC_ROOT="${FLEET_ROOT:-$FC_SELF}"

fc_usage() { echo "usage: bash scripts/fleet_check.sh [--wait <seconds, 0-600>]" >&2; }

FC_WAIT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --wait)
            if ! [[ "${2:-}" =~ ^[0-9]{1,6}$ ]]; then fc_usage; echo "fleet=ng ng=1"; exit 1; fi
            FC_WAIT=$((10#$2))
            if [ "$FC_WAIT" -gt 600 ]; then FC_WAIT=600; fi
            shift 2 ;;
        -h|--help) fc_usage; exit 0 ;;
        *) fc_usage; echo "fleet=ng ng=1"; exit 1 ;;
    esac
done

# shellcheck disable=SC2034  # read by the sourced watcher functions
{
    __INBOX_WATCHER_TESTING__=1
    SCRIPT_DIR="$FC_SELF"
    AGENT_ID=fleet_check
    PANE_TARGET=""
    CLI_TYPE=claude
    INBOX=/dev/null
    LOCKFILE=/dev/null
}
# shellcheck source=inbox_watcher.sh
source "$FC_SELF/scripts/inbox_watcher.sh"
# shellcheck source=../lib/login_check.sh
source "$FC_SELF/lib/login_check.sh"
# shellcheck source=../lib/agent_registry.sh
source "$FC_SELF/lib/agent_registry.sh"

fc_ok() { FC_LINES+=("OK $1: $2"); }
fc_ng() { FC_LINES+=("NG $1: $2 | $3"); FC_NG=$((FC_NG + 1)); }

# fc_pids <script path under the repo, as an ERE> <what follows it, as an ERE> — pids of this camp's processes of
# that script. "This camp" = started by this repo's path (or a relative one) with this repo as working directory,
# so that a test running a copy of the same script elsewhere is not counted. A match whose parent matches too is
# left out (a subshell of a script keeps the script's command line). Status 2 = pgrep itself failed.
fc_pids() {
    local all rc=0 p pp out="" cwd root
    root="$(printf '%s' "$FC_ROOT" | sed 's/[][\.*^$+?(){}|]/\\&/g')"
    all="$(pgrep -f -- "^bash ($root/)?scripts/$1$2" 2>/dev/null)" || rc=$?
    if [ "$rc" -ge 2 ]; then return 2; fi
    for p in $all; do
        cwd="$(readlink -- "${FLEET_PROC:-/proc}/$p/cwd" 2>/dev/null)"
        if [ -n "$cwd" ] && [ "$cwd" != "$FC_ROOT" ]; then continue; fi
        pp="$(ps -o ppid= -p "$p" 2>/dev/null)"
        pp="${pp//[[:space:]]/}"
        [ -n "$pp" ] || continue
        grep -qx -- "$pp" <<< "$all" || out+="${out:+ }$p"
    done
    printf '%s' "$out"
}

# the one line that starts the CLI of a seat again in its own pane; the running seats are not touched
fc_relaunch_line() { # <agent> <pane id> <pane_dead>
    local cmd q head=""
    cmd="$(source "$FC_SELF/lib/cli_adapter.sh" >/dev/null 2>&1 && build_cli_command "$1" 2>/dev/null)"
    if [ -z "$cmd" ]; then
        printf '家老が見る: lib/cli_adapter.sh の build_cli_command %s(起こす行を作れない)' "$1"
        return 0
    fi
    cmd="cd $(printf '%q' "$FC_ROOT") && $cmd"
    case "$cmd" in
        *"'"*) q="$(printf '%q' "$cmd")" ;;
        *) q="'$cmd'" ;;
    esac
    if [ "$3" = "1" ]; then head="tmux respawn-pane -t '$2' && "; fi
    printf "打つ: %stmux send-keys -t '%s' %s Enter" "$head" "$2" "$q"
}

fc_attach_line() { # <agent>
    local s=multiagent
    if [ "$1" = "shogun" ]; then s=shogun; fi
    printf '打つ: tmux attach -t %s (%s の枠を見て答える。抜けるのは Ctrl-b を押して d)' "$s" "$1"
}

fc_check_seats() {
    local panes rc=0 a row n id agent cmd dead loc any=0 text tail_lines
    local -a rows
    panes="$(timeout 5 tmux list-panes -a -F '#{pane_id}|#{@agent_id}|#{pane_current_command}|#{pane_dead}|#{session_name}:#{window_name}.#{pane_index}' 2>/dev/null)" || rc=$?
    for a in "${FC_AGENTS[@]}"; do
        if awk -F'|' -v a="$a" '$2 == a { f = 1 } END { exit !f }' <<< "$panes"; then any=1; fi
    done
    for a in "${FC_AGENTS[@]}"; do
        mapfile -t rows < <(awk -F'|' -v a="$a" '$2 == a && !seen[$1]++' <<< "$panes")
        n=${#rows[@]}
        if [ "$n" -eq 0 ]; then
            if [ "$any" -eq 0 ]; then
                fc_ng "seat.$a" "pane が無い(陣の pane が 1 つも無い。tmux の終わりの値=$rc)" \
                    "打つ: cd $(printf '%q' "$FC_ROOT") && bash shutsujin_departure.sh"
            else
                fc_ng "seat.$a" "pane が無い" \
                    "家老が見る: tmux list-panes -a(出陣の打ち直しは動いている席も消すので打たない)"
            fi
            continue
        fi
        if [ "$n" -gt 1 ]; then
            fc_ng "seat.$a" "同じ席の名の pane が $n 個" "家老が見る: tmux list-panes -a の @agent_id"
            continue
        fi
        row="${rows[0]}"
        IFS='|' read -r id agent cmd dead loc <<< "$row"
        case "$cmd" in
            bash|zsh|sh|dash|fish|"") fc_ng "seat.$a" "CLI が落ちて素の shell(${cmd:-不明}・$loc)" "$(fc_relaunch_line "$a" "$id" "$dead")"; continue ;;
        esac
        if [ "$dead" = "1" ]; then
            fc_ng "seat.$a" "pane の process が終わっている($loc)" "$(fc_relaunch_line "$a" "$id" "$dead")"
            continue
        fi
        PANE_TARGET="$id"
        _wk_classify empty
        if [ "$WK_CLASS_RESULT" = working ]; then fc_ok "seat.$a" "働いている姿($cmd・$loc)"; continue; fi
        if [ "$WK_CLASS_RESULT" = failed ]; then
            fc_ng "seat.$a" "画面を読めない($loc)" "家老が見る: tmux capture-pane -t '$id' -p"
            continue
        fi
        # not running a turn: look for the missing-login line near the bottom only, not in the older talk
        text="$(timeout 2 tmux capture-pane -t "$id" -p 2>/dev/null)"
        tail_lines="$(grep -v '^[[:space:]]*$' <<< "$text" | tail -n 12)"
        if [ "$(classify_pane_output "$tail_lines" "$(login_ready_pattern "$CLI_TYPE")")" = unauthenticated ]; then
            fc_ng "seat.$a" "画面がログインを求めている($loc)" "打つ: claude auth login (済んでも直らぬ席は家老が見る)"
            continue
        fi
        case "$WK_CLASS_RESULT" in
            idle) fc_ok "seat.$a" "入力を待つ姿($cmd・$loc)" ;;
            confirm) fc_ng "seat.$a" "確認の画面で止まっている($loc)" "$(fc_attach_line "$a")" ;;
            *)
                wk_input_box >/dev/null
                case "$WK_BOX_CLASS" in
                    empty|ours|foreign) fc_ok "seat.$a" "入力を待つ姿・入力欄あり($cmd・$loc)" ;;
                    *)
                        if [ "$WK_BOX_WHY" = confirm ]; then
                            fc_ng "seat.$a" "確認の画面で止まっている($loc)" "$(fc_attach_line "$a")"
                        else
                            fc_ng "seat.$a" "入力欄が読めない(空の画面か、ログインなどの画面の恐れ・$loc)" "$(fc_attach_line "$a")"
                        fi ;;
                esac ;;
        esac
    done
}

fc_start_line() { # <function of lib/watcher_lifecycle.sh>
    printf "打つ: cd %q && bash -c 'source lib/watcher_lifecycle.sh && %s \"\$PWD\"'" "$FC_ROOT" "$1"
}

fc_check_daemon() { # <item> <ERE> <what to type when it is gone>
    local pids
    if ! pids="$(fc_pids "$2" '( |$)')"; then fc_ng "$1" "process を数えられない(pgrep の失敗)" "家老が見る: pgrep -c -f の答え"; return; fi
    set -- "$1" "$2" "$3" $pids
    case $(($# - 3)) in
        0) fc_ng "$1" "動いていない" "$3" ;;
        1) fc_ok "$1" "動いている(pid=$4)" ;;
        *) fc_ng "$1" "$(($# - 3)) 本動いている(pid=${*:4})" "家老が見る: どれを残すか(二重に動くと同じ物を 2 回扱う)" ;;
    esac
}

fc_check_watchers() {
    local a pids line head dirty pid log sup="" read_n=0
    local -A heads=() members=() livepid=()
    sup="$(fc_pids 'watcher_supervisor\.sh' '( |$)')" || sup=""
    for a in "${FC_AGENTS[@]}"; do
        if ! pids="$(fc_pids 'inbox_watcher\.sh' " $a ")"; then
            fc_ng "watcher.$a" "process を数えられない(pgrep の失敗)" "家老が見る: pgrep -c -f の答え"
            continue
        fi
        if [ -z "$pids" ]; then
            if [ -n "$sup" ]; then
                fc_ng "watcher.$a" "見張り役が無い" "親が 5 秒ごとに起こし直すので --wait 30 を付けて打ち直す。残れば家老が見る: logs/inbox_watcher_$a.log"
            else
                fc_ng "watcher.$a" "見張り役が無い(起こし直す親も無い)" "$(fc_start_line start_watcher_supervisor_if_missing)"
            fi
            continue
        fi
        if [[ "$pids" == *" "* ]]; then
            fc_ng "watcher.$a" "見張り役が 2 つ以上(pid=$pids)" "打つ: kill $pids (親が 1 つだけ起こし直す)"
            continue
        fi
        log="$FC_ROOT/logs/inbox_watcher_$a.log"
        line=""
        if [ -r "$log" ]; then line="$(tac -- "$log" 2>/dev/null | grep -a -m1 -E "\\[WATCHER-COMMIT\\] agent=$a head=")"; fi
        if ! [[ "$line" =~ head=([^ ]+)\ dirty=([^ ]+)\ pid=([0-9]+) ]]; then
            fc_ng "watcher.$a" "版の行が logs/inbox_watcher_$a.log に無い(pid=$pids)" "家老が見る: その log の頭と、見張り役の起こし方"
            continue
        fi
        head="${BASH_REMATCH[1]}"; dirty="${BASH_REMATCH[2]}"; pid="${BASH_REMATCH[3]}"
        if [ "$pid" != "$pids" ]; then
            fc_ng "watcher.$a" "log の最後の版の行は別の process の物(log の pid=$pid・今の pid=$pids)" "家老が見る: logs/inbox_watcher_$a.log"
            continue
        fi
        read_n=$((read_n + 1))
        heads[$head]=$((${heads[$head]:-0} + 1))
        members[$head]+="${members[$head]:+,}$a"
        livepid[$head]+="${livepid[$head]:+ }$pids"
        if [ "$dirty" != "0" ]; then
            fc_ng "watcher.$a" "dirty=$dirty(head=$head・起こした時の scripts/inbox_watcher.sh に未 commit の差分があった)" \
                "家老が見る: git status -- scripts/inbox_watcher.sh を片づけてから、殿が打つ: kill $pids"
            continue
        fi
        fc_ok "watcher.$a" "1 つ(pid=$pids・head=$head・dirty=0)"
    done

    local h best="" summary="" others=""
    for h in "${!heads[@]}"; do
        summary+="${summary:+ / }head=$h は ${members[$h]}"
        if [ -z "$best" ] || [ "${heads[$h]}" -gt "${heads[$best]}" ]; then best="$h"; fi
    done
    for h in "${!heads[@]}"; do
        if [ "$h" != "$best" ]; then others+="${others:+ }${livepid[$h]}"; fi
    done
    if [ "${#heads[@]}" -gt 1 ]; then
        fc_ng "watcher.version" "版が割れた($summary)" "打つ: kill $others (少ない側。親が今の版で起こし直す)"
    elif [ "$read_n" -ne "${#FC_AGENTS[@]}" ]; then
        fc_ng "watcher.version" "版を読めた席が $read_n / ${#FC_AGENTS[@]}(${summary:-読めた版は無い})" "上の watcher の NG を先に直す"
    else
        fc_ok "watcher.version" "$read_n 席とも head=$best"
    fi
}

fc_docker_query() {
    local limit="${FLEET_DOCKER_TIMEOUT:-10}" v rc=0
    command -v docker >/dev/null 2>&1 || { echo "missing"; return 0; }
    v="$(timeout -k 2 "$limit" docker info --format '{{.ServerVersion}}' 2>/dev/null </dev/null)" || rc=$?
    if [ "$rc" -eq 0 ] && [[ "$v" =~ ^[0-9][0-9A-Za-z.+-]*$ ]]; then echo "ok $v"; else echo "ng $rc"; fi
}

fc_check_docker() { # reads the answer of fc_docker_query from fd 6
    local verdict="" value=""
    read -r -t $((${FLEET_DOCKER_TIMEOUT:-10} + 3)) -u 6 verdict value || true
    exec 6<&-
    local how="Windows で Docker Desktop を開く(開いた後に --wait 120 を付けて打ち直す)"
    case "$verdict" in
        ok) fc_ok docker "答える(版=$value)" ;;
        missing) fc_ng docker "docker の命令が無い" "$how" ;;
        *) fc_ng docker "${FLEET_DOCKER_TIMEOUT:-10} 秒の内に答えない(終わりの値=${value:-読めず})" "$how" ;;
    esac
}

fc_check_login() {
    login_once_result
    case "$LOGIN_ONCE_STATUS" in
        authenticated) fc_ok login "claude はログイン済み" ;;
        unauthenticated) fc_ng login "claude がログインしていない" "打つ: claude auth login" ;;
        *) fc_ng login "ログインの有無を判定できない(claude auth status が答えない)" "打つ: claude auth status" ;;
    esac
}

# cmd_554: the receiver of the GitHub signals. Only a plain 'on' of features.github_bell asks for it to be there.
fc_check_github_bell() {
    # The same reading as the receiver and owner_events.py: a plain `on`, a comment may follow.
    awk '
        /^features:/ { f = 1; next }
        f && /^[^ #\t\r]/ { f = 0 }
        f && /^[ \t]+github_bell:/ { v = $0; sub(/^[ \t]+github_bell:/, "", v); found = v }
        END { exit(found ~ /^[ \t]+on([ \t]+#.*)?[ \t\r]*$/ ? 0 : 1) }
    ' "$FC_ROOT/config/settings.yaml" 2>/dev/null || { fc_ok github_bell "off"; return; }
    fc_check_daemon github_bell 'github_bell_listener\.sh' "$(fc_start_line start_github_bell_if_missing)"
}

# status 0 = features.<name> of the settings is a plain 'on' (a comment may follow), as the Slack parts read it
fc_slack_flag() { # <name>
    awk -v name="$1" '
        /^features:/ { f = 1; next }
        f && /^[^ #\t\r]/ { f = 0 }
        f && $0 ~ "^[ \t]+" name ":" { v = $0; sub("^[ \t]+" name ":", "", v); found = v }
        END { exit(found ~ /^[ \t]+on([ \t]+#.*)?[ \t\r]*$/ ? 0 : 1) }
    ' "$FC_ROOT/config/settings.yaml" 2>/dev/null
}

# one question to a part of the Slack window: bounded in time, writes nothing (-B), its errors are not shown
fc_slack_python() { # <python arguments...>
    local python="$FC_ROOT/.venv/bin/python3"
    [ -x "$python" ] || python=python3
    timeout -k 1 "${FLEET_SLACK_TIMEOUT:-3}" "$python" -B "$@" 2>/dev/null < /dev/null
}

# cmd_556: the Slack window. The flags, which of the five keys are there (names only, never a value), and what the
# two parts say about their own files (`status`: no network). A part that is missing, ends badly or is slow gives
# NG for its own question only. With slack_send off the other two flags do nothing: one line, no part is asked.
fc_check_slack() {
    fc_slack_flag slack_send || { fc_ok slack "off"; return; }
    local receive=off main=off
    fc_slack_flag slack_receive && receive=on
    fc_slack_flag slack_main && main=on
    fc_ok slack.flags "send=on receive=$receive main=$main"

    local missing name need shown="" short=0
    need=" SLACK_BOT_TOKEN SLACK_CHANNEL_ID "
    if [ "$receive" = on ]; then need+="SLACK_APP_TOKEN SLACK_OWNER_USER_ID SLACK_TEAM_ID "; fi
    missing="$(fc_slack_python -c 'import sys
sys.path.insert(0, sys.argv[1])
import slack_api
print("missing:", *slack_api.load_config().missing)' "$FC_ROOT/scripts")" || missing=""
    if [[ "$missing" == missing:* ]]; then
        for name in SLACK_BOT_TOKEN SLACK_APP_TOKEN SLACK_OWNER_USER_ID SLACK_TEAM_ID SLACK_CHANNEL_ID; do
            if [[ "$missing " == *" $name "* ]]; then
                shown+="${shown:+ }$name=無"
                if [[ "$need" == *" $name "* ]]; then short=1; fi
            else
                shown+="${shown:+ }$name=有"
            fi
        done
        if [ "$short" = 1 ]; then
            fc_ng slack.keys "$shown" "殿の素の端末で打つ: cd $(printf '%q' "$FC_ROOT") && bash scripts/slack_setup.sh"
        else
            fc_ok slack.keys "$shown"
        fi
    else
        fc_ng slack.keys "鍵の有る無しを調べられない" "家老が見る: scripts/slack_api.py が在り、読み込めるか"
    fi

    local answer line running="" connected="" suspect="-" last_read="-" count="?" degraded=""
    local latest="" echoed="" today="" since="" marks="" mark_at="-" seen=""
    if answer="$(fc_slack_python "$FC_ROOT/scripts/slack_bridge.py" status)"; then
        while IFS= read -r line; do
            case "$line" in
                "running: yes"|"running: no") running="${line#*: }" ;;
                "connected: yes"|"connected: no") connected="${line#*: }" ;;
                "read_degraded: yes") degraded="・読みが多いので間を空けている" ;;
                "suspect: "*) if [[ "${line#*: }" =~ ^[A-Za-z0-9_-]+$ ]]; then suspect="${line#*: }"; fi ;;
                "last_read: "*) if [[ "${line#*: }" =~ ^[0-9T:+-]+$ ]]; then last_read="${line#*: }"; fi ;;
                "read_count: "*) if [[ "${line#*: }" =~ ^[0-9]+$ ]]; then count="${line#*: }"; fi ;;
                # the lines to look at before a stage is turned on; an older receiver does not have them
                "latest_reply_seen: yes"|"latest_reply_seen: no") latest="${line#*: }" ;;
                "echo_seen: yes"|"echo_seen: no") echoed="${line#*: }" ;;
                "reconnects_today: "*) if [[ "${line#*: }" =~ ^[0-9]+$ ]]; then today="${line#*: }"; fi ;;
                "reconnects_since_start: "*) if [[ "${line#*: }" =~ ^[0-9]+$ ]]; then since="${line#*: }"; fi ;;
                "reaction_failures: "*) if [[ "${line#*: }" =~ ^[0-9]+$ ]]; then marks="${line#*: }"; fi ;;
                "reaction_failed_last: "*) if [[ "${line#*: }" =~ ^[0-9T:+-]+$ ]]; then mark_at="${line#*: }"; fi ;;
            esac
        done <<< "$answer"
    fi
    case "$running" in
        yes) fc_ok slack.bridge "受け手が動いている" ;;
        no) fc_ng slack.bridge "受け手が動いていない" "$(fc_start_line start_slack_bridge_if_missing)" ;;
        *) fc_ng slack.bridge "受け手の様子を読めない" "家老が見る: scripts/slack_bridge.py status の答え" ;;
    esac
    if [ -n "$running" ]; then
        if [ "$receive" != on ]; then
            fc_ok slack.connect "受けは off(つながない)"
        elif [ "$connected" != yes ]; then
            fc_ng slack.connect "Slack につながっていない" "--wait 60 を付けて打ち直す。残れば家老が見る: logs/slack/"
        elif [ "$suspect" != - ]; then
            fc_ng slack.connect "つながって見えて止まっている疑い($suspect)" "受け手がつなぎ直す。残れば家老が見る: logs/slack/"
        else
            fc_ok slack.connect "Slack につながっている"
        fi
    fi

    if answer="$(fc_slack_python "$FC_ROOT/scripts/slack_intake.py" status)" && [[ "$answer" =~ \"new\":\ *([0-9]+) ]]; then
        local waiting="${BASH_REMATCH[1]}"
        if [ "$waiting" -gt 0 ] && [ "$running" != yes ]; then
            fc_ng slack.undelivered "将軍へ渡していない文 $waiting 件(渡す受け手が動いていない)" "上の slack.bridge を先に直す"
        else
            fc_ok slack.undelivered "将軍へ渡していない文 $waiting 件"
        fi
    else
        fc_ng slack.undelivered "渡していない文の数を読めない" "家老が見る: scripts/slack_intake.py status の答え"
    fi

    if [ -n "$running" ]; then
        if [ "$receive" != on ]; then
            fc_ok slack.last_read "受けは off(読まない)"
        elif [ "$last_read" = - ]; then
            fc_ok slack.last_read "まだ 1 度も読んでいない"
        else
            fc_ok slack.last_read "$last_read・読んだ回数 $count$degraded"
        fi
    fi

    if [ -n "$running" ] && [ "$receive" = on ]; then
        if [ -n "$latest" ]; then seen+="${seen:+ }最後の返事の刻=$([ "$latest" = yes ] && echo 有 || echo 無)"; fi
        if [ -n "$echoed" ]; then seen+="${seen:+ }自分の文の合図の戻り=$([ "$echoed" = yes ] && echo 有 || echo 無)"; fi
        if [ -n "$today" ]; then seen+="${seen:+ }つなぎ直し=今日 $today 回${since:+・起動から $since 回}"; fi
        if [ -n "$marks" ]; then
            seen+="${seen:+ }受け取りの印の失敗=$marks 回"
            if [ "$mark_at" != - ]; then seen+="(最後 $mark_at)"; fi
        fi
        if [ -n "$seen" ]; then fc_ok slack.seen "$seen"; fi
    fi
}

fc_pass() {
    FC_LINES=()
    FC_NG=0
    mapfile -t FC_AGENTS < <(agent_registry_agents)
    # the two slow questions run beside the rest
    login_once_start
    exec 6< <(fc_docker_query)
    fc_check_seats
    fc_check_watchers
    fc_check_daemon ntfy_listener 'ntfy_listener\.sh' \
        "打つ: cd $(printf '%q' "$FC_ROOT") && nohup bash \"\$PWD/scripts/ntfy_listener.sh\" >>logs/ntfy_listener.log 2>&1 & disown"
    fc_check_daemon watcher_supervisor 'watcher_supervisor\.sh' \
        "$(fc_start_line start_watcher_supervisor_if_missing)"
    fc_check_daemon schedule-daily 'factory/schedule-daily --loop' \
        "$(fc_start_line start_schedule_daily_if_missing)"
    fc_check_daemon schedule-guard 'factory/schedule-guard --loop' \
        "$(fc_start_line start_schedule_guard_if_missing)"
    fc_check_github_bell
    fc_check_slack
    fc_check_login
    fc_check_docker
}

FC_BEGIN=$SECONDS
while :; do
    fc_pass
    if [ "$FC_NG" -eq 0 ] || [ $((SECONDS - FC_BEGIN)) -ge "$FC_WAIT" ]; then break; fi
    sleep "${FLEET_WAIT_INTERVAL:-5}"
done

printf '%s\n' "${FC_LINES[@]}"
if [ "$FC_NG" -eq 0 ]; then
    echo "fleet=ok ng=0"
    exit 0
fi
echo "fleet=ng ng=$FC_NG"
exit 1
