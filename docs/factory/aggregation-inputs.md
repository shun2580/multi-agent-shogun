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

## 1. Improvement records

One file per improvement, with a YAML front matter (`id`, `stages`, `purpose`, `cmds`,
`effective_at`, `effective_basis`). The format, the stage keys and the meaning of an
empty `effective_at` are defined in `mandate/improvements/README.md`. Validate them with
`python3 scripts/check_improvements.py`.

## 2. Measurement output

`scripts/factory/stage7-metrics --project <product id> --json <issue number>...` prints
one JSON document. Its items, their meaning and the version rules (`schema_version`) are
in `docs/factory/stage7-metrics.md`. The ids that point at one event (an AI review
round, a CI run, a manual intervention) are the event ids defined in that page. A value
that cannot be read is the string `"不明"` or `"?"`, never `0`.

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
- `null` (the value now) means the owner has not decided yet. The aggregation tool must
  not invent a start in that case. Only the owner of the repository decides this value.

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
