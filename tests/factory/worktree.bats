#!/usr/bin/env bats
# worktree.bats — scripts/factory/worktree.sh の試験(cmd_333 subtask_333b)
#
# 縛り:
#   - 使い捨ての repo・登録簿・worktree の根は、すべて repo の中の追われぬ所 .work/ の下に試験の中で作る
#     (/tmp や /home/nishikawa/worktrees には作らぬ。peak-sim 等の本物の製品 repo には触れぬ)
#   - GitHub へ繋がぬ(remote を持たぬ repo のみ。fetch・push は走らぬ)
#   - 殿の ~/.gitconfig に触れぬ(HOME・GIT_CONFIG_GLOBAL を試験の箱に隔てる)
#
# 実行: bats tests/factory/worktree.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    WT="$REPO/scripts/factory/worktree.sh"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_wt_test.XXXXXX")"
    # 追われぬ所であることの確認(追われる所に作ったら試験を止める)
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/home" "$BASE/repos" "$BASE/root"
    export HOME="$BASE/home"
    export XDG_CONFIG_HOME="$BASE/home/.config"
    export GIT_CONFIG_GLOBAL="$BASE/home/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid
    export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
    export GIT_TERMINAL_PROMPT=0

    # 使い捨ての製品 repo(remote なし)
    DEMO="$BASE/repos/demo-app"
    git init -q -b main "$DEMO"
    printf 'hello\n' > "$DEMO/README.md"
    git -C "$DEMO" add README.md
    git -C "$DEMO" commit -q -m "init"

    cat > "$BASE/projects.yaml" <<EOF
projects:
  - id: demo
    path: "$DEMO"
    factory: true
    default_branch: main
  - id: plain
    path: "$DEMO"
    factory: false
    default_branch: main
  - id: pushonly
    path: "$DEMO"
    push_via_app: true
    leak_scan: true
    default_branch: main
  - id: strfactory
    path: "$DEMO"
    factory: "true"
    default_branch: main
  - id: nodefault
    path: "$DEMO"
    factory: true
  - id: badbranch
    path: "$DEMO"
    factory: true
    default_branch: nosuchbranch
  - id: gone
    path: "$BASE/repos/not-there"
    factory: true
    default_branch: main
current_project: demo
EOF
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
    export SHOGUN_FACTORY_WORKTREE_ROOT="$BASE/root"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

@test "create: worktree とブランチが出来、標準出力は絶対パス 1 行だけ" {
    run --separate-stderr bash "$WT" create demo 7 add-thing
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [ "$output" = "$BASE/root/demo-app/ctr-7" ]
    [ -d "$BASE/root/demo-app/ctr-7" ]
    echo "--- git worktree list"; git -C "$DEMO" worktree list | tee "$BASE/wtlist.txt"
    grep -q "$BASE/root/demo-app/ctr-7 .*\[ctr-7-add-thing\]" "$BASE/wtlist.txt"
    echo "--- git branch"; git -C "$DEMO" branch --list 'ctr-*' | tee "$BASE/br.txt"
    grep -q 'ctr-7-add-thing' "$BASE/br.txt"
    # ブランチは default_branch の先頭から切れておる
    [ "$(git -C "$DEMO" rev-parse ctr-7-add-thing)" = "$(git -C "$DEMO" rev-parse main)" ]
    # 作った worktree の中身は README を持つ
    [ -f "$BASE/root/demo-app/ctr-7/README.md" ]
    # main の側の作業ツリーは無傷
    [ "$(git -C "$DEMO" symbolic-ref --short HEAD)" = "main" ]
    [ -z "$(git -C "$DEMO" status --porcelain)" ]
}

@test "create: 二度目は止まる(同じ名でも別の名でも)・既存は無傷" {
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    run --separate-stderr bash "$WT" create demo 7 add-thing
    echo "status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"already exists"* ]]
    run --separate-stderr bash "$WT" create demo 7 other-name
    echo "status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [ "$(git -C "$DEMO" worktree list | wc -l)" -eq 2 ]
    [ "$(git -C "$DEMO" branch --list 'ctr-*' | wc -l)" -eq 1 ]
}

@test "create: 作業場所が無くてもブランチ ctr-<n>-* が残っておれば止まる" {
    git -C "$DEMO" branch ctr-9-leftover
    run --separate-stderr bash "$WT" create demo 9 new-name
    echo "status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"ctr-9-leftover"* ]]
    [ ! -e "$BASE/root/demo-app/ctr-9" ]
}

