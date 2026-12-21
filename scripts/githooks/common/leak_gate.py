#!/usr/bin/env python3
# shogun-common-hook leak_gate (cmd_339 件N): 公開される製品リポジトリへの push の前に、内部語・利用者名・ホスト名・秘匿値の形を止める関門。
"""Block a push that would publish internal words, user or host names, or secret shapes.

Who calls it
    ``common/pre-push`` calls ``leak_gate.py check <remote> <url>`` after the secret-value check
    has passed, with git's pre-push standard input (``<local ref> <local sha> <remote ref> <remote sha>``
    lines).  The installed copy (``install.sh``) sits next to the installed pre-push.

Who it guards (option B of cmd_339)
    Only a repository registered in ``config/projects.yaml`` with ``factory: true`` (or ``leak_scan: true``).
    Every other repository -- advisory-runbook, the lord's other projects -- passes without a look.

The base itself (the lord's decision, 2026-12-03: a loosening, kept to these two exceptions)
    When the repository being checked is the one this very file lives in, at ``scripts/githooks/common/``:
    (1) ``user-or-host`` findings do not stop the push (the base's own paths name the home directory);
    (2) the hits listed in ``BASE_ALLOWED_HITS`` (fake tokens of two test files) are let through.
    The words list and every other secret shape still stop it.  Both exceptions are written in this
    tracked file, so changing them takes a commit; the untracked registry cannot grant them.  An installed
    copy of this file and every other repository get no exception.

What it looks at
    Only what the push would publish: the added lines, the added/changed file paths and the commit
    message of each commit in the pushed range, and the ref names.  The range is the same as the
    secret-value check: a new ref sends every commit the remote does not hold; an existing ref sends
    ``<remote sha>..<local sha>``.  Removed lines and unchanged lines are not looked at.
    "Holds" means the remote-tracking refs of the destination.  When the push names a URL (git then gives the
    URL as the remote name), the remotes whose URL is the same place are used; when none is, every remote's
    tracking refs are (a note goes to stderr).  The gate never reads more than ``MAX_PUSHED_COMMITS`` commits:
    a longer range stops the push with a message (cmd_401).

What it looks for (three kinds, as in advisory-runbook-public tools/history_scan.py)
    ``internal-word``  words from a list kept OUTSIDE every repository (a list inside would be found by the scan).
    ``user-or-host``   the user name, home-directory name and host name of this machine (read at run time).
    ``secret-shape``   the shape of a token or key (the matched text is never printed).

Provenance
    The words-file format, the identity rule, the secret shapes and the diff reader are adapted from
    advisory-runbook-public ``tools/history_scan.py`` (commit 869aa560941985042098f328adc8d8d454ae5cfa,
    2026-12-02, MIT).  They are copied here, not imported, so this gate does not depend on another repository
    being present or unchanged.  history_scan scans ``git log --all``; this gate scans the pushed range only.
    The absolute-path and e-mail rules of history_scan are NOT used (an absolute path holding the user name
    is caught by ``user-or-host``; e-mail addresses are common in public code).

Output policy
    A matched text is never printed: not in the message, not in a path (a path that itself matches is
    withheld), not in a ref name.  The report shows the commit id, the place, the kind and a count.

Failing closed
    For a guarded repository, a words file that cannot be read or is empty, a registry that cannot be read,
    or a git call that fails, stops the push (exit 1).  A repository that is not guarded passes (exit 0).

Diagnostic: ``leak_gate.py tree <worktree> [--words-file W]`` counts, per kind, the lines of the tracked files of a working tree
(names holding ``.env`` and files with a NUL byte are not read); it prints the head commit and counts, never a matched text.

Test doors (disclosed, not closable here): SHOGUN_PROJECTS_FILE and SHOGUN_LEAK_WORDS_FILE point the gate at
another registry / words file, like SHOGUN_SECRETS_FILE does for the secret check.  ``--no-verify`` is
stopped by permissions.deny, not by this file.

Exit codes: 0 pass, 1 blocked or failed closed, 64 wrong use.
"""

from __future__ import annotations

