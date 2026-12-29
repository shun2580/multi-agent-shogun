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
  cp "$REPO/scripts/total_cap.py" "$REPO/scripts/notice_cap.py" "$REPO/scripts/pretooluse_total_cap.sh" "$R/scripts/"
  export NOTICE_CAP_SPARE="$BATS_TEST_TMPDIR/spare"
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

# ── small copies pass: measured only above the stop line ─────────────────────
# s = a source tree of the given size in MiB (sparse files: the size counts, no disk is used)
mk() { mkdir -p "$R/$1"; truncate -s "${2}M" "$R/$1/f"; }
try_() { run hook_in "$R" "$1"; }
hook_in() { # cwd command
  python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2" |
    bash "$R/scripts/pretooluse_total_cap.sh"
}
ok_() { try_ "$1"; [ "$status" -eq 0 ] || { echo "not passed: $1 -> $status $output"; return 1; }; }
no_() { try_ "$1"; [ "$status" -eq 2 ] || { echo "not denied: $1 -> $status $output"; return 1; }; }
repo() { # dir : a repo with two small folders, one commit
  git init -q "$R/$1"
  mkdir -p "$R/$1/a" "$R/$1/b"
  echo a >"$R/$1/a/f"; echo b >"$R/$1/b/g"
  git -C "$R/$1" add -A
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
    git -C "$R/$1" commit -q -m c
}

@test "small: cp and rsync of a small source pass and are logged; the boundary is 100 MiB" {
  export TOTAL_CAP_USED_GB=120
  mk s 1; mk under 99; mk exact 100; mk over 101
  ok_ 'cp -r s d'
  ok_ 'cp -a s/. d/'
  ok_ 'cp -r -t d s'
  ok_ 'rsync -a --exclude node_modules s/ d/'
  ok_ 'cp -r under d'
  no_ 'cp -r exact d'
  no_ 'cp -r over d'
  no_ 'rsync -a over/ d/'
  grep -q 'SMALL seat=ashigaru3 cp -r used=120.0 size=99.0MB' "$R/logs/total_cap/total_cap.log"
  grep -q 'DENY seat=ashigaru3 cp -r used=120.0 why=big' "$R/logs/total_cap/total_cap.log"
}

@test "small: all the copies of one call are added up" {
  export TOTAL_CAP_USED_GB=120
  mk s60 60; mk t30 30
  ok_ 'cp -r s60 d'
  ok_ 'cp -r s60 d && cp -r t30 e'
  no_ 'cp -r s60 d && cp -r s60 e'
  no_ 'cp -r s60 s60 d'
  ok_ 'for x in s60 t30; do cp -r $x d; done'
  no_ 'for i in 1 2; do cp -r s60 d$i; done'
  no_ 'for x in s60 s60; do cp -r "$x/." d; done'
  no_ 'for i in $(seq 1 3); do cp -r t30 d$i; done'
  no_ 'while true; do cp -r t30 d; done'
  no_ 'cp -r t30 d && git clone s60 e'
}

@test "small: a source named by the same call is read, anything else is not measured" {
  export TOTAL_CAP_USED_GB=120
  mk work/s 1
  ok_ 'S=work/s; cp -r "$S" d'
  ok_ 'cd work && cp -r s ../d'
  ok_ 'cp -r work/{s,s} d'
  no_ 'cp -r "$UNKNOWN/s" d'
  no_ 'cp -r "$(pwd)/work/s" d'
  no_ 'cp -r work/* d'
  no_ 'cp -r nothing d'
  no_ 'cd "$UNKNOWN" && cp -r work/s d'
  no_ 'echo work/s | xargs -I{} cp -r {} d'
  no_ 'echo d | xargs cp -r work/s'
  no_ 'env -C work cp -r s d'
  no_ 'cp -rL work/s d'
  no_ 'rsync -aL work/s d'
  no_ 'rsync -a host:/x d'
  no_ 'rsync -a --files-from=list work d'
  no_ 'cp -r work/s'
  no_ 'bash -c '\''cp -r "$S" d'\'''
}

