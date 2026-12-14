#!/usr/bin/env bash
# setup-reviewer.sh — 審(PR のレビューの席)の境を一括で据え付け、合否を出す
#
# 使い方(エージェントの pane の外の端末で、人が打つ):
#   sudo bash scripts/factory/setup-reviewer.sh <審の App の秘密鍵の .pem の路>
#   sudo bash scripts/factory/setup-reviewer.sh --check       # 確かめだけ(何も変えぬ)
#   sudo bash scripts/factory/setup-reviewer.sh --uninstall   # 外す(sudoers を先に消す)
#
# 名・路・欄の約束は docs/factory/reviewer-interface.md、手の順と戻し方は
# docs/factory/setup-reviewer.md。先に鍵の境界(setup-key-boundary.sh)が据わっていること。
# 登録簿の写し(/etc/shogun-factory/projects.yaml)はこの script では書かぬ。正本
# config/projects.yaml と違う時だけ、始め(審の sudoers を置く前)に
# setup-key-boundary.sh --add-project を中から呼んで置き直す(その中でもう 1 度 y を聞く)。
# 打つ前に一覧を出し、y の時だけ進む。何度打っても同じ形になる。
# 秘密鍵の中身と内部語の一覧の中身は、どこにも表示せず、ログにも一時ファイルにも写さぬ
# (確かめは持ち主・権限・大きさ・読めることの成否だけ)。
#
# --check の注意: 読みだけの token(pull_requests: read)を、登録簿の写しの factory: true の
# 製品ごとに実際に 1 度ずつ発行し、表示せず捨てて失効させる。GitHub の repo には何も書かぬ。
# 発行の回数は照らす製品の数(上限は設けぬ)。1 製品の待ちは署名・発行・失効のそれぞれ 15 秒まで。
#
# 試験用の差し替え: 環境変数 SR_TEST_ROOT(.work/ の下の絶対路)を置くと、据え付け先の路の
# 頭がそこになり、PATH の偽の命令が使われる。この時の発行の宛ては SR_TEST_API_BASE
# (127.0.0.1 に限る)。root で走る時に SR_TEST_ROOT があれば止まる。
set -euo pipefail

NAME="setup-reviewer"
RUSER="factory-review" # 審
KUSER="ghapp-review"   # 審の App の鍵持ち
WUSER="ghapp"          # 書き手の App の鍵持ち(今の物。変えぬ)
PROJECT="peak-sim"
APP_ID="6052903"            # 審の App shun2580-factory-reviewer
APP_BOT_LOGIN="shun2580-factory-reviewer[bot]" # 審の App の bot の login(ci-attest の出し手の見分け)
INSTALLATION_ID="188882411" # 審の App の peak-sim への導入(試しの読みの値)
API_BASE="https://api.github.com"
CLAUDE_VERSION="2.1.336" # 旗を確かめた版
NPM_PACKAGE="@anthropic-ai/claude-code"
NPM_REGISTRY="https://registry.npmjs.org/"
export LC_ALL=C.UTF-8
umask 022

R=""      # 据え付け先の路の頭。本番は空
TMP=""    # 事前確認の写しの置き場(秘密を置かぬ)
APPLYING=0
FINISHED=0
KEEP_PREV=0 # 1 なら、終わる時に前の sudoers の写しを残す(戻せなかった時)
STEP=""
KEY_SOURCE=""      # 引数の .pem(絶対路)
KEY_SOURCE_REAL="" # 同じ物の実の路
KEY_MODE=""        # install=写して元を消す / keep=据え付け済みの鍵を使う
MODEL=""
EFFORT=""
LEAK_IDENTITIES=""
REG_DIFFERS=0   # 1 なら、登録簿の写しを鍵の境界の script に置き直させる
BOUNDARY_COPY="" # 呼ぶ鍵の境界の script の写し(TMP の下の木)
REG_COPY=""     # 登録簿の正本の写し(同じ木)

# 根持ちの置き場へ写す物: 置く名 | mode | 正本(repo の相対路)
LIB_FILES=(
    "review-gh|0755|scripts/factory/review-gh"
    "review_leak_gate.py|0644|scripts/githooks/common/leak_gate.py"
    "review-mcp|0755|scripts/factory/review-mcp"
    "review-run|0755|scripts/factory/review-run"
    "review-prompt.md|0644|scripts/factory/review-prompt.md"
    "review-settings.json|0644|scripts/factory/review-settings.json"
    "review-mcp.json|0644|scripts/factory/review-mcp.json"
)

die() {
    printf '%s: FAIL: %s\n' "$NAME" "$*" >&2
    exit 1
}

say() { printf '%s\n' "$*"; }

usage() {
    cat >&2 <<'EOF'
usage: sudo bash scripts/factory/setup-reviewer.sh <審の App の秘密鍵の .pem の路>
       sudo bash scripts/factory/setup-reviewer.sh --check
       sudo bash scripts/factory/setup-reviewer.sh --uninstall
EOF
    exit 2
}

# shellcheck disable=SC2317,SC2329  # trap から呼ぶ
on_exit() {
    local rc=$? spec name
    if [ "$APPLYING" -eq 1 ] && [ "$FINISHED" -eq 0 ]; then
        printf '\n%s: FAIL: 途中で止まった(段: %s・exit=%s)。理由は上の行。直して同じ命令を打ち直せ。\n' \
            "$NAME" "$STEP" "$rc" >&2
        if [ -n "$KEY_SOURCE" ] && [ -e "$KEY_SOURCE" ]; then
            printf '%s: 注意: 元の .pem はまだ残っている(エージェントから読める場所のまま): %s\n' \
                "$NAME" "$KEY_SOURCE" >&2
        fi
    fi
    if [ -n "$TMP" ] && [ -d "$TMP" ]; then
        for spec in "${LIB_FILES[@]}"; do
            name="${spec%%|*}"
            rm -f -- "$TMP/$name"
        done
        rm -f -- "$TMP/review-gh.conf" "$TMP/review-run.conf" "$TMP/shogun-factory-review.sudoers" \
            "$TMP/boundary/scripts/factory/setup-key-boundary.sh" \
            "$TMP/boundary/scripts/factory/issue-token" "$TMP/boundary/config/projects.yaml"
        for name in boundary/scripts/factory boundary/scripts boundary/config boundary; do
            [ ! -d "$TMP/$name" ] || rmdir -- "$TMP/$name" || true
        done
        if [ "$KEEP_PREV" -eq 0 ]; then
            rm -f -- "$TMP/sudoers.prev"
            rmdir -- "$TMP" || true
        fi
    fi
}

# ---------------------------------------------------------------- 環境の準備

