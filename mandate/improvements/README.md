# Improvement records

One improvement = one file, so that the state before and after an improvement can be
compared by a machine. These files are the source of truth for "what was improved, for
which stage, and from when it was in effect". (This repository has no issue tracker, so
the records live here.)

The directory holds `README.md` (this file) and the records `IMP-<3 digits>.md`
(for example `IMP-012.md`). Only `IMP-*.md` files are counted and checked.

## Format

A record starts with a YAML front matter block between two `---` lines, followed by a
free Markdown body. The front matter has exactly these six fields. A missing field and
an unknown field (for example a misspelled one) are both errors.

| field | value |
|---|---|
| `id` | `IMP-<3 digits>`. Must equal the file name without `.md`. Must be unique. |
| `stages` | A list of exactly one stage key (see below). |
| `purpose` | What the improvement is for. Non-empty text. |
| `cmds` | A list of one or more ids of the commands (work orders) that carried the change. |
| `effective_at` | When the improvement took effect: ISO 8601 with an offset, for example `2026-12-09T16:30:00+09:00`. Empty when it is not in effect yet. |
| `effective_basis` | The evidence for `effective_at`. The key must always be present; its value is empty or non-empty text, like `effective_at`. |

### Stage keys

| key | meaning |
|---|---|
| `task_description` | How a task is written (templates, instructions for writing it). |
| `ai_review` | The AI review step. |
| `ci` | The CI checks. |
| `agent_implementation` | How the implementing agent works (its instructions and tooling). |

A record names exactly one stage, because the input of the aggregation tool takes one
stage per improvement.

The one exception is `IMP-001`, only while its `effective_at` and `effective_basis` are both
empty: it was written with two stages and is not in effect yet. When it takes effect it needs
exactly one stage. If the record itself shows one main stage, fix the list to that one; if it
does not, do not guess, and do not pass the record to the aggregation tool.

### `effective_at` and `effective_basis`

- Both empty means "not in effect yet". That is valid.
- Filling only one of them is an error: a time without evidence, or evidence without a time.
- Examples of a basis:
  - an installed tool: the record of its `--check` passing;
  - instructions: the record of each agent being restarted or cleared so it reads the new text;
  - a product template: the URL of the merge that brought it into the product.
- An improvement that spans several kinds of change takes the time when **all** of them
  were in effect, that is, the latest of them, as `effective_at`.

### Body

Free Markdown below the front matter: background, what changed, how it was verified.

### Template

````markdown
---
id: IMP-000
stages:
  - ci
purpose: One sentence on what this improves.
cmds:
  - cmd_XXX
effective_at: 2026-01-31T09:30:00+09:00
effective_basis: Where the evidence for the time above can be found (a log entry, a URL).
---

## What changed

...

## How it was verified

...
````

(`IMP-000` above is only an example inside this README; do not create a record for it.)

## Checking the records

```
python3 scripts/check_improvements.py [--dir DIR]
```

`DIR` defaults to `mandate/improvements`. The script reads only `DIR/IMP-*.md`, writes
nothing, and needs only Python 3 and PyYAML.

It reports: no front matter or unreadable front matter, a missing or unknown field, an
`id` that differs from the file name or is malformed, a duplicate `id`, empty or unknown
`stages`, more than one stage (except `IMP-001` as described above), an empty `purpose`, empty `cmds`, a malformed `effective_at`, and exactly one
of `effective_at` / `effective_basis` being filled.

Calling contract (other scripts rely on it):

| exit status | meaning | output |
|---|---|---|
| `0` | all records are valid | one line, `OK: <N> improvement records` |
| `1` | at least one problem | one line per problem, `ERROR: <file>: <reason>`; every problem is listed |
| `2` | usage error | a message on stderr |

A missing `DIR`, or a `DIR` with no `IMP-*.md`, is not an error: it exits `0` and the
`OK:` line carries a note in parentheses, for example
`OK: 0 improvement records (directory not found: DIR)`.
