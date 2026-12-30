#!/usr/bin/env bats
# scripts/fleet_check.sh (cmd_554): tmux, pgrep, ps, docker and claude are stubs on PATH, the logs and the
# process table live under BATS_TEST_TMPDIR. The real camp is never read.

PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
CHECK="$PROJECT_ROOT/scripts/fleet_check.sh"
FIX="$PROJECT_ROOT/tests/fixtures/claude_screens"
AGENTS="karo ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7 gunshi shogun"
SECRET="FAKE-TOPIC-MUST-NOT-SHOW"

setup() {
    export FAKE="$BATS_TEST_TMPDIR/fake"
    export FLEET_ROOT="$BATS_TEST_TMPDIR/root"
    export FLEET_PROC="$FAKE/proc"
    export FLEET_DOCKER_TIMEOUT=1
    export FLEET_WAIT_INTERVAL=1
    export AGENT_REGISTRY_SETTINGS="$FAKE/no-such-settings.yaml"
    export CLI_ADAPTER_SETTINGS="$FAKE/settings.yaml"
    unset TMUX TMUX_PANE
    mkdir -p "$FAKE/bin" "$FAKE/proc" "$FLEET_ROOT/logs"
    printf 'cli:\n  default: claude\n' > "$CLI_ADAPTER_SETTINGS"
    echo up > "$FAKE/docker_state"
    echo true > "$FAKE/loggedin"
    : > "$FAKE/keys"

    cat > "$FAKE/bin/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    list-panes) cat "$FAKE/panes" ;;
    capture-pane)
        while [ $# -gt 0 ]; do [ "$1" = "-t" ] && id="$2"; shift; done
        cat "$FAKE/screen_${id#%}" ;;
    *) echo "$*" >> "$FAKE/keys" ;;
esac
EOF
    cat > "$FAKE/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
pat="${@: -1}"
rc=1
while read -r pid ppid args; do
    if [[ -n "$pid" && "$args" =~ $pat ]]; then echo "$pid"; rc=0; fi
done < "$FAKE/procs"
exit $rc
EOF
    cat > "$FAKE/bin/ps" <<'EOF'
#!/usr/bin/env bash
awk -v p="${@: -1}" '$1 == p { print $2; f = 1 } END { exit !f }' "$FAKE/procs"
EOF
    cat > "$FAKE/bin/docker" <<'EOF'
#!/usr/bin/env bash
case "$(cat "$FAKE/docker_state")" in
    up) echo 29.0.0 ;;
    hang) exec sleep 5 ;;
    *) exit 1 ;;
esac
EOF
    cat > "$FAKE/bin/claude" <<'EOF'
#!/usr/bin/env bash
echo "{\"loggedIn\": $(cat "$FAKE/loggedin"), \"email\": \"nobody@example.invalid\"}"
EOF
    chmod +x "$FAKE/bin/"*
    export PATH="$FAKE/bin:$PATH"

    make_camp
}

# a healthy camp: ten panes with a waiting screen, ten watchers on one version, the four loops, one subshell
make_camp() {
    local a i=0
    : > "$FAKE/panes"
    : > "$FAKE/procs"
    for a in $AGENTS; do
        printf '%%%s|%s|claude|0|multiagent:agents.%s\n' "$i" "$a" "$i" >> "$FAKE/panes"
        cp "$FIX/idle_placeholder.ansi" "$FAKE/screen_$i"
        printf '%s 10 bash scripts/inbox_watcher.sh %s multiagent:agents.%s claude\n' "$((100 + i))" "$a" "$i" >> "$FAKE/procs"
        log_commit "$a" abc1234 0 "$((100 + i))"
        i=$((i + 1))
    done
    {
        echo "200 10 bash $FLEET_ROOT/scripts/watcher_supervisor.sh"
        echo "201 10 bash $FLEET_ROOT/scripts/ntfy_listener.sh"
        echo "202 201 bash $FLEET_ROOT/scripts/ntfy_listener.sh"
        echo "203 10 bash $FLEET_ROOT/scripts/factory/schedule-daily --loop"
        echo "204 10 bash $FLEET_ROOT/scripts/factory/schedule-guard --loop"
        echo "205 201 curl -s https://ntfy.sh/$SECRET/json"
    } >> "$FAKE/procs"
}

log_commit() { # <agent> <head> <dirty> <pid>
    echo "[Wed] [WATCHER-COMMIT] agent=$1 head=$2 dirty=$3 pid=$4 — version" >> "$FLEET_ROOT/logs/inbox_watcher_$1.log"
}

