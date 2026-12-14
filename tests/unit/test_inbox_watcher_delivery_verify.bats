#!/usr/bin/env bats
# test_inbox_watcher_delivery_verify.bats — cmd_309 / subtask_309_T2
#   見張り役(inbox_watcher)が打った文(起動の口上・合図 inboxN・/clear)が、送った後も入力欄に残って黙って止まる事故への備え
#   (scripts/inbox_watcher.sh の delivery_verify)を示す。設計の正: queue/reports/cmd309_rca.md の §2・§3.2・§5。
#
#   事故の型(2026-11-27): 幅52×高24の pane で口上(330字)が8行に折り返り、入力欄が7行で頭打ちになって ❯ の行が画面の外へ押し出され、
#   関門(_wk_classify)が入力欄を見つけられず Enter を止め、関数は黙って終わった。残った口上の「working」が働き中の目印に合い、
#   /clear の送り直しも止まりの追跡も塞がれた。軍師の型(00:21〜)は、陣が送っておらぬ他人の字が入力欄に居て、関門が正しく止めた。
#
# 隔離(test_inbox_watcher_keygate.bats に倣う):
#   - 試験ごとに $BATS_TEST_TMPDIR に使い捨ての木を作り、見張り役を複製して __INBOX_WATCHER_TESTING__=1 で source する。
#   - 専用 TMUX_TMPDIR の別 tmux サーバに偽の画面を立てる。生きた陣(multiagent / shogun)には繋がらぬ。
#     記録つき tmux ラッパ($WORK/bin/tmux)は、TMUX_TMPDIR が使い捨て配下でなければ exit 97 で中継を拒み、send-keys を1回ずつ KEYLOG へ記録する。
#   - 偽の inbox_write.sh($WORK/scripts/)と偽の ntfy(BUSYGUARD_NOTIFY_CMD)は呼ばれた回数・引数を記録するだけ。本物の ntfy は送らぬ。
#   - 偽の入力欄(fakebox.py)は Claude Code の入力欄の振る舞いを真似る: 二本の罫線に挟まれ、7行で頭打ち、超えれば上の罫線に ↑ N more を出して
#     先頭の行を画面の外へ押し出す。C-u で見た目の最後の1行を消し、Enter で送信(受理した文を recv.log へ)・働き中の表示に変わる。
#     Enter を捨てる(FB_DROP_ENTER)・C-u が効かぬ(FB_CU_MODE=noop)・1字ずつしか消えぬ(FB_CU_MODE=char)も作れる。
#   - 材料の実画面: tests/fixtures/claude_screens/ の scrolled_input_ours.ansi(2026-11-27 17:40 の足軽6の実画面・-e つき)ほか。
#
# T-DV-B*  材料・関数の存在 / wk_input_box の四値と罠     T-DV-O*  flag off(節なし・off・誤記)・既定 off・observe は今の版と同じ送り
# T-DV-P*  予防(Enter を ours で許す)・検知と1回の送り直し   T-DV-F*  他人の字・読めぬ画面は触らぬ
# T-DV-R*  送り直しは1回・残れば知らせる                    T-DV-C*  C-u の上限と進み
# T-DV-K*  使わぬキー・送信口が1本                          T-DV-S*  将軍の除外・足軽ごとの指定
# T-DV-N*  他人の字の知らせの分数(家老・殿)
#
# 書き方の注意: 文の頭の `! cmd` は bash の errexit では失敗しても試験を落とさぬ(否定は免除される)。「出ぬ・無い」の確かめは
#   `if cmd; then false; fi` で書く(2026-11-27 変異の試験で、`! grep` の確かめが C-c を見逃すと判った)。

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
BASE_WATCHER_COMMIT="c855812"   # cmd_309 の実装(delivery_verify)が入る前の scripts/inbox_watcher.sh(= 今の版)
OLD_WATCHER=""                  # setup() が $BATS_TEST_TMPDIR へ git show で取り出して埋める
FX_DIR="$SCRIPT_DIR/tests/fixtures/claude_screens"
NEW_WATCHER="${DV_WATCHER_UNDER_TEST:-$SCRIPT_DIR/scripts/inbox_watcher.sh}"   # 既定は本番。試験の試験(変異を入れた写しに当てて、試験が落ちることを確かめる)にだけ環境変数で差し替える

# 起動の口上。cmd_317 C1 の前の既定の文(330 字・足軽9用)。52 桁の pane では 8 行に折り返して `↑ 1 more` に畳まれ、口上の Enter が止まる
#   事故の型(T0)を作る文であり、delivery_verify の試験はこの型を再現して検知・送り直しを確かめる。ゆえに、これらの試験は見張り役の
#   get_startup_prompt をこの文へ差し替えて(write_preamble の KG_LONG_PROMPT)走らせる。実画面の写し(足軽3・6)にも残っている字。
SP9="Session Start — do ALL of this in one turn, do NOT stop early: 1) tmux display-message to identify yourself. 2) Read queue/tasks/ashigaru9.yaml. 3) Read queue/inbox/ashigaru9.yaml, mark read:true. 4) Read context_files. 5) Execute the assigned task to completion — edit files, run commands, write reports. Keep working until done."
# cmd_317 C1 で短くした今の既定の文(足軽9用)。T-DV-B1 が、差し替え無しの新版が実際に打つ文と一致することを確かめる
SP9_NEW="Session Start: read queue/tasks/ashigaru9.yaml and do the task."

