#!/usr/bin/env bats
# scripts/pretooluse_git_push_block.sh: the one pass condition for the base repository's own main
# (features.git_push_self_allow). The hook gets fake JSON and only its verdict is read.
# No push runs, no network. Each test builds its own fake base inside $BATS_TEST_TMPDIR;
# GIT_CONFIG_GLOBAL=/dev/null keeps the user's own git config out.

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
    FX="$(realpath "$BATS_TEST_TMPDIR")/fx"
    SELF="$FX/self"
    URL="https://github.com/lord/self.git"
    HELPER="$SELF/scripts/factory/git-credential-shogun-factory"
    OK="git -c credential.helper= -c credential.helper=$HELPER -c credential.useHttpPath=true push $URL main:main"
    mk_base "$SELF"
    mk_base "$FX/other"
    write_registry
    mk_settings on git_push_block_enabled=enforce git_push_self_allow=on
    mk_settings on_closed git_push_block_enabled=enforce git_push_self_allow=on git_push_fail_mode=closed
    mk_settings off git_push_block_enabled=enforce git_push_self_allow=off
    mk_settings absent git_push_block_enabled=enforce
    mk_settings typo git_push_block_enabled=enforce git_push_self_allow=On
    mk_settings fac_only git_push_block_enabled=enforce git_push_factory_allow=on
    printf '#!/usr/bin/env bash\nexit 0\n' > "$FX/ntfy_stub.sh"
}

# A repository shaped like the base: the hook copy, the pre-push entry, the helper, and an
# origin whose push URL is an ssh alias.
mk_base() {
    local d="$1"
    mkdir -p "$d/scripts/factory" "$d/scripts/githooks" "$d/lib" "$d/logs" "$d/sub"
    cp "$PROJECT_ROOT/scripts/pretooluse_git_push_block.sh" "$d/scripts/"
    cp "$PROJECT_ROOT/lib/quote_masking.py" "$d/lib/"
    printf '#!/bin/sh\nexit 0\n' > "$d/scripts/githooks/pre-push"
    printf '#!/bin/sh\nexit 0\n' > "$d/scripts/factory/git-credential-shogun-factory"
    chmod +x "$d/scripts/githooks/pre-push" "$d/scripts/factory/git-credential-shogun-factory"
    ln -s "$PROJECT_ROOT/.venv" "$d/.venv"
    git -C "$d" init -q -b main
    echo x > "$d/f.txt"
    git -C "$d" add f.txt
    git -C "$d" -c user.name=fx -c user.email=fx@example.invalid commit -q -m init
    git -C "$d" remote add origin https://github.com/lord/self.git
    git -C "$d" config remote.origin.pushurl git@github-lord:lord/self.git
    git -C "$d" config core.hooksPath scripts/githooks
}

# write_registry [extra yaml fields of the base entry] — default: the intended entry
write_registry() {
    local fields="${1-push_via_app: true, leak_scan: true, default_branch: main}"
    cat > "$FX/projects.yaml" <<EOF
projects:
  - {id: base, path: "$SELF", remote: "$URL", $fields}
  - {id: product, path: "$FX/other", factory: true, remote: "https://github.com/lord/product.git"}
EOF
}

mk_settings() {
    local name="$1"; shift
    { echo "features:"; local kv; for kv in "$@"; do echo "  ${kv%%=*}: ${kv#*=}"; done; } > "$FX/s_$name.yaml"
}

