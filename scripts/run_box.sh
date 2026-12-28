#!/usr/bin/env bash
# run_box.sh — 試験を、終わると消える場所 (bwrap の --tmpfs) で走らせる (cmd_541)
#
# 打ち方: bash scripts/run_box.sh [--print-args] [--copy <木>] [--mem MB] [--size MB] [--log 名] <置き場> -- <命令> [引数 ...]
#
#   <置き場> は .work/cmd<番号>_<席> かその下の dir。箱の中で disk に書けるのはここだけで、ほかは読むだけ。
#   /tmp と /dev/shm はメモリの上 (それぞれ --size MB まで・既定 1024)。箱が閉じると中の物も process も消える。
#   TMPDIR と HOME は /tmp の下。網は切る。/mnt と /run は見えない。環境変数は渡さない
#   (PATH・LANG などだけ)。試験に要る値は <命令> の側で env を使って足す。
#   呼び手の HOME は丸ごと空に見せ、要る物だけを読むだけで戻す。戻す一覧は下の NEED の 1 か所 (この repo・
#   .local・Go の本体と module の置き場)。一覧に無い HOME の下の道具は、箱の中では見つからない。
#   --print-args  組んだ bwrap の引数を 1 行に 1 つ出すだけで、何も走らせず何も書かない。
#   git で追わぬ file (config/projects.yaml など) と、隠した置き場の語の一覧を読む試験は、箱の中では赤になる。
#   --copy <木>  (例: <置き場>/tree) 木を /tmp/tree へ写して、そこを作業の dir にする (元の木は変わらない)。.git の無い木は、写しの側だけ
#                1 commit の git の repo にする (古い履歴を読む試験は .git の在る写しを --copy に指す)。
#                --copy が無ければ作業の dir は <置き場>。
#   --mem MB     箱の中の process の匿名メモリ・共有の無名メモリ (mmap の共有・memfd・SysV)・tmpfs の使用の
#                合計の上限 (既定 2048)。超えたら箱ごと閉じて 137。写像していない memfd の中身は数えない。
#   --log 名     出力 (tap を含む) を <置き場>/<名> に残す (置き場の中の相対の路・既定 run_box.log)。
#   終わりに 1 行: run_box: rc=.. peak_mem_MB=.. peak_tmpfs_MB=.. secs=..
#   上限は見張りが 0.2 秒ごとに数える (cgroup は権が要る)。一瞬の山は見落とし得る。
#   /tmp と /dev/shm が一杯になったかも同じ見張りで見る。一瞬だけ一杯になって直ぐ消えた物は見落とし得る
#   (命令が 0 で終われば 90 にならない)。
#
# 環境変数 (試験の差替口): RUN_BOX_ROOT (既定=この script の repo の root)。
# 終了コード: 命令の終了コード (信号なら 128+番号・命令が無ければ 127・打てなければ 126)・2=使い方の誤りか断る路か空きメモリ不足・90=tmpfs が一杯・137=メモリの上限
set -u
ROOT="${RUN_BOX_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
ROOT="$(realpath -- "$ROOT")" || exit 2

die() { echo "run_box: $*" >&2; exit 2; }

MEM=2048
SIZE=1024
LOG=run_box.log
COPY=""
PRINT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --mem) [ $# -ge 2 ] || die "--mem に値が無い"; MEM="$2"; shift 2 ;;
    --size) [ $# -ge 2 ] || die "--size に値が無い"; SIZE="$2"; shift 2 ;;
    --log) [ $# -ge 2 ] || die "--log に値が無い"; LOG="$2"; shift 2 ;;
    --print-args) PRINT=1; shift ;;
    --copy) [ $# -ge 2 ] || die "--copy に値が無い"; COPY="$2"; shift 2 ;;
    -*) die "知らない指定: $1" ;;
    *) break ;;
  esac
