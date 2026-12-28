#!/usr/bin/env bash
# storage_notice.sh — 溜まる物を知らせる。知らせるだけで、何も消さず、縮めず、設定も替えない。
#
#   bash scripts/storage_notice.sh boot    陣立ての画面に 1〜3 行(量は測らない。控えの値と刻を読む)
#   bash scripts/storage_notice.sh daily   日に 1 度(schedule-daily から)。量を測り、dashboard.md の塊を
#                                          差し替え、下の 4 つの線を越えた時だけ ntfy を出す
#
# ntfy の線 (daily だけ。線の上のままなら 7 日ごと・戻れば印を消す。読めぬ時は送らず、印にも触れない):
#   C: の空きが 150GB より下 / Docker の仮想ディスクが上限 (30GB) を超える /
#   Docker の片づけが、記録の在る日で数えて 3 日続けてできない (logs/docker_gc/runs.tsv。列=刻・ok か ng・
#   訳の符号 -|running|docker|repo|other・字。新しい行が 3 日より古ければ判じない) /
#   Go の部品 2 か所が合わせて 5GB を超える (logs/usage_daily/ の 3 日以内の記録を読む。自動では消さない)。
#
# 知らせる物 (.work の残り・.keep の古い控え・.trials は、残した写しの台帳 kept_copies.py が持つ。ここでは見ない):
#       2 つの仮想ディスク(vhdx)の file の大きさ・最後に縮んだ日・C: の空き・中の使用との差。
#       上限超え・長く縮んでいない・C: の空きが少ない・compact.FAILED が在る。読めない物は「読めない」と出す。
#       中の使用は df の値でなく、縮めの script と同じ値 = C:\WSL\wsl-state.txt の 1 つ目の数
#       (/ の 1MiB の区切りのうち 1 塊でも使っている物の合計。wsl_state.sh が書く)。
# 赤い字(手が要る)は次の時だけ: compact.FAILED が在る / C: の空きが線より下 /
#   上限超えのまま長く縮んでいない(Ubuntu は、中の使用との差が大きい時に限る。縮めても戻らぬ時と、
#   中の使用が読めない・古い時は赤にせず知らせるだけ)。
#   「長く」は Ubuntu が 7 日、Docker が 31 日。縮めの側は Docker だけの回が 30 日に 1 度ゆえ、その回を逃した次の日から。
#   前の縮めの戻りが小さかったディスクは、縮めの側が間を空けるゆえ、Ubuntu は 31 日、Docker は 91 日。
#
# 旗: config/settings.yaml の features.storage_notice (off|on。欄が無い時も空も未知の値も off)。
#   off なら何も読まず、何も書かず、何も出さずに exit 0。
# Windows の側で読むのは、file の大きさ・compact.FAILED の有無・compact.log の末・wsl-state.txt だけ。
# 下の上限・差・日数は Windows の縮めの script (compact-wsl.ps1) の値の写し。あちらを替えたらここも替える
# (食い違えば tests/unit/test_storage_notice.bats が赤になる)。
# GB は 1024 が底。
#
# 環境変数(試験の差替口):
#   STORAGE_NOTICE_ROOT        repo の root (既定=この script の repo)
#   STORAGE_NOTICE_WIN         Windows の C: の根 (既定=/mnt/c)
#   STORAGE_NOTICE_C_FREE      C: の空きの byte (既定=df の Available)
#   STORAGE_NOTICE_NOW         今の刻 "YYYY-MM-DD HH:MM:SS"
#   STORAGE_NOTICE_NTFY        知らせの command。文を $1 で受ける (既定=bash scripts/ntfy.sh)
#
# 状態と控え: logs/storage_notice/ (latest.txt=知らせの全部・daily.log)
# 終了コード: boot は常に 0。daily は 0=成功・1=dashboard.md か控えを書けぬ。2=使い方の誤り。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${STORAGE_NOTICE_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
WIN="${STORAGE_NOTICE_WIN:-/mnt/c}"
STATE="$ROOT/logs/storage_notice"
SETTINGS="$ROOT/config/settings.yaml"
BOARD="$ROOT/dashboard.md"
LIMIT_UBUNTU_GB=100    # 縮めの script の上限 (LimitGB) の写し
LIMIT_DOCKER_GB=30     # 同上
STATE_MAX_DAYS=3       # これより古い wsl-state.txt は使わない (縮めの script の UsedMaxDays)
SMALL_GAIN_GB=10       # 前の縮めの戻りがこれ未満なら「小さい」(同 SmallGainGB)
SMALL_STALE_DAYS_UBUNTU=31  # 戻りが小さい後は 30 日 (同 SmallRetryDays) 待つ。それを逃した次の日
SMALL_STALE_DAYS_DOCKER=91  # 同じく Docker は 90 日 (同 SmallProbeDays) 待つ。それを逃した次の日
STALE_DAYS_UBUNTU=7    # 縮めのきっかけに週 1 度の回が在るゆえ、7 日縮まねば回を逃している
STALE_DAYS_DOCKER=31   # Docker だけの回は 30 日に 1 度 (縮めの script の DockerEveryDays)。それを逃した次の日
GAP_GB=30              # file と中の使用の差がこれより上なら戻る分が在る (縮めの script の MinReclaimGB)
C_LINE_GB=150          # 一番忙しかった 5 日の増え(142.5GB)を丸ごと受けられる空き
GB_PER_DAY=28.5        # 同じ 5 日の 1 日あたり
EVERY_DAYS=7           # 続いている ntfy の間隔
GO_LINE_GB=5           # Go の部品 (2 か所の合わせ) の伺う線
GC_DAYS=3              # Docker の片づけがこの日数続けてできぬ時に知らせる
RECORD_MAX_DAYS=3      # これより古い記録では判じない

