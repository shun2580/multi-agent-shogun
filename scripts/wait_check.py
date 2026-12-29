#!/usr/bin/env python3
"""wait_check.py — 待ちの欄 (waits) を見る (cmd_550・殿の命 factory304)。読むだけ。

打ち方:
  .venv/bin/python3 scripts/wait_check.py                 全部の待ち
  .venv/bin/python3 scripts/wait_check.py --closed cmd_N  その cmd を for に持つ待ちだけ (判じは同じ)

欄 (cmd にも、queue/tasks の task にも同じ形):
  waits:
    - {why: result, for: [subtask_547c, subtask_550b], part: "subtask_550d(空きの知らせ)"}
  why = result / file / lord / outside。for = 相手の並び。part = 待つ部分 (全部なら all)。
  for で機械が見られる形 = cmd_N・subtask_X・qc_X・lr_… (kind が decision の物だけ)・YYYY-MM-DD・YYYY-MM-DDTHH:MM。

出力は 1 件 1 行・タブ区切り・6 欄: 種類 / cmd か task の番号 / why / part / for (カンマ区切り) / 添え字。
  BAD  欄の無い待ち・形の外れた待ち
  DONE 見られる相手が全部終わっている待ち
  WAIT 正しい待ち
  ERR  台帳などが読めない (この 1 行だけ)
並びは BAD → DONE → WAIT (各々は台帳の順、次に task の席の順)。終わりの値: 読めた=0・読めない=3・使い方の誤り=2。
指示文の字 (「先とし」など) と depends_on は読まない。

環境変数: WAIT_CHECK_ROOT (既定=この script の repo の root)・WAIT_CHECK_NOW (今の刻。試験用)。
"""
import datetime
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.environ.get('WAIT_CHECK_ROOT') or os.path.dirname(HERE)

WHYS = ('result', 'file', 'lord', 'outside')
SEATS = ['ashigaru%d' % n for n in range(1, 8)] + ['gunshi']
TERMINAL = ('done', 'done_with_caveat', 'superseded', 'cancelled', 'failed')
DROPPED = ('superseded', 'cancelled', 'failed')     # 終わったが、結果は出ていないかもしれない閉じ方
WAITING = ('waiting', 'blocked', 'blocked_on_lord')
CMD = re.compile(r'cmd_[0-9]+\Z')
TASK = re.compile(r'(?:subtask|qc)_[A-Za-z0-9_]+\Z')
LR = re.compile(r'lr_[A-Za-z0-9_]+\Z')
DAY = re.compile(r'[0-9]{4}-[0-9]{2}-[0-9]{2}\Z')
MINUTE = re.compile(r'[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}\Z')


class Unreadable(Exception):
    pass


def load_yaml(rel, at=None):
    """at = rel の代わりに読む写し。読めない時の文は rel の名で出す。"""
    import yaml
    try:
        with open(at or os.path.join(ROOT, rel), encoding='utf-8') as f:
            return yaml.load(f, Loader=getattr(yaml, 'CSafeLoader', yaml.SafeLoader))
    except Exception as e:     # 無い・読めぬ・YAML でない・在り得ぬ日付
        raise Unreadable('%s が読めない (%s)' % (rel, type(e).__name__))


def lord_ledger():
    """伺いの台帳の (id → 件, 開きの伺いの id の集まり)。

    開き閉じの判じは lord_reports.sh の open に任せる。open は殿の文での閉じと dashboard の書き換えも走らせるので、
    台帳の写し 1 枚だけを置いた一時の所へ向ける (隣に殿の文も dashboard も無く、本物の file は書かない)。"""
    rel = 'queue/lord_reports.yaml'
    with tempfile.TemporaryDirectory() as tmp:
        copy = os.path.join(tmp, rel)
        os.mkdir(os.path.dirname(copy))
        try:
            shutil.copyfile(os.path.join(ROOT, rel), copy)
        except OSError as e:
            raise Unreadable('%s が読めない (%s)' % (rel, type(e).__name__))
        data = load_yaml(rel, copy)
        if not isinstance(data, dict) or not isinstance(data.get('reports') or [], list):
            raise Unreadable('%s の形が違う' % rel)
        out = subprocess.run(['bash', os.path.join(HERE, 'lord_reports.sh'), 'open'],
                             env=dict(os.environ, LORD_REPORTS_FILE=copy), capture_output=True)
    if out.returncode != 0:
        raise Unreadable('%s の開きを lord_reports.sh open で引けない (終わりの値 %d)' % (rel, out.returncode))
    records = {r.get('id'): r for r in data.get('reports') or [] if isinstance(r, dict)}
    opens = {row.split('\t')[0] for row in out.stdout.decode('utf-8', 'replace').split('\n') if row}
    return records, opens


