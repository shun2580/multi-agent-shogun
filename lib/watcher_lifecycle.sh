#!/usr/bin/env bash
# cmd_113 Part1-B: shutsujin_departure.sh起動時にwatcher_supervisor.shを冪等に起動する。
#
# 背景: watcher_supervisor.shはshutsujin_departure.shに一切
# 組み込まれておらず(cmd_092/093導入時に手動nohup起動されたのみ)、システム
# 全体が9日間非稼働だった間(2026-07-17〜2026-07-26)、次回起動時に誰も
# 起こさなかったライフサイクルの穴があった(cmd_113 Part1-A死因特定)。
#
# ここではwatcher_supervisor.shの起動のみを冪等に扱う(各エージェントのwatcherは
# watcher_supervisor.shが起動する)。
#
# テスト容易性: 関数定義のみのファイルであり、source時に副作用はない
# (scripts/watcher_supervisor.shのBASH_SOURCEガードと同じ設計思想)。

start_watcher_supervisor_if_missing() {
    local script_dir="$1"
    local log_file="${2:-$script_dir/logs/watcher_supervisor.log}"

    if pgrep -f "scripts/watcher_supervisor.sh" >/dev/null 2>&1; then
        local existing_pid
        existing_pid="$(pgrep -f "scripts/watcher_supervisor.sh" | head -1)"
        echo "[$(date)] [OK] watcher_supervisor.sh は稼働中(PID=${existing_pid})。二重起動せず。"
        return 0
    fi

    nohup bash "$script_dir/scripts/watcher_supervisor.sh" >> "$log_file" 2>&1 &
    local new_pid=$!
    disown
    echo "[$(date)] [START] watcher_supervisor.sh を起動した(PID=${new_pid})。"
}

# cmd_400: the morning reader of the products' scheduled runs is woken by a small loop that
# runs as the user (this WSL has no systemd and its cron daemon is not running). Started
# here, idempotent: the loop itself holds a flock, and pgrep keeps us from even trying twice.
start_schedule_daily_if_missing() {
    local script_dir="$1"
    local log_file="${2:-$script_dir/logs/schedule_daily.out}"

    if pgrep -f "^bash $script_dir/scripts/factory/schedule-daily --loop" >/dev/null 2>&1; then
        echo "[$(date)] [OK] schedule-daily は稼働中。二重起動せず。"
        return 0
    fi

    mkdir -p "$(dirname "$log_file")"
    nohup setsid bash "$script_dir/scripts/factory/schedule-daily" --loop >> "$log_file" 2>&1 9>&- &
    disown
    echo "[$(date)] [START] schedule-daily を起動した。"
}

# cmd_400: schedule-guard is the separate loop that watches the one above and tells the owner
# when the reading of the scheduled runs itself stops (loop gone, no run today, run failed).
# Same shape: started here, idempotent (the loop holds a flock; pgrep avoids trying twice).
start_schedule_guard_if_missing() {
    local script_dir="$1"
    local log_file="${2:-$script_dir/logs/schedule_guard.out}"

    if pgrep -f "^bash $script_dir/scripts/factory/schedule-guard --loop" >/dev/null 2>&1; then
        echo "[$(date)] [OK] schedule-guard は稼働中。二重起動せず。"
        return 0
    fi

    mkdir -p "$(dirname "$log_file")"
    nohup setsid bash "$script_dir/scripts/factory/schedule-guard" --loop >> "$log_file" 2>&1 9>&- &
    disown
    echo "[$(date)] [START] schedule-guard を起動した。"
}

# cmd_554: scripts/github_bell_listener.sh waits for the signals GitHub sends through ntfy. While its flag is off
# or its topic is empty it only waits, so it is started whatever they say. Same shape as above (the loop holds a
# flock; pgrep avoids trying twice).
start_github_bell_if_missing() {
    local script_dir="$1"
    local log_file="${2:-$script_dir/logs/github_bell.out}"

    if [ ! -f "$script_dir/scripts/github_bell_listener.sh" ]; then
        echo "[$(date)] [SKIP] scripts/github_bell_listener.sh が無い。起動せず。"
        return 0
    fi

    if pgrep -f "^bash $script_dir/scripts/github_bell_listener\.sh( |\$)" >/dev/null 2>&1; then
        echo "[$(date)] [OK] github_bell_listener は稼働中。二重起動せず。"
        return 0
    fi

    mkdir -p "$(dirname "$log_file")"
    nohup setsid bash "$script_dir/scripts/github_bell_listener.sh" < /dev/null >> "$log_file" 2>&1 9>&- &
    disown
    echo "[$(date)] [START] github_bell_listener を起動した。"
}

