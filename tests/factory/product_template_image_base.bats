#!/usr/bin/env bats
# 雛形の scripts/ci/scan-images.sh の --base(土台の commit に無い弱点が増えた時だけ落ちる)の試験。
# grype・docker・curl・sha256sum・uname は偽物。網も Docker も使わぬ。
# 偽の docker は、registry の image を「参照の名の file」、build する image を context の findings.json で表し、
# 偽の grype はその file を走査の結果として返す。

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    PRODUCT="$PROJECT_ROOT/templates/factory-product/repo"
    A="sha256:$(printf 'a%.0s' {1..64})"
    B="sha256:$(printf 'b%.0s' {1..64})"
    C="sha256:$(printf 'c%.0s' {1..64})"
    D="sha256:$(printf 'd%.0s' {1..64})"
    IMAGES="$BATS_TEST_TMPDIR/images"
    STUBS="$BATS_TEST_TMPDIR/stubs"
    DOCKER_LOG="$BATS_TEST_TMPDIR/docker.log"
    SUMMARY="$BATS_TEST_TMPDIR/summary.md"
    mkdir -p "$IMAGES" "$STUBS/pack"
    : >"$DOCKER_LOG"
    make_stubs
    WORK="$(mktemp -d "$BATS_TEST_TMPDIR/product.XXXXXX")"
    cp -a "$PRODUCT/." "$WORK/"
    git_in init -q -b main
}

git_in() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$WORK" -c user.name=tester \
        -c user.email=tester@example.invalid -c core.hooksPath=/dev/null "$@"
}

# 今の木を commit して、その sha を BASE に置く
commit_base() {
    git_in add -A -f
    git_in commit -q --allow-empty -m base
    BASE="$(git_in rev-parse HEAD)"
}

# 今の木を head として commit する
commit_head() {
    git_in add -A -f
    git_in commit -q --allow-empty -m head
}

make_stubs() {
    cat >"$STUBS/key.sh" <<'SH'
key() { printf '%s' "$1" | tr '/:@' '___'; }
SH
    cat >"$STUBS/pack/grype" <<'SH'
#!/usr/bin/env bash
. "$STUB_DIR/key.sh"
case "$*" in
    *"db update"*) echo update >>"$STUB_DIR/db.log"; exit 0 ;;
    *"db status"*) echo '{"valid": true, "built": "2026-01-01T00:00:00Z"}'; exit 0 ;;
esac
reference="" out="" previous=""
for argument in "$@"; do
    case $argument in docker:*) reference=${argument#docker:} ;; esac
    [ "$previous" != "--file" ] || out=$argument
    previous=$argument
done
printf '%s\n' "$reference" >>"$STUB_DIR/grype.log"
cp -- "$STUB_IMAGES/$(key "$reference")" "$out"
SH
    cat >"$STUBS/docker" <<'SH'
#!/usr/bin/env bash
. "$STUB_DIR/key.sh"
printf '%s\n' "$*" >>"$STUB_DOCKER_LOG"
case $1 in
    pull) [ -e "$STUB_IMAGES/$(key "${!#}")" ] ;;
    build)
        tag="" previous=""
        for argument in "$@"; do
            [ "$previous" != "--tag" ] || tag=$argument
            previous=$argument
        done
        cp -- "${!#}/findings.json" "$STUB_IMAGES/$(key "$tag")"
        ;;
esac
SH
    cat >"$STUBS/curl" <<'SH'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
    if [ "$1" = "-o" ]; then tar -czf "$2" -C "$STUB_DIR/pack" grype; fi
    shift
done
SH
    printf '#!/usr/bin/env bash\nexit 0\n' >"$STUBS/sha256sum"
    cat >"$STUBS/uname" <<'SH'
#!/usr/bin/env bash
case "$1" in -s) echo Linux ;; -m) echo x86_64 ;; *) echo Linux ;; esac
SH
    chmod +x "$STUBS/pack/grype" "$STUBS/docker" "$STUBS/curl" "$STUBS/sha256sum" "$STUBS/uname"
}

