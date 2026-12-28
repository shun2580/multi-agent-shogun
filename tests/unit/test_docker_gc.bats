#!/usr/bin/env bats
# scripts/docker_gc.py の試験。docker・GitHub・知らせは全部作り物。本物の docker には 1 度も届かない。
#
# 作り物の根($R)に本陣と製品の小さい repo と queue を作り、偽の docker($BIN/docker。状態は $F/state.json)と
# 偽の git(ls-remote と fetch だけ横取り)を使う。一時の物は BATS_TEST_TMPDIR の中だけ。

REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
SCRIPT="${DOCKER_GC_UNDER_TEST:-$REPO/scripts/docker_gc.py}"

setup() {
    R="$BATS_TEST_TMPDIR/root"
    F="$BATS_TEST_TMPDIR/fake"
    BIN="$BATS_TEST_TMPDIR/bin"
    P="$BATS_TEST_TMPDIR/product"
    mkdir -p "$R/config" "$R/scripts" "$R/templates" "$R/queue/tasks" "$R/queue/reports" "$F" "$BIN"
    export FAKE="$F"
    : > "$F/calls"; : > "$F/ntfy"; : > "$F/karo"
    echo '{"containers":{},"volumes":{},"networks":{},"images":{},"cache":0,"refuse":[]}' > "$F/state.json"

    git_init "$R"
    printf 'FROM honjin-base:1\n' > "$R/templates/Dockerfile"
    git -C "$R" add templates
    git -C "$R" commit -qm init
    git_init "$P"
    printf 'name: prod-dev\nservices:\n  db:\n    image: db:8.4\n' > "$P/compose.yaml"
    git -C "$P" add compose.yaml
    git -C "$P" commit -qm init
    git -C "$P" rev-parse HEAD > "$F/remote_sha"

    cat > "$R/config/projects.yaml" <<EOF
projects:
  - id: prod
    path: $P
    factory: true
    default_branch: main
    remote: "https://github.com/example/prod.git"
EOF
    printf 'keep:\n  - name: "handmade:1"\n    why: "cannot be rebuilt"\n' > "$R/config/docker_gc.yaml"
    set_flag on
    printf '# board\n最終更新: x\n\nbody\n' > "$R/dashboard.md"
    fake_bins
    export DOCKER_GC_ROOT="$R" DOCKER_GC_DOCKER="$BIN/docker" DOCKER_GC_NTFY="$BIN/ntfy" DOCKER_GC_KARO="$BIN/karo"
    export PATH="$BIN:$PATH"
    unset DOCKER_GC_CONFIG DOCKER_GC_LOG_DIR SHOGUN_FACTORY_REGISTRY

    # ashigaru1 の cmd_900 は点検に合格。ashigaru2 の cmd_900 は判じがまだ。
    passed ashigaru1 900 subtask_900a
    report ashigaru2 900 subtask_900b
}

git_init() {
    mkdir -p "$1"
    git -C "$1" init -q -b main
    git -C "$1" config user.email t@example.invalid
    git -C "$1" config user.name t
}

set_flag() { printf 'features:\n  docker_gc: %s  # c\n' "$1" > "$R/config/settings.yaml"; }
report() { printf 'worker_id: %s\nparent_cmd: cmd_%s\ntask_id: %s\nstatus: done\n' "$1" "$2" "$3" > "$R/queue/reports/$1_report_$3.yaml"; }
passed() {
    report "$1" "$2" "$3"
    printf 'worker_id: gunshi\nparent_cmd: cmd_%s\ntask_id: qc_%s\nashigaru_worker_id: %s\nashigaru_task_id: %s\nqa_decision: pass\n' \
        "$2" "$3" "$1" "$3" > "$R/queue/reports/gunshi_report_qc_$3.yaml"
}
task() { printf 'task:\n  task_id: %s\n  parent_cmd: cmd_%s\n  status: %s\n' "$3" "$2" "$4" > "$R/queue/tasks/$1.yaml"; }
# 初めの 3 回の門を済んだ形にする
past_gate() { mkdir -p "$R/logs/docker_gc"; printf 'a\tx\t1\nb\ty\t1\nc\tz\t1\n' > "$R/logs/docker_gc/deletions.tsv"; }

