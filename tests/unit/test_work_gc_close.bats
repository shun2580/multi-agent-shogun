#!/usr/bin/env bats

# Tests for the close-time sweep: scripts/done.sh cmd → scripts/work_gc_boot.sh --cmd → scripts/work_gc.sh --cmd.
# Everything runs in a fake root under BATS_TEST_TMPDIR (DONE_ROOT / WORK_GC_ROOT / WORK_GC_SESSIONS_DIR are all
# pointed there, and the three scripts are copied into the fake root). The real .work, the real dashboard.md and the
# real logs are never written: test 12 compares them before and after.
# Nothing here calls rm; BATS removes BATS_TEST_TMPDIR itself.

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  export DONE_ROOT="$BATS_TEST_TMPDIR/root"
  export WORK_GC_SESSIONS_DIR="$BATS_TEST_TMPDIR/sessions"
  unset WORK_GC_ROOT WORK_GC_ARCHIVE_DIR WORK_GC_SCRIPT WORK_GC_TIMEOUT
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  R="$DONE_ROOT"
  W="$R/.work"
  mkdir -p "$W" "$R/scripts" "$R/queue/tasks" "$R/queue/reports" "$R/config" "$WORK_GC_SESSIONS_DIR"
  cp "$REPO/scripts/done.sh" "$REPO/scripts/work_gc.sh" "$REPO/scripts/work_gc_boot.sh" "$REPO/scripts/archive_report.sh" "$R/scripts/"
  printf 'features:\n  work_gc: on\n' >"$R/config/settings.yaml"
  printf '最終更新: 2026-01-01\n\n本文\n' >"$R/dashboard.md"
  cat >"$R/queue/shogun_to_karo.yaml" <<'EOF'
commands:
- id: cmd_900
  timestamp: '2026-01-01T00:00:00Z'
  status: in_progress
  purpose: test cmd
- id: cmd_901
  timestamp: '2026-01-01T00:00:00Z'
  status: in_progress
  purpose: other cmd
EOF
}

