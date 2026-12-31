#!/usr/bin/env python3
"""slack_bridge.py — Slack の窓口の「A つなぐ・読む部分」(cmd_556)。

常に動く 1 つの process(flock で 1 つだけ)。すること:
  - slack_receive が on: 公式の部品の Socket Mode でつなぎ、合図の中身を B(slack_intake)の
    accept に渡してから受け取りの返事をする。drain は別の thread で呼び、渡し終えた殿の文には
    受け取りの印(絵文字 1 つ)を付ける。
  - 渡し残しを残さないために、drain は旗に関わらず 10 秒ごとに呼ぶ(手元だけ)。
  - 読み直し(history / replies)は、起きた時・つなぎ直した時・6 時間ごとだけ。
    読みと読みの間は 180 秒以上。1 時間に 10 回を超えたら 30 分に 1 回へ落とす。
  - つながって見えて止まっている形(ア ping の途切れ / イ 自分の文の合図が戻らない /
    ウ つながっていた間の文に合図が無かった)に気づいてつなぎ直し、10 分直らなければ ntfy。
  - つなぎ直しても戻らない時は、process ごと起き直す(1 日 3 回まで)。
  - hello の接続の数が自分のつなぎより多い形が張り直した後も続いたら ntfy(鍵の漏れの疑い)。
  - slack_send が on: 10 秒ごとに C の has_pending() を見て(旗が off の間も)、在れば post-pending を子の process で打つ。

打ち方:
  slack_bridge.py run
  slack_bridge.py once --source=boot|manual   1 回読むだけ(run が動いていれば run に頼む)
  slack_bridge.py status                      手元の状態を出す(網に出ない)

記録と状態は logs/slack/(SLACK_STATE_DIR で差し替え)。記録に書くのは刻・ts・種類・件数・
終わりの値だけで、本文・利用者の番号・鍵・接続の URL は書かない。
公式の部品(slack_sdk)は .venv-slack/ の物を使う。無い・壊れた時は、run の受け(つなぎと
読み直し)だけが止まり、送りと渡し残しの受け渡しは続く(once の読みは部品を使わない)。間を空けて
やり直し、1 日 1 度 ntfy で知らせる。
送る部品(slack_post.py)が読めない時は、送りの回りだけが止まる。間を空けて読み直し、
slack_send が on なら 1 日 1 度 ntfy で知らせる。
送る部品が読めても、has_pending か post-pending の失敗が 10 分続く時は、slack_send が on なら 1 日 1 度
ntfy で知らせる。投稿が 1 つでも通れば数え直す。
"""
import datetime
import fcntl
import hashlib
import importlib
import json
import logging
import os
import queue
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

SCRIPT = Path(__file__).resolve()
ROOT = SCRIPT.parent.parent
sys.path.insert(0, str(SCRIPT.parent))

DAY = 86400.0
WINDOW = 7 * DAY          # 読み直しで遡る幅
RETENTION = 90 * DAY      # 無料の範囲で読める古さ
MARK_OVERLAP = 600.0      # 印の手前も読み直す幅(二重は B が弾く)
COUNT_THREADS = 40        # 初めての時に、前の返事を数えるスレッドの上限
REACTION = "eyes"         # 受け取りの印
PAGE_LIMIT = 200
LOG_MAX_BYTES = 262144

# 待ちと上限(秒)。SLACK_TEST=1 の時だけ SLACK_BRIDGE_TUNE(JSON)で差し替えられる。
DEFAULTS = {
    "tick": 1.0,              # 主の回りの間
    "idle": 60.0,             # 旗が全部 off・鍵が足りない間の見直し
    "flag_every": 10.0,       # 動いている間の旗の読み直し(off から 60 秒以内に閉じる)
    "min_gap": 180.0,         # 読みと読みの間の下限
    "burst_limit": 10,        # 1 時間の読みの数の上限
    "degraded_gap": 1800.0,   # 超えた後の間
    "periodic": 6 * 3600.0,   # 定期の読み(1 日 4 回)
    "ping_interval": 5.0,
    "echo_wait": 120.0,       # 送った文の合図を待つ長さ
    "hello_wait": 30.0,       # つないだ後、hello を待つ長さ
    "stall_notify": 600.0,    # 直らない時に ntfy するまで
    "stable": 600.0,          # 「直った」を知らせるまで、続けてつながる長さ
    "healthy": 30.0,          # ping の形の止まりが直ったとみなす長さ
    "missed_head": 30.0,      # hello の直後の文は「合図が無い」と数えない
    "missed_tail": 120.0,     # 読みの直前の文も数えない
    "send_every": 10.0,
    "drain_every": 10.0,
    "send_streak_gap": 900.0, # 送りの失敗がこれより空けば数え直す(呼び直しの間の最長 600 秒より長く)
    "drain_inline": False,    # 試験用: drain を主の回りで呼ぶ
    "notify_retry": 60.0,     # ntfy が出せなかった時の、次の試しまで
    "sdk_retry": 3600.0,      # 公式の部品が読めない時の、次の試しまで
    "warning_gap": 5.0,       # 切れる予告が続く時の、張り直しの間の下限
    "extra_wait": 60.0,       # 知らないつなぎが在る形を、もう 1 度確かめるまで
    "restart_after": 900.0,   # つなぎ直しても戻らない時に、process ごと起き直すまで
    "restart_limit": 3,       # 起き直しの 1 日の回数
}
RETRY_CONN = [5, 10, 20, 40, 60]                      # 切れ・つなげない時の張り直しの間
RETRY_SILENT = [60, 120, 240, 480, 1800]              # 合図が来ない形の張り直しの間
POST_RETRY = [60, 120, 300, 600]
# 出来事がその時にしか分からない知らせ。出せるまで state に残し、1 日 1 度まで。
OWED_DAILY = ("gap", "limited", "degraded", "extra_conn")
CHILD_TIMEOUT = 300.0
# post-pending の終わりの値のうち、それだけで失敗でないと言える物(0 済んだ・送る物が無い / 4 旗が off)。
# 1 は夜の保留や上限の残りでも返るので、投稿が通ったか(sent.jsonl の変わり)と合わせて数える。
POST_NOT_FAILED = (0, 4)