fake_bins() {
    cat > "$BIN/docker" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
d = os.environ["FAKE"]
a = sys.argv[1:]
open(d + "/calls", "a").write(" ".join(a) + "\n")
if os.path.exists(d + "/down"):
    sys.exit(1)
s = json.load(open(d + "/state.json"))
def save():
    json.dump(s, open(d + "/state.json", "w"))
C, V, N, I = s["containers"], s["volumes"], s["networks"], s["images"]
J = lambda x: json.dumps(x)
def find_image(ref):
    for i, m in I.items():
        if ref == i or ref in m["tags"] + m["digs"]:
            return i
    return None
def fail():
    sys.stderr.write("Error: conflict\n")
    sys.exit(1)
if a[:1] == ["version"]:
    print("1.0")
elif a == ["ps", "-q"]:
    for i, c in C.items():
        if c["status"] in ("running", "paused", "restarting"):
            print(i)
elif a[:2] == ["ps", "-a"]:
    flt = a[a.index("--filter") + 1] if "--filter" in a else None
    for i, c in C.items():
        if flt:
            k, v = flt.split("=", 1)
            if k == "volume" and v not in c["volumes"]:
                continue
            if k == "network" and v not in [N[n]["id"] for n in c["networks"] if n in N]:
                continue
            if k == "ancestor" and v != c["image"]:
                continue
        print(i + "\t1kB" if "-s" in a else i)
elif a[0] == "inspect":
    form = a[4]
    for i in a[5:]:
        if i not in C:
            fail()
        c = C[i]
        if form.startswith("{{.Id}} "):
            print(i, c["status"], c["finished"])
        else:
            assert "Env" not in form
            print("\t".join([i, "/" + c["name"], c["image"], c["image_ref"], c["status"], c["finished"],
                             "2026-01-01T00:00:00Z", J(c["labels"]), " ".join(c["volumes"]), " ".join(c["networks"])]))
elif a[:2] == ["volume", "ls"]:
    print("\n".join(V))
elif a[:2] == ["volume", "inspect"]:
    for n in a[4:]:
        if n not in V:
            fail()
        print(V[n]["created"] if a[3] == "{{.CreatedAt}}" else "\t".join([n, V[n]["created"], J(V[n]["labels"])]))
elif a[:2] == ["network", "ls"]:
    print("\n".join(v["id"] for v in N.values()))
elif a[:2] == ["network", "inspect"]:
    for x in a[4:]:
        hit = [n for n, v in N.items() if x in (n, v["id"])]
        if not hit:
            fail()
        v = N[hit[0]]
        print(v["id"] if a[3] == "{{.Id}}" else "\t".join([v["id"], hit[0], "2026-01-01T00:00:00Z", J(v["labels"])]))
elif a[:2] == ["image", "ls"]:
    print("\n".join(I))
elif a[:2] == ["image", "inspect"] and a[3] == "{{.Id}}":
    i = find_image(a[4])
    if not i:
        fail()
    print(i)
elif a[:2] == ["image", "inspect"]:
    for i in a[4:]:
        m = I[i]
        print("\t".join([i, J(m["tags"]), J(m["digs"]), m["made"], m["made"], "100",
                         J(m["labels"]) if m["labels"] else ""]))
elif a[:2] == ["system", "df"]:
    if "-v" in a:
        print(J({"Volumes": [{"Name": n, "Size": "1MB"} for n in V]}))
    else:
        print("Images\t1\t1GB\nBuild Cache\t%d\t%s" % (s["cache"], "9GB" if s["cache"] else "0B"))
elif a[:2] == ["builder", "prune"]:
    print("Total:\t3GB")
elif (len(a) == 3 and a[1] == "rm" and a[0] in ("container", "volume", "network")) or a[:3] == ["image", "rm", "--no-prune"]:
    kind, ref = a[0], a[-1]
    if ref in s["refuse"]:
        fail()
    if kind == "container":
        hit = [i for i, c in C.items() if ref in (i, c["name"])]
        if not hit or C[hit[0]]["status"] in ("running", "paused", "restarting"):
            fail()
        del C[hit[0]]
    elif kind == "volume":
        if ref not in V or any(ref in c["volumes"] for c in C.values()):
            fail()
        del V[ref]
    elif kind == "network":
        if ref not in N or any(ref in c["networks"] for c in C.values()):
            fail()
        del N[ref]
    else:
        i = find_image(ref)
        if not i:
            fail()
        rest = [t for t in I[i]["tags"] if t != ref]
        if ref in I[i]["tags"] and rest:
            I[i]["tags"] = rest
        elif any(c["image"] == i for c in C.values()):
            fail()
        else:
            del I[i]
    save()
else:
    sys.exit(9)
EOF
    cat > "$BIN/git" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in
        ls-remote)
            echo "ls-remote protocol=${GIT_ALLOW_PROTOCOL:-} global=${GIT_CONFIG_GLOBAL:-}" >> "$FAKE/gitcalls"
            [ -f "$FAKE/remote_down" ] && exit 128
            printf '%s\trefs/heads/main\n' "$(cat "$FAKE/remote_sha")"
            exit 0 ;;
        fetch)
            echo "fetch $*" >> "$FAKE/gitcalls"
            exit 1 ;;
    esac
done
exec /usr/bin/git "$@"
EOF
    cat > "$BIN/ntfy" <<'EOF'
#!/usr/bin/env bash
echo "$1" >> "$FAKE/ntfy"
EOF
    cat > "$BIN/karo" <<'EOF'
