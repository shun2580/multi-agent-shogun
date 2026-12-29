#!/usr/bin/env bats
# scripts/factory/image-watch (cmd_490). Nothing is contacted: gh-factory and curl are stand-ins that read
# fixtures. The ledger script is the real scripts/lord_reports.sh pointed at a temporary ledger, so every notice
# also passes its form check.

bats_require_minimum_version 1.5.0

D1="sha256:1111111111111111111111111111111111111111111111111111111111111111"
D2="sha256:2222222222222222222222222222222222222222222222222222222222222222"
D9="sha256:9999999999999999999999999999999999999999999999999999999999999999"

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/image-watch"
    BASE="$(mktemp -d "${TMPDIR:-/tmp}/image_watch_bats.XXXXXX")"
    mkdir -p "$BASE/config" "$BASE/queue" "$BASE/fix"
    export BASE
    export IMAGE_WATCH_ROOT="$BASE"
    export IMAGE_WATCH_GH="$BASE/gh"
    export IMAGE_WATCH_CURL="$BASE/curl"
    export IMAGE_WATCH_NOW="2026-12-19T00:00:00Z"
    export LORD_REPORTS_FILE="$BASE/queue/lord_reports.yaml"
    export SHOGUN_FACTORY_REGISTRY="$BASE/config/projects.yaml"
    unset IMAGE_WATCH_LORD_REPORTS
    flag on
    registry slot-api

    # fake gh-factory: <project> api --method GET <path>. fix/gh.json: {"<project> <path>": <answer> | {"_http": N}}
    cat > "$BASE/gh" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
base = os.environ["BASE"]
project, path = sys.argv[1], sys.argv[-1]
with open(base + "/gh_calls", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
assert sys.argv[2:5] == ["api", "--method", "GET"], sys.argv
answer = json.load(open(base + "/fix/gh.json")).get(project + " " + path, {"_http": 404})
if "_http" in answer:
    sys.stderr.write("%s (HTTP %d)\n" % (answer.get("_text", "gh: failed"), answer["_http"]))
    sys.exit(1)
print(json.dumps(answer))
EOF
    # fake curl: the last argument is the address. fix/hub.json: {"<address part>": <answer> | {"_http": N}};
    # fix/curl_rc: exit with this code (the network is down)
    cat > "$BASE/curl" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
base = os.environ["BASE"]
url = sys.argv[-1]
with open(base + "/curl_calls", "a") as f:
    f.write(url + "\n")
with open(base + "/curl_args", "a") as f:
    f.write(json.dumps(sys.argv[1:-1]) + "\n")
if os.path.exists(base + "/fix/curl_rc"):
    sys.exit(int(open(base + "/fix/curl_rc").read()))
table = json.load(open(base + "/fix/hub.json"))
for part in sorted(table, key=len, reverse=True):
    if part in url:
        answer = table[part]
        break
else:
    answer = {"_http": 404}
code = answer.get("_http", 200)
sys.stdout.write(json.dumps({} if "_http" in answer else answer) + "\n%d" % code)
EOF
    chmod +x "$BASE/gh" "$BASE/curl"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

flag() { printf 'features:\n  work_gc: off\n  image_watch: %s\n' "$1" > "$BASE/config/settings.yaml"; }

registry() {
    {
        printf 'projects:\n'
        local id
        for id in "$@"; do
            printf '  - id: %s\n    factory: true\n    remote: "https://github.com/own/%s.git"\n    default_branch: main\n' "$id" "$id"
        done
        printf '  - id: not-factory\n    remote: "https://github.com/own/not-factory.git"\n    default_branch: main\n'
    } > "$SHOGUN_FACTORY_REGISTRY"
}

# many <project> "<reference in the compose file>|<purl name>|<digest>|<repository_url>"...  (TS = the statements' time)
many() {
    python3 - "$BASE/fix/gh.json" "${TS:-2026-12-18T04:38:00Z}" "$@" <<'EOF'
import base64, json, os, sys
path, stamp, project = sys.argv[1:4]
table = json.load(open(path)) if os.path.exists(path) else {}
def answer(text):
    return {"encoding": "base64", "content": base64.encodebytes(text.encode()).decode()}
statements, services = [], "services:\n"
for number, spec in enumerate(sys.argv[4:]):
    ref, name, digest, url = spec.split("|")
    product = "pkg:oci/%s@%s" % (name, digest) + ("?repository_url=" + url if url else "")
    statements += [{"vulnerability": {"name": v}, "products": [{"@id": product}], "timestamp": stamp}
                   for v in ("CVE-2026-0001", "CVE-2026-0002")]
    services += "  s%d:\n    image: %s\n" % (number, ref)
root = "%s repos/own/%s/" % (project, project)
table[root + "contents/.github/image-scan.openvex.json?ref=main"] = answer(json.dumps({"statements": statements}))
table[root + "git/trees/main?recursive=1"] = {"tree": [{"type": "blob", "path": "docker-compose.yml"},
                                                       {"type": "blob", "path": "README.md"},
                                                       {"type": "tree", "path": "docker"}]}
table[root + "contents/docker-compose.yml?ref=main"] = answer(services)
json.dump(table, open(path, "w"))
EOF
}

# product <project> <image reference> <purl name> <digest> <repository_url>
product() { many "$1" "$2|$3|$4|$5"; }

mysql_product() { product slot-api "mysql:8.4.13.1@$D1" mysql "$D1" docker.io/library/mysql; }

# hub <name:digest>...: the list of tags Docker Hub answers for any list request
hub() {
    python3 - "$BASE/fix/hub.json" "$@" <<'EOF'
import json, sys
items = [dict(zip(("name", "digest"), a.split("=", 1))) for a in sys.argv[2:]]
json.dump({"/tags?": {"results": items, "next": None}}, open(sys.argv[1], "w"))
EOF
}

entries() { if [ -f "$LORD_REPORTS_FILE" ]; then grep -c '^- id:' "$LORD_REPORTS_FILE"; else echo 0; fi; }
curls() { if [ -f "$BASE/curl_calls" ]; then wc -l < "$BASE/curl_calls" | tr -d ' '; else echo 0; fi; }
# the record of newer images: it is not told to the owner
record() { printf '%s' "$BASE/logs/image_watch/newer.tsv"; }
records() { if [ -f "$(record)" ]; then tail -n +2 "$(record)" | grep -c .; else echo 0; fi; }
# recorded <image> <tag> <digest head> <higher tag or -> <new digest head or ->
recorded() { cut -f2- "$(record)" | grep -qxF -- "$(printf 'slot-api\t%s\t%s\t%s\t%s\t%s' "$@")"; }
H1="sha256:111111111111"
H2="sha256:222222222222"

@test "flag off (off, empty, unknown, missing): nothing is read or written, exit 0" {
    mysql_product
    hub "8.4.14=$D9"
    local v
    for v in off '""' maybe MISSING; do
        if [ "$v" = MISSING ]; then printf 'features:\n  work_gc: on\n' > "$BASE/config/settings.yaml"; else flag "$v"; fi
        run "$TOOL"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
    printf 'other:\n  image_watch: on\n' > "$BASE/config/settings.yaml"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ ! -e "$BASE/gh_calls" ]
    [ ! -e "$BASE/curl_calls" ]
    [ ! -e "$BASE/logs" ]
    [ ! -e "$LORD_REPORTS_FILE" ]
}

