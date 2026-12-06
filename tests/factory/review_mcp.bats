#!/usr/bin/env bats
# Tests for scripts/factory/review-mcp, the reviewer's stdio MCP server.
#
# Nothing here runs sudo, touches GitHub or uses a real ticket. The production
# script has no override of the command it runs or of its state directory, so
# each test uses a COPY in which only the `REVIEW_GH_CMD = ...` line (the first
# word, replaced by a fake standing where sudo stands) and the `STATE_DIR = ...`
# line are rewritten (see mkcopy). Work files live under .work/ (git-ignored).
#
# Run: bats tests/factory/review_mcp.bats

bats_require_minimum_version 1.5.0

GH_PATH="/usr/local/lib/shogun-factory/review-gh"
TICKET="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
OTHER_TICKET="ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="${REVIEW_MCP_UNDER_TEST:-$REPO/scripts/factory/review-mcp}"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_review_mcp_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }
    mkdir -m 700 "$BASE/state"
    export BASE TICKET OTHER_TICKET

    cat > "$BASE/fake-sudo" <<'EOF'
#!/usr/bin/python3 -I
import json, os, sys, time
base = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(base, "calls.jsonl"), "a") as f:
    f.write(json.dumps({"argv": sys.argv[1:], "stdin": sys.stdin.buffer.read().decode("utf-8"),
                        "env": dict(os.environ), "cwd": os.getcwd()}) + "\n")
with open(os.path.join(base, "reply.json")) as f:
    reply = json.load(f)
if "swap_ticket" in reply:
    with open(os.path.join(base, "state", "job.json"), "w") as f:
        json.dump({"ticket": reply["swap_ticket"]}, f)
time.sleep(reply.get("sleep", 0))
sys.stderr.write(reply.get("stderr", ""))
sys.stdout.write(reply.get("stdout", ""))
sys.exit(reply.get("rc", 0))
EOF
    chmod 755 "$BASE/fake-sudo"

    COPY="$BASE/review-mcp"
    mkcopy "$COPY"
    job "{\"ticket\":\"$TICKET\"}"
    reply_ok '{"closed": true}'
}

teardown() {
    case "${BASE:-}" in
        */.work/factory_review_mcp_test.*) rm -rf "${BASE:?}" ;;
    esac
}

mkcopy() {  # <dest> [timeout seconds]
    sed -e "s|^REVIEW_GH_CMD = (\"/usr/bin/sudo\", |REVIEW_GH_CMD = (\"$BASE/fake-sudo\", |" \
        -e "s|^STATE_DIR = .*|STATE_DIR = \"$BASE/state\"|" \
        "$SCRIPT" > "$1"
    if [ -n "${2:-}" ]; then
        sed -i "s|^GH_TIMEOUT_SEC = .*|GH_TIMEOUT_SEC = $2|" "$1"
    fi
    chmod 755 "$1"
}

job() { printf '%s\n' "$1" > "$BASE/state/job.json"; chmod 600 "$BASE/state/job.json"; }

# reply <stdout text> <rc> [extra python dict items as JSON object]
reply() {
    OUT="$1" RC="$2" EXTRA="${3:-}" python3 -I -c '
import json, os
r = {"stdout": os.environ["OUT"], "rc": int(os.environ["RC"])}
r.update(json.loads(os.environ["EXTRA"] or "{}"))
json.dump(r, open(os.environ["BASE"] + "/reply.json", "w"))'
}
reply_ok() { reply "{\"ok\": true, \"data\": $1}" 0 "${2:-}"; }
reply_no() { reply "{\"ok\": false, \"error\": \"$1\", \"message\": \"$2\"}" "${3:-1}"; }

# call <id> <tool> [arguments JSON]
call() {
    printf '{"jsonrpc":"2.0","id":%s,"method":"tools/call","params":{"name":"%s","arguments":%s}}' \
        "$1" "$2" "${3:-{\}}"
}

# send <message>...  -> $BASE/out, $BASE/err, $status
send() {
    printf '%s\n' "$@" > "$BASE/in"
    feed
}
feed() {  # runs the copy on $BASE/in
    status=0
    "${RUN:-$COPY}" < "$BASE/in" > "$BASE/out" 2> "$BASE/err" || status=$?
}

# check <python>: r = responses, calls = recorded runs of the fake, base = dir
check() {
    python3 -I - "$BASE" <<EOF
import json, os, stat, sys
base = sys.argv[1]
T, T2 = os.environ["TICKET"], os.environ["OTHER_TICKET"]
raw = open(base + "/out", "rb").read()
r = [json.loads(l) for l in raw.decode("ascii").splitlines()]
for m in r:
    assert m["jsonrpc"] == "2.0" and "id" in m and ("result" in m) != ("error" in m), m
calls = []
if os.path.exists(base + "/calls.jsonl"):
    calls = [json.loads(l) for l in open(base + "/calls.jsonl")]
def sent(i=0):
    s = calls[i]["stdin"]
    assert s.endswith("\n") and s.count("\n") == 1, repr(s)
    return json.loads(s)
def text(i=0, is_error=False):
    res = r[i]["result"]
    assert res["isError"] is is_error, res
    assert [c["type"] for c in res["content"]] == ["text"], res
    return json.loads(res["content"][0]["text"])
$1
EOF
}

# --- the production file ------------------------------------------------------

@test "production file: isolated shebang, executable, fixed call target and state dir" {
    [ -x "$REPO/scripts/factory/review-mcp" ]
    [ "$(head -n 1 "$SCRIPT")" = "#!/usr/bin/python3 -I" ]
    grep -qxF "REVIEW_GH_CMD = (\"/usr/bin/sudo\", \"-n\", \"-u\", \"ghapp-review\", \"$GH_PATH\")" "$SCRIPT"
    grep -qxF 'STATE_DIR = "/home/factory-review/state"' "$SCRIPT"
    [ "$(grep -c '^REVIEW_GH_CMD = ' "$SCRIPT")" -eq 1 ]
    [ "$(grep -c '^STATE_DIR = ' "$SCRIPT")" -eq 1 ]
}

@test "the copy under test differs from the production file in exactly the two lines" {
    run diff "$SCRIPT" "$COPY"
    [ "$status" -eq 1 ]
    [ "$(grep -c '^<' <<<"$output")" -eq 2 ]
    [ "$(grep -c '^>' <<<"$output")" -eq 2 ]
    [ "$(grep -c '^< REVIEW_GH_CMD = ' <<<"$output")" -eq 1 ]
    [ "$(grep -c '^< STATE_DIR = ' <<<"$output")" -eq 1 ]
}

@test "standard library only" {
    run python3 -I -c '
import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
names = {a.name for n in ast.walk(tree) if isinstance(n, ast.Import) for a in n.names}
names |= {n.module for n in ast.walk(tree) if isinstance(n, ast.ImportFrom)}
bad = sorted(x for x in names if x.split(".")[0] not in sys.stdlib_module_names)
assert not bad, bad' "$SCRIPT"
    [ "$status" -eq 0 ]
}

