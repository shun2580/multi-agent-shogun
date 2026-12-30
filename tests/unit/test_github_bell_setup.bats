#!/usr/bin/env bats
# test_github_bell_setup.bats — scripts/github_bell_setup.sh の試験 (cmd_554)
#
# 秘匿値の置場は SHOGUN_SECRETS_FILE で偽の file を指す。実の置場・実の ntfy・陣の inbox には触れない
# (curl と inbox_write.sh は偽物に替え、script は試験の dir へ写して走らせる)。
# 画面(端末)は pty で作る。失敗の出力に宛先の名が出ないよう、名は比べるだけで print しない。

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    T="$BATS_TEST_TMPDIR"
    REPO="$T/repo"
    CONF="$T/conf"
    SECRETS="$CONF/secrets.env"
    SCRIPT="$REPO/scripts/github_bell_setup.sh"
    MAIN_TOPIC="dummy-main-topic-0123456789"
    URL_TAIL='?poll-id=bell&firebase=no'
    mkdir -p "$REPO/scripts" "$REPO/lib" "$CONF" "$T/home" "$T/bin" "$T/tmpdir"
    cp "$PROJECT_ROOT/scripts/github_bell_setup.sh" "$SCRIPT"
    cp "$PROJECT_ROOT/lib/ntfy_auth.sh" "$REPO/lib/"
    printf '# memo\nNTFY_TOPIC=%s\nOTHER_TOKEN="dummy-other-token-000"\n' "$MAIN_TOPIC" >"$SECRETS"
    chmod 600 "$SECRETS"
    write_pty_helper
}

teardown() {
    chmod -R u+w "$T" 2>/dev/null || true
}