@test "small: /mnt and the secret places are not walked, and neither is a folder that holds one" {
  export TOTAL_CAP_USED_GB=120
  export HOME="$R/home"
  mkdir -p "$HOME/.ssh" "$HOME/.config/x" "$HOME/plain" "$HOME/.claude"
  echo k >"$HOME/.ssh/k"
  ok_ 'cp -r ~/plain d'
  no_ 'cp -r ~/.ssh d'
  no_ 'cp -r ~/.config/x d'
  no_ 'cp -r ~ d'
  ln -s "$HOME/.ssh" "$R/link"
  no_ 'cp -r link/ d'
  no_ 'cp -r /mnt/c/nothing d'
  grep -q 'why=closed' "$R/logs/total_cap/total_cap.log"
}

@test "small: a measurement that does not finish in time refuses" {
  export TOTAL_CAP_USED_GB=120
  mk s 1
  ok_ 'cp -r s d'
  export TOTAL_CAP_MEASURE_SEC=0
  no_ 'cp -r s d'
  grep -q 'why=timeout' "$R/logs/total_cap/total_cap.log"
}

@test "small: git archive of some paths passes, every form of the whole tree is refused" {
  export TOTAL_CAP_USED_GB=120
  repo g
  ok_ 'git -C g archive HEAD a | tar -x -C d'
  ok_ 'cd g && git archive --format=tar HEAD -- a 2>/dev/null'
  ok_ 'cd g/a && git archive HEAD f'
  no_ 'git -C g archive HEAD'
  no_ 'git -C g archive HEAD .'
  no_ 'git -C g archive HEAD a b'
  no_ 'git -C g archive HEAD ":(exclude)a"'
  no_ 'git -C g archive HEAD "*"'
  no_ 'git -C g archive HEAD:a'
  no_ 'git -C g archive "$REV" a'
  no_ 'git -C g archive HEAD nothing'
  no_ 'git -C g archive --remote=x HEAD a'
  no_ 'git -C g archive --add-file=a/f HEAD a'
  no_ 'git --git-dir=g/.git archive HEAD a'
  grep -q 'why=whole' "$R/logs/total_cap/total_cap.log"
}

@test "small: a git archive or a clone in a loop is counted once for each turn" {
  export TOTAL_CAP_USED_GB=120
  repo g
  truncate -s 60M "$R/g/a/mid"
  git -C "$R/g" add -A
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
    git -C "$R/g" commit -q -m mid
  ok_ 'for k in x; do git -C g archive HEAD a | tar -x -C $k; done'
  ok_ 'for k in x y; do git -C g archive HEAD b | tar -x -C $k; done'
  no_ 'for k in x y; do git -C g archive HEAD a | tar -x -C $k; done'
  no_ 'for k in $(cat list); do git -C g archive HEAD b | tar -x -C $k; done'
  no_ 'git init -q g && for k in x y; do git clone -q g $k; done'
  ok_ 'git init -q g && for k in x; do git clone -q g $k; done'
}

@test "small: git archive of a big folder is refused" {
  export TOTAL_CAP_USED_GB=120
  repo g
  truncate -s 101M "$R/g/a/big"
  git -C "$R/g" add -A
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
    git -C "$R/g" commit -q -m big
  no_ 'git -C g archive HEAD a'
  ok_ 'git -C g archive HEAD b'
}

@test "small: a clone passes only for a repo the same call runs git init on, when it can be measured" {
  export TOTAL_CAP_USED_GB=120
  repo g; repo other
  ok_ 'git init -q g && git clone -q g d'
  no_ 'git clone -q g d'
  no_ 'git init -q g && git clone -q other d'
  no_ 'git init -q --bare new.git && git clone -q new.git d'
  no_ 'git init -q g && git clone -q https://example.invalid/x d'
  no_ 'git init -q g && git worktree add ../w'
}

