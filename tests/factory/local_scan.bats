#!/usr/bin/env bats
# local_scan.bats — tests of scripts/factory/local-scan
#
# Bounds:
#   - the throw-away repositories, registry, fake docker, fake scan-code.sh and fake GitHub reader are all made in
#     setup, in an ignored directory of this repository; no real product, no network and no real docker is used
#   - ~/.gitconfig is not touched (HOME and GIT_CONFIG_GLOBAL point into the test box)
#   - the real Semgrep run is not here (a bats skip would count as a failure): scripts/factory/local-scan-e2e runs it
#
# Run: bats tests/factory/local_scan.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    LS="$REPO/scripts/factory/local-scan"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/local_scan_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/home" "$BASE/bin" "$BASE/scan"
    export HOME="$BASE/home"
    export XDG_CONFIG_HOME="$BASE/home/.config"
    export GIT_CONFIG_GLOBAL="$BASE/home/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid
    export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
    export GIT_TERMINAL_PROMPT=0

    # a fake docker that only answers `info`
    cat > "$BASE/bin/docker" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "info" ] && exit 0
echo "docker $*" >> "${FAKE_CALLS_LOG:-/dev/null}"
echo "the fake docker runs nothing" >&2
exit 1
EOF
    chmod +x "$BASE/bin/docker"
    # a fake curl: nothing here may reach the network
    cat > "$BASE/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "${FAKE_CALLS_LOG:-/dev/null}"
exit 1
EOF
    chmod +x "$BASE/bin/curl"
    export FAKE_CALLS_LOG="$BASE/calls.log"
    export PATH="$BASE/bin:$PATH"

    # a fake reader of GitHub: it answers the two reads the tool makes and logs the paths it was asked
    cat > "$BASE/gh-factory" <<'EOF'
#!/usr/bin/env bash
# usage: gh-factory <project> api --method GET <path>
echo "$*" >> "${FAKE_GH_LOG:-/dev/null}"
case "${FAKE_GH_MODE:-none}" in
    fail) exit 1 ;;
esac
path="${*: -1}"
case "$path" in
    repos/o/demo/pulls\?head=*)
        if [ "${FAKE_GH_MODE:-none}" = "pr" ]; then echo '[{"number": 7}]'; else echo '[]'; fi ;;
    repos/o/demo/pulls/*)
        printf '{"base": {"sha": "%s"}}\n' "${FAKE_PR_BASE:-}" ;;
    repos/o/peak-sim/pulls\?head=*) echo '[]' ;;
    *) exit 1 ;;
esac
EOF
    chmod +x "$BASE/gh-factory"
    export LOCAL_SCAN_GH_FACTORY="$BASE/gh-factory"
    export FAKE_GH_LOG="$BASE/gh.log"
    export LOCAL_SCAN_TMPDIR="$BASE/scan"
    export FAKE_SCAN_ARGS="$BASE/scan_args.txt"

    # a throw-away product: the first commit (the base) has a fake scan, the second one (a branch) changes only app.txt
    DEMO="$BASE/demo-main"
    git init -q -b main "$DEMO"
    mkdir -p "$DEMO/scripts/ci" "$DEMO/.github"
    cat > "$DEMO/scripts/ci/scan-code.sh" <<'EOF'
#!/usr/bin/env bash
# a fake scan: it records its arguments and its directory, and ends the way the test says
SEMGREP_IMAGE="semgrep/semgrep:9.9.9@sha256:feedface"
RULES_COMMIT="0123456789abcdef0123456789abcdef01234567"
RULE_DIRS=(go/lang)
echo "$*" > "${FAKE_SCAN_ARGS:-/dev/null}"
pwd >> "${FAKE_SCAN_ARGS:-/dev/null}"
# what a test makes the scan do to its own run directory (TMPDIR is <run dir>/tmp)
run_dir="${TMPDIR%/tmp}"
[ -z "${FAKE_SCAN_HOOK:-}" ] || eval "$FAKE_SCAN_HOOK"
echo "scan-code: judging the findings added since ${1#--base=}"
echo "${FAKE_SCAN_TEXT:-}"
echo "Ran 66 rules on 3 files: ${FAKE_FINDINGS:-0} findings."
exit "${FAKE_SCAN_RC:-0}"
EOF
    printf 'check\n' > "$DEMO/scripts/ci/check-code-exceptions.sh"
    printf '{"exceptions": []}\n' > "$DEMO/.github/code-scan-exceptions.json"
    printf 'one\n' > "$DEMO/app.txt"
    git -C "$DEMO" add -A
    git -C "$DEMO" commit -q -m "base"
    BASE_SHA="$(git -C "$DEMO" rev-parse HEAD)"
    git -C "$DEMO" switch -q -c feature
    printf 'two\n' > "$DEMO/app.txt"
    git -C "$DEMO" add app.txt
    git -C "$DEMO" commit -q -m "change app"
    HEAD_SHA="$(git -C "$DEMO" rev-parse HEAD)"

    # the registry (the product's own checkout is a path that is not the tree under test)
    mkdir -p "$BASE/product-checkout"
    cat > "$BASE/projects.yaml" <<EOF
projects:
  - id: demo
    path: "$BASE/product-checkout"
    factory: true
    remote: "https://github.com/o/demo.git"
    default_branch: main
  - id: peak-sim
    path: "$BASE/product-checkout"
    factory: true
    remote: "https://github.com/o/peak-sim.git"
    default_branch: main
  - id: plain
    path: "$BASE/product-checkout"
    factory: false
    default_branch: main
  - id: mainco
    path: "$DEMO"
    factory: true
    default_branch: main
EOF
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
}

teardown() {
    cd "$REPO" || return 0
    # a directory a test made read-only, so that the box can be removed
    for d in "${BASE:-/nonexistent}"/root/.work/local-scan/run.*/tree/locked; do
        if [ -d "$d" ]; then chmod u+w "$d"; fi
    done
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# 1. the exit of the scan is mapped: 0 -> 0, 1 -> 1
@test "a scan that ends 0 passes: exit 0, key lines say PASSED" {
    run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"RESULT=PASSED"* ]]
    [[ "$output" == *"EXIT=0"* ]]
    [[ "$output" == *"head=$HEAD_SHA"* ]]
    [[ "$output" == *"base=$BASE_SHA"* ]]
    [[ "$output" == *"scanner_diff=none"* ]]
    [[ "$output" == *"findings=0"* ]]
    # the product's own scan is called as it is, with the base, from the tree
    [ "$(sed -n 1p "$FAKE_SCAN_ARGS")" = "--base=$BASE_SHA" ]
    [ "$(sed -n 2p "$FAKE_SCAN_ARGS")" = "$DEMO" ]
}

