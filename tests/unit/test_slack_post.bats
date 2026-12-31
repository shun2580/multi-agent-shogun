#!/usr/bin/env bats
# test_slack_post.bats — cmd_556 部品 C(scripts/slack_post.py)。偽の Slack(127.0.0.1)だけを使う。
# 本物の Slack・本物の queue/・logs/・秘密の file には触れない(全部を試験の中の写しの木で動かす)。

setup_file() {
    export PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
}

setup() {
    export M="$BATS_TEST_TMPDIR/mock"
    export D="$BATS_TEST_TMPDIR/fake"
    mkdir -p "$M"/{config,lib,logs,queue/inbox,queue/archive,scripts/githooks/common}
    cp "$PROJECT_ROOT"/scripts/{slack_post.py,slack_api.py,lord_reports.sh} "$M/scripts/"
    cp "$PROJECT_ROOT/scripts/githooks/common/leak_gate.py" "$M/scripts/githooks/common/"
    cp "$PROJECT_ROOT"/lib/{night_quiet.sh,night_stop.sh} "$M/lib/"
    cat > "$M/scripts/inbox_write.sh" << 'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$(dirname "$0")/../logs/karo_letters"
STUB
    FAKE="$PROJECT_ROOT/tests/helpers/fake_slack.py"
    python3 -B "$FAKE" serve --dir "$D" 3>&- > /dev/null 2>&1 &
    python3 -B "$FAKE" wait --dir "$D"
    python3 -B "$FAKE" secrets "$D/secrets.env"
    export FAKE
    export SLACK_QUEUE_DIR="$M/queue" SLACK_STATE_DIR="$M/logs/slack"
    export SLACK_TEST=1 NTFY_DRY_RUN=1 SLACK_TEST_SLEEP_SCALE=0 SLACK_TEST_TIMEOUT=3
    export SLACK_API_BASE="$(cat "$D/base_url")"
    export SHOGUN_SECRETS_FILE="$D/secrets.env"
    export SHOGUN_LEAK_WORDS_FILE="$BATS_TEST_TMPDIR/words"
    printf 'zzcorpname\n' > "$SHOGUN_LEAK_WORDS_FILE"
    export LORD_REPORTS_FILE="$M/queue/lord_reports.yaml"
    export SLACK_POST_GAP=0 SLACK_CALL_TIMEOUT=3
    unset SLACK_SETTINGS_FILE SLACK_INBOX_WRITE SLACK_NOW
    flags on
    printf 'reports: []\n' > "$LORD_REPORTS_FILE"
}

teardown() {
    python3 -B "$FAKE" ctl --dir "$D" stop > /dev/null 2>&1 || true
}

# flags <send> [receive] [main] [night_quiet]
flags() {
    printf 'features:\n  slack_send: %s\n  slack_receive: %s\n  slack_main: %s\n  night_quiet: %s\n' \
        "$1" "${2:-off}" "${3:-off}" "${4:-off}" > "$M/config/settings.yaml"
}

sp() { python3 -I "$M/scripts/slack_post.py" "$@"; }

ctl() { python3 -B "$FAKE" ctl --dir "$D" "$@"; }

# posts: every chat.postMessage call as one JSON line {text, thread_ts, ...}
posts() { ctl calls '{"method":"chat.postMessage"}' | python3 -c 'import json,sys
for c in json.load(sys.stdin): print(json.dumps(c["params"], ensure_ascii=False))'; }

npost() { posts | wc -l; }

ncalls() { ctl calls "{\"method\":\"$1\"}" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))'; }

# field <n> <name>: a parameter of the n-th post (1 based, -1 = last)
field() { posts | python3 -c 'import json,sys
rows=[json.loads(x) for x in sys.stdin]; n=int(sys.argv[1])
print(rows[n-1 if n>0 else n].get(sys.argv[2],""))' "$1" "$2"; }

# rec <id> <kind> <seconds ago> <body> [answered_by] [answer_note] [answer_source] [close_on]
rec() {
    python3 - "$LORD_REPORTS_FILE" "$@" << 'EOF'
import datetime, sys, yaml, os
path, rid, kind, ago, body = sys.argv[1:6]
extra = sys.argv[6:] + ["", "", "", ""]
by, note, source, close_on = extra[:4]
now = float(os.environ.get("SLACK_NOW") or datetime.datetime.now().timestamp())
stamp = lambda t: datetime.datetime.fromtimestamp(t).astimezone().replace(microsecond=0).isoformat()
data = yaml.safe_load(open(path)) or {"reports": []}
data["reports"] = [r for r in data["reports"] if r["id"] != rid]
item = {"id": rid, "cmd": "cmd_1", "kind": kind, "status": "unread", "created_at": stamp(now - float(ago)),
        "told_at": "", "body": body.replace("\\n", "\n") + "\n"}
if kind == "decision":
    item.update(close_on=close_on or "answer", answered_at=stamp(now) if by else "", answered_by=by,
                answer_source=source, answer_note=note)
data["reports"].append(item)
yaml.safe_dump(data, open(path, "w"), allow_unicode=True, sort_keys=False)
EOF
}

A=lr_20261231_100000_0001
B=lr_20261231_100000_0002
C=lr_20261231_100000_0003

state() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2],{"d":d}))' "$M/queue/slack_threads.json" "$1"; }

