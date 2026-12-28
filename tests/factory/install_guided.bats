#!/usr/bin/env bats
# Tests for scripts/factory/install-guided, run as an ordinary user.
#
# Nothing here types a real sudo. Each test builds a throwaway repository, copies the
# tool into it (the tool finds its repository from its own place) and puts a fake
# sudo at the head of PATH. The fake sudo only logs what it was asked and runs the
# rest without privileges. The preview tool and the two setup scripts in the
# throwaway repository are fakes too: the preview prints what a file tells it to,
# the setup scripts log, ask `y` on stdin like the real ones and print RESULT lines.
#
# What this shows: when everything agrees the one sudo line is typed, then the two
# --check lines and sudo -k; when anything differs it stops and no sudo line is
# typed. What it cannot show: the real install scripts and the real sudoers.
#
# Run: bats tests/factory/install_guided.bats

bats_require_minimum_version 1.5.0

setup() {
  REPO_SRC="$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)"
  TOOL_SRC="${IG_UNDER_TEST:-$REPO_SRC/scripts/factory/install-guided}"
  R="$BATS_TEST_TMPDIR/repo"
  BIN="$BATS_TEST_TMPDIR/bin"
  LOG="$BATS_TEST_TMPDIR/calls.log"
  PV="$BATS_TEST_TMPDIR/preview.out"
  EXP="$BATS_TEST_TMPDIR/expect.txt"
  RES="$BATS_TEST_TMPDIR/result.txt"
  mkdir -p "$R/scripts/factory" "$R/config" "$BIN"
  : >"$LOG"
  cp "$TOOL_SRC" "$R/scripts/factory/install-guided"
  chmod +x "$R/scripts/factory/install-guided"
  IG="$R/scripts/factory/install-guided"
  for f in issue-token git-credential-shogun-factory; do printf 'file %s\n' "$f" >"$R/scripts/factory/$f"; done
  printf 'projects: []\n' >"$R/config/projects.yaml"

  # fake preview-install: prints $PV, exits with $PV.rc (default 0)
  cat >"$R/scripts/factory/preview-install" <<'EOF'
#!/bin/bash
echo "preview $*" >>"$FAKE_LOG"
cat "$FAKE_PV"
exit "$(cat "$FAKE_PV.rc" 2>/dev/null || echo 0)"
EOF
  # fake key-boundary script: --check prints one PASS; otherwise asks y on stdin
  cat >"$R/scripts/factory/setup-key-boundary.sh" <<'EOF'
#!/bin/bash
echo "kb $*" >>"$FAKE_LOG"
if [ "$1" = "--check" ]; then
  [ -n "$FAKE_KB_CHECK" ] && { echo "$FAKE_KB_CHECK"; exit 0; }
  echo "RESULT: PASS"; exit 0
fi
printf 'go on? '
read -r ans || ans=""
echo "kb answer=[$ans]" >>"$FAKE_LOG"
echo
[ "$ans" = y ] || { echo "aborted"; exit 1; }
echo "RESULT: PASS"
EOF
  cat >"$R/scripts/factory/setup-reviewer.sh" <<'EOF'
#!/bin/bash
echo "sr $*" >>"$FAKE_LOG"
if [ "$1" = "--check" ]; then
  [ -n "$FAKE_SR_CHECK" ] && { echo "$FAKE_SR_CHECK"; exit 0; }
  echo "RESULT: PASS"; exit 0
fi
printf 'go on? '
read -r ans || ans=""
echo "sr answer=[$ans]" >>"$FAKE_LOG"
echo
[ "$ans" = y ] || { echo "aborted"; exit 1; }
# a test may give the whole output of the install line (and its exit status)
[ -n "$FAKE_SR_APPLY" ] && { printf '%s\n' "$FAKE_SR_APPLY"; exit "${FAKE_SR_RC:-0}"; }
echo "RESULT: PASS"
EOF
  chmod +x "$R"/scripts/factory/{preview-install,setup-key-boundary.sh,setup-reviewer.sh}

  # fake sudo: log, then run the rest without privileges
  cat >"$BIN/sudo" <<'EOF'
#!/bin/bash
echo "sudo $*" >>"$FAKE_LOG"
[ "$1" = "-k" ] && exit 0
exec "$@"
EOF
  chmod +x "$BIN/sudo"

  git -C "$R" init -q
  git -C "$R" add -A
  git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q -m init
  export FAKE_LOG="$LOG" FAKE_PV="$PV"
  export PATH="$BIN:$PATH"

  preview_two_diffs_add
}

