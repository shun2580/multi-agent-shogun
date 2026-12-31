#!/usr/bin/env python3
# slack_post.py — 陣 → 殿の送り(cmd_556 部品 C)。境は .work/cmd556_handoff/interface_v1.md の「C 送る」。
#
# 使い方(python3 -I scripts/slack_post.py ...。文は標準入力。引数に文を載せない):
#   notice [--urgent] [--ref=<lr_…>]   会話へ新しい投稿。ntfy.sh が呼ぶ。--ref と、文が開いた件を指す時は、
#                                       投稿の代わりにその件を出す(ensure)。ntfy は呼ばない(落としは ntfy.sh)
#   reply --to=<msg_slack_…|lr_…>       その文か件のスレッドへ返す(将軍が呼ぶ)
#   post-pending [--check]              台帳の件でまだの物を出し、閉じた件に「済」を返す。出せずに残れば 0 以外。
#                                       --check は網に出ず、仕事が在れば 0・無ければ 1
#   ensure --lr=<lr_…>                  その件がまだなら今出す
#   digest                              未回答を 1 つの投稿で(1 日 1 回・0 件なら送らない)
#   check                               秘密の値と同じ字が在れば終了 3 で代わりの字を標準出力へ(ntfy.sh が呼ぶ)
#   lookup --thread=<ts>                {"lr","open","close_on","body","asked_ts","last_post_ts"} か null
#   open-threads                        開いた件と閉じて 7 日以内の件の頭の ts(1 行 1 件)
#
# 終了コード: 0 済んだ(送るものが無い時も) / 1 届いていない / 2 使い方 / 3 送る前の検めで止めた
#             (notice と件は代わりの字を出す) / 4 旗 slack_send が off / 5 届いたか分からない
#
# 対応は queue/slack_threads.json(会話の番号は書かない)、記録は logs/slack/post.log(本文・利用者の番号は書かない)。
# 台帳は読むだけ(digest が呼ぶ lord_reports.sh open の閉じの判じは今までどおり)。
# 環境変数: SHOGUN_SECRETS_FILE / SHOGUN_LEAK_WORDS_FILE / LORD_REPORTS_FILE /
#   SLACK_QUEUE_DIR(queue/ の代わり) / SLACK_STATE_DIR(logs/slack の代わり) / SLACK_INBOX_WRITE /
#   SLACK_NOW(試験の時計) /
#   SLACK_POST_GAP(投稿の間の秒) / SLACK_CALL_TIMEOUT(1 回の呼びの秒) / SLACK_HARD_TIMEOUT(壁時計の上限の秒)
"""Send notices, ledger items and replies from the camp to the owner's Slack conversation."""

from __future__ import annotations

import contextlib
import ctypes
import datetime
import fcntl
import glob
import hashlib
import importlib.util
import json
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unicodedata

sys.dont_write_bytecode = True
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))   # python3 -I does not add the script's directory

EXIT_OK, EXIT_FAIL, EXIT_USAGE, EXIT_BLOCKED, EXIT_OFF, EXIT_MAYBE = 0, 1, 2, 3, 4, 5

CHUNK = 3500             # characters after escaping; docs.slack.dev recommends at most 4,000 per message
MAX_CHUNKS = 8
MAX_PER_RUN = 10         # posts in one post-pending run (chat.postMessage: about 1 message a second)
RESULT_MAX_AGE = 48 * 3600   # a result older than this is not posted late (the ledger still has it)
DEFAULT_GAP = 1.1
DEFAULT_CALL_TIMEOUT = 6.0
HARD_CALL_LIMIT = 20.0   # wall clock for one call: the socket timeout does not bound a slow drip or a name lookup
RUN_BUDGET = 60.0
ITEM_TRIES = 3
MIN_SECRET = 8           # same floor as scripts/githooks/common/pre-push
LR_RE = re.compile(r"lr_[0-9]{8}_[0-9]{6}_[0-9]{4}")
MSG_RE = re.compile(r"msg_slack_([0-9]{6,12})_([0-9]{6})")
TS_RE = re.compile(r"[0-9]{6,12}\.[0-9]{6}")
URGENT_HEADS = ("\U0001F6A8", "❌", "\U0001F6D1", "⚠")
BLOCKED_TEXT = ("知らせが 1 件ありますが、本文に秘密の値と同じ字が在るため止めました。"
                "PC で確かめてください")
RECEIVE_OFF_LINE = "この Slack への返事は、まだ陣に届きません。返事は今までの形でお願いします。"
ID_KEYS = {"SLACK_CHANNEL_ID", "SLACK_OWNER_USER_ID", "SLACK_TEAM_ID"}   # not secrets: links carry them
CLOSED_WATCH = 7 * 24 * 3600
SAME_BODY_WINDOW = 3600      # an item posted within this has just rung: no second ring for it
MIN_CONTAINED = 10           # shorter words are not taken as "inside the item"
NUMBER_RE = re.compile(r"[((]?番号[::]\s*lr_[0-9A-Za-z_]+(?:(続き \d+/\d+))?[))]?")
# errors that would hit every post: wait, do not count them against one item
GLOBAL_ERRORS = {"not_authed", "invalid_auth", "account_inactive", "token_revoked", "token_expired",
                 "channel_not_found", "is_archived", "not_in_channel", "missing_scope", "no_token",
                 "blocked_url", "no_permission", "ekm_access_denied", "org_login_required"}
KEY_ERRORS = {"not_authed", "invalid_auth", "account_inactive", "token_revoked", "token_expired",
              "no_token", "bad_token"}   # the key itself does not work: karo is told once a day


# ---------------------------------------------------------------- paths, clock, log

def _path(env, *default):
    return os.environ.get(env) or os.path.join(ROOT, *default)


def queue_dir():
    return _path("SLACK_QUEUE_DIR", "queue")


def state_dir():
    return _path("SLACK_STATE_DIR", "logs", "slack")


def threads_file():
    return os.path.join(queue_dir(), "slack_threads.json")


def ledger_file():
    return os.environ.get("LORD_REPORTS_FILE") or os.path.join(queue_dir(), "lord_reports.yaml")


