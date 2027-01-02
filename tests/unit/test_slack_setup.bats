#!/usr/bin/env bats
# test_slack_setup.bats — scripts/slack_setup.sh と scripts/slack_setup_api.py の試験 (cmd_556)
#
# 秘匿値の置場は SHOGUN_SECRETS_FILE で偽の file を指す。Slack は試験の中で起こす 127.0.0.1 の偽物だけ
# (SLACK_TEST=1)。script は試験の dir へ写して走らせる。画面(端末)は pty で作る。
# 偽の鍵は、本物と同じ頭の字を file に続けて書かぬよう、変数で組み立てる。失敗の出力に値を print しない。
# Socket Mode の合図は tests/helpers/fake_slack.py(556d)の接続の部分を読み込んで出す。
# 受けの部品(slack-sdk)は .venv-slack に在る物を使う(SLACK_VENV_DIR で別の置き場を指せる)。無ければ落ちる。

setup() {
    PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    T="$BATS_TEST_TMPDIR"
    REPO="$T/repo"
    CONF="$T/conf"
    SECRETS="$CONF/secrets.env"
    SCRIPT="$REPO/scripts/slack_setup.sh"
    FAKE="$T/fake"
    KEYS="$T/keys" # 打つ字(偽の鍵)の置き場。漏れの走査から外すのはここだけ
    mkdir -p "$REPO/scripts" "$REPO/lib" "$REPO/config" "$CONF" "$FAKE" "$KEYS" "$T/home" "$T/bin" "$T/tmpdir"
    cp "$PROJECT_ROOT/scripts/slack_setup.sh" "$PROJECT_ROOT/scripts/slack_setup_api.py" "$REPO/scripts/"
    cp "$PROJECT_ROOT/lib/ntfy_auth.sh" "$REPO/lib/"
    cp "$PROJECT_ROOT/config/slack-app-manifest.yaml" "$PROJECT_ROOT/config/slack-trial-app-manifest.yaml" "$REPO/config/"

    local fill
    fill="$(printf 'Q%.0s' {1..24})"
    TOKEN_BOT="xox""b-1111-2222-bot$fill"
    TOKEN_APP="xa""pp-1-A111-app$fill"
    TOKEN_USER="xox""p-1111-2222-user$fill"
    OWNER_ID="U0OWNERDUMMY"
    TEAM_ID="T0TEAMDUMMY"
    CHANNEL_ID="D0CHANDUMMY"
    OWNER_NAME="ためし持ち主"
    MAIN_TOPIC="dummy-main-topic-0123456789"

    printf '# memo\nNTFY_TOPIC=%s\nOTHER_TOKEN="dummy-other-token-000"\n' "$MAIN_TOPIC" >"$SECRETS"
    chmod 600 "$SECRETS"
    cp "$SECRETS" "$T/orig"
    SDK_VENV="${SLACK_VENV_DIR:-$PROJECT_ROOT/.venv-slack}"
    [ -d "$SDK_VENV" ] || { echo "受けの部品が無い: $SDK_VENV (bash scripts/slack_env_setup.sh を打つ)"; return 1; }
    ln -s "$(realpath "$SDK_VENV")" "$REPO/.venv-slack"
    write_tty_driver
    write_fake_slack
    scenario '{}'
    start_server
}

start_server() {
    : >"$FAKE/base_url"
    python3 -B "$FAKE/server.py" "$FAKE" "$PROJECT_ROOT/tests/helpers" 3>&- &
    SERVER_PID=$!
    for _ in $(seq 100); do
        [ -s "$FAKE/base_url" ] && break
        sleep 0.05
    done
    [ -s "$FAKE/base_url" ]
    BASE="$(cat "$FAKE/base_url")"
}
# 偽物の覚え(投稿・無効にした鍵)を消して起こし直す
restart_server() {
    kill "$SERVER_PID"
    wait "$SERVER_PID" 2>/dev/null || true
    : >"$FAKE/calls.log"
    start_server
}

teardown() {
    [ -z "${SERVER_PID:-}" ] || kill "$SERVER_PID" 2>/dev/null || true
    chmod -R u+w "$T" 2>/dev/null || true
}

write_tty_driver() {
    cat >"$T/run_on_tty.py" <<'PY'
import fcntl, json, os, pty, select, signal, subprocess, sys, termios, time
# 端末の上で argv を走らせる。手順の file の [待つ字, 打つ字] を順にこなす。
# 打つ字が "@TERM" "@INT" "@HUP" なら、打つ代わりに組の全部へ信号を送る。"@INT+0.05" は 0.05 秒おいて送る。
# 秒の指定が無い信号と Ctrl-C の字は 0.3 秒おく(聞く字が出てから bash が read で待つまでの間に届くと、
# 次の入力まで trap が走らないことがある)。
steps = json.load(open(sys.argv[1]))
master, slave = pty.openpty()
def own_tty():
    # 打つ側が裏で走っていると INT などを無視したまま子へ渡る。元へ戻してから起こす
    for sig in (signal.SIGINT, signal.SIGQUIT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, signal.SIG_DFL)
    os.setsid()
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)
proc = subprocess.Popen(sys.argv[2:], stdin=slave, stdout=slave, stderr=slave, preexec_fn=own_tty)
os.close(slave)
out, seen, deadline = b"", 0, time.time() + 40
while time.time() < deadline:
    if steps:
        want, send = steps[0]
        if want.startswith("@file:"):
            ready = os.path.exists(want[6:])
        else:
            at = out.find(want.encode(), seen)
            ready = at >= 0
            if ready:
                seen = at + len(want.encode())
        if ready:
            steps.pop(0)
            if send.startswith("@"):
                name, _, delay = send[1:].partition("+")
                time.sleep(float(delay or 0.3))
                os.killpg(proc.pid, getattr(signal, "SIG" + name))
            else:
                if send == "\x03":
                    time.sleep(0.3)
                os.write(master, send.encode())
            continue
    if select.select([master], [], [], 0.05)[0]:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        out += chunk
    elif proc.poll() is not None:
        break
sys.stdout.buffer.write(out.replace(b"\r\n", b"\n"))
if steps:
    sys.stdout.write("\n[driver] 打てなかった手順が残った: %d\n" % len(steps))
sys.stdout.flush()
rc = proc.wait(timeout=10)
sys.exit(97 if steps else (128 - rc if rc < 0 else rc))
PY
}

write_fake_slack() {
    cat >"$FAKE/server.py" <<'PY'
import hashlib, json, os, sys, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOME = sys.argv[1]
sys.path.insert(0, sys.argv[2])
from fake_slack import FakeSlack

state = {"posts": [], "revoked": False}
socket_side = FakeSlack(scenario={"server_ping": 1}).start()

def scenario():
    with open(os.path.join(HOME, "scenario.json")) as handle:
        return json.load(handle)

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, body, status=200, head=()):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        for name, value in head:
            self.send_header(name, value)
        self.end_headers()
        try:
            self.wfile.write(data)
        except OSError:
            pass

    def do_POST(self):
        sc = scenario()
        method = self.path.rsplit("/", 1)[-1]
        form = dict(urllib.parse.parse_qsl(self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()))
        token = self.headers.get("Authorization", "")[7:]
        role = {"xoxb": "bot", "xapp": "app", "xoxp": "user"}.get(token.split("-")[0], "none")
        good = sc.get("hashes", {}).get(role) == hashlib.sha256(token.encode()).hexdigest()
        with open(os.path.join(HOME, "calls.log"), "a") as handle:
            handle.write("%s %s %s\n" % (method, role, "ok" if good else "bad"))
        hang = sc.get("hang", {}).get(method + ":" + role)
        if hang:
            open(os.path.join(HOME, "hanging"), "w").close()
            time.sleep(hang)
        if sc.get("cut") == method + ":" + role:  # 返事を途中で切る
            self.send_response(200)
            self.send_header("Content-Length", "64")
            self.end_headers()
            self.wfile.write(b'{"ok": true')
            return
        if not good:
            return self.reply({"ok": False, "error": "invalid_auth"})
        error = sc.get("errors", {}).get(method + ":" + role)
        if error:
            return self.reply({"ok": False, "error": error, "needed": sc.get("needed", "")})
        if role == "user" and state["revoked"]:
            return self.reply({"ok": False, "error": "token_revoked"})
        ids = sc["ids"]
        if method == "auth.test":
            user = sc.get("user_token_of", ids["owner"]) if role == "user" else "U0BOTDUMMY"
            head = ()
            if role == "bot" and sc.get("scopes") is not None:  # null なら頭を付けない
                head = (("X-OAuth-Scopes", sc["scopes"]),)
            return self.reply({"ok": True, "team_id": ids["team"], "user_id": user}, head=head)
        if method == "apps.connections.open" and role == "app":
            if sc.get("socket_url"):
                return self.reply({"ok": True, "url": sc["socket_url"]})
            return self.reply(socket_side._m_apps_connections_open({}))
        if method == "users.list" and role == "bot":
            pages = sc["pages"]
            index = int(form.get("cursor") or 0)
            more = str(index + 1) if index + 1 < len(pages) else ""
            return self.reply({"ok": True, "members": pages[index], "response_metadata": {"next_cursor": more}})
        if method == "conversations.open" and role == "bot" and form.get("users") == ids["owner"]:
            return self.reply({"ok": True, "channel": {"id": ids["channel"]}})
        if method == "conversations.history" and role == "bot" and form.get("channel") == ids["channel"]:
            posts = list(state["posts"])
            if sc.get("hide_posts"):
                posts = []
            return self.reply({"ok": True, "messages": list(reversed(posts)) + sc.get("older", [])})
        if method == "chat.postMessage" and form.get("channel") == ids["channel"]:
            ts = "1800000000.%06d" % (len(state["posts"]) + 1)
            message = {"ts": ts, "text": form.get("text", ""), "type": "message"}
            if role == "user":
                message["user"] = sc.get("user_token_of", ids["owner"])
                message.update(sc.get("user_post_marks", {}))
            else:
                message.update({"user": "U0BOTDUMMY", "bot_id": "B0DUMMY"})
            state["posts"].append(message)
            if role == "user" and not sc.get("no_event"):
                marked = sc.get("socket_marks", sc.get("user_post_marks", {}))
                extra = dict({"user": message["user"]}, **marked)
                socket_side.post(text=message["text"], channel=ids["channel"], ts=ts, extra=extra)
            return self.reply({"ok": True, "ts": ts})
        if method == "auth.revoke" and role == "user":
            time.sleep(0.2)
            with open(os.path.join(HOME, "acks"), "w") as handle:
                handle.write(str(len(socket_side.acks())))
            mode = sc.get("revoke", "ok")
            if mode == "refuse":
                return self.reply({"ok": True, "revoked": False})
            if mode == "ok":
                state["revoked"] = True
            return self.reply({"ok": True, "revoked": True})  # "lie" は無効にせず「した」と返す
        return self.reply({"ok": False, "error": "unknown_method"})

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
with open(os.path.join(HOME, "base_url.tmp"), "w") as handle:
    handle.write("http://127.0.0.1:%d/api/" % server.server_address[1])
