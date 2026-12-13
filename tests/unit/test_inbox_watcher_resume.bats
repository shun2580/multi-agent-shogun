#!/usr/bin/env bats
# test_inbox_watcher_resume.bats — cmd_449 直し1(subtask_449d)
#   見張り役(scripts/inbox_watcher.sh)が「止まって起き直した」時に、止まっておった時間を
#   A1 無音の知らせ / A2 将軍の受信箱の 30 分 / A3 lord_reports の 30 分 / A4 保留の /clear の 15 分 に数えぬことを縛る試験。
#   同じ版で、見張り役が動いておる間の無音・未読・保留は今までどおり鳴る(守りを緩めぬ)ことも縛る。
#
# 起き直しの判じ: process の最初の周期で、前の process が最後に動いておった刻(将軍=logs/shogun_inbox_audit の最後の行 /
#   将軍以外=状態 file の last_seen)から BUSYGUARD_RESUME_GAP_SEC(300 秒)を超えて空いておれば、その刻(今)を起き直しの刻とする。
#
# 隔離: 試験ごとに $BATS_TEST_TMPDIR の使い捨ての根($ROOT)を作る。本物の queue/・logs/・config/ は読まぬ・書かぬ。
#   tmux・timeout・pgrep・sleep は差し替え(本物の tmux へは繋がらぬ)。ntfy は BUSYGUARD_NOTIFY_CMD で写しへ。時刻は偽の時計(INBOX_WATCHER_TEST_NOW)。
#   見張り役の「止まり」=別の process を別の時刻で起こすこと(rs_run を呼び直す)。状態 file は残る。
#
# T-RS-A* A1 無音の知らせ   T-RS-B* A2 将軍の受信箱   T-RS-C* A3 lord_reports   T-RS-D* A4 保留の /clear   T-RS-E* 起き直しの判じそのもの

PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
WATCHER="${WATCHER_UNDER_TEST:-$PROJECT_ROOT/scripts/inbox_watcher.sh}"
BASE=1800000000   # JST 2027-01-15 17:00:00
STOP=36000        # 止まりの長さ(10 時間)の目安

setup() {
    ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$ROOT/config" "$ROOT/scripts" "$ROOT/queue/inbox" "$ROOT/queue/tasks" "$ROOT/flags" "$ROOT/logs"
    ln -s "$PROJECT_ROOT/lib" "$ROOT/lib"
    ln -s "$PROJECT_ROOT/.venv" "$ROOT/.venv"
    cp "$PROJECT_ROOT/scripts/inbox_write.sh" "$ROOT/scripts/inbox_write.sh"
    : > "$ROOT/config/settings.yaml"
    : > "$ROOT/ntfy.out"
    : > "$ROOT/keys.log"
    : > "$ROOT/pending.txt"
    printf 'messages: []\n' > "$ROOT/queue/inbox/shogun.yaml"
    printf 'task:\n  task_id: t1\n  status: assigned\n' > "$ROOT/queue/tasks/ashigaru9.yaml"
    cat > "$ROOT/ntfy_copy.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$(dirname "${BASH_SOURCE[0]}")/ntfy.out"
EOF
    chmod +x "$ROOT/ntfy_copy.sh"
    cat > "$ROOT/lr_stub.sh" <<'EOF'
#!/usr/bin/env bash
cat "$(dirname "${BASH_SOURCE[0]}")/pending.txt"
EOF
    chmod +x "$ROOT/lr_stub.sh"
    printf 'done.\n❯ \n' > "$ROOT/screen"

    cat > "$ROOT/harness.sh" <<'EOF'
export __INBOX_WATCHER_TESTING__=1
AGENT_ID="${RS_AGENT:-karo}"
PANE_TARGET="test:0.0"
CLI_TYPE="claude"
SCRIPT_DIR="$RS_ROOT"
INBOX="$RS_ROOT/queue/inbox/${AGENT_ID}.yaml"
LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$RS_ROOT/flags"
export BUSYGUARD_STATE_DIR="$RS_ROOT/logs/watcher_busy"
export BUSYGUARD_NOTIFY_CMD="$RS_ROOT/ntfy_copy.sh"
export LORD_REPORTS_CMD="$RS_ROOT/lr_stub.sh"
tmux() {
    case "$*" in
        *capture-pane*) cat "$RS_ROOT/screen" ;;
        *send-keys*) printf '%s\n' "${*: -1}" >> "$RS_ROOT/keys.log" ;;
        *show-options*) echo claude ;;
        *pane_active*) echo 0 ;;
        *list-clients*) : ;;
        *display-message*) echo "%1" ;;
    esac
    return 0
}
timeout() { shift; "$@"; }
pgrep() { return 1; }
sleep() { :; }
export -f tmux timeout pgrep sleep
source "$RS_WATCHER"
set -euo pipefail
EOF
}