def now():
    try:
        return float(os.environ["SLACK_NOW"])
    except (KeyError, ValueError):
        return time.time()


def _number(env, default):
    try:
        return float(os.environ[env])
    except (KeyError, ValueError):
        return default


def log(kind, result, ts="", count=""):
    """Time, kind, result, ts and count only: never a message body or a user id."""
    directory = state_dir()
    stamp = datetime.datetime.fromtimestamp(now()).astimezone().replace(microsecond=0).isoformat()
    with contextlib.suppress(OSError):
        os.makedirs(directory, exist_ok=True)
        with open(os.path.join(directory, "post.log"), "a", encoding="utf-8") as f:
            f.write("%s kind=%s result=%s ts=%s count=%s\n" % (stamp, kind, result, ts, count))


def api():
    """The shared Slack client (scripts/slack_api.py). Imported late so that lookup needs nothing else."""
    import slack_api
    return slack_api


# ---------------------------------------------------------------- state

def read_state():
    """The stored mapping, {} when there is none, None when the file is broken."""
    try:
        with open(threads_file(), encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        return {}
    except ValueError:       # not JSON, or not UTF-8
        return None
    if not isinstance(data, dict) or not all(isinstance(data.get(k, {}), dict)
                                             for k in ("threads", "sending", "failed", "last", "noted", "backoff")):
        return None
    threads, sending = data.get("threads", {}), data.get("sending", {})
    if not all(isinstance(v, dict) for v in [*threads.values(), *sending.values()]):
        return None
    figures = [data[k] for k in ("on_since", "lost_before") if k in data]
    figures += [*data.get("noted", {}).values(), *data.get("backoff", {}).values()]
    figures += [e[k] for e in threads.values() for k in ("sent", "parts", "at") if k in e]
    figures += [e["since"] for e in sending.values() if "since" in e]
    if not all(isinstance(v, (int, float)) for v in figures):    # a sum or a comparison would raise on it
        return None
    return data


def set_aside():
    """Keep the broken file beside and start over (the send lock is held).

    What was already posted is unknown now, so no item that existed then is posted again.
    """
    path = threads_file()
    since = os.stat(path).st_mtime
    keep = "%s.broken-%s" % (path, datetime.datetime.fromtimestamp(since).strftime("%Y%m%dT%H%M%S"))
    if not os.path.exists(keep):
        shutil.copyfile(path, keep)
    day = datetime.datetime.fromtimestamp(now()).strftime("%Y-%m-%d")
    state = {"threads": {}, "sending": {}, "failed": {}, "last": {}, "lost_before": since,
             "on_since": since, "digest_day": day}
    save_state(state)
    log("state", "broken_set_aside")
    waiting = []
    with contextlib.suppress(Exception):
        waiting = [r["id"] for r in load_ledger() if is_open(r) and lost(state, r)]
    tell_karo("broken_state",
              "Slack の対応の file が壊れていたので横へ写して作り直した(%s)。二重に出さぬため、壊れる前の件は"
              " Slack へ出さぬ。うち未回答は %d 件(%s)。台帳と ntfy は今までどおり。"
              % (os.path.basename(keep), len(waiting), " ".join(waiting[:10]) or "なし"))
    return state


def load_state():
    data = read_state()
    if data is None:
        if _held:
            data = set_aside()
        else:
            with locked(1) as mine:
                # busy: a reader goes on as if nothing older had been posted (it writes nothing)
                data = load_state() if mine else {"lost_before": now(), "on_since": now()}
    for key in ("threads", "sending", "failed", "last"):
        if not isinstance(data.get(key), dict):
            data[key] = {}
    data["version"] = 1
    return data


def lost(state, rec):
    """True for an item that may have been posted before the mapping was lost."""
    before = state.get("lost_before")
    if not before:
        return False
    created = created_epoch(rec)
    return created is None or created <= float(before)


def save_state(state):
    path = os.path.abspath(threads_file())
    directory = os.path.dirname(path)
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".slack_threads.", suffix=".tmp", dir=directory)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False, indent=1, sort_keys=True)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


_held = []   # not empty while this process holds the send lock (flock is not re-entrant)


@contextlib.contextmanager
def locked(wait):
    """Yield True with the send lock held, or False when another process kept it for `wait` seconds."""
    path = threads_file() + ".lock"
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "a") as f:
        end = time.monotonic() + wait
        while True:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if time.monotonic() >= end:
                    yield False
                    return
                time.sleep(0.05)
        _held.append(True)
        try:
            yield True
        finally:
            _held.pop()


def stamp_on(state):
    """"Turned on at": set anew after every off period, so that old results do not all go out at once."""
    if state.get("off") or "on_since" not in state:
        state["on_since"] = now()
        state.pop("off", None)


def mark_off():
    """Remember that sending was seen off. Cheap: writes only the first time."""
    if not os.path.exists(threads_file()) or load_state().get("off"):
        return
    with locked(1) as mine:
        if mine:
            state = load_state()
            state["off"] = True
            save_state(state)


# ---------------------------------------------------------------- ledger (read only)

def load_ledger():
    import yaml
    try:
        with open(ledger_file(), encoding="utf-8") as f:
            data = yaml.load(f.read(), Loader=getattr(yaml, "CSafeLoader", yaml.SafeLoader))
    except FileNotFoundError:
        return []
    reports = (data or {}).get("reports") or []
    return [r for r in reports if isinstance(r, dict) and LR_RE.fullmatch(str(r.get("id") or ""))]


def _s(value):
    return "" if value is None else str(value)


# 【大事】answered_at を何かを許す根拠にするな(境 v1.24。境界ではなく表示の印= scripts/lord_reports.sh の注記)。
# この file で読むのは get の 2 か所だけ(下の is_open と、閉じた件のスレッドを拾う所。数は test_lord_reports_answered が照らす)。
# 使い道は、件が開いているかの表示と、閉じた後 7 日のスレッドを見る(CLOSED_WATCH)ことと、次の 3 つの決め:
# 件を出すか・済みの 1 行を出すか・短い返事で件を閉じてよいか(lookup の open を slack_intake.py が使う)。
def is_open(rec):
    return _s(rec.get("kind")) == "decision" and not _s(rec.get("answered_at")).strip()


