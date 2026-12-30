#!/usr/bin/env bats
# test_inbox_watcher_lord_reports.bats — cmd_274 工程2(将軍を起こす)・工程4(30分の fail-loud)
#   見張り役(scripts/inbox_watcher.sh)の lord_reports_tick を縛る試験。
#   入口は `lord_reports.sh pending`(行=<id><TAB><created_at の epoch 秒>)の出力だけ。足軽3の本物は使わず、同じ形を出す stub($WORK/lr_stub.sh)を使う。
#
# 隔離(keygate.bats と同じ決まり): 試験ごとに $BATS_TEST_TMPDIR に使い捨ての木を作り、専用 TMUX_TMPDIR の別 tmux サーバに偽ペインを立てる。
#   生きた陣(multiagent / shogun)へは繋がらぬ。tmux ラッパは send-keys を1回ずつ KEYLOG へ記録する。本物の ntfy は送らぬ(BUSYGUARD_NOTIFY_CMD で写しへ)。
#   本物の config/settings.yaml は読まぬ・書き換えぬ(試験は雛形の写しに lord_reports: 節を足す)。全31件の keygate は 600 秒を超えるゆえ、本ファイルは別ファイルにした。
#
# T-LR-A* flag=off / 将軍以外では tick に入らぬ(今と同じ振る舞い。wiring-verification-and-production-safety の標準)
# T-LR-B* 工程2: 合図(idle かつ入力欄が空のときだけ・1件に1回・再起動後も・新しい id で再び)
# T-LR-C* 工程4: 30分の ntfy(wake と別に切れる・待機中のときだけ・1件に1通・失敗時の再試行)
# T-LR-E* 設定の節の読み(既定 off・誤記は安全側)
# T-LR-F* 工程2の固め: Enter の直前に入力欄を読み直す(殿の打ちかけが混ざれば Enter を送らず・消さず・再送せず)
# T-LR-G* 工程4の固め: 入力欄に合図の文面だけが残った画面でも30分 ntfy は黙らぬ(合図は再送せぬ)
# T-LR-S* 送信口は wk_gate → wk_send_keys の1本だけ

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
    # 試験の設定は repo の雛形の写し(生きた config/settings.yaml は読まぬ=手元の設定で結果が変わらぬ)
    cp "$SCRIPT_DIR/config/settings.yaml.example" "$WORK/config/settings.yaml"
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

# set_lr <wake> <notify> [分] — 写しの settings.yaml に lord_reports: 節を足す(既存の節は消す)
set_lr() {
    sed -i '/^lord_reports:/,/^[A-Za-z_]*:/{/^lord_reports:/d;/^  /d}' "$WORK/config/settings.yaml"
    {
        echo "lord_reports:"
        echo "  wake_enabled: $1"
        echo "  notify_enabled: $2"
        if [ -n "${3:-}" ]; then echo "  notify_after_minutes: $3"; fi
    } >> "$WORK/config/settings.yaml"
}

