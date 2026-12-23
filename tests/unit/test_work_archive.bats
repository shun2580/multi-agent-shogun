#!/usr/bin/env bats

# Tests for scripts/work_archive.sh (cmd_487・殿の命 msg_20261219_factory227 保留 3)
# 本物の .work と /mnt/d には触れぬ: WORK_ARCHIVE_ROOT と WORK_ARCHIVE_DEST を BATS_TEST_TMPDIR の下に
# 差し替える。git は利用者の設定を読まぬ。

bats_require_minimum_version 1.5.0

setup() {
  export WORK_ARCHIVE_ROOT="$BATS_TEST_TMPDIR/root"
  export WORK_ARCHIVE_DEST="$BATS_TEST_TMPDIR/d/archive/work-gc"
  export WORK_ARCHIVE_MIN_FREE=0
  unset WORK_ARCHIVE_MOUNT
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  R="$WORK_ARCHIVE_ROOT"
  W="$R/.work"
  D="$WORK_ARCHIVE_DEST"
  SCRIPT="$BATS_TEST_DIRNAME/../../scripts/work_archive.sh"
  STUBS="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$W" "$D" "$R/queue/tasks" "$R/config" "$STUBS"
  printf '# 📊 戦況報告\n最終更新: 2026-12-19 00:00\n\n本文\n' >"$R/dashboard.md"
  set_flag on
}

set_flag() { # $1=features.work_archive の値の字(偽の settings。本物の config は読まぬ)
  printf 'features:\n  work_archive: %s\n' "$1" >"$R/config/settings.yaml"
}

teardown() {
  chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

# --- 道具 ---------------------------------------------------------------------

age() { find "$1" -exec touch -h -d "$2" {} +; }

mkold() { # $1=名
  mkdir -p "$W/$1/sub"
  echo "evidence $1" >"$W/$1/sub/evidence.txt"
  age "$W/$1" '30 days ago'
}

latest_tsv() { ls -1 "$R"/logs/work_gc/archive_*.tsv | tail -n 1; }

stamp() { cat "$R/logs/work_gc/work_archive.last"; }

set_stamp() { # $1=date -d の字
  mkdir -p "$R/logs/work_gc"
  date -d "$1" +%F >"$R/logs/work_gc/work_archive.last"
}

# 本物の zstd を呼ぶ前に 1 度だけ $1 の字(bash)を走らせる偽の zstd(固める呼びの時だけ)
hook_zstd() {
  local real
  real=$(command -v zstd)
  cat >"$STUBS/zstd" <<SH
#!/bin/bash
for a in "\$@"; do
  if [ "\$a" = "-o" ] && [ ! -e "$STUBS/hooked" ]; then
    : >"$STUBS/hooked"
    $1
  fi
done
exec "$real" "\$@"
SH
  chmod +x "$STUBS/zstd"
}

# --- 基本 ---------------------------------------------------------------------

@test "0) 古い dir を固め先へ固めて元を消し、tsv と固め終えた日を記す" {
  mkold old1
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$W/old1" ]
  tar --zstd -tf "$D/old1.tar.zst" | grep -q '^old1/sub/evidence.txt$'
  [ -z "$(find "$D" -name '*.work_archive.partial' -print -quit)" ]
  [ "$(stamp)" = "$(date +%F)" ]
  tsv="$(latest_tsv)"
  grep -q $'old1\t[0-9]*\t固めた\t' "$tsv"
  grep -q '^合計(固める)' "$tsv"
  grep -q '^合計(固めた後)' "$tsv"
  grep -q '^# end state=complete exit=0 fail=0' "$tsv"
}

@test "0b) 固め先に同じ名が在れば上書きせず、日時の付いた名にする" {
  mkold old1
  echo previous >"$D/old1.tar.zst"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$D/old1.tar.zst")" = previous ]
  [ "$(find "$D" -name 'old1.2*.tar.zst' | wc -l)" -eq 1 ]
}

# --- 殿の命の 6 つ -------------------------------------------------------------

@test "1) 前に固め終えてから 7 日経っておらねば何もせぬ。7 日経てば走る" {
  mkold old1
  set_stamp '6 days ago'
  before="$(stamp)"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -d "$W/old1" ]
  [ "$(stamp)" = "$before" ]
  [ -z "$(find "$R/logs" -name '*.tsv' -print -quit)" ]
  [ -z "$(find "$D" -type f -print -quit)" ]

  set_stamp '7 days ago'
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$W/old1" ]
  [ "$(stamp)" = "$(date +%F)" ]
}

