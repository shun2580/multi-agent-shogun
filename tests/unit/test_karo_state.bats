#!/usr/bin/env bats

# Tests for scripts/karo_state.sh (the coordinator's state file: write / check).
# Every case runs in a throw-away git root; the real queue/ is never touched.
# The throw-away root goes under $KARO_STATE_TEST_BASE (default: .work/ of the repo, which git ignores).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="$REPO_ROOT/scripts/karo_state.sh"
  BASE="${KARO_STATE_TEST_BASE:-$REPO_ROOT/.work}"
  mkdir -p "$BASE"
  D="$(mktemp -d "$BASE/karo_state_test.XXXXXX")"
  export KARO_STATE_ROOT="$D"
  STATE="$D/queue/karo_state.yaml"

  git -C "$D" init -q -b main
  git -C "$D" config user.name tester
  git -C "$D" config user.email tester@example.invalid
  git -C "$D" config commit.gpgsign false
  mkdir -p "$D/queue/tasks" "$D/queue/reports"
  cat > "$D/queue/shogun_to_karo.yaml" <<'EOF'
commands:
- id: cmd_x1
  status: in_progress
  close_when: "the change is in and reviewed"
- id: cmd_x2
  status: done
  close_when: "closed already"
EOF
  cat > "$D/queue/tasks/ashigaru1.yaml" <<'EOF'
task:
  task_id: subtask_x1a
  parent_cmd: cmd_x1
  status: assigned
EOF
  echo base > "$D/file.txt"
  git -C "$D" add file.txt
  git -C "$D" commit -q -m "chore: base"
  git -C "$D" update-ref refs/remotes/origin/main HEAD
}

teardown() {
  rm -rf "${D:?}"
}

# One more commit on main (it is not on origin/main).
more_commit() {
  echo "$1" >> "$D/file.txt"
  git -C "$D" commit -q -am "$1"
}

# A review report of the given verdict for a task.
qc_report() {
  local task="$1" verdict="$2" ts="${3:-2026-01-01T00:00:00}"
  cat > "$D/queue/reports/gunshi_report_$task.yaml" <<EOF
worker_id: gunshi
task_id: qc_$task
timestamp: "$ts"
result:
  type: quality_check
  ashigaru_task_id: $task
  qa_decision: $verdict
EOF
}

@test "write then check exits 0 and prints the promise line" {
  run bash "$SCRIPT" write
  [ "$status" -eq 0 ]
  [ -f "$STATE" ]
  run bash "$SCRIPT" check
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK:"* ]]
  [[ "$output" == *"PROMISE none written"* ]]
}

@test "write records only the running order and a task without a review as unreviewed" {
  run bash "$SCRIPT" write
  [ "$status" -eq 0 ]
  grep -q '^- id: cmd_x1$' "$STATE"
  ! grep -q 'cmd_x2' "$STATE" || false
  grep -q 'task: subtask_x1a' "$STATE"
  grep -q 'result: 未' "$STATE"
}

@test "the file is written with the head of main and the unpushed commits" {
  more_commit "second change"
  run bash "$SCRIPT" write
  [ "$status" -eq 0 ]
  head7="$(git -C "$D" rev-parse --short=7 HEAD)"
  grep -q "^head: $(git -C "$D" rev-parse HEAD)$" "$STATE"
  grep -q "hash: $head7" "$STATE"
  grep -q "subject: second change" "$STATE"
}

@test "check fails when a field of the file is shifted by one" {
  bash "$SCRIPT" write
  sed -i 's/status: in_progress/status: done/' "$STATE"
  run bash "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"DIFF (a) running_cmds: cmd_x1 status"* ]]
  [[ "$output" == *"MISMATCH"* ]]
}

@test "check fails when the head recorded in the file is not the head now" {
  bash "$SCRIPT" write
  sed -i "s/^head: .*/head: deadbeefdeadbeefdeadbeefdeadbeefdeadbeef/" "$STATE"
  run bash "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"DIFF (e) head: file=deadbee"* ]]
}

@test "check fails when an unpushed commit is added after the file was written" {
  bash "$SCRIPT" write
  more_commit "added later"
  run bash "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"DIFF (b) unpushed:"* ]]
  [[ "$output" == *"added later"* ]]
  [[ "$output" == *"DIFF (e) head:"* ]]
}

@test "check fails when an unpushed commit in the file has been pushed since" {
  more_commit "to be pushed"
  bash "$SCRIPT" write
  git -C "$D" update-ref refs/remotes/origin/main HEAD
  run bash "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"is in the file but is not unpushed now"* ]]
}

@test "check fails when a review verdict changes after the file was written" {
  bash "$SCRIPT" write
  qc_report subtask_x1a pass
  run bash "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"DIFF (c) qc: subtask_x1a verdict file='未' now='PASS'"* ]]
}