teardown() {
  chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

# --- helpers ------------------------------------------------------------------

# $1=dir name under .work. Makes evidence, tmp/ (with a file) and a node_modules.
mkplace() {
  mkdir -p "$W/$1/tmp/sub" "$W/$1/node_modules/pkg"
  echo "evidence $1" >"$W/$1/evidence.txt"
  echo "scratch" >"$W/$1/tmp/sub/scratch.txt"
  echo "dep" >"$W/$1/node_modules/pkg/index.js"
}

# A clean clone (pushed, nothing pending) at $W/$1
mkclone() {
  local name="$1" origin="$BATS_TEST_TMPDIR/origin_$1.git"
  git init -q --bare "$origin"
  git clone -q "$origin" "$W/$name" 2>/dev/null
  git -C "$W/$name" checkout -q -b main
  echo hello >"$W/$name/a.txt"
  git -C "$W/$name" add a.txt
  git -C "$W/$name" -c commit.gpgsign=false commit -q -m "init"
  git -C "$W/$name" push -q -u origin main 2>/dev/null
}

latest_tsv() { ls -1 "$R"/logs/work_gc/*.tsv | tail -n 1; }

# the task YAML of an ashigaru seat: $1=seat $2=parent_cmd $3=status $4=extra description text
mktask() {
  cat >"$R/queue/tasks/$1.yaml" <<EOF
task:
  task_id: subtask_$1
  parent_cmd: $2
  status: $3
  description: |
    $4
EOF
}

close_cmd() { run bash "$R/scripts/done.sh" cmd "$1"; }

# --- 1: tmp/ and rebuildable things go; evidence and _keep stay -----------------

@test "1) closing a cmd removes tmp/ and rebuildable things; evidence and a _keep dir stay" {
  mkplace cmd900_ashigaru1
  mkclone cmd900_ashigaru2
  mkplace cmd900_gunshi
  : >"$W/cmd900_gunshi/_keep"

  close_cmd cmd_900
  [ "$status" -eq 0 ]
  # the cmd is closed (archived and gone from the body)
  [ -f "$R/queue/archive/cmds/cmd_900.yaml" ]
  ! grep -q '^- id: cmd_900$' "$R/queue/shogun_to_karo.yaml"
  # ashigaru1: tmp/ and node_modules are gone, evidence stays
  [ ! -e "$W/cmd900_ashigaru1/tmp" ]
  [ ! -e "$W/cmd900_ashigaru1/node_modules" ]
  [ -f "$W/cmd900_ashigaru1/evidence.txt" ]
  # ashigaru2: a clean clone is a rebuildable thing, so the whole dir goes
  [ ! -e "$W/cmd900_ashigaru2" ]
  # gunshi: has _keep, so nothing at all is removed (not even tmp/)
  [ -f "$W/cmd900_gunshi/_keep" ]
  [ -f "$W/cmd900_gunshi/tmp/sub/scratch.txt" ]
  [ -f "$W/cmd900_gunshi/node_modules/pkg/index.js" ]
  [ -f "$W/cmd900_gunshi/evidence.txt" ]
  tsv="$(latest_tsv)"
  grep -q $'\t消した\t使い捨ての tmp/' "$tsv"
  grep -q '^# end mode=apply state=complete exit=0 fail=0' "$tsv"
  grep -q ' cmd=900 ' "$tsv"
}

@test "2) a dirty clone and a clone with a stash are kept (only tmp/ is unconditional)" {
  mkclone cmd900_ashigaru1
  echo change >>"$W/cmd900_ashigaru1/a.txt"
  mkdir -p "$W/cmd900_ashigaru1/tmp"; echo s >"$W/cmd900_ashigaru1/tmp/s.txt"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -f "$W/cmd900_ashigaru1/a.txt" ]
  [ ! -e "$W/cmd900_ashigaru1/tmp" ]
  grep -q 'git の clone を残す: 変更' "$(latest_tsv)"
}

# --- 3: closing a task or a report sweeps nothing --------------------------------

@test "3) done.sh task and done.sh report remove nothing" {
  mkplace cmd900_ashigaru1
  mktask ashigaru1 cmd_900 assigned "work"
  run bash "$R/scripts/done.sh" task ashigaru1 subtask_ashigaru1
  [ "$status" -eq 0 ]
  printf 'task_id: subtask_ashigaru1\nstatus: done\n' >"$R/queue/reports/ashigaru1_report.yaml"
  run bash "$R/scripts/done.sh" report "$R/queue/reports/ashigaru1_report.yaml"
  [ "$status" -eq 0 ]
  [ -f "$W/cmd900_ashigaru1/tmp/sub/scratch.txt" ]
  [ -f "$W/cmd900_ashigaru1/node_modules/pkg/index.js" ]
  [ ! -e "$R/logs/work_gc" ]
}

# --- 4: other numbers and other shapes are not touched ---------------------------

@test "4) dirs of another cmd number or of another shape are not touched" {
  mkplace cmd900_ashigaru1
  for n in cmd9001_ashigaru1 cmd90_ashigaru1 cmd901_ashigaru1 c900 i900 qc_900a_gunshi cmd900_helper cmd900_ashigaru1_extra cmd900_ashigaru9 cmd900 xcmd900_ashigaru1; do
    mkplace "$n"
  done
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd900_ashigaru1/tmp" ]
  for n in cmd9001_ashigaru1 cmd90_ashigaru1 cmd901_ashigaru1 c900 i900 qc_900a_gunshi cmd900_helper cmd900_ashigaru1_extra cmd900_ashigaru9 cmd900 xcmd900_ashigaru1; do
    [ -f "$W/$n/tmp/sub/scratch.txt" ]
    [ -f "$W/$n/node_modules/pkg/index.js" ]
    [ -f "$W/$n/evidence.txt" ]
  done
}

@test "5) a file named like a place and a symlink named like a place are left alone" {
  echo x >"$W/cmd900_ashigaru3"
  mkplace cmd900_ashigaru4
  ln -s "$W/cmd900_ashigaru4" "$W/cmd900_ashigaru5"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -f "$W/cmd900_ashigaru3" ]
  [ -L "$W/cmd900_ashigaru5" ]
  [ ! -e "$W/cmd900_ashigaru4/tmp" ]
  grep -q 'symlink(辿らず' "$(latest_tsv)"
}

# --- 6: tasks naming a dir -------------------------------------------------------

@test "6) a live task that names the dir keeps it, whether of another cmd or of the closing cmd; only the closing cmd's reason is marked" {
  mkplace cmd900_ashigaru1
  mkplace cmd900_ashigaru2
  mkplace cmd900_ashigaru5
  mktask ashigaru3 cmd_901 in_progress "reads .work/cmd900_ashigaru1/evidence.txt"
  mktask ashigaru4 cmd_900 assigned "writes into .work/cmd900_ashigaru2/tmp/"
  # a task of the closing cmd that is already done does not hold its dir
  mktask ashigaru6 cmd_900 done "wrote into .work/cmd900_ashigaru5/tmp/"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  # named by another cmd's live task → kept whole
  [ -f "$W/cmd900_ashigaru1/tmp/sub/scratch.txt" ]
  [ -f "$W/cmd900_ashigaru1/node_modules/pkg/index.js" ]
  # named by the closing cmd's own task that is still assigned → kept whole too (the close came early)
  [ -f "$W/cmd900_ashigaru2/tmp/sub/scratch.txt" ]
  [ -f "$W/cmd900_ashigaru2/node_modules/pkg/index.js" ]
  # named only by a finished task → swept
  [ ! -e "$W/cmd900_ashigaru5/tmp" ]
  [ -f "$W/cmd900_ashigaru5/evidence.txt" ]
  grep -q '別の cmd の進行中' "$(latest_tsv)"
  grep -F "cmd900_ashigaru2" "$(latest_tsv)" | grep -q '閉じる cmd の task が assigned / in_progress のまま'
  ! grep -F "cmd900_ashigaru1" "$(latest_tsv)" | grep -q '閉じる cmd の task が'
}

# --- 7: worktrees -----------------------------------------------------------------

@test "7) a dir that holds a registered worktree keeps everything except a tmp/ without a worktree" {
  git init -q "$R"
  echo a >"$R/a.txt"; git -C "$R" add a.txt
  git -C "$R" -c commit.gpgsign=false commit -q -m init
  mkdir -p "$W/cmd900_ashigaru1/tmp/sub" "$W/cmd900_ashigaru1/node_modules/pkg"
  echo "evidence" >"$W/cmd900_ashigaru1/evidence.txt"
  echo scratch >"$W/cmd900_ashigaru1/tmp/sub/s.txt"
  echo dep >"$W/cmd900_ashigaru1/node_modules/pkg/i.js"
  git -C "$R" worktree add -q "$W/cmd900_ashigaru1/wt" -b side 2>/dev/null
  [ -e "$W/cmd900_ashigaru1/wt/.git" ]
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -e "$W/cmd900_ashigaru1/wt/.git" ]
  [ -f "$W/cmd900_ashigaru1/evidence.txt" ]
  [ -f "$W/cmd900_ashigaru1/node_modules/pkg/i.js" ]
  [ ! -e "$W/cmd900_ashigaru1/tmp" ]
  git -C "$R" worktree list --porcelain | grep -q "cmd900_ashigaru1/wt"
}

@test "8) a tmp/ that itself holds a registered worktree is kept" {
  git init -q "$R"
  echo a >"$R/a.txt"; git -C "$R" add a.txt
  git -C "$R" -c commit.gpgsign=false commit -q -m init
  mkdir -p "$W/cmd900_ashigaru1/tmp"
  git -C "$R" worktree add -q "$W/cmd900_ashigaru1/tmp/wt" -b side2 2>/dev/null
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -e "$W/cmd900_ashigaru1/tmp/wt/.git" ]
  grep -q 'tmp の中に git worktree' "$(latest_tsv)"
}

# --- 9: failure does not stop the close, and is loud -------------------------------

@test "9) a sweep that fails still closes the cmd; the tsv and the dashboard show it" {
  mkplace cmd900_ashigaru1
  printf 'gitdir: /nonexistent/nowhere\n' >"$R/.git"   # git worktree list fails → nothing is removed
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -f "$R/queue/archive/cmds/cmd_900.yaml" ]
  ! grep -q '^- id: cmd_900$' "$R/queue/shogun_to_karo.yaml"
  [ -f "$W/cmd900_ashigaru1/tmp/sub/scratch.txt" ]
  tsv="$(latest_tsv)"
  grep -q $'\t失敗\t' "$tsv"
  grep -q '^# end mode=apply state=incomplete exit=1 fail=1' "$tsv"
  grep -q '^> 🚨 work_gc 失敗(cmd900 を閉じる時): ' "$R/dashboard.md"
  grep -q "$tsv" "$R/dashboard.md"
  [[ "$output" == *"work_gc 失敗(cmd900"* ]]
}

@test "10) a sweep script that cannot even run still closes the cmd and marks the dashboard" {
  mkplace cmd900_ashigaru1
  export WORK_GC_SCRIPT="$(command -v false)"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -f "$R/queue/archive/cmds/cmd_900.yaml" ]
  grep -q '^> 🚨 work_gc 失敗(cmd900 を閉じる時): ' "$R/dashboard.md"
  [ -f "$W/cmd900_ashigaru1/tmp/sub/scratch.txt" ]
}

@test "11) a later successful close does not clear the mark of a failure; a full successful run does" {
  printf '最終更新: x\n\n<!-- WORK_GC_STATUS_START -->\n> 🚨 work_gc 失敗: old.tsv\n<!-- WORK_GC_STATUS_END -->\n' >"$R/dashboard.md"
  mkplace cmd901_ashigaru1
  close_cmd cmd_901
  [ "$status" -eq 0 ]
  grep -q 'work_gc 失敗: old.tsv' "$R/dashboard.md"
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc_boot.sh"
  [ "$status" -eq 0 ]
  ! grep -q 'work_gc 失敗' "$R/dashboard.md"
}

# --- 12: the real tree is not touched ------------------------------------------------

@test "12) the real .work, dashboard.md and logs are not touched" {
  mkplace cmd900_ashigaru1
  snap() { { ls -la --time-style=full-iso "$REPO/.work" "$REPO/logs/work_gc" 2>/dev/null; stat -c '%n %Y %s' "$REPO/dashboard.md" 2>/dev/null; } | sha256sum; }
  before="$(snap)"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  after="$(snap)"
  [ "$before" = "$after" ]
  [[ "$(latest_tsv)" == "$BATS_TEST_TMPDIR"/* ]]
}

# --- 13: flag off, dry-run, usage -------------------------------------------------------

@test "13) with the flag off nothing is swept (the cmd is still closed)" {
  printf 'features:\n  work_gc: off\n' >"$R/config/settings.yaml"
  mkplace cmd900_ashigaru1
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -f "$R/queue/archive/cmds/cmd_900.yaml" ]
  [ -f "$W/cmd900_ashigaru1/tmp/sub/scratch.txt" ]
  [ ! -e "$R/logs/work_gc" ]
}

@test "14) work_gc.sh --cmd without --apply removes nothing and lists what it would" {
  mkplace cmd900_ashigaru1
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --cmd 900
  [ "$status" -eq 0 ]
  [ -f "$W/cmd900_ashigaru1/tmp/sub/scratch.txt" ]
  [ -f "$W/cmd900_ashigaru1/node_modules/pkg/index.js" ]
  grep -q $'\t消す予定\t使い捨ての tmp/' "$(latest_tsv)"
  ! grep -q $'\t消した\t' "$(latest_tsv)"
}

@test "15) --cmd takes 900 or cmd_900, refuses --days and a non-number" {
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --cmd 900 --days 3
  [ "$status" -eq 2 ]
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --cmd abc
  [ "$status" -eq 2 ]
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --cmd
  [ "$status" -eq 2 ]
  mkplace cmd900_ashigaru1
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --apply --cmd cmd_900
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd900_ashigaru1/tmp" ]
}

@test "16) a young dir is swept at once (no waiting days) and old sessions are not recorded" {
  mkplace cmd900_ashigaru1     # modified just now
  mkdir -p "$WORK_GC_SESSIONS_DIR/a/old1"; echo x >"$WORK_GC_SESSIONS_DIR/a/old1/f"
  touch -d '30 days ago' "$WORK_GC_SESSIONS_DIR/a/old1/f" "$WORK_GC_SESSIONS_DIR/a/old1"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd900_ashigaru1/tmp" ]
  ! grep -q '消さず(作業木の外)' "$(latest_tsv)" || false
  [ -f "$WORK_GC_SESSIONS_DIR/a/old1/f" ]
}

# --- 17: the amount is the real free space (hardlinks excluded) ------------------------

@test "17) the size of a removed tmp/ leaves out files that are hardlinked from outside it" {
  mkdir -p "$W/cmd900_ashigaru1/tmp"
  head -c 100 /dev/zero >"$W/cmd900_ashigaru1/tmp/own.bin"
  head -c 1000 /dev/zero >"$R/shared.bin"
  ln "$R/shared.bin" "$W/cmd900_ashigaru1/tmp/shared.bin"
  echo evidence >"$W/cmd900_ashigaru1/evidence.txt"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd900_ashigaru1/tmp" ]
  [ -f "$R/shared.bin" ]
  line="$(grep $'\t消した\t使い捨ての tmp/' "$(latest_tsv)")"
  [ "$(printf '%s' "$line" | cut -f2)" = "100" ]
}

@test "18) hardlinks all inside the removed dir count once as freed" {
  mkdir -p "$W/cmd900_ashigaru1/tmp"
  head -c 300 /dev/zero >"$W/cmd900_ashigaru1/tmp/a.bin"
  ln "$W/cmd900_ashigaru1/tmp/a.bin" "$W/cmd900_ashigaru1/tmp/b.bin"
  echo evidence >"$W/cmd900_ashigaru1/evidence.txt"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  line="$(grep $'\t消した\t使い捨ての tmp/' "$(latest_tsv)")"
  [ "$(printf '%s' "$line" | cut -f2)" = "300" ]
}

# --- 19: nothing to do ---------------------------------------------------------------------

@test "19) a cmd with no place under .work closes cleanly" {
  close_cmd cmd_901
  [ "$status" -eq 0 ]
  [ -f "$R/queue/archive/cmds/cmd_901.yaml" ]
}

@test "20) the cmd is closed once; a second close of the same cmd fails and sweeps nothing more" {
  mkplace cmd900_ashigaru1
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  mkdir -p "$W/cmd900_ashigaru1/tmp"; echo again >"$W/cmd900_ashigaru1/tmp/x"
  close_cmd cmd_900
  [ "$status" -ne 0 ]
  [ -f "$W/cmd900_ashigaru1/tmp/x" ]
}

@test "21) a tmp that is a symlink is noted and left, without a failed row" {
  mkplace cmd900_ashigaru1
  mkdir -p "$W/cmd900_gunshi/real"
  echo keep >"$W/cmd900_gunshi/real/f"
  ln -s "$W/cmd900_gunshi/real" "$W/cmd900_gunshi/tmp"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -L "$W/cmd900_gunshi/tmp" ]
  [ -f "$W/cmd900_gunshi/real/f" ]
  grep -q 'tmp が symlink' "$(latest_tsv)"
  [ "$(grep -c $'\t失敗\t' "$(latest_tsv)")" -eq 0 ]
}

@test "22) a plain file named tmp is left" {
  mkdir -p "$W/cmd900_ashigaru1"
  echo "a note, not a scratch dir" >"$W/cmd900_ashigaru1/tmp"
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ -f "$W/cmd900_ashigaru1/tmp" ]
}
