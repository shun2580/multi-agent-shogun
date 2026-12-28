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

止めるのは、止める線を超えた時の、足軽と軍師の「新しい写しを作る呼び」だけ。量れない時は止めず、家老へ知らせる
(容量の守りで、境界ではない。量りの不具合で陣の手を止めない)。
命令の字だけを見る事故防止の層。script や試験の中で作る写しは見えない。

環境変数 (試験の差替口): TOTAL_CAP_ROOT・TOTAL_CAP_USED_GB (数でなければ「量れない」)・TOTAL_CAP_SEAT・
TOTAL_CAP_VHDX・TOTAL_CAP_NOW。
"""
import argparse
import datetime
import fcntl
import glob
import json
import os
import re
import subprocess
import sys

ROOT = os.environ.get('TOTAL_CAP_ROOT') or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOG_DIR = os.path.join(ROOT, 'logs/total_cap')
GIB = 2 ** 30
VHDX = '/mnt/c/WSL/Ubuntu/ext4.vhdx'     # 読むだけ (大きさ)
# B = 片づけの後の中の使用(GB は 1024 が底)。B が変わったらここだけを替える(2 回目の消しの後の df の値)。
BASE_GB = 50
DEFAULT_LINES = (BASE_GB + 30, BASE_GB + 60)   # 知らせる線・止める線
HYSTERESIS_GB = 2          # 線の際で知らせと解除を繰り返さぬための幅
SEAT = r'(?:ashigaru[1-7]|gunshi)'
RANK = {'ok': 0, 'warn': 1, 'stop': 2}


def log(line):
    os.makedirs(LOG_DIR, exist_ok=True)
    now = datetime.datetime.now()
    with open(os.path.join(LOG_DIR, 'total_cap.log'), 'a', encoding='utf-8') as f:
        f.write('%s %s\n' % (now.strftime('%Y-%m-%dT%H:%M:%S'), line.replace('\n', ' ')[:400]))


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


def notify_lord(level, used, current_mode, told):
    """上の段へ越えた時だけ 1 度。段が下がれば控えも下げる。送れなければ控えを変えず、次の回に送り直す。"""
    if level == 'unknown':
        return
    key = 'lord' if current_mode == 'on' else 'lord_would'
    if RANK[level] > RANK.get(told.get(key), 0):
        text = lord_message(level, used)
        if current_mode != 'on':
            log('observe: 殿へ送る筈だった: ' + text)
        elif send_lord(text):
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
        saved = level
        # 量れない状態から戻った時は、線の下なら黙って戻す
        if level != previous and not (previous == 'unknown' and level == 'ok'):
            if send(message(level, previous, used, current_mode)):
                log('%s -> %s used=%s' % (previous, level, 'x' if used is None else '%.1f' % used))
            else:
                log('知らせを送れぬ(次の回に送り直す): %s -> %s' % (previous, level))
                saved = previous

        def save():
            with open(state_path + '.new', 'w', encoding='utf-8') as f:
                json.dump(dict(told, level=saved, at=datetime.datetime.now().isoformat(timespec='seconds')), f)
            os.replace(state_path + '.new', state_path)

        save()    # 殿への送りで打ち切られても、家老への分は繰り返さぬ
        if tell_lord:
            notify_lord(level, used, current_mode, told)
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


def creators(command):
    """命令の中の、新しい写しを作る呼びの名と、印を書き換える呼びの名。(写し, 印) の 2 つの list。"""
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'lib'))
    import worktree_path_lex as lex

    copies, tamper = [], []

    def inner(text, st, depth):
        lex.analyze(text, st, run_cmd, depth, walk_subs=True, heredoc_owner_only=True)

    def judge(words, st, depth):
        texts = [lex.lit_text(w) for w in words]
        i = 0
        while i < len(texts) and (texts[i] in lex.KEYWORDS or (texts[i] and ASSIGN.match(texts[i]))):
            i += 1
        while i < len(texts) and texts[i] is not None and os.path.basename(texts[i]) in WRAPPERS:
            name = os.path.basename(texts[i])
            i += 1
            while i < len(texts) and texts[i] is not None:
                if ASSIGN.match(texts[i]) and name == 'env':
                    i += 1
                elif texts[i].startswith('-') and len(texts[i]) > 1:
                    i += 2 if texts[i] in WRAPPERS[name] else 1
                else:
                    break
            if name in ('timeout', 'flock') and i < len(texts):
                i += 1    # 秒数か錠の file
        if i >= len(texts) or texts[i] is None:
            return
        head = os.path.basename(texts[i])
        args = [t or '' for t in texts[i + 1:]]
        if head in lex.SHELLS:
            for k, a in enumerate(args):
                if a.startswith('-') and not a.startswith('--') and 'n' in a:
                    return    # bash -n: 構文を見るだけで何も走らせぬ
                if a.startswith('-') and not a.startswith('--') and 'c' in a:
                    if k + 1 < len(args):
                        inner(args[k + 1], st, depth + 1)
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
            k = 0
            while k < len(args) and args[k].startswith('-'):
                k += 2 if args[k] in GIT_VALUE_OPTS else 1
            sub = args[k] if k < len(args) else ''
            if sub == 'clone':
                copies.append('git clone')
            elif sub == 'archive':
                copies.append('git archive')
            elif sub == 'worktree' and args[k + 1:k + 2] == ['add']:
                copies.append('git worktree add')
        elif head == 'gh' and args[:2] == ['repo', 'clone']:
            copies.append('gh repo clone')
        elif head in ('cp', 'rsync'):
            short = ''.join(a[1:] for a in args if a.startswith('-') and not a.startswith('--'))
            letters = 'rRa' if head == 'cp' else 'ra'
            if any(c in short for c in letters) or '--recursive' in args or '--archive' in args:
                copies.append(head + ' -r')
        elif head == 'local-scan':
            copies.append('local-scan')
        elif head == 'worktree.sh' and args[:1] == ['create']:
            copies.append('worktree.sh create')

    def run_cmd(words, st, prev_op, depth):
        judge(words, st, depth)
        return []

    inner(command, lex.State(os.getcwd()), 0)
    if re.search(r'>[ \t]*[^ \t;|&]*logs/total_cap/|(^|[;&|][ \t]*)(tee|mv|cp|ln)[ \t][^;|&]*logs/total_cap/', command):
        tamper.append('logs/total_cap への書き込み')
    return copies, tamper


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
        copies, tamper = creators(command)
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
    if current != 'on':
        log('WOULD-DENY seat=%s %s used=%.1f' % (seat, copies[0], used))
        return 0
    if consume_pass(seat):
        log('PASS seat=%s %s used=%.1f' % (seat, copies[0], used))
        return 0
    log('DENY seat=%s %s used=%.1f' % (seat, copies[0], used))
    have = own_copies(seat)
    print('総量の上限: 中の使用 %.0fGB が止める線 %.0fGB を超えているので、新しい写し(%s)は作れません。'
          '形を変えて避けずに、家老へ知らせてください。使い回せる自分の写し: %s。'
          '家老が通す時は、1 度だけの印(期限つき)を出します。'
          % (used, lines()[1], copies[0], '・'.join(have) if have else '見当たらない'), file=sys.stderr)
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
