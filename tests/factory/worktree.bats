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
    ! git -C "$DEMO" rev-parse --verify -q refs/heads/ctr-7-add-thing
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

@test "既定の値は本番(差し替えの環境変数が無ければ本番の根と陣の登録簿)" {
    grep -q 'SHOGUN_FACTORY_REGISTRY:-\$SHOGUN_ROOT/config/projects.yaml' "$WT"
    grep -q 'SHOGUN_FACTORY_WORKTREE_ROOT:-/home/nishikawa/worktrees' "$WT"
}

@test "危険な呼びを含まぬ(rm -rf・branch -D・--force・fetch/ls-remote/clone)" {
    # コメントと文言(die/echo の文面)を除いた実行の行だけを見る
    code="$(grep -v '^[[:space:]]*#' "$WT" | grep -v 'die "\|echo "')"
    ! grep -qE 'rm -rf|rm -r ' <<<"$code"
    ! grep -qE 'branch -D' <<<"$code"
    ! grep -qE 'remove[^|]*--force|--force' <<<"$code"
    ! grep -qE 'git[^"]*(fetch|ls-remote|clone|push|pull)' <<<"$code"
}

@test "構文チェック: bash -n" {
    run bash -n "$WT"
    [ "$status" -eq 0 ]
}