os.replace(os.path.join(HOME, "base_url.tmp"), os.path.join(HOME, "base_url"))
server.serve_forever()
PY
}

# 台本を書く。$1 は上書きする欄の JSON。偽物は呼びのたびに読み直す。
scenario() {
    printf '%s\n' "$TOKEN_BOT" "$TOKEN_APP" "$TOKEN_USER" |
        python3 -c '
import hashlib, json, sys
tokens = sys.stdin.read().split()
owner, team, channel, name, extra, out = sys.argv[1:7]
sc = {
    "hashes": {r: hashlib.sha256(t.encode()).hexdigest() for r, t in zip(("bot", "app", "user"), tokens)},
    "ids": {"owner": owner, "team": team, "channel": channel},
    "scopes": "chat:write,im:history,im:write,users:read,reactions:write",
    "pages": [[
        {"id": "USLACKBOT", "name": "slackbot", "is_bot": False},
        {"id": "U0BOTDUMMY", "name": "shogun", "is_bot": True},
        {"id": "U0GONE", "name": "gone", "is_bot": False, "deleted": True},
        {"id": owner, "name": "owner", "is_bot": False, "is_primary_owner": True, "profile": {"display_name": name}},
    ]],
}
sc.update(json.loads(extra))
json.dump(sc, open(out, "w"), ensure_ascii=False)
' "$OWNER_ID" "$TEAM_ID" "$CHANNEL_ID" "$OWNER_NAME" "$1" "$FAKE/scenario.json"
}

# 素の端末の形の環境で走らせる。追加の環境は EXTRA=(K=V ...) で渡す。
term_env() {
    env -i PATH="${RUN_PATH:-$PATH}" HOME="$T/home" TMPDIR="$T/tmpdir" TERM=xterm-256color \
        SHOGUN_SECRETS_FILE="$SECRETS" SLACK_TEST=1 NTFY_DRY_RUN=1 SLACK_API_BASE="$BASE" \
        SLACK_TEST_TIMEOUT="${WAIT_SECONDS:-5}" "${EXTRA[@]}" "$@"
}
# 手順(待つ字・打つ字 の組の並び)を file にする
steps() {
    python3 -c 'import json,sys; a=sys.stdin.read().split("\0")[:-1]; json.dump([a[i:i+2] for i in range(0,len(a),2)], open(sys.argv[1],"w"))' \
        "$KEYS/steps.json" < <(if [ "$#" -gt 0 ]; then printf '%s\0' "$@"; fi)
}
# 端末の上で script を走らせる(手順は先に steps で置く)
tty_run() {
    EXTRA=("${EXTRA[@]}")
    term_env "$(command -v python3)" "$T/run_on_tty.py" "$KEYS/steps.json" bash "$SCRIPT" "$@"
}
ASK_BOT="1 つ目:"
ASK_APP="2 つ目:"
ASK_WHO="合っていますか [y なら y と Enter]: "
ASK_USER="試し用の鍵 を貼って"
# 鍵 2 つ → y → 試しは $1 の字を打つ(空なら飛ばす)
full_steps() {
    steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n' "$ASK_WHO" $'y\n' "$ASK_USER" "${1:-}"$'\n'
}
filled_secrets() {
    printf 'NTFY_TOPIC=%s\nSLACK_BOT_TOKEN=%s\nSLACK_APP_TOKEN=%s\nSLACK_OWNER_USER_ID=%s\nSLACK_TEAM_ID=%s\nSLACK_CHANNEL_ID=%s\n' \
        "$MAIN_TOPIC" "$TOKEN_BOT" "$TOKEN_APP" "$OWNER_ID" "$TEAM_ID" "$CHANNEL_ID" >"$SECRETS"
    cp "$SECRETS" "$T/orig"
}
get_key() { bash -c 'source "$1"; ntfy_secret_get "$3" "$2"' _ "$REPO/lib/ntfy_auth.sh" "$SECRETS" "$1"; }
calls() { cat "$FAKE/calls.log" 2>/dev/null || true; }
result() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$REPO/logs/slack/identity_trial.json" "$1"; }
assert_unchanged() {
    cmp "$T/orig" "$SECRETS"
    [ "$(ls -A "$CONF")" = "secrets.env" ]
}
# 画面に鍵も番号も出ていない
assert_no_values() {
    local v
    for v in "$TOKEN_BOT" "$TOKEN_APP" "$TOKEN_USER" "$OWNER_ID" "$TEAM_ID" "$CHANNEL_ID" "$MAIN_TOPIC"; do
        [[ "$output" != *"$v"* ]] || { echo "画面に値が出た(長さ ${#v})"; return 1; }
    done
}

# 持ち主と並ぶ人(名と番号は、画面に出てはならない)
OTHER_ID="U0SOMEONEELSE"
OTHER_NAME="よその人"
other_user() { # $1=足す欄の JSON の中身(空でよい)
    printf '{"id": "%s", "name": "%s", "real_name": "%s", "is_bot": false, "profile": {"display_name": "%s"}%s}' \
        "$OTHER_ID" "$OTHER_NAME" "$OTHER_NAME" "$OTHER_NAME" "${1:+, $1}"
}
owner_user() { printf '{"id": "%s", "name": "owner-name", "is_bot": false, "is_primary_owner": true}' "$OWNER_ID"; }
assert_no_others() {
    [[ "$output" != *"$OTHER_ID"* && "$output" != *"$OTHER_NAME"* ]] || { echo "ほかの人の名か番号が出た"; return 1; }
    [ -z "$(grep -rlF --exclude-dir=fake -e "$OTHER_ID" -e "$OTHER_NAME" "$REPO" "$CONF" "$T/tmpdir" "$T/home" || true)" ]
}
# $1=見えた人の数 − 1。決めた字のまま出て、ほかの原因の案内は足されない
assert_not_alone() {
    local want
    want="$(printf '%s\n' 'NG users.list not_alone' \
        "この Slack の場所に、ご自分のほかの人が $1 人見えます(招待中の人とゲストを含みます)。設定の file には何も足していません。" \
        '違う場所(会社の Slack など)を選んでいないかを見て、陣に知らせてください。名前や画面の写真は送らないでください。')"
    [[ "$output" == *"$want"* ]] || { echo "決めた文が無い"; echo "$output"; return 1; }
    [[ "$output" != *"よくある形"* && "$output" != *"owner_not_found"* ]] || { echo "$output"; return 1; }
    assert_no_others
    assert_no_values
}

# ---------------------------------------------------------------- 自分だけの場所か

@test "招待中・ゲスト・外の場所の人が 1 人でも見え、2 頁目に居ても、何も足さずに止まる" {
    local extra pages
    for extra in '' '"is_invited_user": true' '"is_restricted": true' '"is_restricted": true, "is_ultra_restricted": true' \
        '"is_stranger": true' '"is_app_user": true'; do
        for pages in "[[$(owner_user), $(other_user "$extra")]]" "[[$(owner_user)], [$(other_user "$extra")]]"; do
            scenario "{\"pages\": $pages}"
            restart_server
            steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n'
            run tty_run
            [ "$status" -eq 1 ] || { echo "$extra status=$status"; echo "$output"; return 1; }
            assert_not_alone 1
            assert_unchanged
            [[ "$output" != *"合っていますか"* ]]
            [ "$(calls | grep -c -e 'conversations\.' -e 'chat\.')" = "0" ]
        done
    done
}

