#!/usr/bin/env bats
# leak_gate.py の tree の口(作業木の追跡 file の行を種ごとに数える・数だけ出す)の試験。
# - 語・名・値はすべてダミー。実の語の一覧・実置場には触れず、SHOGUN_LEAK_WORDS_FILE で試験の一時 file を指す。
# - 使い捨ての git の作業木(BATS_TEST_TMPDIR の下)だけを数える。網には出ぬ。

DUMMY_WORD="zzleakword-alpha"

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    GATE="$PROJECT_ROOT/scripts/githooks/common/leak_gate.py"
    T="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"
    USER_NAME="$(id -un)"
    HOST_NAME="$(hostname)"
    [ "${#USER_NAME}" -ge 3 ]
    export SHOGUN_LEAK_WORDS_FILE="$T/words.txt"
    printf '# dummy words\n%s\nre:\\bzzproj-[0-9]+\\b\n' "$DUMMY_WORD" > "$SHOGUN_LEAK_WORDS_FILE"
    export GIT_CONFIG_GLOBAL="$T/gitconfig"
    export GIT_CONFIG_SYSTEM=/dev/null
    git config --file "$GIT_CONFIG_GLOBAL" user.email "test@example.com"
    git config --file "$GIT_CONFIG_GLOBAL" user.name "Test User"
    TOKEN="ghp_$(printf 'abcdefghij%.0s' 1 2 3)"
    WT="$T/wt"
    git init -q -b main "$WT"
}

commit_all() { # $@ = 追う path
    git -C "$WT" add -- "$@"
    git -C "$WT" commit -q -m "add files"
}

@test "1) 種ごとに当たった行の数を数える(1 行に同じ種が 2 つあっても 1 行)" {
    printf 'clean line\nhas %s here\n%s and ZZPROJ-12 twice\n' "$DUMMY_WORD" "$DUMMY_WORD" > "$WT/a.txt"
    printf 'path /home/%s/x\nhost %s\nnothing\n' "$USER_NAME" "$HOST_NAME" > "$WT/b.txt"
    printf 'key %s\nok\n' "$TOKEN" > "$WT/c.txt"
    commit_all a.txt b.txt c.txt
    run python3 "$GATE" tree "$WT"
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p <<< "$output")" = "head=$(git -C "$WT" rev-parse HEAD) files=3 binary_skipped=0" ]
    grep -qx 'internal-word: 2' <<< "$output"
    grep -qx 'user-or-host: 2' <<< "$output"
    grep -qx 'secret-shape: 1' <<< "$output"
    [ "$(wc -l <<< "$output")" -eq 4 ]
}

@test "2) 名に .env を含む file は数えず files にも入れぬ" {
    printf '%s\n' "$DUMMY_WORD" > "$WT/a.txt"
    printf '%s\n%s\n' "$DUMMY_WORD" "$TOKEN" > "$WT/prod.env"
    printf '%s\n' "$DUMMY_WORD" > "$WT/x.env.local"
    mkdir -p "$WT/sub"
    printf '%s\n' "$DUMMY_WORD" > "$WT/sub/.env"
    commit_all a.txt prod.env x.env.local sub/.env
    run python3 "$GATE" tree "$WT"
    [ "$status" -eq 0 ]
    grep -q ' files=1 binary_skipped=0$' <<< "$(sed -n 1p <<< "$output")"
    grep -qx 'internal-word: 1' <<< "$output"
    grep -qx 'secret-shape: 0' <<< "$output"
}

@test "3) NUL を含む file は binary として数えず飛ばし、その数を出す" {
    printf '%s\n' "$DUMMY_WORD" > "$WT/a.txt"
    printf 'bin\0%s\n' "$DUMMY_WORD" > "$WT/b.bin"
    printf 'bin2\0%s\n' "$TOKEN" > "$WT/c.bin"
    commit_all a.txt b.bin c.bin
    run python3 "$GATE" tree "$WT"
    [ "$status" -eq 0 ]
    grep -q ' files=1 binary_skipped=2$' <<< "$(sed -n 1p <<< "$output")"
    grep -qx 'internal-word: 1' <<< "$output"
    grep -qx 'secret-shape: 0' <<< "$output"
}

@test "4) 追跡されぬ file は数えぬ" {
    printf 'clean\n' > "$WT/a.txt"
    commit_all a.txt
    printf '%s\n' "$DUMMY_WORD" > "$WT/untracked.txt"
    run python3 "$GATE" tree "$WT"
    [ "$status" -eq 0 ]
    grep -q ' files=1 binary_skipped=0$' <<< "$(sed -n 1p <<< "$output")"
    grep -qx 'internal-word: 0' <<< "$output"
}