import argparse
import contextlib
import getpass
import hashlib
import os
import re
import socket
import subprocess
import sys
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from pathlib import Path

EXIT_PASS = 0
EXIT_BLOCK = 1
EXIT_USAGE = 64

KIND_WORD = "internal-word"
KIND_IDENTITY = "user-or-host"
KIND_SECRET = "secret-shape"

DEFAULT_WORDS = "~/.config/multi-agent-shogun/leak_words.txt"

# Added-line hits allowed in the base only: (file path, secret rule, sha256 of the matched text).
# The matched values themselves are not copied here.
BASE_ALLOWED_HITS: frozenset[tuple[str, str, str]] = frozenset(
    {
        (
            "tests/factory/issue_token.bats",
            "github-token",
            "5fd565ef9e9b59bace2a67e2745dc9f37ca5d17ce843f42b1987c9ed53ec31e3",
        ),
        (
            "tests/factory/issue_token_fake_api.py",
            "github-token",
            "5fd565ef9e9b59bace2a67e2745dc9f37ca5d17ce843f42b1987c9ed53ec31e3",
        ),
    }
)

ZERO = re.compile(r"^0+$")

# The most commits one push may send through the gate.  Reading a commit costs a diff each, so a range with no
# published base (a new branch whose remote-tracking refs are missing, an unknown destination) used to run for
# minutes without a word.  Past the limit the gate stops the push and says so (the safe direction).
# 200: a contract branch or a feature branch sends a handful to a few dozen commits; 200 is a few times the
# largest of those; 200 commits read in a few seconds (small commits) to about a minute (large ones).  SHOGUN_LEAK_MAX_COMMITS may only LOWER it (a test door).
MAX_PUSHED_COMMITS = 200
MAX_COMMITS_ENV = "SHOGUN_LEAK_MAX_COMMITS"


class GateError(Exception):
    """The gate could not decide; the push is stopped (fail closed)."""


class TooManyCommits(GateError):
    """The push would send more commits than the gate reads (``limit``); the push is stopped."""

    def __init__(self, limit: int) -> None:
        super().__init__(f"more than {limit} commits")
        self.limit = limit


@dataclass(frozen=True)
class Rule:
    name: str
    kind: str
    pattern: re.Pattern[str]
    secret: bool = False


@dataclass(frozen=True)
class Finding:
    commit: str  # 12 hex, or "" for a ref name
    where: str  # commit message / file path / added line / ref name
    path: str | None  # already masked: a matched text is replaced by ***
    line: int | None
    kind: str
    rule: str  # printed only for secret shapes


# ---------------------------------------------------------------- rules


def _join(*parts: str) -> str:
    """Join pieces so that this file does not itself hold a string that looks like a token."""
    return "".join(parts)


def secret_rules() -> list[Rule]:
    shapes: list[tuple[str, str]] = [
        ("anthropic-key", _join("s", "k-ant-", r"[A-Za-z0-9_\-]{8,}")),
        ("openai-style-key", _join("s", "k-", r"[A-Za-z0-9]{20,}")),
        ("github-token", _join("gh", "[pousr]", "_", r"[A-Za-z0-9]{20,}")),
        ("github-fine-grained-token", _join("github", "_pat_", r"[A-Za-z0-9_]{20,}")),
        ("bearer-value", _join("Bea", "rer", r"\s+", r"[A-Za-z0-9._~+/=\-]{8,}")),
        ("aws-access-key-id", _join("AK", "IA", "[0-9A-Z]{16}")),
        ("slack-token", _join("xo", "x[baprs]-", r"[A-Za-z0-9\-]{10,}")),
        ("slack-webhook-url", _join("hooks", r"\.slack", r"\.com/services/", r"[A-Za-z0-9/_\-]{10,}")),
        ("private-key-block", _join("-----BEGIN ", r"[A-Z ]*", "PRIVATE KEY", "-----")),
        ("json-web-token", _join("ey", "J", r"[A-Za-z0-9_\-]{10,}\.", "ey", "J", r"[A-Za-z0-9_\-]{10,}\.")),
    ]
    return [Rule(name, KIND_SECRET, re.compile(text), secret=True) for name, text in shapes]


