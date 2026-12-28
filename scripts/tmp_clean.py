#!/usr/bin/env python3
"""tmp_clean.py: remove the leftovers of tests and builds directly under /tmp (cmd_541, extra 5).

Usage: tmp_clean.py [--observe | --daily]
  Flag features.tmp_clean in config/settings.yaml: off (default; a missing key or an unknown value is off)
  = do nothing; observe = list only; on = remove, but only through the gate below. --observe lists only,
  whatever the flag says (there is no option that turns removing on). --daily is the call of
  scripts/factory/schedule-daily, once a day: the same run, plus one line in runs.tsv.

/tmp is outside the project, so removing there is an exception to D002. The lord allowed it (2026-12-28)
for the four names of RULES only, older than DAYS days and in use by nobody, after the gunshi has passed
PASS_DAYS day list (one list: the lord's change of 2026-12-28, factory287; DAYS, the age of an entry, is
another number and did not change). So the flag alone removes nothing: the gate needs the gunshi's pass mark
for PASS_DAYS day list, and no mark of the gunshi that is not a pass.
  mark = queue/reports/tmp_clean_pass_<any>.yaml
      list: logs/tmp_clean/list_<YYYY-MM-DD>.tsv
      sha256: <sha256 of that list file>
      qa_decision: pass
      checked_by: gunshi
  (the same four fields as the mark of the clean-up of finished copies). A list that could not be judged
  (blind=yes in its first line) does not count. A mark with another qa_decision stops all removing until
  the lord has answered and the mark is changed or moved away.

What may be removed: only an entry DIRECTLY under the root whose name and type match RULES (things the
tools of this camp make again by themselves). Every other entry is left, and the big ones are named in
the output. An entry is removed only when ALL of these hold, and when anything cannot be read it is left:
  - it is not a symlink, and it and everything in it belongs to this user;
  - no mount point at or under it, and nothing in it is on another device;
  - nothing in it was changed (ctime, mtime; atime of files) in the last DAYS days. A time in the future
    of mtime or atime says nothing (touch can set it) and is ignored; ctime cannot be set and always counts;
  - no process of this user has its cwd, root, exe, an open file or a map in it, names it on its command
    line, and no bound unix socket is in it. A process of this user that cannot be read keeps EVERYTHING.
    Processes of other users (root) cannot be read and are NOT seen: this is what stays at risk.
All of this is looked at again just before each removal. Symlinks are never followed.

Records, all under logs/tmp_clean/:
  list_<YYYY-MM-DD>.tsv  the day's list for the gunshi: every entry that has one of the four names (and the big
                         ones off the list), with its size, the verdict, the reason, and whether the previous
                         list already had it. The newest KEEP_LISTS are kept, and every list a mark names; a
                         list that a mark names is not written again.
  runs.tsv               only --daily: time <TAB> ok|ng <TAB> - | other <TAB> short text (read by the watcher)
  last.tsv               every entry of the last run
  tmp_clean.log          one line per removed entry and one per run; only the last LOG_KEEP lines are kept
This tool sends no notice to anybody.

Exit: 0 = done, 1 = a removal failed or the run stopped early for an error, 2 = bad use or a root that is
refused, 3 = another run holds the lock. A run that could read nothing exits 0 and writes ng in runs.tsv.

For the tests only, and honoured only when the root is not DEFAULT_ROOT: TMP_CLEAN_SETTINGS,
TMP_CLEAN_LOG_DIR, TMP_CLEAN_PROC, TMP_CLEAN_NOW (epoch seconds), TMP_CLEAN_MAX_ENTRIES,
TMP_CLEAN_MAX_SECONDS. TMP_CLEAN_ROOT chooses another root, which must hold the file TEST_MARK (so that a
stray variable cannot turn this into a tool that deletes in any folder).
"""
import fcntl
import glob
import hashlib
import os
import re
import stat
import sys
import time