@test "a scan that ends 1 with findings fails: exit 1, the count is read" {
    FAKE_SCAN_RC=1 FAKE_FINDINGS=2 run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"RESULT=FAILED"* ]]
    [[ "$output" == *"EXIT=1"* ]]
    [[ "$output" == *"findings=2"* ]]
}

@test "the whole output goes to --out and the key lines carry the pinned scanner values" {
    run bash "$LS" demo --worktree="$DEMO" --out="$BASE/whole.log"
    echo "$output"
    [ "$status" -eq 0 ]
    [ -f "$BASE/whole.log" ]
    grep -q 'Ran 66 rules on 3 files' "$BASE/whole.log"
    [[ "$output" == *"log=$BASE/whole.log"* ]]
    [[ "$output" == *"image=semgrep/semgrep:9.9.9@sha256:feedface"* ]]
    [[ "$output" == *"rules_commit=0123456789abcdef0123456789abcdef01234567"* ]]
    [[ "$output" == *"rule_dirs=go/lang"* ]]
}

# 2. no scan in the tree
@test "a tree without scripts/ci/scan-code.sh stops with 3 and is not counted as passed" {
    git -C "$DEMO" rm -q scripts/ci/scan-code.sh
    git -C "$DEMO" commit -q -m "drop the scan"
    run bash "$LS" demo --worktree="$DEMO" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"NOT SCANNED"* ]]
    [[ "$output" == *"not counted as passed"* ]]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

# 3. the base cannot be read
@test "a base that cannot be read stops with 3 and the scan is not run" {
    run bash "$LS" demo --worktree="$DEMO" --base=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"NOT SCANNED"* ]]
    [[ "$output" == *"base commit cannot be read"* ]]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

# 4. no docker
@test "without docker on PATH the tool stops with 3 and does not run the scan" {
    mkdir -p "$BASE/bin_nodocker"
    for tool in git python3 sed grep tail head mktemp paste sort dirname readlink cat tr bash env sh mkdir; do
        ln -s "$(command -v "$tool")" "$BASE/bin_nodocker/$tool"
    done
    run env PATH="$BASE/bin_nodocker" /usr/bin/bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"docker is not installed"* ]]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