# pending <id>:<created 秒(BASE からの差)> ... — stub が出す unread の一覧を作る
set_pending() {
    : > "$WORK/pending.txt"
    local spec
    for spec in "$@"; do
        printf '%s\t%s\n' "${spec%%:*}" "$((BASE + ${spec##*:}))" >> "$WORK/pending.txt"
    done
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
# cmd_449: 試験は周期の間を大きく空けて「動き続けておる process」を真似るゆえ、起き直しの判じ(300 秒)は既定で止める。起き直しの試験(T-RS*)だけ RS_GAP=300 で戻す
export BUSYGUARD_RESUME_GAP_SEC="${RS_GAP:-1000000}"
export BUSYGUARD_NOTIFY_CMD="${KG_NOTIFY_CMD:-$KG_WORK/notify_copy.sh}"
if [ "${LR_REAL:-0}" = 1 ]; then unset LORD_REPORTS_CMD; else export LORD_REPORTS_CMD="$KG_WORK/lr_stub.sh"; fi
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

# lr_ticks "<BASE からの秒の列>" [env...] — 見張り役を新しく起こして(=再起動)、各時刻で lord_reports_tick を1回ずつ呼ぶ。状態ファイルは残る
lr_ticks() {
    local offsets="$1"; shift
    write_preamble
    cat > "$WORK/ticks.sh" <<'EOF'
source "$KG_WORK/preamble.sh"
for off in $LR_OFFSETS; do
    export INBOX_WATCHER_TEST_NOW=$((LR_BASE + off))
    lord_reports_tick
done
echo "TICKS_DONE"
EOF
    run env KG_WORK="$WORK" LR_OFFSETS="$offsets" LR_BASE="$BASE" "$@" bash "$WORK/ticks.sh"
    printf '%s\n' "$output" > "$WORK/ticks.log"
    [[ "$output" == *"TICKS_DONE"* ]]
}

keys_total() { grep -c '^KEY' "$KEYLOG" || true; }
keys_enter() { grep -c -P '^KEY\t1\t' "$KEYLOG" || true; }
notify_count() { grep -c . "$WORK/notify.out" || true; }
stub_calls() { grep -c . "$WORK/stub.calls" || true; }
state_file() { echo "$WORK/logs/watcher_busy/shogun.state"; }
state_count() { if [ -f "$(state_file)" ]; then grep -c "^$1" "$(state_file)" || true; else echo 0; fi; }
reset_keys() { : > "$KEYLOG"; : > "$WORK/recv.log"; }

# ═══════════════════════════════════════════════════════════════
# A. flag=off / 将軍以外: tick に入らず今と同じ
# ═══════════════════════════════════════════════════════════════

@test "T-LR-A1: 節が無い(既定)なら、unread が何件あっても古くても、打鍵0・ntfy0・pending を呼びもせぬ・状態ファイルも作らぬ" {
    set_pending lr_a:0 lr_b:0
    start_pane idle
    lr_ticks "0 60 1800 3600 7200"
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ "$(stub_calls)" -eq 0 ]
    [ ! -e "$(state_file)" ]
}

@test "T-LR-A2: 節はあるが wake も notify も false なら同じ(打鍵0・ntfy0・pending を呼ばぬ)" {
    set_lr false false 30
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0 60 1800 7200"
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ "$(stub_calls)" -eq 0 ]
    [ ! -e "$(state_file)" ]
}

@test "T-LR-A3: 将軍でなければ flag が両方 on でも入らぬ(打鍵0・ntfy0・pending を呼ばぬ)" {
    set_lr true true 30
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0 60 1800 7200" LR_AGENT=ashigaru9
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ "$(stub_calls)" -eq 0 ]
}

@test "T-LR-A4: メインループの timeout 枝に差し込んである(check_and_heal_dead_cli の次・process_unread の前)・ASW_PROCESS_TIMEOUT の既定は変えておらぬ" {
    run bash -c "grep -n -A4 'check_and_heal_dead_cli\$' '$NEW_WATCHER' | grep -c 'lord_reports_tick || true'"
    [ "$output" = "1" ]
    run bash -c "grep -c '^ASW_PROCESS_TIMEOUT=\${ASW_PROCESS_TIMEOUT:-1}' '$NEW_WATCHER'"
    [ "$output" = "1" ]
}

# ═══════════════════════════════════════════════════════════════
# B. 工程2: 合図
# ═══════════════════════════════════════════════════════════════

@test "T-LR-B1: wake on・待機中で入力欄が空 → 合図を1回(C-u・文面・Enter)。文面は『lord_reports を確認』" {
    set_lr true false
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0"
    [ "$(keys_enter)" -eq 1 ]
    [ "$(keys_total)" -eq 3 ]
    grep -q 'lord_reports を確認' "$WORK/recv.log"
    [ "$(state_count lr_woke_lr_a=)" -eq 1 ]
    [ "$(notify_count)" -eq 0 ]
}

@test "T-LR-B2: 例文(薄字 SGR 2)つきの待機の実画面の写し(2種)は空と見て合図する" {
    set_lr true false
    local fx
    for fx in fx_idle_placeholder fx_idle_suggestion_after_turn; do
        stop_pane; reset_keys; rm -f "$(state_file)"
        set_pending lr_a:0
        start_pane "$fx"
        lr_ticks "0"
        echo "screen=$fx keys=$(keys_total) enter=$(keys_enter)"
        [ "$(keys_enter)" -eq 1 ]
        [ "$(keys_total)" -eq 3 ]
    done
}

