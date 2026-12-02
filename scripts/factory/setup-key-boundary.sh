#!/usr/bin/env bash
# setup-key-boundary.sh — GitHub App の秘密鍵の境界を一括で据え付け、合否を出す
#
# 使い方(エージェントの pane の外の端末で、人が打つ):
#   sudo bash scripts/factory/setup-key-boundary.sh <秘密鍵の .pem の路>
#   sudo bash scripts/factory/setup-key-boundary.sh --add-project <id>   # 製品を足す
#   sudo bash scripts/factory/setup-key-boundary.sh --check     # 確かめだけ(何も変えぬ)
#
# 設計と手の根拠は docs/factory/setup-key-boundary.md(1〜5 節)。
# 打つ前に一覧を出し、y の時だけ進む。何度打っても同じ形になる。
# 秘密鍵の中身は、どこにも表示せず、ログにも一時ファイルにも写さぬ
# (確かめは持ち主・権限・大きさ・`openssl pkey -noout` の成否だけ)。
#
# --check の注意: 発行の呼びがパスワードなしで通ることを実際に打って確かめる。
# App ID・installation ID が入った後は、呼びごと(製品ごとに git・gh)に短命のトークンが
# 発行される(表示せず捨てる)。
#
# --add-project <id>: 据え付け済みの境界に製品を足す。登録簿の写しと sudoers だけを替える。
# 新しく許すことになる製品が <id> のほかにもあれば、何も変えずに止まる。
#
# 試験用の差し替え: 環境変数 SKB_TEST_ROOT(<repo> 配下でなく任意の .work/ の下の絶対路)を
# 置くと、据え付け先の路の頭がそこになり、PATH の偽の命令が使われる。
# root で走る時にこの変数があれば止まる(本番の呼びを曲げられぬように)。
set -euo pipefail

NAME="setup-key-boundary"
GHAPP="ghapp"
PROJECT="peak-sim"
export LC_ALL=C.UTF-8
umask 022

R=""            # 据え付け先の路の頭。本番は空
TMP=""          # 事前確認の写しの置き場(秘密を置かぬ)
APPLYING=0
FINISHED=0
ROLLBACK_REG=0   # 1 の間に止まれば、登録簿の写しを前の物へ戻す(--add-project)
KEEP_PREV=0      # 1 なら、終わる時に前の sudoers の写しを残す(戻せなかった時)
ADD_ID=""        # --add-project の id
STEP=""
KEY_SOURCE=""   # 引数の .pem(絶対路)
KEY_MODE=""     # install=写して元を消す / keep=据え付け済みの鍵を使う
FACTORY_IDS=()  # 発行を許す製品(登録簿の factory の project。sudoers に並べる順)
OTHER_IDS=()    # 登録簿のその他の project
LOAD_ERR=""     # load_ids が失敗した理由(1 行)

die() {
    printf '%s: FAIL: %s\n' "$NAME" "$*" >&2
    exit 1
}

say() { printf '%s\n' "$*"; }

usage() {
    cat >&2 <<'EOF'
usage: sudo bash scripts/factory/setup-key-boundary.sh <秘密鍵の .pem の路>
       sudo bash scripts/factory/setup-key-boundary.sh --add-project <id>
       sudo bash scripts/factory/setup-key-boundary.sh --check
EOF
    exit 2
}

# shellcheck disable=SC2317,SC2329  # trap から呼ぶ
on_exit() {
    local rc=$?
    if [ "$ROLLBACK_REG" -eq 1 ] && [ "$FINISHED" -eq 0 ]; then
        if install -m 0644 -o root -g root "$TMP/projects.prev" "$REG"; then
            printf '%s: 登録簿の写しは前の内容へ戻した: %s\n' "$NAME" "$REG" >&2
        else
            printf '%s: 注意: 登録簿の写しを前の内容へ戻せなかった: %s\n' "$NAME" "$REG" >&2
        fi
    fi
    if [ "$APPLYING" -eq 1 ] && [ "$FINISHED" -eq 0 ]; then
        printf '\n%s: FAIL: 途中で止まった(段: %s・exit=%s)。理由は上の行。直して同じ命令を打ち直せ。\n' \
            "$NAME" "$STEP" "$rc" >&2
        if [ -n "$KEY_SOURCE" ] && [ -e "$KEY_SOURCE" ]; then
            printf '%s: 注意: 元の .pem はまだ残っている(エージェントから読める場所のまま): %s\n' \
                "$NAME" "$KEY_SOURCE" >&2
        fi
    fi
    if [ -n "$TMP" ] && [ -d "$TMP" ]; then
        rm -f -- "$TMP/issue-token" "$TMP/projects.yaml" "$TMP/issue-token.conf" \
            "$TMP/shogun-factory.sudoers" "$TMP/projects.prev"
        if [ "$KEEP_PREV" -eq 0 ]; then
            rm -f -- "$TMP/sudoers.prev"
            rmdir -- "$TMP" || true
        fi
    fi
}

# ---------------------------------------------------------------- 環境の準備