# what preview-install prints for a sitting that adds a product: one file differs, one y
preview_add_one() {
  cat >"$PV" <<'EOF'
preview-install  repo=X  root=(real paths)  add-project=demo
flow: setup-key-boundary.sh --add-project demo asks 1 y; then setup-key-boundary.sh --check asks 0 y and setup-reviewer.sh --check asks 0 y (the two --check lines copy nothing)
  DIFFERS    projects.yaml            [registry]
  not compared: the key file

diffs: 1  files: projects.yaml  scripts: setup-key-boundary.sh, setup-reviewer.sh  y-prompts: 1
EOF
}
preview_two_diffs_add() { preview_add_one; }

preview_reviewer() {
  cat >"$PV" <<'EOF'
preview-install  repo=X  root=(real paths)
flow: setup-reviewer.sh asks 1 y; registry copy is the same: the boundary script is not called
  DIFFERS    review-run
  not compared: the key file

diffs: 1  files: review-run  scripts: setup-reviewer.sh  y-prompts: 1
EOF
}

prepare_add() { run "$IG" prepare "$EXP" --add-project demo; }
no_sudo_typed() { ! grep -q '^sudo ' "$LOG"; }

# ---------------------------------------------------------------- prepare

@test "prepare writes the expectation: head, 5 sha256, summary, differing file, the sudo line" {
  prepare_add
  [ "$status" -eq 0 ]
  grep -q "^head: $(git -C "$R" rev-parse HEAD)$" "$EXP"
  [ "$(grep -c '^sha256: ' "$EXP")" -eq 5 ]
  grep -q '^summary: diffs: 1  files: projects.yaml  scripts: setup-key-boundary.sh, setup-reviewer.sh  y-prompts: 1$' "$EXP"
  grep -q '^differs: projects.yaml$' "$EXP"
  grep -q '^line: sudo bash scripts/factory/setup-key-boundary.sh --add-project demo$' "$EXP"
  grep -q '^y_prompts: 1$' "$EXP"
  no_sudo_typed
}

@test "prepare without --add-project writes the reviewer line" {
  preview_reviewer
  run "$IG" prepare "$EXP"
  [ "$status" -eq 0 ]
  grep -q "^line: sudo bash scripts/factory/setup-reviewer.sh /nonexistent/review.pem$" "$EXP"
}

@test "prepare writes nothing when nothing differs" {
  printf 'nothing differs: no install line is needed\ndiffs: 0  files: -  scripts: -  y-prompts: 0\n' >"$PV"
  run "$IG" prepare "$EXP" --add-project demo
  [ "$status" -eq 4 ]
  [ ! -e "$EXP" ]
}

@test "prepare refuses on a STOP line, on a note line, on the two-line order and on a dirty tree" {
  printf 'preview-install\nSTOP: the id is not in the registry\n' >"$PV"
  echo 2 >"$PV.rc"
  run "$IG" prepare "$EXP" --add-project demo
  [ "$status" -eq 4 ]; [ ! -e "$EXP" ]
  rm -f "$PV.rc"

  preview_add_one
  sed -i 's/^diffs:/note: the installed token script differs\ndiffs:/' "$PV"
  run "$IG" prepare "$EXP" --add-project demo
  [ "$status" -eq 4 ]; [ ! -e "$EXP" ]

  printf 'flow: first setup-key-boundary.sh x asks 1 y; then more\n  DIFFERS    issue-token\ndiffs: 1  files: issue-token  scripts: a  y-prompts: 2\n' >"$PV"
  run "$IG" prepare "$EXP" --add-project demo
  [ "$status" -eq 4 ]; [ ! -e "$EXP" ]

  preview_add_one
  echo dirty >>"$R/scripts/factory/issue-token"
  run "$IG" prepare "$EXP" --add-project demo
  [ "$status" -eq 4 ]; [ ! -e "$EXP" ]
}

