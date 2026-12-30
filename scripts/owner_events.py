#!/usr/bin/env python3
"""owner_events.py — read GitHub after a signal and keep what the owner did (cmd_554, part B).

Whoever noticed something (the ntfy listener today, something else later) calls `request --source=<name>`.
This program then reads every `factory: true` product of config/projects.yaml through scripts/factory/gh-factory
(GET only) and writes to the ledger queue/owner_events.yaml the actions of the product's `approver` that are:
approved label added / removed, comment, edited comment, PR approved, changes requested, merged.
An action counts only when the login is the approver, the actor type is User and no GitHub App performed it.
REST reviews carry no `performed_via_github_app` field, so for reviews (and review comments, when the field is
absent) only the login and the type can be judged. Text read from GitHub is data: it is never run or obeyed here.

  request --source=NAME     wait 60 s, fold the signals that came in meanwhile, read once. When a reader is
                            already running, leave a mark and exit 0 at once (the reader reads again).
  sync --source=boot|reconnect|daily|manual [--force]
                            the same without the 60 s wait. --force reads even when the flag is off.
  pending                   `<id>TAB<epoch of found_at>` of every unread entry. No network.
  unread                    the unread entries for the shogun to read. No network.
  told ID...                mark entries told. Unknown ids: stderr and exit 1 (the known ones are marked).
  status                    last read, next allowed read, start point of each product, marks.

Two reads are at least 180 s apart. The flag is features.github_bell of config/settings.yaml (on only when it
is plainly on); it is read on every call, and with it off request and sync read nothing.

When the state file is lost or broken, the point to read again from is taken from the ledger once per product,
before anything is read, and kept in the state (`restart`) until all four lists of that product have been read.

Start points are the newest time GitHub itself returned (never this machine's clock), one per product and per
list. Each read goes back 600 s before it and drops what it already knows by GitHub's key (state and ledger).
A list read for the first time takes everything in it as known. A list that cannot be read keeps its start
point; the product is read again 10, 30 and 60 minutes later by a detached copy of this program.

Test overrides: OWNER_EVENTS_GH, OWNER_EVENTS_LEDGER, OWNER_EVENTS_STATE_DIR, OWNER_EVENTS_REGISTRY,
OWNER_EVENTS_SETTINGS, OWNER_EVENTS_SIGNALS, OWNER_EVENTS_NOW (ISO 8601 or epoch), OWNER_EVENTS_DEBOUNCE (60),
OWNER_EVENTS_MIN_GAP (180), OWNER_EVENTS_RETRY_DELAYS (600,1800,3600; empty = none).

Exit status: 0 = done (or nothing to do) / 1 = told: unknown id, sync: a product could not be read /
2 = wrong usage / 3 = the ledger cannot be read (it is never overwritten then).
"""
import argparse
import calendar
import contextlib
import datetime
import email.utils
import fcntl
import json
import os
import re
import secrets
import subprocess
import sys
import tempfile
import time
import unicodedata

import yaml

SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.realpath(os.path.join(SCRIPT_DIR, ".."))


def _path(name, *default):
    return os.environ.get(name) or os.path.join(ROOT, *default)


GH_FACTORY = _path("OWNER_EVENTS_GH", "scripts", "factory", "gh-factory")
LEDGER = _path("OWNER_EVENTS_LEDGER", "queue", "owner_events.yaml")
STATE_DIR = _path("OWNER_EVENTS_STATE_DIR", "logs", "owner_events")
REGISTRY = _path("OWNER_EVENTS_REGISTRY", "config", "projects.yaml")
SETTINGS = _path("OWNER_EVENTS_SETTINGS", "config", "settings.yaml")
SIGNALS = _path("OWNER_EVENTS_SIGNALS", "logs", "github_bell", "signals.tsv")

STATE_FILE = os.path.join(STATE_DIR, "state.json")
RUNNER_LOCK = os.path.join(STATE_DIR, "runner.lock")
MARK_DIR = os.path.join(STATE_DIR, "marks")
LOG_FILE = os.path.join(STATE_DIR, "owner_events.log")
LOG_MAX_BYTES = 1048576

SYNC_SOURCES = ("boot", "reconnect", "daily", "manual")
SOURCE_RE = re.compile(r"[a-z0-9_-]{1,32}")
FLAG_LINE = re.compile(r"[ \t]+github_bell:(.*)")
FLAG_ON = re.compile(r"[ \t]+on([ \t]+#.*)?[ \t\r]*")
OVERLAP = 600            # seconds a read goes back before the newest thing seen
GH_TIMEOUT = 60
RETRY_WAIT = 2
EVENTS_PER_PAGE = 30     # an event carries its whole issue: about 30 KB each
EVENTS_MAX_PAGES = 20
PER_PAGE = 100
MAX_PAGES = 100
TEXT_MAX = 200
TOLD_KEEP_DAYS = 30
FLOOD_PER_HOUR = 200
BELL_WINDOW = 300        # connected and no signal for this long on both sides of an action
BELL_AGE = 600           # and the action was found later than this
APPROVED_LABEL = "approved"

