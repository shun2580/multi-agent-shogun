#!/usr/bin/env python3
"""Claude の会話の記録を D へ保管し(増えた分を足すだけ)、写し済みで古い元を消す。

打ち方: session_archive.py --dry-run | --once | --daily | --check-stale | --prune | --restore-check [相対路]
  --dry-run  件数と大きさだけを出す。何も書かない(旗に依らない)。
  --once     今すぐ 1 度写す(手で打つ。旗に依らない)。
  --daily    日に 1 度の呼び。旗 config/settings.yaml の features.session_archive が on の時だけ写す
             (off・欄なし・知らない値は写さない)。25 日を過ぎて写せていない物が在れば知らせる。続けて
             features.session_prune が dry-run か on なら古い元の片づけ(下の --prune)を呼ぶ(写しが失敗した回は呼ばない)。
             2 つの旗がどちらも off なら何も読まず書かずに exit 0。
  --prune    古い元の片づけだけ(旗 features.session_prune に従う。off・欄なし・知らない値は何も読まず exit 0)。
  --restore-check [相対路]  D の写しから 1 件を .work/session_restore/ の新しい dir へ戻し、中身が合うかを見る
             (相対路が無ければ、最後に消した物。消した物が無ければ D の一覧の 1 件)。元には触れない。
  --check-stale  別の見張り(schedule-guard)の呼び。旗が on で、最後の成功から 26 時間を超えていれば知らせる。
                 片づけの旗が dry-run か on で、片づけの終わりの行が 26 時間 出ていない時も知らせる(写しの旗に依らない)。
                 何も写さない。旗が off なら「on を見た刻」を消すだけ。

相手: ~/.claude/projects の下の普通の file の全部(前の回から変わった物だけを写す)。memory の dir と symlink は相手から外す。
書き足されている途中の file は、開いた時の大きさまでを 1 つの版として写す(先頭がそのままなら写せたと数え、
次の回に増えた版をもう 1 度写す)。中ほどが書き換わった・縮んだ file は、その回は数えず次の回に写す。
写しの手(--once・--daily の写し)は、元の file を読むだけ。元を消す手は下の片づけの 1 か所(prune_one)だけで、
元を動かす・書き換える手は持たない。D の物は消さない・片づけは D を読むだけ。

古い元の片づけ(cmd_541・殿の決め 2026-12-28・D002 の例外。旗 features.session_prune = off | dry-run | on):
  相手は会話の記録の .jsonl だけ(会話の dir の中のほかの file は残し、量を数えて出す)。memory の dir は
  歩く所と消す所の 2 か所で外す。symlink・普通の file でない物・hardlink の在る物・置き場と別の disk は触らない。
  消すのは、次の全部を満たす物だけ:
    - 最後に変わって 14 日たった(更新の刻。消す直前にもう 1 度見る。未来の刻は残す)。同じ会話の dir の中の
      どの file も 14 日たっている
    - 使っている process が無い(open・cwd・命令の行の会話の id・~/.claude/sessions/<pid>.json)
    - D の一覧に同じ路・大きさ・更新の刻が在り、D の固め物を読み直した中身の sha256、一覧の sha256、元の sha256 が同じ
      (固め物の全体の sha256 も logs/session_prune/archives.tsv に控え、前と違えばその組では消さない)
  初めて消す回は、消す前に道具が 1 件を D の写しから .work/session_restore/ へ実際に戻し、元と同じ事を見る
  (合わなければ何も消さない)。
  dry-run は一覧 logs/session_prune/list_<刻>.tsv と、その sha256 を出すだけ(消さない)。
  on の門: 初めての消しと、1 回の量が線(これまでの回の中央の値の 3 倍と 2GiB の大きい方)を超える回は、
  軍師の合格の記し queue/reports/session_prune_pass_*.yaml の名指す一覧の行だけを消す。記しが無ければ止めて知らせる。
      list: logs/session_prune/list_<刻>.tsv
      sha256: <その一覧の file の sha256>
      qa_decision: pass
      checked_by: gunshi
  消した物は logs/session_prune/deleted.tsv(刻・路・大きさ・更新の刻・sha256・D の固め物と sha256)に、消す前に書く。
  片づけの走りは終わりに 1 行 `prune_end result=ok|held|failed reason=<訳> at=<刻>` を出す(見張りの証し)。ok = 済んだ
  (消す物が 0 件・dry-run も)・held = 軍師の合格待ちか量の線で止めた・failed = 失敗(D が無いか読めない・D の写しが
  読めないか元と違う・写しが失敗して片づけなかった)。3 時から 6 時の見送りと旗 off は、この行を出さない。
  戻した写し(.work/session_restore/ の直下の、道具が付ける形の名の dir)は、名の刻が 24 時間より前なら、毎日の走りの
  中で消す(on だけ。dry-run は一覧)。人が --restore-check で戻した物も同じ。形の合わない名・link・file は残して名を出す。
  3 時から 6 時(手元の時刻)は何もしない。1 回の時間の上限(既定 600 秒)で切り、残りは次の回。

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
  送った事の控えは <state>/told_*。読めないか書けない時は、ディスクと別の所(/dev/shm の下の自分の 0700 の dir・0600 の
  file・link は辿らない・中身は日ごとの file に宛てと訳の名と日だけ)にも記し、そこに在る物は送らない(1 日 2 通を超えない)。
  2 つとも使えない時は、見回りの度に聞かれる知らせ(途絶え)は 09:00 から 5 分の間の回だけ送る。日の走りの知らせはそのまま送る。

終了: 0 = 済んだ(何も無い・off を含む) / 1 = 失敗 / 2 = 使い方の誤り / 3 = 別の回が走っている。

環境変数(試験の差替口):
  SESSION_ARCHIVE_ROOT    settings.yaml と logs の根(既定 = この script の repo の根)
  SESSION_ARCHIVE_SRC     相手の根(既定 ~/.claude/projects)
  SESSION_ARCHIVE_DEST    置き場(既定 /mnt/d/archive/claude-projects)
  SESSION_ARCHIVE_MOUNT   繋がっていなければならない mount 点(既定 = 置き場が /mnt/<字>/ の下ならそれ)
  SESSION_ARCHIVE_SPARE   知らせの控えの 2 つ目の置き場(既定 /dev/shm/shogun-session-archive-<uid>-<根の sha256 の 12 字>)
  SESSION_ARCHIVE_SETTINGS  旗を読む file(既定 <ROOT>/config/settings.yaml)
  SESSION_ARCHIVE_NOTIFY  家老への知らせの命令。本文が引数 1 つ(既定 bash scripts/inbox_write.sh karo <本文> warning session_archive)
  SESSION_ARCHIVE_NTFY    殿への知らせの命令。本文が引数 1 つ(既定 bash scripts/ntfy.sh <本文>)
  SESSION_ARCHIVE_BATCH   1 組の元の大きさの上限(byte・既定 536870912)
  SESSION_ARCHIVE_TEST_FAULT  失敗の差し込み(本番では置かない)
  SESSION_PRUNE_MAX_SEC   片づけの 1 回の時間の上限(秒・既定 600)
  SESSION_PRUNE_LINE_FLOOR  線の下限の byte(既定 2GiB)
  会話の登録(sessions)は、相手の根の隣の dir を読む(既定 ~/.claude/sessions の <数字>.json だけ)。
"""
import errno
import fcntl
import hashlib
import os
import re
import shutil
import signal
import stat
import statistics
import subprocess
import sys
import tarfile
import tempfile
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
PRUNE_DAYS = 14                 # 最後に変わってからこの日数がたった元だけを消す(殿の決め 2026-12-28)
RESTORE_KEEP_SEC = 86400          # 戻した写し(.work/session_restore/ の下)を残す秒
RESTORED_RE = re.compile(r"([0-9]{8}_[0-9]{6})_[a-z0-9_]{8}\Z")   # restore_one の付ける名(刻_mkdtemp の 8 字)
QUIET_HOURS = (3, 4, 5)         # 夜の詰め直しの静けさ(3〜6 時)は何もしない
MANIFEST_RE = re.compile(r"^(sessions_\d{8}_\d{6}(?:_\d+)?)\.manifest\.tsv$")
SELF = os.path.realpath(__file__)
sys.path.insert(0, os.path.dirname(SELF))
import notice_cap  # noqa: E402
ROOT = os.environ.get("SESSION_ARCHIVE_ROOT") or os.path.dirname(os.path.dirname(SELF))
SRC = os.environ.get("SESSION_ARCHIVE_SRC") or os.path.expanduser("~/.claude/projects")
DEST = os.environ.get("SESSION_ARCHIVE_DEST") or "/mnt/d/archive/claude-projects"
STATE = os.path.join(ROOT, "logs", "session_archive")
# 知らせの控えの 2 つ目。呼び手ごとに環境が違っても同じ所になるよう、環境の実行時の dir は使わず固定の路にする
SPARE = os.environ.get("SESSION_ARCHIVE_SPARE") or "/dev/shm/shogun-session-archive-%d-%s" % (
    os.getuid(), hashlib.sha256(ROOT.encode("utf-8", "surrogateescape")).hexdigest()[:12])
