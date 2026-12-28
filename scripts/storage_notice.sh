#!/usr/bin/env bash
# storage_notice.sh — 溜まる物を知らせる。知らせるだけで、何も消さず、縮めず、設定も替えない。
#
#   bash scripts/storage_notice.sh boot    陣立ての画面に 1〜3 行(量は測らない。控えの値と刻を読む)
#   bash scripts/storage_notice.sh daily   日に 1 度(schedule-daily から)。量を測り、dashboard.md の塊を
#                                          差し替え、下の線を越えた時だけ ntfy を出す
#   bash scripts/storage_notice.sh compact 詰め直しの結果の知らせだけ (wsl_resume.sh が起こした後に呼ぶ。daily も同じ事を打つ)。
#     compact.log の最後の RESULT の行が ok なら前後の大きさと C: の空きを 1 通。compact.FAILED が在るか
#     最後の行が fail なら 1 通。同じ事は 2 度送らない (同じ日の書き足しも 1 通のまま)。
#
# ntfy の線 (daily だけ。線の上のままなら 7 日ごと・戻れば印を消す。読めぬ時は送らず、印にも触れない):
#   C: の空きが 150GB より下 / Docker の仮想ディスクが上限 (30GB) を超える /
#   Docker の片づけが、記録の在る日で数えて 3 日続けてできない (logs/docker_gc/runs.tsv。列=刻・ok か ng・
#   訳の符号 -|running|docker|repo|other・字。新しい行が 3 日より古ければ判じない) /
#   Go の部品 2 か所が合わせて 5GB を超える (logs/usage_daily/ の 3 日以内の記録を読む。自動では消さない)。
#   別の形の 2 つ:
#     詰め直しで 10GB 以上戻る見込み (か、見込みが出ないまま) で 7 日走れない → 訳を付けて (上の線と同じく 7 日ごと)。
#     中の / が 200GB より下 (広げ戻しが済んでいない) → 毎日 1 通。
#
# 知らせる物 (.work の残り・.keep の古い控え・.trials は、残した写しの台帳 kept_copies.py が持つ。ここでは見ない):
#       2 つの仮想ディスク(vhdx)の file の大きさ・最後に縮んだ日・C: の空き・詰め直しで戻る見込み。
#       Docker の上限超え・長く縮んでいない・C: の空きが少ない・compact.FAILED が在る・中の / が小さい。
#       読めない物は「読めない」と出す。
#       中の使用は df の値でなく、縮めの script と同じ値 = C:\WSL\wsl-state.txt の 1 つ目の数
#       (/ の 1MiB の区切りのうち 1 塊でも使っている物の合計。wsl_state.sh が書く)。
#       戻る見込み = file の大きさ - 同じ行の 5 つ目の数 (詰め直しの後の大きさ)。3 つの形の行は見込みなし。
# 赤い字(手が要る)は次の時だけ: compact.FAILED が在る / C: の空きが線より下 / 中の / が 200GB より下 /
#   Docker が上限超えのまま長く縮んでいない / Ubuntu が 10GB 以上戻る見込みのまま長く縮んでいない
#   (見込みが無い時は赤にせず知らせるだけ)。
#   「長く」は Ubuntu が 7 日、Docker が 31 日。縮めの側は Docker だけの回が 30 日に 1 度ゆえ、その回を逃した次の日から。
#   前の縮めの戻りが小さかったディスクは、縮めの側が間を空けるゆえ、Ubuntu は 31 日、Docker は 91 日。
#
# 旗: config/settings.yaml の features.storage_notice (off|on。欄が無い時も空も未知の値も off)。
#   off なら何も読まず、何も書かず、何も出さずに exit 0。
# Windows の側で読むのは、file の大きさ・compact.FAILED・compact.log の末・wsl-state.txt・試しの file の有無だけ
# (compact.log と compact.FAILED は頭の BOM と行末の CR が在っても同じに読む)。
# 下の線・日数は Windows の縮めの script (compact-wsl.ps1) の値の写し。あちらを替えたらここも替える
# (食い違えば tests/unit/test_storage_notice.bats が赤になる)。
# GB は 1024 が底。
#
# 環境変数(試験の差替口):
#   STORAGE_NOTICE_ROOT        repo の root (既定=この script の repo)
#   STORAGE_NOTICE_WIN         Windows の C: の根 (既定=/mnt/c)
#   STORAGE_NOTICE_C_FREE      C: の空きの byte (既定=df の Available)
#   STORAGE_NOTICE_NOW         今の刻 "YYYY-MM-DD HH:MM:SS"
#   STORAGE_NOTICE_NTFY        知らせの command。文を $1 で受ける (既定=bash scripts/ntfy.sh)
#   STORAGE_NOTICE_ROOT_GB     中の / の大きさ GB (既定=stat -f /)
#   STORAGE_NOTICE_ROOT_FREE   中の / の空きの byte (既定=df の Available)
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
LIMIT_DOCKER_GB=30     # 縮めの script の上限 (LimitGB) の写し
STATE_MAX_DAYS=3       # これより古い wsl-state.txt は使わない (縮めの script の UsedMaxDays)
SMALL_GAIN_GB=5        # 前の縮めの戻りがこれ未満なら「小さい」(同 SmallGainGB)
SMALL_STALE_DAYS_UBUNTU=31  # 戻りが小さい後は 30 日 (同 SmallRetryDays) 待つ。それを逃した次の日
SMALL_STALE_DAYS_DOCKER=91  # 同じく Docker は 90 日 (同 SmallProbeDays) 待つ。それを逃した次の日
STALE_DAYS_UBUNTU=7    # 縮めのきっかけに週 1 度の回が在るゆえ、7 日縮まねば回を逃している
STALE_DAYS_DOCKER=31   # Docker だけの回は 30 日に 1 度 (縮めの script の DockerEveryDays)。それを逃した次の日
START_GB=10            # 戻る見込みがこれ以上なら走る (縮めの script の MinReclaimGB)
STUCK_DAYS=7           # 線以上のままこの日数走れなければ知らせる
ROOT_LOW_GB=200        # 中の / がこれより小さければ、広げ戻しが済んでいない
C_LINE_GB=150          # 一番忙しかった 5 日の増え(142.5GB)を丸ごと受けられる空き
GB_PER_DAY=28.5        # 同じ 5 日の 1 日あたり
EVERY_DAYS=7           # 続いている ntfy の間隔
GO_LINE_GB=5           # Go の部品 (2 か所の合わせ) の伺う線
GC_DAYS=3              # Docker の片づけがこの日数続けてできぬ時に知らせる
RECORD_MAX_DAYS=3      # これより古い記録では判じない