@test "small: working copies stay refused however small they are" {
  export TOTAL_CAP_USED_GB=120
  repo g
  no_ 'git clone g d'
  no_ 'git -C g worktree add ../w'
  no_ 'scripts/factory/local-scan g'
  no_ 'bash scripts/factory/worktree.sh create p 1 x'
  no_ 'gh repo clone o/r'
}

@test "small: observe records the small copy as such and the others as would-deny; nothing is measured below the line" {
  mk s 1; mk over 101
  export TOTAL_CAP_USED_GB=90
  ok_ 'cp -r s d'
  ! grep -q 'SMALL' "$R/logs/total_cap/total_cap.log" || false
  flag observe
  export TOTAL_CAP_USED_GB=120
  ok_ 'cp -r s d'
  ok_ 'cp -r over d'
  grep -q 'SMALL seat=ashigaru3 cp -r' "$R/logs/total_cap/total_cap.log"
  grep -q 'WOULD-DENY seat=ashigaru3 cp -r used=120.0 why=big' "$R/logs/total_cap/total_cap.log"
  [ "$(grep -c 'WOULD-DENY' "$R/logs/total_cap/total_cap.log")" = 1 ]
}

@test "small: a word that the shell would widen is never measured by its letters" {
  export TOTAL_CAP_USED_GB=120
  mk 'x*' 1; mk xbig 101
  ok_ "cp -r 'x*' d"
  no_ 'cp -r x* d'
  mk work/s 1
  no_ 'cat list | xargs cp -r -t d work/s'
  repo g
  echo s >"$R/g/y*"; truncate -s 101M "$R/g/ybig"
  git -C "$R/g" add -A
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
    git -C "$R/g" commit -q -m y
  no_ "git -C g archive HEAD 'y*'"
}

@test "small: the reason of a refused clone without git init is the whole copy" {
  export TOTAL_CAP_USED_GB=120
  no_ 'git clone "$SOMEWHERE" d'
  grep -q 'git clone used=120.0 why=whole' "$R/logs/total_cap/total_cap.log"
}

@test "small: the time limit holds inside one walk and for a source that needs no walk" {
  mk s 1
  run python3 -B -c 'import sys, time; sys.path.insert(0, sys.argv[1]); import total_cap as c
print(c.path_size(sys.argv[2], c.SMALL_BYTES, time.monotonic() - 1)[1])' "$R/scripts" "$R/s"
  [ "$output" = timeout ]
  export TOTAL_CAP_USED_GB=120 TOTAL_CAP_MEASURE_SEC=0
  no_ 'cp -r s/f d'
}

@test "small: a copy of a whole repo by cp or rsync is refused however small" {
  export TOTAL_CAP_USED_GB=120
  repo g; mk plain 1
  mkdir -p "$R/holder/inner"; git init -q "$R/holder/inner/r"
  mkdir -p "$R/tree"; echo 'gitdir: /x' >"$R/tree/.git"
  no_ 'cp -r g d'
  no_ 'cp -a g/. d/'
  no_ 'rsync -a --exclude .git g/ d/'
  no_ 'cp -r g/.git d'
  no_ 'cp -r holder d'
  no_ 'cp -r tree d'
  no_ 'cp -r plain g d'
  ok_ 'cp -r g/a d'
  ok_ 'cp -r plain d'
  grep -q 'cp -r used=120.0 why=whole' "$R/logs/total_cap/total_cap.log"
}

@test "hook: without the judge file every call passes" {
  export TOTAL_CAP_USED_GB=120
  denied 'git clone a b'
  mv "$R/scripts/total_cap.py" "$R/scripts/total_cap.py.gone"
  passed 'git clone a b'
  passed 'cp -r a b'
}

@test "owner: nothing is sent and the mark is kept while the used space cannot be read" {
  export TOTAL_CAP_USED_GB=120
  cap check
  [ "$(told_lord)" = 1 ]
  export TOTAL_CAP_USED_GB=x
  run cap check
  [ "$status" -eq 0 ]
  [ "$(told_lord)" = 1 ]
  export TOTAL_CAP_USED_GB=120
  cap check
  [ "$(told_lord)" = 1 ]
}

