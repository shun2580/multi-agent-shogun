#!/usr/bin/env bats

# Tests for scripts/work_gc.sh と scripts/work_gc_boot.sh (cmd_478・殿の命 msg_20261218_factory218)
# 本物の .work と /tmp/claude-<uid> には触れぬ: WORK_GC_ROOT と WORK_GC_SESSIONS_DIR を
# BATS_TEST_TMPDIR 配下に差し替える(done.sh の DONE_ROOT と同じ形)。git は利用者の設定を読まぬ。

bats_require_minimum_version 1.5.0

setup() {
  export WORK_GC_ROOT="$BATS_TEST_TMPDIR/root"
  export WORK_GC_SESSIONS_DIR="$BATS_TEST_TMPDIR/sessions"
  unset WORK_GC_ARCHIVE_DIR WORK_GC_SCRIPT WORK_GC_TIMEOUT
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  R="$WORK_GC_ROOT"
  W="$R/.work"
  GC="$BATS_TEST_DIRNAME/../../scripts/work_gc.sh"
  BOOT="$BATS_TEST_DIRNAME/../../scripts/work_gc_boot.sh"
  mkdir -p "$W" "$R/queue/tasks" "$R/config" "$WORK_GC_SESSIONS_DIR"
}

teardown() {
  # 書けぬ dir を作った試験の後始末(bats の掃除が消せるように)
  chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

# --- 道具 ---------------------------------------------------------------------

# $1=dir の中の全ての物の更新の刻を $2(例 '30 days ago')にする
age() { find "$1" -exec touch -h -d "$2" {} +; }

# 古い dir を作る: $1=名。中に証拠の file と node_modules を置く
mkold() {
  mkdir -p "$W/$1/node_modules/pkg"
  echo "evidence $1" >"$W/$1/evidence.txt"
  echo "dep" >"$W/$1/node_modules/pkg/index.js"
  age "$W/$1" '30 days ago'
}

# push 済みで清い clone を $W/$1 に作る(まだ古くしない)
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

# --- 殿の命の 6 つの場合 ---------------------------------------------------------

@test "1) dry-run(既定)では何も消えぬ。消す予定が tsv に記される" {
  mkold old1
  mkclone cl1
  age "$W/cl1" '30 days ago'
  mkdir -p "$W/old2/db/6"
  : >"$W/old2/db/6/vulnerability.db"
  age "$W/old2" '30 days ago'

  run bash "$GC"
  [ "$status" -eq 0 ]
  [ -d "$W/old1/node_modules/pkg" ]
  [ -f "$W/old1/evidence.txt" ]
  [ -f "$W/cl1/a.txt" ]
  [ -f "$W/old2/db/6/vulnerability.db" ]
  tsv="$(latest_tsv)"
  grep -q '消す予定' "$tsv"
  ! grep -q $'\t消した\t' "$tsv"
  grep -q '合計(消す)' "$tsv"
  grep -q '^# end mode=dry-run state=complete exit=0' "$tsv"
}

@test "2) --days より新しい dir には触らぬ(--apply でも)。古い dir は同じ走りで片づく" {
  mkold old1
  mkdir -p "$W/young1/node_modules"
  echo new >"$W/young1/node_modules/x.js"     # 今の刻のまま

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/young1/node_modules/x.js" ]
  [ ! -e "$W/old1/node_modules" ]
  [ -f "$W/old1/evidence.txt" ]               # 証拠は残る

  # --days を伸ばせば 30 日前の dir も新しい側に入り、触らぬ
  mkold old2
  run bash "$GC" --apply --days 60
  [ "$status" -eq 0 ]
  [ -d "$W/old2/node_modules/pkg" ]
}

@test "3a) worktree を含む dir は残す(登録簿の repo の worktree list を読む)" {
  local primary="$BATS_TEST_TMPDIR/primary"
  git init -q -b main "$primary"
  echo x >"$primary/f"
  git -C "$primary" add f
  git -C "$primary" -c commit.gpgsign=false commit -q -m init
  mkdir -p "$W/wtdir"
  git -C "$primary" worktree add -q "$W/wtdir/wt" -b wtbranch
  mkdir -p "$W/wtdir/node_modules"
  echo d >"$W/wtdir/node_modules/m.js"
  age "$W/wtdir" '30 days ago'
  printf 'projects:\n  - id: primary\n    path: "%s"   # 試験\n' "$primary" >"$R/config/projects.yaml"

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$W/wtdir/wt" ]
  [ -d "$W/wtdir/node_modules" ]
  grep -q 'worktree' "$(latest_tsv)"
}

@test "3b) _keep の dir を残す" {
  mkold kept
  : >"$W/kept/_keep"
  age "$W/kept" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$W/kept/node_modules/pkg" ]
  grep -q '_keep' "$(latest_tsv)"
}

@test "3c) 進行中(assigned / in_progress)の task の本文に名が出る dir を残し、done の task では守らぬ" {
  mkold busy_dir
  mkold finished_dir
  cat >"$R/queue/tasks/ashigaru1.yaml" <<'EOF'
task:
  task_id: t1
  status: in_progress
  description: |
    一時の物は .work/busy_dir/ に置け。
EOF
  cat >"$R/queue/tasks/ashigaru2.yaml" <<'EOF'
task:
  task_id: t2
  status: done
  description: |
    一時の物は .work/finished_dir/ に置いた。
EOF
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$W/busy_dir/node_modules/pkg" ]
  [ ! -e "$W/finished_dir/node_modules" ]
}

@test "4) push しておらぬ commit・変更・stash のある clone を残し、清い clone は消える" {
  mkclone clean
  mkclone dirty
  echo more >"$W/dirty/untracked.txt"
  mkclone unpushed
  echo u >"$W/unpushed/b.txt"
  git -C "$W/unpushed" add b.txt
  git -C "$W/unpushed" -c commit.gpgsign=false commit -q -m local
  mkclone stashed
  echo s >>"$W/stashed/a.txt"
  git -C "$W/stashed" stash -q
  for d in clean dirty unpushed stashed; do age "$W/$d" '30 days ago'; done

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/clean" ]
  [ -f "$W/dirty/untracked.txt" ]
  [ -f "$W/unpushed/b.txt" ]
  [ -d "$W/stashed/.git" ]
  tsv="$(latest_tsv)"
  grep -q '変更' "$tsv"
  grep -q 'push しておらぬ commit' "$tsv"
  grep -q 'stash が在る' "$tsv"
}

@test "5) 固めた物が壊れておれば元を残して exit 非 0(zstd を偽にして壊す)" {
  mkdir -p "$W/evid"
  echo "keep me" >"$W/evid/evidence.txt"
  age "$W/evid" '30 days ago'
  local stubs="$BATS_TEST_TMPDIR/stubs" arch="$BATS_TEST_TMPDIR/arch"
  mkdir -p "$stubs"
  cat >"$stubs/zstd" <<'SH'
#!/bin/bash
# 偽の zstd: 作る時は壊れた物を書き、-t / -d は必ず失敗する
for a in "$@"; do
  if [ "$a" = "-t" ] || [ "$a" = "-d" ]; then exit 1; fi
done
cat >/dev/null
out=""
while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
echo junk >"$out"
exit 0
SH
  chmod +x "$stubs/zstd"

  WORK_GC_ARCHIVE_DIR="$arch" PATH="$stubs:$PATH" run bash "$GC" --apply
  [ "$status" -ne 0 ]
  [ -f "$W/evid/evidence.txt" ]
  tsv="$(latest_tsv)"
  grep -q $'\t失敗\t' "$tsv"
  grep -q '^# end mode=apply state=incomplete exit=1' "$tsv"
}

@test "5b) 本物の zstd で固めた時は、zstd -t と tar -tf が通り、元が消える" {
  mkdir -p "$W/evid"
  echo "keep me" >"$W/evid/evidence.txt"
  age "$W/evid" '30 days ago'
  local arch="$BATS_TEST_TMPDIR/arch"
  WORK_GC_ARCHIVE_DIR="$arch" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/evid" ]
  [ -f "$arch/evid.tar.zst" ]
  zstd -t -q "$arch/evid.tar.zst"
  tar --zstd -tf "$arch/evid.tar.zst" | grep -q 'evid/evidence.txt'
  grep -q $'\t固めた\t' "$(latest_tsv)"
}

@test "6) WORK_GC_ARCHIVE_DIR が無い時は固めぬ(古い証拠の dir はそのまま置く)" {
  mkdir -p "$W/evid"
  echo "keep me" >"$W/evid/evidence.txt"
  age "$W/evid" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/evid/evidence.txt" ]
  [ -z "$(find "$BATS_TEST_TMPDIR" -name '*.tar.zst' -print -quit)" ]
  grep -q 'WORK_GC_ARCHIVE_DIR が無い' "$(latest_tsv)"
}

# --- 追加の試験 ----------------------------------------------------------------

@test "7) .work の中の symlink が root の外を指しても、外は消えぬ" {
  local out="$BATS_TEST_TMPDIR/outside"
  mkdir -p "$out/node_modules"
  echo precious >"$out/precious.txt"
  echo dep >"$out/node_modules/m.js"
  # (a) 的の中の node_modules の中の symlink
  mkold inner
  ln -s "$out" "$W/inner/node_modules/escape"
  age "$W/inner" '30 days ago'
  # (b) .work 直下の symlink
  ln -s "$out" "$W/toplink"

  run bash "$GC" --apply
  [ "$status" -ne 0 ]                          # 直下の外向きの symlink は記して exit 非 0
  [ -f "$out/precious.txt" ]
  [ -f "$out/node_modules/m.js" ]
  [ ! -e "$W/inner/node_modules" ]             # symlink を辿らず、的の中の物だけ消えた
  [ -L "$W/toplink" ]
  grep -q 'root の .work の外' "$(latest_tsv)"
}

@test "8) 古い session(2 段目の dir)は tsv に記されるだけで消えぬ。新しい session と 1 段目の dir は記さぬ" {
  S="$WORK_GC_SESSIONS_DIR"
  mkdir -p "$S/-home-x-proj/old-sess/sub" "$S/-home-x-proj/new-sess" "$S/s/old-id/sub"
  echo a >"$S/-home-x-proj/old-sess/sub/f"
  echo b >"$S/-home-x-proj/new-sess/f"
  echo c >"$S/s/old-id/sub/f"
  age "$S/-home-x-proj/old-sess" '10 days ago'
  age "$S/s/old-id" '10 days ago'

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$S/-home-x-proj/old-sess/sub/f" ]
  [ -f "$S/-home-x-proj/new-sess/f" ]
  [ -f "$S/s/old-id/sub/f" ]
  tsv="$(latest_tsv)"
  grep -q "$S/-home-x-proj/old-sess"$'\t'"[0-9]*"$'\t'"消さず(作業木の外)" "$tsv"
  grep -q "$S/s/old-id"$'\t'"[0-9]*"$'\t'"消さず(作業木の外)" "$tsv"
  ! grep -q 'new-sess' "$tsv"
  # 1 段目の dir そのもの(-home-x-proj と s)は記さぬ
  ! grep -q "^$S/-home-x-proj"$'\t' "$tsv"
  ! grep -q "^$S/s"$'\t' "$tsv"
  grep -q '合計(作業木の外・消さず)' "$tsv"
}

@test "9) 失敗は exit 非 0 で、それまでにした事が tsv に残る" {
  mkold a_first
  mkold b_locked
  chmod a-w "$W/b_locked"                      # node_modules を消せぬ
  run bash "$GC" --apply
  [ "$status" -ne 0 ]
  [ ! -e "$W/a_first/node_modules" ]           # 先の物は消えた
  tsv="$(latest_tsv)"
  grep -q $'a_first/node_modules\t[0-9]*\t消した\t' "$tsv"
  grep -q $'b_locked/node_modules\t[0-9]*\t失敗\t' "$tsv"
  grep -q '^# end mode=apply state=incomplete exit=1' "$tsv"
  chmod u+w "$W/b_locked"
}

@test "10) 名の dir・DB の dir・DB 以外が同居する dir の扱い" {
  mkdir -p "$W/mix/vendor" "$W/mix/gocache" "$W/mix/.next" "$W/mix/venv" "$W/mix/grype/db/6" "$W/mix/shared"
  : >"$W/mix/vendor/v" ; : >"$W/mix/gocache/g"; : >"$W/mix/.next/n"; : >"$W/mix/venv/p"
  : >"$W/mix/grype/db/6/vulnerability.db"; echo '{}' >"$W/mix/grype/db/6/import.json"
  : >"$W/mix/shared/vulnerability.db"; echo results >"$W/mix/shared/results.json"
  echo ev >"$W/mix/evidence.txt"
  age "$W/mix" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/mix/vendor" ] && [ ! -e "$W/mix/gocache" ] && [ ! -e "$W/mix/.next" ] && [ ! -e "$W/mix/venv" ]
  [ ! -e "$W/mix/grype/db/6" ]
  [ -f "$W/mix/shared/results.json" ]          # DB 以外の物と同居する dir は残す
  [ -f "$W/mix/evidence.txt" ]
}

@test "10b) grype の付属物(last_update_check・metadata.json・import.json)だけの DB の dir は消える" {
  mkdir -p "$W/gdb/grype/db/6"
  : >"$W/gdb/grype/db/6/vulnerability.db"
  : >"$W/gdb/grype/db/6/last_update_check"
  echo '{}' >"$W/gdb/grype/db/6/metadata.json"
  echo '{}' >"$W/gdb/grype/db/6/import.json"
  echo ev >"$W/gdb/evidence.txt"
  age "$W/gdb" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/gdb/grype/db/6" ]
  [ -f "$W/gdb/evidence.txt" ]
  grep -q $'grype/db/6\t[0-9]*\t消した\t' "$(latest_tsv)"
}

@test "10c) 付属物以外の file が 1 つ混じる DB の dir は残り、理由が tsv に出る" {
  mkdir -p "$W/gdb2/db/6"
  : >"$W/gdb2/db/6/vulnerability.db"
  : >"$W/gdb2/db/6/last_update_check"
  echo '{}' >"$W/gdb2/db/6/metadata.json"
  echo keep >"$W/gdb2/db/6/notes.txt"
  age "$W/gdb2" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/gdb2/db/6/vulnerability.db" ]
  [ -f "$W/gdb2/db/6/notes.txt" ]
  grep -q $'db/6\t[0-9]*\t残した(内)\t.*DB 以外の物が在る(残す): notes.txt' "$(latest_tsv)"
}

# --- cmd_484: 新しい dir は量らぬ -----------------------------------------------

# find と du の呼びを 1 行ずつ記してから本物を呼ぶ偽の道具
stub_logging_tools() {
  local stubs="$BATS_TEST_TMPDIR/logstubs" tool real
  mkdir -p "$stubs"
  for tool in find du; do
    real=$(command -v "$tool")
    cat >"$stubs/$tool" <<SH
#!/bin/bash
echo "$tool \$*" >>"$BATS_TEST_TMPDIR/tool_calls"
exec "$real" "\$@"
SH
    chmod +x "$stubs/$tool"
  done
  : >"$BATS_TEST_TMPDIR/tool_calls"
  STUBS="$stubs"
}

@test "15) 新しい dir は新しい file 1 つで打ち切り、量らず、tsv の大きさは「-」。古い dir は今どおり量って消す" {
  mkdir -p "$W/young1/node_modules"
  echo new >"$W/young1/node_modules/x.js"
  echo old >"$W/young1/old.txt"
  touch -d '30 days ago' "$W/young1/old.txt"
  mkdir -p "$W/young_empty"                      # file の無い新しい dir
  mkold old1
  stub_logging_tools

  PATH="$STUBS:$PATH" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"量らぬ dir 2 個を除く"* ]]
  local calls="$BATS_TEST_TMPDIR/tool_calls" tsv
  tsv="$(latest_tsv)"

  # 新しい dir: du は呼ばず、find は -print -quit の打ち切りの 1 回だけ
  ! grep -q "^du .*$W/young1" "$calls"
  ! grep -q "^du .*$W/young_empty" "$calls"
  [ "$(grep -c "^find $W/young1 " "$calls")" -eq 1 ]
  grep -q "^find $W/young1 -mindepth 1 -name .git -prune -o -type f -mmin -[0-9]* -print -quit$" "$calls"
  grep -q "^$W/young1"$'\t'"-"$'\t'"残した"$'\t' "$tsv"
  grep -q "^$W/young_empty"$'\t'"-"$'\t'"残した"$'\t' "$tsv"
  [ -f "$W/young1/node_modules/x.js" ]

  # 古い dir: 量って消す。大きさの欄は数字
  grep -q "^du -sb -- $W/old1" "$calls"
  grep -q "^$W/old1/node_modules"$'\t'"[1-9][0-9]*"$'\t'"消した"$'\t' "$tsv"
  grep -q "^$W/old1"$'\t'"[1-9][0-9]*"$'\t'"残した"$'\t' "$tsv"
  [ ! -e "$W/old1/node_modules" ]
  grep -q $'^合計(残す)\t[0-9]*\t-\t.*量らぬ dir 2 個を除く' "$tsv"
}

