#!/usr/bin/env bash
# push_notice.sh — 殿への「push 待ち」の知らせを、知らせるべき時だけ1行出す (cmd_279・殿の命 2026-11-15)
#
# 殿の命: push 待ちは毎回の報告に載せぬ。知らせるのは
#   (a) その日の最初の殿への報告に1行だけ
#   (b) 前回の push から、本陣で未 push が 50 本を超えたとき(超えた時に1回・数が戻るまで繰り返さぬ)
# peak-sim の push は不要=数えず、知らせの行にも 50 本超えの判定にも出さぬ(殿の命 2026-11-30・cmd_315)。
# だけ。数は git が数えた実数(git rev-list --count origin/main..main)。
#
# 将軍は lord_reports の unread を見るのと同じ時に、これを1回呼ぶ。何も出なければ何も言わぬ。
# 出た1行をそのまま殿への報告に添える。判定と記憶はこのスクリプトの状態ファイルが持つ
# (将軍の会話の記憶に頼らぬ。/clear・compaction の後でも二重に知らせず漏らさぬ)。
#
# 使い方:
#   bash scripts/push_notice.sh            判定して、知らせるべき時だけ1行を標準出力へ。状態を更新する。
#   bash scripts/push_notice.sh status     状態と現在の数を表示(状態は変えぬ)。確認用。
#   bash scripts/push_notice.sh seed --daily=<YYYY-MM-DD> [--over=<repo名>[,<repo名>...]]
#       状態を明示的に書く(導入時の初期状態を置く用。通常は使わぬ)。
#
# Line format (one line even when (a) and (b) fire together):
#   repos the fleet pushes itself:  「陣が押す未 push: 本陣 N 本(self_push.sh で押す・殿の push は不要)」
#   repos the Lord pushes:          「push 待ち: <repo名> N 本」
#   both: the Lord's part first, joined with 「。」. A repo over the limit adds 「(50 本超: <repo名>)」 at the end.
# This repository's main is pushed by the fleet (scripts/self_push.sh), so its count never asks the Lord to push.
#
# 状態ファイル(queue/push_notice_state.txt・.gitignore の * で追跡外・commit しない):
#   daily <YYYY-MM-DD>        その日に (a) を知らせた日付
#   over <repo名>             その repo の 50 本超えを知らせ済み(数が 50 以下に戻ると消える)
#
# 守り:
#   - 排他は <状態>.lock への flock。書き換えは同じディレクトリの一時ファイル→mv の原子置換。
#   - 状態ファイルが読めぬ形なら何も書き換えず exit 3(黙って壊すより止まる側)。
#   - repo の数が取れぬ(origin/main が無い等)ときは、その repo を stderr に警告して数えず、(b) の判定からも外す。
#     全 repo が取れぬときは exit 4(黙って「知らせなし」にせぬ)。
#   - git の読み取りだけ。push・fetch・作業木の書き換えは一切しない。
#
# 環境変数(試験で差し替える):
#   PUSH_NOTICE_STATE   状態ファイルの場所(既定: <このスクリプトの親>/queue/push_notice_state.txt)
#   PUSH_NOTICE_REPOS   数える repo。「名前=パス」を空白区切り(既定: 本陣=<このスクリプトの親> のみ。
#                       peak-sim は既定に含めぬ。試験や臨時に他の repo を数えたい時だけ、ここで渡す)
#   PUSH_NOTICE_SELF_REPOS  space-separated repo names the fleet pushes itself (default: 本陣; empty = none)
#   PUSH_NOTICE_TODAY   「今日」の日付 YYYY-MM-DD(既定: date +%F)
#   PUSH_NOTICE_LIMIT   (b) の閾値(既定 50。この数『を超えた』とき)
#
# 終了コード: 0 成功 / 2 使い方の誤り / 3 状態ファイルが壊れている / 4 どの repo も数えられぬ

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
STATE="${PUSH_NOTICE_STATE:-$ROOT_DIR/queue/push_notice_state.txt}"
REPOS="${PUSH_NOTICE_REPOS:-本陣=$ROOT_DIR}"
SELF_REPOS="${PUSH_NOTICE_SELF_REPOS-本陣}"
TODAY="${PUSH_NOTICE_TODAY:-$(date +%F)}"
LIMIT="${PUSH_NOTICE_LIMIT:-50}"