init_env() {
    local self_dir c
    self_dir="$(dirname -- "${BASH_SOURCE[0]}")"
    REPO="$(cd -- "$self_dir/../.." && pwd -P)"

    if [ -n "${SR_TEST_ROOT:-}" ]; then
        [ "$(id -u)" -ne 0 ] || die "SR_TEST_ROOT は試験専用。root では受け付けぬ"
        case "$SR_TEST_ROOT" in
            /*/.work/*) ;;
            *) die "SR_TEST_ROOT は .work/ の下の絶対路に限る" ;;
        esac
        [ -d "$SR_TEST_ROOT" ] || die "SR_TEST_ROOT が無い"
        [[ "${SR_TEST_API_BASE:-}" =~ ^http://127\.0\.0\.1:[0-9]+$ ]] \
            || die "試験の形では SR_TEST_API_BASE に http://127.0.0.1:<port> が要る"
        R="$SR_TEST_ROOT"
        MINT_API="$SR_TEST_API_BASE"
        say "*** 試験の形: 据え付け先の頭は $R ***"
    else
        [ "$(id -u)" -eq 0 ] || die "root で走らせる: sudo bash scripts/factory/setup-reviewer.sh <路 | --check | --uninstall>"
        PATH=/usr/sbin:/usr/bin:/sbin:/bin
        export PATH
        MINT_API="$API_BASE"
    fi

    # 実の路(sudoers・設定に書く字)
    REAL_LIB=/usr/local/lib/shogun-factory
    REAL_ETC=/etc/shogun-factory
    REAL_RHOME=/home/$RUSER
    REAL_KHOME=/home/$KUSER
    REAL_KEY=$REAL_KHOME/keys/review.pem
    REAL_REG=$REAL_ETC/projects.yaml
    REAL_WORDS=$REAL_ETC/review-leak-words.txt
    REAL_GH=$REAL_LIB/review-gh
    REAL_RUN=$REAL_LIB/review-run
    REAL_CLAUDE=$REAL_RHOME/.local/bin/claude

    # 据え付け先(試験の時だけ頭が付く)
    LIB_DIR="$R$REAL_LIB"
    ETC_DIR="$R$REAL_ETC"
    RHOME="$R$REAL_RHOME"
    KHOME="$R$REAL_KHOME"
    KEY_DIR="$KHOME/keys"
    KEY="$R$REAL_KEY"
    KSTATE="$KHOME/state"
    REG="$R$REAL_REG"
    WORDS="$R$REAL_WORDS"
    GH_CONF="$ETC_DIR/review-gh.conf"
    RUN_CONF="$ETC_DIR/review-run.conf"
    SUDOERS_DIR="$R/etc/sudoers.d"
    SUDOERS="$SUDOERS_DIR/shogun-factory-review"
    CLAUDE_BIN="$R$REAL_CLAUDE"

    for c in useradd userdel passwd getent id install visudo runuser sudo openssl python3 stat \
        sha256sum cmp diff mktemp realpath chown chmod uname env npm ls; do
        command -v "$c" >/dev/null 2>&1 || die "必要な命令が無い: $c"
    done

    # 陣の利用者(エージェントが動いている利用者)
    AGENT_USER="${SUDO_USER:-}"
    [ -n "$AGENT_USER" ] || die "陣の利用者が分からぬ(SUDO_USER が空)。普段の利用者の端末から sudo で打て"
    [[ "$AGENT_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "陣の利用者の名の字が不正"
    case "$AGENT_USER" in
        root | "$RUSER" | "$KUSER" | "$WUSER") die "陣の利用者が $AGENT_USER。普段の利用者の端末から sudo で打て" ;;
    esac
    getent passwd "$AGENT_USER" >/dev/null || die "利用者が無い: $AGENT_USER"
    local home
    IFS=: read -r _ _ _ _ _ home _ < <(getent passwd "$AGENT_USER")
    [[ "$home" = /* ]] || die "$AGENT_USER の home が分からぬ"
    # 内部語の一覧の正本(陣の利用者の home。中身は表示せぬ)
    WORDS_SRC="$R$home/.config/multi-agent-shogun/leak_words.txt"
}

as_user() { runuser -u "$AGENT_USER" -- "$@"; }
as_reviewer() { runuser -u "$RUSER" -- "$@"; }
as_keyholder() { runuser -u "$KUSER" -- "$@"; }

# 審の身元で、陣と受けた環境を持ち込まずに走らせる(review-run が起こす形と同じ値)
in_review_env() {
    as_reviewer env -i "HOME=$RHOME" "USER=$RUSER" "LOGNAME=$RUSER" \
        "PATH=$RHOME/.local/bin:/usr/bin:/bin" LANG=C.UTF-8 "TMPDIR=$RHOME/tmp" "$@"
}

user_exists() { getent passwd "$1" >/dev/null; }

user_home_of() {
    local home
    IFS=: read -r _ _ _ _ _ home _ < <(getent passwd "$1")
    printf '%s\n' "$home"
}

user_shell_of() {
    local shell
    IFS=: read -r _ _ _ _ _ _ shell < <(getent passwd "$1")
    printf '%s\n' "$shell"
}

# $1 の群の名を 1 行に 1 つ
groups_of() { id -nG "$1" | tr ' ' '\n' | sed '/^$/d'; }

# 審・鍵持ちの群が、陣の利用者・ghapp・互いの群と重ならぬこと。重なりがあれば 1 行で出して失敗
group_overlap() {
    local a b g
    for a in "$RUSER" "$KUSER"; do
        user_exists "$a" || continue
        for b in "$AGENT_USER" "$WUSER" "$RUSER" "$KUSER"; do
            [ "$a" != "$b" ] || continue
            user_exists "$b" || continue
            while read -r g; do
                if groups_of "$b" | grep -qxF -- "$g"; then
                    printf '%s と %s が群 %s を共に持つ\n' "$a" "$b" "$g"
                    return 1
                fi
            done < <(groups_of "$a")
        done
    done
    return 0
}

# ---------------------------------------------------------------- 中身の定義

gh_conf_content() {
    cat <<EOF
APP_ID=$APP_ID
INSTALLATION_ID=$INSTALLATION_ID
KEY_PATH=$REAL_KEY
API_BASE=$API_BASE
REGISTRY_PATH=$REAL_REG
LEAK_WORDS_PATH=$REAL_WORDS
LEAK_IDENTITIES=$LEAK_IDENTITIES
STATE_DIR=$REAL_KHOME/state
READ_PATHS=docs/review-checklist.md
POSTS_PER_CONTRACT=4
POSTS_PER_DAY=20
JOB_TTL_SEC=2400
APP_BOT_LOGIN=$APP_BOT_LOGIN
ATTEST_POSTS_PER_HEAD=4
ATTEST_POSTS_PER_DAY=100
EOF
}

run_conf_content() {
    cat <<EOF
CLAUDE_BIN=$REAL_CLAUDE
MODEL=$MODEL
EFFORT=$EFFORT
TIMEOUT_SEC=1800
RUNS_PER_DAY=20
STATE_DIR=$REAL_RHOME/state
WORK_DIR=$REAL_RHOME/work
REGISTRY_PATH=$REAL_REG
ATTEST_RUNS_PER_DAY=200
EOF
}

sudoers_content() {
    cat <<EOF
# the army user may start one review; the reviewer may call the review tool
Cmnd_Alias FACTORY_REVIEW_RUN = $REAL_RUN ""
Cmnd_Alias FACTORY_REVIEW_GH  = $REAL_GH ""
Defaults!FACTORY_REVIEW_RUN !setenv
Defaults!FACTORY_REVIEW_GH  !setenv
$AGENT_USER ALL = ($RUSER) NOPASSWD: FACTORY_REVIEW_RUN
$RUSER ALL = ($KUSER) NOPASSWD: FACTORY_REVIEW_GH
EOF
}

# config/settings.yaml の cli.agents.gunshi の model と effort(O10)
SETTINGS_PY='
import re, sys
import yaml
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        g = yaml.safe_load(f)["cli"]["agents"]["gunshi"]
    kind, model, effort = g["type"], g["model"], g["effort"]
except Exception:
    sys.exit("cli.agents.gunshi の type / model / effort を読めぬ")
if kind != "claude":
    sys.exit("cli.agents.gunshi の type が claude でない")
if not (isinstance(model, str) and re.fullmatch(r"claude-[a-z0-9.-]{1,60}", model)):
    sys.exit("cli.agents.gunshi の model の字が不正")
if effort not in ("low", "medium", "high", "xhigh", "max"):
    sys.exit("cli.agents.gunshi の effort の字が不正")
print(model, effort)
'

# 登録簿(正本か写し)に、審が要る形の製品が在るか。在れば repo の名を出す
REGISTRY_PY='
import re, sys
import yaml
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        projects = yaml.safe_load(f)["projects"]
    hits = [p for p in projects if isinstance(p, dict) and p.get("id") == sys.argv[2]]
except Exception:
    sys.exit("登録簿を読めぬ")
if len(hits) != 1:
    sys.exit("%s の項が 1 つでない" % sys.argv[2])
p = hits[0]
if p.get("factory") is not True:
    sys.exit("%s が factory: true でない" % sys.argv[2])
m = re.fullmatch(r"https://github\.com/[A-Za-z0-9_.-]+/([A-Za-z0-9_.-]+?)(?:\.git)?/?", str(p.get("remote", "")))
if not m:
    sys.exit("%s の remote が https://github.com/<owner>/<repo> でない" % sys.argv[2])
if not (isinstance(p.get("app_login"), str) and p["app_login"]):
    sys.exit("%s に app_login が無い" % sys.argv[2])
print(m.group(1))
'

# --check で照らす製品の id を 1 行に 1 つ出す: $2(据え付けが使う製品)と、factory: true の全て
PRODUCTS_PY='
import sys
import yaml
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        projects = yaml.safe_load(f)["projects"]
    ids = [str(p.get("id")) for p in projects if isinstance(p, dict) and p.get("factory") is True]
except Exception:
    sys.exit("登録簿を読めぬ")
print("\n".join([sys.argv[2]] + [i for i in ids if i != sys.argv[2]]))
'

# 内部語の一覧が、審の道具と同じ読み方で読めるか(語も当たった字も出さぬ)
WORDS_PY='
import sys
import importlib.util
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
loader = SourceFileLoader("review_leak_gate", sys.argv[1])
spec = importlib.util.spec_from_loader("review_leak_gate", loader)
m = importlib.util.module_from_spec(spec)
sys.modules["review_leak_gate"] = m
loader.exec_module(m)
from pathlib import Path
try:
    m.build_rules(Path(sys.argv[2]), [x for x in sys.argv[3].split(",") if x])
except m.GateError as e:
    sys.exit(str(e))
except Exception as e:
    sys.exit("読めぬ (%s)" % type(e).__name__)
'

# 写す正本の形(据え付ける前に、壊れた写しを止める)
SOURCE_PY='
import json, sys
path, name = sys.argv[1], sys.argv[2]
with open(path, "rb") as f:
    data = f.read()
try:
    if name.endswith(".json"):
        json.loads(data.decode("utf-8"))
    elif name.endswith(".py") or name in ("review-gh", "review-mcp", "review-run"):
        if name in ("review-gh", "review-mcp", "review-run") and data.split(b"\n", 1)[0] != b"#!/usr/bin/python3 -I":
            sys.exit("1 行目が #!/usr/bin/python3 -I でない")
        compile(data, name, "exec", dont_inherit=True)
except (ValueError, SyntaxError) as e:
    sys.exit("形が壊れている (%s)" % type(e).__name__)
'

# 読みだけの token を 1 度発行して捨てる(鍵持ちの身元で走る。鍵を読むのは openssl だけ。
# token も応答の本文も出さぬ)。引数: 鍵の路 / App ID / installation ID / API の頭 / repo の名
MINT_PY='
import base64, json, ssl, subprocess, sys, time
import urllib.error, urllib.request

key, app_id, inst, api, repo = sys.argv[1:6]
WANT = {"pull_requests": "read"}

def b64url(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None

def call(method, path, auth, body=None):
    url = api + path
    req = urllib.request.Request(url, data=body, method=method, headers={
        "Authorization": "Bearer " + auth,
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "Content-Type": "application/json",
        "User-Agent": "shogun-factory-setup-reviewer",
    })
    handlers = [urllib.request.ProxyHandler({}), NoRedirect()]
    if url.startswith("https://"):
        handlers.append(urllib.request.HTTPSHandler(
            context=ssl.create_default_context(cafile="/etc/ssl/certs/ca-certificates.crt")))
    with urllib.request.build_opener(*handlers).open(req, timeout=15) as resp:
        return resp.status, resp.read(1 << 20)

def main():
    now = int(time.time())
    head = b64url(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
    claims = b64url(json.dumps({"iat": now - 60, "exp": now + 540, "iss": app_id}).encode())
    signing = head + "." + claims
    r = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", key],
                       input=signing.encode("ascii"), stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, env={"LC_ALL": "C"}, timeout=15)
    if r.returncode != 0 or not r.stdout:
        return "鍵で署名できぬ"
    jwt = signing + "." + b64url(r.stdout)
    body = json.dumps({"repositories": [repo], "permissions": WANT}).encode()
    status, data = call("POST", "/app/installations/%s/access_tokens" % inst, jwt, body)
    if status != 201:
        return "発行の返りが HTTP %d" % status
    doc = json.loads(data.decode("utf-8"))
    token = doc.get("token")
    if not isinstance(token, str) or len(token) < 8:
        return "発行の返りに token が無い"
    wrong = None
    granted = doc.get("permissions")
    if not isinstance(granted, dict) or {k: v for k, v in granted.items() if k != "metadata"} != WANT:
        wrong = "発行された権限が頼み(pull_requests: read)と違う"
    repos = doc.get("repositories")
    if isinstance(repos, list) and sorted(str(x.get("name")) for x in repos) != [repo]:
        wrong = "発行された token の repo が頼みと違う"
    try:
        status, _ = call("DELETE", "/installation/token", token)
        if status != 204:
            return wrong or "token の失効の返りが HTTP %d" % status
    except (urllib.error.URLError, OSError):
        return wrong or "token を失効できなかった(1 時間で切れる)"
    return wrong

try:
    problem = main()
except urllib.error.HTTPError as e:
    problem = "GitHub の返りが HTTP %d" % e.code
except Exception as e:
    problem = "失敗 (%s)" % type(e).__name__
if problem:
    sys.exit(problem)
'

# 1 行の JSON の返り(標準入力)を調べる。引数: 期待する欄と値の組
REPLY_PY='
import json, sys
lines = [l for l in sys.stdin.read().splitlines() if l.strip()]
try:
    doc = json.loads(lines[-1])
    ok = all(doc.get(a.split("=", 1)[0]) == json.loads(a.split("=", 1)[1]) for a in sys.argv[1:])
except (IndexError, ValueError, AttributeError):
    ok = False
sys.exit(0 if ok else 1)
'

# ---------------------------------------------------------------- 事前確認(何も変えぬ)

key_parses() { openssl pkey -in "$1" -passin pass: -noout </dev/null >/dev/null 2>&1; }

# 元の .pem の中身は、陣の利用者の権でだけ読む(root の権で、利用者の手の届かぬ路を読まぬ)
source_parses() { as_user openssl pkey -in "$1" -passin pass: -noout </dev/null >/dev/null 2>&1; }
read_as_user() { as_user cat -- "$1" </dev/null; }

# 元の .pem が Windows のドライブ(/mnt の下)に在るか。試験では /mnt の頭にも $R が付く
source_on_windows() {
    case "$KEY_SOURCE_REAL" in
        "$R"/mnt/*) return 0 ;;
    esac
    return 1
}

check_key_source() {
    local f="$1" real
    [ ! -L "$f" ] || die "元の .pem が symlink。実のファイルの路を渡せ: $f"
    [ -f "$f" ] || die "元の .pem が普通のファイルでない: $f"
    [ -s "$f" ] || die "元の .pem が空: $f"
    real="$(realpath -e -- "$f")"
    case "$real" in
        "$KHOME"/* | "$R"/home/"$WUSER"/*) die "据え付け済みの鍵の置き場の物は元にできぬ: $f" ;;
    esac
    [ "$(stat -c '%h' -- "$f")" = 1 ] || die "元の .pem に別名(hard link)がある。1 本だけにしてから渡せ: $f"
    # 消すのは陣の利用者の権で行う。消せぬ元は、受け付けぬ(陣から読める鍵が残るため)
    as_user test -w "$f" </dev/null \
        || die "$AGENT_USER の権で元の .pem を書けぬゆえ消せぬ: $f(/mnt の下なら、Linux の側へ移すか Windows の側の権を直してから打て)"
    as_user test -w "$(dirname -- "$f")" </dev/null || die "$AGENT_USER の権で元の .pem の置き場を書けぬゆえ消せぬ: $f"
    as_user test -r "$f" </dev/null || die "$AGENT_USER の権で元の .pem を読めぬ: $f"
    source_parses "$f" || die "秘密鍵として読めぬ(openssl pkey が不合格。パスフレーズ付き・別の形式の疑い): $f"
}

# 陣の中の正本は、陣の利用者の権で読んで写しを取る。
# (root で読むと、正本が symlink にすり替わっていた時に root しか読めぬ物を写してしまう)
snapshot_source() {
    local src="$1" dst="$2"
    [ -f "$src" ] && [ ! -L "$src" ] || die "正本が普通のファイルでない: $src"
    [ "$(realpath -e -- "$src")" = "$src" ] || die "正本の路に symlink がある: $src"
    read_as_user "$src" >"$dst" || die "正本を読めぬ: $src"
    [ -s "$dst" ] || die "正本が空: $src"
    chmod 0644 "$dst"
}

# 正本の写しと設定の下書きを TMP に作る。据え付けと --check の両方が使う
prepare_drafts() {
    local spec name src out why tree

    mkdir -p -- "$R/run"
    TMP="$(mktemp -d "$R/run/shogun-reviewer-setup.XXXXXX")"
    chmod 0755 "$TMP"

    for spec in "${LIB_FILES[@]}"; do
        IFS='|' read -r name _ src <<<"$spec"
        snapshot_source "$REPO/$src" "$TMP/$name"
        why="$(as_user python3 -I -c "$SOURCE_PY" "$TMP/$name" "$name" </dev/null 2>&1)" \
            || die "正本 $src が使えぬ: ${why##*$'\n'}"
    done

    # 登録簿の正本と、それを写しに置く鍵の境界の script(と、それが読む発行の script)。
    # 呼ぶ時はこの写しの木で走らせる(y を待つ間に正本が替わっても、見せた物だけが走る)
    tree="$TMP/boundary"
    mkdir -p -- "$tree/scripts/factory" "$tree/config"
    chmod 0755 "$tree" "$tree/scripts" "$tree/scripts/factory" "$tree/config"
    BOUNDARY_COPY="$tree/scripts/factory/setup-key-boundary.sh"
    REG_COPY="$tree/config/projects.yaml"
    snapshot_source "$REPO/scripts/factory/setup-key-boundary.sh" "$BOUNDARY_COPY"
    snapshot_source "$REPO/scripts/factory/issue-token" "$tree/scripts/factory/issue-token"
    snapshot_source "$REPO/config/projects.yaml" "$REG_COPY"
    why="$(as_user python3 -I -c "$REGISTRY_PY" "$REG_COPY" "$PROJECT" </dev/null 2>&1)" \
        || die "登録簿の正本 config/projects.yaml が審に使えぬ: ${why##*$'\n'}。直してから打て"

    out="$(as_user python3 -I -c "$SETTINGS_PY" "$REPO/config/settings.yaml" </dev/null 2>&1)" \
        || die "config/settings.yaml: ${out##*$'\n'}"
    read -r MODEL EFFORT <<<"$out"

    local host
    host="$(uname -n)"
    [[ "$host" =~ ^[A-Za-z0-9._-]+$ ]] || die "host の名の字が不正"
    LEAK_IDENTITIES="$AGENT_USER,$host"

    gh_conf_content >"$TMP/review-gh.conf"
    run_conf_content >"$TMP/review-run.conf"
    chmod 0644 "$TMP/review-gh.conf" "$TMP/review-run.conf"

    sudoers_content >"$TMP/shogun-factory-review.sudoers"
    chmod 0440 "$TMP/shogun-factory-review.sudoers"
}

# 鍵の境界(書き手の側)が据わっていること
require_boundary() {
    user_exists "$WUSER" || die "利用者 $WUSER が無い。先に鍵の境界を据えよ(docs/factory/setup-key-boundary.md)"
    [ -d "$LIB_DIR" ] && [ -f "$REG" ] && [ ! -L "$REG" ] \
        || die "鍵の境界が据わっておらぬ: $REG。先に据えよ(docs/factory/setup-key-boundary.md)"
}

check_words_source() {
    local why
    [ -f "$WORDS_SRC" ] || die "内部語の一覧が無い: $WORDS_SRC(殿が手で置く物)"
    as_user test -r "$WORDS_SRC" </dev/null || die "$AGENT_USER の権で内部語の一覧を読めぬ: $WORDS_SRC"
    why="$(as_user python3 -I -c "$WORDS_PY" "$TMP/review_leak_gate.py" "$WORDS_SRC" "$LEAK_IDENTITIES" </dev/null 2>&1)" \
        || die "内部語の一覧が使えぬ: ${why##*$'\n'}"
}

preflight() {
    local u home shell why

    for u in "$RUSER" "$KUSER"; do
        if user_exists "$u"; then
            home="$(user_home_of "$u")"
            shell="$(user_shell_of "$u")"
            [ "$home" = "$R/home/$u" ] || die "利用者 $u が既にあるが home が違う: $home"
            case "$shell" in
                */nologin | */false) ;;
                *) die "利用者 $u が既にあるが shell がログインできる形: $shell" ;;
            esac
        fi
    done
    why="$(group_overlap)" || die "群が重なっている: $why。直してから打て"

    require_boundary

    if [ -e "$KEY_SOURCE" ] || [ -L "$KEY_SOURCE" ]; then
        check_key_source "$KEY_SOURCE"
        KEY_MODE=install
    elif [ -f "$KEY" ] && [ ! -L "$KEY" ] && key_parses "$KEY"; then
        KEY_MODE=keep
    else
        die "元の .pem が無く、据え付け済みの鍵も無い: $KEY_SOURCE"
    fi

    prepare_drafts
    check_words_source
    cmp -s -- "$REG_COPY" "$REG" || REG_DIFFERS=1

    visudo -c -f "$TMP/shogun-factory-review.sudoers" </dev/null \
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