# 走査の結果の file を書く。引数: file、"脆弱性|部品|版|置き場" を 0 個以上(どれも直した版のある Critical)。
# 頭に "ignored:" を付けると、Grype が例外の文で黙らせた形(ignoredMatches)にする。
result_file() {
    python3 - "$@" <<'PY'
import json
import sys

matches, ignored = [], []
for spec in sys.argv[2:]:
    silenced = spec.startswith("ignored:")
    identifier, name, version, path = spec[len("ignored:") if silenced else 0:].split("|")
    found = {"vulnerability": {"id": identifier, "severity": "Critical",
                               "fix": {"state": "fixed", "versions": ["9.9.9"]}},
             "artifact": {"name": name, "version": version, "type": "deb", "locations": [{"path": path}]}}
    if silenced:
        found["appliedIgnoreRules"] = [{"vex-status": "not_affected"}]
    (ignored if silenced else matches).append(found)
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump({"matches": matches, "ignoredMatches": ignored}, handle)
PY
}

# registry の image の中身を決める。引数: 参照、弱点の指定。
image() {
    local ref="$1"
    shift
    result_file "$IMAGES/$(printf '%s' "$ref" | tr '/:@' '___')" "$@"
}

# compose.yaml に image の参照を並べる
compose() {
    local n=0 ref
    echo "services:" >"$WORK/compose.yaml"
    for ref in "$@"; do
        n=$((n + 1))
        printf '  s%d:\n    image: %s\n' "$n" "$ref" >>"$WORK/compose.yaml"
    done
}

# BUILDS を決める(引数はそのまま括弧の中の字)
builds() {
    sed -i "s|^BUILDS=.*|BUILDS=($1)|" "$WORK/scripts/ci/scan-images.sh"
}

# build の context。引数: dir、弱点の指定。
context() {
    local dir="$1"
    shift
    mkdir -p "$WORK/$dir"
    printf 'FROM scratch\n' >"$WORK/$dir/Dockerfile"
    result_file "$WORK/$dir/findings.json" "$@"
}

# statement を持つ例外の文を書く。引数: "脆弱性|digest|何日前" を 0 個以上。
vex() {
    python3 - "$WORK/.github/image-scan.openvex.json" "$@" <<'PY'
import datetime
import json
import sys

now = datetime.datetime.now(datetime.timezone.utc)
statements = []
for spec in sys.argv[2:]:
    name, digest, days = spec.split("|")
    statements.append({"vulnerability": {"name": name}, "products": [{"@id": "pkg:oci/app@" + digest}],
                       "status": "not_affected", "justification": "vulnerable_code_not_present",
                       "impact_statement": "not built in",
                       "timestamp": (now - datetime.timedelta(days=int(days))).strftime("%Y-%m-%dT%H:%M:%SZ")})
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump({"@context": "https://openvex.dev/ns/v0.2.0", "@id": "https://openvex.dev/docs/test",
               "author": "tester", "timestamp": now.strftime("%Y-%m-%dT%H:%M:%SZ"), "version": 1,
               "statements": statements}, handle, indent=2)
PY
}

# 走査を走らせる。引数は scan-images.sh への引数。
scan() {
    : >"$DOCKER_LOG"
    : >"$STUBS/grype.log"
    : >"$STUBS/db.log"
    : >"$SUMMARY"
    PATH="$STUBS:$PATH" STUB_DIR="$STUBS" STUB_IMAGES="$IMAGES" STUB_DOCKER_LOG="$DOCKER_LOG" \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 TMPDIR="$BATS_TEST_TMPDIR" \
        GITHUB_STEP_SUMMARY="$SUMMARY" bash "$WORK/scripts/ci/scan-images.sh" "$@"
}

