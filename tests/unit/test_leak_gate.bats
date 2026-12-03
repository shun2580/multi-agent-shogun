#!/usr/bin/env bats
# cmd_339 件N: scripts/githooks/common/leak_gate.py(公開される製品への push の前の内部語の関門)の試験。
# - 語・名・値はすべてダミー。実の語の一覧・実置場(~/.config/multi-agent-shogun)・実の ~/.config/git/hooks・実の git config --global には触れない。
# - push 先は使い捨ての bare repo(file://)だけ。GitHub には繋がぬ。
# - 変異試験用に、COMMON_DIR で共通 hook のディレクトリを差し替えられる(関門の呼びを外した写しで、阻止の試験が落ちることを確かめる)。
# - 利用者名・ホスト名は、この機械の実の値を実行時に取る(試験の中でだけ使い、出力に出ぬことを確かめる)。

DUMMY_WORD="zzleakword-alpha"
DUMMY_ID_WORD="zzproj-4242"            # re:\bzzproj-[0-9]+\b に当たる
DUMMY_TOPIC="dummy-topic-value-0123456789"

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    COMMON_DIR="${COMMON_DIR:-$PROJECT_ROOT/scripts/githooks/common}"
    T="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"
    USER_NAME="$(id -un)"
    HOST_NAME="$(hostname)"
    [ "${#USER_NAME}" -ge 3 ]          # 前提: 名が3字未満だと関門は見ぬ
    [ "${#HOST_NAME}" -ge 3 ]

    export SHOGUN_SECRETS_FILE="$T/secrets.env"
    printf 'NTFY_TOPIC=%s\n' "$DUMMY_TOPIC" > "$SHOGUN_SECRETS_FILE"
    export SHOGUN_LEAK_WORDS_FILE="$T/words.txt"
    printf '# dummy words\n%s\nre:\\bzzproj-[0-9]+\\b\n' "$DUMMY_WORD" > "$SHOGUN_LEAK_WORDS_FILE"

    PRODUCT="$T/product"          # 登録簿で factory:true の製品
    OTHER="$T/other"              # 登録簿に無い(本陣・advisory-runbook の形)
    mkdir -p "$PRODUCT" "$OTHER"
    export SHOGUN_PROJECTS_FILE="$T/projects.yaml"
    cat > "$SHOGUN_PROJECTS_FILE" <<EOF
projects:
  - id: product
    path: "$PRODUCT"
    factory: true
  - id: other
    path: "$OTHER"
    status: active
current_project: product
EOF
    export GIT_CONFIG_GLOBAL="$T/gitconfig"
    export GIT_CONFIG_SYSTEM=/dev/null
    git config --file "$GIT_CONFIG_GLOBAL" user.email "test@example.com"
    git config --file "$GIT_CONFIG_GLOBAL" user.name "Test User"
    for r in PRODUCT OTHER; do
        d="${!r}"
        git init -q -b main "$d"
        git init -q --bare "$d.remote.git"
        git -C "$d" remote add origin "$d.remote.git"
        git -C "$d" config core.hooksPath "$COMMON_DIR/.."
        echo base > "$d/base.txt"
        git -C "$d" add base.txt
        git -C "$d" commit -q -m base
        git -C "$d" -c core.hooksPath=/dev/null push -q origin main
    done
}

commit_in() { # $1=repo $2=file $3=content $4=message
    mkdir -p "$(dirname "$1/$2")"
    printf '%s\n' "$3" > "$1/$2"
    git -C "$1" add -- "$2"
    git -C "$1" commit -q -m "${4:-add $2}"
}

nohook_push() { # $1=repo, 残りは push の引数
    local d="$1"; shift
    git -C "$d" -c core.hooksPath=/dev/null push -q "$@"
}

assert_no_leak_in_output() { # 出力にダミーの語・利用者名・ホスト名・トークンが1文字列も無い
    for s in "$DUMMY_WORD" "$DUMMY_ID_WORD" "$USER_NAME" "$HOST_NAME" "$DUMMY_TOKEN" "$DUMMY_TOPIC"; do
        [ -n "$s" ] || continue
        if grep -q -i -F -- "$s" <<< "$output"; then echo "leaked into output: kind-of-string len=${#s}"; return 1; fi
    done
}

DUMMY_TOKEN="ghp_$(printf 'abcdefghij%.0s' 1 2 3)"   # 試験用の形だけのトークン(30字)

