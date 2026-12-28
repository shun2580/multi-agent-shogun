#!/usr/bin/env python3
"""outcomes.py — 成果の行き先の台帳 queue/outcomes.tsv (cmd_541)。

打ち方:
  python3 scripts/outcomes.py add --cmd <cmd_N> --task <task_id|*> --seat <席|-> --outcome <main|rejected|none|pending>
                                  --evidence <証し> --by <記した席>
  python3 scripts/outcomes.py get --cmd <cmd_N> [--task <task_id|*>]   (席ごとの後の行。無ければ終了 1)
  python3 scripts/outcomes.py check [--file <台帳>]                     (全部の行の証しを確かめる。1 件でも駄目なら終了 1)
  python3 scripts/outcomes.py import <台帳の形の file>                  (確かめの通る行だけを足す。通らぬ行は名を出す)
  python3 scripts/outcomes.py has --cmd <cmd_N> --task <task_id> --seat <席>
      (done.sh の止めの口。行が在れば found と出して終了 0・無ければ missing と出して終了 1・台帳が読めない・書けない・
       壊れていて判じられなければ unknown と出して終了 3。呼び側は missing の字の時だけ止める)
  python3 scripts/outcomes.py settle
      (証しが commit の字だけの pending の行で、その全部が手元の origin/main から届く物に main の行を足す。
       迷う物は触らず、数を出す)

行き先と証し:
  main     完成品が公開済みの main に入った。証し= <repo の id>@<commit の 40 字> (本陣は shogun@…。複数は空白で並べる)。
           その repo の手元の refs/remotes/origin/main から commit に届く時だけ通る (GitHub へは出ない)。
  rejected 採らない・後の版に替わった。  none  main に入れる物を初めから作らない作業。
           どちらも証し= それが書いてある file の路。root の中の在る file で、.work の外 (片づけで消えるため)。
  pending  これから入れる・まだ決まらない・確かめられない。証し= 訳。迷ったら pending (残す側)。
行は 席・cmd・task_id の 3 つで引く (同じ番号でも席が違えば別の行)。pending の後の行は後の行が勝つ。決まった行き先
(main・rejected・none) の後に違う行き先 (pending も) の行が在る時は、判じは後の行を勝たせず写しを残す。
task の行には席を書く (- の行は * の行にだけ使う。task の行の - は pending か食い違いの時だけ効く)。
cmd をまとめた行は task を * にする (閉じた cmd に、main に入れる前の完成品が残っていないと確かめた紙を証しにする)。

欄 (タブ区切り・1 行 1 件): 刻 / cmd / task_id / 席 / 行き先 / 証し / 記した席。台帳は git で追わない。書くのはこの道具だけ (錠を取る)。
何も消さない。環境変数 (試験の差替口): OUTCOMES_ROOT (既定=この script の repo の root)。
終了コード: 0=成功・1=確かめが通らぬ/行が無い・2=使い方の誤り。
"""
import argparse
import datetime
import fcntl
import os
import re
import subprocess
import sys

ROOT = os.environ.get('OUTCOMES_ROOT') or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LEDGER = os.path.join(ROOT, 'queue/outcomes.tsv')
OUTCOMES = ('main', 'rejected', 'none', 'pending')
CMD = re.compile(r'cmd_[0-9]+\Z')
TASK = re.compile(r'(\*|[A-Za-z0-9_.-]+)\Z')
SEAT = re.compile(r'(ashigaru[1-7]|gunshi|karo|shogun|-)\Z')
MAIN_ITEM = re.compile(r'([A-Za-z0-9_.-]+)@([0-9a-f]{40})\Z')
SHOGUN_IDS = ('shogun', 'multi-agent-shogun')


def one_line(text):
    return ' '.join(re.sub(r'[\x00-\x1f\x7f]', ' ', text).split())


def rows(path=None):
    """台帳の行を古い順に。欄の数が違う行・見出しの行は読まない (読まぬ行は「行なし」= 残す側)。"""
    out = []
    try:
        with open(path or LEDGER, encoding='utf-8', errors='replace') as f:
            for n, line in enumerate(f):
                c = line.rstrip('\r\n').split('\t')
                if len(c) != 7 or line.startswith('#') or not CMD.match(c[1].strip()):
                    continue
                c = [x.strip() for x in c]
                out.append({'n': n, 'at': c[0], 'cmd': c[1], 'task': c[2], 'seat': c[3], 'outcome': c[4],
                            'evidence': c[5], 'by': c[6]})
    except FileNotFoundError:
        pass
    return out


