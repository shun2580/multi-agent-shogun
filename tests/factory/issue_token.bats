#!/usr/bin/env bats
# Tests for scripts/factory/issue-token against a fake key and a fake GitHub
# API on 127.0.0.1. Nothing here touches a real key, the real API or the
# network beyond loopback. Work files live in the temporary directory of bats, outside the repository.
#
# The production script has one fixed config path and no override. To point it
# at test fixtures, each test uses a COPY of the script in which only the
# `CONF_PATH = ...` line is rewritten (see mkcopy). Nothing in the production
# file can be steered by the caller; a test below checks that the copy differs
# from the original in exactly that one line.

bats_require_minimum_version 1.5.0

FAKE_TOKEN="ghs_FAKEfakeFAKE0123456789abcdef"
MARKER="RESPONSE_BODY_MARKER_93f1"

setup_file() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  export REPO
  # ISSUE_TOKEN_UNDER_TEST lets a mutant be tested to prove these tests bite
  SCRIPT="${ISSUE_TOKEN_UNDER_TEST:-$REPO/scripts/factory/issue-token}"
  export SCRIPT
  # the per-file temporary directory of bats: bats removes it when the run ends
  WORK="$(mktemp -d "$BATS_FILE_TMPDIR/run.XXXXXX")"
  export WORK
  export A="$WORK/srv_a" B="$WORK/srv_b"
  mkdir -p "$A" "$B" "$WORK/bin" "$WORK/evilpy" "$WORK/evilcwd"

  # fake keys (generated here, never a real one)
  openssl genrsa -out "$WORK/key.pem" 2048 2>/dev/null
  openssl rsa -in "$WORK/key.pem" -pubout -out "$WORK/pub.pem" 2>/dev/null
  openssl genrsa -out "$WORK/evil.pem" 2048 2>/dev/null
  export KEYLINE
  KEYLINE="$(sed -n 2p "$WORK/key.pem")"
  printf 'this is not a key\n' > "$WORK/notakey.pem"
  chmod 600 "$WORK/key.pem" "$WORK/evil.pem"

  # fake servers: A is the configured API, B is a decoy the caller might point at
  local srv="$BATS_TEST_DIRNAME/issue_token_fake_api.py" s
  for s in "$A" "$B"; do
    : > "$s/requests.jsonl"
    python3 "$srv" "$s" "$WORK/pub.pem" 12345 67890 > "$s/server.log" 2>&1 < /dev/null 3>&- &
    disown
  done
  local i
  for i in $(seq 100); do
    [ -s "$A/port" ] && [ -s "$B/port" ] && break
    sleep 0.1
  done
  PORT_A="$(cat "$A/port")"
  PORT_B="$(cat "$B/port")"
  export PORT_A PORT_B

  # registry fixture, shaped like config/projects.yaml
  cat > "$WORK/projects.yaml" <<'YAML'
# header comment
projects:
  - id: fx-ok
    name: "Fixture # with a hash in quotes"
    path: "/nonexistent/fx-ok"
    factory: true          # trailing comment
    remote: https://github.com/fake-owner/fake-repo.git
    default_branch: main
    check_command: "php artisan test"
    language: php
    security_tools:
      - gitleaks
      - semgrep
    status: active
  - id: fx-plain
    path: "/nonexistent/fx-plain"
    factory: true
    remote: "https://github.com/fake-owner/plain-repo"
    nested:
      - id: fx-must-not-be-a-project
        factory: true
        remote: https://github.com/fake-owner/nested-repo.git
  - id: fx-off
    factory: false
    remote: https://github.com/fake-owner/off-repo.git
  - id: fx-unset
    path: "/nonexistent/fx-unset"
    remote: https://github.com/fake-owner/unset-repo.git
  - id: fx-quoted-true
    factory: "true"
    remote: https://github.com/fake-owner/q-repo.git
  - id: fx-yes
    factory: yes
    remote: https://github.com/fake-owner/yes-repo.git
  - id: fx-ssh
    factory: true
    remote: git@github.com:fake-owner/ssh-repo.git
  - id: fx-http
    factory: true
    remote: http://github.com/fake-owner/http-repo.git
  - id: fx-otherhost
    factory: true
    remote: https://example.com/fake-owner/x-repo.git
  - id: fx-noremote
    factory: true
  - id: fx-dup
    factory: true
    remote: https://github.com/fake-owner/dup1.git
  - id: fx-dup
    factory: true
    remote: https://github.com/fake-owner/dup2.git
  - id: fx-push
    path: "/nonexistent/fx-push"
    push_via_app: true     # trailing comment
    leak_scan: true
    remote: "https://github.com/fake-owner/push-repo.git"
  - id: fx-push-off
    factory: false
    push_via_app: false
    remote: https://github.com/fake-owner/push-off-repo.git
  - id: fx-push-quoted
    push_via_app: "true"
    remote: https://github.com/fake-owner/push-q-repo.git
  - id: fx-scan-only
    leak_scan: true
    remote: https://github.com/fake-owner/scan-repo.git
  - id: fx-push-ssh
    push_via_app: true
    remote: git@github.com:fake-owner/push-ssh-repo.git
  - id: fx-push-factory-quoted
    factory: "true"
    push_via_app: true
    remote: https://github.com/fake-owner/push-fq-repo.git

