#!/usr/bin/env bash
# deadline_notice.sh — 期限で殿の判断へ戻す件の見張り (cmd_367・殿の決め 2026-12-03)
#
# 期限は docs/factory/deadlines.yaml の 1 か所に書く。cron は使わぬ。将軍が殿の入力ごとに
# push_notice.sh と同じ時にこれを 1 回呼ぶ。何も出なければ何も言わぬ。
#
# 使い方:
#   bash scripts/deadline_notice.sh            日付で判定し、知らせることがあれば 1 項 1 行を標準出力へ。
#   bash scripts/deadline_notice.sh stage <N>  段階 N に入る前の確かめ。段階 N 以下に期限を持つ open の項を出す。
#                                              まだ上げていない項があれば exit 1(上げてから段階に入る)。
#
# 日付の判定(due = 期限の日):
#   8 日以上前        何も出さぬ
#   7 日前〜前日      予告の行。1 項につき 1 日 1 回
#   当日・過ぎた後    「期限が来た」の行と、上げる命令。lord_reports に上がるまで呼ぶたびに出す
# lord_reports に上げた後(--cmd が下の「鍵」と同じ decision の件がある)で表が open のままなら、
# 「上げ済み」の行を 1 日 1 回だけ出す(殿の決めが出たら家老が表を閉じる)。
# 鍵は deadline_<id>_<due>。due を置き直せば別の鍵になり、改めて知らせる。
#
# 守り:
#   - 表が無い・壊れている・欄が違うときは、黙らず標準出力へ 1 行出して exit 3。
#   - lord_reports の台帳が読めぬときは、上げ済みか確かめられぬ旨を行に添え exit 3。
#   - 状態ファイルが壊れていれば捨てて知らせ直す(知らせが重なる側へ倒す)。
#   - 表と台帳は読むだけ。書くのは自分の状態ファイルだけ。
#
# 環境変数(試験で差し替える):
#   DEADLINE_NOTICE_TODAY  「今日」の日付 YYYY-MM-DD(既定: date +%F)
#   DEADLINE_NOTICE_TABLE  期限の表(既定: <repo>/docs/factory/deadlines.yaml)
#   DEADLINE_NOTICE_STATE  状態ファイル(既定: <repo>/queue/deadline_notice_state.txt・追跡外)
#   LORD_REPORTS_FILE      lord_reports の台帳(既定: <repo>/queue/lord_reports.yaml)
#
# 終了コード: 0 成功 / 1 stage で上げていない項がある / 2 使い方の誤り / 3 表か台帳が読めぬ・状態を書けぬ /
#             4 python3 か yaml が無い

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
export DEADLINE_NOTICE_TABLE="${DEADLINE_NOTICE_TABLE:-$ROOT_DIR/docs/factory/deadlines.yaml}"
export DEADLINE_NOTICE_STATE="${DEADLINE_NOTICE_STATE:-$ROOT_DIR/queue/deadline_notice_state.txt}"
export LORD_REPORTS_FILE="${LORD_REPORTS_FILE:-$ROOT_DIR/queue/lord_reports.yaml}"
export DEADLINE_NOTICE_TODAY="${DEADLINE_NOTICE_TODAY:-$(date +%F)}"

command -v python3 >/dev/null 2>&1 || { echo "期限の見張りが動かぬ: python3 が無い"; exit 4; }

exec python3 - "$@" <<'PYEOF'
import datetime
import os
import re
import sys
import tempfile

try:
    import yaml
except ImportError:
    print("期限の見張りが動かぬ: python3 の yaml (PyYAML) が無い")
    sys.exit(4)

TABLE = os.environ["DEADLINE_NOTICE_TABLE"]
STATE = os.environ["DEADLINE_NOTICE_STATE"]
LEDGER = os.environ["LORD_REPORTS_FILE"]
WARN_DAYS = 7
REQUIRED = ("id", "due", "raiser", "lord_decision", "subject", "question", "issue", "status")
OPTIONAL = ("stage", "note")