@test "2) lock を他の走りが持つ時は抜ける(何も固めぬ)" {
  mkold old1
  mkdir -p "$R/logs/work_gc"
  exec 8>"$R/logs/work_gc/.archive.lock"
  flock -n 8
  run bash "$SCRIPT"
  exec 8>&-
  [ "$status" -eq 3 ]
  [[ "$output" == *"another run is in progress"* ]]
  [ -d "$W/old1" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
}

@test "3) 固める直前の確かめ: 選んだ後に新しい file・task の名・_keep・worktree が現れた dir は残す" {
  local primary="$BATS_TEST_TMPDIR/primary"
  git init -q -b main "$primary"
  echo x >"$primary/f"
  git -C "$primary" add f
  git -C "$primary" -c commit.gpgsign=false commit -q -m init
  printf 'projects:\n  - id: primary\n    path: "%s"\n' "$primary" >"$R/config/projects.yaml"
  mkold a_first
  mkold b_newfile
  mkold c_taskname
  mkold d_keep
  mkold e_worktree
  # a_first を固める呼びの中で、後の 4 つの dir の様子を変える
  hook_zstd "echo new >'$W/b_newfile/new.txt'
    printf 'task:\n  status: assigned\n  description: .work/c_taskname/ を使え\n' >'$R/queue/tasks/ashigaru1.yaml'
    touch -d '30 days ago' '$W/d_keep/_keep'
    git -C '$primary' worktree add -q '$W/e_worktree/wt' -b wtbranch
    find '$W/e_worktree' -exec touch -h -d '30 days ago' {} +"

  PATH="$STUBS:$PATH" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$W/a_first" ]
  [ -f "$W/b_newfile/sub/evidence.txt" ]
  [ -f "$W/c_taskname/sub/evidence.txt" ]
  [ -f "$W/d_keep/sub/evidence.txt" ]
  [ -d "$W/e_worktree/wt" ]
  [ "$(find "$D" -type f | wc -l)" -eq 1 ]
  tsv="$(latest_tsv)"
  grep -q $'b_newfile\t.*固める直前の確かめで残す: 新しい' "$tsv"
  grep -q $'c_taskname\t.*固める直前の確かめで残す: 進行中' "$tsv"
  grep -q $'d_keep\t.*固める直前の確かめで残す: _keep' "$tsv"
  grep -q $'e_worktree\t.*固める直前の確かめで残す: git worktree' "$tsv"
}

@test "3b) 固めている間に変わった dir は元を残し、古くなった固め物を捨てる" {
  mkold old1
  hook_zstd "echo new >'$W/old1/late.txt'"
  PATH="$STUBS:$PATH" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ -f "$W/old1/late.txt" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  grep -q '固めている間に変わった' "$(latest_tsv)"
}

# 本物の tar で固めた後、固める呼び(-cf)だけ終了コードを $1 にする偽の tar
fake_tar_rc() {
  local real
  real=$(command -v tar)
  cat >"$STUBS/tar" <<SH
#!/bin/bash
for a in "\$@"; do
  if [ "\$a" = "-cf" ]; then
    "$real" "\$@"
    exit $1
  fi
done
exec "$real" "\$@"
SH
  chmod +x "$STUBS/tar"
}

@test "3d) tar が終了 1(読む間に変わった)なら固め物を捨てて元を残し、失敗に数えぬ" {
  mkold old1
  fake_tar_rc 1
  PATH="$STUBS:$PATH" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  grep -q $'old1\t[0-9]*\t残した\t固めている間に変わった(固めた物は捨てた)' "$(latest_tsv)"
  ! grep -q 'WORK_ARCHIVE_STATUS' "$R/dashboard.md" || false
}

@test "3e) tar が終了 2 なら今までどおり失敗。固め物を捨てて元を残す" {
  mkold old1
  fake_tar_rc 2
  PATH="$STUBS:$PATH" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  grep -q $'old1\t[0-9]*\t失敗\t固め(tar か zstd)が失敗' "$(latest_tsv)"
}

@test "3f) 固め終えた後に変わった dir(tar は終了 0)は元を残し、古くなった固め物を捨てる" {
  mkold old1
  local real; real=$(command -v zstd)
  # 固める呼び(-o)が終わった後に、元へ file を足す(tar は読み終えておる)
  cat >"$STUBS/zstd" <<SH
#!/bin/bash
"$real" "\$@"; rc=\$?
for a in "\$@"; do [ "\$a" = "-o" ] && echo new >'$W/old1/late.txt'; done
exit \$rc
SH
  chmod +x "$STUBS/zstd"
  PATH="$STUBS:$PATH" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ -f "$W/old1/late.txt" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  grep -q '固めている間に変わった(固めた物は捨てた): 新しい' "$(latest_tsv)"
}

@test "3c) 始めから当たる dir(新しい・worktree・_keep・task の名・symlink)は的にせぬ。done の task は守らぬ" {
  mkdir -p "$W/young"
  echo y >"$W/young/y"
  mkold kept
  : >"$W/kept/_keep"
  age "$W/kept" '30 days ago'
  mkold busy_dir
  mkold finished_dir
  printf 'task:\n  status: in_progress\n  description: .work/busy_dir/\n' >"$R/queue/tasks/ashigaru1.yaml"
  printf 'task:\n  status: done\n  description: .work/finished_dir/\n' >"$R/queue/tasks/ashigaru2.yaml"
  mkdir -p "$BATS_TEST_TMPDIR/outside"
  echo o >"$BATS_TEST_TMPDIR/outside/o"
  ln -s "$BATS_TEST_TMPDIR/outside" "$W/link"

  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$W/young/y" ]
  [ -d "$W/kept" ]
  [ -d "$W/busy_dir" ]
  [ ! -e "$W/finished_dir" ]
  [ -L "$W/link" ]
  [ -f "$BATS_TEST_TMPDIR/outside/o" ]
  [ "$(find "$D" -type f | wc -l)" -eq 1 ]
}

@test "4) 固めた物が壊れておれば元を残して非 0。仮の名を残さず、日を記さず、dashboard に出す" {
  mkold old1
  cat >"$STUBS/zstd" <<'SH'
#!/bin/bash
# 偽の zstd: 作る時は壊れた物を書き、-t と -d は失敗する
for a in "$@"; do
  if [ "$a" = "-t" ] || [ "$a" = "-d" ]; then exit 1; fi
done
out=""
while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
cat >/dev/null
echo junk >"$out"
SH
  chmod +x "$STUBS/zstd"
  PATH="$STUBS:$PATH" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  [ ! -e "$R/logs/work_gc/work_archive.last" ]
  tsv="$(latest_tsv)"
  grep -q $'old1\t[0-9]*\t失敗\t固めた物が壊れておる(zstd -t' "$tsv"
  grep -q '^# end state=incomplete exit=1 fail=1' "$tsv"
  grep -q "^> 🚨 work_archive 失敗: $tsv" "$R/dashboard.md"
}

@test "4b) zstd -t が通っても tar -tf が通らねば元を残して非 0" {
  mkold old1
  cat >"$STUBS/zstd" <<'SH'
#!/bin/bash
for a in "$@"; do
  [ "$a" = "-t" ] && exit 0
  [ "$a" = "-d" ] && exit 1
done
out=""
while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
cat >/dev/null
echo junk >"$out"
SH
  chmod +x "$STUBS/zstd"
  PATH="$STUBS:$PATH" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  grep -q 'tar -tf が失敗' "$(latest_tsv)"
}

@test "5) 前の回の仮の名の残りは次の回の始めに消す。他の file には触らぬ" {
  echo half >"$D/old9.tar.zst.work_archive.partial"
  echo done_before >"$D/old8.tar.zst"
  echo other >"$D/note.partial"
  mkold old1
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$D/old9.tar.zst.work_archive.partial" ]
  [ -f "$D/old8.tar.zst" ]
  [ -f "$D/note.partial" ]
  tsv="$(latest_tsv)"
  grep -q $'old9.tar.zst.work_archive.partial\t[0-9]*\t消した\t' "$tsv"
  # 消すのは固める前
  [ "$(grep -n 'old9' "$tsv" | cut -d: -f1)" -lt "$(grep -n $'\t固めた\t' "$tsv" | cut -d: -f1)" ]
}

@test "6) 固め先の dir が無ければ固めず fail-loud。作りもせぬ" {
  mkold old1
  export WORK_ARCHIVE_DEST="$BATS_TEST_TMPDIR/nodrive/archive/work-gc"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ ! -e "$BATS_TEST_TMPDIR/nodrive" ]
  grep -q '固め先の dir が無い' "$(latest_tsv)"
  grep -q '^> 🚨 work_archive 失敗' "$R/dashboard.md"
  # 「最終更新」の行の直後の塊に入り、本文は残る
  [ "$(sed -n 4p "$R/dashboard.md")" = "<!-- WORK_ARCHIVE_STATUS_START -->" ]
  grep -q '^本文$' "$R/dashboard.md"
}

