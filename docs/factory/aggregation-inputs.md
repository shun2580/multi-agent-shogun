# Inputs of the aggregation tool

The aggregation tool compares the state before and after each improvement. It only
reads the inputs listed here and never writes them. This page says where each input
lives, what it looks like, and whether git tracks it.

| # | input | where | tracked by git |
|---|-------|-------|----------------|
| 1 | improvement records | `mandate/improvements/IMP-*.md` | yes |
| 2 | measurement output | `scripts/factory/stage7-metrics --json` | no (produced on demand) |
| 3 | manual classification ledger | `queue/metrics/manual_classification.yaml` | no |
| 4 | start of the measurement period | `config/metrics_period.yaml` | yes |
| 5 | decisions in the lord report ledger | `queue/lord_reports.yaml` | no |
| 6 | log of operations by the screen assistant | `queue/metrics/ai_operations.yaml` | no |
| 7 | operations, requests and messages of the owner | `hands`, `requests` and `owner_messages` of each contract in the measurement output (from input 5 and the message ledger given with `--ledger`) | no |

## 1. Improvement records

One file per improvement, with a YAML front matter (`id`, `stages`, `purpose`, `cmds`,
`effective_at`, `effective_basis`). The format, the stage keys and the meaning of an
empty `effective_at` are defined in `mandate/improvements/README.md`. Validate them with
`python3 scripts/check_improvements.py`.

Whatever turns these records into the input of the aggregation tool (no such step exists
yet) follows two rules:

- A record whose `effective_at` and `effective_basis` are both empty is not passed on: it is
  not in effect yet.
- A record that does not have exactly one stage is not passed on. No stage is picked by guess.

## 2. Measurement output

`scripts/factory/stage7-metrics --project <product id> --json <issue number>...` prints
one JSON document. Its items, their meaning and the version rules (`schema_version`) are
in `docs/factory/stage7-metrics.md`. The ids that point at one event (an AI review
round, a CI run, a manual intervention) are the event ids defined in that page. A value
that cannot be read is the string `"不明"` or `"?"`, never `0`.

The inputs of the "fixes after merge" measure are in the `merged_pulls` block of each
contract (one row per merged pull request): the merge method (`auto` or `human`), the
commit of the dark-merge rules that was in force at the time of the merge, the category
of the change with a mark that says whether that category was one the unattended merge
used or only a candidate, the reverts and the later fix contracts that point at the pull
request, with the times. Two inputs behind them live in the contracts themselves and in
the dark merge ledger:

- Each contract has a required field `fixes_pr` in its YAML block: a list of positive
  integers, the pull requests the contract fixes or reverts (`[]` when it fixes none).
  Contracts filed before the field was required have none, and the tool does not add
  it afterwards: for those pull requests the reverts and fixes are `"不明"`.
- The categories are defined by the rules file of the dark merge
  (`scripts/factory/dark-rules.yaml`, key `categories`), not by the tool. A category is
  either used by the unattended merge (`dark: true`) or only a candidate
  (`dark: false`); a candidate is shown in the output and never widens what is merged.
  The dark merge ledger (`mandate/dark_ledger.yaml`) keeps the category and the rules
  commit of each new record; records made before that carry neither and read as
  `"不明"`.
- A category that is `"不明"` or `"?"` is read by the aggregation tool as a missing value,
  as an unknown merge method is: it reports no merge for that pull request, lists the
  value as missing and does not stop (decided by the owner on 2026-12-16).

## 3. Manual classification ledger

Some events cannot be assigned to a stage by a machine. A person records the cause stage
here, one entry per event.

- Path: `queue/metrics/manual_classification.yaml`. An empty template
  (`entries: []` plus a comment describing the format) is already in place.
- Not tracked by git, on purpose: an entry can mention things that must not be
  published. The repository ignores everything under `queue/` except a short allow list,
  and this file is not on it. Check it with
  `git check-ignore -v queue/metrics/manual_classification.yaml`.
