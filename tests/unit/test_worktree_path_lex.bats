#!/usr/bin/env bats
# Tests for lib/worktree_path_lex.py (subtask_458c, cmd_458): the lexer, command walk and path helpers that
# scripts/pretooluse_rm_guard.sh and scripts/pretooluse_outside_write_guard.sh share.
# The two guards' own tests (tests/pretooluse_rm_guard.bats, tests/unit/test_pretooluse_outside_write_guard.bats)
# prove that what they judge did not change; these tests pin the shared parts themselves. Nothing is written.

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    LIB="$REPO/lib"
}

# py <code>: run python (isolated) with the lib on the path; the code prints what the test compares
py() {
    run python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import worktree_path_lex as L
'"$1" "$LIB"
}

@test "lex: the rm guard form drops a redirect target, the redirects form returns it after its command" {
    py 'print(len(L.lex("echo a > /tmp/x"))); print([i[0] for i in L.lex("echo a > /tmp/x", redirects=True)])'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "1" ]
    [ "${lines[1]}" = "['cmd', 'redir']" ]
}

@test "lex: the redirect operators are told apart" {
    py 'print([i[1] for i in L.lex("a > b >> c >| d &> e &>> f >&g <h <&0 <>i <<<j 2>&1", redirects=True) if i[0] == "redir"])'
    [ "$status" -eq 0 ]
    [ "$output" = "['>', '>>', '>|', '&>', '&>>', '>&', '<', '<&', '<>', '<<<', '>&']" ]
}

@test "lex: a descriptor number is not a word, a quoted > and a heredoc body are not redirects" {
    py 'print(L.lex("echo a 2> x", redirects=True)[0][1] == [[("lit", "echo", False)], [("lit", "a", False)]])
print([i[0] for i in L.lex("echo \"a > b\" ; cat <<EOT\na > b\nEOT", redirects=True) if i[0] == "redir"])'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "True" ]
    [ "${lines[1]}" = "[]" ]
}

@test "lex: a bare (( ... )) is dropped only in the redirects form" {
    py 'print([i[0] for i in L.lex("(( a > b )); echo c", redirects=True)])
print([i for i in L.lex("(( a > b ))") if i == ("op", "(")])'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "['op', 'cmd']" ]
    [ "${lines[1]}" = "[('op', '('), ('op', '(')]" ]
}

@test "lex: by default any shell on the heredoc line makes its body shell text, heredoc_owner_only asks the reader" {
    py 'for s in ("bash x; cat <<EOF\necho a\nEOF\n", "cat <<EOF | tee f | bash\necho a\nEOF\n"):
    print([i[0] for i in L.lex(s)].count("nested"), [i[0] for i in L.lex(s, heredoc_owner_only=True)].count("nested"))'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "1 0" ]
    [ "${lines[1]}" = "1 1" ]
}

@test "lex: a quote that does not close raises Unparsable" {
    py 'try:
    L.lex("echo \"a")
except L.Unparsable as e:
    print("unparsable")'
    [ "$status" -eq 0 ]
    [ "$output" = "unparsable" ]
}

@test "resolve: a variable assigned earlier is read, an unknown one and a glob are not plain" {
    py 'st = L.State("/w", {"A": "/x"})
w = lambda s: L.lex("echo " + s)[0][1][1]
print(L.resolve(w("$A/b"), st))
print(L.resolve(w("$B/b"), st))
print(L.resolve(w("a*"), st))
print(L.resolve(w("$PWD/q"), st))'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "[('/x/b', '/x/b', False)]" ]
    [ "${lines[1]}" = "None" ]
    [ "${lines[2]}" = "[('a*', 'a*', True)]" ]
    [ "${lines[3]}" = "[('/w/q', '/w/q', False)]" ]
}