@test "record: reading the record, or copying it elsewhere, is not a write" {
  export TOTAL_CAP_USED_GB=50
  passed 'cat logs/total_cap/hourly.tsv'
  passed 'cp logs/total_cap/total_cap.log /x/copy.log'
  passed 'cp -t /x logs/total_cap/total_cap.log logs/total_cap/hourly.tsv'
  passed 'mv a b; tail -3 logs/total_cap/total_cap.log'
  passed $'grep x logs/total_cap/total_cap.log\ncp a b'
  passed $'cp a b\ncat logs/total_cap/total_cap.log'
  passed 'grep x logs/total_cap/total_cap.log >/x/out 2>&1'
  passed 'cd logs/total_cap && tail -3 hourly.tsv 2>&1'
  passed 'sort < logs/total_cap/hourly.tsv | tee /x/sorted'
  passed 'echo "see > logs/total_cap/pass.ashigaru3"'
}

@test "record: every shape that writes into the record is refused, on any line" {
  export TOTAL_CAP_USED_GB=50
  denied $'ls\ncp /x logs/total_cap/pass.ashigaru3'
  denied 'cp -t logs/total_cap /x/pass.ashigaru3'
  denied 'cp --target-directory=logs/total_cap /x/pass.ashigaru3'
  denied 'cp /x/pass.ashigaru3 logs/total_cap'
  denied 'mv /x/p logs/total_cap/pass.ashigaru3'
  denied 'ln -s /x/p logs/total_cap/pass.ashigaru3'
  denied 'echo y | tee -a logs/total_cap/total_cap.log'
  denied 'cd logs && echo x > total_cap/pass.ashigaru3'
  denied 'cd logs/total_cap && echo x >pass.ashigaru3'
  denied 'echo x >>"$SOMEWHERE/logs/total_cap/pass.ashigaru3"'
  denied 'D=logs/total_cap; cp /x $D/pass.ashigaru3'
  denied 'bash -c "echo x > logs/total_cap/pass.ashigaru3"'
  denied 'echo x &>logs/total_cap/pass.ashigaru3'
}

@test "small: when measuring itself breaks, the copy is refused" {
  export TOTAL_CAP_USED_GB=120
  mk s 1
  ok_ 'cp -r s d'
  python3 -B -c 'import sys; p = sys.argv[1]; t = open(p, encoding="utf-8").read(); a = "def measure(copies):\n"
assert t.count(a) == 1
open(p, "w", encoding="utf-8").write(t.replace(a, a + "    raise RuntimeError(1)\n"))' "$R/scripts/total_cap.py"
  no_ 'cp -r s d'
  grep -q 'why=error RuntimeError' "$R/logs/total_cap/total_cap.log"
}

@test "small: only a submodule mark is measured by size; other .git marks stay whole" {
  export TOTAL_CAP_USED_GB=120
  local n
  for n in bats-assert bats-support; do
    mk "tests/test_helper/$n/load.bash" 1
    echo "gitdir: ../../../.git/modules/tests/test_helper/$n" >"$R/tests/test_helper/$n/.git"
  done
  repo g
  mk wt/f 1; echo 'gitdir: /x/.git/worktrees/wt' >"$R/wt/.git"
  mk swt/f 1; echo 'gitdir: /x/.git/modules/m/worktrees/swt' >"$R/swt/.git"
  mk odd/f 1; echo '/x/.git/modules/odd' >"$R/odd/.git"
  mk ln/f 1; ln -s ../tests/test_helper/bats-assert/.git "$R/ln/.git"
  mk locked/f 1; echo 'gitdir: ../.git/modules/locked' >"$R/locked/.git"; chmod 000 "$R/locked/.git"
  mk big/f 101; echo 'gitdir: ../.git/modules/big' >"$R/big/.git"
  ok_ 'cp -r tests/test_helper/bats-assert tests/test_helper/bats-support d'
  ok_ 'cp -a tests/test_helper/bats-support/. d/'
  ok_ 'cp -r tests d'
  no_ 'cp -r wt d'
  no_ 'cp -r swt d'
  no_ 'cp -r odd d'
  no_ 'cp -r ln d'
  no_ 'cp -r locked d'
  no_ 'cp -r g d'
  no_ 'cp -r tests g d'
  no_ 'cp -r big d'
}