@test "no difference: the digest is the same and nothing is higher -> no notice" {
    mysql_product
    hub "8.4.13.1=$D1" "8.4.13=$D9" "8.4=$D1" "9.7.4.1=$D9" "8.4.14-oraclelinux9=$D9" "18.0.1=$D9"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "0" ]
    [ ! -e "$(record)" ]
    [[ "$output" == *"digest unchanged, higher tag none"* ]]
    [ "$(curls)" = "1" ]
}

@test "only a higher version: no call of the ledger, one line in the record and in the output" {
    mysql_product
    hub "8.4.15=$D9" "8.4.13.1=$D1" "8.4.14=$D9" "9.9.9=$D9"
    printf '#!/usr/bin/env bash\necho "$*" >>"%s"\ncat >/dev/null\n' "$BASE/ledger_calls" > "$BASE/ledger_spy"
    IMAGE_WATCH_LORD_REPORTS="$BASE/ledger_spy" run "$TOOL"
    [ "$status" -eq 0 ]
    [ ! -e "$BASE/ledger_calls" ]
    [ "$(entries)" = "0" ]
    [ "$(records)" = "1" ]
    [ "$(head -n 1 "$(record)")" = "$(printf 'at\tproject\timage\ttag\tdigest\tnewer_tag\tnew_digest')" ]
    [ "$(tail -n 1 "$(record)" | cut -f1)" = "2026-12-19T00:00:00+00:00" ]
    recorded library/mysql 8.4.13.1 "$H1" 8.4.15 -
    [[ "$output" == *"recorded only (not told to the owner): slot-api: library/mysql:8.4.13.1(上の版 8.4.15)"* ]]
    [[ "$output" != *"would tell"* ]]
}