@test "15b) 新しい dir が無ければ合計に断りを書かぬ" {
  mkold old1
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [[ "$output" != *"量らぬ"* ]]
  ! grep -q '量らぬ' "$(latest_tsv)"
}

@test "16) 消せずに残った古い session の警告は残る(大きさつきの行と合計)。新しい dir を飛ばしても消えぬ" {
  S="$WORK_GC_SESSIONS_DIR"
  mkdir -p "$S/-home-x-proj/stuck/sub" "$W/young1"
  echo left >"$S/-home-x-proj/stuck/sub/f"
  echo new >"$W/young1/n"
  age "$S/-home-x-proj/stuck" '10 days ago'
  chmod a-w "$S/-home-x-proj/stuck/sub"          # 中の file を消せぬ session

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"作業木の外(消さず)"* ]]
  tsv="$(latest_tsv)"
  grep -q "^$S/-home-x-proj/stuck"$'\t'"[1-9][0-9]*"$'\t'"消さず(作業木の外)"$'\t' "$tsv"
  grep -q $'^合計(作業木の外・消さず)\t[1-9]' "$tsv"
  [ -f "$S/-home-x-proj/stuck/sub/f" ]
}

# --- 新しさの判じは .git の中を見ぬ・worktree を含む dir は古さも大きさも調べぬ ----------

