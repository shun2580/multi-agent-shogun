#!/usr/bin/env bats
# test_slack_env_setup.bats — scripts/slack_env_setup.sh の試験 (cmd_556)
#
# 網に出ない: 手元で作る偽の wheel(名は slack_sdk)を SLACK_WHEEL_DIR から入れる。pip は --no-index になる。
# 本陣の .venv-slack には触れない(script を試験の dir へ写して走らせる)。
# SLACK_SETUP_SRC は、守りを外した写しで落ちる事を示す時だけ使う。

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    T="$BATS_TEST_TMPDIR"
    REPO="$T/repo"
    VENV="$REPO/.venv-slack"
    REQ="$REPO/config/slack-requirements.txt"
    SCRIPT="$REPO/scripts/slack_env_setup.sh"
    mkdir -p "$REPO/scripts" "$REPO/config" "$T/wheels" "$T/home"
    cp "${SLACK_SETUP_SRC:-$PROJECT_ROOT/scripts/slack_env_setup.sh}" "$SCRIPT"
    export HOME="$T/home"
    export SLACK_WHEEL_DIR="$T/wheels"
    unset SLACK_VENV_DIR SLACK_REQUIREMENTS SLACK_PYTHON
}

# make_wheel <版> [ok|needs-dep|env-broken|host-broken|host-later] — 偽の wheel を作り、sha256 を出す
make_wheel() {
    python3 -I - "$T/wheels" "$1" "${2:-ok}" <<'PY'
import base64, hashlib, sys, zipfile

out, version, kind = sys.argv[1:4]
meta = f"Metadata-Version: 2.1\nName: slack_sdk\nVersion: {version}\n"
if kind == "needs-dep":
    meta += "Requires-Dist: slack-test-missing-dep\n"
info = f"slack_sdk-{version}.dist-info"
files = {
    "slack_sdk/__init__.py": f"VERSION = '{version}'\n",
    "slack_sdk/web/__init__.py": "",
    "slack_sdk/socket_mode/__init__.py": {
        # 環境の python からだけ読めない / 本体の python からだけ読めない
        "env-broken": "import sys\nif 'venv-slack' in sys.prefix:\n    raise ImportError('env')\n",
        "host-broken": "import sys\nif 'venv-slack' not in sys.prefix:\n    raise ImportError('host')\n",
        # 入れた後で、本体の python からだけ読めなくなる(HOST_BREAK を置いた時)
        "host-later": "import os, sys\nif os.environ.get('HOST_BREAK') and 'venv-slack' not in sys.prefix:\n    raise ImportError('later')\n",
    }.get(kind, ""),
    "slack_sdk/socket_mode/aiohttp/__init__.py": "",
    f"{info}/METADATA": meta,
    f"{info}/WHEEL": "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
}
record = []
for name, text in files.items():
    digest = base64.urlsafe_b64encode(hashlib.sha256(text.encode()).digest()).rstrip(b"=").decode()
    record.append(f"{name},sha256={digest},{len(text.encode())}")
record.append(f"{info}/RECORD,,")
files[f"{info}/RECORD"] = "\n".join(record) + "\n"
path = f"{out}/slack_sdk-{version}-py3-none-any.whl"
with zipfile.ZipFile(path, "w") as z:
    for name, text in files.items():
        z.writestr(name, text)
print(hashlib.sha256(open(path, "rb").read()).hexdigest())
PY
}

pin() { printf 'slack-sdk==%s \\\n    --hash=sha256:%s\n' "$1" "$2" >"$REQ"; }

pinned_wheel() {
    local sha
    sha="$(make_wheel "$1" "${2:-ok}")"
    pin "$1" "$sha"
}

installed_version() { "$VENV/bin/python" -I -B -c 'import slack_sdk; print(slack_sdk.VERSION)'; }

snapshot() { (cd "$REPO" && find . -printf '%p %y %s %T@ %l\n' | LC_ALL=C sort); }

@test "T-SE-01 check on nothing fails and creates nothing" {
    pinned_wheel 1.0.0
    before="$(snapshot)"
    run bash "$SCRIPT" --check
    [ "$status" -eq 1 ]
    [ "$(snapshot)" = "$before" ]
}

@test "T-SE-02 setup installs into a slot, links it and check passes" {
    pinned_wheel 1.0.0
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(readlink "$VENV")" = ".venv-slack.d/a" ]
    [ "$(installed_version)" = "1.0.0" ]
    run bash "$SCRIPT" --check
    [ "$status" -eq 0 ]
}

@test "T-SE-03 a second run and a check change nothing" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    before="$(snapshot)"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"何もしない"* ]]
    run bash "$SCRIPT" --check
    [ "$status" -eq 0 ]
    [ "$(snapshot)" = "$before" ]
}

@test "T-SE-04 wrong hash fails and keeps the working environment" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    make_wheel 2.0.0 >/dev/null
    pin 2.0.0 "$(printf '0%.0s' {1..64})"
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"DO NOT MATCH THE HASHES"* ]]
    [ "$(readlink "$VENV")" = ".venv-slack.d/a" ]
    [ "$(installed_version)" = "1.0.0" ]
}

