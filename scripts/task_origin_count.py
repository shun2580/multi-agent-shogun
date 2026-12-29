#!/usr/bin/env python3
"""cmd ごとの作業の task の数と、出所の内訳を記録から数える(cmd_546・殿の命 factory298)。読むだけ。

打ち方: task_origin_count.py cmd_N [cmd_M ...]
全 task = その cmd の足軽の task_id(subtask_…)を、次の 3 つから重ねずに集めた物(点検の task は数えない):
  queue/reports と queue/archive/reports の ashigaru*_report*.yaml の parent_cmd と task_id / queue/outcomes.tsv の cmd と task の列 /
  足軽の inbox(queue/inbox と queue/archive)の subtask_N…
この 3 つのどれにも残らない task は、全にも内訳にも入らない(例: cmd_546 の subtask_546b の noticed の 3 件)。
出所 = 次の順で 1 つ: 手で分けた表 queue/metrics/task_origin.tsv(task_id<TAB>cmd|redo|noticed)→ 報告の
  origin の行(report_skeleton.sh が task の YAML から写す)→ どちらも無ければ「分けられない」。
  cmd = cmd の分解 / redo = 点検の否の直し / noticed = 気づきから作った直し(例外の物も)。
出る行: cmd_N <TAB> 全=.. <TAB> 気づきから=.. <TAB> cmd=.. <TAB> redo=.. <TAB> 分けられない=..
環境変数(試験の差替口): TASK_ORIGIN_ROOT
"""
import glob
import os
import re
import sys

ROOT = os.environ.get("TASK_ORIGIN_ROOT") or os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
KINDS = ("cmd", "redo", "noticed")


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError as e:
        sys.exit("task_origin_count: 読めない: %s (%s)" % (path, e.strerror))


def field(text, name):
    m = re.search(r"^%s:[ \t]*[\"']?([A-Za-z0-9_]+)" % name, text, re.M)
    return m.group(1) if m else ""


def count(cmd):
    number = cmd[len("cmd_"):]
    task = re.compile(r"subtask_%s[a-z][A-Za-z0-9_]*" % number)
    found = {}
    # 古い cmd の報告は queue/archive/reports へ移される。先に読み、今の報告の origin を後から重ねる
    paths = []
    for where in (("archive", "reports"), ("reports",)):
        paths += sorted(glob.glob(os.path.join(ROOT, "queue", *where, "ashigaru*_report*.yaml")))
    for path in paths:
        text = read(path)
        tid = field(text, "task_id")
        if field(text, "parent_cmd") == cmd and tid.startswith("subtask_"):
            origin = field(text, "origin")
            found[tid] = origin if origin in KINDS else found.get(tid, "")
    outcomes = os.path.join(ROOT, "queue", "outcomes.tsv")
    if os.path.exists(outcomes):
        for line in read(outcomes).split("\n"):
            cell = line.split("\t")
            if len(cell) > 2 and cell[1] == cmd and cell[2].startswith("subtask_"):
                found.setdefault(cell[2], "")
    for where in ("inbox/ashigaru*.yaml", "archive/inbox_ashigaru*.yaml"):
        for path in glob.glob(os.path.join(ROOT, "queue", *where.split("/"))):
            for tid in task.findall(read(path)):
                found.setdefault(tid, "")
    table = os.path.join(ROOT, "queue", "metrics", "task_origin.tsv")
    if os.path.exists(table):
        for line in read(table).split("\n"):
            cell = line.strip().split("\t")
            if len(cell) >= 2 and cell[0] in found and cell[1] in KINDS:
                found[cell[0]] = cell[1]
    n = {k: sum(1 for v in found.values() if v == k) for k in KINDS + ("",)}
    return "%s\t全=%d\t気づきから=%d\tcmd=%d\tredo=%d\t分けられない=%d" % (
        cmd, len(found), n["noticed"], n["cmd"], n["redo"], n[""])


def main(argv):
    if not argv or not all(re.fullmatch(r"cmd_[0-9]+", a) for a in argv):
        print("usage: task_origin_count.py cmd_N [cmd_M ...]", file=sys.stderr)
        return 2
    for cmd in argv:
        print(count(cmd))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