def key_of(row):
    return (row['seat'], row['cmd'], row['task'])


def latest(all_rows):
    """{(席, cmd, task): 後の行}"""
    return {key_of(r): r for r in all_rows}


def disagreement(seq):
    """決まった行き先の後に違う行き先の行が在れば '前→…→後' の字。無ければ ''。pending からの直しは数えない。"""
    decided = ''
    for r in seq:
        if decided and r['outcome'] != decided:
            return '→'.join(x['outcome'] for x in seq)
        if r['outcome'] != 'pending':
            decided = decided or r['outcome']
    return ''


def split_keys(all_rows):
    """{(席, cmd, task): 食い違いの字}。食い違う鍵だけ。"""
    seen = {}
    for r in all_rows:
        seen.setdefault(key_of(r), []).append(r)
    return {k: d for k, d in ((k, disagreement(v)) for k, v in seen.items()) if d}


def repo_paths():
    out = {k: ROOT for k in SHOGUN_IDS}
    rid = None
    try:
        with open(os.path.join(ROOT, 'config/projects.yaml'), encoding='utf-8', errors='replace') as f:
            for line in f:
                m = re.match(r'\s*-\s+id:\s*["\']?([A-Za-z0-9_.-]+)', line)
                if m:
                    rid = m.group(1)
                    continue
                m = re.match(r'\s*path:\s*["\']?([^"\'#\n]+?)["\']?\s*(#.*)?$', line)
                if m and rid and rid not in SHOGUN_IDS:
                    out[rid] = m.group(1)
    except OSError:
        pass
    return out


_seen = {}


