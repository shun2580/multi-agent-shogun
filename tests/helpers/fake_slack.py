#!/usr/bin/env python3
"""fake_slack.py — a stand-in for Slack on 127.0.0.1, for tests only (cmd_556).

Web API over HTTP and Socket Mode over ws:// on one free port. Standard library
only. A scenario (JSON) decides what is answered; every call, acknowledgement,
envelope and connection is recorded.

CLI:  serve --dir D [--scenario F] [--max-seconds 120] [--no-parent-watch]
      wait --dir D
      ctl --dir D <action> ['<json>']
      secrets <path>
Python:  with FakeSlack(scenario) as fake: fake.base_url, fake.post(text=...)
Usage in full: fake_slack_usage.md
"""

import argparse
import base64
import collections
import hashlib
import http.client
import http.server
import json
import os
import re
import signal
import socket
import socketserver
import struct
import sys
import threading
import time
import urllib.parse
import uuid

TEAM = "T0FAKETEAM"
OWNER = "U0OWNER001"
OTHER = "U0OTHER001"
BOT_USER = "U0BOT00001"
BOT_ID = "B0FAKEBOT1"
APP_ID = "A0FAKEAPP1"
DM = "D0FAKEDM01"
OTHER_DM = "D0FAKEDM02"

_WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def fake_tokens():
    """Built at run time: no file may hold a string shaped like a real token."""
    tail = "-fake-" + "0" * 24
    return {"bot": "xo" + "xb" + tail, "app": "xa" + "pp" + tail}


def write_secrets(path):
    tokens = fake_tokens()
    lines = [
        "SLACK_BOT_TOKEN=" + tokens["bot"],
        "SLACK_APP_TOKEN=" + tokens["app"],
        "SLACK_OWNER_USER_ID=" + OWNER,
        "SLACK_TEAM_ID=" + TEAM,
        "SLACK_CHANNEL_ID=" + DM,
    ]
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as handle:
        handle.write("\n".join(lines) + "\n")


def _escape(text):
    # Slack stores and returns these three characters escaped
    return str(text).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def _api_text(text):
    # a text sent through the API keeps its escapes; only a bare & is turned
    return re.sub(r"&(?!amp;|lt;|gt;)", "&amp;", str(text))


def _ws_frame(opcode, payload, mask=False):
    head = bytearray([0x80 | opcode])
    size = len(payload)
    bit = 0x80 if mask else 0
    if size < 126:
        head.append(bit | size)
    elif size < 65536:
        head.append(bit | 126)
        head += struct.pack("!H", size)
    else:
        head.append(bit | 127)
        head += struct.pack("!Q", size)
    if mask:
        key = os.urandom(4)
        head += key
        payload = bytes(b ^ key[i % 4] for i, b in enumerate(payload))
    return bytes(head) + payload


def _ws_read(stream):
    """(fin, opcode, payload) or None when the peer is gone."""
    def need(count):
        data = stream.read(count)
        if data is None or len(data) < count:
            raise EOFError
        return data
    try:
        first, second = need(2)
        size = second & 0x7F
        if size == 126:
            size = struct.unpack("!H", need(2))[0]
        elif size == 127:
            size = struct.unpack("!Q", need(8))[0]
        if size > 4 * 1024 * 1024:
            return None
        key = need(4) if second & 0x80 else None
        payload = need(size) if size else b""
    except (EOFError, OSError, ValueError):
        return None
    if key:
        payload = bytes(b ^ key[i % 4] for i, b in enumerate(payload))
    return bool(first & 0x80), first & 0x0F, payload


class _Conn:
    def __init__(self, number, sock, silent):
        self.number = number
        self.sock = sock
        self.silent = silent          # None, "pong" or "nopong"
        self.lock = threading.Lock()
        self.open = True
        self.closing = False
        self.record = {"conn": number, "opened": time.time(), "closed": None,
                       "closed_by": None, "pings": 0}

    def frame(self, opcode, payload):
        with self.lock:
            if not self.open:
                return False
            try:
                self.sock.sendall(_ws_frame(opcode, payload))
            except OSError:
                return False
            return True

    def cut(self, by, polite=False):
        self.closing = True
        if polite and not self.silent:
            self.frame(0x8, struct.pack("!H", 1000))
        with self.lock:
            if self.record["closed_by"] is None:
                self.record["closed_by"] = by
            try:
                self.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