init_env() {
    local self_dir
    self_dir="$(dirname -- "${BASH_SOURCE[0]}")"
    REPO="$(cd -- "$self_dir/../.." && pwd -P)"

    if [ -n "${SKB_TEST_ROOT:-}" ]; then
        [ "$(id -u)" -ne 0 ] || die "SKB_TEST_ROOT は試験専用。root では受け付けぬ"
        case "$SKB_TEST_ROOT" in
            /*/.work/*) ;;
            *) die "SKB_TEST_ROOT は .work/ の下の絶対路に限る" ;;
        esac
        [ -d "$SKB_TEST_ROOT" ] || die "SKB_TEST_ROOT が無い"
        R="$SKB_TEST_ROOT"
        say "*** 試験の形: 据え付け先の頭は $R ***"
    else
        [ "$(id -u)" -eq 0 ] || die "root で走らせる: sudo bash scripts/factory/setup-key-boundary.sh <路 | --check>"
        PATH=/usr/sbin:/usr/bin:/sbin:/bin
        export PATH
    fi

    # 実の路(sudoers・設定に書く字)
    REAL_TOKEN_BIN=/usr/local/lib/shogun-factory/issue-token
    REAL_KEY=/home/ghapp/keys/app.pem
    REAL_REG=/etc/shogun-factory/projects.yaml
    API_BASE=https://api.github.com

    # 据え付け先(試験の時だけ頭が付く)
    GHAPP_HOME="$R/home/ghapp"
    KEY_DIR="$GHAPP_HOME/keys"
    KEY="$R$REAL_KEY"
    LIB_DIR="$R/usr/local/lib/shogun-factory"
    TOKEN_BIN="$R$REAL_TOKEN_BIN"
    ETC_DIR="$R/etc/shogun-factory"
    CONF="$ETC_DIR/issue-token.conf"
    REG="$R$REAL_REG"
    SUDOERS_DIR="$R/etc/sudoers.d"
    SUDOERS="$SUDOERS_DIR/shogun-factory"

    SRC_TOKEN="$REPO/scripts/factory/issue-token"
    SRC_REG="$REPO/config/projects.yaml"

    local c
    for c in useradd passwd getent install visudo runuser sudo openssl python3 stat \
        sha256sum cmp diff mktemp realpath chown chmod find comm sed sort; do
        command -v "$c" >/dev/null 2>&1 || die "必要な命令が無い: $c"
    done

    # 元の利用者(エージェントが動いている利用者)
    AGENT_USER="${SUDO_USER:-}"
    [ -n "$AGENT_USER" ] || die "元の利用者が分からぬ(SUDO_USER が空)。普段の利用者の端末から sudo で打て"
    [[ "$AGENT_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "元の利用者の名の字が不正"
    [ "$AGENT_USER" != root ] || die "元の利用者が root。普段の利用者の端末から sudo で打て"
    [ "$AGENT_USER" != "$GHAPP" ] || die "元の利用者が $GHAPP"
    getent passwd "$AGENT_USER" >/dev/null || die "利用者が無い: $AGENT_USER"
}

as_user() { runuser -u "$AGENT_USER" -- "$@"; }
as_ghapp() { runuser -u "$GHAPP" -- "$@"; }

# ---------------------------------------------------------------- 中身の定義

# 発行の呼びの全部(FACTORY_IDS の順に、製品ごとに git と gh)。1 行に 1 呼び
token_commands() {
    local id
    for id in "${FACTORY_IDS[@]}"; do
        printf '%s %s git\n%s %s gh\n' "$REAL_TOKEN_BIN" "$id" "$REAL_TOKEN_BIN" "$id"
    done
}

# 引数まで並べた字だけを書く(wildcard は使わぬ)。id の字は load_ids が確かめてある
sudoers_content() {
    local cmds=() i last
    mapfile -t cmds < <(token_commands)
    last=$((${#cmds[@]} - 1))
    printf '# /etc/sudoers.d/shogun-factory (mode 0440, root:root)\n'
    if [ "${#cmds[@]}" -eq 2 ]; then
        printf '# %s may run exactly these two command lines, as user %s, without a password.\n' \
            "$AGENT_USER" "$GHAPP"
    else
        printf '# %s may run exactly these %s command lines, as user %s, without a password.\n' \
            "$AGENT_USER" "${#cmds[@]}" "$GHAPP"
    fi
    printf 'Cmnd_Alias SHOGUN_FACTORY_TOKEN = \\\n'
    for i in "${!cmds[@]}"; do
        if [ "$i" -lt "$last" ]; then
            printf '    %s, \\\n' "${cmds[i]}"
        else
            printf '    %s\n' "${cmds[i]}"
        fi
    done
    printf 'Defaults!SHOGUN_FACTORY_TOKEN !setenv\n'
    printf '%s ALL = (%s) NOPASSWD: SHOGUN_FACTORY_TOKEN\n' "$AGENT_USER" "$GHAPP"
}

conf_template() {
    cat <<EOF
# GitHub App token issuer config (root:root 0644). No secrets in this file.
# Fill APP_ID and INSTALLATION_ID after the App is created and installed.
APP_ID=
INSTALLATION_ID=
KEY_PATH=$REAL_KEY
API_BASE=$API_BASE
REGISTRY_PATH=$REAL_REG
EOF
}

set_ids_command() {
    printf '%s\n' "sudo sed -i -e 's/^APP_ID=.*/APP_ID=<App ID>/' -e 's/^INSTALLATION_ID=.*/INSTALLATION_ID=<installation ID>/' /etc/shogun-factory/issue-token.conf"
}

# 登録簿に project が factory の製品として使える形で載っているか(issue-token 自身の読み方で)
REGISTRY_PY='
import sys
import importlib.util
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
loader = SourceFileLoader("issue_token", sys.argv[1])
spec = importlib.util.spec_from_loader("issue_token", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
try:
    m.find_project(m.load_registry(sys.argv[2]), sys.argv[3])
except m.Fail as e:
    print(e, file=sys.stderr)
    sys.exit(1)
'

# 登録簿の project を並べる(issue-token 自身の読み方で)。「factory <id>」「other <id>」の行。
# factory の製品は、sudoers にそのまま書ける字の id で、発行に使える形でなければ失敗する。
# sudoers の順は登録簿の逆順で、最初からの製品(argv[3])は末尾に置く
# (登録簿に製品を足しても、既にある行の字が変わらぬ)
LIST_PY='
import sys
import importlib.util
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
loader = SourceFileLoader("issue_token", sys.argv[1])
spec = importlib.util.spec_from_loader("issue_token", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
factory, other = [], []
try:
    projects = m.load_registry(sys.argv[2])
    for p in projects:
        pid = p.get("id", ("", False))[0]
        if p.get("factory") != ("true", False):
            if pid:
                other.append(pid)
            continue
        if not m.PROJECT_ID_RE.match(pid):
            m.fail("factory project id %r is malformed" % pid)
        m.find_project(projects, pid)
        factory.append(pid)
except m.Fail as e:
    print(e, file=sys.stderr)
    sys.exit(1)
if not factory:
    sys.exit("the registry has no factory project")
factory.reverse()
factory.sort(key=lambda i: i == sys.argv[3])
for i in factory:
    print("factory", i)
for i in other:
    if i not in factory:
        print("other", i)
'

# FACTORY_IDS と OTHER_IDS を埋める。$@ は LIST_PY を走らせる身元の命令
load_ids() {
    local bin="$1" reg="$2" out kind id
    shift 2
    LOAD_ERR=""
    out="$("$@" python3 -I -c "$LIST_PY" "$bin" "$reg" "$PROJECT" </dev/null 2>&1)" || {
        LOAD_ERR="${out##*$'\n'}"
        return 1
    }
    FACTORY_IDS=()
    OTHER_IDS=()
    while read -r kind id; do
        case "$kind" in
            factory) FACTORY_IDS+=("$id") ;;
            other) OTHER_IDS+=("$id") ;;
        esac
    done <<<"$out"
}

