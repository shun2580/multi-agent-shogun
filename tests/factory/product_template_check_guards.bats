#!/usr/bin/env bats
# 雛形の scripts/ci/check-guards.sh(守りを作り物の例で打つ自己検査)の試験。
# 雛形の写しを 1 つの repo にして打つ。PATH には docker・curl・composer・npm・go などの「踏んだら記す」偽物を置く:
# check-guards.sh は自分の代役をその前に置くので、記しは 1 行も残らない。1 行でも残れば、本物の道具や網へ出る道がある。
# 守りを壊した写しで、狙った例が NOT OK になることも見る。網も Docker も使わぬ。

setup() {
    PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    PRODUCT="$PROJECT_ROOT/templates/factory-product/repo"
    WORK="$(mktemp -d "$BATS_TEST_TMPDIR/product.XXXXXX")"
    TRIP="$BATS_TEST_TMPDIR/trip"
    TRIPPED="$BATS_TEST_TMPDIR/tripped.log"
    TEMP="$BATS_TEST_TMPDIR/temp"
    mkdir -p "$TRIP" "$TEMP"
    : >"$TRIPPED"
    local tool
    for tool in docker curl wget composer npm go grype; do
        printf '#!/usr/bin/env bash\necho "%s $*" >>"%s"\nexit 97\n' "$tool" "$TRIPPED" >"$TRIP/$tool"
        chmod +x "$TRIP/$tool"
    done
    cp -a "$PRODUCT/." "$WORK/"
    git_in init -q -b main
    commit_all
}

git_in() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$WORK" -c user.name=tester \
        -c user.email=tester@example.invalid -c core.hooksPath=/dev/null "$@"
}

commit_all() {
    git_in add -A -f
    git_in commit -q --allow-empty -m product
}

# 写しの repo の自己検査を打つ。引数は env への追加(NAME=value)。
check() {
    run env PATH="$TRIP:$PATH" TMPDIR="$TEMP" "$@" bash "$WORK/scripts/ci/check-guards.sh"
    printf '%s\n' "$output"
}

# change <file> <old> <new>: 写しの file の字を替える。old が丁度 1 度でなければ試験を落とす(空振りの壊しを防ぐ)。
change() {
    python3 - "$WORK/$1" "$2" "$3" <<'PY'
import sys

path, old, new = sys.argv[1:4]
with open(path, encoding="utf-8") as handle:
    text = handle.read()
if text.count(old) != 1:
    sys.exit("%r occurs %d times in %s" % (old, text.count(old), path))
with open(path, "w", encoding="utf-8") as handle:
    handle.write(text.replace(old, new))
PY
}

# 壊した写しは落ち、狙った組の狙った例が NOT OK になる
red() {
    [ "$status" -eq 1 ]
    grep -qxF -- "NOT OK: $1: $2" <<<"$output"
    grep -qF -- "check-guards: $1: NOT OK (" <<<"$output"
}

# 落ちて、NOT OK の行は名指した例(「組: 名」)と丁度同じ(ほかの例は赤にならぬ)
only_red() {
    [ "$status" -eq 1 ]
    [ "$(grep '^NOT OK: ' <<<"$output" | LC_ALL=C sort)" = "$(printf 'NOT OK: %s\n' "$@" | LC_ALL=C sort)" ]
}

has_line() { grep -qxF -- "$1" <<<"$output"; }

untripped() {
    cat "$TRIPPED"
    [ ! -s "$TRIPPED" ]
}