PATROL_KINDS = ("stale", "prune_stale")     # 見回り(--check-stale・5 分ごと)の度に聞かれる知らせ
BLIND_HOUR, BLIND_MINUTES = 9, 5            # 控えが 2 つとも使えない時に、見回りの知らせを送る刻
PSTATE = os.path.join(ROOT, "logs", "session_prune")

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


def pipe_read(path, tell_sha=False):
    parse_faults()
    bo, rc, h = Backoff(), 0, hashlib.sha256()
    try:
        for buf in read_blocks(path, bo):
            h.update(buf)
            view = memoryview(buf)
            while view:
                view = view[call_retry(bo, os.write, 1, view):]
    except Exception as e:
        print("reader_exception_type=%s" % type(e).__name__, file=sys.stderr)
        rc = 1
    print("read_retries=%d" % bo.total, file=sys.stderr)
    if tell_sha:
        print("read_sha256=%s" % h.hexdigest(), file=sys.stderr)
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


def keep_state(name, data):
    """知らせの控えを書く。書けなくても止まらない。返り = 書けたか。"""
    try:
        os.makedirs(STATE, exist_ok=True)
        save_state(name, data)
    except OSError:
        print("state result=not_saved name=%s" % name)
        return False
    return True


def read_told(name):
    """1 つ目の控え。返り = (中の行, 読めたか)。無いのは読めたと数える。"""
    try:
        with open(os.path.join(STATE, name), "rb") as f:
            return f.read().decode("utf-8", "replace").strip().split("\n"), True
    except FileNotFoundError:
        return [], True
    except OSError:
        return [], False


