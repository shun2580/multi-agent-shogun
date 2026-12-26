#!/bin/bash
# work_gc.sh — .work を片づける (cmd_478・殿の命 msg_20261218_factory218)
#
# 作り直せる物(clone・依存・grype の DB)だけを消し、証拠(測りの出力・記録)は残す。
#
# Usage:
#   bash scripts/work_gc.sh [--apply] [--days N]
#   bash scripts/work_gc.sh [--apply] --cmd <番号>
#     (既定)     見るだけ(dry-run)。何も消さず、何を消す・残すかを tsv に記すだけ。
#     --apply    消す。消すのは root の .work の中だけ(下の「消す前の関門」)。
#     --days N   中で一番新しい file の更新が N 日より前の dir だけを的にする(既定 7)。
#     --cmd N    cmd を閉じる時の口。的は .work/cmd<N>_<席>/ の形に厳に合う dir だけ(席=ashigaru1〜7・gunshi・karo・shogun。
#                番号の違う dir と形に合わぬ dir には触れぬ)。日数の待ちは無い(--days とは併せられぬ)。
#                その dir の tmp/ は丸ごと消し、それ以外は下の「的の中で消す物」の決まりのまま(証拠・_keep・worktree は残す)。
#                _keep の在る dir は tmp/ も含めて何も消さぬ。worktree を含む dir は、worktree を含まぬ tmp/ だけ消す。
#                進行中(assigned / in_progress)の task の本文に名が出る dir は、閉じる cmd 自身の task でも残す
#                (done.sh cmd は配下の task の終わりを見ぬ。閉じが早ければ動く足軽の tmp/ を消しうるゆえ)。
#                閉じる cmd の task が動いたままで残した時は、その旨を tsv に記す(閉じが早かったと気づけるように)。
#                固めず(WORK_GC_ARCHIVE_DIR は見ぬ)・作業木の外の古い session も記さぬ。他の走りが動いていれば最大 120 秒待つ。
#
# 的: .work 直下の dir で、中の一番新しい file の更新が N 日より前の物。次は除く(的にせず残す):
#   - git worktree list に登録された路を中に含む dir(本陣と config/projects.yaml の各 repo の worktree list を読む)
#   - queue/tasks/*.yaml で status が assigned / in_progress の task の本文に名が出る dir
#   - _keep という file を置いた dir(殿か陣が「残す」と決めた印)
#   - .work/dark(自動マージの止めの file と見張りの記録の置き場。固める時も触れぬ)
#
# --days より新しい dir は大きさを量らぬ(cmd_484・陣立てを速くするため)。新しい file を 1 つ見つけた所で走査を打ち切り、
#   tsv の大きさの欄は「-」にする。「合計(残す)」はこの「-」の dir を含まず、含まぬ数を同じ行に記す。
#   worktree を含む dir も、古さを調べず大きさも量らず、「-」で残す(1.6GB の dir を du で量って秒を食っていたため)。
#
# .work/local-scan(検査の道具 local-scan が走るたびに run.* を溜める置き場)は dir ごとには判じぬ。local-scan 自身は消さず・固めず、
#   その下の run.* を 1 つずつ、上と同じ古さ(--days)で判じる。古い run.* は中身ごと消し(tsv に run.* ごとに 1 行)、
#   新しい run.* と local-scan 自身は残す。worktree を含む・_keep・進行中の task の本文に名が出る run.* も残す。--cmd の口では見ぬ。
#
# 新しさの判じは .git の中を見ぬ。ローカルの clone は本陣の pack を hardlink で共有し、git は既にある物を書き直す時に
#   pack の mtime を更新する(freshen)。plain な git status も .git/index を書き直す。いずれも作業の印でないのに、
#   .git の中の刻で、作業が済んだ古い dir が新しく見え続けた(実測では cmd354e がそうだった)。作業の印は作業木の file の刻だけとする。
#
# 的の中で消す物(機械の 3 つの決まりだけ。中身の推しでは消さぬ):
#   1. 名が node_modules・vendor・.venv・venv・gocache・.next の dir
#      (git の管理下で無視されておらぬ物は残す。clone の中の追跡された vendor 等を消さぬため)
#   2. vulnerability.db を含む dir(grype の DB)。中身が vulnerability.db と grype 自身の付属物
#      (last_update_check・metadata.json・import.json)だけの時に限る。名の一覧で機械で決め、
#      それ以外の物が 1 つでも在れば残して tsv に理由を書く
#   3. git の clone のうち、git status --porcelain・git stash list・git log --branches --not --remotes --oneline の
#      3 つが全て空の物。1 つでも空でなければ(確かめが失敗した時も)残し、訳を tsv に記す。
#   4. Go の部品置き場(module cache)は置き場ごと消す(取り直せば戻る)。Go は中の dir を読み取り専用にするため、
#      消す前の関門を全て通った後に、置き場の中の読み取り専用の dir にだけ書きの許しを付ける(symlink は辿らず、
#      別の file system へは渡らぬ)。置き場と見なす形は is_gomod_store の注。
#
# 残った物: 環境変数 WORK_GC_ARCHIVE_DIR が在る時だけ、dir ごとに tar + zstd で固めてそこへ置く。zstd -t と
#   tar -tf が両方通ったら元を消す。通らねば元を残して exit 非 0。WORK_GC_ARCHIVE_DIR が無ければ固めずに置く。
#
# 記録: logs/work_gc/<日時>.tsv に「路・大きさ(byte)・した事・理由」を 1 行ずつ、末に合計。
#   した事: 消した・消す予定(dry-run)・固めた・固める予定(dry-run)・残した・残した(内)(的の中の残した物・合計に数えぬ)・
#           失敗・消さず(作業木の外)
#   画面の失敗は 1 件 1 行。rm などの細かい出力は logs/work_gc/<日時>.err.log へ回し、画面の行にその路を出す。
#   行は書くたびに追記する。途中で止まっても、それまでにした事は tsv に残る(末の合計は EXIT の罠が必ず書く)。
#
# 作業木の外(/tmp の下)は消さぬ(D002・将軍の決め): 古い session(中で一番新しい file が 3 日より前の dir)の
#   路・大きさ・日を、同じ tsv に「消さず(作業木の外)」と記すだけ。rm でも find -delete でも消さぬ。
#
# 消す前の関門: 消す的の路を realpath で解き、root の .work の下(.work 自身を除く)であることを確かめる。外なら
#   消さず tsv に記して exit 非 0。symlink は辿らず、symlink 自体を的にもせぬ。
#
# 消す量の数え方: 消した・消す予定の行の大きさは、hardlink を除いた実の空き(その dir の中の file のうち、全ての link が
#   消す物の中に在る物だけの byte)。ローカルの clone は本陣の pack を hardlink で共有し、du の値は実の空きより大きく出るため。
#   残した行の大きさは今までどおり du -sb。
#
# 環境変数(試験のための差替口):
#   WORK_GC_ROOT          root (既定=この script の repo の root)。.work・queue/tasks・config・logs は全てこの下。
#   WORK_GC_SESSIONS_DIR  古い session を記録する置き場 (既定=/tmp/claude-<uid>)。試験で本物を読まぬための口。
#   WORK_GC_SESSION_DAYS  古い session とみなす日数 (既定 3)。
#   WORK_GC_ARCHIVE_DIR   在れば、残った dir をここへ固める (既定=無し)。
#
# 終了コード: 0=成功・1=失敗(消せぬ・固めが通らぬ・root の外・worktree 一覧が取れぬ等)・2=使い方の誤り・3=別の走りが動いている
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${WORK_GC_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
WORK="$ROOT/.work"
LOG_DIR="$ROOT/logs/work_gc"
SESSIONS_DIR="${WORK_GC_SESSIONS_DIR:-/tmp/claude-$(id -u)}"
SESSION_DAYS="${WORK_GC_SESSION_DAYS:-3}"
ARCHIVE_DIR="${WORK_GC_ARCHIVE_DIR:-}"

APPLY=0
DAYS=7
DAYS_GIVEN=0
CMD_NUM=""
NAMED_DIRS=(node_modules vendor .venv venv gocache .next)

die_usage() { echo "work_gc.sh: $*" >&2; echo "Usage: work_gc.sh [--apply] [--days N] | work_gc.sh [--apply] --cmd <番号>" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --days) shift; [ $# -gt 0 ] || die_usage "--days needs a number"; DAYS="$1"; DAYS_GIVEN=1 ;;
    --days=*) DAYS="${1#--days=}"; DAYS_GIVEN=1 ;;
    --cmd) shift; [ $# -gt 0 ] || die_usage "--cmd needs a number"; CMD_NUM="$1" ;;
    --cmd=*) CMD_NUM="${1#--cmd=}" ;;
    -h|--help) sed -n '2,76p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) die_usage "unknown argument: $1" ;;
  esac
  shift
