#!/usr/bin/env bats
# test_inbox_watcher_shogun_guard.bats — cmd_321 A1-3(記録)・A2-1(数え直し)・A2-3(30分の知らせ)
#   見張り役(scripts/inbox_watcher.sh)の shogun_inbox_guard_tick を縛る試験。将軍の受信箱は写し($WORK/queue/inbox/shogun.yaml)を使う。
#
# 隔離(lord_reports.bats と同じ決まり): 試験ごとに $BATS_TEST_TMPDIR に使い捨ての木を作り、専用 TMUX_TMPDIR の別 tmux サーバに偽ペインを立てる。
#   生きた陣へは繋がらぬ。tmux ラッパは send-keys を1回ずつ KEYLOG へ記録する。本物の ntfy は送らぬ(BUSYGUARD_NOTIFY_CMD で写しへ)。
#   本物の config/settings.yaml は書き換えぬ(試験は写しに shogun_guard: 節を足す)。時刻は INBOX_WATCHER_TEST_NOW の偽の時刻。
#
# T-SG-A* flag=off / 将軍以外: 数え直し・知らせには入らぬ(記録だけは常に on。将軍以外は何もせぬ)
# T-SG-B* A1-3 記録(読み専用・事象ごと/周期ごと・hash・1日1ファイル・古い日の掃除)
# T-SG-C* A2-1 数え直し(未読1以上で KEY-GATE を通る合図の口へ・殿の字/働き中では送らぬ・最短の間・process_unread に入らぬ)
# T-SG-D* A2-3 30分の知らせ(1通・30分ごと・閉じた時の1行・失敗時の再試行・再起動をまたぐ)
# T-SG-E* 設定の節の読み
# T-SG-S* 送信口は send_wakeup(wk_gate)の1本だけ

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
FX_DIR="$SCRIPT_DIR/tests/fixtures/claude_screens"
NEW_WATCHER="$SCRIPT_DIR/scripts/inbox_watcher.sh"
BASE=1800000000
MIN=60

