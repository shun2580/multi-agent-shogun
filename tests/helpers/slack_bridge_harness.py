#!/usr/bin/env python3
"""slack_bridge.py(cmd_556 の部品 A)の試験の台。偽の刻で回す。

本物の共通の口(slack_api)と偽の Slack(fake_slack・127.0.0.1)を使い、B・C・つなぎは
境の字どおりに動く偽物に替える。網の外へは出ない(SLACK_TEST=1)。

打ち方: python3 slack_bridge_harness.py <置き場の dir> <場面の名>
場面は 1 つにつき 1 つの process。確かめが全部通れば 0 で終わり、数を標準出力に出す。
"""
import contextlib
import io
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = Path(os.environ.get("SLACK_BRIDGE_UNDER_TEST") or ROOT / "scripts")
sys.path.insert(0, str(SCRIPTS))
sys.path.insert(1, str(ROOT / "scripts"))
sys.path.insert(2, str(ROOT / "tests" / "helpers"))

import fake_slack  # noqa: E402
import slack_api  # noqa: E402
import slack_bridge  # noqa: E402

START = 2_000_000_000.0        # 偽の刻の始め


class Crash(BaseException):
    """process が落ちた形(受け取らずに突き抜ける)。"""


class Clock:
    def __init__(self):
        self.t = START

    def now(self):
        return self.t


class Intake:
    """B の偽物: 控えに足して fsync・番号で弾く・inbox に id が在れば書かない。"""

    def __init__(self, directory):
        self.spool = directory / "spool.jsonl"
        self.done = directory / "spool.done"
        self.inbox = directory / "inbox.jsonl"
        self.calls = []
        self.edits = []
        self.crash_at = None

    def _crash(self, point):
        if self.crash_at == point:
            self.crash_at = None
            raise Crash(point)

    def _rows(self, path):
        if not path.exists():
            return []
        return [json.loads(line) for line in path.read_text().splitlines()]

    def _append(self, path, row):
        with open(path, "a") as handle:
            handle.write(json.dumps(row) + "\n")
            handle.flush()
            os.fsync(handle.fileno())

    def accept(self, event, source):
        self._crash("before_accept")
        channel, ts = event.get("channel"), event.get("ts")
        self.calls.append((channel, ts, source))
        if "edited" in event:
            self.edits.append((ts, event.get("text")))
        key = "%s:%s" % (channel, ts)
        if any(r["k"] == key for r in self._rows(self.spool)):
            return False
        # 行の形は B と同じ。"at"(書いた刻)は番号よりずっと後でもよい
        self._append(self.spool, {"k": key, "at": float(ts) + 5000.123456, "ev": event})
        self._crash("after_accept")
        return True

    def drain(self):
        self._crash("before_drain")
        done = {r["ts"] for r in self._rows(self.done)}
        written = {r["id"] for r in self._rows(self.inbox)}
        delivered = []
        for row in sorted(self._rows(self.spool), key=lambda r: float(r["ev"]["ts"])):
            event = row["ev"]
            ts = event["ts"]
            if ts in done:
                continue
            owner = (event.get("user") == fake_slack.OWNER and event.get("team") == fake_slack.TEAM
                     and event.get("channel") == fake_slack.DM and not event.get("bot_id"))
            if owner and "msg_" + ts not in written:
                self._append(self.inbox, {"id": "msg_" + ts, "text": event.get("text")})
                delivered.append(ts)
                self._crash("after_inbox")
            self._append(self.done, {"ts": ts})
        return delivered

    def texts(self):
        return [r["text"] for r in self._rows(self.inbox)]


class Post:
    def __init__(self):
        self.opened = []
        self.pending = False
        self.checks = 0

    def has_pending(self):
        self.checks += 1
        return self.pending

    def open_threads(self):
        return list(self.opened)


class Transport:
    """1 本のつなぎの偽物。hello は張った時に出す(黙る形では出さない)。"""

    def __init__(self, world, on_request, on_warning, on_hello):
        self.world = world
        self.on_request, self.on_warning, self.on_hello = on_request, on_warning, on_hello
        self.up = False
        self.closed = False
        self.born = None
        self.acks = []

    def connect(self):
        if self.world.down:
            raise ConnectionError("down")
        self.up, self.born = True, self.world.clock.now()
        self.silent = self.world.silent_future
        if not self.silent:
            alive = 1 + sum(1 for t in self.world.transports if t is not self and t.up and not t.closed)
            self.on_hello(self, alive + self.world.strangers(self.born))

    def alive(self):
        lifetime = self.world.lifetime
        if lifetime is not None and self.world.clock.now() - self.born >= lifetime:
            self.up = False
        return self.up and not self.closed

    def ack(self, envelope_id):
        if self.world.intake.crash_at == "before_ack":
            self.world.intake.crash_at = None
            raise Crash("before_ack")
        self.acks.append(envelope_id)

    def close(self):
        self.closed = True


class Child:
    def __init__(self, code):
        self.code = code

    def poll(self):
        return self.code

    def terminate(self):
        pass

    kill = terminate


class World:
    def __init__(self, directory, scenario=None, send="on", receive="on", secrets=True):
        self.dir = Path(directory)
        self.dir.mkdir(parents=True, exist_ok=True)
        self.fake = fake_slack.FakeSlack(scenario or {}).start()
        os.environ.update(
            SLACK_TEST="1", NTFY_DRY_RUN="1", SLACK_API_BASE=self.fake.base_url,
            SHOGUN_SECRETS_FILE=str(self.dir / "secrets.env"),
            SLACK_SETTINGS_FILE=str(self.dir / "settings.yaml"),
            SLACK_TEST_SLEEP_SCALE="0", SLACK_STATE_DIR=str(self.dir / "state"),
            SLACK_QUEUE_DIR=str(self.dir / "queue"))
        if secrets:
            self.fake.write_secrets(str(self.dir / "secrets.env"))
        else:
            (self.dir / "secrets.env").write_text("")
        self.set_flags(send, receive)
        self.clock = Clock()
        self.state = self.dir / "state"
        self.state.mkdir(exist_ok=True)
        self.intake = Intake(self.state)
        self.post_part = Post()
        self.notes = []               # ntfy に出た物 (刻, 字)
        self.notify_down = False
        self.transports = []
        self.down = False             # つなげない
        self.lifetime = None          # 張ってからこの秒で切れる
        self.silent_future = False    # 新しいつなぎは何も出さない
        self.strangers = lambda now: 0  # 自分の知らないつなぎの数
        self.spawned = []
        self.post_codes = []
        self.post_sends = False       # True: 子が投稿を 1 つ通す(sent.jsonl に 1 行足す)
        self.post_loader = None      # 在れば C を「読めるまで待つ」形で起こす
        self.bridge = None
        self.envelopes = 0
        self.settings = dict(slack_bridge.DEFAULTS, drain_inline=True)
        self.boot()

    def set_flags(self, send, receive):
        (self.dir / "settings.yaml").write_text(
            "features:\n  slack_send: %s\n  slack_receive: %s\n" % (send, receive))

    def set_time(self):
        pass

    def factory(self, on_request, on_warning, on_hello):
        transport = Transport(self, on_request, on_warning, on_hello)
        self.transports.append(transport)
        return transport

    def notify(self, text):
        if self.notify_down:
            raise OSError("ntfy down")
        self.notes.append((self.clock.now(), text))

    def spawn(self):
        self.spawned.append(self.clock.now())
        code = self.post_codes.pop(0) if self.post_codes else 0
        if self.post_sends:
            with open(slack_api.sent_log_path(), "a") as handle:
                handle.write(json.dumps({"ts": "%.6f" % self.clock.now(), "at": self.clock.now()}) + "\n")
        if code == 0:
            self.post_part.pending = False      # 送り切った
        return Child(code)

    def boot(self):
        """process を起こす(前の物は捨てる = 落ちた後の起き直しにも使う)。"""
        self.bridge = slack_bridge.Bridge(
            slack_api, self.intake, None if self.post_loader else self.post_part, self.factory,
            self.notify, clock=self.clock, spawn_post=self.spawn, directory=self.state,
            settings=self.settings, post_loader=self.post_loader)
        return self.bridge

    def run(self, seconds, step=10.0, each=None):
        end = self.clock.t + seconds
        while self.clock.t < end:
            self.clock.t = min(end, self.clock.t + step)
            if each:
                each()
            self.bridge.tick()

    @property
    def transport(self):
        return self.bridge.transport

    def post(self, text, thread_ts=None, who="owner", signal=True, ts=None, advance=0.001):
        """Slack に文を足す。signal で、生きているつなぎに合図を流す。"""
        self.clock.t += advance
        ts = ts or "%.6f" % self.clock.t
        self.fake.post(text=text, thread_ts=thread_ts, who=who, emit=False, ts=ts)
        if signal:
            self.signal(ts)
        return ts

    def signal(self, ts):
        transport = self.transport
        if transport is None or not transport.alive() or transport.silent or self.silent_now:
            return False
        message = next(m for m in self.fake.messages() if m["ts"] == ts)
        event = {k: v for k, v in message.items() if k not in ("deleted", "team")}
        self.envelopes += 1
        transport.on_request(transport, "events_api", "E%d" % self.envelopes,
                             {"team_id": fake_slack.TEAM, "event": event})
        return True

    silent_now = False

    def reads(self):
        return [c for c in self.fake.calls("conversations.history") if "cursor" not in c["params"]]

    def read_times(self):
        """偽の刻で、読み(history の 1 頁目)の刻。"""
        return self.read_log

    def watch_reads(self):
        self.read_log = []
        original = self.bridge.read

        def read(now):
            self.read_log.append(now)
            return original(now)

        self.bridge.read = read

    def stop(self):
        self.fake.stop()


def expect(condition, message):
    if not condition:
        print("NG: " + message)
        sys.exit(1)
    print("ok: " + message)


def max_in_window(times, width=3600.0):
    return max((sum(1 for u in times if t - width < u <= t) for t in times), default=0)


def settle(world):
    """起こして、つながって、初めの読みが済むまで。"""
    world.run(30, step=1)


# ---- 場面 ----

def idle24(world):
    world.watch_reads()
    world.run(86400)
    times = world.read_log
    print("reads in 24h: %d at hours %s" % (len(times), [round((t - START) / 3600, 2) for t in times]))
    print("api calls in 24h: %s" % count_calls(world))
    expect(len(times) == 4, "24 時間の読みは 4 回(起きた時 1 + 6 時間ごと 3)")
    gaps = [b - a for a, b in zip(times, times[1:])]
    expect(min(gaps) >= 6 * 3600, "読みの間は 6 時間以上(短い間隔の読みが無い)")
    expect(len(world.fake.calls("conversations.history")) == 4, "history の呼びも 4")
    world.run(86400)
    expect(len(world.read_log) == 8, "次の 24 時間も 4 回")