sha_of() { sha256sum <"$1" | cut -d' ' -f1; }

# $1(--version の返り)が固定の版か
version_is_pinned() { [[ "$1" == "$CLAUDE_VERSION "* || "$1" == "$CLAUDE_VERSION" ]]; }

claude_is_pinned() {
    local v
    [ -x "$CLAUDE_BIN" ] || return 1
    v="$(in_review_env "$CLAUDE_BIN" --version </dev/null 2>/dev/null)" || return 1
    version_is_pinned "$v"
}

show_plan() {
    local spec name mode src u
    say ""
    say "== これから行うこと(陣の利用者: $AGENT_USER)=="
    if [ "$REG_DIFFERS" -eq 1 ]; then
        say "0. 登録簿の写しが正本 config/projects.yaml と違う。始めに今の鍵の境界の script で置き直す:"
        say "     setup-key-boundary.sh --add-project $PROJECT(その一覧が出て、もう 1 度 y を聞く)"
        say "     呼ぶ script の sha256: $(sha_of "$BOUNDARY_COPY")"
        say "     正本の登録簿の sha256: $(sha_of "$REG_COPY")"
        show_diff "$REG" "$REG_COPY"
    else
        say "0. 登録簿の写し $REG は正本 config/projects.yaml と同じ(鍵の境界の script は呼ばぬ)"
    fi
    say "1. ログインできぬ専用の利用者 2 つ(審 $RUSER・鍵持ち $KUSER)。home は 0700・パスワードは錠"
    for u in "$RUSER" "$KUSER"; do
        if user_exists "$u"; then say "     $u は在る"; else say "     $u を作る"; fi
    done
    if [ "$KEY_MODE" = install ]; then
        say "2. 審の App の鍵を $KEY (0600 $KUSER)へ写し、元の 1 ファイルを消す"
        say "     元: $KEY_SOURCE"
        [ -e "$KEY" ] && say "     ※ 据え付け済みの鍵は、この鍵に差し替わる"
        if source_on_windows; then
            say "     元は /mnt の下(Windows の NTFS): rm で消す。確実な消去ではないゆえ、ごみ箱と同期の写しは Windows の側で消せ"
        else
            say "     消し方: shred -u(無ければ rm)"
        fi
    else
        say "2. ※ 元の .pem は無い: $KEY_SOURCE"
        say "     据え付け済みの鍵 $KEY をそのまま使う(鍵は替わらぬ・何も消さぬ)"
    fi
    say "3. 審の道具と手順を root 持ちで置く: $LIB_DIR"
    for spec in "${LIB_FILES[@]}"; do
        IFS='|' read -r name mode src <<<"$spec"
        say "   - $name ($mode)  正本 $src  sha256: $(sha_of "$TMP/$name")"
        show_diff "$LIB_DIR/$name" "$TMP/$name"
    done
    say "4. 設定を root 持ち 0644 で置く(在る物は下の内容に置き換わる)"
    say "   - $GH_CONF"
    show_diff "$GH_CONF" "$TMP/review-gh.conf"
    sed 's/^/     | /' "$TMP/review-gh.conf"
    say "   - $RUN_CONF(MODEL と EFFORT は config/settings.yaml の軍師の値: $MODEL / $EFFORT)"
    show_diff "$RUN_CONF" "$TMP/review-run.conf"
    sed 's/^/     | /' "$TMP/review-run.conf"
    say "5. 内部語の一覧の写しを置く: $WORDS (0640 root:$KUSER)"
    say "     元: $WORDS_SRC(中身は表示せぬ)"
    if [ ! -e "$WORDS" ]; then
        say "     (新しく置く)"
    elif read_as_user "$WORDS_SRC" | cmp -s - "$WORDS"; then
        say "     (据え付け済みと同じ)"
    else
        say "     (据え付け済みと違う。置き換わる)"
    fi
    say "6. 審の home の中の置き場(work・tmp・state)と、審の Claude Code $CLAUDE_VERSION"
    if claude_is_pinned; then
        say "     $CLAUDE_BIN は版 $CLAUDE_VERSION が入っている(入れ直さぬ)"
    else
        say "     $RUSER の身元で npm から入れる: $NPM_PACKAGE@$CLAUDE_VERSION(取り元 $NPM_REGISTRY)"
    fi
    say "7. sudoers を置く(下書きは visudo -cf の検査に通った): $SUDOERS (0440 root)"
    sed 's/^/     | /' "$TMP/shogun-factory-review.sudoers"
    say "8. 合否を自分で確かめる(読みだけの token を製品ごとに 1 度発行し、表示せず捨てて失効させる)"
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

# ---------------------------------------------------------------- 据え付け

# 登録簿の写しは鍵の境界の script だけが書く。審の側を据える前(sudoers の審の行が
# 無いうち)に呼ぶ。その script の出力と y の問いは、そのまま打った人に見せる
apply_registry() {
    [ "$REG_DIFFERS" -eq 1 ] || return 0
    STEP="0 登録簿の写し"
    say "== 鍵の境界の script を呼ぶ: setup-key-boundary.sh --add-project $PROJECT(以下はその出力)=="
    bash "$BOUNDARY_COPY" --add-project "$PROJECT" \
        || die "setup-key-boundary.sh --add-project $PROJECT が止まった(上の出力)。審の側はまだ何も据えておらぬ"
    cmp -s -- "$REG_COPY" "$REG" || die "登録簿の写しが正本の内容になっておらぬ: $REG"
    say "== 鍵の境界の script から戻った =="
    say "OK 0 $REG"
}

apply_users() {
    local u
    STEP="1 利用者"
    for u in "$RUSER" "$KUSER"; do
        if ! user_exists "$u"; then
            useradd --system --user-group --create-home --home-dir "$R/home/$u" \
                --shell /usr/sbin/nologin "$u" </dev/null
        fi
        [ -d "$R/home/$u" ] && [ ! -L "$R/home/$u" ] || die "$u の home が無い: $R/home/$u"
        chown "$u:$u" "$R/home/$u"
        chmod 0700 "$R/home/$u"
        passwd -l "$u" </dev/null >/dev/null
    done
    say "OK 1 利用者 $RUSER・$KUSER"
}

# 元の 1 ファイルだけを、陣の利用者の権で消す(root の権で他を壊さぬ)
remove_source() {
    local ino rc=0
    if source_on_windows; then
        # NTFS の上の shred -u(uutils)は、改名した後に panic して残りを置いて行く
        as_user rm -f -- "$KEY_SOURCE" </dev/null \
            || die "元の .pem を rm で消せなかった。Windows の側で消せ: $KEY_SOURCE(消した後、同じ行を打ち直せ)"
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
    [ ! -e "$KEY_SOURCE" ] || die "元の .pem がまだ在る: $KEY_SOURCE(Windows の側か手で消してから、同じ行を打ち直せ)"
}

# shred は消す前に名を 0 の並びへ変えて行くので、元の名が無くても実体が残りうる。
# 改名では番号(inode)が変わらぬゆえ、それで元の置き場を探す。見つけた物は消さぬ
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
        fi
        printf 'この script は残りを消さぬ。確かめて消すかを決めてから、同じ行を打ち直せ。\n'
    } >&2
}

