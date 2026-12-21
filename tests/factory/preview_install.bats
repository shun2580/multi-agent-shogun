#!/usr/bin/env bats
# Tests for scripts/factory/preview-install, run as an ordinary user.
#
# The tool is read-only and needs no sudo. Here the installed paths are moved
# under the temporary directory of bats with --root, and the "installed" state is built by the tool itself
# (--emit writes what the install scripts would put there now), then bent to look
# like the state before the last install: three canonical files older and the
# registry copy without its schedule_expected line. The result must foretell all
# four differences and both y prompts.
#
# What this cannot show: the real root-owned files (an unreadable one is
# imitated with chmod 000 and with a directory in place of a file).
#
# Run: bats tests/factory/preview_install.bats

bats_require_minimum_version 1.5.0

setup_file() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)"
  export REPO
  TOOL="${PI_UNDER_TEST:-$REPO/scripts/factory/preview-install}"
  export TOOL
  # the per-file temporary directory of bats: bats removes it when the run ends
  BASE="$(mktemp -d "$BATS_FILE_TMPDIR/run.XXXXXX")"
  export BASE
}

# a fresh installed root that equals the canonical state
fresh_root() {
  R="$BASE/root.$BATS_TEST_NUMBER"
  mkdir -p "$R"
  "$TOOL" --root "$BASE/none.$BATS_TEST_NUMBER" --emit "$R" --agent-user alice --host box1 >/dev/null
}

# the state before the last install
old_state() {
  fresh_root
  L="$R/usr/local/lib/shogun-factory"
  printf '# old line\n' >>"$L/review-mcp"
  printf 'an older prompt\n' >>"$L/review-prompt.md"
  printf '# old gate\n' >>"$L/review_leak_gate.py"
  sed -i '/schedule_expected/d' "$R/etc/shogun-factory/projects.yaml"
}

run_tool() { run -0 "$TOOL" --root "$R" --agent-user alice --host box1 "$@"; }

@test "the state before the last install: all four differences, both scripts, two y" {
  old_state
  run_tool
  [[ "$output" == *"diffs: 4  files: review_leak_gate.py, review-mcp, review-prompt.md, projects.yaml  scripts: setup-reviewer.sh, setup-key-boundary.sh  y-prompts: 2"* ]]
  [[ "$output" == *"asks 1 y"* ]]
  [[ "$output" == *"asks 1 more y (registry copy differs)"* ]]
}

@test "the registry difference alone brings the boundary script and the second y" {
  fresh_root
  sed -i '/schedule_expected/d' "$R/etc/shogun-factory/projects.yaml"
  run_tool
  [[ "$output" == *"diffs: 1  files: projects.yaml  scripts: setup-reviewer.sh, setup-key-boundary.sh  y-prompts: 2"* ]]
}

@test "a canonical file differing alone: one script, one y" {
  fresh_root
  printf 'x\n' >>"$R/usr/local/lib/shogun-factory/review-run"
  run_tool
  [[ "$output" == *"diffs: 1  files: review-run  scripts: setup-reviewer.sh  y-prompts: 1"* ]]
  [[ "$output" == *"the boundary script is not called"* ]]
}

@test "no difference: diffs 0, y 0, exit 0" {
  fresh_root
  run_tool
  [[ "$output" == *"diffs: 0  files: -  scripts: -  y-prompts: 0"* ]]
  [[ "$output" != *"DIFFERS"* ]]
}

@test "a generated config that differs is found" {
  fresh_root
  sed -i 's/^MODEL=.*/MODEL=claude-old/' "$R/etc/shogun-factory/review-run.conf"
  run_tool
  [[ "$output" == *"diffs: 1  files: review-run.conf  scripts: setup-reviewer.sh  y-prompts: 1"* ]]
}

@test "the configs follow the agent user and host given" {
  fresh_root
  run_tool --agent-user bob
  [[ "$output" == *"diffs: 1  files: review-gh.conf"* ]]
  run -0 grep -c '^LEAK_IDENTITIES=alice,box1$' "$R/etc/shogun-factory/review-gh.conf"
  [ "$output" = 1 ]
}

@test "a file not installed yet is counted as a difference" {
  fresh_root
  rm -- "$R/usr/local/lib/shogun-factory/review-settings.json"
  run_tool
  [[ "$output" == *"new        review-settings.json"* ]]
  [[ "$output" == *"diffs: 1  files: review-settings.json"* ]]
}