DEFAULT_ROOT = "/tmp"
TEST_MARK = ".tmp_clean_test_root"   # a root other than DEFAULT_ROOT is refused without it
RULES = (
    # (rule, name, type: d = directory, f = regular file)
    ("bats", re.compile(r"bats-run-[A-Za-z0-9]{6}\Z"), "d"),
    ("go-build", re.compile(r"go-build[0-9]+\Z"), "d"),
    ("node-cache", re.compile(r"node-compile-cache\Z"), "d"),
    # native libraries that a Bun program (opencode) writes out each time it starts
    ("bun-lib", re.compile(r"\.[0-9a-f]{16}-[0-9a-f]{8}\.so\Z"), "f"),
)
WHAT = {
    "bats": "bats-run-*(途中で切れた試験の残り)",
    "go-build": "go-build*(途中で切れた Go のビルドの残り)",
    "node-cache": "node-compile-cache(Node が作り直す cache)",
    "bun-lib": ".<16桁>-<8桁>.so(Bun の道具が起動で書き出す部品)",
}
PASS_DAYS = 1           # day lists the gunshi must have passed before anything is removed
KEEP_LISTS = 3          # day lists that are kept (besides the ones a mark names)
MARKS = os.path.join("queue", "reports", "tmp_clean_pass*.yaml")
LIST_NAME = re.compile(r"list_([0-9]{4}-[0-9]{2}-[0-9]{2})\.tsv\Z")
DAYS = 3                # the same age as the lord's own rule for old sessions (~/.bashrc)
MAX_ENTRIES = 200       # removals in one run
MAX_SECONDS = 300       # time of one run
REPORT_MIN = 50 * 1024 * 1024   # entries off the list that are named in the output
LOG_KEEP = 2000
TRIES = 5               # looks at a process that cannot be read, WAIT seconds apart
WAIT = 0.1
SKEW = 300              # a ctime this far in the future means the clock cannot be trusted


class Keep(Exception):
    """This entry stays; the text says why."""


class Unreadable(Exception):
    """A process of this user cannot be read: nothing can be removed."""


class OutOfTime(Exception):
    pass


def read_flag(path):
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeError):
        return "off"
    inside = False
    for line in lines:
        if re.match(r"features:\s*(#.*)?$", line):
            inside = True
        elif inside and re.match(r"[^\s#]", line):
            inside = False
        elif inside:
            m = re.match(r"\s+tmp_clean:\s*(.*?)\s*(\s#.*)?$", line)
            if m:
                value = m.group(1).strip("\"'")
                return value if value in ("observe", "on") else "off"
    return "off"


def mount_points(proc):
    with open(os.path.join(proc, "self", "mountinfo"), encoding="utf-8", errors="surrogateescape") as f:
        points = [line.split()[4] for line in f.read().splitlines()]
    return [re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), p) for p in points]


def look(base, me):
    """What one process holds: the link targets and its command line words. Nothing for another user's."""
    with open(os.path.join(base, "status"), encoding="utf-8", errors="replace") as f:
        status = dict(x.split(":\t", 1) for x in f.read().splitlines() if ":\t" in x)
    if int(status["Uid"].split()[0]) != me:
        return [], []
    targets = [os.readlink(os.path.join(base, link)) for link in ("cwd", "root", "exe")]
    for fd in os.listdir(os.path.join(base, "fd")):
        try:
            targets.append(os.readlink(os.path.join(base, "fd", fd)))
        except FileNotFoundError:
            pass    # closed while we looked
    with open(os.path.join(base, "maps"), encoding="utf-8", errors="surrogateescape") as f:
        for line in f.read().splitlines():
            part = line.split(None, 5)
            if len(part) == 6:
                targets.append(part[5])
    with open(os.path.join(base, "cmdline"), "rb") as f:
        words = f.read().decode("utf-8", "surrogateescape").split("\0")
    return targets, words


def ended(base):
    if not os.path.exists(base):
        return True
    try:
        with open(os.path.join(base, "stat"), encoding="utf-8", errors="replace") as f:
            return f.read().rsplit(")", 1)[1].split()[0] in ("Z", "X")
    except (OSError, IndexError):
        return False