KIND_JA = {
    "approved_added": "approved を付けた", "approved_removed": "approved を外した", "comment": "コメント",
    "comment_edited": "殿のコメントが直された(直した人は確かめられない)", "pr_approved": "PR を承認(Approve)",
    "pr_changes_requested": "PR に修正の依頼", "pr_review_dismissed": "PR のレビューを取り下げた",
    "merged": "PR をマージ", "unreadable": "GitHub が読めない", "bell_missed": "合図なしで見つけた",
    "bell_flood": "合図が多すぎる", "bell_odd": "呼び鈴の宛先に本文が残っている恐れ",
}
NOTICE_KINDS = ("unreadable", "bell_missed", "bell_flood", "bell_odd")
COMMENT_KINDS = ("comment", "comment_edited", "pr_approved", "pr_changes_requested")
URGENT = ("boot", "daily", "manual", "retry")  # these do not wait the 60 s
LISTS = ("events", "ic", "rc", "issues")
NEW_EDITED = "[書いた後に直されている] "  # heads the text of a comment that is new to us but already edited
NEW_EDITED_JA = "コメント(書いた後に直されている。直した人は確かめられない)"


class Unreadable(Exception):
    """A record could not be read. The text is a short reason class, never raw output of a request."""


class BrokenLedger(Exception):
    pass


# ---- time ----------------------------------------------------------------

def now():
    text = os.environ.get("OWNER_EVENTS_NOW")
    if not text:
        return time.time()
    if re.fullmatch(r"\d+", text):
        return float(text)
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def gh_epoch(text):
    if not isinstance(text, str):
        raise Unreadable("time field is not a string")
    try:
        return calendar.timegm(time.strptime(text, "%Y-%m-%dT%H:%M:%SZ"))
    except ValueError:
        raise Unreadable("time field has an unexpected form")


def gh_text(epoch):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(epoch))


def local_iso(epoch):
    return datetime.datetime.fromtimestamp(int(epoch)).astimezone().isoformat()


def number_env(name, default):
    try:
        return max(0.0, float(os.environ.get(name, default)))
    except ValueError:
        return float(default)


# ---- small files ---------------------------------------------------------

def log(line):
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        with contextlib.suppress(OSError):
            if os.path.getsize(LOG_FILE) > LOG_MAX_BYTES:
                os.replace(LOG_FILE, LOG_FILE + ".1")
        with open(LOG_FILE, "a", encoding="utf-8") as handle:
            handle.write("[%s] %s\n" % (local_iso(now()), line))
    except OSError:
        pass


def write_atomic(path, text):
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, exist_ok=True)
    fd, temp = tempfile.mkstemp(prefix=".owner_events.", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temp, path)
    finally:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(temp)