def count_calls(world):
    out = {}
    for call in world.fake.calls():
        out[call["method"]] = out.get(call["method"], 0) + 1
    return out


def flap(world):
    settle(world)
    world.watch_reads()
    for index in range(60):                 # 1 時間に 60 回の張り直し(切れる予告)
        world.bridge.on_warning(world.transport)
        world.run(60)
    first_hour = list(world.read_log)
    print("reconnects: %d / reads in the hour: %d" % (len(world.transports) - 1, len(first_hour)))
    expect(len(world.transports) >= 60, "張り直しが 60 回以上起きた")
    expect(len(first_hour) <= 10, "1 時間の読みは 10 回以下")
    gaps = [b - a for a, b in zip(world.read_log, world.read_log[1:])]
    expect(min(gaps) >= 180, "読みの間は 180 秒以上")
    for index in range(180):                # あと 3 時間続ける
        world.bridge.on_warning(world.transport)
        world.run(60)
    print("reads in 4h of flapping: %d / max in any hour: %d" % (len(world.read_log), max_in_window(world.read_log)))
    expect(max_in_window(world.read_log) <= 11, "どの 1 時間でも読みは 11 回以下")
    later = [t for t in world.read_log if t > START + 2 * 3600]
    expect(max_in_window(later) <= 3, "落とした後は 1 時間に 3 回以下(30 分に 1 回)")
    expect(sum("30 分に 1 回" in text for _, text in world.notes) == 1, "落とした知らせは 1 日 1 通")
    # 最後の切れ目の間に書いた文
    world.transport.up = False
    last = world.post("最後の文", signal=False)
    world.run(2000)
    expect("最後の文" in world.intake.texts(), "最後の切れ目の文は読まれる")
    expect(world.intake.texts().count("最後の文") == 1, "1 度だけ")


def three_kinds(world):
    now = world.clock.t
    old_open = world.post("古い開いた用件", who="bot", signal=False, ts="%.6f" % (now - 10 * 86400))
    old_closed = world.post("古い閉じた用件", who="bot", signal=False, ts="%.6f" % (now - 9 * 86400))
    opened = world.post("開いた用件", who="bot", signal=False, ts="%.6f" % (now - 3600))
    closed = world.post("閉じた用件", who="bot", signal=False, ts="%.6f" % (now - 7200))
    world.post_part.opened = [old_open, opened]
    world.boot()
    settle(world)
    # (1) つなぎ直しの間
    world.down = True
    world.transport.up = False
    world.run(30, step=1)
    expect(world.transport is None, "つながっていない")
    world.post("切れ目の新しい投稿", signal=False)
    world.post("切れ目の開いた返事", thread_ts=opened, signal=False)
    world.post("切れ目の閉じた返事", thread_ts=closed, signal=False)
    world.down = False
    world.run(600)
    for text in ("切れ目の新しい投稿", "切れ目の開いた返事", "切れ目の閉じた返事"):
        expect(world.intake.texts().count(text) == 1, "つなぎ直しの間: %s を 1 度だけ拾う" % text)
    # (2) 陣が止まっている間
    world.bridge.close()
    world.clock.t += 2 * 86400
    world.post("停止中の新しい投稿", signal=False)
    world.post("停止中の開いた返事", thread_ts=opened, signal=False)
    world.post("停止中の閉じた返事", thread_ts=closed, signal=False)
    world.post("停止中の古い開いた返事", thread_ts=old_open, signal=False)
    world.post("停止中の古い閉じた返事", thread_ts=old_closed, signal=False)
    world.clock.t += 3600
    world.boot()
    settle(world)
    for text in ("停止中の新しい投稿", "停止中の開いた返事", "停止中の閉じた返事", "停止中の古い開いた返事"):
        expect(world.intake.texts().count(text) == 1, "陣の停止の間: %s を 1 度だけ拾う" % text)
    expect("停止中の古い閉じた返事" not in world.intake.texts(),
           "限り(紙に書く): 7 日より前に始まった閉じた用件の返事は拾わない")


def long_stop(world):
    settle(world)
    opened = world.post("用件", who="bot")
    world.bridge.close()
    world.clock.t += 100
    early = world.post("止まってすぐの投稿", signal=False)
    reply = world.post("止まってすぐの返事", thread_ts=opened, signal=False)
    world.clock.t += 10 * 86400
    world.boot()
    settle(world)
    expect("止まってすぐの投稿" in world.intake.texts(), "10 日止まった後も、始めの頃の投稿を拾う")
    expect(sum("7 日を超えました" in text for _, text in world.notes) == 1, "7 日超の知らせは 1 通")
    print("reply of a thread started 10 days ago read: %s" % ("止まってすぐの返事" in world.intake.texts()))


def duplicates(world):
    settle(world)
    ts = world.post("同じ文")
    world.signal(ts)
    world.run(5, step=1)
    world.bridge.on_warning(world.transport)      # つなぎ直し → 読み直し
    world.run(600)
    seen = [c for c in world.intake.calls if c[1] == ts]
    print("accept calls for one message: %s" % [c[2] for c in seen])
    expect([c[2] for c in seen].count("socket") == 2 and "read" in [c[2] for c in seen],
           "合図 2 度と読みの両方で accept が呼ばれる")
    expect({(c[0], c[1]) for c in seen} == {(fake_slack.DM, ts)}, "どれも同じ番号(会話+ts)")
    expect(world.intake.texts().count("同じ文") == 1, "渡すのは 1 度(B)")
    expect(len(world.transports[0].acks) == 2, "受け取りの返事は合図の数だけ返す")


def reactions(world):
    settle(world)
    ts = world.post("印を付ける文")
    world.post("bot の文", who="bot")
    world.run(5, step=1)
    calls = world.fake.calls("reactions.add")
    print("reactions.add calls: %d" % len(calls))
    expect({c["params"]["timestamp"] for c in calls} == {ts}, "受け取りの印は渡した殿の文だけ")
    expect(len(calls) <= 2, "付かなくてもやり直しは 1 度まで")
    expect(world.intake.texts() == ["印を付ける文"], "印の失敗で渡した事は変わらない")


CRASH_POINTS = ("before_accept", "after_accept", "before_ack", "before_drain", "after_inbox",
                "read_between", "read_before_mark", "read_after_mark")


def crash(world, point):
    settle(world)
    real_write = slack_bridge.write_atomic
    if point.startswith("read_"):
        world.down = True
        world.transport.up = False
        world.run(5, step=1)
        for index in range(3):
            world.clock.t += 1000        # 印の手前の重なり(10 分)より離す
            world.post("文%d" % index, signal=False)
        if point == "read_between_long":
            world.clock.t += 10 * 86400       # 7 日より長い停止の後の読みで落ちる
        world.down = False
        if point.startswith("read_between"):
            original = world.intake.accept

            def accept(event, source):
                result = original(event, source)
                if event.get("text") == "文0":
                    world.intake.accept = original
                    raise Crash(point)
                return result

            world.intake.accept = accept
        else:
            newest = max(float(m["ts"]) for m in world.fake.messages())

            def write(path, data):
                if float(data.get("mark") or 0) >= newest:
                    slack_bridge.write_atomic = real_write
                    if point == "read_after_mark":
                        real_write(path, data)
                    raise Crash(point)
                real_write(path, data)

            slack_bridge.write_atomic = write
    crashed = False
    try:
        if not point.startswith("read_"):
            world.intake.crash_at = point
            for index in range(3):
                world.post("文%d" % index)
        world.run(900)
    except Crash:
        crashed = True
    slack_bridge.write_atomic = real_write
    expect(crashed, "%s で落ちた" % point)
    # 落ちた後に起き直す。合図は送り直されない(読みと控えだけで拾う)
    world.clock.t += 30
    if point in ("before_accept", "after_accept", "before_ack", "before_drain", "after_inbox"):
        for index in range(3):
            if not any(m.get("text") == "文%d" % index for m in world.fake.messages()):
                world.post("文%d" % index, signal=False)
    world.boot()
    world.run(900)
    expect(sorted(world.intake.texts()) == ["文0", "文1", "文2"],
           "%s: 3 つとも消えず、1 度ずつ渡る(実際 %s)" % (point, sorted(world.intake.texts())))


def accept_error(world):
    settle(world)
    original = world.intake.accept

    def broken(event, source):
        world.intake.accept = original
        raise OSError("disk full")

    world.intake.accept = broken
    world.post("控えに書けない文")
    expect(world.transport.acks == [], "控えに書けなければ受け取りの返事をしない")
    world.run(600)
    expect(world.intake.texts() == ["控えに書けない文"], "読み直しで拾う")


def stall_texts(world):
    return [text for _, text in world.notes if "止まっているようです" in text or "合図が届いていません" in text]


def recovered(world):
    return [text for _, text in world.notes if "直りました" in text]


def stall_ping(world):
    settle(world)
    started = world.clock.t
    world.lifetime = 20                    # どのつなぎも 20 秒で ping が途切れる
    world.run(1800, step=1)
    opened = len(world.transports)
    print("connections in 30 min of ping loss: %d" % opened)
    expect(opened >= 5, "気づいてつなぎ直した")
    expect(opened <= 40, "間を空けてつなぎ直した(1 分に 1 回より多くない)")
    expect(len(stall_texts(world)) == 1, "直らない知らせは 1 通")
    delay = [t for t, text in world.notes if "止まっているようです" in text][0] - started
    print("notified after %d s" % delay)
    expect(600 <= delay <= 720, "10 分たってから知らせる")
    world.lifetime = None
    world.run(300)
    expect(not recovered(world), "つながって 10 分たつまでは「直った」を出さない")
    world.run(900)
    expect(len(recovered(world)) == 1, "直った知らせは 1 通")


def drain_off(world):
    """控えに残った文は、受けの旗が off になった後も渡し切る(印は付けに行かない)。"""
    settle(world)
    world.intake.crash_at = "before_drain"
    try:
        world.post("渡し残しの文")
        world.run(30, step=1)
    except Crash:
        pass
    world.set_flags("off", "off")
    calls = len(world.fake.calls())
    world.boot()
    world.run(120)
    expect(world.intake.texts() == ["渡し残しの文"], "旗が off でも渡し切る")
    expect(len(world.fake.calls()) == calls, "その時の Slack への呼びは 0")