@test "G1) 素の雛形は全部 ok: 4 組とも通り、飛ばしは build する image の 4 つと DEVELOPMENT_NOT_FAILING の 1 つだけ。踏んだ道具は 0、一時の物は残らぬ" {
    check
    [ "$status" -eq 0 ]
    ! grep -q '^NOT OK' <<<"$output" || false
    local group
    for group in "image scan" "audit" "classifier" "standing gate"; do
        grep -qE "^check-guards: $group: ok \([0-9]+ ok, 0 NOT OK, [0-9]+ skipped\)$" <<<"$output"
    done
    [ "$(grep -c '^skipped: ' <<<"$output")" -eq 5 ]
    [ "$(grep -c '^skipped: image scan: .*(BUILDS is empty: this product builds no image)$' <<<"$output")" -eq 4 ]
    has_line "skipped: audit: an advisory of a package that ships fails without a base in a lock file of DEVELOPMENT_NOT_FAILING (DEVELOPMENT_NOT_FAILING names no Composer or npm lock file)"
    [ "$(tail -n 1 <<<"$output")" = "check-guards: 78 ok, 0 NOT OK, 5 skipped (not in this product)" ]
    # 末の行の数は、出した例の行の数と同じ
    [ "$(tail -n 1 <<<"$output" | awk '{print $2}')" -eq "$(grep -c '^ok: ' <<<"$output")" ]
    has_line "not tried: classifier: no case of an update with npm (verdict auto or owner)"
    has_line "not tried: classifier: no case of an update with Go (verdict auto or owner)"
    untripped
    [ -z "$(ls -A "$TEMP")" ]
}

@test "G2) 打つのは製品の本物の file: 出した blob の id は写しの file の id と同じ" {
    check
    [ "$status" -eq 0 ]
    local path id
    for path in scripts/ci/scan-images.sh scripts/ci/audit-dependencies.sh scripts/ci/dependency-class.sh \
        scripts/ci/dependency-class/php.sh scripts/ci/contract-of-pr.sh .github/workflows/ci.yml \
        .github/workflows/security.yml; do
        id="$(git_in hash-object "$path")"
        grep -qF -- "$path ${id:0:12}" <<<"$output"
    done
}

@test "G3) 呼び手の環境(GITHUB_・token・proxy・代役の変数)は守りへ渡らぬ" {
    : >"$BATS_TEST_TMPDIR/summary"
    : >"$BATS_TEST_TMPDIR/out"
    check GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out" \
        GITHUB_EVENT_NAME=schedule GH_TOKEN=x DOCKER_HOST=tcp://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 \
        FINDINGS=madeup=CVE-9 PULL_FAILS=registry
    [ "$status" -eq 0 ]
    [ ! -s "$BATS_TEST_TMPDIR/summary" ]
    [ ! -s "$BATS_TEST_TMPDIR/out" ]
    untripped
}

@test "G4) 代役が PATH の先頭に無ければ、何も打たずに落ちる(踏んだ道具は 0)" {
    change scripts/ci/check-guards.sh '"PATH": fakes + os.pathsep + os.environ.get("PATH", os.defpath),' \
        '"PATH": os.environ.get("PATH", os.defpath),'
    check
    [ "$status" -eq 1 ]
    has_line "NOT OK: check-guards: the stand-in of docker is not the one that would be run; nothing was tried"
    ! grep -q '^ok: ' <<<"$output" || false
    untripped
}

@test "G5) 代役でなく道具そのものへ出る形にすると、踏み板が記して赤になる" {
    change scripts/ci/check-guards.sh '"PATH": fakes + os.pathsep + os.environ.get("PATH", os.defpath),' \
        '"PATH": os.environ.get("PATH", os.defpath),'
    change scripts/ci/check-guards.sh 'if shutil.which(name, path=environment["PATH"]) != os.path.join(fakes, name):' \
        'if False:'
    check
    [ "$status" -eq 1 ]
    grep -q '^NOT OK: ' <<<"$output"
    [ -s "$TRIPPED" ]
}

@test "S1) image scan を壊す: 増えた弱点を残りに数える" {
    change scripts/ci/scan-images.sh \
        '(added if key not in before or len(versions) > len(before[key][0]) else carried).append(text)' \
        'carried.append(text)'
    check
    red "image scan" "a finding that only the change has fails"
}

