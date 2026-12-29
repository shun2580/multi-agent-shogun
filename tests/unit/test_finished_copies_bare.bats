#!/usr/bin/env bats
# cmd_541: which bare copies finished_copies_bare.py lets go: a stash of a test-made one, and a bare whose
# objects the root repo or a registered product all reach. Also: a pack that is not paired with its index
# keeps a copy, because git does not list what is inside it.
# Everything runs in a fake root under BATS_TEST_TMPDIR. Nothing here calls rm; BATS removes BATS_TEST_TMPDIR itself.

setup() {
  N="97$BATS_ROOT_PID"
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  R="$BATS_TEST_TMPDIR/root"
  W="$R/.work"
  export WORK_GC_ROOT="$R" FINISHED_COPIES_ROOT="$R" OUTCOMES_ROOT="$R" DONE_ROOT="$R"
  export WORK_GC_SESSIONS_DIR="$BATS_TEST_TMPDIR/sessions"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset WORK_GC_ARCHIVE_DIR WORK_GC_SCRIPT WORK_GC_TIMEOUT WORK_GC_STAMP WORK_GC_TODAY FINISHED_COPIES_LEDGER FINISHED_COPIES_PLACES FINISHED_COPIES_BUDGET FINISHED_COPIES_KEEP
  unset FINISHED_COPIES_LINE_FLOOR FINISHED_COPIES_SETTINGS FINISHED_COPIES_LOGDIR FINISHED_COPIES_DAILY
  mkdir -p "$R/scripts" "$R/config" "$R/queue/tasks" "$R/queue/reports" "$R/queue/archive/cmds" "$W/cmd${N}_ashigaru1" "$WORK_GC_SESSIONS_DIR"
  for f in work_gc.sh work_gc_boot.sh finished_copies.py finished_copies_bare.py finished_copies_fix.py finished_copies_nohead.py notice_cap.py outcomes.py task_gc.py done.sh; do cp "$REPO/scripts/$f" "$R/scripts/"; done
  printf '最終更新: 2026-01-01\n\n本文\n' >"$R/dashboard.md"
  printf 'commands:\n- id: cmd_%s\n  status: in_progress\n' "$N" >"$R/queue/shogun_to_karo.yaml"
  printf '# none\n' >"$R/config/finished_copies_keep.tsv"
  printf 'features:\n  finished_copies: on\n' >"$R/config/settings.yaml"
  # the root repo holds one commit of a person: no test form, so only "the root has it all" can let it go
  git -C "$R" init -q -b main
  echo main >"$R/m"
  git -C "$R" add m
  GIT_AUTHOR_EMAIL=someone@corp.co.jp git -C "$R" commit -q -m one
  export FINISHED_COPIES_SEND="$BATS_TEST_TMPDIR/send" FINISHED_COPIES_NTFY="$BATS_TEST_TMPDIR/send"
  printf '#!/usr/bin/env bash\ntrue\n' >"$FINISHED_COPIES_SEND"
  chmod +x "$FINISHED_COPIES_SEND"
  export WORK_GC_NOW=$(($(date +%s) + 172800))
  P="$W/cmd${N}_ashigaru1"
}

