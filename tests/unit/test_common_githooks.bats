#!/usr/bin/env bats
# cmd_280: scripts/githooks/common/ (全リポジトリ共通の hook)のテスト。
# - 値はすべてダミー。実置場(~/.config/multi-agent-shogun)・~/.config/git/hooks・実の git config --global には一切触れない。
# - 共通 hook は使い捨ての場所($BATS_TEST_TMPDIR/ghooks)へ install.sh で写し、GIT_CONFIG_GLOBAL を使い捨ての
#   gitconfig に向けて「殿の global core.hooksPath」を再現する。push 先は使い捨ての bare repo だけ。
# - 変異試験(外すと落ちる確認)用に、COMMON_DIR で共通 hook のディレクトリを差し替えられる。

DUMMY_TOPIC="dummy-topic-value-0123456789"
DUMMY_TOKEN="dummy-token-abcdefghij"

# githooks(5)(git 2.53.0)の hook 名。push-to-checkout は写さない(install.sh 頭書き)ので別枠。
ALL_HOOKS="applypatch-msg pre-applypatch post-applypatch pre-commit pre-merge-commit prepare-commit-msg commit-msg post-commit pre-rebase post-checkout post-merge pre-push pre-receive update proc-receive post-receive post-update reference-transaction pre-auto-gc post-rewrite sendemail-validate fsmonitor-watchman p4-changelist p4-prepare-changelist p4-post-changelist p4-pre-submit post-index-change"

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    COMMON_DIR="${COMMON_DIR:-$PROJECT_ROOT/scripts/githooks/common}"
    T="$BATS_TEST_TMPDIR"
    GHOOKS="$T/ghooks"
    export SHOGUN_SECRETS_FILE="$T/secrets.env"
    cat > "$SHOGUN_SECRETS_FILE" <<EOF
# dummy secrets for common hook test

NTFY_TOPIC=$DUMMY_TOPIC
EMPTY_ONE=
API_TOKEN="$DUMMY_TOKEN"

EOF
    bash "$COMMON_DIR/install.sh" "$GHOOKS" >/dev/null
    # 「殿の global の core.hooksPath」を使い捨ての gitconfig で再現する(実の ~/.gitconfig は読まない・書かない)
    export GIT_CONFIG_GLOBAL="$T/gitconfig"
    export GIT_CONFIG_SYSTEM=/dev/null
    git config --file "$GIT_CONFIG_GLOBAL" core.hooksPath "$GHOOKS"
    git config --file "$GIT_CONFIG_GLOBAL" user.email "test@example.com"
    git config --file "$GIT_CONFIG_GLOBAL" user.name "Test User"
    REMOTE="$T/remote.git"
    WORK="$T/work"
    git init -q --bare "$REMOTE"
    git init -q -b main "$WORK"
    git -C "$WORK" remote add origin "$REMOTE"
    echo "base" > "$WORK/base.txt"
    git -C "$WORK" add base.txt
    git -C "$WORK" commit -q -m "base"
    git -C "$WORK" push -q origin main
    # 各試験は本陣の外(使い捨ての $T)で走らせる。-C の付かぬ git を書き損じても本陣の remote には届かぬ(試験22で縛る)。
    cd "$T"
}

commit_file() { # $1=file $2=content $3=message
    printf '%s\n' "$2" > "$WORK/$1"
    git -C "$WORK" add -- "$1"
    git -C "$WORK" commit -q -m "${3:-add $1}"
}

# そのリポジトリ自身の hook(.git/hooks/<名>)を置く。$2=本体
put_repo_hook() {
    printf '%s\n' "$2" > "$WORK/.git/hooks/$1"
    chmod 755 "$WORK/.git/hooks/$1"
}

# ---------------- 照合(pre-push) ----------------