class Broken(Exception):
    pass


def parse_date(text):
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", text):
        raise ValueError(text)
    return datetime.date.fromisoformat(text)


def one_line(value):
    return " ".join(str(value).split())


def read_yaml(path):
    try:
        with open(path, encoding="utf-8") as f:
            return yaml.safe_load(f.read())
    except FileNotFoundError:
        raise
    except Exception as e:  # YAMLError, bad date (ValueError), bad encoding, ...
        first = (str(e).splitlines() or [type(e).__name__])[0]
        raise Broken(first)


def load_table():
    try:
        data = read_yaml(TABLE)
    except FileNotFoundError:
        raise Broken("ファイルが無い")
    if not isinstance(data, dict) or not isinstance(data.get("deadlines"), list):
        raise Broken("deadlines のリストが無い")
    items, seen = [], set()
    for n, raw in enumerate(data["deadlines"], 1):
        where = "%d 番目の項" % n
        if not isinstance(raw, dict):
            raise Broken("%sが欄の集まりでない" % where)
        missing = [k for k in REQUIRED if raw.get(k) is None or one_line(raw[k]) == ""]
        if missing:
            raise Broken("%sに欄が無い: %s" % (where, ", ".join(missing)))
        unknown = [str(k) for k in raw if k not in REQUIRED + OPTIONAL]
        if unknown:
            raise Broken("%sに知らぬ欄: %s" % (where, ", ".join(unknown)))
        item = {k: one_line(raw[k]) for k in REQUIRED}
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", item["id"]):
            raise Broken("%sの id の字が違う: %s" % (where, item["id"]))
        if item["id"] in seen:
            raise Broken("id が重なっている: %s" % item["id"])
        seen.add(item["id"])
        try:
            item["date"] = parse_date(item["due"])
        except ValueError:
            raise Broken("%s の due が日付でない: %s" % (item["id"], item["due"]))
        if item["status"] not in ("open", "closed"):
            raise Broken("%s の status は open か closed: %s" % (item["id"], item["status"]))
        stage = raw.get("stage")
        if stage is not None and (isinstance(stage, bool) or not isinstance(stage, int) or stage < 1):
            raise Broken("%s の stage は 1 以上の整数: %s" % (item["id"], stage))
        item["stage"] = stage
        item["key"] = "deadline_%s_%s" % (item["id"], item["due"])
        items.append(item)
    return items


def load_raised():
    """lord_reports の decision の件を {cmd: id} で返す。台帳が無ければ空。"""
    try:
        data = read_yaml(LEDGER)
    except FileNotFoundError:
        return {}
    if data is None:
        return {}
    reports = data.get("reports") if isinstance(data, dict) else None
    if reports is None and isinstance(data, dict):
        return {}
    if not isinstance(reports, list) or not all(isinstance(r, dict) for r in reports):
        raise Broken("reports がリストでない")
    return {str(r.get("cmd")): str(r.get("id")) for r in reports if r.get("kind") == "decision"}


def load_state():
    shown = {}
    try:
        with open(STATE, encoding="utf-8") as f:
            for line in f:
                parts = line.split()
                if len(parts) == 3 and parts[0] == "shown":
                    shown[parts[1]] = parts[2]
                elif parts:
                    raise ValueError(line)
    except FileNotFoundError:
        pass
    except (ValueError, OSError):
        sys.stderr.write("deadline_notice.sh: 状態ファイルが読めぬので捨てて知らせ直す: %s\n" % STATE)
        return {}
    return shown


def save_state(shown):
    d = os.path.dirname(os.path.abspath(STATE))
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".deadline_notice_state.", dir=d)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        for tag in sorted(shown):
            f.write("shown %s %s\n" % (tag, shown[tag]))
    os.replace(tmp, STATE)


