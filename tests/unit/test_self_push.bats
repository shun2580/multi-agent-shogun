#!/usr/bin/env bats
# scripts/self_push.sh against a fake base repository.
#   remote : a bare repository served over http on 127.0.0.1 (the credential helper fixture
#            server; reads are anonymous as for a public repository, pushes need the token)
#   token  : the real credential helper with the fake token issuer
#   ntfy   : a stub in the fake base that writes each message to a file
#   words  : a fake word list and a fake secrets file under a fake HOME
# Nothing talks to GitHub or ntfy, and the user's own git config and word list are not used.

setup_file() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    export PROJECT_ROOT
    export FIX="$PROJECT_ROOT/tests/factory/credential_helper_fixtures"
    export SRV="$BATS_FILE_TMPDIR/srv"
    mkdir -p "$SRV/root"
    cat > "$SRV/server.py" <<'EOF'
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv.pop(1))
import fake_git_http as f

class PublicReads(f.Handler):
    def _auth_state(self):
        if not self.headers.get("Authorization") and "git-upload-pack" in self.path:
            return "ok"
        return super()._auth_state()

f.Handler = PublicReads
f.main()
EOF
    python3 -B "$SRV/server.py" "$FIX" --root "$SRV/root" --port-file "$SRV/port" --log "$SRV/server.log" \
        --lifetime 600 > "$SRV/server.out" 2>&1 3>&- &
    local i
    for i in $(seq 1 100); do [ -s "$SRV/port" ] && break; sleep 0.1; done
    [ -s "$SRV/port" ]
}

teardown_file() {
    # the server is stopped through its own door (no signals)
    [ -s "$SRV/port" ] && curl -s --max-time 3 "http://127.0.0.1:$(cat "$SRV/port")/__quit" >/dev/null 2>&1
    true
}

setup() {
    T="$(realpath "$BATS_TEST_TMPDIR")"
    BASE="$T/base"
    NAME="base$BATS_SUITE_TEST_NUMBER"
    BARE="$SRV/root/lord/$NAME.git"
    URL="http://127.0.0.1:$(cat "$SRV/port")/lord/$NAME.git"

    export HOME="$T/fakehomezz" USER=fakeuserzz LOGNAME=fakeuserzz
    export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
    mkdir -p "$HOME/.config/multi-agent-shogun"
    printf 'zzforbiddenword\n' > "$HOME/.config/multi-agent-shogun/leak_words.txt"
    printf 'FAKE_KEY=zzfakesecretvalue123\n' > "$HOME/.config/multi-agent-shogun/secrets.env"
    printf '[user]\n\tname = fx\n\temail = fx@example.invalid\n' > "$HOME/.gitconfig"

    export SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$FIX/fake-issue-token" FAKE_ISSUE_DIR="$T/issue"
    export NTFY_OUT="$T/ntfy"
    mkdir -p "$NTFY_OUT" "$FAKE_ISSUE_DIR"

    mk_fake_base
}

mk_fake_base() {
    mkdir -p "$BASE/scripts/factory" "$BASE/scripts/githooks/common" "$BASE/config"
    local f
    for f in scripts/self_push.sh scripts/factory/git-credential-shogun-factory scripts/githooks/pre-push \
             scripts/githooks/common/pre-push scripts/githooks/common/leak_gate.py; do
        cp -p "$PROJECT_ROOT/$f" "$BASE/$f"
    done
    cat > "$BASE/scripts/ntfy.sh" <<'EOF'
#!/usr/bin/env bash
n=$(find "$NTFY_OUT" -name '*.msg' | wc -l)
printf '%s' "$1" > "$NTFY_OUT/$(printf '%03d' $((n + 1))).msg"
pwd > "$NTFY_OUT/cwd"
[ ! -e "$NTFY_OUT/fail" ]
EOF
    ln -s "$PROJECT_ROOT/.venv" "$BASE/.venv"
    printf '/config/\n/.venv\n' > "$BASE/.gitignore"
    set_flag on
    write_registry
    git -C "$BASE" init -q -b main
    git -C "$BASE" add .gitignore scripts
    git -C "$BASE" commit -q -m "seed"
    git init -q --bare -b main "$BARE"
    git -C "$BARE" config http.receivepack true
    git -C "$BASE" push -q "$BARE" main:main
    git -C "$BASE" remote add origin "$URL"
    git -C "$BASE" config remote.origin.pushurl git@github-lord:lord/base.git
    git -C "$BASE" update-ref refs/remotes/origin/main main
    git -C "$BASE" config core.hooksPath scripts/githooks
    SEED="$(git -C "$BASE" rev-parse main)"
}

