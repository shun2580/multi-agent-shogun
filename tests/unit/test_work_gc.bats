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
  # 書けぬ・読めぬ dir を作った試験の後始末(bats の掃除が消せるように)
  chmod -R u+rwx "$BATS_TEST_TMPDIR" 2>/dev/null || true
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

# cmd_$1 を閉じた形にする(archive に在り、台帳に無い)
mkclosed() {
  mkdir -p "$R/queue/archive/cmds"
  printf "commands:\n- id: cmd_%s\n  status: done\n  completed_at: '%s'\n" "$1" "$(date +%Y-%m-%dT%H:%M:%S%:z)" \
    >"$R/queue/archive/cmds/cmd_$1.yaml"
  [ -f "$R/queue/shogun_to_karo.yaml" ] || printf 'commands:\n' >"$R/queue/shogun_to_karo.yaml"
}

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
  ! grep -q $'\t消した\t' "$tsv" || false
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
  ! grep -q 'new-sess' "$tsv" || false
  # 1 段目の dir そのもの(-home-x-proj と s)は記さぬ
  ! grep -q "^$S/-home-x-proj"$'\t' "$tsv" || false
  ! grep -q "^$S/s"$'\t' "$tsv" || false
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
  ! grep -q "^du .*$W/young1" "$calls" || false
  ! grep -q "^du .*$W/young_empty" "$calls" || false
  [ "$(grep -c "^find $W/young1 " "$calls")" -eq 1 ]
  # cmd_541: 今より先の更新の刻は状態の刻で見る式 (呼びは 1 回のまま)
  grep -q "^find $W/young1 -mindepth 1 -name .git -prune -o -type f ( ( ! -newermt @[0-9]* -mmin -[0-9]* ) -o ( -newermt @[0-9]* -cmin -[0-9]* ) ) -print -quit$" "$calls"
  grep -q "^$W/young1"$'\t'"-"$'\t'"残した"$'\t' "$tsv"
  grep -q "^$W/young_empty"$'\t'"-"$'\t'"残した"$'\t' "$tsv"
  [ -f "$W/young1/node_modules/x.js" ]

  # 古い dir: 量って消す。大きさの欄は数字
  grep -q "^du -s -B1 -- $W/old1" "$calls"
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
  ! grep -q '量らぬ' "$(latest_tsv)" || false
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
  ! grep -q "^$W/stale"$'\t'"-"$'\t' "$tsv" || false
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
  local origin="$BATS_TEST_TMPDIR/origin_empty.git"
  git init -q --bare "$origin"
  git clone -q "$origin" "$W/gitonly_new" 2>/dev/null
  git clone -q "$origin" "$W/gitonly_old" 2>/dev/null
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
  ! grep -q "^du .*$W/wtold" "$calls" || false
  ! grep -q "^du .*$W/wtnew" "$calls" || false
  ! grep -q "^find $W/wtold " "$calls" || false
  ! grep -q "^find $W/wtnew " "$calls" || false
  grep -q "^$W/wtold"$'\t'"-"$'\t'"残した"$'\t'".*worktree" "$tsv"
  grep -q "^$W/wtnew"$'\t'"-"$'\t'"残した"$'\t'".*worktree" "$tsv"
  [ -d "$W/wtold/node_modules" ]
  [ -d "$W/wtold/wt" ]
  [ -d "$W/wtnew/wt" ]
  # 他の古い dir は今どおり量って片づく
  grep -q "^du -s -B1 -- $W/plainold" "$calls"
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
  export WORK_GC_BOOT_WAIT=1   # 裏に放す形は test_work_gc_boot_catchup.bats が見る
  export WORK_GC_BOOT_NOW=1767236400   # 2026-01-01 12:00 JST (夜の時間の外)
  STUB_TSV="$BATS_TEST_TMPDIR/stub.tsv"   # 包みは読める tsv が在る時だけ成功と記すゆえ、本物と同じく置く
  printf '# work_gc mode=apply\n' >"$STUB_TSV"
  cat >"$BATS_TEST_TMPDIR/stub_gc.sh" <<SH
#!/bin/bash
echo "called \$*" >>"$BATS_TEST_TMPDIR/stub_calls"
echo "tsv: $STUB_TSV"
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