@test "6b) drive が mount 点でなければ、dir が在っても固めぬ" {
  mkold old1
  WORK_ARCHIVE_MOUNT="$BATS_TEST_TMPDIR/d" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  grep -q '繋がっておらぬ' "$(latest_tsv)"
}

@test "6c) 固め先に書けぬ時は固めぬ" {
  mkold old1
  chmod a-w "$D"
  run bash "$SCRIPT"
  chmod u+w "$D"
  [ "$status" -eq 1 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  grep -q '固め先に書けぬ' "$(latest_tsv)"
}

@test "6d) 空きが足りぬ時は固めぬ" {
  mkold old1
  WORK_ARCHIVE_MIN_FREE=999999999999999999 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  grep -q '空きが足りぬ' "$(latest_tsv)"
  grep -q '^> 🚨 work_archive 失敗' "$R/dashboard.md"
}

# --- 追加 ---------------------------------------------------------------------

@test "7) 次に成功した走りは dashboard の失敗の行を消す。work_gc の印には触らぬ" {
  printf '<!-- WORK_GC_STATUS_START -->\n> 🚨 work_gc 失敗: x\n<!-- WORK_GC_STATUS_END -->\n' >>"$R/dashboard.md"
  chmod 644 "$R/dashboard.md"
  export WORK_ARCHIVE_DEST="$BATS_TEST_TMPDIR/later"
  run bash "$SCRIPT"
  run bash "$SCRIPT"
  [ "$(grep -c 'work_archive 失敗' "$R/dashboard.md")" -eq 1 ]
  mkdir "$BATS_TEST_TMPDIR/later"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -q 'work_archive' "$R/dashboard.md" || false
  ! grep -q 'WORK_ARCHIVE_STATUS' "$R/dashboard.md" || false
  grep -q 'work_gc 失敗: x' "$R/dashboard.md"
  [ "$(stat -c %a "$R/dashboard.md")" = 644 ]
}

@test "7b) 書込禁止の dir(Go の module cache の形)を含む dir も固めた後に消し切る。symlink の先の権限は変えぬ" {
  mkdir -p "$W/gomod/pkg/mod/x@v1" "$BATS_TEST_TMPDIR/ro_outside"
  echo src >"$W/gomod/pkg/mod/x@v1/x.go"
  ln -s "$BATS_TEST_TMPDIR/ro_outside" "$W/gomod/pkg/out"
  chmod a-w "$BATS_TEST_TMPDIR/ro_outside"
  age "$W/gomod" '30 days ago'
  chmod a-w "$W/gomod/pkg/mod/x@v1" "$W/gomod/pkg/mod"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$W/gomod" ]
  tar --zstd -tf "$D/gomod.tar.zst" | grep -q '^gomod/pkg/mod/x@v1/x.go$'
  [ ! -w "$BATS_TEST_TMPDIR/ro_outside" ]
}

@test "8) tar と zstd は nice 19・ionice idle で走る" {
  mkold old1
  hook_zstd "{ nice; ionice -p \$\$; } >'$STUBS/prio'"
  PATH="$STUBS:$PATH" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$STUBS/prio")" = 19 ]
  [ "$(sed -n 2p "$STUBS/prio")" = idle ]
}