@test "the installed token script is swapped too when it cannot read the project's entry" {
  fresh_root
  sed -i '/schedule_expected/d' "$R/etc/shogun-factory/projects.yaml"
  cat >"$R/usr/local/lib/shogun-factory/issue-token" <<'PY'
class Fail(Exception):
    pass
def load_registry(path):
    return []
def find_project(projects, pid):
    raise Fail("no entry")
PY
  run_tool
  [[ "$output" == *"the token script is swapped too"* ]]
  [[ "$output" == *"diffs: 2  files: issue-token, projects.yaml"* || "$output" == *"diffs: 2  files: projects.yaml, issue-token"* ]]
  [[ "$output" == *"y-prompts: 2"* ]]
}

@test "an old token script that still reads the entry is not swapped by --add-project: the re-copy line takes it" {
  fresh_root
  sed -i '/schedule_expected/d' "$R/etc/shogun-factory/projects.yaml"
  printf '# an older but working copy\n' >>"$R/usr/local/lib/shogun-factory/issue-token"
  run_tool
  [[ "$output" != *"the token script is swapped"* ]]
  [[ "$output" == *"diffs: 2  files: projects.yaml, issue-token  scripts: setup-key-boundary.sh  y-prompts: 1"* ]]
}

# ---- the boundary re-copy route (the token script)

# the installed token script is older than the canonical one but reads the registry
older_token() { printf '# an older but working copy\n' >>"$R/usr/local/lib/shogun-factory/issue-token"; }

@test "the token script differing alone: listed, with the re-copy line and its y" {
  fresh_root
  older_token
  run_tool --diff
  [[ "$output" == *"DIFFERS    issue-token              [token]"* ]]
  [[ "$output" == *"flow: first setup-key-boundary.sh '<.pem path that does not exist>'"*"asks 1 y"*"setup-reviewer.sh has nothing to copy: not needed"* ]]
  [[ "$output" == *"--- diff: issue-token (DIFFERS)"* ]]
  [[ "$output" == *"-# an older but working copy"* ]]
  [[ "$output" == *"diffs: 1  files: issue-token  scripts: setup-key-boundary.sh  y-prompts: 1"* ]]
}

@test "token, registry and a reviewer file differing: the boundary line first, then the reviewer line, two y" {
  fresh_root
  older_token
  printf '# old line\n' >>"$R/usr/local/lib/shogun-factory/review-gh"
  sed -i '/schedule_expected/d' "$R/etc/shogun-factory/projects.yaml"
  run_tool
  [[ "$output" == *"flow: first setup-key-boundary.sh"*"then setup-reviewer.sh asks 1 y"* ]]
  [[ "$output" != *"--add-project"* ]]
  [[ "$output" == *"diffs: 3  files: review-gh, projects.yaml, issue-token  scripts: setup-key-boundary.sh, setup-reviewer.sh  y-prompts: 2"* ]]
}

@test "the token script the same: no token row and no re-copy line" {
  fresh_root
  run_tool --diff
  [[ "$output" != *"issue-token"* ]]
  [[ "$output" != *"flow: first"* ]]
  [[ "$output" == *"diffs: 0  files: -  scripts: -  y-prompts: 0"* ]]
  printf 'x\n' >>"$R/usr/local/lib/shogun-factory/review-run"
  sed -i '/schedule_expected/d' "$R/etc/shogun-factory/projects.yaml"
  run_tool
  [[ "$output" != *"issue-token"* ]]
  [[ "$output" != *"flow: first"* ]]
  [[ "$output" == *"diffs: 2  files: review-run, projects.yaml  scripts: setup-reviewer.sh, setup-key-boundary.sh  y-prompts: 2"* ]]
}

@test "the re-copy line writes a missing issuer config, and leaves an existing one alone" {
  fresh_root
  older_token
  printf 'APP_ID=123\n' >>"$R/etc/shogun-factory/issue-token.conf"
  run_tool
  [[ "$output" == *"diffs: 1  files: issue-token  scripts"* ]]
  rm -- "$R/etc/shogun-factory/issue-token.conf"
  run_tool
  [[ "$output" == *"new        issue-token.conf         [boundary]"* ]]
  [[ "$output" == *"diffs: 2  files: issue-token, issue-token.conf  scripts: setup-key-boundary.sh  y-prompts: 1"* ]]
}