class _Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    request_queue_size = 64

    def server_bind(self):
        # HTTPServer asks for the host's name here; no lookup is wanted
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def handle_error(self, request, client_address):
        pass                           # a client that went away is not news


class FakeSlack:
    def __init__(self, scenario=None, record_dir=None, port=0):
        scenario = scenario or {}
        self.lock = threading.RLock()
        self.stopping = threading.Event()
        self.record_path = os.path.join(record_dir, "records.jsonl") if record_dir else None
        self.page_size = int(scenario.get("page_size", 200))
        self.echo = bool(scenario.get("echo", True))
        self.latest_reply = bool(scenario.get("latest_reply", True))
        self.is_limited = bool(scenario.get("is_limited", False))
        # the official samples of history and message events carry no "team"
        self.message_team = bool(scenario.get("message_team", False))
        self.server_ping = float(scenario.get("server_ping", 5))
        # None: hello counts the connections really open here
        self.hello_count = scenario.get("num_connections")
        self.future_silent = None
        self.rules = collections.defaultdict(collections.deque)
        self.store = []                # messages, any channel
        self.tickets = set()
        self.conns = []
        self._calls, self._acks, self._sent = [], [], []
        self._last_ts = 0
        self._events = 0
        for method, rules in scenario.get("responses", {}).items():
            self.respond(method=method, rules=rules)
        for item in scenario.get("messages", []):
            item = dict(item)
            replies = item.pop("replies", [])
            parent = self.post(emit=False, **item)["ts"]
            for reply in replies:
                self.post(emit=False, thread_ts=parent, **reply)
        self.server = _Server(("127.0.0.1", port), _Handler)
        self.server.fake = self
        self.port = self.server.server_address[1]
        self.base_url = f"http://127.0.0.1:{self.port}/api/"
        self.threads = []

    # ---- lifetime -------------------------------------------------------
    def start(self):
        for target in (self.server.serve_forever, self._pinger):
            thread = threading.Thread(target=target, daemon=True)
            thread.start()
            self.threads.append(thread)
        return self

    def stop(self):
        if self.stopping.is_set():
            return
        self.stopping.set()
        with self.lock:
            conns = list(self.conns)
        for conn in conns:
            conn.cut("stop")
        if self.threads:
            self.server.shutdown()
        self.server.server_close()

    def __enter__(self):
        return self.start()

    def __exit__(self, *exc):
        self.stop()

    def write_secrets(self, path):
        write_secrets(path)

    def _record(self, kind, row):
        if not self.record_path:
            return
        try:
            with open(self.record_path, "a", encoding="utf-8") as handle:
                handle.write(json.dumps(dict(row, k=kind), ensure_ascii=False) + "\n")
        except OSError:
            pass

    def _pinger(self):
        if self.server_ping <= 0:
            return
        while not self.stopping.wait(self.server_ping):
            with self.lock:
                conns = [c for c in self.conns if c.open and not c.silent]
            for conn in conns:
                conn.frame(0x9, b"fake")

    # ---- messages -------------------------------------------------------
    def _new_ts(self, age=None):
        with self.lock:
            if age is None:
                micro = max(int(time.time() * 1e6), self._last_ts + 1)
                self._last_ts = micro
            else:
                micro = int((time.time() - float(age)) * 1e6)
            used = {m["ts"] for m in self.store}
            while f"{micro // 1000000}.{micro % 1000000:06d}" in used:
                micro += 1
            return f"{micro // 1000000}.{micro % 1000000:06d}"

    def _find(self, ts):
        for message in self.store:
            if message["ts"] == ts and not message.get("_deleted"):
                return message
        raise ValueError("no such message")

    def post(self, text="", thread_ts=None, who="owner", emit=True, age=None, ts=None,
             subtype=None, channel=None, team=None, files=None, extra=None, raw=False):
        """Add a message (a reply with thread_ts) and, with emit, send its event.

        The text is escaped as Slack escapes what a person typed; raw keeps it
        as given (to make <https://...|label> and the like).
        """
        with self.lock:
            message = {"type": "message", "text": str(text) if raw else _escape(text)}
            if who in ("owner", "app_unmarked"):
                # app_unmarked: another app writing in the owner's name leaving no
                # mark — if Slack does that, nothing tells it from the owner
                message["user"] = OWNER
            elif who == "other":
                message["user"] = OTHER
            elif who == "slackbot":
                message["user"] = "USLACKBOT"
            elif who == "bot":
                message.update(user=BOT_USER, bot_id=BOT_ID, app_id=APP_ID,
                               bot_profile={"id": BOT_ID, "app_id": APP_ID, "team_id": TEAM})
            elif who == "app_as_owner":
                message.update(user=OWNER, bot_id="B0OTHERAPP", app_id="A0OTHERAPP",
                               bot_profile={"id": "B0OTHERAPP", "app_id": "A0OTHERAPP",
                                            "team_id": TEAM})
            else:
                raise ValueError("unknown who")
            message["ts"] = ts or self._new_ts(age)
            if thread_ts:
                message["thread_ts"] = thread_ts
                try:
                    message["parent_user_id"] = self._find(thread_ts).get("user")
                except ValueError:
                    pass
            if subtype:
                message["subtype"] = subtype
            if files:
                message["files"] = files
            message.update(extra or {})
            message["_channel"] = channel or DM
            message["_team"] = team or TEAM
            if team:
                message["team"] = team
            elif self.message_team:
                message["team"] = TEAM
            self.store.append(message)
            if thread_ts:
                for other in self.store:
                    if other["ts"] == thread_ts:
                        other["_threaded"] = True
        if emit:
            self.emit(ts=message["ts"])
        return {"ts": message["ts"]}

    def _public(self, message):
        return {k: v for k, v in message.items() if not k.startswith("_")}

    def _event_of(self, message):
        event = self._public(message)
        event.update(channel=message["_channel"], channel_type="im", event_ts=message["ts"])
        return event

    def _envelope(self, event, envelope_id=None, team=None):
        with self.lock:
            self._events += 1
            number = self._events
        return {
            "type": "events_api", "envelope_id": envelope_id or str(uuid.uuid4()),
            "accepts_response_payload": False, "retry_attempt": 0, "retry_reason": "",
            "payload": {
                "token": "fake-verification", "team_id": team or TEAM,
                "api_app_id": APP_ID, "type": "event_callback",
                "event_id": f"Ev{number:08d}", "event_time": int(time.time()),
                "authorizations": [{"team_id": TEAM, "user_id": BOT_USER, "is_bot": True}],
                "event": event,
            },
        }

    def emit(self, ts, same_envelope=False, after=0):
        """Send the event of a stored message (again)."""
        with self.lock:
            message = self._find(ts)
            envelope_id = message.get("_envelope") if same_envelope else None
            envelope = self._envelope(self._event_of(message), envelope_id, message["_team"])
            message["_envelope"] = envelope["envelope_id"]
        return self._later(envelope, after)

    def edit(self, ts, text, after=0):
        with self.lock:
            message = self._find(ts)
            previous = self._public(message)
            message["text"] = _escape(text)
            stamp = self._new_ts()
            message["edited"] = {"user": message.get("user"), "ts": stamp}
            event = {"type": "message", "subtype": "message_changed", "hidden": True,
                     "channel": message["_channel"], "channel_type": "im",
                     "ts": stamp, "event_ts": stamp,
                     "message": self._public(message), "previous_message": previous}
        return self._later(self._envelope(event, team=message["_team"]), after)

    def delete(self, ts, after=0):
        with self.lock:
            message = self._find(ts)
            message["_deleted"] = True
            stamp = self._new_ts()
            event = {"type": "message", "subtype": "message_deleted", "hidden": True,
                     "channel": message["_channel"], "channel_type": "im",
                     "ts": stamp, "event_ts": stamp, "deleted_ts": ts,
                     "previous_message": self._public(message)}
        return self._later(self._envelope(event, team=message["_team"]), after)

    def send(self, envelope, after=0):
        return self._later(envelope, after)

    def _later(self, envelope, after):
        if after:
            timer = threading.Timer(float(after), self._deliver, (envelope,))
            timer.daemon = True
            timer.start()
            return {"envelope_id": envelope.get("envelope_id"), "conn": None, "scheduled": True}
        return self._deliver(envelope)

    def _deliver(self, envelope):
        """To the newest connection that is not silent. With none, it is lost."""
        if self.stopping.is_set():
            return {"envelope_id": envelope.get("envelope_id"), "conn": None}
        with self.lock:
            targets = [c for c in self.conns if c.open and not c.silent and not c.closing]
        number = None
        payload = json.dumps(envelope, ensure_ascii=False).encode("utf-8")
        for conn in reversed(targets):
            if conn.frame(0x1, payload):
                number = conn.number
                break
        event = (envelope.get("payload") or {}).get("event") or {}
        row = {"t": time.time(), "mono": time.monotonic(), "conn": number,
               "envelope_id": envelope.get("envelope_id"), "type": envelope.get("type"),
               "ts": event.get("ts")}
        with self.lock:
            self._sent.append(row)
        self._record("sent", row)
        return {"envelope_id": row["envelope_id"], "conn": number}

    # ---- socket control -------------------------------------------------
    def disconnect(self, warning=True, reason="warning", delay=1.0):
        with self.lock:
            conns = [c for c in self.conns if c.open]
        if not warning:
            for conn in conns:
                conn.cut("server_abrupt")
            return {"conns": [c.number for c in conns]}
        note = json.dumps({"type": "disconnect", "reason": reason,
                           "debug_info": {"host": "fake"}}).encode()
        for conn in conns:
            if not conn.silent:
                conn.frame(0x1, note)
            conn.closing = True            # new events go to the next connection
            timer = threading.Timer(float(delay), conn.cut, ("server", True))
            timer.daemon = True
            timer.start()
        return {"conns": [c.number for c in conns]}

    def silent(self, mode="pong", future=False):
        if mode not in ("pong", "nopong", "off"):
            raise ValueError("mode is pong, nopong or off")
        value = None if mode == "off" else mode
        with self.lock:
            self.future_silent = value if future or value is None else None
            conns = [c for c in self.conns if c.open]
            for conn in conns:
                conn.silent = value
        return {"conns": [c.number for c in conns]}

    def num_connections(self, value=None):
        """The number later hello messages report (None: the real count)."""
        self.hello_count = None if value is None else int(value)
        return {"num_connections": self.hello_count}

    # ---- records --------------------------------------------------------
    def calls(self, method=None):
        with self.lock:
            return [dict(c) for c in self._calls if method in (None, c["method"])]

    def acks(self):
        with self.lock:
            return [dict(a) for a in self._acks]

    def sent(self):
        with self.lock:
            return [dict(s) for s in self._sent]

    def connections(self):
        with self.lock:
            return [dict(c.record) for c in self.conns]

    def messages(self):
        with self.lock:
            return [dict(self._public(m), channel=m["_channel"],
                         deleted=bool(m.get("_deleted"))) for m in self.store]

    def respond(self, method, rules):
        with self.lock:
            for rule in rules:
                rule = dict(rule)
                rule["repeat"] = int(rule.get("repeat", 1))
                self.rules[method].append(rule)
        return {"queued": len(self.rules[method])}

    def _next_rule(self, method):
        with self.lock:
            queue = self.rules.get(method)
            if not queue:
                return {}
            rule = queue[0]
            if rule["repeat"] > 0:
                rule["repeat"] -= 1
                if rule["repeat"] == 0:
                    queue.popleft()
            return dict(rule)

    # ---- Web API --------------------------------------------------------
    def api(self, method, params, token):
        need = "app" if method == "apps.connections.open" else "bot"
        handler = getattr(self, "_m_" + method.replace(".", "_"), None)
        if handler is None:
            return {"ok": False, "error": "unknown_method"}
        if token == "none":
            return {"ok": False, "error": "not_authed"}
        if token == "bad":
            return {"ok": False, "error": "invalid_auth"}
        if token != need:
            return {"ok": False, "error": "not_allowed_token_type"}
        try:
            return handler(params)
        except (ValueError, KeyError):
            return {"ok": False, "error": "invalid_arguments"}

    def _m_auth_test(self, params):
        return {"ok": True, "url": "https://fake.invalid/", "team": "fake", "user": "bot",
                "team_id": TEAM, "user_id": BOT_USER, "bot_id": BOT_ID}

    def _m_apps_connections_open(self, params):
        ticket = str(uuid.uuid4())
        with self.lock:
            self.tickets.add(ticket)
        return {"ok": True,
                "url": f"ws://127.0.0.1:{self.port}/link/?ticket={ticket}&app_id={APP_ID}"}

    def _m_conversations_open(self, params):
        users = params.get("users", "")
        if not users:
            return {"ok": False, "error": "users_list_not_supplied"}
        return {"ok": True, "channel": {"id": DM if users == OWNER else OTHER_DM}}

    def _m_users_list(self, params):
        def member(ident, name, bot):
            return {"id": ident, "team_id": TEAM, "name": name, "deleted": False,
                    "is_bot": bot, "is_app_user": False, "profile": {}}
        return {"ok": True, "members": [
            member("USLACKBOT", "slackbot", False), member(OWNER, "owner", False),
            member(OTHER, "other", False), member(BOT_USER, "bot", True)],
            "response_metadata": {"next_cursor": ""}}

    def _channel(self, value):
        if value == OWNER:
            return DM
        if value in (DM, OTHER_DM):
            return value
        return None

    def _with_thread_fields(self, message):
        out = self._public(message)
        replies = sorted((m for m in self.store
                          if m.get("thread_ts") == message["ts"] and m["ts"] != message["ts"]
                          and not m.get("_deleted")), key=lambda m: float(m["ts"]))
        if message.get("_threaded"):     # stays so after every reply is deleted
            out["thread_ts"] = message["ts"]
        if replies:
            users = list(dict.fromkeys(m.get("user") for m in replies))
            out.update(thread_ts=message["ts"], reply_count=len(replies),
                       reply_users=users[:5], reply_users_count=len(users))
            if self.latest_reply:
                out["latest_reply"] = replies[-1]["ts"]
        return out

    def _window(self, rows, params):
        oldest = float(params.get("oldest") or 0)
        latest = float(params.get("latest") or 0)
        inclusive = str(params.get("inclusive", "")).lower() in ("true", "1")

        def within(message):
            ts = float(message["ts"])
            if oldest and (ts < oldest or (ts == oldest and not inclusive)):
                return False
            if latest and (ts > latest or (ts == latest and not inclusive)):
                return False
            return True
        return [m for m in rows if within(m)]

    def _page(self, rows, params, default):
        limit = max(1, min(int(params.get("limit") or default), self.page_size))
        cursor = params.get("cursor")
        start = int(base64.b64decode(cursor).decode().split(":")[1]) if cursor else 0
        page = rows[start:start + limit]
        out = {"ok": True, "messages": [self._with_thread_fields(m) for m in page],
               "has_more": start + limit < len(rows)}
        if out["has_more"]:
            out["response_metadata"] = {
                "next_cursor": base64.b64encode(f"next:{start + limit}".encode()).decode()}
        if self.is_limited:
            out["is_limited"] = True
        return out

    def _m_conversations_history(self, params):
        channel = self._channel(params.get("channel"))
        if channel is None:
            return {"ok": False, "error": "channel_not_found"}
        with self.lock:
            rows = [m for m in self.store if m["_channel"] == channel and not m.get("_deleted")
                    and (m.get("thread_ts") in (None, m["ts"])
                         or m.get("subtype") == "thread_broadcast")]
            rows = self._window(rows, params)
            rows.sort(key=lambda m: float(m["ts"]), reverse=True)      # newest first
            out = self._page(rows, params, 100)
        out["pin_count"] = 0
        return out

    def _m_conversations_replies(self, params):
        channel = self._channel(params.get("channel"))
        if channel is None:
            return {"ok": False, "error": "channel_not_found"}
        with self.lock:
            try:
                head = self._find(params.get("ts"))
                head = self._find(head.get("thread_ts") or head["ts"])
            except ValueError:
                return {"ok": False, "error": "thread_not_found"}
            replies = [m for m in self.store if m.get("thread_ts") == head["ts"]
                       and m is not head and not m.get("_deleted")]
            replies = self._window(replies, params)
            replies.sort(key=lambda m: float(m["ts"]))                 # oldest first
            return self._page([head] + replies, params, 1000)

    def _m_chat_postMessage(self, params):
        channel = self._channel(params.get("channel"))
        if channel is None:
            return {"ok": False, "error": "channel_not_found"}
        if not params.get("text") and not params.get("blocks"):
            return {"ok": False, "error": "no_text"}
        with self.lock:
            ts = self.post(text=_api_text(params.get("text", "")), raw=True,
                           thread_ts=params.get("thread_ts"), who="bot", channel=channel,
                           emit=False)["ts"]
            message = self._public(self._find(ts))
        if self.echo:
            # the real echo may arrive before or after the answer
            self._later(self._envelope(dict(message, channel=channel, channel_type="im",
                                            event_ts=ts)), 0.05)
        return {"ok": True, "channel": channel, "ts": ts, "message": message}

    def _m_reactions_add(self, params):
        channel = self._channel(params.get("channel"))
        if channel is None:
            return {"ok": False, "error": "channel_not_found"}
        name = params.get("name", "")
        if not re.fullmatch(r"[a-z0-9_+\-']+", name):
            return {"ok": False, "error": "invalid_name"}
        with self.lock:
            try:
                message = self._find(params.get("timestamp"))
            except ValueError:
                return {"ok": False, "error": "message_not_found"}
            if message["_channel"] != channel:
                return {"ok": False, "error": "message_not_found"}
            reactions = message.setdefault("reactions", [])
            if any(r["name"] == name for r in reactions):
                return {"ok": False, "error": "already_reacted"}
            reactions.append({"name": name, "users": [BOT_USER], "count": 1})
        return {"ok": True}

    # ---- control --------------------------------------------------------
    CONTROLS = ("post", "emit", "edit", "delete", "send", "disconnect", "silent", "respond",
                "num_connections",
                "calls", "acks", "sent", "connections", "messages")

    def control(self, action, arguments):
        if action not in self.CONTROLS:
            raise ValueError("unknown action")
        return getattr(self, action)(**arguments)