- Format: a top-level `entries` list. Each entry has

  | field | required | value |
  |-------|----------|-------|
  | `task` | yes | `<product id>#<issue number>`, for example `example-product#12` |
  | `event_id` | yes | an event id from the measurement output (see `docs/factory/stage7-metrics.md`) |
  | `cause_stage` | yes | one of `task_description`, `ai_review`, `ci`, `agent_implementation` (the same keys as the `stages` of an improvement record) |
  | `memo` | no | free text |

- A reader must treat a missing file or `entries: []` as "nothing classified yet", not
  as an error. An event that has no entry is not classified; do not guess a stage for it.

## 4. Start of the measurement period

- Path: `config/metrics_period.yaml`, tracked by git (it holds no internal or private
  text).
- One field, `period_start`: ISO 8601 with a UTC offset, for example
  `2026-01-31T09:30:00+09:00`.
- The value is `2026-12-10T16:00:00+09:00` (decided by the owner on 2026-12-10).
  `null` would mean the owner has not decided yet; the aggregation tool must not invent
  a start in that case. Only the owner of the repository decides this value.
- The start is the time the screen assistant stops approving and merging on the owner's
  behalf (the time the owner starts approving and merging alone). The owner decided it
  on 2026-12-10; nobody else changes it. The day the improvement records began to be used
  is not taken as the start, because before the owner's own operations begin the
  operations of a person and of the assistant on the same account are mixed.
- The screen assistant's last operation on the owner's behalf was recorded at 15:18:59 on
  2026-12-10. Before aggregating, check that no entry was added to
  `queue/metrics/ai_operations.yaml` after the start.
- Every contract filed from that day on has `fixes_pr` (the field became required
  earlier), so inside the period the reverts and fixes of a merged pull request are
  never `"不明"` for the reason that the field is missing. The older contracts are not
  rewritten; their pull requests keep `"不明"`.

## 5. Decisions in the lord report ledger

Entries of kind `decision` in `queue/lord_reports.yaml` carry two fields written by
`scripts/lord_reports.sh append`:

- `contracts`: the contracts (`<product id>#<issue number>`) the decision is about.
  An empty list means the decision is not tied to a contract.
- `stage`: the stage the decision concerns: `task_description`, `ai_review`, `ci`,
  `agent_implementation`, or `other`.

Both are required on a new decision. Older decisions have neither field; the
aggregation tool reads those as "unknown" and does not fix them up. This ledger is not
tracked by git.

## 6. Log of operations by the screen assistant

An operation done on GitHub through the owner's account looks the same whether the
owner or the screen assistant did it. This log is the evidence that marks the
assistant's operations, so the aggregation tool does not count them as manual work by
the owner.

- Path: `queue/metrics/ai_operations.yaml`. An empty template (a comment describing the
  format, then a single `operations:` line) is already in place.
- Not tracked by git, on purpose: the repository ignores everything under `queue/`
  except a short allow list, and this file is not on it. Check it with
  `git check-ignore -v queue/metrics/ai_operations.yaml`.
- Who and when: the screen assistant adds one entry right after each operation it does
  on the owner's account. The owner does not write here. Append only: never edit or
  remove an earlier entry.
- How to add an entry: append a block starting with `  - id: ...` at the end of the
  file, indented as in the example in the file's header comment. Do not change the
  `operations:` line.
- Format: a top-level `operations` list (empty means no entry yet). Write `id`, `at`
  and `basis` as quoted strings. Each entry has

  | field | required | value |
  |-------|----------|-------|
  | `id` | yes | a unique string, for example `op-20261209-1716-01` |
  | `at` | yes | time of the operation, ISO 8601 with a UTC offset, for example `2026-12-09T17:16:00+09:00` |
  | `actor` | yes | always `claude_screen` |
  | `repo` | yes | `owner/name` |
  | `kind` | yes | one of `approved_label`, `pr_approval`, `merge`, `push`, `review`, `close` |
  | `ref` | yes | the issue or pull request number, as an integer |
  | `merge_sha` | no | the merge commit sha, when `kind` is `merge` and it is known |
  | `review_id` | no | the review id, when `kind` is `review` and it is known |
  | `basis` | yes | the id of the inbox message or lord report that asked for the operation |