@test "create: 登録簿に無い project は理由付きで止まり、何も作らぬ" {
    run --separate-stderr bash "$WT" create unknown 1 x
    echo "status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not in the registry"* ]]
    [ -z "$(ls -A "$BASE/root")" ]
}

@test "create: factory が true でない project(false・文字列 \"true\"・欠落)は止まる" {
    run --separate-stderr bash "$WT" create plain 1 x
    echo "plain: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not a factory project"* ]]
    run --separate-stderr bash "$WT" create strfactory 1 x
    echo "strfactory: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not a factory project"* ]]
    [ -z "$(ls -A "$BASE/root")" ]
}

@test "create: default_branch 欠落・手元に無い・path が無い は止まる" {
    run --separate-stderr bash "$WT" create nodefault 1 x
    echo "nodefault: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"default_branch"* ]]
    run --separate-stderr bash "$WT" create badbranch 1 x
    echo "badbranch: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"does not exist locally"* ]]
    run --separate-stderr bash "$WT" create gone 1 x
    echo "gone: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"does not exist"* ]]
    [ -z "$(ls -A "$BASE/root")" ]
    [ "$(git -C "$DEMO" branch --list 'ctr-*' | wc -l)" -eq 0 ]
}

@test "create: 不正な短い名(空白・/・..・大文字・空・先頭ハイフン・長すぎ)は止まる" {
    long="$(printf 'a%.0s' $(seq 1 41))"
    for bad in "bad name" "a/b" ".." "x..y" "Upper" "" "-lead" "has_underscore" "$long"; do
        run --separate-stderr bash "$WT" create demo 5 "$bad"
        echo "name=[$bad]: status=$status stderr=[$stderr]"
        [ "$status" -eq 1 ]
        [[ "$stderr" == *"invalid short name"* ]]
    done
    [ -z "$(ls -A "$BASE/root")" ]
    [ "$(git -C "$DEMO" branch --list 'ctr-*' | wc -l)" -eq 0 ]
}

@test "create: 不正な issue 番号・project_id は止まる" {
    for bad in abc 0 07 -1 "1/2" "1 2" "" 1234567890; do
        run --separate-stderr bash "$WT" create demo "$bad" x
        echo "issue=[$bad]: status=$status stderr=[$stderr]"
        [ "$status" -eq 1 ]
        [[ "$stderr" == *"invalid issue number"* ]]
    done
    for bad in "../demo" "a/b" ".hidden" "-x" "a..b"; do
        run --separate-stderr bash "$WT" create "$bad" 1 x
        echo "project=[$bad]: status=$status stderr=[$stderr]"
        [ "$status" -eq 1 ]
        [[ "$stderr" == *"invalid project_id"* ]]
    done
    [ -z "$(ls -A "$BASE/root")" ]
}

@test "使い方の誤り(引数の数・不明な副命令)は exit 2" {
    run bash "$WT"
    [ "$status" -eq 2 ]
    run bash "$WT" create demo 1
    [ "$status" -eq 2 ]
    run bash "$WT" remove demo
    [ "$status" -eq 2 ]
    run bash "$WT" frobnicate
    [ "$status" -eq 2 ]
}

@test "remove: 未 commit の変更(追跡中の変更)があれば止まり、何も消えぬ" {
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    printf 'edited\n' >> "$BASE/root/demo-app/ctr-7/README.md"
    run --separate-stderr bash "$WT" remove demo 7
    echo "status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"uncommitted"* ]]
    [ -d "$BASE/root/demo-app/ctr-7" ]
    grep -q edited "$BASE/root/demo-app/ctr-7/README.md"
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-add-thing
    git -C "$DEMO" worktree list | grep -q 'ctr-7'
}

@test "remove: 追跡外のファイルがあっても止まり、何も消えぬ" {
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    printf 'new\n' > "$BASE/root/demo-app/ctr-7/untracked.txt"
    run --separate-stderr bash "$WT" remove demo 7
    echo "status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"untracked.txt"* ]]
    [ -f "$BASE/root/demo-app/ctr-7/untracked.txt" ]
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-add-thing
}

@test "remove: 何も commit しておらぬブランチ(default_branch と同じ先頭)は『入っておる』ゆえ worktree もブランチも消える" {
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    run --separate-stderr bash "$WT" remove demo 7
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [ ! -e "$BASE/root/demo-app/ctr-7" ]
    ! git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-add-thing || false
}