mode="${1:-}"
case "$mode" in
  boot|daily) [ $# -eq 1 ] || { echo "usage: storage_notice.sh boot|daily" >&2; exit 2; } ;;
  *) echo "usage: storage_notice.sh boot|daily" >&2; exit 2 ;;
esac

feature() {
  [ -f "$SETTINGS" ] || return 0
  awk -v key="$1" '
    /^features:/ { f = 1; next }
    f && /^[^[:space:]#]/ { f = 0 }
    f && $1 == key ":" {
      sub(/^[[:space:]]+[A-Za-z0-9_]+:[[:space:]]*/, "")
      sub(/[[:space:]]*#.*$/, "")
      gsub(/["\047[:space:]]/, "")
      print
      exit
    }
  ' "$SETTINGS" 2>/dev/null
}
[ "$(feature storage_notice)" = "on" ] || exit 0

if [ -n "${STORAGE_NOTICE_NOW:-}" ]; then NOW="$(date -d "$STORAGE_NOTICE_NOW" +%s)"; else NOW="$(date +%s)"; fi
TODAY="$(date -d "@$NOW" +%F)"

gb() { awk -v b="$1" 'BEGIN { printf "%.1f", b / 1073741824 }'; }
gbs() { if [ -n "$1" ]; then printf '%sGB' "$(gb "$1")"; else printf '読めない'; fi; }
# 縮めの script と同じく、小数 1 桁に丸めてから「超える」を見る
over() { awk -v g="$(gb "$1")" -v l="$2" 'BEGIN { exit !(g > l) }'; }
num() { [[ "$1" =~ ^[0-9]+$ ]]; }
# ── (a) 仮想ディスクと C: ─────────────────────────────────────────────
file_size() { local n; n="$(timeout 10 stat -c %s -- "$1" 2>/dev/null)" && num "$n" && printf '%s' "$n"; }

docker_vhdx_size() {
  local f n best=""
  for f in "$WIN"/Users/*/AppData/Local/Docker/wsl/disk/docker_data.vhdx; do
    n="$(file_size "$f")" || continue
    if [ -z "$best" ] || [ "$n" -gt "$best" ]; then best="$n"; fi
  done
  printf '%s' "$best"
}

df_field() { timeout 10 df -B1 -P -- "$1" 2>/dev/null | awk -v c="$2" 'NR == 2 { print $c }'; }

# $1=wsl|docker。記録の末に在る最後の "compact <$1>:" の行の刻。unreadable=読めぬ・none=行が無い
compact_line() {
  local log="$WIN/WSL/compact.log" tail_text
  [ -f "$log" ] && [ -r "$log" ] || return 1
  tail_text="$(timeout 10 tail -n 500 -- "$log" 2>/dev/null)" || return 1
  printf '%s\n' "$tail_text" | tr -d '\r' | sed 's/^\xef\xbb\xbf//' \
    | grep -E "^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} compact $1: " | tail -n 1
  return 0
}
last_compact() {
  local line
  line="$(compact_line "$1")" || { printf 'unreadable'; return; }
  [ -n "$line" ] || { printf 'none'; return; }
  date -d "${line:0:19}" +%s 2>/dev/null || printf 'unreadable'
}
# 前の縮めの戻り (GB) が小さい時だけ、その値を出す。行が無い・読めぬ・形が違う時は何も出さない
small_gain() {
  local line
  line="$(compact_line "$1")" || return 0
  [[ "$line" =~ :\ ([0-9]+(\.[0-9]+)?)\ GB\ -\>\ ([0-9]+(\.[0-9]+)?)\ GB ]] || return 0
  awk -v a="${BASH_REMATCH[1]}" -v b="${BASH_REMATCH[3]}" -v m="$SMALL_GAIN_GB" \
    'BEGIN { g = sprintf("%.1f", a - b) + 0; if (g < m) printf "%.1f", g }'
}
# 中の使用を INNER (byte) に入れる。使えぬ時は INNER を空にし、訳を INNER_WHY に入れる
read_inner() {
  local f="$WIN/WSL/wsl-state.txt" at text
  INNER="" INNER_WHY="読めない"
  [ -f "$f" ] && [ -r "$f" ] || return 0
  at="$(timeout 10 stat -c %Y -- "$f" 2>/dev/null)" && num "$at" || return 0
  if [ $(( NOW - at )) -gt $(( STATE_MAX_DAYS * 86400 )) ]; then INNER_WHY="${STATE_MAX_DAYS} 日より古い"; return 0; fi
  text="$(timeout 10 head -c 65 -- "$f" 2>/dev/null)" || return 0
  [[ "$text" =~ ^([0-9]{1,15})\ [0-9]{1,12}\ [0-9]{1,12}$'\r'?$ ]] || return 0
  # 1GB に満たぬ数は、縮めの script も使わない
  [ "${BASH_REMATCH[1]}" -ge 1073741824 ] || return 0
  INNER="${BASH_REMATCH[1]}" INNER_WHY=""
}
compact_text() {
  case "$1" in
    unreadable) printf '読めない' ;;
    none) printf '記録に無い' ;;
    *) date -d "@$1" +%m-%d ;;
  esac
}

HANDS=()   # 手が要る(赤い字)
INFO=()    # 知らせるだけ
SUMMARY=""
C_FREE=""
DOCKER_SIZE=""

# $1=名 $2=file の byte(空=読めぬ) $3=上限 $4=最後の縮め $5=中の使用(空=測らない/使えぬ) $6=中の使用を測るか(1/0)
# $7=長いと言う日数 $8=前の戻りが小さい時はその GB (ほかは空) $9=その時の長いと言う日数
judge_disk() {
  local name="$1" size="$2" limit="$3" last="$4" inner="$5" measures="$6" stale_days="$7" small="$8" days="" stale=0 gap="" part
  [ -z "$small" ] || stale_days="$9"
  part="$name の仮想ディスク $(gbs "$size")(上限 ${limit}GB"
  case "$last" in
    unreadable) INFO+=("$name の仮想ディスクを最後に縮めた日は読めない(C:\\WSL\\compact.log)") ;;
    none) stale=1 ;;
    *) days=$(( (NOW - last) / 86400 )); [ "$days" -ge "$stale_days" ] && stale=1 ;;
  esac
  if [ -z "$size" ]; then
    INFO+=("$name の仮想ディスクの大きさは読めない")
  elif [ "$measures" = 1 ] && [ -n "$inner" ]; then
    gap=$(( size - inner ))
  fi
  if [ "$measures" = 1 ]; then
    if [ -n "$inner" ]; then part+="・中の使用(1MB の区切りで数えた) $(gbs "$inner")"; else part+="・中の使用 $INNER_WHY"; fi
    [ -n "$gap" ] && part+="・差 $(gb "$gap")GB"
    [ -n "$inner" ] || INFO+=("$name の中の使用(C:\\WSL\\wsl-state.txt)は$INNER_WHY")
  fi
  part+="・縮めた日 $(compact_text "$last"))"
  SUMMARY+="${SUMMARY:+ / }$part"

  local since="記録に縮めた行が無い"
  [ -n "$days" ] && since="${days} 日縮んでいない"
  if [ -n "$size" ] && over "$size" "$limit"; then
    if [ "$stale" = 1 ] && { [ "$measures" != 1 ] || { [ -n "$gap" ] && over "$gap" "$GAP_GB"; }; }; then
      HANDS+=("$name の仮想ディスクが上限 ${limit}GB を超えたまま、$since($(gb "$size")GB)")
    else
      INFO+=("$name の仮想ディスクが上限 ${limit}GB を超えている($(gb "$size")GB)")
      [ -z "$small" ] || INFO+=("$name は前の縮めの戻りが ${small}GB と小さく、縮めの側は間を空けている")
    fi
  elif [ "$stale" = 1 ]; then
    INFO+=("$name の仮想ディスクは $since")
  fi
}

collect_disks() {
  local u d lu ld su sd
  u="$(file_size "$WIN/WSL/Ubuntu/ext4.vhdx")"
  d="$(docker_vhdx_size)"
  DOCKER_SIZE="$d"
  read_inner
  C_FREE=""
  if [ -n "${STORAGE_NOTICE_C_FREE+x}" ]; then C_FREE="$STORAGE_NOTICE_C_FREE"
  elif [ -d "$WIN" ]; then C_FREE="$(df_field "$WIN" 4)"; fi
  num "$C_FREE" || C_FREE=""
  if [ -d "$WIN/WSL" ] && [ -r "$WIN/WSL" ]; then
    [ -e "$WIN/WSL/compact.FAILED" ] && HANDS+=("仮想ディスクの縮めが失敗した印が在る(C:\\WSL\\compact.FAILED)")
  else
    INFO+=("C:\\WSL が読めない(縮めが失敗した印の有無も分からない)")
  fi
  lu="$(last_compact wsl)"; ld="$(last_compact docker)"
  su="$(small_gain wsl)"; sd="$(small_gain docker)"
  judge_disk Ubuntu "$u" "$LIMIT_UBUNTU_GB" "$lu" "$INNER" 1 "$STALE_DAYS_UBUNTU" "$su" "$SMALL_STALE_DAYS_UBUNTU"
  judge_disk Docker "$d" "$LIMIT_DOCKER_GB" "$ld" "" 0 "$STALE_DAYS_DOCKER" "$sd" "$SMALL_STALE_DAYS_DOCKER"
  SUMMARY+=" / C: の空き $(gbs "$C_FREE")"
  if [ -z "$C_FREE" ]; then
    INFO+=("C: の空きは読めない")
  elif [ "$C_FREE" -lt $(( C_LINE_GB * 1073741824 )) ]; then
    HANDS+=("C: の空きが $(gb "$C_FREE")GB(知らせの線 ${C_LINE_GB}GB より下)")
  fi
}

# 前の印の日から EVERY_DAYS 日たったか(印が無い・読めぬ時も「たった」)
week_passed() {
  local d t
  d="$(cat "$1" 2>/dev/null)" || return 0
  t="$(date -d "$d" +%s 2>/dev/null)" || return 0
  [ -n "$d" ] || return 0
  [ $(( (NOW - t) / 86400 )) -ge "$EVERY_DAYS" ]
}

# ── (b) 使用の記録と片づけの記録(daily だけ。読むだけ) ─────────────────
# $1=YYYY-MM-DD。今日から何日前か (読めぬ字は失敗)
days_ago() {
  local t
  t="$(date -d "$1" +%s 2>/dev/null)" || return 1
  printf '%s' $(( ($(date -d "$TODAY" +%s) - t) / 86400 ))
}
record_num() { sed -n "s/^# $1=\([0-9]\{1,15\}\)\$/\1/p" "$USAGE" 2>/dev/null | head -n 1; }

# USAGE=書き終わりの印が在る一番新しい使用の記録 (RECORD_MAX_DAYS 日より古ければ空)
# GO_TOTAL=Go の部品の byte (分からねば空)・DOCKER_INNER=Docker の中の使用の byte (分からねば空)
collect_usage() {
  local f d n w h k sum=0
  USAGE="" GO_TOTAL="" GO_OVER="" DOCKER_INNER=""
  [ -d "$ROOT/logs/usage_daily" ] || return 0
  for f in "$ROOT"/logs/usage_daily/????-??-??.tsv; do
    [ -f "$f" ] || continue
    d="${f##*/}"
    n="$(days_ago "${d%.tsv}")" || continue
    [ "$n" -ge 0 ] && [ "$n" -le "$RECORD_MAX_DAYS" ] || continue
    grep -qx '# complete=yes' "$f" 2>/dev/null || continue
    USAGE="$f"
  done
  if [ -z "$USAGE" ]; then
    INFO+=("Go の部品の量は読めない(${RECORD_MAX_DAYS} 日以内の使用の記録が無い)")
    return 0
  fi
  w="$(record_num go_workspace_mod_bytes)"
  h="$(record_num go_home_mod_bytes)"
  if [ -n "$w" ] && [ -n "$h" ]; then
    GO_TOTAL=$(( w + h ))
    GO_OVER=0
    if over "$GO_TOTAL" "$GO_LINE_GB"; then
      GO_OVER=1
      INFO+=("Go の部品が合わせて $(gb "$GO_TOTAL")GB(伺う線 ${GO_LINE_GB}GB。自動では消さない)")
    fi
  else
    INFO+=("Go の部品の量は読めない(直近の使用の記録に無い)")
  fi
  for k in images containers volumes build_cache; do
    n="$(record_num "docker_${k}_bytes")"
    [ -n "$n" ] || return 0
    sum=$(( sum + n ))
  done
  DOCKER_INNER="$sum"
}

# GC_OVER=1(続けてできない)・0(そうでない)・空(分からぬ)。GC_WHY=一番新しい訳の字
collect_gc() {
  local f="$ROOT/logs/docker_gc/runs.tsv" out bad days newest n
  GC_OVER="" GC_WHY=""
  [ -e "$f" ] || return 0
  if ! { [ -f "$f" ] && [ -r "$f" ]; }; then INFO+=("Docker の片づけの記録が読めない"); return 0; fi
  # 日ごとに 1 行 (日・ok か ng・訳)。その日に 1 つでも ok が在れば ok
  out="$(awk -F'\t' -v today="$TODAY" '
    NF == 0 { next }
    $1 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T/ && ($2 == "ok" || $2 == "ng") {
      d = substr($1, 1, 10); if (d > today) next
      seen[d] = 1; if ($2 == "ok") good[d] = 1; else why[d] = $3
      next }
    { bad++ }
    END { for (d in seen) print d, (good[d] ? "ok" : "ng"), (good[d] ? "-" : why[d]); if (bad) print "bad", bad }
  ' "$f" 2>/dev/null)" || { INFO+=("Docker の片づけの記録が読めない"); return 0; }
  bad="$(printf '%s\n' "$out" | awk '$1 == "bad" { print $2 }')"
  [ -z "$bad" ] || INFO+=("Docker の片づけの記録に読めない行が ${bad} 行")
  days="$(printf '%s\n' "$out" | grep -E '^[0-9]{4}-' | LC_ALL=C sort | tail -n "$GC_DAYS")"
  [ -n "$days" ] || return 0
  newest="$(printf '%s\n' "$days" | tail -n 1)"
  n="$(days_ago "${newest%% *}")" || return 0
  # 古い記録では判じない (走っていない事は見張りの役)
  [ "$n" -le "$RECORD_MAX_DAYS" ] || return 0
  GC_OVER=0
  [ "$(printf '%s\n' "$days" | awk '$2 == "ng"' | wc -l)" -ge "$GC_DAYS" ] || return 0
  GC_OVER=1
  case "${newest##* }" in
    running) GC_WHY="動いているコンテナが在る" ;;
    docker) GC_WHY="Docker が答えない" ;;
    repo) GC_WHY="作業の記録が読めない" ;;
    *) GC_WHY="片づけの記録に在る別の訳" ;;
  esac
  HANDS+=("Docker の片づけが ${GC_DAYS} 日続けてできていない(${GC_WHY})")
}