mode="${1:-}"
case "$mode" in
  boot|daily|compact) [ $# -eq 1 ] || { echo "usage: storage_notice.sh boot|daily|compact" >&2; exit 2; } ;;
  *) echo "usage: storage_notice.sh boot|daily|compact" >&2; exit 2 ;;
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
# $1 (byte) が $2 GB 以上か。小数 1 桁に丸めてから見る
at_least() { awk -v g="$(gb "$1")" -v l="$2" 'BEGIN { exit !(g + 0 >= l) }'; }
# Windows の側の file: 行末の CR と頭の BOM を除く
plain() { tr -d '\r' | sed 's/^\xef\xbb\xbf//'; }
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
  printf '%s\n' "$tail_text" | plain \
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
# 中の使用を INNER (byte)、詰め直しの後の大きさの見込みを EST (byte) に入れる。行は 3 つか 5 つの数。
# 使えぬ時は INNER を空にし、訳を INNER_WHY に入れる。3 つの形は EST が空 (見込みなし)
read_inner() {
  local f="$WIN/WSL/wsl-state.txt" at text
  INNER="" INNER_WHY="読めない" EST=""
  [ -f "$f" ] && [ -r "$f" ] || return 0
  at="$(timeout 10 stat -c %Y -- "$f" 2>/dev/null)" && num "$at" || return 0
  if [ $(( NOW - at )) -gt $(( STATE_MAX_DAYS * 86400 )) ]; then INNER_WHY="${STATE_MAX_DAYS} 日より古い"; return 0; fi
  text="$(timeout 10 head -c 80 -- "$f" 2>/dev/null | plain)" || return 0
  [[ "$text" =~ ^([0-9]{1,15})\ [0-9]{1,12}\ [0-9]{1,12}(\ [0-9]{1,4}\ ([0-9]{1,15}))?$ ]] || return 0
  local used="${BASH_REMATCH[1]}" after="${BASH_REMATCH[3]}"
  # 1GB に満たぬ数は、縮めの script も使わない
  [ "$used" -ge 1073741824 ] || return 0
  INNER="$used" INNER_WHY=""
  if [ -n "$after" ] && [ "$after" -ge 1073741824 ]; then EST="$after"; fi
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

# Ubuntu: 上限は無い。詰め直しで戻る見込みで見る。$1=file の byte(空=読めぬ) $2=最後の縮め
# $3=前の戻りが小さい時はその GB (ほかは空)
judge_ubuntu() {
  local size="$1" last="$2" small="$3" days="" stale=0 stale_days="$STALE_DAYS_UBUNTU" gain="" part
  [ -z "$small" ] || stale_days="$SMALL_STALE_DAYS_UBUNTU"
  case "$last" in
    unreadable) INFO+=("Ubuntu の仮想ディスクを最後に縮めた日は読めない(C:\\WSL\\compact.log)") ;;
    none) stale=1 ;;
    *) days=$(( (NOW - last) / 86400 )); [ "$days" -ge "$stale_days" ] && stale=1 ;;
  esac
  [ -n "$size" ] || INFO+=("Ubuntu の仮想ディスクの大きさは読めない")
  part="Ubuntu の仮想ディスク $(gbs "$size")("
  if [ -n "$INNER" ]; then part+="中の使用(1MB の区切りで数えた) $(gbs "$INNER")"; else part+="中の使用 $INNER_WHY"; fi
  [ -n "$INNER" ] || INFO+=("Ubuntu の中の使用(C:\\WSL\\wsl-state.txt)は$INNER_WHY")
  if [ -n "$EST" ] && [ -n "$size" ]; then
    gain=$(( size - EST ))
    part+="・詰め直しの後の見込み $(gbs "$EST")・戻る見込み "
    # 0 以下 (小数 1 桁に丸めて見る) は、負の数を出さない
    if over "$gain" 0; then part+="$(gb "$gain")GB"; else part+="ほぼ無し"; fi
  else
    part+="・詰め直しの見込みなし"
    [ -z "$INNER" ] || [ -n "$EST" ] || INFO+=("Ubuntu の詰め直しの見込みが出ていない")
  fi
  part+="・縮めた日 $(compact_text "$last"))"
  SUMMARY+="${SUMMARY:+ / }$part"

  local since="記録に縮めた行が無い"
  [ -n "$days" ] && since="${days} 日縮んでいない"
  if [ "$stale" = 1 ] && [ -n "$gain" ] && at_least "$gain" "$START_GB"; then
    HANDS+=("Ubuntu の仮想ディスクは $(gb "$gain")GB 戻る見込みのまま、$since")
    return 0
  fi
  [ "$stale" != 1 ] || INFO+=("Ubuntu の仮想ディスクは $since")
  if [ -n "$small" ] && [ -n "$gain" ] && at_least "$gain" "$START_GB"; then
    INFO+=("Ubuntu は前の縮めの戻りが ${small}GB と小さく、縮めの側は間を空けている")
  fi
}