def identity_rules(names: Iterable[str]) -> list[Rule]:
    """Whole-word, case-insensitive rules for user and host names (names under 3 characters are ignored)."""
    rules: list[Rule] = []
    seen: set[str] = set()
    for raw in names:
        name = raw.strip()
        if len(name) < 3 or name.lower() in seen:
            continue
        seen.add(name.lower())
        pattern = re.compile(rf"(?<![A-Za-z0-9]){re.escape(name)}(?![A-Za-z0-9])", re.IGNORECASE)
        rules.append(Rule("name", KIND_IDENTITY, pattern))
    return rules


def runtime_identities() -> list[str]:
    names: list[str] = []
    with contextlib.suppress(KeyError, OSError):
        names.append(getpass.getuser())
    names.append(Path.home().name)
    names.append(socket.gethostname())
    return [n for n in names if n]


def load_words(path: Path) -> list[Rule]:
    """One entry per line; blank and ``#`` lines skipped; ``re:`` starts a regular expression; case-insensitive."""
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise GateError(f"the words file cannot be read ({type(exc).__name__})") from exc
    rules: list[Rule] = []
    for number, line in enumerate(text.splitlines(), start=1):
        entry = line.strip()
        if not entry or entry.startswith("#"):
            continue
        if entry.startswith("re:"):
            body = entry[3:]
            if not body:
                raise GateError(f"words file line {number}: empty regular expression")
            try:
                pattern = re.compile(body, re.IGNORECASE)
            except re.error as exc:
                raise GateError(f"words file line {number}: bad regular expression") from exc
            if pattern.search(""):
                raise GateError(f"words file line {number}: the expression matches empty text")
            rules.append(Rule("word", KIND_WORD, pattern))
        else:
            rules.append(Rule("word", KIND_WORD, re.compile(re.escape(entry), re.IGNORECASE)))
    if not rules:
        raise GateError("the words file has no entries")
    return rules


def build_rules(words_file: Path, extra_identities: Sequence[str] = ()) -> list[Rule]:
    return [*load_words(words_file), *identity_rules([*runtime_identities(), *extra_identities]), *secret_rules()]


def masked(text: str, rules: Sequence[Rule]) -> str:
    """``text`` with every match of every rule replaced by ``***`` (for showing a path without the matched text)."""
    for r in rules:
        text = r.pattern.sub("***", text)
    return text


def hits(text: str, rules: Sequence[Rule]) -> list[Rule]:
    """The rules that match somewhere in ``text`` (the matched text is not returned)."""
    return [r for r in rules if any(m.group(0) for m in r.pattern.finditer(text))]


def allowed_hit(path: str | None, rule: Rule, text: str, allowed: frozenset[tuple[str, str, str]]) -> bool:
    """True when every match of the secret-shape ``rule`` in ``text`` is listed in ``allowed`` for ``path``."""
    if path is None or not rule.secret:
        return False
    return all(
        (path, rule.name, hashlib.sha256(m.group(0).encode("utf-8")).hexdigest()) in allowed
        for m in rule.pattern.finditer(text)
        if m.group(0)
    )


# ---------------------------------------------------------------- git


def git(*args: str) -> str:
    try:
        proc = subprocess.run(["git", *args], capture_output=True, check=False)
    except OSError as exc:
        raise GateError(f"cannot run git ({type(exc).__name__})") from exc
    if proc.returncode != 0:
        raise GateError(f"git {args[0]} failed")
    return proc.stdout.decode("utf-8", "replace")


_HUNK = re.compile(r"^(@@+) (.*?) @@+")
_NEW_START = re.compile(r"\+(\d+)(?:,\d+)?")


def _header_path(line: str) -> str | None:
    """The path in a ``diff --git`` or ``diff --cc`` header line (adapted from history_scan)."""
    if line.startswith("diff --git "):
        rest = line[len("diff --git a/") :]
        half = (len(rest) - len(" b/")) // 2
        if half > 0 and rest[:half] == rest[half + len(" b/") :] and rest[half : half + 3] == " b/":
            return rest[:half]
        if " b/" in rest:
            return rest.rsplit(" b/", 1)[1]
        return None
    for prefix in ("diff --cc ", "diff --combined "):
        if line.startswith(prefix):
            return line[len(prefix) :]
    return None