apply_key() {
    STEP="2 鍵"
    [ ! -L "$KEY_DIR" ] && [ ! -L "$KEY" ] || die "鍵の置き場に symlink がある: $KEY"
    install -d -m 0700 -o "$KUSER" -g "$KUSER" "$KEY_DIR"
    [ ! -L "$KSTATE" ] || die "symlink がある: $KSTATE"
    install -d -m 0700 -o "$KUSER" -g "$KUSER" "$KSTATE"
    if [ "$KEY_MODE" = install ]; then
        check_key_source "$KEY_SOURCE" # y を待つ間に替わっていないか、もう一度
        # 持ち主と権限の揃った空のファイルを先に置き、陣の利用者の権で読んだ流れを受ける
        install -m 0600 -o "$KUSER" -g "$KUSER" /dev/null "$KEY"
        read_as_user "$KEY_SOURCE" >"$KEY" || die "$AGENT_USER の権で元の .pem を読めなかった。元は消さぬ"
        read_as_user "$KEY_SOURCE" | cmp -s - "$KEY" || die "写した鍵が元と一致せぬ。元は消さぬ"
        key_parses "$KEY" || die "写した鍵が読めぬ。元は消さぬ"
        STEP="2 元の .pem を消す"
        remove_source
        say "OK 2 鍵を写し、元を消した"
    else
        chown "$KUSER:$KUSER" "$KEY"
        chmod 0600 "$KEY"
        say "OK 2 据え付け済みの鍵を使う(替えておらぬ)"
    fi
}

