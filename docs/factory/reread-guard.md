# Reread guard

`scripts/pretooluse_reread_guard.sh` is a PreToolUse and PostToolUse hook. After a compaction or a `/clear`, it
refuses the tool calls of a command seat until that seat has read its instructions file to the last line. It only
refuses: it never answers `allow` or `ask`, and it does not touch the other guards.

## Going back (one flag)

Set `features.reread_guard` in `config/settings.yaml` to `off`. The flag is read at each call, so the next call is not
refused, even while a mark is still there. No restart is needed and nothing else has to change.

When a seat is stuck, another seat or the owner makes this edit: the stuck seat cannot edit files while it is refused.
Reading the whole instructions file also ends the refusals.

## What it judges

- The hook judges a call only while the seat has a mark. The SessionStart hook places the mark, only on `compact` and
  `clear`, and only for a seat that the flag names.
- The mark is removed when the lines returned by the `Read` results of `instructions/<seat>.md` add up to every line of
  the file. The count uses the range that came back (start line, number of lines, total lines), not the range that was
  asked for. The file may be read in several parts, in any order, and parts may overlap.
- A refusal is returned as JSON (`permissionDecision: deny` with a reason) and exit status 0. It does not use exit
  status 2: a shell syntax error also exits with 2, so a broken script would refuse every call. The entry in
  `.claude/settings.json` is written so that no failure of the script turns into a refusal.
- The reason names the next `Read` (offset and limit of the lines that are left) and the flag to turn off.

## Calls that pass while the mark is there

- `Read` of the seat's own instructions file, `instructions/<seat>.md`.
- `Read` of `memory/MEMORY.md`.
- `Bash` with the identity check of the session start procedure and nothing else:
  `tmux display-message -t "$TMUX_PANE" -p '#{@agent_id}'`. A call that appends another command to it is refused.

Every other call is refused.

## Flag

`features.reread_guard` in `config/settings.yaml` (the env `REREAD_GUARD` wins; it is for tests). The settings file is
not tracked by git, so a fresh checkout has no key and the guard is off.

| value | effect |
| --- | --- |
| `off` | nothing |
| seat names separated by commas, such as `karo` or `karo,gunshi` | the guard works for those seats |
| key absent, empty, unreadable, or with any unknown name in it | same as `off` |

The names that can be used are `karo`, `gunshi` and `shogun`. An `ashigaru` seat is never guarded, whatever the flag
says (it does not read an instructions file after `/clear`). The first seat to turn on is `karo` alone.

## Marks and log

| item | place |
| --- | --- |
| mark | `logs/reread_guard/<seat>.json` |
| log | `logs/reread_guard.log` |

The env `REREAD_GUARD_DIR` moves them (for tests).

## When it lets calls through

Each of these passes. All but the first are written to the log: a script that cannot start, or is stopped at its time limit, cannot write a line itself.

- the script fails, or runs out of its time limit;
- the hook input does not have the expected shape;
- the `Read` result does not have the expected shape;
- the mark is broken;
- the mark belongs to another session;
- the same mark has already refused 5 calls (the 6th call and later pass, and the seat is shown one line about it).

Calls of a sub-agent (the input has `agent_id`) pass and are not counted.

## Time of the compaction

Apart from the guard and whatever the flag says, on `compact` the SessionStart text of `shogun`, `karo` and `gunshi`
carries one line near its top with the date and time of that compaction, saying that the work visible above was done
before it. The summary of a compaction can be prepared ahead and earlier work carried over, so work done before the
compaction looks as if it came after it. Before reporting that the instructions were skipped, compare the times with
the compaction time in `logs/session_start_hook.log`.

## Weak points

- It shows that the text entered the context, not that the rules are followed.
- The shape of the `Read` result is not described in the official documentation and may change with a new version. Then
  the guard stops guarding (it lets the call through and logs it).
- Lines read with `cat`, `sed` or other shell commands are not counted; they are refused while the mark is there.
- Sub-agent calls and the pass after 5 refusals are ways around it. It is a guard against mistakes, not a boundary.

## Checks before turning it on

The change goes into `main` with the flag off. Before the flag of the real seat is turned on, run one real `/compact`
in a throwaway seat, never in a seat that is at work, and see that:

1. the mark appears after the compaction;
2. a call outside the list above is refused and shows the reason, also in the permission mode the seats run in;
3. reading the whole instructions file removes the mark, and the next call passes;
4. the log has the matching lines.

The env `REREAD_GUARD` and `REREAD_GUARD_DIR`, set only for the throwaway process, keep the file flag off and the marks
apart from the real ones. Close the throwaway seat with `/exit`.

Set `IDLE_FLAG_DIR` to a scratch directory and `SHOGUN_SECRETS_FILE` to a path that does not exist as well. A throwaway seat that carries the name of a real seat would otherwise remove or place the idle flag of that seat, and could send a notification.

## Recount after it is on

About 30 compactions of the guarded seat after the flag is turned on, count again, from the session records, the
compactions after which the seat made other calls before it had read its instructions to the last line. Compare with the
numbers before the guard: 5 of 132 compactions, and 5 of 55 since 2026-12-15. Add the result to
`mandate/improvements/IMP-003.md`.

A miss is a compaction after which the seat made four or more calls that were not Reads of its instructions before the Read results had covered every line. A seat that read the whole file with a shell command is listed apart. Counted this way by hand-checked records, the numbers before the guard are 5 of 55 since 2026-12-15.

The 5 of 132 over all records is the number of compactions after which the seat started without reading its
instructions at all. One more time, on 2026-11-02, it read only the head of the file and stopped; that is counted
apart.

## Tests

`tests/unit/test_reread_guard.bats`. It feeds made-up hook input to the script; the real `logs/` is not written.