ref() { printf 'registry.example/%s@%s' "$1" "$2"; }

OLD="CVE-1|openssl|1.0|/var/lib/dpkg/status"

@test "B1) 弱点を持ち込む変更は落ちる: 弱い image を足す。増えた物と残る物を分けて並べる" {
    image "$(ref app:1 "$A")" "$OLD"
    image "$(ref db:1 "$B")" "CVE-2|zlib|1.0|/var/lib/dpkg/status"
    compose "$(ref app:1 "$A")"
    commit_base
    compose "$(ref app:1 "$A")" "$(ref db:1 "$B")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"::error::scan-images: added since the base commit: CVE-2: zlib 1.0"*"no image of the base commit to compare with"* ]]
    [[ "$output" == *"that the base commit does not have: 1"* ]]
    [[ "$output" == *"::warning::scan-images: 1 vulnerability finding(s)"*"CVE-1: openssl 1.0"* ]]
    [[ "$output" != *"no vulnerability of severity Critical"* ]]
    # 同じ image は引き直さず(head の 2 つだけ)、DB は 1 度だけ取る
    [ "$(grep -c '^pull' "$DOCKER_LOG")" -eq 2 ]
    [ "$(wc -l <"$STUBS/db.log")" -eq 1 ]
}

@test "B2) digest を上げただけで、前からある弱点だけなら通る。残る物は警告と summary に名と件数が出る" {
    image "$(ref app:1 "$A")" "$OLD"
    image "$(ref app:1 "$B")" "CVE-1|openssl|1.1|/var/lib/dpkg/status"
    compose "$(ref app:1 "$A")"
    commit_base
    compose "$(ref app:1 "$B")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"::warning::scan-images: 1 vulnerability finding(s) of severity Critical with a published fix remain"*"CVE-1: openssl 1.1"* ]]
    [[ "$output" == *"passed because this change adds none; 1 finding(s)"*"remain from the base commit"* ]]
    [[ "$output" != *"no vulnerability of severity Critical with a published fix, exceptions aside"* ]]
    grep -qxF -- "pull --quiet $(ref app:1 "$A")" "$DOCKER_LOG"
    cat "$SUMMARY"
    grep -q '0 added by this change, 1 already in the base commit' "$SUMMARY"
    grep -q 'Remaining from the base commit' "$SUMMARY"
    grep -q '^CVE-1: openssl 1.1' "$SUMMARY"
}

@test "B3) 数が同じでも中身が入れ替われば落ちる。別の部品・別の置き場・同じ置き場の 2 つ目の版も増えたと見る" {
    local label spec
    image "$(ref app:1 "$A")" "$OLD"
    compose "$(ref app:1 "$A")"
    commit_base
    compose "$(ref app:1 "$B")"
    commit_head
    while IFS='~' read -r label spec; do
        [ -n "$label" ] || continue
        IFS='~' read -r -a specs <<<"$spec"
        image "$(ref app:1 "$B")" "${specs[@]}"
        run scan --base="$BASE"
        echo "[$label] -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"added since the base commit:"* ]]
    done <<'CASES'
swapped id~CVE-2|openssl|1.0|/var/lib/dpkg/status
another package~CVE-1|libssl|1.0|/var/lib/dpkg/status
another path~CVE-1|openssl|1.0|/opt/app/openssl
second version at the same path~CVE-1|openssl|1.0|/var/lib/dpkg/status~CVE-1|openssl|0.9|/var/lib/dpkg/status
CASES
}

@test "B4) tag を上げても、同じ名の image が 1 つずつ入れ替わるなら相手にする" {
    image "$(ref app:1.0 "$A")" "$OLD"
    image "$(ref app:1.1 "$B")" "$OLD"
    compose "$(ref app:1.0 "$A")"
    commit_base
    compose "$(ref app:1.1 "$B")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -qxF -- "pull --quiet $(ref app:1.0 "$A")" "$DOCKER_LOG"
}