done
[[ "$DAYS" =~ ^[0-9]+$ ]] || die_usage "--days must be a non-negative integer: $DAYS"
[[ "$SESSION_DAYS" =~ ^[0-9]+$ ]] || die_usage "WORK_GC_SESSION_DAYS must be a non-negative integer"
CMD_MODE=0
if [ -n "$CMD_NUM" ]; then
  CMD_NUM="${CMD_NUM#cmd_}"
  [[ "$CMD_NUM" =~ ^[0-9]+$ ]] || die_usage "--cmd must be a number (e.g. 505 or cmd_505): $CMD_NUM"
  [ "$DAYS_GIVEN" -eq 0 ] || die_usage "--cmd has no waiting days; do not combine it with --days"
  CMD_MODE=1
  ARCHIVE_DIR=""
  DAYS=0
fi
MIN=$((DAYS * 1440))
SESSION_MIN=$((SESSION_DAYS * 1440))
MODE=dry-run
[ "$APPLY" -eq 1 ] && MODE=apply

# ── 記録 ────────────────────────────────────────────────────────────────────
FAIL=0
FINISHED=0
SUM_DEL=0; SUM_PACK=0; SUM_KEEP=0; SUM_OUT=0
UNMEASURED=0   # 量らずに残した dir の数(大きさの欄が「-」)
TSV=""
DETAIL=""      # rm などの細かい出力の記録(失敗が在る時だけ作られる)
DETAIL_NOTE="" # 直前の safe_delete が記録へ書いた時の、画面の行に足す字

# clean は結果を CLEANED に置く(呼びのたびの subshell を避ける。tsv の 1 行ごとに 3 度呼ばれる)
CLEANED=""
clean() { CLEANED="$1"; CLEANED="${CLEANED//$'\t'/ }"; CLEANED="${CLEANED//$'\n'/ }"; }

rec() { # path bytes|- action reason
  local path="$1" size="$2" action="$3" reason="$4" shown
  [[ "$size" =~ ^[0-9]+$ ]] || { [ "$size" = "-" ] && UNMEASURED=$((UNMEASURED + 1)); size=0; }
  shown="$size"
  [ "$2" = "-" ] && shown="-"
  local cpath
  clean "$path"; cpath="$CLEANED"
  clean "$reason"
  printf '%s\t%s\t%s\t%s\n' "$cpath" "$shown" "$action" "$CLEANED" >>"$TSV"
  case "$action" in
    消した|消す予定) SUM_DEL=$((SUM_DEL + size)) ;;
    固めた|固める予定) SUM_PACK=$((SUM_PACK + size)) ;;
    残した) SUM_KEEP=$((SUM_KEEP + size)) ;;
    消さず\(作業木の外\)) SUM_OUT=$((SUM_OUT + size)) ;;
  esac
  return 0
}

gb() { awk -v b="$1" 'BEGIN { printf "%.2f GB", b / 1073741824 }'; }

