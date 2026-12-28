#!/usr/bin/env bats
# scripts/self_push.sh against a fake base repository.
#   remote : a bare repository served over http on 127.0.0.1 (the credential helper fixture
#            server; reads are anonymous as for a public repository, pushes need the token)
#   token  : the real credential helper with the fake token issuer
#   ntfy   : a stub in the fake base that writes each message to a file
#   words  : a fake word list and a fake secrets file under a fake HOME
#   guards : a small guard list written into the fake base (one test reads the repository's own)
#   cmds   : a small cmd list (queue/) written into the fake base, for the improvement trailer check
#   records: the real record checker is copied into the fake base; records are written by the tests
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

    # the required arguments of a normal call, and the notice's first line that follows from them
    REQ=(--cmd=cmd_900 --purpose="テストの目的")
    HEAD_LINE="本陣に反映: cmd_900(テストの目的)"
    C0="${REQ[0]#--cmd=}" C1="${C0%0}1" C2="${C0%0}2" C3="${C0%0}3" # the fake cmd ids of the improvement tests

    mk_fake_base
}

# tab-separated: pattern, name. Two entries share a name on purpose.
write_guards() {
    {
        printf '# guard list for these tests\n\n'
        printf '%s\t%s\n' \
            'scripts/self_push.sh' '道具' \
            'config/self_push_guards.tsv' '一覧' \
            'guarded/' '配下の物' \
            '*.hook' '拡張子の物' \
            'secure/exact.txt' '一点の物' \
            'numbered/item-?.txt' '一字の物' \
            'choice/[ab].ini' '括弧の物' \
            'more-guarded/' '配下の物'
    } > "$BASE/config/self_push_guards.tsv"
}

mk_fake_base() {
    mkdir -p "$BASE/scripts/factory" "$BASE/scripts/githooks/common" "$BASE/config" \
        "$BASE/secure" "$BASE/guarded" "$BASE/free"
    local f
    for f in scripts/self_push.sh scripts/factory/git-credential-shogun-factory scripts/githooks/pre-push \
             scripts/githooks/common/pre-push scripts/githooks/common/leak_gate.py scripts/check_improvements.py; do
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
    printf '/config/*\n!/config/self_push_guards.tsv\n/.venv\n' > "$BASE/.gitignore"
    write_guards
    printf 'exact seed content\n' > "$BASE/secure/exact.txt"
    printf 'old guarded content\n' > "$BASE/guarded/old.txt"
    printf 'plain free content\n' > "$BASE/free/plain.txt"
    set_flag on
    write_registry
    write_default_cmds
    git -C "$BASE" init -q -b main
    git -C "$BASE" add .gitignore scripts config/self_push_guards.tsv secure guarded free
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

# the cmds the plain tests name: none of them is an improvement
write_default_cmds() {
    local id body=""
    for id in "$C0" "$C1" "$C2" "${C2}a_b" "$C3"; do
        body+="- {id: $id, status: in_progress}"$'\n'
    done
    write_cmds queue/shogun_to_karo.yaml "$body"
}

write_cmds() { # path-under-the-base, the list items (the `commands:` line is added)
    local body="$2" n var
    for n in 0 1 2 3; do
        var="C$n"
        body="${body//\{c$n\}/${!var}}"
    done
    mkdir -p "$(dirname "$BASE/$1")"
    printf 'commands:\n%s' "$body" > "$BASE/$1"
}

add_commit() { # title [file-content]
    echo "${2:-$1}" >> "$BASE/work.txt"
    git -C "$BASE" add work.txt
    git -C "$BASE" commit -q -m "$1"
}

commit_files() { # title path... (appends a comment line, harmless in a script or the guard list)
    local title="$1" p
    shift
    for p in "$@"; do
        mkdir -p "$BASE/$(dirname "$p")"
        echo "# $title" >> "$BASE/$p"
        git -C "$BASE" add "$p"
    done
    git -C "$BASE" commit -q -m "$title"
}

# A real run needs --expect-tip: the helper gives local main's tip unless the test passes its own
# (or sets NO_EXPECT=1 to leave it out).
self_push() {
    local extra=()
    [[ " $* " == *" --expect-tip="* || -n "${NO_EXPECT:-}" ]] || extra=("--expect-tip=$(local_tip)")
    run bash "$BASE/scripts/self_push.sh" "${REQ[@]}" "${extra[@]}" "$@"
}
self_push_raw() { run bash "$BASE/scripts/self_push.sh" "$@"; } # only the given arguments

remote_tip() { git -C "$BARE" rev-parse main; }
local_tip() { git -C "$BASE" rev-parse main; }
tracking_tip() { git -C "$BASE" rev-parse refs/remotes/origin/main; }
notices() { find "$NTFY_OUT" -name '*.msg' | wc -l; }
issued() { if [ -f "$FAKE_ISSUE_DIR/calls.log" ]; then wc -l < "$FAKE_ISSUE_DIR/calls.log"; else echo 0; fi; }
short() { git -C "$BASE" rev-parse --short=10 "$1"; }
compare_url() { printf '%s/compare/%s...%s' "${URL%.git}" "$1" "$2"; }
hit_lines() { printf '%s\n' "$output" | /usr/bin/grep '^guard hit: ' | LC_ALL=C sort; }
expected_hits() { printf 'guard hit: %s\n' "$@" | LC_ALL=C sort; }

# exactly one notice: the first line, the given middle lines, the compare URL of seed..main
assert_notice() { # [middle-line...]
    local want
    want="$(printf '%s\n' "$HEAD_LINE" "$@" "$(compare_url "$SEED" "$(local_tip)")")"
    [ "$(notices)" -eq 1 ]
    printf 'want:\n%s\ngot:\n%s\n' "$want" "$(cat "$NTFY_OUT/001.msg")"
    [ "$(cat "$NTFY_OUT/001.msg")" = "$want" ]
}

# the dry run shows the same text after its marker
assert_dry_notice() { # first-line [middle-line...]
    local want
    want="$(printf '%s\n' "$@" "$(compare_url "$SEED" "$(local_tip)")")"
    [[ "$output" == *"notice (not sent):"*"$want"* ]]
}

assert_usage_error() { # args... (checked for a real run and with --dry-run)
    local dry
    for dry in "" --dry-run; do
        self_push_raw ${dry:+"$dry"} "$@"
        printf 'args: %s %s -> %s\n%s\n' "$dry" "$*" "$status" "$output"
        [ "$status" -eq 2 ]
        [[ "$output" == *"usage:"* ]]
        [[ "$output" != *"check:"* ]]
        [[ "$output" != *"commits to push"* ]]
        [[ "$output" != *"notice (not sent):"* ]]
        assert_nothing_sent
    done
}

assert_guard_refusal() {
    self_push
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"refused: the guard list config/self_push_guards.tsv is unusable"* ]]
    assert_nothing_sent
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"check: NG — the guard list config/self_push_guards.tsv is unusable"* ]]
    [[ "$output" == *"commits to push"* ]]
    [[ "$output" == *"would be refused"* ]]
    assert_nothing_sent
}