@test "a docker that does not answer stops with 3" {
    printf '#!/usr/bin/env bash\nexit 1\n' > "$BASE/bin/docker"
    run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"docker does not answer"* ]]
}

@test "a scan that cannot complete (the scan itself says so) is 3, not 1" {
    FAKE_SCAN_RC=1 FAKE_SCAN_TEXT='scan-code: the scan could not be completed' run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"RESULT=NOT SCANNED"* ]]
}

@test "a scan that ends with another code is 3" {
    FAKE_SCAN_RC=2 run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 3 ]
}

# 5. the scanner's own files differ from the base
@test "a changed scanner file ends 4 even when the fake scan ends 0" {
    printf 'weaker\n' > "$DEMO/scripts/ci/check-code-exceptions.sh"
    git -C "$DEMO" add scripts/ci/check-code-exceptions.sh
    git -C "$DEMO" commit -q -m "change the checker"
    run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 4 ]
    [[ "$output" == *"RESULT=SCANNER CHANGED"* ]]
    [[ "$output" == *"scanner_diff=scripts/ci/check-code-exceptions.sh"* ]]
    [[ "$output" == *"EXIT=4"* ]]
    # the scan was still run and its result is printed
    [ -e "$FAKE_SCAN_ARGS" ]
}

@test "a new exception file counts as a scanner change; a failing scan stays 1" {
    printf '{"exceptions": [{"x": 1}]}\n' > "$DEMO/.github/code-scan-exceptions.json"
    git -C "$DEMO" add .github/code-scan-exceptions.json
    git -C "$DEMO" commit -q -m "add an exception"
    FAKE_SCAN_RC=1 run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"scanner_diff=.github/code-scan-exceptions.json"* ]]
}

@test "an untracked scanner file counts as a change" {
    printf 'x\n' > "$DEMO/.semgrepignore"
    run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 4 ]
    [[ "$output" == *"scanner_diff=.semgrepignore"* ]]
}

# 6. the registry
@test "an id that is not factory: true is refused with 2" {
    run bash "$LS" plain --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"not a factory project"* ]]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

@test "an id that is not in the registry is refused with 2" {
    run bash "$LS" nosuchproject --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"not in the registry"* ]]
}

@test "the product's own checkout is refused with 2" {
    run bash "$LS" mainco --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"product's own checkout"* ]]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

# 7. wrong usage
@test "wrong usage ends 2: no id, an unknown option, a bad base, a bad pr, two ways of base" {
    run bash "$LS"
    [ "$status" -eq 2 ]
    run bash "$LS" demo --nonsense
    [ "$status" -eq 2 ]
    run bash "$LS" demo --worktree="$DEMO" --base=xyz
    [ "$status" -eq 2 ]
    run bash "$LS" demo --worktree="$DEMO" --pr=0
    [ "$status" -eq 2 ]
    run bash "$LS" demo --worktree="$DEMO" --pr=3 --base="$BASE_SHA"
    [ "$status" -eq 2 ]
    run bash "$LS" demo other
    [ "$status" -eq 2 ]
    run bash "$LS" demo --worktree="$BASE/not-a-directory"
    [ "$status" -eq 2 ]
    run bash "$LS" 'bad id!' --worktree="$DEMO"
    [ "$status" -eq 2 ]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

# the base: three ways
@test "base: with no pull request the merge-base of HEAD and the default branch is used" {
    run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"base_source=merge-base of HEAD and main"* ]]
    # the branch was asked about on GitHub (a read), and nothing was written
    grep -q 'api --method GET repos/o/demo/pulls?head=o:feature&state=open' "$FAKE_GH_LOG"
    ! grep -q -e '--method POST' -e '--method PATCH' -e '--method PUT' -e '--method DELETE' "$FAKE_GH_LOG" || false
}

@test "base: a pull request of the branch gives its base.sha, kept as it is even when stale" {
    git -C "$DEMO" switch -q main
    printf 'newer\n' > "$DEMO/app.txt"
    git -C "$DEMO" add app.txt
    git -C "$DEMO" commit -q -m "main moves on"
    git -C "$DEMO" switch -q feature
    FAKE_GH_MODE=pr FAKE_PR_BASE="$BASE_SHA" run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"base=$BASE_SHA"* ]]
    [[ "$output" == *"base_source=pull.base.sha of pull request 7"* ]]
    [ "$(sed -n 1p "$FAKE_SCAN_ARGS")" = "--base=$BASE_SHA" ]
}