@test "S2) image scan を壊す: workflow が push でも土台を渡す" {
    change .github/workflows/security.yml 'bash scripts/ci/scan-images.sh --base="$base"' \
        'bash scripts/ci/scan-images.sh --base="$(git rev-parse HEAD^1)"'
    check
    red "image scan" "the workflow gives no base on a push or a daily run"
}

@test "S3) image scan と audit を壊す: workflow の checkout が浅く、土台の commit が無い" {
    python3 - "$WORK/.github/workflows/security.yml" <<'END'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    text = handle.read()
if text.count("fetch-depth: 2 ") != 2:
    sys.exit("the depth of the two jobs is not written as expected")
with open(path, "w", encoding="utf-8") as handle:
    handle.write(text.replace("fetch-depth: 2 ", "fetch-depth: 1 "))
END
    check
    red "image scan" "the workflow gives the base on a pull request"
    red "audit" "the workflow gives the base on a pull request"
}

@test "S4) image scan を壊す: workflow が土台に PR 自身を渡す" {
    change .github/workflows/security.yml "base=\$(git rev-parse --verify 'HEAD^1^{commit}')
          fi
          bash scripts/ci/scan-images.sh" "base=\$(git rev-parse --verify 'HEAD^2^{commit}')
          fi
          bash scripts/ci/scan-images.sh"
    check
    only_red "image scan: the workflow fails a pull request that adds a finding"
}

@test "A3) audit を壊す: workflow が土台に PR 自身を渡す" {
    change .github/workflows/security.yml "base=\$(git rev-parse --verify 'HEAD^1^{commit}')
          fi
          bash scripts/ci/audit-dependencies.sh" "base=\$(git rev-parse --verify 'HEAD^2^{commit}')
          fi
          bash scripts/ci/audit-dependencies.sh"
    check
    only_red "audit: the workflow fails a pull request that adds an advisory"
}

@test "A4) audit を壊す: 土台の無い走りで、開発用を赤にしない lock の本番の部品の弱点を通す" {
    printf '{"name": "made/app"}\n' >"$WORK/composer.json"
    printf '{"content-hash": "x", "packages": [], "packages-dev": []}\n' >"$WORK/composer.lock"
    change scripts/ci/audit-dependencies.sh 'DEVELOPMENT_NOT_FAILING=()' 'DEVELOPMENT_NOT_FAILING=(composer.lock)'
    change scripts/ci/audit-dependencies.sh 'return 1 if added or refused else 0' \
        'return 1 if (added and mode == "compare") or refused else 0'
    commit_all
    check
    only_red "audit: an advisory of a package that ships fails without a base in a lock file of DEVELOPMENT_NOT_FAILING"
}

@test "A1) audit を壊す: 増えた弱点があっても通す" {
    change scripts/ci/audit-dependencies.sh 'return 1 if added or refused else 0' 'return 0'
    check
    red "audit" "Composer: an advisory that the change adds fails and is named"
    red "audit" "npm: a high advisory that the change adds fails and is named"
    red "audit" "Go: a called advisory that the change adds fails and is named"
}

@test "A2) audit を壊す: 土台が無い時の弱点を落とさぬ" {
    change scripts/ci/audit-dependencies.sh '        [ "$status" = 0 ] || failed+=("$check")
        listed=0' '        listed=0'
    check
    red "audit" "Composer: the same advisories fail without a base"
    red "audit" "npm: an advisory fails without a base"
}

@test "C1) classifier を壊す: 製品に入る部品があっても auto にする" {
    change scripts/ci/dependency-class.sh \
        'if not line["reasons"] and line["packages"] and all(p["class"] == "A" for p in line["packages"]):' \
        'if line["packages"]:'
    check
    red "classifier" "a fix of a package that ships is for the owner"
}

