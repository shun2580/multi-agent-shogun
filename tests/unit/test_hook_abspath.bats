#!/usr/bin/env bats
# cmd_319: .claude/settings.json の hook 5つが、作業の場所(cwd)に依らず台本へ届くこと。
#
# 旧: "bash scripts/<名>.sh"(相対の路)は cwd が本陣の根でないと台本が見つからず
#     bash が 127 で終わる。公式の頁では 0・2 以外の終了コードは non-blocking で、
#     行為は通る → push の止め(pretooluse_git_push_block)が黙って抜ける穴だった。
# 新: bash "${CLAUDE_PROJECT_DIR}"/scripts/<名>.sh(公式の shell 形式・引用符つき)。
#     push の止めだけ `|| exit 2`(公式: 終了コード2=拒否)と "onFailure": "block"
#     (公式: v2.1.295以降・台本が起動できぬ時も行為を止める)を併せ持つ(fail-closed)。
#
# 公式: https://code.claude.com/docs/en/hooks (確認 2026-11-30)
# Claude Code は shell 形式の command を Linux では `sh -c` で走らせ、
# CLAUDE_PROJECT_DIR を環境変数として渡す。本試験はそれを `env ... sh -c` で写す。

bats_require_minimum_version 1.5.0

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    SETTINGS_JSON="$PROJECT_ROOT/.claude/settings.json"
    TEST_TMP="$(mktemp -d)"
    EMPTY_CWD="$TEST_TMP/empty_cwd"      # scripts/ の無い作業の場所
    FIXTURE="$TEST_TMP/fixture_project"  # 台本の代わりに印を残す置き場
    BARE="$TEST_TMP/bare_project"        # scripts/ の無い置き場(台本の欠け)
    mkdir -p "$EMPTY_CWD" "$FIXTURE/scripts" "$BARE"
    MARKER_LOG="$TEST_TMP/markers.log"
    : > "$MARKER_LOG"
    for n in session_start_hook stop_hook_inbox pretooluse_clear_idle \
             pretooluse_yaml_guard pretooluse_git_push_block; do
        cat > "$FIXTURE/scripts/$n.sh" <<EOF
#!/usr/bin/env bash
echo "REACHED $n cwd=\$PWD" >> "$MARKER_LOG"
exit 0
EOF
    done
    PY="$(command -v python3)"
}

teardown() {
    rm -rf "$TEST_TMP"
}

# settings.json から、台本名を含む command 文字列を取り出す。
get_cmd() {
    "$PY" -I - "$SETTINGS_JSON" "$1" <<'PYEOF'
import json, sys
settings = json.load(open(sys.argv[1], encoding="utf-8"))
hits = []
for entries in settings["hooks"].values():
    for entry in entries:
        for h in entry["hooks"]:
            if sys.argv[2] in h["command"]:
                hits.append(h["command"])
assert len(hits) == 1, f"expected exactly one command for {sys.argv[2]}, got {hits}"
print(hits[0])
PYEOF
}

# settings.json から、台本名を含む hook の指定フィールドを取り出す(無ければ MISSING)。
get_field() {
    "$PY" -I - "$SETTINGS_JSON" "$1" "$2" <<'PYEOF'
import json, sys
settings = json.load(open(sys.argv[1], encoding="utf-8"))
for entries in settings["hooks"].values():
    for entry in entries:
        for h in entry["hooks"]:
            if sys.argv[2] in h["command"]:
                print(h.get(sys.argv[3], "MISSING"))
                sys.exit(0)
sys.exit(1)
PYEOF
}

# Claude Code の shell 形式を写して走らせる: cwd=$1・CLAUDE_PROJECT_DIR=$2(空文字なら未設定)・
# command=$3・stdin=$4。tmux 由来の変数は外す(生きた陣の pane を覗かぬため)。
run_hook_cmd() {
    local cwd="$1" proj="$2" cmd="$3" input="${4:-{\}}"
    cd "$cwd" || return 1
    if [ -n "$proj" ]; then
        printf '%s' "$input" | env -u TMUX -u TMUX_PANE CLAUDE_PROJECT_DIR="$proj" sh -c "$cmd"
    else
        printf '%s' "$input" | env -u TMUX -u TMUX_PANE -u CLAUDE_PROJECT_DIR sh -c "$cmd"
    fi
}