# ── boot ──────────────────────────────────────────────────────────────
if [ "$mode" = boot ]; then
  collect_disks
  printf '📦 容量: %s\n' "$SUMMARY"
  if [ "${#HANDS[@]}" -gt 0 ]; then
    joined="${HANDS[0]}"
    for h in "${HANDS[@]:1}"; do joined+=" / $h"; done
    printf '\033[1;31m⚠ 手が要る: %s\033[0m\n' "$joined"
  fi
  exit 0
fi

# ── daily ─────────────────────────────────────────────────────────────
log() { printf '%s [storage-notice] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >> "$STATE/daily.log"; }
mkdir -p "$STATE" || { echo "storage_notice: 控えの dir を作れぬ: $STATE" >&2; exit 1; }
exec 7>"$STATE/daily.lock"
flock -n 7 || { log "already running; skipped"; exit 0; }

collect_disks
collect_usage
collect_gc

# 全部の一覧(毎回上書き)
{
  printf '容量の知らせ %s\n' "$(date -d "@$NOW" '+%F %H:%M')"
  printf '%s\n' "$SUMMARY"
  for h in "${HANDS[@]}"; do printf '手が要る: %s\n' "$h"; done
  for i in "${INFO[@]}"; do printf '%s\n' "$i"; done
} > "$STATE/latest.txt.new" && mv -f -- "$STATE/latest.txt.new" "$STATE/latest.txt"

send_ntfy() {
  if [ -n "${STORAGE_NOTICE_NTFY:-}" ]; then
    # shellcheck disable=SC2086
    $STORAGE_NOTICE_NTFY "$1" >/dev/null 2>&1 7>&-
  else
    (cd "$ROOT" && bash scripts/ntfy.sh "$1") >/dev/null 2>&1 7>&-
  fi
}

# $1=印の file $2=1 (線の上)・0 (戻った)・空 (分からぬ。印に触れない) $3=文 (3 行)
# 線の上に出た時に 1 度。上のままなら EVERY_DAYS 日ごと。戻れば印を空にする。送れねば印を付けず、次の回に送る
notice_line() {
  local mark="$STATE/$1" sent
  case "$2" in
    1)
      if [ ! -s "$mark" ] || week_passed "$mark"; then
        send_ntfy "$3"
        sent=$?
        if [ "$sent" = 0 ]; then printf '%s\n' "$TODAY" > "$mark"; else log "notice could not be sent ($1) rc=$sent"; fi
      fi ;;
    0) : > "$mark" ;;
  esac
}

