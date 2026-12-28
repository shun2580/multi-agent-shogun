#!/usr/bin/env bats
# worktree_gc.bats — scripts/factory/worktree-gc の試験(cmd_481)
#
# 縛り:
#   - 使い捨ての repo・登録簿・worktree の根・試験用の根(settings.yaml・dashboard.md・logs/)は、すべて repo の中の追われぬ所
#     .work/ の下に試験の中で作る。本物の /home/nishikawa/worktrees・製品の clone・本物の config/ には触れぬ
#   - GitHub へ繋がぬ(gh-factory の代わりに偽の gh を WORKTREE_GC_GH で渡す。本物の発行・sudo は走らぬ)
#   - 利用者の ~/.gitconfig に触れぬ(HOME・GIT_CONFIG_GLOBAL を試験の箱に隔てる)
#
# 実行: bats tests/factory/worktree_gc.bats

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    GC="$REPO/scripts/factory/worktree-gc"
    WT="$REPO/scripts/factory/worktree.sh"

    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/factory_wtgc_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    mkdir -p "$BASE/home" "$BASE/repos" "$BASE/root" "$BASE/camp/config" "$BASE/camp/logs"
    export HOME="$BASE/home"
    export XDG_CONFIG_HOME="$BASE/home/.config"
    export GIT_CONFIG_GLOBAL="$BASE/home/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid
    export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
    export GIT_TERMINAL_PROMPT=0

    DEMO="$BASE/repos/demo-app"
    git init -q -b main "$DEMO"
    printf 'hello\n' > "$DEMO/README.md"
    git -C "$DEMO" add README.md
    git -C "$DEMO" commit -q -m "init"

    # remote を持たぬ登録の製品は、別の clone に置く(demo と同じ clone を指すと、同じ worktree が 2 度候補になる)
    NOREMOTE="$BASE/repos/noremote-app"
    git init -q -b main "$NOREMOTE"
    printf 'hello\n' > "$NOREMOTE/README.md"
    git -C "$NOREMOTE" add README.md
    git -C "$NOREMOTE" commit -q -m "init"

    cat > "$BASE/projects.yaml" <<EOF
projects:
  - id: demo
    path: "$DEMO"
    factory: true
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
  - id: noremote
    path: "$NOREMOTE"
    factory: true
    default_branch: main
  - id: plain
    path: "$DEMO"
    factory: false
    default_branch: main
current_project: demo
EOF
    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
    export SHOGUN_FACTORY_WORKTREE_ROOT="$BASE/root"
    export WORKTREE_GC_ROOT="$BASE/camp"
    export WORKTREE_GC_GH="$BASE/fake-gh"

    set_flag on
    printf '# dashboard\n\n最終更新: 2026-12-18 12:00\n\n本文の行\n' > "$BASE/camp/dashboard.md"

    # 偽の gh-factory: <project> api --method GET <path>。呼びを gh_calls に記し、PR は pr_<枝>.json から返す。
    # gh_fail が在れば HTTP 502 で失敗する。
    cat > "$BASE/fake-gh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$BASE/gh_calls"
[ -e "$BASE/gh_fail" ] && { echo "gh: HTTP 502" >&2; exit 1; }
path="\${@: -1}"
head="\$(printf '%s' "\$path" | sed -n 's/.*[?&]head=\\([^&]*\\).*/\\1/p')"
branch="\${head#*:}"
if [ -f "$BASE/pr_\$branch.json" ]; then cat "$BASE/pr_\$branch.json"; else echo '[]'; fi
EOF
    chmod +x "$BASE/fake-gh"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

set_flag() { # on | off | <行の値>
    printf 'features:\n  yaml_guard_enabled: enforce\n  worktree_gc: %s  # 試験\n  work_gc: on\nother: 1\n' "$1" > "$BASE/camp/config/settings.yaml"
}

# make_wt <issue> <名>: worktree を作り、squash で入った扱いの commit(祖先にならぬ)を 1 つ載せる。HEAD を WSHA に置く
make_wt() {
    run bash "$WT" create demo "$1" "$2"
    [ "$status" -eq 0 ]
    WPATH="$BASE/root/demo-app/ctr-$1"
    printf 'work %s\n' "$1" > "$WPATH/work-$1.txt"
    git -C "$WPATH" add "work-$1.txt"
    git -C "$WPATH" commit -q -m "work $1"
    WSHA="$(git -C "$WPATH" rev-parse HEAD)"
}