TEXT = {
    "stall": "Slack とのつながりが止まっているようです(10 分たっても直りません)。指示は端末か画面の Claude からも出せます。",
    "stall_silent": "Slack からの合図が届いていません(つなぎ直した後も確かめられません)。指示は端末か画面の Claude からも出せます。",
    "recovered": "Slack とのつながりが直りました。",
    "degraded": "Slack のつなぎ直しが多いため、読み直しを 30 分に 1 回に落としました。Slack の指示の届きが遅れることがあります。",
    "gap": "陣が止まっていた間が 7 日を超えました。古い用件への返事は拾えていないことがあります。大事な返事は新しい投稿で書き直してください。",
    "limited": "Slack の無料の範囲(90 日)より古い投稿は読めませんでした。",
    "read_fail": "Slack の読み直しが 10 分以上失敗し続けています。指示は端末か画面の Claude からも出せます。",
    "no_sdk": "Slack の部品が使えないため、Slack の指示を受けられません。指示は端末か画面の Claude から出してください。",
    "started": "Slack の受けを始めました。その前に書かれた文 %s 件は指示として扱っていません。必要なら書き直してください。",
    "drain_fail": "Slack で受けた文を、10 分以上将軍へ渡せていません。急ぎの指示は端末か画面の Claude から出してください。",
    "tick_fail": "Slack の窓口が 10 分以上うまく動いていません。指示は端末か画面の Claude からも出せます。",
    "extra_conn": "Slack の接続用の鍵を、ほかの誰かが使っているかもしれません。指示の届きが遅れたら、Slack の画面で鍵を作り直してください。",
    "bad_state": "Slack の読みの印が失われていたため、前に受けた所から読み直します。",
    "no_post": "Slack へ送る部品が読み込めないため、Slack への送りが止まっています。陣からの知らせは ntfy(携帯の通知)と端末で確認してください。",
    "send_fail": "Slack への送りが 10 分以上失敗し続けています。陣からの知らせは ntfy(携帯の通知)と端末で確認してください。",
}


def tune():
    values = dict(DEFAULTS)
    if os.environ.get("SLACK_TEST") == "1":
        values.update(json.loads(os.environ.get("SLACK_BRIDGE_TUNE") or "{}"))
    return values


def state_dir():
    return Path(os.environ.get("SLACK_STATE_DIR") or ROOT / "logs" / "slack")


def due(now, at, width):
    """次の刻 at が来たか。at が待ちの幅 width より先に在れば、時計が戻ったと見て今とする。"""
    return not now < at <= now + width


def fts(value):
    """ts の字を数に。読めなければ 0。"""
    try:
        return float(value)
    except (TypeError, ValueError):
        return 0.0


def ts_text(value):
    return "%.6f" % value


def error_word(exc):
    """記録に書ける形の失敗の名。例外の字は載せない(URL が混じり得る)。"""
    code = getattr(exc, "code", None)
    word = type(exc).__name__
    if isinstance(code, str) and code.replace("_", "").isalnum() and len(code) <= 60:
        word += ":" + code
    return word


def write_atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=".tmp-")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(data, handle)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(tmp, str(path))


