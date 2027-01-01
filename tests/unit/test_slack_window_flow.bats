#!/usr/bin/env bats
# test_slack_window_flow.bats — Slack の窓口の端から端までの試験 (cmd_556)
#
# 偽の Slack(tests/helpers/fake_slack.py・127.0.0.1)を相手に、slack_bridge.py を本当に起こし、
# slack_intake.py・slack_post.py・scripts/ntfy.sh・scripts/lord_reports.sh の本物を、使い捨ての木の
# 台帳と受け箱の上で通す。本物の Slack・本陣の queue/ と logs/・本物の秘密の file には触れない。
#
# 公式の部品(slack_sdk)は本物を使う: SLACK_VENV_DIR か <repo>/.venv-slack。どちらにも無ければ、飛ばさずに落ちる
# (bash scripts/slack_env_setup.sh を打つ)。
#
# 知らせ(ntfy)は NTFY_DRY_RUN=1 で logs/ntfy.log に残る行を見る。両方へ出るかを見る 2 本だけは、
# 偽の curl を PATH の頭に置いた呼びに限って NTFY_DRY_RUN を外す(宛先も偽)。

SRC="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"

setup_file() {
    export FLOW_VENV="${SLACK_VENV_DIR:-$SRC/.venv-slack}"
    if ! compgen -G "$FLOW_VENV/lib/python*/site-packages/slack_sdk/socket_mode" > /dev/null; then
        echo "公式の部品が無い: $FLOW_VENV — bash scripts/slack_env_setup.sh を打つ" >&2
        return 1
    fi
}

