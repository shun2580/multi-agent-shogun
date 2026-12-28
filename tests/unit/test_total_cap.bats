#!/usr/bin/env bats
# cmd_541: the cap on the used space. Everything runs in a fake root; the used space is faked by TOTAL_CAP_USED_GB.
# No command under judgement is ever run: the hook only reads its text. inbox_write.sh is a fake that records.

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # B (the used space after the clean-up) is written in one place, the tool
  B="$(sed -n 's/^BASE_GB = \([0-9][0-9]*\).*/\1/p' "$REPO/scripts/total_cap.py")"
  [ -n "$B" ]
  R="$BATS_TEST_TMPDIR/root"
  mkdir -p "$R/scripts" "$R/lib" "$R/config" "$R/.work"
  cp "$REPO/scripts/total_cap.py" "$REPO/scripts/pretooluse_total_cap.sh" "$R/scripts/"
  cp "$REPO/lib/worktree_path_lex.py" "$R/lib/"
  cat >"$R/scripts/inbox_write.sh" <<EOF
#!/usr/bin/env bash
[ -e "$R/inbox_fail" ] && exit 1
printf '%s|%s|%s|%s\n' "\$1" "\$2" "\$3" "\$4" >>"$R/inbox"
EOF
  cat >"$R/scripts/ntfy.sh" <<EOF
#!/usr/bin/env bash
[ -e "$R/ntfy_fail" ] && exit 1
printf '%s\n' "\$1" >>"$R/ntfy"
EOF
  export TOTAL_CAP_VHDX="$R/vhdx"
  export TOTAL_CAP_ROOT="$R" TOTAL_CAP_SEAT=ashigaru3 TOTAL_CAP_USED_GB=50
  flag on
}

flag() { printf 'features:\n  total_cap: %s\n  total_cap_warn_gb: 88\n  total_cap_stop_gb: 118\n' "$1" >"$R/config/settings.yaml"; }

hook() { # command -> runs the real wrapper with a PreToolUse payload
  python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1" |
    bash "$R/scripts/pretooluse_total_cap.sh"
}

cap() { python3 "$R/scripts/total_cap.py" "$@"; }

sent() { if [ -f "$R/inbox" ]; then wc -l <"$R/inbox" | tr -d ' '; else echo 0; fi; }

denied() { run hook "$1"; [ "$status" -eq 2 ] || { echo "not denied: $1 -> $status $output"; return 1; }; }
passed() { run hook "$1"; [ "$status" -eq 0 ] || { echo "not passed: $1 -> $status $output"; return 1; }; }

@test "flag off, missing or unknown: passes and tells nobody" {
  export TOTAL_CAP_USED_GB=500
  flag off; passed 'git clone a b'
  flag ON_please; passed 'git clone a b'
  printf 'features:\n  other: on\n' >"$R/config/settings.yaml"; passed 'git clone a b'
  cap check
  [ "$(sent)" = 0 ]
}

@test "below the warn line: passes, no message" {
  passed 'git clone a b'
  [ "$(sent)" = 0 ]
}

@test "over the warn line: passes, the coordinator is told once" {
  export TOTAL_CAP_USED_GB=90
  passed 'git clone a b'
  passed 'git clone a c'
  cap check
  [ "$(sent)" = 1 ]
  grep -q '^karo|総量の知らせ: 中の使用が 90GB(知らせる線 88GB' "$R/inbox"
}

@test "over the stop line: every way of making a copy is refused" {
  export TOTAL_CAP_USED_GB=120
  denied 'git clone https://example.invalid/x y'
  denied 'git -C /x -c a=b clone . y'
  denied 'cd /x && git worktree add ../w'
  denied 'git archive HEAD | tar -x -C d'
  denied 'gh repo clone o/r'
  denied 'cp -r a b'
  denied 'cp -a a b'
  denied 'cp -pR a b'
  denied 'rsync -a a/ b/'
  denied 'bash scripts/factory/local-scan peak-sim'
  denied 'scripts/factory/local-scan peak-sim'
  denied 'bash scripts/factory/worktree.sh create p 1 x'
  denied "bash -c 'git clone a b'"
  denied 'x=$(git clone a b)'
  denied 'FOO=1 timeout 60 nice -n 19 git clone a b'
  denied 'env A=1 flock -w 3 l git clone a b'
  denied 'echo a b | xargs -n 2 git clone'
  denied 'for i in 1 2; do git clone a b$i; done'
  denied $'echo start\ngit clone a b'
}

