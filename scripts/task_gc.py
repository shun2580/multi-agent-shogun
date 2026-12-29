#!/usr/bin/env python3
"""task_gc.py — 作業 1 件ごとの片づけ (cmd_541)。

打ち方:
  python3 -I scripts/task_gc.py tick    (schedule-daily が 10 分に 1 度。軍師の PASS の報告がきっかけ)
  python3 -I scripts/task_gc.py waiting <席> <cmd の番号>
          (読むだけの問い。日の片づけ work_gc.sh --daily が呼ぶ。0 = 点検が通っていない物が在る (名を 1 行出す)・1 = 無い・
           2 = 使い方の誤り・3 = 読めない (呼び元は残す)。旗に依らない)

消す範囲は引数で渡せない。消してよい置き場は queue/tasks と足軽・軍師の報告から決める。
消してよい物の判じは scripts/work_gc.sh --place が持つ (ここには書かない)。このscriptは何も消さない。

いつ消すか (置き場 .work/cmd<番号>_<席>[_…]):
  tick  … 前に見た刻より新しい gunshi_report*.yaml の qa_decision が pass の時、その足軽のその cmd の置き場。
          初めての走りは直近 24 時間の報告だけを見る。軍師の置き場は触れない (日の片づけが拾う)。
          見送った置き場は logs/task_gc/pending.tsv に控え、tick のたびに同じ条件でもう 1 度見る (下)。
日の片づけは work_gc.sh --daily の 1 つで、この script は持たない。
席のその cmd の task が assigned / in_progress の間は触れない。
足軽の置き場は、その席のその cmd の報告 (と今の task) に、軍師の一番新しい判じが pass でない物が 1 つでも在れば残す。
外すのは、後の task の redo_of、軍師の報告の supersedes: [<task_id>]、qc: none の task の 3 つだけ。
判じは席と task の組で引く (同じ task_id を 2 つの席が持つ事が在る)。supersedes は、その番号の報告か今の task を持つ席が
1 つならその席、2 つ以上ならその報告の ashigaru_worker_id に在る 1 席の物とし、決まらねば誰の物も外さぬ。合格の報告に席と
task が 2 つ以上ずつ在る時は総当たりにせず、挙げた席の中でその番号を持つのが 1 席だけの組を合格にする (他は点検待ち)。
qc: none は今の task の字で読み、席が次の task へ移った後の分は tick が控える (logs/task_gc/qc_none.tsv: 席・task_id・
移った時の報告の刻)。控えは、判じが 1 つも無く、その後に報告が書き直されていない物だけに効く。同じ task_id が
qc: none なしで配り直されれば捨てる。控える tick より先に次の task を配れば控えは残らない (置き場は残る側)。
見送りの控え logs/task_gc/pending.tsv (1 行 = 置き場 1 つ。欄は tab で 8 つ: 席・cmd の番号・置き場の名・合格した task_id・
訳・訳を記録に書いた日・次に work_gc を呼んでよい刻・打ち切られた回数)。控える訳は、席の task が動いている・点検の通っていない物が在る・
他の work_gc が錠を持つ・work_gc が TASK_GC_TIMEOUT で打ち切られた・work_gc がその置き場を一時の訳 (TRANSIENT) で丸ごと残した。見直しの条件は合格の時と同じに全部
見直し、合格の報告が今も pass でなければ呼ばない。動いている task の本文に名が出る置き場は work_gc を呼ばずに残す。
work_gc まで行って残った物は 1 時間空けて呼ぶ (呼ぶたびに記録の tsv が 1 つ増えるため)。置き場が無い・_keep が在る・
work_gc が見終えた (消した・消す物が無い・失敗した) 行は控えから外す。控えが読めぬか 1 行でも形が合わぬ時は、控えは
読まず書かず、今までどおり (見直さない・錠の時だけ次の tick が同じ報告を読み直す)。
控えの file が無い初めの 1 度は、直近 24 時間の PASS の報告から控えを作る (前の作りが見送った分を拾う)。
見送りの記録は、訳が変わった時と 1 日に 1 度だけ書く。
打ち切りは間を空けず次の tick で呼ぶ。同じ置き場が CUT_MAX 回目に打ち切られた時は、家老へ 1 行送り、控えは訳を残したまま
見直しでは呼ばない (新しい合格の報告が出た時は今までどおり呼ぶ。便りは増やさない)。

task_id の末の数は読まぬ (541r2 と 541r9 が別の仕事の事が在る)。redo_of も supersedes も書き忘れれば、前の物は残る側に倒れる。
waiting の軍師の席は、その cmd の判じの無い報告が 24 時間の内に書かれていれば待ちと見る (軍師が点検の途中と見る)。
点検の要らぬ物 (supersedes・redo_of・qc: none の今の task と控え) は、足軽の席と同じに外す。

記録が名指すが、もう要らない路は config/released_refs.tsv に人が足す (refs と named だけが読む)。欄は tab で 5 つ:
路 (.work/…)・決めた日 (YYYY-MM-DD)・決めた者・訳・証拠の移し先 (repo の root からの路。複数は , で並べる)。
次の全部を満たす行だけが効く。効かぬ行は訳を記録に出し、名指しは残る: 欄が 5 つとも在る / 路が .work/ の下で
"..・星印・?・角括弧・波括弧" が無く、置き場そのものや .work の直下でない / 日が読める / 移し先がみな、repo の中の
空でない file で、表に挙げた路の下でも、片づけが消す dir (tmp・部品の dir) の下でも、git の写しの中でもない。
外すのは書いた路そのものへの名指しだけ (その下の物を記録が名指せば、その物は残る)。表が無い・読めぬ時は全部効く。

旗 config/settings.yaml の features.task_gc = off | dry-run | on (欄が無い・空・未知の値は off)。
on でも scripts/kept_copies.py (残した物の台帳) が無ければ消さない。
記録 logs/task_gc/<日>.log。失敗は dashboard.md に 1 行 (次の走りが全部通れば消える)。
何があっても終了コード 0 (引数の誤りだけ 2)。

軍師の PASS を読んだ走りは、その後に scripts/docker_gc.py を 1 回呼ぶ (作業で作った Docker の物の片づけ。旗と錠と
消す条件はその script が持ち、合否の読みはこの script の物を使う)。

環境変数 (試験の差替口): TASK_GC_ROOT (既定=この script の repo の root)・TASK_GC_TIMEOUT (work_gc 1 回の秒・既定 900)。
"""
import datetime
import errno
import fcntl
import glob
import os
import re
import subprocess
import sys
import time

