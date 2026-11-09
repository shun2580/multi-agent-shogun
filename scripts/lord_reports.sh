#!/usr/bin/env bash
# lord_reports.sh — 殿への報告の受け渡し台帳 queue/lord_reports.yaml の操作 (cmd_274)
#
# 家老が追記(append)し、将軍が未報告を読み(unread)・語り終えたら told に改め(told)、
# watcher が起こす要否を機械で読む(pending)。台帳は inbox とは別の経路。
#
# 使い方:
#   bash scripts/lord_reports.sh append --cmd=<id> --kind=decision|result   (本文は標準入力)
#       新しい id を標準出力へ1行。status: unread で末尾に足す。(家老が使う)
#       例: printf '%s\n' "結論: ..." | bash scripts/lord_reports.sh append --cmd=cmd_274 --kind=result
#       本文は末尾の空白・改行を除いて改行1つで保存する。空の本文は拒む(exit 2)。
#   bash scripts/lord_reports.sh unread
#       unread の件だけを、decision を先・同じ種類の中は古い順(追記順)に、人が読む形で出す。
#       1件ごとの見出し行(id・種類・cmd・作成時刻)と本文のみ。ファイル全体は出さぬ。
#       無ければ何も出さず exit 0。(将軍が使う)
#   bash scripts/lord_reports.sh told <id> [<id>...]
#       その件を status: told・told_at=今 に改める。told の件は消さない(記録として残る)。
#       すでに told の件は何も変えず成功。無い id があれば、有る分は改めた上で
#       stderr に無い id を列挙して exit 1。(将軍が使う)
#   bash scripts/lord_reports.sh pending
#       unread の件を『<id><TAB><created_at の epoch 秒>』で1行ずつ。機械読み用。(watcher が使う)
#       created_at が読めぬ件は epoch 0(=最古扱い。黙って落とさず、30分の知らせが先に出る側へ倒す)
#       とし、stderr に警告する。
#
# 台帳の形(queue/lord_reports.yaml・.gitignore の * で追跡外。commit しない):
#   reports:
#   - id: lr_20261109_190500_0123      # lr_<日付>_<時刻>_<乱4桁>
#     cmd: cmd_274
#     kind: decision                   # decision(殿の判断が要る) | result(終わった・止まった)
#     status: unread                   # unread | told
#     created_at: '2026-11-09T19:05:00+09:00'
#     told_at: ''
#     body: |
#       (様式の本文)
#
# 守り:
#   - 排他は <台帳>.lock への flock(書き込み系 append/told のみ。読み系は原子置換ゆえ不要)。
#   - 書き換えは同じディレクトリの一時ファイルへ書いて os.replace の原子置換。
#   - 台帳が壊れていたら何も書き換えず exit 3(黙って壊すより止まる側)。python3 の yaml が無ければ exit 4。
#   - 様式(400字・内部番号の説明など)は検査しない(原文の禁止: 様式チェックの hook・番兵の新設)。
#
# 環境変数:
#   LORD_REPORTS_FILE  台帳の場所(既定: <このスクリプトの親>/queue/lord_reports.yaml)。試験で差し替える。
#
# 終了コード: 0 成功 / 1 told に無い id / 2 使い方の誤り / 3 台帳が壊れている / 4 python3 か yaml が無い

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LORD_REPORTS_FILE="${LORD_REPORTS_FILE:-$SCRIPT_DIR/../queue/lord_reports.yaml}"

command -v python3 >/dev/null 2>&1 || { echo "lord_reports.sh: python3 が無い" >&2; exit 4; }

IFS= read -r -d '' PY <<'PYEOF'
import datetime
import fcntl
import os
import random
import sys
import tempfile

try:
    import yaml
except ImportError:
    sys.stderr.write("lord_reports.sh: python3 の yaml (PyYAML) が無い\n")
    sys.exit(4)

PATH = os.environ["LORD_REPORTS_FILE"]
KIND_RANK = {"decision": 0, "result": 1}


class Dumper(yaml.SafeDumper):
    pass


def _str(dumper, data):
    if "\n" in data:
        return dumper.represent_scalar("tag:yaml.org,2002:str", data, style="|")
    return dumper.represent_scalar("tag:yaml.org,2002:str", data)


Dumper.add_representer(str, _str)


def die(code, msg):
    sys.stderr.write("lord_reports.sh: %s\n" % msg)
    sys.exit(code)


