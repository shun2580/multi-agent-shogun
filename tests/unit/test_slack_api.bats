#!/usr/bin/env bats
# scripts/slack_api.py と tests/helpers/fake_slack.py (cmd_556)。相手は 127.0.0.1 の偽の Slack だけ。

setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    FAKE="$ROOT/tests/helpers/fake_slack.py"
    export SLACK_TEST=1 NTFY_DRY_RUN=1
    export SHOGUN_SECRETS_FILE="$BATS_TEST_TMPDIR/secrets.env"
    export SLACK_SETTINGS_FILE="$BATS_TEST_TMPDIR/settings.yaml"
    unset SLACK_API_BASE SLACK_TEST_TIMEOUT SLACK_TEST_SLEEP_SCALE
    python3 -B -I "$FAKE" secrets "$SHOGUN_SECRETS_FILE"
    cat > "$BATS_TEST_TMPDIR/pre.py" <<'PY'
import io, os, re, socket, sys, time, traceback
ROOT, TMP = sys.argv[1], sys.argv[2]
sys.path[:0] = [ROOT + "/scripts", ROOT + "/tests/helpers"]

# 試験の側の網: 守りを外した版でも 127.0.0.1 の外へは出さず、出ようとした事を残す
OUTSIDE = []
_resolve, _connect = socket.getaddrinfo, socket.socket.connect
def _getaddrinfo(host, *a, **k):
    if host != "127.0.0.1":
        OUTSIDE.append(str(host))
        raise OSError("test net: outside")
    return _resolve(host, *a, **k)
def _guarded(self, address):
    if self.family != socket.AF_UNIX and address[0] != "127.0.0.1":
        OUTSIDE.append(str(address[0]))
        raise OSError("test net: outside")
    return _connect(self, address)
socket.getaddrinfo, socket.socket.connect = _getaddrinfo, _guarded

import slack_api, fake_slack
DM = fake_slack.DM
SECRET_TEXT = "body-marker-7f3a"

def start(scenario=None):
    fs = fake_slack.FakeSlack(scenario).start()
    os.environ["SLACK_API_BASE"] = fs.base_url
    return fs

def fail(kind, *args, **kwargs):
    """call が kind の例外で止まる事。型は丁度その型。字に鍵・本文・URL が無い事も見る。"""
    try:
        slack_api.call(*args, **kwargs)
    except slack_api.SlackError as error:
        assert type(error) is kind, (type(error).__name__, error.code)
        clean(str(error) + repr(error) + traceback.format_exc())
        return error
    raise AssertionError("no error: " + kind.__name__)

def clean(text):
    for bad in list(fake_slack.fake_tokens().values()) + [SECRET_TEXT, "127.0.0.1", "://", "Bearer"]:
        assert bad not in text, "leaked: " + bad[:6]

def post(**extra):
    return dict({"channel": DM, "text": SECRET_TEXT}, **extra)

def wait_until(cond, seconds=3.0):
    end = time.monotonic() + seconds
    while not cond():
        assert time.monotonic() < end, "did not happen in time"
        time.sleep(0.01)
PY
}

# py: 標準入力の試験の字を、前置き (pre.py) の後ろに付けて走らせる
py() {
    cat "$BATS_TEST_TMPDIR/pre.py" - > "$BATS_TEST_TMPDIR/test.py"
    timeout 40 python3 -B -I "$BATS_TEST_TMPDIR/test.py" "$ROOT" "$BATS_TEST_TMPDIR"
}

# count: 標準入力の JSON の並びの数
count() {
    python3 -I -c 'import json, sys; print(len(json.load(sys.stdin)))'
}

@test "P-01 SLACK_TEST=1 は 127.0.0.1 の外の向き先を全部断り、名も引かない" {
    py <<'PY'
bases = [None, "", "https://slack.com/api/", "http://slack.com/api/", "https://localhost:1/api/",
         "http://127.0.0.2:1/api/", "http://127.0.0.1@slack.com/api/", "http://slack.com\\@127.0.0.1/api/",
         "http://127.0.0.1.slack.com/api/", "http://[::1]:1/api/", "ftp://127.0.0.1/api/",
         "http://127.0.0.1:1/api/?x=1", "http://127.0.0.1:abc/api/"]
for base in bases:
    os.environ.pop("SLACK_API_BASE", None)
    if base is not None:
        os.environ["SLACK_API_BASE"] = base
    assert fail(slack_api.SlackError, "auth.test").code == "blocked_url", base
for url in ["wss://wss-primary.slack.com/link/?ticket=1", "ws://localhost:1/link", "wss://127.0.0.1@evil.invalid/"]:
    try:
        slack_api.check_url(url)
    except slack_api.SlackError as error:
        assert error.code == "blocked_url"
    else:
        raise AssertionError("allowed " + url)
assert slack_api.check_url("ws://127.0.0.1:5/link/?ticket=a")
assert OUTSIDE == [], OUTSIDE
PY
}

