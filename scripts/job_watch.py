#!/usr/bin/env python3
"""片づけの仕組みの「on にする日」と「走っているか」の見張り(cmd_541・殿の決め factory282 の ■4・■5)。

打ち方: job_watch.py --tick | --report
  --tick    scripts/factory/schedule-guard が見るたびに(5 分ごと)呼ぶ。陣が動いていた時間を足し、1 日 1 度 台帳の
            仕組みを確かめて知らせる。旗 features.job_watch が off(欄なし・知らない値も)なら何も書かない。
            observe は記録(logs/job_watch/report.txt)だけで、何も送らない。
  --report  今の記録を読んで、何が出るかを画面に出すだけ(旗に依らない・何も書かない・何も送らない)。陣が落ちていた
            時間は分からないので、時計の時間で見る。

台帳: config/cleanup_jobs.yaml(仕組みごとに 旗の名・on にする日・担当・走る間隔・成功の証し・猶予)。
見る事:
  a  on にする日(list_date は一覧だけの形)を過ぎたのに、旗がそうなっていない
  b  旗が on なのに、走る間隔と猶予を過ぎても成功が無い。時間は陣が動いていた分だけを数える
  c  前に見た刻より後に失敗がある(後で成功していても拾い「その後は成功しています」を添える)か、最後の走りが失敗のまま
  u  確かめられない(台帳が壊れている・記録が読めない)。家老にだけ知らせる
見る刻: 起きて 2 時間(追いかけの走りを待つ)より後の、09:00 以降の最初の回に 1 日 1 度。
知らせ: 家老の inbox へ 1 通と、殿のスマホ(scripts/ntfy.sh)へ 1 通。どちらも 1 日 1 通まで。同じ中身は、変わった時か
3 日に 1 度(新しい失敗は、中身が変わったと数える)。送れなければ次の回に送り直す。
state.json が書けない・読めない時も同じ日に 2 通までにする(scripts/notice_cap.py の 2 つ目の控え)。
前に見た刻(state.json の seen_at)は、殿と家老の両方に届いた所までだけ進める。初めは 24 時間前。記録を読めなかった
仕組みと、走っている最中の回がある仕組みは、そこから先へ進めない(held)。
重ねない分け: told_by_itself の仕組みは b・c を自分で知らせるので a だけを見る。runner: schedule-daily の仕組みは、
常駐が止まっている間は b を出さない(止まった事は schedule-guard が知らせる)。見張り自身の失敗は schedule-guard が知らせる。

この script は台帳の記録を読むだけで、何も消さず、旗も変えない。
環境変数(試験の差替口): JOB_WATCH_ROOT / JOB_WATCH_CATALOG / JOB_WATCH_SETTINGS / JOB_WATCH_NOW(epoch 秒) /
  JOB_WATCH_NOTIFY(家老・本文が引数 1 つ) / JOB_WATCH_NTFY(殿・同) / JOB_WATCH_SCHEDULE_STATE / NOTICE_CAP_SPARE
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
import time

import yaml

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import notice_cap  # noqa: E402

ROOT = os.environ.get("JOB_WATCH_ROOT") or os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
CATALOG = os.environ.get("JOB_WATCH_CATALOG") or os.path.join(ROOT, "config", "cleanup_jobs.yaml")
SETTINGS = os.environ.get("JOB_WATCH_SETTINGS") or os.path.join(ROOT, "config", "settings.yaml")
STATE_DIR = os.path.join(ROOT, "logs", "job_watch")
STATE = os.path.join(STATE_DIR, "state.json")
SCHEDULE_STATE = os.environ.get("JOB_WATCH_SCHEDULE_STATE") or os.path.join(ROOT, "logs", "schedule_daily")
HOUR = 3600
GAP = 900              # tick の間がこれより空けば、陣は止まっていた
WAKE = 2 * HOUR        # 起きてからこの時間は見ない(追いかけの走りを待つ)
KEEP_UP = 40 * 24 * HOUR
AGAIN = 3 * 24 * HOUR  # 同じ中身をもう 1 度送るまで
KEEPER_STALE = 1200
UNSET = "家老が入れる"
KINDS = ("log", "runs", "mtime", "stamp")


def now_epoch():
    return int(os.environ.get("JOB_WATCH_NOW") or time.time())


def day_of(t):
    return time.strftime("%Y-%m-%d", time.localtime(t))


def short(t):
    return time.strftime("%m-%d %H:%M", time.localtime(t))


def flag_value(name):
    """settings.yaml の features の下の 1 欄。読めない・無いは ''。"""
    try:
        with open(SETTINGS, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError):
        return ""
    inside = False
    for line in lines:
        if re.match(r"^features:", line):
            inside = True
            continue
        if inside and re.match(r"^[^\s#]", line):
            inside = False
        if inside:
            m = re.match(r"^\s+%s:\s*(.*)$" % re.escape(name), line)
            if m:
                return re.sub(r"[\"'\s]", "", re.sub(r"\s*#.*$", "", m.group(1)))
    return ""


def settings_readable():
    try:
        with open(SETTINGS, encoding="utf-8") as f:
            f.read()
        return True
    except (OSError, UnicodeDecodeError):
        return False


# ---- 台帳 ---------------------------------------------------------------------

def as_day(v):
    if v is None or v == UNSET:
        return None
    if isinstance(v, datetime.date):
        return v.isoformat()
    datetime.date.fromisoformat(str(v))
    return str(v)


def as_hours(v):
    if v is None or v == UNSET:
        return None
    if isinstance(v, bool) or not isinstance(v, (int, float)) or v <= 0:
        raise ValueError("hours")
    return float(v)


def as_words(v, k):
    """旗の値の一覧。yaml は字の囲みの無い on / off を真偽値に読むので、元の字へ戻す。"""
    if not isinstance(v, list):
        raise ValueError(k)
    return ["on" if x is True else "off" if x is False else str(x) for x in v]


def parse_job(raw):
    job = dict(raw)
    for k in ("name", "title"):
        if not isinstance(job.get(k), str) or not job[k]:
            raise ValueError(k)
    for k in ("on_date", "list_date"):
        job[k] = as_day(job.get(k))
    for k in ("runs_in", "want", "list_want"):
        if k in job:
            job[k] = as_words(job[k], k)
    job["every_hours"] = as_hours(job.get("every_hours"))
    job["grace_hours"] = as_hours(job.get("grace_hours")) or 2.0
    ev = job.get("evidence")
    if ev == UNSET:
        ev = None
    if ev is not None:
        if not isinstance(ev, dict) or ev.get("kind") not in KINDS or not isinstance(ev.get("path"), str):
            raise ValueError("evidence")
        need = {"log": ("pattern",), "runs": ("ok", "time")}.get(ev["kind"], ())
        if any(not ev.get(k) for k in need):
            raise ValueError("evidence")
        for k in ("pattern", "fail_pattern", "blocked_pattern", "select", "ok", "time"):
            if ev.get(k):
                re.compile(ev[k])
        if ev.get("fail_lines"):
            re.compile(ev["fail_lines"]["pattern"])
    job["evidence"] = ev
    return job


def load_catalog():
    """返り = (仕組みの一覧, 確かめられない事の一覧[(名, 訳)])。"""
    try:
        with open(CATALOG, encoding="utf-8") as f:
            data = yaml.safe_load(f)
        raws = data["jobs"]
        if not isinstance(raws, list) or not raws:
            raise ValueError("jobs")
    except Exception as e:
        return [], [("台帳", "台帳が読めないか壊れています(%s)" % type(e).__name__)]
    jobs, bad, seen = [], [], set()
    for n, raw in enumerate(raws, 1):
        try:
            job = parse_job(raw)
            if job["name"] in seen:
                raise ValueError("name")
            seen.add(job["name"])
            jobs.append(job)
        except Exception as e:
            name = raw.get("name") if isinstance(raw, dict) else None
            bad.append((str(name or "%d 番目" % n), "台帳の欄が正しくありません(%s)" % type(e).__name__))
    return jobs, bad


# ---- 証し ---------------------------------------------------------------------

def parse_time(text):
    """ISO(+0900 も)か「日 時刻」を epoch に。"""
    t = text.strip().replace(" ", "T", 1)
    t = re.sub(r"([+-]\d\d)(\d\d)$", r"\1:\2", t)
    return datetime.datetime.fromisoformat(t).timestamp()


def files_of(path):
    pattern = path if os.path.isabs(path) else os.path.join(ROOT, path)
    return sorted(glob.glob(pattern))


def read_text(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def read_runs(ev, now, pending=None):
    """返り = [(刻, 'ok'|'fail'|'blocked')] を刻の順で。読めなければ例外。
    runs の形の失敗の刻は、その file を書き終えた刻。走っている最中と見て数えない file の刻は pending に足す。"""
    runs = []
    kind = ev["kind"]
    paths = files_of(ev["path"])
    if not paths and not glob.has_magic(ev["path"]):
        full = ev["path"] if os.path.isabs(ev["path"]) else os.path.join(ROOT, ev["path"])
        parent = os.path.dirname(full)
        if os.path.isdir(parent) and not os.access(parent, os.R_OK | os.X_OK):
            raise PermissionError(parent)
    if kind == "mtime":
        runs = [(os.path.getmtime(p), "ok") for p in paths]
    elif kind == "stamp":
        for p in paths:
            runs.append((int(read_text(p).strip()), "ok"))
    elif kind == "log":
        # 先に当たった形で決まる。見送りを失敗より先に見る(失敗の形が広くてもよいように)
        pats = [("run", re.compile(ev["pattern"]))]
        if ev.get("blocked_pattern"):
            pats.append(("blocked", re.compile(ev["blocked_pattern"])))
        if ev.get("fail_pattern"):
            pats.append(("fail", re.compile(ev["fail_pattern"])))
        for p in paths:
            for line in read_text(p).split("\n"):
                for what, pat in pats:
                    m = pat.search(line.rstrip("\r").lstrip("\ufeff"))
                    if not m:
                        continue
                    state = what
                    if what == "run":
                        rc = m.groupdict().get("rc")
                        if rc is not None and int(rc) in ev.get("skip_rc", []):
                            break
                        state = "ok" if rc is None or int(rc) in ev.get("ok_rc", [0]) else "fail"
                    runs.append((parse_time(m.group("time")), state))
                    break
    elif kind == "runs":
        select = re.compile(ev["select"]) if ev.get("select") else None
        for p in paths:
            text = read_text(p)
            if select and not select.search(text.split("\n", 1)[0]):
                continue
            m = re.search(ev["time"], text)
            if not m:
                continue
            ok = re.search(ev["ok"], text, re.M)
            wrote = os.path.getmtime(p)
            if not ok and now - wrote < HOUR:
                if pending is not None:
                    pending.append(wrote)
                continue  # まだ走っている
            t = parse_time(m.group("time"))
            runs.append((t, "ok") if ok else (max(t, wrote), "fail"))
    return sorted(runs)


def failed_lines(spec, since, now):
    """日の log の中の失敗の行(時刻だけの行)のうち、since から今までの物の刻を全部。"""
    pat, found = re.compile(spec["pattern"]), []
    for p in files_of(spec["glob"]):
        m = re.search(r"(\d{4})(\d\d)(\d\d)", os.path.basename(p))
        if not m or os.path.getmtime(p) < since:
            continue
        day = "-".join(m.groups())
        for line in read_text(p).split("\n"):
            hit = pat.search(line)
            if hit:
                t = parse_time("%sT%s" % (day, hit.group("clock")))
                if since <= t <= now:
                    found.append(t)
    return found


# ---- 判じる -------------------------------------------------------------------

def up_since(state, t):
    """t より後で陣が動いていた秒。"""
    return sum(max(0, end - max(start, t)) for start, end in state["up"])


def keeper_alive(now):
    try:
        with open(os.path.join(SCHEDULE_STATE, "heartbeat"), encoding="utf-8") as f:
            return now - int(f.read().strip()) <= KEEPER_STALE
    except (OSError, ValueError):
        return False


def seen_of(state, now):
    """前に見た刻。無い(初めての)時は 24 時間前。"""
    t = state.get("seen_at")
    return t if isinstance(t, (int, float)) else now - 24 * HOUR


def failures(job, runs, lines, since, now):
    """返り = (訳の字, 一番新しい失敗の刻)。失敗が無ければ None。"""
    done = [r for r in runs if r[1] != "blocked"]
    failed = [t for t, s in done if s == "fail" and t >= since]
    still = bool(done) and done[-1][1] == "fail" and now - done[-1][0] <= max(7 * 24, job["every_hours"] or 0) * HOUR
    if still and done[-1][0] not in failed:
        failed.append(done[-1][0])
    every = sorted(failed + lines)
    if not every:
        return None
    latest, n = every[-1], len(every)
    if not failed:
        why = "走りの中で失敗がありました(%s)" % short(latest) if n == 1 \
            else "走りの中で失敗が %d 件ありました(最後: %s)" % (n, short(latest))
    elif n == 1:
        why = "%s失敗しました(%s)" % ("最後の走りが" if still else "走りが", short(latest))
    else:
        why = "失敗が %d 件ありました(最後: %s)" % (n, short(latest))
    # 失敗の行は走り終える前に書かれ、その回の終わりにも成功の印が付く。印が 1 時間より後の時だけ「後で成功」と言う
    margin = HOUR if latest in lines else 0
    if not still and any(s == "ok" and t > latest + margin for t, s in runs):
        why += "。その後は成功しています"
    return why, latest


def judge_job(job, state, now, since=None, holds=None):
    """返り = [(kind, 訳の字)] と、c は 3 つ目に一番新しい失敗の刻。state が None なら時計の時間で見る(--report)。
    since より後の失敗を拾う。刻を先へ進められない時は holds[名] にその刻を入れる。"""
    out = []
    today = day_of(now)
    flag = job.get("flag")
    value = flag_value(flag) if flag else "on"
    if flag:
        if job["on_date"] and today > job["on_date"] and value not in job.get("want", ["on"]):
            out.append(("a", "働かせる予定の日(%s)を過ぎましたが、まだ働いていません(今の設定: %s)" % (job["on_date"][5:], value or "欄なし")))
        elif (job["list_date"] and today > job["list_date"]
              and value not in job.get("list_want", ["list", "observe", "dry-run", "on"])):
            out.append(("a", "一覧を出し始める予定の日(%s)を過ぎましたが、まだ出ていません(今の設定: %s)" % (job["list_date"][5:], value or "欄なし")))
    on_seen = None
    if state is not None:
        if value in job.get("runs_in", ["on"]):
            on_seen = state["on_since"].setdefault(job["name"], now)
        else:
            state["on_since"].pop(job["name"], None)
    if value not in job.get("runs_in", ["on"]) or job.get("told_by_itself"):
        return out
    if not flag and job["on_date"] and today <= job["on_date"]:
        return out
    ev = job["evidence"]
    if ev is None:
        return out + [("u", "成功の証しの在りかが台帳に入っていません")]
    since = now - 24 * HOUR if since is None else since
    pending = []
    try:
        runs = read_runs(ev, now, pending)
        lines = failed_lines(ev["fail_lines"], since, now) if ev.get("fail_lines") else []
    except Exception as e:
        if holds is not None:
            holds[job["name"]] = since
        return out + [("u", "記録が読めません(%s)" % type(e).__name__)]
    if pending and holds is not None:
        holds[job["name"]] = min(pending)
    found = failures(job, runs, lines, since, now)
    if found:
        out.append(("c",) + found)
    oks = [t for t, s in runs if s == "ok"]
    last_ok = oks[-1] if oks else 0
    # 見送った回(blocked)は、走った回に数え、失敗に数えない。見送りの続きはここでは数えない(容量の知らせが数える)
    ran = [t for t, s in runs if s in ("ok", "blocked")]
    last_ran = ran[-1] if ran else 0
    every, grace = job["every_hours"], job["grace_hours"]
    if every:
        limit = (every + grace) * HOUR
        if state is None:
            late = bool(last_ran) and now - last_ran > limit
            if not last_ran:
                out.append(("n", "成功の記録がまだありません"))
        else:
            late = up_since(state, max(last_ran, on_seen)) > limit
        if late and not (job.get("runner") == "schedule-daily" and state is not None and not keeper_alive(now)):
            out.append(("b", "予定どおりに走っていません(最後の成功: %s)" % (short(last_ok) if last_ok else "まだ 1 度もありません")))
    elif not runs and state is not None and up_since(state, on_seen) > 48 * HOUR:
        out.append(("u", "走った記録が 1 つもありません"))
    return out


def judge(state, now, holds=None):
    """返り = [(名, 見出し, kind, 訳, 台帳の delay_reason, c の一番新しい失敗の刻)]。
    holds には刻を進められない仕組みを入れる(名 None は全体)。"""
    holds = {} if holds is None else holds
    saved = state if state is not None else load_state()
    seen = seen_of(saved, now)
    held = saved.get("held") if isinstance(saved.get("held"), dict) else {}
    jobs, bad = load_catalog()
    out = [(name, name, "u", why, "", "") for name, why in bad]
    for name, _ in bad:
        holds[None if name == "台帳" else name] = seen
    if jobs and not settings_readable():
        holds[None] = seen
        return out + [("設定", "設定", "u", "config/settings.yaml が読めません", "", "")]
    for job in jobs:
        kept = held.get(job["name"])
        since = min(seen, kept) if isinstance(kept, (int, float)) else seen
        try:
            found = judge_job(job, state, now, since, holds)
        except Exception as e:
            holds[job["name"]] = since
            found = [("u", "確かめる途中で誤りが出ました(%s)" % type(e).__name__)]
        out += [(job["name"], job["title"], k, why, str(job.get("delay_reason") or "") if k == "a" else "",
                 int(rest[0]) if rest else "") for k, why, *rest in found]
    return out


def lines_of(found):
    return ["%s\t%s\t%s\t%s%s" % (k, name, title, why, "(訳: %s)" % delay if delay else "")
            for name, title, k, why, delay, _ in found]


def table(now):
    """--report の表。仕組みごとに 旗の値・on の日・最後の成功・最後の結果。"""
    rows = ["name\tflag\ton_date\tlast_ok\tlast_result"]
    for job in load_catalog()[0]:
        value = (flag_value(job["flag"]) or "欄なし") if job.get("flag") else "旗なし"
        last_ok = result = "-"
        if job["evidence"]:
            try:
                runs = read_runs(job["evidence"], now)
                oks = [t for t, s in runs if s == "ok"]
                last_ok = short(oks[-1]) if oks else "記録なし"
                result = runs[-1][1] if runs else "-"
            except Exception as e:
                last_ok = "読めない(%s)" % type(e).__name__
        else:
            last_ok = "証し未記入"
        rows.append("%s\t%s\t%s\t%s\t%s" % (job["name"], value, job["on_date"] or "-", last_ok, result))
    return "\n".join(rows)


# ---- 知らせ -------------------------------------------------------------------

def send(env, default, text):
    """知らせの命令を 1 つ打つ。env の差替があれば「命令 本文」、無ければ default(text)。"""
    cmd = os.environ.get(env)
    try:
        return subprocess.run([cmd, text] if cmd else default(text), cwd=ROOT, stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def karo_text(found):
    items = ["%s %s: %s%s" % (k, name, why, "(訳: %s)" % delay if delay else "")
             for name, _, k, why, delay, _ in found]
    return ("片づけの見張り: %d 件。%s 。全部は logs/job_watch/report.txt(a=on の日過ぎ b=走っていない c=失敗 "
            "u=確かめられない)。" % (len(found), " / ".join(items[:8]) + (" ほか" if len(items) > 8 else "")))


def lord_text(found, now):
    items = ["・%s: %s%s" % (title, why, "。訳: %s" % delay if delay else "") for _, title, _, why, delay, _ in found]
    more = "\n・ほか %d 件" % (len(items) - 5) if len(items) > 5 else ""
    return ("片づけの仕組みの確かめ(%s): %d 件あります。\n%s%s\n放っておくと片づけや知らせが止まったままになり、容量がまた増えるおそれがあります。"
            "陣が原因を調べ、直すか、延びる訳をお知らせします。お願いすることはありません。"
            % (day_of(now)[5:], len(found), "\n".join(items[:5]), more))


def due(sent, key, now):
    """1 日 1 通まで。同じ中身は 3 日に 1 度。"""
    if not key or sent.get("day") == day_of(now):
        return False
    return key != sent.get("key") or now - sent.get("at", 0) >= AGAIN


def notify(state, found, now, kept=True):
    """返り = 送るべき物が全部届いた(か、送る物が無い)。kept は state.json が今 書けたか。"""
    ok = True
    targets = (
        ("karo", found, "JOB_WATCH_NOTIFY",
         lambda t: ["bash", os.path.join(ROOT, "scripts", "inbox_write.sh"), "karo", t, "warning", "job_watch"],
         karo_text),
        ("lord", [f for f in found if f[2] != "u"], "JOB_WATCH_NTFY",
         lambda t: ["bash", os.path.join(ROOT, "scripts", "ntfy.sh"), t], lambda f: lord_text(f, now)),
    )
    for who, items, env, default, words in targets:
        sent = state["sent"].setdefault(who, {})
        # 失敗は刻も中身に数える(同じ仕組みの新しい失敗が「3 日に 1 度」に吸われて消えないように)
        key = hashlib.sha256("\n".join(sorted("%s:%s:%s" % (i[0], i[2], i[5]) for i in items)).encode()).hexdigest() if items else ""
        # upto = この宛ての先が聞いた所まで。今日もう別の中身を送った時は進めない
        if not key:
            sent.pop("key", None)
            sent["upto"] = now
            continue
        if not due(sent, key, now):
            if key == sent.get("key"):
                sent["upto"] = now
            continue
        # state.json が書けない・読めない時は、ここが同じ日の重ねを止める
        if not notice_cap.may(STATE, who, "job_watch", day_of(now),
                              time.strftime("%H:%M", time.localtime(now)), kept):
            continue
        if send(env, default, words(items)):
            notice_cap.sent(STATE, who, "job_watch", day_of(now))
            sent.update(key=key, at=now, day=day_of(now), upto=now)
        else:
            ok = False
    return ok


# ---- 本体 ---------------------------------------------------------------------

def load_state():
    base = {"up": [], "on_since": {}, "sent": {}, "eval_day": ""}
    try:
        with open(STATE, encoding="utf-8") as f:
            data = json.load(f)
        if all(isinstance(data.get(k), type(v)) for k, v in base.items()):
            return data
    except (OSError, ValueError, AttributeError):
        pass
    return base


def save(path, text):
    with open(path + ".new", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".new", path)


def saves(state):
    """送る前に 1 度 書いてみる。書けなければ False(送った事を state.json に残せない)。"""
    try:
        save(STATE, json.dumps(state))
    except OSError:
        return False
    return True


def tick(mode, now):
    os.makedirs(STATE_DIR, exist_ok=True)
    lock = open(os.path.join(STATE_DIR, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return 0
    state = load_state()
    up = state["up"]
    if up and 0 <= now - up[-1][1] <= GAP:
        up[-1][1] = now
    else:
        up.append([now, now])
    state["up"] = [seg for seg in up if seg[1] >= now - KEEP_UP]
    today = day_of(now)
    # 朝の走り(07:30)の後で、殿を夜中に起こさぬ 09:00 から見る。
    if state["eval_day"] != today and now - state["up"][-1][0] >= WAKE and time.localtime(now).tm_hour >= 9:
        state.setdefault("seen_at", now - 24 * HOUR)  # 初めの刻を固める(送り直しで後ろへずれないように)
        seen = seen_of(state, now)
        holds = {}
        found = judge(state, now, holds)
        save(os.path.join(STATE_DIR, "report.txt"),
             "# job_watch %s mode=%s\n%s\n" % (short(now), mode, "\n".join(lines_of(found)) or "何もありません"))
        print("job-watch %s mode=%s problems=%d" % (short(now), mode, len(found)))
        if mode == "observe" or notify(state, found, now, saves(state)):
            state["eval_day"] = today
            heard = now if mode == "observe" else min(state["sent"].get(w, {}).get("upto", seen) for w in ("karo", "lord"))
            state["seen_at"] = seen if None in holds else heard
            state["held"] = {name: t for name, t in holds.items() if name is not None}
        else:
            print("job-watch: notice could not be sent; will try again")
    else:
        # on を見た刻は、毎回 記す(陣が動いていた時間を数える起点)
        for job in load_catalog()[0]:
            value = flag_value(job["flag"]) if job.get("flag") else "on"
            if value in job.get("runs_in", ["on"]):
                state["on_since"].setdefault(job["name"], now)
            else:
                state["on_since"].pop(job["name"], None)
    save(STATE, json.dumps(state))
    return 0


def main(argv):
    if argv not in (["--tick"], ["--report"]):
        sys.stderr.write("Usage: job_watch.py --tick | --report\n")
        return 2
    now = now_epoch()
    if argv == ["--report"]:
        found = judge(None, now)
        print("# job_watch --report %s(時計の時間で見る。flag=%s)" % (short(now), flag_value("job_watch") or "欄なし"))
        print("\n".join(lines_of(found)) or "何もありません")
        print()
        print(table(now))
        return 0
    if os.path.exists(SETTINGS) and not settings_readable():
        print("job-watch: cannot read the settings file")
        return 1  # 旗が読めないのを off と取り違えない(呼び手の schedule-guard が知らせる)
    mode = flag_value("job_watch")
    if mode not in ("observe", "on"):
        return 0
    return tick(mode, now)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
