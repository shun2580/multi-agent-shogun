#!/usr/bin/env bats
# scripts/export_tree.sh (cmd_541)。作り物の repo だけを使う。

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="${EXPORT_TREE_SCRIPT:-$REPO/scripts/export_tree.sh}"
    R="$(realpath "$BATS_TEST_TMPDIR")/root"
    P="$R/.work/cmd1_ashigaru1"
    T="$P/tree"
    export EXPORT_TREE_ROOT="$R"
    git init -q -b main "$R"
    git -C "$R" config user.name t
    git -C "$R" config user.email t@example.invalid
    printf '.work/\n.venv\n' >"$R/.gitignore"
    mkdir -p "$R/d"
    echo one >"$R/a.txt"
    echo bee >"$R/d/b.txt"
    echo '#!/bin/sh' >"$R/run.sh"
    chmod +x "$R/run.sh"
    git -C "$R" update-index --add --chmod=+x run.sh
    commit
    C1="$(git -C "$R" rev-parse HEAD)"
    echo two >"$R/a.txt"
    echo new >"$R/e.txt"
    git -C "$R" rm -q d/b.txt
    commit
    C2="$(git -C "$R" rev-parse HEAD)"
}

commit() {
    git -C "$R" ls-files -o -m --exclude-standard -z | git -C "$R" update-index --add -z --stdin
    git -C "$R" commit -q -m c
}

run_tool() { run bash "$TOOL" "$@"; }

make_patch() { # 名 古い字 新しい字 (a.txt を変える差)
    # git diff の形 (diff --git の頭)。この形は上の段の repo を見つけると黙って飛ばされる
    printf -- 'diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-%s\n+%s\n' "$2" "$3" >"$BATS_TEST_TMPDIR/$1"
}

@test "first export: the files, no .git, one marker line with the commit" {
    run_tool "$P" "$C1"
    [ "$status" -eq 0 ]
    [ "$(cat "$T/a.txt")" = one ]
    [ "$(cat "$T/d/b.txt")" = bee ]
    [ -x "$T/run.sh" ]
    [ ! -e "$T/.git" ]
    [ "$(cat "$T/.export_tree")" = "commit=$C1 patches=-" ]
    [ -z "$(find "$P/tmp" -maxdepth 1 -name '*stage.*')" ]
}

@test "HEAD and a relative place work" {
    cd "$R"
    run_tool .work/cmd1_ashigaru1/ HEAD
    [ "$status" -eq 0 ]
    [ "$(cat "$T/.export_tree")" = "commit=$C2 patches=-" ]
}

@test "second export writes over the same tree and drops the files the new version lost" {
    run_tool "$P" "$C1"
    before="$(stat -c %i "$T/run.sh")"
    run_tool "$P" "$C2"
    [ "$status" -eq 0 ]
    [ "$(cat "$T/a.txt")" = two ]
    [ -f "$T/e.txt" ]
    [ ! -e "$T/d" ]
    [ "$(stat -c %i "$T/run.sh")" = "$before" ]
    [[ "$output" == *"written=2 removed=1"* ]]
}

@test "a file added by hand stops the run, is named, and nothing changes" {
    run_tool "$P" "$C1"
    echo mine >"$T/notes.txt"
    run_tool "$P" "$C2"
    [ "$status" -eq 3 ]
    [[ "$output" == *"notes.txt"* ]]
    [ "$(cat "$T/notes.txt")" = mine ]
    [ "$(cat "$T/a.txt")" = one ]
    [ -f "$T/d/b.txt" ]
}

@test "a folder swapped for a link by hand stops the run and the link target is untouched" {
    run_tool "$P" "$C1"
    mkdir "$BATS_TEST_TMPDIR/outside"
    echo keep >"$BATS_TEST_TMPDIR/outside/b.txt"
    mv "$T/d" "$T/d.was"
    mv "$T/d.was/b.txt" "$BATS_TEST_TMPDIR/b.was"
    rmdir "$T/d.was"
    ln -s "$BATS_TEST_TMPDIR/outside" "$T/d"
    run_tool "$P" "$C2"
    [ "$status" -eq 3 ]
    [ "$(cat "$BATS_TEST_TMPDIR/outside/b.txt")" = keep ]
}