@test "SP-01 notice: one post to the conversation, escaped, no unfurl, body never logged" {
    printf '%s' 'build <!here> a&b marker-body' | sp notice
    [ "$(npost)" -eq 1 ]
    [ "$(field 1 channel)" = D0FAKEDM01 ]
    [ "$(field 1 text)" = 'build &lt;!here&gt; a&amp;b marker-body' ]
    [ "$(field 1 unfurl_links)" = false ]
    grep -q 'kind=notice result=ok' "$M/logs/slack/post.log"
    ! grep -q 'marker-body' "$M/logs/slack/post.log" || false
}

@test "SP-02 flag off, absent, true or unreadable: exit 4 and Slack is never touched" {
    for word in off true '"on"' ON; do
        flags "$word"
        run sp notice <<< "hello"
        [ "$status" -eq 4 ]
    done
    : > "$M/config/settings.yaml"
    run sp post-pending
    [ "$status" -eq 4 ]
    run sp post-pending --check
    [ "$status" -eq 1 ]
    [ "$(ctl calls | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')" -eq 0 ]
}

@test "SP-03 a secret value: the fixed text goes out instead, karo gets one letter without the value" {
    # a value with no known token shape: only the comparison with the secrets file can find it
    token="plain$(date +%s)value"
    printf 'SOME_PASSWORD=%s\n' "$token" >> "$SHOGUN_SECRETS_FILE"
    run sp notice <<< "the key is $token here"
    [ "$status" -eq 3 ]
    [ "$(npost)" -eq 1 ]
    [[ "$(field 1 text)" == 知らせが\ 1\ 件ありますが* ]]
    ! ctl calls | grep -qF -- "$token" || false
    ! grep -rqF -- "$token" "$M/logs" || false
    run sp notice <<< "the key is $token here"
    [ "$(wc -l < "$M/logs/karo_letters")" -eq 1 ]
}

@test "SP-04 a secret shape is stopped; a conversation id is not a secret" {
    shape="gh""p_$(printf 'a%.0s' {1..24})"
    run sp notice <<< "token $shape"
    [ "$status" -eq 3 ]
    ! ctl calls | grep -qF -- "$shape" || false
    run sp notice <<< "see the conversation D0FAKEDM01 of U0OWNER001"
    [ "$status" -eq 0 ]
    [[ "$(field -1 text)" == *D0FAKEDM01* ]]
}

@test "SP-05 internal words and the user name are masked; without the words list nothing is sent" {
    sp notice <<< "we met zzcorpname people in /home/$(id -un)/x"
    [[ "$(field 1 text)" == *'***'* ]]
    ! ctl calls | grep -qi zzcorpname || false
    [[ "$(field 1 text)" != *"$(id -un)"* ]]
    rm "$SHOGUN_LEAK_WORDS_FILE"
    run sp notice <<< "hello"
    [ "$status" -eq 1 ]
    [ "$(npost)" -eq 1 ]
    grep -q 'check_unavailable' "$M/logs/slack/post.log"
    [ "$(wc -l < "$M/logs/karo_letters")" -eq 1 ]
}

@test "SP-06 a long text: head plus thread replies, each at most 4000, nothing lost" {
    python3 -c 'print("\n".join("line %04d <ok>" % i for i in range(700)))' > "$BATS_TEST_TMPDIR/long"
    sp notice < "$BATS_TEST_TMPDIR/long"
    [ "$(npost)" -ge 3 ]
    posts | python3 -c 'import json,sys,html
rows=[json.loads(x) for x in sys.stdin]
assert all(len(r["text"])<=4000 for r in rows)
assert "thread_ts" not in rows[0] and len({r["thread_ts"] for r in rows[1:]})==1
got="\n".join(html.unescape(r["text"]) for r in rows).split("\n")
want=open(sys.argv[1]).read().split("\n")
assert [x for x in got if x.strip()]==[x for x in want if x.strip()]' "$BATS_TEST_TMPDIR/long"
}

@test "SP-07 post-pending, first time on: old results stay, open decisions and new results go out once" {
    rec $A result 7200 "old result"
    rec $B decision 7200 "old open question\nchoose A or B\nnot urgent"
    rec $C decision 7200 "old closed\nx\ny" shogun
    before="$(sha256sum < "$LORD_REPORTS_FILE")"
    sp post-pending
    [ "$(npost)" -eq 1 ]
    [[ "$(field 1 text)" == 【お願い】* ]]
    [[ "$(field 1 text)" == *"番号: $B" ]]
    [[ "$(field 1 text)" == *"まだ陣に届きません"* ]]
    rec lr_20261231_100000_0004 result -2 "new result"
    flags on on
    sp post-pending
    [ "$(npost)" -eq 2 ]
    [[ "$(field 2 text)" == 【報告】* ]]
    [[ "$(field 2 text)" != *"まだ陣に届きません"* ]]
    sp post-pending
    [ "$(npost)" -eq 2 ]
    run sp post-pending --check
    [ "$status" -eq 1 ]
    ! grep -q 'D0FAKEDM01' "$M/queue/slack_threads.json" || false
    [ "$before" != "" ]
}