def terminal(status):
    return status in TERMINAL or status.startswith(tuple(s + '_' for s in DROPPED))


def dropped_note(ref, status):
    if status in DROPPED or status.startswith(tuple(s + '_' for s in DROPPED)):
        return '%s は取りやめで閉じた (status %s)。待つ訳がまだ在るか見直せ' % (ref, status)
    return ''


class Records:
    """相手が終わったかを引く。要る物だけを 1 度読む。引く手は (終わったか, 添え字) を返し、形の外れは ValueError。"""

    def __init__(self, ledger, now):
        self.now = now
        self.ledger = {c.get('id'): str(c.get('status') or '') for c in ledger}
        self._old = self._lr = self._open = self._tg = None

    # ── cmd ──
    def cmd(self, ref):
        path = os.path.join(ROOT, 'queue/archive/cmds/%s.yaml' % ref)
        if os.path.exists(path):
            try:
                with open(path, encoding='utf-8', errors='replace') as f:
                    text = f.read()
            except OSError:
                raise Unreadable('queue/archive/cmds/%s.yaml が読めない' % ref)
            m = re.search(r'^  status:[ \t]*["\']?([A-Za-z0-9_]+)', text, re.M)
            return True, dropped_note(ref, m.group(1) if m else '')
        status = self.ledger.get(ref)
        if status is None:
            if self._old is None:
                rel = 'queue/shogun_to_karo_archive.yaml'
                data = load_yaml(rel) if os.path.exists(os.path.join(ROOT, rel)) else None
                items = (data or {}).get('commands') if isinstance(data, dict) else data
                self._old = {c.get('id'): str(c.get('status') or '') for c in items or [] if isinstance(c, dict)}
            status = self._old.get(ref)
        if status is None:
            return False, '%s は見つからない (番号を確かめよ)' % ref
        if terminal(status):
            return True, dropped_note(ref, status)
        return False, ''

    # ── 伺い ──
    def lr(self, ref):
        if self._lr is None:
            self._lr, self._open = lord_ledger()
        r = self._lr.get(ref)
        if r is None:
            return False, '%s は見つからない (番号を確かめよ)' % ref
        if r.get('kind') != 'decision':
            raise ValueError('%s は kind が decision でない (終わりが無い)' % ref)
        if ref in self._open:
            return False, ''
        if r.get('answered_by') == 'superseded':
            return True, '%s は新しい伺い (%s) に替わった。欄の番号を書き替えよ' % (ref, r.get('answer_source'))
        return True, ''

    # ── task ── 終わり = 点検の合格。または qc: none で done。判じは task_gc.py の物を使う。
    def task_gc(self):
        if self._tg is None:
            spec = importlib.util.spec_from_file_location('task_gc', os.path.join(HERE, 'task_gc.py'))
            tg = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(tg)
            tg.ROOT, tg.WORK, tg.STATE = ROOT, os.path.join(ROOT, '.work'), os.path.join(ROOT, 'logs/task_gc')
            self.best, self.gone = tg.verdicts()
            self.reports = tg.gunshi_reports()
            self.now_tasks = {s: tg.task_of(s) for s in SEATS}
            self.seat_reports = {s: tg.reports(s) for s in SEATS}
            self.noted = {tid for s in SEATS[:-1] for tid in tg.qc_noted(s, self.seat_reports[s])}
            self._tg = tg
        return self._tg

    def task(self, ref):
        tg = self.task_gc()
        decisions = {seat: d for (seat, tid), d in self.best.items() if tid == ref and d}
        if ref.startswith('qc_'):   # 点検の task 自身の判じは、その task_id の一番新しい軍師の報告
            for _, _, text in self.reports:
                if tg.field(text, 'task_id') == ref and tg.field(text, 'qa_decision'):
                    decisions['gunshi'] = tg.field(text, 'qa_decision').lower()
        if any(tid == ref for _, tid in self.gone):
            for _, _, text in self.reports:
                if ref in tg.list_field(text, 'supersedes') and tg.field(text, 'qa_decision').lower() == 'pass':
                    return True, '%s は差し替えの物が合格した' % ref
        if decisions:
            if all(d == 'pass' for d in decisions.values()):
                return True, ''
            if 'fail' in decisions.values():
                return False, '%s は点検が不合格' % ref
            return False, '%s の点検の判じは %s' % (ref, '・'.join(sorted(set(decisions.values()))))
        mine = [t for t in self.now_tasks.values() if t and t['task_id'] == ref]
        for t in mine:
            if dropped_note(ref, t['status']):
                return True, dropped_note(ref, t['status'])
        if any(t['qc'] == 'none' and t['status'] in TERMINAL[:2] for t in mine):
            return True, ''
        if mine and any(not terminal(t['status']) for t in mine):
            return False, ''
        if ref in self.noted:
            return True, ''
        if mine or any(ref in r for r in self.seat_reports.values()):
            return False, '%s は点検待ち' % ref
        return False, '%s は見つからない (番号を確かめよ)' % ref

    # ── 1 つの相手 ──
    def ref(self, ref):
        """(見られる相手か, 終わったか, 添え字)。"""
        if DAY.match(ref) or MINUTE.match(ref):
            try:
                at = datetime.datetime.fromisoformat(ref)
            except ValueError:
                raise ValueError('%s は在り得ない日付' % ref)
            return True, self.now >= at, ''
        for pattern, look in ((CMD, self.cmd), (LR, self.lr), (TASK, self.task)):
            if pattern.match(ref):
                done, note = look(ref)
                return True, done, note
        return False, False, '「%s」は機械で見られない。自分で確かめよ' % ref


