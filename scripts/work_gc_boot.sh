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
# bash scripts/work_gc.sh --apply --cmd <番号> を呼ぶ(その cmd の .work/cmd<番号>_<席>/ だけ・日数の待ち無し)。
# 失敗した時は、端末に赤字で警告し、dashboard.md の同じ印に「work_gc 失敗(cmd<番号> を閉じる時): <tsv の路>」を書く。
# 成功した時は印に触れぬ(陣立ての全体の走りの失敗の印を、一部の走りの成功で消さぬため)。常に exit 0 で返る。
#
# 環境変数(試験の差替口。本番では使わぬ):
#   WORK_GC_ROOT     root (既定=この script の repo の root)。settings.yaml・dashboard.md はこの下。
#   WORK_GC_SCRIPT   呼ぶ script (既定=同じ dir の work_gc.sh)。
#   WORK_GC_TIMEOUT  work_gc.sh の打ち切り秒 (既定 1800)。切れた時は失敗として扱う。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${WORK_GC_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
GC="${WORK_GC_SCRIPT:-$SCRIPT_DIR/work_gc.sh}"
SETTINGS="$ROOT/config/settings.yaml"
DASHBOARD="$ROOT/dashboard.md"
CMD_NUM=""
case "${1:-}" in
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
else
  TIMEOUT_SEC="${WORK_GC_TIMEOUT:-1800}"
  [[ "$TIMEOUT_SEC" =~ ^[0-9]+$ ]] || TIMEOUT_SEC=1800
fi

# 旗を読む。on 以外は全て off。
flag=""
if [ -f "$SETTINGS" ]; then
  flag=$(awk '
    /^features:/ { f = 1; next }
    f && /^[^[:space:]#]/ { f = 0 }
    f && /^[[:space:]]+work_gc:/ {
      sub(/^[[:space:]]+work_gc:[[:space:]]*/, "")
      sub(/[[:space:]]*#.*$/, "")
      gsub(/["\047[:space:]]/, "")
      print
      exit
    }
  ' "$SETTINGS" 2>/dev/null)
fi
[ "$flag" = "on" ] || exit 0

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
