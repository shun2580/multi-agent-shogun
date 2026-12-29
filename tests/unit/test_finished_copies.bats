#!/usr/bin/env bats
# cmd_541: the git copies of finished work (work_gc.sh --finished, finished_copies.py, outcomes.py).
# Everything runs in a fake root under BATS_TEST_TMPDIR. Nothing here calls rm; BATS removes BATS_TEST_TMPDIR itself.
# The cmd numbers are made up and differ for every run.

setup_file() { export BATS_NO_PARALLELIZE_WITHIN_FILE=true; }

setup() {
  N="96$BATS_ROOT_PID"
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  R="$BATS_TEST_TMPDIR/root"
  W="$R/.work"
  export WORK_GC_ROOT="$R" FINISHED_COPIES_ROOT="$R" OUTCOMES_ROOT="$R" DONE_ROOT="$R"
  export WORK_GC_SESSIONS_DIR="$BATS_TEST_TMPDIR/sessions"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset WORK_GC_ARCHIVE_DIR WORK_GC_SCRIPT WORK_GC_TIMEOUT WORK_GC_STAMP WORK_GC_TODAY FINISHED_COPIES_LEDGER FINISHED_COPIES_PLACES FINISHED_COPIES_BUDGET FINISHED_COPIES_KEEP
  unset FINISHED_COPIES_LINE_FLOOR
  export NOTICE_CAP_SPARE="$BATS_TEST_TMPDIR/spare"
  mkdir -p "$R/scripts" "$R/config" "$R/queue/tasks" "$R/queue/reports" "$R/queue/archive/cmds" "$W" "$WORK_GC_SESSIONS_DIR"
  for f in work_gc.sh work_gc_boot.sh notice_cap.py finished_copies.py finished_copies_bare.py finished_copies_fix.py finished_copies_nohead.py outcomes.py task_gc.py done.sh; do cp "$REPO/scripts/$f" "$R/scripts/"; done
  printf '最終更新: 2026-01-01\n\n本文\n' >"$R/dashboard.md"
  printf 'commands:\n- id: cmd_%s\n  status: in_progress\n' "$N" >"$R/queue/shogun_to_karo.yaml"
  printf '# none\n' >"$R/config/finished_copies_keep.tsv"
  git -C "$R" init -q -b main
  git -C "$R" commit -q --allow-empty -m one
  MAIN=$(git -C "$R" rev-parse HEAD)
  git -C "$R" update-ref refs/remotes/origin/main "$MAIN"
  export FINISHED_COPIES_SEND="$BATS_TEST_TMPDIR/send"
  SENT="$BATS_TEST_TMPDIR/sent.log"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s"\n' "$SENT" >"$FINISHED_COPIES_SEND"
  chmod +x "$FINISHED_COPIES_SEND"
  # the notices to the lord go to a fake too: nothing here may reach the real ntfy
  export FINISHED_COPIES_NTFY="$BATS_TEST_TMPDIR/ntfy"
  LORD="$BATS_TEST_TMPDIR/lord.log"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s"\n' "$LORD" >"$FINISHED_COPIES_NTFY"
  chmod +x "$FINISHED_COPIES_NTFY"
  unset FINISHED_COPIES_SETTINGS FINISHED_COPIES_LOGDIR FINISHED_COPIES_DAILY
  flags on
  # a change time cannot be set on a fixture: the look is told that two days have passed
  export WORK_GC_NOW=$(($(date +%s) + 172800))
}

teardown() {
  chmod -R u+rwX "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

flags() { printf 'features:\n  finished_copies: %s\n' "$1" >"$R/config/settings.yaml"; }

# a git copy with a change that is not committed, a stash and no remote
mkcopy() {
  local d="$W/$1"
  mkdir -p "$d"
  git -C "$d" init -q -b main
  echo one >"$d/a.txt"
  git -C "$d" add a.txt
  git -C "$d" commit -q -m one
  echo two >"$d/a.txt"
  git -C "$d" stash -q
  echo three >"$d/a.txt"
  old "$d"
}
old() { find "$@" -exec touch -h -d '10 days ago' {} +; }

report() { # seat task [extra line]
  printf 'worker_id: %s\ntask_id: %s\nparent_cmd: cmd_%s\nstatus: done\n%s\n' "$1" "$2" "$N" "${3:-}" \
    >"$R/queue/reports/$1_report_$2.yaml"
}
verdict() { # seat task decision
  printf 'worker_id: gunshi\nparent_cmd: cmd_%s\nashigaru_worker_id: %s\nashigaru_task_id: %s\nqa_decision: %s\n' \
    "$N" "$1" "$2" "${3:-pass}" >"$R/queue/reports/gunshi_report_qc_$2.yaml"
}
row() { # task seat outcome evidence [cmd]
  python3 "$R/scripts/outcomes.py" add --cmd "cmd_${5:-$N}" --task "$1" --seat "$2" --outcome "$3" --evidence "$4" --by karo
}
# a finished task of a seat with a copy in its place: everything the rules ask for
finished() { # seat [task] [copy name]
  local t="${2:-subtask_$1}"
  mkcopy "cmd${N}_$1/${3:-tree}"
  report "$1" "$t"
  verdict "$1" "$t"
  row "$t" "$1" none "queue/reports/$1_report_$t.yaml"
}
task() { # seat status [task_id]
  printf 'task:\n  task_id: %s\n  parent_cmd: cmd_%s\n  status: %s\n' "${3:-subtask_$1}" "$N" "$2" >"$R/queue/tasks/$1.yaml"
}

gc() { bash "$R/scripts/work_gc.sh" --finished "$@"; }
log_of() { sed -n 's/^finished_copies: //p' <<<"$output" | tail -n 1; }
log_line() { grep -P -- "^$(printf '%s' "$1" | sed 's/[.]/\\./g')\t" "$(log_of)"; }
approve() { # list file [who]
  printf 'list: %s\nsha256: %s\nqa_decision: pass\nchecked_by: %s\n' "${1#"$R"/}" "$(sha256sum "$1" | cut -d' ' -f1)" "${2:-gunshi}" \
    >"$R/queue/reports/finished_copies_pass_$RANDOM$RANDOM.yaml"
}
list_and_approve() { run gc; [ "$status" -eq 0 ]; approve "$(log_of)"; }
has() { [ -e "$W/$1/a.txt" ]; }

@test "a finished copy goes even with changes, a stash and no remote - after the list is approved" {
  finished ashigaru1
  run gc
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  log_line "cmd${N}_ashigaru1/tree" | grep -q '消す予定'
  run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  grep -q '軍師の合格の記しが無い' "$SENT"
  approve "$(log_of)"
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
  log_line "cmd${N}_ashigaru1/tree" | grep -q '消した'
  grep -q 'df の使用' "$(log_of)"
}

@test "flag off and list remove nothing; off does not even look on the daily run" {
  finished ashigaru1
  list_and_approve
  flags list
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
  head -n 1 "$(log_of)" | grep -q 'mode=list'
  flags off
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ -z "$output" ]
}

