#!/usr/bin/env python3
"""日ごとの使用の記録と、増えの数え(cmd_541)。読んで書くだけで、何も消さない・止めない。

使い方:
  usage_daily.py            旗 features.usage_daily が on で、今日の記録が無ければ測る
  usage_daily.py --force    旗を見ずに測る(手で元の値を取る時)
  usage_daily.py --table    近い 14 日分の使用と仮想ディスクの表を出す(測らない)
旗 features.growth_notice が on なら、毎日の記録を数日でならした増えも見る(cmd_541・殿の命 factory297):
近い 3 日の df の使用の増えを記録の刻の差で割り、1 日 0.2GB を超えたら殿へ ntfy、家老の inbox へ 1 通(内訳の紙は
queue/reports/usage_growth_avg_<日>.md)。3 日に 1 度まで。数え始めは旗を on にして初めて走った日(logs/usage_daily/growth_since と
logs/usage_growth_since の 2 か所に残し、片方が消えれば戻して家老へ知らせる)。今日の記録が取れない・読めない時は家老へ 1 日 1 通、
続けて 2 日なら殿へ 1 通。走らなかった時は scripts/job_watch.py の役。
記録は logs/usage_daily/<日>.tsv。頭の行には Docker の仮想ディスクの大きさ・中の使用(docker system df の
4 つの字。10 進の単位を byte に直す)・Go の部品 2 か所の量も書く。読めない物は「読めない」と書き、0 にしない。
知らせの線は scripts/storage_notice.sh がこの記録を読んで判じる。前の記録から df の使用が 10GB(1GB=1024 の 3 乗)以上増えていたら
queue/reports/usage_growth_<日>.md を書き、家老の inbox へ 1 通。
送る文は logs/usage_daily/<日>.unsent に置き、送れたら .sent に名を替える。.unsent が残っていれば次の走りで送る。
.sent の在る日の紙は、測り直しても 2 度は送らない。
終了コード: 0=済んだ(旗 off・今日の分が在る を含む) / 1=知らせを出せなかった / 2=使い方の誤り / 3=錠が取れない
"""
import argparse
import datetime
import fcntl
import fnmatch
import glob
import os
import re
import stat
import subprocess
import sys
import time
import traceback

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import notice_cap  # noqa: E402

GB = 1024 ** 3
THRESHOLD = 10 * GB
TOP = 10
TABLE_DAYS = 14
# 増えの知らせ(growth_notice)。線は 1 日 0.2GB = 1/GROWTH_PER_DAY GB
GROWTH_PER_DAY = 5
GROWTH_WINDOW = 3     # 何日前の記録と比べるか
GROWTH_AGAIN = 3      # 続いている間、次に知らせるまでの日数
MISSING_LORD = 2      # 記録の取れない日がこの数だけ続いたら殿へ
# 中を歩かない置き場(home の直下)。大きさも数えない
SECRET_DIRS = ('.ssh', '.config', '.gnupg', '.aws', '.azure', '.docker', '.kube')
# 名が資格情報らしい file は stat もしない
SECRET_FILES = ('.env', '.env.*', '*.env', '*.env.bak', 'secrets.env', '*.pem', '*.key', 'id_rsa*', 'id_ed25519*',
                '.npmrc', '.netrc', '.git-credentials', '.claude.json*', '.credentials.json', 'credentials',
                'credentials.json', 'auth.json', 'oauth_creds.json')
CMD_SEAT = re.compile(r'^cmd_?(\d+)(?:_(ashigaru[1-7]|gunshi|karo|shogun))?')
UNKNOWN = '読めない'
DOCKER_VHDX = '/mnt/c/Users/*/AppData/Local/Docker/wsl/disk/docker_data.vhdx'
DOCKER_TYPES = {'Images': 'docker_images_bytes', 'Containers': 'docker_containers_bytes',
                'Local Volumes': 'docker_volumes_bytes', 'Build Cache': 'docker_build_cache_bytes'}