@test "9) 紙の配線の形(nohup setsid … &)で起こすと、呼び手は固めの終わりを待たぬ" {
  mkold old1
  hook_zstd "sleep 3"
  local start=$SECONDS
  PATH="$STUBS:$PATH" nohup setsid bash "$SCRIPT" >>"$BATS_TEST_TMPDIR/bg.out" 2>&1 </dev/null 3>&- &
  [ $((SECONDS - start)) -lt 2 ]
  [ -d "$W/old1" ]
  # 裏の走りの終わりを待つ(試験の掃除の前に)
  local i
  for i in $(seq 1 100); do
    [ -f "$R/logs/work_gc/work_archive.last" ] && break
    sleep 0.2
  done
  [ ! -e "$W/old1" ]
}

# --- 固めぬ名の一覧 ------------------------------------------------------------

@test "10) 固めぬ名(dark・shogun・karo・install-guided)は 30 日古くても元のまま残り、固め先に無い" {
  local n
  mkdir -p "$W/dark" "$W/shogun" "$W/karo" "$W/install-guided"
  echo stop >"$W/dark/STOP"
  echo s >"$W/shogun/s"
  echo x >"$W/karo/x"
  echo last >"$W/install-guided/last-run.txt"
  for n in dark shogun karo install-guided; do age "$W/$n" '30 days ago'; done
  # 一覧は名の丸ごとの一致だけ
  mkold darkness
  mkold old_karo

  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$W/dark/STOP")" = stop ]
  [ "$(cat "$W/shogun/s")" = s ]
  [ "$(cat "$W/karo/x")" = x ]
  [ "$(cat "$W/install-guided/last-run.txt")" = last ]
  [ ! -e "$W/darkness" ]
  [ ! -e "$W/old_karo" ]
  [ "$(find "$D" -type f -printf '%f\n' | sort | tr '\n' ' ')" = "darkness.tar.zst old_karo.tar.zst " ]
  tsv="$(latest_tsv)"
  for n in dark shogun karo install-guided; do
    grep -q "/\.work/$n"$'\t[0-9]*\t残した\t陣の持ち場の dir(固めぬ)' "$tsv"
  done
}

