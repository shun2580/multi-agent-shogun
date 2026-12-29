#!/bin/bash
# work_gc_boot.sh — 陣立て(shutsujin_departure.sh)から work_gc.sh を呼ぶ小さな包み (cmd_478)
#
# 旗 config/settings.yaml の features.work_gc (off|on。欄が無い時も空も未知の値も off) が on の時だけ
# bash scripts/work_gc.sh --apply を呼ぶ。旗が off なら work_gc.sh に一切入らず、何も出さずに exit 0。
# work_gc.sh が非 0 で終わった時は、端末に赤字で警告し、dashboard.md の目立つ所(「最終更新」の行の直後)に
# 「work_gc 失敗: <tsv の路>」を書く。それでも陣立ては止めぬ(この script は常に exit 0 で返る)。
# 成功した時は、前の失敗の印が dashboard.md に残っておれば消す。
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
#   - WORK_GC_STAMP が在れば、走り終えた日(WORK_GC_TODAY)をそこへ書く。失敗した日も書く(毎分やり直さぬ)。
#
# 環境変数(試験の差替口。本番では使わぬ):
#   WORK_GC_ROOT     root (既定=この script の repo の root)。settings.yaml・dashboard.md はこの下。
#   WORK_GC_SCRIPT   呼ぶ script (既定=同じ dir の work_gc.sh)。
#   WORK_GC_TIMEOUT  work_gc.sh の打ち切り秒 (既定 1800)。切れた時は失敗として扱う。
#   WORK_GC_LOCK_WAIT   裏の走り (--cmd-detach) が他の work_gc の終わりを待つ秒 (既定 3600)。
#   WORK_GC_CLOSE_WAIT  1 なら --cmd-detach も前で走らせる。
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
case "${1:-}" in
  --daily) DAILY=1 ;;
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