@test "T-LR-B3: 打った文字のある画面・作業中・確認画面・判別不能では打鍵0(次の周期へ持ち越し・記帳せぬ)" {
    set_lr true false
    local scr
    for scr in typing fx_typed_text working fx_working_stream fx_working_tool fx_confirm_bash fx_confirm_exit_dialog noprompt; do
        stop_pane; reset_keys; rm -f "$(state_file)"
        set_pending lr_a:0
        start_pane "$scr"
        lr_ticks "0 30 60"
        echo "screen=$scr keys=$(keys_total)"
        [ "$(keys_total)" -eq 0 ]
        [ "$(state_count lr_woke_)" -eq 0 ]
        [ ! -s "$WORK/recv.log" ]
    done
}

@test "T-LR-B4: 同じ id で2周期目・3周期目は打鍵0(1件に合図は1回)" {
    set_lr true false
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0 30 60 90 3600"
    [ "$(keys_enter)" -eq 1 ]
    [ "$(keys_total)" -eq 3 ]
}

@test "T-LR-B5: watcher を再起動(状態を読み直し)しても同じ id には再送せぬ" {
    set_lr true false
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0"
    [ "$(keys_enter)" -eq 1 ]
    # 再起動 = 新しい bash で source し直す(状態ファイルだけが残る)
    lr_ticks "30"
    lr_ticks "60"
    [ "$(keys_enter)" -eq 1 ]
    [ "$(keys_total)" -eq 3 ]
    [ "$(state_count lr_woke_lr_a=)" -eq 1 ]
}

@test "T-LR-B6: 見送った周期は記帳せず、待機に戻った最初の周期で1回だけ打つ(fail-safe)" {
    set_lr true false
    set_pending lr_a:0
    start_pane working
    lr_ticks "0 30"
    [ "$(keys_total)" -eq 0 ]
    stop_pane
    start_pane idle
    lr_ticks "60 90 120"
    [ "$(keys_enter)" -eq 1 ]
    [ "$(keys_total)" -eq 3 ]
}

@test "T-LR-B7: 新しい id が増えたら合図は再び1回(その時の unread の id は全て合図済みになる)" {
    set_lr true false
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0 30"
    [ "$(keys_enter)" -eq 1 ]
    set_pending lr_a:0 lr_b:40 lr_c:41
    lr_ticks "60 90 120"
    [ "$(keys_enter)" -eq 2 ]
    [ "$(state_count lr_woke_)" -eq 3 ]
    set_pending lr_a:0 lr_b:40 lr_c:41
    lr_ticks "150 180"
    [ "$(keys_enter)" -eq 2 ]
}

@test "T-LR-B8: 1周期に unread が複数あっても合図は1回で、全 id が合図済みになる" {
    set_lr true false
    set_pending lr_a:0 lr_b:5 lr_c:10
    start_pane idle
    lr_ticks "30 60"
    [ "$(keys_enter)" -eq 1 ]
    [ "$(state_count lr_woke_)" -eq 3 ]
}

@test "T-LR-B9: told になった id(pending から消えた)は状態から掃除され、残りの id は合図済みのまま" {
    set_lr true false
    set_pending lr_a:0 lr_b:5
    start_pane idle
    lr_ticks "30"
    [ "$(state_count lr_woke_)" -eq 2 ]
    set_pending lr_b:5
    lr_ticks "60"
    [ "$(state_count lr_woke_lr_a=)" -eq 0 ]
    [ "$(state_count lr_woke_lr_b=)" -eq 1 ]
    [ "$(keys_enter)" -eq 1 ]
    set_pending
    lr_ticks "90"
    [ "$(state_count lr_woke_)" -eq 0 ]
}

