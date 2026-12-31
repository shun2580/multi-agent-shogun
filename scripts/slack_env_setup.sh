#!/usr/bin/env bash
# slack_env_setup.sh — Slack の公式の部品を、版とハッシュで固定して閉じた環境に入れる (cmd_556)
#
# 打ち方:
#   bash scripts/slack_env_setup.sh           足りなければ入れる。合っていれば何もしない
#   bash scripts/slack_env_setup.sh --check   何も変えずに照らす(合えば 0・合わねば 1)
#
# 置き場: 本陣の直下の .venv-slack (git で追わない)。sudo は使わない。
# 形: .venv-slack は .venv-slack.d/a か b を指す link。指されていない方に作り、照らしが通った後に
#     link を 1 度の置き換えで切り替える。途中で落ちた物は指されないので使われない。
#     置き場は 2 つだけで、増えない。消す命令は打たない(指されていない方は venv --clear で作り直す)。
# 入れ方: python3 -m venv と pip --require-hashes --no-deps --only-binary=:all:
# 使う側: 本体(scripts/slack_bridge.py)は本陣の .venv/bin/python3 で動き、受けを始める時だけ
#     .venv-slack/lib/python<版>/site-packages を sys.path の頭に足して slack_sdk を読む。
#     照らしは、この読み方が本体の python で通る事も見る。
#
# 試験の差し替え口(ふだんは使わない):
#   SLACK_VENV_DIR      .venv-slack の代わりの路
#   SLACK_REQUIREMENTS  config/slack-requirements.txt の代わりの路
#   SLACK_WHEEL_DIR     網に出ず、この dir の wheel から入れる
#   SLACK_PYTHON        本体を動かす python(既定= .venv/bin/python3・無ければ python3)
#
# 終了コード: 0=合っている(入れた)/ 1=合わない・失敗 / 2=使い方の誤り
set -uo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENV="${SLACK_VENV_DIR:-$ROOT/.venv-slack}"
VENV="${VENV%/}"
REQ="${SLACK_REQUIREMENTS:-$ROOT/config/slack-requirements.txt}"
PY="${SLACK_PYTHON:-$ROOT/.venv/bin/python3}"
[ -n "${SLACK_PYTHON:-}" ] || [ -x "$PY" ] || PY=python3
STORE="$VENV.d"

say() { printf 'slack_env_setup: %s\n' "$1"; }
die() { printf 'slack_env_setup: %s\n' "$1" >&2; exit 1; }

# 環境の中身を照らす。版の一覧が固定の file と同じで、入れた時の記録(RECORD)に載る file が
# 全部在って hash が合い、使う部品が読み込める事。何も書かない(-B)。
# RECORD は自分で読む。importlib.metadata の files は、無い file を一覧から除き、
# RECORD が無いと None になるので、抜けと記録の消えを見逃す。
verify_env() {
    local dir="$1"
    [ -x "$dir/bin/python" ] || { say "python が無い: $dir"; return 1; }
    "$dir/bin/python" -I -B - "$REQ" <<'PY'
import base64
import csv
import hashlib
import importlib.metadata as md
import io
import re
import sys


def norm(name):
    return re.sub(r"[-_.]+", "-", name).lower()


want = {}
with open(sys.argv[1], encoding="utf-8") as f:
    for line in f:
        m = re.match(r"([A-Za-z0-9._-]+)==([^\s\\;]+)", line)
        if m:
            want[norm(m.group(1))] = m.group(2)
if not want:
    sys.exit("slack_env_setup: 固定の file に版の行が無い")

have = {}
dists = []
for d in md.distributions():
    name = norm(d.metadata["Name"])
    if name == "pip":
        continue
    have[name] = d.version
    dists.append(d)
if have != want:
    sys.exit("slack_env_setup: 版が違う: 固定=%s 今=%s" % (want, have))

for d in dists:
    name = norm(d.metadata["Name"])
    record = d.read_text("RECORD")
    if not record or not record.strip():
        sys.exit("slack_env_setup: 入れた時の記録(RECORD)が無いか空: %s" % name)
    compared = 0
    for row in csv.reader(io.StringIO(record)):
        if not row:
            continue
        path, spec = row[0], row[1] if len(row) > 1 else ""
        target = d.locate_file(path)
        if not target.is_file():
            sys.exit("slack_env_setup: 入れた file が無い: %s" % path)
        if not spec:
            # hash の無い行は、記録そのものと、入れる時に作られる .pyc だけ
            if path.endswith(".pyc") or path.endswith(".dist-info/RECORD"):
                continue
            sys.exit("slack_env_setup: 記録に hash が無い: %s" % path)
        mode, _, value = spec.partition("=")
        got = base64.urlsafe_b64encode(hashlib.new(mode, target.read_bytes()).digest()).rstrip(b"=").decode()
        if got != value:
            sys.exit("slack_env_setup: 入れた file が変わっている: %s" % path)
        compared += 1
    if compared == 0:
        sys.exit("slack_env_setup: 照らした file が 0: %s" % name)

import slack_sdk.socket_mode  # noqa: E402,F401
import slack_sdk.web  # noqa: E402,F401
PY
}

