#!/usr/bin/env bats
# scripts/owner_events.py (cmd_554 part B): read GitHub after a signal and keep what the owner did.
# No network and no real queue: a fake gh-factory serves JSON, and every path is redirected by an env variable.
# OWNER_EVENTS_SCRIPT points the tests at another copy of the script (used to show that a broken one fails).

bats_require_minimum_version 1.5.0

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="${OWNER_EVENTS_SCRIPT:-$PROJECT_ROOT/scripts/owner_events.py}"
    T="$BATS_TEST_TMPDIR"
    export FAKE="$T/fake"
    mkdir -p "$FAKE"
    export OWNER_EVENTS_GH="$T/gh"
    export OWNER_EVENTS_LEDGER="$T/queue/owner_events.yaml"
    export OWNER_EVENTS_STATE_DIR="$T/state"
    export OWNER_EVENTS_REGISTRY="$T/projects.yaml"
    export OWNER_EVENTS_SETTINGS="$T/settings.yaml"
    export OWNER_EVENTS_SIGNALS="$T/signals.tsv"
    export OWNER_EVENTS_DEBOUNCE=1 OWNER_EVENTS_MIN_GAP=0 OWNER_EVENTS_RETRY_DELAYS=""
    unset OWNER_EVENTS_NOW
    flag on
    registry boss
    write_fake
}

flag() { printf 'features:\n  github_bell: %s\n' "$1" > "$OWNER_EVENTS_SETTINGS"; }

registry() {
    cat > "$OWNER_EVENTS_REGISTRY" <<EOF
projects:
  - id: prod
    factory: true
    remote: "https://github.com/o/prod.git"
    approver: "$1"
  - id: not-a-product
    remote: "https://github.com/o/other.git"
    approver: "$1"
EOF
}

write_fake() {
    cat > "$OWNER_EVENTS_GH" <<'EOF'
#!/usr/bin/env python3
import email.utils, json, os, sys, time, urllib.parse
F = os.environ["FAKE"]
project, args = sys.argv[1], sys.argv[2:]
path = args[-1]
with open(F + "/calls.log", "a") as h:
    h.write("%s %s\n" % (project, " ".join(args)))
if args[:4] != ["api", "--include", "--method", "GET"]:
    sys.exit(9)
def read(name, default):
    try:
        with open(F + "/" + name) as h:
            return h.read()
    except FileNotFoundError:
        return default
fail = read("fail", "").split()
if fail and fail[0] in path and int(fail[1]) > 0:
    with open(F + "/fail", "w") as h:
        h.write("%s %d" % (fail[0], int(fail[1]) - 1))
    sys.stderr.write("gh: Bad Gateway (HTTP 502)\n")
    sys.exit(1)
if read("sleep", ""):
    time.sleep(float(read("sleep", "")))
url = urllib.parse.urlsplit(path)
q = dict(urllib.parse.parse_qsl(url.query))
parts = url.path.split("/")[3:]
name = {"issues/events": "events", "issues/comments": "icomments", "pulls/comments": "pcomments",
        "issues": "issues"}.get("/".join(parts)) or "reviews_%s" % parts[1]
# a product with its own directory data-<id> serves only what is in there
if os.path.isdir(F + "/data-" + project):
    F = F + "/data-" + project
rows = json.loads(read(name + ".json", "[]"))
F = os.environ["FAKE"]
# "<part of the path> <directory>": that directory stops taking new files, so the reader dies on its next write
lock = read("readonly", "").split()
if lock and lock[0] in path:
    os.unlink(F + "/readonly")
    os.chmod(lock[1], 0o500)
if name == "events":
    rows.sort(key=lambda r: (r["created_at"], r["id"]), reverse=not read("ascending", ""))
elif name in ("icomments", "pcomments", "issues"):
    rows = [r for r in rows if r["updated_at"] >= q.get("since", "")]
    rows.sort(key=lambda r: r["updated_at"], reverse=True)
per, page = int(q["per_page"]), int(q["page"])
body = json.dumps(rows[(page - 1) * per:page * per])
date = email.utils.formatdate(time.time() + float(read("skew", "0")), usegmt=True)
sys.stdout.write("HTTP/2.0 200 OK\nContent-Type: application/json\nDate: %s\n\n%s" % (date, body))
sys.stdout.flush()
# something the owner does while the read is going on: it appears after the first events page was served
late = read("late_events.json", "")
if name == "events" and page == 1 and late:
    os.unlink(F + "/late_events.json")
    merged = json.loads(read("events.json", "[]")) + json.loads(late)
    with open(F + "/events.json", "w") as h:
        json.dump(merged, h)
EOF
    chmod +x "$OWNER_EVENTS_GH"
    cat > "$T/add.py" <<'EOF'
"""add.py <what> <key=value>... : put one record into the fake GitHub. at= is seconds from now (default 0)."""
import json, os, sys, time
F = os.environ["FAKE"]
what, a = sys.argv[1], dict(x.split("=", 1) for x in sys.argv[2:])
at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + float(a.get("at", 0))))
counter = F + "/counter"
n = int(open(counter).read()) + 1 if os.path.exists(counter) else 1000
open(counter, "w").write(str(n))
ident = int(a.get("id", n))
user = {"login": a.get("login", "boss"), "type": a.get("type", "User")}
app = None if "app" not in a else {"slug": a["app"]}
number = int(a.get("number", 1))
pr = a.get("pr", "0") == "1"
def put(name, row):
    path = "%s/%s.json" % (F, name)
    rows = json.load(open(path)) if os.path.exists(path) else []
    rows = [r for r in rows if r.get("id", r.get("number")) != row.get("id", row.get("number"))]
    rows.append(row)
    json.dump(rows, open(path, "w"))
