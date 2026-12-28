#!/usr/bin/env bats
# test_run_e2e_isolated_cleanup.bats — scripts/run_e2e_isolated.sh の自己片付け (cmd_229)
#
# 1. safe_remove_iso の fail-closed: 確かめられぬ置場は消さず、理由を stderr に出して非0。
# 2. 実走: 成功 / 失敗 / 途中停止(INT) のどの終わり方でも、置場 (<repo>/.e2e_work/iso.*) が残らず、
#    置場は /tmp でなくリポジトリ内、終了コードは bats のものが保たれる。
# 実走は使い捨ての tmux サーバ(runner が専用ディレクトリに立てる)だけに触れ、生きた陣には触れない。

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)"
    # RUN_E2E_ISOLATED_UNDER_TEST は別の file を試す口(下の「読み直し」の試験は偽の根へ写して走らせる)
    RUNNER="${RUN_E2E_ISOLATED_UNDER_TEST:-$REPO_ROOT/scripts/run_e2e_isolated.sh}"
    FAKE_REPO="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$FAKE_REPO/.e2e_work"
    FAKE_REPO="$(cd -P "$FAKE_REPO" && pwd -P)"
}

# 単体試験用: runner を source し (main は走らぬ)、変数を偽リポジトリに向ける
call_remove() {
    # call_remove <ISO_DIR> [NONCE]
    run bash -c '
        source "$1"
        REPO_ROOT="$2"; ISO_PARENT="$2/.e2e_work"; ISO_DIR="$3"; NONCE="$4"
        safe_remove_iso
    ' _ "$RUNNER" "$FAKE_REPO" "$1" "${2-n0nce}"
}

mk_iso() {
    # mk_iso <name> — 正しい形の置場を作る
    local d="$FAKE_REPO/.e2e_work/$1"
    mkdir -p "$d/tmux"
    d="$(cd -P "$d" && pwd -P)"
    printf 'dir=%s\nnonce=n0nce\nrunner_pid=1\n' "$d" > "$d/.e2e_disposable_marker"
    : > "$d/tmux_wrapper.log"
    echo "$d"
}

@test "safe_remove_iso: a correctly-shaped work dir is removed (and only it)" {
    local d keep
    d="$(mk_iso iso.abc123)"
    keep="$(mk_iso iso.zzz999)"
    call_remove "$d"
    [ "$status" -eq 0 ]
    [ ! -e "$d" ]
    [ -d "$keep" ]
    [ -d "$FAKE_REPO/.e2e_work" ]
}

@test "safe_remove_iso: an already-removed dir is not an error" {
    call_remove "$FAKE_REPO/.e2e_work/iso.gone00"
    [ "$status" -eq 0 ]
}

@test "safe_remove_iso: REFUSES an empty variable" {
    call_remove ""
    [ "$status" -ne 0 ]
    [[ "$output" == *"NOT removing"* ]]
    [ -d "$FAKE_REPO/.e2e_work" ]
}

@test "safe_remove_iso: REFUSES an empty nonce (cannot prove the dir is ours)" {
    local d; d="$(mk_iso iso.abc123)"
    call_remove "$d" ""
    [ "$status" -ne 0 ]
    [ -d "$d" ]
    [[ "$output" == *"nonce is empty"* ]]
}

@test "safe_remove_iso: REFUSES / , HOME, the repo root, and the parent itself" {
    local t
    for t in "/" "$HOME" "$FAKE_REPO" "$FAKE_REPO/.e2e_work"; do
        call_remove "$t"
        [ "$status" -ne 0 ] || { echo "removed or accepted: $t" >&2; return 1; }
        [[ "$output" == *"NOT removing"* ]]
    done
    [ -d "$FAKE_REPO/.e2e_work" ]
    [ -d "$HOME" ]
}

@test "safe_remove_iso: REFUSES a dir outside <repo>/.e2e_work even with a valid-looking marker and name" {
    local d="$BATS_TEST_TMPDIR/elsewhere/iso.abc123"
    mkdir -p "$d"
    d="$(cd -P "$d" && pwd -P)"
    printf 'dir=%s\nnonce=n0nce\n' "$d" > "$d/.e2e_disposable_marker"
    call_remove "$d"
    [ "$status" -ne 0 ]
    [ -d "$d" ]
    [[ "$output" == *"not directly inside"* ]]
}