@test "remove: マージ済みなら worktree とブランチが消える" {
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    printf 'work\n' > "$W7/work.txt"
    git -C "$W7" add work.txt
    git -C "$W7" commit -q -m "work"
    # main へマージ(--no-ff で本物のマージコミットにする)
    git -C "$DEMO" merge -q --no-ff -m "merge ctr-7" ctr-7-add-thing
    echo "--- before remove"; git -C "$DEMO" worktree list; git -C "$DEMO" branch --list 'ctr-*'
    run --separate-stderr bash "$WT" remove demo 7
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [[ "$output" == *"merged branch ctr-7-add-thing"* ]]
    echo "--- after remove"; git -C "$DEMO" worktree list | tee "$BASE/after.txt"; git -C "$DEMO" branch --list 'ctr-*'
    [ ! -e "$W7" ]
    [ "$(wc -l < "$BASE/after.txt")" -eq 1 ]
    [ -z "$(git -C "$DEMO" branch --list 'ctr-*')" ]
    # マージの成果は main に残る
    [ -f "$DEMO/work.txt" ]
    # 空になった <repo> の入れ物も片付く
    [ ! -e "$BASE/root/demo-app" ]
}

@test "remove: 未マージならブランチは残り、commit は失われぬ" {
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    printf 'unmerged\n' > "$W7/work.txt"
    git -C "$W7" add work.txt
    git -C "$W7" commit -q -m "unmerged work"
    sha="$(git -C "$W7" rev-parse HEAD)"
    run --separate-stderr bash "$WT" remove demo 7
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [[ "$output" == *"kept: NOT merged"* ]]
    echo "--- after remove"; git -C "$DEMO" worktree list; git -C "$DEMO" branch --list 'ctr-*'
    [ ! -e "$W7" ]
    [ "$(git -C "$DEMO" rev-parse refs/heads/ctr-7-add-thing)" = "$sha" ]
    [ ! -f "$DEMO/work.txt" ]
}

@test "remove: 存在せぬ worktree・登録されておらぬ路・別のブランチに居る worktree は止まる" {
    run --separate-stderr bash "$WT" remove demo 99
    echo "absent: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"does not exist"* ]]

    # 登録されておらぬ普通のディレクトリ(中身を守る)
    mkdir -p "$BASE/root/demo-app/ctr-50"
    printf 'precious\n' > "$BASE/root/demo-app/ctr-50/file.txt"
    run --separate-stderr bash "$WT" remove demo 50
    echo "unregistered: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not a registered worktree"* ]]
    [ -f "$BASE/root/demo-app/ctr-50/file.txt" ]

    # ctr-7 の worktree が別のブランチに移っておる
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    git -C "$BASE/root/demo-app/ctr-7" checkout -q -b other-branch
    run --separate-stderr bash "$WT" remove demo 7
    echo "wrong branch: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not ctr-7-*"* ]]
    [ -d "$BASE/root/demo-app/ctr-7" ]
}

@test "create and remove stop for a push_via_app project and create nothing" {
    run --separate-stderr bash "$WT" create pushonly 1 x
    echo "create: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not a factory project"* ]]
    run --separate-stderr bash "$WT" remove pushonly 1
    echo "remove: status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not a factory project"* ]]
    [ -z "$(ls -A "$BASE/root")" ]
    [ -z "$(git -C "$DEMO" for-each-ref --format='%(refname)' 'refs/heads/ctr-*')" ]
}

@test "remove: 登録簿に無い・factory でない project は止まる" {
    run --separate-stderr bash "$WT" remove unknown 7
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not in the registry"* ]]
    run --separate-stderr bash "$WT" remove plain 7
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not a factory project"* ]]
}

# ── worktree だけの push の設定 ──────────────────────────────────────────────

# origin が SSH の製品 repo と、HTTPS の remote を持つ登録簿を作る(接続はせぬ)
setup_https_project() {
    SSH_URL=git@github-lord:lord/demo-app.git
    HTTPS_URL=https://github.com/lord/demo-app.git
    git -C "$DEMO" remote add origin "$SSH_URL"
    cat > "$BASE/projects.yaml" <<EOF
projects:
  - id: demo
    path: "$DEMO"
    factory: true
    default_branch: main
    remote: "$HTTPS_URL"
EOF
}

