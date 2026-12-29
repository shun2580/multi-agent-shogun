#!/usr/bin/env bats
# Tests for scripts/factory/setup-key-boundary.sh, run as an ordinary user.
#
# Nothing here uses sudo or writes to the real /etc, /usr/local or /home/ghapp.
# SKB_TEST_ROOT (honoured only when not root) moves every installed path under
# .work/, and PATH puts one fake program in front of the commands that need
# root: useradd, passwd, getent, install, chown, stat, runuser, sudo and the
# whole-system `visudo -c`. The draft check `visudo -c -f` is the real one,
# openssl/shred/cmp/diff are real, and the installed issue-token really runs
# (against a throwaway key and a fake GitHub API on 127.0.0.1).
#
# What this cannot show: the real behaviour of useradd, runuser and sudo, and
# the real output format of `sudo -l`.

bats_require_minimum_version 1.5.0

setup_file() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)"
  export REPO
  SCRIPT="${SKB_UNDER_TEST:-$REPO/scripts/factory/setup-key-boundary.sh}"
  export SCRIPT
  # the script accepts only a test root under .work/, so the run directory lives in the one
  # .work/_tests/ directory and teardown_file removes it
  mkdir -p "$REPO/.work/_tests/setup_key_boundary_test"
  BASE="$(mktemp -d "$REPO/.work/_tests/setup_key_boundary_test/run.XXXXXX")"
  export BASE
  mkdir -p "$BASE/bin" "$BASE/api"

  openssl genrsa -out "$BASE/key.pem" 2048 2>/dev/null
  openssl genrsa -out "$BASE/key2.pem" 2048 2>/dev/null
  openssl rsa -in "$BASE/key.pem" -pubout -out "$BASE/pub.pem" 2>/dev/null
  openssl genrsa -aes256 -passout pass:x -out "$BASE/locked.pem" 2048 2>/dev/null

  : > "$BASE/api/requests.jsonl"
  echo ok > "$BASE/api/mode"
  python3 "$BATS_TEST_DIRNAME/issue_token_fake_api.py" "$BASE/api" "$BASE/pub.pem" 12345 67890 \
    > "$BASE/api/server.log" 2>&1 < /dev/null 3>&- &
  SERVER_PID=$!
  export SERVER_PID
  disown
  local i
  for i in $(seq 100); do
    [ -s "$BASE/api/port" ] && break
    sleep 0.1
  done
  API_PORT="$(cat "$BASE/api/port")"
  export API_PORT

  cat > "$BASE/bin/fakeos" <<'PY'
#!/usr/bin/python3
"""One stand-in for the commands that need root. Behaviour follows argv[0]."""
import json, os, shutil, stat as S, subprocess, sys

name = os.path.basename(sys.argv[0])
args = sys.argv[1:]
state = os.environ["FAKE_STATE"]
root = os.environ["SKB_TEST_ROOT"]

def p(n): return os.path.join(state, n)
def flag(n): return os.path.exists(p(n))
def log():
    with open(p("calls"), "a") as f: f.write(name + " " + " ".join(args) + "\n")
def owners():
    try:
        with open(p("owners.json")) as f: return json.load(f)
    except FileNotFoundError: return {}
def own(path, spec):
    o = owners(); o[os.path.abspath(path)] = spec
    with open(p("owners.json"), "w") as f: json.dump(o, f)
def owner_of(path): return owners().get(os.path.abspath(path), "root:root")
def users():
    with open(p("passwd")) as f: return {l.split(":")[0]: l.rstrip("\n") for l in f if l.strip()}

def may(user, flagch, path):
    """test -r/-w/-x for `user`: simulated under the test root, real outside."""
    path = os.path.abspath(path)
    bit = {"r": 4, "w": 2, "x": 1}[flagch]
    if not path.startswith(root + "/"):
        return os.access(path, {4: os.R_OK, 2: os.W_OK, 1: os.X_OK}[bit])
    def perm(q, b):
        st = os.stat(q); u, g = owner_of(q).split(":")
        shift = 6 if u == user else 3 if g == user else 0
        return bool((S.S_IMODE(st.st_mode) >> shift) & b)
    q = os.path.dirname(path)
    while q != root:
        if not perm(q, 1): return False
        q = os.path.dirname(q)
    return os.path.exists(path) and perm(path, bit)

def allowed_lines():
    try:
        with open(root + "/etc/sudoers.d/shogun-factory") as f: text = f.read()
    except FileNotFoundError: return []
    text = text.replace("\\\n", " ")
    for l in text.splitlines():
        if l.startswith("Cmnd_Alias"):
            return [" ".join(c.split()) for c in l.split("=", 1)[1].split(",")]
    return []

def run_issue_token(cmdargs):
    """Run the INSTALLED issue-token, with its fixed config path moved under root."""
    with open(root + "/usr/local/lib/shogun-factory/issue-token") as f: src = f.read()
    with open(root + "/etc/shogun-factory/issue-token.conf") as f: conf = f.read()
    conf = conf.replace("=/home/", "=%s/home/" % root).replace("=/etc/", "=%s/etc/" % root)
    conf = conf.replace("API_BASE=https://api.github.com", "API_BASE=http://127.0.0.1:" + os.environ["API_PORT"])
    with open(p("conf"), "w") as f: f.write(conf)
    lines = ['CONF_PATH = "%s"' % p("conf") if l.startswith("CONF_PATH = ") else l for l in src.split("\n")]
    with open(p("issue-token"), "w") as f: f.write("\n".join(lines))
    os.execv("/usr/bin/python3", ["python3", "-I", p("issue-token")] + cmdargs)

if name == "getent":
    line = users().get(args[1])
    if not line: sys.exit(2)
    print(line)
elif name == "useradd":
    log()
    user = args[-1]
    if user in users(): sys.exit(9)
    home = args[args.index("--home-dir") + 1]
    shell = args[args.index("--shell") + 1]
    with open(p("passwd"), "a") as f: f.write("%s:x:998:998::%s:%s\n" % (user, home, shell))
    os.makedirs(home); os.chmod(home, 0o750); own(home, "%s:%s" % (user, user))
elif name == "passwd":
    log()
elif name == "chown":
    log(); own(args[1], args[0])
elif name == "install":
    log()
    mode, u, g, isdir, rest = 0o755, "root", "root", False, []
    it = iter(args)
    for a in it:
        if a == "-d": isdir = True
        elif a == "-m": mode = int(next(it), 8)
        elif a == "-o": u = next(it)
        elif a == "-g": g = next(it)
        elif a != "--": rest.append(a)
    dst = rest[-1]
    if flag("install_fail") and dst.endswith(open(p("install_fail")).read().strip()):
        sys.stderr.write("install: simulated failure\n"); sys.exit(1)
    if flag("install_fail_from") and rest[0].endswith(open(p("install_fail_from")).read().strip()):
        sys.stderr.write("install: simulated failure\n"); sys.exit(1)
    if flag("install_fail_once") and dst.endswith(open(p("install_fail_once")).read().strip()):
        os.unlink(p("install_fail_once"))
        if os.path.lexists(dst): os.unlink(dst)  # a failure that already lost the old file
        sys.stderr.write("install: simulated failure\n"); sys.exit(1)
    if isdir:
        os.makedirs(dst, exist_ok=True)
    else:
        if os.path.lexists(dst): os.unlink(dst)
        shutil.copyfile(rest[0], dst)
    os.chmod(dst, mode); own(dst, "%s:%s" % (u, g))
elif name == "stat":
    if "-c" in args and "%U" in args[args.index("-c") + 1]:
        fmt, path = args[args.index("-c") + 1], args[-1]
        try: st = os.stat(path)
        except OSError: sys.exit(1)
        u, g = owner_of(path).split(":")
        print(fmt.replace("%a", "%o" % S.S_IMODE(st.st_mode)).replace("%U", u).replace("%G", g))
    else:
        os.execv("/usr/bin/stat", ["stat"] + args)
elif name == "visudo":
    log()
    if "-f" in args:
        if flag("visudo_draft_fail"): sys.stderr.write("syntax error (simulated)\n"); sys.exit(1)
        os.execv("/usr/sbin/visudo", ["visudo"] + args)
    if flag("lock_sudoers_dir"): os.chmod(root + "/etc/sudoers.d", 0o555)  # nothing can be removed
    if flag("visudo_full_fail"): sys.stderr.write("syntax error (simulated)\n"); sys.exit(1)
    print("sudoers: parsed OK (simulated)")
