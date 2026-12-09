import { expect, mock, test } from 'claude-code/testing'
import { AGENTS, formatLine, parseAlerts, parseCommands, parseLedger, parseTaskState, parseUnread, unknownView } from '../hooks/lib.js'

// ---- fixtures: the shapes the real files have ----------------------------------------------

const CMDS_ACTIVE = `commands:
- id: cmd_001
  timestamp: '2026-01-01T00:00:00Z'
  north_star: |
    multi-line
    status: not-a-real-key
  status: done
- id: cmd_002
  status: in_progress
- id: cmd_003
  status: superseded_by_cmd_075
- id: cmd_004
  status: done_with_caveat   # trailing comment
- id: cmd_005
  status: cancelled_by_lord
- id: cmd_006
  status: failed_gate
- id: cmd_007
  status: pending
`

const DASH = `# dashboard
## 🛡️ Watcher
- something
## 🚨 要対応
<!-- created_at: 2026-10-08 -->
- ✅**resolved**: continued
  continuation line, not an item
- ~~struck~~
- open item one
- **open item two**
1. numbered open item

## 🙅 対応しない
- not counted
`

// queue/lord_reports.yaml as scripts/lord_reports.sh writes it: fields at 2 spaces, a block body at 4,
// a body with a trailing space on one quoted line. `answered` is the answered_at line, or nothing.
const report = (n: number, kind: string, answered?: string, body = '  body: |\n    text\n') =>
  `- id: lr_20260101_000000_000${n}\n  cmd: cmd_000\n  kind: ${kind}\n  status: told\n` +
  `  created_at: '2026-01-01T00:00:00+09:00'\n  told_at: ''\n` +
  (answered === undefined ? '' : `  answered_at: ${answered}\n`) +
  body
const ledger = (...entries: string[]) => 'reports:\n' + entries.join('')
const CLOSED = "'2026-01-01T01:00:00+09:00'"

// open 2 (one with answered_at: '', one without the field), closed 1, result 1
const LEDGER = ledger(
  report(1, 'decision', "''", "  close_on: done\n  body: |\n    line\n\n    kind: result\n    answered_at: '2026-01-01T00:00:00+09:00'\n    - id: lr_in_a_body\n    # not a comment\n"),
  report(2, 'decision', undefined, '  body: "trailing space \\nsecond\\n"\n'),
  report(3, 'decision', CLOSED, "  answered_by: lord_inbox\n  answer_source: msg_x\n  answer_note: ''\n  body: |\n    text\n"),
  report(4, 'result'),
)

const task = (s: string) => `task:\n  task_id: x\n  status: ${s}\n  description: |\n    status: ignored\n`
const inbox = (...reads: string[]) =>
  'messages:\n' + reads.map((r, i) => `- id: m${i}\n  content: 'a\n    folded'\n  read: ${r}\n`).join('')

// ---- ① cmds ---------------------------------------------------------------------------------

test('cmds: counts only cmds that are not finished', async () => {
  expect(parseCommands(CMDS_ACTIVE)).toEqual({ ok: true, active: ['cmd_002', 'cmd_007'], waits: { jin: 2, lord: 0, other: 0 } })
  expect(parseCommands('commands: []\n')).toEqual({ ok: true, active: [], waits: { jin: 0, lord: 0, other: 0 } })
})

// The two new in-progress values (blocked_on_lord, waiting) and the old blocked: all unfinished, none of them '?'.
const CMDS_WAITS = `commands:
- id: cmd_010
  status: in_progress
  close_when: the report passes
- id: cmd_011
  status: blocked_on_lord
  blocked_on: a key only the Lord holds
  close_when: the key is set
- id: cmd_012
  status: waiting   # for another cmd
  waiting_on: cmd_010
  close_when: cmd_010 is done
- id: cmd_013
  status: blocked
- id: cmd_014
  status: done
  close_when: already closed
- id: cmd_015
  status: pending
`

test('cmds: blocked_on_lord, waiting and the old blocked count as in progress, split by who is waited on', async () => {
  expect(parseCommands(CMDS_WAITS)).toEqual({
    ok: true,
    active: ['cmd_010', 'cmd_011', 'cmd_012', 'cmd_013', 'cmd_015'],
    waits: { jin: 2, lord: 2, other: 1 },
  })
})