def close_on_of(rec):
    return "answer" if rec.get("close_on") == "answer" else "done"


def created_epoch(rec):
    value = rec.get("created_at")
    if not isinstance(value, datetime.datetime):
        try:
            value = datetime.datetime.fromisoformat(_s(value))
        except ValueError:
            return None
    if value.tzinfo is None:
        value = value.astimezone()
    return value.timestamp()


def is_urgent(text):
    return text.lstrip().startswith(URGENT_HEADS)


def predecessors(ledger):
    """new id -> old id, from the records that --supersedes closed."""
    return {_s(r.get("answer_source")): r["id"] for r in ledger
            if _s(r.get("answered_by")) == "superseded" and r.get("answer_source")}


def inherited_thread(rec_id, ledger_prev, threads):
    """The head ts of the nearest posted predecessor, or ""."""
    seen = set()
    old = ledger_prev.get(rec_id)
    while old and old not in seen:
        seen.add(old)
        if old in threads and threads[old].get("ts"):
            return threads[old]["ts"]
        old = ledger_prev.get(old)
    return ""


# ---------------------------------------------------------------- text

def escape(text):
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def chunks(text):
    """Escaped pieces of at most CHUNK characters, cut at line ends when possible."""
    out, cur = [], ""
    for line in text.split("\n"):
        line = escape(line)
        while len(line) > CHUNK:
            cut = CHUNK
            amp = line.rfind("&", cut - 6, cut)          # do not cut an entity in half
            if amp >= 0 and ";" not in line[amp:cut]:
                cut = amp
            if cur:
                out.append(cur)
                cur = ""
            out.append(line[:cut])
            line = line[cut:]
        candidate = line if not cur else cur + "\n" + line
        if len(candidate) > CHUNK:
            out.append(cur)
            cur = line
        else:
            cur = candidate
    out.append(cur)
    out = [p for p in out if p.strip()]
    if len(out) > MAX_CHUNKS:
        out = out[:MAX_CHUNKS]
        out[-1] += "\n(長いので途中で切りました。全文は陣の記録にあります)"
    return out


def normalized(text):
    """A message as Slack stores it, made comparable with what was sent (links wrapped in <>, entities)."""
    text = re.sub(r"<([^<>|]+)\|([^<>]*)>", r"\2", _s(text))
    text = re.sub(r"<((?:https?|mailto):[^<>|]+)>", r"\1", text)
    for _ in range(3):      # both sides of a comparison are unescaped until nothing changes
        plain = text.replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&")
        if plain == text:
            break
        text = plain
    return "".join(text.split())


# ---------------------------------------------------------------- check before sending

class Verdict:
    def __init__(self, text, blocked="", unavailable=False):
        self.text, self.blocked, self.unavailable = text, blocked, unavailable


def secret_values():
    """Every value of the secrets file, read the way lib/ntfy_auth.sh reads it."""
    path = os.environ.get("SHOGUN_SECRETS_FILE")
    if not path:
        if os.environ.get("SLACK_TEST", "") not in ("", "0"):
            return None       # a test never opens the real file (the same rule as slack_api)
        path = os.path.join(os.path.expanduser("~"), ".config", "multi-agent-shogun", "secrets.env")
    line_re = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
    values = []
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.read().split("\n")
    except OSError:
        return None
    for line in lines:
        match = line_re.match(line.rstrip("\r"))
        if not match or match.group(1) in ID_KEYS:
            continue
        value = match.group(2).rstrip()
        quoted = re.match(r"""^(["'])(.*)\1$""", value)
        if quoted:
            value = quoted.group(2)
        else:
            value = re.sub(r"^(.*\S)\s+#.*$", r"\1", value)
        if len(value) >= MIN_SECRET:
            values.append(value)
    return values


def load_gate():
    spec = importlib.util.spec_from_file_location(
        "slack_post_leak_gate", os.path.join(ROOT, "scripts", "githooks", "common", "leak_gate.py"))
    gate = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = gate
    spec.loader.exec_module(gate)
    return gate


def secret_hit(text):
    """"secret-value", "secret-shape" or "". Raises when it cannot be judged."""
    values = secret_values()
    if values is None:
        raise OSError("secrets file")
    if any(v in text for v in values):
        return "secret-value"
    gate = load_gate()
    return "secret-shape" if gate.hits(text, gate.secret_rules()) else ""


def check(text):
    """Secrets stop the message; internal words and user or host names are masked."""
    try:
        hit = secret_hit(text)
        if hit:
            return Verdict("", blocked=hit)
        gate = load_gate()
        words = gate.load_words(gate._words_file())
        names = gate.identity_rules(gate.runtime_identities())
        return Verdict(gate.masked(text, [*words, *names]))
    except Exception:
        return Verdict("", unavailable=True)


def tell_karo(key, message):
    """One letter per cause and day; never carries the text that was stopped."""
    day = datetime.datetime.fromtimestamp(now()).strftime("%Y-%m-%d")
    path = os.path.join(state_dir(), "told.json")
    try:
        with open(path, encoding="utf-8") as f:
            told = json.load(f)
    except (OSError, ValueError):
        told = {}
    if told.get(key) == day:
        return
    script = _path("SLACK_INBOX_WRITE", "scripts", "inbox_write.sh")
    with contextlib.suppress(Exception):
        done = subprocess.run(["bash", script, "karo", message, "info", "slack_post"],
                              stdin=subprocess.DEVNULL, capture_output=True, timeout=5)
        if done.returncode != 0:
            return
        told = {k: v for k, v in told.items() if v == day}
        told[key] = day
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path + ".tmp", "w", encoding="utf-8") as f:
            json.dump(told, f)
        os.replace(path + ".tmp", path)


def tell_key(why):
    tell_karo("key", "Slack の送りの鍵か設定が通らぬ(訳=%s)。直すまで Slack へは出ぬ。台帳と ntfy は今までどおり。" % why)