@test "fold_path: .. is folded by letters, a symlink is never followed, ~user and an empty text are unknown" {
    py 'print(L.fold_path("a/../b", "/w")); print(L.fold_path("/w/../../x", "/anywhere")); print(L.fold_path("//t//x", "/w"))
print(L.fold_path("~root/x", "/w")); print(L.fold_path("", "/w")); print(L.fold_path("a", None))'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "/w/b" ]
    [ "${lines[1]}" = "/x" ]
    [ "${lines[2]}" = "/t/x" ]
    [ "${lines[3]}" = "None" ]
    [ "${lines[4]}" = "None" ]
    [ "${lines[5]}" = "None" ]
}

@test "apply_cd: the norm function decides how a path is read; a bare cd, cd - and an unknown target" {
    py 'st = L.State("/w")
args = lambda s: L.lex("cd " + s)[0][1][1:]
fold = lambda p: p.rstrip("/") or "/"
L.apply_cd(st, args("sub"), False, fold); print(st.cwd)
L.apply_cd(st, args("/abs"), False, fold); print(st.cwd)
L.apply_cd(st, args("-"), False, fold); print(st.cwd)
L.apply_cd(st, args(""), False, fold, home="/h"); print(st.cwd)
L.apply_cd(st, args("$NOPE"), False, fold); print(st.cwd)
st = L.State("/w"); L.apply_cd(st, args("/other"), True, fold); print(st.cwd)'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "/w/sub" ]
    [ "${lines[1]}" = "/abs" ]
    [ "${lines[2]}" = "None" ]
    [ "${lines[3]}" = "/h" ]
    [ "${lines[4]}" = "None" ]
    [ "${lines[5]}" = "None" ]
}

@test "analyze: a cd in a pipeline stage or a ( ) group does not leak, a loop body that cd's leaves the directory unknown" {
    py 'seen = []
def run_cmd(words, st, prev_op, depth):
    while words and L.unq_text(words[0]) in L.KEYWORDS:
        words = words[1:]
    seen.append((L.lit_text(words[0]), st.cwd))
    if L.lit_text(words[0]) == "cd":
        L.apply_cd(st, words[1:], False, lambda p: p)
    return []
L.analyze("cd /a | cat; probe1; (cd /b; probe2); probe3; for f in 1; do cd /c; done; probe4", L.State("/w"), run_cmd)
print([x for x in seen if x[0].startswith("probe")])'
    [ "$status" -eq 0 ]
    [ "$output" = "[('probe1', '/w'), ('probe2', '/b'), ('probe3', '/w'), ('probe4', None)]" ]
}

@test "analyze: a redirect is judged in the directory of its command, and heredoc bodies run by a shell are followed only on request" {
    py 'got = []
def run_cmd(words, st, prev_op, depth):
    if L.lit_text(words[0]) == "cd":
        L.apply_cd(st, words[1:], False, lambda p: p)
    return []
def on_redir(op, word, st):
    got.append((op, L.lit_text(word), st.cwd)); return []
L.analyze("cd /a && echo x > f; (cd /b) > g; bash <<EOT\necho y > h\nEOT", L.State("/w"), run_cmd, 0, on_redir, follow_nested=False)
print(got)
got.clear()
L.analyze("bash <<EOT\necho y > h\nEOT", L.State("/w"), run_cmd, 0, on_redir, follow_nested=True)
print(got)'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "[('>', 'f', '/a'), ('>', 'g', '/a')]" ]
    [ "${lines[1]}" = "[('>', 'h', '/w')]" ]
}

