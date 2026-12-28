#!/usr/bin/env bats
# 成果の行き先の行の書き忘れの止め (cmd_541): done.sh の止め・outcomes.py の has と settle・日の走りからの呼び。
# 本番の台帳と queue は触らない (全部 BATS_TEST_TMPDIR の下の root)。

setup() {
  export REPO="$BATS_TEST_DIRNAME/../.."
  export R="$BATS_TEST_TMPDIR/root"
  export DONE_ROOT="$R" OUTCOMES_ROOT="$R"
  mkdir -p "$R/scripts" "$R/config" "$R/queue/tasks" "$R/queue/reports"
  cp "$REPO/scripts/done.sh" "$REPO/scripts/outcomes.py" "$REPO/scripts/work_gc_boot.sh" "$R/scripts/"
  export TASK="$R/queue/tasks/ashigaru1.yaml" LEDGER="$R/queue/outcomes.tsv"
  cat >"$TASK" <<'YAML'
task:
  task_id: subtask_900a
  parent_cmd: cmd_900
  status: assigned
YAML
  cp "$TASK" "$BATS_TEST_TMPDIR/task.before"
}

flags() {   # features の下に並べる行
  { echo "features:"; printf '  %s\n' "$@"; } >"$R/config/settings.yaml"
}
close() { run bash "$R/scripts/done.sh" task ashigaru1 subtask_900a; }
untouched() { cmp "$TASK" "$BATS_TEST_TMPDIR/task.before"; }
closed() { grep -qx '  status: done' "$TASK"; }
add() {   # task seat outcome evidence
  printf '2026-12-28T00:00:00+09:00\tcmd_900\t%s\t%s\t%s\t%s\tkaro\n' "$1" "$2" "$3" "$4" >>"$LEDGER"
}

# ---- done.sh ----

@test "gate off: a missing row does not stop the close" {
  flags 'outcome_gate: off'
  close
  [ "$status" -eq 0 ]
  closed
  [ "$output" = "done: $TASK (task_id: subtask_900a, status: assigned → done)" ]
}

@test "gate without a key is off" {
  flags 'other: on'
  close
  [ "$status" -eq 0 ]
  closed
}

@test "gate off: the old note is the same as before" {
  flags 'outcome_gate: off' 'finished_copies: list'
  close
  [ "$status" -eq 0 ]
  [[ "$output" == *"done.sh: 注意: subtask_900a の成果の行き先が台帳に無い (写しは残る)"* ]]
}

@test "gate on: a missing row stops the close and nothing is written" {
  flags 'outcome_gate: on'
  close
  [ "$status" -eq 1 ]
  untouched
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == *"--cmd cmd_900 --task subtask_900a --seat ashigaru1 --outcome pending"* ]]
}

@test "gate on: the printed command works as typed, then the task closes" {
  flags 'outcome_gate: on'
  close
  cmd="python3 scripts/outcomes.py add ${output#*python3 scripts/outcomes.py add }"
  (cd "$R" && eval "$cmd")
  close
  [ "$status" -eq 0 ]
  closed
  [[ "$output" != *"注意"* ]]
}

@test "gate on: rows of another seat, task or cmd do not count" {
  flags 'outcome_gate: on'
  add subtask_900a ashigaru2 none x
  add subtask_900b ashigaru1 none x
  add '*' - none x
  close
  [ "$status" -eq 1 ]
  untouched
}

@test "gate on: any outcome of the own row lets the task close" {
  flags 'outcome_gate: on'
  add subtask_900a ashigaru1 pending x
  close
  [ "$status" -eq 0 ]
  closed
}

@test "gate on: the auto close after a report is stopped too" {
  flags 'outcome_gate: on'
  printf 'task_id: subtask_900a\nstatus: done\n' >"$R/queue/reports/ashigaru1_report.yaml"
  run bash "$R/scripts/done.sh" task ashigaru1 --if-reported
  [ "$status" -eq 1 ]
  untouched
}