#!/usr/bin/env bash
echo "$1" >> "$FAKE/karo"
EOF
    chmod +x "$BIN"/*
}

# add <python の 1 文。s が状態>
add() { python3 -c 'import json,sys; p=sys.argv[1]; s=json.load(open(p)); exec(sys.argv[2]); json.dump(s,open(p,"w"))' "$F/state.json" "$1"; }
# cont <名> <label の JSON> [status] [volume(空白区切り)] [network] [image の 1 字]
cont() {
    add "s['containers']['$(printf '%064d' "$(( $(wc -c < "$F/state.json") ))")']={'name':'$1','labels':$2,'status':'${3:-exited}','finished':'2026-01-01T00:00:00Z','volumes':'${4:-}'.split(),'networks':'${5:-}'.split(),'image':'sha256:'+'${6:-0}'*64,'image_ref':'x'}"
}
vol() { add "s['volumes']['$1']={'labels':$2,'created':'2026-01-01T00:00:00Z'}"; }
net() { add "s['networks']['$1']={'labels':$2,'id':format(len(s['networks'])+1,'064x')}"; }
img() { add "s['images']['sha256:'+'$1'*64]={'tags':'$2'.split(),'digs':[],'labels':$3,'made':'2026-01-01T00:00:00Z'}"; }
proj() { printf "{'com.docker.compose.project':'%s'}" "$1"; }
shogun() { printf "{'shogun.task':'%s','shogun.cmd':'cmd_%s'}" "$1" "$2"; }

removed() { grep -E '^(container|volume|network|image) rm |^builder prune' "$F/calls" | awk '{print $1" "$NF}' | tr '\n' ',' ; }
nothing_removed() { ! grep -qE '^(container|volume|network|image) rm |^builder prune' "$F/calls"; }
record() { cat "$R"/logs/docker_gc/2*.tsv; }
last_list() { ls -t "$R"/logs/docker_gc/2*.tsv | head -1; }
status_line() { tail -1 "$R/logs/docker_gc/runs.tsv"; }
# 試験の途中の行に「! grep」を書くと赤にならないので、関数を通す。
none() { ! grep -q "$@"; }
# 残っている物の名
left() { python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(" ".join(sorted([c["name"] for c in s["containers"].values()]+list(s["volumes"])+list(s["networks"])+[m["tags"][0] if m["tags"] else i[7:15] for i,m in s["images"].items()])))' "$F/state.json"; }

# 合格の記し(軍師が一覧を読んだ形)
approve() {
    local list="${1:-$(last_list)}"
    printf 'list: %s\nsha256: %s\nqa_decision: pass\nchecked_by: gunshi\n' \
        "${list#"$R"/}" "$(sha256sum "$list" | cut -d' ' -f1)" > "$R/queue/reports/docker_gc_pass_${2:-a}.yaml"
}

# 合格した作業の印の物を一そろい
marked_set() {
    img 1 "cmd900_ashigaru1-api:latest" "$(proj cmd900_ashigaru1)"
    vol cmd900_ashigaru1_data "$(proj cmd900_ashigaru1)"
    net cmd900_ashigaru1_default "$(proj cmd900_ashigaru1)"
    cont c-api "$(proj cmd900_ashigaru1)" exited cmd900_ashigaru1_data cmd900_ashigaru1_default 1
}

@test "消す: 合格した作業の印の物を名指しで消す(コンテナ→volume→network→イメージ)。-f もまとめ消しも無い" {
    marked_set
    past_gate
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(removed)" = "container c-api,volume cmd900_ashigaru1_data,network cmd900_ashigaru1_default,image cmd900_ashigaru1-api:latest," ]
    [ -z "$(left)" ]
    none -E '^(container|volume|network) rm -|^image rm ([^-]|-[^-]|--[^n])|^image rm --no-prune -|--force|(system|volume|container|image|network) prune' "$F/calls"
    record | grep -q "消した"
    [ ! -e "$R/logs/docker_gc/runs.tsv" ]
}

@test "残す: 点検の通っていない作業・作業中の席・記録の無い作業の印の物" {
    vol cmd900_ashigaru2_data "$(proj cmd900_ashigaru2)"
    vol cmd901_ashigaru3_data "$(proj cmd901_ashigaru3)"
    vol cmd900_ashigaru1_data "$(proj cmd900_ashigaru1)"
    task ashigaru1 900 subtask_900c assigned
    past_gate
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    nothing_removed
    record | grep -q "点検に合格していない task が在る"
    record | grep -q "点検に合格した記録が無い"
    record | grep -q "作業中の task が在る"
}

@test "残す: 印の無い物は 1 つも消さず、名・大きさ・使う物・見立てを一覧に書く" {
    vol prod-dev_mysql "$(proj prod-dev)"
    vol cmd533a6_data "$(proj cmd533a6)"
    vol loose "{}"
    net prod-dev_default "$(proj prod-dev)"
    img 2 "old:1" "{}"
    img 3 "db:8.4" "{}"
    cont t1 "$(proj cmd533a6)"
    cont p1 "$(proj prod-dev)"
    past_gate
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    nothing_removed
    local r; r="$(record)"
    grep -P '\tvolume\tprod-dev_mysql\t.*\t残す\t印なし・製品のデータ' <<<"$r"
    grep -P '\tvolume\tcmd533a6_data\t.*\t消してよさそう\t' <<<"$r"
    grep -P '\tvolume\tloose\t.*\t判じられない\t' <<<"$r"
    grep -P '\timage\told:1\t.*\t100\t.*\t消してよさそう\t' <<<"$r"
    grep -P '\timage\tdb:8.4\t.*\t残す\t印なし・追跡 file に名が出る' <<<"$r"
    grep -P '\tcontainer\tt1\t.*\t消してよさそう\t' <<<"$r"
    grep -P '\tcontainer\tp1\t.*\t残す\t印なし・製品の compose の組' <<<"$r"
}

@test "残す: ほかの作業のコンテナが使う volume・network・イメージ(コンテナが止まっていても)" {
    img 1 "cmd900_ashigaru1-api:latest" "$(proj cmd900_ashigaru1)"
    vol cmd900_ashigaru1_data "$(proj cmd900_ashigaru1)"
    net cmd900_ashigaru1_default "$(proj cmd900_ashigaru1)"
    cont other "$(proj cmd900_ashigaru2)" exited cmd900_ashigaru1_data cmd900_ashigaru1_default 1
    past_gate
    run python3 "$SCRIPT"
    nothing_removed
    record | grep -q "ほかの物が使う: other"
}

@test "残す: 名を固定した volume と network・追跡 file に出る札・残す印・shogun の label と食い違う compose の印" {
    vol shared-data "$(proj cmd900_ashigaru1)"
    net shared-net "$(proj cmd900_ashigaru1)"
    img 2 "db:8.4" "$(proj cmd900_ashigaru1)"
    img 3 "handmade:1" "$(proj cmd900_ashigaru1)"
    cont keepme "{'com.docker.compose.project':'prod-dev','shogun.task':'subtask_900a','shogun.cmd':'cmd_900'}"
    past_gate
    run python3 "$SCRIPT"
    nothing_removed
    record | grep -q "名を固定した物"
    record | grep -q "追跡 file に名が出る(ほかの作業も使う名)"
    record | grep -q "残す印: cannot be rebuilt"
}

@test "label の印: shogun.task の席が決まれば消す。決まらない task_id は印なし" {
    cont mine "$(shogun subtask_900a 900)"
    cont unknown "$(shogun subtask_none 900)"
    cont half "{'shogun.task':'subtask_900a'}"
    past_gate
    run python3 "$SCRIPT"
    [ "$(removed)" = "container mine," ]
}

@test "名無しの volume: 消すコンテナだけが使えば印を引き継ぐ。使うコンテナが無ければ残す" {
    local a b; a=$(printf 'a%.0s' {1..64}); b=$(printf 'b%.0s' {1..64})
    vol "$a" "{'com.docker.volume.anonymous':''}"
    vol "$b" "{'com.docker.volume.anonymous':''}"
    cont c1 "$(proj cmd900_ashigaru1)" exited "$a"
    past_gate
    run python3 "$SCRIPT"
    [ "$(removed)" = "container c1,volume $a," ]
}

@test "軍師の物: 相手の作業が終わり判定の報告が出ていれば消す。判定の無い報告が在れば残す" {
    vol cmd900_gunshi_data "$(proj cmd900_gunshi)"
    past_gate
    run python3 "$SCRIPT"
    nothing_removed
    record | grep -q "判定の出ていない報告が在る"
    passed ashigaru2 900 subtask_900b
    run python3 "$SCRIPT"
    [ "$(removed)" = "volume cmd900_gunshi_data," ]
}

@test "何も消さない: 動いているコンテナが在る(記録に できない)" {
    marked_set
    cont busy "{}" running
    past_gate
    run python3 "$SCRIPT" --daily
    [ "$status" -eq 0 ]
    nothing_removed
    status_line | grep -P '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\tng\trunning\t動いているコンテナが 1 個在る$'
}

@test "何も消さない: 消している途中で動くコンテナが現れたら止める" {
    marked_set
    past_gate
    cat > "$BIN/docker2" <<'EOF'
#!/usr/bin/env bash
"$(dirname "$0")/docker" "$@"; rc=$?
if [ "$1 $2" = "container rm" ]; then
    python3 -c 'import json,os; p=os.environ["FAKE"]+"/state.json"; s=json.load(open(p)); s["containers"]["f"*64]={"name":"n","labels":{},"status":"running","finished":"x","volumes":[],"networks":[],"image":"sha256:"+"0"*64,"image_ref":"x"}; json.dump(s,open(p,"w"))'
fi
exit $rc
EOF
    chmod +x "$BIN/docker2"
    DOCKER_GC_DOCKER="$BIN/docker2" run python3 "$SCRIPT" --daily
    [ "$(removed)" = "container c-api," ]
    status_line | grep -P '\tng\trunning\t'
}

@test "消す直前の見直し: 読んだ後に使うコンテナが現れた volume は残す" {
    vol cmd900_ashigaru1_data "$(proj cmd900_ashigaru1)"
    past_gate
    cat > "$BIN/docker2" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2" = "volume inspect" ] && [ "$4" = "{{.CreatedAt}}" ]; then
    python3 -c 'import json,os; p=os.environ["FAKE"]+"/state.json"; s=json.load(open(p)); s["containers"]["e"*64]={"name":"late","labels":{},"status":"exited","finished":"x","volumes":["cmd900_ashigaru1_data"],"networks":[],"image":"sha256:"+"0"*64,"image_ref":"x"}; json.dump(s,open(p,"w"))'
fi
exec "$(dirname "$0")/docker" "$@"
EOF
    chmod +x "$BIN/docker2"
    DOCKER_GC_DOCKER="$BIN/docker2" run python3 "$SCRIPT"
    nothing_removed
    record | grep -q "消す直前の見直し: 使うコンテナが在る"
}

@test "消す直前の見直し: 名が別のイメージを指したら消さない" {
    img 1 "cmd900_ashigaru1-api:latest" "$(proj cmd900_ashigaru1)"
    past_gate
    cat > "$BIN/docker2" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2 $4" = "image inspect {{.Id}}" ]; then echo sha256:other; exit 0; fi
exec "$(dirname "$0")/docker" "$@"
EOF
    chmod +x "$BIN/docker2"
    DOCKER_GC_DOCKER="$BIN/docker2" run python3 "$SCRIPT"
    nothing_removed
    record | grep -q "名の指す物が読んだ時と違う"
}

@test "消す直前の見直し: 読んだ後に作業が割り当てられたら消さない" {
    vol cmd900_ashigaru1_data "$(proj cmd900_ashigaru1)"
    past_gate
    cat > "$BIN/docker2" <<'EOF'
#!/usr/bin/env bash
# 2 回目の ps -q(消す直前の動きの見)で、同じ作業の task が割り当てられる
if [ "$*" = "ps -q" ]; then
    echo x >> "$FAKE/psq"
    if [ "$(wc -l < "$FAKE/psq")" -eq 2 ]; then
        printf 'task:\n  task_id: subtask_900z\n  parent_cmd: cmd_900\n  status: assigned\n' > "$DOCKER_GC_ROOT/queue/tasks/ashigaru1.yaml"
    fi
fi
exec "$(dirname "$0")/docker" "$@"
EOF
    chmod +x "$BIN/docker2"
    DOCKER_GC_DOCKER="$BIN/docker2" run python3 "$SCRIPT"
    nothing_removed
    record | grep -q "消す直前の見直し: 作業中の task が在る"
}

@test "何も消さない: docker が答えない(ntfy は出さず、記録に できない)" {
    marked_set
    past_gate
    : > "$F/down"
    run python3 "$SCRIPT" --daily
    [ "$status" -eq 1 ]
    nothing_removed
    [ ! -s "$F/ntfy" ]
    status_line | grep -P '\tng\tdocker\t'
}

@test "何も消さない: docker の呼びが 1 つでも失敗する" {
    marked_set
    past_gate
    cat > "$BIN/docker2" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == $BREAK* ]]; then exit 1; fi
exec "$(dirname "$0")/docker" "$@"
EOF
    chmod +x "$BIN/docker2"
    for BREAK in "ps -q" "ps -a -q" "ps -a -s" "inspect --type" "volume ls" "volume inspect" "network ls" \
        "network inspect" "image ls" "image inspect" "system df --format"; do
        : > "$F/calls"
        BREAK="$BREAK" DOCKER_GC_DOCKER="$BIN/docker2" run python3 "$SCRIPT"
        [ "$status" -eq 1 ]
        nothing_removed
    done
}

@test "何も消さない: repo・GitHub・登録簿・残す印の一覧・task が読めない。殿へは送らず板に 1 行" {
    marked_set
    past_gate
    : > "$F/remote_down"
    run python3 "$SCRIPT" --daily; [ "$status" -eq 1 ]
    status_line | grep -P '\tng\trepo\t'
    run python3 "$SCRIPT"; [ "$status" -eq 1 ]
    [ ! -s "$F/ntfy" ]
    [ "$(grep -c '^> 🚨 Docker の片づけ' "$R/dashboard.md")" -eq 1 ]
    mv "$F/remote_down" "$F/remote_down.off"
    printf '%040d\n' 0 | tr 0 a > "$F/remote_sha"
    run python3 "$SCRIPT"; [ "$status" -eq 1 ]
    [[ "$output" == *"手元が古い"* ]]
    git -C "$P" rev-parse HEAD > "$F/remote_sha"
    cp "$R/config/projects.yaml" "$F/reg"
    sed -i "s|path: $P|path: $BATS_TEST_TMPDIR/gone|" "$R/config/projects.yaml"
    run python3 "$SCRIPT"; [ "$status" -eq 1 ]
    echo 'projects: []' > "$R/config/projects.yaml"
    run python3 "$SCRIPT"; [ "$status" -eq 1 ]
    cp "$F/reg" "$R/config/projects.yaml"
    for body in "keep: {}" "keeps: []" "keep:
  - name: x" "[unclosed"; do
        printf '%s\n' "$body" > "$R/config/docker_gc.yaml"
        run python3 "$SCRIPT"; [ "$status" -eq 1 ]
    done
    DOCKER_GC_CONFIG="$R/nothing.yaml" run python3 "$SCRIPT" --daily; [ "$status" -eq 1 ]
    status_line | grep -P '\tng\tother\t設定の file が無い'
    printf 'keep: []\n' > "$R/config/docker_gc.yaml"
    mkdir "$R/queue/tasks/ashigaru1.yaml"
    run python3 "$SCRIPT"; [ "$status" -eq 1 ]
    nothing_removed
}

@test "何も消さない: 別の回が走っている" {
    marked_set
    past_gate
    exec 7>"$R/logs/docker_gc/lock"
    flock -n 7
    run python3 "$SCRIPT"
    exec 7>&-
    [ "$status" -eq 3 ]
    nothing_removed
}

@test "旗: off・欄なし・未知の値 は docker を呼ばず何も書かない。list は一覧だけ" {
    marked_set
    past_gate
    for v in off ON yes '""' dry-run; do
        set_flag "$v"
        run python3 "$SCRIPT"
        [ "$status" -eq 0 ]
    done
    printf 'features:\n  x: on\nother:\n  docker_gc: on\n' > "$R/config/settings.yaml"
    run python3 "$SCRIPT"
    [ ! -s "$F/calls" ]
    set_flag list
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    nothing_removed
    [ "$(record | grep -c '^消す予定')" -eq 4 ]
    [ ! -e "$R/logs/docker_gc/runs.tsv" ]
    run python3 "$SCRIPT" --daily
    status_line | grep -P '\tok\t-\t一覧を書いた$'
}

@test "手の --dry-run: 旗が off でも読むだけ。GitHub・板・知らせ・状態の記録に触れない" {
    marked_set
    past_gate
    set_flag off
    cp "$R/dashboard.md" "$F/board"
    run python3 "$SCRIPT" --dry-run
    [ "$status" -eq 0 ]
    nothing_removed
    record | grep -q '^消す予定'
    [ ! -e "$F/gitcalls" ]
    [ ! -e "$R/logs/docker_gc/runs.tsv" ]
    cmp "$F/board" "$R/dashboard.md"
    : > "$F/down"
    run python3 "$SCRIPT" --dry-run
    [ "$status" -eq 1 ]
    [ ! -s "$F/ntfy" ]
    [ ! -s "$F/karo" ]
}

@test "拾いの記録: --daily だけが 4 列を 1 行足す。旗 off の日は書かない。前の走りは待ち、待てなければ ng" {
    set_flag off
    run python3 "$SCRIPT" --daily
    [ "$status" -eq 0 ]
    [ ! -e "$R/logs" ]
    set_flag on
    past_gate
    run python3 "$SCRIPT" --daily
    run python3 "$SCRIPT"
    [ "$(wc -l < "$R/logs/docker_gc/runs.tsv")" -eq 1 ]
    status_line | awk -F'\t' 'NF != 4 || $2 != "ok" || $3 != "-" { exit 1 }'
    exec 7>"$R/logs/docker_gc/lock"
    flock -n 7
    DOCKER_GC_LOCK_WAIT=1 run python3 "$SCRIPT" --daily
    exec 7>&-
    [ "$status" -eq 3 ]
    status_line | grep -P '\tng\tother\t別の回'
    ( flock 8; sleep 2 ) 8>"$R/logs/docker_gc/lock" &
    sleep 0.5
    DOCKER_GC_LOCK_WAIT=20 run python3 "$SCRIPT" --daily
    wait
    [ "$status" -eq 0 ]
    status_line | grep -P '\tok\t-\t'
}

@test "呼ぶ所: 実行の権が無ければ schedule-daily が記録に ng を日に 1 行残す。旗 off と file 無しは書かない" {
    printf '#!/usr/bin/env bash\necho run >> "%s/sd_calls"\n' "$F" > "$BIN/dgc"
    local sd="$BATS_TEST_TMPDIR/sdroot"
    mkdir -p "$sd/scripts/factory" "$sd/config"
    cp "$REPO/scripts/factory/schedule-daily" "$sd/scripts/factory/"
    export SCHEDULE_DAILY_STATE="$BATS_TEST_TMPDIR/sd" SCHEDULE_DAILY_DOCKER_GC="$BIN/dgc" \
        SCHEDULE_DAILY_TIMES=/bin/false SCHEDULE_DAILY_NTFY="$BIN/ntfy" DOCKER_GC_LOG_DIR="$sd/logs/docker_gc"
    printf 'features:\n  docker_gc: off   # off\n' > "$sd/config/settings.yaml"
    SCHEDULE_DAILY_NOW="2026-01-01 08:00" bash "$sd/scripts/factory/schedule-daily" --tick
    [ ! -e "$sd/logs/docker_gc" ]
    printf 'features:\n  docker_gc: list\n' > "$sd/config/settings.yaml"
    SCHEDULE_DAILY_NOW="2026-01-01 09:00" bash "$sd/scripts/factory/schedule-daily" --tick
    SCHEDULE_DAILY_NOW="2026-01-01 10:00" bash "$sd/scripts/factory/schedule-daily" --tick
    [ "$(wc -l < "$sd/logs/docker_gc/runs.tsv")" -eq 1 ]
    grep -P '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\tng\tother\t実行の権が無い\(dgc\)$' "$sd/logs/docker_gc/runs.tsv"
    [ ! -e "$F/sd_calls" ]
    SCHEDULE_DAILY_DOCKER_GC="$BIN/nothing" SCHEDULE_DAILY_NOW="2026-01-02 09:00" bash "$sd/scripts/factory/schedule-daily" --tick
    [ "$(wc -l < "$sd/logs/docker_gc/runs.tsv")" -eq 1 ]
}

@test "GitHub: list は読まない(網が切れても一覧は出る)。on は消す予定のイメージが在る時だけ読む" {
    marked_set
    past_gate
    : > "$F/remote_down"
    set_flag list
    run python3 "$SCRIPT" --daily; [ "$status" -eq 0 ]
    status_line | grep -P '\tok\t-\t'
    [ ! -e "$F/gitcalls" ]
    set_flag on
    run python3 "$SCRIPT" --daily; [ "$status" -eq 1 ]
    status_line | grep -P '\tng\trepo\t'
    nothing_removed
}

@test "GitHub: on でも消す予定のイメージが無ければ読まない" {
    cont c-only "{'com.docker.compose.project':'cmd900_ashigaru1','shogun.task':'subtask_900a','shogun.cmd':'cmd_900'}"
    passed
    past_gate
    : > "$F/remote_down"
    run python3 "$SCRIPT" --daily; [ "$status" -eq 0 ]
    [ ! -e "$F/gitcalls" ]
    [ "$(removed)" = "container c-only," ]
}

@test "使い方の誤りは 2" {
    run python3 "$SCRIPT" --apply
    [ "$status" -eq 2 ]
}

@test "門: 記しが無ければ消さず、家老へ 1 度だけ頼む。軍師の記しの在る一覧の行だけ消し、記しは 1 回だけ" {
    marked_set
    run python3 "$SCRIPT"
    run python3 "$SCRIPT"
    nothing_removed
    [ "$(wc -l < "$F/karo")" -eq 1 ]
    grep -q "軍師に点検を頼め" "$F/karo"
    approve
    vol cmd900_ashigaru1_later "$(proj cmd900_ashigaru1)"
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(removed)" = "container c-api,volume cmd900_ashigaru1_data,network cmd900_ashigaru1_default,image cmd900_ashigaru1-api:latest," ]
    [ "$(left)" = "cmd900_ashigaru1_later" ]
    record | grep -q "合格の一覧に無いか、一覧の後に変わった"
    : > "$F/calls"
    run python3 "$SCRIPT"
    nothing_removed
}

@test "門: 使った記しは 2 度効かない(同じ名と刻の物が作り直されても残す)" {
    vol cmd900_ashigaru1_data "$(proj cmd900_ashigaru1)"
    run python3 "$SCRIPT"
    approve
    run python3 "$SCRIPT"
    [ "$(removed)" = "volume cmd900_ashigaru1_data," ]
    vol cmd900_ashigaru1_data "$(proj cmd900_ashigaru1)"
    : > "$F/calls"
    run python3 "$SCRIPT"
    nothing_removed
}

@test "門: 軍師でない記し・fail・sha の違う記し・一覧の置き場の外の一覧は効かない" {
    marked_set
    run python3 "$SCRIPT"
    local list; list="$(last_list)"
    approve "$list"
    sed -i 's/checked_by: gunshi/checked_by: karo/' "$R/queue/reports/docker_gc_pass_a.yaml"
    run python3 "$SCRIPT"
    approve "$list"
    sed -i 's/qa_decision: pass/qa_decision: fail/' "$R/queue/reports/docker_gc_pass_a.yaml"
    run python3 "$SCRIPT"
    approve "$list"
    echo '# x' >> "$list"
    run python3 "$SCRIPT"
    cp "$(last_list)" "$F/outside.tsv"
    printf 'list: %s\nsha256: %s\nqa_decision: pass\nchecked_by: gunshi\n' "$F/outside.tsv" \
        "$(sha256sum "$F/outside.tsv" | cut -d' ' -f1)" > "$R/queue/reports/docker_gc_pass_a.yaml"
    run python3 "$SCRIPT"
    nothing_removed
}

@test "門: 一覧の後に動いたコンテナと、札が足されたイメージは残す" {
    img 1 "cmd900_ashigaru1-api:latest" "$(proj cmd900_ashigaru1)"
    cont c1 "$(proj cmd900_ashigaru1)"
    run python3 "$SCRIPT"
    approve
    add "[c.update(finished='2026-02-02T00:00:00Z') for c in s['containers'].values()]; [m['tags'].append('extra:1') for m in s['images'].values()]"
    run python3 "$SCRIPT"
    nothing_removed
}

@test "門は初めの 3 回の消しだけ。4 回目は記し無しで消す" {
    local n
    for n in 1 2 3; do
        vol "cmd900_ashigaru1_v$n" "$(proj cmd900_ashigaru1)"
        run python3 "$SCRIPT"
        approve "$(last_list)" "$n"
        run python3 "$SCRIPT"
        [ "$status" -eq 0 ]
        sleep 1
    done
    [ -z "$(left)" ]
    vol cmd900_ashigaru1_v4 "$(proj cmd900_ashigaru1)"
    run python3 "$SCRIPT"
    [ -z "$(left)" ]
}

@test "build cache: 量が 0 なら触れない。在れば日数と上限を 1 つずつ 2 回。門も通る" {
    past_gate
    run python3 "$SCRIPT"
    nothing_removed
    add "s['cache']=5"
    rm_runs() { mv "$R/logs/docker_gc/deletions.tsv" "$F/deletions.off"; }
    rm_runs
    run python3 "$SCRIPT"
    nothing_removed
    [ "$(record | grep -c $'^消す予定\tcache\t')" -eq 2 ]
    approve
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -qx 'builder prune -f --filter until=168h' "$F/calls"
    grep -qx 'builder prune -f --max-used-space 5368709120' "$F/calls"
    [ "$(grep -c '^builder' "$F/calls")" -eq 2 ]
    none -E '^builder.* (-a|--all)( |$)' "$F/calls"
}

@test "build cache: 動いているコンテナが在れば打たない" {
    past_gate
    add "s['cache']=5"
    cont busy "{}" running
    run python3 "$SCRIPT"
    nothing_removed
}

@test "断られた名は残して次へ進み、知らせる。3 回続けば一覧を出すだけに落ちる" {
    vol cmd900_ashigaru1_stuck "$(proj cmd900_ashigaru1)"
    vol cmd900_ashigaru1_ok "$(proj cmd900_ashigaru1)"
    add "s['refuse']=['cmd900_ashigaru1_stuck']"
    past_gate
    for i in 1 2 3; do
        run python3 "$SCRIPT"
        [ "$status" -eq 1 ]
    done
    [ "$(left)" = "cmd900_ashigaru1_stuck" ]
    grep -q 'cmd900_ashigaru1_stuck' "$F/ntfy"
    [ -e "$R/logs/docker_gc/halt" ]
    : > "$F/calls"
    run python3 "$SCRIPT" --daily
    nothing_removed
    status_line | grep -P '\tng\tother\t'
}

@test "呼ぶ所: schedule-daily は日に 1 度、時刻の後に裏で呼ぶ" {
    printf '#!/usr/bin/env bash\necho "run $*" >> "%s/sd_calls"\n' "$F" > "$BIN/dgc"
    chmod +x "$BIN/dgc"
    # 仮の根へ写して走らせる: ほかの既定の道具は 1 つも在らず、本物の設定・記録・queue に届かない
    local sd="$BATS_TEST_TMPDIR/sdroot"
    mkdir -p "$sd/scripts/factory"
    cp "$REPO/scripts/factory/schedule-daily" "$sd/scripts/factory/"
    export SCHEDULE_DAILY_STATE="$BATS_TEST_TMPDIR/sd" SCHEDULE_DAILY_DOCKER_GC="$BIN/dgc" \
        SCHEDULE_DAILY_TIMES=/bin/false SCHEDULE_DAILY_NTFY="$BIN/ntfy"
    SCHEDULE_DAILY_NOW="2026-01-01 07:00" bash "$sd/scripts/factory/schedule-daily" --tick
    [ ! -e "$F/sd_calls" ]
    SCHEDULE_DAILY_NOW="2026-01-01 08:00" bash "$sd/scripts/factory/schedule-daily" --tick
    SCHEDULE_DAILY_NOW="2026-01-01 09:00" bash "$sd/scripts/factory/schedule-daily" --tick
    for i in $(seq 50); do [ -e "$F/sd_calls" ] && break; sleep 0.1; done
    sleep 0.3
    [ "$(cat "$F/sd_calls")" = "run --daily" ]
}

@test "呼ぶ所: task_gc は合格の報告の後に呼ぶ。報告が無ければ呼ばない" {
    mkdir -p "$R/scripts" "$R/.work"
    printf 'features:\n  task_gc: dry-run\n' > "$R/config/settings.yaml"
    echo "open('$F/tg_calls', 'a').write('run' + chr(10))" > "$R/scripts/docker_gc.py"
    TASK_GC_ROOT="$R" python3 -I "$REPO/scripts/task_gc.py" tick
    [ "$(wc -l < "$F/tg_calls")" -eq 1 ]
    TASK_GC_ROOT="$R" python3 -I "$REPO/scripts/task_gc.py" tick
    [ "$(wc -l < "$F/tg_calls")" -eq 1 ]
}