# --- lifecycle ----------------------------------------------------------------

@test "initialize: a supported protocol version is echoed, with the tools capability" {
    send '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{"roots":{}},"clientInfo":{"name":"c","version":"1"}}}' \
         '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
         '{"jsonrpc":"2.0","id":"two","method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}'
    [ "$status" -eq 0 ]
    [ ! -s "$BASE/err" ]
    check '
assert [m["id"] for m in r] == [1, "two"]
assert r[0]["result"]["protocolVersion"] == "2025-06-18"
assert r[1]["result"]["protocolVersion"] == "2025-11-25"
assert r[0]["result"]["capabilities"] == {"tools": {}}
assert r[0]["result"]["serverInfo"] == {"name": "review", "version": "1.0.0"}
assert calls == []'
}

@test "initialize: an unknown protocol version is answered with the newest supported one" {
    send '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}'
    check 'assert r[0]["result"]["protocolVersion"] == "2025-11-25"'
}

@test "initialize without a protocol version is a parameter error" {
    send '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'
    check 'assert r[0]["error"]["code"] == -32602'
}

@test "ping is answered with an empty result; end of input ends the server with 0" {
    send '{"jsonrpc":"2.0","id":"123","method":"ping"}'
    [ "$status" -eq 0 ]
    check 'assert r == [{"jsonrpc": "2.0", "id": "123", "result": {}}]'
    : > "$BASE/in"
    feed
    [ "$status" -eq 0 ]
    [ ! -s "$BASE/out" ]
}

# --- tools/list ---------------------------------------------------------------

@test "tools/list: exactly the five tools, none of which takes a ticket, product or number" {
    send '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
         '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"progressToken":1}}}'
    check '
res = r[0]["result"]
assert "nextCursor" not in res
tools = {t["name"]: t for t in res["tools"]}
assert [t["name"] for t in res["tools"]] == ["read_pull", "read_diff", "read_file", "read_issue", "post_result"]
for t in tools.values():
    s = t["inputSchema"]
    assert s["type"] == "object" and s["additionalProperties"] is False and t["description"]
args = {n: sorted(t["inputSchema"]["properties"]) for n, t in tools.items()}
assert args == {"read_pull": ["limit", "offset"], "read_diff": ["files_from", "limit", "offset", "path"],
                "read_file": ["limit", "offset", "path"], "read_issue": ["limit", "offset"],
                "post_result": ["comment", "reason", "verdict"]}
assert tools["read_file"]["inputSchema"]["required"] == ["path"]
for name in ("read_pull", "read_diff", "read_issue"):
    assert "required" not in tools[name]["inputSchema"]
for name in ("read_pull", "read_file", "read_issue"):
    pp = tools[name]["inputSchema"]["properties"]
    assert [pp[n]["type"] for n in ("offset", "limit")] == ["integer", "integer"]
    assert [pp[n]["minimum"] for n in ("offset", "limit")] == [0, 1]
dp = tools["read_diff"]["inputSchema"]["properties"]
assert [dp[n]["type"] for n in ("path", "offset", "limit", "files_from")] == ["string", "integer", "integer", "integer"]
assert tools["post_result"]["inputSchema"]["required"] == ["verdict", "comment"]
assert tools["post_result"]["inputSchema"]["properties"]["verdict"]["enum"] == ["pass", "fail", "unsure"]
assert r[1]["result"] == res
assert calls == []'
}

@test "the attestation of CI is no tool of the reviewer: a call of it is refused and nothing is run" {
    send '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
         "$(call 2 attest)" "$(call 3 attest_check)" "$(call 4 mcp__review__attest)" \
         "$(call 5 request_attest)"
    check '
assert len(r[0]["result"]["tools"]) == 5
assert not [t for t in r[0]["result"]["tools"] if "attest" in t["name"]]
assert [m.get("error", {}).get("code") for m in r[1:]] == [-32602] * 4
assert calls == []'
    run ! grep -q 'attest' "$SCRIPT"
    run ! grep -q 'mcp__review__attest' "$REPO/scripts/factory/review-run" "$REPO/scripts/factory/review-settings.json" "$REPO/scripts/factory/review-prompt.md"
}

# --- each tool, there and back ------------------------------------------------

@test "read_pull, read_issue: op and ticket go in, data comes back" {
    reply_ok '{"number": 12, "title": "t", "truncated": false, "body": "line1\nline2 日本"}'
    send "$(call 1 read_pull)"
    [ "$status" -eq 0 ]
    [ ! -s "$BASE/err" ]
    check '
assert sent() == {"op": "read_pull", "ticket": T}
assert text() == {"number": 12, "title": "t", "truncated": False, "body": "line1\nline2 日本",
                  "offset": 0, "next_offset": None, "total_chars": 14, "complete": True}'
    reply_ok '{"number": 12, "title": "t", "state": "open", "truncated": false, "body": "line1\nline2 日本",
               "comments": [{"author": "a", "created_at": "2026-12-06T00:00:00Z", "body": "c1"}]}'
    send '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_issue","_meta":{"progressToken":3}}}'
    [ "$status" -eq 0 ]
    [ ! -s "$BASE/err" ]
    check '
assert sent(1) == {"op": "read_issue", "ticket": T}
assert text() == {"number": 12, "title": "t", "state": "open", "truncated": False, "body": "line1\nline2 日本",
                  "body_offset": 0, "body_chars": 14,
                  "comments": [{"author": "a", "created_at": "2026-12-06T00:00:00Z", "body": "c1",
                                "offset": 0, "chars": 2}], "comment_count": 1,
                  "offset": 0, "next_offset": None, "total_chars": 16, "complete": True}
for c in calls:
    assert c["argv"] == ["-n", "-u", "ghapp-review", "/usr/local/lib/shogun-factory/review-gh"], c["argv"]
    assert T not in " ".join(c["argv"]) and T not in json.dumps(c["env"])
    assert set(c["env"]) <= {"PATH", "LANG", "LC_CTYPE"} and c["env"]["PATH"] == "/usr/bin:/bin"
    assert c["cwd"] == "/"'
}

@test "read_file: the path is passed on as it is" {
    reply_ok '{"path": "docs/review-checklist.md", "ref": "abc", "content": "# c", "truncated": false}'
    send "$(call 1 read_file '{"path":"docs/review-checklist.md"}')"
    check '
assert sent() == {"op": "read_file", "ticket": T, "path": "docs/review-checklist.md"}
d = text()
assert d["content"] == "# c" and d["complete"] is True and d["next_offset"] is None and d["total_chars"] == 3'
}

@test "post_result pass: becomes op post with reason null" {
    reply_ok '{"comment_url": "https://github.com/o/r/pull/12#issuecomment-1", "status_state": "success", "description": "AI review: pass", "head_sha": "a"}'
    send "$(call 1 post_result '{"verdict":"pass","comment":"Looks good.\nSecond line"}')"
    check '
assert sent() == {"op": "post", "ticket": T, "verdict": "pass", "reason": None, "comment": "Looks good.\nSecond line"}
assert text()["status_state"] == "success"'
}