@test "11b) 旗が on で毎日の走りが off の時、包みは work_gc.sh --apply --daily を呼ぶ(本物でも古い node_modules が消える)" {
  make_settings "work_gc: on   # cmd_478"
  stub_gc 0
  run bash "$BOOT"
  [ "$status" -eq 0 ]
  grep -qx 'called --apply --daily' "$BATS_TEST_TMPDIR/stub_calls"

  unset WORK_GC_SCRIPT
  mkold old1
  export WORK_GC_NOW=$(($(date +%s) + 172800))   # 24 時間の見の「今」(ctime は作り置けぬ)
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
  [[ "$stderr" == *"【警告】work_gc 失敗(日の片づけ): $STUB_TSV (exit 1)"* ]]
  grep -qF "> 🚨 work_gc 失敗(日の片づけ・exit 1): $STUB_TSV" "$R/dashboard.md"
  # 目立つ所=「最終更新」の行の直後。本文は残る
  [ "$(sed -n 2p "$R/dashboard.md")" = "最終更新: 2026-12-18 00:00" ]
  grep -q '^本文$' "$R/dashboard.md"
  # 2 度失敗しても行は 1 つだけ
  run bash "$BOOT"
  [ "$(grep -c 'work_gc 失敗' "$R/dashboard.md")" -eq 1 ]

  stub_gc 0
  run bash "$BOOT"
  [ "$status" -eq 0 ]
  ! grep -q 'work_gc 失敗' "$R/dashboard.md" || false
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
  # 手元の config/settings.yaml は見ない: 初回の実行の後に on にする決まりで、今は on(殿の決め factory281)
  # コメントを除いた字に、/tmp を的にする rm・find や -delete が無い(D002)
  ! grep -v '^[[:space:]]*#' "$GC" | grep -E '(rm|find)[^#]*/tmp' || false
  ! grep -v '^[[:space:]]*#' "$GC" | grep -E -e '-delete' || false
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

# --- cmd_538: Go の部品置き場(pkg/mod)は置き場ごと消す ------------------------
# 本物の置き場は使わぬ。形を真似た偽の置き場を BATS_TEST_TMPDIR の下に作る。

# $1=置き場の路(…/pkg/mod)。Go と同じく、置き場・cache・host の dir は書けるまま、部品の中の dir は読み取り専用
mkstore() {
  local s="$1"
  mkdir -p "$s/cache/download/example.com/m/@v" "$s/example.com/m@v1.0.0/src/vendor/dep" "$s/example.com/m@v1.0.0/pkg"
  echo zip >"$s/cache/download/example.com/m/@v/v1.0.0.zip"
  echo 'package dep' >"$s/example.com/m@v1.0.0/src/vendor/dep/dep.go"
  echo 'package p' >"$s/example.com/m@v1.0.0/pkg/p.go"
}
lock_store() { find "$1/example.com/m@v1.0.0" -type d -exec chmod a-w {} +; }
mode_of() { stat -c %a -- "$1"; }
ro_dep() { printf '%s' "$1/example.com/m@v1.0.0/src/vendor/dep"; }
# 証拠と読み取り専用の置き場を持つ古い dir: $1=名
mkgo() {
  mkdir -p "$W/$1"
  echo "evidence $1" >"$W/$1/evidence.txt"
  mkstore "$W/$1/gopath/pkg/mod"
  age "$W/$1" '30 days ago'
  lock_store "$W/$1/gopath/pkg/mod"
}
assert_store_untouched() { # $1=置き場
  [ -f "$(ro_dep "$1")/dep.go" ]
  [ "$(mode_of "$(ro_dep "$1")")" = 555 ]
  [ "$(mode_of "$1/example.com/m@v1.0.0")" = 555 ]
}

@test "20) 読み取り専用の偽の置き場が、置き場ごと消える。証拠は残り、記録の file は出来ぬ" {
  mkgo go1
  [ "$(mode_of "$(ro_dep "$W/go1/gopath/pkg/mod")")" = 555 ]
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/go1/gopath/pkg/mod" ]
  [ -f "$W/go1/evidence.txt" ]
  tsv="$(latest_tsv)"
  grep -q "^$W/go1/gopath/pkg/mod"$'\t'"[1-9][0-9]*"$'\t'"消した"$'\t'"Go の部品置き場" "$tsv"
  [ "$(grep -c 'vendor' "$tsv")" -eq 0 ]        # 中の vendor は置き場にまとまる
  [ -z "$(find "$R/logs" -name '*.err.log' -print -quit)" ]
}

@test "20b) dry-run は置き場ごとの消す予定と大きさ(hardlink を除く)を出し、何も消さず権限も変えぬ" {
  mkgo go1
  local s="$W/go1/gopath/pkg/mod"
  chmod u+w "$s/example.com/m@v1.0.0/pkg"
  head -c 1048576 /dev/zero >"$W/go1/big"
  ln "$W/go1/big" "$s/example.com/m@v1.0.0/pkg/linked_out"   # 置き場の外にも link が在る=空かぬ
  chmod a-w "$s/example.com/m@v1.0.0/pkg"
  age "$W/go1" '30 days ago'
  run bash "$GC"
  [ "$status" -eq 0 ]
  assert_store_untouched "$s"
  local size
  size=$(awk -F'\t' -v p="$s" '$1 == p && $3 == "消す予定" { print $2 }' "$(latest_tsv)")
  [ "$size" -gt 0 ]
  [ "$size" -lt 1048576 ]
}

@test "20c) _keep の在る dir の置き場は残り、権限も変わらぬ" {
  mkgo go1
  : >"$W/go1/_keep"
  age "$W/go1/_keep" '30 days ago'
  touch -d '30 days ago' "$W/go1"
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  assert_store_untouched "$W/go1/gopath/pkg/mod"
  grep -q '_keep' "$(latest_tsv)"
}

@test "20d) 進行中の task の本文に名が出る dir の置き場は残り、権限も変わらぬ" {
  mkgo go_busy
  printf 'task:\n  status: assigned\n  description: |\n    .work/go_busy/ を使う\n' >"$R/queue/tasks/ashigaru1.yaml"
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  assert_store_untouched "$W/go_busy/gopath/pkg/mod"
}

@test "20e) worktree を含む dir の置き場は残り、権限も変わらぬ" {
  local primary="$BATS_TEST_TMPDIR/primary"
  git init -q -b main "$primary"
  git -C "$primary" -c commit.gpgsign=false commit -q --allow-empty -m init
  mkgo gowt
  git -C "$primary" worktree add -q "$W/gowt/wt" -b wtbranch
  age "$W/gowt" '30 days ago'
  printf 'projects:\n  - id: primary\n    path: "%s"\n' "$primary" >"$R/config/projects.yaml"
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$W/gowt/wt" ]
  assert_store_untouched "$W/gowt/gopath/pkg/mod"
}

@test "20f) 置き場の中の symlink の先(外の file と dir)は消えず、権限も変わらぬ" {
  local out="$BATS_TEST_TMPDIR/outside"
  mkdir -p "$out/dir/sub"
  echo precious >"$out/dir/sub/f"
  echo precious >"$out/file"
  chmod 444 "$out/file"
  chmod 555 "$out/dir/sub" "$out/dir"
  mkdir -p "$W/go1"
  mkstore "$W/go1/gopath/pkg/mod"
  ln -s "$out/dir" "$W/go1/gopath/pkg/mod/example.com/m@v1.0.0/pkg/dirlink"
  ln -s "$out/file" "$W/go1/gopath/pkg/mod/example.com/m@v1.0.0/pkg/filelink"
  age "$W/go1" '30 days ago'
  lock_store "$W/go1/gopath/pkg/mod"

  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/go1/gopath/pkg/mod" ]
  [ -f "$out/dir/sub/f" ]
  [ "$(mode_of "$out/dir")" = 555 ]
  [ "$(mode_of "$out/dir/sub")" = 555 ]
  [ "$(mode_of "$out/file")" = 444 ]
}

@test "20g) 置き場そのもの・その親の pkg が symlink の時は、先に触れぬ" {
  local out="$BATS_TEST_TMPDIR/outside"
  mkstore "$out/pkg/mod"
  lock_store "$out/pkg/mod"
  mkdir -p "$W/go1/gopath/pkg" "$W/go2/gopath"
  ln -s "$out/pkg/mod" "$W/go1/gopath/pkg/mod"
  ln -s "$out/pkg" "$W/go2/gopath/pkg"
  age "$W/go1" '30 days ago'
  age "$W/go2" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -L "$W/go1/gopath/pkg/mod" ]
  [ -L "$W/go2/gopath/pkg" ]
  assert_store_untouched "$out/pkg/mod"
}

@test "20h) 置き場でない読み取り専用の dir は今までどおり失敗と出て、権限も変わらぬ" {
  mkdir -p "$W/plain/holder/vendor/dep"
  echo x >"$W/plain/holder/vendor/dep/x"
  age "$W/plain" '30 days ago'
  chmod a-w "$W/plain/holder/vendor/dep" "$W/plain/holder/vendor" "$W/plain/holder"
  run bash "$GC" --apply
  [ "$status" -ne 0 ]
  [ -f "$W/plain/holder/vendor/dep/x" ]
  [ "$(mode_of "$W/plain/holder")" = 555 ]
  [ "$(mode_of "$W/plain/holder/vendor")" = 555 ]
  [ "$(mode_of "$W/plain/holder/vendor/dep")" = 555 ]
  grep -q "^$W/plain/holder/vendor"$'\t'"[0-9]*"$'\t'"失敗"$'\t' "$(latest_tsv)"
  grep -q '^# end mode=apply state=incomplete exit=1 fail=1' "$(latest_tsv)"
}

@test "20i) pkg/mod の名でも形の違う物(cache/download が無い・直下に他の物・中に .git)は巻き込まぬ" {
  local n s
  for n in nocache stray hasgit; do
    s="$W/$n/gopath/pkg/mod"
    mkdir -p "$W/$n"
    mkstore "$s"
    case "$n" in
      nocache) mv "$s/cache" "$s/cache.d" ;;
      stray) echo "measured by hand" >"$s/results.txt" ;;
      hasgit) git init -q "$s/example.com/work" ;;
    esac
    age "$W/$n" '30 days ago'
    lock_store "$s"
  done
  run bash "$GC" --apply
  [ "$status" -ne 0 ]                            # 中の vendor は今までどおり消せず失敗
  for n in nocache stray hasgit; do
    assert_store_untouched "$W/$n/gopath/pkg/mod"
    [ "$(grep -c "Go の部品置き場(pkg/mod を" "$(latest_tsv)")" -eq 0 ]
  done
  [ -f "$W/stray/gopath/pkg/mod/results.txt" ]
}