current_project: fx-ok
YAML

  cat > "$WORK/base.conf" <<EOF
# fixture config
APP_ID=12345
INSTALLATION_ID=67890
KEY_PATH=$WORK/key.pem
API_BASE=http://127.0.0.1:$PORT_A
REGISTRY_PATH=$WORK/projects.yaml
EOF

  # Modules that would run if the interpreter picked them up from the
  # environment, the working directory or the script's own directory.
  printf 'open(%s, "w").close()\n' "\"$WORK/pwned_pythonpath\"" > "$WORK/evilpy/json.py"
  printf 'open(%s, "w").close()\n' "\"$WORK/pwned_cwd\"" > "$WORK/evilcwd/base64.py"
  printf 'open(%s, "w").close()\n' "\"$WORK/pwned_scriptdir\"" > "$WORK/bin/ssl.py"

  # the standard test copy: only the CONF_PATH line differs
  sed "s#^CONF_PATH = .*#CONF_PATH = \"$WORK/base.conf\"#" "$SCRIPT" > "$WORK/bin/issue-token"
  chmod 755 "$WORK/bin/issue-token"
  export TOK="$WORK/bin/issue-token"
}

teardown_file() {
  touch "$A/stop" "$B/stop"
}

setup() {
  : > "$A/requests.jsonl"
  : > "$B/requests.jsonl"
  echo ok > "$A/mode"
  echo ok > "$B/mode"
}

# --- helpers ----------------------------------------------------------

nreq() { echo $(( $(wc -l < "$1/requests.jsonl") )); }

# copy of the script that reads the config at $1
mkcopy() {
  local d
  d="$(mktemp -d "$WORK/cp.XXXXXX")"
  sed "s#^CONF_PATH = .*#CONF_PATH = \"$1\"#" "$SCRIPT" > "$d/issue-token"
  chmod 755 "$d/issue-token"
  echo "$d/issue-token"
}

# a variant of base.conf: $1 = file name, $2 = sed expression
mkconf() {
  sed "$2" "$WORK/base.conf" > "$WORK/$1"
  echo "$WORK/$1"
}

# failed cleanly: non-zero, empty stdout, exactly one reason line, no API call
assert_clean_failure() {
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [[ "$stderr" == "issue-token: "* || "$stderr" == usage:* ]]
  [[ "$stderr" != *"$MARKER"* ]]
  [[ "$stderr" != *"$KEYLINE"* ]]
}

# --- success ----------------------------------------------------------

@test "git profile: stdout is the token on one line, stderr empty, exit 0" {
  run --separate-stderr "$TOK" fx-ok git
  [ "$status" -eq 0 ]
  [ "$output" = "$FAKE_TOKEN" ]
  [ "${#lines[@]}" -eq 1 ]
  [ -z "$stderr" ]
  [ "$(nreq "$A")" -eq 1 ]
}

@test "the request is a signed RS256 JWT for the configured app, with a short life" {
  run --separate-stderr "$TOK" fx-ok git
  [ "$status" -eq 0 ]
  python3 - "$A/requests.jsonl" <<'PY'
import json, sys
r = json.loads(open(sys.argv[1]).readline())
assert r["method"] == "POST"
assert r["path"] == "/app/installations/67890/access_tokens", r["path"]
assert r["signature_ok"] is True
assert r["claims"]["header"] == {"alg": "RS256", "typ": "JWT"}, r["claims"]["header"]
p = r["claims"]["payload"]
assert str(p["iss"]) == "12345"
now = r["time"]
assert now - 66 <= p["iat"] <= now - 54, (p["iat"], now)   # about 60 s in the past
assert 0 < p["exp"] - now <= 600, (p["exp"], now)           # within 10 minutes
assert p["exp"] - p["iat"] <= 660
assert r["accept"] == "application/vnd.github+json"
PY
}

