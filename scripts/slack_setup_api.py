#!/usr/bin/env python3
"""slack_setup.sh が使う Slack の呼び口 (cmd_556)。

共通の口 slack_api.py は「設定の file に在る鍵」で呼ぶ。鍵の手は file に入れる前の鍵と、file に残さない
試しの鍵で呼ぶので、鍵を標準入力で受けるこの小さな口を別に持つ。

守り:
  - 鍵と番号は標準入力でだけ受ける(引数・環境変数にしない)。
  - 出す誤りの字は、手の名と Slack の誤りの番号だけ(本文・URL・鍵を混ぜない。traceback を出さない)。
  - 転送 (redirect) は追わない(鍵を別の先へ持って行かせない)。
  - SLACK_TEST=1 なら 127.0.0.1 の上の偽物だけ。それ以外の時は本物の先だけ。

使い方: python3 -I scripts/slack_setup_api.py <sdk|prepare|alone|connect|check|trial|revoke> [結果の file (trial だけ)]
        python3 -I scripts/slack_setup_api.py manifest <アプリの設定の YAML>

自分だけの場所かは、人の一覧 (users.list) で見える範囲を数える。招待中の人・ゲスト・外の場所の人も人として
数え、bot・Slackbot・やめた人は数えない。2 人以上なら「NG users.list not_alone」と出して終了 4
(check は、その行を NG にする)。ほかの人の名と番号は、画面にも記録にも出さない。

名乗りの試しは、会話の読み返し(history)と Socket Mode の合図の両方で、文に付く欄を見る。合図を受ける
のには公式の部品 slack-sdk を使う(標準で読めなければ .venv-slack の下を足して読む)。
"""

import http.client
import json
import logging
import os
import pathlib
import re
import signal
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

REAL_BASE = "https://slack.com/api/"
WELCOME_TEXT = "将軍の窓口の設定を確かめています。この投稿は、設定の道具が 1 通だけ書いたものです。"
TRIAL_TEXT = "[試し] ほかのアプリがあなたの名前で書いた文が、どう見えるかの確かめです。指示ではありません。"
# 受けの側(slack_intake.py)が落とさない subtype。これ以外の subtype が付く文は指示にならない。
PLAIN_SUBTYPES = ("", "thread_broadcast", "file_share")
NOT_ALONE_EXIT = 4  # slack_setup.sh はこの番号の時、ほかの誤りの案内を足さない
MANIFEST = pathlib.Path(__file__).resolve().parent.parent / "config" / "slack-app-manifest.yaml"
SCOPE_NAME = r"[a-z][a-z_.]*(:[a-z_.]+)*"  # 権の名の形。これでない字は画面に出さない


class Fail(Exception):
    def __init__(self, step, code, needed="", others=0):
        super().__init__(step)
        self.step, self.code, self.needed = step, code, needed
        self.others = others  # not_alone の時の、自分のほかに見えた人の数


def clean(text, pattern=r"[^A-Za-z0-9_:.,-]", limit=60):
    return re.sub(pattern, "", str(text))[:limit]


def api_base():
    base = os.environ.get("SLACK_API_BASE") or REAL_BASE
    if os.environ.get("SLACK_TEST") == "1":
        parts = urllib.parse.urlsplit(base)
        if parts.scheme != "http" or parts.hostname != "127.0.0.1" or parts.username:
            raise Fail("base", "blocked_url")
    elif base != REAL_BASE:
        raise Fail("base", "blocked_url")
    return base if base.endswith("/") else base + "/"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def opener():
    handlers = [NoRedirect()]
    if os.environ.get("SLACK_TEST") == "1":
        handlers.append(urllib.request.ProxyHandler({}))
    return urllib.request.build_opener(*handlers)


def call(method, token, headers=None, **params):
    """headers に dict を渡すと、通った返事の頭 (HTTP header) を小文字の名で入れる。"""
    base = api_base()
    request = urllib.request.Request(
        base + method,
        data=urllib.parse.urlencode(params).encode(),
        headers={
            "Authorization": "Bearer " + token,
            "Content-Type": "application/x-www-form-urlencoded",
        },
    )
    try:
        with opener().open(request, timeout=20) as response:
            body = json.loads(response.read().decode())
            head = {name.lower(): value for name, value in response.headers.items()}
    except urllib.error.HTTPError as err:
        raise Fail(method, "ratelimited" if err.code == 429 else "http_%d" % err.code) from None
    except (urllib.error.URLError, http.client.HTTPException, OSError, ValueError):   # 途中で切れた返事も
        raise Fail(method, "unreachable") from None
    if not isinstance(body, dict) or body.get("ok") is not True:
        body = body if isinstance(body, dict) else {}
        raise Fail(method, clean(body.get("error", "unknown")), clean(body.get("needed", "")))
    if headers is not None:
        headers.update(head)
    return body