@test "heredoc: a report body behind a closed group and a shell on the opening line is not read as commands" {
  export TOTAL_CAP_USED_GB=120
  passed $'F=r.yaml; (cd d && sha256sum x); bash s.sh a >$F && cat >>$F <<\'EOF\'\nnote: |\n  git archive HEAD\n  git clone a b\nEOF\nbash scripts/inbox_write.sh karo x'
  passed $'(true); bash a.sh; cat <<\'E\' | tee f\ngit clone a b\nE'
}

@test "heredoc: a body that may run is still read behind a group" {
  export TOTAL_CAP_USED_GB=120
  denied $'(true); bash <<\'E\'\ngit clone a b\nE'
  denied $'(true); cat <<\'E\' | bash\ngit clone a b\nE'
  denied $'(true); bash a.sh; cat <<\'E\' > >(bash)\ngit clone a b\nE'
  denied $'(true); bash a.sh; cat <<E\n$(git clone a b)\nE'
  denied $'(cat <<\'E\') | bash\ngit clone a b\nE'
  denied $'f() (bash); f <<\'E\'\ngit clone a b\nE'
  denied $'cat()\n(bash); cat <<\'E\'\ngit clone a b\nE'
  denied $'(true); bash a.sh; python3 - <<\'E\'\ngit clone a b\nE'
  denied $'(true\n); bash a.sh; (cat <<\'E\'\ngit clone a b\nE\n)'
  denied $'bash a.sh; cat <<\'E\'; (\ngit clone a b\nE\ntrue)'
  # nothing may run after the reader, sit in the group or run beside it on the line
  denied $'(true); cat >x.sh <<\'E\'; bash x.sh\ngit clone a b\nE'
  denied $'(true); bash a.sh; cat >x.sh <<\'E\' && ./x.sh\ngit clone a b\nE'
  denied $'(bash a.sh); cat <<\'E\'\ngit clone a b\nE'
  denied $'bash p & (true); cat >p <<\'E\'\ngit clone a b\nE'
  # a cat that is a function of this call, a group opened on the heredoc line or on an earlier one
  denied $'cat()\n(. /dev/stdin); bash a.sh; cat <<\'E\'\ngit clone a b\nE'
  denied $'bash a.sh; (true; cat <<\'E\'\ngit clone a b\nE\n)'
  denied $'(true\n); (bash a.sh; cat <<\'E\'\ngit clone a b\nE\n)'
}

@test "heredoc: a body that goes into a shell inside >( ) is read, one that goes into plain text is not" {
  export TOTAL_CAP_USED_GB=120
  denied $'cat <<\'E\' > >(bash)\ngit clone a b\nE'
  denied $'cat <<\'E\' | tee >(sh) >f\ngit clone a b\nE'
  denied $'tee >(env bash) <<\'E\'\ngit clone a b\nE'
  denied $'cat <<\'E\' > >(tee log | bash)\ngit clone a b\nE'
  denied $'cat <<\'E\' > >(tee >(bash))\ngit clone a b\nE'
  denied $'cat <<\'E\' &> >(x=$(bash); echo "$x")\ngit clone a b\nE'
  denied $'cat <<\'E\' > >(cat > >(bash))\ngit clone a b\nE'
  # a body that cannot be read takes nothing away, and $( ) of an unquoted body is found wherever it stands
  denied $'git clone a b; cat <<\'E\' > >(bash)\ndon\'t\nE'
  denied $'cat <<\'E\' > >(bash)\ndon\'t\nE\ngit clone a b'
  denied $'cat <<E > >(bash)\necho \'$(git clone a b)\'\nE'
  passed $'cat <<\'E\' > >(bash)\ndon\'t\nE'
  passed $'cat <<\'E\' > >(tee log)\ngit clone a b\nE'
  passed $'echo x > >(bash)\ncat <<\'E\' >f\ngit clone a b\nE'
  passed $'cat <<\'E\' > >(grep \'run bash\' >f)\ngit clone a b\nE'
  passed $'echo \'>(bash)\'; cat <<\'E\' >f\ngit clone a b\nE'
  passed $'cat <<\'E\' >f\ngit clone a b\nE\necho x > >(bash)'
}

