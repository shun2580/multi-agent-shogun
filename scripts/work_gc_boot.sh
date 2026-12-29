#!/bin/bash
# work_gc_boot.sh — 陣立て(shutsujin_departure.sh)・cmd の閉じ・日の走りから work_gc.sh を呼ぶ小さな包み (cmd_478)
#
# 旗 config/settings.yaml の features.work_gc (off|on。欄が無い時も空も未知の値も off) が on の時だけ働く。
# 旗が off なら work_gc.sh に一切入らず、何も出さずに exit 0。常に exit 0 で返り、陣立ては止めぬ。
#
# 引数なし (陣立ての口・shutsujin_departure.sh が陣を起こした後に呼ぶ・cmd_544): 片づけを待たぬ。work_gc.sh を
# 呼ぶ時は、この script を --boot-bg で裏に放して 1 行を出してすぐ返る。記録は logs/work_gc/boot.log。
#   - 2:30〜6:00 (Asia/Tokyo) は放さぬ。夜の詰め直し(3〜6 時)は陣の静けさ(scripts/wsl_state.sh: 低い load など)を
#     待つゆえ。走りは打ち切り 1800 秒までゆえ、30 分前からも始めぬ。
#   - 旗 features.work_gc_daily が on: 毎日の走り(schedule-daily の --daily)に任せる。毎日の走りが 24 時間以上
#     成功しておらぬ時だけ、--daily を裏で 1 度走らせる。元は logs/work_gc/daily_ok_at (成功で終わった刻・秒)。
#     印が無い・読めぬ(数でない)・今より先の刻は、走らせる側へ倒す (重なりは錠が防ぎ、余分な 1 度は害が無いため)。
#     今日の印 logs/schedule_daily/work_gc_daily_date も渡すゆえ、走り終えれば今日の毎日の走りは重ねて打たれぬ。
#   - 旗 features.work_gc_daily が off (か欄なし): 陣立てのたびに、裏で片づけだけを 1 度走らせる。陣が動いている
#     間に走るゆえ、形は --apply --daily の守り(24 時間変わらぬ物だけ・使用中と点検待ちは残す)を使う。
#     写しの片づけ・置き去りの拾い・記録の固め・今日の印は、この道では打たぬ (旗が off の毎日の走りを代わらぬ)。
#
# --cmd <番号> (cmd を閉じる時の口。scripts/done.sh cmd が呼ぶ): 同じ旗 features.work_gc が on の時だけ、
# bash scripts/work_gc.sh --apply --cmd <番号> を呼ぶ(名が cmd<番号> で始まるその cmd の置き場だけ・日数の待ち無し)。
# 打ち切りは WORK_GC_TIMEOUT 秒 (既定 1800)。失敗した時は、端末に赤字で警告し、dashboard.md の同じ印に
# 「work_gc 失敗(cmd<番号> を閉じる時): <tsv の路>」を書く。成功した時は、同じ cmd の失敗の印だけを消す
# (陣立ての全体の走りや別の cmd の失敗の印は、一部の走りの成功で消さぬ)。常に exit 0 で返る。
#
# --cmd-detach <番号> (done.sh cmd が呼ぶ口): 上の --cmd を setsid・nice・ionice で裏に放し、記録の路を 1 行出して
# すぐ返る (端末や席が閉じても切れぬ)。出力は logs/work_gc/close_cmd<番号>.log に足す。裏の走りは、他の work_gc が
# 動いていれば WORK_GC_LOCK_WAIT 秒 (既定 3600) まで錠を待ってから始める。失敗は印に加えて家老へ 1 通。成功は記録だけ。
# setsid が無いか記録を書けぬ時は、前で走らせる。WSL の停止などで裏の走りが切れた時は知らせは出ず、残りは日の片づけ
# (--daily。work_gc.sh が、名が cmd<番号> で始まる置き場の 24 時間変わらぬ物を消す) が拾う。
#
# --daily (日の片づけの口。scripts/factory/schedule-daily が裏で呼ぶ・cmd_541): 陣が動いている間に 1 日 1 度走る。
#   - 旗 features.work_gc と features.work_gc_daily が両方 on: work_gc.sh --apply --daily で消す。
#   - 消す旗が揃わず features.kept_copies が on: work_gc.sh --daily で見るだけ(置き去りの一覧の元を作る)。
#   - features.kept_copies が on: 走りの後に scripts/kept_copies.py scan と notify(期限を過ぎた物が在れば家老へ 1 通)。
#   - features.finished_copies が list か on: 上の後に、終わった作業の git の写しの片づけ (work_gc.sh --finished) を走らせる。
#     list は一覧だけ、on は --apply (初めの 3 回は軍師の合格の記しが無ければ一覧で止まる)。失敗は dashboard.md の印と
#     家老の inbox に 1 通と、殿へ ntfy (1 日 1 度)。走り終えた刻は finished_copies.py が記し、26 時間途切れたら
#     schedule-guard が殿へ知らせる。
#     旗 features.outcome_gate も on なら、その前に outcomes.py settle(commit が origin/main に届いた pending の行を
#     main にする)を打ち、数を logs/work_gc/settle.log に足す。
#   - features.log_pack が on: 走りの終わりに scripts/log_pack.py が 7 日より古い logs/work_gc/・logs/finished_copies/ の tsv を
#     固める(上限 120 秒。失敗しても日の走りは止めず、警告の 1 行を出す)。--cmd の道では打たぬ。
#   - どの旗も on でなければ何もせぬ。
#   - nice -n 19・ionice -c3・打ち切り WORK_GC_TIMEOUT 秒(既定 1800。写しの借り手の走査だけで 600 秒まで)。重ねぬ錠は logs/work_gc/.daily.lock と
#     .archive.lock(古い dir を固める走り)。どちらかが握られているか work_gc が別の走り(終了 3)なら、今日の印を
#     書かずに抜ける(次の tick がまた呼ぶ)。
#   - tsv に「# stop」の行が在る走り(task の file が読み切れず何も片づけておらぬ)と、tsv が無い・読めぬ走りは、終了 0 でも
#     下の「成功」に数えぬ。今日の印と家老への知らせは出す。
#   - WORK_GC_STAMP が在れば、走り終えた日(WORK_GC_TODAY)をそこへ書く。失敗した日も書く(毎分やり直さぬ)。
#   - 消す走り(--apply --daily)が成功で終わった時だけ、刻(秒)を logs/work_gc/daily_ok_at に書き、前の失敗の印を
#     dashboard.md から消す (失敗した走りはどちらもせぬ。引数なしの陣立ての口がこの刻で判じる)。
#
# --boot-bg (内の口。引数なしの陣立ての口が裏で放す): 上の --daily と同じ錠と守り。固める走りの錠と他の work_gc の
# 終わりは待ち、待ちを全部終えた後に旗・時刻・成功の刻を見直す (待つ間に毎日の走りが済むか、夜の時間に入れば何もせぬ)。
# 錠が時間内に空かねば走らぬ。終わった写しの片づけの前の待ちも同じで、空かぬか夜の時間に入れば、そこで終える。
# 見直した後は work_gc.sh の中でも待たぬ (WORK_GC_NO_WAIT=1)。その間に他の走りが錠を取れば、そこで終える。
# 今日の印は全部の段を終えた後に書く (途中で終えた日は、毎日の走りがもう 1 度打つ)。
#
# 環境変数(試験の差替口。本番では使わぬ):
#   WORK_GC_ROOT     root (既定=この script の repo の root)。settings.yaml・dashboard.md はこの下。
#   WORK_GC_SCRIPT   呼ぶ script (既定=同じ dir の work_gc.sh)。
#   WORK_GC_TIMEOUT  work_gc.sh の打ち切り秒 (既定 1800)。切れた時は失敗として扱う。
#   WORK_GC_LOCK_WAIT   裏の走り (--cmd-detach) が他の work_gc の終わりを待つ秒 (既定 3600)。
#   WORK_GC_CLOSE_WAIT  1 なら --cmd-detach も前で走らせる。
#   WORK_GC_BOOT_WAIT   1 なら引数なしの口も前で走らせる。
#   WORK_GC_BOOT_NOW    引数なしの口と成功の刻が使う「今」(秒)。
#   WORK_GC_SEND     日の走りの知らせの command。文を $1 で受ける (既定=scripts/inbox_write.sh で家老へ)。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${WORK_GC_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
GC="${WORK_GC_SCRIPT:-$SCRIPT_DIR/work_gc.sh}"
SETTINGS="$ROOT/config/settings.yaml"
DASHBOARD="$ROOT/dashboard.md"
KEPT="$SCRIPT_DIR/kept_copies.py"
CMD_NUM=""
DAILY=0
DETACH=0
BOOT_BG=0
case "${1:-}" in
  --daily) DAILY=1 ;;
  --boot-bg) DAILY=1; BOOT_BG=1 ;;
  --cmd-detach) CMD_NUM="${2:-}"; DETACH=1 ;;
  --cmd) CMD_NUM="${2:-}" ;;
  --cmd=*) CMD_NUM="${1#--cmd=}" ;;
  "") ;;
  *) echo "work_gc_boot.sh: unknown argument: $1" >&2; exit 0 ;;
