#!/usr/bin/env bats
# credential_helper.bats — git の credential helper と gh のラッパーの試験(cmd_332 subtask_332b)
#
# 対象:
#   scripts/factory/git-credential-shogun-factory
#   scripts/factory/gh-factory
#
# 縛り:
#   - 本物の gh は一度も走らせぬ(PATH の先頭に偽の gh)
#   - GitHub へ繋がぬ(宛先は 127.0.0.1 の偽の git サーバー。helper の直の試験は繋がぬ)
#   - 殿の ~/.gitconfig・~/.config/gh に触れぬ(HOME・GIT_CONFIG_GLOBAL を試験の箱に隔てる)
#   - 発行は偽(tests/factory/credential_helper_fixtures/fake-issue-token)
#
# 実行: bats tests/factory/credential_helper.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    HELPER="$REPO/scripts/factory/git-credential-shogun-factory"
    GHF="$REPO/scripts/factory/gh-factory"
    FIX="$REPO/tests/factory/credential_helper_fixtures"

    T="$BATS_TEST_TMPDIR"
    mkdir -p "$T/home" "$T/bin" "$T/issue" "$T/gitroot" "$T/work" "$T/logs"

    # 殿の環境から隔てる
    export HOME="$T/home"
    export XDG_CONFIG_HOME="$T/home/.config"
    export GIT_CONFIG_GLOBAL="$T/home/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_TERMINAL_PROMPT=0
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
    export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
    unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST
    # 殿の global に store が居る想定(塞ぐ対象)
    printf '[credential]\n\thelper = store\n' >"$GIT_CONFIG_GLOBAL"

    # 偽の発行
    export FAKE_ISSUE_DIR="$T/issue"
    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$FIX/fake-issue-token"
    unset FAKE_ISSUE_MODE

    # 登録簿(helper の直の試験用。https の GitHub 風の URL。繋ぎには行かぬ)
    export SHOGUN_FACTORY_REGISTRY="$T/registry.yaml"
    cat >"$SHOGUN_FACTORY_REGISTRY" <<'EOF'
projects:
  - id: fake-product
    path: /nonexistent/fake-product
    factory: true
    remote: https://github.com/shogun-test/fake-repo.git
  - id: not-factory
    path: /nonexistent/not-factory
    factory: false
    remote: https://github.com/shogun-test/not-factory.git
  - id: no-remote-field
    path: /nonexistent/no-remote
    factory: true
  - id: push-only
    path: /nonexistent/push-only
    push_via_app: true
    leak_scan: true
    remote: https://github.com/shogun-test/push-only.git
  - id: push-off
    path: /nonexistent/push-off
    push_via_app: false
    remote: https://github.com/shogun-test/push-off.git
  - id: push-quoted
    path: /nonexistent/push-quoted
    push_via_app: "true"
    remote: https://github.com/shogun-test/push-quoted.git
  - id: scan-only
    path: /nonexistent/scan-only
    leak_scan: true
    remote: https://github.com/shogun-test/scan-only.git
EOF

    # 偽の gh を PATH の先頭へ
    ln -s "$FIX/fake-gh" "$T/bin/gh"
    export PATH="$T/bin:$PATH"
    export FAKE_GH_LOG="$T/logs/fake_gh.log"
    export FAKE_GH_EXPECT="$FAKE_ISSUE_DIR/secret/last_token"
    export SHOGUN_FACTORY_GH_CONFIG_DIR="$T/ghcfg"
}

teardown() {
    # 偽の git サーバーを止める(kill は使わぬ。止める道は /__quit)
    if [ -n "${SERVER_PORT:-}" ]; then
        curl -s --max-time 3 "http://127.0.0.1:$SERVER_PORT/__quit" >/dev/null 2>&1 || true
    fi
}

# ---------- 補助 ----------

helper_get() { # protocol host path
    printf 'protocol=%s\nhost=%s\npath=%s\n\n' "$1" "$2" "$3" | "$HELPER" get
}

assert_no_token_in() { # 探す場所…(secret の置き場は含めぬこと)
    # 対照: 何かが発行されている(でなければ「0件」が空振りで通る)
    [ -s "$FAKE_ISSUE_DIR/secret/issued.txt" ]
    run grep -rF -f "$FAKE_ISSUE_DIR/secret/issued.txt" -- "$@"
    [ "$status" -eq 1 ] || { echo "token が残っている:"; echo "$output" | sed 's/^\(.\{0,200\}\).*/\1/'; return 1; }
}