# push の止めの hook に呼びの字を渡して verdict を読む(push は走らぬ)。
# 本陣の中の .work/ は hook が本陣の下として拒むゆえ、hook の写しを別の偽の本陣に置く
hook_verdict() {  # <cwd> <command>
    local self="$BASE/self"
    if [ ! -d "$self" ]; then
        mkdir -p "$self/scripts" "$self/lib"
        cp "$REPO/scripts/pretooluse_git_push_block.sh" "$self/scripts/"
        cp "$REPO/lib/quote_masking.py" "$self/lib/"
        ln -s "$REPO/.venv" "$self/.venv"
        git init -q -b main "$self"
        printf 'features:\n  git_push_block_enabled: enforce\n  git_push_factory_allow: on\n  git_push_fail_mode: closed\n' > "$BASE/settings.yaml"
        printf '#!/bin/sh\nexit 0\n' > "$BASE/ntfy.sh"
    fi
    python3 -c 'import json,sys; print(json.dumps({"session_id":"t","tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2" > "$BASE/payload.json"
    run env -u PUSH_APPROVED \
        GIT_PUSH_BLOCK_SETTINGS="$BASE/settings.yaml" \
        GIT_PUSH_BLOCK_REGISTRY="$BASE/projects.yaml" \
        GIT_PUSH_BLOCK_FACTORY_ROOT="$BASE/root" \
        GIT_PUSH_BLOCK_LOG="$BASE/hook.log" \
        GIT_PUSH_BLOCK_NTFY_SCRIPT="$BASE/ntfy.sh" \
        bash "$self/scripts/pretooluse_git_push_block.sh" < "$BASE/payload.json"
    echo "[$2] @ $1 -> status=$status output=[$output]"
}

@test "create: HTTPS の remote があれば worktree だけに push の設定が入り、元の作業場所は変わらぬ" {
    setup_https_project
    cp "$DEMO/.git/config" "$BASE/config.before"
    run --separate-stderr bash "$WT" create demo 7 add-thing
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    [ "$output" = "$W7" ]
    [ "$(git -C "$W7" remote get-url --push --all origin)" = "$HTTPS_URL" ]
    [ "$(git -C "$W7" remote get-url --all origin)" = "$SSH_URL" ]
    [ "$(git -C "$DEMO" remote get-url --push --all origin)" = "$SSH_URL" ]
    [ "$(git -C "$W7" config --worktree --get-all credential.helper)" = "$(printf '\n%s' "$REPO/scripts/factory/git-credential-shogun-factory")" ]
    [ "$(git -C "$W7" config --worktree --get credential.useHttpPath)" = "true" ]
    [ "$(git -C "$W7" config --worktree --get core.askPass)" = "" ]
    # 共通の設定で増えるのは extensions.worktreeConfig の 2 行だけ
    diff "$BASE/config.before" "$DEMO/.git/config" > "$BASE/config.diff" || true
    cat "$BASE/config.diff"
    [ "$(grep -c '^[<>]' "$BASE/config.diff")" -eq 2 ]
    grep -q '^> \[extensions\]' "$BASE/config.diff"
    grep -q '^>[[:space:]]*worktreeConfig = true' "$BASE/config.diff"
    # 元の作業場所の側には helper も push 先も入らぬ
    ! git -C "$DEMO" config --local --get-all credential.helper || false
    ! git -C "$DEMO" config --local --get-all remote.origin.pushurl || false
    [ ! -e "$DEMO/.git/config.worktree" ]
}

@test "create の後の worktree: hook は ctr の枝の push だけ通し、main と元の作業場所は止める" {
    setup_https_project
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    hook_verdict "$W7" "git push origin ctr-7-add-thing"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    hook_verdict "$W7" "git push origin main"
    [[ "$output" == *'"deny"'* ]]
    hook_verdict "$DEMO" "git push origin ctr-7-add-thing"
    [[ "$output" == *'"deny"'* ]]
}

@test "create: 2 本目の worktree にも同じ設定が入る(extensions が既に在る repo)" {
    setup_https_project
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    run --separate-stderr bash "$WT" create demo 8 other-thing
    echo "status=$status stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [ "$(git -C "$BASE/root/demo-app/ctr-8" remote get-url --push --all origin)" = "$HTTPS_URL" ]
}

@test "create: 登録簿に HTTPS の remote が無い・origin が無い時は、設定を入れず理由を出す" {
    run --separate-stderr bash "$WT" create demo 7 add-thing
    echo "no remote: status=$status stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"push settings not applied"* ]]
    ! git -C "$DEMO" config --local --get extensions.worktreeConfig || false
    setup_https_project
    git -C "$DEMO" remote remove origin
    run --separate-stderr bash "$WT" create demo 8 other-thing
    echo "no origin: status=$status stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"no remote 'origin'"* ]]
    ! git -C "$DEMO" config --local --get extensions.worktreeConfig || false
}