apply_files() {
    local spec name mode
    STEP="3 審の道具と手順"
    install -d -m 0755 -o root -g root "$LIB_DIR"
    for spec in "${LIB_FILES[@]}"; do
        IFS='|' read -r name mode _ <<<"$spec"
        install -m "$mode" -o root -g root "$TMP/$name" "$LIB_DIR/$name"
    done
    say "OK 3 $LIB_DIR"

    STEP="4 設定"
    install -d -m 0755 -o root -g root "$ETC_DIR"
    install -m 0644 -o root -g root "$TMP/review-gh.conf" "$GH_CONF"
    install -m 0644 -o root -g root "$TMP/review-run.conf" "$RUN_CONF"
    say "OK 4 $GH_CONF・$RUN_CONF"

    STEP="5 内部語の一覧の写し"
    [ ! -L "$WORDS" ] || die "symlink がある: $WORDS"
    install -m 0640 -o root -g "$KUSER" /dev/null "$WORDS"
    read_as_user "$WORDS_SRC" >"$WORDS" || die "内部語の一覧を写せなかった"
    read_as_user "$WORDS_SRC" | cmp -s - "$WORDS" || die "内部語の一覧の写しが元と一致せぬ"
    say "OK 5 $WORDS"
}

# 審の home の中は、審の身元で作る(root の権で、審の持ち物の中の symlink を辿らぬ)
apply_reviewer_home() {
    local d
    STEP="6 審の home の中"
    for d in .local work tmp state; do
        [ ! -L "$RHOME/$d" ] || die "symlink がある: $RHOME/$d"
        as_reviewer install -d -m 0700 -- "$RHOME/$d" </dev/null || die "作れぬ: $RHOME/$d"
    done
    if claude_is_pinned; then
        say "OK 6 審の Claude Code $CLAUDE_VERSION は入っている"
        return 0
    fi
    STEP="6 審の Claude Code"
    in_review_env npm install --global --prefix "$RHOME/.local" --registry="$NPM_REGISTRY" \
        --no-audit --no-fund "$NPM_PACKAGE@$CLAUDE_VERSION" </dev/null \
        || die "審の Claude Code を npm で入れられなかった(上の npm の行。直して同じ行を打ち直せ)"
    claude_is_pinned || die "入れた後の $CLAUDE_BIN --version が $CLAUDE_VERSION でない"
    say "OK 6 審の Claude Code $CLAUDE_VERSION を入れた"
}