ROOT = os.environ.get('TASK_GC_ROOT') or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORK = os.path.join(ROOT, '.work')
SEAT = r'(?:ashigaru[1-7]|gunshi)'
ID = re.compile(r'[A-Za-z0-9_.-]+\Z')
ACTIVE = ('assigned', 'in_progress')
IDLE_HOURS = 24
FIRST_HOURS = 24          # 初めての tick が遡る時間
STATE = os.path.join(ROOT, 'logs/task_gc')
RUN = {'cleaned': 0, 'failed': 0, 'passed': 0}
RELEASED = 'config/released_refs.tsv'
SWEPT = {'tmp', 'node_modules', 'vendor', '.venv', 'venv', 'gocache', '.next'}   # 移し先に使えぬ dir の名
RETRY_WAIT = 3600   # work_gc まで行って残った置き場を、次に呼ぶまでの秒
# work_gc.sh が置き場を丸ごと残した訳のうち、時が経てば変わる物の字 (この外の訳は、今までどおり 1 度で終わり)
TRANSIENT = ('task の本文に名が出る', 'この cmd の task で動いている', 'task の file を読み切れぬ', '動いているが cmd が読めぬ',
             '開いている process', '見ている間に変わったか読めぬ')
CUT = object()      # clean の返り値: 打ち切り
CUT_MAX = 3
IDLE_STATUS = re.compile(r'(done|done_with_caveat|idle|pending|paused|waiting|(superseded|cancelled|failed|blocked).*)\Z')


def log(line):
    d = os.path.join(ROOT, 'logs/task_gc')
    os.makedirs(d, exist_ok=True)
    now = datetime.datetime.now()
    with open(os.path.join(d, now.strftime('%Y%m%d.log')), 'a', encoding='utf-8') as f:
        f.write('%s %s\n' % (now.strftime('%H:%M:%S'), line.replace('\n', ' ')))


def read(path):
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            return f.read()
    except OSError:
        return None


def field(text, key):
    """字下げ 0 か 2 の key の値。説明の段 (字下げ 4 以上) の字は読まない。"""
    m = re.search(r'^(?:  )?%s:[ \t]*["\']?([^"\'#\n]*)' % re.escape(key), text, re.M)
    return m.group(1).strip() if m else ''


def flag():
    text = read(os.path.join(ROOT, 'config/settings.yaml')) or ''
    m = re.search(r'^features:[ \t]*\n((?:(?:[ \t#].*)?\n)*)', text + '\n', re.M)
    if not m:
        return 'off'
    v = re.search(r'^  task_gc:[ \t]*["\']?([A-Za-z-]*)', m.group(1), re.M)
    return v.group(1) if v and v.group(1) in ('on', 'dry-run') else 'off'


def task_of(seat):
    """席の今の task。file が無ければ None。読めても欄が欠ければ空の字。"""
    path = os.path.join(ROOT, 'queue/tasks/%s.yaml' % seat)
    text = read(path)
    if text is None:
        if os.path.exists(path):
            raise RuntimeError('task が読めない: %s' % seat)
        return None
    return {k: field(text, k) for k in ('task_id', 'parent_cmd', 'status', 'qc', 'redo_of')}


def cmd_num(value):
    m = re.fullmatch(r'cmd_([0-9]+)', value or '')
    return m.group(1) if m else ''


def ids(value):
    """欄の字 (1 つ・「a, b」・「a・b」・[a, b]) から id の列。括弧の中の字は落とす。"""
    text, n = value or '', 1
    while n:
        text, n = re.subn(r'\([^()]*\)|（[^（）]*）', ' ', text)
    return [x for x in re.split(r'[\s,、・･\[\]"\']+', text) if ID.match(x)]


def list_field(text, key):
    """key: [a, b] か、下に「- a」が並ぶ形。字下げ 0 か 2 の key だけ。"""
    out = []
    for m in re.finditer(r'^( {0,2})%s:[ \t]*([^#\n]*)((?:\n[ \t]*-[ \t]+[^\n]*)*)' % re.escape(key), text, re.M):
        out += ids(m.group(2)) + ids(re.sub(r'^[ \t]*-[ \t]+', '', m.group(3), flags=re.M))
    return out


def gunshi_reports():
    """[(刻, path, 本文)] 古い順。"""
    out = []
    for path in glob.glob(os.path.join(ROOT, 'queue/reports/gunshi_report*.yaml')):
        try:
            at = os.path.getmtime(path)
        except OSError:
            continue
        text = read(path)
        if text is not None:
            out.append((at, path, text))
    return sorted(out)


def holders():
    """{task_id: その番号の報告か今の task を持つ席}。"""
    out = {}
    for seat in ['ashigaru%d' % n for n in range(1, 8)] + ['gunshi']:
        t = task_of(seat)
        for tid in set(reports(seat)) | ({t['task_id']} if t and t['task_id'] else set()):
            out.setdefault(tid, set()).add(seat)
    return out


def verdicts():
    """({(席, task_id): いちばん新しい qa_decision}, 軍師の supersedes で外す (席, task_id) の集まり)。"""
    best, gone = {}, set()
    held = holders()
    for _, _, text in gunshi_reports():
        seats = set(ids(field(text, 'ashigaru_worker_id')))
        tids = set(ids(field(text, 'ashigaru_task_id')))
        for tid in list_field(text, 'supersedes'):
            who = held.get(tid, set())
            if len(who) > 1:
                who = who & seats
            if len(who) == 1:
                gone.update((seat, tid) for seat in who)
        decision = field(text, 'qa_decision').lower()
        paired = decision == 'pass' and len(seats) > 1 and len(tids) > 1
        for seat in seats:
            for tid in tids:
                if not paired or held.get(tid, set()) & seats == {seat}:
                    best[(seat, tid)] = decision
    return best, gone


def gone_of(seat, judged):
    """supersedes で外す、その席の task_id。"""
    return {tid for s, tid in judged[1] if s == seat}


