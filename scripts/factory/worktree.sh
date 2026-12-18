#!/usr/bin/env bash
# worktree.sh — 契約ごとの作業場所(git worktree)とブランチを作り・片付ける(将軍ファクトリー cmd_333 subtask_333b)
#
# 使い方:
#   worktree.sh create <project_id> <issue番号> <短い名>
#   worktree.sh remove <project_id> <issue番号> [--merged-pr-head <40字の sha>]
#   worktree.sh retire <project_id> <issue番号>
#
# 作業場所: <worktree の根>/<repo>/ctr-<issue番号>   (既定の根 /home/nishikawa/worktrees。<repo> は登録簿の path の末尾の名)
# ブランチ: ctr-<issue番号>-<短い名>                 (default_branch の手元の先頭から切る)
#
# create:
#   - 登録簿(config/projects.yaml)の project_id を引き、factory: true・path・default_branch が揃うことを確かめる。
#     登録簿に無い・factory が true でない・path/default_branch が無い project は、理由を標準エラーに出して止める
#     (設計書「登録簿にない製品の契約は、割り振りの段階でエラーにして止める」)
#   - issue番号は正の整数、短い名は小文字・数字・ハイフン(先頭は英数・最大 40 字)。それ以外(空白・/・..・大文字など)は止める
#   - 作業場所が既にある・ブランチ ctr-<issue番号>-* が既にある(別の名でも)なら止める
#   - fetch はせぬ(GitHub へ繋がぬ。手元の default_branch から切る)
#   - 登録簿の remote が https://github.com/<owner>/<repo>.git で、repo に origin がある時は、その worktree だけに
#     push の設定を入れる(push 先=登録簿の remote・credential helper は git-credential-shogun-factory だけ)。
#     repo の設定に足すのは extensions.worktreeConfig=true の 1 つだけで、元の作業場所の push 先・helper は変わらぬ。
#     条件に当たらぬ時は入れずに理由を標準エラーへ出す(その worktree からの push は hook が通さぬ)。
#     入れた後の push 先が登録簿の remote 1 つにならぬ時は止める(worktree とブランチは残る。remove で片付ける)
#   - 成功したら作った worktree の絶対パスを標準出力に 1 行だけ出す
#
# remove:
#   - 作業場所が登録された worktree であり、そのブランチが ctr-<issue番号>-* であることを確かめる
#   - 未 commit の変更(追跡外のファイルを含む)があれば --force を使わず止める。何も消えぬ
#   - worktree は git worktree remove(--force なし)で外す。rm -rf では消さぬ
#   - ブランチは default_branch に入っておる時だけ git branch -d で消す。未マージなら残す(-D は使わぬ。次の口の時だけ除く)
#   - 口 --merged-pr-head <sha>(cmd_481): 呼び手(scripts/factory/worktree-gc)が『その枝の PR は GitHub で MERGED で、
#     headRefOid が <sha>』と読んだ時だけ付ける。squash マージでは枝の先頭が default_branch の祖先にならず -d が断るゆえ、
#     次の 2 つが両方揃う時に限り、worktree を外した後に git branch -D で枝を消す:
#       (a) <sha> が 40 字の 16 進で、外す前の worktree の HEAD と一致する
#       (b) 外す前の枝の先頭(refs/heads/<枝>)も <sha> と一致する
#     揃わねば -D は使わず、口が無い時と同じ道(祖先なら -d・そうでなければ枝を残す)。--force は付けぬ・rm -rf は使わぬ。
#     未 commit の変更があれば、口があっても今までどおり何も消さずに止まる。口は呼び手の申告を信じる(境界ではなく、
#     MERGED の読みは呼び手の責め)。口の値の形が不正なら何もせず使い方の誤り(終了 2)
#
# retire(同じ issue の未マージの古い ctr の枝を、消さずに退かす。契約を作り直す時、古い枝が create を塞ぐ穴を塞ぐ):
#   - ブランチ ctr-<issue番号>-* を、`archive-<元の名>` へ git branch -m で改名するだけ。枝は消さぬ(-d・-D は使わぬ)。
#     改名の先は archive- で始まり ctr- で始まらぬ。push の許し(案Q)は `ctr-<N>-<名>` の形だけゆえ、退かした枝は通らぬ
#   - 手元の ref の改名に留まる。GitHub の枝・remote には何もせぬ(fetch・push・ls-remote をせぬ。手元の ref だけで判じる)
#   - 次のどれかなら何も改名せず非 0 で止める(複数の枝があれば、全部を確かめてから 1 本も動かさず止める):
#       * 枝が無い
#       * 枝がどこかの worktree(殿の作業木=製品の本体の checkout を含む)で checkout されておる
#       * 枝が default_branch に入っておる(マージ済み。remove の道で片付く)・入っておるか判じられぬ
#       * 改名の先の名が既にある(上書きせぬ)・名が枝の名として不正
#   - 成功したら『何をどこへ改名したか』を 1 行ずつ標準出力に出す
#   - 作業場所(worktree)・殿の作業木の HEAD・未 commit の file には触れぬ
#
# 差し替え(試験用。既定は本番の値。呼び手が変えられる=境界ではなく、試験のための手):
#   SHOGUN_FACTORY_REGISTRY       登録簿の路。未設定なら <陣の根>/config/projects.yaml
#   SHOGUN_FACTORY_WORKTREE_ROOT  worktree の根。未設定なら /home/nishikawa/worktrees
#
# 終了コード: 0=成功 / 1=止めた(理由は標準エラーの 'worktree.sh: ERROR: …') / 2=使い方の誤り
#             / 3=remove で worktree は外したがブランチを git が消さなかった(残っておる。理由を出す)
set -u
# [a-z] が地域の並びで大文字に及ばぬように
export LC_ALL=C