drop_proc() { # <pid>
    grep -v "^$1 " "$FAKE/procs" > "$FAKE/procs.new"
    mv "$FAKE/procs.new" "$FAKE/procs"
}

set_screen() { cp "$1" "$FAKE/screen_$2"; }

box_screen() { # <file> <line above> <text in the box>
    {
        echo "$2"
        echo "────────────────────────────────────────"
        echo "❯ $3"
        echo "────────────────────────────────────────"
        echo "  ⏵⏵ bypass permissions on"
    } > "$1"
}

run_check() { run timeout 40 bash "$CHECK" "$@"; }

has() { [[ "$output" == *"$1"* ]] || { echo "missing: $1"; echo "$output"; return 1; }; }
lacks() { [[ "$output" != *"$1"* ]] || { echo "unexpected: $1"; echo "$output"; return 1; }; }
last_is() { [ "${lines[-1]}" = "$1" ] || { echo "$output"; return 1; }; }

one_ng() { # the run failed with exactly one NG line, and it is this item
    [ "$status" -eq 1 ] || { echo "status=$status"; echo "$output"; return 1; }
    last_is "fleet=ng ng=1"
    has "NG $1: "
}

@test "everything healthy: fleet=ok, exit 0, versions shown, nothing typed" {
    run_check
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    last_is "fleet=ok ng=0"
    [ "${#lines[@]}" -eq 29 ] || { echo "${#lines[@]}"; echo "$output"; return 1; }
    has "OK watcher.version: 10 席とも head=abc1234"
    has "OK docker: 答える(版=29.0.0)"
    has "OK ntfy_listener: 動いている(pid=201)"
    lacks "$SECRET"
    lacks "example.invalid"
    [ ! -s "$FAKE/keys" ]
}

@test "a working screen and a typed-but-unsent line are both OK" {
    set_screen "$FIX/working_tool.ansi" 0
    set_screen "$FIX/typed_text.ansi" 9
    run_check
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    has "OK seat.karo: 働いている姿"
}

@test "a seat that fell back to the shell: NG with a line that restarts only that pane" {
    sed -i 's/^%3|ashigaru3|claude|/%3|ashigaru3|bash|/' "$FAKE/panes"
    run_check
    one_ng seat.ashigaru3
    has "素の shell(bash"
    has "打つ: tmux send-keys -t '%3'"
    has "claude"
    lacks "shutsujin_departure.sh"
}

@test "one seat's pane is gone: the departure script is not offered" {
    sed -i '/|ashigaru3|/d' "$FAKE/panes"
    run_check
    one_ng seat.ashigaru3
    has "出陣の打ち直しは動いている席も消すので打たない"
}

@test "no pane at all: every seat is NG and the departure script is offered" {
    : > "$FAKE/panes"
    run_check
    [ "$status" -eq 1 ]
    last_is "fleet=ng ng=10"
    has "bash shutsujin_departure.sh"
}

@test "a seat that asks for a login is NG" {
    box_screen "$FAKE/screen_2" "  Not logged in · Run /login" ""
    run_check
    one_ng seat.ashigaru2
    has "画面がログインを求めている"
    has "claude auth login"
}

@test "a login chooser without an input box is NG" {
    printf 'Select login method:\n\n  1. Claude account\n  2. Console account\n' > "$FAKE/screen_2"
    run_check
    one_ng seat.ashigaru2
}

@test "a confirmation screen is NG" {
    set_screen "$FIX/confirm_bash.ansi" 4
    run_check
    one_ng seat.ashigaru4
    has "確認の画面"
    has "tmux attach -t multiagent"
}

@test "an empty screen is NG" {
    : > "$FAKE/screen_8"
    run_check
    one_ng seat.gunshi
    has "入力欄が読めない"
}

@test "claude auth status says logged out" {
    echo false > "$FAKE/loggedin"
    run_check
    one_ng login
}

@test "a missing watcher: with the supervisor alive, wait for it" {
    drop_proc 101
    run_check
    [ "$status" -eq 1 ]
    last_is "fleet=ng ng=2"
    has "NG watcher.ashigaru1: 見張り役が無い"
    has "5 秒ごとに起こし直す"
    has "NG watcher.version: 版を読めた席が 9 / 10"
}

@test "no supervisor: NG with the line that starts it" {
    drop_proc 200
    run_check
    one_ng watcher_supervisor
    has "start_watcher_supervisor_if_missing"
}

@test "two watchers for one seat" {
    echo "150 10 bash scripts/inbox_watcher.sh karo multiagent:agents.0 claude" >> "$FAKE/procs"
    run_check
    [ "$status" -eq 1 ]
    has "NG watcher.karo: 見張り役が 2 つ以上(pid=100 150)"
}