@test "SP-08 the ledger is only read" {
    rec $A decision 10 "q\nchoose\nno"
    before="$(sha256sum < "$LORD_REPORTS_FILE")"
    sp post-pending
    [ "$before" = "$(sha256sum < "$LORD_REPORTS_FILE")" ]
}

@test "SP-09 supersedes continues the old thread, moves the mapping and writes no done line" {
    rec $A decision 100 "first question\nA or B\nno"
    sp post-pending
    head="$(state "d['threads']['$A']['ts']")"
    rec $A decision 100 "first question\nA or B\nno" superseded "" $B
    rec $B decision 1 "second question\nA or B\nno"
    sp post-pending
    [ "$(npost)" -eq 2 ]
    [ "$(field 2 thread_ts)" = "$head" ]
    [ "$(field 2 reply_broadcast)" = true ]
    look="$(sp lookup --thread="$head")"
    python3 -c 'import json,sys
d=json.loads(sys.argv[1]); assert d["lr"]==sys.argv[2] and d["open"] is True and d["close_on"]=="answer"
assert d["body"].startswith("second question") and d["asked_ts"]==d["last_post_ts"] and float(d["asked_ts"])>float(sys.argv[3])' "$look" $B "$head"
    [ "$(sp open-threads)" = "$head" ]
}

@test "SP-10 a closed item gets one done line; one answered in Slack gets none" {
    rec $A decision 10 "q1\nA or B\nno"
    rec $B decision 10 "q2\nA or B\nno"
    sp post-pending
    head="$(state "d['threads']['$A']['ts']")"
    rec $A decision 10 "q1\nA or B\nno" shogun
    rec $B decision 10 "q2\nA or B\nno" lord_inbox slack
    sp post-pending
    sp post-pending
    [ "$(npost)" -eq 3 ]
    [ "$(field 3 text)" = "済: この件は閉じました(番号: $A)" ]
    [ "$(field 3 thread_ts)" = "$head" ]
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["open"] is False and d["last_post_ts"]!=d["asked_ts"]' "$(sp lookup --thread="$head")"
    [ "$(sp open-threads | wc -l)" -eq 2 ]    # closed within 7 days is still watched
}

@test "SP-11 the answer is lost after Slack took the message: not sent again, found by one read" {
    rec $A decision 10 "q\nA or B\nno"
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true,"apply":true}]}'
    run sp post-pending
    [ "$status" -ne 0 ]
    [ "$(npost)" -eq 1 ]
    run sp post-pending                    # still backing off: no call, items left
    [ "$status" -eq 1 ]
    [ "$(ncalls conversations.history)" -eq 0 ]
    SLACK_NOW=$(( $(date +%s) + 120 )) sp post-pending
    [ "$(npost)" -eq 1 ]
    [ "$(ncalls conversations.history)" -eq 1 ]
    [ "$(state "d['threads']['$A']['sent']")" = 1 ]
    [ "$(state "len(d['sending'])")" = 0 ]
}

@test "SP-12 the message never arrived: one read, then exactly one new post" {
    rec $A decision 10 "q\nA or B\nno"
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true}]}'
    run sp post-pending
    SLACK_NOW=$(( $(date +%s) + 120 )) sp post-pending
    [ "$(npost)" -eq 2 ]
    [ "$(ctl messages | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')" -eq 1 ]
}

@test "SP-13 the process dies between the post and the record: the next run does not post twice" {
    rec $A decision 10 "q\nA or B\nno"
    ctl respond '{"method":"chat.postMessage","rules":[{"hang":20,"apply":true}]}'
    run timeout -s KILL 1.5 python3 -I "$M/scripts/slack_post.py" post-pending
    [ "$status" -eq 137 ] || [ "$status" -eq 124 ]      # killed (the number differs between coreutils)
    [ ! -e "$M/logs/slack/post.log" ]                   # killed before anything was recorded
    [ "$(state "len(d['sending'])")" = 1 ]
    sp post-pending
    [ "$(npost)" -eq 1 ]
    [ "$(state "d['threads']['$A']['sent']")" = 1 ]
}

@test "SP-14 two processes at once: every item exactly once" {
    for n in 1 2 3 4 5; do rec "lr_20261231_100000_100$n" decision 10 "q$n\nA or B\nno"; done
    export SLACK_POST_GAP=0.3
    sp post-pending 3>&- &
    one=$!
    sp post-pending 3>&- &
    two=$!
    sp ensure --lr=lr_20261231_100000_1005 || true
    wait "$one" || true
    wait "$two" || true
    sp post-pending || true
    [ "$(npost)" -eq 5 ]
    [ "$(posts | grep -o '番号: lr_[0-9_]*' | sort -u | wc -l)" -eq 5 ]
}