def as_ref(value):
    """for の 1 つを字にする。YAML が日付の型で読んだ物も受ける。それ以外の型は None。"""
    if isinstance(value, datetime.datetime):
        if value.tzinfo:
            value = value.astimezone().replace(tzinfo=None)
        return value.strftime('%Y-%m-%dT%H:%M')
    if isinstance(value, datetime.date):
        return value.isoformat()
    return value.strip() if isinstance(value, str) and value.strip() else None


def judge_item(item, records):
    """(種類, why, part, [for], 添え字)。"""
    if not isinstance(item, dict):
        return 'BAD', '-', '-', [], '待ちの 1 件が {why, for, part} の形でない'
    why = str(item.get('why') or '').strip() or '-'
    part = item.get('part')
    part = part.strip() if isinstance(part, str) and part.strip() else '-'
    raw = item.get('for')
    values = raw if isinstance(raw, list) else [] if raw is None else [raw]
    refs = [as_ref(v) for v in values]
    shown = [r if r is not None else str(v) for r, v in zip(refs, values)]

    def bad(note):
        return 'BAD', why, part, shown, note

    if why == '-':
        return bad('why が無い')
    if why not in WHYS:
        return bad('why が result / file / lord / outside の外')
    if not isinstance(raw, list) or not raw:
        return bad('for (相手の並び) が無い')
    if part == '-':
        return bad('part (待つ部分。全部なら all) が無い')
    if None in refs:
        return bad('for に字でも日付でもない値が在る (刻は YYYY-MM-DD か YYYY-MM-DDTHH:MM)')
    if why == 'file' and not any(CMD.match(r) or TASK.match(r) for r in refs):
        return bad('why: file なのに、その file を握る cmd か task が for に無い')
    seen, left, notes = [], [], []
    try:
        for r in refs:
            visible, done, note = records.ref(r)
            if visible:
                seen.append(done)
                if not done:
                    left.append(r)
            if note:
                notes.append(note)
    except ValueError as e:
        return bad(str(e))
    if not seen:
        return bad('見られる相手が 1 つも無い。見直す日 (YYYY-MM-DD) を足せ')
    if all(seen):
        return 'DONE', why, part, shown, '。'.join(notes)
    if any(seen):
        notes.insert(0, '残り: ' + ','.join(left))
    return 'WAIT', why, part, shown, '。'.join(notes)