@test "T-SE-05 a pin file without hashes is refused" {
    make_wheel 1.0.0 >/dev/null
    echo "slack-sdk==1.0.0" >"$REQ"
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 1 ]
    [ ! -e "$VENV" ]
}

@test "T-SE-06 dependencies declared by the wheel are not followed" {
    pinned_wheel 1.0.0 needs-dep
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(installed_version)" = "1.0.0" ]
}

@test "T-SE-07 a source package is never built" {
    python3 -I - "$T/wheels" "$T/built" >"$T/sha" <<'PY'
import hashlib, io, sys, tarfile

out, marker = sys.argv[1:3]
files = {
    "pyproject.toml": '[build-system]\nrequires = []\nbuild-backend = "b"\nbackend-path = ["."]\n',
    "PKG-INFO": "Metadata-Version: 2.1\nName: slack_sdk\nVersion: 1.0.0\n",
    "b.py": f"open({marker!r}, 'w').close()\n",
}
path = f"{out}/slack_sdk-1.0.0.tar.gz"
with tarfile.open(path, "w:gz") as t:
    for name, text in files.items():
        data = text.encode()
        info = tarfile.TarInfo("slack_sdk-1.0.0/" + name)
        info.size = len(data)
        t.addfile(info, io.BytesIO(data))
print(hashlib.sha256(open(path, "rb").read()).hexdigest())
PY
    pin 1.0.0 "$(cat "$T/sha")"
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 1 ]
    [ ! -e "$T/built" ]
}

@test "T-SE-08 a changed installed file fails check and is repaired in the other slot" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    echo "# changed" >>"$(echo "$VENV"/lib/python*/site-packages/slack_sdk/__init__.py)"
    run bash "$SCRIPT" --check
    echo "$output"
    [ "$status" -eq 1 ]
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(readlink "$VENV")" = ".venv-slack.d/b" ]
    run bash "$SCRIPT" --check
    [ "$status" -eq 0 ]
}

@test "T-SE-09 an extra package fails check" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    local site
    site="$(echo "$VENV"/lib/python*/site-packages)"
    mkdir "$site/extra-1.0.dist-info"
    printf 'Metadata-Version: 2.1\nName: extra\nVersion: 1.0\n' >"$site/extra-1.0.dist-info/METADATA"
    run bash "$SCRIPT" --check
    echo "$output"
    [ "$status" -eq 1 ]
}

@test "T-SE-10 version bumps alternate between two slots only" {
    local v
    for v in 1.0.0 2.0.0 3.0.0; do
        pinned_wheel "$v"
        run bash "$SCRIPT" --check
        [ "$status" -eq 1 ]
        bash "$SCRIPT"
        [ "$(installed_version)" = "$v" ]
    done
    [ "$(readlink "$VENV")" = ".venv-slack.d/a" ]
    [ "$(cd "$VENV.d" && echo *)" = "a b lock" ]
    [ "$(cd "$REPO" && echo .venv-slack*)" = ".venv-slack .venv-slack.d" ]
}

@test "T-SE-11 an environment that does not import is never linked, and its leftovers are rebuilt" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    pinned_wheel 2.0.0 env-broken
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 1 ]
    [ "$(readlink "$VENV")" = ".venv-slack.d/a" ]
    [ "$(installed_version)" = "1.0.0" ]
    [ -d "$VENV.d/b" ]
    pinned_wheel 3.0.0
    bash "$SCRIPT"
    [ "$(installed_version)" = "3.0.0" ]
}

@test "T-SE-12 a real directory at the venv path is left alone" {
    pinned_wheel 1.0.0
    mkdir "$VENV"
    echo mine >"$VENV/keep"
    run bash "$SCRIPT"
    [ "$status" -eq 1 ]
    [ "$(cat "$VENV/keep")" = mine ]
    [ ! -e "$VENV.d" ]
}

@test "T-SE-13 a python without ensurepip gets a way without sudo" {
    pinned_wheel 1.0.0
    printf '#!/bin/sh\nexit 1\n' >"$T/nopython"
    chmod +x "$T/nopython"
    SLACK_PYTHON="$T/nopython" run bash "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"sudo の要らない道"* ]]
    [ ! -e "$VENV.d" ]
}

@test "T-SE-14 a second setup stops while another holds the lock" {
    pinned_wheel 1.0.0
    mkdir "$VENV.d"
    exec 8>"$VENV.d/lock"
    flock -n 8
    run bash "$SCRIPT"
    exec 8>&-
    [ "$status" -eq 1 ]
    [[ "$output" == *"走っている"* ]]
    [ ! -e "$VENV" ]
}

@test "T-SE-15 unknown arguments are a usage error" {
    pinned_wheel 1.0.0
    run bash "$SCRIPT" --chek
    [ "$status" -eq 2 ]
    run bash "$SCRIPT" --check extra
    [ "$status" -eq 2 ]
}