@test "safe_remove_iso: REFUSES a nested path under the parent (not directly inside)" {
    local d="$FAKE_REPO/.e2e_work/iso.abc123/iso.def456"
    mkdir -p "$d"
    d="$(cd -P "$d" && pwd -P)"
    printf 'dir=%s\nnonce=n0nce\n' "$d" > "$d/.e2e_disposable_marker"
    call_remove "$d"
    [ "$status" -ne 0 ]
    [ -d "$d" ]
}

@test "safe_remove_iso: REFUSES a wrong name (not iso.XXXXXX)" {
    local d="$FAKE_REPO/.e2e_work/important_data"
    mkdir -p "$d"; d="$(cd -P "$d" && pwd -P)"
    printf 'dir=%s\nnonce=n0nce\n' "$d" > "$d/.e2e_disposable_marker"
    call_remove "$d"
    [ "$status" -ne 0 ]
    [ -d "$d" ]
    [[ "$output" == *"is not iso.XXXXXX"* ]]
}

@test "safe_remove_iso: REFUSES a symlink under the parent, and leaves its target untouched" {
    local victim="$BATS_TEST_TMPDIR/victim"
    mkdir -p "$victim"; echo precious > "$victim/file"
    ln -s "$victim" "$FAKE_REPO/.e2e_work/iso.abc123"
    call_remove "$FAKE_REPO/.e2e_work/iso.abc123"
    [ "$status" -ne 0 ]
    [ -f "$victim/file" ]
    [[ "$output" == *"symlink"* ]]
}

@test "safe_remove_iso: REFUSES a dir without our marker" {
    local d="$FAKE_REPO/.e2e_work/iso.abc123"
    mkdir -p "$d"; echo keep > "$d/data"
    call_remove "$d"
    [ "$status" -ne 0 ]
    [ -f "$d/data" ]
    [[ "$output" == *"no disposable marker"* ]]
}

@test "safe_remove_iso: REFUSES a marker with a foreign nonce or a mismatching dir field" {
    local d; d="$(mk_iso iso.abc123)"
    call_remove "$d" "somebody-elses-nonce"
    [ "$status" -ne 0 ]
    [ -d "$d" ]
    [[ "$output" == *"nonce does not match"* ]]
    printf 'dir=/somewhere/else\nnonce=n0nce\n' > "$d/.e2e_disposable_marker"
    call_remove "$d"
    [ "$status" -ne 0 ]
    [ -d "$d" ]
    [[ "$output" == *"dir field"* ]]
}

@test "safe_remove_iso: REFUSES when the parent is not <repo>/.e2e_work" {
    local d out="$BATS_TEST_TMPDIR/other_parent/iso.abc123"
    mkdir -p "$out"; out="$(cd -P "$out" && pwd -P)"
    printf 'dir=%s\nnonce=n0nce\n' "$out" > "$out/.e2e_disposable_marker"
    run bash -c '
        source "$1"
        REPO_ROOT="$2"; ISO_PARENT="$3"; ISO_DIR="$4"; NONCE="n0nce"
        safe_remove_iso
    ' _ "$RUNNER" "$FAKE_REPO" "$(dirname "$out")" "$out"
    [ "$status" -ne 0 ]
    [ -d "$out" ]
    [[ "$output" == *"is not <repo>/.e2e_work"* ]]
}

@test "safe_remove_iso: removes a work dir that contains a read-only subdirectory (only inside the verified dir)" {
    local d; d="$(mk_iso iso.abc123)"
    mkdir -p "$d/ro/sub"; touch "$d/ro/sub/f"; chmod 500 "$d/ro"
    call_remove "$d"
    [ "$status" -eq 0 ]
    [ ! -e "$d" ]
}

# ── 実走 ──

mk_scratch_bats() {
    # mk_scratch_bats <name> <body>
    printf '@test "%s" {\n%s\n}\n' "$1" "$2" > "$BATS_TEST_TMPDIR/$1.bats"
    echo "$BATS_TEST_TMPDIR/$1.bats"
}

# runner が出す "[e2e-isolated] dir=<置場> socket=..." から今回の置場を取る(並行して他の runner が走っていても影響されぬ)
printed_dir() { sed -n 's/^\[e2e-isolated\] dir=\([^ ]*\) socket=.*/\1/p' <<< "$output" | head -1; }