@test "gate on: a finished task is left alone as before" {
  flags 'outcome_gate: on'
  sed -i 's/status: assigned/status: done/' "$TASK"
  close
  [ "$status" -eq 0 ]
  [[ "$output" == *"終端につき無変更"* ]]
}

@test "gate on: a task without a cmd number is not stopped" {
  flags 'outcome_gate: on'
  sed -i '/parent_cmd/d' "$TASK"
  close
  [ "$status" -eq 0 ]
  closed
}

@test "gate on: a ledger with no readable row does not stop the fleet" {
  flags 'outcome_gate: on' 'finished_copies: on'
  printf 'garbage without tabs\n' >"$LEDGER"
  close
  [ "$status" -eq 0 ]
  closed
  [[ "$output" == *"注意"* ]]
}

@test "gate on: an empty ledger is not broken" {
  flags 'outcome_gate: on'
  : >"$LEDGER"
  close
  [ "$status" -eq 1 ]
  untouched
}

@test "gate on: an unreadable ledger does not stop the fleet" {
  flags 'outcome_gate: on'
  mkdir "$LEDGER"
  close
  [ "$status" -eq 0 ]
  closed
}

@test "gate on: a ledger that cannot take a row does not stop the fleet" {
  flags 'outcome_gate: on'
  add subtask_900b ashigaru1 none x
  chmod 400 "$LEDGER"
  [ ! -w "$LEDGER" ]
  close
  [ "$status" -eq 0 ]
  closed
}

@test "gate on: a broken tool does not stop the fleet" {
  flags 'outcome_gate: on'
  printf 'def (:\n' >"$R/scripts/outcomes.py"
  close
  [ "$status" -eq 0 ]
  closed
}

@test "gate on: a tool without the has verb does not stop the fleet" {
  flags 'outcome_gate: on'
  printf 'import sys\nsys.exit(2)\n' >"$R/scripts/outcomes.py"
  close
  [ "$status" -eq 0 ]
  closed
}

@test "gate on: a missing tool does not stop the fleet" {
  flags 'outcome_gate: on'
  mv "$R/scripts/outcomes.py" "$R/scripts/outcomes.py.away"
  close
  [ "$status" -eq 0 ]
  closed
}

# ---- settle ----

mkrepo() {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  git -C "$R" init -q -b main
  git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m a
  A=$(git -C "$R" rev-parse HEAD)
  git -C "$R" update-ref refs/remotes/origin/main "$A"
  git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m b
  B=$(git -C "$R" rev-parse HEAD)
}
settle() { run python3 -I -B "$R/scripts/outcomes.py" settle; }
mains() { awk -F'\t' '$5 == "main"' "$LEDGER" | wc -l; }
main_of() { awk -F'\t' -v t="$1" '$3 == t && $5 == "main" { print $6 }' "$LEDGER"; }

@test "settle: a reachable commit turns pending into main, short or full" {
  mkrepo
  add subtask_900a ashigaru1 pending "shogun@$A"
  add subtask_900b ashigaru1 pending "${A:0:7}"
  add subtask_900c ashigaru1 pending "multi-agent-shogun@${A:0:12}"
  settle
  [ "$status" -eq 0 ]
  [ "$output" = "settle: main の行を足した 3・触らぬ pending 0" ]
  [ "$(main_of subtask_900a)" = "shogun@$A" ]
  [ "$(main_of subtask_900b)" = "shogun@$A" ]
  [ "$(main_of subtask_900c)" = "multi-agent-shogun@$A" ]
  run python3 -I -B "$R/scripts/outcomes.py" check
  [ "$status" -eq 0 ]
  settle
  [ "$(mains)" -eq 3 ]
}

@test "settle: an unreachable commit is left, also next to a reachable one" {
  mkrepo
  add subtask_900a ashigaru1 pending "shogun@$B"
  add subtask_900b ashigaru1 pending "shogun@$A shogun@$B"
  add subtask_900c ashigaru1 pending 1234567
  add subtask_900d ashigaru1 pending "nosuchrepo@$A"
  settle
  [ "$status" -eq 0 ]
  [ "$(mains)" -eq 0 ]
  [[ "$output" == *"origin/main に届くと確かめられない 4"* ]]
}