# --- 旗 -------------------------------------------------------------------------

assert_flag_off() { # 古い dir が在っても、固めず・記録も日も作らぬ
  local before
  before="$(cat "$R/dashboard.md")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -f "$W/old1/sub/evidence.txt" ]
  [ ! -e "$R/logs" ]
  [ -z "$(find "$D" -type f -print -quit)" ]
  [ "$(cat "$R/dashboard.md")" = "$before" ]
}

@test "11) 旗が off・空・未知の値の時は何もせぬ" {
  mkold old1
  local v
  for v in off '' '""' yes ON onn 'off # on'; do
    set_flag "$v"
    assert_flag_off
  done
}

@test "11b) 旗の欄が無い・features が無い・features の外の欄・settings が無い時は何もせぬ" {
  mkold old1
  printf 'features:\n  work_gc: on\n' >"$R/config/settings.yaml"
  assert_flag_off
  printf 'language: ja\n' >"$R/config/settings.yaml"
  assert_flag_off
  printf 'features:\n  work_gc: on\nother:\n  work_archive: on\n' >"$R/config/settings.yaml"
  assert_flag_off
  rm -f -- "$R/config/settings.yaml"
  assert_flag_off
}

@test "11c) 旗が on(引用符・末尾の注つきでも)なら固める" {
  mkold old1
  set_flag '"on"  # 注'
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$W/old1" ]
  [ -f "$D/old1.tar.zst" ]
}

@test "11d) commit される config/settings.yaml.example の旗は off" {
  grep -qE '^  work_archive: off([[:space:]]|$)' "$BATS_TEST_DIRNAME/../../config/settings.yaml.example"
}

# 出陣の STEP 8.5 の塊を抜き出し、偽の SCRIPT_DIR(2 秒かかる偽の work_archive.sh)で走らせる
run_wiring() { # $1=SETUP_ONLY の値
  local fake="$BATS_TEST_TMPDIR/fake"
  mkdir -p "$fake/scripts"
  printf 'sleep 2\n: > "%s/ran"\n' "$fake" >"$fake/scripts/work_archive.sh"
  awk '/^timing_step "STEP 8\.5 /{f=1} f{print} f && /^fi$/{exit}' \
    "$BATS_TEST_DIRNAME/../../shutsujin_departure.sh" >"$BATS_TEST_TMPDIR/block.sh"
  grep -q 'scripts/work_archive.sh' "$BATS_TEST_TMPDIR/block.sh"
  bash -c 'set -e; timing_step() { :; }; SCRIPT_DIR="$1"; SETUP_ONLY="$2"; source "$3"' \
    _ "$fake" "$1" "$BATS_TEST_TMPDIR/block.sh" 3>&-
}

@test "12) 出陣の STEP 8.5 の塊は固めを裏で起こして待たず、attach の exec より前に在る" {
  local start=$SECONDS i
  run_wiring false
  [ $((SECONDS - start)) -lt 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/fake/ran" ]
  for i in $(seq 1 50); do
    [ -e "$BATS_TEST_TMPDIR/fake/ran" ] && break
    sleep 0.2
  done
  [ -e "$BATS_TEST_TMPDIR/fake/ran" ]
  local sh="$BATS_TEST_DIRNAME/../../shutsujin_departure.sh"
  [ "$(grep -n '^timing_step "STEP 8\.5 ' "$sh" | cut -d: -f1)" -lt "$(grep -nE '^[[:space:]]*exec tmux attach-session -t shogun$' "$sh" | cut -d: -f1)" ]
}

@test "12b) -s(セットアップのみ)の時、STEP 8.5 の塊は固めを起こさぬ" {
  run_wiring true
  [ ! -e "$BATS_TEST_TMPDIR/fake/logs" ]
  [ ! -e "$BATS_TEST_TMPDIR/fake/ran" ]
}