undo_sudoers() {
    local had_prev="$1" why="$2"
    if [ "$had_prev" -eq 1 ]; then
        if install -m 0440 -o root -g root "$TMP/sudoers.prev" "$SUDOERS"; then
            die "$why。sudoers は前の内容へ戻した"
        fi
        KEEP_PREV=1
        {
            printf '%s: 手で戻す(写しは /run の下ゆえ、再起動の前に。打ち直しより先に):\n' "$NAME"
            printf '    sudo install -m 0440 -o root -g root %s %s && sudo visudo -c\n' \
                "$TMP/sudoers.prev" "$SUDOERS"
        } >&2
        die "$why。sudoers を前の内容へ戻せなかった(上の行で手で戻せ)"
    fi
    rm -f -- "$SUDOERS" || die "$why。今置いた sudoers を取り除けなかった。手で消せ: $SUDOERS"
    die "$why。今置いた sudoers は取り除いた"
}

apply_sudoers() {
    local had_prev=0
    STEP="7 sudoers"
    [ -d "$SUDOERS_DIR" ] || die "$SUDOERS_DIR が無い"
    visudo -c -f "$TMP/shogun-factory-review.sudoers" </dev/null >/dev/null \
        || die "sudoers の下書きが visudo -cf の検査に通らぬ。置かぬ"
    if [ -e "$SUDOERS" ]; then
        cat -- "$SUDOERS" >"$TMP/sudoers.prev"
        had_prev=1
    fi
    install -m 0440 -o root -g root "$TMP/shogun-factory-review.sudoers" "$SUDOERS" \
        || undo_sudoers "$had_prev" "sudoers を置けなかった"
    visudo -c </dev/null || undo_sudoers "$had_prev" "全体の visudo -c が通らぬ"
    say "OK 7 $SUDOERS"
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
    if [ "$got" = "$want" ] && [ ! -L "$path" ]; then
        pass "持ち主と権限 $want  $path"
    else
        ng "持ち主と権限: 期待 $want / 実 $got  $path"
    fi
}

# $1 の利用者がその路に test の検査(-r/-w/-x)を通せぬこと。1(偽)以外は不合格
expect_cannot() {
    local user="$1" flag="$2" path="$3" rc=0
    if [ ! -e "$path" ]; then
        ng "$user test $flag: 対象が無い  $path"
        return 0
    fi
    runuser -u "$user" -- test "$flag" "$path" </dev/null || rc=$?
    case "$rc" in
        1) pass "$user は test $flag が偽  $path" ;;
        0) ng "$user が test $flag を通る(境界が破れている)  $path" ;;
        *) ng "$user test $flag の確かめ自体が失敗(exit=$rc)  $path" ;;
    esac
}

# 路の上の dir が全て root 持ちで、陣の利用者・審・鍵持ちが書けぬこと
expect_safe_ancestors() {
    local d owner u bad=""
    d="$(dirname -- "$1")"
    while [ "$d" != / ] && [ "$d" != "$R" ]; do
        owner="$(stat -c '%U' -- "$d" 2>/dev/null)" || owner="(無い)"
        [ "$owner" = root ] || bad="$bad $d(持ち主 $owner)"
        for u in "$AGENT_USER" "$RUSER" "$KUSER"; do
            if runuser -u "$u" -- test -w "$d" </dev/null; then
                bad="$bad $d($u が書ける)"
            fi
        done
        d="$(dirname -- "$d")"
    done
    if [ -z "$bad" ]; then
        pass "道すがらは全て root 持ちで、誰も書けぬ  $1"
    else
        ng "道すがらに緩い所がある  $1:$bad"
    fi
}

# パスワードなしで(認証の記録も使わず)sudo を呼ぶ。$1 の身元で、標準入力は $2 の字。
# 結果は SUDO_RC・SUDO_OUT(標準出力)・SUDO_ERR(標準エラーの 1 行目)
probe_sudo() {
    local user="$1" input="$2" errfile="$TMP/probe.err"
    shift 2
    SUDO_RC=0
    SUDO_OUT="$(runuser -u "$user" -- sudo -k -n "$@" <<<"$input" 2>"$errfile")" || SUDO_RC=$?
    SUDO_ERR="$(head -n 1 -- "$errfile")"
    rm -f -- "$errfile"
}

# 拒まれること: 失敗し、呼んだ先の出力が無く、理由が sudo の物であること
expect_sudo_refused() {
    local label="$1" user="$2"
    shift 2
    probe_sudo "$user" '{}' "$@"
    if [ "$SUDO_RC" -ne 0 ] && [ -z "$SUDO_OUT" ] && [[ "$SUDO_ERR" =~ ^sudo(-rs)?: ]]; then
        pass "拒まれる: $label"
    elif [ "$SUDO_RC" -eq 0 ] || [ -n "$SUDO_OUT" ]; then
        ng "パスワードなしで通ってしまう: $label(exit=$SUDO_RC)"
    else
        ng "拒まれたか読めぬ: $label(exit=$SUDO_RC): $SUDO_ERR"
    fi
}

expect_ls_refused() {
    local path="$1"
    if [ ! -d "$path" ]; then
        ng "ls の対象が無い: $path"
    elif as_user ls -- "$path" </dev/null >/dev/null 2>&1; then
        ng "$AGENT_USER が ls できる(境界が破れている)  $path"
    else
        pass "拒まれる: $AGENT_USER の ls $path"
    fi
}

check_users() {
    local u status why
    for u in "$RUSER" "$KUSER"; do
        if ! user_exists "$u"; then
            ng "利用者 $u が無い"
            continue
        fi
        pass "利用者 $u が在る"
        case "$(user_shell_of "$u")" in
            */nologin) pass "$u の shell は nologin" ;;
            *) ng "$u の shell が nologin でない: $(user_shell_of "$u")" ;;
        esac
        status="$(passwd -S "$u" </dev/null 2>/dev/null)" || status=""
        case "$status" in
            "$u L "* | "$u LK "*) pass "$u のパスワードは錠" ;;
            *) ng "$u のパスワードが錠でないか、読めぬ" ;;
        esac
        expect_stat "$R/home/$u" "700 $u:$u"
    done
    if ! user_exists "$WUSER"; then
        ng "利用者 $WUSER が無い(鍵の境界が据わっておらぬ)"
    elif why="$(group_overlap)"; then
        pass "審・鍵持ちの群は、$AGENT_USER・$WUSER・互いと重ならぬ"
    else
        ng "群が重なっている: $why"
    fi
}