elif name == "runuser":
    assert args[0] == "-u" and args[2] == "--", args
    user, cmd = args[1], args[3:]
    log()
    if flag("runuser_broken"): sys.stderr.write("runuser: simulated failure\n"); sys.exit(126)
    if flag("user_cannot_read"):  # a file root could read but this user cannot
        secret = open(p("user_cannot_read")).read().strip()
        if secret in cmd and (cmd[0] in ("cat", "openssl") or cmd[:2] == ["test", "-r"]):
            sys.exit(1)
    if cmd[0] == "test":
        sys.exit(0 if may(user, cmd[1][1], cmd[2]) else 1)
    os.environ["FAKE_AS"] = user
    if cmd[0] == "sudo": cmd = [os.path.join(os.path.dirname(os.path.abspath(sys.argv[0])), "sudo")] + cmd[1:]
    os.execvp(cmd[0], cmd)
elif name == "sudo":
    log()
    if "-l" in args:
        user = args[args.index("-U") + 1]
        if flag("sudo_gnu"):  # the layout of the original sudo, with wrapped lines
            print("Matching Defaults entries for %s on testhost:\n    env_reset, mail_badpass\n" % user)
            print("Runas and Command-specific defaults for %s:\n    Defaults!/usr/local/lib/shogun-factory/issue-token !setenv\n" % user)
            print("User %s may run the following commands on testhost:\n    (ALL : ALL) ALL" % user)
            a = allowed_lines()
            print("    (ghapp) NOPASSWD: " + ",\n        ".join(a))
            if flag("sudo_extra"): print(open(p("sudo_extra")).read().rstrip("\n"))
            sys.exit(0)
        print("User %s may run the following commands on testhost:" % user)
        print("    (ALL : ALL) ALL")
        a = allowed_lines()
        if a: print("    (ghapp) NOPASSWD: " + ", ".join(a))
        if flag("sudo_extra"): print(open(p("sudo_extra")).read().rstrip("\n"))
        sys.exit(0)
    runas, rest = "root", list(args)
    while rest and rest[0].startswith("-"):
        a = rest.pop(0)
        if a == "-u": runas = rest.pop(0)
    env = False
    while rest and "=" in rest[0]: rest.pop(0); env = True
    ok = not env and runas == "ghapp" and " ".join(rest) in allowed_lines()
    if flag("sudo_open"):
        if rest[0].endswith("issue-token"): run_issue_token(rest[1:])
        sys.exit(0)
    if not ok:
        sys.stderr.write("sudo: interactive authentication is required\n"); sys.exit(1)
    run_issue_token(rest[1:])
else:
    sys.exit("unknown fake: " + name)
PY
  chmod 755 "$BASE/bin/fakeos"
  local c
  for c in getent useradd passwd chown install stat visudo runuser sudo; do
    ln -s fakeos "$BASE/bin/$c"
  done
}

teardown_file() {
  touch "$BASE/api/stop"
  # the fake api polls for the stop file every 0.2 s: wait until it has exited before removing the dir
  local i
  for i in $(seq 50); do
    ps -p "$SERVER_PID" > /dev/null 2>&1 || break
    sleep 0.2
  done
  if ps -p "$SERVER_PID" > /dev/null 2>&1; then
    echo "fake api (pid $SERVER_PID) did not stop; leaving $BASE in place" >&3
    return 0
  fi
  case "$BASE" in
    "$REPO"/.work/_tests/setup_key_boundary_test/run.*) rm -rf -- "${BASE:?}" ;;
  esac
}

# a fresh fake machine and a fresh copy of the repository files per test
setup() {
  T="$(mktemp -d "$BASE/t.XXXXXX")"
  export T
  export SKB_TEST_ROOT="$T/root" FAKE_STATE="$T/state" SUDO_USER=tester
  R="$SKB_TEST_ROOT"
  FR="$T/repo"
  mkdir -p "$R/etc/sudoers.d" "$R/usr/local/lib" "$R/home" "$FAKE_STATE" "$T/dl" \
    "$FR/scripts/factory" "$FR/config"
  chmod 755 "$R" "$R/etc" "$R/etc/sudoers.d" "$R/usr" "$R/usr/local" "$R/usr/local/lib" "$R/home"
  echo "tester:x:1000:1000::/home/tester:/bin/bash" > "$FAKE_STATE/passwd"
  cp "$SCRIPT" "$FR/scripts/factory/setup-key-boundary.sh"
  cp "$REPO/scripts/factory/issue-token" "$FR/scripts/factory/issue-token"
  cat > "$FR/config/projects.yaml" <<'YAML'
projects:
  - id: peak-sim
    factory: true
    remote: "https://github.com/fake-owner/fake-repo.git"
YAML
  S="$FR/scripts/factory/setup-key-boundary.sh"
  PEM="$T/dl/app.private-key.pem"
  cp "$BASE/key.pem" "$PEM"
  PATH="$BASE/bin:$PATH"
  : > "$BASE/api/requests.jsonl"
  echo ok > "$BASE/api/mode"
}

apply() { run bash "$S" "$@" <<< y; }

installed() { apply "$PEM"; [ "$status" -eq 0 ]; }

# every installed path with mode, simulated owner and content hash
snapshot() {
  /usr/bin/python3 - "$R" "$FAKE_STATE/owners.json" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
try: owners = json.load(open(sys.argv[2]))
except FileNotFoundError: owners = {}
for d, ds, fs in os.walk(root):
    ds.sort()
    for n in sorted(ds + fs):
        q = os.path.join(d, n)
        h = hashlib.sha256(open(q, "rb").read()).hexdigest() if os.path.isfile(q) else "-"
        print(q[len(root):], oct(os.stat(q).st_mode & 0o7777), owners.get(q, "root:root"), h)
PY
}

nothing_installed() {
  [ ! -e "$R/home/ghapp" ]
  [ ! -e "$R/usr/local/lib/shogun-factory" ]
  [ ! -e "$R/etc/shogun-factory" ]
  [ ! -e "$R/etc/sudoers.d/shogun-factory" ]
}