@test "an unreadable token script stops the run" {
  fresh_root
  chmod 000 "$R/usr/local/lib/shogun-factory/issue-token"
  run -3 "$TOOL" --root "$R" --agent-user alice --host box1
  chmod 755 "$R/usr/local/lib/shogun-factory/issue-token"
  [[ "$output" == *"STOP: cannot read (permission)"* ]]
  [[ "$output" != *"diffs:"* ]]
}

@test "the token script missing: the boundary is not installed, stop" {
  fresh_root
  rm -- "$R/usr/local/lib/shogun-factory/issue-token"
  run -2 "$TOOL" --root "$R" --agent-user alice --host box1
  [[ "$output" == *"the key boundary is not installed (no token script)"* ]]
}

@test "an unreadable file stops the run (nothing is taken as equal)" {
  fresh_root
  chmod 000 "$R/usr/local/lib/shogun-factory/review-gh"
  run -3 "$TOOL" --root "$R" --agent-user alice --host box1
  chmod 644 "$R/usr/local/lib/shogun-factory/review-gh"
  [[ "$output" == *"STOP: cannot read (permission)"* ]]
  [[ "$output" == *"unreadable: 1"* ]]
  [[ "$output" != *"diffs:"* ]]
}

@test "a path that cannot be read as a file stops the run too" {
  fresh_root
  rm -- "$R/usr/local/lib/shogun-factory/review-run"
  mkdir "$R/usr/local/lib/shogun-factory/review-run"
  run -3 "$TOOL" --root "$R" --agent-user alice --host box1
  [[ "$output" == *"STOP: cannot read"* ]]
  [[ "$output" != *"diffs:"* ]]
}

@test "the registry copy missing: the boundary is not installed, stop" {
  fresh_root
  rm -- "$R/etc/shogun-factory/projects.yaml"
  run -2 "$TOOL" --root "$R" --agent-user alice --host box1
  [[ "$output" == *"the key boundary is not installed"* ]]
}

@test "the leak-words file is never opened and never shown" {
  fresh_root
  printf 'SECRET-MARKER-VALUE\n' >"$R/etc/shogun-factory/review-leak-words.txt"
  chmod 000 "$R/etc/shogun-factory/review-leak-words.txt"
  run_tool --diff
  chmod 644 "$R/etc/shogun-factory/review-leak-words.txt"
  [[ "$output" == *"not compared: review-leak-words.txt"* ]]
  [[ "$output" != *"SECRET-MARKER-VALUE"* ]]
  [[ "$output" == *"diffs: 0"* ]]
}

@test "the run writes nothing under the installed root" {
  old_state
  find "$R" -type f -exec sha256sum {} + | sort >"$BASE/before.$BATS_TEST_NUMBER"
  find "$R" | sort >"$BASE/tree_before.$BATS_TEST_NUMBER"
  run_tool --diff
  find "$R" -type f -exec sha256sum {} + | sort >"$BASE/after.$BATS_TEST_NUMBER"
  find "$R" | sort >"$BASE/tree_after.$BATS_TEST_NUMBER"
  cmp "$BASE/before.$BATS_TEST_NUMBER" "$BASE/after.$BATS_TEST_NUMBER"
  cmp "$BASE/tree_before.$BATS_TEST_NUMBER" "$BASE/tree_after.$BATS_TEST_NUMBER"
}

@test "--diff prints the changed lines of the files that differ" {
  old_state
  # the line old_state removed, as the real registry has it now (its value changes over time)
  line="$(grep -m1 'schedule_expected:' "$REPO/config/projects.yaml")"
  [ -n "$line" ]
  run_tool --diff
  [[ "$output" == *"--- diff: review-mcp (DIFFERS)"* ]]
  [[ "$output" == *"-# old line"* ]]
  [[ "$output" == *"+$line"* ]]
}

# ---- the tool must follow the scripts, not a list of its own

# a copy of the tree the tool reads (scripts, sources, registry, settings)
fixture_repo() {
  F="$BASE/repo.$BATS_TEST_NUMBER"
  mkdir -p "$F/scripts/factory" "$F/scripts/githooks/common" "$F/config"
  # files only: a stray __pycache__ directory next to the scripts must not break the copy
  find "$REPO/scripts/factory" -maxdepth 1 -type f -exec cp -t "$F/scripts/factory/" {} +
  cp "$REPO/scripts/githooks/common/leak_gate.py" "$F/scripts/githooks/common/"
  cp "$REPO/config/projects.yaml" "$REPO/config/settings.yaml" "$F/config/"
}