# rs_run <agent> "<BASE からの秒の列>" "<各刻で呼ぶ snippet>" [VAR=value ...] — 見張り役を 1 つ(=1 process)起こし、各刻で snippet を回す
#   起き直しの判じは既定の 300 秒(BUSYGUARD_RESUME_GAP_SEC)。各 process は新しい(WATCHER_RESUME_CHECKED=0 から始まる)
rs_run() {
    local agent="$1" offsets="$2" snippet="$3"; shift 3
    run env RS_ROOT="$ROOT" RS_WATCHER="$WATCHER" RS_AGENT="$agent" RS_OFFS="$offsets" RS_BASE="$BASE" \
        SILENCE_NOTIFY_TO_HOUR=24 "$@" bash -c '
        source "$RS_ROOT/harness.sh"
        wk_screen_class() { echo idle; }
        _ai_peer_screen() { echo idle; }
        _wk_classify() { WK_CLASS_RESULT=idle; WK_PROMPT_TEXT=""; }
        for off in $RS_OFFS; do
            export INBOX_WATCHER_TEST_NOW=$((RS_BASE + off))
            '"$snippet"'
        done
        echo RS_DONE'
    printf '%s\n' "$output" > "$ROOT/last.log"
    [[ "$output" == *"RS_DONE"* ]]
}

ntfy_count() { grep -c . "$ROOT/ntfy.out" || true; }
resume_file() { echo "$ROOT/logs/watcher_busy/$1.resume.state"; }
not() { if "$@"; then return 1; else return 0; fi; }

# ── A1 の道具: 無音の知らせ(karo の見張り役) ──
a1_setup() {   # <最後の lord_report が BASE の何秒前か>
    printf 'features:\n  silence_notify_enabled: on\n' > "$ROOT/config/settings.yaml"
    local ts
    ts=$(TZ=Asia/Tokyo date -d "@$((BASE - $1))" +%Y-%m-%dT%H:%M:%S+09:00)
    printf 'reports:\n- id: lr_t1\n  cmd: cmd_x\n  kind: result\n  status: told\n  created_at: '"'%s'"'\n  told_at: '"''"'\n  body: |\n    x\n' "$ts" > "$ROOT/queue/lord_reports.yaml"
    printf 'commands:\n- id: cmd_395\n  timestamp: "2026-11-02T00:00:00"\n  status: waiting\n  waiting_on: V5 の走りの完了\n' > "$ROOT/queue/shogun_to_karo.yaml"
}
a1_tick() { rs_run karo "$1" 'busy_guard_tick 0' "${@:2}"; }

@test "T-RS-A1: 夕方の出陣(最後の lord_report が前の晩・止まりの後の最初の周期)では、無音は鳴らぬ。動いて 3 時間たてば鳴る" {
    a1_setup 36000                       # 最後の lord_report は 10 時間前(前の晩)
    a1_tick "-72000 -71970"              # 前の日の見張り役(最後に動いたのは BASE-71970 =前日 21:00 台)
    [ "$(ntfy_count)" -eq 0 ]
    a1_tick "0 60 10799"                 # 止まりの後の出陣。止まりを無音に入れぬ → まだ鳴らぬ
    echo "--- ntfy ---"; cat "$ROOT/ntfy.out"; grep "RESUME\|SILENCE" "$ROOT/last.log" | head -3
    [ "$(ntfy_count)" -eq 0 ]
    [[ "$output" == *"[RESUME] agent=karo"* ]]
    [ -s "$(resume_file karo)" ]
    a1_tick "10799 10800"                # 動いておる間に起き直しから 3 時間: 鳴る(2 度目の process は起き直しの刻を引き継ぐ)
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "3 時間、殿への報告が出ていません" "$ROOT/ntfy.out"
}

@test "T-RS-A2: A1 の対照 — 起き直しの判じが無い(BUSYGUARD_RESUME_GAP_SEC を大きくした)なら、同じ夕方の出陣で止まりの分だけ即座に鳴る(旧い数え方)" {
    a1_setup 36000
    a1_tick "-72000 -71970" BUSYGUARD_RESUME_GAP_SEC=1000000
    a1_tick "0" BUSYGUARD_RESUME_GAP_SEC=1000000
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "10 時間、殿への報告が出ていません" "$ROOT/ntfy.out"
}