no_key_material() {
  local k line
  for k in "$BASE/key.pem" "$BASE/key2.pem" "$BASE/locked.pem"; do
    while IFS= read -r line; do
      [[ "$line" == -----* || ${#line} -lt 20 ]] && continue
      [[ "$output" != *"$line"* ]] || return 1
    done < "$k"
  done
  [[ "$output" != *"PRIVATE KEY"* ]]
}

no_leftover_tmp() { [ -z "$(ls -A "$R/run" 2>/dev/null)" ]; }

# --- confirmation -------------------------------------------------------

@test "answering anything but y changes nothing" {
  local before ans
  before="$(snapshot)"
  for ans in n yes Y "" ; do
    run bash "$S" "$PEM" <<< "$ans"
    [ "$status" -eq 1 ]
    [[ "$output" == *"これから行うこと"* ]]
    [[ "$output" == *"中止した。何も変えておらぬ"* ]]
    nothing_installed
    no_leftover_tmp
    cmp "$PEM" "$BASE/key.pem"
  done
  run bash "$S" "$PEM" < /dev/null
  [ "$status" -eq 1 ]
  nothing_installed
  [ "$(snapshot | grep -v '^/run ')" = "$before" ]
}

# --- install ------------------------------------------------------------

@test "y installs everything, removes the source key and reports PASS without showing the key" {
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RESULT: PASS(鍵の境界は合格。App ID / installation ID は未設定"* ]]
  [[ "$output" != *"  FAIL  "* ]]
  [ ! -e "$PEM" ]
  cmp "$R/home/ghapp/keys/app.pem" "$BASE/key.pem"
  [ "$(stat -c '%a %U:%G' "$R/home/ghapp")" = "700 ghapp:ghapp" ]
  [ "$(stat -c '%a %U:%G' "$R/home/ghapp/keys")" = "700 ghapp:ghapp" ]
  [ "$(stat -c '%a %U:%G' "$R/home/ghapp/keys/app.pem")" = "600 ghapp:ghapp" ]
  [ "$(stat -c '%a %U:%G' "$R/usr/local/lib/shogun-factory/issue-token")" = "755 root:root" ]
  [ "$(stat -c '%a %U:%G' "$R/etc/shogun-factory/issue-token.conf")" = "644 root:root" ]
  [ "$(stat -c '%a %U:%G' "$R/etc/shogun-factory/projects.yaml")" = "644 root:root" ]
  [ "$(stat -c '%a %U:%G' "$R/etc/sudoers.d/shogun-factory")" = "440 root:root" ]
  cmp "$R/usr/local/lib/shogun-factory/issue-token" "$FR/scripts/factory/issue-token"
  grep -qx 'APP_ID=' "$R/etc/shogun-factory/issue-token.conf"
  grep -qx 'REGISTRY_PATH=/etc/shogun-factory/projects.yaml' "$R/etc/shogun-factory/issue-token.conf"
  grep -qx 'tester ALL = (ghapp) NOPASSWD: SHOGUN_FACTORY_TOKEN' "$R/etc/sudoers.d/shogun-factory"
  /usr/sbin/visudo -c -f "$R/etc/sudoers.d/shogun-factory"
  [[ "$output" == *"s/^APP_ID=.*/APP_ID=<App ID>/"* ]]
  [[ "$output" != *"NTFS"* ]]
  no_key_material
  no_leftover_tmp
  run grep -rl 'PRIVATE KEY' "$R" "$FAKE_STATE"
  [ "$output" = "$R/home/ghapp/keys/app.pem" ]
}

@test "the sudoers text is the one in the setup document (user name aside)" {
  installed
  diff <(sed -n '/^```sudoers$/,/^```$/p' "$REPO/docs/factory/setup-key-boundary.md" | sed '1d;$d' | grep -v '^#') \
       <(grep -v '^#' "$R/etc/sudoers.d/shogun-factory" | sed 's/^tester /<あなたの利用者名> /')
}

@test "running the same line again gives the same machine and keeps the key" {
  installed
  local first
  first="$(snapshot)"
  apply "$PEM"
  [ "$status" -eq 0 ]
  [[ "$output" == *"元の .pem は無い"* ]]
  [[ "$output" == *"RESULT: PASS"* ]]
  [ "$(snapshot)" = "$first" ]
  [ "$(grep -c '^useradd ' "$FAKE_STATE/calls")" -eq 1 ]
}

@test "a new key replaces the installed one, and ids already filled in are kept" {
  installed
  sed -i -e 's/^APP_ID=.*/APP_ID=12345/' -e 's/^INSTALLATION_ID=.*/INSTALLATION_ID=67890/' \
    "$R/etc/shogun-factory/issue-token.conf"
  cp "$BASE/key2.pem" "$PEM"
  apply "$PEM"
  echo "$output"
  cmp "$R/home/ghapp/keys/app.pem" "$BASE/key2.pem"
  [ ! -e "$PEM" ]
  grep -qx 'APP_ID=12345' "$R/etc/shogun-factory/issue-token.conf"
  [[ "$output" == *"この鍵に差し替わる"* ]]
  # the fake API only trusts the first key, so issuing with the new one must fail the check
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  sudo -n -u ghapp issue-token peak-sim git: sudo は通ったが発行に失敗"* ]]
  no_key_material
}

@test "a .pem under /mnt gets the NTFS warning at the end" {
  mkdir -p "$R/mnt/c/Downloads"
  cp "$BASE/key.pem" "$R/mnt/c/Downloads/k.pem"
  apply "$R/mnt/c/Downloads/k.pem"
  # under the fake root the directory is root-owned unless said otherwise
  [ "$status" -eq 1 ]
  [[ "$output" == *"消せぬ"* ]]
  /usr/bin/python3 - "$FAKE_STATE/owners.json" "$R/mnt/c/Downloads" <<'PY'
import json, sys
d = sys.argv[2]
json.dump({d: "tester:tester", d + "/k.pem": "tester:tester"}, open(sys.argv[1], "w"))
PY
  chmod 755 "$R/mnt" "$R/mnt/c" "$R/mnt/c/Downloads"
  apply "$R/mnt/c/Downloads/k.pem"
  echo "$output"
  [ "$status" -eq 0 ]
  [ ! -e "$R/mnt/c/Downloads/k.pem" ]
  [[ "${lines[-3]}" == *"NTFS"* ]]
}

# a stand-in for shred that fails; what it does to the file first is the argument.
# The real one (uutils) renames to zeros of the same length as the name, then
# shorter ones, and on a Windows drive panics right after a rename.
fake_shred() {
  mkdir -p "$T/bin"
  {
    echo '#!/usr/bin/bash'
    echo 'echo "shred $*" >> "$FAKE_STATE/shred_calls"'
    echo 'f="${!#}"'
    echo "$1"
    echo 'echo "thread main panicked: Failed to open renamed file for syncing (simulated)" >&2'
    echo 'exit 101'
  } > "$T/bin/shred"
  chmod 755 "$T/bin/shred"
  PATH="$T/bin:$PATH"
}

# a key under the simulated /mnt (under the test root), owned by the agent user
mnt_key() {
  MNT="$R/mnt/d/dl"
  mkdir -p "$MNT"
  chmod 755 "$R/mnt" "$R/mnt/d" "$MNT"
  cp "$BASE/key.pem" "$MNT/k.pem"
  /usr/bin/python3 - "$FAKE_STATE/owners.json" "$MNT" <<'PY'
import json, sys
d = sys.argv[2]
json.dump({d: "tester:tester", d + "/k.pem": "tester:tester"}, open(sys.argv[1], "w"))
PY
}

@test "a key under /mnt is removed with rm, never shred, and one line says so" {
  mnt_key
  fake_shred ':'
  apply "$MNT/k.pem"
  echo "$output"
  [ "$status" -eq 0 ]
  [ ! -e "$MNT/k.pem" ]
  [ ! -e "$FAKE_STATE/shred_calls" ]
  grep -qxF "runuser -u tester -- rm -f -- $MNT/k.pem" "$FAKE_STATE/calls"
  cmp "$R/home/ghapp/keys/app.pem" "$BASE/key.pem"
  [[ "$output" == *"/mnt の下ゆえ shred は使わず rm"* ]]
  [ "$(grep -c 'ゆえ rm で消した(確実な消去ではない)' <<< "$output")" -eq 1 ]
  [[ "$output" == *"RESULT: PASS"* ]]
  no_key_material
}

@test "a path that only leads under /mnt through a linked directory is treated the same" {
  mnt_key
  fake_shred ':'
  ln -s "$MNT" "$T/dl/win"
  apply "$T/dl/win/k.pem"
  echo "$output"
  [ "$status" -eq 0 ]
  [ ! -e "$MNT/k.pem" ]
  [ ! -e "$FAKE_STATE/shred_calls" ]
}

@test "shred failing after a rename shows the leftover, keeps it, and a rerun completes" {
  local left="$T/dl/000000000000000000001"
  : > "$T/dl/0000"      # an unrelated file with a similar name is not pointed at
  fake_shred 'mv -- "$f" "$(dirname -- "$f")/000000000000000000001"'
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"shred が失敗した。鍵の写しは済み"* ]]
  [[ "$output" == *"    $left"* ]]
  [[ "$output" != *"    $T/dl/0000"$'\n'* ]]
  [[ "$output" == *"残りを消さぬ"* ]]
  [[ "$output" == *"FAIL: 元の .pem を shred で消せなかった(exit=101)"* ]]
  [[ "$output" == *"途中で止まった(段: 2 元の .pem を消す"* ]]
  [[ "$output" != *"RESULT:"* ]]
  cmp "$left" "$BASE/key.pem"
  [ -e "$T/dl/0000" ]
  cmp "$R/home/ghapp/keys/app.pem" "$BASE/key.pem"
  [ ! -e "$R/etc/sudoers.d/shogun-factory" ]
  no_key_material
  no_leftover_tmp
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RESULT: PASS"* ]]
  cmp "$left" "$BASE/key.pem"
  [ "$(wc -l < "$FAKE_STATE/shred_calls")" -eq 1 ]
}

@test "shred failing before any rename shows the source itself and keeps it" {
  fake_shred ':'
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"次の路に残っている"* ]]
  [[ "$output" == *"    $PEM"* ]]
  [[ "$output" == *"元の .pem はまだ残っている"* ]]
  cmp "$PEM" "$BASE/key.pem"
  no_key_material
}

@test "shred failing with nothing left behind says that nothing was found" {
  fake_shred 'rm -f -- "$f"'
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"元の .pem の実体は見つからなかった: $T/dl"* ]]
  [[ "$output" != *"次の路に残っている"* ]]
  no_key_material
}

@test "a relative .pem path works" {
  cd "$T/dl"
  apply app.private-key.pem
  [ "$status" -eq 0 ]
  [ ! -e "$PEM" ]
}

# --- --check --------------------------------------------------------------

@test "--check on an installed machine passes and changes nothing" {
  installed
  local before
  before="$(snapshot)"
  : > "$FAKE_STATE/calls"
  run bash "$S" --check < /dev/null
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RESULT: PASS"* ]]
  [ "$(snapshot)" = "$before" ]
  run grep -E '^(useradd|passwd|chown|install) ' "$FAKE_STATE/calls"
  [ "$status" -eq 1 ]
  # every sudo call that runs a command ignores cached credentials and never prompts
  run grep -E '^sudo ' "$FAKE_STATE/calls"
  [ "$(grep -c -v -e '^sudo -k -n ' -e '^sudo -n -l -U tester$' <<< "$output")" -eq 0 ]
}

@test "--check on a bare machine fails and creates nothing" {
  local before
  before="$(snapshot)"
  run bash "$S" --check < /dev/null
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"RESULT: FAIL"* ]]
  [ "$(snapshot)" = "$before" ]
}