teardown() {
  chmod -R u+rwX "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

# "go <commits> <bytes>", "go root" (nothing of its own) or "keep <why>" for the bare at $1
judge() {
  python3 -B - "$R/scripts" "$1" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import finished_copies_bare as bare
import finished_copies_fix as fix
try:
    own = bare.judge(sys.argv[2])
    print('go root' if own is None else 'go %d %d' % own)
except fix.Unreadable as e:
    print('keep', e)
PY
}
says() { # bare, expected line
  local got
  got=$(judge "$1")
  [ "$got" = "$2" ] || { echo "$1: $got"; return 1; }
}

# a repo of a test with one commit and one stash; the author of the stash commits is $1
source_with_stash() { # [stash author email] -> S
  S="$BATS_TEST_TMPDIR/src.$RANDOM$RANDOM"
  git init -q -b main "$S"
  echo one >"$S/f"
  git -C "$S" add f
  git -C "$S" commit -q -m one
  echo two >"$S/f"
  GIT_AUTHOR_EMAIL="${1:-t@example.invalid}" GIT_COMMITTER_EMAIL="${1:-t@example.invalid}" git -C "$S" stash -q
}
mirror() { # source, path under the place -> B
  B="$P/$2"
  mkdir -p "${B%/*}"
  git clone -q --mirror --no-local "$1" "$B" 2>/dev/null
}

@test "stash: a test-made bare goes with it - loose, under another ref name and only in packed-refs" {
  source_with_stash
  mirror "$S" tmp/loose/_store.git
  git -C "$B" rev-parse --verify -q refs/stash
  says "$B" 'go 3 8'
  git -C "$B" update-ref refs/keep/a/stash/0 refs/stash
  says "$B" 'go 3 8'
  git -C "$B" pack-refs --all
  grep -q ' refs/stash$' "$B/packed-refs"
  says "$B" 'go 3 8'
}

@test "stash: one commit of it by an author not of the test form keeps the bare" {
  source_with_stash someone@corp.co.jp
  mirror "$S" tmp/loose/_store.git
  says "$B" 'keep 試験の形でない作者が在る'
  git -C "$B" pack-refs --all
  says "$B" 'keep 試験の形でない作者が在る'
}

@test "stash: a test-made one under another name or outside tmp/ stays, and so does a broken one" {
  source_with_stash
  mirror "$S" tmp/x/main.git
  says "$B" 'keep 本陣と製品に無い物が在る'
  mirror "$S" keep/_store.git
  says "$B" 'keep 本陣と製品に無い物が在る'
  mirror "$S" tmp/y/_store.git
  printf '%040d\n' 1 >"$B/refs/stash"
  says "$B" 'keep git fsck が失敗'
}

@test "in the root: a bare whose objects the root all reaches goes, whatever its name and authors" {
  mirror "$R" keep/base.git
  says "$B" 'go root'
  git -C "$B" update-ref refs/stash main
  git -C "$B" pack-refs --all
  says "$B" 'go root'
}

@test "in a product: the registered product counts, a repo that is not registered does not" {
  source_with_stash
  mirror "$S" keep/prod.git
  says "$B" 'keep 本陣と製品に無い物が在る'
  printf -- '- id: prod\n  path: %s\n' "$S" >"$R/config/projects.yaml"
  says "$B" 'go root'
}

@test "in the root: one commit, blob or annotated tag of its own keeps the bare" {
  local tree
  mirror "$R" keep/commit.git
  tree=$(git -C "$B" rev-parse 'main^{tree}')
  git -C "$B" update-ref refs/keep/x "$(git -C "$B" commit-tree "$tree" -m own)"
  says "$B" 'keep 本陣と製品に無い物が在る'
  mirror "$R" keep/dangling.git
  git -C "$B" commit-tree "$tree" -m dangling >/dev/null
  says "$B" 'keep 本陣と製品に無い物が在る'
  mirror "$R" keep/blob.git
  echo held | git -C "$B" hash-object -w --stdin >/dev/null
  says "$B" 'keep 本陣と製品に無い物が在る'
  mirror "$R" keep/tag.git
  git -C "$B" tag -a -m note v1 main
  says "$B" 'keep 本陣と製品に無い物が在る'
}

@test "in the root: a commit the root no longer has a ref for keeps the bare" {
  git -C "$R" branch side "$(git -C "$R" commit-tree 'HEAD^{tree}' -p HEAD -m side)"
  mirror "$R" keep/side.git
  says "$B" 'go root'
  git -C "$R" update-ref -d refs/heads/side
  says "$B" 'keep 本陣と製品に無い物が在る'
}

@test "in the root: an empty bare, a hand-placed hook, borrowed objects and a lost ref keep it" {
  B="$P/keep/empty.git"
  git init -q --bare -b main "$B"
  says "$B" 'keep 本陣と製品に無い物が在る'
  mirror "$R" keep/hook.git
  mkdir -p "$B/hooks"
  echo 'echo 1' >"$B/hooks/pre-receive"
  says "$B" 'keep 手で置いた hook が在る'
  mirror "$R" keep/alt.git
  echo "$R/.git/objects" >"$B/objects/info/alternates"
  says "$B" 'keep 中身をほかから借りている'
  mirror "$R" keep/lost.git
  printf '%040d\n' 1 >"$B/refs/heads/gone"
  says "$B" 'keep git fsck が失敗'
}

report() { # seat task
  printf 'worker_id: %s\ntask_id: %s\nparent_cmd: cmd_%s\nstatus: done\n' "$1" "$2" "$N" >"$R/queue/reports/$1_report_$2.yaml"
}
done_seat() { # seat
  report "$1" "subtask_$1"
  printf 'worker_id: gunshi\nparent_cmd: cmd_%s\nashigaru_worker_id: %s\nashigaru_task_id: subtask_%s\nqa_decision: pass\n' \
    "$N" "$1" "$1" >"$R/queue/reports/gunshi_report_qc_subtask_$1.yaml"
  python3 "$R/scripts/outcomes.py" add --cmd "cmd_$N" --task "subtask_$1" --seat "$1" --outcome none \
    --evidence "queue/reports/$1_report_subtask_$1.yaml" --by karo
}
gc() { bash "$R/scripts/work_gc.sh" --finished "$@"; }
log_of() { sed -n 's/^finished_copies: //p' <<<"$output" | tail -n 1; }
log_line() { grep -F -- "cmd${N}_ashigaru1/$1	" "$(log_of)"; }

@test "the whole run: both new shapes are listed, go only with a form: bare approval, a bare with its own commit stays" {
  mkdir -p "$R/logs/finished_copies"
  printf 'a\t-\t1\t10\nb\t-\t1\t10\nc\t-\t1\t10\n' >"$R/logs/finished_copies/state.tsv"
  done_seat ashigaru1
  mirror "$R" keep/base.git
  local base="$B"
  source_with_stash
  mirror "$S" tmp/x/_store.git
  local stash="$B"
  mirror "$S" keep/own.git
  local own="$B"
  find "$P" -exec touch -h -d '10 days ago' {} +
  run gc --apply
  [ "$status" -eq 0 ]
  log_line keep/base.git | grep -q '消す予定.*bare の最小の形 (固有の物は無い: 全部の object が本陣か登録の製品の ref と HEAD から届く)'
  if log_line keep/base.git | grep -q '試験の形'; then return 1; fi
  log_line tmp/x/_store.git | grep -q '消す予定.*bare の最小の形 (作者は全部試験の形・commit 3・中身 8 byte)'
  log_line keep/own.git | grep -q '残した.*本陣と製品に無い物が在る: git が中を読めない写し (bare)'
  [ -d "$base" ] && [ -d "$stash" ]
  local list
  list=$(log_of)
  printf 'list: %s\nsha256: %s\nqa_decision: pass\nchecked_by: gunshi\nform: bare\n' \
    "${list#"$R"/}" "$(sha256sum "$list" | cut -d' ' -f1)" >"$R/queue/reports/finished_copies_pass_1.yaml"
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$base" ] && [ ! -e "$stash" ]
  [ -d "$own" ]
}

# ── a pack without its index, an index without its pack, a multi-pack-index alone (subtask_541hy2) ──
# git lists nothing of such a pack and fsck can still end 0, so a commit of its own would be lost unseen.

# a pack in git dir $1 with one commit nothing else holds -> OWN (the commit), PK (the pack's path, no suffix)
own_pack() {
  OWN=$(git -C "$1" commit-tree "$(git -C "$1" rev-parse 'HEAD^{tree}')" -p HEAD -m own)
  PK="$1/objects/pack/pack-$(printf '%s\n' "$OWN" | git -C "$1" pack-objects -q "$1/objects/pack/pack")"
  git -C "$1" prune-packed
  [ -f "$PK.pack" ] && [ -f "$PK.idx" ]
  [ ! -e "$1/objects/${OWN:0:2}/${OWN:2}" ]
}
away() { # files -> moved out of the copy
  local d
  d=$(mktemp -d "$BATS_TEST_TMPDIR/away.XXXXXX")
  mv "$@" "$d/"
}
# break the pair of PK in git dir $1: noidx | nopack | midx
unpair() {
  case "$2" in
    noidx) away "$PK.idx" ;;
    nopack) away "$PK.pack" ;;
    midx)
      git -C "$1" multi-pack-index write
      away "$PK".*
      [ -f "$1/objects/pack/multi-pack-index" ]
      [ -z "$(find "$1/objects/pack" -name '*.pack' -o -name '*.idx')" ] ;;
  esac
}
# one bare of each of the two shapes that would go, then unpaired: both stay
both_shapes_stay() { # noidx | nopack | midx
  B="$P/keep/all.git"
  mkdir -p "${B%/*}"
  git clone -q --mirror "$R" "$B"
  says "$B" 'go root'
  own_pack "$B"
  unpair "$B" "$1"
  says "$B" 'keep pack と索引が対でない'
  source_with_stash
  B="$P/tmp/x/_store.git"
  mkdir -p "${B%/*}"
  git clone -q --mirror "$S" "$B"
  says "$B" 'go 3 8'
  own_pack "$B"
  unpair "$B" "$1"
  says "$B" 'keep pack と索引が対でない'
}

