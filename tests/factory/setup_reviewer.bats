#!/usr/bin/env bats
# Tests for scripts/factory/setup-reviewer.sh, run as an ordinary user.
#
# Nothing here uses sudo, touches GitHub, installs a package or writes to the
# real /etc, /usr/local or /home. SR_TEST_ROOT (honoured only when not root)
# moves every installed path under .work/, and PATH puts one fake program in
# front of the commands that need root or the network: useradd, userdel, passwd,
# getent, id -nG, install, chown, stat, runuser, sudo, npm and the whole-system
# `visudo -c`. The draft check `visudo -c -f` is the real one, openssl / shred /
# cmp / diff are real, the token is asked of a fake GitHub API on 127.0.0.1 with
# a throwaway key, and the words list is a fake one.
#
# The review tool, the MCP server, the runner and their settings are written by
# other stages, and the key boundary script is only called: here they are small
# stand-ins in a copy of the repository. Only scripts/githooks/common/leak_gate.py
# is copied from the real tree.
#
# What this cannot show: the real behaviour of useradd, userdel, runuser, sudo
# and npm, and whether the reviewer's Claude Code runs under the real user.
#
# Run: bats tests/factory/setup_reviewer.bats

bats_require_minimum_version 1.5.0

setup_file() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)"
  export REPO
  SCRIPT="${SR_UNDER_TEST:-$REPO/scripts/factory/setup-reviewer.sh}"
  export SCRIPT
  # the script accepts only a test root under .work/, so the run directory lives in the one
  # .work/_tests/ directory and teardown_file removes it
  mkdir -p "$REPO/.work/_tests/setup_reviewer_test"
  BASE="$(mktemp -d "$REPO/.work/_tests/setup_reviewer_test/run.XXXXXX")"
  export BASE
  mkdir -p "$BASE/bin" "$BASE/api"

  openssl genrsa -out "$BASE/key.pem" 2048 2>/dev/null
  openssl genrsa -out "$BASE/key2.pem" 2048 2>/dev/null
  openssl rsa -in "$BASE/key.pem" -pubout -out "$BASE/pub.pem" 2>/dev/null
  openssl genrsa -aes256 -passout pass:x -out "$BASE/locked.pem" 2048 2>/dev/null

  cat > "$BASE/fake_api.py" <<'PY'
#!/usr/bin/python3
"""Fake of the two App endpoints --check uses: issue a token, revoke it."""
import base64, json, os, subprocess, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer
state, pubkey = sys.argv[1:3]
TOKEN = "gh" + "s_FAKEreviewFAKE0123456789"  # split: the push gate stops token shapes

def dec(s): return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))

def verify(jwt):
    try:
        h, c, s = jwt.split(".")
        with open(os.path.join(state, "sig"), "wb") as f: f.write(dec(s))
        r = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-verify", pubkey,
                            "-signature", os.path.join(state, "sig")],
                           input=(h + "." + c).encode(), capture_output=True)
        return r.returncode == 0, json.loads(dec(c))
    except ValueError:
        return False, None

def mode():
    with open(os.path.join(state, "mode")) as f: return f.read().strip()

last = time.monotonic()  # when the latest request arrived (the start, until one does)

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def handle(self):  # every connection passes here, whatever its method
        global last
        last = time.monotonic()
        super().handle()
    def send(self, status, doc=None):
        body = b"" if doc is None else json.dumps(doc).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def note(self, rec):
        with open(os.path.join(state, "requests.jsonl"), "a") as f: f.write(json.dumps(rec) + "\n")
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        ok, claims = verify(self.headers.get("Authorization", "")[7:])
        req = json.loads(raw)
        self.note({"method": "POST", "path": self.path, "signed": ok, "claims": claims, "body": req})
        if mode() == "http401" or not ok: return self.send(401, {"message": "RESPONSE_MARKER"})
        perms = dict(req["permissions"], metadata="read")
        if mode() == "wide": perms["statuses"] = "write"
        self.send(201, {"token": TOKEN, "permissions": perms,
                        "repositories": [{"name": n} for n in req["repositories"]]})
    def do_DELETE(self):
        self.note({"method": "DELETE", "path": self.path,
                   "revoked_the_token": self.headers.get("Authorization") == "Bearer " + TOKEN})
        self.send(500 if mode() == "norevoke" else 204)

srv = HTTPServer(("127.0.0.1", 0), H)
srv.timeout = 0.2
with open(os.path.join(state, "port.tmp"), "w") as f: f.write(str(srv.server_port))
os.replace(os.path.join(state, "port.tmp"), os.path.join(state, "port"))
while time.monotonic() - last < 600 and not os.path.exists(os.path.join(state, "stop")):
    srv.handle_request()
PY
  echo ok > "$BASE/api/mode"
  : > "$BASE/api/requests.jsonl"
  python3 "$BASE/fake_api.py" "$BASE/api" "$BASE/pub.pem" > "$BASE/api/server.log" 2>&1 < /dev/null 3>&- &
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
"""One stand-in for the commands that need root or the network."""
import json, os, re, shutil, stat as S, subprocess, sys

name = os.path.basename(sys.argv[0])
args = sys.argv[1:]
if name == "id" and args[:1] != ["-nG"]:
    os.execv("/usr/bin/id", ["id"] + args)
state = os.environ["FAKE_STATE"]
root = os.environ["SR_TEST_ROOT"]
bindir = os.path.dirname(os.path.abspath(sys.argv[0]))

def p(n): return os.path.join(state, n)
def flag(n): return os.path.exists(p(n))
def text(n):
    with open(p(n)) as f: return f.read().strip()
def log():
    with open(p("calls"), "a") as f:
        f.write(os.environ.get("FAKE_AS", "root") + ": " + name + " " + " ".join(args) + "\n")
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
def groups(user):
    if flag("groups_" + user): return text("groups_" + user).split()
    return [user]

def may(user, flagch, path):
    """test -r/-w/-x for `user`: simulated under the test root, real outside."""
    path = os.path.abspath(path)
    bit = {"r": 4, "w": 2, "x": 1}[flagch]
    if not path.startswith(root + "/"):
        return os.access(path, {4: os.R_OK, 2: os.W_OK, 1: os.X_OK}[bit])
    def perm(q, b):
        st = os.stat(q); u, g = owner_of(q).split(":")
        shift = 6 if u == user else 3 if g in groups(user) else 0
        return bool((S.S_IMODE(st.st_mode) >> shift) & b)
    q = os.path.dirname(path)
    while q != root:
        if not perm(q, 1): return False
        q = os.path.dirname(q)
    return os.path.exists(path) and perm(path, bit)

def sudo_allows(caller, runas, cmd):
    try:
        with open(root + "/etc/sudoers.d/shogun-factory-review") as f: src = f.read()
    except FileNotFoundError: return False
    alias = dict(re.findall(r'^Cmnd_Alias (\w+)\s*= (\S+) ""$', src, re.M))
    for who, target, a in re.findall(r"^(\S+) ALL = \((\S+)\) NOPASSWD: (\w+)$", src, re.M):
        if who == caller and target == runas and cmd == [alias.get(a)]: return True
    return False

if name == "getent":
    line = users().get(args[1])
    if not line: sys.exit(2)
    print(line)