DOCKER_UNIT = {'B': 1, 'kB': 10 ** 3, 'MB': 10 ** 6, 'GB': 10 ** 9, 'TB': 10 ** 12}
DOCKER_SIZE = re.compile(r'^([0-9]+(?:\.[0-9]+)?)(B|kB|MB|GB|TB)$')
GO_PLACES = {'go_workspace_mod_bytes': 'go-workspace/pkg/mod', 'go_home_mod_bytes': 'go/pkg/mod'}


def features_flag(settings, name):
    """features: の下の 1 行だけを読む。読めない・無い・未知の値は off。"""
    inside = False
    try:
        with open(settings, encoding='utf-8') as f:
            for line in f:
                if re.match(r'^features:\s*(#.*)?$', line):
                    inside = True
                elif inside and re.match(r'^\S', line) and not line.startswith('#'):
                    inside = False
                elif inside:
                    m = re.match(r'^\s+%s:\s*["\']?([A-Za-z]+)["\']?\s*(#.*)?$' % name, line)
                    if m:
                        return 'on' if m.group(1) == 'on' else 'off'
    except (OSError, UnicodeDecodeError):
        pass
    return 'off'


class Places:
    """路 → 置き場の名。.work・worktrees・.cache・.claude・projects は直下の 1 段ごと。"""

    def __init__(self, root, home, top):
        self.top = top
        self.split = [(os.path.join(root, '.work'), '.work'), (os.path.join(home, 'worktrees'), '~/worktrees'),
                      (os.path.join(home, '.cache'), '~/.cache'), (os.path.join(home, '.claude'), '~/.claude'),
                      (os.path.join(home, 'projects'), '~/projects')]
        self.root = root
        self.home = home

    def name(self, path, is_dir):
        if path == self.root or path.startswith(self.root + os.sep):
            work = os.path.join(self.root, '.work')
            if not (path == work or path.startswith(work + os.sep)):
                return '本陣(.work の外)'
        for base, label in self.split:
            if path == base:
                return label + '/(直下)'
            if path.startswith(base + os.sep):
                rest = path[len(base) + 1:].split(os.sep)
                if len(rest) == 1 and not is_dir:
                    return label + '/(直下)'
                return label + '/' + rest[0]
        if path == self.home or path.startswith(self.home + os.sep):
            rest = path[len(self.home) + 1:].split(os.sep)
            if path == self.home or (len(rest) == 1 and not is_dir):
                return '~/(直下)'
            return '~/' + rest[0]
        rest = os.path.relpath(path, self.top).split(os.sep)
        if rest[0] == '.' or (len(rest) == 1 and not is_dir):
            return '/(直下)'
        if rest[0] == 'var' and len(rest) > 1:
            return '/var/' + rest[1]
        return '/' + rest[0]


