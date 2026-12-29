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
#     --days N   中で一番新しい file の更新が N 日より前の dir だけを的にする(既定 7)。下の「閉じた cmd の置き場」は日数を待たぬ。
#     --cmd N    cmd を閉じる時の口。的は名が cmd<N> で始まる .work 直下の dir(cmd<N> の直後が数字でない物。cmd53 は
#                cmd530_... に当たらぬ)だけ。cmd<N> が閉じたと確かめられねば何も消さぬ。日数の待ちは無い(--days とは併せられぬ)。
#                その dir の tmp/ は消し(下の「残す写し」は除く)、それ以外は下の「的の中で消す物」の決まりのまま
#                (証拠・_keep・worktree は残す)。
#                _keep の在る dir は tmp/ も含めて何も消さぬ。worktree を含む dir は、worktree を含まぬ tmp/ だけ消す。
#                進行中(assigned / in_progress)の task の本文に名が出る dir は、閉じる cmd 自身の task でも残す
#                (done.sh cmd は配下の task の終わりを見ぬ。閉じが早ければ動く足軽の tmp/ を消しうるゆえ)。
#                閉じる cmd の task が動いたままで残した時は、その旨を tsv に記す(閉じが早かったと気づけるように)。
#                固めず(WORK_GC_ARCHIVE_DIR は見ぬ)・作業木の外の古い session も記さぬ。他の走りが動いていれば最大 120 秒待つ。
#     --place 名   作業 1 件ごとの片づけの口 (cmd_541)。的は .work 直下の 1 つの dir (名は cmd<番号>_<席>[_…]・席は
#                ashigaru1〜7 か gunshi)。いつ呼んでよいか (点検待ちか) は呼び元の scripts/task_gc.py が記録から決める。
#                この口の中でも、次は何も消さぬ: _keep・進行中の task の本文に名が出る・置き場自身が git の写し・
#                中を指す process が在る (/proc が読めぬ時も)。消すのは tmp/ と「的の中で消す物」だけで、置き場の直下の
#                file と置き場の dir 自身は残す。worktree を含む置き場は、worktree を含まぬ tmp/ だけ消す。
#                借り手の走査は長いゆえ、消す直前に席の task・process・見始めた後の変わり(.git の中も)をもう 1 度見て、
#                1 つでも当たればその置き場は何も消さぬ。
#                日数の待ちは無い。固めず、作業木の外の古い session も記さぬ。他の走りが動いていれば最大 60 秒待つ。
#     --daily    陣が動いている間に走らせる日の片づけ (cmd_541)。24 時間の見は置き場ごとでなく、消す物 1 つずつ
#                (tmp/ の直下の 1 つ・写し 1 つ・部品の dir 1 つ) の単位。長く開く cmd の置き場は毎日どこかが変わるゆえ。
#                見は借り手の確かめより前と、消す直前の 2 度。直前の見で 1 つでも新しければ、その置き場は何も消さぬ。
#                名が cmd<番号> で始まる置き場は日数も閉じたかも問わず、tmp/ の直下の物と「的の中で消す物」のうち、
#                中の mtime と ctime がどちらも 24 時間より前の物を消す (名が他の置き場は今の日数の決まりに、この見を足す)。
#                次の置き場は丸ごと残す: _keep・進行中の task の本文に名が出る・名の席 (cmd<番号>_<席>) がその番号の task で
#                動いている (席の名が無い置き場は、どの席でもその番号の task が動いていれば)・中を指す process が在る
#                (/proc が読めぬ時も)・閉じておらぬ cmd の置き場で点検待ちを確かめられぬ (scripts/task_gc.py が無い・
#                読めぬ)。
#                閉じておらぬ cmd の置き場で、その席 (席の名が無ければ全ての席と軍師) に点検の通っていない物が在る時は、
#                24 時間の代わりに 72 時間の見にする (72 時間変わらぬ物は点検を問わず消す)。
#                task・process・点検は消す直前に読み直す。
#                固めぬ (WORK_GC_ARCHIVE_DIR は見ぬ)。--cmd・--place とは併せられぬ。
#     --finished 終わった作業の git の写しの片づけ (cmd_541)。的は .work の中の git の写しだけ (tmp/ や部品は見ぬ)。
#                変更・未 push の commit・stash・remote 無しは、残す理由にせぬ。どの写しが終わった作業の物か (点検・成果の
#                行き先の台帳・残す一覧・初めの 3 回の合格の記し) は scripts/finished_copies.py が判じる。この口は、その
#                判じを通った写しに、次を見て残す: _keep・進行中の task・置き場の席が動いている・中を指す process・
#                外の worktree に中身を貸している・中に登録の worktree が在る・24 時間の内 (か合格の一覧の後) に変わった
#                (.git の中も見る)・中身を借りている写しが残る。消す直前にも見直す。
#                登録の在る worktree は git worktree remove で外し、git が断れば残す。変更か追っていない file が
#                在って断られた時と、部品の形で断られた名指しの写し (config/finished_copies_parts.tsv) だけ、
#                finished_copies.py force-remove が書き出して照らした後に外す
#                (殿の決め factory288 の 3。このscriptは強制の外しを打たない)。
#                --apply でも、旗 features.finished_copies が on で、判じが消してよいと返す時だけ消す。
#
# 読めぬ task の file: queue/tasks/*.yaml の 1 つでも、読めぬ・空・YAML の表として開けぬ時は、どの置き場が名指されておるか
#   分からぬ。どの走りも (見るだけの走りも) 置き場を何も消さず、残した訳を tsv に記す。読めぬ時は 0.3 秒後に 1 度だけ
#   読み直す (書きかけの一瞬)。閉じた cmd の片づけ・日数の走り・--finished は終了 1 (呼び元の失敗の知らせに乗る)。--daily は
#   終了 0 で「# unreadable_task」の行を残し (work_gc_boot.sh が家老へ知らせる)、--place は終了 0 (呼び元の task_gc.py が控え、
#   後で呼び直す)。YAML の開きは python3 の yaml で確かめ、その道具が動かぬ時も消さぬ。
#
# 閉じた cmd の置き場: .work 直下の dir で名が cmd<番号> で始まり、その番号の cmd が閉じた物。閉じた = queue/archive/cmds/
#   cmd_<番号>.yaml にその id が在り、台帳(queue/shogun_to_karo.yaml)に無い。番号が読めぬ・どちらかの file が無い・読めぬ時は
#   閉じたと見ず、下の日数の決まりのまま。閉じた置き場は日数を待たず、tmp/ と「的の中で消す物」を消す(残りは置く)。
#   台帳が空(中身の行が無い=書きかけ)の時も閉じたと見ない。
#   閉じた後に中が変わった置き場は、閉じた扱いをやめて日数の決まりに戻す(--cmd の口では何も消さぬ)。変わった = archive の
#   completed_at より 60 秒を超えて新しい file が 1 つでも在る(.git の中と dir の刻は見ぬ)。completed_at が無い・2 つ以上・
#   読めぬ・先の刻の時と、読めぬ所が在って新しい file が無いと言い切れぬ時も戻す。訳は tsv に記す。
#
# 的: 閉じた cmd の置き場と、.work 直下の dir で中の一番新しい file の更新が N 日より前の物。次は除く(的にせず残す):
#   - git worktree list に登録された路を中に含む dir(本陣と config/projects.yaml の各 repo の worktree list を読む)
#   - queue/tasks/*.yaml で status が assigned / in_progress の task の本文に名が出る dir
#   - _keep という file を置いた dir(殿か陣が「残す」と決めた印)
#   - .work/dark(自動マージの止めの file と見張りの記録の置き場。固める時も触れぬ)
#
# --days より新しい dir(閉じた cmd の置き場を除く)は大きさを量らぬ(cmd_484・陣立てを速くするため)。新しい file を 1 つ見つけた所で走査を打ち切り、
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
#      .git の中と bare の写しの中は、名や形が当たっても 1・2・4 の的にせぬ(枝の名が vendor/… の記録は dir の形を取るため)。
#   2. vulnerability.db を含む dir(grype の DB)。中身が vulnerability.db と grype 自身の付属物
#      (last_update_check・metadata.json・import.json)だけの時に限る。名の一覧で機械で決め、
#      それ以外の物が 1 つでも在れば残して tsv に理由を書く
#   3. git の clone のうち、下の「残す写し」に当たらぬ物。
#   4. Go の部品置き場(module cache)は置き場ごと消す(取り直せば戻る)。Go は中の dir を読み取り専用にするため、
#      消す前の関門を全て通った後に、置き場の中の読み取り専用の dir にだけ書きの許しを付ける(symlink は辿らず、
#      別の file system へは渡らぬ)。置き場と見なす形は is_gomod_store の注。
#
# 残す写し: 消す物の中の git の写し(.git を持つ dir と bare の repo)は、tmp/ の中の物も 1 つずつ見る。次のどれかに
#   当たれば残し、名と訳を tsv に記す。残す写しを含む消し先は丸ごと消さず、写しの外の物だけを消す(消し先自身が
#   写しなら丸ごと残す)。
#   - 変更か追跡外の file が在る・「変更を見ない」印(assume-unchanged / skip-worktree)の付いた file が在る
#   - 別の repo への印(index の 160000 の行)の dir に中身が在る・dir でない・読めぬ(中に .git が無ければ中の file は
#     git status に出ぬゆえ、別に見る。file は開かぬ)
#   - stash が在る・remote に無い commit が在る(reflog にだけ残る物も)
#   - remote が無い・2 つ以上・指し先が .work の中か、もう無い所・読めぬ
#   - .git が file か symlink(worktree や submodule)・消し先の外の worktree に中身を貸している・filter の設定が在る
#     (確かめで外の命令が走るため)・git が読めぬ
#   - 中身(objects)を借りている写しが残る。借り手は .work の中と本陣・登録簿の repo の objects/info/alternates を
#     走査して数える(消し先に写しが在る時だけ、走りに 1 度。node_modules・vendor などの下も見る)。走査が読めぬか
#     時間切れなら、写しは全て残し、訳にどちらか(読めなかった路か、時間切れ)を記す。
#   local-scan の run.* は、この見分けのうち「借りている写しが残る」だけを見る。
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
# 大きさの数え方: どの行も、実に使っている大きさ(割り当ての塊の byte)。見かけの大きさは使わぬ(中身の無い疎な file が
#   大きく出るため)。消した・消す予定の行は、さらに hardlink を除いた実の空き(全ての link が消す物の中に在る物だけ)。
#   ローカルの clone は本陣の pack を hardlink で共有し、du の値は実の空きより大きく出るため。残した行は du -s -B1。
#
# 環境変数(試験のための差替口):
#   WORK_GC_ROOT          root (既定=この script の repo の root)。.work・queue/tasks・config・logs は全てこの下。
#   WORK_GC_SESSIONS_DIR  古い session を記録する置き場 (既定=/tmp/claude-<uid>)。試験で本物を読まぬための口。
#   WORK_GC_SESSION_DAYS  古い session とみなす日数 (既定 3)。
#   WORK_GC_ARCHIVE_DIR   在れば、残った dir をここへ固める (既定=無し)。残す写しを含む dir と、--days より新しい dir は固めず置く。
#   WORK_GC_NO_WAIT       1 なら他の走りを待たず、直ぐ exit 3 (work_gc_boot.sh の裏の陣立ての走りだけが使う)。
#   WORK_GC_NOW           --daily の 24 時間の見の「今」(秒・試験用。ctime は作り置けぬゆえ)。
#   WORK_GC_SCAN_TIMEOUT  借り手の走査の打ち切り秒 (既定 600・--cmd の口は 150)。
#
# 終了コード: 0=成功・1=失敗(消せぬ・固めが通らぬ・root の外・worktree 一覧が取れぬ・task の file が読み切れぬ(--daily と --place を除く)等)・2=使い方の誤り・3=別の走りが動いている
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
PLACE=""
PLACE_MODE=0
DAILY=0
FIN_MODE=0
QUIET_MIN=1440   # --daily: この分の内に変わった物は残す (消す物 1 つずつ)
PLACE_QUIET=$QUIET_MIN
QC_WHY=""
QC_QUIET_MIN=4320   # --daily: 点検が通っていない物の在る置き場は、この分の内に変わった物を残す
NAMED_DIRS=(node_modules vendor .venv venv gocache .next)

die_usage() { echo "work_gc.sh: $*" >&2; echo "Usage: work_gc.sh [--apply] [--days N] | work_gc.sh [--apply] --cmd <番号> | work_gc.sh [--apply] --place <名>" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --days) shift; [ $# -gt 0 ] || die_usage "--days needs a number"; DAYS="$1"; DAYS_GIVEN=1 ;;
    --days=*) DAYS="${1#--days=}"; DAYS_GIVEN=1 ;;
    --cmd) shift; [ $# -gt 0 ] || die_usage "--cmd needs a number"; CMD_NUM="$1" ;;
    --cmd=*) CMD_NUM="${1#--cmd=}" ;;
    --daily) DAILY=1 ;;
    --finished) FIN_MODE=1 ;;
    --place) shift; [ $# -gt 0 ] || die_usage "--place needs a name"; PLACE="$1"; PLACE_MODE=1 ;;
    -h|--help) sed -n '2,/^set -uo pipefail$/{/^set /!p}' "${BASH_SOURCE[0]}"; exit 0 ;;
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
if [ "$PLACE_MODE" -eq 1 ]; then
  [[ "$PLACE" =~ ^cmd[0-9]+_(ashigaru[1-7]|gunshi)(_[A-Za-z0-9._-]+)?$ ]] || die_usage "--place must be cmd<N>_<seat>[_...]: $PLACE"
  [ "$CMD_MODE" -eq 0 ] && [ "$DAYS_GIVEN" -eq 0 ] || die_usage "do not combine --place with --cmd or --days"
  ARCHIVE_DIR=""
  DAYS=0
fi
if [ "$DAILY" -eq 1 ]; then
  [ "$CMD_MODE" -eq 0 ] && [ "$PLACE_MODE" -eq 0 ] || die_usage "do not combine --daily with --cmd or --place"
  ARCHIVE_DIR=""
