#!/usr/bin/env bash
# wsl_cleanup.sh — 仮想ディスクの詰め直しの前の片づけ (cmd_541)。今ある片づけの道具を、それぞれの旗のまま
# 順に呼ぶだけ。自分では何も消さない。どれを消すかは、呼ばれた道具とその旗が決める。
#
#   bash scripts/wsl_cleanup.sh     Windows の手伝いが root でなく打つ。引数は無い
#
#   work    日の片づけ (scripts/work_gc_boot.sh --daily。終わった作業の git の写しと、置き去りの拾いもここで走る)
#   docker  終わった作業の Docker の残り (scripts/docker_gc.py --daily)
#   tmp     /tmp の試験と組み立ての残り (scripts/tmp_clean.py --daily)
#
# 道具の錠が別の走りに握られている時は、待たずに次へ進む。
# 記録: logs/wsl_cleanup/runs.tsv (刻・名・ok|ng|locked|missing・終了の値)。
# 終了コード: 0=全部終わった・1=どれかが失敗か、走れなかった (呼び手は記録して先へ進む)。2=使い方の誤り。
#
# 環境変数 (試験の差替口): WSL_CLEANUP_ROOT (既定=この script の repo の root)。
set -u
[ $# -eq 0 ] || { echo "usage: wsl_cleanup.sh" >&2; exit 2; }
ROOT="${WSL_CLEANUP_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# "wsl.exe ... bash -lc" は ~/.bashrc を読まない
export PATH="$HOME/.local/bin:$PATH" LANG="${LANG:-C.UTF-8}"
export PYTHONDONTWRITEBYTECODE=1
LOG="$ROOT/logs/wsl_cleanup/runs.tsv"
mkdir -p "$ROOT/logs/wsl_cleanup" || { echo "wsl_cleanup: 記録の dir を作れぬ" >&2; exit 1; }
cd "$ROOT" || exit 1
failed=0

note() { # 名 結果 終了の値
  printf '%s\t%s\t%s\t%s\n' "$(date +%Y-%m-%dT%H:%M:%S)" "$1" "$2" "$3" >> "$LOG" || failed=1
  printf 'wsl_cleanup: %s %s (%s)\n' "$1" "$2" "$3"
  [ "$2" = ok ] || failed=1
}

# 錠の file が在って、握られているか。取れた錠はすぐ離す (道具が自分で取る)
held() { local f; for f in "$@"; do [ -e "$f" ] && ! flock -n "$f" true && return 0; done; return 1; }

# step <名> <秒> <道具の file> <command...>
step() {
  local name="$1" secs="$2" file="$3" out rc
  shift 3
  [ -f "$file" ] || { note "$name" missing -; return; }
  out="$(timeout -k 30 "$secs" "$@" 2>&1 </dev/null)"
  rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  case "$rc" in
    0) # work_gc_boot.sh は失敗しても 0 で返り、警告の行を出す
       if [[ "$out" == *"【警告】"* ]]; then note "$name" ng "$rc"; else note "$name" ok "$rc"; fi ;;
    3) note "$name" locked "$rc" ;;
    *) note "$name" ng "$rc" ;;
  esac
}

# 夜の詰め直しの中の片づけの後、走りはもう 1 度静けさを待つ。家老への便りは未読になって静けさを破るので、
# features.night_quiet の時間帯だけ控えて、後で 1 通にまとめる (lib/night_quiet.sh。失敗の時はその場で送る)。
if [ -f "$ROOT/lib/night_quiet.sh" ] && . "$ROOT/lib/night_quiet.sh" && night_quiet_active "$ROOT" "${WSL_CLEANUP_NOW:-$(date +%s)}"; then
  export WORK_GC_SEND="${WORK_GC_SEND:-$ROOT/scripts/night_hold.sh}" DOCKER_GC_KARO="${DOCKER_GC_KARO:-$ROOT/scripts/night_hold.sh}"
  export FINISHED_COPIES_SEND="${FINISHED_COPIES_SEND:-$ROOT/scripts/night_hold.sh}" KEPT_COPIES_SEND="${KEPT_COPIES_SEND:-$ROOT/scripts/night_hold.sh}"
  printf 'wsl_cleanup: letters to the coordinator are held until after the night window\n'
fi

# 日の片づけは錠が握られていると黙って 0 で返るので、先に見る
if held logs/work_gc/.daily.lock logs/work_gc/.archive.lock; then
  note work locked -
else
  step work 3600 scripts/work_gc_boot.sh bash scripts/work_gc_boot.sh --daily
fi
# 握られたまま呼ぶと、道具が「拾えなかった」の 1 行を記録に残すので、先に見る
if held logs/docker_gc/lock; then
  note docker locked -
else
  DOCKER_GC_LOCK_WAIT=0 step docker 1500 scripts/docker_gc.py python3 scripts/docker_gc.py --daily
fi
step tmp 600 scripts/tmp_clean.py python3 -I scripts/tmp_clean.py --daily

exit "$failed"
