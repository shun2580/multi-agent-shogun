#!/usr/bin/env bats

# Tests for the copies that scripts/work_gc.sh keeps: git copies inside the things it removes (tmp/ included),
# remotes that point to the same machine, and copies that lend objects to copies that stay.
# Everything runs in a fake root under BATS_TEST_TMPDIR (WORK_GC_ROOT / WORK_GC_SESSIONS_DIR). The real .work is not
# touched. Nothing here calls rm; BATS removes BATS_TEST_TMPDIR itself.

bats_require_minimum_version 1.5.0

setup() {
  export WORK_GC_ROOT="$BATS_TEST_TMPDIR/root"
  export WORK_GC_SESSIONS_DIR="$BATS_TEST_TMPDIR/sessions"
  unset WORK_GC_ARCHIVE_DIR WORK_GC_SCRIPT WORK_GC_TIMEOUT WORK_GC_SCAN_TIMEOUT
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  R="$WORK_GC_ROOT"
  W="$R/.work"
  P="$W/cmd900_ashigaru1"
  T="$P/tmp"
  GC="$BATS_TEST_DIRNAME/../../scripts/work_gc.sh"
  mkdir -p "$T" "$R/queue/tasks" "$R/queue/archive/cmds" "$R/config" "$WORK_GC_SESSIONS_DIR"
  echo "evidence" >"$P/evidence.txt"
  # cmd_900 is closed (in the archive, not in the ledger); cmd_901 is open
  printf "commands:\n- id: cmd_900\n  status: done\n  completed_at: '%s'\n" "$(date +%Y-%m-%dT%H:%M:%S%:z)" \
    >"$R/queue/archive/cmds/cmd_900.yaml"
  printf 'commands:\n- id: cmd_901\n  status: in_progress\n' >"$R/queue/shogun_to_karo.yaml"
  # one origin outside .work that stays: copies cloned from it are pushed and clean
  ORIGIN="$BATS_TEST_TMPDIR/origin.git"
  git init -q --bare -b main "$ORIGIN"
  git clone -q "$ORIGIN" "$BATS_TEST_TMPDIR/seed" 2>/dev/null
  echo hello >"$BATS_TEST_TMPDIR/seed/a.txt"
  git -C "$BATS_TEST_TMPDIR/seed" add a.txt
  commit "$BATS_TEST_TMPDIR/seed" init
  git -C "$BATS_TEST_TMPDIR/seed" push -q -u origin main 2>/dev/null
}