@test "post_result fail and unsure: the reason is passed on; an explicit null stays null" {
    reply_ok '{"status_state": "failure"}'
    send "$(call 1 post_result '{"verdict":"fail","reason":"tests missing","comment":"c"}')" \
         "$(call 2 post_result '{"verdict":"unsure","reason":"cannot tell","comment":"c"}')" \
         "$(call 3 post_result '{"verdict":"pass","reason":null,"comment":"c"}')"
    check '
assert [(sent(i)["verdict"], sent(i)["reason"]) for i in range(3)] == [
    ("fail", "tests missing"), ("unsure", "cannot tell"), ("pass", None)]'
}

@test "a 60000 character comment goes through whole" {
    python3 -I -c 'import json,sys; b=sys.argv[1]
json.dump({"stdout": json.dumps({"ok": True, "data": {"comment_url": "u"}}), "rc": 0}, open(b+"/reply.json","w"))
open(b+"/in","w").write(json.dumps({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"post_result","arguments":{"verdict":"pass","comment":"あ"*60000}}})+"\n")' "$BASE"
    feed
    check '
assert sent()["comment"] == "あ" * 60000
assert text() == {"comment_url": "u"}'
}

# --- read_diff in pages ---------------------------------------------------------
#
# The reviewer's client refuses one tool result above its token limit (a real
# review stopped on a 136,176 character answer). `drive` is a small MCP client
# that starts the copy and runs the python given to it:
#   ask(tool, args) -> (data, is_error, size of the result text in bytes)
#   serve(diff, truncated=False) -> the fake review tool answers read_diff with it
#   refuse(error, message) -> the fake review tool refuses
#   calls() -> what the fake review tool was asked, in order
#   section(name, body) -> one file of a diff
#   exact(parts, size) -> the diff of the parts, padded to exactly size characters
#   read_pages(args) -> (the text of all pages, the answers), from offset 0 to the end
#   PAGE_LIMIT -> the biggest answer allowed (25,000 tokens at one byte each)
drive() {
    python3 -I - "$COPY" "$BASE" <<EOF
import json, subprocess, sys
copy, base = sys.argv[1:3]
T = "$TICKET"
HEAD = "47fa63f2e0695593f8fb9cac7b55dd1efb65cfac"
PAGE_LIMIT = 25000
proc = subprocess.Popen([copy], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
count = [0]
def ask(tool, args=None):
    count[0] += 1
    msg = {"jsonrpc": "2.0", "id": count[0], "method": "tools/call",
           "params": {"name": tool, "arguments": args or {}}}
    proc.stdin.write((json.dumps(msg) + "\n").encode())
    proc.stdin.flush()
    res = json.loads(proc.stdout.readline())["result"]
    raw = res["content"][0]["text"]
    return json.loads(raw), res["isError"], len(raw.encode("utf-8"))
def reply(stdout, rc):
    json.dump({"stdout": json.dumps(stdout), "rc": rc}, open(base + "/reply.json", "w"))
def serve(diff, truncated=False):
    reply({"ok": True, "data": {"head_sha": HEAD, "diff": diff, "truncated": truncated}}, 0)
def refuse(error, message):
    reply({"ok": False, "error": error, "message": message}, 1)
def calls():
    try:
        return [json.loads(json.loads(l)["stdin"]) for l in open(base + "/calls.jsonl")]
    except FileNotFoundError:
        return []
NL = chr(10)
Q = chr(34)
C1 = chr(1)
def section(name, body):
    return ("diff --git a/%s b/%s" + NL + "index 1234567..89abcde 100644" + NL + "--- a/%s" + NL
            + "+++ b/%s" + NL + "@@ -1 +1 @@" + NL + "%s") % (name, name, name, name, body)
def exact(parts, size):
    head = "".join(parts)
    pad = size - len(head)
    assert pad >= 3, pad
    return head + "+" + "p" * (pad - 2) + NL
def read_pages(args=None):
    args = dict(args or {})
    args["offset"] = args.get("offset", 0)
    pieces, answers = [], []
    while True:
        data, is_error, size = ask("read_diff", args)
        assert not is_error, data
        assert size <= PAGE_LIMIT, size
        assert data["head_sha"] == HEAD
        pieces.append(data["diff"])
        answers.append(data)
        if data["next_offset"] is None:
            return "".join(pieces), answers
        assert data["next_offset"] == data["offset"] + len(data["diff"]), data
        args["offset"] = data["next_offset"]
$1
proc.stdin.close()
proc.wait()
EOF
}

@test "read_diff: a small diff comes whole in the first call, with the list of its files" {
    drive '
one = section("a.txt", "+one" + NL)
two = section("dir/b c.txt", "+two" + NL)
diff = one + two
serve(diff)
data, is_error, size = ask("read_diff")
assert not is_error and size <= PAGE_LIMIT
assert data["diff"] == diff and data["complete"] is True and data["next_offset"] is None
assert data["head_sha"] == HEAD and data["truncated"] is False
assert data["total_chars"] == len(diff) and data["file_count"] == 2
assert data["files"] == [{"path": "a.txt", "start": 0, "chars": len(one)},
                         {"path": "dir/b c.txt", "start": len(one), "chars": len(two)}], data["files"]
assert data["files_next"] is None
assert calls() == [{"op": "read_diff", "ticket": T}]'
}

@test "read_diff: a 136,176 character diff is not returned whole and is read to the end in pages" {
    drive '
parts = [section("src/a.py", "".join("+line %d with \"quotes\"" % i + NL for i in range(1500))),
         section("docs/b.md", "".join("+text of the second file %d" % i + NL for i in range(1500))),
         section("tests/c.py", "".join("+assert %d == %d" % (i, i) + NL for i in range(1500)))]
diff = exact(parts, 136176)
assert len(diff) == 136176
serve(diff)
first, is_error, size = ask("read_diff")
assert not is_error and size <= PAGE_LIMIT
assert first["diff"] is None and first["complete"] is False and first["next_offset"] == 0
assert first["total_chars"] == 136176 and first["file_count"] == 3
assert [f["path"] for f in first["files"]] == ["src/a.py", "docs/b.md", "tests/c.py"]
assert sum(f["chars"] for f in first["files"]) == 136176
assert "offset 0" in first["note"] and first["head_sha"] == HEAD
text, answers = read_pages()
assert text == diff
assert len(answers) >= 7 and all(a["truncated"] is False for a in answers)
assert answers[0]["offset"] == 0 and answers[-1]["next_offset"] is None
assert all(a["next_offset"] is not None for a in answers[:-1])
# every call asked the review tool for the whole diff and told it nothing else
assert calls() == [{"op": "read_diff", "ticket": T}] * (1 + len(answers))'
}

@test "read_diff: a file bigger than a page is read alone with path; the offset counts from the file" {
    drive '
big = section("big.txt", "".join("+row %d" % i + NL for i in range(12000)))
small = section("small.txt", "+s" + NL)
last = section("z.txt", "+z" + NL)
diff = small + big + last
assert len(big) > 90000
serve(diff)
first, _, _ = ask("read_diff")
assert [f["path"] for f in first["files"]] == ["small.txt", "big.txt", "z.txt"]
text, answers = read_pages({"path": "big.txt"})
assert text == big and len(answers) >= 5
assert all(a["path"] == "big.txt" for a in answers)
assert answers[0]["offset"] == 0 and answers[0]["diff"].startswith("diff --git a/big.txt b/big.txt")
one, _, _ = ask("read_diff", {"path": "small.txt"})
assert one["diff"] == small and one["next_offset"] is None
data, is_error, _ = ask("read_diff", {"path": "z.txt", "offset": 3})
assert not is_error and data["diff"] == last[3:]'
}

@test "read_diff: the 1 MiB diff of the review tool is read whole in pages and the cut is passed on" {
    drive '
rows = "".join("+" + ("%06d" % i) * 8 + NL for i in range(30000))
diff = section("huge.txt", rows)[:1 << 20]
assert len(diff) == 1 << 20
serve(diff, truncated=True)
first, _, _ = ask("read_diff")
assert first["truncated"] is True and first["total_chars"] == 1 << 20
text, answers = read_pages()
assert text == diff and all(a["truncated"] is True for a in answers)
assert len(answers) >= 50'
}

@test "read_diff: every page fits for text with many escapes, many bytes per character and no line breaks" {
    drive '
quotes = section("q.txt", "+" + chr(34) * 30000 + NL)
japanese = section("jp.md", "".join("+" + "日本語のテキスト" * 6 + NL for i in range(900)))
long_line = section("one-line.min.js", "+" + "x" * 50000)
for name, diff in (("quotes", quotes), ("japanese", japanese), ("one line", long_line),
                   ("all", quotes + japanese + long_line)):
    serve(diff)
    text, answers = read_pages()
    assert text == diff, name
    assert len(answers) >= 2, name
    for a in answers:
        assert a["diff"], name'
}

@test "read_diff: limit makes smaller pages; the pages end at a line when they can" {
    drive '
diff = section("a.txt", "".join("+line number %03d" % i + NL for i in range(300)))
serve(diff)
text, answers = read_pages({"limit": 1000})
assert text == diff
assert all(len(a["diff"]) <= 1000 for a in answers) and len(answers) >= len(diff) // 1000
assert all(a["diff"].endswith(NL) for a in answers[:-1])
data, _, _ = ask("read_diff", {"offset": 0, "limit": 10})
assert data["diff"] == diff[:10] and data["next_offset"] == 10'
}

@test "read_diff: a long list of files is continued with files_from" {
    drive '
parts = [section("dir/file-%04d.txt" % i, "+x" + NL) for i in range(450)]
diff = "".join(parts)
serve(diff)
names, sizes, starts, frm, rounds = [], [], [], 0, 0
while frm is not None:
    data, is_error, size = ask("read_diff", {"files_from": frm} if frm else {})
    assert not is_error and size <= PAGE_LIMIT
    assert data["files_from"] == frm and data["file_count"] == 450
    names += [f["path"] for f in data["files"]]
    starts += [f["start"] for f in data["files"]]
    sizes += [f["chars"] for f in data["files"]]
    assert frm == 0 or data["diff"] is None
    frm = data["files_next"]
    rounds += 1
assert rounds >= 5
assert names == ["dir/file-%04d.txt" % i for i in range(450)]
assert sizes == [len(p) for p in parts] and starts[1] == sizes[0]
data, is_error, _ = ask("read_diff", {"files_from": 450})
assert is_error and data["error"] == "bad_request"'
}

@test "read_diff: renamed, spaced and repeated file names are listed so that each can be read" {
    drive '
rename = ("diff --git a/old name.txt b/new name.txt" + NL + "similarity index 90%" + NL
          + "rename from old name.txt" + NL + "rename to new name.txt" + NL + "+r" + NL)
same1 = section("dup.txt", "+first" + NL)
same2 = section("dup.txt", "+second" + NL)
plain = section("sp ace/x y.txt", "+p" + NL)
serve(rename + same1 + same2 + plain)
first, _, _ = ask("read_diff")
names = [f["path"] for f in first["files"]]
assert names == ["a/old name.txt b/new name.txt", "dup.txt", "dup.txt (2)", "sp ace/x y.txt"], names
for name, want in zip(names, (rename, same1, same2, plain)):
    data, is_error, _ = ask("read_diff", {"path": name})
    assert not is_error and data["diff"] == want, name'
}

@test "read_diff: a name that is not in the list, an offset past the end, or files_from with path is refused" {
    drive '
diff = section("a.txt", "+one" + NL)
serve(diff)
for args in ({"path": "b.txt"}, {"path": "A.TXT"}, {"path": ""}, {"offset": len(diff)}, {"offset": len(diff) + 5},
             {"path": "a.txt", "offset": len(diff)}, {"path": "a.txt", "files_from": 0}):
    data, is_error, _ = ask("read_diff", args)
    assert is_error and data["error"] == "bad_request" and data["message"], (args, data)
data, is_error, _ = ask("read_diff", {"offset": len(diff) - 1})
assert not is_error and data["diff"] == diff[-1:] and data["next_offset"] is None'
}

@test "read_diff: arguments of the wrong kind are refused before anything is run" {
    drive '
for args in ({"offset": -1}, {"offset": "0"}, {"offset": 1.5}, {"offset": True}, {"limit": -1}, {"limit": "5"},
             {"files_from": "1"}, {"files_from": False}, {"path": 5}, {"path": ["a"]}, {"ticket": "x"},
             {"pr": 3}, {"ref": "main"}):
    data, is_error, _ = ask("read_diff", args)
    assert is_error and data["error"] == "bad_request", (args, data)
assert calls() == []'
}

@test "read_diff: a limit of 0 is refused and null arguments mean not given" {
    drive '
diff = section("a.txt", "+one" + NL)
serve(diff)
data, is_error, _ = ask("read_diff", {"offset": 0, "limit": 0})
assert is_error and data["error"] == "bad_request" and "limit" in data["message"], data
assert calls() == []
data, is_error, _ = ask("read_diff", {"path": None, "offset": None, "limit": None, "files_from": None})
assert not is_error and data["diff"] == diff and data["complete"] is True
assert calls() == [{"op": "read_diff", "ticket": T}]'
}

@test "read_diff: an empty diff comes back complete; an answer without a diff or a head is unusable" {
    drive '
serve("")
data, is_error, _ = ask("read_diff")
assert not is_error and data["diff"] == "" and data["complete"] is True and data["file_count"] == 0
assert data["files"] == [] and data["next_offset"] is None
data, is_error, _ = ask("read_diff", {"offset": 0})
assert not is_error and data["diff"] == "" and data["next_offset"] is None
reply({"ok": True, "data": {"number": 12}}, 0)
data, is_error, _ = ask("read_diff")
assert is_error and data["error"] == "internal" and "no usable answer" in data["message"]
reply({"ok": True, "data": {"head_sha": 5, "diff": "x"}}, 0)
data, is_error, _ = ask("read_diff")
assert is_error and data["error"] == "internal"'
}

@test "read_diff: a refusal of the review tool (the head moved) is passed on for a page as for the first call" {
    drive '
serve(section("a.txt", "".join("+row %d" % i + NL for i in range(5000))))
data, is_error, _ = ask("read_diff", {"offset": 0})
assert not is_error and data["next_offset"] is not None
want = {"error": "head_moved", "message": "the head of the pull request moved while the diff was read"}
refuse(want["error"], want["message"])
for args in ({}, {"offset": data["next_offset"]}, {"path": "a.txt"}):
    err, is_error, _ = ask("read_diff", args)
    assert is_error and err == want, args'
}

@test "read_diff: the paging arguments never reach the review tool" {
    drive '
serve(section("a.txt", "+one" + NL) + section("b.txt", "+two" + NL))
ask("read_diff", {"path": "a.txt", "offset": 1, "limit": 20})
ask("read_diff", {"files_from": 1})
ask("read_diff", {"offset": 2})
assert calls() == [{"op": "read_diff", "ticket": T}] * 3'
}

# --- read_pull, read_file, read_issue in pages --------------------------------

@test "read_pull: a 53,938 character body is not returned whole and is read to the end in pages" {
    drive '
def body_of(size):
    out, i = "", 0
    while len(out) < size:
        out += "Evidence line %d: the " % i + Q + "check" + Q + " passed on 日本語 text" + NL
        i += 1
    return out[:size]
body = body_of(53938)
assert len(body) == 53938
meta = {"number": 36, "state": "open", "draft": False, "merged": False, "author": "app", "base_ref": "main",
        "base_sha": "b" * 40, "head_sha": HEAD, "title": "A title", "changed_files": 3, "additions": 9,
        "deletions": 1, "truncated": False}
def serve_pull(text, **more):
    d = dict(meta); d.update(more); d["body"] = text
    reply({"ok": True, "data": d}, 0)
serve_pull(body)
pieces, args, answers = [], {"offset": 0}, []
while True:
    data, is_error, size = ask("read_pull", dict(args))
    assert not is_error and size <= PAGE_LIMIT, (size, data)
    assert data["head_sha"] == HEAD and data["title"] == "A title" and data["truncated"] is False
    assert data["total_chars"] == 53938 and data["offset"] == args["offset"]
    pieces.append(data["body"]); answers.append(data)
    if data["next_offset"] is None:
        break
    assert data["next_offset"] == data["offset"] + len(data["body"]) and data["complete"] is False
    args["offset"] = data["next_offset"]
assert "".join(pieces) == body and len(answers) >= 3
# no argument at all: the first page, which says that more follows
first, is_error, size = ask("read_pull")
assert not is_error and size <= PAGE_LIMIT and first["offset"] == 0 and first["complete"] is False
assert first["body"] == answers[0]["body"] and first["next_offset"] == answers[0]["next_offset"]
# every page asked the review tool for the whole pull request and nothing else
assert calls() == [{"op": "read_pull", "ticket": T}] * (len(answers) + 1)'
}

@test "read_pull: a short body is complete in one answer; an empty body too" {
    drive '
reply({"ok": True, "data": {"head_sha": HEAD, "title": "t", "truncated": False, "body": "short"}}, 0)
data, is_error, _ = ask("read_pull")
assert not is_error and data["body"] == "short" and data["complete"] is True and data["next_offset"] is None
reply({"ok": True, "data": {"head_sha": HEAD, "title": "t", "truncated": False, "body": ""}}, 0)
data, is_error, _ = ask("read_pull", {"offset": 0})
assert not is_error and data["body"] == "" and data["complete"] is True and data["total_chars"] == 0'
}

@test "read_pull: every page fits for a body of escapes, many bytes per character and no line breaks" {
    drive '
for unit in (Q + " ", "日", C1, "😀"):
    body = (unit * 40000)[:40000]
    reply({"ok": True, "data": {"head_sha": HEAD, "title": "t", "truncated": False, "body": body}}, 0)
    pieces, offset = [], 0
    while offset is not None:
        data, is_error, size = ask("read_pull", {"offset": offset})
        assert not is_error and size <= PAGE_LIMIT, (unit, size)
        pieces.append(data["body"]); offset = data["next_offset"]
    assert "".join(pieces) == body, unit'
}

@test "read_pull: limit makes smaller pages; the truncated mark and head_sha come on every page" {
    drive '
body = "".join("row %d" % i + NL for i in range(400))
reply({"ok": True, "data": {"head_sha": HEAD, "title": "t", "truncated": True, "body": body}}, 0)
pieces, offset = [], 0
while offset is not None:
    data, is_error, size = ask("read_pull", {"offset": offset, "limit": 300})
    assert not is_error and len(data["body"]) <= 300 and data["truncated"] is True and data["head_sha"] == HEAD
    pieces.append(data["body"]); offset = data["next_offset"]
assert "".join(pieces) == body and len(pieces) >= len(body) // 300'
}

@test "read_pull: a refusal of the review tool on a later page (the head moved) ends the reading" {
    drive '
reply({"ok": True, "data": {"head_sha": HEAD, "title": "t", "truncated": False, "body": "x" * 50000}}, 0)
data, is_error, _ = ask("read_pull", {"offset": 0})
assert not is_error and data["next_offset"] is not None
refuse("head_moved", "the head of the pull request moved")
err, is_error, _ = ask("read_pull", {"offset": data["next_offset"]})
assert is_error and err == {"error": "head_moved", "message": "the head of the pull request moved"}'
}

@test "read_pull, read_file, read_issue: a bad offset or limit is refused and an unusable answer is an error" {
    drive '
reply({"ok": True, "data": {"head_sha": HEAD, "body": "abc", "content": "abc", "comments": []}}, 0)
for tool, args in (("read_pull", {}), ("read_file", {"path": "a"}), ("read_issue", {})):
    for bad in ({"offset": -1}, {"offset": "1"}, {"offset": 1.5}, {"offset": True}, {"limit": 0}, {"limit": "5"}):
        a = dict(args); a.update(bad)
        err, is_error, _ = ask(tool, a)
        assert is_error and err["error"] == "bad_request", (tool, bad, err)
    ok, is_error, _ = ask(tool, dict(args, offset=None, limit=None))
    assert not is_error
    err, is_error, _ = ask(tool, dict(args, offset=4))
    assert is_error and err["error"] == "bad_request" and "past the end" in err["message"], (tool, err)
    err, is_error, _ = ask(tool, dict(args, path_x=1))
    assert is_error and err["error"] == "bad_request"
for data, tool, args in (({"head_sha": HEAD}, "read_pull", {}), ({"head_sha": HEAD, "body": 5}, "read_pull", {}),
                         ({"path": "a"}, "read_file", {"path": "a"}),
                         ({"body": "x", "comments": "no"}, "read_issue", {}),
                         ({"body": "x", "comments": [{"body": 3}]}, "read_issue", {}),
                         ({"body": "x", "comments": ["no"]}, "read_issue", {})):
    reply({"ok": True, "data": data}, 0)
    err, is_error, _ = ask(tool, args)
    assert is_error and err["error"] == "internal" and "no usable answer" in err["message"], (data, err)'
}

@test "read_file: a file of 1 MiB is read to the end in pages and each call names the path" {
    drive '
content = "".join("line %d of the file with a \"quote\" and 日本" % i + NL for i in range(40000))[:1 << 20]
assert len(content) == 1 << 20
reply({"ok": True, "data": {"path": "docs/a.md", "ref": "b" * 40, "content": content, "truncated": False}}, 0)
pieces, offset, pages = [], 0, 0
while offset is not None:
    data, is_error, size = ask("read_file", {"path": "docs/a.md", "offset": offset})
    assert not is_error and size <= PAGE_LIMIT, size
    assert data["path"] == "docs/a.md" and data["ref"] == "b" * 40 and data["total_chars"] == 1 << 20
    assert data["offset"] == offset
    pieces.append(data["content"]); offset = data["next_offset"]; pages += 1
assert "".join(pieces) == content and pages >= 50
assert calls() == [{"op": "read_file", "ticket": T, "path": "docs/a.md"}] * pages'
}

@test "read_file: a 20,000 character file is complete only when it fits; the review tool cut passes on" {
    drive '
reply({"ok": True, "data": {"path": "a", "ref": "r", "content": "c" * 30000, "truncated": True}}, 0)
data, is_error, size = ask("read_file", {"path": "a"})
assert not is_error and size <= PAGE_LIMIT and data["complete"] is False and data["truncated"] is True
assert data["next_offset"] == len(data["content"]) and data["total_chars"] == 30000
rest, is_error, _ = ask("read_file", {"path": "a", "offset": data["next_offset"]})
assert data["content"] + rest["content"] == "c" * 30000 and rest["next_offset"] is None and rest["truncated"] is True'
}

@test "read_issue: a long body and 50 long comments are read to the end in pages, each text whole" {
    drive '
def text_of(tag, size):
    out, i = "", 0
    while len(out) < size:
        out += "%s line %d with \"quotes\" and 日本語" % (tag, i) + NL
        i += 1
    return out[:size]
body = text_of("body", 53938)
comments = [{"author": "user%d" % i, "created_at": "2026-12-0%dT00:00:00Z" % (i % 9 + 1),
             "body": text_of("c%d" % i, 1000 + 1300 * i)} for i in range(50)]
head = {"number": 10, "title": "Contract", "state": "open", "truncated": True}
reply({"ok": True, "data": dict(head, body=body, comments=comments)}, 0)
total = len(body) + sum(len(c["body"]) for c in comments)
got_body, got = "", {}
offset, pages = 0, 0
while offset is not None:
    data, is_error, size = ask("read_issue", {"offset": offset})
    assert not is_error and size <= PAGE_LIMIT, (size, offset)
    assert data["number"] == 10 and data["truncated"] is True and data["comment_count"] == 50
    assert data["total_chars"] == total and data["offset"] == offset and data["body_chars"] == len(body)
    assert data["body_offset"] == len(got_body) if data["body"] else True
    got_body += data["body"]
    for c in data["comments"]:
        i = int(c["author"][4:])
        have = got.get(i, "")
        assert c["offset"] == len(have) and c["chars"] == len(comments[i]["body"]), (i, c["offset"], len(have))
        assert c["created_at"] == comments[i]["created_at"]
        got[i] = have + c["body"]
    pages += 1
    offset = data["next_offset"]
assert got_body == body and sorted(got) == list(range(50)) and pages >= 8
assert all(got[i] == comments[i]["body"] for i in range(50))
assert calls() == [{"op": "read_issue", "ticket": T}] * pages'
}

@test "read_issue: small issue is whole in one answer; a page starts after the body and in the middle of a comment" {
    drive '
comments = [{"author": "a0", "created_at": "t0", "body": "0123456789"}, {"author": "a1", "created_at": "t1", "body": "abcdefghij"}]
reply({"ok": True, "data": {"number": 1, "title": "t", "state": "open", "truncated": False, "body": "BODY", "comments": comments}}, 0)
whole, is_error, _ = ask("read_issue")
assert not is_error and whole["complete"] is True and whole["body"] == "BODY" and whole["next_offset"] is None
assert [c["body"] for c in whole["comments"]] == ["0123456789", "abcdefghij"] and whole["total_chars"] == 24
mid, is_error, _ = ask("read_issue", {"offset": 9})   # 4 body + 5 characters of the first comment
assert not is_error and mid["complete"] is False and mid["next_offset"] is None
assert mid["body"] == "" and mid["body_offset"] == 4 and mid["body_chars"] == 4
assert [(c["author"], c["offset"], c["chars"], c["body"]) for c in mid["comments"]] == [
    ("a0", 5, 10, "56789"), ("a1", 0, 10, "abcdefghij")]
cut, is_error, _ = ask("read_issue", {"offset": 2, "limit": 5})   # 2 of BODY, then 3 of the comment
assert cut["body"] == "DY" and cut["next_offset"] == 7 and [c["body"] for c in cut["comments"]] == ["012"], cut
edge, is_error, _ = ask("read_issue", {"offset": 14})   # exactly where the first comment ends
assert [(c["author"], c["offset"], c["body"]) for c in edge["comments"]] == [("a1", 0, "abcdefghij")], edge
edge, is_error, _ = ask("read_issue", {"offset": 14, "limit": 4})
assert [c["body"] for c in edge["comments"]] == ["abcd"] and edge["next_offset"] == 18
edge, is_error, _ = ask("read_issue", {"offset": 4})   # exactly where the body ends
assert edge["body"] == "" and edge["body_offset"] == 4 and edge["comments"][0]["author"] == "a0"
last, is_error, _ = ask("read_issue", {"offset": 20})
assert [(c["author"], c["body"]) for c in last["comments"]] == [("a1", "ghij")] and last["body"] == ""'
}

@test "read_issue: empty bodies and empty comments are shown once and never loop" {
    drive '
comments = [{"author": "e0", "created_at": "t", "body": ""}, {"author": "big", "created_at": "t", "body": "z" * 30000},
            {"author": "e1", "created_at": "t", "body": ""}, {"author": "e2", "created_at": "t", "body": ""}]
reply({"ok": True, "data": {"number": 1, "title": "t", "state": "open", "truncated": False, "body": "", "comments": comments}}, 0)
seen, big, offset, last = [], "", 0, -1
while offset is not None:
    assert offset > last or offset == 0 and last == -1, (offset, last)
    last = offset
    data, is_error, size = ask("read_issue", {"offset": offset})
    assert not is_error and size <= PAGE_LIMIT
    for c in data["comments"]:
        if c["author"] == "big":
            big += c["body"]
        else:
            seen.append(c["author"])
    offset = data["next_offset"]
assert seen == ["e0", "e1", "e2"] and big == "z" * 30000
# no comments at all, and nothing in the body
reply({"ok": True, "data": {"number": 1, "title": "t", "state": "open", "truncated": False, "body": "", "comments": []}}, 0)
data, is_error, _ = ask("read_issue")
assert not is_error and data["complete"] is True and data["comments"] == [] and data["total_chars"] == 0'
}

@test "read_issue: every page fits for comments with escapes and many bytes per character; limit makes small pages" {
    drive '
comments = [{"author": "u%d" % i, "created_at": "t", "body": (((Q + " " + C1 + "日😀") * 9000)[:9000 + 700 * i])} for i in range(30)]
body = ("日本語" + Q + " ") * 5000
reply({"ok": True, "data": {"number": 1, "title": "t", "state": "open", "truncated": False, "body": body, "comments": comments}}, 0)
for limit in (None, 700):
    got_body, got, offset = "", {}, 0
    while offset is not None:
        args = {"offset": offset}
        if limit:
            args["limit"] = limit
        data, is_error, size = ask("read_issue", args)
        assert not is_error and size <= PAGE_LIMIT, (limit, size)
        if limit:
            assert len(data["body"]) + sum(len(c["body"]) for c in data["comments"]) <= limit
        got_body += data["body"]
        for c in data["comments"]:
            got[c["author"]] = got.get(c["author"], "") + c["body"]
        offset = data["next_offset"]
    assert got_body == body and all(got["u%d" % i] == comments[i]["body"] for i in range(30)), limit'
}

@test "read_issue: the paging arguments never reach the review tool" {
    drive '
reply({"ok": True, "data": {"number": 1, "title": "t", "state": "open", "truncated": False, "body": "abc", "comments": []}}, 0)
ask("read_issue", {"offset": 1, "limit": 1})
reply({"ok": True, "data": {"path": "a", "ref": "r", "content": "abc", "truncated": False}}, 0)
ask("read_file", {"path": "a", "offset": 1, "limit": 1})
reply({"ok": True, "data": {"head_sha": HEAD, "body": "abc", "truncated": False}}, 0)
ask("read_pull", {"offset": 1, "limit": 1})
assert calls() == [{"op": "read_issue", "ticket": T}, {"op": "read_file", "ticket": T, "path": "a"},
                   {"op": "read_pull", "ticket": T}]'
}

# --- the shape of errors ------------------------------------------------------

@test "a refusal of the review tool is a tool error with only error and message" {
    reply '{"ok": false, "error": "head_moved", "message": "the head moved", "data": {"x": 1}, "extra": "z"}' 1
    send "$(call 1 post_result '{"verdict":"pass","comment":"c"}')"
    check 'assert text(0, True) == {"error": "head_moved", "message": "the head moved"}'
    reply_no bad_request "unknown field" 2
    send "$(call 2 read_pull)"
    check 'assert text(0, True) == {"error": "bad_request", "message": "unknown field"}'
}

@test "an unusable answer is a tool error and nothing of the child's output leaks" {
    local spec
    for spec in '|1' 'not json MARKER_zz|0' '{"ok": true, "data": {"MARKER_zz": 1}}|1' \
                '{"ok": true}|0' '{"ok": true, "data": "MARKER_zz"}|0' '{"ok": false, "error": 5}|1' \
                '["MARKER_zz"]|0'; do
        reply "${spec%|*}" "${spec##*|}" '{"stderr": "sudo: MARKER_zz a password is required\n"}'
        send "$(call 1 read_pull)"
        [ "$status" -eq 0 ]
        [ ! -s "$BASE/err" ]
        check '
t = text(0, True)
assert sorted(t) == ["error", "message"] and t["error"] == "internal"
assert "no usable answer" in t["message"] and "unknown" not in t["message"]
assert b"MARKER_zz" not in raw'
    done
    run ! grep -q MARKER_zz "$BASE/state/mcp.log"
}

@test "an unusable answer to post says that the outcome is unknown" {
    reply '' 1
    send "$(call 1 post_result '{"verdict":"pass","comment":"c"}')"
    check 'assert "whether anything was posted is unknown" in text(0, True)["message"]'
}

@test "a review tool that does not answer in time is a tool error and the server goes on" {
    RUN="$BASE/review-mcp-fast"
    mkcopy "$RUN" 1
    reply_ok '{}' '{"sleep": 30}'
    local t0=$SECONDS
    send "$(call 1 post_result '{"verdict":"pass","comment":"c"}')" '{"jsonrpc":"2.0","id":2,"method":"ping"}'
    [ $((SECONDS - t0)) -lt 15 ]
    [ "$status" -eq 0 ]
    check '
t = text(0, True)
assert t["error"] == "internal" and "did not answer in time" in t["message"] and "unknown" in t["message"]
assert r[1]["result"] == {}'
}

@test "a review tool that cannot be started is a tool error" {
    rm "${BASE:?}/fake-sudo"
    send "$(call 1 read_pull)"
    [ "$status" -eq 0 ]
    check 'assert text(0, True) == {"error": "internal", "message": "the review tool could not be started"}'
}

# --- the ticket is never an argument ------------------------------------------

@test "a ticket, product or number given as a tool argument is refused and nothing runs" {
    send "$(call 1 read_pull "{\"ticket\":\"$OTHER_TICKET\"}")" \
         "$(call 2 read_diff '{"pr":"13"}')" \
         "$(call 3 read_issue '{"project":"other","issue":"1"}')" \
         "$(call 4 read_file "{\"path\":\"a\",\"ticket\":\"$OTHER_TICKET\"}")" \
         "$(call 5 post_result "{\"verdict\":\"pass\",\"comment\":\"c\",\"ticket\":\"$OTHER_TICKET\"}")" \
         "$(call 6 post_result '{"verdict":"pass","comment":"c","op":"end"}')"
    check '
assert len(r) == 6
for i in range(6):
    t = text(i, True)
    assert t["error"] == "bad_request" and t["message"].startswith("unknown argument")
assert calls == []
assert T2.encode() not in raw'
}

@test "missing or non-string arguments are refused and nothing runs" {
    send "$(call 1 read_file)" "$(call 2 read_file '{"path":7}')" "$(call 3 read_file '{"path":null}')" \
         "$(call 4 post_result '{"verdict":"pass"}')" "$(call 5 post_result '{"comment":"c"}')" \
         "$(call 6 post_result '{"verdict":1,"comment":"c"}')" \
         "$(call 7 post_result '{"verdict":"fail","reason":["x"],"comment":"c"}')"
    check '
assert len(r) == 7
assert [text(i, True)["error"] for i in range(7)] == ["bad_request"] * 7
assert calls == []'
}

@test "an argument that is not valid text, or a request over 1 MiB, is not sent" {
    python3 -I -c 'import json,sys; b=sys.argv[1]
def c(i, comment): return "{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"tools/call\",\"params\":{\"name\":\"post_result\",\"arguments\":{\"verdict\":\"pass\",\"comment\":\"%s\"}}}\n" % (i, comment)
open(b+"/in","w").write(c(1, "\\ud800") + c(2, "x" * (1 << 20)))' "$BASE"
    feed
    check '
assert [text(i, True)["error"] for i in range(2)] == ["bad_request"] * 2
assert calls == []'
}

@test "command line arguments are refused" {
    run --separate-stderr "$COPY" "$OTHER_TICKET" < /dev/null
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "review-mcp: takes no arguments" ]
}

