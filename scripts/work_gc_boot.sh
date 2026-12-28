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
# 失敗した時は、端末に赤字で警告し、dashboard.md の同じ印に「work_gc 失敗(cmd<番号> を閉じる時): <tsv の路>」を書く。
# 成功した時は印に触れぬ(陣立ての全体の走りの失敗の印を、一部の走りの成功で消さぬため)。常に exit 0 で返る。
#
# --daily (日の片づけの口。scripts/factory/schedule-daily が裏で呼ぶ・cmd_541): 陣が動いている間に 1 日 1 度走る。
#   - 旗 features.work_gc と features.work_gc_daily が両方 on: work_gc.sh --apply --daily で消す。
#   - 消す旗が揃わず features.kept_copies が on: work_gc.sh --daily で見るだけ(置き去りの一覧の元を作る)。
#   - features.kept_copies が on: 走りの後に scripts/kept_copies.py scan と notify(期限を過ぎた物が在れば家老へ 1 通)。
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
case "${1:-}" in
  --daily) DAILY=1 ;;
  --cmd) CMD_NUM="${2:-}" ;;
  --cmd=*) CMD_NUM="${1#--cmd=}" ;;
  "") ;;
  *) echo "work_gc_boot.sh: unknown argument: $1" >&2; exit 0 ;;
esac
if [ "${1:-}" = "--cmd" ] || [[ "${1:-}" == --cmd=* ]]; then
  CMD_NUM="${CMD_NUM#cmd_}"
  [[ "$CMD_NUM" =~ ^[0-9]+$ ]] || { echo "work_gc_boot.sh: --cmd needs a number: ${CMD_NUM}" >&2; exit 0; }
  TIMEOUT_SEC="${WORK_GC_TIMEOUT:-300}"
  [[ "$TIMEOUT_SEC" =~ ^[0-9]+$ ]] || TIMEOUT_SEC=300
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
if [ "$DAILY" -eq 1 ]; then
  [ "$flag" = "on" ] && [ "$(feature work_gc_daily)" = "on" ] && DAILY_APPLY=1
  [ "$(feature kept_copies)" = "on" ] && DAILY_LIST=1
else
  [ "$flag" = "on" ] || exit 0
fi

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

# 日の走りが、task の file を読み切れぬ席を見たら家老へ 1 通 (その席の置き場の片づけが黙って止まるため)。
# 同じ中身は 1 日 1 度。送れなかった時は記さず、次の走りでまた送る。$1=work_gc の tsv
tell_unreadable() {
  local tsv="$1" text key told today
  [ -f "$tsv" ] || return 0
  text=$(awk -F'\t' '$1 == "# unreadable_task" { printf "%s%s(queue/tasks/%s.yaml・%s)", sep, $2, $2, $3; sep = "、" }' "$tsv" | LC_ALL=C tr -d "'\"\\\\\`")
  [ -n "$text" ] || return 0
  text="日の片づけ: task の file を読み切れない席が在る: ${text}。直すまで、その席の置き場と持ち主の分からない置き場は片づかない。"
  told="$ROOT/logs/work_gc/unreadable_told"
  today="${WORK_GC_TODAY:-$(date +%F)}"
  key="$today $(printf '%s' "$text" | sha256sum | cut -d' ' -f1)"
  grep -qxF -- "$key" "$told" 2>/dev/null && return 0
  if [ -n "${WORK_GC_SEND:-}" ]; then
    timeout 60 "$WORK_GC_SEND" "$text" 7>&- 8>&- || { echo "work_gc(日): 読み切れぬ席の知らせに失敗" >&2; return 0; }
  else
    timeout 60 bash "$ROOT/scripts/inbox_write.sh" karo "$text" work_gc_unreadable bgjob >/dev/null 7>&- 8>&- \
      || { echo "work_gc(日): 読み切れぬ席の知らせに失敗" >&2; return 0; }
  fi
  # 今日の分だけを残す
  { grep -- "^$today " "$told" 2>/dev/null; printf '%s\n' "$key"; } >"$told.tmp" && mv -f -- "$told.tmp" "$told"
  return 0
}

if [ "$DAILY" -eq 1 ]; then
  if [ "$DAILY_APPLY" -eq 0 ] && [ "$DAILY_LIST" -eq 0 ]; then daily_stamp; exit 0; fi
  mkdir -p "$ROOT/logs/work_gc" || exit 0
  exec 7>"$ROOT/logs/work_gc/.daily.lock"
  flock -n 7 || exit 0
  exec 8>"$ROOT/logs/work_gc/.archive.lock"
  flock -n 8 || exit 0   # 固める走りの間は黙って抜ける(毎分呼ばれる)
  io=()
  command -v ionice >/dev/null 2>&1 && io=(ionice -c3)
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
  if [ "$DAILY_LIST" -eq 1 ] && [ -f "$KEPT" ]; then
    # 一覧の元は今の走りの tsv。途中で切れた走りの tsv でも、載っている行は使える
    if [ -n "$tsv" ]; then
      KEPT_COPIES_ROOT="$ROOT" timeout 120 nice -n 19 python3 -I "$KEPT" scan --tsv "$tsv" 7>&- 8>&- || echo "work_gc(日): 置き去りの拾いに失敗" >&2
    fi
    KEPT_COPIES_ROOT="$ROOT" timeout 120 nice -n 19 python3 -I "$KEPT" notify 7>&- 8>&- || echo "work_gc(日): 置き去りの知らせに失敗" >&2
  fi
  exit 0
fi

if [ -n "$CMD_NUM" ]; then
  echo "🧹 work_gc: cmd${CMD_NUM} の .work を片づける(--apply --cmd ${CMD_NUM})"
  out=$(cd "$ROOT" && WORK_GC_ROOT="$ROOT" timeout "$TIMEOUT_SEC" bash "$GC" --apply --cmd "$CMD_NUM" 2>&1)
else
  echo "🧹 work_gc: .work を片づける(--apply)"
  out=$(cd "$ROOT" && WORK_GC_ROOT="$ROOT" timeout "$TIMEOUT_SEC" bash "$GC" --apply 2>&1)
fi
rc=$?
[ -n "$out" ] && printf '%s\n' "$out"

if [ "$rc" -eq 0 ]; then
  [ -n "$CMD_NUM" ] || dashboard_mark ""
  exit 0
fi

tsv=$(printf '%s\n' "$out" | sed -n 's/^tsv: //p' | tail -n 1)
[ -n "$tsv" ] || tsv="(tsv の路は不明・exit $rc)"
if [ -n "$CMD_NUM" ]; then
  printf '\033[1;31m【警告】work_gc 失敗(cmd%s を閉じる時): %s (exit %s)。cmd は閉じた。tsv を読め。\033[0m\n' "$CMD_NUM" "$tsv" "$rc" >&2
  dashboard_mark "work_gc 失敗(cmd${CMD_NUM} を閉じる時): $tsv"
else
  printf '\033[1;31m【警告】work_gc 失敗: %s (exit %s)。陣立ては続ける。tsv を読め。\033[0m\n' "$tsv" "$rc" >&2
  dashboard_mark "work_gc 失敗: $tsv"
fi
exit 0