@test "git profile of a factory project asks for one repository, contents:write and workflows:write" {
  run --separate-stderr "$TOK" fx-ok git
  [ "$status" -eq 0 ]
  [ "$output" = "$FAKE_TOKEN" ]
  python3 - "$A/requests.jsonl" <<'PY'
import json, sys
r = json.loads(open(sys.argv[1]).readline())
assert sorted(r["body"]) == ["permissions", "repositories"], r["body"]
assert r["body"]["repositories"] == ["fake-repo"], r["body"]
assert r["body"]["permissions"] == {"contents": "write", "workflows": "write"}, r["body"]
PY
}

@test "gh profile asks for exactly contents, issues and pull_requests; never statuses, workflows or administration" {
  run --separate-stderr "$TOK" fx-ok gh
  [ "$status" -eq 0 ]
  [ "$output" = "$FAKE_TOKEN" ]
  python3 - "$A/requests.jsonl" <<'PY'
import json, sys
r = json.loads(open(sys.argv[1]).readline())
assert r["body"]["repositories"] == ["fake-repo"]
perms = r["body"]["permissions"]
assert perms == {"contents": "write", "issues": "write",
                 "pull_requests": "write"}, perms
assert "statuses" not in perms
assert "workflows" not in perms and "administration" not in perms
PY
}

@test "a remote without .git gives the right repository name" {
  run --separate-stderr "$TOK" fx-plain git
  [ "$status" -eq 0 ]
  python3 - "$A/requests.jsonl" <<'PY'
import json, sys
r = json.loads(open(sys.argv[1]).readline())
assert r["body"]["repositories"] == ["plain-repo"], r["body"]
PY
}

@test "a push_via_app project gets a git token: one repository, only contents:write" {
  run --separate-stderr "$TOK" fx-push git
  [ "$status" -eq 0 ]
  [ "$output" = "$FAKE_TOKEN" ]
  python3 - "$A/requests.jsonl" <<'PY'
import json, sys
r = json.loads(open(sys.argv[1]).readline())
assert r["body"]["repositories"] == ["push-repo"], r["body"]
assert r["body"]["permissions"] == {"contents": "write"}, r["body"]
PY
}

@test "an entry that is not a factory product (quoted true) with push_via_app never asks for workflows" {
  run --separate-stderr "$TOK" fx-push-factory-quoted git
  [ "$status" -eq 0 ]
  python3 - "$A/requests.jsonl" <<'PY'
import json, sys
r = json.loads(open(sys.argv[1]).readline())
assert r["body"]["permissions"] == {"contents": "write"}, r["body"]
PY
  run --separate-stderr "$TOK" fx-push-factory-quoted gh
  assert_clean_failure
  [ "$(nreq "$A")" -eq 1 ]
}

@test "in the real registry the home repository asks no workflows (git) and gets no gh; the product asks them on git only" {
  local conf copy
  conf="$(mkconf real_wf.conf "s#^REGISTRY_PATH=.*#REGISTRY_PATH=$REPO/config/projects.yaml#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" multi-agent-shogun gh
  assert_clean_failure
  [ "$(nreq "$A")" -eq 0 ]
  run --separate-stderr "$copy" multi-agent-shogun git
  [ "$status" -eq 0 ]
  run --separate-stderr "$copy" peak-sim git
  [ "$status" -eq 0 ]
  run --separate-stderr "$copy" peak-sim gh
  [ "$status" -eq 0 ]
  python3 - "$A/requests.jsonl" <<'PY'
import json, sys
got = [(r["body"]["repositories"], r["body"]["permissions"])
       for r in map(json.loads, open(sys.argv[1]))]
assert got == [
    (["multi-agent-shogun"], {"contents": "write"}),
    (["peak-sim"], {"contents": "write", "workflows": "write"}),
    (["peak-sim"], {"contents": "write", "issues": "write", "pull_requests": "write"}),
], got
PY
}