[[ "$LIMIT" =~ ^[0-9]+$ ]] || { echo "push_notice.sh: PUSH_NOTICE_LIMIT は整数" >&2; exit 2; }
[[ "$TODAY" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "push_notice.sh: PUSH_NOTICE_TODAY は YYYY-MM-DD" >&2; exit 2; }

cmd="${1:-notice}"
[[ $# -gt 0 ]] && shift

# --- 状態の読み出し: STATE_DAILY と STATE_OVER(空白区切りの repo 名)に入れる。壊れていれば exit 3 ---
STATE_DAILY=""
STATE_OVER=" "
load_state() {
  [[ -e "$STATE" ]] || return 0
  local key val extra line
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    read -r key val extra <<<"$line"
    case "$key" in
      daily)
        if [[ -z "$val" || -n "$extra" || ! "$val" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
          echo "push_notice.sh: 状態ファイルが壊れている(daily の行): $STATE" >&2; exit 3
        fi
        STATE_DAILY="$val" ;;
      over)
        if [[ -z "$val" || -n "$extra" ]]; then
          echo "push_notice.sh: 状態ファイルが壊れている(over の行): $STATE" >&2; exit 3
        fi
        STATE_OVER+="$val " ;;
      *)
        echo "push_notice.sh: 状態ファイルが壊れている(知らぬ行 '$key'): $STATE" >&2; exit 3 ;;
    esac
  done <"$STATE"
}

# --- 状態の書き出し(原子置換) ---
save_state() {
  local dir tmp name
  dir="$(dirname "$STATE")"
  mkdir -p "$dir" || return 1
  tmp="$(mktemp "$dir/.push_notice_state.XXXXXX")" || return 1
  {
    [[ -n "$STATE_DAILY" ]] && printf 'daily %s\n' "$STATE_DAILY"
    for name in $STATE_OVER; do printf 'over %s\n' "$name"; done
  } >"$tmp" && mv -f "$tmp" "$STATE"
}

# --- repo の未 push 数。取れねば非0 ---
count_unpushed() {
  git -C "$1" rev-list --count origin/main..main 2>/dev/null
}

is_self_pushed() { [[ " $SELF_REPOS " == *" $1 "* ]]; }

over_has() { [[ "$STATE_OVER" == *" $1 "* ]]; }
over_add() { over_has "$1" || STATE_OVER+="$1 "; }
over_del() { STATE_OVER="${STATE_OVER// $1 / }"; }

run_notice() {
  local entry name path n lord_parts="" self_parts="" line="" ok=0
  local fire_daily=0 fire_over=""
  load_state
  [[ "$STATE_DAILY" != "$TODAY" ]] && fire_daily=1

  for entry in $REPOS; do
    name="${entry%%=*}"; path="${entry#*=}"
    if ! n="$(count_unpushed "$path")" || [[ ! "$n" =~ ^[0-9]+$ ]]; then
      echo "push_notice.sh: $name の未 push 数が取れぬ(origin/main..main): $path" >&2
      continue
    fi
    ok=1
    if is_self_pushed "$name"; then self_parts+="${self_parts:+・}$name $n 本"
    else lord_parts+="${lord_parts:+・}$name $n 本"; fi
    if (( n > LIMIT )); then
      if ! over_has "$name"; then fire_over+="${fire_over:+,}$name"; over_add "$name"; fi
    else
      over_del "$name"          # 数が戻った → 次に超えた時にまた知らせる
    fi
  done

  if (( ok == 0 )); then
    echo "push_notice.sh: どの repo の数も取れぬ。知らせの要否を判定できぬ" >&2
    exit 4
  fi

  if (( fire_daily == 1 )); then STATE_DAILY="$TODAY"; fi
  save_state || { echo "push_notice.sh: 状態を書けぬ: $STATE" >&2; exit 3; }

  if (( fire_daily == 1 )) || [[ -n "$fire_over" ]]; then
    [[ -n "$lord_parts" ]] && line="push 待ち: $lord_parts"
    [[ -n "$self_parts" ]] && line+="${line:+。}陣が押す未 push: $self_parts(self_push.sh で押す・殿の push は不要)"
    printf '%s' "$line"
    [[ -n "$fire_over" ]] && printf '(%s 本超: %s)' "$LIMIT" "$fire_over"
    printf '\n'
  fi
}

run_status() {
  local entry name path n
  load_state
  printf 'state: %s\n' "$STATE"
  printf 'daily: %s (today: %s)\n' "${STATE_DAILY:-none}" "$TODAY"
  printf 'over(知らせ済み):%s\n' "$STATE_OVER"
  for entry in $REPOS; do
    name="${entry%%=*}"; path="${entry#*=}"
    if n="$(count_unpushed "$path")"; then printf '%s: %s 本\n' "$name" "$n"
    else printf '%s: 取れず\n' "$name"; fi
  done
}

run_seed() {
  local daily="" over="" a name
  for a in "$@"; do
    case "$a" in
      --daily=*) daily="${a#--daily=}" ;;
      --over=*)  over="${a#--over=}" ;;
      *) echo "push_notice.sh seed: 知らぬ引数 $a" >&2; exit 2 ;;
    esac
  done
  [[ "$daily" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "push_notice.sh seed: --daily=YYYY-MM-DD が要る" >&2; exit 2; }
  STATE_DAILY="$daily"
  STATE_OVER=" "
  for name in ${over//,/ }; do over_add "$name"; done
  save_state || { echo "push_notice.sh: 状態を書けぬ: $STATE" >&2; exit 3; }
}

command -v flock >/dev/null 2>&1 || { echo "push_notice.sh: flock が無い" >&2; exit 4; }
mkdir -p "$(dirname "$STATE")" 2>/dev/null
exec 9>"$STATE.lock"
flock 9

case "$cmd" in
  notice) run_notice ;;
  status) run_status ;;
  seed)   run_seed "$@" ;;
  *) echo "usage: push_notice.sh [notice|status|seed --daily=YYYY-MM-DD [--over=repo,...]]" >&2; exit 2 ;;
esac