def commit_findings(
    sha: str, rules: Sequence[Rule], allowed: frozenset[tuple[str, str, str]] = frozenset()
) -> list[Finding]:
    """Findings in the message, the paths and the added lines of one commit.

    ``allowed`` lets listed secret-shape hits through, in added lines only.
    """
    cid = sha[:12]
    out: list[Finding] = []
    message = git("log", "-1", "--format=%B", sha)
    for number, line in enumerate(message.split("\n"), start=1):
        for r in hits(line, rules):
            out.append(Finding(cid, "commit message", None, number, r.kind, r.name if r.secret else ""))
    diff = git(
        "-c", "core.quotepath=off", "diff-tree", "-p", "-r", "--root", "--cc", "--no-commit-id",
        "-U0", "--text", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", sha,
    )  # fmt: skip
    path: str | None = None
    in_hunk = False
    parents = 1
    new_line = 0
    for raw in diff.split("\n"):
        header = _header_path(raw)
        if header is not None:
            path = header
            in_hunk = False
            for r in hits(header, rules):
                out.append(Finding(cid, "file path", masked(header, rules), None, r.kind, r.name if r.secret else ""))
            continue
        if not in_hunk and raw.startswith("+++ b/"):
            path = raw[len("+++ b/") :]
        hunk = _HUNK.match(raw)
        if hunk is not None:
            in_hunk = True
            parents = len(hunk.group(1)) - 1
            new = _NEW_START.search(hunk.group(2))
            new_line = int(new.group(1)) if new else 0
            continue
        if not in_hunk or raw.startswith("\\") or len(raw) < parents:
            continue
        prefix, text = raw[:parents], raw[parents:]
        if "+" in prefix:
            for r in hits(text, rules):
                if allowed_hit(path, r, text, allowed):
                    continue
                shown_path = masked(path, rules) if path is not None else None
                out.append(Finding(cid, "added line", shown_path, new_line, r.kind, r.name if r.secret else ""))
            new_line += 1
        elif "-" not in prefix:
            new_line += 1
    return out


def max_commits() -> int:
    """The commit limit: ``MAX_PUSHED_COMMITS``, or a smaller positive number from the environment."""
    raw = os.environ.get(MAX_COMMITS_ENV, "")
    if raw.isdigit() and 0 < int(raw) < MAX_PUSHED_COMMITS:
        return int(raw)
    return MAX_PUSHED_COMMITS


def _same_place(url: str) -> str:
    """A URL reduced for comparison: no user name or password, no trailing slash or ``.git``."""
    u = url.strip()
    m = re.match(r"^(([A-Za-z0-9+.-]+::)?[A-Za-z][A-Za-z0-9+.-]*://)([^/?#]*)(.*)$", u)
    if m:
        u = m.group(1) + m.group(3).rsplit("@", 1)[-1] + m.group(4)
    else:
        head = u.split("/", 1)[0]
        if "@" in head and ":" in head.rsplit("@", 1)[-1]:
            u = u[len(head.rsplit("@", 1)[0]) + 1 :]
    u = u.rstrip("/")
    return u[:-4] if u.endswith(".git") else u


def published_exclusions(remote_name: str, url: str) -> tuple[list[str], str | None]:
    """The rev-list arguments that name what the destination already holds, and a note when it is a guess.

    git hands the hook the remote's NAME, or the URL itself when the push names a URL.  The remote-tracking
    refs of a URL are not under any pattern, so ``--remotes=<URL>`` removed nothing and every commit of the
    history was read.  A URL is therefore matched to the remotes whose fetch or push URL is the same place;
    when none is, the tracking refs of every known remote are used (the commit limit still holds).
    """
    known = [r for r in git("remote").split("\n") if r]
    if remote_name in known:
        return [f"--remotes={remote_name}"], None
    wanted = {_same_place(x) for x in (remote_name, url) if x}
    matched: list[str] = []
    for name in known:
        urls: list[str] = []
        for extra in ([], ["--push"]):
            with contextlib.suppress(GateError):
                urls += git("remote", "get-url", *extra, "--all", name).split("\n")
        if any(u and _same_place(u) in wanted for u in urls):
            matched.append(name)
    if matched:
        return [f"--remotes={n}" for n in matched], "destination is a URL; published commits taken from: " + ", ".join(matched)
    return ["--remotes"], "destination is a URL that matches no remote; published commits taken from every remote"