@test "create: repo の側に別の pushurl が在っても worktree の push 先は登録簿の HTTPS の 1 つで、repo の側は remove の後も元のまま" {
    setup_https_project
    # 取るのは HTTPS・押すのは別の道、を repo の共通の設定に持つ製品の形
    git -C "$DEMO" remote set-url origin "$HTTPS_URL"
    git -C "$DEMO" config remote.origin.pushurl "$SSH_URL"
    cp "$DEMO/.git/config" "$BASE/config.before"
    run --separate-stderr bash "$WT" create demo 7 add-thing
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    [ "$output" = "$W7" ]
    [ "$(git -C "$W7" remote get-url --push --all origin)" = "$HTTPS_URL" ]
    [ "$(git -C "$DEMO" config --local --get-all remote.origin.pushurl)" = "$SSH_URL" ]
    [ "$(git -C "$DEMO" remote get-url --push --all origin)" = "$SSH_URL" ]
    hook_verdict "$W7" "git push -u origin ctr-7-add-thing"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run bash "$WT" remove demo 7
    [ "$status" -eq 0 ]
    [ ! -e "$W7" ]
    [ "$(git -C "$DEMO" config --local --get-all remote.origin.pushurl)" = "$SSH_URL" ]
    [ "$(git -C "$DEMO" remote get-url --push --all origin)" = "$SSH_URL" ]
    # 共通の設定の差は extensions.worktreeConfig の 2 行だけ
    diff "$BASE/config.before" "$DEMO/.git/config" > "$BASE/config.diff" || true
    cat "$BASE/config.diff"
    [ "$(grep -c '^[<>]' "$BASE/config.diff")" -eq 2 ]
    grep -q '^>[[:space:]]*worktreeConfig = true' "$BASE/config.diff"
}

@test "create: worktree の設定の後に別の push 先が混ざり 2 つになる時は止め、remove で片付く" {
    setup_https_project
    # 呼び手の環境の設定は config.worktree より後に読まれるゆえ、空値の消去の後に足される
    run --separate-stderr env GIT_CONFIG_COUNT=1 \
        GIT_CONFIG_KEY_0=remote.origin.pushurl GIT_CONFIG_VALUE_0="$SSH_URL" \
        bash "$WT" create demo 7 add-thing
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"not exactly the registry remote"* ]]
    W7="$BASE/root/demo-app/ctr-7"
    # 止まった訳が「2 つになった」ことであるのを確かめる
    urls="$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.pushurl GIT_CONFIG_VALUE_0="$SSH_URL" \
        git -C "$W7" remote get-url --push --all origin)"
    [ "$urls" = "$(printf '%s\n%s' "$HTTPS_URL" "$SSH_URL")" ]
    run bash "$WT" remove demo 7
    [ "$status" -eq 0 ]
    [ ! -e "$W7" ]
}

# ── retire: 同じ issue の未マージの古い ctr の枝を、消さずに archive- の名へ退かす ──────────────
# 未マージの ctr-7-old を作る(worktree は外し、枝だけ残す)補助
make_unmerged_branch() {
    local issue="$1" name="$2" w
    run bash "$WT" create demo "$issue" "$name"
    [ "$status" -eq 0 ]
    w="$BASE/root/demo-app/ctr-$issue"
    printf 'unmerged\n' > "$w/work-$issue.txt"
    git -C "$w" add "work-$issue.txt"
    git -C "$w" commit -q -m "unmerged work"
    run bash "$WT" remove demo "$issue"
    [ "$status" -eq 0 ]
    git -C "$DEMO" rev-parse --verify -q "refs/heads/ctr-$issue-$name" >/dev/null
}