@test "a file added to LIB_FILES in the script is picked up" {
  fresh_root
  fixture_repo
  printf 'extra\n' >"$F/scripts/factory/extra.txt"
  sed -i 's#^    "review-mcp.json|0644|scripts/factory/review-mcp.json"#&\n    "extra.txt|0644|scripts/factory/extra.txt"#' "$F/scripts/factory/setup-reviewer.sh"
  run -0 "$TOOL" --repo "$F" --root "$R" --agent-user alice --host box1
  [[ "$output" == *"new        extra.txt"* ]]
  [[ "$output" == *"diffs: 1  files: extra.txt"* ]]
}

@test "a second confirm in the boundary script is counted" {
  fresh_root
  fixture_repo
  sed -i '/schedule_expected/d' "$R/etc/shogun-factory/projects.yaml"
  # a second confirm call in run_add_project
  sed -i '/^run_add_project() {/,/^}/ s/^    confirm$/    confirm\n    confirm/' "$F/scripts/factory/setup-key-boundary.sh"
  run -0 "$TOOL" --repo "$F" --root "$R" --agent-user alice --host box1
  [[ "$output" == *"y-prompts: 3"* ]]
}

@test "a script that no longer calls the boundary script on a registry difference is refused" {
  fresh_root
  fixture_repo
  sed -i '/^apply_registry() {/,/^}/ s/--add-project/--other/' "$F/scripts/factory/setup-reviewer.sh"
  run -2 "$TOOL" --repo "$F" --root "$R" --agent-user alice --host box1
  [[ "$output" == *"no longer calls the boundary script"* ]]
}

@test "the real tree against an install built from it: no difference (the generated configs match the scripts)" {
  fresh_root
  run_tool
  [[ "$output" == *"same       review-gh.conf"* ]]
  [[ "$output" == *"same       review-run.conf"* ]]
  [[ "$output" == *"same       projects.yaml"* || "$output" == *"registry copy is the same"* ]]
}

@test "a second confirm in the boundary script's main is counted on the re-copy line" {
  fresh_root
  fixture_repo
  older_token
  sed -i '/^main() {/,/^}/ s/^    confirm$/    confirm\n    confirm/' "$F/scripts/factory/setup-key-boundary.sh"
  run -0 "$TOOL" --repo "$F" --root "$R" --agent-user alice --host box1
  [[ "$output" == *"scripts: setup-key-boundary.sh  y-prompts: 2"* ]]
}

@test "a file the boundary script newly copies is refused, not left out of the foretelling" {
  fresh_root
  fixture_repo
  sed -i '/^apply_files() {/,/^}/ s/^    say "OK 5 \$REG"$/    install -m 0644 -o root -g root "$TMP\/extra" "$EXTRA"\n&/' "$F/scripts/factory/setup-key-boundary.sh"
  run -2 "$TOOL" --repo "$F" --root "$R" --agent-user alice --host box1
  [[ "$output" == *"copies something else than this tool compares: extra -> EXTRA"* ]]
}

# ---- --add-project: the line that adds a product, and the two --check lines
#
# A registry of its own (the real one changes over time) in a copy of the tree,
# and an installed root built from it before the new product is written in.

add_fixture() {
  fixture_repo
  cat >"$F/config/projects.yaml" <<'YAML'
projects:
  - id: peak-sim
    factory: true
    remote: "https://github.com/fake-owner/fake-repo.git"
  - id: plain-site
YAML
  R="$BASE/root.$BATS_TEST_NUMBER"
  "$TOOL" --repo "$F" --root "$BASE/none.$BATS_TEST_NUMBER" --emit "$R" --agent-user alice --host box1 >/dev/null
}

register() { # id
  printf '  - id: %s\n    factory: true\n    remote: "https://github.com/fake-owner/%s.git"\n' "$1" "$1" >>"$F/config/projects.yaml"
}

add_tool() { # expected exit status, id, more arguments
  local rc="$1"
  shift
  run "-$rc" "$TOOL" --repo "$F" --root "$R" --agent-user alice --host box1 --add-project "$@"
}