def read_values(count):
    values = []
    for _ in range(count):
        line = sys.stdin.readline().rstrip("\n")
        if not re.fullmatch(r"[A-Za-z0-9-]{1,300}", line):
            raise Fail("input", "bad_value")
        values.append(line)
    return values


def humans(bot):
    found, cursor = [], ""
    for _ in range(20):
        body = call("users.list", bot, limit=200, cursor=cursor)
        for user in body.get("members", []):
            # is_app_user は「呼んだアプリを認めた利用者」の印で、bot の印ではない(入れた本人に付き得る)
            # 招待中 (is_invited_user)・ゲスト (is_restricted・is_ultra_restricted)・外の場所の人 (is_stranger)
            # は落とさない(人として数える)
            if user.get("deleted") or user.get("is_bot"):
                continue
            if user.get("id") == "USLACKBOT":
                continue
            found.append(user)
        cursor = (body.get("response_metadata") or {}).get("next_cursor", "")
        if not cursor:
            return found
    raise Fail("users.list", "too_many_pages")


def only_one(people):
    """見える人がちょうど 1 人ならその人。そうでなければ止める。"""
    if not people:
        raise Fail("users.list", "owner_not_found")
    if len(people) > 1:  # この番号が「本人」の元になる。2 人以上は選ばずに止める
        raise Fail("users.list", "not_alone", others=len(people) - 1)
    return people[0]


def not_alone_text(others):
    return ("この Slack の場所に、ご自分のほかの人が %d 人見えます(招待中の人とゲストを含みます)。"
            "設定の file には何も足していません。\n"
            "違う場所(会社の Slack など)を選んでいないかを見て、陣に知らせてください。"
            "名前や画面の写真は送らないでください。" % others)


def display_name(user):
    profile = user.get("profile") or {}
    name = (profile.get("display_name") or profile.get("real_name")
            or user.get("real_name") or user.get("name") or "")
    return "".join(ch for ch in str(name) if ch.isprintable())[:80]


def prepare():
    bot, app = read_values(2)
    who = call("auth.test", bot)
    call("apps.connections.open", app)  # 返る接続先の URL は使わず、出さない
    person = only_one(humans(bot))
    print("team_id=" + clean(who.get("team_id", "")))
    print("owner_id=" + clean(person.get("id", "")))
    print("owner_name=" + display_name(person))


def alone():
    """試しだけの時に、鍵を聞く前に見る。"""
    only_one(humans(read_values(1)[0]))


def open_dm(bot, owner):
    channel = (call("conversations.open", bot, users=owner).get("channel") or {}).get("id", "")
    if not re.fullmatch(r"D[A-Z0-9]{1,30}", channel):
        raise Fail("conversations.open", "no_channel")
    return channel


def connect():
    bot, owner = read_values(2)
    channel = open_dm(bot, owner)
    call("conversations.history", bot, channel=channel, limit=1)
    call("chat.postMessage", bot, channel=channel, text=WELCOME_TEXT)
    print("channel_id=" + channel)


def load_manifest(path):
    """アプリの設定の YAML を読む。読めない・崩れている時は Fail。"""
    try:
        import yaml
    except ImportError:
        raise Fail("manifest", "yaml_not_installed") from None
    try:
        with open(path, encoding="utf-8") as handle:
            data = yaml.safe_load(handle)
        if not isinstance(data, dict):
            raise ValueError
        json.dumps(data, allow_nan=False)  # JSON にできない値(日付など)が在れば、ここで止める
    except (OSError, ValueError, TypeError, yaml.YAMLError):
        raise Fail("manifest", "unreadable") from None
    return data


def print_manifest(path):
    """貼り先(「From a manifest」の JSON の欄)の形にして出す。正本は YAML のまま。"""
    try:
        data = load_manifest(path)
    except Fail as err:
        why = ("PyYAML(python の YAML の部品)が読めないので" if err.code == "yaml_not_installed"
               else "アプリの設定の file が読めないか YAML が崩れているので")
        print("止めました: %s、アプリの設定を出せません。" % why, file=sys.stderr)
        return 1
    print(json.dumps(data, indent=2))  # ASCII だけ・key の順は YAML のまま
    return 0


