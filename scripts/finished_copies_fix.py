"""finished_copies.py の部品: 写しの中にだけ在る直しの案 (main に無い commit・未コミットの変更) を patch にする。

殿の答え factory284: 調べ・点検だけの写しは消してよいが、中にだけ在る直しの案は先に patch か報告へ移す。
直しの案かどうかは判じず、main に無い物を全部 patch にして、当て直すと同じ中身になることを確かめる。
写しには何も書かない (index は一時の dir に置き、object は 1 つも書かない。同じ中身を書くと git が元の object の
時刻を新しくして、写しが「一覧の後に変わった」と読まれる)。読み切れぬ時は Unreadable を投げ、呼び元は写しを残す。
写しの中のどこかに別の .git か bare の repo が在れば、その中は移せないので、写しごと残す。
ただし HEAD が記す部品 (submodule) の dir は、本陣の部品の dir への link か、中の file が全部 記された commit と同じ
中身と権で余分が無い時に限り、写しの中の別の写しと数えない (消しても失う物が無い)。部品の印の無い写しでも、.git の
指し先が確かに無く、中が本陣の部品の commit と同じ dir は同じ扱い。
移さない物は黙って捨てず、路の名を一覧 (not_moved.txt) に書く。資格情報らしい名の file は開かず、patch にも
一覧にも名を入れない (数だけ書く)。
"""
import hashlib
import os
import re
import stat
import subprocess
import tempfile

EXPORT_MAX = 5 * 1024 * 1024
TIPS_MAX = 40
COMMITS_MAX = 200
FILES_MAX = 500
NEAR_MAX = 60                                  # 親の無い commit の比べる元を探す、本陣と製品の commit の数
EMPTY_TREE = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
DIFF = ('--binary', '--full-index', '--no-renames', '--no-ext-diff', '--no-textconv', '--src-prefix=a/',
        '--dst-prefix=b/', '--ignore-submodules=all')
# git に無視される file のうち、patch に入れる形 (ほかに、実行の権が在る物と、先頭が #! の物)
SOURCE_EXT = ('.sh', '.bash', '.zsh', '.awk', '.py', '.rb', '.bats', '.patch', '.diff', '.go', '.php', '.ts', '.tsx',
              '.js', '.jsx', '.mjs', '.cjs', '.vue', '.c', '.h', '.rs', '.java', '.html', '.css', '.md', '.yaml',
              '.yml', '.json', '.toml', '.ini', '.conf', '.cfg', '.rules', '.sql', '.ps1')
SOURCE_NAMES = ('Makefile', 'Dockerfile', 'Caddyfile', 'Procfile', 'go.mod', 'go.sum', '.gitignore', '.dockerignore')
HAND_EXT = ('.patch', '.diff', '.sh', '.py')             # .git の中に在れば人が置いた物 (git は作らない)
DEP_DIRS = ('node_modules', 'vendor', '.venv', '__pycache__')   # 作り直せる依存の dir (中は数だけ書く)
SECRET_NAMES = ('settings.yaml',)
LIST_NAME = 'not_moved.txt'
# 写し自身の .work の下で、本陣の試験が作る出力の dir (run.XXXXXX の下だけ)。追っていない file は路の名だけを一覧に書く。
# 名を足すのは、その dir を作る試験の行を確かめた時だけ:
#   _tests/setup_reviewer_test      tests/factory/setup_reviewer.bats の mktemp (d7aacbe の 33 行)
#   _tests/setup_key_boundary_test  tests/factory/setup_key_boundary.bats の mktemp (d7aacbe の 25 行)
#   setup_reviewer_test             同じ試験の前の版 (54f08c6 の 31 行)
#   setup_key_boundary_test         同じ試験の前の版 (236862f の 23 行)
#   preview_install_test            tests/factory/preview_install.bats (ddbd914 の 24 行)
#   pr_size_test                    tests/factory/pr_size.bats (1ae7d72 の 22 行)
#   cmd332a_issue_token             tests/factory/issue_token.bats (b0c177b の 24 行)
#   cmd389_review_gh                tests/factory/review_gh.bats (1cd9607 の 27 行)
#   cmd389s3_review_run             tests/factory/review_run.bats (710b54b の 22 行)
TEST_RUN = re.compile(r'\.work/(?:_tests/(?:setup_reviewer_test|setup_key_boundary_test)'
                      r'|setup_reviewer_test|setup_key_boundary_test|preview_install_test|pr_size_test'
                      r'|cmd332a_issue_token|cmd389_review_gh|cmd389s3_review_run)/run\.[A-Za-z0-9]{6}/')


class Unreadable(Exception):
    """直しの案を見切れない (写しは残す)。"""


UNPAIRED = 'pack と索引が対でない'
BAD_REFLOG = 'reflog の行が読めぬ'
LOST_REFLOG = 'reflog の指す物が読めぬ'
REFLOG_LINE = re.compile(rb'([0-9a-f]{40,64}) ([0-9a-f]{40,64}) ')


def unpaired_pack(objects):
    """objects/pack の .pack と .idx の名の集まりが違うか、pack が 1 つも無いのに multi-pack-index が在るか。
    そういう pack の中身は git が並べず、fsck も 0 で終わり得るので、固有の物が在っても見えない。"""
    try:
        names = os.listdir(os.path.join(objects, 'pack'))
    except FileNotFoundError:
        return False
    packs = {n[:-len('.pack')] for n in names if n.endswith('.pack')}
    idxs = {n[:-len('.idx')] for n in names if n.endswith('.idx')}
    return packs != idxs or ('multi-pack-index' in names and not packs)