assert_nothing_sent() {
    [ "$(remote_tip)" = "$SEED" ]
    [ "$(notices)" -eq 0 ]
    [ "$(issued)" -eq 0 ]
}

@test "fast-forward: pushes with an issued token and sends one two-line notice" {
    add_commit "feat: add first thing"
    add_commit "fix: correct second thing"
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
    [ "$(tracking_tip)" = "$(local_tip)" ]
    [ "$(cat "$FAKE_ISSUE_DIR/calls.log")" = "project=base profile=git" ]
    # the terminal keeps the commit list; the notice has no titles and no guard lines
    [[ "$output" == *"$(short main~1) feat: add first thing"*"$(short main) fix: correct second thing"* ]]
    [[ "$output" != *"guard hit:"* ]]
    assert_notice
    [[ "$(tail -n 1 "$NTFY_OUT/001.msg")" =~ /compare/[0-9a-f]{40}\.\.\.[0-9a-f]{40}$ ]]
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
    assert_dry_notice "$HEAD_LINE"
    [[ "$output" != *"guard hit:"* ]]
    [[ "$output" != *"守りの変更あり"* ]]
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

@test "main moves during the push: only the reviewed tip goes out, and the notice follows it" {
    add_commit "feat: add first thing"
    local reviewed late_sha
    reviewed="$(local_tip)"
    # the token issuer runs while the push is being made, after the script has read local main
    cat > "$T/late-issuer" <<EOF
#!/usr/bin/env bash
echo late > "$BASE/guarded/late.txt"
git -C "$BASE" add guarded/late.txt
git -C "$BASE" commit -q -m "docs: slip in during the push"
exec "$FIX/fake-issue-token" "\$@"
EOF
    chmod +x "$T/late-issuer"
    SHOGUN_FACTORY_ISSUE_TOKEN_BIN="$T/late-issuer" self_push --expect-tip="$reviewed"
    echo "$output"
    [ "$status" -eq 0 ]
    late_sha="$(local_tip)"
    [ "$late_sha" != "$reviewed" ]
    # the remote holds the reviewed commit, not the one added during the push
    [ "$(remote_tip)" = "$reviewed" ]
    ! git -C "$BARE" cat-file -e "$late_sha^{commit}" 2>/dev/null || false
    [ "$(tracking_tip)" = "$reviewed" ]
    [[ "$output" != *"docs: slip in during the push"* ]]
    [[ "$output" != *"guard hit:"* ]]
    [ "$(notices)" -eq 1 ]
    [ "$(cat "$NTFY_OUT/001.msg")" = "$(printf '%s\n%s' "$HEAD_LINE" "$(compare_url "$SEED" "$reviewed")")" ]
}

@test "expect-tip: a main that is not the reviewed commit is refused, nothing pushed or sent" {
    add_commit "feat: add first thing"
    local reviewed
    reviewed="$(local_tip)"
    add_commit "feat: added after the review"
    self_push --expect-tip="$reviewed"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"ERROR: self_push: local main is $(local_tip) but --expect-tip is $reviewed"* ]]
    [[ "$output" != *"commits to push"* ]]
    assert_nothing_sent
    # the dry-run compares the same way
    self_push --dry-run --expect-tip="$reviewed"
    [ "$status" -eq 1 ]
    [[ "$output" == *"ERROR: self_push: local main is $(local_tip) but --expect-tip is $reviewed"* ]]
    assert_nothing_sent
}

@test "expect-tip: the tip of a dry-run is what a later real run may push; a commit added in between stops it" {
    add_commit "feat: add first thing"
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | tail -n 1)" = "tip: $(local_tip)" ]
    local reviewed
    reviewed="$(printf '%s\n' "$output" | tail -n 1)"
    reviewed="${reviewed#tip: }"
    # a commit added between the dry-run and the real run: the real run stops
    add_commit "feat: added after the dry-run"
    self_push --expect-tip="$reviewed"
    [ "$status" -eq 1 ]
    assert_nothing_sent
    # reviewed again, the new tip goes out and the remote holds exactly it
    self_push --dry-run
    reviewed="$(printf '%s\n' "$output" | tail -n 1)"
    reviewed="${reviewed#tip: }"
    self_push --expect-tip="$reviewed"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$reviewed" ]
    [ "$reviewed" = "$(local_tip)" ]
}

@test "expect-tip: a dry-run ends with the tip line also when it would be refused or has nothing to push" {
    set_flag off
    add_commit "feat: add first thing"
    self_push --dry-run
    [ "$status" -eq 1 ]
    [ "$(printf '%s\n' "$output" | tail -n 1)" = "tip: $(local_tip)" ]
}

@test "expect-tip: a dry-run with nothing to push ends with the tip line" {
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to push"* ]]
    [ "$(printf '%s\n' "$output" | tail -n 1)" = "tip: $SEED" ]
}

@test "expect-tip: a real run without it is a usage error (exit 2), before any check" {
    add_commit "feat: add first thing"
    NO_EXPECT=1 self_push
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"--expect-tip is required for a real run"* ]]
    [[ "$output" == *"usage:"* ]]
    [[ "$output" != *"check:"* ]]
    assert_nothing_sent
    # the dry-run may leave it out
    NO_EXPECT=1 self_push --dry-run
    [ "$status" -eq 0 ]
}