# sudo -l の出力で、パスワードなしの許可が発行の呼びだけであることを見る。
# 読めない形の出力は不合格にする(甘くしない)。
SUDOLIST_PY='
import re, sys
ghapp, expected = sys.argv[1], set(sys.argv[2:])
text = sys.stdin.read()
lines = text.splitlines()
start = None
for i, l in enumerate(lines):
    if "may run the following commands" in l:
        start = i
if start is None:
    sys.exit("sudo -l の出力に許可の一覧が見つからぬ")
if "!authenticate" in text:
    sys.exit("!authenticate がある(パスワードなしの範囲が広い)")
entries = []
for l in lines[start + 1:]:
    s = l.strip()
    if not s:
        continue
    if s.startswith("("):
        entries.append(s)
    elif entries:
        entries[-1] += " " + s
    else:
        sys.exit("sudo -l の出力の形が読めぬ: " + s)
found = []
for e in entries:
    m = re.match(r"^\(([^)]*)\)\s*(.*)$", e)
    if not m:
        sys.exit("sudo -l の行の形が読めぬ: " + e)
    runas, nopass = m.group(1).strip(), False
    for item in m.group(2).split(","):
        item = item.strip()
        while True:
            t = re.match(r"^([A-Z_]+):\s*(.*)$", item)
            if not t:
                break
            tag, item = t.group(1), t.group(2)
            if tag == "NOPASSWD":
                nopass = True
            elif tag == "PASSWD":
                nopass = False
            elif tag == "SETENV":
                sys.exit("SETENV の付いた許可がある: " + e)
        if nopass:
            found.append((runas, item))
extra = [f for f in found if f[0] != ghapp or f[1] not in expected]
if extra:
    sys.exit("発行の %d 呼びの外にパスワードなしの許可がある: " % len(expected)
             + "; ".join("(%s) %s" % f for f in extra))
missing = expected - {f[1] for f in found}
if missing:
    sys.exit("発行の呼びのパスワードなしの許可が無い: " + "; ".join(sorted(missing)))
'

# ---------------------------------------------------------------- 事前確認(何も変えぬ)

key_parses() { openssl pkey -in "$1" -passin pass: -noout </dev/null >/dev/null 2>&1; }

# 元の .pem の中身は、元の利用者の権でだけ読む(root の権で、利用者の手の届かぬ路を読まぬ)
source_parses() { as_user openssl pkey -in "$1" -passin pass: -noout </dev/null >/dev/null 2>&1; }
read_source() { as_user cat -- "$1" </dev/null; }