@test "the environment does not select the ticket, the command or the state dir" {
    export TICKET_FILE=/nonexistent REVIEW_TICKET="$OTHER_TICKET" REVIEW_GH_CMD=/bin/false STATE_DIR=/nonexistent
    reply_ok '{"closed": true, "body": ""}'
    send "$(call 1 read_pull)"
    check 'assert sent() == {"op": "read_pull", "ticket": T} and text()["closed"] is True'
}

@test "the ticket is read once at start-up" {
    reply_ok '{"body": ""}' "{\"swap_ticket\": \"$OTHER_TICKET\"}"
    send "$(call 1 read_pull)" "$(call 2 read_pull)"
    grep -q "$OTHER_TICKET" "$BASE/state/job.json"
    check 'assert [sent(0)["ticket"], sent(1)["ticket"]] == [T, T]'
}

@test "other fields in job.json are ignored" {
    job "{\"ticket\":\"$TICKET\",\"head_sha\":\"abc\",\"expires_at\":\"2026-01-01T00:00:00+09:00\"}"
    send "$(call 1 read_pull)"
    check 'assert sent() == {"op": "read_pull", "ticket": T}'
}

@test "without a usable job ticket the tools are listed but every call is bad_ticket" {
    local body
    for body in MISSING SYMLINK DIR 'not json' '[]' '{}' '{"ticket": 5}' '{"ticket": "short"}' \
                "{\"ticket\": \"${TICKET^^}\"}" "{\"ticket\": \"${TICKET}0\"}" BIG; do
        rm -rf "${BASE:?}/state/job.json" "${BASE:?}/elsewhere.json"
        case "$body" in
            MISSING) ;;
            SYMLINK) printf '{"ticket":"%s"}' "$TICKET" > "$BASE/elsewhere.json"
                     ln -s "$BASE/elsewhere.json" "$BASE/state/job.json" ;;
            DIR) mkdir "$BASE/state/job.json" ;;
            BIG) job "{\"ticket\":\"$TICKET\",\"pad\":\"$(printf '%05000d' 0)\"}" ;;
            *) job "$body" ;;
        esac
        send '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(call 2 read_pull)"
        [ "$status" -eq 0 ]
        check '
