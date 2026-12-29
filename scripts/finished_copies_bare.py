"""finished_copies.py の部品: bare の写しの「最小の形」。書き出さずに消してよい bare を判じる (cmd_541)。

形は 2 つ。どちらかを満たす物だけ (欠けるか読めなければ fix.Unreadable = 写しは残す):
  固有の物が無い: commit が 1 つ以上在り、全部の object が本陣か登録の製品の ref と HEAD から届く。
  試験が作った使い捨て: 作業の tmp/ の下・名が _store.git か commits.git・commit の author と committer (tag は tagger) が全部試験の形
  (TLD が .invalid .test .example か、example.com .net .org)・blob の大きさの計が 64KB 以下・commit が 0 なら object も 0・
  git が全部読める (object の一覧・commit と tag の読み・fsck)・
  stash は、その commit も上の形を通る時だけ在ってよい。
どちらの形も: 手の hook・worktree の親・借り (alternates)・link・見知らぬ物・対でない pack (git が中を並べない) が無い。
作業の終わりと点検・行き先・24 時間・使用中・借りる写し・残す印は、呼び元と work_gc.sh が見る。写しには何も書かない。
blob の中身はこの script は読まない (大きさは頭で分かる。fsck は中で読むが、何も受け取らない)。
"""
import functools
import os
import re

import finished_copies_fix as fix
import outcomes

WHY = '判じられない: git が中を読めない写し (bare)'   # finished_copies.git_reads の訳
MARK = 'bare の最小の形'                # 消してよい行の訳に入る。門はこの字で「初めての形」を見分ける
PASSED = 'bare_passed'                  # logs の下。この形を軍師の合格の一覧で 1 度消した記し
FORM = 'bare'                           # 合格の記しの form: の行に要る字
NAMES = ('_store.git', 'commits.git')
BLOB_MAX = 64 * 1024
ENTRIES = {'HEAD', 'config', 'description', 'hooks', 'info', 'objects', 'refs', 'packed-refs', 'packed-refs.lock',
           'shallow', 'logs', 'branches'}
TEST_DOMAIN = re.compile(rb'(?:(?:^|\.)(?:invalid|test|example)|(?:^|\.)example\.(?:com|net|org))\Z')
PERSON = re.compile(rb'(author|committer|tagger) [^<>\n]*<([^<>\n]*)> -?[0-9]+ [+-][0-9]{4}\Z')


def candidate(_rel):
    """どの bare も judge に回す (finished_copies.py の呼ぶ口)。"""
    return True


def named(path):
    """試験の使い捨ての置き方か: 置き場の下の tmp/ の下に在り、名が当たる。"""
    rel = os.path.relpath(path, os.path.join(outcomes.ROOT, '.work'))
    parts = rel.split('/')
    return parts[-1] in NAMES and 'tmp' in parts[1:-1]


def unreadable(_error):
    raise fix.Unreadable('写しの中に読めぬ dir が在る')


def check_layout(path):
    """git が自分で作る形の物だけが在るか。hook・reflog・worktree・借り・link・手で置いた物が在れば残す。"""
    for base, dirs, files in os.walk(path, onerror=unreadable):
        rel = os.path.relpath(base, path)
        parts = [] if rel == '.' else rel.split(os.sep)
        if any(os.path.islink(os.path.join(base, n)) for n in dirs + files):
            raise fix.Unreadable('中に link が在る')
        if not parts:
            if 'worktrees' in dirs + files:
                raise fix.Unreadable('worktree の親')
            odd = sorted(set(dirs + files) - ENTRIES)
            if odd:
                raise fix.Unreadable('見知らぬ物が在る (%s)' % odd[0])
        elif parts[0] == 'hooks':
            if dirs or any(not n.endswith('.sample') for n in files):
                raise fix.Unreadable('手で置いた hook が在る')
        elif parts[0] == 'info':
            if dirs or set(files) - {'exclude', 'refs'}:
                raise fix.Unreadable('info に見知らぬ物が在る')
        elif parts[0] in ('logs', 'branches'):
            if files:
                raise fix.Unreadable('reflog が在る')
        elif parts[0] == 'objects':
            check_objects_dir(parts[1:], dirs, files)