@test "20j) 画面の失敗は 1 件 1 行で、細かい出力は記録の file に在り、その路が行に出る" {
  local n
  for n in f1 f2; do
    mkdir -p "$W/$n/holder/vendor"
    for i in 1 2 3 4 5; do echo x >"$W/$n/holder/vendor/file$i"; done
    age "$W/$n" '30 days ago'
    chmod a-w "$W/$n/holder/vendor" "$W/$n/holder"
  done
  LC_ALL=C run --separate-stderr bash "$GC" --apply
  [ "$status" -eq 1 ]
  [ "${#stderr_lines[@]}" -eq 2 ]
  [[ "$output$stderr" != *"Permission denied"* ]]
  local detail
  detail=$(find "$R/logs/work_gc" -name '*.err.log')
  [ -f "$detail" ]
  [ "$(grep -c 'Permission denied' "$detail")" -ge 10 ]
  [[ "${stderr_lines[0]}" == *"消せなかった: $W/f1/holder/vendor(細かい出力: $detail)"* ]]
  [[ "${stderr_lines[1]}" == *"消せなかった: $W/f2/holder/vendor(細かい出力: $detail)"* ]]
  [ "$(grep -c $'\t失敗\t' "$(latest_tsv)")" -eq 2 ]
}

@test "20k) 許しを付けた後に消しが途中で止まれば失敗と出る。置き場の外(親の pkg)の権限は変えぬ" {
  mkgo go1
  chmod a-w "$W/go1/gopath/pkg"                  # 置き場の dir 自身を外せぬ
  run bash "$GC" --apply
  [ "$status" -ne 0 ]
  [ -d "$W/go1/gopath/pkg/mod" ]
  [ "$(mode_of "$W/go1/gopath/pkg")" = 555 ]
  grep -q "^$W/go1/gopath/pkg/mod"$'\t'"[0-9]*"$'\t'"失敗"$'\t' "$(latest_tsv)"
  [[ "$output" == *"消せなかった: $W/go1/gopath/pkg/mod(細かい出力: "* ]]
}

@test "20l) local-scan の古い run と、--cmd の tmp/ の中の置き場も消える" {
  mkdir -p "$W/local-scan/run.a"
  mkstore "$W/local-scan/run.a/gopath/pkg/mod"
  age "$W/local-scan" '30 days ago'
  lock_store "$W/local-scan/run.a/gopath/pkg/mod"
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/local-scan/run.a" ]

  mkclosed 5
  mkstore "$W/cmd5_ashigaru3/tmp/gopath/pkg/mod"
  lock_store "$W/cmd5_ashigaru3/tmp/gopath/pkg/mod"
  run bash "$GC" --apply --cmd 5
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd5_ashigaru3/tmp" ]
}

@test "20m) clone の中の、git が無視しておらぬ置き場は残り、無視しておる置き場は消える" {
  local n
  for n in tracked ignored; do
    mkclone "$n"
    echo "local note" >>"$W/$n/a.txt"           # clone 自身は清くない=丸ごとは消さぬ
    mkstore "$W/$n/gopath/pkg/mod"
    [ "$n" = ignored ] && echo '/gopath/' >>"$W/$n/.git/info/exclude"
    age "$W/$n" '30 days ago'
    lock_store "$W/$n/gopath/pkg/mod"
  done
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  assert_store_untouched "$W/tracked/gopath/pkg/mod"
  [ ! -e "$W/ignored/gopath/pkg/mod" ]
  [ -f "$W/ignored/a.txt" ]
}

# safe_delete と置き場の判じの関数だけを読み込み、直に呼ぶ(呼び元の絞りを通さず、関門と順番を押さえる)
load_delete_funcs() {
  WORK_REAL="$(realpath -- "$W")"
  DETAIL="$BATS_TEST_TMPDIR/detail"
  eval "$(sed -n '/^is_gomod_store()/,/^# 的の dir D/p' "$GC")"
}

@test "20n) safe_delete 自身: .work の外・symlink・親が symlink の路・.work 自身は、権限を変える前に断る" {
  local out="$BATS_TEST_TMPDIR/outer/pkg/mod" sub="example.com/m@v1.0.0/src" p
  mkdir -p "$W/in" "$out/cache/download" "$out/$sub"
  echo x >"$out/$sub/f"
  chmod 555 "$out/$sub"
  ln -s "$out" "$W/link"
  ln -s "$BATS_TEST_TMPDIR/outer" "$W/in/up"
  load_delete_funcs
  is_gomod_store "$out"                          # 偽の置き場は置き場の形ゆえ、許しが先に走れば届く
  for p in "$out" "$W/link" "$W/in/up/pkg/mod" "$W"; do
    run safe_delete "$p"
    [ "$status" -eq 1 ]
    [ "$(mode_of "$out/$sub")" = 555 ]
    [ -f "$out/$sub/f" ]
  done
  [ -d "$W" ]
}

@test "20o) 置き場の形を確かめる find が失敗した時は、置き場と見なさず、権限も変えぬ" {
  # (a) .git を探す find だけが失敗する(本物で奥に読めぬ dir が在ると、閉じた置き場は置き場の判じの前に丸ごと残るゆえ偽の find で作る)
  local s="$W/cmd5_ashigaru3/gopath/pkg/mod" a="$BATS_TEST_TMPDIR/shim_a"
  mkclosed 5
  mkclosed 6
  mkstore "$s"
  lock_store "$s"
  mkdir -p "$a"
  printf '#!/bin/bash\ncase " $* " in *" -xdev -name .git -print -quit "*) : >%q; exit 1 ;; esac\nexec %q "$@"\n' "$a/fired" "$(command -v find)" >"$a/find"
  chmod +x "$a/find"
  PATH="$a:$PATH" run bash "$GC" --apply --cmd 5
  [ "$status" -eq 1 ]
  [ -f "$a/fired" ]                              # 偽の find が狙いの呼びに当たった
  assert_store_untouched "$s"

  # (b) 直下を調べる find だけが失敗する(偽の find で作る。本物では (a) の find も一緒に落ちる)
  local t="$W/cmd6_ashigaru3/gopath/pkg/mod" shim="$BATS_TEST_TMPDIR/shim"
  mkstore "$t"
  lock_store "$t"
  mkdir -p "$shim"
  printf '#!/bin/bash\nfor a in "$@"; do [ "$a" = "?*.?*" ] && { : >%q; exit 1; }; done\nexec %q "$@"\n' "$shim/fired" "$(command -v find)" >"$shim/find"
  chmod +x "$shim/find"
  PATH="$shim:$PATH" run bash "$GC" --apply --cmd 6
  [ "$status" -eq 1 ]
  [ -f "$shim/fired" ]                           # 偽の find が狙いの呼びに当たった
  assert_store_untouched "$t"
}

@test "20p) 置き場の device が違うと出る時(別の file system)は、置き場に数えず、許しも付けぬ" {
  # mount はできぬゆえ、stat の答えだけを偽る(find の -xdev はこの試験では押さえられぬ)
  local s="$W/d/gopath/pkg/mod"
  mkstore "$s"
  lock_store "$s"
  load_delete_funcs
  [ "$(find_gomod_stores "$W/d" | tr '\0' '\n')" = "$s" ]        # 偽る前は置き場に数える
  stat() { if [ "$2" = '%d' ] && [ "${4##*/}" = mod ]; then echo 999999999; else command stat "$@"; fi; }
  [ -z "$(find_gomod_stores "$W/d" | tr '\0' '\n')" ]
  # 的が置き場そのものの時: 中の dir の device が置き場の答えと違えば、書きの許しは付けぬ
  run safe_delete "$s"
  unset -f stat
  [ "$status" -eq 2 ]
  assert_store_untouched "$s"
}