@test "a token that comes with administration or statuses is refused, for every kind of issue" {
  local m name args
  for m in adminpermissions statuspermissions; do
    name=administration
    [ "$m" = statuspermissions ] && name=statuses
    for args in "fx-ok git" "fx-ok gh" "fx-push git"; do
      echo "$m" > "$A/mode"
      # shellcheck disable=SC2086  # the two words are meant to split
      run --separate-stderr "$TOK" $args
      assert_clean_failure
      [[ "$stderr" == *"not requested ($name)"* ]]
    done
  done
}

@test "a push_via_app project never gets the gh profile, and nothing is called" {
  run --separate-stderr "$TOK" fx-push gh
  assert_clean_failure
  [[ "$stderr" == *"push_via_app: true allows only the git profile"* ]]
  [ "$(nreq "$A")" -eq 0 ]
}

@test "a project that is neither factory nor push_via_app gets no token for either profile" {
  local p profile
  for p in fx-off fx-unset fx-push-off fx-push-quoted fx-scan-only; do
    for profile in git gh; do
      run --separate-stderr "$TOK" "$p" "$profile"
      assert_clean_failure
      [[ "$stderr" == *"not a factory project"* ]]
    done
  done
  run --separate-stderr "$TOK" fx-push-ssh git
  assert_clean_failure
  [[ "$stderr" == *"no usable remote"* ]]
  [ "$(nreq "$A")" -eq 0 ]
}

@test "nested list items in the registry are not mistaken for projects" {
  run --separate-stderr "$TOK" fx-must-not-be-a-project git
  assert_clean_failure
  [[ "$stderr" == *"not in the registry"* ]]
  [ "$(nreq "$A")" -eq 0 ]
}

# --- the contract with callers outside the script ----------------------

@test "find_project returns two values, so the add-product guide's check prints OK <owner>/<repo>" {
  # run the python block exactly as the guide has it, against the fixture
  local block="$WORK/add_product_check.py"
  awk '/^PY$/ { on = 0 } on { print }
       /^python3 -I - scripts\/factory\/issue-token .*<<.PY.$/ { on = 1 }' \
    "$REPO/templates/factory-product/ADD-PRODUCT.md" > "$block"
  grep -q 'find_project(' "$block"
  run --separate-stderr python3 -I - "$SCRIPT" "$WORK/projects.yaml" fx-ok < "$block"
  [ "$status" -eq 0 ]
  [ "$output" = "OK fake-owner/fake-repo" ]
  [ -z "$stderr" ]
  run --separate-stderr python3 -I - "$SCRIPT" "$WORK/projects.yaml" fx-off < "$block"
  [ "$status" -ne 0 ]
  [[ "$stderr" == "NG "*"not a factory project"* ]]
  # and the pair itself, with and without a profile
  python3 -I - "$SCRIPT" "$WORK/projects.yaml" <<'PY'
import importlib.util, sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
loader = SourceFileLoader("issue_token", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("issue_token", loader))
loader.exec_module(m)
projects = m.load_registry(sys.argv[2])
for args in ((), ("git",), ("gh",)):
    got = m.find_project(projects, "fx-ok", *args)
    assert got == ("fake-owner", "fake-repo"), got
PY
  [ "$(nreq "$A")" -eq 0 ]
}

# --- refusals before any API call --------------------------------------

@test "a project that is not factory: true stops with a reason and calls nothing" {
  local p
  for p in fx-off fx-unset fx-quoted-true fx-yes; do
    run --separate-stderr "$TOK" "$p" git
    assert_clean_failure
    [[ "$stderr" == *"not a factory project"* ]]
  done
  [ "$(nreq "$A")" -eq 0 ]
}

@test "a project that is not in the registry stops with a reason and calls nothing" {
  run --separate-stderr "$TOK" no-such-project git
  assert_clean_failure
  [[ "$stderr" == *"not in the registry"* ]]
  [ "$(nreq "$A")" -eq 0 ]
}

@test "a duplicated registry id stops" {
  run --separate-stderr "$TOK" fx-dup git
  assert_clean_failure
  [[ "$stderr" == *"more than once"* ]]
  [ "$(nreq "$A")" -eq 0 ]
}