@test "2 人よけいに見えれば、数は 2 人。--renew でも止まり、今の欄は前のまま" {
    filled_secrets
    scenario "{\"pages\": [[$(owner_user), $(other_user), {\"id\": \"U0THIRD\", \"name\": \"third\", \"is_bot\": false}]]}"
    steps "今の Slack の欄を入れ直しますか" $'y\n' "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n'
    run tty_run --renew
    [ "$status" -eq 1 ]
    assert_not_alone 2
    [[ "$output" != *"U0THIRD"* && "$output" != *"third"* ]]
    assert_unchanged
}

@test "通知のアプリの bot・workflow の bot・Slackbot・やめた人だけなら、止まらずに進む" {
    scenario "{\"pages\": [[{\"id\": \"U0HOOK\", \"name\": \"incoming-webhook\", \"is_bot\": true, \"is_app_user\": false},
        {\"id\": \"U0FLOW\", \"name\": \"flow\", \"is_bot\": true, \"is_workflow_bot\": true},
        {\"id\": \"USLACKBOT\", \"name\": \"slackbot\", \"is_bot\": false},
        $(other_user '"deleted": true'), $(other_user '"deleted": true, "is_restricted": true')], [$(owner_user)]]}"
    full_steps ""
    run tty_run
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$(get_key SLACK_OWNER_USER_ID)" = "$OWNER_ID" ]
    assert_no_others
    EXTRA=()
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [[ "$output" == *"OK  この場所に、ほかの人が見えない"* ]]
}

@test "--check: 後から人が増えたら、新しい行が NG と決めた文で終了 1" {
    filled_secrets
    EXTRA=()
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK  この場所に、ほかの人が見えない"* ]]
    scenario "{\"pages\": [[$(owner_user)], [$(other_user '"is_invited_user": true')]]}"
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG  この場所に、ほかの人が見えない (not_alone)"$'\n'"この Slack の場所に、ご自分のほかの人が 1 人見えます"* ]] || { echo "$output"; return 1; }
    [[ "$output" == *"名前や画面の写真は送らないでください。"* ]]
    [ "$(printf '%s\n' "$output" | grep -c '^NG  ')" = "1" ]
    assert_no_others
    assert_no_values
    assert_unchanged
    [ "$(calls | grep -c 'chat.postMessage')" = "0" ]
}

@test "--trial: ほかの人が見える・一覧を読めない時は、試し用の鍵を聞かず、何も投稿しない" {
    filled_secrets
    scenario "{\"pages\": [[$(owner_user), $(other_user '"is_restricted": true')]]}"
    steps
    run tty_run --trial
    [ "$status" -eq 1 ]
    assert_not_alone 1
    [[ "$output" != *"を貼って"* ]]
    [ "$(calls)" = "users.list bot ok" ]
    assert_unchanged
    [ ! -e "$REPO/logs" ]
    scenario '{"errors": {"users.list:bot": "internal_error"}}'
    restart_server
    steps
    run tty_run --trial
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG users.list internal_error"* && "$output" == *"試しはしていません"* ]] || { echo "$output"; return 1; }
    [[ "$output" != *"を貼って"* ]]
    [ "$(calls)" = "users.list bot ok" ]
}

# ---------------------------------------------------------------- 通る道

@test "通る道: 鍵 2 つと y で 5 つの欄だけが足り、今ある byte は前のまま" {
    full_steps ""
    run tty_run
    [ "$status" -eq 0 ]
    [[ "$output" == *"$OWNER_NAME さんで合っていますか"* ]]
    [[ "$output" == *"できました: Slack の 5 つの欄"* ]]
    [[ "$output" == *"試しは飛ばしました"* ]]
    assert_no_values
    { cat "$T/orig"; printf 'SLACK_BOT_TOKEN=%s\nSLACK_APP_TOKEN=%s\nSLACK_OWNER_USER_ID=%s\nSLACK_TEAM_ID=%s\nSLACK_CHANNEL_ID=%s\n' \
        "$TOKEN_BOT" "$TOKEN_APP" "$OWNER_ID" "$TEAM_ID" "$CHANNEL_ID"; } >"$T/expect"
    cmp "$T/expect" "$SECRETS"
    [ "$(stat -c %a "$SECRETS")" = "600" ]
    [ "$(ls -A "$CONF")" = "secrets.env" ]
    [ "$(calls)" = "$(printf '%s\n' 'auth.test bot ok' 'apps.connections.open app ok' 'users.list bot ok' \
        'conversations.open bot ok' 'conversations.history bot ok' 'chat.postMessage bot ok')" ]
}

@test "持ち主に is_app_user が付いていても、人として数える(鍵の手も --check も通る)" {
    scenario "{\"pages\": [[{\"id\": \"$OWNER_ID\", \"name\": \"owner-name\", \"is_bot\": false, \"is_app_user\": true}]]}"
    full_steps ""
    run tty_run
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$(get_key SLACK_OWNER_USER_ID)" = "$OWNER_ID" ]
    EXTRA=()
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [[ "$output" == *"OK  利用者の番号が、この場所の人を指す"* ]]
}

@test "利用者の一覧が 2 頁でも、人がちょうど 1 人なら進み、2 人なら持ち主の印があっても止まる" {
    local bot='{"id": "U0B", "name": "b", "is_bot": true}'
    local owner="{\"id\": \"$OWNER_ID\", \"name\": \"owner-name\", \"is_bot\": false, \"is_primary_owner\": true}"
    scenario "{\"pages\": [[$bot], [$owner]]}"
    full_steps ""
    run tty_run
    [ "$status" -eq 0 ]
    [[ "$output" == *"owner-name さんで合っていますか"* ]]
    [ "$(get_key SLACK_OWNER_USER_ID)" = "$OWNER_ID" ]
    cp "$T/orig" "$SECRETS"
    scenario "{\"pages\": [[{\"id\": \"U0OTHER\", \"name\": \"other\", \"is_bot\": false}], [$owner]]}"
    steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n'
    run tty_run
    [ "$status" -eq 1 ]
    assert_not_alone 1
    assert_unchanged
}

# 外の命令の引数と環境変数を控える替え玉を PATH の頭に置く
make_farm() {
    mkdir -p "$T/farm"
    cat >"$T/farm/.logger" <<EOF
#!/bin/bash
printf '%s\n' "\${0##*/} \$*" >>"$T/argv.log"
/usr/bin/env >>"$T/env.log"
exec "/usr/bin/\${0##*/}" "\$@"
EOF
    chmod +x "$T/farm/.logger"
    for c in cat cp mv tr wc stat mktemp flock dirname realpath stty python3 grep sed awk env curl logger clip.exe; do
        ln -s .logger "$T/farm/$c"
    done
    RUN_PATH="$T/farm:$PATH"
}

@test "鍵と番号は、外の命令の引数にも環境変数にも出ない。置場の file の他に残らない" {
    make_farm
    full_steps "$TOKEN_USER"
    run tty_run
    [ "$status" -eq 0 ]
    [[ "$output" == *"試しの結果"* ]]
    assert_no_values
    EXTRA=()
    steps
    run tty_run --check
    [ "$status" -eq 0 ]
    # 控えが働いた印
    grep -q '^python3 .*prepare' "$T/argv.log"
    grep -q '^python3 .*trial' "$T/argv.log"
    grep -q '^mv ' "$T/argv.log"
    for v in "$TOKEN_BOT" "$TOKEN_APP" "$TOKEN_USER" "$OWNER_ID" "$TEAM_ID" "$CHANNEL_ID" "$MAIN_TOPIC"; do
        [ "$(grep -cF -- "$v" "$T/argv.log")" = "0" ]
        [ "$(grep -cF -- "$v" "$T/env.log")" = "0" ]
    done
    # 値が在る file は置場だけ(打つ字の置き場・偽物の台本は除く)
    for v in "$TOKEN_BOT" "$TOKEN_APP" "$OWNER_ID" "$CHANNEL_ID"; do
        hits="$(grep -rlF --exclude-dir=keys --exclude-dir=fake --exclude=orig -- "$v" "$T" || true)"
        [ "$hits" = "$SECRETS" ]
    done
    [ -z "$(grep -rlF --exclude-dir=keys -- "$TOKEN_USER" "$T" || true)" ]
    [ -z "$(ls -A "$T/tmpdir")" ]
    [ -z "$(ls -A "$T/home")" ]
}

@test "bash -x でも SHELLOPTS=xtrace,allexport でも、鍵は画面に出ない" {
    full_steps ""
    EXTRA=()
    run term_env "$(command -v python3)" "$T/run_on_tty.py" "$KEYS/steps.json" bash -x "$SCRIPT"
    [ "$status" -eq 0 ]
    assert_no_values
    cp "$T/orig" "$SECRETS"
    full_steps ""
    EXTRA=(SHELLOPTS=xtrace:verbose:allexport)
    run tty_run
    [ "$status" -eq 0 ]
    assert_no_values
}

