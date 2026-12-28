#!/usr/bin/env bash
# export_tree.sh — 使い捨ての木を 1 つ作り、使い回す (cmd_541)
#
# 打ち方: bash scripts/export_tree.sh [--reset] <置き場> <commit か HEAD> [当てる差 ...]
#
#   <置き場> は .work/cmd<番号>_<席>/ だけ (席は ashigaru1〜7 か gunshi)。ほかの路・symlink・.. は断る。
#   本陣の <commit> を .git なしで <置き場>/tree へ書き出し、差を順に当てる。2 度目からは同じ木に重ね、
#   中身の変わった file だけを書く。新しい版で消えた file は、この道具が書いた物だけ除く。
#   控え (tree.manifest) と錠 (tree.lock) は <置き場> の直下、作業の一時の dir は <置き場>/tmp の下。
#   何も変えずに止まる時 (名を出す):
#     - 手で足した file や symlink が在る (__pycache__ と、本陣への上の link は見ない)
#     - この道具が書いた字と違う file が在る (続けるには --reset。書き戻すか、消える版なら消す)
#     - 差が、本陣への link の下へ書こうとする
#     - file にする路に、cache でない物の残る dir が在る。親が dir でない
#     - 差が当たらない・書き出した file が 0
#   書くのも消すのも木の中だけ。親の dir は 1 段ずつ symlink を辿らずに開く。
#   木の中の .export_tree の 1 行に commit と差の sha256 を残す。
#   書き出しに入らぬ物は本陣への link を張る: 直下の .venv と、submodule の dir (bats の部品)。
#   android は本陣の .git/info/attributes の export-ignore の行で外れる。
#   呼び手の GIT_ で始まる環境変数は全部外す (どの repo を書き出すかは ROOT だけで決まる)。
#   走りの中で作る一時の dir は、この道具が自分で消す。切れた走りの残りは次の走りが消す。
#
# 環境変数 (試験の差替口): EXPORT_TREE_ROOT (既定=この script の repo の root)。
# 終了コード: 0=成功・1=失敗 (git か差か書けない路)・2=使い方の誤りか断る路・3=手で足したか書き換えた物が在る
set -u
ROOT="${EXPORT_TREE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
export PYTHONDONTWRITEBYTECODE=1
exec python3 -I - "$ROOT" "$@" <<'PY'
import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

MARK = '.export_tree'
STAGE = 'export_tree.stage.'
STAGE_NAME = re.compile(r'export_tree\.stage\.[a-z0-9_]{8}\Z')   # mkdtemp が付ける形
SEAT_PLACE = re.compile(r'cmd[0-9]+_(ashigaru[1-7]|gunshi)\Z')
DIR_ONLY = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


def stop(code, text):
    print('export_tree: ' + text, file=sys.stderr)
    sys.exit(code)


def names(title, paths):
    shown = sorted(paths)
    text = '\n'.join('  ' + p for p in shown[:20])
    if len(shown) > 20:
        text += '\n  ほか %d 個' % (len(shown) - 20)
    return '%s (%d 個):\n%s' % (title, len(shown), text)


def check_place(root, given):
    if not given or '..' in given.split('/'):
        stop(2, '置き場に .. は使えない: %r' % given)
    path = os.path.abspath(given)
    work = os.path.join(root, '.work')
    if os.path.dirname(path) != work or not SEAT_PLACE.match(os.path.basename(path)):
        stop(2, '置き場は %s/cmd<番号>_<席> だけ: %s' % (work, path))
    for p in (work, path, os.path.join(path, 'tmp'), os.path.join(path, 'tree')):
        if os.path.islink(p):
            stop(2, 'symlink は使えない: %s' % p)
        if os.path.lexists(p) and not os.path.isdir(p):
            stop(2, 'dir でない: %s' % p)
    p = os.path.join(path, 'tree.manifest')
    if os.path.islink(p) or (os.path.lexists(p) and not os.path.isfile(p)):
        stop(2, '控えがふつうの file でない: %s' % p)
    return path


