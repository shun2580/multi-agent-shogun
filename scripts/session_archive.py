#!/usr/bin/env python3
"""Claude の会話の記録を D へ保管する(増えた分を足すだけ)。

打ち方: session_archive.py --dry-run | --once | --daily | --check-stale
  --dry-run  件数と大きさだけを出す。何も書かない(旗に依らない)。
  --once     今すぐ 1 度写す(手で打つ。旗に依らない)。
  --daily    日に 1 度の呼び。旗 config/settings.yaml の features.session_archive が on の時だけ写す
             (off・欄なし・知らない値は何も読まず書かずに exit 0)。25 日を過ぎて写せていない物が在れば知らせる。
  --check-stale  別の見張り(schedule-guard)の呼び。旗が on で、最後の成功から 26 時間を超えていれば知らせる。
                 何も写さない。旗が off なら「on を見た刻」を消すだけ。

相手: ~/.claude/projects の下の普通の file の全部(前の回から変わった物だけを写す)。memory の dir と symlink は相手から外す。
書き足されている途中の file は、開いた時の大きさまでを 1 つの版として写す(先頭がそのままなら写せたと数え、
次の回に増えた版をもう 1 度写す)。中ほどが書き換わった・縮んだ file は、その回は数えず次の回に写す。
元の file は読むだけ。消す・動かす・書き換える手は持たない。

保管の形(置き場 = /mnt/d/archive/claude-projects):
  sessions_<刻>[_NN].tar.zst      1 回分の固め物(元の大きさ 512MiB ごとに分ける)
  sessions_<刻>[_NN].manifest.tsv その中身(sha256・大きさ・更新の刻(ns)・相対路)
  一覧(manifest)は、固め物を開けて元と照らし、本当の名へ移した後にだけ置く。一覧と固め物が揃った組だけが「写せた」。
  途中で切れた組は数えず、次の回に写し直す。同じ file が後で変われば、新しい組に新しい版が足される(前の組は変えない)。
  失敗で残る *.partial は消さない(件数と大きさを出す)。
読めない file と dir は、その 1 つだけを飛ばして数え(結果の行の unreadable_files・unreadable_dirs)、家老へ 1 日 1 度知らせる。
  飛ばした物は台帳に入れず、次の回にもう 1 度試す。記憶・空き・開ける数の不足と、D の側の誤りは、回の全部を失敗にする。
  相手の根そのものが読めない時も失敗。
手元の台帳: <state>/ledger.tsv(0600。D が繋がらない日に「まだ写せていない物」を数えるため)。

D への書きと読みは 4MiB ずつ pwrite と fsync。ENOMEM・EINTR の時だけ待って同じ塊を書き直す。照らしの前に溜めを捨てる。
出力と知らせと記録に出すのは件数・大きさ・刻だけ(file の名と project の名は出さない)。
知らせは 2 通: 家老の inbox と、殿のスマホ(scripts/ntfy.sh)。どちらも同じ訳は 1 日 1 度。片方が送れなければ次の回に送り直す。

終了: 0 = 済んだ(何も無い・off を含む) / 1 = 失敗 / 2 = 使い方の誤り / 3 = 別の回が走っている。

環境変数(試験の差替口):
  SESSION_ARCHIVE_ROOT    settings.yaml と logs の根(既定 = この script の repo の根)
  SESSION_ARCHIVE_SRC     相手の根(既定 ~/.claude/projects)
  SESSION_ARCHIVE_DEST    置き場(既定 /mnt/d/archive/claude-projects)
  SESSION_ARCHIVE_MOUNT   繋がっていなければならない mount 点(既定 = 置き場が /mnt/<字>/ の下ならそれ)
  SESSION_ARCHIVE_SETTINGS  旗を読む file(既定 <ROOT>/config/settings.yaml)
  SESSION_ARCHIVE_NOTIFY  家老への知らせの命令。本文が引数 1 つ(既定 bash scripts/inbox_write.sh karo <本文> warning session_archive)
  SESSION_ARCHIVE_NTFY    殿への知らせの命令。本文が引数 1 つ(既定 bash scripts/ntfy.sh <本文>)
  SESSION_ARCHIVE_BATCH   1 組の元の大きさの上限(byte・既定 536870912)
  SESSION_ARCHIVE_TEST_FAULT  失敗の差し込み(本番では置かない)
"""
import errno
import fcntl
import hashlib
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import time
from collections import namedtuple

