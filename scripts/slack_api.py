#!/usr/bin/env python3
"""slack_api.py — the shared door to Slack (cmd_556, part P). Standard library only.

call(method, params, *, token_kind="bot", timeout=None) -> dict
load_config() -> Config     the five keys; repr never shows a value
flags() -> Flags            send / receive / main from config/settings.yaml
api_base() -> str           the base URL (hand it to an SDK's base_url)
check_url(url) -> str       check the Socket Mode URL before connecting
sent_log_path() -> str|None logs/slack/sent.jsonl: {"ts", "at"} per posted message

No exception text, traceback or output of this module carries a key, a message
body or a URL.

Where it may connect:
  normally       only https://slack.com/api/ (SLACK_API_BASE is not read) and,
                 for check_url, wss under slack.com
  SLACK_TEST=1   only 127.0.0.1; the real secrets file is not opened unless
                 SHOGUN_SECRETS_FILE names a file, and nothing is written to
                 logs/ unless SLACK_STATE_DIR names a directory
  a test marker (NTFY_DRY_RUN and the two below) without SLACK_TEST: no calls
"""

import fcntl
import http.client
import json
import os
import re
import time
import urllib.parse
from pathlib import Path
from typing import NamedTuple

DEFAULT_BASE = "https://slack.com/api/"
DEFAULT_TIMEOUT = 10.0
MAX_RETRY_WAIT = 60          # a longer Retry-After is handed back to the caller
NO_HEADER_RETRY_WAIT = 30    # 429 without a readable Retry-After
MAX_BODY = 8 * 1024 * 1024
SENT_KEEP_SECONDS = 7 * 86400
SENT_LOCK_SECONDS = 1.0

# methods that post a message: an unclear outcome is MaybeSent (doing it again
# would show twice)
WRITE_METHODS = frozenset({
    "chat.postMessage", "chat.postEphemeral", "chat.meMessage",
    "chat.scheduleMessage", "chat.update", "chat.delete",
})
# ok:false errors after which a write may still have happened
_UNSURE_ERRORS = frozenset({
    "fatal_error", "internal_error", "request_timeout", "service_unavailable",
})

_KEYS = (
    ("bot_token", "SLACK_BOT_TOKEN"),
    ("app_token", "SLACK_APP_TOKEN"),
    ("owner_user_id", "SLACK_OWNER_USER_ID"),
    ("team_id", "SLACK_TEAM_ID"),
    ("channel_id", "SLACK_CHANNEL_ID"),
)

_sleep = time.sleep


class SlackError(Exception):
    """Any failure. .code is a short fixed word, .method the API method."""

    def __init__(self, code, method=""):
        self.code = code
        self.method = method
        super().__init__(f"slack {method}: {code}" if method else f"slack: {code}")


class RateLimited(SlackError):
    """429 (or ok:false ratelimited). Nothing was done. .retry_after in seconds."""

    def __init__(self, retry_after, method=""):
        super().__init__("ratelimited", method)
        self.retry_after = retry_after


class Unreachable(SlackError):
    """No usable answer (for a write: the request was never sent)."""


class MaybeSent(SlackError):
    """A write whose outcome is unknown. Never retried here."""


class Flags(NamedTuple):
    send: bool
    receive: bool
    main: bool


class Config:
    """The five keys. A missing one is "". Printing shows only which are set."""

    __slots__ = ("_values",)

    def __init__(self, values):
        self._values = {name: values.get(key, "") for name, key in _KEYS}

    bot_token = property(lambda self: self._values["bot_token"])
    app_token = property(lambda self: self._values["app_token"])
    owner_user_id = property(lambda self: self._values["owner_user_id"])
    team_id = property(lambda self: self._values["team_id"])
    channel_id = property(lambda self: self._values["channel_id"])

    @property
    def present(self):
        return {name: bool(value) for name, value in self._values.items()}

    @property
    def missing(self):
        return [key for name, key in _KEYS if not self._values[name]]

    @property
    def complete(self):
        return not self.missing

    def __repr__(self):
        shown = ", ".join(f"{n}={'set' if v else 'missing'}" for n, v in self._values.items())
        return f"Config({shown})"


def _in_test():
    # anything but "" and "0" closes the door to the outside, also a typo of 1
    return os.environ.get("SLACK_TEST", "") not in ("", "0")


def _test_marker():
    # the same marks scripts/ntfy.sh takes for a dry run
    env = os.environ.get
    return (env("NTFY_DRY_RUN") in ("1", "true", "TRUE", "True")
            or env("__PREFLIGHT_TESTING__") == "1" or env("__INBOX_WATCHER_TESTING__") == "1")


def _test_number(name, default):
    if not _in_test():
        return default
    try:
        return float(os.environ[name])
    except (KeyError, ValueError):
        return default


def _secrets_path():
    # same rule as ntfy_secrets_file in lib/ntfy_auth.sh
    path = os.environ.get("SHOGUN_SECRETS_FILE")
    if path:
        return path
    if _in_test():
        return None
    return os.path.expanduser("~/.config/multi-agent-shogun/secrets.env")