fi
if [ "$FIN_MODE" -eq 1 ]; then
  [ "$CMD_MODE" -eq 0 ] && [ "$PLACE_MODE" -eq 0 ] && [ "$DAILY" -eq 0 ] && [ "$DAYS_GIVEN" -eq 0 ] ||
    die_usage "do not combine --finished with --cmd, --place, --daily or --days"
  ARCHIVE_DIR=""
fi
MIN=$((DAYS * 1440))
if [ "$PLACE_MODE" -eq 1 ]; then SCAN_TIMEOUT="${WORK_GC_SCAN_TIMEOUT:-600}"
elif [ "$CMD_MODE" -eq 1 ]; then SCAN_TIMEOUT="${WORK_GC_SCAN_TIMEOUT:-150}"; else SCAN_TIMEOUT="${WORK_GC_SCAN_TIMEOUT:-600}"; fi
[[ "$SCAN_TIMEOUT" =~ ^[0-9]+$ ]] || die_usage "WORK_GC_SCAN_TIMEOUT must be a non-negative integer"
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
      declare -F note_unreadable >/dev/null && note_unreadable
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
if [ "${WORK_GC_NO_WAIT:-}" = 1 ]; then
  # 裏の陣立ての走り (work_gc_boot.sh): ここで待つと、呼び手が見直した時刻より後に走り出す
  flock -n 9 || { echo "work_gc.sh: another run is in progress" >&2; FINISHED=1; exit 3; }
elif [ "$PLACE_MODE" -eq 1 ] || [ "$FIN_MODE" -eq 1 ]; then
  flock -w 60 9 || { echo "work_gc.sh: another run is still in progress after 60 s" >&2; FINISHED=1; exit 3; }
elif [ "$CMD_MODE" -eq 1 ]; then
  flock -w 120 9 || { echo "work_gc.sh: another run is still in progress after 120 s" >&2; FINISHED=1; exit 3; }
else
  flock -n 9 || { echo "work_gc.sh: another run is in progress" >&2; FINISHED=1; exit 3; }
fi
START_AT=$(date +%s.%N)   # 見始めた刻。これより後に変わった物が在れば、判じが古いゆえ消さぬ

TSV="$LOG_DIR/$(date +%Y%m%d_%H%M%S).tsv"
[ -e "$TSV" ] && TSV="$LOG_DIR/$(date +%Y%m%d_%H%M%S)_$$.tsv"
DETAIL="${TSV%.tsv}.err.log"
if [ "$CMD_MODE" -eq 1 ]; then
  printf '# work_gc mode=%s root=%s cmd=%s started=%s\n' "$MODE" "$ROOT" "$CMD_NUM" "$(date '+%Y-%m-%dT%H:%M:%S%z')" >"$TSV"
elif [ "$PLACE_MODE" -eq 1 ]; then
  printf '# work_gc mode=%s root=%s place=%s started=%s\n' "$MODE" "$ROOT" "$PLACE" "$(date '+%Y-%m-%dT%H:%M:%S%z')" >"$TSV"
elif [ "$FIN_MODE" -eq 1 ]; then
  printf '# work_gc mode=%s root=%s finished started=%s\n' "$MODE" "$ROOT" "$(date '+%Y-%m-%dT%H:%M:%S%z')" >"$TSV"
else
  printf '# work_gc mode=%s root=%s days=%s%s started=%s\n' "$MODE" "$ROOT" "$DAYS" "$([ "$DAILY" -eq 1 ] && printf ' daily')" "$(date '+%Y-%m-%dT%H:%M:%S%z')" >"$TSV"
fi
printf '路\t大きさ(byte)\tした事\t理由\n' >>"$TSV"
echo "tsv: $TSV"

fail() { FAIL=1; clean "$*"; echo "work_gc.sh: $CLEANED" >&2; }   # 1 件 1 行

size_of() { # path → bytes (読めねば 0)
  local s=""
  read -r s _ < <(du -s -B1 -- "$1" 2>/dev/null)
  [[ "$s" =~ ^[0-9]+$ ]] || s=0
  printf '%s' "$s"
}

# 消した時に実際に空く byte(割り当ての塊 %b × 512・hardlink を除く)。中の物を (device:inode) ごとにまとめ、その inode の
# link の数が「この中で見つかった数」以下の物(=全ての link が消す物の中に在る物)だけ数える。外にも link が在れば空かぬ。
# dir の link の数は子の dir の数ゆえ見ず、dir の塊はいつも数える (残した行の du と揃える)。
real_free() { # path → bytes
  local s n
  if [ -f "$1" ] && [ ! -L "$1" ]; then   # file 1 つは stat 1 度で同じ答 (外にも link が在れば空かぬ)
    read -r n s < <(stat -c '%h %b' -- "$1" 2>/dev/null)
    if [[ "$n" == 1 && "$s" =~ ^[0-9]+$ ]]; then printf '%s' $((s * 512)); else printf 0; fi
    return 0
  fi
  s=$(find "$1" -printf '%y %D:%i %n %b\n' 2>/dev/null | awk '{ c[$2]++; n[$2] = ($1 == "d" ? 1 : $3); b[$2] = $4 } END { t = 0; for (k in c) if (c[k] >= n[k]) t += b[k]; printf "%.0f\n", t * 512 }')
  [[ "$s" =~ ^[0-9]+$ ]] || s=0
  printf '%s' "$s"
}

# ── 作業木の外の古い session を記すだけ(消さぬ・D002) ────────────────────────
# session は SESSIONS_DIR の 2 段目の dir(<作業の dir の名>/<session> と s/<id>)。1 段目の dir は記さぬ。
# -type d は symlink に当たらず、find は 1 段目の symlink も辿らぬ。
record_old_sessions() {
  [ "$CMD_MODE" -eq 1 ] && return 0   # cmd を閉じる時の口は作業木の外を見ぬ
  [ "$PLACE_MODE" -eq 1 ] && return 0
  [ "$FIN_MODE" -eq 1 ] && return 0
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
REPO_GITDIRS=()
collect_worktrees() {
  local repo="$1" out line
  [ -e "$repo/.git" ] || return 0
  [ -d "$repo/.git" ] && REPO_GITDIRS+=("$(realpath -m -- "$repo/.git")")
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

# task の file の本文が YAML の表として開けるか。終了 0=開ける・1=開けぬ・他=確かめる道具が動かぬ
TASK_YAML_PY='
import sys
try:
    import yaml
except Exception:
    sys.exit(3)
try:
    data = yaml.load(sys.stdin.buffer.read(), Loader=getattr(yaml, "CSafeLoader", yaml.SafeLoader))
except Exception:
    sys.exit(1)
sys.exit(0 if isinstance(data, dict) else 1)
'
declare -A TASK_OPENED=()   # 席 → 開けると確かめた本文 (同じ本文は開き直さぬ。subshell の読みも頭の控えを使う)
open_task() { # file 席 → TASK_BODY と TASK_WHY (空=読めて開けた)
  TASK_BODY=""; TASK_WHY=""
  if [ -d "$1" ] || ! { TASK_BODY=$(<"$1"); } 2>/dev/null; then TASK_WHY="file を読めない"; return 0; fi
  [[ "$TASK_BODY" =~ [^[:space:]] ]] || { TASK_WHY="中身が空"; return 0; }
  [ "${TASK_OPENED[$2]-}" != "$TASK_BODY" ] || return 0
  python3 -I -c "$TASK_YAML_PY" <<<"$TASK_BODY" >/dev/null 2>&1
  case $? in
    0) TASK_OPENED[$2]="$TASK_BODY" ;;
    1) TASK_WHY="YAML として開けない" ;;
    *) TASK_WHY="YAML を開く道具が動かない" ;;
  esac
}

# 進行中の task の本文(assigned / in_progress)。--daily と --place は消す直前にもう 1 度読む
read_active_tasks() {
  local tf st pc body seat why line
  local re_st='^[[:space:]]*status:[[:space:]]*"?([A-Za-z_]*)' re_pc='^[[:space:]]*parent_cmd:[[:space:]]*"?([A-Za-z0-9_]*)'
  ACTIVE_TXT=""
  CLOSING_ACTIVE_TXT=""   # ACTIVE_TXT のうち、閉じる cmd 自身(parent_cmd が cmd_<N>)の task の本文(残した理由を分けて記すため)
  ACTIVE_NUMS=" "         # 動いている task の parent_cmd の番号 (前後に空白)
  ACTIVE_SEATS=" "        # 動いている席と番号の組 (" 席:番号 ")
  UNKNOWN_SEATS=" "       # task の file を読み切れぬ席 (読めぬ・status が無いか知らぬ字。書きかけを含む)
  NOCMD_SEATS=" "         # 動いているが parent_cmd が読めぬ席 (どの cmd の置き場も持ち得る)
  UNKNOWN_NOTES=()        # 読み切れぬ席ごとの "席<TAB>訳" (--daily の知らせの元)
  BLIND=""                # 中が分からぬ task の file (読めぬ・空・開けぬ)。在れば、どの置き場も消さぬ
  if [ -d "$ROOT/queue/tasks" ] && { [ ! -r "$ROOT/queue/tasks" ] || [ ! -x "$ROOT/queue/tasks" ]; }; then
    BLIND=" queue/tasks(dir を読めない)"; UNKNOWN_SEATS+="_dir "; UNKNOWN_NOTES+=("_dir"$'\t'"dir を読めない")
  fi
  shopt -s nullglob
  for tf in "$ROOT"/queue/tasks/*.yaml; do
    seat="${tf##*/}"; seat="${seat%.yaml}"
    open_task "$tf" "$seat"
    [ -z "$TASK_WHY" ] || { sleep 0.3; open_task "$tf" "$seat"; }   # 書きかけの一瞬
    if [ -n "$TASK_WHY" ]; then
      BLIND+=" queue/tasks/$seat.yaml($TASK_WHY)"
      UNKNOWN_SEATS+="$seat "; UNKNOWN_NOTES+=("$seat"$'\t'"$TASK_WHY"); continue
    fi
    body="$TASK_BODY"
    st=""
    while IFS= read -r line; do [[ "$line" =~ $re_st ]] && { st="${BASH_REMATCH[1]}"; break; }; done <<<"$body"
    case "$st" in
      assigned|in_progress)
        ACTIVE_TXT+=$'\n'"$body"
        pc=""
        while IFS= read -r line; do [[ "$line" =~ $re_pc ]] && { pc="${BASH_REMATCH[1]}"; break; }; done <<<"$body"
        if [[ "$pc" =~ ^cmd_([0-9]+)$ ]]; then
          ACTIVE_NUMS+="${BASH_REMATCH[1]} "
          ACTIVE_SEATS+="$seat:${BASH_REMATCH[1]} "
        else
          NOCMD_SEATS+="$seat "
        fi
        if [ "$CMD_MODE" -eq 1 ] && [ "$pc" = "cmd_$CMD_NUM" ]; then CLOSING_ACTIVE_TXT+=$'\n'"$body"; fi
        ;;
      # 動いていないと分かる字 (done.sh の終端の字と、止まっている字)
      done|done_with_caveat|superseded*|cancelled*|failed*|idle|blocked*|pending|paused|waiting) ;;
      *) UNKNOWN_SEATS+="$seat "; ACTIVE_TXT+=$'\n'"$body"
         why="status の行が無いか字が読めない"; [ -z "$st" ] || why="知らない status の字($st)"
         UNKNOWN_NOTES+=("$seat"$'\t'"$why") ;;
    esac
  done
  shopt -u nullglob
}
# 残した訳の字。「task の file を読み切れぬ」は task_gc.py が呼び直す訳として読む
blind_why() { printf 'task の file を読み切れぬ(どの置き場が名指されておるか分からぬゆえ、置き場は何も消さぬ):%s' "$BLIND"; }

# 0=この置き場は、席か cmd の task が動いているゆえ残す (訳を標準出力へ)。read_active_tasks の後に呼ぶ。
# task の file を読み切れぬ席が在れば、その席の置き場と、持ち主の席が名で分からぬ置き場を残す
task_holds() { # 置き場の名
  if [ -n "$BLIND" ]; then blind_why; echo; return 0; fi
  if [[ "$1" =~ ^cmd([0-9]+)_(ashigaru[0-9]+|gunshi)(_|$) ]]; then
    if [[ "$ACTIVE_SEATS" == *" ${BASH_REMATCH[2]}:${BASH_REMATCH[1]} "* ]]; then
      echo "置き場の席がこの cmd の task で動いている(本文に名が無くても残す)"; return 0
    fi
    if [[ "$UNKNOWN_SEATS" == *" ${BASH_REMATCH[2]} "* ]]; then echo "置き場の席の task の file を読み切れぬ(残す)"; return 0; fi
    if [[ "$NOCMD_SEATS" == *" ${BASH_REMATCH[2]} "* ]]; then echo "置き場の席が動いているが cmd が読めぬ(残す)"; return 0; fi
    return 1
  fi
  if [[ "$1" =~ ^cmd([0-9]+)([^0-9]|$) ]] && [[ "$ACTIVE_NUMS" == *" ${BASH_REMATCH[1]} "* ]]; then
    echo "同じ cmd の task が動いている(席の名が無い置き場ゆえ残す)"; return 0
  fi
  if [ "$UNKNOWN_SEATS" != " " ]; then
    echo "task の file を読み切れぬ席が在る(持ち主の分からぬ置き場ゆえ残す):${UNKNOWN_SEATS% }"; return 0
  fi
  return 1
}
read_active_tasks
UNKNOWN_AT_START="$UNKNOWN_SEATS"

# --daily の終わりにもう 1 度読み、走りの頭と終わりの両方で読み切れぬ席だけを tsv に「# unreadable_task」の行で記す
# (書きかけの一瞬を知らせぬため)。知らせるのは work_gc_boot.sh。消す判じには使わぬ。
note_unreadable() (
  [ "$DAILY" -eq 1 ] || exit 0
  read_active_tasks
  for n in "${UNKNOWN_NOTES[@]+"${UNKNOWN_NOTES[@]}"}"; do
    seat="${n%%$'\t'*}"
    [[ "$UNKNOWN_AT_START" == *" $seat "* ]] || continue
    printf '# unreadable_task\t%s\t%s\n' "${seat//[^A-Za-z0-9_.-]/_}" "${n#*$'\t'}"
  done
)