# 元の .pem が Windows のドライブ(/mnt の下)に在るか。試験では /mnt の頭にも $R が付く
source_on_windows() {
    case "$KEY_SOURCE_REAL" in
        "$R"/mnt/*) return 0 ;;
    esac
    return 1
}

# 元の .pem の形を確かめる(中身は出さぬ)
check_key_source() {
    local f="$1" real
    [ ! -L "$f" ] || die "元の .pem が symlink。実のファイルの路を渡せ: $f"
    [ -f "$f" ] || die "元の .pem が普通のファイルでない: $f"
    [ -s "$f" ] || die "元の .pem が空: $f"
    real="$(realpath -e -- "$f")"
    case "$real" in
        "$KEY_DIR"/*) die "据え付け先そのものは元にできぬ: $f" ;;
    esac
    if [ -e "$KEY" ] && [ "$f" -ef "$KEY" ]; then
        die "据え付け先そのものは元にできぬ: $f"
    fi
    [ "$(stat -c '%h' -- "$f")" = 1 ] || die "元の .pem に別名(hard link)がある。1 本だけにしてから渡せ: $f"
    # 消すのは元の利用者の権で行う
    as_user test -w "$f" </dev/null || die "$AGENT_USER の権で元の .pem を書けぬゆえ消せぬ: $f"
    as_user test -w "$(dirname -- "$f")" </dev/null || die "$AGENT_USER の権で元の .pem の置き場を書けぬゆえ消せぬ: $f"
    as_user test -r "$f" </dev/null || die "$AGENT_USER の権で元の .pem を読めぬ: $f"
    source_parses "$f" || die "秘密鍵として読めぬ(openssl pkey が不合格。パスフレーズ付き・別の形式の疑い): $f"
}

# 陣の中の正本は、元の利用者の権で読んで写しを取る。
# (root で読むと、正本が symlink にすり替わっていた時に root しか読めぬ物を写してしまう)
snapshot_source() {
    local src="$1" dst="$2"
    [ -f "$src" ] && [ ! -L "$src" ] || die "正本が普通のファイルでない: $src"
    [ "$(realpath -e -- "$src")" = "$src" ] || die "正本の路に symlink がある: $src"
    as_user cat -- "$src" </dev/null >"$dst" || die "正本を読めぬ: $src"
    [ -s "$dst" ] || die "正本が空: $src"
    chmod 0644 "$dst"
}

preflight() {
    local home shell line k want

    if getent passwd "$GHAPP" >/dev/null; then
        IFS=: read -r _ _ _ _ _ home shell < <(getent passwd "$GHAPP")
        [ "$home" = "$GHAPP_HOME" ] || die "利用者 $GHAPP が既にあるが home が違う: $home"
        case "$shell" in
            */nologin | */false) ;;
            *) die "利用者 $GHAPP が既にあるが shell がログインできる形: $shell" ;;
        esac
    fi

    if [ -e "$KEY_SOURCE" ] || [ -L "$KEY_SOURCE" ]; then
        check_key_source "$KEY_SOURCE"
        KEY_MODE=install
    elif [ -f "$KEY" ] && key_parses "$KEY"; then
        KEY_MODE=keep
    else
        die "元の .pem が無く、据え付け済みの鍵も無い: $KEY_SOURCE"
    fi

    mkdir -p -- "$R/run"
    TMP="$(mktemp -d "$R/run/shogun-factory-setup.XXXXXX")"
    chmod 0755 "$TMP"

    snapshot_source "$SRC_TOKEN" "$TMP/issue-token"
    snapshot_source "$SRC_REG" "$TMP/projects.yaml"
    as_user python3 -I -c "$REGISTRY_PY" "$TMP/issue-token" "$TMP/projects.yaml" "$PROJECT" </dev/null \
        || die "登録簿 config/projects.yaml の $PROJECT が発行に使える形でない(上の理由)。factory: true と remote を直してから打て"
    load_ids "$TMP/issue-token" "$TMP/projects.yaml" as_user \
        || die "登録簿 config/projects.yaml の factory の製品に、発行に使える形でない物がある。直してから打て: $LOAD_ERR"

    conf_template >"$TMP/issue-token.conf"
    if [ -e "$CONF" ]; then
        # 既にある設定は書き換えぬ(人が入れた ID を守る)。固定の 3 欄だけ確かめる
        for k in KEY_PATH API_BASE REGISTRY_PATH; do
            want="$(grep -E "^$k=" "$TMP/issue-token.conf")"
            line="$(grep -E "^[[:space:]]*${k}[[:space:]]*=" "$CONF" || true)"
            [ "$line" = "$want" ] || die "既にある設定 $CONF の $k が違う。直すか退けてから打て(期待: $want)"
        done
    fi

    sudoers_content >"$TMP/shogun-factory.sudoers"
    chmod 0440 "$TMP/shogun-factory.sudoers"
    visudo -c -f "$TMP/shogun-factory.sudoers" </dev/null \
        || die "sudoers の下書きが visudo -cf の検査に通らぬ。置かぬ"
}

show_diff() {
    local installed="$1" new="$2" rc=0
    if [ ! -e "$installed" ]; then
        say "     (新しく置く)"
        return 0
    fi
    diff -u -- "$installed" "$new" || rc=$?
    case "$rc" in
        0) say "     (据え付け済みと同じ)" ;;
        1) say "     ↑ 据え付け済みとの差。見覚えの無い変更があれば y を打つな" ;;
        *) die "diff に失敗: $installed" ;;
    esac
}

show_plan() {
    say ""
    say "== これから行うこと(元の利用者: $AGENT_USER)=="
    if getent passwd "$GHAPP" >/dev/null; then
        say "1. 利用者 $GHAPP は在る。$GHAPP_HOME を 0700 にし、パスワードを封じる"
    else
        say "1. ログインできぬ専用の利用者 $GHAPP を作り、$GHAPP_HOME を 0700 にし、パスワードを封じる"
    fi
    if [ "$KEY_MODE" = install ]; then
        say "2. 鍵の置き場 $KEY_DIR (0700 $GHAPP)を作り、次の .pem を $KEY (0600 $GHAPP)へ写す"
        say "     元: $KEY_SOURCE"
        [ -e "$KEY" ] && say "     ※ 据え付け済みの鍵は、この鍵に差し替わる"
        if source_on_windows; then
            say "     写しを確かめた後、元の 1 ファイルを消す(/mnt の下ゆえ shred は使わず rm)"
        else
            say "     写しを確かめた後、元の 1 ファイルを消す(shred -u。無ければ rm)"
        fi
    else
        say "2. ※ 元の .pem は無い: $KEY_SOURCE"
        say "     据え付け済みの鍵 $KEY をそのまま使う(鍵は替わらぬ・何も消さぬ)"
    fi
    say "3. 発行の script を root 持ち 0755 で置く: $TOKEN_BIN"
    say "     正本 sha256: $(sha256sum <"$TMP/issue-token" | cut -d' ' -f1)"
    show_diff "$TOKEN_BIN" "$TMP/issue-token"
    say "4. 設定を root 持ち 0644 で置く: $CONF"
    if [ -e "$CONF" ]; then
        say "     (在る物は書き換えぬ。持ち主と権限だけ揃える)"
    else
        say "     (APP_ID と INSTALLATION_ID は空で置く)"
    fi
    say "5. 登録簿の写しを root 持ち 0644 で置く: $REG"
    say "     正本 sha256: $(sha256sum <"$TMP/projects.yaml" | cut -d' ' -f1)"
    show_diff "$REG" "$TMP/projects.yaml"
    say "6. sudoers を置く(下書きは visudo -cf の検査に通った): $SUDOERS (0440 root)"
    sed 's/^/     | /' "$TMP/shogun-factory.sudoers"
    say "7. 合否を自分で確かめる(発行の呼びを実際に打つ。ID が入っていればトークンが出る。表示せず捨てる)"
    say ""
}

confirm() {
    local ans=""
    printf 'この内容で進めるか? (y で進む。他は何もせず止まる): '
    read -r ans || ans=""
    printf '\n'
    if [ "$ans" != y ]; then
        FINISHED=1
        say "中止した。何も変えておらぬ。"
        exit 1
    fi
}

# ---------------------------------------------------------------- 製品を足す(--add-project)

