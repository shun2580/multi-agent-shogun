#!/bin/bash
# work_archive.sh — 古い .work の dir を週 1 度 D へ固めて移す (cmd_487・殿の命 msg_20261219_factory227 保留 3)
#
# 陣立て(shutsujin_departure.sh)の最後に裏の process として起こす。陣立ては待たぬ。
# 何も消す決まりは持たぬ(消すのは work_gc.sh の役)。.work 直下の古い dir を丸ごと固めて移すだけ。
#
# Usage:
#   bash scripts/work_archive.sh [--days N]
#     --days N   中で一番新しい file の更新が N 日より前の dir だけを的にする(既定 7)。
#
# 旗: config/settings.yaml の features.work_archive (off|on。欄が無い時も空も未知の値も off)。
#   off なら何も読まず書かず(旗の読みの外は)、何も出さずに exit 0。手で打つ時も同じ。
#
# 決して固めぬ .work 直下の dir の名(閉じた一覧・陣の持ち場の dir):
#   dark(ダークのマージの止めの file STOP)・shogun・karo(待ちの task)・install-guided(殿の確かめの記録)
#
# 動き:
#   - nice -n 19・ionice -c3 に自らを落として走る(tar・zstd にも引き継がれる)。
#   - logs/work_gc/.archive.lock の flock で二重に走らぬ。
#   - 前に固め終えた日(logs/work_gc/work_archive.last)から 7 日経っておらねば何もせず抜ける。
#     日を書くのは走りが失敗なく終わった時だけ(失敗や中断の次の陣立てはもう一度走る)。
#   - 固め先が無い・繋がっておらぬ・書けぬ・空きが足りぬ時は固めず fail-loud。
#   - 走りの始めに、前の回が途中で残した仮の名の file(*.work_archive.partial)を消す。
#   - 的を選んだ時と固める直前の 2 度、下の 4 つを確かめる。固めた後、元を消す前にも同じ確かめをする:
#       新しい file が無い・進行中の task の本文に名が出ぬ・worktree の路を含まぬ・_keep が無い
#     上の固めぬ名の一覧に当たる dir は、4 つより先に残す。
#   - 固め先の上に仮の名で書き、zstd -t と tar -tf が通った後に本当の名へ移し、その後に元を消す。
#   - 固める時の tar が終了 1(読む間に変わった)なら固め物を捨てて元を残す(失敗に数えぬ・次の回に固め直す)。
#
# 記録: logs/work_gc/archive_<日時>.tsv(路・大きさ(byte)・した事・理由、末に合計)。
#   失敗した時は dashboard.md の「最終更新」の行の直後に 1 行を書き、次に成功した走りが消す。
#
# 環境変数(試験の差替口):
#   WORK_ARCHIVE_ROOT      root (既定=この script の repo の root)。.work・queue/tasks・config・logs は全てこの下。
#   WORK_ARCHIVE_DEST      固め先 (既定=/mnt/d/archive/work-gc)。在る dir でなければならぬ(作らぬ)。
#   WORK_ARCHIVE_MOUNT     繋がっておらねばならぬ mount 点 (既定=固め先が /mnt/<字>/ の下なら /mnt/<字>、外は無し)。
#   WORK_ARCHIVE_MIN_FREE  的の大きさに上乗せして要る空き(byte・既定 1073741824)。
#
# 終了コード: 0=成功・7 日以内で何もせぬ / 1=失敗 / 2=使い方の誤り / 3=別の走りが動いている
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${WORK_ARCHIVE_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
WORK="$ROOT/.work"
LOG_DIR="$ROOT/logs/work_gc"
STAMP="$LOG_DIR/work_archive.last"
DASHBOARD="$ROOT/dashboard.md"
DEST="${WORK_ARCHIVE_DEST:-/mnt/d/archive/work-gc}"
if [ -n "${WORK_ARCHIVE_MOUNT+x}" ]; then
  MOUNT="$WORK_ARCHIVE_MOUNT"
elif [[ "$DEST" =~ ^(/mnt/[a-z])(/|$) ]]; then
  MOUNT="${BASH_REMATCH[1]}"
else
  MOUNT=""
fi
MIN_FREE="${WORK_ARCHIVE_MIN_FREE:-1073741824}"
INTERVAL_DAYS=7
PARTIAL_SUFFIX=".work_archive.partial"
DAYS=7

die_usage() { echo "work_archive.sh: $*" >&2; echo "Usage: work_archive.sh [--days N]" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --days) shift; [ $# -gt 0 ] || die_usage "--days needs a number"; DAYS="$1" ;;
    --days=*) DAYS="${1#--days=}" ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) die_usage "unknown argument: $1" ;;
  esac
  shift
