#!/usr/bin/env python3
"""docker_gc.py — 作業で作った Docker の物と build cache の片づけ (cmd_541・殿の決め factory283)。

打ち方: docker_gc.py [--daily | --dry-run]
  --daily  日に 1 度の拾い (schedule-daily)。作業の終わりの呼びと消し方は同じで、この走りだけが下の runs.tsv を書く。

印 (どの作業が作った物か):
  1. compose が付ける label com.docker.compose.project が cmd<番号>_<席>[-_<足し>] の形の物
     (席が COMPOSE_PROJECT_NAME をこの形にして打つ)。
  2. compose の label が無い物は、label shogun.task=<task_id> と shogun.cmd=cmd_<番号> の両方
     (docker run・build・volume create などに席が --label で付ける)。task_id の席が 1 つに決まる時だけ。
  compose の label が在ってこの形でない物は「印なし」(shogun の label がイメージから移っていても数えない)。

消すのは次の全部に当たる物だけ (どれか 1 つでも欠ければ残す):
  - 印が在り、その作業が軍師の点検に合格している (読みは scripts/task_gc.py と同じ。ここに書き直さない)。
  - コンテナは止まっている (running・paused・restarting でない)。
  - volume・network は、compose の印の時は名が <project 名>_ で始まり、使うコンテナが「この回に消すコンテナ」だけ。
    名無しの volume は、使うコンテナが同じ印の消すコンテナだけの時に、その印を引き継ぐ。
  - イメージは、使うコンテナが「この回に消すコンテナ」だけで、札が追跡 file に出ず、digest も出ない。
  - 残す印の一覧 (config の keep) に名も ID も無い。
印の無い物は 1 つも消さない。名・大きさ・作った日・使っている物・見立てを一覧に書く (殿への伺いの元)。

打つ命令は `container rm` `volume rm` `network rm` `image rm --no-prune` (どれも名指し・-f なし) と、
条件を付けた 2 回の `builder prune` だけ。まとめて消す命令 (system/volume/container/image prune) は使わない。

旗 config/settings.yaml の features.docker_gc = off | list | on (欄が無い・空・未知の値は off)。
  off  : 何も読まず書かずに exit 0。
  list : 一覧 (logs/docker_gc/<刻>.tsv) を書くだけ。
  on   : 消す。ただし初めの 3 回の消しは、軍師の合格の記しの在る一覧に、同じ字で在る行だけ (一覧の後に変わった物は残る)。
--dry-run を付けた手の打ちは、旗に依らず読むだけ (GitHub も読まない・知らせ・板・状態の記録に触れない)。

記し = queue/reports/docker_gc_pass_<任意>.yaml (1 つは 1 回だけ使う。scripts/finished_copies.py の記しと同じ欄):
  list: logs/docker_gc/<刻>.tsv
  sha256: <その一覧の file の sha256>
  qa_decision: pass
  checked_by: gunshi

何も消さない場面: 別の回が走っている / docker が答えない / 動いているコンテナが在る / 残す印の一覧が無い・形が違う /
登録簿・本陣・製品の repo・task と報告が読めない。
拾いの記録: logs/docker_gc/runs.tsv (追記だけ・見出しなし・タブ区切り 4 列。--daily の走りだけ・旗が off の日は書かない):
  刻 YYYY-MM-DDTHH:MM:SS / ok か ng / 訳の符号 - running docker repo other / 短い訳。
  ok = 拾いを最後まで打てた (list なら一覧が作れた)。ng = 何も見られない・消せずに終わった。
  3 日続けて ng を殿へ知らせるのは scripts/storage_notice.sh の側で、この script は数えも知らせもしない。
終了: 0 = 困っていない / 1 = 読めない・断られた / 2 = 使い方の誤り / 3 = 別の回が走っている。

環境変数 (試験の差替口): DOCKER_GC_ROOT・DOCKER_GC_CONFIG・DOCKER_GC_LOG_DIR・DOCKER_GC_DOCKER (docker の命令)・
DOCKER_GC_NTFY (本文が引数 1 つ)・DOCKER_GC_KARO (本文が引数 1 つ)・SHOGUN_FACTORY_REGISTRY・
DOCKER_GC_LOCK_WAIT (--daily が前の走りを待つ秒・既定 600)。
"""
import datetime
import fcntl
import glob
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import time

sys.dont_write_bytecode = True
SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
ROOT = os.environ.get("DOCKER_GC_ROOT") or os.path.dirname(SCRIPT_DIR)
CONFIG = os.environ.get("DOCKER_GC_CONFIG") or os.path.join(ROOT, "config", "docker_gc.yaml")
LOG_DIR = os.environ.get("DOCKER_GC_LOG_DIR") or os.path.join(ROOT, "logs", "docker_gc")
DOCKER = os.environ.get("DOCKER_GC_DOCKER") or "docker"
NTFY = os.environ.get("DOCKER_GC_NTFY") or ""
KARO = os.environ.get("DOCKER_GC_KARO") or ""
REGISTRY = os.environ.get("SHOGUN_FACTORY_REGISTRY") or os.path.join(ROOT, "config", "projects.yaml")
SETTINGS = os.path.join(ROOT, "config", "settings.yaml")
DASHBOARD = os.path.join(ROOT, "dashboard.md")
JST = datetime.timezone(datetime.timedelta(hours=9))
MARK_START = "<!-- DOCKER_GC_STATUS_START -->"
MARK_END = "<!-- DOCKER_GC_STATUS_END -->"
GATE_RUNS = 3          # 初めのこの回数の消しは、軍師の合格の記しが要る
HALT_AFTER = 3         # 消すのがこの回数続けて断られたら、一覧だけに落ちる
CACHE_UNUSED = "168h"  # 7 日使っていない build cache
CACHE_MAX = "5368709120"  # build cache の上限 (byte = 1024 の底の 5GB。字の 5GB は底の読みで少なくなり得る)
FRESH_DAYS = 7         # 見立て: 印の無いイメージは、この日数より新しければ「判じられない」
DOCKER_TIMEOUT = 120
GIT_TIMEOUT = 180
TAB = "\t"