c_low="" text=""
if [ -n "$C_FREE" ]; then
  c_low=0
  if [ "$C_FREE" -lt $(( C_LINE_GB * 1073741824 )) ]; then
    c_low=1
    text="$(printf '済んだこと: C: の空きが %sGB まで減ったのを見つけました(知らせの線は %sGB)。\n頼むこと: 仮想ディスクの縮めか、C: の要らない物の片づけをお願いします。\n急ぎ: 忙しかった週の増え方(1 日 %sGB)なら、あと約 %s 日分です。' \
      "$(gb "$C_FREE")" "$C_LINE_GB" "$GB_PER_DAY" "$(awk -v f="$(gb "$C_FREE")" -v p="$GB_PER_DAY" 'BEGIN { printf "%d", f / p }')")"
  fi
fi
notice_line ntfy_c_low.date "$c_low" "$text"

docker_over="" text=""
if [ -n "$DOCKER_SIZE" ]; then
  docker_over=0
  if over "$DOCKER_SIZE" "$LIMIT_DOCKER_GB"; then
    docker_over=1
    inside=""
    [ -z "$DOCKER_INNER" ] || inside="。中の使用は $(gb "$DOCKER_INNER")GB"
    text="$(printf '済んだこと: Docker の仮想ディスクが %sGB になったのを見つけました(知らせの線は %sGB%s)。\n頼むこと: いまはありません。線より上のままなら、%s 日後にまた知らせます。\n急ぎ: ありません。' \
      "$(gb "$DOCKER_SIZE")" "$LIMIT_DOCKER_GB" "$inside" "$EVERY_DAYS")"
  fi