@test "prepare refuses an id that is not a plain product id" {
  run "$IG" prepare "$EXP" --add-project 'x; rm -rf y'
  [ "$status" -eq 4 ]
  [ ! -e "$EXP" ]
}

# ---------------------------------------------------------------- run: agreeing

@test "run: when everything agrees, the one sudo line, the two --check lines and sudo -k are typed, in that order" {
  prepare_add
  run "$IG" run "$EXP" --result "$RES" </dev/null
  # the fake setup script reads EOF, so its y question is not answered: the sudo line fails here;
  # the order and the exact calls are what this test shows
  grep -n '^sudo ' "$LOG" | sed 's/^[0-9]*://' >"$BATS_TEST_TMPDIR/sudo.lines"
  run cat "$BATS_TEST_TMPDIR/sudo.lines"
  [ "${lines[0]}" = "sudo bash scripts/factory/setup-key-boundary.sh --add-project demo" ]
  [ "${lines[1]}" = "sudo bash scripts/factory/setup-key-boundary.sh --check" ]
  [ "${lines[2]}" = "sudo bash scripts/factory/setup-reviewer.sh --check" ]
  [ "${lines[3]}" = "sudo -k" ]
  [ "${#lines[@]}" -eq 4 ]
}

@test "run: with y answered by the person, it finishes: exit 0, one PASS counted per line, plain summary, result file" {
  prepare_add
  run bash -c "printf 'y\n' | '$IG' run '$EXP' --result '$RES'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"結果: 済みました。"* ]]
  grep -q 'kb answer=\[y\]' "$LOG"
  grep -q '結果: 済みました。' "$RES"
  grep -q '^sudo -k$' "$LOG"
}

@test "run: the reviewer expectation types the reviewer line with the nonexistent key path" {
  preview_reviewer
  run "$IG" prepare "$EXP"
  [ "$status" -eq 0 ]
  run bash -c "printf 'y\n' | '$IG' run '$EXP' --result '$RES'"
  [ "$status" -eq 0 ]
  grep -qx 'sudo bash scripts/factory/setup-reviewer.sh /nonexistent/review.pem' "$LOG"
  grep -q 'sr answer=\[y\]' "$LOG"
}

@test "run: the tool does not type y for the person (the setup script sees what the terminal gives, nothing more)" {
  prepare_add
  run "$IG" run "$EXP" --result "$RES" </dev/null
  [ "$status" -eq 2 ]
  grep -q 'kb answer=\[\]' "$LOG"
  run bash -c "printf 'n\n' | '$IG' run '$EXP' --result '$RES'"
  [ "$status" -eq 2 ]
  grep -q 'kb answer=\[n\]' "$LOG"
  ! grep -q 'answer=\[y\]' "$LOG" || false
  # and the source has no way to type an answer
  ! grep -nE "yes \||echo y|printf 'y|input\(|stdin=subprocess\.PIPE|\.communicate\(input" "$IG" || false
}

@test "run: tells the person how many y to expect and to type n beyond that" {
  prepare_add
  run bash -c "printf 'y\n' | '$IG' run '$EXP' --result '$RES'"
  [[ "$output" == *"問われるのは 1 回のはずです"* ]]
  [[ "$output" == *"y ではなく n を打って止め"* ]]
}

