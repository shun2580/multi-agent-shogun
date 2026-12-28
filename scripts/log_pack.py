#!/usr/bin/env python3
"""log_pack.py — 古い片づけの記録(tsv)を固める (cmd_541)。呼ぶのは scripts/work_gc_boot.sh の日の走りの終わり。

相手は logs/work_gc/ と logs/finished_copies/ の直下の <日8桁>_<刻6桁>[_<pid>].tsv だけ。
固めた物(<名>.gz)を開き直して元と SHA-256 が合った時に限り、元を外す(中身は .gz に残る)。
触れない物: 名の形が違う物(state.tsv・archive_*.tsv ほか)・link・名が 2 つ以上在る file・名の日か書き換えが
7 日以内の物(今日の物を含む)・どれかの process が開いている物・dir ごとに新しい方の 10 本(見張りと点検が読む)・
軍師の合格の記し(queue/reports/finished_copies_pass*.yaml)が指す一覧。開いている物を数えられない時は何もしない。
1 回の file の数と秒に上限を置き、残りは次の日の走りが拾う。
記録: logs/work_gc/log_pack.log(1 回に 1 行。報告が名指す tsv は固めた後の名を 1 行ずつ、固められない物も 1 行ずつ)。
終わりの値は、失敗が在れば 1。

環境変数 (試験の差替口): LOG_PACK_ROOT・LOG_PACK_PROC (/proc の代わり)・LOG_PACK_NOW (epoch 秒)・
LOG_PACK_MAX_FILES (既定 200)・LOG_PACK_MAX_SECONDS (既定 60)・LOG_PACK_MAX_BYTES (1 file の大きさ。既定 256MB)。
"""
import datetime
import glob
import gzip
import hashlib
import os
import re
import stat
import sys
import time
import zlib

ROOT = os.environ.get('LOG_PACK_ROOT') or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIRS = ('logs/work_gc', 'logs/finished_copies')
NAME = re.compile(r'(\d{8})_(\d{6})(_\d+)?\.tsv\Z')
AGE_DAYS = 7
KEEP_NEWEST = 10


def number(name, default):
    value = os.environ.get(name, '')
    return int(value) if value.isdigit() else default


def open_files(proc):
    """どれかの process が開いている file の (dev, inode)。proc が読めなければ None。
    ほかの利用者の process の fd は読めないので数えない(記録はこの利用者の物)。"""
    try:
        pids = [n for n in os.listdir(proc) if n.isdigit()]
    except OSError:
        return None
    if not pids:
        return None
    found = set()
    for pid in pids:
        try:
            fds = os.listdir(os.path.join(proc, pid, 'fd'))
        except OSError:
            continue
        for fd in fds:
            try:
                st = os.stat(os.path.join(proc, pid, 'fd', fd))
            except OSError:
                continue
            found.add((st.st_dev, st.st_ino))
    return found


def read_all(path):
    with open(path, 'rb') as f:
        return f.read()


def passed_lists():
    names = set()
    for path in glob.glob(os.path.join(ROOT, 'queue/reports/finished_copies_pass*.yaml')):
        names.update(re.findall(r'\d{8}_\d{6}(?:_\d+)?\.tsv', read_all(path).decode('utf-8', 'replace')))
    return names


def named_in_reports(rels):
    """rels のうち、報告の字に <dir の名>/<file の名> が出る物。"""
    short = {rel: rel[len('logs/'):].encode() for rel in rels}
    found = set()
    for path in glob.glob(os.path.join(ROOT, 'queue/reports/*')):
        if not os.path.isfile(path):
            continue
        text = read_all(path)
        found.update(rel for rel, s in short.items() if s in text)
    return found


def candidates(now):
    edge = now - AGE_DAYS * 86400
    edge_day = datetime.datetime.fromtimestamp(edge).strftime('%Y%m%d')
    out = []
    for d in DIRS:
        top = os.path.join(ROOT, d)
        if not os.path.isdir(top) or os.path.realpath(top) != os.path.join(os.path.realpath(ROOT), d):
            continue
        names = sorted(n for n in os.listdir(top) if NAME.match(n))
        for name in names[:-KEEP_NEWEST]:
            path = os.path.join(top, name)
            try:
                st = os.lstat(path)
            except FileNotFoundError:
                continue
            if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
                continue
            if NAME.match(name).group(1) >= edge_day or st.st_mtime >= edge:
                continue
            out.append((name, '%s/%s' % (d, name), path, st))
    out.sort()
    return out