@test "P-02 試験でない時は SLACK_API_BASE を見ず公式だけ、socket は slack.com の下の wss だけ (網には出ない)" {
    py <<'PY'
del os.environ["SLACK_TEST"]
# 試験の印が残ると読みも断る (v1.6・P-13) ので、「試験でない時」は印も外す。呼びの先は下で差し替える
for mark in ("NTFY_DRY_RUN", "__PREFLIGHT_TESTING__", "__INBOX_WATCHER_TESTING__"):
    os.environ.pop(mark, None)
seen = []
slack_api._once = lambda method, base, token, body, timeout: seen.append(base) or {"ok": True}
for base in [None, "http://127.0.0.1:1/api/", "https://evil.invalid/api/", "https://slack.com.evil.invalid/api/"]:
    os.environ.pop("SLACK_API_BASE", None)
    if base:
        os.environ["SLACK_API_BASE"] = base
    assert slack_api.api_base() == "https://slack.com/api/", base
    assert slack_api.call("auth.test")["ok"]
assert seen == ["https://slack.com/api/"] * 4, seen
for url in ["wss://wss-primary.slack.com/link/?ticket=1", "wss://slack.com/link"]:
    assert slack_api.check_url(url) == url
for url in ["https://slack.com/api/", "ws://wss.slack.com/link", "ws://127.0.0.1:1/link", "wss://127.0.0.1/link",
            "wss://evilslack.com/link", "wss://slack.com.evil.invalid/link", "wss://wss.slack.com@evil.invalid/",
            "wss://evil.invalid\\@wss.slack.com/"]:
    try:
        slack_api.check_url(url)
    except slack_api.SlackError as error:
        assert error.code == "blocked_url"
    else:
        raise AssertionError("allowed " + url)
# SLACK_TEST の書き損じは、試験の側 (閉じる側) に倒す
for value in ["true", "yes", "2"]:
    os.environ["SLACK_TEST"] = value
    os.environ["SLACK_API_BASE"] = "https://slack.com/api/"
    assert fail(slack_api.SlackError, "auth.test").code == "blocked_url", value
assert OUTSIDE == [], OUTSIDE
PY
}

@test "P-03 SLACK_TEST=1 で SHOGUN_SECRETS_FILE が無ければ、家の下の置き場を開かない" {
    mkdir -p "$BATS_TEST_TMPDIR/home/.config/multi-agent-shogun"
    cp "$SHOGUN_SECRETS_FILE" "$BATS_TEST_TMPDIR/home/.config/multi-agent-shogun/secrets.env"
    unset SHOGUN_SECRETS_FILE
    HOME="$BATS_TEST_TMPDIR/home" py <<'PY'
config = slack_api.load_config()
assert not any(config.present.values()) and len(config.missing) == 5 and not config.complete
os.environ["SLACK_API_BASE"] = "http://127.0.0.1:1/api/"
assert fail(slack_api.SlackError, "auth.test").code == "no_token"
# 本番の形なら同じ置き場を読む (偽の家)
del os.environ["SLACK_TEST"]
assert slack_api.load_config().complete
PY
}