# 呼び手の環境から git の対象を乗っ取られぬように
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_NAMESPACE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHOGUN_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REGISTRY="${SHOGUN_FACTORY_REGISTRY:-$SHOGUN_ROOT/config/projects.yaml}"
WORKTREE_ROOT="${SHOGUN_FACTORY_WORKTREE_ROOT:-/home/nishikawa/worktrees}"

die() { echo "worktree.sh: ERROR: $*" >&2; exit 1; }
usage() {
    echo "Usage: worktree.sh create <project_id> <issue番号> <短い名>" >&2
    echo "       worktree.sh remove <project_id> <issue番号> [--merged-pr-head <40字の sha>]" >&2
    echo "       worktree.sh retire <project_id> <issue番号>" >&2
    exit 2
}

# ── 登録簿から project の path・default_branch・factory・remote を引く ─────────
# 成功: 大域変数 PROJ_PATH / DEFAULT_BRANCH / REMOTE(無ければ空)を設定。失敗: die。
lookup_project() {
    local pid="$1" out rc
    [ -f "$REGISTRY" ] || die "registry not found: $REGISTRY"
    out="$(python3 - "$REGISTRY" "$pid" <<'PY'
import sys
import yaml

path, pid = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding="utf-8") as f:
        doc = yaml.safe_load(f)
except Exception as e:
    print("cannot read registry: %s" % str(e).replace("\n", " "), file=sys.stderr)
    sys.exit(2)
projects = (doc or {}).get("projects") if isinstance(doc, dict) else None
if not isinstance(projects, list):
    print("registry has no 'projects' list", file=sys.stderr)
    sys.exit(2)
hit = [p for p in projects if isinstance(p, dict) and str(p.get("id")) == pid]
if not hit:
    print("project '%s' is not in the registry; the factory handles registered projects only" % pid, file=sys.stderr)
    sys.exit(3)
p = hit[0]
if p.get("factory") is not True:
    print("project '%s' is not a factory project (factory: true is required in the registry)" % pid, file=sys.stderr)
    sys.exit(3)