def digest(path):
    """中身と形の 1 つの字。symlink は辿らない。"""
    if os.path.islink(path):
        return 'link:' + os.readlink(path)
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return ('x:' if os.stat(path).st_mode & 0o100 else 'f:') + h.hexdigest()


def borrowed(root, sha):
    """書き出しに入らず、本陣への link で足す物: {相対の路: link の先}。直下の .venv と submodule の dir。"""
    out = subprocess.run(['git', '-C', root, 'ls-tree', '-r', '-z', sha], capture_output=True, text=True)
    if out.returncode:
        stop(1, 'git ls-tree が失敗した: %s' % sha)
    paths = ['.venv'] + [e.split('\t', 1)[1] for e in out.stdout.split('\0') if e.startswith('160000 ')]
    return {p: os.path.join(root, p) for p in paths if os.path.isdir(os.path.join(root, p)) and os.listdir(os.path.join(root, p))}


def walk(top, links_ok):
    """top の下の file と symlink の相対の路。__pycache__・*.pyc・本陣への link (links_ok)・目印は数えない。"""
    out = []
    for d, dirs, files in os.walk(top):
        rel = os.path.relpath(d, top)
        rel = '' if rel == '.' else rel + '/'
        links = [n for n in dirs if os.path.islink(os.path.join(d, n))]
        dirs[:] = [n for n in dirs if n != '__pycache__' and n not in links]
        for n in files + links:
            path = rel + n
            if n.endswith('.pyc') or path == MARK:
                continue
            if path in links_ok and os.path.islink(os.path.join(d, n)) and os.readlink(os.path.join(d, n)) == links_ok[path]:
                continue
            out.append(path)
    return out


def parents(path):
    """'a/b/c' -> ['a', 'a/b']"""
    parts = path.split('/')
    return ['/'.join(parts[:i]) for i in range(1, len(parts))]


def open_parent(top_fd, path, make=False):
    """path の親の dir の fd。1 段ずつ symlink を辿らずに開く (symlink や file なら OSError)。"""
    fd = os.dup(top_fd)
    for name in path.split('/')[:-1]:
        try:
            if make:
                try:
                    os.mkdir(name, dir_fd=fd)
                except FileExistsError:
                    pass
            below = os.open(name, DIR_ONLY, dir_fd=fd)
        finally:
            os.close(fd)
        fd = below
    return fd


def emptiable(top, rel, stale, cache=False):
    """top/rel の dir が、消える file (stale) と cache を除くと空になるか。"""
    with os.scandir(os.path.join(top, rel)) as it:
        for e in it:
            sub = rel + '/' + e.name
            if e.is_dir(follow_symlinks=False):
                if not emptiable(top, sub, stale, cache or e.name == '__pycache__'):
                    return False
            elif not (sub in stale or (e.is_file(follow_symlinks=False) and (cache or e.name.endswith('.pyc')))):
                return False
    return True


def prune(parent_fd, name, cache=False):
    """cache (__pycache__ の中の file と *.pyc) と空の dir を除いて、name の dir を消す。ほかの物が残れば dir も残る。"""
    try:
        fd = os.open(name, DIR_ONLY, dir_fd=parent_fd)
    except OSError:
        return
    try:
        with os.scandir(fd) as it:
            entries = list(it)
        for e in entries:
            if e.is_dir(follow_symlinks=False):
                prune(fd, e.name, cache or e.name == '__pycache__')
            elif e.is_file(follow_symlinks=False) and (cache or e.name.endswith('.pyc')):
                os.unlink(e.name, dir_fd=fd)
    finally:
        os.close(fd)
    try:
        os.rmdir(name, dir_fd=parent_fd)
    except OSError:
        pass


def prune_at(top_fd, rel):
    fd = open_parent(top_fd, rel)
    try:
        prune(fd, rel.split('/')[-1])
    finally:
        os.close(fd)


