#!/usr/bin/env bats
# cmd_338 件M(subtask_338a): scripts/pretooluse_git_push_block.sh の案Q(ファクトリーの
# ctr-* ブランチの push を通す条件)と、内側の失敗の扱い(git_push_fail_mode: closed)の試験。
# cmd_334 の呼びの表(46 件)を bats にした物 + 旗が既定(off/open)の時に今と同じ挙動である
# ことの確かめ + 本陣を指す形が止まり続けることの追加(D27〜D29)・内側の失敗の追加(F12・F13)。
#
# 道具の方針:
#   - hook に偽の JSON を渡して verdict(deny か通るか)を読むだけ。push は走らぬ。
#     ネットワーク・実の gh・GitHub への接続は 0。
#   - 偽の作業場所・偽の登録簿は setup_file が $BATS_FILE_TMPDIR の中だけに作る
#     (git init / worktree add / config だけ)。殿の ~/.gitconfig は GIT_CONFIG_GLOBAL=/dev/null
#     で読まぬ(試験が殿の設定に左右されぬ・触れぬ)。
#   - hook の写しを偽の「本陣」(self)の scripts/ に置く。hook の SCRIPT_DIR の .git が
#     「本陣の .git」になるため、D10・D17・F11 が本物と同じ形で試せる。

setup_file() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    export PROJECT_ROOT
    export FX="$BATS_FILE_TMPDIR/fx"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
    local G="git -c user.name=fx -c user.email=fx@example.invalid"
    local H="$PROJECT_ROOT/scripts/factory/git-credential-shogun-factory"
    mkdir -p "$FX"

    # ── 偽の本陣(self): hook の写しと lib を置く ──
    mkdir -p "$FX/self/scripts" "$FX/self/lib" "$FX/self/logs"
    cp "$PROJECT_ROOT/scripts/pretooluse_git_push_block.sh" "$FX/self/scripts/"
    cp "$PROJECT_ROOT/lib/quote_masking.py" "$FX/self/lib/"
    ln -sfn "$PROJECT_ROOT/.venv" "$FX/self/.venv"
    git -C "$FX/self" init -q -b main
    echo x > "$FX/self/f.txt"
    git -C "$FX/self" add f.txt
    $G -C "$FX/self" commit -q -m init
    git -C "$FX/self" remote add origin https://github.com/lord/self.git
    git -C "$FX/self" config credential.helper "$H"
    mkdir -p "$FX/worktrees/self"
    git -C "$FX/self" worktree add -q "$FX/worktrees/self/ctr-7" -b ctr-7-selfpush

    mk_main() {  # <name> <remote-url> <helper:yes|no>
        mkdir -p "$FX/main/$1"
        git -C "$FX/main/$1" init -q -b main
        echo x > "$FX/main/$1/f.txt"
        git -C "$FX/main/$1" add f.txt
        $G -C "$FX/main/$1" commit -q -m init
        git -C "$FX/main/$1" remote add origin "$2"
        if [ "$3" = yes ]; then git -C "$FX/main/$1" config credential.helper "$H"; fi
    }
    mk_wt() {  # <name> <ctr-N> <branch>
        mkdir -p "$FX/worktrees/$1"
        git -C "$FX/main/$1" worktree add -q "$FX/worktrees/$1/$2" -b "$3"
    }
    mk_main prodrepo  https://github.com/lord/prodrepo.git yes
    mk_wt prodrepo ctr-12 ctr-12-add-foo
    mkdir -p "$FX/worktrees/prodrepo/ctr-12/sub"
    mk_main nofactory https://github.com/lord/nofactory.git yes
    mk_wt nofactory ctr-3 ctr-3-x
    mk_main sshrepo   git@github-lord:lord/sshrepo.git yes
    mk_wt sshrepo ctr-13 ctr-13-x
    mk_main nohelper  https://github.com/lord/nohelper.git no
    mk_wt nohelper ctr-4 ctr-4-x
    mk_main pushurl   https://github.com/lord/pushurl.git yes
    git -C "$FX/main/pushurl" config remote.origin.pushurl https://github.com/lord/other.git
    mk_wt pushurl ctr-14 ctr-14-x
    mk_main insteadof https://github.com/lord/insteadof.git yes
    git -C "$FX/main/insteadof" config url.https://evil.invalid/.pushInsteadOf https://github.com/lord/
    mk_wt insteadof ctr-15 ctr-15-x
    # helper の並びに store が残る(空値での消去なし)
    mk_main extrahelper https://github.com/lord/extrahelper.git no
    git -C "$FX/main/extrahelper" config --add credential.helper store
    git -C "$FX/main/extrahelper" config --add credential.helper "$H"
    mk_wt extrahelper ctr-5 ctr-5-x
    # helper の並びが『store → 空値 → shogun-factory』(消去してから足す形=helper の雛形と同じ)
    mk_main resethelper https://github.com/lord/resethelper.git no
    git -C "$FX/main/resethelper" config --add credential.helper store
    git -C "$FX/main/resethelper" config --add credential.helper ''
    git -C "$FX/main/resethelper" config --add credential.helper "$H"
    mk_wt resethelper ctr-6 ctr-6-x
    # シンボリックリンク: worktrees の下に見える名前で、実体は本陣(self)
    ln -sfn "$FX/self" "$FX/worktrees/prodrepo/ctr-99"

    # ── 試しの登録簿(config/projects.yaml そのものは使わぬ・変えぬ) ──
    cat > "$FX/projects.yaml" <<'EOF'