# pr_json <枝> <state> <merged_at または null> <head sha> [base]: 偽の PR を 1 件
pr_json() {
    local merged="$3"
    [ "$merged" = "null" ] || merged="\"$merged\""
    printf '[{"number":5,"state":"%s","merged_at":%s,"head":{"ref":"%s","sha":"%s","repo":{"full_name":"example-owner/demo-app"}},"base":{"ref":"%s"}}]\n' \
        "$2" "$merged" "$1" "$4" "${5:-main}" > "$BASE/pr_$1.json"
}

tsv() { ls "$BASE/camp/logs/worktree_gc/"*.tsv | tail -n 1; }
branches() { git -C "$DEMO" branch --list 'ctr-*' | wc -l | tr -d ' '; }

@test "条件が揃えば worktree と手元の枝が消え、tsv に『外した』と prune が記される・dashboard に印は付かぬ" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    run --separate-stderr "$GC"
    echo "status=$status stdout=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [ ! -e "$WPATH" ]
    [ "$(branches)" = "0" ]
    [ "$(git -C "$DEMO" worktree list | wc -l)" -eq 1 ]
    cat "$(tsv)"
    grep -q "^$BASE/root/demo-app/ctr-7	#5	外した	" "$(tsv)"
    grep -q "	prune	" "$(tsv)"
    grep -q "^# end exit=0 problems=0" "$(tsv)"
    ! grep -q WORKTREE_GC_STATUS "$BASE/camp/dashboard.md" || false
    # 製品の本体の作業木は無傷
    [ -z "$(git -C "$DEMO" status --porcelain)" ]
    [ "$(git -C "$DEMO" rev-parse --abbrev-ref HEAD)" = "main" ]
}

@test "変更のある worktree は外さず、exit 1・tsv の『外せず』・dashboard の目立つ行が出る" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    printf 'loose\n' > "$WPATH/loose.txt"
    run --separate-stderr "$GC"
    echo "status=$status stdout=[$output]"
    cat "$(tsv)"
    [ "$status" -eq 1 ]
    [ -d "$WPATH" ]
    [ -f "$WPATH/loose.txt" ]
    [ "$(branches)" = "1" ]
    grep -q "	外せず	merged, but the worktree has uncommitted or untracked changes" "$(tsv)"
    grep -q '^<!-- WORKTREE_GC_STATUS_START -->$' "$BASE/camp/dashboard.md"
    grep -q "^> 🚨 worktree_gc 外せず 1 件: $(tsv)$" "$BASE/camp/dashboard.md"
    # 印は『最終更新』の行の直後(空行 1 つ置いて)
    [ "$(sed -n '3p' "$BASE/camp/dashboard.md")" = "最終更新: 2026-12-18 12:00" ]
    [ "$(sed -n '5p' "$BASE/camp/dashboard.md")" = "<!-- WORKTREE_GC_STATUS_START -->" ]
    grep -q '^本文の行$' "$BASE/camp/dashboard.md"
}

@test "MERGED でも worktree の HEAD が PR の headRefOid と違えば外さぬ(マージの後に積んだ commit を失わぬ)" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    printf 'after merge\n' > "$WPATH/after.txt"
    git -C "$WPATH" add after.txt
    git -C "$WPATH" commit -q -m "after the merge"
    NEW="$(git -C "$WPATH" rev-parse HEAD)"
    run --separate-stderr "$GC"
    echo "status=$status"
    [ "$status" -eq 1 ]
    [ -d "$WPATH" ]
    [ "$(git -C "$DEMO" rev-parse refs/heads/ctr-7-add-thing)" = "$NEW" ]
    grep -q "	外せず	merged but the worktree HEAD ${NEW:0:12} differs from headRefOid ${WSHA:0:12}" "$(tsv)"
    grep -q "WORKTREE_GC_STATUS_START" "$BASE/camp/dashboard.md"
}

