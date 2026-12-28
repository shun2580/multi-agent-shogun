#!/usr/bin/env python3
"""kept_copies.py — 残した写しの台帳 (cmd_541)。持ち主・片づける期限・期限を過ぎた物の知らせ。

打ち方:
  python3 scripts/kept_copies.py add --path <.work の中の相対路> --seat <席> --cmd <cmd> --task <task>
                                     --kind <clone|worktree|tmp|parts|other> --reason <訳 1 行>
  python3 scripts/kept_copies.py list [--expired]
  python3 scripts/kept_copies.py drop --path <路>
  python3 scripts/kept_copies.py extend --path <路> --days <1..30> --reason <訳 1 行>   (持ち主の席か家老が延ばす)
  python3 scripts/kept_copies.py scan --tsv <work_gc の tsv>   (台帳に無い置き去りを拾う)
  python3 scripts/kept_copies.py notify                         (日に 1 度。期限を過ぎた物が在る時だけ家老へ 1 通)

このscriptは何も消さず、写しにも触れない。書くのは台帳 queue/kept_copies.tsv と logs/kept_copies/ だけ。

期限 (台帳に載せた日からの日数) と訳:
  clone・worktree  7 日  点検と差し戻しは数日で終わる。work_gc の日数の決まり (7 日) と同じ。
  tmp・parts       1 日  作り直せる物。作業の終わりと日の片づけで消えるはずで、残れば何かが起きている。
  other           30 日  証拠や控え。.keep の控えの案 (30 日) と同じ。

期限を過ぎた後: (1) 家老へ知らせる → (2) 持ち主の席か家老が決める (延ばす・プッシュか控えの後に片づけに任せる・
_keep で残す) → (3) 知らせて 7 日なお残れば、その旨を添えて知らせる。自動では消さない。
同じ中身の知らせは 7 日に 1 度まで。_keep の在る置き場の下は、期限を過ぎた物に数えない。

同じ路の add は書き直し。載せた日と延ばした期限は前の物を保つ (日の走りが毎日 add しても期限は延びない)。
消えた物は notify が台帳から外す。
scan が足す行の載せた日は、その走りの日 (前から在る物も、期限はそこから数える)。写しの元の刻 (dir の更新の刻) は訳の頭に
「元の刻 YYYY-MM-DD」と残し、期限が同じ物の中の古い順に使う。写し取った時に古い刻を保った物が、初日から期限超えにならない。
知らせの文は、期限を過ぎた物が SHOW 件を越えたら置き場(.work の直下の dir)ごとにまとめる。一覧の頭にも置き場ごとの件数を書く。
台帳の外の物も、その中か .keep・.trials の直下に _keep が在れば数えない。

環境変数 (試験の差替口): KEPT_COPIES_ROOT (既定=この script の repo)・KEPT_COPIES_TODAY (YYYY-MM-DD)・
KEPT_COPIES_SEND (知らせの command。文を $1 で受ける。既定=bash scripts/inbox_write.sh karo …)。
終了コード: 0=成功・1=書けぬ/送れぬ・2=使い方の誤り。
"""
import argparse
import contextlib
import datetime
import fcntl
import hashlib
import os
import re
import shlex
import subprocess
import sys

ROOT = os.environ.get('KEPT_COPIES_ROOT') or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORK = os.path.join(ROOT, '.work')
LEDGER = os.path.join(ROOT, 'queue/kept_copies.tsv')
LOGDIR = os.path.join(ROOT, 'logs/kept_copies')
COLS = ('path', 'seat', 'cmd', 'task', 'kind', 'reason', 'added', 'until', 'told')
DAYS = {'clone': 7, 'worktree': 7, 'tmp': 1, 'parts': 1, 'other': 30}
SEAT = re.compile(r'(?:ashigaru[1-7]|gunshi|karo|shogun|-)\Z')
STAGE2_DAYS = 7        # 知らせてからこの日数で段 2
REPEAT_DAYS = 7        # 同じ中身はこの日数に 1 度
OUTSIDE = ('.keep', '.trials')  # 台帳の外の置き場 (.work の外)。直下の名だけを見る
OUTSIDE_DAYS = 30
SHOW = 5               # 文に名を出す数
BORN = re.compile(r'台帳に無かった置き去り\(元の刻 ([0-9]{4}-[0-9]{2}-[0-9]{2})\)')