@test "P-04 秘密の file の読み方は lib/ntfy_auth.sh と同じで、print に値が出ない" {
    cat > "$SHOGUN_SECRETS_FILE" <<'EOF'
# comment
SLACK_BOT_TOKEN=first
export SLACK_BOT_TOKEN="quoted value # kept"
  SLACK_APP_TOKEN='single'
SLACK_OWNER_USER_ID=U1   # trailing comment
SLACK_TEAM_ID=T#1
SLACK_CHANNEL_ID=
OTHER_KEY=zzz
EOF
    printf 'SLACK_CHANNEL_ID=D9\r\n' >> "$SHOGUN_SECRETS_FILE"
    for key in SLACK_BOT_TOKEN SLACK_APP_TOKEN SLACK_OWNER_USER_ID SLACK_TEAM_ID SLACK_CHANNEL_ID; do
        bash -c '. "$1/lib/ntfy_auth.sh"; ntfy_secret_get "$2"' _ "$ROOT" "$key" >> "$BATS_TEST_TMPDIR/bash.out"
    done
    py <<'PY'
c = slack_api.load_config()
got = [c.bot_token, c.app_token, c.owner_user_id, c.team_id, c.channel_id]
assert got == open(TMP + "/bash.out").read().split("\n")[:5], "differs from ntfy_secret_get"
assert got == ["quoted value # kept", "single", "U1", "T#1", "D9"]
shown = repr(c) + str(c) + "%s %r" % (c, [c])
assert not any(v in shown for v in got), "value shown"
assert c.complete and c.missing == []
PY
}

@test "P-05 旗は素の on だけ、send が off なら下も off、呼ぶたびに読み直す" {
    py <<'PY'
path = os.environ["SLACK_SETTINGS_FILE"]
def read(body):
    with open(path, "w") as handle:
        handle.write(body)
    return tuple(slack_api.flags())
def features(send, receive="on", main="on"):
    return f"other: 1\nfeatures:\n  # note\n  slack_send: {send}\n  slack_receive: {receive}\n  slack_main: {main}\nnext:\n  slack_send: on\n"
OFF = (False, False, False)
assert read(features("on")) == (True, True, True)
assert read(features("on   # why")) == (True, True, True)
assert read(features("on", "off", "on")) == (True, False, True)
assert read(features("on", "on", "off")) == (True, True, False)
for value in ["off", "true", "True", "ON", "On", "'on'", '"on"', "yes", "1", "observe", "", "on#x", "on x"]:
    assert read(features(value)) == OFF, value
assert read("features:\n  other: on\n") == OFF
assert read("slack_send: on\n") == OFF
assert read("features:\n  sub:\n    slack_send: on\n") == OFF
assert read("features:\r\n  slack_send: on\r\n") == (True, False, False)
os.unlink(path)
assert tuple(slack_api.flags()) == OFF
os.mkdir(path)
assert tuple(slack_api.flags()) == OFF
PY
}

@test "P-06 ふつうの呼び: 鍵の使い分け・値の送り方・ok:false" {
    py <<'PY'
fs = start()
assert slack_api.call("auth.test")["user_id"] == fake_slack.BOT_USER
assert slack_api.call("apps.connections.open", token_kind="app")["url"].startswith("ws://127.0.0.1:")
ts = slack_api.call("chat.postMessage", post(unfurl_links=False, metadata={"a": "あ"}, thread_ts=None))["ts"]
assert ts == fs.messages()[-1]["ts"]
sent = fs.calls("chat.postMessage")[0]["params"]
assert sent == {"channel": DM, "text": SECRET_TEXT, "unfurl_links": "false", "metadata": '{"a": "あ"}'}, sent
assert [c["token"] for c in fs.calls()] == ["bot", "app", "bot"]
assert fail(slack_api.SlackError, "chat.postMessage", {"channel": "C404", "text": SECRET_TEXT}).code == "channel_not_found"
assert fail(slack_api.SlackError, "apps.connections.open").code == "not_allowed_token_type"
assert fail(slack_api.SlackError, "auth.test", token_kind="user").code == "bad_token_kind"
assert fail(slack_api.SlackError, "../admin").code == "bad_method"
assert OUTSIDE == []
PY
}

@test "P-07 429: Retry-After だけ待って 1 度だけやり直し、60 秒を超えるなら待たずに返す" {
    py <<'PY'
waits = []
slack_api._sleep = waits.append
fs = start({"responses": {"chat.postMessage": [{"status": 429, "retry_after": 7}]}})
assert slack_api.call("chat.postMessage", post())["ok"]
assert waits == [7] and len(fs.calls()) == 2
assert len(fs.messages()) == 1
fs.respond("auth.test", [{"status": 429, "retry_after": 60, "repeat": 2}])
del waits[:]
assert fail(slack_api.RateLimited, "auth.test").retry_after == 60
assert waits == [60] and len(fs.calls("auth.test")) == 2
fs.respond("users.list", [{"status": 429, "retry_after": 61, "repeat": -1}])
del waits[:]
assert fail(slack_api.RateLimited, "users.list").retry_after == 61
assert waits == [] and len(fs.calls("users.list")) == 1
fs.respond("conversations.open", [{"status": 429}, {"error": "ratelimited"}])
del waits[:]
assert fail(slack_api.RateLimited, "conversations.open", {"users": "U1"}).retry_after == 30
assert waits == [30]
# 試験の倍率は待ちにだけ効く
del waits[:]
os.environ["SLACK_TEST_SLEEP_SCALE"] = "0"
fs.respond("auth.test", [{"status": 429, "retry_after": 7}])
assert slack_api.call("auth.test")["ok"] and waits == [0]
PY
}