# 名が資格情報らしい file は読まない。文章の file は「名指し」に数えない。
EXCLUDE = [":(exclude,icase)*%s*" % w for w in ("secret", "token", "credential", ".env", ".pem", ".key", "tok.json")]
EXCLUDE += [":(exclude)*.md", ":(exclude)docs/*", ":(exclude).shogun/*"]
GREP = r"sha256:[0-9a-f]{64}|[A-Za-z0-9._/-]+:|_IMAGE|image|FROM "
COMPOSE_PATHS = [":(glob)**/*compose*.yaml", ":(glob)**/*compose*.yml"]
REMOTE_RE = re.compile(r"^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git$")
BRANCH_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/-]*$")
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
ID_RE = re.compile(r"^sha256:[0-9a-f]{64}$")
HEX_RE = re.compile(r"^[0-9a-f]{64}$")
# 引数の先頭に置かれても旗と読まれない字だけを、docker へ渡す名として通す。
REF_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/:@-]*$")
PROJECT_RE = re.compile(r"^cmd([0-9]+)_(ashigaru[1-7]|gunshi)(?:[_-][a-z0-9_-]*)?$")
# 陣の試しの組の名の形 (見立てにだけ使う。消すかは決めない)
TRIAL_RE = re.compile(r"^(cmd[0-9]|ashigaru[0-9]|gunshi|dryrun|qc[0-9]|sub[_0-9]|c[0-9]{3})")
STOPPED = ("exited", "created", "dead")
BUILTIN_NETWORKS = ("bridge", "host", "none")
KINDS = ("container", "volume", "network", "image")  # 消す順


class Stop(Exception):
    """何も消さない。alert=True は知らせる。"""

    def __init__(self, kind, why, alert=True):
        super().__init__(why)
        self.kind, self.why, self.alert = kind, why, alert


def clean(text):
    return re.sub(r"[\t\r\n]+", " ", str(text))[:400]


def now():
    return datetime.datetime.now(JST)


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def flag_value():
    inside = False
    for line in (read(SETTINGS) or "").splitlines():
        if re.match(r"^features:", line):
            inside = True
            continue
        if inside and re.match(r"^[^\s#]", line):
            inside = False
        if inside:
            m = re.match(r"^\s+docker_gc:\s*(.*)$", line)
            if m:
                v = re.sub(r"[\"'\s]", "", re.sub(r"\s*#.*$", "", m.group(1)))
                return v if v in ("on", "list") else "off"
    return "off"


def run(cmd, timeout, env=None):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=timeout,
                           stdin=subprocess.DEVNULL, env=env, cwd=ROOT)
    except subprocess.TimeoutExpired:
        return 124, "", "timed out"
    except OSError as e:
        return 127, "", "cannot run: %s" % e.__class__.__name__
    return r.returncode, r.stdout, r.stderr


# ---- 作業の合否 (scripts/task_gc.py と同じ読み) ------------------------------