def run(argv, env, data, cwd, ok=(0,)):
    try:
        r = subprocess.run(argv, env=env, input=data, capture_output=True, cwd=cwd, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise Unreadable('git が終わらない (%s)' % type(e).__name__)
    if r.returncode not in ok:
        raise Unreadable('git %s が失敗' % next((a for a in argv[1:] if a.isalpha() or '-' in a[1:] and a[0] != '-'), ''))
    return r.stdout


def refuse_nested(path, parts=()):
    """写しの中のどこかに別の .git か bare の repo が在れば Unreadable (dir の名に依らず全部歩く)。
    parts = 中身を照らし終えた部品の dir の路 (写しの中の相対・Repo.safe_parts)。その中は数えない。"""
    def unreadable(_error):
        raise Unreadable('写しの中に読めぬ dir が在る')

    for base, dirs, files in os.walk(path, onerror=unreadable):
        if base == path:
            dirs[:] = [d for d in dirs if d != '.git']
            own = os.path.join(path, '.git')                # worktree は file (中に手の物は置けない)
            for _, gdirs, gfiles in os.walk(own, onerror=unreadable) if os.path.isdir(own) else ():
                gdirs[:] = [d for d in gdirs if d != 'objects']
                if any(n.endswith(HAND_EXT) for n in gfiles):
                    raise Unreadable('.git の中に手で置いた file が在る')
            continue
        if os.path.relpath(base, path) in parts:
            dirs[:] = []
            continue
        bare = 'HEAD' in files and 'objects' in dirs and 'refs' in dirs
        if bare or '.git' in dirs or '.git' in files:
            raise Unreadable('写しの中に別の写しが在る')


def dead_pointer(path):
    """path/.git が指し札の file で、指し先が確かに無いか。"""
    dot = os.path.join(path, '.git')
    if os.path.islink(dot) or not os.path.isfile(dot):
        return False
    with open(dot, 'rb') as f:
        head, mark, target = os.fsdecode(f.read(4096)).rstrip('\n').partition('gitdir: ')
    if head or not mark:
        return False
    try:
        os.lstat(os.path.realpath(os.path.join(path, target)))
    except FileNotFoundError:
        return True
    return False


class Repo:
    def __init__(self, path, tmp, main_repos, cred):
        self.path, self.tmp, self.cred, self.main_repos = path, tmp, cred, main_repos
        dot = os.path.join(path, '.git')
        if os.path.isfile(dot):
            with open(dot, encoding='utf-8', errors='surrogateescape') as f:
                gitdir = f.read().split('\n')[0].partition('gitdir: ')[2]
            gitdir = os.path.normpath(os.path.join(path, gitdir))
        else:
            gitdir = dot
        common = gitdir
        try:
            with open(os.path.join(gitdir, 'commondir'), encoding='utf-8') as f:
                common = os.path.normpath(os.path.join(gitdir, f.read().strip()))
        except OSError:
            pass
        self.gitdir = gitdir
        self.linked = common != gitdir            # worktree: refs と stash は元の repo の物で、消しても残る
        self.hidden = set()                       # 資格情報らしい名で移さない file (名は書かず数だけ)
        alt = [os.path.join(common, 'objects')] + [os.path.join(r, '.git/objects') for r in main_repos]
        os.makedirs(os.path.join(tmp, 'obj'), exist_ok=True)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        self.env.update(GIT_OPTIONAL_LOCKS='0', GIT_DIR=gitdir, GIT_WORK_TREE=path, GIT_LITERAL_PATHSPECS='1',
                        GIT_OBJECT_DIRECTORY=os.path.join(tmp, 'obj'), GIT_NO_REPLACE_OBJECTS='1',
                        GIT_INDEX_FILE=os.path.join(tmp, 'index'),
                        GIT_ALTERNATE_OBJECT_DIRECTORIES=':'.join(x for x in alt if os.path.isdir(x)))

    def git(self, *args, ok=(0,), data=None, env=None):
        argv = ['git', '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false', '-c', 'core.autocrlf=false',
                '-c', 'core.safecrlf=false', '-c', 'core.quotepath=false'] + list(args)
        return run(argv, env or self.env, data, self.path, ok)

    def names(self, *args):
        return [x for x in self.git(*args).split(b'\0') if x]

    def secret(self, name):
        base = os.path.basename(os.fsdecode(name).rstrip('/'))
        return bool(self.cred.search(base)) or base in SECRET_NAMES

    def hide(self, name):
        """資格情報らしい名なら数に入れて True。"""
        if not self.secret(name):
            return False
        self.hidden.add(name)
        return True

    def raw(self, *args, env=None):
        """diff --raw -z の行 → [(旧 mode, 新 mode, 旧 sha, 新 sha, 状態, 名)]"""
        fields = self.git(*args, env=env).split(b'\0')
        return [tuple(meta.lstrip(b':').split()[:5]) + (name,) for meta, name in zip(fields[0::2], fields[1::2])]

    def gitlinks(self, *trees):
        """{名: 註の行}。2 つの tree の間で変わった部品 (submodule) の指す先。patch には註として残す。"""
        out = {}
        for old_mode, new_mode, old, new, _, name in self.raw('diff', '--raw', '--no-renames', '--abbrev=40', '-z', *trees):
            if b'160000' in (old_mode, new_mode):
                out[name] = b'# subproject %s %s -> %s\n' % (name, old, new)
        return out

    def plain_dirs(self, parts=()):
        """部品 (submodule) の路に、照らし終えた物 (parts) でない link・file・中身の在る dir が在れば見切れない。"""
        for line in self.git('ls-files', '-s', '-z').split(b'\0'):
            if line.startswith(b'160000 '):
                name = line.split(b'\t', 1)[1]
                path = os.path.join(os.fsencode(self.path), name)
                if os.fsdecode(name) in parts or not os.path.lexists(path):
                    continue
                if os.path.islink(path) or not os.path.isdir(path) or os.listdir(path):
                    raise Unreadable('写しの中に別の写しが在る')

    def gitlinks_of(self, *args, env=None):
        """ls-tree -r / ls-files -s の行から {部品の路: sha}。"""
        out = {}
        for line in self.git(*args, env=env).split(b'\0'):
            if line.startswith(b'160000 '):
                meta, name = line.split(b'\t', 1)
                cols = meta.split()
                out[os.fsdecode(name)] = os.fsdecode(cols[2] if cols[1] == b'commit' else cols[1])
        return out

    def safe_parts(self, main_repos):
        """HEAD が記す部品のうち、消しても何も失わない物の路の集まり。迷う形は入れない (入らぬ物は今までどおり残る)。"""
        head = self.gitlinks_of('ls-tree', '-r', '-z', 'HEAD')
        # 写し自身が部品の git の中身を持つ時は、そこだけの commit が消え得るので 1 つも通さない
        if os.path.lexists(os.path.join(self.gitdir, 'modules')):
            return set()
        staged, index = head, os.path.join(self.gitdir, 'index')
        if os.path.isfile(index):                          # 写しの index には書かぬ
            copy = os.path.join(self.tmp, 'index.parts')
            with open(index, 'rb') as src, open(copy, 'wb') as dst:
                dst.write(src.read())
            staged = self.gitlinks_of('ls-files', '-s', '-z', env=dict(self.env, GIT_INDEX_FILE=copy))
        return {name for name, sha in head.items()
                if staged.get(name) == sha and self.same_part(name, sha, main_repos)} \
            | self.dead_parts(main_repos, set(head) | set(staged))

    def dead_parts(self, main_repos, marked):
        """部品の印 (marked) の無い写し (本陣の書き出しに git init した形) の部品の dir。本陣の部品の路に在り、.git の
        指し先が確かに無く、中が全部 本陣の記す commit と同じ (余分が無い) 物だけ。"""
        found = set()
        for main in main_repos:
            if not os.path.isdir(os.path.join(main, '.git', 'modules')):
                continue                                   # 部品を持たぬ repo は並べない (same_part が照らせない)
            try:
                links = self.gitlinks_of('ls-tree', '-r', '-z', '--full-tree', 'HEAD',
                                         env=dict(self.env, GIT_DIR=os.path.join(main, '.git')))
            except Unreadable:
                continue
            found |= {name for name, sha in links.items() if name not in marked
                      and dead_pointer(os.path.join(self.path, name)) and self.same_part(name, sha, [main])}
        return found

    def same_part(self, name, sha, main_repos):
        """部品の dir が、本陣の部品の dir への link か、中が全部 sha の commit と同じ (余分が無い) か。"""
        top = os.path.realpath(self.path)
        path = os.path.join(top, name)
        if os.path.realpath(os.path.dirname(path)) != os.path.dirname(path):
            return False                                   # 途中の dir が link
        if os.path.islink(path):
            return any(os.path.realpath(path) == os.path.realpath(os.path.join(m, name)) and os.path.isdir(path)
                       for m in main_repos)
        if not os.path.isdir(path):
            return False
        env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        env['GIT_NO_REPLACE_OBJECTS'] = '1'
        for main in main_repos:
            modules = os.path.join(main, '.git', 'modules', name)
            if not os.path.isdir(modules):
                continue
            try:
                lines = run(['git', '--git-dir', modules, 'ls-tree', '-r', '-z', '--full-tree', sha + '^{commit}'],
                            env, None, self.tmp).split(b'\0')
            except Unreadable:
                continue
            want = {}
            for line in lines:
                if line:
                    meta, rel = line.split(b'\t', 1)
                    mode, _, blob = meta.split()
                    want[rel] = (mode.decode(), blob.decode())
            return self.all_in(path, want, os.path.realpath(modules))
        return False

    def all_in(self, path, want, modules):
        """path の下の file と link が、全部 want の同じ路と同じ中身・権か。.git は 1 行の指し札で、指し先が
        本陣のその部品か、写しの中で何も無い路の時だけ (指し先に中身が無いので、失う物が無い)。"""
        top = os.path.realpath(self.path) + os.sep
        def unreadable(_error):
            raise Unreadable('写しの中に読めぬ dir が在る')

        for base, dirs, files in os.walk(path, onerror=unreadable):
            if '.git' in dirs:
                return False
            for n in files + [d for d in dirs if os.path.islink(os.path.join(base, d))]:
                full = os.path.join(base, n)
                st = os.lstat(full)
                if n == '.git':
                    if base != path or not stat.S_ISREG(st.st_mode) or st.st_size > 4096:
                        return False
                    with open(full, 'rb') as f:
                        text = os.fsdecode(f.read())
                    line = text[:-1] if text.endswith('\n') else text
                    if not line.startswith('gitdir: ') or '\n' in line or '\r' in line:
                        return False
                    target = os.path.realpath(os.path.join(base, line[len('gitdir: '):]))
                    if target != modules and (not target.startswith(top) or os.path.lexists(target)):
                        return False
                    continue
                inner = os.path.relpath(full, path)
                if self.secret(os.fsencode(n)) or any(self.cred.search(x) for x in inner.split(os.sep)):
                    return False                           # 資格情報らしい名は開かぬので照らせない
                if stat.S_ISLNK(st.st_mode):
                    mode, body = '120000', os.readlink(os.fsencode(full))
                elif stat.S_ISREG(st.st_mode):
                    with open(full, 'rb') as f:
                        mode, body = ('100755' if st.st_mode & 0o100 else '100644'), f.read()
                else:
                    return False
                if want.get(os.fsencode(inner)) != (
                        mode, hashlib.sha1(b'blob %d\0' % len(body) + body).hexdigest()):
                    return False
        return True

    def blob(self, sha):
        return self.git('cat-file', 'blob', os.fsdecode(sha))

    def entry(self, tree, name):
        """tree の中の name → (mode, 中身)。無ければ None。部品 (gitlink) は Unreadable。"""
        line = self.git('ls-tree', '-z', tree, '--', os.fsdecode(name))
        if not line:
            return None
        mode, kind, sha = line.split(b'\t', 1)[0].split()
        if kind != b'blob':
            raise Unreadable('部品の写しが変わっている')
        return mode.decode(), self.blob(sha)

    def on_disk(self, name):
        """作業木の name → (mode, 中身)。無ければ None。"""
        path = os.path.join(os.fsencode(self.path), name)
        try:
            st = os.lstat(path)
        except OSError:
            return None
        if stat.S_ISLNK(st.st_mode):
            return '120000', os.readlink(path)
        if not stat.S_ISREG(st.st_mode):
            raise Unreadable('file でも link でもない物が在る')
        with open(path, 'rb') as f:
            return ('100755' if st.st_mode & 0o100 else '100644'), f.read()

    def source_like(self, name):
        """git に無視される file が、直しの案に成り得る形か。資格情報らしい名を除いた後で呼ぶ (先頭を読む)。"""
        base = os.path.basename(os.fsdecode(name))
        if base.endswith(SOURCE_EXT) or base in SOURCE_NAMES:
            return True
        path = os.path.join(os.fsencode(self.path), name)
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode):
            return False
        if st.st_mode & 0o111:
            return True
        with open(path, 'rb') as f:
            return f.read(2) == b'#!'

    def verify(self, body, names, before, after, label):
        """一時の repo に元の版を並べて patch を当て、後の版と 1 byte も違わない事を確かめる。写しには書かない。"""
        with tempfile.TemporaryDirectory(dir=self.tmp) as scratch:
            env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
            run(['git', 'init', '-q', scratch], env, None, scratch)
            where = os.fsencode(scratch)
            for name in names:
                got = before(name)
                if got is None:
                    continue
                dest = os.path.join(where, name)
                os.makedirs(os.path.dirname(dest), exist_ok=True)
                if got[0] == '120000':
                    os.symlink(got[1], dest)
                    continue
                with open(dest, 'wb') as f:
                    f.write(got[1])
                os.chmod(dest, 0o755 if got[0] == '100755' else 0o644)
            run(['git', '-c', 'core.autocrlf=false', 'apply', '--binary', '--whitespace=nowarn', '-'], env, body, scratch)
            for name in names:
                want, dest = after(name), os.path.join(where, name)
                if want is None:
                    same = not os.path.lexists(dest)
                elif want[0] == '120000':
                    same = os.path.islink(dest) and os.readlink(dest) == want[1]
                elif os.path.islink(dest) or not os.path.isfile(dest):
                    same = False
                else:
                    with open(dest, 'rb') as f:
                        same = f.read() == want[1] and bool(os.stat(dest).st_mode & 0o100) == (want[0] == '100755')
                if not same:
                    raise Unreadable('patch を当て直すと元と違う (%s)' % label)

    def commits_patch(self, base, tip, label):
        """base..tip の patch (資格情報らしい名は除く) → (中身, 移る blob の sha の集まり)。"""
        links = self.gitlinks(base, tip)
        rows = self.raw('diff', '--raw', '--no-renames', '--abbrev=40', '-z', base, tip)
        if any(r[0] == b'160000' and r[1] not in (b'000000', b'160000') for r in rows):
            raise Unreadable('部品の路が file か link に替わっている (%s)' % label)
        kept = [r for r in rows if not self.hide(r[5]) and r[5] not in links]
        names = [r[5] for r in kept]
        blobs = {r[3] for r in kept}
        if len(names) > FILES_MAX:
            raise Unreadable('変わった file が多すぎる (%s: %d 本)' % (label, len(names)))
        notes = b''.join(links.values())
        if not names:
            return notes, blobs
        body = self.git('diff', *DIFF, base, tip, '--', *[os.fsdecode(n) for n in names])
        if len(body) > EXPORT_MAX:
            raise Unreadable('直しの案が大きい (%s)' % label)
        self.verify(body, names, lambda n: self.entry(base, n), lambda n: self.entry(tip, n), label)
        return notes + body, blobs

    def near_base(self, tip):
        """親の無い commit の比べる元: 本陣と製品の枝かタグから届く tip の刻までの commit のうち、違う路が最も
        少ない物。無ければ空の木。"""
        tops = b''
        for main in self.main_repos:
            try:
                tops += self.git('for-each-ref', '--format=%(objectname)', 'refs/heads', 'refs/remotes', 'refs/tags',
                                 env=dict(self.env, GIT_DIR=os.path.join(main, '.git')))
            except Unreadable:
                continue
        when = self.git('log', '-1', '--format=%ct', tip, '--').decode().strip()
        near = self.git('rev-list', '--ignore-missing', '--max-count=%d' % NEAR_MAX, '--min-age=' + when, '--stdin',
                        data=tops).decode().split()
        return min(near, default=EMPTY_TREE,
                   key=lambda c: len(self.names('diff-tree', '-r', '-z', '--name-only', '--no-renames', c, tip)))

    def new_commits(self, tips, outside):
        """main に無い commit の全部 → [(sha, 1 つ目の親)]。refs と reflog から届く物 (reset や amend で外れた物、
        stash が抱える index と追跡の外の file の commit も)。worktree は自分の HEAD と HEAD の reflog だけ。"""
        start, where = list(tips), ['--all', '--reflog']
        if self.linked:
            where = []
            start += self.git('log', '-g', '--format=%H', 'HEAD', '--', ok=(0, 128)).decode().split()
        else:           # --ignore-missing は読めぬ物を黙って飛ばし、そこだけの直しの案が載らぬ
            self.check_reflogs()
        lines = self.git('rev-list', '--ignore-missing', '--parents', '-n', str(COMMITS_MAX + 1), *where, '--stdin',
                         data=(''.join('%s\n' % t for t in start) + outside).encode()).decode().split('\n')
        rows = [x.split() for x in lines if x]
        if len(rows) > COMMITS_MAX:
            raise Unreadable('main に無い commit が多すぎる')
        return [(r[0], r[1] if len(r) > 1 else EMPTY_TREE) for r in rows]

    def check_reflogs(self):
        """reflog の行か、その指す物が 1 つでも読めなければ Unreadable (この写しが持つ worktree の reflog も)。"""
        def unreadable(error):
            raise error

        tops = [os.path.join(self.gitdir, 'logs')]
        trees = os.path.join(self.gitdir, 'worktrees')
        if os.path.lexists(trees):
            tops += [os.path.join(trees, n, 'logs') for n in os.listdir(trees)]
        shas = set()
        for top in tops:
            if not os.path.lexists(top):
                continue
            for base, _, files in os.walk(top, onerror=unreadable):
                for n in files:
                    with open(os.path.join(base, n), 'rb') as f:
                        for line in f.read().split(b'\n'):
                            found = REFLOG_LINE.match(line)
                            if line and not found:
                                raise Unreadable(BAD_REFLOG)
                            shas.update(s for s in (found.groups() if found else ()) if s.strip(b'0'))
        if not shas:
            return
        got = self.git('cat-file', '--batch-check=%(objecttype)', data=b''.join(s + b'\n' for s in sorted(shas)),
                       env=dict(self.env, GIT_NO_LAZY_FETCH='1'))
        if any(x.endswith(b' missing') for x in got.split(b'\n')):
            raise Unreadable(LOST_REFLOG)

    def reaches(self, commit, main_shas):
        """commit が本陣か製品の ref から届くか。"""
        if not main_shas:
            return False
        data = ('%s\n%s' % (commit, ''.join('^%s\n' % sha for sha in main_shas))).encode()
        return not self.git('rev-list', '--ignore-missing', '-n', '1', '--stdin', data=data).strip()

    def commit_patches(self, main_shas):
        """[(patch の名, 中身)] と commit の message の控え。
        先に枝の先と stash の先を丸ごとの差にし、そこに載らない中身を持つ途中の commit を 1 つずつ足す。"""
        head = self.git('rev-parse', '--verify', '-q', 'HEAD^{commit}').decode().strip()
        tips = [head]
        for line in self.git('for-each-ref', '--format=%(objectname) %(*objectname)').decode().split('\n'):
            cols = line.split()
            if cols:
                tips.append(cols[-1])
        if not self.linked:
            tips += self.git('log', '-g', '--format=%H', 'refs/stash', '--', ok=(0, 128)).decode().split()
        known = set(main_shas)
        tips = [t for t in dict.fromkeys(tips) if t not in known]
        if tips:
            kinds = self.git('cat-file', '--batch-check=%(objecttype)', data=''.join(t + '\n' for t in tips).encode())
            if set(kinds.decode().split('\n')) - {'commit', ''}:
                raise Unreadable('commit でない物か、無い物を指す ref が在る')
        outside = ''.join('^%s\n' % sha for sha in main_shas)
        local = []                                # (tip, 元)
        for tip in tips:
            lines = self.git('rev-list', '--ignore-missing', '--boundary', '-n', str(COMMITS_MAX + 1), '--stdin',
                             data=('%s\n%s' % (tip, outside)).encode()).decode().split('\n')
            new = [x for x in lines if x and not x.startswith('-')]
            if not new:
                continue
            if len(new) > COMMITS_MAX:
                raise Unreadable('main に無い commit が多すぎる')
            edge = [x[1:] for x in lines if x.startswith('-')]
            base = edge[0] if edge else EMPTY_TREE
            # 親の無い丸ごとの 1 commit (本陣の書き出し) は、空の木との差では本数の上限を超える
            if not edge and len(new) == 1 and len(self.names('ls-tree', '-r', '-z', '--name-only', tip)) > FILES_MAX:
                base = self.near_base(tip)
                # 近い commit と比べて「消した」と出た路が作業の木に在り、中身か権か種類が比べる元と違えば (照らせぬ時も)、
                # その中身は移る当てが無いので残す (追うが無視もする file は書き出しの commit に載らぬ)
                for r in self.raw('diff', '--raw', '--no-renames', '--abbrev=40', '-z', base, tip):
                    if r[1] != b'000000':
                        continue
                    try:
                        st = os.lstat(os.path.join(os.fsencode(self.path), r[5]))
                    except (FileNotFoundError, NotADirectoryError):
                        continue
                    if r[0] == b'160000' and stat.S_ISDIR(st.st_mode):
                        continue                           # 部品の印が dir になった物。中の file は別の行に載る
                    if self.secret(r[5]) or self.on_disk(r[5]) != self.entry(base, r[5]):
                        raise Unreadable('比べる元の commit と違う file が、commit に無いまま作業の木に在る')
            local.append((tip, base))
        out, covered = [], set()

        def add(tip, base):
            body, blobs = self.commits_patch(base, tip, tip[:12])
            covered.update(blobs)
            if body:
                out.append(('commit_%s_on_%s.patch' % (tip[:12], base[:12]), body))
            if len(out) > TIPS_MAX:
                raise Unreadable('main に無い枝が多すぎる')

        for tip, base in local:
            add(tip, base)
        new = self.new_commits(tips, outside)
        done = {tip for tip, _ in local}
        for sha, parent in new:
            if sha in done:
                continue
            rows = self.raw('diff', '--raw', '--no-renames', '--abbrev=40', '-z', parent, sha)
            if any(r[3] not in covered and r[1] not in (b'000000', b'160000') and not self.hide(r[5]) for r in rows):
                add(sha, parent)
        log = b''
        if new:
            log = self.git('log', '--no-walk', '--format=commit %H%nparent %P%n%B', '--stdin',
                           data=''.join('%s\n' % sha for sha, _ in new).encode())
        if not self.linked:                       # 注釈付き tag の文 (tag の先の commit とは別に消える)
            for line in self.git('for-each-ref', '--format=%(objecttype) %(objectname)', 'refs/tags').decode().split('\n'):
                kind, _, sha = line.partition(' ')
                if kind == 'tag' and sha not in known:
                    log += b'tag %s\n' % sha.encode() + self.git('cat-file', 'tag', sha)
        return head, out, log

    def work_patch(self, head, parts=(), in_main=False):
        """未コミットの変更 (追跡の外の file を含む) の patch
        → (中身, 載せた名, 移さない file, 依存の dir ごとの数, 名だけ書く消えた file, 名だけ書く試験の出力)。"""
        self.git('read-tree', head)
        self.git('update-index', '-q', '--ignore-submodules', '--refresh', ok=(0, 1))
        self.plain_dirs(parts)
        links = {line.split(b'\t', 1)[1] for line in self.git('ls-files', '-s', '-z').split(b'\0')
                 if line.startswith(b'160000 ')}
        changed = [n for n in self.names('ls-files', '-z', '-m', '-d') if n not in links]
        # 消えただけの file の中身は HEAD に在る。HEAD が本陣か製品に在る時は、名だけを書いて patch と数に入れない
        gone = set(self.names('ls-files', '-z', '-d')) - links if in_main else set()
        changed = [n for n in changed if n not in gone]
        other = self.names('ls-files', '-z', '-o', '--exclude-standard')
        skipped, deps = [], {}
        for n in self.names('ls-files', '-z', '-o', '-i', '--exclude-standard'):
            parts = os.fsdecode(n).rstrip('/').split('/')
            at = next((i for i, p in enumerate(parts[:-1]) if p in DEP_DIRS), None)
            if at is not None:
                key = '/'.join(parts[:at + 1])
                deps[key] = deps.get(key, 0) + 1
            elif n.endswith(b'/'):
                other.append(n)
            elif not self.hide(n):
                (other if self.source_like(n) else skipped).append(n)
        if any(n.endswith(b'/') for n in other):
            raise Unreadable('写しの中に別の写しが在る')
        changed = sorted({n for n in changed if not self.hide(n)})
        # 直しの案の形 (.patch・.diff) は、試験の dir の中でも今までどおり patch に移す
        outputs = {n for n in other if TEST_RUN.match(os.fsdecode(n))
                   and not n.lower().endswith((b'.patch', b'.diff')) and not self.hide(n)}
        other = sorted({n for n in other if n not in outputs and not self.hide(n)})
        gone = {n for n in gone if not self.hide(n)}
        if len(changed) + len(other) > FILES_MAX:
            raise Unreadable('未コミットの file が多すぎる (%d 本)' % (len(changed) + len(other)))
        total = 0
        for n in changed + other:
            try:
                total += os.lstat(os.path.join(os.fsencode(self.path), n)).st_size
            except FileNotFoundError:
                if n in other:
                    raise Unreadable('見ている間に file が消えた')
        if total > EXPORT_MAX:
            raise Unreadable('未コミットの中身が大きい')
        body = b''
        if changed:
            body = self.git('diff', *DIFF, head, '--', *[os.fsdecode(n) for n in changed])
        for n in other:
            body += self.git('diff', '--no-index', *DIFF, '--', '/dev/null', os.fsdecode(n), ok=(0, 1))
        if body:
            self.verify(body, changed + other, lambda n: self.entry(head, n), self.on_disk, '未コミット')
        return body, set(changed + other), skipped, deps, gone, outputs

    def index_patch(self, head, in_work):
        """index にだけ在る中身 (add した後で作業木を戻した・消した物) の patch。無ければ b''。"""
        index = os.path.join(self.gitdir, 'index')
        if not os.path.isfile(index):
            return b''
        copy = os.path.join(self.tmp, 'index.copy')       # 写しの index には書かぬ
        with open(index, 'rb') as src, open(copy, 'wb') as dst:
            dst.write(src.read())
        env = dict(self.env, GIT_INDEX_FILE=copy)
        names, staged = [], {}
        for _, mode, _, sha, state, name in self.raw('diff', '--cached', '--raw', '--no-renames', '--abbrev=40', '-z',
                                                     head, env=env):
            if state.startswith(b'U'):
                raise Unreadable('衝突の途中の写し')
            if mode == b'160000' or not sha.strip(b'0') or self.hide(name):
                continue
            want = (mode.decode(), self.blob(sha))
            if name in in_work and self.on_disk(name) == want:
                continue                                  # 作業木の patch に同じ中身が載る
            names.append(name)
            staged[name] = want
        if not names:
            return b''
        if len(names) > FILES_MAX or sum(len(v[1]) for v in staged.values()) > EXPORT_MAX:
            raise Unreadable('index にだけ在る中身が大きい')
        body = self.git('diff', '--cached', *DIFF, head, '--', *[os.fsdecode(n) for n in names], env=env)
        self.verify(body, names, lambda n: self.entry(head, n), staged.get, 'index')
        return body

    def not_moved(self, skipped, deps, gone=(), outputs=()):
        """移さない物の一覧の中身。無ければ b''。"""
        lines = []
        for kind, names in ((b'file', skipped), (b'deleted', gone), (b'test-output', outputs)):
            for n in sorted(set(names)):
                if any(self.cred.search(p) for p in os.fsdecode(n).split('/')):
                    self.hidden.add(n)
                else:
                    lines.append(kind + b'\t' + n.replace(b'\n', b'?').replace(b'\t', b'?'))
        lines += [b'dir\t%s/\t%d files' % (os.fsencode(k), v) for k, v in sorted(deps.items())]
        if self.hidden:
            lines.append(b'credential-like names\t%d files' % len(self.hidden))
        if not lines:
            return b''
        head = ('# 移さずに写しと一緒に消える物 (file=git に無視され source の形でない物・deleted=作業の木で消えた file (中身は HEAD に在る)・'
                'test-output=試験の出力・dir=依存の dir・資格情報らしい名は数だけ)\n')
        return head.encode() + b''.join(line + b'\n' for line in lines)