class Usage(Exception):
    pass


def today():
    v = os.environ.get('KEPT_COPIES_TODAY')
    return datetime.date.fromisoformat(v) if v else datetime.date.today()


def date_of(text):
    try:
        return datetime.date.fromisoformat(text)
    except ValueError:
        return None


def one_line(text):
    return ' '.join(re.sub(r'[\x00-\x1f\x7f]', ' ', text).split())


def rel_path(text):
    """.work の中の相対路。外へ出る形と、読みが割れる形は受けない。"""
    p = text.rstrip('/')
    while p.startswith('./'):
        p = p[2:]
    parts = p.split('/')
    if not p or p.startswith('/') or re.search(r'[\x00-\x1f\x7f]', p) or any(x in ('', '.', '..') for x in parts):
        raise Usage('--path は .work の中の相対路: %r' % text)
    if parts[0] == '.work':
        raise Usage('--path は .work からの路 (頭の .work/ は付けない): %s' % p)
    return p


@contextlib.contextmanager
def locked():
    os.makedirs(os.path.dirname(LEDGER), exist_ok=True)
    with open(os.path.join(os.path.dirname(LEDGER), '.kept_copies.lock'), 'a') as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


def load():
    """(行の列, 読めない行の列)。読めない行は捨てずに書き戻す。"""
    rows, bad = [], []
    try:
        with open(LEDGER, encoding='utf-8', errors='surrogateescape') as f:
            lines = f.read().split('\n')
    except FileNotFoundError:
        return rows, bad
    for line in lines:
        if not line or line.startswith('#'):
            continue
        cols = line.split('\t')
        row = dict(zip(COLS, cols))
        if len(cols) == len(COLS) and row['kind'] in DAYS and date_of(row['added']):
            rows.append(row)
        else:
            bad.append(line)
    return rows, bad


def save(rows, bad):
    tmp = LEDGER + '.new'
    with open(tmp, 'w', encoding='utf-8', errors='surrogateescape') as f:
        f.write('# ' + '\t'.join(COLS) + '\n')
        for r in sorted(rows, key=lambda r: r['path']):
            f.write('\t'.join(r[c] for c in COLS) + '\n')
        for line in bad:
            f.write(line + '\n')
    os.replace(tmp, LEDGER)


def due(row):
    return date_of(row['until']) or date_of(row['added']) + datetime.timedelta(days=DAYS[row['kind']])


def born(row):
    """写しの元の刻。scan が訳の頭に残した日。無ければ載せた日。"""
    m = BORN.match(row['reason'])
    return (date_of(m.group(1)) if m else None) or date_of(row['added'])


def marked_keep(path):
    """置き場かその親 (.work の下) に _keep が在る。"""
    parts = path.split('/')
    return any(os.path.lexists(os.path.join(WORK, *parts[:i], '_keep')) for i in range(1, len(parts) + 1))


def gone(path):
    """無いと言い切れる時だけ True。.work が読めぬ・権が無い時は残す。"""
    if not os.path.isdir(WORK):
        return False
    try:
        os.lstat(os.path.join(WORK, path))
    except (FileNotFoundError, NotADirectoryError):
        return True
    except OSError:
        return False
    return False


def stage(row, now):
    """0=期限内か _keep・1=期限超え・2=知らせて 7 日なお残る。"""
    if now <= due(row) or marked_keep(row['path']):
        return 0
    told = date_of(row['told'])
    return 2 if told and (now - told).days >= STAGE2_DAYS else 1