@test "C2) classifier を壊す: build が読んだ file を数えぬ" {
    change scripts/ci/dependency-class/php.sh \
        'results[name]["read"] = sum(1 for link in witnesses[name] if os.stat(link).st_atime_ns > 0)' \
        'results[name]["read"] = 0'
    check
    red "classifier" "a fix of a package that the build reads is for the owner"
}

@test "C3) classifier を壊す: 弱点を 1 つも直さぬ更新を通す" {
    change scripts/ci/dependency-class.sh 'reasons.append("no_advisory_fixed")' 'pass'
    check
    red "classifier" "an update that fixes no advisory is for the owner"
}

@test "C5) classifier を壊す: 変更の側の版を取りに行って入れる" {
    change scripts/ci/dependency-class/php.sh '    cache = os.path.join(work, "cache")
' '    shutil.copy(os.path.join(request["headdir"], lock), os.path.join(installed, lock))
    cache = os.path.join(work, "cache")
'
    check
    red "classifier" "only the packages of the base lock are installed, and nothing of a new version is fetched or run"
    grep -qF "installed: made-up/lib@1.0.0, made-up/tool@1.0.1;" <<<"$output"
}

@test "C6) classifier を壊す: install が script と plugin を止めぬ" {
    change scripts/ci/dependency-class/php.sh '"--no-scripts", "--no-plugins", ' ''
    check
    red "classifier" "only the packages of the base lock are installed, and nothing of a new version is fetched or run"
}

@test "C7) classifier を壊す: 宣言に無い lock を、宣言に在る物として判じる" {
    change scripts/ci/dependency-class/php.sh 'if not composer_lock(lock) or lock not in locks:' \
        'locks.setdefault(lock, "prod")
        if not composer_lock(lock):'
    check
    red "classifier" "an update of a lock that the declaration does not name is for the owner"
}

@test "C4) 読んだ記録が残らぬ file system(noatime の形): 黙って緑にも飛ばしにもせず、訳を出して落ちる" {
    # 代役の composer と下調べの読みの後で atime を戻す。noatime の mount で残る形と同じ
    change scripts/ci/check-guards.sh '    open(os.path.join(here, "composer.json")).read()
' '    seen = os.path.join(here, "composer.json")
    open(seen).read()
    os.utime(seen, ns=(0, os.stat(seen).st_mtime_ns))
'
    change scripts/ci/check-guards.sh '            handle.read()
        if os.stat(path).st_atime_ns > 0:' '            handle.read()
        os.utime(path, ns=(0, os.stat(path).st_mtime_ns))
        if os.stat(path).st_atime_ns > 0:'
    check
    red "classifier" "reading a file leaves a record here, without which no update is auto"
    red "classifier" "a fix of a package that does not ship is auto"
    grep -qF "the classifier can never answer auto here" <<<"$output"
    grep -qF "reading a file leaves no record here" <<<"$output"
    ! grep -q '^skipped: classifier' <<<"$output" || false
}

@test "C8) classifier を壊す: lock のほかの file の変更を見ぬ" {
    change scripts/ci/check-lock-only.sh 'raise Stop("other_file"' 'continue  # ('
    check
    only_red "classifier: a fix that comes with a change of another file is for the owner"
}

@test "C9) classifier を壊す: 分けの script を PR の head から取る" {
    change .github/workflows/ci.yml 'git archive --format=tar -o "$work.tar" "$base"' \
        'git archive --format=tar -o "$work.tar" "$HEAD_SHA"'
    check
    only_red "classifier: a pull request cannot replace the classifier with its own"
}

@test "C10) classifier を壊す: 部品の足しを通す" {
    change scripts/ci/check-lock-only.sh \
        'raise Stop("set_changed", "%s: a package is added or removed: %s" % (clean(path), names))
    raised = []
    for name in sorted(before):
        (section_a, a)' 'pass
    raised = []
    for name in sorted(before):
        (section_a, a)'
    check
    only_red "classifier: a fix that also adds a package is for the owner"
}