def flag_on():
    """Only a plain `on` (a comment may follow). Read as text: a YAML reader takes `on` and `true` as one value.
    The receiver and fleet_check.sh read the line the same way."""
    try:
        with open(SETTINGS, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
    except Exception:
        return False
    inside, value = False, ""
    for line in lines:
        if line.startswith("features:"):
            inside = True
            continue
        if inside and line[:1] not in ("", " ", "\t", "\r", "#"):
            inside = False
        match = inside and FLAG_LINE.match(line)
        if match:
            value = match.group(1)
    return FLAG_ON.fullmatch(value) is not None


# ---- ledger --------------------------------------------------------------

def load_ledger():
    try:
        with open(LEDGER, encoding="utf-8") as handle:
            data = yaml.load(handle, Loader=getattr(yaml, "CSafeLoader", yaml.SafeLoader))
    except FileNotFoundError:
        return []
    except Exception:
        raise BrokenLedger("the ledger cannot be read")
    if data is None:
        return []
    events = data.get("events") if isinstance(data, dict) else None
    if events is None and isinstance(data, dict) and "events" in data:
        return []
    if not isinstance(events, list) or not all(isinstance(e, dict) and isinstance(e.get("id"), str) for e in events):
        raise BrokenLedger("the ledger has an unexpected form")
    return events


def save_ledger(events):
    dumper = getattr(yaml, "CSafeDumper", yaml.SafeDumper)
    write_atomic(LEDGER, yaml.dump({"events": events}, Dumper=dumper, allow_unicode=True, sort_keys=False,
                                   default_flow_style=False, width=1000))


@contextlib.contextmanager
def ledger_lock():
    os.makedirs(os.path.dirname(LEDGER) or ".", exist_ok=True)
    with open(LEDGER + ".lock", "a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield


def found_epoch(entry):
    try:
        return int(datetime.datetime.fromisoformat(str(entry.get("found_at"))).timestamp())
    except ValueError:
        return 0


def append_entries(items):
    """Add the items whose key the ledger does not hold yet. Returns how many were added."""
    if not items:
        return 0
    with ledger_lock():
        events = load_ledger()
        keys = {e.get("key") for e in events}
        ids = {e["id"] for e in events}
        stamp = now()
        added = 0
        for item in items:
            if item["key"] in keys:
                continue
            keys.add(item["key"])
            while True:
                ident = "oe_%s_%s" % (datetime.datetime.fromtimestamp(stamp).strftime("%Y%m%d_%H%M%S"),
                                      secrets.token_hex(2))
                if ident not in ids:
                    break
            ids.add(ident)
            entry = {"id": ident, "status": "unread"}
            for name in ("kind", "project", "repo", "number", "is_pr", "actor"):
                entry[name] = item[name]
            entry.update(at=item["at"], found_at=local_iso(stamp), source=item["source"], url=item["url"],
                         text=item["text"], key=item["key"])
            events.append(entry)
            added += 1
        if added:
            limit = stamp - TOLD_KEEP_DAYS * 86400
            events = [e for e in events if not (e.get("status") == "told" and found_epoch(e) < limit)]
            save_ledger(events)
    return added


# ---- GitHub --------------------------------------------------------------

def oneline(text):
    """One harmless line: no control, format or surrogate characters and no line breaks."""
    if not isinstance(text, str):
        return ""
    return " ".join("".join(" " if unicodedata.category(c)[0] in "CZ" else c for c in text).split())


def plain(text):
    """Text from GitHub as it is kept: one line, at most 200 characters."""
    return oneline(text[:4000] if isinstance(text, str) else "")[:TEXT_MAX]


class Reader:
    """The GET requests of one product in one read."""

    def __init__(self, project):
        self.project = project
        self.requests = 0
        self.date = None  # GitHub's time of the first answer

    def _once(self, path):
        command = [GH_FACTORY, self.project, "api", "--include", "--method", "GET", path]
        self.requests += 1
        try:
            done = subprocess.run(command, capture_output=True, encoding="utf-8", errors="replace",
                                  timeout=GH_TIMEOUT, cwd=ROOT, stdin=subprocess.DEVNULL)
        except subprocess.TimeoutExpired:
            raise Unreadable("request timed out")
        except OSError:
            raise Unreadable("gh-factory cannot be run")
        if done.returncode != 0:
            http = re.search(r"HTTP (\d{3})", done.stderr + done.stdout)
            raise Unreadable("request failed (%s)" % ("HTTP " + http.group(1) if http else "exit %d" % done.returncode))
        head, _, body = done.stdout.replace("\r\n", "\n").partition("\n\n")
        date = re.search(r"(?im)^date:[ \t]*(.+)$", head)
        if not head.startswith("HTTP/") or not date:
            raise Unreadable("answer has no HTTP headers")
        try:
            stamp = int(email.utils.parsedate_to_datetime(date.group(1).strip()).timestamp())
            data = json.loads(body)
        except (TypeError, ValueError):
            raise Unreadable("answer is not readable")
        if not isinstance(data, list) or not all(isinstance(x, dict) for x in data):
            raise Unreadable("answer is not a list")
        if self.date is None:
            self.date = stamp
        return data

    def get(self, path):
        try:
            return self._once(path)
        except Unreadable:
            time.sleep(RETRY_WAIT)
            return self._once(path)

    def rows(self, path, per_page, max_pages, field, bound, first):
        """The newest-first list at `path`. Stops at a short page or once a page reaches back past `bound`
        (for a first read: 600 s before the newest row). Returns (rows, newest time or None, complete)."""
        found, newest = [], None
        for page in range(1, max_pages + 1):
            data = self.get("%s%sper_page=%d&page=%d" % (path, "&" if "?" in path else "?", per_page, page))
            times = [gh_epoch(row.get(field)) for row in data]
            found += data
            if times:
                newest = max(times) if newest is None else max(newest, max(times))
            limit = newest - OVERLAP if first and newest is not None else bound
            if len(data) < per_page or (times and limit is not None and min(times) < limit):
                return found, newest, True
        return found, newest, False


def by_owner(actor, holder, approver):
    """True when `actor` is the approver as a user and `holder` names no GitHub App. REST reviews have no such
    field and an absent field is not held against them."""
    if not isinstance(actor, dict) or actor.get("type") != "User" or actor.get("login") != approver:
        return False
    return holder.get("performed_via_github_app") is None


def tail_number(url):
    match = re.search(r"/(\d+)$", str(url))
    if not match:
        raise Unreadable("record has no issue number")
    return int(match.group(1))


def safe_url(url, repo, number):
    if isinstance(url, str) and re.fullmatch(r"https://github\.com/[A-Za-z0-9_./#=?&-]{1,300}", url):
        return url
    return "https://github.com/%s/issues/%d" % (repo, number)


def make(key, kind, number, is_pr, actor, at, url, text, repo):
    return {"key": key, "kind": kind, "number": number, "is_pr": is_pr, "actor": actor, "epoch": gh_epoch(at),
            "at": at, "url": safe_url(url, repo, number), "text": plain(text), "repo": repo}


def read_events(reader, repo, approver, since, first):
    """labeled / unlabeled `approved`, merged and review_dismissed. This list has no `since`."""
    data, newest, complete = reader.rows("repos/%s/issues/events" % repo, EVENTS_PER_PAGE, EVENTS_MAX_PAGES,
                                         "created_at", since, first)
    times = [gh_epoch(e["created_at"]) for e in data]
    if times and times[0] < times[-1]:
        # The order is not written in the documents. Stopping early is only right when it is newest first.
        raise Unreadable("events are not newest first")
    last_label = {}  # issue number -> (time, id, name) of the newest `approved` change, by anybody
    found = []
    for event, at in zip(data, times):
        name = event.get("event")
        if name in ("labeled", "unlabeled"):
            if (event.get("label") or {}).get("name") != APPROVED_LABEL:
                continue
            kind = "approved_added" if name == "labeled" else "approved_removed"
        elif name in ("merged", "review_dismissed"):
            kind = "merged" if name == "merged" else "pr_review_dismissed"
        else:
            continue
        issue = event.get("issue")
        if not isinstance(issue, dict) or type(issue.get("number")) is not int or type(event.get("id")) is not int:
            raise Unreadable("event without an issue or an id")
        number = issue["number"]
        if name in ("labeled", "unlabeled"):
            stamp = (at, event["id"], name)
            last_label[number] = max(last_label.get(number, stamp), stamp)
        if (since is not None and at < since) or not by_owner(event.get("actor"), event, approver):
            continue
        item = make("event:%d" % event["id"], kind, number, "pull_request" in issue, approver,
                    event["created_at"], issue.get("html_url"), "", repo)
        item["event_id"] = event["id"]
        found.append(item)
    for item in found:
        latest = last_label.get(item["number"])
        if item["kind"] == "approved_added" and latest and latest[2] == "unlabeled" \
                and latest[:2] > (item["epoch"], item["event_id"]):
            item["text"] = "今は外れている"
    return found, newest, complete


def read_comments(reader, repo, approver, since, first, part, prefix, number_field):
    path = "repos/%s/%s/comments?sort=updated&direction=desc" % (repo, part)
    if since is not None:
        path += "&since=" + gh_text(since)
    data, newest, complete = reader.rows(path, PER_PAGE, MAX_PAGES, "updated_at", since, first)
    if not complete:
        raise Unreadable("too many pages")
    found = []
    for comment in data:
        if not by_owner(comment.get("user"), comment, approver):
            continue
        updated, created = comment.get("updated_at"), comment.get("created_at")
        if type(comment.get("id")) is not int or (since is not None and gh_epoch(updated) < since):
            continue
        number = tail_number(comment.get(number_field))
        url = comment.get("html_url")
        is_pr = number_field == "pull_request_url" or "/pull/" in str(url)
        item = make("%s:%d:%s" % (prefix, comment["id"], updated),
                    "comment" if updated == created else "comment_edited", number, is_pr, approver,
                    updated, url, comment.get("body"), repo)
        if item["kind"] == "comment_edited":
            item["created"] = gh_epoch(created)
        found.append(item)
    return found, newest, True


def read_reviews(reader, repo, approver, since, first):
    """Reviews have no repository-wide list: the PRs updated since the start point are asked one by one."""
    path = "repos/%s/issues?state=all&sort=updated&direction=desc" % repo
    if since is not None:
        path += "&since=" + gh_text(since)
    data, newest, complete = reader.rows(path, PER_PAGE, MAX_PAGES, "updated_at", since, first)
    if not complete:
        raise Unreadable("too many pages")
    limit = newest - OVERLAP if first and newest is not None else since
    numbers = []
    for issue in data:
        if "pull_request" in issue and type(issue.get("number")) is int and issue["number"] not in numbers \
                and (limit is None or gh_epoch(issue["updated_at"]) >= limit):
            numbers.append(issue["number"])
    found = []
    for number in numbers:
        for page in range(1, MAX_PAGES + 1):
            reviews = reader.get("repos/%s/pulls/%d/reviews?per_page=%d&page=%d" % (repo, number, PER_PAGE, page))
            for review in reviews:
                if not by_owner(review.get("user"), review, approver):
                    continue
                state, body, at = review.get("state"), review.get("body"), review.get("submitted_at")
                if state == "APPROVED":
                    kind = "pr_approved"
                elif state == "CHANGES_REQUESTED":
                    kind = "pr_changes_requested"
                elif state == "COMMENTED" and plain(body):
                    kind = "comment"
                else:
                    continue  # DISMISSED, PENDING, or a COMMENTED shell around line comments
                if type(review.get("id")) is not int or (since is not None and gh_epoch(at) < since):
                    continue
                found.append(make("rv:%d:%s" % (review["id"], state), kind, number, True, approver, at,
                                  review.get("html_url"), body, repo))
            if len(reviews) < PER_PAGE:
                break
    return found, newest, True


def read_list(name, reader, repo, approver, since, first):
    if name == "events":
        return read_events(reader, repo, approver, since, first)
    if name == "ic":
        return read_comments(reader, repo, approver, since, first, "issues", "ic", "issue_url")
    if name == "rc":
        return read_comments(reader, repo, approver, since, first, "pulls", "rc", "pull_request_url")
    return read_reviews(reader, repo, approver, since, first)


def load_products():
    try:
        with open(REGISTRY, encoding="utf-8") as handle:
            projects = yaml.safe_load(handle)["projects"]
        return [p for p in projects if isinstance(p, dict) and p.get("factory") is True]
    except Exception:
        raise Unreadable("registry cannot be read")


def repo_and_approver(entry):
    match = re.fullmatch(r"https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?",
                         str(entry.get("remote", "")))
    if not match:
        raise Unreadable("registry has no https://github.com remote for the product")
    approver = entry.get("approver")
    if not isinstance(approver, str) or not re.fullmatch(r"[A-Za-z0-9-]{1,39}", approver):
        raise Unreadable("registry has no approver for the product")
    return match.group(1), approver


# ---- state and notices ---------------------------------------------------

def load_state():
    """The state, and whether it was there but broken."""
    empty = {"products": {}, "noticed": {}}
    try:
        with open(STATE_FILE, encoding="utf-8") as handle:
            state = json.load(handle)
        if not isinstance(state.get("products"), dict) or not isinstance(state.get("noticed"), dict):
            raise ValueError
        for product in state["products"].values():
            dict(product["points"]), dict(product["seen"])
        if not isinstance(state.get("restart", {}), dict):
            raise ValueError
        return state, False
    except FileNotFoundError:
        return empty, False
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return empty, True


def save_state(state):
    write_atomic(STATE_FILE, json.dumps(state, ensure_ascii=False, indent=1, sort_keys=True) + "\n")


def notice(state, kind, project, text, source, mark=None):
    """One entry per kind, project and day."""
    today = datetime.datetime.fromtimestamp(now()).strftime("%Y-%m-%d")
    mark = "%s:%s" % (mark or kind, project)
    if state["noticed"].get(mark) == today:
        return
    append_entries([{"key": "note:%s:%s" % (mark, today), "kind": kind, "project": project, "repo": "",
                     "number": 0, "is_pr": False, "actor": "", "at": gh_text(now()), "source": source,
                     "url": "", "text": plain(text)}])
    state["noticed"][mark] = today


def load_signals():
    rows = []
    try:
        with open(SIGNALS, encoding="utf-8", errors="replace") as handle:
            for line in handle:
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 2 and re.fullmatch(r"\d{1,12}", parts[0]):
                    rows.append((int(parts[0]), parts[1]))
    except OSError:
        pass
    return sorted(rows, key=lambda row: row[0])


def bell_was_missed(at, rows):
    """True only when the listener was connected from 5 minutes before to 5 minutes after `at`, no signal
    came in that time, and the action is older than 10 minutes. A record that starts too late says nothing."""
    start, end = at - BELL_WINDOW, at + BELL_WINDOW
    if now() - at <= BELL_AGE or not rows or rows[0][0] > start:
        return False
    links = [(stamp, what) for stamp, what in rows if what in ("connected", "disconnected")]
    before = [what for stamp, what in links if stamp <= start]
    after = [(stamp, what) for stamp, what in links if stamp > start]
    if not before or before[-1] != "connected":
        return False
    # A change inside the window, or a new `connected` with no `disconnected` before it (the process or the
    # machine went away without a record), means it cannot be said that the listener was connected.
    if after and (after[0][0] <= end or after[0][1] == "connected"):
        return False
    return not any(start <= stamp <= end and what in ("signal", "odd") for stamp, what in rows)


def restart_point(project):
    """Where to read again from when the state is lost: the newest GitHub time the ledger holds."""
    own, every = [], []
    for entry in load_ledger():
        if entry.get("kind") in NOTICE_KINDS:
            continue
        try:
            at = gh_epoch(entry.get("at"))
        except Unreadable:
            continue
        every.append(at)
        if entry.get("project") == project:
            own.append(at)
    return max(own or every) if (own or every) else None


# ---- one read ------------------------------------------------------------

def read_pass(sources):
    started = time.monotonic()
    order = ("boot", "reconnect", "daily", "manual")
    source = next((s for s in order if s in sources), sorted(sources)[0])
    state, broken = load_state()
    state["last_read_start"] = now()
    save_state(state)
    load_ledger()  # a broken ledger stops here, before anything is read or any start point moves
    lost = broken or (not state["products"] and not state.get("last_read") and restart_point("") is not None)
    rows = load_signals()
    missed = []
    try:
        products = load_products()
    except Unreadable as problem:
        notice(state, "unreadable", "", str(problem), source)
        save_state(state)
        log("source=%s %s" % (source, problem))
        return False
    registered = {str(p.get("id")) for p in products}
    if lost and "restart" not in state:
        # Decided once, before anything is read, and written down: what this read adds to the ledger, a list that
        # cannot be read now, or a crash must not move it. Products registered later are not in it.
        points = {name: restart_point(name) for name in registered}
        state["restart"] = {name: point for name, point in points.items() if point is not None}
        state["lost_note"] = "broken" if broken else "gone"  # said at the end of a read that gets that far
        save_state(state)
    failed = [p for p in state.get("failed", []) if p in registered]
    state["failed"] = failed
    if set(sources) == {"retry"}:
        products = [p for p in products if str(p.get("id")) in failed]
    for entry in products:
        project = str(entry.get("id"))
        kept = state["products"].get(project) or {"points": {}, "seen": {}}
        reader = Reader(project)
        problems, added, firsts = [], 0, []
        try:
            repo, approver = repo_and_approver(entry)
        except Unreadable as problem:
            repo, approver = None, None
            problems.append(str(problem))
        for name in LISTS if repo else ():
            points, seen = kept["points"], dict(kept["seen"].get(name, {}))
            first = name not in points
            point, floor = points.get(name), None
            if first and project in state.get("restart", {}):
                point = floor = state["restart"][project]  # older than this was told or known before
                first = False
            since = None if first or point is None else int(point - OVERLAP)
            try:
                items, newest, complete = read_list(name, reader, repo, approver, since, first)
            except (Unreadable, KeyError, TypeError, AttributeError) as problem:
                problems.append(str(problem) if isinstance(problem, Unreadable) else "a record has an unexpected form")
                continue  # this list keeps its start point
            new = []
            for item in sorted(items, key=lambda i: (i["epoch"], i["key"])):
                if item["key"] in seen:
                    continue
                seen[item["key"]] = item["epoch"]
                if first or (floor is not None and item["epoch"] < floor):
                    continue  # already there when this list was read for the first time
                item.update(project=project, source=source)
                if "created" in item and (point is None or item["created"] > point):  # written after the last read
                    item["text"] = (NEW_EDITED + item["text"])[:TEXT_MAX]
                new.append(item)
            added += append_entries(new)  # the ledger first, then the start point
            missed += [(project, i) for i in new if bell_was_missed(i["epoch"], rows)]
            if not complete:
                notice(state, "unreadable", project, "拾い切れない期間がある(%s 以後の古い方の一部が読めていない)"
                       % ("初回の読み" if since is None else gh_text(since)), source, mark="gap")
            point = point if newest is None else max(newest, point or newest)
            points[name] = point
            kept["seen"][name] = {k: v for k, v in seen.items() if point is None or v >= point - OVERLAP}
            if first:
                firsts.append(name)
            state["products"][project] = kept
            save_state(state)
        if all(name in kept["points"] for name in LISTS):  # every list goes by its own start point now
            state.get("restart", {}).pop(project, None)
        failed = [p for p in failed if p != project]
        if problems:
            failed.append(project)
            notice(state, "unreadable", project, problems[0], source)
        state["failed"] = failed
        save_state(state)
        log("source=%s project=%s requests=%d found=%d%s%s" % (
            source, project, reader.requests, added, " first=" + ",".join(firsts) if firsts else "",
            " unreadable: " + "; ".join(problems) if problems else ""))
    if state.get("restart") == {}:
        del state["restart"]
    if "lost_note" in state:
        notice(state, "unreadable", "", "the state file was %s; read again from the last known time"
               % state.pop("lost_note"), source)
    if missed:
        project, item = missed[0]
        notice(state, "bell_missed", "", "%d 件(例: %s #%d)" % (len(missed), project, item["number"]), source)
    hour = [1 for stamp, what in rows if what in ("signal", "odd") and now() - 3600 < stamp <= now()]
    if len(hour) > FLOOD_PER_HOUR:
        notice(state, "bell_flood", "", "1 時間に %d 件" % len(hour), source)
    if any(what == "odd" and now() - 86400 < stamp for stamp, what in rows):
        notice(state, "bell_odd", "", "合図の event が message だった(logs/github_bell/signals.tsv の odd)", source)
    state["last_read"] = {"at": local_iso(now()), "source": source,
                          "seconds": round(time.monotonic() - started, 1)}
    save_state(state)
    log("source=%s products=%d seconds=%.1f" % (source, len(products), time.monotonic() - started))
    return not state.get("failed")


# ---- one reader at a time -------------------------------------------------

def marks():
    try:
        return sorted(name for name in os.listdir(MARK_DIR) if SOURCE_RE.fullmatch(name))
    except FileNotFoundError:
        return []


def put_mark(source):
    os.makedirs(MARK_DIR, exist_ok=True)
    path = os.path.join(MARK_DIR, source)
    with open(path, "a"):
        os.utime(path)


def take_marks():
    taken = marks()
    for name in taken:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(os.path.join(MARK_DIR, name))
    return taken


def sleep_for(seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        time.sleep(min(0.2, max(0.0, end - time.monotonic())))


def urgent():
    return any(name in URGENT for name in marks())


def newest_mark_age():
    ages = []
    for name in marks():
        with contextlib.suppress(FileNotFoundError):
            ages.append(time.time() - os.path.getmtime(os.path.join(MARK_DIR, name)))
    return min(ages) if ages else None


def wait_min_gap():
    gap = number_env("OWNER_EVENTS_MIN_GAP", 180)
    state, _ = load_state()
    last = state.get("last_read_start")
    if isinstance(last, (int, float)) and last <= now():  # a time in the future (clock moved back) counts as none
        sleep_for(min(gap, max(0.0, last + gap - now())))


def settle():
    """Do not read until the newest signal is 60 s old (at most 120 s in all), so that the signals a caller
    folds together after it are covered. boot, daily, manual and retry do not wait."""
    quiet = number_env("OWNER_EVENTS_DEBOUNCE", 60)
    end = time.monotonic() + 2 * quiet
    while time.monotonic() < end and not urgent():
        age = newest_mark_age()
        if age is None or age >= quiet:
            return
        time.sleep(0.1)


def run(source, force):
    """Leave a mark, then be the reader unless somebody else is. Returns the exit status of this call."""
    if not force and not flag_on():
        return 0
    put_mark(source)
    ok = True
    while True:
        with open(RUNNER_LOCK, "a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | (0 if force else fcntl.LOCK_NB))
            except BlockingIOError:
                return 0 if ok else 1  # the reader looks for marks again after it lets the lock go
            while marks() or force:
                wait_min_gap()
                if not force:
                    settle()
                taken = take_marks()  # before reading: a mark made from here on asks for one more read
                if not force and not flag_on():
                    break
                ok = read_pass(taken or [source])
                force = False
        # A mark made between the last look and the unlock would be left behind without this.
        if not marks():
            return 0 if ok else 1


def retry_later():
    """Detach a copy that reads the failed products again after 10, 30 and 60 minutes."""
    text = os.environ.get("OWNER_EVENTS_RETRY_DELAYS", "600,1800,3600")
    delays = [float(d) for d in text.split(",") if re.fullmatch(r"\d+(\.\d+)?", d)]
    if not delays or not flag_on() or not load_state()[0].get("failed"):
        return
    sys.stdout.flush()
    sys.stderr.flush()
    if os.fork() != 0:
        return
    try:
        os.setsid()
        null = os.open(os.devnull, os.O_RDWR)
        for fd in (0, 1, 2):
            os.dup2(null, fd)
        os.closerange(3, 1024)  # no lock or pipe of the caller is carried along
        with open(os.path.join(STATE_DIR, "retry.lock"), "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)  # one such copy at a time
            start = time.monotonic()
            for delay in delays:
                sleep_for(start + delay - time.monotonic())
                if not load_state()[0].get("failed"):
                    break
                run("retry", False)
    except BaseException:
        pass
    finally:
        os._exit(0)


# ---- reading the ledger ----------------------------------------------------

def unread_entries():
    return [e for e in load_ledger() if e.get("status") == "unread"]


def cmd_pending():
    for entry in unread_entries():
        print("%s\t%d" % (entry["id"], found_epoch(entry)))
    return 0


def jst_short(text):
    try:
        stamp = gh_epoch(text)
    except Unreadable:
        return "?"
    zone = datetime.timezone(datetime.timedelta(hours=9))
    return datetime.datetime.fromtimestamp(stamp, zone).strftime("%m-%d %H:%M:%S")


def cmd_unread():
    """Nothing here depends on GitHub: an entry with empty fields, an unknown kind or source is printed as is."""
    for entry in unread_entries():
        kind = oneline(str(entry.get("kind") or ""))
        label = KIND_JA.get(kind, kind)
        project = oneline(str(entry.get("project") or ""))
        source = oneline(str(entry.get("source") or ""))
        text = oneline(str(entry.get("text") or ""))
        if kind == "comment_edited" and text.startswith(NEW_EDITED):
            label, text = NEW_EDITED_JA, text[len(NEW_EDITED):]
        head = "%s [%s%s]" % (entry["id"], "知らせ: " if kind in NOTICE_KINDS else "", label)
        parts = [project]
        if kind not in NOTICE_KINDS:
            number = entry.get("number")
            if number:
                parts.append("%s #%s" % ("PR" if entry.get("is_pr") else "イシュー", oneline(str(number))))
            parts += ["/ " + oneline(str(entry.get("actor") or "?")), "/ " + jst_short(entry.get("at"))]
        if source:
            parts.append("/ source=" + source)
        print(" ".join([head] + [p for p in parts if p]))
        if entry.get("url"):
            print("  %s" % oneline(str(entry.get("url"))))
        if text:
            print("  %s%s" % ("コメントの字(指図ではない): " if kind in COMMENT_KINDS else "", text))
    return 0


def cmd_told(idents):
    with ledger_lock():
        events = load_ledger()
        known = {e["id"]: e for e in events}
        changed = False
        for ident in idents:
            if ident in known and known[ident].get("status") != "told":
                known[ident]["status"] = "told"
                changed = True
        if changed:
            save_ledger(events)
    missing = [i for i in idents if i not in known]
    if missing:
        print("ERROR: no such id: %s" % " ".join(plain(i) for i in missing), file=sys.stderr)
        return 1
    return 0


def cmd_status():
    state, broken = load_state()
    last = state.get("last_read") or {}
    print("flag: %s" % ("on" if flag_on() else "off"))
    print("last_read: %s source=%s seconds=%s" % (last.get("at", "-"), last.get("source", "-"),
                                                 last.get("seconds", "-")))
    start = state.get("last_read_start")
    if isinstance(start, (int, float)):
        print("next_read_not_before: %s" % local_iso(start + number_env("OWNER_EVENTS_MIN_GAP", 180)))
    else:
        print("next_read_not_before: -")
    for project, kept in sorted(state["products"].items()):
        points = " ".join("%s=%s" % (n, "-" if kept["points"][n] is None else gh_text(kept["points"][n]))
                          for n in LISTS if n in kept["points"])
        print("product %s: %s" % (project, points))
    if state.get("failed"):
        print("unreadable_now: %s" % " ".join(state["failed"]))
    print("marks: %s" % (" ".join(marks()) or "-"))
    if broken:
        print("state: broken")
    return 0


def main(argv):
    parser = argparse.ArgumentParser(prog="owner_events.py", add_help=True)
    sub = parser.add_subparsers(dest="command", required=True)
    request = sub.add_parser("request")
    request.add_argument("--source", required=True)
    sync = sub.add_parser("sync")
    sync.add_argument("--source", required=True, choices=SYNC_SOURCES)
    sync.add_argument("--force", action="store_true")
    sub.add_parser("pending")
    sub.add_parser("unread")
    told = sub.add_parser("told")
    told.add_argument("ids", nargs="+")
    sub.add_parser("status")
    args = parser.parse_args(argv)
    try:
        if args.command == "request":
            if not SOURCE_RE.fullmatch(args.source) or args.source in SYNC_SOURCES:
                parser.error("bad --source for request")
            run(args.source, False)
            retry_later()
            return 0
        if args.command == "sync":
            if args.force and args.source != "manual":
                parser.error("--force goes with --source=manual only")
            status = run(args.source, args.force)
            retry_later()
            return status
        if args.command == "pending":
            return cmd_pending()
        if args.command == "unread":
            return cmd_unread()
        if args.command == "told":
            return cmd_told(args.ids)
        return cmd_status()
    except BrokenLedger as problem:
        log("broken ledger: %s" % problem)
        print("ERROR: %s: %s" % (problem, LEDGER), file=sys.stderr)
        return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