@test "a hand-edited file that the new version drops is not removed" {
    run_tool "$P" "$C1"
    echo changed >"$T/d/b.txt"
    run_tool "$P" "$C2"
    [ "$status" -eq 3 ]
    [ "$(cat "$T/d/b.txt")" = changed ]
}

@test "a hand-edited file that stays stops the run; --reset writes it back and names it" {
    run_tool "$P" "$C1"
    echo broken >"$T/a.txt"
    for rev in "$C1" "$C2"; do
        run_tool "$P" "$rev"
        [ "$status" -eq 3 ]
        [[ "$output" == *"--reset"*"a.txt"* ]]
        [ "$(cat "$T/a.txt")" = broken ]
        [ -f "$T/d/b.txt" ]
        [ ! -e "$T/e.txt" ]
    done
    run_tool --reset "$P" "$C1"
    [ "$status" -eq 0 ]
    [ "$(cat "$T/a.txt")" = one ]
    [[ "$output" == *"捨てた"*"a.txt"* ]]
}

@test "--reset also removes an edited file that the new version drops, but never an added one" {
    run_tool "$P" "$C1"
    echo changed >"$T/d/b.txt"
    run_tool "$P" "$C2" --reset
    [ "$status" -eq 0 ]
    [ ! -e "$T/d" ]
    echo mine >"$T/notes.txt"
    run_tool --reset "$P" "$C1"
    [ "$status" -eq 3 ]
    [ "$(cat "$T/notes.txt")" = mine ]
    [ "$(cat "$T/a.txt")" = two ]
}

@test "a hand edit that equals the new version is not a reason to stop" {
    run_tool "$P" "$C1"
    echo two >"$T/a.txt"
    run_tool "$P" "$C2"
    [ "$status" -eq 0 ]
}

@test "with --reset a file swapped for a link is replaced and the link target stays" {
    run_tool "$P" "$C1"
    echo keep >"$BATS_TEST_TMPDIR/victim"
    ln -sfn "$BATS_TEST_TMPDIR/victim" "$T/a.txt"
    run_tool "$P" "$C2"
    [ "$status" -eq 3 ]
    run_tool --reset "$P" "$C2"
    [ "$status" -eq 0 ]
    [ "$(cat "$BATS_TEST_TMPDIR/victim")" = keep ]
    [ ! -L "$T/a.txt" ]
    [ "$(cat "$T/a.txt")" = two ]
}

@test "a tree this tool did not write is left alone" {
    mkdir -p "$T"
    echo mine >"$T/a.txt"
    run_tool "$P" "$C1"
    [ "$status" -eq 3 ]
    [ "$(cat "$T/a.txt")" = mine ]
}

@test "paths outside a seat place are refused and nothing is made" {
    mkdir -p "$R/.work" "$BATS_TEST_TMPDIR/out"
    for bad in "$BATS_TEST_TMPDIR/out" "$R/.work/other" "$R/.work/cmd1_karo" "$R/.work/cmd1_ashigaru8" \
        "$R/.work/cmd1_ashigaru1_x" "$R/.work/cmd1_ashigaru1/sub" "$R/.work/cmd1_ashigaru1/../cmd2_gunshi" "$R"; do
        run_tool "$bad" "$C1"
        [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
    done
    [ -z "$(ls -A "$R/.work")" ]
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/out")" ]
}

@test "a place, its tmp or its tree that is a link is refused" {
    mkdir -p "$R/.work/real" "$BATS_TEST_TMPDIR/out"
    ln -s "$BATS_TEST_TMPDIR/out" "$R/.work/cmd1_ashigaru2"
    run_tool "$R/.work/cmd1_ashigaru2" "$C1"
    [ "$status" -eq 2 ]
    mkdir -p "$R/.work/cmd1_ashigaru3"
    ln -s "$BATS_TEST_TMPDIR/out" "$R/.work/cmd1_ashigaru3/tmp"
    run_tool "$R/.work/cmd1_ashigaru3" "$C1"
    [ "$status" -eq 2 ]
    mkdir -p "$P/tmp"
    ln -s "$BATS_TEST_TMPDIR/out" "$T"
    run_tool "$P" "$C1"
    [ "$status" -eq 2 ]
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/out")" ]
}