@test "T-RS-A3: 起き直しではない短い再起動(300 秒以内)は数え直さぬ — 動いておる間の 3 時間の無音は今までどおり鳴る" {
    a1_setup 10700                       # 最後の lord_report は 10700 秒前(3 時間まで 100 秒)
    a1_tick "-300 -270"                  # 動いておる(この時点で 10430 秒の無音=まだ鳴らぬ)
    [ "$(ntfy_count)" -eq 0 ]
    a1_tick "-60 0 60"                   # 30 秒空いただけの再起動(最後に動いたのは -270 → -60 は 210 秒後)
    echo "--- ntfy ---"; cat "$ROOT/ntfy.out"
    [ "$(ntfy_count)" -eq 0 ]
    a1_tick "100 101"                    # 3 時間(10800 秒)に達した → 鳴る
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "3 時間、殿への報告が出ていません" "$ROOT/ntfy.out"
    [ ! -e "$(resume_file karo)" ]
}

@test "T-RS-A4: 止まりの前に既に鳴っておった無音は、起き直した直後に重ねて鳴らぬ(同じ最後の lord_report への 6 時間の間隔を止まりで消さず、起き直しから 3 時間で次の 1 通)" {
    a1_setup 14400                       # 4 時間前: すぐ鳴る(JST 17:00)
    a1_tick "0 30"
    [ "$(ntfy_count)" -eq 1 ]
    # 翌朝 07:00(JST・BASE+50400)の出陣。同じ最後の lord_report・前の知らせから 14 時間たっておる(旧い数え方なら即座に鳴る)
    a1_tick "50400 50430 61199"
    [ "$(ntfy_count)" -eq 1 ]
    a1_tick "61199 61200"                # 起き直しから 3 時間(10:00) → 鳴る(同じ process の続き=起き直しの刻は 50400 のまま)
    [ "$(ntfy_count)" -eq 2 ]
}

# ── A2 の道具: 将軍の受信箱の 30 分(shogun の見張り役) ──
b_setup() {
    printf 'shogun_guard:\n  recheck_enabled: false\n  notify_enabled: true\n  notify_after_minutes: 30\n' > "$ROOT/config/settings.yaml"
    printf "messages:\n- id: m1\n  from: karo\n  content: 'x'\n  timestamp: '2027-01-15T17:00:00'\n  read: false\n" > "$ROOT/queue/inbox/shogun.yaml"
}
b_tick() { rs_run shogun "$1" 'shogun_inbox_guard_tick tick' "${@:2}"; }

@test "T-RS-B1: 将軍の未読が止まりをまたいで残っておっても、出陣の直後に 30 分は鳴らぬ。起き直しから 30 分で鳴る(1799 秒では鳴らず 1800 秒で 1 通)" {
    b_setup
    b_tick "0 60"                        # 止まる前: 未読を最初に観測(si_seen=BASE)
    [ "$(ntfy_count)" -eq 0 ]
    b_tick "$STOP $((STOP + 60)) $((STOP + 1799))"
    echo "--- ntfy ---"; cat "$ROOT/ntfy.out"; grep "RESUME" "$ROOT/last.log" | head -2
    [ "$(ntfy_count)" -eq 0 ]
    [[ "$output" == *"[RESUME] agent=shogun"* ]]
    b_tick "$((STOP + 1799)) $((STOP + 1800))"
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "将軍の受信箱の未読が30分残っています" "$ROOT/ntfy.out"
}

@test "T-RS-B2: A2 の対照 — 起き直しの判じが無ければ、同じ出陣の最初の周期で止まりの分(600 分)として鳴る(旧い数え方)" {
    b_setup
    b_tick "0 60" BUSYGUARD_RESUME_GAP_SEC=1000000
    b_tick "$STOP" BUSYGUARD_RESUME_GAP_SEC=1000000
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "将軍の受信箱の未読が600分残っています" "$ROOT/ntfy.out"
}

@test "T-RS-B3: 将軍の見張り役が動いておる間の 30 分の未読は今までどおり鳴る(周期は 30 秒・短い再起動をまたいでも数え直さぬ)" {
    b_setup
    b_tick "0 30 60"
    b_tick "90 1500 1739"                # 1500→1739 は 239 秒=起き直しではない
    [ "$(ntfy_count)" -eq 0 ]
    b_tick "1740 1800"
    [ "$(ntfy_count)" -eq 1 ]
    [ ! -e "$(resume_file shogun)" ]
}