def open_spare(create):
    """2 つ目の控えの今日の file の fd。自分の持ち物の dir(ほかの人に開けない)と普通の file だけを、link を辿らずに開く。
    使えないか、create でなくまだ無ければ None。"""
    try:
        if create:
            try:
                os.mkdir(SPARE, 0o700)
            except FileExistsError:
                pass
        dirfd = os.open(SPARE, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            st = os.fstat(dirfd)
            if st.st_uid != os.getuid() or st.st_mode & 0o077:
                return None
            flags = os.O_RDWR | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK | (os.O_CREAT if create else 0)
            fd = os.open("told_" + time.strftime("%Y%m%d"), flags, 0o600, dir_fd=dirfd)
        finally:
            os.close(dirfd)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
            os.close(fd)
            return None
        return fd
    except OSError:
        return None


def spare_has(fd, line):
    try:
        return line.encode("utf-8") in os.pread(fd, 1 << 20, 0).split(b"\n")
    except OSError:
        return False


def spare_add(fd, line):
    try:
        os.write(fd, (line + "\n").encode("utf-8"))
    except OSError:
        print("state result=spare_not_saved")


def blind_turn(kind):
    """控えが 2 つとも使えない時に送ってよい回か。見回りの知らせは決まった刻の回だけ。"""
    if kind not in PATROL_KINDS:
        return True
    now = time.localtime()
    return now.tm_hour == BLIND_HOUR and now.tm_min < BLIND_MINUTES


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


def read_back(partial, whole=None):
    """D から読んで開き、{名: (大きさ, sha256)} を返す。whole(list)を渡すと固め物の全体の sha256 を足す。"""
    cmd = [sys.executable, "-I", SELF, "--pipe-read", partial]
    if whole is not None:
        cmd.append("--sha")
    rd = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE if whole is not None else None)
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
        rc_z = zd.wait()
        err = rd.stderr.read() if whole is not None else b""
        rc_r = rd.wait()
    if broken or rc_z != 0 or rc_r != 0:
        raise Failed("readback_failed")
    if whole is not None:
        m = re.search(rb"^read_sha256=([0-9a-f]{64})$", err, re.M)
        if not m:
            raise Failed("readback_failed")
        whole.append(m.group(1).decode())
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
    """同じ kind の同じ key は 1 度だけ。家老と殿を別々に記し、送れなかった方は次の回に送り直す。None の宛ては送らない。
    1 つ目の控えが読めないか書けない時は 2 つ目に記す。どちらかに在れば送らない。"""
    for who, fn, text in (("karo", to_karo, karo_text), ("lord", to_lord, lord_text)):
        if text is None:
            continue
        name = "told_%s_%s" % (kind, who)
        told, readable = read_told(name)
        if key in told:
            continue
        # 今日の分だけを残す(key の頭が日付の物)。
        kept = [k for k in told if k[:10] == key[:10] and k]
        # 控えが使えるかを、送る前に同じ大きさの字で書いて確かめる(空白の行は読む時に落ちる)
        sound = readable and keep_state(name, "\n".join(kept + [" " * len(key)]).encode())
        line = "%s\t%s\t%s" % (who, kind, key)
        spare = open_spare(create=not sound)
        try:
            if spare is not None and spare_has(spare, line):
                continue
            if not (sound or spare is not None and notice_cap.room(spare, line) or blind_turn(kind)):
                continue
            if not fn(text):
                continue
            saved = keep_state(name, "\n".join(kept + [key]).encode())
            if not (sound and saved):
                if spare is None:
                    spare = open_spare(create=True)
                if spare is not None:
                    spare_add(spare, line)
        finally:
            if spare is not None:
                os.close(spare)


def stamp():
    return time.strftime("%Y-%m-%d %H:%M:%S")


def alert_old(items, done, now_ns):
    """25 日を過ぎて写せていない物が在れば 1 通。同じ中身は繰り返さない。"""
    old = [i for i in pending(items, done) if now_ns - i.mtime_ns > ALERT_DAYS * DAY_NS]
    if not old:
        keep_state("told_old_karo", b"")
        keep_state("told_old_lord", b"")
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


def seen_on(name, now):
    """旗が入っているのを初めて見た刻。控えが無ければ今を書く。"""
    since = load_epoch(name)
    if not since:
        since = now
        keep_state(name, str(since).encode())
    return since


def check_stale():
    """旗が on で、最後の成功(無ければ on を見た刻)から 26 時間を超えたら知らせる。"""
    if not flag_on():
        try:
            os.unlink(os.path.join(STATE, "on_since"))
        except OSError:
            pass
        return 0
    now = int(time.time())
    since = seen_on("on_since", now)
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


def check_prune_stale():
    """片づけの旗が dry-run か on の間に、終わりの行(prune_end)が 26 時間 出ていなければ知らせる。写しの旗に依らない。
    数え始めは、最後の終わりの行と、旗が入っているのを初めて見た刻の新しい方。3 時から 6 時は知らせない。"""
    if prune_mode() == "off":
        try:
            os.unlink(os.path.join(STATE, "prune_on_since"))
        except OSError:
            pass
        return 0
    now = int(time.time())
    since = seen_on("prune_on_since", now)
    last = load_epoch("prune_last_end")
    if now - max(last, since) <= STALE_HOURS * 3600 or time.localtime(now).tm_hour in QUIET_HOURS:
        return 0
    when = time.strftime("%m-%d %H:%M", time.localtime(last)) if last else "まだ 1 度もありません"
    tell("prune_stale", time.strftime("%Y-%m-%d"),
         "会話の記録の古い元の片づけが %d 時間を超えて 1 度も走り終えていません(最後: %s)。logs/schedule_daily の"
         " session-archive と prune_end の行と常駐を確かめてください。" % (STALE_HOURS, when),
         "会話の記録の古い元の片づけが、%d 時間を超えて 1 度も走り終えていません(最後: %s)。陣が原因を調べます。" % (STALE_HOURS, when))
    return 0


# ---- 本体 ---------------------------------------------------------------------

def flag_value(name):
    path = os.environ.get("SESSION_ARCHIVE_SETTINGS") or os.path.join(ROOT, "config", "settings.yaml")
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError):
        return ""
    inside = False
    for line in lines:
        if re.match(r"^features:", line):
            inside = True
            continue
        if inside and re.match(r"^[^\s#]", line):
            inside = False
        if inside:
            m = re.match(r"^\s+%s:\s*(.*)$" % re.escape(name), line)
            if m:
                return re.sub(r"[\"'\s]", "", re.sub(r"\s*#.*$", "", m.group(1)))
    return ""


def flag_on():
    return flag_value("session_archive") == "on"


def prune_mode():
    value = flag_value("session_prune")
    return value if value in ("dry-run", "on") else "off"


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


# ---- 古い元の片づけ(features.session_prune) ------------------------------------

class Cand:
    """消すかを判じる .jsonl 1 つ。reason が空なら消す予定。"""

    def __init__(self, item, conv):
        self.item, self.conv, self.reason = item, conv, ""
        self.sha, self.expected, self.rows, self.archive, self.whole = "", "", [], "", ""

    def key(self):
        return (self.item.rel, self.item.size, self.item.mtime_ns)


def protected(rel):
    """消す所の 2 つ目の守り: 路のどこかに memory の名が在る物は、相手に入っていても消さない。"""
    return any(part.casefold() in SKIP_DIRS for part in rel.split("/"))