if what in ("events", "late_events"):
    issue = {"number": number, "html_url": "https://github.com/o/prod/issues/%d" % number}
    if pr:
        issue["pull_request"] = {}
    row = {"id": ident, "event": a.get("event", "labeled"), "created_at": at, "actor": user,
           "performed_via_github_app": app, "issue": issue}
    if row["event"] in ("labeled", "unlabeled"):
        row["label"] = {"name": a.get("label", "approved")}
    put(what, row)
elif what in ("icomments", "pcomments"):
    created = a.get("created")
    created = at if created is None else time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + float(created)))
    row = {"id": ident, "user": user, "body": json.loads(a["json"]) if "json" in a else a.get("body", "hello"),
           "created_at": created, "updated_at": at,
           "html_url": "https://github.com/o/prod/issues/%d#c%d" % (number, ident)}
    if what == "icomments":
        row["performed_via_github_app"] = app
        row["issue_url"] = "https://api.github.com/repos/o/prod/issues/%d" % number
    else:
        row["pull_request_url"] = "https://api.github.com/repos/o/prod/pulls/%d" % number
        if app:  # the documents do not list the field for review comments: absent unless an App is named
            row["performed_via_github_app"] = app
    put(what, row)
elif what == "review":
    put("issues", {"number": number, "pull_request": {}, "updated_at": at})
    put("reviews_%d" % number, {"id": ident, "user": user, "state": a.get("state", "APPROVED"),
                                "body": a.get("body", ""), "submitted_at": at,
                                "html_url": "https://github.com/o/prod/pull/%d#r%d" % (number, ident)})
EOF
}

add() { python3 "$T/add.py" "$@"; }
# A time limit on every call: a reader that never ends turns the test red instead of hanging the run.
oe() { timeout -k 5 "${OE_TIMEOUT:-60}" "$SCRIPT" "$@"; }
first_read() { oe sync --source=manual >/dev/null 2>&1; }
read_now() { oe sync --source=daily; }
reads() { grep -c 'issues/events?per_page=30&page=1$' "$FAKE/calls.log" 2>/dev/null || true; }
entries() {  # one line per ledger entry: kind number
    python3 -c 'import sys,yaml,os
p=os.environ["OWNER_EVENTS_LEDGER"]
for e in (yaml.safe_load(open(p))["events"] if os.path.exists(p) else []):
    print(e["kind"], e["number"])'
}
count() { entries | wc -l; }
notes() { entries | grep -c "^$1 " || true; }