@test "the newest review of a task wins" {
  qc_report subtask_x1a fail 2026-01-01T00:00:00
  cat > "$D/queue/reports/gunshi_report_x1a2.yaml" <<'EOF'
worker_id: gunshi
task_id: qc_x1a2
timestamp: "2026-01-02T00:00:00"
result:
  ashigaru_task_id: subtask_x1a
  qa_decision: pass
EOF
  bash "$SCRIPT" write
  grep -q 'result: PASS' "$STATE"
}

@test "check fails when a running order was closed after the file was written" {
  bash "$SCRIPT" write
  sed -i 's/^  status: in_progress/  status: done/' "$D/queue/shogun_to_karo.yaml"
  run bash "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"cmd_x1 is in the file but is not running now"* ]]
}

@test "write keeps the hand-written cmd of a still-unpushed commit and the promises" {
  more_commit "keep me"
  bash "$SCRIPT" write
  h7="$(git -C "$D" rev-parse --short=7 HEAD)"
  python3 - "$STATE" "$h7" <<'PY'
import sys, yaml
path, h7 = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fh:
    data = yaml.safe_load(fh)
data["unpushed"][0]["cmd"] = "cmd_x1"
data["promises"] = [{"to": "reviewer", "what": "recheck the log", "by": "tomorrow"}]
with open(path, "w", encoding="utf-8") as fh:
    yaml.safe_dump(data, fh, allow_unicode=True, sort_keys=False)
PY
  run bash "$SCRIPT" write
  [ "$status" -eq 0 ]
  grep -q 'cmd: cmd_x1' "$STATE"
  grep -q 'what: recheck the log' "$STATE"
  [ -f "$STATE.prev" ]
  grep -q 'what: recheck the log' "$STATE.prev"
  run bash "$SCRIPT" check
  [ "$status" -eq 0 ]
  [[ "$output" == *"PROMISE to=reviewer what=recheck the log by=tomorrow"* ]]
}

@test "check notes an unpushed commit that has no cmd written" {
  more_commit "no mapping"
  bash "$SCRIPT" write
  run bash "$SCRIPT" check
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOTE unpushed"* ]]
}

@test "check without a state file exits 2" {
  run bash "$SCRIPT" check
  [ "$status" -eq 2 ]
  [[ "$output" == *"not found"* ]]
}

@test "an unknown mode exits 2" {
  run bash "$SCRIPT" bogus
  [ "$status" -eq 2 ]
}

@test "write refuses to run when the origin/main tracking branch is missing" {
  git -C "$D" update-ref -d refs/remotes/origin/main
  run bash "$SCRIPT" write
  [ "$status" -eq 2 ]
  [ ! -f "$STATE" ]
}

@test "write and check use no network command of git" {
  mkdir -p "$D/bin"
  real_git="$(command -v git)"
  cat > "$D/bin/git" <<EOF
#!/bin/sh
echo "\$*" >> "$D/git_calls.log"
exec "$real_git" "\$@"
EOF
  chmod +x "$D/bin/git"
  PATH="$D/bin:$PATH" bash "$SCRIPT" write
  PATH="$D/bin:$PATH" bash "$SCRIPT" check
  [ -s "$D/git_calls.log" ]
  ! grep -qE '(^| )(fetch|push|pull|ls-remote|remote|clone)( |$)' "$D/git_calls.log" || false
}

@test "the real queue state file is not touched by the tests" {
  real="$REPO_ROOT/queue/karo_state.yaml"
  before="absent"
  [ -f "$real" ] && before="$(stat -c %Y "$real")"
  bash "$SCRIPT" write
  after="absent"
  [ -f "$real" ] && after="$(stat -c %Y "$real")"
  [ "$before" = "$after" ]
}

# The session start hook adds the recovery line for the coordinator only (the log goes to the throw-away root).
@test "the session start hook points the coordinator, and only the coordinator, at the state check" {
  mkdir -p "$D/scripts" "$D/bin"
  cp "$REPO_ROOT/scripts/session_start_hook.sh" "$D/scripts/"
  for agent in karo gunshi shogun ashigaru1; do
    printf '#!/bin/sh\necho %s\n' "$agent" > "$D/bin/tmux"
    chmod +x "$D/bin/tmux"
    out="$(PATH="$D/bin:$PATH" TMUX_PANE=%1 bash "$D/scripts/session_start_hook.sh" < /dev/null)"
    if [ "$agent" = "karo" ]; then
      [[ "$out" == *"scripts/karo_state.sh check"* ]]
    else
      [[ "$out" != *"karo_state.sh"* ]]
    fi
  done
}