@test "unpaired: a bare with a pack that has no index stays, in both shapes" {
  both_shapes_stay noidx
}

@test "unpaired: a bare with an index that has no pack stays, in both shapes" {
  both_shapes_stay nopack
}

@test "unpaired: a bare with only a multi-pack-index left stays, in both shapes" {
  both_shapes_stay midx
}

@test "paired: packs with their indexes, and a multi-pack-index beside them, do not keep a bare" {
  B="$P/keep/all.git"
  mkdir -p "${B%/*}"
  git clone -q --mirror "$R" "$B"
  git -C "$B" repack -q -a -d
  git -C "$B" multi-pack-index write
  [ -f "$B/objects/pack/multi-pack-index" ]
  says "$B" 'go root'
}

# "go" or "keep <why>" of the ordinary-copy judge for the copy at $1 (the root repo is the only main)
fixes() {
  python3 -B - "$R/scripts" "$1" "$R" <<'PY'
import re, subprocess, sys, tempfile
sys.path.insert(0, sys.argv[1])
import finished_copies_fix as fix
heads = subprocess.run(['git', '-C', sys.argv[3], 'for-each-ref', '--format=%(objectname)'],
                       capture_output=True, text=True, check=True).stdout.split()
try:
    fix.local_fixes(sys.argv[2], [sys.argv[3]], heads, re.compile('credential'), tempfile.gettempdir())
    print('go')
except fix.Unreadable as e:
    print('keep', e)
except OSError as e:                        # finished_copies.judge_copy keeps the copy on this too
    print('keep', type(e).__name__)
PY
}
# a clone of the root whose only commit of its own is reached from the HEAD reflog alone -> C, OWN, PK
reflog_clone() { # name
  C="$P/$1"
  git clone -q "$R" "$C"    # a local clone keeps the objects loose: the only pack is the one made below
  echo own >"$C/own"
  git -C "$C" add own
  git -C "$C" commit -q -m own
  OWN=$(git -C "$C" rev-parse HEAD)
  git -C "$C" reset -q --hard HEAD~1
  PK="$C/.git/objects/pack/pack-$(printf '%s\n^%s\n' "$OWN" "$(git -C "$C" rev-parse HEAD)" |
    git -C "$C" pack-objects --revs -q "$C/.git/objects/pack/pack")"
  git -C "$C" prune-packed
  [ ! -e "$C/.git/objects/${OWN:0:2}/${OWN:2}" ]
}
clone_stays() { # noidx | nopack | midx
  local got
  reflog_clone "one-$1"
  got=$(fixes "$C")
  [ "$got" = go ] || { echo "$got"; return 1; }
  unpair "$C/.git" "$1"
  got=$(fixes "$C")
  [ "$got" = 'keep pack と索引が対でない' ] || { echo "$got"; return 1; }
}