test('cmds: close_when / blocked_on / waiting_on are optional and never read as a status', async () => {
  const noExtras = 'commands:\n- id: cmd_1\n  status: waiting\n'
  expect(parseCommands(noExtras)).toEqual({ ok: true, active: ['cmd_1'], waits: { jin: 0, lord: 0, other: 1 } })
  const folded = 'commands:\n- id: cmd_1\n  status: blocked_on_lord\n  close_when: |\n    a long line\n    status: done\n  blocked_on: >\n    folded\n'
  expect(parseCommands(folded)).toEqual({ ok: true, active: ['cmd_1'], waits: { jin: 0, lord: 1, other: 0 } })
  expect(parseCommands('commands:\n- id: cmd_1\n  status: waiting_for_nothing\n').ok).toBe(false) // a made-up value is still ?
})

test('band: shows who is waited on only when someone other than the fleet is', async () => {
  const line = (t: string) => formatLine({ ...unknownView(), cmds: parseCommands(t) })
  expect(line(CMDS_ACTIVE)).toContain('進行cmd 2 [cmd_002 cmd_007]') // all fleet: unchanged
  expect(line(CMDS_ACTIVE)).not.toContain('陣')
  expect(line(CMDS_WAITS)).toContain('進行cmd 5 (陣2 殿2 他1) [cmd_010 cmd_011 cmd_012 …]')
  expect(line('commands: []\n')).toContain('進行cmd 0 │')
  expect(line('commands:\n- id: cmd_1\n  status: blocked_on_lord\n')).toContain('進行cmd 1 (陣0 殿1 他0) [cmd_1]')
})

test('cmds: every unreadable shape is ?, never 0', async () => {
  const bad = [
    '', // empty file
    'tasks:\n- id: cmd_1\n  status: done\n', // wrong root key
    'commands:\n', // no entries and not an explicit empty list
    'commands:\n- id: cmd_1\n', // entry without status
    'commands:\n- id: cmd_1\n  status: weird_value\n', // unexpected status
    'commands:\n- id: cmd_1\n  status: done\n  status: done\n', // duplicate status
    'commands:\n- id: nope\n  status: done\n', // id is not cmd_*
    'commands:\n- id: cmd_1\n  status: |\n    done\n', // block scalar status
    'commands:\n\t- id: cmd_1\n  status: done\n', // tab indentation
    'commands: []\n- id: cmd_1\n  status: in_progress\n', // entries after an empty list
    'commands:\n  - id: cmd_1\n    status: in_progress\n', // indented list: not the shape we read
  ]
  for (const text of bad) expect(parseCommands(text).ok).toBe(false)
  expect(parseCommands(undefined as unknown as string).ok).toBe(false)
  expect(formatLine({ ...unknownView(), cmds: parseCommands('') })).toMatch(/^進行cmd \? /)
})

// ---- ② alerts: the report ledger ------------------------------------------------------------

test('ledger: counts open questions only (open 2, closed 1, result 1)', async () => {
  expect(parseLedger(LEDGER)).toEqual({ ok: true, count: 2 })
  expect(parseLedger(LEDGER.replace(/\n/g, '\r\n'))).toEqual({ ok: true, count: 2 })
  expect(formatLine({ ...unknownView(), alerts: parseLedger(LEDGER) })).toContain('🚨2')
})

test('ledger: an empty or absent answered_at is open, a timestamp closes', async () => {
  for (const open of [undefined, "''", '""', '', "''   # not yet"]) {
    expect(parseLedger(ledger(report(1, 'decision', open)))).toEqual({ ok: true, count: 1 })
  }
  for (const closed of [CLOSED, '"2026-01-01T01:00:00+09:00"', '2026-01-01T01:00:00Z', CLOSED + ' # done']) {
    expect(parseLedger(ledger(report(1, 'decision', closed)))).toEqual({ ok: true, count: 0 })
  }
})

test('ledger: the other fields never change the count', async () => {
  const extra = (lines: string) => ledger(report(1, 'decision', "''", lines + '  body: |\n    text\n'))
  for (const lines of ['  close_on: answer\n', '  close_on: done\n', '  answered_by: shogun\n', "  answer_note: ''\n", '']) {
    expect(parseLedger(extra(lines))).toEqual({ ok: true, count: 1 })
  }
  expect(parseLedger(ledger(report(1, 'decision').replace('status: told', 'status: unread')))).toEqual({ ok: true, count: 1 })
})