@test "over the stop line: calls that make no copy pass" {
  export TOTAL_CAP_USED_GB=120
  passed 'git status'
  passed 'git worktree list'
  passed 'git worktree remove x'
  passed 'cp a b'
  passed 'cp --preserve=all a b'
  passed 'echo "git clone a b"'
  passed 'grep -r "git clone" scripts'
  passed 'bash scripts/factory/worktree.sh remove p 1'
  passed 'ls clone worktree'
  passed $'cat > note.md <<EOF\ngit clone a b\nEOF'
  passed 'python3 scripts/total_cap.py status'
}

@test "karo, shogun and an unreadable seat are never refused" {
  export TOTAL_CAP_USED_GB=120
  for s in karo shogun ""; do
    TOTAL_CAP_SEAT="$s" passed 'git clone a b'
  done
  TOTAL_CAP_SEAT=gunshi denied 'git clone a b'
}

@test "observe: nothing is refused, the message says so, the would-be refusal is logged" {
  flag observe
  export TOTAL_CAP_USED_GB=120
  passed 'git clone a b'
  grep -q 'まだ何も止めていません' "$R/inbox"
  grep -q 'WOULD-DENY seat=ashigaru3 git clone' "$R/logs/total_cap/total_cap.log"
}

@test "a pass from the coordinator lets one copy through, only for that seat" {
  export TOTAL_CAP_USED_GB=120
  cap allow ashigaru3 --reason "main is red"
  TOTAL_CAP_SEAT=ashigaru4 denied 'git clone a b'
  passed 'git status'
  passed 'git clone a b'
  denied 'git clone a c'
}

@test "an expired or broken pass does not let anything through" {
  export TOTAL_CAP_USED_GB=120
  mkdir -p "$R/logs/total_cap"
  echo '{"until": "2000-01-01T00:00:00"}' >"$R/logs/total_cap/pass.ashigaru3"
  denied 'git clone a b'
  echo 'nonsense' >"$R/logs/total_cap/pass.ashigaru3"
  denied 'git clone a b'
  run cap allow ashigaru3 --reason x --minutes 999
  [ "$status" -eq 2 ]
  run cap allow karo --reason x
  [ "$status" -eq 2 ]
}

@test "a worker cannot make its own pass, at any level" {
  denied 'python3 scripts/total_cap.py allow ashigaru3 --reason x'
  denied 'cd /r && python3 -I scripts/total_cap.py allow ashigaru3 --reason x'
  denied 'echo x > logs/total_cap/pass.ashigaru3'
  denied 'cp /x logs/total_cap/pass.ashigaru3'
  TOTAL_CAP_SEAT=karo passed 'python3 scripts/total_cap.py allow ashigaru3 --reason x'
}

@test "the used space cannot be read: passes and tells the coordinator once" {
  export TOTAL_CAP_USED_GB=unreadable
  passed 'git clone a b'
  passed 'git clone a c'
  [ "$(sent)" = 1 ]
  grep -q '量れません' "$R/inbox"
  export TOTAL_CAP_USED_GB=50
  passed 'git clone a d'
  [ "$(sent)" = 1 ]
}

@test "a stale or broken state file does not decide: the value of now does" {
  mkdir -p "$R/logs/total_cap"
  echo '{"level": "stop", "at": "2000-01-01T00:00:00"}' >"$R/logs/total_cap/state"
  passed 'git clone a b'
  echo '{"level": "ok", "at": "2000-01-01T00:00:00"}' >"$R/logs/total_cap/state"
  TOTAL_CAP_USED_GB=120 denied 'git clone a b'
  echo 'garbage' >"$R/logs/total_cap/state"
  TOTAL_CAP_USED_GB=120 denied 'git clone a b'
}