@test "T-LR-B10: pending の呼び出しが失敗した周期は何もせず、状態も掃除せぬ" {
    set_lr true true 30
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0"
    [ "$(keys_enter)" -eq 1 ]
    touch "$WORK/stub.fail"
    lr_ticks "3600 7200"
    [ "$(keys_enter)" -eq 1 ]
    [ "$(notify_count)" -eq 0 ]
    [ "$(state_count lr_woke_lr_a=)" -eq 1 ]
    grep -q 'pending を読めぬ' "$WORK/ticks.log"
}

@test "T-LR-B11: pending が最初から失敗している(読みの最中の書き換えに当たった型・exit 非0)なら、wake・notify とも on で古い unread があっても打鍵0・ntfy0・状態ファイルも作らず、直った周期から動く" {
    set_lr true true 30
    set_pending lr_a:0
    touch "$WORK/stub.fail"
    start_pane idle
    lr_ticks "0 1800 3600 7200"
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 0 ]
    [ ! -e "$(state_file)" ]
    [ "$(stub_calls)" -eq 4 ]
    rm -f "$WORK/stub.fail"
    lr_ticks "7260"
    [ "$(keys_enter)" -eq 1 ]
    [ "$(notify_count)" -eq 1 ]
}

@test "T-LR-B12: 足軽3の本物の scripts/lord_reports.sh(append→pending)の出力の形を、そのまま読んで合図する・告げ済み(told)にすると掃除される" {
    cp "$SCRIPT_DIR/scripts/lord_reports.sh" "$WORK/scripts/lord_reports.sh"
    set_lr true false
    start_pane idle
    local id
    id=$(printf '%s\n' $'試験の本文\nなし' | bash "$WORK/scripts/lord_reports.sh" append --cmd=cmd_999 --kind=result)
    [[ "$id" == lr_* ]]
    lr_ticks "0" LR_REAL=1 INBOX_WATCHER_TEST_NOW=
    [ "$(keys_enter)" -eq 1 ]
    [ "$(state_count "lr_woke_${id}=")" -eq 1 ]
    bash "$WORK/scripts/lord_reports.sh" told "$id"
    lr_ticks "30" LR_REAL=1
    [ "$(state_count lr_woke_)" -eq 0 ]
    [ "$(keys_enter)" -eq 1 ]
}

# ═══════════════════════════════════════════════════════════════
# C. 工程4: 30分の ntfy
# ═══════════════════════════════════════════════════════════════

@test "T-LR-C1: wake off・notify on: 30分未満は ntfy0、30分以上で1通、同じ id で2通目なし(再起動後も)・打鍵は常に0" {
    set_lr false true
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0 600 1799"
    [ "$(notify_count)" -eq 0 ]
    lr_ticks "1800"
    [ "$(notify_count)" -eq 1 ]
    lr_ticks "1830 2400 3600 7200"
    lr_ticks "9000"
    [ "$(notify_count)" -eq 1 ]
    [ "$(keys_total)" -eq 0 ]
    [ "$(state_count lr_ntfy_lr_a=)" -eq 1 ]
}

@test "T-LR-C2: ntfy の本文は『将軍への報告が30分読まれていません(1件)』で、内部の id・本文・秘匿値を載せぬ" {
    set_lr false true
    set_pending lr_a:0
    start_pane idle
    lr_ticks "1800"
    run cat "$WORK/notify.out"
    [[ "$output" == *"🚨 将軍への報告が30分読まれていません(1件)"* ]]
    [[ "$output" != *lr_a* ]]
    [[ "$output" != *cmd_* ]]
}

@test "T-LR-C3: 将軍が待機中でなければ(作業中・打ちかけ・確認画面・判別不能)30分たっても ntfy0" {
    set_lr false true
    local scr
    for scr in working typing fx_confirm_bash noprompt; do
        stop_pane; : > "$WORK/notify.out"; rm -f "$(state_file)"
        set_pending lr_a:0
        start_pane "$scr"
        lr_ticks "1800 3600"
        echo "screen=$scr notify=$(notify_count)"
        [ "$(notify_count)" -eq 0 ]
    done
}

@test "T-LR-C4: wake on・notify off なら、30分たっても ntfy0(合図だけ)" {
    set_lr true false
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0 1800 7200"
    [ "$(notify_count)" -eq 0 ]
    [ "$(keys_enter)" -eq 1 ]
}