done
[[ "$DAYS" =~ ^[0-9]+$ ]] || die_usage "--days must be a non-negative integer: $DAYS"
[[ "$MIN_FREE" =~ ^[0-9]+$ ]] || die_usage "WORK_ARCHIVE_MIN_FREE must be a non-negative integer"
MIN=$((DAYS * 1440))

# 旗を読む。on 以外は全て off(work_gc_boot.sh の読みと同じ形)。off なら何も書かずに抜ける。
SETTINGS="$ROOT/config/settings.yaml"
flag=""
if [ -f "$SETTINGS" ]; then
  flag=$(awk '
    /^features:/ { f = 1; next }
    f && /^[^[:space:]#]/ { f = 0 }
    f && /^[[:space:]]+work_archive:/ {
      sub(/^[[:space:]]+work_archive:[[:space:]]*/, "")
      sub(/[[:space:]]*#.*$/, "")
      gsub(/["\047[:space:]]/, "")
      print
      exit
    }
  ' "$SETTINGS" 2>/dev/null)
fi
[ "$flag" = "on" ] || exit 0

# 自らを軽くする(子の tar・zstd にも引き継がれる)
renice -n 19 -p $$ >/dev/null 2>&1 || true
ionice -c3 -p $$ >/dev/null 2>&1 || true

# dashboard.md の失敗の印の差し替え。$1=書く字(空なら印を消す)
dashboard_mark() {
  local text="$1" tmp
  [ -f "$DASHBOARD" ] || return 0
  if [ -z "$text" ] && ! grep -q '^<!-- WORK_ARCHIVE_STATUS_START -->$' "$DASHBOARD"; then
    return 0
  fi
  tmp=$(mktemp "$DASHBOARD.XXXXXX") || return 0
  chmod --reference="$DASHBOARD" "$tmp" 2>/dev/null || true
  awk -v text="$text" '
    function block() {
      print "<!-- WORK_ARCHIVE_STATUS_START -->"
      print "> 🚨 " text
      print "<!-- WORK_ARCHIVE_STATUS_END -->"
      inserted = 1
    }
    /^<!-- WORK_ARCHIVE_STATUS_START -->$/ { in_block = 1; next }
    /^<!-- WORK_ARCHIVE_STATUS_END -->$/ { in_block = 0; next }
    in_block { next }
    {
      print
      if (text != "" && !inserted && $0 ~ /^最終更新/) { print ""; block() }
    }
    END { if (text != "" && !inserted) { print ""; block() } }
  ' "$DASHBOARD" >"$tmp" && mv -f -- "$tmp" "$DASHBOARD"
  return 0
}

if ! mkdir -p "$LOG_DIR"; then
  echo "work_archive.sh: cannot create $LOG_DIR" >&2
  dashboard_mark "work_archive 失敗: 記録の dir を作れぬ $LOG_DIR"
  exit 1
fi
exec 9>"$LOG_DIR/.archive.lock"
flock -n 9 || { echo "work_archive.sh: another run is in progress" >&2; exit 3; }

# ── 週 1 度 ─────────────────────────────────────────────────────────────────
TODAY=$(date +%F)
if [ -f "$STAMP" ]; then
  last=$(head -n 1 -- "$STAMP")
  if [[ "$last" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && last_s=$(date -u -d "$last" +%s 2>/dev/null); then
    age_days=$((($(date -u -d "$TODAY" +%s) - last_s) / 86400))
    # 先の日(時計のずれ)は信じずに走る
    if [ "$age_days" -ge 0 ] && [ "$age_days" -lt "$INTERVAL_DAYS" ]; then
      exit 0
    fi
  fi
fi

# ── 記録 ────────────────────────────────────────────────────────────────────
FAIL=0
SUM_PACK=0; SUM_PACKED=0; SUM_KEEP=0
TSV="$LOG_DIR/archive_$(date +%Y%m%d_%H%M%S).tsv"
[ -e "$TSV" ] && TSV="$LOG_DIR/archive_$(date +%Y%m%d_%H%M%S)_$$.tsv"

clean() { local s="$1"; s="${s//$'\t'/ }"; s="${s//$'\n'/ }"; printf '%s' "$s"; }

rec() { # path bytes action reason
  local path="$1" size="$2" action="$3" reason="$4"
  [[ "$size" =~ ^[0-9]+$ ]] || size=0
  printf '%s\t%s\t%s\t%s\n' "$(clean "$path")" "$size" "$action" "$(clean "$reason")" >>"$TSV"
  case "$action" in
    固めた) SUM_PACK=$((SUM_PACK + size)) ;;
    残した) SUM_KEEP=$((SUM_KEEP + size)) ;;
  esac
  return 0
}

gb() { awk -v b="$1" 'BEGIN { printf "%.2f GB", b / 1073741824 }'; }

finish() {
  local rc=$? state=complete
  [ "$rc" -ne 0 ] && state=incomplete
  {
    printf '合計(固める)\t%s\t-\t%s\n' "$SUM_PACK" "$(gb "$SUM_PACK")"
    printf '合計(固めた後)\t%s\t-\t%s\n' "$SUM_PACKED" "$(gb "$SUM_PACKED")"
    printf '合計(残す)\t%s\t-\t%s\n' "$SUM_KEEP" "$(gb "$SUM_KEEP")"
    printf '# end state=%s exit=%s fail=%s\n' "$state" "$rc" "$FAIL"
  } >>"$TSV"
  echo "work_archive: 固めた $(gb "$SUM_PACK") → $(gb "$SUM_PACKED")・残す $(gb "$SUM_KEEP") exit=$rc"
  case "$rc" in
    0) dashboard_mark "" ;;
    129|130|143) ;; # 中断(陣仕舞い・wsl の停止)。次の回が仮の名を片づけてやり直す
    *) dashboard_mark "work_archive 失敗: $TSV" ;;
  esac
}

printf '# work_archive root=%s dest=%s days=%s started=%s\n' "$ROOT" "$DEST" "$DAYS" "$(date '+%Y-%m-%dT%H:%M:%S%z')" >"$TSV"
printf '路\t大きさ(byte)\tした事\t理由\n' >>"$TSV"
echo "tsv: $TSV"
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

fail() { FAIL=1; echo "work_archive.sh: $*" >&2; }

abort() { # path reason — 固めずに抜ける
  rec "$1" 0 失敗 "$2"
  fail "$2: $1"
  exit 1
}

size_of() { # path → bytes (読めねば 0)
  local s
  s=$(du -sb -- "$1" 2>/dev/null | cut -f1)
  [[ "$s" =~ ^[0-9]+$ ]] || s=0
  printf '%s' "$s"
}

# ── 固め先の確かめ ──────────────────────────────────────────────────────────
if [ -n "$MOUNT" ] && ! mountpoint -q -- "$MOUNT"; then
  abort "$DEST" "固め先の drive が繋がっておらぬ($MOUNT が mount 点でない)"
fi
[ -d "$DEST" ] || abort "$DEST" "固め先の dir が無い"
DEST_REAL=$(realpath -- "$DEST" 2>/dev/null) || abort "$DEST" "固め先を解けぬ"
PROBE="$DEST_REAL/.probe.$$$PARTIAL_SUFFIX"
if ! { : >"$PROBE"; } 2>/dev/null; then
  abort "$DEST" "固め先に書けぬ"
fi
rm -f -- "$PROBE"
for tool in tar zstd; do
  command -v "$tool" >/dev/null 2>&1 || abort "$DEST" "$tool が無い"
done

# 前の回が途中で残した仮の名を消す(lock の内ゆえ、書きかけの走りは他に無い)
while IFS= read -r -d '' p; do
  sz=$(size_of "$p")
  if rm -f -- "$p"; then
    rec "$p" "$sz" 消した "前の回が途中で残した仮の名の file"
  else
    rec "$p" "$sz" 失敗 "仮の名の残りを消せぬ"
    fail "仮の名の残りを消せぬ: $p"
  fi
done < <(find "$DEST_REAL" -mindepth 1 -maxdepth 1 -type f -name "*$PARTIAL_SUFFIX" -print0 2>/dev/null)

if [ ! -d "$WORK" ]; then
  rec "$WORK" 0 残した ".work が無い"
  [ "$FAIL" -eq 0 ] && printf '%s\n' "$TODAY" >"$STAMP"
  exit "$FAIL"
fi
WORK_REAL=$(realpath -- "$WORK" 2>/dev/null) || abort "$WORK" ".work を解けぬ"
if [ -z "$WORK_REAL" ] || [ "$WORK_REAL" = "/" ] || [ "$WORK_REAL" = "${HOME:-/nonexistent}" ]; then
  abort "$WORK" ".work の路が危うい(root か HOME)"
fi
case "$DEST_REAL" in
  "$WORK_REAL"|"$WORK_REAL"/*) abort "$DEST" "固め先が .work の中" ;;
esac

# ── 残すかの確かめ(呼ぶたびに読み直す) ─────────────────────────────────────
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

load_worktrees() {
  local p
  WT_PATHS=(); WT_OK=1
  collect_worktrees "$ROOT"
  [ -f "$ROOT/config/projects.yaml" ] || return 0
  while IFS= read -r p; do
    [ -n "$p" ] && [ -d "$p" ] && collect_worktrees "$p"
  done < <(sed -n 's/^[[:space:]]*path:[[:space:]]*"\{0,1\}\([^"#]*[^"# ]\)[" ]*\(#.*\)\{0,1\}$/\1/p' "$ROOT/config/projects.yaml")
}

# 残すべきなら訳を KEEP_WHY に入れて 0。固めてよければ 1。
KEEP_WHY=""
must_keep() { # dir
  local d="$1" name hit rc p tf st
  name=$(basename -- "$d")
  KEEP_WHY=""

  # 決して固めぬ名(閉じた一覧)。古さに依らぬ: 陣が 7 日以上空けば全ての dir が「古い」になる
  case "$name" in
    dark|shogun|karo|install-guided) KEEP_WHY="陣の持ち場の dir(固めぬ)"; return 0 ;;
  esac

  hit=$(find "$d" ! -type d -mmin "-$MIN" -print -quit 2>/dev/null); rc=$?
  if [ -n "$hit" ]; then KEEP_WHY="新しい(中の更新が ${DAYS} 日以内)"; return 0; fi
  if [ "$rc" -ne 0 ]; then KEEP_WHY="走査できず(新しい file が無いと言い切れぬ)"; return 0; fi
  if [ -z "$(find "$d" ! -type d -print -quit 2>/dev/null)" ] && [ -n "$(find "$d" -maxdepth 0 -mmin "-$MIN" -print -quit 2>/dev/null)" ]; then
    KEEP_WHY="新しい(空の dir の更新が ${DAYS} 日以内)"; return 0
  fi

  load_worktrees
  if [ "$WT_OK" -eq 0 ]; then
    fail "git worktree list が取れぬ repo が在る(worktree を守れぬゆえ固めぬ)"
    KEEP_WHY="git worktree list が取れぬ"; return 0
  fi
  for p in "${WT_PATHS[@]+"${WT_PATHS[@]}"}"; do
    if [ "$p" = "$d" ] || [[ "$p" == "$d"/* ]]; then KEEP_WHY="git worktree に登録された路を含む"; return 0; fi
  done

  if [ -e "$d/_keep" ]; then KEEP_WHY="_keep の印が在る"; return 0; fi

  for tf in "$ROOT"/queue/tasks/*.yaml; do
    [ -f "$tf" ] || continue
    st=$(sed -n 's/^[[:space:]]*status:[[:space:]]*"\{0,1\}\([A-Za-z_]*\).*/\1/p' "$tf" | head -n 1)
    case "$st" in
      assigned|in_progress)
        if grep -qF -- "$name" "$tf"; then
          KEEP_WHY="進行中(assigned / in_progress)の task の本文に名が出る"; return 0
        fi ;;
    esac
  done
  return 1
}