def judge_holder(number, status, waits, records):
    """cmd か task 1 つの行。[(種類, 番号, why, part, [for], 添え字)]"""
    def bad(note):
        return ('BAD', number, '-', '-', [], note)

    if waits is not None and not isinstance(waits, list):
        return [bad('waits が並びでない')]
    waits = waits or []
    rows = []
    for item in waits:
        kind, why, part, refs, note = judge_item(item, records)
        rows.append((kind, number, why, part, refs, note))
    whole = any(isinstance(w, dict) and str(w.get('part') or '').strip() == 'all' for w in waits)
    if status in WAITING:
        if not waits:
            rows.append(bad('status が %s なのに waits が無い' % status))
        elif not whole:
            rows.append(bad('status が %s なのに part: all の待ちが無い (一部だけの待ちなら in_progress)' % status))
    elif status in ('in_progress', 'assigned') and whole:
        rows.append(bad('status が %s なのに part: all の待ちが在る' % status))
    return rows


def task_holders():
    """queue/tasks の、待ちを見る task だけ。[(task_id, status, waits)]"""
    out = []
    for seat in SEATS:
        rel = 'queue/tasks/%s.yaml' % seat
        path = os.path.join(ROOT, rel)
        if not os.path.exists(path):
            continue
        try:
            with open(path, encoding='utf-8', errors='replace') as f:
                text = f.read()
        except OSError:
            raise Unreadable('%s が読めない' % rel)
        m = re.search(r'^  status:[ \t]*["\']?([A-Za-z0-9_]+)', text, re.M)
        status = m.group(1) if m else ''
        if terminal(status) or not (status in WAITING or re.search(r'^  waits:', text, re.M)):
            continue
        data = load_yaml(rel)
        task = data.get('task') if isinstance(data, dict) else None
        if not isinstance(task, dict):
            raise Unreadable('%s に task の段が無い' % rel)
        out.append((str(task.get('task_id') or seat), status, task.get('waits')))
    return out


def run(closed, now):
    data = load_yaml('queue/shogun_to_karo.yaml')
    if data is None:
        data = {}
    commands = data.get('commands') if isinstance(data, dict) else None
    if commands is None and isinstance(data, dict):
        commands = []
    if not isinstance(commands, list) or not all(isinstance(c, dict) for c in commands):
        raise Unreadable('queue/shogun_to_karo.yaml の形が違う')
    records = Records(commands, now)
    rows = []
    for c in commands:
        status = str(c.get('status') or '')
        if not terminal(status):
            rows += judge_holder(str(c.get('id')), status, c.get('waits'), records)
    for number, status, waits in task_holders():
        rows += judge_holder(number, status, waits, records)
    if closed:
        rows = [r for r in rows if closed in r[4]]
    return sorted(rows, key=lambda r: ('BAD', 'DONE', 'WAIT').index(r[0]))


def line(kind, number, why, part, refs, note):
    cells = [kind, number, why, part, ','.join(refs) or '-', note]
    return '\t'.join(re.sub(r'[\t\r\n]+', ' ', c) for c in cells)


def main(argv):
    closed = None
    if argv:
        if len(argv) != 2 or argv[0] != '--closed' or not CMD.match(argv[1]):
            print('usage: wait_check.py [--closed cmd_N]', file=sys.stderr)
            return 2
        closed = argv[1]
    try:
        given = os.environ.get('WAIT_CHECK_NOW')
        now = datetime.datetime.fromisoformat(given) if given else datetime.datetime.now()
        rows = run(closed, now)
    except Exception as e:     # 何が読めなくても黙らず 1 行
        why = str(e) if isinstance(e, Unreadable) else '道具の中の誤り (%s: %s)' % (type(e).__name__, e)
        print(line('ERR', '-', '-', '-', [], why))
        return 3
    for row in rows:
        print(line(*row))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