@test "20q) safe_delete 自身: 空の路と .work の中を指す symlink は断り、解けぬ路は失敗と返し、前の呼びの字を持ち越さぬ" {
  mkdir -p "$W/keep"
  echo y >"$W/keep/f"
  ln -s "$W/keep" "$W/inlink"
  load_delete_funcs
  run safe_delete ""
  [ "$status" -eq 1 ]
  run safe_delete "$W/inlink"
  [ "$status" -eq 1 ]
  [ -L "$W/inlink" ]
  [ -f "$W/keep/f" ]
  run safe_delete "$W/no/such/path"
  [ "$status" -eq 2 ]
  DETAIL_NOTE="前の呼びの字"
  safe_delete "" || true
  [ -z "$DETAIL_NOTE" ]
}

@test "20r) safe_delete 自身: 消しが成功と言っても物が残れば失敗、物が消えても失敗の終了の値なら失敗" {
  mkdir -p "$W/a" "$W/b"
  load_delete_funcs
  rm() { return 0; }                             # 成功と言うが消さぬ
  run safe_delete "$W/a"
  [ "$status" -eq 2 ]
  rm() { mv -- "${@: -1}" "$BATS_TEST_TMPDIR/moved"; return 1; }   # 路は空くが失敗と言う
  run safe_delete "$W/b"
  unset -f rm
  [ "$status" -eq 2 ]
  [ ! -e "$W/b" ]
}

@test "20s) 置き場の形の判じ自身: 名・symlink・cache/download の symlink・点の無い直下の dir は置き場でない" {
  load_delete_funcs
  local n
  for n in ok/pkg/mod name/pkg/modx par/pkgx/mod dl/pkg/mod plain/pkg/mod; do mkstore "$W/$n"; done
  mv "$W/dl/pkg/mod/cache/download" "$W/dl/elsewhere"
  ln -s "$W/dl/elsewhere" "$W/dl/pkg/mod/cache/download"
  mkdir "$W/plain/pkg/mod/results"
  mkdir -p "$W/link/pkg"
  ln -s "$W/ok/pkg/mod" "$W/link/pkg/mod"
  run is_gomod_store "$W/ok/pkg/mod"             # 通る例
  [ "$status" -eq 0 ]
  for n in name/pkg/modx par/pkgx/mod link/pkg/mod dl/pkg/mod plain/pkg/mod; do
    run is_gomod_store "$W/$n"
    [ "$status" -eq 1 ]
  done
}

@test "20t) 許しは dir にだけ・持ち主の書きだけ: 外と hardlink の読み取り専用 file と、残った置き場の mode で見る" {
  mkgo go1
  local s="$W/go1/gopath/pkg/mod" shared="$BATS_TEST_TMPDIR/shared"
  echo x >"$shared"
  chmod 444 "$shared"
  touch -d '30 days ago' "$shared"
  chmod u+w "$s/example.com/m@v1.0.0/pkg"
  ln "$shared" "$s/example.com/m@v1.0.0/pkg/shared"
  chmod a-w "$s/example.com/m@v1.0.0/pkg"
  chmod a-w "$s" "$W/go1/gopath/pkg"             # 置き場の dir 自身は外せず残る
  run bash "$GC" --apply
  [ "$status" -ne 0 ]
  [ "$(mode_of "$s")" = 755 ]
  [ "$(mode_of "$shared")" = 444 ]
}

@test "20u) 置き場と一緒に消える物は「残した(内)」に記さぬ" {
  mkdir -p "$W/go1"
  local s="$W/go1/gopath/pkg/mod"
  mkstore "$s"
  : >"$s/example.com/m@v1.0.0/pkg/vulnerability.db"   # DB 以外も在る dir=単独なら「残した(内)」
  age "$W/go1" '30 days ago'
  lock_store "$s"
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$s" ]
  [ "$(grep -c '残した(内)' "$(latest_tsv)")" -eq 0 ]
}

@test "20v) 改行の入った名の失敗も、画面は 1 行" {
  local d="$W/$(printf 'two\nlines')"
  mkdir -p "$d/holder/vendor"
  echo x >"$d/holder/vendor/x"
  age "$d" '30 days ago'
  chmod a-w "$d/holder/vendor" "$d/holder"
  run --separate-stderr bash "$GC" --apply
  [ "$status" -eq 1 ]
  [ "${#stderr_lines[@]}" -eq 1 ]
}