class _Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 60

    def log_message(self, *args):
        pass

    def _reply(self, status, body, headers=()):
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)
        self.close_connection = True

    def _json(self, status, data, headers=()):
        self._reply(status, json.dumps(data, ensure_ascii=False).encode("utf-8"), headers)

    def _body(self):
        return self.rfile.read(int(self.headers.get("Content-Length") or 0))

    def do_GET(self):
        if self.path.startswith("/link") and \
                self.headers.get("Upgrade", "").lower() == "websocket":
            self._socket()
        elif self.path.startswith("/api/"):
            self._api(b"")
        else:
            self._json(404, {"ok": False, "error": "not_found"})

    def do_POST(self):
        body = self._body()
        if self.path.startswith("/_ctl/"):
            self._ctl(self.path[len("/_ctl/"):], body)
        elif self.path.startswith("/api/"):
            self._api(body)
        else:
            self._json(404, {"ok": False, "error": "not_found"})

    def _ctl(self, action, body):
        fake = self.server.fake
        if action == "stop":
            self._json(200, {"ok": True})
            threading.Thread(target=fake.stop, daemon=True).start()
            return
        try:
            result = fake.control(action, json.loads(body or b"{}"))
        except (ValueError, TypeError, KeyError) as error:
            self._json(400, {"ok": False, "error": str(error)})
            return
        self._json(200, result)

    def _params(self, body):
        parts = urllib.parse.urlsplit(self.path)
        params = dict(urllib.parse.parse_qsl(parts.query, keep_blank_values=True))
        if "json" in self.headers.get("Content-Type", ""):
            try:
                params.update(json.loads(body or b"{}"))
            except ValueError:
                pass
        else:
            params.update(urllib.parse.parse_qsl(body.decode("utf-8", "replace"),
                                                 keep_blank_values=True))
        return parts.path[len("/api/"):], params

    def _api(self, body):
        fake = self.server.fake
        method, params = self._params(body)
        header = self.headers.get("Authorization", "")
        sent = header[len("Bearer "):] if header.startswith("Bearer ") \
            else params.get("token", "")
        params.pop("token", None)      # no key is ever recorded
        if not sent:
            token = "none"
        elif sent.startswith("xo" + "xb-"):
            token = "bot"
        elif sent.startswith("xa" + "pp-"):
            token = "app"
        else:
            token = "bad"
        row = {"t": time.time(), "mono": time.monotonic(), "method": method,
               "params": params, "token": token}
        with fake.lock:
            fake._calls.append(row)
        fake._record("call", row)

        rule = fake._next_rule(method)
        if rule.get("delay"):
            fake.stopping.wait(float(rule["delay"]))
        faults = ("status", "error", "hang", "drop", "truncate", "body", "json")
        if not any(name in rule for name in faults):
            self._json(200, fake.api(method, params, token))
            return
        if rule.get("apply"):
            fake.api(method, params, token)    # done on this side, answer lost
        if "hang" in rule:
            fake.stopping.wait(float(rule["hang"]))
            self.close_connection = True
        elif rule.get("drop"):
            self.close_connection = True
        elif rule.get("truncate"):
            self.send_response(200)
            self.send_header("Content-Length", "200")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(b'{"ok":true,"channel":"')
            self.close_connection = True
        elif "status" in rule:
            headers = [("Retry-After", str(rule["retry_after"]))] if "retry_after" in rule else []
            self._json(int(rule["status"]), {"ok": False, "error": "ratelimited"
                       if int(rule["status"]) == 429 else "http_error"}, headers)
        elif "error" in rule:
            self._json(200, {"ok": False, "error": rule["error"]})
        elif "body" in rule:
            self._reply(200, str(rule["body"]).encode("utf-8"))
        else:
            self._json(200, rule["json"])

    def _socket(self):
        fake = self.server.fake
        query = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(self.path).query))
        key = self.headers.get("Sec-WebSocket-Key")
        with fake.lock:
            known = query.get("ticket") in fake.tickets
            fake.tickets.discard(query.get("ticket"))
        if not key or not known:
            self._json(403, {"ok": False, "error": "bad_ticket"})
            return
        accept = base64.b64encode(hashlib.sha1((key + _WS_GUID).encode()).digest()).decode()
        self.connection.sendall((
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
            f"Connection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n").encode())
        self.close_connection = True
        self.connection.settimeout(None)
        with fake.lock:
            conn = _Conn(len(fake.conns) + 1, self.connection, fake.future_silent)
            fake.conns.append(conn)
            alive = sum(1 for c in fake.conns if c.open)
        fake._record("open", conn.record)
        if not conn.silent:
            conn.frame(0x1, json.dumps({
                "type": "hello",
                "num_connections": alive if fake.hello_count is None else fake.hello_count,
                "connection_info": {"app_id": APP_ID},
                "debug_info": {"host": "fake", "approximate_connection_time": 3600}}).encode())
        try:
            self._socket_loop(fake, conn)
        finally:
            with conn.lock:
                conn.open = False
                conn.record["closed"] = time.time()
                conn.record["closed_by"] = conn.record["closed_by"] or "client"
            fake._record("close", conn.record)

    def _socket_loop(self, fake, conn):
        buffered = bytearray()
        while True:
            frame = _ws_read(self.rfile)
            if frame is None:
                return
            fin, opcode, payload = frame
            if opcode == 0x9:                              # ping
                conn.record["pings"] += 1
                if conn.silent != "nopong":
                    conn.frame(0xA, payload)
            elif opcode == 0x8:                            # close
                if conn.silent != "nopong":
                    conn.frame(0x8, payload[:2])
                    return
            elif opcode in (0x0, 0x1, 0x2):
                buffered += payload
                if not fin:
                    continue
                text, buffered = bytes(buffered), bytearray()
                try:
                    envelope_id = json.loads(text)["envelope_id"]
                except (ValueError, KeyError, TypeError):
                    continue
                row = {"t": time.time(), "mono": time.monotonic(),
                       "envelope_id": envelope_id, "conn": conn.number}
                with fake.lock:
                    fake._acks.append(row)
                fake._record("ack", row)