@test "back under the line: the release is told once and copies pass; no flapping at the line" {
  export TOTAL_CAP_USED_GB=120
  cap check; cap check
  [ "$(sent)" = 1 ]
  TOTAL_CAP_USED_GB=117 denied 'git clone a b'
  [ "$(sent)" = 1 ]
  TOTAL_CAP_USED_GB=100 passed 'git clone a b'
  [ "$(sent)" = 2 ]
  grep -q '総量の上限は解けた: 中の使用 100GB' "$R/inbox"
  TOTAL_CAP_USED_GB=87 cap check
  [ "$(sent)" = 2 ]
  TOTAL_CAP_USED_GB=50 cap check
  [ "$(sent)" = 3 ]
}

@test "a message that cannot be sent is sent at the next check" {
  export TOTAL_CAP_USED_GB=120
  touch "$R/inbox_fail"
  denied 'git clone a b'
  [ "$(sent)" = 0 ]
  mv "$R/inbox_fail" "$R/inbox_ok"
  cap check
  [ "$(sent)" = 1 ]
}

@test "the refusal names the seat's own copies to reuse, not another seat's" {
  export TOTAL_CAP_USED_GB=120
  mkdir -p "$R/.work/cmd900_ashigaru3/repo/.git" "$R/.work/cmd900_ashigaru3/tmp/two/.git" "$R/.work/cmd900_ashigaru4/other/.git"
  run hook 'git clone a b'
  [ "$status" -eq 2 ]
  [[ "$output" == *".work/cmd900_ashigaru3/repo"* ]]
  [[ "$output" == *".work/cmd900_ashigaru3/tmp/two"* ]]
  [[ "$output" != *"ashigaru4"* ]]
}

@test "lines come from the settings; broken values fall back to B+30 and B+60" {
  printf 'features:\n  total_cap: on\n  total_cap_warn_gb: 10\n  total_cap_stop_gb: 20\n' >"$R/config/settings.yaml"
  export TOTAL_CAP_USED_GB=25
  denied 'git clone a b'
  printf 'features:\n  total_cap: on\n  total_cap_warn_gb: 30\n  total_cap_stop_gb: 20\n' >"$R/config/settings.yaml"
  run cap status
  [[ "$output" == *"warn=$((B+30)) stop=$((B+60))"* ]]
  passed 'git clone a b'
}

@test "a command the reader cannot follow, or a broken judge, lets the call pass" {
  export TOTAL_CAP_USED_GB=120
  passed 'git clone "unterminated'
  printf 'raise SystemExit(1)\n' >"$R/scripts/total_cap.py"
  passed 'git clone a b'
}

@test "the real measurement matches df" {
  unset TOTAL_CAP_USED_GB
  run cap status
  [ "$status" -eq 0 ]
  got="${output#*used=}"; got="${got%% *}"
  df_gb="$(df -B1 --output=used "$R" | tail -1 | awk '{printf "%.1f", $1/1073741824}')"
  awk -v a="$got" -v b="$df_gb" 'BEGIN { d = a - b; if (d < 0) d = -d; exit !(d < 2) }'
}

@test "without the test override the seat is read from tmux; no pane means nobody is refused" {
  mkdir -p "$R/fakebin"
  printf '#!/bin/sh\ncat "%s/seat"\n' "$R" >"$R/fakebin/tmux"
  chmod +x "$R/fakebin/tmux"
  unset TOTAL_CAP_SEAT
  export TOTAL_CAP_USED_GB=120 PATH="$R/fakebin:$PATH" TMUX_PANE=%9
  echo ashigaru2 >"$R/seat"; denied 'git clone a b'
  echo karo >"$R/seat"; passed 'git clone a b'
  unset TMUX_PANE
  echo ashigaru2 >"$R/seat"; passed 'git clone a b'
}

@test "without line settings: the lines are B+30 and B+60 of the tool" {
  printf 'features:\n  total_cap: on\n' >"$R/config/settings.yaml"
  export TOTAL_CAP_USED_GB=$((B+29))
  cap check
  [ "$(sent)" = 0 ]
  export TOTAL_CAP_USED_GB=$((B+31))
  cap check
  [ "$(sent)" = 1 ]
  grep -q "知らせる線 $((B+30))GB" "$R/inbox"
  TOTAL_CAP_USED_GB=$((B+59)) passed 'git clone a b'
  TOTAL_CAP_USED_GB=$((B+61)) denied 'git clone a b'
}

