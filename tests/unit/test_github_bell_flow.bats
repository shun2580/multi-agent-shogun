#!/usr/bin/env bats
# test_github_bell_flow.bats — GitHub の呼び鈴の通しの試験 (cmd_554)
#
# 合図 → 受け手(github_bell_listener.sh)→ 読み(owner_events.py)→ 台帳 queue/owner_events.yaml
#   → lord_reports.sh の pending / unread / told → 将軍の見張り役の lord_reports_tick → 合図
# を 1 本でつなぐ。部品の間は差し替えず、本物の script どうしを使い捨ての木の中で呼ぶ。
# 偽物は外との口だけ: curl(ntfy の流れ)・gh-factory(GitHub の返り)・inbox_write.sh・sleep(受け手の間だけ)。
#
# 隔離: script は試験ごとの木($BATS_TEST_TMPDIR/w)へ写して走らせる(queue/・logs/・config/ は木の中)。
#   秘密の設定の file は偽物(SHOGUN_SECRETS_FILE・HOME も木の中)。tmux は専用の使い捨てのサーバだけ。
# 待ちの秒は OWNER_EVENTS_DEBOUNCE・OWNER_EVENTS_MIN_GAP で縮める。読めない時の後の読み直し
# (10・30・60 分後に切り離して走る)は OWNER_EVENTS_RETRY_DELAYS を空にして止める(試験の後に残さない)。

SRC="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
NUDGE='lord_reports を確認'
OWNER='example-owner'

