#!/usr/bin/env bats
# cmd_541: per-task cleanup (schedule-daily -> task_gc.py tick -> work_gc.sh --place).
# Everything runs in a fake root under BATS_TEST_TMPDIR. Nothing here calls rm; BATS removes BATS_TEST_TMPDIR itself.
# The two cmd numbers C1/C2 are made up and differ for every run (95/96 + the pid of this bats run), so two runs at the
# same time do not take each other for a user of their places, and no real directory can be confused with the fixtures.

# The process check matches .work/<place name> in the arguments of any process, and every test here uses the same names,
# so a git or find of one test would look like a user of the place of another: run the tests of this file one by one.
setup_file() { export BATS_NO_PARALLELIZE_WITHIN_FILE=true; }

setup() {
  C1="95$BATS_ROOT_PID" C2="96$BATS_ROOT_PID"
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  R="$BATS_TEST_TMPDIR/root"
  export TASK_GC_ROOT="$R" WORK_GC_ROOT="$R" WORK_GC_SESSIONS_DIR="$BATS_TEST_TMPDIR/sessions"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  mkdir -p "$R/scripts" "$R/config" "$R/queue/tasks" "$R/queue/reports" "$R/.work"
  cp "$REPO/scripts/work_gc.sh" "$REPO/scripts/task_gc.py" "$R/scripts/"
  # fake ledger tool: records its arguments (the real one is made elsewhere)
  cat >"$R/scripts/kept_copies.py" <<'EOF'
import sys
with open('ledger.log', 'a') as f:
    f.write(' '.join(sys.argv[1:]) + '\n')
EOF
  flag on
  W="$R/.work/cmd${C1}_ashigaru6"
  G="$R/.work/cmd${C1}_gunshi"
  fill_place "$W"
  fill_place "$G"
}

teardown() { chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true; }

flag() { printf 'features:\n  task_gc: %s\n' "$1" >"$R/config/settings.yaml"; }

fill_place() {
  mkdir -p "$1/tmp/x" "$1/node_modules/a"
  echo scratch >"$1/tmp/x/f"
  echo dep >"$1/node_modules/a/i.js"
  echo proof >"$1/result.txt"
}

task() { # agent task_id cmd status [qc]
  { printf 'task:\n  task_id: %s\n  parent_cmd: %s\n  status: %s\n' "$2" "$3" "$4"
    [ -z "${5:-}" ] || printf '  qc: %s\n' "$5"
    printf '  description: |\n    work\n    qc: none\n'; } >"$R/queue/tasks/$1.yaml"
}

qc_report() { # qc_task_id worker worker_task_id decision
  printf 'worker_id: gunshi\ntask_id: %s\nparent_cmd: cmd_'"${C1}"'\nresult:\n  ashigaru_task_id: %s\n  ashigaru_worker_id: %s\n  qa_decision: %s\n' \
    "$1" "$3" "$2" "$4" >"$R/queue/reports/gunshi_report_$1.yaml"
}

make_clone() { # path : a clean clone whose origin is outside .work
  local o="$BATS_TEST_TMPDIR/origin_${1##*/}.git" s="$BATS_TEST_TMPDIR/seed_${1##*/}"
  git init -q -b main "$s"
  echo a >"$s/a.txt"
  git -C "$s" add a.txt
  git -C "$s" commit -q -m init
  git clone -q --bare "$s" "$o"
  git clone -q "$o" "$1"
}

gc() { python3 -I "$R/scripts/task_gc.py" "$@"; }

report() { # seat task_id cmd [redo_of]
  { printf 'worker_id: %s\ntask_id: %s\nparent_cmd: %s\nstatus: done\n' "$1" "$2" "$3"
    [ -z "${4:-}" ] || printf 'redo_of: %s\n' "$4"; } >"$R/queue/reports/$1_report_$2.yaml"
}

# the worker reported, the checker answered without a task of its own, then the periodic look
pass_qc() { # [decision]
  task ashigaru6 sub_a cmd_${C1} done
  report ashigaru6 sub_a cmd_${C1}
  qc_report qc_a ashigaru6 sub_a "${1:-pass}"
  run gc tick
  [ "$status" -eq 0 ]
}

old() { find "$@" -exec touch -h -d '2 days ago' {} +; }
# the daily look is work_gc.sh --daily. A change time cannot be set on a fixture: it is told that two days have passed.
daily() { WORK_GC_NOW=$(($(date +%s) + 172800)) bash "$R/scripts/work_gc.sh" --apply --daily; }
fresh() { find "$@" -exec touch -h -d '+47 hours' {} +; }
# runs a line while the borrower scan walks (the scan is the only caller of "timeout" with info/alternates)
scan_hook() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/bash\ncase "$*" in *info/alternates*) %s ;; esac\nexec %s "$@"\n' "$1" "$(command -v timeout)" \
    >"$BATS_TEST_TMPDIR/bin/timeout"
  chmod +x "$BATS_TEST_TMPDIR/bin/timeout"
}
gone() { [ ! -e "$1/tmp/x" ] && [ ! -e "$1/node_modules" ]; }
intact() { [ -f "$1/tmp/x/f" ] && [ -f "$1/node_modules/a/i.js" ] && [ -f "$1/result.txt" ]; }
board() { printf '# board\n最終更新: x\n\nbody\n' >"$R/dashboard.md"; }
marks() { grep -c 'task_gc 失敗' "$R/dashboard.md" || true; }

@test "flag off: nothing is read or removed" {
  flag off
  pass_qc
  intact "$W"
  [ ! -e "$R/logs" ]
}

@test "flag missing means off" {
  printf 'features:\n  other: on\n' >"$R/config/settings.yaml"
  pass_qc
  intact "$W"
}

