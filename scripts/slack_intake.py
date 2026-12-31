#!/usr/bin/env python3
"""Slack の文を確かめて、将軍の inbox へ 1 度だけ渡す(cmd_556 部品 B)。

  accept(event, source) -> bool  文を控え(logs/slack/spool.jsonl)に足して fsync する。もう在る番号なら False
  drain() -> int                 まだ渡していない文を古い順に確かめ、queue/inbox/shogun.yaml へ書く。
                                 書いた後も、将軍が既読にするか 10 分たつまでは残っているかを見直す
  pending() -> int               drain を呼ぶ用が残っている件数(旗が off でも、在る分は呼んで渡し切る)。
                                 出していない知らせが残る時も 1 を足す
accept は ntfy を待たない(知らせは印だけ残し、drain が出す)。
試験の時(SLACK_TEST が "" と "0" の他)は、SLACK_QUEUE_DIR と SLACK_STATE_DIR の 2 つを指していなければ、
accept・drain・pending は何も書かずに TestDirsRequired を上げる(コマンドは終了コード 3)。

A(slack_bridge.py)は event に channel(会話の番号)と team(場所の番号)を必ず入れる。
コマンド: slack_intake.py drain / status / accept --source=socket|read < 1 行の JSON(accept は SLACK_TEST=1 の時だけ)

控えだけが本文を持つ(権 600・殿の文でない物の本文は書かない)。記録(logs/slack/intake.log)は刻・ts・種類・件数だけ。
accept は標準の部品だけで動く。drain は PyYAML が要るので、無い python から呼ばれたら .venv の python で打ち直す。
"""
import datetime
import fcntl
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unicodedata
from decimal import Decimal
from contextlib import contextmanager
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))  # python3 -I は自分の dir を path に入れない

KEEP_DAYS = 30
CONFIRM_SEC = 600      # 書いた後、残っているかを見直す間
STUCK_SEC = 600        # これだけ渡せなければ知らせる
LATE_SEC = 1800        # これより遅れて渡す時は、書かれた刻を添える
RETRY_SEC = 600        # 印の知らせを送れなかった時、次に試すまで
SOURCES = ("socket", "read")

# 本人の文として通す subtype(ふつうの返事の類)。ほかは全部渡さない(編集・削除・参加の知らせ・bot の文など)
OK_SUBTYPES = ("", "thread_broadcast", "file_share")
CHANGE_SUBTYPES = ("message_changed", "message_deleted")
APP_MARKS = ("bot_id", "app_id", "bot_profile")

# ---- 用件を閉じる返事の形(一覧はここだけ) --------------------------------------
# close_on=answer: 全体(NFKC の後、外の空白と末の 。.! を除いた字)がこの形の時だけ。choice = 選ぶ印
_PLEASE = r"お願い(?:します|いたします)"
ANSWER_FORM = re.compile(
    r"(?:(?P<choice>[A-Ea-e1-9])(?:で)?|はい|いいえ|それで)(?:[、, ]*%s)?|%s" % (_PLEASE, _PLEASE))
# close_on=done: 全体が済みの言だけ。どれも scripts/lord_reports.sh の済みの言を含む形にする
# (「完了」「やりました」は今の sweep が済みと読まないので入れない=将軍が読んで閉じる)
DONE_FORM = re.compile(
    r"(?:はい[、, ]*)?(?:(?:打ち)?済み(?:です|ました)?|済んだよ?|打ったよ?|入れたよ?|付けたよ?|押したよ?|Import した|据えた)")
_TAIL = "。．.!！ \t\r\n　"
# -----------------------------------------------------------------------------

LR_RE = re.compile(r"(?<![A-Za-z0-9_])lr_[0-9]{8}_[0-9]{6}_[0-9]{4}(?![A-Za-z0-9_])")
LR_ANY = re.compile(r"lr_(?=[0-9]{8})")
TS_RE = re.compile(r"[0-9]{1,12}\.[0-9]{1,9}")


class TestDirsRequired(RuntimeError):
    pass


def require_test_dirs():
    """試験の時は、2 つの置き場を指していなければ、何も書く前に断る(陣の実物の queue・logs へ書かない)。"""
    # 共通の口(slack_api)と同じ: "" と "0" の他は、書き損じも試験の側。試験の印(NTFY_DRY_RUN 等)だけでも同じ
    import slack_api
    if os.environ.get("SLACK_TEST", "") in ("", "0") and not slack_api._test_marker():
        return
    if not (os.environ.get("SLACK_QUEUE_DIR") and os.environ.get("SLACK_STATE_DIR")):
        raise TestDirsRequired("試験の時は SLACK_QUEUE_DIR と SLACK_STATE_DIR の 2 つを指す")