@test "P-08 500・変な返り・応えない・切れる: 読みは Unreachable、書きは MaybeSent。勝手にやり直さない" {
    py <<'PY'
os.environ["SLACK_TEST_TIMEOUT"] = "0.5"
fs = start()
cases = [({"status": 500}, "http_500"), ({"status": 503}, "http_503"),
         ({"hang": 2}, "timeout"), ({"drop": True}, "connection_lost"),
         ({"truncate": True}, "truncated"), ({"body": "<html>"}, "bad_response"),
         ({"json": [1]}, "bad_response")]
for rule, code in cases:
    for method, params, kind in [("chat.postMessage", post(), slack_api.MaybeSent),
                                 ("conversations.history", {"channel": DM}, slack_api.Unreachable)]:
        before = len(fs.calls(method))
        fs.respond(method, [rule])
        began = time.monotonic()
        assert fail(kind, method, params).code == code, (rule, method)
        assert time.monotonic() - began < 1.5, rule
        assert len(fs.calls(method)) == before + 1, "retried: %s" % rule
assert fs.messages() == []
assert not issubclass(slack_api.MaybeSent, slack_api.Unreachable)
# 相手には入ったが返りが来ない形
fs.respond("chat.postMessage", [{"drop": True, "apply": True}])
fail(slack_api.MaybeSent, "chat.postMessage", post())
assert len(fs.messages()) == 1
PY
}

@test "P-09 ok:false の中の「分からない」は書きだけ MaybeSent、ほかの 4xx は断り" {
    py <<'PY'
fs = start()
for code in ["fatal_error", "internal_error", "request_timeout", "service_unavailable"]:
    fs.respond("chat.postMessage", [{"error": code}])
    assert fail(slack_api.MaybeSent, "chat.postMessage", post()).code == code
    fs.respond("auth.test", [{"error": code}])
    assert fail(slack_api.SlackError, "auth.test").code == code
fs.respond("chat.postMessage", [{"status": 404}, {"status": 302}, {"error": "<b>" + SECRET_TEXT}])
assert fail(slack_api.SlackError, "chat.postMessage", post()).code == "http_404"
assert fail(slack_api.SlackError, "chat.postMessage", post()).code == "http_302"
assert fail(slack_api.SlackError, "chat.postMessage", post()).code == "unknown_error"
PY
}

@test "P-10 相手が居なければ書きでも Unreachable (送っていないと言える)" {
    py <<'PY'
spare = socket.socket()
spare.bind(("127.0.0.1", 0))
os.environ["SLACK_API_BASE"] = "http://127.0.0.1:%d/api/" % spare.getsockname()[1]
assert fail(slack_api.Unreachable, "chat.postMessage", post()).code == "connect_failed"
assert OUTSIDE == []
PY
}

@test "P-11 壊れた鍵と送れない字は、字を出さずに断る。標準の出力にも何も出ない" {
    py <<'PY' > "$BATS_TEST_TMPDIR/out" 2> "$BATS_TEST_TMPDIR/err" || { cat "$BATS_TEST_TMPDIR/err"; false; }
fs = start()
token = fake_slack.fake_tokens()["bot"]
for broken in [token + "\x01", token + "é", token + " x", token + "\rX"]:
    with open(os.environ["SHOGUN_SECRETS_FILE"], "w", encoding="utf-8") as handle:
        handle.write("SLACK_BOT_TOKEN=" + broken + "\n")
    assert fail(slack_api.SlackError, "auth.test").code == "bad_token"
fs.write_secrets(os.environ["SHOGUN_SECRETS_FILE"])
assert fail(slack_api.SlackError, "chat.postMessage", post(text=SECRET_TEXT + "\udcff")).code == "bad_params"
assert fs.calls() == []
PY
    [ ! -s "$BATS_TEST_TMPDIR/out" ]
    [ ! -s "$BATS_TEST_TMPDIR/err" ]
}

