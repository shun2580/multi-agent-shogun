#!/usr/bin/env python3
"""週の使用量と、足軽の席が埋まっていた時間を、記録から測る(cmd_547・殿の命 factory300)。読むだけ。

打ち方:
  seat_load.py --from <刻> --to <刻> [--json]   その窓の値を出す(刻= 2026-12-29T13:30。日本時間)
  seat_load.py arm --since <刻> [--replace]     席を替えた刻を 1 度渡す(7 日後の比べを頼む)
  seat_load.py due [--now <刻>]                 scripts/factory/schedule-daily が 1 日 1 度呼ぶ

due は、arm していない間と出し終えた後は何もしない。arm の刻から 7 日たっていれば、前の 7 日と後の 7 日の
比べの紙を queue/reports に作り、家老の inbox へ 1 通送る(1 度だけ)。作れない・読めない時は、家老へ 1 通
(1 日 1 度まで)知らせて、次の回にやり直す。

数え方(前も後もこの 1 本):
  陣が動いていた時間  logs/inbox_watcher_*.log の行の刻。間が 300 秒より空いた所は「止まっていた」と数えない。
  席が任を持った時間  logs/usage/task_usage.tsv の open(配り)から close(done.sh の閉じ)まで。どの席かは
                      見張りの記録の task= の行、無ければ queue の報告の file の名と task_id の行で決める。
                      close が無い時は、その任の報告の timestamp・見張りが終わりの状態を見た刻・同じ席への
                      次の配りの、一番早い所で切る。どれも無ければ窓の末まで持っていると数える。陣が
                      止まっていた所は引く。
  週の使用量          task_usage.tsv の seven_day の %(全モデル共通の 1 つの値)の増えた分を足す。週の区切り
                      (resets_at が先へ進む)と、20 点以上の落ち(週の途中の戻し)では 0 から数え直す。
                      席ごとの古い値による小さな下がりは数えない。

環境変数(試験の差替口): SEAT_LOAD_ROOT
終了の値: 0=出した・出す物が無い・作れない事を知らせた / 1=読めない(測りの時)・知らせられない / 2=使い方
"""
import argparse
import bisect
import collections
import datetime
import fcntl
import glob
import json
import os
import re
import subprocess
import sys
import time

# 刻は日本時間で読み書きする(記録の字が日本時間)。呼び手の TZ で値が変わらないように決め打つ
os.environ["TZ"] = "Asia/Tokyo"
time.tzset()