@test "17) .git の中の刻が新しくても、作業木が古い dir は古いと判じる(pack・index の刻は作業の印でない)。清い clone は片づく" {
  mkclone stale
  git -C "$W/stale" gc -q
  age "$W/stale" '30 days ago'
  # 本陣と hardlink で共有する pack の freshen・git status の index 書き直しを真似る: .git の中だけ今の刻にする
  find "$W/stale/.git" -type f -exec touch {} +
  [ -n "$(find "$W/stale/.git" -type f -mmin -5 -print -quit)" ]
  [ -z "$(find "$W/stale" -name .git -prune -o -type f -mmin -5 -print -quit)" ]

  run bash "$GC"
  [ "$status" -eq 0 ]
  tsv="$(latest_tsv)"
  ! grep -q "^$W/stale"$'\t'"-"$'\t' "$tsv"
  grep -q "^$W/stale"$'\t'"[1-9][0-9]*"$'\t'"消す予定"$'\t' "$tsv"
  [ -d "$W/stale/.git" ]

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/stale" ]
}

@test "17b) 作業木に新しい file が在れば、.git の中が古くても新しい(.git を除くのは .git の中だけ)" {
  mkclone fresh
  age "$W/fresh" '30 days ago'
  echo new >"$W/fresh/new.txt"
  mkclone sub
  mkdir -p "$W/fresh_outer"
  mv "$W/sub" "$W/fresh_outer/sub"
  age "$W/fresh_outer" '30 days ago'
  echo new >"$W/fresh_outer/sub/inner_new.txt"     # 中の clone の作業木の新しい file

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  tsv="$(latest_tsv)"
  grep -q "^$W/fresh"$'\t'"-"$'\t'"残した"$'\t'"新しい" "$tsv"
  grep -q "^$W/fresh_outer"$'\t'"-"$'\t'"残した"$'\t'"新しい" "$tsv"
  [ -d "$W/fresh/.git" ]
  [ -d "$W/fresh_outer/sub/.git" ]
}

