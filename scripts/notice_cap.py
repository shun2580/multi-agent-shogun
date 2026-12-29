#!/usr/bin/env python3
"""知らせの 2 つ目の控え(cmd_541)。呼び手の控え(1 つ目)が書けない・読めない時も、同じ訳の知らせを 1 日 2 通までにする。

呼び手は scripts/factory/schedule-guard(bash)と scripts/job_watch.py。1 つ目の控えは呼び手が今までどおり持ち、
送る前に may で聞き、送れた後に sent で記す。
  notice_cap.py may  <1 つ目の控えの路> <宛て> <訳の名> <日 YYYY-MM-DD> <刻 HH:MM>   終了 0=送ってよい・3=送らない
  notice_cap.py sent <1 つ目の控えの路> <宛て> <訳の名> <日>
判じ: 1 つ目の控えが使える時は送ってよい(呼び手の控えだけで決まる=今までどおり)。使えない時だけ 2 つ目を見て、
在れば送らない。2 つとも使えない時は、09:00 から 09:05 の間だけ送る。
2 つ目の控え: /dev/shm/shogun-notice-cap-<uid>-<1 つ目の控えの dir の hash>/told_<日>。dir は 0700・file は 0600 で、
どちらも自分の持ち物でなければ使わず、link は辿らない。中身は 宛て<TAB>訳の名 の行だけ(日は file の名)。
NOTICE_CAP_SPARE で dir を差し替える(試験の口)。何も送らない。消すのは自分の試し書きの file だけ。
"""
import hashlib
import os
import stat
import sys

BLIND_FROM, BLIND_TO = "09:00", "09:05"


def spare_dir(mark):
    where = os.path.dirname(os.path.realpath(mark))
    return os.environ.get("NOTICE_CAP_SPARE") or "/dev/shm/shogun-notice-cap-%d-%s" % (
        os.getuid(), hashlib.sha256(os.fsencode(where)).hexdigest()[:12])


def open_spare(mark, day, create):
    """その日の 2 つ目の控えの fd。使えなければ None。create=False の時は在る物を開くだけ。"""
    where = spare_dir(mark)
    try:
        if create:
            try:
                os.mkdir(where, 0o700)
            except FileExistsError:
                pass
        dirfd = os.open(where, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            info = os.fstat(dirfd)
            if info.st_uid != os.getuid() or info.st_mode & 0o077:
                return None
            flags = os.O_RDWR | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK | (os.O_CREAT if create else 0)
            fd = os.open("told_%s" % day.replace("-", ""), flags, 0o600, dir_fd=dirfd)
        finally:
            os.close(dirfd)
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            os.close(fd)
            return None
        return fd
    except OSError:
        return None


def has(fd, line):
    try:
        os.lseek(fd, 0, os.SEEK_SET)
        return line.encode() in os.read(fd, 1 << 16).split(b"\n")
    except OSError:
        return False


def mark_kept(mark):
    """1 つ目の控えが読めて書けそうか。在る file の権と、同じ dir への試し書き(満杯・読むだけの disk)で見る。"""
    if os.path.lexists(mark) and (not os.path.isfile(mark) or not os.access(mark, os.R_OK | os.W_OK)):
        return False
    probe = "%s.probe.%d" % (mark, os.getpid())
    try:
        with open(probe, "x", encoding="utf-8") as f:
            f.write("probe\n")
        return True
    except OSError:
        return False
    finally:
        try:
            os.unlink(probe)
        except OSError:
            pass


def may(mark, who, kind, day, clock, kept=None):
    """送ってよいか。kept を渡せば、1 つ目の控えの書ける・書けないは呼び手の判じを使う。"""
    if mark_kept(mark) if kept is None else kept:
        return True
    fd = open_spare(mark, day, create=True)
    if fd is None:
        return BLIND_FROM <= clock <= BLIND_TO
    try:
        return not has(fd, "%s\t%s" % (who, kind))
    finally:
        os.close(fd)


def sent(mark, who, kind, day):
    """送れた事を 2 つ目の控えに記す。記せなくても誤りにしない。"""
    fd = open_spare(mark, day, create=True)
    if fd is None:
        return
    try:
        line = "%s\t%s" % (who, kind)
        if not has(fd, line):
            os.write(fd, (line + "\n").encode())
    except OSError:
        pass
    finally:
        os.close(fd)


def main(argv):
    if len(argv) == 6 and argv[0] == "may":
        return 0 if may(*argv[1:]) else 3
    if len(argv) == 5 and argv[0] == "sent":
        sent(*argv[1:])
        return 0
    sys.stderr.write("Usage: notice_cap.py may <mark> <who> <kind> <day> <HH:MM> | sent <mark> <who> <kind> <day>\n")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