@test "20w) 空になった dir を消せぬ時は、画面に 1 行が出る" {
  mkdir -p "$W/e/node_modules"
  echo x >"$W/e/node_modules/x"
  age "$W/e" '30 days ago'
  chmod 555 "$W"
  run --separate-stderr bash "$GC" --apply
  chmod 755 "$W"
  [ "$status" -eq 0 ]
  [ -d "$W/e" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [[ "${stderr_lines[0]}" == *"空になった dir を消せなかった(残す): $W/e"* ]]
}

@test "20x) 読めぬ所が在って新しい file が無いと言い切れぬ dir は、何も消さず残す" {
  mkdir -p "$W/u/node_modules" "$W/u/hidden"
  echo x >"$W/u/node_modules/x"
  age "$W/u" '30 days ago'
  chmod 000 "$W/u/hidden"
  run bash "$GC" --apply
  chmod 755 "$W/u/hidden"
  [ "$status" -eq 0 ]
  [ -f "$W/u/node_modules/x" ]
  grep -q '走査できず(.*読めぬ: .*u/hidden' "$(latest_tsv)"
}

@test "20y) .work が HOME そのものなら、何も消さず失敗で止まる" {
  mkold old1
  HOME="$(realpath -- "$W")" run bash "$GC" --apply
  [ "$status" -eq 1 ]
  [ -f "$W/old1/node_modules/pkg/index.js" ]
}

@test "20z) 固めの置き場が .work の中なら固めず、元を残して失敗と出る" {
  mkold old1
  WORK_GC_ARCHIVE_DIR="$W/old1/arch" run bash "$GC" --apply
  [ "$status" -eq 1 ]
  [ -f "$W/old1/evidence.txt" ]
}

# --- 固めの確かめを 1 つずつ(どれか 1 つでも通らねば元を残す) -------------------

@test "4b) .git が file の clone(git の dir が別の所)は、清くても残す" {
  local origin="$BATS_TEST_TMPDIR/origin_sep.git"
  git init -q --bare "$origin"
  git clone -q --separate-git-dir "$BATS_TEST_TMPDIR/sep.git" "$origin" "$W/sep" 2>/dev/null
  git -C "$W/sep" checkout -q -b main
  echo hello >"$W/sep/a.txt"
  git -C "$W/sep" add a.txt
  git -C "$W/sep" -c commit.gpgsign=false commit -q -m init
  git -C "$W/sep" push -q -u origin main 2>/dev/null
  age "$W/sep" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/sep/a.txt" ]
}

@test "10d) clone の中の名の dir は、git が無視しておらねば残す" {
  mkclone cl
  echo "local note" >>"$W/cl/a.txt"              # clone は清くない=丸ごとは消さぬ
  mkdir -p "$W/cl/vendor/own"
  echo "my work" >"$W/cl/vendor/own/f"
  age "$W/cl" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/cl/vendor/own/f" ]
}

# 古い dir を固める走りを回し、元が残って失敗と出る事を見る: $1=偽の道具の置き場(空なら本物)
assert_archive_refused() {
  WORK_GC_ARCHIVE_DIR="$BATS_TEST_TMPDIR/arch" PATH="${1:+$1:}$PATH" run bash "$GC" --apply
  [ "$status" -eq 1 ]
  [ -f "$W/evid/evidence.txt" ]
  grep -q '固めが通らな' "$(latest_tsv)"
}

mkevid() {
  mkdir -p "$W/evid"
  echo "keep me" >"$W/evid/evidence.txt"
}

@test "5c) 固める時に読めぬ file が在れば(tar が失敗)、元を残す" {
  mkevid
  echo secret >"$W/evid/unreadable"
  age "$W/evid" '30 days ago'
  chmod 000 "$W/evid/unreadable"
  assert_archive_refused ""
  [ -e "$W/evid/unreadable" ]
}

@test "5d) 固めた物が zstd -t だけ通らぬ時は、元を残す" {
  mkevid
  age "$W/evid" '30 days ago'
  local stubs="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$stubs"
  printf '#!/bin/bash\nfor a in "$@"; do [ "$a" = "-t" ] && exit 1; done\nexec %q "$@"\n' "$(command -v zstd)" >"$stubs/zstd"
  chmod +x "$stubs/zstd"
  assert_archive_refused "$stubs"
}

@test "5e) 固めた物が zstd として正しくても tar でなければ(tar -tf が失敗)、元を残す" {
  mkevid
  age "$W/evid" '30 days ago'
  local stubs="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$stubs"
  # 作る時(-o が在る)だけ、中身を tar でない字に差し替えて本物の zstd で固める。
  # 1 ブロック(512 字)に満たぬ字は GNU tar -tf が空の書庫として通すゆえ、2000 字にする
  printf '#!/bin/bash\nfor a in "$@"; do [ "$a" = "-o" ] && { cat >/dev/null; head -c 2000 /dev/zero | tr "\\0" x | %q "$@"; exit; }; done\nexec %q "$@"\n' \
    "$(command -v zstd)" "$(command -v zstd)" >"$stubs/zstd"
  chmod +x "$stubs/zstd"
  assert_archive_refused "$stubs"
}

@test "5f) 同じ名の前の固めは、触れず(名も変えず)に別の名で固める" {
  mkevid
  age "$W/evid" '30 days ago'
  local arch="$BATS_TEST_TMPDIR/arch"
  mkdir -p "$arch"
  echo "earlier archive" >"$arch/evid.tar.zst"
  WORK_GC_ARCHIVE_DIR="$arch" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/evid" ]
  [ "$(cat "$arch/evid.tar.zst")" = "earlier archive" ]
  [ ! -e "$arch/evid.tar.zst.broken" ]
}

# --- 別の repo への印(index の 160000 の行)の dir ---------------------------------

# push 済みで清く、印の行 deep/lib を持つ clone を $W/$1 に作る(印の dir は空で在る)
mklink() {
  mkclone "$1"
  git -C "$W/$1" update-index --add --cacheinfo "160000,$(git -C "$W/$1" rev-parse HEAD),deep/lib"
  git -C "$W/$1" -c commit.gpgsign=false commit -q -m link
  git -C "$W/$1" push -q origin main 2>/dev/null
  mkdir -p "$W/$1/deep/lib"
}

# 行 $1 の写しが $2 を含む訳で残った
kept_link() { awk -F'\t' -v p="$(realpath -- "$W")/$1" '$1 == p && $3 ~ /^残した/ { print $4 }' "$(latest_tsv)" | grep -qF -- "git の clone を残す: $2"; }

@test "21a) 印の dir に file・隠し file・symlink・空の dir が在る clone は残り、理由が出る。status は空のまま" {
  mklink file;   echo work >"$W/file/deep/lib/work.txt"
  mklink hidden; echo work >"$W/hidden/deep/lib/.hidden"
  mklink link;   ln -s /nonexistent "$W/link/deep/lib/door"
  mklink subdir; mkdir "$W/subdir/deep/lib/empty"
  local d
  for d in file hidden link subdir; do
    [ -z "$(git -C "$W/$d" status --porcelain --untracked-files=normal --ignore-submodules=none)" ]
    age "$W/$d" '30 days ago'
  done
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/file/deep/lib/work.txt" ] && [ -f "$W/hidden/deep/lib/.hidden" ]
  [ -L "$W/link/deep/lib/door" ] && [ -d "$W/subdir/deep/lib/empty" ]
  for d in file hidden link subdir; do
    [ -f "$W/$d/a.txt" ]
    kept_link "$d" '印だけの dir に中身が在る'
  done
}

@test "21b) 印の dir が空の clone は今までどおり消える。印の dir が無い clone は変更として残る" {
  mklink empty
  mklink gone
  rmdir "$W/gone/deep/lib"
  age "$W/empty" '30 days ago'
  age "$W/gone" '30 days ago'
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/empty" ]
  [ -f "$W/gone/a.txt" ]
  kept_link gone '変更'
}

@test "21c) 印の行の一覧が取れぬ(git ls-files -s が失敗。途中まで出して失敗した時も)clone は残る" {
  mklink whole
  mklink part
  echo work >"$W/part/deep/lib/work.txt"
  age "$W/whole" '30 days ago'
  age "$W/part" '30 days ago'
  local stubs="$BATS_TEST_TMPDIR/stubs" real
  real="$(command -v git)"
  mkdir -p "$stubs"
  # ls-files -s だけを失敗させる。写し part では NUL の無い書きかけの字を出してから失敗する
  cat >"$stubs/git" <<EOF
#!/bin/bash
case " \$* " in
  *" ls-files -s "*)
    case "\$2" in */part) printf '100644 half' ;; esac
    exit 128 ;;
esac
exec "$real" "\$@"
EOF
  chmod +x "$stubs/git"
  PATH="$stubs:$PATH" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -f "$W/whole/a.txt" ] && [ -f "$W/part/deep/lib/work.txt" ]
  kept_link whole '印の行の一覧が取れぬ'
  kept_link part '印の行の一覧が取れぬ'
}

# 写しの見分けの関数だけを読み込み、直に呼ぶ(読めぬ dir は走りの手前で置き場ごと残り、dir でない路は status が先に当たるため)
load_copy_funcs() {
  WORK_REAL="$(realpath -- "$W")"
  eval "$(sed -n '/^under()/,/^judge_copies()/p' "$GC" | sed '$d')"
}

@test "21d) 読めぬ印の dir・読めぬ途中の dir が在る clone は、消してよいと言わぬ" {
  [ "$(id -u)" -ne 0 ]
  mklink leaf;   echo work >"$W/leaf/deep/lib/work.txt"
  mklink mid;    echo work >"$W/mid/deep/lib/work.txt"
  mklink noread; echo work >"$W/noread/deep/lib/work.txt"
  load_copy_funcs
  chmod 000 "$W/leaf/deep/lib"
  chmod 000 "$W/mid/deep"
  chmod 111 "$W/noread/deep/lib"   # 中は辿れるが一覧が取れぬ
  REASON=""; gitlink_reason "$W/leaf/.git" "$W/leaf"
  [ "$REASON" = "印だけの dir が読めぬ" ]
  REASON=""; gitlink_reason "$W/mid/.git" "$W/mid"
  [ "$REASON" = "印だけの dir が読めぬ" ]
  REASON=""; gitlink_reason "$W/noread/.git" "$W/noread"
  [ "$REASON" = "印だけの dir が読めぬ" ]
}

