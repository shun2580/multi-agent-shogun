#!/usr/bin/env bats
# main_flow.bats — tests for scripts/factory/main_flow.py (what checks the main flow of a product: auto, manual, none)
#
# GitHub is a fake gh wrapper under the git-ignored .work/ directory; the registry and the evidence file are throwaway
# ones. Nothing is contacted.
#
# Run: bats tests/factory/main_flow.bats

bats_require_minimum_version 1.5.0

COMMIT=806c53ae00000000000000000000000000000001

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TOOL="$REPO/scripts/factory/main_flow.py"
    mkdir -p "$REPO/.work/main_flow"
    BASE="$(mktemp -d "$REPO/.work/main_flow/t.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }

    export SHOGUN_FACTORY_REGISTRY="$BASE/projects.yaml"
    export SHOGUN_MAIN_FLOW_EVIDENCE="$BASE/evidence.yaml"
    export MAIN_FLOW_GH="$BASE/gh"
    export FAKE_BASE="$BASE"
    cat > "$BASE/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_BASE/calls"
[ -f "$FAKE_BASE/gh.fail" ] && { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
cat "$FAKE_BASE/compare"
EOF
    chmod +x "$BASE/gh"
    compare ahead docs/other.md
    registry auto
    evidence auto
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

registry() {  # registry <value> [date] [head] — the product `app` and the repository of the environment
    cat > "$BASE/projects.yaml" <<EOF
projects:
  - id: app
    factory: true
    remote: "https://github.com/o/app.git"
    default_branch: main
    main_flow_check: "$1 ${2:-2026-12-25} ${3:-806c53ae}"
  - id: camp
    push_via_app: true
    remote: "https://github.com/o/camp.git"
EOF
}

evidence() {  # evidence <value> [extra python that changes the entry e]
    python3 - "$BASE/evidence.yaml" "$1" "$COMMIT" "${2:-}" <<'PY'
import sys, yaml
path, value, commit, change = sys.argv[1:]
e = {"value": value, "read_at": "2026-12-25", "commit": commit, "flow": "book a slot and see it",
     "watch": ["tests/flow_test.go", "README.md"]}
if value == "auto":
    e.update(tests=["TestFlow"], breaks=[{"change": "drop the save", "test": "TestFlow", "line": "flow_test.go:9: none"}])
elif value == "manual":
    e.update(procedure="README.md, 'Check by hand': the mail arrives")
else:
    e.update(reason="no test yet", watch=[])
exec(change)
yaml.safe_dump({"products": {"app": e}}, open(path, "w"), allow_unicode=True)
PY
}

compare() {  # compare <status> [changed file]...
    local status="$1" files="" name
    shift
    for name in "$@"; do files="$files${files:+,}{\"filename\":\"$name\"}"; done
    printf '{"status":"%s","files":[%s]}' "$status" "$files" > "$BASE/compare"
}

calls() { if [ -f "$BASE/calls" ]; then wc -l < "$BASE/calls" | tr -d ' '; else echo 0; fi; }

is() {  # is <exit status> <the whole line, or its beginning when it ends with *>
    run "$TOOL" app
    echo "status=$status output=[$output]"
    [ "$status" -eq "$1" ]
    # shellcheck disable=SC2053
    [[ "$output" == $2 ]]
    [ "${#lines[@]}" -eq 1 ]
}

@test "the three values: auto reads GitHub once, manual and none read nothing" {
    is 0 "auto"
    [ "$(calls)" = "1" ]
    grep -qx "app api --method GET repos/o/app/compare/$COMMIT...main?per_page=1" "$BASE/calls"

    registry manual
    evidence manual
    is 0 "manual"
    registry none
    evidence none
    is 0 "none"
    [ "$(calls)" = "1" ]
}

@test "missing: no line in the registry, no entry in the evidence file" {
    sed -i '/main_flow_check/d' "$BASE/projects.yaml"
    is 1 "missing no main_flow_check line*"
    registry auto
    printf 'products: {}\n' > "$BASE/evidence.yaml"
    is 1 "missing no entry*"
}

@test "unreadable: the registry and the evidence file differ" {
    registry manual
    is 1 "unreadable value differs*"
    registry auto 2026-12-24
    is 1 "unreadable read_at differs*"
    registry auto 2026-12-25 0123abcd
    is 1 "unreadable commit differs*"
    [ "$(calls)" = "0" ]
}

@test "unreadable: a broken line of the registry" {
    for line in '"auto 2026-12-25"' '"yes 2026-12-25 806c53ae"' '"auto 2026-13-40 806c53ae"' '[auto]' '"auto 2026-12-25 806C53AE"'; do
        sed -i "s/^    main_flow_check: .*/    main_flow_check: $line/" "$BASE/projects.yaml"
        is 1 "unreadable main_flow_check of the registry*"
    done
}

@test "unreadable: a broken entry of the evidence file" {
    for change in 'e["commit"] = e["commit"][:8]' 'e["flow"] = " "' 'e["watch"] = []' 'e["watch"] = ["/etc/x"]' \
        'e["watch"] = ["a/../b"]' 'e["watch"] = "README.md"' 'e["watch"] = ["tests/"]' 'e["tests"] = []'; do
        evidence auto "$change"
        is 1 "unreadable *"
    done
    registry manual
    evidence manual 'del e["procedure"]'
    is 1 "unreadable manual needs procedure"
    registry none
    evidence none 'e["reason"] = ""'
    is 1 "unreadable none needs reason"
    printf ': [\n' > "$BASE/evidence.yaml"
    is 1 "unreadable evidence.yaml cannot be read*"
    printf 'products:\n  app: auto\n' > "$BASE/evidence.yaml"
    is 1 "unreadable *not a mapping"
    printf 'other: 1\n' > "$BASE/evidence.yaml"
    is 1 "unreadable *no 'products' mapping"
}

@test "an auto without breaks is no auto" {
    for change in 'del e["breaks"]' 'e["breaks"] = []' 'e["breaks"] = [{"change": "x", "test": "TestFlow"}]'; do
        evidence auto "$change"
        is 1 "unreadable auto needs breaks*"
    done
}

@test "a manual record may give the procedure in parts" {
    registry manual
    evidence manual 'e["procedure"] = {"file": "README.md", "section": "Check", "expect": "a mail"}'
    is 0 "manual"
}

@test "stale: an auto whose watched file changed counts as manual" {
    compare ahead docs/other.md tests/flow_test.go
    is 0 "manual (recorded auto; changed: tests/flow_test.go since 806c53ae)"

    printf '{"status":"ahead","files":[{"filename":"tests/new.go","previous_filename":"tests/flow_test.go"}]}' > "$BASE/compare"
    is 0 "manual (recorded auto; changed: tests/flow_test.go since*"

    evidence auto 'e["watch"] = ["tests"]'
    compare ahead tests/deep/x_test.go
    is 0 "manual (recorded auto; changed: tests since*"

    compare diverged
    is 0 "manual (recorded auto; the recorded commit is not in main since*"
}

@test "stale: an identical branch keeps auto; --recorded reads no GitHub" {
    compare identical
    is 0 "auto"
    rm -f "$BASE/calls"
    compare ahead tests/flow_test.go
    run "$TOOL" --recorded app
    [ "$status" -eq 0 ]
    [ "$output" = "auto" ]
    [ "$(calls)" = "0" ]
}

@test "stale cannot be told: a failed read, an unknown answer and a list that is cut are unreadable, never auto" {
    touch "$BASE/gh.fail"
    is 1 "unreadable the comparison*cannot be read*"
    rm -f "$BASE/gh.fail"
    echo '{"message":"x"}' > "$BASE/compare"
    is 1 "unreadable the answer of the comparison*"
    python3 -c 'import json,sys; json.dump({"status":"ahead","files":[{"filename":"f%d"%i} for i in range(300)]}, open(sys.argv[1],"w"))' "$BASE/compare"
    is 1 "unreadable too many files*"
}

@test "an id that is not in the registry, and wrong usage" {
    run "$TOOL" nobody
    [ "$status" -eq 1 ]
    [ "$output" = "unreadable the project is not listed in the registry" ]
    run "$TOOL"
    [ "$status" -eq 2 ]
    run "$TOOL" app app
    [ "$status" -eq 2 ]
}

@test "the evidence file of this repository has a usable form" {
    run python3 - "$REPO" <<'PY'
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1] + "/scripts/factory")
import main_flow
products = main_flow.read_evidence(sys.argv[1] + "/config/main_flow_evidence.yaml")
for pid, proof in products.items():
    line = "%s %s %s" % (proof["value"], main_flow._day(proof["read_at"]), proof["commit"][:8])
    main_flow.record({main_flow.FIELD: line}, products, pid)
print("ok %d" % len(products))
PY
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == "ok "* ]]
}