@test "base: --pr reads that pull request's base.sha" {
    FAKE_PR_BASE="$BASE_SHA" run bash "$LS" demo --worktree="$DEMO" --pr=12
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"base_source=pull.base.sha of pull request 12"* ]]
    grep -q 'repos/o/demo/pulls/12' "$FAKE_GH_LOG"
}

@test "base: a failed read of GitHub is 3, not a fall back to another base" {
    FAKE_GH_MODE=fail run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"could not be read from GitHub"* ]]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

@test "base: a pull request base that is not in the tree is 3" {
    FAKE_PR_BASE=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef run bash "$LS" demo --worktree="$DEMO" --pr=5
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"base commit cannot be read"* ]]
}

@test "base: peak-sim without a pull request and without --base stops with 3" {
    run bash "$LS" peak-sim --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"cannot be trusted"* ]]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

@test "base: peak-sim with --base runs" {
    run bash "$LS" peak-sim --worktree="$DEMO" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"base_source=--base"* ]]
}

# a linked work tree
@test "a linked work tree is scanned on a clone of HEAD and the result is the same" {
    git -C "$DEMO" worktree add -q --detach "$BASE/linked" "$HEAD_SHA"
    [ -f "$BASE/linked/.git" ]
    FAKE_SCAN_RC=1 FAKE_FINDINGS=1 run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"clone of the linked work tree at HEAD"* ]]
    [[ "$output" == *"head=$HEAD_SHA"* ]]
    # the scan ran in a clone inside the scan directory, not in the linked tree
    [[ "$(sed -n 2p "$FAKE_SCAN_ARGS")" == "$BASE/scan/run."*"/tree" ]]
}

@test "a linked work tree with an uncommitted change of a tracked file stops with 3" {
    git -C "$DEMO" worktree add -q --detach "$BASE/linked" "$HEAD_SHA"
    printf 'dirty\n' > "$BASE/linked/app.txt"
    run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"uncommitted changes"* ]]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

@test "nothing is written to the tree or to the exception files" {
    before="$(git -C "$DEMO" status --porcelain; git -C "$DEMO" rev-parse HEAD)"
    run bash "$LS" demo --worktree="$DEMO"
    [ "$status" -eq 0 ]
    after="$(git -C "$DEMO" status --porcelain; git -C "$DEMO" rev-parse HEAD)"
    [ "$before" = "$after" ]
}

# the clone this run makes of a linked work tree
# The clone is removed only under <root>/.work/local-scan, so these tests run a copy of the tool from a throw-away root
# with its default scan directory.
own_root() {
    mkdir -p "$BASE/root/scripts/factory"
    cp "$LS" "$BASE/root/scripts/factory/local-scan"
    LS="$BASE/root/scripts/factory/local-scan"
    unset LOCAL_SCAN_TMPDIR
    SCAN="$BASE/root/.work/local-scan"
}
linked_tree() {
    own_root
    git -C "$DEMO" worktree add -q --detach "$BASE/linked" "$HEAD_SHA"
}
run_dir_of_the_run() {
    local d=("$SCAN"/run.*)
    [ "${#d[@]}" -eq 1 ] && printf '%s\n' "${d[0]}"
}
left_line() { [[ "$output" == *"the clone of this run is left in place ($1)"* ]]; }

@test "clone: removed when the scan passes; the log and the key lines stay" {
    linked_tree
    run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    R="$(run_dir_of_the_run)"
    [ -n "$R" ]
    [ ! -e "$R/tree" ]
    grep -q 'Ran 66 rules' "$R/scan.log"
    [[ "$output" == *"log=$R/scan.log"* ]]
    [[ "$output" != *"left in place"* ]]
    [ -f "$BASE/linked/app.txt" ]
    [ -f "$DEMO/app.txt" ]
    [ ! -e "$BASE/calls.log" ]
}

@test "clone: removed when the scan has a finding, and the exit stays 1" {
    linked_tree
    FAKE_SCAN_RC=1 FAKE_FINDINGS=2 run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA" --out="$BASE/whole.log"
    echo "$output"
    [ "$status" -eq 1 ]
    R="$(run_dir_of_the_run)"
    [ -n "$R" ]
    [ ! -e "$R/tree" ]
    grep -q '2 findings' "$BASE/whole.log"
}