run_runner() { env -u TMUX -u TMUX_PANE SCRATCH_DIRFILE="$BATS_TEST_TMPDIR/dir.txt" bash "$RUNNER" "$@"; }

@test "runner: success → the work dir (inside the repo, not /tmp) is gone afterwards, exit 0" {
    local f d
    f="$(mk_scratch_bats okcase '[ -d "$E2E_DISPOSABLE_DIR" ]; echo "$E2E_DISPOSABLE_DIR" > "$SCRATCH_DIRFILE"')"
    run run_runner "$f"
    [ "$status" -eq 0 ]
    d="$(cat "$BATS_TEST_TMPDIR/dir.txt")"
    [ "$d" = "$(printed_dir)" ]
    [[ "$d" == "$REPO_ROOT"/.e2e_work/iso.* ]]
    [[ "$d" != /tmp/* ]]
    [ ! -e "$d" ]
    [[ "$output" == *"[e2e-wrapper]"* ]]    # 集計が消す前に出ている
}

@test "runner: a failing bats → its exit code is kept and the work dir is gone" {
    local f d
    f="$(mk_scratch_bats failcase 'echo "$E2E_DISPOSABLE_DIR" > "$SCRATCH_DIRFILE"; false')"
    run run_runner "$f"
    [ "$status" -eq 1 ]
    d="$(cat "$BATS_TEST_TMPDIR/dir.txt")"
    [ ! -e "$d" ]
}

@test "runner: stopped by the guard/startup (bats file missing) → the work dir is gone" {
    local d
    run run_runner "$BATS_TEST_TMPDIR/does_not_exist.bats"
    [ "$status" -ne 0 ]
    d="$(printed_dir)"
    [ -n "$d" ]
    [ ! -e "$d" ]
}

@test "runner: INT while bats runs (Ctrl-C) → 130, a leftover session in the disposable server is ended and the work dir is gone" {
    local f d
    f="$(mk_scratch_bats intcase 'echo "$E2E_DISPOSABLE_DIR" > "$SCRATCH_DIRFILE"; tmux new-session -d -s e2e_test_leftover "sleep 300"; sleep 30')"
    run timeout --preserve-status -s INT 8 env -u TMUX -u TMUX_PANE SCRATCH_DIRFILE="$BATS_TEST_TMPDIR/dir.txt" bash "$RUNNER" "$f"
    [ "$status" -eq 130 ]
    d="$(cat "$BATS_TEST_TMPDIR/dir.txt")"
    [ ! -e "$d" ]
}

@test "runner: a pane that ignores C-c and exit keeps the server alive → the dir is NOT removed, reported, non-zero (fail-closed, no kill)" {
    local f d
    # SIGINT・SIGHUP を無視する物を残す。D006 により kill では片付けぬ → 置場を残して報告する
    f="$(mk_scratch_bats stubborn 'echo "$E2E_DISPOSABLE_DIR" > "$SCRATCH_DIRFILE"; touch "$E2E_DISPOSABLE_DIR/.stubborn"; tmux new-session -d -s e2e_test_stubborn "bash -c \"trap : INT HUP TERM; while [ -e $E2E_DISPOSABLE_DIR/.stubborn ]; do sleep 1; done\""')"
    run run_runner "$f"
    d="$(cat "$BATS_TEST_TMPDIR/dir.txt")"
    [ "$status" -ne 0 ]
    [ -d "$d" ]
    [[ "$output" == *"NOT removing"* ]]
    [[ "$output" == *"left running"* ]]
    # 後始末: 目印を消すと頑固な物が自分で終わる → サーバが消えたら置場を片付ける
    rm -f "$d/.stubborn"
    local i
    for i in $(seq 1 15); do
        run env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$d/tmux" tmux list-sessions
        [ "$status" -ne 0 ] && break
        sleep 1
    done
    [ "$status" -ne 0 ]
    case "$d" in "$REPO_ROOT"/.e2e_work/iso.??????) rm -rf -- "$d" ;; esac
    [ ! -e "$d" ]
}

@test "runner: a path too long for a unix socket → one clear line, non-zero, no work dir left, tmux not called" {
    local long="$BATS_TEST_TMPDIR/$(printf 'x%.0s' {1..100})/repo"
    mkdir -p "$long/scripts" "$long/tests/e2e/helpers/bin"
    cp "$RUNNER" "$long/scripts/"
    cp "$REPO_ROOT/tests/e2e/helpers/bin/tmux" "$long/tests/e2e/helpers/bin/"
    # 偽の tmux(呼ばれたら記録する)。実の tmux には届かぬ
    local fake="$BATS_TEST_TMPDIR/fakebin" log="$BATS_TEST_TMPDIR/tmux_calls.log"
    mkdir -p "$fake"; : > "$log"
    printf '#!/bin/sh\necho "$*" >> "%s"\necho "no server running" >&2\nexit 1\n' "$log" > "$fake/tmux"
    chmod +x "$fake/tmux"

    run env -u TMUX -u TMUX_PANE -u E2E_TMUX_WRAPPER_LOG PATH="$fake:$PATH" bash "$long/scripts/run_e2e_isolated.sh"
    [ "$status" -eq 2 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "$output" == "run_e2e_isolated: work dir path too long for a unix socket"* ]]
    [ -z "$(find "$long" -name 'iso.*' -print -quit)" ]
    [ ! -s "$log" ]
}

@test "static: the runner never uses kill / pkill / killall / kill-server / kill-session, and does not create work dirs under /tmp" {
    local code
    # コメントの行と、runner が出す文『kill is not used by design』の 1 行だけを除き、呼びの行は全て検める
    code="$(grep -v '^\s*#' "$RUNNER" | grep -v 'kill is not used by design')"
    ! grep -Eq '(^|[^A-Za-z_-])(kill|pkill|killall)([[:space:]]|$)' <<< "$code" || false
    ! grep -Eq 'kill-server|kill-session' <<< "$code" || false
    ! grep -Eq 'mktemp[^|]*/tmp' <<< "$code" || false
    ! grep -Eq '/tmp/e2e_iso' <<< "$code" || false
    # rm -rf は確認済みの置場 ($target) にだけ
    local calls n
    calls="$(grep -E 'rm -rf' <<< "$code" | grep -v 'refuse ')"
    n="$(grep -c . <<< "$calls")"
    [ "$n" -eq 2 ]
    ! grep -qv -- 'rm -rf -- "\$target"' <<< "$calls" || false
}

@test "static: .e2e_work/ is git-ignored (explicitly)" {
    run git -C "$REPO_ROOT" check-ignore -q .e2e_work/iso.abc123/.e2e_disposable_marker
    [ "$status" -eq 0 ]
    grep -qx '\.e2e_work/' "$REPO_ROOT/.gitignore"
}

# ── 片づけの時のサーバの生死の読み(cmd_541)。tmux は全部偽物で、本物のサーバへは読みも送らない ──

# fake_world <答えの並び> — 偽の根に runner を写し、偽の tmux を置く。list-sessions は並びの順に答え、尽きたら最後を繰り返す。
# 答え: alive=生きている / gone=no server running / exited=終わる途中の "server exited unexpectedly" / hang=応えない
fake_world() {
    W="$BATS_TEST_TMPDIR/w"; F="$W/fake"
    mkdir -p "$W/scripts" "$W/tests/e2e/helpers/bin" "$F/bin" "$F/foreign"
    W="$(cd -P "$W" && pwd -P)"; F="$W/fake"
    cp "$RUNNER" "$W/scripts/run_e2e_isolated.sh"
    cp "$REPO_ROOT/tests/e2e/helpers/bin/tmux" "$W/tests/e2e/helpers/bin/tmux"
    echo "$*" > "$F/answers"
    cat > "$F/bin/tmux" <<EOF
#!/usr/bin/env bash
F="$F"
case "\${TMUX_TMPDIR:-}" in "$W"/.e2e_work/iso.*) ;; *) echo "outside the work dir: \$*" >> "\$F/bad"; exit 1 ;; esac
sock="\$TMUX_TMPDIR/tmux-\$(id -u)/default"
case "\$1" in
    new-session) mkdir -p "\${sock%/*}" ;;
    display-message)
        echo x >> "\$F/display"
        # the second and later asks (the clean-up) name a socket outside the work dir when told to
        if [ -e "\$F/foreign_socket" ] && [ "\$(wc -l < "\$F/display")" -ge 2 ]; then echo "\$F/foreign/default"; else echo "\$sock"; fi ;;
    list-sessions)
        echo x >> "\$F/reads"
        read -ra a < "\$F/answers"
        i=\$(( \$(wc -l < "\$F/reads") - 1 )); [ "\$i" -lt "\${#a[@]}" ] || i=\$(( \${#a[@]} - 1 ))
        case "\${a[\$i]}" in
            alive) echo "e2e_keeper: 1 windows" ;;
            gone) echo "no server running on \$sock" >&2; exit 1 ;;
            exited) echo "server exited unexpectedly" >&2; exit 1 ;;
            hang) exec sleep 30 ;;
        esac ;;
    list-panes) echo "%0" ;;
    send-keys) echo "\$*" >> "\$F/keys" ;;
    *) echo "unexpected: \$*" >> "\$F/bad"; exit 1 ;;