preflight_add() {
    local f
    getent passwd "$GHAPP" >/dev/null || die "利用者 $GHAPP が無い。先に鍵の境界を据えよ(.pem の路を渡す形)"
    for f in "$TOKEN_BIN" "$CONF" "$REG" "$SUDOERS"; do
        [ -f "$f" ] && [ ! -L "$f" ] || die "鍵の境界が据わっておらぬ: $f。先に .pem の路を渡す形で据えよ"
    done

    mkdir -p -- "$R/run"
    TMP="$(mktemp -d "$R/run/shogun-factory-setup.XXXXXX")"
    chmod 0755 "$TMP"
    snapshot_source "$SRC_REG" "$TMP/projects.yaml"

    # 読み方は、鍵を持つ側で実際に決める物(据え付け済みの root 持ちの issue-token)に揃える
    local why
    why="$(as_user python3 -I -c "$REGISTRY_PY" "$TOKEN_BIN" "$TMP/projects.yaml" "$ADD_ID" </dev/null 2>&1)" \
        || die "登録簿 config/projects.yaml の $ADD_ID が発行に使える形でない。factory: true と remote(https)を直してから打て: ${why##*$'\n'}"
    load_ids "$TOKEN_BIN" "$TMP/projects.yaml" as_user \
        || die "登録簿 config/projects.yaml の factory の製品に、発行に使える形でない物がある。直してから打て: $LOAD_ERR"
    refuse_other_new_products

    sudoers_content >"$TMP/shogun-factory.sudoers"
    chmod 0440 "$TMP/shogun-factory.sudoers"
    visudo -c -f "$TMP/shogun-factory.sudoers" </dev/null \
        || die "sudoers の下書きが visudo -cf の検査に通らぬ。置かぬ"
}

# 今の sudoers の行と、これから許す製品(FACTORY_IDS)の比べ。1 行に 1 つの id。
# $1 が -13 なら新しく許す物、-23 なら許しを外す物
product_changes() {
    local old new
    old="$(sed -n "s|^ *$REAL_TOKEN_BIN \([^ ]*\) git.*|\1|p" "$SUDOERS" | sort -u)"
    new="$(printf '%s\n' "${FACTORY_IDS[@]}" | sort -u)"
    comm "$1" <(printf '%s\n' "$old") <(printf '%s\n' "$new")
}

# 新しく許すのは、打った id だけ。正本 config/projects.yaml は元の利用者の側で書き換えられる
# ゆえ、紛れた製品が一緒に許しに入らぬように止める(許しを外す側は止めぬ。打った id が
# 既に許されていて、新しく許す物が無い時も進む)
refuse_other_new_products() {
    local id others=()
    while read -r id; do
        if [ -n "$id" ] && [ "$id" != "$ADD_ID" ]; then
            others+=("$id")
        fi
    done < <(product_changes -13)
    [ "${#others[@]}" -eq 0 ] \
        || die "--add-project $ADD_ID で打った id のほかにも、新しく許す製品がある: ${others[*]}。何も変えておらぬ。config/projects.yaml でこれらの factory: true を外してから打ち直せ(足す製品が複数なら、1 つずつ factory: true を入れて打つ)"
}

# 発行を許す製品の増減
show_product_changes() {
    local id
    say "   発行を許す製品(これから): ${FACTORY_IDS[*]}"
    while read -r id; do
        [ -n "$id" ] && say "     + 新しく許す: $id"
    done < <(product_changes -13)
    while read -r id; do
        [ -n "$id" ] && say "     - 許しを外す: $id"
    done < <(product_changes -23)
    return 0
}

show_plan_add() {
    say ""
    say "== これから行うこと: 製品 $ADD_ID を足す(元の利用者: $AGENT_USER)=="
    say "   鍵・設定・発行の script は変えぬ。替えるのは次の 2 つだけ。"
    show_product_changes
    say ""
    say "1. 登録簿の写しを root 持ち 0644 で置く: $REG"
    say "     正本 sha256: $(sha256sum <"$TMP/projects.yaml" | cut -d' ' -f1)"
    show_diff "$REG" "$TMP/projects.yaml"
    say ""
    say "2. sudoers を作り直して置く(下書きは visudo -cf の検査に通った): $SUDOERS (0440 root)"
    show_diff "$SUDOERS" "$TMP/shogun-factory.sudoers"
    say "   置いた後の全文:"
    sed 's/^/     | /' "$TMP/shogun-factory.sudoers"
    say ""
    say "3. 合否を自分で確かめる(製品ごとに発行の呼びを実際に打つ。ID が入っていればトークンが出る。表示せず捨てる)"
    say ""
}

apply_registry_add() {
    STEP="1 登録簿の写し"
    cat -- "$REG" >"$TMP/projects.prev"
    ROLLBACK_REG=1
    install -m 0644 -o root -g root "$TMP/projects.yaml" "$REG"
    say "OK 1 $REG"
}

# ---------------------------------------------------------------- 据え付け

apply_user() {
    STEP="1 利用者 $GHAPP"
    if ! getent passwd "$GHAPP" >/dev/null; then
        useradd --system --user-group --create-home --home-dir "$GHAPP_HOME" \
            --shell /usr/sbin/nologin "$GHAPP" </dev/null
    fi
    [ -d "$GHAPP_HOME" ] || die "$GHAPP の home が無い: $GHAPP_HOME"
    chown "$GHAPP:$GHAPP" "$GHAPP_HOME"
    chmod 0700 "$GHAPP_HOME"
    passwd -l "$GHAPP" </dev/null >/dev/null
    say "OK 1 利用者 $GHAPP"
}

# 元の 1 ファイルだけを、元の利用者の権で消す(root の権で他を壊さぬ)
remove_source() {
    local ino rc=0
    if source_on_windows; then
        # NTFS の上の shred -u(uutils)は、改名した後に panic して残りを置いて行く
        as_user rm -f -- "$KEY_SOURCE" </dev/null || die "元の .pem を rm で消せなかった"
        say "   元の .pem は /mnt の下(Windows の NTFS)ゆえ rm で消した(確実な消去ではない)"
    elif command -v shred >/dev/null 2>&1; then
        ino="$(as_user stat -c '%i' -- "$KEY_SOURCE" </dev/null)" || die "元の .pem を調べられぬ。元は消さぬ"
        as_user shred -u -- "$KEY_SOURCE" </dev/null || rc=$?
        if [ "$rc" -ne 0 ]; then
            report_shred_leftover "$ino"
            die "元の .pem を shred で消せなかった(exit=$rc)"
        fi
    else
        as_user rm -f -- "$KEY_SOURCE" </dev/null || die "元の .pem を rm で消せなかった"
    fi
    [ ! -e "$KEY_SOURCE" ] || die "元の .pem がまだ在る"
}