@test "17c) file が .git の中にしか無い dir は、dir 自身の刻で判じる(新しい dir は残り、古い dir は片づく)" {
  git init -q "$W/gitonly_new"
  git init -q "$W/gitonly_old"
  age "$W/gitonly_old" '30 days ago'
  [ -n "$(find "$W/gitonly_new/.git" -type f -print -quit)" ]

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  tsv="$(latest_tsv)"
  grep -q "^$W/gitonly_new"$'\t'"-"$'\t'"残した"$'\t'"新しい" "$tsv"
  [ -d "$W/gitonly_new/.git" ]
  [ ! -e "$W/gitonly_old" ]
}

@test "18) worktree を含む dir は、新旧に依らず古さを調べず・大きさを量らず残し、tsv の大きさは「-」" {
  local primary="$BATS_TEST_TMPDIR/primary"
  git init -q -b main "$primary"
  echo x >"$primary/f"
  git -C "$primary" add f
  git -C "$primary" -c commit.gpgsign=false commit -q -m init
  mkdir -p "$W/wtold" "$W/wtnew"
  git -C "$primary" worktree add -q "$W/wtold/wt" -b b_old
  git -C "$primary" worktree add -q "$W/wtnew/wt" -b b_new
  mkdir -p "$W/wtold/node_modules"
  echo d >"$W/wtold/node_modules/m.js"
  age "$W/wtold" '30 days ago'
  mkold plainold
  printf 'projects:\n  - id: primary\n    path: "%s"\n' "$primary" >"$R/config/projects.yaml"
  stub_logging_tools

  PATH="$STUBS:$PATH" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  local calls="$BATS_TEST_TMPDIR/tool_calls" tsv
  tsv="$(latest_tsv)"
  # 両方の worktree の dir に、find も du も向けぬ
  ! grep -q "^du .*$W/wtold" "$calls"
  ! grep -q "^du .*$W/wtnew" "$calls"
  ! grep -q "^find $W/wtold " "$calls"
  ! grep -q "^find $W/wtnew " "$calls"
  grep -q "^$W/wtold"$'\t'"-"$'\t'"残した"$'\t'".*worktree" "$tsv"
  grep -q "^$W/wtnew"$'\t'"-"$'\t'"残した"$'\t'".*worktree" "$tsv"
  [ -d "$W/wtold/node_modules" ]
  [ -d "$W/wtold/wt" ]
  [ -d "$W/wtnew/wt" ]
  # 他の古い dir は今どおり量って片づく
  grep -q "^du -sb -- $W/plainold" "$calls"
  [ ! -e "$W/plainold/node_modules" ]
  [[ "$output" == *"量らぬ dir 2 個を除く"* ]]
  grep -q $'^合計(残す)\t[0-9]*\t-\t.*量らぬ dir 2 個を除く' "$tsv"
}