def reports(seat, num=None):
    """その席のその cmd (num=None は全ての cmd) の足軽の報告。{task_id: (刻, redo_of)}"""
    out = {}
    base = os.path.join(ROOT, 'queue/reports', seat)
    for path in glob.glob(base + '_report.yaml') + glob.glob(base + '_report_*.yaml'):
        text = read(path)
        if text is None or (num is not None and cmd_num(field(text, 'parent_cmd')) != num):
            continue
        tid = field(text, 'task_id')
        if ID.match(tid):
            at = os.path.getmtime(path)
            old = out.get(tid, (0.0, ''))
            out[tid] = (max(at, old[0]), field(text, 'redo_of') or old[1])
    return out


def redo_file():
    return os.path.join(STATE, 'redo_of.tsv')


def note_redos():
    """今の task の redo_of を控える。報告の骨組みは redo_of を書かず、席が次の task へ移ると分からなくなる。"""
    have = read(redo_file()) or ''
    known = set(have.split('\n'))
    new = []
    for n in range(1, 8):
        t = task_of('ashigaru%d' % n)
        if t and ID.match(t['task_id']) and ID.match(t['redo_of']):
            line = 'ashigaru%d\t%s\t%s' % (n, t['task_id'], t['redo_of'])
            if line not in known:
                new.append(line)
    if new:
        os.makedirs(STATE, exist_ok=True)
        with open(redo_file(), 'a', encoding='utf-8') as f:
            f.write(''.join(x + '\n' for x in new))


def redone(seat, done):
    """後の task の redo_of に挙がったので外す task_id。後の task が、今の task か報告に在る物だけ。"""
    t = task_of(seat)
    here = set(done) | ({t['task_id']} if t else set())
    out = {old for tid, (_, old) in done.items() if old and old != tid}
    if t and t['redo_of'] != t['task_id']:
        out.add(t['redo_of'])
    for line in (read(redo_file()) or '').split('\n'):
        cols = line.split('\t')
        if len(cols) == 3 and cols[0] == seat and cols[1] in here and cols[1] != cols[2]:
            out.add(cols[2])
    return out - {''}


def qc_file():
    return os.path.join(STATE, 'qc_none.tsv')


def qc_notes():
    """控え {(席, task_id): 報告の刻の字か '-' (まだ今の task)}。形の合わぬ行と、食い違う重なりは捨てる (残す側)。"""
    out, bad = {}, set()
    for line in (read(qc_file()) or '').split('\n'):
        cols = line.split('\t')
        if len(cols) != 3 or not (re.fullmatch(SEAT, cols[0]) and ID.match(cols[1])):
            continue
        key = (cols[0], cols[1])
        if out.setdefault(key, cols[2]) != cols[2]:
            bad.add(key)
    return {k: v for k, v in out.items() if k not in bad}


def note_qc_none():
    """今の task の qc: none を控える。次の task を配ると読めなくなり、前の task が点検待ちに戻るため。
    今の task でも報告でもなくなった行は落とすので、行は報告の数 + 席の数より増えない。"""
    notes = qc_notes()
    for n in range(1, 8):
        seat = 'ashigaru%d' % n
        t = task_of(seat)
        cur = t['task_id'] if t else ''
        past = [k for k in notes if k[0] == seat and k[1] != cur]
        done = reports(seat) if past else {}
        for key in past:
            if key[1] not in done:
                del notes[key]
            elif notes[key] == '-':
                notes[key] = repr(done[key[1]][0])
            elif notes[key] != repr(done[key[1]][0]):   # 移った後に報告が書き直された
                del notes[key]
        if ID.match(cur):
            if t['qc'] == 'none':
                notes[(seat, cur)] = '-'
            else:
                notes.pop((seat, cur), None)
    text = ''.join('%s\t%s\t%s\n' % (s, tid, v) for (s, tid), v in sorted(notes.items()))
    if text != (read(qc_file()) or ''):
        os.makedirs(STATE, exist_ok=True)
        tmp = qc_file() + '.tmp'
        with open(tmp, 'w', encoding='utf-8') as f:
            f.write(text)
        os.replace(tmp, qc_file())


def qc_noted(seat, done):
    """控えで外す task_id。今の task は控えでなく task の字で読む (呼び元)。"""
    t = task_of(seat)
    cur = t['task_id'] if t else ''
    return {tid for (s, tid), v in qc_notes().items()
            if s == seat and tid != cur and tid in done and v in ('-', repr(done[tid][0]))}


def busy(seat, num):
    t = task_of(seat)
    return bool(t) and t['status'] in ACTIVE and cmd_num(t['parent_cmd']) == num


def waiting_qc(seat, num, judged):
    """その席のその cmd に、まだ点検が通っていない task。無ければ ''。"""
    best = judged[0]
    done = reports(seat, num)
    t = task_of(seat)
    mine = t['task_id'] if t and cmd_num(t['parent_cmd']) == num else ''
    skip = gone_of(seat, judged) | redone(seat, done)
    if mine and t['qc'] == 'none':
        skip.add(mine)
    skip |= {tid for tid in qc_noted(seat, done) if (seat, tid) not in best}
    for tid in sorted(set(done) | ({mine} if mine else set())):
        if tid not in skip and best.get((seat, tid)) != 'pass':
            return tid
    return ''


def checking(num, judged):
    """軍師が点検の途中かも知れぬ: この cmd の、判じの無い報告が 24 時間の内に書かれている。"""
    limit = time.time() - IDLE_HOURS * 3600
    best = judged[0]
    for n in range(1, 8):
        seat = 'ashigaru%d' % n
        done = reports(seat, num)
        skip = gone_of(seat, judged) | redone(seat, done) | qc_noted(seat, done)
        t = task_of(seat)
        if t and t['qc'] == 'none' and cmd_num(t['parent_cmd']) == num:
            skip.add(t['task_id'])
        for tid, (at, _) in done.items():
            if at > limit and tid not in skip and (seat, tid) not in best:
                return '%s %s' % (seat, tid)
    return ''


def places(seat, num):
    name = re.compile(r'cmd%s_%s(_[A-Za-z0-9._-]+)?\Z' % (num, seat))
    try:
        entries = sorted(os.listdir(WORK))
    except FileNotFoundError:
        return []
    return [n for n in entries
            if name.match(n) and os.path.isdir(os.path.join(WORK, n)) and not os.path.islink(os.path.join(WORK, n))]