def load_task_gc():
    os.environ["TASK_GC_ROOT"] = ROOT
    spec = importlib.util.spec_from_file_location("task_gc_for_docker", os.path.join(SCRIPT_DIR, "task_gc.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Tasks:
    """印の作業が点検に合格したか。判じは task_gc.py の物を呼ぶ。読めなければ止める。"""

    def __init__(self):
        self.gc = load_task_gc()

    def seat_of(self, task_id, num):
        """label の task_id を持つ席。1 つに決まらなければ ''。"""
        seats = ["ashigaru%d" % n for n in range(1, 8)]
        found = set()
        for seat in seats + ["gunshi"]:
            t = self.gc.task_of(seat)
            if t and t["task_id"] == task_id and self.gc.cmd_num(t["parent_cmd"]) == num:
                found.add(seat)
        for seat in seats:
            if task_id in self.gc.reports(seat, num):
                found.add(seat)
        for _, _, text in self.gc.gunshi_reports():
            if self.gc.field(text, "task_id") == task_id and self.gc.cmd_num(self.gc.field(text, "parent_cmd")) == num:
                found.add("gunshi")
        return found.pop() if len(found) == 1 else ""

    def why_not(self, seat, num):
        """消してよければ ''。そうでなければ残す訳。"""
        gc = self.gc
        try:
            if gc.busy(seat, num):
                return "作業中の task が在る"
            judged = gc.verdicts()
            if seat == "gunshi":
                for n in range(1, 8):
                    if gc.busy("ashigaru%d" % n, num):
                        return "点検する相手の作業が終わっていない"
                if gc.checking(num, judged):
                    return "判定の出ていない報告が在る"
                if not any(gc.cmd_num(gc.field(t, "parent_cmd")) == num and gc.field(t, "qa_decision")
                           for _, _, t in gc.gunshi_reports()):
                    return "判定の報告が無い"
                return ""
            wait = gc.waiting_qc(seat, num, judged)
            if wait:
                return "点検に合格していない task が在る: %s" % wait
            mine = set(gc.reports(seat, num))
            t = gc.task_of(seat)
            if t and gc.cmd_num(t["parent_cmd"]) == num:
                mine.add(t["task_id"])
            if not any(judged[0].get((seat, tid)) == "pass" for tid in mine):
                return "点検に合格した記録が無い"
            return ""
        except Exception as e:
            raise Stop("task", "task と報告が読めない(%s)" % e.__class__.__name__)


def mark_of(labels, tasks):
    """(席, cmd の番号) か None。"""
    project = labels.get("com.docker.compose.project")
    if project is not None:
        m = PROJECT_RE.match(str(project))
        return (m.group(2), m.group(1)) if m else None
    task_id, cmd = str(labels.get("shogun.task") or ""), str(labels.get("shogun.cmd") or "")
    m = re.match(r"^cmd_([0-9]+)$", cmd)
    if not (task_id and m):
        return None
    seat = tasks.seat_of(task_id, m.group(1))
    return (seat, m.group(1)) if seat else None


# ---- config・登録簿・追跡 file -----------------------------------------------

def load_yaml(path, what):
    try:
        import yaml
        with open(path, encoding="utf-8") as f:
            return yaml.safe_load(f)
    except Exception as e:
        raise Stop(what, "%s が読めない(%s)" % (os.path.basename(path), e.__class__.__name__))


def full_name(name):
    """札の無い名は :latest。digest と ID はそのまま。"""
    if ID_RE.match(name) or "@" in name:
        return name
    return name if ":" in name.rsplit("/", 1)[-1] else name + ":latest"


def load_keep():
    if not os.path.exists(CONFIG):
        raise Stop("config", "設定の file が無い(config/%s)" % os.path.basename(CONFIG))
    doc = load_yaml(CONFIG, "config")
    bad = Stop("config", "残す印の一覧の形が違う(%s)" % os.path.basename(CONFIG))
    if not isinstance(doc, dict) or set(doc) != {"keep"} or not isinstance(doc["keep"], list):
        raise bad
    names = {}
    for entry in doc["keep"]:
        if not (isinstance(entry, dict) and set(entry) == {"name", "why"}
                and isinstance(entry["name"], str) and entry["name"].strip()
                and isinstance(entry["why"], str) and entry["why"].strip()):
            raise bad
        names[entry["name"].strip()] = names[full_name(entry["name"].strip())] = entry["why"].strip()
    return names


def load_products():
    doc = load_yaml(REGISTRY, "registry")
    projects = doc.get("projects") if isinstance(doc, dict) else None
    if not isinstance(projects, list) or not all(isinstance(p, dict) for p in projects):
        raise Stop("registry", "登録簿に projects の一覧が無い")
    out = []
    for p in projects:
        if p.get("factory") is not True:
            continue
        pid, path = str(p.get("id", "")), p.get("path")
        branch, remote = p.get("default_branch"), p.get("remote")
        if not (isinstance(path, str) and path.startswith("/") and isinstance(branch, str)
                and BRANCH_RE.match(branch) and isinstance(remote, str) and REMOTE_RE.match(remote)):
            raise Stop("registry", "登録簿の %s の行に path・default_branch・remote が揃わない" % clean(pid))
        out.append((pid, path, branch, remote))
    if not out:
        raise Stop("registry", "登録簿に factory の repo が 1 つも無い")
    return out


def git(path, *args, env=None):
    return run(["git", "-C", path] + list(args), GIT_TIMEOUT, env=env)


def remote_git_env():
    """GitHub を読む呼びは、認証なし・https だけ。手元の設定や鍵を借りない。"""
    env = dict(os.environ)
    env.update(GIT_TERMINAL_PROMPT="0", GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1",
               GIT_ALLOW_PROTOCOL="https")
    return env


def remote_head(pid, path, branch, remote):
    """GitHub の既定のブランチの今の版を、手元で読める sha にして返す。読めなければ止める。"""
    env = remote_git_env()
    ref = "refs/heads/" + branch
    rc, out, _ = git(path, "-c", "credential.helper=", "ls-remote", remote, ref, env=env)
    found = [l.split(TAB)[0] for l in out.splitlines() if l.endswith(TAB + ref)]
    if rc != 0 or len(found) != 1 or not SHA_RE.match(found[0]):
        raise Stop("repo", "%s の GitHub の今の版が読めない" % pid)
    sha = found[0]
    if git(path, "cat-file", "-e", sha + "^{commit}")[0] != 0:
        # 取り寄せの後の自動の掃除を切る(どこからも指されていない古い commit を掃除させない)
        git(path, "-c", "credential.helper=", "-c", "gc.auto=0", "-c", "maintenance.auto=false", "fetch", "--quiet",
            "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", remote, ref, env=env)
        if git(path, "cat-file", "-e", sha + "^{commit}")[0] != 0:
            raise Stop("repo", "%s の手元が古い(GitHub の今の版 %s が手元に無い)" % (pid, sha[:8]))
    return sha


def grep_rev(label, path, rev, pattern, paths):
    rc, out, _ = git(path, "grep", "-hIE", "-e", pattern, rev, "--", *paths, *EXCLUDE)
    if rc not in (0, 1):
        raise Stop("repo", "%s の追跡 file が読めない" % label)
    return out


def defaults(text):
    while True:
        new = re.sub(r"\$\{[A-Za-z_]\w*:?-([^${}]*)\}", r"\1", text)
        if new == text:
            break
        text = new
    return re.sub(r"(?<![\w.-])docker\.io/(library/)?", "", text)


def collect_repos(offline):
    """(名指しを探す字, 製品の compose の名の集まり)。

    repo ごとに、手元の HEAD と既定のブランチ(と GitHub の今の版)を合わせる(残す側へ倒す)。
    offline(手の --dry-run)は GitHub を読まない。"""
    texts, names = [], set()
    sources = [("本陣", ROOT, "main", None, ["scripts", "templates"])]
    sources += [(pid, path, branch, remote, ["."]) for pid, path, branch, remote in load_products()]
    for label, path, branch, remote, paths in sources:
        revs = []
        for rev in ("HEAD", "refs/heads/" + branch):
            rc, out, _ = git(path, "rev-parse", "--verify", "--quiet", rev + "^{commit}")
            if rc == 0 and SHA_RE.match(out.strip()):
                revs.append(out.strip())
            elif rev == "HEAD":
                raise Stop("repo", "%s が読めない" % label)
        if remote and not offline:
            revs.append(remote_head(label, path, branch, remote))
        for rev in dict.fromkeys(revs):
            texts.append(grep_rev(label, path, rev, GREP, paths))
            if remote:
                for line in grep_rev(label, path, rev, r"^name:", COMPOSE_PATHS).splitlines():
                    m = re.match(r"^name:\s*[\"']?([A-Za-z0-9_.-]+)", defaults(line))
                    if m:
                        names.add(m.group(1))
    return defaults("\n".join(texts)), names


def named_in(ref, text):
    if "@" in ref:  # digest は別に照らす
        return False
    if re.search(r"(?<![\w./-])" + re.escape(ref) + r"(?![\w-]|\.\w)", text):
        return True
    if ref.endswith(":latest"):  # 札を書かない FROM・image: の行
        bare = re.escape(ref[: -len(":latest")])
        return re.search(r"(?:\bFROM\s+(?:--\S+\s+)*|\bimage:\s*[\"']?|_IMAGE=[\"']?)" + bare + r"(?![\w./:@-])",
                         text) is not None
    return False


# ---- docker を読む -----------------------------------------------------------

def docker(*args):
    return run([DOCKER] + list(args), DOCKER_TIMEOUT)


def docker_read(*args):
    rc, out, _ = docker(*args)
    if rc != 0:
        raise Stop("docker", "docker が答えない(%s)" % " ".join(args[:2]), alert=False)
    return out


def rows_of(out, ids, width, what):
    """inspect の出力を欄に割る。行の数と欄の数が合わなければ止める。"""
    lines = [l for l in out.split("\n") if l]
    rows = [l.split(TAB) for l in lines]
    if len(rows) != len(ids) or any(len(r) != width for r in rows):
        raise Stop("docker", "docker の %s の読みの形が違う" % what, alert=False)
    return rows


def labels_of(text, what):
    try:
        value = json.loads(text or "null") or {}
        assert isinstance(value, dict)
    except (ValueError, AssertionError):
        raise Stop("docker", "%s の label が読めない" % what, alert=False)
    return value


def when(s):
    """docker の時刻。読めなければ None。"""
    m = re.match(r"^(\d{4}-\d\d-\d\d)[T ](\d\d:\d\d:\d\d)(?:\.\d+)?\s*(Z|[+-]\d\d:?\d\d)", s)
    if not m:
        return None
    day, clock, zone = m.groups()
    zone = "+00:00" if zone == "Z" else zone[:3] + ":" + zone[-2:]
    try:
        return datetime.datetime.fromisoformat("%sT%s%s" % (day, clock, zone))
    except ValueError:
        return None


def running():
    return len(docker_read("ps", "-q").split())


CONTAINER_FORMAT = TAB.join([
    "{{.Id}}", "{{.Name}}", "{{.Image}}", "{{.Config.Image}}", "{{.State.Status}}", "{{.State.FinishedAt}}",
    "{{.Created}}", "{{json .Config.Labels}}",
    '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{end}}{{end}}',
    "{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}"])
IMAGE_FORMAT = TAB.join([
    "{{.Id}}", "{{json .RepoTags}}", "{{json .RepoDigests}}", "{{.Created}}", "{{.Metadata.LastTagTime}}",
    "{{.Size}}", '{{with .Config}}{{with index . "Labels"}}{{json .}}{{end}}{{end}}'])


def containers():
    ids = docker_read("ps", "-a", "-q", "--no-trunc").split()
    if not ids:
        return []
    sizes = dict(l.split(TAB, 1) for l in docker_read(
        "ps", "-a", "-s", "--no-trunc", "--format", "{{.ID}}" + TAB + "{{.Size}}").splitlines() if TAB in l)
    out = []
    for r in rows_of(docker_read("inspect", "--type", "container", "--format", CONTAINER_FORMAT, *ids),
                     ids, 10, "コンテナ"):
        name = r[1].lstrip("/")
        if not (HEX_RE.match(r[0]) and REF_RE.match(name) and ID_RE.match(r[2])):
            raise Stop("docker", "コンテナの読みの形が違う", alert=False)
        out.append({"kind": "container", "ref": name, "id": r[0], "image": r[2], "image_ref": r[3], "status": r[4],
                    "finished": r[5], "created": r[6], "labels": labels_of(r[7], "コンテナ"),
                    "volumes": r[8].split(), "networks": r[9].split(), "size": sizes.get(r[0], "?"),
                    "stamp": "%s %s %s" % (r[6], r[4], r[5])})
    return out


def volumes():
    names = docker_read("volume", "ls", "-q").split()
    if not names:
        return []
    sizes = {}
    rc, out, _ = docker("system", "df", "-v", "--format", "json")  # 大きさは一覧のためだけ。読めなければ ?
    if rc == 0:
        try:
            sizes = {v["Name"]: str(v.get("Size", "?")) for v in json.loads(out).get("Volumes") or []}
        except (ValueError, KeyError, TypeError, AttributeError):
            sizes = {}
    out = []
    form = TAB.join(["{{.Name}}", "{{.CreatedAt}}", "{{json .Labels}}"])
    for r in rows_of(docker_read("volume", "inspect", "--format", form, *names), names, 3, "volume"):
        if not REF_RE.match(r[0]):
            raise Stop("docker", "volume の名の形が違う", alert=False)
        out.append({"kind": "volume", "ref": r[0], "id": r[0], "created": r[1], "stamp": r[1],
                    "labels": labels_of(r[2], "volume"), "size": sizes.get(r[0], "?")})
    return out


def networks():
    ids = docker_read("network", "ls", "-q", "--no-trunc").split()
    if not ids:
        return []
    form = TAB.join(["{{.Id}}", "{{.Name}}", "{{.Created}}", "{{json .Labels}}"])
    out = []
    for r in rows_of(docker_read("network", "inspect", "--format", form, *ids), ids, 4, "network"):
        if r[1] in BUILTIN_NETWORKS:
            continue
        if not (HEX_RE.match(r[0]) and REF_RE.match(r[1])):
            raise Stop("docker", "network の読みの形が違う", alert=False)
        out.append({"kind": "network", "ref": r[1], "id": r[0], "created": r[2], "stamp": r[2],
                    "labels": labels_of(r[3], "network"), "size": "0"})
    return out


def images():
    ids = list(dict.fromkeys(docker_read("image", "ls", "-a", "-q", "--no-trunc").split()))
    if not ids:
        return []
    out = []
    for r in rows_of(docker_read("image", "inspect", "--format", IMAGE_FORMAT, *ids), ids, 7, "イメージ"):
        try:
            assert ID_RE.match(r[0])
            tags, digs = json.loads(r[1]) or [], json.loads(r[2]) or []
            assert all(isinstance(x, str) and REF_RE.match(x) for x in tags + digs)
        except (AssertionError, ValueError, TypeError):
            raise Stop("docker", "イメージの一覧の形が読めない", alert=False)
        tagged = when(r[4])
        if tagged and tagged.year < 2000:  # 名が付いた日が記されていない
            tagged = None
        refs = tags or digs or [r[0]]  # 札が在れば札(最後の札と共に digest も消える)
        out.append({"kind": "image", "ref": refs[0], "refs": refs, "id": r[0], "tags": tags, "digs": digs,
                    "created": r[3], "made": when(r[3]), "tagged": tagged, "size": r[5],
                    "stamp": "%s %s" % (r[3], " ".join(sorted(tags))), "labels": labels_of(r[6], "イメージ")})
    if {x["id"] for x in out} != set(ids):
        raise Stop("docker", "イメージの一覧が揃わない", alert=False)
    return out


# ---- 判じる ------------------------------------------------------------------

def users_of(obj, conts):
    if obj["kind"] == "volume":
        return [c for c in conts if obj["ref"] in c["volumes"]]
    if obj["kind"] == "network":
        return [c for c in conts if obj["ref"] in c["networks"]]
    if obj["kind"] == "image":
        names = set(obj["tags"]) | set(obj["digs"])
        return [c for c in conts if c["image"] == obj["id"] or full_name(c["image_ref"]) in names]
    return []


def named_tags(image, text, digests):
    hexes = {image["id"].split(":")[1]} | {d.split("sha256:")[1] for d in image["digs"] if "sha256:" in d}
    return bool(hexes & digests) or any(named_in(t, text) for t in image["tags"])


def kept(obj, keep):
    names = [obj["ref"], obj["id"]] + obj.get("refs", []) + obj.get("digs", [])
    hit = [n for n in names if n in keep]
    return keep[hit[0]] if hit else ""


def marked_verdict(obj, mark, users, gone, tasks, ctx):
    """印の在る物: 消してよければ ''。そうでなければ残す訳。gone = この回に消すコンテナの ID。"""
    why = tasks.why_not(*mark)
    if why:
        return why
    if kept(obj, ctx["keep"]):
        return "残す印: " + kept(obj, ctx["keep"])
    if obj["kind"] == "container":
        return "" if obj["status"] in STOPPED else "止まっていない(%s)" % obj["status"]
    others = [c["ref"] for c in users if c["id"] not in gone]
    if others:
        return "ほかの物が使う: %s" % " ".join(others[:5])
    project = obj["labels"].get("com.docker.compose.project")
    if obj["kind"] in ("volume", "network") and project is not None and not obj["ref"].startswith(project + "_"):
        return "名を固定した物(ほかの組と分け合う・製品のデータの疑い)"
    if obj["kind"] == "image" and named_tags(obj, ctx["text"], ctx["digests"]):
        return "追跡 file に名が出る(ほかの作業も使う名)"
    return ""


def opinion(obj, users, ctx, view):
    """印の無い物(と印の在る残す物)の見立て。消すかは決めない。"""
    if kept(obj, ctx["keep"]):
        return "残す", "残す印: " + kept(obj, ctx["keep"])
    project = obj["labels"].get("com.docker.compose.project")
    if obj["kind"] == "container":
        if obj["status"] not in STOPPED:
            return "残す", "動いている"
        if project in ctx["products"]:
            return "残す", "製品の compose の組"
        if TRIAL_RE.match(project or obj["ref"]):
            return "消してよさそう", "陣の試しの名の、止まったコンテナ"
        return "判じられない", "どの作業が作ったか分からない"
    if users:
        worst = [view.get(("container", c["ref"]), "判じられない") for c in users]
        for level in ("残す", "判じられない"):
            if level in worst:
                return level, "コンテナが使う"
        if obj["kind"] != "image":
            return "消してよさそう", "使うのは消してよさそうなコンテナだけ(中身は戻らない)"
        return "残す", "コンテナが使う"
    if obj["kind"] == "image":
        if named_tags(obj, ctx["text"], ctx["digests"]):
            return "残す", "追跡 file に名が出る"
        stamps = [obj["made"], obj["tagged"]]
        if None in stamps:
            return "判じられない", "日付が読めない"
        if (now() - max(stamps)).total_seconds() < FRESH_DAYS * 86400:
            return "判じられない", "%d 日より新しい" % FRESH_DAYS
        return "消してよさそう", "使うコンテナも名指しも無く %d 日より古い" % FRESH_DAYS
    if project in ctx["products"] or obj["ref"] in ctx["products"]:
        return "残す", "製品のデータ" if obj["kind"] == "volume" else "製品の compose の network"
    if obj["kind"] == "network":
        return "消してよさそう", "使うコンテナが無い(中身は無い)"
    if project and TRIAL_RE.match(project):
        return "消してよさそう", "陣の試しの名で、使うコンテナが無い(中身は戻らない)"
    return "判じられない", "使うコンテナが無いが、中身を持つ物"


def judge(objects, tasks, ctx):
    """各物に mark・users・delete(消すか)・view(見立て)・why を足す。コンテナを先に決める。"""
    conts = objects["container"]
    gone, view = set(), {}
    for c in conts:
        c["users"], c["mark"] = [], mark_of(c["labels"], tasks)
    for obj in objects["volume"] + objects["network"] + objects["image"]:
        obj["users"] = users_of(obj, conts)
        obj["mark"] = mark_of(obj["labels"], tasks)
    for kind in KINDS:
        for obj in objects[kind]:
            if kind == "volume" and "com.docker.volume.anonymous" in obj["labels"] and obj["mark"] is None:
                marks = {c["mark"] for c in obj["users"]}
                if len(marks) == 1 and obj["users"] and all(c["id"] in gone for c in obj["users"]):
                    obj["mark"] = marks.pop()
            why = marked_verdict(obj, obj["mark"], obj["users"], gone, tasks, ctx) if obj["mark"] else "印なし"
            obj["delete"] = not why
            if obj["delete"]:
                obj["view"], obj["why"] = "消してよさそう", "印の作業が点検に合格"
                if kind == "container":
                    gone.add(obj["id"])
            else:
                if obj["mark"]:
                    obj["view"], obj["why"] = "残す", why
                else:
                    obj["view"], seen = opinion(obj, obj["users"], ctx, view)
                    obj["why"] = "印なし・" + seen
            view[(kind, obj["ref"])] = obj["view"]


def cache_state():
    """(build cache の数, 大きさの字)。"""
    for line in docker_read("system", "df", "--format", "{{.Type}}" + TAB + "{{.TotalCount}}" + TAB
                            + "{{.Size}}").splitlines():
        f = line.split(TAB)
        if len(f) == 3 and f[0] == "Build Cache" and f[1].isdigit():
            return int(f[1]), f[2]
    raise Stop("docker", "build cache の量が読めない", alert=False)


CACHE_CALLS = [("until=" + CACHE_UNUSED, ["builder", "prune", "-f", "--filter", "until=" + CACHE_UNUSED]),
               ("max-used-space=" + CACHE_MAX, ["builder", "prune", "-f", "--max-used-space", CACHE_MAX])]


# ---- 一覧・記し --------------------------------------------------------------

COLS = ("した事", "種類", "名", "ID", "刻と状態", "大きさ", "作った日", "印", "使っている物", "見立て", "訳")


def row_key(cols):
    """記しと照らす字: 種類・名・ID・刻と状態・使っている物。"""
    return (cols[1], cols[2], cols[3], cols[4], cols[8])


def row(action, obj, ref=None, why=None):
    mark = "%s:cmd_%s" % obj["mark"] if obj.get("mark") else "-"
    users = " ".join(sorted(c["ref"] for c in obj.get("users", []))) or "-"
    return tuple(clean(x) for x in (action, obj["kind"], ref or obj["ref"], obj["id"], obj["stamp"], obj["size"],
                                    obj["created"], mark, users, obj["view"], why or obj["why"]))


class Record:
    def __init__(self, mode):
        os.makedirs(LOG_DIR, exist_ok=True)
        stamp = now()
        self.path = os.path.join(LOG_DIR, stamp.strftime("%Y%m%d_%H%M%S") + "_%d.tsv" % os.getpid())
        self.f = open(self.path, "x", encoding="utf-8")
        self.f.write("# docker_gc mode=%s at=%s\n" % (mode, stamp.isoformat(timespec="seconds")))
        self.f.write(TAB.join(COLS) + "\n")

    def add(self, cols):
        self.f.write(TAB.join(cols) + "\n")
        self.f.flush()

    def note(self, text):
        self.f.write("# %s\n" % clean(text))
        self.f.flush()

    def rel(self):
        return os.path.relpath(self.path, ROOT)


def sha_of(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def read_state(name):
    return (read(os.path.join(LOG_DIR, name)) or "").strip()


def write_state(name, value):
    path = os.path.join(LOG_DIR, name)
    with open(path + ".new", "w", encoding="utf-8") as f:
        f.write(str(value) + "\n")
    os.replace(path + ".new", path)


def runs():
    """これまでの消しの回: [(使った記しの sha か -)]。"""
    return [c[1] for c in (l.split(TAB) for l in read_state("deletions.tsv").split("\n")) if len(c) == 3]


def add_run(stamp, mark, count):
    with open(os.path.join(LOG_DIR, "deletions.tsv"), "a", encoding="utf-8") as f:
        f.write(TAB.join((stamp, mark, str(count))) + "\n")


def approved_keys(used):
    """使っていない合格の記しのいちばん新しい物 → (記しの sha, 消してよい行の鍵の集まり)。無ければ None。"""
    paths = glob.glob(os.path.join(ROOT, "queue", "reports", "docker_gc_pass*.yaml"))
    for path in sorted(paths, key=os.path.getmtime, reverse=True):
        text = read(path) or ""
        fields = {}
        for key in ("list", "sha256", "qa_decision", "checked_by"):
            m = re.search(r'^%s:[ \t]*["\']?([^"\'#\n]*)' % key, text, re.M)
            fields[key] = m.group(1).strip() if m else ""
        if fields["qa_decision"] != "pass" or fields["checked_by"] != "gunshi":
            continue
        mark = sha_of(path)
        if mark in used:
            continue
        listed = os.path.realpath(os.path.join(ROOT, fields["list"]))
        if not (listed.startswith(os.path.realpath(LOG_DIR) + os.sep) and os.path.isfile(listed)):
            continue
        if sha_of(listed) != fields["sha256"]:
            continue
        cols = [l.split(TAB) for l in (read(listed) or "").split("\n") if not l.startswith("#")]
        return mark, {row_key(c) for c in cols if len(c) == len(COLS) and c[0] == "消す予定"}
    return None


# ---- 知らせ ------------------------------------------------------------------

def board(text):
    """dashboard の印の塊を 1 行に差し替える(text が空なら消す)。印が崩れていれば書かない。"""
    body = read(DASHBOARD)
    if body is None:
        return
    lines = body.split("\n")
    starts = [i for i, l in enumerate(lines) if l == MARK_START]
    ends = [i for i, l in enumerate(lines) if l == MARK_END]
    if (starts or ends) and not (len(starts) == len(ends) == 1 and starts[0] < ends[0]):
        sys.stderr.write("docker-gc: dashboard の印が 1 組に揃わないので書かない\n")
        return
    if starts:
        del lines[starts[0]: ends[0] + 1]
    elif not text:
        return
    if text:
        at = next((i for i, l in enumerate(lines) if l.startswith("最終更新")), 0)
        lines[at + 1:at + 1] = [MARK_START, "> 🚨 " + text.replace("<!--", "").replace("-->", ""), MARK_END]
    tmp = DASHBOARD + ".docker_gc"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    os.chmod(tmp, os.stat(DASHBOARD).st_mode & 0o7777)
    os.replace(tmp, DASHBOARD)


def board_note(text, record):
    """dashboard の 1 行だけ。読めない時はこれと runs.tsv の ng まで (続けば見張りの側が知らせる)。"""
    board("Docker の片づけ: %s(記録: %s)" % (text, record.rel()))


def alert(kind, text, record):
    """dashboard の 1 行と、ntfy を種類ごとに 1 日 1 度。消すのを断られた時と道具の失敗だけに使う。"""
    board_note(text, record)
    mark = "told." + re.sub(r"[^a-z]", "", kind)
    today = now().strftime("%Y-%m-%d")
    if read_state(mark) == today:
        return
    cmd = [NTFY] if NTFY else ["bash", os.path.join(ROOT, "scripts", "ntfy.sh")]
    if run(cmd + ["Docker の片づけ: %s。記録は logs/docker_gc/ です。" % text], 60)[0] == 0:
        write_state(mark, today)


def ask_check(keys, record):
    """記しが要る時は、消す予定の中身が変わった時だけ家老へ 1 行。"""
    digest = hashlib.sha256(repr(sorted(keys)).encode()).hexdigest()
    if read_state("asked") == digest:
        return
    text = ("Docker の片づけは一覧だけで止まった(軍師の合格の記しが要る)。消す予定 %d 行。軍師に点検を頼め。一覧 %s sha256 %s"
            % (len(keys), record.rel(), sha_of(record.path)))
    cmd = [KARO, text] if KARO else ["bash", os.path.join(ROOT, "scripts", "inbox_write.sh"), "karo", text,
                                     "warning", "docker_gc"]
    if run(cmd, 60)[0] == 0:
        write_state("asked", digest)


STOP_CODES = {"docker": "docker", "repo": "repo", "registry": "repo", "task": "repo"}


def daily_record(done, code, why):
    """日に 1 度の拾いの記録 1 行: 刻・ok か ng・訳の符号・短い訳。"""
    with open(os.path.join(LOG_DIR, "runs.tsv"), "a", encoding="utf-8") as f:
        f.write(TAB.join((now().strftime("%Y-%m-%dT%H:%M:%S"), "ok" if done else "ng", code, clean(why))) + "\n")


def take_lock(lock, wait):
    """錠を取る。wait 秒まで待つ。取れなければ False。"""
    end = time.monotonic() + wait
    while True:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except OSError:
            if time.monotonic() >= end:
                return False
            time.sleep(1)


# ---- 本体 --------------------------------------------------------------------

def still_same(obj, ref):
    """消す直前の見直し。消してよければ ''。"""
    if obj["kind"] == "container":
        form = "{{.Id}} {{.State.Status}} {{.State.FinishedAt}}"
        rc, out, _ = docker("inspect", "--type", "container", "--format", form, obj["id"])
        want = [obj["id"], obj["status"], obj["finished"]]
        return "" if rc == 0 and out.split() == want else "読んだ時と違う"
    if obj["kind"] == "image":
        rc, out, _ = docker("image", "inspect", "--format", "{{.Id}}", ref)
        if rc != 0 or out.strip() != obj["id"]:
            return "名の指す物が読んだ時と違う"
        flt = "ancestor=" + obj["id"]
    elif obj["kind"] == "volume":
        rc, out, _ = docker("volume", "inspect", "--format", "{{.CreatedAt}}", obj["id"])
        if rc != 0 or out.strip() != obj["created"]:
            return "読んだ時と違う"
        flt = "volume=" + obj["id"]
    else:
        rc, out, _ = docker("network", "inspect", "--format", "{{.Id}}", obj["ref"])
        if rc != 0 or out.strip() != obj["id"]:
            return "読んだ時と違う"
        flt = "network=" + obj["id"]
    rc, out, _ = docker("ps", "-a", "-q", "--no-trunc", "--filter", flt)
    return "" if rc == 0 and not out.split() else "使うコンテナが在る"


def delete(objects, approved, tasks, record):
    """消す行を 1 つずつ。(消した数, 断られた名の一覧, 止めた訳)。"""
    count, refused = 0, []
    for kind in KINDS:
        for obj in objects[kind]:
            if not obj["delete"]:
                continue
            for ref in obj.get("refs", [obj["ref"]]):
                if approved is not None and row_key(row("消す予定", obj, ref)) not in approved:
                    record.add(row("残す", obj, ref, "合格の一覧に無いか、一覧の後に変わった"))
                    continue
                if running():
                    return count, refused, "途中で動くコンテナが現れた"
                why = tasks.why_not(*obj["mark"]) or still_same(obj, ref)
                if why:
                    record.add(row("見送り", obj, ref, "消す直前の見直し: " + why))
                    continue
                only = ["--no-prune"] if kind == "image" else []  # 名の無い親は一緒に消さない
                rc, _, err = docker(kind, "rm", *only, ref)
                if rc == 0:
                    count += 1
                    record.add(row("消した", obj, ref))
                else:
                    record.add(row("断られた", obj, ref, err))
                    refused.append(ref)
    return count, refused, ""


def prune_cache(cache_rows, approved, record):
    """条件を付けた builder prune を 2 回(1 回に 2 つの条件を重ねない)。(消した回数, 断られた名)。"""
    count, refused = 0, []
    for (name, call), cols in zip(CACHE_CALLS, cache_rows):
        if approved is not None and row_key(cols) not in approved:
            record.add(("残す",) + cols[1:10] + ("合格の一覧に無い",))
            continue
        if running():
            record.note("cache は見送り: 動いているコンテナが在る")
            break
        rc, out, err = docker(*call)
        if rc != 0:
            record.add(("断られた",) + cols[1:10] + (clean(err),))
            refused.append("build cache " + name)
            continue
        freed = re.search(r"^Total:\s*(\S+)", out, re.M)
        freed = freed.group(1) if freed else "?"
        record.add(("消した",) + cols[1:10] + ("空いた量 " + freed,))
        if freed != "0B":
            count += 1
    return count, refused


def sweep(flag, manual, record):
    """(できたか, 訳の符号, 訳, 断られた名)。"""
    if not manual:
        keep = load_keep()
    else:  # 手の見るだけの打ちは、一覧が無くても見立てを出す
        keep = load_keep() if os.path.exists(CONFIG) else {}
    docker_read("version", "--format", "{{.Server.Version}}")
    tasks = Tasks()
    def context(offline):
        text, products = collect_repos(offline)
        return {"keep": keep, "text": text, "products": products,
                "digests": set(re.findall(r"sha256:([0-9a-f]{64})", text))}

    ctx = context(True)
    objects = {"container": containers(), "volume": volumes(), "network": networks(), "image": images()}
    busy = running()
    judge(objects, tasks, ctx)
    # GitHub の今の版を読むのは、消す回 (on) で消す予定のイメージが在る時だけ。その時は読んだ字で判じ直す
    if flag == "on" and not manual and any(o["delete"] for o in objects["image"]):
        ctx = context(False)
        judge(objects, tasks, ctx)
    else:
        record.note("GitHub の今の版は読んでいない(手元の版で作った一覧)")

    plan = []
    for kind in KINDS:
        for obj in objects[kind]:
            for ref in obj.get("refs", [obj["ref"]]):
                plan.append(row("消す予定" if obj["delete"] else "残す", obj, ref))
    cache_rows = []
    count, size = cache_state()
    if count:
        for name, call in CACHE_CALLS:
            cache_rows.append(("消す予定", "cache", name, "-", "-", clean(size), "-", "-", "-", "消してよさそう",
                               "docker " + " ".join(call)))
    keys = {row_key(c) for c in plan + cache_rows if c[0] == "消す予定"}

    on = flag == "on" and not manual
    halted = on and os.path.exists(os.path.join(LOG_DIR, "halt"))
    gate = on and len(runs()) < GATE_RUNS
    got = approved_keys(set(runs())) if gate else None
    act = on and not halted and not busy and keys and (not gate or (got is not None and keys & got[1]))
    if not act:  # 一覧だけの回。この file が軍師の点検の相手になる
        for cols in plan + cache_rows:
            record.add(cols)
        record.note("印が在り消す条件に当たる行 %d・動いているコンテナ %d" % (len(keys), busy))
        print("docker-gc: 一覧だけ。消す予定 %d 行・動いているコンテナ %d" % (len(keys), busy))
        if not on:
            return True, "-", "一覧を書いた", []
        if halted:
            return False, "other", "消すのが続けて断られたので一覧だけ(logs/docker_gc/halt)", []
        if busy:
            return False, "running", "動いているコンテナが %d 個在る" % busy, []
        if not keys:
            return True, "-", "消す物が無い", []
        ask_check(keys, record)
        return True, "-", "軍師の合格の記し待ち(消す予定 %d 行)" % len(keys), []

    approved = got[1] if gate else None
    for cols in plan:
        if cols[0] != "消す予定":
            record.add(cols)
    removed, refused, stopped = delete(objects, approved, tasks, record)
    pruned, cache_refused = 0, []
    if not stopped:
        pruned, cache_refused = prune_cache(cache_rows, approved, record)
    refused += cache_refused
    if removed or pruned:
        add_run(now().strftime("%Y%m%d_%H%M%S"), got[0] if gate else "-", removed + pruned)
    print("docker-gc: 消した %d・cache の消し %d・断られた %d" % (removed, pruned, len(refused)))
    if stopped:
        record.note("途中で止めた: " + stopped)
        return False, "running", stopped, refused
    if refused:
        return False, "other", "%d 件が消せなかった" % len(refused), refused
    return True, "-", "消した %d・cache %d" % (removed, pruned), []


def main(argv):
    if argv not in ([], ["--daily"], ["--dry-run"]):
        sys.stderr.write("Usage: docker_gc.py [--daily | --dry-run]\n")
        return 2
    manual, daily = argv == ["--dry-run"], argv == ["--daily"]
    flag = "list" if manual else flag_value()
    if flag == "off":
        return 0
    os.makedirs(LOG_DIR, exist_ok=True)
    lock = open(os.path.join(LOG_DIR, "lock"), "a")
    wait = os.environ.get("DOCKER_GC_LOCK_WAIT", "600")
    if not take_lock(lock, int(wait) if daily and wait.isdigit() else 0):
        print("docker-gc: 別の回が走っている")
        if daily:
            daily_record(False, "other", "別の回が走っていて拾えなかった")
        return 3
    record = Record("dry-run" if manual else flag)
    print("docker-gc: 一覧 %s" % record.path)
    try:
        done, code, why, refused = sweep(flag, manual, record)
    except Stop as e:
        record.note("何も消さない: %s" % e.why)
        print("docker-gc: 何も消さない: %s" % e.why)
        if daily:
            daily_record(False, STOP_CODES.get(e.kind, "other"), e.why)
        if not manual and e.alert:
            board_note("何も消していません。%s" % e.why, record)
        return 1
    except Exception as e:  # 思わぬ失敗も「できなかった」と残して知らせる
        why = "道具の失敗(%s)" % e.__class__.__name__
        record.note(why + ": " + str(e)[:200])
        print("docker-gc: " + why)
        if daily:
            daily_record(False, "other", why)
        if not manual:
            alert("error", why, record)
        return 1
    if manual:
        return 0
    if daily:
        daily_record(done, code, why)
    if refused:
        count = read_state("failed_runs")
        count = (int(count) if count.isdigit() else 0) + 1
        write_state("failed_runs", count)
        if count >= HALT_AFTER:
            write_state("halt", now().isoformat())
        alert("refused", "%d 件が消せませんでした: %s" % (len(refused), ", ".join(refused[:5])), record)
        return 1
    if done:
        if flag == "on":
            write_state("failed_runs", 0)
        if not os.path.exists(os.path.join(LOG_DIR, "halt")):
            board("")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