def state_dir():
    return Path(os.environ.get("SLACK_STATE_DIR") or ROOT / "logs" / "slack")


def queue_dir():
    return Path(os.environ.get("SLACK_QUEUE_DIR") or ROOT / "queue")


def now():
    try:
        return float(os.environ["SLACK_INTAKE_NOW"]) if os.environ.get("SLACK_TEST") == "1" else time.time()
    except (KeyError, ValueError):
        return time.time()


def log(kind, ts="-", count=1):
    try:
        state_dir().mkdir(parents=True, exist_ok=True)
        with open(state_dir() / "intake.log", "a", encoding="utf-8") as f:
            f.write("%s %s ts=%s n=%d\n" % (datetime.datetime.now().strftime("%Y-%m-%dT%H:%M:%S"), kind, ts, count))
    except OSError:
        pass


def crash_point(name):
    """試験用: SLACK_TEST=1 の時だけ、名指した所で後始末なしに落ちる。"""
    if os.environ.get("SLACK_TEST") == "1" and os.environ.get("SLACK_INTAKE_CRASH") == name:
        os._exit(70)


def hold_point(name):
    """試験用: SLACK_TEST=1 の時だけ、名指した所で file が消えるまで待つ(上限 10 秒)。"""
    path = os.environ.get("SLACK_INTAKE_HOLD_" + name.upper()) if os.environ.get("SLACK_TEST") == "1" else None
    end = time.monotonic() + 10
    while path and os.path.exists(path) and time.monotonic() < end:
        time.sleep(0.05)