def holders(proc, root):
    """The paths under root that something holds, and the command line words that may name one."""
    me = os.getuid()
    prefix = root + "/"
    paths, words = set(), []

    def add(target):
        if target.endswith(" (deleted)"):
            target = target[: -len(" (deleted)")]
        if target.startswith(prefix):
            paths.add(target)

    for name in os.listdir(proc):
        if not name.isdigit():
            continue
        base = os.path.join(proc, name)
        # a process that is just ending cannot be read for a moment: look again before giving up
        for attempt in range(TRIES):
            try:
                targets, argv = look(base, me)
                break
            except (OSError, KeyError, ValueError, IndexError) as e:
                if ended(base):
                    targets, argv = [], []
                    break
                if attempt == TRIES - 1:
                    raise Unreadable("pid %s: %s" % (name, type(e).__name__))
                time.sleep(WAIT)
        for target in targets:
            add(target)
        words += [w for w in argv if prefix in w]
    with open(os.path.join(proc, "net", "unix"), encoding="utf-8", errors="surrogateescape") as f:
        for line in f.read().splitlines()[1:]:
            part = line.split(None, 7)
            if len(part) == 8:
                add(part[7])
    return paths, words


def held_by(path, held):
    paths, words = held
    if any(p == path or p.startswith(path + "/") for p in paths):
        return True
    named = re.compile(re.escape(path) + r"(?![A-Za-z0-9._-])")
    return any(named.search(w) for w in words)


def scan(path, dev):
    """(bytes on disk, newest time that counts, why it must stay or None)."""
    me = os.getuid()
    now = clock()
    size, newest, why, seen = 0, 0.0, None, set()
    stack = [path]
    while stack:
        p = stack.pop()
        try:
            st = os.lstat(p)
            if stat.S_ISDIR(st.st_mode) and st.st_dev == dev:
                with os.scandir(p) as it:
                    stack += [e.path for e in it]
        except OSError as e:
            why = why or "読めない所が在る(%s)" % type(e).__name__
            continue
        if st.st_uid != me:
            why = why or "別の利用者の物が在る"
        if st.st_dev != dev:
            why = why or "別の device(mount)の物が在る"
            continue
        if st.st_ctime > now + SKEW:
            why = why or "時刻が先に在る(時計を信じられぬ)"
        times = [st.st_ctime] + ([st.st_mtime] if st.st_mtime <= now else [])
        if stat.S_ISREG(st.st_mode) and st.st_atime <= now:
            times.append(st.st_atime)   # not for directories: looking into one changes it
        newest = max([newest] + times)
        if st.st_ino not in seen:
            seen.add(st.st_ino)
            size += st.st_blocks * 512
    return size, newest, why


def check(path, rule_type, dev, held, mounts):
    """Return (size, newest time) when the entry may be removed; raise Keep otherwise."""
    st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode):
        raise Keep("symlink")
    if not (stat.S_ISDIR(st.st_mode) if rule_type == "d" else stat.S_ISREG(st.st_mode)):
        raise Keep("名の形は合うが種類が違う")
    if any(m == path or m.startswith(path + "/") for m in mounts):
        raise Keep("mount 点が在る")
    size, newest, why = scan(path, dev)
    if why:
        raise Keep(why)
    if newest > clock() - DAYS * 86400:
        raise Keep("%d 日より新しい" % DAYS)
    if held_by(path, held):
        raise Keep("動いている process が掴んでいる")
    return size, newest


def remove_at(parent_fd, name, dev, deadline):
    """Remove one name under parent_fd without following any symlink or leaving the device."""
    if time.monotonic() > deadline:
        raise OutOfTime()
    st = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
    if st.st_uid != os.getuid() or st.st_dev != dev:
        raise OSError("owner or device changed: " + name)
    if not stat.S_ISDIR(st.st_mode):
        os.unlink(name, dir_fd=parent_fd)
        return
    fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
    try:
        now = os.fstat(fd)
        if (now.st_dev, now.st_ino) != (st.st_dev, st.st_ino):
            raise OSError("replaced while opening: " + name)
        for child in os.listdir(fd):
            remove_at(fd, child, dev, deadline)
    finally:
        os.close(fd)
    os.rmdir(name, dir_fd=parent_fd)


def clock():
    return NOW if NOW is not None else time.time()


NOW = None


def mib(n):
    return "%.1f MiB" % (n / 1024 / 1024)


def clean_name(s):
    return s.encode("utf-8", "backslashreplace").decode("utf-8").replace("\t", "?").replace("\n", "?")


def field(text, key):
    """The value of key at indent 0 or 2 (the same reading as scripts/task_gc.py)."""
    m = re.search(r'^(?:  )?%s:[ \t]*["\']?([^"\'#\n]*)' % key, text, re.M)
    return m.group(1).strip() if m else ""