@test "unpaired: an ordinary clone whose reflog-only commit is in a pack without index stays" {
  clone_stays noidx
}

@test "unpaired: an ordinary clone with an index that has no pack stays" {
  clone_stays nopack
}

@test "unpaired: an ordinary clone with only a multi-pack-index left stays" {
  clone_stays midx
}

@test "unpaired: a worktree is not kept by it - its objects are the root repo's and stay after the removal" {
  local w="$P/wt" got
  git -C "$R" worktree add -q -b side "$w"
  own_pack "$R/.git"
  away "$PK.idx"
  got=$(fixes "$w")
  [ "$got" = go ] || { echo "$got"; return 1; }
  git -C "$R" worktree remove "$w"
  [ -f "$PK.pack" ]
}

# "go" or "keep <why>" of the HEAD-less judge for the copy at $1
headless() {
  python3 -B - "$R/scripts" "$1" "$R" <<'PY'
import re, sys, tempfile
sys.path.insert(0, sys.argv[1])
import finished_copies_fix as fix
import finished_copies_nohead as nohead
try:
    nohead.judge(sys.argv[2], [sys.argv[3]], re.compile('credential'), tempfile.gettempdir())
    print('go')
except fix.Unreadable as e:
    print('keep', e)
PY
}

@test "unpaired: a copy without HEAD stays in all three shapes" {
  local shape oid got
  for shape in noidx nopack midx; do
    C="$P/nohead-$shape"
    git init -q -b main "$C"
    got=$(headless "$C")
    [ "$got" = go ] || { echo "$shape: $got"; return 1; }
    oid=$(echo held | git -C "$C" hash-object -w --stdin)
    PK="$C/.git/objects/pack/pack-$(printf '%s\n' "$oid" | git -C "$C" pack-objects -q "$C/.git/objects/pack/pack")"
    git -C "$C" prune-packed
    unpair "$C/.git" "$shape"
    got=$(headless "$C")
    [ "$got" = 'keep object を並べられない' ] || { echo "$shape: $got"; return 1; }
  done
}