@test "flag dry-run: listed but not removed, ledger untouched" {
  flag dry-run
  pass_qc
  intact "$W"
  grep -q '消す予定' "$R"/logs/work_gc/*.tsv
  [ ! -e "$R/ledger.log" ]
}

@test "S4: flag on without scripts/kept_copies.py removes nothing and says so" {
  board
  mv "$R/scripts/kept_copies.py" "$R/kept.off"
  pass_qc
  intact "$W"
  [ "$(marks)" -eq 1 ]
  [ ! -e "$R/logs/task_gc/seen" ]
  mv "$R/kept.off" "$R/scripts/kept_copies.py"
  gc tick
  gone "$W"
  [ "$(marks)" -eq 0 ]
}

@test "no review report: tick removes nothing, fresh things also stay in the daily look" {
  task ashigaru6 sub_a cmd_${C1} done
  report ashigaru6 sub_a cmd_${C1}
  gc tick
  bash "$R/scripts/work_gc.sh" --apply --daily
  intact "$W"
  intact "$G"
}

@test "G2 PASS given without a gunshi task: the worker's rebuildable things go, evidence stays" {
  make_clone "$W/clone"
  pass_qc pass
  gone "$W"
  [ ! -e "$W/clone" ]
  [ -f "$W/result.txt" ]
  grep -qx 'drop --path cmd'"${C1}"'_ashigaru6/tmp' "$R/ledger.log"
}

@test "done.sh is not a trigger any more" {
  cp "$REPO/scripts/done.sh" "$R/scripts/"
  task ashigaru6 sub_a cmd_${C1} assigned none
  run env DONE_ROOT="$R" bash "$R/scripts/done.sh" task ashigaru6 sub_a
  [ "$status" -eq 0 ]
  intact "$W"
  [ ! -e "$R/logs/task_gc" ]
}

@test "FAIL keeps both places" {
  pass_qc fail
  intact "$W"
  intact "$G"
}

@test "a newer FAIL report for the same task beats an older PASS" {
  qc_report qc_old ashigaru6 sub_a pass
  touch -d '2 hours ago' "$R/queue/reports/gunshi_report_qc_old.yaml"
  pass_qc fail
  intact "$W"
  intact "$G"
}

@test "T4: the ten minute look never touches the checker's place, busy or not" {
  pass_qc
  gone "$W"
  intact "$G"
  task gunshi qc_b cmd_${C1} done
  touch "$R/queue/reports/gunshi_report_qc_a.yaml"
  gc tick
  intact "$G"
}

@test "G1 PASS of a later task while an earlier one of the same cmd still waits: stays" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_b cmd_${C1}
  task ashigaru6 sub_b cmd_${C1} done
  qc_report qc_b ashigaru6 sub_b pass
  gc tick
  intact "$W"
}

@test "G1b an earlier task FAILED, a later one passes, worker already on another cmd: stays" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_b cmd_${C1}
  qc_report qc_a ashigaru6 sub_a fail
  qc_report qc_b ashigaru6 sub_b pass
  task ashigaru6 sub_z cmd_${C2} in_progress
  gc tick
  intact "$W"
}

@test "an unsuffixed <seat>_report.yaml counts too" {
  printf 'worker_id: ashigaru6\ntask_id: sub_0\nparent_cmd: cmd_'"${C1}"'\n' >"$R/queue/reports/ashigaru6_report.yaml"
  pass_qc
  intact "$W"
}

@test "redo_of in the later report takes the old FAIL out" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_r cmd_${C1} sub_a
  qc_report qc_a ashigaru6 sub_a fail
  qc_report qc_r ashigaru6 sub_r pass
  task ashigaru6 sub_z cmd_${C2} in_progress
  gc tick
  gone "$W"
}

@test "redo_of of the task file is remembered after the seat moved on" {
  report ashigaru6 sub_a cmd_${C1}
  qc_report qc_a ashigaru6 sub_a fail
  printf 'task:\n  task_id: sub_r\n  parent_cmd: cmd_'"${C1}"'\n  redo_of: sub_a\n  status: assigned\n' >"$R/queue/tasks/ashigaru6.yaml"
  gc tick
  intact "$W"
  report ashigaru6 sub_r cmd_${C1}
  task ashigaru6 sub_z cmd_${C2} in_progress
  qc_report qc_r ashigaru6 sub_r pass
  gc tick
  gone "$W"
}

@test "a redo_of of a task that never reported and is not current takes nothing out" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_b cmd_${C1}
  qc_report qc_a ashigaru6 sub_a fail
  mkdir -p "$R/logs/task_gc"
  printf 'ashigaru6\tsub_x\tsub_a\n' >"$R/logs/task_gc/redo_of.tsv"
  qc_report qc_b ashigaru6 sub_b pass
  gc tick
  intact "$W"
}

@test "supersedes of a review report takes a task out (inline and block list)" {
  report ashigaru6 sub_m cmd_${C1}
  report ashigaru6 sub_n cmd_${C1}
  report ashigaru6 sub_a cmd_${C1}
  task ashigaru6 sub_z cmd_${C2} in_progress
  qc_report qc_a ashigaru6 sub_a pass
  printf '  supersedes: [sub_m]\n' >>"$R/queue/reports/gunshi_report_qc_a.yaml"
  gc tick
  intact "$W"    # sub_n still waits
  printf '  supersedes:\n    - sub_m\n    - sub_n\n' >"$R/queue/reports/gunshi_report_qc_s.yaml"
  touch "$R/queue/reports/gunshi_report_qc_a.yaml"
  gc tick
  gone "$W"
}

@test "one review report for two tasks passes both" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_a2 cmd_${C1}
  task ashigaru6 sub_a2 cmd_${C1} done
  qc_report qc_two ashigaru6 'sub_a, sub_a2' pass
  gc tick
  gone "$W"
}

@test "qc: none of the current task does not block the PASS of an earlier one" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_n cmd_${C1}
  task ashigaru6 sub_n cmd_${C1} done none
  qc_report qc_a ashigaru6 sub_a pass
  gc tick
  gone "$W"
}

# ── qc: none stays known after the seat moved on (cmd_541) ──

notes() { cat "$R/logs/task_gc/qc_none.tsv" 2>/dev/null || true; }
# sub_n is a qc: none task that reported; one tick while it is current, then the next task of the same cmd
qc_none_then_moved() {
  report ashigaru6 sub_n cmd_${C1}
  task ashigaru6 sub_n cmd_${C1} done none
  gc tick
  task ashigaru6 sub_b cmd_${C1} done
  report ashigaru6 sub_b cmd_${C1}
}

@test "qc: none is still known after the next task of the same cmd: the PASS of that one cleans" {
  qc_none_then_moved
  qc_report qc_b ashigaru6 sub_b pass
  gc tick
  gone "$W"
  run gc waiting ashigaru6 ${C1}
  [ "$status" -eq 1 ]
}

@test "qc: none: without a tick while it was current nothing is known and the place stays" {
  report ashigaru6 sub_n cmd_${C1}
  task ashigaru6 sub_n cmd_${C1} done none
  task ashigaru6 sub_b cmd_${C1} done
  report ashigaru6 sub_b cmd_${C1}
  qc_report qc_b ashigaru6 sub_b pass
  gc tick
  intact "$W"
}

@test "qc: none: the same task id dispatched again without it keeps, while current and after" {
  qc_none_then_moved
  gc tick
  task ashigaru6 sub_n cmd_${C1} done
  qc_report qc_b ashigaru6 sub_b pass   # only sub_n can be waiting now
  run gc waiting ashigaru6 ${C1}      # before any tick: the task file of today wins over the note
  [ "$output" = sub_n ]
  gc tick
  [ -z "$(notes)" ]
  task ashigaru6 sub_b cmd_${C1} done
  gc tick
  intact "$W"
  run gc waiting ashigaru6 ${C1}
  [ "$output" = sub_n ]
}

@test "qc: none: dispatched again and moved on between two ticks: the rewritten report keeps" {
  qc_none_then_moved
  gc tick                                              # the note takes the time of the report
  old "$R/queue/reports/ashigaru6_report_sub_n.yaml"   # written again: another time than the noted one
  qc_report qc_b ashigaru6 sub_b pass                  # only sub_n can be waiting now
  run gc waiting ashigaru6 ${C1}
  [ "$output" = sub_n ]
  gc tick
  [ -z "$(notes)" ]
  gc tick
  intact "$W"
}

@test "qc: none: a note does not outweigh a verdict" {
  qc_none_then_moved
  qc_report qc_n ashigaru6 sub_n fail
  qc_report qc_b ashigaru6 sub_b pass
  gc tick
  intact "$W"
}

@test "qc: none: lines do not pile up, and go when the report is archived" {
  local i
  qc_none_then_moved
  for i in 1 2 3; do gc tick; done
  [ "$(notes | wc -l)" -eq 1 ]
  mv "$R/queue/reports/ashigaru6_report_sub_n.yaml" "$BATS_TEST_TMPDIR/archived.yaml"   # what slim_yaml does at close
  gc tick
  [ -z "$(notes)" ]
}

@test "qc: none: a task that never reported leaves no line behind" {
  task ashigaru6 sub_n cmd_${C1} done none
  gc tick
  [ "$(notes | wc -l)" -eq 1 ]
  task ashigaru6 sub_b cmd_${C1} done
  gc tick
  [ -z "$(notes)" ]
}

@test "qc: none: a broken note file keeps, and is written clean again" {
  qc_none_then_moved
  gc tick
  local good; good="$(notes)"
  qc_report qc_b ashigaru6 sub_b pass   # only sub_n can be waiting now
  run gc waiting ashigaru6 ${C1}
  [ "$status" -eq 1 ]                   # the good note answers for sub_n
  local bad
  for bad in 'garbage' "${good%?????}" "${good%$'\t'*}" "$good"$'\n'"ashigaru6"$'\t'"sub_n"$'\t'"1.0"; do
    printf '%s\n' "$bad" >"$R/logs/task_gc/qc_none.tsv"
    run gc waiting ashigaru6 ${C1}
    [ "$output" = sub_n ]
  done
  gc tick
  intact "$W"
  [ -z "$(notes)" ]
}

@test "qc: none: a note file that cannot be read or written removes nothing" {
  report ashigaru6 sub_n cmd_${C1}
  report ashigaru6 sub_b cmd_${C1}
  task ashigaru6 sub_n cmd_${C1} done none
  mkdir -p "$R/logs/task_gc/qc_none.tsv"
  qc_report qc_b ashigaru6 sub_b pass
  run gc tick
  [ "$status" -eq 0 ]
  intact "$W"
}

@test "qc: none: waiting writes no note" {
  report ashigaru6 sub_n cmd_${C1}
  task ashigaru6 sub_n cmd_${C1} done none
  run gc waiting ashigaru6 ${C1}
  [ "$status" -eq 1 ]
  [ ! -e "$R/logs" ]
}

@test "a qc line inside the description does not count as qc: none" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_b cmd_${C1}
  task ashigaru6 sub_a cmd_${C1} done
  qc_report qc_b ashigaru6 sub_b pass
  gc tick
  intact "$W"
}

@test "the checker waits while a fresh report of that cmd has no answer" {
  report ashigaru2 sub_q cmd_${C1}
  run gc waiting gunshi ${C1}
  [ "$status" -eq 0 ]
  [ "$output" = 'ashigaru2 sub_q' ]
  old "$R/queue/reports/ashigaru2_report_sub_q.yaml"
  run gc waiting gunshi ${C1}
  [ "$status" -eq 1 ]
}

@test "tick reads only reports newer than its last look, the first one looks back a day" {
  report ashigaru6 sub_a cmd_${C1}
  qc_report qc_a ashigaru6 sub_a pass
  old "$R/queue/reports/gunshi_report_qc_a.yaml"
  task ashigaru6 sub_a cmd_${C1} done
  gc tick
  intact "$W"
  touch "$R/queue/reports/gunshi_report_qc_a.yaml"
  gc tick
  gone "$W"
  fill_place "$W"
  gc tick
  intact "$W"
}

@test "tick: while another work_gc runs (exit 3) the report is kept for the next tick" {
  mv "$R/scripts/work_gc.sh" "$R/work_gc.real"
  printf 'exit 3\n' >"$R/scripts/work_gc.sh"
  board
  pass_qc
  intact "$W"
  [ "$(marks)" -eq 0 ]
  mv "$R/work_gc.real" "$R/scripts/work_gc.sh"
  gc tick
  gone "$W"
}

@test "daily: while another work_gc runs (exit 3) there is no stamp, and the next call sweeps" {
  cp "$REPO/scripts/work_gc_boot.sh" "$R/scripts/"
  printf 'features:\n  work_gc: on\n  work_gc_daily: on\n' >"$R/config/settings.yaml"
  mv "$R/scripts/work_gc.sh" "$R/scripts/work_gc.real.sh"
  cat >"$R/scripts/work_gc.sh" <<'EOF'
d="$(dirname "$0")"
if [ ! -e "$d/busy.once" ]; then : >"$d/busy.once"; exit 3; fi
exec bash "$d/work_gc.real.sh" "$@"
EOF
  export WORK_GC_STAMP="$BATS_TEST_TMPDIR/stamp" WORK_GC_TODAY=2026-03-01 WORK_GC_NOW=$(($(date +%s) + 172800))
  bash "$R/scripts/work_gc_boot.sh" --daily
  intact "$W"
  [ ! -e "$WORK_GC_STAMP" ]
  bash "$R/scripts/work_gc_boot.sh" --daily
  gone "$W"
  [ -e "$WORK_GC_STAMP" ]
}

@test "tick gives way while another run of the script holds its lock" {
  mkdir -p "$R/logs/task_gc"
  # the lock is held until this test lets it go (at most two minutes), however slow the run under test is
  ( exec 7>>"$R/logs/task_gc/.lock"; flock 7; : >"$R/locked"
    for _ in $(seq 1 2400); do [ -e "$R/release" ] && break; sleep 0.05; done ) >/dev/null 2>&1 3>&- &
  local holder=$!
  for _ in $(seq 1 600); do [ -e "$R/locked" ] && break; sleep 0.05; done
  [ -e "$R/locked" ]
  pass_qc
  intact "$W"
  : >"$R/release"
  wait "$holder"
  gc tick
  gone "$W"
}

@test "other seats, other cmds and places without a seat name are not touched" {
  fill_place "$R/.work/cmd${C1}_ashigaru5"
  fill_place "$R/.work/cmd${C2}_ashigaru6"
  fill_place "$R/.work/cmd${C1}0_ashigaru6"
  fill_place "$R/.work/cmd${C1}_tools"
  pass_qc
  intact "$R/.work/cmd${C1}_ashigaru5"
  intact "$R/.work/cmd${C2}_ashigaru6"
  intact "$R/.work/cmd${C1}0_ashigaru6"
  intact "$R/.work/cmd${C1}_tools"
  gone "$W"
}

@test "unsaved, unpushed, stashed and gitlink copies stay and are written to the ledger" {
  make_clone "$W/dirty";    echo b >"$W/dirty/new.txt"
  make_clone "$W/tmp/unpushed"; git -C "$W/tmp/unpushed" commit -q --allow-empty -m local
  make_clone "$W/stashed";  echo c >>"$W/stashed/a.txt"; git -C "$W/stashed" stash -q
  make_clone "$W/linked"
  git -C "$W/linked" update-index --add --cacheinfo "160000,$(git -C "$W/linked" rev-parse HEAD),sub"
  git -C "$W/linked" commit -q -m link
  git -C "$W/linked" push -q origin main
  mkdir -p "$W/linked/sub"; echo work >"$W/linked/sub/unsaved"
  pass_qc
  [ -f "$W/dirty/new.txt" ]
  [ -d "$W/tmp/unpushed/.git" ]
  [ -d "$W/stashed/.git" ]
  [ -f "$W/linked/sub/unsaved" ]
  [ ! -e "$W/tmp/x" ]
  grep -q '^add --path cmd'"${C1}"'_ashigaru6/dirty --seat ashigaru6 --cmd cmd_'"${C1}"' --task sub_a --kind clone --reason ' "$R/ledger.log"
  grep -q '^add --path cmd'"${C1}"'_ashigaru6/tmp/unpushed ' "$R/ledger.log"
  grep -q '^add --path cmd'"${C1}"'_ashigaru6/stashed ' "$R/ledger.log"
  grep -q '^add --path cmd'"${C1}"'_ashigaru6/linked ' "$R/ledger.log"
}

# a process that holds something of a place until let_go. It has no fixed life time that a busy machine could outrun
# (it gives up by itself after 5 minutes), and the test goes on only once it is in place.
holding() { # what the process does before it says it is there
  ( eval "$1" && : >"$BATS_TEST_TMPDIR/held" && for _ in $(seq 1 3000); do [ ! -e "$BATS_TEST_TMPDIR/release" ] && [ -d "$BATS_TEST_TMPDIR" ] || break; sleep 0.1; done ) >/dev/null 2>&1 3>&- &
  for _ in $(seq 1 600); do [ -e "$BATS_TEST_TMPDIR/held" ] && return 0; sleep 0.1; done
  return 1
}
let_go() { : >"$BATS_TEST_TMPDIR/release"; wait; }

@test "a process working inside the place keeps the whole place" {
  fill_place "$W"_b
  holding 'cd "$W/tmp"'
  pass_qc
  let_go    # the next test must not see this process
  intact "$W"
  gone "$W"_b
  grep -q '^add --path cmd'"${C1}"'_ashigaru6 .*--reason 開いている process' "$R/ledger.log"
}

@test "a process holding a file of the place open keeps it" {
  holding 'exec 7<"$W/result.txt"'
  pass_qc
  let_go
  intact "$W"
  grep -q '^add --path cmd'"${C1}"'_ashigaru6 .*--reason 開いている process' "$R/ledger.log"
}

@test "a process given a relative path of the place keeps it" {
  # its own place name: the argument is matched by name, so under -j it must not look like the other tests' places
  rel="$R/.work/cmd${C1}_ashigaru6_rel"
  fill_place "$rel"
  # the process stands in the root, not in the place: only the argument ($0 of its shell) names the place
  ( cd "$R" && exec bash -c ': >"$1"; for _ in $(seq 1 3000); do [ -e "$2" ] && break; sleep 0.1; done' \
    .work/cmd${C1}_ashigaru6_rel/run.py "$BATS_TEST_TMPDIR/held" "$BATS_TEST_TMPDIR/release" ) >/dev/null 2>&1 3>&- &
  for _ in $(seq 1 600); do [ -e "$BATS_TEST_TMPDIR/held" ] && break; sleep 0.1; done
  [ -e "$BATS_TEST_TMPDIR/held" ]
  pass_qc
  let_go
  intact "$rel"
  gone "$W"
  grep -q '^add --path cmd'"${C1}"'_ashigaru6_rel .*--reason 開いている process' "$R/ledger.log"
}

@test "an active task of another seat naming the place keeps it" {
  printf 'task:\n  task_id: other\n  parent_cmd: cmd_'"${C2}"'\n  status: in_progress\n  description: |\n    read .work/cmd'"${C1}"'_ashigaru6/tmp\n' \
    >"$R/queue/tasks/ashigaru2.yaml"
  fill_place "$W"_b
  pass_qc
  intact "$W"
  gone "$W"_b
}

@test "the seat's next task in the same cmd is running: keep (even without naming the place)" {
  qc_report qc_a ashigaru6 sub_a pass
  task ashigaru6 sub_b cmd_${C1} assigned
  gc tick
  intact "$W"
}

@test "the seat's next task in the same cmd is done but not checked: keep" {
  qc_report qc_a ashigaru6 sub_a pass
  task ashigaru6 sub_b cmd_${C1} done
  gc tick
  intact "$W"
}

@test "daily: the checker's place stays while the checker works on that cmd (even without naming it)" {
  old "$G"
  task gunshi qc_b cmd_${C1} in_progress
  run daily
  [ "$status" -eq 0 ]
  intact "$G"
  task gunshi qc_b cmd_${C1} done
  daily
  gone "$G"
}

@test "T2: only tick and waiting are taken: there is no daily look here and no range can be given" {
  old "$W"
  run gc daily
  [ "$status" -eq 2 ]
  run gc task ashigaru6 sub_a
  [ "$status" -eq 2 ]
  run gc clean cmd${C1}_ashigaru6
  [ "$status" -eq 2 ]
  run gc tick cmd${C1}_ashigaru6
  [ "$status" -eq 2 ]
  intact "$W"
}

@test "_keep and a place that is itself a clone are left whole" {
  touch "$W/_keep"
  make_clone "$R/.work/cmd${C1}_ashigaru6_c"
  mkdir -p "$R/.work/cmd${C1}_ashigaru6_c/tmp"; echo s >"$R/.work/cmd${C1}_ashigaru6_c/tmp/s"
  pass_qc
  intact "$W"
  [ -f "$R/.work/cmd${C1}_ashigaru6_c/tmp/s" ]
  [ -f "$R/.work/cmd${C1}_ashigaru6_c/a.txt" ]
}

@test "a registered worktree stays, only tmp goes" {
  git init -q -b main "$R"
  git -C "$R" commit -q --allow-empty -m init
  git -C "$R" worktree add -q "$W/wt" -b side
  pass_qc
  [ -e "$W/wt/.git" ]
  [ ! -e "$W/tmp" ]
  [ -f "$W/node_modules/a/i.js" ]    # a place holding a worktree loses its tmp/ only
  grep -q '^add --path cmd'"${C1}"'_ashigaru6/wt .*--kind worktree ' "$R/ledger.log"
}

@test "the place directory itself and a db file at its root are never removed" {
  rm_free="$R/.work/cmd${C1}_ashigaru6_db"
  mkdir -p "$rm_free"; echo d >"$rm_free/vulnerability.db"
  only_tmp="$R/.work/cmd${C1}_ashigaru6_t"
  mkdir -p "$only_tmp/tmp"; echo s >"$only_tmp/tmp/s"
  pass_qc
  [ -f "$rm_free/vulnerability.db" ]
  [ ! -e "$only_tmp/tmp" ]
  [ -d "$only_tmp" ]
}

@test "work_gc --place takes only one seat place name, and --idle is gone" {
  for bad in cmd${C1}_tools cmd${C1} ../cmd${C1}_ashigaru6 cmd${C1}_ashigaru6/tmp cmd${C1}_ashigaru8 ""; do
    run bash "$R/scripts/work_gc.sh" --apply --place "$bad"
    [ "$status" -eq 2 ]
  done
  run bash "$R/scripts/work_gc.sh" --apply --place cmd${C1}_ashigaru6 --cmd ${C1}
  [ "$status" -eq 2 ]
  run bash "$R/scripts/work_gc.sh" --apply --place cmd${C1}_ashigaru6 --idle 5
  [ "$status" -eq 2 ]
  intact "$W"
}

@test "daily: places idle for a day are swept, busy ones are not" {
  old "$W"
  fresh "$G"
  fill_place "$R/.work/cmd${C2}_ashigaru2"
  old "$R/.work/cmd${C2}_ashigaru2"
  task ashigaru2 s cmd_${C2} in_progress
  run daily
  [ "$status" -eq 0 ]
  gone "$W"
  intact "$G"
  intact "$R/.work/cmd${C2}_ashigaru2"
}

@test "G3 long-open cmd: old leftovers beside one fresh file are taken by daily" {
  task ashigaru6 sub_z cmd_${C2} in_progress
  find "$W" -exec touch -h -d '10 days ago' {} +
  echo fresh >"$W/today.txt"
  fresh "$W/today.txt"
  daily
  gone "$W"
  [ -f "$W/today.txt" ]
}

@test "daily decides item by item: tmp children, copies and parts dirs" {
  mkdir -p "$W/tmp/new" "$W/vendor/b"; echo n >"$W/tmp/new/f"; echo v >"$W/vendor/b/v"
  echo loose >"$W/tmp/loose"
  make_clone "$W/oldclone"
  make_clone "$W/newclone"
  old "$W"
  echo n2 >"$W/tmp/new/g"
  echo v2 >"$W/vendor/b/w"
  fresh "$W/tmp/new/g" "$W/vendor/b/w" "$W/newclone/a.txt"
  daily
  [ ! -e "$W/tmp/x" ]
  [ ! -e "$W/tmp/loose" ]
  [ ! -e "$W/node_modules" ]
  [ ! -e "$W/oldclone" ]
  [ -f "$W/tmp/new/f" ]
  [ -f "$W/vendor/b/v" ]
  [ -d "$W/newclone/.git" ]
}

@test "daily: a dir made today with old files inside stays" {
  old "$W"
  mkdir "$W/tmp/x/just_made"
  fresh "$W/tmp/x/just_made"
  daily
  [ -f "$W/tmp/x/f" ]
  [ ! -e "$W/node_modules" ]
}

@test "daily: an old clone inside a fresh tmp child goes on its own" {
  make_clone "$W/tmp/x/repo"
  old "$W"
  echo n >"$W/tmp/x/new"
  fresh "$W/tmp/x/new"
  daily
  [ ! -e "$W/tmp/x/repo" ]
  [ -f "$W/tmp/x/f" ]
  [ -f "$W/tmp/x/new" ]
}

@test "daily: tmp that is itself a changed copy is not split apart" {
  make_clone "$W/clone"
  mv "$W/tmp" "$W/tmp_old"
  mv "$W/clone" "$W/tmp"
  mkdir "$W/tmp/sub"; echo unsaved >"$W/tmp/sub/work"
  old "$W"
  daily
  [ -f "$W/tmp/sub/work" ]
  [ -d "$W/tmp/.git" ]
}

# A lends to B (git clone --shared); both are clean and have an outside origin
lend() { # dir suffix
  mkdir -p "$1"
  make_clone "$1/A_$2"
  git clone -q --shared "$1/A_$2" "$1/B_$2"
  git -C "$1/B_$2" remote set-url origin "$BATS_TEST_TMPDIR/origin_A_$2.git"
}

@test "E1: a fresh borrower keeps the old copy it borrows from, under tmp/ and in another dir" {
  lend "$W/tmp" t
  lend "$W/work" w
  old "$W"
  fresh "$W/tmp/B_t/a.txt" "$W/work/B_w/a.txt"
  daily
  [ -d "$W/tmp/A_t/.git" ]
  [ -d "$W/work/A_w/.git" ]
  git -C "$W/tmp/B_t" log -1 --oneline
  git -C "$W/work/B_w" log -1 --oneline
  [ ! -e "$W/node_modules" ]    # the rest of the place is still cleaned
}

@test "E1: an old borrower and an old lender both go" {
  lend "$W/tmp" t
  lend "$W/work" w
  old "$W"
  daily
  [ ! -e "$W/tmp/A_t" ]
  [ ! -e "$W/tmp/B_t" ]
  [ ! -e "$W/work/A_w" ]
  [ ! -e "$W/work/B_w" ]
}

@test "E1: a change made after the age check, during the borrower scan, removes nothing in that place" {
  lend "$W/work" w
  old "$W"
  mkdir "$BATS_TEST_TMPDIR/bin"
  cat >"$BATS_TEST_TMPDIR/bin/timeout" <<EOF
#!/bin/sh
case "\$*" in *info/alternates*) touch -d '+47 hours' "$W/work/B_w/a.txt" ;; esac
exec $(command -v timeout) "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/timeout"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" daily
  [ -d "$W/work/A_w/.git" ]
  [ -d "$W/work/B_w/.git" ]
  [ -f "$W/node_modules/a/i.js" ]
  [ -f "$W/tmp/x/f" ]
  grep -q '見の後に変わった物' "$R"/logs/work_gc/*.tsv
}

@test "waiting: the question another sweep asks, read only and whatever the flag says" {
  flag off
  report ashigaru6 sub_a cmd_${C1}
  run gc waiting ashigaru6 ${C1}
  [ "$status" -eq 0 ]
  [ "$output" = sub_a ]
  run gc waiting gunshi ${C1}
  [ "$status" -eq 0 ]
  qc_report qc_a ashigaru6 sub_a pass
  run gc waiting ashigaru6 ${C1}
  [ "$status" -eq 1 ]
  run gc waiting gunshi ${C1}
  [ "$status" -eq 1 ]
  run gc waiting ashigaru6 cmd_${C1}
  [ "$status" -eq 2 ]
  mkdir "$R/queue/tasks/ashigaru3.yaml"
  run gc waiting ashigaru3 ${C1}
  [ "$status" -eq 3 ]
  intact "$W"
  [ ! -e "$R/logs" ]
}

@test "daily: a symlink directly under tmp is left, and it is not a failure" {
  board
  ln -s "$W/result.txt" "$W/tmp/link"
  old "$W"
  daily
  [ -L "$W/tmp/link" ]
  [ -f "$W/result.txt" ]
  [ ! -e "$W/tmp/x" ]
  [ "$(marks)" -eq 0 ]
}

@test "S3: a failing sweep leaves one line, the next run that passes takes it away" {
  board
  mv "$R/scripts/work_gc.sh" "$R/work_gc.real"
  printf 'exit 1\n' >"$R/scripts/work_gc.sh"
  pass_qc
  [ "$(marks)" -eq 1 ]
  intact "$W"
  gc tick            # nothing new was looked at: the line stays
  [ "$(marks)" -eq 1 ]
  mv "$R/work_gc.real" "$R/scripts/work_gc.sh"
  touch "$R/queue/reports/gunshi_report_qc_a.yaml"
  gc tick
  gone "$W"
  [ "$(marks)" -eq 0 ]
  grep -qx body "$R/dashboard.md"
}

# ── T1: the scan for borrowers is long; the place is looked at again right before the removal ──
@test "T1: the next task of the seat starts during the scan and edits the clean clone: unsaved work stays" {
  make_clone "$W/repo"
  scan_hook "echo unsaved >>'$W/repo/a.txt'; sed -i 's/status: done/status: in_progress/' '$R/queue/tasks/ashigaru6.yaml'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" pass_qc
  grep -q unsaved "$W/repo/a.txt"
}

@test "T1: only a file changes during the scan: nothing of the place goes" {
  make_clone "$W/repo"
  scan_hook "echo new >'$W/tmp/new_work'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" pass_qc
  [ -f "$W/tmp/new_work" ]
  [ -f "$W/node_modules/a/i.js" ]
  grep -q '見ている間に変わった' "$R"/logs/work_gc/*.tsv
}

@test "T1: only the next task starts during the scan (nothing written yet): stays" {
  make_clone "$W/repo"
  scan_hook "sed -i 's/status: done/status: in_progress/' '$R/queue/tasks/ashigaru6.yaml'"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" pass_qc
  intact "$W"
  [ -d "$W/repo/.git" ]
}

@test "T1: a commit made during the scan changes only .git: the clone stays" {
  make_clone "$W/repo"
  scan_hook "git -C '$W/repo' commit -q --allow-empty -m local"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" pass_qc
  [ -d "$W/repo/.git" ]
}

# ── T3a: how the ids of a review report are read ──
@test "T3a: ids joined by a middle dot and followed by notes in brackets are read" {
  report ashigaru6 sub_m cmd_${C1}
  report ashigaru6 sub_n cmd_${C1}
  task ashigaru6 sub_z cmd_${C2} in_progress
  qc_report qc_two ashigaru6 'sub_m(直し)・sub_n（2 度目）' pass
  gc tick
  gone "$W"
}

@test "T3a: a name inside brackets gets no verdict" {
  report ashigaru6 sub_m cmd_${C1}
  report ashigaru6 sub_n cmd_${C1}
  task ashigaru6 sub_z cmd_${C2} in_progress
  qc_report qc_two ashigaru6 'sub_n ( 次は sub_m ) （ sub_m は後 ）' pass
  gc tick
  intact "$W"
}

# ── T3b: the number at the end of a task id is not read; only redo_of and supersedes take an earlier task out ──
@test "T3b: a later passed number alone takes nothing out" {
  report ashigaru6 sub_r2 cmd_${C1}
  report ashigaru6 sub_r9 cmd_${C1}
  qc_report qc_2 ashigaru6 sub_r2 fail
  qc_report qc_9 ashigaru6 sub_r9 pass
  task ashigaru6 sub_z cmd_${C2} in_progress
  gc tick
  intact "$W"
  run gc waiting ashigaru6 ${C1}
  [ "$status" -eq 0 ]
  [ "$output" = sub_r2 ]
}

@test "T3b: the current task with a later number but no redo_of takes nothing out" {
  report ashigaru6 sub_a cmd_${C1}
  task ashigaru6 sub_a2 cmd_${C1} done
  report ashigaru6 sub_a2 cmd_${C1}
  qc_report qc_a2 ashigaru6 sub_a2 pass
  run gc waiting ashigaru6 ${C1}
  [ "$status" -eq 0 ]
  [ "$output" = sub_a ]
}

@test "T3b: a redo_of chain takes every earlier one out" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_a2 cmd_${C1} sub_a
  report ashigaru6 sub_a3 cmd_${C1} sub_a2
  qc_report qc_a ashigaru6 sub_a fail
  qc_report qc_a3 ashigaru6 sub_a3 pass
  task ashigaru6 sub_z cmd_${C2} in_progress
  gc tick
  gone "$W"
}

@test "T3b: the later redo that is not passed holds the place itself" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_a2 cmd_${C1} sub_a
  qc_report qc_a ashigaru6 sub_a pass
  task ashigaru6 sub_z cmd_${C2} in_progress
  gc tick
  intact "$W"
}

@test "T3b: the current task of another cmd takes nothing out, names ending in a cmd number are not a row" {
  report ashigaru6 sub_a cmd_${C1}
  report ashigaru6 sub_540 cmd_${C1}
  report ashigaru6 sub_541 cmd_${C1}
  task ashigaru6 sub_a2 cmd_${C2} done
  qc_report qc_b ashigaru6 sub_541 pass
  gc tick
  intact "$W"
  run gc waiting ashigaru6 ${C1}
  [ "$status" -eq 0 ]
  [ "$output" = sub_540 ]
  qc_report qc_c ashigaru6 sub_540 pass
  run gc waiting ashigaru6 ${C1}
  [ "$output" = sub_a ]
}

# --- between two removals, and hardlinked twins: --daily and --place (cmd_541) ------------------

# two clean clones of one place
two_clones() {
  make_clone "$W/a_repo"
  make_clone "$W/b_repo"
}
# while one of the two clones is being removed, a commit lands in the other one
rm_hook() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat >"$BATS_TEST_TMPDIR/bin/rm" <<EOF
#!/bin/bash
other=
case "\$*" in *a_repo*) other=b_repo ;; *b_repo*) other=a_repo ;; esac
if [ -n "\$other" ] && [ ! -e "$BATS_TEST_TMPDIR/other" ]; then
  echo "\$other" >"$BATS_TEST_TMPDIR/other"
  git -C "$W/\$other" commit -q --allow-empty -m local
fi
exec $(command -v rm) "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/rm"
}
# two clones that share their object files with each other and with nobody else (link count 2)
twins() {
  local o="$BATS_TEST_TMPDIR/twin.git" s="$BATS_TEST_TMPDIR/twin_seed"
  git init -q -b main "$s"
  echo a >"$s/a.txt"
  git -C "$s" add a.txt
  git -C "$s" commit -q -m init
  git clone -q --bare "$s" "$o"
  git clone -q --no-hardlinks "$o" "$W/a_repo"
  git clone -q "$W/a_repo" "$W/b_repo"
  git -C "$W/b_repo" remote set-url origin "$o"
  [ -n "$(find "$W/b_repo/.git/objects" -type f -links 2 -print -quit)" ]
}
place_gc() { bash "$R/scripts/work_gc.sh" --apply --place "cmd${C1}_ashigaru6"; }

kept_the_other() {
  local other
  other=$(cat "$BATS_TEST_TMPDIR/other")
  [ "$(git -C "$W/$other" log -1 --format=%s)" = local ]
}

@test "M1 --daily: a commit made while another copy of the place is being removed stays" {
  two_clones
  rm_hook
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run daily
  [ "$status" -eq 0 ]
  kept_the_other
}

@test "M1 --place: a commit made while another copy of the place is being removed stays" {
  two_clones
  rm_hook
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run place_gc
  [ "$status" -eq 0 ]
  kept_the_other
}

@test "M2 --daily: twins that only share objects with each other both go" {
  twins
  run daily
  [ "$status" -eq 0 ]
  [ ! -e "$W/a_repo" ]
  [ ! -e "$W/b_repo" ]
}

@test "M2 --place: twins that only share objects with each other both go" {
  twins
  run place_gc
  [ "$status" -eq 0 ]
  [ ! -e "$W/a_repo" ]
  [ ! -e "$W/b_repo" ]
}

# ── the checker's place and qc: none ──
@test "the checker does not wait for a qc: none task of that cmd, current or noted" {
  report ashigaru2 sub_q cmd_${C1}
  task ashigaru2 sub_q cmd_${C2} done none          # a task of another cmd says nothing about this one
  run gc waiting gunshi ${C1}
  [ "$status" -eq 0 ]
  task ashigaru2 sub_q cmd_${C1} done none
  run gc waiting gunshi ${C1}
  [ "$status" -eq 1 ]
  gc tick                                           # notes qc: none while it is current
  task ashigaru2 sub_r cmd_${C1} done
  run gc waiting gunshi ${C1}
  [ "$status" -eq 1 ]
  report ashigaru2 sub_r cmd_${C1}
  run gc waiting gunshi ${C1}
  [ "$status" -eq 0 ]
  [ "$output" = 'ashigaru2 sub_r' ]
}

# ── names a person has released (config/released_refs.tsv) ──
refs() { gc refs 2>/dev/null | tr '\0' '\n'; }
named_ref() { refs | grep -qxF "ref:$1"; }
row() { local IFS=$'\t'; printf '%s\n' "$*" >>"$R/config/released_refs.tsv"; }
table() { : >"$R/config/released_refs.tsv"; row "$@"; }
logged() { grep -qF "$1" "$R"/logs/task_gc/*.log; }
# a trial image under tmp/, its small result already moved out, and a record that names the image dir
image_dir() {
  P="cmd${C1}_ashigaru6"
  IMG="$P/f9/tmp/img"
  EV=".work/$P/f9/results.json"
  mkdir -p "$R/.work/$IMG"
  echo image >"$R/.work/$IMG/a.img"
  echo result >"$R/$EV"
  printf 'notes: .work/%s\n' "$IMG" >"$R/queue/reports/gunshi_report_img.yaml"
}

@test "released: only the listed path leaves the names, and without the table nothing changes" {
  image_dir
  printf 'notes: .work/%s と .work/%s を見よ\n' "$IMG" "$P/result.txt" >"$R/queue/reports/gunshi_report_img.yaml"
  named_ref "$IMG"
  table ".work/$IMG/" 2026-12-28 karo 'numbers are in the report' "$EV"
  run named_ref "$IMG"
  [ "$status" -eq 1 ]
  named_ref "$P/result.txt"
  logged "名指しから外した: .work/$IMG"
  run gc refs
  [ "$status" -eq 0 ]
}

@test "released: something named under the released path still holds it" {
  image_dir
  echo log >"$R/.work/$IMG/fsck.log"
  printf 'notes: .work/%s\n' "$IMG/fsck.log" >"$R/queue/reports/gunshi_report_log.yaml"
  table ".work/$IMG" 2026-12-28 karo why "$EV"
  named_ref "$IMG/fsck.log"
  run named_ref "$IMG"
  [ "$status" -eq 1 ]
  old "$R/.work"
  run daily
  [ "$status" -eq 0 ]
  [ -f "$R/.work/$IMG/fsck.log" ]
  [ -f "$R/.work/$IMG/a.img" ]
}

@test "released: the daily look takes the released dir, and keeps it without the row" {
  image_dir
  old "$R/.work"
  run daily
  [ "$status" -eq 0 ]
  [ -f "$R/.work/$IMG/a.img" ]
  table ".work/$IMG" 2026-12-28 karo why "$EV"
  run daily
  [ "$status" -eq 0 ]
  [ ! -e "$R/.work/$IMG" ]
  [ -f "$R/$EV" ]
}

@test "released: a row whose path, date or columns are wrong releases nothing and says why" {
  image_dir
  T="$R/.work/$P/f9/tmp"
  mkdir -p "$T/s*r" "$T/q?r" "$T/b[1]" "$T/c{1}"
  echo x >"$R/.work/loose.txt"
  printf 'notes: .work/%s/* と .work/%s/ と .work/loose.txt\n' "$P/f9/tmp" "$P" >"$R/queue/reports/gunshi_report_img.yaml"
  local path name
  for path in "$IMG" "cmd/$IMG" ".wurk/$IMG" ".work/$P/f9/../f9/tmp/img" ".work/$P/f9/tmp/s*r" ".work/$P/f9/tmp/q?r" \
    ".work/$P/f9/tmp/b[1]" ".work/$P/f9/tmp/c{1}" ".work/$P" ".work/$P/" ".work/$P/." ".work/loose.txt"; do
    table "$path" 2026-12-28 karo why "$EV"
    name="${path#.work/}"; name="${name#cmd/}"; name="${name#.wurk/}"; name="${name/f9\/..\//}"; name="${name%/.}"
    named_ref "${name%/}" || { echo "released by: $path"; return 1; }
    logged '1 行目は効かせない (路の形が合わない)'
  done
  for day in 12/28 2026-13-01 20261228 yesterday; do
    table ".work/$IMG" "$day" karo why "$EV"
    named_ref "$IMG" || { echo "released by date: $day"; return 1; }
  done
  logged '決めた日が読めない'
  table ".work/$IMG" 2026-12-28 karo "$EV"
  named_ref "$IMG"
  table ".work/$IMG" 2026-12-28 karo why "$EV" more
  named_ref "$IMG"
  table ".work/$IMG" 2026-12-28 ' ' why "$EV"
  named_ref "$IMG"
  table ".work/$IMG" 2026-12-28 karo ' ' "$EV"
  named_ref "$IMG"
  logged '欄が 5 つ埋まっていない'
}

@test "released: without moved evidence in a place that is kept, nothing is released" {
  image_dir
  local W1="$R/.work/$P" dest
  : >"$W1/f9/empty.json"
  ln -s results.json "$W1/f9/link.json"
  mkdir -p "$W1/tmp" "$W1/node_modules" "$W1/clone/.git" "$BATS_TEST_TMPDIR/outside" "$W1/keepdir"
  echo x >"$W1/tmp/e.json"
  echo x >"$W1/node_modules/e.json"
  echo x >"$W1/clone/e.json"
  echo x >"$BATS_TEST_TMPDIR/outside/e.json"
  ln -s "$BATS_TEST_TMPDIR/outside" "$W1/out"
  for dest in ".work/$P/f9/none.json" ".work/$P/f9/empty.json" ".work/$P/f9/link.json" ".work/$P/f9" \
    ".work/$P/tmp/e.json" ".work/$P/node_modules/e.json" ".work/$P/clone/e.json" ".work/$P/out/e.json" \
    "$R/$EV" ".work/$P/f9/../f9/results.json" "$EV,.work/$P/f9/none.json" "$EV,"; do
    table ".work/$IMG" 2026-12-28 karo why "$dest"
    named_ref "$IMG" || { echo "released with: $dest"; return 1; }
    logged '移し先の file が無い'
  done
  # the evidence may not sit under, or be, a path the table releases
  echo x >"$W1/keepdir/e.json"
  printf 'notes: .work/%s\n' "$P/keepdir" >"$R/queue/reports/gunshi_report_keep.yaml"
  table ".work/$P/keepdir" 2026-12-28 karo why ".work/$P/keepdir/e.json"
  named_ref "$P/keepdir"
  printf 'notes: %s\n' "$EV" >"$R/queue/reports/gunshi_report_keep.yaml"
  table "$EV" 2026-12-28 karo why "$EV"
  named_ref "$P/f9/results.json"
  table ".work/$IMG" 2026-12-28 karo why "$EV"
  row "$EV" 2026-12-28 karo why ".work/$P/result.txt"
  named_ref "$IMG"
  # two good destinations release
  table ".work/$IMG" 2026-12-28 karo why "$EV, .work/$P/result.txt"
  run named_ref "$IMG"
  [ "$status" -eq 1 ]
}

@test "released: a table that cannot be read or is broken keeps every name" {
  image_dir
  table ".work/$IMG" 2026-12-28 karo why "$EV"
  run named_ref "$IMG"
  [ "$status" -eq 1 ]
  printf '\xff\n' >>"$R/config/released_refs.tsv"
  named_ref "$IMG"
  logged 'が読めぬ'
  table ".work/$IMG" 2026-12-28 karo why "$EV"
  printf '\0\n' >>"$R/config/released_refs.tsv"
  named_ref "$IMG"
  logged 'が壊れている'
  table ".work/$IMG" 2026-12-28 karo why "$EV"
  chmod 000 "$R/config/released_refs.tsv"
  named_ref "$IMG"
  run gc refs
  [ "$status" -eq 0 ]
  chmod 600 "$R/config/released_refs.tsv"
}

@test "released: every row of the table in the repo has a path in .work, a day and all five columns" {
  run awk -F'\t' '/^#/ || /^$/ { next }
    NF != 5 || $1 !~ /^\.work\/[^\/]+\/[^\/]/ || $2 !~ /^20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ || $3 == "" || $4 == "" || $5 == "" { print NR }' \
    "$REPO/config/released_refs.tsv"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ── names (refs) ──
@test "refs: a wildcard written from a copy's own name is found in every place" {
  mkdir -p "$W/h/.work/res"
  echo x >"$W/h/.work/res/mine.txt"
  echo x >"$W/h/.work/res/.hidden.txt"
  printf 'notes: 控えは h/.work/res/*.txt\n' >"$R/queue/reports/gunshi_report_copy.yaml"
  named_ref "cmd${C1}_ashigaru6/h/.work/res/mine.txt"
  named_ref "cmd${C1}_ashigaru6/h/.work/res/.hidden.txt"
  printf 'notes: 控えは h/.work/res/min?.txt\n' >"$R/queue/reports/gunshi_report_copy.yaml"
  named_ref "cmd${C1}_ashigaru6/h/.work/res/mine.txt"
}

@test "refs: an unreadable dir under a brace that cannot be opened is an error, never fewer names" {
  mkdir -p "$W/br/locked"
  printf 'notes: .work/cmd%s_ashigaru6/br/{a b,c}\n' "$C1" >"$R/queue/reports/gunshi_report_br.yaml"
  run gc refs
  [ "$status" -eq 0 ]
  chmod 000 "$W/br/locked"
  run gc refs
  chmod 700 "$W/br/locked"
  [ "$status" -eq 3 ]
}

@test "refs: a record folder that cannot be listed, or one on the way to it, is an error, never fewer names" {
  mkdir -p "$R/mandate/a/b" "$R/shut/inbox"
  ln -s "$R/shut/inbox" "$R/queue/inbox"
  ln -s loop "$R/queue/reports/loop"                       # a link to itself, to nowhere, and a hidden folder
  ln -s "$R/no-such-dir" "$R/mandate/gone"                 # are not record folders that could not be read
  mkdir "$R/mandate/.hidden" && chmod 000 "$R/mandate/.hidden"
  run gc refs
  chmod 755 "$R/mandate/.hidden"
  [ "$status" -eq 0 ]
  chmod 000 "$R/mandate/.hidden"
  local shut
  for shut in mandate/a/b mandate/a mandate queue shut; do
    chmod 000 "$R/$shut"
    run gc refs
    chmod 755 "$R/$shut"
    [ "$status" -eq 3 ]
    [[ "$output" == *PermissionError* ]]
  done
  ln -s "$R/shut/inbox" "$R/mandate/a/b/link"   # a link among the records that leads through a shut folder
  chmod 000 "$R/shut"
  run gc refs
  chmod 755 "$R/shut"
  [ "$status" -eq 3 ]
  chmod 755 "$R/mandate/.hidden"
}

# ── verdicts are read by seat and task together ──
sup() { # task_id [seats]
  printf 'worker_id: gunshi\ntask_id: s\nparent_cmd: cmd_%s\n%ssupersedes: [%s]\n' "$C1" "${2:+ashigaru_worker_id: $2$'\n'}" "$1" \
    >"$R/queue/reports/gunshi_report_sup.yaml"
}
pairs() { # file seats tasks decision
  printf 'worker_id: gunshi\ntask_id: %s\nparent_cmd: cmd_%s\nashigaru_worker_id: [%s]\nashigaru_task_id: [%s]\nqa_decision: %s\n' \
    "$1" "$C1" "$2" "$3" "$4" >"$R/queue/reports/gunshi_report_$1.yaml"
}
waits() { run gc waiting "$1" ${C1}; [ "$status" -eq 0 ] && [ "$output" = "$2" ]; }
passed() { run gc waiting "$1" ${C1}; [ "$status" -eq 1 ]; }

@test "supersedes of an id two seats hold takes out only the seat the report names" {
  report ashigaru2 sub_d cmd_${C1}
  report ashigaru6 sub_d cmd_${C1}
  sup sub_d
  waits ashigaru2 sub_d
  waits ashigaru6 sub_d
  sup sub_d ashigaru2
  passed ashigaru2
  waits ashigaru6 sub_d
  waits gunshi 'ashigaru6 sub_d'     # the checker's place reads it by seat too
  sup sub_d 'ashigaru2, ashigaru6'
  waits ashigaru2 sub_d
  waits ashigaru6 sub_d
  sup sub_d ashigaru3
  waits ashigaru2 sub_d
  waits ashigaru6 sub_d
}

@test "supersedes: the current task holds an id too, and a sole holder needs no name in the report" {
  report ashigaru2 sub_e cmd_${C1}
  sup sub_e ashigaru3
  passed ashigaru2
  task ashigaru6 sub_e cmd_${C2} done
  sup sub_e
  waits ashigaru2 sub_e
}

@test "a pass naming two seats and two tasks passes only the pairs the ids decide" {
  report ashigaru2 sub_g cmd_${C1}
  report ashigaru6 sub_h cmd_${C1}
  pairs two 'ashigaru2, ashigaru6' 'sub_g, sub_h' pass
  passed ashigaru2
  passed ashigaru6
  run python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import task_gc; print(sorted(task_gc.verdicts()[0]))' "$R/scripts"
  [ "$output" = "[('ashigaru2', 'sub_g'), ('ashigaru6', 'sub_h')]" ]
  # an id both listed seats hold is decided for neither of them; the other pair still passes
  report ashigaru2 sub_i cmd_${C1}
  report ashigaru6 sub_i cmd_${C1}
  report ashigaru6 sub_j cmd_${C1}
  pairs shared 'ashigaru2, ashigaru6' 'sub_i, sub_j' pass
  waits ashigaru2 sub_i
  waits ashigaru6 sub_i
  qc_report one ashigaru2 sub_i pass
  passed ashigaru2
  waits ashigaru6 sub_i
}

@test "two seats and one task, and a FAIL naming two of each, are read for every pair" {
  report ashigaru2 sub_m cmd_${C1}
  report ashigaru6 sub_m cmd_${C1}
  pairs one 'ashigaru2, ashigaru6' sub_m pass
  passed ashigaru2
  passed ashigaru6
  report ashigaru2 sub_n cmd_${C1}
  report ashigaru6 sub_o cmd_${C1}
  qc_report n ashigaru2 sub_n pass
  qc_report o ashigaru6 sub_o pass
  sleep_tick
  pairs bad 'ashigaru2, ashigaru6' 'sub_m, sub_n, sub_o' fail
  waits ashigaru2 sub_m
  waits ashigaru6 sub_m
}
sleep_tick() { touch -d '-5 seconds' "$R"/queue/reports/gunshi_report_*.yaml; }

# ── the list of leftovers in a report does not name them as evidence ──
left_setup() {
  P="cmd${C1}_ashigaru6"
  mkdir -p "$W/left" "$W/proof"
  for n in a b c d e f; do echo x >"$W/left/$n"; done
  echo x >"$W/proof/p"
}
lrefs() { gc refs 2>/dev/null | tr '\0' '\n' | grep -c "^ref:$P/left/" || true; }
rep() { printf -- "$@" >"$R/queue/reports/${RF:-gunshi_report_left.yaml}"; }

@test "leftovers: every shape of heading or field drops the paths listed under it" {
  left_setup
  rep 'result:\n  left_behind: |\n    .work/%s/left/a\n\n    .work/%s/left/b\n  noticed: x\n' "$P" "$P"
  [ "$(lrefs)" -eq 0 ]
  rep 'left_behind: ".work/%s/left/a"\n' "$P"
  [ "$(lrefs)" -eq 0 ]
  rep 'left_behind:\n- .work/%s/left/a\n- .work/%s/left/b\n' "$P" "$P"
  [ "$(lrefs)" -eq 0 ]
  rep '  notes: |\n    ■ 残した物(消していない): .work/%s/left/a\n      .work/%s/left/b\n' "$P" "$P"
  [ "$(lrefs)" -eq 0 ]
  rep ''                                   # the earlier .yaml must not keep naming them
  RF=gunshi_report_left.md
  rep '## 残した物\n\n- .work/%s/left/a\n- .work/%s/left/b\n' "$P" "$P"
  [ "$(lrefs)" -eq 0 ]
  rep '消せずに残した物: .work/%s/left/a\n- 残した物（rm は打たない（試し））= .work/%s/left/b\n' "$P" "$P"
  [ "$(lrefs)" -eq 0 ]
}

@test "leftovers: what follows the list, and a mention in a sentence, still names" {
  left_setup
  rep 'result:\n  left_behind: |\n    .work/%s/left/a\n  notes: .work/%s/left/b\n' "$P" "$P"
  [ "$(lrefs)" -eq 1 ]
  rep '前の報告の残した物 .work/%s/left/a が結果\n残した物の数は .work/%s/left/b に在る\n' "$P" "$P"
  [ "$(lrefs)" -eq 2 ]
  rep ''                                   # the earlier .yaml must not keep naming them
  RF=gunshi_report_left.md
  rep '- 残した物: .work/%s/left/a\n- 出力: .work/%s/left/b\n' "$P" "$P"
  [ "$(lrefs)" -eq 1 ]
  rep '■ 残した物\n.work/%s/left/a\n' "$P"
  [ "$(lrefs)" -eq 1 ]
  rep '  ■ 残した物\n    .work/%s/left/a\n  ■ 出力\n    .work/%s/left/b\n' "$P" "$P"
  [ "$(lrefs)" -eq 1 ]
  rep 'notes: 前の版の残した物: .work/%s/left/a\n' "$P"
  [ "$(lrefs)" -eq 1 ]
}

@test "leftovers: a list that speaks of proof is read whole, and the same path named elsewhere stays" {
  left_setup
  for word in 証拠 証し 証跡 根拠 正本 evidence 消すな 消さないで 消してはいけない; do
    rep 'left_behind: |\n  .work/%s/left/a\n  .work/%s/left/b (%s)\n' "$P" "$P" "$word"
    [ "$(lrefs)" -eq 2 ] || { echo "dropped with: $word"; return 1; }
  done
  rep 'left_behind: .work/%s/left/a\nnotes: 出力 .work/%s/left/a\n' "$P" "$P"
  [ "$(lrefs)" -eq 1 ]
}

@test "leftovers: a line of the list that speaks of a patch still names" {
  left_setup
  for n in patch diff interdiff; do
    rep 'left_behind: |\n  .work/%s/left/a\n  .work/%s/left/b と x.%s\n' "$P" "$P" "$n"
    [ "$(lrefs)" -eq 1 ] || { echo "dropped with: $n"; return 1; }
  done
}

@test "leftovers: only reports are read this way, a task or a message still names" {
  left_setup
  RF=../archive/reports/ashigaru6_report_old.yaml
  mkdir -p "$R/queue/archive/reports" "$R/queue/inbox"
  rep 'left_behind: .work/%s/left/a\n' "$P"
  [ "$(lrefs)" -eq 0 ]
  printf 'left_behind: .work/%s/left/b\n' "$P" >"$R/queue/inbox/karo.yaml"
  [ "$(lrefs)" -eq 1 ]
  printf '残した物: .work/%s/left/c\n' "$P" >"$R/dashboard.md"
  [ "$(lrefs)" -eq 2 ]
}

@test "leftovers: the daily look takes what only the leftover list names" {
  P="cmd${C1}_ashigaru6"
  mkdir -p "$W/f9/tmp/gone" "$W/f9/tmp/kept"
  echo x >"$W/f9/tmp/gone/f"
  echo x >"$W/f9/tmp/kept/f"
  printf 'left_behind: |\n  .work/%s/f9/tmp/gone\nnotes: .work/%s/f9/tmp/kept\n' "$P" "$P" >"$R/queue/reports/gunshi_report_left.yaml"
  old "$R/.work"
  run daily
  [ "$status" -eq 0 ]
  [ ! -e "$W/f9/tmp/gone" ]
  [ -f "$W/f9/tmp/kept/f" ]
}

# ── a place that was passed over is written down and looked at again on every tick ──
pend() { cat "$R/logs/task_gc/pending.tsv" 2>/dev/null || true; }
held_as() { pend | awk -F'\t' -v n="cmd${C1}_ashigaru6" '$3 == n { print $5 }'; }
# the seat has moved on to another cmd: nothing new is passed, but it is free for this one
moved_on() { task ashigaru6 sub_z cmd_${C2} assigned; }
skip_busy() {
  task ashigaru6 sub_b cmd_${C1} assigned
  report ashigaru6 sub_a cmd_${C1}
  qc_report qc_a ashigaru6 sub_a pass
  gc tick
}
said() { grep -c '控えは残す' "$R"/logs/task_gc/2*.log || true; }
runs() { ls "$R"/logs/work_gc/*.tsv 2>/dev/null | wc -l; }

@test "retry 1: a place passed over because the seat is busy is written down, nothing is removed" {
  skip_busy
  intact "$W"
  [ "$(held_as)" = "席の task が動いている" ]
  [ "$(pend | cut -f4)" = sub_a ]
  [ -s "$R/logs/task_gc/seen" ]
}

@test "retry 2: once the seat is free it goes on a tick with no new report, and the line leaves" {
  skip_busy
  moved_on
  gc tick
  gone "$W"
  [ -z "$(pend)" ]
}

@test "retry 3: still busy stays; the same skip is logged once, not on every tick" {
  skip_busy
  gc tick
  gc tick
  gc tick
  intact "$W"
  [ "$(said)" -eq 0 ]
  [ "$(runs)" -eq 0 ]
  # a new day is told once more
  awk -F'\t' -v OFS='\t' '{ $6 = "2000-01-01"; print }' "$R/logs/task_gc/pending.tsv" >"$R/p.new"
  mv "$R/p.new" "$R/logs/task_gc/pending.tsv"
  gc tick
  gc tick
  [ "$(said)" -eq 1 ]
}

@test "retry 4: a task of the seat that has not passed keeps it; a changed reason is logged once" {
  skip_busy
  report ashigaru6 sub_b cmd_${C1}
  moved_on
  gc tick
  gc tick
  intact "$W"
  [ "$(held_as)" = "点検が通っていない: sub_b" ]
  [ "$(said)" -eq 1 ]
}

@test "retry 5: the pass that was written down must still stand" {
  skip_busy
  moved_on
  qc_report qc_a ashigaru6 sub_a fail
  gc tick
  intact "$W"
  [ "$(held_as)" = "点検が通っていない: sub_a" ]
}

@test "retry 6: a place named by a running task of another seat is not even handed to work_gc" {
  skip_busy
  moved_on
  printf 'task:\n  task_id: sub_n\n  parent_cmd: cmd_%s\n  status: assigned\n  description: |\n    read .work/cmd%s_ashigaru6/result.txt\n' \
    "$C2" "$C1" >"$R/queue/tasks/ashigaru2.yaml"
  gc tick
  intact "$W"
  [ "$(runs)" -eq 0 ]
  [ "$(held_as)" = "進行中の task の本文に名が出る" ]
  sed -i 's/status: assigned/status: done/' "$R/queue/tasks/ashigaru2.yaml"
  gc tick
  gone "$W"
}

@test "retry 7: another work_gc holds the lock: written down, the report is not read again, taken later" {
  cp "$R/scripts/work_gc.sh" "$R/work_gc.real"
  printf '#!/bin/bash\nexit 3\n' >"$R/scripts/work_gc.sh"
  pass_qc
  intact "$W"
  [ "$(held_as)" = "他の work_gc が錠を持つ" ]
  m1=$(cat "$R/logs/task_gc/seen")
  gc tick
  intact "$W"
  cp "$R/work_gc.real" "$R/scripts/work_gc.sh"
  gc tick
  gone "$W"
  [ -z "$(pend)" ]
  [ "$(cat "$R/logs/task_gc/seen")" = "$m1" ]
}

@test "retry 8: work_gc keeps the place for a process inside: called again only after an hour" {
  holding 'cd "$W/tmp"'
  pass_qc
  intact "$W"
  [[ "$(held_as)" == "work_gc: "*"process"* ]]
  [ "$(pend | cut -f7)" -gt "$(($(date +%s) + 3000))" ]
  let_go
  n=$(runs)
  sleep 1
  gc tick
  intact "$W"
  [ "$(runs)" -eq "$n" ]
  awk -F'\t' -v OFS='\t' '{ $7 = 0; print }' "$R/logs/task_gc/pending.tsv" >"$R/p.new"
  mv "$R/p.new" "$R/logs/task_gc/pending.tsv"
  sleep 1
  gc tick
  gone "$W"
  [ -z "$(pend)" ]
}

@test "retry 9: a broken or cut list is neither used nor rewritten, and is told once a day" {
  skip_busy
  moved_on
  for bad in 'junk' "ashigaru6	${C1}	cmd${C1}_ashigaru6/../x	sub_a	w	d	0	0" "gunshi	${C1}	cmd${C1}_gunshi	sub_a	w	d	0	0"; do
    printf '%s\n' "$bad" >>"$R/logs/task_gc/pending.tsv"
    cp "$R/logs/task_gc/pending.tsv" "$R/before"
    gc tick
    gc tick
    cmp "$R/before" "$R/logs/task_gc/pending.tsv"
    intact "$W"
    sed -i '$d' "$R/logs/task_gc/pending.tsv"
  done
  [ "$(grep -c '控え logs/task_gc/pending.tsv が読めぬ' "$R"/logs/task_gc/2*.log)" -eq 1 ]
  printf 'ashigaru6\t%s' "$C1" >>"$R/logs/task_gc/pending.tsv"   # a line with no end
  gc tick
  intact "$W"
}

@test "retry 10: with a broken list a held lock still makes the next tick read the report again" {
  mkdir -p "$R/logs/task_gc"
  echo junk >"$R/logs/task_gc/pending.tsv"
  cp "$R/scripts/work_gc.sh" "$R/work_gc.real"
  printf '#!/bin/bash\nexit 3\n' >"$R/scripts/work_gc.sh"
  pass_qc
  cp "$R/work_gc.real" "$R/scripts/work_gc.sh"
  gc tick
  gone "$W"
  [ "$(pend)" = junk ]
}

@test "retry 11: while another tick holds the script lock the list is left as it is" {
  skip_busy
  moved_on
  cp "$R/logs/task_gc/pending.tsv" "$R/before"
  holding 'exec 7>>"$R/logs/task_gc/.lock" && flock 7'
  gc tick
  intact "$W"
  cmp "$R/before" "$R/logs/task_gc/pending.tsv"
  let_go
  gc tick
  gone "$W"
}

@test "retry 12: lines leave when the place is gone or carries _keep; _keep stays untouched" {
  fill_place "$R/.work/cmd${C1}_ashigaru6_two"
  skip_busy
  [ "$(pend | wc -l)" -eq 2 ]
  : >"$W/_keep"
  mv "$R/.work/cmd${C1}_ashigaru6_two" "$R/elsewhere"
  moved_on
  gc tick
  intact "$W"
  intact "$R/elsewhere"
  [ -z "$(pend)" ]
  [ "$(runs)" -eq 0 ]
}

@test "retry 13: with no list yet, one is made from the passes of the last day, once" {
  task ashigaru6 sub_z cmd_${C2} assigned
  report ashigaru6 sub_a cmd_${C1}
  qc_report qc_a ashigaru6 sub_a pass
  mkdir -p "$R/logs/task_gc"
  date +%s.%N >"$R/logs/task_gc/seen"   # the old code had read the report already
  gc tick
  gone "$W"
  [ -e "$R/logs/task_gc/pending.tsv" ]
  fill_place "$W"
  gc tick
  intact "$W"   # the list is there (empty): no second seeding
}

@test "retry 14: an old pass or a fail is not seeded" {
  task ashigaru6 sub_z cmd_${C2} assigned
  report ashigaru6 sub_a cmd_${C1}
  qc_report qc_a ashigaru6 sub_a pass
  old "$R/queue/reports/gunshi_report_qc_a.yaml"
  mkdir -p "$R/logs/task_gc"
  date +%s.%N >"$R/logs/task_gc/seen"
  gc tick
  intact "$W"
  [ -e "$R/logs/task_gc/pending.tsv" ]
  [ -z "$(pend)" ]
}

@test "retry 15: fifty written lines are looked at within five seconds" {
  for i in $(seq 1 49); do mkdir -p "$R/.work/cmd${C1}_ashigaru6_n$i/tmp"; done
  for i in $(seq 1 150); do report ashigaru6 sub_h$i cmd_${C1}; qc_report qc_h$i ashigaru6 sub_h$i pass; done
  date +%s.%N >"$R/logs.seen"
  skip_busy
  [ "$(pend | wc -l)" -eq 50 ]
  task ashigaru6 sub_b cmd_${C1} done   # free of the busy check, held by its own unpassed task
  s=$(date +%s%N)
  gc tick
  ms=$((($(date +%s%N) - s) / 1000000))
  echo "# tick with 50 lines: ${ms} ms" >&3
  [ "$ms" -lt 5000 ]
  [ "$(pend | wc -l)" -eq 50 ]
}

@test "retry 16: after the first refusal for the lock the other written places are not tried in that tick" {
  fill_place "$R/.work/cmd${C1}_ashigaru6_two"
  skip_busy
  moved_on
  cp "$R/scripts/work_gc.sh" "$R/work_gc.real"
  printf '#!/bin/bash\necho x >>"$WORK_GC_ROOT/calls"\nexit 3\n' >"$R/scripts/work_gc.sh"
  gc tick
  [ "$(wc -l <"$R/calls")" -eq 1 ]
  [ "$(pend | wc -l)" -eq 2 ]
  [ "$(pend | cut -f5 | sort -u)" = "他の work_gc が錠を持つ" ]
}

@test "retry 17: when the reports that passed it are gone, the written line alone removes nothing" {
  skip_busy
  moved_on
  mv "$R/queue/reports/gunshi_report_qc_a.yaml" "$R/queue/reports/ashigaru6_report_sub_a.yaml" "$R/"
  gc tick
  intact "$W"
  [ "$(held_as)" = "点検が通っていない: sub_a" ]
}

@test "retry 18: a list is never made from a task that did not pass" {
  task ashigaru6 sub_z cmd_${C2} assigned
  report ashigaru6 sub_a cmd_${C1}
  qc_report qc_a ashigaru6 sub_a fail
  mkdir -p "$R/logs/task_gc"
  date +%s.%N >"$R/logs/task_gc/seen"
  gc tick
  intact "$W"
  [ -z "$(pend)" ]
}

# a work_gc that outlives the limit (exec: the process that is cut is the one that sleeps)
slow_gc() {
  cp "$R/scripts/work_gc.sh" "$R/work_gc.real"
  printf '#!/bin/bash\necho x >>"$WORK_GC_ROOT/calls"\nexec sleep 30\n' >"$R/scripts/work_gc.sh"
}
fast_gc() { cp "$R/work_gc.real" "$R/scripts/work_gc.sh"; }
told() { cat "$R/told" 2>/dev/null || true; }
fake_inbox() { printf 'printf "%%s|" "$@" >>"$TASK_GC_ROOT/told"; echo >>"$TASK_GC_ROOT/told"\n' >"$R/scripts/inbox_write.sh"; }

@test "retry 19: a place cut off by the time limit is written down and finished on the next tick" {
  fake_inbox
  slow_gc
  TASK_GC_TIMEOUT=1 pass_qc
  intact "$W"
  [ "$(held_as)" = "打ち切り 1 回" ]
  [ "$(pend | cut -f7)" -eq 0 ]
  [ "$(pend | cut -f8)" -eq 1 ]
  fast_gc
  gc tick
  gone "$W"
  [ -z "$(pend)" ]
  [ -z "$(told)" ]
}

@test "retry 20: three cuts leave the reason, send karo one line, and it is not called again" {
  fake_inbox
  slow_gc
  TASK_GC_TIMEOUT=1 pass_qc
  TASK_GC_TIMEOUT=1 gc tick
  [ -z "$(told)" ]
  # a busy tick in between does not reset the count
  task ashigaru6 sub_b cmd_${C1} assigned
  gc tick
  [ "$(pend | cut -f8)" -eq 2 ]
  task ashigaru6 sub_b cmd_${C1} done
  moved_on
  TASK_GC_TIMEOUT=1 gc tick
  [ "$(held_as)" = "打ち切り 3 回 (見直しでは呼ばない)" ]
  [ "$(told | wc -l)" -eq 1 ]
  [[ "$(told)" == "karo|"*"cmd${C1}_ashigaru6"*"|warning|task_gc|" ]]
  fast_gc
  gc tick
  gc tick
  intact "$W"
  [ "$(wc -l <"$R/calls")" -eq 3 ]
  [ "$(told | wc -l)" -eq 1 ]
  [ "$(pend | wc -l)" -eq 1 ]
}

@test "retry 21: while any task file cannot be read, a look again does not call work_gc" {
  skip_busy
  moved_on
  mkdir "$R/queue/tasks/karo.yaml"   # read fails, for root too
  gc tick
  intact "$W"
  [ "$(runs)" -eq 0 ]
  [ "$(pend | wc -l)" -eq 1 ]
  rmdir "$R/queue/tasks/karo.yaml"
  gc tick
  gone "$W"
}

@test "retry 22: a line carrying the passed task_id of another cmd removes nothing; no record of the cmd, no call" {
  never="$R/.work/cmd97${BATS_ROOT_PID}_ashigaru6"
  fill_place "$never"
  task ashigaru6 sub_z cmd_${C2} assigned
  report ashigaru6 sub_a cmd_${C1}
  qc_report qc_a ashigaru6 sub_a pass
  qc_report qc_q ashigaru6 sub_q pass   # passed, but the seat has no record that says its cmd
  mkdir -p "$R/logs/task_gc"
  date +%s.%N >"$R/logs/task_gc/seen"
  printf 'ashigaru6\t97%s\t%s\tsub_q\tx\td\t0\t0\n' "$BATS_ROOT_PID" "${never##*/}" >"$R/logs/task_gc/pending.tsv"
  gc tick
  intact "$never"
  [ "$(runs)" -eq 0 ]
  [ "$(pend | cut -f5)" = "task_id の cmd を記録から読めない: sub_q" ]
  printf 'ashigaru6\t97%s\t%s\tsub_a\tx\td\t0\t0\n' "$BATS_ROOT_PID" "${never##*/}" >"$R/logs/task_gc/pending.tsv"
  gc tick
  intact "$never"
  [ "$(runs)" -eq 0 ]
  [ -z "$(pend)" ]
  [ "$(grep -c 'task_id がその行の cmd の物でない' "$R"/logs/task_gc/2*.log)" -eq 1 ]
}