GIB = 1024 ** 3
DAY_NS = 86400 * 10 ** 9
ALERT_DAYS = 25       # これを過ぎて写せていなければ知らせる(Claude Code が消すのは 30 日)
STALE_HOURS = 26      # 最後の成功からこれを超えたら「走っていない」と知らせる
CHUNK = 1 << 20
BLOCK = 4 << 20
RETRY_ERRNO = {errno.ENOMEM, errno.EINTR}
# 元を読む時にこれが出たら、その file のせいではない。飛ばさず回の全部を失敗にする。
FATAL_ERRNO = {errno.ENOMEM, errno.ENOSPC, errno.EMFILE, errno.ENFILE}
WAIT_FIRST, WAIT_MAX, BLOCK_CAP_SEC = 0.5, 10.0, 300.0
SKIP_DIRS = {"memory"}
MANIFEST_RE = re.compile(r"^(sessions_\d{8}_\d{6}(?:_\d+)?)\.manifest\.tsv$")
SELF = os.path.realpath(__file__)
ROOT = os.environ.get("SESSION_ARCHIVE_ROOT") or os.path.dirname(os.path.dirname(SELF))
SRC = os.environ.get("SESSION_ARCHIVE_SRC") or os.path.expanduser("~/.claude/projects")
DEST = os.environ.get("SESSION_ARCHIVE_DEST") or "/mnt/d/archive/claude-projects"
STATE = os.path.join(ROOT, "logs", "session_archive")

FAULT = {"pwrite_enomem": 0, "fsync_enomem": 0, "pwrite_enospc": 0, "pread_enomem": 0, "die_after_blocks": 0,
         "corrupt": 0, "no_space": 0}
SCALE = {"wait": 1.0}

Item = namedtuple("Item", "rel abs size mtime_ns")


class Failed(Exception):
    """訳(reason)は固定の短い語だけ(名を混ぜない)。"""


def parse_faults():
    for part in filter(None, os.environ.get("SESSION_ARCHIVE_TEST_FAULT", "").split(",")):
        k, _, v = part.partition("=")
        if k == "fast":
            SCALE["wait"] = 0.01
        elif k in FAULT:
            FAULT[k] = int(v)


# ---- D への読み書き ----------------------------------------------------------

class Backoff:
    """0.5 秒から倍に・上限 10 秒で待つ。1 つの段で 5 分待ったら諦める。"""

    def __init__(self):
        self.total, self.k, self.nominal = 0, 0, 0.0

    def reset(self):
        self.k, self.nominal = 0, 0.0

    def pause(self):
        self.total += 1
        self.k += 1
        wait = min(WAIT_FIRST * (2 ** (self.k - 1)), WAIT_MAX)
        self.nominal += wait
        if self.nominal > BLOCK_CAP_SEC:
            raise TimeoutError("retry cap")
        time.sleep(wait * SCALE["wait"])


def call_retry(bo, fn, *args):
    bo.reset()
    while True:
        try:
            return fn(*args)
        except OSError as e:
            if e.errno not in RETRY_ERRNO:
                raise
            bo.pause()


def take(key):
    """差し込みの残りが在れば 1 つ使う(-1 はいつも)。"""
    if FAULT[key] == 0:
        return False
    if FAULT[key] > 0:
        FAULT[key] -= 1
    return True


def faulty_pwrite(fd, data, off):
    if take("pwrite_enospc"):
        raise OSError(errno.ENOSPC, "injected")
    if take("pwrite_enomem"):
        raise OSError(errno.ENOMEM, "injected")
    return os.pwrite(fd, data, off)


def faulty_fsync(fd):
    if take("fsync_enomem"):
        raise OSError(errno.ENOMEM, "injected")
    return os.fsync(fd)


def faulty_pread(fd, n, off):
    if take("pread_enomem"):
        raise OSError(errno.ENOMEM, "injected")
    return os.pread(fd, n, off)