# cmd_556: scripts/slack_bridge.py is the part of the Slack window that runs all the time. While its flags are off or
# its keys are missing it only waits and never talks to Slack, so it is started whatever they say. It runs with the
# python of this repo (the official parts of .venv-slack are added by the script itself). Same shape as above (it
# holds a flock of its own; pgrep avoids trying twice). The answer says [OK], [START] or [SKIP].
start_slack_bridge_if_missing() {
    local script_dir="$1"
    local log_file="${2:-$script_dir/logs/slack_bridge.out}"
    local python="$script_dir/.venv/bin/python3"

    if [ ! -f "$script_dir/scripts/slack_bridge.py" ]; then
        echo "[$(date)] [SKIP] scripts/slack_bridge.py が無い。起動せず。"
        return 0
    fi
    if [ ! -x "$python" ]; then
        echo "[$(date)] [SKIP] .venv/bin/python3 が無い。slack_bridge は起動せず。"
        return 0
    fi

    if pgrep -f "^$python $script_dir/scripts/slack_bridge\.py run( |\$)" >/dev/null 2>&1; then
        echo "[$(date)] [OK] slack_bridge は稼働中。二重起動せず。"
        return 0
    fi

    mkdir -p "$(dirname "$log_file")"
    nohup setsid "$python" "$script_dir/scripts/slack_bridge.py" run < /dev/null >> "$log_file" 2>&1 9>&- &
    disown
    echo "[$(date)] [START] slack_bridge を起動した。"
}

# cmd_113 Part1-B可視化バグ修正: watcher_supervisor.shはpreflight_check.sh実行と
# 全エージェント分のwatcher起動ループを実行するため、起動直後の単発pgrepでは
# 対象プロセスのPIDをまだ検出できずdashboard.mdに「未起動」と誤表示される
# 競合状態があった。ポーリングで待つ。
wait_for_process_pid() {
    local pattern="$1"
    local timeout_sec="${2:-10}"
    local waited=0
    local pid=""

    while [ "$waited" -lt "$timeout_sec" ]; do
        pid="$(pgrep -f "$pattern" | head -1)"
        if [ -n "$pid" ]; then
            echo "$pid"
            return 0
        fi
        sleep 1
        waited=$((waited + 1))
    done
    return 1
}

# cmd_116 S-2: WATCHER_STATUS虚偽表示の恒久修正。
#
# 根本原因: wait_for_process_pid()のタイムアウト(=pgrepで見つからない)を
# 呼び出し側(shutsujin_departure.sh)が無条件で「未起動」という確定断定文字列に
# フォールバックしていた(`${_pid:-未起動}`)。pgrep -f はパターン照合方式のため
# cmd_086/093で二度実例のあるペイン文字列照合不一致等により「見つからない」が
# 「実際に停止している」を意味するとは限らない。にもかかわらず確定値「未起動」を
# 表示すると、本当のサイレント死が起きた際に「またいつもの誤検知か」と無視される
# 狼少年化を招く(Part1本来の目的を損なう)。
#
# 対策: pgrep自体が異常終了(no such option/regex構文エラー等、rc>=2)した場合は
# 「判定不能」として`unknown`を返す。pgrepが正常動作(rc 0/1)した上でタイムアウト
# まで一度も見つからなければ、そのときに限り「停止中」と断定する。
watcher_status_display() {
    local pattern="$1"
    local timeout_sec="${2:-10}"
    local waited=0
    local pid=""
    local pgrep_out=""
    local pgrep_rc=0

    while [ "$waited" -lt "$timeout_sec" ]; do
        pgrep_out="$(pgrep -f "$pattern" 2>/dev/null)"
        pgrep_rc=$?
        pid="$(printf '%s\n' "$pgrep_out" | head -1)"
        if [ -n "$pid" ]; then
            echo "稼働中(PID=${pid})"
            return 0
        fi
        if [ "$pgrep_rc" -ge 2 ]; then
            echo "unknown"
            return 2
        fi
        sleep 1
        waited=$((waited + 1))
    done
    echo "停止中"
    return 1
}