elif name == "id":
    if args[1] not in users(): sys.stderr.write("id: no such user\n"); sys.exit(1)
    print(" ".join(groups(args[1])))
elif name == "useradd":
    log()
    user = args[-1]
    if user in users(): sys.exit(9)
    home = args[args.index("--home-dir") + 1]
    shell = args[args.index("--shell") + 1]
    with open(p("passwd"), "a") as f: f.write("%s:x:998:998::%s:%s\n" % (user, home, shell))
    os.makedirs(home); os.chmod(home, 0o750); own(home, "%s:%s" % (user, user))
elif name == "userdel":
    log()
    user = args[-1]
    if flag("userdel_fail"): sys.stderr.write("userdel: user is used by a process\n"); sys.exit(8)
    all_ = users(); home = all_.pop(user).split(":")[5]
    with open(p("passwd"), "w") as f: f.write("".join(l + "\n" for l in all_.values()))
    assert home.startswith(root + "/home/")
    if "--remove" in args and os.path.isdir(home): shutil.rmtree(home)
elif name == "passwd":
    log()
    user = args[-1]
    if args[0] == "-l": open(p("locked_" + user), "w").close()
    elif args[0] == "-S": print("%s %s 2026-12-04 0 99999 7 -1" % (user, "L" if flag("locked_" + user) else "P"))
elif name == "chown":
    log(); own(args[1], args[0])
elif name == "install":
    log()
    me = os.environ.get("FAKE_AS", "root")
    mode, u, g, isdir, rest = 0o755, me, me, False, []
    it = iter(args)
    for a in it:
        if a == "-d": isdir = True
        elif a == "-m": mode = int(next(it), 8)
        elif a == "-o": u = next(it)
        elif a == "-g": g = next(it)
        elif a != "--": rest.append(a)
    dst = rest[-1]
    if flag("install_fail") and dst.endswith(text("install_fail")):
        sys.stderr.write("install: simulated failure\n"); sys.exit(1)
    if isdir:
        new = not os.path.isdir(dst)
        os.makedirs(dst, exist_ok=True)
    else:
        if os.path.lexists(dst): os.unlink(dst)
        shutil.copyfile(rest[0], dst)
    os.chmod(dst, mode); own(dst, "%s:%s" % (u, g))
elif name == "stat":
    fmt = args[args.index("-c") + 1] if "-c" in args else ""
    if "%U" in fmt:
        path = args[-1]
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
    if flag("visudo_full_fail"): sys.stderr.write("syntax error (simulated)\n"); sys.exit(1)
    print("sudoers: parsed OK (simulated)")
elif name == "runuser":
    assert args[0] == "-u" and args[2] == "--", args
    user, cmd = args[1], args[3:]
    log()
    if user not in users(): sys.stderr.write("runuser: user does not exist\n"); sys.exit(1)
    if cmd[0] == "test":
        sys.exit(0 if may(user, cmd[1][1], cmd[2]) else 1)
    if cmd[0] == "ls":
        sys.exit(0 if may(user, "r", cmd[-1]) else 2)
    os.environ["FAKE_AS"] = user
    if cmd[:2] == ["env", "-i"]:
        cmd = cmd[2:]
        given = []
        while cmd and "=" in cmd[0]: given.append(cmd.pop(0))
        with open(p("clean_env"), "a") as f: f.write(user + ": " + " ".join(given) + " -- " + cmd[0] + "\n")
    if cmd[0] in ("sudo", "npm", "install"): cmd = [os.path.join(bindir, cmd[0])] + cmd[1:]
    os.execvp(cmd[0], cmd)
elif name == "sudo":
    log()
    caller, runas, rest = os.environ["FAKE_AS"], "root", list(args)
    assert rest[:2] == ["-k", "-n"], rest
    rest = rest[2:]
    if rest[:1] == ["-u"]: runas, rest = rest[1], rest[2:]
    if not sudo_allows(caller, runas, rest) and not flag("sudo_open"):
        sys.stderr.write("sudo: interactive authentication is required\n"); sys.exit(1)
    if not rest[0].startswith("/usr/local/lib/shogun-factory/"):
        print("opened"); sys.exit(0)
    os.environ["FAKE_AS"] = runas
    os.execv("/usr/bin/python3", ["python3", "-I", root + rest[0]] + rest[1:])
elif name == "npm":
    log()
    if flag("npm_fail"): sys.stderr.write("npm error network (simulated)\n"); sys.exit(1)
    prefix = args[args.index("--prefix") + 1]
    assert prefix.startswith(root + "/"), prefix
    version = text("npm_version") if flag("npm_version") else args[-1].rsplit("@", 1)[1]
    os.makedirs(prefix + "/bin", exist_ok=True)
    with open(prefix + "/bin/claude", "w") as f: f.write("#!/bin/sh\necho '%s (Claude Code)'\n" % version)
    os.chmod(prefix + "/bin/claude", 0o755)
else:
    sys.exit("unknown fake: " + name)
PY
  chmod 755 "$BASE/bin/fakeos"
  local c
  for c in getent id useradd userdel passwd chown install stat visudo runuser sudo npm; do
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
    "$REPO"/.work/_tests/setup_reviewer_test/run.*) rm -rf -- "${BASE:?}" ;;
  esac
}

