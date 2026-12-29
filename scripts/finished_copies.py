#!/usr/bin/env python3
"""finished_copies.py — 終わった作業の git の写しの片づけの、記録の側の判じ (cmd_541・殿の足し 11)。

走りの入口は scripts/work_gc.sh --finished [--apply]。このscriptが自分で消すのは、下の force-remove の 1 つだけ。
  work_gc.sh が呼ぶ口:
    plan    --out <file> --closed "<閉じた cmd の番号>" [--apply]   .work の写しを全部拾い、記録で判じる
    recheck --plan <file> --place <置き場> --closed "…"             消す直前に判じ直し、証拠を _evidence/ へ写す
    finish  --plan <file> --tsv <work_gc の tsv>                    記録・合計・知らせ
    force-remove --plan <file> --rel <写し> --closed "…"           変更が在って git が外しを断った worktree を、
            書き出して照らした後に限り git の強制の外しで外す (殿の決め factory288 の 3。強制を打つのはここだけ)
  人が打つ口:  lists  (合格の記しを待っている一覧を出す)
  知らせの口:  failed (work_gc_boot.sh が、走りの失敗の時に呼ぶ。家老へ 1 通と、殿へ ntfy は 1 日 1 度)
               stale  (schedule-guard が呼ぶ。旗が list か on で、日の走りが 26 時間走り終えていなければ殿へ 1 日 1 度)

ここで判じる条件 (全部):
  (い) その置き場の席の、その cmd の task が終わり、点検に合格している (scripts/task_gc.py waiting と同じ読み)。
       どの task がどの写しを作ったかは記録に無いので、席とその cmd の task の全部を単位にする。
       席が今も同じ cmd の task を動かしている時は、今の task より前の task を同じ条件で見て、写しの変わりが
       今の task の始まりより前・今の task の本文に置き場の名も写しの名も出ない物だけを対象にする。
       今の task に redo_of が在る間は直し中なので、その席のその cmd の写しは全部残す。
  (ろ) その task の全部の行き先が台帳 queue/outcomes.tsv で main・rejected・none で、証しが確かめられる。
       閉じた cmd は、* の行が在れば置き場をまとめて対象にする (* の行より後の pending は残す)。
       行は 席・cmd・task の 3 つで引き、台帳の行が食い違う時は残す (scripts/outcomes.py)。
       行き先に依らず、写しの中にだけ在る物 (main に無い commit と未コミットの変更) は patch にして
       _evidence/ へ移してから消す (finished_copies_fix.py)。移さない物は路の名を同じ所の一覧に書く。
       見切れぬ写し (中に別の .git や bare の repo が在る物も) は残す。
  置き場の名に cmd か席が無い物と、置き場自身が写しの物は、対応の表 config/finished_copies_places.tsv
  (置き場 <TAB> cmd <TAB> 席 <TAB> 証しの file) に在る物だけを、同じ条件で判じる。
  残す: 席も表も * の行も無い・記録が無い・_keep・残す一覧 config/finished_copies_keep.tsv に当たる
        (作り直せない image の唯一の元)・表に無い置き場自身の写し・登録の無い worktree・git が中を読めない写し
        (bare・壊れた repo)・証拠を移せない。
(は) の 24 時間・使っている process・借りている写し・動いている task は work_gc.sh が見る。
  消す直前に、一覧の刻より後に書かれた記録が置き場を名指していれば、その置き場は次の回に回す。

bare の写しは、finished_copies_bare.py の最小の形 (固有の物が無いか、試験が作った使い捨て) だけが消せる側。書き出さずに消す。

門: 初めの 3 回の消しは、軍師の合格の記しの在る一覧の行だけ。記し = queue/reports/finished_copies_pass_<任意>.yaml
      list: logs/finished_copies/<刻>.tsv
      sha256: <その一覧の file の sha256>
      qa_decision: pass
      checked_by: gunshi
    記し 1 つは 1 回だけ使う。4 回目からは、1 回の量が線を超えた時だけ記しが要る。
  初めて通る形の行は、回と量に依らず記しが要る。形ごとの記しは別で、片方の記しではもう片方の行は消えない:
    HEAD の無い写し = form: の行の無い記し。bare の最小の形 = 上の 4 行に「form: bare」を足した記し。
    (form: nohead bare と両方を書いた記しは、両方に効く)
    部品つきの worktree (下) = 「form: parts」を足した記し。初めてに限らず毎回要る。
    線 = 「2 回目より後の消した量の、直近 7 回の中央の値の 3 倍」と 2 GB の大きい方 (初めの 1 回は数えない)。

旗 config/settings.yaml の features.finished_copies = off | list | on (欄が無い・空・未知の値は off)。
部品つきの worktree: git が部品の訳で外しを断る worktree は残す。例外は config/finished_copies_parts.tsv に路の名が
在る写しだけ (殿の許し 2026-12-28)。部品が本陣の部品への link か記された commit と同じ中身で、残りの作業の木が
書き出した物と照らして合い、合格の記し (form: parts) の一覧に載る時だけ、強制の外しで外す。lock・部品の git の dir・
部品の中の独自の commit や変更や追っていない file は残す。

残す一覧 = 1 行に「.work からの相対の路 <TAB> 訳」。git で追わない。無ければ何も消さない。
環境変数 (試験の差替口): FINISHED_COPIES_ROOT・FINISHED_COPIES_SEND (知らせの command。文を $1 で受ける)・
FINISHED_COPIES_LINE_FLOOR (線の下限の byte)・
FINISHED_COPIES_KEEP・FINISHED_COPIES_PLACES・FINISHED_COPIES_LEDGER (見るだけの走りだけ。別の一覧・表・台帳)・
FINISHED_COPIES_NTFY (殿へ知らせる command)・FINISHED_COPIES_SETTINGS・FINISHED_COPIES_LOGDIR (schedule-guard が渡す)。
終了コード: 0=成功・1=失敗・2=使い方の誤り。
"""
import argparse
import concurrent.futures
import datetime
import errno
import glob
import hashlib
import collections
import json
import os
import re
import shlex
import shutil
import stat
import statistics
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
ROOT = os.path.realpath(os.environ.get('FINISHED_COPIES_ROOT')
                        or os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ['TASK_GC_ROOT'] = ROOT
os.environ['OUTCOMES_ROOT'] = ROOT
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import finished_copies_bare as bare  # noqa: E402
import notice_cap  # noqa: E402
import finished_copies_fix as fix  # noqa: E402
import finished_copies_nohead as nohead  # noqa: E402
import outcomes  # noqa: E402
import task_gc  # noqa: E402

WORK = os.path.join(ROOT, '.work')
LOGDIR = os.environ.get('FINISHED_COPIES_LOGDIR') or os.path.join(ROOT, 'logs/finished_copies')
SETTINGS = os.environ.get('FINISHED_COPIES_SETTINGS') or os.path.join(ROOT, 'config/settings.yaml')
STALE_SEC = 26 * 3600
STATE = os.path.join(LOGDIR, 'state.tsv')
KEEP_FILE = os.path.join(ROOT, 'config/finished_copies_keep.tsv')
# 部品が在って git が外しを断る worktree のうち、照らした後に強制の外しで外してよい写しの名指し (追う file)
PARTS_FILE = os.path.join(ROOT, 'config/finished_copies_parts.tsv')
PARTS_MARK = '部品つきの worktree'
PARTS_FORM = 'parts'
PLACES_FILE = os.path.join(ROOT, 'config/finished_copies_places.tsv')
NONE_DELETABLE = True                      # 殿の答え factory284: none (調べ・点検だけ) は消せる側
SEAT_RE = re.compile(r'(ashigaru[1-7]|gunshi)\Z')
GIB = 1073741824
GATE_RUNS = 3
LINE_FLOOR = int(os.environ.get('FINISHED_COPIES_LINE_FLOOR') or 2 * GIB)   # 環境変数は試験の差替口
QUIET = 86400
# 一覧の刻より後の記録を拾う時の余り (秒)。時計の小さな戻りに備えて、この分だけ前の記録も控えと比べる (残す側)。
# 控えと比べられる置き場 (名に cmd) だけに効かせる。比べられぬ置き場に効かせると、一覧の直前に名を書いた記録で残る
NAMED_SLACK = 2.0
WORKERS = min(8, os.cpu_count() or 1)         # git の呼びが大半ゆえ並べて走らせる
PLAN_BUDGET = int(os.environ.get('FINISHED_COPIES_PLAN_BUDGET') or 600)   # 一覧作りの上限の秒。超えた分は次の回
EVIDENCE_DIR_MAX = 20 * 1024 * 1024
EVIDENCE_MAX = 100 * 1024 * 1024
SKIP_TOP = ('dark', 'local-scan', '_evidence')   # ほかの決まりが持つ置き場と、移した証拠
SKIP_DIRS = ('node_modules', '.venv', '_evidence')
PLACE_RE = re.compile(r'cmd([0-9]+)_(ashigaru[1-7]|gunshi)(_|$)')
CMD_RE = re.compile(r'cmd([0-9]+)(?![0-9])')
CRED = re.compile(r'(^\.env(\..*)?$|\.(pem|key|p12|pfx)$|^id_(rsa|dsa|ecdsa|ed25519)|^\.(netrc|npmrc|git-credentials)$'
                  r'|^(hosts\.yml|auth\.json)$|secrets?(\.|$)|credential|tokens?(\.(txt|json|ya?ml|env))?$)', re.I)


def flag():
    text = task_gc.read(SETTINGS) or ''
    m = re.search(r'^features:[ \t]*\n((?:(?:[ \t#].*)?\n)*)', text + '\n', re.M)
    if not m:
        return 'off'
    v = re.search(r'^  finished_copies:[ \t]*["\']?([A-Za-z-]*)', m.group(1), re.M)
    return v.group(1) if v and v.group(1) in ('on', 'list') else 'off'


def clean_text(text):
    return ' '.join(re.sub(r'[\x00-\x1f\x7f]', ' ', str(text)).split()) or '-'


def rel_of(path):
    return os.path.relpath(path, WORK)


def under(a, b):
    return a == b or a.startswith(b + '/')


# ── 写しを拾う ───────────────────────────────────────────────────────────────
def is_bare(path):
    return (os.path.isfile(os.path.join(path, 'HEAD')) and os.path.isdir(os.path.join(path, 'objects'))
            and os.path.isdir(os.path.join(path, 'refs')))


def registered_worktrees():
    """{登録の在る worktree の解いた路: その repo の路}"""
    out = {}
    env = dict(os.environ, GIT_OPTIONAL_LOCKS='0')
    for repo in sorted(set(outcomes.repo_paths().values())):
        if not os.path.exists(os.path.join(repo, '.git')):
            continue
        try:
            r = subprocess.run(['git', '-C', repo, 'worktree', 'list', '--porcelain'], env=env, capture_output=True,
                               text=True, errors='surrogateescape', timeout=60)
        except (OSError, subprocess.TimeoutExpired):
            continue
        for line in r.stdout.split('\n'):
            if line.startswith('worktree '):
                path = os.path.realpath(line[9:])
                if path != os.path.realpath(repo):
                    out[path] = repo
    return out


def find_copies():
    """[(路, 形)] 形 = clone | bare | gitfile | gitlink。いちばん外の写しだけ (中の写しは外の写しと一緒に扱う)。"""
    found = []
    try:
        top = sorted(os.scandir(WORK), key=lambda e: e.name)
    except FileNotFoundError:
        return found
    stack = [e.path for e in reversed(top) if e.is_dir(follow_symlinks=False) and e.name not in SKIP_TOP]
    while stack:
        d = stack.pop()
        dot = os.path.join(d, '.git')
        if os.path.islink(dot):
            found.append((d, 'gitlink'))
            continue
        if os.path.isdir(dot):
            found.append((d, 'clone'))
            continue
        if os.path.isfile(dot):
            found.append((d, 'gitfile'))
            continue
        if is_bare(d):
            found.append((d, 'bare'))
            continue
        try:
            entries = sorted(os.scandir(d), key=lambda e: e.name, reverse=True)
        except OSError:
            continue
        stack.extend(e.path for e in entries if e.is_dir(follow_symlinks=False) and e.name not in SKIP_DIRS)
    return found


# ── 記録の判じ ───────────────────────────────────────────────────────────────
def places_map(path=None):
    """{置き場の相対の路: (cmd の番号か '', 席か None, 証しの file)}。表が無ければ {}。"""
    out = {}
    for line in (task_gc.read(path or PLACES_FILE) or '').split('\n'):
        c = [x.strip() for x in line.split('\t')]
        if len(c) < 4 or line.startswith('#') or not c[0]:
            continue
        m = re.match(r'cmd_([0-9]+)\Z', c[1])
        key = os.path.normpath(c[0][6:] if c[0].startswith('.work/') else c[0])
        out[key] = (m.group(1) if m else '', c[2] if SEAT_RE.match(c[2]) else None, c[3])
    return out


def epoch_of(stamp):
    try:
        return datetime.datetime.fromisoformat(stamp.strip().strip('"\'')).timestamp()
    except ValueError:
        return 0


def keep_of(reason, cmd='-', task='-', outcome='-', evidence='-'):
    return {'ok': False, 'reason': reason, 'cmd': cmd, 'task': task, 'outcome': outcome, 'evidence': evidence,
            'cut': 0, 'body': ''}


class Records:
    def __init__(self, closed, ledger=None, places=None):
        self.closed = set(closed.split())
        self.rows = outcomes.rows(ledger)
        self.latest = outcomes.latest(self.rows)
        self.split = outcomes.split_keys(self.rows)
        # 席の名の無い task の pending は、どの席の分か分からないので、同じ番号の全部の席を残す
        self.loose = {(c, t) for (s, c, t), r in self.latest.items()
                      if t != '*' and not SEAT_RE.match(s) and (r['outcome'] == 'pending' or (s, c, t) in self.split)}
        self.verdicts = task_gc.verdicts()
        self.places = places_map(places)
        self.cache = {}

    def mapped(self, rel):
        """rel に当たる表の行 (いちばん長い物) → (表の置き場の路, 行)。無ければ (None, None)。"""
        parts = rel.split('/')
        for n in range(len(parts), 0, -1):
            key = '/'.join(parts[:n])
            if key in self.places:
                return key, self.places[key]
        return None, None

    def judge(self, rel):
        """写し rel の記録の判じ。keep_of の形の dict (ok が真なら消せる側)。"""
        place = rel.split('/')[0]
        m = PLACE_RE.match(place)
        num, seat = (m.group(1), m.group(2)) if m else (None, None)
        if not m:
            key, row = self.mapped(rel)
            if row:
                num, seat, proof = row
                text = task_gc.read(os.path.join(ROOT, proof)) or ''
                if not num or not (key in text or os.path.basename(key) in text):
                    return keep_of('判じられない: 対応の表の cmd か証しが確かめられない')
            else:
                m2 = CMD_RE.match(place)
                if not m2:
                    return keep_of('判じられない: 置き場の名から cmd が分からず、対応の表にも無い')
                num = m2.group(1)
        if (num, seat) not in self.cache:
            try:
                self.cache[(num, seat)] = self._judge(num, seat)
            except Exception as e:  # 読めぬ時は残す
                self.cache[(num, seat)] = keep_of('判じられない: 記録が読めない (%s)' % type(e).__name__)
        return self.cache[(num, seat)]

    def _rows_of(self, cmd, seat):
        return {t for (s, c, t) in self.latest if s == seat and c == cmd and t != '*'}

    def _none_bad(self, row):
        if row['outcome'] != 'none':
            return ''
        if not NONE_DELETABLE:
            return 'none (成果なし) は残す設定'
        if row['task'] != '*' and outcomes.none_with_patch(row['evidence']):
            return 'none だが報告が差の file を成果に挙げている'
        return ''

    def _judge(self, num, seat):
        cmd = 'cmd_' + num
        stars = [r for r in self.rows if r['cmd'] == cmd and r['task'] == '*']
        star = stars[-1] if stars else None
        if num in self.closed and outcomes.disagreement(stars):
            return keep_of('判じられない: 台帳の行が食い違う (- %s *: %s)' % (cmd, outcomes.disagreement(stars)),
                           cmd, '*', star['outcome'], star['evidence'])
        if num in self.closed and star and star['outcome'] != 'pending':
            later = [r['task'] for r in self.rows
                     if r['cmd'] == cmd and r['outcome'] == 'pending' and r['n'] > star['n']]
            if later:
                return keep_of('これから入れる: * の行の後に pending の行が在る (%s)' % later[0], cmd, later[0], 'pending')
            bad = outcomes.verify(star) or self._none_bad(star)
            if bad:
                return keep_of('判じられない: * の行の%s' % bad, cmd, '*', star['outcome'], star['evidence'])
            return dict(keep_of('閉じた cmd の * の行', cmd, '*', star['outcome'], star['evidence']), ok=True)
        if seat is None:
            return keep_of('判じられない: 席の名が無い置き場 (閉じた cmd の * の行が要る)', cmd)
        t = task_gc.task_of(seat)
        if t and (not t['status'] or (t['status'] != 'idle' and not (t['task_id'] and t['parent_cmd']))):
            return keep_of('判じられない: 席の task の file の欄が欠けている', cmd)
        mine = t['task_id'] if t and task_gc.cmd_num(t['parent_cmd']) == num else ''
        cut, body = 0, ''
        if t and t['status'] in task_gc.ACTIVE and (mine or not task_gc.cmd_num(t['parent_cmd'])):
            # 今の task の分は残し、前の task の分だけを見る。始まりの刻が読めぬ時は全部残す
            body = task_gc.read(os.path.join(ROOT, 'queue/tasks', seat + '.yaml')) or ''
            if re.search(r'^(?:  )?redo_of:', body, re.M):   # 欄が空や読めぬ字でも直し中と見る
                return keep_of('作業中: 直し中の task が前の版の写しを使う (%s)' % (t['redo_of'] or '欄が読めぬ'), cmd, mine or '-')
            cut = epoch_of(task_gc.field(body, 'timestamp')) if mine else 0
            if not cut:
                return keep_of('作業中: 席がこの cmd の task で動いている (始まりの刻が読めぬ)', cmd, mine or '-')
        elif mine and t['status'] not in ('done', 'done_with_caveat'):
            return keep_of('作業中: 席の task が done でない (%s)' % t['status'], cmd, mine)
        now_task = mine if cut else ''
        verdicts = self.verdicts
        if now_task:
            verdicts = (dict(verdicts[0], **{}), verdicts[1])
            verdicts[0][(seat, now_task)] = 'pass'
        skip = task_gc.gone_of(seat, self.verdicts)
        if seat == 'gunshi':
            why = task_gc.checking(num, self.verdicts)
            if why:
                return keep_of('点検が通っていない: 点検の途中かも知れない (%s)' % why, cmd)
            tasks = self._rows_of(cmd, seat) | ({mine} if mine else set())
        else:
            why = task_gc.waiting_qc(seat, num, verdicts)
            if why:
                return keep_of('点検が通っていない: %s' % why, cmd, why)
            done = task_gc.reports(seat, num)
            skip |= task_gc.redone(seat, done)
            tasks = set(done) | self._rows_of(cmd, seat) | ({mine} if mine else set())
        tasks.discard(now_task)
        if not tasks:
            return keep_of('判じられない: この席のこの cmd の (前の) task の記録が無い', cmd)
        used = []
        for tid in sorted(tasks):
            if (cmd, tid) in self.loose:
                return keep_of('これから入れる: 席の名の無い pending の行が在る (%s)' % tid, cmd, tid, 'pending')
            row = self.latest.get((seat, cmd, tid))
            if (seat, cmd, tid) in self.split:
                return keep_of('判じられない: 台帳の行が食い違う (%s %s %s: %s)' % (seat, cmd, tid, self.split[(seat, cmd, tid)]),
                               cmd, tid, row['outcome'], row['evidence'])
            if not row:
                if tid in skip:   # 後の版に替わった task で行が無い物は、後の task の行で見る
                    continue
                return keep_of('判じられない: 行き先の記録が無い (%s)' % tid, cmd, tid)
            if row['outcome'] == 'pending':
                return keep_of('これから入れる: pending (%s)' % tid, cmd, tid, 'pending', row['evidence'])
            bad = outcomes.verify(row) or self._none_bad(row)
            if bad:
                return keep_of('判じられない: %s (%s)' % (bad, tid), cmd, tid, row['outcome'], row['evidence'])
            used.append((tid, row))
        if not used:
            return keep_of('判じられない: 行き先の行が 1 つも無い', cmd)
        why = ('今の task より前の task が全部合格し、行き先が決まっている (写しは今の task より前の物)' if cut else
               '席のこの cmd の task が全部終わり、点検に合格し、行き先が決まっている')
        got = keep_of(why, cmd, ' '.join(t for t, _ in used), ' '.join(sorted({r['outcome'] for _, r in used})),
                      ' '.join(sorted({r['evidence'] for _, r in used})))
        return dict(got, ok=True, cut=cut, body=body)


def keep_list(path=None):
    """[(相対の路, 訳)]。file が無い・読めない時は None。"""
    text = task_gc.read(path or KEEP_FILE)
    if text is None:
        return None
    out = []
    for line in text.split('\n'):
        if not line.strip() or line.startswith('#'):
            continue
        path, _, why = line.partition('\t')
        path = os.path.normpath(path.strip())
        if path.startswith('.work/'):
            path = path[6:]
        out.append((path, why.strip() or '訳の記し無し'))
    return out


def git_reads(path, kind):
    """git が中を読める写しか ('' = 読める)。"""
    if kind == 'bare':
        return '判じられない: git が中を読めない写し (bare)'
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env['GIT_OPTIONAL_LOCKS'] = '0'
    try:
        r = subprocess.run(['git', '-C', path, '-c', 'core.fsmonitor=false', 'rev-parse', '--verify', '-q',
                            'HEAD^{tree}'], env=env, capture_output=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return '判じられない: git が中を読めない写し (時間切れ)'
    return '' if r.returncode == 0 else '判じられない: git が中を読めない写し (HEAD が無いか壊れた repo)'


def mark_of(path, rel, kind, keep, mapped=False):
    """記録でなく、写し自身の形と印で残す訳 (無ければ '')。"""
    if re.search(r'[\t\n\r]', rel):
        return '判じられない: 路に制御の字が在る'
    d = path
    while d != WORK and d.startswith(WORK + '/'):
        if os.path.lexists(os.path.join(d, '_keep')):
            return '残す印: _keep'
        d = os.path.dirname(d)
    for kept, why in keep or []:
        if under(rel, kept) or under(kept, rel):
            return 'image の元: 残す一覧に当たる (%s)' % why
    if '/' not in rel and not mapped:
        return '置き場が写し: 置き場自身が git の写し (直下の file が証拠)'
    if kind == 'gitlink':
        return '登録の無い worktree: .git が symlink'
    if kind == 'gitfile':
        return '登録の無い worktree: .git が file (本陣と製品の worktree の一覧に無い)'
    return git_reads(path, kind)


# ── 大きさ (割り当ての塊) ─────────────────────────────────────────────────────
def measure(path):
    """(1 つしか link の無い物の byte, {(dev,ino): (link の数, byte, この中の link の数)})"""
    own, shared = 0, {}
    try:
        own += os.lstat(path).st_blocks * 512
    except OSError:
        return 0, {}
    stack = [path]
    while stack:
        d = stack.pop()
        try:
            entries = list(os.scandir(d))
        except OSError:
            continue
        for e in entries:
            try:
                st = e.stat(follow_symlinks=False)
            except OSError:
                continue
            if e.is_dir(follow_symlinks=False):
                stack.append(e.path)
                own += st.st_blocks * 512
            elif st.st_nlink > 1:
                key = (st.st_dev, st.st_ino)
                old = shared.get(key, (st.st_nlink, st.st_blocks * 512, 0))
                shared[key] = (old[0], old[1], old[2] + 1)
            else:
                own += st.st_blocks * 512
    return own, shared


def alloc(size):
    own, shared = size
    return own + sum(v[1] for v in shared.values())


def freed(sizes):
    """まとめて消した時に空く byte。全部の link が消す物の中に在る物だけ、1 度数える。"""
    total, inodes = 0, {}
    for own, shared in sizes:
        total += own
        for key, (nlink, size, here) in shared.items():
            old = inodes.get(key, (nlink, size, 0))
            inodes[key] = (nlink, size, old[2] + here)
    return total + sum(size for nlink, size, here in inodes.values() if here >= nlink)


def occupied(sizes):
    """残る物が使う byte (分け合う中身は 1 度だけ)。"""
    total, inodes = 0, {}
    for own, shared in sizes:
        total += own
        for key, v in shared.items():
            inodes[key] = v[1]
    return total + sum(inodes.values())


# ── 証拠 ─────────────────────────────────────────────────────────────────────
def references():
    """記録が名指す、.work の中に今在る file か dir の路の集まり。拾いは task_gc.py の named() (呼びは task_gc.py refs)
    を正とする (どの記録をどう読むかは、そちらの決まり)。読めぬ時は例外 (何を指すか分からぬまま消さない)。"""
    return {os.path.join(WORK, rel) for rel in task_gc.named()}


def record_paths():
    for pat in task_gc.RECORDS:
        for path in glob.glob(os.path.join(glob.escape(ROOT), pat), recursive=True):
            yield path


def naming_lines(path, word):
    """path の行の内 word を含む物の {行の字の指紋: 数}。"""
    with open(path, encoding='utf-8', errors='replace') as f:
        text = f.read()
    if word not in text:
        return collections.Counter()
    return collections.Counter(hashlib.sha1(line.encode('utf-8')).hexdigest()[:16]
                               for line in text.split('\n') if word in line)


def write_named(path):
    """一覧を作る時の控え: 記録ごとの cmd を含む行 (名に cmd の在る置き場を言う行はこの内に在る)。名指しを拾う前に
    取る (後で増えた行を見落とさぬ)。読めぬ記録は控えに載せぬ (後でその記録が名を言えば増えたと読む)。"""
    files = {}
    for record in record_paths():
        try:
            if os.path.isfile(record):
                files[os.path.relpath(record, ROOT)] = naming_lines(record, 'cmd')
        except OSError:
            continue
    with open(path, 'w', encoding='utf-8') as f:
        json.dump({'files': files}, f)


def read_named(path):
    """write_named の控え。無い・壊れている時は None (呼び元は残す)。"""
    try:
        with open(path, encoding='utf-8') as f:
            got = json.load(f)
        if all(isinstance(v, dict) for v in got['files'].values()):
            return got
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        pass
    return None


def changed_at(path, st):
    """path (link はそれ自身と指す先) の、更新の刻と状態の刻のいちばん新しい物。mv や cp -p は更新の刻を保って
    中身を持ち込めるが、状態の刻は今になる。"""
    own = os.lstat(path)
    return max(st.st_mtime, st.st_ctime, own.st_mtime, own.st_ctime)


def still_there(rel):
    """控えに在るのに今回拾えなかった記録が、まだ在るか (確かめられぬのも真)。消えた・移した物は偽。"""
    try:
        os.lstat(os.path.join(ROOT, rel))
    except FileNotFoundError:
        return False
    except OSError:
        return True
    return True


def named_since(at, place, before):
    """一覧の後に、置き場の名を言う行が控え before より増えたかも知れぬか。読む記録は、控えに無い物 (更新の刻に依らぬ) と、
    控えに在って at より後に変わった物。行が減っただけ・名と関わりの無い行が足されただけなら偽。控えが無い・記録が
    読めぬか拾えぬ時は真。名に cmd の無い置き場は控えの行と比べられぬ (読む記録に言う行が在れば真)。
    控えと比べられる置き場は at の NAMED_SLACK 秒 前に変わった記録から見る。"""
    if before is None:
        return True
    if task_gc.check_records():                           # 一覧の後に読めなくなった dir (控えに 1 本も無い dir も)
        return True
    since = at - NAMED_SLACK if 'cmd' in place else at
    listed = set()
    for path in record_paths():
        rel = os.path.relpath(path, ROOT)
        listed.add(rel)
        try:
            st = os.stat(path)
        except FileNotFoundError:
            if os.path.islink(path):                      # 切れた link は何も名指さない
                continue
            return True                                   # 拾った直後に消えた: 移った先を今回は拾えぬ事が在る
        except OSError as e:
            if e.errno == errno.ELOOP:                    # 輪の link も切れた link と同じく何も名指さない
                continue
            return True
        try:
            if not stat.S_ISREG(st.st_mode):
                continue
            noted = before['files'].get(rel)
            if noted is not None and changed_at(path, st) < since:
                continue
            old = (noted or {}) if 'cmd' in place else {}
            if any(n > old.get(line, 0) for line, n in naming_lines(path, place).items()):
                return True
        except OSError:
            return True
    return any(still_there(rel) for rel in before['files'].keys() - listed)   # 読めなくなった dir の中の記録


def write_refs(path, refs):
    with open(path, 'wb') as f:
        f.write(b''.join(os.fsencode(r) + b'\0' for r in sorted(refs)))


def read_refs(path):
    """plan が 1 度だけ拾った名指し。file が無ければ例外 (何も消さぬ)。"""
    with open(path, 'rb') as f:
        return {os.fsdecode(r) for r in f.read().split(b'\0') if r}


def evidence_of(copy, refs):
    """写し copy の中の、移すべき証拠の file の列。移せない時は (None, 訳)。"""
    files, total = set(), 0
    real_copy = os.path.realpath(copy)
    for ref in refs:
        if ref == copy or not ref.startswith(copy + '/') or '/.git/' in ref + '/':
            continue
        if not (os.path.realpath(ref) + '/').startswith(real_copy + '/'):
            continue
        if os.path.islink(ref):                           # 写しの中を指す link は、指す先を移す
            ref = os.path.normpath(os.path.join(copy, os.path.relpath(os.path.realpath(ref), real_copy)))
            if ref == copy:
                continue
        if os.path.isfile(ref):
            files.add(ref)
        elif os.path.isdir(ref):
            found, size = [], 0
            for base, dirs, names in os.walk(ref):
                dirs[:] = [x for x in dirs if x != '.git']
                for n in names:
                    p = os.path.join(base, n)
                    if os.path.isfile(p) and not os.path.islink(p):
                        found.append(p)
                        size += os.lstat(p).st_size
                if size > EVIDENCE_DIR_MAX:
                    return None, '証拠: 記録が指す dir が大きく移せない'
            files.update(found)
    files = sorted(f for f in files if not CRED.search(os.path.basename(f)))
    for f in files:
        total += os.lstat(f).st_size
    if total > EVIDENCE_MAX:
        return None, '証拠: 記録が指す file が大きく移せない'
    return files, ''


def sha_of(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def move_evidence(rel, files, patches=()):
    """置き場の _evidence/ へ写し、sha256 を合わせる。失敗は例外 (呼び元は写しを残す)。
    置き場自身が写しの時は、置き場ごと消えるので .work/_evidence/<置き場>/ へ写す。"""
    place = rel.split('/')[0]
    root = os.path.join(WORK, place)
    if rel == place:
        dest_root, inside = os.path.join(WORK, '_evidence', place), os.path.join(WORK, '_evidence')
    else:
        dest_root, inside = os.path.join(root, '_evidence'), root
    index = []
    for src in files:
        name = os.path.relpath(src, root)
        dest = os.path.join(dest_root, name)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        if not under(os.path.realpath(os.path.dirname(dest)), inside) or os.path.islink(dest_root):
            raise OSError('_evidence の路が置き場の外へ出る')
        want = sha_of(src)
        if os.path.lexists(dest) and (os.path.islink(dest) or sha_of(dest) != want):
            dest = '%s.%s' % (dest, want[:12])
        if not os.path.isfile(dest) or os.path.islink(dest):
            tmp = dest + '.part'
            shutil.copyfile(src, tmp, follow_symlinks=False)
            os.replace(tmp, dest)
        if sha_of(dest) != want:
            raise OSError('写した証拠の sha256 が合わない')
        index.append('%s\t%s\n' % (want, os.path.relpath(dest, dest_root)))
    written = []
    for name, body in patches:
        where = os.path.join(dest_root, 'fix', os.path.relpath(os.path.join(WORK, rel), root).replace('/', '__'))
        os.makedirs(where, exist_ok=True)
        if not under(os.path.realpath(where), inside) or os.path.islink(dest_root):
            raise OSError('_evidence の路が置き場の外へ出る')
        want = hashlib.sha256(body).hexdigest()
        dest = os.path.join(where, name)
        if os.path.lexists(dest) and (os.path.islink(dest) or sha_of(dest) != want):
            dest = '%s.%s' % (dest, want[:12])
        with open(dest + '.part', 'wb') as f:
            f.write(body)
        os.replace(dest + '.part', dest)
        if sha_of(dest) != want:
            raise OSError('書いた patch の sha256 が合わない')
        written.append((name, dest))
        index.append('%s\t%s\n' % (want, os.path.relpath(dest, dest_root)))
    if index:
        os.makedirs(dest_root, exist_ok=True)
        with open(os.path.join(dest_root, 'index.tsv'), 'a', encoding='utf-8') as f:
            f.write(''.join(index))
    return written


# ── 門 ───────────────────────────────────────────────────────────────────────
def state_rows():
    out = []
    for line in (task_gc.read(STATE) or '').split('\n'):
        c = line.split('\t')
        if len(c) == 4 and c[2].isdigit() and c[3].isdigit():
            out.append((c[0], c[1], int(c[2]), int(c[3])))
    return out


def size_line(runs):
    samples = [r[3] for r in runs[1:]][-7:]
    return max(LINE_FLOOR, 3 * int(statistics.median(samples))) if samples else LINE_FLOOR


def read_list(path):
    """一覧の file → (一覧を作った刻, 消す予定の路の集まり)"""
    at, rels = 0, set()
    for line in (task_gc.read(path) or '').split('\n'):
        m = re.match(r'# finished_copies .*\blisted_at=([0-9]+(\.[0-9]+)?)', line)
        if m:
            at = float(m.group(1))
        c = line.split('\t')
        if len(c) == 8 and c[6] == '消す予定':
            rels.add(c[0])
    return at, rels


def parts_list():
    """部品つきの外しを許す写し (.work からの相対の路) の集まり。file が無いか読めねば空 (1 つも外さない)。"""
    return {line.split('\t')[0] for line in (task_gc.read(PARTS_FILE) or '').split('\n')
            if line and not line.startswith('#')}


def passes():
    """生きている合格の記し (新しい順) → (記しの sha, 一覧の刻, 路の集まり, form の集まり)。"""
    paths = glob.glob(os.path.join(ROOT, 'queue/reports/finished_copies_pass*.yaml'))
    for path in sorted(paths, key=os.path.getmtime, reverse=True):
        text = task_gc.read(path) or ''
        if task_gc.field(text, 'qa_decision') != 'pass' or task_gc.field(text, 'checked_by') != 'gunshi':
            continue
        mark = sha_of(path)
        lst = os.path.realpath(os.path.join(ROOT, task_gc.field(text, 'list')))
        if not under(lst, os.path.realpath(LOGDIR)) or not os.path.isfile(lst):
            continue
        if sha_of(lst) != task_gc.field(text, 'sha256'):
            continue
        at, rels = read_list(lst)
        if at:
            yield mark, at, rels, set(task_gc.field(text, 'form').replace(',', ' ').split())


def find_pass(used):
    """使っていない合格の記しのいちばん新しい物。無ければ None。"""
    return next((p for p in passes() if p[0] not in used), None)


def parts_passed(mark, rel):
    """一覧の頭の pass= の記しが、今も在って form: parts を持ち、その一覧に rel が消す予定で載るか。"""
    return any(p[0] == mark and PARTS_FORM in p[3] and rel in p[2] for p in passes())


# 初めて通る形: (形の名, 消してよい行の訳の字, 1 度消した記しの file, 記しの form に効くか, 要る記しの字)
# file が None の形は、初めてでなくても毎回その記しが要る
NEW_FORMS = (
    ('HEAD の無い写し', nohead.MARK, nohead.PASSED, lambda forms: not forms or 'nohead' in forms, 'form: の行の無い物'),
    ('bare の最小の形の写し', bare.MARK, bare.PASSED, lambda forms: bare.FORM in forms, 'form: bare の行の在る物'),
    ('部品つきの worktree', PARTS_MARK, None, lambda forms: PARTS_FORM in forms, 'form: parts の行の在る物'),
)


def new_forms(rows):
    """rows の内に在って、まだ 1 度も消した記しの無い形。"""
    return [f for f in NEW_FORMS
            if any(f[1] in r['reason'] for r in rows)
            and not (f[2] and os.path.isfile(os.path.join(LOGDIR, f[2])))]


def wanted(forms):
    return '・'.join('%sを消す%s。軍師の合格の記し (%s) が要る'
                    % (f[0], '形が初めて' if f[2] else '時は毎回', f[4]) for f in forms)


# ── plan / recheck / finish ──────────────────────────────────────────────────
COLS = ('verdict', 'rel', 'kind', 'repo', 'ref', 'cut', 'size', 'cmd', 'task', 'outcome', 'evidence', 'reason', 'files')


def main_heads():
    """(本陣と製品の repo の路の列, その repo の全ての ref と HEAD が指す sha の列)。
    ここから届く commit は .work の外に在るので、「写しの中にだけ在る」物に数えない。"""
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    repos, shas = [], []
    for repo in sorted(set(outcomes.repo_paths().values())):
        try:
            r = subprocess.run(['git', '-C', repo, 'for-each-ref', '--format=%(objectname)'],
                               env=env, capture_output=True, text=True, timeout=60)
            h = subprocess.run(['git', '-C', repo, 'rev-parse', '--verify', '-q', 'HEAD'],
                               env=env, capture_output=True, text=True, timeout=60)
        except (OSError, subprocess.TimeoutExpired):
            continue
        if r.returncode == 0:
            repos.append(repo)
            shas += r.stdout.split() + h.stdout.split()
    return repos, sorted(set(shas))


def unrestored(path, mains, patches):
    """書き出した物が、写しの作業の木に戻らぬ訳 (戻るなら '')。"""
    try:
        return fix.same_as_before(path, mains[0], CRED, patches, LOGDIR)
    except (fix.Unreadable, OSError) as e:
        return '照らしが終わらぬ (%s)' % type(e).__name__


def judge_copy(records, path, rel, kind, keep, refs, mains, deadline=None):
    """写し 1 つの判じ → (dict, 移す証拠の file の列, patch の列)。plan と消す直前の recheck が同じ物を通る。"""
    got = records.judge(rel)
    mapped = records.mapped(rel)[0] is not None
    why = mark_of(path, rel, kind, keep, mapped)
    headless = why == nohead.WHY and kind == 'clone'     # HEAD の無い写しは nohead が中身で判じる
    minimal = why == bare.WHY and kind == 'bare' and bare.candidate(rel)   # bare は bare が形で判じる
    if headless or minimal:
        why = ''
    if not why and got['ok'] and got['cut']:
        names = [rel.split('/')[0], os.path.basename(path)]
        if any(n in got['body'] for n in names):
            why = '作業中: 今の task の本文に置き場か写しの名が出る'
    if why:
        return dict(got, ok=False, reason=why), [], []
    if not got['ok']:
        return got, [], []
    if deadline is not None and time.time() >= deadline:
        return dict(got, ok=False, reason='時間切れ: 次の回で見る'), [], []
    files, why = evidence_of(path, refs())
    if files is None:
        return dict(got, ok=False, reason=why), [], []
    try:
        if headless:
            more, patches = nohead.judge(path, mains[0], CRED, LOGDIR)
            files = sorted(set(files) | set(more))
            return dict(got, reason='%s。%s (commit も ref も無い)。本陣に無い file %d 本と一覧を _evidence/ へ移してから消す'
                        % (got['reason'], nohead.MARK, len(more))), files, patches
        if minimal:
            own = bare.judge(path)
            shape = ('固有の物は無い: 全部の object が本陣か登録の製品の ref と HEAD から届く' if own is None
                     else '作者は全部試験の形・commit %d・中身 %d byte' % own)
            return dict(got, reason='%s。%s (%s)。書き出さずに消す' % (got['reason'], bare.MARK, shape)), files, []
        patches = fix.local_fixes(path, mains[0], mains[1], CRED, LOGDIR)
    except fix.Unreadable as e:
        if minimal:
            return dict(got, ok=False, reason='判じられない: %sでない: %s: %s' % (bare.MARK, e, bare.WHY.split(': ', 1)[1])), [], []
        if headless:
            return dict(got, ok=False, reason='判じられない: %s: %s: %s' % (nohead.MARK, e, nohead.WHY.split(': ', 1)[1])), [], []
        return dict(got, ok=False, reason='判じられない: 直しの案を見切れない: %s' % e), [], []
    except OSError as e:
        return dict(got, ok=False, reason='判じられない: 直しの案を見切れない: %s' % type(e).__name__), [], []
    forced = parted = False
    if kind == 'worktree':
        refusal, forced = fix.worktree_refusal(path)
        # 部品の訳の 2 つは、名指しの一覧に在る写しだけ、部品を照らし直して通す (強制の外しになる)
        if refusal in (fix.PART_FILLED, fix.UNREADABLE) and rel in parts_list():
            try:
                refusal = fix.part_refusal(path, mains[0], CRED, LOGDIR)
            except (fix.Unreadable, OSError) as e:
                refusal = '部品を照らせぬ (%s)' % type(e).__name__
            parted = forced = not refusal
        if refusal:
            return dict(got, ok=False, reason='git が worktree の外しを断る形: %s' % refusal), [], []
        if forced:
            why = unrestored(path, mains, patches)
            if why:
                return dict(got, ok=False, reason='git が worktree の外しを断る: 変更を移して照らせぬ: %s' % why), [], []
    diffs = [b for n, b in patches if n.endswith('.patch')]
    moved = ['直しの案の patch %d 件 %d KB' % (len(diffs), sum(len(b) for b in diffs) // 1024 + 1)] if diffs else []
    if any(n == fix.LIST_NAME for n, _ in patches):
        moved.append('移さない物の一覧 1 枚')
    if moved:
        got = dict(got, reason='%s。%s を _evidence/ へ移してから消す' % (got['reason'], 'と'.join(moved)))
    if parted:
        got = dict(got, reason='%s。%s (名指しの一覧に在る)' % (got['reason'], PARTS_MARK))
    if forced:
        got = dict(got, reason='%s。変更を移してから外す' % got['reason'])
    return got, files, patches


def file_clock(where):
    """今の刻を、file の更新の刻を付ける時計で読む。time.time() は細かい刻で、kernel が file に付ける粗い刻より
    数ミリ秒 先に進むため、比べると直後に書いた記録が「前」に見える。µs に切り下げて 1 引く (同じ刻みは「後」の側)。"""
    with tempfile.TemporaryFile(dir=where) as f:
        ns = os.fstat(f.fileno()).st_mtime_ns
    return (ns // 1000 - 1) / 1e6


def plan(o):
    os.makedirs(LOGDIR, exist_ok=True)
    listed_at = file_clock(LOGDIR)   # 秒の端数まで (同じ秒の前に変わった物を「後」と読まぬ)
    fake = os.environ.get('WORK_GC_NOW', '')                 # work_gc.sh の 24 時間の見の「今」(試験用)
    now = int(fake) if fake.isdigit() else int(listed_at)
    spent = {}

    def lap(name, since):
        spent[name] = spent.get(name, 0.0) + time.time() - since
        return time.time()

    t = time.time()
    # 別の残す一覧と対応の表を読ませるのは見るだけの走りだけ (消す走りは config の物)
    records = Records(o.closed, o.ledger, None if o.apply else os.environ.get('FINISHED_COPIES_PLACES'))
    keep = keep_list(None if o.apply else os.environ.get('FINISHED_COPIES_KEEP'))
    worktrees = registered_worktrees()
    mains = main_heads()
    copies = find_copies()
    if o.apply:
        write_named(o.out + '.named')
    try:
        found = references()
    except OSError as e:                                  # 失敗の知らせが読む。何も消さずに止まる
        with open(o.tsv or os.devnull, 'a', encoding='utf-8') as f:
            f.write(''.join('# unread\t%s\n' % plain(p) for p in getattr(e, 'paths', [str(e.filename)])))
        raise
    t = lap('拾う', t)
    rows, sizes = [], {}
    deadline = time.time() + PLAN_BUDGET

    def one(item):
        path, kind = item
        rel = rel_of(path)
        repo = worktrees.get(os.path.realpath(path), '-')
        if kind == 'gitfile' and repo != '-':
            kind = 'worktree'
        got, files, patches = judge_copy(records, path, rel, kind, keep, lambda: found, mains, deadline)
        return rel, repo, kind, got, files, patches, measure(path)

    with concurrent.futures.ThreadPoolExecutor(WORKERS) as pool:
        results = list(pool.map(one, copies))
    t = lap('判じと大きさ', t)
    for rel, repo, kind, got, files, patches, size in results:
        sizes[rel] = size
        ref = now - QUIET
        if got['cut']:
            ref = min(ref, int(got['cut']))
        rows.append({'verdict': 'ok' if got['ok'] else 'keep', 'rel': rel, 'kind': kind, 'repo': repo, 'ref': ref,
                     'cut': 1 if got['cut'] else 0, 'size': freed([size]), 'cmd': got['cmd'], 'task': got['task'], 'outcome': got['outcome'],
                     'evidence': got['evidence'], 'reason': got['reason'], 'files': len(files) + len(patches)})
    secs = '写し %d 個・' % len(copies) + '・'.join('%s %d 秒' % (k, v) for k, v in spent.items())
    mode, why, mark = 'list', '見るだけの走り', '-'
    if o.apply:
        if flag() != 'on':
            why = '旗 features.finished_copies が on でない'
        elif keep is None:
            why = '残す一覧 config/finished_copies_keep.tsv が無い'
        else:
            mode, why = 'apply', ''
            runs = [r for r in state_rows() if r[2] > 0]
            ok_rows = [r for r in rows if r['verdict'] == 'ok']
            total = freed(sizes[r['rel']] for r in ok_rows)
            line = size_line(runs)
            first = len(runs) < GATE_RUNS
            # この形が初めて通る一覧は、回と量に依らず軍師の合格を通す
            fresh = new_forms(ok_rows)
            if ok_rows and (first or fresh or total > line):    # fresh は部品つきの行が在れば毎回
                got = find_pass({r[1] for r in state_rows()})
                if not got:
                    mode = 'list'
                    why = (wanted(fresh) if fresh and not first else
                           '軍師の合格の記しが無い (初めの %d 回・済 %d 回)%s'
                           % (GATE_RUNS, len(runs), '。' + wanted(fresh) if fresh else '') if first else
                           '1 回の量が線を超えた (%.2f GB > %.2f GB)。軍師の合格の記しが要る' % (total / GIB, line / GIB))
                else:
                    mark, at, approved, forms = got
                    short = [f for f in fresh if not f[3](forms)]     # 記しの form が効かぬ初めての形
                    held = {r['rel'] for r in ok_rows if any(f[1] in r['reason'] for f in short)}
                    if held and not any(r['rel'] in approved and r['rel'] not in held for r in ok_rows):
                        # 消す物が無い走りは記しを使わぬので、黙って止まらぬように一覧だけの走りにする
                        mode, why, mark = 'list', wanted(short), '-'
                    else:
                        for r in ok_rows:
                            if r['rel'] not in approved:
                                r['verdict'], r['reason'] = 'keep', '合格の一覧に無い: 次の一覧で点検を受ける'
                            elif r['rel'] in held:
                                r['verdict'], r['reason'] = 'keep', '合格の記しがこの形に効かぬ: ' + r['reason']
                            r['ref'] = min(r['ref'], at)
    vfs = os.statvfs(WORK)
    with open(o.out, 'w', encoding='utf-8', errors='surrogateescape') as f:
        f.write('# mode=%s\n# why=%s\n# pass=%s\n# listed_at=%.6f\n# df_used=%d\n# closed=%s\n# secs=%s\n' % (
            mode, why, mark, listed_at, (vfs.f_blocks - vfs.f_bfree) * vfs.f_frsize, o.closed, secs))
        for r in rows:
            f.write('\t'.join(clean_text(r[k]) if k not in ('rel', 'repo') else r[k] for k in COLS) + '\n')
    write_refs(o.out + '.refs', found)
    with open(o.out + '.sizes', 'w', encoding='utf-8', errors='surrogateescape') as f:
        for rel, (own, shared) in sizes.items():
            f.write('%s\t-\t%d\t0\t0\n' % (rel, own))
            for (dev, ino), (nlink, size, here) in shared.items():
                f.write('%s\t%d:%d\t%d\t%d\t%d\n' % (rel, dev, ino, size, nlink, here))
    print(mode)
    return 0


def read_plan(path):
    head, rows = {}, []
    with open(path, encoding='utf-8', errors='surrogateescape') as f:
        for line in f.read().split('\n'):
            if line.startswith('# '):
                k, _, v = line[2:].partition('=')
                head[k] = v
                continue
            c = line.split('\t')
            if len(c) == len(COLS):
                rows.append(dict(zip(COLS, c)))
    return head, rows


def read_sizes(path):
    out = {}
    with open(path, encoding='utf-8', errors='surrogateescape') as f:
        for line in f.read().split('\n'):
            c = line.split('\t')
            if len(c) != 5:
                continue
            own, shared = out.get(c[0], (0, {}))
            if c[1] == '-':
                own = int(c[2])
            else:
                shared[c[1]] = (int(c[3]), int(c[2]), int(c[4]))
            out[c[0]] = (own, shared)
    return out


def recheck(o):
    """置き場 1 つ分を、消す直前に判じ直す。消してよい路を NUL 区切りで出す。"""
    head, rows = read_plan(o.plan)
    if head.get('mode') != 'apply' or flag() != 'on' or keep_list() is None:
        return 0
    records = Records(o.closed, o.ledger)
    keep = keep_list()
    mains = main_heads()
    # 名指しの拾いは重い (本物の記録で 1 回 20 秒ほど) ので、plan が拾った物を使う (1 走りに 1 度)
    found = read_refs(o.plan + '.refs')

    def one(r):
        path = os.path.join(WORK, r['rel'])
        if not os.path.isdir(path) or os.path.islink(path):
            return r, None
        return r, judge_copy(records, path, r['rel'], r['kind'], keep, lambda: found, mains)

    if named_since(float(head.get('listed_at') or 0), o.place, read_named(o.plan + '.named')):
        sys.stderr.write('%s: 一覧の後に書かれた記録が置き場を名指す (次の回で見る)\n' % o.place)
        return 0

    mine = [r for r in rows if r['verdict'] == 'ok' and r['rel'].split('/')[0] == o.place]
    with concurrent.futures.ThreadPoolExecutor(WORKERS) as pool:
        results = list(pool.map(one, mine))
    for r, judged in results:
        if judged is None:
            continue
        got, files, patches = judged
        why = '' if got['ok'] else got['reason']
        if not why:
            try:
                move_evidence(r['rel'], files, patches)
            except OSError as e:
                why = '証拠: 移せない (%s)' % type(e).__name__
        if why:
            sys.stderr.write('%s: %s\n' % (r['rel'], why))
            continue
        sys.stdout.buffer.write(os.fsencode(r['rel']) + b'\0')
    return 0


def snapshot(path):
    """写しとその git の dir の全部の形と刻 (中身は開かぬ)。前後で 1 つでも違えば、間に何かが変わった。"""
    with open(os.path.join(path, '.git'), encoding='utf-8', errors='surrogateescape') as f:
        gitdir = os.path.join(path, f.read().split('\n')[0].partition('gitdir: ')[2])

    def unreadable(error):
        raise error

    out = []
    for top in (path, os.path.normpath(gitdir)):
        for base, dirs, files in os.walk(top, onerror=unreadable):
            for p in [base] + [os.path.join(base, n) for n in files + [d for d in dirs
                                                                      if os.path.islink(os.path.join(base, d))]]:
                st = os.lstat(p)
                out.append((p, st.st_mode, st.st_size, st.st_mtime_ns, st.st_ctime_ns, st.st_ino))
    return sorted(out)


def force_remove(o):
    """変更が在って git が外しを断った worktree 1 つを、書き出して照らした後に限り外す。
    git の強制の外しを打つのは、この関数の 1 か所だけ (殿の決め 2026-12-28・factory288 の 3)。
    出すのは 1 行: ok<TAB>書き出しの路 | keep<TAB>訳 | fail<TAB>訳。"""
    def say(verdict, text):
        print('%s\t%s' % (verdict, clean_text(text)))
        return 0

    head, rows = read_plan(o.plan)
    removing = head.get('mode') == 'apply' and flag() == 'on' and keep_list() is not None
    if not removing or os.path.dirname(os.path.realpath(o.plan)) != os.path.realpath(LOGDIR):
        return say('keep', '消す走りの一覧でない')
    row = next((r for r in rows if r['rel'] == o.rel and r['verdict'] == 'ok' and r['kind'] == 'worktree'), None)
    if row is None:
        return say('keep', '一覧の消す予定の worktree に無い')
    path = os.path.join(os.path.realpath(WORK), o.rel)
    before = registered_worktrees()
    if os.path.realpath(path) != path or not under(path, os.path.realpath(WORK)) or before.get(path) != row['repo']:
        return say('keep', '.work の下の、登録の在る worktree の路でない')
    place = o.rel.split('/')[0]
    if named_since(float(head.get('listed_at') or 0), place, read_named(o.plan + '.named')):
        return say('keep', '一覧の後に書かれた記録が置き場を名指す')
    try:
        first = snapshot(path)
        records = Records(o.closed, o.ledger)
        found = read_refs(o.plan + '.refs')
        mains = main_heads()
        got, files, patches = judge_copy(records, os.path.join(WORK, o.rel), o.rel, 'worktree', keep_list(),
                                         lambda: found, mains)
        if not got['ok']:
            return say('keep', got['reason'])
        if PARTS_MARK in got['reason'] and not parts_passed(head.get('pass'), o.rel):
            return say('keep', '部品つきの worktree の合格の記し (form: parts) が無い')
        written = move_evidence(o.rel, files, patches)
        stored = []
        for name, dest in written:
            with open(dest, 'rb') as f:
                stored.append((name, f.read()))
        if stored != list(patches):
            return say('keep', '移した先の中身が書き出しと違う')
        why = unrestored(path, mains, stored)              # 移した先の中身で照らし直す
        if why:
            return say('keep', '変更を移して照らせぬ: %s' % why)
        if snapshot(path) != first:
            return say('keep', '照らしの間に写しが変わった')
    except OSError as e:
        return say('keep', '照らしか移しが通らぬ (%s)' % type(e).__name__)
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    argv = ['git', '-C', row['repo'], '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false',
            'worktree', 'remove', '--force', '--', path]
    r = subprocess.run(argv, env=env, capture_output=True, text=True, errors='replace', timeout=600)
    after = registered_worktrees()
    if r.returncode != 0:
        return say('keep', 'git が強制の外しを断った: %s' % (r.stderr.strip().split('\n')[0]))
    if os.path.lexists(path) or path in after or set(before) - {path} - set(after):
        return say('fail', '外した後の形がおかしい (dir か登録が残るか、ほかの worktree の登録が消えた)')
    where = os.path.relpath(os.path.dirname(written[0][1]), ROOT) if written else '(書き出す物なし)'
    return say('ok', where)


def send(text):
    cmd = os.environ.get('FINISHED_COPIES_SEND')
    argv = shlex.split(cmd) + [text] if cmd else [
        'bash', os.path.join(ROOT, 'scripts/inbox_write.sh'), 'karo', text, 'info', 'finished_copies']
    try:
        return subprocess.run(argv, cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                              timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def tell_lord(kind, text):
    """殿へ ntfy。同じ訳は 1 日 1 度。送れなかった日は印を残さず、次にまた送る。"""
    mark = os.path.join(LOGDIR, 'told_%s' % kind)
    today = datetime.date.today().isoformat()
    if (task_gc.read(mark) or '').strip() == today:
        return
    if kind == 'stale' and not notice_cap.may(mark, 'lord', 'finished_copies_stale', today, time.strftime('%H:%M')):
        return
    cmd = os.environ.get('FINISHED_COPIES_NTFY')
    argv = shlex.split(cmd) + [text] if cmd else ['bash', os.path.join(ROOT, 'scripts/ntfy.sh'), text]
    try:
        ok = subprocess.run(argv, cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            timeout=45).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        ok = False
    if ok:
        notice_cap.sent(mark, 'lord', 'finished_copies_%s' % kind, today)
        os.makedirs(LOGDIR, exist_ok=True)
        with open(mark, 'w', encoding='utf-8') as f:
            f.write(today + '\n')


def plain(path):
    """知らせと tsv に載せる路: 本陣の下は相対に。改行・引用符・$ などは ? にする (文と行が壊れぬ)。"""
    path = path.replace(os.path.realpath(ROOT) + '/', '')
    return ''.join(c if c.isprintable() and c not in '\'"`\\$' else '?' for c in path)[:160]


def tell_unread(head, tsv):
    """tsv に読めぬ路が在れば、家老へ 1 通 (同じ路の組は 1 日 1 度)。路が無ければ False。"""
    lines = (task_gc.read(tsv) or '').split('\n')
    paths = sorted({plain(x.split('\t', 1)[1]) for x in lines if x.startswith('# unread\t')})
    if not paths:
        return False
    mark = os.path.join(LOGDIR, 'told_unread')
    key = '%s %s' % (datetime.date.today().isoformat(), '|'.join(paths))
    if (task_gc.read(mark) or '').rstrip('\n') == key:
        return True
    more = ' (ほか %d)' % (len(paths) - 3) if len(paths) > 3 else ''
    if send('%s読めなかった路: %s%s。何も消していない。' % (head, '、'.join(paths[:3]), more)):
        os.makedirs(LOGDIR, exist_ok=True)
        with open(mark, 'w', encoding='utf-8') as f:
            f.write(key + '\n')
    return True


def failed_verb(o):
    text = '終わった作業の写しの片づけが失敗した。記録は logs/finished_copies/ と %s' % (o.tsv or 'logs/work_gc/')
    if not tell_unread(text + '。', o.tsv):
        send(text)
    tell_lord('failed', '終わった作業の写しの片づけが失敗しました。消し残しが在ります。記録は logs/finished_copies/ に在り、家老にも知らせました。')
    return 0


def stale(o):
    if flag() == 'off':
        return 0
    os.makedirs(LOGDIR, exist_ok=True)
    last = os.path.join(LOGDIR, 'last_ok')
    if not os.path.isfile(last):
        # 旗を入れてから 1 度も走っていない時は、初めて見た刻から数える
        with open(last, 'w', encoding='utf-8') as f:
            f.write('%d\n' % time.time())
        return 0
    try:
        at = int((task_gc.read(last) or '').strip())
    except ValueError:
        at = 0
    if time.time() - at > STALE_SEC:
        tell_lord('stale', '終わった作業の写しの片づけが、26 時間より長く走り終えていません。写しが溜まり続けます。'
                           '記録は logs/schedule_daily/schedule_daily.log です。')
    return 0


def finish(o):
    head, rows = read_plan(o.plan)
    sizes = read_sizes(o.plan + '.sizes')
    did = {}
    base = os.path.realpath(WORK) + '/'
    for line in (task_gc.read(o.tsv) or '').split('\n'):
        c = line.split('\t')
        if len(c) == 4 and c[0].startswith(base):
            did[c[0][len(base):]] = (c[2], c[3])
    listed_at = float(head.get('listed_at') or 0)
    mode = head.get('mode', 'list')
    out_rows, gone, plan_del, kept, groups, failed = [], [], [], [], {}, 0
    for r in rows:
        rel = r['rel']
        size = sizes.get(rel, (0, {}))
        action, reason = '残した', r['reason']
        if r['verdict'] == 'ok':
            action, reason = did.get(rel, ('残した', '見直しの記録が無い'))
            action = action.replace('残した(内)', '残した')
            if action in ('消す予定', '消した'):
                # なぜ消してよいか (点検する人が 1 件ずつ読む)。強制で外した物は、その記しも同じ行に残す
                reason = r['reason'] + ('。' + reason if '(force)' in reason else '')
        if action == '消した':
            gone.append(size)
        elif action == '消す予定':
            plan_del.append(size)
        else:
            if action == '失敗':
                failed += 1
            kept.append(size)
            key = reason.split(':')[0].split('(')[0].strip()
            groups.setdefault(key, []).append(size)
        out_rows.append((rel, r['cmd'], r['task'], r['outcome'], r['evidence'], str(alloc(size)), action, reason))
    stamp = datetime.datetime.now().strftime('%Y%m%d_%H%M%S')
    path = os.path.join(LOGDIR, stamp + '.tsv')
    if os.path.exists(path):
        path = os.path.join(LOGDIR, '%s_%d.tsv' % (stamp, os.getpid()))
    vfs = os.statvfs(WORK)
    after = (vfs.f_blocks - vfs.f_bfree) * vfs.f_frsize
    summary = ['消した %d 個 %.2f GB' % (len(gone), freed(gone) / GIB),
               '消す予定 %d 個 %.2f GB' % (len(plan_del), freed(plan_del) / GIB),
               '残した %d 個 %.2f GB' % (len(kept), occupied(kept) / GIB)]
    summary += ['  残した訳 %s: %d 個 %.2f GB' % (k, len(v), occupied(v) / GIB) for k, v in sorted(groups.items())]
    unknown = groups.get('判じられない', [])
    summary.append('判じられない %d 個 %.2f GB' % (len(unknown), occupied(unknown) / GIB))
    summary.append('df の使用 前 %.2f GB・後 %.2f GB' % (int(head.get('df_used') or 0) / GIB, after / GIB))
    why = head.get('why', '-')
    summary.append('時間の内訳 %s' % head.get('secs', '-'))
    bad_git = [r for r in rows if 'git が中を読めない' in r['reason']]
    for kind in sorted({r['reason'].split('(')[-1].rstrip(')') for r in bad_git}):
        hit = [sizes.get(r['rel'], (0, {})) for r in bad_git if r['reason'].endswith('(%s)' % kind)]
        summary.append('git が中を読めない (%s) %d 個 %.2f GB' % (kind, len(hit), occupied(hit) / GIB))
    with open(path, 'w', encoding='utf-8', errors='surrogateescape') as f:
        f.write('# finished_copies mode=%s listed_at=%.6f at=%s why=%s\n' % (
            mode, listed_at, datetime.datetime.now().astimezone().isoformat(timespec='seconds'), why))
        f.write('路\tcmd\ttask\t行き先\t証し\t実の大きさ(byte)\tした事\t訳\n')
        for row in out_rows:
            f.write('\t'.join(row) + '\n')
        for line in summary:
            f.write('# %s\n' % line.strip())
    print('finished_copies: ' + path)
    for line in summary:
        print(line)
    rel_log = os.path.relpath(path, ROOT)
    if not o.look:                                        # 借り手を数え切れぬ走りは成功で終わるので、ここで知らせる
        tell_unread('終わった作業の写しの片づけは、借り手を数え切れず写しを全部残した。', o.tsv)
    if mode == 'apply':
        with open(STATE, 'a', encoding='utf-8') as f:
            f.write('%s\t%s\t%d\t%d\n' % (stamp, head.get('pass', '-') if gone else '-', len(gone), freed(gone)))
        # この形の行は、記しが無い間は合格の一覧でしか消えない。初めの 1 回の記録を残す
        for _, word, name, _, _ in NEW_FORMS:
            if not name:
                continue
            passed = os.path.join(LOGDIR, name)
            if not os.path.isfile(passed) and any(row[6] == '消した' and word in row[7] for row in out_rows):
                with open(passed, 'w', encoding='utf-8') as f:
                    f.write('%s\t%s\n' % (stamp, head.get('pass', '-')))
    if not failed and os.environ.get('FINISHED_COPIES_DAILY') == '1':
        with open(os.path.join(LOGDIR, 'last_ok'), 'w', encoding='utf-8') as f:
            f.write('%d\n' % time.time())
    if not failed and mode == 'list' and plan_del and flag() == 'on' and not o.look:   # 見るだけの走りは知らせぬ
        send('終わった写しの片づけは一覧だけで止まった (%s)。消す予定 %d 個 %.2f GB。軍師に点検を頼め。一覧 %s sha256 %s'
             % (why, len(plan_del), freed(plan_del) / GIB, rel_log, sha_of(path)))
    for p in (o.plan, o.plan + '.sizes', o.plan + '.refs', o.plan + '.named'):
        try:
            os.unlink(p)
        except OSError:
            pass
    return 1 if failed else 0


def lists(o):
    for path in sorted(glob.glob(os.path.join(LOGDIR, '*.tsv'))):
        at, rels = read_list(path)
        if at and rels:
            print('%s\t%d\t%s' % (os.path.relpath(path, ROOT), len(rels), sha_of(path)))
    return 0


def main(argv):
    ap = argparse.ArgumentParser(prog='finished_copies.py')
    sub = ap.add_subparsers(dest='verb', required=True)
    p = sub.add_parser('plan')
    p.add_argument('--out', required=True)
    p.add_argument('--closed', default='')
    p.add_argument('--ledger')
    p.add_argument('--tsv')
    p.add_argument('--apply', action='store_true')
    r = sub.add_parser('recheck')
    r.add_argument('--plan', required=True)
    r.add_argument('--place', required=True)
    r.add_argument('--closed', default='')
    r.add_argument('--ledger')
    f = sub.add_parser('finish')
    f.add_argument('--plan', required=True)
    f.add_argument('--tsv', required=True)
    f.add_argument('--look', action='store_true')
    g = sub.add_parser('force-remove')
    g.add_argument('--plan', required=True)
    g.add_argument('--rel', required=True)
    g.add_argument('--closed', default='')
    g.add_argument('--ledger')
    sub.add_parser('lists')
    sub.add_parser('stale')
    x = sub.add_parser('failed')
    x.add_argument('--tsv')
    sub.add_parser('flag')
    o = ap.parse_args(argv)
    if o.verb == 'flag':
        print(flag())
        return 0
    return {'plan': plan, 'recheck': recheck, 'finish': finish, 'lists': lists, 'stale': stale,
            'failed': failed_verb, 'force-remove': force_remove}[o.verb](o)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