esac
if [ "${1:-}" = "--cmd" ] || [[ "${1:-}" == --cmd=* ]] || [ "$DETACH" -eq 1 ]; then
  CMD_NUM="${CMD_NUM#cmd_}"
  [[ "$CMD_NUM" =~ ^[0-9]+$ ]] || { echo "work_gc_boot.sh: --cmd needs a number: ${CMD_NUM}" >&2; exit 0; }
  TIMEOUT_SEC="${WORK_GC_TIMEOUT:-1800}"
  [[ "$TIMEOUT_SEC" =~ ^[0-9]+$ ]] || TIMEOUT_SEC=1800
elif [ "$DAILY" -eq 1 ]; then
  TIMEOUT_SEC="${WORK_GC_TIMEOUT:-1800}"
  [[ "$TIMEOUT_SEC" =~ ^[0-9]+$ ]] || TIMEOUT_SEC=1800
else
  TIMEOUT_SEC="${WORK_GC_TIMEOUT:-1800}"
  [[ "$TIMEOUT_SEC" =~ ^[0-9]+$ ]] || TIMEOUT_SEC=1800
fi

# 旗を読む。on 以外は全て off。$1=features の下の名
feature() {
  [ -f "$SETTINGS" ] || return 0
  awk -v key="$1:" '
    /^features:/ { f = 1; next }
    f && /^[^[:space:]#]/ { f = 0 }
    f && /^[[:space:]]+/ && $1 == key {
      sub(/^[[:space:]]+[A-Za-z0-9_]+:[[:space:]]*/, "")
      sub(/[[:space:]]*#.*$/, "")
      gsub(/["\047[:space:]]/, "")
      print
      exit
    }
  ' "$SETTINGS" 2>/dev/null
}
flag=$(feature work_gc)
DAILY_APPLY=0
DAILY_LIST=0
DAILY_FINISHED=""
DAILY_PACK=0
if [ "$DAILY" -eq 1 ]; then
  [ "$(feature log_pack)" = "on" ] && DAILY_PACK=1
  [ "$flag" = "on" ] && [ "$(feature work_gc_daily)" = "on" ] && DAILY_APPLY=1
  [ "$(feature kept_copies)" = "on" ] && DAILY_LIST=1
  case "$(feature finished_copies)" in on) DAILY_FINISHED=on ;; list) DAILY_FINISHED=list ;; esac
else
  [ "$flag" = "on" ] || exit 0
fi

io=()
command -v ionice >/dev/null 2>&1 && io=(ionice -c3)

OK_AT="$ROOT/logs/work_gc/daily_ok_at"
boot_now() {
  if [[ "${WORK_GC_BOOT_NOW:-}" =~ ^[0-9]+$ ]]; then printf '%s\n' "$WORK_GC_BOOT_NOW"; else date +%s; fi
}
# 夜の詰め直しの静けさを壊さぬ時間 (2:30〜5:59)
boot_night() {
  local hm
  hm=$(TZ=Asia/Tokyo date -d "@$(boot_now)" +%H%M) || return 1
  [ "$((10#$hm))" -ge 230 ] && [ "$((10#$hm))" -lt 600 ]
}
# 毎日の走りが 24 時間以上成功しておらねば 0 (訳を出す)。新しければ 1
daily_stale() {
  local at="" now age
  [ -e "$OK_AT" ] || { echo "成功の刻の印が無い"; return 0; }
  IFS= read -r at 2>/dev/null <"$OK_AT" || true
  [[ "$at" =~ ^[0-9]{1,12}$ ]] || { echo "成功の刻の印が読めぬ"; return 0; }
  now=$(boot_now)
  age=$((now - 10#$at))
  [ "$age" -ge 0 ] || { echo "成功の刻の印が今より先"; return 0; }
  [ "$age" -ge 86400 ] || return 1
  echo "最後の成功から $((age / 3600)) 時間"
  return 0
}

# 引数なし = 陣立ての口。片づけは裏に放して、待たずに返る
if [ "$DAILY" -eq 0 ] && [ -z "$CMD_NUM" ]; then
  why="旗 features.work_gc_daily が off"
  if [ "$(feature work_gc_daily)" = "on" ]; then
    why=$(daily_stale) || { echo "🧹 work_gc: 毎日の走りに任せる(24 時間の内に成功している)"; exit 0; }
  fi
  if boot_night; then
    echo "🧹 work_gc: 夜の詰め直しの時間(2:30〜6:00)ゆえ、陣立ての片づけは走らせぬ"
    exit 0
  fi
  log="$ROOT/logs/work_gc/boot.log"
  if [ "${WORK_GC_BOOT_WAIT:-0}" = 1 ]; then
    bash "$SCRIPT_DIR/work_gc_boot.sh" --boot-bg
    exit 0
  fi
  if command -v setsid >/dev/null 2>&1 && mkdir -p "$ROOT/logs/work_gc" 2>/dev/null && { : >>"$log"; } 2>/dev/null &&
    setsid -f nice -n 19 "${io[@]+"${io[@]}"}" bash "$SCRIPT_DIR/work_gc_boot.sh" --boot-bg \
      </dev/null >>"$log" 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-; then
    echo "🧹 work_gc: 片づけを裏で走らせた(${why})。記録: $log"
  else
    echo "🧹 work_gc: 裏に放せぬゆえ走らせぬ(${why})。毎日の走りに任せる" >&2
  fi
  exit 0
fi

# 裏に放された陣立ての走り。旗と時刻と成功の刻を見直す。$1 が無ければ 0 = 走ってよい
boot_still_wanted() {
  [ "$flag" = "on" ] || return 1
  ! boot_night || return 1
  [ "$(feature work_gc_daily)" != "on" ] || daily_stale >/dev/null
}
if [ "$BOOT_BG" -eq 1 ]; then
  echo "work_gc(陣立て): $(date '+%Y-%m-%dT%H:%M:%S%:z')"
  boot_still_wanted || { echo "work_gc(陣立て): 走らせる訳が無くなった(旗・時刻・成功の刻)"; exit 0; }
  if [ "$(feature work_gc_daily)" = "on" ]; then
    # 毎日の走りの代わり。今日の印も書く
    if [ -z "${WORK_GC_STAMP:-}" ] && mkdir -p "$ROOT/logs/schedule_daily" 2>/dev/null; then
      WORK_GC_STAMP="$ROOT/logs/schedule_daily/work_gc_daily_date"
      WORK_GC_TODAY="${WORK_GC_TODAY:-$(TZ=Asia/Tokyo date -d "@$(boot_now)" +%F)}"
    fi
  else
    # 片づけだけ。今日の印は書かぬ(旗が off の毎日の走りの、写しの片づけなどを止めぬため)
    DAILY_APPLY=1; DAILY_LIST=0; DAILY_FINISHED=""; DAILY_PACK=0; WORK_GC_STAMP=""
  fi
fi

# 閉じる手から切り離す。放せぬ時は下へ落ちて前で走る
if [ "$DETACH" -eq 1 ]; then
  log="$ROOT/logs/work_gc/close_cmd${CMD_NUM}.log"
  if [ "${WORK_GC_CLOSE_WAIT:-0}" != 1 ] && command -v setsid >/dev/null 2>&1 &&
    mkdir -p "$ROOT/logs/work_gc" 2>/dev/null && { : >>"$log"; } 2>/dev/null &&
    WORK_GC_CLOSE_BG=1 setsid -f nice -n 19 "${io[@]+"${io[@]}"}" bash "$SCRIPT_DIR/work_gc_boot.sh" --cmd "$CMD_NUM" \
      </dev/null >>"$log" 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-; then
    echo "🧹 work_gc: cmd${CMD_NUM} の片づけを裏で走らせた。記録: $log"
    exit 0
  fi
fi

# 他の work_gc (logs/work_gc/.lock) が終わるまで最大 $1 秒待つ。錠は持たずに返る (取るのは work_gc.sh)。
# 時間内に空かねば 1 (見直すのは裏の陣立ての走りだけ)
gc_lock_wait() {
  local sec="$1"
  [ "$sec" -gt 0 ] || sec=0
  mkdir -p "$ROOT/logs/work_gc" 2>/dev/null || return 0
  ( flock -w "$sec" 9 ) 9>>"$ROOT/logs/work_gc/.lock"
}

# 消す走りが成功で終わった刻を書く。前の失敗の印も消す(後の段が失敗すれば、その段がまた書く)
daily_ok() {
  { boot_now >"$OK_AT.tmp" && mv -f -- "$OK_AT.tmp" "$OK_AT"; } || echo "work_gc(日): 成功の刻を書けぬ: $OK_AT" >&2
  dashboard_mark ""
}

# tsv に「# stop」の行が在る走りは何も片づけておらぬ。grep の終了 1 (読めて行が無い) だけを片づけたと読む。
# tsv の路が空・tsv が無い・読めぬ時は終了 2 ゆえ、成功と記さぬ側へ倒れる。$1=work_gc の tsv
daily_swept() {
  local rc=0
  grep -q $'^# stop\t' -- "$1" 2>/dev/null || rc=$?
  [ "$rc" -eq 1 ]
}

# 日の走りを終えた印
daily_stamp() {
  [ -n "${WORK_GC_STAMP:-}" ] || return 0
  printf '%s\n' "${WORK_GC_TODAY:-$(date +%F)}" >"$WORK_GC_STAMP"
}

# dashboard.md の失敗の印の差し替え。$1=書く字(空なら印を消す)
dashboard_mark() {
  local text="$1" tmp
  [ -f "$DASHBOARD" ] || return 0
  if [ -z "$text" ] && ! grep -q '^<!-- WORK_GC_STATUS_START -->$' "$DASHBOARD"; then
    return 0
  fi
  tmp=$(mktemp "$DASHBOARD.XXXXXX") || return 0
  awk -v text="$text" '
    BEGIN { in_block = 0; inserted = 0 }
    /^<!-- WORK_GC_STATUS_START -->$/ { in_block = 1; next }
    /^<!-- WORK_GC_STATUS_END -->$/ { in_block = 0; next }
    in_block { next }
    {
      print
      if (text != "" && !inserted && $0 ~ /^最終更新/) {
        print ""
        print "<!-- WORK_GC_STATUS_START -->"
        print "> 🚨 " text
        print "<!-- WORK_GC_STATUS_END -->"
        inserted = 1
      }
    }
    END {
      if (text != "" && !inserted) {
        print ""
        print "<!-- WORK_GC_STATUS_START -->"
        print "> 🚨 " text
        print "<!-- WORK_GC_STATUS_END -->"
      }
    }
  ' "$DASHBOARD" >"$tmp" && mv -f -- "$tmp" "$DASHBOARD"
  return 0
}

# 日の走りが、task の file を読み切れぬ席を見たら家老へ 1 通 (置き場の片づけが黙って止まるため)。
# 同じ中身は 1 日 1 度。送れなかった時は記さず、次の走りでまた送る。$1=work_gc の tsv
tell_unreadable() {
  local tsv="$1" text key told today
  [ -f "$tsv" ] || return 0
  text=$(awk -F'\t' '$1 == "# unreadable_task" { if ($2 == "_dir") printf "%squeue/tasks(%s)", sep, $3; else printf "%s%s(queue/tasks/%s.yaml・%s)", sep, $2, $2, $3; sep = "、" }' "$tsv" | LC_ALL=C tr -d "'\"\\\\\`")
  [ -n "$text" ] || return 0
  # status の字の訳は、その席の分だけ残る。他の訳 (中が分からぬ) は、どの置き場も残る
  local held="その席の置き場と持ち主の分からない置き場は片づかない"
  awk -F'\t' '$1 == "# unreadable_task" && $3 !~ /status/ { found = 1 } END { exit !found }' "$tsv" && held="置き場の片づけはすべて止まる"
  text="日の片づけ: task の file を読み切れない席が在る: ${text}。直すまで、${held}。"
  tell_karo "$text" work_gc_unreadable "読み切れぬ席"
}

# 走りが途中で切れた時 (inflight の file に置き場の名が残る)。済んだ数・切れた置き場・手つかずの物を tsv に足し、家老へ 1 通。
# $1=走りの種類 (apply|dry-run|cmd) $2=tsv $3=終了コード
tell_unfinished() {
  local key="$1" tsv="$2" rc="$3" at="" order left n done_n text
  [ -f "$ROOT/logs/work_gc/inflight.$key" ] && { IFS= read -r at <"$ROOT/logs/work_gc/inflight.$key" || true; }
  [ -n "$at" ] && [ -f "$tsv" ] || return 0
  order=$(awk -F'\t' '$1 == "# order" { for (i = 2; i <= NF; i++) print $i; exit }' "$tsv")
  [ -n "$order" ] || return 0   # この走りは巡りに入る前に終わった (前の走りの残り)
  done_n=$(awk -v at="$at" '$0 == at { print NR - 1; exit }' <<<"$order")
  [ -n "$done_n" ] || return 0
  left=$(awk -v at="$at" 'f { print } $0 == at { f = 1 }' <<<"$order")
  n=0; [ -z "$left" ] || n=$(wc -l <<<"$left")
  { printf '# unfinished\t%s\t済み %s\n' "$at" "$done_n"; printf '# untouched\t%s\t%s\n' "$n" "$(tr '\n' ' ' <<<"$left")"; } >>"$tsv"
  text="片づけが途中で切れた(${key}・exit ${rc}): 済み ${done_n} 件・切れた置き場 ${at}・手つかず ${n} 件"
  [ "$n" -eq 0 ] || text="$text($(head -n 5 <<<"$left" | tr '\n' ' '))"
  if [ "$key" = cmd ]; then text="$text。残りは日の片づけが拾う。記録: $tsv"
  else text="$text。次の走りは手つかずの物から始め、切れた置き場は最後に回す。記録: $tsv"
  fi
  TOLD_UNFINISHED=1
  tell_karo "$(LC_ALL=C tr -d "'\"\\\\\`" <<<"$text")" work_gc_unfinished "途中で切れた走り"
}

# 家老へ 1 通。同じ中身は 1 日 1 度。送れなかった時は記さず、次の走りでまた送る。$1=文 $2=type $3=失敗の時に出す名
tell_karo() {
  local text="$1" type="$2" what="$3" key told today
  told="$ROOT/logs/work_gc/unreadable_told"
  today="${WORK_GC_TODAY:-$(date +%F)}"
  key="$today $(printf '%s' "$text" | sed 's/記録: .*//' | sha256sum | cut -d' ' -f1)"
  grep -qxF -- "$key" "$told" 2>/dev/null && return 0
  if [ -n "${WORK_GC_SEND:-}" ]; then
    timeout 60 "$WORK_GC_SEND" "$text" 7>&- 8>&- || { echo "work_gc: ${what}の知らせに失敗" >&2; return 0; }
  else
    timeout 60 bash "$ROOT/scripts/inbox_write.sh" karo "$text" "$type" bgjob >/dev/null 7>&- 8>&- \
      || { echo "work_gc: ${what}の知らせに失敗" >&2; return 0; }
  fi
  # 今日の分だけを残す
  { grep -- "^$today " "$told" 2>/dev/null; printf '%s\n' "$key"; } >"$told.tmp" && mv -f -- "$told.tmp" "$told"
  return 0
}

if [ "$DAILY" -eq 1 ]; then
  if [ "$DAILY_APPLY" -eq 0 ] && [ "$DAILY_LIST" -eq 0 ] && [ -z "$DAILY_FINISHED" ] && [ "$DAILY_PACK" -eq 0 ]; then daily_stamp; exit 0; fi
  mkdir -p "$ROOT/logs/work_gc" || exit 0
  exec 7>"$ROOT/logs/work_gc/.daily.lock"
  flock -n 7 || exit 0
  exec 8>"$ROOT/logs/work_gc/.archive.lock"
  if [ "$BOOT_BG" -eq 1 ]; then
    # 陣立ての走りは次の tick が無いゆえ、固める走りと他の work_gc を待つ。見直すのは待ちを全部終えた後
    flock -w "$TIMEOUT_SEC" 8 || { echo "work_gc(陣立て): 固める走りの錠が空かぬゆえ走らぬ"; exit 0; }
    gc_lock_wait "$TIMEOUT_SEC" || { echo "work_gc(陣立て): 他の work_gc の錠が空かぬゆえ走らぬ"; exit 0; }
    boot_still_wanted || { echo "work_gc(陣立て): 待つ間に走らせる訳が無くなった(旗・時刻・成功の刻)"; exit 0; }
  else
    flock -n 8 || exit 0   # 固める走りの間は黙って抜ける(毎分呼ばれる)
  fi
  # 終わった作業の写し (--finished)。失敗は日の片づけと別に知らせる
  finished_run() {
    local fargs=(--finished) fout frc ftsv nowait=""
    [ "$BOOT_BG" -eq 0 ] || nowait=1
    [ -n "$DAILY_FINISHED" ] || return 0
    # 行き先の台帳: commit が origin/main に届いた pending の行を main にしてから片づける
    if [ "$(feature outcome_gate)" = "on" ] && [ -f "$SCRIPT_DIR/outcomes.py" ]; then
      fout=$(OUTCOMES_ROOT="$ROOT" timeout -k 30 300 nice -n 19 python3 -I -B "$SCRIPT_DIR/outcomes.py" settle 2>&1 7>&- 8>&-) ||
        echo "work_gc(日): 行き先の行の書き替えに失敗" >&2
      printf 'work_gc(日): %s\n' "$fout"
      printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%:z')" "$fout" >>"$ROOT/logs/work_gc/settle.log"
    fi
    [ "$DAILY_FINISHED" = on ] && fargs=(--apply --finished)
    # 裏の閉じの走りと重なっても、失敗にせず後で走る。裏の陣立ての走りは、待ちの後に錠と時刻を見直し、
    # 走らぬ時はここで終える (今日の印を書かぬゆえ、毎日の走りがもう 1 度打つ)
    if ! gc_lock_wait "$TIMEOUT_SEC" && [ "$BOOT_BG" -eq 1 ]; then
      echo "work_gc(陣立て): 他の work_gc の錠が空かぬゆえ、写しの片づけの前で終える"; exit 0
    fi
    if [ "$BOOT_BG" -eq 1 ] && boot_night; then
      echo "work_gc(陣立て): 夜の詰め直しの時間に入ったゆえ、写しの片づけの前で終える"; exit 0
    fi
    fout=$(cd "$ROOT" && WORK_GC_ROOT="$ROOT" FINISHED_COPIES_DAILY=1 WORK_GC_NO_WAIT="$nowait" nice -n 19 "${io[@]+"${io[@]}"}" timeout -k 30 "$TIMEOUT_SEC" bash "$GC" "${fargs[@]}" 2>&1 7>&- 8>&-)
    frc=$?
    if [ "$BOOT_BG" -eq 1 ] && [ "$frc" -eq 3 ]; then
      echo "work_gc(陣立て): 他の work_gc が先に錠を取ったゆえ、写しの片づけの前で終える"; exit 0
    fi
    echo "🧹 work_gc(日・終わった写し): ${fargs[*]}"
    [ -n "$fout" ] && printf '%s\n' "$fout"
    [ "$frc" -eq 0 ] && return 0
    ftsv=$(printf '%s\n' "$fout" | sed -n 's/^tsv: //p' | tail -n 1)
    printf '【警告】work_gc 失敗(終わった写し): %s (exit %s)\n' "${ftsv:-(tsv の路は不明)}" "$frc" >&2
    dashboard_mark "work_gc 失敗(終わった写し・exit $frc): ${ftsv:-(tsv の路は不明)}"
    FINISHED_COPIES_ROOT="$ROOT" timeout 120 python3 -I -B "$SCRIPT_DIR/finished_copies.py" failed --tsv "${ftsv:-}" 7>&- 8>&- ||
      echo "work_gc(日・終わった写し): 失敗の知らせを出せぬ" >&2
    return 0
  }

  # 7 日より古い片づけの記録を固める。失敗しても日の走りは止めない
  log_pack_run() {
    [ "$DAILY_PACK" -eq 1 ] || return 0
    LOG_PACK_ROOT="$ROOT" timeout -k 10 120 nice -n 19 "${io[@]+"${io[@]}"}" python3 -I -B "$SCRIPT_DIR/log_pack.py" 7>&- 8>&- ||
      echo "work_gc(日): 古い記録を固める段に失敗(logs/work_gc/log_pack.log)" >&2
    return 0
  }

  if [ "$DAILY_APPLY" -eq 0 ] && [ "$DAILY_LIST" -eq 0 ]; then
    finished_run
    log_pack_run
    daily_stamp
    exit 0
  fi
  args=(--daily)
  [ "$DAILY_APPLY" -eq 1 ] && args=(--apply --daily)
  out=$(cd "$ROOT" && WORK_GC_ROOT="$ROOT" nice -n 19 "${io[@]+"${io[@]}"}" timeout -k 30 "$TIMEOUT_SEC" bash "$GC" "${args[@]}" 2>&1 7>&- 8>&-)
  rc=$?
  if [ "$rc" -eq 3 ]; then exit 0; fi   # 別の走りが動いている。黙って抜け、次の tick がまた呼ぶ
  echo "🧹 work_gc(日): ${args[*]}"
  [ -n "$out" ] && printf '%s\n' "$out"
  [ "$BOOT_BG" -eq 1 ] || daily_stamp   # 裏の陣立ての走りは全部の段の後に書く
  tsv=$(printf '%s\n' "$out" | sed -n 's/^tsv: //p' | tail -n 1)
  if [ "$rc" -ne 0 ]; then
    printf '【警告】work_gc 失敗(日の片づけ): %s (exit %s)\n' "${tsv:-(tsv の路は不明)}" "$rc" >&2
    dashboard_mark "work_gc 失敗(日の片づけ・exit $rc): ${tsv:-(tsv の路は不明)}"
  elif [ "$DAILY_APPLY" -eq 1 ] && daily_swept "$tsv"; then
    daily_ok
  fi
  [ -n "$tsv" ] && tell_unreadable "$tsv"
  if [ "$rc" -ne 0 ]; then
    key=dry-run; [ "$DAILY_APPLY" -eq 1 ] && key=apply
    tell_unfinished "$key" "$tsv" "$rc"
  fi
  finished_run
  if [ "$DAILY_LIST" -eq 1 ] && [ -f "$KEPT" ]; then
    # 一覧の元は今の走りの tsv。途中で切れた走りの tsv でも、載っている行は使える
    if [ -n "$tsv" ]; then
      KEPT_COPIES_ROOT="$ROOT" timeout 120 nice -n 19 python3 -I "$KEPT" scan --tsv "$tsv" 7>&- 8>&- || echo "work_gc(日): 置き去りの拾いに失敗" >&2
    fi
    KEPT_COPIES_ROOT="$ROOT" timeout 120 nice -n 19 python3 -I "$KEPT" notify 7>&- 8>&- || echo "work_gc(日): 置き去りの知らせに失敗" >&2
  fi
  log_pack_run
  [ "$BOOT_BG" -eq 0 ] || daily_stamp
  exit 0
fi

# ここから下は --cmd だけ (--daily と引数なしは上で返る)
run_gc() {
  out=$(cd "$ROOT" && WORK_GC_ROOT="$ROOT" timeout -k 30 "$TIMEOUT_SEC" bash "$GC" --apply --cmd "$CMD_NUM" 2>&1)
  rc=$?
}

BG=0
[ "${WORK_GC_CLOSE_BG:-}" = 1 ] && BG=1
unset WORK_GC_CLOSE_BG
echo "🧹 work_gc: cmd${CMD_NUM} の .work を片づける(--apply --cmd ${CMD_NUM}) $(date '+%Y-%m-%dT%H:%M:%S%:z')"
if [ "$BG" -eq 1 ]; then
  wait_sec="${WORK_GC_LOCK_WAIT:-3600}"
  [[ "$wait_sec" =~ ^[0-9]+$ ]] || wait_sec=3600
  deadline=$((SECONDS + 10#$wait_sec))
  while :; do
    gc_lock_wait "$((deadline - SECONDS))"
    run_gc
    { [ "$rc" -eq 3 ] && [ "$SECONDS" -lt "$deadline" ]; } || break   # 3 = 別の走りが先に錠を取った
  done
else
  run_gc
fi
[ -n "$out" ] && printf '%s\n' "$out"

if [ "$rc" -eq 0 ]; then
  # 打ち直しがうまくいった cmd の失敗の印だけを消す
  grep -q "^> 🚨 work_gc 失敗(cmd${CMD_NUM} を閉じる時): " "$DASHBOARD" 2>/dev/null && dashboard_mark ""
  echo "work_gc: cmd${CMD_NUM} の片づけを終えた $(date '+%Y-%m-%dT%H:%M:%S%:z')"
  exit 0
fi

tsv=$(printf '%s\n' "$out" | sed -n 's/^tsv: //p' | tail -n 1)
TOLD_UNFINISHED=0
if [ -n "$tsv" ]; then
  mkdir -p "$ROOT/logs/work_gc"
  tell_unfinished cmd "$tsv" "$rc"
fi
# 裏の走りは画面を誰も見ぬゆえ、途中で切れた知らせが出ておらぬ失敗も 1 通送る
if [ "$BG" -eq 1 ] && [ "$TOLD_UNFINISHED" -eq 0 ]; then
  mkdir -p "$ROOT/logs/work_gc"
  tell_karo "閉じた時の片づけが失敗した(cmd${CMD_NUM}・exit ${rc})。打ち直し: bash scripts/work_gc_boot.sh --cmd ${CMD_NUM} 。記録: ${tsv:-$ROOT/logs/work_gc/close_cmd${CMD_NUM}.log}" work_gc_failed "閉じた時の片づけの失敗"
fi
[ -n "$tsv" ] || tsv="(tsv の路は不明・exit $rc)"
printf '\033[1;31m【警告】work_gc 失敗(cmd%s を閉じる時): %s (exit %s)。cmd は閉じた。tsv を読め。\033[0m\n' "$CMD_NUM" "$tsv" "$rc" >&2
dashboard_mark "work_gc 失敗(cmd${CMD_NUM} を閉じる時): $tsv"
exit 0