@test "clone: removed when the run stops after the clone was made (the checkout fails)" {
    linked_tree
    real_git="$(command -v git)"
    cat > "$BASE/bin/git" <<EOF
#!/usr/bin/env bash
case " \$* " in *" checkout -q --detach "*) exit 1 ;; esac
exec "$real_git" "\$@"
EOF
    chmod +x "$BASE/bin/git"
    run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"HEAD could not be checked out"* ]]
    R="$(run_dir_of_the_run)"
    [ -f "$R/tree.mark" ]
    [ ! -e "$R/tree" ]
    [ ! -e "$FAKE_SCAN_ARGS" ]
}

@test "clone: removed when INT stops the run during the scan" {
    linked_tree
    FAKE_SCAN_HOOK='sleep 20' run timeout --preserve-status -s INT 5 bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 130 ]
    [ -e "$FAKE_SCAN_ARGS" ]
    R="$(run_dir_of_the_run)"
    [ -f "$R/tree.mark" ]
    [ ! -e "$R/tree" ]
}

@test "clone: removed when TERM stops the run during the scan" {
    linked_tree
    FAKE_SCAN_HOOK='sleep 20' run timeout --preserve-status -s TERM 5 bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 143 ]
    [ -e "$FAKE_SCAN_ARGS" ]
    R="$(run_dir_of_the_run)"
    [ -f "$R/tree.mark" ]
    [ ! -e "$R/tree" ]
}

@test "clone: the work tree that was given is never removed, even with a tree in the run directory" {
    own_root
    FAKE_SCAN_HOOK='mkdir -p "$run_dir/tree/.git"; : > "$run_dir/tree.mark"' run bash "$LS" demo --worktree="$DEMO"
    echo "$output"
    [ "$status" -eq 0 ]
    [ -f "$DEMO/app.txt" ]
    [ -d "$DEMO/.git" ]
    [ -d "$(run_dir_of_the_run)/tree/.git" ]
    [[ "$output" != *"left in place"* ]]
}

@test "clone: the trees of earlier runs are not touched" {
    linked_tree
    mkdir -p "$SCAN/run.OLD123/tree/.git"
    printf 'old\n' > "$SCAN/run.OLD123/tree/keep.txt"
    run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    [ "$status" -eq 0 ]
    [ -f "$SCAN/run.OLD123/tree/keep.txt" ]
    [ "$(ls -d "$SCAN"/run.*/tree | wc -l)" -eq 1 ]
}

@test "clone: --keep-tree keeps it" {
    linked_tree
    run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA" --keep-tree
    echo "$output"
    [ "$status" -eq 0 ]
    [ -f "$(run_dir_of_the_run)/tree/app.txt" ]
    [[ "$output" != *"left in place"* ]]
}

@test "clone: the output and the exit are the same with and without the removal" {
    linked_tree
    FAKE_SCAN_RC=1 FAKE_FINDINGS=1 run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA" --out="$BASE/a.log" --keep-tree
    kept_status="$status"
    kept="$output"
    FAKE_SCAN_RC=1 FAKE_FINDINGS=1 run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA" --out="$BASE/a.log"
    [ "$status" -eq "$kept_status" ]
    [ "$output" = "$kept" ]
}

@test "clone: a tree that became a symlink is left, and what it points at is not touched" {
    linked_tree
    mkdir -p "$BASE/outside/.git"
    printf 'mine\n' > "$BASE/outside/file.txt"
    export OUTSIDE="$BASE/outside"
    FAKE_SCAN_HOOK='mv "$run_dir/tree" "$run_dir/moved"; ln -s "$OUTSIDE" "$run_dir/tree"' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "it is a symlink"
    [ -L "$(run_dir_of_the_run)/tree" ]
    [ -f "$BASE/outside/file.txt" ]
}

@test "clone: a tree whose real path is outside the scan directory is left" {
    linked_tree
    export AWAY="$BASE/away"
    FAKE_SCAN_HOOK='mv "$run_dir" "$AWAY"; ln -s "$AWAY" "$run_dir"' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "its real path is not .work/local-scan/run.XXXXXX/tree of this run"
    [ -f "$BASE/away/tree/app.txt" ]
}

@test "clone: a tree without the mark of this run is left" {
    linked_tree
    FAKE_SCAN_HOOK='echo other > "$run_dir/tree.mark"' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "the mark of this run is not there"
    [ -f "$(run_dir_of_the_run)/tree/app.txt" ]
}

@test "clone: a tree whose .git is not a directory is left" {
    linked_tree
    FAKE_SCAN_HOOK='mv .git ../git-moved; echo "gitdir: ../git-moved" > .git' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "its .git is not a directory"
    [ -f "$(run_dir_of_the_run)/tree/app.txt" ]
}