@test "1) 一致で止まる: 鍵名と commit id を出し、値は出さず、remote は更新されない" {
    commit_file secret.txt "topic is $DUMMY_TOPIC here" "add config"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"NTFY_TOPIC"* ]]
    [[ "$output" == *"${sha:0:12}"* ]]
    run grep -c -F "$DUMMY_TOPIC" <<< "$output"
    [ "$output" = "0" ]
    [ "$(git -C "$REMOTE" rev-parse main)" != "$sha" ]
}

@test "2) 不一致で通る" {
    commit_file a.txt "hello world" "add a"
    run git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
    [ "$(git -C "$REMOTE" rev-parse main)" = "$(git -C "$WORK" rev-parse HEAD)" ]
}

@test "3) 置場が無いと止まる(fail-loud)" {
    commit_file a.txt "hello world" "add a"
    export SHOGUN_SECRETS_FILE="$T/no-such-secrets.env"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"読めない"* ]]
    [ "$(git -C "$REMOTE" rev-parse main)" != "$(git -C "$WORK" rev-parse HEAD)" ]
}

@test "4) 置場に空行・空値があっても全部は止まらない(空行が全一致を起こさない)" {
    # setup の置場には空行と EMPTY_ONE= (空値)が入っている。無関係な commit(クリーンな ref 名)は通る
    commit_file a.txt "unrelated content" "unrelated message"
    run git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
    # 空白だけの行・=だけの行・引用符だけの値を足しても同じ
    printf '   \n=\nBLANK_Q=""\nSP=   \n' >> "$SHOGUN_SECRETS_FILE"
    commit_file b.txt "another unrelated" "another"
    run git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
}

@test "5a) 値が0件(コメントと空値だけ)だと止まる" {
    printf '# only comments\n\nEMPTY=\n' > "$SHOGUN_SECRETS_FILE"
    commit_file a.txt "hello" "add a"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"1件も無い"* ]]
}

@test "5b) 置場が空ファイルでも止まる" {
    : > "$SHOGUN_SECRETS_FILE"
    commit_file a.txt "hello" "add a"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
}

@test "5c) 8文字未満の値だけでも「値が0件」として止まる(殿の命『空値を除く』との違い=G-3)" {
    printf 'SHORT=abc123\n' > "$SHOGUN_SECRETS_FILE"
    commit_file a.txt "abc123 appears" "add a"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"1件も無い"* ]]
}

@test "6a) 新しいブランチの push でも値入り commit は照合される" {
    git -C "$WORK" checkout -q -b feature
    commit_file c.txt "$DUMMY_TOPIC" "add c"
    run git -C "$WORK" push origin feature
    [ "$status" -ne 0 ]
    [[ "$output" == *"NTFY_TOPIC"* ]]
    run git -C "$REMOTE" rev-parse --verify -q refs/heads/feature
    [ "$status" -ne 0 ]
}

@test "6b) 新しいブランチの push でクリーンなら通る" {
    git -C "$WORK" checkout -q -b feature
    commit_file c.txt "clean" "add c"
    run git -C "$WORK" push origin feature
    [ "$status" -eq 0 ]
    git -C "$REMOTE" rev-parse --verify -q refs/heads/feature
}

@test "6c) 新しいブランチの ref 名に値があれば止まり、ref 名は出さない" {
    git -C "$WORK" checkout -q -b "br-$DUMMY_TOKEN"
    commit_file c.txt "clean" "add c"
    run git -C "$WORK" push origin "br-$DUMMY_TOKEN"
    [ "$status" -ne 0 ]
    [[ "$output" == *"API_TOKEN"* ]]
    run grep -c -F "$DUMMY_TOKEN" <<< "$output"
    [ "$output" = "0" ]
}

@test "6d) ブランチの削除 push は照合を飛ばす(値入りの旧 commit があっても通る)" {
    git -C "$WORK" checkout -q -b feature
    commit_file c.txt "clean" "add c"
    git -C "$WORK" push -q origin feature
    run git -C "$WORK" push origin --delete feature
    [ "$status" -eq 0 ]
}