start_server() {
    git init -q --bare "$T/gitroot/test/fake.git"
    git -C "$T/gitroot/test/fake.git" config http.receivepack true
    python3 -I "$FIX/fake_git_http.py" --root "$T/gitroot" --port-file "$T/server.port" \
        --log "$T/logs/server.log" --lifetime 100 >"$T/logs/server.out" 2>&1 3>&- &
    for _ in $(seq 1 50); do [ -s "$T/server.port" ] && break; sleep 0.1; done
    [ -s "$T/server.port" ]
    SERVER_PORT="$(cat "$T/server.port")"
    # 登録簿をこの宛先に向ける(http は loopback だけ許される)
    cat >"$SHOGUN_FACTORY_REGISTRY" <<EOF
projects:
  - id: fake-product
    path: $T/work/fake
    factory: true
    remote: http://127.0.0.1:$SERVER_PORT/test/fake.git
EOF
}

# header の雛形のとおりに設定する(reset=1 なら並びを空にする)
make_client() { # reset(1|0)
    git init -q -b main "$T/work/fake"
    git -C "$T/work/fake" remote add origin "http://127.0.0.1:$SERVER_PORT/test/fake.git"
    echo hello >"$T/work/fake/a.txt"
    git -C "$T/work/fake" add a.txt
    git -C "$T/work/fake" commit -q -m "init"
    git -C "$T/work/fake" config extensions.worktreeConfig true
    if [ "$1" = 1 ]; then
        git -C "$T/work/fake" config --worktree --add credential.helper ''
    fi
    git -C "$T/work/fake" config --worktree --add credential.helper "$HELPER"
    git -C "$T/work/fake" config --worktree credential.useHttpPath true
    git -C "$T/work/fake" config --worktree core.askPass ''
}

# ================= git-credential-shogun-factory: get =================

@test "get: 登録簿の remote に合えば username=x-access-token と password=<token> を返す(形)" {
    run helper_get https github.com shogun-test/fake-repo.git
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "username=x-access-token" ]
    [[ "${lines[1]}" =~ ^password=ghs_FAKE_1_[0-9a-f]{24}$ ]]
    [ "${#lines[@]}" -eq 2 ]
    # 発行は profile=git・登録簿の id で呼ばれた
    [ "$(cat "$FAKE_ISSUE_DIR/calls.log")" = "project=fake-product profile=git" ]
    # 返した token は発行した token
    [ "${lines[1]}" = "password=$(cat "$FAKE_ISSUE_DIR/secret/last_token")" ]
}

@test "get: .git の有無・大文字小文字・末尾 / の違いは同じ repo と見る" {
    for p in shogun-test/fake-repo shogun-test/fake-repo.git Shogun-Test/Fake-Repo.git shogun-test/fake-repo/; do
        run helper_get https GitHub.com "$p"
        [ "$status" -eq 0 ] || { echo "path=$p status=$status out=$output"; return 1; }
        [ "${lines[0]}" = "username=x-access-token" ]
    done
}

@test "get: 呼ばれるたびに発行する(token を持ち回らぬ)" {
    helper_get https github.com shogun-test/fake-repo.git >"$T/o1"
    helper_get https github.com shogun-test/fake-repo.git >"$T/o2"
    [ "$(wc -l <"$FAKE_ISSUE_DIR/calls.log")" -eq 2 ]
    ! diff -q "$T/o1" "$T/o2" >/dev/null || false   # 毎回新しい token
}

@test "get: 登録簿に無い repo は理由を標準エラーに出して止まる・発行は呼ばぬ・token は出ぬ" {
    run --separate-stderr helper_get https github.com shogun-test/unknown-repo.git
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"登録簿"* ]]
    [[ "$stderr" == *"shogun-test/unknown-repo"* ]]
    [[ "$output" != *"password="* ]]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

@test "get: factory: true でない project は対象にせぬ" {
    run --separate-stderr helper_get https github.com shogun-test/not-factory.git
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"登録簿"* ]]
    [[ "$output" != *"password="* ]]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

@test "get: a push_via_app project gets a token, issued with profile=git" {
    run helper_get https github.com shogun-test/push-only.git
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "username=x-access-token" ]
    [ "${lines[1]}" = "password=$(cat "$FAKE_ISSUE_DIR/secret/last_token")" ]
    [ "$(cat "$FAKE_ISSUE_DIR/calls.log")" = "project=push-only profile=git" ]
}