@test "--check fails when the agent user can read the key" {
  installed
  chmod 755 "$R/home/ghapp" "$R/home/ghapp/keys"
  chmod 644 "$R/home/ghapp/keys/app.pem"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  tester が test -r を通る(境界が破れている)"*"app.pem"* ]]
  no_key_material
}

@test "--check does not call it unreadable when the probe itself is broken" {
  installed
  touch "$FAKE_STATE/runuser_broken"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" != *"PASS  tester は test -r が偽"* ]]
  [[ "$output" == *"確かめ自体が失敗(exit=126)"* ]]
  [[ "$output" != *"PASS  拒まれる"* ]] || [[ "$output" == *"RESULT: FAIL"* ]]
}

@test "--check also reads the original sudo's list layout" {
  installed
  touch "$FAKE_STATE/sudo_gnu"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  パスワードなしの許可は発行の 2 呼びだけ"* ]]
}

@test "--check fails on any other passwordless sudo permission" {
  installed
  local extra
  for extra in '    (ALL) NOPASSWD: ALL' \
               '    (ghapp) NOPASSWD: /usr/bin/cat' \
               '    (root) NOPASSWD: /usr/local/lib/shogun-factory/issue-token peak-sim git' \
               '    (ALL) PASSWD: /usr/bin/id, NOPASSWD: /usr/bin/true'; do
    echo "$extra" > "$FAKE_STATE/sudo_extra"
    run bash "$S" --check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  発行の 2 呼びと審の起こしの外にパスワードなしの許可がある"* ]]
  done
}

@test "--check fails when sudo really lets other commands through" {
  installed
  touch "$FAKE_STATE/sudo_open"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  パスワードなしで通ってしまう: root で true"* ]]
  [[ "$output" == *"FAIL  パスワードなしで通ってしまう: ghapp で id"* ]]
}

@test "--check fails when the sudoers file was edited or removed" {
  installed
  chmod 640 "$R/etc/sudoers.d/shogun-factory"
  echo 'tester ALL = (ALL) NOPASSWD: ALL' >> "$R/etc/sudoers.d/shogun-factory"
  chmod 440 "$R/etc/sudoers.d/shogun-factory"
  run bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  sudoers が無いか、定めの字と違う"* ]]
  rm -f -- "$R/etc/sudoers.d/shogun-factory"
  run bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"走らぬ"* ]]
}

# --- App ID / installation ID --------------------------------------------

@test "without ids the installed issue-token stops and says they are not set" {
  installed
  run --separate-stderr "$BASE/bin/runuser" -u tester -- sudo -k -n -u ghapp \
    /usr/local/lib/shogun-factory/issue-token peak-sim git
  echo "$stderr"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "issue-token: the config file has no APP_ID (未設定: not set yet)" ]
  sed -i 's/^APP_ID=.*/APP_ID=12345/' "$R/etc/shogun-factory/issue-token.conf"
  run --separate-stderr "$BASE/bin/runuser" -u tester -- sudo -k -n -u ghapp \
    /usr/local/lib/shogun-factory/issue-token peak-sim git
  [ "$stderr" = "issue-token: the config file has no INSTALLATION_ID (未設定: not set yet)" ]
}

@test "the printed one-line command fills both ids, then --check issues without showing a token" {
  installed
  local cmd
  cmd="$(grep -o "sudo sed -i .*issue-token.conf" <<< "$output")"
  cmd="${cmd#sudo }"
  cmd="${cmd//<App ID>/12345}"
  cmd="${cmd//<installation ID>/67890}"
  cmd="${cmd/ \/etc\// $R/etc/}"
  eval "$cmd"
  grep -qx 'APP_ID=12345' "$R/etc/shogun-factory/issue-token.conf"
  grep -qx 'INSTALLATION_ID=67890' "$R/etc/shogun-factory/issue-token.conf"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "RESULT: PASS" ]
  [[ "$output" == *"発行に成功(トークンは表示せず捨てた)"* ]]
  [[ "$output" != *"ghs_"* ]]
  [ "$(wc -l < "$BASE/api/requests.jsonl")" -eq 2 ]
  no_key_material
}

# --- refusals before anything is changed ----------------------------------

refused() {
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: "*"$1"* ]]
  [[ "$output" != *"y で進む"* ]]
  nothing_installed
  no_leftover_tmp
  no_key_material
}

@test "bad key sources are refused and left alone" {
  apply "$T/dl/missing.pem";          refused "元の .pem が無く"
  cp "$PEM" "$T/dl/app.key";          apply "$T/dl/app.key";   refused "引数は .pem"
  echo 'not a key' > "$T/dl/bad.pem"; apply "$T/dl/bad.pem";   refused "秘密鍵として読めぬ"
  cp "$BASE/pub.pem" "$T/dl/pub.pem"; apply "$T/dl/pub.pem";   refused "秘密鍵として読めぬ"
  cp "$BASE/locked.pem" "$T/dl/l.pem"; apply "$T/dl/l.pem";    refused "秘密鍵として読めぬ"
  : > "$T/dl/empty.pem";              apply "$T/dl/empty.pem"; refused "空"
  ln -s "$PEM" "$T/dl/link.pem";      apply "$T/dl/link.pem";  refused "symlink"
  ln "$PEM" "$T/dl/hard.pem";         apply "$T/dl/hard.pem";  refused "hard link"
  [ -e "$T/dl/bad.pem" ] && [ -e "$T/dl/pub.pem" ] && [ -e "$T/dl/l.pem" ]
  cmp "$PEM" "$BASE/key.pem"
}

@test "the source key is read only with the agent user's rights" {
  # readable to whoever runs the script, not to the agent user: nothing is read or installed
  echo "$PEM" > "$FAKE_STATE/user_cannot_read"
  apply "$PEM"; refused "の権で元の .pem を読めぬ"
  cmp "$PEM" "$BASE/key.pem"
  rm -f -- "$FAKE_STATE/user_cannot_read"
  : > "$FAKE_STATE/calls"
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 0 ]
  cmp "$R/home/ghapp/keys/app.pem" "$BASE/key.pem"
  grep -qxF "runuser -u tester -- openssl pkey -in $PEM -passin pass: -noout" "$FAKE_STATE/calls"
  grep -qxF "runuser -u tester -- cat -- $PEM" "$FAKE_STATE/calls"
  # install runs as root and is never handed the source path
  run grep -E '^install .*app\.private-key\.pem' "$FAKE_STATE/calls"
  [ "$status" -eq 1 ]
  # static: the source path never goes to a command that would open it as root
  run grep -nE '^[^#]*\b(key_parses|install|cmp|openssl)\b[^|;]*"\$(KEY_SOURCE|f)"' "$SCRIPT"
  [ "$status" -eq 1 ]
  # and what read_source reads goes only into the installed key or into the comparison
  run grep -cE '^[^#]*read_source "\$KEY_SOURCE" (>"\$KEY"|\| cmp -s - "\$KEY")' "$SCRIPT"
  [ "$output" = 2 ]
  run grep -cE '^[^#]*read_source "' "$SCRIPT"
  [ "$output" = 2 ]
}

@test "the installed key itself is refused as a source" {
  installed
  apply "$R/home/ghapp/keys/app.pem"
  [ "$status" -eq 1 ]
  [[ "$output" == *"据え付け先そのものは元にできぬ"* ]]
  cmp "$R/home/ghapp/keys/app.pem" "$BASE/key.pem"
}

@test "a registry that cannot issue for the product stops the run" {
  sed -i 's/factory: true/factory: false/' "$FR/config/projects.yaml"
  apply "$PEM"; refused "発行に使える形でない"
  printf 'projects:\n  - id: peak-sim\n    factory: true\n' > "$FR/config/projects.yaml"
  apply "$PEM"; refused "発行に使える形でない"
  [ -e "$PEM" ]
}

@test "a symlinked source file in the repository is refused" {
  mv "$FR/config/projects.yaml" "$FR/config/real.yaml"
  ln -s real.yaml "$FR/config/projects.yaml"
  apply "$PEM"; refused "正本が普通のファイルでない"
}

@test "a sudoers draft that fails visudo -cf is never placed" {
  touch "$FAKE_STATE/visudo_draft_fail"
  apply "$PEM"; refused "置かぬ"
  [ -e "$PEM" ]
}

@test "an existing ghapp user with another home is refused" {
  echo "ghapp:x:998:998::/srv/other:/usr/sbin/nologin" >> "$FAKE_STATE/passwd"
  apply "$PEM"; refused "home が違う"
  sed -i "s#^ghapp:.*#ghapp:x:998:998::$R/home/ghapp:/bin/bash#" "$FAKE_STATE/passwd"
  apply "$PEM"; refused "shell がログインできる形"
}