@test "analyze: walk_subs walks the commands inside \$( ), backticks, <( ) and >( ) of words and redirect targets; off by default" {
    py 'def probe(walk):
    got = []
    def run_cmd(words, st, prev_op, depth):
        if L.lit_text(words[0]) == "cd":
            L.apply_cd(st, words[1:], False, lambda p: p)
        return []
    def on_redir(op, word, st):
        got.append((L.lit_text(word), st.cwd)); return []
    L.analyze("cd /a; tee >(cat > o1) $(echo x > o2) `echo y > o3` < <(echo z); echo q > >(cat > o4); echo $(cd /b); echo r > o5", L.State("/w"), run_cmd, 0, on_redir, walk_subs=walk)
    return got
print(probe(False))
print(probe(True))'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "[(None, '/a'), (None, '/a'), ('o5', '/a')]" ]
    [ "${lines[1]}" = "[('o1', '/a'), ('o2', '/a'), ('o3', '/a'), (None, '/a'), ('o4', '/a'), (None, '/a'), ('o5', '/a')]" ]
}

@test "analyze: a cd inside a substitution does not leak into the caller, and the rm guard form (walk_subs off) is unchanged" {
    py 'seen = []
def run_cmd(words, st, prev_op, depth):
    seen.append((L.lit_text(words[0]), st.cwd))
    if L.lit_text(words[0]) == "cd":
        L.apply_cd(st, words[1:], False, lambda p: p)
    return []
L.analyze("echo $(cd /b; probe_in); probe_out", L.State("/w"), run_cmd, walk_subs=True)
print([x for x in seen if x[0].startswith("probe")])
seen.clear()
L.analyze("echo $(cd /b; probe_in); probe_out", L.State("/w"), run_cmd)
print([x for x in seen if x[0].startswith("probe")])'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "[('probe_in', '/b'), ('probe_out', '/w')]" ]
    [ "${lines[1]}" = "[('probe_out', '/w')]" ]
}

@test "analyze: nesting deeper than MAX_DEPTH raises Unparsable" {
    py 'try:
    L.analyze("echo", L.State("/w"), lambda *a: [], L.MAX_DEPTH + 1)
except L.Unparsable:
    print("deep")'
    [ "$status" -eq 0 ]
    [ "$output" = "deep" ]
}