- How the aggregation tool uses it: `scripts/factory/stage7-metrics` matches each entry
  to exactly one GitHub event (same owner account, same `ref`, same `kind`, times within
  10 minutes of each other), marks that event as an operation by the assistant, removes
  it from the count of manual work, and lists it separately. Details are in
  `docs/factory/stage7-metrics.md`. An entry that matches no event, an entry that
  matches two or more events, and an entry with a broken format stop the tool with the
  reason (it never counts them silently). A missing file or an empty `operations:` is
  read as "no operation by the assistant", not as an error.
- Limit: an operation that was done but not written here is counted as the owner's
  manual work. That error makes the count of manual work too high, never too low. A
  machine cannot find such a gap. A person has to compare this log with the replies in
  the owner's inbox.

## 7. Operations, requests and messages of the owner (three numbers, never added together)

Three different numbers are kept for each contract and never added together:

- **Operations**: every writing operation that GitHub keeps in the owner's name, each
  one counted once: each `approved` label, each approval of a pull request, each merge,
  each push to a contract branch, each review that is not an approval and each close of
  a pull request without a merge. The `approved` label, the approval and the merge are
  the usual path, not the whole list. Each one is one operation, however close in time
  to another. This is the `hands` block of the measurement output. A review pressed after
  its pull request was merged (a second Approve after the merge) changes nothing and is
  not an operation: it is listed apart in `hands.after_merge` (time, review id), never in
  `hands.value` (rules version 4). A review of a pull request that was not merged is
  counted as before.
- **Requests**: how many times the owner was called on to act on the contract. This is
  the `requests` block of the same output. It is not an operation: the owner may need
  one request to do three operations, or two requests to do one.
- **Messages**: how many messages of the owner's side in the inbox touched the
  contract, as a person classified them in the ledger of messages (`--ledger`). This is
  the `owner_messages` block. A message is not an operation on GitHub and it is not a
  request; it is the owner's reply, send-back or instruction. It is `"?"` when the
  ledger does not cover the contract or an inbox record cannot be read, and that never
  turns the operations into `"?"`.

How requests are counted:

- What: each entry of kind `decision` in the lord report ledger (input 5) that names the
  contract in `contracts` is one request. Entries of kind `result` are not requests.
- From where: `scripts/factory/stage7-metrics` reads `queue/lord_reports.yaml` and
  `queue/archive/lord_reports*.yaml` (read only) and matches `<product id>#<issue number>`
  against `contracts`. A decision that names two contracts counts once for each.
- Asking again: a decision filed again with `--supersedes` is a new entry, and the older
  entry it closed stays in the ledger, so a request that had to be asked twice counts 2.
  The older entry is shown with `superseded: true` in `requests.entries`.
- Older entries: a decision filed before `contracts` was required has no such field and
  cannot be tied to a contract. If one was filed while the contract was open (from the
  creation of the issue to the merge, the close, or now), the value of `requests` is
  `"不明"`, with the count of the named entries in `counted_so_far`. It is never
  counted as 0, and it is never guessed to belong to the contract.
- Limit: the tool counts what the ledger holds. A request made to the owner outside the
  ledger (for example a message typed straight into the owner's chat) is not seen. A
  decision whose `contracts` names the wrong contract is counted for the wrong one; the
  tool cannot check that.
- Use by the aggregation tool: read `hands.value`, `requests.value` and
  `owner_messages.value` per contract, side by side. A product-level figure is the sum
  over its contracts; a contract with `"不明"` or `"?"` makes that sum a lower bound, not
  a number. The figure that is compared with the target of operations per contract is
  `hands.value` alone.