@test "21e) 印の路が file か symlink(途中の dir が symlink の時も)の clone は、消してよいと言わぬ" {
  mklink asfile; rmdir "$W/asfile/deep/lib"; echo work >"$W/asfile/deep/lib"
  mklink aslink; rmdir "$W/aslink/deep/lib"; ln -s "$BATS_TEST_TMPDIR" "$W/aslink/deep/lib"
  mklink midlink; mkdir -p "$BATS_TEST_TMPDIR/else/lib"; rmdir "$W/midlink/deep/lib" "$W/midlink/deep"
  ln -s "$BATS_TEST_TMPDIR/else" "$W/midlink/deep"
  load_copy_funcs
  local d
  for d in asfile aslink midlink; do
    REASON=""; gitlink_reason "$W/$d/.git" "$W/$d"
    [ "$REASON" = "印だけの路が dir でない(symlink か file)" ]
  done
}

# --- 消す直前の見直し: 借り手の走査の間に変わった物は残す (cmd_541) ------------------

# 借り手の走査(info/alternates を引数に持つ唯一の timeout の呼び)の時に、$1 の 1 行を打つ
scan_hook() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/bash\ncase "$*" in *info/alternates*) %s ;; esac\nexec %s "$@"\n' "$1" "$(command -v timeout)" \
    >"$BATS_TEST_TMPDIR/bin/timeout"
  chmod +x "$BATS_TEST_TMPDIR/bin/timeout"
}

kept_changed() { grep -q '見ている間に変わったか読めぬ' "$(latest_tsv)"; }

@test "23a) --cmd: 走査の間に commit だけされた写しは残る" {
  mkdir -p "$W/cmd5_ashigaru1"
  mkclone cmd5_ashigaru1/repo
  mkclosed 5
  scan_hook "git -C '$W/cmd5_ashigaru1/repo' commit -q --allow-empty -m local"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  [ "$(git -C "$W/cmd5_ashigaru1/repo" log -1 --format=%s)" = local ]
  kept_changed
}

@test "23b) --apply: 走査の間に commit だけされた写しは残る" {
  mkdir -p "$W/old1"
  mkclone old1/repo
  age "$W/old1" '30 days ago'
  scan_hook "git -C '$W/old1/repo' commit -q --allow-empty -m local"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply
  [ "$(git -C "$W/old1/repo" log -1 --format=%s)" = local ]
  kept_changed
}

@test "23c) --cmd: 走査の間に追っている file を書き換えた写しは残る" {
  mkdir -p "$W/cmd5_ashigaru1"
  mkclone cmd5_ashigaru1/repo
  mkclosed 5
  scan_hook "echo unsaved >>'$W/cmd5_ashigaru1/repo/a.txt'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  grep -qx unsaved "$W/cmd5_ashigaru1/repo/a.txt"
  kept_changed
}

@test "23d) 走査の間に何も変わらねば、object を hardlink で分け合う 2 つの置き場は両方消える" {
  mkclone seed
  local p
  for p in old_a old_b; do
    mkdir -p "$W/$p"
    git clone -q "$W/seed" "$W/$p/repo"
    git -C "$W/$p/repo" remote set-url origin https://github.com/x/y.git
    age "$W/$p" '30 days ago'
  done
  [ -n "$(find "$W/old_b/repo/.git/objects" -type f -links +1 -print -quit)" ]
  run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/old_a/repo" ]
  [ ! -e "$W/old_b/repo" ]
}

@test "23e) local-scan の古い run: 走査の間に変わった物が在れば残る" {
  mkdir -p "$W/local-scan/run.a"
  mkclone local-scan/run.a/repo
  age "$W/local-scan" '30 days ago'
  scan_hook "echo late >'$W/local-scan/run.a/late.txt'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply
  [ -f "$W/local-scan/run.a/late.txt" ]
  kept_changed
}

@test "23f) 走査の間に、link が 2 本の file を書き換えた写しは残る (更新の刻で見る)" {
  mkdir -p "$W/cmd5_ashigaru1"
  mkclone cmd5_ashigaru1/repo
  ln "$W/cmd5_ashigaru1/repo/a.txt" "$BATS_TEST_TMPDIR/other_link"
  mkclosed 5
  scan_hook "echo unsaved >>'$W/cmd5_ashigaru1/repo/a.txt'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  grep -qx unsaved "$W/cmd5_ashigaru1/repo/a.txt"
  kept_changed
}

# --- 消す間の変わりと hardlink の双子 (cmd_541) -------------------------------

@test "23g) 1 つ目の写しを消している間に 2 つ目へ入った commit は残る" {
  mkdir -p "$W/cmd5_ashigaru1"
  mkclone cmd5_ashigaru1/a_repo
  mkclone cmd5_ashigaru1/b_repo
  mkclosed 5
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat >"$BATS_TEST_TMPDIR/bin/rm" <<EOF
#!/bin/bash
other=
case "\$*" in *a_repo*) other=b_repo ;; *b_repo*) other=a_repo ;; esac
echo "\$*" >>"$BATS_TEST_TMPDIR/rm.log"
if [ -n "\$other" ] && [ ! -e "$BATS_TEST_TMPDIR/once" ]; then
  : >"$BATS_TEST_TMPDIR/once"
  git -C "$W/cmd5_ashigaru1/\$other" commit -q --allow-empty -m local
  echo "\$other" >"$BATS_TEST_TMPDIR/other"
fi
exec $(command -v rm) "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/rm"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  cat "$BATS_TEST_TMPDIR/rm.log"; grep cmd5_ "$(latest_tsv)"
  other=$(cat "$BATS_TEST_TMPDIR/other")
  [ "$(git -C "$W/cmd5_ashigaru1/$other" log -1 --format=%s)" = local ]
}
@test "23h) 走査の間に写しの中の dir が読めなくなったら残る" {
  mkdir -p "$W/cmd5_ashigaru1"
  mkclone cmd5_ashigaru1/repo
  mkclosed 5
  scan_hook "chmod 000 '$W/cmd5_ashigaru1/repo/.git/refs'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  chmod 755 "$W/cmd5_ashigaru1/repo/.git/refs"
  [ -d "$W/cmd5_ashigaru1/repo/.git/objects" ]
}

twins() { # objects を 2 つの間だけで分け合う clone を作る: $1 $2
  mkclone seed
  mkdir -p "$W/${1%/*}" "$W/${2%/*}"
  git clone -q "$W/seed" "$W/$1"; git clone -q "$W/seed" "$W/$2"
  git -C "$W/$1" remote set-url origin https://github.com/x/y.git
  git -C "$W/$2" remote set-url origin https://github.com/x/y.git
  mv "$W/seed" "$BATS_TEST_TMPDIR/seed"
  find "$BATS_TEST_TMPDIR/seed" -type f -delete
  [ -n "$(find "$W/$1/.git/objects" -type f -links 2 -print -quit)" ]
}
@test "23i) 1 つの置き場の双子の写しは、変わりが無ければ両方消える" {
  twins cmd5_ashigaru1/a cmd5_ashigaru1/b; mkclosed 5
  run bash "$GC" --apply --cmd 5
  grep cmd5_ "$(latest_tsv)"
  [ ! -e "$W/cmd5_ashigaru1/a" ] && [ ! -e "$W/cmd5_ashigaru1/b" ]
}
@test "23j) 2 つの置き場の双子の写しは、変わりが無ければ両方消える" {
  twins old_a/repo old_b/repo; age "$W/old_a" '30 days ago'; age "$W/old_b" '30 days ago'; sleep 1
  run bash "$GC" --apply
  grep old_ "$(latest_tsv)"
  [ ! -e "$W/old_a/repo" ] && [ ! -e "$W/old_b/repo" ]
}

# 更新の刻を古いまま保って、走査の間に $1 へ上書きする
overwrite_keeping_mtime() {
  echo unsaved >"$BATS_TEST_TMPDIR/newer"
  touch -d '10 days ago' "$BATS_TEST_TMPDIR/newer"
  scan_hook "cp -p '$BATS_TEST_TMPDIR/newer' '$1'"
}