# a fresh fake machine (with the writer's key boundary already on it) per test
setup() {
  T="$(mktemp -d "$BASE/t.XXXXXX")"
  export T
  export SR_TEST_ROOT="$T/root" FAKE_STATE="$T/state" SUDO_USER=tester
  export SR_TEST_API_BASE="http://127.0.0.1:$API_PORT"
  R="$SR_TEST_ROOT"
  FR="$T/repo"
  WORDS_SRC="$R/home/tester/.config/multi-agent-shogun/leak_words.txt"
  LIB="$R/usr/local/lib/shogun-factory"
  ETC="$R/etc/shogun-factory"
  SUDOERS="$R/etc/sudoers.d/shogun-factory-review"
  KEY="$R/home/ghapp-review/keys/review.pem"
  CLAUDE="$R/home/factory-review/.local/bin/claude"
  HOSTN="$(uname -n)"

  mkdir -p "$R/etc/sudoers.d" "$LIB" "$ETC" "$R/home/ghapp" "$FAKE_STATE" "$T/dl" \
    "${WORDS_SRC%/*}" "$FR/scripts/factory" "$FR/scripts/githooks/common" "$FR/config"
  chmod 755 "$R" "$R/etc" "$R/etc/sudoers.d" "$R/usr" "$R/usr/local" "$R/usr/local/lib" "$LIB" "$ETC" "$R/home"
  chmod 700 "$R/home/ghapp"
  {
    echo "tester:x:1000:1000::/home/tester:/bin/bash"
    echo "ghapp:x:997:997::$R/home/ghapp:/usr/sbin/nologin"
  } > "$FAKE_STATE/passwd"
  echo "tester sudo" > "$FAKE_STATE/groups_tester"
  printf '{"%s": "tester:tester", "%s": "ghapp:ghapp"}' "$R/home/tester" "$R/home/ghapp" > "$FAKE_STATE/owners.json"
  echo "# the writer's issuer" > "$LIB/issue-token"
  echo "# the writer's sudoers" > "$R/etc/sudoers.d/shogun-factory"
  cat > "$FR/config/projects.yaml" <<'YAML'
projects:
  - id: peak-sim
    factory: true
    remote: "https://github.com/fake-owner/fake-repo.git"
    app_login: "fake-writer[bot]"
YAML
  cp "$FR/config/projects.yaml" "$ETC/projects.yaml"
  chmod 644 "$ETC/projects.yaml"
  echo "# stand-in issuer source" > "$FR/scripts/factory/issue-token"
  # stand-in for the key boundary script: records how and when it was called,
  # asks its own y, and places the registry copy from the tree it runs in
  cat > "$FR/scripts/factory/setup-key-boundary.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
review_sudoers=no reviewer_user=no
[ ! -e "$SR_TEST_ROOT/etc/sudoers.d/shogun-factory-review" ] || review_sudoers=yes
! grep -q '^factory-review:' "$FAKE_STATE/passwd" || reviewer_user=yes
echo "boundary: args=$* sudo_user=$SUDO_USER review_sudoers=$review_sudoers reviewer_user=$reviewer_user repo=$repo" >> "$FAKE_STATE/calls"
echo "stand-in boundary: plan"
read -r ans || ans=""
if [ "$ans" != y ]; then echo "stand-in boundary: declined"; exit 1; fi
if [ -e "$FAKE_STATE/boundary_fail" ]; then echo "RESULT: FAIL(stand-in boundary)"; exit 1; fi
[ -e "$FAKE_STATE/boundary_noop" ] || cp "$repo/config/projects.yaml" "$SR_TEST_ROOT/etc/shogun-factory/projects.yaml"
echo "RESULT: PASS(stand-in boundary)"
SH
  printf 'zzfakeword\nre:qq[0-9]+qq\n' > "$WORDS_SRC"

  cp "$SCRIPT" "$FR/scripts/factory/setup-reviewer.sh"
  cp "$REPO/scripts/githooks/common/leak_gate.py" "$FR/scripts/githooks/common/leak_gate.py"
  cat > "$FR/scripts/factory/review-gh" <<'PY'
#!/usr/bin/python3 -I
import sys
sys.stdin.read()
print('{"ok":false,"error":"bad_request","message":"stand-in"}')
sys.exit(2)
PY
  cat > "$FR/scripts/factory/review-run" <<'PY'
#!/usr/bin/python3 -I
import json, sys
request = json.loads(sys.stdin.read())
kind = "attest_result" if "mode" in request else "review_result"
print(json.dumps({"type": kind, "version": 1, "outcome": "bad_request"}))
sys.exit(2)
PY
  printf '#!/usr/bin/python3 -I\n# stand-in mcp server\n' > "$FR/scripts/factory/review-mcp"
  echo "stand-in prompt" > "$FR/scripts/factory/review-prompt.md"
  echo '{"permissions": {"defaultMode": "default"}}' > "$FR/scripts/factory/review-settings.json"
  echo '{"mcpServers": {}}' > "$FR/scripts/factory/review-mcp.json"
  cat > "$FR/config/settings.yaml" <<'YAML'
cli:
  agents:
    gunshi:
      type: claude
      model: claude-opus-5-5  # a comment
      effort: high
YAML

  S="$FR/scripts/factory/setup-reviewer.sh"
  PEM="$T/dl/reviewer.private-key.pem"
  cp "$BASE/key.pem" "$PEM"
  PATH="$BASE/bin:$PATH"
  : > "$BASE/api/requests.jsonl"
  echo ok > "$BASE/api/mode"
}

apply() { run bash "$S" "$@" <<< y; }

# the installed registry copy is an older one, without app_login
old_registry_copy() { sed -i '/app_login/d' "$ETC/projects.yaml"; }

# simulated owner of paths under the test root
own() { # <user:group> <path>...
  /usr/bin/python3 -c '
import json, sys
o = json.load(open(sys.argv[1]))
o.update({p: sys.argv[2] for p in sys.argv[3:]})
json.dump(o, open(sys.argv[1], "w"))' "$FAKE_STATE/owners.json" "$@"
}

installed() { apply "$PEM"; echo "$output"; [ "$status" -eq 0 ]; }

check() { run bash "$S" --check < /dev/null; echo "$output"; }

last_line() { printf '%s\n' "$output" | tail -n 1; }

check_fails_with() { # <text of a FAIL line>
  check
  [ "$status" -eq 1 ]
  [[ "$(last_line)" == "RESULT: FAIL("* ]]
  printf '%s\n' "$output" | grep -F "  FAIL  " | grep -qF -- "$1"
}

# every installed path with mode, simulated owner and content hash
snapshot() {
  /usr/bin/python3 - "$R" "$FAKE_STATE/owners.json" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
try: owners = json.load(open(sys.argv[2]))
except FileNotFoundError: owners = {}
for d, ds, fs in os.walk(root):
    if d == root and "run" in ds: ds.remove("run")
    ds.sort()
    for n in sorted(ds + fs):
        q = os.path.join(d, n)
        h = hashlib.sha256(open(q, "rb").read()).hexdigest() if os.path.isfile(q) else "-"
        print(q[len(root):], oct(os.stat(q).st_mode & 0o7777), owners.get(q, "root:root"), h)
PY
}

nothing_installed() {
  [ ! -e "$R/home/ghapp-review" ]
  [ ! -e "$R/home/factory-review" ]
  [ ! -e "$LIB/review-gh" ]
  [ ! -e "$ETC/review-gh.conf" ]
  [ ! -e "$ETC/review-leak-words.txt" ]
  [ ! -e "$SUDOERS" ]
}

no_secrets_shown() {
  local k line
  for k in "$BASE/key.pem" "$BASE/key2.pem" "$BASE/locked.pem"; do
    while IFS= read -r line; do
      [[ "$line" == -----* || ${#line} -lt 20 ]] && continue
      [[ "$output" != *"$line"* ]] || return 1
    done < "$k"
  done
  [[ "$output" != *"PRIVATE KEY"* ]]
  [[ "$output" != *"zzfakeword"* ]]
  [[ "$output" != *"ghs_FAKEreview"* ]]
  [[ "$output" != *"RESPONSE_MARKER"* ]]
}

no_leftover_tmp() { [ -z "$(ls -A "$R/run" 2>/dev/null)" ]; }

refused_before_anything() { # <text of the reason>
  local before
  before="$(snapshot)"
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"setup-reviewer: FAIL: "*"$1"* ]]
  [[ "$output" != *"この内容で進めるか"* ]]
  [ "$(snapshot)" = "$before" ]
  nothing_installed
  no_leftover_tmp
  cmp "$PEM" "$BASE/key.pem"
}

# --- usage and guards ---------------------------------------------------

@test "wrong arguments print the usage and exit 2" {
  run bash "$S"
  [ "$status" -eq 2 ]
  run bash "$S" "$PEM" extra
  [ "$status" -eq 2 ]
  run bash "$S" --check extra
  [ "$status" -eq 2 ]
  run bash "$S" --install
  [ "$status" -eq 2 ]
  run bash "$S" ""
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
  nothing_installed
}

@test "without the test root an ordinary user is refused, and the test root is confined to .work" {
  run env -u SR_TEST_ROOT bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"root で走らせる"* ]]
  run env SR_TEST_ROOT=/tmp/nowhere bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *".work/ の下の絶対路に限る"* ]]
  run env SR_TEST_API_BASE=https://api.github.com bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"127.0.0.1"* ]]
  [ ! -s "$BASE/api/requests.jsonl" ]
}

