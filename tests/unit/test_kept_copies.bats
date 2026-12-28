#!/usr/bin/env bats
# cmd_541: scripts/kept_copies.py (the ledger of copies that were kept). Everything runs in a fake root under
# BATS_TEST_TMPDIR with a fake sender and a fake clock. Nothing here calls rm; BATS removes BATS_TEST_TMPDIR itself.

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  R="$BATS_TEST_TMPDIR/root"
  W="$R/.work"
  mkdir -p "$R/scripts" "$R/queue" "$W/cmd900_ashigaru1/c" "$W/cmd900_ashigaru1/d" "$W/cmd901_gunshi/e"
  cp "$REPO/scripts/kept_copies.py" "$R/scripts/"
  export KEPT_COPIES_ROOT="$R" KEPT_COPIES_TODAY=2026-03-01
  export KEPT_COPIES_SEND="$BATS_TEST_TMPDIR/send"
  SENT="$BATS_TEST_TMPDIR/sent.log"
  printf '#!/usr/bin/env bash\n[ -f "%s.fail" ] && exit 1\nprintf "%%s\\n" "$1" >>"%s"\n' "$SENT" "$SENT" >"$KEPT_COPIES_SEND"
  chmod +x "$KEPT_COPIES_SEND"
}

kc() { python3 -I "$R/scripts/kept_copies.py" "$@"; }
at() { export KEPT_COPIES_TODAY="$1"; }
addc() { kc add --path "$1" --seat ashigaru1 --cmd cmd_900 --task subtask_900a --kind "${2:-clone}" --reason "${3:-unpushed commit}"; }
col() { awk -F'\t' -v p="$1" -v n="$2" '$1 == p { print $n }' "$R/queue/kept_copies.tsv"; }
sent_count() { if [ -f "$SENT" ]; then wc -l <"$SENT"; else echo 0; fi; }

@test "add writes one row, list shows it, drop takes it out" {
  addc cmd900_ashigaru1/c
  run kc list
  [ "$status" -eq 0 ]
  [[ "$output" == "cmd900_ashigaru1/c"$'\t'"ashigaru1"$'\t'"cmd_900"$'\t'"subtask_900a"$'\t'"clone"$'\t'"2026-03-08"$'\t'* ]]
  kc drop --path cmd900_ashigaru1/c/
  run kc list
  [ -z "$output" ]
}

@test "the same path is rewritten, and the day it was first listed and its deadline stay" {
  addc cmd900_ashigaru1/c
  at 2026-03-05
  kc add --path ./cmd900_ashigaru1/c --seat gunshi --cmd cmd_901 --task - --kind clone --reason "stash"
  [ "$(grep -c 'cmd900_ashigaru1/c' "$R/queue/kept_copies.tsv")" = 1 ]
  [ "$(col cmd900_ashigaru1/c 2)" = gunshi ]
  [ "$(col cmd900_ashigaru1/c 6)" = stash ]
  [ "$(col cmd900_ashigaru1/c 7)" = 2026-03-01 ]
  run kc list
  [[ "$output" == *$'\t'"2026-03-08"$'\t'* ]]
}

@test "the deadline depends on the kind, and the deadline day itself is not over" {
  addc cmd900_ashigaru1/c tmp
  addc cmd900_ashigaru1/d clone
  addc cmd901_gunshi/e other
  at 2026-03-02
  run kc list --expired
  [ -z "$output" ]
  at 2026-03-03
  run kc list --expired
  [[ "$output" == cmd900_ashigaru1/c* ]] && [ "${#lines[@]}" = 1 ]
  at 2026-03-08
  run kc list --expired
  [ "${#lines[@]}" = 1 ]
  at 2026-03-09
  run kc list --expired
  [ "${#lines[@]}" = 2 ]
  at 2026-03-31
  run kc list --expired
  [ "${#lines[@]}" = 2 ]
  at 2026-04-01
  run kc list --expired
  [ "${#lines[@]}" = 3 ]
}

