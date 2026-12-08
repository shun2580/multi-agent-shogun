#!/usr/bin/env bats
# product_template_nosem.bats — 雛形が自らの字で check-code-exceptions.sh に拒まれぬことの試験
#
# 言語を問わぬ規則(regex)を持つ rule の dir を選んだ製品では、全ての file が「走査した file」になる。検めは走査した
# file の中の抑えの注記の語を拒むゆえ、雛形の字にその語があると、製品に写した途端に落ちる。語は雛形に書かぬ。
# 拒む物は変えぬ(路で外さぬ)ことも確かめる。Docker も網も使わぬ。使い捨ての repo は BATS_TEST_TMPDIR の下だけ。
#
# 実行: bats tests/factory/product_template_nosem.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TPL="$REPO/templates/factory-product"
    PRODUCT="$TPL/repo"
    # 製品へ写る file のうち、語を持ちやすい 4 つ
    FOUR=(
        .github/workflows/README.md
        docs/review-checklist.md
        scripts/ci/check-code-exceptions.sh
        scripts/ci/scan-code.sh
    )
}

make_product() {
    local work
    work="$(mktemp -d "$BATS_TEST_TMPDIR/product.XXXXXX")"
    cp -a "$PRODUCT/." "$work/"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q -b main "$work"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    echo "$work"
}

# 追跡する全 file を「走査した file」にした Semgrep の JSON(指摘は 0)を書き、検めを打つ
check_all_files() {
    local work=$1
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$work" add -A -f
    git -C "$work" ls-files -z | python3 -c '
import json, sys
scanned = [p for p in sys.stdin.buffer.read().decode().split("\0") if p]
json.dump({"results": [], "errors": [], "paths": {"scanned": scanned, "skipped": []}}, sys.stdout)
' > "$BATS_TEST_TMPDIR/semgrep.json"
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 TMPDIR="$BATS_TEST_TMPDIR" \
        bash "$work/scripts/ci/check-code-exceptions.sh" --results="$BATS_TEST_TMPDIR/semgrep.json" --mode=whole
}

@test "a) 雛形の file に抑えの注記の語が無い(大小を問わぬ。製品へ写らぬ ADD-PRODUCT.md を除く)" {
    local file
    for file in "${FOUR[@]}"; do [ -s "$PRODUCT/$file" ]; done
    run grep -rniI -e 'no''sem' --exclude=ADD-PRODUCT.md "$TPL"
    echo "$output"
    [ "$status" -eq 1 ]
}

@test "b) 製品の file に注記を置くと拒まれる(3 つの書き方。拒みの文は変わらぬ)" {
    local work note
    work="$(make_product)"
    mkdir -p "$work/src"
    for note in '// no''semgrep' '# no''sem: rules.javascript.lang.security.some-rule' '/* No''SemGrep */'; do
        printf 'const a = 1;\neval(input); %s\n' "$note" > "$work/src/app.js"
        run check_all_files "$work"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"src/app.js"* ]]
        [[ "$output" == *"line 2 has an inline no""semgrep comment: it does not work here (--disable-no""sem), so remove it"* ]]    done
}

@test "b2) 雛形から写った file に注記を足しても拒まれる(路で外しておらぬ)" {
    local work file
    for file in "${FOUR[@]}"; do
        work="$(make_product)"
        printf '# no''semgrep\n' >> "$work/$file"
        run check_all_files "$work"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"$file"* ]]
        [[ "$output" == *"has an inline no""semgrep comment"* ]]
    done
}

@test "c) 雛形の字そのものは、全 file を走査しても拒まれぬ" {
    local work file
    work="$(make_product)"
    run check_all_files "$work"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" != *"comment: it does not work here"* ]]
    # 4 つの file は走査の一覧に入っておる(空の一覧で通ったのではない)
    for file in "${FOUR[@]}"; do grep -qF "\"$file\"" "$BATS_TEST_TMPDIR/semgrep.json"; done
}