for key in ("path", "default_branch"):
    v = p.get(key)
    if not isinstance(v, str) or not v.strip():
        print("project '%s' has no '%s' in the registry" % (pid, key), file=sys.stderr)
        sys.exit(3)
print(p["path"].strip())
print(p["default_branch"].strip())
remote = p.get("remote")
print(remote.strip() if isinstance(remote, str) else "")
PY
    )"
    rc=$?
    # python の標準エラーは既に端末へ出ておる。ここでは止めるだけ。
    [ "$rc" -eq 0 ] || die "cannot use project '$pid' (see above)"
    PROJ_PATH="$(printf '%s\n' "$out" | sed -n '1p')"
    DEFAULT_BRANCH="$(printf '%s\n' "$out" | sed -n '2p')"
    REMOTE="$(printf '%s\n' "$out" | sed -n '3p')"
    [ -n "$PROJ_PATH" ] && [ -n "$DEFAULT_BRANCH" ] || die "registry returned an empty path/default_branch for '$pid'"
    case "$PROJ_PATH" in
        /*) ;;
        *) die "registry path for '$pid' must be absolute: $PROJ_PATH" ;;
    esac
    [ -d "$PROJ_PATH" ] || die "registry path for '$pid' does not exist: $PROJ_PATH"
    git -C "$PROJ_PATH" rev-parse --git-dir >/dev/null 2>&1 || die "registry path for '$pid' is not a git repository: $PROJ_PATH"
    case "$DEFAULT_BRANCH" in
        -*|*" "*|*..*) die "invalid default_branch for '$pid': $DEFAULT_BRANCH" ;;
    esac
}

validate_project_id() {
    case "$1" in
        ""|*[!A-Za-z0-9._-]*|-*|.*) die "invalid project_id: '$1' (letters, digits, '.', '_', '-' only; not starting with '-' or '.')" ;;
    esac
    case "$1" in *..*) die "invalid project_id: '$1' (contains '..')" ;; esac
}

validate_issue() {
    case "$1" in
        ""|*[!0-9]*|0*) die "invalid issue number: '$1' (a positive integer without leading zeros is required)" ;;
    esac
    [ "${#1}" -le 9 ] || die "invalid issue number: '$1' (too long)"
}

validate_name() {
    local n="$1"
    [ -n "$n" ] || die "invalid short name: empty"
    [ "${#n}" -le 40 ] || die "invalid short name: '$n' is longer than 40 characters"
    case "$n" in
        [a-z0-9]) return 0 ;;
        [a-z0-9]*[!a-z0-9-]*|[!a-z0-9]*) die "invalid short name: '$n' (lowercase letters, digits and '-' only; must start with a letter or digit)" ;;
    esac
}

# ── worktree だけの push の設定(App の身元で登録簿の HTTPS へ) ───────────────────
# git-credential-shogun-factory の冒頭の『worktree ごとの設定の雛形』に、push 先(remote.origin.pushurl)を足した物。
# pushurl も credential.helper と同じく、空値で前の並びを消してから登録簿の remote だけを足す。repo の共通の設定が
# pushurl を持っていても、その worktree の push 先は 1 つになる(空値で並びが消えぬ git では、下の確かめが止める)。
# repo の共通の設定に書くのは extensions.worktreeConfig=true だけ。ほかはすべて --worktree(その worktree の
# config.worktree)に書く。元の作業場所の remote・helper と、利用者の global の設定は変えぬ。
# 戻り値: 0=入れた、または対象でない(理由を標準エラーへ) / 1=入れ切れなかった
configure_worktree_credentials() {
    local worktree="$1" repo helper urls
    repo="$(basename "$PROJ_PATH")"
    helper="$SCRIPT_DIR/git-credential-shogun-factory"

    if ! { [[ "$REMOTE" =~ ^https://github\.com/[A-Za-z0-9_.-]+/([A-Za-z0-9_.-]+)\.git$ ]] \
           && [ "${BASH_REMATCH[1]}" = "$repo" ]; }; then
        echo "worktree.sh: push settings not applied: the registry has no https://github.com/<owner>/$repo.git remote" >&2
        return 0
    fi
    if ! git -C "$PROJ_PATH" config --local --get remote.origin.url >/dev/null; then
        echo "worktree.sh: push settings not applied: $PROJ_PATH has no remote 'origin'" >&2
        return 0
    fi
    # extensions.worktreeConfig を入れると、共通の設定の core.worktree・core.bare=true は移し替えが要る(git-worktree(1))
    if [ "$(git -C "$PROJ_PATH" config --local --type=bool --get extensions.worktreeConfig)" != "true" ]; then
        if git -C "$PROJ_PATH" config --local --get core.worktree >/dev/null \
           || [ "$(git -C "$PROJ_PATH" config --local --type=bool --get core.bare)" = "true" ]; then
            echo "worktree.sh: cannot enable extensions.worktreeConfig: $PROJ_PATH sets core.worktree or core.bare=true" >&2
            return 1
        fi
        git -C "$worktree" config extensions.worktreeConfig true || return 1
    fi

    # helper の並びは、空値で消してから自分だけを足す(順が要る)
    git -C "$worktree" config --worktree --add credential.helper '' || return 1
    git -C "$worktree" config --worktree --add credential.helper "$helper" || return 1
    git -C "$worktree" config --worktree credential.useHttpPath true || return 1
    git -C "$worktree" config --worktree core.askPass '' || return 1
    # push 先の並びも同じ(repo の側の pushurl は空値で消える。repo の側の設定は書き換えぬ)
    git -C "$worktree" config --worktree --add remote.origin.pushurl '' || return 1
    git -C "$worktree" config --worktree --add remote.origin.pushurl "$REMOTE" || return 1

    urls="$(git -C "$worktree" remote get-url --push --all origin)" || return 1
    if [ "$urls" != "$REMOTE" ]; then
        echo "worktree.sh: the effective push URL(s) of origin are not exactly the registry remote $REMOTE" >&2
        return 1
    fi
    return 0
}

do_create() {
    local pid="$1" issue="$2" name="$3" repo wt branch existing
    validate_project_id "$pid"
    validate_issue "$issue"
    validate_name "$name"
    lookup_project "$pid"

    repo="$(basename "$PROJ_PATH")"
    wt="$WORKTREE_ROOT/$repo/ctr-$issue"
    branch="ctr-$issue-$name"

    git -C "$PROJ_PATH" rev-parse --verify --quiet "refs/heads/$DEFAULT_BRANCH" >/dev/null \
        || die "default branch '$DEFAULT_BRANCH' does not exist locally in $PROJ_PATH (this script does not fetch)"
    [ ! -e "$wt" ] || die "worktree path already exists: $wt"
    existing="$(git -C "$PROJ_PATH" for-each-ref --format='%(refname:short)' "refs/heads/ctr-$issue-*" | head -n 3 | tr '\n' ' ')"
    [ -z "$existing" ] || die "branch(es) for issue $issue already exist: $existing(finish or remove them first)"
    git -C "$PROJ_PATH" check-ref-format --branch "$branch" >/dev/null 2>&1 || die "invalid branch name: $branch"

    mkdir -p "$WORKTREE_ROOT/$repo" || die "cannot create $WORKTREE_ROOT/$repo"
    if ! git -C "$PROJ_PATH" worktree add -b "$branch" "$wt" "$DEFAULT_BRANCH" >&2; then
        die "git worktree add failed (nothing was created that this script knows of)"
    fi
    configure_worktree_credentials "$wt" \
        || die "worktree $wt and branch $branch were created, but the push settings were not completed (see above); clean up with: worktree.sh remove $pid $issue"
    printf '%s\n' "$wt"
}

do_remove() {
    local pid="$1" issue="$2" merged_head="${3:-}" repo wt branch dirty listed rc
    validate_project_id "$pid"
    validate_issue "$issue"
    lookup_project "$pid"

    repo="$(basename "$PROJ_PATH")"
    wt="$WORKTREE_ROOT/$repo/ctr-$issue"

    [ -d "$wt" ] || die "worktree does not exist: $wt (nothing to remove)"
    listed="$(git -C "$PROJ_PATH" worktree list --porcelain | sed -n 's/^worktree //p')"
    printf '%s\n' "$listed" | grep -Fxq -- "$wt" || die "$wt is not a registered worktree of $PROJ_PATH; refusing to touch it"

    branch="$(git -C "$wt" symbolic-ref --short -q HEAD)" || die "worktree $wt has a detached HEAD; refusing to guess the branch"
    case "$branch" in
        "ctr-$issue-"*) ;;
        *) die "worktree $wt is on branch '$branch', not ctr-$issue-*; refusing to remove it" ;;
    esac

    dirty="$(git -C "$wt" status --porcelain --untracked-files=all 2>&1)" || die "cannot read the state of $wt: $dirty"
    if [ -n "$dirty" ]; then
        echo "worktree.sh: ERROR: $wt has uncommitted or untracked changes; nothing was removed:" >&2
        printf '%s\n' "$dirty" | head -n 20 >&2
        exit 1
    fi

    git -C "$PROJ_PATH" rev-parse --verify --quiet "refs/heads/$DEFAULT_BRANCH" >/dev/null \
        || die "default branch '$DEFAULT_BRANCH' does not exist locally in $PROJ_PATH; cannot judge whether '$branch' is merged"

    # 口 --merged-pr-head: worktree の HEAD と枝の先頭の両方が申告の sha と一致する時だけ、-D を許す(外す前に調べる)
    local confirmed=0 wt_head tip
    if [ -n "$merged_head" ]; then
        wt_head="$(git -C "$wt" rev-parse --verify --quiet HEAD)" || wt_head=""
        tip="$(git -C "$PROJ_PATH" rev-parse --verify --quiet "refs/heads/$branch")" || tip=""
        if [ -n "$wt_head" ] && [ "$wt_head" = "$merged_head" ] && [ "$tip" = "$merged_head" ]; then
            confirmed=1
        else
            echo "worktree.sh: --merged-pr-head does not match the worktree HEAD / branch tip; the branch will not be force-deleted" >&2
        fi
    fi

    # マージ済みか(ブランチの先頭が default_branch の祖先か)。worktree を外す前に調べる
    local merged=0
    if git -C "$PROJ_PATH" merge-base --is-ancestor "refs/heads/$branch" "refs/heads/$DEFAULT_BRANCH"; then
        merged=1
    fi

    git -C "$PROJ_PATH" worktree remove "$wt" >&2 || die "git worktree remove refused for $wt (no --force is used)"
    # 空になった <repo> の入れ物だけ外す(rmdir は空の時しか消さぬ)
    rmdir "$WORKTREE_ROOT/$repo" 2>/dev/null || true

    if [ "$merged" -eq 1 ]; then
        git -C "$PROJ_PATH" branch -d "$branch" >&2
        rc=$?
        if [ "$rc" -ne 0 ]; then
            echo "worktree.sh: worktree removed, but git refused 'branch -d $branch' (kept; -D is never used)" >&2
            exit 3
        fi
        echo "removed worktree $wt and merged branch $branch"
    elif [ "$confirmed" -eq 1 ]; then
        # PR は MERGED(squash 等で枝の先頭が祖先にならぬ)・HEAD と先頭が PR の headRefOid と一致。-D はここだけ
        git -C "$PROJ_PATH" branch -D "$branch" >&2
        rc=$?
        if [ "$rc" -ne 0 ]; then
            echo "worktree.sh: worktree removed, but git refused 'branch -D $branch' (kept)" >&2
            exit 3
        fi
        echo "removed worktree $wt and branch $branch (PR merged; head $merged_head confirmed)"
    else
        echo "removed worktree $wt (branch $branch kept: NOT merged into $DEFAULT_BRANCH)"
    fi
}

do_retire() {
    local pid="$1" issue="$2" branches br new checked
    local -a olds=() news=()
    validate_project_id "$pid"
    validate_issue "$issue"
    lookup_project "$pid"

    git -C "$PROJ_PATH" rev-parse --verify --quiet "refs/heads/$DEFAULT_BRANCH" >/dev/null \
        || die "default branch '$DEFAULT_BRANCH' does not exist locally in $PROJ_PATH; cannot judge whether the branch is merged"

    branches="$(git -C "$PROJ_PATH" for-each-ref --format='%(refname:short)' "refs/heads/ctr-$issue-*")" \
        || die "cannot list the branches of $PROJ_PATH"
    [ -n "$branches" ] || die "no branch ctr-$issue-* exists in $PROJ_PATH (nothing to retire)"

    # どこかの worktree(元の作業場所を含む)で checkout されておる枝(porcelain の 'branch refs/heads/…' の行)
    checked="$(git -C "$PROJ_PATH" worktree list --porcelain | sed -n 's|^branch refs/heads/||p')" \
        || die "cannot list the worktrees of $PROJ_PATH"

    # 全部を確かめてから動かす(1 本でも止める訳があれば、どれも改名せぬ)
    while IFS= read -r br; do
        [ -n "$br" ] || continue
        if printf '%s\n' "$checked" | grep -Fxq -- "$br"; then
            die "branch '$br' is checked out in a worktree (the main working tree included); nothing was renamed"
        fi
        # 戻り値 0=入っておる / 1=入っておらぬ / それ以外=判じられぬ(止める側へ倒す)
        git -C "$PROJ_PATH" merge-base --is-ancestor "refs/heads/$br" "refs/heads/$DEFAULT_BRANCH"
        case $? in
            0) die "branch '$br' is already merged into $DEFAULT_BRANCH; retire is for unmerged branches (use remove); nothing was renamed" ;;
            1) ;;
            *) die "cannot tell whether '$br' is merged into $DEFAULT_BRANCH; nothing was renamed" ;;
        esac
        new="archive-$br"
        git -C "$PROJ_PATH" check-ref-format --branch "$new" >/dev/null 2>&1 || die "invalid archive branch name: $new; nothing was renamed"
        if git -C "$PROJ_PATH" rev-parse --verify --quiet "refs/heads/$new" >/dev/null; then
            die "branch '$new' already exists; not overwriting; nothing was renamed"
        fi
        olds+=("$br")
        news+=("$new")
    done <<<"$branches"

    local i
    for i in "${!olds[@]}"; do
        git -C "$PROJ_PATH" branch -m "${olds[$i]}" "${news[$i]}" >&2 \
            || die "git refused to rename '${olds[$i]}' to '${news[$i]}'"
        echo "retired branch ${olds[$i]} -> ${news[$i]} (kept: NOT merged into $DEFAULT_BRANCH; local ref only, nothing deleted)"
    done
}

[ $# -ge 1 ] || usage
sub="$1"; shift
case "$sub" in
    create) [ $# -eq 3 ] || usage; do_create "$1" "$2" "$3" ;;
    remove)
        if [ $# -eq 4 ] && [ "$3" = "--merged-pr-head" ]; then
            case "$4" in
                *[!0-9a-f]*|"") usage ;;
            esac
            [ "${#4}" -eq 40 ] || usage
            do_remove "$1" "$2" "$4"
        else
            [ $# -eq 2 ] || usage
            do_remove "$1" "$2"
        fi
        ;;
    retire) [ $# -eq 2 ] || usage; do_retire "$1" "$2" ;;
    -h|--help) usage ;;
    *) usage ;;
esac