assert len(r[0]["result"]["tools"]) == 5
assert text(1, True) == {"error": "bad_ticket", "message": "there is no usable job ticket"}
assert calls == []' || { echo "failed for: $body" >&2; return 1; }
    done
}

@test "the ticket never reaches stdout, stderr or the log; the log is private and has no tool text" {
    : > "$BASE/state/mcp.log"
    chmod 644 "$BASE/state/mcp.log"
    reply_ok "{\"echo\": \"$TICKET\", \"$TICKET\": 1, \"content\": \"\"}"
    send "$(call 1 read_file '{"path":"PATHMARK_q"}')" "$(call 2 post_result '{"verdict":"pass","comment":"COMMENTMARK_q"}')"
    check 'assert T.encode() not in raw and text()["echo"] == "<ticket>"'
    [ ! -s "$BASE/err" ]
    reply_no bad_ticket "ticket $TICKET expired"
    send "$(call 3 read_pull)"
    check 'assert T.encode() not in raw and text(0, True)["message"] == "ticket <ticket> expired"'
    reply_no "$TICKET" "m"
    send "$(call 4 read_pull)"
    check 'assert T.encode() not in raw'
    [ "$(stat -c %a "$BASE/state/mcp.log")" = "600" ]
    run ! grep -q -e "$TICKET" -e PATHMARK_q -e COMMENTMARK_q "$BASE/state/mcp.log"
    grep -q 'tool=read_file ok' "$BASE/state/mcp.log"
    grep -q 'tool=post_result ok' "$BASE/state/mcp.log"
    grep -q 'tool=read_pull error=bad_ticket' "$BASE/state/mcp.log"
    grep -q 'tool=read_pull error=unrecognised' "$BASE/state/mcp.log"
}