def docker_sizes():
    """docker system df の字から 4 つの量(読むだけ)。答えない・形が違う物は「読めない」。"""
    out = dict.fromkeys(DOCKER_TYPES.values(), UNKNOWN)
    command = os.environ.get('USAGE_DAILY_DOCKER') or 'docker'  # 試験用
    try:
        r = subprocess.run([command, 'system', 'df', '--format', '{{.Type}}\t{{.Size}}'],
                           capture_output=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return out
    if r.returncode != 0:
        return out
    for line in r.stdout.decode('utf-8', 'replace').splitlines():
        name, _, size = line.partition('\t')
        m = DOCKER_SIZE.match(size.strip())
        if name in DOCKER_TYPES and m:
            out[DOCKER_TYPES[name]] = int(round(float(m.group(1)) * DOCKER_UNIT[m.group(2)]))
    return out


def docker_vhdx_bytes():
    found = []
    for path in glob.glob(os.environ.get('USAGE_DAILY_DOCKER_VHDX') or DOCKER_VHDX):  # 試験用
        try:
            found.append(os.stat(path).st_size)
        except OSError:
            pass
    return max(found) if found else UNKNOWN


def walk(root, home, top, watch=None):
    """置き場ごとの使っている bytes(block の分)。同じ inode は 1 度だけ。別の disk へは入らない。
    watch={鍵: 路} の路の中の量も同じ歩きで数え、watch の値を bytes か「読めない」に替える。"""
    watch = {} if watch is None else watch
    targets = {key: os.path.realpath(path) for key, path in watch.items()}
    inside = dict.fromkeys(targets, 0)
    met, broken = set(), set()
    places = Places(root, home, top)
    sizes, seen, done = {}, set(), set()
    unreadable = 0
    dev = os.lstat(top).st_dev
    skip = {os.path.join(home, d) for d in SECRET_DIRS}
    work = os.path.join(root, '.work')
    # 同じ inode を持つ物は先に歩いた置き場の分になる。元の repo を写しより先に歩く
    order = [(root, {work}), (os.path.join(home, 'projects'), set()), (os.path.join(home, 'worktrees'), set()),
             (work, set()), (top, set())]

    def add(path, st):
        is_dir = stat.S_ISDIR(st.st_mode)
        if not is_dir and st.st_nlink > 1:
            if (st.st_dev, st.st_ino) in seen:
                return
            seen.add((st.st_dev, st.st_ino))
        key = places.name(path, is_dir)
        sizes[key] = sizes.get(key, 0) + st.st_blocks * 512
        for name, target in targets.items():
            if path == target or path.startswith(target + os.sep):
                inside[name] += st.st_blocks * 512
                met.add(name)

    for start, later in order:
        try:
            st = os.lstat(start)
        except OSError:
            continue
        if start in done or not stat.S_ISDIR(st.st_mode) or st.st_dev != dev:
            continue
        add(start, st)
        stack = [start]
        while stack:
            current = stack.pop()
            done.add(current)
            try:
                with os.scandir(current) as it:
                    entries = sorted(it, key=lambda e: e.name)
            except FileNotFoundError:
                continue
            except OSError:
                unreadable += 1
                broken.update(n for n, t in targets.items() if current == t or current.startswith(t + os.sep))
                continue
            for e in entries:
                if e.path in done or e.path in skip or e.path in later:
                    continue
                if any(fnmatch.fnmatchcase(e.name, p) for p in SECRET_FILES) and not e.is_dir(follow_symlinks=False):
                    continue
                try:
                    st = e.stat(follow_symlinks=False)
                except OSError:
                    continue
                if st.st_dev != dev:
                    continue
                add(e.path, st)
                if stat.S_ISDIR(st.st_mode):
                    stack.append(e.path)
    for name, target in targets.items():
        try:
            os.lstat(target)
        except FileNotFoundError:
            watch[name] = 0  # 置き場が無いのは 0
            continue
        except OSError:
            watch[name] = UNKNOWN
            continue
        # 在るのに歩きが届かなかった(別の disk・読めない親)物と、中に読めない dir が在る物は数えたと言わない
        watch[name] = inside[name] if name in met and name not in broken else UNKNOWN
    return sizes, unreadable


def used_bytes(top):
    forced = os.environ.get('USAGE_DAILY_DF_USED')  # 試験用
    if forced:
        return int(forced)
    v = os.statvfs(top)
    return (v.f_blocks - v.f_bfree) * v.f_frsize


def clean(name):
    return name.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')


def write_record(path, head, sizes):
    with open(path, 'w', encoding='utf-8', errors='replace') as f:
        for k, v in head:
            f.write('# %s=%s\n' % (k, v))
        f.write('place\tbytes\tcmd\tseat\n')
        for name, size in sorted(sizes.items(), key=lambda x: (-x[1], x[0])):
            m = CMD_SEAT.match(name.split('/')[-1]) if name.startswith(('.work/', '~/worktrees/')) else None
            f.write('%s\t%d\t%s\t%s\n' % (clean(name), size, 'cmd_' + m.group(1) if m else '-',
                                          (m.group(2) if m else None) or '-'))
        f.write('# complete=yes\n')


def read_record(path):
    """書き終わりの印が無い・形が違う記録は None。"""
    head, rows = {}, {}
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            for line in f:
                line = line.rstrip('\n')
                if line.startswith('# '):
                    k, _, v = line[2:].partition('=')
                    head[k] = v
                elif line and not line.startswith('place\t'):
                    name, size, cmd, seat = line.split('\t')
                    rows[name] = (int(size), cmd, seat)
        if head.get('complete') != 'yes':
            return None
        head['date'] = datetime.date.fromisoformat(head['date'])
        head['used_bytes'] = int(head['used_bytes'])
        head['vhdx_bytes'] = None if head['vhdx_bytes'] == '-' else int(head['vhdx_bytes'])
    except (OSError, ValueError, KeyError):
        return None
    return head, rows


def records(state):
    out = []
    for path in sorted(glob.glob(os.path.join(state, '????-??-??.tsv'))):
        r = read_record(path)
        if r and os.path.basename(path) == '%s.tsv' % r[0]['date']:
            out.append(r)
    return out


def gb(n):
    return '-' if n is None else '%.2f' % (n / GB)


def signed(n):
    return '-' if n is None else '%+.2f' % (n / GB)


def cell(head, *keys):
    """記録の頭の値の和を GB の字に。鍵の無い古い記録は -、1 つでも数でなければ 読めない。"""
    if any(k not in head for k in keys):
        return '-'
    values = [head[k] for k in keys]
    if not all(v.isdigit() for v in values):
        return UNKNOWN
    return gb(sum(int(v) for v in values))


def table(state):
    print('日\tdf の使用 GB\t仮想ディスク GB\t前の記録との差 GB\t何日分\t1 日あたり GB'
          '\tDocker の仮想ディスク GB\tDocker の中の使用 GB\tGo の部品 GB')
    every = records(state)
    for i in range(max(0, len(every) - TABLE_DAYS), len(every)):
        head = every[i][0]
        if i:
            days = (head['date'] - every[i - 1][0]['date']).days
            diff = head['used_bytes'] - every[i - 1][0]['used_bytes']
            tail = (signed(diff), str(days), signed(diff / days))
        else:
            tail = ('-', '-', '-')
        extra = (cell(head, 'docker_vhdx_bytes'), cell(head, *DOCKER_TYPES.values()), cell(head, *GO_PLACES))
        print('\t'.join((str(head['date']), gb(head['used_bytes']), gb(head['vhdx_bytes'])) + tail + extra))


def paper(prev, now):
    (ph, pr), (nh, nr) = prev, now
    days = (nh['date'] - ph['date']).days
    grown = nh['used_bytes'] - ph['used_bytes']
    diff = {n: nr.get(n, (0, '-', '-'))[0] - pr.get(n, (0, '-', '-'))[0] for n in set(pr) | set(nr)}
    up = sorted((n for n in diff if diff[n] > 0), key=lambda n: (-diff[n], n))[:TOP]
    gone = sorted((n for n in pr if n not in nr), key=lambda n: (diff[n], n))[:TOP]
    by_cmd = {}
    for n, d in diff.items():
        cmd = (nr.get(n) or pr.get(n))[1]
        by_cmd[cmd] = by_cmd.get(cmd, 0) + d
    v = None
    if nh['vhdx_bytes'] is not None and ph['vhdx_bytes'] is not None:
        v = nh['vhdx_bytes'] - ph['vhdx_bytes']
    out = ['# 使用の増え %s' % nh['date'], '', 'GB は 1024 を底にします。', '',
           '- 比べた記録: %s(%s)→ %s(%s)。**%d 日分**です。' % (ph['date'], ph.get('time', '-'), nh['date'], nh.get('time', '-'), days),
           '- df の使用: %s → %s GB。間の合計 **%s GB**・1 日あたり %s GB。' % (gb(ph['used_bytes']), gb(nh['used_bytes']), signed(grown), signed(grown / days)),
           '- 仮想ディスク: %s → %s GB(%s GB)。' % (gb(ph['vhdx_bytes']), gb(nh['vhdx_bytes']), signed(v))]
    if days > 1:
        out.append('- 間の %d 日は記録がありません。どの日に増えたかは分かりません。' % (days - 1))
    out += ['', '## 増やした置き場(上から %d 個まで)' % TOP, '',
            '| 順 | 置き場 | cmd | 席 | 増え GB | 今の大きさ GB | 前の記録 |', '|---|---|---|---|---|---|---|']
    for i, n in enumerate(up, 1):
        out.append('| %d | `%s` | %s | %s | %s | %s | %s |' % (i, n.replace('|', '/').replace('`', "'"), nr[n][1], nr[n][2], signed(diff[n]),
                                                          gb(nr[n][0]), '在る' if n in pr else '無し(新しい名)'))
    out += ['', '## cmd ごとの増え減り', '', '| cmd | GB |', '|---|---|']
    for c in sorted(by_cmd, key=lambda c: (-by_cmd[c], c)):
        if abs(by_cmd[c]) >= GB / 100:
            out.append('| %s | %s |' % ('cmd でない置き場' if c == '-' else c, signed(by_cmd[c])))
    if gone:
        out += ['', '## 無くなった置き場(名が替わった物は、上の表に新しい名で出ます)', '', '| 置き場 | 前の大きさ GB |', '|---|---|']
        out += ['| `%s` | %s |' % (n.replace('|', '/').replace('`', "'"), gb(pr[n][0])) for n in gone]
    out += ['', '置き場の増え減りの和は %s GB です。df の差との違いは、歩かない置き場(秘密の置き場・読めない所)と測りの間の書き込みの分です。' % signed(sum(diff.values())),
            '歩かなかった(読めない)dir は %s 個です。' % nh.get('unreadable_dirs', '-')]
    return '\n'.join(out) + '\n'


def send_pending(root, state):
    """送れていない知らせを送る。送れたら印の名を .sent に替える(何も消さない)。1 つでも残れば 1。"""
    rc = 0
    for mark in sorted(glob.glob(os.path.join(glob.escape(state), '????-??-??.unsent'))):
        try:
            with open(mark, encoding='utf-8', errors='replace') as f:
                text = f.read().strip()
            ok = subprocess.run(['bash', os.path.join(root, 'scripts', 'inbox_write.sh'), 'karo', text, 'info', 'usage_daily'],
                                capture_output=True, timeout=120).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            ok = False
        if ok:
            os.replace(mark, mark[:-len('.unsent')] + '.sent')
        else:
            print('usage_daily: 家老の inbox へ書けなかった(次の回に送る。印は %s)' % mark)
            rc = 1
    return rc


def read_text(path):
    """1 行の控え。無い・読めない時は ''。"""
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            return f.read(200).strip()
    except OSError:
        return ''


def write_text(path, text):
    """控えを書く。書けなければ字を出すだけ(知らせは止めない)。"""
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path + '.partial', 'w', encoding='utf-8') as f:
            f.write(text + '\n')
        os.replace(path + '.partial', path)
    except OSError as e:
        print('usage_daily: 控えを書けない: %s(%s)' % (path, type(e).__name__))