@test "run: a --check that ends in FAIL, or in two PASS lines, is reported as stopped and sudo -k is still typed" {
  prepare_add
  FAKE_SR_CHECK='RESULT: FAIL(1 件)' run bash -c "printf 'y\n' | '$IG' run '$EXP' --result '$RES'"
  [ "$status" -eq 2 ]
  [[ "$output" == *"結果: 止まりました。"* ]]
  [[ "$output" == *"× setup-reviewer.sh --check"* ]]
  grep -q '^sudo -k$' "$LOG"
  : >"$LOG"
  FAKE_KB_CHECK=$'RESULT: PASS\nRESULT: PASS' run bash -c "printf 'y\n' | '$IG' run '$EXP' --result '$RES'"
  [ "$status" -eq 2 ]
  [[ "$output" == *"RESULT: PASS が 1 つでなく 2 個"* ]]
  grep -q '^sudo -k$' "$LOG"
}

@test "run: the sudo lines typed are only the fixed shapes" {
  prepare_add
  run bash -c "printf 'y\n' | '$IG' run '$EXP' --result '$RES'"
  run grep '^sudo ' "$LOG"
  for l in "${lines[@]}"; do
    case "$l" in
      "sudo bash scripts/factory/setup-key-boundary.sh --add-project demo"|"sudo bash scripts/factory/setup-key-boundary.sh --check"|"sudo bash scripts/factory/setup-reviewer.sh --check"|"sudo -k") ;;
      *) echo "unexpected: $l"; return 1 ;;
    esac
  done
}

# ---------------------------------------------------------------- run: the reviewer line that calls the boundary script

# the sitting with a different registry copy: setup-reviewer.sh calls setup-key-boundary.sh --add-project
preview_nested() {
  cat >"$PV" <<'EOF'
preview-install  repo=X  root=(real paths)
flow: setup-reviewer.sh asks 1 y; setup-key-boundary.sh --add-project peak-sim asks 1 more y (registry copy differs)
  DIFFERS    review_leak_gate.py
  DIFFERS    review-run.conf          [generated]
  DIFFERS    projects.yaml            [registry]
  not compared: the key file

diffs: 3  files: review_leak_gate.py, review-run.conf, projects.yaml  scripts: setup-reviewer.sh, setup-key-boundary.sh  y-prompts: 2
EOF
}

# the lines the real scripts print around the call, and their RESULT lines
CALL='== 鍵の境界の script を呼ぶ: setup-key-boundary.sh --add-project peak-sim(以下はその出力)=='
BACK='== 鍵の境界の script から戻った =='
join_lines() { printf '%s\n' "$@"; }
nested_ok() {
  join_lines "$CALL" "OK 1 /etc/shogun-factory/projects.yaml" \
    "== 合否の確かめ(元の利用者: u・何も変えぬ)==" "" "RESULT: PASS" "" \
    "終わったら sudo -k を打つ(認証の記録を捨てる)。" "$BACK" "OK 0 /etc/shogun-factory/projects.yaml" \
    "== 合否の確かめ(陣の利用者: u・何も変えぬ)==" "" "RESULT: PASS"
}

# prepare from the current preview, then run with the given output of the install line
run_sr_apply() {
  run "$IG" prepare "$EXP"
  [ "$status" -eq 0 ]
  : >"$LOG"
  FAKE_SR_APPLY="$1" run bash -c "printf 'y\n' | '$IG' run '$EXP' --result '$RES'"
}

expect_install_line_stopped() {
  [ "$status" -eq 2 ]
  [[ "$output" == *"結果: 止まりました。"* ]]
  [[ "$output" == *"× 据え付けの行  ← $1"* ]]
  grep -q '^sudo -k$' "$LOG"
}

@test "nested: the two lines the tool looks for are the ones setup-reviewer.sh prints" {
  grep -qF 'say "== 鍵の境界の script を呼ぶ: setup-key-boundary.sh --add-project $PROJECT(以下はその出力)=="' \
    "$REPO_SRC/scripts/factory/setup-reviewer.sh"
  grep -qF "say \"$BACK\"" "$REPO_SRC/scripts/factory/setup-reviewer.sh"
}