def pack(path, st, proc):
    """固めて照らし、元を外す。返り = 固めた物の byte。外さなかった時は ValueError(訳)。"""
    data = read_all(path)
    digest = hashlib.sha256(data).hexdigest()
    packed = path + '.gz'
    tmp = '%s.tmp.%d' % (packed, os.getpid())
    if os.path.lexists(packed):
        if os.path.islink(packed) or hashlib.sha256(gzip.decompress(read_all(packed))).hexdigest() != digest:
            raise ValueError('同じ名の .gz の中身が違う')
    else:
        try:
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, stat.S_IMODE(st.st_mode))
            with os.fdopen(fd, 'wb') as f:
                f.write(gzip.compress(data, 6))
                f.flush()
                os.fsync(f.fileno())
            if hashlib.sha256(gzip.decompress(read_all(tmp))).hexdigest() != digest:
                raise ValueError('固めた物を開くと元と合わない')
            os.utime(tmp, ns=(st.st_atime_ns, st.st_mtime_ns))
            os.link(tmp, packed)
        finally:
            if os.path.lexists(tmp):
                os.unlink(tmp)
    now = os.lstat(path)
    held = open_files(proc)
    if (now.st_ino, now.st_size, now.st_mtime_ns) != (st.st_ino, st.st_size, st.st_mtime_ns) \
            or held is None or (now.st_dev, now.st_ino) in held:
        raise ValueError('固める間に書き換わったか、開かれた')
    os.unlink(path)
    return os.lstat(packed).st_size


def main():
    now = float(os.environ.get('LOG_PACK_NOW') or time.time())
    proc = os.environ.get('LOG_PACK_PROC') or '/proc'
    max_files = number('LOG_PACK_MAX_FILES', 200)
    max_seconds = number('LOG_PACK_MAX_SECONDS', 60)
    max_bytes = number('LOG_PACK_MAX_BYTES', 256 * 1024 * 1024)
    began = time.monotonic()
    log_dir = os.path.join(ROOT, 'logs/work_gc')
    os.makedirs(log_dir, exist_ok=True)
    stamp = datetime.datetime.now().astimezone().isoformat(timespec='seconds')
    lines, done, before, after, failed, stopped = [], [], 0, 0, 0, ''
    held = open_files(proc)
    if held is None:
        stopped, todo, failed = '開いている file を数えられないので、何もしない', [], 1
    else:
        passed = passed_lists()
        todo = [c for c in candidates(now) if c[0] not in passed and (c[3].st_dev, c[3].st_ino) not in held]
    for _, rel, path, st in todo:
        if len(done) + failed >= max_files:
            stopped = '数の上限 %d' % max_files
            break
        if time.monotonic() - began >= max_seconds:
            stopped = '時間の上限 %d 秒' % max_seconds
            break
        if st.st_size > max_bytes:
            lines.append('固めない(大きすぎる)\t%s' % rel)
            continue
        try:
            after += pack(path, st, proc)
        except (OSError, ValueError, EOFError, zlib.error) as e:
            failed += 1
            lines.append('固められない\t%s\t%s' % (rel, str(e).replace('\n', ' ')[:200]))
            continue
        before += st.st_size
        done.append(rel)
    lines += ['固めた(報告が名指す・中身は .gz)\t%s.gz' % rel for rel in sorted(named_in_reports(done))]
    summary = 'log_pack: 固めた %d 個 %d → %d byte・失敗 %d%s' % (
        len(done), before, after, failed, '・止めた: ' + stopped if stopped else '')
    with open(os.path.join(log_dir, 'log_pack.log'), 'a', encoding='utf-8', errors='surrogateescape') as f:
        for line in [summary] + lines:
            f.write('%s\t%s\n' % (stamp, line))
    print(summary)
    return 1 if failed else 0


def run():
    try:
        return main()
    except Exception as e:  # 思わぬ失敗も記録に 1 行残して返す(日の走りは止めない)
        with open(os.path.join(ROOT, 'logs/work_gc/log_pack.log'), 'a', encoding='utf-8') as f:
            f.write('%s\tlog_pack: 途中で失敗: %s\n' % (
                datetime.datetime.now().astimezone().isoformat(timespec='seconds'),
                ('%s %s' % (type(e).__name__, e)).replace('\n', ' ')[:200]))
        return 1


if __name__ == '__main__':
    sys.exit(run())