@test "retire: 未マージの古い ctr の枝は archive- の名へ改名され、消えず・commit も残り、ctr- では始まらぬ" {
    make_unmerged_branch 7 old-thing
    sha="$(git -C "$DEMO" rev-parse refs/heads/ctr-7-old-thing)"
    run --separate-stderr bash "$WT" retire demo 7
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [ "$(wc -l <<<"$output")" -eq 1 ]
    [[ "$output" == *"ctr-7-old-thing -> archive-ctr-7-old-thing"* ]]
    ! git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-old-thing || false
    [ "$(git -C "$DEMO" rev-parse refs/heads/archive-ctr-7-old-thing)" = "$sha" ]
    [ -z "$(git -C "$DEMO" branch --list 'ctr-*')" ]
    # 殿の作業木は main のまま・未 commit の物も無い
    [ "$(git -C "$DEMO" symbolic-ref --short HEAD)" = "main" ]
    [ -z "$(git -C "$DEMO" status --porcelain)" ]
}

@test "retire の後は、同じ issue で create が通る(穴が塞がる)" {
    make_unmerged_branch 7 old-thing
    run bash "$WT" create demo 7 new-thing
    [ "$status" -eq 1 ]
    run bash "$WT" retire demo 7
    [ "$status" -eq 0 ]
    run bash "$WT" create demo 7 new-thing
    echo "status=$status output=[$output]"
    [ "$status" -eq 0 ]
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-new-thing
    git -C "$DEMO" rev-parse --verify -q refs/heads/archive-ctr-7-old-thing
}

@test "retire: 改名の先は ctr- で始まらず、push の許しの形(ctr-<N>-<名>)に当たらぬ" {
    make_unmerged_branch 12 old-thing
    run bash "$WT" retire demo 12
    [ "$status" -eq 0 ]
    new="$(git -C "$DEMO" branch --list 'archive-*' --format='%(refname:short)')"
    [ "$new" = "archive-ctr-12-old-thing" ]
    # hook の FACTORY_PUSH_RE の枝の部分と同じ形(ctr-[0-9]+-[a-z0-9][a-z0-9-]*)に、先頭から当たらぬ
    ! [[ "$new" =~ ^ctr-[0-9]+-[a-z0-9][a-z0-9-]*$ ]] || false
    case "$new" in ctr-*) false ;; esac
}

@test "retire: 枝が worktree で checkout 中なら、何も改名せず止まる" {
    run bash "$WT" create demo 7 live-thing
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    printf 'unmerged\n' > "$W7/work.txt"
    git -C "$W7" add work.txt
    git -C "$W7" commit -q -m "unmerged work"
    run --separate-stderr bash "$WT" retire demo 7
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"checked out in a worktree"* ]]
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-live-thing
    ! git -C "$DEMO" rev-parse --verify -q refs/heads/archive-ctr-7-live-thing || false
    [ "$(git -C "$W7" symbolic-ref --short HEAD)" = "ctr-7-live-thing" ]
}

@test "retire: 殿の作業木(元の checkout)の HEAD がその枝なら、止まって何も動かぬ" {
    make_unmerged_branch 7 old-thing
    git -C "$DEMO" checkout -q ctr-7-old-thing
    printf 'dirty\n' >> "$DEMO/work-7.txt"
    run --separate-stderr bash "$WT" retire demo 7
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"checked out in a worktree"* ]]
    [ "$(git -C "$DEMO" symbolic-ref --short HEAD)" = "ctr-7-old-thing" ]
    ! git -C "$DEMO" rev-parse --verify -q refs/heads/archive-ctr-7-old-thing || false
    # 未 commit の変更も残る
    [ "$(git -C "$DEMO" status --porcelain)" = " M work-7.txt" ]
}

@test "retire: 改名の先の名が既にあれば、上書きせず止まる" {
    make_unmerged_branch 7 old-thing
    git -C "$DEMO" branch archive-ctr-7-old-thing main
    mainsha="$(git -C "$DEMO" rev-parse main)"
    run --separate-stderr bash "$WT" retire demo 7
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"already exists"* ]]
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-old-thing
    [ "$(git -C "$DEMO" rev-parse refs/heads/archive-ctr-7-old-thing)" = "$mainsha" ]
}

@test "retire: マージ済みの枝は退かさず止まる(remove の道)" {
    run bash "$WT" create demo 7 done-thing
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    printf 'work\n' > "$W7/work.txt"
    git -C "$W7" add work.txt
    git -C "$W7" commit -q -m "work"
    git -C "$DEMO" merge -q --no-ff -m "merge ctr-7" ctr-7-done-thing
    run bash "$WT" remove demo 7
    [ "$status" -eq 0 ] || true
    # remove がブランチを消す前の形を作り直す: 枝を足して、入っておる状態で試す
    git -C "$DEMO" branch ctr-7-merged-copy main
    run --separate-stderr bash "$WT" retire demo 7
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"already merged"* ]]
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-merged-copy
    ! git -C "$DEMO" rev-parse --verify -q refs/heads/archive-ctr-7-merged-copy || false
}