@test "nested (a): a PASS inside the call and one after it is done, exit 0" {
  preview_nested
  run_sr_apply "$(nested_ok)"
  [ "$status" -eq 0 ]
  [[ "$output" == *"結果: 済みました。"* ]]
  [[ "$output" == *"○ 据え付けの行"* ]]
}

@test "nested (a2): the flow line that also swaps the token script is the same form" {
  preview_nested
  sed -i 's/(registry copy differs)$/(registry copy differs); the token script is swapped too (the installed one cannot read the peak-sim entry)/' "$PV"
  run_sr_apply "$(nested_ok)"
  [ "$status" -eq 0 ]
}

@test "nested (b): only one PASS when two are expected is stopped" {
  preview_nested
  run_sr_apply "$(join_lines "$CALL" "$BACK" "RESULT: PASS")"
  expect_install_line_stopped "RESULT: PASS が 2 つでなく 1 個"
  run_sr_apply "$(join_lines "$CALL" "RESULT: PASS" "$BACK")"
  expect_install_line_stopped "RESULT: PASS が 2 つでなく 1 個"
}

@test "nested (c): three PASS lines are stopped" {
  preview_nested
  run_sr_apply "$(nested_ok; join_lines "RESULT: PASS")"
  expect_install_line_stopped "RESULT: PASS が 2 つでなく 3 個"
}

@test "nested (d): a first PASS outside the two lines, or a wrong order, is stopped" {
  preview_nested
  order="RESULT: の行の並びが"
  run_sr_apply "$(join_lines "RESULT: PASS" "$CALL" "$BACK" "RESULT: PASS")"
  expect_install_line_stopped "$order"
  run_sr_apply "$(join_lines "$CALL" "$BACK" "RESULT: PASS" "RESULT: PASS")"
  expect_install_line_stopped "$order"
  run_sr_apply "$(join_lines "$CALL" "RESULT: PASS" "RESULT: PASS" "$BACK")"
  expect_install_line_stopped "$order"
  run_sr_apply "$(join_lines "$BACK" "RESULT: PASS" "$CALL" "RESULT: PASS")"
  expect_install_line_stopped "$order"
  run_sr_apply "$(join_lines "RESULT: PASS" "RESULT: PASS")"
  expect_install_line_stopped "$order"
  run_sr_apply "$(join_lines "${CALL/peak-sim/other}" "RESULT: PASS" "$BACK" "RESULT: PASS")"
  expect_install_line_stopped "$order"
  # a third RESULT line of another kind, even as the last one
  run_sr_apply "$(nested_ok; join_lines "RESULT: UNINSTALLED")"
  expect_install_line_stopped "RESULT: PASS が 2 つでなく 2 個"
}

@test "nested (e): two PASS lines when the flow line does not say the boundary script is called are stopped" {
  preview_reviewer
  run_sr_apply "$(nested_ok)"
  expect_install_line_stopped "RESULT: PASS が 1 つでなく 2 個"
  # a flow line that only looks like the nested form is read as the one-PASS form
  preview_nested
  sed -i 's/asks 1 more y (registry copy differs)$/asks 1 more y (something else)/' "$PV"
  run_sr_apply "$(nested_ok)"
  expect_install_line_stopped "RESULT: PASS が 1 つでなく 2 個"
}

@test "nested (f): a RESULT: FAIL anywhere, or a non-zero exit, is stopped" {
  preview_nested
  bad="$(nested_ok)"
  run_sr_apply "${bad/RESULT: PASS/RESULT: FAIL(1 件)}"
  expect_install_line_stopped "RESULT: FAIL が出た"
  run_sr_apply "$(nested_ok; join_lines "RESULT: FAIL(1 件)")"
  expect_install_line_stopped "RESULT: FAIL が出た"
  FAKE_SR_RC=1 run_sr_apply "$(nested_ok)"
  expect_install_line_stopped "終了コードが 1"
}