@test "B5) 同じ名の image を横に足すのは増えた。相手が 1 つに決まらぬ入れ替えも増えた" {
    image "$(ref app:22 "$A")" "$OLD"
    image "$(ref app:18 "$B")" "$OLD"
    compose "$(ref app:22 "$A")"
    commit_base
    compose "$(ref app:22 "$A")" "$(ref app:18 "$B")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"added since the base commit: CVE-1"*"app:18"*"no image of the base commit to compare with"* ]]
    # tag 2 つを一度に上げる: どちらがどちらの続きか決められぬ
    image "$(ref app:23 "$C")" "$OLD"
    image "$(ref app:19 "$D")" "$OLD"
    compose "$(ref app:22 "$A")" "$(ref app:18 "$B")"
    commit_base
    compose "$(ref app:23 "$C")" "$(ref app:19 "$D")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"that the base commit does not have: 2"* ]]
    # 同じ 2 つの digest を同じ tag のまま上げれば、tag ごとに相手が決まる
    image "$(ref app:22 "$C")" "$OLD"
    image "$(ref app:18 "$D")" "$OLD"
    compose "$(ref app:22 "$C")" "$(ref app:18 "$D")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "B6) head に落ちる弱点が無ければ土台の image は引かぬ" {
    image "$(ref app:1 "$A")" "$OLD"
    image "$(ref app:1 "$B")"
    compose "$(ref app:1 "$A")"
    commit_base
    compose "$(ref app:1 "$B")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"no vulnerability of severity Critical with a published fix, exceptions aside"* ]]
    [ "$(grep -c '^pull' "$DOCKER_LOG")" -eq 1 ]
    [[ "$output" != *"comparing with the base commit"* ]]
}

@test "B7) 土台なし(指定なし・空・全て 0)は今のまま、前からある弱点 1 つで落ちる" {
    image "$(ref app:1 "$A")" "$OLD"
    compose "$(ref app:1 "$A")"
    commit_base
    local -a args
    for spec in none empty zeros; do
        case $spec in
            none) args=() ;;
            empty) args=(--base=) ;;
            zeros) args=(--base=0000000000000000000000000000000000000000) ;;
        esac
        run scan "${args[@]}"
        echo "$spec -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"::error::scan-images: vulnerabilities of severity Critical with a published fix: 1 "* ]]
        [[ "$output" != *"base commit"* ]]
    done
}

@test "B8) 土台の commit が読めなければ落ちる(head に弱点が無くても)。--image とは併せられぬ" {
    image "$(ref app:1 "$A")"
    compose "$(ref app:1 "$A")"
    commit_base
    local base
    for base in 1234567890123456789012345678901234567890 no-such-ref -n; do
        run scan --base="$base"
        echo "$base -> $status"
        echo "$output"
        [ "$status" -eq 2 ]
        [[ "$output" == *"the base commit cannot be read"* ]]
        [ ! -s "$STUBS/grype.log" ]
    done
    run scan --base="$BASE" --image="$(ref app:1 "$A")"
    [ "$status" -eq 2 ]
    [[ "$output" == *"--base cannot be used with --image"* ]]
}

@test "B9) 土台の側の道具の失敗と読めぬ file は落ちる(pull・走査・結果の形・pin・例外の文)" {
    image "$(ref app:1 "$A")" "$OLD"
    image "$(ref app:1 "$B")" "$OLD"
    compose "$(ref app:1 "$A")"
    commit_base
    compose "$(ref app:1 "$B")"
    commit_head
    local file
    file="$IMAGES/$(printf '%s' "$(ref app:1 "$A")" | tr '/:@' '___')"
    run scan --base="$BASE"
    [ "$status" -eq 0 ]
    # 走査の結果の形が違う
    local shape
    for shape in '{}' '{"matches": {"x": 1}}' 'not json' '{"matches": [{"vulnerability": {}}]}'; do
        printf '%s' "$shape" >"$file"
        run scan --base="$BASE"
        echo "[$shape] -> $status"
        echo "$output"
        [ "$status" -eq 2 ]
        [[ "$output" == *"the result of the scan of the base commit could not be read"* ]]
        [[ "$output" != *"passed because"* ]]
    done
    # 土台の image が引けぬ
    mv "$file" "$file.away"
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the image of the base commit could not be pulled"* ]]
    # 引けるが走査の道具が落ちる
    mkdir "$file"
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the image of the base commit could not be scanned"* ]]
}