def add(rows, path, seat, cmd, task, kind, reason):
    old = next((r for r in rows if r['path'] == path), None)
    if old:
        rows.remove(old)
    rows.append({'path': path, 'seat': seat, 'cmd': cmd, 'task': task, 'kind': kind, 'reason': reason,
                 'added': old['added'] if old else today().isoformat(),
                 'until': old['until'] if old else '', 'told': old['told'] if old else ''})


def cmd_add(a):
    path = rel_path(a.path)
    if not SEAT.match(a.seat):
        raise Usage('--seat: %r' % a.seat)
    if not re.fullmatch(r'cmd_[0-9]+|-', a.cmd):
        raise Usage('--cmd は cmd_<番号> か -: %r' % a.cmd)
    if not re.fullmatch(r'[A-Za-z0-9_.-]+', a.task):
        raise Usage('--task: %r' % a.task)
    reason = one_line(a.reason)
    if not reason:
        raise Usage('--reason が空')
    if not os.path.lexists(os.path.join(WORK, path)):
        raise Usage('無い路は載せない: .work/%s' % path)
    with locked():
        rows, bad = load()
        add(rows, path, a.seat, a.cmd, a.task, a.kind, reason)
        save(rows, bad)


def cmd_drop(a):
    path = rel_path(a.path)
    with locked():
        rows, bad = load()
        left = [r for r in rows if r['path'] != path]
        if len(left) != len(rows):   # 台帳に無い路は何もしない
            save(left, bad)


def cmd_extend(a):
    path = rel_path(a.path)
    reason = one_line(a.reason)
    if not 1 <= a.days <= 30 or not reason:
        raise Usage('--days は 1〜30、--reason は必ず')
    with locked():
        rows, bad = load()
        row = next((r for r in rows if r['path'] == path), None)
        if not row:
            raise Usage('台帳に無い: %s' % path)
        row['until'] = (today() + datetime.timedelta(days=a.days)).isoformat()
        row['told'] = ''
        row['reason'] = one_line('%s / 延長 %s: %s' % (row['reason'].split(' / 延長 ')[0], today().isoformat(), reason))
        save(rows, bad)


def line_of(r, now):
    s = stage(r, now)
    state = '期限内' if s == 0 else '超過 %d 日' % (now - due(r)).days + ('・知らせて %d 日超' % STAGE2_DAYS if s == 2 else '')
    if s == 0 and marked_keep(r['path']):
        state = '_keep で残す'
    return '\t'.join([r['path'], r['seat'], r['cmd'], r['task'], r['kind'], due(r).isoformat(), state, r['reason']])


def cmd_list(a):
    with locked():
        rows, bad = load()
    now = today()
    for r in sorted(rows, key=lambda r: (due(r), born(r), r['path'])):
        if not a.expired or stage(r, now):
            print(line_of(r, now))
    if bad:
        print('kept_copies: 台帳に読めない行が %d 在る' % len(bad), file=sys.stderr)


def kept_in_tsv(tsv):
    """work_gc の tsv のうち、残した写しの行。(相対路, 種類, 訳)"""
    base = os.path.realpath(WORK) + '/'
    with open(tsv, encoding='utf-8', errors='replace') as f:
        for line in f:
            cols = line.rstrip('\n').split('\t')
            if len(cols) != 4 or not cols[0].startswith(base):
                continue
            rel, action, why = cols[0][len(base):], cols[2], cols[3]
            if action == '残した(内)' and why.startswith(('git の clone を残す:', 'git の bare の写しを残す:',
                                                        'git の写しを残す:')):
                yield rel, 'clone', why
            elif action == '残した(内)' and why.startswith(('git の clone でない', 'git worktree に登録された路')):
                yield rel, 'worktree', why
            elif action == '残した' and why.startswith('git worktree に登録された路を含む'):
                yield rel, 'worktree', why