def scope_difference(granted):
    """返事の頭の権の一覧と、アプリの設定の bot の権を比べる。同じなら空の字。"""
    try:
        wanted = set(load_manifest(MANIFEST)["oauth_config"]["scopes"]["bot"])
    except (KeyError, TypeError):
        raise Fail("manifest", "no_bot_scopes") from None

    def names(scopes):
        return ",".join(clean(s) if re.fullmatch(SCOPE_NAME, s) else "(読めない名)" for s in sorted(scopes))

    parts = []
    if wanted - granted:
        parts.append("足りない権: " + names(wanted - granted))
    if granted - wanted:
        parts.append("余る権: " + names(granted - wanted))
    return " / ".join(parts)


def check():
    bot, app, owner, team, channel = read_values(5)
    bad = []

    def item(label, func):
        note = ""
        try:
            problem = func()
        except Fail as err:
            problem = err.code + (" needed=" + err.needed if err.needed else "")
            if err.code == "not_alone":
                note = not_alone_text(err.others)
        print(("OK  " if not problem else "NG  ") + label + ("" if not problem else " (" + problem + ")"))
        if note:
            print(note)
        if problem:
            bad.append(label)

    seen_head = {}
    item("bot の鍵でつながる・場所の番号が合う",
         lambda: "" if call("auth.test", bot, headers=seen_head).get("team_id") == team else "team_mismatch")
    # 権の一覧は、上の auth.test の返事の頭 x-oauth-scopes から読む
    granted = {s.strip() for s in seen_head.get("x-oauth-scopes", "").split(",") if s.strip()}
    if granted:
        item("bot の権が、アプリの設定(config/slack-app-manifest.yaml)と同じ", lambda: scope_difference(granted))
    else:
        print("--  権の一覧は、Slack の返事に無いので見ていません。")
    item("app の鍵で受けの接続先が取れる", lambda: call("apps.connections.open", app) and "")
    item("利用者の番号が、この場所の人を指す",
         lambda: "" if any(u.get("id") == owner for u in humans(bot)) else "owner_mismatch")
    item("この場所に、ほかの人が見えない", lambda: only_one(humans(bot)) and "")
    item("会話の番号が合う", lambda: "" if open_dm(bot, owner) == channel else "channel_mismatch")
    item("会話を読める", lambda: call("conversations.history", bot, channel=channel, limit=1) and "")
    item("受けの部品(slack-sdk)が読める", lambda: load_sdk() and "")
    print("--  書く権 (chat:write) は、書かないと確かめられないので見ていません。")
    return 1 if bad else 0


def load_sdk():
    # scripts/slack_env_setup.sh と同じ読み方: 今の python の版の site-packages を頭に足す
    site = (pathlib.Path(__file__).resolve().parent.parent / ".venv-slack" / "lib"
            / ("python%d.%d" % sys.version_info[:2]) / "site-packages")
    if site.is_dir() and str(site) not in sys.path:
        sys.path.insert(0, str(site))
    try:
        from slack_sdk.socket_mode import SocketModeClient
        from slack_sdk.socket_mode.response import SocketModeResponse
        from slack_sdk.web import WebClient
    except ImportError:
        raise Fail("sdk", "not_installed") from None
    return SocketModeClient, SocketModeResponse, WebClient


def quiet_logger():
    """部品の記録は本文や接続先を含むので、どこへも出さない。"""
    logger = logging.getLogger("slack_setup.quiet")
    logger.propagate = False
    logger.handlers = [logging.NullHandler()]
    return logger


def check_socket_url(url):
    parts = urllib.parse.urlsplit(str(url))
    if os.environ.get("SLACK_TEST") == "1":
        good = parts.scheme == "ws" and parts.hostname == "127.0.0.1"
    else:
        good = parts.scheme == "wss" and str(parts.hostname).endswith(".slack.com")
    if not good or parts.username:
        raise Fail("socket", "blocked_url")


def wait_seconds(default):
    if os.environ.get("SLACK_TEST") == "1":
        return float(os.environ.get("SLACK_TEST_TIMEOUT", "5"))
    return default