SCRIPTS=(session_start_hook stop_hook_inbox pretooluse_clear_idle pretooluse_yaml_guard pretooluse_git_push_block)

# ─── 静的: 相対の路が残っていないこと ───

@test "no hook command in settings.json uses the relative 'bash scripts/' path" {
    run grep -n '"command": "bash scripts/' "$SETTINGS_JSON"
    [ "$status" -eq 1 ]
}

@test "all five hook commands use \${CLAUDE_PROJECT_DIR} in double quotes" {
    for n in "${SCRIPTS[@]}"; do
        cmd="$(get_cmd "$n.sh")"
        [[ "$cmd" == *'"${CLAUDE_PROJECT_DIR}"/scripts/'"$n.sh"* ]] || {
            echo "unexpected command for $n: $cmd"; return 1; }
    done
}

# ─── 動的: scripts/ の無い cwd から各 command が台本に届く ───

@test "regression: the old relative command cannot reach the script from a cwd without scripts/" {
    run -127 run_hook_cmd "$EMPTY_CWD" "$FIXTURE" "bash scripts/pretooluse_git_push_block.sh"
}

@test "each of the five commands reaches its script from a cwd that has no scripts/" {
    for n in "${SCRIPTS[@]}"; do
        : > "$MARKER_LOG"
        run run_hook_cmd "$EMPTY_CWD" "$FIXTURE" "$(get_cmd "$n.sh")"
        [ "$status" -eq 0 ] || { echo "$n exit=$status out=$output"; return 1; }
        grep -qF "REACHED $n cwd=$EMPTY_CWD" "$MARKER_LOG" || {
            echo "marker missing for $n:"; cat "$MARKER_LOG"; return 1; }
    done
}

@test "the real scripts also run (exit 0, no 127) from a cwd without scripts/" {
    export IDLE_FLAG_DIR="$TEST_TMP/idle"; mkdir -p "$IDLE_FLAG_DIR"
    export YAML_GUARD_SETTINGS="$TEST_TMP/off.yaml"
    printf 'features:\n  yaml_guard_enabled: off\n  git_push_block_enabled: off\n' > "$YAML_GUARD_SETTINGS"
    export YAML_GUARD_LOG="$TEST_TMP/yg.log"
    export GIT_PUSH_BLOCK_SETTINGS="$YAML_GUARD_SETTINGS" GIT_PUSH_BLOCK_LOG="$TEST_TMP/pb.log"
    for n in "${SCRIPTS[@]}"; do
        run run_hook_cmd "$EMPTY_CWD" "$PROJECT_ROOT" "$(get_cmd "$n.sh")"
        [ "$status" -eq 0 ] || { echo "$n exit=$status out=$output"; return 1; }
    done
}

# ─── push の止め: 実物で deny が出る・台本の欠けで通さぬ ───

@test "real push block still denies an unapproved git push when run from a cwd without scripts/" {
    export GIT_PUSH_BLOCK_SETTINGS="$TEST_TMP/enforce.yaml"
    printf 'features:\n  git_push_block_enabled: enforce\n' > "$GIT_PUSH_BLOCK_SETTINGS"
    export GIT_PUSH_BLOCK_LOG="$TEST_TMP/pb.log" GIT_PUSH_BLOCK_PYTHON="$PY"
    export GIT_PUSH_BLOCK_NTFY_SCRIPT="$TEST_TMP/no_ntfy.sh"
    run run_hook_cmd "$EMPTY_CWD" "$PROJECT_ROOT" "$(get_cmd pretooluse_git_push_block.sh)" \
        '{"tool_name":"Bash","session_id":"t","tool_input":{"command":"git push origin main"}}'
    [ "$status" -eq 0 ]
    [[ "$output" == *'"permissionDecision": "deny"'* ]]
}

