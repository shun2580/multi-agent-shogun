#!/usr/bin/env bats

# Tests for scripts/check_improvements.py (format check of improvement records).
# Records are built in a temporary directory; nothing under the repo is touched.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="$REPO_ROOT/scripts/check_improvements.py"
  D="$(mktemp -d)"
}

teardown() {
  rm -rf "$D"
}

# Print a valid record with the given id (default IMP-001).
valid_rec() {
  local id="${1:-IMP-001}"
  cat <<EOF
---
id: $id
stages:
  - ci
purpose: Fail the build when no test ran.
cmds:
  - cmd_example
effective_at: 2026-12-09T16:30:00+09:00
effective_basis: The merge of the change into the template.
---

## Body

Free text.
EOF
}

mk_valid() {
  valid_rec "$1" > "$D/$1.md"
}

run_check() {
  run python3 "$SCRIPT" --dir "$D"
}

@test "two valid records pass with exit 0 and one OK line" {
  mk_valid IMP-001
  mk_valid IMP-002
  run_check
  [ "$status" -eq 0 ]
  [ "$output" = "OK: 2 improvement records" ]
}

@test "unquoted ISO 8601 time with an offset is accepted" {
  mk_valid IMP-001
  grep -q '^effective_at: 2026-12-09T16:30:00+09:00$' "$D/IMP-001.md"
  run_check
  [ "$status" -eq 0 ]
}

@test "both effective_at and effective_basis empty passes (not yet in effect)" {
  valid_rec IMP-001 | sed -e 's/^effective_at: .*/effective_at:/' \
    -e 's/^effective_basis: .*/effective_basis:/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 0 ]
  [ "$output" = "OK: 1 improvement records" ]
}

@test "both effective_at and effective_basis as empty strings passes" {
  valid_rec IMP-001 | sed -e 's/^effective_at: .*/effective_at: ""/' \
    -e 's/^effective_basis: .*/effective_basis: ""/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 0 ]
}

@test "missing directory passes with a note on one line" {
  run python3 "$SCRIPT" --dir "$D/does-not-exist"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "OK: 0 improvement records ("*"directory not found"*")" ]]
}

@test "directory without IMP-*.md passes and ignores README and other files" {
  printf '# Readme\n' > "$D/README.md"
  printf 'not a record\n' > "$D/notes.md"
  run_check
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "OK: 0 improvement records ("*"no IMP-*.md"*")" ]]
}

@test "README.md is not read as a record" {
  mk_valid IMP-001
  printf 'no front matter here\n' > "$D/README.md"
  run_check
  [ "$status" -eq 0 ]
  [ "$output" = "OK: 1 improvement records" ]
}

@test "default directory is mandate/improvements relative to the working directory" {
  cd "$D"
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == "OK: 0 improvement records ("*"directory not found: mandate/improvements)" ]]
  mkdir -p mandate/improvements
  valid_rec IMP-007 > mandate/improvements/IMP-007.md
  run python3 "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "OK: 1 improvement records" ]
}

@test "no front matter is an error" {
  printf '# Just a heading\n\nNo front matter.\n' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: $D/IMP-001.md: front matter is missing"* ]]
}

@test "unclosed front matter is an error" {
  printf -- '---\nid: IMP-001\npurpose: x\n' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: front matter is not closed"* ]]
}

@test "unreadable YAML in the front matter is an error" {
  printf -- '---\nid: [unclosed\n---\n' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: front matter is not readable YAML"* ]]
}

@test "front matter that is not a mapping is an error" {
  printf -- '---\n- a\n- b\n---\n' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: front matter must be a mapping"* ]]
}

