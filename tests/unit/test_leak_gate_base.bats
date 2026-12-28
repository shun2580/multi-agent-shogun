#!/usr/bin/env bats
# The two exceptions leak_gate.py makes for the base repository only:
#   (1) user-or-host findings do not stop a push of the base
#   (2) the listed hits (fake tokens of two test files) are let through
# - A fake base holds a copy of the hooks and a dummy registry; a "product" stands for any other guarded repo.
# - Words, names and tokens are dummies. The user's own word list, secrets file and git config are not used.
# - The allowed value is read from the tracked test file at run time; this file holds no token-shaped string.
# - COMMON_DIR may point at another copy of the hooks (used to show which tests fail on an older gate).

DUMMY_WORD="zzleakword-alpha"
DUMMY_TOPIC="dummy-topic-value-0123456789"
ALLOWED_A="tests/factory/issue_token.bats"
ALLOWED_B="tests/factory/issue_token_fake_api.py"

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    COMMON_DIR="${COMMON_DIR:-$PROJECT_ROOT/scripts/githooks/common}"
    T="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"

    export HOME="$T/fakehomezz" USER=fakeuserzz LOGNAME=fakeuserzz
    mkdir -p "$HOME"
    HOST_NAME="$(hostname)"
    [ "${#HOST_NAME}" -ge 3 ]          # names under 3 characters are not looked for
    HOME_PATH="$HOME/projects/x"       # a home-directory path as it would appear in a file

    export SHOGUN_SECRETS_FILE="$T/secrets.env"
    printf 'NTFY_TOPIC=%s\n' "$DUMMY_TOPIC" > "$SHOGUN_SECRETS_FILE"
    export SHOGUN_LEAK_WORDS_FILE="$T/words.txt"
    printf '%s\n' "$DUMMY_WORD" > "$SHOGUN_LEAK_WORDS_FILE"
    export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
    git config --file "$GIT_CONFIG_GLOBAL" user.email "test@example.com"
    git config --file "$GIT_CONFIG_GLOBAL" user.name "Test User"
    unset SHOGUN_PROJECTS_FILE         # the gate finds the registry next to itself, as in the real base

    BASE="$T/base"
    PRODUCT="$T/product"
    mkdir -p "$BASE/scripts/githooks/common" "$BASE/config" "$PRODUCT"
    cp "$PROJECT_ROOT/scripts/githooks/pre-push" "$BASE/scripts/githooks/pre-push"
    cp "$COMMON_DIR/pre-push" "$COMMON_DIR/leak_gate.py" "$COMMON_DIR/install.sh" "$COMMON_DIR/forward" \
       "$COMMON_DIR/hook_names.txt" "$BASE/scripts/githooks/common/"
    printf '/config/\n' > "$BASE/.gitignore"
    # the product carries the same marks as the base: marks in the registry must not buy an exception
    cat > "$BASE/config/projects.yaml" <<EOF
projects:
  - {id: base, path: "$BASE", push_via_app: true, leak_scan: true}
  - {id: product, path: "$PRODUCT", factory: true, push_via_app: true, leak_scan: true}
EOF
    local d
    for d in "$BASE" "$PRODUCT"; do
        git init -q -b main "$d"
        git init -q --bare "$d.remote.git"
        git -C "$d" remote add origin "$d.remote.git"
    done
    git -C "$BASE" config core.hooksPath scripts/githooks
    git -C "$PRODUCT" config core.hooksPath "$BASE/scripts/githooks"
    git -C "$BASE" add .gitignore scripts
    echo base > "$PRODUCT/base.txt"
    git -C "$PRODUCT" add base.txt
    for d in "$BASE" "$PRODUCT"; do
        git -C "$d" commit -q -m seed
        git -C "$d" -c core.hooksPath=/dev/null push -q origin main
    done

    ALLOWED_VALUE="$(sed -n 's/^FAKE_TOKEN="\([^"]*\)"$/\1/p' "$PROJECT_ROOT/$ALLOWED_A")"
    [ -n "$ALLOWED_VALUE" ]
    NEW_TOKEN="ghp_$(printf 'abcdefghij%.0s' 1 2 3)"     # a shape only, made at run time
}

commit_in() { # $1=repo $2=file $3=content $4=message
    mkdir -p "$(dirname "$1/$2")"
    printf '%s\n' "$3" > "$1/$2"
    git -C "$1" add -- "$2"
    git -C "$1" commit -q -m "${4:-add $2}"
}

add_allowed_files() { # $1=repo : the two real test files at their real paths
    mkdir -p "$1/tests/factory"
    cp "$PROJECT_ROOT/$ALLOWED_A" "$1/$ALLOWED_A"
    cp "$PROJECT_ROOT/$ALLOWED_B" "$1/$ALLOWED_B"
    git -C "$1" add -- "$ALLOWED_A" "$ALLOWED_B"
    git -C "$1" commit -q -m "add token tests"
}

push_main() { run git -C "$1" push origin main; echo "$output"; }

arrived() { [ "$(git -C "$1.remote.git" rev-parse main)" = "$(git -C "$1" rev-parse HEAD)" ]; }

assert_values_not_shown() {
    local s
    for s in "$DUMMY_WORD" "$ALLOWED_VALUE" "$NEW_TOKEN" "$DUMMY_TOPIC"; do
        ! grep -q -F -- "$s" <<< "$output" || { echo "a matched text is in the output (len=${#s})"; return 1; }
    done
}

@test "base: home path, user name and host name in a line, a path and a message pass" {
    commit_in "$BASE" "docs/fakeuserzz-notes.md" "cd $HOME_PATH ; /home/fakeuserzz on $HOST_NAME" "docs: note fakehomezz on $HOST_NAME"
    push_main "$BASE"
    [ "$status" -eq 0 ]
    arrived "$BASE"
}

@test "base: the two listed test files pass as they are" {
    add_allowed_files "$BASE"
    push_main "$BASE"
    [ "$status" -eq 0 ]
    arrived "$BASE"
}

@test "base: a word of the list still stops the push, and only that kind is counted" {
    commit_in "$BASE" doc.txt "see $DUMMY_WORD in $HOME_PATH" "add doc"
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"doc.txt:1"*"internal-word"* ]]
    [[ "$output" == *"件数: internal-word=1"* ]]
    [[ "$output" != *"user-or-host"* ]]
    assert_values_not_shown
    ! arrived "$BASE" || false
}