@test "settle: no commit, or words around a commit, are left" {
  mkrepo
  add subtask_900a ashigaru1 pending 'これから入れる'
  add subtask_900b ashigaru1 pending "差はまだ main に無い (下地 $A)"
  add subtask_900c ashigaru1 pending "commit ${A:0:7} は手元の main に在り"
  add subtask_900d ashigaru1 pending queue/reports/ashigaru1_report.yaml
  settle
  [ "$(mains)" -eq 0 ]
  [[ "$output" == *"証しが commit の字だけでない 4"* ]]
}

@test "settle: a branch named like the evidence is not read as a commit" {
  mkrepo
  git -C "$R" branch deadbee "$A"
  add subtask_900a ashigaru1 pending deadbee
  settle
  [ "$(mains)" -eq 0 ]
}

@test "settle: a key that disagrees with rejected is left" {
  mkrepo
  add subtask_900a ashigaru1 rejected docs/x.md
  add subtask_900a ashigaru1 pending "shogun@$A"
  add subtask_900b ashigaru1 pending "shogun@$A"
  add subtask_900b ashigaru1 rejected docs/x.md
  settle
  [ "$(mains)" -eq 0 ]
  [[ "$output" == *"行き先が食い違う 1"* ]]
}

@test "settle: cmd-wide rows and rows without a seat are left" {
  mkrepo
  add '*' - pending "shogun@$A"
  add '*' karo pending "shogun@$A"
  add subtask_900a - pending "shogun@$A"
  settle
  [ "$(mains)" -eq 0 ]
  [[ "$output" == *"まとめの行 3"* ]]
}

@test "settle: a row added while git is read wins" {
  mkrepo
  add subtask_900a ashigaru1 pending "shogun@$A"
  run python3 -I -B - "$R" <<'PY'
import sys
sys.path.insert(0, sys.argv[1] + '/scripts')
import outcomes
real = outcomes.full_commit
def late(repo, sha):
    outcomes.append(['2026-12-28T00:00:01+09:00\tcmd_900\tsubtask_900a\tashigaru1\trejected\tdocs/x.md\tkaro'])
    return real(repo, sha)
outcomes.full_commit = late
outcomes.settle('2026-12-28T00:00:02+09:00')
PY
  [ "$status" -eq 0 ]
  [[ "$output" == *"足した 0"* ]]
  [ "$(mains)" -eq 0 ]
}

# ---- 日の走り ----

daily() {
  printf '#!/bin/bash\nexit 0\n' >"$BATS_TEST_TMPDIR/gc.sh"
  WORK_GC_ROOT="$R" WORK_GC_SCRIPT="$BATS_TEST_TMPDIR/gc.sh" run bash "$R/scripts/work_gc_boot.sh" --daily
}

@test "daily run: settle runs under the finished copies flag and leaves a count" {
  mkrepo
  add subtask_900a ashigaru1 pending "shogun@$A"
  flags 'finished_copies: list' 'outcome_gate: on'
  daily
  [ "$status" -eq 0 ]
  [ "$(mains)" -eq 1 ]
  grep -q 'settle: main の行を足した 1' "$R/logs/work_gc/settle.log"
}

@test "daily run: settle does not run with the gate off" {
  mkrepo
  add subtask_900a ashigaru1 pending "shogun@$A"
  flags 'finished_copies: list'
  daily
  [ "$status" -eq 0 ]
  [ "$(mains)" -eq 0 ]
  [ ! -e "$R/logs/work_gc/settle.log" ]
}

@test "daily run: settle does not run without finished copies" {
  mkrepo
  add subtask_900a ashigaru1 pending "shogun@$A"
  flags 'outcome_gate: on' 'kept_copies: off'
  daily
  [ "$(mains)" -eq 0 ]
}