@test "retire: 1 本が止める訳を持てば、ほかの枝も 1 本も改名されぬ" {
    make_unmerged_branch 7 old-thing
    git -C "$DEMO" branch ctr-7-merged-copy main
    run bash "$WT" retire demo 7
    [ "$status" -eq 1 ]
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-old-thing
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-merged-copy
    [ -z "$(git -C "$DEMO" branch --list 'archive-*')" ]
}

@test "retire: 枝が無い・別の issue の枝だけ・不正な引数は止まる/使い方の誤り" {
    make_unmerged_branch 8 other-thing
    run --separate-stderr bash "$WT" retire demo 7
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"no branch ctr-7-*"* ]]
    # 別の issue の枝は動かぬ
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-8-other-thing
    # ctr-70-* は issue 7 に当たらぬ
    make_unmerged_branch 70 seventy
    run bash "$WT" retire demo 7
    [ "$status" -eq 1 ]
    git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-70-seventy
    run bash "$WT" retire demo 0
    [ "$status" -eq 1 ]
    run bash "$WT" retire demo abc
    [ "$status" -eq 1 ]
    run bash "$WT" retire demo
    [ "$status" -eq 2 ]
    run bash "$WT" retire demo 7 extra
    [ "$status" -eq 2 ]
    run bash "$WT" retire nosuch 7
    [ "$status" -eq 1 ]
    run bash "$WT" retire plain 7
    [ "$status" -eq 1 ]
}

@test "retire: 網に出ず・枝を消さぬ(実行の行に fetch/push/ls-remote/branch -d/-D が無い)" {
    body="$(sed -n '/^do_retire()/,/^}/p' "$WT" | grep -v '^[[:space:]]*#' | grep -v 'die "\|echo "')"
    [ -n "$body" ]
    ! grep -qE 'fetch|push|ls-remote|clone|pull|branch -[dD]|branch --delete|update-ref -d|worktree remove|rm ' <<<"$body" || false
    grep -q 'branch -m' <<<"$body"
}

@test "既定の値は本番(差し替えの環境変数が無ければ本番の根と陣の登録簿)" {
    grep -q 'SHOGUN_FACTORY_REGISTRY:-\$SHOGUN_ROOT/config/projects.yaml' "$WT"
    grep -q 'SHOGUN_FACTORY_WORKTREE_ROOT:-/home/nishikawa/worktrees' "$WT"
}

@test "危険な呼びを含まぬ(rm -rf・branch -D・--force・fetch/ls-remote/clone)" {
    # コメントと文言(die/echo の文面)を除いた実行の行だけを見る
    code="$(grep -v '^[[:space:]]*#' "$WT" | grep -v 'die "\|echo "')"
    ! grep -qE 'rm -rf|rm -r ' <<<"$code" || false
    # -D は決め(worktree の外しの例外: --merged-pr-head が HEAD と枝の先頭に一致した時だけ)の 1 行のみ。それ以外の -D は無い
    [ "$(grep -c -E -- 'branch -D' <<<"$code")" -eq 1 ]
    [ "$(grep -B1 -E -- 'branch -D "\$branch"' <<<"$code" | grep -c 'confirmed" -eq 1')" -eq 1 ]
    ! grep -qE 'remove[^|]*--force|--force' <<<"$code" || false
    ! grep -qE 'git[^"]*(fetch|ls-remote|clone|push|pull)' <<<"$code" || false
}

@test "構文チェック: bash -n" {
    run bash -n "$WT"
    [ "$status" -eq 0 ]
}

# ── cmd_481: remove --merged-pr-head <sha>(PR が MERGED で headRefOid が一致する時だけ -D) ─────────────

# 未マージ(祖先でない)の commit を 1 つ持つ worktree を作り、その HEAD を SHA7 に置く
make_unmerged_wt() {
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    printf 'squashed\n' > "$W7/work.txt"
    git -C "$W7" add work.txt
    git -C "$W7" commit -q -m "work that main took by squash"
    SHA7="$(git -C "$W7" rev-parse HEAD)"
}

@test "remove --merged-pr-head: HEAD と枝の先頭が申告の sha と一致すれば、祖先でなくても worktree と枝が消える(-D はここだけ)" {
    make_unmerged_wt
    run --separate-stderr bash "$WT" remove demo 7 --merged-pr-head "$SHA7"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PR merged; head $SHA7 confirmed"* ]]
    [ ! -e "$W7" ]
    [ -z "$(git -C "$DEMO" branch --list 'ctr-*')" ]
    [ "$(git -C "$DEMO" worktree list | wc -l)" -eq 1 ]
    # 製品の本体の作業木は無傷
    [ -z "$(git -C "$DEMO" status --porcelain)" ]
    [ ! -f "$DEMO/work.txt" ]
}

@test "remove --merged-pr-head: sha が一致せねば -D は使わず、枝と commit は残る(口が無い時と同じ)" {
    make_unmerged_wt
    other="$(git -C "$DEMO" rev-parse main)"
    run --separate-stderr bash "$WT" remove demo 7 --merged-pr-head "$other"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"will not be force-deleted"* ]]
    [[ "$output" == *"kept: NOT merged"* ]]
    [ ! -e "$W7" ]
    [ "$(git -C "$DEMO" rev-parse refs/heads/ctr-7-add-thing)" = "$SHA7" ]
}