@test "7a) ファイル名の値も照合される(パス名は出さない)" {
    commit_file "name-$DUMMY_TOPIC.txt" "clean" "add named"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"file path"* ]]
    run grep -c -F "$DUMMY_TOPIC" <<< "$output"
    [ "$output" = "0" ]
}

@test "7b) author/committer の値も照合される" {
    git -C "$WORK" -c user.name="$DUMMY_TOKEN" commit -q --allow-empty -m "empty"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"author/committer"* ]]
}

@test "7c) tag オブジェクトの値も照合される" {
    git -C "$WORK" tag -a -m "tag $DUMMY_TOPIC" v2
    run git -C "$WORK" push origin v2
    [ "$status" -ne 0 ]
    [[ "$output" == *"tag object"* ]]
}

@test "7d) 置場の書式: export 前置・単引用符・行末コメントを除いた値も照合される" {
    printf "export EXP_KEY=exported-secret-value-1\nSQ_KEY='single-quoted-secret-2'\nTRAIL=trailing-secret-value-3 # note\n" > "$SHOGUN_SECRETS_FILE"
    for v in exported-secret-value-1 single-quoted-secret-2 trailing-secret-value-3; do
        git -C "$WORK" checkout -q -b "br-${v:0:6}" main
        commit_file v.txt "x $v y" "add v"
        run git -C "$WORK" push origin "br-${v:0:6}"
        [ "$status" -ne 0 ]
    done
}

@test "7e) コメント行の中の値は照合しない(コメントは値ではない)" {
    printf '# COMMENTED=commented-out-secret-9\nREAL_KEY=real-secret-value-5\n' > "$SHOGUN_SECRETS_FILE"
    commit_file v.txt "commented-out-secret-9" "add v"
    run git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
}

# ---------------- 連鎖(repo 自身の hook) ----------------

@test "8) 既存の .git/hooks/pre-push が同じ引数・同じ stdin で呼ばれる" {
    put_repo_hook pre-push '#!/bin/sh
printf "%s\n" "$@" > "'"$T"'/prepush.args"
cat > "'"$T"'/prepush.stdin"
exit 0'
    commit_file a.txt "hello" "add a"
    run git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$T/prepush.args")" = "origin" ]
    [ "$(sed -n 2p "$T/prepush.args")" = "$REMOTE" ]
    # stdin: <local ref> <local sha> <remote ref> <remote sha>
    [ "$(cut -d' ' -f1 "$T/prepush.stdin")" = "refs/heads/main" ]
    [ "$(cut -d' ' -f2 "$T/prepush.stdin")" = "$(git -C "$WORK" rev-parse HEAD)" ]
    [ "$(cut -d' ' -f3 "$T/prepush.stdin")" = "refs/heads/main" ]
    [ "$(wc -l < "$T/prepush.stdin")" -eq 1 ]
}

@test "9) 既存の .git/hooks/pre-push の終了コードに従う(非0なら止まる)" {
    put_repo_hook pre-push '#!/bin/sh
cat >/dev/null
exit 7'
    commit_file a.txt "hello" "add a"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [ "$(git -C "$REMOTE" rev-parse main)" != "$(git -C "$WORK" rev-parse HEAD)" ]
}

@test "10) 照合で拒否したときは repo 自身の pre-push を呼ばない" {
    put_repo_hook pre-push '#!/bin/sh
touch "'"$T"'/prepush.called"
exit 0'
    commit_file a.txt "$DUMMY_TOPIC" "leak"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [ ! -e "$T/prepush.called" ]
}

@test "11) 既存の .git/hooks/pre-commit が呼ばれる(引数付き・終了コードに従う)" {
    put_repo_hook pre-commit '#!/bin/sh
echo called > "'"$T"'/precommit.called"
exit 0'
    commit_file a.txt "hello" "add a"
    [ -e "$T/precommit.called" ]
    rm -f "$T/precommit.called"
    put_repo_hook pre-commit '#!/bin/sh
echo called > "'"$T"'/precommit.called"
exit 1'
    printf 'x\n' > "$WORK/b.txt"
    git -C "$WORK" add b.txt
    run git -C "$WORK" commit -q -m "should be blocked"
    [ "$status" -ne 0 ]
    [ -e "$T/precommit.called" ]
}