def local_fixes(path, main_repos, main_shas, cred, scratch):
    """[(名, 中身)]。名が .patch の物は直しの案、commits.txt は commit の message、not_moved.txt は移さない物の一覧。
    写しの中にだけ在る物が無ければ []。見切れぬ時は Unreadable。
    main_shas = 本陣と製品の repo の ref が指す sha (そこから届く commit は写しの外に在るので数えない)。"""
    with tempfile.TemporaryDirectory(dir=scratch) as tmp:
        repo = Repo(path, tmp, main_repos, cred)
        # reflog にだけ在る commit が対でない pack に在ると、new_commits の --ignore-missing が黙って読み飛ばす。
        # worktree の object は元の repo の物で、写しを外しても残る
        if not repo.linked and unpaired_pack(os.path.join(repo.gitdir, 'objects')):
            raise Unreadable(UNPAIRED)
        # 部品を外した (deinit した) 後の commit は .git/modules にだけ残り、下の見はそこを読まない。
        # 読めぬ時は OSError が出て、呼び元は写しを残す
        modules = os.path.join(repo.gitdir, 'modules')
        if not repo.linked and os.path.lexists(modules) and os.listdir(modules):
            raise Unreadable('.git/modules に部品の git の中身が在る')
        try:
            parts = repo.safe_parts(main_repos)
        except Unreadable:
            parts = set()                  # 照らせない時は 1 つも通さない (下の 2 つの見が今までどおり残す)
        refuse_nested(path, parts)
        head, out, log = repo.commit_patches(main_shas)
        body, in_work, skipped, deps, gone, outputs = repo.work_patch(head, parts, repo.reaches(head, main_shas))
        if body:
            out.append(('uncommitted_on_%s.patch' % head[:12], body))
        body = repo.index_patch(head, in_work)
        if body:
            out.append(('index_on_%s.patch' % head[:12], body))
        if log:
            out.append(('commits.txt', log))
        if sum(len(b) for _, b in out) > EXPORT_MAX:
            raise Unreadable('直しの案が大きい')
        listed = repo.not_moved(skipped, deps, gone, outputs)
        if listed:
            out.append((LIST_NAME, listed))
    return out