@test "real push block lets a push through when PUSH_APPROVED=1 is in the hook environment" {
    export GIT_PUSH_BLOCK_SETTINGS="$TEST_TMP/enforce.yaml"
    printf 'features:\n  git_push_block_enabled: enforce\n' > "$GIT_PUSH_BLOCK_SETTINGS"
    export GIT_PUSH_BLOCK_LOG="$TEST_TMP/pb.log" GIT_PUSH_BLOCK_PYTHON="$PY" PUSH_APPROVED=1
    run run_hook_cmd "$EMPTY_CWD" "$PROJECT_ROOT" "$(get_cmd pretooluse_git_push_block.sh)" \
        '{"tool_name":"Bash","session_id":"t","tool_input":{"command":"git push origin main"}}'
    [ "$status" -eq 0 ]
    [[ "$output" != *deny* ]]
}

@test "push block fails closed (exit 2) when the script is missing from the project dir" {
    run run_hook_cmd "$EMPTY_CWD" "$BARE" "$(get_cmd pretooluse_git_push_block.sh)"
    [ "$status" -eq 2 ]
}

@test "push block fails closed (exit 2) when CLAUDE_PROJECT_DIR is unset" {
    run run_hook_cmd "$EMPTY_CWD" "" "$(get_cmd pretooluse_git_push_block.sh)"
    [ "$status" -eq 2 ]
}

@test "push block fails closed (exit 2) when the script itself cannot run (exits non-zero)" {
    printf '#!/usr/bin/env bash\nexit 1\n' > "$FIXTURE/scripts/pretooluse_git_push_block.sh"
    run run_hook_cmd "$EMPTY_CWD" "$FIXTURE" "$(get_cmd pretooluse_git_push_block.sh)"
    [ "$status" -eq 2 ]
}

@test "push block hook also carries onFailure=block (official fail-closed switch, v2.1.295+)" {
    run get_field pretooluse_git_push_block.sh onFailure
    [ "$status" -eq 0 ]
    [ "$output" = "block" ]
}

@test "push block hook timeout is 30 (onFailure=block makes a timeout stop every Bash call)" {
    run get_field pretooluse_git_push_block.sh timeout
    [ "$status" -eq 0 ]
    [ "$output" = "30" ]
}

@test "push block hook keeps the '|| exit 2' fail-closed tail in its command" {
    run get_cmd pretooluse_git_push_block.sh
    [ "$status" -eq 0 ]
    [[ "$output" == *"|| exit 2" ]]
}

@test "the other four hooks keep their original timeouts (10, 60, 5, 5)" {
    [ "$(get_field session_start_hook.sh timeout)" = "10" ]
    [ "$(get_field stop_hook_inbox.sh timeout)" = "60" ]
    [ "$(get_field pretooluse_clear_idle.sh timeout)" = "5" ]
    [ "$(get_field pretooluse_yaml_guard.sh timeout)" = "5" ]
}

# ─── 他の4つ: 既定(非ブロック)のまま。台本の欠け・変数の未設定は 127 で終わる ───

@test "the other four hooks keep non-blocking semantics: missing script exits 127 (not 0, not 2)" {
    for n in session_start_hook stop_hook_inbox pretooluse_clear_idle pretooluse_yaml_guard; do
        run -127 run_hook_cmd "$EMPTY_CWD" "$BARE" "$(get_cmd "$n.sh")"
    done
}

@test "the other four hooks exit 127 (not 0, not 2) when CLAUDE_PROJECT_DIR is unset" {
    for n in session_start_hook stop_hook_inbox pretooluse_clear_idle pretooluse_yaml_guard; do
        run -127 run_hook_cmd "$EMPTY_CWD" "" "$(get_cmd "$n.sh")"
    done
}

@test "the other four hooks do not set onFailure (no behavior change beyond the path)" {
    for n in session_start_hook stop_hook_inbox pretooluse_clear_idle pretooluse_yaml_guard; do
        run get_field "$n.sh" onFailure
        [ "$output" = "MISSING" ] || { echo "$n onFailure=$output"; return 1; }
    done
}