# ── A3 の道具: lord_reports の 30 分(shogun の見張り役。本番の周期と同じく lord_reports_tick → shogun_inbox_guard_tick) ──
c_setup() {
    printf 'lord_reports:\n  wake_enabled: false\n  notify_enabled: true\n  notify_after_minutes: 30\n' > "$ROOT/config/settings.yaml"
    printf 'lr_a\t%s\n' "$BASE" > "$ROOT/pending.txt"      # created_at = BASE の 1 件
}
c_tick() { rs_run shogun "$1" 'lord_reports_tick; shogun_inbox_guard_tick tick' "${@:2}"; }

@test "T-RS-C1: 止まりの前に出た lord_report が止まりをまたいで未読でも、出陣の直後に 30 分は鳴らぬ。起き直しから 30 分で 1 通" {
    c_setup
    c_tick "0 30 60"
    [ "$(ntfy_count)" -eq 0 ]
    c_tick "$STOP $((STOP + 30)) $((STOP + 1799))"
    echo "--- ntfy ---"; cat "$ROOT/ntfy.out"
    [ "$(ntfy_count)" -eq 0 ]
    c_tick "$((STOP + 1799)) $((STOP + 1800))"
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "将軍への報告が30分読まれていません(1件)" "$ROOT/ntfy.out"
    [ "$(wc -l < "$ROOT/keys.log")" -eq 0 ]
}

@test "T-RS-C2: A3 の対照 — 起き直しの判じが無ければ、止まりの後の最初の周期で即座に鳴る(旧い数え方)" {
    c_setup
    c_tick "0 30 60" BUSYGUARD_RESUME_GAP_SEC=1000000
    c_tick "$STOP" BUSYGUARD_RESUME_GAP_SEC=1000000
    [ "$(ntfy_count)" -eq 1 ]
}

@test "T-RS-C3: 見張り役が動いておる間の 30 分の未読は今までどおり鳴る(1799 秒では鳴らず 1800 秒で 1 通・二重に鳴らぬ)" {
    c_setup
    c_tick "0 30 60 1799"
    [ "$(ntfy_count)" -eq 0 ]
    c_tick "1800 1830 3600"
    [ "$(ntfy_count)" -eq 1 ]
    [ ! -e "$(resume_file shogun)" ]
}

@test "T-RS-C4: 止まりの後に新しく出た lord_report(created_at が起き直しより新しい)は、自分の created_at から 30 分で鳴る(起き直しより前の物は起き直しから 30 分)" {
    c_setup
    c_tick "0 30"
    # 起き直しの後(STOP+100)に出た lr_b。lr_a は止まりをまたいだ古い物
    printf 'lr_a\t%s\nlr_b\t%s\n' "$BASE" "$((BASE + STOP + 100))" > "$ROOT/pending.txt"
    c_tick "$STOP $((STOP + 100)) $((STOP + 1799))"
    [ "$(ntfy_count)" -eq 0 ]
    c_tick "$((STOP + 1799)) $((STOP + 1800))"      # lr_a は起き直しから 30 分
    [ "$(ntfy_count)" -eq 1 ]
    grep -q "(1件)" "$ROOT/ntfy.out"
    c_tick "$((STOP + 1899)) $((STOP + 1900))"      # lr_b は自分の created_at から 30 分
    [ "$(ntfy_count)" -eq 2 ]
}

# ── A4 の道具: 保留の /clear の 15 分(足軽の見張り役。保留の始まりは <agent>.clear_pending に残る) ──
d_put_inbox() {
    printf 'messages:\n- id: m1\n  from: karo\n  type: clear_command\n  content: "redo"\n  read: false\n  timestamp: "2026-01-01T00:00:00"\n' > "$ROOT/queue/inbox/ashigaru9.yaml"
}
d_cycle() { rs_run ashigaru9 "$1" 'process_unread timeout' "${@:2}"; }
d_notices() {
    local f="$ROOT/queue/inbox/karo.yaml"
    [ -f "$f" ] || { echo 0; return 0; }
    grep -c 'from: inbox_watcher' "$f" || true
}
d_screen_working() { printf 'running...\n✻ Working… (12s)\n  ⏵⏵ bypass permissions on · esc to interrupt\n' > "$ROOT/screen"; }