setup() {
    WORK="$BATS_TEST_TMPDIR/w"
    F="$WORK/fake"
    OE_STATE="$WORK/logs/owner_events"
    BELL_STATE="$WORK/logs/github_bell"
    LEDGER="$WORK/queue/owner_events.yaml"
    KEYLOG="$WORK/keys.log"
    PIDS=()
    BELL_TOPIC="dummy-bell-topic-9f8e7d6c5b4a"
    MAIN_TOPIC="dummy-main-topic-0123456789"
    DEBOUNCE=1
    MIN_GAP=1
    CHECK_TIMEOUT=900
    unset LORD_REPORTS_FILE LORD_REPORTS_CMD LORD_REPORTS_NUDGE
    unset "${!OWNER_EVENTS_@}" "${!GITHUB_BELL_@}"

    mkdir -p "$WORK/scripts/factory" "$WORK/lib" "$WORK/config" "$WORK/queue/inbox" "$WORK/queue/tasks" \
             "$WORK/queue/metrics" "$WORK/flags" "$WORK/tmux" "$WORK/logs" "$WORK/bin" "$WORK/home" "$F/gh"
    cp "$SRC"/lib/*.sh "$WORK/lib/"
    local f
    for f in github_bell_listener.sh owner_events.py lord_reports.sh inbox_watcher.sh ntfy.sh ntfy_listener.sh \
             fleet_check.sh; do
        cp "$SRC/scripts/$f" "$WORK/scripts/$f"
    done
    cp "$SRC/scripts/factory/schedule-daily" "$WORK/scripts/factory/schedule-daily"
    ln -s "$SRC/.venv" "$WORK/.venv"
    REAL_TMUX="$(command -v tmux)"

    printf 'NTFY_TOPIC=%s\nGITHUB_BELL_TOPIC=%s\n' "$MAIN_TOPIC" "$BELL_TOPIC" > "$F/secrets.env"
    write_settings on
    cat > "$WORK/config/projects.yaml" <<EOF
projects:
  - id: demo-a
    factory: true
    remote: "https://github.com/$OWNER/demo-a.git"
    approver: "$OWNER"
  - id: demo-b
    factory: true
    remote: "https://github.com/$OWNER/demo-b.git"
    approver: "$OWNER"
  - id: demo-off
    factory: false
    remote: "https://github.com/$OWNER/demo-off.git"
    approver: "$OWNER"
EOF
    : > "$F/curl.calls"
    : > "$F/sleeps"
    : > "$F/stream.bell"
    : > "$F/stream.main"
    : > "$F/stream.unknown"
    : > "$F/gh/calls"
    : > "$F/inbox_write.calls"
    : > "$KEYLOG"
    : > "$WORK/recv.log"
    : > "$WORK/notify.out"
    echo 1 > "$F/hold"
    write_fakes
}

teardown() {
    echo 0 > "$F/hold"
    local pid i
    for pid in "${PIDS[@]}"; do
        kill -- "-$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        # 受け手が起こした子(curl の偽物・流れを読む輪)が居なくなるまで待つ(居る間は試験の dir が片づかぬ)
        for i in $(seq 1 100); do
            ps -e -o pgid= | tr -d ' ' | grep -qFx -- "$pid" || break
            /bin/sleep 0.1
        done
    done
    # 日次の読みが受け手を起こしていた時の後始末(この試験の木の路の物だけ)
    for pid in $(pgrep -f "^bash $WORK/scripts/github_bell_listener\.sh" || true); do
        kill "$pid" 2>/dev/null || true
    done
    # 受け手が裏で起こした読みは、自分で終わるのを待つ
    [ ! -e "$OE_STATE/runner.lock" ] || flock -w 20 "$OE_STATE/runner.lock" true || true
    stop_pane
}

# ── 偽物 ──

write_settings() { # $1 = github_bell の旗
    printf 'features:\n  github_bell: %s\nlord_reports:\n  wake_enabled: true\n  notify_enabled: false\n' "$1" \
        > "$WORK/config/settings.yaml"
}

write_fakes() {
    # 偽の curl: -K の URL で宛先を見分け、その宛先の流れ(stream.<名>)に足された行をそのまま流す
    cat > "$WORK/bin/curl" <<'EOF'
#!/usr/bin/env bash
F="$FLOW_FAKE"
url=""; prev=""
for a in "$@"; do
    [ "$prev" = "-K" ] && url="$(sed -n 's/^url = "\(.*\)"$/\1/p' "$a")"
    prev="$a"
done
case "$url" in
    "https://ntfy.sh/$FLOW_BELL_TOPIC/"*) name=bell ;;
    "https://ntfy.sh/$FLOW_MAIN_TOPIC/"*) name=main ;;
    *) name=unknown ;;
esac
printf '%s\n' "$name" >> "$F/curl.calls"
printf '{"id":"o","time":1,"event":"open","topic":"x"}\n'
n=0; i=0
while [ "$(cat "$F/hold")" = 1 ] && [ "$i" -lt 1200 ]; do
    total="$(wc -l < "$F/stream.$name")"
    if [ "$total" -gt "$n" ]; then sed -n "$((n + 1)),${total}p" "$F/stream.$name" || exit 0; n="$total"; fi
    i=$((i + 1))
    if [ $((i % 5)) -eq 0 ]; then echo '{"id":"k","time":1,"event":"keepalive","topic":"x"}' || exit 0; fi
    /bin/sleep 0.1
done
EOF
    # 受け手の間の待ちだけを縮める(頼まれた秒は sleeps に残す)
    cat > "$WORK/bin/sleep_fast" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$FLOW_FAKE/sleeps"
exec /bin/sleep 0.1
EOF
    mkdir -p "$WORK/bin/listener"
    ln -s "$WORK/bin/sleep_fast" "$WORK/bin/listener/sleep"

    # 偽の gh-factory: gh/<製品>/<種類>.json を HTTP の頭を付けて返す。fail_<製品> があれば 502、
    # gh/sleep があれば 1 回の呼びをその秒だけ遅らせる
    cat > "$WORK/scripts/factory/gh-factory" <<'EOF'
#!/usr/bin/env python3
import email.utils, os, re, sys, time
root = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "..", "fake", "gh")
args = sys.argv[1:]
project, path = args[0], args[-1]
get_only = args[1:-1] == ["api", "--include", "--method", "GET"]
with open(os.path.join(root, "calls"), "a") as handle:
    handle.write("%s\t%s%s\n" % (project, "" if get_only else "NOT-A-GET ", path))
if not get_only:
    sys.exit(9)
if os.path.exists(os.path.join(root, "sleep")):
    with open(os.path.join(root, "sleep")) as handle:
        time.sleep(float(handle.read()))
if os.path.exists(os.path.join(root, "fail_" + project)):
    sys.stderr.write("gh: Bad Gateway (HTTP 502)\n")
    sys.exit(1)
reviews = re.search(r"/pulls/(\d+)/reviews\?", path)
if "/issues/events?" in path:
    name = "events"
elif "/issues/comments?" in path:
    name = "issue_comments"
elif "/pulls/comments?" in path:
    name = "pull_comments"
elif reviews:
    name = "reviews_" + reviews.group(1)
elif "/issues?" in path:
    name = "issues"
else:
    sys.exit(9)
body = "[]"
page = re.search(r"[?&]page=(\d+)", path)
target = os.path.join(root, project, name + ".json")
if (not page or page.group(1) == "1") and os.path.exists(target):
    with open(target) as handle:
        body = handle.read()
sys.stdout.write("HTTP/2.0 200 OK\nDate: %s\n\n%s" % (email.utils.formatdate(usegmt=True), body))
EOF

    # ntfy_listener が将軍を起こす口。呼びを残すだけ
    cat > "$WORK/scripts/inbox_write.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\t%s\t%s\n' "$1" "$3" "$4" >> "$(dirname "${BASH_SOURCE[0]}")/../fake/inbox_write.calls"
EOF

    cat > "$WORK/bin/tmux" <<'EOF'
#!/usr/bin/env bash
case "${TMUX_TMPDIR:-}" in
  "$FLOW_WORK"/*) ;;
  *) echo "tmux shim: REFUSE (TMUX_TMPDIR is not the disposable server)" >&2; exit 97 ;;
esac
if [ -n "${TMUX:-}" ]; then echo "tmux shim: REFUSE (TMUX set)" >&2; exit 97; fi
for a in "$@"; do
    if [ "$a" = "send-keys" ]; then echo KEY >> "$FLOW_WORK/keys.log"; break; fi
done
exec "$FLOW_REAL_TMUX" "$@"
EOF

    # 待機中の将軍の画面を出し、打たれた字を入力欄へ映す。Enter で中身を recv.log へ書く
    cat > "$WORK/echopane.sh" <<'EOF'
#!/usr/bin/env bash
recv="$1"
trap '' INT
stty -echo -icanon -icrnl min 1 2>/dev/null
RULE='────────────────────────────────────────'
draw() {
    printf '\033[2J\033[H⏺ 了解した。タスクを完了した。\n\n%s\n❯ %s\n%s\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n' "$RULE" "$1" "$RULE"
}
buf=""
draw ""
while IFS= read -rsn1 ch; do
    case "$ch" in
        $'\x04') exit 0 ;;
        $'\x15') buf="" ;;
        $'\r'|$'\n'|"") printf '%s\n' "$buf" >> "$recv"; buf="" ;;
        *) buf+="$ch" ;;
    esac
    draw "$buf"
done
EOF
    cat > "$WORK/tick.sh" <<'EOF'
export PATH="$FLOW_WORK/bin:$PATH"
export __INBOX_WATCHER_TESTING__=1
export AGENT_ID=shogun PANE_TARGET=bgt:0.0 CLI_TYPE=claude
export SCRIPT_DIR="$FLOW_WORK"
export INBOX="$FLOW_WORK/queue/inbox/shogun.yaml"
export LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$FLOW_WORK/flags"
export METRICS_FILE="$FLOW_WORK/queue/metrics/shogun_selfwatch.yaml"
export BUSYGUARD_STATE_DIR="$FLOW_WORK/logs/watcher_busy"
export BUSYGUARD_RESUME_GAP_SEC=1000000
export BUSYGUARD_NOTIFY_CMD=/bin/false
export TMUX_TMPDIR="$FLOW_WORK/tmux"
unset TMUX TMUX_PANE LORD_REPORTS_CMD
source "$FLOW_WORK/scripts/inbox_watcher.sh"
set -euo pipefail
lord_reports_tick
echo "TICK_DONE"
EOF
    chmod +x "$WORK/bin/curl" "$WORK/bin/sleep_fast" "$WORK/bin/tmux" "$WORK/scripts/factory/gh-factory" \
             "$WORK/scripts/inbox_write.sh" "$WORK/echopane.sh"
}

# ── 道具 ──

# 部品を呼ぶときの環境(秘密の設定の file は偽物・待ちは短く)
flow_env() {
    env HOME="$WORK/home" SHOGUN_SECRETS_FILE="$F/secrets.env" \
        FLOW_FAKE="$F" FLOW_BELL_TOPIC="$BELL_TOPIC" FLOW_MAIN_TOPIC="$MAIN_TOPIC" \
        OWNER_EVENTS_DEBOUNCE="$DEBOUNCE" OWNER_EVENTS_MIN_GAP="$MIN_GAP" OWNER_EVENTS_RETRY_DELAYS= "$@"
}

# 受け手は setsid で process の組を分け、teardown で子ごと止める。
# 間の shell を全部 exec でつなぐので、$! がそのまま組の番号になる
start_listener_of() { # $1 = script 名  $2 = stderr を書く file
    (
        exec env HOME="$WORK/home" SHOGUN_SECRETS_FILE="$F/secrets.env" PATH="$WORK/bin/listener:$WORK/bin:$PATH" \
            FLOW_FAKE="$F" FLOW_BELL_TOPIC="$BELL_TOPIC" FLOW_MAIN_TOPIC="$MAIN_TOPIC" \
            OWNER_EVENTS_DEBOUNCE="$DEBOUNCE" OWNER_EVENTS_MIN_GAP="$MIN_GAP" OWNER_EVENTS_RETRY_DELAYS= \
            GITHUB_BELL_CHECK_TIMEOUT="$CHECK_TIMEOUT" \
            setsid bash "$WORK/scripts/$1" >> "$F/$2" 2>&1 3>&-
    ) &
    PIDS+=($!)
}
start_bell() { start_listener_of github_bell_listener.sh bell.stderr; }
start_main_listener() { start_listener_of ntfy_listener.sh main.stderr; }

oe() { flow_env "$WORK/.venv/bin/python3" "$WORK/scripts/owner_events.py" "$@"; }
lr() { flow_env bash "$WORK/scripts/lord_reports.sh" "$@"; }

# 日次の読み: schedule-daily の 1 周期を、その日の昼の刻で打つ(読みは裏で走るので、終わりの行を待つ)
daily() { # $1 = 日付
    local log="$WORK/logs/schedule_daily/schedule_daily.log" before
    before="$(grep -c 'owner-events sync finished' "$log" 2>/dev/null || true)"
    flow_env PATH="$WORK/bin:$PATH" SCHEDULE_DAILY_NOW="$1 12:00" bash "$WORK/scripts/factory/schedule-daily" --tick \
        >> "$F/daily.out" 2>&1
    wait_for '[ "$(grep -c "owner-events sync finished" "'"$log"'" 2>/dev/null || true)" -gt '"${before:-0}"' ]'
    grep 'owner-events sync finished' "$log" | tail -1 | grep -q 'rc=0$'
}

# 合図を 1 つ流す(GitHub の Webhook が鳴らした形)
ring() { printf '{"id":"s%s","time":1,"event":"poll_request","topic":"x"}\n' "$1" >> "$F/stream.bell"; }

wait_for() { # $1 = 条件  $2 = 上限の秒(既定 30)
    local i
    for i in $(seq 1 $((${2:-30} * 10))); do
        if eval "$1"; then return 0; fi
        /bin/sleep 0.1
    done
    echo "timed out waiting for: $1" >&2
    return 1
}

gh_total() { wc -l < "$F/gh/calls"; }
# 読みの回数(1 回の読みは、製品ごとに issues/events の 1 頁目を 1 回引く)
reads_of() { grep -c -P "^$1\trepos/$OWNER/$1/issues/events\?.*&page=1$" "$F/gh/calls" || true; }
signals_of() { cut -f2 "$BELL_STATE/signals.tsv" 2>/dev/null | grep -cFx -- "$1" || true; }

reader_idle() {
    [ -z "$(ls "$OE_STATE/marks" 2>/dev/null)" ] || return 1
    [ ! -e "$OE_STATE/runner.lock" ] || flock -n "$OE_STATE/runner.lock" true
}

# 読みが止まって 3 秒(間の 1 秒と待ちの 1 秒より長い)何も引かれないのを待つ
settle() {
    local i still=0 last=-1 now
    for i in $(seq 1 600); do
        now="$(gh_total)"
        if reader_idle && [ "$now" = "$last" ]; then
            still=$((still + 1))
            [ "$still" -lt $((${1:-3} * 10)) ] || return 0
        else
            still=0
        fi
        last="$now"
        /bin/sleep 0.1
    done
    echo "reader did not settle" >&2
    return 1
}

# 旗 on で受け手を起こし、初めの読み(それまでの物を既知とする読み)が済むまで待つ
baseline() {
    start_bell
    wait_for '[ "$(signals_of connected)" -ge 1 ]'
    wait_for '[ "$(reads_of demo-a)" -ge 1 ] && [ "$(reads_of demo-b)" -ge 1 ]'
    settle
    [ "$(ledger_count)" -eq 0 ]
}

ledger_count() { # [$1 = kind]
    [ -e "$LEDGER" ] || { echo 0; return 0; }
    "$WORK/.venv/bin/python3" -c '
import sys, yaml
events = (yaml.safe_load(open(sys.argv[1], encoding="utf-8")) or {}).get("events") or []
print(sum(1 for e in events if not sys.argv[2] or e.get("kind") == sys.argv[2]))' "$LEDGER" "${1:-}"
}

# 殿が approved を付けた物(と、他人が付けた物 1 つ)を GitHub の返りに置く
put_approved() { # $1 = 製品  $2 = イシューの番号
    mkdir -p "$F/gh/$1"
    "$WORK/.venv/bin/python3" - "$F/gh/$1/events.json" "$OWNER" "$1" "$2" <<'EOF'
import json, sys, time
path, owner, project, number = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
def event(ident, login, n):
    return {"id": ident, "event": "labeled", "created_at": at, "label": {"name": "approved"},
            "actor": {"login": login, "type": "User"}, "performed_via_github_app": None,
            "issue": {"number": n, "html_url": "https://github.com/%s/%s/issues/%d" % (owner, project, n)}}
with open(path, "w") as handle:
    json.dump([event(1000 + number, owner, number), event(5000 + number, "someone-else", number + 1)], handle)
EOF
}

start_pane() {
    iso_tmux new-session -d -s bgt -x 200 -y 50 "bash $WORK/echopane.sh $WORK/recv.log"
    iso_tmux set-option -p -t bgt:0.0 @agent_cli claude
    local i
    for i in $(seq 1 40); do
        iso_tmux capture-pane -t bgt:0.0 -p 2>/dev/null | grep -q '❯' && return 0
        /bin/sleep 0.25
    done
    return 1
}

iso_tmux() { env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$WORK/tmux" "$REAL_TMUX" "$@"; }

stop_pane() {
    iso_tmux list-sessions >/dev/null 2>&1 || return 0
    iso_tmux send-keys -t bgt:0.0 C-d C-d 2>/dev/null || true
    local i
    for i in $(seq 1 20); do
        iso_tmux list-sessions >/dev/null 2>&1 || break
        /bin/sleep 0.25
    done
}

# 将軍の見張り役の 1 周期(新しい process で lord_reports_tick を 1 回)
tick() {
    run flow_env FLOW_WORK="$WORK" FLOW_REAL_TMUX="$REAL_TMUX" bash "$WORK/tick.sh"
    printf '%s\n' "$output" >> "$F/ticks.log"
    [[ "$output" == *TICK_DONE* ]] || { printf '%s\n' "$output" >&2; return 1; }
}
keys() { wc -l < "$KEYLOG"; }
nudges() { grep -cFx -- "$NUDGE" "$WORK/recv.log" || true; }
pending_oe() { lr pending | grep -E $'^oe_[A-Za-z0-9_]+\t[0-9]+$' | cut -f1; }

# ═══════════════════════════════════════════════════════════════

@test "BELL-F-001: one signal -> one read -> one entry -> pending, one nudge, unread text, told removes it" {
    start_pane
    baseline
    local a b
    a="$(reads_of demo-a)" b="$(reads_of demo-b)"
    put_approved demo-b 7
    ring 1
    wait_for '[ "$(ledger_count)" -ge 1 ]'
    settle
    [ "$(signals_of signal)" -eq 1 ]
    [ "$(reads_of demo-a)" -eq $((a + 1)) ]
    [ "$(reads_of demo-b)" -eq $((b + 1)) ]
    ! grep -q 'demo-off' "$F/gh/calls" || false
    ! grep -q 'NOT-A-GET' "$F/gh/calls" || false
    [ "$(ledger_count)" -eq 1 ]
    [ "$(ledger_count approved_added)" -eq 1 ]

    local id
    id="$(pending_oe)"
    [ "$(printf '%s\n' "$id" | grep -c .)" -eq 1 ]

    tick
    [ "$(nudges)" -eq 1 ]
    local after_first
    after_first="$(keys)"
    tick
    [ "$(nudges)" -eq 1 ]
    [ "$(keys)" -eq "$after_first" ]

    run lr unread
    [ "$status" -eq 0 ]
    [[ "$output" == *"$id"* ]]
    [[ "$output" == *"approved を付けた"* ]]
    [[ "$output" == *"demo-b"* ]]
    [[ "$output" == *"#7"* ]]
    [[ "$output" == *"https://github.com/$OWNER/demo-b/issues/7"* ]]
    [[ "$output" != *"someone-else"* ]]

    run lr told "$id"
    [ "$status" -eq 0 ]
    [ -z "$(pending_oe)" ]
    run lr unread
    [ "$status" -eq 0 ]
    [[ "$output" != *"$id"* ]]
    tick
    [ "$(nudges)" -eq 1 ]
    [ "$(keys)" -eq "$after_first" ]
    ! grep -q "lr_woke_$id=" "$WORK/logs/watcher_busy/shogun.state" || false

    # 合図から将軍までの道は inbox を通らない
    [ ! -s "$F/inbox_write.calls" ]
    [ ! -e "$WORK/queue/inbox/shogun.yaml" ]
    ! grep -rq -e "$BELL_TOPIC" -e "$MAIN_TOPIC" "$WORK/logs" "$WORK/queue" || false
}

@test "BELL-F-002: five signals in a row are folded into one or two reads and the action is told once" {
    DEBOUNCE=2
    baseline
    local a
    a="$(reads_of demo-a)"
    put_approved demo-a 3
    local n
    for n in 1 2 3 4 5; do
        ring "$n"
        /bin/sleep 0.2
    done
    wait_for '[ "$(signals_of signal)" -eq 5 ]'
    wait_for '[ "$(ledger_count)" -ge 1 ]'
    settle 5
    local read_count=$(($(reads_of demo-a) - a))
    echo "reads=$read_count"
    [ "$read_count" -ge 1 ]
    [ "$read_count" -le 2 ]
    [ "$(ledger_count)" -eq 1 ]
    [ "$(pending_oe | grep -c .)" -eq 1 ]
}

@test "BELL-F-003: a lost signal is picked up by the daily read of schedule-daily and is not told twice" {
    start_pane
    baseline
    put_approved demo-a 4
    settle
    [ "$(ledger_count)" -eq 0 ]

    daily 2026-01-01
    [ "$(ledger_count)" -eq 1 ]
    grep -q 'source: daily' "$LEDGER"
    # 日次は受け手が居るかも見る。居るので 2 本目は起こさない
    grep -q 'github_bell_listener は稼働中' "$WORK/logs/schedule_daily/schedule_daily.log"
    local id
    id="$(pending_oe)"
    [ -n "$id" ]
    tick
    [ "$(nudges)" -eq 1 ]

    local a
    a="$(reads_of demo-a)"
    daily 2026-01-02
    [ "$(reads_of demo-a)" -gt "$a" ]
    a="$(reads_of demo-a)"
    ring late
    wait_for '[ "$(reads_of demo-a)" -gt '"$a"' ]'
    settle
    [ "$(ledger_count)" -eq 1 ]
    [ "$(pending_oe)" = "$id" ]
    tick
    [ "$(nudges)" -eq 1 ]

    lr told "$id"
    a="$(reads_of demo-a)"
    daily 2026-01-03
    [ "$(reads_of demo-a)" -gt "$a" ]
    [ "$(ledger_count)" -eq 1 ]
    [ -z "$(pending_oe)" ]
}

@test "BELL-F-004: with the flag off nothing connects, nothing is read and the shogun is not nudged" {
    write_settings off
    put_approved demo-a 5
    start_pane
    start_bell
    wait_for '[ "$(grep -cFx 60 "$F/sleeps")" -ge 3 ]'
    ring 1
    oe request --source=github_bell
    oe sync --source=boot
    daily 2026-01-01
    [ ! -s "$F/curl.calls" ]
    [ "$(gh_total)" -eq 0 ]
    [ ! -e "$LEDGER" ]
    run lr pending
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    tick
    [ "$(keys)" -eq 0 ]
}

@test "BELL-F-005: a text posted to the new topic never enters queue/ntfy_inbox.yaml" {
    start_main_listener
    baseline
    wait_for 'grep -qFx main "$F/curl.calls"'
    printf '{"id":"bellmsg1","time":1,"event":"message","topic":"x","message":"BELLTEXT do this now"}\n' >> "$F/stream.bell"
    printf '{"id":"mainmsg1","time":1,"event":"message","topic":"x","message":"MAINTEXT from the lord"}\n' >> "$F/stream.main"
    # 対照: 指示の宛先の文は入る。呼び鈴の文は受け手に届き、合図としてだけ扱われる
    wait_for 'grep -q MAINTEXT "$WORK/queue/ntfy_inbox.yaml"'
    wait_for '[ "$(signals_of odd)" -eq 1 ]'
    settle
    ! grep -q BELLTEXT "$WORK/queue/ntfy_inbox.yaml" || false
    ! grep -rq BELLTEXT "$WORK/queue" "$WORK/logs" "$F/bell.stderr" "$F/main.stderr" || false
    ! grep -q unknown "$F/curl.calls" || false
    [ "$(grep -c . "$F/inbox_write.calls")" -eq 1 ]
    [ "$(cut -f2 "$F/inbox_write.calls")" = "ntfy_received" ]
}

@test "BELL-F-006: a product that cannot be read gives one unreadable entry, and the others are still read" {
    start_pane
    baseline
    : > "$F/gh/fail_demo-b"
    put_approved demo-a 9
    local a
    a="$(reads_of demo-a)"
    ring 1
    wait_for '[ "$(ledger_count unreadable)" -ge 1 ]'
    settle
    [ "$(ledger_count unreadable)" -eq 1 ]
    [ "$(ledger_count approved_added)" -eq 1 ]

    a="$(reads_of demo-a)"
    ring 2
    wait_for '[ "$(reads_of demo-a)" -gt '"$a"' ]'
    settle
    [ "$(ledger_count unreadable)" -eq 1 ]
    [ "$(ledger_count)" -eq 2 ]

    run lr unread
    [[ "$output" == *"GitHub が読めない"* ]]
    [[ "$output" == *"demo-b"* ]]
    [[ "$output" != *"Bad Gateway"* ]]
    [ "$(pending_oe | grep -c .)" -eq 2 ]
    tick
    [ "$(nudges)" -eq 1 ]
}

# 旗の 1 つの値を A・B・C の 3 つに読ませ、答えを 1 行にする
flag_answers() {
    local a b c
    a="$(SETTINGS="$WORK/config/settings.yaml" bash -c \
        "$(sed -n '/^flag_on() {$/,/^}$/p' "$WORK/scripts/github_bell_listener.sh")"$'\nflag_on && echo on || echo off')"
    b="$(oe status | sed -n 's/^flag: //p')"
    c="$(FC_ROOT="$WORK" bash -c '
        fc_ok() { echo "$2"; }
        fc_start_line() { :; }
        fc_check_daemon() { echo on; }
        '"$(sed -n '/^fc_check_github_bell() {$/,/^}$/p' "$WORK/scripts/fleet_check.sh")"'
        fc_check_github_bell')"
    echo "A=$a B=$b C=$c"
}

flag_case() { # $1 = on|off  $2 = settings.yaml の中身
    printf '%s' "$2" > "$WORK/config/settings.yaml"
    local got
    got="$(flag_answers)"
    [ "$got" = "A=$1 B=$1 C=$1" ] || { printf 'want %s, got %s for %q\n' "$1" "$got" "$2"; bad=1; }
}

@test "BELL-F-007: the receiver, the reader and fleet_check take the same values of the flag as on" {
    local bad=0 v
    local head=$'features:\n  github_bell:'
    for v in ' on' '  on' ' on   # the flag' $' on\t# the flag' ' on ' $' on\r'; do
        flag_case on "$head$v"$'\n'
    done
    for v in ' off' ' true' ' True' ' TRUE' ' yes' ' ON' ' On' ' "on"' " 'on'" '' ' on#x' ' onn' ' on off' \
             ' maybe' ' enforce' ' # on' ' !!str on'; do
        flag_case off "$head$v"$'\n'
    done
    flag_case on $'features:\r\n\r\n  reread_guard: karo\r\n  github_bell: on\r\n'
    flag_case on $'features:\n# a note\n\n  github_bell: on\nlord_reports:\n  wake_enabled: true\n'
    flag_case off $'features:\n  reread_guard: karo\n'
    flag_case off $'features:\n  # github_bell: on\n'
    flag_case off $'other:\n  github_bell: on\n'
    flag_case off $'features:\n  a: 1\nother:\n  github_bell: on\n'
    flag_case off $'github_bell: on\n'
    flag_case off ''
    mv "$WORK/config/settings.yaml" "$WORK/config/settings.yaml.moved"
    [ "$(flag_answers)" = "A=off B=off C=off" ] || { echo "no settings file: $(flag_answers)"; bad=1; }
    [ "$bad" -eq 0 ]
}

@test "BELL-F-008: a reader cut off by the time limit is called again and the last action still arrives" {
    MIN_GAP=6
    CHECK_TIMEOUT=12
    baseline
    /bin/sleep "$MIN_GAP"
    echo 0.3 > "$F/gh/sleep"    # one read takes over two seconds
    local start i
    start="$(gh_total)"
    # ring until the second read of this reader is done: it then holds the lock and waits for the third
    for i in $(seq 1 60); do
        [ $(($(gh_total) - start)) -lt 16 ] || break
        ring "$i"
        /bin/sleep 0.4
    done
    [ $(($(gh_total) - start)) -ge 16 ]
    [ "$(ledger_count)" -eq 0 ]
    put_approved demo-a 7
    ring last
    wait_for '[ "$(ledger_count approved_added)" -ge 1 ]' 40
    grep -q 'checker timed out: request' "$BELL_STATE/listener.log"
    settle 8
    [ "$(ledger_count)" -eq 1 ]
}