# 他の work_gc (logs/work_gc/.lock) が終わるまで最大 $1 秒待つ。錠は持たずに返る (取るのは work_gc.sh)
gc_lock_wait() {
  local sec="$1"
  [ "$sec" -gt 0 ] || sec=0
  mkdir -p "$ROOT/logs/work_gc" 2>/dev/null || return 0
  ( flock -w "$sec" 9 ) 9>>"$ROOT/logs/work_gc/.lock" || true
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
  flock -n 8 || exit 0   # 固める走りの間は黙って抜ける(毎分呼ばれる)
  # 終わった作業の写し (--finished)。失敗は日の片づけと別に知らせる
  finished_run() {
    local fargs=(--finished) fout frc ftsv
    [ -n "$DAILY_FINISHED" ] || return 0
    # 行き先の台帳: commit が origin/main に届いた pending の行を main にしてから片づける
    if [ "$(feature outcome_gate)" = "on" ] && [ -f "$SCRIPT_DIR/outcomes.py" ]; then
      fout=$(OUTCOMES_ROOT="$ROOT" timeout -k 30 300 nice -n 19 python3 -I -B "$SCRIPT_DIR/outcomes.py" settle 2>&1 7>&- 8>&-) ||
        echo "work_gc(日): 行き先の行の書き替えに失敗" >&2
      printf 'work_gc(日): %s\n' "$fout"
      printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%:z')" "$fout" >>"$ROOT/logs/work_gc/settle.log"
    fi
    [ "$DAILY_FINISHED" = on ] && fargs=(--apply --finished)
    gc_lock_wait "$TIMEOUT_SEC"   # 裏の閉じの走りと重なっても、失敗にせず後で走る
    fout=$(cd "$ROOT" && WORK_GC_ROOT="$ROOT" FINISHED_COPIES_DAILY=1 nice -n 19 "${io[@]+"${io[@]}"}" timeout -k 30 "$TIMEOUT_SEC" bash "$GC" "${fargs[@]}" 2>&1 7>&- 8>&-)
    frc=$?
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
  daily_stamp
  tsv=$(printf '%s\n' "$out" | sed -n 's/^tsv: //p' | tail -n 1)
  if [ "$rc" -ne 0 ]; then
    printf '【警告】work_gc 失敗(日の片づけ): %s (exit %s)\n' "${tsv:-(tsv の路は不明)}" "$rc" >&2
    dashboard_mark "work_gc 失敗(日の片づけ・exit $rc): ${tsv:-(tsv の路は不明)}"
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
  exit 0
fi

run_gc() {
  if [ -n "$CMD_NUM" ]; then
    out=$(cd "$ROOT" && WORK_GC_ROOT="$ROOT" timeout -k 30 "$TIMEOUT_SEC" bash "$GC" --apply --cmd "$CMD_NUM" 2>&1)
  else
    out=$(cd "$ROOT" && WORK_GC_ROOT="$ROOT" timeout "$TIMEOUT_SEC" bash "$GC" --apply 2>&1)
  fi
  rc=$?
}

BG=0
[ -n "$CMD_NUM" ] && [ "${WORK_GC_CLOSE_BG:-}" = 1 ] && BG=1
unset WORK_GC_CLOSE_BG
if [ -n "$CMD_NUM" ]; then
  echo "🧹 work_gc: cmd${CMD_NUM} の .work を片づける(--apply --cmd ${CMD_NUM}) $(date '+%Y-%m-%dT%H:%M:%S%:z')"
else
  echo "🧹 work_gc: .work を片づける(--apply)"
fi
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
  if [ -z "$CMD_NUM" ]; then
    dashboard_mark ""
    exit 0
  fi
  # 打ち直しがうまくいった cmd の失敗の印だけを消す
  grep -q "^> 🚨 work_gc 失敗(cmd${CMD_NUM} を閉じる時): " "$DASHBOARD" 2>/dev/null && dashboard_mark ""
  echo "work_gc: cmd${CMD_NUM} の片づけを終えた $(date '+%Y-%m-%dT%H:%M:%S%:z')"
  exit 0
fi

tsv=$(printf '%s\n' "$out" | sed -n 's/^tsv: //p' | tail -n 1)
TOLD_UNFINISHED=0
if [ -n "$tsv" ]; then
  mkdir -p "$ROOT/logs/work_gc"
  if [ -n "$CMD_NUM" ]; then tell_unfinished cmd "$tsv" "$rc"; else tell_unfinished apply "$tsv" "$rc"; fi
fi
# 裏の走りは画面を誰も見ぬゆえ、途中で切れた知らせが出ておらぬ失敗も 1 通送る
if [ "$BG" -eq 1 ] && [ "$TOLD_UNFINISHED" -eq 0 ]; then
  mkdir -p "$ROOT/logs/work_gc"
  tell_karo "閉じた時の片づけが失敗した(cmd${CMD_NUM}・exit ${rc})。打ち直し: bash scripts/work_gc_boot.sh --cmd ${CMD_NUM} 。記録: ${tsv:-$ROOT/logs/work_gc/close_cmd${CMD_NUM}.log}" work_gc_failed "閉じた時の片づけの失敗"
fi
[ -n "$tsv" ] || tsv="(tsv の路は不明・exit $rc)"
if [ -n "$CMD_NUM" ]; then
  printf '\033[1;31m【警告】work_gc 失敗(cmd%s を閉じる時): %s (exit %s)。cmd は閉じた。tsv を読め。\033[0m\n' "$CMD_NUM" "$tsv" "$rc" >&2
  dashboard_mark "work_gc 失敗(cmd${CMD_NUM} を閉じる時): $tsv"
else
  printf '\033[1;31m【警告】work_gc 失敗: %s (exit %s)。陣立ては続ける。tsv を読め。\033[0m\n' "$tsv" "$rc" >&2
  dashboard_mark "work_gc 失敗: $tsv"
fi
exit 0
