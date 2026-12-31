#!/usr/bin/env python3
"""
YAML Slimming Utility

Removes completed/archived items from YAML queue files to maintain performance.
- For Karo: Archives completed task/report files and finished command queue entries.
- For all agents: Archives read: true messages from inbox files.
"""

import contextlib
import os
import signal
import subprocess
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

import yaml

try:
    import fcntl
except ImportError:  # then the lock directory alone, as scripts/inbox_write.sh does without flock
    fcntl = None

CANONICAL_TASKS = {f'ashigaru{i}' for i in range(1, 9)} | {'gunshi'}
CANONICAL_REPORTS = {f'ashigaru{i}_report' for i in range(1, 9)} | {'gunshi_report'}
IDLE_STUB = {'task': {'status': 'idle'}}
TOP_LEVEL_IDLE_STUB = {'status': 'idle'}
TERMINAL_STATUSES = {'done', 'cancelled', 'paused'}
# blocked is the old name of blocked_on_lord; waiting waits on another cmd / CI. All are unfinished (kept, never archived).
ACTIVE_STATUSES = {'pending', 'in_progress', 'blocked', 'blocked_on_lord', 'waiting'}
TASK_ACTIVE_STATUSES = {'idle', 'assigned', 'pending_blocked'}
INVENTORY_AGE_SECONDS = 30 * 86400


class YamlParseError(Exception):
    """Raised by load_yaml() when a file exists but is not valid YAML.

    Spec (cmd_111 Part B): "missing/empty" and "parse failure" are
    semantically distinct and MUST NOT be collapsed into the same return
    value:
      - File does not exist, or exists and parses to nothing (empty file,
        or a YAML document that is just `null`) -> normal empty state.
        load_yaml() returns {} and callers treat it as "no data yet".
      - File exists but contains invalid YAML syntax -> abnormal state.
        load_yaml() raises YamlParseError; callers MUST NOT treat this as
        "no data" (that silently disables whatever the data was gating,
        e.g. archiving stopped for weeks in cmd_110's incident).
    A key present with an empty/null value (e.g. `inbox:` with nothing
    after it) is a THIRD case: it parses successfully, so load_yaml()
    returns it as-is ({'inbox': None}). Callers reading a specific key
    are responsible for treating that key's None as "empty", e.g. via
    `data.get('inbox') or []` instead of `data.get('inbox', [])` (the
    latter only substitutes the default when the key is absent, not when
    it is present-but-None). See inventory_ntfy_inbox() for the fix.
    """


def load_yaml(filepath):
    """Load a YAML file, distinguishing empty state from parse failure.

    Returns {} if the file does not exist or is empty (normal).
    Raises YamlParseError if the file exists but fails to parse (abnormal;
    also fires the fail-loud alert: log + ntfy + dashboard.md entry).
    """
    try:
        with open(filepath, 'r', encoding='utf-8') as f:
            return yaml.safe_load(f) or {}
    except FileNotFoundError:
        return {}
    except yaml.YAMLError as e:
        alert_parse_failure(filepath, e)
        raise YamlParseError(f"Failed to parse {filepath}: {e}") from e


def save_yaml(filepath, data):
    """Safely save YAML file."""
    try:
        with open(filepath, 'w', encoding='utf-8') as f:
            yaml.dump(data, f, allow_unicode=True, sort_keys=False, default_flow_style=False)
        return True
    except Exception as e:
        print(f"Error writing {filepath}: {e}", file=sys.stderr)
        return False