@test "expect-tip: only 40 lowercase hexadecimal characters, given at most once" {
    add_commit "feat: add first thing"
    local tip bad dry
    tip="$(local_tip)"
    for bad in "" "${tip:0:39}" "${tip}0" "${tip^^}" "main" "${tip:0:39}g"; do
        for dry in "" --dry-run; do
            self_push_raw ${dry:+"$dry"} "${REQ[@]}" --expect-tip="$bad"
            printf 'value: [%s] %s -> %s\n' "$bad" "$dry" "$status"
            [ "$status" -eq 2 ]
            [[ "$output" != *"check:"* ]]
            assert_nothing_sent
        done
    done
    self_push_raw "${REQ[@]}" --expect-tip="$tip" --expect-tip="$tip"
    [ "$status" -eq 2 ]
    [[ "$output" == *"--expect-tip is given more than once"* ]]
    assert_nothing_sent
}

@test "long range: still one notice without commit titles; the terminal lists them all" {
    local i long
    long="$(printf 'x%.0s' $(seq 1 150))"
    for i in $(seq 1 170); do git -C "$BASE" commit -q --allow-empty -m "chore: item $i $long"; done
    self_push
    [ "$status" -eq 0 ]
    assert_notice
    [[ "$output" == *"commits to push (oldest first): 170"* ]]
    [[ "$output" == *"chore: item 1 x"*"chore: item 170 x"* ]]
}

@test "notice: a decision given for a range without guarded files adds no line" {
    add_commit "feat: add first thing"
    self_push --lord-decision="テストの決め"
    echo "$output"
    [ "$status" -eq 0 ]
    assert_notice
}

@test "guarded file without a decision: the notice names the entry and says nothing is linked" {
    commit_files "feat: touch one guarded file" secure/exact.txt
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(hit_lines)" = "$(expected_hits 'secure/exact.txt -> 一点の物')" ]
    assert_notice "⚠ 守りの変更あり: 一点の物" "殿の決めと紐づかぬ"
}

@test "guarded files of every pattern kind: names in list order, once each, with the decision" {
    # committed against the order of the list
    commit_files "feat: touch the bracket entry" choice/a.ini
    commit_files "feat: touch the one-character entry" numbered/item-7.txt
    commit_files "feat: touch the exact entry" secure/exact.txt
    commit_files "feat: touch a glob entry across directories" deep/er/pre.hook
    commit_files "feat: touch both trees" more-guarded/b.txt guarded/sub/dir/a.txt
    commit_files "feat: touch the list and the tool" config/self_push_guards.tsv scripts/self_push.sh
    self_push --lord-decision="テストの決め"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(hit_lines)" = "$(expected_hits \
        'scripts/self_push.sh -> 道具' 'config/self_push_guards.tsv -> 一覧' \
        'guarded/sub/dir/a.txt -> 配下の物' 'more-guarded/b.txt -> 配下の物' \
        'deep/er/pre.hook -> 拡張子の物' 'secure/exact.txt -> 一点の物' \
        'numbered/item-7.txt -> 一字の物' 'choice/a.ini -> 括弧の物')" ]
    assert_notice "⚠ 守りの変更あり: 道具・一覧・配下の物・拡張子の物・一点の物・一字の物・括弧の物" \
        "殿の決め: テストの決め"
}

@test "paths that only look like guarded ones do not hit" {
    commit_files "feat: add near misses" secure/exact.txt.bak secure/other.txt sub/secure/exact.txt \
        guarded.txt sub/guarded/x.txt deep/PRE.HOOK pre.hook.sample numbered/item-10.txt choice/c.ini \
        scripts/self_push.sh.orig
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" != *"guard hit:"* ]]
    assert_notice
}

@test "a guarded file with a non-ASCII name is not missed" {
    commit_files "feat: add files with non-ascii names" "guarded/試験.txt" "free/試験.hook"
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(hit_lines)" = "$(expected_hits 'guarded/試験.txt -> 配下の物' 'free/試験.hook -> 拡張子の物')" ]
    assert_notice "⚠ 守りの変更あり: 配下の物・拡張子の物" "殿の決めと紐づかぬ"
}

@test "guarded files that end up unchanged over the range still hit" {
    commit_files "feat: add a guarded file" guarded/brief.txt
    git -C "$BASE" rm -q guarded/brief.txt
    git -C "$BASE" commit -q -m "revert: drop the guarded file"
    commit_files "feat: change the exact file" secure/exact.txt
    printf 'exact seed content\n' > "$BASE/secure/exact.txt"
    git -C "$BASE" commit -q -m "revert: restore the exact file" -- secure/exact.txt
    git -C "$BASE" diff --quiet "$SEED" main
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(hit_lines)" = "$(expected_hits 'guarded/brief.txt -> 配下の物' 'secure/exact.txt -> 一点の物')" ]
    assert_notice "⚠ 守りの変更あり: 配下の物・一点の物" "殿の決めと紐づかぬ"
}

@test "rename: the old path and the new path are both checked" {
    git -C "$BASE" mv secure/exact.txt free/was-exact.txt
    mkdir -p "$BASE/choice"
    git -C "$BASE" mv free/plain.txt choice/b.ini
    git -C "$BASE" commit -q -m "refactor: move two files"
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(hit_lines)" = "$(expected_hits 'secure/exact.txt -> 一点の物' 'choice/b.ini -> 括弧の物')" ]
    assert_notice "⚠ 守りの変更あり: 一点の物・括弧の物" "殿の決めと紐づかぬ"
}

@test "a change made in a merge commit itself is checked" {
    git -C "$BASE" checkout -q -b side
    commit_files "feat: work on a side branch" free/side.txt
    git -C "$BASE" checkout -q main
    git -C "$BASE" merge -q --no-ff --no-commit side
    echo extra > "$BASE/guarded/in-merge.txt"
    git -C "$BASE" add guarded/in-merge.txt
    git -C "$BASE" commit -q -m "chore: merge the side branch"
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(hit_lines)" = "$(expected_hits 'guarded/in-merge.txt -> 配下の物')" ]
    assert_notice "⚠ 守りの変更あり: 配下の物" "殿の決めと紐づかぬ"
}

@test "dry run with a guarded file: shows the hit and the unsent notice" {
    commit_files "feat: touch one guarded file" guarded/new.txt
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(hit_lines)" = "$(expected_hits 'guarded/new.txt -> 配下の物')" ]
    assert_dry_notice "$HEAD_LINE" "⚠ 守りの変更あり: 配下の物" "殿の決めと紐づかぬ"
    self_push --dry-run --lord-decision="テストの決め"
    echo "$output"
    [ "$status" -eq 0 ]
    assert_dry_notice "$HEAD_LINE" "⚠ 守りの変更あり: 配下の物" "殿の決め: テストの決め"
    assert_nothing_sent
}