def pushed_commits(remote_name: str, local_sha: str, remote_sha: str, url: str = "") -> list[str]:
    """The commits this push would send (same range as the secret-value check in common/pre-push).

    At most ``max_commits()`` are read; a longer range raises ``TooManyCommits``.
    """
    remote_known = False
    if not ZERO.match(remote_sha):
        try:
            git("cat-file", "-e", f"{remote_sha}^{{commit}}")
            remote_known = True
        except GateError:
            remote_known = False
    excl, note = published_exclusions(remote_name, url)
    if note:
        sys.stderr.write(f"pre-push: {note}\n")
    limit = max_commits()
    args = ["rev-list", f"--max-count={limit + 1}", local_sha, "--not"]
    if remote_known:
        args.append(remote_sha)
    args += excl
    commits = [c for c in git(*args).split("\n") if c]
    if len(commits) > limit:
        raise TooManyCommits(limit)
    return commits


# ---------------------------------------------------------------- registry


def _registry_file() -> Path | None:
    """Where the registry is.  None means: a clean checkout of the base without a registry (no guarded repository)."""
    env = os.environ.get("SHOGUN_PROJECTS_FILE")
    if env:
        p = Path(env)
        if not p.is_file():
            raise GateError("SHOGUN_PROJECTS_FILE does not point at a file")
        return p
    here = Path(os.path.realpath(__file__)).parent
    pointer = here / "leak_gate.root"
    if pointer.is_file():
        try:
            root = Path(pointer.read_text(encoding="utf-8").strip())
        except OSError as exc:
            raise GateError("leak_gate.root cannot be read") from exc
        p = root / "config" / "projects.yaml"
        if not p.is_file():
            raise GateError("the registry named by leak_gate.root is missing")
        return p
    if here.name == "common" and here.parent.name == "githooks":
        p = here.parent.parent.parent / "config" / "projects.yaml"
        return p if p.is_file() else None
    raise GateError("no registry location is known (run install.sh again)")


def guarded_git_dirs() -> set[str]:
    """Real paths of the git directories of the registered repositories that carry ``factory: true``."""
    reg = _registry_file()
    if reg is None:
        return set()
    try:
        import yaml  # PyYAML; only needed when a registry exists
    except ImportError as exc:
        raise GateError("PyYAML is not available to read the registry") from exc
    try:
        data = yaml.safe_load(reg.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, yaml.YAMLError) as exc:
        raise GateError(f"the registry cannot be read ({type(exc).__name__})") from exc
    projects = data.get("projects") if isinstance(data, dict) else None
    if not isinstance(projects, list):
        raise GateError("the registry has no projects list")
    dirs: set[str] = set()
    for entry in projects:
        if not isinstance(entry, dict):
            continue
        if entry.get("factory") is True or entry.get("leak_scan") is True:
            path = entry.get("path")
            if not isinstance(path, str) or not path:
                raise GateError("a guarded registry entry has no path")
            dirs.add(os.path.realpath(os.path.join(os.path.expanduser(path), ".git")))
    return dirs


def this_git_dir() -> str:
    common = git("rev-parse", "--git-common-dir").strip()
    return os.path.realpath(common)


def is_own_base(git_dir: str) -> bool:
    """True when ``git_dir`` belongs to the repository this very file lives in, at its tracked place.

    An installed copy (``install.sh``) does not sit at that place, so it never says True.
    """
    here = Path(os.path.realpath(__file__)).parent
    if here.parts[-3:] != ("scripts", "githooks", "common"):
        return False
    return os.path.realpath(here.parents[2] / ".git") == git_dir


# ---------------------------------------------------------------- check (the hook)