@test "W6) standing gate を壊す: 関門の script を PR の head から取る" {
    change .github/workflows/ci.yml 'git show "$BASE_SHA:$script" > "$RUNNER_TEMP/contract-of-pr.sh"' \
        'git show "HEAD:$script" > "$RUNNER_TEMP/contract-of-pr.sh"'
    check
    only_red "standing gate: a pull request cannot replace the script of the gate with its own"
}

@test "W1) standing gate を壊す: verdict が auto でなくても常の承認を通す" {
    change .github/workflows/ci.yml 'if [ "$VERDICT" != auto ]; then' 'if [ "$VERDICT" = never ]; then'
    check
    red "standing gate" "a standing approval with verdict owner fails"
}

@test "W2) standing gate を壊す: 常の承認を名指した契約を standing=false と書く" {
    change scripts/ci/contract-of-pr.sh 'handle.write("standing=%s\n" % ("true" if standing else "false"))' \
        'handle.write("standing=false\n")'
    check
    red "standing gate" "a contract that names a standing approval is written standing=true"
}

@test "W4) standing gate を壊す: 使える lock の名から go.sum を落とす" {
    change scripts/ci/contract-of-pr.sh '"composer.lock", "go.mod", "go.sum", "package-lock.json"' \
        '"composer.lock", "go.mod", "package-lock.json"'
    check
    red "standing gate" "a standing approval can be used for go.sum"
}

@test "W5) standing gate を壊す: lock でない名も通す" {
    change scripts/ci/contract-of-pr.sh ' or parts[-1] not in LOCK_FILE_NAMES:' ':'
    check
    red "standing gate" "a standing contract that lists a file other than a lock file stops the job"
}

@test "W3) standing gate を壊す: 常の承認で変えてよい file を見ぬ" {
    change scripts/ci/contract-of-pr.sh \
        'check_files(api, number, event_head, check_standing(api, repository, owner, contract, doc))' \
        'check_standing(api, repository, owner, contract, doc)'
    check
    red "standing gate" "a file that the standing contract does not list stops the job"
}

@test "P1) 製品の設定を埋めた写しでも全部 ok: BUILDS・image の名の頭・composer の image・試験のデータ・開発用の lock" {
    mkdir -p "$WORK/docker" "$WORK/tests/data"
    printf 'FROM scratch\n' >"$WORK/docker/Dockerfile"
    printf '{"name": "made/data"}\n' >"$WORK/tests/data/composer.json"
    printf '{"name": "made/app"}\n' >"$WORK/composer.json"
    printf '{"content-hash": "x", "packages": [], "packages-dev": []}\n' >"$WORK/composer.lock"
    change scripts/ci/scan-images.sh 'BUILDS=()' 'BUILDS=(
    "app-1 docker docker/Dockerfile VERSION=1"
    "app-2 docker docker/Dockerfile VERSION=2"
)'
    change scripts/ci/scan-images.sh 'REQUIRE_REGISTRY_IMAGE=0' 'REQUIRE_REGISTRY_IMAGE=1'
    change scripts/ci/check-image-pins.sh 'LOCAL_IMAGE_PREFIX="local-"' 'LOCAL_IMAGE_PREFIX="my-"'
    change scripts/ci/audit-dependencies.sh 'COMPOSER_IMAGE="composer:2@sha256:' \
        'COMPOSER_IMAGE="registry.example/composer:2@sha256:'
    change scripts/ci/audit-dependencies.sh 'UNLOCKED_TEST_DATA=()' 'UNLOCKED_TEST_DATA=(tests)'
    change scripts/ci/audit-dependencies.sh 'DEVELOPMENT_NOT_FAILING=()' 'DEVELOPMENT_NOT_FAILING=(composer.lock)'
    commit_all
    check
    [ "$status" -eq 0 ]
    has_line "ok: image scan: a finding of an image built here from unchanged files passes and is listed"
    has_line "ok: image scan: an image built again from changed files passes on a finding that the base image has too"
    has_line "ok: image scan: an image of the base that cannot be built fails"
    has_line "ok: image scan: a finding of an image built here fails when a file is added to what it is built from"
    has_line "ok: audit: an advisory of a package that ships fails without a base in a lock file of DEVELOPMENT_NOT_FAILING"
    ! grep -q '^skipped: image scan' <<<"$output" || false
    untripped
}

