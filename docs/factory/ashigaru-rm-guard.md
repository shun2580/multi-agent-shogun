# Ashigaru rm guard

`scripts/pretooluse_ashigaru_rm_guard.sh` is a PreToolUse hook (Bash). It refuses **any** `rm` typed from an
ashigaru seat, recursive or not, whatever the target. A temporary file is not deleted either: its name goes into the
report and the fleet's own cleanup (`scripts/work_gc.sh`) removes it later.

It is a second guard next to `scripts/pretooluse_rm_guard.sh` (D002: a recursive rm outside the work tree). The two
scripts, their flags and their tests are separate; only the lexer `lib/worktree_path_lex.py` is shared.

## What it judges

- The seat comes from the hook's `TMUX_PANE` (`tmux display-message -t "$TMUX_PANE" -p '#{@agent_id}'`). Only an id that
  starts with `ashigaru` is judged. `karo`, `gunshi` and `shogun` pass and are not logged.
- If the seat cannot be read (no `TMUX_PANE`, tmux does not answer, empty id) the call **passes** and one
  `SEAT-UNKNOWN` line is logged. A wrong guess must never stop a karo call.
- Forms seen: a plain rm, rm joined by `;` `&&` `||` `|`, wrapped by `sudo`/`env`/`command`/`nice`/`timeout`,
  `bash -c '…'`, `eval '…'`, `xargs rm`, `find -exec rm`, a heredoc body run by a shell, `$(…)` inside another command.
- Passed: a call without rm, and an rm that only stands inside a string (`echo "rm -rf /"`, `grep "rm -rf" f`).
- **`git rm` is passed (decision).** It edits the tracked tree and is recoverable from git; the guard is aimed at the
  habit of deleting a temporary file, which `git rm` is not. If a task must not touch tracked files, say so in the task.
- Not seen (a guard against mistakes, not a boundary): an rm inside a script file that is run, `rmdir`, `unlink`,
  `find -delete`, `python -c 'shutil.rmtree(…)'`, `rsync --delete`, a command name held in a variable.
- If the checker itself breaks on an ashigaru seat: enforce refuses a call that has the word rm, observe logs it and
  passes; a call without the word rm passes.

## Flag

`features.ashigaru_rm_guard_mode` in `config/settings.yaml` (the env `ASHIGARU_RM_GUARD_MODE` wins):

| value | effect |
| --- | --- |
| `off` | nothing |
| `observe` | judges and writes `WOULD-DENY` to `logs/ashigaru_rm_guard.log`; the call passes (default when the key is absent, empty or unknown) |
| `enforce` | exit 2 with one line of reason on stderr; `DENY` is logged |

Log line: `<time> <seat> WOULD-DENY|DENY|SEAT-UNKNOWN cmd: <first 200 characters of the command>`.
The path can be replaced with `ASHIGARU_RM_GUARD_LOG` (tests do).

## Switching observe → enforce

1. Put the script and the PreToolUse entry in `.claude/settings.json` (after the `pretooluse_rm_guard.sh` entry) with
   the flag absent or `observe`. Nothing is refused yet.
2. After the ashigaru have worked for a while, karo reads `logs/ashigaru_rm_guard.log`. Every `WOULD-DENY` must be a
   real rm typed from an ashigaru seat. If a call that has no rm in it was logged, or a seat other than an
   ashigaru was logged, do not switch: fix the guard first. Count of mistaken hits must be 0.
3. karo sets `features.ashigaru_rm_guard_mode: enforce` in `config/settings.yaml`. It is read at each call; no restart.
4. To go back, set it to `observe` or `off` (one line). Nothing else needs to change.

## What it does not touch

- The fleet's own cleanup (`scripts/work_gc.sh`, `scripts/factory/worktree.sh remove`, …) is run by karo or by cron,
  not typed from an ashigaru seat, so the guard does not meet it.
- Once enforce is on, the habit "rm with the manner of `instructions/common/forbidden_actions.md`" has no exception
  for an ashigaru any more: a task must not tell an ashigaru to delete a file. The ashigaru reports the name and
  karo has it removed.

## Tests

`tests/pretooluse_ashigaru_rm_guard.bats`. The seat is replaced with `ASHIGARU_RM_GUARD_AGENT_ID` and tmux with
`ASHIGARU_RM_GUARD_TMUX` (both only for tests; they are never set in a real session). No test runs a real rm and the
real `logs/` is never written.