@test "T-LR-C5: wake on・notify on: 合図は1回、30分で ntfy が1通(別々の記帳)" {
    set_lr true true 30
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0 900 1800 1860 3600"
    [ "$(keys_enter)" -eq 1 ]
    [ "$(notify_count)" -eq 1 ]
    [ "$(state_count lr_woke_lr_a=)" -eq 1 ]
    [ "$(state_count lr_ntfy_lr_a=)" -eq 1 ]
}

@test "T-LR-C6: notify_after_minutes を変えられる(10分)・最も古い件の created_at から数える" {
    set_lr false true 10
    set_pending lr_old:0 lr_new:500
    start_pane idle
    lr_ticks "599"
    [ "$(notify_count)" -eq 0 ]
    lr_ticks "600"
    [ "$(notify_count)" -eq 1 ]
    run cat "$WORK/notify.out"
    [[ "$output" == *"10分"* ]]
    [[ "$output" == *"(1件)"* ]]
}

@test "T-LR-C7: 後から増えた id は、その id が30分たったときに1通(古い id には2通目を出さぬ)" {
    set_lr false true 30
    set_pending lr_a:0
    start_pane idle
    lr_ticks "1800"
    [ "$(notify_count)" -eq 1 ]
    set_pending lr_a:0 lr_b:2000
    lr_ticks "2400 3000 3799"
    [ "$(notify_count)" -eq 1 ]
    lr_ticks "3800 4000 8000"
    [ "$(notify_count)" -eq 2 ]
}

@test "T-LR-C8: ntfy が失敗したら記帳せず、BUSYGUARD_RETRY_SEC(300秒)あけて再試行する・成功したら以後は出さぬ" {
    set_lr false true 30
    set_pending lr_a:0
    start_pane idle
    lr_ticks "1800 1830 2000 2099" KG_NOTIFY_CMD="$WORK/notify_fail.sh" BUSYGUARD_RETRY_SEC=300
    [ "$(grep -c . "$WORK/notify_fail.calls")" -eq 1 ]
    [ "$(state_count lr_ntfy_lr_a=)" -eq 0 ]
    lr_ticks "2100" KG_NOTIFY_CMD="$WORK/notify_fail.sh" BUSYGUARD_RETRY_SEC=300
    [ "$(grep -c . "$WORK/notify_fail.calls")" -eq 2 ]
    lr_ticks "2400" BUSYGUARD_RETRY_SEC=300
    [ "$(notify_count)" -eq 1 ]
    lr_ticks "2700 3000"
    [ "$(notify_count)" -eq 1 ]
}

@test "T-LR-C9: wake を止めた状態(wake off)でも unread が30分読まれねば ntfy が届く(工程8(c)(d)の型)・pending の入口だけを使う" {
    set_lr false true 30
    set_pending lr_a:0 lr_b:100
    start_pane idle
    lr_ticks "30 1800"
    [ "$(notify_count)" -eq 1 ]
    [ "$(keys_total)" -eq 0 ]
    run cat "$WORK/notify.out"
    [[ "$output" == *"(1件)"* ]]
    grep -q '^pending$' "$WORK/stub.calls"
    [ "$(grep -vc '^pending$' "$WORK/stub.calls")" -eq 0 ]
}

# ═══════════════════════════════════════════════════════════════
# E. 設定の節の読み
# ═══════════════════════════════════════════════════════════════

read_settings() {
    write_preamble
    printf '%s\n' '_read_lord_reports_settings' > "$WORK/snippet.sh"
    run env KG_WORK="$WORK" bash -c 'source "$KG_WORK/preamble.sh"; source "$KG_WORK/snippet.sh"'
}

@test "T-LR-E1: 節が無ければ『false false 30』(両方 off=今と同じ)" {
    read_settings
    [ "$(echo "$output" | tail -1)" = "false false 30" ]
}

@test "T-LR-E2: 節の値を読む(true true 45)・片方だけ on も別々に読める" {
    set_lr true true 45
    read_settings
    [ "$(echo "$output" | tail -1)" = "true true 45" ]
    set_lr false true
    read_settings
    [ "$(echo "$output" | tail -1)" = "false true 30" ]
    set_lr true false 20
    read_settings
    [ "$(echo "$output" | tail -1)" = "true false 20" ]
}