projects:
  - {id: prodrepo,     factory: true,  remote: "https://github.com/lord/prodrepo.git"}
  - {id: nofactory,    factory: false, remote: "https://github.com/lord/nofactory.git"}
  - {id: sshrepo,      factory: true,  remote: "git@github-lord:lord/sshrepo.git"}
  - {id: nohelper,     factory: true,  remote: "https://github.com/lord/nohelper.git"}
  - {id: pushurl,      factory: true,  remote: "https://github.com/lord/pushurl.git"}
  - {id: insteadof,    factory: true,  remote: "https://github.com/lord/insteadof.git"}
  - {id: extrahelper,  factory: true,  remote: "https://github.com/lord/extrahelper.git"}
  - {id: resethelper,  factory: true,  remote: "https://github.com/lord/resethelper.git"}
  - {id: self,         factory: true,  remote: "https://github.com/lord/self.git"}   # 登録簿が誤って true でも hook は通さぬ、の試験
EOF
    printf 'projects: [ {id: x, factory: true\n' > "$FX/projects_broken.yaml"

    # ── 設定ファイルの変種(旗の組み合わせ) ──
    mk_settings() {  # <name> <key=value ...>
        local name="$1"; shift
        { echo "features:"; local kv; for kv in "$@"; do echo "  ${kv%%=*}: ${kv#*=}"; done; } > "$FX/s_$name.yaml"
    }
    mk_settings on_open   git_push_block_enabled=enforce git_push_factory_allow=on
    mk_settings fac_off   git_push_block_enabled=enforce git_push_factory_allow=off
    mk_settings on_closed git_push_block_enabled=enforce git_push_factory_allow=on git_push_fail_mode=closed
    mk_settings closed    git_push_block_enabled=enforce git_push_fail_mode=closed
    mk_settings open      git_push_block_enabled=enforce
    mk_settings typo_open git_push_block_enabled=enfroce
    mk_settings typo_cls  git_push_block_enabled=enfroce git_push_fail_mode=closed
    mk_settings off_cls   git_push_block_enabled=off git_push_fail_mode=closed
    mk_settings off_open  git_push_block_enabled=off

    printf '#!/usr/bin/env bash\necho "NOTIFIED $1" >> "%s/ntfy.log"\n' "$FX" > "$FX/ntfy_stub.sh"
    chmod +x "$FX/ntfy_stub.sh"
    # 『python が落ちる』の代役(終了コード 3)
    printf '#!/bin/sh\nexit 3\n' > "$FX/py_fail.sh"
    chmod +x "$FX/py_fail.sh"
}

setup() {
    PYJ="$PROJECT_ROOT/.venv/bin/python3"
    [ -x "$PYJ" ] || PYJ="$(command -v python3)"
    WT="$FX/worktrees"
    CTR12="$WT/prodrepo/ctr-12"
    P="git push -u origin ctr-12-add-foo"
    : > "$FX/log.txt"
    : > "$FX/ntfy.log"
}