@test "an existing config pointing elsewhere is not overwritten" {
  installed
  sed -i 's#^KEY_PATH=.*#KEY_PATH=/tmp/other.pem#' "$R/etc/shogun-factory/issue-token.conf"
  cp "$BASE/key2.pem" "$PEM"
  apply "$PEM"
  [ "$status" -eq 1 ]
  [[ "$output" == *"KEY_PATH が違う"* ]]
  grep -qx 'KEY_PATH=/tmp/other.pem' "$R/etc/shogun-factory/issue-token.conf"
  [ -e "$PEM" ]
}

@test "a changed script is shown as a diff before asking" {
  installed
  echo '# one more line' >> "$FR/scripts/factory/issue-token"
  run bash "$S" "$PEM" <<< n
  [ "$status" -eq 1 ]
  [[ "$output" == *"+# one more line"* ]]
  [[ "$output" == *"見覚えの無い変更があれば y を打つな"* ]]
  run grep -c 'one more line' "$R/usr/local/lib/shogun-factory/issue-token"
  [ "$output" = 0 ]
}

# --- failures half way ------------------------------------------------------

@test "a failure before the key is copied says the source is still there; rerun completes" {
  echo "keys/app.pem" > "$FAKE_STATE/install_fail"
  apply "$PEM"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"途中で止まった(段: 2 鍵"* ]]
  [[ "$output" == *"元の .pem はまだ残っている"* ]]
  [[ "$output" != *"RESULT:"* ]]
  [ ! -e "$R/etc/sudoers.d/shogun-factory" ]
  no_leftover_tmp
  rm -f -- "$FAKE_STATE/install_fail"
  apply "$PEM"
  [ "$status" -eq 0 ]
}

@test "a failure after the key is moved can be rerun with the same line" {
  echo "shogun-factory/issue-token" > "$FAKE_STATE/install_fail"
  apply "$PEM"
  [ "$status" -ne 0 ]
  [[ "$output" == *"途中で止まった(段: 3 発行の script"* ]]
  [ ! -e "$PEM" ]
  rm -f -- "$FAKE_STATE/install_fail"
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RESULT: PASS"* ]]
}

@test "if the whole sudoers check fails the new drop-in is removed" {
  touch "$FAKE_STATE/visudo_full_fail"
  apply "$PEM"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"今置いた sudoers は取り除いた"* ]]
  [ ! -e "$R/etc/sudoers.d/shogun-factory" ]
}

@test "if the whole sudoers check fails a previous drop-in is restored" {
  installed
  chmod 640 "$R/etc/sudoers.d/shogun-factory"
  echo '# previous' >> "$R/etc/sudoers.d/shogun-factory"
  cp "$R/etc/sudoers.d/shogun-factory" "$T/prev"
  touch "$FAKE_STATE/visudo_full_fail"
  apply "$PEM"
  [ "$status" -ne 0 ]
  [[ "$output" == *"前の内容へ戻した"* ]]
  cmp "$T/prev" "$R/etc/sudoers.d/shogun-factory"
}

# --- --add-project -------------------------------------------------------

TOKEN=/usr/local/lib/shogun-factory/issue-token

# registry entries appended to the fake repository's config/projects.yaml
register() { # id factory-value remote ('' = no such line)
  {
    echo "  - id: $1"
    [ -z "$2" ] || echo "    factory: $2"
    [ -z "$3" ] || echo "    remote: \"$3\""
  } >> "$FR/config/projects.yaml"
}

two_products() {
  installed
  register docs-only "" ""
  register new-tool true "https://github.com/fake-owner/new-repo.git"
}

sudoers() { cat "$R/etc/sudoers.d/shogun-factory"; }

add() { run bash "$S" --add-project "$1" <<< "${2-y}"; }

# the run stopped before asking; nothing on the fake machine moved
add_refused() { # id, expected message
  local before
  before="$(snapshot | grep -v '^/run ')"
  add "$1"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: "*"$2"* ]]
  [[ "$output" != *"y で進む"* ]]
  [ "$(snapshot | grep -v '^/run ')" = "$before" ]
  no_leftover_tmp
}

@test "--add-project writes two literal lines per factory product and leaves the first product's lines as they were" {
  two_products
  sudoers > "$T/before"
  local rest
  rest="$(snapshot | grep -v -e '^/etc/sudoers.d/shogun-factory ' -e '^/etc/shogun-factory/projects.yaml ' -e '^/run ')"
  add new-tool
  echo "$output"
  [ "$status" -eq 0 ]
  sudoers > "$T/after"
  diff <(sed -n '/^Cmnd_Alias/,/^Defaults/p' "$T/after") - <<EOF
Cmnd_Alias SHOGUN_FACTORY_TOKEN = \\
    $TOKEN new-tool git, \\
    $TOKEN new-tool gh, \\
    $TOKEN peak-sim git, \\
    $TOKEN peak-sim gh
Defaults!SHOGUN_FACTORY_TOKEN !setenv
EOF
  [ "$(grep -c ' peak-sim ' "$T/before")" -eq 2 ]
  cmp <(grep ' peak-sim ' "$T/before") <(grep ' peak-sim ' "$T/after")
  # the only line that disappears is the comment that counts the lines
  run diff "$T/before" "$T/after"
  [ "$(grep -c '^<' <<< "$output")" -eq 1 ]
  [[ "$(grep '^<' <<< "$output")" == "< # tester may run exactly these two command lines"* ]]
  run grep -F '*' "$T/after"
  [ "$status" -eq 1 ]
  /usr/sbin/visudo -c -f "$R/etc/sudoers.d/shogun-factory"
  cmp "$R/etc/shogun-factory/projects.yaml" "$FR/config/projects.yaml"
  [ "$(stat -c '%a %U:%G' "$R/etc/shogun-factory/projects.yaml")" = "644 root:root" ]
  [ "$(stat -c '%a %U:%G' "$R/etc/sudoers.d/shogun-factory")" = "440 root:root" ]
  # key, config and issuer are untouched
  [ "$(snapshot | grep -v -e '^/etc/sudoers.d/shogun-factory ' -e '^/etc/shogun-factory/projects.yaml ' -e '^/run ')" = "$rest" ]
  no_leftover_tmp
  no_key_material
}

@test "--add-project shows both differences before asking and reports the checks after" {
  two_products
  add new-tool
  echo "$output"
  [ "$status" -eq 0 ]
  local plan="${output%%y で進む*}" result="${output#*y で進む}"
  [[ "$plan" == *"+ 新しく許す: new-tool"* ]]
  [[ "$plan" == *"+  - id: new-tool"* ]]
  [[ "$plan" == *"+    $TOKEN new-tool git, "* ]]
  [[ "$plan" == *"+    $TOKEN new-tool gh, "* ]]
  [[ "$plan" != *"許しを外す"* ]]
  [[ "$result" == *"PASS  sudo -n -u ghapp issue-token peak-sim git: "* ]]
  [[ "$result" == *"PASS  sudo -n -u ghapp issue-token peak-sim gh: "* ]]
  [[ "$result" == *"PASS  sudo -n -u ghapp issue-token new-tool git: "* ]]
  [[ "$result" == *"PASS  sudo -n -u ghapp issue-token new-tool gh: "* ]]
  [[ "$result" == *"PASS  拒まれる: factory でない project: docs-only git"* ]]
  [[ "$result" == *"PASS  拒まれる: factory でない project: docs-only gh"* ]]
  [[ "$result" == *"PASS  パスワードなしの許可は発行の 4 呼びだけ"* ]]
  [[ "$result" != *"  FAIL  "* ]]
  [[ "$result" == *"RESULT: PASS"* ]]
}

@test "--add-project: anything but y changes nothing" {
  two_products
  local before ans
  before="$(snapshot | grep -v '^/run ')"
  for ans in n yes Y "" ; do
    add new-tool "$ans"
    [ "$status" -eq 1 ]
    [[ "$output" == *"中止した。何も変えておらぬ"* ]]
    [ "$(snapshot | grep -v '^/run ')" = "$before" ]
    no_leftover_tmp
  done
}

@test "--add-project twice with the same id gives the same machine" {
  two_products
  add new-tool
  [ "$status" -eq 0 ]
  local first
  first="$(snapshot)"
  add new-tool
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(grep -c '(据え付け済みと同じ)' <<< "$output")" -eq 2 ]
  [[ "$output" != *"新しく許す"* ]]
  [[ "$output" == *"RESULT: PASS"* ]]
  [ "$(snapshot)" = "$first" ]
}