def _words_file() -> Path:
    return Path(os.path.expanduser(os.environ.get("SHOGUN_LEAK_WORDS_FILE") or DEFAULT_WORDS))


def report(findings: Sequence[Finding], file=sys.stderr) -> None:
    file.write(
        "pre-push: 拒否 — 公開される製品リポジトリへの push に、内部語・利用者名・ホスト名・秘匿値の形が含まれます"
        "(一致した文字は表示しません):\n"
    )
    shown: set[tuple[str, str, str, int | None, str]] = set()
    for f in findings:
        place = f.where if f.path is None else f"{f.where} {f.path}"
        key = (f.commit, place, f.kind, f.line, f.rule)
        if key in shown:
            continue
        shown.add(key)
        if len(shown) > 40:
            continue
        loc = f":{f.line}" if f.line is not None else ""
        who = f"commit {f.commit}" if f.commit else "ref"
        rule = f" ({f.rule})" if f.rule else ""
        file.write(f"    {who} — {place}{loc} — {f.kind}{rule}\n")
    if len(shown) > 40:
        file.write(f"    …ほか {len(shown) - 40} 件\n")
    kinds: dict[str, int] = {}
    for f in findings:
        kinds[f.kind] = kinds.get(f.kind, 0) + 1
    file.write("    件数: " + ", ".join(f"{k}={v}" for k, v in sorted(kinds.items())) + "\n")
    file.write(
        "対処: 該当の語を除いて commit を直してから再 push する。検査の例外を足す・緩めるのは守りを緩める変更で、殿の承認を要する。\n"
    )


def cmd_check(remote_name: str, url: str = "") -> int:
    try:
        guarded = guarded_git_dirs()
        if not guarded:
            return EXIT_PASS
        git_dir = this_git_dir()
        if git_dir not in guarded:
            return EXIT_PASS
        base = is_own_base(git_dir)
        allowed = BASE_ALLOWED_HITS if base else frozenset()
        rules = build_rules(_words_file())
        findings: list[Finding] = []
        seen: set[str] = set()
        for row in sys.stdin.read().splitlines():
            parts = row.split()
            if len(parts) != 4:
                continue
            local_ref, local_sha, remote_ref, remote_sha = parts
            if ZERO.match(local_sha):
                continue  # deleting a ref sends no commit
            for ref in dict.fromkeys([local_ref, remote_ref]):
                for r in hits(ref, rules):
                    findings.append(Finding("", "ref name (withheld)", None, None, r.kind, r.name if r.secret else ""))
            for sha in pushed_commits(remote_name, local_sha, remote_sha, url):
                if sha in seen:
                    continue
                seen.add(sha)
                if len(seen) > max_commits():
                    raise TooManyCommits(max_commits())
                findings.extend(commit_findings(sha, rules, allowed))
        if base:  # dropped after the scan, so the name rules still mask paths shown in a report
            findings = [f for f in findings if f.kind != KIND_IDENTITY]
    except TooManyCommits as exc:
        sys.stderr.write(
            f"pre-push: 拒否 — 送る commit が {exc.limit} 本を超えるため、内部語の関門は読み切らず push を止めます。\n"
            "  公開済みの印(remote の追跡の枝)が無い新しい枝や、remote の名でない送り先で起きます。\n"
            "  対処: remote の名で押す・先に fetch して追跡の枝を新しくする・押す範囲を分ける。\n"
        )
        return EXIT_BLOCK
    except GateError as exc:
        sys.stderr.write(f"pre-push: 内部語の関門が判断できないため push を拒否します ({exc})。\n")
        sys.stderr.write(
            "  語の一覧の置き場: ${SHOGUN_LEAK_WORDS_FILE:-~/.config/multi-agent-shogun/leak_words.txt}"
            "(殿が手で置く・中身は repo・報告・ログに書かぬ)。\n"
        )
        return EXIT_BLOCK
    if findings:
        report(findings)
        return EXIT_BLOCK
    return EXIT_PASS


# ---------------------------------------------------------------- scan (diagnostic: counts only)