@test "T-LR-E3: 誤記は安全側(文字列の \"true\"・yes・負・0・文字列の分は off / 既定30)" {
    sed -i '/^lord_reports:/,/^[A-Za-z_]*:/{/^lord_reports:/d;/^  /d}' "$WORK/config/settings.yaml"
    printf 'lord_reports:\n  wake_enabled: "true"\n  notify_enabled: 1\n  notify_after_minutes: -5\n' >> "$WORK/config/settings.yaml"
    read_settings
    [ "$(echo "$output" | tail -1)" = "false false 30" ]
    sed -i '/^lord_reports:/,/^[A-Za-z_]*:/{/^lord_reports:/d;/^  /d}' "$WORK/config/settings.yaml"
    printf 'lord_reports:\n  notify_enabled: true\n  notify_after_minutes: "abc"\n' >> "$WORK/config/settings.yaml"
    read_settings
    [ "$(echo "$output" | tail -1)" = "false true 30" ]
}

@test "T-LR-E4: 壊れた settings.yaml でも既定(false false 30)・repo の雛形と初期設定に lord_reports 節は無い(既定 off のまま commit)" {
    printf 'lord_reports: [unclosed\n' >> "$WORK/config/settings.yaml"
    read_settings
    [ "$(echo "$output" | tail -1)" = "false false 30" ]
    local f
    for f in "$SCRIPT_DIR/config/settings.yaml.example" "$SCRIPT_DIR/first_setup.sh"; do
        run grep -c '^lord_reports:' "$f"
        [ "$status" -eq 1 ]
        [ "$output" = "0" ]
    done
}

# ═══════════════════════════════════════════════════════════════
# F. 工程2の固め: Enter の直前に入力欄を読み直す(殿の打ちかけが混ざったら Enter を送らぬ)
# ═══════════════════════════════════════════════════════════════

keys_cu() { grep -c -P '^KEY\t0\tC-u$' "$KEYLOG" || true; }
screen_has() { iso_tmux capture-pane -t bgt:0.0 -p | grep -q -F -- "$1"; }

@test "T-LR-F1: 文面の後に殿の文字が混ざった画面では Enter 0・殿の入力欄を消さぬ(C-u は最初の1回だけ)・合図済みと記して再送せぬ" {
    set_lr true false
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0" LR_INJECT_TEXT="殿の打ちかけ"
    [ "$(keys_enter)" -eq 0 ]
    [ "$(keys_cu)" -eq 1 ]
    [ "$(keys_total)" -eq 2 ]
    [ ! -s "$WORK/recv.log" ]
    screen_has "殿の打ちかけ"
    screen_has "lord_reports を確認"
    grep -q 'Enter withheld' "$WORK/ticks.log"
    [ "$(state_count lr_woke_lr_a=)" -eq 1 ]
    # 以後の周期では、何も打たぬ(1件に1回・見送った件は合図済みのまま)
    lr_ticks "30 60 900"
    [ "$(keys_total)" -eq 2 ]
    [ "$(keys_enter)" -eq 0 ]
    screen_has "殿の打ちかけ"
}

@test "T-LR-F2: 一字でも違えば Enter 0(1字だけ足された・半角空白でない1字)" {
    set_lr true false
    local extra
    for extra in x 。; do
        stop_pane; reset_keys; rm -f "$(state_file)"
        set_pending lr_a:0
        start_pane idle
        lr_ticks "0" LR_INJECT_TEXT="$extra"
        echo "extra=$extra enter=$(keys_enter) total=$(keys_total)"
        [ "$(keys_enter)" -eq 0 ]
        [ "$(keys_total)" -eq 2 ]
        [ ! -s "$WORK/recv.log" ]
        [ "$(state_count lr_woke_lr_a=)" -eq 1 ]
    done
}