def cmd_scan(a):
    found = []
    for rel, kind, why in kept_in_tsv(a.tsv):
        try:
            path = rel_path(rel)
            # 写しの元の刻は置き場の dir の刻 (中の刻を全部は見ない)。載せた日には使わず、訳に残す
            seen = datetime.date.fromtimestamp(os.lstat(os.path.join(WORK, path)).st_mtime)
        except (Usage, OSError):
            continue
        found.append((path, kind, why, min(seen, today())))
    with locked():
        rows, bad = load()
        known = {r['path'] for r in rows}
        new = 0
        for path, kind, why, seen in found:
            if path in known:   # task が載せた行 (持ち主と訳が詳しい) は書き換えない
                continue
            m = re.match(r'cmd([0-9]+)(?:_(ashigaru[1-7]|gunshi))?', path)
            add(rows, path, (m and m.group(2)) or '-', 'cmd_' + m.group(1) if m else '-', '-', kind,
                one_line('台帳に無かった置き去り(元の刻 %s): %s' % (seen.isoformat(), why)))
            known.add(path)
            new += 1
        if new:
            save(rows, bad)
    print('kept_copies: 台帳に無かった %d 件を載せた' % new)


def by_place(old, now):
    """期限を過ぎた行を置き場ごとに。[(置き場, 件数, いちばん長い超過の日数, 席, 元の刻の最古)]・超過の長い順。"""
    places = {}
    for _, r in old:   # old は期限の古い順 (同じ期限は元の刻の古い順)
        name = r['path'].split('/')[0]
        if name not in places:
            places[name] = [name, 0, (now - due(r)).days, r['seat'], born(r)]
        places[name][1] += 1
        places[name][4] = min(places[name][4], born(r))
    return list(places.values())


def outside_old(now):
    """.keep と .trials の直下で 30 日を過ぎた物の名。名の末が日付ならその日、他は書き換えの刻。"""
    out = []
    for top in OUTSIDE:
        try:
            names = sorted(os.listdir(os.path.join(ROOT, top)))
        except OSError:
            continue
        if os.path.lexists(os.path.join(ROOT, top, '_keep')):
            continue
        for n in names:
            if os.path.lexists(os.path.join(ROOT, top, n, '_keep')):
                continue
            day = None
            m = re.search(r'-(20[0-9]{2})([0-9]{2})([0-9]{2})', n)
            if m:
                day = date_of('-'.join(m.groups()))
            if not day:
                try:
                    day = datetime.date.fromtimestamp(os.lstat(os.path.join(ROOT, top, n)).st_mtime)
                except OSError:
                    continue
            if (now - day).days > OUTSIDE_DAYS:
                out.append('%s/%s' % (top, n))
    return out


def safe(text):
    """inbox の文に入れる字。命令として読まれ得る字と制御の字を落とす。"""
    return re.sub(r'[`\\$"\'\x00-\x1f\x7f]', '_', text)