setup() {
    WORK="$BATS_TEST_TMPDIR/w"
    export WORK
    OLD_WATCHER="$BATS_TEST_TMPDIR/inbox_watcher.$BASE_WATCHER_COMMIT.sh"
    git -C "$SCRIPT_DIR" show "$BASE_WATCHER_COMMIT:scripts/inbox_watcher.sh" > "$OLD_WATCHER"
    [ -s "$OLD_WATCHER" ]
    mkdir -p "$WORK/scripts" "$WORK/lib" "$WORK/config" "$WORK/queue/inbox" "$WORK/queue/tasks" \
             "$WORK/queue/metrics" "$WORK/flags" "$WORK/tmux" "$WORK/logs" "$WORK/bin" "$WORK/screens" "$WORK/out"
    for f in "$SCRIPT_DIR"/lib/*.sh; do cp -n "$f" "$WORK/lib/" 2>/dev/null || true; done
    cp "$SCRIPT_DIR/scripts/ntfy.sh" "$WORK/scripts/ntfy.sh"
    if [ -f "$SCRIPT_DIR/config/settings.yaml" ]; then
        cp "$SCRIPT_DIR/config/settings.yaml" "$WORK/config/settings.yaml"
    else
        cp "$SCRIPT_DIR/config/settings.yaml.example" "$WORK/config/settings.yaml"
    fi
    ln -s "$SCRIPT_DIR/.venv" "$WORK/.venv"
    settings_drop busy_guard
    settings_drop delivery_verify
    settings_pin_flags
    REAL_TMUX="$(command -v tmux)"
    export REAL_TMUX
    KEYLOG="$WORK/keys.log"; export KEYLOG
    : > "$KEYLOG"; : > "$WORK/recv.log"; : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"

    # 記録つき tmux ラッパ(使い捨てサーバ以外へは中継しない)。1送信=1行: KEY<TAB>Enterを含むか<TAB>キー名(文字列は長さだけ)
    cat > "$WORK/bin/tmux" <<'EOF'
#!/usr/bin/env bash
case "${TMUX_TMPDIR:-}" in
  "$KG_WORK"/*) ;;
  *) echo "keylog tmux shim: REFUSE (TMUX_TMPDIR is not the disposable server)" >&2; exit 97 ;;
esac
if [ -n "${TMUX:-}" ]; then echo "keylog tmux shim: REFUSE (TMUX set)" >&2; exit 97; fi
sub=""; for a in "$@"; do case "$a" in -*) ;; *) sub="$a"; break ;; esac; done
printf '%s\n' "$sub" >> "$KG_WORK/tmuxcmds.log"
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
    # 偽の pgrep(何も見つからぬ)。見張り役の agent_has_self_watch は `pgrep -f "inotifywait.*inbox/${AGENT_ID}.yaml"` で
    # 『その agent の自己監視が生きているか』を読み、生きていれば合図を見送る。T-DV-S1 は AGENT_ID=shogun で走るため、
    # 生きた陣の将軍の inotifywait(30秒周期で出たり消えたり)に当たると、今の版の走りだけキー 0 行になって揺れた
    # (2026-11-27 QC1 の『単独 7 回で 1 回』・足軽4 の 10 回走りの 10 回目で捕まえた)。生きた陣のプロセスに左右されぬよう塞ぐ
    cat > "$WORK/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$WORK/bin/pgrep"
    export KG_WORK="$WORK"

    # 偽の inbox_write.sh: 呼ばれた引数を1行(TAB区切り)で記録するだけ
    cat > "$WORK/scripts/inbox_write.sh" <<'EOF'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s\t' "$a"; done; printf '\n'; } >> "$(dirname "${BASH_SOURCE[0]}")/../inbox_calls.log"
exit 0
EOF
    chmod +x "$WORK/scripts/inbox_write.sh"
    cat > "$WORK/notify_copy.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$(dirname "${BASH_SOURCE[0]}")/notify.out"
EOF
    chmod +x "$WORK/notify_copy.sh"

    # 静的な偽画面(ファイルをそのまま描き、受け取った入力を recv.log へ)
    cat > "$WORK/staticpane.sh" <<'EOF'
#!/usr/bin/env bash
file="$1"; recv="$2"
trap '' INT
stty -echo 2>/dev/null
printf '%s' "$(cat "$file")"
exec cat >> "$recv"
EOF
    chmod +x "$WORK/staticpane.sh"

    write_fakebox

    cat > "$WORK/queue/tasks/ashigaru9.yaml" <<'EOF'
task:
  task_id: subtask_999_A
  status: assigned
EOF
    write_inbox_n 1
}

teardown() {
    stop_pane
}

# ── 偽の入力欄(Claude Code の入力欄の振る舞いを真似る)──
write_fakebox() {
    cat > "$WORK/fakebox.py" <<'PYEOF'
#!/usr/bin/env python3
import os, sys, tty, termios, codecs, textwrap, signal
W = int(os.environ.get("FB_W", "52"))
ROWS = int(os.environ.get("FB_ROWS", "7"))
RECV = os.environ.get("FB_RECV", "/dev/null")
DROP = int(os.environ.get("FB_DROP_ENTER", "0"))
CU_MODE = os.environ.get("FB_CU_MODE", "line")
MANGLE = os.environ.get("FB_MANGLE", "")            # dropfirst: 空の入力欄に最初に打たれた 1 字だけが落ちる(打った文が Enter の前に崩れる形。穴 J の試験)
PLACEHOLDER = os.environ.get("FB_PLACEHOLDER", "")  # 空の入力欄に薄字(SGR 2)の提案文を出す。1 字でも打てば消える
mangled = False
NBSP = " "
buf = ""
hist = []
working = False
if os.environ.get("FB_INIT"):
    buf = open(os.environ["FB_INIT"], encoding="utf-8").read().strip("\n")
if os.environ.get("FB_HISTORY"):
    hist = open(os.environ["FB_HISTORY"], encoding="utf-8").read().split("\n")
    while hist and hist[-1] == "":
        hist.pop()

def wrap(s):
    out = []
    if s == "":
        return out
    for para in s.split("\n"):
        out.extend(textwrap.wrap(para, width=W - 4, replace_whitespace=False, drop_whitespace=True, break_long_words=True) or [""])
    return out

def render():
    lines = wrap(buf)
    hidden = max(0, len(lines) - ROWS)
    shown = lines[-ROWS:] if lines else []
    out = []
    out.extend(hist[-6:])
    if working:
        out.append("✻ Cogitating… (3s · ↓ 1.2k tokens · esc to interrupt)")
    out.append("⚔ 足軽九番" + " " * 30 + "[-]")
    out.append("")
    if hidden:
        head = "─── ↑ %d more " % hidden
        out.append(head + "─" * max(3, W - len(head)))
    else:
        out.append("─" * W)
    if not shown:
        out.append("❯" + NBSP + (("\x1b[2m" + PLACEHOLDER + "\x1b[0m") if PLACEHOLDER else ""))
    else:
        for i, l in enumerate(shown):
            out.append(("❯ " if (i == 0 and not hidden) else "  ") + l)
    out.append("─" * W)
    out.append("  ⏵⏵ bypass permissions on (shift+tab to cycle)" + (" · esc to interrupt" if working else ""))
    sys.stdout.write("\x1b[2J\x1b[H" + "\r\n".join(out))
    sys.stdout.flush()

def submit():
    global buf, working
    if buf == "":
        return
    with open(RECV, "a", encoding="utf-8") as f:
        f.write(buf + "\n")
    hist.append("❯ " + buf)
    buf = ""
    working = True

def cu():
    global buf
    if CU_MODE == "noop":
        return
    if CU_MODE == "char":
        buf = buf[:-1]
        return
    lines = wrap(buf)
    buf = "\n".join(lines[:-1]) if lines else ""

def main():
    global buf, DROP, mangled
    fd = sys.stdin.fileno()
    old = termios.tcgetattr(fd)
    tty.setraw(fd)
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    dec = codecs.getincrementaldecoder("utf-8")(errors="ignore")
    render()
    try:
        while True:
            data = os.read(fd, 4096)
            if not data:
                break
            for ch in dec.decode(data):
                if ch == "\x04":
                    return
                elif ch in ("\r", "\n"):
                    if DROP > 0:
                        DROP -= 1
                    else:
                        submit()
                elif ch == "\x15":
                    cu()
                elif ch == "\x03" or ch == "\x1b":
                    pass
                elif ch >= " ":
                    if MANGLE == "dropfirst" and not mangled and buf == "":
                        mangled = True
                        continue
                    buf += ch
            render()
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old)
main()
PYEOF
}

# ── 道具 ──

iso_tmux() { env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$WORK/tmux" "$REAL_TMUX" "$@"; }

# settings_drop <節の名前> — 試験用の settings の写しから、その最上位の節を取り除く(他は残す)
settings_drop() {
    "$SCRIPT_DIR/.venv/bin/python3" - "$WORK/config/settings.yaml" "$1" <<'EOF'
import sys, yaml
p, key = sys.argv[1], sys.argv[2]
with open(p, encoding="utf-8") as f:
    d = yaml.safe_load(f) or {}
d.pop(key, None)
with open(p, "w", encoding="utf-8") as f:
    yaml.safe_dump(d, f, allow_unicode=True, sort_keys=False)
EOF
}

# settings_pin_flags — 写した settings の features の旗を、試験が当てにする値に固定する(本物の settings は替えぬ)。
# 本物の旗を替えても結果が動かぬように: frozen_screen_notify=observe(on だと固まった画面の知らせが家老の inbox へ 1 通余分に出る)・
# silence_notify_enabled=off(on だと待ちの分岐から殿への知らせが混じりうる)。
settings_pin_flags() {
    "$SCRIPT_DIR/.venv/bin/python3" - "$WORK/config/settings.yaml" <<'EOF'
import sys, yaml
p = sys.argv[1]
with open(p, encoding="utf-8") as f:
    d = yaml.safe_load(f) or {}
feat = d.get("features")
if not isinstance(feat, dict):
    feat = {}
feat["frozen_screen_notify"] = "observe"
feat["silence_notify_enabled"] = "off"
d["features"] = feat
with open(p, "w", encoding="utf-8") as f:
    yaml.safe_dump(d, f, allow_unicode=True, sort_keys=False)
EOF
}

# settings_fresh — 試験用の settings を元の写しから作り直す(busy_guard・delivery_verify の節は無し。壊れた YAML の後の復旧にも)
settings_fresh() {
    if [ -f "$SCRIPT_DIR/config/settings.yaml" ]; then
        cp "$SCRIPT_DIR/config/settings.yaml" "$WORK/config/settings.yaml"
    else
        cp "$SCRIPT_DIR/config/settings.yaml.example" "$WORK/config/settings.yaml"
    fi
    settings_drop busy_guard
    settings_drop delivery_verify
    settings_pin_flags
}

# set_dv <mode> [<key: value>...] — delivery_verify 節を書く(例: set_dv enforce "agents: [ashigaru9]" "cu_max: 5")
set_dv() {
    settings_fresh
    local mode="$1"; shift
    { echo "delivery_verify:"; echo "  mode: $mode"; local l; for l in "$@"; do echo "  $l"; done; } >> "$WORK/config/settings.yaml"
}
# set_dv_raw <生の文> — settings に生の文を足す(誤記・型違い・壊れた YAML の試験)
set_dv_raw() { settings_fresh; printf '%s\n' "$1" >> "$WORK/config/settings.yaml"; }

write_inbox_n() {   # write_inbox_n <未読の件数> — 足軽9の未読 task_assigned を n 件
    local n="$1" i
    printf 'messages:\n' > "$WORK/queue/inbox/ashigaru9.yaml"
    for ((i = 1; i <= n; i++)); do
        printf -- '- cmd_id: cmd_999\n  content: タスクYAMLを読んで作業開始せよ。\n  from: karo\n  id: msg_t%s\n  read: false\n  task_id: subtask_999_A\n  timestamp: "2026-11-27T22:00:00"\n  type: task_assigned\n' "$i" >> "$WORK/queue/inbox/ashigaru9.yaml"
    done
}

install_watcher() {
    cp "$1" "$WORK/scripts/inbox_watcher.sh"
    chmod +x "$WORK/scripts/inbox_watcher.sh"
}

wait_nonblank() {
    local i
    for i in $(seq 1 40); do
        if iso_tmux capture-pane -t bgt:0.0 -p 2>/dev/null | grep -q -E '[^[:space:]]'; then return 0; fi
        sleep 0.25
    done
    return 1
}

# wait_box_ready — 偽の入力欄が枠(罫線2本)と状態行まで描き終え、画面が2回続けて同じになるまで待つ。
#   wait_nonblank は「空白でない字が1字出た」で戻るため、描き終える前に関門が画面を読む余地を残していた。
#   T-DV-S1 の揺れの主因は別(setup の偽の pgrep の訳)だが、描き終わりを待つ備えは残す。罫線は ─ が3つ以上続く行、状態行は ⏵⏵。
wait_box_ready() {
    local i cap prev=""
    for i in $(seq 1 80); do
        cap="$(iso_tmux capture-pane -t bgt:0.0 -p 2>/dev/null || true)"
        if [ "$(printf '%s\n' "$cap" | grep -c '───')" -ge 2 ] && printf '%s\n' "$cap" | grep -q '⏵⏵'; then
            if [ "$cap" = "$prev" ]; then return 0; fi
            prev="$cap"
        fi
        sleep 0.15
    done
    return 1
}

# start_static <画面のファイル> — 静的な偽画面(幅200×高24。キーで画面は変わらぬ。実画面の写しの罫線が折り返らぬ幅)
start_static() {
    iso_tmux new-session -d -s bgt -x "${SP_W:-200}" -y 24 "bash $WORK/staticpane.sh $1 $WORK/recv.log"
    iso_tmux set-option -p -t bgt:0.0 @agent_cli claude
    wait_nonblank
}

# start_box [VAR=val...] — 偽の入力欄(FB_W FB_ROWS FB_INIT FB_HISTORY FB_DROP_ENTER FB_CU_MODE を環境変数で渡す)
start_box() {
    local envs="" kv
    for kv in "$@"; do envs="$envs $(printf '%q' "$kv")"; done
    iso_tmux new-session -d -s bgt -x "${FB_W:-52}" -y 24 "env FB_RECV=$WORK/recv.log FB_W=${FB_W:-52} $envs python3 -I $WORK/fakebox.py"
    iso_tmux set-option -p -t bgt:0.0 @agent_cli claude
    wait_nonblank
    wait_box_ready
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

# 運転台の前置き: 見張り役を source し、本番と同じ厳しさ(set -euo pipefail)にする。sleep は短く(偽の入力欄の描き直しを待つ余裕は残す)
write_preamble() {
    cat > "$WORK/preamble.sh" <<'EOF'
export PATH="$KG_WORK/bin:$PATH"
export __INBOX_WATCHER_TESTING__=1
export AGENT_ID="${KG_AGENT:-ashigaru9}"
export PANE_TARGET=bgt:0.0
export CLI_TYPE=claude
export SCRIPT_DIR="$KG_WORK"
export INBOX="$KG_WORK/queue/inbox/ashigaru9.yaml"
export LOCKFILE="${INBOX}.lock"
export IDLE_FLAG_DIR="$KG_WORK/flags"
export METRICS_FILE="$KG_WORK/queue/metrics/ashigaru9_selfwatch.yaml"
export BUSYGUARD_STATE_DIR="$KG_WORK/logs/watcher_busy"
export BUSYGUARD_NOTIFY_CMD="${KG_NOTIFY_CMD:-$KG_WORK/notify_copy.sh}"
export TMUX_TMPDIR="$KG_WORK/tmux"
unset TMUX TMUX_PANE
source "$KG_WORK/scripts/inbox_watcher.sh"
set -euo pipefail
sleep() { command sleep 0.15; }
# cmd_317 C1: 口上の文を、事故の型(T0)を作る旧い長い文へ差し替える(空なら差し替えず、見張り役の既定の文のまま)
if [ -n "${KG_LONG_PROMPT:-}" ]; then
    get_startup_prompt() { printf '%s' "${KG_LONG_PROMPT//ashigaru9/$AGENT_ID}"; }
fi
EOF
}

run_snippet() {   # run_snippet <bash 断片> [env...]
    local snippet="$1"; shift
    write_preamble
    printf '%s\n' "$snippet" > "$WORK/snippet.sh"
    run env KG_WORK="$WORK" KG_LONG_PROMPT="$SP9" "$@" bash -c 'source "$KG_WORK/preamble.sh"; source "$KG_WORK/snippet.sh"'
    printf '%s\n' "$output" > "$WORK/snippet.log"
}

# 材料の画面を $WORK/screens/ に作る(printf で書いた静的な画面)
RULE='────────────────────────────────────────────────────'
mkscreen() {   # mkscreen <名前> <本文> — 本文はそのまま(printf '%b')
    printf '%b' "$2" > "$WORK/screens/$1.txt"
}

# box_of <画面のファイル> [送った文] — 静的な画面で wk_input_box を呼び『値 SCROLLED=n』の1行を得る
box_of() {
    install_watcher "$NEW_WATCHER"
    start_static "$1"
    run_snippet 'wk_input_box "$KG_SENT" > "$KG_WORK/box.out" || true; echo "BOX=$(tail -1 "$KG_WORK/box.out" | tr -d "[:space:]") SCROLLED=${WK_BOX_SCROLLED:-unset}"' KG_SENT="${2:-}"
    stop_pane
    echo "$output" | tail -1
}

keys_total() { grep -c '^KEY' "$KEYLOG" || true; }
keys_enter() { grep -c -P '^KEY\t1\t' "$KEYLOG" || true; }
keys_cu() { grep -c -P '\tC-u$' "$KEYLOG" || true; }

# 送信口の運転: 偽の入力欄を立て、見張り役(old=今の版 / new=いまの scripts/)の送信口を1つ走らせ、記録を $WORK/out/<tag>.* へ残す
#   run_port <old|new> <startup|nudge|clear> <tag> [FB_...=...]   — 見張り役側の環境は RUN_ENV(配列)で足す
RUN_ENV=()
write_port_driver() {
    cat > "$WORK/port.sh" <<'EOF'
export ASW_PHASE=1
touch "$IDLE_FLAG_DIR/shogun_idle_${AGENT_ID}"
NEW_CONTEXT_SENT=0; STARTUP_PROMPT_SENT=0; LAST_CLEAR_TS=0; LAST_NUDGE_TS=0; LAST_NUDGE_COUNT=""; LAST_ASSIGNMENT_TS=0; FIRST_UNREAD_SEEN=0
if [ -n "${KG_STUB:-}" ]; then source "$KG_WORK/stub.sh"; fi
case "$KG_PORT" in
    startup) send_startup_prompt || true ;;
    nudge)   for _c in $(seq 1 "${KG_CYCLES:-1}"); do send_wakeup 1 || true; done ;;
    clear)   send_cli_command /clear && echo "SEND_RC=0" || echo "SEND_RC=$?" ;;
esac
echo PORT_DONE
EOF
    cat > "$WORK/stub.sh" <<'EOF'
wk_input_box() { echo "wk_input_box" >> "$KG_WORK/dv_called"; return 1; }
wk_recover_residue() { echo "wk_recover_residue" >> "$KG_WORK/dv_called"; return 1; }
EOF
}

run_port() {
    local who="$1" port="$2" tag="$3"; shift 3
    : > "$KEYLOG"; : > "$WORK/recv.log"; : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"; rm -f "$WORK/dv_called"
    if [ "$who" = old ]; then install_watcher "$OLD_WATCHER"; else install_watcher "$NEW_WATCHER"; fi
    start_box "$@"
    write_port_driver
    run_snippet 'source "$KG_WORK/port.sh"' KG_PORT="$port" WK_STARTUP_WAIT_TRIES=1 "${RUN_ENV[@]}"
    [[ "$output" == *"PORT_DONE"* ]]
    command sleep 0.5
    cp "$KEYLOG" "$WORK/out/$tag.keys"; cp "$WORK/recv.log" "$WORK/out/$tag.recv"; cp "$WORK/snippet.log" "$WORK/out/$tag.log"
    cp "$WORK/notify.out" "$WORK/out/$tag.notify"; cp "$WORK/inbox_calls.log" "$WORK/out/$tag.inbox"; cp "$WORK/tmuxcmds.log" "$WORK/out/$tag.cmds"
    stop_pane
}

# run_verify <SENT> <tag> [FB_...=...] — 偽の入力欄に残りを置き(FB_INIT)、wk_verify_delivered を直接1回呼ぶ(RUN_ENV で見張り役の環境を足す)
run_verify() {
    local sent="$1" tag="$2"; shift 2
    : > "$KEYLOG"; : > "$WORK/recv.log"; : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"
    install_watcher "$NEW_WATCHER"
    start_box "$@"
    run_snippet 'wk_begin_seq "${KG_PORT:-startup-prompt}"; WK_SEQ_OPEN=1
        for _c in $(seq 1 "${KG_CALLS:-1}"); do wk_verify_delivered "$KG_SENT" || echo "VERIFY_RC=$?"; done
        echo VERIFY_DONE' KG_SENT="$sent" "${RUN_ENV[@]}"
    [[ "$output" == *"VERIFY_DONE"* ]]
    command sleep 0.5
    cp "$KEYLOG" "$WORK/out/$tag.keys"; cp "$WORK/recv.log" "$WORK/out/$tag.recv"; cp "$WORK/snippet.log" "$WORK/out/$tag.log"
    cp "$WORK/notify.out" "$WORK/out/$tag.notify"; cp "$WORK/inbox_calls.log" "$WORK/out/$tag.inbox"; cp "$WORK/tmuxcmds.log" "$WORK/out/$tag.cmds"
    stop_pane
}

# cmds_cmp <port> <今の版の .cmds> <新版の .cmds> — tmux への呼び出しの列を比べる。
#   /clear の口(clear)だけは、穴 J の直しで『打つ前』と『Enter の前』に入力の行を読む(capture-pane)ぶん、読みが増えてよい。
#   増えてよいのは capture-pane だけ: それを除いた列(send-keys・show-options ほか)は一字違わず、capture-pane は今の版以上。
#   起動の口上・合図の口は読みも増えぬ(従来どおり全く同じ列)。
cmds_cmp() {
    if [ "$1" = clear ]; then
        diff <(grep -v '^capture-pane$' "$2") <(grep -v '^capture-pane$' "$3")
        [ "$(grep -c '^capture-pane$' "$3" || true)" -ge "$(grep -c '^capture-pane$' "$2" || true)" ]
    else
        diff "$2" "$3"
    fi
}

init_file() { printf '%s\n' "$1" > "$WORK/fb_init.txt"; echo "$WORK/fb_init.txt"; }
ncount() { grep -c . "$WORK/notify.out" || true; }
icount() { grep -c . "$WORK/inbox_calls.log" || true; }
recover_line() { grep '\[DELIVERY-RECOVER\]' "$1" | tail -1; }

# ═══════════════════════════════════════════════════════════════
# B. 材料・関数の存在 / wk_input_box の四値と罠(設計 §2.1・§5-3)
# ═══════════════════════════════════════════════════════════════

@test "T-DV-B0: 設計 §2 の関数が scripts/inbox_watcher.sh にある(wk_input_box・wk_verify_delivered・wk_recover_residue・_read_delivery_verify_settings)" {
    install_watcher "$NEW_WATCHER"
    run_snippet 'for f in wk_input_box wk_verify_delivered wk_recover_residue _read_delivery_verify_settings; do
        if type "$f" >/dev/null 2>&1; then echo "have:$f"; else echo "MISSING:$f"; fi
    done'
    echo "$output"
    if echo "$output" | grep -q "^MISSING:"; then false; fi
}

@test "T-DV-B1: 試験の前提 — 口上の定数 SP9 は send_startup_prompt が実際に打つ文と一致し、実画面の写し(足軽6)の入力欄の字はその連続した一部" {
    install_watcher "$OLD_WATCHER"   # cmd_317 C1 の前の版(flag に依らぬ)で『実際に打つ文』を採る(口上の差し替え無し)。折り返さぬ幅 200 の画面で(T0 の幅では Enter が止まる=事故の型そのもの)
    FB_W=200 start_box
    write_port_driver
    run_snippet 'source "$KG_WORK/port.sh"' KG_PORT=startup WK_STARTUP_WAIT_TRIES=1 KG_LONG_PROMPT=
    [[ "$output" == *"PORT_DONE"* ]]
    command sleep 0.5
    echo "recv: $(cat "$WORK/recv.log")"
    [ "$(cat "$WORK/recv.log")" = "$SP9" ]
    stop_pane
    # 実画面の写し(足軽6)に見える入力欄の字(空白を全て抜く)は、足軽6の口上(空白を全て抜く)の連続した一部
    local seen sent
    seen="$(LC_ALL=C.UTF-8 sed -n '/↑ 1 more/,$p' "$FX_DIR/scrolled_input_ours.ansi" | sed 1d | sed -E 's/\x1b\[[0-9;]*m//g' | grep -v '^[[:space:]]*─' | grep -v '⏵⏵' | tr -d '[:space:]')"
    sent="$(printf '%s' "${SP9//ashigaru9/ashigaru6}" | tr -d '[:space:]')"
    echo "seen=${seen:0:60}…"
    [ -n "$seen" ]
    [[ "$sent" == *"$seen"* ]]
}

@test "T-DV-B1b: 差し替え無しの新版が打つ口上は短い既定の文 SP9_NEW(自分の task の file を読め、とだけ言う)と一致し、折り返さぬ幅 200 の画面でも読める" {
    install_watcher "$NEW_WATCHER"
    FB_W=200 start_box
    write_port_driver
    run_snippet 'source "$KG_WORK/port.sh"' KG_PORT=startup WK_STARTUP_WAIT_TRIES=1 KG_LONG_PROMPT=
    [[ "$output" == *"PORT_DONE"* ]]
    command sleep 0.5
    echo "recv: $(cat "$WORK/recv.log")"
    [ "$(cat "$WORK/recv.log")" = "$SP9_NEW" ]
    [ "${#SP9_NEW}" -lt 200 ]
    stop_pane
}

@test "T-DV-B2: wk_input_box = empty — 空の入力欄(❯ だけ・NBSP)/薄字の提案文/実画面の写し(働き中でも入力欄が空)/履歴に ❯ /clear があっても入力欄が空" {
    # ❯ だけ(実画面・働き中の表示つき)
    [[ "$(box_of "$FX_DIR/input_empty_working.ansi" "$SP9")" == BOX=empty\ * ]]
    # 薄字の提案文(実画面の写し2種)
    [[ "$(box_of "$FX_DIR/idle_placeholder.ansi" "$SP9")" == BOX=empty\ * ]]
    [[ "$(box_of "$FX_DIR/idle_suggestion_after_turn.ansi" "$SP9")" == BOX=empty\ * ]]
    # 待機の最小の画面(罫線2本・❯ のみ・状態行)
    mkscreen idle_min "done.\n\n$RULE\n❯ \n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    [[ "$(box_of "$WORK/screens/idle_min.txt" "$SP9")" == BOX=empty\ * ]]
}

@test "T-DV-B3: wk_input_box の罠 — 履歴に ❯ /clear・❯ inbox8 が残り入力欄は空の実画面は empty であって /clear や inbox8 を拾わぬ(窓を広げても直らぬ型)" {
    local r
    r="$(box_of "$FX_DIR/history_prompt_box_empty.ansi" "/clear")"; echo "sent=/clear: $r"; [[ "$r" == BOX=empty\ * ]]
    r="$(box_of "$FX_DIR/history_prompt_box_empty.ansi" "inbox8")"; echo "sent=inbox8: $r"; [[ "$r" == BOX=empty\ * ]]
    r="$(box_of "$FX_DIR/history_prompt_box_empty.ansi" "")"; echo "sent=(none): $r"; [[ "$r" == BOX=empty\ * ]]
}

@test "T-DV-B4: wk_input_box = ours — ↑ 1 more で ❯ の行が画面の外へ押し出された実画面(足軽6の口上・足軽3の写し)は ours で、見えぬ部分があることを SCROLLED=1 で示す" {
    local r
    r="$(box_of "$FX_DIR/scrolled_input_ours.ansi" "${SP9//ashigaru9/ashigaru6}")"; echo "足軽6(-e つき): $r"
    [ "$r" = "BOX=ours SCROLLED=1" ]
    r="$(box_of "$FX_DIR/scrolled_input_ours_plain.ansi" "${SP9//ashigaru9/ashigaru3}")"; echo "足軽3(属性なし): $r"
    [ "$r" = "BOX=ours SCROLLED=1" ]
    # 打ちかけ(折り返さぬ1行)の自分の字: 合図 inbox8・/clear
    mkscreen residue_nudge "$RULE\n❯ inbox8\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    r="$(box_of "$WORK/screens/residue_nudge.txt" "inbox8")"; echo "inbox8: $r"; [[ "$r" == BOX=ours\ * ]]
    mkscreen residue_clear "$RULE\n❯ /clear\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    r="$(box_of "$WORK/screens/residue_clear.txt" "/clear")"; echo "/clear: $r"; [[ "$r" == BOX=ours\ * ]]
}

@test "T-DV-B5: wk_input_box = foreign — 陣が打った文でない字(軍師の型 henosijinaiyou・別の足軽の口上・一部だけ合う字・先頭に他人の字)は foreign" {
    local r
    mkscreen foreign_gunshi "作業を終えた。\n\n$RULE\n❯ henosijinaiyou\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    r="$(box_of "$WORK/screens/foreign_gunshi.txt" "$SP9")"; echo "軍師の型: $r"; [[ "$r" == BOX=foreign\ * ]]
    r="$(box_of "$WORK/screens/foreign_gunshi.txt" "")"; echo "送った文なし: $r"; [[ "$r" == BOX=foreign\ * ]]
    # 足軽6の口上が残る画面を、足軽3の口上を送ったものとして読む=連続した一部でない(ashigaru6 の字がある)
    r="$(box_of "$FX_DIR/scrolled_input_ours.ansi" "${SP9//ashigaru9/ashigaru3}")"; echo "別の足軽の口上: $r"; [[ "$r" == BOX=foreign\ * ]]
    # 見える先頭の行が他人の字(口上の前に他人の字): 実画面の1行目を他人の字に差し替える
    sed 's/NOT stop early: 1) tmux display-message to/zz-memo from the lord, do not touch this line/' "$FX_DIR/scrolled_input_ours.ansi" > "$WORK/screens/scrolled_foreign_head.ansi"
    grep -q 'zz-memo from the lord' "$WORK/screens/scrolled_foreign_head.ansi"
    r="$(box_of "$WORK/screens/scrolled_foreign_head.ansi" "${SP9//ashigaru9/ashigaru6}")"; echo "口上の先頭に他人の字: $r"; [[ "$r" == BOX=foreign\ * ]]
    # 合図に似て非なる字(inbox8 に他の字が続く)
    mkscreen residue_nudge_zz "$RULE\n❯ inbox8 please also do zz\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    r="$(box_of "$WORK/screens/residue_nudge_zz.txt" "inbox8")"; echo "inbox8 に他の字が続く: $r"; [[ "$r" == BOX=foreign\ * ]]
}

@test "T-DV-B6: wk_input_box = unknown — 枠が一本しか無い・確認画面(実画面2種)・枠の間が12行を超える・空の画面・画面を取れぬ(pane 不在)は unknown(キーを送らず知らせる側に倒れる)" {
    local r
    mkscreen one_rule "作業を終えた。\n❯ inbox8\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    r="$(box_of "$WORK/screens/one_rule.txt" "inbox8")"; echo "枠が一本: $r"; [[ "$r" == BOX=unknown\ * ]]
    r="$(box_of "$FX_DIR/confirm_bash.ansi" "inbox8")"; echo "確認画面1: $r"; [[ "$r" == BOX=unknown\ * ]]
    r="$(box_of "$FX_DIR/confirm_exit_dialog.ansi" "inbox8")"; echo "確認画面2: $r"; [[ "$r" == BOX=unknown\ * ]]
    # 確認画面の文言が末尾にあれば、入力欄に自分の字が見えていても unknown
    mkscreen confirm_with_ours "$RULE\n❯ inbox8\n$RULE\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to cancel\n"
    r="$(box_of "$WORK/screens/confirm_with_ours.txt" "inbox8")"; echo "確認画面+自分の字: $r"; [[ "$r" == BOX=unknown\ * ]]
    # 枠の間が 13 行
    local body="" i
    for i in $(seq 1 13); do body="$body  line $i of a very long box\n"; done
    mkscreen tall_box "$RULE\n❯ first\n$body$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    r="$(box_of "$WORK/screens/tall_box.txt" "inbox8")"; echo "枠の間が14行: $r"; [[ "$r" == BOX=unknown\ * ]]
    mkscreen blank "\n\n\n"
    r="$(box_of "$WORK/screens/blank.txt" "inbox8")"; echo "空の画面: $r"; [[ "$r" == BOX=unknown\ * ]]
    # pane 不在
    install_watcher "$NEW_WATCHER"
    start_static "$FX_DIR/idle_placeholder.ansi"
    run_snippet 'PANE_TARGET=nosuch:9.9; wk_input_box "inbox8" > "$KG_WORK/box.out" || true; echo "BOX=$(tail -1 "$KG_WORK/box.out" | tr -d "[:space:]")"'
    stop_pane
    echo "pane 不在: $output"
    echo "$output" | tail -1 | grep -qx "BOX=unknown"
}

# ═══════════════════════════════════════════════════════════════
# O. flag off(節なし・off・誤記)・既定 off・observe は今の版と同じ送り(設計 §3.2・§5-1・§5-2)
# ═══════════════════════════════════════════════════════════════
# 『本来なら動く条件』をあえて与える: T0 の型(幅52×高24・口上が8行に折り返り ❯ が押し出される)・Enter が捨てられる型。
# off の時は 今の版(BASE_WATCHER_COMMIT)と、打たれたキー列・受理された文が一字違わず、新しい関数に入らず、DELIVERY の行が一つも出ぬ。

OFF_VARIANTS="none off typo_enfroce typo_upper bool_true scalar_section list_section broken_yaml"
set_off_variant() {
    case "$1" in
        none)           settings_fresh ;;
        off)            set_dv off ;;
        typo_enfroce)   set_dv enfroce ;;
        typo_upper)     set_dv "Enforce_now" ;;
        bool_true)      set_dv "true" ;;
        scalar_section) set_dv_raw 'delivery_verify: on' ;;
        list_section)   set_dv_raw 'delivery_verify: [enforce]' ;;
        broken_yaml)    set_dv_raw 'delivery_verify: [unclosed' ;;
    esac
}

@test "T-DV-O1: flag off(節なし・mode: off・誤記・型違い・壊れた YAML)では、本来なら動く画面を与えても今の版と一字違わぬ送り — 起動の口上・合図・/clear の3口で、キー列・受理した文・tmux への呼び出しの列が同じ、入力欄を読む関数(wk_input_box・wk_recover_residue)に入らず、DELIVERY の行も出ぬ" {
    local port opts v
    for port in startup nudge clear; do
        case "$port" in
            startup) opts=("FB_INIT=") ;;
            nudge)   opts=("FB_DROP_ENTER=99") ;;
            clear)   opts=("FB_DROP_ENTER=99") ;;
        esac
        RUN_ENV=()
        run_port old "$port" "old_$port" "${opts[@]}"
        echo "--- 今の版 / $port: KEY $(grep -c '^KEY' "$WORK/out/old_$port.keys") 行・受理 $(grep -c . "$WORK/out/old_$port.recv") 文 ---"
        for v in $OFF_VARIANTS; do
            set_off_variant "$v"
            RUN_ENV=(KG_STUB=1)
            run_port new "$port" "new_${port}_$v" "${opts[@]}"
            echo "--- 新版 / $port / flag=$v: KEY $(grep -c '^KEY' "$WORK/out/new_${port}_$v.keys") 行・受理 $(grep -c . "$WORK/out/new_${port}_$v.recv") 文 ---"
            diff "$WORK/out/old_$port.keys" "$WORK/out/new_${port}_$v.keys"
            diff "$WORK/out/old_$port.recv" "$WORK/out/new_${port}_$v.recv"
            # tmux への呼び出しの列(capture-pane・show-options ほか全て)も同じ=off では画面を余分に読みもせぬ
            #   ただし /clear の口だけ、穴 J の直し(打つ前・Enter の前に入力の行を読む)で capture-pane が増える(cmds_cmp)
            cmds_cmp "$port" "$WORK/out/old_$port.cmds" "$WORK/out/new_${port}_$v.cmds"
            [ ! -s "$WORK/dv_called" ]
            if grep -q 'DELIVERY' "$WORK/out/new_${port}_$v.log"; then false; fi
            [ ! -s "$WORK/out/new_${port}_$v.notify" ]
        done
    done
}

@test "T-DV-O2: 対照 — 同じ T0 の画面で flag を enforce にすると今の版と送りが変わる(O1 が『動くはずの画面』を与えている証拠)。off では Enter が止まり、enforce では口上が届く" {
    RUN_ENV=()
    run_port old startup old_startup "FB_INIT="
    # 今の版: x → C-u → 口上 → Enter(止められる=受理 0 文・Enter 0 回)
    [ ! -s "$WORK/out/old_startup.recv" ]
    [ "$(grep -c -P '^KEY\t1\t' "$WORK/out/old_startup.keys")" -eq 0 ]
    grep -q 'KEY-WITHHELD.*port=startup-prompt.*seq=pending' "$WORK/out/old_startup.log"
    set_dv enforce
    RUN_ENV=()
    run_port new startup new_startup_enforce "FB_INIT="
    echo "--- enforce ---"; cat "$WORK/out/new_startup_enforce.keys"
    [ "$(grep -c . "$WORK/out/new_startup_enforce.recv")" -ge 1 ]
    if diff -q "$WORK/out/old_startup.keys" "$WORK/out/new_startup_enforce.keys" >/dev/null; then false; fi
}

@test "T-DV-O3: 既定が off — settings に節が無い・節が読めぬ・mode が誤記の時、設定の読み口(_read_delivery_verify_settings)は off を返し、observe/enforce とは読まぬ(コードの側の既定)" {
    local v out
    install_watcher "$NEW_WATCHER"
    for v in none typo_enfroce bool_true scalar_section list_section broken_yaml; do
        set_off_variant "$v"
        run_snippet '_read_delivery_verify_settings'
        out="$output"
        echo "[$v] => $out"
        echo "$out" | grep -qE '(^|[^a-z])off([^a-z]|$)'
        if echo "$out" | grep -qiE 'observe|enforce'; then false; fi
    done
    # 値が enforce・observe ならそう読む(読み口が常に off を返す実装でないことの対照)
    set_dv enforce
    run_snippet '_read_delivery_verify_settings'; echo "[enforce] => $output"; echo "$output" | grep -q 'enforce'
    set_dv observe
    run_snippet '_read_delivery_verify_settings'; echo "[observe] => $output"; echo "$output" | grep -q 'observe'
}

@test "T-DV-O4: 追跡される例の設定(config/settings.yaml.example)に delivery_verify の節があるなら mode は off(既定 off で commit される)。実の config/settings.yaml は殿が enforce へ切り替える物ゆえ値を固定せぬ" {
    local ex="$SCRIPT_DIR/config/settings.yaml.example"
    [ -f "$ex" ]
    run "$SCRIPT_DIR/.venv/bin/python3" - "$ex" <<'EOF'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1], encoding="utf-8")) or {}
sec = d.get("delivery_verify")
if sec is None:
    print("section=absent (既定 off)")
else:
    m = sec.get("mode") if isinstance(sec, dict) else None
    print("mode=%s" % m)
    sys.exit(0 if m == "off" else 1)
EOF
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "T-DV-O5: observe は検知と記録だけでキーを足さぬ — 口上の Enter が止まる T0 の型で、送りは今の版と同じ(予防も enforce の時だけ)・止まりは [DELIVERY-STUCK] に残り、送り直しの C-u・inboxN は出ぬ" {
    RUN_ENV=()
    run_port old startup old_startup "FB_INIT="
    set_dv observe
    RUN_ENV=(DV_TEST_DISABLE_PREVENT=1)
    run_port new startup new_startup_observe "FB_INIT="
    diff "$WORK/out/old_startup.keys" "$WORK/out/new_startup_observe.keys"
    diff "$WORK/out/old_startup.recv" "$WORK/out/new_startup_observe.recv"
    grep -q '\[DELIVERY-STUCK\]' "$WORK/out/new_startup_observe.log"
    # observe は残りを記録する(result=observed_residue)だけ。消す・送り直す結果(ok・retry_failed・aborted_*)は出ぬ
    grep -q 'DELIVERY-RECOVER.*result=observed_residue' "$WORK/out/new_startup_observe.log"
    if grep -qE 'DELIVERY-RECOVER.*result=(ok|retry_failed|aborted_)' "$WORK/out/new_startup_observe.log"; then false; fi
    # 試験の口を付けずとも同じ(observe では予防が働かぬ)
    RUN_ENV=()
    run_port new startup new_startup_observe2 "FB_INIT="
    diff "$WORK/out/old_startup.keys" "$WORK/out/new_startup_observe2.keys"
}

@test "T-DV-O6: off では他人の字・読めぬ画面の知らせの周期でも今の版と同じ — 同じ静的画面で busy_guard_tick を回した家老への inbox と殿への ntfy が一致し、DELIVERY の行が出ぬ" {
    mkscreen foreign_gunshi "作業を終えた。\n\n$RULE\n❯ henosijinaiyou\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    local who offs="0 300 599 600 900 1199 1200 1500 1799 1800 2400 3000 3599 3600 3660"
    for who in old new; do
        if [ "$who" = old ]; then install_watcher "$OLD_WATCHER"; else install_watcher "$NEW_WATCHER"; fi
        set_off_variant off
        : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"; rm -f "$WORK"/logs/watcher_busy/*.state
        start_static "$WORK/screens/foreign_gunshi.txt"
        run_snippet 'for off in $KG_OFFS; do export INBOX_WATCHER_TEST_NOW=$((1800000000 + off)); busy_guard_tick 3; done; echo TICKS_DONE' \
            KG_OFFS="$offs" BUSYGUARD_RESUME_GAP_SEC=1000000
        [[ "$output" == *TICKS_DONE* ]]
        sed -E 's/^\[[^]]*\] //' "$WORK/notify.out" > "$WORK/out/tick_$who.notify"
        cut -f1,3,4 "$WORK/inbox_calls.log" > "$WORK/out/tick_$who.inbox"
        cp "$WORK/snippet.log" "$WORK/out/tick_$who.log"
        stop_pane
    done
    # cmd_422: 殿への ntfy の古風な字(解けぬ)を平易にした。固定した古い版の字だけをそろえて比べる
    sed -i 's/たっても解けぬ$/たっても解けません/' "$WORK/out/tick_old.notify"
    echo "--- notify(今の版) ---"; cat "$WORK/out/tick_old.notify"
    diff "$WORK/out/tick_old.notify" "$WORK/out/tick_new.notify"
    diff "$WORK/out/tick_old.inbox" "$WORK/out/tick_new.inbox"
    if grep -q 'DELIVERY' "$WORK/out/tick_new.log"; then false; fi
}

# ═══════════════════════════════════════════════════════════════
# P. 予防(Enter を ours で許す)・検知と1回の送り直し(設計 §2.2・§2.3・§5-4)
# ═══════════════════════════════════════════════════════════════

@test "T-DV-P1: 予防(enforce) — T0 の型(口上が8行に折り返り ❯ が見えぬ)でも Enter が通り、口上が一度だけ届き、[DELIVERY-OK] が出て、送り直しの C-u は要らぬ" {
    set_dv enforce
    RUN_ENV=()
    run_port new startup prevent "FB_INIT="
    echo "--- keys ---"; cat "$WORK/out/prevent.keys"
    [ "$(cat "$WORK/out/prevent.recv")" = "$SP9" ]
    grep -q '\[DELIVERY-OK\]' "$WORK/out/prevent.log"
    if grep -q '\[DELIVERY-STUCK\]' "$WORK/out/prevent.log"; then false; fi
    if grep -q 'KEY-WITHHELD.*port=startup-prompt' "$WORK/out/prevent.log"; then false; fi
    # 列は x → C-u → 口上 → Enter の4本だけ(今の版の列と同じ)
    [ "$(grep -c '^KEY' "$WORK/out/prevent.keys")" -eq 4 ]
    [ "$(grep -c -P '^KEY\t1\tEnter$' "$WORK/out/prevent.keys")" -eq 1 ]
}

@test "T-DV-P2: 検知と送り直し(予防を一時に切る試験の口 DV_TEST_DISABLE_PREVENT=1)— T0 の型で Enter が止まっても、enter_withheld として記録され、C-u を空になるまで送り、inbox1 と Enter を別の呼び出しで1回ずつ送り、足軽が動く" {
    set_dv enforce
    RUN_ENV=(DV_TEST_DISABLE_PREVENT=1)
    run_port new startup stuck "FB_INIT="
    echo "--- keys ---"; cat "$WORK/out/stuck.keys"; echo "--- log ---"; grep -E 'DELIVERY|WITHHELD' "$WORK/out/stuck.log"
    grep -q '\[DELIVERY-STUCK\].*stage=enter_withheld' "$WORK/out/stuck.log"
    local rl; rl="$(recover_line "$WORK/out/stuck.log")"; echo "$rl"
    echo "$rl" | grep -q 'result=ok'
    # 受理された文は inbox1 の1回だけ(口上は届かず、止められた Enter は送られぬ)
    [ "$(cat "$WORK/out/stuck.recv")" = "inbox1" ]
    [ "$(grep -c -P '^KEY\t1\t' "$WORK/out/stuck.keys")" -eq 1 ]
    # 送り直しの列: (最初の x・C-u・口上の後)C-u を n 回 → text(6) → Enter。text と Enter は別の送りの呼び出し
    local keys="$WORK/out/stuck.keys" n_total n_cu
    n_total="$(grep -c '^KEY' "$keys")"
    sed -n "$((n_total - 1))p" "$keys" | grep -q -P '^KEY\t0\t(-l )?text\(6\)$'
    sed -n "${n_total}p" "$keys" | grep -q -P '^KEY\t1\tEnter$'
    # 口上の列(x・C-u・-l 口上)の後ろは C-u だけ連なって text(6) に至る
    sed -n '4,$p' "$keys" | head -n -2 | grep -v -P '^KEY\t0\tC-u$' | wc -l | grep -qx 0
    n_cu="$(sed -n '4,$p' "$keys" | head -n -2 | wc -l)"
    echo "送り直しの C-u: $n_cu 回"
    [ "$n_cu" -ge 1 ]
    # 記帳の cu= は実際に送った C-u の数と同じ
    echo "$rl" | grep -q "cu=$n_cu"
}

@test "T-DV-P3: 送り直しの文は未読の件数に合う — 未読3件なら inbox3(未読0でも inbox1)で、残った字の先頭(40字)が記帳に載る" {
    set_dv enforce
    write_inbox_n 3
    RUN_ENV=()
    run_verify "$SP9" three "FB_INIT=$(init_file "$SP9")"
    echo "--- keys ---"; cat "$WORK/out/three.keys"; echo "--- recv ---"; cat "$WORK/out/three.recv"
    [ "$(cat "$WORK/out/three.recv")" = "inbox3" ]
    recover_line "$WORK/out/three.log" | grep -q 'result=ok'
    # head= は残った字の先頭(40字以内・口上の連続した一部。見える先頭の行から取る)
    local head; head="$(recover_line "$WORK/out/three.log" | sed -E 's/.*head="([^"]*)".*/\1/')"
    echo "head=[$head]"
    [ -n "$head" ]
    [ "${#head}" -le 40 ]
    [[ "$SP9" == *"$head"* ]]
    # 未読が0件でも inbox1
    printf 'messages:\n- cmd_id: c\n  content: x\n  from: karo\n  id: m1\n  read: true\n  task_id: subtask_999_A\n  timestamp: "2026-11-27T22:00:00"\n  type: info\n' > "$WORK/queue/inbox/ashigaru9.yaml"
    run_verify "$SP9" zero "FB_INIT=$(init_file "$SP9")"
    [ "$(cat "$WORK/out/zero.recv")" = "inbox1" ]
}