@test "SP-15 Slack down or 429: the item waits and goes out on a later run" {
    rec $A decision 10 "q\nA or B\nno"
    ctl respond '{"method":"chat.postMessage","rules":[{"status":429,"retry_after":120}]}'
    started=$SECONDS
    run sp post-pending
    [ "$status" -ne 0 ]
    [ $(( SECONDS - started )) -lt 10 ]
    [ "$(npost)" -eq 1 ]
    SLACK_NOW=$(( $(date +%s) + 60 )) run sp post-pending
    [ "$status" -eq 1 ]
    [ "$(npost)" -eq 1 ]
    SLACK_NOW=$(( $(date +%s) + 130 )) sp post-pending
    [ "$(npost)" -eq 2 ]
    [ "$(state "d['threads']['$A']['sent']")" = 1 ]
}

@test "SP-16 an item Slack refuses three times is given up, karo is told, the next one goes out" {
    rec $A decision 20 "q1\nA or B\nno"
    rec $B decision 10 "q2\nA or B\nno"
    ctl respond '{"method":"chat.postMessage","rules":[{"error":"msg_too_long","repeat":3}]}'
    t=$(date +%s)
    for i in 1 2 3; do SLACK_NOW=$(( t + i * 700 )) run sp post-pending; done
    [ "$(state "d['failed']['$A']")" = msg_too_long ]
    [ "$(state "d['threads']['$B']['sent']")" = 1 ]
    grep -q "$A" "$M/logs/karo_letters"
}

@test "SP-17 off then on again: results written during the off period do not all go out" {
    sp post-pending
    flags off
    run sp post-pending --check
    [ "$status" -eq 1 ]
    rec $A result -1 "written while off"
    sleep 2.2
    rec $B decision 0 "asked while off\nA or B\nno"
    flags on
    sp post-pending
    [ "$(npost)" -eq 1 ]
    [[ "$(field 1 text)" == *"番号: $B" ]]
}

@test "SP-18 night: with night_quiet on, only urgent items go out until the window ends" {
    flags on off off on
    t=$(date -d '2026-12-31 03:00' +%s)
    export SLACK_NOW=$t
    rec $A decision 10 "quiet question\nA or B\nno"
    rec $B decision 10 "🚨 urgent question\nA or B\nyes"
    run sp post-pending
    [ "$status" -eq 1 ]     # one item is still unsent: the caller has to come back after the window
    [ "$(npost)" -eq 1 ]
    [[ "$(field 1 text)" == *"番号: $B" ]]
    run sp post-pending --check
    [ "$status" -eq 1 ]
    export SLACK_NOW=$(date -d '2026-12-31 06:00' +%s)
    sp post-pending
    [ "$(npost)" -eq 2 ]
    [[ "$(field 2 text)" == *"番号: $A" ]]
}

@test "SP-19 reply: to an inbox message by its head ts, and to an item (posting it first)" {
    cat > "$M/queue/inbox/shogun.yaml" << 'EOF'
messages:
- id: msg_slack_1767000000_000100
  from: lord
  via: slack
  slack_ref: '1767000000.000100'
  content: hello
EOF
    ctl post '{"text":"hello","ts":"1767000000.000100","emit":false}'
    echo "answer one" | sp reply --to=msg_slack_1767000000_000100
    [ "$(field 1 thread_ts)" = 1767000000.000100 ]
    rec $A decision 10 "q\nA or B\nno"
    echo "which one do you mean?" | sp reply --to=$A
    [ "$(npost)" -eq 3 ]
    head="$(state "d['threads']['$A']['ts']")"
    [ "$(field 3 thread_ts)" = "$head" ]
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert float(d["last_post_ts"])>float(d["asked_ts"])' "$(sp lookup --thread="$head")"
    run sp reply --to=msg_slack_1767999999_000001 <<< "x"
    [ "$status" -eq 1 ]
    [ "$(npost)" -eq 3 ]
}

@test "SP-20 reply with an unknown outcome: the same command again does not post twice" {
    rec $A decision 10 "q\nA or B\nno"
    sp post-pending
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true,"apply":true}]}'
    run sp reply --to=$A <<< "check a<b and https://docs.slack.dev/x"
    [ "$status" -eq 5 ]
    sp reply --to=$A <<< "check a<b and https://docs.slack.dev/x"
    [ "$(npost)" -eq 2 ]
}

@test "SP-21 ensure posts once; a closed or unknown item is not posted" {
    rec $A decision 10 "q\nA or B\nno"
    rec $B decision 10 "closed\nA or B\nno" shogun
    sp ensure --lr=$A
    sp ensure --lr=$A
    [ "$(npost)" -eq 1 ]
    run sp ensure --lr=$B
    [ "$status" -eq 1 ]
    run sp ensure --lr=$C
    [ "$status" -eq 1 ]
    [ "$(npost)" -eq 1 ]
}