def conversation(rel):
    """同じ会話の物をまとめる鍵: (project, 会話の id)。<id>.jsonl と <id>/ の下は同じ会話。"""
    parts = rel.split("/")
    if len(parts) < 2:
        return (rel,)
    name = parts[1]
    if len(parts) == 2 and name.endswith(".jsonl"):
        name = name[:-len(".jsonl")]
    return (parts[0], name)


def age_reason(mtime_ns, now_ns):
    if mtime_ns > now_ns:
        return "future"
    return "young" if now_ns - mtime_ns < PRUNE_DAYS * DAY_NS else ""


def dest_rows():
    """D の揃った組の一覧から {(路, 大きさ, 更新の刻): [(固め物の名, sha256), 新しい順]}。読むだけ。"""
    bo, rows = Backoff(), {}
    names = set(call_retry(bo, os.listdir, DEST))
    for name in sorted(names, reverse=True):
        m = MANIFEST_RE.match(name)
        if not m or m.group(1) + ".tar.zst" not in names:
            continue
        data = b"".join(read_blocks(os.path.join(DEST, name), bo))
        for line in data.split(b"\n"):
            f = line.split(b"\t", 3)
            if len(f) == 4 and re.fullmatch(rb"[0-9a-f]{64}", f[0]):
                for key in parse_manifest(line):
                    rows.setdefault(key, []).append((m.group(1) + ".tar.zst", f[0].decode("ascii")))
    return rows


# -- 使っている process --

def process_holds(root):
    """(置き場の下を開いている・居る路の集まり, 自分の持ち主の process の命令の行の字)。読み切れなければ Failed。"""
    me, mine, prefix = os.getuid(), os.getpid(), root + "/"
    paths, words = set(), []
    for name in os.listdir("/proc"):
        if not name.isdigit() or int(name) == mine:
            continue
        base = os.path.join("/proc", name)
        for attempt in range(5):
            try:
                if os.stat(base).st_uid != me:
                    break
                targets = [os.readlink(os.path.join(base, "cwd"))]
                for fd in os.listdir(os.path.join(base, "fd")):
                    try:
                        targets.append(os.readlink(os.path.join(base, "fd", fd)))
                    except FileNotFoundError:
                        pass    # 見ている間に閉じた
                with open(os.path.join(base, "cmdline"), "rb") as f:
                    words.append(f.read().decode("utf-8", "surrogateescape"))
                paths.update(t for t in targets if t.startswith(prefix))
                break
            except OSError:
                if gone(base):
                    break
                if attempt == 4:
                    raise Failed("proc_unreadable")
                time.sleep(0.2)
    return paths, words


def gone(base):
    try:
        with open(os.path.join(base, "stat"), encoding="utf-8", errors="replace") as f:
            return f.read().rsplit(")", 1)[1].split()[0] in ("Z", "X")
    except FileNotFoundError:
        return True
    except (OSError, IndexError):
        return False


def session_registry(root):
    """生きている process の会話の登録(<相手の根の隣>/sessions/<pid>.json)の字。ほかの名の file は開かない。"""
    top, texts = os.path.join(os.path.dirname(root), "sessions"), []
    try:
        names = os.listdir(top)
    except FileNotFoundError:
        return texts
    except OSError:
        raise Failed("sessions_unreadable")
    for name in names:
        m = re.fullmatch(r"(\d+)\.json", name)
        if not m or not os.path.exists("/proc/" + m.group(1)):
            continue
        try:
            with open(os.path.join(top, name), "rb") as f:
                texts.append(f.read(1 << 20).decode("utf-8", "surrogateescape"))
        except FileNotFoundError:
            continue
        except OSError:
            raise Failed("sessions_unreadable")
    return texts


class Holds:
    def __init__(self, root):
        self.root, self.at = root, None

    def in_use(self, conv, fresh=0):
        """fresh 秒より古い調べは使わない。消す直前は 0(毎回調べ直す)。"""
        if self.at is None or time.monotonic() - self.at >= fresh:
            self.paths, self.words = process_holds(self.root)
            self.registry = session_registry(self.root)
            self.at = time.monotonic()
        base = os.path.join(self.root, *conv)
        if any(p == base or p == base + ".jsonl" or p.startswith((base + "/", base + ".jsonl (")) for p in self.paths):
            return True
        sid = conv[-1]
        if any(sid in t for t in self.registry):
            return True
        # 短い名は別の命令の行にたまたま入るので、会話の id らしい長さの時だけ命令の行を見る
        return len(sid) >= 16 and any(sid in w for w in self.words)


# -- 消す直前の確かめ --

def open_parent(rootfd, rel):
    """相手の根から 1 段ずつ、symlink を辿らず、同じ disk の中だけを下る。返り = (親の fd, 名)。"""
    parts = rel.split("/")
    if not rel or rel.startswith("/") or any(p in ("", ".", "..") for p in parts):
        raise OSError(errno.EINVAL, "bad path")
    dev, fd = os.fstat(rootfd).st_dev, os.dup(rootfd)
    try:
        for part in parts[:-1]:
            nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = nxt
            if os.fstat(fd).st_dev != dev:
                raise OSError(errno.EXDEV, "other device")
    except OSError:
        os.close(fd)
        raise
    return fd, parts[-1]


def still_same(st, item, dev, now_ns):
    """今の stat が、判じた時の物のままで、今も消してよい形か。返り = 残す訳(良ければ "")。"""
    if not stat.S_ISREG(st.st_mode):
        return "not_regular"
    if st.st_dev != dev:
        return "other_device"
    if st.st_nlink != 1:
        return "hardlink"
    if st.st_size != item.size or st.st_mtime_ns != item.mtime_ns:
        return "changed"
    return age_reason(st.st_mtime_ns, now_ns)


def conversation_recent(root, conv, now_ns):
    """消す直前にもう 1 度: 同じ会話のどれかの file が新しい(か未来の刻)か。読めなければ真。"""
    if len(conv) < 2:
        return False
    base = os.path.join(root, *conv)

    def broken(e):
        if e.errno != errno.ENOENT:
            raise e

    try:
        found = [base + ".jsonl"]
        for top, _, files in os.walk(base, followlinks=False, onerror=broken):
            found += [os.path.join(top, n) for n in files]
        for path in found:
            try:
                st = os.lstat(path)
            except FileNotFoundError:
                continue
            if stat.S_ISREG(st.st_mode) and age_reason(st.st_mtime_ns, now_ns):
                return True
    except OSError:
        return True
    return False