TOK=/usr/local/lib/shogun-factory/issue-token

@test "--add-project: the registry copy and the sudoers lines, both scripts of the sitting, one y" {
  add_fixture
  register new-tool
  add_tool 0 new-tool
  echo "$output"
  [[ "$output" == *"flow: setup-key-boundary.sh --add-project new-tool asks 1 y; then setup-key-boundary.sh --check asks 0 y and setup-reviewer.sh --check asks 0 y"* ]]
  [[ "$output" == *"DIFFERS    projects.yaml            [registry]"* ]]
  [[ "$output" == *"DIFFERS    sudoers                  [foretold from the registry copy"* ]]
  [[ "$output" == *"+ allow: $TOK new-tool git"* ]]
  [[ "$output" == *"+ allow: $TOK new-tool gh"* ]]
  [[ "$output" != *"no longer allowed"* ]]
  [[ "$output" == *"canonical sha256 $(sha256sum <"$F/config/projects.yaml" | cut -d' ' -f1)  projects.yaml"* ]]
  [[ "$output" != *"note:"* ]]
  [[ "$output" == *"diffs: 2  files: projects.yaml, sudoers  scripts: setup-key-boundary.sh, setup-reviewer.sh  y-prompts: 1"* ]]
}

@test "--add-project: an id that is not in the registry stops, with nothing foretold" {
  add_fixture
  add_tool 2 new-tool
  [[ "$output" == *"STOP: setup-key-boundary.sh --add-project new-tool would stop before its y: config/projects.yaml: project 'new-tool' is not in the registry"* ]]
  [[ "$output" == *"there is no line to hand over"* ]]
  [[ "$output" != *"diffs:"* ]]
  [[ "$output" != *"flow:"* ]]
}

@test "--add-project: an entry that cannot be issued for stops the same way" {
  add_fixture
  add_tool 2 plain-site
  [[ "$output" == *"STOP: "*"project 'plain-site' is not a factory project"* ]]
  [[ "$output" != *"diffs:"* ]]
  printf '  - id: no-remote\n    factory: true\n' >>"$F/config/projects.yaml"
  add_tool 2 no-remote
  [[ "$output" == *"STOP: "*"no-remote"* ]]
  [[ "$output" != *"diffs:"* ]]
}

@test "--add-project: another product that would be allowed too stops before the y" {
  add_fixture
  register new-tool
  register stray-tool
  add_tool 2 new-tool
  [[ "$output" == *"STOP: "*"would newly allow more than new-tool: stray-tool:git, stray-tool:gh"* ]]
  [[ "$output" != *"diffs:"* ]]
}

@test "--add-project: nothing differs, no extra rows" {
  add_fixture
  add_tool 0 peak-sim
  echo "$output"
  [[ "$output" == *"same       projects.yaml            [registry]"* ]]
  [[ "$output" != *"DIFFERS"* ]]
  [[ "$output" != *"sudoers                  "* ]]
  [[ "$output" != *"allow:"* ]]
  [[ "$output" != *"note:"* ]]
  [[ "$output" != *"STOP:"* ]]
  [[ "$output" == *"diffs: 0  files: -  scripts: -  y-prompts: 0"* ]]
}

@test "--add-project: a registry difference that changes no call leaves sudoers out" {
  add_fixture
  printf '    name: "a plain site"\n' >>"$F/config/projects.yaml"
  add_tool 0 peak-sim
  [[ "$output" != *"sudoers                  "* ]]
  [[ "$output" == *"diffs: 1  files: projects.yaml  scripts: setup-key-boundary.sh, setup-reviewer.sh  y-prompts: 1"* ]]
}

@test "--add-project: a product taken out of the registry is foretold as no longer allowed" {
  add_fixture
  register new-tool
  "$TOOL" --repo "$F" --root "$BASE/none.$BATS_TEST_NUMBER" --emit "$R" --agent-user alice --host box1 >/dev/null
  sed -i '/^  - id: new-tool$/,$d' "$F/config/projects.yaml"
  add_tool 0 peak-sim
  [[ "$output" == *"- no longer allowed: $TOK new-tool git"* ]]
  [[ "$output" == *"diffs: 2  files: projects.yaml, sudoers"* ]]
}