@test "the army user must be a known ordinary user" {
  run env -u SUDO_USER bash "$S" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"SUDO_USER が空"* ]]
  local u
  for u in root factory-review ghapp-review ghapp nobody-here 'bad name'; do
    run env SUDO_USER="$u" bash "$S" --check
    [ "$status" -eq 1 ]
    [[ "$output" == *"setup-reviewer: FAIL: "* ]]
  done
}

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
  [ "$(snapshot)" = "$before" ]
  [ "$(grep -c ': npm \|: useradd ' "$FAKE_STATE/calls")" -eq 0 ]
  [ ! -s "$BASE/api/requests.jsonl" ]
}

@test "the plan shows source hashes, both configs, the model and effort and the sudoers draft, and no secret" {
  run bash "$S" "$PEM" <<< n
  echo "$output"
  local src
  for src in review-gh review-mcp review-run review-prompt.md review-settings.json review-mcp.json; do
    [[ "$output" == *"$(sha256sum < "$FR/scripts/factory/$src" | cut -d' ' -f1)"* ]]
  done
  [[ "$output" == *"$(sha256sum < "$FR/scripts/githooks/common/leak_gate.py" | cut -d' ' -f1)"* ]]
  [[ "$output" == *"MODEL=claude-opus-5-5"* ]]
  [[ "$output" == *"EFFORT=high"* ]]
  [[ "$output" == *"APP_ID=6052903"* ]]
  [[ "$output" == *"tester ALL = (factory-review) NOPASSWD: FACTORY_REVIEW_RUN"* ]]
  [[ "$output" == *"@anthropic-ai/claude-code@2.1.336"* ]]
  no_secrets_shown
}

# --- install ------------------------------------------------------------

@test "y installs everything, moves the key, and the last line is RESULT: PASS" {
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(last_line)" = "RESULT: PASS" ]
  [[ "$output" != *"  FAIL  "* ]]
  [[ "$output" == *"cd / && sudo -u factory-review -H env DISABLE_AUTOUPDATER=1 /home/factory-review/.local/bin/claude"* ]]
  [ ! -e "$PEM" ]
  cmp "$KEY" "$BASE/key.pem"
  local spec path want
  for spec in "home/factory-review:700 factory-review:factory-review" \
              "home/factory-review/.local:700 factory-review:factory-review" \
              "home/factory-review/work:700 factory-review:factory-review" \
              "home/factory-review/tmp:700 factory-review:factory-review" \
              "home/factory-review/state:700 factory-review:factory-review" \
              "home/ghapp-review:700 ghapp-review:ghapp-review" \
              "home/ghapp-review/keys:700 ghapp-review:ghapp-review" \
              "home/ghapp-review/keys/review.pem:600 ghapp-review:ghapp-review" \
              "home/ghapp-review/state:700 ghapp-review:ghapp-review" \
              "usr/local/lib/shogun-factory/review-gh:755 root:root" \
              "usr/local/lib/shogun-factory/review_leak_gate.py:644 root:root" \
              "usr/local/lib/shogun-factory/review-mcp:755 root:root" \
              "usr/local/lib/shogun-factory/review-run:755 root:root" \
              "usr/local/lib/shogun-factory/review-prompt.md:644 root:root" \
              "usr/local/lib/shogun-factory/review-settings.json:644 root:root" \
              "usr/local/lib/shogun-factory/review-mcp.json:644 root:root" \
              "etc/shogun-factory/review-gh.conf:644 root:root" \
              "etc/shogun-factory/review-run.conf:644 root:root" \
              "etc/shogun-factory/review-leak-words.txt:640 root:ghapp-review" \
              "etc/sudoers.d/shogun-factory-review:440 root:root"; do
    path="$R/${spec%%:*}" want="${spec#*:}"
    echo "$path $want / $(stat -c '%a %U:%G' "$path")"
    [ "$(stat -c '%a %U:%G' "$path")" = "$want" ]
  done
  for path in review-gh review-mcp review-run review-prompt.md review-settings.json review-mcp.json; do
    cmp "$LIB/$path" "$FR/scripts/factory/$path"
  done
  cmp "$LIB/review_leak_gate.py" "$FR/scripts/githooks/common/leak_gate.py"
  cmp "$ETC/review-leak-words.txt" "$WORDS_SRC"
  [ ! -e "$R/home/factory-review/.claude" ]
  no_secrets_shown
  no_leftover_tmp
}

@test "the two configs are exactly the fields and values of the interface" {
  installed
  diff -u - "$ETC/review-gh.conf" <<EOF
APP_ID=6052903
INSTALLATION_ID=188882411
KEY_PATH=/home/ghapp-review/keys/review.pem
API_BASE=https://api.github.com
REGISTRY_PATH=/etc/shogun-factory/projects.yaml
LEAK_WORDS_PATH=/etc/shogun-factory/review-leak-words.txt
LEAK_IDENTITIES=tester,$HOSTN
STATE_DIR=/home/ghapp-review/state
READ_PATHS=docs/review-checklist.md
POSTS_PER_CONTRACT=4
POSTS_PER_DAY=20
JOB_TTL_SEC=2400
APP_BOT_LOGIN=shun2580-factory-reviewer[bot]
ATTEST_POSTS_PER_HEAD=4
ATTEST_POSTS_PER_DAY=100
EOF
  diff -u - "$ETC/review-run.conf" <<'EOF'
CLAUDE_BIN=/home/factory-review/.local/bin/claude
MODEL=claude-opus-5-5
EFFORT=high
TIMEOUT_SEC=1800
RUNS_PER_DAY=20
STATE_DIR=/home/factory-review/state
WORK_DIR=/home/factory-review/work
REGISTRY_PATH=/etc/shogun-factory/projects.yaml
ATTEST_RUNS_PER_DAY=200
EOF
  # the field names, in order, are the ones the section 1-3 tables list
  /usr/bin/python3 - "$REPO/docs/factory/reviewer-interface.md" "$ETC/review-gh.conf" "$ETC/review-run.conf" <<'PY'
import re, sys
doc = open(sys.argv[1], encoding="utf-8").read()
part = doc.split("### 1-3.", 1)[1].split("### 1-4.", 1)[0]
tables = part.split("`review-run.conf`:", 1)
for name, table, conf in zip(("review-gh.conf", "review-run.conf"), tables, sys.argv[2:]):
    want = re.findall(r"^\| `([A-Z_]+)` \|", table, re.M)
    got = [l.split("=", 1)[0] for l in open(conf, encoding="utf-8").read().splitlines()]
    assert want and got == want, (name, want, got)
PY
}