@test "get: push_via_app false or quoted, and leak_scan alone, are not served" {
    for repo in push-off push-quoted scan-only; do
        run --separate-stderr helper_get https github.com "shogun-test/$repo.git"
        [ "$status" -ne 0 ] || { echo "$repo passed"; return 1; }
        [[ "$stderr" == *"shogun-test/$repo"* ]]
        [[ "$output" != *"password="* ]]
    done
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

@test "get: 登録簿が読めぬ時は理由付きで止まる" {
    SHOGUN_FACTORY_REGISTRY="$T/nonexistent.yaml" run --separate-stderr helper_get https github.com shogun-test/fake-repo.git
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"登録簿を読めぬ"* ]]
    [[ "$output" != *"password="* ]]
}

@test "get: remote が重なる登録は止まる(曖昧なまま発行せぬ)" {
    cat >"$SHOGUN_FACTORY_REGISTRY" <<'EOF'
projects:
  - {id: a, factory: true, remote: "https://github.com/o/r.git"}
  - {id: b, factory: true, remote: "https://github.com/o/r"}
EOF
    run --separate-stderr helper_get https github.com o/r.git
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"重なる"* ]]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

@test "get: 登録簿の remote に認証情報が入っていたら止まる" {
    cat >"$SHOGUN_FACTORY_REGISTRY" <<'EOF'
projects:
  - {id: a, factory: true, remote: "https://user:pw@github.com/o/r.git"}
EOF
    run --separate-stderr helper_get https github.com o/r.git
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"認証情報"* ]]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

@test "get: path が渡されぬ時(useHttpPath 無し)は設定を促して止まる" {
    run --separate-stderr bash -c "printf 'protocol=https\nhost=github.com\n\n' | '$HELPER' get"
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"useHttpPath"* ]]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

@test "get: loopback 以外の http には token を送らぬ" {
    run --separate-stderr helper_get http github.com shogun-test/fake-repo.git
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"http"* ]]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
    run --separate-stderr helper_get ssh github.com shogun-test/fake-repo.git
    [ "$status" -ne 0 ]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

@test "get: 発行の失敗は理由付きで止まる・password は出ぬ" {
    FAKE_ISSUE_MODE=fail run --separate-stderr helper_get https github.com shogun-test/fake-repo.git
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"App is not installed on project fake-product"* ]]   # 発行側の理由がそのまま届く
    [[ "$stderr" == *"token の発行に失敗した"* ]]
    [[ "$stderr" == *"project=fake-product"* ]]
    [[ "$output" != *"password="* ]]
    [[ "$output" == *"quit=1"* ]]
}

@test "get: 発行の出力が空・複数行・token の形でない時は使わず止まる" {
    for mode in empty multiline badchars; do
        FAKE_ISSUE_MODE=$mode run --separate-stderr helper_get https github.com shogun-test/fake-repo.git
        [ "$status" -ne 0 ] || { echo "mode=$mode が通った"; return 1; }
        [[ "$output" != *"password="* ]] || { echo "mode=$mode で password が出た"; return 1; }
        [[ "$stderr" == *"発行の出力"* ]] || { echo "mode=$mode stderr=$stderr"; return 1; }
    done
}

# ================= store / erase =================

@test "store・erase: 何も書かず何も返さず発行も呼ばぬ" {
    before="$(find "$T/home" "$T/work" "$FAKE_ISSUE_DIR" -type f 2>/dev/null | sort | xargs -r sha256sum)"
    run bash -c "printf 'protocol=https\nhost=github.com\npath=shogun-test/fake-repo.git\nusername=x-access-token\npassword=ghs_FAKE_STOREME\n\n' | '$HELPER' store"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run bash -c "printf 'protocol=https\nhost=github.com\npath=shogun-test/fake-repo.git\nusername=x-access-token\npassword=ghs_FAKE_STOREME\n\n' | '$HELPER' erase"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    after="$(find "$T/home" "$T/work" "$FAKE_ISSUE_DIR" -type f 2>/dev/null | sort | xargs -r sha256sum)"
    [ "$before" = "$after" ]
    [ ! -e "$HOME/.git-credentials" ]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
    # 渡された値がどこにも書かれていない
    run grep -rF "ghs_FAKE_STOREME" "$T/home" "$T/work" "$FAKE_ISSUE_DIR"
    [ "$status" -eq 1 ]
}