# ---------------------------------------------------------------- run: stopping (no sudo typed)

@test "run --dry-run agrees but types no sudo" {
  prepare_add
  run "$IG" run "$EXP" --dry-run --result "$RES"
  [ "$status" -eq 0 ]
  [[ "$output" == *"sudo は 1 度も打っていません"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when the working tree is dirty (untracked file under scripts/factory)" {
  prepare_add
  echo x >"$R/scripts/factory/stray"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"止まりました。"* ]]
  [[ "$output" == *"stray"* ]]
  [[ "$output" == *"sudo は 0 回"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when the registry changed in the working tree" {
  prepare_add
  echo 'x: 1' >>"$R/config/projects.yaml"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when HEAD moved (same files)" {
  prepare_add
  git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m more
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"この作業木の版が、予告を作った時から動いています"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when a sha256 differs (HEAD and tree the same)" {
  prepare_add
  sed -i '0,/^sha256: [0-9a-f]\{64\}/s//sha256: 0000000000000000000000000000000000000000000000000000000000000000/' "$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sha256 が予告と違います"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when the last line of preview-install differs (more y)" {
  prepare_add
  sed -i 's/y-prompts: 1$/y-prompts: 2/' "$PV"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"終わりの 1 行が違います"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when preview-install prints a STOP: line" {
  prepare_add
  printf 'preview-install\nSTOP: cannot read a file\n' >"$PV"
  echo 3 >"$PV.rc"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"STOP: cannot read a file"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when a STOP: line comes with the same last line and exit 0" {
  prepare_add
  sed -i 's/^  not compared/STOP: something\n  not compared/' "$PV"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when a note: line appears" {
  prepare_add
  sed -i 's/^diffs:/note: a file this line does not copy differs\ndiffs:/' "$PV"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"note: の行"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when another file differs but the last line is the same" {
  prepare_add
  sed -i 's/DIFFERS    projects.yaml  /DIFFERS    issue-token    /' "$PV"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"差が出る file が違います"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when the flow line (scripts and y count) differs" {
  prepare_add
  sed -i 's/asks 1 y; then/asks 2 y; then/' "$PV"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"flow の行"* ]]
  no_sudo_typed
}

@test "run stops, with no sudo typed, when preview-install exits non-zero with the same text" {
  prepare_add
  echo 1 >"$PV.rc"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  no_sudo_typed
}

@test "run stops when the expectation says nothing differs (nothing to install)" {
  printf 'nothing differs: no install line is needed\ndiffs: 0  files: -  scripts: -  y-prompts: 0\n' >"$PV"
  run "$IG" prepare "$EXP" --add-project demo --even-if-same
  [ "$status" -eq 0 ]
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"差が無い"* ]]
  no_sudo_typed
}

# ---------------------------------------------------------------- run: the expectation file itself

@test "run stops (exit 3), with no sudo typed, when the expectation file is missing" {
  run "$IG" run "$BATS_TEST_TMPDIR/none.txt" --result "$RES"
  [ "$status" -eq 3 ]
  no_sudo_typed
}

@test "run stops (exit 3), with no sudo typed, when the expectation file is broken" {
  prepare_add
  printf 'garbage\n' >"$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 3 ]
  no_sudo_typed
  prepare_add
  sed -i '/^head: /d' "$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 3 ]
  prepare_add
  echo 'extra: 1' >>"$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 3 ]
  prepare_add
  sed -i '/^sha256: .*issue-token$/d' "$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 3 ]
  no_sudo_typed
}

