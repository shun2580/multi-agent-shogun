#!/usr/bin/env python3
"""total_cap.py — 中の使用量の上限 (cmd_541 足し 3)。何も消さない。

  python3 scripts/total_cap.py check                  量る。線を越えた時・戻った時だけ家老へ 1 通。上の段へ越えた時は
                                                      殿へも ntfy 1 通。時が替わった最初の回に記録を 1 行
  python3 scripts/total_cap.py status                 使用量と 2 つの線を出すだけ
  python3 scripts/total_cap.py allow <席> --reason <訳> [--minutes 30]
                                                      家老の口。その席の新しい写しを 1 度だけ通す印 (期限つき)
  python3 scripts/total_cap.py hook                   PreToolUse (scripts/pretooluse_total_cap.sh が呼ぶ)

量るのは、本陣の在る file system の使用 (df の Used と同じ)。.work を歩かない。呼び 1 回で出るので、判じはその場の値で行う。
logs/total_cap/state は「知らせを繰り返さない」ためだけに使う。
logs/total_cap/hourly.tsv は 1 時間ごとの記録(刻・中の使用 GB・仮想ディスクの file の大きさ GB。読めぬ欄は -)。
殿への知らせは on の時だけ送る。observe では送る筈だった字を logs/total_cap/total_cap.log に残す。

旗と線は config/settings.yaml の features:
  total_cap: off | observe | on       (欄が無い・空・未知の値は off)
  total_cap_warn_gb / total_cap_stop_gb   (GB は 1024 が底。無い・読めない・止める線が知らせる線以下なら BASE_GB+30 / BASE_GB+60)

止めるのは、止める線を超えた時の、足軽と軍師の「新しい写しを作る呼び」だけ。中の使用が量れない時は止めず、家老へ知らせる
(容量の守りで、境界ではない。量りの不具合で陣の手を止めない)。

小さな写しは通す(止める線を超えた時だけ量る)。cp -r・rsync -a と、git archive の一部の路だけの形は、写し元の大きさを
その場で量り、1 つの呼びで合わせて 100MB 未満なら通す。同じ呼びで git init した repo の clone も、元が手元に在って
100MB 未満と量れれば通す。まるごとの写し(clone・worktree・local-scan・git archive の木の全部)は大きさに依らず止める。
ただし cp -r・rsync の写し元そのものか、その中に .git が在れば、repo の丸ごとの写しと読んで大きさに依らず止める
(submodule の印の .git の file だけは別で、大きさで量る)。
量れない時(元が無い・変数や命令の埋め込みや glob が読めない・2 秒で終わらない・/mnt と秘密の置き場・link をたどる形・
回数の分からない繰り返し)は止める。
命令の字だけを見る事故防止の層。script や試験の中で作る写しは見えない。

環境変数 (試験の差替口): TOTAL_CAP_ROOT・TOTAL_CAP_USED_GB (数でなければ「量れない」)・TOTAL_CAP_SEAT・
TOTAL_CAP_VHDX・TOTAL_CAP_NOW・TOTAL_CAP_MEASURE_SEC。
"""
import argparse
import datetime
import fcntl
import glob
import json
import os
import re
import stat
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import notice_cap  # noqa: E402

ROOT = os.environ.get('TOTAL_CAP_ROOT') or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOG_DIR = os.path.join(ROOT, 'logs/total_cap')
GIB = 2 ** 30
VHDX = '/mnt/c/WSL/Ubuntu/ext4.vhdx'     # 読むだけ (大きさ)
# B = 片づけの後の中の使用(GB は 1024 が底)。B が変わったらここだけを替える(2 回目の消しの後の df の値)。
BASE_GB = 50
DEFAULT_LINES = (BASE_GB + 30, BASE_GB + 60)   # 知らせる線・止める線
HYSTERESIS_GB = 2          # 線の際で知らせと解除を繰り返さぬための幅
SEAT = r'(?:ashigaru[1-7]|gunshi)'
SMALL_BYTES = 100 * 2 ** 20   # 合わせてこれ未満と量れた小さな写しは通す
MEASURE_SEC = 2.0             # 量りの時間の上限 (1 つの呼びで合わせて)
# 中を歩かぬ置き場 (写し元がここに在る・ここを含むなら、量らず止める)
NO_WALK = ('/mnt', '/proc', '/sys', '/dev', '~/.ssh', '~/.config', '~/.aws', '~/.gnupg', '~/.docker', '~/.kube', '~/.claude')
RANK = {'ok': 0, 'warn': 1, 'stop': 2}