# ── 変更が在る worktree の外しの前の照らし ──────────────────────────────────
MIDWAY = ('MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'BISECT_LOG', 'rebase-merge', 'rebase-apply', 'sequencer')


PART_FILLED = '中身の在る部品が在る'
UNREADABLE = 'git status が失敗するか読めぬ'


def worktree_refusal(path, safe_parts=None):
    """git worktree remove が、変更の有無の他の訳で断る形か → (訳か '', 変更か追っていない file が在るか)。
    git の強制の外しは部品の見も飛ばすので、同じ形を先にここで見る。写しには何も書かない。
    safe_parts = 消しても何も失わないと照らした部品の路 (Repo.safe_parts)。渡すのは名指しの一覧に在る写しだけで、
    その時は、index の部品が全部この中に在るか空なら、中身の在る部品を断る訳にせず、status は部品を見ない。"""
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env['GIT_OPTIONAL_LOCKS'] = '0'

    def git(*args, at=path):
        return run(['git', '-C', at, '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false'] + list(args),
                   env, None, at)

    try:
        gitdir = os.fsdecode(git('rev-parse', '--absolute-git-dir').rstrip(b'\n'))
        if os.path.lexists(os.path.join(gitdir, 'locked')):
            return 'lock の付いた worktree', False
        if os.path.lexists(os.path.join(gitdir, 'modules')):
            return '部品の git の dir が在る', False
        for line in git('ls-files', '-s', '-z').split(b'\0'):
            if not line.startswith(b'160000 '):
                continue
            name = os.fsdecode(line.split(b'\t', 1)[1])
            part = os.path.join(path, name)
            if safe_parts is not None:
                if name in safe_parts or not os.path.lexists(part) or (
                        not os.path.islink(part) and os.path.isdir(part) and not os.listdir(part)):
                    continue
                return PART_FILLED, False
            dot = os.path.join(part, '.git')
            if os.path.isfile(dot):
                with open(dot, encoding='utf-8', errors='surrogateescape') as f:
                    dot = os.path.join(part, f.read().split('\n')[0].partition('gitdir: ')[2])
            if os.path.isdir(dot):
                return PART_FILLED, False
        skip = 'none' if safe_parts is None else 'all'
        return '', bool(git('status', '--porcelain', '--untracked-files=normal', '--ignore-submodules=' + skip))
    except (Unreadable, OSError):
        return UNREADABLE, False


def part_refusal(path, main_repos, cred, scratch):
    """名指しの一覧の写しの、部品の形の見 → 訳か ''。lock と部品の git の dir は今までどおり断り、部品は
    本陣の部品への link か記された commit と同じ中身の物だけを通す (部品の中の commit・変更・追っていない
    file は書き出さず、在れば残す)。"""
    with tempfile.TemporaryDirectory(dir=scratch) as tmp:
        safe = Repo(path, tmp, main_repos, cred).safe_parts(main_repos)
    return worktree_refusal(path, safe)[0]


def entry_on_disk(root, name):
    """root の下の name → (mode, sha256 か link の先)。無ければ None。途中の link の先は見ない (git と同じ)。"""
    cur = root
    pieces = name.split(b'/')
    for piece in pieces[:-1]:
        cur = os.path.join(cur, piece)
        if os.path.islink(cur) or not os.path.isdir(cur):
            return None
    full = os.path.join(cur, pieces[-1])
    try:
        st = os.lstat(full)
    except FileNotFoundError:
        return None
    if stat.S_ISLNK(st.st_mode):
        return '120000', os.readlink(full)
    if not stat.S_ISREG(st.st_mode):
        return 'other', b''
    digest = hashlib.sha256()
    with open(full, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            digest.update(block)
    return ('100755' if st.st_mode & 0o100 else '100644'), digest.digest()


def same_as_before(path, main_repos, cred, patches, scratch):
    """git の強制の外しの前の照らし。HEAD を一時の dir に出し、書き出した物 (patches = [(名, 中身)]) を当てて、
    git が守る物 (追っている file と、無視されない追っていない file) が名・中身の sha256・権・link の先まで、
    写しの作業の木と同じかを見る。同じなら ''、1 つでも違うか照らせぬ時は訳。写しには何も書かない。
    資格情報らしい名の file は開かぬので、変わりが在れば照らせぬ (残す)。
    git に無視される file は強制でない外しでも消えるので、扱いは今までどおり (移す物と一覧)。"""
    with tempfile.TemporaryDirectory(dir=scratch) as tmp:
        repo = Repo(path, tmp, main_repos, cred)
        if not repo.linked:
            return 'worktree でない'
        if any(os.path.lexists(os.path.join(repo.gitdir, n)) for n in MIDWAY):
            return 'merge・rebase・bisect などの途中'
        if repo.git('for-each-ref', 'refs/worktree', 'refs/bisect', 'refs/rewritten'):
            return 'この worktree だけの ref が在る'
        index = os.path.join(tmp, 'index.real')            # 写しの index には書かぬ
        with open(os.path.join(repo.gitdir, 'index'), 'rb') as src, open(index, 'wb') as dst:
            dst.write(src.read())
        real = dict(repo.env, GIT_INDEX_FILE=index)
        if repo.git('ls-files', '-u', '-z', env=real):
            return '衝突の途中'
        if any(x[:1] == b'S' or x[:1].islower() for x in repo.git('ls-files', '-v', '-z', env=real).split(b'\0') if x):
            return '変更を見ない印 (assume-unchanged・skip-worktree) の付いた file が在る'

        def zlist(*args, env=real):
            return [x for x in repo.git(*args, env=env).split(b'\0') if x]

        def secret(name):
            return repo.secret(name) or any(cred.search(p) for p in os.fsdecode(name).split('/'))

        head = repo.git('rev-parse', '--verify', '-q', 'HEAD^{commit}').decode().strip()
        headed = dict(repo.env, GIT_INDEX_FILE=os.path.join(tmp, 'index.head'))
        repo.git('read-tree', head, env=headed)
        restored = os.path.join(tmp, 'restored')
        os.makedirs(restored)
        repo.git('checkout-index', '-a', '-f', '--prefix=' + restored + '/', env=headed)
        plain = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        plain['GIT_CEILING_DIRECTORIES'] = tmp              # repo の中でない所として当てる
        for name, body in patches:
            if name.startswith('uncommitted_on_'):
                run(['git', '-c', 'core.autocrlf=false', 'apply', '--binary', '--whitespace=nowarn', '-'],
                    plain, body, restored)
        for name, body in patches:
            if name == LIST_NAME:
                for line in body.split(b'\n'):
                    kind, _, gone = line.partition(b'\t')
                    if kind != b'deleted':
                        continue
                    dest = os.path.join(os.fsencode(restored), gone)
                    if entry_on_disk(os.fsencode(restored), gone) is None:
                        return '消した file の名の一覧が HEAD と合わぬ'
                    os.unlink(dest)                        # 一時の dir の中の書き出し直し

        links = {x.split(b'\t', 1)[1] for x in zlist('ls-files', '-s', '-z') + zlist('ls-tree', '-r', '-z', head)
                 if x.startswith(b'160000 ')}
        names = set(zlist('ls-files', '-z')) | set(zlist('ls-tree', '-r', '-z', '--name-only', head)) \
            | set(zlist('ls-files', '-z', '-o', '--exclude-standard'))
        top = os.fsencode(restored)
        for base, dirs, files in os.walk(top):
            for n in files + [d for d in dirs if os.path.islink(os.path.join(base, d))]:
                names.add(os.path.relpath(os.path.join(base, n), top))
        names = {n for n in names if not any(n == p or n.startswith(p + b'/') for p in links)}
        status = {x[3:] for x in zlist('status', '--porcelain', '-z', '--untracked-files=all', '--no-renames',
                                       '--ignore-submodules=all')}
        differ = 0
        for name in names:
            if secret(name):
                if name in status:
                    return '資格情報らしい名の file に変更が在る (開かぬので照らせぬ)'
                continue
            now = entry_on_disk(os.fsencode(path), name)
            if now != entry_on_disk(top, name) or (now and now[0] == 'other'):
                differ += 1
        if differ:
            return '書き出した物を当てても合わぬ file が %d 本' % differ

        staged = repo.raw('diff', '--cached', '--raw', '--no-renames', '--abbrev=40', '-z', head, env=real)
        if staged:
            again = dict(repo.env, GIT_INDEX_FILE=os.path.join(tmp, 'index.again'))
            repo.git('read-tree', head, env=again)
            for name, body in patches:
                if name.startswith('index_on_'):
                    repo.git('apply', '--cached', '--binary', '--whitespace=nowarn', '-', env=again, data=body)
            got = {}
            for x in zlist('ls-files', '-s', '-z', env=again):
                meta, name = x.split(b'\t', 1)
                got[name] = tuple(meta.split()[:2])
            for _, mode, _, sha, _, name in staged:
                if secret(name):
                    return '資格情報らしい名の file に変更が在る (開かぬので照らせぬ)'
                want = None if mode == b'000000' else (mode, sha)
                if got.get(name) == want:
                    continue
                now = repo.on_disk(name)                    # 作業の木と同じ中身なら、作業の木の patch に載る
                if (want is None and now is None) or (want and now and want == (
                        now[0].encode(), hashlib.sha1(b'blob %d\0' % len(now[1]) + now[1]).hexdigest().encode())):
                    continue
                return 'index にだけ在る中身が書き出しに無い'
    return ''