# shred が失敗した後の知らせ。shred は消す前に名を 0 の並びへ変えて行くので、元の名が
# 無くても実体が残りうる。改名では番号(inode)が変わらぬゆえ、それで元の置き場を探す。
# 見つけた物は消さぬ(消すかは、読んだ人が決める)
report_shred_leftover() {
    local ino="$1" dir found rc=0
    dir="$(dirname -- "$KEY_SOURCE_REAL")"
    found="$(as_user find "$dir" -maxdepth 1 -type f -inum "$ino" </dev/null)" || rc=$?
    {
        printf '\n%s: shred が失敗した。鍵の写しは済み、元との一致も確かめてある: %s\n' "$NAME" "$KEY"
        if [ -n "$found" ]; then
            printf '元の .pem の実体が、次の路に残っている(エージェントから読める場所):\n'
            printf '%s\n' "$found" | sed 's/^/    /'
        elif [ "$rc" -eq 0 ]; then
            printf '元の置き場に、元の .pem の実体は見つからなかった: %s\n' "$dir"
        else
            printf '元の置き場を調べられなかった: %s\n' "$dir"
            printf '0 の並びの名(長さは元の名まで)のファイルが残っていないかを見よ。\n'
        fi
        printf 'この script は残りを消さぬ。確かめて消すかを決めてから、同じ行を打ち直せ(元の名が無ければ、据え付け済みの鍵を使う)。\n'
    } >&2
}

apply_key() {
    STEP="2 鍵"
    install -d -m 0700 -o "$GHAPP" -g "$GHAPP" "$KEY_DIR"
    if [ "$KEY_MODE" = install ]; then
        check_key_source "$KEY_SOURCE"   # y を待つ間に替わっていないか、もう一度
        # 持ち主と権限の揃った空のファイルを先に置き、元の利用者の権で読んだ流れを受ける
        # (uutils の install は、/dev/stdin から既にあるファイルへの上書きに失敗する)
        install -m 0600 -o "$GHAPP" -g "$GHAPP" /dev/null "$KEY"
        read_source "$KEY_SOURCE" >"$KEY" || die "$AGENT_USER の権で元の .pem を読めなかった。元は消さぬ"
        read_source "$KEY_SOURCE" | cmp -s - "$KEY" || die "写した鍵が元と一致せぬ。元は消さぬ"
        key_parses "$KEY" || die "写した鍵が読めぬ。元は消さぬ"
        STEP="2 元の .pem を消す"
        remove_source
        say "OK 2 鍵を写し、元を消した"
    else
        chown "$GHAPP:$GHAPP" "$KEY"
        chmod 0600 "$KEY"
        say "OK 2 据え付け済みの鍵を使う(替えておらぬ)"
    fi
}

apply_files() {
    STEP="3 発行の script"
    install -d -m 0755 -o root -g root "$LIB_DIR"
    install -m 0755 -o root -g root "$TMP/issue-token" "$TOKEN_BIN"
    say "OK 3 $TOKEN_BIN"

    STEP="4 設定"
    install -d -m 0755 -o root -g root "$ETC_DIR"
    if [ -e "$CONF" ]; then
        chown root:root "$CONF"
        chmod 0644 "$CONF"
    else
        install -m 0644 -o root -g root "$TMP/issue-token.conf" "$CONF"
    fi
    say "OK 4 $CONF"

    STEP="5 登録簿の写し"
    install -m 0644 -o root -g root "$TMP/projects.yaml" "$REG"
    say "OK 5 $REG"
}

# 差し替えに失敗した sudoers を元へ戻して止まる
undo_sudoers() {
    local had_prev="$1" why="$2"
    if [ "$had_prev" -eq 1 ]; then
        if install -m 0440 -o root -g root "$TMP/sudoers.prev" "$SUDOERS"; then
            die "$why。sudoers は前の内容へ戻した"
        fi
        KEEP_PREV=1
        {
            printf '%s: 前の写し: %s\n' "$NAME" "$TMP/sudoers.prev"
            printf '%s: 手で戻す(写しは /run の下ゆえ、再起動の前に。打ち直しより先に):\n' "$NAME"
            printf '    sudo install -m 0440 -o root -g root %s %s && sudo visudo -c\n' \
                "$TMP/sudoers.prev" "$SUDOERS"
        } >&2
        die "$why。sudoers を前の内容へ戻せなかった(上の写しから手で戻せ)"
    fi
    rm -f -- "$SUDOERS" || die "$why。今置いた sudoers を取り除けなかった。手で消せ: $SUDOERS"
    die "$why。今置いた sudoers は取り除いた"
}

apply_sudoers() {
    local had_prev=0 num="${1:-6}"
    STEP="$num sudoers"
    [ -d "$SUDOERS_DIR" ] || die "$SUDOERS_DIR が無い"
    visudo -c -f "$TMP/shogun-factory.sudoers" </dev/null >/dev/null \
        || die "sudoers の下書きが visudo -cf の検査に通らぬ。置かぬ"
    if [ -e "$SUDOERS" ]; then
        cat -- "$SUDOERS" >"$TMP/sudoers.prev"
        had_prev=1
    fi
    install -m 0440 -o root -g root "$TMP/shogun-factory.sudoers" "$SUDOERS" \
        || undo_sudoers "$had_prev" "sudoers を置けなかった"
    visudo -c </dev/null || undo_sudoers "$had_prev" "全体の visudo -c が通らぬ"
    say "OK $num $SUDOERS"
}

