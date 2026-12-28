#!/usr/bin/env bats
# The idle cycle's clean-up C-u (cmd_541): a Claude pane whose input box is provably empty gets no key, because
# the repaint it causes keeps wsl_state.sh from ever seeing a quiet pane. Everything else keeps the key.
# Both sites of process_unread are exercised: the timeout fast path and the full-read path (startup / event).

setup_file() {
    export PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    export WATCHER_SCRIPT="$PROJECT_ROOT/scripts/inbox_watcher.sh"
    [ -f "$WATCHER_SCRIPT" ] || return 1
    "$PROJECT_ROOT/.venv/bin/python3" -c "import yaml" 2>/dev/null || return 1
}

setup() {
    export T="$BATS_TEST_TMPDIR"
    export MOCK_LOG="$T/tmux_calls.log" MOCK_SCREEN="$T/screen" MOCK_PANE_CLI="" MOCK_PANE_ACTIVE=""
    : > "$MOCK_LOG"
    mkdir -p "$T/root/config" "$T/queue/inbox" "$T/queue/tasks" "$T/flags"
    ln -s "$PROJECT_ROOT/lib" "$T/root/lib"
    ln -s "$PROJECT_ROOT/scripts" "$T/root/scripts"
    ln -s "$PROJECT_ROOT/.venv" "$T/root/.venv"
    : > "$T/root/config/settings.yaml"
    RULE='────────────────────────────────────────'
    STATUS='  ⏵⏵ bypass permissions on (shift+tab to cycle)'
}

# screen <input box rows...> — a Claude screen with the given rows between the two rules of the input box
screen() {
    { printf '⏺ done.\n\n%s\n' "$RULE"; printf '%s\n' "$@"; printf '%s\n%s\n' "$RULE" "$STATUS"; } > "$MOCK_SCREEN"
}

# cycle <agent> <cli> <timeout|startup> — one watcher cycle with nothing unread
cycle() {
    local agent="$1" cli="$2" trigger="$3"
    printf 'messages:\n- content: x\n  from: karo\n  id: m1\n  read: true\n  timestamp: "2026-10-12T22:00:00"\n  type: info\n' \
        > "$T/queue/inbox/$agent.yaml"
    touch "$T/flags/shogun_idle_$agent"
    cat > "$T/harness.sh" <<HARNESS
AGENT_ID="$agent"
PANE_TARGET="test:0.0"
CLI_TYPE="$cli"
INBOX="$T/queue/inbox/$agent.yaml"
LOCKFILE="\${INBOX}.lock"
SCRIPT_DIR="$T/root"
export IDLE_FLAG_DIR="$T/flags" BUSYGUARD_STATE_DIR="$T/watcher_busy"
tmux() {
    echo "tmux \$*" >> "$MOCK_LOG"
    case "\$1" in
        capture-pane) cat "$MOCK_SCREEN" ;;
        show-options) echo "\${MOCK_PANE_CLI:-}" ;;
        display-message) case "\$*" in *pane_active*) echo "\${MOCK_PANE_ACTIVE:-0}" ;; *) echo mock ;; esac ;;
    esac
    return 0
}
timeout() { shift; "\$@"; }
pgrep() { return 1; }
sleep() { :; }
export __INBOX_WATCHER_TESTING__=1
source "$WATCHER_SCRIPT"
process_unread $trigger
HARNESS
    run bash "$T/harness.sh"
    [ "$status" -eq 0 ]
    # the cycle reached the screen or the key: a run that did nothing must not pass as "no key"
    [ "$agent" = shogun ] && [ "${MOCK_PANE_ACTIVE:-0}" = 1 ] || grep -q 'capture-pane' "$MOCK_LOG"
}

keys() { grep -c 'send-keys' "$MOCK_LOG" || true; }
cu_only() { [ "$(keys)" -eq 1 ] && grep -q 'send-keys -t test:0.0 C-u' "$MOCK_LOG"; }

@test "T-CK-01: Claude, empty box, timeout cycle: no key" {
    screen '❯ '
    cycle ashigaru1 claude timeout
    [ "$(keys)" -eq 0 ]
}

@test "T-CK-02: Claude, empty box, startup/event cycle: no key" {
    screen '❯ '
    cycle ashigaru1 claude startup
    [ "$(keys)" -eq 0 ]
}

@test "T-CK-03: Claude, a dim suggestion only counts as empty: no key at either site" {
    screen "$(printf '❯ \e[2mTry "fix lint errors"\e[0m')"
    cycle ashigaru1 claude timeout
    [ "$(keys)" -eq 0 ]
    cycle ashigaru1 claude startup
    [ "$(keys)" -eq 0 ]
}

@test "T-CK-04: Claude, our own nudge left in the box, timeout cycle: C-u" {
    screen '❯ inbox3'
    cycle ashigaru1 claude timeout
    cu_only
}

@test "T-CK-05: Claude, our own nudge left in the box, startup/event cycle: C-u" {
    screen '❯ inbox3'
    cycle ashigaru1 claude startup
    cu_only
}

@test "T-CK-06: no readable input frame (cannot tell): C-u as before at both sites" {
    printf 'done.\n❯ \n' > "$MOCK_SCREEN"
    cycle ashigaru1 claude timeout
    cu_only
    : > "$MOCK_LOG"
    cycle ashigaru1 claude startup
    cu_only
}

@test "T-CK-07: a box of two blank rows is not provably empty: C-u as before at both sites" {
    screen '❯ ' ''
    cycle ashigaru1 claude timeout
    cu_only
    : > "$MOCK_LOG"
    cycle ashigaru1 claude startup
    cu_only
}

@test "T-CK-08: another person's text: left to the gate as before (withheld, no key) at both sites" {
    screen '❯ deploy it tonight'
    cycle ashigaru1 claude timeout
    [ "$(keys)" -eq 0 ]
    echo "$output" | grep -q 'KEY-WITHHELD.*port=clear-input'
    cycle ashigaru1 claude startup
    [ "$(keys)" -eq 0 ]
    echo "$output" | grep -q 'KEY-WITHHELD.*port=clear-input'
}

@test "T-CK-09: a CLI other than Claude keeps the C-u on an empty box, at both sites" {
    screen '› '
    export MOCK_PANE_CLI=codex
    cycle ashigaru1 codex timeout
    cu_only
    : > "$MOCK_LOG"
    cycle ashigaru1 codex startup
    cu_only
}

@test "T-CK-10: shogun pane in use: no key, whatever the box holds" {
    screen '❯ inbox3'
    export MOCK_PANE_ACTIVE=1
    cycle shogun claude timeout
    [ "$(keys)" -eq 0 ]
    cycle shogun claude startup
    [ "$(keys)" -eq 0 ]
}

@test "T-CK-11: shogun pane not in use: residue gets C-u, an empty box gets no key" {
    screen '❯ inbox3'
    cycle shogun claude timeout
    cu_only
    : > "$MOCK_LOG"
    screen '❯ '
    cycle shogun claude timeout
    cycle shogun claude startup
    [ "$(keys)" -eq 0 ]
}