# Docker: 上限と、縮んでいない日数で見る。$1=file の byte $2=最後の縮め $3=前の戻りが小さい時はその GB
judge_docker() {
  local size="$1" last="$2" small="$3" days="" stale=0 stale_days="$STALE_DAYS_DOCKER" part
  [ -z "$small" ] || stale_days="$SMALL_STALE_DAYS_DOCKER"
  part="Docker の仮想ディスク $(gbs "$size")(上限 ${LIMIT_DOCKER_GB}GB"
  case "$last" in
    unreadable) INFO+=("Docker の仮想ディスクを最後に縮めた日は読めない(C:\\WSL\\compact.log)") ;;
    none) stale=1 ;;
    *) days=$(( (NOW - last) / 86400 )); [ "$days" -ge "$stale_days" ] && stale=1 ;;
  esac
  [ -n "$size" ] || INFO+=("Docker の仮想ディスクの大きさは読めない")
  part+="・縮めた日 $(compact_text "$last"))"
  SUMMARY+="${SUMMARY:+ / }$part"

  local since="記録に縮めた行が無い"
  [ -n "$days" ] && since="${days} 日縮んでいない"
  if [ -n "$size" ] && over "$size" "$LIMIT_DOCKER_GB"; then
    if [ "$stale" = 1 ]; then
      HANDS+=("Docker の仮想ディスクが上限 ${LIMIT_DOCKER_GB}GB を超えたまま、$since($(gb "$size")GB)")
    else
      INFO+=("Docker の仮想ディスクが上限 ${LIMIT_DOCKER_GB}GB を超えている($(gb "$size")GB)")
      [ -z "$small" ] || INFO+=("Docker は前の縮めの戻りが ${small}GB と小さく、縮めの側は間を空けている")
    fi
  elif [ "$stale" = 1 ]; then
    INFO+=("Docker の仮想ディスクは $since")
  fi
}