def tell_blocked(kind, why, text):
    log(kind, "blocked_" + why)
    digest = hashlib.sha256(text.encode("utf-8", "replace")).hexdigest()[:16]
    tell_karo("blocked:" + digest,
              "Slack へ送る前の検めで本文を止めた(訳=%s・呼び=%s)。本文は出していない。"
              "呼んだ側の元を確かめよ(値は書かない)。" % (why, kind))


def screened(kind, text):
    """(checked text, EXIT_OK), or (None, why it is not sent)."""
    verdict = check(text)
    if verdict.blocked:
        tell_blocked(kind, verdict.blocked, text)
        return None, EXIT_BLOCKED
    if verdict.unavailable:
        log(kind, "check_unavailable")
        tell_karo("unavailable",
                  "Slack へ送る前の検めを打てないので送っていない(秘密の設定の file か語の一覧か関門の部品が読めない)。")
        return None, EXIT_FAIL
    return verdict.text, EXIT_OK


# ---------------------------------------------------------------- posting

class Sender:
    def __init__(self):
        self.api = api()
        self.cfg = self.api.load_config()
        self.timeout = _number("SLACK_CALL_TIMEOUT", DEFAULT_CALL_TIMEOUT)
        self.limit = _number("SLACK_HARD_TIMEOUT", HARD_CALL_LIMIT)
        self.gap = _number("SLACK_POST_GAP", DEFAULT_GAP)
        self.posted = 0
        self.receive = bool(self.api.flags().receive)

    def ready(self):
        return bool(self.cfg.bot_token and self.cfg.channel_id)

    def call(self, method, params):
        """One API call in a child process that is killed after self.limit seconds.

        The socket timeout does not bound a slow drip or a name lookup, so the whole process is cut.
        A cut write may have arrived, so it counts as maybe sent.
        """
        parent = os.getpid()
        reader, writer = os.pipe()
        pid = os.fork()
        if pid == 0:
            try:
                os.close(reader)
                self._child(parent, writer, method, params)
            finally:
                os._exit(0)
        os.close(writer)
        data, finished = b"", False
        end = time.monotonic() + self.limit
        try:
            while not finished:
                left = end - time.monotonic()
                if left <= 0 or not select.select([reader], [], [], left)[0]:
                    break
                piece = os.read(reader, 65536)
                data += piece
                finished = not piece
        finally:
            os.close(reader)
            if not finished:
                os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
        write = method == "chat.postMessage"
        try:
            out = json.loads(data.decode()) if finished else None
        except ValueError:
            out = None
        if out is None:
            kind = self.api.MaybeSent if write else self.api.Unreachable
            raise kind("hard_timeout" if not finished else "no_result", method)
        if "ok" in out:
            return out["ok"]
        if out["kind"] == "RateLimited":
            raise self.api.RateLimited(out["retry_after"], method)
        if out["code"] in KEY_ERRORS:
            tell_key(out["code"])
        raise getattr(self.api, out["kind"])(out["code"], method)

    def _child(self, parent, writer, method, params):
        try:
            ctypes.CDLL(None).prctl(1, signal.SIGKILL)   # PR_SET_PDEATHSIG: die with the parent
        except (OSError, AttributeError):
            pass
        if os.getppid() != parent:
            return
        signal.signal(signal.SIGALRM, signal.SIG_DFL)
        signal.alarm(int(self.limit) + 2)
        # a 429 wait that does not fit in the limit is reported as such, not cut as maybe sent
        wait = max(0.0, self.limit - 2 * self.timeout)
        try:
            out = {"ok": self.api.call(method, params, timeout=self.timeout, max_wait=wait)}
        except self.api.RateLimited as error:
            out = {"kind": "RateLimited", "retry_after": error.retry_after}
        except self.api.SlackError as error:
            out = {"kind": type(error).__name__, "code": error.code}
        with os.fdopen(writer, "w", encoding="utf-8") as pipe:
            json.dump(out, pipe)

    def post(self, escaped, thread="", broadcast=False):
        if self.posted:
            time.sleep(self.gap)
        self.posted += 1
        params = {"channel": self.cfg.channel_id, "text": escaped, "unfurl_links": False,
                  "unfurl_media": False}
        if thread:
            params["thread_ts"] = thread
            if broadcast:
                params["reply_broadcast"] = True
        return _s(self.call("chat.postMessage", params).get("ts"))

    def find_own(self, since, thread, matches):
        """Look once at the recent messages for one of ours. Returns its ts or ""."""
        params = {"channel": self.cfg.channel_id, "oldest": "%.6f" % max(since - 120, 0), "limit": 100}
        if thread:
            params["ts"] = thread
            method = "conversations.replies"
        else:
            method = "conversations.history"
        for _ in range(3):
            answer = self.call(method, params)
            for message in answer.get("messages") or []:
                if message.get("bot_id") and matches(_s(message.get("text"))):
                    return _s(message.get("ts"))
            cursor = (answer.get("response_metadata") or {}).get("next_cursor")
            if not cursor:
                break
            params["cursor"] = cursor
        return ""

    def post_once(self, state, key, escaped, thread="", matches=None, broadcast=False, keep=None):
        """Post `escaped` at most once across crashes and unknown outcomes.

        The intent is written before the call. If it is still there on the next try, the recent messages
        are read once and the message is only sent again when it is not there. With `keep`, a mark older
        than that many seconds is forgotten: the same words then are a new message.
        """
        entry = state["sending"].get(key)
        if entry is not None and keep is not None and now() - float(entry.get("since", 0)) > keep:
            del state["sending"][key]
            entry = None
        if entry is not None:
            found = self.find_own(float(entry.get("since", 0)), thread, matches)
            if found:
                del state["sending"][key]
                log("recover", "found", found)
                return found
        else:
            state["sending"][key] = {"since": now()}
            save_state(state)
        try:
            ts = self.post(escaped, thread, broadcast)
        except self.api.MaybeSent:
            raise
        except self.api.SlackError:
            state["sending"].pop(key, None)    # surely not delivered
            save_state(state)
            raise
        state["sending"].pop(key, None)
        return ts


