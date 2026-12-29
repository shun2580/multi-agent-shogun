"""finished_copies.py の部品: HEAD の無い写し (git rev-parse が HEAD を読めない clone) を、中身を失わずに消せるか判じる。

「commit 0」は HEAD の有無でなく、写し自身の object を全部並べて数えて決める。次の写しは残す (fix.Unreadable):
  object を並べられない・commit か tag が在る・ref か reflog か stash が在る・worktree の親・.git に見知らぬ物が在る・
  中に別の写しが在る・名の分からぬ中身 (index にも作業の file にも無く、本陣にも無い blob) が在る・
  読めない・移す物が多すぎる。借り手の在る写しは work_gc.sh が残す。
作業の file は本陣と製品の repo の ref から届く blob と照らす。無い物は _evidence/ へ写させ (sha256 は呼び元が確かめる)、
index にだけ在る中身も移す。在った物も含め、全部の file の路と sha を一覧 (nohead_files.tsv) に残す。
依存の dir (git に無視される物) は数だけ、試験の出力は名だけ (finished_copies_fix.py と同じ決め)。
資格情報らしい名の file は開かず、移さず、名も書かない (数だけ)。資格情報らしい名の dir の中は、本陣か製品が同じ路で
追っている file と同じ中身の時だけ通し、追っていない路は開かず、違えば写しを残す (移さない)。写しには何も書かない。
"""
import hashlib
import os
import re
import stat
import subprocess
import tempfile
import threading

import finished_copies_fix as fix

WHY = '判じられない: git が中を読めない写し (HEAD が無いか壊れた repo)'   # finished_copies.git_reads の訳
MARK = 'HEAD の無い写し'                # 消してよい行の訳に入る。門はこの字で「初めての形」を見分ける
PASSED = 'nohead_passed'                # logs の下。この形を軍師の合格の一覧で 1 度消した記し
LIST_NAME = 'nohead_files.tsv'
GIT_ENTRIES = {'HEAD', 'config', 'description', 'info', 'hooks', 'objects', 'index', 'refs', 'branches', 'logs'}

_reach_lock = threading.Lock()
_reach = {}
_tracked = {}
SECRET_DIR = '資格情報らしい名の dir の中に、本陣と製品が追う物と違う file が在る'


def git(args, env, data=None, cwd=None):
    return fix.run(['git', '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false'] + args, env, data, cwd)


def clean_env():
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env.update(GIT_OPTIONAL_LOCKS='0', GIT_NO_REPLACE_OBJECTS='1', GIT_NO_LAZY_FETCH='1')
    return env


def reachable(main_repos):
    """本陣と製品の repo の ref から届く object の sha (bytes) の集まり。1 走りに 1 度だけ数える。"""
    key = tuple(main_repos)
    with _reach_lock:
        if key not in _reach:
            have = set()
            for repo in main_repos:
                out = git(['-C', repo, 'rev-list', '--objects', '--all'], clean_env())
                have.update(line.split(b' ', 1)[0] for line in out.split(b'\n') if line)
            _reach[key] = have
        return _reach[key]


def tracked(main_repos):
    """本陣と製品の repo の HEAD が追う {路 (bytes): sha の集まり}。"""
    key = tuple(main_repos)
    with _reach_lock:
        if key not in _tracked:
            got = {}
            for repo in main_repos:
                out = git(['-C', repo, 'ls-tree', '-r', '-z', '--full-tree', 'HEAD'], clean_env())
                for line in out.split(b'\0'):
                    if line:
                        meta, name = line.split(b'\t', 1)
                        got.setdefault(name, set()).add(meta.split()[2])
            _tracked[key] = got
        return _tracked[key]


def unreadable(_error):
    raise fix.Unreadable('写しの中に読めぬ dir が在る')


def check_gitdir(gitdir):
    """.git の中が「object と index だけ」の形か。ref・reflog・stash・worktree・手で置いた物が在れば残す。"""
    if os.path.islink(gitdir) or not os.path.isdir(gitdir):
        raise fix.Unreadable('.git が dir でない')
    for base, dirs, files in os.walk(gitdir, onerror=unreadable):
        rel = os.path.relpath(base, gitdir)
        top = rel.split(os.sep)[0]
        if any(os.path.islink(os.path.join(base, n)) for n in dirs + files):
            raise fix.Unreadable('.git の中に link が在る')
        if rel == '.':
            odd = sorted(set(dirs + files) - GIT_ENTRIES)
            if odd:
                raise fix.Unreadable('.git に見知らぬ物が在る (%s)' % odd[0])
        elif top in ('refs', 'logs', 'branches') and files:
            raise fix.Unreadable('ref か reflog が在る')
        elif top == 'hooks' and any(not n.endswith('.sample') for n in files + dirs):
            raise fix.Unreadable('.git の中に手で置いた hook が在る')
        elif top == 'info' and set(files + dirs) - {'exclude'}:
            raise fix.Unreadable('.git の info に見知らぬ物が在る')
    head = os.path.join(gitdir, 'HEAD')
    if os.path.lexists(head):
        with open(head, 'rb') as f:
            if not re.match(rb'ref: refs/[^\s]+\n?\Z', f.read(4096)):
                raise fix.Unreadable('HEAD が commit を直に指すか壊れている')