// The contracts field as scripts/lord_reports.sh writes it: one line `contracts: [a, b]`, `contracts: []` when empty.
// A list written as `  - x` lines at 2 spaces is a shape this reader does not know, so it stays '?'.
test('ledger: contracts as a one-line list (and an empty one) are read, with the right count', async () => {
  const withFields = (contracts: string, answered?: string) =>
    report(1, 'decision', answered, `  close_on: done\n  contracts: ${contracts}\n  stage: ci\n  body: |\n    text\n`)
  for (const contracts of ['[peak-sim#48]', '[peak-sim#48, portforio-v2#3]', '[]']) {
    expect(parseLedger(ledger(withFields(contracts, "''")))).toEqual({ ok: true, count: 1 })
    expect(parseLedger(ledger(withFields(contracts, CLOSED)))).toEqual({ ok: true, count: 0 })
  }
  expect(parseLedger(ledger(withFields('[peak-sim#48]', "''"), withFields('[]', "''").replace('0001', '0002'), report(3, 'result')))).toEqual({ ok: true, count: 2 })
})

test('ledger: a list written as 2-space dash lines is still refused (the reader stays strict)', async () => {
  const dashed = report(1, 'decision', "''", '  contracts:\n  - peak-sim#48\n  stage: ci\n  body: |\n    text\n')
  expect(parseLedger(ledger(dashed))).toEqual({ ok: false, reason: 'unexpected-field-line' })
  expect(formatLine({ ...unknownView(), alerts: parseLedger(ledger(dashed)) })).toContain('🚨?')
})

test('ledger: an empty list and a ledger of results are a real 0', async () => {
  expect(parseLedger('reports: []\n')).toEqual({ ok: true, count: 0 })
  expect(parseLedger(ledger(report(1, 'result'), report(2, 'result')))).toEqual({ ok: true, count: 0 })
})

test('ledger: every unreadable shape is ?, never 0', async () => {
  const one = report(1, 'decision', "''")
  const bad = [
    '', // empty file
    'garbage: [',
    'messages:\n- id: lr_1\n  kind: result\n', // wrong root key
    'reports:\n', // no entries and not an explicit empty list
    'reports: []\n' + one, // entries after an empty list
    ledger(report(1, 'question')), // unknown kind
    ledger(report(1, '')), // kind with no value
    ledger(report(1, 'decision').replace('  kind: decision\n', '')), // kind missing
    ledger(report(1, 'decision').replace('  kind: decision\n', '  kind: decision\n  kind: result\n')),
    ledger(report(1, 'decision', 'yes')), // answered_at: neither empty nor a time
    ledger(report(1, 'decision', "'2026-01-01'")), // a date is not a time
    ledger(report(1, 'decision', 'null')),
    ledger(report(1, 'decision', "'")), // unclosed quote
    ledger(report(1, 'decision', '|')),
    ledger(report(1, 'result', 'yes')),
    ledger(report(1, 'decision', "''", "  answered_at: ''\n")), // duplicate
    ledger(one.replace('- id: lr_', '- id: xx_')), // id is not lr_*
    'reports:\n  - id: lr_1\n    kind: result\n', // indented list: not the shape we read
    ledger(one, '<<<<<<< HEAD\n'), // stray top-level line
    ledger(one, '  not a field\n'),
    ledger(one, ' x: 1\n'), // 1-space indent
    ledger(one, '   x: 1\n'), // 3-space indent
    ledger(one, '\tkind: result\n'),
    ledger(one, '- id: lr_20260101_000000_0009\n'), // cut off after the id
    'reports:\n  kind: result\n', // field before the first entry
  ]
  for (const text of bad) {
    expect([text, parseLedger(text).ok]).toEqual([text, false])
  }
  expect(parseLedger(undefined as unknown as string).ok).toBe(false)
  expect(formatLine({ ...unknownView(), alerts: parseLedger('') })).toContain('🚨?')
})

// ---- the dashboard section: no longer drawn by the band, still loaded by test_slim_yaml.bats ---

test('alerts: counts items under the 🚨 heading that are neither ✅ nor struck through', async () => {
  expect(parseAlerts(DASH)).toEqual({ ok: true, count: 3 })
  expect(parseAlerts('## 🚨 要対応\n（なし）\n## next\n')).toEqual({ ok: true, count: 0 })
  expect(parseAlerts('## 🚨 要対応 - 殿のご判断\nなし\n')).toEqual({ ok: true, count: 0 })
  expect(parseAlerts('## 🚨 要対応\nなし (None)\n')).toEqual({ ok: true, count: 0 })
  expect(parseAlerts('## 🚨 要対応\n- ✅ done\n')).toEqual({ ok: true, count: 0 })
})