@test "each missing field is reported by name" {
  local f
  for f in id stages purpose cmds effective_at effective_basis; do
    mk_valid IMP-001
    # Delete the field's line and any indented list lines under it.
    awk -v f="$f" '
      BEGIN { skip = 0 }
      $0 ~ "^" f ":" { skip = 1; next }
      skip && /^[[:space:]]+-/ { next }
      { skip = 0; print }
    ' "$D/IMP-001.md" > "$D/tmp" && mv "$D/tmp" "$D/IMP-001.md"
    run_check
    [ "$status" -eq 1 ]
    [[ "$output" == *"IMP-001.md: missing field: $f"* ]]
  done
}

@test "unknown (misspelled) field is an error" {
  valid_rec IMP-001 | sed 's/^purpose:/purpse:/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown field: purpse"* ]]
  [[ "$output" == *"missing field: purpose"* ]]
}

@test "duplicate key inside one front matter is an error" {
  valid_rec IMP-001 | sed 's/^purpose: .*/&\npurpose: again/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: front matter is not readable YAML"* ]]
}

@test "id different from the file name is an error" {
  valid_rec IMP-002 > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: id IMP-002 does not match the file name IMP-001.md"* ]]
}

@test "malformed id is an error" {
  local bad
  for bad in IMP-12 IMP-1234 imp-001 12 ""; do
    valid_rec IMP-001 | sed "s/^id: .*/id: \"$bad\"/" > "$D/IMP-001.md"
    run_check
    [ "$status" -eq 1 ]
    [[ "$output" == *"IMP-001.md: id must look like IMP-<3 digits>"* ]]
  done
}

@test "malformed file name is an error" {
  valid_rec IMP-001 > "$D/IMP-1.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-1.md: file name must be IMP-<3 digits>.md"* ]]
}

@test "duplicate id across files is an error on both files" {
  mk_valid IMP-001
  valid_rec IMP-001 > "$D/IMP-002.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: duplicate id IMP-001 (also in IMP-002.md)"* ]]
  [[ "$output" == *"IMP-002.md: duplicate id IMP-001 (also in IMP-001.md)"* ]]
}

@test "empty stages list is an error" {
  valid_rec IMP-001 | awk '/^stages:/ { print "stages: []"; skip = 1; next }
    skip && /^[[:space:]]+-/ { next } { skip = 0; print }' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: stages must be a non-empty list"* ]]
}

@test "unknown stage value is an error" {
  valid_rec IMP-001 | sed 's/^  - ci$/  - deploy/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: unknown stage 'deploy'"* ]]
}

@test "stages as a plain string is an error" {
  valid_rec IMP-001 | awk '/^stages:/ { print "stages: ci"; skip = 1; next }
    skip && /^[[:space:]]+-/ { next } { skip = 0; print }' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: stages must be a non-empty list"* ]]
}

# A record with two stages; with "pending" it is not in effect yet (both fields empty).
two_stage_rec() {
  local rec
  rec="$(valid_rec "$1" | sed 's/^  - ci$/  - agent_implementation\n  - task_description/')"
  if [ "${2:-}" = pending ]; then
    rec="$(sed -e 's/^effective_at: .*/effective_at:/' -e 's/^effective_basis: .*/effective_basis:/' <<<"$rec")"
  fi
  printf '%s\n' "$rec"
}

@test "a new record with two stages is an error, in effect or not" {
  local state
  for state in "" pending; do
    two_stage_rec IMP-003 $state > "$D/IMP-003.md"
    run_check
    [ "$status" -eq 1 ]
    [ "$output" = "ERROR: $D/IMP-003.md: stages must have exactly one item (it has 2)" ]
  done
}

@test "IMP-001 as it is now (two stages, not in effect yet) passes" {
  two_stage_rec IMP-001 pending > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 0 ]
  [ "$output" = "OK: 1 improvement records" ]
}

@test "IMP-001 with effective_at or effective_basis filled and two stages is an error" {
  local field
  for field in effective_at effective_basis; do
    two_stage_rec IMP-001 pending | sed "s/^$field:\$/$field: 2026-12-09T16:30:00+09:00/" > "$D/IMP-001.md"
    grep -q "^$field: 2026" "$D/IMP-001.md"
    run_check
    [ "$status" -eq 1 ]
    [[ "$output" == *"IMP-001.md: stages must have exactly one item (it has 2)"* ]]
  done
  two_stage_rec IMP-001 > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [ "$output" = "ERROR: $D/IMP-001.md: stages must have exactly one item (it has 2)" ]
}