def as_date(text):
    try:
        return datetime.date.fromisoformat(text)
    except ValueError:
        return None


def send(root, who, text, mark, kind, today):
    """who='lord' は ntfy、'karo' は inbox。控え mark が書けない時は、scripts/notice_cap.py の 2 つ目の控えで
    同じ日の重ねを止める(止めた回は、送れた扱い)。"""
    day = str(today)
    if not notice_cap.may(mark, who, kind, day, time.strftime('%H:%M')):
        return True
    if who == 'lord':
        command = ['bash', os.path.join(root, 'scripts', 'ntfy.sh'), text]
    else:
        command = ['bash', os.path.join(root, 'scripts', 'inbox_write.sh'), 'karo', text, 'info', 'usage_daily']
    try:
        ok = subprocess.run(command, cwd=root, stdin=subprocess.DEVNULL, capture_output=True, timeout=120).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        ok = False
    if ok:
        notice_cap.sent(mark, who, kind, day)
    else:
        print('usage_daily: %s へ知らせを送れなかった(次の回に送る)' % ('殿' if who == 'lord' else '家老'))
    return ok


def due(mark, today, again):
    """前に送れた日から again 日たった(送った事が無い・控えが読めない時も)。"""
    last = as_date(read_text(mark))
    return last is None or (today - last).days >= again