@test "bad input is refused with exit 2 and nothing is written" {
  local p
  for p in /etc "../x" "cmd900_ashigaru1/../../x" ".work/cmd900_ashigaru1/c" "" "." "cmd900_ashigaru1//c" "cmd900_ashigaru1/nothing" "cmd900_ashigaru1/d/../c"; do
    run addc "$p"
    [ "$status" -eq 2 ] || { echo "accepted: $p"; return 1; }
  done
  run kc add --path cmd900_ashigaru1/c --seat lord --cmd cmd_900 --task - --kind clone --reason x
  [ "$status" -eq 2 ]
  run kc add --path cmd900_ashigaru1/c --seat karo --cmd 900 --task - --kind clone --reason x
  [ "$status" -eq 2 ]
  run kc add --path cmd900_ashigaru1/c --seat karo --cmd cmd_900 --task 'a b' --kind clone --reason x
  [ "$status" -eq 2 ]
  run kc add --path cmd900_ashigaru1/c --seat karo --cmd cmd_900 --task - --kind zip --reason x
  [ "$status" -eq 2 ]
  run addc cmd900_ashigaru1/c clone " "
  [ "$status" -eq 2 ]
  [ ! -f "$R/queue/kept_copies.tsv" ]
}

@test "a reason with tabs and newlines stays one row" {
  addc cmd900_ashigaru1/c clone $'a\tb\nc'
  [ "$(col cmd900_ashigaru1/c 6)" = "a b c" ]
  [ "$(grep -vc '^#' "$R/queue/kept_copies.tsv")" = 1 ]
}

@test "extend moves the deadline, and a later add keeps the extension" {
  addc cmd900_ashigaru1/c
  at 2026-03-09
  run kc extend --path cmd900_ashigaru1/c --days 31 --reason x
  [ "$status" -eq 2 ]
  run kc extend --path cmd900_ashigaru1/d --days 3 --reason x
  [ "$status" -eq 2 ]
  kc extend --path cmd900_ashigaru1/c --days 3 --reason "waiting for review"
  run kc list --expired
  [ -z "$output" ]
  addc cmd900_ashigaru1/c
  at 2026-03-12
  run kc list --expired
  [ -z "$output" ]
  at 2026-03-13
  run kc list --expired
  [ -n "$output" ]
}

@test "notify: silent while nothing is over; one message when something is; not repeated the next day" {
  addc cmd900_ashigaru1/c
  kc notify
  [ "$(sent_count)" = 0 ]
  at 2026-03-09
  kc notify
  [ "$(sent_count)" = 1 ]
  grep -q 'cmd900_ashigaru1/c(ashigaru1' "$SENT"
  grep -q '自動では消さない' "$SENT"
  ! grep -q '要対応' "$SENT" || false
  [ "$(col cmd900_ashigaru1/c 9)" = 2026-03-09 ]
  at 2026-03-10
  kc notify
  [ "$(sent_count)" = 1 ]
}

@test "notify: still there 7 days after being told: told again, with the next step" {
  addc cmd900_ashigaru1/c
  at 2026-03-09
  kc notify
  at 2026-03-15
  kc notify
  [ "$(sent_count)" = 1 ]
  at 2026-03-16
  kc notify
  [ "$(sent_count)" = 2 ]
  tail -n 1 "$SENT" | grep -q 'うち知らせて 7 日超 1 件'
  tail -n 1 "$SENT" | grep -q 'lord_reports'
  [ "$(col cmd900_ashigaru1/c 9)" = 2026-03-09 ]
  at 2026-03-17
  kc notify
  [ "$(sent_count)" = 2 ]
  at 2026-03-23
  kc notify
  [ "$(sent_count)" = 3 ]
}

@test "notify: a new expired copy is told at once" {
  addc cmd900_ashigaru1/c
  at 2026-03-09
  kc notify
  addc cmd900_ashigaru1/d tmp
  at 2026-03-11
  kc notify
  [ "$(sent_count)" = 2 ]
  tail -n 1 "$SENT" | grep -q 'cmd900_ashigaru1/d'
}

@test "notify: a message that could not be sent is tried again and the row is not marked as told" {
  addc cmd900_ashigaru1/c
  at 2026-03-09
  : >"$SENT.fail"
  run kc notify
  [ "$status" -eq 1 ]
  [ -z "$(col cmd900_ashigaru1/c 9)" ]
  mv "$SENT.fail" "$SENT.fail.off"
  kc notify
  [ "$(sent_count)" = 1 ]
}

@test "notify drops rows whose copy is gone, but none when .work itself cannot be seen" {
  addc cmd900_ashigaru1/c
  addc cmd901_gunshi/e
  mv "$W/cmd901_gunshi" "$R/moved"
  mv "$W" "$R/work.away"
  kc notify
  [ "$(grep -vc '^#' "$R/queue/kept_copies.tsv")" = 2 ]
  mv "$R/work.away" "$W"
  kc notify
  [ "$(grep -vc '^#' "$R/queue/kept_copies.tsv")" = 1 ]
  [ -n "$(col cmd900_ashigaru1/c 1)" ]
}