@test "T-LR-F3: 読めぬ画面(入力欄が見えぬ pager)になっていても Enter 0・合図済みと記す" {
    set_lr true false
    set_pending lr_a:0
    start_pane idle
    lr_ticks "0" LR_INJECT_KEY=C-g
    [ "$(keys_enter)" -eq 0 ]
    [ "$(keys_total)" -eq 2 ]
    [ ! -s "$WORK/recv.log" ]
    grep -q 'Enter withheld' "$WORK/ticks.log"
    [ "$(state_count lr_woke_lr_a=)" -eq 1 ]
}

@test "T-LR-F4: 入力欄が文面と一字違わぬときは Enter 1(送られた中身も文面そのもの)・薄字の例外の画面でも同じ" {
    set_lr true false
    local scr
    for scr in idle fx_idle_placeholder fx_idle_suggestion_after_turn; do
        stop_pane; reset_keys; rm -f "$(state_file)"
        set_pending lr_a:0
        start_pane "$scr"
        lr_ticks "0"
        echo "screen=$scr enter=$(keys_enter)"
        [ "$(keys_enter)" -eq 1 ]
        [ "$(keys_total)" -eq 3 ]
        [ "$(grep -c -x 'lord_reports を確認' "$WORK/recv.log")" -eq 1 ]
        ! grep -q 'Enter withheld' "$WORK/ticks.log" || false
    done
}

# ═══════════════════════════════════════════════════════════════
# G. 工程4の固め: Enter が落ちて入力欄に合図の文面だけが残った画面でも、30分の ntfy は黙らぬ(合図は再送せぬ)
# ═══════════════════════════════════════════════════════════════

@test "T-LR-G1: 入力欄に合図の文面だけが残った画面で、30分未満は ntfy0・30分で ntfy 1・打鍵0" {
    set_lr false true 30
    set_pending lr_a:0
    start_pane nudge_left
    lr_ticks "0 900 1799"
    [ "$(notify_count)" -eq 0 ]
    lr_ticks "1800 2400 3600"
    [ "$(notify_count)" -eq 1 ]
    [ "$(keys_total)" -eq 0 ]
    [ "$(state_count lr_ntfy_lr_a=)" -eq 1 ]
}

@test "T-LR-G2: wake on・notify on でも、打ち残しの画面に合図は再送せぬ(打鍵0)・ntfy は1通" {
    set_lr true true 30
    set_pending lr_a:0
    start_pane nudge_left
    lr_ticks "0 30 900 1800 3600"
    [ "$(keys_total)" -eq 0 ]
    [ "$(notify_count)" -eq 1 ]
    [ "$(state_count lr_woke_)" -eq 0 ]
}

@test "T-LR-G3: 例外は ntfy の判定だけ=キーを送る側(wk_gate)は打ち残しの画面を idle とせず、判定の後で旗は 0 に戻る" {
    set_lr false true 30
    set_pending lr_a:0
    start_pane nudge_left
    write_preamble
    cat > "$WORK/g3.sh" <<'G3EOF'
source "$KG_WORK/preamble.sh"
if wk_gate "g3test"; then echo "GATE=open"; else echo "GATE=refused"; fi
export INBOX_WATCHER_TEST_NOW=$((LR_BASE + 1800))
lord_reports_tick
echo "FLAG=$WK_ALLOW_LR_NUDGE"
if wk_gate "g3test"; then echo "GATE2=open"; else echo "GATE2=refused"; fi
G3EOF
    run env KG_WORK="$WORK" LR_BASE="$BASE" bash "$WORK/g3.sh"
    [[ "$output" == *"GATE=refused"* ]]
    [[ "$output" == *"FLAG=0"* ]]
    [[ "$output" == *"GATE2=refused"* ]]
    [ "$(notify_count)" -eq 1 ]
    [ "$(keys_total)" -eq 0 ]
}

# ═══════════════════════════════════════════════════════════════
# S. 送信口は1本
# ═══════════════════════════════════════════════════════════════

@test "T-LR-S1: 新しい関数に tmux send-keys を直書きせぬ(送信口は wk_gate → wk_send_keys/wk_send_soft)" {
    run bash -c "sed -n '/^_lr_send_wakeup() {/,/^}/p' '$NEW_WATCHER' | grep -c 'send-keys'"
    [ "$output" = "0" ]
    run bash -c "sed -n '/^lord_reports_tick() {/,/^}/p' '$NEW_WATCHER' | grep -c 'send-keys'"
    [ "$output" = "0" ]
    run bash -c "sed -n '/^_lr_send_wakeup() {/,/^}/p' '$NEW_WATCHER'"
    [[ "$output" == *'wk_gate "lord_reports"'* ]]
    [[ "$output" == *'wk_send_keys'* ]]
}