def local_objects(objects, env):
    """写し自身の object → {sha: 形}。1 つでも並べられぬ物が在れば Unreadable。"""
    shas = set()
    for name in os.listdir(objects):
        full = os.path.join(objects, name)
        if re.match(r'[0-9a-f]{2}\Z', name):
            # object でない名が混じれば、下の形の見で「読めぬ」になる
            shas.update(os.fsencode(name + n) for n in os.listdir(full))
        elif name == 'pack':
            names = set(os.listdir(full))
            for n in names:
                stem, ext = os.path.splitext(n)
                if n.startswith('tmp_') or ext == '.pack' and stem + '.idx' not in names:
                    raise fix.Unreadable('object を並べられない')
                if ext == '.idx':
                    with open(os.path.join(full, n), 'rb') as f:
                        out = git(['show-index'], env, f.read())
                    shas.update(line.split()[1] for line in out.split(b'\n') if line)
        elif name != 'info':
            raise fix.Unreadable('object を並べられない')
    if fix.unpaired_pack(objects):                # 上の見に無い形: pack の無い idx と multi-pack-index だけ
        raise fix.Unreadable('object を並べられない')
    if not shas:
        return {}
    order = sorted(shas)
    out = git(['cat-file', '--batch-check=%(objecttype)'], env, b''.join(s + b'\n' for s in order)).split(b'\n')[:-1]
    if len(out) != len(order) or set(out) - {b'commit', b'tree', b'blob', b'tag'}:
        raise fix.Unreadable('object を並べられない (形が読めぬ物が在る)')
    return dict(zip(order, out))


def blob_sha(path, st):
    """作業の file か link の、git の blob としての sha。"""
    if stat.S_ISLNK(st.st_mode):
        body = os.readlink(path)
        return hashlib.sha1(b'blob %d\0' % len(body) + body).hexdigest().encode()
    h = hashlib.sha1(b'blob %d\0' % st.st_size)
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest().encode()


def secret(cred, name):
    return bool(cred.search(name)) or name in fix.SECRET_NAMES


def judge(path, main_repos, cred, scratch):
    """(移す作業の file の路の列, patch の列 [(名, 中身)])。消すと失う物が残る・見切れぬ時は fix.Unreadable。"""
    try:
        with tempfile.TemporaryDirectory(dir=scratch) as tmp:
            return _judge(path, main_repos, cred, tmp)
    except OSError as e:
        raise fix.Unreadable('読めぬ (%s)' % type(e).__name__)