@test "12) commit-msg には引数(メッセージファイル)が渡る" {
    put_repo_hook commit-msg '#!/bin/sh
cp "$1" "'"$T"'/commitmsg.copy"
exit 0'
    commit_file a.txt "hello" "message for commit-msg"
    grep -q "message for commit-msg" "$T/commitmsg.copy"
}

@test "13) 標準入力を受ける post-rewrite・reference-transaction にも入力がそのまま渡る" {
    put_repo_hook post-rewrite '#!/bin/sh
printf "%s\n" "$1" > "'"$T"'/postrewrite.arg"
cat > "'"$T"'/postrewrite.stdin"'
    put_repo_hook reference-transaction '#!/bin/sh
cat >> "'"$T"'/reftx.stdin"
exit 0'
    commit_file a.txt "hello" "add a"
    old="$(git -C "$WORK" rev-parse HEAD)"
    git -C "$WORK" commit -q --amend -m "amended"
    new="$(git -C "$WORK" rev-parse HEAD)"
    [ "$(cat "$T/postrewrite.arg")" = "amend" ]
    [ "$(cut -d' ' -f1,2 "$T/postrewrite.stdin")" = "$old $new" ]
    grep -q "refs/heads/main" "$T/reftx.stdin"
}

@test "13b) proc-receive(標準入力・標準出力でプロトコルを話す)の写しも入力を渡し、出力と終了コードをそのまま返す" {
    put_repo_hook proc-receive '#!/bin/sh
cat > "'"$T"'/procrecv.stdin"
printf "reply-from-repo-hook"
exit 3'
    run bash -c "cd '$WORK' && printf 'pkt-line-input' | '$GHOOKS/proc-receive' arg1"
    [ "$status" -eq 3 ]
    [ "$output" = "reply-from-repo-hook" ]
    [ "$(cat "$T/procrecv.stdin")" = "pkt-line-input" ]
}

@test "14) repo に自前の hook が無ければ何もせず通る(pre-commit・commit-msg・post-commit)" {
    run bash -c "cd '$WORK' && printf 'x\n' > n.txt && git add n.txt && git commit -q -m 'no repo hooks'"
    [ "$status" -eq 0 ]
}

@test "15) 自分自身を指す hook(symlink)では連鎖せず、無限再帰もしない" {
    ln -s "$GHOOKS/pre-push" "$WORK/.git/hooks/pre-push"
    ln -s "$GHOOKS/pre-commit" "$WORK/.git/hooks/pre-commit"
    # 再帰すると終わらないので、commit も push も timeout で囲み、再帰なら 124 で落とす
    printf 'hello\n' > "$WORK/a.txt"
    git -C "$WORK" add a.txt
    run timeout 20 git -C "$WORK" commit -q -m "add a"
    [ "$status" -eq 0 ]
    run timeout 20 git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
}

@test "15b) 非実行の repo hook は呼ばない(git の流儀どおり)" {
    printf '#!/bin/sh\ntouch "%s/noexec.called"\nexit 1\n' "$T" > "$WORK/.git/hooks/pre-commit"
    chmod 644 "$WORK/.git/hooks/pre-commit"
    run bash -c "cd '$WORK' && printf 'x\n' > n.txt && git add n.txt && git commit -q -m x"
    [ "$status" -eq 0 ]
    [ ! -e "$T/noexec.called" ]
}

# ---------------- 写し・install ----------------