@test "guard list missing or unreadable: refused" {
    add_commit "feat: add first thing"
    mv "$BASE/config/self_push_guards.tsv" "$T/moved_guards"
    assert_guard_refusal
    mkdir "$BASE/config/self_push_guards.tsv" # present, but cannot be read as a file
    assert_guard_refusal
}

@test "guard list without a single entry: refused" {
    add_commit "feat: add first thing"
    : > "$BASE/config/self_push_guards.tsv"
    assert_guard_refusal
    printf '# only a comment\n\n# and another\n' > "$BASE/config/self_push_guards.tsv"
    assert_guard_refusal
}

@test "guard list with a line outside the format: refused" {
    add_commit "feat: add first thing"
    local bad
    for bad in 'no-tab-here' 'a/ name after a space' $'a/\tname\textra' $'a/\t\tname' $'a/\t' $'\tname'; do
        write_guards
        printf '%s\n' "$bad" >> "$BASE/config/self_push_guards.tsv"
        printf 'bad line: %q\n' "$bad"
        assert_guard_refusal
    done
    # the same list without the bad line is accepted
    write_guards
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "guard list that does not cover the push script or itself: refused" {
    add_commit "feat: add first thing"
    local path
    for path in scripts/self_push.sh config/self_push_guards.tsv; do
        write_guards
        /usr/bin/sed -i "\|^$path|d" "$BASE/config/self_push_guards.tsv"
        echo "without: $path"
        assert_guard_refusal
    done
    # covering them by a directory and by a glob is enough
    printf '%s\t%s\n' 'scripts/' '道具' 'config/*' '一覧' > "$BASE/config/self_push_guards.tsv"
    git -C "$BASE" commit -q -m "chore: use a shorter list" -- config/self_push_guards.tsv
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "the guard list of this repository is accepted and covers itself" {
    [ -f "$PROJECT_ROOT/config/self_push_guards.tsv" ]
    cp "$PROJECT_ROOT/config/self_push_guards.tsv" "$BASE/config/self_push_guards.tsv"
    git -C "$BASE" commit -q -m "chore: take the list of the repository" -- config/self_push_guards.tsv
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"guard hit: config/self_push_guards.tsv -> "* ]]
    [[ "$output" == *"notice (not sent):"*"守りの変更あり"* ]]
    assert_nothing_sent
}

@test "the guard list of this repository marks the tools that take work places away" {
    cp "$PROJECT_ROOT/config/self_push_guards.tsv" "$BASE/config/self_push_guards.tsv"
    git -C "$BASE" commit -q -m "chore: take the list of the repository" -- config/self_push_guards.tsv
    local tools=(scripts/work_gc_boot.sh scripts/finished_copies_nohead.py scripts/finished_copies_bare.py) p
    commit_files "feat: touch the tools" "${tools[@]}"
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    for p in "${tools[@]}"; do
        [[ "$output" == *"guard hit: $p -> "* ]] || { echo "not guarded: $p"; return 1; }
    done
    assert_nothing_sent
}

# the refusal for a script or list that is not that of the commit; $1 = the paths named
assert_differs_refusal() {
    local why="not the same in the working tree as in the commit to push (local main): $1"
    self_push
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"refused: $why"* ]]
    assert_nothing_sent
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"check: NG — $why"* ]]
    [[ "$output" == *"commits to push"* ]]
    [[ "$output" == *"would be refused (1 reason(s)"* ]]
    assert_nothing_sent
}

drop_entry() { # pattern: removes its line from the list in the working tree
    /usr/bin/sed -i "\|^$1\t|d" "$BASE/config/self_push_guards.tsv"
    run /usr/bin/grep -c "^$1" "$BASE/config/self_push_guards.tsv"
    [ "$output" = "0" ]
}

@test "an entry removed from the list without a commit: refused, nothing pushed or sent" {
    commit_files "feat: touch one guarded file" secure/exact.txt
    drop_entry 'secure/exact.txt'
    assert_differs_refusal config/self_push_guards.tsv
    # the stderr line of a real run carries the path and nothing from the file
    local rc=0
    bash "$BASE/scripts/self_push.sh" "${REQ[@]}" "--expect-tip=$(local_tip)" > "$T/stdout" 2> "$T/stderr" || rc=$?
    [ "$rc" -eq 1 ]
    [ "$(cat "$T/stderr")" = "self_push: refused: not the same in the working tree as in the commit to push (local main): config/self_push_guards.tsv" ]
}

@test "the script changed without a commit: refused" {
    add_commit "feat: add first thing"
    echo '# changed in the working tree' >> "$BASE/scripts/self_push.sh"
    assert_differs_refusal scripts/self_push.sh
    # staged is still not committed
    git -C "$BASE" add scripts/self_push.sh
    assert_differs_refusal scripts/self_push.sh
    # both at once are named on one line
    drop_entry 'secure/exact.txt'
    assert_differs_refusal "scripts/self_push.sh config/self_push_guards.tsv"
}

@test "a change hidden from git by index flags is still refused" {
    add_commit "feat: add first thing"
    local flag
    for flag in assume-unchanged skip-worktree; do
        write_guards
        git -C "$BASE" update-index "--$flag" config/self_push_guards.tsv
        drop_entry 'secure/exact.txt'
        git -C "$BASE" diff --quiet HEAD -- config/self_push_guards.tsv
        echo "flag: $flag"
        assert_differs_refusal config/self_push_guards.tsv
        git -C "$BASE" update-index "--no-$flag" config/self_push_guards.tsv
    done
}

@test "a list that the commit to push does not hold: refused" {
    git -C "$BASE" rm -q --cached config/self_push_guards.tsv
    git -C "$BASE" commit -q -m "chore: stop tracking the list"
    [ -f "$BASE/config/self_push_guards.tsv" ]
    assert_differs_refusal config/self_push_guards.tsv
}

@test "the files are compared with local main, not with what is checked out" {
    add_commit "feat: add first thing"
    git -C "$BASE" checkout -q -b side
    # same files as on main: accepted, and main is what would be pushed
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    # committed on the checked out branch, but not what main holds
    commit_files "feat: change the list on a side branch" config/self_push_guards.tsv
    git -C "$BASE" diff --quiet HEAD -- config/self_push_guards.tsv
    assert_differs_refusal config/self_push_guards.tsv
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
    run bash "$T/wt/scripts/self_push.sh" "${REQ[@]}" "--expect-tip=$(git -C "$BASE" rev-parse main)"
    [ "$status" -eq 1 ]
    [[ "$output" == *"linked worktree"* ]]
    assert_nothing_sent
}

