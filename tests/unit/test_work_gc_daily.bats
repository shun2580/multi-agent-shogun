#!/usr/bin/env bats
# cmd_541: the daily look through .work while the camp is working (work_gc.sh --daily, work_gc_boot.sh --daily).
# Everything runs in a fake root under BATS_TEST_TMPDIR. Nothing here calls rm; BATS removes BATS_TEST_TMPDIR itself.
# The cmd numbers C900-C903 are made up and differ for every run (900..903 + the pid of this bats run), so two runs at the
# same time do not take each other for a user of their places, and no real directory can be confused with the fixtures.

# The process check matches .work/<place name> in the arguments of any process, and tests here use the same names,
# so a git of one test would look like a user of the place of another: run the tests of this file one by one.
setup_file() { export BATS_NO_PARALLELIZE_WITHIN_FILE=true; }

setup() {
  C900="900$BATS_ROOT_PID" C901="901$BATS_ROOT_PID" C902="902$BATS_ROOT_PID" C903="903$BATS_ROOT_PID"
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  R="$BATS_TEST_TMPDIR/root"
  W="$R/.work"
  export WORK_GC_ROOT="$R" WORK_GC_SESSIONS_DIR="$BATS_TEST_TMPDIR/sessions"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset WORK_GC_ARCHIVE_DIR WORK_GC_SCRIPT WORK_GC_TIMEOUT WORK_GC_STAMP WORK_GC_TODAY WORK_GC_SEND
  mkdir -p "$R/scripts" "$R/config" "$R/queue/tasks" "$R/queue/reports" "$R/queue/archive/cmds" "$W" "$WORK_GC_SESSIONS_DIR"
  cp "$REPO/scripts/work_gc.sh" "$REPO/scripts/work_gc_boot.sh" "$REPO/scripts/kept_copies.py" "$REPO/scripts/task_gc.py" "$R/scripts/"
  printf '最終更新: 2026-01-01\n\n本文\n' >"$R/dashboard.md"
  printf 'commands:\n- id: cmd_'"${C900}"'\n  status: in_progress\n' >"$R/queue/shogun_to_karo.yaml"
  export KEPT_COPIES_SEND="$BATS_TEST_TMPDIR/send"
  SENT="$BATS_TEST_TMPDIR/sent.log"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s"\n' "$SENT" >"$KEPT_COPIES_SEND"
  chmod +x "$KEPT_COPIES_SEND"
  flags on on off
  STAMP="$BATS_TEST_TMPDIR/stamp"
  # a change time cannot be set on a fixture: the daily look is told that two days have passed
  export WORK_GC_NOW=$(($(date +%s) + 172800))
}

# a thing that changed within the last 24 hours of that later "now"
fresh() { touch -d '+47 hours' "$@"; }

teardown() { chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true; }

flags() { printf 'features:\n  work_gc: %s\n  work_gc_daily: %s\n  kept_copies: %s\n' "$1" "$2" "$3" >"$R/config/settings.yaml"; }

# a place whose newest file is $2 old: node_modules, tmp/ and one evidence file
mkplace() {
  mkdir -p "$W/$1/tmp/x" "$W/$1/node_modules/a"
  echo scratch >"$W/$1/tmp/x/f"
  echo dep >"$W/$1/node_modules/a/i.js"
  echo proof >"$W/$1/result.txt"
  find "$W/$1" -exec touch -d "${2:-10 days ago}" {} +
}
has_dep() { [ -f "$W/$1/node_modules/a/i.js" ]; }

task() { # agent cmd status [description]
  printf 'task:\n  task_id: subtask_x\n  parent_cmd: %s\n  status: %s\n  description: |\n    %s\n' "$2" "$3" "${4:-work}" \
    >"$R/queue/tasks/$1.yaml"
}

close_cmd() { # number, how long ago it was closed
  printf "commands:\n- id: cmd_%s\n  status: done\n  completed_at: '%s'\n" "$1" "$(date -d "$2" +%Y-%m-%dT%H:%M:%S%:z)" \
    >"$R/queue/archive/cmds/cmd_$1.yaml"
}

gc() { bash "$R/scripts/work_gc.sh" "$@"; }
boot() { WORK_GC_STAMP="$STAMP" WORK_GC_TODAY=2026-03-01 bash "$R/scripts/work_gc_boot.sh" --daily; }
tsv_line() { local t; t=$(sed -n 's/^tsv: //p' <<<"$output" | tail -n 1); grep -F -- "$1" "$t"; }