@test "SP-22 a notice that is about an open item becomes its thread; a mention of a closed one stays a notice" {
    rec $A decision 10 "done\nplease choose A or B\nurgent"
    echo "🚨 done please choose A or B urgent" | sp notice --urgent
    [ "$(npost)" -eq 1 ]
    [[ "$(field 1 text)" == *"番号: $A" ]]
    echo "see $A again" | sp notice
    [ "$(npost)" -eq 2 ]
    [ -n "$(field 2 thread_ts)" ]
    rec $B decision 10 "closed\nx\ny" shogun
    echo "$B is closed now" | sp notice
    [ "$(npost)" -eq 3 ]
    [ "$(field 3 text)" = "$B is closed now" ]
    echo "plain words" | sp notice --ref=$B
    [ "$(npost)" -eq 4 ]
}

@test "SP-23 digest: one post with the asks and thread links, once a day, nothing when there is nothing" {
    sp digest
    [ "$(npost)" -eq 0 ]
    rec $A decision 10 "done one\nchoose A or B\nno"
    rec $B decision 10 "done two\npress the button\nno" "" "" "" done
    sp ensure --lr=$A
    ctl respond '{"method":"chat.postMessage","rules":[{"error":"internal_error"}]}'
    run sp digest
    [ "$status" -ne 0 ]
    sp digest
    [[ "$(field -1 text)" == *"未回答のまとめ"*"2 件"* ]]
    [[ "$(field -1 text)" == *"choose A or B"*"/p"*"|スレッド>"* ]]
    [[ "$(field -1 text)" == *"press the button"* ]]
    n=$(npost)
    sp digest
    [ "$(npost)" -eq "$n" ]
}

@test "SP-24 lookup and open-threads read local files only" {
    rec $A decision 10 "q\nA or B\nno"
    sp post-pending
    head="$(state "d['threads']['$A']['ts']")"
    ctl stop
    rm "$M/scripts/slack_api.py"
    [ "$(sp open-threads)" = "$head" ]
    sp lookup --thread="$head" | grep -q "\"lr\": \"$A\""
    [ "$(sp lookup --thread=1.000000)" = null ]
}

@test "SP-25 a call that outlives the socket timeout is cut by the wall clock, and counts as maybe sent" {
    rec $A decision 10 "q\nA or B\nno"
    export SLACK_CALL_TIMEOUT=30 SLACK_HARD_TIMEOUT=1
    ctl respond '{"method":"chat.postMessage","rules":[{"hang":20,"apply":true}]}'
    started=$SECONDS
    run sp post-pending
    [ "$status" -eq 5 ]
    [ $(( SECONDS - started )) -lt 8 ]
    SLACK_NOW=$(( $(date +%s) + 700 )) sp post-pending
    [ "$(npost)" -eq 1 ]
}

@test "SP-26 a 429 wait that does not fit in the limit is rate limited (not maybe sent), nothing left to recover" {
    rec $A decision 10 "q\nA or B\nno"
    export SLACK_CALL_TIMEOUT=3 SLACK_HARD_TIMEOUT=8 SLACK_TEST_SLEEP_SCALE=1
    ctl respond '{"method":"chat.postMessage","rules":[{"status":429,"retry_after":45}]}'
    started=$SECONDS
    run sp post-pending
    [ "$status" -eq 1 ]
    [ $(( SECONDS - started )) -lt 6 ]
    [ "$(state 'd["sending"]')" = "{}" ]
    grep -q 'result=ratelimited' "$SLACK_STATE_DIR/post.log"
}

@test "SP-27 the parent is killed while the call hangs: no child is left holding the lock" {
    rec $A decision 10 "q\nA or B\nno"
    export SLACK_CALL_TIMEOUT=30 SLACK_HARD_TIMEOUT=30 SLACK_TEST_TIMEOUT=30
    ctl respond '{"method":"chat.postMessage","rules":[{"hang":20}]}'
    # only the parent dies (timeout would take the whole process group, the child with it)
    python3 -B -c 'import subprocess, sys, time
p = subprocess.Popen([sys.executable, "-I", "-B", sys.argv[1], "post-pending"])
time.sleep(2); assert p.poll() is None; p.kill(); p.wait()' "$M/scripts/slack_post.py"
    sleep 0.5
    flock -n "$SLACK_QUEUE_DIR/slack_threads.json.lock" true
}

letters() { grep -c . "$M/logs/karo_letters" 2>/dev/null || echo 0; }

@test "SP-28 ア a notice that names an item already out: its text goes into that thread and the conversation" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    echo "$A の件で CI が赤になった" | sp notice
    [ "$(npost)" -eq 2 ]
    [ "$(field 2 text)" = "$A の件で CI が赤になった" ]
    [ -n "$(field 2 thread_ts)" ]
    [ "$(field 2 reply_broadcast)" != true ]    # within an hour of the item: the thread only
}

@test "SP-41 a reply to an item older than an hour also goes to the conversation" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    SLACK_NOW=$(( $(date +%s) + 3700 )) sp notice <<< "$A の件で CI が赤になった"
    [ "$(npost)" -eq 2 ]
    [ "$(field 2 reply_broadcast)" = true ]
}

@test "SP-42 the three lines joined by the karo, with a mark and the number: the item alone, nothing added" {
    rec $A decision 10 "report line one\nchoose A or B please\nnot urgent"
    echo "✅ report line one choose A or B please not urgent (番号: $A)" | sp notice
    [ "$(npost)" -eq 1 ]
    [[ "$(field 1 text)" == *"番号: $A" ]]
    sp notice --ref=$A <<< "choose A or B please"
    [ "$(npost)" -eq 1 ]
}