@test "patches are applied in order and their sha256 is in the marker" {
    make_patch p1 one middle
    make_patch p2 middle last
    run_tool "$P" "$C1" "$BATS_TEST_TMPDIR/p1" "$BATS_TEST_TMPDIR/p2"
    [ "$status" -eq 0 ]
    [ "$(cat "$T/a.txt")" = last ]
    s1="$(sha256sum "$BATS_TEST_TMPDIR/p1" | cut -d' ' -f1)"
    s2="$(sha256sum "$BATS_TEST_TMPDIR/p2" | cut -d' ' -f1)"
    [ "$(cat "$T/.export_tree")" = "commit=$C1 patches=$s1,$s2" ]
}

@test "a patch that does not apply changes nothing" {
    run_tool "$P" "$C1"
    make_patch bad nothing here
    run_tool "$P" "$C2" "$BATS_TEST_TMPDIR/bad"
    [ "$status" -eq 1 ]
    [ "$(cat "$T/a.txt")" = one ]
    [ -f "$T/d/b.txt" ]
    [ "$(cat "$T/.export_tree")" = "commit=$C1 patches=-" ]
    [ -z "$(find "$P/tmp" -maxdepth 1 -name '*stage.*')" ]
}

@test "an unknown commit is refused" {
    run_tool "$P" no-such-rev
    [ "$status" -eq 2 ]
    [ ! -e "$T" ]
}

@test "the .venv link is made, and it and __pycache__ do not stop the next run" {
    mkdir -p "$R/.venv/bin"
    run_tool "$P" "$C1"
    [ "$(readlink "$T/.venv")" = "$R/.venv" ]
    mkdir -p "$T/d/__pycache__"
    echo x >"$T/d/__pycache__/m.pyc"
    run_tool "$P" "$C1"
    [ "$status" -eq 0 ]
}

@test "a submodule folder becomes a link to the folder of the repository" {
    mkdir -p "$R/sub"
    echo part >"$R/sub/part.sh"
    git -C "$R" update-index --add --cacheinfo "160000,$C1,sub"
    git -C "$R" commit -q -m s
    run_tool "$P" HEAD
    [ "$status" -eq 0 ]
    [ "$(readlink "$T/sub")" = "$R/sub" ]
    run_tool "$P" HEAD
    [ "$status" -eq 0 ]
    [ "$(cat "$R/sub/part.sh")" = part ]
}

@test "a second run in the same place at the same time is refused" {
    run_tool "$P" "$C1"
    exec 8>"$P/tree.lock"
    flock 8
    run_tool "$P" "$C2"
    exec 8>&-
    [ "$status" -eq 1 ]
    [ "$(cat "$T/a.txt")" = one ]
}

add_patch() { # 名 路 中身 (新しい file を足す差)
    printf -- 'diff --git a/%s b/%s\nnew file mode 100644\n--- /dev/null\n+++ b/%s\n@@ -0,0 +1 @@\n+%s\n' \
        "$2" "$2" "$2" "$3" >"$BATS_TEST_TMPDIR/$1"
}