def known_again(world):
    """読みで返った文は、知っている物も省かず accept へ渡す(直しに気づくのは B)。"""
    settle(world)
    first = world.post("古い方の文")
    parent = world.post("用件", who="bot")
    world.post_part.opened = [parent]
    world.run(10, step=1)
    for round_ in range(2):       # 読みの印を 10 分より先へ進める
        world.clock.t += 3600
        world.post("後の文 %d" % round_)
        world.bridge.on_warning(world.transport)
        world.run(200, step=1)
    reads = [call for call in world.intake.calls if call[1] == first and call[2] == "read"]
    print("accept(read) calls for the older message: %d" % len(reads))
    expect(len(reads) >= 2, "印より古い文も、読みで返れば accept に渡す")
    expect(world.intake.texts().count("古い方の文") == 1, "渡すのは 1 度")


def stall_restart(world):
    """作り直しても戻らなければ process ごと起き直す(1 日 3 回まで・知らせは増やさない)。"""
    settle(world)
    world.down = True
    world.transport.up = False
    restarts = []

    def watch():
        if world.bridge.restart_wanted:
            restarts.append(world.clock.t)
            world.boot()             # run の回りがする起き直しと同じ(状態の file を読み直す)

    world.run(3 * 3600, each=watch)
    print("restarts in 3h of failures: %d" % len(restarts))
    expect(len(restarts) == 3, "起き直しは 1 日 3 回まで")
    expect(len(stall_texts(world)) == 1, "起き直しても知らせは 1 通")
    world.down = False
    world.run(1200)
    expect(len(recovered(world)) <= 1 and world.bridge.suspect is None, "戻れば疑いは消える")


def stall_down(world):
    settle(world)
    world.down = True
    world.transport.up = False
    world.notify_down = True
    world.run(700)
    expect(not world.notes, "ntfy が出せない間")
    world.notify_down = False
    world.run(120)
    expect(len(stall_texts(world)) == 1, "出せるようになってから 1 通(出せなかった物は「知らせた」にしない)")
    world.run(3600)
    expect(len(stall_texts(world)) == 1, "繰り返さない")


def stall_echo(world):
    settle(world)

    def sent(ts):
        with open(world.state / "sent.jsonl", "a") as handle:
            handle.write(json.dumps({"ts": ts, "at": int(world.clock.t)}) + "\n")   # P は秒の整数で書く

    world.run(0.5, step=0.5)
    ts = world.post("陣の文 1", who="bot")
    sent(ts)
    world.run(300)
    expect(len(world.transports) == 1 and world.bridge.st["echo_seen"], "合図が戻る間は何もしない")
    world.silent_now = True              # つながったまま合図が来ない(ping は通る)
    world.silent_future = True
    ts = world.post("陣の文 2", who="bot", signal=False)
    sent(ts)
    world.run(100, step=1)
    expect(len(world.transports) == 1, "120 秒までは待つ")
    world.run(40, step=1)
    expect(len(world.transports) >= 2, "120 秒で合図が戻らなければつなぎ直す")
    world.run(1800)
    expect(len(stall_texts(world)) == 1, "直らない知らせは 1 通")
    world.silent_now = world.silent_future = False
    world.run(1900)
    expect(world.transport is not None and world.bridge.connected_since is not None, "つながり直す")
    world.post("直った後の文")
    world.run(700)
    expect(len(recovered(world)) == 1, "合図が来て 10 分つながった後に「直った」を 1 通")


def stall_echo_never_seen(world):
    settle(world)
    with open(world.state / "sent.jsonl", "a") as handle:
        handle.write(json.dumps({"ts": "1.000001", "at": world.clock.t}) + "\n")
    world.run(3600)
    expect(len(world.transports) == 1 and not world.notes,
           "自分の文の合図を 1 度も受けていない間は、この形は判じない")


def stall_missed(world):
    settle(world)
    world.run(600)
    world.silent_now = True              # つながったまま合図が来ない
    world.post("合図の無い文", signal=False)
    before = len(world.transports)
    world.run(6 * 3600)                  # 次の定期の読み
    expect(world.intake.texts() == ["合図の無い文"], "定期の読みで拾う")
    expect(len(world.transports) > before, "つながっていた間の文に合図が無ければつなぎ直す")
    world.run(1800)
    expect(len(stall_texts(world)) == 1, "直らない知らせは 1 通")


def extra_connection(world):
    # 前の process のつなぎが残っているだけ(30 秒で消える)
    gone = world.clock.t + 30
    world.strangers = lambda now: 1 if now < gone else 0
    world.boot()
    world.run(3600, step=1)
    expect(not [t for _, t in world.notes if "接続用の鍵" in t], "自分の前のつなぎの残りだけでは鳴らない")
    expect(len(world.transports) == 2, "確かめの張り直しは 1 度")
    # 張り替え(2 本)だけでは数えない
    for _ in range(3):
        world.bridge.on_warning(world.transport)
        world.run(30, step=1)
    expect(not [t for _, t in world.notes if "接続用の鍵" in t], "張り替えの 2 本では鳴らない")
    world.strangers = lambda now: 1
    for _ in range(5):
        world.bridge.on_warning(world.transport)
        world.run(200, step=1)
    notes = [t for _, t in world.notes if "接続用の鍵" in t]
    expect(len(notes) == 1, "知らないつなぎが続けば 1 日 1 通")
    print("connections opened: %d" % len(world.transports))


def off_zero(world):
    world.watch_reads()
    for send, receive in (("off", "off"), ("off", "on"), ("true", "yes")):
        world.set_flags(send, receive)
        world.run(3600)
        expect(not world.fake.calls() and not world.transports and not world.spawned,
               "旗 %s/%s: Slack への呼び 0・つなぎ 0・子の process 0" % (send, receive))
    world.set_flags("on", "on")
    world.run(70, step=1)
    expect(len(world.transports) == 1 and world.fake.calls(), "起こし直さずに、旗を on にすれば動き出す")
    world.set_flags("off", "on")
    before = world.clock.t
    closed_at = []

    def watch():
        if world.transports[0].closed and not closed_at:
            closed_at.append(world.clock.t)

    world.run(120, step=1, each=watch)
    print("closed %d s after the flag went off" % (closed_at[0] - before))
    expect(closed_at and closed_at[0] - before <= 60, "off から 60 秒以内に閉じる")
    calls = len(world.fake.calls())
    world.run(86400, step=60)
    expect(len(world.fake.calls()) == calls, "off の間の呼びは 0")


def no_keys(world):
    world.run(86400, step=60)
    expect(not world.fake.calls() and not world.transports and not world.spawned,
           "鍵が無い間: Slack への呼び 0")
    world.fake.write_secrets(str(world.dir / "secrets.env"))
    world.run(70, step=1)
    expect(len(world.transports) == 1, "鍵が入れば、起こし直さずに動き出す")


def first_time(world):
    now = world.clock.t
    parent = world.post("前の用件", who="bot", signal=False, ts="%.6f" % (now - 7200))
    world.post("前の返事", thread_ts=parent, signal=False, ts="%.6f" % (now - 7000))
    world.post("前の投稿", signal=False, ts="%.6f" % (now - 6000))
    settle(world)
    expect(world.intake.texts() == [], "受けを始める前の文は渡さない")
    notes = [t for _, t in world.notes if "Slack の受けを始めました" in t]
    expect(len(notes) == 1 and "2 件" in notes[0], "前に 2 件在った事を 1 度知らせる: %s" % notes)
    world.bridge.close()
    world.clock.t += 100
    world.boot()
    settle(world)
    expect(len([t for _, t in world.notes if "受けを始めました" in t]) == 1, "起き直しても繰り返さない")


def lost_state(world):
    settle(world)
    world.post("受けた文")
    world.run(10, step=1)
    world.bridge.close()
    world.clock.t += 100
    world.post("印が無くなる前の文", signal=False)
    (world.state / "bridge_state.json").unlink()
    world.clock.t += 100
    world.boot()
    settle(world)
    expect("印が無くなる前の文" in world.intake.texts(), "state が失われても、控えの最後から読む")
    expect(world.intake.texts().count("受けた文") == 1, "渡した物は 2 度渡さない")
    expect(sum("読みの印が失われて" in t for _, t in world.notes) == 1, "1 度知らせる")


def half_read(world):
    """返事の読みで失敗した回は、印を進めない(7 日超の停止の後でも、次の回で拾う)。"""
    settle(world)
    world.clock.t += 100
    parent = world.post("用件", who="bot")
    world.post_part.opened = [parent]
    world.run(30, step=1)
    world.bridge.close()
    world.post("停止中の返事", thread_ts=parent, signal=False)
    world.clock.t += 10 * 86400
    world.post("停止の後の投稿", signal=False)
    world.fake.respond("conversations.replies", [{"status": 429, "retry_after": 600, "repeat": 1}])
    world.boot()
    world.watch_reads()
    world.run(3600)
    expect("停止中の返事" in world.intake.texts(), "次の回で返事を拾う")
    gap = world.read_log[1] - world.read_log[0]
    print("next read after Retry-After 600: %d s" % gap)
    expect(gap >= 600, "Slack の待てと言う長さを守る")


def off_while_reading(world):
    """読みの途中で旗が off になれば、そこから先は呼ばない。"""
    world.settings["drain_inline"] = True
    settle(world)
    parents = [world.post("頭%d" % i, who="bot") for i in range(20)]
    world.run(30, step=1)
    for i, parent in enumerate(parents):
        world.post("返事%d" % i, thread_ts=parent, signal=False)
    original = slack_api.call

    def call(method, params=None, **kwargs):
        if method == "conversations.replies":
            world.set_flags("off", "off")
        return original(method, params, **kwargs)

    slack_api.call = call
    world.clock.t += 600
    world.bridge.on_warning(world.transport)
    world.run(100, step=1)
    slack_api.call = original
    count = len(world.fake.calls("conversations.replies"))
    print("replies calls after the flag went off mid-read: %d of 20" % count)
    expect(count == 1, "旗が off になった後は呼ばない")
    expect(world.transport is None, "つなぎも閉じる")


def read_fail(world):
    settle(world)
    world.fake.respond("conversations.history", [{"error": "internal_error", "repeat": -1}])
    world.bridge.on_warning(world.transport)
    world.run(400)
    mark = world.bridge.st["mark"]
    world.post("失敗中の文", signal=False)
    world.run(1200)
    expect(world.bridge.st["mark"] == mark, "読めない間は印を進めない")
    expect(sum("読み直しが 10 分以上失敗" in t for _, t in world.notes) == 1, "長く読めなければ 1 通")
    times = [c["mono"] for c in world.fake.calls("conversations.history")]
    print("history calls while failing: %d" % len(times))
    expect(len(times) <= 1 + 1600 / 180 + 1, "失敗の間も 180 秒に 1 回まで")