# ═══════════════════════════════════════════════════════════════
# H. cmd_554: owner_events の oe_ の id で将軍を起こす(見張り役は変えず、本物の lord_reports.sh を通す)
#    LR_REAL=1 で見張り役は $KG_WORK/scripts/lord_reports.sh pending を呼ぶ。owner_events.py は隣の偽物(oe.txt を出す)
# ═══════════════════════════════════════════════════════════════
use_real_lr_with_fake_oe() {
    cp "$SCRIPT_DIR/scripts/lord_reports.sh" "$WORK/scripts/lord_reports.sh"
    cat > "$WORK/scripts/owner_events.py" <<'PY'
import os, sys
d = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
path = os.path.join(d, "oe.txt")
if os.path.exists(os.path.join(d, "oe.fail")):
    sys.exit(1)
if sys.argv[1] == "pending":
    sys.stdout.write(open(path).read())
elif sys.argv[1] == "told":
    rows = [x for x in open(path).read().splitlines(True) if x.split("\t")[0] not in sys.argv[2:]]
    open(path, "w").write("".join(rows))
PY
    : > "$WORK/oe.txt"
}
oe_add() { printf '%s\t%s\n' "$1" "$((BASE + $2))" >> "$WORK/oe.txt"; }

@test "T-LR-H1: oe_ の id が増えると合図が 1 回。同じ id では打ち直さず、told で消えると状態も消え、新しい id で再び 1 回" {
    use_real_lr_with_fake_oe
    set_lr true false
    start_pane idle
    lr_ticks "0" LR_REAL=1
    [ "$(keys_total)" -eq 0 ]
    oe_add oe_20261230_120000_00aa 0
    lr_ticks "60 120" LR_REAL=1
    [ "$(keys_enter)" -eq 1 ]
    grep -q 'lord_reports を確認' "$WORK/recv.log"
    [ "$(state_count lr_woke_oe_20261230_120000_00aa=)" -eq 1 ]
    env -u LORD_REPORTS_FILE bash "$WORK/scripts/lord_reports.sh" told oe_20261230_120000_00aa
    lr_ticks "180" LR_REAL=1
    [ "$(state_count lr_woke_oe_)" -eq 0 ]
    [ "$(keys_enter)" -eq 1 ]
    oe_add oe_20261230_130000_00bb 200
    lr_ticks "240" LR_REAL=1
    [ "$(keys_enter)" -eq 2 ]
}

@test "T-LR-H3: owner_events が 1 周期だけ失敗して戻っても、合図は 1 回・30 分の知らせも 1 回のまま" {
    use_real_lr_with_fake_oe
    set_lr true true 30
    start_pane idle
    oe_add oe_20261230_120000_00aa 0
    lr_ticks "0 1800" LR_REAL=1
    [ "$(keys_enter)" -eq 1 ]
    [ "$(notify_count)" -eq 1 ]
    touch "$WORK/oe.fail"
    lr_ticks "1860" LR_REAL=1
    mv "$WORK/oe.fail" "$WORK/oe.fail.off"
    lr_ticks "1920 3720" LR_REAL=1
    [ "$(keys_enter)" -eq 1 ]
    [ "$(notify_count)" -eq 1 ]
}

@test "T-LR-H2: oe_ の件が読まれず残ると、30 分の殿への知らせの件数に入る" {
    use_real_lr_with_fake_oe
    set_lr false true 30
    start_pane idle
    oe_add oe_20261230_120000_00aa 0
    lr_ticks "1799" LR_REAL=1
    [ "$(notify_count)" -eq 0 ]
    lr_ticks "1800" LR_REAL=1
    [ "$(notify_count)" -eq 1 ]
    grep -q '報告が30分読まれていません(1件)' "$WORK/notify.out"
}