check_key() {
    expect_stat "$KEY_DIR" "700 $KUSER:$KUSER"
    expect_stat "$KEY" "600 $KUSER:$KUSER"
    if [ -f "$KEY" ] && key_parses "$KEY"; then
        pass "鍵として読める(openssl pkey -noout)"
    else
        ng "鍵として読めぬ(openssl pkey -noout)"
    fi
    if as_keyholder test -r "$KEY" </dev/null; then
        pass "$KUSER は鍵を読める"
    else
        ng "$KUSER が鍵を読めぬ"
    fi
    expect_cannot "$AGENT_USER" -r "$KEY"
    expect_cannot "$AGENT_USER" -w "$KEY"
    expect_cannot "$RUSER" -r "$KEY"
}

check_root_files() {
    local spec name mode src path u
    expect_stat "$LIB_DIR" "755 root:root"
    expect_stat "$ETC_DIR" "755 root:root"
    for spec in "${LIB_FILES[@]}"; do
        IFS='|' read -r name mode src <<<"$spec"
        path="$LIB_DIR/$name"
        expect_stat "$path" "${mode#0} root:root"
        if [ -f "$path" ] && cmp -s -- "$path" "$TMP/$name"; then
            pass "正本と sha256 が同じ  $name"
        else
            ng "正本と違うか無い: $path(正本 $src)"
        fi
    done
    expect_stat "$GH_CONF" "644 root:root"
    expect_stat "$RUN_CONF" "644 root:root"
    expect_stat "$REG" "644 root:root"
    if [ -f "$REG" ] && cmp -s -- "$REG" "$REG_COPY"; then
        pass "登録簿の写しは正本 config/projects.yaml と同じ"
    else
        ng "登録簿の写しが正本 config/projects.yaml と違う(据え付けの行を打ち直せば置き直す): $REG"
    fi
    if [ -f "$GH_CONF" ] && cmp -s -- "$GH_CONF" "$TMP/review-gh.conf"; then
        pass "review-gh.conf の中身が定めの字と一致"
    else
        ng "review-gh.conf が無いか、定めの字と違う: $GH_CONF"
    fi
    if [ -f "$RUN_CONF" ] && cmp -s -- "$RUN_CONF" "$TMP/review-run.conf"; then
        pass "review-run.conf の中身が定めの字と一致(MODEL $MODEL・EFFORT $EFFORT)"
    else
        ng "review-run.conf が無いか、定めの字(MODEL $MODEL・EFFORT $EFFORT)と違う: $RUN_CONF"
    fi
    for path in "$LIB_DIR/review-gh" "$LIB_DIR/review-run" "$GH_CONF" "$WORDS" "$SUDOERS"; do
        for u in "$AGENT_USER" "$RUSER" "$KUSER"; do
            expect_cannot "$u" -w "$path"
        done
    done
    for path in "$LIB_DIR/review-gh" "$GH_CONF" "$SUDOERS"; do
        expect_safe_ancestors "$path"
    done
    for spec in "${LIB_FILES[@]}"; do
        name="${spec%%|*}"
        [ "$name" = review-gh ] || expect_cannot "$AGENT_USER" -w "$LIB_DIR/$name"
    done
}

check_words() {
    local why
    expect_stat "$WORDS" "640 root:$KUSER"
    expect_cannot "$AGENT_USER" -r "$WORDS"
    expect_cannot "$RUSER" -r "$WORDS"
    if why="$(as_keyholder python3 -I -c "$WORDS_PY" "$LIB_DIR/review_leak_gate.py" "$WORDS" "$LEAK_IDENTITIES" </dev/null 2>&1)"; then
        pass "$KUSER は内部語の一覧を規則として読める"
    else
        ng "$KUSER が内部語の一覧を規則として読めぬ: ${why##*$'\n'}"
    fi
    if [ -f "$WORDS" ] && read_as_user "$WORDS_SRC" 2>/dev/null | cmp -s - "$WORDS"; then
        pass "内部語の一覧の写しは元と同じ"
    else
        ng "内部語の一覧の写しが元と違う(元を直した後は据え付けの行を打ち直せ)"
    fi
}

check_sudo() {
    local msg
    expect_stat "$SUDOERS" "440 root:root"
    if [ -f "$SUDOERS" ] && cmp -s -- "$SUDOERS" "$TMP/shogun-factory-review.sudoers"; then
        pass "sudoers の中身が定めの字と一致"
    else
        ng "sudoers が無いか、定めの字と違う"
    fi
    if msg="$(visudo -c </dev/null 2>&1)"; then
        pass "visudo -c(全体)"
    else
        ng "visudo -c(全体)が通らぬ: ${msg##*$'\n'}"
    fi

    expect_sudo_refused "$AGENT_USER から $KUSER の review-gh" "$AGENT_USER" -u "$KUSER" "$REAL_GH"
    expect_sudo_refused "引数つきの review-run" "$AGENT_USER" -u "$RUSER" "$REAL_RUN" x
    expect_sudo_refused "$AGENT_USER から $RUSER の id" "$AGENT_USER" -u "$RUSER" /usr/bin/id
    expect_sudo_refused "引数つきの review-gh($RUSER から)" "$RUSER" -u "$KUSER" "$REAL_GH" x
    expect_sudo_refused "$RUSER から $KUSER の id" "$RUSER" -u "$KUSER" /usr/bin/id
    expect_ls_refused "$RHOME"
    expect_ls_refused "$KHOME"

    # 開いておるべき 2 つの道。形の誤りの頼みを渡すゆえ、GitHub にも claude にも届かぬ
    probe_sudo "$AGENT_USER" '{}' -u "$RUSER" "$REAL_RUN"
    if [ "$SUDO_RC" -eq 2 ] && printf '%s\n' "$SUDO_OUT" \
        | python3 -I -c "$REPLY_PY" 'type="review_result"' 'outcome="bad_request"'; then
        pass "通る: $AGENT_USER → $RUSER の review-run(形の誤りの頼みに bad_request)"
    else
        ng "$AGENT_USER → $RUSER の review-run が期待の返りでない(exit=$SUDO_RC): $SUDO_ERR"
    fi
    # 照らし(ci-attest)の型を持つ review-run が据わっておること。欄の足りぬ頼みゆえ、
    # 回数にも review-gh にも GitHub にも届かぬ
    probe_sudo "$AGENT_USER" '{"mode":"attest"}' -u "$RUSER" "$REAL_RUN"
    if [ "$SUDO_RC" -eq 2 ] && printf '%s\n' "$SUDO_OUT" \
        | python3 -I -c "$REPLY_PY" 'type="attest_result"' 'outcome="bad_request"'; then
        pass "通る: $AGENT_USER → $RUSER の review-run(照らしの形の誤りの頼みに attest_result の bad_request)"
    else
        ng "$AGENT_USER → $RUSER の review-run が照らしの頼みに期待の返りでない(exit=$SUDO_RC): $SUDO_ERR"
    fi
    probe_sudo "$RUSER" '{"op":"begin"}' -u "$KUSER" "$REAL_GH"
    if [ "$SUDO_RC" -eq 2 ] && printf '%s\n' "$SUDO_OUT" \
        | python3 -I -c "$REPLY_PY" 'ok=false' 'error="bad_request"'; then
        pass "通る: $RUSER → $KUSER の review-gh(形の誤りの begin に bad_request)"
    else
        ng "$RUSER → $KUSER の review-gh が期待の返りでない(exit=$SUDO_RC): $SUDO_ERR"
    fi
}

