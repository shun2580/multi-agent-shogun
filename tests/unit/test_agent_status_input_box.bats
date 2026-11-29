#!/usr/bin/env bats
# test_agent_status_input_box.bats — cmd_317 C2
#   lib/agent_status.sh の agent_is_busy_check が、字による働き中の目印
#   (Working / Sending / 処理中 など)を入力欄の中では見ぬことの試験。
#   見張り役の口上("... Keep working until done.")が入力欄に残った画面で
#   待機の足軽を「働き中」と誤り、/clear を見送り続けた件(cmd_314 s53・
#   ashigaru6)の再発防止。本当の働き中(最後の行の 'esc to'・回る記号つきの
#   状態の行)は今までどおり busy。
#
#   T-AS-IB-001: 畳まれた入力欄("── ↑ 1 more ──")に口上が残る実画面の形 → idle
#   T-AS-IB-002: 畳まれぬ入力欄に "Keep working until done." → idle
#   T-AS-IB-003: 入力欄の中の Sending / 処理中 など他の目印の語 → idle
#   T-AS-IB-004: 入力欄の上の状態の行 "✻ Working…" → busy(入力欄に書きかけがあっても)
#   T-AS-IB-005: 最後の行の 'esc to interrupt' → busy(入力欄に字が残っていても)
#   T-AS-IB-006: 罫線の無い出力に Working → busy(従来どおり)
#   T-AS-IB-007: codex の入力行(› の後の字)の Keep working → idle
#   T-AS-IB-008: 入力欄が空の待機の画面 → idle
#   T-AS-IB-009: 窓は従来の末尾5行のまま(入力欄を外した分だけ上へ広げぬ)
#   T-AS-IB-010: 観測の失敗(pane 不在)は従来どおり rc=2

setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    WORK="$BATS_TEST_TMPDIR"
    mkdir -p "$WORK/bin"
    # 偽の tmux: display-message / show-options / capture-pane だけ答える。
    # agent_is_busy_check は `timeout 2 tmux ...` で呼ぶので、関数でなく PATH 上の実行物にする。
    cat > "$WORK/bin/tmux" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    display-message) [[ -n "${FAKE_TMUX_ABSENT:-}" ]] && exit 1; echo "%1" ;;
    show-options)    echo "${FAKE_TMUX_CLI:-claude}" ;;
    capture-pane)    cat "$FAKE_TMUX_SCREEN" ;;
    *) exit 0 ;;
esac
STUB
    chmod +x "$WORK/bin/tmux"
    export PATH="$WORK/bin:$PATH"
    export FAKE_TMUX_SCREEN="$WORK/screen.txt"
    RULE='────────────────────────────────────────────────────'
    FOLD='── ↑ 1 more ───────────────────────────────────────────'
    STATUS='  ⏵⏵ bypass permissions on (shift+tab to cycle)'
}

# busy_rc [cli] — screen.txt を agent_is_busy_check に当て、rc を出す
busy_rc() {
    bash -c 'source "$1/lib/agent_status.sh"; agent_is_busy_check fake:0.0 ${2:-}; echo "rc=$?"' _ "$ROOT" "${1:-}"
}

@test "T-AS-IB-001: 畳まれた入力欄に口上が残る実画面の形(↑ 1 more・❯ が見えぬ)は busy でない" {
    cat > "$WORK/screen.txt" <<EOF
❯ /clear

⚔ 足軽六番                                      [-]

$FOLD
  NOT stop early: 1) tmux display-message to
  identify yourself. 2) Read
  queue/tasks/ashigaru6.yaml. 3) Read
  queue/inbox/ashigaru6.yaml, mark read:true. 4)
  Read context_files. 5) Execute the assigned task
  to completion — edit files, run commands, write
  reports. Keep working until done.
$RULE
$STATUS
EOF
    run busy_rc claude
    echo "$output"
    [[ "$output" == *"rc=1"* ]]
}