class Listener:
    """試しの間だけ合図を受ける。受け取りの返事をして、この会話の文だけを控える。"""

    def __init__(self, app_token, channel):
        SocketModeClient, self.response, WebClient = load_sdk()
        self.channel, self.events = channel, {}
        self.ready, self.arrived = threading.Event(), threading.Condition()
        logger = quiet_logger()
        web = WebClient(base_url=api_base(), logger=logger)
        self.client = SocketModeClient(app_token=app_token, web_client=web, logger=logger)
        self.client.on_message_listeners.append(self.raw)
        self.client.socket_mode_request_listeners.append(self.request)
        try:
            url = self.client.issue_new_wss_url()
            check_socket_url(url)
            self.client.wss_uri = url
            self.client.connect()
            if not self.ready.wait(wait_seconds(15)):
                raise Fail("socket", "no_hello")
        except Fail:
            self.close()
            raise
        except Exception:  # 部品の例外の字には接続先が混じり得る
            self.close()
            raise Fail("socket", "connect_failed") from None

    def raw(self, message):
        try:
            if json.loads(message).get("type") == "hello":
                self.ready.set()
        except (ValueError, AttributeError, TypeError):
            pass

    def request(self, client, request):
        try:
            client.send_socket_mode_response(self.response(envelope_id=request.envelope_id))
            event = (request.payload or {}).get("event") or {}
            if event.get("type") == "message" and event.get("channel") == self.channel:
                with self.arrived:
                    self.events[event.get("ts")] = event
                    self.arrived.notify_all()
        except Exception:  # 部品に投げ返すと、本文ごと記録され得る
            pass

    def wait_for(self, ts):
        with self.arrived:
            self.arrived.wait_for(lambda: ts in self.events, wait_seconds(30))
            return self.events.get(ts)

    def close(self):
        try:
            self.client.close()
        except Exception:
            pass


def marks(message):
    return {
        "has_bot_id": bool(message.get("bot_id")),
        "has_app_id": bool(message.get("app_id")),
        "has_bot_profile": bool(message.get("bot_profile")),
        "subtype": clean(message.get("subtype", ""), r"[^a-z_]", 40),
    }


def judge(found):
    """受けの側の決めと同じ: 印が 1 つでも在れば指示にならない = 見分けられる。"""
    if found["has_bot_id"] or found["has_app_id"] or found["has_bot_profile"]:
        return "distinguishable"
    if found["subtype"] not in PLAIN_SUBTYPES:
        return "distinguishable"
    return "not_distinguishable"


def read_back(bot, channel, ts):
    pause = 0.0 if os.environ.get("SLACK_TEST") == "1" else 2.0
    for attempt in range(3):
        if attempt:
            time.sleep(pause)
        messages = call("conversations.history", bot, channel=channel, limit=20).get("messages", [])
        if any(m.get("ts") == ts for m in messages):
            return messages
    raise Fail("conversations.history", "trial_message_not_found")


def revoke(user_token):
    """試しの鍵を無効にする。無効になったと確かめられた時だけ True。"""
    try:
        if call("auth.revoke", user_token).get("revoked") is not True:
            return False
    except Fail as err:
        return err.code in ("token_revoked", "invalid_auth")
    try:
        call("auth.test", user_token)
    except Fail as err:
        return err.code in ("token_revoked", "invalid_auth", "account_inactive")
    return False


def stop_on_signal(signum, frame):
    raise KeyboardInterrupt


def seen(message, owner):
    """1 つの道で見えた欄と、その道だけでの判じ。"""
    found = marks(message)
    found["user_is_owner"] = message.get("user") == owner
    # 利用者の番号が本人でない文は、受けの側が落とす = 見分けられる
    found["verdict"] = judge(found) if found["user_is_owner"] else "distinguishable"
    return found


def combine(history, socket_event):
    """どちらかで見分けられなければ、見分けられないと扱う。片方でも見ていなければ、分からない。"""
    verdicts = [found["verdict"] if found else "unknown" for found in (history, socket_event)]
    if "not_distinguishable" in verdicts:
        return "not_distinguishable"
    if verdicts == ["distinguishable", "distinguishable"]:
        return "distinguishable"
    return "unknown"