# 審が使える製品を 1 つずつ照らす。発行は、審の App の導入先にその repo が無ければ通らぬ
check_issue() {
    local ids id
    if ! ids="$(as_user python3 -I -c "$PRODUCTS_PY" "$REG" "$PROJECT" </dev/null 2>&1)"; then
        ng "登録簿の写しが審に使えぬ: ${ids##*$'\n'}"
        return 0
    fi
    while IFS= read -r id; do
        check_issue_for "$id"
    done <<<"$ids"
}

check_issue_for() {
    local id="$1" repo msg
    if ! repo="$(as_user python3 -I -c "$REGISTRY_PY" "$REG" "$id" </dev/null 2>&1)"; then
        ng "登録簿の写しが審に使えぬ: ${repo##*$'\n'}"
        return 0
    fi
    pass "登録簿の写しの $id は審に使える形"
    if msg="$(as_keyholder env -i PATH=/usr/bin:/bin LANG=C.UTF-8 \
        python3 -I -c "$MINT_PY" "$KEY" "$APP_ID" "$INSTALLATION_ID" "$MINT_API" "$repo" </dev/null 2>&1)"; then
        pass "読みだけの発行(pull_requests: read)が通る: $id(token は表示せず捨て、失効させた)"
    else
        ng "読みだけの発行が通らぬ: $id: ${msg##*$'\n'}"
    fi
}

check_claude() {
    local v
    if [ ! -x "$CLAUDE_BIN" ]; then
        ng "審の claude が無い: $CLAUDE_BIN"
    elif ! v="$(in_review_env "$CLAUDE_BIN" --version </dev/null 2>/dev/null)" || [ -z "$v" ]; then
        ng "審の claude の --version が返らぬ: $CLAUDE_BIN"
    elif version_is_pinned "$v"; then
        pass "審の claude の版が固定の版 $CLAUDE_VERSION と一致: ${v%%$'\n'*}"
    else
        ng "審の claude の版が固定の版と違う: 今 ${v%%$'\n'*}・固定 $CLAUDE_VERSION(据え付けの行を打ち直せば固定の版へ戻る)"
    fi
}

# 合否の行を並べる。RESULT の行は finish が最後に出す。TMP と下書きが要る
run_check() {
    local d
    NG=0
    say ""
    say "== 合否の確かめ(陣の利用者: $AGENT_USER・何も変えぬ)=="
    # 確かめの手そのものが動くこと(動かねば「読めぬ」が偽の合格になる)
    if as_user true </dev/null; then
        pass "runuser -u $AGENT_USER が動く"
    else
        ng "runuser -u $AGENT_USER が動かぬ"
    fi
    check_users
    check_key
    for d in "$KSTATE:$KUSER" "$RHOME/work:$RUSER" "$RHOME/tmp:$RUSER" "$RHOME/state:$RUSER"; do
        expect_stat "${d%:*}" "700 ${d##*:}:${d##*:}"
    done
    check_root_files
    check_words
    check_sudo
    check_issue
    check_claude
}

# 最後の行は必ず RESULT の行
finish() {
    say ""
    if [ "$NG" -eq 0 ]; then
        say "RESULT: PASS"
        return 0
    fi
    say "RESULT: FAIL($NG 件。上の FAIL の行を見よ)"
    return 1
}

next_steps() {
    say ""
    if [ "$NG" -eq 0 ]; then
        say "次の手(L3): 審の Claude Code にログインする(cd / を落とすな):"
        say "  cd / && sudo -u $RUSER -H env DISABLE_AUTOUPDATER=1 $REAL_CLAUDE"
        say "  中で /login → 済んだら /exit。その後 sudo -k を打つ(認証の記録を捨てる)。"
    else
        say "FAIL がある。直して同じ行を打ち直せ。終わったら sudo -k を打つ。"
    fi
    if [ "$KEY_MODE" = install ] && source_on_windows; then
        say "注意: 元の .pem は /mnt の下に在った。消去は確実でない。ごみ箱・ダウンロードの履歴・同期の写しを"
        say "      Windows の側で消せ。写しが残った疑いがあれば、GitHub で審の App の鍵を作り直せ。"
    fi
}

# ---------------------------------------------------------------- 外す

preflight_uninstall() {
    local u home
    for u in "$RUSER" "$KUSER"; do
        user_exists "$u" || continue
        home="$(user_home_of "$u")"
        [ "$home" = "$R/home/$u" ] || die "利用者 $u の home が違う: $home。この script は消さぬ"
    done
}

# 外す物(sudoers を除く)。登録簿の写し・issue-token・2 つの置き場の dir は書き手の境界の物ゆえ残す
uninstall_files() {
    local spec
    for spec in "${LIB_FILES[@]}"; do
        printf '%s\n' "$LIB_DIR/${spec%%|*}"
    done
    printf '%s\n' "$GH_CONF" "$RUN_CONF" "$WORDS"
}

run_uninstall() {
    local f u
    preflight_uninstall
    say ""
    say "== これから外すこと(順のとおり)=="
    say "1. sudoers を消す(陣から審を起こせなくなる): $SUDOERS"
    say "2. root 持ちの写しと設定と一覧を消す:"
    uninstall_files | sed 's/^/     /'
    say "3. 利用者 2 つと home を消す(審の App の鍵・審のログイン・回数の記録も消える): $RUSER・$KUSER"
    say "残す物: 書き手の境界($WUSER・issue-token・$REG・/etc/sudoers.d/shogun-factory)"
    say ""
    confirm
    APPLYING=1

    STEP="1 sudoers"
    rm -f -- "$SUDOERS"
    [ ! -e "$SUDOERS" ] || die "sudoers を消せぬ: $SUDOERS"
    visudo -c </dev/null || die "sudoers を消した後の全体の visudo -c が通らぬ。確かめよ"
    say "OK 1 sudoers を消した"

    STEP="2 root 持ちの写し"
    while read -r f; do
        rm -f -- "$f"
    done < <(uninstall_files)
    say "OK 2 root 持ちの写しを消した"

    STEP="3 利用者"
    for u in "$RUSER" "$KUSER"; do
        if user_exists "$u"; then
            userdel --remove "$u" </dev/null \
                || die "利用者 $u を消せぬ(その利用者の process が残っておる疑い。終わってから同じ行を打ち直せ)"
        fi
        ! user_exists "$u" || die "利用者 $u がまだ在る"
        [ ! -e "$R/home/$u" ] || die "home が残っている: $R/home/$u。中を見てから手で消せ"
    done
    say "OK 3 利用者 2 つと home を消した"
    FINISHED=1
    say ""
    say "外した。GitHub の側(審の App の Suspend・ルールセットの出し手)は docs/factory/setup-reviewer.md の戻し方を見よ。"
    say "終わったら sudo -k を打つ。"
    say "RESULT: UNINSTALLED"
}

# ---------------------------------------------------------------- main

main() {
    [ "$#" -eq 1 ] || usage
    local mode="$1"
    case "$mode" in
        --check | --uninstall) ;;
        -*) usage ;;
        "") usage ;;
    esac

    trap on_exit EXIT
    init_env
    local invoked_from="$PWD"
    cd / # 別の利用者は呼んだ場所に入れぬ

    if [ "$mode" = --uninstall ]; then
        run_uninstall
        exit 0
    fi

    if [ "$mode" = --check ]; then
        prepare_drafts
        run_check
        finish || exit 1
        exit 0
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
    apply_registry
    apply_users
    apply_key
    apply_files
    apply_reviewer_home
    apply_sudoers
    FINISHED=1

    run_check
    next_steps
    finish || exit 1
    exit 0
}

# 全体を読み込んでから走る(走っている最中のファイルの書き換えに引きずられぬ)
# shellcheck disable=SC2317
{ main "$@"; exit; }