# ── 固める ──────────────────────────────────────────────────────────────────
safe_delete() { # .work の下の dir だけを消す。0=消した
  local p="$1" real
  [ -n "$p" ] && [ ! -L "$p" ] || return 1
  real=$(realpath -- "$p" 2>/dev/null) || return 1
  case "$real" in
    "$WORK_REAL"/?*) ;;
    *) return 1 ;;
  esac
  # Go の module cache は dir が書込禁止で rm が通らぬ。固めの確かめが通った的の中の dir にだけ u+w を足す
  find "$real" -type d ! -perm -u+w -exec chmod u+w -- {} + 2>/dev/null || true
  rm -rf -- "${real:?}" || return 1
  [ ! -e "$real" ]
}

keep_after_failure() { # D size reason tmp
  [ -n "$4" ] && rm -f -- "$4"
  rec "$1" "$2" 失敗 "$3(元を残す)"
  fail "$3: $1"
}

archive_one() { # D
  local d="$1" name sz avail out tmp packed
  name=$(basename -- "$d")

  # 固める直前の確かめ直し(選んだ後に作業が始まることがある)
  if must_keep "$d"; then
    rec "$d" "$(size_of "$d")" 残した "固める直前の確かめで残す: $KEEP_WHY"
    return 0
  fi

  sz=$(size_of "$d")
  avail=$(df -P -B1 -- "$DEST_REAL" 2>/dev/null | awk 'NR==2 {print $4}')
  [[ "$avail" =~ ^[0-9]+$ ]] || abort "$DEST" "固め先の空きを読めぬ"
  if [ "$avail" -lt $((sz + MIN_FREE)) ]; then
    abort "$DEST" "固め先の空きが足りぬ(要 $((sz + MIN_FREE)) byte・空き $avail byte・次の的 $name)"
  fi

  out="$DEST_REAL/$name.tar.zst"
  [ -e "$out" ] && out="$DEST_REAL/$name.$(date +%Y%m%d_%H%M%S).tar.zst"
  [ -e "$out" ] && out="${out%.tar.zst}_$$.tar.zst"
  tmp="$out$PARTIAL_SUFFIX"

  tar -C "$WORK_REAL" -cf - -- "$name" 2>/dev/null | zstd -q -f -o "$tmp" 2>/dev/null
  local pipe_rc=("${PIPESTATUS[@]}")
  # 固める時の tar の終了 1 は「読む間に変わった」。固め物は中身が合わぬゆえ捨て、元を残す(失敗には数えぬ)
  if [ "${pipe_rc[0]}" -eq 1 ] && [ "${pipe_rc[1]}" -eq 0 ]; then
    rm -f -- "$tmp"
    rec "$d" "$sz" 残した "固めている間に変わった(固めた物は捨てた): tar が読む間の変化を知らせた(終了 1)"
    return 0
  fi
  if [ "${pipe_rc[0]}" -ne 0 ] || [ "${pipe_rc[1]}" -ne 0 ]; then
    keep_after_failure "$d" "$sz" "固め(tar か zstd)が失敗" "$tmp"; return 0
  fi
  if ! zstd -t -q -- "$tmp" >/dev/null 2>&1; then
    keep_after_failure "$d" "$sz" "固めた物が壊れておる(zstd -t が失敗)" "$tmp"; return 0
  fi
  if ! tar --zstd -tf "$tmp" >/dev/null 2>&1; then
    keep_after_failure "$d" "$sz" "固めた物が壊れておる(tar -tf が失敗)" "$tmp"; return 0
  fi
  if ! sync -- "$tmp" 2>/dev/null; then
    keep_after_failure "$d" "$sz" "固め先へ書き切れぬ(sync が失敗)" "$tmp"; return 0
  fi
  if [ -e "$out" ] || ! mv -- "$tmp" "$out"; then
    keep_after_failure "$d" "$sz" "仮の名から本当の名へ移せぬ" "$tmp"; return 0
  fi

  # 固めている間に作業が始まっておれば、固めた物は古いゆえ捨てて元を残す
  if must_keep "$d"; then
    rm -f -- "$out"
    rec "$d" "$sz" 残した "固めている間に変わった(固めた物は捨てた): $KEEP_WHY"
    return 0
  fi

  packed=$(stat -c %s -- "$out" 2>/dev/null || echo 0)
  if safe_delete "$d"; then
    SUM_PACKED=$((SUM_PACKED + packed))
    rec "$d" "$sz" 固めた "$out($packed byte)へ固め zstd -t と tar -tf が通った上で元を消した"
  else
    rec "$d" "$sz" 失敗 "固めは $out に在るが元を消し切れぬ"
    fail "元を消し切れぬ: $d"
  fi
}

# ── 的を選ぶ → 固める ───────────────────────────────────────────────────────
TARGETS=()
while IFS= read -r -d '' entry; do
  if [ -L "$entry" ]; then
    rec "$entry" 0 残した "symlink(辿らず)"
    continue
  fi
  [ -d "$entry" ] || continue
  d=$(realpath -- "$entry" 2>/dev/null) || { fail "解けぬ: $entry"; continue; }
  case "$d" in "$WORK_REAL"/?*) ;; *) rec "$entry" 0 残した "root の .work の外"; fail "root の .work の外: $entry"; continue ;; esac
  if must_keep "$d"; then
    rec "$d" "$(size_of "$d")" 残した "$KEEP_WHY"
    continue
  fi
  TARGETS+=("$d")
done < <(find "$WORK_REAL" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | sort -z)

for d in "${TARGETS[@]+"${TARGETS[@]}"}"; do
  [ -d "$d" ] && [ ! -L "$d" ] || continue
  archive_one "$d"
done

[ "$FAIL" -ne 0 ] && exit 1
printf '%s\n' "$TODAY" >"$STAMP"
exit 0