@test "--daily removes what can be made again in an old place and keeps the evidence" {
  mkplace cmd${C901}_ashigaru1
  run gc --apply --daily
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_ashigaru1 || false
  [ -f "$W/cmd${C901}_ashigaru1/result.txt" ]
  head -n 1 "$R"/logs/work_gc/*.tsv | grep -q 'days=7 daily'
}

@test "--daily keeps the places of a seat that works on that cmd, and those with no seat in the name" {
  mkplace cmd${C901}_ashigaru1
  mkplace cmd${C901}_ashigaru2
  mkplace cmd${C901}_ashigaru2_b
  mkplace cmd${C901}_gunshi_qc
  mkplace cmd${C901}_tools
  mkplace cmd${C902}_ashigaru2
  task ashigaru2 cmd_${C901} assigned
  run gc --apply --daily
  [ "$status" -eq 0 ]
  has_dep cmd${C901}_ashigaru2
  has_dep cmd${C901}_ashigaru2_b
  has_dep cmd${C901}_tools
  ! has_dep cmd${C901}_ashigaru1 || false
  ! has_dep cmd${C901}_gunshi_qc || false
  ! has_dep cmd${C902}_ashigaru2 || false
  tsv_line cmd${C901}_ashigaru2 | grep -q '席がこの cmd の task で動いている'
  tsv_line cmd${C901}_tools | grep -q '席の名が無い'
}

@test "--daily keeps a place that a running task of another cmd names" {
  mkplace cmd${C901}_ashigaru1
  task ashigaru2 cmd_${C902} in_progress "read .work/cmd${C901}_ashigaru1/result.txt"
  run gc --apply --daily
  has_dep cmd${C901}_ashigaru1
}

@test "--daily looks at each thing: a place with one new file still loses what has not changed" {
  mkplace cmd${C901}_ashigaru1
  mkdir -p "$W/cmd${C901}_ashigaru1/tmp/new" "$W/cmd${C901}_ashigaru1/vendor/b"
  echo n >"$W/cmd${C901}_ashigaru1/tmp/new/f"
  echo v >"$W/cmd${C901}_ashigaru1/vendor/b/v.php"
  echo log >"$W/cmd${C901}_ashigaru1/today.log"
  fresh "$W/cmd${C901}_ashigaru1/tmp/new/f" "$W/cmd${C901}_ashigaru1/vendor/b/v.php" "$W/cmd${C901}_ashigaru1/today.log"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_ashigaru1 || false
  [ ! -e "$W/cmd${C901}_ashigaru1/tmp/x" ]
  [ -f "$W/cmd${C901}_ashigaru1/tmp/new/f" ]
  [ -f "$W/cmd${C901}_ashigaru1/vendor/b/v.php" ]
  [ -f "$W/cmd${C901}_ashigaru1/result.txt" ]
  [ -f "$W/cmd${C901}_ashigaru1/today.log" ]
  tsv_line cmd${C901}_ashigaru1/tmp/new | grep -q '24 時間'
}

@test "--daily does not wait seven days for a cmd place; other places still do" {
  mkplace cmd${C901}_ashigaru1 "now"
  mkplace other "now"
  run gc --apply --daily
  ! has_dep cmd${C901}_ashigaru1 || false
  has_dep other
}

@test "--daily keeps a thing made just now even when its files carry an old date" {
  mkplace cmd${C901}_ashigaru1
  export WORK_GC_NOW=$(date +%s)
  run gc --apply --daily
  has_dep cmd${C901}_ashigaru1
  [ -f "$W/cmd${C901}_ashigaru1/tmp/x/f" ]
}

@test "--daily cleans the tmp/ of a place that holds a worktree, and nothing else of it" {
  mkplace cmd${C901}_ashigaru1
  git init -q "$R"
  git -C "$R" commit -q --allow-empty -m init
  git -C "$R" worktree add -q "$W/cmd${C901}_ashigaru1/wt" -b w1
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd${C901}_ashigaru1/tmp/x" ]
  has_dep cmd${C901}_ashigaru1
  [ -d "$W/cmd${C901}_ashigaru1/wt" ]
}

# a process that holds something of a place until let_go. It has no fixed life time that a busy machine could outrun
# (it gives up by itself after 5 minutes), and the test goes on only once it is in place.
holding() { # what the process does before it says it is there
  ( eval "$1" && : >"$BATS_TEST_TMPDIR/held" && for _ in $(seq 1 3000); do [ ! -e "$BATS_TEST_TMPDIR/release" ] && [ -d "$BATS_TEST_TMPDIR" ] || break; sleep 0.1; done ) >/dev/null 2>&1 3>&- &
  for _ in $(seq 1 600); do [ -e "$BATS_TEST_TMPDIR/held" ] && return 0; sleep 0.1; done
  return 1
}
let_go() { : >"$BATS_TEST_TMPDIR/release"; wait; }

@test "--daily keeps a place that is the working directory of a process" {
  mkplace cmd${C901}_ashigaru1
  holding 'cd "$W/cmd${C901}_ashigaru1/tmp"'
  run gc --apply --daily
  let_go
  has_dep cmd${C901}_ashigaru1
  tsv_line cmd${C901}_ashigaru1 | grep -q 'process'
}

@test "--daily keeps a place with a file held open by a process" {
  mkplace cmd${C901}_ashigaru1
  holding 'exec 5<"$W/cmd${C901}_ashigaru1/result.txt"'
  run gc --apply --daily
  let_go
  has_dep cmd${C901}_ashigaru1
}

@test "--daily looks at the tasks again right before it removes: a task that starts during the run is seen" {
  mkplace cmd${C901}_ashigaru1
  local real
  real="$(command -v du)"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # du is called for the place before the removal: at that moment a task appears
  cat >"$BATS_TEST_TMPDIR/bin/du" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *cmd${C901}_ashigaru1) printf 'task:\n  parent_cmd: cmd_'"${C903}"'\n  status: assigned\n  description: use cmd'"${C901}"'_ashigaru1\n' >"$R/queue/tasks/ashigaru3.yaml" ;;
esac
exec "$real" "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/du"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  [ -f "$R/queue/tasks/ashigaru3.yaml" ]
  has_dep cmd${C901}_ashigaru1
}

@test "--daily: an old local-scan run that a process is using stays" {
  mkplace local-scan/run.aaa$BATS_ROOT_PID
  mkplace local-scan/run.bbb$BATS_ROOT_PID
  holding 'cd "$W/local-scan/run.aaa$BATS_ROOT_PID"'
  run gc --apply --daily
  let_go
  [ -d "$W/local-scan/run.aaa$BATS_ROOT_PID" ]
  [ ! -e "$W/local-scan/run.bbb$BATS_ROOT_PID" ]
}

@test "--daily never packs and cannot be combined with --cmd or --place" {
  mkplace cmd${C901}_ashigaru1
  mkdir -p "$BATS_TEST_TMPDIR/arch"
  WORK_GC_ARCHIVE_DIR="$BATS_TEST_TMPDIR/arch" run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/arch")" ]
  [ -f "$W/cmd${C901}_ashigaru1/result.txt" ]
  run gc --apply --daily --cmd ${C901}
  [ "$status" -eq 2 ]
  run gc --apply --daily --place cmd${C901}_ashigaru1
  [ "$status" -eq 2 ]
}

@test "boot --daily: every flag off does nothing but stamp the day" {
  flags off off off
  mkplace cmd${C901}_ashigaru1
  run boot
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  has_dep cmd${C901}_ashigaru1
  [ "$(cat "$STAMP")" = 2026-03-01 ]
  [ ! -d "$R/logs/work_gc" ]
}

@test "boot --daily: removes only when work_gc and work_gc_daily are both on" {
  local pair
  mkplace cmd${C901}_ashigaru1
  for pair in "on off" "off on" "dry-run on" "on yes"; do
    flags $pair off
    run boot
    has_dep cmd${C901}_ashigaru1 || { echo "removed with: $pair"; return 1; }
  done
  flags on on off
  run boot
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_ashigaru1 || false
  [ "$(cat "$STAMP")" = 2026-03-01 ]
}

@test "boot --daily: kept_copies alone lists a left-behind copy and tells the karo, removing nothing" {
  flags off off on
  mkplace cmd${C901}_ashigaru1
  git init -q "$W/cmd${C901}_ashigaru1/clone"
  echo x >"$W/cmd${C901}_ashigaru1/clone/x"
  find "$W/cmd${C901}_ashigaru1" -exec touch -d '40 days ago' {} +
  run boot
  [ "$status" -eq 0 ]
  has_dep cmd${C901}_ashigaru1
  grep -q '^cmd'"${C901}"'_ashigaru1/clone' "$R/queue/kept_copies.tsv"
  # the day it is first listed it is not over yet, however old the directory is
  [ ! -s "$SENT" ]
  KEPT_COPIES_TODAY="$(date -d '+8 days' +%F)" KEPT_COPIES_ROOT="$R" python3 -I "$R/scripts/kept_copies.py" notify
  grep -q 'cmd'"${C901}"'_ashigaru1/clone' "$SENT"
}

@test "boot --daily: after removing, the copy with unsaved work stays and is in the ledger" {
  flags on on on
  mkplace cmd${C901}_ashigaru1
  git init -q "$W/cmd${C901}_ashigaru1/clone"
  echo x >"$W/cmd${C901}_ashigaru1/clone/x"
  find "$W/cmd${C901}_ashigaru1" -exec touch -d '40 days ago' {} +
  run boot
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_ashigaru1 || false
  [ -f "$W/cmd${C901}_ashigaru1/clone/x" ]
  grep -q '^cmd'"${C901}"'_ashigaru1/clone' "$R/queue/kept_copies.tsv"
}

@test "boot --daily: while another run holds a lock there is no stamp and nothing is removed" {
  mkplace cmd${C901}_ashigaru1
  mkdir -p "$R/logs/work_gc"
  local lock
  for lock in .daily.lock .archive.lock .lock; do
    exec 5>"$R/logs/work_gc/$lock"
    flock -n 5
    run boot
    [ "$status" -eq 0 ]
    [ -z "$output" ] || { echo "$lock: $output"; return 1; }
    [ ! -f "$STAMP" ] || { echo "stamped under $lock"; return 1; }
    has_dep cmd${C901}_ashigaru1
    exec 5>&-
  done
  run boot
  ! has_dep cmd${C901}_ashigaru1 || false
  [ -f "$STAMP" ]
}

@test "boot --daily: a failed sweep is stamped and put on the dashboard" {
  printf '#!/usr/bin/env bash\necho "tsv: /x/y.tsv"\nexit 1\n' >"$BATS_TEST_TMPDIR/fail.sh"
  WORK_GC_SCRIPT="$BATS_TEST_TMPDIR/fail.sh" run boot
  [ "$status" -eq 0 ]
  [ -f "$STAMP" ]
  grep -q 'work_gc 失敗(日の片づけ・exit 1): /x/y.tsv' "$R/dashboard.md"
}

@test "boot --daily: the sweep is stopped at the time limit" {
  printf '#!/usr/bin/env bash\nsleep 8\n' >"$BATS_TEST_TMPDIR/slow.sh"
  WORK_GC_SCRIPT="$BATS_TEST_TMPDIR/slow.sh" WORK_GC_TIMEOUT=1 run boot
  grep -q 'exit 124' "$R/dashboard.md"
}

@test "boot --daily: the sweep runs with a low priority" {
  printf '#!/usr/bin/env bash\nnice >"%s"\n' "$BATS_TEST_TMPDIR/nice" >"$BATS_TEST_TMPDIR/n.sh"
  WORK_GC_SCRIPT="$BATS_TEST_TMPDIR/n.sh" run boot
  [ "$(cat "$BATS_TEST_TMPDIR/nice")" = 19 ]
}

@test "--daily: a task that names a local-scan run during the run is seen before the removal" {
  mkplace local-scan/run.aaa
  local real
  real="$(command -v find)"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\ncase "$*" in\n  *run.aaa*-mmin*) printf "task:\\n  status: assigned\\n  description: use run.aaa\\n" >"%s" ;;\nesac\nexec "%s" "$@"\n' \
    "$R/queue/tasks/ashigaru3.yaml" "$real" >"$BATS_TEST_TMPDIR/bin/find"
  chmod +x "$BATS_TEST_TMPDIR/bin/find"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  [ -f "$R/queue/tasks/ashigaru3.yaml" ]
  [ -d "$W/local-scan/run.aaa" ]
}

@test "--daily: when the processes cannot be looked at, nothing is removed" {
  mkplace cmd${C901}_ashigaru1
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # only the look at the processes fails; the review check still works, so it cannot stand in for this guard
  local real
  real="$(command -v python3)"
  printf '#!/usr/bin/env bash\ncase "$*" in\n  *task_gc.py*|*"import yaml"*) exec "%s" "$@" ;;\nesac\nexit 2\n' "$real" >"$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  has_dep cmd${C901}_ashigaru1
  tsv_line cmd${C901}_ashigaru1 | grep -q '確かめられぬ'
}

@test "--daily leaves a place marked with _keep" {
  mkplace cmd${C901}_ashigaru1
  : >"$W/cmd${C901}_ashigaru1/_keep"
  run gc --apply --daily
  has_dep cmd${C901}_ashigaru1
  [ -f "$W/cmd${C901}_ashigaru1/tmp/x/f" ]
}

# ── E1: the age look comes before the borrower check ──
# A is an old clone, B borrows A's objects (clone --shared). Both are clean and pushed as far as git can tell.
mkborrow() { # dir
  git init -q "$BATS_TEST_TMPDIR/up"
  echo a >"$BATS_TEST_TMPDIR/up/f"
  git -C "$BATS_TEST_TMPDIR/up" add f
  git -C "$BATS_TEST_TMPDIR/up" commit -qm c
  mkdir -p "$1"
  git clone -q "$BATS_TEST_TMPDIR/up" "$1/A"
  git clone -q --shared "$1/A" "$1/B"
  git -C "$1/A" remote set-url origin https://github.com/x/y.git
  git -C "$1/B" remote set-url origin https://github.com/x/y.git
  grep -q '/A/.git/objects' "$1/B/.git/objects/info/alternates"
}

@test "--daily keeps the lender of a new copy: the two in tmp/" {
  local d="$W/cmd${C901}_ashigaru1/tmp"
  mkborrow "$d"
  fresh "$d/B/f"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -d "$d/A" ]
  [ -d "$d/B" ]
  git -C "$d/B" log -1 --oneline
  tsv_line cmd${C901}_ashigaru1/tmp/A | grep -q '借りている写しが残る'
}

@test "--daily keeps the lender of a new copy: the two in another dir" {
  local d="$W/cmd${C901}_ashigaru1/work"
  mkborrow "$d"
  fresh "$d/B/f"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -d "$d/A" ]
  [ -d "$d/B" ]
  git -C "$d/B" log -1 --oneline
}

@test "--daily removes the lender and the borrower when both are old" {
  mkborrow "$W/cmd${C901}_ashigaru1/tmp"
  mkborrow2="$W/cmd${C901}_ashigaru2/work"
  mkdir -p "$mkborrow2"
  git clone -q "$BATS_TEST_TMPDIR/up" "$mkborrow2/A"
  git clone -q --shared "$mkborrow2/A" "$mkborrow2/B"
  git -C "$mkborrow2/A" remote set-url origin https://github.com/x/y.git
  git -C "$mkborrow2/B" remote set-url origin https://github.com/x/y.git
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ ! -e "$W/cmd${C901}_ashigaru1/tmp/A" ]
  [ ! -e "$W/cmd${C901}_ashigaru1/tmp/B" ]
  [ ! -e "$mkborrow2/A" ]
  [ ! -e "$mkborrow2/B" ]
}

@test "--daily removes nothing of a place when something changes after the age look" {
  local d="$W/cmd${C901}_ashigaru1/tmp" real
  mkborrow "$d"
  mkdir -p "$W/cmd${C901}_ashigaru1/node_modules/a"
  echo dep >"$W/cmd${C901}_ashigaru1/node_modules/a/i.js"
  real="$(command -v python3)"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # the review check runs right before the removal: at that moment B changes
  printf '#!/usr/bin/env bash\ncase "$*" in\n  *task_gc.py*) [ -e "%s" ] && touch -d "+47 hours" "%s"; : >"%s" ;;\nesac\nexec "%s" "$@"\n' \
    "$BATS_TEST_TMPDIR/asked" "$d/B/f" "$BATS_TEST_TMPDIR/asked" "$real" >"$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -d "$d/A" ]
  [ -d "$d/B" ]
  has_dep cmd${C901}_ashigaru1
  tsv_line cmd${C901}_ashigaru1 | grep -q '見の後に変わった物'
}

# ── the review check (scripts/task_gc.py) ──
report() { # seat task_id cmd
  printf 'worker_id: %s\ntask_id: %s\nparent_cmd: %s\nstatus: done\n' "$1" "$2" "$3" >"$R/queue/reports/$1_report_$2.yaml"
}
verdict() { # seat task_id cmd pass|fail
  printf 'worker_id: gunshi\ntask_id: qc_%s\nparent_cmd: %s\nresult:\n  ashigaru_worker_id: %s\n  ashigaru_task_id: %s\n  qa_decision: %s\n' \
    "$2" "$3" "$1" "$2" "$4" >"$R/queue/reports/gunshi_report_qc_$2.yaml"
}

@test "--daily keeps the place of a seat whose work of that cmd is not passed yet" {
  mkplace cmd${C901}_ashigaru1
  mkplace cmd${C901}_ashigaru2
  mkplace cmd${C901}_ashigaru3
  report ashigaru1 subtask_a cmd_${C901}
  report ashigaru2 subtask_b cmd_${C901}
  verdict ashigaru2 subtask_b cmd_${C901} fail
  report ashigaru3 subtask_c cmd_${C901}
  verdict ashigaru3 subtask_c cmd_${C901} pass
  run gc --apply --daily
  [ "$status" -eq 0 ]
  has_dep cmd${C901}_ashigaru1
  has_dep cmd${C901}_ashigaru2
  ! has_dep cmd${C901}_ashigaru3 || false
  tsv_line cmd${C901}_ashigaru1 | grep -q '点検が通っていない'
  tsv_line cmd${C901}_ashigaru1 | grep -q 'subtask_a'
}

@test "T3c: --daily takes what has not changed for 72 hours even while a review waits" {
  mkplace cmd${C901}_ashigaru1
  report ashigaru1 subtask_a cmd_${C901}
  WORK_GC_NOW=$(($(date +%s) + 345600)) run gc --apply --daily
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_ashigaru1 || false
  [ ! -e "$W/cmd${C901}_ashigaru1/tmp/x" ]
  [ -f "$W/cmd${C901}_ashigaru1/result.txt" ]
  tsv_line cmd${C901}_ashigaru1/node_modules | grep -q '72 時間変わらぬ'
}

@test "T3c: while a review waits, what changed within 72 hours stays, what is older goes" {
  mkplace cmd${C901}_ashigaru1
  mkdir -p "$W/cmd${C901}_ashigaru1/tmp/two_days"
  echo n >"$W/cmd${C901}_ashigaru1/tmp/two_days/f"
  report ashigaru1 subtask_a cmd_${C901}
  # "now" is four days on; this thing changed two days before that
  touch -d '+2 days' "$W/cmd${C901}_ashigaru1/tmp/two_days/f" "$W/cmd${C901}_ashigaru1/tmp/two_days"
  WORK_GC_NOW=$(($(date +%s) + 345600)) run gc --apply --daily
  [ -f "$W/cmd${C901}_ashigaru1/tmp/two_days/f" ]
  [ ! -e "$W/cmd${C901}_ashigaru1/tmp/x" ]
  tsv_line cmd${C901}_ashigaru1/tmp/two_days | grep -q '72 時間の内に変わった物'
}

@test "T3c: a report that arrives during the run raises the age before anything is removed" {
  mkborrow "$W/cmd${C901}_ashigaru1/tmp"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\ncase "$*" in *info/alternates*) printf "worker_id: ashigaru1\\ntask_id: subtask_a\\nparent_cmd: cmd_'"${C901}"'\\n" >"%s" ;; esac\nexec "%s" "$@"\n' \
    "$R/queue/reports/ashigaru1_report_subtask_a.yaml" "$(command -v timeout)" >"$BATS_TEST_TMPDIR/bin/timeout"
  chmod +x "$BATS_TEST_TMPDIR/bin/timeout"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  [ -f "$R/queue/reports/ashigaru1_report_subtask_a.yaml" ]
  [ -d "$W/cmd${C901}_ashigaru1/tmp/A" ]
  tsv_line cmd${C901}_ashigaru1 | grep -q '72 時間の見の後に変わった物'
}

@test "--daily: a place with no seat in its name waits for every seat of that cmd" {
  mkplace cmd${C901}_tools
  mkplace cmd${C902}_tools
  report ashigaru4 subtask_a cmd_${C901}
  run gc --apply --daily
  has_dep cmd${C901}_tools
  ! has_dep cmd${C902}_tools || false
}

@test "--daily keeps the gunshi place while a report of that cmd waits for its verdict" {
  mkplace cmd${C901}_gunshi
  report ashigaru4 subtask_a cmd_${C901}
  run gc --apply --daily
  has_dep cmd${C901}_gunshi
}

@test "--daily does not ask for reviews of a closed cmd" {
  mkplace cmd${C900}_ashigaru1
  printf 'commands:\n- id: cmd_999\n  status: in_progress\n' >"$R/queue/shogun_to_karo.yaml"
  close_cmd ${C900} '3 days ago'
  report ashigaru1 subtask_a cmd_${C900}
  run gc --apply --daily
  ! has_dep cmd${C900}_ashigaru1 || false
}

@test "--daily keeps the cmd places when the review check is not there or does not work" {
  local how
  for how in missing broken no-function; do
    mkplace cmd${C901}_ashigaru1
    case "$how" in
      missing) mv "$R/scripts/task_gc.py" "$R/scripts/task_gc.py.off" ;;
      broken) printf 'def (\n' >"$R/scripts/task_gc.py" ;;
      no-function) printf 'x = 1\n' >"$R/scripts/task_gc.py" ;;
    esac
    WORK_GC_NOW=$(($(date +%s) + 8640000)) run gc --apply --daily   # age does not open this door
    has_dep cmd${C901}_ashigaru1 || { echo "removed with: $how"; return 1; }
    tsv_line cmd${C901}_ashigaru1 | grep -q '点検' || { echo "no reason with: $how"; return 1; }
  done
}

@test "--daily keeps a tmp/ that is itself a copy with unsaved work" {
  mkplace cmd${C901}_ashigaru1
  local t="$W/cmd${C901}_ashigaru1/tmp"
  git init -q "$t"
  find "$t" -exec touch -d '10 days ago' {} +
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -d "$t/.git" ]
  [ -f "$t/x/f" ]
}

@test "--daily in a place that holds a worktree: old things of tmp/ go, new ones and their lenders stay" {
  mkplace cmd${C901}_ashigaru1
  git init -q "$R"
  git -C "$R" commit -q --allow-empty -m init
  git -C "$R" worktree add -q "$W/cmd${C901}_ashigaru1/wt" -b w1
  local d="$W/cmd${C901}_ashigaru1/tmp"
  mkborrow "$d"
  fresh "$d/B/f"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ ! -e "$d/x" ]
  [ -d "$d/A" ]
  [ -d "$d/B" ]
  git -C "$d/B" log -1 --oneline
  [ -d "$W/cmd${C901}_ashigaru1/wt" ]
}

# --- a commit made while the borrower scan walks ----------------------------------------------

@test "--daily keeps a copy that gets a commit during the borrower scan" {
  mkborrow "$W/cmd${C901}_ashigaru1/tmp"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\ncase "$*" in *info/alternates*) git -C "%s" commit -q --allow-empty -m local ;; esac\nexec "%s" "$@"\n' \
    "$W/cmd${C901}_ashigaru1/tmp/A" "$(command -v timeout)" >"$BATS_TEST_TMPDIR/bin/timeout"
  chmod +x "$BATS_TEST_TMPDIR/bin/timeout"
  # four days on: the copy is old for the age look, only the change since the run began can keep it
  WORK_GC_NOW=$(($(date +%s) + 345600)) PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  [ "$(git -C "$W/cmd${C901}_ashigaru1/tmp/A" log -1 --format=%s)" = local ]
  tsv_line cmd${C901}_ashigaru1 | grep -q '見ている間に変わったか読めぬ'
}

# --- a file dated in the future -----------------------------------------------------------------

@test "--daily: a file dated 2033 goes once nothing has touched it for a day, and stays before that" {
  mkplace cmd${C901}_ashigaru1
  touch -d '2033-05-18 12:00' "$W/cmd${C901}_ashigaru1/tmp/x/f"
  WORK_GC_NOW=$(date +%s) run gc --apply --daily
  [ -f "$W/cmd${C901}_ashigaru1/tmp/x/f" ]
  WORK_GC_NOW=$(($(date +%s) + 172800)) run gc --apply --daily
  [ ! -e "$W/cmd${C901}_ashigaru1/tmp/x" ]
}

# --- cmd_541: a task that arrives while the things of a place are being removed -------------------

# runs the shell text once, when the first thing under a place whose path matches $2 is removed
at_first_removal() { # shell text, place name
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/bash\ncase "$*" in *"/%s/"*) if [ ! -e "%s" ]; then : >"%s"; %s; fi ;; esac\nexec %s "$@"\n' \
    "$2" "$BATS_TEST_TMPDIR/hit.$2" "$BATS_TEST_TMPDIR/hit.$2" "$1" "$(command -v rm)" >"$BATS_TEST_TMPDIR/bin/rm"
  chmod +x "$BATS_TEST_TMPDIR/bin/rm"
}
# one of the two rebuildable things went before the task was there, the other one stayed
one_left() { # place
  local n=0
  if has_dep "$1"; then n=$((n + 1)); fi
  if [ -e "$W/$1/tmp/x/f" ]; then n=$((n + 1)); fi
  [ -e "$BATS_TEST_TMPDIR/hit.$1" ] && [ "$n" -eq 1 ]
}
seat_gets_task() { # the text of a task file for ashigaru1, written at the first removal in place $1
  printf '%b' "$2" >"$BATS_TEST_TMPDIR/late.$1"
  at_first_removal "cp '$BATS_TEST_TMPDIR/late.$1' '$R/queue/tasks/ashigaru1.yaml'" "$1"
}
assigned_task() { printf 'task:\\n  task_id: subtask_y\\n  parent_cmd: cmd_%s\\n  status: assigned\\n  description: other work\\n' "$C901"; }

@test "cmd_541 --daily: the seat gets a task of the cmd while its things are being removed: the rest stays" {
  local p=cmd${C901}_ashigaru1
  mkplace $p
  seat_gets_task $p "$(assigned_task)"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  one_left $p
  tsv_line $p | grep -q '置き場の席がこの cmd の task で動いている'
}

@test "cmd_541 --place: the seat gets a task of the cmd while its things are being removed: the rest stays" {
  local p=cmd${C901}_ashigaru1
  mkplace $p
  seat_gets_task $p "$(assigned_task)"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --place $p
  one_left $p
}

@test "cmd_541 --cmd: the seat gets a task of the cmd while its things are being removed: the rest stays" {
  local p=cmd${C901}_ashigaru1
  mkplace $p
  close_cmd $C901 now
  seat_gets_task $p "$(assigned_task)"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --cmd $C901
  one_left $p
}

@test "cmd_541 --apply: the seat gets a task of the cmd while its things are being removed: the rest stays" {
  local p=cmd${C901}_ashigaru1
  mkplace $p
  close_cmd $C901 now
  seat_gets_task $p "$(assigned_task)"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply
  one_left $p
}

@test "cmd_541: a task file that is only half written while things are being removed keeps the rest" {
  local i=0 text p
  for text in "task:\\n  task_id: subtask_y\\n  parent_cmd: cmd_${C901}\\n" \
    "task:\\n  task_id: subtask_y\\n  parent_cmd: cmd_${C901}\\n  status: assi" \
    "task:\\n  task_id: subtask_y\\n  status: assigned\\n" ""; do
    i=$((i + 1)); p=cmd${C901}_ashigaru1_$i
    mkplace $p
    task ashigaru1 cmd_1 done
    seat_gets_task $p "$text"
    PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --place $p
    one_left $p
  done
}

@test "cmd_541: a task file that cannot be read through holds its seat and the places without an owner, not other seats" {
  mkplace cmd${C901}_ashigaru1
  mkplace cmd${C901}_ashigaru2
  mkplace cmd${C901}_notes
  mkplace local-scan/run.a
  printf 'task:\n  task_id: subtask_y\n  parent_cmd: cmd_%s\n' "$C901" >"$R/queue/tasks/ashigaru2.yaml"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_ashigaru1 || false
  has_dep cmd${C901}_ashigaru2
  has_dep cmd${C901}_notes
  has_dep local-scan/run.a
  tsv_line cmd${C901}_ashigaru2 | grep -q 'task の file を読み切れぬ'
  tsv_line cmd${C901}_notes | grep -q '持ち主の分からぬ置き場'
  # the file is whole again: the same things go
  task ashigaru2 cmd_1 done
  run gc --apply --daily
  ! has_dep cmd${C901}_ashigaru2 || false
  ! has_dep cmd${C901}_notes || false
  [ ! -e "$W/local-scan/run.a" ]
}

@test "cmd_541: a run that only looks says what it would remove, not that it removed" {
  mkplace cmd${C901}_ashigaru1
  run gc --daily
  [ "$status" -eq 0 ]
  has_dep cmd${C901}_ashigaru1
  tsv_line cmd${C901}_ashigaru1 | grep -q '作り直せる物だけ消す予定'
  ! tsv_line cmd${C901}_ashigaru1 | grep -q '作り直せる物だけ消した' || false
}

# a find that fails for one kind of question only
failing_find() { # case pattern over the arguments
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/bash\ncase "$*" in %s) exit 1 ;; esac\nexec %s "$@"\n' "$1" "$(command -v find)" >"$BATS_TEST_TMPDIR/bin/find"
  chmod +x "$BATS_TEST_TMPDIR/bin/find"
}

@test "cmd_541: when the 24 hour look cannot be made, nothing goes" {
  mkplace cmd${C901}_ashigaru1
  failing_find '*-links*) ;; *-prune*-newerct*'
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  has_dep cmd${C901}_ashigaru1
  [ -f "$W/cmd${C901}_ashigaru1/tmp/x/f" ]
}

@test "cmd_541: when the look for changes since the run began cannot be made, nothing goes" {
  mkplace cmd${C901}_ashigaru1
  failing_find '*-links*'
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  has_dep cmd${C901}_ashigaru1
  [ -f "$W/cmd${C901}_ashigaru1/tmp/x/f" ]
  tsv_line cmd${C901}_ashigaru1 | grep -q '見ている間に変わったか読めぬ'
}

# --- cmd_541: sizes are what the disk really holds ------------------------------------------------

# the size column of the row whose path is $1 and whose action is $2, in the run just made
size_at() { local t; t=$(sed -n 's/^tsv: //p' <<<"$output" | tail -n 1); awk -F'\t' -v p="$1" -v a="$2" '$1 == p && $3 == a { print $2 }' "$t"; }

@test "cmd_541: sizes are counted in allocated blocks: a sparse file does not swell the kept or the removed rows" {
  local p=cmd${C901}_ashigaru1 k=cmd${C901}_ashigaru2 t
  mkplace $p
  mkplace $k
  truncate -s 1G "$W/$p/image.raw" "$W/$p/node_modules/a/hole.bin" "$W/$k/image.raw"
  : >"$W/$k/_keep"
  find "$W/$p" "$W/$k" -exec touch -d '10 days ago' {} +
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -f "$W/$p/image.raw" ]
  [ "$(size_at "$W/$p/node_modules" 消した)" -lt 1048576 ]
  [ "$(size_at "$W/$p" 残した)" -gt 0 ]
  [ "$(size_at "$W/$p" 残した)" -lt 1048576 ]
  [ "$(size_at "$W/$k" 残した)" -gt 0 ]
  [ "$(size_at "$W/$k" 残した)" -lt 1048576 ]
  t=$(sed -n 's/^tsv: //p' <<<"$output" | tail -n 1)
  [ "$(awk -F'\t' '$1 == "合計(残す)" { print $2 }' "$t")" -lt 1048576 ]
}

# --- cmd_541: the daily run tells karo about a task file it cannot read through -------------------

broken() { printf 'task:\n  task_id: subtask_y\n  parent_cmd: cmd_%s\n' "$C901" >"$R/queue/tasks/$1.yaml"; }
teller() { # exit code of the sender
  export WORK_GC_SEND="$BATS_TEST_TMPDIR/tell" TOLD="$BATS_TEST_TMPDIR/told.log"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s"\nexit %s\n' "$TOLD" "${1:-0}" >"$WORK_GC_SEND"
  chmod +x "$WORK_GC_SEND"
}
told() { [ -f "$TOLD" ] && wc -l <"$TOLD" || echo 0; }
boot_on() { WORK_GC_STAMP="$STAMP" WORK_GC_TODAY="$1" bash "$R/scripts/work_gc_boot.sh" --daily; }

@test "cmd_541: a task file without a status is told once a day, with the seat, the file and the reason" {
  teller
  broken ashigaru3
  mkplace cmd${C901}_notes
  run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  [ "$(told)" -eq 1 ]
  grep -qF 'ashigaru3(queue/tasks/ashigaru3.yaml・status の行が無いか字が読めない)' "$TOLD"
  has_dep cmd${C901}_notes
  run boot_on 2026-03-01
  [ "$(told)" -eq 1 ]
  run boot_on 2026-03-02
  [ "$(told)" -eq 2 ]
}

@test "cmd_541: another seat that cannot be read is new content and is told the same day" {
  teller
  broken ashigaru3
  run boot_on 2026-03-01
  printf 'task:\n  status: asigned\n' >"$R/queue/tasks/ashigaru4.yaml"
  run boot_on 2026-03-01
  [ "$(told)" -eq 2 ]
  tail -n 1 "$TOLD" | grep -qF 'ashigaru4(queue/tasks/ashigaru4.yaml・知らない status の字(asigned))'
  run boot_on 2026-03-01
  [ "$(told)" -eq 2 ]
}

@test "cmd_541: nothing is told when every task file can be read" {
  teller
  task ashigaru2 cmd_${C901} assigned
  task ashigaru3 cmd_1 done
  run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  [ "$(told)" -eq 0 ]
}

@test "cmd_541: a task file that is whole again by the end of the run is not told" {
  teller
  broken ashigaru3
  mkplace cmd${C901}_ashigaru1
  printf 'task:\n  status: done\n' >"$BATS_TEST_TMPDIR/whole.yaml"
  at_first_removal "cp '$BATS_TEST_TMPDIR/whole.yaml' '$R/queue/tasks/ashigaru3.yaml'" cmd${C901}_ashigaru1
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  [ -e "$BATS_TEST_TMPDIR/hit.cmd${C901}_ashigaru1" ]
  [ "$(told)" -eq 0 ]
}

@test "cmd_541: a notice that could not be sent is sent by the next run" {
  teller 1
  broken ashigaru3
  run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  teller 0
  : >"$TOLD"
  run boot_on 2026-03-01
  [ "$(told)" -eq 1 ]
}

@test "cmd_544: a day the real work_gc stops on an unreadable task file is not recorded as a success" {
  local ok="$R/logs/work_gc/daily_ok_at"
  teller
  mkplace cmd${C901}_notes
  mkdir -p "$R/logs/work_gc"
  echo 1000 >"$ok"
  printf '<!-- WORK_GC_STATUS_START -->\n> 🚨 work_gc 失敗(前の分)\n<!-- WORK_GC_STATUS_END -->\n' >>"$R/dashboard.md"
  blind noperm
  run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  has_dep cmd${C901}_notes
  grep -q $'^# stop\t' "$R"/logs/work_gc/*.tsv
  [ "$(cat "$ok")" = 1000 ]
  grep -qF 'work_gc 失敗(前の分)' "$R/dashboard.md"
  [ "$(cat "$STAMP")" = "2026-03-01" ]
  [ "$(told)" -eq 1 ]
  sighted
  run boot_on 2026-03-02
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_notes || false
  [ "$(cat "$ok")" != 1000 ]
  ! grep -qF 'work_gc 失敗(前の分)' "$R/dashboard.md" || false
}

@test "cmd_541: without a test sender the notice goes to karo through inbox_write.sh" {
  printf '#!/usr/bin/env bash\nprintf "%%s|%%s|%%s|%%s\\n" "$1" "$2" "$3" "$4" >>"%s"\n' "$BATS_TEST_TMPDIR/inbox.log" >"$R/scripts/inbox_write.sh"
  broken ashigaru3
  run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  grep -q '^karo|日の片づけ: .*ashigaru3.*|work_gc_unreadable|bgjob$' "$BATS_TEST_TMPDIR/inbox.log"
}

@test "cmd_541: while a task file cannot be opened, every place of an open cmd is kept, and it goes once the file is readable" {
  mkplace cmd${C901}_ashigaru1
  mkplace cmd${C901}_ashigaru2
  mkplace cmd${C901}_notes
  task ashigaru2 cmd_1 done
  chmod 000 "$R/queue/tasks/ashigaru2.yaml"
  run gc --apply --daily
  chmod 644 "$R/queue/tasks/ashigaru2.yaml"
  [ "$status" -eq 0 ]
  has_dep cmd${C901}_ashigaru1
  tsv_line cmd${C901}_ashigaru1 | grep -q 'task の file を読み切れぬ'
  has_dep cmd${C901}_ashigaru2
  has_dep cmd${C901}_notes
  tsv_line cmd${C901}_ashigaru2 | grep -q 'task の file を読み切れぬ'
  grep -qP '^# unreadable_task\tashigaru2\tfile を読めない$' "$R"/logs/work_gc/*.tsv
  run gc --apply --daily
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_ashigaru1 || false
}

@test "cmd_541: a seat that could be read at the start is not told when its task file breaks during the run" {
  teller
  task ashigaru3 cmd_1 done
  mkplace cmd${C901}_ashigaru1
  printf 'task:\n  task_id: subtask_y\n' >"$BATS_TEST_TMPDIR/broken.yaml"
  at_first_removal "cp '$BATS_TEST_TMPDIR/broken.yaml' '$R/queue/tasks/ashigaru3.yaml'" cmd${C901}_ashigaru1
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  [ -e "$BATS_TEST_TMPDIR/hit.cmd${C901}_ashigaru1" ]
  [ "$(told)" -eq 0 ]
}

# --- cmd_541: a task file that cannot be read through stops every removal of places --------------
# karo.yaml is not the file of the seat that owns the place: only the names written in it could hold the place

blind() { # kind
  local f="$R/queue/tasks/karo.yaml"
  case "$1" in
    noperm) printf 'task:\n  status: done\n' >"$f"; chmod 000 "$f" ;;
    broken) printf 'task:\n  status: done\n  description: "cut off\n' >"$f" ;;
    empty) : >"$f" ;;
    spaces) printf '\n  \n' >"$f" ;;
    scalar) printf 'task\n' >"$f" ;;
  esac
}
sighted() { chmod 644 "$R/queue/tasks/karo.yaml"; printf 'task:\n  status: done\n' >"$R/queue/tasks/karo.yaml"; }
# one place with a seat in the name, one without, and one closed cmd
blind_board() {
  mkplace cmd${C901}_ashigaru1
  mkplace cmd${C901}_notes
  mkplace cmd${C902}_ashigaru2
  mkplace local-scan/run.a
  find "$W" -exec touch -d '10 days ago' {} +
  task ashigaru1 cmd_1 done
  close_cmd "${C902}" '1 hour ago'
}
all_stay() {
  has_dep cmd${C901}_ashigaru1 && has_dep cmd${C901}_notes && has_dep cmd${C902}_ashigaru2 && has_dep local-scan/run.a &&
    [ -f "$W/cmd${C901}_ashigaru1/tmp/x/f" ] && [ -f "$W/cmd${C902}_ashigaru2/tmp/x/f" ]
}

blind_case() { # kind reason
  local p
  blind_board
  blind "$1"
  # one place (the task-by-task run): ends 0, and the reason is one that task_gc.py tries again
  run gc --apply --place cmd${C901}_ashigaru1
  [ "$status" -eq 0 ]
  all_stay
  tsv_line cmd${C901}_ashigaru1 | grep -qF "task の file を読み切れぬ"
  tsv_line cmd${C901}_ashigaru1 | grep -qF "queue/tasks/karo.yaml($2)"
  # the daily run: ends 0 and leaves the line that is told to karo
  run gc --apply --daily
  [ "$status" -eq 0 ]
  all_stay
  tsv_line cmd${C901}_notes | grep -qF "queue/tasks/karo.yaml($2)"
  grep -qF "$(printf '# unreadable_task\tkaro\t%s' "$2")" "$R"/logs/work_gc/*.tsv
  # the closing run and the run by days: end 1, so the failure notice of the caller goes out
  run gc --apply --cmd "${C902}"
  [ "$status" -eq 1 ]
  all_stay
  tsv_line cmd${C902}_ashigaru2 | grep -qF "queue/tasks/karo.yaml($2)"
  run gc --apply
  [ "$status" -eq 1 ]
  all_stay
  tsv_line cmd${C901}_notes | grep -qF "queue/tasks/karo.yaml($2)"
  # a run that only looks says the same
  run gc --daily
  [ "$status" -eq 0 ]
  ! tsv_line cmd${C901}_notes | grep -q '消す予定' || false
  # the file is whole again: the same runs remove what they removed before
  sighted
  run gc --apply --place cmd${C901}_ashigaru1
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_ashigaru1 || false
  run gc --apply --cmd "${C902}"
  [ "$status" -eq 0 ]
  ! has_dep cmd${C902}_ashigaru2 || false
  run gc --apply
  [ "$status" -eq 0 ]
  ! has_dep cmd${C901}_notes || false
  [ ! -e "$W/local-scan/run.a" ]
}

@test "cmd_541 blind: a task file without read permission: no run removes anything of any place" {
  [ "$(id -u)" -ne 0 ] || skip "root reads every file"
  blind_case noperm 'file を読めない'
}

@test "cmd_541 blind: a task file that does not open as YAML: no run removes anything of any place" {
  blind_case broken 'YAML として開けない'
}

@test "cmd_541 blind: an empty task file: no run removes anything of any place" {
  blind_case empty '中身が空'
}

@test "cmd_541 blind: only blank lines, or one word that is not a table, stop the removal too" {
  blind_board
  blind spaces
  run gc --apply --daily
  all_stay
  tsv_line cmd${C901}_notes | grep -qF 'queue/tasks/karo.yaml(中身が空)'
  blind scalar
  run gc --apply --daily
  all_stay
  tsv_line cmd${C901}_notes | grep -qF 'queue/tasks/karo.yaml(YAML として開けない)'
}

@test "cmd_541 blind: the task file directory cannot be listed: nothing goes" {
  [ "$(id -u)" -ne 0 ] || skip "root reads every directory"
  blind_board
  chmod 000 "$R/queue/tasks"
  run gc --apply --daily
  chmod 755 "$R/queue/tasks"
  all_stay
  tsv_line cmd${C901}_notes | grep -qF 'queue/tasks(dir を読めない)'
}

@test "cmd_541 blind: a task file caught half written is whole at the second reading: the run goes on" {
  blind_board
  blind broken
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # the writer finishes during the short wait between the two readings
  printf '#!/usr/bin/env bash\n[ "$1" = 0.3 ] && { : >"%s"; printf "task:\\n  status: done\\n" >"%s"; }\nexit 0\n' \
    "$BATS_TEST_TMPDIR/waited" "$R/queue/tasks/karo.yaml" >"$BATS_TEST_TMPDIR/bin/sleep"
  chmod +x "$BATS_TEST_TMPDIR/bin/sleep"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -e "$BATS_TEST_TMPDIR/waited" ]
  ! has_dep cmd${C901}_ashigaru1 || false
  ! has_dep cmd${C901}_notes || false
  ! grep -q 'unreadable_task' "$R"/logs/work_gc/*.tsv || false
}

@test "cmd_541 blind: a task file breaks while things are being removed: the rest stays" {
  local p=cmd${C901}_ashigaru1
  mkplace $p
  task ashigaru1 cmd_1 done
  printf 'task:\n  description: "cut off\n' >"$BATS_TEST_TMPDIR/late.$p"
  at_first_removal "cp '$BATS_TEST_TMPDIR/late.$p' '$R/queue/tasks/karo.yaml'" "$p"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --place $p
  one_left $p
  tsv_line $p | grep -qF 'queue/tasks/karo.yaml(YAML として開けない)'
}

@test "cmd_541 blind: a task file breaks during a run that packs: the place is neither packed nor removed" {
  local real arch="$BATS_TEST_TMPDIR/arch"
  real="$(command -v du)"
  mkdir -p "$W/cmd${C901}_notes" "$BATS_TEST_TMPDIR/bin" "$arch"
  echo proof >"$W/cmd${C901}_notes/result.txt"
  find "$W" -exec touch -d '10 days ago' {} +
  # the file breaks when the size of the place is taken, after the look at the start of the run
  printf '#!/usr/bin/env bash\n: >"%s"\nexec "%s" "$@"\n' "$R/queue/tasks/karo.yaml" "$real" >"$BATS_TEST_TMPDIR/bin/du"
  chmod +x "$BATS_TEST_TMPDIR/bin/du"
  WORK_GC_ARCHIVE_DIR="$arch" PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply
  [ -f "$R/queue/tasks/karo.yaml" ]
  [ -f "$W/cmd${C901}_notes/result.txt" ]
  [ -z "$(find "$arch" -type f)" ]
}

@test "cmd_541 blind: when the tool that opens YAML does not run, nothing goes" {
  local real
  real="$(command -v python3)"
  blind_board
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\ncase "$*" in *"import yaml"*) exit 3 ;; esac\nexec "%s" "$@"\n' "$real" >"$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run gc --apply --daily
  all_stay
  tsv_line cmd${C901}_notes | grep -qF 'YAML を開く道具が動かない'
}

@test "cmd_541 blind: karo is told that every place is stopped, not only those of one seat" {
  teller
  blind broken
  mkplace cmd${C901}_ashigaru1
  run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  has_dep cmd${C901}_ashigaru1
  grep -qF 'karo(queue/tasks/karo.yaml・YAML として開けない)' "$TOLD"
  grep -qF '置き場の片づけはすべて止まる' "$TOLD"
  # a status that cannot be read stops only that seat, and the words say so
  sighted
  broken ashigaru3
  run boot_on 2026-03-02
  tail -n 1 "$TOLD" | grep -qF 'その席の置き場と持ち主の分からない置き場は片づかない'
}

# ── speed: the same judgement, without one find or one full pass for every thing ──

# n files of one block each in tmp/ of a place, 10 days old
many_files() { # place count
  mkdir -p "$W/$1/tmp"
  (cd "$W/$1/tmp" && for ((i = 0; i < $2; i++)); do printf 'x' >"f$((10000 + i))"; done)
  echo proof >"$W/$1/result.txt"
  find "$W/$1" -exec touch -d '10 days ago' {} +
}
rows_of() { local t; t=$(sed -n 's/^tsv: //p' <<<"$output" | tail -n 1); grep -v '^#' "$t" | grep -- "$1" || true; }
count_finds() { # a find that counts its calls
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\necho . >>"%s"\nexec %s "$@"\n' "$BATS_TEST_TMPDIR/finds" "$(command -v find)" >"$BATS_TEST_TMPDIR/bin/find"
  chmod +x "$BATS_TEST_TMPDIR/bin/find"
}

@test "cmd_541: a look at thousands of things does not start a find for each of them" {
  many_files cmd${C901}_ashigaru1 3000
  count_finds
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run timeout 120 bash "$R/scripts/work_gc.sh" --daily
  [ "$status" -eq 0 ]
  [ "$(rows_of $'\t消す予定\t' | wc -l)" -eq 3000 ]
  [ "$(wc -l <"$BATS_TEST_TMPDIR/finds")" -lt 100 ]
}

@test "cmd_541: a young thing late in a long list is still seen, and only it keeps the place" {
  many_files cmd${C901}_ashigaru1 700
  fresh "$W/cmd${C901}_ashigaru1/tmp/f10650"
  run gc --daily
  [ "$status" -eq 0 ]
  [ "$(rows_of $'\t消す予定\t' | wc -l)" -eq 699 ]
  [ -z "$(rows_of $'f10650\t[0-9]*\t消す予定\t')" ]
}

@test "cmd_541: a thing that cannot be read through is kept, and the others of the same list still go" {
  many_files cmd${C901}_ashigaru1 3
  mkdir -p "$W/cmd${C901}_ashigaru1/tmp/locked/in"
  find "$W/cmd${C901}_ashigaru1" -exec touch -d '10 days ago' {} +
  chmod 000 "$W/cmd${C901}_ashigaru1/tmp/locked/in"
  run gc --daily
  chmod 755 "$W/cmd${C901}_ashigaru1/tmp/locked/in"
  [ "$status" -eq 0 ]
  [ "$(rows_of $'\t消す予定\t' | wc -l)" -eq 3 ]
  [ -z "$(rows_of $'tmp/locked\t[0-9]*\t消す予定\t')" ]
}

@test "cmd_541: sizes of a look: a hard link pair inside one thing counts once, across two things not at all" {
  local t="$W/cmd${C901}_ashigaru1/tmp"
  mkdir -p "$t/a" "$t/b" "$t/c d"
  echo proof >"$W/cmd${C901}_ashigaru1/result.txt"
  head -c 8192 /dev/zero >"$t/a/one"
  ln "$t/a/one" "$t/a/two"
  head -c 16384 /dev/zero >"$t/b/shared"
  ln "$t/b/shared" "$t/c d/shared"
  find "$W/cmd${C901}_ashigaru1" -exec touch -d '10 days ago' {} +
  local da db
  da=$(($(stat -c %b "$t/a") * 512 + 8192))
  db=$(($(stat -c %b "$t/b") * 512))
  run gc --daily
  [ "$status" -eq 0 ]
  [ "$(rows_of $'/tmp/a\t' | cut -f2)" -eq "$da" ]
  [ "$(rows_of $'/tmp/b\t' | cut -f2)" -eq "$db" ]
  [ "$(rows_of $'/tmp/c d\t' | cut -f2)" -eq "$db" ]
}

@test "cmd_541: a copy that is kept stays whole while everything beside it at every depth is removed, each path once" {
  local p="$W/cmd${C901}_ashigaru1"
  mkdir -p "$p/tmp/a/b/c"
  git init -q "$p/tmp/a/b/c/repo"
  git -C "$p/tmp/a/b/c/repo" commit -q --allow-empty -m one
  echo one >"$p/tmp/a/x"
  echo two >"$p/tmp/a/b/y"
  echo three >"$p/tmp/a/b/c/z"
  echo proof >"$p/result.txt"
  find "$p" -exec touch -d '10 days ago' {} +
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -d "$p/tmp/a/b/c/repo/.git" ]
  [ ! -e "$p/tmp/a/x" ]
  [ ! -e "$p/tmp/a/b/y" ]
  [ ! -e "$p/tmp/a/b/c/z" ]
  [ "$(rows_of $'\t消した\t' | wc -l)" -eq 3 ]
}

@test "cmd_541: a list whose find fails is looked at one by one, so what cannot be read is not called old" {
  eval "$(sed -n '/^young_expr()/,/^}/p;/^young_item()/,/^}/p;/^young_set()/,/^}/p;/^batch_find()/,/^}/p' "$R/scripts/work_gc.sh")"
  set -o pipefail
  declare -A YOUNG BATCH_HIT
  BATCH_SIZE=500 PLACE_QUIET=1440
  local d="$BATS_TEST_TMPDIR/b"
  mkdir -p "$d/old" "$d/locked/in"
  find "$d" -exec touch -d '10 days ago' {} +
  chmod 000 "$d/locked/in"
  young_set "$d/old" "$d/locked"
  chmod 755 "$d/locked/in"
  [ "${!YOUNG[*]}" = "$d/locked" ]
}

@test "cmd_541: a thing inside another thing of the list is listed once, with the outer one" {
  local p="$W/cmd${C901}_ashigaru1"
  mkdir -p "$p/tmp/x/node_modules/a" "$p/tmp/y"
  echo dep >"$p/tmp/x/node_modules/a/i.js"
  echo two >"$p/tmp/y/f"
  echo proof >"$p/result.txt"
  find "$p" -exec touch -d '10 days ago' {} +
  run gc --daily
  [ "$status" -eq 0 ]
  [ "$(rows_of $'\t消す予定\t' | wc -l)" -eq 2 ]
  [ -z "$(rows_of 'node_modules')" ]
}

# ── a run that is cut off: what is left is written down, told, and looked at first next time ──

gone() { ! has_dep "$1"; }
slow_find() { # a find that waits when it is asked about this place
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\ncase "$*" in *%s*) sleep 60 ;; esac\nexec %s "$@"\n' "$W/$1" "$(command -v find)" >"$BATS_TEST_TMPDIR/bin/find"
  chmod +x "$BATS_TEST_TMPDIR/bin/find"
}

@test "cmd_541: a run cut off by the time limit records what is untouched, tells karo once, and the next starts there" {
  teller
  mkplace cmd${C901}_ashigaru1
  mkplace cmd${C901}_ashigaru2
  mkplace cmd${C901}_ashigaru3
  slow_find cmd${C901}_ashigaru2
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" WORK_GC_TIMEOUT=15 run boot_on 2026-03-01
  [ "$status" -eq 0 ]
  gone cmd${C901}_ashigaru1
  has_dep cmd${C901}_ashigaru3
  [ "$(cat "$R/logs/work_gc/inflight.apply")" = "cmd${C901}_ashigaru2" ]
  grep -qP "^# unfinished\tcmd${C901}_ashigaru2\t済み 1\$" "$R"/logs/work_gc/*.tsv
  grep -qP "^# untouched\t1\tcmd${C901}_ashigaru3 \$" "$R"/logs/work_gc/*.tsv
  [ "$(told)" -eq 1 ]
  grep -qF "切れた置き場 cmd${C901}_ashigaru2・手つかず 1 件(cmd${C901}_ashigaru3 )" "$TOLD"
  # the place that is slow every time no longer keeps the ones after it from being looked at
  sleep 1   # the name of a record is the time to the second
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" WORK_GC_TIMEOUT=15 run boot_on 2026-03-02
  [ "$status" -eq 0 ]
  gone cmd${C901}_ashigaru3
  has_dep cmd${C901}_ashigaru2
  # a run with enough time does the last one and forgets the cut
  run boot_on 2026-03-03
  [ "$status" -eq 0 ]
  gone cmd${C901}_ashigaru2
  [ ! -s "$R/logs/work_gc/inflight.apply" ]
}

@test "cmd_541: a cmd close cut off by the time limit records what is untouched and tells karo who picks it up" {
  teller
  close_cmd ${C901} '1 hour ago'
  mkplace cmd${C901}_ashigaru1
  mkplace cmd${C901}_ashigaru2
  mkplace cmd${C901}_ashigaru3
  slow_find cmd${C901}_ashigaru2
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" WORK_GC_TIMEOUT=15 run bash "$R/scripts/work_gc_boot.sh" --cmd "${C901}"
  [ "$status" -eq 0 ]
  gone cmd${C901}_ashigaru1
  has_dep cmd${C901}_ashigaru3
  grep -qP "^# untouched\t1\tcmd${C901}_ashigaru3 \$" "$R"/logs/work_gc/*.tsv
  [ "$(told)" -eq 1 ]
  grep -qF '残りは日の片づけが拾う' "$TOLD"
}

# ── cmd_541: tmp/ deeper in a place (<place>/<name>/tmp) ──

deep_place() { # place: tmp dirs at depth 2, 3, 4 and 5, and files that are not in a tmp
  local p="$W/$1" d
  for d in f9/tmp bm/x/tmp a/b/c/tmp a/b/c/e/tmp; do mkdir -p "$p/$d/sub"; echo junk >"$p/$d/sub/f"; done
  echo note >"$p/f9/note.txt"
  echo proof >"$p/result.txt"
  find "$p" -exec touch -d '10 days ago' {} +
}
deep_report() { # seat cmd-number line...
  local seat="$1" num="$2"
  shift 2
  { printf 'worker_id: %s\nparent_cmd: cmd_%s\nstatus: done\nresult:\n  notes: |\n' "$seat" "$num"; printf '    %s\n' "$@"; } >"$R/queue/reports/${seat}_report_x.yaml"
}

@test "cmd_541: what is in a tmp deeper in a place goes like the tmp at its top, down to four levels" {
  local p="$W/cmd${C901}_ashigaru1"
  deep_place cmd${C901}_ashigaru1
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ ! -e "$p/f9/tmp/sub" ]
  [ ! -e "$p/bm/x/tmp/sub" ]
  [ ! -e "$p/a/b/c/tmp/sub" ]
  [ -f "$p/a/b/c/e/tmp/sub/f" ]
  [ -d "$p/f9/tmp" ]
  [ -f "$p/f9/note.txt" ]
  [ -f "$p/result.txt" ]
}

@test "cmd_541: a young thing and a _keep mark keep what is in a deeper tmp" {
  local p="$W/cmd${C901}_ashigaru1"
  deep_place cmd${C901}_ashigaru1
  mkdir -p "$p/f9/tmp/new" "$p/f9/tmp/held"
  : >"$p/f9/tmp/held/_keep"
  find "$p/f9/tmp/held" -exec touch -d '10 days ago' {} +
  fresh "$p/f9/tmp/new"
  : >"$p/bm/x/_keep"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ ! -e "$p/f9/tmp/sub" ]
  [ -d "$p/f9/tmp/new" ]
  [ -d "$p/f9/tmp/held" ]
  [ -f "$p/bm/x/tmp/sub/f" ]
}

@test "cmd_541: a symlink named tmp is not followed, and a tmp inside a copy or a part is not looked at" {
  local p="$W/cmd${C901}_ashigaru1"
  mkdir -p "$p/f9" "$p/repo/tmp" "$p/_evidence/f9/tmp" "$BATS_TEST_TMPDIR/outside"
  echo moved >"$p/_evidence/f9/tmp/log.txt"
  echo out >"$BATS_TEST_TMPDIR/outside/f"
  ln -s "$BATS_TEST_TMPDIR/outside" "$p/f9/tmp"
  git init -q "$p/repo"
  echo mine >"$p/repo/tmp/f"
  echo proof >"$p/result.txt"
  find "$p" -exec touch -h -d '10 days ago' {} +
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -f "$BATS_TEST_TMPDIR/outside/f" ]
  [ -L "$p/f9/tmp" ]
  [ -f "$p/repo/tmp/f" ]
  [ -z "$(rows_of 'repo/tmp/f')" ]
  [ -f "$p/_evidence/f9/tmp/log.txt" ]
}

@test "cmd_541: what a report names in a deeper tmp stays, and the rest beside it goes" {
  local p="$W/cmd${C901}_ashigaru1" d
  for d in ev rel junk; do mkdir -p "$p/f9/tmp/$d"; echo x >"$p/f9/tmp/$d/log.txt"; done
  echo x >"$p/f9/tmp/other"
  echo x >"$W/cmd${C901}_ashigaru1/result.txt"
  find "$p" -exec touch -d '10 days ago' {} +
  deep_report ashigaru1 "$C901" "証拠= .work/cmd${C901}_ashigaru1/f9/tmp/ev/log.txt:12 を見よ" "f9/tmp/rel/log.txt。" "残した= .work/cmd${C901}_ashigaru1/f9/tmp"
  find "$R/queue/reports" -exec touch -d '10 days ago' {} +
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -f "$p/f9/tmp/ev/log.txt" ]
  [ -f "$p/f9/tmp/rel/log.txt" ]
  [ ! -e "$p/f9/tmp/junk" ]
  [ ! -e "$p/f9/tmp/other" ]
  [ -n "$(rows_of '報告が名指す物が中に在る')" ]
}

@test "cmd_541: when the reports cannot be read, nothing in a deeper tmp goes" {
  local p="$W/cmd${C901}_ashigaru1"
  deep_place cmd${C901}_ashigaru1
  mkdir -p "$p/tmp"
  echo junk >"$p/tmp/f"
  find "$p" -exec touch -d '10 days ago' {} +
  printf 'parent_cmd: cmd_1\n' >"$R/queue/reports/ashigaru1_report_x.yaml"
  chmod 000 "$R/queue/reports/ashigaru1_report_x.yaml"
  run gc --apply --daily
  chmod 644 "$R/queue/reports/ashigaru1_report_x.yaml"
  [ "$status" -eq 0 ]
  [ -f "$p/f9/tmp/sub/f" ]
  [ -f "$p/a/b/c/tmp/sub/f" ]
  [ ! -e "$p/tmp/f" ]
}

@test "cmd_541: when a record folder cannot be listed, nothing in a deeper tmp goes" {
  local p="$W/cmd${C901}_ashigaru1" mode
  deep_place cmd${C901}_ashigaru1
  mkdir -p "$p/tmp" "$R/queue/reports/sub"
  printf 'see .work/cmd%s_ashigaru1/f9/tmp/sub/f\n' "$C901" >"$R/queue/reports/sub/a.md"
  for mode in --daily "--place cmd${C901}_ashigaru1"; do
    echo junk >"$p/tmp/f"
    find "$p" -exec touch -d '10 days ago' {} +
    chmod 000 "$R/queue/reports/sub"
    run gc --apply $mode
    chmod 755 "$R/queue/reports/sub"
    [ "$status" -eq 0 ]
    [ -f "$p/f9/tmp/sub/f" ]
    [ -f "$p/a/b/c/tmp/sub/f" ]
    [ ! -e "$p/tmp/f" ]
  done
}

@test "cmd_541: closing a cmd and finishing a task also clean a deeper tmp" {
  local p="$W/cmd${C901}_ashigaru1" q="$W/cmd${C901}_ashigaru2"
  deep_place cmd${C901}_ashigaru1
  deep_place cmd${C901}_ashigaru2
  run gc --apply --place cmd${C901}_ashigaru1
  [ "$status" -eq 0 ]
  [ ! -e "$p/f9/tmp/sub" ]
  [ -f "$q/f9/tmp/sub/f" ]
  close_cmd ${C901} '1 hour ago'
  run gc --apply --cmd "${C901}"
  [ "$status" -eq 0 ]
  [ ! -e "$q/f9/tmp/sub" ]
  [ -f "$q/result.txt" ]
}

@test "cmd_541: a thing that two rules both name is listed once" {
  local p="$W/cmd${C901}_ashigaru1"
  mkdir -p "$p/tmp/node_modules/a" "$p/tmp/y"
  echo dep >"$p/tmp/node_modules/a/i.js"
  echo two >"$p/tmp/y/f"
  echo proof >"$p/result.txt"
  find "$p" -exec touch -d '10 days ago' {} +
  run gc --daily
  [ "$status" -eq 0 ]
  [ "$(rows_of $'/tmp/node_modules\t' | wc -l)" -eq 1 ]
  [ "$(rows_of $'\t消す予定\t' | wc -l)" -eq 2 ]
}

# $1 = the dirs of f9/tmp to make; every one holds old files and nothing marks them
named_place() { # place dir...
  local p="$W/$1" d
  shift
  for d in "$@"; do mkdir -p "$p/f9/tmp/$d/.work"; echo x >"$p/f9/tmp/$d/log.txt"; echo x >"$p/f9/tmp/$d/.work/res.txt"; done
  echo proof >"$p/result.txt"
  find "$p" -exec touch -d '10 days ago' {} +
}

@test "cmd_541: a named path that has .work/ twice keeps what it names" {
  local place="cmd${C901}_ashigaru1"
  local p="$W/$place"
  named_place "$place" full rel junk
  deep_report ashigaru1 "$C901" "証拠= .work/$place/f9/tmp/full/.work/res.txt" "f9/tmp/rel/.work/res.txt も見よ"
  # written by another seat, from the name of the copy: every place that has such a path keeps it
  named_place "cmd${C901}_ashigaru2" wt
  mkdir -p "$W/cmd${C901}_ashigaru2/wt/tmp/.work"
  echo x >"$W/cmd${C901}_ashigaru2/wt/tmp/.work/res.txt"
  find "$W/cmd${C901}_ashigaru2" -exec touch -d '10 days ago' {} +
  printf 'parent_cmd: cmd_1\nnotes: 控えは wt/tmp/.work/res.txt\n' >"$R/queue/reports/gunshi_report_y.yaml"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -f "$p/f9/tmp/full/.work/res.txt" ]
  [ -f "$p/f9/tmp/rel/.work/res.txt" ]
  [ -f "$W/cmd${C901}_ashigaru2/wt/tmp/.work/res.txt" ]
  [ ! -e "$p/f9/tmp/junk" ]
}

@test "cmd_541: what the dashboard archive, mandate, docs, karo state, inbox and tasks name stays" {
  local place="cmd${C901}_ashigaru1"
  local p="$W/$place" d f
  local -a dirs=(dash mandate docs karo inbox task sub diff)
  local -a files=(queue/archive/dashboard_2026-01-01.md mandate/notes.md docs/factory/notes.md queue/karo_state.yaml
    queue/inbox/karo.yaml queue/tasks/gunshi.yaml queue/reports/cmd900_logs/list.txt queue/reports/gunshi_fix.diff)
  named_place "$place" "${dirs[@]}" junk
  for d in "${!dirs[@]}"; do
    f="$R/${files[$d]}"
    mkdir -p "${f%/*}"
    printf 'status: done\nnote: ".work/%s/f9/tmp/%s/log.txt"\n' "$place" "${dirs[$d]}" >"$f"
  done
  run gc --apply --daily
  [ "$status" -eq 0 ]
  for d in "${dirs[@]}"; do [ -f "$p/f9/tmp/$d/log.txt" ] || { echo "gone: $d"; return 1; }; done
  [ ! -e "$p/f9/tmp/junk" ]
}

@test "cmd_541: names that have Japanese after them, or start at cmd<N> without .work/, keep what they name" {
  local place="cmd${C901}_ashigaru1"
  local p="$W/$place"
  named_place "$place" tail head junk
  deep_report gunshi 1 "控えは.work/$place/f9/tmp/tail/log.txtを見よ" "$place/f9/tmp/head/log.txt"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -f "$p/f9/tmp/tail/log.txt" ]
  [ -f "$p/f9/tmp/head/log.txt" ]
  [ ! -e "$p/f9/tmp/junk" ]
}

@test "cmd_541: a star keeps everything it matches, however many, and hidden files too" {
  local place="cmd${C901}_ashigaru1"
  local p="$W/$place" i
  named_place "$place" junk
  mkdir -p "$p/f9/tmp/many"
  for i in $(seq 1001 1620); do : >"$p/f9/tmp/st$i"; done
  : >"$p/f9/tmp/.st-hidden"
  find "$p" -exec touch -d '10 days ago' {} +
  deep_report ashigaru1 "$C901" "控え= .work/$place/f9/tmp/st* と .work/$place/f9/tmp/*-hidden の全部"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ "$(find "$p/f9/tmp" -mindepth 1 -maxdepth 1 -name 'st*' | wc -l)" -eq 620 ]
  [ -f "$p/f9/tmp/.st-hidden" ]
  [ ! -e "$p/f9/tmp/junk" ]
}

@test "cmd_541: names listed in braces are each kept, in full and relative paths" {
  local place="cmd${C901}_ashigaru1"
  local p="$W/$place" d
  named_place "$place" b c r1 r2 n1 n2 junk
  deep_report ashigaru1 "$C901" "控え= .work/$place/f9/tmp/{b,c}/log.txt" "f9/tmp/{r1・r2}/log.txt も" \
    ".work/$place/f9/tmp/n{1..2}/log.txt"
  run gc --apply --daily
  [ "$status" -eq 0 ]
  for d in b c r1 r2 n1 n2; do [ -f "$p/f9/tmp/$d/log.txt" ] || { echo "gone: $d"; return 1; }; done
  [ ! -e "$p/f9/tmp/junk" ]
}

@test "cmd_541: braces that cannot be opened keep everything under the dir where the name is cut" {
  local place="cmd${C901}_ashigaru1"
  local p="$W/$place" q="$W/cmd${C901}_ashigaru2" r="$W/cmd${C901}_ashigaru3"
  named_place "$place" x y
  named_place "cmd${C901}_ashigaru2" x y
  named_place "cmd${C901}_ashigaru3" x y
  # (1) a list that is not closed, cut inside a tmp  (2) words in the braces, cut above the tmp  (3) cut at .work itself
  deep_report gunshi 1 "控え= .work/$place/f9/tmp/{x," "と .work/cmd${C901}_ashigaru2/f9/{大きい 2 つ}/log.txt" \
    'shell の字 ".work/${name}" は置き場を指さない'
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -f "$p/f9/tmp/x/log.txt" ]
  [ -f "$p/f9/tmp/y/log.txt" ]
  [ -f "$q/f9/tmp/x/log.txt" ]
  [ -f "$q/f9/tmp/y/log.txt" ]
  [ ! -e "$r/f9/tmp/x" ]
}

@test "cmd_541: a very long run of text in a report does not stall the reading of names" {
  local place="cmd${C901}_ashigaru1"
  local p="$W/$place" blob
  named_place "$place" kept junk
  blob=$(head -c 120000 /dev/zero | tr '\0' a)
  deep_report ashigaru1 "$C901" "$blob" "$blob{x" "控え= .work/$place/f9/tmp/kept/log.txt"
  TASK_GC_ROOT="$R" run timeout 20 python3 -I -B "$R/scripts/task_gc.py" refs
  [ "$status" -eq 0 ]
  run gc --apply --daily
  [ "$status" -eq 0 ]
  [ -f "$p/f9/tmp/kept/log.txt" ]
  [ ! -e "$p/f9/tmp/junk" ]
}