def when(item, today):
    left = (item["date"] - today).days
    if left > 0:
        return "期限 %s まであと %d 日" % (item["due"], left)
    if left == 0:
        return "今日 %s が期限" % item["due"]
    return "期限 %s を %d 日過ぎた" % (item["due"], -left)


def raise_how(item):
    return ("殿の判断の %sとして lord_reports に上げよ: bash scripts/lord_reports.sh append --cmd=%s --kind=decision"
            "(本文は標準入力)" % (item["lord_decision"], item["key"]))


def body_of(item):
    return "%s。問い: %s。issue: %s" % (item["subject"], item["question"], item["issue"])


def run_notice(items, raised, ledger_error, today):
    shown = load_state()
    before = dict(shown)
    lines = []
    unsure = False
    for item in items:
        if item["status"] != "open":
            continue
        left = (item["date"] - today).days
        rid = raised.get(item["key"])
        if rid:
            tag, line = "raised:" + item["key"], (
                "期限の項 %s は上げ済み(%s)で表が open のまま。殿の決めが出ておれば家老に表を閉じさせよ" % (item["id"], rid))
        elif left > WARN_DAYS:
            continue
        elif left > 0:
            stage = "。段階 %d に入る時はその時点で上げる" % item["stage"] if item["stage"] else ""
            tag, line = "warn:" + item["key"], "期限の予告(%s): %s%s" % (when(item, today), body_of(item), stage)
        else:
            tag, line = None, "期限が来た(%s): %s。%s" % (when(item, today), body_of(item), raise_how(item))
        if ledger_error:
            unsure = True
            line += "(lord_reports の台帳が読めぬゆえ上げ済みか確かめられぬ: %s)" % ledger_error
        if tag:
            if shown.get(tag) == today.isoformat() and not ledger_error:
                continue
            shown[tag] = today.isoformat()
        lines.append(line)
    for line in lines:
        print(line)
    if shown != before:
        sys.stdout.flush()
        try:
            save_state(shown)
        except OSError as e:
            print("期限の見張りの状態を書けぬ: %s(%s)" % (STATE, e.strerror))
            return 3
    return 3 if unsure else 0


def run_stage(items, raised, ledger_error, stage, today):
    waiting = 0
    unsure = False
    for item in items:
        if item["status"] != "open" or item["stage"] is None or item["stage"] > stage:
            continue
        rid = raised.get(item["key"])
        if rid:
            print("段階 %d の前の確かめ: %s は上げ済み(%s)" % (stage, item["id"], rid))
            continue
        waiting += 1
        line = "段階 %d に入る前に上げよ(%s): %s。%s" % (stage, when(item, today), body_of(item), raise_how(item))
        if ledger_error:
            unsure = True
            line += "(lord_reports の台帳が読めぬゆえ上げ済みか確かめられぬ: %s)" % ledger_error
        print(line)
    if unsure:
        return 3
    return 1 if waiting else 0


def main(argv):
    stage = None
    if argv:
        if len(argv) != 2 or argv[0] != "stage" or not re.fullmatch(r"[1-9]\d*", argv[1]):
            sys.stderr.write("usage: deadline_notice.sh [stage <N>]\n")
            return 2
        stage = int(argv[1])
    try:
        today = parse_date(os.environ["DEADLINE_NOTICE_TODAY"])
    except ValueError:
        sys.stderr.write("deadline_notice.sh: DEADLINE_NOTICE_TODAY は YYYY-MM-DD\n")
        return 2
    try:
        items = load_table()
    except Broken as e:
        print("期限の表が読めぬ(%s): %s。直るまで期限を見張れぬ。殿へ一言伝え、家老に直しを頼め" % (TABLE, e))
        return 3
    raised, ledger_error = {}, ""
    try:
        raised = load_raised()
    except Broken as e:
        ledger_error = str(e)
    if stage is None:
        return run_notice(items, raised, ledger_error, today)
    return run_stage(items, raised, ledger_error, stage, today)


sys.exit(main(sys.argv[1:]))
PYEOF