@test "usage: no arguments is exit 2, before any check" {
    add_commit "feat: add first thing"
    assert_usage_error
    set_flag off
    assert_usage_error
}

@test "usage: --cmd is required" {
    add_commit "feat: add first thing"
    assert_usage_error --purpose="テストの目的"
}

@test "usage: --purpose is required and not empty" {
    add_commit "feat: add first thing"
    assert_usage_error --cmd=cmd_900
    assert_usage_error --cmd=cmd_900 --purpose=
}

@test "usage: --cmd of the wrong shape" {
    add_commit "feat: add first thing"
    local bad
    for bad in '' 900 cmd_ cmd_abc CMD_900 cmd-900 cmd_900-a cmd_900A 'cmd_900,' ',cmd_900' \
        'cmd_900,,cmd_901' 'cmd_900, cmd_901' 'cmd_900 cmd_901' 'cmd_900,901' $'cmd_900\n' $'cmd_900\ncmd_901'; do
        assert_usage_error --cmd="$bad" --purpose="テストの目的"
    done
}

@test "usage: --purpose with a newline or over 100 characters" {
    add_commit "feat: add first thing"
    assert_usage_error --cmd=cmd_900 --purpose=$'一行目\n二行目'
    assert_usage_error --cmd=cmd_900 --purpose=$'一行目\n'
    assert_usage_error --cmd=cmd_900 --purpose="$(printf 'あ%.0s' $(seq 1 101))"
}

@test "usage: --lord-decision with a newline or over 200 characters" {
    add_commit "feat: add first thing"
    assert_usage_error "${REQ[@]}" --lord-decision=$'一行目\n二行目'
    assert_usage_error "${REQ[@]}" --lord-decision="$(printf 'あ%.0s' $(seq 1 201))"
}

@test "usage: unknown arguments" {
    add_commit "feat: add first thing"
    assert_usage_error "${REQ[@]}" --force
    assert_usage_error "${REQ[@]}" extra
    assert_usage_error "${REQ[@]}" --lord-decision
    assert_usage_error --cmd cmd_900 --purpose="テストの目的"
}

@test "usage: an argument given twice" {
    add_commit "feat: add first thing"
    assert_usage_error "${REQ[@]}" --cmd=cmd_901
    assert_usage_error "${REQ[@]}" --purpose="別の目的"
    assert_usage_error "${REQ[@]}" --lord-decision="一つ目" --lord-decision="二つ目"
    self_push --dry-run --dry-run
    [ "$status" -eq 2 ]
    assert_nothing_sent
}

@test "usage: the message goes to stderr" {
    local rc=0
    bash "$BASE/scripts/self_push.sh" > "$T/stdout" 2> "$T/stderr" || rc=$?
    [ "$rc" -eq 2 ]
    [ ! -s "$T/stdout" ]
    /usr/bin/grep -q 'usage:' "$T/stderr"
}

@test "arguments: any order, several cmd ids, and the length limits are accepted" {
    commit_files "feat: touch one guarded file" guarded/new.txt
    local purpose decision
    purpose="$(printf 'あ%.0s' $(seq 1 100))"
    decision="$(printf 'い%.0s' $(seq 1 200))"
    self_push_raw --lord-decision="$decision" --purpose="$purpose" --dry-run --cmd=cmd_901,cmd_902a_b,cmd_903
    echo "$output"
    [ "$status" -eq 0 ]
    assert_dry_notice "本陣に反映: cmd_901,cmd_902a_b,cmd_903($purpose)" "⚠ 守りの変更あり: 配下の物" "殿の決め: $decision"
    assert_nothing_sent
}

@test "arguments: the purpose and the decision reach the notice as written" {
    commit_files "feat: touch one guarded file" guarded/new.txt
    local purpose='100% の "確認" $HOME \n (a=b) *' decision="it's --dry-run = \$(true)"
    self_push_raw --cmd=${C1},${C2} --purpose="$purpose" --lord-decision="$decision" --expect-tip="$(local_tip)"
    echo "$output"
    [ "$status" -eq 0 ]
    HEAD_LINE="本陣に反映: cmd_901,cmd_902($purpose)"
    assert_notice "⚠ 守りの変更あり: 配下の物" "殿の決め: $decision"
}

@test "the push command in the script is the form the hook allows" {
    /usr/bin/grep -qF 'git -C "$ROOT" -c credential.helper= -c "credential.helper=$HELPER" -c credential.useHttpPath=true \' \
        "$PROJECT_ROOT/scripts/self_push.sh"
    /usr/bin/grep -qF 'push "$URL" "$LOCAL:refs/heads/main"' "$PROJECT_ROOT/scripts/self_push.sh"
    ! /usr/bin/grep -qF 'push "$URL" main:main' "$PROJECT_ROOT/scripts/self_push.sh" || false
}

# ---- improvement trailers ----

# a valid record file of the given id, staged (the format is in mandate/improvements/README.md)
write_record() { # id [raw file content: given, it replaces the valid one]
    local id="$1" content="${2-}"
    mkdir -p "$BASE/mandate/improvements"
    if [ -z "$content" ]; then
        content="$(printf -- '---\nid: %s\nstages:\n  - ci\npurpose: A record for the tests.\ncmds:\n  - %s\neffective_at:\neffective_basis:\n---\n\nBody.\n' "$id" "$C0")"
    fi
    printf '%s\n' "${content//\{c0\}/$C0}" > "$BASE/mandate/improvements/$id.md"
    git -C "$BASE" add "mandate/improvements/$id.md"
}

# an empty commit whose message ends with the given Improvement trailers; the same commit adds the
# valid record of each id that is well formed (as a real improvement would carry it)
commit_trailers() { # title trailer...
    local title="$1" t
    shift
    for t in "$@"; do
        [[ "$t" =~ ^IMP-[0-9]{3}$ ]] && [ ! -e "$BASE/mandate/improvements/$t.md" ] && write_record "$t"
    done
    commit_trailers_bare "$title" "$@"
}

# the same without any record file
commit_trailers_bare() { # title trailer...
    local title="$1" args=() t
    shift
    for t in "$@"; do args+=(--trailer "Improvement: $t"); done
    git -C "$BASE" commit -q --allow-empty -m "$title" "${args[@]}"
}