def write_block(fd, data, off, bo):
    """1 塊を位置を名指して書き fsync する。ENOMEM なら同じ塊を頭から書き直す。"""
    bo.reset()
    while True:
        try:
            pos = 0
            while pos < len(data):
                pos += faulty_pwrite(fd, data[pos:], off + pos)
            faulty_fsync(fd)
            return
        except OSError as e:
            if e.errno not in RETRY_ERRNO:
                raise
            bo.pause()


def pipe_write(path):
    """stdin -> 4MiB の塊 -> pwrite + fsync。全部の byte が届いた時だけ exit 0。"""
    parse_faults()
    bo, rc, total, blocks, fd = Backoff(), 0, 0, 0, None
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        pending, eof = bytearray(), False
        while True:
            while len(pending) < BLOCK and not eof:
                chunk = call_retry(bo, os.read, 0, 1 << 16)
                if not chunk:
                    eof = True
                pending += chunk
            if not pending:
                break
            block = bytes(pending[:BLOCK])
            del pending[:BLOCK]
            if take("corrupt"):  # 試験だけ: 書く字を 1 つ変える
                block = block[:-9] + bytes([block[-9] ^ 1]) + block[-8:]
            write_block(fd, block, total, bo)
            total += len(block)
            blocks += 1
            if FAULT["die_after_blocks"] and blocks >= FAULT["die_after_blocks"]:
                os._exit(1)
        if os.fstat(fd).st_size != total:
            rc = 1
    except Exception as e:
        print("writer_exception_type=%s" % type(e).__name__, file=sys.stderr)
        rc = 1
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                rc = 1
    print("write_retries=%d" % bo.total, file=sys.stderr)
    return rc


def read_blocks(path, bo):
    """溜めを捨ててから 4MiB ずつ読む。"""
    fd = call_retry(bo, os.open, path, os.O_RDONLY)
    try:
        os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        off = 0
        while True:
            buf = call_retry(bo, faulty_pread, fd, BLOCK, off)
            if not buf:
                return
            yield buf
            off += len(buf)
    finally:
        os.close(fd)


def pipe_read(path):
    parse_faults()
    bo, rc = Backoff(), 0
    try:
        for buf in read_blocks(path, bo):
            view = memoryview(buf)
            while view:
                view = view[call_retry(bo, os.write, 1, view):]
    except Exception as e:
        print("reader_exception_type=%s" % type(e).__name__, file=sys.stderr)
        rc = 1
    print("read_retries=%d" % bo.total, file=sys.stderr)
    return rc


def put_file(path, data, bo):
    """小さい file を仮の名で塊ごとに書き、fsync の後に本当の名へ移す。"""
    tmp = path + ".partial"
    fd = call_retry(bo, os.open, tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        for off in range(0, len(data), BLOCK):
            write_block(fd, data[off:off + BLOCK], off, bo)
    finally:
        os.close(fd)
    call_retry(bo, os.rename, tmp, path)


def fsync_dir(path, bo):
    fd = call_retry(bo, os.open, path, os.O_RDONLY)
    try:
        call_retry(bo, os.fsync, fd)
    finally:
        os.close(fd)


# ---- 相手と台帳 ---------------------------------------------------------------

def only_this_one(e):
    """元を読む時の誤り e が、その 1 つだけを飛ばしてよい物か。"""
    return e.errno not in FATAL_ERRNO


def scan():
    """返り = (相手の一覧(普通の file の全部), 読めない file の数, 読めない dir の数)。"""
    items = []
    bad_files = bad_dirs = 0

    def broken(e):
        nonlocal bad_dirs
        if e.filename == SRC or not only_this_one(e):
            raise Failed("src_unreadable")
        if e.errno != errno.ENOENT:  # 並べた後に消えた dir は数えない
            bad_dirs += 1

    if not os.path.isdir(SRC):
        raise Failed("src_missing")
    for top, dirs, files in os.walk(SRC, followlinks=False, onerror=broken):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not os.path.islink(os.path.join(top, d))]
        for name in files:
            p = os.path.join(top, name)
            try:
                st = os.lstat(p)
            except FileNotFoundError:
                continue
            except OSError as e:
                if not only_this_one(e):
                    raise
                bad_files += 1
                continue
            rel = os.path.relpath(p, SRC)
            # 一覧の 1 行に入らない名(タブ・改行)は写せない。数えは unnamed に出る。
            if stat.S_ISREG(st.st_mode):
                items.append(Item(rel, p, st.st_size, st.st_mtime_ns))
    items.sort(key=lambda it: it.rel)
    return items, bad_files, bad_dirs