teardown() {
  chmod -R u+rwx "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

commit() { git -C "$1" -c commit.gpgsign=false commit -q -m "$2"; }
# a clean, pushed clone at $1
clone() { mkdir -p "$(dirname "$1")"; git clone -q "$ORIGIN" "$1" 2>/dev/null; }
# a local commit in $1
local_commit() { echo "$RANDOM" >"$1/local.txt"; git -C "$1" add local.txt; commit "$1" local; }
# the tsv of the last run (its "tsv: " line); runs within one second get names whose order is not the order they ran in
latest_tsv() {
  local t; t=$(sed -n 's/^tsv: //p' <<<"${output:-}" | tail -n 1)
  [ -n "$t" ] || t=$(ls -1 "$R"/logs/work_gc/*.tsv | tail -n 1)
  echo "$t"
}
sweep() { run bash "$GC" --apply --cmd 900; }
# the row of the tsv for path $1 says it was kept for a reason that contains $2
kept_for() { awk -F'\t' -v p="$1" '$1 == p && $3 ~ /^残した/ { print $4 }' "$(latest_tsv)" | grep -qF -- "$2"; }
no_failure() { [ "$(grep -c $'\t失敗\t' "$(latest_tsv)")" -eq 0 ]; }

# --- copies inside tmp/ -----------------------------------------------------------

@test "k1) tmp/: copies with changes, untracked files, a stash or unpushed commits stay; a clean copy and other files go" {
  clone "$T/clean"
  clone "$T/changed"; echo more >>"$T/changed/a.txt"
  clone "$T/staged"; echo more >>"$T/staged/a.txt"; git -C "$T/staged" add a.txt
  clone "$T/untracked"; echo new >"$T/untracked/new.txt"
  clone "$T/stashed"; echo s >>"$T/stashed/a.txt"; git -C "$T/stashed" stash -q
  clone "$T/unpushed"; local_commit "$T/unpushed"
  clone "$T/deep/er/unpushed"; local_commit "$T/deep/er/unpushed"
  echo scratch >"$T/scratch.txt"; echo scratch >"$T/deep/scratch.txt"; echo h >"$T/.hidden"
  sweep
  [ "$status" -eq 0 ]
  [ ! -e "$T/clean" ] && [ ! -e "$T/scratch.txt" ] && [ ! -e "$T/deep/scratch.txt" ] && [ ! -e "$T/.hidden" ]
  [ -f "$T/changed/a.txt" ] && [ -f "$T/staged/a.txt" ] && [ -f "$T/untracked/new.txt" ]
  [ -d "$T/stashed/.git" ] && [ -f "$T/unpushed/local.txt" ] && [ -f "$T/deep/er/unpushed/local.txt" ]
  kept_for "$T/changed" '変更'
  kept_for "$T/untracked" '変更'
  kept_for "$T/stashed" 'stash が在る'
  kept_for "$T/unpushed" 'push しておらぬ commit'
  kept_for "$T/deep/er/unpushed" 'push しておらぬ commit'
  grep -q "^$T/scratch.txt"$'\t'"[0-9]*"$'\t'"消した"$'\t'"使い捨ての tmp/.*残す写しは除く" "$(latest_tsv)"
  no_failure
}

@test "k2) tmp/: commits on a detached HEAD, on a deleted branch (reflog only) and under a local tag are unpushed" {
  clone "$T/detached"; git -C "$T/detached" checkout -q --detach; local_commit "$T/detached"
  clone "$T/reflog"; git -C "$T/reflog" checkout -q -b side; local_commit "$T/reflog"
  git -C "$T/reflog" checkout -q main; git -C "$T/reflog" branch -q -D side
  clone "$T/tagged"; git -C "$T/tagged" checkout -q -b side; local_commit "$T/tagged"
  git -C "$T/tagged" tag keepme; git -C "$T/tagged" checkout -q main
  clone "$T/noreflog"
  git -C "$T/noreflog" tag only "$(git -C "$T/noreflog" commit-tree -m only -p HEAD 'HEAD^{tree}')"
  sweep
  [ "$status" -eq 0 ]
  kept_for "$T/detached" 'push しておらぬ commit'
  kept_for "$T/reflog" 'push しておらぬ commit'
  kept_for "$T/tagged" 'push しておらぬ commit'
  kept_for "$T/noreflog" 'push しておらぬ commit'
  [ -d "$T/detached/.git" ] && [ -d "$T/reflog/.git" ] && [ -d "$T/tagged/.git" ]
}

@test "k3) tmp/: a change hidden by assume-unchanged or skip-worktree keeps the copy; showUntrackedFiles=no does not hide files" {
  clone "$T/assume"; git -C "$T/assume" update-index --assume-unchanged a.txt; echo x >>"$T/assume/a.txt"
  clone "$T/skip"; git -C "$T/skip" update-index --skip-worktree a.txt; echo x >>"$T/skip/a.txt"
  clone "$T/noshow"; git -C "$T/noshow" config status.showUntrackedFiles no; echo n >"$T/noshow/new.txt"
  sweep
  [ "$status" -eq 0 ]
  kept_for "$T/assume" '変更を見ない'
  kept_for "$T/skip" '変更を見ない'
  kept_for "$T/noshow" '変更'
  [ -f "$T/assume/a.txt" ] && [ -f "$T/skip/a.txt" ] && [ -f "$T/noshow/new.txt" ]
}

# --- remotes ------------------------------------------------------------------------

@test "k4) a remote that is inside .work, gone, missing or doubled keeps the copy" {
  git init -q --bare "$W/cmd901_gunshi/inside.git"
  clone "$T/inside"; git -C "$T/inside" remote set-url origin "$W/cmd901_gunshi/inside.git"
  clone "$T/relative"; git -C "$T/relative" remote set-url origin "../../../cmd901_gunshi/inside.git"
  clone "$T/fileurl"; git -C "$T/fileurl" remote set-url origin "file://$W/cmd901_gunshi/inside.git"
  clone "$T/pushurl"; git -C "$T/pushurl" remote set-url --push origin "$W/cmd901_gunshi/inside.git"
  ln -s "$W/cmd901_gunshi/inside.git" "$BATS_TEST_TMPDIR/door.git"
  clone "$T/link"; git -C "$T/link" remote set-url origin "$BATS_TEST_TMPDIR/door.git"
  clone "$T/gone"; git -C "$T/gone" remote set-url origin "$BATS_TEST_TMPDIR/nowhere.git"
  clone "$T/none"; git -C "$T/none" remote remove origin
  clone "$T/two"; git -C "$T/two" remote add second "https://example.invalid/b.git"
  clone "$T/helper"; git -C "$T/helper" remote set-url origin "ext::sh -c true"
  sweep
  [ "$status" -eq 0 ]
  local n
  for n in inside relative fileurl pushurl link; do kept_for "$T/$n" 'remote が .work の中を指す'; done
  kept_for "$T/gone" 'remote の指し先が無い'
  kept_for "$T/none" 'remote が無い'
  kept_for "$T/two" 'remote が 2 つ以上'
  kept_for "$T/helper" 'remote の指し先を読めぬ'
  for n in inside relative fileurl pushurl link gone none two helper; do [ -f "$T/$n/a.txt" ]; done
  no_failure
}

@test "k5) a remote on another machine, or a repository outside .work that is still there, does not keep a clean copy" {
  clone "$T/https"; git -C "$T/https" remote set-url origin "https://example.invalid/a.git"
  clone "$T/ssh"; git -C "$T/ssh" remote set-url origin "ssh://git@example.invalid/a.git"
  clone "$T/scp"; git -C "$T/scp" remote set-url origin "git@example.invalid:a/b.git"
  clone "$T/outside"
  clone "$T/outside_file"; git -C "$T/outside_file" remote set-url origin "file://$ORIGIN"
  echo scratch >"$T/scratch.txt"
  sweep
  [ "$status" -eq 0 ]
  [ ! -e "$T" ]
  [ -f "$P/evidence.txt" ]
}

@test "k6) outside tmp/ too: a clean clone whose remote is inside .work or gone stays in an old dir" {
  git init -q --bare "$W/cmd901_gunshi/inside.git"
  clone "$W/oldclone_in"; git -C "$W/oldclone_in" remote set-url origin "$W/cmd901_gunshi/inside.git"
  clone "$W/oldclone_gone"; git -C "$W/oldclone_gone" remote set-url origin "$BATS_TEST_TMPDIR/nowhere.git"
  clone "$W/oldclone_ok"
  find "$W" -exec touch -h -d '30 days ago' {} +
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/oldclone_in/a.txt" ] && [ -f "$W/oldclone_gone/a.txt" ]
  [ ! -e "$W/oldclone_ok" ]
  kept_for "$W/oldclone_in" 'remote が .work の中を指す'
  kept_for "$W/oldclone_gone" 'remote の指し先が無い'
}

# --- looking at a copy runs nothing of the copy -------------------------------------

@test "k7) a copy with a filter in its config stays and the filter is not run; fsmonitor and hooks are not run" {
  clone "$T/filtered"
  git -C "$T/filtered" config filter.spy.clean "touch $BATS_TEST_TMPDIR/filter_ran; cat"
  echo '* filter=spy' >"$T/filtered/.git/info/attributes"
  touch -d '1 hour ago' "$T/filtered/a.txt"
  clone "$T/monitored"
  printf '#!/bin/sh\ntouch %q\n' "$BATS_TEST_TMPDIR/monitor_ran" >"$BATS_TEST_TMPDIR/monitor.sh"
  chmod +x "$BATS_TEST_TMPDIR/monitor.sh"
  git -C "$T/monitored" config core.fsmonitor "$BATS_TEST_TMPDIR/monitor.sh"
  sweep
  [ "$status" -eq 0 ]
  kept_for "$T/filtered" 'filter の設定'
  [ ! -e "$BATS_TEST_TMPDIR/filter_ran" ]
  [ ! -e "$BATS_TEST_TMPDIR/monitor_ran" ]
  [ ! -e "$T/monitored" ]
}

# --- shapes that are not a plain clone ------------------------------------------------

@test "k8) .git as a file or a symlink, an unreadable .git, and a bare repository stay" {
  clone "$T/sep_src"
  mkdir -p "$T/gitfile" "$T/gitlink" "$T/broken/.git"
  echo "gitdir: $T/sep_src/.git" >"$T/gitfile/.git"
  ln -s "$T/sep_src/.git" "$T/gitlink/.git"
  echo w >"$T/broken/work.txt"
  # the broken one sits inside a repository that ignores it: it must not be judged through the parent
  git init -q "$R"
  echo '/.work/' >"$R/.git/info/exclude"
  git -C "$R" -c commit.gpgsign=false commit -q --allow-empty -m root
  git init -q --bare "$T/bare.git"
  git -C "$BATS_TEST_TMPDIR/seed" push -q "$T/bare.git" main 2>/dev/null
  echo scratch >"$T/scratch.txt"
  sweep
  [ "$status" -eq 0 ]
  kept_for "$T/gitfile" '.git が file'
  kept_for "$T/gitlink" '.git が symlink'
  kept_for "$T/broken" '失敗(確かめられぬ)'
  kept_for "$T/bare.git" 'remote が無い'
  [ -f "$T/gitfile/.git" ] && [ -L "$T/gitlink/.git" ] && [ -f "$T/broken/work.txt" ] && [ -f "$T/bare.git/HEAD" ]
  [ ! -e "$T/scratch.txt" ]
}

@test "k9) a copy that lends to a worktree outside itself stays; a worktree inside the copy does not hold it" {
  clone "$T/lends"; git -C "$T/lends" worktree add -q --detach "$W/cmd901_gunshi/wt"
  clone "$T/self"; echo '/inner/' >>"$T/self/.git/info/exclude"; git -C "$T/self" worktree add -q --detach "$T/self/inner"
  sweep
  [ "$status" -eq 0 ]
  kept_for "$T/lends" '外の worktree'
  [ -f "$T/lends/a.txt" ]
  # the linked worktree inside "self" has a .git file, so "self" stays as a whole
  [ -f "$T/self/inner/.git" ] && [ -f "$T/self/a.txt" ]
}

@test "k10) a clean clone that holds a kept copy stays as a whole" {
  clone "$T/outer"; echo '/nested/' >>"$T/outer/.git/info/exclude"
  clone "$T/outer/nested"; local_commit "$T/outer/nested"
  echo scratch >"$T/scratch.txt"
  sweep
  [ "$status" -eq 0 ]
  [ -f "$T/outer/a.txt" ] && [ -f "$T/outer/nested/local.txt" ]
  kept_for "$T/outer" '中に残す写しが在る'
  [ ! -e "$T/scratch.txt" ]
}

# --- dependencies and caches around kept copies ---------------------------------------

@test "k11) ignored dependencies inside a kept copy still go, and a dependency dir that holds a kept copy goes around it" {
  clone "$T/dirty"; echo '/node_modules/' >>"$T/dirty/.git/info/exclude"
  mkdir -p "$T/dirty/node_modules/pkg"; echo d >"$T/dirty/node_modules/pkg/i.js"
  echo change >>"$T/dirty/a.txt"
  mkdir -p "$P/vendor/other"; echo d >"$P/vendor/other/f"
  clone "$P/vendor/mine"; local_commit "$P/vendor/mine"
  sweep
  [ "$status" -eq 0 ]
  [ -f "$T/dirty/a.txt" ] && [ ! -e "$T/dirty/node_modules" ]
  [ -f "$P/vendor/mine/local.txt" ] && [ ! -e "$P/vendor/other" ]
  no_failure
}

@test "k12) a read-only Go module store and a symlink beside a kept copy: the store goes, the symlink is left, no failure" {
  clone "$T/unpushed"; local_commit "$T/unpushed"
  local s="$T/gopath/pkg/mod"
  mkdir -p "$s/cache/download" "$s/example.com/m@v1/testdata/repo.git/objects" "$s/example.com/m@v1/testdata/repo.git/refs"
  echo 'ref: refs/heads/main' >"$s/example.com/m@v1/testdata/repo.git/HEAD"
  find "$s/example.com/m@v1" -type d -exec chmod a-w {} +
  ln -s "$BATS_TEST_TMPDIR/seed" "$T/door"
  sweep
  [ "$status" -eq 0 ]
  [ ! -e "$s" ]
  [ -L "$T/door" ] && [ -f "$BATS_TEST_TMPDIR/seed/a.txt" ]
  [ -f "$T/unpushed/local.txt" ]
  no_failure
}

@test "k13) a tmp/ whose copies cannot be looked for to the end stays as a whole" {
  echo scratch >"$T/scratch.txt"
  # the search for copies and the check of the part fail, as they would in a place that cannot be read
  local shim="$BATS_TEST_TMPDIR/shim"
  mkdir -p "$shim"
  printf '%s\n' '#!/bin/bash' 'for a in "$@"; do' '  case "$a" in HEAD|-false) echo "find: x: Permission denied" >&2; exit 1 ;; esac' \
    'done' "exec $(type -P find) \"\$@\"" >"$shim/find"
  chmod +x "$shim/find"
  PATH="$shim:$PATH" sweep
  [ "$status" -eq 0 ]
  [ -f "$T/scratch.txt" ]
  kept_for "$T" '読めぬ所が在り'
  kept_for "$T" '読めぬ: x: Permission denied'
}

@test "k21) a dependency dir inside an unreadable clone is not judged ignored through the parent repository" {
  git init -q "$R"
  echo '/.work/' >"$R/.git/info/exclude"
  git -C "$R" -c commit.gpgsign=false commit -q --allow-empty -m root
  mkdir -p "$P/broken/.git" "$P/broken/node_modules/pkg"
  echo d >"$P/broken/node_modules/pkg/i.js"
  sweep
  [ "$status" -eq 0 ]
  [ -f "$P/broken/node_modules/pkg/i.js" ]
}

# --- lending objects -------------------------------------------------------------------

# $1=lender copy, $2=borrower place: a clean copy that borrows objects from $1 and whose remote is outside .work
borrow() {
  git clone -q --shared "$1" "$2" 2>/dev/null
  git -C "$2" remote set-url origin "$ORIGIN"
}

@test "k14) a copy that lends objects to a copy that stays is kept, along the chain" {
  clone "$T/lender"
  borrow "$T/lender" "$W/cmd901_gunshi/borrower"
  clone "$T/first"
  borrow "$T/first" "$T/middle"
  borrow "$T/middle" "$T/third"
  borrow "$T/third" "$T/fourth"
  borrow "$T/fourth" "$W/cmd901_gunshi/end"
  echo scratch >"$T/scratch.txt"
  sweep
  [ "$status" -eq 0 ]
  [ -f "$T/lender/a.txt" ] && [ -f "$T/first/a.txt" ] && [ -f "$T/middle/a.txt" ]
  [ -f "$T/third/a.txt" ] && [ -f "$T/fourth/a.txt" ]
  [ ! -e "$T/scratch.txt" ]
  kept_for "$T/lender" '中身を借りている写しが残る'
  kept_for "$T/first" '中身を借りている写しが残る'
  git -C "$W/cmd901_gunshi/end" log -q -n 1 >/dev/null
}

@test "k15) a lender and its borrower that both go, go; a borrower that is kept holds its lender" {
  clone "$T/l1"; borrow "$T/l1" "$T/b1"
  clone "$T/l2"; borrow "$T/l2" "$T/b2"; echo change >>"$T/b2/a.txt"
  sweep
  [ "$status" -eq 0 ]
  [ ! -e "$T/l1" ] && [ ! -e "$T/b1" ]
  [ -f "$T/l2/a.txt" ] && [ -f "$T/b2/a.txt" ]
  kept_for "$T/l2" '中身を借りている写しが残る'
}

@test "k16) a borrower in a registered repository outside .work, and a relative alternates line, are seen" {
  clone "$T/lender"
  local reg="$BATS_TEST_TMPDIR/product"
  git init -q "$reg"
  echo "$T/lender/.git/objects" >"$reg/.git/objects/info/alternates"
  printf 'projects:\n  - id: p\n    path: "%s"\n' "$reg" >"$R/config/projects.yaml"
  clone "$T/rel"
  git init -q --bare "$W/cmd901_gunshi/bare.git"
  echo "../../../cmd900_ashigaru1/tmp/rel/.git/objects" >"$W/cmd901_gunshi/bare.git/objects/info/alternates"
  sweep
  [ "$status" -eq 0 ]
  [ -f "$T/lender/a.txt" ] && [ -f "$T/rel/a.txt" ]
}

@test "k17) when borrowers cannot be counted (unreadable place, timeout), copies stay and the rest still goes" {
  clone "$T/clean"
  echo scratch >"$T/scratch.txt"
  mkdir -p "$W/cmd901_gunshi/closed"; chmod 000 "$W/cmd901_gunshi/closed"
  sweep
  chmod 755 "$W/cmd901_gunshi/closed"
  [ "$status" -eq 0 ]
  [ -f "$T/clean/a.txt" ] && [ ! -e "$T/scratch.txt" ]
  kept_for "$T/clean" '借り手を数え切れぬ(読めぬ: '
  kept_for "$T/clean" 'cmd901_gunshi/closed'

  # the scan is cut off by its time limit
  local shim="$BATS_TEST_TMPDIR/shim"
  mkdir -p "$shim"
  printf '#!/bin/bash\nexit 124\n' >"$shim/timeout"; chmod +x "$shim/timeout"
  echo scratch >"$T/scratch.txt"
  PATH="$shim:$PATH" sweep
  [ "$status" -eq 0 ]
  [ -f "$T/clean/a.txt" ] && [ ! -e "$T/scratch.txt" ]
  kept_for "$T/clean" '借り手を数え切れぬ(時間切れ 150 秒)'

  # a list of lenders that cannot be read, and a line in a form that is not parsed
  local alt="$W/cmd901_gunshi/b.git"
  git init -q --bare "$alt"
  echo /nowhere >"$alt/objects/info/alternates"; chmod 000 "$alt/objects/info/alternates"
  sweep
  chmod 644 "$alt/objects/info/alternates"
  [ -f "$T/clean/a.txt" ]
  kept_for "$T/clean" "借り手を数え切れぬ(読めぬ: $alt/objects/info/alternates"
  echo '"/quoted/objects"' >"$alt/objects/info/alternates"
  sweep
  [ -f "$T/clean/a.txt" ]
  kept_for "$T/clean" "借り手を数え切れぬ(読めぬ形の行: $alt/objects/info/alternates"
  : >"$alt/objects/info/alternates"

  # with a readable tree and no time limit hit, the same copy goes
  sweep
  [ "$status" -eq 0 ]
  [ ! -e "$T/clean" ]
}

@test "k18) a local-scan run that lends objects to a copy that stays is kept; another old run goes" {
  clone "$W/local-scan/run.lends/tree"
  clone "$W/local-scan/run.plain/tree"
  borrow "$W/local-scan/run.lends/tree" "$W/cmd901_gunshi/borrower"
  find "$W/local-scan" -exec touch -h -d '30 days ago' {} +
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/local-scan/run.lends/tree/a.txt" ]
  [ ! -e "$W/local-scan/run.plain" ]
  kept_for "$W/local-scan/run.lends" '借りている写し'
}

# --- dry-run and archive ------------------------------------------------------------------

@test "k19) dry-run removes nothing, names the kept copy with its reason and lists only what is around it" {
  clone "$T/unpushed"; local_commit "$T/unpushed"
  echo scratch >"$T/scratch.txt"
  run bash "$GC" --cmd 900
  [ "$status" -eq 0 ]
  [ -f "$T/scratch.txt" ] && [ -f "$T/unpushed/local.txt" ]
  kept_for "$T/unpushed" 'push しておらぬ commit'
  grep -q "^$T/scratch.txt"$'\t'"[0-9]*"$'\t'"消す予定"$'\t' "$(latest_tsv)"
  [ "$(awk -F'\t' -v p="$T" '$1 == p && $3 == "消す予定"' "$(latest_tsv)" | wc -l)" -eq 0 ]
  [ "$(awk -F'\t' -v p="$T/unpushed" '$1 == p && $3 == "消す予定"' "$(latest_tsv)" | wc -l)" -eq 0 ]
}

@test "k20) with an archive dir, a dir that holds a kept copy is left in place" {
  clone "$W/olddirty"; echo change >>"$W/olddirty/a.txt"
  mkdir -p "$W/oldplain"; echo e >"$W/oldplain/e.txt"
  find "$W" -exec touch -h -d '30 days ago' {} +
  WORK_GC_ARCHIVE_DIR="$BATS_TEST_TMPDIR/arch" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/olddirty/a.txt" ]
  [ ! -e "$W/oldplain" ] && [ -f "$BATS_TEST_TMPDIR/arch/oldplain.tar.zst" ]
}

# --- names inside the records of git, and borrowers under the named dirs ------------------

has_ref() { git --git-dir="$1" rev-parse -q --verify "refs/heads/$2" >/dev/null; }
# a bare copy with no remote whose branches are all of $2.. (the objects are its own)
bare_with() {
  local b="$1" n
  shift
  git clone -q --bare --no-hardlinks "$ORIGIN" "$b" 2>/dev/null
  git --git-dir="$b" remote remove origin
  for n in "$@"; do git --git-dir="$b" branch -q "$n" main; done
  git --git-dir="$b" symbolic-ref HEAD "refs/heads/$1"
  git --git-dir="$b" branch -q -D main
}

@test "k22) branches named like a dependency dir, a grype DB or a Go store stay in kept and bare copies" {
  local names=(vendor/x venv/y node_modules/z x/vulnerability.db pkg/mod/cache/download/a) c n
  for c in "$T/changed" "$P/outside"; do
    clone "$c"
    for n in "${names[@]}"; do git -C "$c" branch -q "$n"; done
    echo more >>"$c/a.txt"
  done
  bare_with "$T/bare.git" "${names[@]}"
  bare_with "$P/bare.git" "${names[@]}"
  bare_with "$W/cmd900_bare" "${names[@]}"     # the place itself is a bare copy
  # an ignored name inside a bare copy that has a remote and nothing unpushed
  git clone -q --bare "$ORIGIN" "$P/clean.git" 2>/dev/null
  git --git-dir="$P/clean.git" branch -q vendor/x main
  # a broken .git (no HEAD): it is not a bare copy by shape, and still nothing inside it is looked at
  mkdir -p "$P/broken/.git/refs/heads/vendor"; echo x >"$P/broken/.git/refs/heads/vendor/x"
  sweep
  [ "$status" -eq 0 ]
  for n in "${names[@]}"; do
    has_ref "$T/changed/.git" "$n"
    has_ref "$P/outside/.git" "$n"
    has_ref "$T/bare.git" "$n"
    has_ref "$P/bare.git" "$n"
    has_ref "$W/cmd900_bare" "$n"
  done
  [ -f "$P/broken/.git/refs/heads/vendor/x" ]
  has_ref "$P/clean.git" vendor/x
  # nothing inside .git or a bare copy is even looked at as a dependency dir
  [ "$(awk -F'\t' '$1 ~ /\/\.git\// || $1 ~ /\.git\/|_bare\//' "$(latest_tsv)" | wc -l)" -eq 0 ]
  no_failure
}

@test "k23) a borrower under vendor or node_modules holds its lender" {
  clone "$T/l1"; borrow "$T/l1" "$W/cmd901_gunshi/vendor/b1"
  clone "$T/l2"; borrow "$T/l2" "$W/cmd901_gunshi/node_modules/pkg/b2"
  sweep
  [ "$status" -eq 0 ]
  [ -f "$T/l1/a.txt" ] && [ -f "$T/l2/a.txt" ]
  kept_for "$T/l1" '中身を借りている写しが残る'
  kept_for "$T/l2" '中身を借りている写しが残る'
}

# --- folders that are only a mark of another repository (index mode 160000) ---------------

# a pushed clone at $1 whose index holds the mark deep/lib; its folder is there and empty
clone_linked() {
  if ! git -C "$ORIGIN" rev-parse -q --verify refs/heads/linked >/dev/null; then
    git -C "$BATS_TEST_TMPDIR/seed" checkout -q -b linked
    git -C "$BATS_TEST_TMPDIR/seed" update-index --add --cacheinfo "160000,$(git -C "$BATS_TEST_TMPDIR/seed" rev-parse HEAD),deep/lib"
    commit "$BATS_TEST_TMPDIR/seed" link
    git -C "$BATS_TEST_TMPDIR/seed" push -q -u origin linked 2>/dev/null
  fi
  mkdir -p "$(dirname "$1")"
  git clone -q -b linked "$ORIGIN" "$1" 2>/dev/null
  mkdir -p "$1/deep/lib"
}

@test "k24) tmp/ of a closed place: a copy whose mark folder holds a file stays, one with an empty mark folder goes" {
  clone_linked "$T/filled"; echo work >"$T/filled/deep/lib/work.txt"
  clone_linked "$T/empty"
  [ -z "$(git -C "$T/filled" status --porcelain --ignore-submodules=none)" ]
  sweep
  [ "$status" -eq 0 ]
  [ -f "$T/filled/deep/lib/work.txt" ]
  [ ! -e "$T/empty" ]
  kept_for "$T/filled" '印だけの dir に中身が在る'
  no_failure
}

@test "k25) tmp/ beside a registered worktree (only tmp/ is looked at): the same judgement is made" {
  git init -q -b main "$R"
  echo a >"$R/a.txt"; git -C "$R" add a.txt; commit "$R" init
  git -C "$R" worktree add -q "$P/wt" -b side 2>/dev/null
  clone_linked "$T/filled"; echo work >"$T/filled/deep/lib/work.txt"
  clone_linked "$T/empty"
  sweep
  [ "$status" -eq 0 ]
  [ -e "$P/wt/.git" ]
  [ -f "$T/filled/deep/lib/work.txt" ]
  [ ! -e "$T/empty" ]
  kept_for "$T/filled" '印だけの dir に中身が在る'
  no_failure
}

@test "k26) tmp/ that is itself such a copy stays as a whole" {
  mkdir -p "$W/cmd900_whole"
  clone_linked "$W/cmd900_whole/tmp"; echo work >"$W/cmd900_whole/tmp/deep/lib/work.txt"
  sweep
  [ "$status" -eq 0 ]
  [ -f "$W/cmd900_whole/tmp/deep/lib/work.txt" ]
  kept_for "$W/cmd900_whole/tmp" '印だけの dir に中身が在る'
}

# --- paths that go away while the borrower scan walks ---------------------------------

# A fake find for the borrower scan only (the one call that names info/alternates): $1 runs with n = the number of the
# pass. $real is the real find, $gone a path that is not there (a real "No such file or directory" from the real find).
scan_find() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  : >"$BATS_TEST_TMPDIR/passes"
  cat >"$BATS_TEST_TMPDIR/bin/find" <<SHIM
#!/bin/bash
real='$(type -P find)' gone='$BATS_TEST_TMPDIR/gone' list='$BATS_TEST_TMPDIR/list'
case "\$*" in *info/alternates*) echo x >>'$BATS_TEST_TMPDIR/passes'; n=\$(wc -l <'$BATS_TEST_TMPDIR/passes'); $1 ;; esac
exec "\$real" "\$@"
SHIM
  chmod +x "$BATS_TEST_TMPDIR/bin/find"
}
passes() { [ "$(wc -l <"$BATS_TEST_TMPDIR/passes")" -eq "$1" ]; }
sweep_scan() { PATH="$BATS_TEST_TMPDIR/bin:$PATH" sweep; }

@test "k27) a path that goes away during the walk: the walk starts over and the rest is judged" {
  clone "$T/clean"
  scan_find '[ "$n" -ne 1 ] || exec "$real" "$gone" "$@"'
  sweep_scan
  [ "$status" -eq 0 ]
  passes 2
  [ ! -e "$T/clean" ]
  no_failure
}

@test "k28) a listed copy that is gone before it is looked into: the walk starts over" {
  clone "$T/clean"
  clone "$W/cmd901_gunshi/moving"
  scan_find "if [ \"\$n\" -eq 1 ]; then \"\$real\" \"\$@\" >\"\$list\"; rc=\$?; mv '$W/cmd901_gunshi/moving' '$BATS_TEST_TMPDIR/moved'; cat \"\$list\"; exit \$rc; fi"
  sweep_scan
  [ "$status" -eq 0 ]
  passes 2
  [ ! -e "$T/clean" ]
}

@test "k29a) a borrower renamed after it was listed still holds its lender" {
  clone "$T/lender"
  borrow "$T/lender" "$W/cmd901_gunshi/borrower"
  scan_find "if [ \"\$n\" -eq 1 ]; then \"\$real\" \"\$@\" >\"\$list\"; rc=\$?; mv '$W/cmd901_gunshi/borrower' '$W/cmd901_gunshi/renamed'; cat \"\$list\"; exit \$rc; fi"
  sweep_scan
  [ "$status" -eq 0 ]
  passes 2
  [ -f "$T/lender/a.txt" ]
  kept_for "$T/lender" "中身を借りている写しが残る($W/cmd901_gunshi/renamed)"
}

@test "k29b) a borrower renamed while the walk runs (find misses it and says so) still holds its lender" {
  clone "$T/lender"
  borrow "$T/lender" "$W/cmd901_gunshi/borrower"
  local away="$BATS_TEST_TMPDIR/away"
  scan_find "if [ \"\$n\" -eq 1 ]; then mv '$W/cmd901_gunshi/borrower' '$away'; \"\$real\" \"\$gone\" \"\$@\"; rc=\$?; mv '$away' '$W/cmd901_gunshi/renamed'; exit \$rc; fi"
  sweep_scan
  [ "$status" -eq 0 ]
  passes 2
  [ -f "$T/lender/a.txt" ]
  kept_for "$T/lender" "中身を借りている写しが残る($W/cmd901_gunshi/renamed)"
}

@test "k30) paths that keep going away: after three walks every copy stays" {
  clone "$T/clean"
  echo scratch >"$T/scratch.txt"
  scan_find 'exec "$real" "$gone" "$@"'
  sweep_scan
  [ "$status" -eq 0 ]
  passes 3
  [ -f "$T/clean/a.txt" ] && [ ! -e "$T/scratch.txt" ]
  kept_for "$T/clean" '借り手を数え切れぬ(走査を 3 回しても、その間に無くなる路が在る: '
  kept_for "$T/clean" "'$BATS_TEST_TMPDIR/gone'"
}

@test "k31a) a place that cannot be read beside a path that went away: no second walk, every copy stays" {
  clone "$T/clean"
  mkdir -p "$W/cmd901_gunshi/closed"; chmod 000 "$W/cmd901_gunshi/closed"
  scan_find 'exec "$real" "$gone" "$@"'
  sweep_scan
  chmod 755 "$W/cmd901_gunshi/closed"
  [ "$status" -eq 0 ]
  passes 1
  [ -f "$T/clean/a.txt" ]
  kept_for "$T/clean" '借り手を数え切れぬ(読めぬ: '
  kept_for "$T/clean" 'cmd901_gunshi/closed'
}

@test "k31b) a find that ends in another way than 1 is not walked again, whatever it says" {
  clone "$T/clean"
  scan_find '"$real" "$gone" "$@"; exit 137'
  sweep_scan
  [ "$status" -eq 0 ]
  passes 1
  [ -f "$T/clean/a.txt" ]
  kept_for "$T/clean" '借り手を数え切れぬ(読めぬ: rc=137'
}

@test "k32) one time limit covers all the walks" {
  clone "$T/clean"
  # the first walk takes 2 seconds and comes back with a path gone; the second never ends by itself.
  # The limit leaves a busy machine room in the first walk, and the seconds each walk is given are written down
  scan_find '[ "$n" -ne 1 ] || { sleep 2; exec "$real" "$gone" "$@"; }; exec sleep 60'
  printf '#!/bin/bash\ncase "$*" in *info/alternates*) echo "$1" >>"%s" ;; esac\nexec "%s" "$@"\n' \
    "$BATS_TEST_TMPDIR/limits" "$(type -P timeout)" >"$BATS_TEST_TMPDIR/bin/timeout"
  chmod +x "$BATS_TEST_TMPDIR/bin/timeout"
  WORK_GC_SCAN_TIMEOUT=10 sweep_scan
  [ "$status" -eq 0 ]
  passes 2
  [ -f "$T/clean/a.txt" ]
  kept_for "$T/clean" '借り手を数え切れぬ(時間切れ 10 秒)'
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/limits")" -eq 10 ]
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/limits")" -le 8 ]
}