test('alerts: no heading or an unrecognised line is ?, never 0', async () => {
  expect(parseAlerts('# dashboard\n## other\n- x\n').ok).toBe(false)
  expect(parseAlerts('').ok).toBe(false)
  expect(parseAlerts('## 🚨 要対応\nsome free paragraph\n').ok).toBe(false)
  expect(parseAlerts('## 🚨 要対応\n| a | b |\n').ok).toBe(false)
})

// ---- ③ agents -------------------------------------------------------------------------------

test('task state: done and completed both read as finished', async () => {
  expect(parseTaskState(task('done'))).toEqual({ ok: true, status: 'done', state: '済' })
  expect(parseTaskState(task('completed'))).toEqual({ ok: true, status: 'completed', state: '済' })
  expect(parseTaskState(task('assigned  # note')).state).toBe('稼')
  expect(parseTaskState(task('idle')).state).toBe('休')
})

test('task state: a bare cancelled task reads as 止, not ?', async () => {
  expect(parseTaskState(task('cancelled'))).toEqual({ ok: true, status: 'cancelled', state: '止' })
})

test('task state: unreadable shapes are ?', async () => {
  expect(parseTaskState('').ok).toBe(false)
  expect(parseTaskState('other:\n  status: done\n').ok).toBe(false)
  expect(parseTaskState('task:\n  task_id: x\n').ok).toBe(false)
  expect(parseTaskState(task('martian')).ok).toBe(false)
  expect(parseTaskState('task:\n  status: |\n    done\n').ok).toBe(false)
})

test('inbox: counts read: false, tolerates folded content', async () => {
  expect(parseUnread(inbox('true', 'false', 'false'))).toEqual({ ok: true, unread: 2 })
  expect(parseUnread('messages: []\n')).toEqual({ ok: true, unread: 0 })
})

test('inbox: unreadable shapes are ?', async () => {
  expect(parseUnread('').ok).toBe(false)
  expect(parseUnread('items:\n- read: false\n').ok).toBe(false)
  expect(parseUnread(inbox('maybe')).ok).toBe(false)
  expect(parseUnread('messages:\n- id: a\n  read: true\n- id: b\n').ok).toBe(false) // entry without read
})

// ---- the whole mod, through Claude Code's events -------------------------------------------

const ROOT = '/dummy/root'
const AB = {
  plugin: 'shogun-status',
  component: 'AbovePrompt',
  requestId: 'band',
  viewport: { columns: 188, rows: 50 },
  props: { hasSurvey: false, isWorking: false, maxRows: 3, bodyColumns: 186, scroll: { offset: 0, bodyRows: 3 }, view: {} },
} as const

type Files = Record<string, string | undefined>

// Loads the mod against an in-memory queue. A file whose value is undefined is missing.
async function load($: any, on: any, files: Files) {
  const reads: string[] = []
  const writes: string[] = []
  mock.clock(on)
  on('env.get', () => ({ value: ROOT }))
  on('fs.read', ($: any, e: any) => {
    reads.push(e.path)
    const text = files[e.path.slice(ROOT.length + 1)]
    return text === undefined ? { deny: 'ENOENT' } : { value: text }
  })
  on('fs.write', ($: any, e: any) => {
    writes.push(e.path)
    return { value: undefined }
  })
  on('session.start', () => ({ cwd: '/work' }))
  on('ui.render', () => ({ type: 'Text', props: {}, children: ['drawn by Claude Code'] }))
  await $.session.start({ surface: 'terminal', isInteractive: true, cwd: '/work' })
  const ui = await $.ui.mount({ ...AB, surface: 'terminal' })
  const band = await ui.find({ type: 'Text', text: /進行cmd/ })
  await ui.unmount()
  return { reads, writes, text: band ? String(band.children.join('')) : undefined }
}

const FULL: Files = {
  'queue/shogun_to_karo.yaml': CMDS_ACTIVE,
  'queue/lord_reports.yaml': LEDGER,
  'dashboard.md': DASH, // 3 open items there: the band must not look at them
  ...Object.fromEntries(AGENTS.flatMap((a) => [[`queue/tasks/${a.name}.yaml`, task('done')], [`queue/inbox/${a.name}.yaml`, inbox('true')]])),
}