def marker_matches(marker):
    return lambda text: marker in text.split("\n")


def backoff(state, error, mod):
    fails = int(state.get("backoff", {}).get("fails", 0)) + 1
    if isinstance(error, mod.RateLimited):
        seconds = max(float(getattr(error, "retry_after", 0) or 0), 1)
    elif getattr(error, "code", "") in GLOBAL_ERRORS:
        seconds = 600
    else:
        seconds = min(30 * 2 ** (fails - 1), 600)
    state["backoff"] = {"fails": fails, "until": now() + seconds}


def error_code(error):
    return re.sub(r"[^A-Za-z0-9_]", "", _s(getattr(error, "code", "")) or type(error).__name__)[:60]


# ---------------------------------------------------------------- ledger items

def night():
    """True in the night window while features.night_quiet is on. The window lives in lib/night_quiet.sh."""
    script = os.path.join(ROOT, "lib", "night_quiet.sh")
    if not os.path.isfile(script):
        return False
    command = '. "$1" && [ "$(night_quiet_flag "$2")" = on ] && night_quiet_in_window "$3"'
    try:
        return subprocess.run(["bash", "-c", command, "_", script, ROOT, str(int(now()))],
                              stdin=subprocess.DEVNULL, capture_output=True, timeout=5).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def answered_in_slack(rec):
    """Closed by the owner's own reply there: a "done" line would only ring twice."""
    return _s(rec.get("answered_by")) == "lord_inbox" and _s(rec.get("answer_note")) == "slack"


def plan(state, ledger, hold=True):
    """[(action, record)] in ledger order: "head" (not posted yet, or half posted) and "done".

    hold=False also lists what the night window keeps back (used to say "something is left").
    """
    threads, out = state["threads"], []
    since = float(state.get("on_since") or now())
    for rec in ledger:
        rid = rec["id"]
        if state["failed"].get(rid):
            continue
        entry = threads.get(rid)
        if entry is not None:
            if int(entry.get("sent", 0)) < int(entry.get("parts", 0)):
                out.append(("head", rec))
            elif (_s(rec.get("kind")) == "decision" and not is_open(rec) and not entry.get("done")
                    and _s(rec.get("answered_by")) != "superseded" and not answered_in_slack(rec)):
                out.append(("done", rec))
            continue
        if lost(state, rec):
            continue
        if is_open(rec):
            out.append(("head", rec))
            continue
        if _s(rec.get("kind")) != "result":
            continue
        created = created_epoch(rec)
        if created is not None and created >= since - 1 and now() - created <= RESULT_MAX_AGE:
            out.append(("head", rec))
    if hold and out and night():
        out = [(a, r) for a, r in out if is_urgent(_s(r.get("body")))]
    return out


def head_texts(rec, body, receive):
    label = "【お願い】" if _s(rec.get("kind")) == "decision" else "【報告】"
    text = label + "\n" + body.strip()
    if not receive:
        text += "\n" + RECEIVE_OFF_LINE
    parts = chunks(text)
    total = len(parts)
    texts, markers = [], []
    for number, part in enumerate(parts, 1):
        marker = "番号: %s" % rec["id"] if number == 1 else "番号: %s(続き %d/%d)" % (rec["id"], number, total)
        texts.append(part + "\n" + marker)
        markers.append(marker)
    return texts, markers


def post_record(sender, state, rec, ledger_prev):
    """Post one ledger item (or what is left of it). Returns the exit code."""
    rid = rec["id"]
    body, code = screened("item", _s(rec.get("body")))
    if body is None:
        if code != EXIT_BLOCKED:
            return code
        body = BLOCKED_TEXT       # the item still gets its thread, without its text
    texts, markers = head_texts(rec, body, sender.receive)
    entry = state["threads"].get(rid)
    head = entry.get("ts", "") if entry else inherited_thread(rid, ledger_prev, state["threads"])
    continued = bool(head) and entry is None
    sent = int(entry.get("sent", 0)) if entry else 0
    for number in range(sent, len(texts)):
        ts = sender.post_once(state, "%s:%d" % (rid, number + 1), texts[number], head,
                              marker_matches(markers[number]), broadcast=continued and number == 0)
        head = head or ts
        state["last"][head] = ts
        state["threads"][rid] = {"ts": head, "asked_ts": ts, "sent": number + 1,
                                 "parts": len(texts), "kind": _s(rec.get("kind")), "at": now()}
        save_state(state)
        log("item", "ok", ts, "%d/%d" % (number + 1, len(texts)))
    return EXIT_OK


def post_done(sender, state, rec):
    rid = rec["id"]
    line = "済: この件は閉じました(番号: %s)" % rid
    entry = state["threads"][rid]
    ts = sender.post_once(state, "done:" + rid, line, entry["ts"], marker_matches(line))
    entry["done"] = True
    state["last"][entry["ts"]] = ts
    save_state(state)
    log("done", "ok", ts)


def run_actions(sender, state, actions, prev):
    """Run planned actions. Stops at the first Slack-wide failure and waits before the next try."""
    mod = sender.api
    end = time.monotonic() + RUN_BUDGET
    for action, rec in actions:
        if sender.posted >= MAX_PER_RUN or time.monotonic() >= end:
            break
        try:
            if action == "done":
                post_done(sender, state, rec)
            else:
                code = post_record(sender, state, rec, prev)
                if code != EXIT_OK:
                    return code
        except mod.MaybeSent as error:
            backoff(state, error, mod)
            log(action, "maybe_sent")
            return EXIT_MAYBE
        except mod.SlackError as error:
            log(action, error_code(error))
            item_error = not isinstance(error, (mod.RateLimited, mod.Unreachable)) \
                and getattr(error, "code", "") not in GLOBAL_ERRORS
            if item_error:
                tries = state.setdefault("tries", {})
                tries[rec["id"]] = int(tries.get(rec["id"], 0)) + 1
                if tries[rec["id"]] >= ITEM_TRIES:
                    state["failed"][rec["id"]] = error_code(error)
                    state["threads"].get(rec["id"], {}).update(done=True)
                    tell_karo("item:" + rec["id"],
                              "Slack が件を %d 回断ったので出すのをやめた(件=%s・訳=%s)。台帳には残っている。"
                              % (ITEM_TRIES, rec["id"], error_code(error)))
                    continue
            backoff(state, error, mod)
            return EXIT_FAIL
        state.pop("backoff", None)
    return EXIT_OK


