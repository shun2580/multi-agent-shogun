#!/usr/bin/env bats
# Tests for scripts/factory/review-gh against a fake key and a fake GitHub API
# on 127.0.0.1. Nothing here touches a real key, the real API, the real word
# list or sudo. Work files live under .work/ (git-ignored).
#
# The production script has one fixed config path and no override. The tests use
# a COPY in which only the `CONF_PATH = ...` line is rewritten, with the leak
# gate copied next to it under the name it has when installed.
# Strings shaped like secrets are put together at run time, so that this file
# holds none.

bats_require_minimum_version 1.5.0

FAKE_TOKEN="fake-installation-token-7c1d0e9a4b"
MARKER="RESPONSE_BODY_MARKER_5b2e"
HEAD_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
HEAD_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
BASE_SHA="cccccccccccccccccccccccccccccccccccccccc"

setup_file() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  export REPO
  # REVIEW_GH_UNDER_TEST lets a mutant be tested to prove these tests bite
  SCRIPT="${REVIEW_GH_UNDER_TEST:-$REPO/scripts/factory/review-gh}"
  export SCRIPT
  mkdir -p "$REPO/.work/cmd389_review_gh"
  WORK="$(mktemp -d "$REPO/.work/cmd389_review_gh/run.XXXXXX")"
  export WORK
  export SRV="$WORK/srv"
  mkdir -p "$SRV" "$WORK/bin" "$WORK/evilpy" "$WORK/evilcwd"

  openssl genrsa -out "$WORK/key.pem" 2048 2>/dev/null
  openssl rsa -in "$WORK/key.pem" -pubout -out "$WORK/pub.pem" 2>/dev/null
  chmod 600 "$WORK/key.pem"
  KEYLINE="$(sed -n 2p "$WORK/key.pem")"
  export KEYLINE

  : > "$SRV/requests.jsonl"
  python3 "$BATS_TEST_DIRNAME/review_gh_fake_api.py" "$SRV" "$WORK/pub.pem" 12345 67890 \
    > "$SRV/server.log" 2>&1 < /dev/null 3>&- &
  disown
  local i
  for i in $(seq 100); do
    [ -s "$SRV/port" ] && break
    sleep 0.1
  done
  PORT="$(cat "$SRV/port")"
  export PORT

  cat > "$WORK/projects.yaml" <<'YAML'
projects:
  - id: fx-ok
    factory: true          # trailing comment
    remote: https://github.com/fake-owner/fake-repo.git
    app_login: "fake-writer[bot]"  # trailing comment
    default_branch: main  # trailing comment
  - id: fx-two
    factory: true
    remote: "https://github.com/fake-owner/second-repo"
    app_login: "fake-writer[bot]"
    default_branch: "trunk"
  - id: fx-nobranch
    factory: true
    remote: https://github.com/fake-owner/fake-repo.git
    app_login: "fake-writer[bot]"
  - id: fx-emptybranch
    factory: true
    remote: https://github.com/fake-owner/fake-repo.git
    app_login: "fake-writer[bot]"
    default_branch:
  - id: fx-oddbranch
    factory: true
    remote: https://github.com/fake-owner/fake-repo.git
    app_login: "fake-writer[bot]"
    default_branch: "main branch"
  - id: fx-off
    factory: false
    remote: https://github.com/fake-owner/off-repo.git
    app_login: "fake-writer[bot]"
  - id: fx-push
    push_via_app: true
    remote: https://github.com/fake-owner/push-repo.git
    app_login: "fake-writer[bot]"
  - id: fx-quoted
    factory: "true"
    remote: https://github.com/fake-owner/q-repo.git
    app_login: "fake-writer[bot]"
  - id: fx-ssh
    factory: true
    remote: git@github.com:fake-owner/ssh-repo.git
    app_login: "fake-writer[bot]"
  - id: fx-nologin
    factory: true
    remote: https://github.com/fake-owner/nologin-repo.git
  - id: fx-dup
    factory: true
    remote: https://github.com/fake-owner/dup1.git
    app_login: "fake-writer[bot]"
  - id: fx-dup
    factory: true
    remote: https://github.com/fake-owner/dup2.git
    app_login: "fake-writer[bot]"
YAML

  printf '# fake list, for this test only\nzzfakeword\nre:^zzanchor[0-9]+$\n' > "$WORK/words.txt"

  sed "s#^CONF_PATH = .*#CONF_PATH = \"$WORK/live.conf\"#" "$SCRIPT" > "$WORK/bin/review-gh"
  chmod 755 "$WORK/bin/review-gh"
  cp "$REPO/scripts/githooks/common/leak_gate.py" "$WORK/bin/review_leak_gate.py"
  export GH="$WORK/bin/review-gh"

  # modules that would run if picked up from the environment or the cwd
  printf 'open(%s, "w").close()\n' "\"$WORK/pwned_pythonpath\"" > "$WORK/evilpy/json.py"
  printf 'open(%s, "w").close()\n' "\"$WORK/pwned_cwd\"" > "$WORK/evilcwd/base64.py"
}

teardown_file() {
  touch "$SRV/stop"
}

setup() {
  T="$(mktemp -d "$WORK/t.XXXXXX")"
  export T
  export STATE="$T/state"
  mkdir -m 700 "$STATE"
  : > "$SRV/requests.jsonl"
  : > "$SRV/mode"
  rm -f "$SRV/last_jwt.txt"
  write_conf
  reset_world
}

# --- helpers ----------------------------------------------------------

write_conf() {
  cat > "$WORK/live.conf" <<EOF
# fixture config
APP_ID=12345
INSTALLATION_ID=67890
KEY_PATH=$WORK/key.pem
API_BASE=http://127.0.0.1:$PORT
REGISTRY_PATH=$WORK/projects.yaml
LEAK_WORDS_PATH=$WORK/words.txt
LEAK_IDENTITIES=zzarmyuser,zzarmyhost
STATE_DIR=$STATE
READ_PATHS=docs/review-checklist.md
POSTS_PER_HEAD=2
POSTS_PER_DAY=20
JOB_TTL_SEC=2400
EOF
}

# $1 = key, $2 = value
set_conf() { sed -i "s#^$1=.*#$1=$2#" "$WORK/live.conf"; }

reset_world() {
  python3 - "$SRV/world.json" "$HEAD_A" "$BASE_SHA" <<'PY'
import json, sys
path, head, base = sys.argv[1:4]
def pull(n, repo="fake-owner/fake-repo", into="main"):
    return {"number": n, "state": "open", "draft": False, "merged": False,
            "title": "feat: add a thing %d" % n, "body": "the body of %d" % n,
            "changed_files": 2, "additions": 10, "deletions": 3,
            "user": {"login": "fake-writer[bot]", "type": "Bot"},
            "head": {"sha": head, "ref": "ctr-10-thing-%d" % n, "repo": {"full_name": repo}},
            "base": {"sha": base, "ref": into, "repo": {"full_name": repo}}}
world = {
    "pulls": {"12": pull(12), "13": pull(13), "14": pull(14, "fake-owner/second-repo", "trunk")},
    "issues": {"10": {"number": 10, "title": "contract", "body": "do the thing", "state": "open"},
               "12": {"number": 12, "title": "a pr", "body": "", "state": "open", "pull_request": {}}},
    "comments": {"10": [{"user": {"login": "someone"}, "created_at": "2026-01-01T00:00:00Z", "body": "first"},
                        {"user": {"login": "other"}, "created_at": "2026-01-02T00:00:00Z", "body": "second"}]},
    "files": {"docs/review-checklist.md": {base: "# checklist of the base\n", head: "# checklist of the head\n"}},
    "events": {n: [{"event": "labeled"}, {"event": "assigned"}, {"event": "head_ref_force_pushed"}]
                  for n in ("12", "13", "14")},
    "diff": "diff --git a/x b/x\n+line\n",
}
json.dump(world, open(path, "w"))
PY
}

# change the fake GitHub: $1 = python statements on `w`
world() {
  python3 - "$SRV/world.json" "$1" <<'PY'
import json, sys
w = json.load(open(sys.argv[1]))
exec(sys.argv[2])
json.dump(w, open(sys.argv[1], "w"))
PY
}