@test "P-12 sent.jsonl: 投稿の番号と刻だけ・7 日で落とす・書けなくても投稿は成る" {
    export SLACK_STATE_DIR="$BATS_TEST_TMPDIR/state/slack"
    py <<'PY'
import json
fs = start()
path = slack_api.sent_log_path()
assert path == os.environ["SLACK_STATE_DIR"] + "/sent.jsonl"
ts = slack_api.call("chat.postMessage", post())["ts"]
rows = [json.loads(line) for line in open(path)]
assert [sorted(r) for r in rows] == [["at", "ts"]] and rows[0]["ts"] == ts
assert abs(rows[0]["at"] - time.time()) < 5
assert SECRET_TEXT not in open(path).read()
assert os.stat(path).st_mode & 0o777 == 0o600
with open(path, "w") as handle:
    handle.write(json.dumps({"ts": "1.1", "at": int(time.time()) - 8 * 86400}) + "\n")
    handle.write(json.dumps({"ts": "2.2", "at": int(time.time()) - 6 * 86400}) + "\n")
    handle.write('{"ts": "3.3", "at"')
second = slack_api.call("chat.postMessage", post())["ts"]
assert [json.loads(line)["ts"] for line in open(path)] == ["2.2", second]
# 成らなかった投稿と、投稿でない呼びは足さない
fs.respond("chat.postMessage", [{"drop": True, "apply": True}])
fail(slack_api.MaybeSent, "chat.postMessage", post())
slack_api.call("auth.test")
assert len(open(path).readlines()) == 2
# 錠を持たれていても 1 秒ほどで返り、投稿は成る
import fcntl
held = os.open(path + ".lock", os.O_WRONLY)
fcntl.flock(held, fcntl.LOCK_EX)
began = time.monotonic()
assert slack_api.call("chat.postMessage", post())["ok"]
assert 0.9 < time.monotonic() - began < 3 and len(open(path).readlines()) == 2
os.close(held)
# 置き場が file で作れない
os.environ["SLACK_STATE_DIR"] = os.environ["SHOGUN_SECRETS_FILE"] + "/x"
assert slack_api.call("chat.postMessage", post())["ok"]
PY
}

@test "P-13 試験の印が在り SLACK_TEST が無い時は、書きも読みも断る" {
    py <<'PY'
del os.environ["SLACK_TEST"], os.environ["NTFY_DRY_RUN"]
seen = []
slack_api._once = lambda method, *rest: seen.append(method) or {"ok": True}
slack_api.sent_log_path = lambda: None
methods = ["chat.postMessage", "chat.update", "chat.delete", "reactions.add",
           "conversations.history", "conversations.replies", "auth.test", "apps.connections.open"]
for name, value in [("NTFY_DRY_RUN", "1"), ("NTFY_DRY_RUN", "true"), ("__PREFLIGHT_TESTING__", "1"),
                    ("__INBOX_WATCHER_TESTING__", "1")]:
    os.environ[name] = value
    for method in methods:
        assert fail(slack_api.SlackError, method, post()).code == "blocked_in_test", (name, method)
    assert seen == [], seen
    del os.environ[name]
assert slack_api.call("chat.postMessage", post())["ok"] and seen == ["chat.postMessage"]
PY
}

@test "P-14 max_wait で待ちの上限を下げられる。reactions.add は 2 度目が already_reacted、切れたら Unreachable" {
    py <<'PY'
waits = []
slack_api._sleep = waits.append
fs = start({"responses": {"auth.test": [{"status": 429, "retry_after": 5}]}})
try:
    slack_api.call("auth.test", max_wait=3)
except slack_api.RateLimited as error:
    assert error.retry_after == 5
else:
    raise AssertionError("waited")
assert waits == [] and len(fs.calls()) == 1
ts = fs.post(text="hi")["ts"]
react = {"channel": DM, "timestamp": ts, "name": "eyes"}
assert slack_api.call("reactions.add", react)["ok"]
assert fail(slack_api.SlackError, "reactions.add", react).code == "already_reacted"
assert fail(slack_api.SlackError, "reactions.add", dict(react, timestamp="1.0")).code == "message_not_found"
assert fail(slack_api.SlackError, "reactions.add", dict(react, name=":eyes:")).code == "invalid_name"
row = slack_api.call("conversations.history", {"channel": DM})["messages"][0]
assert row["reactions"] == [{"name": "eyes", "users": [fake_slack.BOT_USER], "count": 1}]
fs.respond("reactions.add", [{"drop": True}])
assert fail(slack_api.Unreachable, "reactions.add", react).code == "connection_lost"
PY
}