def save_inbox(filepath, data):
    """Save an inbox file; an empty message list is written as a bare key.

    `messages: []` closes the list, so an entry appended to the file as plain
    text afterwards (`- id: ...`) makes the whole file unparseable. After a
    bare `messages:` line (null value) the appended entry is the first item,
    so that line is written last.

    The text goes to a temporary file beside the inbox, which then takes its
    place: an end in the middle leaves the inbox as it was (cmd_556).
    """
    temporary = None
    try:
        real = os.path.realpath(filepath)
        mode = os.stat(real).st_mode & 0o777
        # not *.yaml: readers of queue/inbox/*.yaml never see a half-written one
        handle, temporary = tempfile.mkstemp(dir=os.path.dirname(real), suffix='.tmp')
        with os.fdopen(handle, 'w', encoding='utf-8') as f:
            if data.get('messages'):
                yaml.dump(data, f, allow_unicode=True, sort_keys=False, default_flow_style=False)
            else:
                others = {key: value for key, value in data.items() if key != 'messages'}
                if others:
                    yaml.dump(others, f, allow_unicode=True, sort_keys=False, default_flow_style=False)
                f.write('messages:\n')
        os.chmod(temporary, mode)
        os.replace(temporary, real)
        return True
    except Exception as e:
        print(f"Error writing {filepath}: {e}", file=sys.stderr)
        if temporary:
            with contextlib.suppress(OSError):
                os.unlink(temporary)
        return False


def free_archive_name(archive_dir, stem):
    """<stem>.yaml, or <stem>_2.yaml and so on: two slims within a second both keep their copy."""
    path = archive_dir / f'{stem}.yaml'
    number = 1
    while path.exists():
        number += 1
        path = archive_dir / f'{stem}_{number}.yaml'
    return path


def get_timestamp():
    """Generate archive filename timestamp."""
    return datetime.now().strftime('%Y%m%d%H%M%S')


def get_queue_dir():
    override = os.environ.get('SHOGUN_QUEUE_DIR')
    if override:
        return Path(override).resolve()
    return Path(__file__).resolve().parent.parent / 'queue'


def get_ntfy_script():
    """Path to ntfy.sh. Overridable so tests don't fire real push notifications."""
    override = os.environ.get('SLIM_YAML_NTFY_SCRIPT')
    if override:
        return Path(override)
    return Path(__file__).resolve().parent / 'ntfy.sh'


def get_dashboard_path():
    """Path to dashboard.md. Follows SHOGUN_QUEUE_DIR's project root so
    tests writing to a tmp queue dir also get an isolated dashboard.md."""
    override = os.environ.get('SLIM_YAML_DASHBOARD_MD')
    if override:
        return Path(override)
    return get_queue_dir().parent / 'dashboard.md'


def _one_line(text):
    """Collapse every whitespace run, newlines included, into one space."""
    return ' '.join(str(text).split())


def _append_dashboard_alert(dashboard_path, title, body):
    """Record one list item under dashboard.md's '## 🚨 要対応' section header.

    The item is a single '- 🚨 **【title】(time)** body' line, because the
    status band (parseAlerts in mods/status/hooks/lib.js) only accepts list
    items, blank lines, comments and indented continuations in that section;
    a heading or a bare text line turns its count into '?'.

    If the section already holds an open item with the same title, only its
    time is refreshed, so a file that stays broken does not pile up items.
    An item marked as resolved no longer starts with the same prefix, so a
    new failure after that is recorded again.

    No-op (with a stderr note) if dashboard.md or the section header is
    missing, since the ntfy alert already fired and this is a
    best-effort secondary channel.
    """
    if not dashboard_path.exists():
        print(f"[alert_parse_failure] dashboard.md not found at {dashboard_path}, skipping", file=sys.stderr)
        return

    lines = dashboard_path.read_text(encoding='utf-8').splitlines(keepends=True)
    header_idx = None
    for i, line in enumerate(lines):
        if line.strip() == '## 🚨 要対応':
            header_idx = i
            break

    if header_idx is None:
        print(f"[alert_parse_failure] '## 🚨 要対応' section not found in {dashboard_path}, skipping", file=sys.stderr)
        return

    timestamp = datetime.now().strftime('%Y-%m-%d %H:%M')
    prefix = f"- 🚨 **【{_one_line(title)}】("

    for i in range(header_idx + 1, len(lines)):
        if lines[i].startswith('## '):
            break
        if not lines[i].startswith(prefix):
            continue
        _, closing, tail = lines[i][len(prefix):].partition(')')
        if closing:
            lines[i] = prefix + timestamp + closing + tail
            dashboard_path.write_text(''.join(lines), encoding='utf-8')
            return

    if not lines[header_idx].endswith('\n'):
        lines[header_idx] += '\n'
    entry = f"{prefix}{timestamp})** {_one_line(body)}\n"
    lines.insert(header_idx + 1, entry)
    dashboard_path.write_text(''.join(lines), encoding='utf-8')