@test "1) 対象の製品: 何も含まぬ commit は通る" {
    commit_in "$PRODUCT" a.txt "hello world" "add a"
    run git -C "$PRODUCT" push origin main
    [ "$status" -eq 0 ]
    [ "$(git -C "$PRODUCT.remote.git" rev-parse main)" = "$(git -C "$PRODUCT" rev-parse HEAD)" ]
}

@test "2) 対象の製品: 追加行の内部語は止まり、commit id・場所・種類だけを出し語は出さぬ" {
    commit_in "$PRODUCT" doc.txt "see $DUMMY_WORD here" "add doc"
    sha="$(git -C "$PRODUCT" rev-parse HEAD)"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"${sha:0:12}"* ]]
    [[ "$output" == *"doc.txt:1"* ]]
    [[ "$output" == *"internal-word"* ]]
    assert_no_leak_in_output
    [ "$(git -C "$PRODUCT.remote.git" rev-parse main)" != "$sha" ]
}

@test "2b) 正規表現の語(re:)も止まる" {
    commit_in "$PRODUCT" doc.txt "ticket $DUMMY_ID_WORD done" "add doc"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"internal-word"* ]]
    assert_no_leak_in_output
}

@test "3) commit message の内部語は止まる" {
    commit_in "$PRODUCT" b.txt "clean" "fix: handle $DUMMY_WORD case"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"commit message"* ]]
    assert_no_leak_in_output
}

@test "4) file path の内部語は止まり、path は一致の所を *** に伏せて出す" {
    commit_in "$PRODUCT" "docs/$DUMMY_WORD-notes.md" "clean" "add notes"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"file path"* ]]
    [[ "$output" == *"docs/***-notes.md"* ]]
    assert_no_leak_in_output
}

@test "5) 利用者名は止まる(user-or-host)・名は出さぬ" {
    commit_in "$PRODUCT" c.txt "path /home/$USER_NAME/x" "add c"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"user-or-host"* ]]
    assert_no_leak_in_output
}

@test "6) ホスト名は止まる(user-or-host)・名は出さぬ" {
    commit_in "$PRODUCT" d.txt "running on $HOST_NAME today" "add d"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"user-or-host"* ]]
    assert_no_leak_in_output
}

@test "7) トークンの形は止まる(secret-shape)・形の名だけ出し値は出さぬ" {
    commit_in "$PRODUCT" e.txt "token=$DUMMY_TOKEN" "add e"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"secret-shape"* ]]
    [[ "$output" == *"github-token"* ]]
    assert_no_leak_in_output
}

@test "8) 消した行(removed)だけに語がある commit は通る(追加行だけを見る)" {
    commit_in "$PRODUCT" f.txt "old $DUMMY_WORD line" "add f"
    nohook_push "$PRODUCT" origin main          # 公開済みの履歴として手前に置く
    commit_in "$PRODUCT" f.txt "new clean line" "update f"
    run git -C "$PRODUCT" push origin main
    [ "$status" -eq 0 ]
}

@test "9) 公開済みの履歴にある語は責めず、そこから先のクリーンな commit は通る" {
    commit_in "$PRODUCT" g.txt "old $DUMMY_WORD line" "add g"
    nohook_push "$PRODUCT" origin main
    commit_in "$PRODUCT" h.txt "clean" "add h"
    run git -C "$PRODUCT" push origin main
    [ "$status" -eq 0 ]
}

@test "10) 語を含む名のブランチは、中身がクリーンでも止まる(ref 名は公開される)" {
    git -C "$PRODUCT" checkout -q -b "feature/$DUMMY_WORD"
    commit_in "$PRODUCT" i.txt "clean" "add i"
    run git -C "$PRODUCT" push origin "feature/$DUMMY_WORD"
    [ "$status" -ne 0 ]
    [[ "$output" == *"ref name"* ]]
    assert_no_leak_in_output
}

@test "11) 複数 commit のうち途中の1本だけが語入りでも止まり、その commit だけを示す" {
    commit_in "$PRODUCT" j1.txt "clean one" "c1"
    sha1="$(git -C "$PRODUCT" rev-parse HEAD)"
    commit_in "$PRODUCT" j2.txt "bad $DUMMY_WORD" "c2"
    sha2="$(git -C "$PRODUCT" rev-parse HEAD)"
    commit_in "$PRODUCT" j3.txt "clean three" "c3"
    sha3="$(git -C "$PRODUCT" rev-parse HEAD)"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"${sha2:0:12}"* ]]
    [[ "$output" != *"${sha1:0:12}"* ]]
    [[ "$output" != *"${sha3:0:12}"* ]]
}