def since_copies(root, state):
    """数え始めの日の控え 2 か所。"""
    return [os.path.join(state, 'growth_since'), os.path.join(root, 'logs', 'usage_growth_since')]


def growth_off(root, state):
    """旗が off の間の走り。数え始めの控えが在れば off と書き、次に on にした日から数え直す。"""
    for path in since_copies(root, state):
        if os.path.exists(path) and read_text(path) != 'off':
            write_text(path, 'off')


def growth_since(root, state, today):
    """数え始めの日。2 か所の片方でも消えた・壊れた時は、残った日(無ければ今日)に戻して家老へ知らせる。"""
    paths = since_copies(root, state)
    texts = [read_text(p) for p in paths]
    note = os.path.join(state, 'growth_since_lost')
    if 'off' in texts or not any(os.path.exists(p) for p in paths):
        since = today  # 初めて、か、旗を on にし直した
    else:
        good = [d for d in map(as_date, texts) if d and d <= today]
        since = min(good) if good else today
        if len(good) < len(paths):
            write_text(note, '増えの知らせの数え始めの日の控えが消えたか壊れていた。数え始めを %s にして続ける(控えは '
                             'logs/usage_daily/growth_since と logs/usage_growth_since)' % since)
    for path, text in zip(paths, texts):
        if text != str(since):
            write_text(path, str(since))
    return since