def prune_one(rootfd, root, cand, holds, remove, record):
    """消す直前の全部の確かめ。通れば、remove の時だけ記してから消す。返り = 残す訳(良ければ "")。"""
    item, now_ns = cand.item, time.time_ns()
    if protected(item.rel):
        return "memory"
    if not item.rel.endswith(".jsonl"):
        return "not_jsonl"
    try:
        pfd, name = open_parent(rootfd, item.rel)
    except OSError as e:
        return "vanished" if e.errno == errno.ENOENT else "outside"
    try:
        dev = os.fstat(rootfd).st_dev
        why = still_same(os.stat(name, dir_fd=pfd, follow_symlinks=False), item, dev, now_ns)
        if why:
            return why
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=pfd)
        h = hashlib.sha256()
        with os.fdopen(fd, "rb") as f:
            for chunk in iter(lambda: f.read(CHUNK), b""):
                h.update(chunk)
        cand.sha = h.hexdigest()
        if cand.sha != cand.expected:
            return "source_differs"
        if conversation_recent(root, cand.conv, now_ns):
            return "conversation_young"
        if holds.in_use(cand.conv):
            return "in_use"
        # 読んでいる間と調べている間に変わっていないか、消す直前にもう 1 度
        why = still_same(os.stat(name, dir_fd=pfd, follow_symlinks=False), item, dev, time.time_ns())
        if why:
            return why
        if remove:
            try:
                record("remove", cand)     # 消す前に書く。書けなければ回の全部を失敗にし、消さない
            except OSError:
                raise Failed("record_failed")
            try:
                os.unlink(name, dir_fd=pfd)
            except OSError:
                record("failed", cand)
                return "unlink_failed"
        return ""
    except FileNotFoundError:
        return "vanished"
    except OSError as e:
        if not only_this_one(e):
            raise
        return "unreadable"
    finally:
        os.close(pfd)


# -- 記録と門 --

def append_line(name, fields):
    data = ("\t".join(str(f) for f in fields) + "\n").encode("utf-8", "surrogateescape")
    fd = os.open(os.path.join(PSTATE, name), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    try:
        while data:
            data = data[os.write(fd, data):]
        os.fsync(fd)
    finally:
        os.close(fd)


def state_lines(name):
    try:
        with open(os.path.join(PSTATE, name), "rb") as f:
            data = f.read()
    except FileNotFoundError:
        return []
    return [line.split("\t") for line in data.decode("utf-8", "surrogateescape").split("\n") if line]


def record_deleted(status, cand):
    append_line("deleted.tsv", (time.strftime("%Y-%m-%dT%H:%M:%S"), status, cand.item.rel, cand.item.size,
                                cand.item.mtime_ns, cand.sha, cand.archive, cand.whole))


def amount_line():
    """1 回の量の線。runs.tsv の ふつうの回(normal)の直近 7 回の中央の値の 3 倍と、下限の大きい方。"""
    floor = int(os.environ.get("SESSION_PRUNE_LINE_FLOOR") or 2 * GIB)
    samples = [int(c[3]) for c in state_lines("runs.tsv") if len(c) == 4 and c[1] == "normal" and c[3].isdigit()][-7:]
    return max(floor, 3 * int(statistics.median(samples))) if samples else floor


def sha_of_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(CHUNK), b""):
            h.update(chunk)
    return h.hexdigest()


def yaml_field(text, key):
    m = re.search(r"^%s:[ \t]*(.*?)[ \t]*(?:[ \t]#.*)?$" % key, text, re.M)
    return m.group(1).strip("\"'") if m else ""


def find_pass():
    """使っていない合格の記しのいちばん新しい物 → (記しの sha256, {(路, 大きさ, 更新の刻): sha256})。無ければ None。"""
    top = os.path.join(ROOT, "queue", "reports")
    used = {c[0] for c in state_lines("used_pass.tsv")}
    try:
        names = [n for n in os.listdir(top) if n.startswith("session_prune_pass") and n.endswith(".yaml")]
    except OSError:
        return None
    paths = [os.path.join(top, n) for n in names]
    for path in sorted(paths, key=os.path.getmtime, reverse=True):
        try:
            with open(path, "rb") as f:
                raw = f.read()
            text = raw.decode("utf-8")
            mark = hashlib.sha256(raw).hexdigest()
            if mark in used or yaml_field(text, "qa_decision") != "pass" or yaml_field(text, "checked_by") != "gunshi":
                continue
            listed = os.path.realpath(os.path.join(ROOT, yaml_field(text, "list")))
            if os.path.dirname(listed) != os.path.realpath(PSTATE) or sha_of_file(listed) != yaml_field(text, "sha256"):
                continue
            rows = {}
            with open(listed, "rb") as f:
                for line in f.read().decode("utf-8", "surrogateescape").split("\n"):
                    c = line.split("\t")
                    if len(c) == 8 and c[0] == "消す予定":
                        rows[(c[2], int(c[3]), int(c[5]))] = c[6]
        except (OSError, UnicodeError, ValueError):
            continue
        if rows:
            return mark, rows
    return None