# a stop of the improvement check: exit 5, the reason on stderr, nothing pushed, sent or issued,
# and no later step ran (the leak gate and the notice come after it); the same for a dry-run
assert_improvement_stop() { # text-that-must-appear...
    local dry want
    for dry in "" --dry-run; do
        self_push ${dry:+"$dry"}
        printf 'dry=%s status=%s\n%s\n' "$dry" "$status" "$output"
        [ "$status" -eq 5 ]
        [[ "$output" == *"ERROR: "* ]]
        for want in "$@"; do [[ "$output" == *"$want"* ]]; done
        [[ "$output" != *"leak gate"* ]]
        [[ "$output" != *"notice (not sent)"* ]]
        assert_nothing_sent
    done
    [[ "$output" == *"dry-run: a real run would be refused (improvement trailer check, exit 5"* ]]
}

@test "improvement: a cmd with improvements and no trailer stops with exit 5, before the leak gate and the notice" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n'
    add_commit "feat: add first thing" "here is zzforbiddenword in a file"
    assert_improvement_stop "$C0 lists IMP-012" 'no commit in' 'Improvement: IMP-012' \
        'ERROR: fix:' '--trailer "Improvement: IMP-012"'
    [ "$(tracking_tip)" = "$SEED" ]
}

@test "improvement: the stated fix works, and with the trailer a real run pushes and notifies" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n'
    add_commit "feat: add first thing"
    self_push
    [ "$status" -eq 5 ]
    commit_trailers "docs: note the improvement" IMP-012
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"check: ok — improvement trailers: ${C0} IMP-012 found in "* ]]
    assert_nothing_sent
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"improvement trailers: ${C0} IMP-012 found in "* ]]
    [ "$(remote_tip)" = "$(local_tip)" ]
    assert_notice
}

@test "improvement: the trailer may sit on any commit of the range, and a block list form is read" {
    write_cmds queue/shogun_to_karo.yaml $'- id: {c0}\n  improvements:\n    - IMP-012\n'
    commit_trailers "docs: note the improvement" IMP-012
    add_commit "feat: add later thing"
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
}

@test "improvement: a cmd without the field passes as before" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, status: in_progress}\n- {id: {c1}, improvements: [IMP-012]}\n'
    add_commit "feat: add first thing"
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"check: ok — improvement trailers: no cmd lists improvements, nothing to check"* ]]
    self_push
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
    assert_notice
}

@test "improvement: only the cmds named in --cmd are read" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, status: in_progress}\n- {id: {c1}, improvements: [IMP-012]}\n'
    add_commit "feat: add first thing"
    self_push_raw --cmd=${C0},${C1} --purpose="テストの目的" --expect-tip="$(local_tip)"
    [ "$status" -eq 5 ]
    [[ "$output" == *"${C1} lists IMP-012"* ]]
    [[ "$output" != *"${C0} lists"* ]]
    assert_nothing_sent
}

@test "improvement: a cmd of the archive is read too" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c1}, status: in_progress}\n'
    write_cmds "queue/archive/cmds/${C0}.yaml" $'- {id: {c0}, status: done, improvements: [IMP-007]}\n'
    add_commit "feat: add first thing"
    assert_improvement_stop "$C0 lists IMP-007"
    commit_trailers "docs: note the improvement" IMP-007
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
}

@test "improvement: the live list wins over the archive, and an archived cmd without the field passes" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, status: in_progress}\n'
    write_cmds "queue/archive/cmds/${C0}.yaml" $'- {id: {c0}, improvements: [IMP-007]}\n'
    add_commit "feat: add first thing"
    self_push
    [ "$status" -eq 0 ]
}

@test "improvement: two ids and only one trailer stops, naming the missing one" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012, IMP-013]}\n'
    commit_trailers "docs: note one improvement" IMP-012
    assert_improvement_stop "$C0 lists IMP-013" '--trailer "Improvement: IMP-013"'
    [[ "$output" != *"${C0} lists IMP-012"* ]]
    [[ "$output" != *'--trailer "Improvement: IMP-012"'* ]]
    commit_trailers "docs: note the other improvement" IMP-013
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"${C0} IMP-012, ${C0} IMP-013 found in "* ]]
}

@test "improvement: both ids in one commit pass, and a repeated id is asked for once" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012, IMP-013, IMP-012]}\n'
    commit_trailers "docs: note both improvements" IMP-012 IMP-013
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"${C0} IMP-012, ${C0} IMP-013 found in "* ]]
}

@test "improvement: two cmds, each asks for its own ids" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n- {id: {c1}, improvements: [IMP-013]}\n'
    commit_trailers "docs: note one improvement" IMP-012
    self_push_raw --cmd=${C0},${C1} --purpose="テストの目的" --expect-tip="$(local_tip)"
    [ "$status" -eq 5 ]
    [[ "$output" == *"${C1} lists IMP-013"* ]]
    [[ "$output" != *"${C0} lists"* ]]
    assert_nothing_sent
}

@test "improvement: text that is not a trailer of a commit in the range does not count" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n'
    # in the body but not in the last paragraph; as the title; with a wrong id; with a malformed id;
    # as a list on one line; in a file; and a commit that is already on the remote
    git -C "$BASE" commit -q --allow-empty -m "docs: a body" -m "Improvement: IMP-012" -m "A closing paragraph."
    git -C "$BASE" commit -q --allow-empty -m "Improvement: IMP-012"
    commit_trailers "docs: wrong id" IMP-013
    commit_trailers "docs: malformed id" IMP-12
    commit_trailers "docs: a list" "IMP-012, IMP-013"
    add_commit "docs: in a file" "Improvement: IMP-012"
    assert_improvement_stop "$C0 lists IMP-012"
}

@test "improvement: a trailer on a commit that is already on the remote does not count" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n'
    commit_trailers "docs: note the improvement" IMP-012
    self_push
    [ "$status" -eq 0 ]
    local pushed; pushed="$(local_tip)"
    add_commit "feat: a later thing"
    self_push
    echo "$output"
    [ "$status" -eq 5 ]
    [[ "$output" == *"${C0} lists IMP-012"* ]]
    [ "$(remote_tip)" = "$pushed" ]
    [ "$(notices)" -eq 1 ]
}

@test "improvement: the key of the trailer is matched without regard to case" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n'
    write_record IMP-012
    git -C "$BASE" commit -q --allow-empty -m "docs: lower case key" --trailer "improvement: IMP-012"
    self_push
    [ "$status" -eq 0 ]
}