@test "未知の操作は使い方を出して exit 2" {
    run --separate-stderr "$HELPER" bogus
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"usage"* ]]
}

# ================= 実の git push(127.0.0.1 の偽の宛先) =================

@test "git push: helper だけで認証が通り、token は URL・config・.git-credentials・ログのどこにも残らぬ" {
    start_server
    make_client 1

    run timeout 60 git -C "$T/work/fake" push origin main
    echo "$output" >"$T/logs/push1.out"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }

    # 宛先に届いた(認証が通って)
    [ "$(git -C "$T/gitroot/test/fake.git" rev-parse main)" = "$(git -C "$T/work/fake" rev-parse HEAD)" ]
    # 認証の経緯: 最初は auth=none(401)、その後 helper の token で auth=ok。auth=bad は 0
    grep -q 'auth=none' "$T/logs/server.log"
    grep -q 'auth=ok' "$T/logs/server.log"
    ! grep -q 'auth=bad' "$T/logs/server.log" || false
    # 発行は profile=git
    grep -qx 'project=fake-product profile=git' "$FAKE_ISSUE_DIR/calls.log"

    # remote の URL は素のまま
    [ "$(git -C "$T/work/fake" remote get-url origin)" = "http://127.0.0.1:$SERVER_PORT/test/fake.git" ]
    # 他の helper(store)に書かせる道が塞がっている
    [ ! -e "$HOME/.git-credentials" ]
    [ ! -e "$XDG_CONFIG_HOME/git/credentials" ]

    # token の字が、試験の箱のどこにも無い(secret の置き場は除く)。0 件
    assert_no_token_in "$T/home" "$T/work" "$T/gitroot" "$T/logs" "$T/server.port"
    # 標準出力・標準エラー(push の出力)にも無い
    run grep -F -f "$FAKE_ISSUE_DIR/secret/issued.txt" "$T/logs/push1.out"
    [ "$status" -eq 1 ]
}

@test "git push: 2 回押すと発行も 2 回(毎回新しい token・持ち回らぬ)" {
    start_server
    make_client 1
    run timeout 60 git -C "$T/work/fake" push origin main
    [ "$status" -eq 0 ]
    echo more >>"$T/work/fake/a.txt"
    git -C "$T/work/fake" commit -q -am "second"
    run timeout 60 git -C "$T/work/fake" push origin main
    [ "$status" -eq 0 ]
    [ "$(wc -l <"$FAKE_ISSUE_DIR/calls.log")" -eq 2 ]
    # 発行した token は 2 種(issued.txt は token と base64 の 2 行 1 組)
    [ "$(grep -c '^ghs_FAKE_' "$FAKE_ISSUE_DIR/secret/issued.txt")" -eq 2 ]
    [ "$(grep '^ghs_FAKE_' "$FAKE_ISSUE_DIR/secret/issued.txt" | sort -u | wc -l)" -eq 2 ]
    [ "$(git -C "$T/gitroot/test/fake.git" rev-parse main)" = "$(git -C "$T/work/fake" rev-parse HEAD)" ]
    assert_no_token_in "$T/home" "$T/work" "$T/gitroot" "$T/logs"
}

@test "対照: 並びを空にせぬ設定では store が token を書く(上の「残らぬ」試験が空振りでない証)" {
    start_server
    make_client 0     # reset 無し: global の store が先に居る
    run timeout 60 git -C "$T/work/fake" push origin main
    [ "$status" -eq 0 ]
    # 塞がぬと、store が ~/.git-credentials に token を書いてしまう
    [ -s "$HOME/.git-credentials" ]
    run grep -rF -f "$FAKE_ISSUE_DIR/secret/issued.txt" "$HOME/.git-credentials"
    [ "$status" -eq 0 ]
}

@test "git push: 発行の失敗は理由付きで止まり、何も push されず、ぶら下がらぬ" {
    start_server
    make_client 1
    FAKE_ISSUE_MODE=fail run timeout 30 git -C "$T/work/fake" push origin main
    echo "$output" >"$T/logs/push_fail.out"
    [ "$status" -ne 0 ]
    [ "$status" -ne 124 ]   # timeout で切られたのではない(ぶら下がっていない)
    [[ "$output" == *"App is not installed on project fake-product"* ]]
    [[ "$output" == *"token の発行に失敗した"* ]]
    # 宛先に ref は出来ていない
    run git -C "$T/gitroot/test/fake.git" rev-parse --verify -q main
    [ "$status" -ne 0 ]
    # 認証つきの要求は 1 件も通っていない
    ! grep -q 'auth=ok' "$T/logs/server.log" || false
}