def write_list(cands, mode, hold):
    """一覧を新しい名で書く。返り = (相対の路, sha256)。"""
    base = "list_" + time.strftime("%Y%m%d_%H%M%S")
    out = ["# session_prune mode=%s at=%s days=%d hold=%s" % (mode, stamp(), PRUNE_DAYS, hold or "no"),
           "# 判じ\t訳\t路\t大きさ\t更新の刻\t更新の刻(ns)\tsha256\tD の固め物"]
    for c in cands:
        out.append("\t".join((
            "残す" if c.reason else "消す予定",
            c.reason or "D の写しと元が同じ・%d 日より古い" % PRUNE_DAYS,
            c.item.rel.replace("\t", " ").replace("\n", " ").replace("\r", " "), str(c.item.size),
            time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(c.item.mtime_ns // 10 ** 9)), str(c.item.mtime_ns),
            c.sha or "-", c.archive or "-")))
    data = ("\n".join(out) + "\n").encode("utf-8", "surrogateescape")
    for n in range(1, 100):
        name = "%s%s.tsv" % (base, "" if n == 1 else "_%d" % n)
        try:
            fd = os.open(os.path.join(PSTATE, name), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            continue
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        return os.path.join("logs", "session_prune", name), hashlib.sha256(data).hexdigest()
    raise Failed("name_exists")


def alert_prune_failed(reason):
    tell("prune_failed", "%s %s" % (time.strftime("%Y-%m-%d"), reason),
         "会話の記録の古い元の片づけに失敗しました(訳: %s・%s)。確かめられない物は消していません。" % (reason, stamp()),
         "会話の記録の古い元の片づけに失敗しました。確かめられない物は消していません。陣が原因を調べます。")


def alert_prune_damaged(count):
    tell("prune_damaged", time.strftime("%Y-%m-%d"),
         "会話の記録の片づけ: D の写しが読めないか元と違う物が %d 件あり、消さずに残しました(%s)。"
         "logs/session_prune/ の一覧の訳(d_unreadable・d_differs・archive_changed)を見てください。" % (count, stamp()),
         "会話の記録の D ドライブの写しの %d 件が、読めないか元と違います。元の記録は消さずに残しました。陣が原因を調べます。"
         % count)


def alert_prune_held(hold, files, size, listed, digest):
    why = "初めての消し" if hold == "need_pass" else "1 回の量がいつもより多い"
    tell("prune_held", "%s %s" % (time.strftime("%Y-%m-%d"), hold),
         "会話の記録の片づけを止めました(訳: %s)。消す予定 %d 件・%.2fMB。一覧 %s(sha256 %s)を軍師に点検させ、"
         "queue/reports/session_prune_pass_<名>.yaml を置くと次の回に消します。" % (why, files, size / 1024 ** 2,
                                                                       listed, digest),
         # 初めての止めは決めた手順なので家老だけ。量の異常は殿へも
         None if hold == "need_pass" else
         "会話の記録の古い元の片づけは、まだ何も消さずに止めています(訳: %s・%d 件・%.2fMB)。軍師が一覧を点検します。"
         % (why, files, size / 1024 ** 2))


def prune_end(result, reason):
    """片づけの走りの終わりの 1 行。見張り(config/cleanup_jobs.yaml の session_prune)がこの行だけを読む。
    同じ刻を控え、--check-stale が走りの途絶えを見る。"""
    print("prune_end result=%s reason=%s at=%s" % (result, reason, stamp()))
    keep_state("prune_last_end", str(int(time.time())).encode())


# -- 本体 --

def verify_archive(name, known):
    """固め物を D から読み直す。返り = (残す訳, {名: (大きさ, sha256)}, 全体の sha256)。"""
    whole = []
    try:
        got = read_back(os.path.join(DEST, name), whole)
    except Failed as e:
        if str(e) == "terminated":
            raise
        return "d_unreadable", {}, ""
    except (OSError, TimeoutError):
        return "d_unreadable", {}, ""
    finally:
        # 読み返しの途中の停止の合図は read_back の中で飲まれ得るので、ここで見直して打ち切る
        if signal.getsignal(signal.SIGTERM) == signal.SIG_IGN:
            raise Failed("terminated")
    if known.get(name, whole[0]) != whole[0]:
        return "archive_changed", {}, whole[0]
    if name not in known:
        known[name] = whole[0]
        append_line("archives.tsv", (name, whole[0], os.path.getsize(os.path.join(DEST, name)), stamp()))
    return "", got, whole[0]


def prune(mode):
    """返り = 終了コード。mode は dry-run か on。"""
    t0 = time.monotonic()
    if time.localtime().tm_hour in QUIET_HOURS:
        print("prune result=skipped reason=quiet_hours at=%s" % stamp())
        return 0
    deadline = t0 + float(os.environ.get("SESSION_PRUNE_MAX_SEC") or 600)
    try:
        if not mount_ok() or not os.path.isdir(DEST):
            raise Failed("dest_not_mounted")
        os.makedirs(PSTATE, exist_ok=True)
        root = os.path.realpath(SRC)
        items, _, _ = scan()
        rows = dest_rows()
        holds = Holds(root)
        now_ns = time.time_ns()

        newest, other = {}, []
        for it in items:
            conv = conversation(it.rel)
            # 未来の刻は、どの刻より新しいと数える
            newest[conv] = max(newest.get(conv, 0), it.mtime_ns)
            if not it.rel.endswith(".jsonl"):
                other.append(it)
        cands, young = [], 0
        for it in items:
            if not it.rel.endswith(".jsonl") or protected(it.rel):
                continue
            own = age_reason(it.mtime_ns, now_ns)
            if own == "young":
                young += 1
                continue
            c = Cand(it, conversation(it.rel))
            c.rows = rows.get(c.key(), [])
            if own:
                c.reason = own
            elif len(c.conv) > 1 and age_reason(newest[c.conv], now_ns):
                c.reason = "conversation_young"
            elif holds.in_use(c.conv, fresh=60):
                c.reason = "in_use"
            elif not c.rows:
                c.reason = "not_in_d"
            cands.append(c)

        planned = [c for c in cands if not c.reason]
        planned_bytes = sum(c.item.size for c in planned)
        first = not os.path.exists(os.path.join(PSTATE, "first_done"))
        hold = ""
        if planned and first:
            hold = "need_pass"
        elif planned and planned_bytes > amount_line():
            hold = "too_large"
        passed = find_pass() if hold and mode == "on" else None
        if passed and not any(c.key() in passed[1] for c in planned):
            passed = None       # 今の予定に 1 行も当たらない古い記しは、無いのと同じ(止めて知らせる)
        held = bool(hold) and mode == "on" and passed is None
        if passed:
            for c in planned:
                if c.key() not in passed[1]:
                    c.reason = "not_in_pass"

        known = {c[0]: c[1] for c in state_lines("archives.tsv") if len(c) == 4}
        remove = mode == "on" and not held
        if remove and first:
            # 許しの条件: 初めて消す前に、D の写しから 1 件を実際に戻し、元と中身が同じ事を確かめる
            sample = next((c for c in planned if not c.reason), None)
            if sample:
                ok, said, out = restore_one(rows, sample.key(), None)
                print("prune restore_check=%s source=%s restored_dir=%s" % ("ok" if ok else "failed",
                                                                          said["source"], out))
                if not ok or said["source"] != "same":
                    raise Failed("restore_check_failed")
        deleted, deleted_bytes, cut = 0, 0, False
        rootfd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
        try:
            todo, level = [c for c in cands if not c.reason], 0
            while todo:
                groups, rest = {}, []
                for c in todo:
                    if level < len(c.rows):
                        groups.setdefault(c.rows[level][0], []).append(c)
                for name in sorted(groups, reverse=True):
                    if time.monotonic() > deadline:
                        cut = True
                        for c in groups[name]:
                            c.reason = "time_limit"
                        continue
                    why, got, whole = verify_archive(name, known)
                    for c in groups[name]:
                        digest = c.rows[level][1]
                        bad = why or ("" if got.get(c.item.rel) == (c.item.size, digest) else "d_differs")
                        if bad:
                            c.reason = bad
                            if level + 1 < len(c.rows):
                                rest.append(c)     # 同じ版が別の組にも在れば、そちらで確かめる
                            continue
                        c.reason, c.archive, c.whole, c.expected = "", name, whole, digest
                        if passed and passed[1][c.key()] != digest:
                            c.reason = "not_in_pass"
                        elif time.monotonic() > deadline:
                            cut, c.reason = True, "time_limit"
                        else:
                            c.reason = prune_one(rootfd, root, c, holds, remove, record_deleted)
                            if not c.reason and remove:
                                deleted += 1
                                deleted_bytes += c.item.size
                todo, level = rest, level + 1
        finally:
            os.close(rootfd)
            if remove and deleted:
                append_line("runs.tsv", (stamp(), "passed" if passed else "normal", deleted, deleted_bytes))

        # 初めの回と記しの回は、時間で切れずに 1 件でも消せた時に「済んだ」とする(切れた時は次の回も同じ記し)
        if remove and deleted and not cut:
            if passed:
                append_line("used_pass.tsv", (passed[0], stamp()))
            if first:
                append_line("first_done", (stamp(), passed[0]))

        damaged = sum(c.reason in ("d_unreadable", "d_differs", "archive_changed") for c in cands)
        listed, digest = write_list(cands, mode, hold)
        final = [c for c in cands if not c.reason]
        kept = {}
        for c in cands:
            if c.reason:
                kept[c.reason] = kept.get(c.reason, 0) + 1
        old_other = [i for i in other if not age_reason(i.mtime_ns, now_ns)]
        print("prune result=%s mode=%s at=%s planned_files=%d planned_bytes=%d deleted_files=%d deleted_bytes=%d "
              "young_files=%d %s %s time_cut=%s elapsed_s=%.1f"
              % ("held" if held else "ok", mode, stamp(), 0 if remove else len(final),
                 0 if remove else sum(c.item.size for c in final), deleted, deleted_bytes, young,
                 size_line("other", other), size_line("other_old", old_other),
                 "yes" if cut else "no", time.monotonic() - t0))
        print("prune hold=%s %s" % (hold or "no", " ".join("kept_%s=%d" % kv for kv in sorted(kept.items()))))
        print("prune list=%s list_sha256=%s" % (listed, digest))
        if damaged:
            alert_prune_damaged(damaged)
        if held:
            alert_prune_held(hold, len(final), sum(c.item.size for c in final), listed, digest)
        if damaged:
            prune_end("failed", "d_damaged")
        else:
            prune_end("held" if held else "ok", hold if held else "none")
        return 0
    except Exception as e:      # 想定外の誤りも片づけの失敗として知らせる(写しの失敗の知らせにしない)
        reason = str(e) if isinstance(e, Failed) else type(e).__name__
        print("prune result=failed reason=%s at=%s" % (reason, stamp()))
        prune_end("failed", reason)
        alert_prune_failed(reason)
        return 1


# -- 戻して確かめる --

def restore_one(rows, key, record):
    """D の写しから 1 版を .work の下の新しい dir へ戻し、一覧・元・消した記録と照らす。元には触れない。
    返り = (合ったか, {manifest・source・deleted_record の判じ}, 戻した dir)。"""
    name, digest = rows[key][0]
    parts = key[0].split("/")
    if key[0].startswith("/") or any(p in ("", ".", "..") for p in parts):
        raise Failed("bad_path")
    top = os.path.join(ROOT, ".work", "session_restore")
    os.makedirs(top, exist_ok=True)
    out = tempfile.mkdtemp(prefix=time.strftime("%Y%m%d_%H%M%S_"), dir=top)
    target = os.path.join(out, *parts)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    rd = subprocess.Popen([sys.executable, "-I", SELF, "--pipe-read", os.path.join(DEST, name)],
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    zd = subprocess.Popen(["zstd", "-q", "-dc"], stdin=rd.stdout, stdout=subprocess.PIPE)
    rd.stdout.close()
    found = ""
    try:
        with tarfile.open(fileobj=zd.stdout, mode="r|") as tar:
            for m in tar:
                if m.name != key[0] or not m.isreg() or found:
                    continue
                f, h = tar.extractfile(m), hashlib.sha256()
                with open(target, "xb") as w:
                    for chunk in iter(lambda: f.read(CHUNK), b""):
                        h.update(chunk)
                        w.write(chunk)
                os.utime(target, ns=(key[2], key[2]))
                found = h.hexdigest()
        while zd.stdout.read(CHUNK):
            pass
    except (tarfile.TarError, OSError):
        found = ""
    finally:
        zd.stdout.close()
        rc = (zd.wait(), rd.wait())
    source = "absent"
    try:
        st = os.lstat(os.path.join(SRC, *parts))
        if stat.S_ISREG(st.st_mode) and (st.st_size, st.st_mtime_ns) == (key[1], key[2]):
            source = "same" if sha_of_file(os.path.join(SRC, *parts)) == found else "differs"
        else:
            source = "changed"
    except FileNotFoundError:
        pass
    recorded = "none" if not record else ("same" if record[5] == found else "differs")
    ok = rc == (0, 0) and bool(found) and found == digest and "differs" not in (source, recorded)
    said = {"manifest": "same" if found == digest else "differs", "source": source, "deleted_record": recorded}
    return ok, said, out


def plain_name(name):
    """log の 1 行に出せる形の名。"""
    text = name.encode("utf-8", "backslashreplace").decode("utf-8")
    return "".join(c if c.isprintable() else "?" for c in text)


def sweep_restored(mode):
    """戻した写し(.work/session_restore/ の直下の、道具が付ける形の名の dir)のうち、名の刻が 24 時間より前の物を消す。
    on は消し、dry-run は一覧だけ。形の合わない名・link・file は残して名を出し、未来の刻も残す。.work か
    session_restore が link か dir でなければ何もしない。3 時から 6 時は何もしない。D は要らない。"""
    if time.localtime().tm_hour in QUIET_HOURS:
        return
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    try:
        workfd = os.open(os.path.join(ROOT, ".work"), flags)
        try:
            fd = os.open("session_restore", flags, dir_fd=workfd)
        finally:
            os.close(workfd)
    except FileNotFoundError:
        return
    except OSError as e:
        print("restore_sweep result=skipped reason=%s" % type(e).__name__)
        return
    try:
        now = time.time()
        for name in sorted(os.listdir(fd)):
            try:
                st = os.stat(name, dir_fd=fd, follow_symlinks=False)
                m = RESTORED_RE.match(name)
                try:
                    made = time.mktime(time.strptime(m.group(1), "%Y%m%d_%H%M%S")) if m else None
                except (ValueError, OverflowError):
                    made = None
                why = ("link" if stat.S_ISLNK(st.st_mode) else "not_dir" if not stat.S_ISDIR(st.st_mode)
                       else "other_name" if made is None else "future" if made > now else "")
                if why:
                    print("restore_sweep keep name=%s reason=%s" % (plain_name(name), why))
                elif now - made > RESTORE_KEEP_SEC:
                    if mode == "on":
                        shutil.rmtree(name, dir_fd=fd)     # 中の link は辿らず、link だけを外す
                    print("restore_sweep %s name=%s" % ("removed" if mode == "on" else "would_remove",
                                                        plain_name(name)))
            except OSError as e:
                print("restore_sweep failed name=%s reason=%s" % (plain_name(name), type(e).__name__))
    finally:
        os.close(fd)


def restore_check(rel):
    """--restore-check。路が無ければ、最後に消した物(無ければ D の一覧の新しい組の 1 件)。"""
    if not mount_ok() or not os.path.isdir(DEST):
        print("restore result=failed reason=dest_not_mounted")
        return 1
    rows = dest_rows()
    gone_rows = [c for c in state_lines("deleted.tsv") if len(c) == 8 and c[1] == "remove"]
    if rel is None and gone_rows:
        rel = gone_rows[-1][2]
    record = next((c for c in reversed(gone_rows) if c[2] == rel), None)
    keys = sorted((k for k in rows if rel is None or k[0] == rel), key=lambda k: (rows[k][0][0], k))
    if record:
        keys = [k for k in keys if (str(k[1]), str(k[2])) == (record[3], record[4])]
    if not keys:
        print("restore result=failed reason=not_in_d")
        return 1
    ok, said, out = restore_one(rows, keys[-1], record)
    print("restore note=この戻した写しは 24 時間で消えます。残すなら別の所へ写す(旗 features.session_prune が on の時)")     # 結果の行を最後に置く
    print("restore result=%s at=%s manifest=%s source=%s deleted_record=%s restored_dir=%s"
          % ("ok" if ok else "failed", stamp(), said["manifest"], said["source"], said["deleted_record"], out))
    return 0 if ok else 1


def on_term(signum, frame):
    """時間切れ(timeout)や停止で切られた時も、失敗として知らせてから終わる。"""
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise Failed("terminated")


def main(argv):
    if argv[:1] == ["--pipe-write"] and len(argv) == 2:
        return pipe_write(argv[1])
    if argv[:1] == ["--pipe-read"] and len(argv) in (2, 3):
        return pipe_read(argv[1], argv[2:] == ["--sha"])
    if argv == ["--check-stale"]:
        os.umask(0o077)
        check_stale()
        return check_prune_stale()
    restoring = argv[:1] == ["--restore-check"] and len(argv) <= 2
    if argv not in (["--dry-run"], ["--once"], ["--daily"], ["--prune"]) and not restoring:
        sys.stderr.write("Usage: session_archive.py --dry-run | --once | --daily | --check-stale | --prune |"
                         " --restore-check [相対路]\n")
        return 2
    parse_faults()
    copying = argv == ["--once"] or (argv == ["--daily"] and flag_on())
    mode = prune_mode() if argv in (["--daily"], ["--prune"]) else "off"
    if argv in (["--daily"], ["--prune"]) and not copying and mode == "off":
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
        if restoring:
            return restore_check(argv[1] if len(argv) == 2 else None)
        rc = 0
        if copying:
            rc, items, done, bad_files, bad_dirs = archive()
            alert_old(items, done, time.time_ns())
            alert_unreadable(bad_files, bad_dirs)
        if mode != "off":
            sweep_restored(mode)        # 戻した写しは .work の中だけ。D と写しの成否に依らない
        if mode != "off" and rc == 0:
            rc = prune(mode)
        elif mode != "off":
            prune_end("failed", "copy_failed")
        return rc
    except Exception as e:  # 想定外の誤りも知らせる(traceback は file の名を含み得るので出さない)
        reason = str(e) if isinstance(e, Failed) else type(e).__name__
        print("result=failed reason=%s at=%s" % (reason, stamp()))
        if mode != "off":
            prune_end("failed", reason)     # 知らせより先に出す(知らせの中で落ちても行が残る)
        if argv == ["--prune"]:
            alert_prune_failed(reason)
        elif argv != ["--dry-run"] and not restoring:
            alert_failure(reason)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