@test "after --add-project each product really gets its own token" {
  two_products
  add new-tool
  [ "$status" -eq 0 ]
  sed -i -e 's/^APP_ID=.*/APP_ID=12345/' -e 's/^INSTALLATION_ID=.*/INSTALLATION_ID=67890/' \
    "$R/etc/shogun-factory/issue-token.conf"
  : > "$BASE/api/requests.jsonl"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "RESULT: PASS" ]
  [[ "$output" != *"ghs_"* ]]
  [ "$(wc -l < "$BASE/api/requests.jsonl")" -eq 4 ]
  [ "$(grep -c '"repositories": \["new-repo"\]' "$BASE/api/requests.jsonl")" -eq 2 ]
  [ "$(grep -c '"repositories": \["fake-repo"\]' "$BASE/api/requests.jsonl")" -eq 2 ]
  no_key_material
}

@test "a third product only adds lines; rerunning the full install keeps all of them" {
  two_products
  add new-tool
  [ "$status" -eq 0 ]
  sudoers > "$T/before"
  register third.tool_3 true "https://github.com/fake-owner/third"
  add third.tool_3
  echo "$output"
  [ "$status" -eq 0 ]
  sudoers > "$T/after"
  cmp <(grep "^    $TOKEN " "$T/before") <(grep "^    $TOKEN " "$T/after" | grep -v third)
  [ "$(grep -c "^    $TOKEN " "$T/after")" -eq 6 ]
  /usr/sbin/visudo -c -f "$R/etc/sudoers.d/shogun-factory"
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 0 ]
  cmp "$T/after" <(sudoers)
  [[ "$output" == *"PASS  パスワードなしの許可は発行の 6 呼びだけ"* ]]
}

@test "taking factory off a product removes its lines, and the plan says so" {
  two_products
  add new-tool
  [ "$status" -eq 0 ]
  sed -i '/id: new-tool/,+1 s/factory: true/factory: false/' "$FR/config/projects.yaml"
  add peak-sim
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- 許しを外す: new-tool"* ]]
  [ "$(grep -c "^    $TOKEN " "$R/etc/sudoers.d/shogun-factory")" -eq 2 ]
  [[ "$output" == *"PASS  拒まれる: factory でない project: new-tool git"* ]]
}

@test "--add-project refuses an id that cannot be issued for" {
  installed
  register off false "https://github.com/fake-owner/off.git"
  register unset "" "https://github.com/fake-owner/unset.git"
  register quoted '"true"' "https://github.com/fake-owner/quoted.git"
  add_refused nowhere "is not in the registry"
  add_refused off "is not a factory project"
  add_refused unset "is not a factory project"
  add_refused quoted "is not a factory project"
}

@test "--add-project refuses a factory product without an https remote" {
  installed
  cp "$FR/config/projects.yaml" "$T/base.yaml"
  local remote
  for remote in "" "git@github.com:fake-owner/x.git" "ssh://git@github.com/fake-owner/x.git" \
                "http://github.com/fake-owner/x.git" "https://example.com/fake-owner/x.git"; do
    cp "$T/base.yaml" "$FR/config/projects.yaml"
    register bad true "$remote"
    add_refused bad "has no usable remote"
  done
}

@test "--add-project refuses ids that are not plain words, and other broken factory entries" {
  installed
  register new-tool true "https://github.com/fake-owner/new-repo.git"
  local id
  for id in '*' 'peak*' 'a b' 'a,b' '-x' '.x' 'a/b' ''; do
    add_refused "$id" "id の字が不正"
  done
  cp "$FR/config/projects.yaml" "$T/base.yaml"
  register 'wild*' true "https://github.com/fake-owner/wild.git"
  add_refused new-tool "is malformed"
  cp "$T/base.yaml" "$FR/config/projects.yaml"
  register half true ""
  add_refused new-tool "has no usable remote"
  cp "$T/base.yaml" "$FR/config/projects.yaml"
  register new-tool true "https://github.com/fake-owner/again.git"
  add_refused new-tool "more than once"
}

@test "--add-project needs an installed boundary" {
  register new-tool true "https://github.com/fake-owner/new-repo.git"
  add new-tool
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: "*"先に鍵の境界を据えよ"* ]]
  nothing_installed
}

@test "--add-project: a draft that fails visudo -cf is never placed" {
  two_products
  touch "$FAKE_STATE/visudo_draft_fail"
  add_refused new-tool "置かぬ"
}

@test "--add-project: if the whole sudoers check fails, sudoers and registry go back" {
  two_products
  local before
  before="$(snapshot | grep -v '^/run ')"
  touch "$FAKE_STATE/visudo_full_fail"
  add new-tool
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sudoers は前の内容へ戻した"* ]]
  [[ "$output" == *"登録簿の写しは前の内容へ戻した"* ]]
  [[ "$output" != *"RESULT:"* ]]
  [ "$(snapshot | grep -v '^/run ')" = "$before" ]
  no_leftover_tmp
}

@test "--add-project: if placing sudoers or the registry fails, both stay as before" {
  two_products
  local before target
  before="$(snapshot | grep -v '^/run ')"
  for target in sudoers.d/shogun-factory shogun-factory/projects.yaml; do
    echo "$target" > "$FAKE_STATE/install_fail_once"
    add new-tool
    echo "$output"
    [ "$status" -ne 0 ]
    [ ! -e "$FAKE_STATE/install_fail_once" ]
    [ "$(snapshot | grep -v '^/run ')" = "$before" ]
    no_leftover_tmp
  done
}

@test "--add-project stops when another product would be newly allowed too" {
  two_products
  register stray true "https://github.com/fake-owner/stray.git"
  register stray2 true "https://github.com/fake-owner/stray2.git"
  add_refused new-tool "新しく許す製品がある: stray stray2"
  # also when the id that was typed is already allowed
  add_refused peak-sim "新しく許す製品がある: new-tool stray stray2"
}

@test "--add-project for an allowed id still stops if a different product slipped in" {
  two_products
  add new-tool
  [ "$status" -eq 0 ]
  register stray true "https://github.com/fake-owner/stray.git"
  add_refused new-tool "新しく許す製品がある: stray"
  # widening and narrowing at once is refused as a whole
  sed -i '/id: new-tool/,+1 s/factory: true/factory: false/' "$FR/config/projects.yaml"
  add peak-sim
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"新しく許す製品がある: stray"* ]]
  [ "$(grep -c "^    $TOKEN " "$R/etc/sudoers.d/shogun-factory")" -eq 4 ]
}

# the restore of the previous sudoers failed: say so, keep the copy, name it
restore_failure_reported() { # file holding the previous sudoers
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" != *"sudoers は前の内容へ戻した"* ]]
  [[ "$output" != *"RESULT:"* ]]
  [[ "$output" == *"FAIL: "*"sudoers を前の内容へ戻せなかった"* ]]
  local kept
  kept="$(find "$R/run" -name sudoers.prev)"
  [ -f "$kept" ]
  [[ "$output" == *"前の写し: $kept"* ]]
  [[ "$output" == *"sudo install -m 0440 -o root -g root $kept $R/etc/sudoers.d/shogun-factory"* ]]
  cmp "$1" "$kept"
  [ "$(ls -A "$(dirname "$kept")")" = sudoers.prev ]
}

@test "--add-project: a failed restore of sudoers is not reported as restored" {
  two_products
  sudoers > "$T/prev"
  echo sudoers.prev > "$FAKE_STATE/install_fail_from"
  touch "$FAKE_STATE/visudo_full_fail"
  add new-tool
  restore_failure_reported "$T/prev"
  [[ "$output" == *"全体の visudo -c が通らぬ"* ]]
  [[ "$output" == *"登録簿の写しは前の内容へ戻した"* ]]
}

@test "a failed restore after a failed sudoers placement is not reported as restored" {
  installed
  sudoers > "$T/prev"
  echo sudoers.prev > "$FAKE_STATE/install_fail_from"
  echo sudoers.d/shogun-factory > "$FAKE_STATE/install_fail_once"
  apply "$PEM"
  restore_failure_reported "$T/prev"
  [[ "$output" == *"sudoers を置けなかった"* ]]
}

@test "a new sudoers that cannot be removed is not reported as removed" {
  touch "$FAKE_STATE/visudo_full_fail" "$FAKE_STATE/lock_sudoers_dir"
  apply "$PEM"
  chmod 755 "$R/etc/sudoers.d"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" != *"今置いた sudoers は取り除いた"* ]]
  [[ "$output" == *"FAIL: "*"今置いた sudoers を取り除けなかった"* ]]
  [ -e "$R/etc/sudoers.d/shogun-factory" ]
}

# --- push_via_app (push only, not a factory product) ----------------------

register_push() { # id value remote
  {
    echo "  - id: $1"
    echo "    push_via_app: $2"
    echo "    leak_scan: true"
    echo "    remote: \"$3\""
  } >> "$FR/config/projects.yaml"
}

INSTALLED_TOKEN=/usr/local/lib/shogun-factory/issue-token