class Log:
    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()

    def __call__(self, what, **fields):
        words = [datetime.datetime.now().astimezone().isoformat(timespec="seconds"), what]
        words += ["%s=%s" % (k, v) for k, v in fields.items()]
        with self.lock:
            try:
                self.path.parent.mkdir(parents=True, exist_ok=True)
                if self.path.exists() and self.path.stat().st_size > LOG_MAX_BYTES:
                    tail = self.path.read_bytes()[-LOG_MAX_BYTES // 2:]
                    self.path.write_bytes(tail[tail.find(b"\n") + 1:])
                with open(self.path, "a", encoding="utf-8") as handle:
                    handle.write(" ".join(words) + "\n")
            except OSError:
                pass


class Clock:
    def now(self):
        return time.time()


class Stopped(Exception):
    """止める合図を受けた(読みの途中で抜ける)。"""


# ---- 状態 ----

def fresh_state():
    return {
        "init_ts": None, "mark": None, "last_ok_read": None, "pending": True,
        "read_times": [], "trigger_times": [], "degraded": False, "threads": {},
        "read_count": 0, "last_read_at": None, "last_connected_at": None,
        "last_signal_at": None, "connected": False, "suspect": None,
        "echo_seen": False, "notified": {}, "read_fail_since": None,
        "count_before": False, "owed_started": None, "stall_count": ["", 0],
        "restarts": ["", 0], "carried": None,
        "latest_reply_seen": False, "reconnects": ["", 0], "reconnects_since_start": 0,
        "reaction_failures": 0, "reaction_failed_at": None,
    }


# ---- 公式の部品のつなぎ ----

def quiet_sdk():
    """公式の部品の記録を黙らせる(接続の URL は使い捨ての鍵を含む)。"""
    for name in ("slack_sdk", "slack_bridge.sdk"):
        logger = logging.getLogger(name)
        logger.handlers[:] = [logging.NullHandler()]
        logger.propagate = False
        logger.setLevel(logging.CRITICAL + 10)
        logger.disabled = True
    logging.lastResort = None


def peer_closed(sock):
    """相手が TCP を閉じたか。部品は閉じに気づくまで 20 秒超 CPU を 1 個使い切るので、先に見る。"""
    try:
        raw = socket.socket(fileno=os.dup(sock.fileno()))
    except (OSError, ValueError):
        return True
    try:
        return raw.recv(1, socket.MSG_PEEK | socket.MSG_DONTWAIT) == b""
    except (BlockingIOError, InterruptedError):
        return False
    except OSError:
        return True
    finally:
        raw.close()


class SdkTransport:
    """1 本の Socket Mode のつなぎ。張り直しは呼び手がする(部品の自動の張り直しは使わない)。"""

    def __init__(self, api, app_token, ping_interval, on_request, on_warning, on_hello):
        quiet_sdk()
        try:
            from slack_sdk.socket_mode import SocketModeClient
            from slack_sdk.socket_mode.response import SocketModeResponse
            from slack_sdk.web import WebClient
        except Exception as exc:
            raise ImportError("slack_sdk: %s" % type(exc).__name__) from None

        transport = self

        class Client(SocketModeClient):
            def issue_new_wss_url(self):
                url = api.call("apps.connections.open", {}, token_kind="app")["url"]
                api.check_url(url)
                return url

            def connect_to_new_endpoint(self, force=False):
                on_warning(transport)

        def on_message(_client, message, _raw):
            if message.get("type") == "hello":
                on_hello(transport, message.get("num_connections"))

        self._response = SocketModeResponse
        logger = logging.getLogger("slack_bridge.sdk")
        self.client = Client(
            app_token=app_token,
            logger=logger,
            web_client=WebClient(base_url=api.api_base(), logger=logger),
            auto_reconnect_enabled=False,
            ping_interval=ping_interval,
            concurrency=4,
        )
        self.client.message_listeners.append(on_message)
        self.client.socket_mode_request_listeners.append(
            lambda _client, req: on_request(transport, req.type, req.envelope_id, req.payload))

    def connect(self):
        self.client.connect()
        if not self.client.is_connected():
            raise ConnectionError("not connected")

    def alive(self):
        if not self.client.is_connected():
            return False
        sock = getattr(self.client.current_session, "sock", None)
        return sock is not None and not peer_closed(sock)

    def ack(self, envelope_id):
        self.client.send_socket_mode_response(self._response(envelope_id=envelope_id))

    def close(self):
        try:
            self.client.close()
        except Exception:
            pass


def file_sig(path):
    """file の変わりを見る印(無い・読めなければ None)。"""
    try:
        stat = os.stat(path) if path else None
    except OSError:
        return None
    return (stat.st_mtime_ns, stat.st_size) if stat else None


# ---- 本体 ----

class Bridge:
    """1 回の tick で、今の刻に要る事を 1 通りする。刻・口・部品は外から差し替えられる。"""

    def __init__(self, api, intake, post, transport_factory, notify, clock=None,
                 spawn_post=None, directory=None, settings=None, post_loader=None):
        self.api = api
        self.intake = intake
        self.post = post
        self.post_loader = post_loader
        self.post_next_load = 0.0
        self.transport_factory = transport_factory
        self.notify_out = notify
        self.clock = clock or Clock()
        self.spawn_post = spawn_post
        self.dir = Path(directory or state_dir())
        self.t = settings or tune()
        self.log = Log(self.dir / "bridge.log")
        self.state_path = self.dir / "bridge_state.json"
        self.stop = threading.Event()
        self.wake = threading.Event()
        self.events = queue.Queue()

        self.flags = None
        self.cfg = None
        self.next_flag_check = 0.0
        self.receive_on = False
        self.send_on = False
        self.transport = None
        self.connected_since = None   # 今のつなぎの hello の刻
        self.hello_deadline = None
        self.sdk_broken_until = 0.0
        self.read_blocked_until = 0.0  # Slack に「後で」と言われた刻
        self.reconnected = False      # 張り直した(入れ替えの見直しの合図)
        self.own_connections = 1      # hello の時に自分が張っている数(張り替えの間は 2)
        self.extra_check_at = None
        self.extra_checked = False
        self.owe_recovered = False
        self.drain_thread = None
        self.drain_fail_since = None
        self.notify_wait = {}
        self.suspect = None
        self.reconnect_at = 0.0
        self.short_drops = 0
        self.last_warning_connect = 0.0
        self.warned = None
        self.team_id = None
        self.echo_signals = {}        # 合図で来た ts -> 受けた刻
        self.echo_waiting = {}        # 送った ts -> 送った刻
        self.echo_seen_entries = set()
        self.sent_sig = None
        self.next_send = 0.0
        self.post_child = None
        self.pending_failed = False
        self.post_retry_at = None
        self.post_failures = 0
        self.post_sent_sig = None     # 子を起こした時の sent.jsonl
        self.send_fails = {}          # "check" / "post" -> [続きの始め, 最後の失敗, 回数]
        self.next_drain = 0.0
        self.drain_due = True
        self.saved = None
        self.restart_wanted = False
        self.st = self.load_state()
        self.st["reconnects_since_start"] = 0
        self.opened_once = False      # この起こしで 1 度でもつないだか
        # 起き直しの前から続く止まりは引き継ぐ(知らせを 2 度出さない・直ったら知らせる)
        self.suspect = self.st["carried"]
        self.st["carried"] = None
        if self.suspect:
            self.suspect.update(next=0.0, restarted=self.clock.now())
            self.st["suspect"] = "conn"
        self.load_post(self.clock.now())    # 初めの読みで C の開いた用件が要る

    # -- 送る部品 --

    def load_post(self, now):
        """C が読めていれば True。読めなければ間を空けて読み直す(戻れば送りも戻る)。"""
        if self.post is not None:
            return True
        if self.post_loader is None or not due(now, self.post_next_load, self.t["sdk_retry"]):
            return False
        try:
            self.post = self.post_loader()
        except Exception as exc:
            self.post_next_load = now + self.t["sdk_retry"]
            self.log("post_unavailable", error=error_word(exc))
            return False
        if self.post_next_load:
            self.log("post_available")
        return True

    def post_broken(self):
        """読めていた C の file が、今は読めない形になっている(子の process が落ち続ける)。"""
        path = getattr(self.post, "__file__", None)
        if not path:
            return False
        try:
            compile(Path(path).read_bytes(), path, "exec")
        except (SyntaxError, ValueError, OSError):
            return True
        return False

    # -- 状態 --

    def load_state(self):
        st = fresh_state()
        broken = missing = False
        try:
            data = json.loads(self.state_path.read_text(encoding="utf-8"))
            if not isinstance(data, dict):
                raise ValueError("not a dict")
            st.update(data)
        except FileNotFoundError:
            missing = True
        except (OSError, ValueError):
            broken = True
            self.log("state_broken")
        last = self.spool_last_ts() if (broken or missing) else None
        if last is not None:
            # 「初めて」と扱うと止まっていた間の文を失うので、前に受けた所から読む。
            # 控えが空なら 1 通も受けていないので、壊れていても「初めて」でよい。
            since = last
            st.update(init_ts=ts_text(since), mark=ts_text(since), last_ok_read=since, owed_started=None)
            st["notified"]["bad_state_owed"] = True
        st["connected"] = False
        st["suspect"] = None
        st["pending"] = True     # 起きた時は読む
        return st

    def spool_last_ts(self):
        """B の控えに在る一番新しい文の番号(在るのは、受けを前に動かした印)。"""
        try:
            text = (self.dir / "spool.jsonl").read_text(encoding="utf-8", errors="replace")
        except OSError:
            return None
        found = []
        for line in text.splitlines():
            try:       # 1 行の "k" = 会話:ts。行の中のほかの刻(書いた刻)は見ない
                found.append(float(str(json.loads(line)["k"]).rsplit(":", 1)[1]))
            except (ValueError, KeyError, TypeError, IndexError):
                continue
        return max(found) if found else None

    def save_state(self):
        text = json.dumps(self.st, sort_keys=True)
        if text != self.saved:
            write_atomic(self.state_path, self.st)
            self.saved = text

    def init_marks(self, now):
        """初めての時は、この時までを既知とする(渡さない)。印は 1 度だけ決めて保存する。"""
        if self.st["init_ts"] is None:
            self.st.update(init_ts=ts_text(now), mark=ts_text(now), last_ok_read=now,
                           count_before=True)
            self.save_state()

    # -- 知らせ --

    def notify(self, kind, *values):
        """出せたら True。出せなかった物は、notify_retry 秒より後にまた試す。"""
        now = self.clock.now()
        if not due(now, self.notify_wait.get(kind, 0), self.t["notify_retry"]):
            return False
        self.log("notify", kind=kind)
        try:
            self.notify_out(TEXT[kind] % values if values else TEXT[kind])
        except Exception as exc:
            self.log("notify_failed", kind=kind, error=error_word(exc))
            self.notify_wait[kind] = now + self.t["notify_retry"]
            return False
        return True

    def today(self):
        return datetime.date.fromtimestamp(self.clock.now()).isoformat()

    def notify_daily(self, kind):
        day = self.today()
        if self.st["notified"].get(kind) != day and self.notify(kind):
            self.st["notified"][kind] = day

    def owe_daily(self, kind):
        """ここで出せなくても後で出す(出すのは owed_notices)。今日もう出した物は足さない。"""
        if self.st["notified"].get(kind) != self.today():
            self.st["notified"][kind + "_owed"] = True

    def owed_notices(self, now):
        """出せた時にだけ印を消す知らせと、「直った」。"""
        st = self.st
        if st["notified"].get("bad_state_owed") and self.notify("bad_state"):
            del st["notified"]["bad_state_owed"]
        for kind in OWED_DAILY:
            if st["notified"].get(kind + "_owed") and self.notify(kind):
                del st["notified"][kind + "_owed"]
                st["notified"][kind] = self.today()
        if st["owed_started"] is not None and self.notify("started", st["owed_started"]):
            st["owed_started"] = None
        if (self.owe_recovered and self.suspect is None and self.connected_since is not None
                and now - self.connected_since >= self.t["stable"] and self.notify("recovered")):
            self.owe_recovered = False

    # -- 旗 --

    def check_flags(self, now):
        width = self.t["flag_every"] if (self.receive_on or self.send_on) else self.t["idle"]
        if not due(now, self.next_flag_check, width):
            return
        try:
            self.flags = self.api.flags()
            self.cfg = self.api.load_config()
        except Exception as exc:
            self.log("config_unreadable", error=error_word(exc))
            self.flags, self.cfg = None, None
        cfg, flags = self.cfg, self.flags
        receive = bool(flags and flags.receive and cfg and cfg.complete and due(now, self.sdk_broken_until, self.t["sdk_retry"]))
        send = bool(flags and flags.send and cfg and cfg.bot_token and cfg.channel_id)
        if (receive, send) != (self.receive_on, self.send_on):
            self.log("mode", receive=int(receive), send=int(send))
            if receive and not self.receive_on:
                self.st["pending"] = True
                self.reconnect_at = now
        self.receive_on, self.send_on = receive, send
        if not receive:
            self.disconnect(now)
            self.suspect = None
            self.st["suspect"] = None
            self.echo_waiting.clear()
        wait = self.t["flag_every"] if (receive or send) else self.t["idle"]
        self.next_flag_check = now + wait

    # -- つなぎ --

    def disconnect(self, now):
        if self.transport is not None:
            self.transport.close()
            self.transport = None
            self.log("disconnected")
        self.connected_since = None
        self.hello_deadline = None
        self.st["connected"] = False

    def connect(self, now):
        """新しいつなぎを先に張ってから、古い方を閉じる。"""
        old = self.transport
        new = None
        try:
            new = self.transport_factory(self.on_request, self.on_warning, self.on_hello)
            new.connect()
        except ImportError as exc:
            # 公式の部品が読めない: 受けだけを止め、送りの回りは続ける
            self.log("sdk_unavailable", error=error_word(exc))
            self.disconnect(now)
            self.sdk_broken_until = now + self.t["sdk_retry"]
            self.receive_on = False
            self.next_flag_check = min(self.next_flag_check, self.sdk_broken_until)
            self.notify_daily("no_sdk")
            return False
        except Exception as exc:
            self.log("connect_failed", error=error_word(exc))
            if new is not None:
                new.close()          # 部品の thread を残さない
            if old is not None and not old.alive():
                self.disconnect(now)
            self.fault("conn", now)
            self.schedule_retry(now)
            return False
        self.transport = new
        self.own_connections = 1
        if old is not None:
            if old.alive():
                self.own_connections = 2
            old.close()
        self.connected_since = None
        self.hello_deadline = now + self.t["hello_wait"]
        self.echo_waiting.clear()     # 張る前に送った分の合図は待たない
        self.reconnected = True
        if self.opened_once:
            self.count_reconnect(now)
        self.opened_once = True
        self.log("opened")
        return True

    def count_reconnect(self, now):
        day = datetime.date.fromtimestamp(now).isoformat()
        count = self.st["reconnects"]
        self.st["reconnects"] = [day, (count[1] if count[0] == day else 0) + 1]
        self.st["reconnects_since_start"] += 1

    def schedule_retry(self, now):
        step = RETRY_CONN[min(self.short_drops, len(RETRY_CONN) - 1)]
        self.short_drops += 1
        self.reconnect_at = now + step
        if self.suspect is not None:
            self.suspect["next"] = now + step

    def on_warning(self, transport):
        """Slack の「もうすぐ切る」。部品の thread から呼ばれる。"""
        self.events.put(("warning", transport))
        self.wake.set()

    def on_hello(self, transport, connections=None):
        self.events.put(("hello", transport, connections))
        self.wake.set()

    def hello(self, now):
        """つながった印。ここから後の文は合図で来る。読みはこの後。"""
        self.connected_since = now
        self.hello_deadline = None
        self.st["connected"] = True
        self.st["last_connected_at"] = now
        self.log("connected")
        self.request_read(now)

    def count_connections(self, connections, now):
        """知らないつなぎが在れば、少し後に張り直して数え直す(前の process の残りはそれまでに消える)。"""
        checked, self.extra_checked = self.extra_checked, False
        self.extra_check_at = None
        if not isinstance(connections, int) or connections <= self.own_connections:
            return
        self.log("extra_connections", count=connections, own=self.own_connections)
        if checked:
            self.owe_daily("extra_conn")    # ntfy が出せなくても、出せるまで残す
        else:
            self.extra_check_at = now + self.t["extra_wait"]

    def on_request(self, transport, kind, envelope_id, payload):
        """合図 1 つ。部品の thread から呼ばれる。手元に残してから受け取りの返事をする。"""
        payload = payload if isinstance(payload, dict) else {}
        event = payload.get("event")
        ts = None
        if kind == "events_api" and isinstance(event, dict) and event.get("type") == "message":
            event = dict(event)
            if not event.get("team"):
                event["team"] = payload.get("team_id")
            ts = event.get("ts")
            try:
                self.intake.accept(event, "socket")
            except Exception as exc:
                # 返事をしない = Slack が送り直す。読み直しでも拾う。
                self.log("accept_failed", source="socket", ts=ts, error=error_word(exc))
                self.events.put(("accept_failed", transport))
                self.wake.set()
                return
        try:
            transport.ack(envelope_id)
        except Exception as exc:
            self.log("ack_failed", ts=ts, error=error_word(exc))
        self.events.put(("signal", transport, ts))
        self.wake.set()

    def take_events(self, now):
        while True:
            try:
                item = self.events.get_nowait()
            except queue.Empty:
                return
            if item[0] == "warning":
                if item[1] is self.transport:
                    self.warned = item[1]
            elif item[0] == "hello":
                if item[1] is self.transport and self.connected_since is None:
                    self.hello(now)
                    self.count_connections(item[2], now)
            elif item[0] == "accept_failed":
                self.request_read(now)
            elif item[0] == "drained":
                self.drain_fail_since = None
            elif item[0] == "drain_failed":
                if self.drain_fail_since is None:
                    self.drain_fail_since = now
                elif now - self.drain_fail_since >= self.t["stall_notify"]:
                    self.notify_daily("drain_fail")
            else:
                transport, ts = item[1], item[2]
                self.st["last_signal_at"] = now
                self.drain_due = True
                if ts:
                    self.echo_signals[str(ts)] = now
                if transport is self.transport and self.suspect is not None:
                    self.recover(now)

    def keep_connection(self, now):
        if not self.receive_on:
            return
        if self.transport is not None and self.warned is self.transport:
            gap = self.t["warning_gap"]
            if due(now, self.last_warning_connect + gap, gap):
                self.warned = None
                self.last_warning_connect = now
                self.log("warning_from_slack")
                self.connect(now)
            return
        if self.transport is not None and not self.transport.alive():
            self.log("connection_lost")
            lived = now - self.connected_since if self.connected_since is not None else 0.0
            self.disconnect(now)
            self.fault("conn", now)
            if lived >= 60:
                self.short_drops = 0
                self.reconnect_at = now
            else:
                self.schedule_retry(now)
        if (self.transport is not None and self.hello_deadline is not None
                and due(now, self.hello_deadline, self.t["hello_wait"])):
            self.log("no_hello")
            self.disconnect(now)
            self.fault("conn", now)
            self.schedule_retry(now)
        if (self.transport is not None and self.extra_check_at is not None
                and due(now, self.extra_check_at, self.t["extra_wait"])):
            self.extra_check_at = None
            self.extra_checked = self.connect(now)
        if self.transport is None and due(now, self.reconnect_at, RETRY_CONN[-1]):
            self.connect(now)

    # -- 止まりの判じ --

    def fault(self, kind, now):
        silent = kind in ("echo", "missed")
        if self.suspect is None:
            self.log("stall_suspected", kind=kind)
            self.suspect = {"since": now, "silent": silent, "attempts": 0,
                            "next": now, "notified": False}
        elif silent and not self.suspect["silent"]:
            self.suspect.update(silent=True, next=now)
        self.st["suspect"] = kind

    def recover(self, now):
        if self.suspect["notified"]:
            self.owe_recovered = True      # 10 分続けてつながってから知らせる
        self.suspect = None
        self.st["suspect"] = None
        self.short_drops = 0
        self.log("stall_recovered")

    def notify_stall(self, now):
        """止まりの知らせは 1 日 3 通まで。出せた時だけ印を付ける。"""
        day = datetime.date.fromtimestamp(now).isoformat()
        count = self.st["stall_count"]
        if count[0] != day:
            count = [day, 0]
        if count[1] >= 3:
            self.suspect["notified"] = True
        elif self.notify("stall_silent" if self.suspect["silent"] else "stall"):
            self.suspect["notified"] = True
            self.st["stall_count"] = [day, count[1] + 1]

    def check_restart(self, now):
        """client を作り直しても戻らない(部品の中に誤りが残る不具合)時は、process ごと起き直す。"""
        s = self.suspect
        if s is None or s["silent"] or self.connected_since is not None:
            return
        since = s.get("restarted", s["since"])
        if now - since < self.t["restart_after"]:
            return
        day = datetime.date.fromtimestamp(now).isoformat()
        count = self.st["restarts"]
        if count[0] != day:
            count = [day, 0]
        if count[1] >= self.t["restart_limit"]:
            return
        self.st["restarts"] = [day, count[1] + 1]
        self.st["carried"] = s
        self.restart_wanted = True
        self.log("restart_for_stall", count=count[1] + 1)

    def check_stall(self, now):
        if not self.receive_on:
            return
        self.check_echo(now)
        s = self.suspect
        if s is None:
            return
        if (not s["silent"] and self.connected_since is not None
                and now - self.connected_since >= self.t["healthy"]):
            self.recover(now)
            return
        if not s["notified"] and not self.owe_recovered and now - s["since"] >= self.t["stall_notify"]:
            self.notify_stall(now)
        self.check_restart(now)
        if s["silent"] and self.transport is not None and due(now, s["next"], RETRY_SILENT[-1]):
            # 合図が来ない形: つなぎは生きて見えるので、こちらから張り直す
            step = RETRY_SILENT[min(s["attempts"], len(RETRY_SILENT) - 1)]
            s["attempts"] += 1
            s["next"] = now + step
            self.log("reconnect_for_stall", attempt=s["attempts"])
            self.connect(now)

    def check_echo(self, now):
        """(イ) 陣が送った文の合図が、echo_wait 秒たっても戻らない。"""
        path = self.api.sent_log_path()
        sig = file_sig(path)
        if sig is not None and sig != self.sent_sig:
            self.sent_sig = sig
            for line in Path(path).read_text(encoding="utf-8", errors="replace").splitlines():
                try:
                    entry = json.loads(line)
                    ts, at = str(entry["ts"]), float(entry["at"])
                except (ValueError, KeyError, TypeError):
                    continue
                if ts in self.echo_seen_entries:
                    continue
                self.echo_seen_entries.add(ts)
                # つながっていた時に送った物だけを待つ(at は秒の切り捨てで書かれる)
                if self.connected_since is not None and at + 1 > self.connected_since:
                    self.echo_waiting[ts] = at
        for ts, at in list(self.echo_waiting.items()):
            if ts in self.echo_signals:
                del self.echo_waiting[ts]
                self.st["echo_seen"] = True
            elif now - at >= self.t["echo_wait"]:
                del self.echo_waiting[ts]
                # 自分の文の合図が 1 度も来た事が無い間は判じない(来ない仕様なら誤報になる)
                if self.st["echo_seen"]:
                    self.fault("echo", now)
        # 台帳の前に合図が来る事もあるので、合図の ts はしばらく持つ
        for ts, at in list(self.echo_signals.items()):
            if ts in self.echo_seen_entries:
                self.st["echo_seen"] = True
            if now - at > 600:
                del self.echo_signals[ts]

    # -- 読み直し --

    def request_read(self, now):
        self.st["pending"] = True
        self.st["trigger_times"] = [t for t in self.st["trigger_times"] if now - 3600 < t <= now] + [now]

    def read_due(self, now):
        """今読んでよいか。上限に当たる間は印(pending)を残して待つ。"""
        st = self.st
        period = self.t["periodic"]
        if st["last_ok_read"] is not None and due(now, st["last_ok_read"] + period, period):
            st["pending"] = True
        if not st["pending"]:
            return False
        times = [t for t in st["read_times"] if now - 3600 < t <= now]
        st["read_times"] = times
        triggers = [t for t in st["trigger_times"] if now - 3600 < t <= now]
        if st["degraded"] and len(triggers) <= self.t["burst_limit"] and len(times) < self.t["burst_limit"]:
            st["degraded"] = False
            self.log("read_normal")
        if len(times) >= self.t["burst_limit"] and not st["degraded"]:
            st["degraded"] = True
            self.log("read_degraded", reads=len(times))
            self.owe_daily("degraded")
        if not due(now, self.read_blocked_until, 3600):
            return False
        last = st["last_read_at"]
        if last is None:
            return True
        gap = self.t["degraded_gap"] if st["degraded"] else self.t["min_gap"]
        return due(now, last + gap, gap)

    def maybe_read(self, now):
        if not self.receive_on:
            return
        if self.transport is not None and self.connected_since is None:
            return            # hello を待ってから読む(読みとつなぎの間の文を落とさない)
        if not self.read_due(now):
            return
        st = self.st
        st["last_read_at"] = now
        st["read_times"].append(now)
        st["read_count"] += 1
        self.save_state()         # 読みの途中で落ちても、数と印が残る
        try:
            counts = self.read(now)
        except Stopped:
            return
        except Exception as exc:
            self.log("read_failed", error=error_word(exc))
            wait = getattr(exc, "retry_after", 0)
            if wait:
                self.read_blocked_until = now + min(wait, 3600)
            if st["read_fail_since"] is None:
                st["read_fail_since"] = now
            elif now - st["read_fail_since"] >= self.t["stall_notify"]:
                self.notify_daily("read_fail")
            return
        st["pending"] = False
        st["read_fail_since"] = None
        st["last_ok_read"] = now
        self.drain_due = True
        self.log("read", **counts)

    def pages(self, method, params):
        cursor = None
        while True:
            # 長い読みの途中でも、止める合図と旗の off を見る
            if self.stop.is_set() or not self.api.flags().receive:
                raise Stopped()
            answer = self.api.call(method, dict(params, limit=PAGE_LIMIT, cursor=cursor))
            yield answer
            cursor = (answer.get("response_metadata") or {}).get("next_cursor")
            if not cursor:
                return

    def hand_over(self, message, now, counts):
        """読んだ文 1 つを B に渡す。合図が無かった文(ウ)もここで数える。"""
        event = dict(message)
        event["channel"] = self.cfg.channel_id
        if not event.get("team"):
            event["team"] = self.team_id
        if not self.intake.accept(event, "read"):
            return
        counts["new"] += 1
        if not self.by_owner(event) or self.connected_since is None:
            return
        at = fts(event.get("ts"))
        if self.connected_since + self.t["missed_head"] <= at <= now - self.t["missed_tail"]:
            counts["missed"] += 1

    def by_owner(self, message):
        return message.get("user") == self.cfg.owner_user_id and not message.get("bot_id")

    def count_before(self, ordered, init, counts):
        """初めての時: 前に書かれていた殿の文を数える(渡さない)。"""
        channel = self.cfg.channel_id
        total = sum(1 for m in ordered if fts(m["ts"]) <= init and self.by_owner(m))
        threads = sorted((m for m in ordered if m.get("reply_count")),
                         key=lambda m: fts(m.get("latest_reply")), reverse=True)
        for parent in threads[:COUNT_THREADS]:
            for page in self.pages("conversations.replies", {"channel": channel, "ts": parent["ts"]}):
                counts["replies"] += 1
                total += sum(1 for r in page.get("messages") or []
                             if r.get("ts") != parent["ts"] and fts(r.get("ts")) <= init and self.by_owner(r))
        if total:
            self.st["owed_started"] = "%d 以上" % total if len(threads) > COUNT_THREADS else str(total)
        self.st["count_before"] = False

    def open_threads(self):
        try:
            return [str(ts) for ts in self.post.open_threads()]
        except Exception as exc:
            self.log("open_threads_failed", error=error_word(exc))
            return []

    def read(self, now):
        st, channel = self.st, self.cfg.channel_id
        counts = {"history": 0, "replies": 0, "new": 0, "missed": 0}
        if self.team_id is None:
            self.team_id = self.api.call("auth.test", {})["team_id"]
        since = st["last_ok_read"] if st["last_ok_read"] is not None else now
        since = min(since, now)
        if now - since > WINDOW:
            self.owe_daily("gap")
        # 7 日前と「印の 10 分前」の古い方から読む(読めるのは 90 日まで)
        oldest = max(min(now - WINDOW, fts(st["mark"]) - MARK_OVERLAP), now - RETENTION)

        messages, limited = {}, False
        for page in self.pages("conversations.history", {"channel": channel, "oldest": ts_text(oldest)}):
            counts["history"] += 1
            limited = limited or bool(page.get("is_limited"))
            for message in page.get("messages") or []:
                if message.get("ts"):
                    messages[message["ts"]] = message
        if limited and now - since > RETENTION - WINDOW:
            self.owe_daily("limited")

        if any(m.get("latest_reply") for m in messages.values()):
            st["latest_reply_seen"] = True
        init, mark = fts(st["init_ts"]), fts(st["mark"])
        ordered = sorted(messages.values(), key=lambda m: fts(m["ts"]))
        # 読みで返った文は、知っている物も省かず渡す(重なりを落とすのも、直しに気づくのも B)
        for message in ordered:
            if fts(message["ts"]) > init:
                self.hand_over(message, now, counts)
        if st["count_before"]:
            self.count_before(ordered, init, counts)

        opened = self.open_threads()
        todo = []
        for message in ordered:
            ts = message["ts"]
            if message.get("thread_ts") not in (None, ts):
                continue
            latest = message.get("latest_reply")
            if latest is None:
                if message.get("reply_count"):
                    todo.append(ts)          # 最後の返事の刻が無ければ読む
            elif fts(latest) > fts(st["threads"].get(ts, st["init_ts"])):
                todo.append(ts)
        # 読みの幅より前に始まった、開いた用件のスレッドは 1 本ずつ
        todo += [ts for ts in opened if ts not in messages]

        for parent in todo:
            seen = fts(st["threads"].get(parent, st["init_ts"]))
            newest = seen
            try:
                for page in self.pages("conversations.replies",
                                       {"channel": channel, "ts": parent, "oldest": ts_text(seen)}):
                    counts["replies"] += 1
                    for reply in page.get("messages") or []:
                        at = fts(reply.get("ts"))
                        if reply.get("ts") == parent or at <= init:
                            continue
                        self.hand_over(reply, now, counts)
                        newest = max(newest, at)
            except Exception as exc:
                if getattr(exc, "code", None) not in ("thread_not_found", "message_not_found"):
                    raise
                self.log("thread_gone", ts=parent)
                continue
            st["threads"][parent] = ts_text(newest)
            self.save_state()

        keep = set(opened)
        st["threads"] = {ts: v for ts, v in st["threads"].items()
                         if ts in keep or fts(ts) > oldest - DAY}
        # 印は accept が全部済んだ後に進める(途中で失敗したら、次も同じ幅から読む)
        if ordered:
            st["mark"] = ts_text(max(mark, fts(ordered[-1]["ts"])))
        if counts["missed"]:
            self.fault("missed", now)
        return counts

    # -- 送りの回り(手元の台帳だけを見る)--

    def send_failed(self, what, now):
        streak = self.send_fails.get(what)
        if streak is None or now - streak[1] > self.t["send_streak_gap"]:
            self.send_fails[what] = [now, now, 1]
        else:
            streak[1:] = [now, streak[2] + 1]

    def check_send_stuck(self, now):
        """失敗が 2 回以上・10 分続いていれば知らせる(夜の保留や錠の待ちは 1 回きり)。

        鍵が通らない形は C が 600 秒ずつ待つので、10 分の内の失敗は 2 回だけ。
        """
        if not self.send_on:
            self.send_fails.clear()
            return
        for since, last, count in self.send_fails.values():
            if (count >= 2 and now - since >= self.t["stall_notify"]
                    and now - last <= self.t["send_streak_gap"]):
                self.notify_daily("send_fail")
                return

    def send_loop(self, now):
        if self.post_child is not None:
            code = self.post_child.poll()
            if code is None:
                if now - self.post_started > CHILD_TIMEOUT:
                    self.post_child.kill()
                return
            self.post_child = None
            passed = file_sig(self.api.sent_log_path()) != self.post_sent_sig   # 投稿が 1 つは通った
            if code == 0:
                self.post_failures, self.post_retry_at = 0, None
            else:
                if passed:        # 呼び直しの間も初めに戻す(伸びたままだと次の 1 件の断りが 10 分をまたぐ)
                    self.post_failures = 0
                step = POST_RETRY[min(self.post_failures, len(POST_RETRY) - 1)]
                self.post_failures += 1
                self.post_retry_at = now + step
                self.log("post_pending_failed", rc=code)
            broken = code != 0 and self.post_broken()
            if broken and self.send_on:
                self.notify_daily("no_post")
            if code in POST_NOT_FAILED or passed:
                self.send_fails.pop("post", None)
            elif not broken:      # 読めない形は no_post が知らせる(2 通にしない)
                self.send_failed("post", now)
        if self.spawn_post is None or not due(now, self.next_send, self.t["send_every"]):
            return
        self.next_send = now + self.t["send_every"]
        if not self.load_post(now):
            if self.send_on and self.post_loader is not None:
                self.notify_daily("no_post")
            return
        # C の has_pending は手元の file だけを読む。旗が off の間も呼ぶ(C はこれで off を見る)
        try:
            pending = bool(self.post.has_pending())
        except Exception as exc:
            if not self.pending_failed:
                self.log("has_pending_failed", error=error_word(exc))
            self.pending_failed = True
            self.send_failed("check", now)
            return
        self.pending_failed = False
        self.send_fails.pop("check", None)
        if not pending or not self.send_on:
            return
        if self.post_retry_at is not None and not due(now, self.post_retry_at, POST_RETRY[-1]):
            return
        self.post_retry_at = None
        self.post_started = now
        self.post_sent_sig = file_sig(self.api.sent_log_path())
        try:
            self.post_child = self.spawn_post()
        except OSError as exc:
            self.log("post_pending_failed", error=error_word(exc))
            self.post_retry_at = now + POST_RETRY[-1]
            self.send_failed("post", now)

    # -- 回り --

    def drain(self, now):
        """渡し残しを残さない: 旗に関わらず drain_every 秒ごと(手元だけ)。"""
        if not (self.drain_due or due(now, self.next_drain, self.t["drain_every"])):
            return
        if self.drain_thread is not None and self.drain_thread.is_alive():
            return
        self.next_drain = now + self.t["drain_every"]
        self.drain_due = False
        mark = bool(self.receive_on)     # 旗が off なら Slack に印も付けに行かない
        channel = self.cfg.channel_id if mark else None
        if self.t["drain_inline"]:
            self.drain_work(channel)
            return
        self.drain_thread = threading.Thread(target=self.drain_work, args=(channel,), daemon=True)
        self.drain_thread.start()

    def drain_work(self, channel):
        try:
            delivered = self.intake.drain()
        except Exception as exc:
            self.log("drain_failed", error=error_word(exc))
            self.events.put(("drain_failed",))
            return
        self.events.put(("drained",))
        if not channel or not isinstance(delivered, (list, tuple)):
            return
        for ts in delivered:
            self.react(channel, str(ts))

    def react(self, channel, ts):
        """渡し終えた文に受け取りの印。付かなくても、渡した事は変えない。"""
        for _attempt in (1, 2):
            if self.stop.is_set():
                return
            try:
                self.api.call("reactions.add", {"channel": channel, "timestamp": ts, "name": REACTION})
                return
            except Exception as exc:
                if getattr(exc, "code", None) == "already_reacted":
                    return
                self.st["reaction_failures"] += 1
                self.st["reaction_failed_at"] = self.clock.now()
                self.log("reaction_failed", ts=ts, error=error_word(exc))

    def take_read_request(self, now):
        path = self.dir / "read_request"
        if self.receive_on and path.exists():
            try:
                path.unlink()
            except OSError:
                return
            self.st["pending"] = True

    def tick(self):
        now = self.clock.now()
        self.check_flags(now)
        if self.receive_on:
            self.init_marks(now)
        self.take_events(now)
        self.keep_connection(now)
        self.take_read_request(now)
        self.check_stall(now)
        self.drain(now)          # 前の回に受けたまま渡していない分を、読みより先に
        self.maybe_read(now)
        self.drain(self.clock.now())
        self.owed_notices(now)
        self.send_loop(now)
        self.check_send_stuck(now)
        self.save_state()

    def next_wait(self):
        return self.t["tick"] if (self.receive_on or self.send_on) else self.t["idle"]

    def close(self):
        self.disconnect(self.clock.now())
        if self.drain_thread is not None:
            self.drain_thread.join(20)
        if self.post_child is not None and self.post_child.poll() is None:
            self.post_child.terminate()
        self.save_state()


# ---- 起こし方 ----

def import_post():
    """C(送る部品)。読めなければ例外を上げる(呼び手が型の名を記録して、間を空けて読み直す)。"""
    importlib.invalidate_caches()
    import slack_post
    return slack_post


def import_parts():
    """P・B。C は無くても読みは動くので、別に読む(import_post)。"""
    import slack_api
    import slack_intake
    return slack_api, slack_intake


def use_slack_venv():
    """公式の部品が入っていれば、その場所を読めるようにする。"""
    venv = Path(os.environ.get("SLACK_VENV_DIR") or ROOT / ".venv-slack")
    site = venv / "lib" / ("python%d.%d" % sys.version_info[:2]) / "site-packages"
    if site.is_dir() and str(site) not in sys.path:
        sys.path.append(str(site))


def ntfy(text):
    subprocess.run(["bash", str(ROOT / "scripts" / "ntfy.sh"), "--no-slack", text],
                   cwd=str(ROOT), timeout=30, check=True,
                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def spawn_post_pending():
    return subprocess.Popen([sys.executable, str(SCRIPT.parent / "slack_post.py"), "post-pending"],
                            cwd=str(ROOT), stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def build():
    use_slack_venv()
    api, intake = import_parts()
    t = tune()
    holder = {}

    def factory(on_request, on_warning, on_hello):
        return SdkTransport(api, holder["bridge"].cfg.app_token, t["ping_interval"],
                            on_request, on_warning, on_hello)

    holder["bridge"] = Bridge(api, intake, None, factory, ntfy,
                              spawn_post=spawn_post_pending, settings=t, post_loader=import_post)
    return holder["bridge"]


def lock_main():
    directory = state_dir()
    directory.mkdir(parents=True, exist_ok=True)
    handle = open(directory / "bridge.lock", "a")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        handle.close()
        return None
    return handle


def self_sum():
    """自分と、読み込む slack_*.py の中身の字。"""
    digest = hashlib.sha256()
    try:
        for path in sorted(SCRIPT.parent.glob("slack_*.py")):
            digest.update(path.name.encode() + b"\0" + path.read_bytes() + b"\0")
    except OSError:
        return None
    return digest.hexdigest()


def changed_and_sound(loaded):
    now_sum = self_sum()
    if now_sum is None or now_sum == loaded:
        return False
    try:
        for path in SCRIPT.parent.glob("slack_*.py"):
            compile(path.read_bytes(), str(path), "exec")
    except (SyntaxError, ValueError, OSError):
        return False
    return True


def silence_tracebacks():
    """部品の thread の失敗の字に URL が混じらないように、型の名だけを出す。"""
    def hook(args):
        print("[slack_bridge] thread error: %s" % args.exc_type.__name__, file=sys.stderr)
    threading.excepthook = hook
    sys.excepthook = lambda kind, _value, _tb: print(
        "[slack_bridge] error: %s" % kind.__name__, file=sys.stderr)


def run():
    lock = lock_main()
    if lock is None:
        print("[slack_bridge] already running", file=sys.stderr)
        return 0
    silence_tracebacks()
    loaded = self_sum()
    bridge = build()

    def on_stop(_signum, _frame):
        bridge.stop.set()
        bridge.wake.set()

    for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(signum, on_stop)
    bridge.log("started")
    next_reload_check = 0.0
    reload = False
    failing = None
    while not bridge.stop.is_set():
        try:
            bridge.tick()
            failing = None
        except Exception as exc:
            failing = failing or time.monotonic()
            if time.monotonic() - failing >= bridge.t["stall_notify"]:
                try:
                    bridge.notify_daily("tick_fail")
                except Exception:
                    pass
            bridge.log("tick_failed", error=error_word(exc))
            bridge.stop.wait(5)
        if bridge.restart_wanted:
            reload = True
            break
        if bridge.reconnected or time.monotonic() >= next_reload_check:
            bridge.reconnected = False
            next_reload_check = time.monotonic() + 60
            if changed_and_sound(loaded):
                reload = True
                break
        bridge.wake.wait(bridge.next_wait())
        bridge.wake.clear()
    bridge.close()
    bridge.log("stopped", reload=int(reload))
    if reload:
        os.execv(sys.executable, [sys.executable, str(SCRIPT), "run"])
    return 0


def once(source):
    lock = lock_main()
    if lock is None:
        (state_dir() / "read_request").write_text(source + "\n", encoding="utf-8")
        print("run が動いているので、読みを頼んだ")
        return 0
    silence_tracebacks()
    bridge = build()
    bridge.check_flags(bridge.clock.now())
    if not bridge.receive_on:
        print("旗が off か鍵が足りないので、読まない")
        return 0
    now = bridge.clock.now()
    bridge.init_marks(now)
    bridge.st["pending"] = True
    bridge.st["last_read_at"] = None if source == "manual" else bridge.st["last_read_at"]
    bridge.maybe_read(now)
    bridge.drain(bridge.clock.now())
    if bridge.drain_thread is not None:
        bridge.drain_thread.join(30)
    bridge.owed_notices(bridge.clock.now())
    bridge.save_state()
    if not bridge.st["pending"]:
        print("読んだ")
        return 0
    if bridge.st["read_fail_since"] is None:
        print("前の読みから間が無いので、読まない")
        return 0
    print("読めなかった")
    return 1


def status(now=None):
    directory = state_dir()
    st = fresh_state()
    try:
        st.update(json.loads((directory / "bridge_state.json").read_text(encoding="utf-8")))
    except (OSError, ValueError):
        pass
    running = False
    try:
        with open(directory / "bridge.lock") as handle:
            try:
                fcntl.flock(handle, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                running = True
    except OSError:
        pass

    def at(value):
        if value is None:
            return "-"
        return datetime.datetime.fromtimestamp(value).astimezone().isoformat(timespec="seconds")

    print("running: %s" % ("yes" if running else "no"))
    print("connected: %s" % ("yes" if running and st["connected"] else "no"))
    print("suspect: %s" % (st["suspect"] or "-"))
    print("last_connected: %s" % at(st["last_connected_at"]))
    print("last_signal: %s" % at(st["last_signal_at"]))
    print("last_read: %s" % at(st["last_read_at"]))
    print("read_count: %d" % st["read_count"])
    print("read_degraded: %s" % ("yes" if st["degraded"] else "no"))
    # 本物で段を on にする時の確かめの欄(値や番号は出さない)
    today = datetime.date.fromtimestamp(time.time() if now is None else now).isoformat()
    print("latest_reply_seen: %s" % ("yes" if st["latest_reply_seen"] else "no"))
    print("echo_seen: %s" % ("yes" if st["echo_seen"] else "no"))
    print("reconnects_today: %d" % (st["reconnects"][1] if st["reconnects"][0] == today else 0))
    print("reconnects_since_start: %d" % st["reconnects_since_start"])
    print("reaction_failures: %d" % st["reaction_failures"])
    print("reaction_failed_last: %s" % at(st["reaction_failed_at"]))
    return 0


def main(argv):
    if argv == ["run"]:
        return run()
    if len(argv) == 2 and argv[0] == "once" and argv[1] in ("--source=boot", "--source=manual"):
        return once(argv[1].split("=", 1)[1])
    if argv == ["status"]:
        return status()
    print("usage: slack_bridge.py run | once --source=boot|manual | status", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