@test "P2) Composer も npm も無い Go の製品: 無い組の例は名を出して飛ばし、数える。Go の監査の例は打つ" {
    printf 'module example.invalid/app\n\ngo 1.25\n' >"$WORK/go.mod"
    commit_all
    check
    [ "$status" -eq 0 ]
    has_line "skipped: audit: Composer: an advisory that the change adds fails and is named (this product has no Composer)"
    has_line "skipped: audit: npm: a high advisory that the change adds fails and is named (this product has no npm)"
    has_line "skipped: classifier: a fix of a package that does not ship is auto (this product has no Composer)"
    has_line "ok: audit: Go: a called advisory that the change adds fails and is named"
    has_line "ok: audit: Go: a change that cannot be audited fails"
    has_line "ok: audit: the workflow gives the base on a pull request"
    has_line "not tried: classifier: no case of an update with Go (verdict auto or owner)"
    ! grep -q '^not tried: classifier: no case of an update with npm' <<<"$output" || false
    local skipped
    skipped="$(grep -c '^skipped: ' <<<"$output")"
    tail -n 1 <<<"$output" | grep -qE "^check-guards: [0-9]+ ok, 0 NOT OK, $skipped skipped \(not in this product\)$"
    untripped
}

@test "P3) Composer だけの製品: npm と Go の例は飛ばす" {
    printf '{"name": "made/app"}\n' >"$WORK/composer.json"
    printf '{"content-hash": "x", "packages": [], "packages-dev": []}\n' >"$WORK/composer.lock"
    commit_all
    check
    [ "$status" -eq 0 ]
    has_line "skipped: audit: npm: advisories that the base has too pass and are listed (this product has no npm)"
    has_line "skipped: audit: Go: a base that cannot be audited fails (this product has no Go)"
    has_line "ok: classifier: a fix of a package that does not ship is auto"
    ! grep -q '^not tried: ' <<<"$output" || false
}

@test "P4) 開発用を赤にしない lock が npm の物なら、その場所に npm の作り物を置いて打つ" {
    mkdir -p "$WORK/web"
    printf '{"name": "made-app", "version": "1.0.0"}\n' >"$WORK/web/package.json"
    printf '{"name": "made-app", "lockfileVersion": 3, "packages": {"": {"name": "made-app", "version": "1.0.0"}}}\n' \
        >"$WORK/web/package-lock.json"
    change scripts/ci/audit-dependencies.sh 'DEVELOPMENT_NOT_FAILING=()' \
        'DEVELOPMENT_NOT_FAILING=(web/package-lock.json)'
    commit_all
    check
    [ "$status" -eq 0 ]
    has_line "ok: audit: an advisory of a package that ships fails without a base in a lock file of DEVELOPMENT_NOT_FAILING"
    untripped
}

@test "E1) 守りの script が無い写しは、その組が NOT OK(黙って飛ばさぬ)" {
    git_in rm -q scripts/ci/scan-images.sh
    git_in commit -q -m gone
    check
    [ "$status" -eq 1 ]
    grep -qF "check-guards: image scan: NOT OK (" <<<"$output"
    grep -qF "scripts/ci/scan-images.sh (missing)" <<<"$output"
}

@test "E2) 引数は受けぬ" {
    run bash "$WORK/scripts/ci/check-guards.sh" --list
    [ "$status" -eq 2 ]
}