def check_objects_dir(parts, dirs, files):
    if not parts:
        if files or any(not re.match(r'(?:[0-9a-f]{2}|pack|info)\Z', d) for d in dirs):
            raise fix.Unreadable('objects に見知らぬ物が在る')
        return
    if dirs or len(parts) != 1:
        raise fix.Unreadable('objects に見知らぬ物が在る')
    if parts[0] == 'info':
        if {'alternates', 'http-alternates'} & set(files):
            raise fix.Unreadable('中身をほかから借りている')
        shape = r'(?:packs|commit-graph)\Z'
    elif parts[0] == 'pack':
        shape = r'(?:pack-[0-9a-f]+\.(?:pack|idx|rev|bitmap|mtimes)|multi-pack-index)\Z'
    else:
        shape = r'(?:[0-9a-f]{38}|[0-9a-f]{62})\Z'
    if any(not re.match(shape, n) for n in files):
        raise fix.Unreadable('objects に見知らぬ物が在る')


def check_people(body, count):
    """cat-file --batch の出力の commit と tag の、書いた人の行が全部試験の形か。"""
    at, seen = 0, 0
    while at < len(body):
        end = body.index(b'\n', at)
        head = body[at:end].split()
        if len(head) != 3 or head[1] not in (b'commit', b'tag'):
            raise fix.Unreadable('commit か tag が読めぬ')
        size = int(head[2])
        obj = body[end + 1:end + 1 + size]
        at, seen = end + size + 2, seen + 1
        want = [b'author', b'committer'] if head[1] == b'commit' else [b'tagger']
        got = []
        for line in obj.split(b'\n\n', 1)[0].split(b'\n'):
            if not line.startswith((b'author ', b'committer ', b'tagger ')):
                continue
            m = PERSON.match(line)
            if not m:
                raise fix.Unreadable('作者の行が読めぬ')
            local, at_sign, domain = m.group(2).rpartition(b'@')
            if not (local and at_sign and TEST_DOMAIN.search(domain.lower())):
                raise fix.Unreadable('試験の形でない作者が在る')
            got.append(m.group(1))
        if got != want:
            raise fix.Unreadable('作者の行が読めぬ')
    if seen != count:
        raise fix.Unreadable('commit か tag が読めぬ')


@functools.lru_cache(maxsize=None)
def main_objects():
    """本陣と登録の製品の ref と HEAD から届く object の名の集まり。読めぬ repo の分は入らない (残す側)。"""
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env.update(GIT_OPTIONAL_LOCKS='0', GIT_NO_REPLACE_OBJECTS='1', GIT_NO_LAZY_FETCH='1')
    got = set()
    for repo in set(outcomes.repo_paths().values()):
        try:
            got.update(fix.run(['git', '-C', repo, 'rev-list', '--objects', '--no-object-names', '--single-worktree',
                                '--all', 'HEAD'], env, None, repo).split())
        except fix.Unreadable:
            continue
    return got


def judge(path):
    """固有の物が無ければ None。試験の使い捨てなら (commit の数, blob の大きさの計)。
    どちらでもないか読めなければ fix.Unreadable。"""
    try:
        return _judge(path)
    except (OSError, ValueError) as e:
        raise fix.Unreadable('読めぬ (%s)' % type(e).__name__)


def _judge(path):
    check_layout(path)
    if fix.unpaired_pack(os.path.join(path, 'objects')):
        raise fix.Unreadable(fix.UNPAIRED)
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env.update(GIT_OPTIONAL_LOCKS='0', GIT_NO_REPLACE_OBJECTS='1', GIT_NO_LAZY_FETCH='1', GIT_DIR=path)

    def git(args, data=None):
        return fix.run(['git', '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false'] + args, env, data, path)

    out = git(['cat-file', '--batch-all-objects', '--batch-check=%(objecttype) %(objectname) %(objectsize)'])
    rows = [line.split() for line in out.split(b'\n') if line]
    if any(len(r) != 3 or r[0] not in (b'commit', b'tree', b'blob', b'tag') for r in rows):
        raise fix.Unreadable('object の一覧が読めぬ')
    blobs = sum(int(r[2]) for r in rows if r[0] == b'blob')
    commits = sum(r[0] == b'commit' for r in rows)
    fsck = ['fsck', '--full', '--no-dangling', '--no-progress']      # ref の指す先と object の中身まで
    if commits and {r[1] for r in rows} <= main_objects():
        git(fsck)
        return None
    if not named(path):
        raise fix.Unreadable('本陣と製品に無い物が在る')
    if blobs > BLOB_MAX:
        raise fix.Unreadable('中身が 64KB を超える')
    if not commits and rows:
        raise fix.Unreadable('commit が無いのに object が在る')
    meta = [r[1] for r in rows if r[0] in (b'commit', b'tag')]
    if meta:
        check_people(git(['cat-file', '--batch'], b''.join(s + b'\n' for s in meta)), len(meta))
    git(fsck)
    return commits, blobs