@test "F-01 Socket Mode: hello・合図・受け取りの返事・同じ物を 2 度・順・別の人・bot・編集・削除" {
    py <<'PY'
fs = start()
url = slack_api.call("apps.connections.open", token_kind="app")["url"]
ws = fake_slack.WsClient(slack_api.check_url(url))
assert ws.recv_json()["type"] == "hello"
def event():
    envelope = ws.recv_json()
    ws.ack(envelope["envelope_id"])
    return envelope
ts = fs.post(text="a < b & c")["ts"]
first = event()
assert first["payload"]["event"]["text"] == "a &lt; b &amp; c"
assert (first["payload"]["event"]["user"], first["payload"]["team_id"], first["payload"]["event"]["channel"]) \
    == (fake_slack.OWNER, fake_slack.TEAM, DM)
fs.emit(ts=ts, same_envelope=True)
assert event()["envelope_id"] == first["envelope_id"]
fs.emit(ts=ts)
again = event()
assert again["envelope_id"] != first["envelope_id"] and again["payload"]["event"]["ts"] == ts
a, b = fs.post(text="a", emit=False)["ts"], fs.post(text="b", emit=False)["ts"]
fs.emit(ts=b); fs.emit(ts=a, after=0.1)
assert [event()["payload"]["event"]["ts"] for _ in (1, 2)] == [b, a]
fs.post(who="other"); assert event()["payload"]["event"]["user"] == fake_slack.OTHER
fs.post(who="bot"); assert event()["payload"]["event"]["bot_id"] == fake_slack.BOT_ID
fs.post(who="app_as_owner")
got = event()["payload"]["event"]
assert got["user"] == fake_slack.OWNER and got["app_id"] and got["bot_id"]
fs.edit(ts=ts, text="new")
changed = event()["payload"]["event"]
assert (changed["subtype"], changed["message"]["ts"], changed["message"]["text"]) == ("message_changed", ts, "new")
fs.delete(ts=a)
assert event()["payload"]["event"]["deleted_ts"] == a
# 投稿した文の合図は自分にも来る
posted = slack_api.call("chat.postMessage", post())["ts"]
assert event()["payload"]["event"]["ts"] == posted
# 偽の側は合図を送った後で送った記録を書くので、受け取りが先に揃う事がある。両方が 11 になるまで待ち、並びを問わずに比べる
wait_until(lambda: len(fs.acks()) == 11 and len(fs.sent()) == 11)
assert sorted(x["envelope_id"] for x in fs.acks()) == sorted(x["envelope_id"] for x in fs.sent())
assert OUTSIDE == []
PY
}

@test "F-02 切る (予告あり・なし)・黙る (ping に答える・答えない)・新しいつなぎ・札は 1 回だけ" {
    py <<'PY'
fs = start({"server_ping": 0.1})
def connect():
    ws = fake_slack.WsClient(slack_api.call("apps.connections.open", token_kind="app")["url"])
    assert ws.recv_json()["type"] == "hello"
    return ws
ws = connect()
assert ws.recv(2)[0] == 0x9                                   # 偽の側の ping
fs.disconnect(warning=True, delay=0.2)
note = ws.recv_json()
assert (note["type"], note["reason"]) == ("disconnect", "warning")
assert ws.recv_json() is None                                  # 予告の後に閉じる
ws = connect()
fs.disconnect(warning=False)
assert ws.recv_json() is None
for mode, answers in [("pong", True), ("nopong", False)]:
    ws = connect()
    fs.silent(mode=mode)
    time.sleep(0.15)
    ws.sock.settimeout(0.05)
    try:
        while ws.sock.recv(4096):                              # 黙る前の ping を読み捨てる
            pass
    except TimeoutError:
        pass
    ws.stream = ws.sock.makefile("rb")
    assert fs.post(text="lost")["ts"]
    assert fs.sent()[-1]["conn"] is None, "a silent connection got an event"
    ws.send(0x9, b"mine")
    try:
        frame = ws.recv(0.5)
    except TimeoutError:
        frame = None
    assert (frame == (0xA, b"mine")) is answers, (mode, frame)
    ws.close()
ws = connect()                                                  # future でなければ次は普通
fs.post(text="seen")
assert ws.recv_json()["payload"]["event"]["text"] == "seen"
url = slack_api.call("apps.connections.open", token_kind="app")["url"]
fake_slack.WsClient(url).close()
try:
    fake_slack.WsClient(url)
except ConnectionError:
    pass
else:
    raise AssertionError("ticket reused")
PY
}