@test "the same state is not recorded again the next day; a further release is one more line" {
    mysql_product
    hub "8.4.15=$D9" "8.4.13.1=$D1"
    run "$TOOL"
    IMAGE_WATCH_NOW="2026-12-20T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(records)" = "1" ]
    [[ "$output" == *"already recorded: newer:slot-api:"* ]]
    [[ "$output" != *"recorded only"* ]]
    hub "8.4.16=$D9" "8.4.15=$D9" "8.4.13.1=$D1"
    IMAGE_WATCH_NOW="2026-12-21T00:00:00Z" run "$TOOL"
    [ "$(records)" = "2" ]
    [ "$(grep -c '^at' "$(record)")" = "1" ]
    recorded library/mysql 8.4.13.1 "$H1" 8.4.16 -
    [ "$(entries)" = "0" ]
}

@test "the pinned tag was rebuilt (another digest): recorded once, not told" {
    mysql_product
    hub "8.4.13.1=$D2"
    run "$TOOL"
    [ "$status" -eq 0 ]
    run "$TOOL"
    [ "$(entries)" = "0" ]
    [ "$(records)" = "1" ]
    recorded library/mysql 8.4.13.1 "$H1" - "$H2"
}

@test "a newer image and an expiry in the same run: only the expiry reaches the ledger (before and after the last day)" {
    mysql_product
    hub "8.4.14=$D9" "8.4.13.1=$D1"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL" --dry-run
    [[ "$output" == *"dry-run, would tell (1 state(s))"* ]]
    [[ "$output" == *"dry-run, would only record (not told to the owner): slot-api: library/mysql:8.4.13.1(上の版 8.4.14)"* ]]
    [ ! -e "$BASE/logs" ]
    [ ! -e "$LORD_REPORTS_FILE" ]
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    grep -q "slot-api の image の検査の例外が、2027-03-18 に期限を迎えます(残り 14 日以内): library/mysql。" "$LORD_REPORTS_FILE"
    ! grep -q "新しい版" "$LORD_REPORTS_FILE" || false
    [ "$(records)" = "1" ]
    TS="2026-09-01T00:00:00Z" mysql_product
    hub "8.4.15=$D9" "8.4.13.1=$D1"
    IMAGE_WATCH_NOW="2027-03-06T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "2" ]
    grep -q "期限を過ぎました: library/mysql。" "$LORD_REPORTS_FILE"
    ! grep -q "新しい版" "$LORD_REPORTS_FILE" || false
    [ "$(records)" = "2" ]
}

# old_state <key>...: a state.json as written before the record existed (every mark says it was told in the ledger)
old_state() {
    mkdir -p "$BASE/logs/image_watch"
    python3 -c 'import json, sys
mark = {"at": "2026-12-18T00:00:00+00:00", "day": "2027-03-18", "entry": "lr_20261218_000000_0000", "name": "x"}
json.dump({"told": {key: mark for key in sys.argv[2:]}}, open(sys.argv[1], "w"), indent=1)' "$BASE/logs/image_watch/state.json" "$@"
}

@test "from an old state file: what was told is neither recorded nor told again" {
    mysql_product
    hub "8.4.14=$D9" "8.4.13.1=$D1"
    old_state "newer:slot-api:$D1:$D1:8.4.14" "expiry:slot-api:$D1:2027-03-18"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "0" ]
    [ "$(records)" = "0" ]
    [[ "$output" == *"already told: newer:slot-api:"* ]]
    [[ "$output" == *"already told: expiry:slot-api:"* ]]
    hub "8.4.15=$D9" "8.4.13.1=$D1"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "0" ]
    [ "$(records)" = "1" ]
}

@test "from an old state file: an expiry not yet told and a failure told before behave as before" {
    mysql_product
    hub "8.4.13.1=$D1"
    old_state "newer:slot-api:$D1:$D1:8.4.14" "fail:slot-api:hub:library/mysql:8.4.13.1"
    echo 6 > "$BASE/fix/curl_rc"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
    grep -q "期限を迎えます" "$LORD_REPORTS_FILE"
    ! grep -q "読めない物" "$LORD_REPORTS_FILE" || false
    mv -- "$BASE/fix/curl_rc" "$BASE/fix/curl_rc.off"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    echo 6 > "$BASE/fix/curl_rc"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "2" ]
    grep -q "読めない物がありました: Docker Hub の library/mysql。" "$LORD_REPORTS_FILE"
}

@test "the record cannot be written: exit 1, not marked, recorded by the next run; nothing reaches the ledger" {
    mysql_product
    hub "8.4.14=$D9" "8.4.13.1=$D1"
    mkdir -p "$(record)"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [[ "$output" == *"the record cannot be written"* ]]
    [ "$(entries)" = "0" ]
    ! grep -q '"newer:' "$BASE/logs/image_watch/state.json" 2>/dev/null || false
    mv -- "$(record)" "$(record).blocked"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(records)" = "1" ]
}