# a boundary installed with an issue-token that predates push_via_app; the
# repository then moves on to the current one
installed_with_old_issuer() {
  sed -i -e 's/def allowed_profiles(/def _before_push(/' -e 's/= allowed_profiles(p)$/= _before_push(p)/' \
    -e 's/entry.get("push_via_app") == ("true", False)/False/' "$FR/scripts/factory/issue-token"
  run grep -c 'allowed_profiles' "$FR/scripts/factory/issue-token"
  [ "$output" = 0 ]
  installed
  cp "$REPO/scripts/factory/issue-token" "$FR/scripts/factory/issue-token"
}

# everything but the files --add-project may replace
untouched() {
  snapshot | grep -v -e '^/etc/sudoers.d/shogun-factory ' -e '^/etc/shogun-factory/projects.yaml ' \
    -e "^$INSTALLED_TOKEN " -e '^/run '
}

@test "--add-project accepts a push_via_app project and allows only its git call" {
  installed
  sudoers > "$T/before"
  register_push self-env true "https://github.com/fake-owner/self-repo.git"
  local rest token
  rest="$(untouched)"
  token="$(sha256sum < "$R$INSTALLED_TOKEN")"
  add self-env
  echo "$output"
  [ "$status" -eq 0 ]
  local plan="${output%%y で進む*}" result="${output#*y で進む}"
  [[ "$plan" == *"+ 新しく許す: self-env(profile: git)"* ]]
  [[ "$plan" == *"鍵・設定・発行の script は変えぬ"* ]]
  sudoers > "$T/after"
  diff <(sed -n '/^Cmnd_Alias/,/^Defaults/p' "$T/after") - <<EOF
Cmnd_Alias SHOGUN_FACTORY_TOKEN = \\
    $TOKEN self-env git, \\
    $TOKEN peak-sim git, \\
    $TOKEN peak-sim gh
Defaults!SHOGUN_FACTORY_TOKEN !setenv
EOF
  cmp <(grep ' peak-sim ' "$T/before") <(grep ' peak-sim ' "$T/after")
  /usr/sbin/visudo -c -f "$R/etc/sudoers.d/shogun-factory"
  [[ "$result" == *"PASS  sudo -n -u ghapp issue-token self-env git: "* ]]
  [[ "$result" == *"PASS  拒まれる: push だけの project: self-env gh"* ]]
  [[ "$result" == *"PASS  パスワードなしの許可は発行の 3 呼びだけ"* ]]
  [[ "$result" != *"  FAIL  "* ]]
  # key, config and issuer are untouched
  [ "$(untouched)" = "$rest" ]
  [ "$(sha256sum < "$R$INSTALLED_TOKEN")" = "$token" ]
  # the same line again, and the full install, keep the same calls
  add self-env
  [ "$status" -eq 0 ]
  cmp "$T/after" <(sudoers)
  apply "$PEM"
  [ "$status" -eq 0 ]
  cmp "$T/after" <(sudoers)
  no_leftover_tmp
  no_key_material
}

@test "after --add-project a push_via_app project really gets a git token and no gh token" {
  installed
  register_push self-env true "https://github.com/fake-owner/self-repo.git"
  add self-env
  [ "$status" -eq 0 ]
  sed -i -e 's/^APP_ID=.*/APP_ID=12345/' -e 's/^INSTALLATION_ID=.*/INSTALLATION_ID=67890/' \
    "$R/etc/shogun-factory/issue-token.conf"
  : > "$BASE/api/requests.jsonl"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "RESULT: PASS" ]
  [[ "$output" != *"ghs_"* ]]
  [ "$(wc -l < "$BASE/api/requests.jsonl")" -eq 3 ]
  [ "$(grep -c '"repositories": \["self-repo"\]' "$BASE/api/requests.jsonl")" -eq 1 ]
  run --separate-stderr "$BASE/bin/runuser" -u tester -- sudo -k -n -u ghapp "$INSTALLED_TOKEN" self-env gh
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ "$(wc -l < "$BASE/api/requests.jsonl")" -eq 3 ]
  no_key_material
}

@test "--add-project refuses push_via_app that is false, quoted or without an https remote" {
  installed
  cp "$FR/config/projects.yaml" "$T/base.yaml"
  register_push off false "https://github.com/fake-owner/off.git"
  register_push quoted '"true"' "https://github.com/fake-owner/quoted.git"
  add_refused off "is not a factory project"
  add_refused quoted "is not a factory project"
  cp "$T/base.yaml" "$FR/config/projects.yaml"
  register_push ssh true "git@github.com:fake-owner/x.git"
  add_refused ssh "has no usable remote"
}

@test "--add-project replaces an issuer too old to read push_via_app, showing the difference first" {
  installed_with_old_issuer
  register_push self-env true "https://github.com/fake-owner/self-repo.git"
  # before anything is added, the check of the old machine still passes
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 0 ]
  local rest before
  rest="$(untouched)"
  before="$(snapshot | grep -v '^/run ')"
  add self-env n
  [ "$status" -eq 1 ]
  [ "$(snapshot | grep -v '^/run ')" = "$before" ]
  add self-env
  echo "$output"
  [ "$status" -eq 0 ]
  local plan="${output%%y で進む*}" result="${output#*y で進む}"
  [[ "$plan" == *"替えるのは次の 3 つだけ"* ]]
  [[ "$plan" == *"1. 発行の script を正本の版へ差し替える"* ]]
  [[ "$plan" == *"+def allowed_profiles(entry):"* ]]
  [[ "$result" == *"OK 1 $R$INSTALLED_TOKEN"* ]]
  [[ "$result" == *"OK 3 $R/etc/sudoers.d/shogun-factory"* ]]
  [[ "$result" == *"RESULT: PASS"* ]]
  [[ "$result" != *"  FAIL  "* ]]
  cmp "$R$INSTALLED_TOKEN" "$FR/scripts/factory/issue-token"
  [ "$(stat -c '%a %U:%G' "$R$INSTALLED_TOKEN")" = "755 root:root" ]
  [ "$(untouched)" = "$rest" ]
  no_leftover_tmp
  no_key_material
}

@test "--add-project: if the sudoers check fails, a replaced issuer goes back too" {
  installed_with_old_issuer
  register_push self-env true "https://github.com/fake-owner/self-repo.git"
  local before
  before="$(snapshot | grep -v '^/run ')"
  touch "$FAKE_STATE/visudo_full_fail"
  add self-env
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"発行の script は前の版へ戻した"* ]]
  [[ "$output" == *"登録簿の写しは前の内容へ戻した"* ]]
  [[ "$output" != *"RESULT:"* ]]
  [ "$(snapshot | grep -v '^/run ')" = "$before" ]
  no_leftover_tmp
}

@test "--add-project keeps an old issuer when it can already read the project" {
  installed_with_old_issuer
  local token
  token="$(sha256sum < "$R$INSTALLED_TOKEN")"
  register new-tool true "https://github.com/fake-owner/new-repo.git"
  register_push self-env true "https://github.com/fake-owner/self-repo.git"
  add new-tool
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"鍵・設定・発行の script は変えぬ"* ]]
  [ "$(sha256sum < "$R$INSTALLED_TOKEN")" = "$token" ]
  run grep -c self-env "$R/etc/sudoers.d/shogun-factory"
  [ "$output" = 0 ]
}

@test "--add-project stops when a push_via_app project would slip in with another id" {
  two_products
  register_push stray true "https://github.com/fake-owner/stray.git"
  add_refused new-tool "新しく許す製品がある: stray"
}

@test "--add-project stops when an allowed push-only project would gain the gh call under another id" {
  installed
  register_push self-env true "https://github.com/fake-owner/self-repo.git"
  add self-env
  [ "$status" -eq 0 ]
  sed -i 's/push_via_app: true/factory: true/' "$FR/config/projects.yaml"
  register new-tool true "https://github.com/fake-owner/new-repo.git"
  add_refused new-tool "許す呼びが増える project がある: self-env:gh"
}

@test "--check fails when sudoers lets a push-only project issue the gh profile" {
  installed
  register_push self-env true "https://github.com/fake-owner/self-repo.git"
  add self-env
  [ "$status" -eq 0 ]
  echo "    (ghapp) NOPASSWD: $TOKEN self-env gh" > "$FAKE_STATE/sudo_extra"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  発行の 3 呼びと審の起こしの外にパスワードなしの許可がある"* ]]
}

@test "--check fails when the registry copy lists a product that sudoers does not" {
  two_products
  cp "$FR/config/projects.yaml" "$R/etc/shogun-factory/projects.yaml"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  sudoers が無いか、定めの字と違う"* ]]
  [[ "$output" == *"FAIL  sudo -n -u ghapp issue-token new-tool git: 走らぬ"* ]]
}