@test "git push: 登録簿に無い repo へは token を発行せず理由付きで止まる" {
    start_server
    make_client 1
    git -C "$T/work/fake" remote set-url origin "http://127.0.0.1:$SERVER_PORT/other/unknown.git"
    run timeout 30 git -C "$T/work/fake" push origin main
    [ "$status" -ne 0 ]
    [ "$status" -ne 124 ]
    [[ "$output" == *"登録簿"* ]]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

# ================= gh-factory =================

@test "gh-factory: 子の gh に token を渡し、引数はそのまま・終了コードも gh のまま" {
    FAKE_GH_EXIT=7 run "$GHF" fake-product issue list --repo "shogun-test/fake repo" --json "a,b"
    [ "$status" -eq 7 ]
    log="$FAKE_GH_LOG"
    grep -qx 'argc=6' "$log"
    grep -qx 'arg=issue' "$log"
    grep -qx 'arg=list' "$log"
    grep -qx 'arg=shogun-test/fake repo' "$log"     # 空白を含む引数が壊れぬ
    grep -qx 'arg=a,b' "$log"
    grep -qx 'gh_token_present=yes' "$log"
    grep -qx 'gh_token_matches_last_issued=yes' "$log"
    [ "$(cat "$FAKE_ISSUE_DIR/calls.log")" = "project=fake-product profile=gh" ]
}

@test "gh-factory: gh は殿の設定を読まぬ専用の置き場を向く・端末の問いと更新の通知は止める" {
    run "$GHF" fake-product auth status
    [ "$status" -eq 0 ]
    grep -qx "gh_config_dir=$T/ghcfg" "$FAKE_GH_LOG"
    ! grep -q "gh_config_dir=.*/.config/gh" "$FAKE_GH_LOG" || false
    grep -qx 'gh_prompt_disabled=1' "$FAKE_GH_LOG"
    [ -d "$T/ghcfg" ]
    [ "$(stat -c %a "$T/ghcfg")" = "700" ]
}

@test "gh-factory: gh の利用の統計は止める(統計の子の process が token を含む環境を受けて残らぬよう)" {
    # 親の環境が統計を有効にしていても、包みが false に直して gh へ渡す
    GH_TELEMETRY=enabled run "$GHF" fake-product auth status
    [ "$status" -eq 0 ]
    grep -qx 'gh_telemetry=false' "$FAKE_GH_LOG"
}

@test "gh-factory: 既定の置き場は陣の根の .work/gh-factory/ghcfg(~/.config/gh ではない)" {
    unset SHOGUN_FACTORY_GH_CONFIG_DIR
    run "$GHF" fake-product auth status
    [ "$status" -eq 0 ]
    grep -qx "gh_config_dir=$REPO/.work/gh-factory/ghcfg" "$FAKE_GH_LOG"
    # 追われぬ所: 置き場に出来る物(gh が書く config.yml・hosts.yml など)は git の追う対象にならぬ
    # (ディレクトリ自体は !*/ で除外されぬが、中の字面のファイルは * で除外される)
    for f in hosts.yml config.yml state.yml; do
        run git -C "$REPO" check-ignore -q ".work/gh-factory/ghcfg/$f"
        [ "$status" -eq 0 ] || { echo "$f が追われる"; return 1; }
    done
}

@test "gh-factory: 親から継がれた別の身元・宛先(GITHUB_TOKEN・GH_HOST 等)は子に渡らず、token は発行した物になる" {
    GH_TOKEN=old_parent_token GITHUB_TOKEN=gh1 GH_ENTERPRISE_TOKEN=gh2 GH_HOST=evil.example run "$GHF" fake-product repo view
    [ "$status" -eq 0 ]
    grep -qx 'gh_token_matches_last_issued=yes' "$FAKE_GH_LOG"
    grep -qx 'github_token_present=no' "$FAKE_GH_LOG"
    grep -qx 'gh_enterprise_token_present=no' "$FAKE_GH_LOG"
    grep -qx 'gh_host_present=no' "$FAKE_GH_LOG"
}

@test "gh-factory: 終わった後、親の環境にも箱のどこにも token が残らぬ" {
    run bash -c '
        export GH_TOKEN=parent_original
        "$0" fake-product issue list >/dev/null
        echo "parent_gh_token=$GH_TOKEN"
        echo "-- env --"; env
        echo "-- set --"; set
    ' "$GHF"
    [ "$status" -eq 0 ]
    [[ "$output" == *"parent_gh_token=parent_original"* ]]    # 親の値は触られぬ
    echo "$output" >"$T/logs/parent_env.out"
    assert_no_token_in "$T/logs/parent_env.out" "$T/home" "$T/ghcfg" "$T/logs/fake_gh.log" "$T/bin"
    # fake gh の記録には token の値が無く、有無だけがある
    grep -qx 'gh_token_matches_last_issued=yes' "$FAKE_GH_LOG"
}

@test "gh-factory: token は argv に載らず(ps で見えぬ)、exec で wrapper は残らぬ" {
    run "$GHF" fake-product issue list
    [ "$status" -eq 0 ]
    grep -qx 'proc_cmdline_has_token=no' "$FAKE_GH_LOG"
    # 親(bats 側の bash)の下に gh-factory が居残っていない = exec で gh に置き換わった
    ! grep -qx 'parent_comm=gh-factory' "$FAKE_GH_LOG" || false
}

@test "gh-factory(記録): 子が動く間、token は子の環境として同じ利用者から /proc で読める" {
    # 残る危うさの実証。値は書かず有無だけ記録する。
    run "$GHF" fake-product issue list
    [ "$status" -eq 0 ]
    grep -qx 'proc_environ_has_token=yes' "$FAKE_GH_LOG"
}

@test "gh-factory: 発行の失敗は理由付きで止まり、gh は走らぬ" {
    FAKE_ISSUE_MODE=fail run --separate-stderr "$GHF" fake-product issue list
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"App is not installed on project fake-product"* ]]
    [[ "$stderr" == *"token の発行に失敗した"* ]]
    [ ! -e "$FAKE_GH_LOG" ]
}