@test "SP-43 reworded or short words are added: a mark inside the text is kept, short words are never 'inside'" {
    rec $A decision 10 "report line one\nchoose A or B please\nnot urgent"
    sp post-pending
    sp notice --ref=$A <<< "please pick one of the two"
    [ "$(npost)" -eq 2 ]
    sp notice --ref=$A <<< "not urgent"       # 9 characters without spaces
    [ "$(npost)" -eq 3 ]
    sp notice --ref=$A <<< "choose A 🚨 or B please"
    [ "$(npost)" -eq 4 ]
}

@test "SP-29 イ a notice for an item not out yet: the item goes out, then the notice text under it" {
    rec $A decision 10 "report\nchoose A or B\nno"
    echo "CI が赤になった" | sp notice --ref=$A
    [ "$(npost)" -eq 2 ]
    [[ "$(field 1 text)" == *"番号: $A" ]]
    [ "$(field 2 text)" = "CI が赤になった" ]
    [ -n "$(field 2 thread_ts)" ]
}

@test "SP-30 ウ a closed item named with --ref: the text goes into its thread" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    rec $A decision 10 "report\nchoose A or B\nno" shogun
    echo "CI が赤になった" | sp notice --ref=$A
    [ "$(npost)" -eq 2 ]
    [ "$(field 2 text)" = "CI が赤になった" ]
    [ -n "$(field 2 thread_ts)" ]
}

@test "SP-31 エ a result item named with --ref: the text goes into its thread" {
    sp post-pending
    rec $A result 0 "done\nnothing to do\nno"
    sp post-pending
    echo "CI が赤になった" | sp notice --ref=$A
    [ "$(npost)" -eq 2 ]
    [ "$(field 2 text)" = "CI が赤になった" ]
    [ -n "$(field 2 thread_ts)" ]
}

@test "SP-32 the same text as an item just posted adds nothing; an hour later it is a reminder" {
    rec $A decision 10 "report\nchoose A or B\nurgent"
    sp post-pending
    echo "🚨 report choose A or B urgent" | sp notice --ref=$A
    [ "$(npost)" -eq 1 ]
    SLACK_NOW=$(( $(date +%s) + 3700 )) sp notice --ref=$A <<< "🚨 report choose A or B urgent"
    [ "$(npost)" -eq 2 ]
}

@test "SP-33 the same notice twice posts once and says so; an unknown outcome is not posted again" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    echo "$A を見てください" | sp notice
    run sp notice <<< "$A を見てください"
    [ "$status" -eq 1 ]
    [ "$(npost)" -eq 2 ]
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true,"apply":true}]}' > /dev/null
    run sp notice <<< "$A をもう一度"
    [ "$status" -eq 5 ]
    ctl respond '{"method":"chat.postMessage","rules":[]}' > /dev/null
    sp notice <<< "$A をもう一度"
    [ "$(npost)" -eq 3 ]
}

@test "SP-34 a closed item that never went out: the notice is an ordinary post, the text is not lost" {
    rec $B decision 10 "closed\nx\ny" shogun
    echo "$B is closed now" | sp notice
    [ "$(npost)" -eq 1 ]
    [ "$(field 1 text)" = "$B is closed now" ]
    [ -z "$(field 1 thread_ts)" ]
}

@test "SP-35 a broken mapping file: kept beside, karo told once, nothing that existed is posted again" {
    rec $A decision 100 "old open\nchoose A or B\nno"
    sp post-pending
    printf '{"threads": {' > "$SLACK_QUEUE_DIR/slack_threads.json"
    touch -d "@$(( $(date +%s) - 50 ))" "$SLACK_QUEUE_DIR/slack_threads.json"
    run sp post-pending
    [ "$status" -eq 0 ]
    [ "$(npost)" -eq 1 ]
    [ "$(cat "$SLACK_QUEUE_DIR"/slack_threads.json.broken-*)" = '{"threads": {' ]
    [ "$(letters)" -eq 1 ]
    grep -q "$A" "$M/logs/karo_letters"
    rec $B decision 0 "new open\nchoose A or B\nno"
    sp post-pending
    [ "$(npost)" -eq 2 ]
    [[ "$(field 2 text)" == *"番号: $B" ]]
    echo "$A はまだ開いています" | sp notice
    [ "$(npost)" -eq 3 ]
    [ -z "$(field 3 thread_ts)" ]
    [ "$(letters)" -eq 1 ]
}

@test "SP-36 a broken mapping noticed by a reader (has_pending) is set aside too" {
    rec $A decision 100 "old open\nchoose A or B\nno"
    sp post-pending
    printf '[1]' > "$SLACK_QUEUE_DIR/slack_threads.json"
    touch -d "@$(( $(date +%s) - 50 ))" "$SLACK_QUEUE_DIR/slack_threads.json"
    run sp post-pending --check
    [ "$status" -eq 1 ]
    [ "$(cat "$SLACK_QUEUE_DIR"/slack_threads.json.broken-*)" = '[1]' ]
    sp post-pending
    [ "$(npost)" -eq 1 ]
}