def send_loop(world):
    settle(world)
    base = len(world.spawned)
    checks = world.post_part.checks
    world.run(3600)
    print("has_pending calls in 1h: %d" % (world.post_part.checks - checks))
    expect(world.post_part.checks - checks >= 300, "10 秒ごとに has_pending を見る")
    expect(len(world.spawned) == base, "送る物が無い間は子を起こさない")
    world.post_part.pending = True
    world.run(30, step=1)
    expect(len(world.spawned) == base + 1, "在れば 10 秒の内に post-pending")
    world.run(3600)
    expect(len(world.spawned) == base + 1, "送り切った後は呼ばない")
    world.post_codes = [1, 1, 0]
    world.post_part.pending = True
    world.run(3600)
    gaps = [b - a for a, b in zip(world.spawned[-3:], world.spawned[-2:])]
    print("retry gaps after failures: %s" % gaps)
    expect(len(world.spawned) == base + 4, "失敗したら出るまで呼び直す")
    expect(gaps[0] >= 60 and gaps[1] >= 120, "間を空けて呼び直す")
    # 旗が off の間: has_pending は見続け、子は起こさず、Slack には触れない
    world.set_flags("off", "off")
    world.run(120)
    checks, spawned, calls = world.post_part.checks, len(world.spawned), len(world.fake.calls())
    world.post_part.pending = True
    world.run(600, step=world.bridge.next_wait())     # 実の回りが次に起きる間
    print("has_pending calls in 10 min with the flags off: %d" % (world.post_part.checks - checks))
    expect(8 <= world.post_part.checks - checks <= 11, "旗が off の間は 60 秒ごとに見る")
    expect(len(world.spawned) == spawned, "旗が off の間は子を起こさない")
    expect(len(world.fake.calls()) == calls, "旗が off の間の Slack への呼びは 0")


def status_fields(world):
    """status の確かめの欄(値は出さず、有無・数・刻だけ)。"""
    def lines():
        world.bridge.save_state()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            slack_bridge.status(world.clock.now())
        return dict(line.split(": ", 1) for line in out.getvalue().splitlines())

    settle(world)
    now = lines()
    expect(now["latest_reply_seen"] == "no" and now["echo_seen"] == "no" and now["reconnects_today"] == "0"
           and now["reconnects_since_start"] == "0" and now["reaction_failures"] == "0"
           and now["reaction_failed_last"] == "-", "始めは全部 無し・0")
    parent = world.post("用件", who="bot")
    world.post("返事", thread_ts=parent)
    world.fake.respond("reactions.add", [{"error": "missing_scope", "repeat": -1}])
    world.post("印が付かない文")
    world.run(30, step=1)
    for _ in range(2):
        world.clock.t += 400
        world.bridge.on_warning(world.transport)
        world.run(30, step=1)
    now = lines()
    print({k: now[k] for k in ("latest_reply_seen", "reconnects_since_start", "reaction_failures")})
    expect(now["latest_reply_seen"] == "yes", "最後の返事の刻が付いた事が在る")
    expect(now["reconnects_since_start"] == "2", "起動からのつなぎ直し 2 回")
    expect(now["reconnects_today"] == "2", "今日のつなぎ直し 2 回")
    expect(int(now["reaction_failures"]) >= 2 and now["reaction_failed_last"] != "-", "受け取りの印の失敗")
    expect("running" in now and "connected" in now and "suspect" in now and "last_read" in now
           and "read_count" in now and "read_degraded" in now, "前からの行の名はそのまま")
    text = "\n".join("%s: %s" % item for item in now.items())
    for bad in (fake_slack.OWNER, fake_slack.DM, parent, "文"):
        expect(bad not in text, "status に番号や本文が無い")


def edited_offline(world):
    """切れている間に直された、印より古い投稿も accept に届く。"""
    settle(world)
    first = world.post("直す前の文")
    world.run(10, step=1)
    for round_ in range(2):       # 読みの印を 10 分より先へ進める
        world.clock.t += 3600
        world.post("後の文 %d" % round_)
        world.bridge.on_warning(world.transport)
        world.run(200, step=1)
    world.down = True
    world.transport.up = False
    world.run(5, step=1)
    world.fake.edit(first, "直した後の文")      # 合図は届かない
    world.clock.t += 300
    world.down = False
    world.run(900)
    seen = [text for ts, text in world.intake.edits if ts == first]
    expect("直した後の文" in seen, "直された古い投稿が accept に届く")


def no_sdk(world):
    def factory(*_args):
        raise ImportError("slack_sdk")

    world.factory = factory
    world.boot()
    world.run(7200)
    expect(sum("部品が使えない" in t for _, t in world.notes) == 1, "1 度知らせる")
    expect(not world.fake.calls(), "受けを止める(読みもしない)")
    world.post_part.pending = True
    world.run(60)
    expect(len(world.spawned) >= 1, "送りの回りは続く")


def secret_string():
    """記録に出てはいけない形の字。実行時に組み立てる。"""
    return ("wss://" + "example.invalid/link/?ticket=" + "q" * 24
            + " " + fake_slack.fake_tokens()["app"])


def post_notes(world):
    return [t for _, t in world.notes if "送る部品が読み込めない" in t]


def post_missing(world):
    """送る部品が読めない: 記録し、send が on の間だけ 1 日 1 度知らせ、戻れば送りも戻る。"""
    state = {"broken": True, "loads": 0}

    def load():
        state["loads"] += 1
        if state["broken"]:
            raise SyntaxError("broken")
        return world.post_part

    world.post_loader = load
    world.set_flags("off", "off")
    world.boot()
    world.post_part.pending = True
    world.run(300)
    expect(not post_notes(world), "send が off の間は知らせない")
    world.set_flags("on", "on")
    world.run(120)
    expect(len(post_notes(world)) == 1, "send が on なら知らせる")
    expect("post_unavailable error=SyntaxError" in (world.state / "bridge.log").read_text(),
           "失敗の型の名を記録する")
    expect(not world.spawned, "読めない間は子を起こさない")
    world.run(3 * 3600)
    expect(len(post_notes(world)) == 1, "1 日 1 度")
    print("load tries in about 3 h: %d" % state["loads"])
    expect(2 <= state["loads"] <= 6, "間を空けて読み直す")
    state["broken"] = False
    world.run(3700)
    expect(world.spawned, "部品が戻れば送りも戻る")


def post_broken_later(world):
    """起きた後で file が読めない形に直された: 子が落ちた時に知らせる。"""
    part = world.dir / "slack_post.py"
    part.write_text("x = 1\n")
    world.post_part.__file__ = str(part)
    world.post_codes = [1] * 50
    world.post_part.pending = True
    world.run(600)
    expect(world.spawned and not post_notes(world), "file が読めるなら、子の失敗だけでは知らせない")
    part.write_text("def broken(:\n")
    world.run(1200)
    expect(len(post_notes(world)) == 1, "file が読めなければ知らせる")


def send_fail_notes(world):
    return [t for _, t in world.notes if "送りが 10 分以上失敗" in t]


def send_stuck_post(world):
    """post-pending が落ち続ける: 10 分で 1 通。1 度でも通れば数え直す。"""
    settle(world)
    world.post_part.pending = True
    world.post_codes = [1, 5, 1, 0]          # 10 分の手前で 1 度通る
    world.run(600)
    expect(len(world.spawned) >= 4, "通るまで呼び直している")
    world.post_part.pending = True
    world.post_codes = [1, 1, 1]
    world.run(400)
    expect(not send_fail_notes(world), "通った後は数え直す(終わりの値 0)")
    world.boot()                              # 呼び直しの間を初めに戻す
    world.post_part.pending = True
    world.post_codes = [1] * 100
    world.run(400)
    world.post_sends = True                   # 値は 1 でも投稿が通った回
    world.run(120)
    world.post_sends = False
    world.run(500)
    expect(not send_fail_notes(world), "投稿が通った回は数え直す(終わりの値 1 でも)")
    world.boot()
    world.post_part.pending = True
    start = world.clock.now()
    world.post_codes = [1, 5] * 100
    world.run(590)
    expect(not send_fail_notes(world), "10 分の手前では鳴らない")
    world.run(120)
    expect(len(send_fail_notes(world)) == 1, "10 分落ち続けたら知らせる")
    print("first notice after %d s" % (world.notes[-1][0] - start))
    world.run(3 * 3600)
    expect(len(send_fail_notes(world)) == 1, "1 日 1 通")
    # 鍵が通らない形: C は 600 秒待つので、その間 has_pending は「無い」と答える
    world.post_part.pending = False
    world.run(86400)
    world.boot()
    for _ in range(2):
        world.post_codes = [1]
        world.post_part.pending = True
        world.run(10)
        world.post_part.pending = False
        world.run(590)
    world.run(20)
    expect(len(send_fail_notes(world)) == 2, "失敗が 600 秒おきでも、10 分で知らせる")
    # 子が起こせない
    world.post_part.pending = False
    world.run(86400)
    world.boot()

    def no_child():
        raise OSError("spawn")

    world.bridge.spawn_post = no_child
    world.post_part.pending = True
    world.run(700)
    expect(len(send_fail_notes(world)) == 3, "子が起こせない形が続いても知らせる")
    # 送る部品が読めない形は、今の知らせだけ(2 通にしない)
    world.post_part.pending = False
    world.run(86400)
    world.boot()
    part = world.dir / "slack_post.py"
    part.write_text("def broken(:\n")
    world.post_part.__file__ = str(part)
    world.post_codes = [1] * 100
    world.post_part.pending = True
    world.run(3600)
    expect(len(post_notes(world)) == 1 and len(send_fail_notes(world)) == 3,
           "読めない形は 1 通だけ")


def send_stuck_check(world):
    """has_pending が失敗し続ける: 送りが on の時だけ、10 分で 1 通。"""
    settle(world)
    good = world.post_part.has_pending

    def bad():
        raise ValueError("ledger")

    world.set_flags("off", "off")
    world.post_part.has_pending = bad
    world.run(1800)
    expect(not send_fail_notes(world), "send が off の間は知らせない")
    world.set_flags("on", "on")
    world.run(540)
    expect(not send_fail_notes(world), "10 分の手前では鳴らない(off の間は数えない)")
    world.post_part.has_pending = good        # 1 度通る
    world.run(30)
    world.post_part.has_pending = bad
    world.run(540)
    expect(not send_fail_notes(world), "1 度でも通れば数え直す")
    world.run(120)
    expect(len(send_fail_notes(world)) == 1, "10 分失敗し続けたら知らせる")
    expect(not world.spawned, "読めない間は子を起こさない")