@test "5) 出力に語・利用者名・ホスト名・トークン・file 名・行の中身が出ぬ" {
    printf 'line %s\n' "$DUMMY_WORD" > "$WT/named-zzfilename.txt"
    printf '%s %s %s\n' "$USER_NAME" "$HOST_NAME" "$TOKEN" > "$WT/b.txt"
    commit_all named-zzfilename.txt b.txt
    run python3 "$GATE" tree "$WT"
    [ "$status" -eq 0 ]
    for s in "$DUMMY_WORD" "$USER_NAME" "$HOST_NAME" "$TOKEN" "zzfilename" "named-" "line"; do
        if grep -q -i -F -- "$s" <<< "$output"; then echo "leaked into output (len=${#s})"; return 1; fi
    done
}

@test "6) head の行の形: head= の 40 字・files・binary_skipped の順" {
    printf 'clean\n' > "$WT/a.txt"
    commit_all a.txt
    run python3 "$GATE" tree "$WT"
    [ "$status" -eq 0 ]
    grep -Eq '^head=[0-9a-f]{40} files=[0-9]+ binary_skipped=[0-9]+$' <<< "$(sed -n 1p <<< "$output")"
}

@test "7) --words-file で語の一覧を差し替えられる(無ければ既定の読み)" {
    printf 'abc zzother-word def\n%s\n' "$DUMMY_WORD" > "$WT/a.txt"
    commit_all a.txt
    printf 'zzother-word\n' > "$T/other_words.txt"
    run python3 "$GATE" tree "$WT" --words-file "$T/other_words.txt"
    [ "$status" -eq 0 ]
    grep -qx 'internal-word: 1' <<< "$output"
    run python3 "$GATE" tree "$WT"
    grep -qx 'internal-word: 1' <<< "$output"
    printf 'zzother-word\nzzleak\n' > "$T/other_words2.txt"
    run python3 "$GATE" tree "$WT" --words-file "$T/other_words2.txt"
    grep -qx 'internal-word: 2' <<< "$output"
}

@test "8) 語の一覧が読めぬ・空・作業木でない路は非 0 で、数を出さず字も出さぬ" {
    printf 'clean\n' > "$WT/a.txt"
    commit_all a.txt
    run python3 "$GATE" tree "$WT" --words-file "$T/missing.txt"
    [ "$status" -ne 0 ]
    ! grep -q '^head=' <<< "$output" || false
    : > "$T/empty.txt"
    run python3 "$GATE" tree "$WT" --words-file "$T/empty.txt"
    [ "$status" -ne 0 ]
    mkdir -p "$T/notgit"
    run python3 "$GATE" tree "$T/notgit"
    [ "$status" -ne 0 ]
    ! grep -q '^head=' <<< "$output" || false
    run python3 "$GATE" tree "$T/nonexistent"
    [ "$status" -ne 0 ]
}

@test "9) 既存の scan の口は変わらぬ(数と終了コード)" {
    printf '%s\n' "$DUMMY_WORD" > "$WT/a.txt"
    commit_all a.txt
    run python3 "$GATE" scan --repo "$WT" --range HEAD --words-file "$SHOGUN_LEAK_WORDS_FILE"
    [ "$status" -eq 1 ]
    grep -q 'commits=1 commits_with_findings=1 ' <<< "$output"
    grep -q "'internal-word': 1" <<< "$output"
}

@test "10) 既存の check の口は変わらぬ(登録簿に無い repo は通り、引数無しの tree でない呼びは使い方の誤り)" {
    export SHOGUN_PROJECTS_FILE="$T/projects.yaml"
    printf 'projects:\n  - id: other\n    path: "%s/other"\n    status: active\ncurrent_project: other\n' "$T" > "$SHOGUN_PROJECTS_FILE"
    printf '%s\n' "$DUMMY_WORD" > "$WT/a.txt"
    commit_all a.txt
    run bash -c "cd '$WT' && python3 '$GATE' check origin url < /dev/null"
    [ "$status" -eq 0 ]
    run python3 "$GATE" tree
    [ "$status" -eq 64 ]
    run python3 "$GATE" bogus
    [ "$status" -eq 64 ]
}

@test "11) tree は作業木を変えぬ(status が綺麗なまま)" {
    printf '%s\n' "$DUMMY_WORD" > "$WT/a.txt"
    commit_all a.txt
    before="$(git -C "$WT" status --porcelain; git -C "$WT" rev-parse HEAD)"
    run python3 "$GATE" tree "$WT"
    [ "$status" -eq 0 ]
    [ "$before" = "$(git -C "$WT" status --porcelain; git -C "$WT" rev-parse HEAD)" ]
}