@test "B10) 土台の木が読めなければ落ちる: digest の無い image・壊れた例外の文" {
    image "$(ref app:1 "$A")" "$OLD"
    image "$(ref app:1 "$B")" "$OLD"
    compose "registry.example/app:1"
    commit_base
    compose "$(ref app:1 "$B")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the images of the base commit cannot be read"* ]]

    compose "$(ref app:1 "$A")"
    cp "$WORK/.github/image-scan.openvex.json" "$BATS_TEST_TMPDIR/vex.keep"
    printf '{"statements": [' >"$WORK/.github/image-scan.openvex.json"
    commit_base
    cp "$BATS_TEST_TMPDIR/vex.keep" "$WORK/.github/image-scan.openvex.json"
    compose "$(ref app:1 "$B")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the files of the base commit cannot be read"* ]]
}

@test "B11) 例外を抜く変更は落ちる(土台は土台の例外で量る)。古びた土台の statement も土台から外す" {
    image "$(ref app:1 "$A")" "$OLD"
    compose "$(ref app:1 "$A")"
    local days
    for days in 1 200; do
        vex "CVE-1|$A|$days"
        commit_base
        vex
        commit_head
        run scan --base="$BASE"
        echo "days=$days -> $status"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"added since the base commit: CVE-1"* ]]
    done
    # 古びた statement を書き直す変更は通る(Grype は文に当たる物を ignoredMatches へ移す)
    vex "CVE-1|$A|1"
    image "$(ref app:1 "$A")" "ignored:$OLD"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"excepted until"* ]]
}

@test "B11b) 土台で例外にしていた物を、別の digest の image へ持ち出せば増えた" {
    image "$(ref app:1 "$A")" "ignored:$OLD"
    image "$(ref app:1 "$B")" "$OLD"
    compose "$(ref app:1 "$A")"
    vex "CVE-1|$A|1"
    commit_base
    compose "$(ref app:1 "$B")"
    vex
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"added since the base commit: CVE-1"* ]]
}

@test "B12) build する image: context が同じなら 1 度だけ build し、変われば土台の木から土台の側も build する" {
    context app "$OLD"
    builds '"app app app/Dockerfile"'
    commit_base
    echo note >"$WORK/note.txt"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    cat "$DOCKER_LOG"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^build' "$DOCKER_LOG")" -eq 1 ]

    # context が変わる: 2 度 build し、前からの弱点だけなら通る
    echo changed >"$WORK/app/file.txt"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    cat "$DOCKER_LOG"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^build' "$DOCKER_LOG")" -eq 2 ]
    grep -q -- '--tag ci-scan-base:app .*/base/app$' "$DOCKER_LOG"

    # 弱点が増える変更は落ちる
    result_file "$WORK/app/findings.json" "$OLD" "CVE-2|zlib|1.0|/lib"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"added since the base commit: CVE-2"*"built:app"* ]]
    [[ "$output" == *"that the base commit does not have: 1"* ]]

    # commit していない file が context に足されても、土台の側を別に build する。今の木を土台にし直して、
    # context の外の file だけを commit する: 足す前は 1 度の build で済む
    commit_base
    echo outside >"$WORK/note2.txt"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    cat "$DOCKER_LOG"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^build' "$DOCKER_LOG")" -eq 1 ]

    echo untracked >"$WORK/app/untracked.txt"
    run scan --base="$BASE"
    echo "$output"
    cat "$DOCKER_LOG"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^build' "$DOCKER_LOG")" -eq 2 ]
}