@test "MERGED でない物(open の PR・PR が無い・マージされず閉じた PR)は外さず『残す』と記し、exit 0・dashboard に印を付けぬ" {
    make_wt 7 open-one
    make_wt 8 no-pr
    make_wt 9 closed-one
    pr_json ctr-7-open-one open null "$(git -C "$BASE/root/demo-app/ctr-7" rev-parse HEAD)"
    pr_json ctr-9-closed-one closed null "$(git -C "$BASE/root/demo-app/ctr-9" rev-parse HEAD)"
    run --separate-stderr "$GC"
    echo "status=$status"
    [ "$status" -eq 0 ]
    [ -d "$BASE/root/demo-app/ctr-7" ]
    [ -d "$BASE/root/demo-app/ctr-8" ]
    [ -d "$BASE/root/demo-app/ctr-9" ]
    [ "$(branches)" = "3" ]
    cat "$(tsv)"
    grep -q "ctr-7	#5	残す	pull request is open" "$(tsv)"
    grep -q "ctr-8	-	残す	no pull request" "$(tsv)"
    grep -q "ctr-9	#5	残す	no merged pull request" "$(tsv)"
    ! grep -q WORKTREE_GC_STATUS "$BASE/camp/dashboard.md" || false
}

@test "open の PR と merged の PR が同じ枝に混在すれば、open が在る限り外さぬ" {
    make_wt 7 add-thing
    printf '[{"number":5,"state":"closed","merged_at":"2026-12-18T01:00:00Z","head":{"ref":"ctr-7-add-thing","sha":"%s","repo":{"full_name":"example-owner/demo-app"}},"base":{"ref":"main"}},{"number":6,"state":"open","merged_at":null,"head":{"ref":"ctr-7-add-thing","sha":"%s","repo":{"full_name":"example-owner/demo-app"}},"base":{"ref":"main"}}]\n' "$WSHA" "$WSHA" > "$BASE/pr_ctr-7-add-thing.json"
    run "$GC"
    [ "$status" -eq 0 ]
    [ -d "$WPATH" ]
    grep -q "	残す	pull request is open" "$(tsv)"
}

@test "別の repo(fork)の同名の枝の PR は数えず、base が default_branch でない MERGED は外さぬ" {
    make_wt 7 add-thing
    printf '[{"number":5,"state":"closed","merged_at":"2026-12-18T01:00:00Z","head":{"ref":"ctr-7-add-thing","sha":"%s","repo":{"full_name":"someone-else/demo-app"}},"base":{"ref":"main"}}]\n' "$WSHA" > "$BASE/pr_ctr-7-add-thing.json"
    run "$GC"
    [ "$status" -eq 0 ]
    [ -d "$WPATH" ]
    grep -q "	残す	no pull request" "$(tsv)"
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA" other-branch
    run "$GC"
    [ "$status" -eq 1 ]
    [ -d "$WPATH" ]
    grep -q "merged into 'other-branch', not the default branch 'main'" "$(tsv)"
}

@test "GitHub が読めぬ時は何も外さず、exit 非 0・tsv に理由・dashboard に印が出る" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    : > "$BASE/gh_fail"
    run --separate-stderr "$GC"
    echo "status=$status"
    [ "$status" -ne 0 ]
    [ -d "$WPATH" ]
    [ "$(branches)" = "1" ]
    grep -q "	外せず	GitHub cannot be read (HTTP 502)" "$(tsv)"
    grep -q "^> 🚨 worktree_gc 外せず 1 件: " "$BASE/camp/dashboard.md"
}

@test "GitHub の答えが JSON でない・登録簿が読めぬ時も何も外さず exit 非 0" {
    make_wt 7 add-thing
    printf 'not json\n' > "$BASE/pr_ctr-7-add-thing.json"
    run "$GC"
    [ "$status" -ne 0 ]
    [ -d "$WPATH" ]
    grep -q "GitHub's answer is not JSON" "$(tsv)"
    printf 'not: [valid\n' > "$BASE/projects.yaml"
    run "$GC"
    [ "$status" -ne 0 ]
    [ -d "$WPATH" ]
    grep -q "registry cannot be read" "$(tsv)"
}