@test "base: a word of the list in the commit message and in a branch name still stops the push" {
    commit_in "$BASE" a.txt "clean" "fix: handle $DUMMY_WORD"
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"commit message"*"internal-word"* ]]
    git -C "$BASE" commit -q --amend -m "fix: handle it"
    git -C "$BASE" branch "feature/$DUMMY_WORD"
    run git -C "$BASE" push origin "feature/$DUMMY_WORD"
    [ "$status" -ne 0 ]
    [[ "$output" == *"ref name"*"internal-word"* ]]
    assert_values_not_shown
}

@test "base: a words file that cannot be read still stops the push" {
    commit_in "$BASE" a.txt "clean"
    export SHOGUN_LEAK_WORDS_FILE="$T/no-such-words.txt"
    push_main "$BASE"
    [ "$status" -ne 0 ]
    ! arrived "$BASE" || false
}

@test "base: a new token shape still stops the push" {
    commit_in "$BASE" e.txt "token=$NEW_TOKEN"
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"e.txt:1"*"secret-shape (github-token)"* ]]
    assert_values_not_shown
    ! arrived "$BASE" || false
}

@test "base: another token in a listed file still stops the push" {
    commit_in "$BASE" "$ALLOWED_A" "FAKE_TOKEN=\"$NEW_TOKEN\""
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"$ALLOWED_A:1"*"secret-shape (github-token)"* ]]
    assert_values_not_shown
}

@test "base: a new token beside the listed value on one line of a listed file still stops the push" {
    commit_in "$BASE" "$ALLOWED_A" "A=\"$ALLOWED_VALUE\" B=\"$NEW_TOKEN\""
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"件数: secret-shape=1"* ]]
    assert_values_not_shown
}

@test "base: the listed value in another file stops the push, also under a look-alike path" {
    add_allowed_files "$BASE"
    push_main "$BASE"
    [ "$status" -eq 0 ]                         # the listed files themselves pass
    commit_in "$BASE" tests/factory/other.bats "T=\"$ALLOWED_VALUE\""
    commit_in "$BASE" "docs/$ALLOWED_A" "T=\"$ALLOWED_VALUE\""
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"added line tests/factory/other.bats:1"* ]]
    [[ "$output" == *"added line docs/$ALLOWED_A:1"* ]]
    [[ "$output" == *"件数: secret-shape=2"* ]]
    assert_values_not_shown
    ! arrived "$BASE" || false
}

@test "base: the listed value in a commit message stops the push" {
    commit_in "$BASE" a.txt "clean" "test: use $ALLOWED_VALUE"
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"commit message"*"secret-shape"* ]]
    assert_values_not_shown
}

@test "base: the secret-value check of the hook is unchanged" {
    commit_in "$BASE" q.txt "topic $DUMMY_TOPIC"
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"NTFY_TOPIC"* ]]
}

@test "other guarded repo using the base's hooks: a home path still stops the push" {
    commit_in "$PRODUCT" c.txt "cd $HOME_PATH"
    push_main "$PRODUCT"
    [ "$status" -ne 0 ]
    [[ "$output" == *"c.txt:1"*"user-or-host"* ]]
    ! arrived "$PRODUCT" || false
}

@test "other guarded repo: the listed files at the same paths still stop the push" {
    add_allowed_files "$PRODUCT"
    push_main "$PRODUCT"
    [ "$status" -ne 0 ]
    [[ "$output" == *"added line $ALLOWED_A:"*"secret-shape (github-token)"* ]]
    [[ "$output" == *"added line $ALLOWED_B:"*"secret-shape (github-token)"* ]]
    assert_values_not_shown
    ! arrived "$PRODUCT" || false
}

@test "installed copy: no exception, neither for another repo nor for the base" {
    GHOOKS="$T/ghooks"
    bash "$BASE/scripts/githooks/common/install.sh" "$GHOOKS" >/dev/null
    git -C "$PRODUCT" config core.hooksPath "$GHOOKS"
    commit_in "$PRODUCT" c.txt "cd $HOME_PATH"
    push_main "$PRODUCT"
    [ "$status" -ne 0 ]
    [[ "$output" == *"user-or-host"* ]]
    git -C "$BASE" config core.hooksPath "$GHOOKS"
    commit_in "$BASE" c.txt "cd $HOME_PATH"
    push_main "$BASE"
    [ "$status" -ne 0 ]
    [[ "$output" == *"user-or-host"* ]]
}