@test "the sudoers file is the block of the interface and passes the real visudo -c -f" {
  installed
  /usr/bin/python3 - "$REPO/docs/factory/reviewer-interface.md" > "$T/want.sudoers" <<'PY'
import sys
doc = open(sys.argv[1], encoding="utf-8").read()
block = doc.split("```sudoers\n", 1)[1].split("```", 1)[0]
sys.stdout.write(block.replace("<陣の利用者>", "tester"))
PY
  diff -u "$T/want.sudoers" "$SUDOERS"
  cp "$SUDOERS" "$T/draft.sudoers"
  run /usr/sbin/visudo -c -f "$T/draft.sudoers"
  echo "$output"
  [ "$status" -eq 0 ]
  if [ -x /usr/sbin/visudo.ws ]; then # the original sudo, installed beside sudo-rs here
    run /usr/sbin/visudo.ws -c -f "$T/draft.sudoers"
    echo "$output"
    [ "$status" -eq 0 ]
  fi
  grep -q "root: visudo -c -f $R/run/shogun-reviewer-setup\." "$FAKE_STATE/calls"
}

@test "the reviewer's Claude Code is installed under the reviewer, pinned, with a clean environment" {
  installed
  grep -qx "factory-review: npm install --global --prefix $R/home/factory-review/.local --registry=https://registry.npmjs.org/ --no-audit --no-fund @anthropic-ai/claude-code@2.1.336" "$FAKE_STATE/calls"
  local fr="$R/home/factory-review"
  grep -qxF "factory-review: HOME=$fr USER=factory-review LOGNAME=factory-review PATH=$fr/.local/bin:/usr/bin:/bin LANG=C.UTF-8 TMPDIR=$fr/tmp -- npm" "$FAKE_STATE/clean_env"
  grep -qxF "factory-review: HOME=$fr USER=factory-review LOGNAME=factory-review PATH=$fr/.local/bin:/usr/bin:/bin LANG=C.UTF-8 TMPDIR=$fr/tmp -- $CLAUDE" "$FAKE_STATE/clean_env"
  # the directories inside the reviewer's home are made by the reviewer, not by root
  grep -qx "factory-review: install -d -m 0700 -- $fr/work" "$FAKE_STATE/calls"
  [ "$(grep -c "^root: install .* $fr" "$FAKE_STATE/calls")" -eq 0 ]
}

@test "the users are system users without login, locked" {
  installed
  local u
  for u in factory-review ghapp-review; do
    grep -qx "root: useradd --system --user-group --create-home --home-dir $R/home/$u --shell /usr/sbin/nologin $u" "$FAKE_STATE/calls"
    grep -qx "root: passwd -l $u" "$FAKE_STATE/calls"
  done
  [ "$(grep -c ': usermod\|: gpasswd' "$FAKE_STATE/calls")" -eq 0 ]
}

@test "--check asks for a read-only token of the one repository, revokes it and shows nothing of it" {
  installed
  : > "$BASE/api/requests.jsonl"
  check
  [ "$status" -eq 0 ]
  /usr/bin/python3 - "$BASE/api/requests.jsonl" <<'PY'
import json, sys
post, delete = [json.loads(l) for l in open(sys.argv[1])]
assert post["path"] == "/app/installations/188882411/access_tokens", post
assert post["signed"] and post["claims"]["iss"] == "6052903", post
assert post["body"] == {"repositories": ["fake-repo"], "permissions": {"pull_requests": "read"}}, post
assert delete == {"method": "DELETE", "path": "/installation/token", "revoked_the_token": True}, delete
PY
  no_secrets_shown
}

@test "--check changes nothing, ends with RESULT: PASS and tries the refused and the open sudo paths" {
  installed
  local before
  before="$(snapshot)"
  : > "$FAKE_STATE/calls"
  check
  [ "$status" -eq 0 ]
  [ "$(last_line)" = "RESULT: PASS" ]
  [ "$(snapshot)" = "$before" ]
  local L=/usr/local/lib/shogun-factory
  grep -qx "tester: sudo -k -n -u ghapp-review $L/review-gh" "$FAKE_STATE/calls"
  grep -qx "tester: sudo -k -n -u factory-review $L/review-run x" "$FAKE_STATE/calls"
  grep -qx "tester: sudo -k -n -u factory-review /usr/bin/id" "$FAKE_STATE/calls"
  [ "$(grep -cx "tester: sudo -k -n -u factory-review $L/review-run" "$FAKE_STATE/calls")" -eq 2 ]
  [[ "$output" == *"PASS  通る: tester → factory-review の review-run(形の誤りの頼みに bad_request)"* ]]
  [[ "$output" == *"PASS  通る: tester → factory-review の review-run(照らしの形の誤りの頼みに attest_result の bad_request)"* ]]
  grep -qx "factory-review: sudo -k -n -u ghapp-review $L/review-gh" "$FAKE_STATE/calls"
  grep -qx "root: runuser -u tester -- ls -- $R/home/factory-review" "$FAKE_STATE/calls"
  grep -qx "root: runuser -u tester -- ls -- $R/home/ghapp-review" "$FAKE_STATE/calls"
  [ "$(grep -c ': npm \|: useradd \|: userdel \|: chown \|: install ' "$FAKE_STATE/calls")" -eq 0 ]
  no_leftover_tmp
}

@test "running the same line again without the source key keeps the installed key and changes nothing" {
  installed
  local before
  before="$(snapshot)"
  : > "$FAKE_STATE/calls"
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(last_line)" = "RESULT: PASS" ]
  [[ "$output" == *"据え付け済みの鍵"*"をそのまま使う"* ]]
  [[ "$output" == *"入れ直さぬ"* ]]
  [ "$(snapshot)" = "$before" ]
  [ "$(grep -c ': npm \|: useradd ' "$FAKE_STATE/calls")" -eq 0 ]
}

@test "a new key replaces the installed one, and an older Claude Code is brought to the pinned version" {
  installed
  printf '#!/bin/sh\necho "2.0.0 (Claude Code)"\n' > "$CLAUDE"
  cp "$BASE/key2.pem" "$PEM"
  run bash "$S" "$PEM" <<< y
  echo "$output"
  [[ "$output" == *"据え付け済みの鍵は、この鍵に差し替わる"* ]]
  cmp "$KEY" "$BASE/key2.pem"
  [ ! -e "$PEM" ]
  [ "$("$CLAUDE" --version)" = "2.1.336 (Claude Code)" ]
  # the fake API only trusts the first key: the failing issue is reported
  [ "$status" -eq 1 ]
  [[ "$(last_line)" == "RESULT: FAIL(1 件"* ]]
}

@test "a source key under /mnt is removed with rm and the Windows side is called out before the result" {
  mkdir -p "$R/mnt/d/dl"
  mv "$PEM" "$R/mnt/d/dl/k.pem"
  own tester:tester "$R/mnt/d/dl" "$R/mnt/d/dl/k.pem"
  apply "$R/mnt/d/dl/k.pem"
  echo "$output"
  [ "$status" -eq 0 ]
  [ ! -e "$R/mnt/d/dl/k.pem" ]
  [[ "$output" == *"rm で消した(確実な消去ではない)"* ]]
  [[ "$output" == *"Windows の側で消せ"* ]]
  [ "$(last_line)" = "RESULT: PASS" ]
  cmp "$KEY" "$BASE/key.pem"
}