@test "a v-prefixed image of a user namespace: v4.21.0 is higher, v5 and 4.22.0 are not" {
    product slot-api "migrate/migrate:v4.20.1@$D2" migrate "$D2" docker.io/migrate/migrate
    hub "v4.20.1=$D2" "v4.21.0=$D9" "v5.0.0=$D9" "4.22.0=$D9"
    run "$TOOL"
    [ "$status" -eq 0 ]
    recorded migrate/migrate v4.20.1 "$H2" v4.21.0 -
    grep -q "repositories/migrate/migrate/tags?.*name=v4\." "$BASE/curl_calls"
}

@test "expiry: nothing 14 days and a minute before; once inside 14 days" {
    mysql_product
    hub "8.4.13.1=$D1"
    IMAGE_WATCH_NOW="2027-03-04T04:37:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "0" ]
    IMAGE_WATCH_NOW="2027-03-04T04:39:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    grep -q "2027-03-18 に期限を迎えます" "$LORD_REPORTS_FILE"
    grep -qx " *頼むこと: なし(エージェント側が確かめ直して、版を上げるか例外を書き直します)" "$LORD_REPORTS_FILE"
    ! grep -q "陣が" "$LORD_REPORTS_FILE" || false
    IMAGE_WATCH_NOW="2027-03-10T00:00:00Z" run "$TOOL"
    IMAGE_WATCH_NOW="2027-03-20T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "1" ]
    # a renewed statement is a new state when it comes close to its own end
    TS="2027-03-10T00:00:00Z" mysql_product
    IMAGE_WATCH_NOW="2027-06-01T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "2" ]
}

@test "expiry already past when first seen: says so; Docker Hub down does not hide it" {
    mysql_product
    echo 6 > "$BASE/fix/curl_rc"
    IMAGE_WATCH_NOW="2027-04-01T00:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    grep -q "期限を過ぎました" "$LORD_REPORTS_FILE"
    grep -qx " *頼むこと: なし(エージェント側が確かめ直して、版を上げるか例外を書き直します)" "$LORD_REPORTS_FILE"
    ! grep -q "陣が" "$LORD_REPORTS_FILE" || false
    [ "$(entries)" = "2" ]
}

@test "the network is down: told (not silent), once, exit 1; told again after it worked in between" {
    mysql_product
    hub "8.4.13.1=$D1"
    echo 6 > "$BASE/fix/curl_rc"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Docker Hub cannot be reached (curl exit 6)"* ]]
    [ "$(entries)" = "1" ]
    grep -q "slot-api の image の例外の期限の見張りに、読めない物がありました: Docker Hub の library/mysql。" "$LORD_REPORTS_FILE"
    grep -qx " *頼むこと: なし(エージェント側が訳を調べます)" "$LORD_REPORTS_FILE"
    grep -qx " *急ぎではありません。期限の 14 日前の知らせは出ます。" "$LORD_REPORTS_FILE"
    ! grep -q "新しい版" "$LORD_REPORTS_FILE" || false
    ! grep -q "陣が" "$LORD_REPORTS_FILE" || false
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
    rm -- "${BASE:?}/fix/curl_rc"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    echo 6 > "$BASE/fix/curl_rc"
    run "$TOOL"
    [ "$(entries)" = "2" ]
}

@test "Docker Hub answers an error status: told as a failed read" {
    mysql_product
    printf '{"/tags?": {"_http": 429}}' > "$BASE/fix/hub.json"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [[ "$output" == *"HTTP 429"* ]]
    [ "$(entries)" = "1" ]
}

@test "no exceptions document (404): the product is skipped silently; no statement: the same" {
    printf '{}' > "$BASE/fix/gh.json"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "0" ]
    python3 - "$BASE/fix/gh.json" <<'EOF'
import base64, json, sys
text = base64.b64encode(b'{"statements": []}').decode()
json.dump({"slot-api repos/own/slot-api/contents/.github/image-scan.openvex.json?ref=main":
           {"encoding": "base64", "content": text}}, open(sys.argv[1], "w"))
EOF
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "0" ]
    [ "$(curls)" = "0" ]
    # per run: the image-scan document and the code-scan document
    [ "$(grep -c . "$BASE/gh_calls")" = "4" ]
    ! grep -q not-factory "$BASE/gh_calls" || false
}