@test "a patch that writes under the .venv or a submodule link changes nothing outside" {
    mkdir -p "$R/.venv/bin" "$R/sub"
    echo cfg >"$R/.venv/pyvenv.cfg"
    echo part >"$R/sub/part.sh"
    git -C "$R" update-index --add --cacheinfo "160000,$C1,sub"
    git -C "$R" commit -q -m s
    add_patch new-venv .venv/evil.pth x
    add_patch over-venv .venv/pyvenv.cfg x
    add_patch new-sub sub/added.sh x
    add_patch mark .export_tree/x x
    for name in new-venv over-venv new-sub mark; do # 木が無い初回
        run_tool "$P" HEAD "$BATS_TEST_TMPDIR/$name"
        [ "$status" -eq 1 ] || { echo "first run took $name: $status"; return 1; }
        [[ "$output" == *"link の路か目印の下"* ]]
        [ ! -e "$T" ]
    done
    run_tool "$P" HEAD
    [ "$status" -eq 0 ]
    for name in new-venv over-venv new-sub mark; do # 2 度目から
        run_tool "$P" HEAD "$BATS_TEST_TMPDIR/$name"
        [ "$status" -eq 1 ] || { echo "second run took $name: $status"; return 1; }
        [[ "$output" == *"link の路か目印の下"* ]]
    done
    [ "$(ls -A "$R/.venv")" = "$(printf 'bin\npyvenv.cfg')" ]
    [ "$(cat "$R/.venv/pyvenv.cfg")" = cfg ]
    [ "$(ls -A "$R/sub")" = part.sh ]
    run_tool "$P" HEAD
    [ "$status" -eq 0 ]
}

@test "a link left at the fixed name manifest.new, or as the manifest, does not overwrite its target" {
    echo keep >"$BATS_TEST_TMPDIR/victim"
    run_tool "$P" "$C1"
    ln -s "$BATS_TEST_TMPDIR/victim" "$P/tree.manifest.new"
    mkdir -p "$P/tmp"
    ln -s "$BATS_TEST_TMPDIR/victim" "$P/tmp/tree.manifest.new"
    run_tool "$P" "$C2"
    [ "$status" -eq 0 ]
    [ "$(cat "$BATS_TEST_TMPDIR/victim")" = keep ]
    ln -sfn "$BATS_TEST_TMPDIR/victim" "$P/tree.manifest"
    run_tool "$P" "$C1"
    [ "$status" -eq 2 ]
    [ "$(cat "$BATS_TEST_TMPDIR/victim")" = keep ]
}

@test "a lock file that is a link is refused and its target is not made" {
    mkdir -p "$P" "$BATS_TEST_TMPDIR/out"
    ln -s "$BATS_TEST_TMPDIR/out/lock" "$P/tree.lock"
    run_tool "$P" "$C1"
    [ "$status" -eq 2 ]
    [ ! -e "$BATS_TEST_TMPDIR/out/lock" ]
    [ ! -e "$T" ]
}

@test "a link to .venv that points elsewhere is named and not kept" {
    mkdir -p "$R/.venv/bin" "$BATS_TEST_TMPDIR/other"
    run_tool "$P" "$C1"
    ln -sfn "$BATS_TEST_TMPDIR/other" "$T/.venv"
    run_tool "$P" "$C1"
    [ "$status" -eq 3 ]
    [[ "$output" == *".venv"* ]]
}

@test "a folder becomes a file even with __pycache__ left in it" {
    mkdir -p "$R/pkg/deep"
    echo m >"$R/pkg/deep/m.py"
    echo n >"$R/other"
    commit
    Ca="$(git -C "$R" rev-parse HEAD)"
    git -C "$R" rm -q -r pkg
    echo flat >"$R/pkg"
    commit
    Cb="$(git -C "$R" rev-parse HEAD)"
    run_tool "$P" "$Ca"
    mkdir -p "$T/pkg/__pycache__" "$T/pkg/deep/__pycache__" "$T/pkg/empty"
    echo x >"$T/pkg/__pycache__/i.cpython-312.pyc"
    echo x >"$T/pkg/deep/__pycache__/m.cpython-312.pyc.123"
    run_tool "$P" "$Cb"
    [ "$status" -eq 0 ]
    [ "$(cat "$T/pkg")" = flat ]
    run_tool "$P" "$Ca"
    [ "$status" -eq 0 ]
    [ "$(cat "$T/pkg/deep/m.py")" = m ]
}

@test "a folder of caches only, where a new file goes, is cleared" {
    run_tool "$P" "$C1"
    mkdir -p "$T/e.txt/__pycache__" "$T/e.txt/empty"
    echo x >"$T/e.txt/__pycache__/e.pyc"
    run_tool "$P" "$C2"
    [ "$status" -eq 0 ]
    [ "$(cat "$T/e.txt")" = new ]
}