def dashboard(text):
    """印の間の行を書き直す。text が空なら印ごと消す。"""
    path = os.path.join(ROOT, 'dashboard.md')
    body = read(path)
    if body is None or (not text and '<!-- TASK_GC_STATUS_START -->' not in body):
        return
    body = re.sub(r'\n?<!-- TASK_GC_STATUS_START -->\n.*?<!-- TASK_GC_STATUS_END -->\n', '', body, flags=re.S)
    block = '\n<!-- TASK_GC_STATUS_START -->\n> 🚨 %s\n<!-- TASK_GC_STATUS_END -->\n' % text if text else ''
    m = re.search(r'^最終更新.*\n', body, re.M)
    body = body[:m.end()] + block + body[m.end():] if m else body + block
    tmp = path + '.task_gc'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(body)
    os.replace(tmp, path)


def failed(what):
    RUN['failed'] += 1
    log('失敗: ' + what)
    dashboard('task_gc 失敗(%s)。記録: logs/task_gc/' % what)


def kind_of(rel, reason):
    if reason.startswith('git の clone でない') or 'worktree に登録' in reason:
        return 'worktree'
    if 'clone' in reason or 'git の' in reason and '写し' in reason:
        return 'clone'
    parts = rel.split('/')
    if 'tmp' in parts[1:]:
        return 'tmp'
    if parts[-1] in ('node_modules', 'vendor', '.venv', 'venv', 'gocache', '.next', 'mod'):
        return 'parts'
    return 'other'


def ledger(args):
    script = os.path.join(ROOT, 'scripts/kept_copies.py')
    r = subprocess.run([sys.executable, '-I', script] + args, cwd=ROOT, capture_output=True, text=True, timeout=30)
    if r.returncode != 0 and args[0] == 'add':
        failed('残した物を台帳に書けない: %s' % args[2])


def clean(seat, num, name, task_id, mode):
    """置き場 1 つを work_gc.sh に渡し、tsv から台帳を直す。None = 他の走りが動いていて見られなかった。
    字 = work_gc が置き場を一時の訳で丸ごと残した。CUT = 打ち切り。'' = 見終えた (失敗もここ。呼び直さない)。"""
    cmd = ['bash', os.path.join(ROOT, 'scripts/work_gc.sh')] + (['--apply'] if mode == 'on' else []) + ['--place', name]
    limit = int(os.environ.get('TASK_GC_TIMEOUT') or 900)
    try:
        r = subprocess.run(cmd, cwd=ROOT, env=dict(os.environ, WORK_GC_ROOT=ROOT), capture_output=True, text=True,
                           timeout=limit, errors='replace')
    except subprocess.TimeoutExpired:
        failed('%s: %d 秒で打ち切り' % (name, limit))
        return CUT
    if r.returncode == 3:
        log('他の work_gc が動いているので見送る: %s' % name)
        return None
    m = re.search(r'^tsv: (.*)$', r.stdout, re.M)
    tsv = read(m.group(1)) if m else None
    log('%s %s rc=%d tsv=%s' % (mode, name, r.returncode, m.group(1) if m else '-'))
    RUN['cleaned'] += 1
    if r.returncode != 0 or tsv is None:
        failed('%s: work_gc の終了 %d' % (name, r.returncode))
    if tsv is None:
        return ''
    base = os.path.realpath(WORK) + '/'
    held = ''
    for line in tsv.split('\n'):
        cols = line.split('\t')
        if len(cols) == 4 and cols[0] == base + name and cols[2].startswith('残した') and \
                any(w in cols[3] for w in TRANSIENT):
            held = cols[3]
    if r.returncode != 0:
        held = ''
    if mode != 'on':
        return held
    for line in tsv.split('\n'):
        cols = line.split('\t')
        if len(cols) != 4 or not cols[0].startswith(base):
            continue
        rel, action, reason = cols[0][len(base):], cols[2], cols[3]
        if action == '消した':
            ledger(['drop', '--path', rel])
        elif action == '残した(内)':
            ledger(['add', '--path', rel, '--seat', seat, '--cmd', 'cmd_' + num, '--task', task_id or '-',
                    '--kind', kind_of(rel, reason), '--reason', reason])
    return held


def pending_file():
    return os.path.join(STATE, 'pending.tsv')


def load_pending():
    """控え {置き場: [席, 番号, task_id, 訳, 日, 次の刻]}。file が無ければ None、読めぬか形が合わねば False。"""
    try:
        with open(pending_file(), encoding='utf-8') as f:
            text = f.read()
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        return False
    if text and not text.endswith('\n'):   # 書きかけ
        return False
    out = {}
    for line in text.split('\n')[:-1]:
        cols = line.split('\t')
        if len(cols) != 8:
            return False
        seat, num, name, tid, why, day, at, cut = cols
        if not (re.fullmatch(r'ashigaru[1-7]', seat) and re.fullmatch(r'[0-9]+', num) and ID.match(tid)
                and re.fullmatch(r'cmd%s_%s(_[A-Za-z0-9._-]+)?' % (num, seat), name)
                and re.fullmatch(r'[0-9]+', at) and re.fullmatch(r'[0-9]+', cut)) or name in out:
            return False
        out[name] = [seat, num, tid, why, day, int(at), int(cut)]
    return out


def save_pending(pend):
    os.makedirs(STATE, exist_ok=True)
    text = ''.join('%s\t%s\t%s\t%s\t%s\t%s\t%d\t%d\n' % (v[0], v[1], name, v[2], v[3], v[4], v[5], v[6])
                   for name, v in sorted(pend.items()))
    tmp = pending_file() + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(tmp, pending_file())


def today():
    return datetime.date.today().isoformat()


def hold(pend, seat, num, name, tid, why):
    """見送った置き場を控える。work_gc まで行って残った訳は、次に呼ぶまで間を空ける。"""
    if pend is False:
        return
    at = int(time.time()) + RETRY_WAIT if why.startswith('work_gc: ') else 0
    cut = pend[name][6] if name in pend else 0
    pend[name] = [seat, num, tid, ' '.join(why.split()), today(), at, cut]