@test "B13) build する image: BUILDS の引数の変更は土台の引数で build する。新しい名は全て増えた" {
    context app "$OLD"
    builds '"app app app/Dockerfile GO=1.25"'
    commit_base
    builds '"app app app/Dockerfile GO=1.10"'
    commit_head
    run scan --base="$BASE"
    echo "$output"
    cat "$DOCKER_LOG"
    [ "$status" -eq 0 ]
    grep -q -- '^build --build-arg GO=1.10 ' "$DOCKER_LOG"
    grep -q -- '^build --build-arg GO=1.25 .*--tag ci-scan-base:app' "$DOCKER_LOG"

    builds '"tool app app/Dockerfile"'
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"added since the base commit: CVE-1"*"built:tool"*"no image of the base commit to compare with"* ]]
}

@test "B14) build する image: 土台が build できぬ・土台の BUILDS が読めぬ形なら落ちる。土台に無ければ全て増えた" {
    context app "$OLD"
    builds '"app app app/Dockerfile"'
    mv "$WORK/app/findings.json" "$BATS_TEST_TMPDIR/findings.json"
    commit_base
    cp "$BATS_TEST_TMPDIR/findings.json" "$WORK/app/findings.json"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the image of the base commit could not be built: built:app"* ]]

    local form
    for form in '"app app app/Dockerfile V=$VERSION"' '"app app app/Dockerfile" $(echo x)'; do
        builds "$form"
        commit_base
        builds '"app app app/Dockerfile"'
        echo "$form" >"$WORK/app/changed.txt"
        commit_head
        run scan --base="$BASE"
        echo "$form -> $status"
        echo "$output"
        [ "$status" -eq 2 ]
        [[ "$output" == *"BUILDS of scripts/ci/scan-images.sh is not a list of literal strings"* ]]
    done

    mv "$WORK/scripts/ci/scan-images.sh" "$BATS_TEST_TMPDIR/scan.keep"
    commit_base
    cp "$BATS_TEST_TMPDIR/scan.keep" "$WORK/scripts/ci/scan-images.sh"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"added since the base commit: CVE-1"* ]]
}

@test "B15) 増えた弱点があれば残る物が有っても落ち、走査が欠ければ比べて通さぬ" {
    image "$(ref app:1 "$A")" "$OLD"
    image "$(ref app:1 "$B")" "$OLD"
    image "$(ref db:1 "$C")" "CVE-3|libpq|1|/lib"
    compose "$(ref app:1 "$A")"
    commit_base
    compose "$(ref app:1 "$B")" "$(ref db:1 "$C")" "$(ref gone:1 "$D")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the image could not be pulled: $(ref gone:1 "$D")"* ]]
    [[ "$output" != *"passed because"* ]]
}

@test "B16) 部品の種だけが違えば増えたと見る" {
    image "$(ref app:1 "$A")" "$OLD"
    image "$(ref app:1 "$B")" "$OLD"
    sed -i 's/"deb"/"rpm"/' "$IMAGES/$(printf '%s' "$(ref app:1 "$B")" | tr '/:@' '___')"
    compose "$(ref app:1 "$A")"
    commit_base
    compose "$(ref app:1 "$B")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"that the base commit does not have: 1"* ]]
}

@test "B17) head の image が引けなければ、落ちる弱点が 0 でも --base の走りは落ちる" {
    image "$(ref app:1 "$A")"
    compose "$(ref app:1 "$A")"
    commit_base
    compose "$(ref app:1 "$A")" "$(ref gone:1 "$D")"
    commit_head
    run scan --base="$BASE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the image could not be pulled: $(ref gone:1 "$D")"* ]]
}