_LINE = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$", re.ASCII)


def _parse_value(value):
    # same reading as ntfy_secret_get in lib/ntfy_auth.sh
    value = value.rstrip(" \t\n\r\f\v")
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[1:-1]
    comment = re.match(r"^(.*[^ \t\n\r\f\v])[ \t\n\r\f\v]+#.*$", value)
    return comment.group(1) if comment else value


def load_config():
    wanted = {key for _, key in _KEYS}
    values = {}
    path = _secrets_path()
    if path and os.path.isfile(path):
        try:
            with open(path, "rb") as handle:
                text = handle.read().decode("utf-8", "replace")
        except OSError:
            text = ""
        for line in text.split("\n"):
            match = _LINE.match(line[:-1] if line.endswith("\r") else line)
            if match and match.group(1) in wanted:
                values[match.group(1)] = _parse_value(match.group(2))
    return Config(values)


def _settings_path():
    return os.environ.get("SLACK_SETTINGS_FILE") or str(
        Path(__file__).resolve().parent.parent / "config" / "settings.yaml")


def flags():
    """Read features.slack_* again. Only a bare `on` is on; send off turns all off."""
    try:
        with open(_settings_path(), encoding="utf-8") as handle:
            text = handle.read()
    except (OSError, UnicodeError):
        return Flags(False, False, False)
    values = {}
    inside, indent = False, None
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if not line[0].isspace():
            inside = bool(re.match(r"^features:\s*(#.*)?$", line))
            indent = None
            continue
        if not inside:
            continue
        depth = len(line) - len(line.lstrip())
        if indent is None:
            indent = depth
        if depth != indent:
            continue
        match = re.match(r"^\s*(slack_send|slack_receive|slack_main):(\s.*)?$", line)
        if match:
            value = re.sub(r"\s#.*$", "", match.group(2) or "").strip()
            values[match.group(1)] = value == "on"
    send = values.get("slack_send", False)
    return Flags(send, send and values.get("slack_receive", False),
                 send and values.get("slack_main", False))


def _split(url):
    """urlsplit that refuses anything two readers could take differently."""
    blocked = SlackError("blocked_url")
    if not isinstance(url, str) or not re.fullmatch(r"[\x21-\x7e]+", url) or "\\" in url:
        raise blocked
    try:
        parts = urllib.parse.urlsplit(url)
        parts.port  # noqa: B018 — a bad port raises
    except ValueError:
        raise blocked from None
    if not parts.hostname or "@" in parts.netloc:
        raise blocked
    return parts


def check_url(url):
    """Return url if it may be connected to, else SlackError("blocked_url").

    Normally wss under slack.com; with SLACK_TEST=1 only 127.0.0.1.
    """
    parts = _split(url)
    host = parts.hostname
    if _in_test():
        allowed = host == "127.0.0.1" and parts.scheme in ("ws", "wss", "http", "https")
    else:
        allowed = parts.scheme == "wss" and (host == "slack.com" or host.endswith(".slack.com"))
    if not allowed:
        raise SlackError("blocked_url")
    return url


def api_base():
    """The official base. SLACK_API_BASE counts only in a test, and only 127.0.0.1."""
    if not _in_test():
        return DEFAULT_BASE
    base = os.environ.get("SLACK_API_BASE") or DEFAULT_BASE
    parts = _split(base)
    if parts.hostname != "127.0.0.1" or parts.scheme not in ("http", "https") \
            or parts.query or parts.fragment:
        raise SlackError("blocked_url")
    return base if base.endswith("/") else base + "/"


def sent_log_path():
    """logs/slack/sent.jsonl (SLACK_STATE_DIR replaces the directory).

    None in a test that set no SLACK_STATE_DIR: the real logs/ is left alone.
    """
    directory = os.environ.get("SLACK_STATE_DIR")
    if not directory:
        if _in_test():
            return None
        directory = str(Path(__file__).resolve().parent.parent / "logs" / "slack")
    return os.path.join(directory, "sent.jsonl")


def _note_sent(ts):
    """Add the number of a posted message. Never fails the post (it is out)."""
    try:
        path = sent_log_path()
        if not path or not isinstance(ts, str) or not re.fullmatch(r"[0-9]+\.[0-9]+", ts):
            return
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        lock = os.open(path + ".lock", os.O_WRONLY | os.O_CREAT, 0o600)
        try:
            give_up = time.monotonic() + SENT_LOCK_SECONDS
            while True:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() > give_up:
                        return
                    time.sleep(0.02)
            now = time.time()
            kept = []
            try:
                with open(path, encoding="utf-8", errors="replace") as handle:
                    for line in handle:
                        try:
                            if now - float(json.loads(line)["at"]) <= SENT_KEEP_SECONDS:
                                kept.append(line.rstrip("\n") + "\n")
                        except (ValueError, KeyError, TypeError):
                            pass          # a broken line is dropped
            except FileNotFoundError:
                pass
            kept.append(json.dumps({"ts": ts, "at": int(now)}) + "\n")
            temporary = path + ".tmp"
            fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                handle.write("".join(kept))
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, path)
        finally:
            os.close(lock)
    except Exception:  # noqa: BLE001 — failing here would post the text twice
        pass