@test "improvement: a field of the wrong shape stops" {
    add_commit "feat: add first thing"
    local bad
    for bad in 'improvements: IMP-012' 'improvements: []' 'improvements:' 'improvements: [IMP-12]' \
        'improvements: [IMP-0123]' 'improvements: [imp-012]' 'improvements: [IMP-012, ""]' \
        'improvements: [12]' 'improvements: {IMP-012: x}' 'improvements: ["IMP-012 "]' \
        'improvements: [IMP-012, IMP-01x]'; do
        write_cmds queue/shogun_to_karo.yaml "- {id: ${C0}, $bad}"$'\n'
        self_push
        printf 'field: %s -> %s\n%s\n' "$bad" "$status" "$output"
        [ "$status" -eq 5 ]
        [[ "$output" == *"ERROR: improvement check: ${C0}: improvements must be a list of IMP-<3 digits> ids"* ]]
        assert_nothing_sent
    done
    self_push --dry-run
    [ "$status" -eq 5 ]
    [[ "$output" == *"dry-run: a real run would be refused"* ]]
}

@test "improvement: a cmd that is in neither file stops" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c1}, status: in_progress}\n'
    add_commit "feat: add first thing"
    assert_improvement_stop "$C0 is in neither queue/shogun_to_karo.yaml nor queue/archive/cmds/$C0.yaml"
    mv "$BASE/queue/shogun_to_karo.yaml" "$T/moved_cmds"
    assert_improvement_stop "$C0 is in neither"
}

@test "improvement: a list that cannot be read, or names a cmd twice, stops" {
    add_commit "feat: add first thing"
    printf 'commands: [unclosed\n' > "$BASE/queue/shogun_to_karo.yaml"
    assert_improvement_stop 'queue/shogun_to_karo.yaml cannot be read as a list of cmds'
    printf 'just text\n' > "$BASE/queue/shogun_to_karo.yaml"
    assert_improvement_stop 'cannot be read as a list of cmds'
    write_default_cmds
    mkdir -p "$BASE/queue/archive/cmds"
    printf 'commands: [unclosed\n' > "$BASE/queue/archive/cmds/${C0}.yaml"
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c1}, status: in_progress}\n'
    assert_improvement_stop "queue/archive/cmds/$C0.yaml cannot be read as a list of cmds"
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, status: in_progress}\n- {id: {c0}, improvements: [IMP-012]}\n'
    assert_improvement_stop "$C0 appears more than once in queue/shogun_to_karo.yaml"
}

@test "improvement: nothing to push still ends with exit 0 and without the check" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n'
    self_push
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to push"* ]]
    assert_nothing_sent
}

@test "improvement: exit 5 is the check's own code, and the header and the docs say so" {
    /usr/bin/grep -qF '5 stopped by the improvement trailer check' "$PROJECT_ROOT/scripts/self_push.sh"
    /usr/bin/grep -qF '| 5 |' "$PROJECT_ROOT/docs/factory/self-push.md"
    /usr/bin/grep -q 'improvements:' "$PROJECT_ROOT/docs/factory/self-push.md"
    /usr/bin/grep -qF 'Improvement: IMP-' "$PROJECT_ROOT/docs/factory/self-push.md"
}

# ---- improvement records (the record checker is run on the tree of the commit to push) ----

# a stop of the record check: exit 5, the reason on stderr, nothing pushed, sent or issued, and no
# later step ran; the same for a dry-run
assert_record_stop() { # text-that-must-appear...
    local dry want
    for dry in "" --dry-run; do
        self_push ${dry:+"$dry"}
        printf 'dry=%s status=%s\n%s\n' "$dry" "$status" "$output"
        [ "$status" -eq 5 ]
        [[ "$output" == *"ERROR: "* ]]
        for want in "$@"; do [[ "$output" == *"$want"* ]]; done
        [[ "$output" != *"leak gate"* ]]
        [[ "$output" != *"notice (not sent)"* ]]
        assert_nothing_sent
    done
    [[ "$output" == *"dry-run: a real run would be refused (improvement record check, exit 5"* ]]
}

# a stop that is not a verdict: the check could not run (exit 1)
assert_record_cannot_run() { # text-that-must-appear...
    local dry want
    for dry in "" --dry-run; do
        self_push ${dry:+"$dry"}
        printf 'dry=%s status=%s\n%s\n' "$dry" "$status" "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"refused: the improvement record check could not run"* ]]
        for want in "$@"; do [[ "$output" == *"$want"* ]]; done
        [[ "$output" != *"notice (not sent)"* ]]
        assert_nothing_sent
    done
}

commit_record_files() { # title
    git -C "$BASE" commit -q -m "$1"
}

@test "records: no directory is fine, and the dry run says what was checked" {
    add_commit "feat: add first thing"
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"check: ok — improvement records: OK: 0 improvement records (directory not found: mandate/improvements)"* ]]
    self_push
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
    assert_notice
}

@test "records: a directory without a record is fine" {
    mkdir -p "$BASE/mandate/improvements"
    printf 'about the records\n' > "$BASE/mandate/improvements/README.md"
    git -C "$BASE" add mandate/improvements/README.md
    commit_record_files "docs: add the readme"
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"improvement records: OK: 0 improvement records (no IMP-*.md files in mandate/improvements)"* ]]
}

@test "records: valid records pass, a real run pushes and notifies" {
    write_record IMP-001
    write_record IMP-002
    commit_record_files "docs: add two records"
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"check: ok — improvement records: OK: 2 improvement records"* ]]
    assert_nothing_sent
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
    assert_notice
}

@test "records: a record outside the format stops with exit 5 and the checker's ERROR line, before the leak gate" {
    write_record IMP-001 $'---\nid: IMP-001\nstages:\n  - ci\ncmds:\n  - {c0}\n---\nno purpose, no times'
    echo "here is zzforbiddenword in a file" > "$BASE/work.txt"
    git -C "$BASE" add work.txt
    commit_record_files "docs: add a broken record"
    assert_record_stop "ERROR: mandate/improvements/IMP-001.md: missing field: purpose" \
        "mandate/improvements/IMP-001.md: missing field: effective_at"
    [ "$(tracking_tip)" = "$SEED" ]
}