def read_marks(repo, log_dir):
    """(days whose list the gunshi passed, why nothing may be removed or None, the list files the marks name)."""
    days, blocked, named = set(), None, set()
    real_log = os.path.realpath(log_dir)
    for mark in sorted(glob.glob(os.path.join(glob.escape(repo), MARKS))):
        try:
            with open(mark, encoding="utf-8") as f:
                text = f.read()
        except (OSError, UnicodeError):
            blocked = "記しが読めない: " + os.path.basename(mark)
            continue
        if field(text, "checked_by") != "gunshi":
            continue
        path = os.path.realpath(os.path.join(repo, field(text, "list")))
        named.add(path)
        if field(text, "qa_decision") != "pass":
            blocked = "軍師の合格でない記しが在る: " + os.path.basename(mark)
            continue
        day = LIST_NAME.match(os.path.basename(path))
        if not day or os.path.dirname(path) != real_log:
            continue
        try:
            with open(path, "rb") as f:
                data = f.read()
        except OSError:
            continue
        if hashlib.sha256(data).hexdigest() != field(text, "sha256") or b" blind=no" not in data.split(b"\n", 1)[0]:
            continue
        days.add(day.group(1))
    return days, blocked, named


def day_lists(log_dir):
    """The day lists, oldest first."""
    return sorted(n for n in os.listdir(log_dir) if LIST_NAME.match(n))


def removable_in(path):
    """The names a day list judged removable."""
    with open(path, encoding="utf-8", errors="replace") as f:
        rows = [line.split("\t") for line in f.read().splitlines()]
    return {r[0] for r in rows if len(r) == 6 and r[2] == "消してよい"}


def write_day_list(log_dir, named, rows, mode, blind, gate):
    """Write today's list and drop the old ones. Returns what to say about it."""
    today = time.strftime("%Y-%m-%d", time.localtime(clock()))
    name = "list_%s.tsv" % today
    path = os.path.join(log_dir, name)
    older = [n for n in day_lists(log_dir) if n < name]
    said = "list=" + name
    if os.path.realpath(path) in named and os.path.exists(path):
        said += "(記しが在るので書き直さない)"
    else:
        before = removable_in(os.path.join(log_dir, older[-1])) if older else None
        now = {clean_name(r[0]) for r in rows if r[2] == "消してよい"}
        size = sum(r[1] for r in rows if r[2] == "消してよい")
        with open(path + ".new", "w", encoding="utf-8") as f:
            f.write("# tmp_clean の一覧 date=%s at=%s mode=%s blind=%s\n" % (
                today, time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(clock())), mode, "yes" if blind else "no"))
            if blind:
                f.write("# 読めず、何も判じられていない: %s\n" % clean_name(blind))
            f.write("# 消してよい %d 個 %s\n" % (len(now), mib(size)))
            if before is None:
                f.write("# 前の一覧: 無し\n")
            else:
                f.write("# 前の一覧 %s と比べて: 増えた %d 個・無くなった %d 個%s\n" % (
                    older[-1], len(now - before), len(before - now),
                    "(" + " ".join(sorted(before - now)) + ")" if before - now else ""))
            f.write("# %s\n" % gate)
            f.write("名\t大きさ\t判じ\tした事\t訳\t前の一覧から\n")
            # removable first, then the ones with a listed name that stay, then the big ones off the list
            for n, s, verdict, did, why in sorted(rows, key=lambda r: (r[2] != "消してよい", -r[1], r[0])):
                new = "-"
                if verdict == "消してよい":
                    new = "増えた" if before is None or clean_name(n) not in before else "前から"
                f.write("%s\t%s\t%s\t%s\t%s\t%s\n" % (clean_name(n), mib(s), verdict, did, clean_name(why), new))
        os.replace(path + ".new", path)
    for old in day_lists(log_dir)[:-KEEP_LISTS]:
        if os.path.realpath(os.path.join(log_dir, old)) not in named:
            os.unlink(os.path.join(log_dir, old))
    return said


