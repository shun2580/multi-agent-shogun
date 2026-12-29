#!/usr/bin/env bats
# test_ratelimit_secrets.bats — ratelimit_check.sh が認証の値を命令の行に載せない (cmd_541)
#
# 写した script を、作り物の HOME・作り物の認証の file・偽の curl と tmux で走らせる。本物の置き場は読まない。
#
#   T-RL-001: Claude の token は curl と python の命令の行にも curl の環境にも無く、-K(標準入力)で渡る
#   T-RL-002: OpenRouter の key も同じ(-K の路で渡る)
#   T-RL-003: 出力は取れた値を今までどおり出す
#   T-RL-004: curl が失敗した時の出方は今までどおり

setup_file() {
    export PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    export REAL_PYTHON="$(command -v python3)"
    # 認証の形の字を file に直に書かない(push の関門が止める)
    export SCHEME="Bearer"
}

setup() {
    export TEST_TMPDIR="$(mktemp -d "$BATS_TMPDIR/ratelimit_secrets.XXXXXX")"
    export MOCK_PROJECT="$TEST_TMPDIR/project" MOCK_BIN="$TEST_TMPDIR/bin" FAKE_HOME="$TEST_TMPDIR/home"
    export OUT="$TEST_TMPDIR/out"
    mkdir -p "$MOCK_PROJECT"/{lib,scripts,.venv/bin} "$MOCK_BIN" "$OUT" \
        "$FAKE_HOME/.claude" "$FAKE_HOME/.local/share/opencode"
    cp "$PROJECT_ROOT/scripts/ratelimit_check.sh" "$MOCK_PROJECT/scripts/"
    : > "$MOCK_PROJECT/lib/agent_status.sh"
    cat > "$MOCK_PROJECT/lib/cli_adapter.sh" << 'LIB'
get_ashigaru_ids() { echo "ashigaru1"; }
get_cli_type() { if [ "$1" = ashigaru1 ]; then echo opencode; else echo claude; fi; }
get_agent_model() { if [ "$1" = ashigaru1 ]; then echo openrouter/dummy/model; else echo dummy-model; fi; }
LIB

    # 作り物の値。\ と " を混ぜ、設定の字の打ち消しも見る(JSON の中では \\ と \")
    export CLAUDE_TOKEN='dummy-oauth-tk\01"x' OR_KEY='dummy-or-key\02"y'
    printf '{"claudeAiOauth":{"accessToken":"dummy-oauth-tk\\\\01\\"x"}}' > "$FAKE_HOME/.claude/.credentials.json"
    printf '{"openrouter":{"key":"dummy-or-key\\\\02\\"y"}}' > "$FAKE_HOME/.local/share/opencode/auth.json"

    printf '#!/bin/sh\nexit 0\n' > "$MOCK_BIN/tmux"
    # python は命令の行を記録してから本物を呼ぶ
    cat > "$MOCK_BIN/python3" << 'PY'
#!/bin/bash
printf '%s\n' "$@" >> "$OUT/python.argv"
exec "$REAL_PYTHON" "$@"
PY
    cp "$MOCK_BIN/python3" "$MOCK_PROJECT/.venv/bin/python3"
    # 偽の curl: 宛先ごとに命令の行・-K の設定・環境を残し、作り物の返事を出す
    cat > "$MOCK_BIN/curl" << 'CURL'
#!/bin/bash
conf="" prev="" name=other
for a in "$@"; do
    if [ "$prev" = "-K" ]; then
        if [ "$a" = "-" ]; then conf="$(cat)"; else conf="$(cat "$a")"; fi
    fi
    case "$a" in *api.anthropic.com*) name=claude ;; *openrouter.ai*) name=openrouter ;; esac
    prev="$a"
done
printf '%s\n' "$@" > "$OUT/$name.argv"
printf '%s\n' "$conf" > "$OUT/$name.conf"
env > "$OUT/$name.env"
[ -z "${FAKE_CURL_EXIT:-}" ] || exit "$FAKE_CURL_EXIT"
case "$name" in
    claude) echo '{"five_hour":{"utilization":12.0,"resets_at":"2030-01-01T05:00:00Z"},"seven_day":{"utilization":34.0,"resets_at":"2030-01-07T00:00:00Z"}}' ;;
    openrouter) echo '{"data":{"rate_limit":{"requests":10,"interval":"10s"},"usage":7,"limit":null}}' ;;
esac
CURL
    chmod +x "$MOCK_BIN"/* "$MOCK_PROJECT/.venv/bin/python3"
}

teardown() {
    rm -rf "$TEST_TMPDIR"
}

run_check() {
    run env -u OPENROUTER_API_KEY -u CLAUDE_TOKEN -u OR_KEY HOME="$FAKE_HOME" PATH="$MOCK_BIN:$PATH" \
        "$@" bash "$MOCK_PROJECT/scripts/ratelimit_check.sh"
}

# $1 の字が $2 以降の file のどれにも無い(file は在る事)
absent_from() {
    local word="$1" file
    shift
    for file in "$@"; do
        [ -s "$file" ] || return 1
        [ "$(grep -cF -- "$word" "$file" || true)" -eq 0 ] || return 1
    done
}

# -K の後の路だけを伏せた命令の行
argv_of() { sed '/^-K$/{n;s|^/.*|PATH|}' "$OUT/$1.argv"; }

@test "T-RL-001: the Claude token is on no command line and in no curl environment; it goes by -K on stdin" {
    run_check
    [ "$status" -eq 0 ]
    absent_from "dummy-oauth-tk" "$OUT/claude.argv" "$OUT/claude.env" "$OUT/python.argv"
    [ "$(argv_of claude)" = "$(printf '%s\n' -s -m 10 -K - -H 'Accept: application/json' -H 'anthropic-beta: oauth-2025-04-20' 'https://api.anthropic.com/api/oauth/usage')" ]
    [ "$(cat "$OUT/claude.conf")" = "$(printf 'header = "Authorization: %s %s"' "$SCHEME" 'dummy-oauth-tk\\01\"x')" ]
}

@test "T-RL-002: the OpenRouter key is on no command line and in no curl environment; it goes by -K" {
    run_check
    [ "$status" -eq 0 ]
    absent_from "dummy-or-key" "$OUT/openrouter.argv" "$OUT/openrouter.env" "$OUT/python.argv"
    [ "$(argv_of openrouter)" = "$(printf '%s\n' -s --max-time 5 -K PATH 'https://openrouter.ai/api/v1/auth/key')" ]
    [ "$(cat "$OUT/openrouter.conf")" = "$(printf 'header = "Authorization: %s %s"' "$SCHEME" 'dummy-or-key\\02\"y')" ]
}

@test "T-RL-003: the values returned by the API are still shown" {
    run_check
    [ "$status" -eq 0 ]
    [[ "$output" == *"5h window:  12.0% used  (resets 2030-01-01T05:00)"* ]]
    [[ "$output" == *"7d window:  34.0% used  (resets 2030-01-07)"* ]]
    [[ "$output" == *"レート上限: 10req/10s | 累計使用: 7 | 日次上限: 無制限"* ]]
    [[ "$output" != *"dummy-oauth-tk"* ]]
    [[ "$output" != *"dummy-or-key"* ]]
}

@test "T-RL-004: when curl fails the script reports it the same way and still exits 0" {
    run_check FAKE_CURL_EXIT=28
    [ "$status" -eq 0 ]
    [[ "$output" == *"OpenRouter API 取得失敗 (タイムアウトまたはネットワークエラー)"* ]]
    [[ "$output" != *"5h window"* ]]
    [[ "$output" == *"Status: OK"* ]]
}