def trial(result_path):
    user_token, bot, app, owner, team, channel = read_values(6)
    result = {
        "at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "verdict": "unknown",
        "posted": False,
        "user_is_owner": False,
        "revoked": False,
        "history": None,
        "socket": None,
        "same_marks": None,
        "control": None,
        "error": "",
    }
    interrupted, listener = False, None
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, stop_on_signal)
    try:
        who = call("auth.test", user_token)
        result["user_is_owner"] = who.get("user_id") == owner and who.get("team_id") == team
        if not result["user_is_owner"]:
            raise Fail("auth.test", "not_your_key")
        try:
            listener = Listener(app, channel)
        except Fail as err:  # 合図が受けられなくても、読み返しの欄は見ておく
            result["error"] = err.step + " " + err.code
        ts = call("chat.postMessage", user_token, channel=channel, text=TRIAL_TEXT).get("ts", "")
        result["posted"] = True
        messages = read_back(bot, channel, ts)
        result["history"] = seen(next(m for m in messages if m.get("ts") == ts), owner)
        # 対照: 手で書いた(試しより前の)文が在れば、その欄も残す
        for m in messages:
            if m.get("ts") != ts and m.get("user") == owner:
                result["control"] = marks(m)
                break
        if listener:
            event = listener.wait_for(ts)
            if event:
                result["socket"] = seen(event, owner)
                result["same_marks"] = all(
                    result["socket"][key] == result["history"][key]
                    for key in ("has_bot_id", "has_app_id", "has_bot_profile", "subtype"))
            else:
                result["error"] = "socket no_event"
    except Fail as err:
        result["error"] = err.step + " " + err.code
    except KeyboardInterrupt:
        result["error"] = "interrupted"
        interrupted = True
    finally:
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, signal.SIG_IGN)
        # どの道を通っても、試しの鍵は無効にする
        result["revoked"] = revoke(user_token)
        if listener:
            listener.close()
        result["verdict"] = combine(result["history"], result["socket"])
        saved = save(result_path, result)
        report(result, saved)
    if interrupted:
        return 130
    if not result["revoked"]:
        return 3
    return 0 if result["verdict"] != "unknown" else 1


def save(path, result):
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as handle:
            json.dump(result, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        return True
    except OSError:
        return False


def report_revoke(revoked):
    if revoked:
        print("試しの鍵は、無効にしました(もう使えないことを確かめました)。")
    else:
        print("!!! 試しの鍵を無効にできたか確かめられません。")
        print("!!! 今すぐ https://api.slack.com/apps で shogun-trial を開き、Delete App で消してください。")


def revoke_only():
    """試しの途中で slack_setup.sh が止められた時の後始末。鍵は標準入力だけで受ける。"""
    user_token = read_values(1)[0]
    revoked = revoke(user_token)
    report_revoke(revoked)
    return 0 if revoked else 3


def report(result, saved):
    words = {"distinguishable": "印が付く", "not_distinguishable": "印が無い"}
    print("")
    for label, found in (("読み返し", result["history"]), ("合図", result["socket"])):
        print("  " + label + " で見た文: " + (words[found["verdict"]] if found else "見られませんでした"))
    print("試しの結果: " + {
        "distinguishable": "見分けられます(試したアプリの文には印が付きました)。",
        "not_distinguishable": "見分けられません(あなたが書いた文と同じに見えます)。受けは on にしません。",
        "unknown": "分かりませんでした(" + result["error"] + ")。受けは on にしません。",
    }[result["verdict"]])
    report_revoke(result["revoked"])
    if not saved:
        print("注意: 結果を file に残せませんでした。上の 2 行を陣に伝えてください。")


def main(argv):
    command = argv[1] if len(argv) > 1 else ""
    try:
        if command == "sdk" and len(argv) == 2:
            load_sdk()
        elif command == "prepare" and len(argv) == 2:
            prepare()
        elif command == "alone" and len(argv) == 2:
            alone()
        elif command == "connect" and len(argv) == 2:
            connect()
        elif command == "check" and len(argv) == 2:
            return check()
        elif command == "revoke" and len(argv) == 2:
            return revoke_only()
        elif command == "manifest" and len(argv) == 3:
            return print_manifest(argv[2])
        elif command == "trial" and len(argv) == 3:
            return trial(argv[2])
        else:
            print("usage: slack_setup_api.py sdk|prepare|alone|connect|check|trial|revoke|manifest", file=sys.stderr)
            return 2
    except Fail as err:
        extra = " needed=" + err.needed if err.needed else ""
        print("NG %s %s%s" % (err.step, err.code, extra), file=sys.stderr)
        if err.code == "not_alone":
            print(not_alone_text(err.others), file=sys.stderr)
            return NOT_ALONE_EXIT
        return 1
    except KeyboardInterrupt:
        return 130
    except Exception as err:  # 値が混じり得る字や traceback を出さない
        print("NG internal " + type(err).__name__, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