# ---------------------------------------------------------------- 取り違えと形

@test "bot と app を逆に貼ると、どちらの鍵かを言って聞き直し、正しく貼れば通る" {
    steps "$ASK_BOT" "$TOKEN_APP"$'\n' "$ASK_BOT" "$TOKEN_BOT"$'\n' \
        "$ASK_APP" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n' "$ASK_WHO" $'y\n' "$ASK_USER" $'\n'
    run tty_run
    [ "$status" -eq 0 ]
    [[ "$output" == *"それは app の鍵(xapp- で始まる方)です。ここには xoxb-"* ]]
    [[ "$output" == *"それは bot の鍵(xoxb- で始まる方)です。ここには xapp-"* ]]
    assert_no_values
    [ "$(get_key SLACK_BOT_TOKEN)" = "$TOKEN_BOT" ]
    [ "$(get_key SLACK_APP_TOKEN)" = "$TOKEN_APP" ]
}

@test "貼り付けの印(bracketed paste)と前後の空白は落として受ける" {
    steps "$ASK_BOT" $'\e[200~  '"$TOKEN_BOT"$' \e[201~\n' "$ASK_APP" "$TOKEN_APP"$'\r' "$ASK_WHO" $'y\n' "$ASK_USER" $'\n'
    run tty_run
    [ "$status" -eq 0 ]
    [ "$(get_key SLACK_BOT_TOKEN)" = "$TOKEN_BOT" ]
}

@test "形の違う字を 3 回・空の Enter は、Slack に 1 回もつながず何も足さない" {
    steps "$ASK_BOT" $'hello\n' "$ASK_BOT" "${TOKEN_BOT:0:9}"$'\n' "$ASK_BOT" "$TOKEN_USER"$'\n'
    run tty_run
    [ "$status" -eq 1 ]
    [[ "$output" == *"鍵の形ではありません"* ]]
    [[ "$output" == *"途中で切れている"* ]]
    [[ "$output" == *"それは試し用の鍵"* ]]
    assert_no_values
    assert_unchanged
    steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" $'\n'
    run tty_run
    [ "$status" -eq 1 ]
    [[ "$output" == *"何も足していません"* ]]
    assert_unchanged
    [ -z "$(calls)" ]
}

# ---------------------------------------------------------------- 途中で止まる

@test "Slack の確かめがどこで落ちても、何も足さない" {
    for case_ in "auth.test:bot" "apps.connections.open:app" "users.list:bot" \
        "conversations.open:bot" "conversations.history:bot" "chat.postMessage:bot"; do
        scenario "{\"errors\": {\"$case_\": \"missing_scope\"}, \"needed\": \"users:read\"}"
        steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n'
        case "$case_" in
            conversations.* | chat.*)
                steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n' "$ASK_WHO" $'y\n' ;;
        esac
        run tty_run
        [ "$status" -eq 1 ] || { echo "$case_ status=$status"; return 1; }
        [[ "$output" == *"NG ${case_%:*} missing_scope needed=users:read"* ]] || { echo "$case_"; echo "$output"; return 1; }
        [[ "$output" == *"何も足していません"* ]]
        assert_no_values
        assert_unchanged
    done
}

@test "鍵の写し間違い(invalid_auth)・つながらない先は、何も足さない" {
    steps "$ASK_BOT" "${TOKEN_BOT}x"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n'
    run tty_run
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG auth.test invalid_auth"* ]]
    assert_unchanged
    BASE="http://127.0.0.1:1/api/"
    steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n'
    run tty_run
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG auth.test unreachable"* ]]
    assert_no_values
    assert_unchanged
}

@test "人が 1 人に決まらない時と「合っていない」の答えは、何も足さない" {
    scenario '{"pages": [[{"id": "U0A", "name": "a", "is_bot": false}, {"id": "U0B", "name": "b", "is_bot": false}]]}'
    steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n'
    run tty_run
    [ "$status" -eq 1 ]
    assert_not_alone 1
    assert_unchanged
    scenario '{"pages": [[{"id": "U0B", "name": "b", "is_bot": true}]]}'
    steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n'
    run tty_run
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG users.list owner_not_found"* ]]
    [[ "$output" != *"not_alone"* && "$output" != *"人見えます"* ]]
    assert_unchanged
    scenario '{}'
    for answer in $'n\n' $'\n' $'yes\n'; do
        steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n' "$ASK_WHO" "$answer"
        run tty_run
        [ "$status" -eq 1 ]
        [[ "$output" == *"やめました。何も足していません。"* ]]
        assert_unchanged
    done
    [ "$(calls | grep -c 'chat.postMessage')" = "0" ]
}

@test "どの聞き方の途中で Ctrl-C・TERM・HUP が来ても、何も足さず一時の file も残らない" {
    for stop in $'\x03' @TERM @HUP; do
        steps "$ASK_BOT" "$stop"
        run tty_run
        [ "$status" -ne 0 ] && [ "$status" -ne 97 ]
        assert_unchanged
        steps "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n' "$ASK_WHO" "$stop"
        run tty_run
        [ "$status" -ne 0 ] && [ "$status" -ne 97 ]
        assert_no_values
        assert_unchanged
    done
}

@test "置き換えの直前に落ちる(mv の失敗・KILL): 元の file は前のまま、残った一時の file は次の回が消す" {
    printf '#!/bin/sh\nexit 1\n' >"$T/bin/mv"
    chmod +x "$T/bin/mv"
    RUN_PATH="$T/bin:$PATH"
    local until_write=("$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n' "$ASK_WHO" $'y\n')
    steps "${until_write[@]}"
    run tty_run
    [ "$status" -eq 1 ]
    [[ "$output" == *"置き換えられません"* ]]
    assert_no_values
    assert_unchanged
    printf '#!/bin/sh\nkill -KILL "$PPID"\n' >"$T/bin/mv"
    steps "${until_write[@]}"
    run tty_run
    [ "$status" -eq 137 ]
    cmp "$T/orig" "$SECRETS"
    ls "$CONF"/.slack_setup.* >/dev/null
    RUN_PATH=""
    full_steps ""
    run tty_run
    [ "$status" -eq 0 ]
    [ "$(ls -A "$CONF")" = "secrets.env" ]
}

# ---------------------------------------------------------------- 今ある欄

@test "5 つそろっていれば何も変えず Slack にもつながない。--renew は y の時だけ入れ直す" {
    filled_secrets
    sed -i 's/^SLACK_CHANNEL_ID=.*/SLACK_CHANNEL_ID=D0OLDCHANNEL/' "$SECRETS"
    cp "$SECRETS" "$T/orig"
    steps
    run tty_run
    [ "$status" -eq 0 ]
    [[ "$output" == *"設定済みです"* ]]
    assert_unchanged
    steps "今の Slack の欄を入れ直しますか" $'n\n'
    run tty_run --renew
    [ "$status" -eq 0 ]
    assert_unchanged
    [ -z "$(calls)" ]
    steps "今の Slack の欄を入れ直しますか" $'y\n' "$ASK_BOT" "$TOKEN_BOT"$'\n' "$ASK_APP" "$TOKEN_APP"$'\n' \
        "$ASK_WHO" $'y\n' "$ASK_USER" $'\n'
    run tty_run --renew
    [ "$status" -eq 0 ]
    assert_no_values
    sed "s/^SLACK_CHANNEL_ID=.*/SLACK_CHANNEL_ID=$CHANNEL_ID/" "$T/orig" >"$T/expect"
    cmp "$T/expect" "$SECRETS"
}

@test "欄が一部だけ・空・重なり・CRLF・末尾に改行なし: 欄の行だけが直り、他の byte は字のまま" {
    printf 'NTFY_TOPIC=%s\r\nSLACK_BOT_TOKEN=old-1\n  # SLACK_APP_TOKEN=comment\nexport SLACK_BOT_TOKEN=old-2\nSLACK_TEAM_ID=\r\nB=%%d$HOME `id`  ' "$MAIN_TOPIC" >"$SECRETS"
    full_steps ""
    run tty_run
    [ "$status" -eq 0 ]
    printf 'NTFY_TOPIC=%s\r\n  # SLACK_APP_TOKEN=comment\nSLACK_BOT_TOKEN=%s\nSLACK_TEAM_ID=%s\r\nB=%%d$HOME `id`  \nSLACK_APP_TOKEN=%s\nSLACK_OWNER_USER_ID=%s\nSLACK_CHANNEL_ID=%s\n' \
        "$MAIN_TOPIC" "$TOKEN_BOT" "$TEAM_ID" "$TOKEN_APP" "$OWNER_ID" "$CHANNEL_ID" >"$T/expect"
    cmp "$T/expect" "$SECRETS"
}

# ---------------------------------------------------------------- 打てる場所

@test "tmux・screen の中と、端末でない打ち方では、鍵を聞かず何もしない" {
    for mode in "" --renew --trial; do
        for mux in TMUX=/tmp/x,1,0 STY=1.pts TERM=screen TERM=tmux-256color; do
            EXTRA=("$mux")
            steps
            run tty_run $mode
            [ "$status" -eq 1 ]
            [[ "$output" == *"tmux(陣の画面)の中では打てません"* ]]
            [[ "$output" != *"を貼って"* ]]
        done
        EXTRA=()
        run term_env bash "$SCRIPT" $mode
        [ "$status" -eq 1 ]
        [[ "$output" == *"端末に直に打てない"* ]]
        assert_unchanged
    done
    [ -z "$(calls)" ]
}

@test "知らない引数は使い方を出して終了 2" {
    EXTRA=()
    for args in "--frob" "--check --renew" "--copy-manifest main x"; do
        run term_env bash "$SCRIPT" $args
        [ "$status" -eq 2 ]
    done
    run term_env bash "$SCRIPT" ""  extra
    [ "$status" -eq 2 ]
    assert_unchanged
}

@test "同時に 2 つ打つと、後の方は止まる" {
    scenario '{"hang": {"auth.test:bot": 3}}'
    full_steps ""
    cp "$KEYS/steps.json" "$KEYS/first.json"
    EXTRA=()
    term_env "$(command -v python3)" "$T/run_on_tty.py" "$KEYS/first.json" bash "$SCRIPT" >"$T/a.out" 2>&1 3>&- &
    a=$!
    for _ in $(seq 100); do
        [ -e "$FAKE/hanging" ] && break
        sleep 0.05
    done
    [ -e "$FAKE/hanging" ]
    steps
    run tty_run
    [ "$status" -eq 1 ]
    [[ "$output" == *"もう 1 つ動いています"* ]]
    wait "$a"
    [ "$(grep -c '^SLACK_BOT_TOKEN=' "$SECRETS")" = "1" ]
}

# ---------------------------------------------------------------- --check

@test "--check: そろってつながれば OK だけで終了 0、値は出ず、file を変えず、書かない" {
    filled_secrets
    EXTRA=()
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c '^OK  ')" = "13" ]
    [[ "$output" != *"NG"* ]]
    assert_no_values
    assert_unchanged
    [ "$(calls | grep -c 'chat.postMessage')" = "0" ]
}

