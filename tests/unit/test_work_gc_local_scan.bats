#!/usr/bin/env bats

# Tests for the local-scan part of scripts/work_gc.sh
# .work/local-scan は dir ごとには判じず、その下の run.* を 1 つずつ古さで判じる。
# 本物の .work には触れぬ: WORK_GC_ROOT と WORK_GC_SESSIONS_DIR を BATS_TEST_TMPDIR 配下に差し替える。

bats_require_minimum_version 1.5.0

setup() {
  export WORK_GC_ROOT="$BATS_TEST_TMPDIR/root"
  export WORK_GC_SESSIONS_DIR="$BATS_TEST_TMPDIR/sessions"
  unset WORK_GC_ARCHIVE_DIR WORK_GC_SCRIPT WORK_GC_TIMEOUT
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  R="$WORK_GC_ROOT"
  W="$R/.work"
  S="$W/local-scan"
  GC="$BATS_TEST_DIRNAME/../../scripts/work_gc.sh"
  mkdir -p "$S" "$R/queue/tasks" "$R/config" "$WORK_GC_SESSIONS_DIR"
}

teardown() {
  chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

# $1=dir の中の全ての物の更新の刻を $2 にする
age() { find "$1" -exec touch -h -d "$2" {} +; }

# run.* を作る: $1=名 $2=刻
mkrun() {
  mkdir -p "$S/$1/tmp"
  echo "scan output $1" >"$S/$1/scan.log"
  echo "x" >"$S/$1/tmp/x"
  age "$S/$1" "$2"
}

# 中に .git を持つ run.*(clone の形): $1=名。.git の中だけ新しく、作業木の file は古い
mkrun_git() {
  mkdir -p "$S/$1/tree"
  git init -q "$S/$1/tree"
  echo hello >"$S/$1/tree/a.txt"
  git -C "$S/$1/tree" add a.txt
  git -C "$S/$1/tree" -c commit.gpgsign=false commit -q -m init
  echo "scan output $1" >"$S/$1/scan.log"
  find "$S/$1" -name .git -prune -o -exec touch -h -d '30 days ago' {} +
  touch "$S/$1/tree/.git/index"
}

latest_tsv() { ls -1 "$R"/logs/work_gc/*.tsv | tail -n 1; }

@test "ls1) dry-run は何も消さず、古い run.* を消す予定・新しい run.* を残したと記す" {
  mkrun run.old1 '30 days ago'
  mkrun run.old2 '10 days ago'
  mkrun run.new1 '1 hour ago'
  run bash "$GC"
  [ "$status" -eq 0 ]
  [ -d "$S/run.old1" ] && [ -d "$S/run.old2" ] && [ -d "$S/run.new1" ]
  t=$(latest_tsv)
  grep -F "$S/run.old1" "$t" | grep -qF '消す予定'
  grep -F "$S/run.old2" "$t" | grep -qF '消す予定'
  grep -F "$S/run.new1" "$t" | grep -qF '残した'
  [ "$(grep -c "$S/run\." "$t")" -eq 3 ]
}

@test "ls2) --apply は古い run.* だけ消し、新しい run.* と local-scan 自身は残す" {
  mkrun run.old1 '30 days ago'
  mkrun run.old2 '10 days ago'
  mkrun run.new1 '1 hour ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$S/run.old1" ]
  [ ! -e "$S/run.old2" ]
  [ -f "$S/run.new1/scan.log" ]
  [ -d "$S" ]
  t=$(latest_tsv)
  grep -F "$S/run.old1" "$t" | grep -qF '消した'
  grep -F "$S/run.old2" "$t" | grep -qF '消した'
  grep -F "$S/run.new1" "$t" | grep -qF '残した'
}

@test "ls3) 中に .git を持つ古い run.* は、.git の中の新しい刻に引かれず消える" {
  mkrun_git run.git1
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$S/run.git1" ]
  [ -d "$S" ]
}

@test "ls4) --days で古さの境が動く(--days 20 なら 10 日前の run.* は残る)" {
  mkrun run.old1 '30 days ago'
  mkrun run.mid1 '10 days ago'
  run bash "$GC" --apply --days 20
  [ "$status" -eq 0 ]
  [ ! -e "$S/run.old1" ]
  [ -d "$S/run.mid1" ]
}

@test "ls5) _keep の在る古い run.* と、進行中の task の本文に名が出る run.* は残す" {
  mkrun run.keep1 '30 days ago'
  touch -d '30 days ago' "$S/run.keep1/_keep"
  mkrun run.busy1 '30 days ago'
  mkrun run.gone1 '30 days ago'
  printf 'task_id: t1\nstatus: assigned\ndescription: look at run.busy1\n' >"$R/queue/tasks/ashigaru1.yaml"
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$S/run.keep1" ]
  [ -d "$S/run.busy1" ]
  [ ! -e "$S/run.gone1" ]
}

@test "ls6) run.* でない物と symlink の run.* には触れぬ" {
  mkrun run.old1 '30 days ago'
  echo "note" >"$S/notes.txt"
  touch -d '30 days ago' "$S/notes.txt"
  mkdir -p "$BATS_TEST_TMPDIR/outside"
  echo "keep me" >"$BATS_TEST_TMPDIR/outside/f"
  ln -s "$BATS_TEST_TMPDIR/outside" "$S/run.link1"
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$S/run.old1" ]
  [ -f "$S/notes.txt" ]
  [ -L "$S/run.link1" ]
  [ -f "$BATS_TEST_TMPDIR/outside/f" ]
}

@test "ls7) worktree に登録された路を含む古い run.* は残す" {
  git init -q "$R"
  git -C "$R" -c commit.gpgsign=false commit -q --allow-empty -m init
  mkdir -p "$S/run.wt1"
  git -C "$R" worktree add -q "$S/run.wt1/wt" -b wtb
  echo "x" >"$S/run.wt1/scan.log"
  age "$S/run.wt1" '30 days ago'
  mkrun run.old1 '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$S/run.wt1/wt" ]
  [ ! -e "$S/run.old1" ]
}

@test "ls8) local-scan が空でも・全部新しくても dir は残り、何も消えぬ" {
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$S" ]
  mkrun run.new1 '1 hour ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$S/run.new1" ]
}

@test "ls9) 他の .work 直下の dir の判じは変わらぬ(古い物は今までどおり)" {
  mkdir -p "$W/oldother"
  echo "evidence" >"$W/oldother/evidence.txt"
  age "$W/oldother" '30 days ago'
  mkrun run.old1 '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/oldother/evidence.txt" ]
  [ ! -e "$S/run.old1" ]
  grep -F "$W/oldother" "$(latest_tsv)" | grep -qF '残した'
}

@test "ls10) worktree の一覧が取れぬ時は、古い run.* も消さぬ" {
  mkdir -p "$BATS_TEST_TMPDIR/broken"
  echo 'gitdir: /nonexistent' >"$BATS_TEST_TMPDIR/broken/.git"
  printf 'projects:\n  - id: broken\n    path: "%s"\n' "$BATS_TEST_TMPDIR/broken" >"$R/config/projects.yaml"
  mkrun run.old1 '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 1 ]
  [ -f "$S/run.old1/scan.log" ]
}

@test "ls11) 古い symlink の run.* は、残したと記して失敗にしない" {
  mkdir -p "$W/target"
  echo keep >"$W/target/f"
  ln -s "$W/target" "$S/run.link"
  touch -h -d '30 days ago' "$S/run.link"
  age "$W/target" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -L "$S/run.link" ]
  [ -f "$W/target/f" ]
  grep -F "$S/run.link" "$(latest_tsv)" | grep -qF 'symlink'
}

@test "ls12) 読めぬ所が在る run.* と、借り手を数え切れぬ run.* は残し、読めなかった路を訳に記す" {
  mkrun run.shut '30 days ago'
  mkdir "$S/run.shut/hidden"
  age "$S/run.shut" '30 days ago'
  chmod 000 "$S/run.shut/hidden"
  mkrun_git run.lends
  mkdir -p "$W/other/closed"
  chmod 000 "$W/other/closed"
  run bash "$GC" --apply
  chmod 755 "$S/run.shut/hidden" "$W/other/closed"
  [ "$status" -eq 0 ]
  [ -f "$S/run.shut/scan.log" ] && [ -f "$S/run.lends/tree/a.txt" ]
  grep -F "$S/run.shut"$'\t' "$(latest_tsv)" | grep -q '走査できず(.*読めぬ: .*run.shut/hidden'
  grep -F "$S/run.lends"$'\t' "$(latest_tsv)" | grep -q '借り手を数え切れぬ(読めぬ: .*other/closed'
}

@test "ls13) 中の写しを探し切れぬ run.* は残し、訳を記す" {
  mkrun run.a '30 days ago'
  local shim="$BATS_TEST_TMPDIR/shim"
  mkdir -p "$shim"
  # 写しを探す find と、読めぬ所を問う find だけを失敗させる
  printf '%s\n' '#!/bin/bash' 'for a in "$@"; do' '  case "$a" in HEAD|-false) echo "find: x: Permission denied" >&2; exit 1 ;; esac' \
    'done' "exec $(type -P find) \"\$@\"" >"$shim/find"
  chmod +x "$shim/find"
  PATH="$shim:$PATH" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$S/run.a/scan.log" ]
  grep -F "$S/run.a"$'\t' "$(latest_tsv)" | grep -qF '走査できず(中の写しの貸し借りを見られぬ・読めぬ: x: Permission denied'
}