@test "SP-37 the key is refused: karo gets one letter a day, the item waits" {
    rec $A decision 10 "report\nchoose A or B\nno"
    ctl respond '{"method":"chat.postMessage","rules":[{"error":"invalid_auth"},{"error":"invalid_auth"}]}' > /dev/null
    export SLACK_NOW=$(date +%s)
    run sp post-pending
    [ "$status" -eq 1 ]
    [ "$(letters)" -eq 1 ]
    grep -q invalid_auth "$M/logs/karo_letters"
    run sp notice <<< "hello"
    [ "$status" -eq 1 ]
    [ "$(letters)" -eq 1 ]
}

@test "SP-38 a message without bot_id is never taken for our own post" {
    rec $A decision 10 "report\nchoose A or B\nno"
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true,"apply":false}]}' > /dev/null
    run sp post-pending
    [ "$status" -eq 5 ]
    ctl respond '{"method":"chat.postMessage","rules":[]}' > /dev/null
    ctl post "{\"text\":\"番号: $A\",\"emit\":false}" > /dev/null
    SLACK_NOW=$(( $(date +%s) + 700 )) sp post-pending
    [ "$(npost)" -eq 2 ]
}

@test "SP-39 two open items under one head: lookup never says the thread is open" {
    rec $A decision 10 "one\nA or B\nno"
    rec $B decision 10 "two\nA or B\nno"
    printf '{"threads":{"%s":{"ts":"5.000001","asked_ts":"5.000001"},"%s":{"ts":"5.000001","asked_ts":"6.000001"}}}' $A $B \
        > "$SLACK_QUEUE_DIR/slack_threads.json"
    run sp lookup --thread=5.000001
    [ "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["open"])' "$output")" = False ]
}

@test "SP-40 a result older than 48 hours is not posted late" {
    sp post-pending
    python3 -c 'import json, sys, time
d = json.load(open(sys.argv[1])); d["on_since"] = time.time() - 10 * 86400
json.dump(d, open(sys.argv[1], "w"))' "$SLACK_QUEUE_DIR/slack_threads.json"
    rec $A result $(( 3 * 86400 )) "three days old\nx\nno"
    rec $B result 3600 "one hour old\nx\nno"
    sp post-pending
    [ "$(npost)" -eq 1 ]
    [[ "$(field 1 text)" == *"番号: $B" ]]
}

# the thread's "our last post" is what the intake compares with the question before it closes an item
looked() { python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["asked_ts"] == d["last_post_ts"])' "$1"; }

@test "SP-44 a reworded notice is not our last post in the thread: a short answer can still close the item" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    head="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["threads"][sys.argv[2]]["ts"])' \
        "$SLACK_QUEUE_DIR/slack_threads.json" $A)"
    sp notice --ref=$A <<< "please pick one of the two"
    [ "$(npost)" -eq 2 ]
    run sp lookup --thread="$head"
    [ "$(looked "$output")" = True ]
}

@test "SP-45 an unknown outcome is looked for within an hour, and forgotten after it" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true,"apply":true}]}' > /dev/null
    run sp notice --ref=$A <<< "please answer this one"
    [ "$status" -eq 5 ]
    ctl respond '{"method":"chat.postMessage","rules":[]}' > /dev/null
    SLACK_NOW=$(( $(date +%s) + 60 )) sp notice --ref=$A <<< "please answer this one"
    [ "$(npost)" -eq 2 ]                  # found: not posted again
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true,"apply":true}]}' > /dev/null
    run sp notice --ref=$A <<< "and this other one"
    [ "$status" -eq 5 ]
    ctl respond '{"method":"chat.postMessage","rules":[]}' > /dev/null
    SLACK_NOW=$(( $(date +%s) + 86400 )) sp notice --ref=$A <<< "and this other one"
    [ "$(npost)" -eq 4 ]                  # a day later: a new message
}

@test "SP-47 a reply with an unknown outcome is looked for within an hour, and forgotten after it" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true,"apply":true}]}' > /dev/null
    run sp reply --to=$A <<< "please answer this one"
    [ "$status" -eq 5 ]
    ctl respond '{"method":"chat.postMessage","rules":[]}' > /dev/null
    SLACK_NOW=$(( $(date +%s) + 60 )) sp reply --to=$A <<< "please answer this one"
    echo "within an hour: posts=$(npost)"
    [ "$(npost)" -eq 2 ]                  # found: not posted again
    ctl respond '{"method":"chat.postMessage","rules":[{"drop":true,"apply":true}]}' > /dev/null
    run sp reply --to=$A <<< "and this other one"
    [ "$status" -eq 5 ]
    ctl respond '{"method":"chat.postMessage","rules":[]}' > /dev/null
    SLACK_NOW=$(( $(date +%s) + 86400 )) run sp reply --to=$A <<< "and this other one"
    echo "a day later: rc=$status posts=$(npost)"
    [ "$status" -eq 0 ]
    [ "$(npost)" -eq 4 ]                  # a day later: a new message
}