def blocked(tree, new, links, stale):
    """書けない路。親を上から 1 段ずつ見る。何も書く前に呼ぶ。"""
    bad = []
    for p in list(new) + list(links) + [MARK]:
        for q in parents(p):
            full = os.path.join(tree, q)
            if not os.path.lexists(full):
                break
            if os.path.islink(full) or not os.path.isdir(full):
                if q not in stale:          # 消える物なら、書く時には無い
                    bad.append(q)
                break
        else:
            full = os.path.join(tree, p)
            if os.path.isdir(full) and not os.path.islink(full):
                if p == MARK or not emptiable(tree, p, stale):
                    bad.append(p)
    return bad


def write_file(path, text, stage):
    """stage の中に新しく作ってから置き換える。先が symlink でも辿らない。"""
    new = os.path.join(stage, 'write')
    with open(new, 'x', encoding='utf-8') as f:
        f.write(text)
    os.replace(new, path)


def build(root, sha, patches, stage):
    """stage に書き出して差を当てる。木にはまだ触れない。"""
    tar = os.path.join(stage, 'tar')
    top = os.path.join(stage, 'tree')
    os.mkdir(top)
    with open(tar, 'wb') as f:
        if subprocess.run(['git', '-C', root, 'archive', '--format=tar', sha], stdout=f).returncode:
            stop(1, 'git archive が失敗した: %s' % sha)
    if subprocess.run(['tar', '-xf', tar, '-C', top]).returncode:
        stop(1, '書き出しを展げられない')
    # .git の無い dir で git apply を使う。上の段の repo を見つけさせない (見つけると差が黙って飛ぶ)
    env = dict(os.environ, GIT_CEILING_DIRECTORIES=stage)
    for name, data in patches:
        r = subprocess.run(['git', 'apply', '--whitespace=nowarn', '-'], input=data, cwd=top, env=env,
                           capture_output=True)
        if r.returncode:
            stop(1, '差が当たらない: %s\n%s' % (name, r.stderr.decode('utf-8', 'replace').strip()))
    return top