esac
EOF
    chmod +x "$F/bin/tmux"
}

# fake_run [bats の中身] — 偽の根の runner を走らせる
fake_run() {
    printf '@test "inner" {\n%s\n}\n' "${1:-true}" > "$W/inner.bats"
    run env -u TMUX -u TMUX_PANE -u E2E_TMUX_WRAPPER_LOG PATH="$F/bin:$PATH" bash "$W/scripts/run_e2e_isolated.sh" "$W/inner.bats"
    [ ! -e "$F/bad" ] || { cat "$F/bad"; return 1; }
}
left_dirs() { find "$W/.e2e_work" -maxdepth 1 -name 'iso.*' | wc -l; }
reads() { wc -l < "$F/reads"; }

@test "読み直し: 待ちの中で 1 度だけ読めず次に gone → 試験の結果どおり 0 で、置場は消える" {
    fake_world alive exited gone
    fake_run
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$(left_dirs)" -eq 0 ]
    [ "$(reads)" -eq 3 ]
}

@test "読み直し: 最初の読みが 1 度だけ読めず次に gone → 0 で、置場は消える" {
    fake_world exited gone
    fake_run
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$(left_dirs)" -eq 0 ]
}

@test "読み直し: 落ちた試験の値は、読み直しの後もそのまま(1)" {
    fake_world alive exited gone
    fake_run false
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
    [ "$(left_dirs)" -eq 0 ]
}