# ---------------------------------------------------------------- 合否

NG=0
pass() { printf '  PASS  %s\n' "$*"; }
ng() {
    printf '  FAIL  %s\n' "$*"
    NG=$((NG + 1))
}

expect_stat() {
    local path="$1" want="$2" got
    got="$(stat -c '%a %U:%G' -- "$path" 2>/dev/null)" || got="(無い)"
    if [ "$got" = "$want" ]; then
        pass "持ち主と権限 $want  $path"
    else
        ng "持ち主と権限: 期待 $want / 実 $got  $path"
    fi
}

# 元の利用者がその路に test の検査(-r/-w/-x)を通せぬこと。1(偽)以外は不合格
expect_user_cannot() {
    local flag="$1" path="$2" rc=0
    if [ ! -e "$path" ]; then
        ng "$AGENT_USER test $flag: 対象が無い  $path"
        return 0
    fi
    as_user test "$flag" "$path" </dev/null || rc=$?
    case "$rc" in
        1) pass "$AGENT_USER は test $flag が偽  $path" ;;
        0) ng "$AGENT_USER が test $flag を通る(境界が破れている)  $path" ;;
        *) ng "$AGENT_USER test $flag の確かめ自体が失敗(exit=$rc)  $path" ;;
    esac
}

# パスワードなしで(認証の記録も使わず)sudo を呼ぶ。標準出力は常に捨てる。
# 結果は SUDO_RC と SUDO_ERR(標準エラーの 1 行目)に入る
probe_sudo() {
    local err
    SUDO_RC=0
    err="$(as_user sudo -k -n "$@" </dev/null 2>&1 >/dev/null)" || SUDO_RC=$?
    SUDO_ERR="${err%%$'\n'*}"
}

ids_unset() {
    ! grep -Eq '^[[:space:]]*APP_ID[[:space:]]*=[[:space:]]*[^[:space:]]' "$CONF" 2>/dev/null \
        || ! grep -Eq '^[[:space:]]*INSTALLATION_ID[[:space:]]*=[[:space:]]*[^[:space:]]' "$CONF" 2>/dev/null
}

expect_token_command_runs() {
    local id="$1" profile="$2" label
    label="sudo -n -u $GHAPP issue-token $id $profile"
    probe_sudo -u "$GHAPP" "$REAL_TOKEN_BIN" "$id" "$profile"
    if [ "$SUDO_RC" -eq 0 ]; then
        pass "$label: パスワードなしで走り、発行に成功(トークンは表示せず捨てた)"
    elif [[ "$SUDO_ERR" == "issue-token: "* ]]; then
        # sudo は通り、発行の script が理由を出して止まった
        if ids_unset && [[ "$SUDO_ERR" == *"未設定"* ]]; then
            pass "$label: パスワードなしで走る。ID が未設定で停止(期待どおり): $SUDO_ERR"
        else
            ng "$label: sudo は通ったが発行に失敗: $SUDO_ERR"
        fi
    else
        ng "$label: 走らぬ(exit=$SUDO_RC): $SUDO_ERR"
    fi
}

expect_sudo_refused() {
    local label="$1"
    shift
    probe_sudo "$@"
    if [ "$SUDO_RC" -ne 0 ] && [[ "$SUDO_ERR" != "issue-token: "* ]]; then
        pass "拒まれる: $label"
    else
        ng "パスワードなしで通ってしまう: $label"
    fi
}

