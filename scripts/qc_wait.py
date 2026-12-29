#!/usr/bin/env python3
"""軍師の点検の待ち時間と、足軽の空きの知らせの線の試しを、記録から測る(cmd_550・殿の命 factory304)。読むだけ。

打ち方:
  qc_wait.py --from <刻> --to <刻> [--json]     (刻= 2026-12-29T13:27。日本時間)

点検の待ち時間の数え方(入れる前も後もこの 1 本):
  届いた刻   logs/usage/task_usage.tsv の足軽の任の close。足軽の report_received が軍師へ届くと inbox_write.sh が
             その場で done.sh task を呼ぶので、この行が便りの届いた刻になる。
  判じた刻   queue の下の軍師の報告(type: quality_check か、qa_decision の在る物)のうち、その任を
             ashigaru_task_id・covers で名指しした最初の物の timestamp(どちらも無ければ task_id の qc_X)。
             軍師はこの直後に家老へ便りを送る。supersedes・hands・本文に名が出るだけの物は判じに数えない。
  1 件       届いた 1 回と、その後の最初の判じの組。直して出し直した物は、届いた回ごとに 1 件(任の番号が変わっても
             同じでも)。判じの前に同じ配りが 2 度閉じた時は、早い方から数えて 1 件にする。同じ番号で配り直した
             任は、判じの前の最後の配りより後の閉じから数える(前の閉じは判じの記録の無い閉じ)。
  待ち       壁の時計の分と、陣が動いていた時間だけの分の 2 通り。
  同時の件数 届いてから判じるまでの区間が重なった数の最大(壁の時計)。

空きの知らせの試しの数え方:
  席が任を持っていた時間(seat_load.py と同じ)を 60 秒ごとに打ち直す。任を持たない席が N 席以上のまま M 分で
  1 通、その後は 30 分あけて 1 通。条件が崩れるか陣が止まれば数え直し(見張り役と同じ)。
  開いた cmd は台帳と archive の timestamp から completed_at まで。途中の waiting・blocked は記録に無いので
  開いた内に数える。全員待機の知らせに譲る分・前の便りが未読の分・配れない訳の記し・夜の抑えは数えに入れない。

陣が動いていた時間と席の区間は seat_load.py の関数を使う(同じ値になるように 1 本にする)。
環境変数(試験の差替口): QC_WAIT_ROOT
終了の値: 0=出した / 1=読めない / 2=使い方
"""
import argparse
import bisect
import collections
import datetime
import glob
import json
import math
import os
import re
import statistics
import sys

sys.dont_write_bytecode = True  # 読むだけ: scripts/ に __pycache__ も作らない
HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)        # -I で打っても隣の seat_load を読める
import seat_load  # noqa: E402

ROOT = os.environ.get("QC_WAIT_ROOT") or os.path.dirname(HERE)
seat_load.ROOT = ROOT

SKEW = 120        # 判じの刻が届いた刻より少し早く記されるずれの幅(秒)
STEP = 60         # 打ち直しの刻み(秒)
REPEAT = 30 * 60  # 同じ知らせをあける時間
FOLLOW = 15 * 60  # 「知らせの後すぐ配りがあった」と数える幅
SIX = seat_load.SIX
ALL = seat_load.ALL
LINES = ((4, 15), (3, 15), (4, 10), (3, 10), (2, 15))  # (席, 分)。頭が今の線
NAME = r"subtask_[0-9a-z_]+"


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def stamp_of(text, key="timestamp", indent=4):
    m = re.search(r"""^[ \t]{0,%d}%s:[ \t]*["']?(\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d)?(?:[+-]\d\d:\d\d)?)""" % (indent, key),
                  text, re.M)
    return seat_load.epoch(m.group(1)) if m else None


def judgments():
    """軍師の判じの報告 [(刻, 名指しした任の集合, 合否)] を刻の順に。"""
    out = []
    for path in glob.glob(os.path.join(ROOT, "queue", "**", "gunshi*.yaml"), recursive=True):
        text = read(path)
        verdict = re.search(r"""^[ \t]*qa_decision:[ \t]*["']?(\w+)""", text, re.M)
        if not (verdict or re.search(r"""^[ \t]*type:[ \t]*["']?quality_check""", text, re.M)):
            continue
        at = stamp_of(text)
        if at is None:
            continue
        fields = re.findall(r"^[ \t]*(?:ashigaru_task_id|covers):(.*(?:\n[ \t]*-[ \t].*)*)", text, re.M)
        names = {n for field in fields for n in re.findall(NAME, field)}
        if not names:
            tid = re.search(r"""^task_id:[ \t]*["']?qc_([0-9a-z_]+)""", text, re.M)
            names = {"subtask_" + tid.group(1)} if tid else set()
        if names:
            out.append((at, names, verdict.group(1) if verdict else "?"))
    out.sort(key=lambda j: j[0])
    return out