@test "23k) 写しの中の objects という名の dir(.git の外)の file を、刻を保って上書きした写しは残る" {
  mkdir -p "$W/cmd5_ashigaru1"
  mkclone cmd5_ashigaru1/repo
  mkdir -p "$W/cmd5_ashigaru1/repo/src/objects"
  echo v1 >"$W/cmd5_ashigaru1/repo/src/objects/m.txt"
  git -C "$W/cmd5_ashigaru1/repo" add src/objects/m.txt
  git -C "$W/cmd5_ashigaru1/repo" -c commit.gpgsign=false commit -q -m objects
  git -C "$W/cmd5_ashigaru1/repo" push -q origin main
  mkclosed 5
  overwrite_keeping_mtime "$W/cmd5_ashigaru1/repo/src/objects/m.txt"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  grep -qx unsaved "$W/cmd5_ashigaru1/repo/src/objects/m.txt"
  kept_changed
}

@test "23l) tmp/objects の file を刻を保って上書きしたら残る" {
  mkdir -p "$W/cmd5_ashigaru1/tmp/objects"
  echo old >"$W/cmd5_ashigaru1/tmp/objects/result.txt"
  mkclone cmd5_ashigaru1/repo
  mkclosed 5
  overwrite_keeping_mtime "$W/cmd5_ashigaru1/tmp/objects/result.txt"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  grep -qx unsaved "$W/cmd5_ashigaru1/tmp/objects/result.txt"
  kept_changed
}

# --- 本陣と共有する pack の刻 (cmd_541) --------------------------------------
# 外に残る repo と objects を hardlink で分け合う clone。中の pack と loose object は link が 2 本
shared_clone() { # $1=.work の中の路
  SHARED="$BATS_TEST_TMPDIR/shared"
  mkclone shared_seed
  git -C "$W/shared_seed" gc -q
  echo loose | git -C "$W/shared_seed" hash-object -w --stdin >/dev/null
  mv "$W/shared_seed" "$SHARED"
  mkdir -p "$W/${1%/*}"
  git clone -q "$SHARED" "$W/$1"
  git -C "$W/$1" remote set-url origin https://github.com/x/y.git
  PACK=$(find "$W/$1/.git/objects/pack" -name '*.pack' -print -quit)
  [ -n "$PACK" ] && [ "$(stat -c %h "$PACK")" -ge 2 ]
}
gone_unchanged() { [ ! -e "$W/$1" ] && ! kept_changed; }

@test "30a) --cmd: 走査の間に共有の pack の更新の刻だけが新しくなった写しは消える" {
  shared_clone cmd5_ashigaru1/repo; mkclosed 5
  scan_hook "find '$SHARED/.git/objects' -type f -exec touch {} +"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  [ "$status" -eq 0 ]
  gone_unchanged cmd5_ashigaru1/repo
}

@test "30b) --apply: 共有の pack の更新の刻だけが今より先でも、写しは消える" {
  shared_clone old1/repo; age "$W/old1" '30 days ago'
  scan_hook "find '$SHARED/.git/objects' -type f -exec touch -d '+1 hour' {} +"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  gone_unchanged old1/repo
}

@test "30c) --cmd: 走査の間に loose object が足された写しは残る" {
  shared_clone cmd5_ashigaru1/repo; mkclosed 5
  scan_hook "echo late | git -C '$W/cmd5_ashigaru1/repo' hash-object -w --stdin >/dev/null"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  [ -d "$W/cmd5_ashigaru1/repo/.git" ]
  kept_changed
}

@test "30d) --cmd: 走査の間に hardlink で pack の dir へ足された file が在れば残る (dir の刻で見る)" {
  shared_clone cmd5_ashigaru1/repo; mkclosed 5
  echo x >"$BATS_TEST_TMPDIR/outer_pack"
  touch -d '10 days ago' "$BATS_TEST_TMPDIR/outer_pack"
  scan_hook "ln '$BATS_TEST_TMPDIR/outer_pack' '$W/cmd5_ashigaru1/repo/.git/objects/pack/added.keep'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  [ -f "$W/cmd5_ashigaru1/repo/.git/objects/pack/added.keep" ]
  kept_changed
}

@test "30e) --cmd: 走査の間に ref だけが動いた写しは残る" {
  shared_clone cmd5_ashigaru1/repo; mkclosed 5
  scan_hook "git -C '$W/cmd5_ashigaru1/repo' update-ref refs/heads/moved HEAD"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  git -C "$W/cmd5_ashigaru1/repo" rev-parse -q --verify refs/heads/moved
  kept_changed
}

@test "30f) --cmd: 走査の間に作業木の file が変わった写しは、共有の pack が在っても残る" {
  shared_clone cmd5_ashigaru1/repo; mkclosed 5
  scan_hook "echo unsaved >>'$W/cmd5_ashigaru1/repo/a.txt'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  grep -qx unsaved "$W/cmd5_ashigaru1/repo/a.txt"
  kept_changed
}

@test "30g) --cmd: .git/objects の中でも link が 1 本の file の更新の刻が動いたら残る" {
  shared_clone cmd5_ashigaru1/repo; mkclosed 5
  local own="$W/cmd5_ashigaru1/repo/.git/objects/info/own"
  echo v1 >"$own"
  [ "$(stat -c %h "$own")" -eq 1 ]
  scan_hook "touch '$own'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  [ -f "$own" ]
  kept_changed
}

@test "30h) --cmd: .git の外の objects という名の dir の、link が 2 本の file を書き換えた写しは残る" {
  mkdir -p "$W/cmd5_ashigaru1/tmp/objects"
  echo old >"$W/cmd5_ashigaru1/tmp/objects/result.txt"
  ln "$W/cmd5_ashigaru1/tmp/objects/result.txt" "$BATS_TEST_TMPDIR/other_link"
  mkclone cmd5_ashigaru1/repo
  mkclosed 5
  scan_hook "echo unsaved >>'$W/cmd5_ashigaru1/tmp/objects/result.txt'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  grep -qx unsaved "$W/cmd5_ashigaru1/tmp/objects/result.txt"
  kept_changed
}

kept_mark() { grep -q '_keep の印が在る' "$(latest_tsv)"; }
kept_task() { grep -q '進行中(assigned / in_progress)の task の本文に名が出る' "$(latest_tsv)"; }
# 走査の間に assigned の task を置く: $1=本文に挙げる置き場の名
task_hook() {
  scan_hook "printf 'task:\n  status: assigned\n  description: .work/$1\n' >'$R/queue/tasks/late.yaml'"
}

@test "23m) --cmd: 走査の間に置かれた _keep の置き場は何も消えぬ" {
  mkdir -p "$W/cmd5_ashigaru1/tmp"
  mkclone cmd5_ashigaru1/repo
  mkclosed 5
  scan_hook ": >'$W/cmd5_ashigaru1/_keep'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  [ "$status" -eq 0 ]
  [ -d "$W/cmd5_ashigaru1/repo" ]
  [ -d "$W/cmd5_ashigaru1/tmp" ]
  kept_mark
}

@test "23n) --apply: 走査の間に置かれた _keep の置き場は何も消えぬ" {
  mkdir -p "$W/old1"
  mkclone old1/repo
  age "$W/old1" '30 days ago'
  scan_hook ": >'$W/old1/_keep'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply
  [ "$status" -eq 0 ]
  [ -d "$W/old1/repo" ]
  kept_mark
}