def alert_parse_failure(filepath, error):
    """Fail-loud escalation for a YAML parse failure: log + ntfy + dashboard.md.

    Best-effort on the ntfy/dashboard steps (their own failures are logged,
    not raised) so a broken notification channel never masks the original
    YamlParseError load_yaml() is about to raise.
    """
    print(f"Error parsing {filepath}: {error}", file=sys.stderr)

    try:
        subprocess.run(
            ['bash', str(get_ntfy_script()), f"🚨 YAML破損検知: {filepath} のパースに失敗しました"],
            timeout=10, check=False,
        )
    except Exception as ntfy_err:
        print(f"Error invoking ntfy alert: {ntfy_err}", file=sys.stderr)

    try:
        _append_dashboard_alert(
            get_dashboard_path(),
            f"YAMLパース失敗検知: {filepath}",
            f"`load_yaml()` が `{filepath}` の読み込みに失敗しました(YAML構文エラー)。"
            f"エラー内容: {_one_line(error)}。"
            "呼び出し元は「空データ」ではなく「失敗」として処理しています(fail-loud)。"
            "手動で構文を確認し修復してください。",
        )
    except Exception as dash_err:
        print(f"Error appending dashboard alert: {dash_err}", file=sys.stderr)


def get_item_status(item):
    """Return status from current top-level YAML or legacy task.status YAML."""
    if not isinstance(item, dict):
        return ''
    if item.get('status') is not None:
        return str(item.get('status'))
    task = item.get('task')
    if isinstance(task, dict) and task.get('status') is not None:
        return str(task.get('status'))
    return ''


def uses_legacy_task_status(data):
    return isinstance(data, dict) and isinstance(data.get('task'), dict) and 'status' in data['task'] and 'status' not in data


def idle_stub_for(stem, data):
    if uses_legacy_task_status(data):
        return IDLE_STUB
    stub = dict(TOP_LEVEL_IDLE_STUB)
    if stem in CANONICAL_TASKS:
        stub['worker_id'] = stem
    return stub


def is_old_timestamp(value, now=None, age_seconds=INVENTORY_AGE_SECONDS):
    if not value:
        return False
    now = now or datetime.now().astimezone()
    text = str(value)
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return False
    if parsed.tzinfo is None:
        parsed = parsed.astimezone()
    return (now - parsed).total_seconds() >= age_seconds


def print_inventory(message):
    print(f"[INVENTORY] {message}", file=sys.stderr)


def get_active_cmd_ids():
    """Return command IDs in shogun_to_karo that are not terminal.

    Returns None (distinct from an empty set) if shogun_to_karo.yaml fails
    to parse: callers must not treat a parse failure as "no active
    commands", since that would let slim_reports() archive reports that
    actually belong to an in-progress command.
    """
    queue_dir = get_queue_dir()
    shogun_file = queue_dir / 'shogun_to_karo.yaml'
    try:
        data = load_yaml(shogun_file)
    except YamlParseError:
        return None

    key = 'commands' if 'commands' in data else 'queue'
    commands = data.get(key, []) if isinstance(data, dict) else []
    if not isinstance(commands, list):
        return set()

    active = set()
    for cmd in commands:
        if not isinstance(cmd, dict):
            continue
        if cmd.get('id') is None:
            continue
        if get_item_status(cmd) in TERMINAL_STATUSES:
            continue
        active.add(cmd.get('id'))
    return active