def readable(item):
    """D へ書く前に、元を終わりまで読めるかを見る(読めない物だけの空の組を、毎日 D に足さない)。"""
    try:
        with open(item.abs, "rb") as f:
            while f.read(CHUNK):
                pass
    except FileNotFoundError:
        return True  # 消えた物は write_archive が数える
    except OSError as e:
        if not only_this_one(e):
            raise
        return False
    return True


def unwritable_name(rel):
    if "\t" in rel or "\n" in rel or "\r" in rel:
        return True
    try:
        rel.encode("utf-8")
    except UnicodeEncodeError:
        return True
    return False


def mount_ok():
    mount = os.environ.get("SESSION_ARCHIVE_MOUNT")
    if mount is None:
        m = re.match(r"^(/mnt/[a-z])(/|$)", DEST)
        mount = m.group(1) if m else ""
    return not mount or os.path.ismount(mount)


def parse_manifest(data):
    done = set()
    for line in data.decode("utf-8", "surrogateescape").split("\n"):
        f = line.split("\t", 3)
        if len(f) == 4 and f[1].isdigit() and f[2].isdigit():
            done.add((f[3], int(f[1]), int(f[2])))
    return done


def ledger_from_dest(bo):
    """D の上の揃った組(一覧と固め物)から、写せた (路, 大きさ, 更新の刻) の集まりを作る。"""
    done = {}
    names = set(call_retry(bo, os.listdir, DEST))
    for name in sorted(names):
        m = MANIFEST_RE.match(name)
        if not m or m.group(1) + ".tar.zst" not in names:
            continue
        data = b"".join(read_blocks(os.path.join(DEST, name), bo))
        for line in data.split(b"\n"):
            f = line.split(b"\t", 3)
            if len(f) == 4:
                for key in parse_manifest(line):
                    done[key] = f[0].decode("ascii", "replace")
    return done


def ledger_local():
    try:
        with open(os.path.join(STATE, "ledger.tsv"), "rb") as f:
            data = f.read()
    except FileNotFoundError:
        return {}
    done = {}
    for line in data.split(b"\n"):
        for key in parse_manifest(line):
            done[key] = line.split(b"\t", 1)[0].decode("ascii", "replace")
    return done


def ledger_line(key, digest):
    return ("%s\t%d\t%d\t%s\n" % (digest, key[1], key[2], key[0])).encode("utf-8", "surrogateescape")