@test "an unusable remote (ssh, http, other host, missing) stops" {
  local p
  for p in fx-ssh fx-http fx-otherhost fx-noremote; do
    run --separate-stderr "$TOK" "$p" git
    assert_clean_failure
    [[ "$stderr" == *"no usable remote"* ]]
  done
  [ "$(nreq "$A")" -eq 0 ]
}

@test "an unknown profile stops, including ones that would widen the permissions" {
  local prof
  for prof in admin workflows administration all "" GIT; do
    run --separate-stderr "$TOK" fx-ok "$prof"
    assert_clean_failure
    [[ "$stderr" == *"unknown profile"* ]]
  done
  [ "$(nreq "$A")" -eq 0 ]
}

@test "wrong argument counts print usage and call nothing" {
  run --separate-stderr "$TOK"
  assert_clean_failure
  run --separate-stderr "$TOK" fx-ok
  assert_clean_failure
  run --separate-stderr "$TOK" fx-ok git extra
  assert_clean_failure
  [ "$(nreq "$A")" -eq 0 ]
}

@test "a malformed project id stops" {
  local id
  for id in "../etc/passwd" "a b" "-rf" "x;y" ""; do
    run --separate-stderr "$TOK" "$id" git
    assert_clean_failure
  done
  [ "$(nreq "$A")" -eq 0 ]
}

# --- API failures -------------------------------------------------------

@test "API failures and odd responses stop with a reason; nothing leaks" {
  local m
  for m in http500 http403 http200 badjson notoken wrongtype widepermissions otherrepo; do
    echo "$m" > "$A/mode"
    # gh: it does not ask for workflows, so widepermissions is wider here
    run --separate-stderr "$TOK" fx-ok gh
    assert_clean_failure
  done
}

@test "a new-style long installation token (~520 chars, ghs_<id>_<jwt>) is accepted whole" {
  echo longtoken > "$A/mode"
  run --separate-stderr "$TOK" fx-ok git
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ -z "$stderr" ]
  [[ "$output" == ghs_12345_*.*.* ]]
  [ "${#output}" -ge 500 ]
  [ "${#output}" -le 540 ]
  [ "$(nreq "$A")" -eq 1 ]
}

@test "a token that is not one clean line (space, newline, too short, huge) is refused" {
  local m
  for m in tokenspace tokennewline tokenshort tokenhuge; do
    echo "$m" > "$A/mode"
    run --separate-stderr "$TOK" fx-ok git
    assert_clean_failure
    [[ "$stderr" == *"no usable token"* ]]
  done
}

@test "the HTTP status is named in the reason" {
  echo http403 > "$A/mode"
  run --separate-stderr "$TOK" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"403"* ]]
  echo http200 > "$A/mode"
  run --separate-stderr "$TOK" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"expected 201"* ]]
}

@test "a token wider than requested (workflows, extra repository) is refused" {
  local args
  for args in "fx-ok gh" "fx-push git"; do
    echo widepermissions > "$A/mode"
    # shellcheck disable=SC2086  # the two words are meant to split
    run --separate-stderr "$TOK" $args
    assert_clean_failure
    [[ "$stderr" == *"not requested (workflows)"* ]]
  done
  echo otherrepo > "$A/mode"
  run --separate-stderr "$TOK" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"other than the requested one"* ]]
}

@test "a key that does not match the app is rejected by the API and reported" {
  local conf copy
  conf="$(mkconf badkey.conf "s#^KEY_PATH=.*#KEY_PATH=$WORK/evil.pem#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"401"* ]]
}

@test "an unreachable API stops with a reason" {
  local conf copy
  conf="$(mkconf down.conf "s#^API_BASE=.*#API_BASE=http://127.0.0.1:1#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"cannot reach"* ]]
}

# --- config problems ------------------------------------------------------

@test "a missing config file stops" {
  local copy
  copy="$(mkcopy "$WORK/does-not-exist.conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"config file"* ]]
}

@test "a config with a missing key stops, for every key" {
  local k conf copy
  for k in APP_ID INSTALLATION_ID KEY_PATH API_BASE REGISTRY_PATH; do
    conf="$(mkconf "no_$k.conf" "/^$k=/d")"
    copy="$(mkcopy "$conf")"
    run --separate-stderr "$copy" fx-ok git
    assert_clean_failure
    [[ "$stderr" == *"$k"* ]]
  done
  [ "$(nreq "$A")" -eq 0 ]
}