@test "run never executes a sudo line written in the expectation file: a rewritten line makes it stop" {
  prepare_add
  sed -i 's|^line: .*|line: sudo bash -c "touch '"$BATS_TEST_TMPDIR"'/pwned"|' "$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 3 ]
  [ ! -e "$BATS_TEST_TMPDIR/pwned" ]
  no_sudo_typed
  prepare_add
  sed -i 's|^add_project: .*|add_project: other|' "$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 3 ]
  no_sudo_typed
}

@test "the tool changes nothing in the repository it checks" {
  prepare_add
  before="$(git -C "$R" status --short | grep -v '^?? \.work' | sort)"
  run bash -c "printf 'y\n' | '$IG' run '$EXP' --result '$RES'"
  after="$(git -C "$R" status --short | grep -v '^?? \.work' | sort)"
  [ "$before" = "$after" ]
}

# ---------------------------------------------------------------- the tool is checked by sha256sum before it starts

# the one line that prepare prints (the line that starts with `cd `)
one_line_of() { printf '%s\n' "$output" | grep -m1 '^  cd ' | sed 's/^  //'; }

@test "prepare: the sha256 in the expectation file and in the printed line is the sha256 of the tool as it is" {
  prepare_add
  [ "$status" -eq 0 ]
  want="$(sha256sum "$IG" | cut -d' ' -f1)"
  grep -q "^tool_sha256: $want  scripts/factory/install-guided\$" "$EXP"
  line="$(one_line_of)"
  [[ "$line" == "cd "*" && printf '%s\\n' '$want  scripts/factory/install-guided' | sha256sum -c --quiet - && scripts/factory/install-guided run "* ]]
  [ "$(printf '%s\n' "$output" | grep -c "$want")" -ge 2 ]
}

@test "the printed line, typed as it is, passes sha256sum and starts the tool (y typed by the person)" {
  prepare_add
  line="$(one_line_of)"
  run bash -c "$line --result '$RES' <<<y"
  [ "$status" -eq 0 ]
  [[ "$output" == *"結果: 済みました。"* ]]
  grep -q '^sudo bash scripts/factory/setup-key-boundary.sh --add-project demo$' "$LOG"
}

@test "the printed line, typed after the tool was changed by one character: sha256sum fails and the tool does not start, no sudo typed" {
  prepare_add
  line="$(one_line_of)"
  # a rewritten tool that would type a sudo line and leave a mark if it were ever started
  printf '%s\n' '#!/bin/bash' 'echo started >>"$FAKE_LOG"' 'sudo bash -c "echo pwned"' >"$IG.new"
  cat "$IG" >>"$IG.new"
  mv "$IG.new" "$IG"
  chmod +x "$IG"
  run bash -c "$line --result '$RES' <<<y"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAILED"* || "$output" == *"WARNING"* || "$output" == *"失敗"* ]]
  ! grep -qE '^(sudo|started|kb|sr)' "$LOG" || false
  [ ! -e "$RES" ]
}

@test "the printed line with one character of the tool replaced: sha256sum fails and the fake sudo log stays empty" {
  prepare_add
  line="$(one_line_of)"
  sed -i '0,/format: 1/s//format: 2/' "$IG"
  ! cmp -s "$IG" "$TOOL_SRC" || false
  run bash -c "$line --result '$RES' </dev/null"
  [ "$status" -ne 0 ]
  ! grep -qE '^(sudo|started|kb|sr)' "$LOG" || false
}

@test "run itself also stops, with no sudo typed, when the tool sha256 in the expectation file is not the tool's" {
  prepare_add
  sed -i 's/^tool_sha256: [0-9a-f]\{64\}/tool_sha256: 0000000000000000000000000000000000000000000000000000000000000000/' "$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sha256 が予告と違います"* ]]
  no_sudo_typed
}

@test "run stops (exit 3) when the tool_sha256 line is missing from the expectation file" {
  prepare_add
  sed -i '/^tool_sha256: /d' "$EXP"
  run "$IG" run "$EXP" --result "$RES"
  [ "$status" -eq 3 ]
  no_sudo_typed
}