def send_quiet(world):
    """ふだんの形(夜の保留・上限の残り・1 件だけ断られる・途中で off)では鳴らない。"""
    settle(world)
    # 夜の保留: 1 回だけ値 1 が返り、その後は送る物が無いと答える(何時間も)。朝にもう 1 回
    for _ in range(3):
        world.post_part.pending = True
        world.post_codes = [1]
        world.run(60)
        world.post_part.pending = False
        world.run(4 * 3600)
    expect(not send_fail_notes(world), "時を空けた 1 回ずつの値 1 では鳴らない")
    # 上限の残り: 毎回 値 1 だが投稿は通る
    world.post_sends = True
    world.post_codes = [1] * 100
    world.post_part.pending = True
    world.run(3600)
    expect(not send_fail_notes(world), "投稿が通っていれば、残りが在っても鳴らない")
    world.post_sends = False
    world.post_part.pending = False
    world.post_codes = []
    world.run(3600)
    # 1 件だけ断られる(3 回目で諦めて通る)。呼び直しの間が 600 秒まで伸びた後でも鳴らない
    world.post_codes = [1, 1, 0]
    world.post_part.pending = True
    world.run(1800)
    expect(not send_fail_notes(world), "3 回の内に通る形では鳴らない")
    # 子が始まる前に旗が off になった(値 4)
    world.post_codes = [4] * 100
    world.post_part.pending = True
    world.run(3600)
    expect(len(world.spawned) > 5, "値 4 でも呼び直す")
    expect(not send_fail_notes(world), "旗が off の値 4 では鳴らない")


def owed_extra_conn(world):
    """接続用の鍵の疑い: ntfy が出せない間は残し、戻れば出す(起こし直しても)。"""
    gone = world.clock.t + 200                # 知らないつなぎは、この後は現れない
    world.strangers = lambda now: 1 if now < gone else 0
    world.notify_down = True
    world.boot()
    world.run(400, step=1)
    expect(not world.notes, "ntfy が出せない間")
    world.boot()
    world.run(300, step=1)
    world.notify_down = False
    world.run(120, step=1)
    notes = [t for _, t in world.notes if "接続用の鍵" in t]
    expect(len(notes) == 1, "戻れば鍵の疑いの知らせが 1 通出る")
    world.run(8 * 3600)
    expect(len([t for _, t in world.notes if "接続用の鍵" in t]) == 1, "重ねて出さない")


def load_at_start(world):
    """起きた時につながらなくても、初めの読みは開いた用件(7 日より前)のスレッドを読む。"""
    settle(world)
    old = world.post("古い頭", who="bot", signal=False, ts="%.6f" % (world.clock.t - 20 * 86400))
    world.post_part.opened = [old]
    world.bridge.close()
    world.post("止まっていた間の返事", thread_ts=old, signal=False, advance=1.0)
    world.clock.t += 600
    world.down = True                          # つながらないので、初めの回で読む
    world.post_loader = lambda: world.post_part
    world.boot()
    world.run(1, step=1)
    expect("止まっていた間の返事" in world.intake.texts(),
           "起きた直後の読みで、開いた用件の古いスレッドの返事を拾う")


def gap_notes(world):
    return [t for _, t in world.notes if "7 日を超えました" in t]


def owed_gap(world):
    settle(world)
    world.bridge.close()
    world.clock.t += 10 * 86400
    world.notify_down = True
    world.boot()
    world.run(3600)
    world.boot()                  # 起こし直しても、出せるまで残る
    world.run(600)
    expect(not world.notes, "ntfy が出せない間")
    world.notify_down = False
    world.run(120)
    expect(len(gap_notes(world)) == 1, "戻れば 7 日超の知らせが 1 通出る")
    world.run(8 * 3600)
    expect(len(gap_notes(world)) == 1, "重ねて出さない")


def owed_degraded(world):
    settle(world)
    world.notify_down = True
    for _ in range(40):
        world.bridge.on_warning(world.transport)
        world.run(60)
    expect(world.bridge.st["degraded"] and not world.notes, "落とした時は ntfy が出せない")
    world.notify_down = False
    world.run(3 * 3600)
    notes = [t for _, t in world.notes if "30 分に 1 回" in t]
    expect(len(notes) == 1, "戻れば落とした知らせが 1 通出る")


def owed_limited(world):
    settle(world)
    world.bridge.close()
    world.clock.t += 85 * 86400
    world.fake.is_limited = True
    world.notify_down = True
    world.boot()
    world.run(3600)
    expect(not world.notes, "ntfy が出せない間")
    world.notify_down = False
    world.run(120)
    notes = [t for _, t in world.notes if "無料の範囲" in t]
    expect(len(notes) == 1, "戻れば読めない範囲の知らせが 1 通出る")
    world.run(8 * 3600)
    expect(len([t for _, t in world.notes if "無料の範囲" in t]) == 1, "重ねて出さない")


def broken_state_empty(world):
    """状態の file が壊れ、控えが空: 「初めて」と扱い、前の文は指示にしない。"""
    now = world.clock.t
    world.post("前の殿の文", signal=False, ts="%.6f" % (now - 6000))
    (world.state / "bridge_state.json").write_text("{broken")
    world.boot()
    settle(world)
    expect(world.intake.texts() == [], "7 日前からの文は指示として渡らない")
    notes = [t for _, t in world.notes if "受けを始めました" in t]
    expect(len(notes) == 1 and "1 件" in notes[0], "件数を知らせる: %s" % notes)


def secret_errors(world):
    """失敗の字に URL や鍵が混じっても、記録に出ない。"""
    secret = secret_string()

    def boom(*_args, **_kwargs):
        raise RuntimeError(secret)

    def os_boom(*_args, **_kwargs):
        raise OSError(secret)

    settle(world)
    world.clock.t += 200
    api_call, api_flags = slack_api.call, slack_api.flags
    accept, drain = world.intake.accept, world.intake.drain

    world.intake.accept = os_boom                      # accept_failed
    world.post("受けられない文")
    world.run(5, step=1)
    world.intake.accept = accept

    ack = world.transport.ack
    world.transport.ack = boom                         # ack_failed
    world.post("返事に失敗する文")
    world.run(5, step=1)
    world.transport.ack = ack

    def call(method, params=None, **kwargs):
        if method in ("conversations.history", "reactions.add"):
            raise RuntimeError(secret)
        return api_call(method, params, **kwargs)

    slack_api.call = call                              # read_failed・reaction_failed
    world.post("印が付かない文")
    world.clock.t += 200
    world.bridge.on_warning(world.transport)
    world.run(10, step=1)
    slack_api.call = api_call

    world.intake.drain = boom                          # drain_failed
    world.run(30, step=1)
    world.intake.drain = drain

    world.post_part.open_threads = boom                # open_threads_failed
    world.clock.t += 200
    world.bridge.on_warning(world.transport)
    world.run(10, step=1)

    world.post_part.has_pending = boom                 # has_pending_failed
    world.run(30, step=1)
    world.post_part.has_pending = lambda: True
    world.bridge.spawn_post = os_boom                  # post_pending_failed
    world.run(30, step=1)
    world.bridge.post, world.bridge.post_loader = None, boom      # post_unavailable
    world.run(30, step=1)

    world.down = True                                  # connect_failed
    world.factory = boom
    world.bridge.transport_factory = boom
    world.transport.up = False
    world.run(30, step=1)

    slack_api.flags = boom                             # config_unreadable
    world.run(30, step=1)
    slack_api.flags = api_flags

    log = (world.state / "bridge.log").read_text()
    text = log + (world.state / "bridge_state.json").read_text()
    for word in ("accept_failed", "ack_failed", "read_failed", "reaction_failed", "drain_failed",
                 "open_threads_failed", "has_pending_failed", "post_pending_failed",
                 "post_unavailable", "connect_failed", "config_unreadable"):
        expect(word in log, "記録に %s の行が在る(その失敗を通った)" % word)
    for bad in ("ticket", "wss://", "example.invalid", fake_slack.fake_tokens()["app"]):
        expect(bad not in text, "例外の字の %s の類が記録に無い" % bad[:6])


def send_only_keys(world):
    """送りの鍵(2 つ)だけでも送りは動く(段 1)。受けは始めない。"""
    tokens = fake_slack.fake_tokens()
    (world.dir / "secrets.env").write_text(
        "SLACK_BOT_TOKEN=%s\nSLACK_CHANNEL_ID=%s\n" % (tokens["bot"], fake_slack.DM))
    world.post_part.pending = True
    world.run(120, step=1)
    expect(world.spawned, "送りの回りが動く")
    expect(not world.transports and not world.fake.calls(), "受けは始めない(Slack への呼び 0)")


def keys_missing(world):
    """利用者・場所・会話の番号が 1 つでも欠ければ、受けを始めない(1 つずつ欠かす)。"""
    path = world.dir / "secrets.env"
    full = path.read_text().splitlines(True)
    # (欠かす鍵, 送りは動くか): 送りの鍵は BOT と CHANNEL だけ(見直し A4)
    for key, send in (("SLACK_OWNER_USER_ID", True), ("SLACK_TEAM_ID", True), ("SLACK_CHANNEL_ID", False)):
        path.write_text("".join(line for line in full if not line.startswith(key + "=")))
        world.run(3600, step=60)
        expect(not world.transports and not world.fake.calls(),
               "%s が欠けた時: 受けを始めない(つなぎ 0・Slack への呼び 0)" % key)
        expect(world.bridge.send_on is send, "%s が欠けた時: 送りの回りは%s" % (key, "動く" if send else "動かない"))
    path.write_text("".join(full))
    world.run(70, step=1)
    expect(len(world.transports) == 1, "3 つがそろえば、起こし直さずに受けを始める")


def clock_back(world):
    """PC の時計が戻った直後も読み直す。"""
    world.watch_reads()
    settle(world)
    world.run(600)
    real = world.clock.t          # Slack の側の刻は戻らない
    before = len(world.read_times())
    world.clock.t -= 3600
    world.post("時計が戻った時に届いた文", signal=False, ts="%.6f" % (real + 1))
    world.bridge.on_warning(world.transport)
    world.run(60, step=1)
    expect(len(world.read_times()) == before + 1, "時計が戻った直後のつなぎ直しでも、1 分の内に読む")
    expect("時計が戻った時に届いた文" in world.intake.texts(), "合図の無かった文を、その読みで渡す")


def seconds_until(world, condition, limit=4000):
    """1 秒ずつ回し、condition が成るまでの秒。成らなければ limit。"""
    for count in range(1, limit + 1):
        world.clock.t += 1
        world.bridge.tick()
        if condition():
            return count
    return limit


def clock_back_flags(world):
    """時計が 1 時間戻った直後の旗の off・on が、ふだんと同じ秒で効く。"""
    settle(world)
    world.run(60, step=1)
    world.clock.t -= 3600
    world.set_flags("off", "off")
    first = world.transports[0]
    took = seconds_until(world, lambda: first.closed)
    print("closed after %d s" % took)
    expect(took <= 10, "時計が戻った直後の off: ふだんと同じ 10 秒の内に閉じる")
    world.run(120, step=1)
    world.clock.t -= 3600
    world.set_flags("on", "on")
    opened = len(world.transports)
    took = seconds_until(world, lambda: len(world.transports) > opened)
    print("opened after %d s" % took)
    expect(took <= 60, "全部 off の間に時計が戻っても、on は 60 秒の内に効く")