def _judge(path, main_repos, cred, tmp):
    gitdir = os.path.join(path, '.git')
    check_gitdir(gitdir)
    fix.refuse_nested(path)                       # 中の別の写し・.git の中の手の file
    have = reachable(main_repos)
    # 写しの git の中は読むだけ: git は空の repo で打ち、写しの object は借りる形で、index は写しを読ませる
    blank = os.path.join(tmp, 'blank')
    env = clean_env()
    git(['init', '-q', blank], env)
    env.update(GIT_DIR=os.path.join(blank, '.git'), GIT_WORK_TREE=path,
               GIT_ALTERNATE_OBJECT_DIRECTORIES=os.path.join(gitdir, 'objects'))
    objects = local_objects(os.path.join(gitdir, 'objects'), env)
    if {b'commit', b'tag'} & set(objects.values()):
        raise fix.Unreadable('commit か tag が在る')

    staged = []                                   # index の行 [(mode, sha, 名)]
    index = os.path.join(gitdir, 'index')
    if os.path.lexists(index):
        copy = os.path.join(tmp, 'index')
        with open(index, 'rb') as src, open(copy, 'wb') as dst:
            dst.write(src.read())
        for line in git(['ls-files', '-s', '-z'], dict(env, GIT_INDEX_FILE=copy), cwd=path).split(b'\0'):
            if not line:
                continue
            meta, name = line.split(b'\t', 1)
            mode, sha, stage = meta.split()
            if stage != b'0':
                raise fix.Unreadable('衝突の途中の写し')
            if mode == b'160000':                 # 部品の dir に物が在れば照らす元が無い
                part = os.path.join(os.fsencode(path), name)
                if os.path.lexists(part) and (os.path.islink(part) or not os.path.isdir(part) or os.listdir(part)):
                    raise fix.Unreadable('写しの中に別の写しが在る')
                continue
            staged.append((mode, sha, name))
    # git に無視される物 (依存の dir の見分けに使う)。空の index で数える
    ignored = set(git(['ls-files', '-z', '-o', '-i', '--exclude-standard'],
                      dict(env, GIT_INDEX_FILE=os.path.join(tmp, 'noindex')), cwd=path).split(b'\0'))

    known = tracked(main_repos)
    root = os.fsencode(path)
    lines, files, deps, hidden, working, total = [], [], {}, set(), {}, 0
    for base, dirs, names in os.walk(root, onerror=unreadable):
        if base == root:
            dirs[:] = [d for d in dirs if d != b'.git']
        dirs.sort()
        for n in sorted(names + [d for d in dirs if os.path.islink(os.path.join(base, d))]):
            full = os.path.join(base, n)
            rel = os.path.relpath(full, root)
            try:
                text = rel.decode('utf-8')
            except UnicodeDecodeError:
                raise fix.Unreadable('名が読めぬ file が在る')
            if re.search(r'[\t\n\r]', text):
                raise fix.Unreadable('名に制御の字が在る file が在る')
            parts = text.split('/')
            at = next((i for i, p in enumerate(parts[:-1]) if p in fix.DEP_DIRS), None)
            if at is not None and rel in ignored:
                key = '/'.join(parts[:at + 1])
                deps[key] = deps.get(key, 0) + 1
                continue
            if secret(cred, parts[-1]):
                hidden.add(rel)
                continue
            guarded = any(cred.search(p) for p in parts[:-1])
            if guarded and rel not in known:
                raise fix.Unreadable(SECRET_DIR)          # 追っていない路は開かない
            st = os.lstat(full)
            if not (stat.S_ISREG(st.st_mode) or stat.S_ISLNK(st.st_mode)):
                raise fix.Unreadable('file でも link でもない物が在る')
            mode = '120000' if stat.S_ISLNK(st.st_mode) else '100755' if st.st_mode & 0o100 else '100644'
            sha = blob_sha(full, st)
            if guarded and sha not in known[rel]:
                raise fix.Unreadable(SECRET_DIR)          # 中身の違う物は移さない
            working[rel] = sha
            row = [mode, sha.decode(), text]
            if sha in have:
                lines.append(['main'] + row)
            elif fix.TEST_RUN.match(text) and not text.lower().endswith(('.patch', '.diff')):
                lines.append(['test-output'] + row)
            elif mode == '120000':                # link の中身は指す先の字。一覧に残せば失わない
                target = os.readlink(full).decode('utf-8', 'backslashreplace')
                if re.search(r'[\t\n\r]', target):
                    raise fix.Unreadable('指す先に制御の字が在る link が在る')
                lines.append(['link'] + row + [target])
            else:
                files.append(os.fsdecode(full))
                total += st.st_size
                lines.append(['moved'] + row)
            if len(files) > fix.FILES_MAX or total > fix.EXPORT_MAX:
                raise fix.Unreadable('本陣に無い file が多すぎるか大きい')

    patches, taken = [], set()
    for mode, sha, name in staged:
        text = name.decode('utf-8', 'replace').replace('\n', '?').replace('\t', '?')
        if secret(cred, text.split('/')[-1]):
            hidden.add(name)
            continue
        if any(cred.search(p) for p in text.split('/')[:-1]) and sha not in known.get(name, ()):
            raise fix.Unreadable(SECRET_DIR)
        row = [mode.decode(), sha.decode(), text]
        if sha in have:
            lines.append(['index-main'] + row)
            continue
        if working.get(name) == sha:
            continue                              # 同じ中身が作業の file の側に載った
        lines.append(['index-moved'] + row)
        if sha not in taken:
            taken.add(sha)
            body = git(['cat-file', 'blob', sha.decode()], env)
            total += len(body)
            patches.append(('blob_%s' % sha.decode(), body))
        if len(files) + len(patches) > fix.FILES_MAX or total > fix.EXPORT_MAX:
            raise fix.Unreadable('index にだけ在る中身が多すぎるか大きい')

    named = {sha for _, sha, _ in staged} | set(working.values())
    loose = [s for s, kind in objects.items() if kind == b'blob' and s not in have and s not in named]
    if loose:
        raise fix.Unreadable('名の分からぬ中身が在る (%d 個)' % len(loose))

    text = ['# HEAD の無い写しの file (main=本陣か製品に在る・moved=_evidence/ へ移した・index-=index の中身・'
            'link=指す先・test-output=名だけ・dir=依存の dir・資格情報らしい名は数だけ)']
    text += ['\t'.join(r) for r in lines]
    text += ['dir\t%s/\t%d files' % (k, v) for k, v in sorted(deps.items())]
    if hidden:
        text.append('credential-like names\t%d files' % len(hidden))
    patches.append((LIST_NAME, ('\n'.join(text) + '\n').encode('utf-8')))
    return files, patches