fi
notice_line ntfy_docker_disk.date "$docker_over" "$text"

text=""
if [ "$GC_OVER" = 1 ]; then
  case "$GC_WHY" in
    動いているコンテナが在る) ask="使い終わったコンテナが動いていたら、Docker Desktop で止めてください。" ;;
    Docker\ が答えない) ask="Docker Desktop が起きているかを見てください。" ;;
    *) ask="いまはありません。詳しい訳は将軍に聞いてください。" ;;
  esac
  text="$(printf '済んだこと: Docker の片づけが %s 日続けてできていないのを見つけました(訳: %s)。\n頼むこと: %s\n急ぎ: ありません。できない間は Docker の物が溜まります。' \
    "$GC_DAYS" "$GC_WHY" "$ask")"
fi
notice_line ntfy_docker_gc.date "$GC_OVER" "$text"

text=""
if [ "$GO_OVER" = 1 ]; then
  text="$(printf '済んだこと: Go の部品が合わせて %sGB になったのを見つけました(伺う線は %sGB)。\n頼むこと: 消してよいかを将軍に返事してください。返事が無ければ消しません。消しても、ふつうは次に使う時に取り直せます。\n急ぎ: ありません。' \
    "$(gb "$GO_TOTAL")" "$GO_LINE_GB")"