@test "T-DV-P4: 合図の送り口で Enter が落ちて陣の文が残れば消して送り直す(合図 inboxN)— 受理は inbox1 の1回で、元の文は届かず DELIVERY-RECOVER ok が残る。/clear の口は送り直さぬ(T-DV-A1〜A3)" {
    set_dv enforce
    RUN_ENV=()
    run_port new nudge nudge "FB_DROP_ENTER=1"
    echo "--- 合図: keys ---"; cat "$WORK/out/nudge.keys"
    [ "$(cat "$WORK/out/nudge.recv")" = "inbox1" ]
    recover_line "$WORK/out/nudge.log" | grep -q 'result=ok'
    grep -q 'port=nudge' <<< "$(recover_line "$WORK/out/nudge.log")"
    # /clear の口は送り直さぬ(inboxN を打つと /clear の代わりに合図が入り文脈の消去が黙って抜ける)— T-DV-A1〜A3 が示す
}

@test "T-DV-P5: 送り直しで文(inboxN)と Enter は別の送りの呼び出し、かつ送り直しは同じ止まりにつき1回 — 合図の Enter が落ちた画面で、消す→inbox1→Enter の列は一度だけ" {
    set_dv enforce
    RUN_ENV=()
    run_verify "inbox1" onelinenudge "FB_INIT=$(init_file inbox1)"
    echo "--- keys ---"; cat "$WORK/out/onelinenudge.keys"
    local keys="$WORK/out/onelinenudge.keys"
    # C-u(1回以上)→ text(6) → Enter。text と Enter は別々の行
    [ "$(grep -c -P '^KEY\t0\t(-l )?text\(6\)$' "$keys")" -eq 1 ]
    [ "$(grep -c -P '^KEY\t1\tEnter$' "$keys")" -eq 1 ]
    if grep -q -P 'text\(6\) Enter' "$keys"; then false; fi
    [ "$(cat "$WORK/out/onelinenudge.recv")" = "inbox1" ]
}

# ═══════════════════════════════════════════════════════════════
# F. 他人の字・読めぬ画面は触らぬ(設計 §2.2・§2.3・§5-5)
# ═══════════════════════════════════════════════════════════════

@test "T-DV-F1: 他人の字(軍師の型 henosijinaiyou)が入力欄にある — 確かめはキーを一つも送らず(C-u も Enter も)、foreign として記録する。字はそのまま残る" {
    local mode
    for mode in observe enforce; do
        set_dv "$mode"
        RUN_ENV=()
        run_verify "inbox1" "foreign_$mode" "FB_INIT=$(init_file henosijinaiyou)"
        echo "--- $mode: keys ---"; cat "$WORK/out/foreign_$mode.keys"
        [ "$(grep -c '^KEY' "$WORK/out/foreign_$mode.keys")" -eq 0 ]
        [ ! -s "$WORK/out/foreign_$mode.recv" ]
        grep -qi 'foreign' "$WORK/out/foreign_$mode.log"
        if grep -q '\[DELIVERY-RECOVER\].*result=ok' "$WORK/out/foreign_$mode.log"; then false; fi
    done
}