@test "records: every problem is listed, and a valid record next to a broken one is not named" {
    write_record IMP-001
    write_record IMP-002 $'---\nid: IMP-009\nstages:\n  - nowhere\npurpose: x\ncmds:\n  - {c0}\neffective_at:\neffective_basis:\n---'
    commit_record_files "docs: add records"
    assert_record_stop "IMP-002.md: id IMP-009 does not match the file name IMP-002.md" \
        "IMP-002.md: unknown stage 'nowhere'"
    [[ "$output" != *"IMP-001.md"* ]]
}

@test "records: a duplicate id and a bad file name are stopped" {
    write_record IMP-001
    cp "$BASE/mandate/improvements/IMP-001.md" "$BASE/mandate/improvements/IMP-5.md"
    git -C "$BASE" add mandate/improvements/IMP-5.md
    commit_record_files "docs: add a badly named record"
    assert_record_stop "IMP-5.md: file name must be IMP-<3 digits>.md"
}

@test "records: a record that is a symbolic link is stopped" {
    mkdir -p "$BASE/mandate/improvements"
    write_record IMP-001
    ln -s IMP-001.md "$BASE/mandate/improvements/IMP-002.md"
    git -C "$BASE" add mandate/improvements/IMP-002.md
    commit_record_files "docs: add a link"
    assert_record_stop "ERROR: mandate/improvements/IMP-002.md: not a regular file with a plain name"
}

@test "records: the commit to push is judged, not the working tree" {
    write_record IMP-001
    commit_record_files "docs: add a good record"
    # a broken copy left in the working tree is not what is pushed
    printf 'garbage\n' > "$BASE/mandate/improvements/IMP-001.md"
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
}

@test "records: a fix that is only in the working tree does not help" {
    write_record IMP-001 'garbage'
    commit_record_files "docs: add a bad record"
    write_record IMP-001
    git -C "$BASE" reset -q mandate/improvements/IMP-001.md
    assert_record_stop "IMP-001.md: front matter is missing"
}

@test "records: a trailer whose record file is not in the commit stops, naming the id" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n'
    commit_trailers_bare "docs: note the improvement" IMP-012
    assert_record_stop 'ERROR: improvement record missing: the range has the trailer "Improvement: IMP-012"' \
        "mandate/improvements/IMP-012.md is not a file of the commit to push"
    [[ "$output" != *"improvement trailer missing"* ]]
}

@test "records: the trailer of a cmd-less improvement also needs its record" {
    # no cmd lists it, but the range carries the trailer
    commit_trailers_bare "docs: note an improvement" IMP-031
    assert_record_stop "mandate/improvements/IMP-031.md is not a file of the commit to push"
}

@test "records: with the record in the same range, the trailer passes and the dry run names the ids" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012, IMP-013]}\n'
    commit_trailers_bare "docs: note the improvements" IMP-012 IMP-013
    write_record IMP-012
    commit_record_files "docs: add one record"
    assert_record_stop "IMP-013.md is not a file of the commit to push"
    [[ "$output" != *"IMP-012.md is not"* ]]
    write_record IMP-013
    commit_record_files "docs: add the other record"
    self_push --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"check: ok — improvement records: OK: 2 improvement records; every trailer of the range has its record: IMP-012, IMP-013"* ]]
    self_push
    [ "$status" -eq 0 ]
    [ "$(remote_tip)" = "$(local_tip)" ]
}

@test "records: a record pushed earlier still counts for a later trailer" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n- {id: {c1}, status: in_progress}\n'
    write_record IMP-012
    commit_record_files "docs: add the record first"
    self_push_raw --cmd=${C1} --purpose="先の分" --expect-tip="$(local_tip)"
    [ "$status" -eq 0 ]
    commit_trailers_bare "docs: note the improvement" IMP-012
    SEED="$(remote_tip)"
    self_push
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "records: the trailer check comes first, so a missing trailer is reported alone" {
    write_cmds queue/shogun_to_karo.yaml $'- {id: {c0}, improvements: [IMP-012]}\n'
    write_record IMP-001 'garbage'
    commit_record_files "docs: add a bad record"
    self_push
    [ "$status" -eq 5 ]
    [[ "$output" == *"improvement trailer missing"* ]]
    [[ "$output" != *"IMP-001.md"* ]]
}

@test "records: a checker that the commit does not hold cannot run, and stops (not a pass)" {
    git -C "$BASE" rm -q scripts/check_improvements.py
    commit_record_files "refactor: remove the checker"
    assert_record_cannot_run "scripts/check_improvements.py is not in the commit to push as a regular file"
}

@test "records: a checker that ends with another status than 0 or 1 stops (not a pass)" {
    printf 'import sys\nsys.exit(2)\n' > "$BASE/scripts/check_improvements.py"
    git -C "$BASE" add scripts/check_improvements.py
    commit_record_files "refactor: break the checker"
    assert_record_cannot_run "the checker ended with status 2"
}

@test "records: a checker that fails with status 1 and no ERROR line still stops, with a line of its own" {
    printf 'raise SystemExit("boom")\n' > "$BASE/scripts/check_improvements.py"
    git -C "$BASE" add scripts/check_improvements.py
    commit_record_files "refactor: break the checker"
    assert_record_stop "ERROR: improvement record check: the checker ended with status 1 without an ERROR line"
}

@test "records: the checker of the commit is the one that runs" {
    printf 'print("ERROR: from the committed checker")\nraise SystemExit(1)\n' > "$BASE/scripts/check_improvements.py"
    git -C "$BASE" add scripts/check_improvements.py
    commit_record_files "refactor: change the checker"
    assert_record_stop "ERROR: from the committed checker"
}

@test "records: nothing to push ends with exit 0 and without the check" {
    write_record IMP-001 'garbage'
    commit_record_files "docs: add a bad record"
    git -C "$BASE" push -q "$BARE" main:main
    git -C "$BASE" update-ref refs/remotes/origin/main main
    SEED="$(remote_tip)"
    self_push
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to push"* ]]
}

@test "records: the header and the docs say how the check is wired" {
    /usr/bin/grep -qF '6c. improvement records' "$PROJECT_ROOT/scripts/self_push.sh"
    /usr/bin/grep -qF 'step 6c' "$PROJECT_ROOT/scripts/self_push.sh"
    /usr/bin/grep -qF 'scripts/check_improvements.py' "$PROJECT_ROOT/docs/factory/self-push.md"
    /usr/bin/grep -qF 'improvement record check' "$PROJECT_ROOT/docs/factory/self-push.md"
}