@test "--check with two products reads the wrapped sudo list and still fails on anything extra" {
  two_products
  add new-tool
  [ "$status" -eq 0 ]
  touch "$FAKE_STATE/sudo_gnu"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  パスワードなしの許可は発行の 4 呼びだけ"* ]]
  rm -f -- "$FAKE_STATE/sudo_gnu"
  echo "    (ghapp) NOPASSWD: $TOKEN docs-only git" > "$FAKE_STATE/sudo_extra"
  run bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  発行の 4 呼びと審の起こしの外にパスワードなしの許可がある"* ]]
}

# --- guards -------------------------------------------------------------

@test "without the test root, a non-root run stops at once" {
  run env -u SKB_TEST_ROOT bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"root で走らせる"* ]]
}

@test "the test root is confined to .work/" {
  run env SKB_TEST_ROOT=/etc bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *".work/ の下"* ]]
}

@test "a missing or root SUDO_USER stops" {
  run env -u SUDO_USER bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"SUDO_USER"* ]]
  run env SUDO_USER=root bash "$S" --check
  [ "$status" -eq 1 ]
}

@test "usage errors" {
  run bash "$S"
  [ "$status" -eq 2 ]
  run bash "$S" a.pem b.pem
  [ "$status" -eq 2 ]
  run bash "$S" --force
  [ "$status" -eq 2 ]
  run bash "$S" --add-project
  [ "$status" -eq 2 ]
  run bash "$S" --add-project a b
  [ "$status" -eq 2 ]
  run bash "$S" --check extra
  [ "$status" -eq 2 ]
}

@test "static: no recursive delete, no command that prints a key, syntax is valid" {
  bash -n "$SCRIPT"
  run grep -nE '\brm +-[a-zA-Z]*[rR]' "$SCRIPT"
  [ "$status" -eq 1 ]
  run grep -nE '\b(cat|head|tail|less|more|xxd|od|base64)\b[^|#]*\$\{?(KEY|KEY_SOURCE)\b|-text\b|set -x' "$SCRIPT"
  [ "$status" -eq 1 ]
}

# --- the review start entry in the passwordless list ----------------------
# kept at the end of the file: the fake API server stops by itself after 300 s,
# so slow tests placed above the ones that issue tokens would starve them.

# the one other passwordless entry: starting the review, with no arguments
REVIEW_RUN=/usr/local/lib/shogun-factory/review-run

@test "--check without the review start entry passes and counts the issue calls only" {
  installed
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'PASS  パスワードなしの許可は発行の 2 呼びだけ' <(sed 's/^ *//' <<< "$output")
  [[ "$output" == *"RESULT: PASS"* ]]
}

@test "--check also passes with the review start entry, in both list layouts" {
  installed
  echo "    (factory-review) NOPASSWD: $REVIEW_RUN \"\"" > "$FAKE_STATE/sudo_extra"
  local layout
  for layout in plain gnu; do
    [ "$layout" = plain ] || touch "$FAKE_STATE/sudo_gnu"
    run bash "$S" --check
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"| "*"(factory-review) NOPASSWD: $REVIEW_RUN \"\""* ]]
    [[ "$output" == *"PASS  パスワードなしの許可は発行の 2 呼びと審の起こし 1 呼びだけ"* ]]
    [[ "$output" == *"RESULT: PASS"* ]]
  done
}

@test "--check fails on any other shape of the review start entry" {
  installed
  local extra
  for extra in "    (factory-review) NOPASSWD: $REVIEW_RUN" \
               "    (factory-review) NOPASSWD: $REVIEW_RUN *" \
               "    (factory-review) NOPASSWD: $REVIEW_RUN x" \
               "    (factory-review) NOPASSWD: $REVIEW_RUN \"\" x" \
               "    (root) NOPASSWD: $REVIEW_RUN \"\"" \
               "    (ghapp) NOPASSWD: $REVIEW_RUN \"\"" \
               "    (ghapp-review) NOPASSWD: $REVIEW_RUN \"\"" \
               "    (factory-review : factory-review) NOPASSWD: $REVIEW_RUN \"\"" \
               "    (factory-review, root) NOPASSWD: $REVIEW_RUN \"\"" \
               "    (factory-review) NOPASSWD: /usr/local/bin/review-run \"\"" \
               "    (factory-review) NOPASSWD: ${REVIEW_RUN%-run}-gh \"\"" \
               "    (factory-review) NOPASSWD: !$REVIEW_RUN \"\"" \
               "    (factory-review) NOPASSWD: ALL" \
               "    (factory-review) NOPASSWD: $REVIEW_RUN \"\", /usr/bin/id" \
               "    (factory-review) SETENV: NOPASSWD: $REVIEW_RUN \"\""; do
    echo "$extra" > "$FAKE_STATE/sudo_extra"
    run bash "$S" --check
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" != *"PASS  パスワードなしの許可は"* ]]
    [[ "$output" == *"FAIL  "*"パスワードなしの許可がある"* || "$output" == *"FAIL  SETENV の付いた許可がある"* ]]
    [[ "$output" == *"RESULT: FAIL(1 件"* ]]
  done
  printf '    (factory-review) NOPASSWD: %s ""\nDefaults !authenticate\n' "$REVIEW_RUN" > "$FAKE_STATE/sudo_extra"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  !authenticate がある"* ]]
}

@test "--check does not take the review start entry in place of a missing issue call" {
  installed
  chmod 640 "$R/etc/sudoers.d/shogun-factory"
  rm -f -- "$R/etc/sudoers.d/shogun-factory"
  echo "    (factory-review) NOPASSWD: $REVIEW_RUN \"\"" > "$FAKE_STATE/sudo_extra"
  run bash "$S" --check
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  発行の呼びのパスワードなしの許可が無い"* ]]
}

# --- the foretelling (scripts/factory/preview-install --add-project) --------

# the files preview-install reads beside the two this test already copied
preview_tree() {
  mkdir -p "$FR/scripts/githooks/common"
  find "$REPO/scripts/factory" -maxdepth 1 -type f ! -name setup-key-boundary.sh ! -name issue-token \
    -exec cp -t "$FR/scripts/factory/" {} +
  cp "$REPO/scripts/githooks/common/leak_gate.py" "$FR/scripts/githooks/common/"
  printf 'cli:\n  agents:\n    gunshi:\n      model: some-model\n      effort: high\n' > "$FR/config/settings.yaml"
}

foretell() { # id
  run /usr/bin/python3 -I "$REPO/scripts/factory/preview-install" --repo "$FR" --root "$R" \
    --agent-user tester --host box1 --add-project "$1"
  echo "$output"
}

@test "preview-install --add-project foretells what --add-project then shows and writes" {
  two_products
  preview_tree
  local before changed told_sha allowed
  before="$(snapshot | grep -v '^/run ')"
  foretell new-tool
  [ "$status" -eq 0 ]
  [[ "$output" == *"diffs: 2  files: projects.yaml, sudoers  scripts: setup-key-boundary.sh, setup-reviewer.sh  y-prompts: 1"* ]]
  [ "$(snapshot | grep -v '^/run ')" = "$before" ]
  told_sha="$(sed -n 's/^  canonical sha256 \([0-9a-f]*\)  projects.yaml$/\1/p' <<< "$output")"
  allowed="$(sed -n 's/^      + allow: //p' <<< "$output" | sort)"
  sudoers > "$T/before"

  add new-tool
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(grep -o 'y で進む' <<< "$output" | wc -l)" -eq 1 ]
  [[ "$output" == *"正本 sha256: $told_sha"* ]]
  # the calls added to sudoers are the foretold ones
  sudoers > "$T/after"
  [ "$(comm -13 <(grep "^    $TOKEN " "$T/before" | sed 's/^ *//; s/, \\$//' | sort) \
                <(grep "^    $TOKEN " "$T/after" | sed 's/^ *//; s/, \\$//' | sort))" = "$allowed" ]
  # and the two foretold files are the only installed files that changed
  changed="$(diff <(printf '%s\n' "$before") <(snapshot | grep -v '^/run ') | sed -n 's/^> \([^ ]*\) .*/\1/p' | sort | tr '\n' ' ')"
  [ "$changed" = "/etc/shogun-factory/projects.yaml /etc/sudoers.d/shogun-factory " ]
}

@test "preview-install --add-project stops where --add-project stops before asking" {
  two_products
  preview_tree
  foretell nowhere
  [ "$status" -eq 2 ]
  [[ "$output" == *"STOP: "* ]]
  add_refused nowhere "nowhere"
  register stray-tool true "https://github.com/fake-owner/stray.git"
  foretell new-tool
  [ "$status" -eq 2 ]
  [[ "$output" == *"STOP: "*"stray-tool"* ]]
  add_refused new-tool "stray-tool"
}