@test "--add-project: an installed token script that cannot read the new entry is swapped by the same line" {
  add_fixture
  register new-tool
  cat >>"$R$TOK" <<'PY'

_find_project = find_project
def find_project(projects, project_id, profile=None):
    if project_id == "new-tool":
        fail("an old script cannot read this entry")
    return _find_project(projects, project_id, profile)
PY
  add_tool 0 new-tool --diff
  echo "$output"
  [[ "$output" == *"the token script is swapped too (the installed one cannot read the new-tool entry)"* ]]
  [[ "$output" == *"DIFFERS    issue-token              [token]"* ]]
  [[ "$output" == *"--- diff: issue-token (DIFFERS)"* ]]
  [[ "$output" == *"--- diff: projects.yaml (DIFFERS)"* ]]
  [[ "$output" == *"diffs: 3  files: issue-token, projects.yaml, sudoers  scripts: setup-key-boundary.sh, setup-reviewer.sh  y-prompts: 1"* ]]
}

@test "--add-project: a token script this line leaves in place, and a reviewer file its --check will fail on, are named" {
  add_fixture
  register new-tool
  older_token
  printf '# old line\n' >>"$R/usr/local/lib/shogun-factory/review-gh"
  add_tool 0 new-tool
  echo "$output"
  [[ "$output" == *"note: issue-token differs from the canonical one and this line does not replace it"* ]]
  [[ "$output" == *"note: setup-reviewer.sh --check will FAIL, these lines do not copy: review-gh ("* ]]
  [[ "$output" == *"diffs: 2  files: projects.yaml, sudoers  scripts"* ]]
}

@test "--add-project: an unreadable file or a missing boundary stops the run" {
  add_fixture
  register new-tool
  chmod 000 "$R/usr/local/lib/shogun-factory/review-gh"
  add_tool 3 new-tool
  chmod 755 "$R/usr/local/lib/shogun-factory/review-gh"
  [[ "$output" == *"STOP: cannot read (permission)"* ]]
  [[ "$output" != *"diffs:"* ]]
  chmod 000 "$R$TOK"
  add_tool 3 new-tool
  chmod 755 "$R$TOK"
  [[ "$output" == *"STOP: cannot read (permission)"* ]]
  rm -- "$R/etc/shogun-factory/issue-token.conf"
  add_tool 2 new-tool
  [[ "$output" == *"STOP: the key boundary is not installed"* ]]
  [[ "$output" != *"diffs:"* ]]
}

@test "--add-project follows the script: a second confirm is counted, a new copy line is refused" {
  add_fixture
  register new-tool
  sed -i '/^run_add_project() {/,/^}/ s/^    confirm$/    confirm\n    confirm/' "$F/scripts/factory/setup-key-boundary.sh"
  add_tool 0 new-tool
  [[ "$output" == *"y-prompts: 2"* ]]
  sed -i '/^apply_registry_add() {/,/^}/ s/^    say "OK \$1 \$REG"$/    install -m 0644 -o root -g root "$TMP\/extra" "$EXTRA"\n&/' "$F/scripts/factory/setup-key-boundary.sh"
  add_tool 2 new-tool
  [[ "$output" == *"--add-project copies something else than this tool compares: extra -> EXTRA"* ]]
}

@test "--add-project writes nothing under the installed root or the tree, and does not go with --emit" {
  add_fixture
  register new-tool
  find "$R" "$F" -type f -exec sha256sum {} + | sort >"$BASE/before.$BATS_TEST_NUMBER"
  find "$R" "$F" | sort >"$BASE/tree_before.$BATS_TEST_NUMBER"
  add_tool 0 new-tool --diff
  find "$R" "$F" -type f -exec sha256sum {} + | sort >"$BASE/after.$BATS_TEST_NUMBER"
  find "$R" "$F" | sort >"$BASE/tree_after.$BATS_TEST_NUMBER"
  cmp "$BASE/before.$BATS_TEST_NUMBER" "$BASE/after.$BATS_TEST_NUMBER"
  cmp "$BASE/tree_before.$BATS_TEST_NUMBER" "$BASE/tree_after.$BATS_TEST_NUMBER"
  add_tool 2 new-tool --emit "$BASE/emit.$BATS_TEST_NUMBER"
  [[ "$output" == *"cannot be used together"* ]]
  [ ! -e "$BASE/emit.$BATS_TEST_NUMBER" ]
}