set_flag() {
    printf 'features:\n  git_push_self_allow: %s\n' "$1" > "$BASE/config/settings.yaml"
}

write_registry() {
    local fields="${1-push_via_app: true, leak_scan: true}"
    printf 'projects:\n  - {id: base, path: "%s", remote: "%s", default_branch: main, %s}\n' \
        "$BASE" "$URL" "$fields" > "$BASE/config/projects.yaml"
}

add_commit() { # title [file-content]
    echo "${2:-$1}" >> "$BASE/work.txt"
    git -C "$BASE" add work.txt
    git -C "$BASE" commit -q -m "$1"
}

self_push() { run bash "$BASE/scripts/self_push.sh" "$@"; }

remote_tip() { git -C "$BARE" rev-parse main; }
local_tip() { git -C "$BASE" rev-parse main; }
tracking_tip() { git -C "$BASE" rev-parse refs/remotes/origin/main; }
notices() { find "$NTFY_OUT" -name '*.msg' | wc -l; }
issued() { if [ -f "$FAKE_ISSUE_DIR/calls.log" ]; then wc -l < "$FAKE_ISSUE_DIR/calls.log"; else echo 0; fi; }
short() { git -C "$BASE" rev-parse --short=10 "$1"; }

assert_nothing_sent() {
    [ "$(remote_tip)" = "$SEED" ]
    [ "$(notices)" -eq 0 ]
    [ "$(issued)" -eq 0 ]
}