@test "--check: 欄が無い・形が違う時は Slack につながず終了 1" {
    EXTRA=()
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG  SLACK_BOT_TOKEN (ありません)"* ]]
    filled_secrets
    sed -i 's/^SLACK_APP_TOKEN=.*/SLACK_APP_TOKEN=wrong-shape/' "$SECRETS"
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG  SLACK_APP_TOKEN (形が違います)"* ]]
    assert_no_values
    [ -z "$(calls)" ]
}

@test "--check: 番号が合わない・鍵が無効は、その行だけ NG で終了 1" {
    filled_secrets
    sed -i 's/^SLACK_CHANNEL_ID=.*/SLACK_CHANNEL_ID=D0OTHERDUMMY/; s/^SLACK_TEAM_ID=.*/SLACK_TEAM_ID=T0OTHERDUMMY/' "$SECRETS"
    scenario '{"errors": {"apps.connections.open:app": "token_revoked"}}'
    EXTRA=()
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG  bot の鍵でつながる・場所の番号が合う (team_mismatch)"* ]]
    [[ "$output" == *"NG  app の鍵で受けの接続先が取れる (token_revoked)"* ]]
    [[ "$output" == *"NG  会話の番号が合う (channel_mismatch)"* ]]
    assert_no_values
    [[ "$output" != *"D0OTHERDUMMY"* ]]
}

# ---------------------------------------------------------------- 名乗りの試し

@test "試し: 他のアプリの文に印が付けば「見分けられます」、鍵は無効にし、結果だけを残す" {
    scenario '{"user_post_marks": {"bot_id": "B0TRIAL", "app_id": "A0TRIAL"}, "older": [{"ts": "1.0", "user": "U0OWNERDUMMY", "text": "手で書いた文"}]}'
    full_steps "$TOKEN_USER"
    run tty_run
    [ "$status" -eq 0 ]
    [[ "$output" == *"試しの結果: 見分けられます"* ]]
    [[ "$output" == *"無効にしました"* ]]
    [[ "$output" == *"Delete App"* ]]
    assert_no_values
    [ "$(result 'd["verdict"], d["revoked"], d["same_marks"]')" = "('distinguishable', True, True)" ]
    [ "$(result '[(d[k]["has_bot_id"], d[k]["has_app_id"], d[k]["verdict"]) for k in ("history", "socket")]')" = "[(True, True, 'distinguishable'), (True, True, 'distinguishable')]" ]
    [ "$(result 'd["control"]["has_bot_id"], d["control"]["has_app_id"]')" = "(False, False)" ]
    [[ "$output" == *"読み返し で見た文: 印が付く"* && "$output" == *"合図 で見た文: 印が付く"* ]]
    [ "$(cat "$FAKE/acks")" = "1" ]   # 合図に受け取りの返事をした
    [ "$(stat -c %a "$REPO/logs/slack/identity_trial.json")" = "600" ]
    for v in "$TOKEN_USER" "$OWNER_ID" "$CHANNEL_ID" "B0TRIAL" "手で書いた文"; do
        [ "$(grep -cF -- "$v" "$REPO/logs/slack/identity_trial.json")" = "0" ]
    done
    [ "$(calls | tail -n 6)" = "$(printf '%s\n' 'auth.test user ok' 'apps.connections.open app ok' 'chat.postMessage user ok' 'conversations.history bot ok' 'auth.revoke user ok' 'auth.test user ok')" ]
    [ -z "$(grep -rlF --exclude-dir=keys -- "$TOKEN_USER" "$T" || true)" ]
}

@test "試し: 印が 1 つも無ければ「見分けられません」(--trial で後からも打てる)" {
    filled_secrets
    steps "$ASK_USER" "$TOKEN_USER"$'\n'
    run tty_run --trial
    [ "$status" -eq 0 ]
    [[ "$output" == *"見分けられません"* ]]
    [[ "$output" == *"受けは on にしません"* ]]
    [ "$(result 'd["verdict"], d["revoked"], d["control"], d["same_marks"]')" = "('not_distinguishable', True, None, True)" ]
    assert_no_values
    assert_unchanged
}

@test "試し: 受けが落とす subtype が付けば「見分けられます」" {
    filled_secrets
    scenario '{"user_post_marks": {"subtype": "bot_message"}}'
    steps "$ASK_USER" "$TOKEN_USER"$'\n'
    run tty_run --trial
    [ "$status" -eq 0 ]
    [ "$(result 'd["verdict"]')" = "distinguishable" ]
}

@test "試し: 読み返しと合図の欄が違えば、どちらの向きでも「見分けられません」" {
    filled_secrets
    for extra in '{"user_post_marks": {"bot_id": "B0T"}, "socket_marks": {}}' '{"user_post_marks": {}, "socket_marks": {"app_id": "A0T"}}'; do
        scenario "$extra"
        restart_server
        steps "$ASK_USER" "$TOKEN_USER"$'\n'
        run tty_run --trial
        [ "$status" -eq 0 ] || { echo "$extra status=$status"; echo "$output"; return 1; }
        [[ "$output" == *"試しの結果: 見分けられません"* ]] || { echo "$extra"; echo "$output"; return 1; }
        [ "$(result 'd["verdict"], d["same_marks"], d["revoked"]')" = "('not_distinguishable', False, True)" ]
        assert_no_values
    done
}

@test "試し: 合図が来ない・接続できない・接続先が怪しい時は「見分けられます」と言わない" {
    filled_secrets
    WAIT_SECONDS=1
    for extra in '{"user_post_marks": {"bot_id": "B0T"}, "no_event": true}' \
        '{"user_post_marks": {"bot_id": "B0T"}, "errors": {"apps.connections.open:app": "internal_error"}}' \
        '{"user_post_marks": {"bot_id": "B0T"}, "socket_url": "ws://192.0.2.1:9/link"}'; do
        scenario "$extra"
        restart_server
        steps "$ASK_USER" "$TOKEN_USER"$'\n'
        run tty_run --trial
        [ "$status" -eq 1 ] || { echo "$extra status=$status"; echo "$output"; return 1; }
        [[ "$output" == *"分かりませんでした(socket "*"受けは on にしません"* ]] || { echo "$extra"; echo "$output"; return 1; }
        [ "$(result 'd["verdict"], d["socket"], d["history"]["verdict"], d["revoked"]')" = "('unknown', None, 'distinguishable', True)" ]
        assert_no_values
    done
    [ "$(result 'd["error"]')" = "socket blocked_url" ]
    # 読み返しで印が無ければ、合図が来なくても「見分けられません」
    scenario '{"no_event": true}'
    restart_server
    steps "$ASK_USER" "$TOKEN_USER"$'\n'
    run tty_run --trial
    [ "$status" -eq 0 ]
    [ "$(result 'd["verdict"]')" = "not_distinguishable" ]
}