@test "remove --merged-pr-head: 未 commit の変更があれば口があっても止まり、何も消えぬ" {
    make_unmerged_wt
    printf 'dirty\n' > "$W7/loose.txt"
    run --separate-stderr bash "$WT" remove demo 7 --merged-pr-head "$SHA7"
    echo "status=$status stderr=[$stderr]"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"uncommitted or untracked"* ]]
    [ -d "$W7" ]
    [ -f "$W7/loose.txt" ]
    [ "$(git -C "$DEMO" rev-parse refs/heads/ctr-7-add-thing)" = "$SHA7" ]
}

@test "remove --merged-pr-head: sha の形が不正なら何もせず終了 2(40 字の小文字 16 進だけ)" {
    make_unmerged_wt
    for bad in "" "abc" "${SHA7^^}" "${SHA7:0:39}" "${SHA7}0" "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"; do
        run --separate-stderr bash "$WT" remove demo 7 --merged-pr-head "$bad"
        echo "bad=[$bad] status=$status"
        [ "$status" -eq 2 ]
    done
    run bash "$WT" remove demo 7 --merged-pr-head
    [ "$status" -eq 2 ]
    run bash "$WT" remove demo 7 --unknown-option "$SHA7"
    [ "$status" -eq 2 ]
    [ -d "$W7" ]
    [ "$(git -C "$DEMO" rev-parse refs/heads/ctr-7-add-thing)" = "$SHA7" ]
}

@test "remove --merged-pr-head: 祖先(通常のマージ)なら今までどおり -d で消える" {
    run bash "$WT" create demo 7 add-thing
    [ "$status" -eq 0 ]
    W7="$BASE/root/demo-app/ctr-7"
    SHA7="$(git -C "$W7" rev-parse HEAD)"
    run --separate-stderr bash "$WT" remove demo 7 --merged-pr-head "$SHA7"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [[ "$output" == *"and merged branch ctr-7-add-thing"* ]]
    [ -z "$(git -C "$DEMO" branch --list 'ctr-*')" ]
}

@test "remove: 口が無い呼びは未マージの枝を -D で消さぬ(口の追加後も今までの守りのまま)" {
    make_unmerged_wt
    run --separate-stderr bash "$WT" remove demo 7
    [ "$status" -eq 0 ]
    [[ "$output" == *"kept: NOT merged"* ]]
    [ "$(git -C "$DEMO" rev-parse refs/heads/ctr-7-add-thing)" = "$SHA7" ]
}

@test "worktree.sh の字: worktree remove に --force・-f を付けず、rm -rf を使わず、git branch -D は口の 1 か所だけ" {
    # コメントの行を除いた、実行される行だけを見る
    code="$(grep -v '^[[:space:]]*#' "$WT")"
    ! grep -E -- 'worktree remove .*(--force|[[:space:]]-f[[:space:]])' <<<"$code" | grep -v -- 'die "' || false
    ! grep -E -- 'rm -rf|rm -fr' <<<"$code" || false
    ! grep -E -- 'git .*(-f|--force)( |$)' <<<"$code" | grep -v -- 'die "' || false
    [ "$(grep -c -E -- 'branch -D' <<<"$code")" -eq 2 ]    # 実行の 1 行と、その失敗の知らせの字 1 行
    [ "$(grep -c -E -- 'branch -D "\$branch"' <<<"$code")" -eq 1 ]
}