def clock_back_send(world):
    """時計が 1 時間戻っても、送りと渡しが止まらない。"""
    drains = []
    original = world.intake.drain
    world.intake.drain = lambda: (drains.append(1), original())[1]
    world.set_flags("on", "off")      # 受けは off: 読みの後の drain に助けられない形で見る
    settle(world)
    world.run(60, step=1)
    world.clock.t -= 3600
    checks, drained = world.post_part.checks, len(drains)
    world.run(30, step=1)
    print("has_pending %d, drain %d in 30 s" % (world.post_part.checks - checks, len(drains) - drained))
    expect(2 <= world.post_part.checks - checks <= 4, "戻った直後も has_pending を 10 秒ごとに見る")
    expect(2 <= len(drains) - drained <= 4, "戻った直後も 10 秒ごとに渡し残しを見る")
    world.post_codes = [1, 0]
    world.post_part.pending = True
    base = len(world.spawned)
    world.run(15, step=1)
    expect(len(world.spawned) == base + 1, "送りの子を起こす(1 回目は失敗)")
    world.clock.t -= 3600
    world.run(30, step=1)
    expect(len(world.spawned) == base + 2, "呼び直しの間を待つ間に時計が戻っても、30 秒の内に呼び直す")


def clock_back_connect(world):
    """時計が 1 時間戻っても、張り直しの待ちが止まらない。"""
    opened = lambda: len(world.transports)
    settle(world)

    world.bridge.on_warning(world.transport)
    world.run(10, step=1)
    before = opened()
    world.clock.t -= 3600
    world.bridge.on_warning(world.transport)
    world.run(10, step=1)
    expect(opened() == before + 1, "戻った直後の切れる予告でも張り直す")

    world.down = True
    world.transport.up = False
    world.run(100, step=1)
    world.clock.t -= 3600
    world.down = False
    took = seconds_until(world, lambda: world.transport is not None and world.bridge.connected_since)
    print("reconnected after %d s" % took)
    expect(took <= 60, "張り直しの待ちの間に戻っても、60 秒の内につなぐ")

    world.run(60, step=1)
    world.silent_future = True
    world.bridge.on_warning(world.transport)
    world.run(3, step=1)
    before = opened()
    world.clock.t -= 3600
    world.run(20, step=1)
    expect(opened() > before, "hello を待つ間に戻っても、待ちを切り上げて張り直す")
    world.silent_future = False
    world.run(120, step=1)

    world.bridge.fault("missed", world.clock.t)
    world.run(3, step=1)
    before = opened()
    world.clock.t -= 3600
    world.run(10, step=1)
    expect(opened() == before + 1, "合図が来ない形の張り直しの待ちの間に戻っても、張り直す")


def clock_back_extra(world):
    """知らないつなぎの確かめ直しを待つ間に時計が戻る。"""
    world.strangers = lambda now: 1
    world.run(5, step=1)
    before = len(world.transports)
    world.clock.t -= 3600
    world.run(10, step=1)
    expect(len(world.transports) == before + 1, "確かめ直しの待ちの間に戻っても、確かめ直す")


def clock_back_retry(world):
    """ntfy・送る部品・公式の部品の次の試しと、定期の読みが止まらない。"""
    world.watch_reads()
    settle(world)
    world.run(600)
    before = len(world.read_times())
    world.clock.t -= 3600
    world.run(10, step=1)
    expect(len(world.read_times()) == before + 1, "定期の読みの待ちの間に戻れば、1 回読む")

    world.notify_down = True
    world.bridge.owe_daily("gap")
    world.run(5, step=1)
    world.clock.t -= 3600
    world.notify_down = False
    world.run(10, step=1)
    expect(sum("7 日を超えました" in t for _, t in world.notes) == 1,
           "ntfy の次の試しを待つ間に戻っても、10 秒の内に出す")

    state = {"broken": True}

    def load():
        if state["broken"]:
            raise SyntaxError("broken")
        return world.post_part

    world.post_loader = load
    world.boot()
    world.run(30, step=1)
    expect(world.bridge.post is None, "送る部品が読めない形を作った")
    world.clock.t -= 3600
    state["broken"] = False
    world.run(30, step=1)
    expect(world.bridge.post is not None, "送る部品の次の試しを待つ間に戻っても、読み直す")


def clock_back_sdk(world):
    """公式の部品が読めず次の試しを待つ間に時計が戻る。"""
    real = world.bridge.transport_factory
    state = {"broken": True}

    def factory(*args):
        if state["broken"]:
            raise ImportError("no sdk")
        return real(*args)

    world.bridge.transport_factory = factory
    world.run(30, step=1)
    expect(not world.transports and world.bridge.sdk_broken_until, "公式の部品が読めない形を作った")
    world.clock.t -= 3600
    state["broken"] = False
    world.run(70, step=1)
    expect(len(world.transports) == 1, "次の試しを待つ間に戻っても、70 秒の内につなぐ")


def clock_forward(world):
    """時計が 1 時間・1 日進んでも、知らせや読みがまとめて何度も出ない。"""
    drains = []
    original = world.intake.drain
    world.intake.drain = lambda: (drains.append(1), original())[1]
    world.watch_reads()
    settle(world)
    world.run(600)
    for jump, more_reads in ((3600, 0), (86400, 1)):
        reads, notes, opened = len(world.read_times()), len(world.notes), len(world.transports)
        checks, drained = world.post_part.checks, len(drains)
        world.clock.t += jump
        world.run(60, step=1)
        got = (len(world.read_times()) - reads, len(world.notes) - notes, len(world.transports) - opened,
               world.post_part.checks - checks, len(drains) - drained)
        print("jump +%d s: reads %d, notes %d, connects %d, has_pending %d, drain %d" % ((jump,) + got))
        expect(got[0] == more_reads and got[1] == 0 and got[2] == 0,
               "進んだ後の 60 秒: 読みは %d 回・知らせ 0・張り直し 0" % more_reads)
        expect(got[3] <= 7 and got[4] <= 7, "進んだ後の 60 秒: 送りと渡しの見直しは 10 秒ごとのまま")


def echo_across_swap(world):
    """送った直後に張り替えた時、古いつなぎへ行くはずの合図を待たない。"""
    settle(world)

    def sent(ts):
        with open(world.state / "sent.jsonl", "a") as handle:
            handle.write(json.dumps({"ts": ts, "at": int(world.clock.t)}) + "\n")

    world.run(0.5, step=0.5)
    sent(world.post("陣の文 1", who="bot"))
    world.run(10, step=1)
    expect(world.bridge.st["echo_seen"], "合図の戻った事が在る")
    ts = world.post("張り替えの直前の文", who="bot", signal=False)
    sent(ts)
    world.run(1, step=1)
    world.bridge.on_warning(world.transport)
    world.run(400, step=1)
    log = (world.state / "bridge.log").read_text()
    expect(len(world.transports) == 2 and "stall_suspected" not in log and not world.notes,
           "張り替えの前の送りは、止まりと判じない")


def mark_by_read_only(world):
    """印は読みで進める。合図で受けた番号では進めない(落ちた合図の文を読み落とさない)。"""
    settle(world)
    world.clock.t += 100
    world.post("合図が落ちた文", signal=False)
    world.clock.t += 1200
    world.post("合図で来た後の文")
    world.run(10, step=1)
    world.bridge.close()
    world.clock.t += 10 * 86400
    world.boot()
    settle(world)
    expect("合図が落ちた文" in world.intake.texts(), "落ちた合図の文も、後で読む")


def missed_margins(world):
    """つないだ直後と、読みの直前の、合図が遅れ得る文は「合図が無い」と数えない。"""
    settle(world)
    hello, last = world.bridge.connected_since, world.bridge.st["last_ok_read"]
    world.silent_now = False
    world.clock.t = hello + 5
    world.post("直後の文", signal=False)
    due = last + 6 * 3600
    world.clock.t = due - 30
    world.post("直前の文", signal=False)
    world.run(60, step=1)
    log = (world.state / "bridge.log").read_text()
    expect("直後の文" in world.intake.texts() and "直前の文" in world.intake.texts(), "読みでは拾う")
    expect(len(world.transports) == 1 and "stall_suspected" not in log,
           "どちらも止まりと判じない")


def stall_daily_limit(world):
    """止まりの知らせは 1 日 3 通まで。"""
    settle(world)
    for _ in range(4):
        world.down = True
        world.transport.up = False
        world.run(700)
        world.down = False
        world.run(1300)
        expect(world.bridge.suspect is None and world.transport is not None, "戻る")
    print("stall notices: %d" % len(stall_texts(world)))
    expect(len(stall_texts(world)) == 3, "4 回止まっても知らせは 3 通")


def records(world):
    settle(world)
    world.post("秘密めいた本文 zzz-body")
    world.lifetime = 20
    world.run(900, step=1)
    text = (world.state / "bridge.log").read_text() + (world.state / "bridge_state.json").read_text()
    for bad in ("zzz-body", fake_slack.OWNER, fake_slack.TEAM, fake_slack.DM, "ws://", "ticket",
                fake_slack.fake_tokens()["bot"], fake_slack.fake_tokens()["app"]):
        expect(bad not in text, "記録に %s の類が無い" % bad[:6])


def table(world_factory):
    """読み 1 回あたりの呼びの数。"""
    print("| 開いた用件(7 日より前) | 変わったスレッド | history | replies | auth.test | 計 |")
    print("|---|---|---|---|---|---|")
    for index, (opened, changed) in enumerate((o, c) for o in range(6) for c in (0, 3, 30)):
        world = world_factory(index)
        now = world.clock.t
        parents = []
        for i in range(260):
            at = now - 6 * 86400 + i * 60
            parents.append(world.post("頭%d" % i, who="bot", signal=False, ts="%.6f" % at))
            world.post("返事%d" % i, thread_ts=parents[-1], signal=False, ts="%.6f" % (at + 1))
        old = [world.post("古い頭%d" % i, who="bot", signal=False,
                          ts="%.6f" % (now - 20 * 86400 + i)) for i in range(opened)]
        world.post_part.opened = old
        settle(world)
        for i in range(changed):
            world.post("新しい返事%d" % i, thread_ts=parents[i * 7], signal=False)
        before = count_calls(world)
        world.clock.t += 600
        world.bridge.on_warning(world.transport)
        world.run(10, step=1)
        after = count_calls(world)
        delta = {k: after.get(k, 0) - before.get(k, 0) for k in after}
        history, replies = delta.get("conversations.history", 0), delta.get("conversations.replies", 0)
        total = history + replies + delta.get("auth.test", 0)
        print("| %d | %d | %d | %d | %d | %d |" % (opened, changed, history, replies,
                                                delta.get("auth.test", 0), total))
        expect(history == 2 and replies == opened + changed and
               len([t for t in world.intake.texts() if t.startswith("新しい返事")]) == changed,
               "開 %d・変 %d: history 2 頁・replies は開いた物と変わった物だけ" % (opened, changed))
        world.stop()