def _encode(params):
    pairs = []
    for name, value in (params or {}).items():
        if value is None:
            continue
        if isinstance(value, bool):
            value = "true" if value else "false"
        elif isinstance(value, (dict, list)):
            value = json.dumps(value, ensure_ascii=False)
        pairs.append((str(name), str(value)))
    return urllib.parse.urlencode(pairs).encode("ascii")


def _unclear(method, code):
    return (MaybeSent if method in WRITE_METHODS else Unreachable)(code, method)


def _retry_after(header):
    try:
        seconds = int((header or "").strip())
    except ValueError:
        return NO_HEADER_RETRY_WAIT
    return max(seconds, 0)


def _once(method, base, token, body, timeout):
    """One request. Every failure leaves as a SlackError without the original."""
    parts = urllib.parse.urlsplit(base)
    kind = http.client.HTTPSConnection if parts.scheme == "https" else http.client.HTTPConnection
    deadline = time.monotonic() + timeout
    # http.client follows no redirect and reads no proxy variable
    conn = kind(parts.hostname, parts.port, timeout=timeout)
    try:
        try:
            conn.connect()
        except Exception:
            raise Unreachable("connect_failed", method) from None
        try:
            conn.sock.settimeout(max(0.01, deadline - time.monotonic()))
            conn.request("POST", parts.path + method, body=body, headers={
                "Authorization": "Bearer " + token,
                "Content-Type": "application/x-www-form-urlencoded",
                "Connection": "close",
            })
            response = conn.getresponse()
            status = response.status
            if status == 429:
                raise RateLimited(_retry_after(response.getheader("Retry-After")), method)
            if status >= 500:
                raise _unclear(method, f"http_{status}")
            if status != 200:
                raise SlackError(f"http_{status}", method)
            raw = bytearray()
            while True:
                chunk = response.read1(65536)
                if not chunk:
                    break
                raw += chunk
                if len(raw) > MAX_BODY or time.monotonic() > deadline:
                    raise _unclear(method, "timeout" if len(raw) <= MAX_BODY else "too_large")
            if response.length:          # closed before Content-Length was reached
                raise _unclear(method, "truncated")
        except SlackError:
            raise
        except TimeoutError:
            raise _unclear(method, "timeout") from None
        except Exception:
            raise _unclear(method, "connection_lost") from None
    finally:
        conn.close()
    try:
        data = json.loads(raw.decode("utf-8"))
        ok = data["ok"]
    except Exception:
        raise _unclear(method, "bad_response") from None
    if ok is True:
        return data
    code = data.get("error")
    if not isinstance(code, str) or not re.fullmatch(r"[a-z0-9_]{1,60}", code):
        code = "unknown_error"
    if code == "ratelimited":
        raise RateLimited(NO_HEADER_RETRY_WAIT, method)
    if method in WRITE_METHODS and code in _UNSURE_ERRORS:
        raise MaybeSent(code, method)
    raise SlackError(code, method)


def call(method, params=None, *, token_kind="bot", timeout=None, max_wait=MAX_RETRY_WAIT):
    """Call one Web API method. Returns the answer dict, raises SlackError.

    timeout: seconds for one request. max_wait: the longest Retry-After that is
    waited for here (a caller with its own time limit passes less, or 0).
    """
    if not isinstance(method, str) or not re.fullmatch(r"[a-z]+(\.[A-Za-z]+)+", method):
        raise SlackError("bad_method")
    if token_kind not in ("bot", "app"):
        raise SlackError("bad_token_kind", method)
    if _test_marker() and not _in_test():        # reads too: the real key is not even read
        raise SlackError("blocked_in_test", method)
    try:
        base = api_base()                # refuse before the key is even read
    except SlackError as error:
        raise SlackError(error.code, method) from None
    config = load_config()
    token = config.bot_token if token_kind == "bot" else config.app_token
    if not token:
        raise SlackError("no_token", method)
    # http.client would quote a bad header value in its own error
    if not re.fullmatch(r"[\x21-\x7e]+", token):
        raise SlackError("bad_token", method)
    try:
        body = _encode(params)
    except Exception:
        raise SlackError("bad_params", method) from None
    if timeout is None:
        timeout = _test_number("SLACK_TEST_TIMEOUT", DEFAULT_TIMEOUT)
    try:
        data = _once(method, base, token, body, timeout)
    except RateLimited as error:
        if error.retry_after > min(max_wait, MAX_RETRY_WAIT):
            raise
        _sleep(error.retry_after * _test_number("SLACK_TEST_SLEEP_SCALE", 1.0))
        data = _once(method, base, token, body, timeout)
    if method == "chat.postMessage":
        _note_sent(data.get("ts"))
    return data