# ---------------------------------------------------------------- commands

def opened():
    """The sender when sending is on and configured, else (None, exit code)."""
    mod = api()
    if not mod.flags().send:
        mark_off()
        return None, EXIT_OFF
    sender = Sender()
    if not sender.ready():
        log("config", "missing")
        tell_key("config_missing")
        return None, EXIT_FAIL
    return sender, EXIT_OK


def has_pending():
    """True when post-pending has something to do now. Reads local files only; never the network.

    Call it on every round, also while sending is off: that is how an off period is noticed.
    """
    if not api().flags().send:
        mark_off()
        return False
    state = load_state()
    if float(state.get("backoff", {}).get("until", 0)) > now():
        return False
    if state.get("off") or "on_since" not in state:
        return True
    return bool(plan(state, load_ledger()))


def post_pending():
    sender, code = opened()
    if sender is None:
        return code
    with locked(0) as mine:
        if not mine:
            return EXIT_FAIL    # another process is sending: whatever is left is seen on the next call
        state = load_state()
        stamp_on(state)
        ledger = load_ledger()
        if float(state.get("backoff", {}).get("until", 0)) > now():
            save_state(state)
            return EXIT_FAIL if plan(state, ledger, hold=False) else EXIT_OK
        code = run_actions(sender, state, plan(state, ledger), predecessors(ledger))
        save_state(state)
        if code == EXIT_OK and plan(state, ledger, hold=False):
            code = EXIT_FAIL    # left over (too many for one run, or held until the night window ends)
    return code


NOTHING = -1   # ensure: there is no item to post (unknown, or a decision that is already closed)


def posted(entry):
    return bool(entry) and int(entry.get("sent", 0)) >= int(entry.get("parts", 0))


def post_head(sender, state, ledger, rec):
    """Post the item now if it is not out yet. Returns an exit code, or NOTHING when it is not to be posted."""
    if posted(state["threads"].get(rec["id"])):
        return EXIT_OK
    if (_s(rec.get("kind")) == "decision" and not is_open(rec)) or lost(state, rec):
        return NOTHING
    state["failed"].pop(rec["id"], None)
    code = run_actions(sender, state, [("head", rec)], predecessors(ledger))
    if code == EXIT_OK and not posted(state["threads"].get(rec["id"])):
        code = EXIT_FAIL
    return code


def ensure_item(sender, lr):
    with locked(sender.timeout) as mine:
        if not mine:
            return EXIT_FAIL
        state = load_state()
        stamp_on(state)
        ledger = load_ledger()
        rec = next((r for r in ledger if r["id"] == lr), None)
        if posted(state["threads"].get(lr)):
            return EXIT_OK
        code = NOTHING if rec is None else post_head(sender, state, ledger, rec)
        if code == NOTHING:
            log("ensure", "nothing_to_post")
        save_state(state)
    return code


def ensure(lr):
    sender, code = opened()
    if sender is None:
        return code
    code = ensure_item(sender, lr)
    return EXIT_FAIL if code == NOTHING else code


def plain(text):
    """What two texts are compared by: no leading marks, no item-number lines, no white space."""
    start = 0
    while start < len(text) and (text[start].isspace() or unicodedata.category(text[start]) in ("So", "Mn", "Cf")):
        start += 1
    return "".join(NUMBER_RE.sub("", text[start:]).split())


def same_words(text, body):
    """True when a notice says nothing the item does not: equal, or wholly inside it (10 characters or more)."""
    words, item = plain(text), plain(body)
    return bool(words) and (words == item or (len(words) >= MIN_CONTAINED and words in item))


def find_ref(text):
    """The item a notice names: an id in the text (open ones first), or the body of a new open item."""
    ledger = load_ledger()
    records = {r["id"]: r for r in ledger}
    named = [rid for rid in LR_RE.findall(text) if rid in records]
    if named:
        return next((rid for rid in named if is_open(records[rid])), named[0])
    for rec in reversed(ledger):
        created = created_epoch(rec)
        if is_open(rec) and created is not None and now() - created <= SAME_BODY_WINDOW \
                and same_words(text, _s(rec.get("body"))):
            return rec["id"]
    return ""


def notice_to_item(sender, lr, text, body):
    """Send a notice into the thread of the item it names. NOTHING: there is no thread to use.

    Success means the words are in Slack. When nothing could be added the answer is a failure, so that
    ntfy.sh sends the text on the other channel.
    """
    with locked(sender.timeout) as mine:
        if not mine:
            return EXIT_FAIL
        state = load_state()
        stamp_on(state)
        ledger = load_ledger()
        rec = next((r for r in ledger if r["id"] == lr), None)
        if rec is not None:
            code = post_head(sender, state, ledger, rec)
            if code not in (EXIT_OK, NOTHING):
                save_state(state)
                return code
        entry = state["threads"].get(lr)
        if not entry or not entry.get("ts"):
            save_state(state)
            return NOTHING
        head = entry["ts"]
        fresh = now() - float(entry.get("at", 0)) <= SAME_BODY_WINDOW    # the item has just rung
        if rec is not None and fresh and same_words(text, _s(rec.get("body"))):
            log("notice", "same_as_item")
            save_state(state)
            return EXIT_OK
        key = hashlib.sha256((lr + "\0" + body).encode("utf-8", "replace")).hexdigest()[:16]
        noted = {k: t for k, t in state.get("noted", {}).items() if now() - float(t) <= SAME_BODY_WINDOW}
        if key in noted:
            log("notice", "duplicate")
            save_state(state)
            return EXIT_FAIL
        mod = sender.api
        try:
            for number, part in enumerate(chunks(body), 1):
                want = normalized(part)
                # not counted as our last post in the thread: "Aで" after a reminder still closes the item
                ts = sender.post_once(state, "note:%s:%d" % (key, number), part, head,
                                      lambda got, want=want: normalized(got) == want,
                                      broadcast=number == 1 and not fresh, keep=SAME_BODY_WINDOW)
                log("notice", "ok", ts)
        except mod.MaybeSent:
            log("notice", "maybe_sent")
            save_state(state)
            return EXIT_MAYBE
        except mod.SlackError as error:
            log("notice", error_code(error))
            save_state(state)
            return EXIT_FAIL
        noted[key] = now()
        state["noted"] = noted
        save_state(state)
    return EXIT_OK