def moment(head):
    """記録を取った刻。読めなければ None。"""
    try:
        return datetime.datetime.combine(head['date'], datetime.time.fromisoformat(head.get('time', '')))
    except ValueError:
        return None


def top_place(prev, now):
    grown = {n: row[0] - prev[1].get(n, (0,))[0] for n, row in now[1].items()}
    name = min(grown, key=lambda n: (-grown[n], n), default=None)
    if name is None or grown[name] <= 0:
        return '分かりません(数えられない所の増えです)'
    return '%s で +%.2fGB' % (clean(name), grown[name] / GB)


def growth_missing(root, state, today):
    """今日の記録が取れない・読めない。家老へ 1 日 1 通、続けて MISSING_LORD 日なら殿へ 1 通。"""
    path = os.path.join(state, 'growth_missing')
    fields = read_text(path).split()
    count, last, told = 0, None, '-'
    if len(fields) == 3 and fields[0].isdigit():
        count, last, told = int(fields[0]), as_date(fields[1]), fields[2]
    if last != today:
        count += 1
    ok = True
    mark = os.path.join(state, 'growth_missing_karo')
    if due(mark, today, 1):
        if send(root, 'karo', '使用の記録が今日(%s)は取れないか読めない(続けて %d 日)。増えの知らせを判じられない。'
                              'logs/schedule_daily/schedule_daily.log を見よ' % (today, count), mark, 'growth_missing', today):
            write_text(mark, str(today))
        else:
            ok = False
    if count >= MISSING_LORD and told != 'told':
        if send(root, 'lord', '済んだこと: 容量の記録が %d 日続けて取れていないのを見つけました(増えていても分かりません)。\n'
                              '頼むこと: いまはありません。陣が直します。\n急ぎ: ありません。' % count, path, 'growth_missing', today):
            told = 'told'
        else:
            ok = False
    write_text(path, '%d %s %s' % (count, today, told))
    return ok