def inventory_commands(commands):
    unknown = []
    old_active = []
    for cmd in commands:
        if not isinstance(cmd, dict):
            continue
        status = get_item_status(cmd) or 'unknown'
        cmd_id = cmd.get('id', '<missing-id>')
        if status not in TERMINAL_STATUSES and status not in ACTIVE_STATUSES:
            unknown.append(f"{cmd_id}:{status}")
        if status in ACTIVE_STATUSES and is_old_timestamp(cmd.get('timestamp')):
            old_active.append(f"{cmd_id}:{status}:{cmd.get('timestamp')}")

    if unknown:
        print_inventory("non-canonical command status: " + ", ".join(unknown))
    if old_active:
        print_inventory("old non-terminal commands kept for human review: " + ", ".join(old_active))


def inventory_ntfy_inbox(dry_run=False):
    """Report old ntfy entries without deleting or changing them."""
    queue_dir = get_queue_dir()
    ntfy_file = queue_dir / 'ntfy_inbox.yaml'
    if not ntfy_file.exists():
        return True

    try:
        data = load_yaml(ntfy_file)
    except YamlParseError:
        print(f"Error: failed to parse {ntfy_file}", file=sys.stderr)
        return False

    # `data.get('inbox') or []` (not `data.get('inbox', [])`): the key is
    # present-but-None when the file is `inbox:` with no value (a normal
    # empty state per load_yaml()'s docstring), and `.get(k, default)`
    # only substitutes default when the key is ABSENT, not when it's None.
    entries = (data.get('inbox') or []) if isinstance(data, dict) else []
    if not isinstance(entries, list):
        print("Error: ntfy inbox is not a list", file=sys.stderr)
        return False

    old_pending = []
    old_terminal = []
    for item in entries:
        if not isinstance(item, dict):
            continue
        status = get_item_status(item) or 'unknown'
        item_id = item.get('id', '<missing-id>')
        if is_old_timestamp(item.get('timestamp')):
            if status in TERMINAL_STATUSES:
                old_terminal.append(f"{item_id}:{status}")
            else:
                old_pending.append(f"{item_id}:{status}")

    prefix = "[DRY-RUN] " if dry_run else ""
    if old_pending:
        print_inventory(prefix + "old ntfy pending/non-terminal entries kept: " + ", ".join(old_pending))
    if old_terminal:
        print_inventory(prefix + "old ntfy terminal entries available for explicit cleanup: " + ", ".join(old_terminal))
    return True


def ensure_parent_dir(path):
    path.parent.mkdir(parents=True, exist_ok=True)


def archive_taskspec(filepath, archive_path, data, dry_run=False):
    if dry_run:
        print(f"[DRY-RUN] would archive: {filepath}")
        print(f"[DRY-RUN] would write: {archive_path}")
        return True

    ensure_parent_dir(archive_path)
    if not save_yaml(archive_path, data):
        return False

    if filepath.name in archive_path.name:
        return True
    return filepath.rename(archive_path)


def slim_tasks(dry_run=False):
    queue_dir = get_queue_dir()
    tasks_dir = queue_dir / 'tasks'
    archive_dir = queue_dir / 'archive' / 'tasks'

    if not tasks_dir.exists():
        return True

    timestamp = get_timestamp()
    had_parse_failure = False
    for filepath in sorted(tasks_dir.glob('*.yaml')):
        try:
            data = load_yaml(filepath)
        except YamlParseError:
            # Skip only this file (leave it untouched) so one corrupt task
            # file doesn't block slimming for every other agent's task file.
            # alert_parse_failure() already fired; track the failure so the
            # overall run still reports non-zero.
            print_inventory(f"failed to parse task file {filepath.name}; left untouched, needs manual fix")
            had_parse_failure = True
            continue
        if not isinstance(data, dict):
            continue

        status = get_item_status(data)
        if not status:
            continue

        stem = filepath.stem
        if stem in CANONICAL_TASKS:
            if status not in TERMINAL_STATUSES:
                if status not in TASK_ACTIVE_STATUSES:
                    print_inventory(f"canonical task {filepath.name} has non-canonical status '{status}'")
                continue

            archive_path = archive_dir / f'{stem}_{timestamp}.yaml'
            if not archive_taskspec(filepath, archive_path, data, dry_run=dry_run):
                return False

            if dry_run:
                print(f"[DRY-RUN] would overwrite: {filepath} with {idle_stub_for(stem, data)}")
                continue

            if not save_yaml(filepath, idle_stub_for(stem, data)):
                return False
            continue

        if status not in TERMINAL_STATUSES:
            if status not in TASK_ACTIVE_STATUSES and status not in ACTIVE_STATUSES:
                print_inventory(f"task file {filepath.name} has non-canonical status '{status}'")
            continue

        archive_path = archive_dir / filepath.name
        if archive_path.exists():
            archive_path = archive_dir / f'{filepath.stem}_{timestamp}{filepath.suffix}'

        if dry_run:
            print(f"[DRY-RUN] would archive: {filepath}")
            print(f"[DRY-RUN] would move to: {archive_path}")
            continue

        ensure_parent_dir(archive_path)
        filepath.rename(archive_path)

    return not had_parse_failure