@test "T-DV-F2: 途中で他人の字が混じれば止まる — 見えぬ先頭に他人の1行がある口上の残りを消すうち、C-u 2回目の後にその行が見えたら3回目を送らず、inboxN も Enter も送らず aborted_foreign" {
    set_dv enforce
    RUN_ENV=()
    local init="zz-memo from the lord, do not touch this line please
$SP9"
    run_verify "$SP9" midforeign "FB_INIT=$(init_file "$init")"
    echo "--- keys ---"; cat "$WORK/out/midforeign.keys"; echo "--- log ---"; grep -E 'DELIVERY' "$WORK/out/midforeign.log"
    [ "$(grep -c -P '^KEY\t0\tC-u$' "$WORK/out/midforeign.keys")" -eq 2 ]
    [ "$(grep -c '^KEY' "$WORK/out/midforeign.keys")" -eq 2 ]
    [ ! -s "$WORK/out/midforeign.recv" ]
    recover_line "$WORK/out/midforeign.log" | grep -q 'result=aborted_foreign'
}

@test "T-DV-F3: 読めぬ画面(枠が一本・確認画面・働き中の前面の画面)は触らぬ — 確かめはキーを一つも送らず unreadable として記録する" {
    set_dv enforce
    mkscreen one_rule "作業を終えた。\n❯ inbox1\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    local scr
    for scr in "$WORK/screens/one_rule.txt" "$FX_DIR/confirm_bash.ansi" "$FX_DIR/confirm_exit_dialog.ansi"; do
        : > "$KEYLOG"; : > "$WORK/recv.log"
        install_watcher "$NEW_WATCHER"
        start_static "$scr"
        run_snippet 'wk_begin_seq startup-prompt; WK_SEQ_OPEN=1; wk_verify_delivered "inbox1" || echo "VERIFY_RC=$?"; echo VERIFY_DONE'
        stop_pane
        echo "--- $(basename "$scr") ---"; echo "$output" | grep -E 'DELIVERY|VERIFY' || true
        [[ "$output" == *VERIFY_DONE* ]]
        [ "$(keys_total)" -eq 0 ]
        echo "$output" | grep -qiE 'unreadable|unknown'
    done
}

# ═══════════════════════════════════════════════════════════════
# R. 送り直しは1回・残れば知らせる(設計 §2.3・§2.4・§5-6・§5-7)
# ═══════════════════════════════════════════════════════════════