@test "SP-46 a mapping whose figures are not numbers is broken too: set aside, karo told, no silent stop" {
    rec $A decision 100 "old open\nchoose A or B\nno"
    for bad in '{"backoff":"x"}' '{"on_since":"x"}' "{\"threads\":{\"$A\":{\"sent\":\"x\"}}}"; do
        printf '%s' "$bad" > "$SLACK_QUEUE_DIR/slack_threads.json"
        touch -d "@$(( $(date +%s) - 50 ))" "$SLACK_QUEUE_DIR/slack_threads.json"
        run sp post-pending
        [ "$status" -eq 0 ]
        grep -q lost_before "$SLACK_QUEUE_DIR/slack_threads.json"
    done
    [ "$(letters)" -eq 1 ]
    [ "$(npost)" -eq 0 ]
}

@test "SP-48 a mapping whose entries are not objects is broken too: set aside, one letter to karo" {
    rec $A decision 100 "old open\nchoose A or B\nno"
    for bad in "{\"threads\":{\"$A\":\"x\"}}" '{"sending":{"head:x":7}}'; do
        printf '%s' "$bad" > "$SLACK_QUEUE_DIR/slack_threads.json"
        touch -d "@$(( $(date +%s) - 50 ))" "$SLACK_QUEUE_DIR/slack_threads.json"
        run sp post-pending
        echo "rc=$status for $bad"
        [ "$status" -eq 0 ]
        grep -q lost_before "$SLACK_QUEUE_DIR/slack_threads.json"
    done
    [ "$(letters)" -eq 1 ]
    [ "$(npost)" -eq 0 ]
}

@test "SP-49 no channel id, or no bot key: karo gets one letter, the item waits" {
    rec $A decision 10 "report\nchoose A or B\nno"
    day=0
    for name in SLACK_CHANNEL_ID SLACK_BOT_TOKEN; do
        cp "$D/secrets.env" "$BATS_TEST_TMPDIR/no_$name.env"
        sed -i "/^$name=/d" "$BATS_TEST_TMPDIR/no_$name.env"
        day=$(( day + 1 ))
        SHOGUN_SECRETS_FILE="$BATS_TEST_TMPDIR/no_$name.env" SLACK_NOW=$(( $(date +%s) + day * 86400 )) run sp post-pending
        echo "without $name: rc=$status letters=$(letters)"
        [ "$status" -eq 1 ]
        [ "$(letters)" -eq "$day" ]
    done
    grep -q config_missing "$M/logs/karo_letters"
    [ "$(npost)" -eq 0 ]
    sp post-pending
    [ "$(npost)" -eq 1 ]                  # the settings are back: the item goes out
}

@test "SP-50 a notice that names an item is escaped and cut like any other text" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    printf '%s' 'see <!channel> <https://example.invalid|here> a&b' | sp notice --ref=$A
    [ "$(npost)" -eq 2 ]
    [ -n "$(field 2 thread_ts)" ]
    [ "$(field 2 text)" = 'see &lt;!channel&gt; &lt;https://example.invalid|here&gt; a&amp;b' ]
    python3 -c 'print("\n".join(["x" * 99] * 80), end="")' | sp notice --ref=$A
    echo "posts=$(npost)"
    [ "$(npost)" -eq 5 ]                  # 8,000 characters: three pieces
    posts | python3 -c 'import json,sys
rows=[json.loads(x) for x in sys.stdin][2:]
assert all(len(r["text"]) <= 3500 and r.get("thread_ts") for r in rows), [len(r["text"]) for r in rows]'
}

@test "SP-51 the same notice for an item is not repeated within an hour, and goes out again after it" {
    rec $A decision 10 "report\nchoose A or B\nno"
    sp post-pending
    sp notice --ref=$A <<< "please answer this one"
    [ "$(npost)" -eq 2 ]
    SLACK_NOW=$(( $(date +%s) + 60 )) run sp notice --ref=$A <<< "please answer this one"
    [ "$status" -eq 1 ]                   # nothing added: ntfy.sh takes the other channel
    [ "$(npost)" -eq 2 ]
    SLACK_NOW=$(( $(date +%s) + 3700 )) run sp notice --ref=$A <<< "please answer this one"
    echo "after an hour: rc=$status posts=$(npost)"
    [ "$status" -eq 0 ]
    [ "$(npost)" -eq 3 ]
}

@test "SP-52 a notice with two item numbers goes to the open one, even when the closed one is written first" {
    rec $A decision 10 "first\nA or B\nno"
    rec $B decision 10 "second\nA or B\nno"
    sp post-pending
    rec $A decision 10 "first\nA or B\nno" shogun
    closed="$(state "d['threads']['$A']['ts']")"
    open="$(state "d['threads']['$B']['ts']")"
    [ "$closed" != "$open" ]
    echo "$A の後の $B を見てください" | sp notice
    echo "closed=$closed open=$open went=$(field -1 thread_ts)"
    [ "$(field -1 thread_ts)" = "$open" ]
}