@test "T-SE-16 the committed pin has one version with hashes and the environment is ignored by git" {
    local req="$PROJECT_ROOT/config/slack-requirements.txt"
    [ "$(grep -cE '^[A-Za-z0-9._-]+==' "$req")" -eq 1 ]
    grep -qE '^slack-sdk==[0-9]+\.[0-9]+\.[0-9]+ \\$' "$req"
    [ "$(grep -cE '^    --hash=sha256:[0-9a-f]{64}( \\)?$' "$req")" -eq 2 ]
    git init -q "$T/ig"
    cp "$PROJECT_ROOT/.gitignore" "$T/ig/"
    mkdir -p "$T/ig/.venv-slack.d/a" "$T/ig/config" "$T/ig/scripts"
    ln -s .venv-slack.d/a "$T/ig/.venv-slack"
    touch "$T/ig/.venv-slack.d/a/LICENSE" "$T/ig/config/slack-requirements.txt" "$T/ig/scripts/slack_env_setup.sh"
    git -C "$T/ig" check-ignore -q .venv-slack
    git -C "$T/ig" check-ignore -q .venv-slack.d/a/LICENSE
    ! git -C "$T/ig" check-ignore -q config/slack-requirements.txt || false
    ! git -C "$T/ig" check-ignore -q scripts/slack_env_setup.sh || false
}

# 本体(.venv/bin/python3)が slack_bridge.py でする読み方
host_import() {
    "$1" -I -B -c 'import os, sys
site = os.path.join(sys.argv[1], "lib", "python%d.%d" % sys.version_info[:2], "site-packages")
sys.path.insert(0, site)
import slack_sdk, slack_sdk.socket_mode, slack_sdk.web
assert slack_sdk.__file__.startswith(site), slack_sdk.__file__
print(slack_sdk.VERSION)' "$VENV"
}

@test "T-SE-17 the main .venv python loads the pinned library from the slack environment" {
    pinned_wheel 1.0.0
    python3 -m venv --without-pip "$REPO/.venv"
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 0 ]
    run host_import "$REPO/.venv/bin/python3"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = "1.0.0" ]
}

@test "T-SE-18 an environment the main python cannot load is never linked" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    pinned_wheel 2.0.0 host-broken
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"本体の python から読めない"* ]]
    [ "$(readlink "$VENV")" = ".venv-slack.d/a" ]
}

site_packages() { echo "$VENV"/lib/python*/site-packages; }

# 壊れた環境を --check が断り、打ち直すと指されていない方に作り直す事
check_fails_then_repairs() {
    run bash "$SCRIPT" --check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"$1"* ]]
    run bash "$SCRIPT"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(readlink "$VENV")" = ".venv-slack.d/b" ]
    run bash "$SCRIPT" --check
    [ "$status" -eq 0 ]
}

@test "T-SE-19 a listed file that is gone fails check and setup rebuilds it" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    local f
    f="$(site_packages)/slack_sdk/socket_mode/aiohttp/__init__.py"
    [ -f "$f" ]
    mv "$f" "$T/taken"
    check_fails_then_repairs "入れた file が無い: slack_sdk/socket_mode/aiohttp/__init__.py"
}

@test "T-SE-20 a lost RECORD with a changed file fails check" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    local site
    site="$(site_packages)"
    mv "$site/slack_sdk-1.0.0.dist-info/RECORD" "$T/taken"
    echo "# changed" >>"$site/slack_sdk/web/__init__.py"
    check_fails_then_repairs "(RECORD)が無いか空"
}

@test "T-SE-21 an empty RECORD fails check" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    : >"$(site_packages)/slack_sdk-1.0.0.dist-info/RECORD"
    check_fails_then_repairs "(RECORD)が無いか空"
}

@test "T-SE-22 a RECORD that compares nothing fails check" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    printf 'slack_sdk-1.0.0.dist-info/RECORD,,\n' >"$(site_packages)/slack_sdk-1.0.0.dist-info/RECORD"
    check_fails_then_repairs "照らした file が 0"
}

@test "T-SE-23 a RECORD row whose hash was taken out fails check" {
    pinned_wheel 1.0.0
    bash "$SCRIPT"
    local site
    site="$(site_packages)"
    sed -i 's|^slack_sdk/web/__init__.py,.*|slack_sdk/web/__init__.py,,|' "$site/slack_sdk-1.0.0.dist-info/RECORD"
    echo "# changed" >>"$site/slack_sdk/web/__init__.py"
    check_fails_then_repairs "記録に hash が無い: slack_sdk/web/__init__.py"
}

@test "T-SE-24 check fails when the main python can no longer load the library" {
    pinned_wheel 1.0.0 host-later
    bash "$SCRIPT"
    run bash "$SCRIPT" --check
    [ "$status" -eq 0 ]
    HOST_BREAK=1 run bash "$SCRIPT" --check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"本体の python から読めない"* ]]
}