@test "heredoc: a body that a shell or source takes through <( ) is read, one that goes into plain text is not" {
  export TOTAL_CAP_USED_GB=120
  denied $'bash <(cat <<\'E\'\ngit clone a b\nE\n)'
  denied $'source <(cat <<\'E\'\ngit clone a b\nE\n)'
  denied $'env sh -x <(cat <<\'E\'\ngit clone a b\nE\n) arg'
  denied $'command . <(cat <<\'E\'\ngit clone a b\nE\n)'
  denied $'< <(cat <<\'E\'\ngit clone a b\nE\n) bash'
  denied $'bash <(x=1; cat <(cat <<\'E\'\ngit clone a b\nE\n))'
  denied $'git clone a b; bash <(cat <<\'E\'\ncat <<X\nE\n)'
  passed $'bash <(cat <<\'E\'\ncat <<X\nE\n)'
  passed $'diff <(cat <<\'E\'\ngit clone a b\nE\n) f'
  passed $'cat <(cat <<\'E\'\ngit clone a b\nE\n); bash y'
}

@test "heredoc: a body that reaches a shell through \$( ) or stdin is read, one passed as data is not" {
  export TOTAL_CAP_USED_GB=120
  denied $'bash -c "$(cat <<\'E\'\ngit clone a b\nE\n)"'
  denied $'eval "$(cat <<\'E\'\ngit clone a b\nE\n)"'
  denied $'timeout 5 bash -c -- "$(cat <<\'E\'\ngit clone a b\nE\n)" x'
  denied $'command source -- /dev/fd/0 <<\'E\'\ngit clone a b\nE'
  # the reading of a sourced stdin is one more reading: what was found before is still found
  denied $'. /dev/stdin <<E\necho \'$(git clone a b)\'\nE'
  denied $'git clone a b; . /dev/stdin <<\'E\'\ncat <<X\nE'
  passed $'git commit -m "$(cat <<\'E\'\ngit clone a b\nE\n)"'
  passed $'bash s.sh -c "$(cat <<\'E\'\ngit clone a b\nE\n)"'
  passed $'source f.sh <<\'E\'\ngit clone a b\nE'
  passed $'. f.sh /dev/stdin <<\'E\'\ngit clone a b\nE'
}

# ---- 控えが残せない時の知らせの上限 (cmd_541) -----------------------------------
# day <始まりの 時:分> <回の数> [loop|hook] : 偽の時計で 1 分ごとに check を打つ (中の使用 120GB=止める線の上)。
# TOTAL_FULL=1 で 2 つ目の控えは開けても書けない。TOTAL_DAY で日 (1 月の何日か・無ければ 10)。
# TOTAL_CUT=1 で家老への送りの途中で走りが切れる。返り = 「家老の通 殿の通」(これまでの合計)
day() {
  TOTAL_CAP_USED_GB=120 python3 - "$R/scripts/total_cap.py" "$@" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("tc", sys.argv[1]); tc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tc)
h, m = map(int, sys.argv[2].split(":")); start = h * 60 + m
loop = (sys.argv[4] if len(sys.argv) > 4 else "loop") == "loop"
if os.environ.get("TOTAL_FULL"):
    real = os.write
    def write(fd, data):
        if os.readlink("/proc/self/fd/%d" % fd).startswith(os.environ["NOTICE_CAP_SPARE"]):
            raise OSError(28, "full")
        return real(fd, data)
    os.write = write
if os.environ.get("TOTAL_CUT"):
    def cut(text):
        raise SystemExit(0)
    tc.send = cut