def growth_over(root, state, today, since, now):
    """近い GROWTH_WINDOW 日の 1 日あたりの増えが線を超えていれば知らせる。"""
    edge = today - datetime.timedelta(days=GROWTH_WINDOW)
    old = [r for r in records(state) if since <= r[0]['date'] <= edge and moment(r[0])]
    if not old:
        return True  # 記録がまだ GROWTH_WINDOW 日分たまっていない
    prev = old[-1]
    seconds = int((moment(now[0]) - moment(prev[0])).total_seconds())
    grown = now[0]['used_bytes'] - prev[0]['used_bytes']
    # grown / (seconds / 86400) > GB / GROWTH_PER_DAY を整数で。ちょうどは超えない
    if grown * 86400 * GROWTH_PER_DAY <= GB * seconds:
        return True
    days = seconds / 86400
    lord = os.path.join(state, 'growth_sent_lord')
    karo = os.path.join(state, 'growth_sent_karo')
    ok = True
    if due(lord, today, GROWTH_AGAIN):
        if send(root, 'lord', '済んだこと: 容量が直近 %.1f 日の平均で 1 日 %.2fGB 増えているのを見つけました(知らせの線は 1 日 0.2GB。'
                              'いちばん増えた置き場: %s)。\n頼むこと: いまはありません。陣が内訳を見ます。\n急ぎ: ありません。'
                              % (days, grown / days / GB, top_place(prev, now)), lord, 'growth_over', today):
            write_text(lord, str(today))
        else:
            ok = False
    if due(karo, today, GROWTH_AGAIN):
        name = 'queue/reports/usage_growth_avg_%s.md' % today
        try:
            os.makedirs(os.path.join(root, 'queue', 'reports'), exist_ok=True)
            with open(os.path.join(root, name), 'w', encoding='utf-8', errors='replace') as f:
                f.write(paper(prev, now))
        except OSError:
            name = '書けなかった(logs/usage_daily/ の %s と %s を比べよ)' % (prev[0]['date'], today)
        if send(root, 'karo', '使用が %.1f 日の平均で 1 日 %s GB 増えた(線 0.2GB)。置き場ごとの内訳は %s'
                              % (days, signed(grown / days), name), karo, 'growth_over', today):
            write_text(karo, str(today))
        else:
            ok = False
    return ok


def growth_check(root, state, today):
    """返り = 送るべき物が全部届いた(か、送る物が無い)。"""
    since = growth_since(root, state, today)
    ok = True
    note = os.path.join(state, 'growth_since_lost')
    text = read_text(note)
    if text:
        if send(root, 'karo', text, note, 'growth_lost', today):
            write_text(note, '')
        else:
            ok = False
    now = read_record(os.path.join(state, '%s.tsv' % today))
    if not now or not moment(now[0]):
        return growth_missing(root, state, today) and ok
    write_text(os.path.join(state, 'growth_missing'), '0 %s -' % today)
    return growth_over(root, state, today, since, now) and ok