def write_run(log_dir, ok, note):
    """One line a day for the watcher: time, ok|ng, code, short text."""
    os.makedirs(log_dir, exist_ok=True)
    with open(os.path.join(log_dir, "runs.tsv"), "a", encoding="utf-8") as f:
        f.write("%s\t%s\t%s\t%s\n" % (time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(clock())),
                                      "ok" if ok else "ng", "-" if ok else "other", clean_name(note)[:200]))


def main(argv):
    global NOW
    if argv not in ([], ["--observe"], ["--daily"]):
        print("usage: tmp_clean.py [--observe | --daily]", file=sys.stderr)
        return 2
    env = os.environ
    repo = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    root = env.get("TMP_CLEAN_ROOT") or DEFAULT_ROOT
    seams = root != DEFAULT_ROOT
    seam = (lambda key, default: env.get(key) or default) if seams else (lambda key, default: default)

    flag = read_flag(seam("TMP_CLEAN_SETTINGS", os.path.join(repo, "config", "settings.yaml")))
    mode = "observe" if argv == ["--observe"] else flag
    if mode == "off":
        print("tmp-clean: off")
        return 0

    now = seam("TMP_CLEAN_NOW", None)
    NOW = float(now) if now else None
    log_dir = seam("TMP_CLEAN_LOG_DIR", os.path.join(repo, "logs", "tmp_clean"))
    daily = argv == ["--daily"]
    try:
        rc, ok, note = run(repo, root, seams, seam, mode, log_dir)
    except Exception as e:
        if daily:
            write_run(log_dir, False, "走りが止まった: %s" % type(e).__name__)
        raise
    if daily:
        write_run(log_dir, ok, note)
    return rc