@test "16) 写しは git が呼ぶ hook 名すべてにある(push-to-checkout だけは除く)" {
    for h in $ALL_HOOKS; do
        [ -x "$GHOOKS/$h" ] || { echo "missing: $h"; false; }
    done
    [ ! -e "$GHOOKS/push-to-checkout" ]
    # 27 個の hook + 内部語の関門の 2 ファイル(leak_gate.py・leak_gate.root・cmd_339)
    [ "$(find "$GHOOKS" -type f | wc -l)" -eq 29 ]
    [ -f "$GHOOKS/leak_gate.py" ] && [ -f "$GHOOKS/leak_gate.root" ]
}

@test "17) install.sh は共通の写しでない既存ファイルを上書きせず、何も写さず1で終わる" {
    d="$T/ghooks2"
    mkdir -p "$d"
    printf '#!/bin/sh\necho mine\n' > "$d/pre-commit"
    run bash "$COMMON_DIR/install.sh" "$d"
    [ "$status" -eq 1 ]
    [ "$(find "$d" -type f | wc -l)" -eq 1 ]
    grep -q "echo mine" "$d/pre-commit"
}

@test "18) install.sh は自分の写しなら再実行で上書きできる" {
    run bash "$COMMON_DIR/install.sh" "$GHOOKS"
    [ "$status" -eq 0 ]
    [ "$(find "$GHOOKS" -type f | wc -l)" -eq 29 ]
}

@test "19) 写された pre-push は本陣の repo が無くても単体で動く(照合の実体が写しに入っている)" {
    grep -q 'index(' "$GHOOKS/pre-push"
    run bash -c "cd '$WORK' && printf '$DUMMY_TOPIC\n' > z.txt && git add z.txt && git commit -q -m z && git push origin main"
    [ "$status" -ne 0 ]
}

# ---------------- 本陣(照合の実体が1本) ----------------

@test "20) 本陣は core.hooksPath=scripts/githooks を保ち、その pre-push は共通を呼ぶだけで照合の写しを持たない" {
    [ "$(git -C "$PROJECT_ROOT" config --local core.hooksPath)" = "scripts/githooks" ]
    [ -x "$PROJECT_ROOT/scripts/githooks/pre-push" ]
    grep -q 'common/pre-push' "$PROJECT_ROOT/scripts/githooks/pre-push"
    run grep -c -E 'index\(|grep -c -F|kval|awk' "$PROJECT_ROOT/scripts/githooks/pre-push"
    [ "$output" = "0" ]
    # 照合本体は common/pre-push の1本だけ
    [ "$(grep -l 'kval\[' -r "$PROJECT_ROOT/scripts/githooks" | wc -l)" -eq 1 ]
}

@test "21) 本陣の入口(scripts/githooks/pre-push)経由でも照合が効く" {
    git -C "$WORK" config core.hooksPath "$PROJECT_ROOT/scripts/githooks"
    commit_file a.txt "$DUMMY_TOPIC" "leak"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"NTFY_TOPIC"* ]]
}

# ---------------- 通しの 1 行 ----------------

ZERO_SHA="0000000000000000000000000000000000000000"

passed_lines() { grep '^pre-push: passed ' <<< "$output" || true; }

# git を介さず写しの pre-push を直に呼ぶ(URL の形を自由に試すため。繋ぎには行かぬ)。$1=remote の名 $2=URL $3=stdin の1行
run_hook() {
    run bash -c 'cd "$1" && printf "%s\n" "$5" | "$2" "$3" "$4"' _ "$WORK" "$GHOOKS/pre-push" "$1" "$2" "$3"
}

@test "23) 通る push は 1 行だけ出す(remote の名・URL・ref・先端の hash 12 桁)・標準出力ではなく標準エラー" {
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    run git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
    [ "$(passed_lines)" = "pre-push: passed origin $REMOTE refs/heads/main ${sha:0:12}" ]
    # 直に呼んで標準出力と標準エラーを分けて見る
    printf 'refs/heads/main %s refs/heads/main %s\n' "$sha" "$ZERO_SHA" \
        | (cd "$WORK" && "$GHOOKS/pre-push" origin "$REMOTE" > "$T/out" 2> "$T/err")
    [ ! -s "$T/out" ]
    [ "$(cat "$T/err")" = "pre-push: passed origin $REMOTE refs/heads/main ${sha:0:12}" ]
}