# 本体の python から、本体と同じ読み方(sys.path の頭に足す)で読めるかを見る。何も書かない。
verify_host_load() {
    "$PY" -I -B - "$1" <<'PY'
import os
import sys

site = os.path.join(sys.argv[1], "lib", "python%d.%d" % sys.version_info[:2], "site-packages")
sys.path.insert(0, site)
try:
    import slack_sdk.socket_mode  # noqa: F401
    import slack_sdk.web  # noqa: F401
except ImportError as e:
    sys.exit("slack_env_setup: 本体の python から読めない: %s" % type(e).__name__)
PY
}

case "${1:-}" in
    "") MODE=setup ;;
    --check) MODE=check ;;
    *) printf '打ち方: bash scripts/slack_env_setup.sh [--check]\n' >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { printf '打ち方: bash scripts/slack_env_setup.sh [--check]\n' >&2; exit 2; }
[ -f "$REQ" ] || die "固定の file が無い: $REQ"

if [ "$MODE" = check ]; then
    verify_env "$VENV" || exit 1
    verify_host_load "$VENV" || exit 1
    say "合っている: $VENV"
    exit 0
fi

# 実の dir がそこに在る時は、誰の物か分からないので触らない
if [ -e "$VENV" ] && [ ! -L "$VENV" ]; then
    die "$VENV が link でない。中を確かめ、別の名へ移してから打つ"
fi

if ! "$PY" -I -c 'import ensurepip, venv' >/dev/null 2>&1; then
    die "この python には venv か ensurepip が無い。sudo の要らない道: 両方を持つ python(python.org の版を自分の置き場に入れた物など)の路を SLACK_PYTHON に入れて打ち直す"
fi

mkdir -p "$STORE" || die "置き場が作れない: $STORE"
exec 9>>"$STORE/lock" || die "錠の file が開けない: $STORE/lock"
flock -n 9 || die "別の slack_env_setup が走っている"

if [ -L "$VENV" ] && verify_env "$VENV" >/dev/null 2>&1 && verify_host_load "$VENV" >/dev/null 2>&1; then
    say "もう合っている: $VENV (何もしない)"
    exit 0
fi

# 指されていない方の置き場へ作る。指されている方には手を付けない
slot=a
[ "$(readlink "$VENV" 2>/dev/null)" = "$(basename "$STORE")/a" ] && slot=b
NEW="$STORE/$slot"

"$PY" -I -m venv --clear "$NEW" || die "venv が作れない: $NEW (今の環境は変えていない)"

pip_args=(install --require-hashes --no-deps --only-binary=:all: --no-cache-dir --disable-pip-version-check -r "$REQ")
[ -n "${SLACK_WHEEL_DIR:-}" ] && pip_args+=(--no-index --find-links "$SLACK_WHEEL_DIR")
"$NEW/bin/python" -I -m pip --isolated "${pip_args[@]}" \
    || die "入れられない (今の環境は変えていない)"

verify_env "$NEW" || die "入れた物の照らしが合わない (今の環境は変えていない)"
verify_host_load "$NEW" || die "本体の python から読めない (今の環境は変えていない)"

tmp="$VENV.new.$$"
ln -sfn "$(basename "$STORE")/$slot" "$tmp" || die "link が作れない: $tmp"
mv -T "$tmp" "$VENV" || die "link を切り替えられない: $VENV"
say "入れた: $VENV"