@test "F-03 history と replies: 新しい順と古い順・頁送り・oldest・latest_reply・止まっていた間の文" {
    py <<'PY'
fs = start({"page_size": 2, "messages": [
    {"text": "old head", "age": 9 * 86400, "replies": [{"text": "late reply", "age": 30}]},
    {"text": "m1", "age": 300}, {"text": "m2", "who": "bot", "age": 200}, {"text": "m3", "age": 100}]})
def history(**extra):
    out, cursor = [], None
    while True:
        r = slack_api.call("conversations.history", dict({"channel": DM, "limit": 200, "cursor": cursor}, **extra))
        out += r["messages"]
        cursor = (r.get("response_metadata") or {}).get("next_cursor")
        assert r["has_more"] is bool(cursor)
        if not cursor:
            return out
rows = history()
assert [m["text"] for m in rows] == ["m3", "m2", "m1", "old head"]
assert len(fs.calls("conversations.history")) == 2
head = rows[-1]
assert head["reply_count"] == 1 and head["latest_reply"] > rows[0]["ts"] and head["thread_ts"] == head["ts"]
assert [m["text"] for m in history(oldest=rows[1]["ts"])] == ["m3"]
assert [m["text"] for m in history(oldest=rows[1]["ts"], inclusive=True)] == ["m3", "m2"]
thread = slack_api.call("conversations.replies", {"channel": DM, "ts": head["ts"], "oldest": rows[0]["ts"]})
assert [m["text"] for m in thread["messages"]] == ["old head", "late reply"]
assert fail(slack_api.SlackError, "conversations.replies", {"channel": DM, "ts": "1.0"}).code == "thread_not_found"
fs.latest_reply = False
assert "latest_reply" not in history()[-1]
PY
}

@test "F-04 台本: 順に使い、尽きたら普通。delay は待ってから普通に返す" {
    py <<'PY'
fs = start({"responses": {"auth.test": [{"error": "one"}, {"ok": True}, {"error": "two", "repeat": 2}]}})
seen = []
for _ in range(6):
    try:
        slack_api.call("auth.test"); seen.append("ok")
    except slack_api.SlackError as error:
        seen.append(error.code)
assert seen == ["one", "ok", "two", "two", "ok", "ok"], seen
fs.respond("auth.test", [{"delay": 0.3}])
began = time.monotonic()
assert slack_api.call("auth.test")["ok"] and time.monotonic() - began >= 0.3
assert fail(slack_api.SlackError, "admin.users.list").code == "unknown_method"
PY
}

@test "F-05 CLI: 同時に 2 つ起きてぶつからず、ctl で動き、stop で終わる。鍵は記録に残らない" {
    local a="$BATS_TEST_TMPDIR/a" b="$BATS_TEST_TMPDIR/b"
    python3 -B -I "$FAKE" serve --dir "$a" 3>&- &
    local pid_a=$!
    python3 -B -I "$FAKE" serve --dir "$b" 3>&- &
    local pid_b=$!
    python3 -B -I "$FAKE" wait --dir "$a"
    python3 -B -I "$FAKE" wait --dir "$b"
    [ "$(cat "$a/base_url")" != "$(cat "$b/base_url")" ]
    SLACK_API_BASE="$(cat "$a/base_url")" py <<'PY'
assert slack_api.call("chat.postMessage", post())["ok"]
PY
    python3 -B -I "$FAKE" ctl --dir "$a" post '{"text":"from ctl","emit":false}' | grep -q '"ts"'
    run python3 -B -I "$FAKE" ctl --dir "$a" calls '{"method":"chat.postMessage"}'
    [ "$status" -eq 0 ]
    [ "$(echo "$output" | count)" -eq 1 ]
    run python3 -B -I "$FAKE" ctl --dir "$a" nonsense
    [ "$status" -eq 1 ]
    [ "$(python3 -B -I "$FAKE" ctl --dir "$b" calls | count)" -eq 0 ]
    python3 -B -I "$FAKE" ctl --dir "$a" stop
    python3 -B -I "$FAKE" ctl --dir "$b" stop
    wait "$pid_a"
    wait "$pid_b"
    grep -q '"k": "call"' "$a/records.jsonl"
    ! grep -qE 'xox|xapp|Bearer' "$a/records.jsonl" || false
}