run_check() {
    local list rc msg p size d id profile expected=()
    NG=0
    say ""
    say "== 合否の確かめ(元の利用者: $AGENT_USER・何も変えぬ)=="

    # 確かめの手そのものが動くこと(動かねば「読めぬ」が偽の合格になる)
    if as_user true </dev/null; then
        pass "runuser -u $AGENT_USER が動く"
    else
        ng "runuser -u $AGENT_USER が動かぬ"
    fi

    if getent passwd "$GHAPP" >/dev/null; then
        pass "利用者 $GHAPP が在る"
    else
        ng "利用者 $GHAPP が無い"
    fi

    expect_stat "$GHAPP_HOME" "700 $GHAPP:$GHAPP"
    expect_stat "$KEY_DIR" "700 $GHAPP:$GHAPP"
    expect_stat "$KEY" "600 $GHAPP:$GHAPP"
    size="$(stat -c '%s' -- "$KEY" 2>/dev/null)" || size=0
    if [ "$size" -gt 0 ]; then pass "鍵の大きさ $size bytes"; else ng "鍵が無いか空"; fi
    if [ -f "$KEY" ] && key_parses "$KEY"; then
        pass "鍵として読める(openssl pkey -noout)"
    else
        ng "鍵として読めぬ(openssl pkey -noout)"
    fi
    if as_ghapp test -r "$KEY" </dev/null; then
        pass "$GHAPP は鍵を読める"
    else
        ng "$GHAPP が鍵を読めぬ"
    fi
    expect_user_cannot -r "$KEY"
    expect_user_cannot -w "$KEY"
    expect_user_cannot -r "$KEY_DIR"

    expect_stat "$LIB_DIR" "755 root:root"
    expect_stat "$TOKEN_BIN" "755 root:root"
    expect_stat "$ETC_DIR" "755 root:root"
    expect_stat "$CONF" "644 root:root"
    expect_stat "$REG" "644 root:root"
    expect_stat "$SUDOERS" "440 root:root"
    for p in "$TOKEN_BIN" "$CONF" "$REG" "$SUDOERS"; do
        expect_user_cannot -w "$p"
        d="$(dirname -- "$p")"
        while [ "$d" != / ] && [ "$d" != "$R" ]; do
            expect_user_cannot -w "$d"
            d="$(dirname -- "$d")"
        done
    done

    # 対象の製品は、root しか書けぬ登録簿の写しから引く
    if load_ids "$TOKEN_BIN" "$REG" as_ghapp; then
        pass "登録簿の写しの factory の製品: ${FACTORY_IDS[*]}"
    else
        FACTORY_IDS=("$PROJECT")
        OTHER_IDS=()
        ng "登録簿の写しから factory の製品を引けぬ(以下は $PROJECT だけを見る): $LOAD_ERR"
    fi
    mapfile -t expected < <(token_commands)

    if [ -f "$SUDOERS" ] && cmp -s -- "$SUDOERS" <(sudoers_content); then
        pass "sudoers の中身が定めの字と一致"
    else
        ng "sudoers が無いか、定めの字と違う"
    fi
    if visudo -c </dev/null >/dev/null 2>&1; then pass "visudo -c(全体)"; else ng "visudo -c(全体)が通らぬ"; fi

    for id in "${FACTORY_IDS[@]}"; do
        if msg="$(as_ghapp python3 -I -c "$REGISTRY_PY" "$TOKEN_BIN" "$REG" "$id" </dev/null 2>&1)"; then
            pass "登録簿の写しの $id は発行の対象に使える形"
        else
            ng "登録簿の写しの $id が使えぬ: ${msg##*$'\n'}"
        fi
    done

    say "  -- sudo -l -U $AGENT_USER --"
    rc=0
    list="$(sudo -n -l -U "$AGENT_USER" </dev/null 2>&1)" || rc=$?
    printf '%s\n' "$list" | sed 's/^/     | /'
    if [ "$rc" -ne 0 ]; then
        ng "sudo -l -U が失敗(exit=$rc)"
    elif msg="$(printf '%s\n' "$list" | python3 -I -c "$SUDOLIST_PY" "$GHAPP" "${expected[@]}" 2>&1)"; then
        pass "パスワードなしの許可は発行の ${#expected[@]} 呼びだけ"
    else
        ng "$msg"
    fi

    for id in "${FACTORY_IDS[@]}"; do
        for profile in git gh; do
            expect_token_command_runs "$id" "$profile"
        done
    done
    for id in "${OTHER_IDS[@]}"; do
        for profile in git gh; do
            expect_sudo_refused "factory でない project: $id $profile" -u "$GHAPP" "$REAL_TOKEN_BIN" "$id" "$profile"
        done
    done
    expect_sudo_refused "root で true" /usr/bin/true
    expect_sudo_refused "$GHAPP で id" -u "$GHAPP" /usr/bin/id
    expect_sudo_refused "別の project" -u "$GHAPP" "$REAL_TOKEN_BIN" other-project git
    expect_sudo_refused "引数を足す" -u "$GHAPP" "$REAL_TOKEN_BIN" "$PROJECT" git extra
    expect_sudo_refused "root として発行の script" "$REAL_TOKEN_BIN" "$PROJECT" git
    expect_sudo_refused "環境変数を渡す" -u "$GHAPP" SOME_VAR=1 "$REAL_TOKEN_BIN" "$PROJECT" git

    say ""
    if [ "$NG" -eq 0 ]; then
        if ids_unset; then
            say "RESULT: PASS(鍵の境界は合格。App ID / installation ID は未設定ゆえ、トークンの発行は未確認)"
        else
            say "RESULT: PASS"
        fi
        return 0
    fi
    say "RESULT: FAIL($NG 件。上の FAIL の行を見よ)"
    return 1
}

next_steps() {
    say ""
    say "次の手: App ID と installation ID を入れる(<…> を実の数字に替えて 1 行):"
    say "  $(set_ids_command)"
    say "入れた後の確かめ: sudo bash scripts/factory/setup-key-boundary.sh --check"
    say "終わったら sudo -k を打つ(認証の記録を捨てる)。"
    if [ "$KEY_MODE" = install ] && source_on_windows; then
        say ""
        say "注意: 元の .pem は /mnt の下(Windows の NTFS)に在った。消去は確実でない。"
        say "      ごみ箱・ダウンロードの履歴・同期の写しも見よ。写しが残った疑いがあれば、"
        say "      GitHub で新しい鍵を作って古い鍵を失効させよ(docs/factory/github-setup.md)。"
    fi
}

# ---------------------------------------------------------------- main

run_add_project() {
    preflight_add
    show_plan_add
    confirm

    APPLYING=1
    apply_registry_add
    apply_sudoers 2
    ROLLBACK_REG=0
    FINISHED=1

    local rc=0
    run_check || rc=1
    say ""
    say "終わったら sudo -k を打つ(認証の記録を捨てる)。"
    exit "$rc"
}

main() {
    [ "$#" -ge 1 ] || usage
    local mode="$1"
    case "$mode" in
        --add-project)
            [ "$#" -eq 2 ] || usage
            ADD_ID="$2"
            ;;
        --check) [ "$#" -eq 1 ] || usage ;;
        -h | --help) usage ;;
        -*) usage ;;
        "") usage ;;
        *) [ "$#" -eq 1 ] || usage ;;
    esac

    trap on_exit EXIT
    init_env
    local invoked_from="$PWD"
    cd /    # ghapp は呼んだ場所に入れぬことがある

    if [ "$mode" = --check ]; then
        run_check || exit 1
        exit 0
    fi

    if [ "$mode" = --add-project ]; then
        [[ "$ADD_ID" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] \
            || die "id の字が不正(英数字で始まり、英数字と . _ - だけ)"
        run_add_project
    fi

    case "$mode" in
        *.pem) ;;
        *) die "引数は .pem のファイルの路(Windows の路は /mnt/c/… の形で)" ;;
    esac
    case "$mode" in
        /*) KEY_SOURCE="$mode" ;;
        *) KEY_SOURCE="$invoked_from/$mode" ;;
    esac
    KEY_SOURCE_REAL="$(realpath -m -- "$KEY_SOURCE")"

    preflight
    show_plan
    confirm

    APPLYING=1
    apply_user
    apply_key
    apply_files
    apply_sudoers
    FINISHED=1

    local rc=0
    run_check || rc=1
    next_steps
    exit "$rc"
}

# 全体を読み込んでから走る(走っている最中のファイルの書き換えに引きずられぬ)
# shellcheck disable=SC2317
{ main "$@"; exit; }
