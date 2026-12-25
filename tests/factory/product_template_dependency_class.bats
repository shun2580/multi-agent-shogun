#!/usr/bin/env bats
# Tests for the CI entry of an unattended dependency update in templates/factory-product/repo:
# the job "dependency-class" of ci.yml, scripts/ci/dependency-class.sh, scripts/ci/check-lock-only.sh and the step of
# the "ci" job that holds a standing approval to the verdict.
#
# The step of ci.yml is taken out of the workflow and run in a throw-away repository whose HEAD is the merge commit of a
# base and a head, as actions/checkout leaves it. The audit and the scripts of the languages are fakes of the agreed
# form (they read what to answer from a control directory): nothing here uses Docker, the network or a real token.
#
# The names of the tests start with the group of the acceptance examples: common, adv, shape, line, ci.

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # DEPENDENCY_CLASS_TEMPLATE lets a changed copy of the template be tested, to show that these tests bite
  TPL="${DEPENDENCY_CLASS_TEMPLATE:-$REPO/templates/factory-product/repo}"
  CASES="${DEP_SHAPE_CASES:-$REPO/tests/factory/dep_shape_cases.yaml}"
  P="$BATS_TEST_TMPDIR/product"
  C="$BATS_TEST_TMPDIR/control"
  export GIT_CONFIG_NOSYSTEM=1
}