# run review-gh with the file $1 as standard input
gh_file() {
  run --separate-stderr bash -c '"$1" < "$2"' _ "$GH" "$1"
}

# run review-gh with one request line
gh() {
  printf '%s\n' "$1" > "$T/request.json"
  gh_file "$T/request.json"
}

# build a request: pairs of name value; a value starting with '=' is raw JSON
req() {
  python3 - "$@" <<'PY'
import json, sys
a = sys.argv[1:]
print(json.dumps({k: (json.loads(v[1:]) if v.startswith("=") else v) for k, v in zip(a[::2], a[1::2])}))
PY
}

# evaluate a python expression on the answer `a` (long answers go through a file)
answer() {
  printf '%s' "$output" > "$T/answer.json"
  python3 -c 'import json,sys; a=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$T/answer.json" "$1"
}

# the expression $1 on the answer must be true
check() {
  [ "$(answer "bool($1)")" = True ] || { echo "not true: $1 -- ${output:0:600}"; return 1; }
}

# $1 = error code, $2 = exit status (default 1)
refused() {
  [ "$status" -eq "${2:-1}" ] || { echo "status $status: ${output:0:600}"; return 1; }
  [ -z "$stderr" ]
  [ "${#lines[@]}" -eq 1 ]
  check "a['ok'] is False and a['error'] == '$1' and sorted(a) == ['error','message','ok']"
  [[ "$output" != *"$MARKER"* ]]
  [[ "$output" != *"$FAKE_TOKEN"* ]]
  [[ "$output" != *"$WORK/key.pem"* ]]
}

succeeded() {
  [ "$status" -eq 0 ] || { echo "status $status: ${output:0:600} $stderr"; return 1; }
  [ -z "$stderr" ]
  [ "${#lines[@]}" -eq 1 ]
  check "a['ok'] is True and sorted(a) == ['data','ok']"
  [[ "$output" != *"$FAKE_TOKEN"* ]]
}

# open a job and set TICKET: $1 = project, $2 = pr, $3 = issue
begin() {
  gh "$(req op begin project "${1:-fx-ok}" pr "=${2:-12}" issue "=${3:-10}" round =1)"
  succeeded
  TICKET="$(answer "a['data']['ticket']")"
}

end_job() {
  gh "$(req op end ticket "${1:-$TICKET}")"
}

# post with the current TICKET: $1 = verdict, $2 = comment, $3 = reason (optional)
post() {
  if [ "$#" -ge 3 ]; then
    gh "$(req op post ticket "$TICKET" verdict "$1" comment "$2" reason "$3")"
  else
    gh "$(req op post ticket "$TICKET" verdict "$1" comment "$2")"
  fi
}

nreq() { echo $(( $(wc -l < "$SRV/requests.jsonl") )); }

# python expression on the list `r` of requests the fake API saw
seen() {
  python3 - "$SRV/requests.jsonl" "$1" <<'PY'
import json, sys
r = [json.loads(line) for line in open(sys.argv[1])]
writes = [x for x in r if x["method"] == "POST" and x["path"].startswith("/repos/")]
tokens = [x for x in r if x["path"].startswith("/app/")]
ok = eval(sys.argv[2])
if not ok:
    print("not true:", sys.argv[2], json.dumps(r, indent=1))
    sys.exit(1)
PY
}

no_writes() { seen "not writes"; }