@test "a place marked with _keep is not counted as left behind" {
  addc cmd900_ashigaru1/c
  : >"$W/cmd900_ashigaru1/_keep"
  at 2026-04-09
  kc notify
  [ "$(sent_count)" = 0 ]
  run kc list
  [[ "$output" == *"_keep で残す"* ]]
}

@test "old backups and trials outside .work are listed and told; young ones are not" {
  mkdir -p "$R/.keep/wsl-20260101" "$R/.keep/wsl-20260227" "$R/.trials/old" "$R/.trials/new"
  touch -d '2026-01-01' "$R/.trials/old"
  touch -d '2026-02-27' "$R/.trials/new"
  kc notify
  [ "$(sent_count)" = 1 ]
  grep -q '台帳の外の古い控えと試し 2 件' "$SENT"
  grep -q '^.keep/wsl-20260101' "$R/logs/kept_copies/expired.txt"
  grep -q '^.trials/old' "$R/logs/kept_copies/expired.txt"
  ! grep -q 'wsl-20260227' "$R/logs/kept_copies/expired.txt" || false
  ! grep -q '.trials/new' "$R/logs/kept_copies/expired.txt" || false
}

@test "notify: many copies are told as places with their counts, not one by one" {
  local i
  for i in 1 2 3 4 5 6; do mkdir -p "$W/cmd900_ashigaru1/n$i"; addc "cmd900_ashigaru1/n$i"; done
  addc cmd901_gunshi/e
  at 2026-03-09
  kc notify
  [ "$(sent_count)" = 1 ]
  grep -q '期限を過ぎた写し 7 件・置き場 2 か所' "$SENT"
  grep -q 'cmd900_ashigaru1(ashigaru1・6 件・超過 1 日)' "$SENT"
  grep -q 'cmd901_gunshi(ashigaru1・1 件' "$SENT"
  ! grep -q 'cmd900_ashigaru1/n1' "$SENT" || false
  grep -q '^# 置き場 cmd900_ashigaru1'$'\t''6 件' "$R/logs/kept_copies/expired.txt"
  grep -q '^cmd900_ashigaru1/n1'$'\t' "$R/logs/kept_copies/expired.txt"
}

@test "old backups and trials with _keep are not told" {
  mkdir -p "$R/.keep/wsl-20260101" "$R/.keep/wsl-20260102" "$R/.trials/old"
  : >"$R/.keep/wsl-20260101/_keep"
  touch -d '2026-01-01' "$R/.trials/old"
  kc notify
  grep -q '台帳の外の古い控えと試し 2 件' "$SENT"
  ! grep -q '^.keep/wsl-20260101' "$R/logs/kept_copies/expired.txt" || false
  : >"$R/.trials/_keep"
  at 2026-03-02
  kc notify
  ! grep -q '^.trials/' "$R/logs/kept_copies/expired.txt" || false
  grep -q '^.keep/wsl-20260102' "$R/logs/kept_copies/expired.txt"
}

@test "names that a shell could read as a command do not reach the message" {
  mkdir -p "$W/cmd900_ashigaru1/x\`id\`\$y\\z"
  addc "cmd900_ashigaru1/x\`id\`\$y\\z"
  at 2026-03-09
  kc notify
  [ "$(sent_count)" = 1 ]
  ! grep -q '[`$\\]' "$SENT" || false
  grep -q 'x_id__y_z' "$SENT"
}

@test "a ledger line that cannot be read is kept and reported" {
  addc cmd900_ashigaru1/c
  printf 'broken line\n' >>"$R/queue/kept_copies.tsv"
  addc cmd900_ashigaru1/d
  grep -qxF 'broken line' "$R/queue/kept_copies.tsv"
  kc notify
  [ "$(sent_count)" = 1 ]
  grep -q '読めない行が 1' "$SENT"
}