def log(line):
    now = datetime.datetime.now()
    try:
        os.makedirs(LOG_DIR, exist_ok=True)
        with open(os.path.join(LOG_DIR, 'total_cap.log'), 'a', encoding='utf-8') as f:
            f.write('%s %s\n' % (now.strftime('%Y-%m-%dT%H:%M:%S'), line.replace('\n', ' ')[:400]))
    except OSError:
        pass    # 記録が書けなくても(満杯)、判じと知らせは止めぬ


def features():
    try:
        with open(os.path.join(ROOT, 'config/settings.yaml'), encoding='utf-8', errors='replace') as f:
            text = f.read()
    except OSError:
        return {}
    block = re.search(r'^features:[ \t]*\n((?:(?:[ \t#].*)?\n)*)', text + '\n', re.M)
    if not block:
        return {}
    return dict(re.findall(r'^  (total_cap(?:_warn_gb|_stop_gb)?):[ \t]*["\']?([A-Za-z0-9.-]*)', block.group(1), re.M))


def mode():
    v = features().get('total_cap', '')
    return v if v in ('on', 'observe') else 'off'


def lines():
    f = features()
    try:
        warn, stop = float(f['total_cap_warn_gb']), float(f['total_cap_stop_gb'])
    except (KeyError, ValueError):
        return DEFAULT_LINES
    return (warn, stop) if 0 < warn < stop else DEFAULT_LINES


def used_gb():
    """中の使用 (GB)。量れなければ None。"""
    try:
        if 'TOTAL_CAP_USED_GB' in os.environ:
            return float(os.environ['TOTAL_CAP_USED_GB'])
        v = os.statvfs(ROOT)
        return (v.f_blocks - v.f_bfree) * v.f_frsize / GIB
    except (OSError, ValueError):
        return None


def level_of(used, previous):
    warn, stop = lines()
    if used >= stop or (previous == 'stop' and used >= stop - HYSTERESIS_GB):
        return 'stop'
    if used >= warn or (previous in ('warn', 'stop') and used >= warn - HYSTERESIS_GB):
        return 'warn'
    return 'ok'


def message(level, previous, used, current_mode):
    warn, stop = lines()
    if level == 'unknown':
        return '総量の知らせ: 中の使用が量れません。新しい写しは止めていません。logs/total_cap/total_cap.log を見てください。'
    if level == 'stop':
        tail = ('足軽と軍師の新しい写し(clone・worktree・cp -r・local-scan)は止まります。'
                if current_mode == 'on' else '旗は observe なので、まだ何も止めていません。')
        return ('総量の上限: 中の使用が %.0fGB(止める線 %.0fGB を超えた)。%s片づけの後は自動で解けます。'
                '1 度だけ通す時: python3 scripts/total_cap.py allow <席> --reason <訳>' % (used, stop, tail))
    if previous == 'stop':
        return '総量の上限は解けた: 中の使用 %.0fGB(止める線 %.0fGB を下回った)。' % (used, stop)
    if level == 'warn':
        return ('総量の知らせ: 中の使用が %.0fGB(知らせる線 %.0fGB を超えた・止める線 %.0fGB)。'
                '溜まった置き場を片づけるか、閉じられる cmd を閉じてください。何も止めていません。' % (used, warn, stop))
    return '総量は知らせる線を下回った: 中の使用 %.0fGB。' % used


def lord_message(level, used):
    warn, stop = lines()
    if level == 'stop':
        return ('中の使用量が %.0fGB になり、止める線の %.0fGB を超えたので、新しい作業用コピー作りを止めています。'
                '片づけは陣で進めます。' % (used, stop))
    return ('中の使用量が %.0fGB になり、知らせる線の %.0fGB を超えました(まだ何も止めていません)。'
            '片づけは陣で進めます。' % (used, warn))