finish() {
  local rc=$?
  [ "$FINISHED" -eq 1 ] && return 0
  FINISHED=1
  if [ -n "$TSV" ] && [ -d "$LOG_DIR" ]; then
    local state=complete note=""
    [ "$rc" -ne 0 ] && state=incomplete
    [ "$UNMEASURED" -gt 0 ] && note="(量らぬ dir ${UNMEASURED} 個を除く)"
    {
      printf '合計(消す)\t%s\t-\t%s\n' "$SUM_DEL" "$(gb "$SUM_DEL")"
      printf '合計(固める)\t%s\t-\t%s\n' "$SUM_PACK" "$(gb "$SUM_PACK")"
      printf '合計(残す)\t%s\t-\t%s\n' "$SUM_KEEP" "$(gb "$SUM_KEEP")$note"
      printf '合計(作業木の外・消さず)\t%s\t-\t%s\n' "$SUM_OUT" "$(gb "$SUM_OUT")"
      printf '# end mode=%s state=%s exit=%s fail=%s\n' "$MODE" "$state" "$rc" "$FAIL"
    } >>"$TSV"
    echo "work_gc: $MODE 消す $(gb "$SUM_DEL")・固める $(gb "$SUM_PACK")・残す $(gb "$SUM_KEEP")$note・作業木の外(消さず) $(gb "$SUM_OUT") exit=$rc"
  fi
}
trap finish EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# ── 準備 ────────────────────────────────────────────────────────────────────
mkdir -p "$LOG_DIR" || { echo "work_gc.sh: cannot create $LOG_DIR" >&2; exit 1; }
exec 9>"$LOG_DIR/.lock"
if [ "$CMD_MODE" -eq 1 ]; then
  flock -w 120 9 || { echo "work_gc.sh: another run is still in progress after 120 s" >&2; FINISHED=1; exit 3; }
else
  flock -n 9 || { echo "work_gc.sh: another run is in progress" >&2; FINISHED=1; exit 3; }
fi

TSV="$LOG_DIR/$(date +%Y%m%d_%H%M%S).tsv"
[ -e "$TSV" ] && TSV="$LOG_DIR/$(date +%Y%m%d_%H%M%S)_$$.tsv"
DETAIL="${TSV%.tsv}.err.log"
if [ "$CMD_MODE" -eq 1 ]; then
  printf '# work_gc mode=%s root=%s cmd=%s started=%s\n' "$MODE" "$ROOT" "$CMD_NUM" "$(date '+%Y-%m-%dT%H:%M:%S%z')" >"$TSV"
else
  printf '# work_gc mode=%s root=%s days=%s started=%s\n' "$MODE" "$ROOT" "$DAYS" "$(date '+%Y-%m-%dT%H:%M:%S%z')" >"$TSV"
fi
printf '路\t大きさ(byte)\tした事\t理由\n' >>"$TSV"
echo "tsv: $TSV"

fail() { FAIL=1; clean "$*"; echo "work_gc.sh: $CLEANED" >&2; }   # 1 件 1 行

size_of() { # path → bytes (読めねば 0)
  local s=""
  read -r s _ < <(du -sb -- "$1" 2>/dev/null)
  [[ "$s" =~ ^[0-9]+$ ]] || s=0
  printf '%s' "$s"
}

# 消した時に実際に空く byte(hardlink を除く)。dir の中の file を (device:inode) ごとにまとめ、その inode の link の数が
# 「この dir の中で見つかった数」以下の物(=全ての link が消す物の中に在る物)だけ数える。外にも link が在れば空かぬ。
real_free() { # path → bytes
  local s
  s=$(find "$1" -type f -printf '%D:%i %n %s\n' 2>/dev/null | awk '{ c[$1]++; n[$1] = $2; sz[$1] = $3 } END { t = 0; for (k in c) if (c[k] >= n[k]) t += sz[k]; print t + 0 }')
  [[ "$s" =~ ^[0-9]+$ ]] || s=0
  printf '%s' "$s"
}

# ── 作業木の外の古い session を記すだけ(消さぬ・D002) ────────────────────────
# session は SESSIONS_DIR の 2 段目の dir(<作業の dir の名>/<session> と s/<id>)。1 段目の dir は記さぬ。
# -type d は symlink に当たらず、find は 1 段目の symlink も辿らぬ。
record_old_sessions() {
  [ "$CMD_MODE" -eq 1 ] && return 0   # cmd を閉じる時の口は作業木の外を見ぬ
  [ -d "$SESSIONS_DIR" ] || return 0
  local s newest sz nd t
  while IFS= read -r -d '' s; do
    [ -L "$s" ] && continue
    [ -d "$s" ] || continue
    if [ -n "$(find "$s" -type f -mmin "-$SESSION_MIN" -print -quit 2>/dev/null)" ]; then continue; fi
    newest=0
    while IFS= read -r t; do t="${t%%.*}"; [[ "$t" =~ ^[0-9]+$ ]] && [ "$t" -gt "$newest" ] && newest="$t"; done < <(find "$s" -type f -printf '%T@\n' 2>/dev/null)
    if [ "${newest:-0}" -eq 0 ]; then
      newest=$(stat -c %Y -- "$s" 2>/dev/null || echo 0)
      if [ -n "$(find "$s" -maxdepth 0 -mmin "-$SESSION_MIN" -print -quit 2>/dev/null)" ]; then continue; fi
    fi
    sz=$(size_of "$s")
    printf -v nd '%(%F)T' "$newest" 2>/dev/null || nd=不明
    rec "$s" "$sz" "消さず(作業木の外)" "古い session(最後の更新 ${nd}・${SESSION_DAYS} 日より前)。作業木の外ゆえ陣は消さぬ。殿が手元で消す"
  done < <(find "$SESSIONS_DIR" -mindepth 2 -maxdepth 2 -type d -print0 2>/dev/null | sort -z)
}

# ── 本体 ────────────────────────────────────────────────────────────────────
if [ ! -d "$WORK" ]; then
  rec "$WORK" 0 残した ".work が無い"
  record_old_sessions
  exit 0
fi
WORK_REAL=$(realpath -- "$WORK" 2>/dev/null) || { fail ".work を解けぬ: $WORK"; exit 1; }
if [ "$WORK_REAL" = "/" ] || [ "$WORK_REAL" = "${HOME:-/nonexistent}" ] || [ -z "$WORK_REAL" ]; then
  fail ".work の路が危うい(root か HOME): $WORK_REAL"
  exit 1
fi