ROOT = os.environ.get("SEAT_LOAD_ROOT") or os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
STATE = os.path.join(ROOT, "logs", "seat_load")
ARMED = os.path.join(STATE, "armed.json")
PAPER = os.path.join("queue", "reports", "cmd547_compare.md")
DAYS = 7
GAP = 300        # これより長く見張りの記録が無ければ、陣は止まっていた
RESET_DROP = 20  # これ以上の下がりは、週の途中の戻し
ALL = tuple("ashigaru%d" % n for n in range(1, 8))
SIX = ALL[:6]
MONTHS = {m: i + 1 for i, m in enumerate("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split())}
STAMP = re.compile(rb"\[\w{3} (\w{3}) [ \d]\d \d\d:\d\d:\d\d JST \d{4}\]")
TASK = re.compile(rb"task=(subtask_\w+)")
ENDED = re.compile(rb"reason=status_(?:done|cancelled|failed|superseded)\w* ")


class Unreadable(Exception):
    """値を出せない訳(記録が無い・読めない・窓に届かない)。"""


def epoch(text):
    try:
        t = datetime.datetime.fromisoformat(text)
    except ValueError:
        raise Unreadable("刻の形が違う: %s" % text)
    return int(t.timestamp())


def iso(t):
    return datetime.datetime.fromtimestamp(t).strftime("%Y-%m-%dT%H:%M")


def merged(spans):
    """重なる・接する区間を 1 つにする。"""
    out = []
    for a, b in sorted(spans):
        if out and a <= out[-1][1]:
            out[-1][1] = max(out[-1][1], b)
        elif b > a:
            out.append([a, b])
    return out


def cross(x, y):
    """merged 済みの 2 つの区間の列の重なり。"""
    out, i, j = [], 0, 0
    while i < len(x) and j < len(y):
        a, b = max(x[i][0], y[j][0]), min(x[i][1], y[j][1])
        if b > a:
            out.append([a, b])
        if x[i][1] < y[j][1]:
            i += 1
        else:
            j += 1
    return out


def total(spans):
    return sum(b - a for a, b in spans)


def read_watchers(low):
    """low 以後の (見張りの刻の列, task の見えた刻 {(席, task): [(刻, 終わりの状態か)]}, 記録の一番古い刻)。"""
    files = sorted(glob.glob(os.path.join(ROOT, "logs", "inbox_watcher_*.log")))
    if not files:
        raise Unreadable("見張りの記録 logs/inbox_watcher_*.log が無い")
    beats, seen, first, days = set(), collections.defaultdict(list), None, {}
    for path in files:
        agent = os.path.basename(path)[len("inbox_watcher_"):-len(".log")]
        with open(path, "rb") as f:
            for line in f:
                if not (line.startswith(b"[") and STAMP.match(line)):
                    continue
                key = line[5:11] + line[25:29]
                base = days.get(key)
                if base is None:
                    base = days[key] = int(datetime.datetime(
                        int(line[25:29]), MONTHS[line[5:8].decode()], int(line[9:11])).timestamp())
                t = base + int(line[12:14]) * 3600 + int(line[15:17]) * 60 + int(line[18:20])
                if first is None or t < first:
                    first = t
                if t < low:
                    continue
                beats.add(t)
                if b"task=subtask_" in line:
                    m = TASK.search(line)
                    if m:
                        seen[(agent, m.group(1).decode())].append((t, bool(ENDED.search(line))))
    for rows in seen.values():
        rows.sort()
    return sorted(beats), seen, first


def running_spans(beats):
    spans = []
    for a, b in zip(beats, beats[1:]):
        if b - a <= GAP:
            spans.append((a, b))
    return merged(spans)


def read_usage_rows():
    path = os.path.join(ROOT, "logs", "usage", "task_usage.tsv")
    rows = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                p = line.rstrip("\n").split("\t")
                if len(p) != 6 or p[0] not in ("open", "close"):
                    continue
                try:
                    rows.append((int(p[5]), p[0], p[1], p[2], float(p[3]), int(p[4])))
                except ValueError:
                    continue
    except (OSError, UnicodeDecodeError) as e:
        raise Unreadable("logs/usage/task_usage.tsv が読めない(%s)" % type(e).__name__)
    if not rows:
        raise Unreadable("logs/usage/task_usage.tsv に行が無い")
    rows.sort(key=lambda r: r[0])
    return rows


def report_seats():
    """queue の報告の file の名と task_id の行から ({task: 席の集合}, {(席, task): 報告の timestamp の刻})。"""
    seats, written = collections.defaultdict(set), {}
    for path in glob.glob(os.path.join(ROOT, "queue", "**", "*_report*.yaml"), recursive=True):
        m = re.match(r"(ashigaru\d+|gunshi)_report(?:_(subtask_\w+))?", os.path.basename(path))
        if not m:
            continue
        if m.group(2):
            seats[m.group(2)].add(m.group(1))
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                text = f.read()
        except OSError:
            continue
        for tid in re.findall(r"""^[ \t]*(?:- )?task_id:[ \t]*["']?(subtask_\w+)""", text, re.M):
            seats[tid].add(m.group(1))
        # 刻は任 1 件だけの file のもの(何件も積む file は、どの行の刻か決まらない)
        stamp = re.search(r"""^[ \t]*timestamp:[ \t]*["']?(\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d)?)""", text, re.M)
        if m.group(2) and stamp:
            try:
                written[(m.group(1), m.group(2))] = epoch(stamp.group(1))
            except Unreadable:
                pass
    return seats, written


def assignments(rows, seen, reports):
    """配り 1 回ごとの [配った刻, task, 席か None, 閉じの刻か None, 次の同じ task の配りの刻か None]。"""
    opens, closes = collections.defaultdict(list), collections.defaultdict(list)
    for t, event, tid, _, _, _ in rows:
        if tid.startswith("subtask_"):
            (opens if event == "open" else closes)[tid].append(t)
    by_task = collections.defaultdict(list)
    for (agent, tid), lines in seen.items():
        by_task[tid].append((agent, [t for t, _ in lines]))
    out = []
    for tid, times in opens.items():
        for i, t in enumerate(times):
            after = times[i + 1] if i + 1 < len(times) else None
            found = []
            for agent, lines in by_task.get(tid, []):
                j = bisect.bisect_left(lines, t - 60)
                if j < len(lines) and (after is None or lines[j] < after):
                    found.append((lines[j], agent))
            seat = min(found)[1] if found else None
            if seat is None:
                feet = [a for a in reports.get(tid, ()) if a.startswith("ashigaru")]
                if len(feet) == 1:
                    seat = feet[0]
                elif not feet and "gunshi" in reports.get(tid, ()):
                    seat = "gunshi"
            done = next((c for c in closes.get(tid, []) if c >= t and (after is None or c <= after)), None)
            out.append([t, tid, seat, done, after])
    out.sort(key=lambda r: (r[0], r[1]))
    return out


def seat_spans(given, seen, written, end):
    """{席: merged 済みの持っていた区間}, 閉じの無い配りの [(配った刻, 切った刻, task)]。"""
    by_seat = collections.defaultdict(list)
    for row in given:
        if row[2] in ALL:
            by_seat[row[2]].append(row)
    spans, unclosed = {}, []
    for seat, rows in by_seat.items():
        held = []
        for i, (t, tid, _, done, _) in enumerate(rows):
            following = rows[i + 1][0] if i + 1 < len(rows) else None
            stops = [done, following]
            if done is None:
                stops.append(next((s for s, ended in seen.get((seat, tid), []) if ended and s > t), None))
                stops.append(written[(seat, tid)] if written.get((seat, tid), 0) > t else None)
            stops = [s for s in stops if s is not None]
            cut = min(stops) if stops else end
            if done is None:
                unclosed.append((t, cut, tid))
            held.append((t, cut))
        spans[seat] = merged(held)
    return spans, unclosed


def usage(rows, start, end):
    """窓の中で増えた %(点)と、週の区切りごとの終わりの値。"""
    week = high = None
    points, weeks, mid, last = 0.0, {}, 0, None
    for t, _, _, _, used, resets in rows:
        if t > end:
            break
        if week is not None and resets < week:
            continue  # 古い週の値を持つ席の行
        if week is None:
            week, high, step = resets, used, 0.0
        elif resets > week:
            week, high, step = resets, used, used
        elif used <= high - RESET_DROP:
            high, step = used, used
            if start <= t:
                mid += 1
        else:
            step = max(used - high, 0.0)
            high = max(high, used)
        if t >= start:
            points += step
            last = high
            weeks[week] = high
    if last is None:
        raise Unreadable("窓 %s 〜 %s に使用量の行が無い" % (iso(start), iso(end)))
    return {"points": round(points, 1), "value_at_end": last, "mid_week_resets": mid,
            "weeks": [{"resets_at": iso(k), "last_value": v} for k, v in sorted(weeks.items())]}


def measure(windows):
    """[(始め, 終わり)] ごとの値。記録は 1 度だけ読む。"""
    low = min(a for a, _ in windows) - 3 * 86400
    beats, seen, first = read_watchers(low)
    rows = read_usage_rows()
    reports, written = report_seats()
    given = assignments(rows, seen, reports)
    out = []
    for start, end in windows:
        if first is None or first > start + GAP:
            raise Unreadable("見張りの記録が窓の頭 %s に届かない" % iso(start))
        if rows[0][0] > start:
            raise Unreadable("使用量の記録が窓の頭 %s に届かない" % iso(start))
        window = [[start, end]]
        run = cross(running_spans(beats), window)
        if not run:
            raise Unreadable("窓 %s 〜 %s に陣が動いた記録が無い" % (iso(start), iso(end)))
        spans, unclosed = seat_spans(given, seen, written, end)
        held = {s: cross(spans.get(s, []), run) for s in ALL}
        full = {}
        for name, seats in (("all7", ALL), ("six", SIX)):
            both = run
            for seat in seats:
                both = cross(both, held[seat])
            full[name] = {"hours": round(total(both) / 3600, 2),
                          "percent": round(100 * total(both) / total(run), 1)}
        here = [r for r in given if start <= r[0] < end and r[2] != "gunshi"]
        feet = [r for r in here if r[2] in ALL]
        opened = {r[1] for r in given}
        unrecorded = {tid for (agent, tid), lines in seen.items()
                      if agent in ALL and tid not in opened and any(start <= t < end for t, _ in lines)}
        weekly = usage(rows, start, end)
        hours = total(run) / 3600
        out.append({
            "from": iso(start), "to": iso(end),
            "running_hours": round(hours, 2),
            "full_7": full["all7"], "full_1to6": full["six"],
            "busy_seats_average": round(sum(total(held[s]) for s in ALL) / total(run), 2),
            "seat_percent": {s: round(100 * total(held[s]) / total(run), 1) for s in ALL},
            "usage": weekly,
            "usage_points_per_running_hour": round(weekly["points"] / hours, 2),
            "tasks_given": len(feet),
            "cmds": len({m.group(1) for m in (re.match(r"subtask_(\d+)", r[1]) for r in feet) if m}),
            "tasks_unknown_seat": sum(1 for r in here if r[2] is None),
            "tasks_without_close": sum(1 for t, cut, _ in unclosed if t < end and start < cut < end),  # 末でまだ持つ任は数えない
            "tasks_without_open": len(unrecorded),
        })
    return out


ROWS = (
    ("陣が動いていた時間(h)", lambda v: v["running_hours"]),
    ("足軽1〜7 が全員埋まっていた時間(h)", lambda v: v["full_7"]["hours"]),
    ("同・動いていた時間に対する割合(%)", lambda v: v["full_7"]["percent"]),
    ("足軽1〜6 が全員埋まっていた時間(h)", lambda v: v["full_1to6"]["hours"]),
    ("同・割合(%)", lambda v: v["full_1to6"]["percent"]),
    ("同時に任を持っていた席の平均", lambda v: v["busy_seats_average"]),
    ("週の使用量の増えた分(点)", lambda v: v["usage"]["points"]),
    ("動いていた 1 時間あたりの点", lambda v: v["usage_points_per_running_hour"]),
    ("週の途中の戻しの回数", lambda v: v["usage"]["mid_week_resets"]),
    ("足軽へ配った任", lambda v: v["tasks_given"]),
    ("その任の cmd の数", lambda v: v["cmds"]),
) + tuple(("%s が持っていた割合(%%)" % s, lambda v, s=s: v["seat_percent"][s]) for s in ALL) + (
    ("席の分からない任(数えていない)", lambda v: v["tasks_unknown_seat"]),
    ("閉じの記録の無い任", lambda v: v["tasks_without_close"]),
    ("配りの記録の無い任(数えていない)", lambda v: v["tasks_without_open"]),
)


def table(heads, values, difference=False):
    """値の表。difference の時は末の 2 列(後 - 前)の差を足す。"""
    heads = list(heads) + (["差(後 - 前)"] if difference else [])
    out = ["| 値 | %s |" % " | ".join(heads), "|---|%s" % ("---|" * len(heads))]
    for name, pick in ROWS:
        cells = [str(pick(v)) for v in values]
        if difference:
            cells.append("%+g" % round(pick(values[-1]) - pick(values[-2]), 2))
        out.append("| %s | %s |" % (name, " | ".join(cells)))
    weeks = ["週の区切りごとの終わりの値(%) " + h + ": " + "・".join(
        "%s に戻る週 %g" % (w["resets_at"], w["last_value"]) for w in v["usage"]["weeks"])
        for h, v in zip(heads, values)]
    return "\n".join(out) + "\n\n" + "\n".join("- " + w for w in weeks)


LIMITS = """## 比べの限り

- 同じ週に cmd の量も中身も変わる。増減を席替え(足軽7 を Haiku から Sonnet へ)だけのせいとは言えない。
- 週の使用量はアカウント全体の 1 つの %(全モデル共通)。陣の外で使った分も入る。
- 使用量は任の配りと閉じの時にだけ記される。週の区切りの直前の、記されていない使用は落ちる。
- 「任を持っていた」は配りから閉じまで。待ち(点検の返し・push 待ちなど)で手が止まっていた時間も入る。
- 陣が動いていた時間には、夜など任を配っていない時間も入る。"""


def paper(since, before_earlier, before, after):
    values = [v for v in (before_earlier, before, after) if v]
    heads = (["その前の 7 日"] if before_earlier else []) + ["替える前の 7 日", "替えた後の 7 日"]
    windows = "\n".join("- %s: %s 〜 %s" % (h, v["from"], v["to"]) for h, v in zip(heads, values))
    return ("# cmd_547 足軽7 の席替えの前後の比べ\n\n席を替えた刻: %s(scripts/seat_load.py が %s に作った)\n\n%s\n\n%s\n\n%s\n"
            % (iso(since), iso(int(time.time())), windows, table(heads, values, difference=True), LIMITS))


def send(text):
    """家老の inbox へ 1 通。文にバッククォートは入れない。"""
    try:
        r = subprocess.run(["bash", os.path.join(ROOT, "scripts", "inbox_write.sh"), "karo", text.replace("`", ""),
                            "info", "seat_load"], stdin=subprocess.DEVNULL, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0


def write(path, text):
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".tmp", path)


def load_armed():
    """arm の中身。arm していなければ None。"""
    try:
        with open(ARMED, encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as e:
        raise Unreadable("logs/seat_load/armed.json が読めない(%s)" % type(e).__name__)
    if not isinstance(data, dict) or not isinstance(data.get("since"), str):
        raise Unreadable("logs/seat_load/armed.json の中身の形が違う")
    return data


def tell_failure(now, why):
    mark = os.path.join(STATE, "failed")
    today = iso(now)[:10]
    try:
        with open(mark, encoding="utf-8") as f:
            if f.read().strip() == today:
                return 0
    except OSError:
        pass
    if not send("席の前後の比べ(cmd_547)の紙が作れていない: %s。直すまで毎日の走りがやり直して知らせる"
                "(scripts/seat_load.py)。" % why):
        print("seat_load: 家老の inbox へ送れなかった", file=sys.stderr)
        return 1
    write(mark, today + "\n")
    print("seat_load: 作れない事を知らせた: %s" % why)
    return 0


def due(now):
    try:
        armed = load_armed()
        if armed is None or armed.get("sent"):
            return 0
        since = epoch(armed["since"])
        if now < since + DAYS * 86400:
            return 0
        span = DAYS * 86400
        before, after = measure([(since - span, since), (since, since + span)])
        try:
            earlier = measure([(since - 2 * span, since - span)])[0]
        except Unreadable:
            earlier = None  # 幅を見るための足し。記録が届かなければ前と後だけ
        os.makedirs(os.path.join(ROOT, os.path.dirname(PAPER)), exist_ok=True)
        write(os.path.join(ROOT, PAPER), paper(since, earlier, before, after))
        # 出し済みの印が書けないのに送ると毎日出るので、書ける事を先に見る
        write(ARMED, json.dumps(armed) + "\n")
    except Unreadable as e:
        return tell_failure(now, str(e))
    except Exception as e:  # 知らない形の壊れでも黙らない
        return tell_failure(now, "%s: %s" % (type(e).__name__, str(e)[:200]))
    text = ("席の前後の比べ(cmd_547)の紙ができた: %s。全 7 席が埋まった時間 前 %g h(%g%%) 後 %g h(%g%%)・"
            "週の使用量の増えた分 前 %g 点 後 %g 点。席替えだけのせいとは言えない(紙の比べの限り)。殿へ報告せよ。" % (
                PAPER, before["full_7"]["hours"], before["full_7"]["percent"], after["full_7"]["hours"],
                after["full_7"]["percent"], before["usage"]["points"], after["usage"]["points"]))
    if not send(text):
        print("seat_load: 家老の inbox へ送れなかった(次の回に送り直す)", file=sys.stderr)
        return 1
    armed["sent"] = iso(now)
    write(ARMED, json.dumps(armed) + "\n")
    print("seat_load: sent %s" % PAPER)
    return 0


def loop_is_old():
    """動いている毎日の走りが、呼び口を持つ今の script より前に起きたか。分からなければ False。"""
    try:
        return (os.stat(os.path.join(ROOT, "logs", "schedule_daily", "loop.pid")).st_mtime
                < os.stat(os.path.join(ROOT, "scripts", "factory", "schedule-daily")).st_mtime)
    except OSError:
        return False


def arm(since, replace):
    iso_since = iso(epoch(since))
    try:
        armed = load_armed()
    except Unreadable as e:
        if not replace:
            print("seat_load: %s(--replace で書き直せる)" % e, file=sys.stderr)
            return 1
        armed = None
    if armed is not None and not replace:
        print("seat_load: もう渡してある(since=%s%s)。替えるなら --replace" % (
            armed["since"], " 出し済み" if armed.get("sent") else ""), file=sys.stderr)
        return 1
    write(ARMED, json.dumps({"since": iso_since}) + "\n")
    print("seat_load: armed since=%s。%s 以後の毎日の走りで比べの紙が出る" % (iso_since, iso(epoch(iso_since) + DAYS * 86400)))
    if loop_is_old():
        print("seat_load: 注意: 動いている schedule-daily は今の script より前に起きている。起こし直さないと比べは出ない"
              "(docs/factory/schedule-daily.md の「席の前後の比べ」)")
    return 0


def main(argv):
    ap = argparse.ArgumentParser(prog="seat_load.py")
    ap.add_argument("command", nargs="?", choices=("arm", "due"))
    ap.add_argument("--from", dest="start")
    ap.add_argument("--to", dest="end")
    ap.add_argument("--since")
    ap.add_argument("--now")
    ap.add_argument("--replace", action="store_true")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    if a.command is None and not (a.start and a.end) or a.command == "arm" and not a.since:
        ap.print_usage(sys.stderr)
        return 2
    try:
        if a.command is None:
            values = measure([(epoch(a.start), epoch(a.end))])
            print(json.dumps(values[0], ensure_ascii=False, indent=2) if a.json
                  else table(["%s 〜 %s" % (values[0]["from"], values[0]["to"])], values))
            return 0
        if a.command == "due" and not os.path.exists(ARMED):
            return 0
        os.makedirs(STATE, exist_ok=True)
        with open(os.path.join(STATE, "lock"), "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if a.command == "arm":
                return arm(a.since, a.replace)
            return due(epoch(a.now) if a.now else int(time.time()))
    except BlockingIOError:
        return 0
    except Unreadable as e:
        print("seat_load: %s" % e, file=sys.stderr)
        return 1
    except OSError as e:
        print("seat_load: 動けなかった: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