# 走査が読めなかった所の訳(find の最初の 1 行)。.git の中は見ぬ
unreadable_why() { # dir
  local e
  e=$(LC_ALL=C find "$1" -name .git -prune -o -false 2>&1 >/dev/null)
  e="${e%%$'\n'*}"
  printf '読めぬ: %s' "${e#find: }"
}

# cmd_<番号> が閉じたか: archive に在り、台帳に無い時だけ 0。どちらかが読めねば、台帳が空なら、閉じたと見ぬ
cmd_closed() { # 番号
  local arch="$ROOT/queue/archive/cmds/cmd_$1.yaml" ledger="$ROOT/queue/shogun_to_karo.yaml" re rc
  re="^[[:space:]]*(-[[:space:]]+)?id:[[:space:]]*[\"']?cmd_$1[\"']?[[:space:]]*(#.*)?\$"
  [ -f "$arch" ] && [ -f "$ledger" ] || return 1
  grep -qE -- "$re" "$arch" 2>/dev/null || return 1
  grep -qvE -- '^[[:space:]]*(#.*)?$' "$ledger" 2>/dev/null || return 1   # 空の台帳は書きかけ
  grep -qE -- "$re" "$ledger" 2>/dev/null; rc=$?
  [ "$rc" -eq 1 ]
}

# 閉じた置き場の中が、閉じた後に変わっておらぬか。0=変わっておらぬ 1=変わったか確かめられぬ(CHANGED_WHY に訳)
CLOSE_MARGIN=60   # 閉じる口が completed_at を書いてから片づけるまでの数秒のずれの幅(秒)
CHANGED_WHY=""
unchanged_since_close() { # dir 番号
  local arch="$ROOT/queue/archive/cmds/cmd_$2.yaml" val at="" newer rc
  CHANGED_WHY=""
  val=$(sed -n -E 's/^(  |- )?completed_at:[[:space:]]*//p' "$arch" 2>/dev/null)
  val="${val%%[[:space:]]#*}"
  val="${val//[\"\' ]/}"
  # date は空や tomorrow も読むゆえ、形を先に見る。2 行以上(改行を含む)は形に当たらぬ
  if [[ "$val" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]+)?)?(Z|[+-][0-9]{2}:?[0-9]{2})?$ ]]; then
    at=$(date -d "$val" +%s 2>/dev/null) || at=""
  fi
  if [ -z "$at" ]; then CHANGED_WHY="閉じた刻(archive の completed_at)が無いか読めぬ"; return 1; fi
  if [ "$at" -gt $(($(date +%s) + CLOSE_MARGIN)) ]; then CHANGED_WHY="閉じた刻(archive の completed_at)が先の刻"; return 1; fi
  local now; now=$(date +%s)   # 今より先の更新の刻は数えず、状態の刻で見る
  newer=$(find "$1" -mindepth 1 -name .git -prune -o ! -type d \( \( ! -newermt "@$now" -newermt "@$((at + CLOSE_MARGIN))" \) -o \( -newermt "@$now" -newerct "@$((at + CLOSE_MARGIN))" \) \) -print -quit 2>/dev/null); rc=$?
  if [ -n "$newer" ]; then CHANGED_WHY="閉じた後に中が変わった(completed_at より新しい file: $newer)"; return 1; fi
  if [ "$rc" -ne 0 ]; then CHANGED_WHY="閉じた後の変化を確かめられぬ($(unreadable_why "$1"))"; return 1; fi
  return 0
}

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
  # 置き場は dir ゆえ、file を消す時は探さぬ
  errs=$({ [ ! -d "$real" ] || unlock_gomod_stores "$real"; rm -rf -- "${real:?}"; } 2>&1); rc=$?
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

# ── git の写し ────────────────────────────────────────────────────────────────
COPIES=()            # 見た写しの路
declare -A KEEP_COPY # 残す写しの路 → 残す訳
KEEP_COPY=()
COPY_SCAN_OK=1       # 写しを探す走査が読み切れたか

under() { [ "$1" = "$2" ] || [[ "$1" == "$2"/* ]]; }   # 路 $1 が $2 自身か中か

is_bare_copy() { [ -f "$1/HEAD" ] && [ -d "$1/objects" ] && [ -d "$1/refs" ]; }

# 路 $2 が bare の写しの中か($1 自身が bare の写しの時も。.git の dir も同じ形ゆえ当たる)。名や形が当たっても消し先にせぬ
in_bare_copy() { # D path
  local cur="${2%/*}"
  while under "$cur" "$1"; do
    is_bare_copy "$cur" && return 0
    cur="${cur%/*}"
  done
  return 1
}

scan_copies() { # 解いた路。FOUND に写しの路。読めぬ所が在れば 1
  local x ok=1
  FOUND=()
  while IFS= read -r -d '' x; do
    case "$x" in
      rc=*) [ "$x" = rc=0 ] || ok=0 ;;
      */.git) FOUND+=("${x%/.git}") ;;
      */HEAD) x="${x%/HEAD}"; is_bare_copy "$x" && FOUND+=("$x") ;;
    esac
  done < <(find "$1" \( -name .git -print0 -prune \) -o \( -type f -name HEAD -print0 \) 2>/dev/null; printf 'rc=%s\0' "$?")
  [ "$ok" -eq 1 ]
}

# 写しの中の git を呼ぶ。git の dir を名指し(壊れた .git で親の repo を読まぬ)、写しの fsmonitor と hook は走らせぬ
gitq() { # 写し git の dir 作業の dir(bare は空) 引数…
  local c="$1" g="$2" w="$3"
  shift 3
  GIT_OPTIONAL_LOCKS=0 git -C "$c" -c core.fsmonitor=false -c core.hooksPath=/dev/null --git-dir="$g" ${w:+"--work-tree=$w"} "$@"
}

# remote の指し先が手元の残らぬ所なら訳を出す(空=よい)
url_reason() { # url 相対の路の起点
  local u="$1" r
  case "$u" in
    "" | *::*) echo "remote の指し先を読めぬ"; return 0 ;;
    file://*) u="${u#file://}" ;;
    *://*) return 0 ;;
    *) [[ "$u" =~ ^[^/]*: ]] && return 0 ;;   # host:path の形
  esac
  [[ "$u" == /* ]] || u="$2/$u"
  r=$(realpath -m -- "$u" 2>/dev/null) || { echo "remote の指し先を読めぬ"; return 0; }
  if under "$r" "$WORK_REAL"; then echo "remote が .work の中を指す"
  elif [ ! -e "$r" ]; then echo "remote の指し先が無い"
  fi
}

# 別の repo への印(index の 160000 の行)の dir は、中に .git が無ければ中の file が status に出ぬ。空の dir と、路が
# 無い時だけ通し、中身が在る・dir でない・読めぬ・一覧が取れぬ時は残す。中の file は開かぬ。
gitlink_reason() { # git の dir 作業の dir → REASON (空=当たらぬ)
  local g="$1" w="$2" rec cur rest part found listed=0
  while IFS= read -r -d '' rec; do
    case "$rec" in
      rc=0) listed=1; continue ;;
      "160000 "*) ;;
      *) continue ;;
    esac
    cur="$w"; rest="${rec#*$'\t'}"
    while [ -n "$rest" ]; do
      [ -x "$cur" ] || { REASON="印だけの dir が読めぬ"; return; }
      part="${rest%%/*}"
      if [ "$rest" = "$part" ]; then rest=""; else rest="${rest#*/}"; fi
      cur="$cur/$part"
      if [ -L "$cur" ] || { [ -e "$cur" ] && [ ! -d "$cur" ]; }; then REASON="印だけの路が dir でない(symlink か file)"; return; fi
      [ -e "$cur" ] || continue 2
    done
    found=$(find "$cur" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null) || { REASON="印だけの dir が読めぬ"; return; }
    [ -z "$found" ] || { REASON="印だけの dir に中身が在る"; return; }
  done < <(gitq "$w" "$g" "$w" ls-files -s -z 2>/dev/null; printf 'rc=%s\0' "$?")
  # 末の rc=0 を読めた時だけ、一覧を読み切ったと見る(途中で切れた字は rc と繋がり、当たらぬ)
  [ "$listed" -eq 1 ] || REASON="印の行の一覧が取れぬ(git ls-files が失敗)"
}

