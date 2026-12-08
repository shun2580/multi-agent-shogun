// shogun-status: pure parsing and formatting. No I/O here, so every function is testable on plain strings.
//
// Rule for every parser: when the file does not have the shape we expect, return { ok: false }
// and let the display show '?'. Never fall back to 0 - a silent 0 looks like "all clear".

// The only agents the display counts. Names such as test_* in queue/inbox are never looked at.
// task: false = the agent has no queue/tasks/<name>.yaml (shogun and karo issue tasks, they do not receive them),
// so its task file is not read and no state character is shown - only the unread count.
export const AGENTS = [
  { name: 'shogun', label: '将', task: false },
  { name: 'karo', label: '家', task: false },
  { name: 'gunshi', label: '軍' },
  { name: 'ashigaru1', label: '足1' },
  { name: 'ashigaru2', label: '足2' },
  { name: 'ashigaru3', label: '足3' },
  { name: 'ashigaru4', label: '足4' },
  { name: 'ashigaru5', label: '足5' },
  { name: 'ashigaru6', label: '足6' },
  { name: 'ashigaru7', label: '足7' },
]

// cmd status values that mean "finished". Everything else must be a known in-progress value, or the item is '?'.
const CMD_TERMINAL = /^(done|done_with_caveat|(superseded|cancelled|failed)_\S+)$/
// Whose move each in-progress value waits on: jin = the fleet can work on it, lord = the Lord or the screen's Claude, other = another cmd, CI, ...
// 'blocked' is the old name for blocked_on_lord and stays readable. Every one of these counts as in progress (not finished).
const CMD_WAIT = {
  pending: 'jin',
  in_progress: 'jin',
  assigned: 'jin',
  blocked: 'lord',
  blocked_on_lord: 'lord',
  waiting: 'other',
}
const CMD_ACTIVE = new Set(Object.keys(CMD_WAIT))

// task status -> one-character state shown in the band
const TASK_STATE = {
  assigned: '稼',
  in_progress: '稼',
  blocked: '塞',
  pending: '待',
  idle: '休',
  done: '済',
  completed: '済',
  failed: '失',
  cancelled: '止',
}