fi
notice_line ntfy_go_mod.date "$GO_OVER" "$text"

# dashboard.md の塊の差し替え(足し続けない)。知らせる物が無ければ塊を消す
block=""
for h in "${HANDS[@]}"; do block+="> - 🚨 手が要る: $h"$'\n'; done
for i in "${INFO[@]}"; do block+="> - $i"$'\n'; done
if [ -n "$block" ]; then
  block="> 📦 容量の知らせ($TODAY・知らせるだけで何も消さない。全部は logs/storage_notice/latest.txt)"$'\n'"> - $SUMMARY"$'\n'"${block%$'\n'}"
fi

start='<!-- STORAGE_NOTICE_START -->'
end='<!-- STORAGE_NOTICE_END -->'
fail() { log "$*"; echo "storage_notice: $*" >&2; exit 1; }
if [ ! -f "$BOARD" ]; then
  [ -z "$block" ] && { log "done (no board, nothing to tell)"; exit 0; }
  fail "dashboard.md が無い: $BOARD"
fi
board="$(realpath -- "$BOARD")" || fail "dashboard.md の路を解けぬ"
# 印は「無い」か「開きと閉じが 1 つずつこの順」だけを扱う。崩れていれば書かない
marks="$(awk -v s="$start" -v e="$end" '$0 == s { printf "s" } $0 == e { printf "e" }' "$board")" || fail "dashboard.md を読めぬ"
case "$marks" in
  "") [ -z "$block" ] && { log "done (nothing to tell)"; exit 0; } ;;
  se) ;;
  *) fail "dashboard.md の印が 1 組に揃わぬゆえ書かぬ" ;;