# ---- process の場面(本体を process で起こし、偽の Slack の ws へつなぐ) ----

STUB_INTAKE = '''import importlib.util, os, sys, time
from pathlib import Path
_saved = list(sys.path)
_spec = importlib.util.spec_from_file_location("bridge_harness", %r)
_harness = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_harness)
sys.path[:] = _saved
_intake = _harness.Intake(Path(os.environ["SLACK_STATE_DIR"]))


def accept(event, source):
    slow = Path(os.environ["SLACK_STATE_DIR"]) / "slow_accept"
    if slow.exists():
        time.sleep(float(slow.read_text()))
    result = _intake.accept(event, source)
    with open(Path(os.environ["SLACK_STATE_DIR"]) / "accepted.log", "a") as handle:
        handle.write("%%s %%.3f %%s\\n" %% (event.get("ts"), time.time(), source))
    return result


def drain():
    slow = Path(os.environ["SLACK_STATE_DIR"]) / "slow_drain"
    if slow.exists():
        time.sleep(float(slow.read_text()))
    return _intake.drain()
'''

STUB_POST = '''import os, sys
from pathlib import Path


def open_threads():
    return []


def has_pending():
    return (Path(os.environ["SLACK_STATE_DIR"]) / "pending").exists()


if __name__ == "__main__":
    (Path(os.environ["SLACK_STATE_DIR"]) / "pending").unlink()
    with open(Path(os.environ["SLACK_STATE_DIR"]) / "post.log", "a") as handle:
        handle.write(" ".join(sys.argv[1:]) + "\\n")
'''

TUNE = {"tick": 0.1, "idle": 1, "flag_every": 1, "drain_every": 0.5, "ping_interval": 1,
        "hello_wait": 5, "echo_wait": 2, "stall_notify": 12, "healthy": 6, "stable": 3,
        "min_gap": 1, "send_every": 0.5, "warning_gap": 0.5, "missed_head": 0.3, "missed_tail": 1}


def venv_dir():
    """公式の部品(固定した版)の環境。無ければ試験は落とす(飛ばさない)。"""
    venv = Path(os.environ.get("SLACK_VENV_DIR") or ROOT / ".venv-slack").resolve()
    site = venv / "lib" / ("python%d.%d" % sys.version_info[:2]) / "site-packages"
    if not (site / "slack_sdk").is_dir():
        print("NG: 公式の部品の環境が無い。bash scripts/slack_env_setup.sh を打つ")
        sys.exit(1)
    return venv


def until(condition, timeout=20.0, what=""):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        value = condition()
        if value:
            return value
        time.sleep(0.05)
    print("NG: %.0f 秒待っても起きない: %s" % (timeout, what))
    sys.exit(1)


class Process:
    def __init__(self, directory, send="on", receive="on", sdk=True, tune=None, scenario=None,
                 debug=False):
        self.dir = Path(directory).resolve()
        self.root = self.dir / "root"
        self.state = self.dir / "state"
        for part in (self.root / "scripts", self.root / "config", self.root / "queue",
                     self.state, self.dir / "novenv"):
            part.mkdir(parents=True, exist_ok=True)
        for name in ("slack_bridge.py", "slack_api.py"):
            shutil.copy(SCRIPTS / name, self.root / "scripts" / name)
        (self.root / "scripts" / "slack_intake.py").write_text(STUB_INTAKE % str(Path(__file__).resolve()))
        (self.root / "scripts" / "slack_post.py").write_text(STUB_POST)
        (self.root / "scripts" / "ntfy.sh").write_text(
            'printf "%%s\\t%%s\\n" "$1" "$2" >> "%s/ntfy.out"\n' % self.state)
        self.fake = fake_slack.FakeSlack(scenario or {}).start()
        self.fake.write_secrets(str(self.dir / "secrets.env"))
        self.set_flags(send, receive)
        env = {k: v for k, v in os.environ.items() if k.lower() not in ("http_proxy", "https_proxy")}
        env.update(SLACK_TEST="1", NTFY_DRY_RUN="1", SLACK_API_BASE=self.fake.base_url,
                   SHOGUN_SECRETS_FILE=str(self.dir / "secrets.env"),
                   SLACK_SETTINGS_FILE=str(self.root / "config" / "settings.yaml"),
                   SLACK_STATE_DIR=str(self.state), SLACK_QUEUE_DIR=str(self.root / "queue"),
                   SLACK_VENV_DIR=str(venv_dir() if sdk else self.dir / "novenv"),
                   SLACK_BRIDGE_TUNE=json.dumps(dict(TUNE, **(tune or {}))),
                   PYTHONDONTWRITEBYTECODE="1")
        env.pop("PYTHONPATH", None)
        paths = []
        if debug:
            # 誰かが root の logger を DEBUG にしていても、部品の字(本文・URL)が出ない事を見る
            (self.dir / "debug").mkdir(exist_ok=True)
            (self.dir / "debug" / "sitecustomize.py").write_text(
                "import logging\nlogging.basicConfig(level=logging.DEBUG)\n")
            paths.append(str(self.dir / "debug"))
        if paths:
            env["PYTHONPATH"] = os.pathsep.join(paths)
        self.env = env
        os.environ.update({k: env[k] for k in ("SLACK_TEST", "SLACK_API_BASE", "SHOGUN_SECRETS_FILE",
                                               "SLACK_STATE_DIR")})
        self.proc = None

    def set_flags(self, send, receive):
        (self.root / "config" / "settings.yaml").write_text(
            "features:\n  slack_send: %s\n  slack_receive: %s\n" % (send, receive))

    def command(self, *args, timeout=20):
        return subprocess.run([sys.executable, str(self.root / "scripts" / "slack_bridge.py"), *args],
                              env=self.env, capture_output=True, text=True, timeout=timeout)

    def start(self):
        self.out = open(self.dir / "bridge.out", "a")
        self.proc = subprocess.Popen([sys.executable, str(self.root / "scripts" / "slack_bridge.py"), "run"],
                                     env=self.env, stdout=self.out, stderr=self.out)
        return self

    def read(self, name):
        try:
            return (self.state / name).read_text()
        except OSError:
            return ""

    def state_data(self):
        try:
            return json.loads(self.read("bridge_state.json"))
        except ValueError:
            return {}

    def inbox(self):
        return [json.loads(line)["text"] for line in self.read("inbox.jsonl").splitlines()]

    def notes(self, word):
        return [line for line in self.read("ntfy.out").splitlines() if word in line]

    def opened(self):
        return self.fake.connections()

    def open_now(self):
        return [c for c in self.fake.connections() if c["closed"] is None]

    def history(self):
        return len(self.fake.calls("conversations.history"))

    def connected(self):
        return self.state_data().get("connected") and self.history() >= 1

    def cpu_seconds(self):
        fields = Path("/proc/%d/stat" % self.proc.pid).read_text().rsplit(")", 1)[1].split()
        return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")

    def stop(self, expect_clean=True):
        if self.proc and self.proc.poll() is None:
            started = time.monotonic()
            self.proc.send_signal(signal.SIGTERM)
            try:
                code = self.proc.wait(20)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                code = None
            if expect_clean:
                print("SIGTERM to exit: %.1f s" % (time.monotonic() - started))
                expect(code == 0, "SIGTERM で終了の値 0")
        self.fake.stop()

    def check_no_leak(self):
        text = self.read("bridge.log") + self.read("bridge_state.json") + (self.dir / "bridge.out").read_text()
        for bad in ("ws://", "ticket=", fake_slack.OWNER, fake_slack.fake_tokens()["app"],
                    fake_slack.fake_tokens()["bot"], "zzz-body", "Traceback"):
            expect(bad not in text, "記録と出力に %s の類が無い" % bad[:6])


def sock_flow(world):
    world.start()
    until(world.connected, what="つながって読む")
    hello_first = world.fake.calls("conversations.history")[0]["t"] >= world.opened()[0]["opened"]
    expect(hello_first, "読みはつないだ後")
    (world.state / "slow_accept").write_text("1.0")
    ts = world.fake.post(text="合図の文 zzz-body")["ts"]
    until(lambda: world.fake.acks(), what="受け取りの返事")
    accepted = float(world.read("accepted.log").split()[1])
    expect(world.fake.acks()[0]["t"] >= accepted - 0.01, "返事は accept が返った後")
    (world.state / "slow_accept").unlink()
    world.fake.emit(ts=ts)
    until(lambda: len(world.fake.acks()) == 2, what="2 度目の返事")
    until(lambda: world.fake.calls("reactions.add"), what="受け取りの印")
    expect(world.inbox() == ["合図の文 zzz-body"], "同じ合図 2 度でも渡すのは 1 度")
    # 切れる予告: 新しい方を張ってから古い方を閉じる → 読み直す
    reads = world.history()
    time.sleep(1.2)
    world.fake.disconnect(warning=True, delay=3)
    until(lambda: len(world.opened()) == 2 and world.opened()[0]["closed"], what="張り替え")
    first, second = world.opened()[:2]
    expect(second["opened"] <= first["closed"] and first["closed_by"] == "client",
           "新しいつなぎを先に張ってから古い方を閉じる")
    until(lambda: world.history() > reads, what="張り替えの後の読み")
    expect(len(world.open_now()) == 1, "つなぎは 1 本")
    # 予告なしの切れ: CPU を食い潰さずに張り直す
    world.fake.post(text="切れた間の文", emit=False)
    measured = Path("/proc/self/stat").exists()      # CPU の測りは /proc の在る所だけ
    cpu = world.cpu_seconds() if measured else 0.0
    started = time.monotonic()
    world.fake.disconnect(warning=False)
    until(lambda: len(world.opened()) == 3, what="張り直し")
    time.sleep(max(0, 8 - (time.monotonic() - started)))
    if measured:
        used = world.cpu_seconds() - cpu
        print("cpu in %.0f s around an abrupt cut: %.2f s" % (time.monotonic() - started, used))
        expect(used < 3.0, "予告なしの切れで CPU を使い切らない")
    until(lambda: "切れた間の文" in world.inbox(), what="切れた間の文")
    status = world.command("status")
    expect("running: yes" in status.stdout and "connected: yes" in status.stdout, "status")
    again = world.command("run")
    expect("already running" in again.stderr, "2 つ目は起きない")
    world.set_flags("off", "off")
    started = time.monotonic()
    until(lambda: not world.open_now(), what="off で閉じる")
    print("closed %.1f s after the flags went off" % (time.monotonic() - started))
    calls = len(world.fake.calls())
    time.sleep(3)
    expect(len(world.fake.calls()) == calls, "off の後の呼びは 0")
    world.set_flags("on", "on")
    until(lambda: len(world.open_now()) == 1, what="on で起こし直さずに戻る")
    world.stop()
    until(lambda: not [c for c in world.fake.connections() if c["closed"] is None], 5, "終わりで閉じる")
    world.check_no_leak()