def fsync_dir(path):
    fd = os.open(str(path), os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def replace_file(path, text, mode):
    """同じ dir の一時の file → fsync → 置き換え。"""
    path = Path(path)
    fd, tmp = tempfile.mkstemp(prefix=".slack_intake.", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
            os.fchmod(f.fileno(), mode)
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        crash_point("before_replace")
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    fsync_dir(path.parent)


@contextmanager
def flocked(path):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


# ---- 控え(spool) ------------------------------------------------------------
# 1 行 = {"k": 会話:ts, "st": new|sent|done|drop, "at": epoch, "src": ..., "ev": 文, "why": 訳, "sum": 字の sha256}
# 直した字の行は "of"(元の投稿の ts)と "ets"(直した刻)も持つ。新しい字そのものは残さない

def spool_path():
    return state_dir() / "spool.jsonl"


def spool_read():
    try:
        with open(spool_path(), "rb") as f:
            raw = f.read()
    except FileNotFoundError:
        return [], False
    rows = []
    for line in raw.split(b"\n"):
        if not line.strip():
            continue
        try:
            row = json.loads(line.decode("utf-8"))
            row["k"], row["st"]
        except (ValueError, KeyError, TypeError):
            log("spool_broken_line")  # 書きかけで落ちた行。accept が返っていないので、Slack が送り直す
            continue
        rows.append(row)
    return rows, bool(raw) and not raw.endswith(b"\n")


def dumps(row):
    return json.dumps(row, ensure_ascii=True, separators=(",", ":")) + "\n"  # ASCII だけ=行が割れない


def spool_write(rows):
    replace_file(spool_path(), "".join(dumps(r) for r in rows), 0o600)


def change_record(event):
    """編集・削除の合図は、新しい字を控えに残さない。字が変わったかと、元の番号だけを残す。"""
    prev = event.get("previous_message") or {}
    new = event.get("message") or {}
    deleted = event.get("subtype") == "message_deleted"
    orig = (event.get("deleted_ts") or prev.get("ts")) if deleted else (new.get("ts") or prev.get("ts"))
    changed = deleted or new.get("subtype") == "tombstone" or new.get("text") != prev.get("text")
    keep = {k: event.get(k) for k in ("type", "subtype", "channel", "team", "ts")}
    keep.update(orig=orig, changed=bool(changed), deleted=deleted or new.get("subtype") == "tombstone",
                user=(prev.get("user") or new.get("user")))
    return keep


def text_sum(message):
    return hashlib.sha256(plain_text(str(message.get("text") or "")).encode("utf-8")).hexdigest()


def edit_stamp(message):
    """直した印(edited)の刻。無い・形が違う物は None。"""
    edited = message.get("edited")
    ts = edited.get("ts") if isinstance(edited, dict) else None
    return ts if isinstance(ts, str) and TS_RE.fullmatch(ts) else None


def known_edit(rows, channel, orig):
    """投稿 orig の、陣が知っている一番新しい字: (直した刻 | None, 字の sha256 | None)。"""
    edits = [r for r in rows if r.get("of") == orig and r["k"].startswith(channel + ":")]
    if edits:
        last = max(edits, key=lambda r: Decimal(r["ets"]))
        return Decimal(last["ets"]), last.get("sum")
    first = next((r for r in rows if r["k"] == "%s:%s" % (channel, orig)), {})
    return None, first.get("sum")


def spool_add(row, torn):
    """1 行を足して fsync する(spool の錠を持って呼ぶ)。"""
    fresh = not spool_path().exists()
    fd = os.open(str(spool_path()), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    try:
        os.fchmod(fd, 0o600)
        data = (("\n" if torn else "") + dumps(row)).encode("ascii")
        while data:
            data = data[os.write(fd, data):]
        os.fsync(fd)
    finally:
        os.close(fd)
    if fresh:
        fsync_dir(state_dir())


def note_read_edit(rows, torn, event, channel):
    """読みで返った、もう在る番号の文。直した印が在り、知っている字と違えば、直しの行を 1 つ足す。
    合図で知った直しは known_edit に在るので、2 度は足さない。"""
    orig, ets = event["ts"], edit_stamp(event)
    if not ets:
        return
    last_ets, last_sum = known_edit(rows, channel, orig)
    new_sum = text_sum(event)
    if last_sum is None or new_sum == last_sum or (last_ets is not None and Decimal(ets) <= last_ets):
        return
    key = "%s:%s" % (channel, ets)
    if any(r["k"] == key for r in rows):
        return
    record = {"type": "message", "subtype": "message_changed", "channel": channel, "team": event.get("team"),
              "ts": ets, "orig": orig, "changed": True, "deleted": False, "user": event.get("user")}
    spool_add({"k": key, "st": "new", "at": now(), "src": "read", "ev": record,
               "of": orig, "ets": ets, "sum": new_sum}, torn)
    log("edit_found_by_read", orig)


def accept(event, source):
    """文 1 つを控えに足して fsync する。足したら True、もう在る番号・番号の無い物は False。
    読みで返った文が直されていた時は、直しの行を足すが、返りは False のまま(番号は在る)。"""
    require_test_dirs()
    if source not in SOURCES:
        raise ValueError("source は socket か read")
    ts = event.get("ts") if isinstance(event, dict) else None
    if not isinstance(ts, str) or not TS_RE.fullmatch(ts):
        log("no_ts")
        return False
    channel = event.get("channel") if isinstance(event.get("channel"), str) else ""
    key = "%s:%s" % (channel, ts)
    edit = {}
    if event.get("subtype") in CHANGE_SUBTYPES:
        new = event.get("message") or {}
        event = change_record(event)
        stamp_ts = edit_stamp(new) or ts
        if event["changed"] and not event["deleted"] and isinstance(event["orig"], str):
            edit = {"of": event["orig"], "ets": stamp_ts, "sum": text_sum(new)}
    else:
        edit = {"sum": text_sum(event)}
    row = dict({"k": key, "st": "new", "at": now(), "src": source, "ev": event}, **edit)
    owner = load_owner()
    why = reject_reason(event, owner) if owner else ""
    if why:  # 殿の文でない物の本文は書かない(番号・刻・分けだけ)
        row = {"k": key, "st": "drop", "at": row["at"], "src": source, "why": why}
    state_dir().mkdir(parents=True, exist_ok=True)
    with flocked(state_dir() / "spool.lock"):
        rows, torn = spool_read()
        for i, old in enumerate(rows):
            if old["k"] != key:
                continue
            # 番号の欠けや設定の誤りで落とした文は、後で確かめが通る形で来たら受け直す
            if old["st"] == "drop" and owner and not why:
                rows[i] = row
                spool_write(rows)
                return True
            if source == "read" and not why and event.get("subtype") not in CHANGE_SUBTYPES:
                note_read_edit(rows, torn, event, channel)
            return False
        if "of" in row:  # 読みが先に見つけた直しの合図が後から来た・字が変わっていない
            last_ets, last_sum = known_edit(rows, channel, row["of"])
            if row["sum"] == last_sum and (last_ets is None or Decimal(row["ets"]) <= last_ets):
                return False
        spool_add(row, torn)
    if why:
        rejected(why, ts)
    crash_point("after_spool")
    return True


def spool_mark(key, st, **more):
    """1 件の印を付け、古い物の本文を外す。"""
    with flocked(state_dir() / "spool.lock"):
        rows, _ = spool_read()
        limit = now() - KEEP_DAYS * 86400
        for row in rows:
            if row["k"] == key:
                row["st"] = st
                row.update(more)
                if st == "drop":
                    row.pop("ev", None)
                if st == "done":
                    row.pop("msg", None)
            if row["st"] in ("done", "drop") and row.get("at", 0) < limit:
                row.pop("ev", None)  # 番号だけは残す
        spool_write(rows)


# ---- 設定と台帳の口 ------------------------------------------------------------

def load_owner():
    """(殿の番号, 場所の番号, 会話の番号)。1 つでも空・読めなければ None。"""
    try:
        import slack_api
        cfg = slack_api.load_config()
        owner = (cfg.owner_user_id, cfg.team_id, cfg.channel_id)
    except Exception as e:
        log("config_unreadable_%s" % type(e).__name__)
        return None
    if not all(isinstance(x, str) and x.strip() for x in owner):
        return None
    return owner


def lookup(thread_ts):
    """C の対応表。読めなければ None(文は渡す・用件は閉じない)。"""
    try:
        import slack_post
        found = slack_post.lookup(thread_ts)
        if not found or not LR_RE.fullmatch(str(found.get("lr") or "")):
            return None
        return found
    except Exception as e:
        log("lookup_failed_%s" % type(e).__name__, thread_ts)
        return None


NOTICES = {
    "unverifiable": "Slack の文を将軍へ渡していません(殿本人の文か確かめる番号を読めません)。\n"
                    "秘密の設定の Slack の番号 3 つ(利用者・場所・会話)の確かめが要ります。\n"
                    "急ぎではありません。直るまで文は控えておきます。",
    "stuck": "Slack の文を 10 分以上、将軍へ渡せていません。\n陣の受信箱の確かめが要ります。\n文は控えてあります。",
    "stranger": "Slack の陣との会話に、設定の番号と合わない人の投稿がありました(指示にはしていません)。\n"
                "心当たりが無ければ、設定の番号と場所の参加者の確かめが要ります。\n急ぎではありません。",
}


def notify_once(kind, daily=False):
    """同じ事は 1 度だけ(daily は 1 日 1 度)。印は送れた時だけ置く。出し終えていれば True。
    ntfy を待つので、accept からは呼ばない。"""
    mark = state_dir() / ("intake_" + kind)
    today = datetime.datetime.fromtimestamp(now()).strftime("%Y-%m-%d")
    if mark.exists() and (not daily or mark.read_text() == today):
        return True
    cmd = os.environ.get("SLACK_NTFY_CMD")
    argv = [cmd] if cmd else ["bash", str(HERE / "ntfy.sh")]
    try:
        rc = subprocess.run(argv + [NOTICES[kind], "--no-slack"], cwd=str(ROOT), stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30).returncode
    except (OSError, subprocess.TimeoutExpired):
        rc = 1
    if rc == 0:
        state_dir().mkdir(parents=True, exist_ok=True)
        mark.write_text(today)
    else:
        log("notify_failed")
    return rc == 0


def want_path():
    return state_dir() / "intake_want_stranger"  # 中身は、送れなかった最後の刻


def want_notice():
    state_dir().mkdir(parents=True, exist_ok=True)
    want_path().touch()


def send_wanted():
    """印の残る知らせを出す(drain だけが呼ぶ)。送れなければ印を残し、RETRY_SEC の後にもう 1 度。"""
    if not want_path().exists():
        return
    with open(state_dir() / "notice.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return  # ほかの drain が出している
        try:
            failed = float(want_path().read_text() or 0)
        except FileNotFoundError:
            return
        except ValueError:
            failed = 0.0
        if 0 <= now() - failed < RETRY_SEC:
            return
        if notify_once("stranger", daily=True):
            want_path().unlink()
        else:
            want_path().write_text(str(now()))


def notice_clear(kind):
    try:
        (state_dir() / ("intake_" + kind)).unlink()
    except FileNotFoundError:
        pass


def reject_reason(ev, owner):
    """渡さない訳(本人の文、または本人の文の編集・削除なら "")。"""
    user, team, channel = owner
    subtype = ev.get("subtype") or ""
    if ev.get("type") not in (None, "message"):
        return "not_message"
    if subtype in CHANGE_SUBTYPES:
        # 編集・削除は指示にしない。陣の投稿の変化(リンクの絵が付くだけでも来る)は黙って捨てる。
        # 渡した文かどうかは drain が控えの番号で確かめる
        same = (ev.get("user") in (None, user) and ev.get("channel") == channel and ev.get("team") == team)
        return "" if same else "change_ignored"
    if subtype not in OK_SUBTYPES or ev.get("hidden"):
        return "subtype"
    if any(ev.get(k) is not None for k in APP_MARKS):
        return "app_mark"
    if ev.get("user") != user:
        return "other_user" if ev.get("user") != "USLACKBOT" else "slackbot"
    if ev.get("channel") != channel or ev.get("channel_type") not in (None, "im"):
        return "other_channel"
    if not ev.get("team"):
        return "no_team"
    if any(ev.get(k) not in (None, team) for k in ("team", "user_team", "source_team")):
        return "other_team"
    return ""


def rejected(why, ts):
    log("rejected_%s" % why, ts)
    # 通す形の文が番号だけ合わない時(設定の誤りか、他の人が入った)は知らせる
    if why in ("other_user", "other_team", "other_channel", "no_team"):
        want_notice()


# ---- 本文 ---------------------------------------------------------------------

def _bracket(match):
    body, _, label = match.group(1).partition("|")
    if body.startswith("#"):
        return "#" + (label or body[1:])
    if body.startswith("@"):
        return "@" + (label or body[1:]).lstrip("@")
    if body.startswith("!"):
        if label:
            return label
        return "@" + body[1:].split("^")[0]
    if not label:
        return body[7:] if body.startswith("mailto:") else body
    if body in (label, "http://" + label, "https://" + label, "mailto:" + label, "tel:" + label):
        return label
    return "%s (%s)" % (label, body)


def plain_text(text):
    """Slack の形(<...> のつなぎ・&amp; &lt; &gt;)を元の字へ戻す。"""
    text = re.sub(r"<([^<>]*)>", _bracket, text)
    text = re.sub(r"&(amp|lt|gt);", lambda m: {"amp": "&", "lt": "<", "gt": ">"}[m.group(1)], text)
    # 改行とタブの外の制御の字は落とす。NEL(U+0085)は PyYAML が読み戻しで別の字に変えるので改行にする。
    # 対になっていない代用の字は書けないので置き換える
    text = text.replace("\r\n", "\n").replace("\x85", "\n")
    text = re.sub("[\x00-\x08\x0b-\x1f\x7f-\x9f]", "", text)
    return re.sub("[\ud800-\udfff]", "\ufffd", text)


def choice_marks(body):
    """問いの本文に在る選ぶ印。(印の集まり, 選ぶ組が 2 組以上と読めるか)。迷う時は閉じない側に倒す。"""
    body = LR_RE.sub(" ", str(body))
    circled = [str("①②③④⑤⑥⑦⑧⑨".index(c) + 1) for c in body if c in "①②③④⑤⑥⑦⑧⑨"]
    body = unicodedata.normalize("NFKC", re.sub("[①②③④⑤⑥⑦⑧⑨]", " ", body))
    letters = [c.upper() for c in re.findall(r"(?<![A-Za-z0-9_])[A-Ea-e](?![A-Za-z0-9_])", body)]
    spots = {}  # 位置 -> 数の印(「1)」「1:」「1.」の形と、「1 か 2」「1・2」の形)
    for m in re.finditer(r"(?<![0-9A-Za-z_.#])[1-9](?=[):]|\.(?![0-9]))", body):
        spots[m.start()] = m.group()
    for run in re.finditer(r"(?<![0-9A-Za-z_.#])[1-9](?:\s*(?:か|・|/)\s*[1-9](?![0-9A-Za-z]))+", body):
        for m in re.finditer(r"[1-9]", run.group()):
            spots[run.start() + m.start()] = m.group()
    digits = circled + list(spots.values())
    marks = letters + digits
    repeated = sum(1 for m in set(marks) if marks.count(m) >= 2)
    return set(marks), bool(letters and digits) or repeated >= 2


def closes(text, found, ts):
    """開いた用件を閉じてよい返事か。"""
    if found.get("open") is not True or "?" in text or "？" in text or LR_ANY.search(text):
        return False
    try:  # 問いより後の返事で、陣がそのスレッドに最後に出した文がその問いの時だけ
        asked, last = Decimal(str(found["asked_ts"])), Decimal(str(found["last_post_ts"]))
        if not Decimal(ts) > asked or last != asked:
            return False
    except (KeyError, ArithmeticError):
        return False
    body = text.strip().rstrip(_TAIL)
    if found.get("close_on") == "done":
        return bool(DONE_FORM.fullmatch(body))
    if found.get("close_on") != "answer" or not isinstance(found.get("body"), str):
        return False
    match = ANSWER_FORM.fullmatch(unicodedata.normalize("NFKC", body).rstrip(_TAIL))
    if not match:
        return False
    marks, two_sets = choice_marks(found["body"])
    if two_sets:
        return False
    choice = match.group("choice")
    return choice.upper() in marks if choice else not marks


def message_id(ts):
    sec, frac = ts.split(".", 1)
    return "msg_slack_%s_%s" % (sec, frac[-6:])


def stamp(epoch):
    return datetime.datetime.fromtimestamp(epoch).strftime("%Y-%m-%dT%H:%M:%S")


def build_message(ev, received):
    ts = ev["ts"]
    head = ev.get("thread_ts") or ts
    reply = head != ts
    text = plain_text(str(ev.get("text") or ""))
    files = ev.get("files") or []
    found = lookup(head) if reply else None
    content, mentioned = None, []
    if found and not files and closes(text, found, ts):
        content = "%s 返事: %s" % (found["lr"], text.strip())
    if content is None:
        mentioned = list(dict.fromkeys(LR_RE.findall(text)))
        # 番号を名指した字は今の sweep が閉じるので、閉じない文では lr_ を lr- に替える(元の番号は ref と mentioned_lr)
        content = LR_ANY.sub("lr-", text)
        if files:
            image = any(str(f.get("mimetype") or "").startswith("image/") for f in files if isinstance(f, dict))
            note = "(%sが付いている(陣は開けない))" % ("画像" if image else "ファイル")
            content = content + "\n" + note if content.strip() else note
        elif not content.strip():
            content = "(中身を読めない文が届いた)"
    if now() - float(ts) > LATE_SEC:
        content += "\n(Slack に書かれたのは %s。遅れて届いた)" % stamp(float(ts))
    msg = {
        "id": message_id(ts),
        "from": "lord",
        "via": "slack",
        "type": "lord_reply" if reply else "lord_message",
        "slack_ref": head,
        "slack_posted_at": stamp(float(ts)),
        "timestamp": stamp(received),
        "content": content,
        "read": False,
    }
    if found or mentioned:
        msg["ref"] = found["lr"] if found else mentioned[0]
    if mentioned:
        msg["mentioned_lr"] = mentioned
    return msg


def build_change_notice(ev, received):
    orig = ev["orig"]
    return {
        "id": message_id(ev["ts"]),
        "from": "slack_bridge",
        "via": "slack",
        "type": "info",
        "timestamp": stamp(received),
        "content": "殿が Slack の投稿を%s。前の字で受けている(対象: %s)。新しい指示にはせず、スレッドで聞き返すこと。"
                   % ("消した" if ev.get("deleted") else "直した", message_id(orig)),
        "read": False,
    }


# ---- 将軍の inbox -------------------------------------------------------------

class InboxUnavailable(Exception):
    pass


@contextmanager
def inbox_lock(inbox):
    """inbox_write.sh・見張り役と同じ錠(<inbox>.lock.d の mkdir + <inbox>.lock の flock)。
    slim_yaml は inbox の錠を取らないので、その錠(queue/.slim_yaml.lock)も先に取る。"""
    wait = float(os.environ.get("SLACK_INTAKE_LOCK_WAIT", "10"))
    stale = float(os.environ.get("SLACK_INTAKE_LOCK_STALE", "60"))
    lock_file, lock_dir = str(inbox) + ".lock", str(inbox) + ".lock.d"
    deadline = time.monotonic() + wait

    def try_flock(handle):
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except OSError:
            return False

    def pause():
        if time.monotonic() > deadline:
            raise InboxUnavailable("lock")
        time.sleep(0.05)

    with open(queue_dir() / ".slim_yaml.lock", "a") as slim, open(lock_file, "a") as handle:
        while not try_flock(slim):
            pause()
        while True:
            try:
                os.mkdir(lock_dir)
                break
            except FileExistsError:
                pass
            # 持ち主が落ちて dir だけ残った形: flock を誰も持たず、古い時だけ外す
            try:
                old = time.time() - os.stat(lock_dir).st_mtime > stale
                if old and try_flock(handle):
                    os.rmdir(lock_dir)
                    fcntl.flock(handle, fcntl.LOCK_UN)
                    log("stale_lock_removed")
                    continue
            except FileNotFoundError:
                continue
            pause()
        try:
            while not try_flock(handle):
                pause()
            crash_point("locked")
            yield
        finally:
            try:
                os.rmdir(lock_dir)
            except OSError:
                pass


def inbox_path():
    return queue_dir() / "inbox" / "shogun.yaml"


def load_inbox():
    """(data, 文の一覧, 権, 実の路)。読めなければ InboxUnavailable。"""
    import yaml
    real = Path(os.path.realpath(inbox_path()))
    try:
        with open(real, encoding="utf-8") as f:
            data = yaml.safe_load(f) or {}
        mode = os.stat(real).st_mode & 0o777
        msgs = data.get("messages") or []
        if not isinstance(msgs, list):
            raise InboxUnavailable("shape")
    except FileNotFoundError:
        data, msgs, mode = {}, [], 0o600
    except (yaml.YAMLError, AttributeError, UnicodeDecodeError):
        raise InboxUnavailable("unreadable") from None
    return data, msgs, mode, real


def in_archive(msg_id, since):
    import yaml
    day = datetime.datetime.fromtimestamp(max(since - 86400, 0)).strftime("%Y%m%d")
    for path in sorted(glob.glob(os.path.join(glob.escape(str(queue_dir())), "archive", "inbox_shogun_*.yaml"))):
        if os.path.basename(path)[len("inbox_shogun_"):][:8] < day:
            continue
        with open(path, encoding="utf-8", errors="replace") as f:
            raw = f.read()
        if msg_id not in raw:
            continue
        try:
            msgs = (yaml.safe_load(raw) or {}).get("messages") or []
        except (yaml.YAMLError, AttributeError):
            return True  # 控えに移った後で壊れた。一度は inbox に在ったので、2 度は渡さない
        if any(isinstance(m, dict) and m.get("id") == msg_id for m in msgs):
            return True
    return False


def seen_state(msg_id, since):
    """inbox と控えの中の 1 件: "read" / "unread" / ""(無い)。控えに在る物は既読。"""
    _, msgs, _, _ = load_inbox()
    for m in msgs:
        if isinstance(m, dict) and m.get("id") == msg_id:
            return "read" if m.get("read") else "unread"
    return "read" if in_archive(msg_id, since) else ""


def write_inbox(msg, since):
    """inbox に足す。もう在れば足さず False。"""
    import yaml
    inbox_path().parent.mkdir(parents=True, exist_ok=True)
    with inbox_lock(inbox_path()):
        if seen_state(msg["id"], since):
            return False
        data, msgs, mode, real = load_inbox()
        data["messages"] = msgs + [msg]
        replace_file(real, yaml.safe_dump(data, default_flow_style=False, allow_unicode=True,
                                          sort_keys=False, indent=2), mode)
    crash_point("after_inbox")
    return True


# ---- drain --------------------------------------------------------------------

def load_rows():
    with flocked(state_dir() / "spool.lock"):
        return spool_read()[0]


def waiting(rows):
    return [r for r in rows if r["st"] in ("new", "sent")]


def deliver(row, owner, rows):
    """1 件を進める。殿の文を今書いたら、その番号を返す(印を付ける先)。"""
    key = row["k"]
    if row["st"] == "sent":  # 書いた後の見直し(錠を取らない書き手に上書きされて消える事がある)
        state = seen_state(row["msg"]["id"], row.get("at", 0))
        age = now() - row.get("sent", 0)
        if state == "read" or age >= CONFIRM_SEC:
            spool_mark(key, "done")
        elif not state and write_inbox(row["msg"], row.get("at", 0)):
            log("rewritten", row["ev"]["ts"])
        return None
    ev = row["ev"]
    why = reject_reason(ev, owner)
    if why:
        spool_mark(key, "drop", why=why)
        rejected(why, ev["ts"])
        return None
    if ev.get("subtype") in CHANGE_SUBTYPES:
        orig = "%s:%s" % (ev["channel"], ev.get("orig"))
        if not ev.get("changed") or not any(r["k"] == orig and r["st"] in ("sent", "done") for r in rows):
            spool_mark(key, "drop", why="change_ignored")
            return None
        msg = build_change_notice(ev, row.get("at", now()))
    else:
        msg = build_message(ev, row.get("at", now()))
    wrote = write_inbox(msg, row.get("at", 0))
    spool_mark(key, "sent", msg=msg, sent=now())
    log("delivered" if wrote else "already_delivered", ev["ts"])
    return ev["ts"] if wrote and msg["from"] == "lord" else None


def _drain_locked(owner):
    delivered, tried = [], set()
    while True:
        rows = load_rows()
        todo = [r for r in waiting(rows) if r["k"] not in tried and isinstance(r.get("ev"), dict)]
        if not todo:
            return delivered, tried
        todo.sort(key=lambda r: float(r["ev"]["ts"]))
        for row in todo:
            tried.add(row["k"])
            try:
                ts = deliver(row, owner, load_rows())
                delivered += [ts] if ts else []
            except (InboxUnavailable, OSError) as e:
                log("inbox_unavailable_%s" % (e if isinstance(e, InboxUnavailable) else type(e).__name__),
                    row["ev"]["ts"])
                return delivered, tried | {r["k"] for r in todo}  # 次の drain でやり直す(順を崩さない)
            except Exception as e:
                log("deliver_failed_%s" % type(e).__name__, row["ev"]["ts"])


def _drain_here():
    owner = load_owner()
    if owner is None:
        log("unverifiable")
        notify_once("unverifiable")
        send_wanted()
        return []
    notice_clear("unverifiable")
    state_dir().mkdir(parents=True, exist_ok=True)
    total = []
    while True:
        with open(state_dir() / "drain.lock", "a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                return total  # 持っている側が、放した後にもう 1 度見る
            delivered, tried = _drain_locked(owner)
            hold_point("before_release")
        total += delivered
        if not any(r["k"] not in tried for r in waiting(load_rows())):
            break
    if any(r["st"] == "new" and now() - r.get("at", now()) >= STUCK_SEC for r in load_rows()):
        notify_once("stuck")
    else:
        notice_clear("stuck")
    send_wanted()  # 殿の文を渡した後に出す
    return total


def pending():
    require_test_dirs()
    rows = waiting(load_rows()) if spool_path().exists() else []
    return len(rows) + (1 if want_path().exists() else 0)


def drain():
    """今回 inbox へ書いた殿の文の番号(ts)の並びを返す。件数は len。A は受け取りの印をここへ付ける。"""
    require_test_dirs()
    try:
        import yaml  # noqa: F401
    except ImportError:
        # A は公式の部品の環境(.venv-slack)で動く。そこに PyYAML が無ければ、本陣の .venv で打ち直す
        if os.environ.get("SLACK_INTAKE_CHILD"):
            raise
        done = subprocess.run([str(ROOT / ".venv" / "bin" / "python3"), "-I", str(Path(__file__).resolve()), "drain", "--ts"],
                              env=dict(os.environ, SLACK_INTAKE_CHILD="1"), capture_output=True, text=True,
                              timeout=120, check=True)
        return json.loads(done.stdout)
    return _drain_here()


def status():
    rows, _ = spool_read()
    counts = {"new": 0, "sent": 0, "done": 0, "drop": 0}
    for row in rows:
        counts[row["st"]] = counts.get(row["st"], 0) + 1
    return counts


def main(argv):
    try:
        return command(argv)
    except TestDirsRequired as e:
        print("slack_intake: %s" % e, file=sys.stderr)
        return 3


def command(argv):
    # accept の口は試験だけ: 打てると「Slack で確かめた殿の文」を 1 行で作れてしまう
    if argv[:1] == ["accept"] and os.environ.get("SLACK_TEST") == "1":
        source = next((a.split("=", 1)[1] for a in argv[1:] if a.startswith("--source=")), "read")
        try:
            event = json.loads(sys.stdin.buffer.readline().decode("utf-8"))
        except ValueError:
            print("slack_intake: 標準入力が JSON の 1 行でない", file=sys.stderr)
            return 2
        print("new" if accept(event, source) else "dup")
        return 0
    if argv in (["drain"], ["drain", "--ts"]):
        delivered = drain()
        print(json.dumps(delivered) if argv[-1] == "--ts" else len(delivered))
        return 0
    if argv == ["status"]:
        print(json.dumps(status()))
        return 0
    print("usage: slack_intake.py drain [--ts] | status | accept --source=socket|read (SLACK_TEST=1 の時だけ)", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