def main(argv):
    for k in [k for k in os.environ if k.startswith('GIT_')]:
        del os.environ[k]
    root = os.path.realpath(argv[0])
    args = [a for a in argv[1:] if a != '--reset']
    reset = len(args) != len(argv[1:])
    if len(args) < 2:
        stop(2, '打ち方: export_tree.sh [--reset] <置き場> <commit か HEAD> [当てる差 ...]')
    place = check_place(root, args[0])
    rev = args[1]
    r = subprocess.run(['git', '-C', root, 'rev-parse', '--verify', '--quiet', '--end-of-options', rev + '^{commit}'],
                       capture_output=True, text=True)
    if r.returncode:
        stop(2, 'commit が無い: %s' % rev)
    sha = r.stdout.strip()
    patches = []
    for p in args[2:]:
        try:
            with open(p, 'rb') as f:
                patches.append((p, f.read()))
        except OSError as e:
            stop(2, '差を読めない: %s (%s)' % (p, e.strerror))

    tmp = os.path.join(place, 'tmp')
    tree = os.path.join(place, 'tree')
    manifest = os.path.join(place, 'tree.manifest')
    os.makedirs(tmp, exist_ok=True)
    try:
        lock = os.open(os.path.join(place, 'tree.lock'), os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o644)
    except OSError as e:
        stop(2, '錠の file を開けない: %s (%s)' % (os.path.join(place, 'tree.lock'), e.strerror))
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        stop(1, '同じ置き場で別の走りが動いている')

    # 切れた走りの残り。錠を持っているので、この置き場で今動いている走りの物ではない
    with os.scandir(tmp) as it:
        for e in list(it):
            if STAGE_NAME.match(e.name) and e.is_dir(follow_symlinks=False):
                shutil.rmtree(e.path, ignore_errors=True)

    # 控えが無いか読めなければ空と見る。下の「手で足した物」の守りで、今の版と字の違う file が在れば止まる
    try:
        with open(manifest, encoding='utf-8') as f:
            old = json.load(f)
    except (OSError, ValueError):
        old = {}
    links = borrowed(root, sha)
    have = walk(tree, links) if os.path.isdir(tree) else []

    stage = tempfile.mkdtemp(prefix=STAGE, dir=tmp)
    try:
        top = build(root, sha, patches, stage)
        new = {p: digest(os.path.join(top, p)) for p in walk(top, links)}
        if not new:
            stop(1, '書き出した file が 0: %s' % sha)
        reserved = list(links) + [MARK]
        under = [p for p in new if p in links or any(p.startswith(x + '/') for x in reserved)]
        if under:
            stop(1, names('本陣への link の路か目印の下へは書けない。何も変えずに止まる', under))

        now = {p: digest(os.path.join(tree, p)) for p in have}
        added = [p for p in now if p not in old and new.get(p) != now[p]]
        if added:
            stop(3, names('手で足した物が在る。何も変えずに止まる。外へ移すか名を変えてから打ち直す', added))
        stale = {p for p in now if p not in new}
        edited = [p for p in now if p in old and now[p] not in old[p] and new.get(p) != now[p]]
        if edited and not reset:
            stop(3, names('この道具が書いた字と違う file が在る。何も変えずに止まる。要る物は外へ写し、'
                          '書き戻すか消してよければ --reset を足して打ち直す', edited))
        if os.path.isdir(tree):
            bad = blocked(tree, new, links, stale)
            if bad:
                stop(1, names('書けない路が在る。何も変えずに止まる。外へ移してから打ち直す', bad))

        # 途中で切れても次の走りが止まらぬよう、書く前に「前と後の両方」を控える
        both = {p: list(v) for p, v in old.items()}
        for p, v in new.items():
            if v not in both.setdefault(p, []):
                both[p].append(v)
        write_file(manifest, json.dumps(both), stage)

        os.makedirs(tree, exist_ok=True)
        written = 0
        try:
            top_fd = os.open(tree, DIR_ONLY)
            needed = {q for p in list(new) + list(links) for q in parents(p)}
            for p in sorted(stale):
                fd = open_parent(top_fd, p)
                os.unlink(p.split('/')[-1], dir_fd=fd)
                os.close(fd)
            for d in sorted({q for p in stale for q in parents(p)} - needed, key=lambda q: -q.count('/')):
                if os.path.isdir(os.path.join(tree, d)):
                    prune_at(top_fd, d)
            for p, v in sorted(new.items()):
                if now.get(p) == v:
                    continue
                fd = open_parent(top_fd, p, make=True)
                name = p.split('/')[-1]
                prune(fd, name)    # dir が file に替わる版: 残りは cache だけと上で確かめた
                os.replace(os.path.join(top, p), name, dst_dir_fd=fd)   # 名そのものを差し替える
                os.close(fd)
                written += 1
            write_file(manifest, json.dumps({p: [v] for p, v in new.items()}), stage)
            for p, target in sorted(links.items()):
                fd = open_parent(top_fd, p, make=True)
                name = p.split('/')[-1]
                prune(fd, name)
                try:
                    os.symlink(target, name, dir_fd=fd)
                except FileExistsError:
                    pass
                os.close(fd)
            line = 'commit=%s patches=%s\n' % (sha, ','.join(hashlib.sha256(d).hexdigest() for _, d in patches) or '-')
            write_file(os.path.join(tree, MARK), line, stage)
        except OSError as e:
            stop(1, '書く途中で失敗した: %s (%s)。直してから打ち直す' % (e.filename, e.strerror))
    finally:
        shutil.rmtree(stage, ignore_errors=True)   # この走りで作った一時の dir だけ
    if edited:
        print(names('--reset: 次の file の手の書き換えを捨てた', edited), file=sys.stderr)
    print('%s\n%sfiles=%d written=%d removed=%d' % (tree, line, len(new), written, len(stale)))


main(sys.argv[1:])
PY