def notice(text, ref=""):
    sender, code = opened()
    if sender is None:
        return code
    if not ref:
        with contextlib.suppress(Exception):    # an unreadable ledger must not stop a notice
            ref = find_ref(text)
    safe, code = screened("notice", text)
    if safe is None and code != EXIT_BLOCKED:
        return code
    body = BLOCKED_TEXT if safe is None else safe
    if ref:
        sent = notice_to_item(sender, ref, text, body)
        if sent != NOTHING:
            return code if sent == EXIT_OK else sent
    head = ""
    try:
        for part in chunks(body):
            ts = sender.post(part, head)
            head = head or ts
            log("notice", "ok", ts)
    except sender.api.MaybeSent:
        log("notice", "maybe_sent")
        return code if head else EXIT_MAYBE
    except sender.api.SlackError as error:
        log("notice", error_code(error))
        return code if head else EXIT_FAIL
    return code


def check_text(text):
    """For ntfy.sh while sending is on: a text holding a secret is replaced on both channels."""
    hit = secret_hit(text)
    if not hit:
        return EXIT_OK
    tell_blocked("ntfy", hit, text)
    print(BLOCKED_TEXT)
    return EXIT_BLOCKED


def inbox_reference(msg_id):
    """The head ts that scripts/slack_intake.py wrote for an inbox message, or ""."""
    import yaml
    base = queue_dir()
    files = [os.path.join(base, "inbox", "shogun.yaml")]
    files += sorted(glob.glob(os.path.join(glob.escape(base), "archive", "inbox_shogun_*.yaml")), reverse=True)
    for path in files:
        try:
            with open(path, encoding="utf-8") as f:
                text = f.read()
            if msg_id not in text:
                continue
            data = yaml.load(text, Loader=getattr(yaml, "CSafeLoader", yaml.SafeLoader))
        except (OSError, yaml.YAMLError):
            continue
        for message in (data or {}).get("messages") or []:
            if isinstance(message, dict) and message.get("id") == msg_id:
                ts = _s(message.get("slack_ref"))     # the head ts only
                if TS_RE.fullmatch(ts):
                    return ts
    return ""


def reply(to, text):
    sender, code = opened()
    if sender is None:
        return code
    if LR_RE.fullmatch(to):
        entry = load_state()["threads"].get(to)
        if entry is None:
            code = ensure(to)
            if code != EXIT_OK:
                return code
            entry = load_state()["threads"].get(to)
        head = entry["ts"]
    else:
        head = inbox_reference(to)
        if not head:
            sys.stderr.write("slack_post: その文のスレッドが受信箱に見つからない: %s\n" % to)
            return EXIT_FAIL
    with locked(sender.timeout) as mine:
        if not mine:
            return EXIT_FAIL
        state = load_state()
        safe, code = screened("reply", text)
        if safe is None:
            return code
        mod = sender.api
        stamp = hashlib.sha256((head + "\0" + safe).encode("utf-8", "replace")).hexdigest()[:16]
        try:
            for number, part in enumerate(chunks(safe), 1):
                want = normalized(part)
                ts = sender.post_once(state, "reply:%s:%d" % (stamp, number), part, head,
                                      lambda got, want=want: normalized(got) == want, keep=SAME_BODY_WINDOW)
                state["last"][head] = ts
                log("reply", "ok", ts)
        except mod.MaybeSent:
            log("reply", "maybe_sent")
            save_state(state)
            return EXIT_MAYBE
        except mod.SlackError as error:
            log("reply", error_code(error))
            save_state(state)
            return EXIT_FAIL
        save_state(state)
    return EXIT_OK


def open_ids():
    """The ids lord_reports.sh lists as open (it runs its own closing judgement first)."""
    script = os.path.join(ROOT, "scripts", "lord_reports.sh")
    done = subprocess.run(["bash", script, "open"], stdin=subprocess.DEVNULL, capture_output=True,
                          env=dict(os.environ, LORD_REPORTS_FILE=ledger_file()), timeout=30, check=True)
    return [line.split("\t")[0] for line in done.stdout.decode("utf-8", "replace").splitlines() if line.strip()]


def ask_line(body):
    """The second non-empty line of a report is what the owner is asked to do."""
    lines = [" ".join(x.split()) for x in body.splitlines() if x.strip()]
    if not lines:
        return ""
    return (lines[1] if len(lines) > 1 else lines[0])[:150]