@test "GitHub cannot be read (HTTP 500): told once; another product is still watched" {
    registry broken slot-api
    mysql_product
    hub "8.4.14=$D9" "8.4.13.1=$D1"
    python3 - "$BASE/fix/gh.json" <<'EOF'
import json, sys
table = json.load(open(sys.argv[1]))
table["broken repos/own/broken/contents/.github/image-scan.openvex.json?ref=main"] = {"_http": 500}
json.dump(table, open(sys.argv[1], "w"))
EOF
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
    grep -q "broken の image の例外の期限の見張りに、読めない物がありました: 製品の例外の file。" "$LORD_REPORTS_FILE"
    grep -qx " *急ぎではありません。直るまで、期限が近づいても気づけない恐れがあります。" "$LORD_REPORTS_FILE"
    recorded library/mysql 8.4.13.1 "$H1" 8.4.14 -
    run "$TOOL"
    [ "$(entries)" = "1" ]
    [ "$(records)" = "1" ]
}

@test "no token (the wrapper fails and its message has a 404): told, not read as 'no such file'" {
    printf '{"slot-api repos/own/slot-api/contents/.github/image-scan.openvex.json?ref=main": {"_http": 404, "_text": "gh-factory: token failed"}}' > "$BASE/fix/gh.json"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
}

@test "a higher number on the very image that is pinned is not a newer image" {
    mysql_product
    hub "8.4.13.2=$D1" "8.4.13.1=$D1"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "0" ]
}

@test "an unreadable exceptions document is not silent" {
    python3 - "$BASE/fix/gh.json" <<'EOF'
import base64, json, sys
json.dump({"slot-api repos/own/slot-api/contents/.github/image-scan.openvex.json?ref=main":
           {"encoding": "base64", "content": base64.b64encode(b"{ broken").decode()}}, open(sys.argv[1], "w"))
EOF
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
}

@test "the pin of a named digest is not in the product's files: told once" {
    product slot-api "mysql:8.4.13.1@$D9" mysql "$D1" docker.io/library/mysql
    hub "8.4.13.1=$D1"
    run "$TOOL"
    [ "$status" -eq 0 ]
    run "$TOOL"
    [ "$(entries)" = "1" ]
    grep -q "固定した版が、製品の file に見つかりません" "$LORD_REPORTS_FILE"
    grep -qx " *頼むこと: なし(エージェント側が固定と例外の食い違いを調べます)" "$LORD_REPORTS_FILE"
    grep -qx " *急ぎではありません。期限の 14 日前の知らせは出ます。" "$LORD_REPORTS_FILE"
    ! grep -q "新しい版" "$LORD_REPORTS_FILE" || false
    ! grep -q "陣が" "$LORD_REPORTS_FILE" || false
    [ "$(curls)" = "0" ]
}

@test "an image outside Docker Hub: no request is sent anywhere else; recorded once, not told" {
    product slot-api "quay.io/keycloak/keycloak:26.8.3@$D1" keycloak "$D1" quay.io/keycloak/keycloak
    run "$TOOL"
    [ "$status" -eq 0 ]
    [[ "$output" == *"recorded only (not told to the owner): slot-api: quay.io/keycloak/keycloak"* ]]
    recorded quay.io/keycloak/keycloak 26.8.3 "$H1" not-watched -
    grep -q '"entry": "newer.tsv"' "$BASE/logs/image_watch/state.json"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already recorded: nohub:slot-api:"* ]]
    [ "$(records)" = "1" ]
    [ "$(entries)" = "0" ]
    [ ! -e "$LORD_REPORTS_FILE" ]
    [ "$(curls)" = "0" ]
}

@test "an image outside Docker Hub near its last day: the expiry is told, and nothing about newer versions" {
    product slot-api "quay.io/keycloak/keycloak:26.8.3@$D1" keycloak "$D1" quay.io/keycloak/keycloak
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    [ "$(records)" = "1" ]
    grep -q "期限を迎えます(残り 14 日以内): keycloak/keycloak。" "$LORD_REPORTS_FILE"
    ! grep -q "Docker Hub の外" "$LORD_REPORTS_FILE" || false
    ! grep -q "新しい版" "$LORD_REPORTS_FILE" || false
}

@test "from an old state file: an image outside Docker Hub told before is neither told nor recorded again" {
    product slot-api "quay.io/keycloak/keycloak:26.8.3@$D1" keycloak "$D1" quay.io/keycloak/keycloak
    old_state "nohub:slot-api:$D1"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already told: nohub:slot-api:"* ]]
    [ "$(entries)" = "0" ]
    [ "$(records)" = "0" ]
}