write_pty_helper() {
    cat >"$T/run_on_tty.py" <<'PY'
import os, pty, subprocess, sys
# 端末の上で argv を走らせる。PTY_KEYS は y を聞かれた後に打つ。PTY_STDIN=null は入力だけ端末でない形。
master, slave = pty.openpty()
keys = os.environ.pop("PTY_KEYS", "").encode()
stdin = subprocess.DEVNULL if os.environ.pop("PTY_STDIN", "") == "null" else slave
proc = subprocess.Popen(sys.argv[1:], stdin=stdin, stdout=slave, stderr=slave, start_new_session=True)
os.close(slave)
out = b""
while True:
    try:
        chunk = os.read(master, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
    if keys and "やめます):".encode() in out:
        os.write(master, keys)
        keys = b""
sys.stdout.buffer.write(out.replace(b"\r\n", b"\n"))
sys.stdout.flush()
sys.exit(proc.wait(timeout=30))
PY
}

# 素の端末の形の環境で走らせる。追加の環境は EXTRA=(K=V ...) で渡す。
term_env() {
    env -i PATH="${RUN_PATH:-$PATH}" HOME="$T/home" TMPDIR="$T/tmpdir" TERM=xterm-256color \
        SHOGUN_SECRETS_FILE="$SECRETS" "${EXTRA[@]}" "$@"
}
bell() {
    EXTRA=("${EXTRA[@]}")
    term_env python3 "$T/run_on_tty.py" bash "$SCRIPT" "$@"
}

field() { # 置場の欄の値(print しないで変数に受けて使う)
    bash -c 'source "$1"; ntfy_secret_get GITHUB_BELL_TOPIC "$2"' _ "$REPO/lib/ntfy_auth.sh" "$SECRETS"
}
count_in() { # $1=探す字 $2=文 → 現れた回数
    python3 -c 'import sys; print(sys.argv[2].count(sys.argv[1]))' "$1" "$2"
}
url_lines() { # $1=名 → 画面の中で、URL の形の全部がちょうど 1 行になっている行の数
    printf '%s\n' "$output" | grep -Fxc -- "https://ntfy.sh/$1$URL_TAIL" || true
}
sum_of() { sha256sum "$1" | cut -d' ' -f1; }
assert_unchanged() {
    [ "$(sum_of "$SECRETS")" = "$before" ]
    [ "$(ls -A "$CONF")" = "secrets.env" ]
}
assert_no_url() { [[ "$output" != *"https://ntfy.sh/"* ]]; }

# ---------------------------------------------------------------- 作る

@test "1 度目: 欄を 1 行足し、URL は 1 度だけ、今ある byte は前のまま、一時の file は残らない" {
    cp "$SECRETS" "$T/orig"
    run bell
    [ "$status" -eq 0 ]
    name="$(field)"
    [[ "$name" =~ ^[0-9a-f]{48}$ ]]   # 192 bit
    [ "$(count_in "$name" "$output")" = "1" ]
    [ "$(url_lines "$name")" = "1" ]
    [ "$(count_in "https://ntfy.sh/" "$output")" = "1" ]
    [ "$(count_in "$MAIN_TOPIC" "$output")" = "0" ]
    { cat "$T/orig"; printf 'GITHUB_BELL_TOPIC=%s\n' "$name"; } >"$T/expect"
    cmp "$T/expect" "$SECRETS"
    [ "$(stat -c %a "$SECRETS")" = "600" ]
    [ "$(ls -A "$CONF")" = "secrets.env" ]
}

@test "末尾に改行が無い file でも、今ある値は変わらない" {
    printf 'NTFY_TOPIC=%s\nLAST=dummy-last-value' "$MAIN_TOPIC" >"$SECRETS"
    run bell
    [ "$status" -eq 0 ]
    name="$(field)"
    printf 'NTFY_TOPIC=%s\nLAST=dummy-last-value\nGITHUB_BELL_TOPIC=%s\n' "$MAIN_TOPIC" "$name" >"$T/expect"
    cmp "$T/expect" "$SECRETS"
}

@test "CRLF・逆斜線・引用符・日本語・行末の空白は字のまま" {
    printf 'NTFY_TOPIC=%s\r\n  # 覚え \\n %%s\nA="x\\\\y" \n\nB=%%d$HOME `id`  \n' "$MAIN_TOPIC" >"$SECRETS"
    cp "$SECRETS" "$T/orig"
    run bell
    [ "$status" -eq 0 ]
    name="$(field)"
    { cat "$T/orig"; printf 'GITHUB_BELL_TOPIC=%s\n' "$name"; } >"$T/expect"
    cmp "$T/expect" "$SECRETS"
}

@test "欄が在って空: その場に書き、前後の行は変えない" {
    printf 'NTFY_TOPIC=%s\nGITHUB_BELL_TOPIC=\nTAIL=dummy-tail-value' "$MAIN_TOPIC" >"$SECRETS"
    run bell
    [ "$status" -eq 0 ]
    name="$(field)"
    [ -n "$name" ]
    printf 'NTFY_TOPIC=%s\nGITHUB_BELL_TOPIC=%s\nTAIL=dummy-tail-value' "$MAIN_TOPIC" "$name" >"$T/expect"
    cmp "$T/expect" "$SECRETS"
    [ "$(count_in "$name" "$output")" = "1" ]
}

# ---------------------------------------------------------------- 2 度目・--show・--renew

@test "2 度目: 何も変えず「設定済み」だけで、URL は出さない" {
    run bell
    [ "$status" -eq 0 ]
    before="$(sum_of "$SECRETS")"
    inode="$(stat -c %i "$SECRETS")"
    name="$(field)"
    run bell
    [ "$status" -eq 0 ]
    [[ "$output" == *"設定済み"* ]]
    assert_no_url
    [ "$(count_in "$name" "$output")" = "0" ]
    assert_unchanged
    [ "$(stat -c %i "$SECRETS")" = "$inode" ]
}

@test "--show: 同じ URL を 1 度出し、file は変えない" {
    run bell
    before="$(sum_of "$SECRETS")"
    name="$(field)"
    run bell --show
    [ "$status" -eq 0 ]
    [ "$(url_lines "$name")" = "1" ]
    [ "$(count_in "https://ntfy.sh/" "$output")" = "1" ]
    assert_unchanged
}

@test "--show: まだ無い時は止まり、何も作らない" {
    before="$(sum_of "$SECRETS")"
    run bell --show
    [ "$status" -eq 1 ]
    [[ "$output" == *"まだ作られていません"* ]]
    assert_no_url
    assert_unchanged
}

@test "--renew で y 以外: 前の宛先が使えなくなる事を出し、何も変えず URL も出さない" {
    run bell
    before="$(sum_of "$SECRETS")"
    name="$(field)"
    for keys in $'n\n' $'\n' $'yes\n'; do
        EXTRA=(PTY_KEYS="$keys")
        run bell --renew
        [ "$status" -eq 0 ]
        [[ "$output" == *"前の宛先は使わなくなります"* ]]
        [[ "$output" == *"やめました"* ]]
        assert_no_url
        [ "$(count_in "$name" "$output")" = "0" ]
        assert_unchanged
    done
}

@test "--renew で y: 欄の 1 行だけが新しい名になり、前の名は file にも画面にも無い" {
    printf 'NTFY_TOPIC=%s\nGITHUB_BELL_TOPIC=old-bell-topic-000000\nTAIL=dummy-tail-value\nexport GITHUB_BELL_TOPIC=old-bell-topic-111111\nEND=1\n' \
        "$MAIN_TOPIC" >"$SECRETS"
    EXTRA=(PTY_KEYS=$'y\n')
    run bell --renew
    [ "$status" -eq 0 ]
    name="$(field)"
    [[ "$name" =~ ^[0-9a-f]{48}$ ]]
    printf 'NTFY_TOPIC=%s\nTAIL=dummy-tail-value\nGITHUB_BELL_TOPIC=%s\nEND=1\n' "$MAIN_TOPIC" "$name" >"$T/expect"
    cmp "$T/expect" "$SECRETS"
    [ "$(count_in "old-bell-topic" "$output")" = "0" ]
    [ "$(url_lines "$name")" = "1" ]
    [ "$(count_in "https://ntfy.sh/" "$output")" = "1" ]
}

@test "--renew: まだ無い時は聞かずに作る" {
    run bell --renew
    [ "$status" -eq 0 ]
    name="$(field)"
    [ "$(url_lines "$name")" = "1" ]
    [ "$(count_in "https://ntfy.sh/" "$output")" = "1" ]
}

@test "--renew: 入力が端末でなければ何も変えない" {
    run bell
    before="$(sum_of "$SECRETS")"
    EXTRA=(PTY_STDIN=null)
    run bell --renew
    [ "$status" -eq 1 ]
    assert_no_url
    assert_unchanged
}

@test "知らない引数・2 つの引数は使い方を出して終了 2、何も変えない" {
    before="$(sum_of "$SECRETS")"
    run bell --frob
    [ "$status" -eq 2 ]
    run bell --show --renew
    [ "$status" -eq 2 ]
    assert_unchanged
}

# ---------------------------------------------------------------- 画面

@test "出力がパイプ・file の時は、何もせず止まる" {
    before="$(sum_of "$SECRETS")"
    EXTRA=()
    run term_env bash "$SCRIPT"          # run はパイプで受ける
    [ "$status" -eq 1 ]
    [[ "$output" == *"端末の画面へ直に出せない"* ]]
    assert_no_url
    assert_unchanged
    term_env bash "$SCRIPT" >"$T/redirect.txt" 2>"$T/redirect.err" && false
    [ ! -s "$T/redirect.txt" ]
    assert_unchanged
    # 欄が在る時の --show も同じ
    run bell
    before="$(sum_of "$SECRETS")"
    name="$(field)"
    run term_env bash "$SCRIPT" --show
    [ "$status" -eq 1 ]
    assert_no_url
    [ "$(count_in "$name" "$output")" = "0" ]
    assert_unchanged
}

@test "tmux・screen の中では止まり、素の Ubuntu の端末を案内する" {
    before="$(sum_of "$SECRETS")"
    for mux in TMUX=/tmp/x,1,0 STY=1.pts TERM=screen-256color TERM=tmux-256color; do
        EXTRA=("$mux")
        run bell
        [ "$status" -eq 1 ]
        [[ "$output" == *"tmux(陣の画面)の中では打てません"* ]]
        [[ "$output" == *"Ubuntu を新しく開き"* ]]
        assert_no_url
        assert_unchanged
    done
}

# ---------------------------------------------------------------- 名と URL が残らない

# PATH の上の外の命令を全部、引数を控える偽物(本物を呼び直す)に替える
build_logging_path() {
    mkdir -p "$T/farm"
    cat >"$T/farm/.logger" <<EOF
#!/bin/bash
printf '%s\n' "\${0##*/} \$*" >>"$T/argv.log"
exec "/usr/bin/\${0##*/}" "\$@"
EOF
    chmod +x "$T/farm/.logger"
    for c in bash cat cp mv rm od tr wc stat mktemp flock dirname realpath sed awk grep head tail tee \
        env printf echo true test python3 curl logger xargs chmod touch ln install dd sort uniq cut; do
        ln -s .logger "$T/farm/$c"
    done
}

@test "宛先の名は、外の命令の引数に出ない(作る・2 度目・--show・--renew)" {
    build_logging_path
    : >"$T/argv.log"
    RUN_PATH="$T/farm"
    py="$(command -v python3)"
    farm_bell() { term_env "$py" "$T/run_on_tty.py" bash "$SCRIPT" "$@"; }
    EXTRA=()
    run farm_bell
    [ "$status" -eq 0 ]
    first="$(field)"
    run farm_bell
    run farm_bell --show
    EXTRA=(PTY_KEYS=$'y\n')
    run farm_bell --renew
    [ "$status" -eq 0 ]
    second="$(field)"
    [ "$first" != "$second" ]
    log="$(cat "$T/argv.log")"
    [ "$(count_in "$first" "$log")" = "0" ]
    [ "$(count_in "$second" "$log")" = "0" ]
    [ "$(count_in "$MAIN_TOPIC" "$log")" = "0" ]
    # 控えが働いている印
    grep -q '^mv ' "$T/argv.log"
    grep -q '^od ' "$T/argv.log"
    grep -q '^cp ' "$T/argv.log"
}

@test "set -x(bash -x・SHELLOPTS=xtrace)でも、名は URL の 1 か所にしか出ない" {
    EXTRA=()
    run term_env python3 "$T/run_on_tty.py" bash -x "$SCRIPT"
    [ "$status" -eq 0 ]
    name="$(field)"
    [ "$(count_in "$name" "$output")" = "1" ]
    [ "$(count_in "$MAIN_TOPIC" "$output")" = "0" ]
    EXTRA=(SHELLOPTS=xtrace:verbose)
    run term_env python3 "$T/run_on_tty.py" bash "$SCRIPT" --show
    [ "$status" -eq 0 ]
    [ "$(count_in "$name" "$output")" = "1" ]
    [ "$(count_in "$MAIN_TOPIC" "$output")" = "0" ]
}

@test "ログ・控えを書かない: 名が在るのは置場の file だけ" {
    EXTRA=()
    run bell
    run bell
    run bell --show
    EXTRA=(PTY_KEYS=$'y\n')
    run bell --renew
    name="$(field)"
    hits="$(grep -rlF -- "$name" "$T" || true)"
    [ "$hits" = "$SECRETS" ]
    [ "$(cd "$REPO" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" = "./lib/ntfy_auth.sh ./scripts/github_bell_setup.sh " ]
    [ -z "$(ls -A "$T/tmpdir")" ]
    [ -z "$(ls -A "$T/home")" ]
}

@test "エラーの字に、名も指示の宛先の値も出ない" {
    # 欄が指示の宛先と同じ
    printf 'NTFY_TOPIC=%s\nGITHUB_BELL_TOPIC=%s\n' "$MAIN_TOPIC" "$MAIN_TOPIC" >"$SECRETS"
    before="$(sum_of "$SECRETS")"
    for a in "" --show; do
        run bell $a
        [ "$status" -eq 1 ]
        [[ "$output" == *"指示の宛先"* ]]
        [ "$(count_in "$MAIN_TOPIC" "$output")" = "0" ]
        assert_unchanged
    done
    # 欄の字が宛先の形でない
    printf 'NTFY_TOPIC=%s\nGITHUB_BELL_TOPIC=bad value/dummy\n' "$MAIN_TOPIC" >"$SECRETS"
    before="$(sum_of "$SECRETS")"
    run bell
    [ "$status" -eq 1 ]
    [ "$(count_in "bad value" "$output")" = "0" ]
    assert_unchanged
    # 置き換えに失敗
    printf 'NTFY_TOPIC=%s\n' "$MAIN_TOPIC" >"$SECRETS"
    before="$(sum_of "$SECRETS")"
    printf '#!/bin/sh\nexit 1\n' >"$T/bin/mv"
    chmod +x "$T/bin/mv"
    RUN_PATH="$T/bin:$PATH" run bell
    [ "$status" -eq 1 ]
    [[ "$output" == *"置き換えられません"* ]]
    assert_no_url
    [ "$(count_in "$MAIN_TOPIC" "$output")" = "0" ]
    [[ ! "$output" =~ [0-9a-f]{40} ]]
    assert_unchanged
}

# ---------------------------------------------------------------- 途中で落ちる・file の形

@test "途中で落ちる(書きの失敗・TERM・INT・HUP): 元の file は前のまま、一時の file も残らない" {
    before="$(sum_of "$SECRETS")"
    for sig in TERM INT HUP; do
        # mv の直前で親(この script)へ信号を送る
        printf '#!/bin/sh\nkill -%s "$PPID"\nexit 1\n' "$sig" >"$T/bin/mv"
        chmod +x "$T/bin/mv"
        RUN_PATH="$T/bin:$PATH" run bell
        [ "$status" -ne 0 ]
        assert_no_url
        assert_unchanged
    done
    printf '#!/bin/sh\nexit 1\n' >"$T/bin/cp"
    chmod +x "$T/bin/cp"
    RUN_PATH="$T/bin:$PATH" run bell
    [ "$status" -eq 1 ]
    assert_unchanged
}

@test "KILL で落ちても元の file は残り、残った一時の file は次の回が消す" {
    before="$(sum_of "$SECRETS")"
    printf '#!/bin/sh\nkill -KILL "$PPID"\n' >"$T/bin/mv"
    chmod +x "$T/bin/mv"
    RUN_PATH="$T/bin:$PATH" run bell
    [ "$status" -ne 0 ]
    [ "$(sum_of "$SECRETS")" = "$before" ]
    ls "$CONF"/.github_bell_setup.* >/dev/null
    run bell
    [ "$status" -eq 0 ]
    [ "$(ls -A "$CONF")" = "secrets.env" ]
}

@test "権が 600 より広い: 直さず 1 行で知らせ、権は前のまま" {
    chmod 644 "$SECRETS"
    run bell
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c '600 より広く')" = "1" ]
    [ "$(stat -c %a "$SECRETS")" = "644" ]
}

@test "file が無い・dir・書けない・置き場に書けない: 止まり、何も作らない" {
    mv "$SECRETS" "$T/keep"
    run bell
    [ "$status" -eq 1 ]
    [[ "$output" == *"ありません"* ]]
    [ -z "$(ls -A "$CONF")" ]
    mkdir "$SECRETS"
    run bell
    [ "$status" -eq 1 ]
    [[ "$output" == *"普通の file ではありません"* ]]
    rmdir "$SECRETS"
    mv "$T/keep" "$SECRETS"
    before="$(sum_of "$SECRETS")"
    chmod 400 "$SECRETS"
    run bell
    [ "$status" -eq 1 ]
    [[ "$output" == *"書けません"* ]]
    assert_no_url
    assert_unchanged
    chmod 600 "$SECRETS"
    chmod 500 "$CONF"
    run bell
    [ "$status" -eq 1 ]
    [[ "$output" == *"置き場に書けません"* ]]
    chmod 700 "$CONF"
    assert_unchanged
}

@test "文字でない byte (NUL) が在る file は触らない" {
    printf 'NTFY_TOPIC=%s\nBIN=a\0b\n' "$MAIN_TOPIC" >"$SECRETS"
    before="$(sum_of "$SECRETS")"
    run bell
    [ "$status" -eq 1 ]
    assert_no_url
    assert_unchanged
}

@test "symlink: リンクは保ち、先の file に書く。先の無いリンクは止まる" {
    mkdir "$T/real"
    mv "$SECRETS" "$T/real/s.env"
    ln -s "$T/real/s.env" "$SECRETS"
    run bell
    [ "$status" -eq 0 ]
    [ -L "$SECRETS" ]
    [ "$(readlink "$SECRETS")" = "$T/real/s.env" ]
    grep -q '^GITHUB_BELL_TOPIC=[0-9a-f]\{48\}$' "$T/real/s.env"
    grep -qx "NTFY_TOPIC=$MAIN_TOPIC" "$T/real/s.env"
    [ "$(ls -A "$T/real")" = "s.env" ]
    ln -sfn "$T/nowhere" "$SECRETS"
    run bell
    [ "$status" -eq 1 ]
    [ ! -e "$T/nowhere" ]
    [ -L "$SECRETS" ]
}

@test "同時に 2 つ打つ: 片方は止まり、欄は 1 行、URL は 1 度" {
    printf '#!/bin/sh\ntouch "%s"\nsleep 3\nexec /usr/bin/od "$@"\n' "$T/a.locked" >"$T/bin/od"
    chmod +x "$T/bin/od"
    RUN_PATH="$T/bin:$PATH"
    EXTRA=()
    bell >"$T/a.out" 2>&1 3>&- &
    a=$!
    for _ in $(seq 100); do   # 1 つ目が錠を取って名を作る所まで待つ
        [ -e "$T/a.locked" ] && break
        sleep 0.1
    done
    [ -e "$T/a.locked" ]
    rc_b=0
    bell >"$T/b.out" 2>&1 || rc_b=$?
    rc_a=0
    wait "$a" || rc_a=$?
    [ "$rc_a" -eq 0 ]
    [ "$rc_b" -eq 1 ]
    grep -q 'もう 1 つ動いています' "$T/b.out"
    [ "$(grep -c '^GITHUB_BELL_TOPIC=' "$SECRETS")" = "1" ]
    [ "$(cat "$T/a.out" "$T/b.out" | grep -c '^https://ntfy.sh/')" = "1" ]
}

# ---------------------------------------------------------------- 今の宛先とは別

@test "指示の宛先と同じ値にはしない(名の元が同じ値を返し続ければ止まる)" {
    fixed="abababababababababababababababababababababababab"
    printf 'NTFY_TOPIC=%s\n' "$fixed" >"$SECRETS"
    before="$(sum_of "$SECRETS")"
    printf '#!/bin/sh\necho " %s"\n' "$fixed" >"$T/bin/od"
    chmod +x "$T/bin/od"
    RUN_PATH="$T/bin:$PATH" run bell
    [ "$status" -eq 1 ]
    [[ "$output" == *"今ある値と違う名を作れません"* ]]
    assert_no_url
    assert_unchanged
}

@test "URL の後ろの字は 1 か所の定数で、受け手は lib の ntfy_secret_get で同じ欄を読める" {
    [ "$(grep -c '^readonly BELL_URL_QUERY=' "$SCRIPT")" = "1" ]
    suffix="$(bash -c 'eval "$(grep "^readonly BELL_URL_QUERY=" "$1")"; printf %s "$BELL_URL_QUERY"' _ "$SCRIPT")"
    [ "$suffix" = "$URL_TAIL" ]
    run bell
    name="$(field)"
    [ "$(url_lines "$name")" = "1" ]
    # 定数を替えると、そのまま URL の後ろに付く(字のまま。& や { も)
    sed -i "s|^readonly BELL_URL_QUERY=.*|readonly BELL_URL_QUERY='?a=1\&b={{.x}}'|" "$SCRIPT"
    run bell --show
    [ "$(printf '%s\n' "$output" | grep -Fxc "https://ntfy.sh/$name?a=1&b={{.x}}")" = "1" ]
}

# 偽の curl: 宛先ごとに置いた文だけを返し、どの URL を呼んだかを控える。網には出ない。
install_fake_ntfy() {
    mkdir -p "$T/server" "$REPO/queue" "$REPO/logs" "$REPO/.venv/bin"
    ln -s "$PROJECT_ROOT/.venv/bin/python3" "$REPO/.venv/bin/python3"
    cp "$PROJECT_ROOT/scripts/ntfy.sh" "$PROJECT_ROOT/scripts/ntfy_listener.sh" "$REPO/scripts/"
    printf '#!/bin/sh\necho "$@" >>"%s"\n' "$T/inbox_write.log" >"$REPO/scripts/inbox_write.sh"
    cat >"$T/bin/curl" <<EOF
#!/bin/bash
conf=""
while [ "\$#" -gt 0 ]; do
    if [ "\$1" = "-K" ]; then conf="\$2"; shift; fi
    shift
done
url="\$(sed -n 's/^url = "\(.*\)"\$/\1/p' "\$conf")"
echo "\$url" >>"$T/curl.log"
case "\$url" in
    */json*)
        topic="\${url#https://ntfy.sh/}"; topic="\${topic%%/json*}"
        cat "$T/server/\$topic" 2>/dev/null
        ;;
    *) printf 200 ;;
esac
EOF
    chmod +x "$T/bin/curl"
}

@test "新しい欄が在っても ntfy.sh と受け手は NTFY_TOPIC だけを使い、新しい宛先の文は ntfy_inbox に入らない" {
    run bell
    name="$(field)"
    [ "$name" != "$MAIN_TOPIC" ]
    install_fake_ntfy
    printf '{"id":"bell1","event":"message","message":"DUMMY-GITHUB-PAYLOAD"}\n' >"$T/server/$name"
    printf '{"id":"main1","event":"message","message":"DUMMY-OWNER-MESSAGE"}\n' >"$T/server/$MAIN_TOPIC"

    EXTRA=()
    RUN_PATH="$T/bin:$PATH"
    term_env timeout 4 bash "$REPO/scripts/ntfy_listener.sh" >"$T/listener.log" 2>&1 3>&- || true
    (cd "$REPO" && term_env bash "$REPO/scripts/ntfy.sh" "test message" 3>&-)

    # 正の対照: 指示の宛先の文は入る
    grep -q 'DUMMY-OWNER-MESSAGE' "$REPO/queue/ntfy_inbox.yaml"
    # 新しい宛先の文は入らない
    [ "$(grep -c 'DUMMY-GITHUB-PAYLOAD' "$REPO/queue/ntfy_inbox.yaml")" = "0" ]
    # 呼んだ URL は指示の宛先だけ(受けと送りの両方が在る)
    [ "$(grep -cF -- "$name" "$T/curl.log")" = "0" ]
    grep -qF "https://ntfy.sh/$MAIN_TOPIC/json" "$T/curl.log"
    grep -qxF "https://ntfy.sh/$MAIN_TOPIC" "$T/curl.log"
    [ "$(grep -cvF "https://ntfy.sh/$MAIN_TOPIC" "$T/curl.log")" = "0" ]
}

# ---------------------------------------------------------------- 公開の関門

@test "pre-push の秘匿値の照らしは、新しい欄の値(と URL)も拾う" {
    run bell
    name="$(field)"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    W="$T/work"
    git init -q -b main "$W"
    git -C "$W" config user.email t@example.com
    git -C "$W" config user.name t
    echo base >"$W/base.txt"
    git -C "$W" add base.txt
    git -C "$W" commit -q -m base
    base="$(git -C "$W" rev-parse HEAD)"
    zero=0000000000000000000000000000000000000000
    hook="$PROJECT_ROOT/scripts/githooks/common/pre-push"
    run_hook() { (cd "$W" && SHOGUN_SECRETS_FILE="$SECRETS" bash "$hook" origin "$T/remote.git" <<<"refs/heads/main $1 refs/heads/main $zero" 2>&1); }
    # 正の対照: 値を含まない commit は通る
    run run_hook "$base"
    [ "$status" -eq 0 ]
    printf 'url: https://ntfy.sh/%s\n' "$name" >"$W/leak.txt"
    git -C "$W" add leak.txt
    git -C "$W" commit -q -m leak
    run run_hook "$(git -C "$W" rev-parse HEAD)"
    [ "$status" -ne 0 ]
    [[ "$output" == *"GITHUB_BELL_TOPIC"* ]]
    [[ "$output" == *"leak.txt:1"* ]]
    [ "$(count_in "$name" "$output")" = "0" ]
}