@test "12) 登録簿に無い repo(本陣・advisory-runbook の形)は、同じ語・名・形があっても通る" {
    commit_in "$OTHER" k.txt "internal $DUMMY_WORD /home/$USER_NAME/x on $HOST_NAME token=$DUMMY_TOKEN" "note: $DUMMY_ID_WORD"
    run git -C "$OTHER" push origin main
    [ "$status" -eq 0 ]
}

@test "13) 登録簿に factory が 1 つも無ければ、どの repo も通る(欄が未適用の今の姿)" {
    cat > "$SHOGUN_PROJECTS_FILE" <<EOF
projects:
  - id: product
    path: "$PRODUCT"
    status: active
EOF
    commit_in "$PRODUCT" l.txt "internal $DUMMY_WORD" "add l"
    run git -C "$PRODUCT" push origin main
    [ "$status" -eq 0 ]
}

@test "14) leak_scan: true の登録でも対象になる(factory でない公開の repo を足す口)" {
    cat > "$SHOGUN_PROJECTS_FILE" <<EOF
projects:
  - id: other
    path: "$OTHER"
    leak_scan: true
EOF
    commit_in "$OTHER" m.txt "internal $DUMMY_WORD" "add m"
    run git -C "$OTHER" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"internal-word"* ]]
}

@test "15) fail-closed: 対象の製品で語の一覧が無い・空・壊れていれば止まる" {
    commit_in "$PRODUCT" n.txt "clean" "add n"
    export SHOGUN_LEAK_WORDS_FILE="$T/no-such-words.txt"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"内部語の関門が判断できない"* ]]
    : > "$T/empty.txt"
    export SHOGUN_LEAK_WORDS_FILE="$T/empty.txt"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    printf 're:(\n' > "$T/bad.txt"
    export SHOGUN_LEAK_WORDS_FILE="$T/bad.txt"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    printf 're:x*\n' > "$T/matches_empty.txt"
    export SHOGUN_LEAK_WORDS_FILE="$T/matches_empty.txt"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
}

@test "16) 対象外の repo は、語の一覧が無くても通る(一覧が要るのは対象の製品だけ)" {
    export SHOGUN_LEAK_WORDS_FILE="$T/no-such-words.txt"
    commit_in "$OTHER" o.txt "clean" "add o"
    run git -C "$OTHER" push origin main
    [ "$status" -eq 0 ]
}

@test "17) fail-closed: 登録簿の指す先が無い・読めなければ、どの repo の push も止まる" {
    export SHOGUN_PROJECTS_FILE="$T/no-such-projects.yaml"
    commit_in "$OTHER" p.txt "clean" "add p"
    run git -C "$OTHER" push origin main
    [ "$status" -ne 0 ]
    export SHOGUN_PROJECTS_FILE="$T/broken.yaml"
    printf 'projects: [\n' > "$SHOGUN_PROJECTS_FILE"
    run git -C "$OTHER" push origin main
    [ "$status" -ne 0 ]
    printf 'projects: not-a-list\n' > "$SHOGUN_PROJECTS_FILE"
    run git -C "$OTHER" push origin main
    [ "$status" -ne 0 ]
}

@test "18) 秘匿値の既存の検査は今までどおり効く(対象の製品でも対象外でも)" {
    commit_in "$PRODUCT" q.txt "topic $DUMMY_TOPIC" "add q"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"NTFY_TOPIC"* ]]
    commit_in "$OTHER" q.txt "topic $DUMMY_TOPIC" "add q"
    run git -C "$OTHER" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"NTFY_TOPIC"* ]]
}

@test "19) 製品の worktree からの push にも効く(git の共通の置き場で対象を決める)" {
    git -C "$PRODUCT" worktree add -q -b wt-branch "$T/wt" main
    git -C "$T/wt" config user.email "test@example.com"
    commit_in "$T/wt" r.txt "internal $DUMMY_WORD" "add r"
    run git -C "$T/wt" push origin wt-branch
    [ "$status" -ne 0 ]
    [[ "$output" == *"internal-word"* ]]
    git -C "$T/wt" reset -q --hard HEAD~1
    commit_in "$T/wt" r2.txt "clean" "add r2"
    run git -C "$T/wt" push origin wt-branch
    [ "$status" -eq 0 ]
}

@test "20) ref の削除 push は通る" {
    git -C "$PRODUCT" branch "gone-$DUMMY_WORD"
    nohook_push "$PRODUCT" origin "gone-$DUMMY_WORD"
    run git -C "$PRODUCT" push origin --delete "gone-$DUMMY_WORD"
    [ "$status" -eq 0 ]
}

