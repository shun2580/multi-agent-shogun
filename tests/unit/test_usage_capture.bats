#!/usr/bin/env bats

# Tests for scripts/usage_capture.sh (cmd_448: keep the usage windows the status line receives).
# The destination is redirected to a temp dir through USAGE_CAPTURE_FILE; the real logs/usage/ is never written.

setup() {
  TEST_DIR="$(mktemp -d)"
  export TEST_DIR
  export USAGE_CAPTURE_FILE="$TEST_DIR/usage/rate_limits.json"
  SCRIPT="$BATS_TEST_DIRNAME/../../scripts/usage_capture.sh"
  export SCRIPT
  FULL='{"cwd":"/secret/cwd","session_id":"abc123","transcript_path":"/secret/t.jsonl","model":{"id":"claude-opus-5-5","display_name":"Opus"},"workspace":{"current_dir":"/secret/cwd","project_dir":"/secret/p"},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},"seven_day":{"used_percentage":41.2,"resets_at":1738857600},"spend_limit":{"used_percentage":62.8,"resets_at":1740787200,"used_usd":314.12,"limit_usd":500,"period":"monthly"}}}'
  export FULL
}

teardown() {
  rm -rf "${TEST_DIR:?}"
}

@test "full JSON: writes the whole rate_limits object plus captured_at, model_id, session_id" {
  run bash -c 'printf "%s" "$FULL" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ -f "$USAGE_CAPTURE_FILE" ]
  run python3 -c '
import json, os
d = json.load(open(os.environ["USAGE_CAPTURE_FILE"]))
assert d["model_id"] == "claude-opus-5-5", d
assert d["session_id"] == "abc123", d
assert d["captured_at"][:2] == "20", d
rl = d["rate_limits"]
assert rl["five_hour"]["used_percentage"] == 23.5
assert rl["seven_day"]["resets_at"] == 1738857600
assert rl["spend_limit"]["limit_usd"] == 500
'
  [ "$status" -eq 0 ]
}

@test "full JSON: other fields (cwd, transcript_path, workspace) are not kept" {
  run bash -c 'printf "%s" "$FULL" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  run grep -c -e '/secret' -e 'transcript' -e 'workspace' -e 'display_name' "$USAGE_CAPTURE_FILE"
  [ "$output" = "0" ]
}

@test "full JSON: prints one short line with 5h and 7d percent" {
  run bash -c 'printf "%s" "$FULL" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "5h 24% 7d 41% (resets "* ]]
}

@test "no rate_limits: exit 0, no output, file not created" {
  run bash -c 'printf "%s" "{\"session_id\":\"x\",\"model\":{\"id\":\"m\"}}" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$USAGE_CAPTURE_FILE" ]
}

@test "no rate_limits: an existing file is left untouched" {
  mkdir -p "$TEST_DIR/usage"
  printf '%s\n' '{"old":"keep"}' > "$USAGE_CAPTURE_FILE"
  run bash -c 'printf "%s" "{\"session_id\":\"x\"}" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ "$(cat "$USAGE_CAPTURE_FILE")" = '{"old":"keep"}' ]
}

@test "empty rate_limits object or null: existing file is left untouched" {
  mkdir -p "$TEST_DIR/usage"
  printf '%s\n' '{"old":"keep"}' > "$USAGE_CAPTURE_FILE"
  run bash -c 'printf "%s" "{\"rate_limits\":{}}" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  run bash -c 'printf "%s" "{\"rate_limits\":null}" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ "$(cat "$USAGE_CAPTURE_FILE")" = '{"old":"keep"}' ]
}

@test "only one window (seven_day): written, one-line output has only 7d" {
  run bash -c 'printf "%s" "{\"rate_limits\":{\"seven_day\":{\"used_percentage\":79,\"resets_at\":1738857600}}}" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [[ "$output" == "7d 79% (resets "* ]]
  [[ "$output" != *"5h"* ]]
  run python3 -c '
import json, os
d = json.load(open(os.environ["USAGE_CAPTURE_FILE"]))
assert list(d["rate_limits"].keys()) == ["seven_day"], d
assert d["model_id"] is None and d["session_id"] is None
'
  [ "$status" -eq 0 ]
}

@test "only spend_limit: written, no output line" {
  run bash -c 'printf "%s" "{\"rate_limits\":{\"spend_limit\":{\"used_percentage\":10,\"resets_at\":1740787200}}}" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -f "$USAGE_CAPTURE_FILE" ]
}

@test "broken JSON: exit 0, no output, nothing written" {
  run bash -c 'printf "%s" "{not json" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$USAGE_CAPTURE_FILE" ]
}

@test "JSON that is not an object (array / string / number): exit 0, nothing written" {
  run bash -c 'printf "%s" "[1,2]" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  run bash -c 'printf "%s" "\"hi\"" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  run bash -c 'printf "%s" "42" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ ! -e "$USAGE_CAPTURE_FILE" ]
}

@test "empty input: exit 0, no output, nothing written" {
  run bash -c ': | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$USAGE_CAPTURE_FILE" ]
}

@test "missing destination dir: it is created and the file is written" {
  [ ! -d "$TEST_DIR/usage" ]
  run bash -c 'printf "%s" "$FULL" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ -f "$USAGE_CAPTURE_FILE" ]
}

@test "destination dir cannot be created: exit 0 and still prints the line" {
  : > "$TEST_DIR/blocker"
  export USAGE_CAPTURE_FILE="$TEST_DIR/blocker/sub/rate_limits.json"
  run bash -c 'printf "%s" "$FULL" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [[ "$output" == "5h 24% 7d 41% (resets "* ]]
}

@test "atomic replace: no temp file is left and a second write replaces the first" {
  run bash -c 'printf "%s" "$FULL" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  run bash -c 'printf "%s" "{\"session_id\":\"second\",\"rate_limits\":{\"seven_day\":{\"used_percentage\":80,\"resets_at\":1738857600}}}" | bash "$SCRIPT"'
  [ "$status" -eq 0 ]
  [ "$(ls -A "$TEST_DIR/usage")" = "rate_limits.json" ]
  run python3 -c '
import json, os
d = json.load(open(os.environ["USAGE_CAPTURE_FILE"]))
assert d["session_id"] == "second", d
assert list(d["rate_limits"].keys()) == ["seven_day"]
'
  [ "$status" -eq 0 ]
}

@test "concurrent writers: file is always valid JSON and no temp file remains" {
  for i in 1 2 3 4 5 6 7 8 9 10; do
    ( printf '{"session_id":"s%s","rate_limits":{"seven_day":{"used_percentage":%s,"resets_at":1738857600}}}' "$i" "$i" | bash "$SCRIPT" >/dev/null ) &
  done
  wait
  [ "$(ls -A "$TEST_DIR/usage")" = "rate_limits.json" ]
  run python3 -c '
import json, os
d = json.load(open(os.environ["USAGE_CAPTURE_FILE"]))
assert d["rate_limits"]["seven_day"]["used_percentage"] in range(1, 11)
'
  [ "$status" -eq 0 ]
}

@test "default destination is under the repo logs/usage/ (not written here: path check only)" {
  run grep -n 'logs/usage/rate_limits.json' "$SCRIPT"
  [ "$status" -eq 0 ]
}