if [ -n "$ARCHIVE_DIR" ]; then
  mkdir -p "$ARCHIVE_DIR" 2>/dev/null
  ARCHIVE_REAL=$(realpath -- "$ARCHIVE_DIR" 2>/dev/null) || ARCHIVE_REAL=""
  case "$ARCHIVE_REAL" in
    ""|"$WORK_REAL"|"$WORK_REAL"/*) fail "WORK_GC_ARCHIVE_DIR が使えぬ(無い・または .work の中): $ARCHIVE_DIR"; ARCHIVE_DIR=""; ARCHIVE_BAD=1 ;;
  esac
fi
ARCHIVE_BAD="${ARCHIVE_BAD:-0}"

# git worktree の路(本陣と登録簿の各 repo)。取れぬ repo が在れば --apply は何も消さぬ。
WT_PATHS=()
WT_OK=1
collect_worktrees() {
  local repo="$1" out line
  [ -e "$repo/.git" ] || return 0
  if ! out=$(GIT_OPTIONAL_LOCKS=0 git -C "$repo" worktree list --porcelain 2>/dev/null); then
    WT_OK=0
    return 0
  fi
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) WT_PATHS+=("$(realpath -m -- "${line#worktree }")") ;;
    esac
  done <<<"$out"
}
collect_worktrees "$ROOT"
if [ -f "$ROOT/config/projects.yaml" ]; then
  while IFS= read -r p; do
    [ -n "$p" ] && [ -d "$p" ] && collect_worktrees "$p"
  done < <(sed -n 's/^[[:space:]]*path:[[:space:]]*"\{0,1\}\([^"#]*[^"# ]\)[" ]*\(#.*\)\{0,1\}$/\1/p' "$ROOT/config/projects.yaml")
fi
if [ "$WT_OK" -eq 0 ]; then
  fail "git worktree list が取れぬ repo が在る。worktree を守れぬゆえ --apply は何も消さぬ"
fi

# 進行中の task の本文(assigned / in_progress)
ACTIVE_TXT=""
CLOSING_ACTIVE_TXT=""   # ACTIVE_TXT のうち、閉じる cmd 自身(parent_cmd が cmd_<N>)の task の本文(残した理由を分けて記すため)
shopt -s nullglob
for tf in "$ROOT"/queue/tasks/*.yaml; do
  st=$(sed -n 's/^[[:space:]]*status:[[:space:]]*"\{0,1\}\([A-Za-z_]*\).*/\1/p' "$tf" | head -n 1)
  case "$st" in
    assigned|in_progress)
      ACTIVE_TXT+=$'\n'"$(cat -- "$tf")"
      if [ "$CMD_MODE" -eq 1 ]; then
        pc=$(sed -n 's/^[[:space:]]*parent_cmd:[[:space:]]*"\{0,1\}\([A-Za-z0-9_]*\).*/\1/p' "$tf" | head -n 1)
        [ "$pc" = "cmd_$CMD_NUM" ] && CLOSING_ACTIVE_TXT+=$'\n'"$(cat -- "$tf")"
      fi
      ;;
  esac
done
shopt -u nullglob

contains_worktree() { # dir
  local d="$1" p
  for p in "${WT_PATHS[@]+"${WT_PATHS[@]}"}"; do
    if [ "$p" = "$d" ] || [[ "$p" == "$d"/* ]]; then return 0; fi
  done
  return 1
}

name_expr() { # find の式の名前部(名の dir)
  local first=1 n
  printf '%s\0' '('
  for n in "${NAMED_DIRS[@]}"; do
    [ "$first" -eq 0 ] && printf '%s\0' -o
    printf '%s\0%s\0' -name "$n"
    first=0
  done
  printf '%s\0' ')'
}

# Go の部品置き場(module cache)か。名(pkg/mod)だけでは決めず、形も見て、違う物を巻き込まぬ側に倒す:
#   - cache/download が本物の dir で在る(Go が部品を取る時に必ず作る)
#   - 直下は cache と、点を含む名の dir(module の host 名)だけ。他の物が 1 つでも混じれば、人が何かを置いた物と見る
#   - 中に .git が無い(Go は部品を展げる時に .git を入れぬ。在れば、push しておらぬ仕事を持ちうる clone かもしれぬ)
# 確かめの find が失敗した(読めぬ所が在る)時も置き場と見なさぬ。見なさぬ物は今までどおりの決まりで扱う。
is_gomod_store() { # 解いた路
  local s="$1" par found
  par="${s%/*}"
  [ "${s##*/}" = mod ] && [ "${par##*/}" = pkg ] || return 1
  [ ! -L "$s" ] && [ -d "$s" ] || return 1
  [ ! -L "$s/cache" ] && [ ! -L "$s/cache/download" ] && [ -d "$s/cache/download" ] || return 1
  found=$(find "$s" -mindepth 1 -maxdepth 1 ! \( -type d \( -name cache -o -name '?*.?*' \) \) -print -quit 2>/dev/null) || return 1
  [ -z "$found" ] || return 1
  found=$(find "$s" -xdev -name .git -print -quit 2>/dev/null) || return 1
  [ -z "$found" ]
}

# $1 自身か中に在る置き場を NUL 区切りで出す(symlink は辿らず、$1 と別の file system の置き場は出さぬ)
find_gomod_stores() { # 解いた路
  local x dev
  dev=$(stat -c %d -- "$1" 2>/dev/null) || return 0
  while IFS= read -r -d '' x; do
    [ "$(stat -c %d -- "$x" 2>/dev/null)" = "$dev" ] || continue
    is_gomod_store "$x" && printf '%s\0' "$x"
  done < <(find "$1" -xdev -type d -name mod -path '*/pkg/mod' -print0 2>/dev/null)
}

# 消す的の中の置き場に在る読み取り専用の dir にだけ、持ち主の書きの許しを付ける。呼ぶのは safe_delete の関門の後だけ。
# find -type d は symlink に当たらず辿らぬ。-xdev でも mount の口の dir 自身は出るゆえ、device の番号でも絞る。
unlock_gomod_stores() { # 解いた路
  local store dev
  while IFS= read -r -d '' store; do
    dev=$(stat -c %d -- "$store") || continue
    find "$store" -xdev -type d ! -perm -u+w -printf '%D %p\0' | sed -z -n "s/^$dev //p" | xargs -0 -r chmod u+w --
  done < <(find_gomod_stores "$1")
}

# 消す前の関門つきの消し。0=消した 1=関門で拒んだ(外・symlink) 2=消しの失敗(細かい出力は DETAIL へ)
safe_delete() {
  local p="$1" real errs rc
  DETAIL_NOTE=""
  [ -n "$p" ] || return 1
  [ -L "$p" ] && return 1
  real=$(realpath -- "$p" 2>/dev/null) || return 2
  case "$real" in
    "$WORK_REAL"/?*) ;;
    *) return 1 ;;
  esac
  # ── ここまでが関門。書きの許しを付けるのも消すのも、この下でだけ ──
  errs=$({ unlock_gomod_stores "$real"; rm -rf -- "${real:?}"; } 2>&1); rc=$?
  if [ "$rc" -ne 0 ] || [ -e "$real" ]; then
    printf '== %s (rm exit=%s)\n%s\n' "$real" "$rc" "$errs" >>"$DETAIL"
    DETAIL_NOTE="(細かい出力: $DETAIL)"
    return 2
  fi
  return 0
}