@test "登録簿に remote が無い製品は GitHub を引けぬ: 外さず exit 非 0" {
    run bash "$WT" create noremote 7 add-thing
    [ "$status" -eq 0 ]
    run "$GC"
    echo "status=$status"
    [ "$status" -ne 0 ]
    [ -d "$BASE/root/noremote-app/ctr-7" ]
    grep -q "the registry remote of 'noremote' is not https://github.com/<owner>/noremote-app.git" "$(tsv)"
    [ ! -e "$BASE/gh_calls" ]
}

@test "worktree.sh が終了 1 で拒めば『外せず』・終了 3(枝が残る)なら『枝が残る』と記し、どちらも exit 1" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    printf '#!/usr/bin/env bash\necho "worktree.sh: ERROR: refused for the test" >&2\nexit 1\n' > "$BASE/fake-wt-1"
    chmod +x "$BASE/fake-wt-1"
    WORKTREE_GC_WORKTREE_SH="$BASE/fake-wt-1" run "$GC"
    [ "$status" -eq 1 ]
    [ -d "$WPATH" ]
    grep -q "	外せず	worktree.sh exit 1: worktree.sh: ERROR: refused for the test" "$(tsv)"
    printf '#!/usr/bin/env bash\necho "worktree.sh: worktree removed, but git refused" >&2\nexit 3\n' > "$BASE/fake-wt-3"
    chmod +x "$BASE/fake-wt-3"
    WORKTREE_GC_WORKTREE_SH="$BASE/fake-wt-3" run "$GC"
    [ "$status" -eq 1 ]
    grep -q "	枝が残る	worktree.sh exit 3" "$(tsv)"
    grep -q "^> 🚨 worktree_gc 外せず 1 件: " "$BASE/camp/dashboard.md"
}