def save_state(name, data):
    path = os.path.join(STATE, name)
    fd = os.open(path + ".new", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(path + ".new", path)


def load_state(name):
    try:
        with open(os.path.join(STATE, name), "rb") as f:
            return f.read().decode("utf-8", "replace").strip()
    except OSError:
        return ""


def save_ledger(done):
    save_state("ledger.tsv", b"".join(ledger_line(k, done[k]) for k in sorted(done)))


def pending(items, done):
    return [i for i in items if (i.rel, i.size, i.mtime_ns) not in done]


def partials():
    try:
        sizes = [os.path.getsize(os.path.join(DEST, n)) for n in os.listdir(DEST) if n.endswith(".partial")]
    except OSError:
        return 0, 0
    return len(sizes), sum(sizes)


# ---- 1 組を写す ---------------------------------------------------------------

class ExactReader:
    """tar へ渡す大きさをちょうど返す。途中で縮んだ file と読めなくなった file は 0 で埋め、写せた物に数えない。"""

    def __init__(self, f, size):
        self.f, self.left, self.h, self.short, self.broken = f, size, hashlib.sha256(), False, False

    def read(self, n=-1):
        n = self.left if n < 0 else min(n, self.left)
        b = b""
        if not self.broken:
            try:
                b = self.f.read(n)
            except OSError as e:
                if not only_this_one(e):
                    raise
                self.broken = True
        if len(b) < n:
            self.short = True
            b += b"\0" * (n - len(b))
        self.left -= len(b)
        self.h.update(b)
        return b


def write_archive(items, partial):
    """tar(PAX) | zstd -c | 書き手の子。返り = (固めた {rel: (大きさ, sha256, 縮んだか, 開いた時の刻)}, 消えていた数, 読めなかった rel)。"""
    written, vanished, unread = {}, 0, set()
    zst = subprocess.Popen(["zstd", "-q", "-T4", "-c"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    wr = subprocess.Popen([sys.executable, "-I", SELF, "--pipe-write", partial], stdin=zst.stdout)
    zst.stdout.close()
    broken = False
    try:
        with tarfile.open(fileobj=zst.stdin, mode="w|", format=tarfile.PAX_FORMAT) as tar:
            for it in items:
                f = None
                try:
                    f = open(it.abs, "rb")
                    st = os.fstat(f.fileno())
                except FileNotFoundError:
                    vanished += 1
                    continue
                except OSError as e:
                    if f:
                        f.close()
                    if not only_this_one(e):
                        raise
                    unread.add(it.rel)
                    continue
                with f:
                    ti = tarfile.TarInfo(it.rel)
                    ti.size, ti.mtime, ti.mode = st.st_size, st.st_mtime, 0o600
                    reader = ExactReader(f, st.st_size)
                    tar.addfile(ti, reader)
                written[it.rel] = (st.st_size, reader.h.hexdigest(), reader.short, st.st_mtime_ns)
                if reader.broken:
                    unread.add(it.rel)
    except Exception:
        broken = True
    finally:
        try:
            zst.stdin.close()
        except OSError:
            pass
        rc_z, rc_w = zst.wait(), wr.wait()
    if broken or rc_z != 0 or rc_w != 0:
        raise Failed("write_failed")
    return written, vanished, unread


def read_back(partial):
    """D から読んで開き、{名: (大きさ, sha256)} を返す。"""
    rd = subprocess.Popen([sys.executable, "-I", SELF, "--pipe-read", partial], stdout=subprocess.PIPE)
    zd = subprocess.Popen(["zstd", "-q", "-dc"], stdin=rd.stdout, stdout=subprocess.PIPE)
    rd.stdout.close()
    got, broken = {}, False
    try:
        with tarfile.open(fileobj=zd.stdout, mode="r|") as tar:
            for m in tar:
                f = tar.extractfile(m)  # 流し読み。disk には広げない
                h, n = hashlib.sha256(), 0
                for chunk in iter(lambda: f.read(CHUNK), b""):
                    h.update(chunk)
                    n += len(chunk)
                if m.name in got:
                    broken = True
                got[m.name] = (n, h.hexdigest())
        while zd.stdout.read(CHUNK):
            pass
    except Exception:
        broken = True
    finally:
        zd.stdout.close()
        rc_z, rc_r = zd.wait(), rd.wait()
    if broken or rc_z != 0 or rc_r != 0:
        raise Failed("readback_failed")
    return got


def head_intact(path, size, digest):
    """元の先頭 size byte が、固めた版と同じか(後ろに書き足されただけなら真。書き換え・縮み・消えは偽)。"""
    h, left = hashlib.sha256(), size
    try:
        with open(path, "rb") as f:
            while left:
                chunk = f.read(min(CHUNK, left))
                if not chunk:
                    return False
                h.update(chunk)
                left -= len(chunk)
    except OSError:
        return False
    return h.hexdigest() == digest


def copy_batch(items, name, bo):
    """1 組を写して照らし、本当の名と一覧を置く。返り = (写せた {key: sha256}, 次の回へ回した数, 読めなかった数, 固め物の大きさ)。"""
    need = sum(i.size for i in items) + GIB
    if take("no_space") or shutil.disk_usage(DEST).free < need:
        raise Failed("no_space")
    final = os.path.join(DEST, name + ".tar.zst")
    manifest = os.path.join(DEST, name + ".manifest.tsv")
    partial = final + ".partial"
    if any(os.path.exists(p) for p in (final, manifest, partial)):
        raise Failed("name_exists")
    written, vanished, unread = write_archive(items, partial)
    got = read_back(partial)
    if got != {rel: (w[0], w[1]) for rel, w in written.items()}:
        raise Failed("readback_mismatch")
    good, later = {}, vanished
    for it in items:
        if it.rel in unread or it.rel not in written:
            continue
        size, digest, short, mtime_ns = written[it.rel]
        if short or not head_intact(it.abs, size, digest):
            later += 1
            continue
        good[(it.rel, size, mtime_ns)] = digest
    call_retry(bo, os.rename, partial, final)
    put_file(manifest, b"".join(ledger_line(k, good[k]) for k in sorted(good)), bo)
    fsync_dir(DEST, bo)
    return good, later, len(unread), os.path.getsize(final)


def batches(items):
    limit = int(os.environ.get("SESSION_ARCHIVE_BATCH") or 512 << 20)
    batch, size = [], 0
    for it in items:
        if batch and size + it.size > limit:
            yield batch
            batch, size = [], 0
        batch.append(it)
        size += it.size
    if batch:
        yield batch


# ---- 知らせ -------------------------------------------------------------------

def send(cmd):
    try:
        return subprocess.run(cmd, cwd=ROOT if os.path.isdir(ROOT) else None, stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def to_karo(text):
    cmd = os.environ.get("SESSION_ARCHIVE_NOTIFY")
    return send([cmd, text] if cmd else ["bash", os.path.join(ROOT, "scripts", "inbox_write.sh"), "karo", text,
                                         "warning", "session_archive"])


def to_lord(text):
    cmd = os.environ.get("SESSION_ARCHIVE_NTFY")
    return send([cmd, text] if cmd else ["bash", os.path.join(ROOT, "scripts", "ntfy.sh"), text])


def tell(kind, key, karo_text, lord_text):
    """同じ kind の同じ key は 1 度だけ。家老と殿を別々に記し、送れなかった方は次の回に送り直す。"""
    for who, fn, text in (("karo", to_karo, karo_text), ("lord", to_lord, lord_text)):
        name = "told_%s_%s" % (kind, who)
        told = load_state(name).split("\n")
        if key in told:
            continue
        if fn(text):
            # 今日の分だけを残す(key の頭が日付の物)。
            save_state(name, "\n".join([k for k in told if k[:10] == key[:10] and k] + [key]).encode())


def stamp():
    return time.strftime("%Y-%m-%d %H:%M:%S")


def alert_old(items, done, now_ns):
    """25 日を過ぎて写せていない物が在れば 1 通。同じ中身は繰り返さない。"""
    old = [i for i in pending(items, done) if now_ns - i.mtime_ns > ALERT_DAYS * DAY_NS]
    if not old:
        save_state("told_old_karo", b"")
        save_state("told_old_lord", b"")
        return
    key = hashlib.sha256(b"".join(ledger_line((i.rel, i.size, i.mtime_ns), "-") for i in old)).hexdigest()
    size = sum(i.size for i in old) / 1024 ** 2
    tell("old", key,
         "会話の記録の保管: %d 日を過ぎて写せていない物が %d 件・%.2fMB あります(%s)。30 日で消え得ます。"
         % (ALERT_DAYS, len(old), size, stamp()),
         "会話の記録のうち %d 件(%.2fMB)が、%d 日たっても D ドライブへ写せていません。30 日で消えるおそれがあります。"
         "陣が原因を調べます。" % (len(old), size, ALERT_DAYS))


def alert_unreadable(files, dirs):
    """読めずに飛ばした物が在れば、件数と次の手を 1 日 1 度(名は出さない)。"""
    if not (files or dirs):
        return
    tell("unreadable", time.strftime("%Y-%m-%d"),
         "会話の記録の保管: 読めない file が %d 件・dir が %d 件あり、飛ばしました(写せていません・30 日で消え得ます・%s)。"
         "次の手: find ~/.claude/projects ! -readable -o -type d ! -executable で権限を直す。"
         "何も出なければ読みの誤り(disk)を調べる。" % (files, dirs, stamp()),
         "会話の記録の一部(file %d 件・フォルダ %d 件)が読めず、D ドライブへ写せませんでした。ほかは写しました。"
         "陣が原因を調べます。" % (files, dirs))


PLAIN = {
    "dest_not_mounted": "D ドライブが見えません",
    "no_space": "D ドライブの空きが足りません",
    "src_missing": "元の記録の置き場がありません",
    "src_unreadable": "元の記録の置き場が読めません",
    "write_failed": "D ドライブへの書き込みに失敗しました",
    "readback_failed": "D ドライブに書いた物を読み返せませんでした",
    "readback_mismatch": "D ドライブに書いた物が元と一致しませんでした",
    "terminated": "時間切れか停止で打ち切られました",
}


def alert_failure(reason):
    tell("failed", "%s %s" % (time.strftime("%Y-%m-%d"), reason),
         "会話の記録の保管に失敗しました(訳: %s・%s)。写せたとは記していません。" % (reason, stamp()),
         "会話の記録の D ドライブへの写しが失敗しました(訳: %s・%s)。元の記録はそのままです。陣が原因を調べます。"
         % (PLAIN.get(reason, "想定外の誤り " + reason), stamp()))


# ---- 走っていないかの見張り ---------------------------------------------------

def load_epoch(name):
    v = load_state(name)
    return int(v) if v.isdigit() else 0


def check_stale():
    """旗が on で、最後の成功(無ければ on を見た刻)から 26 時間を超えたら知らせる。"""
    if not flag_on():
        try:
            os.unlink(os.path.join(STATE, "on_since"))
        except OSError:
            pass
        return 0
    os.makedirs(STATE, exist_ok=True)
    now = int(time.time())
    since = load_epoch("on_since")
    if not since:
        since = now
        save_state("on_since", str(since).encode())
    last = load_epoch("last_ok")
    if now - max(last, since) <= STALE_HOURS * 3600:
        return 0
    when = time.strftime("%m-%d %H:%M", time.localtime(last)) if last else "まだ 1 度もありません"
    tell("stale", time.strftime("%Y-%m-%d"),
         "会話の記録の保管が %d 時間を超えて 1 度も成功していません(最後の成功: %s)。logs/schedule_daily の"
         " session-archive の行と常駐を確かめてください。" % (STALE_HOURS, when),
         "会話の記録の D ドライブへの写しが、%d 時間を超えて 1 度も成功していません(最後の成功: %s)。"
         "元の記録はそのままです。陣が原因を調べます。" % (STALE_HOURS, when))
    return 0


# ---- 本体 ---------------------------------------------------------------------

def flag_on():
    path = os.environ.get("SESSION_ARCHIVE_SETTINGS") or os.path.join(ROOT, "config", "settings.yaml")
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError):
        return False
    inside = False
    for line in lines:
        if re.match(r"^features:", line):
            inside = True
            continue
        if inside and re.match(r"^[^\s#]", line):
            inside = False
        if inside:
            m = re.match(r"^\s+session_archive:\s*(.*)$", line)
            if m:
                return re.sub(r"[\"'\s]", "", re.sub(r"\s*#.*$", "", m.group(1))) == "on"
    return False


def size_line(label, items):
    return "%s_files=%d %s_bytes=%d" % (label, len(items), label, sum(i.size for i in items))


def dry_run():
    now_ns = time.time_ns()
    items, bad_files, bad_dirs = scan()
    bo = Backoff()
    reachable = mount_ok() and os.path.isdir(DEST)
    done = ledger_from_dest(bo) if reachable else ledger_local()
    todo = pending(items, done)
    print("mode=dry-run at=%s dest_reachable=%s" % (stamp(), reachable))
    print(size_line("target", items))
    print(size_line("not_yet_archived", todo))
    bad_files += sum(not readable(i) for i in todo)
    print("unreadable_files=%d unreadable_dirs=%d" % (bad_files, bad_dirs))
    print(size_line("older_than_25d_not_archived", [i for i in todo if now_ns - i.mtime_ns > ALERT_DAYS * DAY_NS]))
    print("batches=%d" % len(list(batches(todo))))
    print("dest_partial_files=%d dest_partial_bytes=%d" % (partials() if reachable else (0, 0)))
    if reachable:
        print("dest_free_bytes=%d" % shutil.disk_usage(DEST).free)
    print("result=dry-run-done")
    return 0


def archive():
    """写せる分を写す。返り = (終了コード, 相手, 写せた台帳, 読めなかった file の数, dir の数)。失敗は Failed。"""
    t0 = time.time()
    items, bad_files, bad_dirs = scan()
    done = ledger_local()
    try:
        if not mount_ok():
            raise Failed("dest_not_mounted")
        bo = Backoff()
        call_retry(bo, lambda: os.makedirs(DEST, exist_ok=True))
        done = ledger_from_dest(bo)
        save_ledger(done)
        todo = [i for i in pending(items, done) if not unwritable_name(i.rel)]
        unnamed = len(pending(items, done)) - len(todo)
        named = len(todo)
        todo = [i for i in todo if readable(i)]
        bad_files += named - len(todo)
        base = "sessions_" + time.strftime("%Y%m%d_%H%M%S")
        files = size = packed = later = 0
        for n, batch in enumerate(batches(todo), 1):
            good, skipped, unread, archived = copy_batch(batch, "%s_%02d" % (base, n), bo)
            bad_files += unread
            done.update(good)
            save_ledger(done)
            files += len(good)
            size += sum(k[1] for k in good)
            packed += archived
            later += skipped
        print("result=ok at=%s written_files=%d written_bytes=%d archive_bytes=%d changed_or_vanished=%d "
              "unwritable_names=%d unreadable_files=%d unreadable_dirs=%d parent_retries=%d elapsed_s=%.1f"
              % (stamp(), files, size, packed, later, unnamed, bad_files, bad_dirs, bo.total, time.time() - t0))
        count, total = partials()
        if count:
            print("dest_partial_files=%d dest_partial_bytes=%d" % (count, total))
        save_state("last_ok", str(int(time.time())).encode())
        return 0, items, done, bad_files, bad_dirs
    except (Failed, OSError, TimeoutError) as e:
        reason = str(e) if isinstance(e, Failed) else type(e).__name__
        print("result=failed reason=%s at=%s" % (reason, stamp()))
        alert_failure(reason)
        return 1, items, done, bad_files, bad_dirs


def on_term(signum, frame):
    """時間切れ(timeout)や停止で切られた時も、失敗として知らせてから終わる。"""
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise Failed("terminated")


def main(argv):
    if argv[:1] == ["--pipe-write"] and len(argv) == 2:
        return pipe_write(argv[1])
    if argv[:1] == ["--pipe-read"] and len(argv) == 2:
        return pipe_read(argv[1])
    if argv == ["--check-stale"]:
        os.umask(0o077)
        return check_stale()
    if argv not in (["--dry-run"], ["--once"], ["--daily"]):
        sys.stderr.write("Usage: session_archive.py --dry-run | --once | --daily | --check-stale\n")
        return 2
    parse_faults()
    if argv == ["--daily"] and not flag_on():
        return 0
    os.umask(0o077)
    try:
        os.nice(19 - os.nice(0))
        subprocess.run(["ionice", "-c3", "-p", str(os.getpid())], capture_output=True)
    except OSError:
        pass
    try:
        if argv == ["--dry-run"]:
            return dry_run()
        os.makedirs(STATE, exist_ok=True)
        lock = open(os.path.join(STATE, "lock"), "w")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("result=busy")
            return 3
        signal.signal(signal.SIGTERM, on_term)
        rc, items, done, bad_files, bad_dirs = archive()
        alert_old(items, done, time.time_ns())
        alert_unreadable(bad_files, bad_dirs)
        return rc
    except Exception as e:  # 想定外の誤りも知らせる(traceback は file の名を含み得るので出さない)
        reason = str(e) if isinstance(e, Failed) else type(e).__name__
        print("result=failed reason=%s at=%s" % (reason, stamp()))
        if argv != ["--dry-run"]:
            alert_failure(reason)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