@test "the daily run calls it: list under list, removal under on" {
  finished ashigaru1
  flags list
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  log_line "cmd${N}_ashigaru1/tree" | grep -q '消す予定'
  approve "$(log_of)"
  flags on
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "take one condition away and the copy stays" {
  finished ashigaru1
  # no verdict
  mkcopy "cmd${N}_ashigaru2/tree"; report ashigaru2 t2; row t2 ashigaru2 none queue/reports/ashigaru2_report_t2.yaml
  # pending
  mkcopy "cmd${N}_ashigaru3/tree"; report ashigaru3 t3; verdict ashigaru3 t3; row t3 ashigaru3 pending "not yet"
  # no row
  mkcopy "cmd${N}_ashigaru4/tree"; report ashigaru4 t4; verdict ashigaru4 t4
  # the seat works on the cmd
  finished ashigaru5; task ashigaru5 assigned t5new
  # one of two tasks of the seat has no row
  finished ashigaru6; report ashigaru6 t6b; verdict ashigaru6 t6b
  # nothing is known about this place
  mkcopy "cmd${N}_tools/tree"
  mkcopy "scratch/tree"
  # _keep
  finished ashigaru7; : >"$W/cmd${N}_ashigaru7/_keep"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
  for p in ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7 tools; do has "cmd${N}_$p/tree"; done
  has scratch/tree
  log_line "cmd${N}_ashigaru2/tree" | grep -q '点検が通っていない'
  log_line "cmd${N}_ashigaru3/tree" | grep -q 'これから入れる'
  log_line "cmd${N}_ashigaru4/tree" | grep -q '行き先の記録が無い'
  log_line "cmd${N}_ashigaru5/tree" | grep -q '作業中: 席がこの cmd の task で動いている'
  log_line "scratch/tree" | grep -q '判じられない'
  grep -q '判じられない [1-9]' "$(log_of)"
}

@test "a ledger row whose evidence does not hold keeps the copy" {
  finished ashigaru1 t1
  finished ashigaru2 t2
  finished ashigaru3 t3
  sed -i "s#\tt2\tashigaru2\tnone\t[^\t]*\t#\tt2\tashigaru2\trejected\tqueue/reports/gone.yaml\t#" "$R/queue/outcomes.tsv"
  git -C "$R" commit -q --allow-empty -m local
  sed -i "s#\tt3\tashigaru3\tnone\t[^\t]*\t#\tt3\tashigaru3\tmain\tshogun@$(git -C "$R" rev-parse HEAD)\t#" "$R/queue/outcomes.tsv"
  sed -i "s#\tt1\tashigaru1\tnone\t[^\t]*\t#\tt1\tashigaru1\tmain\tshogun@$MAIN\t#" "$R/queue/outcomes.tsv"
  list_and_approve
  run gc --apply
  ! has "cmd${N}_ashigaru1/tree" || false
  has "cmd${N}_ashigaru2/tree"
  has "cmd${N}_ashigaru3/tree"
}

@test "the gate: wrong hash, another writer, changed after the list, not in the list" {
  finished ashigaru1
  run gc
  list=$(log_of)
  approve "$list" karo
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
  approve "$list"
  echo x >>"$list"
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
  list_and_approve
  echo later >"$W/cmd${N}_ashigaru1/tree/new.txt"
  old "$W/cmd${N}_ashigaru1/tree/new.txt"
  finished ashigaru2
  sleep_until_next_second
  run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  has "cmd${N}_ashigaru2/tree"
  log_line "cmd${N}_ashigaru2/tree" | grep -q '合格の一覧に無い'
  log_line "cmd${N}_ashigaru1/tree" | grep -q '後に変わった'
}
sleep_until_next_second() { local s; s=$(date +%s); while [ "$(date +%s)" = "$s" ]; do read -r -t 0.2 <> <(:) || true; done; }

@test "a fresh change keeps the copy, also when only .git changed" {
  finished ashigaru1
  finished ashigaru2
  list_and_approve
  touch -d '+47 hours' "$W/cmd${N}_ashigaru1/tree/a.txt"
  touch -d '+47 hours' "$W/cmd${N}_ashigaru2/tree/.git/HEAD"
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
  has "cmd${N}_ashigaru2/tree"
}

@test "the 24 hours do not count the time of a pack shared by hardlink" {
  finished ashigaru1
  local c="$W/cmd${N}_ashigaru1/tree" o
  o=$(find "$c/.git/objects" -type f -print -quit)
  ln "$o" "$BATS_TEST_TMPDIR/shared_object"
  list_and_approve
  touch -d '+47 hours' "$BATS_TEST_TMPDIR/shared_object"
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
  log_line "cmd${N}_ashigaru1/tree" | grep -q '消した'
}

# a process that holds something of a place until let_go. It has no fixed life time that a busy machine could outrun
# (it gives up by itself after 5 minutes), and the test goes on only once it is in place.
holding() { # what the process does before it says it is there
  ( eval "$1" && : >"$BATS_TEST_TMPDIR/held" && for _ in $(seq 1 3000); do [ ! -e "$BATS_TEST_TMPDIR/release" ] && [ -d "$BATS_TEST_TMPDIR" ] || break; sleep 0.1; done ) >/dev/null 2>&1 3>&- &
  for _ in $(seq 1 600); do [ -e "$BATS_TEST_TMPDIR/held" ] && return 0; sleep 0.1; done
  return 1
}
let_go() { : >"$BATS_TEST_TMPDIR/release"; wait; }

@test "a copy a process stands in stays" {
  finished ashigaru1
  list_and_approve
  holding 'cd "$W/cmd${N}_ashigaru1/tree"'
  run gc --apply
  let_go
  has "cmd${N}_ashigaru1/tree"
  log_line "cmd${N}_ashigaru1/tree" | grep -q '使っている process'
}

@test "lent objects: kept while a borrower stays, both go when both are finished" {
  finished ashigaru1
  git clone -q --shared "$W/cmd${N}_ashigaru1/tree" "$W/cmd${N}_ashigaru2/borrow"
  old "$W/cmd${N}_ashigaru2"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '中身を借りている写し'
  report ashigaru2 t2; verdict ashigaru2 t2; row t2 ashigaru2 none queue/reports/ashigaru2_report_t2.yaml
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
  ! has "cmd${N}_ashigaru2/borrow" || false
}

@test "the sole source of an image stays, and without the list nothing goes" {
  finished ashigaru1
  finished ashigaru2
  list_and_approve
  printf 'cmd%s_ashigaru1/tree\tsole source\n' "$N" >"$R/config/finished_copies_keep.tsv"
  mv "$R/config/finished_copies_keep.tsv" "$BATS_TEST_TMPDIR/keep"
  run gc --apply
  has "cmd${N}_ashigaru2/tree"
  grep -q '残す一覧' "$SENT"
  mv "$BATS_TEST_TMPDIR/keep" "$R/config/finished_copies_keep.tsv"
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
  ! has "cmd${N}_ashigaru2/tree" || false
}

@test "evidence a report points at is moved first; a credential-like name is neither moved nor written" {
  finished ashigaru1
  d="$W/cmd${N}_ashigaru1"
  mkdir -p "$d/tree/out"
  echo proof >"$d/tree/out/run.log"
  echo other >"$d/tree/out/more.log"
  echo hidden >"$d/tree/.env"
  old "$d"
  want=$(sha256sum "$d/tree/out/run.log" | cut -d' ' -f1)
  report ashigaru1 subtask_ashigaru1 "  log: .work/cmd${N}_ashigaru1/tree/out/run.log:3 と tree/out/more.log、.work/cmd${N}_ashigaru1/tree/.env"
  list_and_approve
  [ ! -e "$d/_evidence" ]
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
  [ "$(sha256sum "$d/_evidence/tree/out/run.log" | cut -d' ' -f1)" = "$want" ]
  [ -f "$d/_evidence/tree/out/more.log" ]
  [ ! -e "$d/_evidence/tree/.env" ]
  ! grep -rq '\.env' "$(log_of)" "$d/_evidence/index.tsv" || false
}

@test "evidence that cannot be moved keeps the copy" {
  finished ashigaru1
  d="$W/cmd${N}_ashigaru1"
  echo proof >"$d/tree/run.log"
  old "$d"
  report ashigaru1 subtask_ashigaru1 "  log: .work/cmd${N}_ashigaru1/tree/run.log"
  list_and_approve
  : >"$d/_evidence"
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
}

@test "a closed cmd with a * row is taken as a whole; a later pending row holds it" {
  printf 'commands:\n- id: cmd_1\n  status: in_progress\n' >"$R/queue/shogun_to_karo.yaml"
  printf 'commands:\n- id: cmd_%s\n  status: done\n' "$N" >"$R/queue/archive/cmds/cmd_$N.yaml"
  mkcopy "cmd${N}_tools/tree"
  mkcopy "cmd${N}_gunshi/c"
  mkcopy "cmd${N}_ashigaru1/tree"
  run gc
  log_line "cmd${N}_tools/tree" | grep -q '判じられない'
  printf 'checked cmd_%s\n' "$N" >"$R/queue/reports/closed.md"
  row '*' - none queue/reports/closed.md
  row t9 ashigaru1 pending "one patch left"
  run gc
  log_line "cmd${N}_tools/tree" | grep -q 'これから入れる'
  row '*' - none queue/reports/closed.md
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_tools/tree" || false
  ! has "cmd${N}_gunshi/c" || false
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "a registered worktree goes by git worktree remove; one with changes only after they are moved" {
  finished ashigaru1 t1
  git -C "$R" worktree add -q --detach "$W/cmd${N}_ashigaru1/clean"
  git -C "$R" worktree add -q --detach "$W/cmd${N}_ashigaru1/dirty"
  echo x >"$W/cmd${N}_ashigaru1/dirty/untracked"
  old "$W/cmd${N}_ashigaru1" "$R/.git/worktrees"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd${N}_ashigaru1/clean" ]
  [ ! -e "$W/cmd${N}_ashigaru1/dirty" ]
  log_line "cmd${N}_ashigaru1/dirty" | grep -q 'git の強制の外し (force)'
  log_line "cmd${N}_ashigaru1/dirty" | grep -q '変更を移してから外す'
  log_line "cmd${N}_ashigaru1/clean" | grep -vq '(force)'
  grep -q '^+x$' "$(fix_of dirty)"/uncommitted_on_*.patch
}

@test "from the fourth run no approval is needed, unless one run is far larger than usual" {
  mkdir -p "$R/logs/finished_copies"
  printf 'a\tx\t1\t900000000000\nb\ty\t1\t1000\nc\tz\t1\t1000\n' >"$R/logs/finished_copies/state.tsv"
  finished ashigaru1
  export FINISHED_COPIES_LINE_FLOOR=10
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
  grep -q '線を超えた' "$SENT"
  export FINISHED_COPIES_LINE_FLOOR=1000000000
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "a removal that fails is reported, the others go, and the exit code is not 0" {
  finished ashigaru1
  finished ashigaru2
  mkdir -p "$W/cmd${N}_ashigaru1/tree/locked"
  echo x >"$W/cmd${N}_ashigaru1/tree/locked/f"
  old "$W/cmd${N}_ashigaru1"
  chmod a-w "$W/cmd${N}_ashigaru1/tree/locked"
  list_and_approve
  mkdir -p "$R/scripts"
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$status" -eq 0 ]
  [ -f "$W/cmd${N}_ashigaru1/tree/locked/f" ]
  ! has "cmd${N}_ashigaru2/tree" || false
  grep -q '片づけが失敗した' "$SENT"
  grep -q '片づけが失敗しました' "$LORD"
  grep -q 'work_gc 失敗(終わった写し' "$R/dashboard.md"
  [ ! -e "$R/logs/finished_copies/last_ok" ]
  # the lord is told once a day
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ "$(wc -l <"$LORD")" -eq 1 ]
}

@test "without the judging script nothing goes" {
  finished ashigaru1
  list_and_approve
  mv "$R/scripts/finished_copies.py" "$BATS_TEST_TMPDIR/fc.py"
  run gc --apply
  [ "$status" -eq 1 ]
  has "cmd${N}_ashigaru1/tree"
}

@test "outcomes: only checked rows are written, the later row wins" {
  printf 'x t1 t2 qc_1\n' >"$R/queue/reports/r.md"
  printf 'files_modified:\n  - .work/a/b.patch\n' >"$R/queue/reports/p.yaml"
  run row t1 ashigaru1 none queue/reports/p.yaml
  [ "$status" -eq 1 ]
  run row t1 ashigaru1 rejected queue/reports/missing.md
  [ "$status" -eq 1 ]
  run row t1 ashigaru1 main "shogun@0000000000000000000000000000000000000000"
  [ "$status" -eq 1 ]
  mkdir -p "$W/x"; printf 'x\n' >"$W/x/r.md"
  run row t1 ashigaru1 none .work/x/r.md
  [ "$status" -eq 1 ]
  [ ! -e "$R/queue/outcomes.tsv" ]
  row t1 ashigaru1 pending why
  row t1 ashigaru1 none queue/reports/r.md
  run python3 "$R/scripts/outcomes.py" get --cmd "cmd_$N" --task t1
  [[ "$output" == *$'\tnone\t'* ]]
  run python3 "$R/scripts/outcomes.py" check
  [ "$status" -eq 0 ]
}

@test "done.sh task says one line when there is no row, and still closes" {
  task ashigaru1 assigned t1
  run bash "$R/scripts/done.sh" task ashigaru1 t1
  [ "$status" -eq 0 ]
  [[ "$output" == *"成果の行き先が台帳に無い"* ]]
  task ashigaru2 assigned t2
  printf 'x t1 t2 qc_1\n' >"$R/queue/reports/r.md"
  row t2 ashigaru2 none queue/reports/r.md
  run bash "$R/scripts/done.sh" task ashigaru2 t2
  [[ "$output" != *"台帳に無い"* ]]
  flags off
  task ashigaru3 assigned t3
  run bash "$R/scripts/done.sh" task ashigaru3 t3
  [[ "$output" != *"台帳に無い"* ]]
}

@test "a * row does nothing while the cmd is open" {
  mkcopy "cmd${N}_tools/tree"
  printf 'checked cmd_%s\n' "$N" >"$R/queue/reports/closed.md"
  row '*' - none queue/reports/closed.md
  run gc
  log_line "cmd${N}_tools/tree" | grep -q '判じられない'
}

@test "the place of the reviewer waits while a report has no verdict" {
  mkcopy "cmd${N}_gunshi/c"
  row qc_1 gunshi none queue/reports/r.md 2>/dev/null || { printf 'x qc_1\n' >"$R/queue/reports/r.md"; row qc_1 gunshi none queue/reports/r.md; }
  run gc
  log_line "cmd${N}_gunshi/c" | grep -q '消す予定'
  report ashigaru1 t1
  run gc
  log_line "cmd${N}_gunshi/c" | grep -q '点検の途中'
}

@test "the daily run leaves the time it ended; 26 hours without it tells the lord once" {
  finished ashigaru1
  flags list
  run bash "$R/scripts/work_gc_boot.sh" --daily
  [ -s "$R/logs/finished_copies/last_ok" ]
  run python3 "$R/scripts/finished_copies.py" stale
  [ "$status" -eq 0 ]
  [ ! -e "$LORD" ]
  echo $(($(date +%s) - 27 * 3600)) >"$R/logs/finished_copies/last_ok"
  flags off
  run python3 "$R/scripts/finished_copies.py" stale
  [ ! -e "$LORD" ]
  flags on
  run python3 "$R/scripts/finished_copies.py" stale
  run python3 "$R/scripts/finished_copies.py" stale
  [ "$(grep -c '26 時間' "$LORD")" -eq 1 ]
}

@test "schedule-guard asks about the missed run at each look" {
  T="$BATS_TEST_TMPDIR/g"
  mkdir -p "$T/sd"
  printf '#!/usr/bin/env python3\nimport sys\nopen("%s", "a").write(" ".join(sys.argv[1:]) + "\\n")\n' "$T/calls" >"$T/fc"
  export SCHEDULE_DAILY_STATE="$T/sd" SCHEDULE_DAILY_FINISHED_COPIES="$T/fc" SCHEDULE_DAILY_TIMES=/bin/false \
    SCHEDULE_GUARD_NTFY=/bin/true SCHEDULE_DAILY_SETTINGS="$R/config/settings.yaml" SCHEDULE_DAILY_SESSION_ARCHIVE=/nonexistent
  run bash "$REPO/scripts/factory/schedule-guard" --check
  [ "$(cat "$T/calls")" = "stale" ]
}

# ── factory284 and the additions 11 to 16 ────────────────────────────────────
reapply() { # patch dir, HEAD -> the HEAD patch, then the uncommitted one, in an empty repo; prints the dir
  local x="$BATS_TEST_TMPDIR/re.$RANDOM"
  git init -q "$x"
  git -C "$x" apply --binary "$1"/commit_"${2:0:12}"_on_*.patch || return 1
  git -C "$x" apply --binary "$1/uncommitted_on_${2:0:12}.patch" || return 1
  printf '%s\n' "$x"
}

@test "none: what is only inside the copy is written out as patches first, and they give the same content back" {
  finished ashigaru1
  local c="$W/cmd${N}_ashigaru1/tree"
  echo new >"$c/untracked.sh"
  printf '*.log\n*.py\n' >"$c/.git/info/exclude"
  echo proposal >"$c/ignored_fix.py"
  echo noise >"$c/noise.log"
  echo "TOKEN=abc" >"$c/.env"
  old "$c"
  local head
  head=$(git -C "$c" rev-parse HEAD)
  list_and_approve
  log_line "cmd${N}_ashigaru1/tree" | grep -q '直しの案の patch'
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$c" ]
  local d="$W/cmd${N}_ashigaru1/_evidence/fix/tree" x
  x=$(reapply "$d" "$head")
  [ "$(cat "$x/a.txt")" = three ]
  [ "$(cat "$x/untracked.sh")" = new ]
  [ "$(cat "$x/ignored_fix.py")" = proposal ]
  [ ! -e "$x/noise.log" ]
  ! grep -rq 'TOKEN=abc' "$W/cmd${N}_ashigaru1/_evidence" || false
  # the stash is kept as its own patch
  grep -l 'two' "$d"/commit_*.patch
}

@test "main: what is only inside the copy is written out too; a copy with nothing of its own writes nothing" {
  mkcopy "cmd${N}_ashigaru1/tree"
  report ashigaru1 subtask_ashigaru1
  verdict ashigaru1 subtask_ashigaru1
  row subtask_ashigaru1 ashigaru1 main "shogun@$MAIN"
  list_and_approve
  run gc --apply
  ! has "cmd${N}_ashigaru1/tree" || false
  local d="$W/cmd${N}_ashigaru1/_evidence/fix/tree"
  grep -q three "$d"/*.patch
  # a clean clone of main has nothing to write out
  mkdir -p "$W/cmd${N}_ashigaru2"
  git clone -q "$R" "$W/cmd${N}_ashigaru2/clean"
  old "$W/cmd${N}_ashigaru2/clean"
  report ashigaru2 t2
  verdict ashigaru2 t2
  row t2 ashigaru2 main "shogun@$MAIN"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd${N}_ashigaru2/clean" ]
  [ ! -e "$W/cmd${N}_ashigaru2/_evidence" ]
}

@test "none: a copy whose own content cannot be seen whole stays (nested copy, too large, bare, broken)" {
  finished ashigaru1
  git init -q "$W/cmd${N}_ashigaru1/tree/inner"
  finished ashigaru2
  head -c 6000000 /dev/urandom >"$W/cmd${N}_ashigaru2/tree/big.bin"
  old "$W/cmd${N}_ashigaru1/tree" "$W/cmd${N}_ashigaru2/tree"
  finished ashigaru3
  git init -q --bare "$W/cmd${N}_ashigaru3/bare.git"
  git init -q "$W/cmd${N}_ashigaru3/broken"
  printf '%040d\n' 1 >"$W/cmd${N}_ashigaru3/broken/.git/refs/heads/lost"
  list_and_approve
  log_line "cmd${N}_ashigaru1/tree" | grep -q '直しの案を見切れない: 写しの中に別の写し'
  log_line "cmd${N}_ashigaru2/tree" | grep -q '直しの案を見切れない'
  log_line "cmd${N}_ashigaru3/bare.git" | grep -q 'git が中を読めない写し (bare)'
  log_line "cmd${N}_ashigaru3/broken" | grep -q 'git が中を読めない'
  grep -q 'git が中を読めない (bare) 1 個' "$(log_of)"
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
  has "cmd${N}_ashigaru2/tree"
  [ -d "$W/cmd${N}_ashigaru3/bare.git" ]
  [ -d "$W/cmd${N}_ashigaru3/broken/.git" ]
  ! has "cmd${N}_ashigaru3/tree" || false
}

@test "evidence that does not name the task keeps the copy" {
  mkcopy "cmd${N}_ashigaru1/tree"
  report ashigaru1 subtask_ashigaru1
  verdict ashigaru1 subtask_ashigaru1
  printf 'looked at something\n' >"$R/queue/reports/other.md"
  run row subtask_ashigaru1 ashigaru1 none queue/reports/other.md
  [ "$status" -eq 1 ]
  printf '2026-01-01\tcmd_%s\tsubtask_ashigaru1\tashigaru1\tnone\tqueue/reports/other.md\tkaro\n' "$N" >>"$R/queue/outcomes.tsv"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q 'task の番号'
}

@test "a seat still working on the same cmd: copies of its earlier tasks go, the current ones stay" {
  finished ashigaru1 subtask_old before
  finished ashigaru1 subtask_old named_now
  printf 'task:\n  task_id: subtask_now\n  parent_cmd: cmd_%s\n  status: assigned\n  timestamp: "%s"\n  description: use named_now again\n' \
    "$N" "$(date -d '+1 hour' +%Y-%m-%dT%H:%M:%S)" >"$R/queue/tasks/ashigaru1.yaml"
  list_and_approve
  log_line "cmd${N}_ashigaru1/before" | grep -q '消す予定'
  log_line "cmd${N}_ashigaru1/named_now" | grep -q '今の task の本文'
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/before" || false
  has "cmd${N}_ashigaru1/named_now"
}

@test "a seat still working: a copy changed after its current task began stays; so does all without a start time" {
  finished ashigaru1 subtask_old
  printf 'task:\n  task_id: subtask_now\n  parent_cmd: cmd_%s\n  status: assigned\n  timestamp: "%s"\n' \
    "$N" "$(date -d '-1 hour' +%Y-%m-%dT%H:%M:%S)" >"$R/queue/tasks/ashigaru1.yaml"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '後に変わった'
  task ashigaru1 assigned subtask_now
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '始まりの刻が読めぬ'
}

@test "the place map: a place-root copy goes when mapped, its referenced file is moved outside it first" {
  mkcopy "g${N}"
  mkcopy "h${N}"
  printf 'evidence\n' >"$W/g${N}/run.log"
  old "$W/g${N}"
  report ashigaru1 subtask_ashigaru1 "notes: looked in .work/g${N} and .work/g${N}/run.log"
  verdict ashigaru1 subtask_ashigaru1
  row subtask_ashigaru1 ashigaru1 none queue/reports/ashigaru1_report_subtask_ashigaru1.yaml
  printf 'g%s\tcmd_%s\tashigaru1\tqueue/reports/ashigaru1_report_subtask_ashigaru1.yaml\n' "$N" "$N" \
    >"$R/config/finished_copies_places.tsv"
  # a line whose evidence does not name the place, and a place that is itself a copy with no line at all
  mkcopy "j${N}"
  printf 'j%s\tcmd_%s\tashigaru1\tqueue/reports/gunshi_report_qc_subtask_ashigaru1.yaml\n' "$N" "$N" \
    >>"$R/config/finished_copies_places.tsv"
  finished ashigaru2
  mkcopy "cmd${N}_ashigaru3"
  report ashigaru3 subtask_ashigaru3
  verdict ashigaru3 subtask_ashigaru3
  row subtask_ashigaru3 ashigaru3 none queue/reports/ashigaru3_report_subtask_ashigaru3.yaml
  list_and_approve
  log_line "j${N}" | grep -q '対応の表の cmd か証しが確かめられない'
  log_line "cmd${N}_ashigaru3" | grep -q '置き場が写し'
  log_line "g${N}" | grep -q '消す予定'
  log_line "h${N}" | grep -q '対応の表にも無い\|置き場が写し'
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/g${N}" ]
  [ -e "$W/h${N}/a.txt" ]
  [ -e "$W/j${N}/a.txt" ]
  [ -e "$W/cmd${N}_ashigaru3/a.txt" ]
  [ "$(cat "$W/_evidence/g${N}/run.log")" = evidence ]
}

@test "out of time: nothing more is removed and the next run takes it up" {
  finished ashigaru1
  list_and_approve
  FINISHED_COPIES_BUDGET=0 run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  log_line "cmd${N}_ashigaru1/tree" | grep -q '時間切れ'
  list_and_approve
  run gc --apply
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "the list has its own time limit: what it could not look into stays for the next run" {
  finished ashigaru1
  FINISHED_COPIES_PLAN_BUDGET=0 run gc
  [ "$status" -eq 0 ]
  log_line "cmd${N}_ashigaru1/tree" | grep -q '時間切れ'
}

@test "the age cleanup leaves the moved evidence alone" {
  mkdir -p "$W/_evidence/g"
  echo e >"$W/_evidence/g/run.log"
  old "$W/_evidence"
  run bash "$R/scripts/work_gc.sh" --apply --days 1
  [ -f "$W/_evidence/g/run.log" ]
  grep -q '移した証拠の置き場' "$(sed -n 's/^tsv: //p' <<<"$output" | tail -n 1)"
}

@test "none: a branch the source repository holds is not written out again" {
  git -C "$R" checkout -q -b side
  git -C "$R" commit -q --allow-empty -m side
  git -C "$R" checkout -q main
  mkdir -p "$W/cmd${N}_ashigaru1"
  git clone -q -b side "$R" "$W/cmd${N}_ashigaru1/tree"
  old "$W/cmd${N}_ashigaru1/tree"
  report ashigaru1 subtask_ashigaru1
  verdict ashigaru1 subtask_ashigaru1
  row subtask_ashigaru1 ashigaru1 none queue/reports/ashigaru1_report_subtask_ashigaru1.yaml
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '消す予定'
  ! log_line "cmd${N}_ashigaru1/tree" | grep -q '直しの案' || false
}

@test "none: a changed subproject pointer is noted in the patch; a filled subproject dir keeps the copy" {
  finished ashigaru1
  local c="$W/cmd${N}_ashigaru1/tree"
  git -C "$c" update-index --add --cacheinfo "160000,$MAIN,sub"
  git -C "$c" commit -q -m link
  old "$c"
  finished ashigaru2
  local d="$W/cmd${N}_ashigaru2/tree"
  git -C "$d" update-index --add --cacheinfo "160000,$MAIN,sub"
  git -C "$d" commit -q -m link
  mkdir "$d/sub"
  echo x >"$d/sub/f"
  old "$d"
  list_and_approve
  log_line "cmd${N}_ashigaru2/tree" | grep -q '別の写し'
  run gc --apply
  [ ! -e "$c" ]
  [ -d "$d" ]
  grep -rq '^# subproject sub ' "$W/cmd${N}_ashigaru1/_evidence/fix"
}

@test "evidence outside the root is refused even when it names the task" {
  printf 'subtask_ashigaru1\n' >"$BATS_TEST_TMPDIR/outside.md"
  run row subtask_ashigaru1 ashigaru1 none "$BATS_TEST_TMPDIR/outside.md"
  [ "$status" -eq 1 ]
  [ ! -s "$R/queue/outcomes.tsv" ]
}

@test "none: content the patch cannot give back byte for byte keeps the copy" {
  finished ashigaru1
  local c="$W/cmd${N}_ashigaru1/tree"
  printf '*.dat text\n' >"$c/.gitattributes"
  printf 'a\r\nb\r\n' >"$c/x.dat"
  old "$c"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '当て直すと元と違う'
}

# ── what only the copy holds, and the guards (review qc_541bd) ───────────────
# a source repository with a whitelist .gitignore, like the real one
whitelist_root() {
  printf '*\n!.gitignore\n!scripts/\n!scripts/known.sh\n' >"$R/.gitignore"
  echo 'echo 1' >"$R/scripts/known.sh"
  git -C "$R" add .gitignore scripts/known.sh
  git -C "$R" commit -q -m known
  git -C "$R" update-ref refs/remotes/origin/main HEAD
}
clone_copy() { # seat name -> the path of a fresh clone of the source repository in the seat's place
  local d="$W/cmd${N}_$1/$2"
  mkdir -p "${d%/*}"
  git clone -q "$R" "$d"
  printf '%s\n' "$d"
}
inner_repo() { # dir: a repository with a commit that exists only there
  mkdir -p "$1"
  git -C "$1" init -q -b main
  echo 'only here' >"$1/x.sh"
  git -C "$1" add x.sh
  git -C "$1" commit -q -m 'only here'
}
fix_of() { printf '%s\n' "$W/cmd${N}_${2:-ashigaru1}/_evidence/fix/$1"; }
# applies one patch to a fresh clone of the source repository and prints the clone
on_source() {
  local x="$BATS_TEST_TMPDIR/src.$RANDOM$RANDOM"
  git clone -q "$R" "$x"
  git -C "$x" apply --binary "$1" || return 1
  printf '%s\n' "$x"
}

@test "none: new files git ignores come out in a patch, whatever directory they sit in" {
  whitelist_root
  finished ashigaru1
  a=$(clone_copy ashigaru1 a); printf '#!/bin/sh\necho fix\n' >"$a/scripts/new-tool"; chmod +x "$a/scripts/new-tool"
  b=$(clone_copy ashigaru1 b); mkdir -p "$b/.work/fix"; printf -- '--- a\n+++ b\n' >"$b/.work/fix/better.patch"
  f=$(clone_copy ashigaru1 f); mkdir -p "$f/config"; echo 'a: 1' >"$f/config/new.yaml"
  x=$(clone_copy ashigaru1 x); printf 'echo run\n' >"$x/run-me"; chmod +x "$x/run-me"
  s=$(clone_copy ashigaru1 s); printf '#!/bin/sh\n' >"$s/shebang-only"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$a" ] && [ ! -e "$b" ] && [ ! -e "$f" ] && [ ! -e "$x" ] && [ ! -e "$s" ]
  y=$(on_source "$(fix_of a)"/uncommitted_on_*.patch)
  [ -x "$y/scripts/new-tool" ]
  y=$(on_source "$(fix_of b)"/uncommitted_on_*.patch)
  [ -f "$y/.work/fix/better.patch" ]
  y=$(on_source "$(fix_of f)"/uncommitted_on_*.patch)
  [ "$(cat "$y/config/new.yaml")" = 'a: 1' ]
  y=$(on_source "$(fix_of x)"/uncommitted_on_*.patch)
  [ -x "$y/run-me" ]
  y=$(on_source "$(fix_of s)"/uncommitted_on_*.patch)
  [ -f "$y/shebang-only" ]
}

@test "none: another repository anywhere inside the copy keeps the copy" {
  finished ashigaru1
  d=$(clone_copy ashigaru1 d); inner_repo "$d/.work/inner"
  d2=$(clone_copy ashigaru1 d2); inner_repo "$d2/sub"
  d3=$(clone_copy ashigaru1 d3); mkdir -p "$d3/node_modules"; git init -q --bare "$d3/node_modules/b.git"
  d4=$(clone_copy ashigaru1 d4); mkdir -p "$d4/tmp/w"; printf 'gitdir: /nowhere\n' >"$d4/tmp/w/.git"
  d5=$(clone_copy ashigaru1 d5); echo 'a proposal' >"$d5/.git/idea.patch"
  d6=$(clone_copy ashigaru1 d6); mkdir -p "$d6/tmp/closed"; chmod 000 "$d6/tmp/closed"
  old "$W/cmd${N}_ashigaru1/tree" "$d" "$d2" "$d3" "$d4" "$d5"
  list_and_approve
  for c in d d2 d3 d4 d6; do log_line "cmd${N}_ashigaru1/$c" | grep -q '直しの案を見切れない'; done
  log_line "cmd${N}_ashigaru1/d5" | grep -q '.git の中に手で置いた file'
  run gc --apply
  chmod 755 "$d6/tmp/closed"
  for c in "$d" "$d2" "$d3" "$d4" "$d5" "$d6"; do [ -d "$c" ]; done
}

@test "none: what is not moved is listed by name; dependency dirs by count, credential-like names by count only" {
  finished ashigaru1
  local c="$W/cmd${N}_ashigaru1/tree"
  printf '*.log\nnode_modules/\n*.bin\n.env\n' >"$c/.git/info/exclude"
  echo noise >"$c/noise.log"
  echo data >"$c/blob.bin"
  mkdir -p "$c/node_modules/m"; echo js >"$c/node_modules/m/index.js"; echo js >"$c/node_modules/m/two.js"
  echo 'TOKEN=abc' >"$c/.env"
  chmod 000 "$c/.env"        # it is never opened
  old "$c/noise.log" "$c/blob.bin" "$c/node_modules" "$c/.git"
  list_and_approve
  log_line "cmd${N}_ashigaru1/tree" | grep -q '移さない物の一覧 1 枚'
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$c" ]
  local l="$(fix_of tree)/not_moved.txt"
  grep -q $'^file\tnoise.log$' "$l"
  grep -q $'^file\tblob.bin$' "$l"
  grep -q $'^dir\tnode_modules/\t2 files$' "$l"
  grep -q $'^credential-like names\t1 files$' "$l"
  run grep -rlE '\.env|TOKEN=abc' "$W/cmd${N}_ashigaru1/_evidence"
  [ "$status" -ne 0 ]
}

@test "none: what is only in the index comes out as its own patch" {
  whitelist_root
  finished ashigaru1
  e=$(clone_copy ashigaru1 e)
  echo 'echo 2' >"$e/scripts/known.sh"
  git -C "$e" add scripts/known.sh
  echo 'echo 1' >"$e/scripts/known.sh"
  old "$e"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$e" ]
  y=$(on_source "$(fix_of e)"/index_on_*.patch)
  [ "$(cat "$y/scripts/known.sh")" = 'echo 2' ]
}

# ── kept copies: parts, test output, removed files (subtask_541dx) ───────────
# the source repository gets a submodule at tests/h (a plain file and an executable)
part_root() {
  local lib="$BATS_TEST_TMPDIR/lib"
  git init -q -b main "$lib"
  echo 'load me' >"$lib/load.bash"
  mkdir "$lib/bin"; printf '#!/bin/sh\n' >"$lib/bin/run"; chmod +x "$lib/bin/run"
  git -C "$lib" add load.bash bin/run
  git -C "$lib" commit -q -m lib
  git -C "$R" -c protocol.file.allow=always submodule add -q "$lib" tests/h
  git -C "$R" commit -q -m part
  git -C "$R" update-ref refs/remotes/origin/main HEAD
}
part_copy() { # name -> a clone with the whole content of the part in place
  local d
  d=$(clone_copy ashigaru1 "$1")
  git -C "$R/tests/h" archive HEAD | tar -x -C "$d/tests/h"
  printf '%s\n' "$d"
}
many() { # dir count
  mkdir -p "$1"
  local i
  for ((i = 0; i < $2; i++)); do echo "$i" >"$1/f$i.sh"; done
}
list_of() { printf '%s\n' "$(fix_of "$1")/not_moved.txt"; }

@test "parts: a part dir that loses nothing lets the copy go, and the source's part stays as it was" {
  part_root
  finished ashigaru1
  whole=$(part_copy whole)
  some=$(clone_copy ashigaru1 some); echo 'load me' >"$some/tests/h/load.bash"
  ptr=$(part_copy ptr); printf 'gitdir: %s/.git/modules/tests/h\n' "$R" >"$ptr/tests/h/.git"
  link=$(clone_copy ashigaru1 link); rmdir "$link/tests/h"; ln -s "$R/tests/h" "$link/tests/h"
  old "$W/cmd${N}_ashigaru1"
  before=$(cd "$R/tests/h" && find . -type f ! -name .git | sort | xargs sha256sum)
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  for c in "$whole" "$some" "$ptr" "$link"; do [ ! -e "$c" ] || { echo "kept: $c"; false; }; done
  [ "$(cd "$R/tests/h" && find . -type f ! -name .git | sort | xargs sha256sum)" = "$before" ]
}

@test "parts: one byte, the mode, an extra file, an ignored file or another kind of entry keeps the copy" {
  part_root
  finished ashigaru1
  byte=$(part_copy byte); echo 'load mE' >"$byte/tests/h/load.bash"
  mode=$(part_copy mode); chmod +x "$mode/tests/h/load.bash"
  noexec=$(part_copy noexec); chmod -x "$noexec/tests/h/bin/run"
  extra=$(part_copy extra); echo mine >"$extra/tests/h/mine.sh"
  ign=$(part_copy ign); printf '*.log\n' >"$ign/.git/info/exclude"; echo n >"$ign/tests/h/bin/n.log"
  cred=$(part_copy cred); echo dummy >"$cred/tests/h/token.txt"
  repo=$(part_copy repo); git init -q "$repo/tests/h"
  fifo=$(part_copy fifo); mkfifo "$fifo/tests/h/pipe"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  for c in byte mode noexec extra ign cred repo fifo; do
    log_line "cmd${N}_ashigaru1/$c" | grep -q '直しの案を見切れない' || { echo "not kept: $c"; false; }
  done
  run gc --apply
  for c in "$byte" "$mode" "$noexec" "$extra" "$ign" "$cred" "$repo" "$fifo"; do [ -d "$c" ] || { echo "gone: $c"; false; }; done
}

@test "parts: a link or a .git file that leads elsewhere, a moved pointer or an unknown commit keeps the copy" {
  part_root
  finished ashigaru1
  cp -R "$R/tests/h" "$BATS_TEST_TMPDIR/same"
  out=$(clone_copy ashigaru1 out); rmdir "$out/tests/h"; ln -s "$BATS_TEST_TMPDIR/lib" "$out/tests/h"
  dangle=$(clone_copy ashigaru1 dangle); rmdir "$dangle/tests/h"; ln -s /nowhere "$dangle/tests/h"
  plain=$(clone_copy ashigaru1 plain); rmdir "$plain/tests/h"; echo 'a note' >"$plain/tests/h"
  elsewhere=$(part_copy elsewhere); printf 'gitdir: %s/.git\n' "$R" >"$elsewhere/tests/h/.git"
  more=$(part_copy more); printf 'gitdir: %s/.git/modules/tests/h\nnote\n' "$R" >"$more/tests/h/.git"
  up=$(part_copy up); mv "$up/tests" "$up/moved"; ln -s moved "$up/tests"
  staged=$(part_copy staged); git -C "$staged" update-index --cacheinfo "160000,$MAIN,tests/h"
  unknown=$(part_copy unknown)
  git -C "$unknown" update-index --cacheinfo "160000,$MAIN,tests/h"; git -C "$unknown" commit -q -m pointer
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  for c in out dangle plain elsewhere more up staged unknown; do
    log_line "cmd${N}_ashigaru1/$c" | grep -q '直しの案を見切れない' || { echo "not kept: $c"; false; }
  done
  run gc --apply
  for c in "$out" "$dangle" "$plain" "$elsewhere" "$more" "$up" "$staged" "$unknown"; do
    [ -d "$c" ] || { echo "gone: $c"; false; }
  done
}

@test "test output: files under the run dirs the tests make are listed by name, not moved and not counted" {
  whitelist_root
  finished ashigaru1
  t=$(clone_copy ashigaru1 t)
  many "$t/.work/setup_reviewer_test/run.AbC123" 505
  many "$t/.work/_tests/setup_key_boundary_test/run.zz99ZZ" 2
  many "$t/.work/cmd389s3_review_run/run.q1w2e3" 1
  echo 'a proposal' >"$t/.work/setup_reviewer_test/note.sh"
  old "$t"
  report ashigaru1 subtask_ashigaru1 "notes: .work/cmd${N}_ashigaru1/t/.work/setup_reviewer_test/run.AbC123/f7.sh"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$t" ]
  l=$(list_of t)
  [ "$(grep -c $'^test-output\t' "$l")" -eq 508 ]
  grep -q $'^test-output\t.work/_tests/setup_key_boundary_test/run.zz99ZZ/f1.sh$' "$l"
  # what is not a run dir of a test goes into the patch as before; the named file is moved first
  y=$(on_source "$(fix_of t)"/uncommitted_on_*.patch)
  [ -f "$y/.work/setup_reviewer_test/note.sh" ]
  [ ! -e "$y/.work/setup_reviewer_test/run.AbC123" ]
  [ "$(cat "$W/cmd${N}_ashigaru1/_evidence/t/.work/setup_reviewer_test/run.AbC123/f7.sh")" = 7 ]
}

@test "test output: a name or a place that only looks alike is counted as before" {
  whitelist_root
  finished ashigaru1
  a=$(clone_copy ashigaru1 a); many "$a/.work/setup_reviewer_test_mine/run.AbC123" 505
  b=$(clone_copy ashigaru1 b); many "$b/.work/setup_reviewer_test/mine" 505
  c=$(clone_copy ashigaru1 c); many "$c/sub/.work/setup_reviewer_test/run.AbC123" 505
  d=$(clone_copy ashigaru1 d); many "$d/.work/_tests/pr_size_test/run.AbC123" 505
  e=$(clone_copy ashigaru1 e); many "$e/.work/setup_reviewer_test/run.AbC1234" 505
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  for x in a b c d e; do log_line "cmd${N}_ashigaru1/$x" | grep -q '未コミットの file が多すぎる' || { echo "not kept: $x"; false; }; done
  run gc --apply
  for x in "$a" "$b" "$c" "$d" "$e"; do [ -d "$x" ]; done
}

# 510 tracked files in the source repository
wide_root() {
  many "$R/wide" 510
  echo dummy >"$R/wide/token.txt"
  mkdir -p "$R/wide/config" "$R/wide/secrets"
  echo dummy >"$R/wide/config/settings.yaml"
  echo dummy >"$R/wide/secrets/a.sh"
  git -C "$R" add -f wide
  git -C "$R" commit -q -m wide
  git -C "$R" update-ref refs/remotes/origin/main HEAD
}

@test "removed files: names go to the list and are not counted when HEAD is in the source repository" {
  wide_root
  finished ashigaru1
  mkdir -p "$W/cmd${N}_ashigaru1"
  git clone -q --no-checkout "$R" "$W/cmd${N}_ashigaru1/bare_tree"
  e=$(clone_copy ashigaru1 few); mv "$e/wide/f1.sh" "$BATS_TEST_TMPDIR/f1.sh"; echo changed >"$e/wide/f2.sh"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd${N}_ashigaru1/bare_tree" ]
  [ ! -e "$e" ]
  l=$(list_of bare_tree)
  [ "$(grep -c $'^deleted\t' "$l")" -eq 510 ]
  grep -q $'^credential-like names\t3 files$' "$l"
  run grep -rE 'token|settings\.yaml|secrets/' "$(fix_of bare_tree)"
  [ "$status" -ne 0 ]
  [ -z "$(ls "$(fix_of bare_tree)" | grep patch)" ]
  grep -q $'^deleted\twide/f1.sh$' "$(list_of few)"
  grep -q changed "$(fix_of few)"/uncommitted_on_*.patch
  ! grep -q 'wide/f1.sh' "$(fix_of few)"/uncommitted_on_*.patch || false
}

@test "removed files: with a HEAD the source repository does not hold they are counted and patched as before" {
  wide_root
  finished ashigaru1
  m=$(clone_copy ashigaru1 many)
  echo local >"$m/local.txt"; git -C "$m" add -f local.txt; git -C "$m" commit -q -m local
  f=$(clone_copy ashigaru1 few)
  echo local >"$f/local.txt"; git -C "$f" add -f local.txt; git -C "$f" commit -q -m local
  mv "$f/wide/f1.sh" "$BATS_TEST_TMPDIR/f1.sh"
  mv "$m/wide" "$BATS_TEST_TMPDIR/wide.moved"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  log_line "cmd${N}_ashigaru1/many" | grep -q '多すぎる'
  run gc --apply
  [ -d "$m" ]
  [ ! -e "$f" ]
  grep -q 'wide/f1.sh' "$(fix_of few)"/uncommitted_on_*.patch
}

@test "parts: a .git file deeper in the part keeps the copy" {
  part_root
  finished ashigaru1
  deep=$(part_copy deep); printf 'gitdir: %s/.git/modules/tests/h\n' "$R" >"$deep/tests/h/bin/.git"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  log_line "cmd${N}_ashigaru1/deep" | grep -q '直しの案を見切れない'
  run gc --apply
  [ -d "$deep" ]
}

@test "parts: a name that looks like a credential is never opened, so a part that holds one keeps the copy" {
  part_root
  local lib="$BATS_TEST_TMPDIR/lib"
  echo dummy >"$lib/token.txt"; git -C "$lib" add token.txt; git -C "$lib" commit -q -m name
  git -C "$R/tests/h" -c protocol.file.allow=always pull -q origin main
  git -C "$R" commit -q -am part2
  git -C "$R" update-ref refs/remotes/origin/main HEAD
  finished ashigaru1
  whole=$(part_copy whole)
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  log_line "cmd${N}_ashigaru1/whole" | grep -q '直しの案を見切れない'
  run gc --apply
  [ -d "$whole" ]
}

# asks the guard itself (end to end another check would also keep these copies)
safe_parts_of() {
  python3 -I -B -c 'import re, sys, tempfile
sys.path.insert(0, sys.argv[1] + "/scripts")
import finished_copies_fix as f
with tempfile.TemporaryDirectory() as tmp:
    print(sorted(f.Repo(sys.argv[2], tmp, [sys.argv[1]], re.compile("token|secret")).safe_parts([sys.argv[1]])))' "$R" "$1"
}

@test "parts: a part reached through a linked dir is never passed, inside or outside the copy" {
  part_root
  finished ashigaru1
  whole=$(part_copy whole)
  in_copy=$(part_copy in_copy); mv "$in_copy/tests" "$in_copy/moved"; ln -s moved "$in_copy/tests"
  away=$(part_copy away); mv "$away/tests" "$BATS_TEST_TMPDIR/elsewhere"; ln -s "$BATS_TEST_TMPDIR/elsewhere" "$away/tests"
  [ "$(safe_parts_of "$whole")" = "['tests/h']" ]
  [ "$(safe_parts_of "$in_copy")" = "[]" ]
  [ "$(safe_parts_of "$away")" = "[]" ]
}

@test "parts: a pointer into the copy where nothing is lets the copy go" {
  part_root
  finished ashigaru1
  d=$(part_copy d); echo 'gitdir: ../../.git/modules/tests/h' >"$d/tests/h/.git"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$d" ]
}

@test "parts: a pointer keeps the copy when something is there, it leads out of the copy, or it has two lines" {
  part_root
  finished ashigaru1
  there=$(part_copy there); echo 'gitdir: ../../note' >"$there/tests/h/.git"; echo 'a note' >"$there/note"
  outside=$(part_copy outside); echo "gitdir: $BATS_TEST_TMPDIR/nothing" >"$outside/tests/h/.git"
  two=$(part_copy two); printf 'gitdir: ../../none\nmore\n' >"$two/tests/h/.git"
  via=$(part_copy via); ln -s "$BATS_TEST_TMPDIR" "$via/away"; echo 'gitdir: ../../away/nothing' >"$via/tests/h/.git"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  for c in there outside two via; do
    log_line "cmd${N}_ashigaru1/$c" | grep -q '直しの案を見切れない' || { echo "not kept: $c"; false; }
  done
  run gc --apply
  for c in "$there" "$outside" "$two" "$via"; do [ -d "$c" ] || { echo "gone: $c"; false; }; done
}

@test "parts: a copy that has git data of its own for parts is never passed" {
  part_root
  finished ashigaru1
  own=$(part_copy own); mkdir -p "$own/.git/modules/tests/h"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  log_line "cmd${N}_ashigaru1/own" | grep -q '直しの案を見切れない'
  run gc --apply
  [ -d "$own" ]
}

@test "test output: .patch and .diff in a run dir are still moved; a credential-like name is only counted" {
  finished ashigaru1
  # one clone sees the files as untracked, the other as ignored
  plain=$(clone_copy ashigaru1 plain)
  whitelist_root
  white=$(clone_copy ashigaru1 white)
  for c in "$plain" "$white"; do
    r="$c/.work/setup_reviewer_test/run.AbC123"
    mkdir -p "$r"
    printf -- '--- a\n+++ b\n' >"$r/better.patch"; printf -- '--- c\n+++ d\n' >"$r/other.diff"
    echo dummy >"$r/token.txt"; echo dummy >"$r/settings.yaml"; echo out >"$r/out.sh"
  done
  old "$plain" "$white"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  for name in plain white; do
    [ ! -e "$W/cmd${N}_ashigaru1/$name" ]
    y=$(on_source "$(fix_of "$name")"/uncommitted_on_*.patch)
    [ -f "$y/.work/setup_reviewer_test/run.AbC123/better.patch" ]
    [ -f "$y/.work/setup_reviewer_test/run.AbC123/other.diff" ]
    l=$(list_of "$name")
    [ "$(grep -c $'^test-output\t' "$l")" -eq 1 ]
    grep -q $'^credential-like names\t2 files$' "$l"
    run grep -rE 'token|settings\.yaml' "$(fix_of "$name")"
    [ "$status" -ne 0 ]
  done
}

@test "none: content only a stash, an earlier commit or the reflog holds comes out too, with the messages" {
  finished ashigaru1
  local c="$W/cmd${N}_ashigaru1/tree"
  echo 'only in the stash' >"$c/stash_only.sh"
  git -C "$c" stash -q -u
  echo 'added then removed' >"$c/mid.sh"; git -C "$c" add mid.sh; git -C "$c" commit -q -m 'add mid'
  git -C "$c" rm -q mid.sh; git -C "$c" commit -q -m 'drop mid'
  git -C "$c" checkout -q -b side
  echo 'branch deleted' >"$c/gone.sh"; git -C "$c" add gone.sh; git -C "$c" commit -q -m 'a message that matters'
  git -C "$c" checkout -q main
  git -C "$c" branch -q -D side
  git -C "$c" tag -a -m 'note on the tag' t1
  old "$c"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$c" ]
  local d; d=$(fix_of tree)
  grep -q '^+only in the stash$' "$d"/*.patch
  grep -q '^+added then removed$' "$d"/*.patch
  grep -q '^+branch deleted$' "$d"/*.patch
  grep -q 'a message that matters' "$d/commits.txt"
  grep -q 'note on the tag' "$d/commits.txt"
}

@test "none, registered worktree: the shared stash is left alone, a commit only its HEAD log holds comes out" {
  echo one >"$R/f"; git -C "$R" add f; git -C "$R" commit -q -m f
  git -C "$R" update-ref refs/remotes/origin/main HEAD
  echo s1 >"$R/f"; git -C "$R" stash -q
  echo s2 >"$R/f"; git -C "$R" stash -q
  finished ashigaru1
  local plain="$W/cmd${N}_ashigaru1/plain" mine="$W/cmd${N}_ashigaru1/mine"
  git -C "$R" worktree add -q --detach "$plain"
  git -C "$R" worktree add -q --detach "$mine"
  echo 'left behind' >"$mine/left.sh"; git -C "$mine" add left.sh; git -C "$mine" commit -q -m left
  git -C "$mine" checkout -q --detach HEAD~1
  old "$W/cmd${N}_ashigaru1" "$R/.git/worktrees"
  list_and_approve
  run log_line "cmd${N}_ashigaru1/plain"
  [[ "$output" == *消す予定* ]]
  [[ "$output" != *直しの案* ]]
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$plain" ] && [ ! -e "$mine" ]
  [ ! -e "$(fix_of plain)" ]
  grep -q '^+left behind$' "$(fix_of mine)"/*.patch
  [ "$(git -C "$R" stash list | wc -l)" -eq 2 ]
}

# the names of evidence come from task_gc.py refs: these hold when that side changes
evidence_run() { # the line a report of the seat carries
  report ashigaru1 subtask_ashigaru1 "  log: $1"
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$h" ]
}

@test "evidence: a path with .work/ twice, from the root or from the name of the copy, is moved" {
  finished ashigaru1
  h=$(clone_copy ashigaru1 h); mkdir -p "$h/.work/res"; echo p1 >"$h/.work/res/out.txt"; echo p2 >"$h/res.txt"
  echo p4 >"$h/.work/res/mine.txt"
  evidence_run ".work/cmd${N}_ashigaru1/h/.work/res/out.txt と .work/cmd${N}_ashigaru1/h/res.txt と h/.work/res/mine.txt"
  local e="$W/cmd${N}_ashigaru1/_evidence/h"
  [ "$(cat "$e/res.txt")" = p2 ]
  [ "$(cat "$e/.work/res/out.txt")" = p1 ]
  [ "$(cat "$e/.work/res/mine.txt")" = p4 ]
}

@test "evidence: files named with braces are moved" {
  finished ashigaru1
  h=$(clone_copy ashigaru1 h); mkdir -p "$h/res"; echo p1 >"$h/res/a.txt"; echo p2 >"$h/res/b.txt"
  evidence_run ".work/cmd${N}_ashigaru1/h/res/{a,b}.txt"
  local e="$W/cmd${N}_ashigaru1/_evidence/h"
  [ "$(cat "$e/res/a.txt")" = p1 ]
  [ "$(cat "$e/res/b.txt")" = p2 ]
}

@test "evidence: a star that matches more than 500 files moves them all" {
  finished ashigaru1
  h=$(clone_copy ashigaru1 h); mkdir -p "$h/many"
  echo '*.log' >"$h/.git/info/exclude"
  for i in $(seq 1 520); do echo "$i" >"$h/many/$i.log"; done
  evidence_run ".work/cmd${N}_ashigaru1/h/many/*.log"
  [ "$(find "$W/cmd${N}_ashigaru1/_evidence/h/many" -type f -name '*.log' | wc -l)" -eq 520 ]
}

@test "evidence: when a record cannot be read, nothing goes" {
  finished ashigaru1
  list_and_approve
  printf 'x\n' >"$R/queue/reports/closed_note.md"
  chmod 000 "$R/queue/reports/closed_note.md"
  run gc --apply
  chmod 644 "$R/queue/reports/closed_note.md"
  [ "$status" -eq 1 ]
  has "cmd${N}_ashigaru1/tree"
}

@test "evidence: the names are gathered once in a run, not once for each place" {
  finished ashigaru1
  finished ashigaru2
  cat >>"$R/scripts/task_gc.py" <<'EOF'


_counted_named = named


def named():
    with open(os.environ['NAMED_CALLS'], 'a') as f:
        f.write('x')
    return _counted_named()
EOF
  export NAMED_CALLS="$BATS_TEST_TMPDIR/named.calls"
  list_and_approve
  [ "$(cat "$NAMED_CALLS")" = x ]
  : >"$NAMED_CALLS"
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd${N}_ashigaru1/tree" ]
  [ ! -e "$W/cmd${N}_ashigaru2/tree" ]
  [ "$(cat "$NAMED_CALLS")" = x ]
  [ -z "$(find "$R/logs/finished_copies" -name '.plan.*')" ]
}

# the judging script behind a shim: a command runs right before or right after the look before the removal
shim() {
  mv "$R/scripts/finished_copies.py" "$R/scripts/finished_copies_real.py"
  cat >"$R/scripts/finished_copies.py" <<'EOF'
import os, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
if sys.argv[1] == 'recheck' and os.environ.get('SHIM_BEFORE'):
    subprocess.run(['bash', '-c', os.environ['SHIM_BEFORE']], stdout=subprocess.DEVNULL, check=True)
rc = subprocess.run([sys.executable, '-I', '-B', os.path.join(here, 'finished_copies_real.py')] + sys.argv[1:]).returncode
if sys.argv[1] == 'recheck' and os.environ.get('SHIM_AFTER'):
    subprocess.run(['bash', '-c', os.environ['SHIM_AFTER']], stdout=subprocess.DEVNULL, check=True)
sys.exit(rc)
EOF
}

@test "guard: a copy that changes after the last look of the records is still looked at before the removal" {
  finished ashigaru1
  shim
  list_and_approve
  sleep_until_next_second
  SHIM_AFTER="echo late >'$W/cmd${N}_ashigaru1/tree/late.txt'" run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  log_line "cmd${N}_ashigaru1/tree" | grep -q '後に変わった'
}

@test "guard: the flag turned off between the list and the removal stops the removal" {
  finished ashigaru1
  shim
  list_and_approve
  SHIM_BEFORE="printf 'features:\n  finished_copies: list\n' >'$R/config/settings.yaml'" run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  log_line "cmd${N}_ashigaru1/tree" | grep -q '直前の見直し'
}

@test "guard: an approval is used only once" {
  finished ashigaru1
  finished ashigaru2
  list_and_approve
  printf 'cmd%s_ashigaru2/tree\tfor now\n' "$N" >"$R/config/finished_copies_keep.tsv"
  run gc --apply
  [ ! -e "$W/cmd${N}_ashigaru1/tree" ]
  has "cmd${N}_ashigaru2/tree"
  printf '# none\n' >"$R/config/finished_copies_keep.tsv"
  run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru2/tree"
  grep -q '軍師の合格の記しが無い' "$SENT"
}

@test "guard: a copy that lends to a worktree outside it stays" {
  finished ashigaru1
  git -C "$W/cmd${N}_ashigaru1/tree" worktree add -q --detach "$BATS_TEST_TMPDIR/outside_wt"
  old "$W/cmd${N}_ashigaru1/tree"
  list_and_approve
  log_line "cmd${N}_ashigaru1/tree" | grep -q '外の worktree に中身を貸している'
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
}

@test "guard: a line of the keep list that points inside a copy keeps the whole copy" {
  finished ashigaru1
  printf 'cmd%s_ashigaru1/tree/sub/data\timage source\n' "$N" >"$R/config/finished_copies_keep.tsv"
  list_and_approve
  log_line "cmd${N}_ashigaru1/tree" | grep -q '残す一覧に当たる'
  run gc --apply
  has "cmd${N}_ashigaru1/tree"
}

# two seats hold the same task number: each row is looked up by seat, cmd and task
both() { # task
  local s
  for s in ashigaru1 ashigaru2; do
    mkcopy "cmd${N}_$s/tree"
    report "$s" "$1"
    verdict "$s" "$1"
    mv "$R/queue/reports/gunshi_report_qc_$1.yaml" "$R/queue/reports/gunshi_report_qc_$1_$s.yaml"
  done
  printf 'x %s\n' "$1" >"$R/queue/reports/r.md"
}

@test "a row of another seat with the same task number hides nothing: the pending copy stays" {
  both t1
  row t1 ashigaru1 pending "not yet"
  row t1 ashigaru2 main "shogun@$MAIN"
  list_and_approve
  log_line "cmd${N}_ashigaru1/tree" | grep -q 'これから入れる'
  run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  ! has "cmd${N}_ashigaru2/tree" || false
  run python3 "$R/scripts/outcomes.py" get --cmd "cmd_$N" --task t1
  [[ "$output" == *$'\tashigaru1\tpending\t'* ]]
  [[ "$output" == *$'\tashigaru2\tmain\t'* ]]
}

@test "ledger rows of one seat, cmd and task: pending then main goes; main then none or pending keeps" {
  local n
  for n in 1 2 3; do finished "ashigaru$n" "t$n" tree; done
  printf 'x t1 t2 t3\n' >"$R/queue/reports/r.md"
  : >"$R/queue/outcomes.tsv"
  row t1 ashigaru1 pending "not yet"
  row t1 ashigaru1 main "shogun@$MAIN"
  row t2 ashigaru2 main "shogun@$MAIN"
  row t2 ashigaru2 none queue/reports/r.md
  row t3 ashigaru3 main "shogun@$MAIN"
  row t3 ashigaru3 pending "one more"
  list_and_approve
  log_line "cmd${N}_ashigaru2/tree" | grep -q '台帳の行が食い違う (ashigaru2 cmd_'
  log_line "cmd${N}_ashigaru2/tree" | grep -q 't2: main→none'
  log_line "cmd${N}_ashigaru3/tree" | grep -q 't3: main→pending'
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
  has "cmd${N}_ashigaru2/tree"
  has "cmd${N}_ashigaru3/tree"
}

@test "a pending row without a seat keeps the copies of every seat with that number" {
  both t1
  row t1 ashigaru1 main "shogun@$MAIN"
  row t1 ashigaru2 main "shogun@$MAIN"
  row t1 - pending "whose is it"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '席の名の無い pending'
  log_line "cmd${N}_ashigaru2/tree" | grep -q '席の名の無い pending'
}

@test "a * row: a pending row hidden by another seat's later row holds it, and so do * rows that disagree" {
  printf 'commands:\n- id: cmd_1\n  status: in_progress\n' >"$R/queue/shogun_to_karo.yaml"
  printf 'commands:\n- id: cmd_%s\n  status: done\n' "$N" >"$R/queue/archive/cmds/cmd_$N.yaml"
  mkcopy "cmd${N}_tools/tree"
  printf 'checked cmd_%s t9\n' "$N" >"$R/queue/reports/closed.md"
  row '*' - none queue/reports/closed.md
  row t9 ashigaru1 pending "one patch left"
  row t9 ashigaru2 none queue/reports/closed.md
  run gc
  log_line "cmd${N}_tools/tree" | grep -q 'これから入れる'
  row '*' - none queue/reports/closed.md
  run gc
  log_line "cmd${N}_tools/tree" | grep -q '消す予定'
  row '*' - rejected queue/reports/closed.md
  run gc
  log_line "cmd${N}_tools/tree" | grep -q '食い違う'
}

@test "done.sh task: a row of another seat with the same number is not this seat's row" {
  task ashigaru1 assigned t1
  printf 'x t1\n' >"$R/queue/reports/r.md"
  row t1 ashigaru2 none queue/reports/r.md
  run bash "$R/scripts/done.sh" task ashigaru1 t1
  [ "$status" -eq 0 ]
  [[ "$output" == *"成果の行き先が台帳に無い"* ]]
  [[ "$output" == *"--seat ashigaru1 "* ]]
}

# a seat under a redo still uses the copy of the version under repair
redoing() { # seat task redo_of [status]
  printf 'task:\n  task_id: %s\n  parent_cmd: cmd_%s\n  redo_of: %s\n  status: %s\n  timestamp: "%s"\n' \
    "$2" "$N" "$3" "${4:-assigned}" "$(date -d '+1 hour' +%Y-%m-%dT%H:%M:%S)" >"$R/queue/tasks/$1.yaml"
}

@test "redo in progress: the copy of the version under repair stays, whatever the earlier rows say" {
  finished ashigaru1 subtask_a olda
  mkcopy "cmd${N}_ashigaru1/work_b"; report ashigaru1 subtask_b; verdict ashigaru1 subtask_b fail
  redoing ashigaru1 subtask_b2 subtask_b
  finished ashigaru2 subtask_c olda
  row subtask_c ashigaru2 none queue/reports/ashigaru2_report_subtask_c.yaml
  mkcopy "cmd${N}_ashigaru2/work_d"; report ashigaru2 subtask_d; verdict ashigaru2 subtask_d fail
  redoing ashigaru2 subtask_d2 subtask_d
  sed -i 's/redo_of: subtask_d$/redo_of:/' "$R/queue/tasks/ashigaru2.yaml"
  run gc
  log_line "cmd${N}_ashigaru1/work_b" | grep -q '直し中の task'
  log_line "cmd${N}_ashigaru2/work_d" | grep -q '欄が読めぬ'
  approve "$(log_of)"
  run gc --apply
  has "cmd${N}_ashigaru1/work_b"
  has "cmd${N}_ashigaru1/olda"
  has "cmd${N}_ashigaru2/work_d"
}

@test "redo done and passed, seat no longer on it: the failed version may go" {
  mkcopy "cmd${N}_ashigaru1/work_b"; report ashigaru1 subtask_b; verdict ashigaru1 subtask_b fail
  report ashigaru1 subtask_b2 "redo_of: subtask_b"; verdict ashigaru1 subtask_b2
  row subtask_b2 ashigaru1 main "shogun@$MAIN"
  run gc
  log_line "cmd${N}_ashigaru1/work_b" | grep -q '消す予定'
}

@test "cmd_541: a task file of another seat that does not open as YAML: no finished copy goes, and the run fails" {
  finished ashigaru1
  printf 'task:\n  description: "cut off\n' >"$R/queue/tasks/karo.yaml"
  run gc --apply
  [ "$status" -eq 1 ]
  [ -d "$W/cmd${N}_ashigaru1/tree" ]
  grep -qF 'queue/tasks/karo.yaml(YAML として開けない)' "$R"/logs/work_gc/*.tsv
}

@test "a task file of the seat with fields missing keeps the copy" {
  finished ashigaru1
  printf 'task:\n  description: cut off\n' >"$R/queue/tasks/ashigaru1.yaml"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '欄が欠けている'
  printf 'task:\n  status: idle\n' >"$R/queue/tasks/ashigaru1.yaml"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '消す予定'
}

@test "a record written between the list and the removal names the place: it waits for the next run" {
  finished ashigaru1
  finished ashigaru2
  list_and_approve
  # the report appears after the plan, before the recheck of its place
  python3 -I - "$R/scripts/finished_copies.py" "$R" "$N" <<'PY'
import sys
p, r, n = sys.argv[1:]
s = open(p, encoding='utf-8').read()
old = "    head, rows = read_plan(o.plan)\n    if head.get('mode') != 'apply'"
assert s.count(old) == 1
late = "    open('%s/queue/reports/late.md', 'w').write('proof .work/cmd%s_ashigaru2/tree/a.txt')\n" % (r, n)
open(p, 'w', encoding='utf-8').write(s.replace(old, late + old))
PY
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
  has "cmd${N}_ashigaru2/tree"
}

# supersedes is a bare number: two seats can hold the same one (the same functions task_gc.py uses)
@test "supersedes of another seat's task with the same number does not drop this seat's need of a row" {
  finished ashigaru1 subtask_ok
  report ashigaru1 subtask_dup
  verdict ashigaru1 subtask_dup
  report ashigaru2 subtask_dup
  printf 'worker_id: gunshi\nashigaru_worker_id: ashigaru2\nsupersedes: [subtask_dup]\n' >"$R/queue/reports/gunshi_report_sup.yaml"
  run gc
  [ "$status" -eq 0 ]
  log_line "cmd${N}_ashigaru1/tree" | grep -q '行き先の記録が無い (subtask_dup)'
  printf 'worker_id: gunshi\nashigaru_worker_id: ashigaru1\nsupersedes: [subtask_dup]\n' >"$R/queue/reports/gunshi_report_sup.yaml"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '消す予定'
}

@test "supersedes of the reviewer's own current task is still read" {
  mkcopy "cmd${N}_gunshi/c"
  printf 'x qc_1\n' >"$R/queue/reports/r.md"
  row qc_1 gunshi none queue/reports/r.md
  task gunshi done qc_x
  run gc
  log_line "cmd${N}_gunshi/c" | grep -q '行き先の記録が無い (qc_x)'
  printf 'worker_id: gunshi\nsupersedes: [qc_x]\n' >"$R/queue/reports/gunshi_report_sup.yaml"
  run gc
  log_line "cmd${N}_gunshi/c" | grep -q '消す予定'
}

# ── whole exports with a part's .git that leads nowhere (subtask_541hx) ──
# the source repository: a part at tests/h and more files than one patch takes
big_root() {
  part_root
  many "$R/many" 501
  git -C "$R" add many
  git -C "$R" commit -q -m many
  git -C "$R" update-ref refs/remotes/origin/main HEAD
}
# the source's HEAD written out with the part's files and its one line .git, then `git init` and one commit
exported() { # name -> the path (not committed yet)
  local d="$W/cmd${N}_ashigaru1/$1"
  mkdir -p "$d"
  git -C "$R" archive HEAD | tar -x -C "$d"
  git -C "$R/tests/h" archive HEAD | tar -x -C "$d/tests/h"
  printf 'gitdir: ../../.git/modules/tests/h\n' >"$d/tests/h/.git"
  git -C "$d" init -q -b main
  printf '%s\n' "$d"
}
one_commit() { git -C "$1" add -A && git -C "$1" commit -q -m base && old "$1"; }

@test "export: a whole export with a dead part pointer goes, its changes as a patch on a near commit" {
  big_root
  finished ashigaru1
  e=$(exported e); echo 'echo new' >"$e/new.sh"; one_commit "$e"
  echo 'echo later' >"$e/later.sh"; old "$e"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$e" ]
  y=$(on_source "$(fix_of e)"/commit_*_on_"$(git -C "$R" rev-parse --short=12 HEAD)".patch)
  [ "$(cat "$y/new.sh")" = 'echo new' ]
  grep -q 'later.sh' "$(fix_of e)"/uncommitted_on_*.patch
}

@test "export: a live pointer, a part the source does not hold or a part path turned into a link keeps it" {
  big_root
  finished ashigaru1
  # the pointer is turned after the commit: before it, git would record the dir as a part
  live=$(exported live); one_commit "$live"; printf 'gitdir: %s/.git/modules/tests/h\n' "$R" >"$live/tests/h/.git"; old "$live"
  here=$(exported here); mkdir -p "$here/.git/modules/tests/h"; one_commit "$here"
  byte=$(exported byte); echo 'load me ' >"$byte/tests/h/load.bash"; one_commit "$byte"
  more=$(exported more); echo mine >"$more/tests/h/mine"; one_commit "$more"
  off=$(exported off); mv "$off/tests/h/.git" "$off/tests/.git"; one_commit "$off"
  link=$(exported link); mv "$link/tests/h" "$BATS_TEST_TMPDIR/moved"; ln -s "$R/tests/h" "$link/tests/h"; one_commit "$link"
  list_and_approve
  for c in live byte more off; do log_line "cmd${N}_ashigaru1/$c" | grep -q '別の写しが在る'; done
  log_line "cmd${N}_ashigaru1/here" | grep -qF '.git/modules に部品の git の中身が在る'
  log_line "cmd${N}_ashigaru1/link" | grep -q '部品の路が file か link に替わっている'
  run gc --apply
  for c in "$live" "$here" "$byte" "$more" "$off" "$link"; do [ -d "$c" ]; done
}

# ── a near base must not drop what the work tree still holds (subtask_541hx2) ──
# the source also tracks a file it ignores: `git add` in an export leaves it out of the commit
ignored_root() {
  big_root
  echo result.txt >>"$R/.gitignore"
  echo measured >"$R/result.txt"
  git -C "$R" add .gitignore
  git -C "$R" add -f result.txt
  git -C "$R" commit -q -m tracked-and-ignored
  git -C "$R" update-ref refs/remotes/origin/main HEAD
}

@test "export: a file the source tracks and ignores keeps the export only when it differs from the near commit" {
  ignored_root
  finished ashigaru1
  same=$(exported same); one_commit "$same"
  # one byte more, a line end that git's conversion would fold: the bytes on disk are what is compared
  text=$(exported text); printf 'measured\r\n' >"$text/result.txt"; one_commit "$text"
  bit=$(exported bit); chmod +x "$bit/result.txt"; one_commit "$bit"
  turned=$(exported turned); ln -sfn many/f0.sh "$turned/result.txt"; one_commit "$turned"
  [ -z "$(git -C "$same" ls-files result.txt)" ]
  list_and_approve
  for c in text bit turned; do log_line "cmd${N}_ashigaru1/$c" | grep -q 'commit に無いまま作業の木に在る'; done
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$same" ]
  printf 'measured\r\n' | cmp - "$text/result.txt"
  [ -d "$bit" ] && [ -d "$turned" ]
}

@test "export: a tracked and ignored file with a credential-like name keeps the export though it is the same" {
  big_root
  # a made-up value under a name the rules never open: it cannot be compared, so the export stays
  echo token.txt >>"$R/.gitignore"
  echo made-up >"$R/token.txt"
  git -C "$R" add .gitignore
  git -C "$R" add -f token.txt
  git -C "$R" commit -q -m named-like-a-credential
  git -C "$R" update-ref refs/remotes/origin/main HEAD
  finished ashigaru1
  e=$(exported e); one_commit "$e"
  [ -z "$(git -C "$e" ls-files token.txt)" ]
  cmp "$R/token.txt" "$e/token.txt"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ -d "$e" ]
  log_line "cmd${N}_ashigaru1/e" | grep -q 'commit に無いまま作業の木に在る'
}

@test "export: a file rewritten after the list is seen again just before the removal" {
  ignored_root
  finished ashigaru1
  late=$(exported late); one_commit "$late"
  list_and_approve
  log_line "cmd${N}_ashigaru1/late" | grep -q '直しの案の patch'
  # an old time on the rewritten file: only the second reading of the contents can see it
  echo 'measured later' >"$late/result.txt"; old "$late"
  run gc --apply
  [ "$(cat "$late/result.txt")" = 'measured later' ]
  log_line "cmd${N}_ashigaru1/late" | grep -q 'commit に無いまま作業の木に在る'
}

@test "export: the near commit is one that a branch or a tag of the source reaches" {
  big_root
  finished ashigaru1
  onbranch=$(git -C "$R" rev-parse HEAD)
  # a commit only another ref name holds (it may go with that ref): not a base
  echo 'echo aside' >"$R/aside.sh"; git -C "$R" add aside.sh; git -C "$R" commit -q -m aside
  git -C "$R" update-ref refs/keep/aside HEAD
  e=$(exported e); one_commit "$e"
  git -C "$R" update-ref refs/heads/main "$onbranch"
  list_and_approve
  run gc --apply
  [ ! -e "$e" ]
  y=$(on_source "$(fix_of e)"/commit_*_on_"${onbranch:0:12}".patch)
  [ "$(cat "$y/aside.sh")" = 'echo aside' ]
}

@test "export: the near commit is used only for a history of one commit" {
  big_root
  finished ashigaru1
  # a small first commit, then the whole export: two commits, so the empty tree stays the base
  two=$(exported two); echo 'echo first' >"$two/first.sh"
  git -C "$two" add first.sh && git -C "$two" commit -q -m first
  one_commit "$two"
  list_and_approve
  log_line "cmd${N}_ashigaru1/two" | grep -q '変わった file が多すぎる'
  run gc --apply
  [ -d "$two" ]
}

# ── a name added after the list, not merely a record file written after it ──
# the ledger names the place before the list is made; $1 runs between the list and the look before the removal
named_then() {
  finished ashigaru1
  printf '  note: cmd%s_ashigaru1 の写しの話\n' "$N" >>"$R/queue/shogun_to_karo.yaml"
  shim
  list_and_approve
  sleep_until_next_second
  SHIM_BEFORE="$1" run gc --apply
  [ "$status" -eq 0 ]
}

@test "later names: an unrelated line added to a ledger that already names the place does not hold the copy" {
  named_then "echo '  other: no name here' >>'$R/queue/shogun_to_karo.yaml'"
  ! has "cmd${N}_ashigaru1/tree" || false
  [ -z "$(find "$R/logs/finished_copies" -name '.plan.*')" ]
}

@test "later names: the name taken out of the ledger does not hold the copy" {
  named_then "sed -i '/note:/d' '$R/queue/shogun_to_karo.yaml'"
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "later names: a line naming the place added to the ledger holds the copy" {
  named_then "echo '  more: cmd${N}_ashigaru1' >>'$R/queue/shogun_to_karo.yaml'"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: the same line written a second time holds the copy" {
  named_then "grep 'note:' '$R/queue/shogun_to_karo.yaml' >'$BATS_TEST_TMPDIR/l' && cat '$BATS_TEST_TMPDIR/l' >>'$R/queue/shogun_to_karo.yaml'"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: a new record naming the place holds the copy" {
  named_then "echo 'see cmd${N}_ashigaru1' >'$R/queue/reports/new.md'"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: the old name removed and written again on another line holds the copy" {
  named_then "sed -i 's/^  note: .*/  moved: cmd${N}_ashigaru1/' '$R/queue/shogun_to_karo.yaml'"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: a missing or broken record of the list's lines holds the copy" {
  named_then "for f in '$R'/logs/finished_copies/.plan.*.named; do echo '{broken' >\"\$f\"; done"
  has "cmd${N}_ashigaru1/tree"
  SHIM_BEFORE="for f in '$R'/logs/finished_copies/.plan.*.named; do mv \"\$f\" \"\$f.away\"; done" run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  run gc --apply
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "later names: a line written while the list is being made, after its lines were noted, holds the copy" {
  finished ashigaru1
  list_and_approve
  python3 -I - "$R/scripts/finished_copies.py" "$R" "$N" <<'PY'
import sys
p, r, n = sys.argv[1:]
s = open(p, encoding='utf-8').read()
old = "    try:\n        found = references()\n"
assert s.count(old) == 1
late = "    open('%s/queue/reports/mid.md', 'a').write('see cmd%s_ashigaru1\\n') if o.apply else None\n" % (r, n)
open(p, 'w', encoding='utf-8').write(s.replace(old, late + old))
PY
  run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: a record written after the list that cannot be read holds the copy" {
  named_then "echo x >'$R/queue/reports/locked.md' && chmod 000 '$R/queue/reports/locked.md'"
  has "cmd${N}_ashigaru1/tree"
}

# sets the change time of $1 to the listed_at of the running list plus $2 seconds (the file clock is coarse)
stamp_from_list() {
  python3 -I - "$R/logs/finished_copies" "$1" "$2" <<'PY'
import glob, os, re, sys
logs, path, offset = sys.argv[1], sys.argv[2], float(sys.argv[3])
found = []
for p in glob.glob(logs + '/.plan.*'):
    with open(p, encoding='utf-8', errors='replace') as f:
        found += re.findall(r'^# listed_at=([0-9.]+)$', f.read(), re.M)
assert len(found) == 1, found
at = float(found[0]) + offset
os.utime(path, (at, at))
assert abs(os.path.getmtime(path) - at) < 0.001
PY
}

@test "later names: a new record naming the place whose change time is just before the list's time holds the copy" {
  export R
  export -f stamp_from_list
  named_then "echo 'see cmd${N}_ashigaru1' >'$R/queue/reports/early.md' && stamp_from_list '$R/queue/reports/early.md' -0.005"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: a record that only keeps its old naming lines just before the list's time does not hold the copy" {
  export R
  export -f stamp_from_list
  named_then "stamp_from_list '$R/queue/shogun_to_karo.yaml' -1"
  ! has "cmd${N}_ashigaru1/tree" || false
}

# a record written long before the list, outside the record folders: brought in with its change time kept
premade() {
  PRE="$BATS_TEST_TMPDIR/pre.md"
  echo "see cmd${N}_ashigaru1" >"$PRE"
  old "$PRE"
}
# a state time cannot be set: wait until what was just made is older than the margin before the list
past_margin() { read -r -t 3 <> <(:) || true; }

@test "later names: an old file moved into the records after the list holds the copy" {
  premade
  named_then "mv '$PRE' '$R/queue/reports/moved.md'"
  [ "$(stat -c %Y "$R/queue/reports/moved.md")" -lt $(($(date +%s) - 86400)) ]
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: an old file copied with its time into the records after the list holds the copy" {
  premade
  named_then "cp -p '$PRE' '$R/queue/reports/copied.md'"
  [ "$(stat -c %Y "$R/queue/reports/copied.md")" -lt $(($(date +%s) - 86400)) ]
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: an old file copied with its time over a record that the list had noted holds the copy" {
  premade
  mkdir -p "$R/queue/reports"
  echo 'nothing here' >"$R/queue/reports/over.md"
  named_then "cp -p '$PRE' '$R/queue/reports/over.md'"
  [ "$(stat -c %Y "$R/queue/reports/over.md")" -lt $(($(date +%s) - 86400)) ]
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: a record only renamed inside the record folders holds the copy for that run, not for the next" {
  mkdir -p "$R/queue/reports" "$R/queue/archive/reports"
  echo "see cmd${N}_ashigaru1" >"$R/queue/reports/kept.md"
  named_then "mv '$R/queue/reports/kept.md' '$R/queue/archive/reports/kept.md'"
  has "cmd${N}_ashigaru1/tree"
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "later names: a record folder that can no longer be listed holds the copy" {
  mkdir -p "$R/queue/reports/sub"
  echo 'nothing here' >"$R/queue/reports/sub/a.md"
  named_then "chmod 000 '$R/queue/reports/sub'"
  has "cmd${N}_ashigaru1/tree"
}

@test "record folders: a folder, or one on the way to it, that cannot be listed stops the run and removes nothing" {
  finished ashigaru1
  shim
  list_and_approve
  mkdir -p "$R/docs/a/b"
  echo "証拠= .work/cmd${N}_ashigaru1/tree/a.txt" >"$R/docs/a/b/n.md"   # the only record that names it
  local shut
  for shut in docs/a/b docs/a docs; do
    chmod 000 "$R/$shut"
    run gc --apply
    chmod 755 "$R/$shut"
    [ "$status" -ne 0 ]
    [[ "$output" == *PermissionError* ]]
    has "cmd${N}_ashigaru1/tree"
  done
  # readable again: the run goes through, and the named file is moved out before the copy goes
  [ -z "$(find "$W" -path '*_evidence*' -name a.txt)" ]
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
  [ -n "$(find "$W" -path '*_evidence*' -name a.txt)" ]
}

@test "record folders: a folder with no record at the list, shut with a name in it afterwards, holds the copy" {
  named_then "mkdir -p '$R/docs/new' && echo 'see cmd${N}_ashigaru1' >'$R/docs/new/n.md' && chmod 000 '$R/docs/new'"
  has "cmd${N}_ashigaru1/tree"
}

@test "record folders: folders that are not there and a link to nowhere do not stop the run" {
  mkdir -p "$R/queue/reports/.hidden"
  chmod 000 "$R/queue/reports/.hidden"   # glob never reads it, so it stops nothing
  ln -s "$BATS_TEST_TMPDIR/no-such-inbox" "$R/queue/inbox"
  [ ! -e "$R/mandate" ] && [ ! -e "$R/docs" ]
  finished ashigaru1
  shim
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
}

# the run's own tsv, then the notice the daily start sends for a failed clean-up
told_failed() { python3 -I -B "$R/scripts/finished_copies.py" failed --tsv "$(sed -n 's/^tsv: //p' <<<"$output" | tail -n 1)"; }
told_paths() { grep -c '読めなかった路' "$SENT" || true; }

@test "record folders: links that loop among the records do not stop the clean-up, at the list or after it" {
  mkdir -p "$R/queue/reports" "$R/docs"
  ln -s loop "$R/queue/reports/loop"
  ln -s loop.md "$R/queue/reports/loop.md"
  ln -s .. "$R/docs/up"
  finished ashigaru1
  shim
  list_and_approve
  SHIM_BEFORE="ln -s later.md '$R/queue/reports/later.md'" run gc --apply
  [ "$status" -eq 0 ]
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "notice: records that cannot be read stop the run, and karo is told their paths, once a day for the same ones" {
  finished ashigaru1
  list_and_approve
  mkdir -p "$R/docs"
  local n
  for n in 1 2 3 4; do echo x >"$R/docs/n$n.md"; chmod 000 "$R/docs/n$n.md"; done
  : >"$SENT"
  run gc --apply
  [ "$status" -ne 0 ]
  has "cmd${N}_ashigaru1/tree"
  told_failed
  grep -q '失敗した.*。読めなかった路: docs/n1.md、docs/n2.md、docs/n3.md (ほか 1)。何も消していない。$' "$SENT"
  ! grep -q 'docs' "$LORD" || false
  grep -q '消し残しが在ります' "$LORD"
  run gc --apply
  told_failed
  [ "$(told_paths)" -eq 1 ]
  chmod 644 "$R/docs/n4.md"   # another set of paths is another stop
  run gc --apply
  told_failed
  [ "$(told_paths)" -eq 2 ]
}

@test "notice: a line break, quotes and signs in an unreadable path leave one plain line" {
  finished ashigaru1
  list_and_approve
  local d="$R/docs/a"$'\n'"b\$(x)\`q'\"\\"
  mkdir -p "$d"
  chmod 000 "$d"
  : >"$SENT"
  run gc --apply
  [ "$status" -ne 0 ]
  told_failed
  [ "$(wc -l <"$SENT")" -eq 1 ]
  grep -qF '読めなかった路: docs/a?b?(x)?q???。何も消していない。' "$SENT"
}

@test "notice: a folder in .work that cannot be read keeps every copy, and karo is told its path once" {
  finished ashigaru1
  list_and_approve
  mkdir -p "$W/zz/shut"
  chmod 000 "$W/zz/shut"
  : >"$SENT"
  run gc --apply
  [ "$status" -eq 0 ]
  has "cmd${N}_ashigaru1/tree"
  grep -q '借り手を数え切れず写しを全部残した。読めなかった路: .work/zz/shut。何も消していない。$' "$SENT"
  run gc --apply
  [ "$(told_paths)" -eq 1 ]
  [ ! -s "$LORD" ]
  run gc   # a run that only looks tells nobody
  [ "$(told_paths)" -eq 1 ]
}

@test "later names: a link among the records pointed at another old file holds the copy" {
  premade
  mkdir -p "$R/queue/reports"
  echo 'nothing here' >"$BATS_TEST_TMPDIR/other.md"
  ln -s "$BATS_TEST_TMPDIR/other.md" "$R/queue/reports/link.md"
  past_margin
  named_then "ln -sfn '$PRE' '$R/queue/reports/link.md'"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: a link among the records that comes to point nowhere after the list does not hold the copy" {
  mkdir -p "$R/queue/reports"
  echo 'nothing here' >"$BATS_TEST_TMPDIR/target.md"
  ln -s "$BATS_TEST_TMPDIR/target.md" "$R/queue/reports/dangling.md"
  named_then "mv '$BATS_TEST_TMPDIR/target.md' '$BATS_TEST_TMPDIR/target.away'"
  [ -L "$R/queue/reports/dangling.md" ] && [ ! -e "$R/queue/reports/dangling.md" ]
  ! has "cmd${N}_ashigaru1/tree" || false
}

@test "later names: a whole folder moved into the records after the list holds the copy, though nothing in it changed" {
  mkdir -p "$BATS_TEST_TMPDIR/bundle" "$R/queue/reports"
  echo "see cmd${N}_ashigaru1" >"$BATS_TEST_TMPDIR/bundle/pre.md"
  old "$BATS_TEST_TMPDIR/bundle"
  past_margin
  named_then "mv '$BATS_TEST_TMPDIR/bundle' '$R/queue/reports/bundle'"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: a record that is gone by the time it is read holds the copy, a looping or dangling link does not" {
  mkdir -p "$R/queue/reports"
  ln -s "$R/queue/reports/loop.md" "$R/queue/reports/loop.md"
  ln -s "$BATS_TEST_TMPDIR/nowhere" "$R/queue/reports/dangling.md"
  run python3 -I -B - "$R" <<'PY'
import importlib.util, os, sys
r = sys.argv[1]
sys.path.insert(0, r + '/scripts')
spec = importlib.util.spec_from_file_location('fc', r + '/scripts/finished_copies.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.ROOT = m.task_gc.ROOT = r
out = []
for name in ('gone.md', 'loop.md', 'dangling.md'):
    m.record_paths = lambda: [r + '/queue/reports/' + name]
    out.append(m.named_since(0, 'cmd1', {'files': {}}))
print(*out)
PY
  [ "$status" -eq 0 ]
  # gone: it may have moved. a link that loops or points nowhere names nothing
  [ "$output" = 'True False False' ]
}

@test "later names: a line added after the list by a clock a second behind it holds the copy" {
  sed -i 's/listed_at = file_clock(LOGDIR)/listed_at = file_clock(LOGDIR) + 1/' "$R/scripts/finished_copies.py"
  grep -q 'file_clock(LOGDIR) + 1' "$R/scripts/finished_copies.py"
  named_then "echo '  more: cmd${N}_ashigaru1' >>'$R/queue/shogun_to_karo.yaml'"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: the list's time is read from the file clock, a finer process clock running ahead loses no record" {
  sed -i 's/^import time$/import time\ntime.time = (lambda real=time.time: real() + 5)/' "$R/scripts/finished_copies.py"
  grep -q 'real() + 5' "$R/scripts/finished_copies.py"
  named_then "echo '  more: cmd${N}_ashigaru1' >>'$R/queue/shogun_to_karo.yaml'"
  has "cmd${N}_ashigaru1/tree"
}

@test "later names: a place whose name has no cmd gets no margin before the list's time" {
  mkdir -p "$R/queue/reports"
  echo 'dark の置き場' >"$R/queue/reports/old.md"
  run python3 -I -B - "$R" <<'PY'
import importlib.util, os, sys
r = sys.argv[1]
sys.path.insert(0, r + '/scripts')
spec = importlib.util.spec_from_file_location('fc', r + '/scripts/finished_copies.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.ROOT = m.task_gc.ROOT = r
note = r + '/note.json'
m.write_named(note)
got = m.read_named(note)
st = os.stat(r + '/queue/reports/old.md')
changed = max(st.st_mtime, st.st_ctime)
print(m.named_since(changed, 'dark', got), m.named_since(changed + 1, 'dark', got))
PY
  [ "$status" -eq 0 ]
  [ "$output" = 'True False' ]
}

@test "later names: a place whose name has no cmd is not compared with the noted lines, any naming line holds it" {
  mkdir -p "$R/queue/reports"
  echo 'cmd1 の話で dark の置き場' >"$R/queue/reports/old.md"
  run python3 -I -B - "$R" <<'PY'
import importlib.util, os, sys
r = sys.argv[1]
sys.path.insert(0, r + '/scripts')
spec = importlib.util.spec_from_file_location('fc', r + '/scripts/finished_copies.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.ROOT = m.task_gc.ROOT = r
note = r + '/note.json'
m.write_named(note)
got = m.read_named(note)
print(m.named_since(0, 'dark', got), m.named_since(0, 'cmd1', got), m.named_since(0, 'nowhere', got))
PY
  [ "$status" -eq 0 ]
  [ "$output" = 'True False False' ]
}

# ── a registered worktree with changes: moved, compared, then removed with git's force ──
wt_root() { # the source repository gets files of several kinds; then a finished task of the seat
  mkdir -p "$R/src"
  echo one >"$R/src/mod.txt"; echo gone >"$R/src/gone.txt"; echo 'echo s' >"$R/src/run.sh"; echo staged >"$R/src/idx.txt"
  printf '\000\001' >"$R/src/blob.bin"; ln -s mod.txt "$R/src/link"; echo dummy >"$R/src/token.txt"
  printf '*.log\n' >"$R/.gitignore"
  git -C "$R" add src .gitignore
  git -C "$R" commit -q -m src
  git -C "$R" update-ref refs/remotes/origin/main HEAD
  finished ashigaru1
}
wt() { # name -> the path of a new detached worktree of the source repository in the seat's place
  local d="$W/cmd${N}_ashigaru1/$1"
  git -C "$R" worktree add -q --detach "$d"
  printf '%s\n' "$d"
}
apply_run() {
  old "$W/cmd${N}_ashigaru1" "$R/.git/worktrees"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
}
listed_in_git() { git -C "$R" worktree list --porcelain | grep -qx "worktree $(realpath -m "$1")"; }

@test "forced: changes of every kind are moved and can be put back, then only that worktree goes" {
  wt_root
  w=$(wt all)
  git -C "$R" worktree add -q --detach "$BATS_TEST_TMPDIR/other"
  echo 'echo only' >"$w/src/only.sh"; git -C "$w" add src/only.sh; git -C "$w" commit -q -m only
  git -C "$w" checkout -q --detach HEAD~1
  echo two >"$w/src/mod.txt"
  mv "$w/src/gone.txt" "$BATS_TEST_TMPDIR/gone.away"
  chmod +x "$w/src/run.sh"
  printf '\002\003' >"$w/src/blob.bin"
  ln -sfn run.sh "$w/src/link"
  echo new >"$w/src/new.txt"; printf '\000\377' >"$w/src/new.bin"; ln -s new.txt "$w/src/newlink"
  echo v2 >"$w/src/idx.txt"; git -C "$w" add src/idx.txt; echo staged >"$w/src/idx.txt"
  echo noise >"$w/noise.log"
  apply_run
  [ ! -e "$w" ]
  if listed_in_git "$w"; then false; fi
  listed_in_git "$BATS_TEST_TMPDIR/other"
  log_line "cmd${N}_ashigaru1/all" | grep -q '消した'
  log_line "cmd${N}_ashigaru1/all" | grep -q 'git の強制の外し (force)・書き出し .work/'
  y=$(on_source "$(fix_of all)"/uncommitted_on_*.patch)
  [ "$(cat "$y/src/mod.txt")" = two ]
  [ -x "$y/src/run.sh" ]
  [ "$(od -An -tx1 "$y/src/blob.bin" | tr -d ' \n')" = 0203 ]
  [ "$(readlink "$y/src/link")" = run.sh ]
  [ "$(cat "$y/src/new.txt")" = new ]
  [ "$(od -An -tx1 "$y/src/new.bin" | tr -d ' \n')" = 00ff ]
  [ "$(readlink "$y/src/newlink")" = new.txt ]
  grep -q $'^deleted\tsrc/gone.txt$' "$(list_of all)"
  grep -q '^+v2$' "$(fix_of all)"/index_on_*.patch
  grep -q '^+echo only$' "$(fix_of all)"/commit_*.patch
}

@test "forced: what cannot be moved or compared keeps the worktree" {
  wt_root
  cred=$(wt cred); echo changed >"$cred/src/token.txt"
  newcred=$(wt newcred); echo dummy >"$newcred/src/secrets.txt"
  hid=$(wt hid); echo x >"$hid/untracked"; echo two >"$hid/src/mod.txt"; git -C "$hid" update-index --assume-unchanged src/mod.txt
  mid=$(wt mid); echo x >"$mid/untracked"; git -C "$mid" rev-parse HEAD >"$(git -C "$mid" rev-parse --git-dir)/MERGE_HEAD"
  lock=$(wt lock); echo x >"$lock/untracked"; git -C "$R" worktree lock "$lock"
  noread=$(wt noread); echo x >"$noread/untracked"; chmod 000 "$noread/untracked"
  ref=$(wt ref); echo x >"$ref/untracked"; git -C "$ref" update-ref refs/worktree/mine HEAD
  out=$(wt out); mkdir -p "$out/.work/setup_reviewer_test/run.AbC123"; echo o >"$out/.work/setup_reviewer_test/run.AbC123/o.txt"
  rmc=$(wt rmc); git -C "$rmc" rm -q --cached src/mod.txt
  apply_run
  for c in cred newcred hid mid lock noread ref out rmc; do
    [ -d "$W/cmd${N}_ashigaru1/$c" ] || { echo "gone: $c"; false; }
    listed_in_git "$W/cmd${N}_ashigaru1/$c"
  done
  log_line "cmd${N}_ashigaru1/cred" | grep -q '資格情報らしい名の file に変更が在る'
  log_line "cmd${N}_ashigaru1/newcred" | grep -q '資格情報らしい名の file に変更が在る'
  log_line "cmd${N}_ashigaru1/hid" | grep -q '変更を見ない印'
  log_line "cmd${N}_ashigaru1/mid" | grep -q 'などの途中'
  log_line "cmd${N}_ashigaru1/lock" | grep -q 'lock の付いた worktree'
  log_line "cmd${N}_ashigaru1/noread" | grep -q '直しの案を見切れない'
  log_line "cmd${N}_ashigaru1/ref" | grep -q 'この worktree だけの ref'
  log_line "cmd${N}_ashigaru1/out" | grep -q '合わぬ file が 1 本'
  log_line "cmd${N}_ashigaru1/rmc" | grep -q 'index にだけ在る中身が書き出しに無い'
}

# adds to the fake root's copy of the tool: something happens to the copy while the forced path looks at it
while_forcing() { # python statements, run after each comparison of the force-remove verb
  python3 - "$R/scripts/finished_copies.py" "$1" <<'PY'
import sys
p, body = sys.argv[1], sys.argv[2]
hook = '''
_compare = unrestored
def unrestored(path, mains, patches):
    why = _compare(path, mains, patches)
    if sys.argv[1] == 'force-remove':
        %s
    return why
''' % body
s = open(p).read()
mark = "\nif __name__ == '__main__':"
assert s.count(mark) == 1
open(p, 'w').write(s.replace(mark, hook + mark))
PY
}

@test "forced: a change in the copy while it is compared keeps it" {
  wt_root
  w=$(wt late); echo two >"$w/src/mod.txt"; echo n >"$w/noise.log"
  while_forcing "open(os.path.join(path, 'noise.log'), 'a').write('late')"
  apply_run
  [ -d "$w" ] && listed_in_git "$w"
  [ "$(cat "$w/src/mod.txt")" = two ]
  log_line "cmd${N}_ashigaru1/late" | grep -q '照らしの間に写しが変わった'
}

@test "forced: a part with its whole content goes with the changes; a linked part keeps the worktree" {
  part_root
  finished ashigaru1
  full=$(wt full); git -C "$R/tests/h" archive HEAD | tar -x -C "$full/tests/h"; echo x >"$full/untracked"
  link=$(wt link); rmdir "$link/tests/h"; ln -s "$R/tests/h" "$link/tests/h"; echo x >"$link/untracked"
  apply_run
  [ ! -e "$full" ]
  [ -d "$link" ] && [ -L "$link/tests/h" ]
  log_line "cmd${N}_ashigaru1/link" | grep -q 'git が worktree の外しを断る形: 中身の在る部品'
}

@test "forced: the verb refuses without the list of a removing run, and force is written in one place" {
  wt_root
  w=$(wt d); echo two >"$w/src/mod.txt"
  old "$W/cmd${N}_ashigaru1" "$R/.git/worktrees"
  run gc
  [ "$status" -eq 0 ]
  # a real list of a looking run, and the same list saying apply but lying outside the log dir
  plan="$R/logs/finished_copies/.plan.test"
  # asked to remove, but with no approval the list stays a looking one; the names it saw are written beside it
  python3 "$R/scripts/finished_copies.py" plan --out "$plan" --apply
  grep -q '^# mode=list' "$plan"
  grep -q "^ok.cmd${N}_ashigaru1/d.worktree" "$plan"
  outside="$BATS_TEST_TMPDIR/plan"
  sed 's/^# mode=list/# mode=apply/' "$plan" >"$outside"
  cp "$plan.refs" "$outside.refs"
  cp "$plan.named" "$outside.named"
  for p in "$plan" "$outside"; do
    run python3 "$R/scripts/finished_copies.py" force-remove --plan "$p" --rel "cmd${N}_ashigaru1/d"
    [ "$status" -eq 0 ]
    [[ "$output" == keep$'\t'* ]]
    [ -d "$w" ]
  done
  run grep -h -- '--force' "$REPO/scripts/finished_copies.py" "$REPO/scripts/finished_copies_fix.py" \
    "$REPO/scripts/work_gc.sh" "$REPO/scripts/work_gc_boot.sh"
  [ "$(wc -l <<<"$output")" -eq 1 ]
  [[ "$output" == *"'worktree', 'remove', '--force'"* ]]
}

# ── worktrees with parts, named one by one (subtask_541gr) ────────────────────
named() { local c; for c in "$@"; do printf 'cmd%s_ashigaru1/%s\tfixture\n' "$N" "$c"; done >"$R/config/finished_copies_parts.tsv"; }
linked() { # name -> a worktree whose part is a link to the source repository's part, with one change of its own
  local d
  d=$(wt "$1"); rmdir "$d/tests/h"; ln -s "$R/tests/h" "$d/tests/h"
  echo "work of $1" >"$d/untracked"
  printf '%s\n' "$d"
}
copied() { # name -> a worktree whose part is a plain copy, with the source part's one line .git pointing nowhere
  local d
  d=$(wt "$1"); cp -a "$R/tests/h/." "$d/tests/h/"
  printf '%s\n' "$d"
}
approve_parts() { # list file -> an approval of that list that reaches the rows of worktrees with parts
  printf 'list: %s\nsha256: %s\nform: parts\nqa_decision: pass\nchecked_by: gunshi\n' "${1#"$R"/}" "$(sha256sum "$1" | cut -d' ' -f1)" \
    >"$R/queue/reports/finished_copies_pass_parts$RANDOM$RANDOM.yaml"
}
part_files() { (cd "$R/tests/h" && find . -type f ! -name .git | sort | xargs sha256sum); }
part_says() { # worktree -> what the part-aware look itself says about it (the second layer behind the patch export)
  python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import finished_copies as f
print(f.fix.part_refusal(sys.argv[2], [f.ROOT], f.CRED, sys.argv[3]))' "$R/scripts" "$1" "$BATS_TEST_TMPDIR"
}

@test "listed parts: nothing goes without an approval with form: parts, every time; with it the parts' source stays" {
  part_root
  finished ashigaru1
  link=$(linked link); copy=$(copied copy); echo 'work of copy' >"$copy/untracked"
  mkdir "$BATS_TEST_TMPDIR/outside"; echo keep >"$BATS_TEST_TMPDIR/outside/f"
  echo out >>"$R/.git/info/exclude"; ln -s "$BATS_TEST_TMPDIR/outside" "$link/out"    # an ignored link to a dir outside
  named link copy later
  three_runs_done                        # past the first three runs: only the parts ask for an approval
  before=$(part_files)
  old "$W/cmd${N}_ashigaru1" "$R/.git/worktrees"
  run gc --apply
  [ "$status" -eq 0 ]
  [ -d "$link" ] && [ -d "$copy" ]
  head -n 1 "$(log_of)" | grep -q 'mode=list'
  grep -q 'form: parts の行の在る物' "$SENT"
  approve "$(log_of)"                    # an approval without the form does not reach these rows
  run gc --apply                         # the ordinary copy goes under it, the two with parts are held
  [ -d "$link" ] && [ -d "$copy" ] && ! has "cmd${N}_ashigaru1/tree"
  log_line "cmd${N}_ashigaru1/link" | grep -q '合格の記しがこの形に効かぬ'
  run gc
  approve_parts "$(log_of)"
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$link" ] || { cat "$(log_of)"; false; }
  [ ! -e "$copy" ] || { cat "$(log_of)"; false; }
  if listed_in_git "$link" || listed_in_git "$copy"; then false; fi
  [ "$(part_files)" = "$before" ]
  [ -f "$R/tests/h/.git" ]
  [ "$(cat "$BATS_TEST_TMPDIR/outside/f")" = keep ]
  log_line "cmd${N}_ashigaru1/link" | grep -q '部品つきの worktree'
  log_line "cmd${N}_ashigaru1/copy" | grep -q 'git の強制の外し (force)・書き出し .work/'
  y=$(on_source "$(fix_of copy)"/uncommitted_on_*.patch)
  [ "$(cat "$y/untracked")" = 'work of copy' ]
  later=$(linked later)                  # the next one asks again
  old "$W/cmd${N}_ashigaru1" "$R/.git/worktrees"
  run gc --apply
  [ -d "$later" ]
  grep -q 'mode=list' "$(log_of)"
}

@test "parts: not named, anything of its own in a part, or a failed comparison keeps the worktree" {
  part_root
  finished ashigaru1
  ok=$(linked ok)
  unnamed=$(linked unnamed)
  commit=$(wt commit); git -C "$commit" -c protocol.file.allow=always submodule update -q --init tests/h
  echo mine >"$commit/tests/h/mine"; git -C "$commit/tests/h" add mine; git -C "$commit/tests/h" commit -q -m mine
  mine=$(git -C "$commit/tests/h" rev-parse HEAD)
  deinit=$(wt deinit); git -C "$deinit" -c protocol.file.allow=always submodule update -q --init tests/h
  echo mine >"$deinit/tests/h/mine"; git -C "$deinit/tests/h" add mine; git -C "$deinit/tests/h" commit -q -m mine
  gone=$(git -C "$deinit/tests/h" rev-parse HEAD); git -C "$deinit" submodule deinit -q -f tests/h; echo x >"$deinit/untracked"
  own=$(wt own); rmdir "$own/tests/h"; git clone -q "$BATS_TEST_TMPDIR/lib" "$own/tests/h"
  git -C "$own/tests/h" commit -q --allow-empty -m mine
  changed=$(copied changed); echo other >"$changed/tests/h/load.bash"
  extra=$(copied extra); echo mine >"$extra/tests/h/mine"
  bare=$(wt bare); git -C "$R/tests/h" archive HEAD | tar -x -C "$bare/tests/h"; echo mine >"$bare/tests/h/mine"
  hid=$(linked hid); git -C "$hid" update-index --assume-unchanged .gitmodules; echo '# x' >>"$hid/.gitmodules"
  lock=$(linked lock); git -C "$R" worktree lock "$lock"
  [ -z "$(part_says "$ok")" ]
  for c in "$changed" "$extra" "$bare" "$own"; do [ "$(part_says "$c")" = '中身の在る部品が在る' ] || { echo "passed: $c"; false; }; done
  [ "$(part_says "$deinit")" = '部品の git の dir が在る' ]
  named ok commit deinit own changed extra bare hid lock
  old "$W/cmd${N}_ashigaru1" "$R/.git/worktrees"
  run gc
  approve_parts "$(log_of)"
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$ok" ]
  for c in unnamed commit deinit own changed extra bare hid lock; do
    [ -d "$W/cmd${N}_ashigaru1/$c" ] || { echo "gone: $c"; false; }
    listed_in_git "$W/cmd${N}_ashigaru1/$c"
  done
  [ "$(git -C "$commit/tests/h" rev-parse HEAD)" = "$mine" ]
  git --git-dir "$(git -C "$deinit" rev-parse --absolute-git-dir)/modules/tests/h" cat-file -e "$gone^{commit}"
  log_line "cmd${N}_ashigaru1/unnamed" | grep -q '中身の在る部品が在る'
  log_line "cmd${N}_ashigaru1/commit" | grep -q '写しの中に別の写しが在る'
  log_line "cmd${N}_ashigaru1/deinit" | grep -q '部品の git の dir が在る'
  log_line "cmd${N}_ashigaru1/own" | grep -q '写しの中に別の写しが在る'
  log_line "cmd${N}_ashigaru1/changed" | grep -q '写しの中に別の写しが在る'
  log_line "cmd${N}_ashigaru1/extra" | grep -q '写しの中に別の写しが在る'
  log_line "cmd${N}_ashigaru1/bare" | grep -q '写しの中に別の写しが在る'
  log_line "cmd${N}_ashigaru1/hid" | grep -q '変更を見ない印'
  log_line "cmd${N}_ashigaru1/lock" | grep -q 'lock の付いた worktree'
}

@test "parts: the force verb asks for the approval with form: parts itself" {
  part_root
  finished ashigaru1
  link=$(linked link)
  named link
  old "$W/cmd${N}_ashigaru1" "$R/.git/worktrees"
  run gc
  [ "$status" -eq 0 ]
  plan="$R/logs/finished_copies/.plan.test"
  python3 "$R/scripts/finished_copies.py" plan --out "$plan" --apply
  grep -q "^ok.cmd${N}_ashigaru1/link.worktree" "$plan"
  sed -i 's/^# mode=list/# mode=apply/' "$plan"
  run python3 "$R/scripts/finished_copies.py" force-remove --plan "$plan" --rel "cmd${N}_ashigaru1/link"
  [ "$status" -eq 0 ]
  [[ "$output" == keep$'\t'*'form: parts'* ]]
  [ -d "$link" ]
}

# ── copies without a HEAD (finished_copies_nohead.py) ─────────────────────────
# a copy with `git init` and no commit, written by hand: one file the source repository has, one it has not
headless() { # seat [copy name] -> D
  local t="subtask_$1"
  D="$W/cmd${N}_$1/${2:-tree}"
  mkdir -p "$D"
  git -C "$D" init -q -b main
  cp "$R/known.txt" "$D/known.txt"
  report "$1" "$t"
  verdict "$1" "$t"
  row "$t" "$1" none "queue/reports/$1_report_$t.yaml"
}
known_root() {
  echo 'held by the source repository' >"$R/known.txt"
  git -C "$R" add known.txt
  git -C "$R" commit -q -m known
}
three_runs_done() {
  mkdir -p "$R/logs/finished_copies"
  printf 'a\t-\t1\t10\nb\t-\t1\t10\nc\t-\t1\t10\n' >"$R/logs/finished_copies/state.tsv"
}
ev_of() { printf '%s\n' "$W/cmd${N}_${1:-ashigaru1}/_evidence"; }
nh_list() { printf '%s\n' "$(ev_of "${1:-}")/fix/${2:-tree}/nohead_files.tsv"; }

@test "no HEAD: files the source lacks and index-only content are moved, the rest is listed by path and sha" {
  known_root
  headless ashigaru1
  printf 'only here\n' >"$D/only.txt"
  printf '#!/bin/sh\n' >"$D/tool"; chmod +x "$D/tool"
  ln -s known.txt "$D/alias"
  printf 'staged only\n' >"$D/staged.txt"
  git -C "$D" add staged.txt known.txt
  printf 'changed after add\n' >"$D/staged.txt"
  printf 'node_modules/\n' >"$D/.gitignore"
  mkdir -p "$D/node_modules/p" "$D/.work/pr_size_test/run.ABC123"
  echo dep >"$D/node_modules/p/i.js"
  echo out >"$D/.work/pr_size_test/run.ABC123/out.log"
  echo 'token=1' >"$D/.env"
  want=$(sha256sum "$D/only.txt" | cut -d' ' -f1)
  old "$D"
  list_and_approve
  log_line "cmd${N}_ashigaru1/tree" | grep -q 'HEAD の無い写し'
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$D" ]
  [ "$(sha256sum "$(ev_of)/tree/only.txt" | cut -d' ' -f1)" = "$want" ]
  grep -q "^$want	" "$(ev_of)/index.tsv"
  [ -f "$(ev_of)/tree/tool" ] && [ -f "$(ev_of)/tree/staged.txt" ]
  L=$(nh_list)
  grep -qP "^main\t100644\t$(git -C "$R" rev-parse HEAD:known.txt)\tknown.txt$" "$L"
  grep -qP "^link\t120000\t[0-9a-f]{40}\talias\tknown.txt$" "$L"
  grep -qP "^index-moved\t100644\t[0-9a-f]{40}\tstaged.txt$" "$L"
  grep -qP "^index-main\t100644\t[0-9a-f]{40}\tknown.txt$" "$L"
  grep -qP "^test-output\t" "$L"
  grep -qP "^dir\tnode_modules/\t1 files$" "$L"
  grep -q '^credential-like names	1 files$' "$L"
  [ ! -e "$(ev_of)/tree/.env" ] && ! grep -rq 'token=1' "$(ev_of)" || false
  [ ! -e "$(ev_of)/tree/node_modules" ] && [ ! -e "$(ev_of)/tree/known.txt" ]
  [ "$(cat "$(ev_of)"/fix/tree/blob_*)" = 'staged only' ]
}

@test "no HEAD: a commit, a ref, a reflog or stash, a worktree, packed refs, a hook or a strange .git entry keeps it" {
  known_root
  headless ashigaru1 commit
  # a commit object that no ref points at
  git -C "$D" commit-tree -m x "$(git -C "$D" mktree </dev/null)" >/dev/null
  for n in ref log worktree packed hook odd merge detached; do headless ashigaru1 "$n"; done
  printf '%040d\n' 1 >"$W/cmd${N}_ashigaru1/ref/.git/refs/heads/x"
  mkdir -p "$W/cmd${N}_ashigaru1/log/.git/logs/refs"; echo x >"$W/cmd${N}_ashigaru1/log/.git/logs/refs/stash"
  mkdir -p "$W/cmd${N}_ashigaru1/worktree/.git/worktrees/w"
  printf '%040d refs/heads/x\n' 1 >"$W/cmd${N}_ashigaru1/packed/.git/packed-refs"
  echo 'echo 1' >"$W/cmd${N}_ashigaru1/hook/.git/hooks/pre-commit"
  echo x >"$W/cmd${N}_ashigaru1/odd/.git/notes-by-hand"
  printf '%040d\n' 1 >"$W/cmd${N}_ashigaru1/merge/.git/MERGE_HEAD"
  printf '%040d\n' 1 >"$W/cmd${N}_ashigaru1/detached/.git/HEAD"
  old "$W/cmd${N}_ashigaru1"
  run gc
  [ "$status" -eq 0 ]
  for n in commit ref log worktree packed hook odd merge detached; do
    log_line "cmd${N}_ashigaru1/$n" | grep -q '残した' || { echo "$n"; false; }
  done
  log_line "cmd${N}_ashigaru1/commit" | grep -q 'commit か tag が在る'
  log_line "cmd${N}_ashigaru1/ref" | grep -q 'ref か reflog'
  log_line "cmd${N}_ashigaru1/log" | grep -q 'ref か reflog'
  log_line "cmd${N}_ashigaru1/worktree" | grep -q 'worktrees'
  log_line "cmd${N}_ashigaru1/packed" | grep -q 'packed-refs'
  log_line "cmd${N}_ashigaru1/hook" | grep -q 'hook'
  log_line "cmd${N}_ashigaru1/odd" | grep -q '見知らぬ物'
  log_line "cmd${N}_ashigaru1/detached" | grep -q 'HEAD が commit'
}

@test "no HEAD: unlisted objects, content without a name, a nested copy, a big file or a secret dir keeps it" {
  known_root
  for n in unlisted junk packless loose nested big many secretdir secretidx conflict; do headless ashigaru1 "$n"; done
  P="$W/cmd${N}_ashigaru1"
  mkdir -p "$P/unlisted/.git/objects/ab"; echo x >"$P/unlisted/.git/objects/ab/tmp_obj_1"
  echo x >"$P/junk/.git/objects/junk"
  mkdir -p "$P/packless/.git/objects/pack"; echo x >"$P/packless/.git/objects/pack/pack-1.pack"
  echo 'no name' | git -C "$P/loose" hash-object -w --stdin >/dev/null
  git init -q "$P/nested/inner"
  head -c 6000000 /dev/urandom >"$P/big/big.bin"
  for i in $(seq 1 501); do echo "$i" >"$P/many/f$i"; done
  mkdir -p "$P/secretdir/secrets"; echo x >"$P/secretdir/secrets/plain.txt"
  mkdir -p "$P/secretidx/secrets"; echo only-in-index >"$P/secretidx/secrets/plain.txt"
  git -C "$P/secretidx" add -f secrets/plain.txt
  mv "$P/secretidx/secrets" "$BATS_TEST_TMPDIR/away"
  blob=$(echo c | git -C "$P/conflict" hash-object -w --stdin)
  printf '100644 %s 2\tc.txt\n' "$blob" | git -C "$P/conflict" update-index --index-info
  old "$P"
  run gc
  [ "$status" -eq 0 ]
  log_line "cmd${N}_ashigaru1/unlisted" | grep -q 'object を並べられない'
  log_line "cmd${N}_ashigaru1/junk" | grep -q 'object を並べられない'
  log_line "cmd${N}_ashigaru1/packless" | grep -q 'object を並べられない'
  log_line "cmd${N}_ashigaru1/loose" | grep -q '名の分からぬ中身'
  log_line "cmd${N}_ashigaru1/nested" | grep -q '別の写し'
  log_line "cmd${N}_ashigaru1/big" | grep -q '多すぎるか大きい'
  log_line "cmd${N}_ashigaru1/many" | grep -q '多すぎるか大きい'
  log_line "cmd${N}_ashigaru1/secretdir" | grep -q '資格情報らしい名の dir'
  log_line "cmd${N}_ashigaru1/secretidx" | grep -q '資格情報らしい名の dir'
  log_line "cmd${N}_ashigaru1/conflict" | grep -q '衝突'
  [ "$(grep -c '消す予定	' "$(log_of)")" -eq 0 ]
}

@test "no HEAD: a copy that lends its objects to a copy that stays is kept" {
  known_root
  headless ashigaru1
  old "$D"
  mkdir -p "$W/cmd${N}_ashigaru2/borrow/.git/objects/info"
  git init -q "$W/cmd${N}_ashigaru2/borrow"
  echo "$D/.git/objects" >"$W/cmd${N}_ashigaru2/borrow/.git/objects/info/alternates"
  run gc
  log_line "cmd${N}_ashigaru1/tree" | grep -q '借りている写し'
}

@test "no HEAD: the first list with this form needs the approval even after three runs, later ones do not" {
  known_root
  three_runs_done
  headless ashigaru1
  echo mine >"$D/only.txt"
  old "$D"
  run gc --apply
  [ "$status" -eq 0 ]
  [ -d "$D" ]
  grep -q 'HEAD の無い写しを消す形が初めて' "$SENT"
  [ ! -e "$R/logs/finished_copies/nohead_passed" ]
  approve "$(log_of)"
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$D" ]
  [ -f "$R/logs/finished_copies/nohead_passed" ]
  headless ashigaru2
  old "$D"
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$D" ]
}

@test "no HEAD: an approval of a list without this form does not open it" {
  known_root
  three_runs_done
  headless ashigaru1
  old "$D"
  printf 'list: logs/finished_copies/old.tsv\n' >/dev/null
  printf '# finished_copies mode=list listed_at=%s.000000\nx\tc\tt\tnone\te\t1\t消す予定\tr\n' "$(($(date +%s) + 100))" >"$R/logs/finished_copies/old.tsv"
  approve "$R/logs/finished_copies/old.tsv"
  run gc --apply
  [ -d "$D" ]
  [ ! -e "$R/logs/finished_copies/nohead_passed" ]
}

@test "no HEAD: a moved file whose sha256 does not match keeps the copy" {
  known_root
  headless ashigaru1
  echo mine >"$D/only.txt"
  old "$D"
  list_and_approve
  python3 -I - "$R/scripts/finished_copies.py" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
old = "            shutil.copyfile(src, tmp, follow_symlinks=False)\n"
assert s.count(old) == 1
open(p, 'w', encoding='utf-8').write(s.replace(old, old + "            open(tmp, 'ab').write(b'x')\n"))
PY
  run gc --apply
  [ -f "$D/only.txt" ]
}

@test "no HEAD: under a dir with a credential-like name, only what the source tracks at that path lets the copy go" {
  known_root
  mkdir -p "$R/credential_fixtures"; echo fixture >"$R/credential_fixtures/a.txt"
  git -C "$R" add credential_fixtures/a.txt
  git -C "$R" commit -q -m fixtures
  for n in same changed staged; do
    headless ashigaru1 "$n"
    mkdir -p "$D/credential_fixtures"; cp "$R/credential_fixtures/a.txt" "$D/credential_fixtures/a.txt"
  done
  P="$W/cmd${N}_ashigaru1"
  echo other >"$P/changed/credential_fixtures/a.txt"
  echo other >"$P/staged/credential_fixtures/a.txt"
  git -C "$P/staged" add credential_fixtures/a.txt
  cp "$R/credential_fixtures/a.txt" "$P/staged/credential_fixtures/a.txt"
  old "$P"
  run gc
  [ "$status" -eq 0 ]
  log_line "cmd${N}_ashigaru1/same" | grep -q '消す予定'
  log_line "cmd${N}_ashigaru1/changed" | grep -q '資格情報らしい名の dir'
  log_line "cmd${N}_ashigaru1/staged" | grep -q '資格情報らしい名の dir'
}

@test "no HEAD: a link in .git, an odd info entry, a half written pack, a filled submodule dir, a fifo or a strange name keeps it" {
  known_root
  for n in link info pack part fifo name; do headless ashigaru1 "$n"; done
  P="$W/cmd${N}_ashigaru1"
  ln -s config "$P/link/.git/description2"; mv "$P/link/.git/description2" "$P/link/.git/description"
  echo '* -diff' >"$P/info/.git/info/attributes"
  mkdir -p "$P/pack/.git/objects/pack"; echo x >"$P/pack/.git/objects/pack/tmp_pack_1"
  printf '160000 %040d 0\tsub\n' 1 | git -C "$P/part" update-index --index-info
  mkdir "$P/part/sub"; echo mine >"$P/part/sub/f"
  mkfifo "$P/fifo/pipe"
  echo x >"$P/name/$(printf 'a\tb')"
  old "$P"
  run gc
  [ "$status" -eq 0 ]
  log_line "cmd${N}_ashigaru1/link" | grep -q '.git の中に link が在る'
  log_line "cmd${N}_ashigaru1/info" | grep -q 'info に見知らぬ物'
  log_line "cmd${N}_ashigaru1/pack" | grep -q 'object を並べられない'
  log_line "cmd${N}_ashigaru1/part" | grep -q '別の写し'
  log_line "cmd${N}_ashigaru1/fifo" | grep -q 'file でも link でもない'
  log_line "cmd${N}_ashigaru1/name" | grep -q '制御の字'
  [ "$(grep -c '消す予定	' "$(log_of)")" -eq 0 ]
}

@test "no HEAD: a dependency dir that git does not ignore is moved like any other file" {
  known_root
  headless ashigaru1
  mkdir -p "$D/vendor/p"
  echo 'written by hand' >"$D/vendor/p/fix.go"
  old "$D"
  list_and_approve
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$D" ]
  [ "$(cat "$(ev_of)/tree/vendor/p/fix.go")" = 'written by hand' ]
  grep -qP "^moved\t100644\t[0-9a-f]{40}\tvendor/p/fix.go$" "$(nh_list)"
}

# ── bare copies of the minimal form (finished_copies_bare.py) ──────────────────
# a throwaway repo a test made: under tmp/, named _store.git or commits.git, test-form authors, little content
mkbare() { # seat [copy path under the place] [author email] [content bytes] -> B, S (its source)
  B="$W/cmd${N}_$1/${2:-tmp/x/_store.git}"
  S="$BATS_TEST_TMPDIR/src.$RANDOM$RANDOM"
  git init -q -b main "$S"
  head -c "${4:-10}" /dev/zero >"$S/f"
  git -C "$S" add f
  GIT_AUTHOR_EMAIL="${3:-t@example.invalid}" GIT_COMMITTER_EMAIL="${3:-t@example.invalid}" git -C "$S" commit -q -m one
  mkdir -p "${B%/*}"
  git clone -q --bare --no-local "$S" "$B"
}
done_seat() { # seat
  report "$1" "subtask_$1"
  verdict "$1" "subtask_$1"
  row "subtask_$1" "$1" none "queue/reports/$1_report_subtask_$1.yaml"
}
approve_form() { # list file, form words
  approve "$1"
  printf 'form: %s\n' "$2" >>"$(ls -t "$R"/queue/reports/finished_copies_pass_*.yaml | head -n 1)"
}
bpath() { printf 'cmd%s_%s/%s' "$N" "$1" "${2:-tmp/x/_store.git}"; }

@test "bare: a test-made one goes only after an approval that says form: bare, later ones need none" {
  three_runs_done
  done_seat ashigaru1
  mkbare ashigaru1
  one=$B
  git init -q --bare -b main "$W/$(bpath ashigaru1 tmp/y/commits.git)"
  old "$W/cmd${N}_ashigaru1"
  run gc --apply
  [ "$status" -eq 0 ]
  [ -d "$one" ]
  grep -q 'bare の最小の形の写しを消す形が初めて。軍師の合格の記し (form: bare の行の在る物)' "$SENT"
  log_line "$(bpath ashigaru1)" | grep -q 'bare の最小の形 (作者は全部試験の形・commit 1・中身 10 byte)'
  log_line "$(bpath ashigaru1 tmp/y/commits.git)" | grep -q 'commit 0・中身 0 byte'
  # a plain approval (the one for the copies without a HEAD) does not open it
  approve "$(log_of)"
  run gc --apply
  [ -d "$one" ]
  head -n 1 "$(log_of)" | grep -q 'mode=list'
  [ ! -e "$R/logs/finished_copies/bare_passed" ]
  approve_form "$(log_of)" bare
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$one" ]
  [ ! -e "$W/$(bpath ashigaru1 tmp/y/commits.git)" ]
  [ -f "$R/logs/finished_copies/bare_passed" ]
  [ ! -e "$R/logs/finished_copies/nohead_passed" ]
  done_seat ashigaru2
  mkbare ashigaru2
  old "$W/cmd${N}_ashigaru2"
  run gc --apply
  [ ! -e "$B" ]
}

both_first() { # -> B (bare of ashigaru1), D (copy without a HEAD of ashigaru2)
  known_root
  three_runs_done
  done_seat ashigaru1
  mkbare ashigaru1
  headless ashigaru2
  echo mine >"$D/only.txt"
  old "$W/cmd${N}_ashigaru1" "$W/cmd${N}_ashigaru2"
  run gc --apply
  [ -d "$B" ] && [ -d "$D" ]
  grep -q 'HEAD の無い写しを消す形が初めて.*bare の最小の形の写しを消す形が初めて' "$SENT"
}

@test "bare and no HEAD both new: a plain approval removes only the copy without a HEAD" {
  both_first
  approve "$(log_of)"
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$D" ]
  [ -d "$B" ]
  log_line "$(bpath ashigaru1)" | grep -q '合格の記しがこの形に効かぬ'
  [ -f "$R/logs/finished_copies/nohead_passed" ] && [ ! -e "$R/logs/finished_copies/bare_passed" ]
  run gc --apply
  [ -d "$B" ]
  approve_form "$(log_of)" bare
  run gc --apply
  [ ! -e "$B" ]
}

@test "bare and no HEAD both new: a form: bare approval removes only the bare one" {
  both_first
  approve_form "$(log_of)" bare
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$B" ]
  [ -d "$D" ]
  [ -f "$R/logs/finished_copies/bare_passed" ] && [ ! -e "$R/logs/finished_copies/nohead_passed" ]
  run gc --apply
  [ -d "$D" ]
  approve "$(log_of)"
  run gc --apply
  [ ! -e "$D" ]
}

@test "bare and no HEAD both new: an approval that names both forms removes both" {
  both_first
  approve_form "$(log_of)" 'nohead bare'
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$B" ] && [ ! -e "$D" ]
}

kept_as() { # seat, copy path, words of the reason
  log_line "$(bpath "$1" "$2")" | grep -q '残した' || { echo "removed: $2"; return 1; }
  log_line "$(bpath "$1" "$2")" | grep -qF -- "$3" || { echo "$2: $(log_line "$(bpath "$1" "$2")")"; return 1; }
}

@test "bare: an author, committer or tagger that is not of the test form keeps it" {
  done_seat ashigaru1
  local n=0 m
  for m in someone@corp.co.jp x@notexample.com x@example.comx x@contest x@test.dev; do
    n=$((n + 1))
    mkbare ashigaru1 "tmp/a$n/_store.git" "$m"
  done
  for m in x@a.test x@example x@host.invalid x@sub.example.org x@EXAMPLE.COM; do
    n=$((n + 1))
    mkbare ashigaru1 "tmp/a$n/_store.git" "$m"
  done
  mkbare ashigaru1 tmp/committer/_store.git
  GIT_COMMITTER_EMAIL=someone@corp.co.jp git -C "$S" commit -q --allow-empty -m two
  git clone -q --bare --no-local "$S" "$W/$(bpath ashigaru1 tmp/committer2/_store.git)"
  mkbare ashigaru1 tmp/tagger/_store.git
  GIT_COMMITTER_EMAIL=someone@corp.co.jp git -C "$S" tag -a -m t v1
  git clone -q --bare --no-local "$S" "$W/$(bpath ashigaru1 tmp/tagger2/_store.git)"
  mkbare ashigaru1 tmp/noline/_store.git
  printf 'tree %s\nauthor t <t@example.invalid> 1 +0000\n\nx\n' "$(git -C "$B" rev-parse 'HEAD^{tree}')" |
    git -C "$B" hash-object -t commit -w --literally --stdin >/dev/null
  old "$W/cmd${N}_ashigaru1"
  run gc
  [ "$status" -eq 0 ]
  for n in 1 2 3 4 5; do kept_as ashigaru1 "tmp/a$n/_store.git" '試験の形でない作者が在る'; done
  for n in 6 7 8 9 10; do log_line "$(bpath ashigaru1 "tmp/a$n/_store.git")" | grep -q '消す予定'; done
  kept_as ashigaru1 tmp/committer2/_store.git '試験の形でない作者が在る'
  kept_as ashigaru1 tmp/tagger2/_store.git '試験の形でない作者が在る'
  kept_as ashigaru1 tmp/noline/_store.git '作者の行が読めぬ'
}

@test "bare: big content with the author of run_box.sh stays, and so does a commit-less one that holds a blob" {
  done_seat ashigaru1
  grep -q 'email = run-box@example.invalid' "$REPO/scripts/run_box.sh"
  mkbare ashigaru1 tmp/edge/_store.git run-box@example.invalid 65536
  mkbare ashigaru1 tmp/big/_store.git run-box@example.invalid 65537
  mkbare ashigaru1 tmp/sum/_store.git run-box@example.invalid 40000
  head -c 40000 /dev/zero | tr '\0' a >"$S/g"
  git -C "$S" add g
  git -C "$S" commit -q -m two
  git clone -q --bare --no-local "$S" "$W/$(bpath ashigaru1 tmp/sum2/_store.git)"
  local b="$W/$(bpath ashigaru1 tmp/blob/_store.git)"
  git init -q --bare -b main "$b"
  echo held | git -C "$b" hash-object -w --stdin >/dev/null
  old "$W/cmd${N}_ashigaru1"
  run gc
  [ "$status" -eq 0 ]
  log_line "$(bpath ashigaru1 tmp/edge/_store.git)" | grep -q '消す予定'
  kept_as ashigaru1 tmp/big/_store.git '中身が 64KB を超える'
  kept_as ashigaru1 tmp/sum2/_store.git '中身が 64KB を超える'
  kept_as ashigaru1 tmp/blob/_store.git 'commit が無いのに object が在る'
}

# a ref that holds a commit of an author not of the test form, as a stash of a person would
other_stash() { # bare, ref
  git -C "$1" update-ref "$2" "$(GIT_AUTHOR_EMAIL=someone@corp.co.jp git -C "$1" commit-tree 'main^{tree}' -p main -m s)"
}

@test "bare: a stash, a hook, a worktree, borrowed objects, a link, a strange file or a broken object keeps it" {
  done_seat ashigaru1
  local n d
  for n in stash deep packed hook info log worktree alt link odd inobj inpack broken lost; do mkbare ashigaru1 "tmp/$n/_store.git"; done
  d="$W/cmd${N}_ashigaru1/tmp"
  other_stash "$d/stash/_store.git" refs/stash
  other_stash "$d/deep/_store.git" refs/keep/a/stash/0
  other_stash "$d/packed/_store.git" refs/stash
  git -C "$d/packed/_store.git" pack-refs --all
  mkdir -p "$d/hook/_store.git/hooks"; echo 'echo 1' >"$d/hook/_store.git/hooks/pre-receive"
  echo x >"$d/info/_store.git/info/attributes"
  mkdir -p "$d/log/_store.git/logs"; echo x >"$d/log/_store.git/logs/HEAD"
  mkdir -p "$d/worktree/_store.git/worktrees/w"
  printf '%s\n' "$S/.git/objects" >"$d/alt/_store.git/objects/info/alternates"
  ln -s HEAD "$d/link/_store.git/description.link"
  echo x >"$d/odd/_store.git/notes-by-hand"
  echo x >"$d/inobj/_store.git/objects/notes.txt"
  echo x >"$d/inpack/_store.git/objects/pack/notes.txt"
  mkdir -p "$d/broken/_store.git/objects/ab"; echo junk >"$d/broken/_store.git/objects/ab/$(printf '%038d' 1)"
  printf '%040d\n' 1 >"$d/lost/_store.git/refs/heads/gone"
  old "$W/cmd${N}_ashigaru1"
  run gc
  [ "$status" -eq 0 ]
  kept_as ashigaru1 tmp/stash/_store.git '試験の形でない作者が在る'
  kept_as ashigaru1 tmp/deep/_store.git '試験の形でない作者が在る'
  kept_as ashigaru1 tmp/packed/_store.git '試験の形でない作者が在る'
  kept_as ashigaru1 tmp/hook/_store.git '手で置いた hook が在る'
  kept_as ashigaru1 tmp/info/_store.git 'info に見知らぬ物が在る'
  kept_as ashigaru1 tmp/log/_store.git 'reflog が在る'
  kept_as ashigaru1 tmp/worktree/_store.git 'worktree の親'
  kept_as ashigaru1 tmp/alt/_store.git '中身をほかから借りている'
  kept_as ashigaru1 tmp/link/_store.git '中に link が在る'
  kept_as ashigaru1 tmp/odd/_store.git '見知らぬ物が在る (notes-by-hand)'
  kept_as ashigaru1 tmp/inobj/_store.git 'objects に見知らぬ物が在る'
  kept_as ashigaru1 tmp/inpack/_store.git 'objects に見知らぬ物が在る'
  kept_as ashigaru1 tmp/broken/_store.git 'git が中を読めない写し (bare)'
  kept_as ashigaru1 tmp/lost/_store.git 'git fsck が失敗'
}

@test "bare: another name, a place outside tmp/ and unfinished work keep it" {
  done_seat ashigaru1
  mkbare ashigaru1 tmp/x/main.git
  mkbare ashigaru1 keep/_store.git
  mkbare ashigaru1 _store.git
  mkbare ashigaru3
  old "$W/cmd${N}_ashigaru1" "$W/cmd${N}_ashigaru3"
  run gc
  [ "$status" -eq 0 ]
  kept_as ashigaru1 tmp/x/main.git 'git が中を読めない写し (bare)'
  kept_as ashigaru1 keep/_store.git 'git が中を読めない写し (bare)'
  kept_as ashigaru1 _store.git 'git が中を読めない写し (bare)'
  log_line "$(bpath ashigaru3)" | grep -q '残した'
}

@test "bare: a file a report points at is moved out before the bare goes" {
  done_seat ashigaru1
  mkbare ashigaru1
  printf 'evidence: .work/%s/config\n' "$(bpath ashigaru1)" >>"$R/queue/reports/ashigaru1_report_subtask_ashigaru1.yaml"
  want=$(sha256sum "$B/config" | cut -d' ' -f1)
  old "$W/cmd${N}_ashigaru1"
  list_and_approve
  approve_form "$(log_of)" bare
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$B" ]
  [ "$(sha256sum "$(ev_of)/tmp/x/_store.git/config" | cut -d' ' -f1)" = "$want" ]
}

@test "a run without --apply sends nothing to the elder or the reviewer, a removing run that stops still does" {
  finished ashigaru1
  run gc
  [ "$status" -eq 0 ]
  log_line "cmd${N}_ashigaru1/tree" | grep -q '消す予定'
  [ ! -e "$SENT" ]
  [ ! -e "$LORD" ]
  run gc --apply
  [ "$status" -eq 0 ]
  grep -q '軍師の合格の記しが無い' "$SENT"
  [ "$(wc -l <"$SENT")" -eq 1 ]
}

# one approved removing run: an ordinary bare beside them goes, the named ones stay for the reason given
stays_beside_an_ordinary_one() { # words of the reason, copy path... (all of ashigaru1)
  local why="$1" p o=tmp/ordinary/_store.git
  shift
  mkbare ashigaru1 "$o"
  old "$W/cmd${N}_ashigaru1"
  run gc
  [ "$status" -eq 0 ]
  log_line "$(bpath ashigaru1 "$o")" | grep -q '消す予定'
  approve_form "$(log_of)" bare
  run gc --apply
  [ "$status" -eq 0 ]
  [ ! -e "$W/$(bpath ashigaru1 "$o")" ]
  for p in "$@"; do
    [ -d "$W/$(bpath ashigaru1 "$p")" ]
    kept_as ashigaru1 "$p" "$why"
  done
}

@test "bare: a replace ref does not hide an author that is not of the test form" {
  done_seat ashigaru1
  mkbare ashigaru1 tmp/replaced/_store.git someone@corp.co.jp
  local real fake
  real=$(git -C "$B" rev-parse HEAD)
  fake=$(git -C "$B" commit-tree "$(git -C "$B" rev-parse 'HEAD^{tree}')" -m fake)
  git -C "$B" replace "$real" "$fake"
  # read through the ref, the author looks like a test one
  [ "$(git -C "$B" log -1 --format=%ae "$real")" = t@example.invalid ]
  stays_beside_an_ordinary_one '試験の形でない作者が在る' tmp/replaced/_store.git
}

@test "bare: an address with a test domain but no name or no @ keeps it" {
  done_seat ashigaru1
  mkbare ashigaru1 tmp/noname/_store.git @example.invalid
  [ "$(git -C "$B" log -1 --format=%ae)" = @example.invalid ]
  mkbare ashigaru1 tmp/noat/_store.git someone.test
  [ "$(git -C "$B" log -1 --format=%ae)" = someone.test ]
  stays_beside_an_ordinary_one '試験の形でない作者が在る' tmp/noname/_store.git tmp/noat/_store.git
}

@test "bare: a stash below another ref name keeps it when it is only in packed-refs" {
  done_seat ashigaru1
  local n ref
  for n in nested:refs/keep/a/stash deeper:refs/keep/a/b/stash/r; do
    ref=${n#*:}
    mkbare ashigaru1 "tmp/${n%%:*}/_store.git"
    other_stash "$B" "$ref"
    git -C "$B" pack-refs --all
    [ -z "$(find "$B/refs" -name stash)" ]
    grep -q " $ref\$" "$B/packed-refs"
  done
  stays_beside_an_ordinary_one '試験の形でない作者が在る' tmp/nested/_store.git tmp/deeper/_store.git
}

@test "bare: a dir below hooks keeps it, empty or holding only a sample name" {
  done_seat ashigaru1
  mkbare ashigaru1 tmp/hooksub/_store.git
  mkdir -p "$B/hooks/sub"
  echo x >"$B/hooks/sub/a.sample"
  mkbare ashigaru1 tmp/hookdir/_store.git
  mkdir -p "$B/hooks/emptydir"
  stays_beside_an_ordinary_one '手で置いた hook が在る' tmp/hooksub/_store.git tmp/hookdir/_store.git
}

# ---- 印が書けない・読めない時の、途絶えの知らせの上限 (cmd_541) -------------------
# looks <始まりの 時:分> <回の数> : 偽の時計で 5 分ごとに stale を打つ (成功は大昔=ずっと途絶え)。
# FC_FULL=1 で 2 つ目の控えは開けても書けない。返り = 殿への通の数
looks() {
  L="$R/logs/finished_copies"
  printf '#!/usr/bin/env bash\necho "$1" >>"%s"\n' "$BATS_TEST_TMPDIR/lord_cap" >"$BATS_TEST_TMPDIR/ntfy_cap"
  chmod +x "$BATS_TEST_TMPDIR/ntfy_cap"
  printf 'features:\n  finished_copies: on\n' >"$R/config/cap_settings.yaml"
  echo 1 >"$L/last_ok"
  FINISHED_COPIES_LOGDIR="$L" FINISHED_COPIES_SETTINGS="$R/config/cap_settings.yaml" FINISHED_COPIES_NTFY="$BATS_TEST_TMPDIR/ntfy_cap" \
    python3 - "$R/scripts/finished_copies.py" "$@" <<'PY'
import datetime, importlib.util, os, sys, time
sys.path.insert(0, os.path.dirname(sys.argv[1]))
spec = importlib.util.spec_from_file_location("fc", sys.argv[1]); fc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fc)
h, m = map(int, sys.argv[2].split(":")); start = h * 60 + m
clock = ["00:00"]
real_form = time.strftime
time.strftime = lambda form, *a: clock[0] if form == "%H:%M" else real_form(form, *a)
if os.environ.get("FC_FULL"):
    real = os.write
    def write(fd, data):
        if os.readlink("/proc/self/fd/%d" % fd).startswith(os.environ["NOTICE_CAP_SPARE"]):
            raise OSError(28, "full")
        return real(fd, data)
    os.write = write
for i in range(int(sys.argv[3])):
    clock[0] = "%02d:%02d" % divmod(start + i * 5, 60)
    try:
        fc.stale(None)
    except OSError:
        pass    # 印を書けなければ今までどおり落ちる
PY
  if [ -f "$BATS_TEST_TMPDIR/lord_cap" ]; then wc -l <"$BATS_TEST_TMPDIR/lord_cap" | tr -d ' '; else echo 0; fi
}
told() { mkdir -p "$R/logs/finished_copies"; echo 2000-01-01 >"$R/logs/finished_copies/told_stale"; chmod "$1" "$R/logs/finished_copies/told_stale"; }

@test "stale cap: mark writable: one notice a day" {
  told 644
  got="$(looks 00:00 288)"; echo "stale, writable: $got" >&3
  [ "$got" = 1 ]
}

@test "stale cap: mark not writable: still one" {
  told 400
  got="$(looks 00:00 288)"; echo "stale, not writable: $got" >&3
  [ "$got" = 1 ]
}

@test "stale cap: mark not readable: still one" {
  told 200
  got="$(looks 00:00 288)"; echo "stale, not readable: $got" >&3
  [ "$got" = 1 ]
}

@test "stale cap: neither record usable: the 09:00 and 09:05 looks only" {
  told 400; : >"$NOTICE_CAP_SPARE"
  got="$(looks 00:00 288)"; echo "stale, neither: $got" >&3
  [ "$got" = 2 ]
}

@test "stale cap: the second record opens but cannot be written: the 09:00 and 09:05 looks only" {
  told 400
  got="$(FC_FULL=1 looks 00:00 288)"; echo "stale, second record full: $got" >&3
  [ "$got" = 2 ]
}

@test "stale cap: the notice of a failed run is not held to the clock window" {
  L="$R/logs/finished_copies"; mkdir -p "$L"; : >"$NOTICE_CAP_SPARE"
  echo 2000-01-01 >"$L/told_failed"; chmod 400 "$L/told_failed"    # 失敗の知らせの印も書けない
  printf '#!/usr/bin/env bash\necho "$1" >>"%s"\n' "$BATS_TEST_TMPDIR/lord_cap" >"$BATS_TEST_TMPDIR/ntfy_cap"
  chmod +x "$BATS_TEST_TMPDIR/ntfy_cap"
  FINISHED_COPIES_NTFY="$BATS_TEST_TMPDIR/ntfy_cap" FINISHED_COPIES_LOGDIR="$R/logs/finished_copies" \
    python3 -c 'import sys, time; sys.path.insert(0, sys.argv[1]); import finished_copies as f
time.strftime = lambda form, *a: "12:00"
f.tell_lord("failed", "x")' "$R/scripts" || true    # 印を書けなければ今までどおり落ちる
  [ "$(wc -l <"$BATS_TEST_TMPDIR/lord_cap")" -eq 1 ]
}