# 的の dir D の中の、消す物の候補(路を NUL 区切りで標準出力・理由は標準エラーでなく別の配列)。
CAND_PATHS=()
CAND_WHY=()
KEPT_NOTES=()   # 残した的の中の物の記録(path<TAB>why)
in_clone_top() { # D path → path の親から D まで登って .git を持つ dir を探し、在れば出す
  local d="$1" cur
  cur=$(dirname -- "$2")
  while :; do
    if [ -e "$cur/.git" ]; then printf '%s' "$cur"; return 0; fi
    [ "$cur" = "$d" ] && break
    cur=$(dirname -- "$cur")
    case "$cur" in "$d"|"$d"/*) ;; *) break ;; esac
  done
  return 1
}

collect_candidates() { # D
  local d="$1" x top why gitentry repo rc out f other
  CAND_PATHS=(); CAND_WHY=(); KEPT_NOTES=()
  local -a nexpr=()
  while IFS= read -r -d '' x; do nexpr+=("$x"); done < <(name_expr)

  # 0. Go の部品置き場は置き場ごと(中の vendor 等の候補は dedupe で置き場にまとまる)
  local -a stores=()
  while IFS= read -r -d '' x; do
    if top=$(in_clone_top "$d" "$x"); then
      GIT_OPTIONAL_LOCKS=0 git -C "$top" check-ignore -q -- "$x" 2>/dev/null; rc=$?
      if [ "$rc" -ne 0 ]; then
        KEPT_NOTES+=("$x"$'\t'"Go の部品置き場だが git の管理下で無視されておらぬか確かめられぬ(残す)")
        continue
      fi
    fi
    stores+=("$x")
    CAND_PATHS+=("$x"); CAND_WHY+=("Go の部品置き場(pkg/mod を置き場ごと・取り直せる)")
  done < <(find_gomod_stores "$d")

  # 1. 名の dir(中へ入らぬ)。D 自身が名の dir ならそれ全体。
  case "$(basename -- "$d")" in
    node_modules|vendor|.venv|venv|gocache|.next)
      CAND_PATHS+=("$d"); CAND_WHY+=("名の dir $(basename -- "$d")") ;;
  esac
  while IFS= read -r -d '' x; do
    if top=$(in_clone_top "$d" "$x"); then
      GIT_OPTIONAL_LOCKS=0 git -C "$top" check-ignore -q -- "$x" 2>/dev/null; rc=$?
      if [ "$rc" -eq 0 ]; then
        CAND_PATHS+=("$x"); CAND_WHY+=("名の dir $(basename -- "$x")(git が無視する・作り直せる)")
      else
        KEPT_NOTES+=("$x"$'\t'"名の dir $(basename -- "$x") だが git の管理下で無視されておらぬか確かめられぬ(残す)")
      fi
    else
      CAND_PATHS+=("$x"); CAND_WHY+=("名の dir $(basename -- "$x")")
    fi
  done < <(find "$d" -mindepth 1 -type d "${nexpr[@]}" -prune -print0 2>/dev/null)

  # 2. vulnerability.db を含む dir(名の dir と .git の中は見ぬ)
  while IFS= read -r -d '' f; do
    x=$(dirname -- "$f")
    other=$(find "$x" -mindepth 1 -maxdepth 1 ! \( -name vulnerability.db -o -name last_update_check -o -name metadata.json -o -name import.json \) -print -quit 2>/dev/null)
    if [ -n "$other" ]; then
      KEPT_NOTES+=("$x"$'\t'"vulnerability.db を含む dir だが DB 以外の物が在る(残す): $(basename -- "$other")")
    else
      CAND_PATHS+=("$x"); CAND_WHY+=("vulnerability.db を含む dir(grype の DB)")
    fi
  done < <(find "$d" -mindepth 1 \( "${nexpr[@]}" -o -name .git \) -prune -o -type f -name vulnerability.db -print0 2>/dev/null)

  # 3. git の clone(.git が dir の物だけ・名の dir の中は見ぬ)
  while IFS= read -r -d '' gitentry; do
    repo=$(dirname -- "$gitentry")
    if [ ! -d "$gitentry" ]; then
      KEPT_NOTES+=("$repo"$'\t'"git の clone でない(.git が file=linked worktree か submodule)ゆえ確かめず残す")
      continue
    fi
    why=""
    out=$(GIT_OPTIONAL_LOCKS=0 git -C "$repo" status --porcelain 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then why="git status が失敗(確かめられぬ)"
    elif [ -n "$out" ]; then why="変更(git status --porcelain が空でない)"; fi
    if [ -z "$why" ]; then
      out=$(GIT_OPTIONAL_LOCKS=0 git -C "$repo" stash list 2>&1); rc=$?
      if [ "$rc" -ne 0 ]; then why="git stash list が失敗(確かめられぬ)"
      elif [ -n "$out" ]; then why="stash が在る"; fi
    fi
    if [ -z "$why" ]; then
      out=$(GIT_OPTIONAL_LOCKS=0 git -C "$repo" log --branches --not --remotes --oneline -n 1 2>&1); rc=$?
      if [ "$rc" -ne 0 ]; then why="git log が失敗(確かめられぬ)"
      elif [ -n "$out" ]; then why="push しておらぬ commit が在る"; fi
    fi
    if [ -z "$why" ]; then
      CAND_PATHS+=("$repo"); CAND_WHY+=("git の clone(変更・stash・未 push の commit が全て無い)")
    else
      KEPT_NOTES+=("$repo"$'\t'"git の clone を残す: $why")
    fi
  done < <(find "$d" -mindepth 1 \( "${nexpr[@]}" \) -prune -o -name .git -print0 -prune 2>/dev/null)

  # 置き場ごと消す物の中は「残した(内)」に記さぬ(置き場と一緒に消える)
  local -a notes=()
  local note store inside
  for note in "${KEPT_NOTES[@]+"${KEPT_NOTES[@]}"}"; do
    inside=0
    for store in "${stores[@]+"${stores[@]}"}"; do
      [[ "${note%%$'\t'*}" == "$store" || "${note%%$'\t'*}" == "$store"/* ]] && inside=1
    done
    [ "$inside" -eq 0 ] && notes+=("$note")
  done
  KEPT_NOTES=("${notes[@]+"${notes[@]}"}")
}

# 候補から、他の候補の中に入る物を除く(広い物を残す)
dedupe_candidates() {
  local -a np=() nw=()
  local i j keep
  for i in "${!CAND_PATHS[@]}"; do
    keep=1
    for j in "${!CAND_PATHS[@]}"; do
      [ "$i" -eq "$j" ] && continue
      if [[ "${CAND_PATHS[$i]}" == "${CAND_PATHS[$j]}"/* ]]; then keep=0; break; fi
      # 同じ路が 2 度出た時は添字の小さい方だけ残す
      if [ "${CAND_PATHS[$i]}" = "${CAND_PATHS[$j]}" ] && [ "$j" -lt "$i" ]; then keep=0; break; fi
    done
    [ "$keep" -eq 1 ] && { np+=("${CAND_PATHS[$i]}"); nw+=("${CAND_WHY[$i]}"); }
  done
  CAND_PATHS=("${np[@]+"${np[@]}"}")
  CAND_WHY=("${nw[@]+"${nw[@]}"}")
}

archive_dir() { # D → 0 / 1(固めが通らず元を残す)
  local d="$1" name out stamp
  name=$(basename -- "$d")
  out="$ARCHIVE_DIR/$name.tar.zst"
  if [ -e "$out" ]; then stamp=$(date +%Y%m%d_%H%M%S); out="$ARCHIVE_DIR/$name.$stamp.tar.zst"; fi
  command -v zstd >/dev/null 2>&1 || { echo "zstd が無い" >&2; return 1; }
  if ! tar -C "$WORK_REAL" -cf - -- "$name" 2>/dev/null | zstd -q -o "$out" 2>/dev/null; then
    [ -e "$out" ] && mv -f -- "$out" "$out.broken"
    return 1
  fi
  if ! zstd -t -q -- "$out" >/dev/null 2>&1 || ! tar --zstd -tf "$out" >/dev/null 2>&1; then
    mv -f -- "$out" "$out.broken"
    return 1
  fi
  return 0
}

# cmd を閉じる時: dir D の tmp/ を消す候補に足す(丸ごと消す)。tmp が symlink か、worktree を含む時は足さず残す。
add_tmp_candidate() { # D
  local t="$1/tmp"
  [ -e "$t" ] || [ -L "$t" ] || return 0
  if [ -L "$t" ]; then
    KEPT_NOTES+=("$t"$'\t'"tmp が symlink ゆえ辿らず残す")
  elif [ ! -d "$t" ]; then
    KEPT_NOTES+=("$t"$'\t'"tmp が dir でないゆえ残す")
  elif contains_worktree "$t"; then
    KEPT_NOTES+=("$t"$'\t'"tmp の中に git worktree に登録された路が在るゆえ残す")
  else
    CAND_PATHS+=("$t"); CAND_WHY+=("使い捨ての tmp/(cmd を閉じる時に丸ごと消す)")
  fi
}

process_target() { # D [tmp_only]  (D=.work 直下の dir の解いた路。tmp_only=1 は tmp/ だけを見る=worktree を含む dir)
  local d="$1" tmp_only="${2:-0}" total=0 del_sum=0 i p why sz rc remain
  if [ "$tmp_only" -eq 1 ]; then
    CAND_PATHS=(); CAND_WHY=(); KEPT_NOTES=()
    add_tmp_candidate "$d"
  else
    total=$(size_of "$d")
    collect_candidates "$d"
    [ "$CMD_MODE" -eq 1 ] && add_tmp_candidate "$d"
    dedupe_candidates
  fi

  local whole=0
  for i in "${!CAND_PATHS[@]}"; do
    p="${CAND_PATHS[$i]}"; why="${CAND_WHY[$i]}"
    sz=$(real_free "$p")
    [ "$p" = "$d" ] && whole=1
    if [ "$APPLY" -eq 1 ]; then
      if [ "$WT_OK" -eq 0 ]; then
        rec "$p" "$sz" 失敗 "worktree 一覧が取れぬゆえ消さず($why)"
        continue
      fi
      safe_delete "$p"; rc=$?
      case "$rc" in
        0) rec "$p" "$sz" 消した "$why"; del_sum=$((del_sum + sz)) ;;
        1) rec "$p" "$sz" 失敗 "root の .work の外か symlink ゆえ消さず($why)"; fail "拒んだ: $p(root の .work の外か symlink)" ;;
        *) rec "$p" "$sz" 失敗 "消せなかった($why)"; fail "消せなかった: $p$DETAIL_NOTE" ;;
      esac
    else
      rec "$p" "$sz" 消す予定 "$why"
      del_sum=$((del_sum + sz))
    fi
  done

  # 的の中の残した物(合計には数えぬ)
  local n kp kw
  for n in "${KEPT_NOTES[@]+"${KEPT_NOTES[@]}"}"; do
    kp="${n%%$'\t'*}"; kw="${n#*$'\t'}"
    rec "$kp" "$(size_of "$kp")" "残した(内)" "$kw"
  done

  # 的の全体が消えた
  if [ "$whole" -eq 1 ]; then
    return 0
  fi
  # worktree を含む dir は tmp/ だけ見る(残りは呼び元が「残した」と記す)
  [ "$tmp_only" -eq 1 ] && return 0
  if [ "${#CAND_PATHS[@]}" -eq 0 ] && [ "${#KEPT_NOTES[@]}" -eq 0 ]; then
    : # 消す物も記す物も無い
  fi

  # 残った物(dir の残り)
  remain=$((total - del_sum)); [ "$remain" -lt 0 ] && remain=0
  if [ "$APPLY" -eq 1 ] && [ -d "$d" ] && [ -z "$(find "$d" -mindepth 1 -print -quit 2>/dev/null)" ] && [ "${#CAND_PATHS[@]}" -gt 0 ]; then
    # 消した結果、空になった dir を片づける
    if safe_delete "$d"; then rec "$d" 0 消した "中の物を消した結果、空になった dir"; return 0; fi
    clean "$d"; echo "work_gc.sh: 空になった dir を消せなかった(残す): $CLEANED$DETAIL_NOTE" >&2
  fi
  if [ -n "$ARCHIVE_DIR" ]; then
    if [ "$APPLY" -eq 1 ]; then
      if archive_dir "$d"; then
        safe_delete "$d"; rc=$?
        if [ "$rc" -eq 0 ]; then
          rec "$d" "$remain" 固めた "tar+zstd で $ARCHIVE_DIR へ固め zstd -t と tar -tf が通った上で元を消した"
        else
          rec "$d" "$remain" 失敗 "固めは通ったが元を消せなかった(元を残す)"; fail "元を消せなかった: $d$DETAIL_NOTE"
        fi
      else
        rec "$d" "$remain" 失敗 "固めが通らず(zstd -t か tar -tf が失敗)元を残す"; fail "固めが通らぬ: $d"
        rec "$d" "$remain" 残した "固めが通らなかった"
      fi
    else
      rec "$d" "$remain" 固める予定 "WORK_GC_ARCHIVE_DIR へ tar+zstd で固める予定"
    fi
  else
    if [ "$ARCHIVE_BAD" -eq 1 ]; then
      rec "$d" "$remain" 残した "WORK_GC_ARCHIVE_DIR が使えぬゆえ固めず"
    elif [ "$CMD_MODE" -eq 1 ]; then
      rec "$d" "$remain" 残した "cmd を閉じる時の片づけ: tmp/ と作り直せる物だけ消した。残りは証拠として残す"
    else
      rec "$d" "$remain" 残した "古いが消す決まりに当たらず・WORK_GC_ARCHIVE_DIR が無いゆえ固めず"
    fi
  fi
}

# ── local-scan の run.* (手元の検査の道具が走るたびに .work/local-scan の下へ溜める) ──────────
# .work/local-scan 自身は消さず・固めず、その下の run.* を 1 つずつ古さで判じる。古い run.* は中身ごと消す
# (走りの出力・clone・tmp だけで、証拠は検査の報告に貼られて残る)。新しい run.* と local-scan 自身は残す。
# 古さは .work 直下の dir と同じ判じ(.git の中の刻は見ぬ)。worktree を含む・_keep・進行中の task の本文に名が出る物は残す。
LOCAL_SCAN_NAME="local-scan"

# dir の古さ: 0=新しい(中の更新が DAYS 日以内) 1=古い 2=走査できぬ
tree_is_young() { # D
  local d="$1" young frc
  young=$(find "$d" -mindepth 1 -name .git -prune -o -type f -mmin "-$MIN" -print -quit 2>/dev/null); frc=$?
  if [ -z "$young" ] && [ "$frc" -ne 0 ]; then return 2; fi
  if [ -z "$young" ]; then
    if [ -z "$(find "$d" -mindepth 1 -name .git -prune -o -type f -print -quit 2>/dev/null)" ] && [ -n "$(find "$d" -maxdepth 0 -mmin "-$MIN" -print -quit 2>/dev/null)" ]; then
      return 0
    fi
    return 1
  fi
  return 0
}

sweep_local_scan() { # D (= .work/local-scan の解いた路)
  local d="$1" entry name r sz rc
  while IFS= read -r -d '' entry; do
    name="${entry##*/}"
    [[ "$name" == run.* ]] || continue
    if [ -L "$entry" ]; then
      rec "$entry" 0 残した "symlink(辿らず)"
      continue
    fi
    [ -d "$entry" ] || continue
    r="$d/$name"
    if contains_worktree "$r"; then
      rec "$r" - 残した "git worktree に登録された路を含む(大きさは量らぬ)"
      continue
    fi
    tree_is_young "$r"; rc=$?
    case "$rc" in
      0) rec "$r" - 残した "新しい(中の更新が ${DAYS} 日以内・大きさは量らぬ)"; continue ;;
      2) rec "$r" "$(size_of "$r")" 残した "走査できず(読めぬ所が在り、新しい file が無いと言い切れぬ)"; continue ;;
    esac
    if [ -e "$r/_keep" ]; then
      rec "$r" "$(size_of "$r")" 残した "_keep の印が在る"
      continue
    fi
    if [ -n "$ACTIVE_TXT" ] && grep -qF -- "$name" <<<"$ACTIVE_TXT"; then
      rec "$r" "$(size_of "$r")" 残した "進行中(assigned / in_progress)の task の本文に名が出る"
      continue
    fi
    sz=$(real_free "$r")
    if [ "$APPLY" -eq 1 ]; then
      if [ "$WT_OK" -eq 0 ]; then
        rec "$r" "$sz" 失敗 "worktree 一覧が取れぬゆえ消さず(local-scan の古い run)"
        continue
      fi
      safe_delete "$r"; rc=$?
      case "$rc" in
        0) rec "$r" "$sz" 消した "local-scan の古い run(中の更新が ${DAYS} 日より前)" ;;
        1) rec "$r" "$sz" 失敗 "root の .work の外か symlink ゆえ消さず(local-scan の古い run)"; fail "拒んだ: $r(root の .work の外か symlink)" ;;
        *) rec "$r" "$sz" 失敗 "消せなかった(local-scan の古い run)"; fail "消せなかった: $r$DETAIL_NOTE" ;;
      esac
    else
      rec "$r" "$sz" 消す予定 "local-scan の古い run(中の更新が ${DAYS} 日より前)"
    fi
  done < <(find "$d" -mindepth 1 -maxdepth 1 -name 'run.*' -print0 2>/dev/null | sort -z)
}