# 中の / の大きさ (GB) と空き (byte)。読めねば空
read_root() {
  local bs blocks
  if [ -n "${STORAGE_NOTICE_ROOT_GB+x}" ]; then ROOT_GB="$STORAGE_NOTICE_ROOT_GB"
  else
    read -r bs blocks < <(timeout 10 stat -f -c '%S %b' / 2>/dev/null)
    ROOT_GB=""
    num "${bs:-}" && num "${blocks:-}" && ROOT_GB=$(( bs * blocks / 1073741824 ))
  fi
  num "$ROOT_GB" || ROOT_GB=""
  if [ -n "${STORAGE_NOTICE_ROOT_FREE+x}" ]; then ROOT_FREE="$STORAGE_NOTICE_ROOT_FREE"
  else ROOT_FREE="$(df_field / 4)"; fi
  num "$ROOT_FREE" || ROOT_FREE=""
}

collect_disks() {
  local u d lu ld su sd
  u="$(file_size "$WIN/WSL/Ubuntu/ext4.vhdx")"
  UBUNTU_SIZE="$u"
  d="$(docker_vhdx_size)"
  DOCKER_SIZE="$d"
  read_inner
  C_FREE=""
  if [ -n "${STORAGE_NOTICE_C_FREE+x}" ]; then C_FREE="$STORAGE_NOTICE_C_FREE"
  elif [ -d "$WIN" ]; then C_FREE="$(df_field "$WIN" 4)"; fi
  num "$C_FREE" || C_FREE=""
  if [ -d "$WIN/WSL" ] && [ -r "$WIN/WSL" ]; then
    [ -e "$WIN/WSL/compact.FAILED" ] && HANDS+=("仮想ディスクの詰め直しが失敗した印が在る(C:\\WSL\\compact.FAILED)")
  else
    INFO+=("C:\\WSL が読めない(詰め直しが失敗した印の有無も分からない)")
  fi
  lu="$(last_compact wsl)"; ld="$(last_compact docker)"
  LAST_UBUNTU="$lu"
  su="$(small_gain wsl)"; sd="$(small_gain docker)"
  judge_ubuntu "$u" "$lu" "$su"
  judge_docker "$d" "$ld" "$sd"
  read_root
  if [ -n "$ROOT_GB" ] && [ "$ROOT_GB" -lt "$ROOT_LOW_GB" ]; then
    HANDS+=("Ubuntu の中の大きさが ${ROOT_GB}GB しかない(元の大きさに戻っていない・空き $(gbs "$ROOT_FREE"))")
  fi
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

# ── 知らせ ─────────────────────────────────────────────────────────────
log() { printf '%s [storage-notice] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >> "$STATE/daily.log"; }

send_ntfy() {
  if [ -n "${STORAGE_NOTICE_NTFY:-}" ]; then
    # shellcheck disable=SC2086
    $STORAGE_NOTICE_NTFY "$1" >/dev/null 2>&1 6>&- 7>&-
  else
    (cd "$ROOT" && bash scripts/ntfy.sh "$1") >/dev/null 2>&1 6>&- 7>&-
  fi
}

# compact.log の最後の RESULT の行 (BOM と CR を除く)。無ければ空
result_line() {
  local log="$WIN/WSL/compact.log"
  [ -f "$log" ] && [ -r "$log" ] || return 0
  timeout 10 tail -n 500 -- "$log" 2>/dev/null | plain \
    | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} RESULT (ok|skip|fail) reason=[a-z-]+( |$)' | tail -n 1
  return 0
}
# $1=行 $2=欄の名。無ければ空
result_field() {
  local re=" $2=([^ ]+)( |\$)"
  [[ "$1" =~ $re ]] && printf '%s' "${BASH_REMATCH[1]}"
}
result_word() { [[ "$1" =~ \ RESULT\ (ok|skip|fail)\  ]] && printf '%s' "${BASH_REMATCH[1]}"; }
# "前/後" の欄を 前→後GB に。どちらかが分からねば「分からない」
pair() {
  if [[ "$1" =~ ^([0-9]+(\.[0-9]+)?)/([0-9]+(\.[0-9]+)?)$ ]]; then
    printf '%s→%sGB' "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]}"
  else
    printf '分からない'
  fi
}
# ディスクの欄。前の大きさだけが在るディスクは、この回は触っていない
disk_pair() {
  if [[ "$1" =~ ^[0-9]+(\.[0-9]+)?/-$ ]]; then printf '触っていない'; else pair "$1"; fi
}
reason_text() {
  case "$1" in
    done) printf '済み' ;;
    outside-window) printf '夜の時間の外だった' ;;
    cooldown|too-soon) printf '前の回から日が浅い' ;;
    below-line) printf '戻る量が線より少ないと出た' ;;
    no-estimate) printf '見込みが出なかった' ;;
    small-last) printf '前の回の戻りが小さかった' ;;
    not-quiet) printf '静かな時間が無かった' ;;
    in-use) printf '使っている人が居た' ;;
    too-late) printf '時間が遅くなった' ;;
    cleanup-late) printf '片づけが時間内に終わらなかった' ;;
    interrupted) printf '前の回が途中で切れた' ;;
    unverified) printf '前の控えが確かめ済みでない' ;;
    backup-place) printf '控えの置き場が使えない' ;;
    helper) printf '手伝いが答えない' ;;
    trim-failed) printf '空きの知らせに失敗した' ;;
    selftest) printf '試しが通らず、今夜は詰め直していない' ;;
    size-unknown) printf '大きさが読めず詰め直していない' ;;
    refused) printf 'これ以上小さくできないと断られた' ;;
    compact-only) printf 'Ubuntu は詰め直さず Docker だけの回だった' ;;
    no-target) printf '詰め直しの目安が出せず詰め直していない' ;;
    disk-busy) printf 'ディスクが時間内に空かず、途中でやめた' ;;
    backup) printf '控えに失敗した' ;;
    shrink) printf '詰め直しの途中で失敗した' ;;
    shrink-check) printf '詰め直しの前の検査で止まった' ;;
    grow) printf '元の大きさに戻すのに失敗した' ;;
    grow-stopped) printf '元の大きさに戻す失敗が続き、自分では打たなくなった' ;;
    compact) printf '最後の詰めに失敗した' ;;
    check) printf '起こした後の確かめに落ちた' ;;
    error) printf '本体の失敗' ;;
    *) printf '%s' "$1" ;;
  esac
}
# $1=RESULT の行。本体は縮めと広げ戻しの失敗を同じ shrink で書くので、段の欄から言える所まで言う
line_reason() {
  local r
  r="$(result_field "$1" reason)"
  case "$r:$(result_field "$1" stage1):$(result_field "$1" stage2)" in
    shrink:-:*) printf '詰め直しの、小さくする途中で失敗した' ;;
    shrink:[0-9]*:[0-9]*) printf '詰め直しの、元の大きさに戻す途中で失敗した' ;;
    *) reason_text "$r" ;;
  esac
}
# 最後の RESULT の行の訳。行が無ければ $1
last_reason() {
  local line
  line="$(result_line)"
  if [ -n "$line" ]; then line_reason "$line"; else printf '%s' "$1"; fi
}