setup() {
    WORK="$BATS_TEST_TMPDIR/w"
    export WORK
    mkdir -p "$WORK/scripts" "$WORK/lib" "$WORK/config" "$WORK/queue/inbox" "$WORK/queue/tasks" \
             "$WORK/queue/metrics" "$WORK/flags" "$WORK/tmux" "$WORK/logs" "$WORK/bin"
    for f in "$SCRIPT_DIR"/lib/*.sh; do cp -n "$f" "$WORK/lib/" 2>/dev/null || true; done
    cp "$SCRIPT_DIR/scripts/ntfy.sh" "$WORK/scripts/ntfy.sh"
    if [ -f "$SCRIPT_DIR/config/settings.yaml" ]; then
        cp "$SCRIPT_DIR/config/settings.yaml" "$WORK/config/settings.yaml"
    else
        cp "$SCRIPT_DIR/config/settings.yaml.example" "$WORK/config/settings.yaml"
    fi
    # 試験の設定は常に既定(lord_reports の節は一度消す。本物の settings.yaml は触らぬ)
    sed -i '/^shogun_guard:/,/^[A-Za-z_]*:/{/^shogun_guard:/d;/^  /d}' "$WORK/config/settings.yaml"
    ln -s "$SCRIPT_DIR/.venv" "$WORK/.venv"
    REAL_TMUX="$(command -v tmux)"
    export REAL_TMUX
    KEYLOG="$WORK/keys.log"; export KEYLOG
    : > "$KEYLOG"
    : > "$WORK/recv.log"
    : > "$WORK/notify.out"
    : > "$WORK/stub.calls"
    : > "$WORK/pending.txt"
    cp "$NEW_WATCHER" "$WORK/scripts/inbox_watcher.sh"
    chmod +x "$WORK/scripts/inbox_watcher.sh"

    cat > "$WORK/bin/tmux" <<'EOF'
#!/usr/bin/env bash
case "${TMUX_TMPDIR:-}" in
  "$KG_WORK"/*) ;;
  *) echo "keylog tmux shim: REFUSE (TMUX_TMPDIR is not the disposable server)" >&2; exit 97 ;;
esac
if [ -n "${TMUX:-}" ]; then echo "keylog tmux shim: REFUSE (TMUX set)" >&2; exit 97; fi
for a in "$@"; do
  if [ "$a" = "send-keys" ]; then
    enter=0; kinds=""; skip=0
    for b in "$@"; do
      if [ "$skip" = 1 ]; then skip=0; continue; fi
      case "$b" in
        send-keys) ;;
        -t) skip=1 ;;
        -l) kinds="$kinds -l" ;;
        Enter|C-m) enter=1; kinds="$kinds Enter" ;;
        Escape|C-u|C-c|C-d) kinds="$kinds $b" ;;
        *) kinds="$kinds text(${#b})" ;;
      esac
    done
    printf 'KEY\t%s\t%s\n' "$enter" "${kinds# }" >> "$KEYLOG"
    break
  fi
done
exec "$REAL_TMUX" "$@"
EOF
    chmod +x "$WORK/bin/tmux"
    export KG_WORK="$WORK"

    # pgrep の差し替え: 本物の陣の見張り役(同じ受信箱を見る inotifywait)を『自分で見張る将軍』と誤認せぬため、既定は『見つからぬ』。
    #   $WORK/selfwatch があるときだけ pid 1(別の pgid)を返し、self-watch ありの画面を再現する。
    cat > "$WORK/bin/pgrep" <<'EOF2'
#!/usr/bin/env bash
if [ -e "$KG_WORK/selfwatch" ]; then echo 1; exit 0; fi
exit 1
EOF2
    chmod +x "$WORK/bin/pgrep"

    # 偽ペイン(keygate.bats と同じ形): 画面を作り、受け取った入力を recv.log へ追記する
    cat > "$WORK/fakepane.sh" <<'EOF'
#!/usr/bin/env bash
mode="$1"; recv="$2"; fxdir="${3:-}"
trap '' INT
stty -echo 2>/dev/null
RULE='────────────────────────────────────────'
case "$mode" in
  idle)       printf '⏺ 了解した。タスクを完了した。\n\n%s\n❯ \n%s\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n' "$RULE" "$RULE" ;;
  working)    printf '⏺ Bash(sleep 100)\n  ⎿  Running…\n\n✻ Cogitating… (12s · ↓ 1.2k tokens · esc to interrupt)\n\n%s\n❯ \n%s\n  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt\n' "$RULE" "$RULE" ;;
  typing)     printf '%s\n❯ hello wor\n%s\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n' "$RULE" "$RULE" ;;
  noprompt)   printf 'unexpected full-screen pager\n-- lines 1-40/200 (END) --\n' ;;
  nudge_left) printf '%s\n❯ lord_reports を確認\n%s\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n' "$RULE" "$RULE" ;;
  fx_*)       printf '%s' "$(cat "$fxdir/${mode#fx_}.ansi")" ;;
esac
# 待機の画面(idle・fx_idle_*)は、打ち込まれた字を入力欄へ映す偽ペインに引き継ぐ(Enter の直前の確かめが入力欄を読み直すため)
case "$mode" in
  idle|fx_idle_*) exec bash "$(dirname "$0")/echopane.sh" "$recv" ;;
esac
exec cat >> "$recv"
EOF
    chmod +x "$WORK/fakepane.sh"

    # 入力欄へ映す偽ペイン。C-u(\x15)=空に / Enter(\r)=入力欄の中身を recv.log へ書いて空に /
    #   C-g(\x07)=読めぬ画面(pager)へ / C-d(\x04)=終わる。最初の1字を受けるまでは引き継ぎ前の画面のまま。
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
while IFS= read -rsn1 ch; do
    case "$ch" in
        $'\x04') exit 0 ;;
        $'\x15') buf="" ;;
        $'\r'|$'\n'|"") printf '%s\n' "$buf" >> "$recv"; buf="" ;;
        $'\x07') printf '\033[2J\033[Hunexpected full-screen pager\n-- lines 1-40/200 (END) --\n'; continue ;;
        *) buf+="$ch" ;;
    esac
    draw "$buf"
done
EOF
    chmod +x "$WORK/echopane.sh"

    cat > "$WORK/notify_copy.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$(dirname "${BASH_SOURCE[0]}")/notify.out"
EOF
    chmod +x "$WORK/notify_copy.sh"
    # 失敗する ntfy(戻り値 1)。呼ばれた回数を記録する
    cat > "$WORK/notify_fail.sh" <<'EOF'
#!/usr/bin/env bash
printf 'x\n' >> "$(dirname "${BASH_SOURCE[0]}")/notify_fail.calls"
exit 1
EOF
    chmod +x "$WORK/notify_fail.sh"
    : > "$WORK/notify_fail.calls"

    # pending を出す stub(足軽3の lord_reports.sh pending の出力の形をまねる)。呼ばれた回数を記録する。stub.fail があれば失敗する
    cat > "$WORK/lr_stub.sh" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "${BASH_SOURCE[0]}")"
printf '%s\n' "$*" >> "$d/stub.calls"
if [ -e "$d/stub.fail" ]; then exit 3; fi
cat "$d/pending.txt"
EOF
    chmod +x "$WORK/lr_stub.sh"
}

teardown() {
    stop_pane
}

# ── 道具 ──

iso_tmux() { env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$WORK/tmux" "$REAL_TMUX" "$@"; }

start_pane() {
    iso_tmux new-session -d -s bgt -x 200 -y 50 "bash $WORK/fakepane.sh $1 $WORK/recv.log $FX_DIR"
    iso_tmux set-option -p -t bgt:0.0 @agent_cli claude
    local i
    for i in $(seq 1 40); do
        if iso_tmux capture-pane -t bgt:0.0 -p 2>/dev/null | grep -q -E '[^[:space:]]'; then return 0; fi
        sleep 0.25
    done
    return 1
}

stop_pane() {
    if [ -n "${WORK:-}" ] && [ -d "$WORK/tmux" ]; then
        iso_tmux send-keys -t bgt:0.0 C-d C-d 2>/dev/null || true
        local i
        for i in $(seq 1 12); do
            iso_tmux list-sessions >/dev/null 2>&1 || break
            sleep 0.5
        done
    fi
}

# set_sg <recheck> <notify> [分] — 写しの settings.yaml に shogun_guard: 節を足す(既存の節は消す)
set_sg() {
    sed -i '/^shogun_guard:/,/^[A-Za-z_]*:/{/^shogun_guard:/d;/^  /d}' "$WORK/config/settings.yaml"
    {
        echo "shogun_guard:"
        echo "  recheck_enabled: $1"
        echo "  notify_enabled: $2"
        if [ -n "${3:-}" ]; then echo "  notify_after_minutes: $3"; fi
    } >> "$WORK/config/settings.yaml"
}

# set_inbox <id>:<from>:<r|u> ... — 将軍の受信箱(写し)を作る(全体の上書き)
set_inbox() {
    local f="$WORK/queue/inbox/${SG_AGENT:-shogun}.yaml" spec id from st
    {
        echo "messages:"
        for spec in "$@"; do
            id="${spec%%:*}"; spec="${spec#*:}"; from="${spec%%:*}"; st="${spec##*:}"
            echo "- id: $id"
            echo "  from: $from"
            echo "  content: 'content of $id'"
            echo "  timestamp: '2026-11-30T12:00:00'"
            if [ "$st" = r ]; then echo "  read: true"; else echo "  read: false"; fi
        done
    } > "$f"
    if [ "$#" -eq 0 ]; then echo "messages: []" > "$f"; fi
}

write_preamble() {
    cat > "$WORK/preamble.sh" <<'EOF'
export PATH="$KG_WORK/bin:$PATH"
export __INBOX_WATCHER_TESTING__=1
export AGENT_ID="${LR_AGENT:-shogun}"
export PANE_TARGET=bgt:0.0
export CLI_TYPE=claude
export SCRIPT_DIR="$KG_WORK"
export INBOX="$KG_WORK/queue/inbox/${AGENT_ID}.yaml"
export LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$KG_WORK/flags"
export METRICS_FILE="$KG_WORK/queue/metrics/${AGENT_ID}_selfwatch.yaml"
export BUSYGUARD_STATE_DIR="$KG_WORK/logs/watcher_busy"
export BUSYGUARD_NOTIFY_CMD="${KG_NOTIFY_CMD:-$KG_WORK/notify_copy.sh}"
export TMUX_TMPDIR="$KG_WORK/tmux"
unset TMUX TMUX_PANE
source "$KG_WORK/scripts/inbox_watcher.sh"
set -euo pipefail
SLEEP_N=0
sleep() {
    SLEEP_N=$((SLEEP_N + 1))
    # 試験用: 文面を打った直後(2回目の sleep)に、殿が打った・画面が変わった、を再現する(本物の tmux を直に叩く=打鍵の記録に載らぬ)
    if [ "$SLEEP_N" -eq 2 ] && { [ -n "${LR_INJECT_TEXT:-}" ] || [ -n "${LR_INJECT_KEY:-}" ]; }; then
        if [ -n "${LR_INJECT_TEXT:-}" ]; then env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$KG_WORK/tmux" "$REAL_TMUX" send-keys -t bgt:0.0 -l "$LR_INJECT_TEXT"; fi
        if [ -n "${LR_INJECT_KEY:-}" ]; then env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$KG_WORK/tmux" "$REAL_TMUX" send-keys -t bgt:0.0 "$LR_INJECT_KEY"; fi
        command sleep 0.4
    fi
    command sleep 0.05
}
EOF
}

# sg_ticks "<BASE からの秒の列>" [env...] — 見張り役を新しく起こして(=再起動)、各時刻で shogun_inbox_guard_tick を1回ずつ呼ぶ。状態ファイルは残る
#   SG_TRIG=event なら event の呼び方。process_unread・check_auto_heal・/clear の口は呼ばれたら印を出す差し替えにする(呼ばれぬことの証拠)
sg_ticks() {
    local offsets="$1"; shift
    write_preamble
    cat > "$WORK/ticks.sh" <<'EOF'
source "$KG_WORK/preamble.sh"
process_unread() { echo "CALLED:process_unread"; }
check_auto_heal() { echo "CALLED:check_auto_heal"; }
check_and_heal_dead_cli() { echo "CALLED:check_and_heal_dead_cli"; }
send_context_reset() { echo "CALLED:send_context_reset"; }
send_cli_command() { echo "CALLED:send_cli_command"; }
for off in $SG_OFFSETS; do
    export INBOX_WATCHER_TEST_NOW=$((SG_BASE + off))
    shogun_inbox_guard_tick "${SG_TRIG:-tick}"
done
echo "TICKS_DONE"
EOF
    run env KG_WORK="$WORK" SG_OFFSETS="$offsets" SG_BASE="$BASE" NUDGE_COOLDOWN_SEC_CLAUDE=0 "$@" bash "$WORK/ticks.sh"
    printf '%s\n' "$output" > "$WORK/ticks.log"
    [[ "$output" == *"TICKS_DONE"* ]]
}

keys_total() { grep -c '^KEY' "$KEYLOG" || true; }
keys_enter() { grep -c -P '^KEY\t1\t' "$KEYLOG" || true; }
notify_count() { grep -c . "$WORK/notify.out" || true; }
state_file() { echo "$WORK/logs/watcher_busy/shogun.state"; }
audit_dir() { echo "$WORK/logs/shogun_inbox_audit"; }
audit_file() { echo "$(audit_dir)/$(date -d "@$((BASE + ${1:-0}))" +%Y%m%d).log"; }
audit_lines() { if [ -f "$(audit_file "${1:-0}")" ]; then grep -c . "$(audit_file "${1:-0}")" || true; else echo 0; fi; }
last_hash() { tail -1 "$(audit_file "${1:-0}")" | grep -o "hash=[0-9a-f]*"; }
keys_cu() { grep -c -P '^KEY\t0\tC-u$' "$KEYLOG" || true; }
state_count() { if [ -f "$(state_file)" ]; then grep -c "^$1" "$(state_file)" || true; else echo 0; fi; }
reset_keys() { : > "$KEYLOG"; : > "$WORK/recv.log"; }

read_settings() {
    write_preamble
    printf '%s\n' '_read_shogun_guard_settings' > "$WORK/snippet.sh"
    run env KG_WORK="$WORK" bash -c 'source "$KG_WORK/preamble.sh"; source "$KG_WORK/snippet.sh"'
}
guard_log() { grep -c -F -- "$1" "$WORK/ticks.log" || true; }

# ═══════════════════════════════════════════════════════════════
# A. flag=off / 将軍以外
# ═══════════════════════════════════════════════════════════════

@test "T-SG-A1: 節が無い(既定)なら、未読が何件あっても古くても idle でも、打鍵0・ntfy0・状態ファイルを作らず・数え直しの判定にも入らぬ(記録だけ on)" {
    set_inbox m1:lord:u m2:karo:u
    start_pane idle
    sg_ticks "0 60 1800 3600 7200"
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ ! -e "$(state_file)" ]
    [ "$(guard_log 'SHOGUN-GUARD')" -eq 0 ]
    [ "$(guard_log 'KEY-GATE')" -eq 0 ]
    [ "$(audit_lines 0)" -eq 5 ]
}

@test "T-SG-A2: 節はあるが recheck も notify も false なら同じ(打鍵0・ntfy0・状態ファイルなし・判定に入らぬ)" {
    set_sg false false 30
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 60 1800 7200"
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ ! -e "$(state_file)" ]
    [ "$(guard_log 'SHOGUN-GUARD')" -eq 0 ]
    [ "$(audit_lines 0)" -eq 4 ]
}

@test "T-SG-A3: 将軍でなければ flag が両方 on でも入らぬ(打鍵0・ntfy0・記録も作らぬ)" {
    set_sg true true 30
    SG_AGENT=ashigaru9 set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 60 1800 7200" LR_AGENT=ashigaru9
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ ! -e "$(audit_dir)" ]
}

@test "T-SG-A4: メインループに差し込んである(timeout=lord_reports_tick の次・event=process_unread の前)・ASW_PROCESS_TIMEOUT の既定は変えておらぬ" {
    run bash -c "grep -n -A3 '^        lord_reports_tick || true' '$NEW_WATCHER' | grep -c 'shogun_inbox_guard_tick tick || true'"
    [ "$output" = "1" ]
    run bash -c "grep -n -B2 'process_unread \"event\"' '$NEW_WATCHER' | grep -c 'shogun_inbox_guard_tick event || true'"
    [ "$output" = "1" ]
    run bash -c "grep -c '^ASW_PROCESS_TIMEOUT=\${ASW_PROCESS_TIMEOUT:-1}' '$NEW_WATCHER'"
    [ "$output" = "1" ]
}

@test "T-SG-A5: 本物の設定(config/settings.yaml・settings.yaml.example)に shogun_guard 節は無い(既定 off のまま commit)" {
    local f n=0
    for f in "$SCRIPT_DIR/config/settings.yaml" "$SCRIPT_DIR/config/settings.yaml.example"; do
        if [ -f "$f" ]; then n=$((n + $(grep -c '^shogun_guard:' "$f" || true))); fi
    done
    [ "$n" -eq 0 ]
}

# ═══════════════════════════════════════════════════════════════
# B. A1-3 記録
# ═══════════════════════════════════════════════════════════════

@test "T-SG-B1: 30 秒の周期ごとに 1 行増える(偽の時刻で 3 周期=3 行)・id の一覧と hash が載る" {
    set_inbox m1:lord:r m2:karo:u
    start_pane idle
    sg_ticks "0 30 60"
    [ "$(audit_lines 0)" -eq 3 ]
    run cat "$(audit_file 0)"
    [[ "$output" == *"trigger=tick n=2 unread=1 hash="* ]]
    [[ "$output" == *"ids=m1:lord:r,m2:karo:u"* ]]
}

@test "T-SG-B2: 日が替われば別のファイルに記す(1日1ファイル)" {
    set_inbox m1:lord:r
    start_pane idle
    sg_ticks "0 30 90000"
    [ "$(audit_lines 0)" -eq 2 ]
    [ "$(audit_lines 90000)" -eq 1 ]
    [ "$(ls "$(audit_dir)"/*.log | wc -l)" -eq 2 ]
}

@test "T-SG-B3: 事象(event)ごとにも記す(trigger=event)・event では数え直しも知らせもせぬ(flag on でも)" {
    set_sg true true 30
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 1800 3600" SG_TRIG=event
    [ "$(audit_lines 0)" -eq 3 ]
    [ "$(grep -c 'trigger=event' "$(audit_file 0)")" -eq 3 ]
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ ! -e "$(state_file)" ]
}

@test "T-SG-B4: hash は受信箱の変更(追記・read の反転・内容の差し替え・id の差し替え・全体の上書き)で変わり、変わらぬ間は同じ・変わった行にだけ changed=1" {
    start_pane idle
    set_inbox m1:lord:u
    sg_ticks "0"
    local h0; h0=$(last_hash 0)
    sg_ticks "30"
    [ "$(last_hash 0)" = "$h0" ]
    [ "$(grep -c 'changed=1' "$(audit_file 0)")" -eq 0 ]
    set_inbox m1:lord:u m2:karo:u            # 追記
    sg_ticks "60"; local h1; h1=$(last_hash 0); [ "$h1" != "$h0" ]
    set_inbox m1:lord:r m2:karo:u            # read の反転
    sg_ticks "90"; local h2; h2=$(last_hash 0); [ "$h2" != "$h1" ]
    sed -i "s/content of m2/content REPLACED m2/" "$WORK/queue/inbox/shogun.yaml"   # 内容の差し替え(id・read は同じ)
    sg_ticks "120"; local h3; h3=$(last_hash 0); [ "$h3" != "$h2" ]
    set_inbox m1:lord:r m3:karo:u            # id の差し替え
    sg_ticks "150"; local h4; h4=$(last_hash 0); [ "$h4" != "$h3" ]
    set_inbox                                  # 空(全体の上書きで消えた型)
    sg_ticks "180"; [ "$(last_hash 0)" != "$h4" ]
    [ "$(grep -c 'changed=1' "$(audit_file 0)")" -eq 5 ]
}

@test "T-SG-B5: 記録は読み専用: 受信箱のバイト列は前後で不変(flag on でも)・ロックファイルも作らぬ" {
    set_sg true true 30
    set_inbox m1:lord:r m2:karo:u
    start_pane working
    local before; before=$(cksum < "$WORK/queue/inbox/shogun.yaml")
    sg_ticks "0 30 1800 3600"
    SG_TRIG=event sg_ticks "0"
    [ "$(cksum < "$WORK/queue/inbox/shogun.yaml")" = "$before" ]
    [ ! -e "$WORK/queue/inbox/shogun.yaml.lock" ]
}

@test "T-SG-B6: 読めぬ・解けぬ受信箱は probe-failed の 1 行(0 件とは書かぬ)・数え直しも知らせもせぬ・直れば元に戻る" {
    set_sg true true 30
    printf 'messages: [unclosed\n' > "$WORK/queue/inbox/shogun.yaml"
    start_pane idle
    sg_ticks "0 1800 3600"
    [ "$(grep -c 'probe-failed' "$(audit_file 0)")" -eq 3 ]
    [ "$(grep -c 'unread=' "$(audit_file 0)")" -eq 0 ]
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ ! -e "$(state_file)" ]
    set_inbox m1:lord:u
    sg_ticks "3660"
    [ "$(keys_enter)" -eq 1 ]
}

@test "T-SG-B7: 30 日より古い日の *.log だけ消す(新しい日・.last_hash は残る)" {
    set_inbox m1:lord:r
    mkdir -p "$(audit_dir)"
    echo old > "$(audit_dir)/20260101.log"; touch -d '40 days ago' "$(audit_dir)/20260101.log"
    echo recent > "$(audit_dir)/20261120.log"; touch -d '5 days ago' "$(audit_dir)/20261120.log"
    start_pane idle
    sg_ticks "0 30"
    [ ! -e "$(audit_dir)/20260101.log" ]
    [ -e "$(audit_dir)/20261120.log" ]
    [ -e "$(audit_file 0)" ]
    [ -e "$(audit_dir)/.last_hash" ]
}

@test "T-SG-B8: 記録を書けなくても tick は落ちぬ(置き場がファイルで塞がれた)" {
    set_inbox m1:lord:u
    mkdir -p "$WORK/logs"; echo blocker > "$WORK/logs/shogun_inbox_audit"
    start_pane idle
    sg_ticks "0 30"
}

# ═══════════════════════════════════════════════════════════════
# C. A2-1 数え直し
# ═══════════════════════════════════════════════════════════════

@test "T-SG-C1: recheck on でも未読 0 なら打鍵0(idle でも)" {
    set_sg true false
    set_inbox m1:lord:r
    start_pane idle
    sg_ticks "0 30 60 3600"
    [ "$(keys_total)" -eq 0 ]
}

@test "T-SG-C2: recheck on・未読 1・idle で入力欄が空 → KEY-GATE を通って nudge が 1 回(C-u・文面・Enter)。文面は inbox1・数え直しの行が出る" {
    set_sg true false
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0"
    [ "$(keys_total)" -eq 3 ]
    [ "$(keys_enter)" -eq 1 ]
    grep -q '^inbox1$' "$WORK/recv.log"
    [ "$(guard_log '[SHOGUN-GUARD] recheck unread=1 → send_wakeup')" -eq 1 ]
    [ "$(state_count si_recheck=)" -eq 1 ]
}

@test "T-SG-C3: 未読の数が文面に入る(未読 3 → inbox3)" {
    set_sg true false
    set_inbox m1:lord:u m2:karo:u m3:karo:u m4:karo:r
    start_pane idle
    sg_ticks "0"
    grep -q '^inbox3$' "$WORK/recv.log"
}

@test "T-SG-C4: 殿の字が入力欄にある画面・働き中・確認画面・読めぬ画面では打鍵0(殿の入力欄に C-u も打たぬ)・記帳せぬ" {
    set_sg true false
    local scr
    for scr in typing fx_typed_text working fx_working_stream fx_working_tool fx_confirm_bash fx_confirm_exit_dialog noprompt; do
        stop_pane; reset_keys; rm -f "$(state_file)"
        set_inbox m1:lord:u
        start_pane "$scr"
        sg_ticks "0 150 300"
        echo "screen=$scr keys=$(keys_total)"
        [ "$(keys_total)" -eq 0 ]
        [ "$(keys_cu)" -eq 0 ]
        [ "$(state_count si_recheck=)" -eq 0 ]
        [ ! -s "$WORK/recv.log" ]
    done
}

@test "T-SG-C5: 殿の打ちかけ(typing)の画面の字は消えず残る(画面の写しで確かめる)" {
    set_sg true false
    set_inbox m1:lord:u
    start_pane typing
    sg_ticks "0 150"
    iso_tmux capture-pane -t bgt:0.0 -p | grep -q -F 'hello wor'
}

@test "T-SG-C6: 見送った周期は記帳せず、待機に戻った最初の周期で 1 回だけ打つ" {
    set_sg true false
    set_inbox m1:lord:u
    start_pane working
    sg_ticks "0 30"
    [ "$(keys_total)" -eq 0 ]
    stop_pane
    start_pane idle
    sg_ticks "60"
    [ "$(keys_enter)" -eq 1 ]
}

@test "T-SG-C7: 最短の間(120 秒)は連打せぬ: 0・30・60・90 秒では 1 回、120 秒で 2 回目" {
    set_sg true false
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 30 60 90"
    [ "$(keys_enter)" -eq 1 ]
    sg_ticks "119"
    [ "$(keys_enter)" -eq 1 ]
    sg_ticks "120"
    [ "$(keys_enter)" -eq 2 ]
}

@test "T-SG-C8: 最短の間は env SHOGUN_GUARD_NUDGE_INTERVAL で変えられる(30 秒)" {
    set_sg true false
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 29 30" SHOGUN_GUARD_NUDGE_INTERVAL=30
    [ "$(keys_enter)" -eq 2 ]
}

@test "T-SG-C9: process_unread・check_auto_heal・check_and_heal_dead_cli・/clear の口には入らぬ(差し替えの印が出ぬ)・打つのは C-u・文面・Enter の 3 打鍵だけ" {
    set_sg true true 30
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0"
    [ "$(guard_log 'CALLED:')" -eq 0 ]
    [ "$(keys_total)" -eq 3 ]
    run grep -c -P '^KEY\t0\tC-u$' "$KEYLOG"
    [ "$output" = "1" ]
    run grep -c -E 'Escape|C-c|C-d|-l' "$KEYLOG"
    [ "$output" = "0" ]
}

@test "T-SG-C10: 受信箱を読めぬ周期は送らぬ(未読 0 と取り違えず・未読ありと決めつけもせぬ)" {
    set_sg true false
    printf 'messages: [unclosed\n' > "$WORK/queue/inbox/shogun.yaml"
    start_pane idle
    sg_ticks "0 150"
    [ "$(keys_total)" -eq 0 ]
    [ "$(guard_log 'recheck unread')" -eq 0 ]
    [ "$(guard_log '受信箱を読めぬ(')" -eq 1 ]
}

@test "T-SG-C11: recheck on・notify off なら 30 分たっても ntfy0(合図だけ)" {
    set_sg true false
    set_inbox m1:lord:u
    start_pane working
    sg_ticks "0 1800 3600"
    [ "$(notify_count)" -eq 0 ]
}

@test "T-SG-C12: 未読がなくなれば見送りの記憶は戻り、次に未読が来たら送る" {
    set_sg true false
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0"
    [ "$(keys_enter)" -eq 1 ]
    set_inbox m1:lord:r
    sg_ticks "30"
    set_inbox m1:lord:r m2:lord:u
    sg_ticks "200"
    [ "$(keys_enter)" -eq 2 ]
}

@test "T-SG-C13: 将軍が自分で受信箱を見張っている(self-watch あり)なら nudge は打たぬ(既存の send_wakeup の決めのまま)・記帳もせぬ" {
    set_sg true false
    set_inbox m1:lord:u
    start_pane idle
    touch "$WORK/selfwatch"
    sg_ticks "0 150"
    [ "$(keys_total)" -eq 0 ]
    [ "$(state_count si_recheck=)" -eq 0 ]
    [ "$(guard_log 'active self-watch')" -ge 1 ]
}

# ═══════════════════════════════════════════════════════════════
# D. A2-3 30 分の知らせ
# ═══════════════════════════════════════════════════════════════

@test "T-SG-D1: notify on・recheck off: 29 分では ntfy0、30 分で 1 通・打鍵は常に 0" {
    set_sg false true
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 600 1739"
    [ "$(notify_count)" -eq 0 ]
    sg_ticks "1800"
    [ "$(notify_count)" -eq 1 ]
    [ "$(keys_total)" -eq 0 ]
}

@test "T-SG-D2: 続けば 30 分ごと(1800 で 1 通・3599 まで増えず・3600 で 2 通目・5400 で 3 通目)" {
    set_sg false true
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 1800 1830 2400 3599"
    [ "$(notify_count)" -eq 1 ]
    sg_ticks "3600"
    [ "$(notify_count)" -eq 2 ]
    sg_ticks "5399"
    [ "$(notify_count)" -eq 2 ]
    sg_ticks "5400"
    [ "$(notify_count)" -eq 3 ]
}

@test "T-SG-D3: 既読で閉じると 1 行(✅・継続の分)。知らせていなければ閉じても 0 行" {
    set_sg false true
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 1800"
    [ "$(notify_count)" -eq 1 ]
    set_inbox m1:lord:r
    sg_ticks "2000"
    [ "$(notify_count)" -eq 2 ]
    run tail -1 "$WORK/notify.out"
    [[ "$output" == *"✅ 将軍の受信箱の未読が既読になった(継続33分)"* ]]
    sg_ticks "2030 5000"
    [ "$(notify_count)" -eq 2 ]
    [ "$(state_count si_)" -eq 0 ]
    # 知らせる前に閉じた型
    rm -f "$WORK/notify.out"; : > "$WORK/notify.out"
    set_inbox m2:lord:u
    sg_ticks "6000 6600"
    set_inbox m2:lord:r
    sg_ticks "7000"
    [ "$(notify_count)" -eq 0 ]
}

@test "T-SG-D4: 閉じた後に新しい未読が来たら、その未読から 30 分で数え直す" {
    set_sg false true
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 1800"
    set_inbox m1:lord:r
    sg_ticks "1900"
    [ "$(notify_count)" -eq 2 ]
    set_inbox m1:lord:r m2:lord:u
    sg_ticks "2000 3700"
    [ "$(notify_count)" -eq 2 ]
    sg_ticks "3800"
    [ "$(notify_count)" -eq 3 ]
}

@test "T-SG-D5: 経過は最も古い未読から数える・後から増えた未読で数え直さぬ" {
    set_sg false true
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0"
    set_inbox m1:lord:u m2:lord:u
    sg_ticks "900 1799"
    [ "$(notify_count)" -eq 0 ]
    sg_ticks "1800"
    [ "$(notify_count)" -eq 1 ]
}

@test "T-SG-D6: 受信箱の手書きの timestamp は使わぬ(古い timestamp の未読でも、観測から 30 分で出る)" {
    set_sg false true
    set_inbox m1:lord:u
    sed -i "s/2026-11-30T12:00:00/2020-01-01T00:00:00/" "$WORK/queue/inbox/shogun.yaml"
    start_pane idle
    sg_ticks "0 1799"
    [ "$(notify_count)" -eq 0 ]
    sg_ticks "1800"
    [ "$(notify_count)" -eq 1 ]
}

@test "T-SG-D7: ntfy の本文は『将軍の受信箱の未読が30分残っておる(1件)』で、id・内容・hash・秘匿値を載せぬ" {
    set_sg false true
    set_inbox msg_secret_id:lord:u
    start_pane idle
    sg_ticks "0 1800"
    run cat "$WORK/notify.out"
    [[ "$output" == *"🚨 将軍の受信箱の未読が30分残っておる(1件)"* ]]
    [[ "$output" != *msg_secret_id* ]]
    [[ "$output" != *"content of"* ]]
    [[ "$output" != *hash=* ]]
}

@test "T-SG-D8: ntfy が失敗したら記帳せず、BUSYGUARD_RETRY_SEC(300 秒)あけて再試行する・成功したら以後は 30 分ごと" {
    set_sg false true
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 1800 1860 2000" KG_NOTIFY_CMD="$WORK/notify_fail.sh"
    [ "$(grep -c . "$WORK/notify_fail.calls")" -eq 1 ]
    sg_ticks "2100" KG_NOTIFY_CMD="$WORK/notify_fail.sh"
    [ "$(grep -c . "$WORK/notify_fail.calls")" -eq 2 ]
    sg_ticks "2400"
    [ "$(notify_count)" -eq 1 ]
    sg_ticks "2500 4199"
    [ "$(notify_count)" -eq 1 ]
    sg_ticks "4200"
    [ "$(notify_count)" -eq 2 ]
}

@test "T-SG-D9: watcher を再起動(状態を読み直し)しても同じ止まりに重ねて出さぬ・最初の観測時刻も引き継ぐ" {
    set_sg false true
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0"
    sg_ticks "1800"
    [ "$(notify_count)" -eq 1 ]
    sg_ticks "1830"
    sg_ticks "3000"
    [ "$(notify_count)" -eq 1 ]
    [ "$(state_count si_seen_m1=)" -eq 1 ]
    [ "$(state_count si_notified=)" -eq 1 ]
}

@test "T-SG-D10: 将軍が作業中でも(画面の状態に依らず)30 分で出る・notify_after_minutes を変えられる(10 分)" {
    set_sg false true 10
    set_inbox m1:lord:u
    start_pane working
    sg_ticks "0 599"
    [ "$(notify_count)" -eq 0 ]
    sg_ticks "600"
    [ "$(notify_count)" -eq 1 ]
}

@test "T-SG-D11: lord_reports の既存の状態の鍵(lr_woke_・lr_ntfy_・lr_ntfy_attempt)を壊さぬ・自分の鍵も別に保つ" {
    set_sg true true 30
    mkdir -p "$WORK/logs/watcher_busy"
    printf 'lr_woke_lr_x=1799999000\nlr_ntfy_lr_y=1799999100\nlr_ntfy_attempt=1799999200\n' > "$(state_file)"
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 1800"
    [ "$(state_count lr_woke_lr_x=)" -eq 1 ]
    [ "$(state_count lr_ntfy_lr_y=)" -eq 1 ]
    [ "$(state_count lr_ntfy_attempt=)" -eq 1 ]
    [ "$(state_count si_seen_m1=)" -eq 1 ]
    [ "$(state_count si_recheck=)" -eq 1 ]
    [ "$(state_count si_notified=)" -eq 1 ]
}

@test "T-SG-D12: recheck と notify は別々に切れる(notify on・recheck off=キー0・recheck on・notify off=ntfy0)" {
    set_sg false true
    set_inbox m1:lord:u
    start_pane idle
    sg_ticks "0 1800 3600"
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 2 ]
}

# ═══════════════════════════════════════════════════════════════
# E. 設定の節の読み
# ═══════════════════════════════════════════════════════════════

@test "T-SG-E1: 節が無ければ『false false 30』(両方 off=今と同じ)" {
    read_settings
    [ "$(echo "$output" | tail -1)" = "false false 30" ]
}

@test "T-SG-E2: 節の値を読む(true true 45)・片方だけ on も別々に読める" {
    set_sg true true 45
    read_settings
    [ "$(echo "$output" | tail -1)" = "true true 45" ]
    set_sg false true
    read_settings
    [ "$(echo "$output" | tail -1)" = "false true 30" ]
    set_sg true false 20
    read_settings
    [ "$(echo "$output" | tail -1)" = "true false 20" ]
}

@test "T-SG-E3: 誤記は安全側(文字列の \"true\"・1・負・0・文字列の分は off / 既定30)" {
    printf 'shogun_guard:\n  recheck_enabled: "true"\n  notify_enabled: 1\n  notify_after_minutes: -5\n' >> "$WORK/config/settings.yaml"
    read_settings
    [ "$(echo "$output" | tail -1)" = "false false 30" ]
    sed -i '/^shogun_guard:/,/^[A-Za-z_]*:/{/^shogun_guard:/d;/^  /d}' "$WORK/config/settings.yaml"
    printf 'shogun_guard:\n  notify_enabled: true\n  notify_after_minutes: "abc"\n' >> "$WORK/config/settings.yaml"
    read_settings
    [ "$(echo "$output" | tail -1)" = "false true 30" ]
}

@test "T-SG-E4: 壊れた settings.yaml でも既定(false false 30)" {
    printf 'shogun_guard: [unclosed\n' >> "$WORK/config/settings.yaml"
    read_settings
    [ "$(echo "$output" | tail -1)" = "false false 30" ]
}

# ═══════════════════════════════════════════════════════════════
# S. 送信口
# ═══════════════════════════════════════════════════════════════

@test "T-SG-S1: 新しい関数に tmux send-keys を直書きせぬ・C-u・Escape を足さぬ・数え直しは send_wakeup(wk_gate を通る既存の口)だけ" {
    local fn
    for fn in shogun_inbox_guard_tick _si_probe _si_audit _si_log_skip; do
        run bash -c "sed -n '/^${fn}() {/,/^}/p' '$NEW_WATCHER' | grep -c -E 'send-keys|C-u|Escape|wk_send_'"
        [ "$output" = "0" ]
    done
    run bash -c "sed -n '/^shogun_inbox_guard_tick() {/,/^}/p' '$NEW_WATCHER'"
    [[ "$output" == *'send_wakeup "$SI_UNREAD"'* ]]
    run bash -c "sed -n '/^send_wakeup() {/,/^}/p' '$NEW_WATCHER' | grep -c 'wk_gate \"nudge\"'"
    [ "$output" = "1" ]
    run bash -c "sed -n '/^shogun_inbox_guard_tick() {/,/^}/p' '$NEW_WATCHER' | grep -c -E 'process_unread|check_auto_heal|send_context_reset'"
    [ "$output" = "0" ]
}