@test "23o) local-scan の古い run: 走査の間に置かれた _keep の run は残る" {
  mkdir -p "$W/local-scan/run.a"
  mkclone local-scan/run.a/repo
  age "$W/local-scan" '30 days ago'
  scan_hook ": >'$W/local-scan/run.a/_keep'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply
  [ -d "$W/local-scan/run.a/repo" ]
  kept_mark
}

@test "23p) --cmd: 走査の間に assigned になった task が名を挙げる置き場は残る" {
  mkdir -p "$W/cmd5_ashigaru1"
  mkclone cmd5_ashigaru1/repo
  mkclosed 5
  task_hook cmd5_ashigaru1
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5
  [ -d "$W/cmd5_ashigaru1/repo" ]
  kept_task
}

@test "23q) local-scan の古い run: 走査の間に assigned になった task が名を挙げる run は残る" {
  mkdir -p "$W/local-scan/run.a"
  mkclone local-scan/run.a/repo
  age "$W/local-scan" '30 days ago'
  task_hook local-scan/run.a
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply
  [ -d "$W/local-scan/run.a/repo" ]
  kept_task
}

@test "23r) bare の写しの双子は、1 回目に残る物が在っても次の走りで消える" {
  mkclone seed
  local p
  for p in old_a old_b; do
    mkdir -p "$W/$p/node_modules"
    git clone -q --bare "$W/seed" "$W/$p/node_modules/x.git"
    git -C "$W/$p/node_modules/x.git" remote set-url origin https://github.com/x/y.git
    git -C "$W/$p/node_modules/x.git" update-ref refs/remotes/origin/main main
  done
  mv "$W/seed" "$BATS_TEST_TMPDIR/seed"
  find "$BATS_TEST_TMPDIR/seed" -type f -delete
  [ -n "$(find "$W/old_a/node_modules/x.git/objects" -type f -links 2 -print -quit)" ]
  age "$W/old_a" '30 days ago'
  age "$W/old_b" '30 days ago'
  run bash "$GC" --apply
  [ ! -e "$W/old_a/node_modules" ]
  [ -e "$W/old_b/node_modules" ]
  sleep 1
  run bash "$GC" --apply
  [ ! -e "$W/old_b/node_modules" ]
}

# --- 先の日付の file (cmd_541): 更新の刻が今より先の物は、状態の刻で見る ---------------

# 閉じた cmd の置き場に、写し 1 つ(借り手の走査を起こす)と、先の日付の file 1 つ。
# file は置き場の外にも link を 1 本持つ(dir や link 1 本の file の見には掛からぬ形)
mkfuture() {
  P="$W/cmd5_ashigaru1"
  mkdir -p "$P/tmp/x"
  mkclone cmd5_ashigaru1/repo
  echo f >"$P/tmp/x/future"
  ln "$P/tmp/x/future" "$BATS_TEST_TMPDIR/outer_link"
  touch -d '2033-05-18 12:00' "$P/tmp/x/future"
}
gc_cmd5() { PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GC" --apply --cmd 5; }

@test "24a) --cmd: 先の日付のまま変わらぬ file は消える" {
  mkfuture; mkclosed 5
  gc_cmd5
  [ "$status" -eq 0 ]
  [ ! -e "$P/tmp/x/future" ]
  [ ! -e "$P/repo" ]
}

@test "24b) --cmd: 走査の間に書き換えた先の日付の file は残る" {
  mkfuture; mkclosed 5
  scan_hook "echo more >>'$P/tmp/x/future'"
  gc_cmd5
  grep -qx more "$P/tmp/x/future"
  [ -d "$P/repo" ]
  kept_changed
}

@test "24c) --cmd: 走査の間に先の日付へ付け直した file は残る" {
  mkfuture; mkclosed 5
  scan_hook "touch -d '2033-06-01 12:00' '$P/tmp/x/future'"
  gc_cmd5
  [ -f "$P/tmp/x/future" ]
  kept_changed
}

@test "24d) --cmd: 走査の間に名を替えて入れた先の日付の file は残る" {
  mkfuture
  echo in >"$BATS_TEST_TMPDIR/incoming"; touch -d '2033-05-18 12:00' "$BATS_TEST_TMPDIR/incoming"
  mkclosed 5
  scan_hook "mv '$BATS_TEST_TMPDIR/incoming' '$P/tmp/x/incoming'"
  gc_cmd5
  [ -f "$P/tmp/x/incoming" ]
  kept_changed
}

@test "24e) --cmd: 走査の間に権だけ替えた先の日付の file は残る" {
  mkfuture; mkclosed 5
  scan_hook "chmod 600 '$P/tmp/x/future'"
  gc_cmd5
  [ -f "$P/tmp/x/future" ]
  kept_changed
}

@test "24f) --cmd: objects の中の先の日付の file も、状態の刻が後なら残る" {
  mkfuture
  local obj
  obj=$(find "$P/repo/.git/objects" -type f -print -quit)
  touch -d '2033-05-18 12:00' "$obj"
  mkclosed 5
  scan_hook "chmod 600 '$obj'"
  gc_cmd5
  [ -f "$obj" ]
  kept_changed
}

@test "24g) --cmd: 閉じた後に変わった先の日付の file が在れば、この口では消さぬ" {
  mkfuture; mkclosed 5
  sed -i "s/completed_at: .*/completed_at: '$(date -d '1 hour ago' +%Y-%m-%dT%H:%M:%S%:z)'/" "$R/queue/archive/cmds/cmd_5.yaml"
  # 置き場の外に先に作った file を持たぬよう、先の日付の file だけが閉じた後の物になる形
  find "$P" -type f ! -name future -exec touch -h -d '2 hours ago' {} +
  gc_cmd5
  [ -f "$P/tmp/x/future" ]
  grep -q '閉じた後に中が変わった' "$(latest_tsv)"
}

@test "24h) --apply の日数の見: 先の日付のまま変わらぬ file は置き場を残さぬ" {
  mkold old1
  touch -d '2033-05-18 12:00' "$W/old1/node_modules/pkg/index.js"
  run bash "$GC" --apply --days 0
  [ "$status" -eq 0 ]
  [ ! -e "$W/old1/node_modules" ]
  [ -f "$W/old1/evidence.txt" ]
}

@test "24i) --apply の日数の見: 先の日付でも、状態の刻が新しければ残る" {
  mkold old1
  touch -d '2033-05-18 12:00' "$W/old1/node_modules/pkg/index.js"
  run bash "$GC" --apply
  [ -e "$W/old1/node_modules/pkg/index.js" ]
  grep -q '新しい(中の更新' "$(latest_tsv)"
}

@test "24j) local-scan の古い run: 先の日付のまま変わらぬ file は run を残さぬ" {
  mkdir -p "$W/local-scan/run.a"
  echo f >"$W/local-scan/run.a/future"
  touch -d '2033-05-18 12:00' "$W/local-scan/run.a/future"
  run bash "$GC" --apply --days 0
  [ "$status" -eq 0 ]
  [ ! -e "$W/local-scan/run.a" ]
}

# cmd_544c: 裏の陣立ての走りは、夜の時刻を見直した後に中で待たぬ
@test "WORK_GC_NO_WAIT=1: while another run holds the lock, --finished ends at once with 3 instead of waiting" {
  local start
  mkdir -p "$R/logs/work_gc"
  exec 5>>"$R/logs/work_gc/.lock"
  flock -n 5
  start=$SECONDS
  WORK_GC_NO_WAIT=1 run timeout 30 bash "$GC" --finished 5>&-
  [ "$status" -eq 3 ]
  [ $((SECONDS - start)) -lt 10 ]
  [[ "$output" == *"another run is in progress"* ]]
  flock -u 5
}