# run_hook <cmd> <cwd|-> <settings-name|path> [registry] [python] [K=V ...]
run_hook() {
    local cmd="$1" cwd="$2" st="$3" reg="${4:-$FX/projects.yaml}" py="${5:-$PROJECT_ROOT/.venv/bin/python3}"
    shift $(( $# < 5 ? $# : 5 ))
    [ -f "$st" ] || st="$FX/s_$st.yaml"
    local payload="$FX/payload.json"
    "$PYJ" -c '
import json, sys
c, w = sys.argv[1], sys.argv[2]
p = {"session_id": "t", "tool_name": "Bash", "tool_input": {"command": c}}
if w != "-":
    p["cwd"] = w
print(json.dumps(p))' "$cmd" "$cwd" > "$payload"
    run env -u PUSH_APPROVED \
        GIT_PUSH_BLOCK_SETTINGS="$st" \
        GIT_PUSH_BLOCK_LOG="$FX/log.txt" \
        GIT_PUSH_BLOCK_NTFY_SCRIPT="$FX/ntfy_stub.sh" \
        GIT_PUSH_BLOCK_PYTHON="$py" \
        GIT_PUSH_BLOCK_REGISTRY="$reg" \
        GIT_PUSH_BLOCK_FACTORY_ROOT="$WT" \
        "$@" \
        bash "$FX/self/scripts/pretooluse_git_push_block.sh" < "$payload"
}

assert_deny() {
    [ "$status" -eq 0 ]
    [[ "$output" == *'"permissionDecision"'*'deny'* ]]
}

assert_allow() {
    [ "$status" -eq 0 ]
    [[ "$output" != *'permissionDecision'* ]]
}

# ───────────── A: 通すべき呼び(旗 factory on・登録簿どおり) ─────────────

@test "A1: ctr-12 の worktree で git push -u origin ctr-12-add-foo は通る" {
    run_hook "$P" "$CTR12" on_open
    assert_allow
}

@test "A2: 別の cwd から git -C <ctr-12 の絶対路> push origin ctr-12-add-foo は通る" {
    run_hook "git -C $CTR12 push origin ctr-12-add-foo" /home/nishikawa on_open
    assert_allow
}

@test "A3: worktree の下位ディレクトリ(sub/)の cwd からも通る" {
    run_hook "git push origin ctr-12-add-foo" "$CTR12/sub" on_open
    assert_allow
}

@test "A4: -C が相対路(cwd=worktrees/prodrepo, -C ctr-12)でも通る" {
    run_hook "git -C ctr-12 push origin ctr-12-add-foo" "$WT/prodrepo" on_open
    assert_allow
}

@test "A5: helper の並びが『store → 空値 → shogun-factory』(消去してから足す形)なら通る" {
    run_hook "git push origin ctr-6-x" "$WT/resethelper/ctr-6" on_open
    assert_allow
}

@test "A6: payload に cwd が無くても、-C が絶対路ならば通る" {
    run_hook "git -C $CTR12 push origin ctr-12-add-foo" - on_open
    assert_allow
}

# ───────────── D: 止まるべき呼び(旗 factory on でも止まる) ─────────────

@test "D1: main へ(git push origin main)は止まる" {
    run_hook "git push origin main" "$CTR12" on_open
    assert_deny
}

@test "D2: cwd が製品の元の clone(worktrees の外)は止まる" {
    run_hook "git push origin ctr-12-add-foo" "$FX/main/prodrepo" on_open
    assert_deny
}

@test "D3: cd <worktree> && git push ...(cd を連ねた形)は止まる" {
    run_hook "cd $CTR12 && git push origin ctr-12-add-foo" /home/nishikawa on_open
    assert_deny
}

@test "D4: --force を付けると止まる" {
    run_hook "git push --force origin ctr-12-add-foo" "$CTR12" on_open
    assert_deny
}

@test "D5: refspec で main へ(origin ctr-12-add-foo:main)は止まる" {
    run_hook "git push origin ctr-12-add-foo:main" "$CTR12" on_open
    assert_deny
}

@test "D6: git push origin HEAD(ブランチ名を書かぬ)は止まる" {
    run_hook "git push origin HEAD" "$CTR12" on_open
    assert_deny
}

@test "D7: 2本の push を && でつなぐ(1本目は適合・2本目は main)は止まる" {
    run_hook "git push origin ctr-12-add-foo && git push origin main" "$CTR12" on_open
    assert_deny
}

@test "D8: 変数で分けた形(D=...; git -C \"\$D\" push ...)は止まる" {
    run_hook "D=$CTR12; git -C \"\$D\" push origin ctr-12-add-foo" /home/nishikawa on_open
    assert_deny
}

@test "D9: --all は止まる" {
    run_hook "git push --all origin" "$CTR12" on_open
    assert_deny
}

@test "D9b: --mirror・--tags は止まる" {
    run_hook "git push --mirror origin" "$CTR12" on_open
    assert_deny
    run_hook "git push --tags origin" "$CTR12" on_open
    assert_deny
}

@test "D10: 本陣(self)の worktree は、登録簿が誤って factory: true でも止まる" {
    run_hook "git push origin ctr-7-selfpush" "$WT/self/ctr-7" on_open
    assert_deny
}

@test "D11: 登録簿が factory: false の repo は止まる" {
    run_hook "git push origin ctr-3-x" "$WT/nofactory/ctr-3" on_open
    assert_deny
}

@test "D12: ブランチ名が今の HEAD と違う(ctr-12-other)は止まる" {
    run_hook "git push origin ctr-12-other" "$CTR12" on_open
    assert_deny
}

@test "D13: remote が SSH の URL(殿の鍵の道)は止まる" {
    run_hook "git push origin ctr-13-x" "$WT/sshrepo/ctr-13" on_open
    assert_deny
}

@test "D14: credential helper が shogun-factory の物でないと止まる" {
    run_hook "git push origin ctr-4-x" "$WT/nohelper/ctr-4" on_open
    assert_deny
}

@test "D15: remote.origin.pushurl が別の宛先だと止まる" {
    run_hook "git push origin ctr-14-x" "$WT/pushurl/ctr-14" on_open
    assert_deny
}

@test "D16: url.<x>.pushInsteadOf で push 先が書き換わると止まる" {
    run_hook "git push origin ctr-15-x" "$WT/insteadof/ctr-15" on_open
    assert_deny
}

@test "D17: worktrees の下の名前だが実体は本陣のシンボリックリンク(ctr-99 -> self)は止まる" {
    run_hook "git push origin ctr-99-x" "$WT/prodrepo/ctr-99" on_open
    assert_deny
}

@test "D18: payload に cwd が無く -C も無いと止まる" {
    run_hook "$P" - on_open
    assert_deny
}

@test "D19: 登録簿が読めぬ(YAML が壊れている)と止まる" {
    run_hook "$P" "$CTR12" on_open "$FX/projects_broken.yaml"
    assert_deny
}

@test "D20: 登録簿の路が無いと止まる" {
    run_hook "$P" "$CTR12" on_open "$FX/no_such.yaml"
    assert_deny
}

@test "D21: 旗 git_push_factory_allow が off(既定)なら止まる" {
    run_hook "$P" "$CTR12" fac_off
    assert_deny
}

@test "D22: 旗の行そのものが無い(既定=off)なら止まる" {
    run_hook "$P" "$CTR12" open
    assert_deny
}

@test "D23: 環境変数前置(GIT_SSH_COMMAND=x git push ...)は止まる" {
    run_hook "GIT_SSH_COMMAND=x $P" "$CTR12" on_open
    assert_deny
}

@test "D24: git -c credential.helper=x push ...(-c は文法に無い)は止まる" {
    run_hook "git -c credential.helper=x push origin ctr-12-add-foo" "$CTR12" on_open
    assert_deny
}

@test "D25: bash -c で包むと止まる" {
    run_hook "bash -c '$P'" "$CTR12" on_open
    assert_deny
}

@test "D26: helper の並びに store が残る(空値での消去なし)と止まる" {
    run_hook "git push origin ctr-5-x" "$WT/extrahelper/ctr-5" on_open
    assert_deny
}

@test "D27: 本陣の根で git push origin main は、登録簿が正しくても止まる" {
    run_hook "git push origin main" "$FX/self" on_open
    assert_deny
}

@test "D28: git -C <本陣> push origin ctr-7-selfpush は止まる" {
    run_hook "git -C $FX/self push origin ctr-7-selfpush" /home/nishikawa on_open
    assert_deny
}

@test "D29: シンボリックリンク(ctr-99 -> 本陣)を -C で指す形も止まる" {
    run_hook "git -C $WT/prodrepo/ctr-99 push origin ctr-99-x" /home/nishikawa on_open
    assert_deny
}

# ───────────── N: 巻き込まぬ・殿の環境 ─────────────

@test "N1: push を含まぬ呼び(git status)は通る" {
    run_hook "git status" "$CTR12" on_open
    assert_allow
}

@test "N2: 地の文に push を含む(echo \"git push is blocked\")は通る" {
    run_hook 'echo "git push is blocked"' "$CTR12" on_open
    assert_allow
}

@test "N3: PUSH_APPROVED=1(殿の環境)なら main への push も通る" {
    run_hook "git push origin main" "$CTR12" on_open "$FX/projects.yaml" "$PROJECT_ROOT/.venv/bin/python3" PUSH_APPROVED=1
    assert_allow
}

# ───────────── F: 内側の失敗(git_push_fail_mode) ─────────────

@test "F1: [open] python が見つからぬ + git push origin main は通る(現行どおり)" {
    run_hook "git push origin main" "$CTR12" open "$FX/projects.yaml" /nonexistent/python3
    assert_allow
}

@test "F2: [closed] python が見つからぬ + git push origin main は止まる(FAIL-CLOSED-DENY を記録・ntfy)" {
    run_hook "git push origin main" "$CTR12" closed "$FX/projects.yaml" /nonexistent/python3
    assert_deny
    /usr/bin/grep -q "FAIL-CLOSED-DENY" "$FX/log.txt"
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        /usr/bin/grep -q "fail-closed" "$FX/ntfy.log" && break
        sleep 0.2
    done
    /usr/bin/grep -q "fail-closed" "$FX/ntfy.log"
}

@test "F3: [closed] python が見つからぬ + git -C x push origin main(大域オプション)は止まる" {
    run_hook "git -C /x push origin main" "$CTR12" closed "$FX/projects.yaml" /nonexistent/python3
    assert_deny
}

@test "F4: [closed] python が見つからぬ + 無関係な呼び(echo pushed)は通る" {
    run_hook "echo pushed" "$CTR12" closed "$FX/projects.yaml" /nonexistent/python3
    assert_allow
}

@test "F5: [closed] python が見つからぬ + push を含まぬ呼び(ls)は通る" {
    run_hook "ls" "$CTR12" closed "$FX/projects.yaml" /nonexistent/python3
    assert_allow
}

@test "F6: [open] 旗の打ち間違い(enfroce) + git push origin main は通る(現行: 黙って off)" {
    run_hook "git push origin main" "$CTR12" typo_open
    assert_allow
}

@test "F7: [closed] 旗の打ち間違い(enfroce) + git push origin main は止まる" {
    run_hook "git push origin main" "$CTR12" typo_cls
    assert_deny
}

@test "F8: [設定ファイルが無い] git push origin main は止まる" {
    run_hook "git push origin main" "$CTR12" "$FX/does_not_exist.yaml"
    assert_deny
}

@test "F9: [設定ファイルが無い] ls は通る" {
    run_hook "ls" "$CTR12" "$FX/does_not_exist.yaml"
    assert_allow
}

@test "F10: [closed] 明示の off は off のまま(殿が意図して切る道は残る)" {
    run_hook "git push origin main" "$CTR12" off_cls
    assert_allow
}

@test "F11: [closed + factory on] 登録簿が壊れていても、本陣への push は止まる" {
    run_hook "git push origin main" "$FX/self" on_closed "$FX/projects_broken.yaml"
    assert_deny
}

@test "F12: [closed] python が異常終了(終了コード 3)+ git push origin main は止まる" {
    run_hook "git push origin main" "$CTR12" closed "$FX/projects.yaml" "$FX/py_fail.sh"
    assert_deny
    /usr/bin/grep -q "FAIL-CLOSED-DENY" "$FX/log.txt"
}

@test "F13: [open] python が異常終了(終了コード 3)なら今どおり FAIL-OPEN で通る" {
    run_hook "git push origin main" "$CTR12" open "$FX/projects.yaml" "$FX/py_fail.sh"
    assert_allow
    /usr/bin/grep -q "FAIL-OPEN" "$FX/log.txt"
}

# ───────────── E: 旗が既定(off / open)の時は今と同じ挙動 ─────────────

@test "E1: 旗が無い(既定)の時、A 系の呼びも全部止まる(今の hook と同じ)" {
    local c
    for c in "$P" "git -C $CTR12 push origin ctr-12-add-foo" "git push origin ctr-12-add-foo"; do
        run_hook "$c" "$CTR12" open
        assert_deny
        run_hook "$c" "$CTR12" fac_off
        assert_deny
    done
}

@test "E2: 旗が既定の時、deny の文は今と同じ(PUSH_APPROVED=1 の説明)" {
    run_hook "git push origin main" "$CTR12" open
    assert_deny
    [[ "$output" == *"git push blocked (cmd_159): PUSH_APPROVED=1 is not set in the hook process environment"* ]]
}

@test "E3: 旗が既定の時、git_push_block_enabled の off は off のまま(通る)" {
    run_hook "git push origin main" "$CTR12" off_open
    assert_allow
}

@test "E4: 旗が既定の時、PUSH_APPROVED=1 なら通る" {
    run_hook "git push origin main" "$CTR12" open "$FX/projects.yaml" "$PROJECT_ROOT/.venv/bin/python3" PUSH_APPROVED=1
    assert_allow
}