def slim_reports(dry_run=False):
    queue_dir = get_queue_dir()
    reports_dir = queue_dir / 'reports'
    archive_dir = queue_dir / 'archive' / 'reports'

    if not reports_dir.exists():
        return True

    active_cmd_ids = get_active_cmd_ids()
    if active_cmd_ids is None:
        # shogun_to_karo.yaml failed to parse: we cannot tell which
        # commands are active, so we cannot safely decide which reports
        # are eligible for archiving. Abort rather than risk archiving a
        # report that belongs to an in-progress command.
        print("Error: cannot determine active commands (shogun_to_karo.yaml parse failure); skipping report slimming", file=sys.stderr)
        return False
    timestamp = get_timestamp()
    had_parse_failure = False

    for filepath in sorted(reports_dir.glob('*.yaml')):
        if filepath.stem in CANONICAL_REPORTS:
            continue

        try:
            data = load_yaml(filepath)
        except YamlParseError:
            # Skip only this report file; alert_parse_failure() already
            # fired. Track the failure for a non-zero exit at the end.
            print_inventory(f"failed to parse report file {filepath.name}; left untouched, needs manual fix")
            had_parse_failure = True
            continue
        parent_cmd = data.get('parent_cmd') if isinstance(data, dict) else None
        is_active = parent_cmd in active_cmd_ids
        is_stale = (time.time() - filepath.stat().st_mtime) >= 86400

        if not is_stale:
            continue
        if is_active:
            continue

        archive_path = archive_dir / filepath.name
        if archive_path.exists():
            archive_path = archive_dir / f'{filepath.stem}_{timestamp}{filepath.suffix}'

        if dry_run:
            print(f"[DRY-RUN] would archive: {filepath}")
            print(f"[DRY-RUN] would move to: {archive_path}")
            continue

        ensure_parent_dir(archive_path)
        filepath.rename(archive_path)

    return not had_parse_failure


def _inbox_lock_timeout():
    try:
        return float(os.environ['SLIM_YAML_INBOX_LOCK_TIMEOUT'])
    except (KeyError, ValueError):
        return 5.0  # the wait of scripts/inbox_write.sh


@contextlib.contextmanager
def inbox_lock(inbox_file):
    """Hold the two locks of scripts/inbox_write.sh: the <file>.lock.d directory, then flock on <file>.lock.

    Yields False when they cannot be taken in time: the caller then leaves the file as it is.
    Order: every writer of an agent inbox takes the directory first and the flock second
    (inbox_write.sh, inbox_watcher.sh), and nothing that holds them asks for .slim_yaml.lock,
    which this script holds already. One inbox is locked at a time, so there is no cycle.
    """
    lock_file = f'{inbox_file}.lock'
    lock_dir = f'{lock_file}.d'
    deadline = time.monotonic() + _inbox_lock_timeout()

    def wait():
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.05)
        return True

    made = False
    handle = None
    try:
        while not made:
            try:
                os.mkdir(lock_dir)
                made = True
            except FileExistsError:
                if not wait():
                    break
            except OSError:
                break
        locked = made
        if made and fcntl is not None:
            try:
                handle = open(lock_file, 'a')
                while True:
                    try:
                        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        if not wait():
                            locked = False
                            break
            except OSError:
                locked = False
        yield locked
    finally:
        if handle is not None:
            handle.close()
        if made:
            try:
                os.rmdir(lock_dir)
            except OSError:
                pass