def cmd_scan(repo: Path, revrange: str, words: Path) -> int:
    """Count findings in a commit range of ``repo`` without any registry.  Prints counts only."""
    try:
        rules = build_rules(words)
        os.chdir(repo)
        commits = [c for c in git("rev-list", *revrange.split()).split("\n") if c]
        findings: list[Finding] = []
        for sha in commits:
            findings.extend(commit_findings(sha, rules))
    except (GateError, OSError) as exc:
        sys.stderr.write(f"leak_gate scan: failed ({type(exc).__name__})\n")
        return EXIT_BLOCK
    kinds: dict[str, int] = {}
    where: dict[str, int] = {}
    for f in findings:
        kinds[f.kind] = kinds.get(f.kind, 0) + 1
        where[f.where] = where.get(f.where, 0) + 1
    ncommits = len({f.commit for f in findings})
    sys.stdout.write(
        f"commits={len(commits)} commits_with_findings={ncommits} findings={len(findings)} "
        f"by_kind={dict(sorted(kinds.items()))} by_place={dict(sorted(where.items()))}\n"
    )
    return EXIT_BLOCK if findings else EXIT_PASS


# ---------------------------------------------------------------- tree (diagnostic: counts only)


def tree_counts(repo: Path, words: Path) -> int:
    """Count, per kind, the lines of the tracked files of a working tree that the rules match.

    Prints the head commit, the number of files read, the number of binary files skipped and one count per
    kind -- never a matched text, a file name or a line.  Files whose name holds ``.env`` are not read.
    Exit 0 when the counts were made (whatever they are), 1 when they could not be.
    """
    try:
        rules = build_rules(words)
        os.chdir(repo)
        head = git("rev-parse", "HEAD").strip()
        names = [n for n in git("-c", "core.quotepath=off", "ls-files", "-z").split("\0") if n]
        counts = {KIND_WORD: 0, KIND_IDENTITY: 0, KIND_SECRET: 0}
        files = 0
        binary = 0
        for name in names:
            if ".env" in os.path.basename(name):
                continue
            if os.path.islink(name):
                data = os.readlink(name).encode("utf-8", "replace")
            elif os.path.isdir(name):
                continue  # a submodule's directory
            else:
                data = Path(name).read_bytes()
            if b"\0" in data:
                binary += 1
                continue
            files += 1
            for line in data.decode("utf-8", "replace").split("\n"):
                for kind in {r.kind for r in hits(line, rules)}:
                    counts[kind] += 1
    except (GateError, OSError) as exc:
        sys.stderr.write(f"leak_gate tree: failed ({type(exc).__name__})\n")
        return EXIT_BLOCK
    sys.stdout.write(f"head={head} files={files} binary_skipped={binary}\n")
    for kind in (KIND_WORD, KIND_IDENTITY, KIND_SECRET):
        sys.stdout.write(f"{kind}: {counts[kind]}\n")
    return EXIT_PASS


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="leak_gate")
    sub = parser.add_subparsers(dest="cmd", required=True)
    chk = sub.add_parser("check", help="pre-push entry: args are git's <remote name> <url>; stdin is git's ref lines")
    chk.add_argument("remote_name", nargs="?", default="")
    chk.add_argument("url", nargs="?", default="")
    scan = sub.add_parser("scan", help="count findings in a range (diagnostic; counts only)")
    scan.add_argument("--repo", type=Path, required=True)
    scan.add_argument("--range", dest="revrange", required=True, help="a git rev-list range, e.g. 'HEAD~20..HEAD'")
    scan.add_argument("--words-file", type=Path, required=True)
    tree = sub.add_parser("tree", help="count matching lines in the tracked files of a working tree (diagnostic; counts only)")
    tree.add_argument("repo", type=Path, help="a git working tree")
    tree.add_argument("--words-file", type=Path, default=None, help="default: the words file 'check' uses")
    try:
        args = parser.parse_args(argv)
    except SystemExit:
        return EXIT_USAGE
    if args.cmd == "check":
        return cmd_check(args.remote_name, args.url)
    if args.cmd == "tree":
        return tree_counts(args.repo, args.words_file or _words_file())
    return cmd_scan(args.repo, args.revrange, args.words_file)


if __name__ == "__main__":
    raise SystemExit(main())