@test "scan takes kept copies from a work_gc tsv and leaves the rows a task wrote" {
  mkdir -p "$W/cmd902_ashigaru2/clone" "$W/cmd902_ashigaru2/wt" "$W/old/wthost"
  touch -d '2026-02-01' "$W/cmd902_ashigaru2/clone"
  addc cmd900_ashigaru1/c
  local base
  base="$(realpath "$W")"
  {
    printf '# work_gc\n'
    printf '%s\t10\t残した(内)\tgit の clone を残す: 変更\n' "$base/cmd902_ashigaru2/clone"
    printf '%s\t-\t残した(内)\tgit worktree に登録された路(外さぬ)\n' "$base/cmd902_ashigaru2/wt"
    printf '%s\t-\t残した\tgit worktree に登録された路を含む(大きさは量らぬ)\n' "$base/old"
    printf '%s\t10\t残した(内)\tgit の clone を残す: stash が在る\n' "$base/cmd900_ashigaru1/c"
    printf '%s\t10\t残した(内)\t中に残す写しが在るゆえ丸ごと残す\n' "$base/cmd901_gunshi/e"
    printf '%s\t10\t残した\t古いが消す決まりに当たらず\n' "$base/cmd901_gunshi"
    printf '%s\t10\t残した(内)\tgit の clone を残す: 変更\n' "/elsewhere/x"
    printf '%s\t10\t残した(内)\tgit の clone を残す: 変更\n' "$base/../out"
  } >"$R/t.tsv"
  run kc scan --tsv "$R/t.tsv"
  [ "$status" -eq 0 ]
  [[ "$output" == *"3 件"* ]]
  [ "$(col cmd902_ashigaru2/clone 2)" = ashigaru2 ]
  [ "$(col cmd902_ashigaru2/clone 3)" = cmd_902 ]
  [ "$(col cmd902_ashigaru2/clone 5)" = clone ]
  [ "$(col cmd902_ashigaru2/clone 7)" = 2026-03-01 ]
  [[ "$(col cmd902_ashigaru2/clone 6)" == '台帳に無かった置き去り(元の刻 2026-02-01): '* ]]
  [ "$(col cmd902_ashigaru2/wt 5)" = worktree ]
  [ "$(col old 2)" = - ]
  [ "$(col cmd900_ashigaru1/c 6)" = "unpushed commit" ]
  [ -z "$(col cmd901_gunshi/e 1)" ]
  at 2026-03-09
  run kc list --expired
  [[ "$output" == *cmd902_ashigaru2/clone* ]]
}

@test "scan: an old directory time is kept in the reason, the deadline counts from the run, older copies first" {
  mkdir -p "$W/cmd902_ashigaru2/a_new" "$W/cmd902_ashigaru2/z_old" "$W/cmd903_ashigaru3/m"
  touch -d '2026-02-20' "$W/cmd902_ashigaru2/a_new" "$W/cmd903_ashigaru3/m"
  touch -d '2025-10-01' "$W/cmd902_ashigaru2/z_old"
  local base n
  base="$(realpath "$W")"
  for n in cmd902_ashigaru2/a_new cmd902_ashigaru2/z_old cmd903_ashigaru3/m; do
    printf '%s\t10\t残した(内)\tgit の clone を残す: 変更\n' "$base/$n"
  done >"$R/t.tsv"
  kc scan --tsv "$R/t.tsv"
  [ "$(col cmd902_ashigaru2/z_old 7)" = 2026-03-01 ]
  # a row a task wrote is over earlier than the scanned ones: it comes first but is not the oldest copy of the place
  mkdir -p "$W/cmd902_ashigaru2/t"
  addc cmd902_ashigaru2/t tmp
  kc notify
  [ "$(sent_count)" = 0 ]
  at 2026-03-08
  run kc list --expired
  [[ "$output" != *a_new* && "$output" != *z_old* ]]
  at 2026-03-09
  kc scan --tsv "$R/t.tsv"
  kc notify
  [ "$(sent_count)" = 1 ]
  ! grep -q '超過 [0-9][0-9]' "$SENT" || false
  run kc list --expired
  [[ "${lines[0]}" == cmd902_ashigaru2/t$'\t'* ]]
  [[ "${lines[1]}" == cmd902_ashigaru2/z_old$'\t'* ]]
  [[ "${lines[2]}" == cmd902_ashigaru2/a_new$'\t'* ]]
  grep -q '^# 置き場 cmd902_ashigaru2'$'\t''3 件.*元の刻 最古 2025-10-01$' "$R/logs/kept_copies/expired.txt"
}

@test "no command removes or changes anything in .work, .keep or .trials" {
  mkdir -p "$R/.keep/wsl-20260101" "$R/.trials/old"
  echo data >"$W/cmd900_ashigaru1/c/f"
  touch -d '2026-01-01' "$R/.trials/old"
  before="$(cd "$R" && find .work .keep .trials -printf '%p %s %T@\n' | sort)"
  addc cmd900_ashigaru1/c
  at 2026-05-01
  kc notify
  kc list --expired >/dev/null
  kc drop --path cmd900_ashigaru1/c
  [ "$(cd "$R" && find .work .keep .trials -printf '%p %s %T@\n' | sort)" = "$before" ]
}