# --- 旗と包み(skill の標準 2: 旗が off の時は本来消える物も消さず exit 0) -------------

make_settings() { # $1=features の work_gc の行(空なら欄を書かぬ)
  {
    echo "features:"
    echo "  yaml_guard_enabled: enforce"
    [ -n "$1" ] && echo "  $1"
    echo "  usage_gate: on"
    echo "feature_freeze:"
    echo "  active: false"
  } >"$R/config/settings.yaml"
}

stub_gc() { # 呼ばれた印を残す偽の work_gc.sh。$1=終了コード
  cat >"$BATS_TEST_TMPDIR/stub_gc.sh" <<SH
#!/bin/bash
echo "called \$*" >>"$BATS_TEST_TMPDIR/stub_calls"
echo "tsv: /fake/logs/work_gc/stub.tsv"
exit $1
SH
  chmod +x "$BATS_TEST_TMPDIR/stub_gc.sh"
  export WORK_GC_SCRIPT="$BATS_TEST_TMPDIR/stub_gc.sh"
}

@test "11) 旗が off・欄が無い・空・未知の値の時、包みは work_gc.sh を呼ばず exit 0(消える物も消えぬ)" {
  mkold old1
  local line
  for line in "work_gc: off" "" "work_gc:" "work_gc: yes" "work_gc: ON" "work_gc: onn"; do
    make_settings "$line"
    : >"$BATS_TEST_TMPDIR/stub_calls"
    stub_gc 0
    run bash "$BOOT"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -s "$BATS_TEST_TMPDIR/stub_calls" ]
    # 本物の work_gc.sh でも、旗が off なら古い node_modules は残る
    unset WORK_GC_SCRIPT
    run bash "$BOOT"
    [ "$status" -eq 0 ]
    [ -d "$W/old1/node_modules/pkg" ]
  done
  [ ! -d "$R/logs/work_gc" ]                   # work_gc.sh に入っておらぬ(tsv の dir も無い)
}