@test "the fixed versions cannot be read: told in the words of the expiry watch, which goes on" {
    mysql_product
    python3 - "$BASE/fix/gh.json" <<'EOF'
import json, sys
table = json.load(open(sys.argv[1]))
table["slot-api repos/own/slot-api/git/trees/main?recursive=1"] = {"_http": 500}
json.dump(table, open(sys.argv[1], "w"))
EOF
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "2" ]
    grep -q "期限を迎えます" "$LORD_REPORTS_FILE"
    grep -q "slot-api の image の例外の期限の見張りに、読めない物がありました: 固定した版を書いた file。" "$LORD_REPORTS_FILE"
    grep -qx " *急ぎではありません。期限の 14 日前の知らせは出ます。" "$LORD_REPORTS_FILE"
    ! grep -q "新しい版" "$LORD_REPORTS_FILE" || false
    ! grep -q "気づけない" "$LORD_REPORTS_FILE" || false
}

@test "the purl without repository_url: the repository is taken from the pin" {
    product slot-api "migrate/migrate:v4.20.1@$D2" migrate "$D2" ""
    hub "v4.20.1=$D2"
    run "$TOOL"
    [ "$status" -eq 0 ]
    grep -q "hub.docker.com/v2/repositories/migrate/migrate/tags" "$BASE/curl_calls"
}

@test "requests: only hub.docker.com, https, no redirect, no curlrc; a next page elsewhere is refused" {
    mysql_product
    printf '{"/tags?": {"results": [], "next": "https://evil.example/tags"}}' > "$BASE/fix/hub.json"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(curls)" = "1" ]
    ! grep -v '^https://hub.docker.com/v2/repositories/' "$BASE/curl_calls" || false
    grep -q '^\["-q", "-sS", "--proto", "=https"' "$BASE/curl_args"
    ! grep -q '"-L"\|--location' "$BASE/curl_args" || false
}

@test "the pinned tag is not on the list: its own page is read" {
    mysql_product
    printf '{"/tags?": {"results": [], "next": null}, "/tags/8.4.13.1": {"name": "8.4.13.1", "digest": "%s"}}' "$D2" > "$BASE/fix/hub.json"
    run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(curls)" = "2" ]
    recorded library/mysql 8.4.13.1 "$H1" - "$H2"
}

@test "--dry-run works with the flag off, prints what it would only record and writes nothing" {
    flag off
    mysql_product
    hub "8.4.14=$D9" "8.4.13.1=$D1"
    run "$TOOL" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"dry-run, would only record (not told to the owner): slot-api: library/mysql:8.4.13.1(上の版 8.4.14)"* ]]
    [[ "$output" != *"would tell"* ]]
    [ ! -e "$BASE/logs" ]
    [ ! -e "$LORD_REPORTS_FILE" ]
}

@test "the ledger refuses or fails: the state is not marked and is tried again" {
    mysql_product
    hub "8.4.14=$D9" "8.4.13.1=$D1"
    printf '#!/usr/bin/env bash\ncat >/dev/null\necho boom >&2\nexit 3\n' > "$BASE/ledger_broken"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" IMAGE_WATCH_LORD_REPORTS="$BASE/ledger_broken" run "$TOOL"
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not be put into the ledger"* ]]
    [ "$(records)" = "1" ]
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    [ "$(records)" = "1" ]
}