@test "受けの部品(slack-sdk)が無ければ、鍵を聞く前に止まり、何も足さない。--check は NG" {
    mv "$REPO/.venv-slack" "$T/venv-moved"
    for mode in "" --renew --trial; do
        steps
        run tty_run $mode
        [ "$status" -eq 1 ]
        [[ "$output" == *"slack_env_setup.sh"* ]]
        [[ "$output" != *"を貼って"* ]]
        assert_unchanged
    done
    [ -z "$(calls)" ]
    filled_secrets
    EXTRA=()
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 1 ]
    [[ "$output" == *"NG  受けの部品(slack-sdk)が読める (not_installed)"* ]]
}

@test "試し: 別の人の鍵・書けない・読み返せない時は「分かりません」で、鍵は無効にする" {
    filled_secrets
    for extra in '{"user_token_of": "U0SOMEONE"}' '{"errors": {"chat.postMessage:user": "not_in_channel"}}' \
        '{"hide_posts": true}' '{"errors": {"conversations.history:bot": "missing_scope"}}'; do
        scenario "$extra"
        restart_server
        steps "$ASK_USER" "$TOKEN_USER"$'\n'
        run tty_run --trial
        [ "$status" -eq 1 ] || { echo "$extra status=$status"; echo "$output"; return 1; }
        [[ "$output" == *"分かりませんでした"* ]]
        [[ "$output" == *"無効にしました"* ]]
        [ "$(result 'd["verdict"], d["revoked"]')" = "('unknown', True)" ]
        calls | grep -qx 'auth.revoke user ok'
        assert_no_values
    done
    [ "$(calls | grep -c 'chat.postMessage user')" = "1" ]
}

@test "試し: 無効にできない・「した」と言って効いていない時は、消し方を大きく出して終了 3" {
    for mode in refuse lie; do
        filled_secrets
        scenario "{\"revoke\": \"$mode\"}"
        steps "$ASK_USER" "$TOKEN_USER"$'\n'
        run tty_run --trial
        [ "$status" -eq 3 ] || { echo "$mode status=$status"; return 1; }
        [[ "$output" == *"!!! 今すぐ"*"Delete App で消してください"* ]]
        [[ "$output" != *"無効にしました"* ]]
        [ "$(result 'd["revoked"]')" = "False" ]
        assert_no_values
    done
}

@test "試し: 無効化の返事が途中で切れても、消し方を大きく出して終了 3、結果の file も残す" {
    filled_secrets
    scenario '{"cut": "auth.revoke:user"}'
    steps "$ASK_USER" "$TOKEN_USER"$'\n'
    run tty_run --trial
    [ "$status" -eq 3 ] || { echo "status=$status"; echo "$output"; return 1; }
    [[ "$output" == *"!!! 今すぐ"*"Delete App で消してください"* ]] || { echo "$output"; return 1; }
    [[ "$output" != *"Traceback"* ]] || { echo "$output"; return 1; }
    [ "$(result 'd["revoked"]')" = "False" ]
    assert_no_values
}

@test "試し: 鍵の無効化が失敗した時は、初めの設定の回も終了 3(欄は足り済み)" {
    scenario '{"revoke": "refuse"}'
    full_steps "$TOKEN_USER"
    run tty_run
    [ "$status" -eq 3 ]
    [ "$(get_key SLACK_BOT_TOKEN)" = "$TOKEN_BOT" ]
}

@test "試し: 途中の Ctrl-C・TERM・HUP でも、鍵を無効にし、消し方を出して終わる" {
    filled_secrets
    for stop in $'\x03' @TERM @HUP; do
        scenario '{"hang": {"conversations.history:bot": 2}}'
        restart_server
        marker="$FAKE/hanging"
        [ ! -e "$marker" ] || mv "$marker" "$marker.$RANDOM"
        steps "$ASK_USER" "$TOKEN_USER"$'\n' "@file:$FAKE/hanging" "$stop"
        run tty_run --trial
        [ "$status" -ne 0 ] && [ "$status" -ne 97 ]
        calls | grep -qx 'auth.revoke user ok' || { echo "revoke が呼ばれていない"; echo "$output"; return 1; }
        [ "$(result 'd["revoked"], d["error"]')" = "(True, 'interrupted')" ]
        [[ "$output" == *"!!! 試しの途中で止まりました"*"shogun-trial"*"Delete App"* ]] || { echo "$output"; return 1; }
        assert_no_values
    done
}

# 貼った直後は、呼び口が起きる前か、自分の後始末を持つ前に信号が届く
paste_then_stop() { # $1=送る信号("@INT+0.05" の形)
    steps "$ASK_USER" "$TOKEN_USER"$'\n' "受け取りました。" "$1"
    run tty_run --trial
}

@test "試し: 鍵を貼った直後(0 秒・0.05 秒)の Ctrl-C でも、消し方を出し、鍵を無効にする" {
    filled_secrets
    for stop in @INT+0 @INT+0.05; do
        scenario '{}'
        restart_server
        paste_then_stop "$stop"
        [ "$status" -eq 130 ] || { echo "$stop status=$status"; echo "$output"; return 1; }
        [[ "$output" == *"!!! 試しの途中で止まりました"*"shogun-trial"*"Delete App"* ]] || { echo "$stop"; echo "$output"; return 1; }
        [[ "$output" == *"試しの鍵は、無効にしました"* ]] || { echo "$stop"; echo "$output"; return 1; }
        calls | grep -qx 'auth.revoke user ok' || { echo "$stop: revoke が呼ばれていない"; return 1; }
        assert_no_values
        assert_unchanged
        [ -z "$(grep -rlF --exclude-dir=keys -- "$TOKEN_USER" "$T" || true)" ]
    done
}

@test "試し: 受け取った鍵を呼び口へ移す前の Ctrl-C でも、鍵を無効にする" {
    filled_secrets
    # 隙間は短くて外から狙えないので、写した script の「受け取りました。」の後に待ちを入れて広げる
    sed -i 's/say "受け取りました。"$/&\n            sleep 1/' "$SCRIPT"
    [ "$(grep -c '^            sleep 1$' "$SCRIPT")" = "1" ]
    paste_then_stop @INT+0
    [ "$status" -eq 130 ] || { echo "status=$status"; echo "$output"; return 1; }
    [ "$(calls)" = "$(printf '%s\n' 'users.list bot ok' 'auth.revoke user ok' 'auth.test user ok')" ] || { calls; echo "$output"; return 1; }
    [[ "$output" == *"試しの鍵は、無効にしました"* ]]
    assert_no_values
}

@test "試し: 貼った直後に止めた時の無効化も、鍵を引数と環境変数に出さない" {
    filled_secrets
    make_farm
    paste_then_stop @INT+0
    [ "$status" -eq 130 ]
    grep -q '^python3 .*slack_setup_api.py revoke$' "$T/argv.log"
    [ "$(grep -cF -- "$TOKEN_USER" "$T/argv.log")" = "0" ]
    [ "$(grep -cF -- "$TOKEN_USER" "$T/env.log")" = "0" ]
}

@test "試し: 貼った直後に止めて無効にできない時も、消し方を出す" {
    filled_secrets
    scenario '{"revoke": "refuse"}'
    paste_then_stop @INT+0
    [ "$status" -eq 130 ]
    [[ "$output" == *"!!! 試しの途中で止まりました"*"Delete App"* ]]
    [[ "$output" == *"!!! 試しの鍵を無効にできたか確かめられません"* ]]
    [[ "$output" != *"無効にしました"* ]]
    assert_no_values
}

@test "試し: 後始末の途中の 2 度目の Ctrl-C でも、無効化を終える" {
    filled_secrets
    steps "$ASK_USER" "$TOKEN_USER"$'\n' "受け取りました。" "@INT+0" "少し待ってください" "@INT+0.1"
    run tty_run --trial
    [ "$status" -eq 130 ] || { echo "status=$status"; echo "$output"; return 1; }
    [[ "$output" == *"試しの鍵は、無効にしました"* ]] || { echo "$output"; return 1; }
    assert_no_values
}

@test "試し: 呼び口が途中で落ちた時も、消し方を出し、鍵を無効にする" {
    filled_secrets
    printf '#!/bin/sh\ncase "$*" in *"slack_setup_api.py trial "*) exit 137 ;; esac\nexec %s "$@"\n' "$(command -v python3)" >"$T/bin/python3"
    chmod +x "$T/bin/python3"
    RUN_PATH="$T/bin:$PATH"
    steps "$ASK_USER" "$TOKEN_USER"$'\n'
    run tty_run --trial
    [ "$status" -eq 137 ] || { echo "status=$status"; echo "$output"; return 1; }
    [[ "$output" == *"!!! 試しの途中で止まりました"*"Delete App"* ]] || { echo "$output"; return 1; }
    calls | grep -qx 'auth.revoke user ok'
    assert_no_values
}