def in_origin_main(repo, sha):
    key = (repo, sha)
    if key not in _seen:
        env = dict(os.environ, GIT_OPTIONAL_LOCKS='0')
        for k in ('GIT_DIR', 'GIT_WORK_TREE'):
            env.pop(k, None)
        try:
            r = subprocess.run(['git', '-C', repo, 'merge-base', '--is-ancestor', sha, 'refs/remotes/origin/main'],
                               env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
            _seen[key] = r.returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            _seen[key] = False
    return _seen[key]


def verify(row):
    """'' = 証しが確かめられた (pending は訳が在れば可)。それ以外は、確かめられぬ訳。"""
    outcome, evidence = row['outcome'], row['evidence']
    if outcome not in OUTCOMES:
        return '行き先の字が 4 つのどれでもない'
    if not evidence:
        return '証しが空'
    if outcome == 'pending':
        return ''
    text, n = evidence, 1
    while n:
        text, n = re.subn(r'\([^()]*\)|（[^（）]*）', ' ', text)
    items = [x for x in re.split(r'[\s,、]+', text) if x]
    if not items:
        return '証しが空'
    if outcome == 'main':
        repos = repo_paths()
        for item in items:
            m = MAIN_ITEM.match(item)
            if not m:
                return 'main の証しは <repo の id>@<40 字の commit>'
            if m.group(1) not in repos:
                return '登録に無い repo の id'
            if not in_origin_main(repos[m.group(1)], m.group(2)):
                return 'commit が origin/main に無いか確かめられない'
        return ''
    root = os.path.realpath(ROOT)
    for item in items:
        path = os.path.realpath(item if item.startswith('/') else os.path.join(ROOT, item))
        if not path.startswith(root + '/') or not os.path.isfile(path) or os.path.getsize(path) == 0:
            return '証しの file が在ると確かめられない'
        if path.startswith(root + '/.work/'):
            return '証しの file が .work の中 (片づけで消える)'
    if not names_task(row, items):
        return '証しの file に task の番号 (* の行は cmd の番号) が無い'
    return ''


def names_task(row, items):
    """rejected・none の証しのどれかの中に、その task の番号 (* の行は cmd の番号) が字で在るか。"""
    if row['task'] == '*':
        key = r'(?<![0-9])cmd_?%s(?![0-9])' % row['cmd'][4:]
    else:
        key = r'(?<![0-9A-Za-z])%s(?![0-9A-Za-z])' % re.escape(re.sub(r'^subtask_', '', row['task']))
    for item in items:
        path = item if item.startswith('/') else os.path.join(ROOT, item)
        try:
            with open(path, encoding='utf-8', errors='replace') as f:
                if re.search(key, f.read(4 << 20)):
                    return True
        except OSError:
            continue
    return False


def none_with_patch(evidence):
    """none の証しの報告が、差の file を成果に挙げているか (files_modified の段に .patch)。"""
    for item in evidence.split():
        path = item if item.startswith('/') else os.path.join(ROOT, item)
        try:
            with open(path, encoding='utf-8', errors='replace') as f:
                text = f.read(1 << 20)
        except OSError:
            continue
        m = re.search(r'^([ \t]*)files_modified:(.*(?:\n\1[ \t]+.*|\n\1-.*)*)', text, re.M)
        if m and '.patch' in m.group(2):
            return True
    return False


def append(lines, recheck=None):
    """recheck が在れば、錠を取った後に recheck(lines) で足す行を選び直す。足した行の数を返す。"""
    os.makedirs(os.path.dirname(LEDGER), exist_ok=True)
    with open(LEDGER + '.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if recheck:
            lines = recheck(lines)
            if not lines:
                return 0
        try:
            with open(LEDGER, 'rb') as f:
                f.seek(-1, os.SEEK_END)
                broken = f.read(1) != b'\n'   # 途中で切れた行に次の行を繋がない
        except OSError:
            broken = False
        with open(LEDGER, 'a', encoding='utf-8') as f:
            f.write(('\n' if broken else '') + ''.join(x + '\n' for x in lines))
    return len(lines)


def check_shape(r):
    if not CMD.match(r['cmd']) or not TASK.match(r['task']) or not SEAT.match(r['seat']) or not SEAT.match(r['by']):
        return 'cmd・task・席の字の形が違う'
    bad = verify(r)
    if not bad and r['outcome'] == 'none' and none_with_patch(r['evidence']):
        bad = '証しの報告が差の file (.patch) を成果に挙げている。none にしない'
    return bad


def line_of(r):
    return '\t'.join(one_line(r[k]) for k in ('at', 'cmd', 'task', 'seat', 'outcome', 'evidence', 'by'))


def has(cmd, task, seat):
    """'found'・'missing'・'unknown' (台帳が読めない・書けない・壊れている、字の形が違う)。"""
    if not CMD.match(cmd) or not TASK.match(task) or not SEAT.match(seat):
        return 'unknown'
    try:
        # 行を足せぬ台帳で止めると、task が閉じられなくなる
        if not os.access(LEDGER if os.path.exists(LEDGER) else os.path.dirname(LEDGER), os.W_OK):
            return 'unknown'
        all_rows = rows()
        if any(key_of(r) == (seat, cmd, task) for r in all_rows):
            return 'found'
        if not all_rows and os.path.exists(LEDGER):
            with open(LEDGER, 'rb') as f:
                if any(x.strip() and not x.startswith(b'#') for x in f):
                    return 'unknown'   # 中身が在るのに 1 行も読めない
    except OSError:
        return 'unknown'
    return 'missing'


COMMIT_ITEM = re.compile(r'(?:([A-Za-z0-9_.-]+)@)?([0-9a-f]{7,40})\Z')


def full_commit(repo, sha):
    """sha (7 字以上) の commit の 40 字。1 つに決まらなければ ''。"""
    env = dict(os.environ, GIT_OPTIONAL_LOCKS='0')
    for k in ('GIT_DIR', 'GIT_WORK_TREE'):
        env.pop(k, None)
    try:
        r = subprocess.run(['git', '-C', repo, 'rev-parse', '--verify', '--quiet', sha + '^{commit}'],
                           env=env, capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return ''
    out = r.stdout.strip()
    # sha と同じ字の branch や tag を commit と読まない
    return out if r.returncode == 0 and out.startswith(sha) else ''


def settled_evidence(evidence, repos):
    """(main の証し, '') か (None, 触らぬ訳)。証しは commit の字だけ (文が混じる行は、下地の commit と見分けられない)。"""
    found = [COMMIT_ITEM.match(x) for x in re.split(r'[\s,、]+', evidence) if x]
    if not found or not all(found):
        return None, '証しが commit の字だけでない'
    out = []
    for m in found:
        rid = m.group(1) or SHOGUN_IDS[0]
        sha = full_commit(repos[rid], m.group(2)) if rid in repos else ''
        if not sha or not in_origin_main(repos[rid], sha):
            return None, 'origin/main に届くと確かめられない'
        out.append('%s@%s' % (rid, sha))
    return ' '.join(out), ''


def settle(now):
    all_rows = rows()
    split, repos = split_keys(all_rows), repo_paths()
    new, seen, skipped = [], {}, {}
    for key, r in latest(all_rows).items():
        if r['outcome'] != 'pending':
            continue
        if r['task'] == '*' or r['seat'] == '-':
            why = 'まとめの行'
        elif key in split:
            why = '行き先が食い違う'
        else:
            evidence, why = settled_evidence(r['evidence'], repos)
        if not why:
            row = dict(r, at=now, outcome='main', evidence=evidence, by='-')
            why = check_shape(row)
        if why:
            skipped[why] = skipped.get(why, 0) + 1
            continue
        line = line_of(row)
        new.append(line)
        seen[line] = (key, r['n'])

    def recheck(lines):
        # git を見ている間に同じ鍵の行が足されていたら、その行が勝つ
        now_latest = latest(rows())
        return [x for x in lines if now_latest.get(seen[x][0], {}).get('n') == seen[x][1]]

    added = append(new, recheck) if new else 0
    tail = ''.join('・%s %d' % (k, v) for k, v in sorted(skipped.items()))
    print('settle: main の行を足した %d・触らぬ pending %d%s' % (added, sum(skipped.values()), tail))
    return 0


def main(argv):
    ap = argparse.ArgumentParser(prog='outcomes.py')
    sub = ap.add_subparsers(dest='verb', required=True)
    a = sub.add_parser('add')
    for k in ('cmd', 'task', 'seat', 'outcome', 'evidence', 'by'):
        a.add_argument('--' + k, required=True)
    g = sub.add_parser('get')
    g.add_argument('--cmd', required=True)
    g.add_argument('--task')
    c = sub.add_parser('check')
    c.add_argument('--file')
    i = sub.add_parser('import')
    i.add_argument('file')
    h = sub.add_parser('has')
    for k in ('cmd', 'task', 'seat'):
        h.add_argument('--' + k, required=True)
    sub.add_parser('settle')
    o = ap.parse_args(argv)
    now = datetime.datetime.now().astimezone().isoformat(timespec='seconds')
    if o.verb == 'add':
        r = {k: one_line(getattr(o, k)) for k in ('cmd', 'task', 'seat', 'outcome', 'evidence', 'by')}
        r['at'] = now
        bad = check_shape(r)
        if bad:
            print('outcomes: 書かない: %s' % bad, file=sys.stderr)
            return 1
        append([line_of(r)])
        return 0
    if o.verb == 'has':
        answer = has(o.cmd, o.task, o.seat)
        print(answer)
        return {'found': 0, 'missing': 1}.get(answer, 3)
    if o.verb == 'settle':
        return settle(now)
    if o.verb == 'get':
        got = [r for r in latest(rows()).values() if r['cmd'] == o.cmd and (not o.task or r['task'] == o.task)]
        for r in sorted(got, key=lambda x: x['n']):
            print(line_of(r))
        return 0 if got else 1
    if o.verb == 'check':
        bad = 0
        for r in latest(rows(o.file)).values():
            why = verify(r)
            if why:
                bad += 1
                print('%s %s %s: %s' % (r['cmd'], r['task'], r['seat'], why))
        return 1 if bad else 0
    good, bad = [], 0
    for r in rows(o.file):
        why = check_shape(r)
        if why:
            bad += 1
            print('足さない: %s %s: %s' % (r['cmd'], r['task'], why))
        else:
            good.append(line_of(r))
    if good:
        append(good)
    print('足した %d 行・足さない %d 行' % (len(good), bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