@test "several images: a line each in the record, the expiry in one entry; later only the new one is recorded" {
    local r="docker.io/library/php" specs=() i
    for i in 1 2 3 4 5; do
        specs+=("php:8.$i-cli@sha256:$(printf '%064d' "$i")|php|sha256:$(printf '%064d' "$i")|$r")
    done
    many slot-api "${specs[@]}"
    printf '{"/tags?": {"results": [{"name": "8.9-cli", "digest": "%s"}], "next": null}' "$D9" > "$BASE/fix/hub.json"
    for i in 1 2 3 4 5; do
        printf ', "/tags/8.%s-cli": {"digest": "sha256:%064d"}' "$i" "$i" >> "$BASE/fix/hub.json"
    done
    printf '}' >> "$BASE/fix/hub.json"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    [ "$(records)" = "5" ]
    ! grep -q '新しい版' "$LORD_REPORTS_FILE" || false
    grep -q "期限を迎えます(残り 14 日以内): library/php。" "$LORD_REPORTS_FILE"
    [ "$(grep -c '"newer:slot-api:' "$BASE/logs/image_watch/state.json")" = "5" ]
    [ "$(grep -c '"expiry:slot-api:' "$BASE/logs/image_watch/state.json")" = "5" ]
    grep -q 'library/php:8.5-cli(上の版 8.9-cli)' "$BASE/logs/image_watch/state.json"
    grep -q 'name=-cli' "$BASE/curl_calls"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "1" ]
    [ "$(records)" = "5" ]
    specs+=("php:8.6-cli@sha256:$(printf '%064d' 6)|php|sha256:$(printf '%064d' 6)|$r")
    many slot-api "${specs[@]}"
    printf '{"/tags?": {"results": [{"name": "8.9-cli", "digest": "%s"}, {"name": "8.1-cli", "digest": "sha256:%064d"}, {"name": "8.2-cli", "digest": "sha256:%064d"}, {"name": "8.3-cli", "digest": "sha256:%064d"}, {"name": "8.4-cli", "digest": "sha256:%064d"}, {"name": "8.5-cli", "digest": "sha256:%064d"}, {"name": "8.6-cli", "digest": "sha256:%064d"}], "next": null}}' "$D9" 1 2 3 4 5 6 > "$BASE/fix/hub.json"
    IMAGE_WATCH_NOW="2026-12-19T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    [ "$(records)" = "6" ]
    [ "$(tail -n 1 "$(record)" | cut -f3,4,6)" = "$(printf 'library/php\t8.6-cli\t8.9-cli')" ]
}

@test "several images of one kind: one entry, three named and the rest counted" {
    local specs=() i
    for i in 1 2 3 4 5; do
        specs+=("quay.io/o/img$i:1.0@sha256:$(printf '%064d' "$i")|img$i|sha256:$(printf '%064d' "$i")|quay.io/o/img$i")
    done
    many slot-api "${specs[@]}"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    [ "$(records)" = "5" ]
    [ "$(grep -c 'ほか 2 件' "$LORD_REPORTS_FILE")" = "1" ]
}

@test "one tag of a repository fails for good while another works: the failure is told once, not every run" {
    many slot-api "php:8.1-cli@$D1|php|$D1|docker.io/library/php" "php:8.2-cli@$D2|php|$D2|docker.io/library/php"
    printf '{"/tags?": {"results": [{"name": "8.2-cli", "digest": "%s"}], "next": null}}' "$D2" > "$BASE/fix/hub.json"
    run "$TOOL"
    [ "$status" -eq 1 ]
    run "$TOOL"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
}

@test "a pin written with a default of a variable is found: compose \${X:-tag@digest} and Dockerfile ARG" {
    product slot-api "grafana/k6:\${K6_VERSION:-2.4.0@$D1}" k6 "$D1" docker.io/grafana/k6
    hub "2.4.0=$D1" "2.5.0=$D9"
    run "$TOOL"
    [ "$status" -eq 0 ]
    recorded grafana/k6 2.4.0 "$H1" 2.5.0 -
    python3 - "$BASE/fix/gh.json" "$D1" <<'EOF'
import base64, json, sys
table = json.load(open(sys.argv[1]))
root = "slot-api repos/own/slot-api/"
text = "ARG V=2.6.0\n# FROM grafana/k6:9.9.9@%s\nFROM grafana/k6:${V}@%s\n" % (sys.argv[2], sys.argv[2])
table[root + "git/trees/main?recursive=1"] = {"tree": [{"type": "blob", "path": "docker/x.Dockerfile"}]}
table[root + "contents/docker/x.Dockerfile?ref=main"] = {"encoding": "base64", "content": base64.b64encode(text.encode()).decode()}
json.dump(table, open(sys.argv[1], "w"))
EOF
    hub "2.6.0=$D1" "2.7.0=$D9"
    run "$TOOL"
    [ "$status" -eq 0 ]
    recorded grafana/k6 2.6.0 "$H1" 2.7.0 -
}

@test "usage and an unknown project are refused with exit 2" {
    run "$TOOL" --apply
    [ "$status" -eq 2 ]
    run "$TOOL" --project not-factory
    [ "$status" -eq 2 ]
}

# code <project> <timestamp>... : the exceptions of the code scan, one entry per timestamp
code() {
    python3 - "$BASE/fix/gh.json" "$@" <<'EOF'
import base64, json, os, sys
path, project = sys.argv[1:3]
table = json.load(open(path)) if os.path.exists(path) else {}
entries = [{"rule": "rules.go.lang.x", "path": "internal/f%d.go" % n, "code": "w.Write(b)", "status": "not_affected",
            "justification": "inline_mitigations_already_exist", "impact_statement": "s", "timestamp": stamp}
           for n, stamp in enumerate(sys.argv[3:])]
text = json.dumps({"version": 1, "exceptions": entries})
table["%s repos/own/%s/contents/.github/code-scan-exceptions.json?ref=main" % (project, project)] = {
    "encoding": "base64", "content": base64.encodebytes(text.encode()).decode()}
json.dump(table, open(path, "w"))
EOF
}

# code_answer <project> <json answer>
code_answer() {
    python3 - "$BASE/fix/gh.json" "$1" "$2" <<'EOF'
import json, os, sys
path, project = sys.argv[1:3]
table = json.load(open(path)) if os.path.exists(path) else {}
table["%s repos/own/%s/contents/.github/code-scan-exceptions.json?ref=main" % (project, project)] = json.loads(sys.argv[3])
json.dump(table, open(path, "w"))
EOF
}

T1="2026-12-18T04:38:00Z"

@test "code scan: not within 14 days -> nothing (14 days and a minute before the last day)" {
    code slot-api "$T1" "$T1"
    IMAGE_WATCH_NOW="2027-03-04T04:37:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "0" ]
    [[ "$output" == *"slot-api: 2 exception(s) of the code scan"* ]]
}

@test "code scan: within 14 days -> one entry with the count, and the same state is not told twice" {
    code slot-api "$T1" "$T1" "$T1" "$T1" "$T1" "$T1" "$T1" "$T1" "$T1"
    IMAGE_WATCH_NOW="2027-03-04T04:39:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    grep -q "slot-api のコードの検査の例外 9 件が、2027-03-18 に期限を迎えます(残り 14 日以内)。" "$LORD_REPORTS_FILE"
    grep -qx " *頼むこと: なし(エージェント側が確かめ直して、コードを直すか例外を書き直します)" "$LORD_REPORTS_FILE"
    ! grep -q "陣" "$LORD_REPORTS_FILE" || false
    IMAGE_WATCH_NOW="2027-03-10T00:00:00Z" run "$TOOL"
    IMAGE_WATCH_NOW="2027-03-20T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    [[ "$output" == *"already told"* ]]
}

@test "code scan: only the entries inside 14 days are counted; a later one and a renewed one are new states" {
    code slot-api "$T1" "2027-01-10T00:00:00Z"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "1" ]
    grep -q "例外 1 件が、2027-03-18" "$LORD_REPORTS_FILE"
    IMAGE_WATCH_NOW="2027-03-28T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "2" ]
    grep -q "例外 1 件が、2027-04-10 に期限を迎えます" "$LORD_REPORTS_FILE"
    code slot-api "2027-03-28T00:00:00Z"
    IMAGE_WATCH_NOW="2027-06-20T00:00:00Z" run "$TOOL"
    [ "$(entries)" = "3" ]
    grep -q "例外 1 件が、2027-06-26" "$LORD_REPORTS_FILE"
}