def main(argv):
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    p = argparse.ArgumentParser(add_help=True)
    p.add_argument('--force', action='store_true')
    p.add_argument('--table', action='store_true')
    p.add_argument('--root', default=here)
    p.add_argument('--home', default=os.path.expanduser('~'))
    p.add_argument('--top', default='/', help='歩き始める所と df を見る所(試験用)')
    p.add_argument('--vhdx', default='/mnt/c/WSL/Ubuntu/ext4.vhdx')
    p.add_argument('--settings')
    p.add_argument('--today', type=datetime.date.fromisoformat)
    p.add_argument('--wait', type=int, default=0, help='錠を待つ秒数')
    a = p.parse_args(argv)
    root, home, top = (os.path.realpath(x) for x in (a.root, a.home, a.top))
    state = os.path.join(root, 'logs', 'usage_daily')
    if a.table:
        table(state)
        return 0
    settings = a.settings or os.path.join(root, 'config', 'settings.yaml')
    measure = a.force or features_flag(settings, 'usage_daily') == 'on'
    notice = features_flag(settings, 'growth_notice') == 'on'
    if not notice and os.access(settings, os.R_OK):
        growth_off(root, state)
    if not measure and not notice:
        return 0
    today = a.today or datetime.date.today()
    final = os.path.join(state, '%s.tsv' % today)
    unsent = glob.glob(os.path.join(glob.escape(state), '????-??-??.unsent'))
    if not notice and read_record(final) and not unsent:
        return 0
    os.makedirs(os.path.join(root, '.work'), exist_ok=True)
    os.makedirs(state, exist_ok=True)
    lock = open(os.path.join(root, '.work', 'cmd540_walk.lock'), 'a')
    end = time.monotonic() + a.wait
    while True:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if time.monotonic() >= end:
                print('usage_daily: 別の走りが錠を持つ。次の回に測る')
                return 3
            time.sleep(5)
    rc = send_pending(root, state)  # 前の回の分。この後の測りが落ちても先に届く
    if measure and not read_record(final):
        try:
            rc = record_day(root, home, top, a.vhdx, state, today, final)
        except Exception:
            if not notice:
                raise
            traceback.print_exc()  # 測れない事も下の確かめが知らせる
            rc = 1
    if notice and not growth_check(root, state, today):
        rc = 1
    return rc


def record_day(root, home, top, vhdx_path, state, today, final):
    """今日の記録を 1 つ書き、前の記録から大きく増えていれば紙と家老への 1 通。返り = 送りの終了コード。"""
    used_before = used_bytes(top)
    started = datetime.datetime.now()
    docker = dict(docker_sizes(), docker_vhdx_bytes=docker_vhdx_bytes())
    go = {key: os.path.join(home, rel) for key, rel in GO_PLACES.items()}
    sizes, unreadable = walk(root, home, top, go)
    try:
        vhdx = os.stat(vhdx_path).st_size
    except OSError:
        vhdx = '-'
    partial = final + '.partial'
    write_record(partial, [('date', today), ('time', started.strftime('%H:%M:%S')),
                           ('seconds', int((datetime.datetime.now() - started).total_seconds())),
                           ('used_bytes', used_before), ('used_bytes_after', used_bytes(top)), ('vhdx_bytes', vhdx),
                           ('walked_bytes', sum(sizes.values())), ('unreadable_dirs', unreadable)]
                 + sorted(docker.items()) + sorted(go.items()), sizes)
    now = read_record(partial)
    earlier = [r for r in records(state) if r[0]['date'] < today]
    if earlier and now[0]['used_bytes'] - earlier[-1][0]['used_bytes'] >= THRESHOLD:
        prev = earlier[-1]
        report = os.path.join(root, 'queue', 'reports', 'usage_growth_%s.md' % today)
        os.makedirs(os.path.dirname(report), exist_ok=True)
        with open(report, 'w', encoding='utf-8', errors='replace') as f:
            f.write(paper(prev, now))
        days = (today - prev[0]['date']).days
        grown = now[0]['used_bytes'] - prev[0]['used_bytes']
        text = ('使用が %d 日分で %s GB 増えた(1 日あたり %s GB)。増やした置き場の紙は queue/reports/usage_growth_%s.md'
                % (days, signed(grown), signed(grown / days), today))
        mark = os.path.join(state, str(today))
        if not os.path.exists(mark + '.sent'):
            with open(mark + '.unsent.partial', 'w', encoding='utf-8') as f:
                f.write(text + '\n')
            os.replace(mark + '.unsent.partial', mark + '.unsent')  # 記録より先。間で落ちても知らせは残る
    os.replace(partial, final)
    return send_pending(root, state)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