def slim_inbox(agent_id, dry_run=False):
    """Archive read: true messages from inbox file, under the same locks as its writers."""
    queue_dir = get_queue_dir()
    inbox_file = queue_dir / 'inbox' / f'{agent_id}.yaml'

    if not inbox_file.exists():
        # Inbox doesn't exist yet - that's fine
        return True

    if dry_run:  # reads only: takes no lock and creates no file
        return _slim_inbox_file(agent_id, inbox_file, queue_dir / 'archive', dry_run)

    with inbox_lock(inbox_file) as locked:
        if not locked:
            print(f"Skipped {inbox_file.name}: another writer holds its lock; left as it is", file=sys.stderr)
            return True
        return _slim_inbox_file(agent_id, inbox_file, queue_dir / 'archive', dry_run)


def _slim_inbox_file(agent_id, inbox_file, archive_dir, dry_run):
    try:
        data = load_yaml(inbox_file)
    except YamlParseError:
        print(f"Error: failed to parse {inbox_file}", file=sys.stderr)
        return False
    if not data or 'messages' not in data:
        return True

    messages = data.get('messages') or []
    if not isinstance(messages, list):
        print("Error: messages is not a list", file=sys.stderr)
        return False

    # Separate unread and archived messages
    unread = []
    archived = []

    for msg in messages:
        is_read = msg.get('read', False)
        if is_read:
            archived.append(msg)
        else:
            unread.append(msg)

    # If nothing to archive, return success without writing
    if not archived:
        return True

    archive_timestamp = get_timestamp()
    archive_file = free_archive_name(archive_dir, f'inbox_{agent_id}_{archive_timestamp}')

    if dry_run:
        print(f"[DRY-RUN] would archive: {inbox_file}")
        print(f"[DRY-RUN] would move to: {archive_file}")
        return True

    # Write archived messages to timestamped file
    archive_data = {'messages': archived}
    if not save_yaml(archive_file, archive_data):
        return False

    # Update main file with unread messages only
    data['messages'] = unread
    if not save_inbox(inbox_file, data):
        print(f"Error: Failed to update {inbox_file}, but archive was created", file=sys.stderr)
        return False

    if archived:
        print(f"Archived {len(archived)} messages from {agent_id} to {archive_file.name}", file=sys.stderr)
    return True


def slim_shugun_to_karo(dry_run=False):
    """Archive done/cancelled commands from shogun_to_karo.yaml."""
    queue_dir = get_queue_dir()
    archive_dir = queue_dir / 'archive'
    shogun_file = queue_dir / 'shogun_to_karo.yaml'

    if not shogun_file.exists():
        print(f"Warning: {shogun_file} not found", file=sys.stderr)
        return True

    try:
        data = load_yaml(shogun_file)
    except YamlParseError:
        # This is the exact site of the cmd_110 incident: silently
        # returning True here on parse failure let archiving report
        # "nothing to do" for weeks while shogun_to_karo.yaml was actually
        # broken. Fail loud instead.
        print(f"Error: failed to parse {shogun_file}", file=sys.stderr)
        return False
    # Support both 'commands' and 'queue' keys for backwards compatibility
    key = 'commands' if isinstance(data, dict) and 'commands' in data else 'queue'
    if not data or key not in data:
        return True

    queue = data.get(key, [])
    if not isinstance(queue, list):
        print("Error: queue is not a list", file=sys.stderr)
        return False

    inventory_commands(queue)

    # Separate active and archived commands
    active = []
    archived = []

    for cmd in queue:
        status = get_item_status(cmd) or 'unknown'
        if status in TERMINAL_STATUSES:
            archived.append(cmd)
        else:
            active.append(cmd)

    # If nothing to archive, return success without writing
    if not archived:
        return True

    # Write archived commands to timestamped file
    archive_timestamp = get_timestamp()
    archive_file = archive_dir / f'shogun_to_karo_{archive_timestamp}.yaml'

    if dry_run:
        print(f"[DRY-RUN] would archive {len(archived)} commands from {shogun_file}")
        print(f"[DRY-RUN] would write: {archive_file}")
        return True

    archive_data = {key: archived}
    if not save_yaml(archive_file, archive_data):
        return False

    # Update main file with active commands only
    data[key] = active
    if not save_yaml(shogun_file, data):
        print(f"Error: Failed to update {shogun_file}, but archive was created", file=sys.stderr)
        return False

    print(f"Archived {len(archived)} commands to {archive_file.name}", file=sys.stderr)
    return True