@test "the last version line belongs to an older process" {
    drop_proc 102
    echo "152 10 bash scripts/inbox_watcher.sh ashigaru2 multiagent:agents.2 claude" >> "$FAKE/procs"
    run_check
    [ "$status" -eq 1 ]
    has "NG watcher.ashigaru2: log の最後の版の行は別の process の物(log の pid=102・今の pid=152)"
}

@test "split versions name the minority and its pid" {
    log_commit ashigaru5 fff9999 0 105
    run_check
    one_ng watcher.version
    has "版が割れた"
    has "head=fff9999 は ashigaru5"
    has "打つ: kill 105 "
}

@test "dirty=1 is NG" {
    log_commit gunshi abc1234 1 108
    run_check
    one_ng watcher.gunshi
    has "dirty=1"
}

@test "no ntfy listener" {
    drop_proc 201
    drop_proc 202
    run_check
    one_ng ntfy_listener
    has "nohup bash"
}

@test "no schedule loops" {
    drop_proc 203
    drop_proc 204
    run_check
    [ "$status" -eq 1 ]
    last_is "fleet=ng ng=2"
    has "start_schedule_daily_if_missing"
    has "start_schedule_guard_if_missing"
}

@test "copies of the scripts run from somewhere else are not counted" {
    echo "300 10 bash /tmp/elsewhere/scripts/ntfy_listener.sh" >> "$FAKE/procs"
    echo "301 10 bash scripts/inbox_watcher.sh karo test:0.0 claude" >> "$FAKE/procs"
    mkdir -p "$FAKE/proc/301"
    ln -s "$BATS_TEST_TMPDIR" "$FAKE/proc/301/cwd"
    run_check
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    has "OK ntfy_listener: 動いている(pid=201)"
}

@test "docker does not answer: NG within the limit, with the hint" {
    echo hang > "$FAKE/docker_state"
    run_check
    one_ng docker
    has "1 秒の内に答えない"
    has "Docker Desktop"
}

@test "--wait ends as soon as everything is OK" {
    echo down > "$FAKE/docker_state"
    ( sleep 3; echo up > "$FAKE/docker_state" ) 3>&- &
    local begin=$SECONDS
    run_check --wait 30
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    last_is "fleet=ok ng=0"
    [ $((SECONDS - begin)) -ge 3 ]
    [ $((SECONDS - begin)) -lt 25 ]
}

@test "--wait gives up at its limit" {
    echo down > "$FAKE/docker_state"
    local begin=$SECONDS
    run_check --wait 2
    one_ng docker
    [ $((SECONDS - begin)) -ge 2 ]
    [ $((SECONDS - begin)) -lt 25 ]
}

@test "a bad argument ends with fleet=ng" {
    run_check --wait soon
    [ "$status" -eq 1 ]
    last_is "fleet=ng ng=1"
}

@test "the printed text holds no word the watcher reads as a confirmation, a running turn or a missing login" {
    : > "$FAKE/panes"
    : > "$FAKE/procs"
    echo false > "$FAKE/loggedin"
    echo down > "$FAKE/docker_state"
    run_check
    [ "$status" -eq 1 ]
    local re='Esc to cancel|Do you want to |\(y/n\)|\[Y/n\]|\[y/N\]|Press Enter to|Enter to confirm|Not logged in|esc to |ctrl\+c to |…[[:space:]]*\(|\.\.\.[[:space:]]*\(|Compacting conversation'
    run grep -ciE "$re" <<< "$output"
    [ "$output" = "0" ]
}

# ── cmd_554: github_bell の 1 項 ──

bell_flag() { # <the value written after github_bell:>
    mkdir -p "$FLEET_ROOT/config"
    printf 'features:\n  github_bell: %s\n' "$1" > "$FLEET_ROOT/config/settings.yaml"
}

@test "github_bell: no settings, off, or an unknown value is OK off (nothing is asked to run)" {
    run_check
    has "OK github_bell: off"
    local v
    for v in off yes '"off"' ''; do
        bell_flag "$v"
        run_check
        has "OK github_bell: off"
        [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    done
}

@test "github_bell: on with the receiver running is OK" {
    bell_flag 'on   # the flag'
    echo "206 10 bash $FLEET_ROOT/scripts/github_bell_listener.sh" >> "$FAKE/procs"
    run_check
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    has "OK github_bell: 動いている(pid=206)"
}

@test "github_bell: on with no receiver is NG with the line that starts it" {
    bell_flag on
    run_check
    one_ng github_bell
    has "動いていない"
    has "start_github_bell_if_missing"
}