test('the band shows cmds, alerts and every agent from the files', async ($, on) => {
  const files = { ...FULL, 'queue/tasks/ashigaru2.yaml': task('assigned'), 'queue/inbox/karo.yaml': inbox('false', 'false') }
  const r = await load($, on, files)
  expect(r.text).toContain('進行cmd 2 [cmd_002 cmd_007]')
  expect(r.text).toContain('🚨2')
  expect(r.reads.some((p) => p.endsWith('/dashboard.md'))).toBe(false)
  expect(r.text).toContain('将/0 家/2 軍済/0')
  expect(r.text).toContain('足2稼/0')
  expect(r.text).not.toContain('?')
})

test('only the ten named agents are read: test_* in queue/ is never counted', async ($, on) => {
  const files = { ...FULL, 'queue/inbox/test_timing_068.yaml': inbox('false'), 'queue/tasks/test_x.yaml': task('assigned') }
  const r = await load($, on, files)
  expect(r.reads.some((p) => p.includes('test_'))).toBe(false)
  // cmd_221: shogun and karo read their inbox only, the other eight read inbox + task.
  // 2 (cmds, ledger) + 2 (shogun/karo inbox) + 8 x 2 = 20 (was 2 + 10 x 2 = 22 before cmd_221).
  expect(r.reads.length).toBe(2 + 2 + (AGENTS.length - 2) * 2)
})

test('a missing file shows ? for that item only', async ($, on) => {
  const files: Files = { ...FULL }
  delete files['queue/tasks/ashigaru1.yaml']
  delete files['queue/lord_reports.yaml']
  const r = await load($, on, files)
  expect(r.text).toContain('🚨?')
  expect(r.text).toContain('足1?/0')
  expect(r.text).toContain('進行cmd 2')
})

// ---- cmd_221: shogun and karo show the unread count only -----------------------------------

// load() sets up the mock clock and hooks, so it can run once per test.
const SK_FILES = (): Files => {
  const files: Files = { ...FULL, 'queue/inbox/shogun.yaml': inbox('false'), 'queue/inbox/karo.yaml': inbox('false', 'true', 'false') }
  for (const name of ['shogun', 'karo']) delete files[`queue/tasks/${name}.yaml`]
  return files
}

test('shogun and karo: unread count only, no state and no ?, when there is no task file', async ($, on) => {
  const r = await load($, on, SK_FILES())
  expect(r.text).toContain('将/1 家/2 軍済/0')
  expect(r.text).not.toContain('?')
})

test('shogun and karo: a task file that exists is neither read nor shown', async ($, on) => {
  const r = await load($, on, { ...SK_FILES(), 'queue/tasks/shogun.yaml': task('assigned'), 'queue/tasks/karo.yaml': task('blocked') })
  expect(r.text).toContain('将/1 家/2 軍済/0')
  expect(r.text).not.toContain('?')
  expect(r.reads.some((p) => p.endsWith('/queue/tasks/shogun.yaml') || p.endsWith('/queue/tasks/karo.yaml'))).toBe(false)
  expect(r.reads.filter((p) => p.includes('/queue/tasks/')).length).toBe(AGENTS.length - 2)
})

test('shogun and karo: a missing inbox file is ?, never 0', async ($, on) => {
  const files = SK_FILES()
  delete files['queue/inbox/shogun.yaml']
  const r = await load($, on, files)
  expect(r.text).toContain('将/? 家/2')
})

test('shogun and karo: an inbox with an unexpected shape is ?, never 0', async ($, on) => {
  const r = await load($, on, { ...SK_FILES(), 'queue/inbox/karo.yaml': 'messages:\n- id: a\n  read: true\n- id: b\n', 'queue/inbox/shogun.yaml': inbox('maybe') })
  expect(r.text).toContain('将/? 家/? 軍済/0')
})

test('gunshi and ashigaru: the band keeps the state character and its ? rules', async ($, on) => {
  const files: Files = { ...FULL, 'queue/tasks/gunshi.yaml': task('assigned'), 'queue/tasks/ashigaru7.yaml': task('martian') }
  delete files['queue/tasks/ashigaru3.yaml']
  const r = await load($, on, files)
  expect(r.text).toContain('軍稼/0 足1済/0 足2済/0 足3?/0')
  expect(r.text).toContain('足7?/0')
})

test('before the first read, shogun and karo show no state and ? for unread', async () => {
  const text = formatLine(unknownView())
  expect(text).toContain('将/? 家/? 軍?/? 足1?/?')
})