# the root gets a part -> the part's commits are fetched only into the copies that initialise it
add_part() {
  local part="$BATS_TEST_TMPDIR/part"
  git init -q -b main "$part"
  echo p >"$part/p"
  git -C "$part" add p
  git -C "$part" commit -q -m part
  git -C "$R" -c protocol.file.allow=always submodule add -q "$part" sub
  git -C "$R" commit -q -m part
}
# a clone of the root whose only commit of its own is in .git/modules (made in the part, then deinit) -> C
modules_clone() { # path
  C="$1"
  git -c protocol.file.allow=always clone -q --recurse-submodules "$R" "$C"
  echo own >"$C/sub/own"
  git -C "$C/sub" add own
  git -C "$C/sub" commit -q -m own
  git -C "$C" submodule deinit -q -f sub
  [ "$(git --git-dir "$C/.git/modules/sub" log -1 --format=%s HEAD)" = own ]
}

@test "modules: a clone whose only commit of its own is in .git/modules stays, one without the part's git goes" {
  local got
  add_part
  git clone -q "$R" "$P/plain"
  got=$(fixes "$P/plain")
  [ "$got" = go ] || { echo "$got"; return 1; }
  modules_clone "$P/held"
  got=$(fixes "$P/held")
  [ "$got" = 'keep .git/modules に部品の git の中身が在る' ] || { echo "$got"; return 1; }
  chmod 000 "$P/held/.git/modules"
  got=$(fixes "$P/held")
  [ "$got" = 'keep PermissionError' ] || { echo "$got"; return 1; }
}

@test "modules: the look right before the removal sees it too - what comes after the list is not removed" {
  local plan="$R/logs/finished_copies/.plan.t" py="$R/scripts/finished_copies.py"
  add_part
  mkdir -p "$R/logs/finished_copies"
  printf 'a\t-\t1\t10\nb\t-\t1\t10\nc\t-\t1\t10\n' >"$R/logs/finished_copies/state.tsv"
  done_seat ashigaru1
  git clone -q "$R" "$P/plain"
  git clone -q "$R" "$P/later"
  find "$P" -exec touch -h -d '10 days ago' {} +
  run python3 -B "$py" plan --apply --out "$plan"
  [ "$status" -eq 0 ] && [ "$output" = apply ] || { echo "$output"; return 1; }
  [ "$(grep -c "^ok	cmd${N}_ashigaru1/" "$plan")" -eq 2 ]
  # between the list and the removal the copy gets the part's git dir, as a deinit would leave it
  mkdir -p "$P/later/.git/modules/sub"
  echo x >"$P/later/.git/modules/sub/HEAD"
  python3 -B "$py" recheck --plan "$plan" --place "cmd${N}_ashigaru1" >"$BATS_TEST_TMPDIR/go" 2>"$BATS_TEST_TMPDIR/why"
  [ "$(tr '\0' ' ' <"$BATS_TEST_TMPDIR/go")" = "cmd${N}_ashigaru1/plain " ] || { cat "$BATS_TEST_TMPDIR/why"; return 1; }
  grep -q "cmd${N}_ashigaru1/later: .*\.git/modules に部品の git の中身が在る" "$BATS_TEST_TMPDIR/why"
}

