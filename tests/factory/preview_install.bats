#!/usr/bin/env bats
# Tests for scripts/factory/preview-install, run as an ordinary user.
#
# The tool is read-only and needs no sudo. Here the installed paths are moved
# under .work/ with --root, and the "installed" state is built by the tool itself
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
  mkdir -p "$REPO/.work/preview_install_test"
  BASE="$(mktemp -d "$REPO/.work/preview_install_test/run.XXXXXX")"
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
