#!/usr/bin/env python3
"""控え(mandate/open_caveats.md)の週の見直しと 30 日の閉じ(cmd_546・殿の命 factory298)。

打ち方: caveat_watch.py [--today YYYY-MM-DD]
  scripts/factory/schedule-daily が 1 日 1 度呼ぶ。旗 features.caveat_review が on の時だけ働く(off・欄なし・
  知らない値は、何も読まず何も書かない)。週(月曜はじまり)の初めて呼ばれた日に、家老の inbox へ 1 通送る。
  陣が落ちていた週は、次に起きた日に 1 度だけ出る。
控えの 1 行の形(決まりは instructions/karo.md の Local additions 40):
  - 控え <見つけた日 YYYY-MM-DD> <測った|見立て> <cmd_N>: <何が・どこに・何をすれば閉じるか>[ [動き <日> <訳>]]
数え・閉じるのはこの形の行だけ。前の形の行には触れない。見つけた日と最後の [動き] の新しい方から 30 日
たった行は、行の頭を「- 閉じた」に替え、末に閉じた日と訳を足す(行は消さない)。「- 控え」で始まるのに形が
合わない行は、数えずに行の番号を知らせる。控えが読めない時も、家老へ 1 通(1 日 1 度まで)知らせる。
控えは git で追わないので、書き換えは別の file へ書いて置き換え、間に誰かが書いたら読み直す。
環境変数(試験の差替口): CAVEAT_WATCH_ROOT / CAVEAT_WATCH_SETTINGS
終了の値: 0=送った・今週は送り済み・旗が off・読めない事を知らせた / 1=知らせられない・控えを書けない / 2=使い方
"""
import datetime
import fcntl
import os
import re
import stat
import subprocess
import sys
import tempfile

ROOT = os.environ.get("CAVEAT_WATCH_ROOT") or os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
SETTINGS = os.environ.get("CAVEAT_WATCH_SETTINGS") or os.path.join(ROOT, "config", "settings.yaml")
LEDGER = os.path.join(ROOT, "mandate", "open_caveats.md")
STATE = os.path.join(ROOT, "logs", "caveat_watch")
LIMIT = 30      # この日数たった行は閉じる
SHOWN = 15      # 1 通に並べる行の数
WIDTH = 90      # 1 行の字の数
OPEN = re.compile(r"- 控え (\d{4}-\d\d-\d\d) (?:測った|見立て) cmd_\d+: \S.*")
MOVED = re.compile(r"\[動き (\d{4}-\d\d-\d\d)(?: [^\[\]]*)?\]")
AUTO = "対応しない: %d 日動かず" % LIMIT
CLOSED = re.compile(r"- 閉じた (.*) \[閉 (\d{4}-\d\d-\d\d) " + re.escape(AUTO) + r"\]")


def flag_on():
    try:
        with open(SETTINGS, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError):
        return False
    inside = False
    for line in lines:
        if re.match(r"features:\s*(#.*)?$", line):
            inside = True
        elif inside and re.match(r"[^\s#]", line):
            inside = False
        elif inside:
            m = re.match(r"\s+caveat_review:\s*(.*?)\s*(?:#.*)?$", line)
            if m:
                return m.group(1).strip("\"'") == "on"
    return False


def date_of(text):
    try:
        return datetime.date.fromisoformat(text)
    except ValueError:
        return None


def last_move(body):
    """開いた行が最後に動いた日。形が合わない・在り得ない日は None。"""
    m = OPEN.fullmatch(body)
    if not m:
        return None
    days = [date_of(m.group(1))] + [date_of(d) for d in MOVED.findall(body)]
    return None if None in days else max(days)


def scan(text, today):
    """閉じる行を閉じた後の字と、(開いている件数, じきに 30 日の行, 形の崩れた行の番号)。"""
    lines = text.split("\n")
    count, soon, broken = 0, [], []
    for i, line in enumerate(lines):
        body = line.rstrip("\r")
        if not body.startswith("- 控え"):
            continue
        moved = last_move(body)
        if moved is None:
            broken.append(i + 1)
            continue
        age = (today - moved).days
        if age >= LIMIT:
            lines[i] = "- 閉じた%s [閉 %s %s]%s" % (body[len("- 控え"):], today, AUTO, line[len(body):])
            continue
        count += 1
        if age + 7 >= LIMIT:
            soon.append((i + 1, body[len("- 控え "):]))
    return "\n".join(lines), count, soon, broken


def read_ledger():
    with open(LEDGER, "rb") as f:
        return f.read()