def arrivals(rows, given, reports):
    """{足軽の任: [届いた刻]}。"""
    seats = {r[1]: r[2] for r in given}
    out = collections.defaultdict(list)
    for t, event, tid, _, _, _ in rows:
        if event != "close" or not tid.startswith("subtask_"):
            continue
        seat = seats.get(tid)
        feet = seat in ALL if seat else any(a.startswith("ashigaru") for a in reports.get(tid, ()))
        if feet:
            out[tid].append(t)
    return out


def pair(came, given, judged):
    """[(届いた刻, 判じた刻, 任, 合否, 同じ判じにまとめた閉じの数)] と、判じの無い [(届いた刻, 任)]。"""
    opens = collections.defaultdict(list)
    for row in given:  # 刻の順
        opens[row[1]].append(row[0])
    used = collections.defaultdict(int)  # 任ごとの、片づいた閉じの数
    items, left = [], []
    for at, names, verdict in judged:
        for tid in sorted(names):
            times = came.get(tid)
            if not times:
                continue
            upto = bisect.bisect_right(times, at + SKEW)
            if upto <= used[tid]:
                continue
            last = bisect.bisect_right(opens[tid], times[upto - 1])
            first = max(used[tid], bisect.bisect_left(times, opens[tid][last - 1]) if last else 0)
            left += [(t, tid) for t in times[used[tid]:first]]
            items.append((times[first], at, tid, verdict, upto - first - 1))
            used[tid] = upto
    left += [(t, tid) for tid, times in came.items() for t in times[used[tid]:]]
    return sorted(items), sorted(left)


def spread(values):
    """中央値・90% の値(下から数えて 90% 番目)・最大(分)。"""
    v = sorted(values)
    if not v:
        return {"median": None, "p90": None, "max": None}
    return {"median": round(statistics.median(v), 1), "p90": round(v[math.ceil(0.9 * len(v)) - 1], 1),
            "max": round(v[-1], 1)}


def most_at_once(spans):
    """区間が重なった数の最大と、そうなった最初の刻。"""
    marks = sorted([(a, 1) for a, b in spans if b > a] + [(b, -1) for a, b in spans if b > a])
    now = best = 0
    when = None
    for t, d in marks:
        now += d
        if now > best:
            best, when = now, t
    return best, when


def waits(start, end, rows, given, reports, running):
    judged = judgments()
    items, left = pair(arrivals(rows, given, reports), given, judged)
    here = [i for i in items if start <= i[0] < end]
    wall = [max(j - a, 0) / 60 for a, j, _, _, _ in here]
    live = [seat_load.total(seat_load.cross(running, [[a, j]] if j > a else [])) / 60 for a, j, _, _, _ in here]
    best, when = most_at_once([(a, j) for a, j, _, _, _ in here])
    longest = max(here, key=lambda i: i[1] - i[0]) if here else None
    times = collections.Counter(i[2] for i in here)
    none = [tid for t, tid in left if start <= t < end]
    named = set().union(*[names for _, names, _ in judged])
    return {
        "count": len(here),
        "wall_minutes": spread(wall),
        "running_minutes": spread(live),
        "over_60_wall": sum(1 for w in wall if w > 60),
        "most_waiting": best,
        "most_waiting_at": seat_load.iso(when) if when else None,
        "longest": {"task": longest[2], "came": seat_load.iso(longest[0]), "judged": seat_load.iso(longest[1])}
        if longest else None,
        "not_pass": sum(1 for i in here if i[3] != "pass"),
        "same_task_again": sum(n - 1 for n in times.values()),
        "extra_closes_merged": sum(i[4] for i in here),
        "without_judgment": len(none),
        "without_judgment_but_named": sum(1 for tid in none if tid in named),
    }