@test "F-06 親が消える・置き場が消える・上限の刻、のどれでも自分で終わる" {
    local d="$BATS_TEST_TMPDIR/orphan"
    bash -c 'python3 -B -I "$1" serve --dir "$2" >/dev/null 2>&1 3>&- & echo $! > "$2.pid"; python3 -B -I "$1" wait --dir "$2"' _ "$FAKE" "$d" 3>&-
    local n=0
    while ps -p "$(cat "$d.pid")" -o pid= >/dev/null 2>&1; do
        sleep 0.1; n=$((n + 1)); [ "$n" -lt 50 ]
    done
    d="$BATS_TEST_TMPDIR/aged"
    python3 -B -I "$FAKE" serve --dir "$d" --max-seconds 1 3>&- &
    local pid=$!
    python3 -B -I "$FAKE" wait --dir "$d"
    local began=$SECONDS
    wait "$pid"
    [ $((SECONDS - began)) -lt 5 ]
    d="$BATS_TEST_TMPDIR/gone"
    python3 -B -I "$FAKE" serve --dir "$d" 3>&- &
    pid=$!
    python3 -B -I "$FAKE" wait --dir "$d"
    mv "$d/base_url" "$d/base_url.moved"
    began=$SECONDS
    wait "$pid"
    [ $((SECONDS - began)) -lt 5 ]
}

@test "F-07 echo off・印の無い他のアプリ・team の欄・送った字の置き換え・返事を消した頭" {
    py <<'PY'
fs = start({"echo": False})
ws = fake_slack.WsClient(slack_api.call("apps.connections.open", token_kind="app")["url"])
assert ws.recv_json()["type"] == "hello"
posted = slack_api.call("chat.postMessage", post(text="&lt;a&gt; & <!here>"))["ts"]
time.sleep(0.2)
assert fs.sent() == [], "echo was off"
# 読みの字: API で送った字は置き換えを保ち、素の & だけ直る
rows = slack_api.call("conversations.history", {"channel": DM})["messages"]
assert rows[0]["text"] == "&lt;a&gt; &amp; <!here>" and "team" not in rows[0]
fs.post(who="app_unmarked")
got = ws.recv_json()["payload"]
assert got["event"]["user"] == fake_slack.OWNER and got["team_id"] == fake_slack.TEAM
assert not {"bot_id", "app_id", "bot_profile", "subtype", "team"} & set(got["event"])
fs.post(team="T0ELSEWHERE")
got = ws.recv_json()["payload"]
assert got["team_id"] == "T0ELSEWHERE" == got["event"]["team"]
fs.post(text="<https://a.invalid|label>", raw=True)
assert ws.recv_json()["payload"]["event"]["text"] == "<https://a.invalid|label>"
reply = fs.post(thread_ts=posted, emit=False)["ts"]
fs.delete(ts=reply)
head = [m for m in slack_api.call("conversations.history", {"channel": DM})["messages"] if m["ts"] == posted][0]
assert head["thread_ts"] == posted and "reply_count" not in head
def hello():
    client = fake_slack.WsClient(slack_api.call("apps.connections.open", token_kind="app")["url"])
    count = client.recv_json()["num_connections"]
    return client, count
second, count = hello()
assert count == 2, count                                    # ws と合わせて 2 本
fs.num_connections(value=5)
assert hello()[1] == 5
fs.num_connections()
assert hello()[1] >= 2
history = slack_api.call("conversations.history", {"channel": DM})["messages"]
assert not {"team", "channel"} & {key for m in history for key in m if m["ts"] == posted}
other = fake_slack.FakeSlack({"message_team": True, "num_connections": 3})
assert other.hello_count == 3
other.post(emit=False)
assert other.messages()[0]["team"] == fake_slack.TEAM
other.stop()
PY
}