@test "11b) 旗が on の時、包みは work_gc.sh --apply を呼ぶ(本物でも古い node_modules が消える)" {
  make_settings "work_gc: on   # cmd_478"
  stub_gc 0
  run bash "$BOOT"
  [ "$status" -eq 0 ]
  grep -qx 'called --apply' "$BATS_TEST_TMPDIR/stub_calls"

  unset WORK_GC_SCRIPT
  mkold old1
  run bash "$BOOT"
  [ "$status" -eq 0 ]
  [ ! -e "$W/old1/node_modules" ]
  [ -f "$W/old1/evidence.txt" ]
}

@test "12) work_gc.sh が非 0 の時、包みは赤字の警告と dashboard の行を出し、0 で返る。成功すれば行を消す" {
  make_settings "work_gc: on"
  printf '# 📊 戦況報告\n最終更新: 2026-12-18 00:00\n\n本文\n' >"$R/dashboard.md"
  stub_gc 1
  run --separate-stderr bash "$BOOT"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *$'\033[1;31m'* ]]
  [[ "$stderr" == *"work_gc 失敗: /fake/logs/work_gc/stub.tsv"* ]]
  grep -q '^> 🚨 work_gc 失敗: /fake/logs/work_gc/stub.tsv' "$R/dashboard.md"
  # 目立つ所=「最終更新」の行の直後。本文は残る
  [ "$(sed -n 2p "$R/dashboard.md")" = "最終更新: 2026-12-18 00:00" ]
  grep -q '^本文$' "$R/dashboard.md"
  # 2 度失敗しても行は 1 つだけ
  run bash "$BOOT"
  [ "$(grep -c 'work_gc 失敗' "$R/dashboard.md")" -eq 1 ]

  stub_gc 0
  run bash "$BOOT"
  [ "$status" -eq 0 ]
  ! grep -q 'work_gc 失敗' "$R/dashboard.md"
  grep -q '^本文$' "$R/dashboard.md"
}