def slim_all_inboxes(dry_run=False):
    queue_dir = get_queue_dir()
    inbox_dir = queue_dir / 'inbox'
    if not inbox_dir.exists():
        return True

    for filepath in sorted(inbox_dir.glob('*.yaml')):
        agent_id = filepath.stem
        if dry_run:
            print(f"[DRY-RUN] processing inbox file: {filepath}")
        if not slim_inbox(agent_id, dry_run=dry_run):
            return False
        if dry_run:
            print(f"[DRY-RUN] finished inbox file: {filepath}")

    return True


def migration(dry_run=False):
    queue_dir = get_queue_dir()
    legacy_archive_dir = queue_dir / 'reports' / 'archive'
    if not legacy_archive_dir.exists():
        return True

    target_dir = queue_dir / 'archive' / 'reports'
    candidates = sorted(legacy_archive_dir.glob('*.yaml'))
    if not candidates:
        if not dry_run:
            legacy_archive_dir.rmdir()
        return True

    if dry_run:
        print(f"[DRY-RUN] would migrate: {len(candidates)} files")
        return True

    target_dir.mkdir(parents=True, exist_ok=True)
    for path in candidates:
        dest = target_dir / path.name
        path.rename(dest)

    if not any(legacy_archive_dir.iterdir()):
        legacy_archive_dir.rmdir()

    return True


def parse_arguments():
    args = [arg for arg in sys.argv[1:] if arg != '--dry-run']
    dry_run = '--dry-run' in sys.argv[1:]
    if len(args) < 1:
        print("Usage: slim_yaml.py <agent_id> [--dry-run]", file=sys.stderr)
        sys.exit(1)

    return args[0], dry_run


def main():
    """Main entry point."""
    agent_id, dry_run = parse_arguments()

    # A lock directory must not stay behind when this process is told to end (the panes get SIGHUP at a
    # departure): an exception runs the finally of inbox_lock(). SIGINT raises one by itself.
    for name in ('SIGTERM', 'SIGHUP'):
        number = getattr(signal, name, None)
        if number is not None:
            signal.signal(number, lambda signum, frame: sys.exit(128 + signum))

    archive_dir = get_queue_dir() / 'archive'
    if not dry_run:
        archive_dir.mkdir(parents=True, exist_ok=True)

    # Process shogun_to_karo if this is Karo
    if agent_id == 'karo':
        if not slim_shugun_to_karo(dry_run=dry_run):
            sys.exit(1)
        if not migration(dry_run):
            sys.exit(1)
        if not slim_tasks(dry_run):
            sys.exit(1)
        if not slim_reports(dry_run):
            sys.exit(1)
        if not slim_all_inboxes(dry_run):
            sys.exit(1)
        if not inventory_ntfy_inbox(dry_run=dry_run):
            sys.exit(1)

    # Process inbox for all agents
    if not slim_inbox(agent_id, dry_run):
        sys.exit(1)

    sys.exit(0)


if __name__ == '__main__':
    main()