# ── a reflog that points at something git cannot read (subtask_541il) ──
# the pair of the pack is whole, so the look at the pairs passes; git then skips the commit and ends 0.
broken_pack_stays() { # empty_index | garbled_index | cut_pack
  local got size
  reflog_clone "one-$1"
  got=$(fixes "$C")
  [ "$got" = go ] || { echo "$got"; return 1; }
  chmod u+w "$PK.pack" "$PK.idx"
  case "$1" in
    empty_index) : >"$PK.idx" ;;
    garbled_index)
      size=$(stat -c %s "$PK.idx")
      head -c "$size" /dev/zero | tr '\0' x >"$PK.idx" ;;
    cut_pack)
      size=$(stat -c %s "$PK.pack")
      truncate -s $((size / 2)) "$PK.pack" ;;
  esac
  got=$(fixes "$C")
  [ "$got" = 'keep reflog の指す物が読めぬ' ] || { echo "$got"; return 1; }
}

@test "reflog: an ordinary clone stays when the index of the pack holding its commit is empty" {
  broken_pack_stays empty_index
}

@test "reflog: an ordinary clone stays when that index is garbled" {
  broken_pack_stays garbled_index
}

@test "reflog: an ordinary clone stays when that pack is cut short" {
  broken_pack_stays cut_pack
}

# asking only for the name answers from the file being there; the type has to be read out of it
@test "reflog: an ordinary clone stays when the loose file of its own commit is empty" {
  local got own obj
  git clone -q "$R" "$P/hollow"
  echo own >"$P/hollow/own"
  git -C "$P/hollow" add own
  git -C "$P/hollow" commit -q -m own
  own=$(git -C "$P/hollow" rev-parse HEAD)
  git -C "$P/hollow" reset -q --hard HEAD~1
  got=$(fixes "$P/hollow")
  [ "$got" = go ] || { echo "$got"; return 1; }
  obj="$P/hollow/.git/objects/${own:0:2}/${own:2}"
  chmod u+w "$obj"
  : >"$obj"
  got=$(fixes "$P/hollow")
  [ "$got" = 'keep reflog の指す物が読めぬ' ] || { echo "$got"; return 1; }
}

@test "reflog: a line git would skip, and a lost object in the log of a worktree of the clone, keep it" {
  local got zero one
  zero=$(printf '%040d' 0)
  one=$(printf '%040d' 1)
  git clone -q "$R" "$P/line"
  git -C "$P/line" worktree add -q --detach "$BATS_TEST_TMPDIR/of_line"
  got=$(fixes "$P/line")
  [ "$got" = go ] || { echo "$got"; return 1; }
  cp -a "$P/line/.git/logs/HEAD" "$BATS_TEST_TMPDIR/head.log"
  echo 'not a reflog line' >>"$P/line/.git/logs/HEAD"
  got=$(fixes "$P/line")
  [ "$got" = 'keep reflog の行が読めぬ' ] || { echo "$got"; return 1; }
  cp "$BATS_TEST_TMPDIR/head.log" "$P/line/.git/logs/HEAD"
  printf '%s %s t <t@example.invalid> 1 +0000\tx\n' "$zero" "$one" >>"$P/line/.git/worktrees/of_line/logs/HEAD"
  got=$(fixes "$P/line")
  [ "$got" = 'keep reflog の指す物が読めぬ' ] || { echo "$got"; return 1; }
}

@test "reflog: the look right before the removal sees it too - a pack broken after the list keeps the copy" {
  local plan="$R/logs/finished_copies/.plan.t" py="$R/scripts/finished_copies.py"
  mkdir -p "$R/logs/finished_copies"
  printf 'a\t-\t1\t10\nb\t-\t1\t10\nc\t-\t1\t10\n' >"$R/logs/finished_copies/state.tsv"
  done_seat ashigaru1
  git clone -q "$R" "$P/plain"
  reflog_clone later
  find "$P" -exec touch -h -d '10 days ago' {} +
  run python3 -B "$py" plan --apply --out "$plan"
  [ "$status" -eq 0 ] && [ "$output" = apply ] || { echo "$output"; return 1; }
  [ "$(grep -c "^ok	cmd${N}_ashigaru1/" "$plan")" -eq 2 ]
  chmod u+w "$PK.idx"
  : >"$PK.idx"
  python3 -B "$py" recheck --plan "$plan" --place "cmd${N}_ashigaru1" >"$BATS_TEST_TMPDIR/go" 2>"$BATS_TEST_TMPDIR/why"
  [ "$(tr '\0' ' ' <"$BATS_TEST_TMPDIR/go")" = "cmd${N}_ashigaru1/plain " ] || { cat "$BATS_TEST_TMPDIR/why"; return 1; }
  grep -q "cmd${N}_ashigaru1/later: .*reflog の指す物が読めぬ" "$BATS_TEST_TMPDIR/why"
}
