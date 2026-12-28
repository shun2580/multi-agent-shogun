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

# the tsv of the last run (its "tsv: " line); runs within one second get names whose order is not the order they ran in
latest_tsv() {
  local t; t=$(sed -n 's/^tsv: //p' <<<"${output:-}" | tail -n 1)
  [ -n "$t" ] || t=$(ls -1 "$R"/logs/work_gc/*.tsv | tail -n 1)
  echo "$t"
}

# cmd_$1 in the closed shape without running done.sh: in the archive, gone from the ledger
mkclosed() {
  mkdir -p "$R/queue/archive/cmds"
  printf "commands:\n- id: cmd_%s\n  status: done\n  completed_at: '%s'\n" "$1" "$(date +%Y-%m-%dT%H:%M:%S%:z)" \
    >"$R/queue/archive/cmds/cmd_$1.yaml"
  sed -i "/^- id: cmd_$1\$/,+3d" "$R/queue/shogun_to_karo.yaml"
}

# cmd_900 closed with the line $1 (the whole completed_at line, or nothing) in its archive file
closed_with() {
  mkdir -p "$R/queue/archive/cmds"
  printf 'commands:\n- id: cmd_900\n  status: done\n%s\n' "$1" >"$R/queue/archive/cmds/cmd_900.yaml"
  sed -i "/^- id: cmd_900\$/,+3d" "$R/queue/shogun_to_karo.yaml"
}
# $1=epoch: the completed_at line in the shape done.sh writes
at_line() { printf "  completed_at: '%s'" "$(date -d "@$1" +%Y-%m-%dT%H:%M:%S%:z)"; }
# give every file of the place $1 the mtime $2 (epoch); directories keep theirs
age_files() { find "$W/$1" ! -type d -exec touch -h -d "@$2" {} +; }

# A place that has all three kinds of things and a clean clone beside them
mkfull() {
  mkplace "$1"
  mkclone "$1/repo"
}
swept() { [ ! -e "$W/$1/tmp" ] && [ ! -e "$W/$1/node_modules" ] && [ -f "$W/$1/evidence.txt" ]; }
untouched() { [ -f "$W/$1/tmp/sub/scratch.txt" ] && [ -f "$W/$1/node_modules/pkg/index.js" ] && [ -f "$W/$1/evidence.txt" ]; }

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
  ! grep -q '^- id: cmd_900$' "$R/queue/shogun_to_karo.yaml" || false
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

@test "4) every dir whose name starts with cmd<N> is swept; other numbers and other shapes are not touched" {
  local mine="cmd900_ashigaru1 cmd900_helper cmd900_ashigaru1_extra cmd900_ashigaru9 cmd900 cmd900a cmd900-532"
  local others="cmd9001_ashigaru1 cmd90_ashigaru1 cmd901_ashigaru1 cmd0900_ashigaru1 cmd_900 c900 i900 qc_900a_gunshi xcmd900_ashigaru1"
  local n
  for n in $mine $others; do mkplace "$n"; done
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  for n in $mine; do swept "$n"; done
  for n in $others; do untouched "$n"; done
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
  ! grep -F "cmd900_ashigaru1" "$(latest_tsv)" | grep -q '閉じる cmd の task が' || false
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
  ! grep -q '^- id: cmd_900$' "$R/queue/shogun_to_karo.yaml" || false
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
  ! grep -q 'work_gc 失敗' "$R/dashboard.md" || false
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
  mkclosed 900
  mkplace cmd900_ashigaru1
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --cmd 900
  [ "$status" -eq 0 ]
  [ -f "$W/cmd900_ashigaru1/tmp/sub/scratch.txt" ]
  [ -f "$W/cmd900_ashigaru1/node_modules/pkg/index.js" ]
  grep -q $'\t消す予定\t使い捨ての tmp/' "$(latest_tsv)"
  ! grep -q $'\t消した\t' "$(latest_tsv)" || false
}

@test "15) --cmd takes 900 or cmd_900, refuses --days and a non-number" {
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --cmd 900 --days 3
  [ "$status" -eq 2 ]
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --cmd abc
  [ "$status" -eq 2 ]
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --cmd
  [ "$status" -eq 2 ]
  mkclosed 900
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

# the bytes on disk (allocated blocks) of the paths given, each path on its own
blocks() { local p t=0; for p in "$@"; do t=$((t + $(stat -c %b -- "$p") * 512)); done; echo "$t"; }

@test "17) the size of a removed tmp/ leaves out files that are hardlinked from outside it" {
  mkdir -p "$W/cmd900_ashigaru1/tmp"
  head -c 100 /dev/zero >"$W/cmd900_ashigaru1/tmp/own.bin"
  head -c 100000 /dev/zero >"$R/shared.bin"
  ln "$R/shared.bin" "$W/cmd900_ashigaru1/tmp/shared.bin"
  echo evidence >"$W/cmd900_ashigaru1/evidence.txt"
  local want; want=$(blocks "$W/cmd900_ashigaru1/tmp" "$W/cmd900_ashigaru1/tmp/own.bin")
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd900_ashigaru1/tmp" ]
  [ -f "$R/shared.bin" ]
  line="$(grep $'\t消した\t使い捨ての tmp/' "$(latest_tsv)")"
  [ "$(printf '%s' "$line" | cut -f2)" = "$want" ]
}

@test "18) hardlinks all inside the removed dir count once as freed" {
  mkdir -p "$W/cmd900_ashigaru1/tmp"
  head -c 300 /dev/zero >"$W/cmd900_ashigaru1/tmp/a.bin"
  ln "$W/cmd900_ashigaru1/tmp/a.bin" "$W/cmd900_ashigaru1/tmp/b.bin"
  echo evidence >"$W/cmd900_ashigaru1/evidence.txt"
  local want; want=$(blocks "$W/cmd900_ashigaru1/tmp" "$W/cmd900_ashigaru1/tmp/a.bin")
  close_cmd cmd_900
  [ "$status" -eq 0 ]
  line="$(grep $'\t消した\t使い捨ての tmp/' "$(latest_tsv)")"
  [ "$(printf '%s' "$line" | cut -f2)" = "$want" ]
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

# --- 23-: places of closed cmds, without the waiting days (the full sweep) -----------------

full_sweep() { run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh" --apply "$@"; }

@test "23) the full sweep takes a place of a closed cmd at once; places of open or unknown cmds wait as before" {
  mkclosed 900
  mkfull cmd900_ashigaru1
  mkfull cmd900_extra
  mkfull cmd901_ashigaru1          # open: in the ledger
  mkfull cmd902_ashigaru1          # neither in the ledger nor in the archive
  mkfull cmd0900_ashigaru1         # the number does not read as 900
  mkfull cmdX_900                  # no number
  mkfull other900
  full_sweep
  [ "$status" -eq 0 ]
  for n in cmd900_ashigaru1 cmd900_extra; do swept "$n"; [ ! -e "$W/$n/repo" ]; done
  for n in cmd901_ashigaru1 cmd902_ashigaru1 cmd0900_ashigaru1 cmdX_900 other900; do
    untouched "$n"; [ -f "$W/$n/repo/a.txt" ]
  done
}

@test "24) cmd_53 closed does not reach cmd530, and cmd_530 closed does not reach cmd53 (full sweep and --cmd)" {
  mkclosed 53
  mkplace cmd530_ashigaru1
  mkplace cmd5_ashigaru1
  full_sweep
  [ "$status" -eq 0 ]
  untouched cmd530_ashigaru1
  untouched cmd5_ashigaru1
  full_sweep --cmd 53
  [ "$status" -eq 0 ]
  untouched cmd530_ashigaru1
  untouched cmd5_ashigaru1
  mkclosed 530
  mkplace cmd53_ashigaru1
  mkplace cmd5300_ashigaru1
  : >"$R/queue/archive/cmds/cmd_53.yaml"    # cmd_53 can no longer be told closed
  full_sweep
  [ "$status" -eq 0 ]
  swept cmd530_ashigaru1
  untouched cmd53_ashigaru1
  untouched cmd5300_ashigaru1
  untouched cmd5_ashigaru1
}

@test "25) a cmd that cannot be told closed is left whole, by --cmd too: reopened, ledger gone, archive of another id" {
  mkplace cmd900_ashigaru1
  # still open (in the ledger, not in the archive)
  full_sweep --cmd 900
  [ "$status" -eq 0 ]
  untouched cmd900_ashigaru1
  grep -q '閉じたと確かめられぬ' "$(latest_tsv)"
  # in the archive and in the ledger (reopened), also with the id quoted or not first in its block
  mkdir -p "$R/queue/archive/cmds"
  # (each archive file here has a good completed_at: only the check under test may hold the place)
  local done_at; done_at=$(at_line "$(date +%s)")
  printf 'commands:\n- id: cmd_900\n  status: done\n%s\n' "$done_at" >"$R/queue/archive/cmds/cmd_900.yaml"
  for body in '- id: cmd_900\n' '- id: "cmd_900"\n' '  - status: waiting\n    id: cmd_900  # again\n'; do
    printf "commands:\n$body" >"$R/queue/shogun_to_karo.yaml"
    full_sweep
    [ "$status" -eq 0 ]
    untouched cmd900_ashigaru1
  done
  # the ledger is missing, then unreadable
  mv "$R/queue/shogun_to_karo.yaml" "$R/queue/ledger.aside"
  full_sweep
  untouched cmd900_ashigaru1
  mv "$R/queue/ledger.aside" "$R/queue/shogun_to_karo.yaml"
  printf 'commands:\n' >"$R/queue/shogun_to_karo.yaml"
  chmod 000 "$R/queue/shogun_to_karo.yaml"
  full_sweep
  untouched cmd900_ashigaru1
  chmod 644 "$R/queue/shogun_to_karo.yaml"
  # the ledger is empty, or holds only blank lines and comments (being written)
  for body in '' '\n\n' '# head\n  # note\n'; do
    printf "$body" >"$R/queue/shogun_to_karo.yaml"
    full_sweep
    [ "$status" -eq 0 ]
    untouched cmd900_ashigaru1
  done
  printf 'commands:\n' >"$R/queue/shogun_to_karo.yaml"
  # the archive file holds another id
  printf 'commands:\n- id: cmd_9000\n%s\n' "$done_at" >"$R/queue/archive/cmds/cmd_900.yaml"
  full_sweep
  untouched cmd900_ashigaru1
  # told closed again, the same place is swept
  printf 'commands:\n- id: cmd_900\n%s\n' "$done_at" >"$R/queue/archive/cmds/cmd_900.yaml"
  full_sweep
  [ "$status" -eq 0 ]
  swept cmd900_ashigaru1
}

@test "26) in a place of a closed cmd the full sweep still leaves _keep, a place a live task names, and worktrees" {
  mkclosed 900
  git init -q "$R"
  git -C "$R" -c commit.gpgsign=false commit -q --allow-empty -m init
  mkplace cmd900_keep; : >"$W/cmd900_keep/_keep"
  mkplace cmd900_named; mktask ashigaru3 cmd_901 assigned "reads .work/cmd900_named/evidence.txt"
  mkplace cmd900_wt; git -C "$R" worktree add -q "$W/cmd900_wt/wt" -b side 2>/dev/null
  mkplace cmd900_plain
  full_sweep
  [ "$status" -eq 0 ]
  untouched cmd900_keep
  untouched cmd900_named
  untouched cmd900_wt
  [ -e "$W/cmd900_wt/wt/.git" ]
  swept cmd900_plain
}

@test "27) an old place of a closed cmd loses tmp/ too; an old place that is no closed cmd's keeps its tmp/" {
  mkclosed 900
  mkplace cmd900_old
  mkplace cmd901_old
  mkplace olddir
  find "$W" -exec touch -h -d '30 days ago' {} +
  full_sweep
  [ "$status" -eq 0 ]
  swept cmd900_old
  [ -f "$W/cmd901_old/tmp/sub/scratch.txt" ] && [ ! -e "$W/cmd901_old/node_modules" ]
  [ -f "$W/olddir/tmp/sub/scratch.txt" ] && [ ! -e "$W/olddir/node_modules" ]
}

@test "28) with an archive dir, a young place of a closed cmd is swept but not archived; an old one is archived" {
  mkclosed 900
  mkplace cmd900_young
  mkplace cmd900_old
  find "$W/cmd900_old" -exec touch -h -d '30 days ago' {} +
  WORK_GC_ARCHIVE_DIR="$BATS_TEST_TMPDIR/arch" full_sweep
  [ "$status" -eq 0 ]
  swept cmd900_young
  [ ! -e "$W/cmd900_old" ] && [ -f "$BATS_TEST_TMPDIR/arch/cmd900_old.tar.zst" ]
  [ ! -e "$BATS_TEST_TMPDIR/arch/cmd900_young.tar.zst" ]
}

@test "29) a dry-run of the full sweep over a young place of a closed cmd lists it and removes nothing" {
  mkclosed 900
  mkplace cmd900_ashigaru1
  run env WORK_GC_ROOT="$R" bash "$R/scripts/work_gc.sh"
  [ "$status" -eq 0 ]
  untouched cmd900_ashigaru1
  grep -q $'\t消す予定\t使い捨ての tmp/' "$(latest_tsv)"
}

# --- 30-: a place that changed after its cmd closed goes back to the waiting days ---------

@test "30) a file or a symlink added after the close keeps the place, by the full sweep and by --cmd" {
  local at=$(($(date +%s) - 3600))
  closed_with "$(at_line "$at")"
  mkplace cmd900_file; age_files cmd900_file $((at - 100)); echo late >"$W/cmd900_file/late.txt"
  mkplace cmd900_link; age_files cmd900_link $((at - 100)); ln -s evidence.txt "$W/cmd900_link/late.link"
  full_sweep
  [ "$status" -eq 0 ]
  untouched cmd900_file
  untouched cmd900_link
  grep -q "閉じた扱いをやめ日数の決まりで見る: 閉じた後に中が変わった.*$W/cmd900_file/late.txt" "$(latest_tsv)"
  grep -q "閉じた後に中が変わった.*$W/cmd900_link/late.link" "$(latest_tsv)"
  full_sweep --cmd 900
  [ "$status" -eq 0 ]
  untouched cmd900_file
  untouched cmd900_link
  grep -q "^$W/cmd900_file"$'\t'".*残した"$'\t'"閉じた後に中が変わった.*late.txt.*この口では消さぬ" "$(latest_tsv)"
}

@test "31) a changed place that is older than the waiting days is swept by the waiting-day rules (tmp/ stays)" {
  local now; now=$(date +%s)
  closed_with "$(at_line $((now - 40 * 86400)))"
  mkplace cmd900_old
  age_files cmd900_old $((now - 30 * 86400))
  full_sweep
  [ "$status" -eq 0 ]
  [ -f "$W/cmd900_old/tmp/sub/scratch.txt" ] && [ ! -e "$W/cmd900_old/node_modules" ]
  grep -q '閉じた後に中が変わった' "$(latest_tsv)"
}

@test "32) a file written within the margin of the close does not count; one past the margin does" {
  local at=$(($(date +%s) - 3600))
  closed_with "$(at_line "$at")"
  mkplace cmd900_near; age_files cmd900_near $((at - 100)); touch -d "@$((at + 50))" "$W/cmd900_near/evidence.txt"
  mkplace cmd900_past; age_files cmd900_past $((at - 100)); touch -d "@$((at + 70))" "$W/cmd900_past/evidence.txt"
  full_sweep --cmd 900
  [ "$status" -eq 0 ]
  swept cmd900_near
  untouched cmd900_past
}

@test "33) newer directory times and newer files inside .git do not count" {
  local at=$(($(date +%s) - 3600))
  closed_with "$(at_line "$at")"
  mkfull cmd900_dirs
  age_files cmd900_dirs $((at - 100))
  touch "$W/cmd900_dirs" "$W/cmd900_dirs/tmp" "$W/cmd900_dirs/tmp/sub" "$W/cmd900_dirs/repo/.git/index"
  full_sweep
  [ "$status" -eq 0 ]
  swept cmd900_dirs
  [ ! -e "$W/cmd900_dirs/repo" ]
}

@test "34) without a readable completed_at the place is not swept as closed" {
  local at=$(($(date +%s) - 3600)) line
  mkplace cmd900_ashigaru1
  age_files cmd900_ashigaru1 $((at - 100))
  for line in "" "  completed_at: ''" "  completed_at: tomorrow" "  completed_at: '2026-13-45T99:00:00'" \
    "$(at_line "$at")"$'\n'"$(at_line "$at")" "$(at_line $(($(date +%s) + 86400)))" "    completed_at: '2026-01-01T00:00:00'"; do
    closed_with "$line"
    full_sweep --cmd 900
    [ "$status" -eq 0 ]
    untouched cmd900_ashigaru1
    grep -q '閉じた刻(archive の completed_at)が' "$(latest_tsv)"
  done
  # the shapes in the archive: with and without a zone, quoted either way, with a comment
  local naive; naive=$(date -d "@$at" +%Y-%m-%dT%H:%M:%S)
  for line in "  completed_at: '$naive'" "  completed_at: \"$naive\"" "  completed_at: $naive  # by hand"; do
    mkplace cmd900_ashigaru1
    age_files cmd900_ashigaru1 $((at - 100))
    closed_with "$line"
    full_sweep --cmd 900
    [ "$status" -eq 0 ]
    swept cmd900_ashigaru1
  done
}

@test "35) a place with a part that cannot be read is not swept as closed, and the row names the part" {
  mkclosed 900
  mkplace cmd900_ashigaru1
  mkdir -p "$W/cmd900_ashigaru1/shut"; chmod 000 "$W/cmd900_ashigaru1/shut"
  full_sweep --cmd 900
  chmod 755 "$W/cmd900_ashigaru1/shut"
  [ "$status" -eq 0 ]
  untouched cmd900_ashigaru1
  grep -q "閉じた後の変化を確かめられぬ(読めぬ: .*cmd900_ashigaru1/shut" "$(latest_tsv)"
}