@test "a log that cannot be written does not stop the server; a symlinked log is not followed" {
    ln -s "$BASE/target" "$BASE/state/mcp.log"
    reply_ok '{"closed": true, "body": ""}'
    send "$(call 1 read_pull)"
    [ "$status" -eq 0 ]
    [ ! -e "$BASE/target" ]
    check 'assert text()["closed"] is True'
}

# --- JSON-RPC errors ----------------------------------------------------------

@test "malformed messages get JSON-RPC errors and the server keeps serving" {
    send 'this is not json' \
         '[{"jsonrpc":"2.0","id":1,"method":"ping"}]' \
         '{"jsonrpc":"1.0","id":2,"method":"ping"}' \
         '{"jsonrpc":"2.0","id":null,"method":"ping"}' \
         '{"jsonrpc":"2.0","id":true,"method":"ping"}' \
         '{"jsonrpc":"2.0","id":3}' \
         '{"jsonrpc":"2.0","id":4,"method":"resources/list"}' \
         '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"end","arguments":{}}}' \
         '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":["read_pull"]}' \
         '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"read_pull","arguments":[]}}' \
         '{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{}}' \
         '{"jsonrpc":"2.0","id":9,"method":"tools/list","params":{"cursor":"x"}}' \
         '' \
         '{"jsonrpc":"2.0","id":10,"result":{}}' \
         '{"jsonrpc":"2.0","id":11,"method":"ping"}'
    [ "$status" -eq 0 ]
    [ ! -s "$BASE/err" ]
    check '
got = [(m["id"], m.get("error", {}).get("code")) for m in r]
assert got == [(None, -32700), (None, -32600), (None, -32600), (None, -32600), (None, -32600),
               (3, -32600), (4, -32601), (5, -32602), (6, -32602), (7, -32602), (8, -32602),
               (9, -32602), (11, None)], got
assert r[7]["error"]["message"] == "Unknown tool: end"
assert calls == []'
}

@test "a notification is never answered and never runs a tool" {
    send '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"post_result","arguments":{"verdict":"pass","comment":"c"}}}' \
         '{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}' \
         '{"jsonrpc":"2.0","method":"no/such"}'
    [ "$status" -eq 0 ]
    [ ! -s "$BASE/out" ]
    check 'assert calls == []'
}

@test "an over-long line is refused as one message and the next one is served" {
    python3 -I -c 'import sys; open(sys.argv[1]+"/in","w").write("x"*((4<<20)+10)+"\n"+"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")' "$BASE"
    feed
    [ "$status" -eq 0 ]
    check 'assert [(m["id"], m.get("error", {}).get("code")) for m in r] == [(None, -32600), (1, None)]'
}