def cmd_spans():
    """開いた cmd の区間 [[始め, 終わり]](merged)と、終わりの刻が分からず数えなかった cmd の数。"""
    found = {}
    files = [os.path.join(ROOT, "queue", "shogun_to_karo.yaml")]
    files += sorted(glob.glob(os.path.join(ROOT, "queue", "archive", "cmds", "*.yaml")))
    for path in files:
        if not os.path.exists(path):
            continue
        text = read(path)
        heads = list(re.finditer(r"^([ \t]*)- id:[ \t]*[\"']?(cmd_[0-9A-Za-z_]+)", text, re.M))
        for i, head in enumerate(heads):
            block = text[head.end():heads[i + 1].start() if i + 1 < len(heads) else len(text)]
            pad = " " * (len(head.group(1)) + 2)

            def field(key):
                m = re.search(r"""^%s%s:[ \t]*["']?([^"'\s#]+)""" % (pad, key), block, re.M)
                return m.group(1) if m else None

            begin, done, status = field("timestamp"), field("completed_at"), field("status") or ""
            try:
                begin = seat_load.epoch(begin) if begin else None
                done = seat_load.epoch(done) if done else None
            except seat_load.Unreadable:
                begin = None
            old = found.get(head.group(2))
            if old is None or old[1] is None:
                found[head.group(2)] = (begin, done, status)
    spans, unknown = [], 0
    for begin, done, status in found.values():
        closed = status in ("done", "done_with_caveat", "superseded", "cancelled", "failed") \
            or status.startswith(("superseded_", "cancelled_", "failed_"))
        if begin is None or (done is None and closed):
            unknown += 1
            continue
        spans.append((begin, done if done is not None else 2 ** 40))
    if not spans:
        raise seat_load.Unreadable("開いた cmd を読める台帳の行が無い")
    return seat_load.merged(spans), unknown


def holds(spans, starts, t):
    i = bisect.bisect_right(starts, t) - 1
    return i >= 0 and t < spans[i][1]


def simulate(held, seats, running, need, minutes):
    """知らせを出す刻の列。"""
    starts = {s: [a for a, _ in held.get(s, [])] for s in seats}
    out = []
    for a, b in running:
        since = sent = None
        for t in range(a, b, STEP):
            idle = sum(1 for s in seats if not holds(held.get(s, []), starts[s], t))
            if idle < need:
                since = sent = None
                continue
            since = t if since is None else since
            if t - since >= minutes * 60 and (sent is None or t - sent >= REPEAT):
                out.append(t)
                sent = t
    return out


def sent_notices(start, end):
    """家老の見張り役が実際に出した空きの知らせの数(on の時の通。observe の行は別に数える)。"""
    path = os.path.join(ROOT, "logs", "inbox_watcher_karo.log")
    out = {"notify": 0, "observe": 0}
    with open(path, "rb") as f:
        for line in f:
            m = re.match(rb"\[\w{3} (\w{3}) +(\d+) (\d\d):(\d\d):(\d\d) JST (\d{4})\] \[IDLE-SEATS\] (notify|observe) agent=", line)
            if not m:
                continue
            at = int(datetime.datetime(int(m.group(6)), seat_load.MONTHS[m.group(1).decode()], int(m.group(2)),
                                       int(m.group(3)), int(m.group(4)), int(m.group(5))).timestamp())
            if start <= at < end:
                out[m.group(7).decode()] += 1
    return out


def idle_table(start, end, given, held, running):
    cmds, unknown = cmd_spans()
    begins = [a for a, _ in cmds]
    opened = sorted(r[0] for r in given if r[2] in ALL)
    days = (end - start) / 86400
    rows = []
    for seats in (ALL, SIX):
        for need, minutes in LINES:
            sent = simulate(held, seats, running, need, minutes)
            with_cmd = [t for t in sent if holds(cmds, begins, t)]
            followed = sum(1 for t in with_cmd
                           if bisect.bisect_right(opened, t) < bisect.bisect_right(opened, t + FOLLOW))
            rows.append({
                "seats": "1〜%d" % len(seats), "need": need, "minutes": minutes,
                "all": len(sent), "all_per_day": round(len(sent) / days, 1),
                "with_cmd": len(with_cmd), "with_cmd_per_day": round(len(with_cmd) / days, 1),
                "followed_percent": round(100 * followed / len(with_cmd), 1) if with_cmd else None,
            })
    return {"days": round(days, 2), "cmds_without_end": unknown, "sent": sent_notices(start, end), "lines": rows}