@test "a relative key path is read from where the line was typed" {
  cd "$T/dl"
  apply "reviewer.private-key.pem"
  echo "$output"
  [ "$status" -eq 0 ]
  [ ! -e "$PEM" ]
}

# --- refused before anything changes -------------------------------------

@test "a key the army user cannot delete is refused, since it would stay readable" {
  mkdir -p "$R/mnt/d/dl"
  cp "$BASE/key.pem" "$R/mnt/d/dl/k.pem"
  own tester:tester "$R/mnt/d/dl" "$R/mnt/d/dl/k.pem"
  chmod 555 "$R/mnt/d/dl"
  run bash "$S" "$R/mnt/d/dl/k.pem" <<< y
  chmod 755 "$R/mnt/d/dl"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"消せぬ"* ]]
  nothing_installed
}

@test "a bad source key is refused" {
  local before
  before="$(snapshot)"
  cp "$BASE/locked.pem" "$T/dl/locked.pem"
  echo "not a key" > "$T/dl/text.pem"
  : > "$T/dl/empty.pem"
  ln -s "$PEM" "$T/dl/link.pem"
  cp "$BASE/key.pem" "$T/dl/two.pem"
  ln "$T/dl/two.pem" "$T/dl/two-b.pem"
  local f
  for f in locked.pem text.pem empty.pem link.pem two.pem missing.pem; do
    run bash "$S" "$T/dl/$f" <<< y
    echo "$f: $output"
    [ "$status" -eq 1 ]
    [[ "$output" != *"この内容で進めるか"* ]]
  done
  run bash "$S" "$BASE/pub.txt" <<< y
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "a missing or broken source of another stage is refused" {
  mv "$FR/scripts/factory/review-gh" "$T/gh.keep"
  refused_before_anything "正本が普通のファイルでない"
  ln -s "$T/gh.keep" "$FR/scripts/factory/review-gh"
  refused_before_anything "正本が普通のファイルでない"
  rm -f -- "$FR/scripts/factory/review-gh"
  printf '#!/usr/bin/env python3\n' > "$FR/scripts/factory/review-gh"
  refused_before_anything "#!/usr/bin/python3 -I"
  printf '#!/usr/bin/python3 -I\ndef (:\n' > "$FR/scripts/factory/review-gh"
  refused_before_anything "形が壊れている"
  mv -f "$T/gh.keep" "$FR/scripts/factory/review-gh"
  echo '{broken' > "$FR/scripts/factory/review-settings.json"
  refused_before_anything "review-settings.json"
}

@test "settings without a usable reviewer model or effort are refused" {
  sed -i 's/effort: high/effort: extreme/' "$FR/config/settings.yaml"
  refused_before_anything "effort の字が不正"
  printf 'cli:\n  agents: {}\n' > "$FR/config/settings.yaml"
  refused_before_anything "cli.agents.gunshi"
}

@test "without the writer's key boundary, or with a registry source lacking app_login, nothing is changed" {
  sed -i '/app_login/d' "$FR/config/projects.yaml"
  refused_before_anything "app_login が無い"
  rm -f -- "$ETC/projects.yaml"
  refused_before_anything "鍵の境界が据わっておらぬ"
  sed -i '/^ghapp:/d' "$FAKE_STATE/passwd"
  refused_before_anything "利用者 ghapp が無い"
}

@test "a missing, empty or unreadable words list is refused without showing it" {
  printf 're:(\nzzfakeword\n' > "$WORDS_SRC"
  refused_before_anything "bad regular expression"
  [[ "$output" != *"zzfakeword"* ]]
  printf '# only a comment\n' > "$WORDS_SRC"
  refused_before_anything "the words file has no entries"
  rm -f -- "$WORDS_SRC"
  refused_before_anything "内部語の一覧が無い"
}

@test "an existing user with a login shell or another home, or shared groups, is refused" {
  local before
  before="$(snapshot)"
  echo "factory-review:x:998:998::$R/home/factory-review:/bin/bash" >> "$FAKE_STATE/passwd"
  run bash "$S" "$PEM" <<< y
  [[ "$output" == *"shell がログインできる形"* ]]
  sed -i '/^factory-review:/d' "$FAKE_STATE/passwd"
  echo "ghapp-review:x:998:998::/srv/elsewhere:/usr/sbin/nologin" >> "$FAKE_STATE/passwd"
  run bash "$S" "$PEM" <<< y
  [[ "$output" == *"home が違う"* ]]
  sed -i '/^ghapp-review:/d' "$FAKE_STATE/passwd"
  echo "factory-review:x:998:998::$R/home/factory-review:/usr/sbin/nologin" >> "$FAKE_STATE/passwd"
  echo "factory-review tester" > "$FAKE_STATE/groups_factory-review"
  run bash "$S" "$PEM" <<< y
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"群が重なっている"* ]]
  [ "$(snapshot)" = "$before" ]
}

@test "a sudoers draft that visudo rejects is never placed" {
  : > "$FAKE_STATE/visudo_draft_fail"
  apply "$PEM"
  [ "$status" -eq 1 ]
  [[ "$output" == *"下書きが visudo -cf の検査に通らぬ"* ]]
  nothing_installed
  cmp "$PEM" "$BASE/key.pem"
}

# --- failures while applying ---------------------------------------------

@test "if Claude Code cannot be installed no sudoers line is opened, and the same line finishes later" {
  : > "$FAKE_STATE/npm_fail"
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"途中で止まった(段: 6 審の Claude Code"* ]]
  [[ "$output" != *"RESULT: PASS"* ]]
  [ ! -e "$SUDOERS" ]
  cmp "$KEY" "$BASE/key.pem"
  no_leftover_tmp
  rm -f -- "$FAKE_STATE/npm_fail"
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(last_line)" = "RESULT: PASS" ]
}

@test "an installed Claude Code of another version than asked stops before the sudoers line" {
  echo "9.9.9" > "$FAKE_STATE/npm_version"
  apply "$PEM"
  [ "$status" -eq 1 ]
  [[ "$output" == *"--version が 2.1.336 でない"* ]]
  [ ! -e "$SUDOERS" ]
}

@test "if the key cannot be installed the source key stays and is called out" {
  echo "review.pem" > "$FAKE_STATE/install_fail"
  apply "$PEM"
  [ "$status" -eq 1 ]
  [[ "$output" == *"元の .pem はまだ残っている"* ]]
  cmp "$PEM" "$BASE/key.pem"
  [ ! -e "$SUDOERS" ]
}

@test "a failing whole-system visudo removes the new sudoers, or restores the previous one" {
  : > "$FAKE_STATE/visudo_full_fail"
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"今置いた sudoers は取り除いた"* ]]
  [ ! -e "$SUDOERS" ]
  rm -f -- "$FAKE_STATE/visudo_full_fail"
  echo "# the previous one" > "$SUDOERS"
  : > "$FAKE_STATE/visudo_full_fail"
  apply "$PEM"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sudoers は前の内容へ戻した"* ]]
  [ "$(cat "$SUDOERS")" = "# the previous one" ]
  no_leftover_tmp
}

# --- the registry copy is written by the key boundary script only ---------

boundary_calls() { cat "$FAKE_STATE/calls" 2>/dev/null | grep -c '^boundary: ' || true; }