@test "23b) repo 側の入口(scripts/githooks/pre-push)経由でも 1 行だけ出る" {
    git -C "$WORK" config core.hooksPath "$PROJECT_ROOT/scripts/githooks"
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    run git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
    [ "$(passed_lines)" = "pre-push: passed origin $REMOTE refs/heads/main ${sha:0:12}" ]
}

@test "23c) ref ごとに 1 行ずつ出る" {
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    git -C "$WORK" branch other
    run git -C "$WORK" push origin main other
    [ "$status" -eq 0 ]
    [ "$(passed_lines | wc -l)" -eq 2 ]
    passed_lines | grep -qx -F "pre-push: passed origin $REMOTE refs/heads/main ${sha:0:12}"
    passed_lines | grep -qx -F "pre-push: passed origin $REMOTE refs/heads/other ${sha:0:12}"
}

@test "24) URL の user:pass@ は出ない(remote の名が URL の時も)" {
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    line="refs/heads/main $sha refs/heads/main $ZERO_SHA"
    url="https://zzuser:zzpass-0001@example.invalid/owner/repo.git"
    want="https://example.invalid/owner/repo.git"
    run_hook origin "$url" "$line"
    [ "$status" -eq 0 ]
    [ "$(passed_lines)" = "pre-push: passed origin $want refs/heads/main ${sha:0:12}" ]
    [[ "$output" != *zzuser* && "$output" != *zzpass* ]]
    run_hook "$url" "$url" "$line"
    [ "$status" -eq 0 ]
    [ "$(passed_lines)" = "pre-push: passed $want $want refs/heads/main ${sha:0:12}" ]
    [[ "$output" != *zzuser* && "$output" != *zzpass* ]]
}

@test "24b) userinfo の他の形(token だけ・@ を含む password・ssh・scp 形・transport::)も除き、path の @ は残す" {
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    line="refs/heads/main $sha refs/heads/main $ZERO_SHA"
    while read -r url want; do
        run_hook origin "$url" "$line"
        [ "$status" -eq 0 ]
        [ "$(passed_lines)" = "pre-push: passed origin $want refs/heads/main ${sha:0:12}" ] || { echo "form: $want / got: $output"; false; }
    done <<'EOF'
https://zzonlytoken@example.invalid/o/r.git https://example.invalid/o/r.git
https://zzuser:zz@pw@example.invalid:8443/o/r.git https://example.invalid:8443/o/r.git
ssh://zzuser@example.invalid/o/r.git ssh://example.invalid/o/r.git
zzuser@example.invalid:o/r.git example.invalid:o/r.git
zzuser:zzpw@example.invalid:o/r.git example.invalid:o/r.git
helper::https://zzuser:zzpw@example.invalid/o/r.git helper::https://example.invalid/o/r.git
https://example.invalid/o/r@v1.git https://example.invalid/o/r@v1.git
/srv/zz@host:dir/r.git /srv/zz@host:dir/r.git
EOF
}

@test "24c) URL そのものに置場の値がある時は URL を伏せる" {
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    run_hook origin "https://example.invalid/$DUMMY_TOKEN/r.git" "refs/heads/main $sha refs/heads/main $ZERO_SHA"
    [ "$status" -eq 0 ]
    [ "$(passed_lines)" = "pre-push: passed origin <withheld: contains a secret value> refs/heads/main ${sha:0:12}" ]
    [[ "$output" != *"$DUMMY_TOKEN"* ]]
}