esac
# 別の書き手が間に書いたら読み直す(3 回まで)。書き掛けの file は控えの dir に置く
for _ in 1 2 3; do
  before="$(stat -c '%y %s %i' -- "$board")" || fail "dashboard.md を読めぬ"
  new="$STATE/dashboard.new"
  S="$start" E="$end" TEXT="$block" awk '
    BEGIN { s = ENVIRON["S"]; e = ENVIRON["E"]; text = ENVIRON["TEXT"] }
    $0 == s { skip = 1; next }
    $0 == e { skip = 0; next }
    skip { next }
    { l[++n] = $0; if (!at && /^最終更新/) at = n }
    END {
      if (!at) at = 1
      for (i = 1; i <= n; i++) {
        print l[i]
        if (i == at && text != "") { print s; print text; print e }
      }
      if (n == 0 && text != "") { print s; print text; print e }
    }
  ' "$board" > "$new" || fail "dashboard.md を作り直せぬ"
  cmp -s -- "$new" "$board" && { log "done (board unchanged)"; exit 0; }
  if [ "$(stat -c '%y %s %i' -- "$board")" = "$before" ]; then
    chmod --reference="$board" -- "$new" && mv -f -- "$new" "$board" && { log "done (board written)"; exit 0; }
    fail "dashboard.md を書けぬ"
  fi
done
fail "dashboard.md が書き換わり続けたゆえ書かぬ"