# ── cmd を閉じる時: .work/cmd<番号>_<席>/ の形に厳に合う dir だけを見る ───────────────
CMD_NAME_RE="^cmd${CMD_NUM}_(ashigaru[1-7]|gunshi|karo|shogun)$"
sweep_cmd_dirs() {
  local entry name real d
  while IFS= read -r -d '' entry; do
    name="${entry##*/}"
    [[ "$name" =~ $CMD_NAME_RE ]] || continue
    if [ -L "$entry" ]; then
      real=$(realpath -- "$entry" 2>/dev/null || echo "")
      case "$real" in
        "$WORK_REAL"/?*) rec "$entry" 0 残した "symlink(辿らず・.work の中を指す)" ;;
        *) rec "$entry" 0 残した "symlink が root の .work の外を指す(辿らず消さず)"; fail "root の .work の外を指す symlink: $entry" ;;
      esac
      continue
    fi
    [ -d "$entry" ] || continue
    d="$WORK_REAL/$name"
    if [ -e "$d/_keep" ]; then
      rec "$d" "$(size_of "$d")" 残した "_keep の印が在る(tmp/ も消さぬ)"
      continue
    fi
    if [ -n "$ACTIVE_TXT" ] && grep -qF -- "$name" <<<"$ACTIVE_TXT"; then
      if [ -n "$CLOSING_ACTIVE_TXT" ] && grep -qF -- "$name" <<<"$CLOSING_ACTIVE_TXT"; then
        rec "$d" "$(size_of "$d")" 残した "閉じる cmd の task が assigned / in_progress のまま本文に名が出る(cmd の閉じが早い。task が終われば日数の待ちの走りが拾う)"
      else
        rec "$d" "$(size_of "$d")" 残した "別の cmd の進行中(assigned / in_progress)の task の本文に名が出る"
      fi
      continue
    fi
    if contains_worktree "$d"; then
      process_target "$d" 1
      rec "$d" - 残した "git worktree に登録された路を含む(tmp/ の外は触れず・大きさは量らぬ)"
      continue
    fi
    process_target "$d"
  done < <(find "$WORK" -mindepth 1 -maxdepth 1 -name "cmd${CMD_NUM}_*" -print0 2>/dev/null | sort -z)
}
if [ "$CMD_MODE" -eq 1 ]; then
  sweep_cmd_dirs
  [ "$FAIL" -ne 0 ] && exit 1
  exit 0