@test "code scan: past the last day when first seen, with different days: says so" {
    code slot-api "$T1" "2026-12-20T00:00:00Z"
    IMAGE_WATCH_NOW="2027-04-01T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    grep -q "コードの検査の例外 2 件が、早い物で 2027-03-18 に期限を過ぎました。" "$LORD_REPORTS_FILE"
}

@test "code scan: a product without the file is skipped silently; an empty list too" {
    registry plain empty slot-api
    code empty
    code slot-api "$T1"
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 0 ]
    [ "$(entries)" = "1" ]
    grep -q "slot-api のコードの検査の例外 1 件" "$LORD_REPORTS_FILE"
    ! grep -q "plain\|empty" "$LORD_REPORTS_FILE" || false
}

@test "code scan: GitHub is down: told (not silent) once, exit 1; told again after it worked in between" {
    code_answer slot-api '{"_http": 502}'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [[ "$output" == *"code-exceptions: GitHub cannot be read (HTTP 502)"* ]]
    [ "$(entries)" = "1" ]
    grep -q "slot-api のコードの検査の例外の期限の見張りに、読めない物がありました。" "$LORD_REPORTS_FILE"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
    code slot-api "$T1"
    run "$TOOL"
    [ "$status" -eq 0 ]
    code_answer slot-api '{"_http": 502}'
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "2" ]
}

@test "code scan: an unreadable document is not silent, and does not hide the image watch" {
    mysql_product
    hub "8.4.14=$D9" "8.4.13.1=$D1"
    code slot-api "yesterday"
    run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "1" ]
    grep -q "コードの検査の例外の期限の見張りに、読めない物がありました。" "$LORD_REPORTS_FILE"
    recorded library/mysql 8.4.13.1 "$H1" 8.4.14 -
}

@test "code scan: an unreadable image document does not hide the code-scan expiry" {
    code slot-api "$T1"
    python3 - "$BASE/fix/gh.json" <<'EOF'
import json, sys
table = json.load(open(sys.argv[1]))
table["slot-api repos/own/slot-api/contents/.github/image-scan.openvex.json?ref=main"] = {"_http": 500}
json.dump(table, open(sys.argv[1], "w"))
EOF
    IMAGE_WATCH_NOW="2027-03-05T00:00:00Z" run "$TOOL"
    [ "$status" -eq 1 ]
    [ "$(entries)" = "2" ]
    grep -q "slot-api のコードの検査の例外 1 件が" "$LORD_REPORTS_FILE"
}