@test "worktree.sh へは --merged-pr-head と PR の headRefOid を渡し、rm・--force の呼びは打たぬ" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/wt_calls"\nexit 0\n' "$BASE" > "$BASE/fake-wt-ok"
    chmod +x "$BASE/fake-wt-ok"
    WORKTREE_GC_WORKTREE_SH="$BASE/fake-wt-ok" run "$GC"
    [ "$status" -eq 0 ]
    [ "$(cat "$BASE/wt_calls")" = "remove demo 7 --merged-pr-head $WSHA" ]
    # 字の確かめ: この script(docstring とコメントを除いた実行の字)は rm・--force・-D・ファイルの削除を持たぬ
    code="$(awk '/^"""/ && !d { d=1; next } d && /^"""$/ { d=0; next } !d' "$GC" | grep -v '^[[:space:]]*#')"
    [ -n "$code" ]
    ! grep -E -- 'rm -rf|--force|rmtree|os\.remove|os\.unlink|"-D"|"rm"' <<<"$code" || false
}

@test "旗が off(off・欄の欠落・空・未知の値)なら、本来外す条件を与えても何も外さず、何も出さず・書かず・GitHub も引かず exit 0" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    for v in off "" "ON!" "yes" "true"; do
        set_flag "$v"
        run --separate-stderr "$GC"
        echo "flag=[$v] status=$status stdout=[$output]"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
        [ -d "$WPATH" ]
        [ "$(branches)" = "1" ]
    done
    # 欄が無い・settings.yaml が無い
    printf 'features:\n  work_gc: on\n' > "$BASE/camp/config/settings.yaml"
    run "$GC"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ -d "$WPATH" ]
    mv -- "$BASE/camp/config/settings.yaml" "$BASE/settings.moved"
    run "$GC"
    [ "$status" -eq 0 ]
    [ -d "$WPATH" ]
    [ ! -e "$BASE/camp/logs/worktree_gc" ]
    [ ! -e "$BASE/gh_calls" ]
    ! grep -q WORKTREE_GC_STATUS "$BASE/camp/dashboard.md" || false
}

@test "旗が on の時だけ外す: 同じ条件で off では残り、on にすると外れる" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    set_flag off
    run "$GC"
    [ -d "$WPATH" ]
    set_flag on
    run "$GC"
    [ "$status" -eq 0 ]
    [ ! -e "$WPATH" ]
}

@test "--dry-run は外さず、外す予定と理由を tsv に書く(旗が off でも走る・dashboard には触れず・prune は予定だけ)" {
    make_wt 7 add-thing
    S7="$WSHA"
    make_wt 8 other
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$S7"
    set_flag off
    run --separate-stderr "$GC" --dry-run
    echo "status=$status stdout=[$output]"
    cat "$(tsv)"
    [ "$status" -eq 0 ]
    [ -d "$BASE/root/demo-app/ctr-7" ]
    [ -d "$BASE/root/demo-app/ctr-8" ]
    [ "$(branches)" = "2" ]
    cat "$(tsv)"
    grep -q "ctr-7	#5	外す予定(dry-run)	merged and the worktree HEAD equals headRefOid" "$(tsv)"
    grep -q "ctr-8	-	残す	no pull request" "$(tsv)"
    grep -q "prune予定(dry-run)" "$(tsv)"
    ! grep -q WORKTREE_GC_STATUS "$BASE/camp/dashboard.md" || false
    # 旗 on の dry-run でも同じ
    set_flag on
    run "$GC" --dry-run
    [ -d "$BASE/root/demo-app/ctr-7" ]
    grep -q "外す予定(dry-run)" "$(tsv)"
}

@test "--dry-run で問題が見えても dashboard には印を付けず、既にある印も消さぬ" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    printf 'loose\n' > "$WPATH/loose.txt"
    run "$GC"
    [ "$status" -eq 1 ]
    cp "$BASE/camp/dashboard.md" "$BASE/dashboard.before"
    run "$GC" --dry-run
    [ "$status" -eq 1 ]
    cmp "$BASE/camp/dashboard.md" "$BASE/dashboard.before"
}

@test "全体の走りが清ければ前の失敗の印を消す・1 契約の走りは印を消さぬ" {
    make_wt 7 add-thing
    S7="$WSHA"
    make_wt 8 other
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$S7"
    printf 'loose\n' > "$BASE/root/demo-app/ctr-7/loose.txt"
    run "$GC"
    [ "$status" -eq 1 ]
    grep -q WORKTREE_GC_STATUS_START "$BASE/camp/dashboard.md"
    # 変更を片付け(追跡外の file を移す)、1 契約(8)だけの走りでは印が残る
    mv "$BASE/root/demo-app/ctr-7/loose.txt" "$BASE/loose.moved"
    run "$GC" --project demo --issue 8
    [ "$status" -eq 0 ]
    grep -q WORKTREE_GC_STATUS_START "$BASE/camp/dashboard.md"
    [ -d "$BASE/root/demo-app/ctr-7" ]
    # 全体の走りで外れ、印が消える
    run "$GC"
    [ "$status" -eq 0 ]
    [ ! -e "$BASE/root/demo-app/ctr-7" ]
    ! grep -q WORKTREE_GC_STATUS "$BASE/camp/dashboard.md" || false
    grep -q '^本文の行$' "$BASE/camp/dashboard.md"
    [ "$(grep -c '最終更新' "$BASE/camp/dashboard.md")" = "1" ]
}

@test "--project --issue は、その契約の worktree だけを外す" {
    make_wt 7 add-thing
    W7="$WPATH"; S7="$WSHA"
    make_wt 8 other
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$S7"
    pr_json ctr-8-other closed 2026-12-18T01:00:00Z "$WSHA"
    run "$GC" --project demo --issue 8
    [ "$status" -eq 0 ]
    [ ! -e "$WPATH" ]
    [ -d "$W7" ]
    [ "$(branches)" = "1" ]
    [ "$(git -C "$DEMO" for-each-ref --format='%(refname:short)' 'refs/heads/ctr-*')" = "ctr-7-add-thing" ]
}

@test "対象でない worktree(根の外・根の下でも ctr-<N> でない名・本体)は見ず、記さず、触れぬ" {
    git -C "$DEMO" worktree add -q -b ctr-8-outside "$BASE/elsewhere-ctr-8" main
    mkdir -p "$BASE/root/demo-app"
    git -C "$DEMO" worktree add -q -b ctr-9-badname "$BASE/root/demo-app/other-name" main
    git -C "$DEMO" worktree add -q -b ctr-10-wrongdir "$BASE/root/demo-app/ctr-11" main
    pr_json ctr-8-outside closed 2026-12-18T01:00:00Z "$(git -C "$DEMO" rev-parse main)"
    pr_json ctr-9-badname closed 2026-12-18T01:00:00Z "$(git -C "$DEMO" rev-parse main)"
    run "$GC"
    echo "status=$status"
    cat "$(tsv)"
    [ -d "$BASE/elsewhere-ctr-8" ]
    [ -d "$BASE/root/demo-app/other-name" ]
    [ -d "$BASE/root/demo-app/ctr-11" ]
    ! grep -q "elsewhere-ctr-8\|other-name" "$(tsv)" || false
    # ctr-11 の名の下にある枝は ctr-10-*: 名と枝の番号が違うゆえ外さず記す
    [ "$status" -eq 1 ]
    grep -q "ctr-11	-	外せず	the branch is 'ctr-10-wrongdir', not ctr-11-<name>" "$(tsv)"
    [ ! -e "$BASE/gh_calls" ]
}

@test "detached HEAD の worktree は外さず記す" {
    make_wt 7 add-thing
    git -C "$WPATH" checkout -q --detach
    run "$GC"
    [ "$status" -eq 1 ]
    [ -d "$WPATH" ]
    grep -q "the branch is '(detached)', not ctr-7-<name>" "$(tsv)"
}

@test "git worktree prune が呼ばれ、ディレクトリが消えた worktree の記録が片付く" {
    make_wt 7 add-thing
    mv "$WPATH" "$BASE/moved-away"
    [ "$(git -C "$DEMO" worktree list | wc -l)" -eq 2 ]
    run "$GC"
    echo "status=$status"
    [ "$status" -eq 0 ]
    [ "$(git -C "$DEMO" worktree list | wc -l)" -eq 1 ]
    grep -q "	prune	git worktree prune was run" "$(tsv)"
    # 消えた worktree の枝は触れぬ
    [ "$(branches)" = "1" ]
}

@test "GitHub への呼びは GET だけ(--method GET・repos/ の読みの路)で、書きの呼びは 0" {
    make_wt 7 add-thing
    make_wt 8 other
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    run "$GC"
    [ -f "$BASE/gh_calls" ]
    cat "$BASE/gh_calls"
    [ "$(wc -l < "$BASE/gh_calls")" -eq 2 ]
    ! grep -v -E '^demo api --method GET repos/example-owner/demo-app/pulls\?state=all&head=example-owner:ctr-[0-9]+-[a-z-]+&per_page=100$' "$BASE/gh_calls" || false
    ! grep -E -- 'POST|PUT|PATCH|DELETE|--field|--raw-field|-f |-X ' "$BASE/gh_calls" || false
}

@test "使い方の誤りは終了 2 で何もしない(未知の引数・--issue だけ・不正な id)" {
    make_wt 7 add-thing
    pr_json ctr-7-add-thing closed 2026-12-18T01:00:00Z "$WSHA"
    run "$GC" --apply
    [ "$status" -eq 2 ]
    run "$GC" --issue 7
    [ "$status" -eq 2 ]
    run "$GC" --project 'a b'
    [ "$status" -eq 2 ]
    run "$GC" --project demo --issue 0
    [ "$status" -eq 2 ]
    run "$GC" --project demo --issue
    [ "$status" -eq 2 ]
    [ -d "$WPATH" ]
}

@test "手順書・設計書・雛形に worktree-gc を shell の bash 経由で打てと書く字が無い(Python の script ゆえ python3 -B で直に呼ぶ)" {
    run git -C "$REPO" grep -n -E 'bash[[:space:]]+([^[:space:]]+[[:space:]]+)*scripts/factory/worktree-gc' -- instructions docs templates
    # git grep は当たり無しで終了 1。当たり 0 件を確かめる
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    run git -C "$REPO" grep -c -E 'python3 -B scripts/factory/worktree-gc' -- instructions/karo.md
    [ "$status" -eq 0 ]
}