# 通った知らせと失敗の知らせ。同じ事は 2 度送らない。送れねば印を付けず、次の回に送る
compact_notices() {
  local mark="$WIN/WSL/compact.FAILED" line word text markkey="-" linekey="-" day="" sentmark="-" sentline="-" why
  [ -d "$WIN/WSL" ] && [ -r "$WIN/WSL" ] || return 0
  exec 6>"$STATE/compact.lock"
  flock -w 60 6 || { log "compact notices: lock busy"; exec 6>&-; return 0; }
  line="$(result_line)"
  word="$(result_word "$line")"
  if [ -e "$mark" ]; then
    markkey="$({ timeout 10 cat -- "$mark" 2>/dev/null || echo unreadable; } | plain | sha256sum | cut -d' ' -f1)"
  fi
  # 同じ訳の失敗が続く間は、初めの 1 通と EVERY_DAYS 日ごとの 1 通。晩ごとの行と印の書き足しでは送り直さない。
  # 試しの残りが在る形は別の鍵にする (残りを外した後にまた落ちたら、新しい事)
  if [ "$word" = fail ]; then
    linekey="fail:$(result_field "$line" reason)"
    if [ "$linekey" = fail:selftest ] && compgen -G "$WIN/WSL/shrinktest/ext4.vhdx*" >/dev/null; then linekey=fail:selftest:left; fi
  fi
  if [ -r "$STATE/compact_failed.sent" ]; then read -r day sentmark sentline < "$STATE/compact_failed.sent" || true; fi
  : "${sentmark:=-}" "${sentline:=-}"
  # 通った回が在れば、次の失敗は新しい事
  [ "$word" != ok ] || sentline=-
  # 印が消えれば、次に出た印は新しい事
  [ "$markkey" != - ] || sentmark=-
  local due="" n
  if [ "$linekey" != - ]; then
    if [ "$linekey" != "$sentline" ]; then due=1
    # 7 日ごとの 1 通は、失敗が今も続いている (行が新しい) 時だけ
    elif n="$(days_ago "$day")" && [ "$n" -ge "$EVERY_DAYS" ] && n="$(days_ago "${line:0:10}")" && [ "$n" -le "$RECORD_MAX_DAYS" ]; then due=1; fi
  elif [ "$markkey" != - ] && [ "$markkey" != "$sentmark" ]; then due=1; fi
  if [ -n "$due" ]; then
    why="印(C:\\WSL\\compact.FAILED)に書いてある"
    [ "$word" != fail ] || why="$(line_reason "$line")"
    # 通らなかった試しの残りは道具が消さない。次に試す前の 1 行を先に知らせる
    local ask=""
    if [ "$linekey" = fail:selftest:left ]; then
      ask="試しの残りが在るので、陣が直した後、もう 1 度試す前に打っていただく行があります(C:\\WSL\\lord_sheet.md の「試しが不合格と出た時」)。今は打たなくてよいです。"
    fi
    text="$(printf '済んだこと: 仮想ディスクの詰め直しの失敗を見つけました(訳: %s)。\n頼むこと: 将軍に「詰め直しの失敗を見て」と伝えてください。%s\n急ぎ: 今日のうちに見てください。' "$why" "$ask")"
    # 同じ日の書き足し (起こしの失敗の後に本体が 1 行足す等) は、同じ 1 件として送らない
    if [ "$day" = "$TODAY" ] || send_ntfy "$text"; then
      [ "$linekey" != - ] || linekey="$sentline"
      printf '%s %s %s\n' "$TODAY" "$markkey" "$linekey" > "$STATE/compact_failed.sent"
    else
      log "notice could not be sent (compact failed)"
    fi
  else
    # 続いている失敗の晩の印の書き足しは、知らせた事にする (次の「走らない晩」に送り直さない)
    [ "$linekey" = - ] || sentmark="$markkey"
    [ "$linekey" != - ] || linekey="$sentline"
    printf '%s %s %s\n' "${day:--}" "$sentmark" "$linekey" > "$STATE/compact_failed.sent"
  fi
  # ok の行は陣を起こす前に書かれる。その後に印が付いた (起こした後の確かめが落ちた) 回は「通った」と言わない
  if [ "$word" = ok ] && [ -e "$mark" ]; then
    local ran marked
    ran="$(date -d "${line:0:19}" +%s 2>/dev/null)"
    marked="$(timeout 10 stat -c %Y -- "$mark" 2>/dev/null)"
    if ! num "${ran:-x}" || ! num "${marked:-x}" || [ "$marked" -ge "$ran" ]; then word=""; fi
  fi
  if [ "$word" = ok ] && [ "$line" != "$(cat "$STATE/compact_ok.sent" 2>/dev/null)" ]; then
    local head reason
    # 古い行は今の知らせにしない
    if n="$(days_ago "${line:0:10}")" && [ "$n" -le "$RECORD_MAX_DAYS" ]; then
      reason="$(result_field "$line" reason)"
      # 「通った」と言うのは ok done だけ
      case "$reason" in
        done) head="仮想ディスクの詰め直しが通りました" ;;
        refused) head="仮想ディスクはこれ以上小さくできないと断られたのを見つけました(失敗ではありません)" ;;
        compact-only) head="Ubuntu は詰め直さず、Docker の仮想ディスクだけを詰めました" ;;
        *) head="仮想ディスクの詰め直しの記録を見つけました(訳: $(reason_text "$reason"))" ;;
      esac
      text="$(printf '済んだこと: %s。Ubuntu %s・Docker %s・C の空き %s。\n頼むこと: いまはありません。\n急ぎ: ありません。' "$head" \
        "$(disk_pair "$(result_field "$line" ubuntu)")" "$(disk_pair "$(result_field "$line" docker)")" "$(pair "$(result_field "$line" cfree)")")"
      if send_ntfy "$text"; then printf '%s\n' "$line" > "$STATE/compact_ok.sent"
      else log "notice could not be sent (compact ok)"; fi
    fi
  fi
  exec 6>&-
}