@test "25) 消す ref は hash の代わりに deleted・名に置場の値がある削除は ref 名を伏せる" {
    git -C "$WORK" checkout -q -b feature
    commit_file c.txt "clean" "add c"
    git -C "$WORK" push -q origin feature
    run git -C "$WORK" push origin --delete feature
    [ "$status" -eq 0 ]
    [ "$(passed_lines)" = "pre-push: passed origin $REMOTE refs/heads/feature deleted" ]
    run_hook origin "$REMOTE" "(delete) $ZERO_SHA refs/heads/br-$DUMMY_TOKEN $(git -C "$WORK" rev-parse HEAD)"
    [ "$status" -eq 0 ]
    [ "$(passed_lines)" = "pre-push: passed origin $REMOTE <ref withheld: contains a secret value> deleted" ]
    [[ "$output" != *"$DUMMY_TOKEN"* ]]
}

@test "26) 何も送らぬ push は nothing to push の 1 行" {
    run git -C "$WORK" push origin main
    [ "$status" -eq 0 ]
    [ "$(passed_lines)" = "pre-push: passed origin nothing to push" ]
}

@test "27a) 拒む push(秘匿値・置場なし・関門なし)では通しの行が出ない" {
    commit_file a.txt "$DUMMY_TOPIC" "leak"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [ -z "$(passed_lines)" ]
    git -C "$WORK" reset -q --soft HEAD~1
    git -C "$WORK" rm -q -f --cached a.txt
    commit_file b.txt "clean" "add b"
    SHOGUN_SECRETS_FILE="$T/no-such-secrets.env" run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [ -z "$(passed_lines)" ]
    rm -f "$GHOOKS/leak_gate.py"
    run git -C "$WORK" push origin main
    [ "$status" -ne 0 ]
    [[ "$output" == *"leak_gate.py"* ]]
    [ -z "$(passed_lines)" ]
}

@test "27b) repo 自身の pre-push が拒めば通しの行は出ず、終了コードはそのまま" {
    put_repo_hook pre-push '#!/bin/sh
cat >/dev/null
exit 7'
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    run_hook origin "$REMOTE" "refs/heads/main $sha refs/heads/main $ZERO_SHA"
    [ "$status" -eq 7 ]
    [ -z "$(passed_lines)" ]
}

@test "27c) repo 自身の pre-push が通せば、その後に 1 行だけ出る" {
    put_repo_hook pre-push '#!/bin/sh
cat >/dev/null
echo "repo-hook-ran" >&2
exit 0'
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    run_hook origin "$REMOTE" "refs/heads/main $sha refs/heads/main $ZERO_SHA"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "repo-hook-ran" ]
    [ "${lines[1]}" = "pre-push: passed origin $REMOTE refs/heads/main ${sha:0:12}" ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "27d) repo 自身の pre-push の最中に信号で打ち切られた時は通しの行を出さぬ" {
    put_repo_hook pre-push '#!/bin/sh
cat >/dev/null
sleep 3
exit 0'
    commit_file a.txt "hello" "add a"
    sha="$(git -C "$WORK" rev-parse HEAD)"
    printf 'refs/heads/main %s refs/heads/main %s\n' "$sha" "$ZERO_SHA" > "$T/in"
    # 端末の Ctrl-C などと同じく、信号は hook と連鎖先の組の全部へ届く(timeout は既定で組へ送る)。終了コードは信号のまま
    while read -r sig want; do
        run bash -c 'cd "$1" && timeout --preserve-status -s "$2" 1 "$3" origin "$4" < "$5"' _ "$WORK" "$sig" "$GHOOKS/pre-push" "$REMOTE" "$T/in"
        [ "$status" -eq "$want" ] || { echo "$sig status=$status"; false; }
        [ -z "$(passed_lines)" ]
    done <<'SIGS'
TERM 143
INT 130
HUP 129
SIGS
}

# ---------------- 試験自身の隔離 ----------------

@test "22) 各試験は本陣の外で走る(setup 後の作業ディレクトリが本陣の中なら落ちる)" {
    here="$(pwd -P)"
    root="$(cd "$PROJECT_ROOT" && pwd -P)"
    [ -n "$here" ]
    case "$here/" in
        "$root"/*) echo "cwd is inside the repository: $here"; false ;;
    esac
    top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
    [ "$top" != "$root" ]
}