copy_reason() { # 写しの路 → REASON (空=消してよい)
  local c="$1" g w="" out rc name url
  REASON=""
  if [ -L "$c/.git" ]; then REASON=".git が symlink ゆえ確かめず残す"; return; fi
  if [ -f "$c/.git" ]; then REASON="git の clone でない(.git が file=linked worktree か submodule)ゆえ確かめず残す"; return; fi
  if [ -d "$c/.git" ]; then g="$c/.git"; w="$c"; else g="$c"; fi

  # filter は status が外の命令を走らせるゆえ、何より先に見る
  out=$(gitq "$c" "$g" "$w" config --local --includes --get-regexp '^filter\..*\.(clean|process)$' 2>/dev/null); rc=$?
  if [ "$rc" -eq 0 ]; then REASON="filter の設定が在る(確かめで外の命令が走る)"; return; fi
  if [ "$rc" -ne 1 ]; then REASON="git config が失敗(確かめられぬ)"; return; fi

  out=$(gitq "$c" "$g" "$w" remote 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then REASON="git remote が失敗(確かめられぬ)"; return; fi
  if [ -z "$out" ]; then REASON="remote が無い"; return; fi
  if [[ "$out" == *$'\n'* ]]; then REASON="remote が 2 つ以上"; return; fi
  name="$out"
  out=$(gitq "$c" "$g" "$w" remote get-url --all "$name" 2>/dev/null &&
    gitq "$c" "$g" "$w" remote get-url --push --all "$name" 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$out" ]; then REASON="remote の指し先を読めぬ"; return; fi
  while IFS= read -r url; do
    REASON=$(url_reason "$url" "$c")
    [ -z "$REASON" ] || return
  done <<<"$out"

  if [ -n "$w" ]; then
    out=$(gitq "$c" "$g" "$w" status --porcelain --untracked-files=normal --ignore-submodules=none 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then REASON="git status が失敗(確かめられぬ)"; return; fi
    if [ -n "$out" ]; then REASON="変更(git status --porcelain が空でない)"; return; fi
    out=$(gitq "$c" "$g" "$w" ls-files -v 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then REASON="git ls-files が失敗(確かめられぬ)"; return; fi
    if LC_ALL=C grep -q '^[a-zS] ' <<<"$out"; then REASON="「変更を見ない」印の付いた file が在る"; return; fi
    out=$(gitq "$c" "$g" "$w" stash list 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then REASON="git stash list が失敗(確かめられぬ)"; return; fi
    if [ -n "$out" ]; then REASON="stash が在る"; return; fi
    gitlink_reason "$g" "$w"
    [ -z "$REASON" ] || return
  fi
  out=$(gitq "$c" "$g" "$w" rev-list -n 1 --all --reflog --not --remotes 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then REASON="git rev-list が失敗(確かめられぬ)"; return; fi
  if [ -n "$out" ]; then REASON="push しておらぬ commit が在る"; return; fi

  lends_outside "$c" "$g"
}

lends_outside() { # 写しの路 git の dir → 外の worktree に中身を貸しておれば REASON に訳
  local c="$1" g="$2" gd wt
  for gd in "$g"/worktrees/*/gitdir; do
    [ -e "$gd" ] || continue
    wt=""
    IFS= read -r wt 2>/dev/null <"$gd" || true
    if [ -z "$wt" ]; then REASON="worktree の記録を読めぬ"; return; fi
    [[ "$wt" == /* ]] || wt="${gd%/gitdir}/$wt"
    wt=$(realpath -m -- "$wt")
    if [ -e "$wt" ] && ! under "$wt" "$c"; then REASON="外の worktree に中身を貸している"; return; fi
  done
}

judge_copies() { # 解いた路 (FOUND を見分けて COPIES と KEEP_COPY を作る。Go の部品置き場の中は見ぬ)
  local c s skip
  local -a st=()
  COPIES=(); KEEP_COPY=(); COPY_SCAN_OK=1
  scan_copies "$1" || COPY_SCAN_OK=0
  [ "${#FOUND[@]}" -gt 0 ] || return 0
  while IFS= read -r -d '' s; do st+=("$s"); done < <(find_gomod_stores "$1")
  for c in "${FOUND[@]}"; do
    skip=0
    for s in "${st[@]+"${st[@]}"}"; do under "$c" "$s" && skip=1; done
    [ "$skip" -eq 1 ] && continue
    COPIES+=("$c")
    copy_reason "$c"
    [ -z "$REASON" ] && continue
    case "$REASON" in
      "git の clone でない"*) KEEP_COPY["$c"]="$REASON" ;;
      *) if [ -e "$c/.git" ] || [ -L "$c/.git" ]; then KEEP_COPY["$c"]="git の clone を残す: $REASON"
         else KEEP_COPY["$c"]="git の bare の写しを残す: $REASON"; fi ;;
    esac
  done
}

# ── 中身の貸し借り(objects/info/alternates) ──────────────────────────────────
BORROW_SCANNED=0
BORROW_OK=1
BORROW_WHY=""      # 数え切れぬ訳(最初の 1 つ)
BORROW_FILES=()     # alternates の file
BORROW_TARGETS=()   # その行が指す objects の dir (解いた路)

BORROW_UNREAD=()    # 読めぬ路の行(全部。--finished が tsv に写し、家老への文に載せる)
borrow_fail() { BORROW_OK=0; [ -n "$BORROW_WHY" ] || BORROW_WHY="$1"; [[ "$1" != "読めぬ: "* ]] || BORROW_UNREAD+=("${1#読めぬ: }"); }

# 走査の間に路が無くなった回は、何も飛ばさずに走査を最初からやり直す(上限 2 回)。無くなった路は名を替えただけで、借り手は
# 別の所に生きておるかもしれぬため。数え切れたと読むのは、無くなる路が 1 つも無かった回だけ。時間の上限は全部の回の通し。
# 誤りの字はやり直すかどうかにしか使わぬ(読み違えても、借り手を数えたことにはならぬ)。
BORROW_GONE=""      # この回の走査の間に無くなった路(最初の 1 つ)

borrow_gone() { [ -n "$BORROW_GONE" ] || BORROW_GONE="$1"; }

scan_borrowers() {
  [ "$BORROW_SCANNED" -eq 1 ] && return 0
  BORROW_SCANNED=1
  local try left="$SCAN_TIMEOUT" end=$((SECONDS + 10#$SCAN_TIMEOUT))
  for try in 1 2 3; do
    # timeout の 0 は「上限なし」ゆえ、上限の在る走りでは残りを 0 にして渡さぬ
    if [ "$try" -gt 1 ] && [ "$SCAN_TIMEOUT" -gt 0 ]; then
      left=$((end - SECONDS))
      [ "$left" -gt 0 ] || { borrow_fail "時間切れ ${SCAN_TIMEOUT} 秒"; return 0; }
    fi
    BORROW_FILES=(); BORROW_TARGETS=(); BORROW_GONE=""
    borrow_pass "$left"
    [ "$BORROW_OK" -eq 1 ] && [ -n "$BORROW_GONE" ] || return 0
  done
  borrow_fail "走査を 3 回しても、その間に無くなる路が在る: $BORROW_GONE"
}

borrow_pass() { # 打ち切りの秒
  local x f objs line fd err=""
  while IFS= read -r -d '' x; do
    case "$x" in
      err=*) err="${x#err=}"; continue ;;
      rc=0) continue ;;
      rc=124) borrow_fail "時間切れ ${SCAN_TIMEOUT} 秒"; continue ;;
      rc=1)
        # 全部の行が「無い」の時だけやり直す。1 行でもほかの誤りが在れば、数え切れぬ
        [ -n "$err" ] || borrow_fail "読めぬ: find が rc=1 で終わった"
        while IFS= read -r line; do
          case "$line" in
            "") ;;
            *": No such file or directory") borrow_gone "${line#find: }" ;;
            *) borrow_fail "読めぬ: ${line#find: }" ;;
          esac
        done <<<"$err"
        continue ;;
      rc=*) borrow_fail "読めぬ: ${x} ${err#find: }"; continue ;;
      */.git/objects)
        [ -d "$x" ] || { borrow_gone "$x"; continue; }
        f="$x/info/alternates"
        [ -e "$f" ] || { [ -d "$x" ] || borrow_gone "$x"; continue; } ;;
      *)
        f="$x"
        [ -e "$f" ] || { borrow_gone "$f"; continue; } ;;
    esac
    objs="${f%/info/alternates}"
    if [ ! -r "$f" ]; then
      if [ -e "$f" ]; then borrow_fail "読めぬ: $f"; else borrow_gone "$f"; fi
      continue
    fi
    { exec {fd}<"$f"; } 2>/dev/null || { if [ -e "$f" ]; then borrow_fail "読めぬ: $f"; else borrow_gone "$f"; fi; continue; }
    while IFS= read -r line <&"$fd" || [ -n "$line" ]; do
      case "$line" in
        "" | \#*) continue ;;
        \"*) borrow_fail "読めぬ形の行: $f"; continue ;;
      esac
      [[ "$line" == /* ]] || line="$objs/$line"
      BORROW_FILES+=("$f")
      BORROW_TARGETS+=("$(realpath -m -- "$line")")
    done
    exec {fd}<&-
  # fd 3 = 見つけた路。find の誤りの字は別に受け、後に流す
  done < <({
    e=$(LC_ALL=C timeout "$1" find "$WORK_REAL" "${REPO_GITDIRS[@]+"${REPO_GITDIRS[@]}"}" \
      \( -type d -path '*/.git/objects' -prune -print0 \) -o \
      \( -type f -path '*/objects/info/alternates' -print0 \) 2>&1 >&3); rc=$?
    printf 'err=%s\0rc=%s\0' "$e" "$rc"
  } 3>&1)
}

holds_keeper() { # dir: 中(自身は除く)に残す写しが在るか
  local k
  for k in "${!KEEP_COPY[@]}"; do [[ "$k" == "$1"/* ]] && return 0; done
  return 1
}

# HOLDS[dir]=1 は「中(自身は除く)に残す写しが在る」(holds_keeper と同じ答)。KEEP_COPY が決まった後に 1 度だけ作る。
declare -A HOLDS
set_holds() {
  local k a
  HOLDS=()
  for k in "${!KEEP_COPY[@]}"; do
    a="$k"
    while [[ "$a" == */* ]]; do
      a="${a%/*}"
      [ -n "$a" ] && [ -z "${HOLDS[$a]+set}" ] || break
      HOLDS["$a"]=1
    done
  done
}

# CAND_SET は消し先の引き表。keep_lenders の頭で作る (その中では CAND_PATHS は変わらぬ)
declare -A CAND_SET
in_candidates() { # 路: 消し先のどれかの中か(自身を含む)
  local a="$1"
  while [ -n "$a" ]; do
    [ -n "${CAND_SET[$a]+set}" ] && return 0
    [[ "$a" == */* ]] || break
    a="${a%/*}"
  done
  return 1
}

survives() { # 借り手の路: この走りの消し先を消した後も残るか
  local b="$1" k c
  in_candidates "$b" || return 0
  for k in "${!KEEP_COPY[@]}"; do under "$b" "$k" && return 0; done
  for c in "${COPIES[@]+"${COPIES[@]}"}"; do under "$b" "$c" && holds_keeper "$c" && return 0; done
  return 1
}

keep_lenders() { # CAND_PATHS と COPIES を見て、借り手が残る写しを KEEP_COPY に足す
  local c i borrower lender changed=1 any=0
  CAND_SET=()
  for c in "${CAND_PATHS[@]+"${CAND_PATHS[@]}"}"; do CAND_SET["$c"]=1; done
  for c in "${COPIES[@]+"${COPIES[@]}"}"; do in_candidates "$c" && { any=1; break; }; done
  [ "$any" -eq 1 ] || return 0
  scan_borrowers
  if [ "$BORROW_OK" -ne 1 ]; then
    for c in "${COPIES[@]}"; do
      [ -n "${KEEP_COPY[$c]+set}" ] || KEEP_COPY["$c"]="git の写しを残す: 借り手を数え切れぬ($BORROW_WHY)"
    done
    return 0
  fi
  while [ "$changed" -eq 1 ]; do
    changed=0
    for i in "${!BORROW_FILES[@]}"; do
      [ -e "${BORROW_FILES[$i]}" ] || continue   # この走りで借り手が消えた
      lender="${BORROW_TARGETS[$i]%/objects}"; lender="${lender%/.git}"
      borrower="${BORROW_FILES[$i]%/objects/info/alternates}"; borrower="${borrower%/.git}"
      [ "$borrower" = "$lender" ] && continue
      [ -n "${KEEP_COPY[$lender]+set}" ] && continue
      in_candidates "${BORROW_TARGETS[$i]}" || continue
      survives "$borrower" || continue
      KEEP_COPY["$lender"]="git の写しを残す: 中身を借りている写しが残る($borrower)"
      changed=1
    done
  done
}

# 消し先 $1 を、残す写しを避けた形にして OUT_PATHS・OUT_WHY に足す
OUT_PATHS=()
OUT_WHY=()
protect() { # 路 訳
  local x="$1" why="$2" child
  [ -n "${KEEP_COPY[$x]+set}" ] && return 0   # 残す写しそのもの(訳は別に記す)
  if [ -z "${HOLDS[$x]+set}" ]; then
    if [ "$COPY_SCAN_OK" -ne 1 ] && ! find "$x" -name .git -prune -o -false >/dev/null 2>&1; then
      KEPT_NOTES+=("$x"$'\t'"読めぬ所が在り、中に残す写しが無いと言い切れぬ(残す・$(unreadable_why "$x"))")
      return 0
    fi
    OUT_PATHS+=("$x"); OUT_WHY+=("$why")
    return 0
  fi
  if [ -e "$x/.git" ] || is_bare_copy "$x"; then
    KEPT_NOTES+=("$x"$'\t'"中に残す写しが在るゆえ丸ごと残す")
    return 0
  fi
  case "$why" in *"(残す写しは除く)") ;; *) why="$why(残す写しは除く)" ;; esac
  while IFS= read -r -d '' child; do
    if [ -L "$child" ]; then
      KEPT_NOTES+=("$child"$'\t'"残す写しを含む dir の中の symlink(辿らず残す)")
      continue
    fi
    protect "$child" "$why"
  done < <(find "$x" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | sort -z)
}

# 消し先を全て、残す写しを避けた形に直し、残す写しを KEPT_NOTES に記す
protect_candidates() {
  local i k
  keep_lenders
  set_holds
  for k in "${!KEEP_COPY[@]}"; do KEPT_NOTES+=("$k"$'\t'"${KEEP_COPY[$k]}"); done
  OUT_PATHS=(); OUT_WHY=()
  for i in "${!CAND_PATHS[@]}"; do protect "${CAND_PATHS[$i]}" "${CAND_WHY[$i]}"; done
  CAND_PATHS=("${OUT_PATHS[@]+"${OUT_PATHS[@]}"}")
  CAND_WHY=("${OUT_WHY[@]+"${OUT_WHY[@]}"}")
}

# clone $1 の中の $2 を git が無視するか(0=する)。.git が dir の時は名指し(壊れておれば失敗になり、親の repo を読まぬ)
is_ignored() {
  local g=""
  [ -d "$1/.git" ] && g="$1/.git"
  GIT_OPTIONAL_LOCKS=0 git -C "$1" -c core.fsmonitor=false ${g:+"--git-dir=$g"} ${g:+"--work-tree=$1"} check-ignore -q -- "$2" 2>/dev/null
}

collect_candidates() { # D
  local d="$1" x top why rc f other c
  CAND_PATHS=(); CAND_WHY=(); KEPT_NOTES=()
  local -a nexpr=()
  while IFS= read -r -d '' x; do nexpr+=("$x"); done < <(name_expr)

  # 0. Go の部品置き場は置き場ごと(中の vendor 等の候補は dedupe で置き場にまとまる)
  local -a stores=()
  while IFS= read -r -d '' x; do
    in_bare_copy "$d" "$x" && continue
    if top=$(in_clone_top "$d" "$x"); then
      is_ignored "$top" "$x"; rc=$?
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
    in_bare_copy "$d" "$x" && continue
    if top=$(in_clone_top "$d" "$x"); then
      is_ignored "$top" "$x"; rc=$?
      if [ "$rc" -eq 0 ]; then
        CAND_PATHS+=("$x"); CAND_WHY+=("名の dir $(basename -- "$x")(git が無視する・作り直せる)")
      else
        KEPT_NOTES+=("$x"$'\t'"名の dir $(basename -- "$x") だが git の管理下で無視されておらぬか確かめられぬ(残す)")
      fi
    else
      CAND_PATHS+=("$x"); CAND_WHY+=("名の dir $(basename -- "$x")")
    fi
  done < <(find "$d" -mindepth 1 -name .git -prune -o -type d "${nexpr[@]}" -prune -print0 2>/dev/null)

  # 2. vulnerability.db を含む dir(名の dir と .git の中は見ぬ)
  while IFS= read -r -d '' f; do
    x=$(dirname -- "$f")
    in_bare_copy "$d" "$f" && continue
    other=$(find "$x" -mindepth 1 -maxdepth 1 ! \( -name vulnerability.db -o -name last_update_check -o -name metadata.json -o -name import.json \) -print -quit 2>/dev/null)
    if [ -n "$other" ]; then
      KEPT_NOTES+=("$x"$'\t'"vulnerability.db を含む dir だが DB 以外の物が在る(残す): $(basename -- "$other")")
    else
      CAND_PATHS+=("$x"); CAND_WHY+=("vulnerability.db を含む dir(grype の DB)")
    fi
  done < <(find "$d" -mindepth 1 \( "${nexpr[@]}" -o -name .git \) -prune -o -type f -name vulnerability.db -print0 2>/dev/null)

  # 3. git の clone(.git が dir の物だけ・名の dir の中の clone は名の dir の方で消える)
  judge_copies "$d"
  for c in "${COPIES[@]+"${COPIES[@]}"}"; do
    [ -n "${KEEP_COPY[$c]+set}" ] && continue
    [ -d "$c/.git" ] || continue
    [[ "${c#"$d"}/" =~ /(node_modules|vendor|\.venv|venv|gocache|\.next)/ ]] && continue
    CAND_PATHS+=("$c"); CAND_WHY+=("git の clone(変更・stash・未 push の commit が全て無い)")
  done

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
  local -A first=()   # 路 → その路が初めて出た添字 (同じ路が 2 度出た時は添字の小さい方だけ残す)
  local i p a keep
  for i in "${!CAND_PATHS[@]}"; do
    p="${CAND_PATHS[$i]}"
    [ -n "${first[$p]+set}" ] || first["$p"]="$i"
  done
  for i in "${!CAND_PATHS[@]}"; do
    p="${CAND_PATHS[$i]}"; keep=1; a="$p"
    [ "${first[$p]}" = "$i" ] || keep=0
    while [ "$keep" -eq 1 ] && [[ "$a" == */* ]]; do
      a="${a%/*}"
      [ -n "$a" ] || break
      [ -z "${first[$a]+set}" ] || keep=0
    done
    [ "$keep" -eq 1 ] && { np+=("$p"); nw+=("${CAND_WHY[$i]}"); }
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
# tmp/ の候補を直下の 1 つずつに分ける。tmp 自身が写しの時は分けぬ (分けると写しの守りが外れる)。symlink は残す
split_tmp_candidate() { # D
  local t="$1/tmp" i child
  local -a pp=() pw=()
  for i in "${!CAND_PATHS[@]}"; do
    if [ "${CAND_PATHS[$i]}" != "$t" ] || [ -e "$t/.git" ] || [ -L "$t/.git" ] || is_bare_copy "$t"; then
      pp+=("${CAND_PATHS[$i]}"); pw+=("${CAND_WHY[$i]}"); continue
    fi
    while IFS= read -r -d '' child; do
      if [ -L "$child" ]; then KEPT_NOTES+=("$child"$'\t'"tmp の直下の symlink (辿らず残す)"); continue; fi
      pp+=("$child"); pw+=("${CAND_WHY[$i]}")
    done < <(find "$t" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | sort -z)
  done
  CAND_PATHS=("${pp[@]+"${pp[@]}"}"); CAND_WHY=("${pw[@]+"${pw[@]}"}")
}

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
    CAND_PATHS+=("$t")
    if [ "$DAILY" -eq 1 ]; then CAND_WHY+=("使い捨ての tmp/ の中の物(24 時間変わらぬ)")
    elif [ "$PLACE_MODE" -eq 1 ]; then CAND_WHY+=("使い捨ての tmp/(作業 1 件ごとの片づけ)")
    else CAND_WHY+=("使い捨ての tmp/(cmd を閉じる時に消す)"); fi
  fi
}

# --daily の 1 度目の 24 時間の見。借り手の確かめ(protect_candidates)より前に呼ぶ。
# 後に回すと、消し先から外れる新しい写しが「消える借り手」に数えられ、残す写しの貸し手だけが消える。
daily_drop_young() {
  local i p c why="24 時間の内に変わった物(日の片づけは残す)" note=""
  if [ "$PLACE_QUIET" -gt "$QUIET_MIN" ]; then
    why="$QC_WHY ゆえ 72 時間の内に変わった物は残す"
    note="($QC_WHY が 72 時間変わらぬ)"
  fi
  local -a qp=() qw=()
  local -A copyset=()
  for c in "${COPIES[@]+"${COPIES[@]}"}"; do copyset["$c"]=1; done
  young_set "${CAND_PATHS[@]+"${CAND_PATHS[@]}"}"
  for i in "${!CAND_PATHS[@]}"; do
    p="${CAND_PATHS[$i]}"
    if [ -z "${YOUNG[$p]+set}" ]; then qp+=("$p"); qw+=("${CAND_WHY[$i]}$note"); continue; fi
    [ -n "${copyset[$p]+set}" ] && [ -z "${KEEP_COPY[$p]+set}" ] && KEEP_COPY["$p"]="$why"
    [ -n "${KEEP_COPY[$p]+set}" ] || KEPT_NOTES+=("$p"$'\t'"$why")   # 写しは KEEP_COPY の側が記す
  done
  CAND_PATHS=("${qp[@]+"${qp[@]}"}"); CAND_WHY=("${qw[@]+"${qw[@]}"}")
}

# 0=見始めた後に変わった (か読めぬ)。.git の中も見る: 借り手の走査は長く、その間の commit や編集は判じに映らぬ。
# 状態の刻 (ctime) は dir と link 1 本の file だけ見る: 写し同士は .git/objects を hardlink で分け合い、
# この道具が片方を消すと、残る側の file の ctime が動くため (残りが 1 本になる時も在るゆえ .git/objects の file は見ぬ。
# object が増えれば dir の刻が動く)
# 同じ理由で、.git/objects の中の link が 2 本以上の file は、更新の刻も状態の刻も見ぬ: 本陣で commit などをすると git が
# 共有の pack の更新の刻を新しくし、何も変えていない写しが毎日「変わった」と読まれる。link が 1 本の file と dir は見る
# 更新の刻が今より先の file は、更新の刻では変わったと読まぬ (2033 年の file がいつまでも残る)。状態の刻が見始めより後なら
# 変わったと読み、これには link の数と objects の外しを掛けぬ (迷えば残す側)。状態の刻も今より先ならこの式で残る
moved_expr() { # 変わりの見の find の式を EXPR に入れる。[今の刻 (--finished の 24 時間の見が渡す)]
  local now
  now="${1:-${EPOCHREALTIME/,/.}}"   # date を起こさぬ (消し先 1 つごとに呼ぶ)
  EXPR=( ! \( -type f -links +1 -path '*/.git/objects/*' \) \( \( -newermt "@$START_AT" ! -newermt "@$now" \) -o \( -newermt "@$now" -newerct "@$START_AT" \) -o \( \( -type d -o \( -links 1 ! -path '*/.git/objects/*' \) \) -newerct "@$START_AT" \) \) )
}
moved_since_start() { # 路 [今の刻]
  local hit rc
  moved_expr "${2:-}"
  hit=$(find "$1" "${EXPR[@]}" -print -quit 2>/dev/null); rc=$?
  [ -n "$hit" ] || [ "$rc" -ne 0 ]
}

# 物の一覧をまとめて 1 度の find で見る (物ごとに find を起こさぬ)。式に当たった始点の路を BATCH_HIT に入れる。
# find が失敗した束は、1 つずつの口($1)で見直す (どの物が読めぬかは 1 つずつでないと分からぬ)
BATCH_SIZE=500
declare -A BATCH_HIT
batch_find() { # 1 つずつの口 式の前の字の数 式… 路…
  local one="$1" n="$2" x rc
  shift 2
  local -a ex=("${@:1:n}") chunk=()
  shift "$n"
  BATCH_HIT=()
  while [ $# -gt 0 ]; do
    chunk=("${@:1:BATCH_SIZE}"); shift "${#chunk[@]}"
    rc=1
    while IFS= read -r -d '' x; do
      case "$x" in
        rc=*) rc="${x#rc=}" ;;
        *) BATCH_HIT["$x"]=1 ;;
      esac
    done < <(find "${chunk[@]}" "${ex[@]}" -printf '%H\0' 2>/dev/null | LC_ALL=C sort -zu; printf 'rc=%s\0' "$?")
    [ "$rc" = 0 ] && continue
    for x in "${chunk[@]}"; do "$one" "$x" && BATCH_HIT["$x"]=1; done
  done
}
declare -A MOVED
moved_set() { # 路… → MOVED[路] (moved_since_start が 0 の物)
  local k
  MOVED=()
  [ $# -gt 0 ] || return 0
  moved_expr
  batch_find moved_since_start "${#EXPR[@]}" "${EXPR[@]}" "$@"
  for k in "${!BATCH_HIT[@]}"; do MOVED["$k"]=1; done
}

# 消す予定の大きさをまとめて測る (見るだけの走り。消す走りは消す直前に 1 つずつ測る)。数え方は real_free と同じ
declare -A FREE
free_set() { # 路… → FREE[路]
  local x line
  local -a chunk=()
  FREE=()
  for x in "$@"; do [[ "$x" != *$'\n'* ]] || return 0; done   # 改行の在る路は行で分けられぬ (1 つずつ測る)
  while [ $# -gt 0 ]; do
    chunk=("${@:1:BATCH_SIZE}"); shift "${#chunk[@]}"
    for x in "${chunk[@]}"; do FREE["$x"]=0; done
    while IFS= read -r line; do
      FREE["${line#* }"]="${line%% *}"
    done < <(find "${chunk[@]}" -printf '%y %D:%i %n %b %H\n' 2>/dev/null | awk '{ h = $0; sub(/^[^ ]+ [^ ]+ [^ ]+ [^ ]+ /, "", h); k = h SUBSEP $2; c[k]++; n[k] = ($1 == "d" ? 1 : $3); b[k] = $4; at[k] = h } END { for (k in c) if (c[k] >= n[k]) t[at[k]] += b[k]; for (h in t) printf "%.0f %s\n", t[h] * 512, h }')
  done
}

# 0=走りの間に残す決まりが当たった (REASON に訳)。読みは走りの頭と同じ。task の読みは subshell で行い、頭の読みは替えぬ
# (替えると、走りの間に終わった task の置き場が消せる側へ回る)
kept_meanwhile() { # 置き場の dir
  local why
  if [ -e "$1/_keep" ]; then REASON="_keep の印が在る"; return 0; fi
  if why=$(
    read_active_tasks
    if [ -n "$ACTIVE_TXT" ] && [[ "$ACTIVE_TXT" == *"${1##*/}"* ]]; then
      echo "進行中(assigned / in_progress)の task の本文に名が出る"; exit 0
    fi
    task_holds "${1##*/}"
  ); then REASON="$why"; return 0; fi
  return 1
}

process_target() { # D [tmp_only] [closed] [fresh]  (D=.work 直下の dir の解いた路。tmp_only=1 は tmp/ だけを見る=worktree を含む dir。
  #                  closed=1 は閉じた cmd の置き場=tmp/ も的。fresh=1 は --days より新しい=固めぬ)
  local d="$1" tmp_only="${2:-0}" closed="${3:-0}" fresh="${4:-0}" total=0 del_sum=0 i p why sz rc remain
  if [ "$tmp_only" -eq 1 ]; then
    CAND_PATHS=(); CAND_WHY=(); KEPT_NOTES=()
    add_tmp_candidate "$d"
    COPIES=(); KEEP_COPY=(); COPY_SCAN_OK=1
    [ "${#CAND_PATHS[@]}" -gt 0 ] && judge_copies "$d/tmp"
    if [ "$DAILY" -eq 1 ]; then
      split_tmp_candidate "$d"
      daily_quiet_min "$d" || return 0
      daily_drop_young
    fi
    protect_candidates
  else
    total=$(size_of "$d")
    collect_candidates "$d"
    if [ "$closed" -eq 1 ]; then add_tmp_candidate "$d"; add_deep_tmp_candidates "$d"; fi
    if [ "$DAILY" -eq 1 ]; then
      split_tmp_candidate "$d"
      daily_quiet_min "$d" || return 0
      daily_drop_young
    fi
    protect_candidates
    dedupe_candidates
    if [ "$PLACE_MODE" -eq 1 ]; then   # 置き場の dir 自身は、直下の証拠が在るゆえ的にせぬ
      local -a pp=() pw=()
      for i in "${!CAND_PATHS[@]}"; do
        [ "${CAND_PATHS[$i]}" = "$d" ] && continue
        pp+=("${CAND_PATHS[$i]}"); pw+=("${CAND_WHY[$i]}")
      done
      CAND_PATHS=("${pp[@]+"${pp[@]}"}"); CAND_WHY=("${pw[@]+"${pw[@]}"}")
    fi
  fi

  # --daily: 走りは長い。消す直前に、task と process をもう 1 度見る
  if [ "$DAILY" -eq 1 ] && [ "${#CAND_PATHS[@]}" -gt 0 ]; then
    local still
    if ! still=$(place_keep_reason "$d" "${d##*/}"); then
      rec "$d" "$(size_of "$d")" 残した "$still"
      return 0
    fi
    daily_quiet_min "$d" || return 0
    young_set "${CAND_PATHS[@]}"
    for i in "${!CAND_PATHS[@]}"; do
      if [ -n "${YOUNG[${CAND_PATHS[$i]}]+set}" ]; then
        rec "$d" "$(size_of "$d")" 残した "$((PLACE_QUIET / 60)) 時間の見の後に変わった物が在る(借りの判じが古いゆえ今回はこの置き場の何も消さぬ): ${CAND_PATHS[$i]#"$d"/}"
        return 0
      fi
    done
  fi

  # --place: 借り手の走査は長い。消す直前に、席の task と process をもう 1 度見る
  if [ "$PLACE_MODE" -eq 1 ] && [ "${#CAND_PATHS[@]}" -gt 0 ]; then
    local moved
    if ! moved=$(place_keep_reason "$d" "${d##*/}"); then rec "$d" "$(size_of "$d")" 残した "$moved"; return 0; fi
  fi

  # 借り手の走査は長い。消す直前に、見始めた後の変わりを見る (どの走りでも。1 つでも在れば置き場ごと残す)
  moved_set "${CAND_PATHS[@]+"${CAND_PATHS[@]}"}"
  for p in "${CAND_PATHS[@]+"${CAND_PATHS[@]}"}"; do
    if [ -n "${MOVED[$p]+set}" ]; then
      rec "$d" "$(size_of "$d")" 残した "見ている間に変わったか読めぬ (この置き場はこの回は何も消さぬ): ${p#"$d"/}"
      return 0
    fi
  done

  local whole=0
  FREE=()
  [ "$APPLY" -eq 1 ] || free_set "${CAND_PATHS[@]+"${CAND_PATHS[@]}"}"
  for i in "${!CAND_PATHS[@]}"; do
    p="${CAND_PATHS[$i]}"; why="${CAND_WHY[$i]}"
    if [ -n "${FREE[$p]+set}" ]; then sz="${FREE[$p]}"; else sz=$(real_free "$p"); fi
    [ "$p" = "$d" ] && whole=1
    if [ "$APPLY" -eq 1 ]; then
      if [ "$WT_OK" -eq 0 ]; then
        rec "$p" "$sz" 失敗 "worktree 一覧が取れぬゆえ消さず($why)"
        continue
      fi
      # 走査の間に置かれた印と task は、置き場ごと残す
      if kept_meanwhile "$d"; then
        rec "$d" "$(size_of "$d")" 残した "$REASON"
        return 0
      fi
      # 前の物を消している間に変わった物も残す
      if moved_since_start "$p"; then
        rec "$p" "$sz" "残した(内)" "見ている間に変わったか読めぬ"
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
  local did="消した"; [ "$APPLY" -eq 1 ] || did="消す予定"
  if [ "$APPLY" -eq 1 ] && [ "$PLACE_MODE" -eq 0 ] && [ -d "$d" ] && [ -z "$(find "$d" -mindepth 1 -print -quit 2>/dev/null)" ] && [ "${#CAND_PATHS[@]}" -gt 0 ]; then
    # 消した結果、空になった dir を片づける
    if safe_delete "$d"; then rec "$d" 0 消した "中の物を消した結果、空になった dir"; return 0; fi
    clean "$d"; echo "work_gc.sh: 空になった dir を消せなかった(残す): $CLEANED$DETAIL_NOTE" >&2
  fi
  if [ -n "$ARCHIVE_DIR" ] && [ "$APPLY" -eq 1 ] && ( read_active_tasks; [ -n "$BLIND" ] ); then
    rec "$d" "$remain" 残した "task の file を読み切れぬ(走りの間に。固めも消しもせぬ)"
  elif [ -n "$ARCHIVE_DIR" ] && [ "$fresh" -eq 1 ]; then
    rec "$d" "$remain" 残した "閉じた cmd の置き場だが中の更新が ${DAYS} 日以内ゆえ固めず置く"
  elif [ -n "$ARCHIVE_DIR" ] && [ "${#KEEP_COPY[@]}" -gt 0 ]; then
    rec "$d" "$remain" 残した "残す写しを含むゆえ固めず置く"
  elif [ -n "$ARCHIVE_DIR" ]; then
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
    elif [ "$DAILY" -eq 1 ]; then
      rec "$d" "$remain" 残した "日の片づけ: 24 時間変わらぬ tmp/ の中と作り直せる物だけ$did。残りは置く"
    elif [ "$PLACE_MODE" -eq 1 ]; then
      rec "$d" "$remain" 残した "作業 1 件ごとの片づけ: tmp/ と作り直せる物だけ$did。残りは証拠として残す"
    elif [ "$CMD_MODE" -eq 1 ]; then
      rec "$d" "$remain" 残した "cmd を閉じる時の片づけ: tmp/ と作り直せる物だけ$did。残りは証拠として残す"
    elif [ "$closed" -eq 1 ]; then
      rec "$d" "$remain" 残した "閉じた cmd の置き場: tmp/ と作り直せる物だけ$did。残りは証拠として残す"
    else
      rec "$d" "$remain" 残した "古いが消す決まりに当たらず・WORK_GC_ARCHIVE_DIR が無いゆえ固めず"
    fi
  fi
}

# ── 途中で打ち切られた走りの続き ──────────────────────────────
# 巡る順を tsv の「# order」の行に記し、今 見ている置き場の名を logs/work_gc/inflight.<走りの種類> に置く。巡り終えたら
# 空にする。字が残っておれば前の走りはそこで切れた (TERM でも KILL でも残る)。次の走りはその次の置き場から巡り、切れた
# 置き場は最後に回す (同じ所で毎回止まって後ろが片づかぬ形にせぬ)。知らせるのは work_gc_boot.sh。消す判じには使わぬ
INFLIGHT=""
ENTRIES=()
plan_entries() { # 走りの種類 find の式…
  local key="$1" prev="" i e names=""
  shift
  INFLIGHT="$LOG_DIR/inflight.$key"
  ENTRIES=()
  while IFS= read -r -d '' e; do ENTRIES+=("$e"); done < <(find "$WORK" -mindepth 1 -maxdepth 1 "$@" -print0 2>/dev/null | sort -z)
  [ -f "$INFLIGHT" ] && { IFS= read -r prev <"$INFLIGHT" || true; }
  if [ -n "$prev" ]; then
    for i in "${!ENTRIES[@]}"; do
      [ "${ENTRIES[$i]##*/}" = "$prev" ] || continue
      ENTRIES=("${ENTRIES[@]:i+1}" "${ENTRIES[@]:0:i+1}")
      clean "$prev"; printf '# resume\t前の走りが %s で切れた。その次から巡り、そこは最後に回す\n' "$CLEANED" >>"$TSV"
      break
    done
  fi
  for e in "${ENTRIES[@]+"${ENTRIES[@]}"}"; do clean "${e##*/}"; names+=$'\t'"$CLEANED"; done
  printf '# order%s\n' "$names" >>"$TSV"
}
at_entry() { printf '%s\n' "$1" >"$INFLIGHT"; }
entries_done() { [ -z "$INFLIGHT" ] || : >"$INFLIGHT"; }

# ── local-scan の run.* (手元の検査の道具が走るたびに .work/local-scan の下へ溜める) ──────────
# .work/local-scan 自身は消さず・固めず、その下の run.* を 1 つずつ古さで判じる。古い run.* は中身ごと消す
# (走りの出力・clone・tmp だけで、証拠は検査の報告に貼られて残る)。新しい run.* と local-scan 自身は残す。
# 古さは .work 直下の dir と同じ判じ(.git の中の刻は見ぬ)。worktree を含む・_keep・進行中の task の本文に名が出る物は残す。
LOCAL_SCAN_NAME="local-scan"

# dir の古さ: 0=新しい(中の更新が DAYS 日以内) 1=古い 2=走査できぬ
# 「中が $MIN 分の内に変わった」の式を RECENT に入れる。今より先の更新の刻は数えず、状態の刻で見る。
# 残す側へ倒す時: 状態の刻も今より先 (時計が戻った。-cmin は先の刻を新しいと読む)・読めぬ (find の失敗は呼び元が残す)
recent_expr() {
  local now; now=$(date +%s)
  RECENT=( \( \( ! -newermt "@$now" -mmin "-$MIN" \) -o \( -newermt "@$now" -cmin "-$MIN" \) \) )
}

tree_is_young() { # D
  local d="$1" young frc
  recent_expr
  young=$(find "$d" -mindepth 1 -name .git -prune -o -type f "${RECENT[@]}" -print -quit 2>/dev/null); frc=$?
  if [ -z "$young" ] && [ "$frc" -ne 0 ]; then return 2; fi
  if [ -z "$young" ]; then
    if [ -z "$(find "$d" -mindepth 1 -name .git -prune -o -type f -print -quit 2>/dev/null)" ] && [ -n "$(find "$d" -maxdepth 0 "${RECENT[@]}" -print -quit 2>/dev/null)" ]; then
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
      2) rec "$r" "$(size_of "$r")" 残した "走査できず(読めぬ所が在り、新しい file が無いと言い切れぬ・$(unreadable_why "$r"))"; continue ;;
    esac
    if [ -e "$r/_keep" ]; then
      rec "$r" "$(size_of "$r")" 残した "_keep の印が在る"
      continue
    fi
    if [ -n "$ACTIVE_TXT" ] && grep -qF -- "$name" <<<"$ACTIVE_TXT"; then
      rec "$r" "$(size_of "$r")" 残した "進行中(assigned / in_progress)の task の本文に名が出る"
      continue
    fi
    COPIES=(); KEEP_COPY=()
    scan_copies "$r" || { rec "$r" "$(size_of "$r")" 残した "走査できず(中の写しの貸し借りを見られぬ・$(unreadable_why "$r"))"; continue; }
    COPIES=("${FOUND[@]+"${FOUND[@]}"}")
    CAND_PATHS=("$r")
    keep_lenders
    if [ "${#KEEP_COPY[@]}" -gt 0 ]; then
      rec "$r" "$(size_of "$r")" 残した "中の写しの中身を借りている写しが残るか、借り手を数え切れぬ${BORROW_WHY:+($BORROW_WHY)}"
      continue
    fi
    if kept_meanwhile "$r"; then
      rec "$r" "$(size_of "$r")" 残した "$REASON"; continue
    fi
    if [ "$DAILY" -eq 1 ]; then
      local why_used
      if ! why_used=$(process_keep_reason "$r" "local-scan/$name"); then rec "$r" "$(size_of "$r")" 残した "$why_used"; continue; fi
    fi
    if moved_since_start "$r"; then
      rec "$r" "$(size_of "$r")" 残した "見ている間に変わったか読めぬ"; continue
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

# ── cmd を閉じる時: 名が cmd<番号> で始まる dir(番号の直後が数字でない物)だけを見る ───
CMD_NAME_RE="^cmd${CMD_NUM}([^0-9]|$)"
sweep_cmd_dirs() {
  local entry name real d
  plan_entries cmd -name "cmd${CMD_NUM}*"
  for entry in "${ENTRIES[@]+"${ENTRIES[@]}"}"; do
    at_entry "${entry##*/}"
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
    if ! cmd_closed "$CMD_NUM"; then
      rec "$d" "$(size_of "$d")" 残した "cmd_$CMD_NUM が閉じたと確かめられぬ(archive に在り台帳に無い時だけ閉じたと見る)"
      continue
    fi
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
    if ! unchanged_since_close "$d" "$CMD_NUM"; then
      rec "$d" "$(size_of "$d")" 残した "$CHANGED_WHY。この口では消さぬ(後の日数の待ちの走りが判じる)"
      continue
    fi
    if contains_worktree "$d"; then
      process_target "$d" 1 1
      rec "$d" - 残した "git worktree に登録された路を含む(tmp/ の外は触れず・大きさは量らぬ)"
      continue
    fi
    process_target "$d" 0 1
  done
  entries_done
}
# ── 作業 1 件ごとの片づけ (--place): 置き場 1 つだけを見る ───────────────
# 置き場の中 (自身を含む) を指す process の番号を 1 つ出す。0=在る 1=無い 2=確かめられぬ。
# 見るのは cwd・root・exe・開いた file と、引数の中の .work/<名>。自分と親の引数は見ぬ (呼びの字に名が出るため)。
# environ は読まぬ (秘密の値が在るため)。他の利用者の process は読めぬゆえ見ぬ。
PROC_USER_PY='
import os, re, sys
place, name = sys.argv[1], sys.argv[2]
word = re.compile(r"(^|[/=:])\.work/" + re.escape(name) + r"(/|$)")
def inside(p):
    return p == place or p.startswith(place + "/")
mine, pid = set(), os.getpid()
while pid > 1 and pid not in mine:
    mine.add(pid)
    with open("/proc/%d/stat" % pid, "rb") as f:
        pid = int(f.read().rsplit(b")", 1)[1].split()[1])
for n in os.listdir("/proc"):
    if not n.isdigit():
        continue
    base = "/proc/" + n
    links = [base + "/cwd", base + "/root", base + "/exe"]
    try:
        links += [base + "/fd/" + x for x in os.listdir(base + "/fd")]
    except OSError:
        pass
    for link in links:
        try:
            if inside(os.readlink(link)):
                print(n); sys.exit(0)
        except OSError:
            pass
    if int(n) in mine:
        continue
    try:
        with open(base + "/cmdline", "rb") as f:
            args = f.read().split(b"\0")
    except OSError:
        continue
    if any(word.search(a.decode("utf-8", "replace")) or inside(a.decode("utf-8", "replace")) for a in args):
        print(n); sys.exit(0)
sys.exit(1)
'

# 0=この物の中が PLACE_QUIET 分 (既定 24 時間) の内に変わった(か確かめられぬ)。mtime は展げた部品で古いままゆえ ctime も見る。.git の中は見ぬ
young_expr() { # 24 時間の見の find の式を EXPR に入れる (後ろに -print か -printf を置く)
  local now="${WORK_GC_NOW:-}" ref
  [[ "$now" =~ ^[0-9]+$ ]] || now=$(date +%s)
  ref=$((now - PLACE_QUIET * 60))
  # 今より先の更新の刻は数えず、状態の刻で見る (状態の刻も今より先なら -newerct が新しいと読む)
  EXPR=( -name .git -prune -o \( \( -newermt "@$ref" ! -newermt "@$now" \) -o -newerct "@$ref" \) )
}
young_item() { # 路
  local found rc
  young_expr
  found=$(find "$1" "${EXPR[@]}" -print -quit 2>/dev/null); rc=$?
  [ -n "$found" ] || [ "$rc" -ne 0 ]
}
declare -A YOUNG
young_set() { # 路… → YOUNG[路] (young_item が 0 の物)
  local k
  YOUNG=()
  [ $# -gt 0 ] || return 0
  young_expr
  batch_find young_item "${#EXPR[@]}" "${EXPR[@]}" "$@"
  for k in "${!BATCH_HIT[@]}"; do YOUNG["$k"]=1; done
}

# ── 置き場の下の深い tmp/ (直下の tmp/ は add_tmp_candidate が見る) ─────────────────
# 席は <置き場>/<任の名>/tmp の形でも使う。名が tmp の dir を置き場から DEEP_TMP_DEPTH 段まで見る。symlink は辿らず、git の
# 写しと部品の dir と移した証拠 (_evidence) の中には入らぬ。消し先に足すのは tmp の直下の物(tmp の dir 自身は残す)で、守りは直下の tmp/ と同じ
# 所(24 時間・process・task の名・_keep・借り手・worktree・消す直前の見直し)を通る。その上、記録(報告ほか)が名指す物が
# 中に在る直下の物は残す
DEEP_TMP_DEPTH=4
REFS_STATE=""          # 空 = まだ読まぬ / ok / bad
declare -A REF_HOLDS   # .work からの路: 記録が名指す物と、その祖先の dir
load_refs() {
  [ -z "$REFS_STATE" ] || return 0
  local x rc=1
  REF_HOLDS=()
  while IFS= read -r -d '' x; do
    case "$x" in
      rc=*) rc="${x#rc=}" ;;
      ref:?*)
        x="${x#ref:}"; REF_HOLDS["$x"]=1
        while [[ "$x" == */* ]]; do
          x="${x%/*}"
          [ -n "$x" ] && [ -z "${REF_HOLDS[$x]+set}" ] || break
          REF_HOLDS["$x"]=1
        done ;;
    esac
  done < <(TASK_GC_ROOT="$ROOT" PYTHONDONTWRITEBYTECODE=1 timeout 120 python3 -I -B "$ROOT/scripts/task_gc.py" refs 2>/dev/null; printf 'rc=%s\0' "$?")
  REFS_STATE=ok
  [ "$rc" = 0 ] || REFS_STATE=bad
}
add_deep_tmp_candidates() { # D
  local d="$1" t child a why
  if [ -e "$d/.git" ] || [ -L "$d/.git" ] || is_bare_copy "$d"; then return 0; fi
  if [ "$DAILY" -eq 1 ]; then why="深い tmp/ の中の物(24 時間変わらぬ)"
  elif [ "$PLACE_MODE" -eq 1 ]; then why="深い tmp/ の中の物(作業 1 件ごとの片づけ)"
  else why="深い tmp/ の中の物(cmd を閉じる時に消す)"; fi
  while IFS= read -r -d '' t; do
    [ "$t" = "$d/tmp" ] && continue
    if [ -e "$t/.git" ] || [ -L "$t/.git" ] || is_bare_copy "$t"; then continue; fi   # tmp 自身が写し
    in_clone_top "$d" "$t" >/dev/null && continue
    in_bare_copy "$d" "$t" && continue
    if contains_worktree "$t"; then KEPT_NOTES+=("$t"$'\t'"tmp の中に git worktree に登録された路が在るゆえ残す"); continue; fi
    a="$t"
    while [ "$a" != "$d" ] && [ ! -e "$a/_keep" ]; do a="${a%/*}"; done
    if [ "$a" != "$d" ]; then KEPT_NOTES+=("$t"$'\t'"_keep の印が在る"); continue; fi
    load_refs
    if [ "$REFS_STATE" != ok ]; then KEPT_NOTES+=("$t"$'\t'"報告が名指す物を確かめられぬゆえ深い tmp は残す"); continue; fi
    while IFS= read -r -d '' child; do
      if [ -L "$child" ]; then KEPT_NOTES+=("$child"$'\t'"tmp の直下の symlink (辿らず残す)")
      elif [ -e "$child/_keep" ]; then KEPT_NOTES+=("$child"$'\t'"_keep の印が在る")
      elif [ -n "${REF_HOLDS[${child#"$WORK_REAL"/}]+set}" ]; then KEPT_NOTES+=("$child"$'\t'"報告が名指す物が中に在るゆえ残す")
      else CAND_PATHS+=("$child"); CAND_WHY+=("$why"); fi
    done < <(find "$t" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | sort -z)
  done < <(find "$d" -mindepth 1 -maxdepth "$DEEP_TMP_DEPTH" \( -name .git -o -name node_modules -o -name vendor -o -name .venv -o -name venv -o -name gocache -o -name .next -o -name _evidence \) -prune -o -type d -name tmp -prune -print0 2>/dev/null | sort -z)
}

# 日の走りの cmd<番号> の置き場。日数も閉じたかも問わず、物 1 つずつを 24 時間の見に掛ける
daily_cmd_place() { # 解いた路 名
  if [ -e "$1/_keep" ]; then rec "$1" "$(size_of "$1")" 残した "_keep の印が在る"; return 0; fi
  if contains_worktree "$1"; then
    process_target "$1" 1 1
    rec "$1" - 残した "git worktree に登録された路を含む(tmp/ の外は触れず・大きさは量らぬ)"
    return 0
  fi
  process_target "$1" 0 1
}

# 0=使っている process が無い。1=在るか確かめられぬ (訳を標準出力へ)
process_keep_reason() { # 解いた路 .work からの相対の名
  local pid rc
  pid=$(python3 -I -c "$PROC_USER_PY" "$1" "$2" 2>/dev/null); rc=$?
  case "$rc" in
    1) return 0 ;;
    0) echo "開いている process が中を指す(pid $pid)" ;;
    *) echo "開いている process を確かめられぬ(残す)" ;;
  esac
  return 1
}

# 点検待ちの見分け(cmd_541・541g2 の F1)。判じは scripts/task_gc.py が持つ(ここには書かない)。呼び口:
#   task_gc.py waiting <席> <cmd の番号>  終了 0=点検の通っていない物が在る・1=無い・2=使い方の誤り・3=読めない
# 消してよいのは終了 1 で何も出さぬ時だけ(壊れた script も python は終了 1 で終わるが、誤りの字を出す)
# 0=点検待ちの物が無い。1=確かめられぬ (残す)。2=在る。1 と 2 は訳を標準出力へ。閉じた cmd に点検待ちは無い (閉じる時の片づけも問わぬ)
qc_keep_reason() { # 置き場の名
  local num seats seat why rc found="" tool="$ROOT/scripts/task_gc.py"
  if [[ "$1" =~ ^cmd([0-9]+)_(ashigaru[0-9]+|gunshi)(_|$) ]]; then
    num="${BASH_REMATCH[1]}"; seats="${BASH_REMATCH[2]}"
  elif [[ "$1" =~ ^cmd([0-9]+)([^0-9]|$) ]]; then   # 席の名が無い置き場は、全ての席と軍師を問う
    num="${BASH_REMATCH[1]}"; seats="ashigaru1 ashigaru2 ashigaru3 ashigaru4 ashigaru5 ashigaru6 ashigaru7 gunshi"
  else
    return 0
  fi
  cmd_closed "$num" && return 0
  if [ ! -f "$tool" ]; then echo "点検待ちを見分ける道具(scripts/task_gc.py)が無いゆえ残す"; return 1; fi
  for seat in $seats; do
    why=$(TASK_GC_ROOT="$ROOT" PYTHONDONTWRITEBYTECODE=1 timeout 60 python3 -I -B "$tool" waiting "$seat" "$num" 2>&1); rc=$?
    if [ "$rc" -eq 1 ] && [ -z "$why" ]; then continue; fi
    if [ "$rc" -eq 0 ] && [ -n "$why" ]; then clean "$why"; found="${found:-点検が通っていない物が在る($seat $CLEANED)}"; continue; fi
    echo "点検待ちを確かめられぬ(残す・$seat)"
    return 1
  done
  [ -z "$found" ] && return 0
  echo "$found"
  return 2
}

# --daily: この置き場で「変わっていない」と見る分を PLACE_QUIET に置く。1=点検待ちを確かめられぬ (残した と記す)
daily_quiet_min() { # 解いた路
  local rc
  PLACE_QUIET="$QUIET_MIN"; QC_WHY=""
  [ "${#CAND_PATHS[@]}" -gt 0 ] || return 0
  # 使用中の置き場は点検を問わぬ (消す直前の見直しが、使用中の訳を記して丸ごと残す)
  place_keep_reason "$1" "${1##*/}" >/dev/null || return 0
  QC_WHY=$(qc_keep_reason "${1##*/}"); rc=$?
  case "$rc" in
    0) return 0 ;;
    2) PLACE_QUIET="$QC_QUIET_MIN"; return 0 ;;
  esac
  rec "$1" "$(size_of "$1")" 残した "$QC_WHY"
  return 1
}

# 消す直前の見直し (--daily と --place)。0=消してよい。1=残す (訳を標準出力へ)
# task の読みは subshell の中だけで、走りの頭の読みは替えぬ (走りの間に終わった task の置き場が消せる側へ回らぬように)
place_keep_reason() ( # 解いた路 名
  read_active_tasks
  if [ -n "$ACTIVE_TXT" ] && grep -qF -- "$2" <<<"$ACTIVE_TXT"; then
    echo "進行中(assigned / in_progress)の task の本文に名が出る"; return 1
  fi
  task_holds "$2" && return 1
  process_keep_reason "$1" "$2"
)

sweep_place() {
  local d="$WORK_REAL/$PLACE" p
  if [ -L "$WORK/$PLACE" ]; then rec "$d" 0 残した "symlink(辿らず消さず)"; return 0; fi
  [ -d "$d" ] || return 0
  if [ -e "$d/_keep" ]; then rec "$d" "$(size_of "$d")" 残した "_keep の印が在る"; return 0; fi
  if [ -n "$ACTIVE_TXT" ] && grep -qF -- "$PLACE" <<<"$ACTIVE_TXT"; then
    rec "$d" "$(size_of "$d")" 残した "進行中(assigned / in_progress)の task の本文に名が出る"
    return 0
  fi
  if [ -e "$d/.git" ] || [ -L "$d/.git" ] || is_bare_copy "$d"; then
    rec "$d" "$(size_of "$d")" "残した(内)" "置き場自身が git の写し(直下の file が証拠ゆえ丸ごと残す)"
    return 0
  fi
  local why_used
  if ! why_used=$(process_keep_reason "$d" "$PLACE"); then rec "$d" "$(size_of "$d")" "残した(内)" "$why_used"; return 0; fi
  if contains_worktree "$d"; then
    for p in "${WT_PATHS[@]+"${WT_PATHS[@]}"}"; do
      [[ "$p" == "$d"/* ]] && rec "$p" - "残した(内)" "git worktree に登録された路(外さぬ)"
    done
    process_target "$d" 1 1
    return 0
  fi
  process_target "$d" 0 1
}
# ── 終わった作業の写し (--finished) ───────────────────────────────────────────
FIN_TOOL="$SCRIPT_DIR/finished_copies.py"
declare -A FIN_SET=() FIN_REF=() FIN_KIND=() FIN_REPO=() FIN_SIZE=() FIN_CUT=()   # 鍵は写しの解いた路
FIN_BUDGET="${FINISHED_COPIES_BUDGET:-1200}"   # この秒を過ぎたら残りは次の回 (日の走りの打ち切り 1800 秒の内で記録を閉じる)
FIN_T0=$SECONDS
fin_late() { [ $((SECONDS - FIN_T0)) -ge "$FIN_BUDGET" ]; }
declare -A FIN_MARK=() FIN_MARK_AT=()
declare -A FIN_PROC=() FIN_PROC_AT=()                                  # 鍵は置き場の名 (process の見の控え・5 秒まで)
FIN_ORDER=()

fin_py() { FINISHED_COPIES_ROOT="$ROOT" PYTHONDONTWRITEBYTECODE=1 nice -n 19 python3 -I -B "$FIN_TOOL" "$@"; }

# 中を指す process。置き場の単位で見て、当たる置き場だけ写しの単位で見直す
fin_process() { # 写しの路 → REASON
  local d="$1" rel place why
  rel="${d#"$WORK_REAL"/}"; place="${rel%%/*}"
  if [ -z "${FIN_PROC[$place]+set}" ] || [ $((SECONDS - FIN_PROC_AT[$place])) -ge 5 ]; then
    if process_keep_reason "$WORK_REAL/$place" "$place" >/dev/null; then FIN_PROC[$place]=0; else FIN_PROC[$place]=1; fi
    FIN_PROC_AT[$place]=$SECONDS
  fi
  [ "${FIN_PROC[$place]}" -eq 0 ] && return 0
  if ! why=$(process_keep_reason "$d" "$rel"); then REASON="使っている process: $why"; fi
}

# 席が同じ cmd の今の task を動かしている置き場の、前の task の写し (判じの側が選んだ物) の見。
# 席が動いている事は残す訳にせず、_keep・進行中の task の本文の置き場の名・読み切れぬ task は残す
fin_marks() { # 置き場の名 → REASON
  REASON=""
  [ -e "$WORK_REAL/$1/_keep" ] && { REASON="_keep の印が在る"; return; }
  read_active_tasks
  if grep -qF -- "$1" <<<"$ACTIVE_TXT"; then REASON="進行中の task の本文に名が出る"; return; fi
  [ "$UNKNOWN_SEATS" = " " ] || REASON="task の file を読み切れぬ席が在る"
}

# kept_meanwhile の答えを置き場ごとに 5 秒まで控える (写しが数百在る置き場で task の file を写しごとに読み直さぬ)
fin_marked() { # 置き場の名 → REASON
  if [ -z "${FIN_MARK[$1]+set}" ] || [ $((SECONDS - FIN_MARK_AT[$1])) -ge 5 ]; then
    REASON=""
    if kept_meanwhile "$WORK_REAL/$1"; then FIN_MARK[$1]="$REASON"; else FIN_MARK[$1]=""; fi
    FIN_MARK_AT[$1]=$SECONDS
  fi
  REASON="${FIN_MARK[$1]}"
}

fin_hold() { # 写しの路 → REASON (空=消してよい)。一覧の時も、消す直前の見直しも同じ物を通る
  local d="$1" rel place p g=""
  REASON=""
  rel="${d#"$WORK_REAL"/}"; place="${rel%%/*}"
  if [ -L "$d" ] || [ ! -d "$d" ] || [ "$(realpath -- "$d" 2>/dev/null)" != "$d" ]; then REASON="路が変わった: symlink か dir でない"; return; fi
  if [ "${FIN_CUT[$d]:-0}" = 1 ]; then
    fin_marks "$place"
    [ -z "$REASON" ] || { REASON="作業中か残す印: $REASON"; return; }
  else
    fin_marked "$place"
    [ -z "$REASON" ] || { REASON="作業中か残す印: $REASON"; return; }
  fi
  REASON=""
  fin_process "$d"
  [ -z "$REASON" ] || return
  for p in "${WT_PATHS[@]+"${WT_PATHS[@]}"}"; do
    [[ "$p" == "$d"/* ]] && { REASON="中に登録の worktree が在る"; return; }
  done
  if [ "${FIN_KIND[$d]}" = worktree ]; then
    IFS= read -r g <"$d/.git" 2>/dev/null || true
    g="${g#gitdir: }"
    [[ "$g" == /* ]] || g="$d/$g"
    [ -d "$g" ] || { REASON="登録の無い worktree: git の dir が読めぬ"; return; }
  else
    if [ -d "$d/.git" ]; then g="$d/.git"; else g="$d"; fi
    lends_outside "$d" "$g"
    [ -z "$REASON" ] || { REASON="借りている写し: $REASON"; return; }
    g=""
  fi
  local START_AT="${FIN_REF[$d]}"   # この見だけの「見始めた刻」= 24 時間前か、合格の一覧の刻の早い方
  if moved_since_start "$d" "${WORK_GC_NOW:-}" || { [ -n "$g" ] && moved_since_start "$g" "${WORK_GC_NOW:-}"; }; then
    REASON="24 時間の内か一覧の後に変わった (か読めぬ)"
  fi
}

# 路を含む的 (FIN_SET の鍵) を CAND に置く。無ければ空
fin_cand_of() {
  local cur="$1"
  CAND=""
  while [[ "$cur" == "$WORK_REAL"/* ]]; do
    if [ -n "${FIN_SET[$cur]+set}" ]; then CAND="$cur"; return; fi
    cur="${cur%/*}"
  done
}

# 消さぬ借り手の在る写しを的から外す (一覧の見立て。消す直前は fin_borrowed が実の有無で見る)
fin_drop_lenders() {
  local i lender changed=1 c
  [ "${#FIN_SET[@]}" -gt 0 ] || return 0
  scan_borrowers
  if [ "$BORROW_OK" -ne 1 ]; then
    for c in "${BORROW_UNREAD[@]+"${BORROW_UNREAD[@]}"}"; do c="${c%\': *}"; c="${c#\'}"; printf '# unread\t%s\n' "${c//[$'\t\n']/ }" >>"$TSV"; done
    for c in "${!FIN_SET[@]}"; do
      rec "$c" "${FIN_SIZE[$c]}" "残した(内)" "借りている写し: 借り手を数え切れぬ($BORROW_WHY)"
      unset 'FIN_SET[$c]'
    done
    return 0
  fi
  while [ "$changed" -eq 1 ]; do
    changed=0
    for i in "${!BORROW_FILES[@]}"; do
      fin_cand_of "${BORROW_TARGETS[$i]}"; lender="$CAND"
      [ -n "$lender" ] || continue
      under "${BORROW_FILES[$i]}" "$lender" && continue
      fin_cand_of "${BORROW_FILES[$i]}"
      [ -n "$CAND" ] && continue
      rec "$lender" "${FIN_SIZE[$lender]}" "残した(内)" "借りている写し: 中身を借りている写しが残る(${BORROW_FILES[$i]%/objects/info/alternates})"
      unset 'FIN_SET[$lender]'
      changed=1
    done
  done
}

fin_borrowed() { # 写しの路。0=中身を借りている写しが今も在る
  local i
  for i in "${!BORROW_FILES[@]}"; do
    [ -e "${BORROW_FILES[$i]}" ] || continue
    under "${BORROW_TARGETS[$i]}" "$1" && ! under "${BORROW_FILES[$i]}" "$1" && return 0
  done
  return 1
}

fin_delete() { # 写しの路。0=消した 1=残した (記録は中で書く) 2=借り手が在るので後で
  local d="$1" sz err rc
  fin_borrowed "$d" && return 2
  fin_hold "$d"
  if [ -n "$REASON" ]; then rec "$d" "${FIN_SIZE[$d]}" "残した(内)" "$REASON"; return 1; fi
  sz="${FIN_SIZE[$d]}"
  if [ "${FIN_KIND[$d]}" = worktree ]; then
    if err=$(LC_ALL=C GIT_OPTIONAL_LOCKS=0 git -C "${FIN_REPO[$d]}" -c core.hooksPath=/dev/null -c core.fsmonitor=false worktree remove -- "$d" 2>&1) && [ ! -e "$d" ]; then
      rec "$d" "$sz" 消した "終わった作業の worktree (git worktree remove)"; return 0
    fi
    # 移して照らす道へ回すのは 3 つの訳だけ (lock・壊れは残す)。「変更か追っていない file」のほかの 2 つは部品の形で、
    # 道具が名指しの一覧と軍師の記しを見て、当たらぬ写しは残す
    if [ -d "$d" ] && [[ "$err" == *"contains modified or untracked files"* ||
      "$err" == *"working trees containing submodules cannot be moved or removed"* ||
      "$err" == *"failed to run 'git status'"* ]]; then
      local said
      said=$(fin_py force-remove --plan "$FIN_PLAN" --rel "${d#"$WORK_REAL"/}" --closed "$FIN_CLOSED") || said=$'fail\t道具が止まった'
      case "$said" in
        ok$'\t'*) rec "$d" "$sz" 消した "照らしの後に git の強制の外し (force)・書き出し ${said#*$'\t'}"; return 0 ;;
        keep$'\t'*) err="照らしが通らぬ: ${said#*$'\t'}" ;;
        *) rec "$d" "$sz" 失敗 "${said#*$'\t'}"; fail "強制の外しが失敗: $d"; return 1 ;;
      esac
    fi
    rec "$d" "$sz" "残した(内)" "git が worktree の外しを断った: ${err%%$'\n'*}"; return 1
  fi
  safe_delete "$d"; rc=$?
  case "$rc" in
    0) rec "$d" "$sz" 消した "終わった作業の写し"; return 0 ;;
    1) rec "$d" "$sz" 失敗 "root の .work の外か symlink ゆえ消さず"; fail "拒んだ: $d" ;;
    *) rec "$d" "$sz" 失敗 "消せなかった"; fail "消せなかった: $d$DETAIL_NOTE" ;;
  esac
  return 1
}

sweep_finished() {
  local plan mode closed=" " name num rel d c verdict kind repo ref rest place rc
  local -a args=() places=() later=() look=()
  [ "$APPLY" -eq 1 ] || look=(--look)   # --apply の無い走りは、家老・軍師へ便りを出さぬ
  local -A seen=()
  [ -f "$FIN_TOOL" ] || { fail "scripts/finished_copies.py が無い (何も消さぬ)"; return 0; }
  mkdir -p "$ROOT/logs/finished_copies" || { fail "logs/finished_copies を作れぬ"; return 0; }
  plan="$ROOT/logs/finished_copies/.plan.$$"
  FIN_PLAN="$plan"
  while IFS= read -r -d '' name; do
    name="${name##*/}"
    [[ "$name" =~ ^cmd([0-9]+) ]] || continue
    num="${BASH_REMATCH[1]}"
    [[ "$closed" == *" $num "* ]] && continue
    cmd_closed "$num" && closed+="$num "
  done < <(find "$WORK_REAL" -mindepth 1 -maxdepth 1 -type d -name 'cmd*' -print0 2>/dev/null)
  # 対応の表の cmd (置き場の名に cmd が無い物) も、閉じたかを見る
  local map="$ROOT/config/finished_copies_places.tsv"
  [ "$APPLY" -eq 0 ] && [ -n "${FINISHED_COPIES_PLACES:-}" ] && map="$FINISHED_COPIES_PLACES"
  while IFS= read -r num; do
    [[ "$closed" == *" $num "* ]] && continue
    cmd_closed "$num" && closed+="$num "
  done < <([ -f "$map" ] && awk -F'\t' '$2 ~ /^cmd_[0-9]+$/ && !/^#/ { print substr($2, 5) }' "$map" | sort -u)
  args=(plan --out "$plan" --closed "$closed" --tsv "$TSV")
  [ "$APPLY" -eq 1 ] && [ "$WT_OK" -eq 1 ] && args+=(--apply)
  # 別の台帳を読ませるのは見るだけの走りだけ (消す走りは queue/outcomes.tsv)
  [ "$APPLY" -eq 0 ] && [ -n "${FINISHED_COPIES_LEDGER:-}" ] && args+=(--ledger "$FINISHED_COPIES_LEDGER")
  FIN_CLOSED="$closed"
  if ! mode=$(fin_py "${args[@]}"); then fail "finished_copies の判じが失敗 (何も消さぬ)"; return 0; fi
  if [ "$mode" != apply ]; then APPLY=0; MODE=dry-run; fi

  local cut size
  while IFS=$'\t' read -r verdict rel kind repo ref cut size rest; do
    [ "$verdict" = ok ] || continue
    d="$WORK_REAL/$rel"
    FIN_KIND[$d]="$kind"; FIN_REPO[$d]="$repo"; FIN_REF[$d]="$ref"; FIN_CUT[$d]="$cut"; FIN_SIZE[$d]="$size"
    if fin_late; then rec "$d" "${FIN_SIZE[$d]}" "残した(内)" "時間切れ: 次の回で見る"; continue; fi
    fin_hold "$d"
    if [ -n "$REASON" ]; then rec "$d" "${FIN_SIZE[$d]}" "残した(内)" "$REASON"; continue; fi
    FIN_SET[$d]=1
    FIN_ORDER+=("$d")
  done < <(grep -v '^# ' "$plan")
  fin_drop_lenders

  if [ "$APPLY" -eq 0 ]; then
    for d in "${FIN_ORDER[@]+"${FIN_ORDER[@]}"}"; do
      [ -n "${FIN_SET[$d]+set}" ] && rec "$d" "${FIN_SIZE[$d]}" 消す予定 "終わった作業の写し"
    done
  else
    for d in "${FIN_ORDER[@]+"${FIN_ORDER[@]}"}"; do
      rel="${d#"$WORK_REAL"/}"; place="${rel%%/*}"
      [ -n "${seen[$place]+set}" ] || { seen[$place]=1; places+=("$place"); }
    done
    for place in "${places[@]+"${places[@]}"}"; do
      # 消す直前に、記録の判じをもう 1 度通し、証拠を _evidence/ へ写す。返った写しだけを消す
      local -A again=()
      if fin_late; then
        for d in "${FIN_ORDER[@]}"; do
          rel="${d#"$WORK_REAL"/}"
          [ -n "${FIN_SET[$d]+set}" ] && [ "${rel%%/*}" = "$place" ] && rec "$d" "${FIN_SIZE[$d]}" "残した(内)" "時間切れ: 次の回で見る"
        done
        continue
      fi
      while IFS= read -r -d '' rel; do again[$rel]=1; done < <(fin_py recheck --plan "$plan" --place "$place" --closed "$closed")
      for d in "${FIN_ORDER[@]}"; do
        [ -n "${FIN_SET[$d]+set}" ] || continue
        rel="${d#"$WORK_REAL"/}"
        [ "${rel%%/*}" = "$place" ] || continue
        if [ -z "${again[$rel]+set}" ]; then
          rec "$d" "${FIN_SIZE[$d]}" "残した(内)" "直前の見直し: 記録の判じか証拠の写しが通らぬ"
          continue
        fi
        fin_delete "$d"; rc=$?
        [ "$rc" -eq 2 ] && later+=("$d")
      done
      unset again
    done
    # 借り手を先に消した後で、貸し手をもう 1 度 (借り手が残れば貸し手も残す)
    local progress=1
    while [ "$progress" -eq 1 ] && [ "${#later[@]}" -gt 0 ]; do
      progress=0
      local -a rest_list=()
      for d in "${later[@]}"; do
        fin_delete "$d"; rc=$?
        if [ "$rc" -eq 2 ]; then rest_list+=("$d"); else progress=1; fi
      done
      later=("${rest_list[@]+"${rest_list[@]}"}")
    done
    for d in "${later[@]+"${later[@]}"}"; do
      rec "$d" "${FIN_SIZE[$d]}" "残した(内)" "借りている写し: 中身を借りている写しが残る"
    done
  fi
  fin_py finish --plan "$plan" --tsv "$TSV" "${look[@]+"${look[@]}"}" || fail "finished_copies の記録か片づけに失敗が在る"
}
# 走りの頭で task の file が読み切れぬ時は、どの走りも置き場を見ずに残す。的の置き場ごとに訳を 1 行ずつ記す
stop_blind() {
  local why e
  why=$(blind_why)
  if [ "$PLACE_MODE" -eq 1 ]; then
    [ ! -d "$WORK_REAL/$PLACE" ] || rec "$WORK_REAL/$PLACE" - 残した "$why"
  else
    for e in "$WORK_REAL"/*; do
      [ -d "$e" ] || continue
      [ "$CMD_MODE" -eq 0 ] || [[ "${e##*/}" =~ $CMD_NAME_RE ]] || continue
      rec "$e" - 残した "$why"
    done
  fi
  clean "$why"; printf '# stop\t%s\n' "$CLEANED" >>"$TSV"
  # --daily と --place は呼び元が知らせるか呼び直す。他の走りは失敗として終える (黙って止まらぬように)
  if [ "$DAILY" -eq 1 ] || [ "$PLACE_MODE" -eq 1 ]; then echo "work_gc.sh: $CLEANED" >&2; else fail "$why"; fi
}
if [ -n "$BLIND" ]; then
  stop_blind
  [ "$FAIL" -ne 0 ] && exit 1
  exit 0
fi

if [ "$FIN_MODE" -eq 1 ]; then
  sweep_finished
  [ "$FAIL" -ne 0 ] && exit 1
  exit 0
fi
if [ "$PLACE_MODE" -eq 1 ]; then
  sweep_place
  [ "$FAIL" -ne 0 ] && exit 1
  exit 0
fi
if [ "$CMD_MODE" -eq 1 ]; then
  sweep_cmd_dirs
  [ "$FAIL" -ne 0 ] && exit 1
  exit 0
fi

# ── 的を巡る ────────────────────────────────────────────────────────────────
plan_entries "$MODE"
for entry in "${ENTRIES[@]+"${ENTRIES[@]}"}"; do
  name="${entry##*/}"
  at_entry "$name"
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

  # 消した写しから移した証拠 (cmd_541 の --finished が置き場自身の写しを消す時の行き先)。古さに依らず残す
  if [ "$name" = "_evidence" ]; then
    rec "$d" - 残した "移した証拠の置き場(的にせぬ)"
    continue
  fi

  # local-scan は dir ごと消さず・固めず、その下の run.* を 1 つずつ判じる
  if [ "$name" = "$LOCAL_SCAN_NAME" ]; then
    sweep_local_scan "$d"
    continue
  fi

  if [ "$DAILY" -eq 1 ] && [[ "$name" =~ ^cmd[0-9]+([^0-9]|$) ]]; then
    daily_cmd_place "$d" "$name"
    continue
  fi

  # worktree を含む dir は、古さを調べず・大きさを量らず残す(新旧に依らず残す決まりゆえ、調べても結果は同じ)
  if contains_worktree "$d"; then
    rec "$d" - 残した "git worktree に登録された路を含む(大きさは量らぬ)"
    continue
  fi

  # 閉じた cmd の置き場は日数を待たぬ(固める時だけ、新しいかを下で見る)
  closed=0; fresh=0
  if [[ "$name" =~ ^cmd([0-9]+)([^0-9]|$) ]] && cmd_closed "${BASH_REMATCH[1]}"; then
    num="${name#cmd}"; num="${num%%[^0-9]*}"
    if unchanged_since_close "$d" "$num"; then closed=1
    else rec "$d" 0 "残した(内)" "閉じた扱いをやめ日数の決まりで見る: $CHANGED_WHY"
    fi
  fi
  if [ "$closed" -eq 1 ]; then
    if [ -n "$ARCHIVE_DIR" ] && { tree_is_young "$d"; [ $? -ne 1 ]; }; then fresh=1; fi
  else
    # 新しいか(中の file の更新が N 日以内)。.git の中は見ぬ(clone の pack は本陣と hardlink で共有され、git の操作で刻が変わる)
    recent_expr
    young=$(find "$d" -mindepth 1 -name .git -prune -o -type f "${RECENT[@]}" -print -quit 2>/dev/null); frc=$?
    if [ -z "$young" ] && [ "$frc" -ne 0 ]; then
      rec "$d" "$(size_of "$d")" 残した "走査できず(読めぬ所が在り、新しい file が無いと言い切れぬ・$(unreadable_why "$d"))"
      continue
    fi
    if [ -z "$young" ]; then
      if [ -z "$(find "$d" -mindepth 1 -name .git -prune -o -type f -print -quit 2>/dev/null)" ] && [ -n "$(find "$d" -maxdepth 0 "${RECENT[@]}" -print -quit 2>/dev/null)" ]; then
        young="dir"
      fi
    fi
    if [ -n "$young" ]; then
      rec "$d" - 残した "新しい(中の更新が ${DAYS} 日以内・大きさは量らぬ)"
      continue
    fi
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
  process_target "$d" 0 "$closed" "$fresh"
done
entries_done

record_old_sessions

[ "$FAIL" -ne 0 ] && exit 1
exit 0