@test "an up to date registry copy is left alone and the key boundary script is not called" {
  installed
  [[ "$output" == *"正本 config/projects.yaml と同じ(鍵の境界の script は呼ばぬ)"* ]]
  [ "$(boundary_calls)" = 0 ]
}

@test "a differing registry copy is shown before y, without calling anything on n" {
  old_registry_copy
  run bash "$S" "$PEM" <<< n
  echo "$output"
  [[ "$output" == *'+    app_login: "fake-writer[bot]"'*"この内容で進めるか"* ]]
  [[ "$output" == *"$(sha256sum < "$FR/scripts/factory/setup-key-boundary.sh" | cut -d' ' -f1)"* ]]
  [ "$(boundary_calls)" = 0 ]
  nothing_installed
  no_leftover_tmp
}

@test "a differing registry copy is renewed by the key boundary script before anything of the reviewer" {
  old_registry_copy
  run bash "$S" "$PEM" <<< $'y\ny'
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(last_line)" = "RESULT: PASS" ]
  [[ "$output" == *"stand-in boundary: plan"*"RESULT: PASS(stand-in boundary)"*"OK 0 "*"OK 1 利用者"* ]]
  [ "$(boundary_calls)" = 1 ]
  # run from the root-owned copy taken before y, not from the tree the agents can write
  grep -q "^boundary: args=--add-project peak-sim sudo_user=tester review_sudoers=no reviewer_user=no repo=$R/run/shogun-reviewer-setup\.[A-Za-z0-9]*/boundary$" "$FAKE_STATE/calls"
  cmp "$ETC/projects.yaml" "$FR/config/projects.yaml"
  no_leftover_tmp
}

@test "if the key boundary script is declined, fails or leaves the copy old, nothing of the reviewer is installed" {
  old_registry_copy
  run bash "$S" "$PEM" <<< $'y\nn'
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"--add-project peak-sim が止まった"* ]]
  [[ "$output" == *"元の .pem はまだ残っている"* ]]
  nothing_installed
  : > "$FAKE_STATE/boundary_fail"
  run bash "$S" "$PEM" <<< $'y\ny'
  [ "$status" -eq 1 ]
  [[ "$output" == *"RESULT: FAIL(stand-in boundary)"* ]]
  nothing_installed
  rm -f -- "$FAKE_STATE/boundary_fail"
  : > "$FAKE_STATE/boundary_noop"
  run bash "$S" "$PEM" <<< $'y\ny'
  [ "$status" -eq 1 ]
  [[ "$output" == *"写しが正本の内容になっておらぬ"* ]]
  nothing_installed
  cmp "$PEM" "$BASE/key.pem"
  no_leftover_tmp
}

# --- --check finds what is wrong ----------------------------------------

# add factory products (and one that is not) to the source registry and to its installed copy
more_products() { # <app_login line of factory-lens>
  cat >> "$FR/config/projects.yaml" <<YAML
  - id: portforio-v2
    factory: true
    remote: "https://github.com/fake-owner/fake-repo-2.git"
    app_login: "fake-writer[bot]"
  - id: factory-lens
    factory: true
    remote: "https://github.com/fake-owner/fake-repo-3.git"
    $1
  - id: not-a-product
    remote: "https://github.com/fake-owner/other.git"
YAML
  cp "$FR/config/projects.yaml" "$ETC/projects.yaml"
}

@test "--check looks at every factory: true product of the registry copy" {
  installed
  more_products 'app_login: "fake-writer[bot]"'
  : > "$BASE/api/requests.jsonl"
  check
  [ "$status" -eq 0 ]
  local id
  for id in peak-sim portforio-v2 factory-lens; do
    [[ "$output" == *"  PASS  登録簿の写しの $id は審に使える形"* ]]
    [[ "$output" == *"が通る: $id("* ]]
  done
  [[ "$output" != *"not-a-product"* ]]
  /usr/bin/python3 - "$BASE/api/requests.jsonl" <<'PY'
import json, sys
seen = [json.loads(l) for l in open(sys.argv[1])]
asked = [r["body"]["repositories"] for r in seen if r["method"] == "POST"]
assert asked == [["fake-repo"], ["fake-repo-2"], ["fake-repo-3"]], asked
assert [r["revoked_the_token"] for r in seen if r["method"] == "DELETE"] == [True] * 3, seen
PY
  no_secrets_shown
}

@test "--check names the product the review tool cannot use, and still looks at the others" {
  installed
  more_products '# no app_login'
  check_fails_with "登録簿の写しが審に使えぬ: factory-lens に app_login が無い"
  [[ "$output" == *"が通る: portforio-v2("* ]]
}

@test "--check fails when the registry copy differs from its source, and does not call the boundary script" {
  installed
  echo "# a later edit" >> "$FR/config/projects.yaml"
  check_fails_with "登録簿の写しが正本 config/projects.yaml と違う"
  [ "$(boundary_calls)" = 0 ]
}

@test "--check on a machine without the reviewer ends with RESULT: FAIL and changes nothing" {
  local before
  before="$(snapshot)"
  check
  [ "$status" -eq 1 ]
  [[ "$(last_line)" == "RESULT: FAIL("* ]]
  [[ "$output" == *"FAIL  利用者 factory-review が無い"* ]]
  [ "$(snapshot)" = "$before" ]
}

@test "--check fails when a user can log in, is not locked, or shares a group" {
  installed
  rm -f -- "$FAKE_STATE/locked_ghapp-review"
  check_fails_with "ghapp-review のパスワードが錠でない"
  : > "$FAKE_STATE/locked_ghapp-review"
  echo "tester sudo ghapp-review" > "$FAKE_STATE/groups_tester"
  check_fails_with "群が重なっている"
  echo "tester sudo" > "$FAKE_STATE/groups_tester"
  echo "ghapp-review ghapp" > "$FAKE_STATE/groups_ghapp-review"
  check_fails_with "ghapp-review と ghapp が群 ghapp を共に持つ"
  rm -f -- "$FAKE_STATE/groups_ghapp-review"
  sed -i 's|\(factory-review:.*:\)/usr/sbin/nologin|\1/bin/bash|' "$FAKE_STATE/passwd"
  check_fails_with "factory-review の shell が nologin でない"
}

@test "--check fails when the army user can read the key, a home or the words list" {
  installed
  chmod 755 "$R/home/ghapp-review" "$R/home/ghapp-review/keys"
  chmod 644 "$KEY"
  check_fails_with "tester が test -r を通る(境界が破れている)  $KEY"
  check_fails_with "tester が ls できる(境界が破れている)  $R/home/ghapp-review"
  chmod 700 "$R/home/ghapp-review" "$R/home/ghapp-review/keys"
  chmod 600 "$KEY"
  chmod 644 "$ETC/review-leak-words.txt"
  check_fails_with "tester が test -r を通る(境界が破れている)  $ETC/review-leak-words.txt"
}

@test "--check fails when a root-owned file or the way to it can be written, or differs from its source" {
  installed
  chmod 777 "$LIB"
  check_fails_with "道すがらに緩い所がある"
  chmod 755 "$LIB"
  echo "# changed after the install" >> "$FR/scripts/factory/review-prompt.md"
  check_fails_with "正本と違うか無い: $LIB/review-prompt.md"
}