@test "T-DV-R1: 送り直しは1回 — 送り直しの Enter も落ちる画面のまま周期を3回回しても、送り直しの列(inbox1 と Enter)は1回だけで、4回目以降の文・Enter は増えぬ" {
    set_dv enforce
    RUN_ENV=(KG_CYCLES=3)
    run_port new nudge retry_once "FB_DROP_ENTER=99"
    echo "--- keys ---"; cat "$WORK/out/retry_once.keys"; echo "--- log ---"; grep -E 'DELIVERY|Throttl' "$WORK/out/retry_once.log"
    local keys="$WORK/out/retry_once.keys"
    # 最初の合図(C-u・inbox1・Enter)+送り直し(C-u・inbox1・Enter)= text(6) は 2 回・Enter は 2 回、周期を重ねても増えぬ
    [ "$(grep -c -P '^KEY\t0\t(-l )?text\(6\)$' "$keys")" -eq 2 ]
    [ "$(grep -c -P '^KEY\t1\tEnter$' "$keys")" -eq 2 ]
    [ "$(grep -c '\[DELIVERY-RECOVER\]' "$WORK/out/retry_once.log")" -eq 1 ]
    recover_line "$WORK/out/retry_once.log" | grep -q 'result=retry_failed'
    [ ! -s "$WORK/out/retry_once.recv" ]
    # 同じ止まりを確かめ直しても(確かめを3回呼ぶ)、送り直しの列は1回だけ: 2回目以降は skipped で、キーを一つも足さぬ
    rm -f "$WORK"/logs/watcher_busy/*.state   # 前の止まりの記録を捨てて、新しい止まりとして始める
    RUN_ENV=(KG_CALLS=3)
    run_verify "inbox1" retry_calls "FB_INIT=$(init_file inbox1)" "FB_DROP_ENTER=99"
    echo "--- keys ---"; cat "$WORK/out/retry_calls.keys"; grep -E 'DELIVERY-RECOVER' "$WORK/out/retry_calls.log"
    [ "$(grep -c -P '^KEY\t0\t(-l )?text\(6\)$' "$WORK/out/retry_calls.keys")" -eq 1 ]
    [ "$(grep -c -P '^KEY\t1\tEnter$' "$WORK/out/retry_calls.keys")" -eq 1 ]
    grep -q 'result=skipped' "$WORK/out/retry_calls.log"
}

@test "T-DV-R2: 残れば知らせる — retry_failed で、家老への inbox(inbox_write.sh karo … info inbox_watcher)と殿への ntfy が各1回。ntfy の本文に足軽名と送り口が載り、秘匿値は載らぬ" {
    set_dv enforce
    RUN_ENV=(KG_CYCLES=3 NTFY_TOPIC=ZZ_FAKE_SECRET_TOPIC_77c1)
    run_port new nudge notify "FB_DROP_ENTER=99"
    echo "--- inbox_write ---"; cat "$WORK/out/notify.inbox"; echo "--- ntfy ---"; cat "$WORK/out/notify.notify"
    [ "$(grep -c . "$WORK/out/notify.inbox")" -eq 1 ]
    head -1 "$WORK/out/notify.inbox" | grep -q -P '^karo\t'
    head -1 "$WORK/out/notify.inbox" | grep -q -P '\tinfo\t'
    head -1 "$WORK/out/notify.inbox" | grep -q -P '\tinbox_watcher\t'
    head -1 "$WORK/out/notify.inbox" | grep -q 'ashigaru9'
    [ "$(grep -c . "$WORK/out/notify.notify")" -eq 1 ]
    grep -q 'ashigaru9' "$WORK/out/notify.notify"
    if grep -rqF 'ZZ_FAKE_SECRET_TOPIC_77c1' "$WORK/out/notify.notify" "$WORK/out/notify.log" "$WORK/out/notify.inbox" "$WORK/logs"; then false; fi
    if grep -qiE 'token|bearer|password' "$WORK/out/notify.notify"; then false; fi
}

@test "T-DV-R3: 送り直しで届いた時(ok)は殿へ ntfy を出さぬ(家老へ journal 用の1行だけ)— 送り直しが効いた止まりで殿を鳴らさぬ" {
    set_dv enforce
    RUN_ENV=()
    run_verify "$SP9" ok_quiet "FB_INIT=$(init_file "$SP9")"
    recover_line "$WORK/out/ok_quiet.log" | grep -q 'result=ok'
    [ ! -s "$WORK/out/ok_quiet.notify" ]
    # 家老へ(inbox)は journal 用の1行: 足軽名・送り口・残った字の先頭・結果が入る
    [ "$(grep -c . "$WORK/out/ok_quiet.inbox")" -eq 1 ]
    head -1 "$WORK/out/ok_quiet.inbox" | grep -q -P '^karo\t'
    head -1 "$WORK/out/ok_quiet.inbox" | grep -q 'ashigaru9'
    head -1 "$WORK/out/ok_quiet.inbox" | grep -q 'ok'
}

# ═══════════════════════════════════════════════════════════════
# C. C-u の上限と進み(設計 §2.3・§5-8)
# ═══════════════════════════════════════════════════════════════

@test "T-DV-C1: C-u が効かぬ画面(何も減らぬ)は、3回進まねば打ち切る — C-u は4回を超えず、inboxN も Enter も送らず aborted_noprogress、家老へ inbox と殿へ ntfy が即座に各1回" {
    set_dv enforce
    RUN_ENV=()
    run_verify "$SP9" noprogress "FB_INIT=$(init_file "$SP9")" "FB_CU_MODE=noop"
    echo "--- keys ---"; cat "$WORK/out/noprogress.keys"; grep -E 'DELIVERY' "$WORK/out/noprogress.log"
    local n; n="$(grep -c -P '^KEY\t0\tC-u$' "$WORK/out/noprogress.keys")"
    [ "$n" -ge 3 ]
    [ "$n" -le 4 ]
    [ "$(grep -c '^KEY' "$WORK/out/noprogress.keys")" -eq "$n" ]
    [ ! -s "$WORK/out/noprogress.recv" ]
    recover_line "$WORK/out/noprogress.log" | grep -q 'result=aborted_noprogress'
    [ "$(grep -c . "$WORK/out/noprogress.inbox")" -ge 1 ]
    head -1 "$WORK/out/noprogress.inbox" | grep -q -P '^karo\t'
    [ "$(grep -c . "$WORK/out/noprogress.notify")" -eq 1 ]
}

@test "T-DV-C2: C-u の上限(既定40)— 1字ずつしか消えぬ長い残りでも C-u は40回を超えず、超えた所で inboxN を送らず打ち切る。cu_max で変えられる(5)" {
    set_dv enforce
    RUN_ENV=()
    run_verify "$SP9" cap40 "FB_INIT=$(init_file "$SP9")" "FB_CU_MODE=char"
    local n; n="$(grep -c -P '^KEY\t0\tC-u$' "$WORK/out/cap40.keys")"
    echo "既定: C-u $n 回"; grep -E 'DELIVERY' "$WORK/out/cap40.log"
    [ "$n" -eq 40 ]
    [ "$(grep -c '^KEY' "$WORK/out/cap40.keys")" -eq 40 ]
    [ ! -s "$WORK/out/cap40.recv" ]
    if recover_line "$WORK/out/cap40.log" | grep -q 'result=ok'; then false; fi
    set_dv enforce "cu_max: 5"
    run_verify "$SP9" cap5 "FB_INIT=$(init_file "$SP9")" "FB_CU_MODE=char"
    n="$(grep -c -P '^KEY\t0\tC-u$' "$WORK/out/cap5.keys")"
    echo "cu_max=5: C-u $n 回"
    [ "$n" -eq 5 ]
    [ "$(grep -c '^KEY' "$WORK/out/cap5.keys")" -eq 5 ]
}

@test "T-DV-C3: 進みの確かめは字数と ↑N の両方を見る — 1行ずつ消える通常の残り(8行)は上限に達せず、進みが途切れず空になり、C-u の数は行の数と同じ程度" {
    set_dv enforce
    RUN_ENV=()
    run_verify "$SP9" lines "FB_INIT=$(init_file "$SP9")"
    local n; n="$(grep -c -P '^KEY\t0\tC-u$' "$WORK/out/lines.keys")"
    echo "C-u $n 回(8行の残り)"
    [ "$n" -ge 8 ]
    [ "$n" -le 12 ]
    recover_line "$WORK/out/lines.log" | grep -q 'result=ok'
}

# ═══════════════════════════════════════════════════════════════
# K. 使わぬキー・送信口が1本(設計 §2.3・§5-9)
# ═══════════════════════════════════════════════════════════════

func_body() {   # func_body <名前> <ファイル> — 関数の本体を出す(行頭の関数名から行頭の } まで・全行コメントと行末のコメントを除く)
    awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {on=1} on {print} on && /^}/ {exit}' "$2" | grep -v -E '^[[:space:]]*#' | sed -E 's/[[:space:]]#[[:space:]].*$//'
}

@test "T-DV-K1: 新しい関数(wk_input_box・wk_verify_delivered・wk_recover_residue・_read_delivery_verify_settings と delivery/dv を名に持つ関数)の本体に C-c・Escape・kill・respawn が無い" {
    local names f body found=0
    names="wk_input_box wk_verify_delivered wk_recover_residue _read_delivery_verify_settings $(grep -oE '^[A-Za-z_0-9]*(delivery|_dv_|dv_)[A-Za-z_0-9]*\(\)' "$NEW_WATCHER" | sed 's/()//' | sort -u | tr '\n' ' ')"
    for f in $(echo $names | tr ' ' '\n' | sort -u); do
        body="$(func_body "$f" "$NEW_WATCHER")"
        [ -n "$body" ] || { echo "MISSING function: $f"; false; }
        found=$((found + 1))
        echo "$f: $(echo "$body" | wc -l) 行"
        # (1) 送りの呼び出しの引数に C-c・Escape・C-d を渡さぬ (2) 引用符の中を除いて kill 系・respawn 系のコマンドが無い
        if echo "$body" | grep -n -E '(wk_send_soft|wk_send_keys|send-keys)[[:space:]]+["'"'"']?(C-c|Escape|C-d)'; then false; fi
        if echo "$body" | sed -E 's/"[^"]*"//g; s/'"'"'[^'"'"']*'"'"'//g' | grep -n -E '(^|[;&|(`[:space:]])(kill|killall|pkill|respawn-pane|respawn-window)([[:space:]]|$)'; then false; fi
    done
    [ "$found" -ge 4 ]
}

@test "T-DV-K2: 送り直しの実走でも使う鍵は C-u・文字列・Enter だけ — 送り直しの全ての送り(KEYLOG)に C-c・Escape が無く、送信口(tmux send-keys)は wk_send_keys の1か所のまま" {
    set_dv enforce
    RUN_ENV=()
    run_verify "$SP9" keysonly "FB_INIT=$(init_file "$SP9")"
    cat "$WORK/out/keysonly.keys"
    [ "$(grep -c '^KEY' "$WORK/out/keysonly.keys")" -ge 3 ]
    if grep -q -E 'C-c|Escape|C-d' "$WORK/out/keysonly.keys"; then false; fi
    # 送信口は1か所(T-KG-S1 と同じ数え方)
    local lines ln fn
    lines="$(grep -n 'tmux send-keys' "$NEW_WATCHER" | grep -v -E '^[0-9]+:[[:space:]]*#' | grep -v -E 'echo|WARNING' || true)"
    [ "$(echo "$lines" | grep -c .)" -eq 1 ]
    ln="$(echo "$lines" | head -1 | cut -d: -f1)"
    fn="$(awk -v n="$ln" 'NR<=n && /^[a-z_]+\(\) \{/{f=$1} END{print f}' "$NEW_WATCHER")"
    [ "$fn" = "wk_send_keys()" ]
}

# ═══════════════════════════════════════════════════════════════
# S. 将軍の除外・足軽ごとの指定(設計 §3.2・§5-10)
# ═══════════════════════════════════════════════════════════════

@test "T-DV-S1: 将軍(AGENT_ID=shogun)は mode に関わらず入らぬ — enforce(予防を切って Enter を止めた口上・Enter が落ちる合図)でも、今の版と送りが一字違わず、DELIVERY-STUCK・RECOVER が出ず、agents に shogun を書いても同じ" {
    local port opts agentsline
    for port in startup nudge; do
        case "$port" in startup) opts=("FB_INIT=") ;; nudge) opts=("FB_DROP_ENTER=99") ;; esac
        RUN_ENV=(KG_AGENT=shogun)
        run_port old "$port" "shogun_old_$port" "${opts[@]}"
        for agentsline in "" "agents: [shogun]"; do
            if [ -n "$agentsline" ]; then set_dv enforce "$agentsline"; else set_dv enforce; fi
            RUN_ENV=(KG_AGENT=shogun DV_TEST_DISABLE_PREVENT=1)
            run_port new "$port" "shogun_new_$port" "${opts[@]}"
            echo "--- 将軍 / $port / ${agentsline:-agents なし}: KEY $(grep -c '^KEY' "$WORK/out/shogun_new_$port.keys") 行 ---"
            diff "$WORK/out/shogun_old_$port.keys" "$WORK/out/shogun_new_$port.keys"
            diff "$WORK/out/shogun_old_$port.recv" "$WORK/out/shogun_new_$port.recv"
            if grep -q -E 'DELIVERY-(STUCK|RECOVER)' "$WORK/out/shogun_new_$port.log"; then false; fi
            [ ! -s "$WORK/out/shogun_new_$port.inbox" ]
        done
    done
}

@test "T-DV-S2: agents に足軽の名を並べれば、その足軽だけが入る — 並びに無い足軽は off と同じ送り、並びにある足軽は enforce で動く(足軽ごとに入れられる)" {
    RUN_ENV=()
    run_port old startup agents_old "FB_INIT="
    set_dv enforce "agents: [ashigaru3, ashigaru6]"
    RUN_ENV=()
    run_port new startup agents_out "FB_INIT="
    diff "$WORK/out/agents_old.keys" "$WORK/out/agents_out.keys"
    diff "$WORK/out/agents_old.recv" "$WORK/out/agents_out.recv"
    if grep -q 'DELIVERY' "$WORK/out/agents_out.log"; then false; fi
    set_dv enforce "agents: [ashigaru3, ashigaru9]"
    RUN_ENV=()
    run_port new startup agents_in "FB_INIT="
    [ "$(cat "$WORK/out/agents_in.recv")" = "$SP9" ]
    grep -q '\[DELIVERY-OK\]' "$WORK/out/agents_in.log"
}

# ═══════════════════════════════════════════════════════════════
# N. 他人の字の知らせの分数(家老 10分・殿 20分。設定で変えられる)(設計 §2.4・§5-7)
# ═══════════════════════════════════════════════════════════════

NBASE=1800000000
# tick_run <未読件数> "<秒オフセット...>" — busy_guard_tick を各時刻で回す(静的な画面。キーは動かぬ)
tick_run() {
    local unread="$1" offs="$2"; shift 2
    run_snippet 'for off in $KG_OFFS; do export INBOX_WATCHER_TEST_NOW=$((KG_BASE + off)); busy_guard_tick "$KG_UNREAD"; done; echo TICKS_DONE' \
        KG_OFFS="$offs" KG_BASE="$NBASE" KG_UNREAD="$unread" BUSYGUARD_RESUME_GAP_SEC=1000000 "$@"
    [[ "$output" == *"TICKS_DONE"* ]]
}

@test "T-DV-N1: 他人の字が続く間の知らせ — 未読があり同じ字が10分続けば家老へ inbox、20分続けば殿へ ntfy(各1通)。キーは一つも送らず、入力欄の字にも触れぬ(observe・enforce とも)" {
    mkscreen foreign_gunshi "作業を終えた。\n\n$RULE\n❯ henosijinaiyou\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    local mode
    for mode in observe enforce; do
        set_dv "$mode"
        install_watcher "$NEW_WATCHER"
        : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"; : > "$KEYLOG"; rm -f "$WORK"/logs/watcher_busy/*.state
        start_static "$WORK/screens/foreign_gunshi.txt"
        tick_run 3 "0 300 599"
        echo "[$mode] 599秒: inbox=$(icount) ntfy=$(ncount)"
        [ "$(icount)" -eq 0 ]; [ "$(ncount)" -eq 0 ]
        tick_run 3 "600 660"
        echo "[$mode] 600秒: inbox=$(icount) ntfy=$(ncount)"; cat "$WORK/inbox_calls.log"
        [ "$(icount)" -eq 1 ]; [ "$(ncount)" -eq 0 ]
        head -1 "$WORK/inbox_calls.log" | grep -q -P '^karo\t'
        head -1 "$WORK/inbox_calls.log" | grep -q 'ashigaru9'
        tick_run 3 "900 1199"
        [ "$(icount)" -eq 1 ]; [ "$(ncount)" -eq 0 ]
        tick_run 3 "1200 1260"
        echo "[$mode] 1200秒: inbox=$(icount) ntfy=$(ncount)"; cat "$WORK/notify.out"
        [ "$(ncount)" -eq 1 ]
        grep -q 'ashigaru9' "$WORK/notify.out"
        tick_run 3 "1500"
        [ "$(icount)" -eq 1 ]; [ "$(ncount)" -eq 1 ]
        # 知らせのために一つもキーを送らぬ・入力欄の字にも触れぬ
        [ "$(keys_total)" -eq 0 ]
        [ ! -s "$WORK/recv.log" ]
        stop_pane
    done
}

@test "T-DV-N3: 同じ止まりにつき1通 — 10/20分の知らせの後、既存の busy_guard の30/60分の知らせ(家老の stage1・殿の ⏳)と重ねて出さぬ(設計 §2.4)。3660秒を過ぎても家老への inbox 1通・殿への ntfy 1通のまま" {
    mkscreen foreign_gunshi "作業を終えた。\n\n$RULE\n❯ henosijinaiyou\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    local mode
    for mode in observe enforce; do
        set_dv "$mode"
        install_watcher "$NEW_WATCHER"
        : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; rm -f "$WORK"/logs/watcher_busy/*.state
        start_static "$WORK/screens/foreign_gunshi.txt"
        tick_run 3 "0 600 1200 1500 1800 2400 3000 3600 3660"
        echo "[$mode] 3660秒: inbox=$(icount) ntfy=$(ncount)"; cat "$WORK/inbox_calls.log" | cut -c1-120; cat "$WORK/notify.out" | cut -c1-120
        [ "$(icount)" -eq 1 ]
        [ "$(ncount)" -eq 1 ]
        stop_pane
    done
}

@test "T-DV-N4: flag off(節なし・off・誤記)では既存の30/60分の知らせが今のまま出る — 他人の字(判別不能)の止まりで、30分で家老へ inbox・60分で殿へ ntfy。delivery_verify の10/20分の知らせは出ぬ" {
    mkscreen foreign_gunshi "作業を終えた。\n\n$RULE\n❯ henosijinaiyou\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    local v
    for v in none off typo_enfroce; do
        set_off_variant "$v"
        install_watcher "$NEW_WATCHER"
        : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; rm -f "$WORK"/logs/watcher_busy/*.state
        start_static "$WORK/screens/foreign_gunshi.txt"
        tick_run 3 "0 600 1200 1799"
        echo "[$v] 1799秒: inbox=$(icount) ntfy=$(ncount)"
        [ "$(icount)" -eq 0 ]; [ "$(ncount)" -eq 0 ]
        tick_run 3 "1800 1860"
        echo "[$v] 1860秒: inbox=$(icount) ntfy=$(ncount)"; cut -c1-100 "$WORK/inbox_calls.log"
        [ "$(icount)" -eq 1 ]
        head -1 "$WORK/inbox_calls.log" | grep -q -P '^karo\t'
        head -1 "$WORK/inbox_calls.log" | grep -q '30分'
        if head -1 "$WORK/inbox_calls.log" | grep -q '送られぬ字'; then false; fi
        [ "$(ncount)" -eq 0 ]
        tick_run 3 "2400 3000 3599"
        [ "$(ncount)" -eq 0 ]
        tick_run 3 "3600 3660"
        echo "[$v] 3660秒: inbox=$(icount) ntfy=$(ncount)"; cut -c1-100 "$WORK/notify.out"
        [ "$(ncount)" -eq 1 ]
        grep -q '60分' "$WORK/notify.out"
        if grep -q '送られていない字' "$WORK/notify.out"; then false; fi
        if grep -rq 'DELIVERY' "$WORK/snippet.log"; then false; fi
        stop_pane
    done
}

@test "T-DV-N5: 入力欄が空になった後に別の訳で止まれば、既存の30/60分の知らせが出る — 他人の字で10/20分の知らせを出した後、字が消えて(空の入力欄・働き中の画面)未読が残ると、delivery_verify の止まりの記録は戻り、既存の知らせが重ねぬ止めを外れて出る" {
    mkscreen foreign_gunshi "作業を終えた。\n\n$RULE\n❯ henosijinaiyou\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    mkscreen working_empty "⏺ Bash(sleep 100)\n  ⎿  Running…\n\n✻ Cogitating… (12s · ↓ 1.2k tokens · esc to interrupt)\n\n$RULE\n❯ \n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt\n"
    set_dv enforce
    install_watcher "$NEW_WATCHER"
    start_static "$WORK/screens/foreign_gunshi.txt"
    tick_run 3 "0 600 1200 1500"
    echo "他人の字: inbox=$(icount) ntfy=$(ncount)"
    [ "$(icount)" -eq 1 ]; [ "$(ncount)" -eq 1 ]
    grep -q 'dv_karo_sent=' "$WORK/logs/watcher_busy/ashigaru9.state"
    stop_pane
    # 字が消えた: 空の入力欄・働き中の画面。止まりの記録は戻り、重ねぬ止めも外れる
    start_static "$WORK/screens/working_empty.txt"
    tick_run 3 "1500 1799"
    echo "字が消えた直後: inbox=$(icount) ntfy=$(ncount)"
    [ "$(icount)" -eq 1 ]; [ "$(ncount)" -eq 1 ]
    if grep -q 'dv_karo_sent=\|dv_lord_sent=\|dv_imm=\|dv_since=\|dv_stuck=' "$WORK/logs/watcher_busy/ashigaru9.state"; then false; fi
    grep -q 'DELIVERY-CLEAR' "$WORK/snippet.log"
    tick_run 3 "1800"
    echo "1800秒: inbox=$(icount) ntfy=$(ncount)"; cut -c1-100 "$WORK/inbox_calls.log"
    [ "$(icount)" -eq 2 ]; [ "$(ncount)" -eq 1 ]
    sed -n 2p "$WORK/inbox_calls.log" | grep -q -P '^karo\t'
    sed -n 2p "$WORK/inbox_calls.log" | grep -q '働き中のまま未読'
    tick_run 3 "2400 3000 3599"
    [ "$(ncount)" -eq 1 ]
    tick_run 3 "3600"
    echo "3600秒: inbox=$(icount) ntfy=$(ncount)"; cut -c1-100 "$WORK/notify.out"
    [ "$(ncount)" -eq 2 ]
    sed -n 2p "$WORK/notify.out" | grep -q '働き中のまま'
    sed -n 2p "$WORK/notify.out" | grep -q '60分'
    stop_pane
}

@test "T-DV-N2: 知らせの分数は settings(foreign_karo_minutes・foreign_lord_minutes)で変えられる — 2分・4分にすると、その分数で家老・殿へ。off では出ぬ" {
    mkscreen foreign_gunshi "作業を終えた。\n\n$RULE\n❯ henosijinaiyou\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    set_dv enforce "foreign_karo_minutes: 2" "foreign_lord_minutes: 4"
    install_watcher "$NEW_WATCHER"
    start_static "$WORK/screens/foreign_gunshi.txt"
    tick_run 3 "0 60 119"
    [ "$(icount)" -eq 0 ]; [ "$(ncount)" -eq 0 ]
    tick_run 3 "120 180 239"
    echo "2分: inbox=$(icount) ntfy=$(ncount)"
    [ "$(icount)" -eq 1 ]; [ "$(ncount)" -eq 0 ]
    tick_run 3 "240 300"
    echo "4分: inbox=$(icount) ntfy=$(ncount)"
    [ "$(ncount)" -eq 1 ]
    stop_pane
    # off では分数に達しても(既存の30分より前は)何も出ぬ
    set_dv off "foreign_karo_minutes: 2" "foreign_lord_minutes: 4"
    : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"; rm -f "$WORK"/logs/watcher_busy/*.state
    start_static "$WORK/screens/foreign_gunshi.txt"
    tick_run 3 "0 120 240 600 1200"
    [ "$(icount)" -eq 0 ]; [ "$(ncount)" -eq 0 ]
    stop_pane
}

# ═══════════════════════════════════════════════════════════════
# I. 隔離の実測
# ═══════════════════════════════════════════════════════════════

@test "T-DV-I1: 試験は使い捨ての別 tmux サーバだけに触る — ソケットは作業木の中・既定ソケットでない、ラッパは使い捨て以外へ中継せず記録もしない" {
    install_watcher "$NEW_WATCHER"
    start_box
    local sock
    sock="$(iso_tmux display-message -p '#{socket_path}')"
    echo "socket=$sock"
    case "$sock" in "$WORK"/*) ;; *) false ;; esac
    [ "$sock" != "/tmp/tmux-$(id -u)/default" ]
    : > "$KEYLOG"
    run env -u TMUX_TMPDIR -u TMUX -u TMUX_PANE KG_WORK="$WORK" KEYLOG="$KEYLOG" REAL_TMUX=/bin/false "$WORK/bin/tmux" send-keys -t multiagent:0.0 "x"
    [ "$status" -eq 97 ]
    [ "$(grep -c '^KEY' "$KEYLOG")" -eq 0 ]
    run env TMUX_TMPDIR=/tmp KG_WORK="$WORK" KEYLOG="$KEYLOG" REAL_TMUX=/bin/false "$WORK/bin/tmux" send-keys -t multiagent:0.0 "x"
    [ "$status" -eq 97 ]
}

# ═══════════════════════════════════════════════════════════════
# A. /clear の送り口は C-u の消しまでで止める(inboxN を打たぬ)(QC1 指摘 1・subtask_309_T1b の A)
# ═══════════════════════════════════════════════════════════════
# 背景: /clear が入力欄に残った時に送り直しで inboxN を打つと、/clear の代わりに合図が入って文脈の消去が黙って抜ける
#   (result=ok と出て成功に見える)。cli-command:* の口では C-u で消すところまでで止め、家老へ『届かず・出し直しを』と 1 通、1 で戻す。

@test "T-DV-A1: /clear の残り(Enter が落ちた)— enforce では C-u だけを送り、inboxN も /clear も打たず(受理 0 文)、send_cli_command は 1 で戻り(clear_sent が立たぬ)、clear_undelivered が記帳され、家老へ 1 通(clear_command が届かず)・殿へは ntfy を出さぬ" {
    set_dv enforce
    RUN_ENV=()
    run_port new clear clear_resid "FB_DROP_ENTER=1"
    echo "--- keys ---"; cat "$WORK/out/clear_resid.keys"; echo "--- log ---"; grep -E 'DELIVERY|SEND_RC' "$WORK/out/clear_resid.log"; echo "--- inbox ---"; cat "$WORK/out/clear_resid.inbox"
    local keys="$WORK/out/clear_resid.keys"
    # 受理された文が無い: /clear も inbox1 も入力欄から送られておらぬ(Enter は最初の1回が落ちたまま)
    [ ! -s "$WORK/out/clear_resid.recv" ]
    # 打った文字列は最初の /clear(text(6))の1回だけ。inbox1(text(6))を打つ送り直しの列は無い=text は1本
    [ "$(grep -c -P '^KEY\t0\t(-l )?text\(' "$keys")" -eq 1 ]
    # Enter は最初の /clear の1回だけ(送り直しの Enter が無い)
    [ "$(grep -c -P '^KEY\t1\t' "$keys")" -eq 1 ]
    # 消しは C-u(1回以上)
    [ "$(grep -c -P '^KEY\t0\tC-u$' "$keys")" -ge 1 ]
    # 最後の送りは C-u(inbox も Enter も後に続かぬ)
    tail -1 "$keys" | grep -q -P '^KEY\t0\tC-u$'
    # 戻り値は 1(0 だと呼び手が clear_sent=1 として AUTO-RECOVERY の task_assigned を積む)
    grep -q 'SEND_RC=1' "$WORK/out/clear_resid.log"
    # 記帳: clear_undelivered(ok ではない)
    recover_line "$WORK/out/clear_resid.log" | grep -q 'result=clear_undelivered'
    if grep -q '\[DELIVERY-RECOVER\].*result=ok' "$WORK/out/clear_resid.log"; then false; fi
    # 家老へ 1 通: clear_command が届かず・出し直しを。殿へは出さぬ
    [ "$(grep -c . "$WORK/out/clear_resid.inbox")" -eq 1 ]
    head -1 "$WORK/out/clear_resid.inbox" | grep -q -P '^karo\t'
    head -1 "$WORK/out/clear_resid.inbox" | grep -q 'ashigaru9'
    head -1 "$WORK/out/clear_resid.inbox" | grep -q 'clear_command'
    head -1 "$WORK/out/clear_resid.inbox" | grep -q '出し直'
    [ ! -s "$WORK/out/clear_resid.notify" ]
}

@test "T-DV-A2: 対照 — /clear が通れば(Enter が落ちぬ)何も足さぬ: 受理は /clear の1回・send_cli_command は 0・送り直しも家老への知らせも無い。合図 inboxN の口は今まで通り送り直す(A の変更は cli-command:* の口だけ)" {
    set_dv enforce
    RUN_ENV=()
    run_port new clear clear_ok "FB_INIT="
    echo "--- keys ---"; cat "$WORK/out/clear_ok.keys"; grep -E 'DELIVERY|SEND_RC' "$WORK/out/clear_ok.log" || true
    grep -qx '/clear' "$WORK/out/clear_ok.recv"
    grep -q 'SEND_RC=0' "$WORK/out/clear_ok.log"
    if grep -q 'clear_undelivered' "$WORK/out/clear_ok.log"; then false; fi
    [ ! -s "$WORK/out/clear_ok.notify" ]
    if grep -q 'clear_command' "$WORK/out/clear_ok.inbox"; then false; fi
    # 合図の口は変わらず送り直す(P4 と同じ): 受理は inbox1 の1回・result=ok
    run_port new nudge nudge_still "FB_DROP_ENTER=1"
    [ "$(cat "$WORK/out/nudge_still.recv")" = "inbox1" ]
    recover_line "$WORK/out/nudge_still.log" | grep -q 'result=ok'
}

@test "T-DV-A3: /clear の残りは observe では何もせぬ(キーを足さず記録だけ)— C-u も inboxN も出ず、clear_undelivered も出ぬ。呼び手へは 1(他人の字・読めぬ時と同じ=次の周期で再判定)" {
    set_dv observe
    RUN_ENV=()
    run_port new clear clear_obs "FB_DROP_ENTER=1"
    echo "--- keys ---"; cat "$WORK/out/clear_obs.keys"; grep -E 'DELIVERY|SEND_RC' "$WORK/out/clear_obs.log" || true
    [ "$(grep -c -P '^KEY\t0\tC-u$' "$WORK/out/clear_obs.keys")" -eq 0 ]
    [ "$(grep -c -P '^KEY\t0\t(-l )?text\(' "$WORK/out/clear_obs.keys")" -eq 1 ]
    [ ! -s "$WORK/out/clear_obs.recv" ]
    if grep -q 'clear_undelivered' "$WORK/out/clear_obs.log"; then false; fi
    grep -q 'SEND_RC=1' "$WORK/out/clear_obs.log"
}

# ═══════════════════════════════════════════════════════════════
# G. 周期(tick)の居座りの口も /clear の残りに合図を打たぬ(QC2 の指摘 G・subtask_309_B2)
# ═══════════════════════════════════════════════════════════════
# 背景: A は送り口が cli-command:* の時だけ『C-u で消して止まる』にした。だが見張りの周期(busy_guard_tick → _dv_tick)は、入力欄が ours のまま
#   60 秒居座れば wk_recover_residue tick を呼ぶ。送り口の名が tick ゆえ A の分岐に当たらず、居座った /clear(/new・/new-chat)の残りを C-u で消した後に
#   合図 inboxN を打ち result=ok と記す。足軽は /clear されぬまま前の task の文脈で起こされ、成功に見える(QC1 指摘 1 と同じ型)。
#   直し: 送り口の名でなく『最初に見えた残りの中身』が CLI の文(/clear・/new・/new-chat)なら、tick でも clear_undelivered の道へ回す。

@test "T-DV-G1: tick の居座りの /clear・/new・/new-chat(enforce・未読 1・60 秒超)— C-u だけを送り、inboxN も文字列も Enter も打たず(受理 0 文)、clear_undelivered が port=tick で記帳され、家老へ 1 通・殿へは ntfy を出さぬ" {
    set_dv enforce
    write_inbox_n 1
    install_watcher "$NEW_WATCHER"
    local cmd
    for cmd in /clear /new /new-chat; do
        : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"; : > "$KEYLOG"; : > "$WORK/recv.log"; rm -f "$WORK"/logs/watcher_busy/*.state
        start_box "FB_INIT=$(init_file "$cmd")"
        tick_run 1 "0 70 140"
        echo "--- [$cmd] keys ---"; cat "$KEYLOG"; echo "--- recv ---"; cat "$WORK/recv.log"
        echo "--- log ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true; echo "--- inbox ---"; cat "$WORK/inbox_calls.log"
        # 居座りを見つけて(port=tick・lingering)動いた
        grep -q 'DELIVERY-STUCK.*port=tick.*stage=lingering' "$WORK/snippet.log"
        # 送ったキーは C-u だけ(1 回以上)。文字列(inbox1 の text(6))も Enter も無い
        [ "$(keys_cu)" -ge 1 ]
        [ "$(keys_total)" -eq "$(keys_cu)" ]
        [ "$(keys_enter)" -eq 0 ]
        if grep -q -P '\ttext\(' "$KEYLOG"; then false; fi
        # 受理された文が無い(inbox1 も /clear も送信されておらぬ)
        [ ! -s "$WORK/recv.log" ]
        # 記帳は clear_undelivered(ok ではない)・口の名は tick
        recover_line "$WORK/snippet.log" | grep -q 'result=clear_undelivered'
        recover_line "$WORK/snippet.log" | grep -q 'port=tick'
        if grep -q '\[DELIVERY-RECOVER\].*result=ok' "$WORK/snippet.log"; then false; fi
        # 家老へ 1 通(足軽名つき)・殿へは出さぬ
        [ "$(icount)" -eq 1 ]
        head -1 "$WORK/inbox_calls.log" | grep -q -P '^karo\t'
        head -1 "$WORK/inbox_calls.log" | grep -q 'ashigaru9'
        [ "$(ncount)" -eq 0 ]
        stop_pane
    done
}

@test "T-DV-G2: 対照 — tick の居座りが合図(inbox1)・起動の口上なら、今まで通り C-u の後 inbox1 を送り直して result=ok(G の変更は CLI の文の残りだけ)。受理は inbox1 の 1 回・clear_undelivered も出ず・殿へも出さぬ" {
    set_dv enforce
    write_inbox_n 1
    install_watcher "$NEW_WATCHER"
    local init
    for init in "inbox1" "$SP9"; do
        : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"; : > "$KEYLOG"; : > "$WORK/recv.log"; rm -f "$WORK"/logs/watcher_busy/*.state
        start_box "FB_INIT=$(init_file "$init")"
        tick_run 1 "0 70 140"
        echo "--- [${init:0:12}] keys ---"; cat "$KEYLOG"; echo "--- recv ---"; cat "$WORK/recv.log"
        echo "--- log ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true; echo "--- inbox ---"; cat "$WORK/inbox_calls.log"
        grep -q 'DELIVERY-STUCK.*port=tick.*stage=lingering' "$WORK/snippet.log"
        # 受理は inbox1 の 1 回(C-u の後の送り直し)
        [ "$(cat "$WORK/recv.log")" = "inbox1" ]
        [ "$(keys_cu)" -ge 1 ]
        [ "$(keys_enter)" -eq 1 ]
        recover_line "$WORK/snippet.log" | grep -q 'result=ok'
        if grep -q 'clear_undelivered' "$WORK/snippet.log"; then false; fi
        # 家老への文に clear_command の出し直しを求める文は出ぬ・殿へも出さぬ
        if grep -q 'clear_command' "$WORK/inbox_calls.log"; then false; fi
        [ "$(ncount)" -eq 0 ]
        stop_pane
    done
}

@test "T-DV-G3: 家老への文は C-u の回数で書き分ける(QC2 の H)— C-u で消した(cu>=1)なら『C-u で消した』、C-u の前に空だった(cu=0=/clear が遅れて通った見込み)なら『C-u の前に空になっていた』で、C-u で消した事実を偽らぬ。どちらも clear_undelivered・家老へ 1 通・殿へは出さぬ" {
    set_dv enforce
    install_watcher "$NEW_WATCHER"
    local cu line
    for cu in 3 0; do
        : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"
        run_snippet '_dv_load || true; WK_PORT=tick; _dv_report clear_undelivered "/clear" "$KG_CU"; echo REPORT_DONE' KG_CU="$cu"
        echo "--- [cu=$cu] ---"; cat "$WORK/snippet.log"; cat "$WORK/inbox_calls.log"
        [[ "$output" == *"REPORT_DONE"* ]]
        grep -q "port=tick head=\"/clear\" cu=$cu result=clear_undelivered" "$WORK/snippet.log"
        [ "$(icount)" -eq 1 ]
        line="$(head -1 "$WORK/inbox_calls.log")"
        [[ "$line" == karo$'\t'* ]]
        [[ "$line" == *ashigaru9* ]]
        [[ "$line" == *clear_command* ]]
        [ "$(ncount)" -eq 0 ]
        if [ "$cu" -eq 0 ]; then
            [[ "$line" == *"C-u の前に空"* ]]
            if [[ "$line" == *"C-u で消した"* ]]; then false; fi
        else
            [[ "$line" == *"C-u で消した"* ]]
            if [[ "$line" == *"C-u の前に空"* ]]; then false; fi
        fi
    done
}

# ═══════════════════════════════════════════════════════════════
# T. 試験の口は settings の delivery_verify.test の鍵からも読む(QC1 B・subtask_309_T1b の B)
# ═══════════════════════════════════════════════════════════════
# 環境変数(DV_TEST_*)は本番の見張り役へ渡せぬため、鍵(disable_prevent・drop_retry_enter・ntfy_tag)を tick ごとに読む。
# 既定は全て false・鍵が無ければ今と同じ・環境変数とは OR。

@test "T-DV-T1: 読み口 — test の鍵が無い・空・false・真偽値でない値は 000(既定 false)、true の鍵だけが 1(disable_prevent・drop_retry_enter・ntfy_tag の順の 3 桁)" {
    local line
    install_watcher "$NEW_WATCHER"
    set_dv enforce
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "鍵なし: $line"
    [ "${line##* }" = "000" ]
    set_dv enforce "test: {}"
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "空: $line"; [ "${line##* }" = "000" ]
    set_dv enforce "test: {disable_prevent: false, drop_retry_enter: false, ntfy_tag: false}"
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "全て false: $line"; [ "${line##* }" = "000" ]
    set_dv enforce "test: {disable_prevent: \"true\", drop_retry_enter: 1, ntfy_tag: yes_please}"
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "真偽値でない値: $line"; [ "${line##* }" = "000" ]
    set_dv enforce "test: [disable_prevent]"
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "型違い: $line"; [ "${line##* }" = "000" ]
    set_dv enforce "test: {disable_prevent: true}"
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "disable_prevent: $line"; [ "${line##* }" = "100" ]
    set_dv enforce "test: {drop_retry_enter: true}"
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "drop_retry_enter: $line"; [ "${line##* }" = "010" ]
    set_dv enforce "test: {ntfy_tag: true}"
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "ntfy_tag: $line"; [ "${line##* }" = "001" ]
    set_dv enforce "test: {disable_prevent: true, drop_retry_enter: true, ntfy_tag: true}"
    run_snippet '_read_delivery_verify_settings'; line="$output"; echo "全て true: $line"; [ "${line##* }" = "111" ]
    # mode など他の値の読みは鍵に引きずられぬ
    echo "$line" | grep -q '^enforce '
    # 節ごと無ければ 000 を含む安全側の1行
    settings_fresh
    run_snippet '_read_delivery_verify_settings'; echo "節なし: $output"; [ "$output" = "off - 10 20 40 000" ]
}

@test "T-DV-T2: 鍵が無ければ今と同じ — enforce で test の鍵が無い・空・全て false の時、T0 の型でも予防が働き(Enter が通り口上が届く)、検知・送り直しの C-u は出ぬ(P1 と同じ列)" {
    local v
    for v in none empty allfalse; do
        case "$v" in
            none)     set_dv enforce ;;
            empty)    set_dv enforce "test: {}" ;;
            allfalse) set_dv enforce "test: {disable_prevent: false, drop_retry_enter: false, ntfy_tag: false}" ;;
        esac
        RUN_ENV=()
        run_port new startup "tkey_$v" "FB_INIT="
        echo "--- $v ---"; cat "$WORK/out/tkey_$v.keys"
        [ "$(cat "$WORK/out/tkey_$v.recv")" = "$SP9" ]
        grep -q '\[DELIVERY-OK\]' "$WORK/out/tkey_$v.log"
        if grep -q '\[DELIVERY-STUCK\]' "$WORK/out/tkey_$v.log"; then false; fi
        [ "$(grep -c '^KEY' "$WORK/out/tkey_$v.keys")" -eq 4 ]
    done
}

@test "T-DV-T3: disable_prevent の鍵で予防が切れる — 環境変数なしでも、settings の鍵が true なら T0 の型で Enter が止まり、検知(enter_withheld)・C-u・inbox1 の送り直しで足軽が動く(P2 と同じ列)" {
    set_dv enforce "test: {disable_prevent: true}"
    RUN_ENV=()
    run_port new startup tkey_dp "FB_INIT="
    echo "--- keys ---"; cat "$WORK/out/tkey_dp.keys"; grep -E 'DELIVERY|WITHHELD' "$WORK/out/tkey_dp.log"
    grep -q '\[DELIVERY-STUCK\].*stage=enter_withheld' "$WORK/out/tkey_dp.log"
    recover_line "$WORK/out/tkey_dp.log" | grep -q 'result=ok'
    [ "$(cat "$WORK/out/tkey_dp.recv")" = "inbox1" ]
    # 鍵を false に戻せば予防が戻る(同じ画面で口上が届く)
    set_dv enforce "test: {disable_prevent: false}"
    run_port new startup tkey_dp_back "FB_INIT="
    [ "$(cat "$WORK/out/tkey_dp_back.recv")" = "$SP9" ]
}

@test "T-DV-T4: drop_retry_enter の鍵で送り直しの Enter を落とす — 環境変数なしでも、鍵が true なら C-u と inbox1 は送るが Enter は送らず(0 回)、retry_failed で家老へ 1 通・殿へ ntfy 1 通。鍵が無ければ同じ残りが ok で直る" {
    set_dv enforce "test: {drop_retry_enter: true}"
    RUN_ENV=()
    run_verify "$SP9" tkey_dre "FB_INIT=$(init_file "$SP9")"
    echo "--- keys ---"; cat "$WORK/out/tkey_dre.keys"; grep -E 'DELIVERY' "$WORK/out/tkey_dre.log"
    [ "$(grep -c -P '^KEY\t0\t(-l )?text\(6\)$' "$WORK/out/tkey_dre.keys")" -eq 1 ]
    [ "$(grep -c -P '^KEY\t1\t' "$WORK/out/tkey_dre.keys")" -eq 0 ]
    [ ! -s "$WORK/out/tkey_dre.recv" ]
    recover_line "$WORK/out/tkey_dre.log" | grep -q 'result=retry_failed'
    grep -q 'drop_retry_enter' "$WORK/out/tkey_dre.log"
    [ "$(grep -c . "$WORK/out/tkey_dre.notify")" -eq 1 ]
    # 鍵なし(対照): 同じ残りは送り直しの Enter が通って ok
    set_dv enforce
    rm -f "$WORK"/logs/watcher_busy/*.state   # 前の止まり(送り直し済み)の記録を捨てて、新しい止まりとして始める
    run_verify "$SP9" tkey_dre_off "FB_INIT=$(init_file "$SP9")"
    [ "$(cat "$WORK/out/tkey_dre_off.recv")" = "inbox1" ]
    recover_line "$WORK/out/tkey_dre_off.log" | grep -q 'result=ok'
}

@test "T-DV-T5: ntfy_tag の鍵で殿への ntfy の頭に [試験] が付く — 他人の字が20分続く知らせで、鍵が true なら本文の先頭が [試験]、鍵が無ければ付かぬ。環境変数 DV_TEST_NTFY_TAG=1 だけでも付く(OR)" {
    mkscreen foreign_gunshi "作業を終えた。\n\n$RULE\n❯ henosijinaiyou\n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    local v
    for v in tagged plain env; do
        case "$v" in
            tagged) set_dv enforce "test: {ntfy_tag: true}"; RUN_ENV=() ;;
            plain)  set_dv enforce; RUN_ENV=() ;;
            env)    set_dv enforce; RUN_ENV=(DV_TEST_NTFY_TAG=1) ;;
        esac
        install_watcher "$NEW_WATCHER"
        : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$KEYLOG"; rm -f "$WORK"/logs/watcher_busy/*.state
        start_static "$WORK/screens/foreign_gunshi.txt"
        tick_run 3 "0 600 1200" "${RUN_ENV[@]}"
        echo "[$v] ntfy: $(cat "$WORK/notify.out")"
        [ "$(ncount)" -eq 1 ]
        grep -q 'ashigaru9' "$WORK/notify.out"
        if [ "$v" = plain ]; then
            if grep -q '試験' "$WORK/notify.out"; then false; fi
        else
            head -1 "$WORK/notify.out" | grep -q '^\[試験\] '
        fi
        stop_pane
    done
}

@test "T-DV-T6: 鍵は tick ごとに読む(見張り役の起こし直しが要らぬ)— 同じ見張り役のプロセスの中で settings の鍵を false→true に書き換えると、次の読みから効く。off の時は鍵が全て true でも何も変わらぬ(今の版と同じ送り)" {
    install_watcher "$NEW_WATCHER"
    set_dv enforce "test: {disable_prevent: false}"
    run_snippet '_dv_load; echo "T_BEFORE=$DV_T"
        sed -i "s/disable_prevent: false/disable_prevent: true/" "$KG_WORK/config/settings.yaml"
        _dv_load; echo "T_AFTER=$DV_T"
        if _dv_test_flag DV_TEST_DISABLE_PREVENT 1; then echo "FLAG_AFTER=on"; else echo "FLAG_AFTER=off"; fi'
    echo "$output"
    echo "$output" | grep -q 'T_BEFORE=000'
    echo "$output" | grep -q 'T_AFTER=100'
    echo "$output" | grep -q 'FLAG_AFTER=on'
    # off では鍵が全て true でも今の版と一字違わぬ(T0 の型・Enter が落ちる合図・/clear の3口)
    local port opts
    for port in startup nudge clear; do
        case "$port" in startup) opts=("FB_INIT=") ;; *) opts=("FB_DROP_ENTER=99") ;; esac
        RUN_ENV=()
        run_port old "$port" "t6_old_$port" "${opts[@]}"
        set_dv off "test: {disable_prevent: true, drop_retry_enter: true, ntfy_tag: true}"
        RUN_ENV=(KG_STUB=1)
        run_port new "$port" "t6_new_$port" "${opts[@]}"
        diff "$WORK/out/t6_old_$port.keys" "$WORK/out/t6_new_$port.keys"
        diff "$WORK/out/t6_old_$port.recv" "$WORK/out/t6_new_$port.recv"
        cmds_cmp "$port" "$WORK/out/t6_old_$port.cmds" "$WORK/out/t6_new_$port.cmds"   # /clear の口だけ capture-pane が増えてよい(穴 J・cmds_cmp)
        [ ! -s "$WORK/dv_called" ]
        if grep -q 'DELIVERY' "$WORK/out/t6_new_$port.log"; then false; fi
        [ ! -s "$WORK/out/t6_new_$port.notify" ]
    done
}

@test "T-DV-I2: 生きた陣のプロセスに左右されぬ — AGENT_ID=shogun の自己監視(pgrep -f \"inotifywait.*inbox/shogun.yaml\" に合う別プロセスグループのプロセス)が居ても、試験の中の agent_has_self_watch は『無い』と読む(T-DV-S1 の揺れの原因を塞いだ証拠)" {
    install_watcher "$NEW_WATCHER"
    # 見張り役と別のプロセスグループ(setsid)で、cmdline に inotifywait と inbox/shogun.yaml を持つ囮を 8 秒だけ生かす(自分で終わる)
    setsid bash -c ': inotifywait inbox/shogun.yaml; sleep 8' >/dev/null 2>&1 &
    command sleep 0.5
    # 対照: 本物の pgrep(囮を見つける)なら自己監視『有り』と読むこと — 囮が効いている証拠
    run env AGENT_ID=shogun bash -c 'pgrep -f "inotifywait.*inbox/shogun.yaml" >/dev/null'
    [ "$status" -eq 0 ]
    # 試験の中(偽の pgrep が先)では『無い』
    run_snippet 'if agent_has_self_watch; then echo SELF=yes; else echo SELF=no; fi' KG_AGENT=shogun
    echo "$output"
    echo "$output" | tail -1 | grep -qx 'SELF=no'
}

# ═══════════════════════════════════════════════════════════════
# J. /clear を打つ二つの口は、入力の行に残りがあれば打たぬ(穴 J・cmd_309 subtask_309_J_test)
# ═══════════════════════════════════════════════════════════════
# 背景: 関門(_wk_classify)は入力の行が inboxN だけなら『待機』と読んで通す(合図の口は打つ前に C-u で消すので困らぬ)。ところが /clear を打つ
#   二つの口 — send_context_reset(task_assigned の前の /clear)と send_cli_command(clear_command・段上げ Phase 3 の /clear・/model。C-c の後)—
#   は打つ前に行を消さず、働き中に C-c を受けても入力の行は残る。残りの inbox1 に /clear が継ぎ足され『inbox1/clear』の一文が送られ、/clear は効かぬ。
#   off でも起き(11-01 足軽5・11-29 足軽6 の会話の記録に各 1 件)、送った後は空になるので確かめ(DELIVERY-OK)でも拾えぬ。設計: queue/reports/cmd309_J.md。
# 殿の裁定(ruling_20261129_1835 (1))の直し: ①打つ前に入力の行を読み、空(薄字の提案文を含む)でなければ打たず 1 で戻し、家老へ inbox 1 通(全ての mode)・ログ 1 行。
#   ②打った後 Enter の直前に入力の行が打った文と一字違わぬかを確かめ、違えば Enter を送らず 1 で戻す(全ての mode)。
#   ③send_context_reset も、打った後に /clear が届いたかを wk_verify_delivered(cli-command:/clear)の道に乗せる(observe/enforce。off は即戻り)。
#   ④delivery_verify が止まりを知らせた後は、入力の行が空になるまで全ての口のキーを見送る(KEY-WITHHELD reason=dv_notified・observe/enforce のみ)。
#   ⑤関門が入力の行の inboxN を待機と読んで通した時に [KEY-GATE] … prompt=inboxN の 1 行。 ⑥見張り役は起動の時に commit をログに 1 行。
# ログの字の名は下の 3 つの定数(実装が違えばここだけ合わせる)。
J_TAG_RESIDUE="CMD-RESIDUE"       # ①の見送り(入力の行に残りがあり打たなかった)
J_TAG_MISMATCH="CMD-MISMATCH"     # ②の見送り(Enter の直前に打った文と一致せず Enter を送らなかった)
J_TAG_COMMIT="WATCHER-COMMIT"     # ⑥の起動の行。同じ行に git の HEAD の短い hash と dirty=0(未 commit の差分なし)/dirty=1(あり)
J_TAG_HELD="CMD-HELD"           # 穴 J-c: ①で見送った周期は合図の口・段上げへ進まず戻る(process_unread が 1 行記す)

write_j_driver() {
    cat > "$WORK/jport.sh" <<'EOF'
export ASW_PHASE=1
touch "$IDLE_FLAG_DIR/shogun_idle_${AGENT_ID}"
NEW_CONTEXT_SENT=0; STARTUP_PROMPT_SENT=0; LAST_CLEAR_TS=0; LAST_NUDGE_TS=0; LAST_NUDGE_COUNT=""; LAST_ASSIGNMENT_TS=0; FIRST_UNREAD_SEEN=0
case "$KG_JPORT" in
    reset) send_context_reset && echo "J_RC=0" || echo "J_RC=$?" ;;
    cli)   send_cli_command "$KG_JCMD" && echo "J_RC=0" || echo "J_RC=$?" ;;
esac
echo "J_LAST_CLEAR_TS=$LAST_CLEAR_TS"
echo PORT_DONE
EOF
}

# run_j <reset|cli> <tag> <cli の文(reset では空)> [FB_...=...] — 偽の入力欄を立て、口(send_context_reset / send_cli_command)を 1 回呼ぶ。記録は $WORK/out/<tag>.*
run_j() {
    local kind="$1" tag="$2" cmd="$3"; shift 3
    : > "$KEYLOG"; : > "$WORK/recv.log"; : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"
    install_watcher "$NEW_WATCHER"
    start_box "$@"
    write_j_driver
    run_snippet 'source "$KG_WORK/jport.sh"' KG_JPORT="$kind" KG_JCMD="$cmd" WK_STARTUP_WAIT_TRIES=1
    [[ "$output" == *"PORT_DONE"* ]]
    command sleep 0.5
    cp "$KEYLOG" "$WORK/out/$tag.keys"; cp "$WORK/recv.log" "$WORK/out/$tag.recv"; cp "$WORK/snippet.log" "$WORK/out/$tag.log"
    cp "$WORK/notify.out" "$WORK/out/$tag.notify"; cp "$WORK/inbox_calls.log" "$WORK/out/$tag.inbox"; cp "$WORK/tmuxcmds.log" "$WORK/out/$tag.cmds"
    stop_pane
}

j_rc() { grep -o 'J_RC=[0-9]*' "$WORK/out/$1.log" | tail -1 | cut -d= -f2; }
j_tag_count() { grep -c "\[$2\]" "$WORK/out/$1.log" || true; }
j_karo_calls() { grep -c -P '^karo\t' "$WORK/out/$1.inbox" || true; }
j_show() {   # 失敗の読み取り用に実の記録を出す
    echo "--- [$1] keys ---"; cat "$WORK/out/$1.keys"; echo "--- recv ---"; cat "$WORK/out/$1.recv"
    echo "--- log ---"; grep -E 'J_RC|J_LAST|CMD-|KEY-|DELIVERY|CONTEXT-RESET|SEND-KEYS' "$WORK/out/$1.log" || true; echo "--- inbox ---"; cat "$WORK/out/$1.inbox"
}

# j_expect_refused <tag> <reset|cli> — ①の見送り: 打たず(reset はキー 0・cli は C-c の後で止まる=C-c のほかのキー 0)、受理 0 文、1 で戻り、
#   LAST_CLEAR_TS が立たず、家老へ inbox 1 通(足軽名つき)、ログ 1 行。
j_expect_refused() {
    local tag="$1" kind="$2"
    j_show "$tag"
    if [ "$kind" = reset ]; then
        [ ! -s "$WORK/out/$tag.keys" ]
    else
        # C-c は打つ前の消しの試み(Codex 以外)。その後は何も打たぬ: 文字列も Enter も C-u も無い
        if grep -v -P '^KEY\t0\tC-c$' "$WORK/out/$tag.keys"; then false; fi
    fi
    [ ! -s "$WORK/out/$tag.recv" ]
    [ "$(j_rc "$tag")" = "1" ]
    grep -q 'J_LAST_CLEAR_TS=0$' "$WORK/out/$tag.log"
    [ "$(j_karo_calls "$tag")" -eq 1 ]
    grep -P '^karo\t' "$WORK/out/$tag.inbox" | grep -q 'ashigaru9'
    [ "$(j_tag_count "$tag" "$J_TAG_RESIDUE")" -eq 1 ]
}

# j_expect_mismatch <tag> — ②の見送り: 文は打ったが Enter を送らず、受理 0 文、1 で戻り、LAST_CLEAR_TS が立たず、ログ 1 行。
j_expect_mismatch() {
    local tag="$1"
    j_show "$tag"
    [ "$(keys_enter_of "$tag")" -eq 0 ]
    [ ! -s "$WORK/out/$tag.recv" ]
    [ "$(j_rc "$tag")" = "1" ]
    grep -q 'J_LAST_CLEAR_TS=0$' "$WORK/out/$tag.log"
    [ "$(j_tag_count "$tag" "$J_TAG_MISMATCH")" -eq 1 ]
    [ "$(j_tag_count "$tag" "$J_TAG_RESIDUE")" -eq 0 ]
}
keys_enter_of() { grep -c -P '^KEY\t1\t' "$WORK/out/$1.keys" || true; }

# j_expect_passed <tag> <文> — 対照: 今までどおり打って Enter まで届く(受理の最初の文が <文>・0 で戻り・見送りの記録も家老への知らせも無い)
j_expect_passed() {
    local tag="$1" want="$2"
    j_show "$tag"
    [ "$(head -1 "$WORK/out/$tag.recv")" = "$want" ]
    [ "$(j_rc "$tag")" = "0" ]
    [ "$(keys_enter_of "$tag")" -ge 1 ]
    [ "$(j_tag_count "$tag" "$J_TAG_RESIDUE")" -eq 0 ]
    [ "$(j_tag_count "$tag" "$J_TAG_MISMATCH")" -eq 0 ]
    [ "$(j_karo_calls "$tag")" -eq 0 ]
}

@test "T-DV-J1: off — 入力の行に inbox1 が残る時、send_context_reset は /clear を打たぬ(キー 0・受理 0 文)・1 で戻る(呼び手は NEW_CONTEXT_SENT を立てぬ)・家老へ inbox 1 通・ログ 1 行。11-29 足軽6 の『inbox1/clear』の型" {
    settings_fresh
    run_j reset j1_off "" "FB_INIT=$(init_file 'inbox1')"
    j_expect_refused j1_off reset
    # off では delivery_verify の記帳(STUCK・RECOVER・OK)は出ず、殿への ntfy も無い。家老への inbox(DELIVERY-NOTICE の行)だけが出る
    if grep -q -E 'DELIVERY-(STUCK|RECOVER|OK)' "$WORK/out/j1_off.log"; then false; fi
    [ ! -s "$WORK/out/j1_off.notify" ]
}

@test "T-DV-J2: observe・enforce でも同じ — send_context_reset は inbox1 の残りに /clear を打たず、1 で戻り、家老へ inbox 1 通・ログ 1 行(全ての mode)" {
    local mode
    for mode in observe enforce; do
        set_dv "$mode"
        run_j reset "j2_$mode" "" "FB_INIT=$(init_file 'inbox1')"
        j_expect_refused "j2_$mode" reset
    done
}

@test "T-DV-J3: send_cli_command(/clear・/model)も同じ — C-c で消えぬ inbox1 の残りに /clear・/model を打たず(C-c のほかのキー 0)、1 で戻り(呼び手は clear_sent を立てぬ)、家老へ inbox 1 通・ログ 1 行。off・observe・enforce の全てで。11-01 足軽5 の型" {
    local mode cmd n=0
    for mode in off observe enforce; do
        if [ "$mode" = off ]; then settings_fresh; else set_dv "$mode"; fi
        for cmd in "/clear" "/model sonnet"; do
            n=$((n + 1))
            run_j cli "j3_$n" "$cmd" "FB_INIT=$(init_file 'inbox1')"
            echo "=== mode=$mode cmd=$cmd ==="
            j_expect_refused "j3_$n" cli
        done
    done
}

@test "T-DV-J4: Enter の直前に打った文と入力の行が一字違えば Enter を送らず 1 で戻る — 最初の 1 字が落ちて『clear』になる形(FB_MANGLE=dropfirst)で、send_context_reset・send_cli_command の両方。off・enforce の全てで Enter 0 回・受理 0 文・ログ 1 行" {
    local mode kind
    for mode in off enforce; do
        if [ "$mode" = off ]; then settings_fresh; else set_dv enforce; fi
        for kind in reset cli; do
            run_j "$kind" "j4_${mode}_$kind" "/clear" "FB_INIT=" "FB_MANGLE=dropfirst"
            echo "=== mode=$mode kind=$kind ==="
            j_expect_mismatch "j4_${mode}_$kind"
            # 打った文字列は 1 回だけ(崩れた行へ重ねて打たぬ)
            [ "$(grep -c -P '^KEY\t0\t(-l )?text\(' "$WORK/out/j4_${mode}_$kind.keys")" -le 1 ]
        done
    done
}

@test "T-DV-J5: 対照 — 空の行・薄字の提案文だけの行は今どおり /clear が通り(受理の最初の文が /clear・0 で戻る・見送りの記録も家老への知らせも無い)、他人の字(zz-test)にはキーを一つも送らず 1 で戻る(send_context_reset・send_cli_command の両方)" {
    settings_fresh
    local kind
    for kind in reset cli; do
        run_j "$kind" "j5_${kind}_empty" "/clear" "FB_INIT="
        j_expect_passed "j5_${kind}_empty" "/clear"
        run_j "$kind" "j5_${kind}_dim" "/clear" "FB_INIT=" "FB_PLACEHOLDER=Try \"refactor inbox_watcher.sh\""
        j_expect_passed "j5_${kind}_dim" "/clear"
        run_j "$kind" "j5_${kind}_foreign" "/clear" "FB_INIT=$(init_file 'zz-test')"
        j_show "j5_${kind}_foreign"
        [ ! -s "$WORK/out/j5_${kind}_foreign.keys" ]
        [ ! -s "$WORK/out/j5_${kind}_foreign.recv" ]
        [ "$(j_rc "j5_${kind}_foreign")" = "1" ]
        grep -q 'KEY-WITHHELD' "$WORK/out/j5_${kind}_foreign.log"
    done
}

@test "T-DV-J6: 止まりの後は入力の行が空になるまで全ての口のキーを見送る — enforce・observe で retry_failed の後(状態に dv_imm)・task_assigned の未読・入力の行に inbox1 のまま 1 周期(process_unread)回してもキー 0・KEY-WITHHELD reason=dv_notified。行を空にすれば次の周期から打つ。off では止めぬ(状態に印が残っていても)" {
    local mode
    for mode in observe enforce; do
        set_dv "$mode"
        write_inbox_n 1
        rm -f "$WORK"/logs/watcher_busy/*.state
        install_watcher "$NEW_WATCHER"
        start_box "FB_INIT=$(init_file 'inbox1')"
        # 止まりを知らせた印(dv_imm)を、retry_failed の記帳でそのまま作る(T5 の 18:29:16 と同じ)
        run_snippet '_dv_load || true; WK_PORT=startup-prompt; _dv_report retry_failed "inbox1" 3 >/dev/null 2>&1 || true; echo MARK_DONE'
        [[ "$output" == *"MARK_DONE"* ]]
        grep -q '^dv_imm=' "$WORK/logs/watcher_busy/ashigaru9.state"
        # 1 周期: 印が立っている間、context-reset も合図も(全ての口が)キーを送らぬ
        run_cycle "j6_${mode}_held"
        echo "=== mode=$mode (held) ==="; cat "$WORK/out/j6_${mode}_held.keys"; grep -E 'KEY-|CONTEXT-RESET|CMD-' "$WORK/out/j6_${mode}_held.log" || true
        [ ! -s "$WORK/out/j6_${mode}_held.keys" ]
        [ ! -s "$WORK/out/j6_${mode}_held.recv" ]
        grep -q 'KEY-WITHHELD.*reason=dv_notified' "$WORK/out/j6_${mode}_held.log"
        # 行を空にする(家老の S-53 のあと・足軽が自ら打ち残しを送った後と同じ)→ 次の周期から打つ(最大 2 周期)
        iso_tmux send-keys -t bgt:0.0 C-u
        command sleep 0.5
        local c
        for c in 1 2; do
            run_cycle "j6_${mode}_released_$c"
            if [ -s "$WORK/out/j6_${mode}_released_$c.keys" ]; then break; fi
        done
        echo "=== mode=$mode (released after $c cycle) ==="; cat "$WORK/out/j6_${mode}_released_$c.keys"
        [ -s "$WORK/out/j6_${mode}_released_$c.keys" ]
        if grep -q 'reason=dv_notified' "$WORK/out/j6_${mode}_released_$c.log"; then false; fi
        stop_pane
    done
    # off: 状態(enforce の間に作った印)が残っていても止めぬ。入力の行が空なら /clear が通り、reason=dv_notified の見送りは出ぬ
    set_dv enforce
    write_inbox_n 1
    rm -f "$WORK"/logs/watcher_busy/*.state
    install_watcher "$NEW_WATCHER"
    start_box "FB_INIT="
    run_snippet '_dv_load || true; WK_PORT=startup-prompt; _dv_report retry_failed "inbox1" 3 >/dev/null 2>&1 || true; echo MARK_DONE'
    [[ "$output" == *"MARK_DONE"* ]]
    grep -q '^dv_imm=' "$WORK/logs/watcher_busy/ashigaru9.state"
    settings_fresh
    run_cycle j6_off_empty
    echo "=== off / 印あり・入力の行は空 ==="; cat "$WORK/out/j6_off_empty.keys"; grep -E 'KEY-|CONTEXT-RESET' "$WORK/out/j6_off_empty.log" || true
    [ -s "$WORK/out/j6_off_empty.keys" ]
    grep -qx '/clear' "$WORK/out/j6_off_empty.recv"
    if grep -q 'reason=dv_notified' "$WORK/out/j6_off_empty.log"; then false; fi
    stop_pane
    # off・入力の行に inbox1: 見送りの理由は①(残り)であって dv_notified ではない
    write_inbox_n 1
    start_box "FB_INIT=$(init_file 'inbox1')"
    run_cycle j6_off_inbox1
    echo "=== off / 印あり・inbox1 ==="; cat "$WORK/out/j6_off_inbox1.keys"; grep -E 'KEY-|CONTEXT-RESET|CMD-' "$WORK/out/j6_off_inbox1.log" || true
    if grep -q 'reason=dv_notified' "$WORK/out/j6_off_inbox1.log"; then false; fi
    if grep -qx '/clear' "$WORK/out/j6_off_inbox1.recv"; then false; fi
    if grep -q 'inbox1/clear' "$WORK/out/j6_off_inbox1.recv"; then false; fi
    # 穴 J-c(QC3): 見送った同じ周期に合図の口も打たぬ — キー 0・受理 0・家老へ見送りの 1 通(T-DV-J10 が全 mode で詳しく見る)
    [ ! -s "$WORK/out/j6_off_inbox1.keys" ]
    [ ! -s "$WORK/out/j6_off_inbox1.recv" ]
    [ "$(j_tag_count j6_off_inbox1 "$J_TAG_HELD")" -eq 1 ]
    [ "$(j_karo_calls j6_off_inbox1)" -eq 1 ]
}

# run_cycle <tag> — process_unread を 1 周期(未読の task_assigned・NEW_CONTEXT_SENT=0)。入力の行は触らず、いま立っている偽の入力欄に対して回す
run_cycle() {
    : > "$KEYLOG"; : > "$WORK/recv.log"; : > "$WORK/notify.out"; : > "$WORK/inbox_calls.log"; : > "$WORK/tmuxcmds.log"
    run_snippet 'export ASW_PHASE=1; touch "$IDLE_FLAG_DIR/shogun_idle_${AGENT_ID}"
        NEW_CONTEXT_SENT=0; STARTUP_PROMPT_SENT=0; LAST_CLEAR_TS=0; LAST_NUDGE_TS=0; LAST_NUDGE_COUNT=""; LAST_ASSIGNMENT_TS=0; FIRST_UNREAD_SEEN=0
        process_unread timeout || true
        echo CYCLE_DONE' WK_STARTUP_WAIT_TRIES=1
    [[ "$output" == *"CYCLE_DONE"* ]]
    command sleep 0.5
    cp "$KEYLOG" "$WORK/out/$1.keys"; cp "$WORK/recv.log" "$WORK/out/$1.recv"; cp "$WORK/snippet.log" "$WORK/out/$1.log"
    cp "$WORK/notify.out" "$WORK/out/$1.notify"; cp "$WORK/inbox_calls.log" "$WORK/out/$1.inbox"
}

@test "T-DV-J7: 関門が入力の行の inboxN を待機と読んで通した時は [KEY-GATE] … prompt=inboxN の 1 行を残す(off・enforce とも・キーは増やさぬ)。空の行・他人の字では出さず、薄字の提案文は従来の placeholder=dim の行のまま" {
    local mode
    for mode in off enforce; do
        if [ "$mode" = off ]; then settings_fresh; else set_dv enforce; fi
        install_watcher "$NEW_WATCHER"
        local init want
        for init in "inbox1" "inbox12"; do
            start_box "FB_INIT=$(init_file "$init")"
            : > "$KEYLOG"
            run_snippet 'wk_gate test-port && echo "GATE_RC=0" || echo "GATE_RC=$?"; echo GATE_DONE'
            echo "=== mode=$mode init=$init ==="; grep -E 'KEY-GATE|GATE_RC' "$WORK/snippet.log" || true
            grep -q 'GATE_RC=0' "$WORK/snippet.log"
            [ "$(grep -c '\[KEY-GATE\].*prompt='"$init"'\( \|$\)' "$WORK/snippet.log" || true)" -eq 1 ]
            [ "$(grep -c '\[KEY-GATE\]' "$WORK/snippet.log" || true)" -eq 1 ]
            [ "$(keys_total)" -eq 0 ]
            stop_pane
        done
        # 空の行: 通るが記さぬ
        start_box "FB_INIT="
        run_snippet 'wk_gate test-port && echo "GATE_RC=0" || echo "GATE_RC=$?"; echo GATE_DONE'
        grep -q 'GATE_RC=0' "$WORK/snippet.log"
        if grep -q 'KEY-GATE' "$WORK/snippet.log"; then false; fi
        stop_pane
        # 他人の字: 通さぬ(見送り)。KEY-GATE は出さぬ
        start_box "FB_INIT=$(init_file 'zz-test')"
        run_snippet 'wk_gate test-port && echo "GATE_RC=0" || echo "GATE_RC=$?"; echo GATE_DONE'
        grep -q 'GATE_RC=1' "$WORK/snippet.log"
        if grep -q 'KEY-GATE' "$WORK/snippet.log"; then false; fi
        stop_pane
        # 薄字の提案文: 従来の placeholder=dim の 1 行(prompt=inboxN の行は出ぬ)
        start_box "FB_INIT=" "FB_PLACEHOLDER=Try \"refactor inbox_watcher.sh\""
        run_snippet 'wk_gate test-port && echo "GATE_RC=0" || echo "GATE_RC=$?"; echo GATE_DONE'
        grep -q 'GATE_RC=0' "$WORK/snippet.log"
        [ "$(grep -c '\[KEY-GATE\].*placeholder=dim' "$WORK/snippet.log" || true)" -eq 1 ]
        if grep -q 'prompt=inbox' "$WORK/snippet.log"; then false; fi
        stop_pane
    done
}

@test "T-DV-J8: 見張り役は起動の時に commit をログに 1 行出す — git の HEAD の短い hash と、scripts/inbox_watcher.sh に未 commit の差分があるか(dirty=0/1)。差分が無ければ dirty=0、見張り役を書き換えれば dirty=1" {
    install_watcher "$NEW_WATCHER"
    git -C "$WORK" init -q
    git -C "$WORK" add scripts/inbox_watcher.sh
    git -C "$WORK" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m "chore: seed" -- scripts/inbox_watcher.sh
    local short
    short="$(git -C "$WORK" rev-parse --short HEAD)"
    local variant
    for variant in clean dirty; do
        if [ "$variant" = dirty ]; then printf '\n# uncommitted change\n' >> "$WORK/scripts/inbox_watcher.sh"; fi
        # 本物の見張り役を使い捨ての木で数秒だけ起こす(起動の行だけ見る。30 秒の待ちには入らぬ)。tmux へは触れぬ
        run env PATH="$WORK/bin:$PATH" KG_WORK="$WORK" IDLE_FLAG_DIR="$WORK/flags" TMUX_TMPDIR="$WORK/tmux" \
            BUSYGUARD_STATE_DIR="$WORK/logs/watcher_busy" METRICS_FILE="$WORK/queue/metrics/ashigaru9_selfwatch.yaml" \
            timeout 4 bash "$WORK/scripts/inbox_watcher.sh" ashigaru9 bgt:0.0 claude
        echo "=== $variant ==="; echo "$output" | head -12
        [ "$(echo "$output" | grep -c "\[$J_TAG_COMMIT\]")" -eq 1 ]
        echo "$output" | grep "\[$J_TAG_COMMIT\]" | grep -q -F "$short"
        if [ "$variant" = clean ]; then
            echo "$output" | grep "\[$J_TAG_COMMIT\]" | grep -q 'dirty=0'
        else
            echo "$output" | grep "\[$J_TAG_COMMIT\]" | grep -q 'dirty=1'
        fi
    done
}

@test "T-DV-J9: send_context_reset も打った後に /clear が届いたかを確かめる道(cli-command:/clear)に乗る — enforce の空の行なら DELIVERY-OK、Enter が落ちた残りは C-u で消すだけで inboxN を打たず 1 で戻り clear_undelivered(家老へ 1 通・殿へ出さぬ)、observe は記録だけでキーを足さず 1 で戻る。off は DELIVERY の行が出ず今どおり /clear が通る" {
    # enforce・通る
    set_dv enforce
    run_j reset j9_ok "" "FB_INIT="
    j_show j9_ok
    grep -qx '/clear' "$WORK/out/j9_ok.recv"
    [ "$(j_rc j9_ok)" = "0" ]
    grep -q '\[DELIVERY-OK\].*port=cli-command:/clear' "$WORK/out/j9_ok.log"
    # enforce・Enter が落ちて /clear が残る
    run_j reset j9_resid "" "FB_DROP_ENTER=1"
    j_show j9_resid
    [ ! -s "$WORK/out/j9_resid.recv" ]
    [ "$(grep -c -P '^KEY\t0\t(-l )?text\(' "$WORK/out/j9_resid.keys")" -eq 1 ]   # 打った文字列は /clear の 1 回だけ(inboxN を打たぬ)
    [ "$(keys_enter_of j9_resid)" -eq 1 ]
    [ "$(grep -c -P '^KEY\t0\tC-u$' "$WORK/out/j9_resid.keys")" -ge 1 ]
    [ "$(j_rc j9_resid)" = "1" ]
    grep -q 'DELIVERY-STUCK.*port=cli-command:/clear' "$WORK/out/j9_resid.log"
    recover_line "$WORK/out/j9_resid.log" | grep -q 'result=clear_undelivered'
    [ "$(j_karo_calls j9_resid)" -eq 1 ]
    [ ! -s "$WORK/out/j9_resid.notify" ]
    # observe・Enter が落ちて /clear が残る: 記録だけ(C-u なし)・1 で戻る
    set_dv observe
    run_j reset j9_obs "" "FB_DROP_ENTER=1"
    j_show j9_obs
    grep -q 'DELIVERY-STUCK.*port=cli-command:/clear' "$WORK/out/j9_obs.log"
    [ "$(grep -c -P '^KEY\t0\tC-u$' "$WORK/out/j9_obs.keys")" -eq 0 ]
    [ "$(grep -c -P '^KEY\t0\t(-l )?text\(' "$WORK/out/j9_obs.keys")" -eq 1 ]
    [ "$(j_rc j9_obs)" = "1" ]
    # off: 確かめに入らず(DELIVERY の行なし)、今どおり /clear が通る
    settings_fresh
    run_j reset j9_off "" "FB_INIT="
    j_show j9_off
    grep -qx '/clear' "$WORK/out/j9_off.recv"
    [ "$(j_rc j9_off)" = "0" ]
    if grep -q -E 'DELIVERY-(STUCK|RECOVER|OK)' "$WORK/out/j9_off.log"; then false; fi
}

@test "T-DV-J10: 穴 J-c — task_assigned の未読・入力の行に inbox1 のまま 1 周期(process_unread)回すと、context-reset が /clear を見送った同じ周期に合図の口も打たず(C-u→inbox1→Enter を送らず)、キー 0・受理 0・合図(Wake-up)の記録なし・家老へ見送りの 1 通。off・observe・enforce の全てで" {
    local mode
    for mode in off observe enforce; do
        if [ "$mode" = off ]; then settings_fresh; else set_dv "$mode"; fi
        write_inbox_n 1
        rm -f "$WORK"/logs/watcher_busy/*.state
        install_watcher "$NEW_WATCHER"
        start_box "FB_INIT=$(init_file 'inbox1')"
        run_cycle "j10_$mode"
        echo "=== mode=$mode ==="; j_show "j10_$mode"
        # 見送り(①)は 1 回だけ記され、家老へ 1 通(足軽名つき)
        [ "$(j_tag_count "j10_$mode" "$J_TAG_RESIDUE")" -eq 1 ]
        [ "$(j_karo_calls "j10_$mode")" -eq 1 ]
        [ "$(j_tag_count "j10_$mode" "$J_TAG_HELD")" -eq 1 ]   # 見送った周期は『戻った』と 1 行で言う
        grep -P '^karo\t' "$WORK/out/j10_$mode.inbox" | grep -q 'ashigaru9'
        # 見送った周期は合図へ進まず戻る: キーは一つも送らず(C-u も inbox1 も Enter も)、足軽へ受理された文も無い
        [ ! -s "$WORK/out/j10_$mode.keys" ]
        [ ! -s "$WORK/out/j10_$mode.recv" ]
        if grep -q -E 'Sending nudge|Wake-up sent' "$WORK/out/j10_$mode.log"; then false; fi
        # 入力の行の残りはそのまま(消しも書き足しもせぬ)
        iso_tmux capture-pane -p -t bgt:0.0 | grep -q 'inbox1'
        stop_pane
    done
}

# ═══════════════════════════════════════════════════════════════
# W. 止まりの記録(dv_*)の戻し(cmd_317 W3)
#   2026-11-30 足軽6: 昨日 20:39 の cmd_309 の試験の dv_retry・dv_imm・dv_stuck が、off の間も状態ファイルに残り、
#   今朝 enforce にしても _dv_tick が『この止まりは送り直し済み・知らせ済み』と読んで何もせず抜けた。
#   off・対象外の間・mode が変わった時に戻し、同じ止まりの中では送り直しが 1 回きりのままであることを示す。
# ═══════════════════════════════════════════════════════════════

# seed_stale_dv [dv_cfg の値] — 古い試験の止まりの記録(送り直し済み・知らせ済み)を足軽9の状態ファイルへ書く
seed_stale_dv() {
    mkdir -p "$WORK/logs/watcher_busy"
    local old=$((NBASE - 50000))
    {
        echo "dv_stuck=$old"; echo "dv_retry=$((old + 8))"; echo "dv_imm=$((old + 11))"
        echo "dv_since=$((NBASE - 3600))"; echo "dv_sig=1383982591"
        if [ -n "${1:-}" ]; then echo "dv_cfg=$1"; fi
    } > "$WORK/logs/watcher_busy/ashigaru9.state"
}
dv_state_keys() { grep -c '^dv_' "$WORK/logs/watcher_busy/ashigaru9.state" || true; }
reset_lines() { grep -c 'DELIVERY-RESET' "$WORK/snippet.log" || true; }

@test "T-DV-W1: 古い dv_retry・dv_imm が残る状態で off→enforce にすると、off の間に dv_* が戻り、enforce の次の止まりで送り直しが 1 回走る(cmd_318 の足軽6 の型)" {
    write_inbox_n 1
    settings_fresh   # off
    install_watcher "$NEW_WATCHER"
    seed_stale_dv
    start_box "FB_INIT=$(init_file 'inbox1')"
    # off の間: キーは一つも送らず、止まりの記録が戻り、戻した行は 1 回だけ
    tick_run 1 "0 70 140" "DV_TEST_NONE=1"
    echo "--- off ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true; cat "$WORK/logs/watcher_busy/ashigaru9.state"
    [ "$(dv_state_keys)" -eq 0 ]
    [ "$(reset_lines)" -eq 1 ]
    grep -q 'DELIVERY-RESET.*reason=inactive' "$WORK/snippet.log"
    [ "$(keys_total)" -eq 0 ]
    [ ! -s "$WORK/recv.log" ]
    # enforce にする(見張り役の起こし直しなし=同じ状態ファイル): 次の止まりで送り直しが 1 回(C-u→inbox1→Enter)
    set_dv enforce
    tick_run 1 "200 270 340"
    echo "--- enforce ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true; cat "$WORK/logs/watcher_busy/ashigaru9.state"
    grep -q 'DELIVERY-STUCK.*port=tick.*stage=lingering' "$WORK/snippet.log"
    [ "$(cat "$WORK/recv.log")" = "inbox1" ]
    [ "$(keys_enter)" -eq 1 ]
    recover_line "$WORK/snippet.log" | grep -q 'result=ok'
    stop_pane
}

@test "T-DV-W2: 対照 — 戻しが無ければ(今の版 = 戻しの前の版)同じ状態で enforce の送り直しは走らぬ。この試験が W1 の穴の再現になっていることを示す" {
    # 戻しの入る前の版(HEAD の _dv_tick)から、戻しの 2 か所を除いた写しを作る
    local mut="$BATS_TEST_TMPDIR/inbox_watcher.nowipe.sh"
    python3 - "$NEW_WATCHER" "$mut" <<'PY'
import sys
s = open(sys.argv[1], encoding='utf-8').read()
a = "if ! _dv_active; then _dv_inactive_reset; return 0; fi"
b = "    if [ \"$BG_DV_CFG\" != \"$cfg\" ]; then"
assert s.count(a) == 1 and s.count(b) == 1
s = s.replace(a, "_dv_active || return 0")
s = s.replace(b, "    if false; then")
open(sys.argv[2], 'w', encoding='utf-8').write(s)
PY
    write_inbox_n 1
    settings_fresh
    install_watcher "$mut"
    seed_stale_dv
    start_box "FB_INIT=$(init_file 'inbox1')"
    tick_run 1 "0 70 140"
    [ "$(dv_state_keys)" -ge 3 ]
    set_dv enforce
    tick_run 1 "200 270 340"
    echo "--- enforce(戻し無し) ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true
    [ "$(keys_total)" -eq 0 ]
    [ ! -s "$WORK/recv.log" ]
    stop_pane
}

@test "T-DV-W3: 対象外の足軽(agents に居ない)でも戻る — 他の足軽だけが対象の enforce で、足軽9 の古い dv_* が戻り、キーは送らぬ。対象に加えれば送り直しが 1 回走る" {
    write_inbox_n 1
    set_dv enforce "agents: [ashigaru3]"
    install_watcher "$NEW_WATCHER"
    seed_stale_dv 2
    start_box "FB_INIT=$(init_file 'inbox1')"
    tick_run 1 "0 70 140"
    echo "--- 対象外 ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true
    [ "$(dv_state_keys)" -eq 0 ]
    [ "$(reset_lines)" -eq 1 ]
    [ "$(keys_total)" -eq 0 ]
    set_dv enforce "agents: [ashigaru3, ashigaru9]"
    tick_run 1 "200 270 340"
    grep -q 'DELIVERY-STUCK.*port=tick.*stage=lingering' "$WORK/snippet.log"
    [ "$(cat "$WORK/recv.log")" = "inbox1" ]
    recover_line "$WORK/snippet.log" | grep -q 'result=ok'
    stop_pane
}

@test "T-DV-W4: mode の入れ替わり(observe→enforce)・記録の設定が不明(古い版の記録)でも前の止まりの記録を戻し、enforce の送り直しが 1 回走る。設定が同じなら戻さぬ(dv_cfg が mode を示す)" {
    write_inbox_n 1
    install_watcher "$NEW_WATCHER"
    local seed
    for seed in 1 ""; do   # 1=observe の時の記録・空=設定の目印が無い記録
        set_dv enforce
        : > "$WORK/recv.log"; : > "$KEYLOG"
        seed_stale_dv "$seed"
        start_box "FB_INIT=$(init_file 'inbox1')"
        tick_run 1 "0 70 140"
        echo "--- seed=[$seed] ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true; cat "$WORK/logs/watcher_busy/ashigaru9.state"
        grep -q 'DELIVERY-RESET.*reason=mode_changed' "$WORK/snippet.log"
        [ "$(reset_lines)" -eq 1 ]
        grep -q '^dv_cfg=2$' "$WORK/logs/watcher_busy/ashigaru9.state"
        [ "$(cat "$WORK/recv.log")" = "inbox1" ]
        stop_pane
    done
    # 設定が同じ(enforce・dv_cfg=2)の記録は戻さぬ: 送り直し済みの止まりに、もう 1 回送らぬ
    set_dv enforce
    : > "$WORK/recv.log"; : > "$KEYLOG"
    seed_stale_dv 2
    start_box "FB_INIT=$(init_file 'inbox1')"
    tick_run 1 "0 70 140"
    [ "$(reset_lines)" -eq 0 ]
    [ "$(keys_total)" -eq 0 ]
    [ ! -s "$WORK/recv.log" ]
    stop_pane
}

@test "T-DV-W5: 同じ止まりの中では送り直しは 1 回きりのまま — 送り直しが失敗した(Enter を落とす試験の鍵)止まりが 10 分続いても、送り直しの記帳は 1 回・C-u も 1 回分・戻しの行は出ず(dv_cfg が安定)、dv_retry は残る" {
    write_inbox_n 1
    set_dv enforce
    install_watcher "$NEW_WATCHER"
    rm -f "$WORK"/logs/watcher_busy/*.state
    start_box "FB_INIT=$(init_file 'inbox1')" "FB_DROP_ENTER=1"
    tick_run 1 "0 70 140" DV_TEST_DROP_RETRY_ENTER=1
    local cu1
    cu1=$(keys_cu)
    echo "--- 1 回目 ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true
    [ "$(grep -c '\[DELIVERY-RECOVER\].*result=' "$WORK/snippet.log")" -eq 1 ]
    grep -q '^dv_retry=' "$WORK/logs/watcher_busy/ashigaru9.state"
    tick_run 1 "200 300 400 500 600 700" DV_TEST_DROP_RETRY_ENTER=1
    echo "--- 続き ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true
    [ "$(grep -c '\[DELIVERY-RECOVER\]' "$WORK/snippet.log")" -eq 0 ]
    [ "$(reset_lines)" -eq 0 ]
    [ "$(keys_cu)" -eq "$cu1" ]
    grep -q '^dv_retry=' "$WORK/logs/watcher_busy/ashigaru9.state"
    grep -q '^dv_cfg=2$' "$WORK/logs/watcher_busy/ashigaru9.state"
    stop_pane
}

@test "T-DV-W7: 【K317-7】enforce のまま settings の試験の鍵だけを戻す(drop_retry_enter 1→0)と、試験の鍵の下で付いた dv_* が戻り、鍵なしの enforce の送り直しが走る。鍵が同じ間は戻さぬ(目印に試験の 3 桁が入る)" {
    write_inbox_n 1
    install_watcher "$NEW_WATCHER"
    rm -f "$WORK"/logs/watcher_busy/*.state
    # (a) 試験の鍵 drop_retry_enter: true の下で送り直しが失敗した止まり(dv_retry が付く)。目印は 2 + 010
    set_dv enforce "test:" "  drop_retry_enter: true"
    start_box "FB_INIT=$(init_file 'inbox1')" "FB_DROP_ENTER=1"
    tick_run 1 "0 70 140"
    echo "--- (a) ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true; cat "$WORK/logs/watcher_busy/ashigaru9.state"
    grep -q '^dv_retry=' "$WORK/logs/watcher_busy/ashigaru9.state"
    grep -q '^dv_cfg=2010$' "$WORK/logs/watcher_busy/ashigaru9.state"
    stop_pane
    # (b) 鍵が同じ間は戻さぬ(もう 1 回送らぬ・戻しの行も出ぬ)
    : > "$WORK/recv.log"; : > "$KEYLOG"
    start_box "FB_INIT=$(init_file 'inbox1')" "FB_DROP_ENTER=1"
    tick_run 1 "200 300 400"
    [ "$(reset_lines)" -eq 0 ]
    [ "$(keys_total)" -eq 0 ]
    grep -q '^dv_retry=' "$WORK/logs/watcher_busy/ashigaru9.state"
    stop_pane
    # (c) enforce のまま鍵だけ 1→0(settings の試験の節を外す): 目印が 2010→2 に変わり、dv_* が戻って、鍵なしの送り直しが 1 回走る
    set_dv enforce
    : > "$WORK/recv.log"; : > "$KEYLOG"
    start_box "FB_INIT=$(init_file 'inbox1')"
    tick_run 1 "500 570 640"
    echo "--- (c) ---"; grep -E 'DELIVERY' "$WORK/snippet.log" || true; cat "$WORK/logs/watcher_busy/ashigaru9.state"
    grep -q 'DELIVERY-RESET.*reason=mode_changed' "$WORK/snippet.log"
    [ "$(reset_lines)" -eq 1 ]
    grep -q '^dv_cfg=2$' "$WORK/logs/watcher_busy/ashigaru9.state"
    [ "$(cat "$WORK/recv.log")" = "inbox1" ]
    stop_pane
}

@test "T-DV-W6: 戻す物が無ければ何もせぬ — off で dv_* が無い状態は dv の鍵を足さず、戻しの行も出ぬ" {
    settings_fresh
    install_watcher "$NEW_WATCHER"
    mkdir -p "$WORK/logs/watcher_busy"
    printf 'busy_since=0\nlast_seen=1799999000\n' > "$WORK/logs/watcher_busy/ashigaru9.state"
    local before after
    before=$(cksum < "$WORK/logs/watcher_busy/ashigaru9.state")
    mkscreen working_empty "⏺ Bash(sleep 100)\n\n✻ Cogitating… (12s · esc to interrupt)\n\n$RULE\n❯ \n$RULE\n  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt\n"
    start_static "$WORK/screens/working_empty.txt"
    tick_run 0 "0 70 140"
    after=$(cksum < "$WORK/logs/watcher_busy/ashigaru9.state")
    echo "before=$before after=$after"
    [ "$(reset_lines)" -eq 0 ]
    [ "$(dv_state_keys)" -eq 0 ]
    stop_pane
}