def cut_off(pend, seat, num, name, tid):
    """打ち切られた置き場を控えて回数を足す。CUT_MAX 回目に家老へ 1 行。"""
    if pend is False:
        return
    hold(pend, seat, num, name, tid, '打ち切り')
    pend[name][6] += 1
    n = pend[name][6]
    pend[name][3] = '打ち切り %d 回%s' % (n, ' (見直しでは呼ばない)' if n >= CUT_MAX else '')
    log('控えに残す: %s (%s)' % (name, pend[name][3]))
    if n == CUT_MAX:
        text = ('作業ごとの片づけが同じ置き場で %d 回打ち切られた: %s 。見直しでは呼ばない。'
                '訳と回数は logs/task_gc/pending.tsv。' % (n, name))
        try:
            r = subprocess.run(['bash', os.path.join(ROOT, 'scripts/inbox_write.sh'), 'karo', text, 'warning', 'task_gc'],
                               cwd=ROOT, capture_output=True, text=True, timeout=60)
            if r.returncode != 0:
                log('家老への便りが送れない (終了 %d): %s' % (r.returncode, name))
        except (OSError, subprocess.TimeoutExpired) as e:
            log('家老への便りが送れない (%s): %s' % (type(e).__name__, name))


def on_pass(seat, num, tid, judged, mode, pend):
    """PASS の報告 1 本の分 (足軽の置き場だけ)。False = 控えられぬまま見られなかった置き場が在る (次の tick でもう 1 度)。"""
    if busy(seat, num):
        log('席の task が動いているので触れない: %s cmd_%s' % (seat, num))
        for name in places(seat, num):
            hold(pend, seat, num, name, tid, '席の task が動いている')
        return True
    why = waiting_qc(seat, num, judged)
    if why:
        log('点検が通っていない物が在るので触れない: %s cmd_%s (%s)' % (seat, num, why))
        for name in places(seat, num):
            hold(pend, seat, num, name, tid, '点検が通っていない: ' + why)
        return True
    ok = True
    for name in places(seat, num):
        got = clean(seat, num, name, tid, mode)
        if got is None:
            hold(pend, seat, num, name, tid, '他の work_gc が錠を持つ')
            ok = ok and pend is not False
        elif got is CUT:
            cut_off(pend, seat, num, name, tid)
        elif got:
            hold(pend, seat, num, name, tid, 'work_gc: ' + got)
        elif pend is not False:
            pend.pop(name, None)
    return ok


def named_in_tasks():
    """動いている (か状態の読めぬ) task の本文。読めぬ file が在れば None (呼び元は全部残す)。
    work_gc.sh の read_active_tasks と同じ見方で、ここは呼ぶ前の篩いだけ (呼べば work_gc がもう 1 度見る)。"""
    out = []
    for path in glob.glob(os.path.join(ROOT, 'queue/tasks/*.yaml')):
        text = read(path)
        if text is None:
            return None
        m = re.search(r'^\s*status:[ \t]*"?([A-Za-z_]*)', text, re.M)
        if not (m and IDLE_STATUS.match(m.group(1))):
            out.append(text)
    return '\n'.join(out)


def task_cmds(seat):
    """{task_id: その席の報告と今の task の parent_cmd に書かれた cmd の番号の集まり}。task_id の字の形からは推さない。"""
    base = os.path.join(ROOT, 'queue/reports', seat)
    records = [{k: field(x, k) for k in ('task_id', 'parent_cmd')}
               for x in map(read, glob.glob(base + '_report.yaml') + glob.glob(base + '_report_*.yaml')) if x is not None]
    out = {}
    for r in records + [task_of(seat) or {}]:
        tid, num = r.get('task_id', ''), cmd_num(r.get('parent_cmd'))
        if tid and num:
            out.setdefault(tid, set()).add(num)
    return out


def retry(pend, judged, mode, handled):
    """控えの置き場をもう 1 度見る。条件は合格の時と同じに全部見直す。"""
    waits, bodies, locked = {}, named_in_tasks(), False
    known = {}
    for name in sorted(pend):
        if name in handled:
            continue
        seat, num, tid, old, day, at, cut = pend[name]
        path = os.path.join(WORK, name)
        if os.path.islink(path) or not os.path.isdir(path) or os.path.exists(os.path.join(path, '_keep')):
            log('控えから外す (置き場が無いか _keep が在る): %s' % name)
            del pend[name]
            continue
        if cut >= CUT_MAX:
            continue
        if seat not in known:
            known[seat] = task_cmds(seat)
        cmds = known[seat].get(tid, set())
        if cmds and num not in cmds:   # 別の cmd の合格の番号では、この置き場を消させない
            log('控えから外す (task_id がその行の cmd の物でない): %s (%s)' % (name, tid))
            del pend[name]
            continue
        why = ''
        if busy(seat, num):
            why = '席の task が動いている'
        elif judged[0].get((seat, tid)) != 'pass':
            why = '点検が通っていない: ' + tid
        else:
            if (seat, num) not in waits:
                waits[(seat, num)] = waiting_qc(seat, num, judged)
            if waits[(seat, num)]:
                why = '点検が通っていない: ' + waits[(seat, num)]
            elif bodies is None or name in bodies:
                why = '進行中の task の本文に名が出る'
            elif not cmds:
                why = 'task_id の cmd を記録から読めない: ' + tid
            elif at > time.time():
                continue
            elif locked:
                why = '他の work_gc が錠を持つ'
        if not why:
            got = clean(seat, num, name, tid, mode)
            if got is None:
                why, locked = '他の work_gc が錠を持つ', True   # 残りは呼ばない (1 件ごとに 60 秒待つため)
            elif got is CUT:
                cut_off(pend, seat, num, name, tid)
                continue
            elif got:
                why, at = 'work_gc: ' + got, int(time.time()) + RETRY_WAIT
            else:
                log('控えから外す (見終えた): %s' % name)
                del pend[name]
                continue
        why = ' '.join(why.split())
        if why != old or day != today():
            log('控えは残す: %s (%s)' % (name, why))
        pend[name] = [seat, num, tid, why, today(), at, cut]


def seed(judged, seen, mode):
    """控えの file が無い初めの 1 度: 直近 24 時間の PASS の報告 (もう読んだ分) から控えを作る。消すのは retry。"""
    out, limit = {}, time.time() - FIRST_HOURS * 3600
    for at, _, text in gunshi_reports():
        num = cmd_num(field(text, 'parent_cmd'))
        if not (limit < at <= seen) or not num:
            continue
        for seat in ids(field(text, 'ashigaru_worker_id')):
            for tid in ids(field(text, 'ashigaru_task_id')):
                if not re.fullmatch(r'ashigaru[1-7]', seat) or judged[0].get((seat, tid)) != 'pass':
                    continue
                for name in places(seat, num):
                    out[name] = [seat, num, tid, '控えを作った', '-', 0, 0]
    if out:
        log('控えを直近の合格の記録から作った (%d 行・%s)' % (len(out), mode))
    return out