@test "clone: a removal that fails says so and does not change the result" {
    linked_tree
    FAKE_SCAN_HOOK='mkdir locked; echo x > locked/file; chmod 500 locked' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"RESULT=PASSED"* ]]
    [[ "$output" == *"EXIT=0"* ]]
    left_line "it could not be removed; part of it may be gone"
    [ -f "$(run_dir_of_the_run)/tree/locked/file" ]
}

@test "clone: _keep in the run directory keeps it" {
    linked_tree
    FAKE_SCAN_HOOK=': > "$run_dir/_keep"' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "_keep is in the run directory"
    [ -f "$(run_dir_of_the_run)/tree/app.txt" ]
}

@test "clone: _keep in the clone keeps it" {
    linked_tree
    FAKE_SCAN_HOOK=': > _keep' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "_keep is in the clone"
    [ -f "$(run_dir_of_the_run)/tree/app.txt" ]
}

@test "clone: a scan directory that is not .work/local-scan keeps its clone" {
    linked_tree
    LOCAL_SCAN_TMPDIR="$BASE/elsewhere" run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "its real path is not .work/local-scan/run.XXXXXX/tree of this run"
    [ "$(ls -d "$BASE"/elsewhere/run.*/tree | wc -l)" -eq 1 ]
}

@test "clone: a .work/local-scan that is a symlink is not followed" {
    linked_tree
    mkdir -p "$BASE/root/.work" "$BASE/far"
    ln -s "$BASE/far" "$SCAN"
    run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "its real path is not .work/local-scan/run.XXXXXX/tree of this run"
    [ "$(ls -d "$BASE"/far/run.*/tree | wc -l)" -eq 1 ]
}

@test "clone: a tree replaced by another directory is left" {
    linked_tree
    FAKE_SCAN_HOOK='mv "$run_dir/tree" "$run_dir/moved"; mkdir -p "$run_dir/tree/.git"; echo mine > "$run_dir/tree/file.txt"' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "it is not the directory this run made"
    R="$(run_dir_of_the_run)"
    [ -f "$R/tree/file.txt" ]
    [ -d "$R/tree/.git" ]
}

@test "clone: nothing is left when the clone itself fails" {
    linked_tree
    real_git="$(command -v git)"
    cat > "$BASE/bin/git" <<EOF
#!/usr/bin/env bash
case " \$* " in *" clone "*) exit 1 ;; esac
exec "$real_git" "\$@"
EOF
    chmod +x "$BASE/bin/git"
    run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"a clone of the linked work tree could not be made"* ]]
    [[ "$output" != *"left in place"* ]]
    R="$(run_dir_of_the_run)"
    [ -f "$R/tree.mark" ]
    [ ! -e "$R/tree" ]
}

@test "clone: removed when HUP stops the run during the scan" {
    linked_tree
    FAKE_SCAN_HOOK='sleep 20' run timeout --preserve-status -s HUP 5 bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 129 ]
    [ -e "$FAKE_SCAN_ARGS" ]
    R="$(run_dir_of_the_run)"
    [ -f "$R/tree.mark" ]
    [ ! -e "$R/tree" ]
}

@test "clone: a dangling _keep link keeps it" {
    linked_tree
    FAKE_SCAN_HOOK='ln -s /nonexistent/keep "$run_dir/_keep"' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "_keep is in the run directory"
    R="$(run_dir_of_the_run)"
    [ -f "$R/tree/app.txt" ]
    mv "$R" "$BASE/first_run"
    FAKE_SCAN_HOOK='ln -s /nonexistent/keep _keep' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "_keep is in the clone"
    [ -f "$(run_dir_of_the_run)/tree/app.txt" ]
}

@test "clone: a tree whose .git is a symlink is left" {
    linked_tree
    FAKE_SCAN_HOOK='mv .git ../git-moved; ln -s ../git-moved .git' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    left_line "its .git is not a directory"
    R="$(run_dir_of_the_run)"
    [ -L "$R/tree/.git" ]
    [ -f "$R/tree/app.txt" ]
}

@test "clone: a tree that is already gone is not reported" {
    linked_tree
    FAKE_SCAN_HOOK='mv "$run_dir/tree" "$run_dir/moved"' run bash "$LS" demo --worktree="$BASE/linked" --base="$BASE_SHA"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" != *"left in place"* ]]
}