@test "--check fails when a config, the model, the words copy or the sudoers file differs" {
  installed
  sed -i 's/model: claude-opus-5-5/model: claude-haiku-5-5/' "$FR/config/settings.yaml"
  check_fails_with "review-run.conf が無いか、定めの字"
  sed -i 's/model: claude-haiku-5-5/model: claude-opus-5-5/' "$FR/config/settings.yaml"
  echo "newword" >> "$WORDS_SRC"
  check_fails_with "内部語の一覧の写しが元と違う"
  sed -i '/newword/d' "$WORDS_SRC"
  chmod 640 "$SUDOERS"
  echo "tester ALL = (root) NOPASSWD: ALL" >> "$SUDOERS"
  chmod 440 "$SUDOERS"
  check_fails_with "sudoers が無いか、定めの字と違う"
}

@test "--check fails when sudo lets a refused call through" {
  installed
  : > "$FAKE_STATE/sudo_open"
  check_fails_with "パスワードなしで通ってしまう: tester から ghapp-review の review-gh"
  check_fails_with "パスワードなしで通ってしまう: tester から factory-review の id"
  check_fails_with "パスワードなしで通ってしまう: 引数つきの review-run"
}

@test "--check fails when one of the two open paths does not answer" {
  installed
  chmod 640 "$SUDOERS"
  sed -i '/NOPASSWD: FACTORY_REVIEW_GH/d' "$SUDOERS"
  chmod 440 "$SUDOERS"
  check_fails_with "factory-review → ghapp-review の review-gh が期待の返りでない"
}

@test "--check fails when the installed review-run does not know the attestation" {
  # a review-run from before the attestation: it answers every request as a review
  cat > "$FR/scripts/factory/review-run" <<'PY'
#!/usr/bin/python3 -I
import sys
sys.stdin.read()
print('{"type":"review_result","version":1,"outcome":"bad_request"}')
sys.exit(2)
PY
  apply "$PEM"
  echo "$output"
  [ "$status" -eq 1 ]
  check_fails_with "tester → factory-review の review-run が照らしの頼みに期待の返りでない"
  [ "$(printf '%s\n' "$output" | grep -c '  FAIL  ')" -eq 1 ]
}

@test "--check fails when the token cannot be issued, is wider than asked or cannot be revoked" {
  installed
  echo http401 > "$BASE/api/mode"
  check_fails_with "GitHub の返りが HTTP 401"
  no_secrets_shown
  echo wide > "$BASE/api/mode"
  : > "$BASE/api/requests.jsonl"
  check_fails_with "発行された権限が頼み(pull_requests: read)と違う"
  grep -q '"revoked_the_token": true' "$BASE/api/requests.jsonl"
  no_secrets_shown
  echo norevoke > "$BASE/api/mode"
  check_fails_with "読みだけの発行が通らぬ"
  no_secrets_shown
}

@test "--check fails when the reviewer's claude is missing" {
  installed
  rm -f -- "$CLAUDE"
  check_fails_with "審の claude が無い"
}

fake_claude() { # <shell body of the reviewer's claude>
  printf '#!/bin/sh\n%s\n' "$1" > "$CLAUDE"
}

@test "--check passes when the reviewer's claude is the pinned version" {
  installed
  check
  [ "$status" -eq 0 ]
  [ "$(last_line)" = "RESULT: PASS" ]
  [[ "$output" == *"  PASS  審の claude の版が固定の版 2.1.336 と一致: 2.1.336 (Claude Code)"* ]]
}

@test "--check fails when the reviewer's claude is of another version, and shows both versions" {
  installed
  local v
  # a newer one, and one that only starts with the same digits
  for v in 2.1.340 2.1.3360; do
    fake_claude "echo '$v (Claude Code)'"
    check_fails_with "審の claude の版が固定の版と違う: 今 $v (Claude Code)・固定 2.1.336"
  done
}

@test "--check fails when the reviewer's claude does not tell its version" {
  installed
  fake_claude "exit 1"
  check_fails_with "審の claude の --version が返らぬ"
  fake_claude "exit 0"
  check_fails_with "審の claude の --version が返らぬ"
}

# --- uninstall ------------------------------------------------------------

@test "--uninstall answered with anything but y changes nothing" {
  installed
  local before
  before="$(snapshot)"
  run bash "$S" --uninstall <<< n
  [ "$status" -eq 1 ]
  [[ "$output" == *"これから外すこと"* ]]
  [ "$(snapshot)" = "$before" ]
}

@test "--uninstall removes the sudoers first, then the copies and the two users, and keeps the writer's side" {
  installed
  local keep
  keep="$(cat "$ETC/projects.yaml" "$LIB/issue-token" "$R/etc/sudoers.d/shogun-factory")"
  : > "$FAKE_STATE/calls"
  run bash "$S" --uninstall <<< y
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(last_line)" = "RESULT: UNINSTALLED" ]
  nothing_installed
  local f
  for f in review_leak_gate.py review-mcp review-run review-prompt.md review-settings.json review-mcp.json; do
    [ ! -e "$LIB/$f" ]
  done
  [ ! -e "$ETC/review-run.conf" ]
  [ "$(cat "$ETC/projects.yaml" "$LIB/issue-token" "$R/etc/sudoers.d/shogun-factory")" = "$keep" ]
  [ "$(grep -c '^ghapp:' "$FAKE_STATE/passwd")" -eq 1 ]
  [ "$(grep -c '^factory-review:\|^ghapp-review:' "$FAKE_STATE/passwd")" -eq 0 ]
  grep -qx "root: userdel --remove factory-review" "$FAKE_STATE/calls"
  grep -qx "root: userdel --remove ghapp-review" "$FAKE_STATE/calls"
  # a second run finds nothing left and still succeeds
  run bash "$S" --uninstall <<< y
  [ "$status" -eq 0 ]
}

@test "--uninstall that stops half way has already closed the sudoers lines" {
  installed
  : > "$FAKE_STATE/userdel_fail"
  run bash "$S" --uninstall <<< y
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"途中で止まった(段: 3 利用者"* ]]
  [ ! -e "$SUDOERS" ]
  installed_again() { rm -f -- "$FAKE_STATE/userdel_fail"; run bash "$S" --uninstall <<< y; }
  installed_again
  [ "$status" -eq 0 ]
  nothing_installed
}

@test "--uninstall removes the sudoers before anything else can fail" {
  installed
  chmod 555 "$LIB"
  run bash "$S" --uninstall <<< y
  chmod 755 "$LIB"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"途中で止まった(段: 2 root 持ちの写し"* ]]
  [ ! -e "$SUDOERS" ]
  [ -e "$LIB/review-gh" ]
  [ -e "$KEY" ]
}

@test "--uninstall does not delete a user whose home is not the expected one" {
  echo "factory-review:x:998:998::/srv/elsewhere:/usr/sbin/nologin" >> "$FAKE_STATE/passwd"
  run bash "$S" --uninstall <<< y
  [ "$status" -eq 1 ]
  [[ "$output" == *"この script は消さぬ"* ]]
  grep -q '^factory-review:' "$FAKE_STATE/passwd"
}
