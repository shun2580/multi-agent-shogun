#!/usr/bin/env bash
# volume_sweep_alert.sh — 測りの Docker volume の片づけで残った物を dashboard.md の目立つ行に出す (cmd_485)
#
# 製品の片づけが残す表 volume-sweep.tsv(列: 刻・名・大きさ・した事・理由。タブ区切り・見出し行なし・追記だけ)を読み、
# 名ごとの最後の行が failed(消せなかった)か needs-decision(決めが要る)の物を、板の「最終更新」の行の直後の
# 印の塊に 1 行で出す。そういう物が無くなれば塊を消す。docker は打たない。表は読むだけ。
# gone(製品の見回りが「もう無い」と書いた行)は解けた扱い。
#
#   bash scripts/volume_sweep_alert.sh [<volume-sweep.tsv> <board.md>]
#
# 旗: config/settings.yaml の features.volume_sweep_alert (off|on。欄が無い時も空も未知の値も off)。
#   off なら表も板も読まず、何も出さずに exit 0。手で打つ時も同じ。
# 表が無い時は黙って exit 0(測りが走っておらぬ日が常)。板にも触れない。
#
# 呼ぶ所: scripts/factory/schedule-daily(日に 1 度)。
#
# 環境変数:
#   PEAK_SIM_LOG_DIR         表の在る dir (既定=~/.cache/peak-sim/logs。製品の側と同じ鍵)
#   VOLUME_SWEEP_ALERT_ROOT  settings.yaml と dashboard.md の root (既定=この script の repo の root)。試験の差替口。
#
# 終了コード: 0=成功(何もしない時を含む)・1=表か板が読めぬ/書けぬ(理由を 1 行 stderr へ)・2=使い方の誤り
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${VOLUME_SWEEP_ALERT_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"

case $# in
  0) table="${PEAK_SIM_LOG_DIR:-${HOME:-}/.cache/peak-sim/logs}/volume-sweep.tsv"; board="$ROOT/dashboard.md" ;;
  2) table="$1"; board="$2" ;;
  *) echo "usage: volume_sweep_alert.sh [<volume-sweep.tsv> <board.md>]" >&2; exit 2 ;;
esac

# 旗を読む。on 以外は全て off(work_gc_boot.sh の読みと同じ形)。
flag=""
if [ -f "$ROOT/config/settings.yaml" ]; then
  flag=$(awk '
    /^features:/ { f = 1; next }
    f && /^[^[:space:]#]/ { f = 0 }
    f && /^[[:space:]]+volume_sweep_alert:/ {
      sub(/^[[:space:]]+volume_sweep_alert:[[:space:]]*/, "")
      sub(/[[:space:]]*#.*$/, "")
      gsub(/["\047[:space:]]/, "")
      print
      exit
    }
  ' "$ROOT/config/settings.yaml" 2>/dev/null)
fi
[ "$flag" = "on" ] || exit 0

die() { echo "volume_sweep_alert: $*" >&2; exit 1; }

[ -e "$table" ] || exit 0
[ -f "$table" ] && [ -r "$table" ] || die "表を読めぬ: $table"

# 名ごとの最後の行を採る。列が 5 つに足りぬ行・知らぬ「した事」が 1 行でもあれば、表の形が変わったとみて板に触れない。
# 5 つを超える分は通す(最後の列の理由は docker の誤りの字で、タブが混じりうる)。
line="$(awk -F'\t' '
  $0 == "" { next }
  NF < 5 || $4 !~ /^(removed|kept|failed|needs-decision|not-measurement|in-use|gone)$/ { bad = NR; exit 1 }
  { if (!($2 in last)) order[++n] = $2; last[$2] = $4; size[$2] = $3 }
  END {
    if (bad) exit 1
    for (i = 1; i <= n; i++) {
      v = order[i]
      if (last[v] == "failed") { f = f (nf ? ", " : "") v " (" size[v] ")"; nf++ }
      else if (last[v] == "needs-decision") { d = d (nd ? ", " : "") v " (" size[v] ")"; nd++ }
    }
    if (nf) out = "消せなかった " nf " 件: " f
    if (nd) out = out (nf ? " / " : "") "決めが要る " nd " 件: " d
    print out
  }' "$table" 2>/dev/null)" || die "表の形が読めぬ(5 列に足りぬ行か知らぬ値): $table"

# 板の名の中に印と紛れる字が入らぬようにする。
while [[ "$line" == *"<!--"* || "$line" == *"-->"* ]]; do line="${line//<!--/}"; line="${line//-->/}"; done

start='<!-- VOLUME_SWEEP_STATUS_START -->'
end='<!-- VOLUME_SWEEP_STATUS_END -->'

if [ ! -f "$board" ]; then
  [ -z "$line" ] && exit 0
  die "板が無い: $board"
fi
board="$(realpath -- "$board")" || die "板の路を解けぬ"

# 印は「無い」か「開きと閉じが 1 つずつこの順」だけを扱う。崩れていれば書かない(開きだけを塊とみて後ろを落とさぬ)。
marks="$(awk -v s="$start" -v e="$end" '$0 == s { printf "s" } $0 == e { printf "e" }' "$board")" || die "板を読めぬ: $board"
case "$marks" in
  "") [ -z "$line" ] && exit 0 ;;
  se) ;;
  *) die "板の印が 1 組に揃わぬゆえ書かぬ: $board" ;;
esac

text=""
[ -n "$line" ] && text="> 🚨 Docker volume の片づけ: $line (表: $table)"

# 別の書き手(家老・軍師・他の script)が間に書いたら、読み直してやり直す(3 回まで)。
for _ in 1 2 3; do
  before="$(stat -c '%y %s %i' -- "$board")" || die "板を読めぬ: $board"
  new="$(mktemp "$board.XXXXXX")" || die "一時 file を作れぬ"
  # 字は -v でなく環境で渡す(awk の -v は \ を読み替える)。
  S="$start" E="$end" TEXT="$text" awk '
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
  ' "$board" >"$new" || { rm -f -- "${new:?}"; die "板を作り直せぬ: $board"; }
  if cmp -s -- "$new" "$board"; then rm -f -- "${new:?}"; exit 0; fi
  if [ "$(stat -c '%y %s %i' -- "$board")" = "$before" ]; then
    chmod --reference="$board" -- "$new" && mv -f -- "$new" "$board" && exit 0
    rm -f -- "${new:?}"
    die "板を書けぬ: $board"
  fi
  rm -f -- "${new:?}"
done
die "板が書き換わり続けたゆえ書かぬ: $board"