def measure(start, end):
    if end <= start:
        raise seat_load.Unreadable("期間の終わりが始めより後でない")
    beats, seen, first = seat_load.read_watchers(start - 3 * 86400)
    rows = seat_load.read_usage_rows()
    if first is None or first > start + seat_load.GAP:
        raise seat_load.Unreadable("見張りの記録が期間の頭 %s に届かない" % seat_load.iso(start))
    if rows[0][0] > start:
        raise seat_load.Unreadable("使用量の記録が期間の頭 %s に届かない" % seat_load.iso(start))
    running = seat_load.running_spans(beats)
    inside = seat_load.cross(running, [[start, end]])
    if not inside:
        raise seat_load.Unreadable("期間に陣が動いた記録が無い")
    reports, written = seat_load.report_seats()
    given = seat_load.assignments(rows, seen, reports)
    held, _ = seat_load.seat_spans(given, seen, written, end)
    return {"from": seat_load.iso(start), "to": seat_load.iso(end),
            "running_hours": round(seat_load.total(inside) / 3600, 2),
            "review_wait": waits(start, end, rows, given, reports, running),
            "idle_notice": idle_table(start, end, given, held, inside)}


def text(v):
    w, n = v["review_wait"], v["idle_notice"]
    out = ["## 点検の待ち時間 %s 〜 %s" % (v["from"], v["to"]), "",
           "| 値 | 壁の時計 | 陣が動いていた時間だけ |", "|---|---|---|"]
    for name, key in (("中央値(分)", "median"), ("90% の値(分)", "p90"), ("一番長い物(分)", "max")):
        out.append("| %s | %s | %s |" % (name, w["wall_minutes"][key], w["running_minutes"][key]))
    out += ["", "| 値 | |", "|---|---|",
            "| 件数 | %d |" % w["count"],
            "| 60 分を超えた件数(壁の時計) | %d |" % w["over_60_wall"],
            "| 同時に待っていた件数の最大 | %d(%s) |" % (w["most_waiting"], w["most_waiting_at"]),
            "| 一番長い物 | %s |" % ("%(task)s(%(came)s 届き・%(judged)s 判じ)" % w["longest"] if w["longest"] else "無し"),
            "| 合格でない判じの件数 | %d |" % w["not_pass"],
            "| 同じ任を 2 度目より後に判じた件数 | %d |" % w["same_task_again"],
            "| 同じ判じにまとめた 2 度目の閉じ | %d |" % w["extra_closes_merged"],
            "| 判じの記録の無い閉じ(数えていない) | %d |" % w["without_judgment"],
        "| うち別の回の判じに名の在る任(閉じより先の判じ・閉じ直し) | %d |" % w["without_judgment_but_named"],
            "", "## 空きの知らせの線の試し(陣が動いていた %s 時間・%s 日)" % (v["running_hours"], n["days"]), "",
            "| 数える足軽 | 線 | 条件を満たす通数(1 日) | うち開いた cmd が在る通数(1 日) | うち 15 分以内に配りがあった割合(%) |",
            "|---|---|---|---|---|"]
    for r in n["lines"]:
        out.append("| %s | %d 席・%d 分 | %d(%s) | %d(%s) | %s |" % (
            r["seats"], r["need"], r["minutes"], r["all"], r["all_per_day"],
            r["with_cmd"], r["with_cmd_per_day"], r["followed_percent"]))
    out += ["", "- 期間に実際に出た知らせ: 届いた %d 通・observe の記し %d 通(旗が off の間は 0)" % (n["sent"]["notify"], n["sent"]["observe"]),
            "- 終わりの刻が分からず数えなかった cmd: %d" % n["cmds_without_end"]]
    return "\n".join(out)


def main(argv):
    ap = argparse.ArgumentParser(prog="qc_wait.py")
    ap.add_argument("--from", dest="start", required=True)
    ap.add_argument("--to", dest="end", required=True)
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    try:
        v = measure(seat_load.epoch(a.start), seat_load.epoch(a.end))
    except (seat_load.Unreadable, OSError) as e:
        print("qc_wait: %s" % e, file=sys.stderr)
        return 1
    print(json.dumps(v, ensure_ascii=False, indent=2) if a.json else text(v))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