// A scalar after "key:" - strip a trailing " # comment" and surrounding quotes. null when it is not a plain one-line scalar.
function scalar(raw) {
  let v = raw.trim()
  const hash = v.search(/\s#/)
  if (hash >= 0) v = v.slice(0, hash).trim()
  const q = v.match(/^(['"])(.*)\1$/)
  if (q) v = q[2]
  if (v === '' || /^[|>\[{&*!%@`]/.test(v) || /^['"]/.test(v)) return null
  return v
}

function lines(text) {
  if (typeof text !== 'string') return null
  return text.replace(/\r\n/g, '\n').split('\n')
}

// ① queue/shogun_to_karo.yaml -> ids of cmds that are not finished, and how many of them wait on the fleet / the Lord / something else
// Other keys of an entry (close_when, blocked_on, waiting_on, ...) are not read: only the 2-space `status:` line is.
export function parseCommands(text) {
  const ls = lines(text)
  if (!ls) return { ok: false, reason: 'not-text' }
  let sawRoot = false
  let empty = false
  const entries = []
  for (const line of ls) {
    if (line.trim() === '' || /^\s*#/.test(line) || line === '---') continue
    if (/\t/.test(line.match(/^\s*/)[0])) return { ok: false, reason: 'tab-indent' }
    if (!sawRoot) {
      if (/^commands:\s*(#.*)?$/.test(line)) { sawRoot = true; continue }
      if (/^commands:\s*\[\s*\]\s*(#.*)?$/.test(line)) { sawRoot = true; empty = true; continue }
      return { ok: false, reason: 'no-commands-key' }
    }
    if (empty) return { ok: false, reason: 'entries-after-empty-list' }
    if (line[0] !== ' ') {
      const m = line.match(/^- id:\s*(.*)$/)
      if (!m) return { ok: false, reason: 'unexpected-top-level-line' }
      const id = scalar(m[1])
      if (id === null || !/^cmd_\w+$/.test(id)) return { ok: false, reason: 'bad-id' }
      entries.push({ id, status: undefined })
      continue
    }
    if (entries.length === 0) return { ok: false, reason: 'indented-before-first-entry' }
    const sm = line.match(/^ {2}status:\s*(.*)$/)
    if (sm) {
      const cur = entries[entries.length - 1]
      if (cur.status !== undefined) return { ok: false, reason: 'duplicate-status' }
      const s = scalar(sm[1])
      if (s === null) return { ok: false, reason: 'bad-status' }
      cur.status = s
    }
  }
  if (!sawRoot) return { ok: false, reason: 'no-commands-key' }
  if (!empty && entries.length === 0) return { ok: false, reason: 'no-entries' }
  const active = []
  const waits = { jin: 0, lord: 0, other: 0 }
  for (const e of entries) {
    if (e.status === undefined) return { ok: false, reason: 'missing-status:' + e.id }
    if (CMD_TERMINAL.test(e.status)) continue
    if (CMD_ACTIVE.has(e.status)) { active.push(e.id); waits[CMD_WAIT[e.status]] += 1; continue }
    return { ok: false, reason: 'unexpected-status:' + e.id }
  }
  return { ok: true, active, waits }
}

// The value of an `answered_at:` line: '' = not answered, the timestamp = answered, null = neither.
// scalar() turns an empty string into null, so the empty forms are told apart here first.
function answeredAt(raw) {
  const v = raw.replace(/(^|\s)#.*$/, '').trim()
  if (v === '' || v === "''" || v === '""') return ''
  const s = scalar(v)
  return s !== null && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})?$/.test(s) ? s : null
}

// ② queue/lord_reports.yaml -> number of questions to the Lord that have no answer yet (the band's 🚨).
// An entry stays open while its `answered_at:` is empty or absent. Only 2-space lines are fields:
// the text of a block value is indented 4 or more, so nothing written in a report body is read.
export function parseLedger(text) {
  const ls = lines(text)
  if (!ls) return { ok: false, reason: 'not-text' }
  let sawRoot = false
  let empty = false
  const entries = []
  for (const line of ls) {
    if (line.trim() === '' || /^ {0,2}#/.test(line)) continue
    if (!sawRoot) {
      if (/^reports:\s*(#.*)?$/.test(line)) { sawRoot = true; continue }
      if (/^reports:\s*\[\s*\]\s*(#.*)?$/.test(line)) { sawRoot = true; empty = true; continue }
      return { ok: false, reason: 'no-reports-key' }
    }
    if (empty) return { ok: false, reason: 'entries-after-empty-list' }
    if (line[0] !== ' ') {
      const m = line.match(/^- id:\s*(.*)$/)
      if (!m) return { ok: false, reason: 'unexpected-top-level-line' }
      const id = scalar(m[1])
      if (id === null || !/^lr_\w+$/.test(id)) return { ok: false, reason: 'bad-id' }
      entries.push({ id, kind: undefined, answeredAt: undefined })
      continue
    }
    if (entries.length === 0) return { ok: false, reason: 'indented-before-first-entry' }
    if (/^ {4}/.test(line)) continue // inside a block value
    const field = line.match(/^ {2}([A-Za-z_]\w*):(?:\s+(.*))?$/)
    if (!field) return { ok: false, reason: 'unexpected-field-line' }
    const [, key, raw = ''] = field
    const cur = entries[entries.length - 1]
    if (key === 'kind') {
      if (cur.kind !== undefined) return { ok: false, reason: 'duplicate-kind:' + cur.id }
      const kind = scalar(raw)
      if (kind === null) return { ok: false, reason: 'bad-kind:' + cur.id }
      cur.kind = kind
    } else if (key === 'answered_at') {
      if (cur.answeredAt !== undefined) return { ok: false, reason: 'duplicate-answered-at:' + cur.id }
      const at = answeredAt(raw)
      if (at === null) return { ok: false, reason: 'bad-answered-at:' + cur.id }
      cur.answeredAt = at
    }
  }
  if (!sawRoot) return { ok: false, reason: 'no-reports-key' }
  if (!empty && entries.length === 0) return { ok: false, reason: 'no-entries' }
  let count = 0
  for (const e of entries) {
    const asksTheLord = e.kind === 'decision'
    if (!asksTheLord && e.kind !== 'result') return { ok: false, reason: 'unexpected-kind:' + e.id }
    if (asksTheLord && !e.answeredAt) count += 1
  }
  return { ok: true, count }
}

// dashboard.md '## 🚨 要対応' -> number of items that are neither ✅ nor struck through.
// The band no longer draws this. tests/unit/test_slim_yaml.bats still loads it to check the item slim_yaml.py writes.
export function parseAlerts(text) {
  const ls = lines(text)
  if (!ls) return { ok: false, reason: 'not-text' }
  const start = ls.findIndex((l) => l.startsWith('## 🚨 要対応'))
  if (start < 0) return { ok: false, reason: 'no-heading' }
  let count = 0
  let inComment = false
  for (let i = start + 1; i < ls.length; i++) {
    const line = ls[i]
    if (/^## /.test(line)) break
    if (inComment) { if (line.includes('-->')) inComment = false; continue }
    if (line.trim() === '') continue
    if (/^\s*<!--/.test(line)) { if (!line.includes('-->')) inComment = true; continue }
    if (/^\s/.test(line)) continue // continuation of an item
    const m = line.match(/^(?:[-*]|\d+\.)\s+(.*)$/)
    if (m) {
      if (!(m[1].startsWith('✅') || m[1].startsWith('~~'))) count += 1
      continue
    }
    if (/^[（(]?\s*なし(\s|[）)]|$)/.test(line)) continue // explicit "none" placeholder
    return { ok: false, reason: 'unrecognized-line' }
  }
  return { ok: true, count }
}

// ③a queue/tasks/<name>.yaml -> one-character state
export function parseTaskState(text) {
  const ls = lines(text)
  if (!ls) return { ok: false, reason: 'not-text' }
  let inTask = false
  for (const line of ls) {
    if (/^task:\s*(#.*)?$/.test(line)) { inTask = true; continue }
    if (!inTask) continue
    if (line.trim() !== '' && line[0] !== ' ' && !/^\s*#/.test(line)) break
    const m = line.match(/^ {2}status:\s*(.*)$/)
    if (!m) continue
    const s = scalar(m[1])
    if (s === null) return { ok: false, reason: 'bad-status' }
    const state = TASK_STATE[s]
    return state ? { ok: true, status: s, state } : { ok: false, reason: 'unexpected-status' }
  }
  return { ok: false, reason: 'no-status' }
}

// ③b queue/inbox/<name>.yaml -> number of entries with read: false
export function parseUnread(text) {
  const ls = lines(text)
  if (!ls) return { ok: false, reason: 'not-text' }
  let sawRoot = false
  let empty = false
  let entries = 0
  let reads = 0
  let unread = 0
  for (const line of ls) {
    if (line.trim() === '' || /^\s*#/.test(line)) continue
    if (!sawRoot) {
      if (/^messages:\s*(#.*)?$/.test(line)) { sawRoot = true; continue }
      if (/^messages:\s*\[\s*\]\s*(#.*)?$/.test(line)) { sawRoot = true; empty = true; continue }
      return { ok: false, reason: 'no-messages-key' }
    }
    if (empty) return { ok: false, reason: 'entries-after-empty-list' }
    if (line[0] === '-') {
      entries += 1
      continue
    }
    if (line[0] !== ' ') return { ok: false, reason: 'unexpected-top-level-line' }
    const m = line.match(/^ {2}read:\s*(.*)$/)
    if (m) {
      const v = scalar(m[1])
      if (v !== 'true' && v !== 'false') return { ok: false, reason: 'bad-read' }
      reads += 1
      if (v === 'false') unread += 1
    }
  }
  if (!sawRoot) return { ok: false, reason: 'no-messages-key' }
  if (reads !== entries) return { ok: false, reason: 'read-count-mismatch' }
  return { ok: true, unread }
}

// The view the band is drawn from. Before the first successful read everything is '?'.
export function unknownView() {
  return {
    cmds: { ok: false },
    alerts: { ok: false },
    // state: null = not shown for this agent (see AGENTS); otherwise '?' until the first successful read
    agents: AGENTS.map((a) => ({ label: a.label, state: a.task === false ? null : { ok: false }, inbox: { ok: false } })),
  }
}

export function formatLine(v) {
  const MAX_IDS = 3
  let cmds = '進行cmd ?'
  if (v.cmds.ok) {
    const ids = v.cmds.active
    const shown = ids.slice(0, MAX_IDS).join(' ') + (ids.length > MAX_IDS ? ' …' : '')
    // Who each in-progress cmd waits on (陣 = the fleet, 殿 = the Lord, 他 = another cmd or CI). Shown only when someone other than the fleet is waited on, so the usual band stays short.
    const w = v.cmds.waits
    const who = w && (w.lord > 0 || w.other > 0) ? ' (陣' + w.jin + ' 殿' + w.lord + ' 他' + w.other + ')' : ''
    cmds = '進行cmd ' + ids.length + who + (ids.length > 0 ? ' [' + shown + ']' : '')
  }
  const alerts = '🚨' + (v.alerts.ok ? v.alerts.count : '?')
  const agents = v.agents
    .map((a) => a.label + (a.state === null ? '' : a.state.ok ? a.state.state : '?') + '/' + (a.inbox.ok ? a.inbox.unread : '?'))
    .join(' ')
  return [cmds, alerts, agents].join(' │ ')
}