def tick(mode):
    mark = os.path.join(STATE, 'seen')
    try:
        seen = float(read(mark) or '')
    except ValueError:
        seen = time.time() - FIRST_HOURS * 3600
    pend = load_pending()
    if pend is False:
        told = os.path.join(STATE, 'pending_bad')
        if (read(told) or '') != today():
            log('控え logs/task_gc/pending.tsv が読めぬか形が合わぬので、見直しをしない (控えは書き換えない)')
            os.makedirs(STATE, exist_ok=True)
            with open(told, 'w', encoding='utf-8') as f:
                f.write(today())
    new = [r for r in gunshi_reports() if r[0] > seen]
    if not new and pend == {}:
        return
    judged = verdicts()
    if pend is None:
        pend = seed(judged, seen, mode)
    done, handled, held, latest = set(), set(), None, seen
    for at, path, text in new:
        latest = at
        num = cmd_num(field(text, 'parent_cmd'))
        if not num or field(text, 'qa_decision').lower() != 'pass':
            continue
        for seat in ids(field(text, 'ashigaru_worker_id')):
            for tid in ids(field(text, 'ashigaru_task_id')):
                if not re.fullmatch(SEAT, seat) or seat == 'gunshi' or judged[0].get((seat, tid)) != 'pass':
                    continue
                if (seat, num) in done:
                    continue
                done.add((seat, num))
                handled.update(places(seat, num))
                RUN['passed'] += 1
                if not on_pass(seat, num, tid, judged, mode, pend) and held is None:
                    held = at - 0.001
    os.makedirs(STATE, exist_ok=True)
    if new:
        with open(mark, 'w', encoding='utf-8') as f:
            f.write('%r\n' % (latest if held is None else max(seen, held)))
    if pend is not False:
        save_pending(pend)   # 見直しの前に書く (走りが切れても、見送った分は残る)
        retry(pend, judged, mode, handled)
        save_pending(pend)


def docker_gc():
    """作業で作った Docker の物の片づけを 1 回。失敗は記録と dashboard の 1 行 (その script も自分で知らせる)。"""
    script = os.path.join(ROOT, 'scripts/docker_gc.py')
    if not os.path.isfile(script):
        return
    try:
        r = subprocess.run([sys.executable, script], cwd=ROOT, capture_output=True, text=True, errors='replace',
                           timeout=900)
    except subprocess.TimeoutExpired:
        failed('docker_gc: 900 秒で打ち切り')
        return
    log('docker_gc rc=%d %s' % (r.returncode, r.stdout.strip()[-200:]))


def ask_waiting(seat, num):
    try:
        judged = verdicts()
        why = checking(num, judged) if seat == 'gunshi' else waiting_qc(seat, num, judged)
    except Exception as e:  # 読めぬ時は 1 (点検の待ちが無い) を返さぬ
        print('task_gc: %s: %s' % (type(e).__name__, str(e)[:200]), file=sys.stderr)
        return 3
    if why:
        print(why)
        return 0
    return 1


# 深い tmp/ を片づける前に work_gc.sh が問う: 記録が名指していて .work の中に今在る物
RECORDS = ('queue/reports/**/*', 'queue/archive/**/*', 'queue/inbox/*.yaml', 'queue/tasks/*.yaml', 'queue/karo_state.yaml',
           'queue/shogun_to_karo.yaml', 'queue/lord_reports.yaml', 'dashboard.md', 'mandate/**/*.md', 'docs/**/*.md')
PLACE_HEAD = re.compile(r'cmd[0-9]+[A-Za-z0-9_.-]*/')
# {a,b} で名を並べた名指し。CH は路の字・GROUP は閉じた波括弧。閉じぬ { も末に拾う (開けぬと分かるように)
CH = r'[^\s"\'`()\[\]{}<>|,;、。（）「」『』【】・=]'
GROUP = r'\{[^{}\n"\'`]*\}'
# 字の拾いはどれも「切れ目の無い一続き」を取って / の有無で選ぶ (途中に / を置く式は、長い一続きで秒数が二乗になる)
TOKEN = re.compile(CH + '+')
BRACED = re.compile(r'(?:%s|%s|\{)+' % (CH, GROUP))   # 切れ目の無い一続き (戻り読みの無い形にする)


def braces(word):
    """波括弧を開いた路の列。開けぬ形は None。"""
    out = [word]
    while any('{' in w for w in out):
        w = next(w for w in out if '{' in w)
        m = re.search(r'\{([^{}]*)\}', w)
        if not m:
            return None
        nums = re.fullmatch(r'([0-9]+)\.\.([0-9]+)', m.group(1))
        if nums:
            alts = [str(n).zfill(len(nums.group(1))) for n in range(int(nums.group(1)), min(int(nums.group(2)), 10 ** 4) + 1)]
        else:
            alts = [a.strip() for a in re.split(r'[,・、]', m.group(1))]
        if len(alts) < 2 or any(re.search(r'\s', a) for a in alts) or len(out) + len(alts) > 10000:
            return None
        out.remove(w)
        out += [w[:m.start()] + a + w[m.end():] for a in alts]
    return out


def glued(word):
    """字そのものと、その中の半角の字だけの路(前や後ろに日本語がくっつく形を拾う)。"""
    return {word, *(run for run in re.findall(r'[\x21-\x7e]+', word) if '/' in run)}


def rels_of(part, base):
    """記録の路 1 つが指し得る .work からの路の全部。"""
    # .work/ が 2 度出る路(写しの中の .work)も在るゆえ、出る所ごとに切った形と、切らぬ形を全部試す
    rels = [part[m.end():] for m in re.finditer(r'(?=\.work/)\.work/', part)]
    if PLACE_HEAD.match(part):
        rels.append(part)
    if base and part and not part.startswith(('/', '~')) and '://' not in part:
        rels.append(base + '/' + part)
    for rel in rels:
        rel = os.path.normpath(rel) if rel else '.'
        if rel != '.' and not rel.startswith(('..', '/')) and len(rel) <= 1000:
            yield rel