class WsClient:
    """A tiny Socket Mode client, for tests without the official SDK."""

    def __init__(self, url, timeout=5.0):
        parts = urllib.parse.urlsplit(url)
        if parts.scheme != "ws" or parts.hostname != "127.0.0.1":
            raise ValueError("this client is for the fake only")
        self.sock = socket.create_connection((parts.hostname, parts.port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall((
            f"GET {parts.path}?{parts.query} HTTP/1.1\r\nHost: {parts.netloc}\r\n"
            "Upgrade: websocket\r\nConnection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        self.stream = self.sock.makefile("rb")
        status = self.stream.readline()
        headers = {}
        while True:
            line = self.stream.readline().decode("latin-1").strip()
            if not line:
                break
            name, _, value = line.partition(":")
            headers[name.lower()] = value.strip()
        expected = base64.b64encode(hashlib.sha1((key + _WS_GUID).encode()).digest()).decode()
        if b" 101 " not in status or headers.get("sec-websocket-accept") != expected:
            self.close()
            raise ConnectionError("handshake refused")

    def recv(self, timeout=5.0):
        """(opcode, payload) of the next frame; None when closed; TimeoutError.

        After a TimeoutError the client is used up (the stream cannot be read on).
        """
        self.sock.settimeout(timeout)
        try:
            frame = _ws_read_raising(self.stream)
        except TimeoutError:
            raise
        if frame is None:
            return None
        return frame[1], frame[2]

    def recv_json(self, timeout=5.0):
        """The next text message (server pings are answered on the way)."""
        deadline = time.monotonic() + timeout
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError
            frame = self.recv(left)
            if frame is None or frame[0] == 0x8:
                return None
            if frame[0] == 0x9:
                self.send(0xA, frame[1])
            elif frame[0] == 0x1:
                return json.loads(frame[1])

    def send(self, opcode, payload=b""):
        self.sock.sendall(_ws_frame(opcode, payload, mask=True))

    def ack(self, envelope_id):
        self.send(0x1, json.dumps({"envelope_id": envelope_id}).encode())

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def _ws_read_raising(stream):
    """_ws_read, but a timeout is told apart from a closed peer."""
    seen = []

    class Watch:
        def read(self, count):
            try:
                return stream.read(count)
            except TimeoutError:
                seen.append(True)
                raise

    frame = _ws_read(Watch())
    if seen:
        raise TimeoutError
    return frame


# ---- command line --------------------------------------------------------
def _serve(args):
    os.makedirs(args.dir, exist_ok=True)
    scenario = {}
    if args.scenario:
        with open(args.scenario, encoding="utf-8") as handle:
            scenario = json.load(handle)
    fake = FakeSlack(scenario, record_dir=args.dir, port=args.port).start()
    base_file = os.path.join(args.dir, "base_url")
    with open(base_file + ".tmp", "w") as handle:
        handle.write(fake.base_url + "\n")
    os.replace(base_file + ".tmp", base_file)
    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(number, lambda *_: fake.stopping.set())
    parent = os.getppid()
    deadline = time.monotonic() + args.max_seconds
    # ends with its test: parent gone, directory gone, stop asked, or too old
    while not fake.stopping.wait(0.2):
        if time.monotonic() > deadline or not os.path.exists(base_file):
            break
        if not args.no_parent_watch and os.getppid() != parent:
            break
    fake.stopping.clear()
    fake.stop()
    try:
        with open(base_file) as handle:
            mine = handle.read().strip() == fake.base_url
        if mine:
            os.replace(base_file, base_file + ".stopped")
    except OSError:
        pass
    return 0


def _read_base(directory, wait=0.0):
    path = os.path.join(directory, "base_url")
    deadline = time.monotonic() + wait
    while True:
        try:
            with open(path) as handle:
                return handle.read().strip()
        except OSError:
            if time.monotonic() >= deadline:
                return None
            time.sleep(0.02)


def _ctl(args):
    base = _read_base(args.dir)
    if not base:
        print("fake_slack: not running", file=sys.stderr)
        return 1
    parts = urllib.parse.urlsplit(base)
    conn = http.client.HTTPConnection(parts.hostname, parts.port, timeout=10)
    try:
        conn.request("POST", "/_ctl/" + args.action, body=args.json.encode("utf-8"))
        response = conn.getresponse()
        text = response.read().decode("utf-8")
    except OSError:
        print("fake_slack: no answer", file=sys.stderr)
        return 1
    finally:
        conn.close()
    print(text)
    if args.action == "stop":
        deadline = time.monotonic() + 5
        while _read_base(args.dir) and time.monotonic() < deadline:
            time.sleep(0.02)
    return 0 if response.status == 200 else 1


def main(argv=None):
    parser = argparse.ArgumentParser(description="a fake Slack on 127.0.0.1")
    sub = parser.add_subparsers(dest="command", required=True)
    serve = sub.add_parser("serve")
    serve.add_argument("--dir", required=True)
    serve.add_argument("--scenario")
    serve.add_argument("--port", type=int, default=0)
    serve.add_argument("--max-seconds", type=float, default=120)
    serve.add_argument("--no-parent-watch", action="store_true")
    wait = sub.add_parser("wait")
    wait.add_argument("--dir", required=True)
    ctl = sub.add_parser("ctl")
    ctl.add_argument("--dir", required=True)
    ctl.add_argument("action")
    ctl.add_argument("json", nargs="?", default="{}")
    secrets = sub.add_parser("secrets")
    secrets.add_argument("path")
    args = parser.parse_args(argv)
    if args.command == "serve":
        return _serve(args)
    if args.command == "wait":
        if _read_base(args.dir, wait=10):
            return 0
        print("fake_slack: did not start", file=sys.stderr)
        return 1
    if args.command == "ctl":
        return _ctl(args)
    write_secrets(args.path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