@test "21) 写し(install.sh)の単体: 本陣の根を指す leak_gate.root で登録簿を見つけ、製品だけ止める" {
    GHOOKS="$T/ghooks"
    bash "$COMMON_DIR/install.sh" "$GHOOKS" >/dev/null
    [ -f "$GHOOKS/leak_gate.py" ] && [ -f "$GHOOKS/leak_gate.root" ]
    [ "$(cat "$GHOOKS/leak_gate.root")" = "$(cd "$COMMON_DIR/../../.." && pwd -P)" ]
    # 殿の global の core.hooksPath を使い捨ての gitconfig で再現し、根は使い捨ての偽の根に差し替える
    mkdir -p "$T/fakeroot/config"
    cp "$SHOGUN_PROJECTS_FILE" "$T/fakeroot/config/projects.yaml"
    printf '%s\n' "$T/fakeroot" > "$GHOOKS/leak_gate.root"
    unset SHOGUN_PROJECTS_FILE
    git config --file "$GIT_CONFIG_GLOBAL" core.hooksPath "$GHOOKS"
    for d in "$PRODUCT" "$OTHER"; do git -C "$d" config --unset core.hooksPath; done
    commit_in "$PRODUCT" s.txt "internal $DUMMY_WORD" "add s"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"internal-word"* ]]
    commit_in "$OTHER" s.txt "internal $DUMMY_WORD" "add s"
    run git -C "$OTHER" push origin main
    [ "$status" -eq 0 ]
    # 根の登録簿が消えたら fail-closed
    rm "$T/fakeroot/config/projects.yaml"
    commit_in "$OTHER" s2.txt "clean" "add s2"
    run git -C "$OTHER" push origin main
    [ "$status" -ne 0 ]
}

@test "22) 本陣の clean checkout の形(隣に登録簿が無い)は、どの repo も通る" {
    mkdir -p "$T/fakebase/scripts/githooks"
    cp -r "$COMMON_DIR" "$T/fakebase/scripts/githooks/common"
    cp "$COMMON_DIR/../pre-push" "$T/fakebase/scripts/githooks/pre-push"
    unset SHOGUN_PROJECTS_FILE
    git -C "$PRODUCT" config core.hooksPath "$T/fakebase/scripts/githooks"
    commit_in "$PRODUCT" t.txt "internal $DUMMY_WORD" "add t"
    run git -C "$PRODUCT" push origin main
    [ "$status" -eq 0 ]
}

@test "23) 隣に leak_gate.py が無い写しは止まる(関門を黙って外せぬ)" {
    mkdir -p "$T/nogate"
    cp "$COMMON_DIR/pre-push" "$T/nogate/pre-push"
    git -C "$OTHER" config core.hooksPath "$T/nogate"
    commit_in "$OTHER" u.txt "clean" "add u"
    run git -C "$OTHER" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"leak_gate.py"* ]]
}

@test "24) scan(診断)は件数だけを出し、語・名は出さぬ" {
    commit_in "$PRODUCT" v.txt "internal $DUMMY_WORD and $DUMMY_ID_WORD" "note $DUMMY_WORD"
    run python3 -I "$COMMON_DIR/leak_gate.py" scan --repo "$PRODUCT" --range "HEAD~1..HEAD" --words-file "$SHOGUN_LEAK_WORDS_FILE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"commits=1"* ]]
    [[ "$output" == *"internal-word"* ]]
    assert_no_leak_in_output
}

@test "26) pre-push の通しの 1 行は、関門が通した push でだけ出る(止めた push では出ぬ)" {
    commit_in "$PRODUCT" w.txt "clean" "add w"
    sha="$(git -C "$PRODUCT" rev-parse HEAD)"
    run git -C "$PRODUCT" push origin main
    [ "$status" -eq 0 ]
    [ "$(grep '^pre-push: passed ' <<< "$output")" = "pre-push: passed origin $PRODUCT.remote.git refs/heads/main ${sha:0:12}" ]
    commit_in "$PRODUCT" x.txt "internal $DUMMY_WORD" "add x"
    run git -C "$PRODUCT" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"internal-word"* ]]
    ! grep -q '^pre-push: passed ' <<< "$output"
}

@test "25) leak_gate.py は python の構文が通り、語の一覧・利用者名・値をファイルに持たぬ" {
    python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$COMMON_DIR/leak_gate.py"
    ! grep -q -i -F -- "$USER_NAME" "$COMMON_DIR/leak_gate.py"
    ! grep -q -i -F -- "$HOST_NAME" "$COMMON_DIR/leak_gate.py"
}