def inside(rel):
    """dir の中を全部残す時に名指す物。深い tmp の片づけが消すのは tmp の直下の物ゆえ、dir の下の tmp の直下を並べる。"""
    top = os.path.join(WORK, rel)
    if os.path.islink(top) or not os.path.isdir(top):
        return {rel} if os.path.lexists(top) else set()
    out = {rel}
    if 'tmp' in rel.split('/'):
        return out | {rel + '/' + n for n in os.listdir(top)}

    def fail(e):
        raise e   # 読めぬ所は、呼び元が深い tmp を全部残す

    for d, dirs, files in os.walk(top, onerror=fail):
        here = os.path.relpath(d, WORK)
        if os.path.basename(d) == 'tmp':
            out.update(here + '/' + n for n in dirs + files)
            dirs[:] = []
        else:
            dirs[:] = [n for n in dirs if n not in ('.git', 'node_modules', 'vendor', '.venv') and here.count('/') < 4]
    return out


# 報告の「残した物」の見出しか欄。行の頭に在り、後が : か = か行末の物だけ (文の途中の語は見出しと見ない)
LEFT_LABEL = re.compile(r'[ \t]*(?:(?:[-*]|#{1,6}|[0-9]+[.)])[ \t]+|[■□◆▼●【][ \t]*)*'
                        r'(?:(?:消せずに)?残した物|残っている物|left_behind|left_by)'
                        r'(?:[ \t]*(?:\((?:[^()\n]|\([^()\n]*\))*\)|（(?:[^（）\n]|（[^（）\n]*）)*）))?'
                        r'】?[ \t]*(?:[:=：＝]|$)')
PROOF_WORD = re.compile(r'証拠|証し|証跡|根拠|正本|evidence|消すな|消さないで|消してはいけない')
PATCH_WORD = re.compile(r'\.(?:patch|diff|interdiff)(?![A-Za-z0-9_])')   # 直しの案は並べに在っても名指し


def drop_leftovers(text):
    """報告の「残した物」の並べを落とした字。残した物を正直に書くほど片づかなくならぬように。
    並べは、見出しの行と、それより深い字下げの続き (見出しが箇条でなければ同じ深さの「- 」も) と空の行。
    その中に証拠らしい語が 1 つでも在る並べは落とさない (残る側)。差の元を言う行も残す。"""
    lines, out, i = text.split('\n'), [], 0
    while i < len(lines):
        head = lines[i]
        if not LEFT_LABEL.match(head):
            out.append(head)
            i += 1
            continue
        depth = len(head) - len(head.lstrip())
        bullet = head.lstrip().startswith(('- ', '* '))
        end = i + 1
        while end < len(lines):
            line = lines[end]
            ind = len(line) - len(line.lstrip())
            if line.strip() and not (ind > depth or (ind == depth and not bullet and line.lstrip().startswith('- '))):
                break
            end += 1
        block = lines[i:end]
        out += block if PROOF_WORD.search('\n'.join(block)) else [x for x in block if PATCH_WORD.search(x)]
        i = end
    return '\n'.join(out)


def is_report(path):
    rel = os.path.relpath(path, ROOT)
    return rel.startswith('queue/reports/') or (rel.startswith('queue/archive/') and 'report' in os.path.basename(rel))


def released_rel(path):
    """表の路の欄を .work からの路にする。形が合わねば ''。"""
    if not path.startswith('.work/') or '..' in path or re.search(r'[*?\[\]{}]', path):
        return ''
    rest = path[len('.work/'):]
    if not rest or rest.startswith('/'):
        return ''
    rel = os.path.normpath(rest)
    return rel if '/' in rel else ''


def readable_day(text):
    try:
        return bool(re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}', text) and datetime.date.fromisoformat(text))
    except ValueError:
        return False


def moved_evidence(dest, listed):
    """移し先が、片づけの消さぬ所に在る空でない file か。"""
    if not dest or dest.startswith(('/', '~')) or '..' in dest:
        return False
    full = os.path.join(ROOT, dest)
    if os.path.islink(full) or not os.path.isfile(full) or os.path.getsize(full) == 0:
        return False
    root, real = os.path.realpath(ROOT), os.path.realpath(full)
    if not real.startswith(root + '/'):
        return False
    for rel in listed:
        gone = os.path.realpath(os.path.join(WORK, rel))
        if real == gone or real.startswith(gone + '/'):
            return False
    dirs = real[len(root) + 1:].split('/')[:-1]
    if SWEPT & set(dirs):
        return False
    return not any(os.path.lexists(os.path.join(root, *dirs[:n], '.git')) for n in range(1, len(dirs) + 1))


def released():
    """({名指しから外す .work からの路}, [効かせぬ訳])。表が無い・読めぬ時は何も外さぬ。"""
    try:
        with open(os.path.join(ROOT, RELEASED), encoding='utf-8') as f:
            text = f.read()
    except FileNotFoundError:
        return set(), []
    except (OSError, ValueError) as e:
        return set(), ['%s が読めぬ (%s) ゆえ全部の名指しが効く' % (RELEASED, type(e).__name__)]
    if '\0' in text:
        return set(), ['%s が壊れている (NUL) ゆえ全部の名指しが効く' % RELEASED]
    rows = [(n, [c.strip() for c in line.split('\t')]) for n, line in enumerate(text.split('\n'), 1)
            if line.strip() and not line.startswith('#')]
    listed = {released_rel(cols[0]) for _, cols in rows} - {''}
    out, why = set(), []
    for n, cols in rows:
        bad = ''
        if len(cols) != 5 or not all(cols):
            bad = '欄が 5 つ埋まっていない'
        elif not released_rel(cols[0]):
            bad = '路の形が合わない'
        elif not readable_day(cols[1]):
            bad = '決めた日が読めない'
        else:
            try:
                if not all(moved_evidence(d.strip(), listed) for d in cols[4].split(',')):
                    bad = '移し先の file が無い・空・消される所に在る'
            except (OSError, ValueError):
                bad = '移し先を確かめられない'
        if bad:
            why.append('%s の %d 行目は効かせない (%s)' % (RELEASED, n, bad))
        else:
            out.add(released_rel(cols[0]))
    return out, why


def note(line):
    """refs の呼び元は stderr を捨てるので記録にも書く。書けずとも refs は止めぬ。"""
    print('task_gc: ' + line, file=sys.stderr)
    try:
        log(line)
    except OSError:
        pass