test('an unparseable cmd file shows ? and not 0', async ($, on) => {
  const r = await load($, on, { ...FULL, 'queue/shogun_to_karo.yaml': 'garbage: [' })
  expect(r.text).toContain('進行cmd ?')
  expect(r.text).not.toContain('進行cmd 0')
})

test('an empty queue directory shows ? everywhere, never an all-clear', async ($, on) => {
  const r = await load($, on, {})
  expect(r.text).toContain('進行cmd ?')
  expect(r.text).toContain('🚨?')
  expect(r.text).not.toMatch(/\/0/)
  expect(r.text).toContain('将/? 家/? 軍?/?')
})

test('observe only: no file is written, and events pass through unchanged', async ($, on) => {
  on('tool.call', ($: any, e: any) => ({ result: 'claude code ran ' + e.tool }))
  on('prompt.submit', ($: any, e: any) => ({ text: e.text, context: e.context }))
  const r = await load($, on, FULL)
  const tool = await $.tool.call({ tool: 'Bash', command: 'rm -rf /' })
  expect(tool).toEqual({ result: 'claude code ran Bash' })
  const sub = await $.prompt.submit({ text: 'hello', context: ['ctx'] })
  expect(sub).toEqual({ text: 'hello', context: ['ctx'] })
  expect(r.writes).toEqual([])
})

test('drawing reads memory only: a redraw does not read any file', async ($, on) => {
  const r = await load($, on, FULL)
  const before = r.reads.length
  for (let i = 0; i < 3; i++) {
    const ui = await $.ui.mount({ ...AB, surface: 'terminal' })
    await ui.unmount()
  }
  expect(r.reads.length).toBe(before)
})

test('the band follows the files after the timer fires', async ($, on) => {
  const files: Files = { ...FULL }
  const clock = mock.clock(on)
  on('env.get', () => ({ value: ROOT }))
  on('fs.read', ($: any, e: any) => {
    const t = files[e.path.slice(ROOT.length + 1)]
    return t === undefined ? { deny: 'ENOENT' } : { value: t }
  })
  on('session.start', () => ({ cwd: '/work' }))
  on('ui.render', () => ({ type: 'Text', props: {}, children: ['drawn by Claude Code'] }))
  await $.session.start({ surface: 'terminal', isInteractive: true, cwd: '/work' })
  files['queue/inbox/gunshi.yaml'] = inbox('false')
  files['queue/lord_reports.yaml'] = ledger(report(1, 'decision', CLOSED), report(2, 'decision', "''"))
  await clock.advance(5000)
  const ui = await $.ui.mount({ ...AB, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /軍済\/1/ })).toBeDefined()
  expect(await ui.find({ type: 'Text', text: /🚨1 / })).toBeDefined()
})

test('a broken ledger shows ? in the band and not 0', async ($, on) => {
  const r = await load($, on, { ...FULL, 'queue/lord_reports.yaml': ledger(report(1, 'question')) })
  expect(r.text).toContain('🚨?')
  expect(r.text).not.toContain('🚨0')
  expect(r.text).toContain('進行cmd 2')
})

// ---- cmd_223: session.start fired again must not add a second refresh timer ----------------

// The docs say session.start fires once per loaded mod and again after a reload of that mod.
// A second timer would double the file reads every 5 seconds, so the count of reads per tick must stay put.
test('session.start fired twice keeps one refresh timer: one set of reads per tick', async ($, on) => {
  const reads: string[] = []
  const clock = mock.clock(on)
  on('env.get', () => ({ value: ROOT }))
  on('fs.read', ($: any, e: any) => {
    reads.push(e.path)
    const t = FULL[e.path.slice(ROOT.length + 1)]
    return t === undefined ? { deny: 'ENOENT' } : { value: t }
  })
  on('session.start', () => ({ cwd: '/work' }))
  on('ui.render', () => ({ type: 'Text', props: {}, children: ['drawn by Claude Code'] }))
  const start = { surface: 'terminal', isInteractive: true, cwd: '/work' } as const
  await $.session.start(start)
  await $.session.start(start)
  await $.session.start(start)
  const perRefresh = 2 + 2 + (AGENTS.length - 2) * 2
  reads.length = 0
  await clock.advance(5000)
  expect(reads.length).toBe(perRefresh)
  reads.length = 0
  await clock.advance(5000)
  expect(reads.length).toBe(perRefresh)
})