# ── boot ──────────────────────────────────────────────────────────────
if [ "$mode" = boot ]; then
  collect_disks
  printf '📦 容量: %s\n' "$SUMMARY"
  if [ "${#HANDS[@]}" -gt 0 ]; then
    joined="${HANDS[0]}"
    for h in "${HANDS[@]:1}"; do joined+=" / $h"; done
    printf '\033[1;31m⚠ 手が要る: %s(この行を将軍に伝えてください)\033[0m\n' "$joined"
  fi
  exit 0
fi

# ── daily ─────────────────────────────────────────────────────────────
mkdir -p "$STATE" || { echo "storage_notice: 控えの dir を作れぬ: $STATE" >&2; exit 1; }
if [ "$mode" = compact ]; then
  compact_notices
  exit 0
fi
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

compact_notices

# 線以上 (か見込みが出ない) のまま STUCK_DAYS 日走れなければ知らせる。大きさが読めぬ時は印に触れない
stuck="" text=""
if [ -n "$UBUNTU_SIZE" ]; then
  stuck=0
  if [ -z "$EST" ] || at_least $(( UBUNTU_SIZE - EST )) "$START_GB"; then
    first="$(cat "$STATE/repack_due_since" 2>/dev/null)"
    ran=""
    line="$(result_line)"
    # Docker だけの回の ok は、Ubuntu が走った事にしない (ubuntu= の後ろの大きさが無い)
    [ "$(result_word "$line")" != ok ] || ! [[ "$(result_field "$line" ubuntu)" =~ /[0-9] ]] || ran="${line:0:10}"
    if num "$LAST_UBUNTU"; then
      d="$(date -d "@$LAST_UBUNTU" +%F)"
      [[ "$d" > "$ran" ]] && ran="$d"
    fi
    # 走った日より後から数え直す
    if ! [[ "$first" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { [ -n "$ran" ] && ! [[ "$first" > "$ran" ]]; }; then first="$TODAY"; fi
    printf '%s\n' "$first" > "$STATE/repack_due_since"
    if n="$(days_ago "$first")" && [ "$n" -ge "$STUCK_DAYS" ]; then
      stuck=1
      if [ -n "$EST" ]; then what="戻る見込み $(gb $(( UBUNTU_SIZE - EST )))GB"; else what="見込みが出ていない"; fi
      text="$(printf '済んだこと: 仮想ディスクの詰め直しが %s 日走れていないのを見つけました(%s・訳: %s)。\n頼むこと: 将軍に「詰め直しが走れていない訳を見て」と伝えてください。\n急ぎ: ありません。' \
        "$n" "$what" "$(last_reason 走った記録が無い)")"
    fi
  else
    : > "$STATE/repack_due_since"
  fi
fi
notice_line ntfy_repack_stuck.date "$stuck" "$text"

# 中の / が小さい間は毎日 1 通
if [ -n "$ROOT_GB" ]; then
  if [ "$ROOT_GB" -lt "$ROOT_LOW_GB" ]; then
    if [ "$(cat "$STATE/ntfy_root_low.date" 2>/dev/null)" != "$TODAY" ]; then
      text="$(printf '済んだこと: Ubuntu の中の大きさが %sGB のままで、元の大きさに戻っていないのを見つけました(空き %s・訳: %s)。\n頼むこと: 将軍に「Ubuntu の大きさを見て」と伝えてください。\n急ぎ: あります。空きが無くなると陣が止まります。' \
        "$ROOT_GB" "$(gbs "$ROOT_FREE")" "$(last_reason 記録が無い)")"
      if send_ntfy "$text"; then printf '%s\n' "$TODAY" > "$STATE/ntfy_root_low.date"
      else log "notice could not be sent (root low)"; fi
    fi
  else
    : > "$STATE/ntfy_root_low.date"
  fi
fi

c_low="" text=""
if [ -n "$C_FREE" ]; then
  c_low=0
  if [ "$C_FREE" -lt $(( C_LINE_GB * 1073741824 )) ]; then
    c_low=1
    text="$(printf '済んだこと: C: の空きが %sGB まで減ったのを見つけました(知らせの線は %sGB)。\n頼むこと: 将軍に「C の空きを見て」と伝えてください。\n急ぎ: 忙しかった週の増え方(1 日 %sGB)なら、あと約 %s 日分です。' \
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