@test "a config that sets a key twice, or has a junk line, stops" {
  local conf copy
  conf="$WORK/dup.conf"
  { cat "$WORK/base.conf"; echo "APP_ID=999"; } > "$conf"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  conf="$WORK/junk.conf"
  { cat "$WORK/base.conf"; echo "this is junk"; } > "$conf"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
}

@test "plain http to a non-local host is refused (the JWT would travel in the clear)" {
  local conf copy
  conf="$(mkconf plain.conf "s#^API_BASE=.*#API_BASE=http://example.com#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"API_BASE"* ]]
}

@test "a missing, unreadable-as-key or relative key path stops" {
  local conf copy
  conf="$(mkconf nokey.conf "s#^KEY_PATH=.*#KEY_PATH=$WORK/missing.pem#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"private key"* ]]
  conf="$(mkconf notakey.conf "s#^KEY_PATH=.*#KEY_PATH=$WORK/notakey.pem#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"private key"* ]]
  conf="$(mkconf relkey.conf "s#^KEY_PATH=.*#KEY_PATH=key.pem#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [ "$(nreq "$A")" -eq 0 ]
}

@test "a missing registry stops" {
  local conf copy
  conf="$(mkconf noreg.conf "s#^REGISTRY_PATH=.*#REGISTRY_PATH=$WORK/missing.yaml#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"registry"* ]]
}

@test "the real config/projects.yaml parses (an unknown id is reported as such)" {
  local conf copy
  conf="$(mkconf real.conf "s#^REGISTRY_PATH=.*#REGISTRY_PATH=$REPO/config/projects.yaml#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" no-such-project-xyz git
  assert_clean_failure
  [[ "$stderr" == *"not in the registry"* ]]
}

# --- nothing secret on the way out ------------------------------------------

@test "neither the key nor the JWT nor the response body reaches stdout or stderr" {
  local m jwt
  for m in ok http500 http403 http200 badjson notoken wrongtype widepermissions otherrepo; do
    echo "$m" > "$A/mode"
    run --separate-stderr "$TOK" fx-ok gh
    jwt="$(cat "$A/last_jwt.txt")"
    [ -n "$jwt" ]
    [[ "$output$stderr" != *"$KEYLINE"* ]]
    [[ "$output$stderr" != *"$jwt"* ]]
    [[ "$output$stderr" != *"BEGIN"* ]]
    [[ "$output$stderr" != *"$MARKER"* ]]
    [[ "$output$stderr" != *"expires_at"* ]]
    [[ "$output$stderr" != *"Bearer"* ]]
    # the signature part of the JWT is not there either
    [[ "$output$stderr" != *"${jwt##*.}"* ]]
  done
}

@test "an unexpected internal error prints no traceback" {
  # a registry that is not UTF-8 is a handled failure; a directory as the
  # registry exercises the generic read error path
  local conf copy
  conf="$(mkconf dirreg.conf "s#^REGISTRY_PATH=.*#REGISTRY_PATH=$WORK#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" != *Traceback* ]]
  printf '\xff\xfe junk\n' > "$WORK/binary.yaml"
  conf="$(mkconf binreg.conf "s#^REGISTRY_PATH=.*#REGISTRY_PATH=$WORK/binary.yaml#")"
  copy="$(mkcopy "$conf")"
  run --separate-stderr "$copy" fx-ok git
  assert_clean_failure
  [[ "$stderr" == *"UTF-8"* ]]
}

# --- the caller cannot steer it -----------------------------------------------