fi

# ── 的を巡る ────────────────────────────────────────────────────────────────
while IFS= read -r -d '' entry; do
  name="${entry##*/}"
  if [ -L "$entry" ]; then
    real=$(realpath -- "$entry" 2>/dev/null || echo "")
    case "$real" in
      "$WORK_REAL"/?*) rec "$entry" 0 残した "symlink(辿らず・.work の中を指す)" ;;
      *) rec "$entry" 0 残した "symlink が root の .work の外を指す(辿らず消さず)"; fail "root の .work の外を指す symlink: $entry" ;;
    esac
    continue
  fi
  [ -d "$entry" ] || continue
  d="$WORK_REAL/$name"   # entry は .work 直下の symlink でない dir ゆえ、realpath は WORK_REAL/name に等しい(fork を避ける)
  case "$d" in "$WORK_REAL"/?*) ;; *) rec "$entry" 0 残した "root の .work の外"; fail "root の .work の外: $entry"; continue ;; esac

  # 自動マージの止めの file(STOP)と見張りの記録の置き場は、古さに依らず触れぬ(消えれば、止めたはずの自動マージが動き出す)
  if [ "$name" = "dark" ]; then
    rec "$d" - 残した "自動マージの止めの置き場(的にせぬ)"
    continue
  fi

  # local-scan は dir ごと消さず・固めず、その下の run.* を 1 つずつ判じる
  if [ "$name" = "$LOCAL_SCAN_NAME" ]; then
    sweep_local_scan "$d"
    continue
  fi

  # worktree を含む dir は、古さを調べず・大きさを量らず残す(新旧に依らず残す決まりゆえ、調べても結果は同じ)
  if contains_worktree "$d"; then
    rec "$d" - 残した "git worktree に登録された路を含む(大きさは量らぬ)"
    continue
  fi

  # 新しいか(中の file の更新が N 日以内)。.git の中は見ぬ(clone の pack は本陣と hardlink で共有され、git の操作で刻が変わる)
  young=$(find "$d" -mindepth 1 -name .git -prune -o -type f -mmin "-$MIN" -print -quit 2>/dev/null); frc=$?
  if [ -z "$young" ] && [ "$frc" -ne 0 ]; then
    rec "$d" "$(size_of "$d")" 残した "走査できず(読めぬ所が在り、新しい file が無いと言い切れぬ)"
    continue
  fi
  if [ -z "$young" ]; then
    if [ -z "$(find "$d" -mindepth 1 -name .git -prune -o -type f -print -quit 2>/dev/null)" ] && [ -n "$(find "$d" -maxdepth 0 -mmin "-$MIN" -print -quit 2>/dev/null)" ]; then
      young="dir"
    fi
  fi
  if [ -n "$young" ]; then
    rec "$d" - 残した "新しい(中の更新が ${DAYS} 日以内・大きさは量らぬ)"
    continue
  fi
  # 除く物
  if [ -e "$d/_keep" ]; then
    rec "$d" "$(size_of "$d")" 残した "_keep の印が在る"
    continue
  fi
  if [ -n "$ACTIVE_TXT" ] && grep -qF -- "$name" <<<"$ACTIVE_TXT"; then
    rec "$d" "$(size_of "$d")" 残した "進行中(assigned / in_progress)の task の本文に名が出る"
    continue
  fi
  process_target "$d"
done < <(find "$WORK" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | sort -z)

record_old_sessions

[ "$FAIL" -ne 0 ] && exit 1
exit 0