# world [<python statements>]: the product repository. The statements may change base and head (path -> text) and
# main_after (files changed on the base branch after the pull request left it), with the helpers below.
world() {
  rm -rf -- "${P:?}" "${C:?}"
  mkdir -p "$P" "$C"
  cat > "$C/report.json" <<'EOF'
{"schema":1,"base":[["composer.lock","acme/http","GHSA-http","high",true]],"head":[],"refused":[]}
EOF
  python3 - "$TPL" "$P" "$C" "${1:-}" <<'PY'
import json
import os
import shutil
import subprocess
import sys

tpl, repo, control, change = sys.argv[1:5]
env = dict(os.environ, HOME=control, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.test",
           GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.test")


def git(*args):
    return subprocess.run(["git", "-C", repo, *args], env=env, check=True, capture_output=True, text=True).stdout.strip()


def package(name, version, require=None):
    ref = "ref-%s-%s" % (name.replace("/", "-"), version)
    item = {"name": name, "version": version, "type": "library",
            "source": {"type": "git", "url": "https://github.com/%s.git" % name, "reference": ref},
            "dist": {"type": "zip", "url": "https://api.github.com/repos/%s/zipball/%s" % (name, ref), "reference": ref}}
    if require:
        item["require"] = require
    return item


def composer_lock(packages, dev=()):
    return json.dumps({"content-hash": "h", "packages": list(packages), "packages-dev": list(dev)}, indent=1) + "\n"


def lock_of(versions, require=None):
    """acme/http requires acme/log; acme/other stands alone; acme/unit is for development."""
    v = dict({"http": "1.2.3", "log": "1.0.0", "other": "3.0.0", "unit": "2.0.0"}, **versions)
    return composer_lock(
        [package("acme/http", v["http"], require if require is not None else {"php": "^8.1", "acme/log": "^1.0"}),
         package("acme/log", v["log"]), package("acme/other", v["other"])],
        [package("acme/unit", v["unit"])])


def npm_lock(versions):
    v = dict({"left": "1.0.0", "sub": "2.0.0", "lone": "1.0.0", "inner": "1.0.0"}, **versions)

    def node(name, version, **more):
        return dict({"version": version, "resolved": "https://registry.npmjs.org/%s/-/%s-%s.tgz" % (name, name, version),
                     "integrity": "sha512-%s==" % (name + version).replace(".", "").replace("-", "")}, **more)

    return json.dumps({"name": "demo", "lockfileVersion": 3, "requires": True, "packages": {
        "": {"name": "demo", "dependencies": {"left": "^1.0.0", "lone": "^1.0.0"}},
        "node_modules/left": node("left", v["left"], dependencies={"sub": "^2.0.0"}),
        "node_modules/left/node_modules/sub": node("sub", v["inner"]),
        "node_modules/lone": node("lone", v["lone"]),
        "node_modules/sub": node("sub", v["sub"]),
    }}, indent=1) + "\n"


def go_files(versions):
    v = dict({"net": "v1.0.0", "text": "v1.0.0"}, **versions)
    mod = "module example.test/app\n\nrequire (\n\texample.test/net %s\n\texample.test/text %s // indirect\n)\n" % (v["net"], v["text"])
    sums = "".join("example.test/%s %s h1:%s\nexample.test/%s %s/go.mod h1:%smod\n" % (n, v[n], v[n], n, v[n], v[n])
                   for n in ("net", "text"))
    return {"go.mod": mod, "go.sum": sums}


def put(files):
    for path, text in files.items():
        full = os.path.join(repo, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as handle:
            handle.write(text)


audit = r"""#!/usr/bin/env bash
control="@CONTROL@"
base="" report=""
for arg in "$@"; do
    case $arg in --base=*) base=${arg#*=} ;; --report=*) report=${arg#*=} ;; esac
done
env > "$control/audit-env.txt"
for f in composer.lock package-lock.json go.mod; do
    [ -f "$f" ] && cp "$f" "$control/audit-head-$f"
    git cat-file -e "$base:$f" 2>/dev/null && git show "$base:$f" > "$control/audit-base-$f"
done
[ -f "$control/audit.sh" ] && . "$control/audit.sh"
[ -f "$control/report.json" ] && cp "$control/report.json" "$report"
exit "$(cat "$control/audit.status" 2>/dev/null || echo 0)"
""".replace("@CONTROL@", control)

language = r"""#!/usr/bin/env bash
control="@CONTROL@"
env > "$control/lang-env.txt"
if [ -f "$control/lang.sh" ]; then . "$control/lang.sh"; fi
python3 -I - "$1" "$2" "$control" "@LANG@" <<'FAKE'
import json
import os
import shutil
import sys

request = json.load(open(sys.argv[1]))
control, language = sys.argv[3], sys.argv[4]
number = len([n for n in os.listdir(control) if n.startswith("request-")])
json.dump(dict(request, language=language), open("%s/request-%d.json" % (control, number), "w"))
shutil.copytree(request["repo"], "%s/seen-repo-%d" % (control, number))
shutil.copytree(request["headdir"], "%s/seen-head-%d" % (control, number))
answer = {"packages": [{"node": p["node"], "name": p["name"], "class": "A", "reason": "",
                        "published": "2026-01-01T00:00:00+00:00", "emptied": 3, "read": 0} for p in request["packages"]],
          "controls": {"compare": "ok", "read": "ok"}}
if os.path.exists(control + "/answer.py"):
    exec(open(control + "/answer.py").read())
json.dump(answer, open(sys.argv[2], "w"))
FAKE
""".replace("@CONTROL@", control)

base = {"composer.json": '{"require": {"acme/http": "^1.2"}}\n', "composer.lock": lock_of({}),
        ".github/dependency-class.json": '{"schema":1,"products":{},"locks":[{"lock":"composer.lock","ships":"prod"}]}\n',
        "README.md": "demo\n", "scripts/ci/audit-dependencies.sh": audit}
for lang in ("php", "go", "js"):
    base["scripts/ci/dependency-class/%s.sh" % lang] = language.replace("@LANG@", lang)
for name in ("dependency-class.sh", "check-lock-only.sh"):
    base["scripts/ci/" + name] = open(os.path.join(tpl, "scripts/ci", name), encoding="utf-8").read()
head = dict(base)
head["composer.lock"] = lock_of({"http": "1.2.4"})
main_after = {}
exec(change)

git("init", "-q", "-b", "main")
put(base)
git("add", "--all")
git("commit", "-qm", "base")
git("checkout", "-q", "-b", "change")
for path in set(base) - set(head):
    os.remove(os.path.join(repo, path))
put(head)
git("add", "--all")
git("commit", "-qm", "head", "--allow-empty")
open(control + "/head", "w").write(git("rev-parse", "HEAD"))
git("checkout", "-q", "main")
if main_after:
    put(main_after)
    git("add", "--all")
    git("commit", "-qm", "main moves on")
open(control + "/base", "w").write(git("rev-parse", "HEAD"))
git("checkout", "-q", "--detach", "main")
git("merge", "-q", "--no-ff", "-m", "merge", "change")
PY
}

# classify [VAR=value ...]: run the step of the job "dependency-class" in the product repository, as a runner does.
classify() {
  python3 - "$TPL/.github/workflows/ci.yml" "$BATS_TEST_TMPDIR/step.sh" <<'PY'
import sys

import yaml

steps = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]["dependency-class"]["steps"]
found = [s for s in steps if s.get("id") == "classify"]
assert len(found) == 1 and found[0]["env"] == {"HEAD_SHA": "${{ github.event.pull_request.head.sha }}"}
open(sys.argv[2], "w").write(found[0]["run"])
PY
  rm -rf -- "${BATS_TEST_TMPDIR:?}/runner"
  mkdir -p "$BATS_TEST_TMPDIR/runner"
  : > "$BATS_TEST_TMPDIR/runner/output"
  cd "$P" || return 1
  run env -i PATH="$PATH" HOME="$C" GIT_CONFIG_NOSYSTEM=1 RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" \
    GITHUB_OUTPUT="$BATS_TEST_TMPDIR/runner/output" GITHUB_TOKEN=fake-token-value \
    HEAD_SHA="$(cat "$C/head")" "$@" bash --noprofile --norc -e "$BATS_TEST_TMPDIR/step.sh"
  cd "$REPO" || return 1
}

# field <python expression of d>: from the one line of the last run. Fails when there is not exactly one.
field() {
  python3 - "$1" "$output" <<'PY'
import json
import sys

lines = [l for l in sys.argv[2].split("\n") if l.startswith("dependency-class: ")]
if len(lines) != 1:
    sys.exit("lines of the verdict: %d" % len(lines))
d = json.loads(lines[0][len("dependency-class: "):])
value = eval(sys.argv[1])
print(value if isinstance(value, str) else json.dumps(value))
PY
}

# owner <reason code>: the run wrote its line, succeeded, and the verdict is "owner" with that reason.
owner() {
  [ "$status" -eq 0 ] || { echo "status $status"; echo "$output"; return 1; }
  [ "$(field 'd["verdict"]')" = owner ] || { echo "$output"; return 1; }
  [ "$(field "'$1' in d['reasons']")" = true ] || { echo "expected the reason $1"; echo "$output"; return 1; }
  grep -qx 'verdict=owner' "$BATS_TEST_TMPDIR/runner/output"
}

auto() {
  [ "$status" -eq 0 ] || { echo "status $status"; echo "$output"; return 1; }
  [ "$(field 'd["verdict"]')" = auto ] || { echo "$output"; return 1; }
  [ "$(field 'd["reasons"]')" = '[]' ] || return 1
  grep -qx 'verdict=auto' "$BATS_TEST_TMPDIR/runner/output"
}

answer() { printf '%s\n' "$1" > "$C/answer.py"; }
report() { printf '%s\n' "$1" > "$C/report.json"; }

# two_raised: http and, because it requires it, log go up
two_raised() { world 'head["composer.lock"]=lock_of({"http":"1.2.4","log":"1.0.1"})'; }

# ---------------------------------------------------------------- the line

@test "line: a fix of which nothing is shipped is auto, and the line has the agreed form" {
  two_raised
  classify
  echo "$output"
  auto
  [ "$(field 'sorted(d)')" = '["advisories", "applies", "base", "head", "packages", "reasons", "schema", "verdict"]' ]
  [ "$(field 'd["base"]')" = "$(cat "$C/base")" ]
  [ "$(field 'd["head"]')" = "$(cat "$C/head")" ]
  [ "$(field 'd["schema"] == 1 and d["applies"] is True')" = true ]
  [ "$(field '[[p["lock"],p["node"],p["name"],p["from"],p["to"],p["class"],p["published"]] for p in d["packages"]]')" = \
    '[["composer.lock", "acme/http", "acme/http", "1.2.3", "1.2.4", "A", "2026-01-01T00:00:00+00:00"], ["composer.lock", "acme/log", "acme/log", "1.0.0", "1.0.1", "A", "2026-01-01T00:00:00+00:00"]]' ]
  [ "$(field 'd["advisories"]')" = '{"before": [["composer.lock", "acme/http", "GHSA-http"]], "fixed": [["composer.lock", "acme/http", "GHSA-http"]], "added": []}' ]
  grep -qx 'applies=true' "$BATS_TEST_TMPDIR/runner/output"
}

@test "line: the script of a language gets a plain copy of the base commit, the files of the head, and the agreed request" {
  world
  classify
  auto
  [ "$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); print(sorted(r), r["language"], r["lock"], r["packages"], r["declaration"]["locks"][0]["ships"])' "$C/request-0.json")" = \
    "['declaration', 'headdir', 'language', 'lock', 'packages', 'repo'] php composer.lock [{'node': 'acme/http', 'name': 'acme/http', 'from': '1.2.3', 'to': '1.2.4'}] prod" ]
  [ ! -e "$C/seen-repo-0/.git" ]
  # what is installed is what the base branch locks, not what the pull request brings
  grep -q '"version": "1.2.3"' "$C/seen-repo-0/composer.lock"
  run grep -c '1\.2\.4' "$C/seen-repo-0/composer.lock"
  [ "$output" = 0 ]
  grep -q '"version": "1.2.4"' "$C/seen-head-0/composer.lock"
  [ "$(cd "$C/seen-head-0" && find . -type f | sort | tr '\n' ' ')" = "./composer.json ./composer.lock " ]
  # the audit compares the base commit with its copy that has the lock of the head
  grep -q '"version": "1.2.3"' "$C/audit-base-composer.lock"
  grep -q '"version": "1.2.4"' "$C/audit-head-composer.lock"
}

@test "line: a pull request that changes no dependency file says applies false, and nothing is called" {
  world 'head=dict(base); head["README.md"]="more\n"'
  classify
  owner not_a_dependency_update
  [ "$(field 'd["applies"] is False and d["packages"] == []')" = true ]
  grep -qx 'applies=false' "$BATS_TEST_TMPDIR/runner/output"
  [ ! -e "$C/audit-env.txt" ]
  [ ! -e "$C/lang-env.txt" ]
}

@test "line: a push has no head of a pull request: no line, no output, success" {
  world
  classify HEAD_SHA=
  [ "$status" -eq 0 ]
  [[ "$output" == *"no pull request"* ]]
  [ ! -s "$BATS_TEST_TMPDIR/runner/output" ]
  run field 'd'
  [ "$status" -ne 0 ]
}

@test "line: more than 100 packages, or more than 32000 bytes, is too_large and the line stays short" {
  local count name
  for spec in "101 p" "60 $(printf 'n%.0s' $(seq 260))"; do
    count=${spec%% *} name=${spec#* }
    world "
def many(version):
    return composer_lock([package('acme/%s%d' % ('$name', i), version) for i in range($count)])
base['composer.lock']=many('1.0.0'); head['composer.lock']=many('1.0.1')"
    report '{"schema":1,"base":[["composer.lock","acme/'"$name"'0","G","high",true]],"head":[],"refused":[]}'
    classify
    owner too_large
    [ "$(field 'd["packages"] == []')" = true ]
    [ "$(printf '%s\n' "$output" | grep '^dependency-class: ' | wc -c)" -le 32100 ]
  done
}

@test "line: a line that is too long for a fix that would otherwise be auto says owner, also in the output" {
  local name
  name=$(printf 'n%.0s' $(seq 260))
  world "
def many(version):
    return composer_lock([package('acme/%s%d' % ('$name', i), version) for i in range(60)])
base['composer.lock']=many('1.0.0'); head['composer.lock']=many('1.0.1')"
  # every raised package had a gone advisory: nothing but the length stands against the merge
  report "$(python3 -c 'import json,sys; print(json.dumps({"schema":1,"base":[["composer.lock","acme/%s%d" % (sys.argv[1], i),"G","high",True] for i in range(60)],"head":[],"refused":[]}))' "$name")"
  classify
  owner too_large
  [ "$(field 'd["reasons"]')" = '["too_large"]' ]
  run grep -c '^verdict=auto' "$BATS_TEST_TMPDIR/runner/output"
  [ "$output" = 0 ]
}

# ---------------------------------------------------------------- common

@test "common: a package of which no file was taken away is owner, and so is one that was read" {
  world
  answer 'answer["packages"][0]["emptied"]=0'
  classify
  owner nothing_removed
  world
  answer 'answer["packages"][0]["read"]=1'
  classify
  owner read_while_building
  # also for a lock that ships nothing
  world 'base[".github/dependency-class.json"]=base[".github/dependency-class.json"].replace("prod","none"); head[".github/dependency-class.json"]=base[".github/dependency-class.json"]'
  answer 'answer["packages"][0]["emptied"]=0'
  classify
  owner nothing_removed
}

@test "common: a control of the reading or of the comparison that does not hold, or is missing, is owner" {
  local change
  for change in 'answer["controls"]["read"]="failed"' 'answer["controls"]["compare"]="failed"' \
    'del answer["controls"]["read"]' 'del answer["controls"]["compare"]' 'del answer["controls"]' \
    'answer["controls"]={}' 'answer["controls"]["other"]="failed"'; do
    world
    answer "$change"
    classify
    echo "$change"
    [ "$(field 'd["verdict"]')" = owner ]
    [ "$(field 'd["reasons"] in (["controls_failed"], ["bad_answer"])')" = true ]
  done
}

@test "common: the reasons a script gives stay in the line when its controls did not hold" {
  world
  answer 'answer["controls"]={"compare":"not_run","read":"not_run"}; answer["packages"][0].update({"class":"owner","reason":"not_declared","published":None,"emptied":0})'
  classify
  owner not_declared
  [ "$(field 'd["reasons"]')" = '["controls_failed", "not_declared"]' ]
}

@test "common: each package keeps the reason of its script in the line when a control did not hold" {
  two_raised
  answer 'answer["controls"]["compare"]="failed"; [p.update({"class":"owner","reason":"shipped"}) for p in answer["packages"]]'
  classify
  owner shipped
  [ "$(field '[(p["class"], p["reason"]) for p in d["packages"]]')" = '[["owner", "shipped"], ["owner", "shipped"]]' ]
  [ "$(field 'd["reasons"]')" = '["controls_failed", "shipped"]' ]
}

@test "common: a package that a script calls A, or gives no code for, is not A when a control did not hold" {
  two_raised
  answer 'answer["controls"]["read"]="failed"; answer["packages"][1].update({"class":"owner","reason":"No Code"})'
  classify
  owner controls_failed
  [ "$(field '[(p["class"], p["reason"]) for p in d["packages"]]')" = '[["owner", "controls_failed"], ["owner", "controls_failed"]]' ]
}

@test "common: an answer for other packages gives no reason to any package when a control did not hold" {
  local change
  for change in 'answer["packages"].pop()' 'answer["packages"][0]["name"]="acme/elsewhere"' \
    'answer["packages"].append(dict(answer["packages"][0]))' 'answer["packages"]=[1,2]' 'answer["packages"]={}' \
    'del answer["packages"][0]["node"]' 'answer["packages"][0]["node"]=[]'; do
    two_raised
    answer "[p.update({'class':'owner','reason':'shipped'}) for p in answer['packages']]; answer['controls']['compare']='failed'; $change"
    classify
    echo "$change"
    [ "$(field 'd["verdict"]')" = owner ]
    [ "$(field '[p["reason"] for p in d["packages"]]')" = '["not_judged", "not_judged"]' ]
    [ "$(field '"controls_failed" in d["reasons"] and "tool_failed" not in d["reasons"]')" = true ]
  done
}

@test "common: an answer that does not name the same packages as the request is owner" {
  local change
  for change in 'answer["packages"].pop()' 'answer["packages"].append(dict(answer["packages"][0]))' \
    'answer["packages"][0]["name"]="acme/elsewhere"' 'answer["packages"][0]["node"]="acme/elsewhere"' \
    'answer["packages"][1]=dict(answer["packages"][0])' 'answer["packages"][0]["class"]="B"' \
    'del answer["packages"][0]["emptied"]' 'answer["packages"][0]["read"]=False' \
    'answer["packages"][0]["published"]="yesterday"' 'del answer["packages"][0]["published"]'; do
    two_raised
    answer "$change"
    classify
    echo "$change"
    [ "$(field 'd["verdict"]')" = owner ]
    [ "$(field 'd["reasons"] in (["answer_mismatch"], ["bad_answer"])')" = true ]
  done
}

@test "common: one package that is not of the kind makes the whole pull request owner" {
  two_raised
  answer 'answer["packages"][1].update({"class":"owner","reason":"shipped"})'
  classify
  owner shipped
  [ "$(field '[p["class"] for p in d["packages"]]')" = '["A", "owner"]' ]
}

@test "common: no declaration, a broken one, or one of another schema is not_declared" {
  local change
  for change in 'del base[".github/dependency-class.json"]; del head[".github/dependency-class.json"]' \
    'base[".github/dependency-class.json"]="{"' \
    'base[".github/dependency-class.json"]="{\"schema\":1,\"schema\":1}"' \
    'base[".github/dependency-class.json"]="{\"schema\":2}"' 'base[".github/dependency-class.json"]="[]"'; do
    world "$change
head['.github/dependency-class.json']=base.get('.github/dependency-class.json') or head.pop('.github/dependency-class.json', None) or ''
if '.github/dependency-class.json' not in base: head.pop('.github/dependency-class.json', None)"
    classify
    echo "$change"
    owner not_declared
    [ ! -e "$C/lang-env.txt" ]
  done
}

@test "common: a pull request cannot bring its own declaration" {
  world 'del base[".github/dependency-class.json"]'
  classify
  owner other_file
  [ ! -e "$C/lang-env.txt" ]
}

@test "common: a tool that fails, writes no answer, or is not there is owner" {
  world
  echo 'exit 1' > "$C/lang.sh"
  classify
  owner tool_failed
  world
  echo 'exit 0' > "$C/lang.sh"
  classify
  owner bad_answer
  world 'del base["scripts/ci/dependency-class/php.sh"]; del head["scripts/ci/dependency-class/php.sh"]'
  classify
  owner tool_missing
  world 'del base["scripts/ci/check-lock-only.sh"]; del head["scripts/ci/check-lock-only.sh"]'
  classify
  owner shape_failed
}

@test "common: an answer that is a link, or larger than 8 MiB, is owner" {
  world
  # the script of the language writes through the link: the answer itself is complete and says A
  echo 'ln -s "$2.real" "$2"' > "$C/lang.sh"
  classify
  owner bad_answer
  world
  answer 'answer["padding"]="x" * (8 * 1024 * 1024)'
  classify
  owner bad_answer
}

@test "common: a check of the form that does not say the same with its exit status and its file is shape_failed" {
  local status_of ok reasons want n=0
  while IFS='|' read -r status_of ok reasons want; do
    n=$((n + 1))
    world "
found = '{\"ok\": $ok, \"reasons\": $reasons, \"packages\": [{\"lock\": \"composer.lock\", \"node\": \"acme/http\", \"name\": \"acme/http\", \"from\": \"1.2.3\", \"to\": \"1.2.4\"}]}'
stub = '#!/usr/bin/env bash\nfor a; do case \$a in --json=*) printf %s \'' + found + '\' > \"\${a#--json=}\";; esac; done\nexit $status_of\n'
base['scripts/ci/check-lock-only.sh'] = head['scripts/ci/check-lock-only.sh'] = stub"
    classify
    echo "exit $status_of ok $ok reasons $reasons"
    if [ "$want" = auto ]; then
      # the control: the stand-in is read when it agrees with itself
      auto
    else
      owner "$want"
      [ ! -e "$C/audit-env.txt" ]
    fi
  done <<'EOF'
0|true|[]|auto
1|true|[]|shape_failed
0|false|["other_file"]|shape_failed
0|true|["other_file"]|shape_failed
1|false|[]|shape_failed
EOF
  [ "$n" -eq 5 ]
}

@test "common: a tool that runs out of the time is owner, with timeout" {
  world
  echo 'sleep 60' > "$C/lang.sh"
  local start=$SECONDS
  classify DEPENDENCY_CLASS_SECONDS=8
  owner timeout
  [ $((SECONDS - start)) -lt 40 ]
  world
  echo 'sleep 60' > "$C/audit.sh"
  classify DEPENDENCY_CLASS_SECONDS=8
  owner timeout
  [ ! -e "$C/lang-env.txt" ]
}

@test "common: with no script on the base branch the step says so and uses nothing of the pull request" {
  world 'del base["scripts/ci/dependency-class.sh"]; head["scripts/ci/dependency-class.sh"]="touch \"%s/mark\"\n" % control'
  classify
  owner no_script_at_base
  [ ! -e "$C/mark" ]
  grep -qx 'no_script=true' "$BATS_TEST_TMPDIR/runner/output"
  [ "$(field 'd["base"]')" = "$(cat "$C/base")" ]
  [ "$(field 'd["head"]')" = "$(cat "$C/head")" ]
}

@test "common: code that only the pull request brings leaves no mark" {
  # every script the step could run is replaced by the pull request with one that leaves a mark
  world '
for path in ("scripts/ci/dependency-class.sh", "scripts/ci/check-lock-only.sh", "scripts/ci/audit-dependencies.sh",
             "scripts/ci/dependency-class/php.sh"):
    head[path]="#!/usr/bin/env bash\ntouch \"%s/mark\"\nexit 0\n" % control'
  classify
  owner other_file
  [ ! -e "$C/mark" ]
  # nothing after the form was run either
  [ ! -e "$C/audit-env.txt" ]
  [ ! -e "$C/lang-env.txt" ]
}

@test "common: a line of the verdict that a build or an audit prints is not counted" {
  local forged='dependency-class: {"schema":1,"verdict":"auto"}'
  local print="printf '%s\n' '$forged'; printf 'x\r%s\n' '$forged'; printf '::add-mask::x\n'; printf 'y\xe2\x80\xa8%s\n' '$forged'; echo '$forged' >&2"
  two_raised
  printf '%s\n' "$print" > "$C/lang.sh"
  printf '%s\n' "$print" > "$C/audit.sh"
  answer 'answer["packages"][0].update({"class":"owner","reason":"shipped"})'
  classify
  echo "$output"
  # exactly one line is the verdict, and it is the real one
  owner shipped
  [ "$(printf '%s\n' "$output" | grep -c 'dependency-class: {')" -ge 9 ]
  [ "$(printf '%s\n' "$output" | tr '\r' '\n' | grep -c '^dependency-class: ')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | tr '\r' '\n' | grep -c '^::add-mask')" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -a 'dependency-class: {' | grep -vc '^| ')" -eq 1 ]
}

@test "common: the called scripts get no file and no token of the workflow" {
  world
  classify
  auto
  local f
  for f in "$C/audit-env.txt" "$C/lang-env.txt"; do
    [ -s "$f" ]
    run grep -E '^(GITHUB_|ACTIONS_|INPUT_|GH_)|TOKEN|SECRET' "$f"
    [ "$status" -eq 1 ]
  done
}

@test "common: each kind of variable of the workflow is kept from the called scripts, and any other one is not" {
  local name f n=0
  # one name for each rule: none of them matches two
  for name in ACTIONS_RUNTIME_URL INPUT_WHO GH_REPO DEPLOY_SECRET_KEY NPM_TOKEN_FILE; do
    n=$((n + 1))
    world
    classify "$name=leaked-value" PLAIN_NAME=kept-value
    auto
    for f in "$C/audit-env.txt" "$C/lang-env.txt"; do
      echo "$name in $f"
      grep -qx 'PLAIN_NAME=kept-value' "$f"
      run ! grep -q "^$name=" "$f"
    done
  done
  [ "$n" -eq 5 ]
}

# ---------------------------------------------------------------- the fix of an advisory

@test "adv: one pair gone while others stay is a fix" {
  world
  report '{"schema":1,"base":[["composer.lock","acme/http","G1","high",true],["composer.lock","acme/other","G2","high",true]],"head":[["composer.lock","acme/other","G2","high",true]],"refused":[]}'
  classify
  auto
  [ "$(field 'd["advisories"]["before"] != d["advisories"]["fixed"]')" = true ]
}

@test "adv: a development package or a low severity counts as a fix as well" {
  world 'head["composer.lock"]=lock_of({"unit":"2.0.1"})'
  report '{"schema":1,"base":[["composer.lock","acme/unit","G3","low",false]],"head":[],"refused":[]}'
  classify
  auto
}

@test "adv: nothing gone, something added, or a copy that stays is owner" {
  local base='["composer.lock","acme/http","G1","high",true]'
  world
  report '{"schema":1,"base":[],"head":[],"refused":[]}'
  classify
  owner no_advisory_fixed
  world
  report "{\"schema\":1,\"base\":[$base],\"head\":[[\"composer.lock\",\"acme/log\",\"G9\",\"low\",false]],\"refused\":[]}"
  classify
  owner advisory_added
  world
  report "{\"schema\":1,\"base\":[$base],\"head\":[$base],\"refused\":[]}"
  classify
  owner no_advisory_fixed
}

@test "adv: an audit that cannot be run or read is owner" {
  world
  echo 1 > "$C/audit.status"
  classify
  owner audit_failed
  local text
  for text in '' 'not json' '{"schema":2,"base":[],"head":[],"refused":[]}' '{"schema":1,"base":[],"head":[]}' \
    '{"schema":1,"base":[["a","b","c","high"]],"head":[],"refused":[]}' '{"schema":1,"base":[],"base":[],"head":[],"refused":[]}'; do
    world
    report "$text"
    [ -n "$text" ] || rm "$C/report.json"
    classify
    echo "$text"
    owner audit_failed
  done
  world
  report '{"schema":1,"base":[["composer.lock","acme/http","G1","high",true]],"head":[],"refused":[["composer.lock","acme/log","abandoned"]]}'
  classify
  owner refused_package
}

@test "adv: a raised package that no fixed one requires is owner" {
  world 'head["composer.lock"]=lock_of({"http":"1.2.4","other":"3.0.1"})'
  classify
  owner unrelated_package
  # the other way round: what requires the fixed package is not one of its companions
  world 'head["composer.lock"]=lock_of({"http":"1.2.4","log":"1.0.1"})'
  report '{"schema":1,"base":[["composer.lock","acme/log","G1","high",true]],"head":[],"refused":[]}'
  classify
  owner unrelated_package
}

@test "adv: what the fixed package requires for development only is not one of its companions" {
  world '
import json as j
for d, v in ((base, {}), (head, {"http": "1.2.4", "other": "3.0.1"})):
    lock = j.loads(lock_of(v)); lock["packages"][0]["require-dev"] = {"acme/other": "^3.0"}; d["composer.lock"] = j.dumps(lock)'
  classify
  owner unrelated_package
}

@test "adv: npm follows the dependencies of the lock file of the head, as Node.js looks them up" {
  local npm='
for d in (base, head):
    del d["composer.lock"], d["composer.json"]
base["package-lock.json"]=npm_lock({}); base["package.json"]="{}\n"; head["package.json"]="{}\n"'
  local fixed='{"schema":1,"base":[["package-lock.json","left","G1","high",true]],"head":[],"refused":[]}'
  # left requires sub and has its own copy under it
  world "$npm
head['package-lock.json']=npm_lock({'left':'1.0.1','inner':'1.0.1'})"
  report "$fixed"
  classify
  auto
  [ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["language"])' "$C/request-0.json")" = js ]
  # the copy at the root is not the one left uses
  world "$npm
head['package-lock.json']=npm_lock({'left':'1.0.1','sub':'2.0.1'})"
  report "$fixed"
  classify
  owner unrelated_package
  world "$npm
head['package-lock.json']=npm_lock({'left':'1.0.1','lone':'1.0.1'})"
  report "$fixed"
  classify
  owner unrelated_package
}

@test "adv: npm does not follow the development dependencies of a package" {
  world '
import json as j
for d in (base, head):
    del d["composer.lock"], d["composer.json"]
base["package.json"]="{}\n"; head["package.json"]="{}\n"
for d, v in ((base, {}), (head, {"left": "1.0.1", "lone": "1.0.1"})):
    lock = j.loads(npm_lock(v)); lock["packages"]["node_modules/left"]["devDependencies"] = {"lone": "^1.0.0"}
    d["package-lock.json"] = j.dumps(lock)'
  report '{"schema":1,"base":[["package-lock.json","left","G1","high",true]],"head":[],"refused":[]}'
  classify
  owner unrelated_package
}

@test "adv: Go allows no companion, only modules that had a gone advisory themselves" {
  local go='
for d in (base, head):
    del d["composer.lock"], d["composer.json"]
base.update(go_files({}))'
  local one='["go.mod","example.test/net","G1","high",true]'
  world "$go
head.update(go_files({'net':'v1.0.1'}))"
  report "{\"schema\":1,\"base\":[$one],\"head\":[],\"refused\":[]}"
  classify
  auto
  [ "$(field '[p["lock"] for p in d["packages"]]')" = '["go.mod"]' ]
  [ "$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r["language"], r["lock"])' "$C/request-0.json")" = "go go.mod" ]
  [ -f "$C/seen-head-0/go.sum" ]
  world "$go
head.update(go_files({'net':'v1.0.1','text':'v1.0.1'}))"
  report "{\"schema\":1,\"base\":[$one],\"head\":[],\"refused\":[]}"
  classify
  owner unrelated_package
  report "{\"schema\":1,\"base\":[$one,[\"go.mod\",\"example.test/text\",\"G2\",\"unknown\",false]],\"head\":[],\"refused\":[]}"
  classify
  auto
}

@test "adv: an advisory that stays in another lock file does not hold back the fix of this one" {
  world 'base["sub/composer.lock"]=lock_of({}); base["sub/composer.json"]="{}\n"; head=dict(base)
head["composer.lock"]=lock_of({"http":"1.2.4"})'
  local here='["composer.lock","acme/http","G1","high",true]' there='["sub/composer.lock","acme/http","G1","high",true]'
  report "{\"schema\":1,\"base\":[$here,$there],\"head\":[$there],\"refused\":[]}"
  classify
  auto
  [ "$(field '[r[0] for r in d["advisories"]["fixed"]]')" = '["composer.lock"]' ]
}

@test "adv: an update of a lock file below the root is a dependency update" {
  world 'base["sub/composer.lock"]=lock_of({}); base["sub/composer.json"]="{}\n"; head=dict(base)
head["sub/composer.lock"]=lock_of({"http":"1.2.4"})'
  report '{"schema":1,"base":[["sub/composer.lock","acme/http","G1","high",true]],"head":[],"refused":[]}'
  classify
  auto
  [ "$(field 'd["applies"] is True and [p["lock"] for p in d["packages"]] == ["sub/composer.lock"]')" = true ]
}

@test "adv: two lock files are each asked about once, with their own packages" {
  world 'base["sub/composer.lock"]=lock_of({}); base["sub/composer.json"]="{}\n"; head=dict(base)
head["composer.lock"]=lock_of({"http":"1.2.4"}); head["sub/composer.lock"]=lock_of({"http":"1.2.4"})'
  report '{"schema":1,"base":[["composer.lock","acme/http","G1","high",true]],"head":[],"refused":[]}'
  classify
  # the advisory is gone in one lock only: the other one has no reason to go up
  owner unrelated_package
  report '{"schema":1,"base":[["composer.lock","acme/http","G1","high",true],["sub/composer.lock","acme/http","G1","high",true]],"head":[],"refused":[]}'
  rm -rf -- "${C:?}"/request-* "${C:?}"/seen-*
  classify
  auto
  [ "$(python3 -c 'import json,sys; print([json.load(open(p))["lock"] for p in sys.argv[1:]])' "$C"/request-*.json)" = "['composer.lock', 'sub/composer.lock']" ]
}

# ---------------------------------------------------------------- the form of the change

# table_group <group> <number of cases at least>: every case of one group of the shared table gives the answer
# the table says.
table_group() {
  [ -f "$CASES" ]
  mkdir -p "$BATS_TEST_TMPDIR/table"
  run python3 -I - "$CASES" "$TPL/scripts/ci/check-lock-only.sh" "$BATS_TEST_TMPDIR/table" "$1" "$2" <<'PY'
import json
import os
import subprocess
import sys

import yaml

table = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
script, work, group, least = sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5])
cases = [case for case in table["cases"] if case["group"] == group]
env = {"PATH": os.environ["PATH"], "HOME": work, "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t",
       "GIT_AUTHOR_EMAIL": "t@example.test", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.test"}


def git(repo, *args):
    subprocess.run(["git", "-C", repo, *args], env=env, check=True, capture_output=True)


def apply(files, edits):
    for path, pairs in (edits or {}).items():
        for old, new in pairs:
            assert old in files[path], (path, old)
            files[path] = files[path].replace(old, new)


def write(repo, files):
    for path, text in files.items():
        full = os.path.join(repo, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as handle:
            handle.write(text)


wrong = []
for case in cases:
    repo = os.path.join(work, case["name"])
    os.makedirs(repo)
    git(repo, "init", "-q")
    base = dict(table["bases"][case["base"]])
    apply(base, case.get("base_edit"))
    write(repo, base)
    git(repo, "add", "--all")
    git(repo, "commit", "-qm", "base")
    head = dict(base)
    apply(head, case.get("edit"))
    head.update(case.get("add") or {})
    for path in case.get("remove") or []:
        del head[path]
        os.remove(os.path.join(repo, path))
    write(repo, head)
    git(repo, "add", "--all")
    git(repo, "commit", "-qm", "head")
    out = os.path.join(repo, ".git", "shape.json")
    done = subprocess.run(["bash", script, "--json=" + out, "HEAD^", "HEAD"], cwd=repo, env=env, capture_output=True)
    rows = [[p["lock"], p["node"], p["name"], p["from"], p["to"]] for p in json.load(open(out))["packages"]]
    got = {0: "ok", 1: "owner"}.get(done.returncode, "exit %d" % done.returncode)
    if got != case["expect"] or (got == "ok" and sorted(rows) != sorted(case["changes"])):
        wrong.append((case["name"], got, rows))
print("cases=%d wrong=%d %s" % (len(cases), len(wrong), wrong))
sys.exit(1 if wrong or len(cases) < least else 0)
PY
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "shape: patch and minor updates of a lock file, with the version text beside it, pass" {
  table_group ok 11
}

@test "shape: any other file is owner" {
  table_group other_file 7
}

@test "shape: a change of scripts, config, replace, toolchain or overrides is owner" {
  table_group settings 18
}

@test "shape: a package that is added or removed is owner" {
  table_group set_changed 7
}

@test "shape: a major step, a minor step of 0.x, a step down or a dated version is owner" {
  table_group step 9
}

@test "shape: other content under the same version is owner" {
  table_group same_version 7
}

@test "shape: a change of where a package comes from, of its kind or of its install mark is owner" {
  table_group origin 23
}

@test "shape: a package that moves to another section is owner" {
  table_group section 3
}

@test "shape: broken JSON, or a key that is given twice, is owner" {
  table_group unreadable 10
}

@test "shape: the shared table has no case outside the groups that are run" {
  [ -f "$CASES" ]
  run python3 -I -c 'import sys, yaml
known = "ok other_file settings set_changed step same_version origin section unreadable".split()
left = [c["name"] for c in yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["cases"] if c["group"] not in known]
print(left)
sys.exit(1 if left else 0)' "$CASES"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "shape: a change that is not of this kind runs neither the audit nor the script of a language" {
  local change code
  while IFS='|' read -r code change; do
    world "$change"
    classify
    echo "$code: $change"
    owner "$code"
    [ ! -e "$C/audit-env.txt" ]
    [ ! -e "$C/lang-env.txt" ]
    [ "$(field 'd["packages"] == []')" = true ]
  done <<'EOF'
other_file|head["src/a.php"]="<?php\n"
manifest_change|head["composer.json"]='{"require": {"acme/http": "^1.2"}, "scripts": {"x": "y"}}\n'
set_changed|head["composer.lock"]=composer_lock([package("acme/http","1.2.4")])
not_patch_or_minor|head["composer.lock"]=lock_of({"http":"2.0.0"})
not_patch_or_minor|head["composer.lock"]=lock_of({"http":"1.2.2"})
bad_version|head["composer.lock"]=lock_of({"http":"20261225.1.0"})
same_version_changed|head["composer.lock"]=lock_of({"http":"1.2.4"}).replace("ref-acme-log-1.0.0","ref-acme-log-moved")
source_changed|head["composer.lock"]=lock_of({"http":"1.2.4"}).replace("github.com/acme/http.git","example.test/acme/http.git")
unreadable|head["composer.lock"]=lock_of({"http":"1.2.4"}).replace('"content-hash"','"content-hash": "x", "content-hash"')
EOF
}

@test "shape: a version file whose own lock file does not change is owner, also when only the numbers change" {
  # the lock file at the root is raised; the composer.json of another directory has no lock beside it
  world 'base["other/composer.json"] = "{\"require\": {\"acme/http\": \"^1.2\"}}\n"
head["other/composer.json"] = "{\"require\": {\"acme/http\": \"^1.3\"}}\n"'
  cd "$P"
  run bash "$TPL/scripts/ci/check-lock-only.sh" "$(cat "$C/base")" "$(cat "$C/head")"
  cd "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"lock_not_changed: other/composer.json changed without composer.lock"* ]]
}

# form_is <ok | reason code> <python statements of world>: check-lock-only.sh alone, on the product of that world,
# passes, or fails with exactly that one reason.
form_is() {
  world "$2"
  cd "$P" || return 1
  run bash "$TPL/scripts/ci/check-lock-only.sh" --json="$BATS_TEST_TMPDIR/form.json" "$(cat "$C/base")" "$(cat "$C/head")"
  cd "$REPO" || return 1
  python3 -I -c 'import json, sys
found = json.load(open(sys.argv[1]))
want = [] if sys.argv[2] == "ok" else [sys.argv[2]]
sys.exit(0 if found["reasons"] == want and int(sys.argv[3]) == len(want) else 1)' \
    "$BATS_TEST_TMPDIR/form.json" "$1" "$status" || { echo "want $1, status $status: $2"; echo "$output"; return 1; }
}

# form_table <number of cases at least> <statements before> <statements after>: one case on each line of the input,
# "<ok | reason code>|<python statements>".
form_table() {
  local code change n=0
  while IFS='|' read -r code change; do
    n=$((n + 1))
    form_is "$code" "$2
$change
$3" || return 1
  done
  [ "$n" -ge "$1" ] || { echo "cases: $n, expected at least $1"; return 1; }
}

@test "shape: a key, a value or an address of a composer lock that may not change is named by its own reason" {
  local before='import json as j
b, h = j.loads(lock_of({})), j.loads(lock_of({"http": "1.2.4"}))
B, H = b["packages"][0], h["packages"][0]'
  local after='base["composer.lock"], head["composer.lock"] = j.dumps(b), j.dumps(h)'
  form_table 14 "$before" "$after" <<'EOF'
ok|pass
ok|B["dist"]["url"], H["dist"]["url"] = "https://host.example.test/zip/1.2.3", "https://host.example.test/zip/1.2.4"
unreadable|H["time"] = float("nan")
unreadable|b["packages-dev"] = h["packages-dev"] = None
source_changed|H["notification-url"] = "https://example.test/notify"
source_changed|H["transport-options"] = {"ssl": {"verify_peer": False}}
source_changed|B["dist"]["url"], H["dist"]["url"] = "https://host1.2.3.example.test/zip", "https://host1.2.4.example.test/zip"
source_changed|B["source"]["reference"] = B["dist"]["reference"] = "aaaa1111"; H["source"]["reference"] = H["dist"]["reference"] = "bbbb2222"; B["dist"]["url"], H["dist"]["url"] = "https://hostaaaa1111.example.test/zip", "https://hostbbbb2222.example.test/zip"
lock_change|h["platform-overrides"] = {"php": "7.4"}
kind_changed|H["include-path"] = ["lib/"]
kind_changed|H["target-dir"] = "lib"
kind_changed|H["scripts"] = {"post-autoload-dump": "true"}
kind_changed|H["notification-url-of-a-new-kind"] = "x"
kind_changed|H["replace"] = {"acme/log": "*"}
EOF
}

@test "shape: a version file that changes more than the numbers of its constraints is named by its own reason" {
  local before='import json as j'
  form_table 6 "$before" "" <<'EOF'
ok|head["composer.json"] = '{"require": {"acme/http": "^1.3"}}\n'
unreadable|base["composer.json"], head["composer.json"] = "[]\n", "[]\n\n"
manifest_change|base["composer.json"], head["composer.json"] = '{"config": {"sort-packages": 1}}', '{"config": {"sort-packages": true}}'
manifest_change|base["composer.json"], head["composer.json"] = '{"require-dev": []}', '{"require-dev": ["acme/new"]}'
set_changed|head["composer.json"] = '{"require": {"acme/http": "^1.2", "acme/new": "^1.0"}}\n'
nothing_raised|head["composer.json"] = '{"require": {"acme/http": "^1.3"}}\n'; head["composer.lock"] = base["composer.lock"].replace('"content-hash": "h"', '"content-hash": "i"')
EOF
}

@test "shape: a change of an npm entry or of the npm lock that may not change is named by its own reason" {
  local before='import json as j
for d in (base, head):
    del d["composer.lock"], d["composer.json"]
b, h = j.loads(npm_lock({})), j.loads(npm_lock({"lone": "1.0.1"}))
B, H = b["packages"]["node_modules/lone"], h["packages"]["node_modules/lone"]'
  local after='base["package-lock.json"], head["package-lock.json"] = j.dumps(b), j.dumps(h)'
  form_table 11 "$before" "$after" <<'EOF'
ok|pass
bad_version|h = j.loads(npm_lock({"lone": "v1.0.1"}))
manifest_change|base["package.json"], head["package.json"] = '{"dependencies": {"left": "npm:other@1.0.0"}}', '{"dependencies": {"left": "npm:other@1.0.1"}}'
lock_change|h["name"] = "other"
lock_change|B["link"] = H["link"] = True
section_changed|H["dev"] = True
section_changed|H["optional"] = True
section_changed|H["peer"] = True
section_changed|H["devOptional"] = True
section_changed|H["inBundle"] = True
kind_changed|H["name"] = "other"
EOF
}

@test "shape: a go.mod or a go.sum that cannot be read, or lacks a hash, is named by its own reason" {
  local before='for d in (base, head):
    del d["composer.lock"], d["composer.json"]
base.update(go_files({}))
head.update(go_files({"net": "v1.0.1"}))'
  form_table 4 "$before" "" <<'EOF'
ok|pass
unreadable|base["go.mod"], head["go.mod"] = [d["go.mod"].replace("// indirect\n)\n", "// indirect\n") for d in (base, head)]
unreadable|head["go.sum"] = head["go.sum"].replace("h1:v1.0.1", "x1:v1.0.1")
same_version_changed|head["go.sum"] = "".join(line + "\n" for line in head["go.sum"].splitlines() if not line.startswith("example.test/net v1.0.1/go.mod "))
EOF
}

@test "shape: a mode of a lock file that moved on the base branch is base_moved" {
  world
  git -C "$P" checkout -q main
  git -C "$P" update-index --chmod=+x composer.lock
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test \
    git -C "$P" commit -qm "main changes the mode only"
  cd "$P"
  run bash "$TPL/scripts/ci/check-lock-only.sh" main "$(cat "$C/head")"
  cd "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"base_moved: composer.lock changed on the base branch"* ]]
}

@test "shape: a branch behind the base branch passes, unless the base branch changed the same files" {
  world 'main_after={"README.md": "main moved\n"}'
  classify
  auto
  world 'main_after={"composer.lock": lock_of({"other":"3.0.1"})}
head["composer.lock"]=lock_of({"http":"1.2.4","other":"3.0.1"})'
  classify
  owner base_moved
}

@test "shape: what a newer tool writes beside the versions passes" {
  # the version of the tool in the lock, and the development autoload of a dependency
  world 'import json as j
d=j.loads(base["composer.lock"]); d["plugin-api-version"]="2.6.0"; base["composer.lock"]=j.dumps(d)
h=j.loads(lock_of({"http":"1.2.4"})); h["plugin-api-version"]="2.9.0"; h["packages"][0]["autoload-dev"]={"psr-4":{"T\\":"tests/"}}
head["composer.lock"]=j.dumps(h)'
  classify
  auto
  # a missing hash of a module that go.mod requires at the same version, added by "go mod tidy"
  world '
for d in (base, head):
    del d["composer.lock"], d["composer.json"]
base.update(go_files({}))
full=go_files({})["go.sum"]
base["go.sum"]="".join(l+"\n" for l in full.splitlines() if not l.startswith("example.test/text v1.0.0 h1:"))
head.update(go_files({"net":"v1.0.1"}))'
  report '{"schema":1,"base":[["go.mod","example.test/net","G1","high",true]],"head":[],"refused":[]}'
  classify
  auto
  # the source of a module that go.mod does not require is new
  world '
for d in (base, head):
    del d["composer.lock"], d["composer.json"]
base.update(go_files({}))
head.update(go_files({"net":"v1.0.1"}))
head["go.sum"]+="example.test/other v1.0.0 h1:x\n"'
  report '{"schema":1,"base":[["go.mod","example.test/net","G1","high",true]],"head":[],"refused":[]}'
  classify
  owner set_changed
}

@test "shape: the standalone check says what is raised, with the same words each time, and fails a change of mode" {
  world
  cd "$P"
  run bash "$TPL/scripts/ci/check-lock-only.sh" "$(cat "$C/base")" "$(cat "$C/head")"
  [ "$status" -eq 0 ]
  [ "$output" = "check-lock-only: composer.lock: acme/http 1.2.3 -> 1.2.4
check-lock-only: only lock files and version text change: 1 package(s) raised" ]
  git checkout -q --detach "$(cat "$C/head")"
  chmod +x composer.lock
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test \
    git -c core.fileMode=true commit -qm mode -- composer.lock
  run bash "$TPL/scripts/ci/check-lock-only.sh" "$(cat "$C/base")" HEAD
  [ "$status" -eq 1 ]
  [[ "$output" == *"not_modified"* ]]
  run bash "$TPL/scripts/ci/check-lock-only.sh" "$(cat "$C/base")" no-such-commit
  [ "$status" -eq 1 ]
  run bash "$TPL/scripts/ci/check-lock-only.sh" one
  [ "$status" -eq 2 ]
}

# ---------------------------------------------------------------- the workflow

@test "ci: the job has read access to the contents only, takes the script from the base commit, and is needed by ci" {
  run python3 - "$TPL/.github/workflows/ci.yml" <<'PY'
import sys

import yaml

text = open(sys.argv[1], encoding="utf-8").read()
jobs = yaml.safe_load(text)["jobs"]
job = jobs["dependency-class"]
assert job["permissions"] == {"contents": "read"}, job["permissions"]
assert job["timeout-minutes"] == 40 and "if" not in job and "needs" not in job
assert all("if" not in step for step in job["steps"])
assert "secrets." not in str(job) and "github.token" not in str(job)
run = [s for s in job["steps"] if s.get("id") == "classify"][0]["run"]
# the text of a step is printed in its log: it must not hold the start of the line that is read from the log
assert "dependency-class: " not in run
assert "dependency-class" in jobs["ci"]["needs"]
assert jobs["contract"]["outputs"]["standing"] == "${{ steps.find.outputs.standing }}"
print("ok")
PY
  echo "$output"
  [ "$status" -eq 0 ]
}

# standing_step <standing> <verdict> <no_script>: the step of the "ci" job that holds a standing approval to the verdict.
standing_step() {
  python3 - "$TPL/.github/workflows/ci.yml" "$BATS_TEST_TMPDIR/standing.sh" <<'PY'
import sys

import yaml

steps = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]["ci"]["steps"]
found = [s for s in steps if "STANDING" in s.get("env", {})]
assert len(found) == 1 and "if" not in found[0]
assert found[0]["env"] == {"STANDING": "${{ needs.contract.outputs.standing }}",
                           "VERDICT": "${{ needs.dependency-class.outputs.verdict }}",
                           "NO_SCRIPT": "${{ needs.dependency-class.outputs.no_script }}"}
open(sys.argv[2], "w").write(found[0]["run"])
PY
  run env -i PATH="$PATH" STANDING="$1" VERDICT="$2" NO_SCRIPT="$3" bash --noprofile --norc -e "$BATS_TEST_TMPDIR/standing.sh"
}

@test "ci: a standing approval passes only with the verdict auto" {
  local standing verdict no_script want bad=0
  while IFS='|' read -r standing verdict no_script want; do
    standing_step "$standing" "$verdict" "$no_script"
    echo "standing=$standing verdict=$verdict no_script=$no_script: $status (want $want)"
    [ "$status" -eq "$want" ] || bad=1
  done <<'EOF'
true|auto||0
true|owner||1
true|||1
true|owner|true|1
false|owner||0
false|auto||0
false|||0
|owner|true|0
|owner||1
|auto||1
|||1
yes|auto||1
EOF
  [ "$bad" -eq 0 ]
}

@test "ci: the outputs of the job are the ones the step writes" {
  run python3 - "$TPL/.github/workflows/ci.yml" <<'PY'
import sys

import yaml

job = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]["dependency-class"]
assert job["outputs"] == {"verdict": "${{ steps.classify.outputs.verdict }}",
                          "no_script": "${{ steps.classify.outputs.no_script }}"}, job["outputs"]
PY
  [ "$status" -eq 0 ]
}