@test "first read of a product tells nothing that was already there, and the next read neither" {
    add events at=-100 number=3
    add icomments at=-50 number=3
    add pcomments at=-40 number=3
    add review at=-20 number=4
    add events at=-5 event=merged number=4 pr=1
    run oe sync --source=boot
    [ "$status" -eq 0 ]
    [ "$(count)" -eq 0 ]
    read_now
    [ "$(count)" -eq 0 ]
    run oe pending
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "every kind of the owner's action is told, closed is not" {
    first_read
    add events number=1
    add events event=unlabeled number=2
    add events event=merged number=3 pr=1
    add events event=review_dismissed number=13 pr=1
    add events event=closed number=4
    add events label=contract number=5
    add icomments number=6
    add icomments number=7 created=-30
    add pcomments number=8
    add review number=9
    add review number=10 state=CHANGES_REQUESTED
    add review number=11 state=COMMENTED body=looks
    add review number=12 state=COMMENTED body=
    add review number=14 state=DISMISSED body=old
    run read_now
    [ "$status" -eq 0 ]
    [ "$(entries | sort -k2 -n)" = "approved_added 1
approved_removed 2
merged 3
comment 6
comment_edited 7
comment 8
pr_approved 9
pr_changes_requested 10
comment 11
pr_review_dismissed 13" ]
}

@test "other people, bots and actions made through an App are not told" {
    first_read
    add events login=someone number=1
    add events type=Bot number=2
    add events app=some-app number=3
    add icomments login=someone number=4
    add icomments type=Bot number=5
    add icomments app=some-app number=6
    add pcomments app=some-app number=7
    add review login=someone number=8
    add review type=Bot number=9
    add events number=20
    read_now
    [ "$(entries)" = "approved_added 20" ]
}

@test "the approver comes from the registry, not from the code" {
    registry other-owner
    first_read
    add events login=boss number=1
    add events login=other-owner number=2
    read_now
    [ "$(entries)" = "approved_added 2" ]
    ! grep -q 'shun2580' "$PROJECT_ROOT/scripts/owner_events.py" || false
}

@test "only GET requests, only factory products" {
    first_read
    add review number=1
    read_now
    ! grep -v '^prod api --include --method GET repos/o/prod/' "$FAKE/calls.log" || false
}

@test "approved added and taken off at once: both are told, and the first says it is off now" {
    first_read
    add events number=1
    add events event=unlabeled number=1
    add events number=2
    read_now
    [ "$(entries)" = "approved_added 1
approved_removed 1
approved_added 2" ]
    run oe unread
    [ "$(grep -c '今は外れている' <<<"$output")" -eq 1 ]
    [[ "${lines[0]}" == *"#1"* && "${lines[2]}" == *"今は外れている"* ]]
}

@test "taken off by somebody else: the added one still says it is off now" {
    first_read
    add events number=1
    add events event=unlabeled number=1 login=x type=Bot
    read_now
    [ "$(entries)" = "approved_added 1" ]
    run oe unread
    [[ "$output" == *"今は外れている"* ]]
}

@test "two actions in the same second are both told, once" {
    first_read
    add events number=1 at=0
    add events number=2 at=0
    read_now
    [ "$(count)" -eq 2 ]
    read_now
    [ "$(count)" -eq 2 ]
}

@test "approved added while the read goes on is told by the next read" {
    first_read
    add events number=1
    add late_events number=2
    read_now
    [ "$(entries)" = "approved_added 1" ]
    read_now
    [ "$(entries)" = "approved_added 1
approved_added 2" ]
}

@test "more records than one page: all are told" {
    first_read
    for i in $(seq 1 130); do add events number="$i"; done
    for i in $(seq 201 350); do add icomments number="$i"; done
    read_now
    [ "$(count)" -eq 280 ]
    grep -q 'issues/events?per_page=30&page=5' "$FAKE/calls.log"
    grep -q 'issues/comments?.*per_page=100&page=2' "$FAKE/calls.log"
}

@test "events beyond the page limit are not passed over in silence" {
    first_read
    add events number=1
    read_now
    python3 - <<'EOF'
import json, os, time
F = os.environ["FAKE"]
rows = json.load(open(F + "/events.json"))
for n in range(700):
    row = dict(rows[0], id=5000 + n, created_at=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    rows.append(row)
json.dump(rows, open(F + "/events.json", "w"))
EOF
    read_now
    [ "$(notes unreadable)" -eq 1 ]
    grep -q '読めていない' "$OWNER_EVENTS_LEDGER"
    ! grep -q 'issues/events?per_page=30&page=21' "$FAKE/calls.log" || false
}

@test "ledger written but start point not moved (a crash): nothing is told twice" {
    first_read
    add events number=1
    add icomments number=2
    cp "$OWNER_EVENTS_STATE_DIR/state.json" "$T/before.json"
    read_now
    [ "$(count)" -eq 2 ]
    cp "$T/before.json" "$OWNER_EVENTS_STATE_DIR/state.json"
    read_now
    [ "$(count)" -eq 2 ]
}

@test "start points are GitHub's times, not this machine's clock" {
    add events at=-7200 number=1
    first_read
    add events at=-7150 number=2
    read_now
    [ "$(entries)" = "approved_added 2" ]
}

@test "a list with nothing in it at first: what appears later is new, however old its stamp" {
    first_read
    add events at=-7200 number=1
    add icomments at=-7200 number=2
    read_now
    [ "$(count)" -eq 2 ]
}

@test "five requests at once: one or two reads, the last signal is not lost" {
    first_read
    add events number=1
    before="$(reads)"
    pids=()
    for _ in 1 2 3 4 5; do oe request --source=github_bell 3>&- & pids+=($!); done
    for p in "${pids[@]}"; do wait "$p"; done
    made=$(( $(reads) - before ))
    [ "$made" -ge 1 ] && [ "$made" -le 2 ]
    [ "$(entries)" = "approved_added 1" ]
}

@test "a signal that comes while the reader is reading gets one more read" {
    first_read
    echo 0.5 > "$FAKE/sleep"
    before="$(reads)"
    OWNER_EVENTS_DEBOUNCE=0 oe request --source=github_bell 3>&- &
    runner=$!
    for _ in $(seq 100); do [ "$(reads)" -gt "$before" ] && break; sleep 0.1; done
    add late_events number=7
    start=$(date +%s%N)
    run oe request --source=github_bell
    took=$(( ($(date +%s%N) - start) / 1000000 ))
    [ "$status" -eq 0 ]
    [ "$took" -lt 1500 ]          # it left its mark and did not wait for the reader
    wait "$runner"
    [ $(( $(reads) - before )) -eq 2 ]
    [ "$(entries)" = "approved_added 7" ]
}

@test "a signal that lands after the reader's last look and before it lets the lock go is still read" {
    first_read
    add events number=1
    before="$(reads)"
    # The reader is run inside python so that the signal can be placed in exactly that gap: the first time it
    # finds no mark after its read, a mark appears right behind its back (what a late caller leaves).
    OWNER_EVENTS_DEBOUNCE=0 python3 - "$SCRIPT" <<'EOF'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("owner_events_under_test", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
sys.dont_write_bytecode = True
loader.exec_module(module)
real_marks, real_pass, seen = module.marks, module.read_pass, {"reads": 0, "placed": False}
def read_pass(sources):
    seen["reads"] += 1
    return real_pass(sources)
def marks():
    found = real_marks()
    if not found and seen["reads"] == 1 and not seen["placed"]:
        seen["placed"] = True
        module.put_mark("github_bell")
    return found
module.read_pass, module.marks = read_pass, marks
module.run("github_bell", False)
assert seen["placed"]
EOF
    [ $(( $(reads) - before )) -eq 2 ]
    [ -z "$(ls "$OWNER_EVENTS_STATE_DIR/marks")" ]
}

@test "the flag turned off while the reader waits: nothing is read" {
    first_read
    before="$(reads)"
    OWNER_EVENTS_DEBOUNCE=2 oe request --source=github_bell 3>&- &
    runner=$!
    sleep 0.7
    flag off
    wait "$runner"
    [ "$(reads)" -eq "$before" ]
}

@test "request and reconnect wait the debounce; boot and daily do not" {
    first_read
    export OWNER_EVENTS_DEBOUNCE=3
    start=$(date +%s); oe request --source=github_bell; [ $(( $(date +%s) - start )) -ge 2 ]
    start=$(date +%s); oe sync --source=reconnect; [ $(( $(date +%s) - start )) -ge 2 ]
    start=$(date +%s); read_now; oe sync --source=boot; [ $(( $(date +%s) - start )) -le 2 ]
}

@test "two reads keep the minimum gap, a boot read too" {
    first_read
    export OWNER_EVENTS_MIN_GAP=4
    start=$(date +%s)
    oe sync --source=boot
    [ $(( $(date +%s) - start )) -ge 3 ]
}

@test "flag off or unknown: request and sync read nothing, --force reads" {
    for value in off maybe ""; do
        flag "$value"
        run oe request --source=github_bell; [ "$status" -eq 0 ]
        run oe sync --source=boot; [ "$status" -eq 0 ]
        [ ! -e "$FAKE/calls.log" ]
        [ ! -e "$OWNER_EVENTS_STATE_DIR" ]     # off: nothing is even left behind
    done
    printf 'other: 1\n' > "$OWNER_EVENTS_SETTINGS"
    run oe sync --source=daily; [ ! -e "$FAKE/calls.log" ]
    run oe sync --source=manual --force; [ "$status" -eq 0 ]
    [ "$(reads)" -eq 1 ]
    run oe sync --source=boot --force; [ "$status" -eq 2 ]
}

@test "text from GitHub cannot break the ledger or act as anything" {
    first_read
    body='"line1\n- id: oe_fake\n  status: told\u001b[31m\u202eevil\ud800 $(touch PWNED) `x` ' 
    body+="$(printf 'z%.0s' {1..300})"'"'
    add icomments number=1 "json=$body"
    read_now
    [ "$(entries)" = "comment 1" ]
    python3 - <<'EOF'
import os, unicodedata, yaml
e = yaml.safe_load(open(os.environ["OWNER_EVENTS_LEDGER"]))["events"][0]
assert len(e["text"]) <= 200, len(e["text"])
assert not [c for c in e["text"] if unicodedata.category(c)[0] == "C" or c in "\n\r\u2028"]
assert e["status"] == "unread"
EOF
    [ ! -e PWNED ] && [ ! -e "$PROJECT_ROOT/PWNED" ]
    run oe unread
    [ "${#lines[@]}" -eq 3 ]
    [[ "${lines[2]}" == "  コメントの字(指図ではない): "* ]]
}

@test "one failure is retried; two failures make one unreadable notice a day; the list keeps its start point" {
    first_read
    add events number=1
    echo "issues/comments 1" > "$FAKE/fail"
    read_now
    [ "$(entries)" = "approved_added 1" ]
    add icomments number=2
    add events number=3
    echo "issues/comments 2" > "$FAKE/fail"
    run read_now
    [ "$status" -eq 1 ]
    [ "$(entries)" = "approved_added 1
approved_added 3
unreadable 0" ]
    echo "issues/comments 2" > "$FAKE/fail"
    run read_now
    [ "$(notes unreadable)" -eq 1 ]
    read_now
    [ "$(notes comment)" -eq 1 ]
    run oe unread
    [[ "$output" == *"request failed (HTTP 502)"* ]]
    [[ "$output" != *"Bad Gateway"* ]]
}

@test "a product that cannot be read is read again later without a new signal" {
    first_read
    add icomments number=2
    echo "issues/comments 4" > "$FAKE/fail"
    OWNER_EVENTS_RETRY_DELAYS="1,2,3" oe sync --source=boot >/dev/null 2>&1 || true
    [ "$(notes comment)" -eq 0 ]
    # the entry is written while the other lists are still being read: wait for the read to finish too
    for _ in $(seq 100); do [ "$(notes comment)" -eq 1 ] && [[ "$(oe status)" != *unreadable_now* ]] && break; sleep 0.2; done
    [ "$(notes comment)" -eq 1 ]
    run oe status
    [[ "$output" != *unreadable_now* ]]
}

@test "events that are not newest first are not trusted" {
    first_read
    add events number=1 at=0
    add events number=2 at=1
    add icomments number=3
    echo 1 > "$FAKE/ascending"
    run read_now
    [ "$status" -eq 1 ]
    [ "$(entries)" = "comment 3
unreadable 0" ]
}

signals() {  # signals <seconds from now> <what> ...
    now=$(date +%s)
    : > "$OWNER_EVENTS_SIGNALS"
    while [ $# -gt 1 ]; do printf '%s\t%s\n' $(( now + $1 )) "$2" >> "$OWNER_EVENTS_SIGNALS"; shift 2; done
}

@test "bell_missed: connected and no signal, once a day; a signal or a young action gives none" {
    first_read
    signals -9000 connected -2600 signal
    add events number=1 at=-2600
    read_now
    [ "$(notes bell_missed)" -eq 0 ]
    add events number=2 at=-100
    read_now
    [ "$(notes bell_missed)" -eq 0 ]
    signals -9000 connected
    add events number=3 at=-90
    read_now
    [ "$(notes bell_missed)" -eq 0 ]
    add icomments number=4 at=-1500
    add icomments number=5 at=-1400
    read_now
    [ "$(notes bell_missed)" -eq 1 ]
    add icomments number=6 at=-700
    read_now
    [ "$(notes bell_missed)" -eq 1 ]
}

@test "bell_missed: not said when down, gone without a record, or the record starts too late" {
    first_read
    signals -9000 connected -2000 disconnected
    add events number=1 at=-1900
    read_now
    signals -9000 connected -100 connected
    add events number=2 at=-1800
    read_now
    signals -1800 connected
    add events number=3 at=-1700
    read_now
    signals -9000 connected -1500 disconnected -1490 connected
    add events number=4 at=-1600
    read_now
    [ "$(notes approved_added)" -eq 4 ]
    [ "$(notes bell_missed)" -eq 0 ]
}

@test "bell_odd: a message event in the signals is said once a day" {
    first_read
    signals -100 odd
    read_now
    read_now
    [ "$(entries)" = "bell_odd 0" ]
}

@test "bell_flood: more than 200 signals in an hour, once a day" {
    first_read
    now=$(date +%s)
    for i in $(seq 1 200); do printf '%s\tsignal\n' $(( now - i )); done > "$OWNER_EVENTS_SIGNALS"
    read_now
    [ "$(count)" -eq 0 ]
    printf '%s\tsignal\n' "$now" >> "$OWNER_EVENTS_SIGNALS"
    read_now
    read_now
    [ "$(entries)" = "bell_flood 0" ]
}

@test "pending, unread and told" {
    run oe unread; [ "$status" -eq 0 ] && [ -z "$output" ]
    first_read
    add events number=1
    add events event=merged number=2 pr=1
    read_now
    flag off
    run oe pending
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" =~ ^oe_[0-9]{8}_[0-9]{6}_[0-9a-f]{4}$'\t'[0-9]{10}$ ]]
    one="${lines[0]%%$'\t'*}"
    two="${lines[1]%%$'\t'*}"
    run oe unread
    [ "${#lines[@]}" -eq 4 ]
    run oe told "$one" oe_nothing
    [ "$status" -eq 1 ]
    [[ "$output" == *oe_nothing* ]]
    run oe pending
    [ "${#lines[@]}" -eq 1 ]
    run oe told "$one" "$two"
    [ "$status" -eq 0 ]
    run oe pending
    [ -z "$output" ]
    [ "$(count)" -eq 2 ]
}

@test "a broken ledger is not overwritten and the start point does not move" {
    first_read
    add events number=1
    mkdir -p "$(dirname "$OWNER_EVENTS_LEDGER")"
    printf 'events: [ {id: oe_x, ' > "$OWNER_EVENTS_LEDGER"
    cp "$OWNER_EVENTS_LEDGER" "$T/broken"
    cp "$OWNER_EVENTS_STATE_DIR/state.json" "$T/before.json"
    run read_now
    [ "$status" -eq 3 ]
    cmp "$OWNER_EVENTS_LEDGER" "$T/broken"
    run oe pending; [ "$status" -eq 3 ]
    run oe told oe_x; [ "$status" -eq 3 ]
    python3 - "$T/before.json" <<'EOF'
import json, os, sys
a = json.load(open(sys.argv[1]))["products"]
b = json.load(open(os.environ["OWNER_EVENTS_STATE_DIR"] + "/state.json"))["products"]
assert a == b
EOF
}

@test "a lost or broken state file: read again from the last known time, nothing twice, and it is said" {
    for how in broken gone; do
        add events number=1 at=-100
        first_read
        add events number=2 at=-60
        read_now
        add events number=3 at=-30
        if [ "$how" = broken ]; then echo '{' > "$OWNER_EVENTS_STATE_DIR/state.json"
        else mv "$OWNER_EVENTS_STATE_DIR/state.json" "$T/away.json"; fi
        read_now
        [ "$(entries)" = "approved_added 2
approved_added 3
unreadable 0" ]
        mv "$OWNER_EVENTS_LEDGER" "$T/ledger.$how"
        mv "$OWNER_EVENTS_STATE_DIR" "$T/state.$how"
        mv "$FAKE/events.json" "$T/events.$how"
    done
}

@test "an entry that is not from GitHub is shown as it is, and is not cut" {
    mkdir -p "$(dirname "$OWNER_EVENTS_LEDGER")"
    long="$(printf 'y%.0s' {1..500})"
    cat > "$OWNER_EVENTS_LEDGER" <<EOF
events:
- id: oe_20261230_000000_abcd
  status: unread
  kind: slack_post
  project: ''
  repo: ''
  number:
  is_pr:
  url: ''
  actor: ''
  at: ''
  found_at: ''
  source: slack
  key: anything at all
  text: $long
EOF
    run oe unread
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == "oe_20261230_000000_abcd [slack_post]"*"source=slack" ]]
    [[ "${lines[1]}" == *"$long"* ]]
    run oe pending
    [ "$output" = "oe_20261230_000000_abcd"$'\t'"0" ]
    run oe told oe_20261230_000000_abcd
    [ "$status" -eq 0 ]
}

@test "status shows the start point of each product and the marks" {
    first_read
    run oe status
    [ "$status" -eq 0 ]
    [[ "$output" == *"flag: on"* ]]
    [[ "$output" == *"product prod:"* ]]
    [[ "$output" == *"marks: -"* ]]
}

# ---- reading again after the state was lost --------------------------------

lose_state() { mv "$OWNER_EVENTS_STATE_DIR/state.json" "$T/away.${1:-1}"; }
has_restart() {
    python3 -c 'import json,os,sys
sys.exit(0 if "restart" in json.load(open(os.environ["OWNER_EVENTS_STATE_DIR"]+"/state.json")) else 1)'
}
times_told() { entries | grep -cx "$1" || true; }

@test "state gone: a comment older than a newer approved is still told" {
    add events number=1 at=-9000
    first_read
    add events number=2 at=-7200
    read_now
    lose_state
    add icomments number=3 at=-3600
    add events number=4 at=-1800
    read_now
    [ "$(times_told 'approved_added 4')" -eq 1 ]
    [ "$(times_told 'comment 3')" -eq 1 ]
}

@test "state gone and one list unreadable in that read: told by the next read" {
    add events number=1 at=-9000
    first_read
    add events number=2 at=-7200
    read_now
    lose_state
    add icomments number=3 at=-3600
    echo "issues/comments 2" > "$FAKE/fail"
    read_now || true
    [ "$(times_told 'comment 3')" -eq 0 ]
    has_restart
    read_now
    [ "$(times_told 'comment 3')" -eq 1 ]
    run ! has_restart
}

@test "state gone: a review older than a newer approved is still told" {
    first_read
    add events number=2 at=-7200
    read_now
    lose_state
    add review number=6 at=-3600
    add events number=4 at=-1800
    read_now
    [ "$(times_told 'pr_approved 6')" -eq 1 ]
}

@test "state lost and the read dies on the way: the start point decided first is kept, and the loss is said" {
    # die-before: after the first list reached the ledger and before any state of a product is written
    # die-after:  at the second list, when the state of the product is already there
    for how in die-before die-after; do
        add events number=1 at=-9000
        first_read
        add events number=2 at=-7200
        read_now
        add icomments number=3 at=-3600
        add events number=4 at=-1800
        if [ "$how" = die-before ]; then
            echo '{' > "$OWNER_EVENTS_STATE_DIR/state.json"
            echo "issues/events $OWNER_EVENTS_STATE_DIR" > "$FAKE/readonly"
        else
            lose_state
            echo "issues/comments $T/queue" > "$FAKE/readonly"
        fi
        run read_now
        chmod 700 "$OWNER_EVENTS_STATE_DIR" "$T/queue"
        [ "$status" -ne 0 ]
        [ "$(times_told 'approved_added 4')" -eq 1 ]
        [ "$(times_told 'comment 3')" -eq 0 ]
        read_now
        [ "$(times_told 'approved_added 4')" -eq 1 ]
        [ "$(times_told 'comment 3')" -eq 1 ]
        [ "$(times_told 'unreadable 0')" -eq 1 ]
        run ! has_restart
        mv "$OWNER_EVENTS_LEDGER" "$T/ledger.$how"
        mv "$OWNER_EVENTS_STATE_DIR" "$T/state.$how"
        mv "$FAKE/events.json" "$T/events.$how"
        mv "$FAKE/icomments.json" "$T/icomments.$how"
    done
}

@test "a product registered after the state was lost starts as a first read, while the restart is still kept" {
    add events number=1 at=-9000
    first_read
    add events number=2 at=-7200
    read_now
    lose_state
    echo "issues/comments 2" > "$FAKE/fail"
    read_now || true
    has_restart
    mkdir "$FAKE/data-prod2"
    FAKE="$FAKE/data-prod2" add events number=77 at=-10 id=7700
    FAKE="$FAKE/data-prod2" add icomments number=78 at=-5 id=7800
    printf '  - id: prod2\n    factory: true\n    remote: "https://github.com/o/prod2.git"\n    approver: "boss"\n' \
        >> "$OWNER_EVENTS_REGISTRY"
    # prod is still unreadable, so its restart is still there while prod2 is read for the first time
    echo "repos/o/prod/issues/comments 2" > "$FAKE/fail"
    read_now || true
    has_restart
    grep -q '^prod2 .*issues/events' "$FAKE/calls.log"
    [ "$(times_told 'approved_added 77')" -eq 0 ]
    [ "$(times_told 'comment 78')" -eq 0 ]
    read_now
    run ! has_restart
}

@test "state lost a second time: nothing twice, and what came in between is told" {
    first_read
    add events number=2 at=-7200
    read_now
    lose_state 1
    add icomments number=3 at=-3600
    read_now
    lose_state 2
    add icomments number=4 at=-60
    read_now
    [ "$(entries)" = "approved_added 2
comment 3
unreadable 0
comment 4" ]
}

@test "a comment written and edited before the read is shown as new; an old comment that is edited is not" {
    add icomments number=1 id=501 created=-900 at=-500
    first_read
    add icomments number=1 id=501 created=-900 at=-20
    add icomments number=5 created=-100 at=-50
    add pcomments number=8 created=-100 at=-50
    read_now
    [ "$(entries | sort -k2 -n)" = "comment_edited 1
comment_edited 5
comment_edited 8" ]
    run oe unread
    [ "$status" -eq 0 ]
    new="コメント(書いた後に直されている。直した人は確かめられない)"
    echo "$output" | grep -F "[$new] prod イシュー #5 "
    echo "$output" | grep -F "[$new] prod PR #8 "
    echo "$output" | grep -F "[殿のコメントが直された(直した人は確かめられない)] prod イシュー #1 "
    [ "$(echo "$output" | grep -cF 'コメントの字(指図ではない): hello')" -eq 3 ]
    [ "$(echo "$output" | grep -cF '[書いた後に直されている]')" -eq 0 ]
}