counts() { python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$STATE/counts.json" "$1"; }

# --- the request --------------------------------------------------------

@test "any argument is refused, and nothing is called" {
  run --separate-stderr bash -c 'echo "{\"op\":\"end\",\"ticket\":\"x\"}" | "$1" begin' _ "$GH"
  refused bad_request 2
  run --separate-stderr bash -c 'echo "{}" | "$1" --config /tmp/x' _ "$GH"
  refused bad_request 2
  [ "$(nreq)" -eq 0 ]
}

@test "a request that is not one line holding one JSON object is bad_request, exit 2" {
  local bad
  for bad in '' 'not json' '[1]' '"op"' '{"op":"end"' '{}' '{"op":"nope"}' '{"op":1}' \
             '{"op":"end","ticket":"a","ticket":"b"}' '{"op":"end","ticket":5}' '{"op":"end"}'; do
    gh "$bad"
    refused bad_request 2
  done
  printf '{"op":"end",\n"ticket":"a"}\n' > "$T/two.json"
  gh_file "$T/two.json"
  refused bad_request 2
  printf '{"op":"end","ticket":"a"}\n{"op":"end","ticket":"a"}\n' > "$T/two.json"
  gh_file "$T/two.json"
  refused bad_request 2
  printf '\xff\xfe\n' > "$T/bin.json"
  gh_file "$T/bin.json"
  refused bad_request 2
  python3 -c 'print("{\"op\":\"end\",\"ticket\":\"" + "a" * (1 << 20) + "\"}")' > "$T/big.json"
  gh_file "$T/big.json"
  refused bad_request 2
  [[ "$output" == *"1 MiB"* ]]
  [ "$(nreq)" -eq 0 ]
}

@test "begin checks the name and the type of every field before anything else" {
  local f
  for f in 'project "=1"' 'project "UPPER"' 'project "../x"' 'project "-x"' 'project ""' \
           'pr "=0"' 'pr "=1000000000"' 'pr "12"' 'pr "=true"' 'pr "=12.0"' \
           'issue "=0"' 'issue "=-1"' 'round "=0"' 'round "=100"' 'round "1"'; do
    eval "set -- $f"
    gh "$(req op begin project fx-ok pr =12 issue =10 round =1 "$1" "$2")"
    refused bad_request 2
  done
  gh "$(req op begin project fx-ok pr =12 issue =10)"
  refused bad_request 2
  gh "$(req op begin project fx-ok pr =12 issue =10 round =1 extra x)"
  refused bad_request 2
  [ "$(nreq)" -eq 0 ]
}

@test "an op that works with a ticket takes no project, pull request or issue number" {
  begin
  : > "$SRV/requests.jsonl"
  local op f
  for op in end read_pull read_diff read_file read_issue post; do
    for f in project pr issue repo head_sha; do
      gh "$(req op "$op" ticket "$TICKET" path docs/review-checklist.md verdict pass comment ok "$f" =13)"
      refused bad_request 2
    done
  done
  [ "$(nreq)" -eq 0 ]
}

# --- begin ----------------------------------------------------------------

@test "begin opens a job: a 64-hex ticket, a 0600 job file with the facts of the pull request" {
  begin
  check "sorted(a['data']) == ['expires_at','head_sha','ticket']"
  check "a['data']['head_sha'] == '$HEAD_A' and a['data']['expires_at'].endswith('+09:00')"
  [[ "$TICKET" =~ ^[0-9a-f]{64}$ ]]
  [ "$(stat -c %a "$STATE/jobs/$TICKET.json")" = 600 ]
  [ "$(stat -c %a "$STATE/jobs")" = 700 ]
  python3 - "$STATE/jobs/$TICKET.json" "$HEAD_A" "$BASE_SHA" <<'PY'
import datetime, json, sys
j = json.load(open(sys.argv[1]))
assert sorted(j) == ["base_sha","expires_at","head_sha","issue","posted","pr","project","round"], j
assert (j["project"], j["pr"], j["issue"], j["round"], j["posted"]) == ("fx-ok", 12, 10, 1, False)
assert j["head_sha"] == sys.argv[2] and j["base_sha"] == sys.argv[3]
left = datetime.datetime.fromisoformat(j["expires_at"]) - datetime.datetime.now(datetime.timezone.utc)
assert 2300 < left.total_seconds() <= 2400, left
PY
  no_writes
}

@test "begin asks for one repository and only pull_requests: read, with a signed JWT" {
  begin
  seen "[t['body'] for t in tokens] == [{'repositories': ['fake-repo'], 'permissions': {'pull_requests': 'read'}}]"
  seen "tokens[0]['path'] == '/app/installations/67890/access_tokens' and tokens[0]['auth'] == 'jwt'"
}

# make the pull request 12 one of dependabot, on a branch name of its own shape
as_dependabot() {
  world 'p = w["pulls"]["12"]; p["user"] = {"login": "dependabot[bot]", "type": "Bot"}; p["head"]["ref"] = "dependabot/composer/vendor/name-1.2.3"'
}

@test "begin accepts a pull request of dependabot into the default branch, whatever its branch is called, and it posts" {
  as_dependabot
  begin
  post pass ok
  succeeded
}

# begin on pull request 12 / issue 10 is refused as pr_state and leaves no job
begin_pr_state() {
  gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
  refused pr_state || { echo "change: $1"; return 1; }
  [ -z "$(ls -A "$STATE/jobs" 2>/dev/null)" ]
}

@test "begin accepts the writer's pull request whose branch ctr-<N>-<name> names the contract issue" {
  local ref
  for ref in ctr-10-x ctr-10-add-a-thing-2 ctr-10-11-x; do
    reset_world
    world "w['pulls']['12']['head']['ref'] = '$ref'"
    begin
    end_job
    succeeded
  done
}

@test "begin refuses the writer's pull request whose branch names another contract issue" {
  local ref
  for ref in ctr-11-x ctr-9-x ctr-1-x ctr-100-x ctr-1-0-x; do
    reset_world
    world "w['pulls']['12']['head']['ref'] = '$ref'"
    : > "$SRV/requests.jsonl"
    begin_pr_state "$ref"
    [[ "$output" == *"another contract issue"* ]]
    # refused on the pull request alone: the contract issue is not even read
    seen "not [x for x in r if '/issues/' in x['path']]"
    no_writes
  done
}

@test "begin refuses the writer's pull request on a branch that is not ctr-<N>-<name>" {
  local ref
  for ref in '"main"' '"feature/x"' '"ctr-10"' '"ctr-10-"' '"ctr10-x"' '"ctr-10x-y"' '"CTR-10-x"' \
             '"ctr--10-x"' '"ctr-010-x"' '"ctr-0-x"' '"xctr-10-x"' '"x/ctr-10-x"' '" ctr-10-x"' \
             '"ctr-１０-x"' '"ctr-1000000000-x"' '"dependabot/composer/x"' '""' 'None' '10'; do
    reset_world
    world "w['pulls']['12']['head']['ref'] = $ref"
    begin_pr_state "$ref"
    [[ "$output" == *"not a contract branch"* ]]
  done
  reset_world
  world 'del w["pulls"]["12"]["head"]["ref"]'
  begin_pr_state "no head ref"
  [[ "$output" == *"not a contract branch"* ]]
  no_writes
}

@test "begin refuses a pull request whose base is not the default branch, of the writer or of dependabot" {
  local who ref
  for who in writer dependabot; do
    for ref in develop ctr-9-x Main refs/heads/main "main " mai mainx trunk; do
      reset_world
      [ "$who" = writer ] || as_dependabot
      world "w['pulls']['12']['base']['ref'] = '$ref'"
      begin_pr_state "$who $ref"
      [[ "$output" == *"not the default branch"* ]]
    done
  done
  no_writes
}

@test "begin refuses a pull request whose base branch cannot be read" {
  local who change
  for who in writer dependabot; do
    for change in 'del b["ref"]' 'b["ref"]=None' 'b["ref"]=""' 'b["ref"]=5' 'b["ref"]=["main"]'; do
      reset_world
      [ "$who" = writer ] || as_dependabot
      world "b = w['pulls']['12']['base']; $change"
      begin_pr_state "$who $change"
      [[ "$output" == *"not the default branch"* ]]
    done
  done
  no_writes
}

@test "begin takes the default branch of each product from the registry, not a fixed name" {
  begin fx-two 14                 # its default branch is trunk
  end_job
  succeeded
  world 'w["pulls"]["14"]["base"]["ref"] = "main"'
  gh "$(req op begin project fx-two pr =14 issue =10 round =1)"
  refused pr_state
}

@test "begin refuses a product without a usable default_branch in the registry, and calls nothing" {
  local p
  for p in fx-nobranch fx-emptybranch fx-oddbranch; do
    gh "$(req op begin project "$p" pr =12 issue =10 round =1)"
    refused not_allowed
    [[ "$output" == *"default_branch"* ]]
  done
  [ "$(nreq)" -eq 0 ]
}

# set the issue events of pull request 12: $1 = python expression
set_events() { world "w['events']['12'] = $1"; }

# the pages of the issue events that were asked for, as a python expression on `r`
PAGES="[x['query'] for x in r if x['path'].endswith('/issues/12/events')]"

# $1 = number of pages: pages 1 to $1 were read, each once
read_pages() {
  seen "$PAGES == ['per_page=100&page=%d' % n for n in range(1, $1 + 1)]"
}

@test "begin reads the issue events of the pull request, with the read-only token, and not the timeline" {
  begin
  read_pages 1
  seen "[x['auth'] for x in r if x['path'].endswith('/events')] == ['token']"
  seen "not [x for x in r if x['path'].endswith('/timeline')]"
  seen "len(tokens) == 1 and tokens[0]['body']['permissions'] == {'pull_requests': 'read'}"
}

@test "begin refuses a pull request whose base was ever changed, although it is the default branch now" {
  local who name
  for who in writer dependabot; do
    for name in base_ref_changed automatic_base_change_succeeded automatic_base_change_failed; do
      reset_world
      [ "$who" = writer ] || as_dependabot
      set_events "[{'event': 'labeled'}, {'event': '$name'}, {'event': 'assigned'}]"
      begin_pr_state "$who $name"
      [[ "$output" == *"has been changed"* ]]
    done
  done
  no_writes
}

@test "begin reads every page of a long list of events and finds a base change on a later one" {
  set_events "[{'event': 'labeled'}] * 120 + [{'event': 'base_ref_changed'}] + [{'event': 'labeled'}] * 29"
  : > "$SRV/requests.jsonl"
  begin_pr_state "second page"
  [[ "$output" == *"has been changed"* ]]
  read_pages 2
  reset_world
  set_events "[{'event': 'labeled'}] * 250"
  : > "$SRV/requests.jsonl"
  begin
  read_pages 3
  end_job
  # a page that is exactly full may have a next one
  set_events "[{'event': 'labeled'}] * 100"
  : > "$SRV/requests.jsonl"
  begin
  read_pages 2
  end_job
  set_events "[{'event': 'labeled'}] * 999"
  : > "$SRV/requests.jsonl"
  begin
  read_pages 10
}

@test "begin follows the Link header to the next page, even after a short page" {
  world "w['events_page_size'] = 2"
  set_events "[{'event': 'labeled'}] * 4 + [{'event': 'automatic_base_change_succeeded'}]"
  : > "$SRV/requests.jsonl"
  begin_pr_state "third short page"
  [[ "$output" == *"has been changed"* ]]
  read_pages 3
  set_events "[{'event': 'labeled'}] * 5"
  : > "$SRV/requests.jsonl"
  begin
  read_pages 3
}

@test "begin refuses a list of events that does not end within 10 pages" {
  local m
  for m in events_endless_full events_endless_link; do
    echo "$m" > "$SRV/mode"
    : > "$SRV/requests.jsonl"
    begin_pr_state "$m"
    [[ "$output" == *"too many"* ]]
    read_pages 10
  done
  : > "$SRV/mode"
  set_events "[{'event': 'labeled'}] * 1000"
  begin_pr_state "1000 events"
  [[ "$output" == *"too many"* ]]
  no_writes
}

# begin on pull request 12 is refused as github_error and leaves no job
begin_unreadable() {
  gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
  refused github_error || { echo "change: $1"; return 1; }
  [ -z "$(ls -A "$STATE/jobs" 2>/dev/null)" ]
}

@test "begin refuses a list of events that cannot be read or understood" {
  local m shape
  for m in events500 events403 events_not_json; do
    echo "$m" > "$SRV/mode"
    begin_unreadable "$m"
  done
  : > "$SRV/mode"
  for shape in "{}" "'x'" "None" "[{}]" "['base_ref_changed']" "[None]" "[{'event': None}]" \
               "[{'event': ''}]" "[{'event': ['base_ref_changed']}]" \
               "[{'event': 'labeled'}] * 100 + [{}]"; do
    reset_world
    set_events "$shape"
    begin_unreadable "$shape"
  done
  reset_world
  world "del w['events']['12']"
  begin_unreadable "no events"
  no_writes
}

@test "begin reads the events without a token if the App may not read them, and judges them the same" {
  echo events_token403 > "$SRV/mode"
  begin
  seen "[x['auth'] for x in r if x['path'].endswith('/events')] == ['token', 'none']"
  end_job
  set_events "[{'event': 'base_ref_changed'}]"
  begin_pr_state "without a token"
  [[ "$output" == *"has been changed"* ]]
}

@test "begin refuses a product that is not a factory product, and calls nothing" {
  local p
  for p in no-such fx-off fx-push fx-quoted fx-ssh fx-nologin fx-dup; do
    gh "$(req op begin project "$p" pr =12 issue =10 round =1)"
    refused not_allowed
  done
  [ "$(nreq)" -eq 0 ]
}

@test "begin refuses a pull request that is closed, merged, from a fork or by another author" {
  local change
  for change in 'p["state"]="closed"' 'p["merged"]=True' 'del p["merged"]' \
                'p["head"]["repo"]={"full_name":"someone/fake-repo"}' 'p["head"]["repo"]=None' \
                'p["base"]["repo"]={"full_name":"fake-owner/elsewhere"}' \
                'p["user"]={"login":"a-person","type":"User"}' \
                'p["user"]={"login":"other-app[bot]","type":"Bot"}' \
                'p["user"]={"login":"fake-writer[bot]","type":"User"}' 'p["user"]=None'; do
    reset_world
    world "p = w['pulls']['12']; $change"
    gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
    refused pr_state
  done
  no_writes
  [ -z "$(ls -A "$STATE/jobs" 2>/dev/null)" ]
}

@test "begin refuses a contract issue that does not exist or is a pull request" {
  world 'w["pulls"]["12"]["head"]["ref"] = "ctr-999-x"; w["pulls"]["13"]["head"]["ref"] = "ctr-12-x"'
  gh "$(req op begin project fx-ok pr =12 issue =999 round =1)"
  refused not_allowed
  [[ "$output" == *"does not exist"* ]]
  gh "$(req op begin project fx-ok pr =13 issue =12 round =1)"
  refused not_allowed
  [[ "$output" == *"is not an issue"* ]]
  [ -z "$(ls -A "$STATE/jobs")" ]
}

@test "begin: a pull request GitHub does not have, or a failing GitHub, is github_error" {
  gh "$(req op begin project fx-ok pr =999 issue =10 round =1)"
  refused github_error
  echo issues500 > "$SRV/mode"
  gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
  refused github_error
  [[ "$output" == *"500"* ]]
}

@test "begin reads the contract issue without a token if the App may not read it" {
  local m
  for m in issues_token403 issues_token404; do
    : > "$SRV/requests.jsonl"
    echo "$m" > "$SRV/mode"
    begin
    seen "[x['auth'] for x in r if x['path'].endswith('/issues/10')] == ['token', 'none']"
    end_job
    succeeded
  done
}

@test "one pull request has one open job; end or expiry frees it" {
  begin
  local first="$TICKET"
  gh "$(req op begin project fx-ok pr =12 issue =10 round =2)"
  refused not_allowed
  begin fx-ok 13            # another pull request is free
  begin fx-two 14           # another product is free
  end_job "$first"
  succeeded
  begin fx-ok 12
  # an expired job no longer blocks, and is dropped
  sed -i 's/"expires_at": "[^"]*"/"expires_at": "2020-01-01T00:00:00+09:00"/' "$STATE/jobs/$TICKET.json"
  local old="$TICKET"
  begin fx-ok 12
  [ ! -e "$STATE/jobs/$old.json" ]
}

# --- end and the ticket ---------------------------------------------------

@test "end closes the job once; after that the ticket is dead" {
  begin
  end_job
  succeeded
  check "a['data'] == {'closed': True}"
  [ ! -e "$STATE/jobs/$TICKET.json" ]
  end_job
  refused bad_ticket
}

@test "end may close an expired job" {
  begin
  sed -i 's/"expires_at": "[^"]*"/"expires_at": "2020-01-01T00:00:00+09:00"/' "$STATE/jobs/$TICKET.json"
  end_job
  succeeded
}

# every op that needs a living ticket must answer bad_ticket and call nothing
all_ticket_ops_refused() {
  : > "$SRV/requests.jsonl"
  local op
  for op in read_pull read_diff read_issue; do
    gh "$(req op "$op" ticket "$1")"
    refused bad_ticket
  done
  gh "$(req op read_file ticket "$1" path docs/review-checklist.md)"
  refused bad_ticket
  gh "$(req op post ticket "$1" verdict pass comment fine)"
  refused bad_ticket
  [ "$(nreq)" -eq 0 ]
}

@test "an unknown or malformed ticket opens nothing (no path reaches out of the job box)" {
  begin
  printf '{}' > "$STATE/outside.json"
  local bad
  for bad in "$(printf 'd%.0s' $(seq 64))" abc "" "../outside" "../../key" "${TICKET^^}" "$TICKET " "$TICKET.json"; do
    all_ticket_ops_refused "$bad"
    end_job "${bad:-x}"
    refused bad_ticket
  done
  [ -f "$STATE/outside.json" ]
}

@test "an ended ticket is dead for every op" {
  begin
  end_job
  succeeded
  all_ticket_ops_refused "$TICKET"
}

@test "an expired ticket is dead for every op (JOB_TTL_SEC)" {
  set_conf JOB_TTL_SEC 1
  begin
  sleep 2
  all_ticket_ops_refused "$TICKET"
  [[ "$output" == *"expired"* ]]
}

@test "a damaged job file stops" {
  begin
  echo '{"project":"fx-ok"}' > "$STATE/jobs/$TICKET.json"
  gh "$(req op read_pull ticket "$TICKET")"
  refused internal
}

# --- the reading ops --------------------------------------------------------

@test "read_pull returns the listed fields, with a read-only token" {
  begin
  : > "$SRV/requests.jsonl"
  gh "$(req op read_pull ticket "$TICKET")"
  succeeded
  check "sorted(a['data']) == sorted(['number','state','draft','merged','author','base_sha','head_sha','title','body','changed_files','additions','deletions','truncated'])"
  check "a['data']['number'] == 12 and a['data']['author'] == 'fake-writer[bot]' and a['data']['body'] == 'the body of 12'"
  check "a['data']['head_sha'] == '$HEAD_A' and a['data']['base_sha'] == '$BASE_SHA' and a['data']['truncated'] is False"
  seen "[t['body']['permissions'] for t in tokens] == [{'pull_requests': 'read'}]"
  no_writes
}

@test "read_pull cuts the body at 64 KiB on a character boundary and says so" {
  begin
  world 'w["pulls"]["12"]["body"] = "a" + "é" * 40000'
  gh "$(req op read_pull ticket "$TICKET")"
  succeeded
  check "a['data']['truncated'] is True and len(a['data']['body'].encode()) == 65535 and a['data']['body'].endswith('é')"
}

@test "read_diff returns the diff of the job's head; a long one is cut at 1 MiB" {
  begin
  gh "$(req op read_diff ticket "$TICKET")"
  succeeded
  check "a['data'] == {'head_sha': '$HEAD_A', 'diff': 'diff --git a/x b/x\n+line\n', 'truncated': False}"
  seen "'application/vnd.github.diff' in [x['accept'] for x in r]"
  world 'w["diff"] = "x" * ((1 << 20) + 500)'
  gh "$(req op read_diff ticket "$TICKET")"
  succeeded
  check "a['data']['truncated'] is True and len(a['data']['diff']) == (1 << 20)"
}

@test "read_diff refuses when the head has moved, before or while the diff is read" {
  begin
  echo move_after_diff > "$SRV/mode"
  gh "$(req op read_diff ticket "$TICKET")"
  refused head_moved
  : > "$SRV/mode"
  : > "$SRV/requests.jsonl"
  gh "$(req op read_diff ticket "$TICKET")"
  refused head_moved
  seen "'application/vnd.github.diff' not in [x['accept'] for x in r]"
}

@test "read_diff refuses when the base branch is changed, before or while the diff is read" {
  begin
  echo rebase_after_diff > "$SRV/mode"
  gh "$(req op read_diff ticket "$TICKET")"
  refused pr_state
  : > "$SRV/mode"
  : > "$SRV/requests.jsonl"
  gh "$(req op read_diff ticket "$TICKET")"
  refused pr_state
  seen "'application/vnd.github.diff' not in [x['accept'] for x in r]"
  reset_world
  world 'del w["pulls"]["12"]["base"]["ref"]'
  gh "$(req op read_diff ticket "$TICKET")"
  refused pr_state
  reset_world
  gh "$(req op read_diff ticket "$TICKET")"
  succeeded
  no_writes
}

@test "read_file gives a listed path at the base of the job, never the head's version" {
  begin
  : > "$SRV/requests.jsonl"
  gh "$(req op read_file ticket "$TICKET" path docs/review-checklist.md)"
  succeeded
  check "a['data'] == {'path': 'docs/review-checklist.md', 'ref': '$BASE_SHA', 'content': '# checklist of the base\n', 'truncated': False}"
  seen "[x['query'] for x in r if '/contents/' in x['path']] == ['ref=$BASE_SHA']"
}

@test "read_file reads any plain relative path at the base of the job, not only READ_PATHS" {
  begin
  world 'for p in ("README.md", "src/Model/Gap.php", "docs/output-schema.md", ".github/workflows/ci.yml", "a..b/...x", "notes/観点 表.md"): w["files"][p] = {"'"$BASE_SHA"'": "base of " + p, "'"$HEAD_A"'": "head of " + p}'
  local p
  for p in README.md src/Model/Gap.php docs/output-schema.md .github/workflows/ci.yml a..b/...x "notes/観点 表.md"; do
    : > "$SRV/requests.jsonl"
    gh "$(req op read_file ticket "$TICKET" path "$p")"
    succeeded
    check "a['data'] == {'path': '$p', 'ref': '$BASE_SHA', 'content': 'base of $p', 'truncated': False}"
    seen "[(x['path'], x['query']) for x in r if '/contents/' in x['path']] == [('/repos/fake-owner/fake-repo/contents/$p', 'ref=$BASE_SHA')]"
    seen "[t['body']['permissions'] for t in tokens] == [{'pull_requests': 'read'}]"
    no_writes
  done
}

@test "read_file: ?, # and % in a path stay part of the file name and cannot change the ref" {
  begin
  local p
  for p in "docs/review-checklist.md?ref=main" "docs/review-checklist.md#x" "%2e%2e/%2e%2e/pulls"; do
    : > "$SRV/requests.jsonl"
    gh "$(req op read_file ticket "$TICKET" path "$p")"
    refused github_error
    seen "[(x['path'], x['query']) for x in r if '/contents/' in x['path']][0] == ('/repos/fake-owner/fake-repo/contents/$p', 'ref=$BASE_SHA')"
    seen "{x['query'] for x in r if '/contents/' in x['path']} == {'ref=$BASE_SHA'}"
  done
}

# read_file with each argument (a path as raw JSON) is not_allowed, and nothing is called
refused_paths() {
  begin
  : > "$SRV/requests.jsonl"
  local p
  for p in "$@"; do
    gh "$(req op read_file ticket "$TICKET" path "=$p")"
    refused not_allowed || { echo "path: $p"; return 1; }
  done
  [ "$(nreq)" -eq 0 ]
}

@test "read_file refuses an empty path, and calls nothing" {
  refused_paths '""'
}

@test "read_file refuses a '..' part, and calls nothing" {
  refused_paths '".."' '"../x"' '"docs/.."' '"docs/../docs/review-checklist.md"' '"a/../../../pulls/12"'
}

@test "read_file refuses a '.' part, and calls nothing" {
  refused_paths '"."' '"./docs/review-checklist.md"' '"a/./b"' '"docs/."'
}

@test "read_file refuses a leading '/', and calls nothing" {
  refused_paths '"/"' '"/docs/review-checklist.md"' '"//etc/passwd"'
}

@test "read_file refuses an empty part inside or at the end, and calls nothing" {
  refused_paths '"a//b"' '"docs/"'
}

@test "read_file refuses a backslash, and calls nothing" {
  refused_paths '"a\\b"' '"..\\x"' '"\\docs"'
}

@test "read_file refuses control characters, and calls nothing" {
  refused_paths '"a\nb"' '"a\rb"' '"a\tb"' '"a\u001bb"' '"a\u007fb"' '"a\u0085b"' '"a b"' \
                '"docs/review-checklist.md\n"' '"a\ud800b"'
}

@test "read_file refuses NUL, and calls nothing" {
  refused_paths '"a\u0000b"' '"docs/review-checklist.md\u0000"' '"\u0000"'
}

@test "read_file: a path that is not a string is bad_request; a dead ticket reads no path" {
  begin
  : > "$SRV/requests.jsonl"
  gh "$(req op read_file ticket "$TICKET" path =3)"
  refused bad_request 2
  gh "$(req op read_file ticket "$(printf '%064d' 0)" path README.md)"
  refused bad_ticket
  [ "$(nreq)" -eq 0 ]
}

@test "read_file reads without a token if the App may not read contents; a missing file is github_error" {
  begin
  : > "$SRV/requests.jsonl"
  echo contents_token403 > "$SRV/mode"
  gh "$(req op read_file ticket "$TICKET" path docs/review-checklist.md)"
  succeeded
  seen "[x['auth'] for x in r if '/contents/' in x['path']] == ['token', 'none']"
  : > "$SRV/mode"
  world 'w["files"] = {}'
  gh "$(req op read_file ticket "$TICKET" path docs/review-checklist.md)"
  refused github_error
  [[ "$output" == *"404"* ]]
}

@test "read_issue returns the contract issue and at most 50 comments, oldest first, each cut at 64 KiB" {
  begin
  world 'w["issues"]["10"]["body"] = "b" * 70000; w["comments"]["10"] = [{"user": {"login": "u%d" % i}, "created_at": "2026-01-01T00:00:%02dZ" % (i % 60), "body": "c" * (70000 if i == 0 else 3)} for i in range(60)]'
  : > "$SRV/requests.jsonl"
  gh "$(req op read_issue ticket "$TICKET")"
  succeeded
  check "sorted(a['data']) == ['body','comments','number','state','title','truncated']"
  check "a['data']['truncated'] is True"
  check "a['data']['number'] == 10 and len(a['data']['body']) == 65536 and len(a['data']['comments']) == 50"
  check "[c['author'] for c in a['data']['comments']] == ['u%d' % i for i in range(50)]"
  check "len(a['data']['comments'][0]['body']) == 65536 and sorted(a['data']['comments'][1]) == ['author','body','created_at']"
  seen "[x['query'] for x in r if x['path'].endswith('/comments')] == ['per_page=51']"
}

@test "read_issue says truncated is false when nothing was cut or left out, up to the limits" {
  begin
  gh "$(req op read_issue ticket "$TICKET")"
  succeeded
  check "a['data']['truncated'] is False"
  world 'w["issues"]["10"]["body"] = "b" * 65536; w["comments"]["10"] = [{"user": {"login": "u"}, "created_at": "2026-01-01T00:00:00Z", "body": "c" * (65536 if i == 49 else 3)} for i in range(50)]'
  gh "$(req op read_issue ticket "$TICKET")"
  succeeded
  check "a['data']['truncated'] is False and len(a['data']['body']) == 65536"
  check "len(a['data']['comments']) == 50 and len(a['data']['comments'][49]['body']) == 65536"
}

@test "read_issue says truncated when only the body of the issue is cut" {
  begin
  world 'w["issues"]["10"]["body"] = "b" * 65537'
  gh "$(req op read_issue ticket "$TICKET")"
  succeeded
  check "a['data']['truncated'] is True and len(a['data']['body']) == 65536"
  check "[c['body'] for c in a['data']['comments']] == ['first', 'second']"
}

@test "read_issue says truncated when only one comment is cut" {
  begin
  world 'w["comments"]["10"][1]["body"] = "c" * 65537'
  gh "$(req op read_issue ticket "$TICKET")"
  succeeded
  check "a['data']['truncated'] is True and len(a['data']['comments'][1]['body']) == 65536"
  check "a['data']['comments'][0]['body'] == 'first'"
}

@test "read_issue says truncated when there are more than 50 comments, even short ones" {
  begin
  world 'w["comments"]["10"] = [{"user": {"login": "u%d" % i}, "created_at": "2026-01-01T00:00:00Z", "body": "c"} for i in range(51)]'
  gh "$(req op read_issue ticket "$TICKET")"
  succeeded
  check "a['data']['truncated'] is True and len(a['data']['comments']) == 50"
  check "a['data']['comments'][-1]['author'] == 'u49'"
}

@test "read_issue reads without a token if the App may not read issues" {
  begin
  : > "$SRV/requests.jsonl"
  echo issues_token403 > "$SRV/mode"
  gh "$(req op read_issue ticket "$TICKET")"
  succeeded
  check "[c['body'] for c in a['data']['comments']] == ['first', 'second']"
  seen "[x['auth'] for x in r if '/issues/' in x['path']] == ['token', 'none', 'token', 'none']"
}

# --- post: what it writes ------------------------------------------------------

@test "post pass: the comment, then the ai-review status on the job's head; nothing else" {
  begin
  : > "$SRV/requests.jsonl"
  post pass "Looks good."
  succeeded
  check "a['data'] == {'comment_url': 'https://github.com/fake-owner/fake-repo/pull/12#issuecomment-4242', 'status_state': 'success', 'description': 'AI review: pass', 'head_sha': '$HEAD_A'}"
  seen "[(w['path'], w['body']) for w in writes] == [('/repos/fake-owner/fake-repo/issues/12/comments', {'body': 'Looks good.'}), ('/repos/fake-owner/fake-repo/statuses/$HEAD_A', {'state': 'success', 'context': 'ai-review', 'description': 'AI review: pass'})]"
  seen "[t['body'] for t in tokens] == [{'repositories': ['fake-repo'], 'permissions': {'pull_requests': 'write', 'statuses': 'write'}}]"
  grep -q '"posted": true' "$STATE/jobs/$TICKET.json"
}

@test "post accepts reason: null for pass" {
  begin
  gh "$(req op post ticket "$TICKET" verdict pass comment ok reason =null)"
  succeeded
}

@test "post fail and unsure: a failure status with the reason in the description" {
  begin
  post fail "No." "tests are missing"
  succeeded
  check "a['data']['status_state'] == 'failure' and a['data']['description'] == 'AI review: changes requested: tests are missing'"
  begin fx-ok 13
  post unsure "Hm." "  cannot read the log  "
  succeeded
  check "a['data']['description'] == 'AI review: cannot decide: cannot read the log'"
}

@test "a ticket writes only to the pull request and the product its job was opened for" {
  begin fx-ok 12
  local first="$TICKET"
  begin fx-two 14
  : > "$SRV/requests.jsonl"
  post pass ok
  succeeded
  seen "all(w['path'].startswith('/repos/fake-owner/second-repo/') for w in writes) and writes[0]['path'].endswith('/issues/14/comments')"
  seen "tokens[0]['body']['repositories'] == ['second-repo']"
  TICKET="$first"
  : > "$SRV/requests.jsonl"
  post pass ok
  succeeded
  seen "writes[0]['path'] == '/repos/fake-owner/fake-repo/issues/12/comments'"
}

# --- post: the seven gates ------------------------------------------------------

@test "gate 1: a ticket posts once; it can still read" {
  begin
  post pass first
  succeeded
  : > "$SRV/requests.jsonl"
  post pass second
  refused bad_ticket
  [ "$(nreq)" -eq 0 ]
  gh "$(req op read_pull ticket "$TICKET")"
  succeeded
}

@test "gate 1: of several posts at the same moment with one ticket, one writes" {
  begin
  : > "$SRV/requests.jsonl"
  req op post ticket "$TICKET" verdict pass comment ok > "$T/post.json"
  run bash -c 'for i in 1 2 3 4 5; do "$1" < "$2" > "$3/out.$i" 3>&- & done; wait' _ "$GH" "$T/post.json" "$T"
  [ "$(cat "$T"/out.* | grep -c '"ok":true')" -eq 1 ]
  [ "$(cat "$T"/out.* | grep -c '"error":"bad_ticket"')" -eq 4 ]
  seen "len(writes) == 2"
  [ "$(counts "c['day_posts']")" -eq 1 ]
}

@test "gate 2: verdict and reason" {
  begin
  : > "$SRV/requests.jsonl"
  post approve ok;                       refused bad_request 2
  post PASS ok;                          refused bad_request 2
  gh "$(req op post ticket "$TICKET" verdict =1 comment ok)"; refused bad_request 2
  post pass ok "why";                    refused bad_request 2
  post pass ok "";                       refused bad_request 2
  post fail ok;                          refused bad_request 2
  post unsure ok "   ";                  refused bad_request 2
  gh "$(req op post ticket "$TICKET" verdict fail comment ok reason =null)"; refused bad_request 2
  gh "$(req op post ticket "$TICKET" verdict fail comment ok reason =7)"; refused bad_request 2
  post fail ok "$(printf 'two\nlines')"; refused bad_request 2
  post fail ok "$(printf 'tab\there')";  refused bad_request 2
  [ "$(nreq)" -eq 0 ]
}

@test "gate 2: the description may hold 140 characters and no more" {
  begin
  local prefix="AI review: changes requested: "
  local fits
  fits="$(python3 -c 'import sys; print("r" * (140 - len(sys.argv[1])))' "$prefix")"
  post fail ok "${fits}r"
  refused bad_request 2
  no_writes
  post fail ok "$fits"
  succeeded
  check "len(a['data']['description']) == 140"
}

# $1 = verdict, $2 = the longest reason it takes
too_long_then_fits() {
  begin
  : > "$SRV/requests.jsonl"
  local fits
  fits="$(printf '%*s' "$2" '' | tr ' ' r)"
  post "$1" ok "${fits}r"
  refused bad_request 2
  check "a['message'] == 'the description would be longer than 140 characters; shorten reason to at most $2 characters'"
  no_writes
  # refused before anything was counted: the same ticket still posts, at exactly the number it was told
  post "$1" ok "$fits"
  succeeded
  check "len(a['data']['description']) == 140"
  [ "$(counts "c['day_posts']")" -eq 1 ]
}

@test "gate 2: a fail reason that is too long is told it may hold 110 characters" {
  too_long_then_fits fail 110
}

@test "gate 2: an unsure reason that is too long is told it may hold 114 characters" {
  too_long_then_fits unsure 114
}

@test "gate 3: the comment holds 1 to 60000 characters" {
  begin
  post pass "";    refused bad_request 2
  post pass "  ";  refused bad_request 2
  gh "$(req op post ticket "$TICKET" verdict pass comment =5)"; refused bad_request 2
  gh '{"op":"post","ticket":"'"$TICKET"'","verdict":"pass","comment":"half \ud800"}'; refused bad_request 2
  post pass "$(python3 -c 'print("c" * 60001)')"; refused bad_request 2
  no_writes
  post pass "$(python3 -c 'print("c" * 60000)')"
  succeeded
}

# a post that the leak gate must stop: $1 = the part that must not come back
leak_refused() {
  refused gate_leak
  [[ "$output" != *"$1"* ]]
  seen "not r"
}

@test "gate 4: a word of the list, a name, in the comment or in the reason" {
  begin
  : > "$SRV/requests.jsonl"
  post pass "about ZZFakeWord here";       leak_refused ZZFakeWord
  post pass "$(printf 'ok\nzzanchor77')";  leak_refused zzanchor77
  post pass "path /home/zzarmyuser/x";     leak_refused zzarmyuser
  post pass "on zzarmyhost";               leak_refused zzarmyhost
  post fail "ok" "see zzfakeword";         leak_refused zzfakeword
  [ ! -e "$STATE/counts.json" ]
  grep -q '"posted": false' "$STATE/jobs/$TICKET.json"
}

@test "gate 4: the shape of a secret" {
  begin
  : > "$SRV/requests.jsonl"
  local tail24 s
  tail24="QWERTYUIOPASDFGHJKLZ1234"
  for s in "gh""p_$tail24" "gh""s_$tail24" "github""_pat_$tail24" "s""k-ant-$tail24" \
           "-----BEGIN ""RSA PRIVATE"" KEY-----" "AK""IAABCDEFGHIJKLMNOP" \
           "ey""J$tail24.ey""J$tail24.sig" "gh""s_12345_ey""J$tail24.ey""J$tail24.sig"; do
    post pass "value: $s end"
    leak_refused "$s"
  done
  post pass "$(printf 'Bea''rer\n%s' "$tail24")";  leak_refused "$tail24"
  post unsure ok "gh""p_$tail24";                  leak_refused "gh""p_$tail24"
}

@test "gate 4: rules that cannot be read stop the post" {
  begin
  : > "$SRV/requests.jsonl"
  set_conf LEAK_WORDS_PATH "$WORK/no-such-words.txt"
  post pass ok; refused internal
  printf '# nothing\n' > "$T/empty.txt"
  set_conf LEAK_WORDS_PATH "$T/empty.txt"
  post pass ok; refused internal
  printf 're:(\n' > "$T/broken.txt"
  set_conf LEAK_WORDS_PATH "$T/broken.txt"
  post pass ok; refused internal
  [ "$(nreq)" -eq 0 ]
}

@test "gate 4: without the copy of the leak gate next to the script nothing is posted" {
  begin
  : > "$SRV/requests.jsonl"
  mkdir "$T/bin"
  cp "$GH" "$T/bin/review-gh"
  GH="$T/bin/review-gh"
  post pass ok
  refused internal
  [ "$(nreq)" -eq 0 ]
}

@test "gate 5: a pull request that changed since begin is not written to" {
  begin
  local change
  for change in 'p["state"]="closed"' 'p["merged"]=True' 'p["head"]["repo"]={"full_name":"x/fake-repo"}' \
                'p["user"]={"login":"a-person","type":"User"}'; do
    reset_world
    world "p = w['pulls']['12']; $change"
    post pass ok
    refused pr_state
  done
  reset_world
  world "w['pulls']['12']['head']['sha'] = '$HEAD_B'"
  post pass ok
  refused head_moved
  no_writes
  [ ! -e "$STATE/counts.json" ]
  # and the same ticket may still post once the head is back
  reset_world
  post pass ok
  succeeded
}

@test "gate 5: a base moved off the default branch, or a head branch of another contract, is not written to" {
  begin
  local change
  for change in 'p["base"]["ref"]="develop"' 'del p["base"]["ref"]' 'p["head"]["ref"]="ctr-11-x"' \
                'p["head"]["ref"]="feature/x"' 'del p["head"]["ref"]'; do
    reset_world
    world "p = w['pulls']['12']; $change"
    post pass ok
    refused pr_state || { echo "change: $change"; return 1; }
  done
  no_writes
  [ ! -e "$STATE/counts.json" ]
  reset_world
  post pass ok
  succeeded
}

@test "gate 5: a pull request of dependabot whose base moved off the default branch is not written to" {
  as_dependabot
  begin
  world 'w["pulls"]["12"]["base"]["ref"] = "develop"'
  post pass ok
  refused pr_state
  no_writes
}

@test "gate 5: a base changed after begin and set back to the default branch is not written to" {
  local who name
  for who in writer dependabot; do
    for name in base_ref_changed automatic_base_change_succeeded automatic_base_change_failed; do
      reset_world
      rm -f "$STATE"/jobs/*.json
      [ "$who" = writer ] || as_dependabot
      begin
      # the base is the default branch again: only the events tell
      world "w['events']['12'] += [{'event': '$name'}, {'event': '$name'}]"
      : > "$SRV/requests.jsonl"
      post pass ok
      refused pr_state || { echo "change: $who $name"; return 1; }
      [[ "$output" == *"has been changed"* ]]
      no_writes
    done
  done
  [ ! -e "$STATE/counts.json" ]
}

@test "gate 5: events that cannot be read to their end at the post are not written to; the ticket stays" {
  begin
  local m
  for m in events500 events403 events_not_json; do
    echo "$m" > "$SRV/mode"
    post pass ok
    refused github_error || { echo "mode: $m"; return 1; }
  done
  for m in events_endless_full events_endless_link; do
    echo "$m" > "$SRV/mode"
    post pass ok
    refused pr_state || { echo "mode: $m"; return 1; }
    [[ "$output" == *"too many"* ]]
  done
  no_writes
  [ ! -e "$STATE/counts.json" ]
  : > "$SRV/mode"
  : > "$SRV/requests.jsonl"
  post pass ok
  succeeded
  read_pages 1
  # the events are read before the first write
  seen "[x['path'].endswith('/events') for x in r if x['path'].endswith('/events') or x in writes][0]"
}

# one full round on a pull request: begin, post, end
round_of() {
  begin "${1:-fx-ok}" "${2:-12}"
  post pass ok
}

@test "gate 6: two posts to the same head, then limit_head; a new head starts again" {
  round_of; succeeded; end_job
  round_of; succeeded; end_job
  begin
  : > "$SRV/requests.jsonl"
  post pass ok
  refused limit_head
  no_writes
  end_job
  round_of fx-ok 13; succeeded; end_job
  world "w['pulls']['12']['head']['sha'] = '$HEAD_B'"
  round_of; succeeded
  [ "$(counts "c['day_posts']")" -eq 4 ]
}

@test "gate 6: POSTS_PER_DAY bounds the day (JST); the next day starts again" {
  set_conf POSTS_PER_DAY 2
  round_of fx-ok 12; succeeded; end_job
  round_of fx-ok 13; succeeded; end_job
  begin fx-two 14
  : > "$SRV/requests.jsonl"
  post pass ok
  refused limit_day
  no_writes
  [ "$(counts "c['day']")" = "$(TZ=Asia/Tokyo date +%F)" ]
  sed -i 's/"day": "[^"]*"/"day": "2020-01-01"/' "$STATE/counts.json"
  post pass ok
  succeeded
  [ "$(counts "c['day_posts']")" -eq 1 ]
}

@test "gate 6: a damaged counts file stops; the counts file is 0600" {
  round_of; succeeded
  [ "$(stat -c %a "$STATE/counts.json")" = 600 ]
  [ "$(stat -c %a "$STATE/counts.lock")" = 600 ]
  end_job
  echo '{"day": 3}' > "$STATE/counts.json"
  begin
  : > "$SRV/requests.jsonl"
  post pass ok
  refused internal
  no_writes
}

@test "gate 7: a comment that fails leaves no status, and still counts" {
  local m
  for m in comment500 comment_bad; do
    begin
    : > "$SRV/requests.jsonl"
    echo "$m" > "$SRV/mode"
    post pass ok
    refused github_error
    [[ "$output" == *"no status was written"* ]]
    seen "len(writes) == 1"
    post pass ok
    refused bad_ticket
    end_job
    : > "$SRV/mode"
  done
  [ "$(counts "c['day_posts']")" -eq 2 ]
  begin
  post pass ok
  refused limit_head
}

@test "gate 7: a status that fails says the comment was posted" {
  local m n=12
  for m in status500 status_wrong; do
    begin fx-ok "$n"
    : > "$SRV/requests.jsonl"
    echo "$m" > "$SRV/mode"
    post pass ok
    refused github_error
    [[ "$output" == *"comment was posted"* ]]
    seen "len(writes) == 2"
    n=13
  done
  [ "$(counts "c['day_posts']")" -eq 2 ]
}

# --- the token -------------------------------------------------------------------

@test "a token that is not exactly what was asked for is not used" {
  begin
  local m
  for m in perm_wider perm_higher perm_narrower perm_missing repo_other token_unusable token403; do
    : > "$SRV/requests.jsonl"
    echo "$m" > "$SRV/mode"
    post pass ok
    refused github_error
    seen "len(r) == 1"
    gh "$(req op read_pull ticket "$TICKET")"
    refused github_error
    seen "len(r) == 2 and len(tokens) == 2"
  done
}

@test "a key that cannot sign, or a GitHub that is down, stops without a word of either" {
  printf 'this is not a key\n' > "$T/notakey.pem"
  set_conf KEY_PATH "$T/notakey.pem"
  gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
  refused internal
  [[ "$output" != *"$T"* ]]
  write_conf
  set_conf API_BASE http://127.0.0.1:1
  gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
  refused github_error
}

@test "token, JWT and key never reach the output, the state, a command line or an environment" {
  : > "$T/all.out"
  keep() { printf '%s%s\n' "$output" "${stderr-}" >> "$T/all.out"; }
  begin; keep
  local op
  for op in read_pull read_diff read_issue; do
    gh "$(req op "$op" ticket "$TICKET")"; succeeded; keep
  done
  gh "$(req op read_file ticket "$TICKET" path docs/review-checklist.md)"; succeeded; keep
  post pass ok; succeeded; keep
  end_job; succeeded; keep
  begin fx-ok 13; keep
  for op in comment500 token403; do
    echo "$op" > "$SRV/mode"
    gh "$(req op read_issue ticket "$TICKET")"; keep
    post pass ok; keep
  done
  local jwt
  jwt="$(cat "$SRV/last_jwt.txt")"
  [ -n "$jwt" ]
  local secret
  for secret in "$FAKE_TOKEN" "$jwt" "${jwt##*.}" "$KEYLINE" "Bearer" "$MARKER"; do
    run grep -rF -e "$secret" "$T/all.out" "$STATE"
    [ "$status" -eq 1 ]
  done
  # while each credential was in use, the process list and the client's environment did not show it,
  # and the check did see the client (so it was looking)
  seen "len([x for x in r if x['auth'] != 'none']) >= 10"
  seen "all(x['secret_visible'] is False and x['saw_client'] is True for x in r if x['auth'] != 'none')"
}

@test "openssl gets neither the JWT in its arguments nor anything in its environment" {
  cat > "$T/openssl" <<EOF
#!/bin/bash
printf '%s\n' "\$@" > "$T/openssl.argv"
/usr/bin/env > "$T/openssl.env"
exec /usr/bin/openssl "\$@"
EOF
  chmod 755 "$T/openssl"
  mkdir "$T/bin"
  sed "s#^OPENSSL = .*#OPENSSL = \"$T/openssl\"#" "$GH" > "$T/bin/review-gh"
  chmod 755 "$T/bin/review-gh"
  GH="$T/bin/review-gh"
  begin
  [ "$(cat "$T/openssl.argv")" = "$(printf 'dgst\n-sha256\n-sign\n%s' "$WORK/key.pem")" ]
  run grep -v -E '^(LC_ALL|PWD|SHLVL|_)=' "$T/openssl.env"
  [ "$status" -eq 1 ]
}

# --- config, environment, the production file ---------------------------------------

@test "every key of the config is required; unknown, double and junk lines stop" {
  local k
  for k in APP_ID INSTALLATION_ID KEY_PATH API_BASE REGISTRY_PATH LEAK_WORDS_PATH LEAK_IDENTITIES \
           STATE_DIR READ_PATHS POSTS_PER_HEAD POSTS_PER_DAY JOB_TTL_SEC; do
    write_conf
    sed -i "/^$k=/d" "$WORK/live.conf"
    gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
    refused internal
    [[ "$output" == *"$k"* ]]
  done
  local line
  for line in "APP_ID=999" "EXTRA=1" "this is junk"; do
    write_conf
    echo "$line" >> "$WORK/live.conf"
    gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
    refused internal
  done
  [ "$(nreq)" -eq 0 ]
}

@test "malformed values in the config stop" {
  local pair
  for pair in "API_BASE http://example.com" "KEY_PATH key.pem" "STATE_DIR state" "LEAK_WORDS_PATH w" \
              "READ_PATHS /etc/passwd" "READ_PATHS docs/../x" "READ_PATHS a,,b" "LEAK_IDENTITIES a,," \
              "JOB_TTL_SEC 0" "JOB_TTL_SEC ten" "POSTS_PER_HEAD -1" "POSTS_PER_DAY 99999999" \
              "INSTALLATION_ID abc" "STATE_DIR $WORK/no-such-dir"; do
    write_conf
    set_conf "${pair%% *}" "${pair#* }"
    gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
    refused internal
  done
  rm "$WORK/live.conf"
  gh "$(req op begin project fx-ok pr =12 issue =10 round =1)"
  refused internal
  [ "$(nreq)" -eq 0 ]
}

@test "the environment and the current directory steer nothing" {
  req op begin project fx-ok pr =12 issue =10 round =1 > "$T/begin.json"
  cd "$WORK/evilcwd"
  run --separate-stderr env \
    CONF_PATH=/nonexistent REVIEW_GH_CONF=/nonexistent API_BASE=http://127.0.0.1:1 \
    KEY_PATH=/nonexistent REGISTRY_PATH=/nonexistent STATE_DIR=/nonexistent \
    SHOGUN_FACTORY_REGISTRY=/nonexistent SHOGUN_PROJECTS_FILE=/nonexistent \
    SHOGUN_LEAK_WORDS_FILE=/nonexistent \
    http_proxy=http://127.0.0.1:1 https_proxy=http://127.0.0.1:1 HTTP_PROXY=http://127.0.0.1:1 \
    ALL_PROXY=http://127.0.0.1:1 no_proxy= SSL_CERT_FILE=/nonexistent \
    PYTHONPATH="$WORK/evilpy" PYTHONHOME=/nonexistent OPENSSL_CONF=/nonexistent \
    bash -c '"$1" < "$2"' _ "$GH" "$T/begin.json"
  succeeded
  [ ! -e "$WORK/pwned_pythonpath" ]
  [ ! -e "$WORK/pwned_cwd" ]
}

@test "the real registry is read: peak-sim is a factory product with an app_login" {
  set_conf REGISTRY_PATH "$REPO/config/projects.yaml"
  world 'p = w["pulls"]["12"]; p["user"]["login"] = "shun2580-factory-bot[bot]"; p["head"]["repo"] = p["base"]["repo"] = {"full_name": "shun2580/peak-sim"}'
  begin peak-sim 12
  seen "tokens[0]['body']['repositories'] == ['peak-sim']"
}

@test "production file: isolated interpreter, fixed config path, no environment, no arguments" {
  [ -x "$SCRIPT" ]
  [ "$(head -n1 "$SCRIPT")" = "#!/usr/bin/python3 -I" ]
  [ "$(grep -c '^CONF_PATH = "/etc/shogun-factory/review-gh.conf"$' "$SCRIPT")" -eq 1 ]
  [ "$(grep -c '^CONF_PATH = ' "$SCRIPT")" -eq 1 ]
  [ "$(grep -c 'ProxyHandler({})' "$SCRIPT")" -eq 1 ]
  run python3 - "$SCRIPT" <<'PY'
import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
allowed = {"base64","contextlib","datetime","fcntl","importlib","json","os","re","secrets","ssl",
           "subprocess","sys","time","urllib","pathlib"}
for n in ast.walk(tree):
    names = [a.name for a in n.names] if isinstance(n, ast.Import) else \
            [n.module] if isinstance(n, ast.ImportFrom) else []
    for name in names:
        assert name.split(".")[0] in allowed, name
    if isinstance(n, ast.Attribute):
        assert n.attr not in {"environ", "environb", "getenv", "putenv", "getcwd", "cwd"}, n.attr
        if isinstance(n.value, ast.Name) and n.value.id == "os":
            assert n.attr == "open", n.attr
    if isinstance(n, ast.Call) and getattr(n.func, "id", "") == "print":
        raise AssertionError("print")
assert len([n for n in ast.walk(tree) if isinstance(n, ast.Attribute) and n.attr == "argv"]) == 1
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the test copy differs from the production file in exactly one line; work files are untracked" {
  [ "$(diff "$SCRIPT" "$GH" | grep -c '^<')" -eq 1 ]
  [ "$(diff "$SCRIPT" "$GH" | grep -c '^>')" -eq 1 ]
  cmp "$REPO/scripts/githooks/common/leak_gate.py" "$WORK/bin/review_leak_gate.py"
  run git -C "$REPO" check-ignore -q "$WORK/key.pem"
  [ "$status" -eq 0 ]
}