def say(world, text):
    import slack_api as api
    return api.call("chat.postMessage", {"channel": fake_slack.DM, "text": text})["ts"]


def sock_stall_echo(world):
    world.start()
    until(world.connected, what="つながる")
    say(world, "陣の文 1")
    until(lambda: world.state_data().get("echo_seen"), what="自分の文の合図")
    world.fake.silent(mode="pong", future=True)
    say(world, "陣の文 2")
    started = time.monotonic()
    until(lambda: len(world.opened()) >= 2, what="合図が戻らなければ張り直す")
    print("reconnected %.1f s after the unanswered post" % (time.monotonic() - started))
    until(lambda: world.notes("合図が届いていません"), 40, "ntfy")
    time.sleep(8)
    expect(len(world.notes("合図が届いていません")) == 1, "ntfy は 1 通")
    expect(all(line.startswith("--no-slack\t") for line in world.read("ntfy.out").splitlines()),
           "ntfy は --no-slack で出す")
    world.stop()


def sock_stall_ping(world):
    world.start()
    until(world.connected, what="つながる")
    world.fake.silent(mode="nopong", future=True)
    until(lambda: len(world.opened()) >= 2, 30, "ping の途切れで張り直す")
    until(lambda: world.notes("止まっているようです") or world.notes("合図が届いていません"), 60, "ntfy")
    time.sleep(10)
    expect(len(world.notes("止まっているようです")) == 1, "ntfy は 1 通")
    print("connections: %d" % len(world.opened()))
    world.fake.silent(mode="off")
    until(lambda: world.notes("直りました"), 90, "直った知らせ")
    expect(len(world.notes("直りました")) == 1, "直った知らせは 1 通")
    world.stop()


def sock_stall_missed(world):
    world.start()
    until(world.connected, what="つながる")
    time.sleep(1.5)
    world.fake.silent(mode="pong", future=False)
    world.fake.post(text="合図の無い文", emit=False)
    time.sleep(2.5)
    world.fake.silent(mode="pong", future=True)
    world.fake.silent(mode="pong")
    # 定期の読みが回って、合図の無かった文を見つける
    until(lambda: "合図の無い文" in world.inbox(), what="定期の読み")
    until(lambda: len(world.opened()) >= 2, what="張り直し")
    until(lambda: world.notes("合図が届いていません"), 40, "ntfy")
    time.sleep(6)
    expect(len(world.notes("合図が届いていません")) == 1, "ntfy は 1 通")
    world.stop()


def sock_restart(world):
    world.start()
    until(world.connected, what="つながる")
    pid = world.proc.pid
    started = lambda: world.read("bridge.log").count(" started")
    # (1) 構文の通らない直しでは入れ替わらない
    api = world.root / "scripts" / "slack_api.py"
    good = api.read_text()
    api.write_text(good + "def broken(:\n")
    world.fake.disconnect(warning=True, delay=0.5)
    until(lambda: len(world.opened()) >= 2, what="張り替え")
    time.sleep(8)        # 入れ替わる時は、閉じに数秒かかる
    expect("reload=1" not in world.read("bridge.log") and started() == 1 and world.proc.poll() is None,
           "構文の通らない直しでは入れ替わらない")
    # (2) 通る直しは、つなぎ直しの時に入れ替わる(出陣の打ち直しなし)
    api.write_text(good + "\n# changed\n")
    time.sleep(1)
    world.fake.disconnect(warning=True, delay=0.5)
    until(lambda: started() == 2, what="入れ替わり")
    until(lambda: len(world.open_now()) == 1, what="入れ替わった後につながる")
    expect(world.proc.pid == pid and world.proc.poll() is None, "同じ process のまま入れ替わる")
    # (3) 作り直しても戻らなければ process ごと起き直す
    world.fake.respond("apps.connections.open", [{"error": "internal_error", "repeat": -1}])
    world.fake.disconnect(warning=False)
    until(lambda: "restart_for_stall" in world.read("bridge.log"), 60, "起き直し")
    until(lambda: started() == 3, what="起き直し")
    expect(world.proc.pid == pid and world.proc.poll() is None, "起き直しても process は 1 つ")
    expect("already running" not in (world.dir / "bridge.out").read_text(), "錠は引き継がれる")
    world.stop()


def proc_off(world):
    world.start()
    time.sleep(4)
    expect(world.proc.poll() is None, "動き続ける")
    expect(not world.fake.calls() and not world.fake.connections(), "旗 off: Slack への呼び 0")
    started = time.monotonic()
    status = world.command("status")
    print("status took %.2f s" % (time.monotonic() - started))
    expect(time.monotonic() - started < 1 and "running: yes" in status.stdout, "status は 1 秒以内")
    once = world.command("once", "--source=manual")
    expect(once.returncode == 0 and (world.state / "read_request").exists(), "once は動いている run に頼む")
    expect(not world.fake.calls(), "呼びは 0 のまま")
    world.stop()
    expect(world.command("once", "--source=boot").returncode == 0, "once(off)は 0")
    expect(not world.fake.calls(), "旗 off の once も呼び 0")
    expect(world.command("nonsense").returncode == 2, "知らない打ち方は 2")


def proc_once(world):
    result = world.command("once", "--source=boot")
    expect(result.returncode == 0 and world.history() == 1, "once は 1 回読む: %s" % result.stdout.strip())
    result = world.command("once", "--source=boot")
    expect(world.history() == 1, "直後の once(boot)は上限の内(読まない)")
    result = world.command("once", "--source=manual")
    expect(result.returncode == 0 and world.history() == 2, "once(manual)は読む")
    world.fake.stop()


def proc_no_sdk(world):
    world.start()
    until(lambda: world.notes("部品が使えない"), what="知らせ")
    (world.state / "pending").write_text("x")
    until(lambda: "post-pending" in world.read("post.log"), what="送りの回り")
    time.sleep(3)
    expect(len(world.notes("部品が使えない")) == 1, "1 度だけ知らせる")
    expect(not world.fake.calls() and not world.fake.connections(), "受けは止める")
    world.stop()


def proc_bad_post(world):
    """軍師の形: 送る部品を壊した本物の process。知らせと記録が出て、直せば送りが戻る。"""
    part = world.root / "scripts" / "slack_post.py"
    part.write_text("raise RuntimeError('broken part')\n")
    (world.state / "pending").write_text("x")
    world.start()
    until(lambda: world.notes("送る部品が読み込めない"), what="知らせ")
    expect("post_unavailable error=RuntimeError" in world.read("bridge.log"), "型の名の記録")
    time.sleep(3)
    expect(len(world.notes("送る部品が読み込めない")) == 1, "知らせは 1 通")
    expect(not world.read("post.log"), "読めない間は送らない")
    part.write_text(STUB_POST)
    until(lambda: "post-pending" in world.read("post.log"), what="直すと送りが戻る")
    world.stop()


def proc_once_drain(world):
    """once は、受けた文を将軍の受け箱へ渡し終えてから終わる。止まっていた知らせも出す。"""
    result = world.command("once", "--source=boot")
    expect(result.returncode == 0, "1 回目: %s" % result.stdout.strip())
    world.fake.post(text="once で渡す文", emit=False)
    (world.state / "slow_drain").write_text("2.0")
    result = world.command("once", "--source=manual")
    expect(result.returncode == 0 and world.inbox() == ["once で渡す文"],
           "終わった時には渡っている: %s" % world.inbox())
    data = world.state_data()
    data["last_ok_read"] -= 10 * 86400
    (world.state / "bridge_state.json").write_text(json.dumps(data))
    result = world.command("once", "--source=manual")
    expect(result.returncode == 0 and len(world.notes("7 日を超えました")) == 1,
           "once でも 7 日超の知らせが出る")
    world.fake.stop()


def proc_tick_fail(world):
    """回りが落ち続けたら ntfy(状態の file が書けない形)。"""
    (world.state / "bridge_state.json").mkdir()
    world.start()
    until(lambda: world.notes("うまく動いていません"), 30, "知らせ")
    time.sleep(8)
    expect(len(world.notes("うまく動いていません")) == 1, "知らせは 1 通")
    expect("tick_failed" in world.read("bridge.log") and world.proc.poll() is None, "回りは続く")
    world.stop(expect_clean=False)    # 止める時の状態の書きも失敗するので、終了の値は問わない


# sock_flow の ping の間は本番と同じ 5 秒(1 秒だと部品が自分で早く気づき、予告なしの切れの守りを試せない)
PROCESS = {"sock_flow": {"debug": True, "tune": {"ping_interval": 5}}, "sock_stall_echo": {}, "sock_stall_ping": {},
           "sock_stall_missed": {"tune": {"periodic": 8}},
           "sock_restart": {"tune": {"restart_after": 8, "stall_notify": 4}},
           "proc_off": {"send": "off", "receive": "off", "sdk": False},
           "proc_once": {"sdk": False}, "proc_no_sdk": {"sdk": False},
           "proc_bad_post": {"tune": {"sdk_retry": 2}}, "proc_once_drain": {"sdk": False},
           "proc_tick_fail": {"sdk": False, "tune": {"stall_notify": 4}}}


def main():
    directory, name = Path(sys.argv[1]), sys.argv[2]
    if name in PROCESS:
        world = Process(directory, **PROCESS[name])
        try:
            globals()[name](world)
        finally:
            if world.proc and world.proc.poll() is None:
                world.proc.kill()
                print((directory / "bridge.out").read_text()[-2000:])
                print(world.read("bridge.log")[-3000:])
        return
    if name == "table":
        table(lambda i: World(directory / str(i)))
        return
    kwargs = {}
    if name in ("off_zero",):
        kwargs = {"send": "off", "receive": "off"}
    if name in ("no_keys", "send_only_keys"):
        kwargs = {"secrets": False}
    world = World(directory, **kwargs)
    try:
        if name.startswith("crash:"):
            crash(world, name.split(":", 1)[1])
        else:
            globals()[name](world)
    finally:
        world.stop()


if __name__ == "__main__":
    main()