setup() {
    W="$BATS_TEST_TMPDIR/w"
    D="$BATS_TEST_TMPDIR/slack"
    BRIDGE=""
    FAKE="$SRC/tests/helpers/fake_slack.py"
    mkdir -p "$W"/{config,lib,logs,home,bin,curl,queue/inbox,queue/archive,scripts/githooks/common}
    cp "$SRC"/scripts/{slack_api.py,slack_bridge.py,slack_intake.py,slack_post.py,ntfy.sh,lord_reports.sh} "$W/scripts/"
    cp "$SRC/scripts/githooks/common/leak_gate.py" "$W/scripts/githooks/common/"
    cp "$SRC"/lib/*.sh "$W/lib/"
    ln -s "$SRC/.venv" "$W/.venv"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/logs/karo_letters"\n' "$W" > "$W/scripts/inbox_write.sh"
    printf 'messages: []\n' > "$W/queue/inbox/shogun.yaml"
    printf 'zzcorpname\n' > "$W/words"
    set_flags on on off

    python3 -B "$FAKE" serve --dir "$D" 3>&- > "$BATS_TEST_TMPDIR/fake.out" 2>&1 &
    FAKE_PID=$!
    python3 -B "$FAKE" wait --dir "$D"
    python3 -B "$FAKE" secrets "$D/secrets.env"
    printf 'NTFY_TOPIC=dummy-topic-for-test\n' >> "$D/secrets.env"

    export HOME="$W/home"
    export SLACK_TEST=1 NTFY_DRY_RUN=1 SLACK_TEST_SLEEP_SCALE=0 SLACK_TEST_TIMEOUT=3
    export SLACK_API_BASE="$(cat "$D/base_url")"
    export SHOGUN_SECRETS_FILE="$D/secrets.env"
    export SHOGUN_LEAK_WORDS_FILE="$W/words"
    # 境 v1.7: 受け箱と状態の置き場は、試験では必ず環境変数で指す
    export SLACK_STATE_DIR="$W/logs/slack" SLACK_QUEUE_DIR="$W/queue"
    export SLACK_VENV_DIR="$FLOW_VENV" SLACK_FLOW_HELPERS="$SRC/tests/helpers"
    export SLACK_POST_GAP=0 SLACK_CALL_TIMEOUT=3 SLACK_INTAKE_LOCK_STALE=1
    export SLACK_BRIDGE_TUNE="$TUNE_FAST"
    unset SLACK_SETTINGS_FILE SLACK_THREADS_FILE SLACK_LOG_DIR SLACK_LEDGER SLACK_NOW
    unset SLACK_INBOX_WRITE SLACK_NTFY_CMD SLACK_INTAKE_CRASH LORD_REPORTS_FILE LORD_REPORTS_CMD
    unset __PREFLIGHT_TESTING__ __INBOX_WATCHER_TESTING__
}

# 待ちの秒を縮めた物(本体の値は slack_bridge.py の DEFAULTS)
TUNE_FAST='{"tick":0.1,"idle":0.3,"flag_every":0.3,"min_gap":1.0,"periodic":3600,"ping_interval":0.3,
"echo_wait":1.5,"hello_wait":3,"stall_notify":4,"stable":3,"healthy":0.5,"missed_head":0.5,
"missed_tail":0.5,"send_every":0.3,"drain_every":0.3,"notify_retry":0.5,"warning_gap":0.2,"extra_wait":1}'

teardown() {
    stop_bridge
    ctl stop > /dev/null 2>&1 || true
    wait "$FAKE_PID" 2>/dev/null || true
}

# ── 道具 ──

set_flags() { # $1=send $2=receive $3=main
    printf 'features:\n  slack_send: %s\n  slack_receive: %s\n  slack_main: %s\n' "$1" "$2" "$3" \
        > "$W/config/settings.yaml"
}

ctl() { python3 -B "$FAKE" ctl --dir "$D" "$@"; }

start_bridge() {
    ( cd "$W" && exec "$W/.venv/bin/python3" "$W/scripts/slack_bridge.py" run >> "$W/bridge.out" 2>&1 3>&- ) &
    BRIDGE=$!
}

stop_bridge() {
    [ -n "${BRIDGE:-}" ] || return 0
    kill "$BRIDGE" 2>/dev/null || true
    wait "$BRIDGE" 2>/dev/null || true
    BRIDGE=""
}

wait_for() { # $1=条件 $2=上限の秒(既定 15)
    local i
    for i in $(seq 1 $((${2:-15} * 10))); do
        if eval "$1"; then return 0; fi
        sleep 0.1
    done
    echo "timed out waiting for: $1" >&2
    echo "--- bridge.log" >&2; tail -30 "$W/logs/slack/bridge.log" >&2 || true
    echo "--- intake.log" >&2; tail -10 "$W/logs/slack/intake.log" >&2 || true
    echo "--- post.log" >&2; tail -10 "$W/logs/slack/post.log" >&2 || true
    echo "--- bridge.out" >&2; tail -10 "$W/bridge.out" >&2 || true
    return 1
}

# 偽の Slack の記録を python の式で数える。$1=口 $2=式(rows が中身) $3=口へ渡す JSON
q() {
    ctl "$1" ${3:+"$3"} | python3 -I -c 'import json,sys; rows=json.load(sys.stdin); print(eval(sys.argv[1]))' "$2"
}
ncalls() { q calls 'len(rows)' "{\"method\":\"$1\"}"; }
nopen() { q connections 'sum(1 for c in rows if not c.get("closed"))'; }

# 殿(既定)の投稿。$1=本文 $2=返事の先(空なら新しい投稿) $3=who $4=emit(true/false)。番号を出す
say() {
    local json
    json="$(python3 -I -c 'import json,sys
t, th, who, emit = sys.argv[1:5]
d = {"text": t, "who": who, "emit": emit == "true"}
if th: d["thread_ts"] = th
print(json.dumps(d))' "$1" "${2:-}" "${3:-owner}" "${4:-true}")"
    ctl post "$json" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["ts"])'
}

msg_id() { local s="${1%.*}" f="${1#*.}"; echo "msg_slack_${s}_${f: -6}"; }

# 将軍の受け箱を python の式で読む(m が文の並び)
inbox() {
    "$W/.venv/bin/python3" -c 'import sys,yaml
m = (yaml.safe_load(open(sys.argv[1])) or {}).get("messages") or []
print(eval(sys.argv[2]))' "$W/queue/inbox/shogun.yaml" "$1"
}
count_of() { inbox "sum(1 for x in m if x['id'] == '$(msg_id "$1")')"; }
content_of() { inbox "next(x['content'] for x in m if x['id'] == '$(msg_id "$1")')"; }

lr() { bash "$W/scripts/lord_reports.sh" "$@"; }
ask() { # $@=append の追いの引数。お願いの本文は「A か B」。番号を出す
    printf '試しの支度ができました\nA か B を選んでください\n急ぎではありません\n' |
        lr append --cmd=cmd_556 --kind=decision --close-on=answer --contracts= --stage=other "$@"
}
is_open() { lr open 2>/dev/null | cut -f1 | grep -qFx -- "$1"; }
head_of() { # その件のスレッドの頭の番号(まだなら空)
    python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["threads"][sys.argv[2]]["ts"])
except (OSError, KeyError, ValueError): pass' "$W/queue/slack_threads.json" "$1"
}
asked_of() {
    python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["threads"][sys.argv[2]]["asked_ts"])' \
        "$W/queue/slack_threads.json" "$1"
}
sp() { python3 -I "$W/scripts/slack_post.py" "$@"; }

nreads() { grep -c ' read history=' "$W/logs/slack/bridge.log" 2>/dev/null || true; }

# 受けを起こし、つながって初めの読みが済むまで待つ
up() {
    start_bridge
    wait_for '[ "$(nopen)" -ge 1 ] && [ "$(nreads)" -ge 1 ]'
}

fake_curl() {
    cat > "$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
C="$(dirname "$0")/../curl"
prev=""; body=""
printf '%s\n' "$@" >> "$C/args"
for a in "$@"; do [ "$prev" = "--data-raw" ] && body="$a"; prev="$a"; done
printf '%s\n' "${body//$'\n'/ }" >> "$C/bodies"
[ ! -e "$C/fail" ] || exit 6
echo 200
EOF
    chmod +x "$W/bin/curl"
    : > "$W/curl/bodies"
}

# 抑止を外した ntfy.sh。curl が偽物である事を先に確かめる
ntfy_live() {
    ( cd "$W" && PATH="$W/bin:$PATH" && [ "$(command -v curl)" = "$W/bin/curl" ] &&
        env -u NTFY_DRY_RUN bash "$W/scripts/ntfy.sh" "$@" )
}
ncurl() { wc -l < "$W/curl/bodies"; }
nposts_with() { q messages "sum(1 for x in rows if '$1' in x.get('text',''))"; }

# ── 流れ ──

@test "F-01 殿の投稿は将軍の受け箱に1度だけ渡り、受け取りの印が付き、返事は同じスレッドへ" {
    up
    ts="$(say 'おはよう。今日の様子を教えて')"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    [ "$(inbox "[(x['from'], x['via'], x['type'], x['slack_ref']) for x in m]")" = "[('lord', 'slack', 'lord_message', '$ts')]" ]
    [ "$(content_of "$ts")" = 'おはよう。今日の様子を教えて' ]
    # 同じ文の合図がもう 2 度来る
    ctl emit "{\"ts\":\"$ts\"}" > /dev/null
    ctl emit "{\"ts\":\"$ts\",\"same_envelope\":true}" > /dev/null
    wait_for '[ "$(q acks "len(rows)")" -ge 3 ]'
    wait_for '[ "$(ncalls reactions.add)" -ge 1 ]'
    sleep 1
    [ "$(count_of "$ts")" = 1 ]
    [ "$(ncalls reactions.add)" = 1 ]
    [ "$(q calls 'rows[0]["params"]["timestamp"]' '{"method":"reactions.add"}')" = "$ts" ]
    # 将軍の返事
    printf '順調です' | sp reply --to="$(msg_id "$ts")"
    [ "$(q messages "[x.get('thread_ts') for x in rows if x.get('text') == '順調です']")" = "['$ts']" ]
    # 自分の返事の合図は指示にならない
    sleep 1
    [ "$(inbox 'len(m)')" = 1 ]
}

@test "F-02 ほかの人・bot・アプリの印の在る文は指示にならない。編集は指示にしない" {
    up
    say '別の人の文' '' other > /dev/null
    say 'bot の文' '' bot > /dev/null
    say 'アプリが殿の名で書いた文' '' app_as_owner > /dev/null
    ts="$(say '殿の文')"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    sleep 1
    [ "$(inbox 'len(m)')" = 1 ]
    ctl edit "{\"ts\":\"$ts\",\"text\":\"直した文\"}" > /dev/null
    wait_for '[ "$(inbox "len(m)")" = 2 ]'
    [ "$(inbox "[(x['from'], x['type']) for x in m][1]")" = "('slack_bridge', 'info')" ]
    [ "$(inbox "sum(1 for x in m if '直した文' in x['content'])")" = 0 ]
}

@test "F-03 台帳のお願いはスレッドになり、短い返事で台帳が閉じ、済みの1行が返る" {
    up
    id="$(ask)"
    wait_for '[ -n "$(head_of '"$id"')" ]'
    head="$(head_of "$id")"
    is_open "$id"
    ts="$(say 'A' "$head")"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    [ "$(content_of "$ts")" = "$id 返事: A" ]
    [ "$(inbox "m[0]['ref']")" = "$id" ]
    ! is_open "$id" || false
    [ "$(lr open | wc -l)" = 0 ]
}

@test "F-04 質問・長い返事・台帳の番号を写した問いでは閉じない" {
    up
    id="$(ask)"
    wait_for '[ -n "$(head_of '"$id"')" ]'
    head="$(head_of "$id")"
    q1="$(say 'A はどういう意味ですか?' "$head")"
    q2="$(say "$id はどの件？" "$head")"
    q3="$(say 'A でもよいが、先に様子を見たい' "$head")"
    wait_for '[ "$(inbox "len(m)")" = 3 ]'
    for ts in "$q1" "$q2" "$q3"; do
        [ "$(inbox "next(x['ref'] for x in m if x['id'] == '$(msg_id "$ts")')")" = "$id" ]
    done
    [ "$(inbox "sum(1 for x in m if '$id' in x['content'])")" = 0 ]
    is_open "$id"
    # 対照: 短い返事なら閉じる
    ts="$(say 'B' "$head")"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    ! is_open "$id" || false
}

@test "F-05 将軍が聞き返した後の「はい」では閉じない" {
    up
    id="$(ask)"
    wait_for '[ -n "$(head_of '"$id"')" ]'
    head="$(head_of "$id")"
    printf '念のため、A でよいですか' | sp reply --to="$id"
    ts="$(say 'A' "$head")"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    [ "$(content_of "$ts")" = A ]
    is_open "$id"
}

@test "F-06 頼み直しの後に、古い問いへの返事が遅れて届いても閉じない" {
    up
    old="$(ask)"
    wait_for '[ -n "$(head_of '"$old"')" ]'
    head="$(head_of "$old")"
    stop_bridge
    stale="$(say 'A' "$head" owner false)"
    sleep 0.1
    new="$(ask --supersedes="$old")"
    sp post-pending
    [ "$(head_of "$new")" = "$head" ]
    python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) < float(sys.argv[2]) else 1)' "$stale" "$(asked_of "$new")"
    start_bridge
    wait_for '[ "$(count_of '"$stale"')" = 1 ]'
    [ "$(content_of "$stale")" = A ]
    is_open "$new"
    # 対照: 新しい問いの後の返事は閉じる
    ts="$(say 'B' "$head")"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    [ "$(content_of "$ts")" = "$new 返事: B" ]
    ! is_open "$new" || false
}

# 開いた件と閉じた件のスレッドを 1 本ずつ作る。OPEN_HEAD・DONE_HEAD に頭の番号
two_threads() {
    local done_id open_id ts
    done_id="$(ask)"
    wait_for '[ -n "$(head_of '"$done_id"')" ]'
    DONE_HEAD="$(head_of "$done_id")"
    ts="$(say 'A' "$DONE_HEAD")"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    ! is_open "$done_id" || false
    open_id="$(ask)"
    wait_for '[ -n "$(head_of '"$open_id"')" ]'
    OPEN_HEAD="$(head_of "$open_id")"
}

@test "F-07 受け手を止めている間の3種類の文は、起きた後に漏れなく1度だけ渡る" {
    up
    two_threads
    stop_bridge
    n="$(inbox 'len(m)')"
    a="$(say '止まっている間の新しい投稿' '' owner false)"
    b="$(say '開いた用件への返事?' "$OPEN_HEAD" owner false)"
    c="$(say '閉じた用件への追いの一言' "$DONE_HEAD" owner false)"
    start_bridge
    wait_for '[ "$(inbox "len(m)")" = '"$((n + 3))"' ]'
    for ts in "$a" "$b" "$c"; do [ "$(count_of "$ts")" = 1 ]; done
    # もう 1 度止めて起こしても増えない
    stop_bridge
    before="$(nreads)"
    start_bridge
    wait_for '[ "$(nreads)" -gt '"$before"' ]'
    sleep 0.5
    [ "$(inbox 'len(m)')" = "$((n + 3))" ]
}

@test "F-08 つなぎ直しの間の3種類の文は、つなぎ直した後の読みで漏れなく1度だけ渡る" {
    up
    two_threads
    n="$(inbox 'len(m)')"
    reads="$(nreads)"
    ctl disconnect '{"warning":false}' > /dev/null
    wait_for '[ "$(nopen)" = 0 ]'
    a="$(say '切れた間の新しい投稿' '' owner false)"
    b="$(say '開いた用件への返事?' "$OPEN_HEAD" owner false)"
    c="$(say '閉じた用件への追いの一言' "$DONE_HEAD" owner false)"
    wait_for '[ "$(inbox "len(m)")" = '"$((n + 3))"' ]' 25
    for ts in "$a" "$b" "$c"; do [ "$(count_of "$ts")" = 1 ]; done
    [ "$(nopen)" -ge 1 ]
    [ "$(nreads)" -gt "$reads" ]
}

@test "F-09 切れる予告が来たら、新しいつなぎを先に張り、読み直す" {
    up
    reads="$(nreads)"
    ctl disconnect '{"warning":true,"delay":1.5}' > /dev/null
    wait_for '[ "$(q connections "len(rows)")" -ge 2 ]'
    wait_for '[ "$(nreads)" -gt '"$reads"' ]'
    # 2 本目を開いた刻は、1 本目が閉じた刻より前
    wait_for '[ "$(q connections "bool(rows[0].get(\"closed\"))")" = True ]'
    [ "$(q connections 'rows[1]["opened"] <= rows[0]["closed"]')" = True ]
    ts="$(say 'つなぎ直しの後の文')"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
}

@test "F-22 つながっていない間に直された投稿は、起きた後に「直した」の知らせが1度だけ出る" {
    up
    ts="$(say '直す前の文')"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    stop_bridge
    ctl edit "{\"ts\":\"$ts\",\"text\":\"直した後の文\"}" > /dev/null
    start_bridge
    wait_for '[ "$(inbox "len(m)")" = 2 ]'
    [ "$(inbox "[(x['from'], x['type']) for x in m][1]")" = "('slack_bridge', 'info')" ]
    [ "$(content_of "$ts")" = '直す前の文' ]
    before="$(nreads)"
    stop_bridge
    start_bridge
    wait_for '[ "$(nreads)" -gt '"$before"' ]'
    sleep 0.5
    [ "$(inbox 'len(m)')" = 2 ]
}

# 渡し終える前に落ちる 3 か所
crash_at() { # $1=落ちる所
    up
    stop_bridge
    export SLACK_INTAKE_CRASH="$1"
    start_bridge
    wait_for '[ "$(nopen)" -ge 1 ]'
    ts="$(say '落ちる前の文')"
    wait_for '! kill -0 '"$BRIDGE"' 2>/dev/null'
    local rc=0
    wait "$BRIDGE" || rc=$?
    BRIDGE=""
    [ "$rc" = 70 ]
    unset SLACK_INTAKE_CRASH
    start_bridge
    wait_for '[ "$(count_of '"$ts"')" = 1 ]' 25
    sleep 1.5
    [ "$(count_of "$ts")" = 1 ]
}

@test "F-10 控えに足した直後(受け取りの返事の前)に落ちても、文は消えず1度だけ渡る" { crash_at after_spool; }
@test "F-11 受け箱の錠を取った所で落ちても、文は消えず1度だけ渡る" { crash_at locked; }
@test "F-12 受け箱に書いた直後に落ちても、2度は渡らない" { crash_at after_inbox; }

# ── 読みの回数(刻を早回しする。網の相手は同じ偽の Slack)──

# 本体の Bridge を同じ組み立てで作り、刻だけを差し替えて回す。$1=全体の秒 $2=1 歩の秒 $3=予告つきで切る間(0=切らない)
# 読み(会話の一覧)の刻を、始まりからの秒で 1 行ずつ出す
fast_forward() {
    ( cd "$W" && SLACK_BRIDGE_TUNE='{"drain_inline":true,"ping_interval":0.5}' \
        timeout 100 "$W/.venv/bin/python3" - "$@" 3>&- <<'PY'
import json, os, subprocess, sys, time
sys.path.insert(0, os.path.join(os.getcwd(), "scripts"))
import slack_bridge

total, step, cut = (float(x) for x in sys.argv[1:4])
bridge = slack_bridge.build()


class Clock:
    t = time.time()

    def now(self):
        return self.t


bridge.clock = clock = Clock()
start = clock.t
reads = []
original = bridge.api.call


def recording(method, params=None, **kw):
    if method == "conversations.history":
        reads.append(clock.t - start)
    return original(method, params, **kw)


bridge.api.call = recording
fake = [sys.executable, "-B", os.path.join(os.environ["SLACK_FLOW_HELPERS"], "fake_slack.py"),
        "ctl", "--dir", sys.argv[4]]


def settle():
    end = time.monotonic() + 5
    bridge.tick()
    while bridge.transport is not None and bridge.connected_since is None and time.monotonic() < end:
        time.sleep(0.01)
        bridge.tick()


next_cut = start + cut if cut else None
while clock.t - start < total:
    settle()
    if next_cut is not None and clock.t >= next_cut and bridge.transport is not None:
        subprocess.run(fake + ["disconnect", json.dumps({"warning": True, "delay": 0.3})],
                       check=True, stdout=subprocess.DEVNULL)
        end = time.monotonic() + 3
        while bridge.warned is None and time.monotonic() < end:
            time.sleep(0.01)
            bridge.take_events(clock.t)
        next_cut += cut
    clock.t += step
settle()
bridge.close()
for at in reads:
    print(int(round(at)))
PY
    )
}

@test "F-13 何も無い1日は、読みは起きた時と6時間ごとの4回だけ(短い間隔の読みは無い)" {
    reads="$(fast_forward 86000 60 0 "$D")"
    echo "$reads"
    [ "$(wc -l <<< "$reads")" = 4 ]
    python3 -I -c 'import sys
t = [int(x) for x in sys.argv[1].split()]
assert t[0] <= 60 and all(21600 <= b - a <= 21720 for a, b in zip(t, t[1:])), t' "$reads"
    [ "$(ncalls conversations.replies)" = 0 ]
}

@test "F-14 つなぎ直しが続いても、読みは180秒以上あき、1時間に10回を超えたら30分に1回になる" {
    reads="$(fast_forward 7200 30 150 "$D")"
    echo "$reads"
    [ "$(q connections 'len(rows)')" -ge 40 ]
    python3 -I -c 'import sys
t = [int(x) for x in sys.argv[1].split()]
gaps = [b - a for a, b in zip(t, t[1:])]
assert min(gaps) >= 180, gaps
assert max(sum(1 for x in t if s <= x < s + 3600) for s in t) <= 11, t
late = [b - a for a, b in zip(t, t[1:]) if a >= 3600]
assert late and min(late) >= 1800, late
assert len(t) <= 14, t' "$reads"
    grep -q 'read_degraded' "$W/logs/slack/bridge.log"
    [ "$(grep -c 'DRY-RUN (no send) msg=Slack のつなぎ直しが多い' "$W/logs/ntfy.log")" = 1 ]
}

# ── 止まりの見張り ──

ntfy_count() {
    local n
    n="$(grep -c "DRY-RUN (no send) msg=$1" "$W/logs/ntfy.log" 2>/dev/null)" || true
    echo "${n:-0}"
}

@test "F-15 つながって見えて合図が来ない形は、つなぎ直し、直らなければ ntfy で1通。直ったら1通" {
    up
    printf '陣からの知らせ1' | sp notice
    wait_for 'grep -q "\"echo_seen\": true" "$W/logs/slack/bridge_state.json"'
    [ "$(ntfy_count 'Slack からの合図')" = 0 ]
    conns="$(q connections 'len(rows)')"
    ctl silent '{"mode":"pong","future":true}' > /dev/null
    printf '陣からの知らせ2' | sp notice
    wait_for '[ "$(q connections "len(rows)")" -gt '"$conns"' ]'
    wait_for '[ "$(ntfy_count "Slack からの合図")" = 1 ]'
    ctl silent '{"mode":"off"}' > /dev/null
    # 切れている間の投稿には合図が無いので、つながった後の投稿の合図が届くまで書く
    wait_for '{ say "直った後の文" > /dev/null; sleep 1; [ "$(ntfy_count "Slack とのつながりが直りました")" = 1 ]; }' 30
    [ "$(ntfy_count 'Slack からの合図')" = 1 ]
}

@test "F-16 ping に答えなくなった形は、気づいてつなぎ直し、直れば受け続ける" {
    up
    ctl silent '{"mode":"nopong"}' > /dev/null
    wait_for '[ "$(q connections "len(rows)")" -ge 2 ]' 30
    ts="$(say '張り直した後の文')"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]' 20
    grep -q 'connection_lost' "$W/logs/slack/bridge.log"
}

@test "F-17 つながっていた間の文に合図が無かったと読みで分かれば、つなぎ直す" {
    # 同じつなぎの間の読み(本体は 6 時間ごと)を 3 秒ごとに縮める
    export SLACK_BRIDGE_TUNE="${TUNE_FAST/'"periodic":3600'/'"periodic":3'}"
    up
    sleep 1
    ts="$(say '合図の来ない文' '' owner false)"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    wait_for 'grep -q "stall_suspected kind=missed" "$W/logs/slack/bridge.log"'
    wait_for 'grep -q "reconnect_for_stall" "$W/logs/slack/bridge.log"'
}

# ── 急ぎの知らせ・旗・鍵 ──

@test "F-18 急ぎは ntfy と Slack に1つずつ。片方が落ちても、もう片方は出る" {
    fake_curl
    set_flags on on on
    ntfy_live '🚨 急ぎの1'
    wait_for '[ "$(nposts_with "急ぎの1")" = 1 ]'
    [ "$(ncurl)" = 1 ]
    # ふだんの知らせは Slack だけ(段 3)
    ntfy_live '✅ ふだんの知らせ'
    [ "$(nposts_with 'ふだんの知らせ')" = 1 ]
    [ "$(ncurl)" = 1 ]
    # Slack が断る
    ctl respond '{"method":"chat.postMessage","rules":[{"error":"channel_not_found"}]}' > /dev/null
    ntfy_live '🚨 急ぎの2'
    [ "$(ncurl)" = 2 ]
    grep -q '急ぎの2' "$W/curl/bodies"
    # ntfy が落ちる
    touch "$W/curl/fail"
    ntfy_live '🚨 急ぎの3'
    [ "$(nposts_with '急ぎの3')" = 1 ]
    # ふだんの知らせは、Slack が駄目なら ntfy へ
    rm_fail
    ctl respond '{"method":"chat.postMessage","rules":[{"status":500}]}' > /dev/null
    ntfy_live '✅ 落とし所'
    grep -q '落とし所' "$W/curl/bodies"
}
rm_fail() { mv "$W/curl/fail" "$W/curl/fail.used"; }

@test "F-19 お願いの急ぎの知らせは、Slack ではその件のスレッド1つが兼ねる(2つ出ない)" {
    fake_curl
    up
    id="$(ask)"
    # 知らせの字は件の本文に無い字にする(本文と同じ字だと --ref が無くとも同じ件に結ばれ、--ref の働きを見られない)
    ntfy_live "🚨 支度の件で催促しまする" --ref="$id"
    wait_for '[ -n "$(head_of '"$id"')" ]'
    head="$(head_of "$id")"
    wait_for '[ "$(q messages "sum(1 for x in rows if x.get(\"thread_ts\") == \"'"$head"'\" and \"催促\" in x.get(\"text\",\"\"))")" = 1 ]'
    sleep 1.5
    [ "$(ncurl)" = 1 ]
    [ "$(q messages "sum(1 for x in rows if not x.get('thread_ts') or x.get('thread_ts') == x.get('ts'))")" = 1 ]
}

@test "F-20 旗を全部 off にすると今の形へ戻る(ntfy だけ・Slack に触れない)" {
    fake_curl
    up
    set_flags off off off
    wait_for '[ "$(nopen)" = 0 ]'
    sleep 1
    before="$(q calls 'len(rows)')"
    ntfy_live '🚨 off の後の急ぎ'
    ntfy_live '✅ off の後のふだん'
    [ "$(ncurl)" = 2 ]
    id="$(ask)"
    run sp post-pending
    [ "$status" = 4 ]
    say 'off の間の文' '' owner > /dev/null
    sleep 1.5
    [ "$(q calls 'len(rows)')" = "$before" ]
    [ "$(inbox 'len(m)')" = 0 ]
    is_open "$id"
    # 旗だけを戻すと、起こし直さずに動き、off の間の文も渡る
    set_flags on on off
    wait_for '[ "$(inbox "len(m)")" = 1 ]' 20
}

@test "F-21 鍵の値は、どの file・記録・引数にも出ない。記録に本文と利用者の番号を書かない" {
    fake_curl
    up
    id="$(ask)"
    wait_for '[ -n "$(head_of '"$id"')" ]'
    ts="$(say 'body-marker-7931' "$(head_of "$id")")"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    ntfy_live '🚨 鍵の試し'
    ctl respond '{"method":"chat.postMessage","rules":[{"error":"invalid_auth"}]}' > /dev/null
    run sp notice <<< 'x'
    cat "/proc/$BRIDGE/cmdline" > "$W/cmdline"
    stop_bridge
    bot="$(sed -n 's/^SLACK_BOT_TOKEN=//p' "$D/secrets.env")"
    app="$(sed -n 's/^SLACK_APP_TOKEN=//p' "$D/secrets.env")"
    [ "${#bot}" -ge 20 ] && [ "${#app}" -ge 20 ]
    [ -s "$W/curl/args" ] && [ -s "$W/cmdline" ] && [ -s "$W/logs/slack/bridge.log" ]
    run grep -rlaF -e "$bot" -e "$app" "$W/logs" "$W/queue" "$W/curl" "$W/bridge.out" "$W/cmdline" "$D/records.jsonl"
    echo "$output"
    [ "$status" = 1 ]
    # 記録(控え spool だけは本文を持つ)
    run grep -rlaF -e 'body-marker-7931' -e 'U0OWNER001' -e 'D0FAKEDM01' --exclude=spool.jsonl --exclude=sent.jsonl "$W/logs"
    echo "$output"
    [ "$status" = 1 ]
    [ "$(stat -c %a "$W/logs/slack/spool.jsonl")" = 600 ]
    run grep -F 'D0FAKEDM01' "$W/queue/slack_threads.json" "$W/queue/inbox/shogun.yaml"
    [ "$status" = 1 ]
}

# ── 同じ場所に別のアプリの通知(Incoming Webhook)が在る形 ──

# 通知の投稿の形は、公式の見本の 2 つ(docs.slack.dev/reference/events/message/bot_message・2027-01-01 に読んだ):
#   古い形 = subtype bot_message と bot_id が在り、利用者の欄が無い
#   今の形 = bot_id と bot_profile が付く(利用者と app_id の値は試験で置いた物。本物の通知では確かめていない)
HOOK_OLD='{"user":null,"subtype":"bot_message","bot_id":"B0HOOK0001","username":"notice-hook","icons":{}}'
HOOK_NEW='{"user":"U0HOOKBOT1","bot_id":"B0HOOK0001","app_id":"A0HOOK0001","bot_profile":{"id":"B0HOOK0001","app_id":"A0HOOK0001","team_id":"T0FAKETEAM"}}'
# 通知が殿の名で出て、アプリの印だけで見分ける形
HOOK_AS_OWNER='{"bot_id":"B0HOOK0001","app_id":"A0HOOK0001"}'
CH=C0FAKECH01       # 通知のチャンネル
DM=D0FAKEDM01       # 陣のアプリとの 1 対 1 の会話

# 偽の Slack に投稿を置くだけ(合図なし)。$1=会話 $2=本文 $3=足す欄の JSON(省けば殿の投稿)。番号を出す
place() {
    local extra="${3:-}"
    [ -n "$extra" ] || extra='{}'
    ctl post "{\"text\":\"$2\",\"channel\":\"$1\",\"emit\":false,\"extra\":$extra}" |
        python3 -I -c 'import json,sys; print(json.load(sys.stdin)["ts"])'
}
# 置いた投稿の合図を流す(値が null の欄は付けない)。$1=番号 $2=channel_type
signal_of() {
    local envelope
    envelope="$(ctl messages | python3 -I -c 'import json,sys
ts, kind = sys.argv[1:3]
m = next(x for x in json.load(sys.stdin) if x["ts"] == ts)
e = {k: v for k, v in m.items() if k != "deleted" and v is not None}
e.update(event_ts=ts, channel_type=kind)
print(json.dumps({"envelope": {"type": "events_api", "envelope_id": "env-" + ts,
      "payload": {"team_id": "T0FAKETEAM", "type": "event_callback", "event": e}}}))' "$1" "$2")"
    ctl send "$envelope" > /dev/null
}
dropped() { grep -qF -- " rejected_$1 ts=$2 " "$W/logs/slack/intake.log"; } # $1=訳 $2=番号

@test "F-23 同じ場所の通知と殿のチャンネルの文は、合図が届いても指示にならない。知らせは殿の文の時だけ1通" {
    up
    # (イ) 通知がチャンネルに出る (ロ) 通知が 1 対 1 の会話に出る
    c1="$(place "$CH" 'チャンネルの通知 古い形' "$HOOK_OLD")"
    c2="$(place "$CH" 'チャンネルの通知 今の形' "$HOOK_NEW")"
    d1="$(place "$DM" '会話の通知 古い形' "$HOOK_OLD")"
    d2="$(place "$DM" '会話の通知 今の形' "$HOOK_NEW")"
    signal_of "$c1" channel
    signal_of "$c2" channel
    signal_of "$d1" im
    signal_of "$d2" im
    wait_for '[ "$(q acks "len(rows)")" -ge 4 ]'
    dropped subtype "$c1"
    dropped app_mark "$c2"
    dropped subtype "$d1"
    dropped app_mark "$d2"
    [ ! -e "$W/logs/slack/intake_want_stranger" ]      # 通知の投稿では「合わない人」の知らせを出さない
    [ "$(ntfy_count 'Slack の陣との会話に')" = 0 ]
    # (ハ) 殿本人がチャンネルに書く。型も番号も違う形と、番号だけが違う形
    o1="$(place "$CH" '殿がチャンネルに書いた')"
    o2="$(place "$CH" '番号だけが違う')"
    signal_of "$o1" channel
    signal_of "$o2" im
    wait_for '[ "$(q acks "len(rows)")" -ge 6 ]'
    dropped other_channel "$o1"
    dropped other_channel "$o2"
    wait_for '[ "$(ntfy_count "Slack の陣との会話に")" = 1 ]'
    # 対照: 1 対 1 の会話の殿の文は渡る。知らせは 2 通にならない
    ts="$(say '殿の本物の文')"
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    sleep 1
    [ "$(inbox 'len(m)')" = 1 ]
    [ "$(ntfy_count 'Slack の陣との会話に')" = 1 ]
}

@test "F-24 止まっている間の通知と殿のチャンネルの文は、起きた後の読みでも指示にならない。読むのは1対1の会話だけ" {
    up
    stop_bridge
    c1="$(place "$CH" 'チャンネルの通知 古い形' "$HOOK_OLD")"
    c2="$(place "$CH" 'チャンネルの通知 今の形' "$HOOK_NEW")"
    c3="$(place "$CH" '殿がチャンネルに書いた')"
    d1="$(place "$DM" '会話の通知 古い形' "$HOOK_OLD")"
    d2="$(place "$DM" '会話の通知 今の形' "$HOOK_NEW")"
    d3="$(place "$DM" '会話の通知 殿の名' "$HOOK_AS_OWNER")"
    ts="$(say '止まっている間の殿の文' '' owner false)"
    before="$(nreads)"
    start_bridge
    wait_for '[ "$(count_of '"$ts"')" = 1 ]'
    wait_for '[ "$(nreads)" -gt '"$before"' ]'
    sleep 1
    [ "$(inbox 'len(m)')" = 1 ]
    # 1 対 1 の会話の通知は、読みで受け手まで来てから落ちている
    dropped subtype "$d1"
    dropped app_mark "$d2"
    dropped app_mark "$d3"
    # チャンネルは読みの呼び先に無く、その文は受け手まで来ない
    [ "$(q calls 'sorted({x["params"]["channel"] for x in rows})' '{"method":"conversations.history"}')" = "['$DM']" ]
    [ "$(q calls 'sorted({x["params"]["channel"] for x in rows} - {"'"$DM"'"})' '{"method":"conversations.replies"}')" = '[]' ]
    run grep -cF -e "$c1" -e "$c2" -e "$c3" "$W/logs/slack/intake.log" "$W/logs/slack/spool.jsonl"
    echo "$output"
    [ "$status" = 1 ]
    [ "$(ntfy_count 'Slack の陣との会話に')" = 0 ]
    # もう 1 度止めて起こしても、殿の文は 1 度だけ
    stop_bridge
    before="$(nreads)"
    start_bridge
    wait_for '[ "$(nreads)" -gt '"$before"' ]'
    sleep 0.5
    [ "$(inbox 'len(m)')" = 1 ]
    [ "$(count_of "$ts")" = 1 ]
}