@test "試し: 鍵を聞いている間の Ctrl-C は、消し方だけを出して何も呼ばない。終わった後には出さない" {
    filled_secrets
    steps "$ASK_USER" @INT
    run tty_run --trial
    [ "$status" -eq 130 ]
    [[ "$output" == *"!!! 試しの途中で止まりました"*"Delete App"* ]]
    [ "$(calls)" = "users.list bot ok" ]
    for answer in $'\n' "$TOKEN_USER"$'\n'; do
        steps "$ASK_USER" "$answer"
        run tty_run --trial
        [[ "$output" != *"試しの途中で止まりました"* ]] || { echo "$output"; return 1; }
    done
}

@test "試し: 鍵を貼らずに Enter なら、何も呼ばず結果の file も作らない" {
    filled_secrets
    steps "$ASK_USER" $'\n'
    run tty_run --trial
    [ "$status" -eq 1 ]
    [ "$(calls)" = "users.list bot ok" ]
    [ ! -e "$REPO/logs" ]
}

@test "--trial: 欄がそろっていなければ、鍵を聞かない" {
    steps
    run tty_run --trial
    [ "$status" -eq 1 ]
    [[ "$output" == *"先に何も付けずに打って"* ]]
    assert_unchanged
}

# ---------------------------------------------------------------- 向き先の守り

@test "SLACK_TEST=1 では 127.0.0.1 の他へ、試験でない時は本物の他へ、鍵を送らない" {
    filled_secrets
    api="$REPO/scripts/slack_setup_api.py"
    for base in "http://localhost:9/api/" "https://slack.com/api/" "http://127.0.0.1.example.invalid/api/" "http://u@127.0.0.1:9/api/"; do
        run bash -c 'printf "%s\n" "$1" "$2" | env -i PATH="$PATH" SLACK_TEST=1 SLACK_API_BASE="$3" python3 -I -X utf8 "$4" prepare' \
            _ "$TOKEN_BOT" "$TOKEN_APP" "$base" "$api"
        [ "$status" -eq 1 ] && [ "$output" = "NG base blocked_url" ] || { echo "$base → $output"; return 1; }
    done
    run bash -c 'printf "%s\n" "$1" "$2" | env -i PATH="$PATH" SLACK_API_BASE="$3" python3 -I -X utf8 "$4" prepare' \
        _ "$TOKEN_BOT" "$TOKEN_APP" "$BASE" "$api"
    [ "$status" -eq 1 ]
    [ "$output" = "NG base blocked_url" ]
    [ -z "$(calls)" ]
}

@test "転送(302)は追わず、鍵を別の先へ持って行かない" {
    cat >"$T/redirect.py" <<'PY'
import os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        self.send_response(302)
        self.send_header("Location", sys.argv[1] + "auth.test")
        self.end_headers()
    def do_GET(self):
        open(sys.argv[3], "w").close()
        self.send_response(200); self.end_headers()
s = HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[2] + ".tmp", "w").write("http://127.0.0.1:%d/api/" % s.server_address[1])
os.replace(sys.argv[2] + ".tmp", sys.argv[2])
s.handle_request()
PY
    python3 -B "$T/redirect.py" "$BASE" "$T/rbase" "$T/followed" 3>&- &
    rpid=$!
    for _ in $(seq 100); do [ -s "$T/rbase" ] && break; sleep 0.05; done
    run bash -c 'printf "%s\n" "$1" "$2" | env -i PATH="$PATH" SLACK_TEST=1 SLACK_API_BASE="$3" python3 -I -X utf8 "$4" prepare' \
        _ "$TOKEN_BOT" "$TOKEN_APP" "$(cat "$T/rbase")" "$REPO/scripts/slack_setup_api.py"
    wait "$rpid" || true
    [ "$status" -eq 1 ]
    [ "$output" = "NG auth.test http_302" ]
    [ -z "$(calls)" ]
}

# ---------------------------------------------------------------- アプリの設定と紙の道具

@test "manifest: 本体は bot の権 5 つと message.im と Socket Mode だけ。利用者として書く権は無い" {
    run "$PROJECT_ROOT/.venv/bin/python3" - "$PROJECT_ROOT/config/slack-app-manifest.yaml" "$PROJECT_ROOT/config/slack-trial-app-manifest.yaml" <<'PY'
import sys, yaml
main, trial = (yaml.safe_load(open(p, encoding="utf-8")) for p in sys.argv[1:])
assert main["oauth_config"]["scopes"] == {"bot": ["chat:write", "im:history", "im:write", "users:read", "reactions:write"]}
assert main["settings"]["event_subscriptions"] == {"bot_events": ["message.im"]}
assert main["settings"]["socket_mode_enabled"] is True
assert main["settings"]["interactivity"] == {"is_enabled": False}
home = main["features"]["app_home"]
assert home["messages_tab_enabled"] is True and home["messages_tab_read_only_enabled"] is False
assert set(main) == {"display_information", "features", "oauth_config", "settings"}
assert trial["oauth_config"]["scopes"] == {"user": ["chat:write"]}
assert "features" not in trial and trial["settings"]["socket_mode_enabled"] is False
assert main["display_information"]["name"] == "shogun" and trial["display_information"]["name"] == "shogun-trial"
print("manifest ok")
PY
    [ "$status" -eq 0 ]
    [ "$output" = "manifest ok" ]
}

@test "manifest: 鍵の手が呼ぶ method の権が、本体の権に在る" {
    # method → 要る権(権の要らない物は空)。ここに無い method を足したら落ちる。
    run python3 - "$PROJECT_ROOT/scripts/slack_setup_api.py" "$PROJECT_ROOT/config/slack-app-manifest.yaml" <<'PY'
import re, sys
need = {"auth.test": "", "auth.revoke": "", "apps.connections.open": "",  # app の鍵の connections:write は手で付ける
        "users.list": "users:read", "conversations.open": "im:write",
        "conversations.history": "im:history", "chat.postMessage": "chat:write"}
used = set(re.findall(r'call\("([a-z]+\.[A-Za-z.]+)"', open(sys.argv[1], encoding="utf-8").read()))
assert used == set(need), used
manifest = open(sys.argv[2], encoding="utf-8").read()
for method in used:
    if need[method]:
        assert "\n      - " + need[method] + "\n" in manifest, method
print("scopes ok")
PY
    [ "$status" -eq 0 ]
    [ "$output" = "scopes ok" ]
}

SCOPE_LINE="bot の権が、アプリの設定(config/slack-app-manifest.yaml)と同じ"
NO_SCOPE_LINE="--  権の一覧は、Slack の返事に無いので見ていません。"

# 権の一覧の台本を書き直して --check を打つ。$1 は "scopes" の JSON の値
check_with_scopes() {
    scenario "{\"scopes\": $1}"
    EXTRA=()
    run term_env bash "$SCRIPT" --check
}

@test "--check: bot の権がアプリの設定と同じなら OK。順と空白が違っても同じ" {
    filled_secrets
    for s in '"chat:write,im:history,im:write,users:read,reactions:write"' '"reactions:write, users:read, im:write, im:history, chat:write"'; do
        check_with_scopes "$s"
        [ "$status" -eq 0 ] || { echo "$output"; return 1; }
        [[ "$output" == *"OK  $SCOPE_LINE"$'\n'* ]] || { echo "$output"; return 1; }
        [[ "$output" != *"返事に無い"* ]]
        assert_no_values
        assert_unchanged
    done
}

@test "--check: 足りない権・余る権は NG で、権の名だけを出して終了 1" {
    filled_secrets
    check_with_scopes '"chat:write,im:history,im:write,users:read"'
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
    [[ "$output" == *"NG  $SCOPE_LINE (足りない権: reactions:write)"$'\n'* ]] || { echo "$output"; return 1; }
    check_with_scopes '"chat:write,im:history,im:write,users:read,reactions:write,files:read,admin"'
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
    [[ "$output" == *"NG  $SCOPE_LINE (余る権: admin,files:read)"$'\n'* ]] || { echo "$output"; return 1; }
    check_with_scopes '"chat:write,im:history,users:read,reactions:write,chat:write.public"'
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
    [[ "$output" == *"NG  $SCOPE_LINE (足りない権: im:write / 余る権: chat:write.public)"$'\n'* ]] || { echo "$output"; return 1; }
    [ "$(printf '%s\n' "$output" | grep -c '^NG  ')" = "1" ]
    assert_no_values
    assert_unchanged
}

@test "--check: 権の一覧の頭が無い・空なら、NG にせず「見ていません」と出す" {
    filled_secrets
    for s in 'null' '""' '" , "'; do
        check_with_scopes "$s"
        [ "$status" -eq 0 ] || { echo "$s"; echo "$output"; return 1; }
        [[ "$output" == *"$NO_SCOPE_LINE"* ]] || { echo "$s"; echo "$output"; return 1; }
        [[ "$output" != *"$SCOPE_LINE"* && "$output" != *"NG"* ]] || { echo "$s"; echo "$output"; return 1; }
        [ "$(printf '%s\n' "$output" | grep -c '^OK  ')" = "12" ]
    done
}