def load():
    """台帳を読んで reports のリストを返す。無い/空なら []。壊れていれば exit 3。"""
    try:
        with open(PATH, encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        return []
    try:
        data = yaml.safe_load(text)
    except yaml.YAMLError as e:
        die(3, "台帳が壊れている(%s): %s" % (PATH, str(e).splitlines()[0]))
    if data is None:
        return []
    if not isinstance(data, dict) or not isinstance(data.get("reports", []), (list, type(None))):
        die(3, "台帳の形が違う(reports がリストでない): %s" % PATH)
    reports = data.get("reports") or []
    for r in reports:
        if not isinstance(r, dict) or not r.get("id"):
            die(3, "台帳の件に id が無い: %s" % PATH)
    return reports


def save(reports):
    """同じディレクトリの一時ファイルへ書いて原子置換。"""
    text = yaml.dump({"reports": reports}, Dumper=Dumper, sort_keys=False,
                     allow_unicode=True, width=10**6, default_flow_style=False)
    d = os.path.dirname(os.path.abspath(PATH))
    fd, tmp = tempfile.mkstemp(prefix=".lord_reports.", suffix=".tmp", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o644)
        os.replace(tmp, PATH)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


class Locked:
    def __enter__(self):
        os.makedirs(os.path.dirname(os.path.abspath(PATH)), exist_ok=True)
        self.f = open(PATH + ".lock", "a")
        fcntl.flock(self.f, fcntl.LOCK_EX)
        return self

    def __exit__(self, *a):
        self.f.close()  # close で flock も解ける


def now():
    return datetime.datetime.now().astimezone().replace(microsecond=0)


def s(v):
    return "" if v is None else str(v)


def epoch(created_at):
    if isinstance(created_at, datetime.datetime):
        dt = created_at
    else:
        try:
            dt = datetime.datetime.fromisoformat(s(created_at))
        except ValueError:
            return None
    if dt.tzinfo is None:
        dt = dt.astimezone()  # 時差なしはローカル時刻とみなす
    return int(dt.timestamp())


def cmd_append(args):
    cmd = kind = None
    i = 0
    while i < len(args):
        a = args[i]
        if a.startswith("--cmd="):
            cmd = a[6:]
        elif a.startswith("--kind="):
            kind = a[7:]
        elif a == "--cmd" and i + 1 < len(args):
            i += 1
            cmd = args[i]
        elif a == "--kind" and i + 1 < len(args):
            i += 1
            kind = args[i]
        else:
            die(2, "append: 不明な引数: %s" % a)
        i += 1
    if not cmd:
        die(2, "append: --cmd=<id> が要る")
    if kind not in KIND_RANK:
        die(2, "append: --kind=decision|result が要る")
    body = sys.stdin.read().rstrip()
    if not body.strip():
        die(2, "append: 本文(標準入力)が空")
    body += "\n"
    with Locked():
        reports = load()
        ids = {s(r.get("id")) for r in reports}
        t = now()
        while True:
            rid = "lr_%s_%04d" % (t.strftime("%Y%m%d_%H%M%S"), random.randrange(10000))
            if rid not in ids:
                break
        reports.append({
            "id": rid, "cmd": cmd, "kind": kind, "status": "unread",
            "created_at": t.isoformat(), "told_at": "", "body": body,
        })
        save(reports)
    print(rid)


def cmd_unread(args):
    if args:
        die(2, "unread: 引数は取らぬ")
    unread = [r for r in load() if s(r.get("status")) == "unread"]
    unread.sort(key=lambda r: KIND_RANK.get(s(r.get("kind")), 9))  # 安定ソート=同種は追記順
    out = []
    for r in unread:
        head = "■ %s [%s] %s %s" % (s(r.get("id")), s(r.get("kind")), s(r.get("cmd")), s(r.get("created_at")))
        out.append(head + "\n" + s(r.get("body")).rstrip("\n"))
    if out:
        sys.stdout.write("\n\n".join(out) + "\n")


def cmd_told(args):
    if not args:
        die(2, "told: <id> が要る")
    with Locked():
        reports = load()
        by_id = {s(r.get("id")): r for r in reports}
        missing = [i for i in args if i not in by_id]
        t = now().isoformat()
        changed = False
        for i in args:
            r = by_id.get(i)
            if r is not None and s(r.get("status")) != "told":
                r["status"] = "told"
                r["told_at"] = t
                changed = True
        if changed:
            save(reports)
    if missing:
        die(1, "told: 無い id: %s" % " ".join(missing))


def cmd_pending(args):
    if args:
        die(2, "pending: 引数は取らぬ")
    for r in load():
        if s(r.get("status")) != "unread":
            continue
        e = epoch(r.get("created_at"))
        if e is None:
            sys.stderr.write("lord_reports.sh: created_at が読めぬ(epoch 0 とする): %s\n" % s(r.get("id")))
            e = 0
        sys.stdout.write("%s\t%d\n" % (s(r.get("id")), e))


def main():
    if len(sys.argv) < 2:
        die(2, "使い方: lord_reports.sh append|unread|told|pending (ファイル冒頭の注記を参照)")
    sub, rest = sys.argv[1], sys.argv[2:]
    fn = {"append": cmd_append, "unread": cmd_unread, "told": cmd_told, "pending": cmd_pending}.get(sub)
    if fn is None:
        die(2, "不明なサブコマンド: %s" % sub)
    fn(rest)


main()
PYEOF

exec python3 -I -c "$PY" "$@"