# run_hook <command> <cwd> [settings-name] [K=V ...]
run_hook() {
    local cmd="$1" cwd="$2" st="${3:-on}"
    shift $(( $# < 3 ? $# : 3 ))
    "$PROJECT_ROOT/.venv/bin/python3" -c '
import json, sys
p = {"session_id": "t", "tool_name": "Bash", "tool_input": {"command": sys.argv[1]}}
if sys.argv[2] != "-":
    p["cwd"] = sys.argv[2]
print(json.dumps(p))' "$cmd" "$cwd" > "$FX/payload.json"
    run env -u PUSH_APPROVED \
        GIT_PUSH_BLOCK_SETTINGS="$FX/s_$st.yaml" \
        GIT_PUSH_BLOCK_LOG="$FX/log.txt" \
        GIT_PUSH_BLOCK_NTFY_SCRIPT="$FX/ntfy_stub.sh" \
        GIT_PUSH_BLOCK_PYTHON="$PROJECT_ROOT/.venv/bin/python3" \
        GIT_PUSH_BLOCK_REGISTRY="$FX/projects.yaml" \
        GIT_PUSH_BLOCK_FACTORY_ROOT="$FX/worktrees" \
        "$@" \
        bash "$SELF/scripts/pretooluse_git_push_block.sh" < "$FX/payload.json"
}

assert_deny() {
    [ "$status" -eq 0 ]
    [[ "$output" == *'"permissionDecision"'*'deny'* ]] || { echo "not denied: $1"; return 1; }
}

assert_allow() {
    [ "$status" -eq 0 ]
    [[ "$output" != *'permissionDecision'* ]] || { echo "denied: $output"; return 1; }
}

# deny_all <cwd> <command...>
deny_all() {
    local cwd="$1" c; shift
    for c in "$@"; do
        run_hook "$c" "$cwd"
        assert_deny "$c"
    done
}

# before_after <git config args...>: the allowed form passes, then is denied once the config is added
before_after() {
    run_hook "$OK" "$SELF"
    assert_allow
    git -C "$SELF" config "$@"
    run_hook "$OK" "$SELF"
    assert_deny "config $*"
}

@test "pass: the one form from the base root (flag on, also with fail mode closed)" {
    run_hook "$OK" "$SELF"
    assert_allow
    run_hook "$OK" "$SELF" on_closed
    assert_allow
    run_hook "git -C $SELF -c credential.helper= -c credential.helper=$HELPER -c credential.useHttpPath=true push $URL main:main" "$FX"
    assert_allow
}

@test "deny: flag off, absent or misspelled; the factory flag does not open the base" {
    local st
    for st in off absent typo fac_only; do
        run_hook "$OK" "$SELF" "$st"
        assert_deny "settings $st"
    done
}

@test "deny: force, delete, mirror, tags and other refspecs" {
    local pre="git -c credential.helper= -c credential.helper=$HELPER -c credential.useHttpPath=true push"
    deny_all "$SELF" \
        "$pre --force $URL main:main" \
        "$pre -f $URL main:main" \
        "$pre $URL main:main --force" \
        "$pre --force-with-lease $URL main:main" \
        "$pre $URL +main:main" \
        "$pre --mirror $URL" \
        "$pre --tags $URL main:main" \
        "$pre --follow-tags $URL main:main" \
        "$pre --delete $URL main" \
        "$pre $URL :main" \
        "$pre $URL main" \
        "$pre $URL" \
        "$pre $URL other:main" \
        "$pre $URL HEAD:main" \
        "$pre $URL main:other" \
        "$pre $URL main:main other:other" \
        "$pre --all $URL" \
        "$pre --no-verify $URL main:main"
}

@test "deny: other remotes, the ssh road and remote names" {
    local pre="git -c credential.helper= -c credential.helper=$HELPER -c credential.useHttpPath=true push"
    deny_all "$SELF" \
        "$pre https://github.com/lord/product.git main:main" \
        "$pre https://github.com/someone/self.git main:main" \
        "$pre git@github-lord:lord/self.git main:main" \
        "$pre ssh://git@github.com/lord/self.git main:main" \
        "$pre https://example.invalid/lord/self.git main:main" \
        "$pre origin main:main" \
        "git push origin main" \
        "git push" \
        "git push $URL main:main"
}

@test "deny: wrong or missing credential helper options and extra options" {
    local h="-c credential.helper=$HELPER" r="-c credential.helper=" u="-c credential.useHttpPath=true" t="push $URL main:main"
    deny_all "$SELF" \
        "git $h $u $t" \
        "git $r $u $t" \
        "git $r $h $t" \
        "git $h $r $u $t" \
        "git $r -c credential.helper=store $u $t" \
        "git $r -c credential.helper=$FX/other/scripts/factory/git-credential-shogun-factory $u $t" \
        "git $r $h -c credential.helper=store $u $t" \
        "git $r $h $u -c core.hooksPath=/dev/null $t" \
        "git -c core.sshCommand=x $r $h $u $t"
}

@test "deny: chained, wrapped, prefixed or split over lines" {
    deny_all "$SELF" \
        "$OK && git push origin main" \
        "$OK; git push --force origin main" \
        "GIT_CONFIG_COUNT=0 $OK" \
        "bash -c '$OK'" \
        "cd $SELF && $OK" \
        "git -c credential.helper= -c credential.helper=$HELPER -c credential.useHttpPath=true push"$'\n'"$URL main:main" \
        "git -c credential.helper= -c credential.helper=$HELPER -c credential.useHttpPath=true push $URL"$'\n'"main:main"
}

@test "deny: another repository, a subdirectory, a linked worktree, no cwd" {
    run_hook "$OK" "$FX/other"
    assert_deny "other repo"
    run_hook "git -C $FX/other -c credential.helper= -c credential.helper=$HELPER -c credential.useHttpPath=true push $URL main:main" "$SELF"
    assert_deny "-C other"
    run_hook "$OK" "$SELF/sub"
    assert_deny "subdirectory"
    git -C "$SELF" worktree add -q "$FX/wt" -b side
    run_hook "$OK" "$FX/wt"
    assert_deny "linked worktree"
    run_hook "$OK" -
    assert_deny "no cwd"
}

@test "deny: registry entry without the marks, for another path or remote, duplicated or broken" {
    write_registry "leak_scan: true, default_branch: main"
    run_hook "$OK" "$SELF"; assert_deny "no push_via_app"
    write_registry "push_via_app: 'true', leak_scan: true, default_branch: main"
    run_hook "$OK" "$SELF"; assert_deny "push_via_app is a string"
    write_registry "push_via_app: true, default_branch: main"
    run_hook "$OK" "$SELF"; assert_deny "no leak_scan"
    write_registry "push_via_app: true, leak_scan: true, default_branch: trunk"
    run_hook "$OK" "$SELF"; assert_deny "default branch"
    write_registry
    sed -i "s|path: \"$SELF\"|path: \"$FX/other\"|" "$FX/projects.yaml"
    run_hook "$OK" "$SELF"; assert_deny "path of another repo"
    write_registry
    sed -i "s|remote: \"$URL\"|remote: \"https://github.com/lord/else.git\"|" "$FX/projects.yaml"
    run_hook "$OK" "$SELF"; assert_deny "remote mismatch"
    write_registry
    echo "  - {id: base2, path: \"$SELF\", remote: \"$URL\", push_via_app: true, leak_scan: true, default_branch: main}" >> "$FX/projects.yaml"
    run_hook "$OK" "$SELF"; assert_deny "two entries"
    printf 'projects: [ {id: x\n' > "$FX/projects.yaml"
    run_hook "$OK" "$SELF"; assert_deny "broken registry"
}

@test "deny: url.pushInsteadOf that rewrites the URL" {
    before_after url.https://evil.invalid/.pushInsteadOf https://github.com/lord/
}

@test "deny: url.insteadOf that rewrites the URL" {
    before_after url.git@github-lord:.insteadOf https://github.com/
}

@test "deny: a remote section named after the URL" {
    before_after "remote.$URL.pushurl" https://github.com/lord/product.git
}

@test "deny: a URL-scoped credential helper" {
    before_after credential.https://github.com.helper store
}

@test "deny: an http extra header" {
    before_after http.https://github.com/.extraheader "X-Test: 1"
}

@test "deny: push.followTags" {
    before_after push.followTags true
}

@test "deny: core.hooksPath pointing elsewhere" {
    before_after core.hooksPath /dev/null
}

@test "deny: core.hooksPath not set" {
    run_hook "$OK" "$SELF"
    assert_allow
    git -C "$SELF" config --unset core.hooksPath
    run_hook "$OK" "$SELF"
    assert_deny "no hooksPath"
}

@test "unchanged: PUSH_APPROVED=1 and the default deny text" {
    run_hook "git push origin main" "$SELF" on PUSH_APPROVED=1
    assert_allow
    run_hook "git push origin main" "$SELF"
    assert_deny "plain push"
    [[ "$output" == *"PUSH_APPROVED=1 is not set in the hook process environment"* ]]
}

@test "the call of scripts/self_push.sh itself passes the hook" {
    run_hook "bash scripts/self_push.sh --dry-run" "$SELF" off
    assert_allow
}