done
[[ "$MEM" =~ ^[1-9][0-9]{0,5}$ ]] || die "--mem は MB の整数: $MEM"
[[ "$SIZE" =~ ^[1-9][0-9]{0,5}$ ]] || die "--size は MB の整数: $SIZE"
[[ "$LOG" =~ ^[A-Za-z0-9_][A-Za-z0-9_./-]*$ ]] && [[ "/$LOG/" != */../* ]] || die "--log は置き場の中の相対の路だけ: $LOG"
[ $# -ge 3 ] && [ "$2" = "--" ] || die "打ち方: run_box.sh [指定] <置き場> -- <命令> [引数 ...]"
GIVEN="$1"
shift 2

case "/$GIVEN/" in */../*) die "置き場に .. は使えない: $GIVEN" ;; esac
PLACE="$(realpath -ms -- "$GIVEN")" || die "置き場を解けない: $GIVEN"
[[ "$PLACE" == "$ROOT/.work/"* && "${PLACE#"$ROOT/.work/"}" =~ ^cmd[0-9]+_(ashigaru[1-7]|gunshi)(/|$) ]] ||
  die "置き場は $ROOT/.work/cmd<番号>_<席> かその下だけ: $PLACE"
[ -d "$PLACE" ] || die "置き場の dir が無い: $PLACE"
[ "$(realpath -- "$PLACE")" = "$PLACE" ] || die "置き場の路に symlink が在る: $PLACE"
# log は箱の外の tee が書く。置き場の外へ出る路 (symlink) は断る
[ -d "$(dirname -- "$PLACE/$LOG")" ] && [ "$(realpath -m -- "$PLACE/$LOG")" = "$(realpath -ms -- "$PLACE/$LOG")" ] ||
  die "log の dir が無いか symlink: $PLACE/$LOG"

free_kb=$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo)
[ "${free_kb:-0}" -ge $(((MEM + 1024) * 1024)) ] ||
  die "空きメモリが足りない (空き $((free_kb / 1024)) MB・要る $((MEM + 1024)) MB)。走らせない"

# Go の module の置き場は箱の外で解く (箱の中は HOME が違い、go の設定の file が見えない)
gomod="${GOMODCACHE:-$(command -v go >/dev/null 2>&1 && GOTOOLCHAIN=local go env GOMODCACHE 2>/dev/null)}"
gomod="${gomod:-$HOME/go/pkg/mod}"
goroot="$(command -v go >/dev/null 2>&1 && GOTOOLCHAIN=local go env GOROOT 2>/dev/null)"

home="$(realpath -m -- "${HOME:?}")"
[ "$home" != / ] || die "HOME が / では、空に見せられない"
# HOME の下で、箱の中へ読むだけで戻す物。足すのはここだけ
NEED=("$ROOT" "$home/.local" "$gomod" "$goroot")
bytes=$((SIZE * 1048576))
box=(bwrap --die-with-parent --unshare-net --unshare-pid
  --ro-bind / / --dev /dev --proc /proc)
# HOME を先に空にする (HOME が /tmp の下の時は、後の /tmp の tmpfs がその上に被さる)
if [ -d "$home" ]; then
  box+=(--size "$bytes" --tmpfs "$home")
  for d in "${NEED[@]}"; do
    [[ -n "$d" && "$d" == "$home/"* && -d "$d" ]] && box+=(--ro-bind "$d" "$d")
  done
  box+=(--remount-ro "$home")
fi
box+=(--size "$bytes" --tmpfs /tmp --size "$bytes" --tmpfs /dev/shm
  --size 1048576 --tmpfs /mnt --remount-ro /mnt
  --size 1048576 --tmpfs /run)
if [ -n "$COPY" ]; then
  [ -d "$COPY" ] || die "--copy の木が無い: $COPY"
  box+=(--ro-bind "$(realpath -- "$COPY")" /run/box_src)
fi
box+=(--remount-ro /run)
box+=(--bind "$PLACE" "$PLACE" --chdir "$PLACE"
  --clearenv
  --setenv PATH "$PATH" --setenv LANG "${LANG:-C.UTF-8}" --setenv TERM "${TERM:-dumb}"
  --setenv USER "${USER:-$(id -un)}" --setenv SHELL /bin/bash
  --setenv HOME /tmp/home --setenv TMPDIR /tmp --setenv PYTHONDONTWRITEBYTECODE 1
  --setenv PYTHONUSERBASE "$HOME/.local" --setenv GOTOOLCHAIN local --setenv GOPROXY off
  --setenv GOMODCACHE "$gomod"
  --setenv GIT_CONFIG_GLOBAL /tmp/home/.gitconfig)

# 箱の中の見張り。命令を子にして、メモリを数える。見張りが終わると pid の名前空間ごと閉じ、残りの process も止まる
WATCH='
import os, subprocess, sys, time
cap, size = int(sys.argv[1]) * 1048576, int(sys.argv[2]) * 1048576
os.makedirs("/tmp/home", exist_ok=True)
with open("/tmp/home/.gitconfig", "w") as f:
    f.write("[user]\n\tname = run-box\n\temail = run-box@example.invalid\n")
if os.path.isdir("/run/box_src"):
    if subprocess.run(["cp", "-a", "/run/box_src", "/tmp/tree"]).returncode:
        print("run_box: 木を写せない (--size を増やす)", flush=True)
        sys.exit(90)
    os.chdir("/tmp/tree")
    if not os.path.lexists(".git"):
        # git の状態を見る試験のため、写しを 1 commit の repo にする (箱と一緒に消える)
        cmds = ("git init -q -b main", "git ls-files -o --exclude-standard -z | git update-index --add -z --stdin",
                "git commit -q -m box")
        if subprocess.run(["sh", "-ec", " && ".join(cmds)]).returncode:
            print("run_box: 写しを git の repo にできない", flush=True)
            sys.exit(90)

def used(path):
    v = os.statvfs(path)
    return (v.f_blocks - v.f_bfree) * v.f_frsize

# 共有の無名メモリ・memfd・SysV は、カーネルの内側の 1 つの置き場に在る。/tmp と /dev/shm の file の写像は
# 別の置き場で、statvfs で数えているので、ここでは足さない
_dev = os.fstat(os.memfd_create("run_box")).st_dev
SHM_DEV = "%02x:%02x" % (os.major(_dev), os.minor(_dev))

def shared(pid):
    total, on = 0, False
    with open("/proc/%s/smaps" % pid) as f:
        for line in f:
            p = line.split()
            if not p[0].endswith(":"):
                on = p[1][3] == "s" and p[3] == SHM_DEV
            elif on and p[0] == "Pss:":
                total += int(p[1]) * 1024    # 分け合う分は process の数で割った値 (足すと 1 度になる)
    return total

def anon():
    total = 0
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open("/proc/%s/status" % pid) as f:
                for line in f:
                    if line.startswith("RssAnon:"):
                        total += int(line.split()[1]) * 1024
                    elif line.startswith("RssShmem:"):
                        if int(line.split()[1]):
                            total += shared(pid)
                        break
        except OSError:
            pass
    return total

start, peak, peak_tmp, full = time.time(), 0, 0, False
# 自分の process の組を持たせる。持たせぬと箱の中の全部が組 0 になり、組で相手を見分ける試験と道具が外と違う動きをする
def line(rc):
    print("run_box: rc=%d peak_mem_MB=%d peak_tmpfs_MB=%d secs=%.1f" % (rc, peak >> 20, peak_tmp >> 20, time.time() - start), flush=True)
try:
    child = subprocess.Popen(sys.argv[3:], start_new_session=True)
except OSError as e:
    rc = 127 if isinstance(e, FileNotFoundError) else 126
    print("run_box: 命令を打てない: %s (%s)" % (sys.argv[3], e.strerror), flush=True)
    line(rc)
    sys.exit(rc)
while True:
    a, b = used("/tmp"), used("/dev/shm")
    peak_tmp = max(peak_tmp, a + b)
    peak = max(peak, anon() + a + b)
    full = full or a >= size - 65536 or b >= size - 65536
    rc = child.poll()
    if rc is not None:
        break
    if peak > cap:
        print("run_box: メモリの上限 %d MB を超えた。箱ごと閉じる" % (cap >> 20), flush=True)
        line(137)
        sys.exit(137)
    time.sleep(0.2)
rc = rc if rc >= 0 else 128 - rc
if full:
    print("run_box: tmpfs が一杯になった (--size %d MB)。結果を信じない" % (size >> 20), flush=True)
    rc = 90
line(rc)
sys.exit(rc)
'

if [ -n "$PRINT" ]; then
  printf '%s\n' "${box[@]:1}"
  exit 0
fi

"${box[@]}" python3 -I -c "$WATCH" "$MEM" "$SIZE" "$@" 2>&1 </dev/null | tee -- "$PLACE/$LOG"
exit "${PIPESTATUS[0]}"