@test "find_root: CLAUDE_PROJECT_DIR wins, then the git toplevel, norm is applied" {
    CLAUDE_PROJECT_DIR="$REPO" py 'print(L.find_root("/", "x/y.sh", lambda p: "N:" + p))'
    [ "$status" -eq 0 ]
    [ "$output" = "N:$REPO" ]
    unset CLAUDE_PROJECT_DIR
    py 'print(L.find_root("'"$REPO"'", "x/y.sh", lambda p: "N:" + p))'
    [ "$status" -eq 0 ]
    [[ "$output" == N:/* ]]
}

@test "both guards import this one module" {
    run grep -c 'import worktree_path_lex\|from worktree_path_lex import' "$REPO/scripts/pretooluse_rm_guard.sh" "$REPO/scripts/pretooluse_outside_write_guard.sh"
    [ "${lines[0]##*:}" -ge 1 ]
    [ "${lines[1]##*:}" -ge 1 ]
}

@test "neither guard keeps a copy of the lexer or of the command walk" {
    run grep -c '^def lex(\|^def tokenize(\|^def match_close(\|^def skip_paren(\|^class State' "$REPO/scripts/pretooluse_rm_guard.sh" "$REPO/scripts/pretooluse_outside_write_guard.sh"
    [ "${lines[0]##*:}" -eq 0 ]
    [ "${lines[1]##*:}" -eq 0 ]
}

@test "lex: only heredoc_closed_groups looks past a closed group, the rm guard form does not" {
    py 's = "(true); bash x; cat <<EOF\necho a\nEOF\n"
for kw in ({}, {"heredoc_closed_groups": True}):
    print([i[0] for i in L.lex(s, heredoc_owner_only=True, **kw)].count("nested"))'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "1" ]
    [ "${lines[1]}" = "0" ]
}

@test "analyze: a closed group is looked past only when asked, so the rm guards still read the body" {
    py 's = "(true); bash x; cat <<EOF\nrm a\nEOF\n"
for kw in ({}, {"heredoc_closed_groups": True}):
    seen = []
    L.analyze(s, L.State("/w"), lambda w, st, op, d: seen.append(L.lit_text(w[0])) or [], heredoc_owner_only=True, **kw)
    print("rm" in seen)'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "True" ]
    [ "${lines[1]}" = "False" ]
}

@test "lex: a shell inside a >( ) of the heredoc line makes the body shell text in every form, <( ) does not" {
    py 'for s in ("cat <<E > >(bash)\nrm a\nE\n", "cat <<E > >(tee f)\nrm a\nE\n", "cat <<E | diff - <(bash x)\nrm a\nE\n"):
    print([[i[0] for i in L.lex(s, **kw)].count("nested") for kw in ({}, {"heredoc_owner_only": True})])
print(L.procsub_runs_shell("a $(b >(c " * 9 + ")" * 18))
print(L.procsub_runs_shell("cat <<X"))
s = "cat <<E > >(bash)\necho \"\nE\nrm a\n"
rm = lambda w, st, op, d: ["rm"] if L.lit_text(w[0]) == "rm" else []
print(L.analyze(s, L.State("/w"), rm))
for t, kw in ((s, {"heredoc_closed_groups": True}), (s[:-5], {})):
    try:
        print(L.analyze(t, L.State("/w"), rm, **kw))
    except L.Unparsable:
        print("unparsable")'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "[1, 1]" ]
    [ "${lines[1]}" = "[0, 0]" ]
    [ "${lines[2]}" = "[0, 0]" ]
    [ "${lines[3]}" = "True" ]
    [ "${lines[4]}" = "True" ]
    # an unreadable body keeps the reasons of the rest; with none it raises, except for the total cap
    [ "${lines[5]}" = "['rm']" ]
    [ "${lines[6]}" = "['rm']" ]
    [ "${lines[7]}" = "unparsable" ]
}

@test "lex: a heredoc body inside a <( ) is shell text only for a command that runs its input" {
    py 'h = " <(cat <<E\nrm a\nE\n)"
for c in ("bash", "source", ".", "time . ", "X=1 builtin source", "diff", "find .", "echo source"):
    print(sum(i[0] == "nested" for i in L.lex(c + h)), end="")
print()
print(L.heredoc_bodies("cat <<E\nx\nE\ny \"$(cat <<F\nz\nF\n)\""))
print(L.heredoc_bodies("cat \""), L.heredoc_bodies("x", L.MAX_DEPTH + 1))'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "11111000" ]
    [ "${lines[1]}" = "['x', 'z']" ]
    [ "${lines[2]}" = "[\"'\"] [\"'\"]" ]
}

@test "lex: only the arguments of eval and the -c string of a shell are words run as shell text" {
    py 'for c in ("eval a b", "if ! eval a", "X=1 builtin eval a", "bash -c a b", "env sh -lc a", "bash -eo pipefail -c a",
          "bash --rcfile f -c -e -- a", "bash s -c a", "bash -e s", "bash --norc s", "git commit -m a", "echo eval a"):
    words = L.lex(c)[0][1]
    print([L.lit_text(w) for w in L.code_words(words)])
for c in ("source /dev/stdin", ". -- /dev/fd/0 x", "command . /proc/self/fd/0", "source f /dev/stdin", "source", "cat /dev/stdin"):
    print(int(L.sources_stdin(L.lex(c)[0][1])), end="")'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "['a', 'b']" ]
    [ "${lines[1]}" = "['a']" ]
    [ "${lines[2]}" = "['a']" ]
    [ "${lines[3]}" = "['a']" ]
    [ "${lines[4]}" = "['a']" ]
    [ "${lines[5]}" = "['a']" ]
    [ "${lines[6]}" = "['a']" ]
    [ "${lines[7]}" = "[]" ]
    [ "${lines[8]}" = "[]" ]
    [ "${lines[9]}" = "[]" ]
    [ "${lines[10]}" = "[]" ]
    [ "${lines[11]}" = "[]" ]
    [ "${lines[12]}" = "111000" ]
}