@test "gh-factory: 発行の出力が空・複数行・token の形でない時は gh を走らせぬ" {
    for mode in empty multiline badchars; do
        FAKE_ISSUE_MODE=$mode run --separate-stderr "$GHF" fake-product issue list
        [ "$status" -ne 0 ] || { echo "mode=$mode が通った"; return 1; }
        [ ! -e "$FAKE_GH_LOG" ] || { echo "mode=$mode で gh が走った"; return 1; }
    done
}

@test "gh-factory: project_id の字が不正・引数不足は走らせぬ" {
    run --separate-stderr "$GHF" -x issue list
    [ "$status" -ne 0 ]
    run --separate-stderr "$GHF" "a b" issue list
    [ "$status" -ne 0 ]
    run --separate-stderr "$GHF" 'a;b' issue list
    [ "$status" -ne 0 ]
    run --separate-stderr "$GHF" fake-product
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"usage"* ]]
    run --separate-stderr "$GHF"
    [ "$status" -eq 2 ]
    [ ! -e "$FAKE_GH_LOG" ]
    [ ! -e "$FAKE_ISSUE_DIR/calls.log" ]
}

# ================= 既定の発行の呼び(本番の形) =================

@test "既定の発行の呼びは sudo -n -u ghapp /usr/local/lib/shogun-factory/issue-token <project_id> <profile>" {
    # 偽の sudo を PATH の先頭に置き、引数の形だけを記録させる(本物の sudo は呼ばぬ)
    cat >"$T/bin/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_SUDO_LOG"
echo "ghs_FAKE_viasudo"
EOF
    chmod +x "$T/bin/sudo"
    export FAKE_SUDO_LOG="$T/logs/sudo.log"
    unset SHOGUN_FACTORY_ISSUE_TOKEN_BIN

    run helper_get https github.com shogun-test/fake-repo.git
    [ "$status" -eq 0 ]
    [ "${lines[1]}" = "password=ghs_FAKE_viasudo" ]
    run "$GHF" fake-product issue list
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$FAKE_SUDO_LOG")" = "-n -u ghapp /usr/local/lib/shogun-factory/issue-token fake-product git" ]
    [ "$(sed -n 2p "$FAKE_SUDO_LOG")" = "-n -u ghapp /usr/local/lib/shogun-factory/issue-token fake-product gh" ]
}