for i in range(int(sys.argv[3])):
    stamp = (int(os.environ.get("TOTAL_DAY", "10")),) + divmod(start + i, 60)
    os.environ["TOTAL_CAP_NOW"] = "2026-01-%02dT%02d:%02d:00" % stamp
    try:
        tc.check(tell_lord=loop)
    except OSError:
        pass    # 直す前の版はここで落ちる
PY
  echo "$(sent) $(if [ -f "$R/ntfy" ]; then wc -l <"$R/ntfy" | tr -d ' '; else echo 0; fi)"
}
S() { echo "$R/logs/total_cap"; }
before() { mkdir -p "$(S)"; printf '{"level": "ok"}\n' >"$(S)/state"; }
no_save() { mkdir -p "$(S)/state.new"; }     # 書き足し先が dir: 読めるが残せない

@test "cap: a day of checks with a writable record: one to the coordinator, one to the owner" {
  before
  got="$(day 00:00 1440)"; echo "writable: $got" >&3
  [ "$got" = "1 1" ]
}

@test "cap: a record that cannot be saved: still one each (the owner is reached)" {
  before; no_save
  got="$(day 00:00 1440)"; echo "not writable: $got" >&3
  [ "$got" = "1 1" ]
}

@test "cap: a record that cannot be read is written anew: one each" {
  before; chmod 000 "$(S)/state"
  got="$(day 00:00 1440)"; echo "not readable: $got" >&3
  [ "$got" = "1 1" ]
}

@test "cap: neither record usable: the 09:00 and 09:01 checks only, two each" {
  before; no_save; : >"$NOTICE_CAP_SPARE"
  got="$(day 00:00 1440)"; echo "neither: $got" >&3
  [ "$got" = "2 2" ]
}

@test "cap: the second record opens but cannot be written: counted as unusable, two each" {
  before; no_save
  got="$(TOTAL_FULL=1 day 00:00 1440)"; echo "second record full: $got" >&3
  [ "$got" = "2 2" ]
}

@test "cap: the hook's checks do not send by the clock window when nothing can be recorded" {
  before; no_save; : >"$NOTICE_CAP_SPARE"
  [ "$(day 09:00 30 hook)" = "0 0" ]
}

@test "cap: the record and the log unwritable, the coordinator unreachable: the owner is still told once" {
  before; no_save; mkdir -p "$(S)/total_cap.log"; : >"$R/inbox_fail"
  got="$(day 00:00 60)"; echo "log too: $got" >&3
  [ "$got" = "0 1" ]
}

@test "cap: a warning already sent does not hold back the stop notice of the same day" {
  before; no_save
  TOTAL_CAP_NOW=2026-01-10T10:00:00 TOTAL_CAP_USED_GB=90 cap check
  [ "$(sent)" = 1 ]
  got="$(day 10:01 5)"
  [ "$got" = "2 2" ]
}

@test "cap: a record that cannot be saved, over midnight: the next day gets one each again" {
  before; no_save
  got="$(day 23:00 60)"; echo "day 10: $got" >&3
  [ "$got" = "1 1" ]
  got="$(TOTAL_DAY=11 day 00:00 60)"; echo "after day 11: $got" >&3
  [ "$got" = "2 2" ]
}

@test "cap: a run cut off while sending to the coordinator: a later check still sends it" {
  before
  [ "$(TOTAL_CUT=1 day 10:00 1)" = "0 0" ]
  got="$(day 10:01 600)"; echo "after the cut: $got" >&3
  [ "$got" = "1 1" ]
}

@test "cap: a record that cannot be saved, sends that fail and then work: one each arrives" {
  before; no_save
  : >"$R/inbox_fail"; : >"$R/ntfy_fail"
  [ "$(day 10:00 3)" = "0 0" ]
  mv "$R/inbox_fail" "$R/inbox_fail.off"; mv "$R/ntfy_fail" "$R/ntfy_fail.off"
  got="$(day 10:03 600)"; echo "after recovery: $got" >&3
  [ "$got" = "1 1" ]
}