@test "one stage passes, IMP-001 in effect included" {
  mk_valid IMP-001
  mk_valid IMP-002
  run_check
  [ "$status" -eq 0 ]
  [ "$output" = "OK: 2 improvement records" ]
}

@test "empty purpose is an error" {
  valid_rec IMP-001 | sed 's/^purpose: .*/purpose: ""/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: purpose must be a non-empty string"* ]]
}

@test "empty cmds list is an error" {
  valid_rec IMP-001 | awk '/^cmds:/ { print "cmds: []"; skip = 1; next }
    skip && /^[[:space:]]+-/ { next } { skip = 0; print }' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: cmds must be a non-empty list"* ]]
}

@test "effective_at without an offset is an error" {
  valid_rec IMP-001 | sed 's/^effective_at: .*/effective_at: 2026-12-09T16:30:00/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: effective_at must look like"* ]]
}

@test "effective_at as a date only is an error" {
  valid_rec IMP-001 | sed 's/^effective_at: .*/effective_at: 2026-12-09/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: effective_at must look like"* ]]
}

@test "effective_at that is not a real date is an error" {
  valid_rec IMP-001 | sed 's/^effective_at: .*/effective_at: 2026-13-40T25:61:00+09:00/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: effective_at is not a real date and time"* ]]
}

@test "effective_at with Z is accepted" {
  valid_rec IMP-001 | sed 's/^effective_at: .*/effective_at: 2026-12-09T07:30:00Z/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 0 ]
}

@test "effective_at filled but effective_basis empty is an error" {
  valid_rec IMP-001 | sed 's/^effective_basis: .*/effective_basis:/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: effective_at and effective_basis must be filled together (effective_basis is empty)"* ]]
}

@test "effective_basis filled but effective_at empty is an error" {
  valid_rec IMP-001 | sed 's/^effective_at: .*/effective_at:/' > "$D/IMP-001.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"IMP-001.md: effective_at and effective_basis must be filled together (effective_at is empty)"* ]]
}

@test "all problems are listed, one ERROR line each, across files" {
  printf 'no front matter\n' > "$D/IMP-001.md"
  valid_rec IMP-002 | sed -e 's/^purpose: .*/purpose: ""/' \
    -e 's/^effective_basis: .*/effective_basis:/' > "$D/IMP-002.md"
  run_check
  [ "$status" -eq 1 ]
  [ "${#lines[@]}" -eq 3 ]
  local line
  for line in "${lines[@]}"; do
    [[ "$line" == "ERROR: $D/"* ]]
  done
  [[ "$output" == *"IMP-001.md: front matter is missing"* ]]
  [[ "$output" == *"IMP-002.md: purpose must be a non-empty string"* ]]
  [[ "$output" == *"IMP-002.md: effective_at and effective_basis must be filled together"* ]]
}

@test "a bad file does not hide the good one: exit 1 and no OK line" {
  mk_valid IMP-001
  printf 'broken\n' > "$D/IMP-002.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" != *"OK:"* ]]
}

@test "unknown option exits 2" {
  run python3 "$SCRIPT" --nope
  [ "$status" -eq 2 ]
}

@test "--dir without a value exits 2" {
  run python3 "$SCRIPT" --dir
  [ "$status" -eq 2 ]
}

@test "--dir that is a file exits 2" {
  printf 'x\n' > "$D/afile"
  run python3 "$SCRIPT" --dir "$D/afile"
  [ "$status" -eq 2 ]
}

@test "positional argument exits 2" {
  run python3 "$SCRIPT" "$D"
  [ "$status" -eq 2 ]
}