def check_records():
    """glob は読めない dir を黙って飛ばし、その中だけの名指しが消える側になる。読めぬ記録の dir と途中の dir の OSError を返す。
    無い物・file・輪の link は通す。** の下は glob が降りる所 (隠しでない物) を全部見る。"""
    todo = [(os.path.join(ROOT, pat.split('*')[0]), '**' in pat) for pat in RECORDS]
    bad = []
    while todo:
        top, deep = todo.pop()
        try:
            names = os.listdir(top)
        except OSError as e:
            if e.errno not in (errno.ENOENT, errno.ENOTDIR, errno.ELOOP):
                bad.append(e)
            continue
        if deep:
            todo += [(os.path.join(top, n), deep) for n in names if not n.startswith('.')]
    return bad


def named():
    """記録が名指す物の .work からの路。読めぬ記録が在れば例外 (呼び元は深い tmp を残す)。"""
    bad = check_records()
    out, seen = set(), set()
    places = os.listdir(WORK) if os.path.isdir(WORK) else []
    for pat in RECORDS:
        for path in glob.glob(os.path.join(glob.escape(ROOT), pat), recursive=True):
            if not path.endswith(('.yaml', '.yml', '.md', '.txt', '.tsv', '.json', '.log', '.diff', '.patch',
                                  '.py', '.sh', '.out')) or os.path.isdir(path):
                continue
            try:
                with open(path, encoding='utf-8', errors='replace') as f:
                    text = f.read()
            except OSError as e:
                if e.errno != errno.ELOOP:          # 輪の link は切れた link と同じく何も名指さない
                    e.filename = e.filename or path
                    bad.append(e)
                continue
            if is_report(path):
                text = drop_leftovers(text)
            who = re.match(r'(%s)_report' % SEAT, os.path.basename(path))   # 相対の路は、書いた席の置き場から読む
            if os.path.dirname(path) == os.path.join(ROOT, 'queue/tasks'):
                who = re.match(r'(%s)\.yaml\Z' % SEAT, os.path.basename(path))
            cmd = re.search(r'^(?:  )?parent_cmd:[ \t]*["\']?cmd_([0-9]+)', text, re.M)
            base = 'cmd%s_%s' % (cmd.group(1), who.group(1)) if who and cmd else ''
            words = {word for word in TOKEN.findall(text) if '/' in word}
            for word in set(BRACED.findall(text)) if '{' in text else ():
                if '{' not in word or '/' not in word:
                    continue
                opened = braces(word)
                if opened is not None:
                    words.update(opened)
                    continue
                cut = word[:word.index('{')]   # 開けぬ時は、切れた所の dir の中を全部残す (.work 自身は除く)
                if '/' in cut:
                    for part in glued(cut[:cut.rindex('/') + 1]):
                        for rel in rels_of(part, base):
                            out.update(inside(rel))
            for tok in words:
                if (base, tok) in seen:
                    continue
                seen.add((base, tok))
                for part in glued(tok):
                    part = re.sub(r'(:[0-9]+([-:,][0-9]+)*)?[.:]*$', '', part)   # 行番号と文の終わり
                    # 写しの名から書いた路 (<写し>/.work/…) は、どの置き場の写しか書き手からは決まらぬゆえ全部の置き場で探す
                    if '/.work/' in part and not part.startswith(('/', '~', '.')) and '://' not in part and '..' not in part:
                        if '*' in part or '?' in part:
                            for n in places:
                                full = os.path.join(glob.escape(os.path.join(WORK, n)), part)
                                out.update(os.path.relpath(p, WORK) for p in glob.glob(full, include_hidden=True))
                        else:
                            out.update(os.path.normpath(n + '/' + part) for n in places
                                       if os.path.lexists(os.path.join(WORK, n, part)))
                    for rel in rels_of(part, base):
                        if '*' in rel or '?' in rel:
                            full = os.path.join(glob.escape(WORK), rel)   # 数で切らぬ (切ると残りが消す側になる)
                            out.update(os.path.relpath(p, WORK) for p in glob.glob(full, include_hidden=True))
                        elif os.path.lexists(os.path.join(WORK, rel)):
                            out.add(rel)
    if bad:                                         # 読めぬ物を全部数えてから止める (知らせに路を載せる)
        bad[0].paths = [os.fsdecode(e.filename) for e in bad]
        raise bad[0]
    gone, why = released()
    for line in why + ['名指しから外した: .work/' + rel for rel in sorted(out & gone)]:
        note(line)
    return out - gone


def refs():
    try:
        found = named()
    except Exception as e:  # 読めぬ時は 0 を返さぬ (名指しが無いと読ませぬ)
        print('task_gc: %s: %s' % (type(e).__name__, str(e)[:200]), file=sys.stderr)
        return 3
    sys.stdout.buffer.write(b''.join(b'ref:' + os.fsencode(r) + b'\0' for r in sorted(found)))
    return 0


def main(argv):
    if argv[:1] == ['waiting'] and len(argv) == 3 and re.fullmatch(SEAT, argv[1]) and re.fullmatch(r'[0-9]+', argv[2]):
        return ask_waiting(argv[1], argv[2])
    if argv == ['refs']:
        return refs()
    if argv != ['tick']:
        print('usage: task_gc.py tick | task_gc.py waiting <seat> <cmd number> | task_gc.py refs', file=sys.stderr)
        return 2
    mode = flag()
    if mode == 'off':
        return 0
    try:
        os.makedirs(STATE, exist_ok=True)
        with open(os.path.join(STATE, '.lock'), 'a') as lock:
            try:   # 走りを重ねぬ。前の走りが在れば譲る
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return 0
            if mode == 'on' and not os.path.isfile(os.path.join(ROOT, 'scripts/kept_copies.py')):
                failed('残した物の台帳の道具 scripts/kept_copies.py が無いので消さない')
                return 0
            note_redos()
            note_qc_none()
            tick(mode)
            with open(os.path.join(STATE, 'last_run'), 'w', encoding='utf-8') as f:   # 走り終えた印 (job_watch が読む)
                f.write('%d\n' % time.time())
            if RUN['passed']:
                docker_gc()
            if not RUN['failed'] and RUN['cleaned']:
                dashboard('')
    except Exception as e:  # 呼び元 (schedule-daily) を止めない
        failed('%s: %s' % (type(e).__name__, str(e)[:200]))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