@test "T-AS-IB-002: 畳まれぬ入力欄の \"Keep working until done.\" は busy でない" {
    cat > "$WORK/screen.txt" <<EOF
$RULE
❯ Session Start. Keep working until done.
$RULE
$STATUS
EOF
    run busy_rc claude
    echo "$output"
    [[ "$output" == *"rc=1"* ]]
}

@test "T-AS-IB-003: 入力欄の中の他の目印の語(Sending・処理中・Thinking)も busy でない" {
    local w
    for w in "Sending the report now" "処理中のタスクを続けよ" "Thinking about it" "Planning ahead" "実行中の物を確かめよ"; do
        cat > "$WORK/screen.txt" <<EOF
$RULE
❯ $w
$RULE
$STATUS
EOF
        run busy_rc claude
        echo "[$w] $output"
        [[ "$output" == *"rc=1"* ]]
    done
}

@test "T-AS-IB-004: 入力欄の上の状態の行(✻ Working…)は busy — 入力欄に書きかけがあっても" {
    cat > "$WORK/screen.txt" <<EOF
✻ Working… (12s · ↓ 340 tokens)
$RULE
❯ next instruction typed ahead
$RULE
$STATUS
EOF
    run busy_rc claude
    echo "$output"
    [[ "$output" == *"rc=0"* ]]
}

@test "T-AS-IB-005: 最後の行の 'esc to interrupt' は busy — 入力欄に字が残っていても" {
    cat > "$WORK/screen.txt" <<EOF
$RULE
❯ Keep working until done.
$RULE
  ⏵⏵ bypass permissions on · esc to interrupt
EOF
    run busy_rc claude
    echo "$output"
    [[ "$output" == *"rc=0"* ]]
}

@test "T-AS-IB-006: 罫線の無い出力の目印は従来どおり busy" {
    printf 'building project\nWorking on the migration step\n' > "$WORK/screen.txt"
    run busy_rc claude
    echo "$output"
    [[ "$output" == *"rc=0"* ]]
    printf 'Compacting conversation...\n' > "$WORK/screen.txt"
    run busy_rc claude
    [[ "$output" == *"rc=0"* ]]
    printf 'background terminal running\n' > "$WORK/screen.txt"
    run busy_rc codex
    [[ "$output" == *"rc=0"* ]]
}

@test "T-AS-IB-007: 罫線の無い CLI(codex)の入力行(› の後の字)の Keep working は busy でない" {
    printf 'some earlier output\n› Keep working until done.\n' > "$WORK/screen.txt"
    run busy_rc codex
    echo "$output"
    [[ "$output" == *"rc=1"* ]]
}

@test "T-AS-IB-008: 入力欄が空の待機の画面は idle(従来どおり)" {
    printf '%s\n❯ \n%s\n%s\n' "$RULE" "$RULE" "$STATUS" > "$WORK/screen.txt"
    run busy_rc claude
    echo "$output"
    [[ "$output" == *"rc=1"* ]]
}

@test "T-AS-IB-009: 窓は従来の末尾5行のまま — 入力欄を外した分だけ上へは広げぬ" {
    # 末尾5行に Working が無く、6行上にだけある画面。
    # 入力欄(1行)を外して窓を広げると、この古い行を拾って busy と誤る。
    cat > "$WORK/screen.txt" <<EOF
Working on the old step (scrolled back)
all done here
more output
$RULE
❯ hello
$RULE
$STATUS
EOF
    run busy_rc claude
    echo "$output"
    [[ "$output" == *"rc=1"* ]]
}

@test "T-AS-IB-010: 観測の失敗(pane 不在)は従来どおり rc=2" {
    printf 'anything\n' > "$WORK/screen.txt"
    FAKE_TMUX_ABSENT=1 run busy_rc claude
    echo "$output"
    [[ "$output" == *"rc=2"* ]]
}