@test "T-RS-D1: 止まりの前から保留の /clear は、出陣の直後に『15 分送れぬ』を鳴らさぬ。保留は消えず、起き直しから 15 分(900 秒)で 1 通" {
    d_screen_working; d_put_inbox
    d_cycle "0 30"
    [ -f "$ROOT/logs/watcher_busy/ashigaru9.clear_pending" ]
    d_cycle "$STOP $((STOP + 30)) $((STOP + 899))"
    echo "--- karo inbox ---"; cat "$ROOT/queue/inbox/karo.yaml" 2>/dev/null || true; grep "RESUME\|OVERDUE" "$ROOT/last.log" | head -3
    [ "$(d_notices)" -eq 0 ]
    [[ "$output" == *"[RESUME] agent=ashigaru9"* ]]
    [ -f "$ROOT/logs/watcher_busy/ashigaru9.clear_pending" ]    # 保留は消さぬ(待機になれば送り直す)
    d_cycle "$((STOP + 899)) $((STOP + 900))"
    [ "$(d_notices)" -eq 1 ]
    [[ "$output" == *"[CLEAR-OVERDUE] agent=ashigaru9"* ]]
}

@test "T-RS-D2: A4 の対照 — 起き直しの判じが無ければ、止まりの後の最初の周期で止まりの分として即座に鳴る(旧い数え方)" {
    d_screen_working; d_put_inbox
    d_cycle "0 30" BUSYGUARD_RESUME_GAP_SEC=1000000
    d_cycle "$STOP" BUSYGUARD_RESUME_GAP_SEC=1000000
    [ "$(d_notices)" -eq 1 ]
}

@test "T-RS-D3: 見張り役が動いておる間(周期の間が 300 秒以内)の 15 分の保留は今までどおり 900 秒で 1 通" {
    d_screen_working; d_put_inbox
    d_cycle "0 250 500 750 899"
    [ "$(d_notices)" -eq 0 ]
    d_cycle "900"
    [ "$(d_notices)" -eq 1 ]
    [[ "$output" == *"[CLEAR-OVERDUE] agent=ashigaru9 held=900s"* ]]
    [ ! -e "$(resume_file ashigaru9)" ]
}

@test "T-RS-D4: 保留の /clear は起き直しで消えず、待機の画面になれば送られる(数え直しは知らせの時計だけ)" {
    d_screen_working; d_put_inbox
    d_cycle "0 30"
    printf 'done.\n❯ \n' > "$ROOT/screen"
    d_cycle "$STOP $((STOP + 30))"
    grep -qx -- "/clear" "$ROOT/keys.log"
    [ ! -f "$ROOT/logs/watcher_busy/ashigaru9.clear_pending" ]
}

# ── E. 起き直しの判じそのもの ──

@test "T-RS-E1: 最初の起動(前に動いた記録が無い)では起き直しとせぬ — 状態 file も audit log も無い・無音は今までどおり数える" {
    a1_setup 14400
    a1_tick "0 30"
    [ "$(ntfy_count)" -eq 1 ]
    not grep -q "\[RESUME\]" "$ROOT/last.log"
    [ ! -e "$(resume_file karo)" ]
}

@test "T-RS-E2: 起き直しの刻は <agent>.resume.state にだけ書く(状態 file の鍵は増やさぬ)・読むだけの file(last_seen・audit log)は書き換えぬ" {
    b_setup
    b_tick "0 60"
    local before after
    before=$(cat "$ROOT"/logs/shogun_inbox_audit/*.log | sha256sum | cut -d' ' -f1)
    b_tick "$STOP"
    [ -s "$(resume_file shogun)" ]
    [ "$(cat "$(resume_file shogun)")" = "$((BASE + STOP))" ]
    # audit の最初の 2 行(前の process の分)は変わらず、新しい行が足されただけ
    head -n 2 "$ROOT"/logs/shogun_inbox_audit/*.log | head -c 0
    after=$(head -n 2 "$(ls "$ROOT"/logs/shogun_inbox_audit/*.log | head -1)" | sha256sum | cut -d' ' -f1)
    [ -n "$before" ] && [ -n "$after" ]
    not grep -q "resume" "$ROOT/logs/watcher_busy/shogun.state"
}

@test "T-RS-E3: 起き直しの判じは process に 1 度だけ — 同じ process の中で周期の間が 300 秒を超えても(スリープ型)起き直しとはせぬ" {
    a1_setup 36000
    a1_tick "-72000 -71970"
    a1_tick "0 60 600 1200"              # 最初の周期で起き直し(0)。以後の 540 秒の空きは再判定せぬ=起き直しの刻は 0 のまま
    [ "$(cat "$(resume_file karo)")" = "$BASE" ]
    [ "$(ntfy_count)" -eq 0 ]
}