@test "--check: 権の一覧の頭に鍵や番号の字が混じっていても、出力に出さない" {
    filled_secrets
    check_with_scopes "\"chat:write,im:history,im:write,users:read,reactions:write,$TOKEN_BOT,$OWNER_ID,$CHANNEL_ID\""
    [ "$status" -eq 1 ] || { echo "$output" | wc -l; return 1; }
    assert_no_values
    [[ "$output" == *"NG  $SCOPE_LINE (余る権: (読めない名),(読めない名),(読めない名))"* ]] || { echo "余る権の行が違う"; return 1; }
}

@test "--check: 比べる相手はアプリの設定の file。設定が変われば答えが変わり、読めなければ NG" {
    filled_secrets
    sed -i 's/^      - reactions:write$/      - reactions:write\n      - files:read/' "$REPO/config/slack-app-manifest.yaml"
    EXTRA=()
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
    [[ "$output" == *"NG  $SCOPE_LINE (足りない権: files:read)"* ]] || { echo "$output"; return 1; }
    printf 'oauth_config: [\n' >"$REPO/config/slack-app-manifest.yaml"
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
    [[ "$output" == *"NG  $SCOPE_LINE (unreadable)"* ]] || { echo "$output"; return 1; }
    printf 'display_information: {name: x}\n' >"$REPO/config/slack-app-manifest.yaml"
    run term_env bash "$SCRIPT" --check
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
    [[ "$output" == *"NG  $SCOPE_LINE (no_bot_scopes)"* ]] || { echo "$output"; return 1; }
}

# クリップボードの替え玉。$1=0 なら $T/clip に受け、1 なら写せない
fake_clip() {
    if [ "$1" -eq 0 ]; then
        printf '#!/bin/sh\ncat >"%s"\n' "$T/clip" >"$T/bin/clip.exe"
    else
        printf '#!/bin/sh\nexit 1\n' >"$T/bin/clip.exe"
    fi
    chmod +x "$T/bin/clip.exe"
    RUN_PATH="$T/bin:$PATH"
    EXTRA=(SHOGUN_SECRETS_FILE="$T/no-such-file")
}
# $1=出た JSON の file $2=正本の YAML。中身と key の順が同じ・字下げ 2・ASCII だけ・注が無い
assert_same_as_yaml() {
    "$PROJECT_ROOT/.venv/bin/python3" - "$1" "$2" <<'PY'
import json, sys, yaml
text = open(sys.argv[1], "rb").read().decode("ascii")  # ASCII でなければここで落ちる
source = yaml.safe_load(open(sys.argv[2], encoding="utf-8"))
got = json.loads(text)
assert got == source, "中身が違う"
assert json.dumps(got) == json.dumps(source), "key の順が違う"
assert text == json.dumps(source, indent=2) + "\n", "字下げ 2 の形でない"
assert not [line for line in text.splitlines() if line.lstrip().startswith("#")], "注が残っている"
PY
}

@test "--copy-manifest: YAML と同じ中身の JSON(字下げ 2・ASCII だけ)を写し、設定の file は読まない" {
    local which name
    fake_clip 0
    for which in "" trial; do
        name="shogun${which:+-$which}"
        run term_env bash "$SCRIPT" --copy-manifest $which
        [ "$status" -eq 0 ] || { echo "$output"; return 1; }
        [ "$output" = "アプリ $name の設定を、クリップボードに写しました。ブラウザの JSON の欄で、全部を消してから Ctrl+V で貼ってください。" ] || { echo "$output"; return 1; }
        assert_same_as_yaml "$T/clip" "$REPO/config/slack${which:+-$which}-app-manifest.yaml"
    done
}

@test "--copy-manifest: 正本に ASCII でない字が在っても、写す JSON は ASCII だけ" {
    fake_clip 0
    sed -i 's/^  description: .*/  description: 持ち主の窓口/' "$REPO/config/slack-app-manifest.yaml"
    run term_env bash "$SCRIPT" --copy-manifest
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    assert_same_as_yaml "$T/clip" "$REPO/config/slack-app-manifest.yaml"
}

@test "--copy-manifest: 写せない時は、--- の間に同じ JSON を出す(trial も)" {
    local which
    fake_clip 1
    for which in "" trial; do
        run term_env bash "$SCRIPT" --copy-manifest $which
        [ "$status" -eq 0 ] || { echo "$output"; return 1; }
        [ "$(printf '%s\n' "$output" | head -n 1)" = "クリップボードに写せないので、下に出します。--- の間の行を全部コピーしてください。" ] || { echo "$output"; return 1; }
        [ "$(printf '%s\n' "$output" | sed -n 2p)" = "---" ]
        [ "$(printf '%s\n' "$output" | tail -n 1)" = "---" ]
        [ "$(printf '%s\n' "$output" | grep -c -x -e '---')" = "2" ]
        printf '%s\n' "$output" | sed '1,2d;$d' >"$T/shown"
        assert_same_as_yaml "$T/shown" "$REPO/config/slack${which:+-$which}-app-manifest.yaml"
    done
}

# 何も写さず・出さず、訳の 1 行だけで非 0。$1=訳に在る字
assert_manifest_stops() {
    local which
    for which in "" trial; do
        run term_env bash "$SCRIPT" --copy-manifest $which
        [ "$status" -ne 0 ] || { echo "$output"; return 1; }
        [ "$(printf '%s\n' "$output" | wc -l)" = "1" ] || { echo "$output"; return 1; }
        [[ "$output" == "止めました: "*"$1"*"アプリの設定を出せません"* ]] || { echo "$output"; return 1; }
        [ ! -e "$T/clip" ] || { echo "クリップボードに半端な物が写った"; return 1; }
    done
}

@test "--copy-manifest: PyYAML が読めない時は、訳を 1 行出して非 0。何も写さない" {
    fake_clip 0
    # 道具が選ぶ python を、部品の置き場を読まない (-S) 替え玉にする
    mkdir -p "$REPO/.venv/bin"
    printf '#!/bin/sh\nexec "%s" -S "$@"\n' "$(command -v python3)" >"$REPO/.venv/bin/python3"
    chmod +x "$REPO/.venv/bin/python3"
    run "$REPO/.venv/bin/python3" -I -c 'import yaml'
    [ "$status" -ne 0 ]
    assert_manifest_stops "PyYAML"
}

@test "--copy-manifest: YAML が崩れている・空・JSON にできない値の時は、訳を 1 行出して非 0" {
    local body
    fake_clip 0
    for body in 'display_information: [\n' '' 'a: 2027-01-01\n' '- just\n- a list\n' 'a: .nan\n'; do
        printf -- "$body" >"$REPO/config/slack-app-manifest.yaml"
        cp "$REPO/config/slack-app-manifest.yaml" "$REPO/config/slack-trial-app-manifest.yaml"
        assert_manifest_stops "YAML が崩れている"
    done
}

@test "--remove-hint: 漏れた時にする事を出すだけで、設定の file を読まない" {
    EXTRA=(SHOGUN_SECRETS_FILE="$T/no-such-file" TMUX=/tmp/x,1,0)
    run term_env bash "$SCRIPT" --remove-hint
    [ "$status" -eq 0 ]
    [[ "$output" == *"Delete App"* ]]
    [[ "$output" == *"--renew"* ]]
    [ -z "$(calls)" ]
}

@test "secrets.env.sample: 5 つの鍵名が値なしで在る" {
    for k in SLACK_BOT_TOKEN SLACK_APP_TOKEN SLACK_OWNER_USER_ID SLACK_TEAM_ID SLACK_CHANNEL_ID; do
        [ "$(grep -cx "$k=" "$PROJECT_ROOT/config/secrets.env.sample")" = "1" ]
    done
}

# ---------------------------------------------------------------- 公開の関門

@test "pre-push の秘匿値の照らしは、足した鍵と番号も拾う(git に出さない)" {
    full_steps ""
    run tty_run
    [ "$status" -eq 0 ]
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    W="$T/work"
    git init -q -b main "$W"
    git -C "$W" config user.email t@example.com
    git -C "$W" config user.name t
    echo base >"$W/base.txt"
    git -C "$W" add base.txt
    git -C "$W" commit -q -m base
    zero=0000000000000000000000000000000000000000
    hook="$PROJECT_ROOT/scripts/githooks/common/pre-push"
    run_hook() { (cd "$W" && SHOGUN_SECRETS_FILE="$SECRETS" bash "$hook" origin "$T/remote.git" <<<"refs/heads/main $1 refs/heads/main $zero" 2>&1); }
    # 正の対照: 値を含まない commit は通る
    run run_hook "$(git -C "$W" rev-parse HEAD)"
    [ "$status" -eq 0 ]
    local key i=0
    for key in SLACK_BOT_TOKEN SLACK_APP_TOKEN SLACK_OWNER_USER_ID SLACK_TEAM_ID SLACK_CHANNEL_ID; do
        i=$((i + 1))
        get_key "$key" >"$W/leak.txt"
        git -C "$W" add leak.txt
        git -C "$W" commit -q -m "leak $i"
        run run_hook "$(git -C "$W" rev-parse HEAD)"
        [ "$status" -ne 0 ]
        [[ "$output" == *"$key"* ]]
        assert_no_values
    done
}