def send(text):
    cmd = os.environ.get('KEPT_COPIES_SEND')
    argv = shlex.split(cmd) + [text] if cmd else [
        'bash', os.path.join(ROOT, 'scripts/inbox_write.sh'), 'karo', text, 'kept_copies_expired', 'bgjob']
    try:
        return subprocess.run(argv, cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                              timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def cmd_notify(a):
    os.makedirs(LOGDIR, exist_ok=True)
    now = today()
    with locked():
        rows, bad = load()
        left = [r for r in rows if not gone(r['path'])]
        if len(left) != len(rows):
            save(left, bad)
    old = [(stage(r, now), r) for r in left]
    old = sorted([(s, r) for s, r in old if s], key=lambda x: (due(x[1]), born(x[1]), x[1]['path']))
    outside = outside_old(now)
    places = by_place(old, now)

    with open(os.path.join(LOGDIR, 'expired.txt'), 'w', encoding='utf-8', errors='surrogateescape') as f:
        f.write('置き去りの一覧 %s (期限を過ぎた物。路は .work から)\n' % now.isoformat())
        for name, n, days, seat, first in places:
            f.write('# 置き場 %s\t%d 件\t超過 最長 %d 日\t%s\t元の刻 最古 %s\n' % (name, n, days, seat, first.isoformat()))
        for _, r in old:
            f.write(line_of(r, now) + '\n')
        for n in outside:
            f.write('%s\t台帳の外 (%d 日を過ぎた控えか試し)\n' % (n, OUTSIDE_DAYS))
        if bad:
            f.write('台帳に読めない行 %d\n' % len(bad))

    mark = os.path.join(LOGDIR, 'last_notice')
    if not old and not outside and not bad:
        with open(mark, 'w') as f:
            f.write('')
        return 0
    body = '\n'.join(['%s %d' % (r['path'], s) for s, r in old] + outside + bad)
    sig = hashlib.sha256(body.encode('utf-8', 'surrogateescape')).hexdigest()
    try:
        with open(mark) as f:
            last_sig, last_day = f.read().split()
    except (OSError, ValueError):
        last_sig, last_day = '', ''
    if sig == last_sig and date_of(last_day) and (now - date_of(last_day)).days < REPEAT_DAYS:
        return 0

    stale = sum(1 for s, _ in old if s == 2)
    text = '置き去りの一覧: 期限を過ぎた写し %d 件・置き場 %d か所(うち知らせて %d 日超 %d 件)・台帳の外の古い控えと試し %d 件。' % (
        len(old), len(places), STAGE2_DAYS, stale, len(outside))
    if len(old) > SHOW:
        text += '古い順の置き場: ' + '、'.join('%s(%s・%d 件・超過 %d 日)' % (name, seat, n, days)
                                          for name, n, days, seat, _ in places[:SHOW])
        if len(places) > SHOW:
            text += ' ほか %d か所' % (len(places) - SHOW)
        text += '。'
    elif old:
        text += '古い順: ' + '、'.join('%s(%s・超過 %d 日)' % (r['path'], r['seat'], (now - due(r)).days)
                                    for _, r in old) + '。'
    if bad:
        text += '台帳に読めない行が %d 在る。' % len(bad)
    text += ('持ち主の席か家老が決める: 延ばす(kept_copies.py extend)・プッシュか控えの後は日の片づけに任せる・'
             '残すなら置き場に _keep。自動では消さない。全部は logs/kept_copies/expired.txt')
    if stale:
        text += '。知らせて %d 日を過ぎた物は、要対応か lord_reports へ上げるかを決めること' % STAGE2_DAYS
    if not send(safe(text)):
        print('kept_copies: 知らせを送れない', file=sys.stderr)
        return 1
    with open(mark, 'w') as f:
        f.write('%s %s\n' % (sig, now.isoformat()))
    with locked():
        rows, bad = load()
        told = {r['path'] for _, r in old}
        for r in rows:
            if r['path'] in told and not r['told']:
                r['told'] = now.isoformat()
        save(rows, bad)
    return 0


def main(argv):
    p = argparse.ArgumentParser(prog='kept_copies.py')
    sub = p.add_subparsers(dest='what', required=True)
    s = sub.add_parser('add')
    for name in ('path', 'seat', 'cmd', 'task', 'reason'):
        s.add_argument('--' + name, required=True)
    s.add_argument('--kind', required=True, choices=sorted(DAYS))
    s.set_defaults(run=cmd_add)
    s = sub.add_parser('list')
    s.add_argument('--expired', action='store_true')
    s.set_defaults(run=cmd_list)
    s = sub.add_parser('drop')
    s.add_argument('--path', required=True)
    s.set_defaults(run=cmd_drop)
    s = sub.add_parser('extend')
    s.add_argument('--path', required=True)
    s.add_argument('--days', required=True, type=int)
    s.add_argument('--reason', required=True)
    s.set_defaults(run=cmd_extend)
    s = sub.add_parser('scan')
    s.add_argument('--tsv', required=True)
    s.set_defaults(run=cmd_scan)
    s = sub.add_parser('notify')
    s.set_defaults(run=cmd_notify)
    a = p.parse_args(argv)
    try:
        return a.run(a) or 0
    except Usage as e:
        print('kept_copies: %s' % e, file=sys.stderr)
        return 2
    except OSError as e:
        print('kept_copies: %s: %s' % (type(e).__name__, e), file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