@test "a folder that goes away takes its __pycache__ with it" {
    run_tool "$P" "$C1"
    mkdir -p "$T/d/__pycache__"
    echo x >"$T/d/__pycache__/b.pyc"
    run_tool "$P" "$C2"
    [ "$status" -eq 0 ]
    [ ! -e "$T/d" ]
}

@test "a path that cannot be cleared stops the run before anything is written" {
    run_tool "$P" "$C1"
    mkdir -p "$T/e.txt/__pycache__"
    ln -s /nonexistent "$T/e.txt/__pycache__/l"
    run_tool "$P" "$C2"
    [ "$status" -eq 1 ]
    [[ "$output" == *"書けない路"*"e.txt"* ]]
    [ "$(cat "$T/a.txt")" = one ]
    [ -f "$T/d/b.txt" ]
    [ "$(cat "$T/.export_tree")" = "commit=$C1 patches=-" ]
}

@test "a run cut in the middle of writing is put right by the next run, to either version" {
    mkdir -p "$R/z"
    echo 1 >"$R/z/f"
    commit
    Ca="$(git -C "$R" rev-parse HEAD)"
    echo three >"$R/a.txt"
    echo 2 >"$R/z/f"
    commit
    Cb="$(git -C "$R" rev-parse HEAD)"
    run_tool "$P" "$Ca"
    chmod 555 "$T/z"
    run_tool "$P" "$Cb"
    chmod 755 "$T/z"
    [ "$status" -eq 1 ]
    [[ "$output" == *"書く途中"* ]]
    [ "$(cat "$T/a.txt")" = three ]
    [ "$(cat "$T/z/f")" = 1 ]
    run_tool "$P" "$Ca"
    [ "$status" -eq 0 ]
    [ "$(cat "$T/a.txt")" = two ]
}

@test "stage folders left by a cut run are removed, and only those of this tool's own shape" {
    mkdir -p "$P/tmp/export_tree.stage.abc_1234/tree" "$P/tmp/export_tree.stage.mine" "$P/tmp/stage.abcd1234" \
        "$BATS_TEST_TMPDIR/out"
    echo keep >"$BATS_TEST_TMPDIR/out/k"
    ln -s "$BATS_TEST_TMPDIR/out" "$P/tmp/export_tree.stage.linkxxxx"
    run_tool "$P" "$C1"
    [ "$status" -eq 0 ]
    [ ! -e "$P/tmp/export_tree.stage.abc_1234" ]
    [ -d "$P/tmp/export_tree.stage.mine" ]
    [ -d "$P/tmp/stage.abcd1234" ]
    [ -L "$P/tmp/export_tree.stage.linkxxxx" ]
    [ "$(cat "$BATS_TEST_TMPDIR/out/k")" = keep ]
}

@test "GIT_DIR, GIT_WORK_TREE and GIT_INDEX_FILE of the caller do not change what is exported" {
    O="$BATS_TEST_TMPDIR/other-repo"
    git init -q -b main "$O"
    git -C "$O" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m o
    GIT_DIR="$O/.git" GIT_WORK_TREE="$O" GIT_INDEX_FILE="$O/idx" run_tool "$P" HEAD
    [ "$status" -eq 0 ]
    [ "$(cat "$T/.export_tree")" = "commit=$C2 patches=-" ]
    [ "$(cat "$T/a.txt")" = two ]
}

@test "a version with no files is a failure and the tree stays" {
    run_tool "$P" "$C1"
    E="$(git -C "$R" commit-tree -m e "$(git -C "$R" mktree </dev/null)")"
    run_tool "$P" "$E"
    [ "$status" -eq 1 ]
    [[ "$output" == *"file が 0"* ]]
    [ "$(cat "$T/a.txt")" = one ]
}

@test "the tree, its manifest and its lock are outside tmp" {
    run_tool "$P" "$C1"
    [ -d "$P/tree" ]
    [ -f "$P/tree.manifest" ]
    [ -f "$P/tree.lock" ]
    [ -z "$(ls -A "$P/tmp")" ]
}