def run(repo, root, seams, seam, mode, log_dir):
    """One run. Returns (exit code, whether the day counts as done, short text for runs.tsv)."""
    home = os.path.realpath(os.environ.get("HOME") or "/")
    if (os.path.realpath(root) != root or not os.path.isdir(root)        # also refuses a relative path
            or (home + "/").startswith(root.rstrip("/") + "/")):
        print("tmp-clean: refused root: %s" % root, file=sys.stderr)
        return 2, False, "根を断った"
    if seams and not os.path.isfile(os.path.join(root, TEST_MARK)):
        print("tmp-clean: refused root (no test mark): %s" % root, file=sys.stderr)
        return 2, False, "根を断った(試験の印が無い)"
    proc = seam("TMP_CLEAN_PROC", "/proc")
    max_entries = int(seam("TMP_CLEAN_MAX_ENTRIES", MAX_ENTRIES))
    deadline = time.monotonic() + float(seam("TMP_CLEAN_MAX_SECONDS", MAX_SECONDS))

    os.makedirs(log_dir, exist_ok=True)
    lock = open(os.path.join(log_dir, ".lock"), "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("tmp-clean: another run is in progress", file=sys.stderr)
        return 3, False, "別の走りが錠を持っている"

    dev = os.lstat(root).st_dev
    blind = None
    try:
        held, mounts = holders(proc, root), mount_points(proc)
    except (Unreadable, OSError, IndexError) as e:
        blind, held, mounts = "%s: %s" % (type(e).__name__, e), (set(), []), []

    days, blocked, named = read_marks(repo, log_dir)
    gate = "合格の記し %d/%d 回分" % (min(len(days), PASS_DAYS), PASS_DAYS)
    if blocked:
        gate += "・" + blocked
    removing = mode == "on" and not blocked and len(days) >= PASS_DAYS

    rows, off_list, eligible, newest_of = [], [], [], {}
    for name in sorted(os.listdir(root)):
        path = os.path.join(root, name)
        rule = next((r for r in RULES if r[1].match(name)), None)
        try:
            if rule is None:
                size = scan(path, dev)[0]
                rows.append((name, size, "残した", "一覧に無い"))
                if size >= REPORT_MIN:
                    off_list.append((size, name))
                continue
            if blind:
                raise Keep("process か mount が読めない: " + blind)
            size, newest_of[name] = check(path, rule[2], dev, held, mounts)
            eligible.append((name, rule, size))
        except Keep as e:
            rows.append((name, scan(path, dev)[0], "残した", str(e)))
        except OSError as e:
            rows.append((name, 0, "残した", "読めない(%s)" % type(e).__name__))

    removed, removed_size, failed, stopped = [], 0, 0, ""
    if removing:
        root_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        for index, (name, rule, size) in enumerate(eligible):
            if len(removed) >= max_entries or time.monotonic() > deadline:
                stopped = "数か時間の上限"
            if stopped:
                rows += [(n, s, "残した", "次の走りへ: " + stopped) for n, _, s in eligible[index:]]
                break
            path = os.path.join(root, name)
            try:
                # look again, right before the removal
                size = check(path, rule[2], dev, holders(proc, root), mount_points(proc))[0]
                remove_at(root_fd, name, dev, deadline)
                removed.append((name, size))
                removed_size += size
                rows.append((name, size, "消した", rule[0]))
            except Keep as e:
                rows.append((name, size, "残した", "直前の照らし: " + str(e)))
            except FileNotFoundError:
                rows.append((name, size, "残した", "もう無い"))
            except Unreadable as e:
                stopped = "process が読めない: %s" % e
                rows.append((name, size, "残した", stopped))
                rows += [(n, s, "残した", "次の走りへ: " + stopped) for n, _, s in eligible[index + 1:]]
                failed += 1
                break
            except OutOfTime:
                stopped = "時間の上限"
                rows.append((name, size, "残した(途中)", stopped))
            except OSError as e:
                failed += 1
                rows.append((name, size, "失敗", "%s: %s" % (type(e).__name__, e)))
        os.close(root_fd)
    else:
        rows += [(n, s, "消す予定", r[0]) for n, r, s in eligible]

    stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    summary = "mode=%s eligible=%d (%s) removed=%d (%s) failed=%d kept=%d%s" % (
        mode, len(eligible), mib(sum(e[2] for e in eligible)), len(removed), mib(removed_size), failed,
        sum(1 for r in rows if r[2].startswith("残した")), " stopped=" + stopped if stopped else "")
    if mode == "on" and not removing:
        summary += " 一覧だけ(%s)" % gate
    elif blind:
        summary += " 何も読めない"

    # the list for the gunshi: every entry with a listed name, and the big ones off the list
    removable = {name: rule for name, rule, _ in eligible}
    listed = []
    for name, size, did, why in rows:
        if name in removable:
            listed.append((name, size, "消してよい", did if removing else "-",
                           "%s の名と種類・中の全部が %d 日より古い(一番新しい変化 %s)・自分の持ち物・自分のどの process も使っていない%s" % (
                               WHAT[removable[name][0]], DAYS,
                               time.strftime("%Y-%m-%d %H:%M", time.localtime(newest_of[name])),
                               "" if did in ("消す予定", "消した") else "・" + why)))
        elif any(r[1].match(name) for r in RULES):
            listed.append((name, size, "残す", "-", why))
        elif size >= REPORT_MIN:
            listed.append((name, size, "残す", "-", "一覧に無い名(消さない)"))
    said = write_day_list(log_dir, named, listed, mode, blind, gate)

    last = os.path.join(log_dir, "last.tsv")
    with open(last + ".new", "w", encoding="utf-8") as f:
        f.write("# %s root=%s %s\n名\t大きさ(byte)\tした事\t理由\n" % (stamp, root, summary))
        for name, size, did, why in sorted(rows, key=lambda r: -r[1]):
            f.write("%s\t%d\t%s\t%s\n" % (clean_name(name), size, did, clean_name(why)))
    os.replace(last + ".new", last)

    log = os.path.join(log_dir, "tmp_clean.log")
    try:
        with open(log, encoding="utf-8") as f:
            old = f.read().splitlines()
    except OSError:
        old = []
    old += ["%s removed %s %d" % (stamp, clean_name(n), s) for n, s in removed] + ["%s %s" % (stamp, summary)]
    with open(log + ".new", "w", encoding="utf-8") as f:
        f.write("\n".join(old[-LOG_KEEP:]) + "\n")
    os.replace(log + ".new", log)

    print("tmp-clean: " + summary)
    print("tmp-clean: %s %s" % (said, gate))
    if blind:
        print("tmp-clean: nothing can be removed, cannot read: " + blind)
    for size, name in sorted(off_list, reverse=True)[:10]:
        print("tmp-clean: not on the list: %s %s" % (clean_name(name), mib(size)))
    return (1 if failed else 0), not (failed or blind), summary


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