def send_lord(text):
    """殿へ ntfy 1 通。cwd は ROOT (ntfy.sh は外からの呼びを送らぬ)。"""
    try:
        r = subprocess.run(['bash', os.path.join(ROOT, 'scripts/ntfy.sh'), text], cwd=ROOT,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0


def notify_lord(level, used, current_mode, told, path, kept, now):
    """上の段へ越えた時だけ 1 度。段が下がれば控えも下げる。送れなければ控えを変えず、次の回に送り直す。"""
    if level == 'unknown':
        return
    key = 'lord' if current_mode == 'on' else 'lord_would'
    if RANK[level] > RANK.get(told.get(key), 0):
        text = lord_message(level, used)
        if current_mode != 'on':
            log('observe: 殿へ送る筈だった: ' + text)
        elif not notice_cap.may(path, 'lord', 'total_cap_' + level, now[:10], now[11:16], kept, '09:01'):
            return
        elif send_lord(text):
            notice_cap.sent(path, 'lord', 'total_cap_' + level, now[:10])
            log('殿へ知らせた: %s' % level)
        else:
            log('殿への知らせを送れぬ(次の回に送り直す): %s' % level)
            return
    told[key] = level


def vhdx_gb():
    try:
        return os.stat(os.environ.get('TOTAL_CAP_VHDX', VHDX)).st_size / GIB
    except OSError:
        return None


def record_hourly(used):
    """時が替わった最初の回に 1 行。書けなくても判じと知らせは止めぬ。"""
    now = os.environ.get('TOTAL_CAP_NOW') or datetime.datetime.now().isoformat(timespec='seconds')
    try:
        with open(os.path.join(LOG_DIR, 'hourly.tsv'), 'a+', encoding='utf-8') as f:
            f.seek(0)
            last = ''
            for last in f:
                pass
            if last[:13] != now[:13]:
                cells = ['-' if v is None else '%.1f' % v for v in (used, vhdx_gb())]
                f.write('%s\t%s\t%s\n' % (now, cells[0], cells[1]))
    except OSError as e:
        log('記録を書けぬ: %s' % type(e).__name__)


def send(text):
    try:
        r = subprocess.run(['bash', os.path.join(ROOT, 'scripts/inbox_write.sh'), 'karo', text, 'total_cap', 'total_cap'],
                           cwd=ROOT, capture_output=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0


def check(tell_lord=False):
    """量って、段が変わった時だけ知らせる。(段, 使用) を返す。tell_lord は回りの check だけ (hook は待たせぬ)。"""
    used = used_gb()
    current_mode = mode()
    os.makedirs(LOG_DIR, exist_ok=True)
    with open(os.path.join(LOG_DIR, 'lock'), 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        record_hourly(used)
        state_path = os.path.join(LOG_DIR, 'state')
        try:
            with open(state_path, encoding='utf-8') as f:
                state = json.load(f)
            previous = state['level']
            if previous not in ('ok', 'warn', 'stop', 'unknown'):
                previous = 'ok'
        except (OSError, ValueError, KeyError, TypeError):
            state, previous = {}, 'ok'
        told = {k: state[k] for k in ('lord', 'lord_would') if state.get(k) in ('ok', 'warn', 'stop')}
        level = 'unknown' if used is None else level_of(used, previous)
        saved = previous

        def save():
            try:
                with open(state_path + '.new', 'w', encoding='utf-8') as f:
                    json.dump(dict(told, level=saved, at=datetime.datetime.now().isoformat(timespec='seconds')), f)
                os.replace(state_path + '.new', state_path)
            except OSError:
                return False    # 残せなくても知らせは進む。上限は notice_cap (hook の呼びは刻の窓で送らぬ)
            return True

        now = os.environ.get('TOTAL_CAP_NOW') or datetime.datetime.now().isoformat(timespec='seconds')
        kept = save()    # 送る前に 1 度書いてみる
        saved = level
        # 量れない状態から戻った時は、線の下なら黙って戻す
        if level != previous and not (previous == 'unknown' and level == 'ok'):
            if not notice_cap.may(state_path, 'karo', 'total_cap_' + level, now[:10], now[11:16], kept,
                                  '09:01' if tell_lord else ''):
                saved = previous
            elif send(message(level, previous, used, current_mode)):
                notice_cap.sent(state_path, 'karo', 'total_cap_' + level, now[:10])
                log('%s -> %s used=%s' % (previous, level, 'x' if used is None else '%.1f' % used))
            else:
                log('知らせを送れぬ(次の回に送り直す): %s -> %s' % (previous, level))
                saved = previous

        save()    # 殿への送りで打ち切られても、家老への分は繰り返さぬ
        if tell_lord:
            notify_lord(level, used, current_mode, told, state_path, kept, now)
            save()
    return level, used


# ── 命令の字を読む ───────────────────────────────────────────
GIT_VALUE_OPTS = {'-C', '-c', '--git-dir', '--work-tree', '--namespace'}
WRAPPERS = {
    'env': {'-u', '-C', '-S'}, 'command': set(), 'builtin': set(), 'nice': {'-n'}, 'nohup': set(), 'exec': {'-a'},
    'stdbuf': set(), 'ionice': {'-c', '-n', '-p'}, 'setsid': set(), 'timeout': {'-s', '-k'}, 'time': set(),
    'flock': {'-w', '-E'}, 'xargs': {'-I', '-L', '-n', '-P', '-s', '-d', '-E', '-a'},
}
ASSIGN = re.compile(r'[A-Za-z_][A-Za-z0-9_]*=')


# rsync と cp の、次の語を値に取る選び (値を写し元と数えぬため)
VALUE_OPTS = {
    'cp': {'-S', '--suffix'},
    'rsync': {'-e', '--rsh', '--exclude', '--include', '--exclude-from', '--include-from', '-f', '--filter',
              '--rsync-path', '--chmod', '--chown', '--log-file', '--temp-dir', '-T', '-B', '--max-size', '--min-size'},
}
CLONE_VALUE_OPTS = {'-b', '--branch', '-c', '--config', '--depth', '-o', '--origin', '--reference', '-j', '--jobs',
                    '--template', '--separate-git-dir', '--filter', '-u', '--upload-pack', '--shallow-since'}
ARCHIVE_VALUE_OPTS = {'-o', '--output', '--prefix', '--format', '--mtime'}


# 印と記録の置き場。ここを「書く先」にする呼びだけを止める (読む・外へ写すは通す)
RECORD = re.compile(r'(^|/)logs/total_cap(/|$)')
RECORD_WRITE = 'logs/total_cap への書き込み'


def write_targets(head, words, lex):
    """cp・mv・ln・tee の書く先の語。"""
    operands, target, end, i = [], None, False, 0
    while i < len(words):
        t = lex.lit_text(words[i])
        if not end and t and t.startswith('-') and len(t) > 1:
            if t == '--':
                end = True
            elif head != 'tee' and t.startswith('--target-directory='):
                target = [('lit', t.split('=', 1)[1], False)]
            elif head != 'tee' and (t == '--target-directory' or re.fullmatch(r'-[a-su-zA-SU-Z]*t', t)):
                i += 1
                target = words[i] if i < len(words) else None
            elif head != 'tee' and re.match(r'-t.', t):
                target = [('lit', t[2:], False)]
            elif t in ('-S', '--suffix'):
                i += 1
        else:
            operands.append(words[i])
        i += 1
    if head == 'tee':
        return operands
    if target is not None:
        return [target]
    if head == 'ln' and len(operands) == 1:
        return [[('lit', '.', True)]]
    return operands[-1:] if len(operands) > 1 else []


def creators(command, cwd=None):
    """命令の中の、新しい写しを作る呼びと、印を書き換える呼びの名。([(名, 写し元)], [名]) を返す。
    写し元は ('paths', [路]) | ('repo', [clone の元]) | ('tree', dir, 版, [路の指し]) | ('block', 訳)。大きさはここでは量らない。"""
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'lib'))
    import worktree_path_lex as lex

    copies, tamper, inits, loops = [], [], [], []

    def in_record(word, st):
        r = lex.resolve(word, st)
        # 読めぬ変数は伏せ字にして、後ろの字で見る
        vals = [x[0] for x in r] if r else [''.join(x[1] if x[0] == 'lit' else '?' for x in word)]
        return any(RECORD.search(os.path.normpath(v if st.cwd is None else os.path.join(st.cwd, v))) for v in vals)

    def redirect(op, word, st):
        t = lex.lit_text(word)
        if '>' in op and not (op.endswith('&') and t is not None and re.fullmatch(r'\d+-?|-', t)):    # 2>&1 は file でない
            if in_record(word, st):
                tamper.append(RECORD_WRITE)
        return []

    def inner(text, st, depth):
        lex.analyze(text, st, run_cmd, depth, on_redir=redirect, walk_subs=True, heredoc_owner_only=True,
                    heredoc_closed_groups=True)

    def add(name, spec):
        copies.append((name, spec))

    def block(name, why='unreadable'):
        add(name, ('block', why))

    def expand(word, st):
        """語を路の字の list に。変数が読めぬ・命令の埋め込み・glob は None。"""
        r = lex.resolve(word, st)
        if r is None or not r or any(x[2] for x in r):
            return None
        return [x[0] for x in r]

    def under(path, st):
        if os.path.isabs(path):
            return os.path.realpath(path)
        return None if st.cwd is None else os.path.realpath(os.path.join(st.cwd, path))

    def times(words):
        """繰り返しの回数。写し元の語が繰り返しの変数を使うなら、その回数は路の list に入っている。分からねば None。"""
        used = {p[1] for w in words for p in w if p[0] == 'var'}
        n = 1
        for name, count in loops:
            if name not in used:
                if count is None:
                    return None
                n *= count
        return n

    def paths_of(words, st):
        out = []
        for w in words:
            vals = expand(w, st)
            if vals is None:
                return None
            for v in vals:
                full = under(v, st) if v else None
                if full is None:
                    return None
                out.append(full)
        n = times(words)
        return None if n is None or not out else out * min(n, 1000)

    def copy_cmd(head, words, st):
        """cp -r / rsync -a の写し元。"""
        name = head + ' -r'
        operands, target, k, plain = [], None, 0, False
        while k < len(words):
            a = lex.lit_text(words[k]) or ''
            if not plain and a == '--':
                plain = True
            elif not plain and a.startswith('-') and len(a) > 1:
                short = '' if a.startswith('--') else a[1:]
                follow = 'LH' if head == 'cp' else 'Lk'
                if any(c in short for c in follow) or a in ('--dereference', '--copy-links', '--copy-dirlinks',
                                                            '--copy-unsafe-links') or a.startswith('--files-from'):
                    return block(name)
                if head == 'cp' and (a == '-t' or a.startswith('--target-directory')):
                    target = True
                    if a in ('-t', '--target-directory'):
                        k += 1
                elif a in VALUE_OPTS[head]:
                    k += 1
            else:
                operands.append(words[k])
            k += 1
        sources = operands if target else operands[:-1]
        if not sources:
            return block(name)
        if head == 'rsync' and any(re.match(r'[^/]*:', lex.lit_text(w) or '') for w in operands):
            return block(name)
        found = paths_of(sources, st)
        add(name, ('block', 'unreadable') if found is None else ('paths', found))

    def git_dir(globals_, st):
        """git の -C を順に当てた dir。--git-dir などが在れば None。"""
        d, k = st.cwd, 0
        while k < len(globals_):
            a = lex.lit_text(globals_[k]) or ''
            if a == '-C':
                vals = expand(globals_[k + 1], st) if k + 1 < len(globals_) else None
                if vals is None or len(vals) != 1 or (d is None and not os.path.isabs(vals[0])):
                    return None
                d = os.path.join(d or '/', vals[0])
                k += 2
                continue
            if a.startswith(('--git-dir', '--work-tree', '--namespace')):
                return None
            k += 2 if a == '-c' else 1
        return None if d is None else os.path.realpath(d)

    def operands_of(words, value_opts):
        out, k, plain = [], 0, False
        while k < len(words):
            a = lex.lit_text(words[k]) or ''
            if not plain and a == '--':
                plain = True
            elif not plain and a.startswith('-') and len(a) > 1:
                if a in value_opts:
                    k += 1
            else:
                out.append(words[k])
            k += 1
        return out

    def archive_cmd(globals_, words, st):
        name = 'git archive'
        texts = [lex.lit_text(w) or '' for w in words]
        if any(a.startswith(('--remote', '--add-file', '--add-virtual-file')) for a in texts):
            return block(name)
        ops = operands_of(words, ARCHIVE_VALUE_OPTS)
        if len(ops) < 2:
            return block(name, 'whole')
        where = git_dir(globals_, st)
        rev, specs = expand(ops[0], st), []
        for w in ops[1:]:
            vals = expand(w, st)
            if vals is None:
                return block(name)
            specs += vals
        n = times(ops)
        if where is None or rev is None or len(rev) != 1 or n is None:
            return block(name)
        if any(s.startswith(':') or re.search(r'[*?\[]', s) for s in specs):
            return block(name, 'whole')
        for _ in range(min(n, 1000)):    # 繰り返しの回数だけ数える
            add(name, ('tree', where, rev[0], specs))

    def clone_cmd(globals_, words, st):
        name = 'git clone'
        ops = operands_of(words, CLONE_VALUE_OPTS)
        where = git_dir(globals_, st)
        source = expand(ops[0], st) if ops else None
        if not inits:
            return block(name, 'whole')
        n = times(ops[:1]) if ops else None
        if where is None or source is None or len(source) != 1 or n is None:
            return block(name)
        full = os.path.realpath(os.path.join(where, source[0]))
        if full not in inits:
            return block(name, 'whole')
        add(name, ('repo', [full] * min(n, 1000)))

    def git_cmd(words, st):
        texts = [lex.lit_text(w) or '' for w in words]
        k = 0
        while k < len(texts) and texts[k].startswith('-'):
            k += 2 if texts[k] in GIT_VALUE_OPTS else 1
        verb = texts[k] if k < len(texts) else ''
        globals_, rest = words[:k], words[k + 1:]
        if verb == 'clone':
            clone_cmd(globals_, rest, st)
        elif verb == 'archive':
            archive_cmd(globals_, rest, st)
        elif verb == 'worktree' and texts[k + 1:k + 2] == ['add']:
            block('git worktree add', 'whole')
        elif verb == 'init':
            where = git_dir(globals_, st)
            ops = operands_of(rest, {'-b', '--initial-branch', '--template', '--separate-git-dir'})
            vals = expand(ops[0], st) if ops else ['.']
            if where is not None and vals is not None:
                inits.extend(os.path.realpath(os.path.join(where, v)) for v in vals)

    def judge(words, st, depth):
        texts = [lex.lit_text(w) for w in words]
        i = 0
        while i < len(texts) and (texts[i] in lex.KEYWORDS or (texts[i] and ASSIGN.match(texts[i]))):
            i += 1
        hidden = False    # 引数が別の所から来る・dir が替わる包み
        while i < len(texts) and texts[i] is not None and os.path.basename(texts[i]) in WRAPPERS:
            name = os.path.basename(texts[i])
            i += 1
            hidden = hidden or name == 'xargs'
            while i < len(texts) and texts[i] is not None:
                if ASSIGN.match(texts[i]) and name == 'env':
                    i += 1
                elif texts[i].startswith('-') and len(texts[i]) > 1:
                    hidden = hidden or (name == 'env' and texts[i] in ('-C', '-S'))
                    i += 2 if texts[i] in WRAPPERS[name] else 1
                else:
                    break
            if name in ('timeout', 'flock') and i < len(texts):
                i += 1    # 秒数か錠の file
        if i >= len(texts) or texts[i] is None:
            return
        head = os.path.basename(texts[i])
        args = [t or '' for t in texts[i + 1:]]
        first = len(copies)
        if head in ('cp', 'mv', 'ln', 'tee') and any(in_record(w, st) for w in write_targets(head, words[i + 1:], lex)):
            tamper.append(RECORD_WRITE)
        if head in lex.SHELLS:
            for k, a in enumerate(args):
                if a.startswith('-') and not a.startswith('--') and 'n' in a:
                    return    # bash -n: 構文を見るだけで何も走らせぬ
                if a.startswith('-') and not a.startswith('--') and 'c' in a:
                    if k + 1 < len(args):
                        inner(args[k + 1], lex.State(st.cwd), depth + 1)
                    return
                if not a.startswith('-'):
                    judge(words[i + 1 + k:], st, depth)    # bash scripts/factory/local-scan ...
                    return
            return
        if head == 'eval':
            inner(' '.join(args), st, depth + 1)
        elif head.startswith('python') or head == 'total_cap.py':
            script = [a for a in ([head] if head == 'total_cap.py' else []) + args]
            if any(os.path.basename(a) == 'total_cap.py' for a in script) and 'allow' in args:
                tamper.append('total_cap.py allow')
        elif head == 'git':
            git_cmd(words[i + 1:], st)
        elif head == 'gh' and args[:2] == ['repo', 'clone']:
            block('gh repo clone', 'whole')
        elif head in ('cp', 'rsync'):
            short = ''.join(a[1:] for a in args if a.startswith('-') and not a.startswith('--'))
            letters = 'rRa' if head == 'cp' else 'ra'
            if any(c in short for c in letters) or '--recursive' in args or '--archive' in args:
                copy_cmd(head, words[i + 1:], st)
        elif head == 'local-scan':
            block('local-scan', 'whole')
        elif head == 'worktree.sh' and args[:1] == ['create']:
            block('worktree.sh create', 'whole')
        if hidden:
            copies[first:] = [(n, ('block', 'unreadable')) for n, _ in copies[first:]]

    def run_cmd(words, st, prev_op, depth):
        """代入・cd・for を同じ呼びの中で追ってから、1 つの命令を判じる。"""
        cond = prev_op == '||'
        i = 0
        while i < len(words) and lex.unq_text(words[i]) in lex.KEYWORDS:
            if lex.unq_text(words[i]) in ('while', 'until'):
                loops.append((None, None))
            i += 1
        rest = words[i:]
        if not rest:
            return []
        if lex.unq_text(rest[0]) == 'done':
            if loops:
                loops.pop()
            return []
        j = 0
        while j < len(rest) and lex.is_assign(rest[j]):
            j += 1
        if j == len(rest):
            for w in rest:
                lex.apply_assign(*lex.assign_value(w, st), st, cond)
            return []
        head = lex.lit_text(rest[j])
        base = os.path.basename(head) if head is not None else None
        after = rest[j + 1:]
        if base in ('cd', 'pushd'):
            lex.apply_cd(st, after, cond, os.path.realpath)
        elif base == 'popd':
            st.cwd = None
        elif base in lex.DECLS:
            for w in after:
                if lex.is_assign(w):
                    lex.apply_assign(*lex.assign_value(w, st), st, cond)
        elif base in ('unset', 'read', 'mapfile', 'readarray', 'getopts'):
            for w in after:
                t = lex.lit_text(w)
                if t and not t.startswith('-'):
                    st.vars[t] = None
        elif base == 'for':
            var = lex.lit_text(after[0]) if after else None
            vals = None
            if len(after) > 2 and lex.lit_text(after[1]) == 'in':
                found = [expand(w, st) for w in after[2:]]
                if all(v is not None for v in found):
                    vals = [x for v in found for x in v]
                    vals = vals if 0 < len(vals) <= 64 else None
            if var:
                st.vars[var] = vals
            loops.append((var, None if vals is None else len(vals)))
        else:
            judge(rest, st, depth)
        return []

    start = cwd or os.getcwd()
    inner(command, lex.State(os.path.realpath(start)), 0)
    return copies, tamper


def within(path, top):
    return path == top or path.startswith(top.rstrip('/') + '/')


def whole_mark(path):
    """.git が repo の丸ごとの印か。file で submodule を指す物だけは印でない (大きさで量る)。読めなければ印の側。"""
    try:
        if not stat.S_ISREG(os.lstat(path).st_mode):
            return True
        with open(path, encoding='utf-8') as f:
            text = f.read(4096)
    except (OSError, UnicodeDecodeError):
        return True
    return not (text.startswith('gitdir:') and '/modules/' in text and '/worktrees/' not in text)


def path_size(path, limit, deadline, repo_is_whole=True):
    """(大きさ, None) か (None, 訳)。link はたどらない。limit に届けば 'big'。
    repo_is_whole: .git そのものか、中に .git を持つ写し元は、大きさに依らず 'whole' (clone の元を量る時だけ外す)。"""
    closed = [os.path.realpath(os.path.expanduser(p)) for p in NO_WALK]
    if any(within(path, c) for c in closed):
        return None, 'closed'
    total, stack = 0, []
    if repo_is_whole and os.path.basename(path) == '.git' and whole_mark(path):
        return None, 'whole'
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return None, 'missing'
    except OSError:
        return None, 'unreadable'
    total = max(st.st_size, st.st_blocks * 512)
    if os.path.isdir(path):
        stack.append(path)
    try:
        while stack and total < limit:
            with os.scandir(stack.pop()) as entries:
                for e in entries:
                    if time.monotonic() > deadline:
                        return None, 'timeout'
                    if repo_is_whole and e.name == '.git' and whole_mark(e.path):
                        return None, 'whole'
                    s = e.stat(follow_symlinks=False)
                    total += max(s.st_size, s.st_blocks * 512)
                    if e.is_dir(follow_symlinks=False):
                        if e.path in closed:
                            return None, 'closed'
                        stack.append(e.path)
                    if total >= limit:
                        break
    except OSError:
        return None, 'unreadable'
    return (total, None) if total < limit else (None, 'big')


def tree_size(where, rev, specs, limit, deadline):
    """git の版の、名指した路の下の大きさ。全部の file が入る指し方は 'whole'。"""
    if any(within(where, os.path.realpath(os.path.expanduser(p))) for p in NO_WALK):
        return None, 'closed'

    def ls(args):
        left = deadline - time.monotonic()
        if left <= 0:
            raise subprocess.TimeoutExpired('git', 0)
        r = subprocess.run(['git', '-C', where, 'ls-tree', '-r', '-z'] + args, capture_output=True, timeout=left,
                           env=dict(os.environ, GIT_OPTIONAL_LOCKS='0'))
        if r.returncode != 0:
            raise OSError('ls-tree')
        return [x for x in r.stdout.split(b'\0') if x]

    try:
        if not os.path.isdir(where) or rev.startswith('-'):
            return None, 'missing'
        chosen = ls(['-l', rev, '--'] + specs)
        every = ls(['--name-only', '--full-tree', rev])
        total = sum(int(s) for s in (x.split(b'\t', 1)[0].split()[3] for x in chosen) if s != b'-')
    except subprocess.TimeoutExpired:
        return None, 'timeout'
    except (OSError, ValueError, IndexError):
        return None, 'missing'
    if not chosen:
        return None, 'missing'
    if len(chosen) >= len(every):
        return None, 'whole'
    return (total, None) if total < limit else (None, 'big')


def measure(copies):
    """1 つの呼びの写しを合わせて量る。(大きさ, None) = 通してよい小さな写し・(None, 訳) = 止める。"""
    try:
        budget = float(os.environ.get('TOTAL_CAP_MEASURE_SEC', MEASURE_SEC))
    except ValueError:
        budget = MEASURE_SEC
    deadline = time.monotonic() + budget
    total = 0
    for _, spec in copies:
        if spec[0] == 'block':
            return None, spec[1]
    for _, spec in copies:
        if spec[0] == 'tree':
            parts = [(tree_size, spec[1:], {})]
        else:
            parts = [(path_size, (p,), {'repo_is_whole': spec[0] == 'paths'}) for p in spec[1]]
        for fn, args, extra in parts:
            if time.monotonic() > deadline:
                return None, 'timeout'
            size, why = fn(*args, SMALL_BYTES - total, deadline, **extra)
            if why:
                return None, why
            total += size
    return total, None


def own_copies(seat, limit=5):
    """使い回せる自分の写し。置き場の直下と 1 段下・tmp の下だけを見る (歩き回らない)。"""
    found = []
    base = os.path.join(ROOT, '.work')
    for place in sorted(glob.glob(os.path.join(base, 'cmd*_%s*' % seat)), key=os.path.getmtime, reverse=True):
        for pattern in ('.git', '*/.git', 'tmp/*/.git'):
            for g in sorted(glob.glob(os.path.join(glob.escape(place), pattern))):
                found.append(os.path.relpath(os.path.dirname(g), ROOT))
                if len(found) >= limit:
                    return found
    return found


def pass_path(seat):
    return os.path.join(LOG_DIR, 'pass.' + seat)


def consume_pass(seat):
    """期限内の印が在れば使い切る (名を替える)。名を替えられた 1 回だけが通る。"""
    path = pass_path(seat)
    try:
        with open(path, encoding='utf-8') as f:
            until = datetime.datetime.fromisoformat(json.load(f)['until'])
        if until < datetime.datetime.now():
            return False
        os.rename(path, path + '.used')
    except (OSError, ValueError, KeyError, TypeError):
        return False
    return True


def allow(seat, minutes, reason):
    if not re.fullmatch(SEAT, seat) or not 1 <= minutes <= 120 or not reason.strip():
        print('打ち方: total_cap.py allow <ashigaru1〜7|gunshi> --reason <訳> [--minutes 1〜120]', file=sys.stderr)
        return 2
    os.makedirs(LOG_DIR, exist_ok=True)
    until = (datetime.datetime.now() + datetime.timedelta(minutes=minutes)).isoformat(timespec='seconds')
    with open(pass_path(seat), 'w', encoding='utf-8') as f:
        json.dump({'until': until, 'reason': reason}, f, ensure_ascii=False)
    log('印を出した seat=%s until=%s reason=%s' % (seat, until, reason))
    print('%s の新しい写しを 1 度だけ通す(%s まで)' % (seat, until))
    return 0


def hook():
    current = mode()
    if current == 'off':
        return 0
    seat = os.environ.get('TOTAL_CAP_SEAT', '')
    if not re.fullmatch(SEAT, seat):
        return 0
    try:
        payload = json.load(sys.stdin)
        command = (payload.get('tool_input') or {}).get('command') or ''
        copies, tamper = creators(command, payload.get('cwd'))
    except Exception as e:  # 読めない呼びは通す
        log('命令を読めぬので通す seat=%s: %s' % (seat, type(e).__name__))
        return 0
    if tamper:
        if current == 'on':
            print('総量の上限の印は家老だけが出します(%s)。避けずに家老へ知らせてください。' % tamper[0], file=sys.stderr)
            return 2
        log('WOULD-DENY seat=%s %s' % (seat, tamper[0]))
    if not copies:
        return 0
    level, used = check()
    if level != 'stop':
        return 0
    name = copies[0][0]
    try:
        size, why = measure(copies)
    except Exception as e:    # 量りの不具合は、量れないのと同じに扱う
        size, why = None, 'error ' + type(e).__name__
    if why is None:
        log('SMALL seat=%s %s used=%.1f size=%.1fMB' % (seat, name, used, size / 2 ** 20))
        return 0
    name = next((n for n, s in copies if s[0] == 'block'), name)
    if current != 'on':
        log('WOULD-DENY seat=%s %s used=%.1f why=%s' % (seat, name, used, why))
        return 0
    if consume_pass(seat):
        log('PASS seat=%s %s used=%.1f' % (seat, name, used))
        return 0
    log('DENY seat=%s %s used=%.1f why=%s' % (seat, name, used, why))
    have = own_copies(seat)
    print('総量の上限: 中の使用 %.0fGB が止める線 %.0fGB を超えているので、新しい写し(%s)は作れません(通るのは、100MB 未満と'
          '量れる小さな cp -r と git archive の一部だけ)。形を変えて避けずに、家老へ知らせてください。使い回せる自分の写し: %s。'
          '家老が通す時は、1 度だけの印(期限つき)を出します。'
          % (used, lines()[1], name, '・'.join(have) if have else '見当たらない'), file=sys.stderr)
    return 2


def main(argv):
    p = argparse.ArgumentParser(prog='total_cap.py')
    sub = p.add_subparsers(dest='cmd', required=True)
    sub.add_parser('check')
    sub.add_parser('status')
    sub.add_parser('hook')
    a = sub.add_parser('allow')
    a.add_argument('seat')
    a.add_argument('--reason', required=True)
    a.add_argument('--minutes', type=int, default=30)
    args = p.parse_args(argv)
    if args.cmd == 'allow':
        return allow(args.seat, args.minutes, args.reason)
    if args.cmd == 'status':
        used = used_gb()
        print('mode=%s used=%s warn=%.0f stop=%.0f' % ((mode(), 'x' if used is None else '%.1f' % used) + lines()))
        return 0
    if args.cmd == 'hook':
        return hook()
    if mode() != 'off':
        check(tell_lord=True)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