def replace_ledger(before, after):
    """before のままなら after に置き換える。間に書かれていたら False。"""
    path = os.path.realpath(LEDGER)
    fd, temp = tempfile.mkstemp(prefix="open_caveats.", suffix=".tmp", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(after)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(temp, stat.S_IMODE(os.stat(path).st_mode))
        if read_ledger() != before:
            return False
        os.replace(temp, path)
        return True
    finally:
        if os.path.lexists(temp):
            os.remove(temp)


def mark(name):
    try:
        with open(os.path.join(STATE, name), encoding="utf-8") as f:
            return f.read().strip()
    except (OSError, UnicodeDecodeError):
        return ""


def set_mark(name, value):
    with open(os.path.join(STATE, name), "w", encoding="utf-8") as f:
        f.write(value + "\n")


def send(text):
    """家老の inbox へ 1 通。文にバッククォートは入れない。"""
    try:
        r = subprocess.run(["bash", os.path.join(ROOT, "scripts", "inbox_write.sh"), "karo", text.replace("`", ""),
                            "caveat_review", "caveat_watch"], stdin=subprocess.DEVNULL, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0


def listed(rows):
    out = []
    for number, body in rows[:SHOWN]:
        out.append("\n  %d 行目: %s" % (number, body if len(body) <= WIDTH else body[:WIDTH] + "…"))
    if len(rows) > SHOWN:
        out.append("\n  ほか %d 件(file を読む)" % (len(rows) - SHOWN))
    return "".join(out)


def message(after, count, soon, broken, since):
    closed = []
    for number, line in enumerate(after.split("\n"), 1):
        m = CLOSED.fullmatch(line.rstrip("\r"))
        if m and (since is None or date_of(m.group(2)) and date_of(m.group(2)) > since):
            closed.append((number, m.group(1)))
    text = "控えの週の見直し: 開いている控えは %d 件。" % count
    text += "\n30 日動かず「対応しない」で閉じた行は %d 件。%s" % (len(closed), listed(closed))
    text += "\n次の見直しまでに 30 日になる行は %d 件(直すなら [動き] を足す)。%s" % (len(soon), listed(soon))
    if broken:
        text += "\n形の崩れた行が %d 件(数えていない。直せ): %s 行目" % (
            len(broken), "・".join(str(n) for n in broken[:SHOWN]))
    return text + "\n行ごとに直すかやめるかを決める(instructions/karo.md の Local additions 40)。file は mandate/open_caveats.md。"


def review(today):
    week = "%d-W%02d" % today.isocalendar()[:2]
    if mark("week") == week:
        return 0
    for _ in range(3):
        try:
            before = read_ledger()
            text = before.decode("utf-8")
        except (OSError, UnicodeDecodeError) as e:
            if mark("unreadable") == today.isoformat():
                return 0
            set_mark("unreadable", today.isoformat())
            if send("控えの週の見直し: 控え mandate/open_caveats.md が読めない(%s)。数えも閉じもしていない。直すまで毎日知らせる。"
                    % type(e).__name__):
                return 0
            set_mark("unreadable", "")
            return 1
        after, count, soon, broken = scan(text, today)
        if after == text or replace_ledger(before, after.encode("utf-8")):
            break
    else:
        print("caveat_watch: 控えが書き換わり続けたので、閉じも知らせもしていない", file=sys.stderr)
        return 1
    since = date_of(mark("sent"))
    # 週の印が書けないのに送ると毎日出るので、書ける事を先に見る
    for name in ("week", "sent"):
        set_mark(name, mark(name))
    if not send(message(after, count, soon, broken, since)):
        print("caveat_watch: 家老の inbox へ送れなかった(次の回に送り直す)", file=sys.stderr)
        return 1
    set_mark("week", week)
    set_mark("sent", today.isoformat())
    print("caveat_watch: sent week=%s open=%d broken=%d" % (week, count, len(broken)))
    return 0


def main(argv):
    today = datetime.date.today()
    if argv:
        today = date_of(argv[1]) if len(argv) == 2 and argv[0] == "--today" else None
        if today is None:
            print("usage: caveat_watch.py [--today YYYY-MM-DD]", file=sys.stderr)
            return 2
    if not flag_on():
        return 0
    try:
        os.makedirs(STATE, exist_ok=True)
        with open(os.path.join(STATE, "lock"), "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return review(today)
    except BlockingIOError:
        return 0
    except OSError as e:
        print("caveat_watch: 動けなかった: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