told_lord() { if [ -f "$R/ntfy" ]; then wc -l <"$R/ntfy" | tr -d ' '; else echo 0; fi; }
at() { TOTAL_CAP_NOW="2026-12-28T$1" cap check; }

@test "owner: one notice at the warn line, one at the stop line, none while staying or coming down" {
  export TOTAL_CAP_USED_GB=90
  cap check; cap check
  [ "$(told_lord)" = 1 ]
  grep -q '知らせる線の 88GB' "$R/ntfy"
  export TOTAL_CAP_USED_GB=120
  cap check; cap check
  [ "$(told_lord)" = 2 ]
  grep -q '止める線の 118GB' "$R/ntfy"
  export TOTAL_CAP_USED_GB=90
  cap check
  [ "$(told_lord)" = 2 ]
  export TOTAL_CAP_USED_GB=120
  cap check
  [ "$(told_lord)" = 3 ]
}

@test "owner: observe sends nothing and logs the words once; turning on then sends them" {
  flag observe
  export TOTAL_CAP_USED_GB=120
  cap check; cap check
  [ "$(told_lord)" = 0 ]
  [ "$(grep -c '殿へ送る筈だった' "$R/logs/total_cap/total_cap.log")" = 1 ]
  flag on
  cap check
  [ "$(told_lord)" = 1 ]
}

@test "owner: a notice that cannot be sent is sent at the next check, the coordinator is not told twice" {
  export TOTAL_CAP_USED_GB=120
  touch "$R/ntfy_fail"
  cap check
  [ "$(told_lord)" = 0 ]
  [ "$(sent)" = 1 ]
  mv "$R/ntfy_fail" "$R/ntfy_ok"
  cap check; cap check
  [ "$(told_lord)" = 1 ]
  [ "$(sent)" = 1 ]
}

@test "owner: a failing inbox does not stop the notice, and the hook never sends it" {
  export TOTAL_CAP_USED_GB=120
  denied 'git clone a b'
  [ "$(told_lord)" = 0 ]
  touch "$R/inbox_fail"
  export TOTAL_CAP_USED_GB=50
  cap check
  export TOTAL_CAP_USED_GB=120
  cap check
  [ "$(told_lord)" = 1 ]
}

@test "hourly: one line for each hour with the used space and the size of the disk file, - when unreadable" {
  export TOTAL_CAP_USED_GB=56.4
  at 09:00:10; at 09:59:59
  truncate -s 3G "$R/vhdx"
  at 10:00:01
  f="$R/logs/total_cap/hourly.tsv"
  [ "$(wc -l <"$f")" -eq 2 ]
  [ "$(sed -n 1p "$f")" = "$(printf '2026-12-28T09:00:10\t56.4\t-')" ]
  [ "$(sed -n 2p "$f")" = "$(printf '2026-12-28T10:00:01\t56.4\t3.0')" ]
}

@test "hourly: nothing with the flag off; a record that cannot be written stops nothing" {
  flag off
  cap check
  [ ! -e "$R/logs/total_cap/hourly.tsv" ]
  flag on
  mkdir -p "$R/logs/total_cap/hourly.tsv"
  export TOTAL_CAP_USED_GB=120
  run cap check
  [ "$status" -eq 0 ]
  [ "$(sent)" = 1 ]
  [ "$(told_lord)" = 1 ]
}

@test "over the stop line: a syntax check of a script that makes copies passes, running it does not" {
  export TOTAL_CAP_USED_GB=120
  passed 'bash -n scripts/factory/local-scan scripts/done.sh'
  passed 'bash -n -- scripts/factory/local-scan'
  passed 'sh -nc "git clone a b"'
  denied 'bash -e scripts/factory/local-scan peak-sim'
  denied 'bash --norc scripts/factory/local-scan peak-sim'
}