@test "読み直し: 1 度だけ応えない(5 秒の打ち切り)後に gone → 0 で、置場は消える" {
    fake_world hang gone
    fake_run
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$(left_dirs)" -eq 0 ]
}

@test "読み直し: ずっと読めない → 5 回読んで 3。置場は残る" {
    fake_world exited
    fake_run
    [ "$status" -eq 3 ] || { echo "$output"; return 1; }
    [ "$(left_dirs)" -eq 1 ]
    [ "$(reads)" -eq 5 ]
    [[ "$output" == *"isolated tmux server is still 'unknown'"* ]]
    [ ! -e "$F/keys" ]
}

@test "読み直し: ずっと応えない → 2 回読んで止め、3。置場は残る" {
    fake_world hang
    local start=$SECONDS
    fake_run
    [ "$status" -eq 3 ] || { echo "$output"; return 1; }
    [ "$(left_dirs)" -eq 1 ]
    [ "$(reads)" -eq 2 ]
    [ $((SECONDS - start)) -lt 25 ]
}

@test "読み直し: 本当に残っているサーバ → 3。置場は残る" {
    fake_world alive
    fake_run
    [ "$status" -eq 3 ] || { echo "$output"; return 1; }
    [ "$(left_dirs)" -eq 1 ]
    [[ "$output" == *"isolated tmux server is still 'alive'"* ]]
    grep -q ' C-c$' "$F/keys"
}

@test "読み直し: 1 度読めなかった後に生きていると分かれば、残っているサーバとして扱う(3)" {
    fake_world exited alive
    fake_run
    [ "$status" -eq 3 ] || { echo "$output"; return 1; }
    [ "$(left_dirs)" -eq 1 ]
    [[ "$output" == *"isolated tmux server is still 'alive'"* ]]
}

@test "読み直し: 片づけの時のソケットが置場の外なら、生きていても何も送らない" {
    fake_world alive
    : > "$F/foreign_socket"
    fake_run
    [ "$status" -eq 3 ] || { echo "$output"; return 1; }
    [ ! -e "$F/keys" ]
    [ "$(left_dirs)" -eq 1 ]
}