def digest():
    sender, code = opened()
    if sender is None:
        return code
    day = datetime.datetime.fromtimestamp(now()).strftime("%Y-%m-%d")
    with locked(sender.timeout) as mine:
        if not mine:
            return EXIT_FAIL
        state = load_state()
        if state.get("digest_day") == day or night():
            return EXIT_OK
        ids = open_ids()
        if not ids:
            return EXIT_OK
        records = {r["id"]: r for r in load_ledger()}
        safe_lines = []
        for number, rid in enumerate(ids, 1):
            line = "%d. %s(番号: %s)" % (number, ask_line(_s(records.get(rid, {}).get("body"))), rid)
            safe, code = screened("digest", line)
            if safe is None:
                if code != EXIT_BLOCKED:
                    return code
                safe = "%d. %s(番号: %s)" % (number, BLOCKED_TEXT, rid)
            safe_lines.append(safe)
        mod = sender.api
        base = ""
        with contextlib.suppress(mod.SlackError):
            base = _s(sender.call("auth.test", {}).get("url"))
        lines = []
        for line, rid in zip(safe_lines, ids):
            line = escape(line)
            entry = state["threads"].get(rid)
            if base.startswith("https://") and entry:
                line += " <%sarchives/%s/p%s|スレッド>" % (base, sender.cfg.channel_id, entry["ts"].replace(".", ""))
            lines.append(line)
        head_line = "未回答のまとめ(%s・%d 件)" % (day, len(ids))
        parts, cur = [], head_line
        for line in lines:
            if len(cur) + len(line) + 1 > CHUNK:
                parts.append(cur)
                cur = head_line + " の続き %d" % (len(parts) + 1)
            cur += "\n" + line
        parts.append(cur if sender.receive else cur + "\n" + RECEIVE_OFF_LINE)
        head = ""
        try:
            for number, part in enumerate(parts[:MAX_CHUNKS], 1):
                marker = part.split("\n", 1)[0]
                ts = sender.post_once(state, "digest:%s:%d" % (day, number), part, head, marker_matches(marker))
                head = head or ts
                log("digest", "ok", ts, len(ids))
        except mod.MaybeSent:
            log("digest", "maybe_sent")
            save_state(state)
            return EXIT_MAYBE
        except mod.SlackError as error:
            log("digest", error_code(error))
            save_state(state)
            return EXIT_FAIL
        state["digest_day"] = day
        save_state(state)
    return EXIT_OK


# ---------------------------------------------------------------- read side (used by slack_intake / slack_bridge)

def lookup(thread_ts):
    """{"lr","open","close_on","body","asked_ts","last_post_ts"} for the thread with this head, or None.

    Local files only. asked_ts is the post that carried this item's text (its last part).
    """
    state = load_state()
    threads = state["threads"]
    ids = [rid for rid, e in threads.items() if e.get("ts") == thread_ts]
    if not ids:
        return None
    records = {r["id"]: r for r in load_ledger()}
    open_ones = [i for i in ids if i in records and is_open(records[i])]
    rid = sorted(open_ones or ids, key=lambda i: float(threads[i].get("asked_ts") or 0))[-1]
    rec = records.get(rid) or {}
    # two open items in one thread cannot be told apart by a reply: never close one by itself
    return {"lr": rid, "open": len(open_ones) == 1, "close_on": close_on_of(rec), "body": _s(rec.get("body")),
            "asked_ts": _s(threads[rid].get("asked_ts")), "last_post_ts": _s(state["last"].get(thread_ts))}


def open_threads():
    """Head ts of every thread with an open item, or one closed in the last 7 days."""
    threads = load_state()["threads"]
    if not threads:
        return []
    records = {r["id"]: r for r in load_ledger()}
    out = set()
    for rid, entry in threads.items():
        rec = records.get(rid)
        if rec is None or _s(rec.get("kind")) != "decision":
            continue
        closed = created_epoch({"created_at": rec.get("answered_at")})
        if is_open(rec) or (closed is not None and now() - closed <= CLOSED_WATCH):
            out.add(entry["ts"])
    return sorted(out)


# ---------------------------------------------------------------- command line

class Usage(ValueError):
    """The command line or the input was wrong (other errors are not usage errors)."""


def usage():
    sys.stderr.write("usage: slack_post.py notice|reply|post-pending|ensure|digest|check|lookup|open-threads\n")
    return EXIT_USAGE


def options(args, valued=(), flags=()):
    out = {}
    for arg in args:
        name, eq, value = arg.partition("=")
        if eq and name in valued:
            out[name] = value
        elif arg in flags:
            out[arg] = True
        else:
            raise Usage(arg)
    return out


def stdin_text():
    text = sys.stdin.buffer.read().decode("utf-8", "replace")
    if not text.strip():
        raise Usage("empty text")
    return text


def run(argv):
    if not argv:
        return usage()
    command, rest = argv[0], argv[1:]
    try:
        if command == "notice":
            ref = options(rest, valued=("--ref",), flags=("--urgent",)).get("--ref", "")
            return notice(stdin_text(), ref if LR_RE.fullmatch(ref) else "")
        if command == "check":
            options(rest)
            return check_text(stdin_text())
        if command == "reply":
            to = options(rest, valued=("--to",)).get("--to", "")
            if not (LR_RE.fullmatch(to) or MSG_RE.fullmatch(to)):
                return usage()
            return reply(to, stdin_text())
        if command == "post-pending":
            if options(rest, flags=("--check",)):
                return EXIT_OK if has_pending() else EXIT_FAIL
            return post_pending()
        if command == "ensure":
            lr = options(rest, valued=("--lr",)).get("--lr", "")
            return ensure(lr) if LR_RE.fullmatch(lr) else usage()
        if command == "digest":
            options(rest)
            return digest()
        if command == "lookup":
            thread = options(rest, valued=("--thread",)).get("--thread", "")
            print(json.dumps(lookup(thread), ensure_ascii=False))
            return EXIT_OK
        if command == "open-threads":
            options(rest)
            for ts in open_threads():
                print(ts)
            return EXIT_OK
    except Usage:
        return usage()
    return usage()


def main():
    try:
        code = run(sys.argv[1:])
    except Exception as error:   # the message of an exception may hold text we must not print
        log("main", "error_" + type(error).__name__)
        sys.stderr.write("slack_post: 失敗(%s)\n" % type(error).__name__)
        code = EXIT_FAIL
    if code == EXIT_MAYBE:
        sys.stderr.write("slack_post: 届いたか分からない。Slack を見てから打ち直す\n")
    elif code == EXIT_OFF:
        sys.stderr.write("slack_post: 旗 slack_send が off\n")
    elif code == EXIT_BLOCKED:
        sys.stderr.write("slack_post: 送る前の検めで止めた\n")
    elif code == EXIT_FAIL and sys.argv[1:2] != ["post-pending"]:
        sys.stderr.write("slack_post: 届いていない(logs/slack/post.log を見る)\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