@test "13) 包みと work_gc.sh の構文(bash -n)・shutsujin_departure.sh は呼びを持つ" {
  bash -n "$GC"
  bash -n "$BOOT"
  bash -n "$BATS_TEST_DIRNAME/../../shutsujin_departure.sh"
  grep -q 'work_gc_boot.sh' "$BATS_TEST_DIRNAME/../../shutsujin_departure.sh"
}

@test "14) 旗 features.work_gc は commit される config/settings.yaml.example で off。/tmp の下を消す字は work_gc.sh に無い" {
  grep -qE '^  work_gc: off' "$BATS_TEST_DIRNAME/../../config/settings.yaml.example"
  # 手元の settings.yaml(git で追わぬ)が在れば、そちらも on でない
  if [ -f "$BATS_TEST_DIRNAME/../../config/settings.yaml" ]; then
    ! grep -qE '^  work_gc: on' "$BATS_TEST_DIRNAME/../../config/settings.yaml"
  fi
  # コメントを除いた字に、/tmp を的にする rm・find や -delete が無い(D002)
  ! grep -v '^[[:space:]]*#' "$GC" | grep -E '(rm|find)[^#]*/tmp'
  ! grep -v '^[[:space:]]*#' "$GC" | grep -E -e '-delete'
}

@test "19) .work/dark は古くても、固める時(WORK_GC_ARCHIVE_DIR)も残る" {
  mkdir -p "$W/dark" "$W/ev2"
  echo "stop" >"$W/dark/STOP"
  echo "watched" >"$W/dark/watched"
  echo "keep me" >"$W/ev2/evidence.txt"
  age "$W/dark" '30 days ago'
  age "$W/ev2" '30 days ago'
  local arch="$BATS_TEST_TMPDIR/arch"
  WORK_GC_ARCHIVE_DIR="$arch" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/dark/STOP" ]
  [ -f "$W/dark/watched" ]
  [ "$(cat "$W/dark/STOP")" = "stop" ]
  [ "$(cat "$W/dark/watched")" = "watched" ]
  # 固めた物の中に dark の名が無い。ほかの古い dir は固められる
  [ -f "$arch/ev2.tar.zst" ]
  [ ! -e "$W/ev2" ]
  # 一覧を先に取る(tar が読めぬ時もここで落ちる)。中身が読めた事を見てから dark の名を探す
  local listed
  listed="$(tar --zstd -tf "$arch/ev2.tar.zst")"
  grep -qx 'ev2/evidence.txt' <<<"$listed"
  ! grep -q 'dark' <<<"$listed" || false
  [ -z "$(find "$arch" -name 'dark*' -print -quit)" ]
  grep -q '自動マージの止めの置き場' "$(latest_tsv)"
}

@test "19b) 名が dark で始まる別の dir は守らぬ" {
  mkdir -p "$W/dark-old"
  echo "evidence" >"$W/dark-old/evidence.txt"
  age "$W/dark-old" '30 days ago'
  local arch="$BATS_TEST_TMPDIR/arch"
  WORK_GC_ARCHIVE_DIR="$arch" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$arch/dark-old.tar.zst" ]
  zstd -t -q "$arch/dark-old.tar.zst"
  [ ! -e "$W/dark-old" ]
}