@test "fast-forward: pushes with an issued token and notifies the commit list" {
    add_commit "feat: add first thing"
    add_commit "fix: correct second thing"
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
    [ "$(tracking_tip)" = "$(local_tip)" ]
    [ "$(cat "$FAKE_ISSUE_DIR/calls.log")" = "project=base profile=git" ]
    [ "$(notices)" -eq 1 ]
    local msg; msg="$(cat "$NTFY_OUT/001.msg")"
    [[ "$msg" == "multi-agent-shogun: pushed 2 commits to main ($(short "$SEED")..$(short main))"* ]]
    [[ "$msg" == *"$(short main~1) feat: add first thing"*"$(short main) fix: correct second thing"* ]]
    [ "$(cat "$NTFY_OUT/cwd")" = "$BASE" ]
    # the token is in neither the output nor the notice
    [ -s "$FAKE_ISSUE_DIR/secret/issued.txt" ]
    printf '%s\n' "$output" > "$T/output.txt"
    run grep -lF -f "$FAKE_ISSUE_DIR/secret/issued.txt" "$T/output.txt" "$NTFY_OUT"/*.msg
    [ "$status" -eq 1 ]
    # .git/config keeps the ssh push URL and gets no credential helper
    [ "$(git -C "$BASE" config remote.origin.pushurl)" = "git@github-lord:lord/base.git" ]
    run git -C "$BASE" config --local --get-all credential.helper
    [ "$status" -eq 1 ]
}

@test "dry run: prints the list and verdicts, pushes nothing, sends nothing, writes nothing" {
    add_commit "feat: add first thing"
    touch "$T/marker"
    sleep 0.1
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"commits to push (oldest first): 1"*"feat: add first thing"* ]]
    [[ "$output" == *"check: ok — leak gate passed on 1 commits"* ]]
    [[ "$output" == *"dry-run: a real run would push 1 commits"* ]]
    assert_nothing_sent
    [ "$(tracking_tip)" = "$SEED" ]
    [ -z "$(find "$BASE" "$BARE" -newer "$T/marker" -print)" ]
}

@test "flag off: a real run is refused before anything; a dry run says so and still lists" {
    add_commit "feat: add first thing"
    set_flag off
    self_push
    [ "$status" -eq 1 ]
    [[ "$output" == *"git_push_self_allow is not 'on'"* ]]
    [[ "$output" != *"commits to push"* ]]
    assert_nothing_sent
    self_push --dry-run
    [ "$status" -eq 1 ]
    [[ "$output" == *"check: NG"*"git_push_self_allow"*"commits to push (oldest first): 1"* ]]
    [[ "$output" == *"would be refused"* ]]
    : > "$BASE/config/settings.yaml"
    self_push
    [ "$status" -eq 1 ]
    assert_nothing_sent
}

@test "not a fast-forward: the remote holds an unknown commit" {
    add_commit "feat: add first thing"
    git clone -q "$BARE" "$T/else"
    git -C "$T/else" commit -q --allow-empty -m "chore: pushed from elsewhere"
    git -C "$T/else" push -q origin main
    local other; other="$(remote_tip)"
    self_push
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not a fast-forward"* ]]
    [ "$(remote_tip)" = "$other" ]
    [ "$(notices)" -eq 0 ]
    [ "$(issued)" -eq 0 ]
}

@test "not a fast-forward: the histories diverged and both commits are known" {
    add_commit "feat: add first thing"
    git clone -q "$BARE" "$T/else"
    git -C "$T/else" commit -q --allow-empty -m "chore: pushed from elsewhere"
    git -C "$T/else" push -q origin main
    git -C "$BASE" fetch -q "$BARE" main
    local other; other="$(remote_tip)"
    self_push
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a fast-forward of the remote main"* ]]
    [ "$(remote_tip)" = "$other" ]
    [ "$(notices)" -eq 0 ]
}

@test "leak gate hit: stops without pushing or notifying, and does not print the word" {
    add_commit "feat: add first thing" "here is zzforbiddenword in a file"
    self_push
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the leak gate blocked the push"* ]]
    [[ "$output" == *"internal-word"* ]]
    [[ "$output" != *"zzforbiddenword"* ]]
    assert_nothing_sent
    self_push --dry-run
    [ "$status" -eq 1 ]
    [[ "$output" == *"check: NG — the leak gate blocked"* ]]
    assert_nothing_sent
}

@test "leak gate: a home path and the listed fake tokens do not stop the push of the base" {
    mkdir -p "$BASE/tests/factory"
    cp "$PROJECT_ROOT/tests/factory/issue_token.bats" "$PROJECT_ROOT/tests/factory/issue_token_fake_api.py" "$BASE/tests/factory/"
    git -C "$BASE" add tests
    git -C "$BASE" commit -q -m "test: add token tests"
    add_commit "docs: add a path" "cd $HOME/projects/x as fakeuserzz"
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"check: ok — leak gate passed on 2 commits"* ]]
    assert_nothing_sent
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
    [ "$(notices)" -eq 1 ]
}

@test "leak gate: a words file that cannot be read stops the push" {
    add_commit "feat: add first thing"
    mv "$HOME/.config/multi-agent-shogun/leak_words.txt" "$T/moved_words"
    SHOGUN_LEAK_WORDS_FILE="$T/moved_words" self_push
    [ "$status" -eq 1 ]
    assert_nothing_sent
}

@test "secret value in a commit: the pre-push hook stops the push and nothing is notified" {
    add_commit "feat: add first thing" "value zzfakesecretvalue123"
    self_push
    echo "$output"
    [ "$status" -eq 3 ]
    [[ "$output" == *"git push failed"* ]]
    [[ "$output" != *"zzfakesecretvalue123"* ]]
    [[ "$output" == *"FAKE_KEY"* ]]
    [ "$(remote_tip)" = "$SEED" ]
    [ "$(notices)" -eq 0 ]
}

@test "remote rejects the push: exit 3 and nothing is notified" {
    add_commit "feat: add first thing"
    printf '#!/bin/sh\nexit 1\n' > "$BARE/hooks/pre-receive"
    chmod +x "$BARE/hooks/pre-receive"
    self_push
    [ "$status" -eq 3 ]
    [ "$(remote_tip)" = "$SEED" ]
    [ "$(notices)" -eq 0 ]
    [ "$(tracking_tip)" = "$SEED" ]
}

@test "token issue fails: exit 3 and nothing is pushed" {
    add_commit "feat: add first thing"
    FAKE_ISSUE_MODE=fail self_push
    [ "$status" -eq 3 ]
    [ "$(remote_tip)" = "$SEED" ]
    [ "$(notices)" -eq 0 ]
}

@test "notice fails after a good push: exit 4 and says not to push again" {
    add_commit "feat: add first thing"
    touch "$NTFY_OUT/fail"
    self_push
    [ "$status" -eq 4 ]
    [[ "$output" == *"do NOT push again"* ]]
    [ "$(remote_tip)" = "$(local_tip)" ]
}

@test "nothing to push: exit 0, no token, no notice" {
    self_push
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to push"* ]]
    assert_nothing_sent
}

@test "main moves during the push: the notice lists what was really pushed" {
    add_commit "feat: add first thing"
    cat > "$T/late-issuer" <<EOF
#!/usr/bin/env bash
git -C "$BASE" commit -q --allow-empty -m "docs: slip in during the push"
exec "$FIX/fake-issue-token" "\$@"
EOF
    chmod +x "$T/late-issuer"
    SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$T/late-issuer" self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
    [[ "$(cat "$NTFY_OUT/001.msg")" == *"pushed 2 commits"*"docs: slip in during the push"* ]]
}

@test "long list: split into numbered messages under the size limit, the rest counted" {
    local i long
    long="$(printf 'x%.0s' $(seq 1 150))"
    for i in $(seq 1 170); do git -C "$BASE" commit -q --allow-empty -m "chore: item $i $long"; done
    self_push
    [ "$status" -eq 0 ]
    [ "$(notices)" -eq 5 ]
    local f
    for f in "$NTFY_OUT"/*.msg; do [ "$(wc -c < "$f")" -le 3500 ]; done
    [[ "$(head -1 "$NTFY_OUT/001.msg")" == *"pushed 170 commits"*"[1/5]" ]]
    [[ "$(cat "$NTFY_OUT/001.msg")" == *"chore: item 1 x"* ]]
    # titles are cut at 100 characters
    [ "$(sed -n 2p "$NTFY_OUT/001.msg" | awk '{ sub(/^[^ ]+ /, ""); print length($0) }')" -eq 100 ]
    local listed more
    listed="$(cat "$NTFY_OUT"/*.msg | sed 's/multi-agent-shogun:/\nmulti-agent-shogun:/g' | grep -c '^[0-9a-f]\{10\} chore: item')"
    more="$(grep -ho 'and [0-9]* more' "$NTFY_OUT/005.msg" | awk '{print $2}')"
    [ "$((listed + more))" -eq 170 ]
}

@test "a list that fits in two messages arrives complete" {
    local i
    for i in $(seq 1 80); do git -C "$BASE" commit -q --allow-empty -m "chore: item number $i of the pending work"; done
    self_push
    [ "$status" -eq 0 ]
    [ "$(notices)" -ge 2 ]
    for i in 1 40 80; do grep -hq "chore: item number $i of" "$NTFY_OUT"/*.msg; done
    ! grep -q "more: git log" "$NTFY_OUT"/*.msg
}

@test "registry without the marks is refused" {
    add_commit "feat: add first thing"
    write_registry "leak_scan: true"
    self_push
    [ "$status" -eq 1 ]
    [[ "$output" == *"push_via_app"* ]]
    write_registry "push_via_app: true"
    self_push
    [ "$status" -eq 1 ]
    [[ "$output" == *"leak_scan"* ]]
    assert_nothing_sent
}

@test "git config that redirects the push or skips the checks is refused" {
    add_commit "feat: add first thing"
    local kv
    for kv in "url.http://127.0.0.1:1/.pushInsteadOf=http://127.0.0.1:" \
              "credential.http://127.0.0.1.helper=store" \
              "push.followTags=true" \
              "core.hooksPath=/dev/null"; do
        cp "$BASE/.git/config" "$T/config.bak"
        git -C "$BASE" config "${kv%%=*}" "${kv#*=}"
        self_push
        echo "$kv: $output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"would change the push"* || "$output" == *"core.hooksPath is not scripts/githooks"* ]]
        cp "$T/config.bak" "$BASE/.git/config"
    done
    assert_nothing_sent
}

@test "a linked worktree of the base is refused" {
    add_commit "feat: add first thing"
    git -C "$BASE" worktree add -q "$T/wt" -b side
    mkdir -p "$T/wt/config"
    cp "$BASE/config/settings.yaml" "$T/wt/config/"
    sed "s|path: \"$BASE\"|path: \"$T/wt\"|" "$BASE/config/projects.yaml" > "$T/wt/config/projects.yaml"
    run bash "$T/wt/scripts/self_push.sh"
    [ "$status" -eq 1 ]
    [[ "$output" == *"linked worktree"* ]]
    assert_nothing_sent
}

@test "wrong arguments: exit 2" {
    self_push --force
    [ "$status" -eq 2 ]
    self_push --dry-run extra
    [ "$status" -eq 2 ]
    assert_nothing_sent
}

@test "the push command in the script is the form the hook allows" {
    /usr/bin/grep -qF 'git -C "$ROOT" -c credential.helper= -c "credential.helper=$HELPER" -c credential.useHttpPath=true \' \
        "$PROJECT_ROOT/scripts/self_push.sh"
    /usr/bin/grep -qF 'push "$URL" main:main' "$PROJECT_ROOT/scripts/self_push.sh"
}