@test "environment variables cannot change the key, the API, the registry or the config" {
  cd "$WORK/evilcwd"
  run --separate-stderr env \
    KEY_PATH="$WORK/evil.pem" ISSUE_TOKEN_KEY="$WORK/evil.pem" \
    API_BASE="http://127.0.0.1:$PORT_B" API_URL="http://127.0.0.1:$PORT_B" \
    GITHUB_API_URL="http://127.0.0.1:$PORT_B" GH_HOST="127.0.0.1:$PORT_B" \
    REGISTRY_PATH=/nonexistent ISSUE_TOKEN_CONF=/nonexistent CONF_PATH=/nonexistent \
    SHOGUN_FACTORY_CONF=/nonexistent APP_ID=999 INSTALLATION_ID=1 \
    http_proxy="http://127.0.0.1:$PORT_B" https_proxy="http://127.0.0.1:$PORT_B" \
    HTTP_PROXY="http://127.0.0.1:$PORT_B" HTTPS_PROXY="http://127.0.0.1:$PORT_B" \
    ALL_PROXY="http://127.0.0.1:$PORT_B" no_proxy="" \
    SSL_CERT_FILE=/nonexistent SSL_CERT_DIR=/nonexistent \
    PYTHONPATH="$WORK/evilpy" PYTHONSTARTUP="$WORK/evilpy/json.py" \
    PYTHONHOME=/nonexistent PYTHONUSERBASE=/nonexistent \
    OPENSSL_CONF=/nonexistent \
    "$TOK" fx-ok git
  [ "$status" -eq 0 ]
  [ "$output" = "$FAKE_TOKEN" ]
  [ -z "$stderr" ]
  [ "$(nreq "$A")" -eq 1 ]
  [ "$(nreq "$B")" -eq 0 ]
  python3 - "$A/requests.jsonl" <<'PY'
import json, sys
r = json.loads(open(sys.argv[1]).readline())
assert r["signature_ok"] is True            # signed with the configured key
assert str(r["claims"]["payload"]["iss"]) == "12345"
assert r["path"] == "/app/installations/67890/access_tokens"
PY
  # nothing was imported from the environment, the cwd or the script's directory
  [ ! -e "$WORK/pwned_pythonpath" ]
  [ ! -e "$WORK/pwned_cwd" ]
  [ ! -e "$WORK/pwned_scriptdir" ]
}

@test "arguments cannot change the key, the API or the registry" {
  run --separate-stderr "$TOK" fx-ok git --key "$WORK/evil.pem"
  assert_clean_failure
  run --separate-stderr "$TOK" --api "http://127.0.0.1:$PORT_B" fx-ok git
  assert_clean_failure
  run --separate-stderr "$TOK" "$WORK/evil.pem" git
  assert_clean_failure
  [ "$(nreq "$A")" -eq 0 ]
  [ "$(nreq "$B")" -eq 0 ]
}

# --- what the production file looks like ----------------------------------------

@test "production file: fixed config path, no environment access, isolated interpreter" {
  [ -x "$SCRIPT" ]
  [ "$(head -n1 "$SCRIPT")" = "#!/usr/bin/python3 -I" ]
  [ "$(grep -c '^CONF_PATH = "/etc/shogun-factory/issue-token.conf"$' "$SCRIPT")" -eq 1 ]
  [ "$(grep -c '^CONF_PATH = ' "$SCRIPT")" -eq 1 ]
  # the code (comments and docstrings aside) never imports os or an option
  # parser and never names environ/getenv; sys.argv is read in exactly one place
  run python3 - "$SCRIPT" <<'PY'
import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
bad_mods = {"os", "argparse", "getopt", "optparse", "shlex", "pwd"}
for n in ast.walk(tree):
    if isinstance(n, ast.Import):
        assert not ({a.name.split(".")[0] for a in n.names} & bad_mods), ast.dump(n)
    if isinstance(n, ast.ImportFrom):
        assert (n.module or "").split(".")[0] not in bad_mods, ast.dump(n)
    if isinstance(n, ast.Attribute):
        assert n.attr not in {"environ", "environb", "getenv", "putenv", "environ_get"}, n.attr
    if isinstance(n, ast.Name):
        assert n.id not in {"environ", "getenv"}, n.id
argv = [n for n in ast.walk(tree)
        if isinstance(n, ast.Attribute) and n.attr == "argv"]
assert len(argv) == 1, len(argv)
PY
  [ "$status" -eq 0 ]
  # no proxy from the environment (urllib would otherwise honour *_proxy)
  [ "$(grep -c 'ProxyHandler({})' "$SCRIPT")" -eq 1 ]
}

@test "the test copy differs from the production file in exactly one line" {
  run bash -c 'diff "$1" "$2" | grep -c "^<"' _ "$SCRIPT" "$TOK"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
  run bash -c 'diff "$1" "$2" | grep -c "^>"' _ "$SCRIPT" "$TOK"
  [ "$output" -eq 1 ]
}

@test "the fake key in use is a test key generated in this run, outside the repository" {
  [[ "$WORK" == "$BATS_FILE_TMPDIR/"* ]]
  [[ "$WORK" != "$REPO/"* ]]
  [ -s "$WORK/key.pem" ]
}
