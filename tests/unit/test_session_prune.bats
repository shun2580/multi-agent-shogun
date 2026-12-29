#!/usr/bin/env bats
# scripts/session_archive.py の古い元の片づけ(--prune・--restore-check)の試験。作り物の置き場だけを使う
# (本物の会話の記録と D には触れない)。一時の物は BATS_TEST_TMPDIR の中だけ。

REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
SCRIPT="${SESSION_ARCHIVE_UNDER_TEST:-$REPO/scripts/session_archive.py}"

# 会話の id の形の名(命令の行の id の照らしは 16 字以上の名だけを見る)
A=11111111-aaaa-4bbb-8ccc-000000000001
B=22222222-aaaa-4bbb-8ccc-000000000002
C=33333333-aaaa-4bbb-8ccc-000000000003

setup() {
    T="$BATS_TEST_TMPDIR"
    export SESSION_ARCHIVE_ROOT="$T/root" SESSION_ARCHIVE_SRC="$T/src" SESSION_ARCHIVE_DEST="$T/dest" \
        SESSION_ARCHIVE_NOTIFY="$T/notify" SESSION_ARCHIVE_NTFY="$T/ntfy" SESSION_ARCHIVE_SPARE="$T/spare"
    unset SESSION_ARCHIVE_SETTINGS SESSION_ARCHIVE_MOUNT SESSION_ARCHIVE_BATCH SESSION_ARCHIVE_TEST_FAULT \
        SESSION_PRUNE_MAX_SEC SESSION_PRUNE_LINE_FLOOR
    at_hour 12
    mkdir -p "$T/root/config" "$T/root/queue/reports" "$T/src/proj-a/memory" "$T/src/proj-b"
    printf '#!/usr/bin/env bash\necho "$1" >> "%s/notices"\n' "$T" > "$T/notify"
    printf '#!/usr/bin/env bash\necho "$1" >> "%s/lord"\n' "$T" > "$T/ntfy"
    chmod +x "$T/notify" "$T/ntfy"
    : > "$T/notices"
    : > "$T/lord"
    mk "proj-a/$A.jsonl" "old conversation a" 30
    mk "proj-a/$A/subagents/agent-1.jsonl" "old subagent" 30
    mk "proj-a/$A/tool-results/r.txt" "tool result" 30
    mk "proj-b/$B.jsonl" "old conversation b" 20
    mk "proj-b/$C.jsonl" "fresh conversation" 1
    mk proj-a/memory/note.md "secret-memory" 60
    mk proj-a/memory/trap.jsonl "memory jsonl" 60
    flags on on
}

# 手元の時刻を <時> にする(3〜6 時は片づけが何もしないので、打つ刻に依らないようにする)
at_hour() {
    local off=$(($1 - 10#$(date -u +%H)))
    export TZ="XXX$((-off))"
}
mk() { mkdir -p "$(dirname "$T/src/$1")"; printf '%s\n' "$2" > "$T/src/$1"; touch -d "$3 days ago" "$T/src/$1"; }
flags() { printf 'features:\n  session_archive: %s\n  session_prune: %s\n' "$1" "$2" > "$T/root/config/settings.yaml"; }
# 組の名は秒までなので、同じ試験の 2 度目からは 1 秒より長く空ける
copy() { [ -z "${COPIED:-}" ] || sleep 1.1; COPIED=1; python3 "$SCRIPT" --once > /dev/null; }
prune() { run python3 "$SCRIPT" --prune; }
there() { [ -f "$T/src/$1" ]; }
absent() { [ ! -e "$T/src/$1" ]; }
all_there() {
    there "proj-a/$A.jsonl" && there "proj-a/$A/subagents/agent-1.jsonl" && there "proj-b/$B.jsonl" &&
        there "proj-b/$C.jsonl" && there proj-a/memory/trap.jsonl && there "proj-a/$A/tool-results/r.txt"
}
listfile() { echo "$T/root/$(sed -n 's/^prune list=\([^ ]*\) .*/\1/p' <<< "$output")"; }
reason() { awk -F'\t' -v p="$1" '$3==p{print $2}' "$(listfile)"; }
# 直前の一覧に軍師の合格の記しを置く
pass() {
    local l rel n="${1:-1}"
    l="$(listfile)"
    rel="${l#"$T/root/"}"
    printf 'list: %s\nsha256: %s\nqa_decision: %s\nchecked_by: %s\n' "$rel" "$(sha256sum "$l" | cut -c1-64)" \
        "${2:-pass}" "${3:-gunshi}" > "$T/root/queue/reports/session_prune_pass_$n.yaml"
}
# 一覧を出して合格の記しを置き、消す
approve_and_prune() { prune; pass; sleep 1.1; prune; }
# 初めの回は済んだ事にする(門のほかの守りの試験用)
first_done() { mkdir -p "$T/root/logs/session_prune"; : > "$T/root/logs/session_prune/first_done"; }
dsnap() { (cd "$T/dest" && find . -type f -print0 | sort -z | xargs -0 sha256sum); }
archive_of_dest() { find "$T/dest" -name '*.tar.zst' | sort | head -1; }

@test "旗: off・欄なし・知らない値は、何も読まず書かずに終わる(--prune と --daily)" {
    copy
    for v in off yes "" ; do
        flags off "$v"
        for door in --prune --daily; do
            run python3 "$SCRIPT" "$door"
            [ "$status" -eq 0 ]
            [ -z "$output" ]
        done
    done
    printf 'features:\n  session_archive: off\n' > "$T/root/config/settings.yaml"
    prune
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -e "$T/root/logs/session_prune" ]
    all_there
}

@test "dry-run: 消さずに一覧(路・大きさ・刻・sha256・訳)と一覧の sha256 を出す。出力に名を出さない" {
    copy
    flags on dry-run
    prune
    [ "$status" -eq 0 ]
    all_there
    [[ "$output" == *"mode=dry-run"*"planned_files=3"*"deleted_files=0"*"young_files=1"* ]]
    local l
    l="$(listfile)"
    [[ "$output" == *"list_sha256=$(sha256sum "$l" | cut -c1-64)"* ]]
    [ "$(awk -F'\t' '$1=="消す予定"' "$l" | wc -l)" -eq 3 ]
    [ "$(awk -F'\t' -v p="proj-b/$B.jsonl" '$3==p{print $7}' "$l")" = "$(sha256sum "$T/src/proj-b/$B.jsonl" | cut -c1-64)" ]
    [ "$(stat -c %a "$l")" = 600 ]
    if grep -q -e 'proj-' -e "$A" <<< "$output"; then return 1; fi
    [ ! -e "$T/root/logs/session_prune/deleted.tsv" ]
}

@test "初めての on: 記しが無ければ消さずに止めて知らせる。合格の記しで一覧の行だけを消し、記録を残す" {
    copy
    prune
    [ "$status" -eq 0 ]
    all_there
    [[ "$output" == *"result=held"*"hold=need_pass"* ]]
    [ "$(wc -l < "$T/notices")" -eq 1 ]
    [ "$(wc -l < "$T/lord")" -eq 0 ]
    pass
    mk "proj-b/44444444-aaaa-4bbb-8ccc-000000000004.jsonl" "aged later" 40
    copy
    local sum
    sum="$(sha256sum "$T/src/proj-b/$B.jsonl" | cut -c1-64)"
    dsnap > "$T/dbefore"
    sleep 1.1
    prune
    [ "$status" -eq 0 ]
    [[ "$output" == *"result=ok"*"deleted_files=3"* ]]
    absent "proj-a/$A.jsonl"
    absent "proj-a/$A/subagents/agent-1.jsonl"
    absent "proj-b/$B.jsonl"
    # 一覧の後に古くなった物は、この回は消さない
    there "proj-b/44444444-aaaa-4bbb-8ccc-000000000004.jsonl"
    there "proj-b/$C.jsonl"
    there proj-a/memory/trap.jsonl
    there proj-a/memory/note.md
    there "proj-a/$A/tool-results/r.txt"
    [[ "$output" == *"other_files=1 "* ]]
    local d="$T/root/logs/session_prune/deleted.tsv"
    [ "$(wc -l < "$d")" -eq 3 ]
    [ "$(awk -F'\t' -v p="proj-b/$B.jsonl" '$3==p{print $2" "$6}' "$d")" = "remove $sum" ]
    [ -f "$T/dest/$(awk -F'\t' 'NR==1{print $7}' "$d")" ]
    [ "$(awk -F'\t' 'NR==1{print $8}' "$d")" = "$(sha256sum "$T/dest/$(awk -F'\t' 'NR==1{print $7}' "$d")" | cut -c1-64)" ]
    dsnap > "$T/dafter"
    cmp "$T/dbefore" "$T/dafter"
    # 初めて消す前に、1 件を .work の下へ実際に戻して確かめた
    [[ "$output" == *"restore_check=ok source=same"* ]]
    [ "$(find "$T/root/.work/session_restore" -type f | wc -l)" -eq 1 ]
    # 2 回目からは記しなしで消える
    sleep 1.1
    prune
    [[ "$output" == *"deleted_files=1"* ]]
}

@test "合格でない記し・軍師でない記し・一覧が変わった記しでは消さない" {
    copy
    prune
    local l
    l="$(listfile)"
    pass 1 fail
    pass 2 pass karo
    sleep 1.1
    prune
    [[ "$output" == *"result=held"* ]]
    all_there
    rm "$T/root/queue/reports/"*.yaml
    sleep 1.1
    prune
    pass
    echo "# changed" >> "$(listfile)"
    sleep 1.1
    prune
    [[ "$output" == *"result=held"* ]]
    all_there
}

@test "D の一覧に無い物・刻の違う物は消さない" {
    copy
    mk "proj-b/55555555-aaaa-4bbb-8ccc-000000000005.jsonl" "never archived" 40
    touch -d "21 days ago" "$T/src/proj-b/$B.jsonl"
    first_done
    prune
    [ "$status" -eq 0 ]
    there "proj-b/55555555-aaaa-4bbb-8ccc-000000000005.jsonl"
    there "proj-b/$B.jsonl"
    [ "$(reason "proj-b/$B.jsonl")" = not_in_d ]
    absent "proj-a/$A.jsonl"
}

@test "元の中身が D と違えば(大きさと刻が同じでも)消さない" {
    copy
    local f="$T/src/proj-b/$B.jsonl" ns
    ns="$(stat -c %y "$f")"
    printf 'old conversation B\n' > "$f"
    touch -d "$ns" "$f"
    first_done
    prune
    there "proj-b/$B.jsonl"
    [ "$(reason "proj-b/$B.jsonl")" = source_differs ]
    absent "proj-a/$A.jsonl"
}

@test "D の固め物が壊れた・読めない・一覧の sha256 と中身が違う時は消さずに知らせる" {
    copy
    first_done
    local a m
    a="$(archive_of_dest)"
    m="${a%.tar.zst}.manifest.tsv"
    cp "$a" "$T/keep.tar.zst"
    cp "$m" "$T/keep.tsv"
    printf 'broken' > "$a"
    prune
    [ "$status" -eq 0 ]
    all_there
    [ "$(reason "proj-b/$B.jsonl")" = d_unreadable ]
    [ "$(wc -l < "$T/notices")" -eq 1 ]
    cp "$T/keep.tar.zst" "$a"
    sed -i "s/^[0-9a-f]\{64\}/$(printf '0%.0s' {1..64})/" "$m"
    sleep 1.1
    prune
    all_there
    [ "$(reason "proj-b/$B.jsonl")" = d_differs ]
}

@test "固め物の全体の sha256 が前の控えと違えば、その組では消さない" {
    copy
    first_done
    flags on dry-run
    prune
    [ "$(wc -l < "$T/root/logs/session_prune/archives.tsv")" -eq 1 ]
    local a
    a="$(archive_of_dest)"
    # 同じ中身を別の詰め方で固め直す(中身の照らしは合い、全体の sha256 だけが違う)
    zstd -q -dc "$a" | zstd -q -19 -c > "$T/re.zst"
    if cmp -s "$T/re.zst" "$a"; then return 1; fi
    cp "$T/re.zst" "$a"
    flags on on
    sleep 1.1
    prune
    all_there
    [ "$(reason "proj-b/$B.jsonl")" = archive_changed ]
}

@test "D が繋がっていない・置き場が無い時は消さない" {
    copy
    first_done
    export SESSION_ARCHIVE_MOUNT="$T/src"
    prune
    [ "$status" -eq 1 ]
    [[ "$output" == *"dest_not_mounted"* ]]
    all_there
    unset SESSION_ARCHIVE_MOUNT
    export SESSION_ARCHIVE_DEST="$T/nowhere"
    prune
    [ "$status" -eq 1 ]
    all_there
}

@test "14 日: 14 日たっていない物と未来の刻は残す。同じ会話のどれかが新しければ会話ごと残す" {
    mk "proj-b/$B.jsonl" "thirteen days" 13
    mk "proj-b/66666666-aaaa-4bbb-8ccc-000000000006.jsonl" "future" -3
    mk "proj-a/$A/tool-results/r.txt" "new tool result" 2
    copy
    first_done
    prune
    all_there
    there "proj-b/66666666-aaaa-4bbb-8ccc-000000000006.jsonl"
    [ "$(reason "proj-a/$A.jsonl")" = conversation_young ]
    [ "$(reason "proj-b/66666666-aaaa-4bbb-8ccc-000000000006.jsonl")" = future ]
    [[ "$output" == *"young_files=2"* ]]
}

@test "開いている会話は消さない: open している process・命令の行の id・会話の登録" {
    # process が持つ会話は、この試験だけの id にする(裏の process が次の試験まで残っても当たらないように)
    local e=99999999-aaaa-4bbb-8ccc-000000000009 f=aaaaaaaa-aaaa-4bbb-8ccc-00000000000a
    mk "proj-b/$e.jsonl" "held open" 40
    mk "proj-b/$e/subagents/agent-2.jsonl" "held open sub" 40
    mk "proj-b/$f.jsonl" "resumed" 40
    copy
    first_done
    mkdir -p "$T/sessions"
    sleep 8 9< "$T/src/proj-b/$e/subagents/agent-2.jsonl" 3>&- &
    bash -c 'exec -a "claude-like --resume '"$f"'" sleep 8' 3>&- &
    prune
    [ "$status" -eq 0 ]
    there "proj-b/$e.jsonl"
    there "proj-b/$e/subagents/agent-2.jsonl"
    there "proj-b/$f.jsonl"
    [ "$(reason "proj-b/$e.jsonl")" = in_use ]
    [ "$(reason "proj-b/$f.jsonl")" = in_use ]
    absent "proj-b/$B.jsonl"
    wait
    sleep 1.1
    prune
    absent "proj-b/$e.jsonl"
    absent "proj-b/$f.jsonl"
    # 会話の登録: 生きている pid の <pid>.json に id が在れば残す。死んだ pid の物と .key は数えない
    local d=77777777-aaaa-4bbb-8ccc-000000000007
    mk "proj-b/$d.jsonl" "registered" 40
    copy
    printf '{"pid": %d, "sessionId": "%s"}\n' "$$" "$d" > "$T/sessions/$$.json"
    sleep 1.1
    prune
    there "proj-b/$d.jsonl"
    [ "$(reason "proj-b/$d.jsonl")" = in_use ]
    mv "$T/sessions/$$.json" "$T/sessions/999999999.json"
    printf '%s\n' "$d" > "$T/sessions/$$.abc.key"
    sleep 1.1
    prune
    absent "proj-b/$d.jsonl"
}

@test "memory: 歩く所でも消す所でも外す(2 つを別々に見る)" {
    run python3 - "$SCRIPT" "$T" <<'EOF'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
assert not [i for i in sa.scan()[0] if "memory" in i.rel], "scan"
assert sa.protected("p/memory/x.jsonl") and sa.protected("p/Memory/x.jsonl") and not sa.protected("p/s.jsonl")
src = sys.argv[2] + "/src"
st = os.lstat(src + "/proj-a/memory/trap.jsonl")
c = sa.Cand(sa.Item("proj-a/memory/trap.jsonl", src + "/proj-a/memory/trap.jsonl", st.st_size, st.st_mtime_ns), ("proj-a", "memory"))
c.expected = sa.sha_of_file(c.item.abs)
fd = os.open(src, os.O_RDONLY)
assert sa.prune_one(fd, src, c, sa.Holds(src), True, lambda *a: None) == "memory"
assert os.path.exists(c.item.abs)
print("ok")
EOF
    [ "$status" -eq 0 ]
}

@test "symlink・普通の file でない物・置き場の外へ解ける路・hardlink は触らない" {
    mkdir -p "$T/outside/proj-x"
    printf 'outside\n' > "$T/outside/proj-x/o.jsonl"
    touch -d "40 days ago" "$T/outside/proj-x/o.jsonl"
    ln -s "$T/outside/proj-x" "$T/src/proj-x"
    ln -s "$T/outside/proj-x/o.jsonl" "$T/src/proj-b/link.jsonl"
    mkfifo "$T/src/proj-b/pipe.jsonl"
    ln "$T/src/proj-b/$B.jsonl" "$T/hard"
    copy
    first_done
    prune
    [ "$status" -eq 0 ]
    [ -f "$T/outside/proj-x/o.jsonl" ]
    [ -L "$T/src/proj-b/link.jsonl" ]
    [ -p "$T/src/proj-b/pipe.jsonl" ]
    there "proj-b/$B.jsonl"
    [ "$(reason "proj-b/$B.jsonl")" = hardlink ]
    absent "proj-a/$A.jsonl"
}

# <python の差し込み>: 判じ(scan)の後、消す直前に元を変える
change_before_removal() {
    copy
    first_done
    run python3 - "$SCRIPT" "$T" "$1" "proj-b/$B.jsonl" <<'EOF'
import importlib.util, os, subprocess, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
T, how, rel = sys.argv[2], sys.argv[3], sys.argv[4]
path = T + "/src/" + rel
real = sa.verify_archive
def later(name, known):
    out = real(name, known)          # D の読み直しの間に元が変わる
    if how == "touch":
        os.utime(path)
    elif how == "append":
        st = os.stat(path)
        with open(path, "a") as f:
            f.write("more\n")
        os.utime(path, ns=(st.st_atime_ns, st.st_mtime_ns))
    elif how == "swap_dir":
        os.rename(T + "/src/proj-b", T + "/moved-b")
        os.symlink(T + "/moved-b", T + "/src/proj-b")
    elif how == "sibling":
        os.makedirs(path[:-len(".jsonl")])
        open(path[:-len(".jsonl")] + "/new.txt", "w").close()
    elif how == "open":
        with open(path) as f:
            subprocess.Popen(["sleep", "8"], stdin=f, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return out
sa.verify_archive = later
sys.exit(sa.main(["--prune"]))
EOF
    [ "$status" -eq 0 ]
}

@test "消す直前に刻が新しくなった物は残す" {
    change_before_removal touch
    there "proj-b/$B.jsonl"
    [ "$(reason "proj-b/$B.jsonl")" = changed ]
    absent "proj-a/$A.jsonl"
}

@test "消す直前に書き足された物は(刻が同じでも)残す" {
    change_before_removal append
    there "proj-b/$B.jsonl"
    [ "$(reason "proj-b/$B.jsonl")" = changed ]
}

@test "消す直前に親の dir が外への symlink に替わったら触らない" {
    change_before_removal swap_dir
    [ -f "$T/moved-b/$B.jsonl" ]
    [ "$(reason "proj-b/$B.jsonl")" = outside ]
}

@test "消す直前に同じ会話に新しい file が出来たら残す" {
    change_before_removal sibling
    there "proj-b/$B.jsonl"
    [ "$(reason "proj-b/$B.jsonl")" = conversation_young ]
}

@test "消す直前に開かれた会話は残す" {
    change_before_removal open
    there "proj-b/$B.jsonl"
    [ "$(reason "proj-b/$B.jsonl")" = in_use ]
    absent "proj-a/$A.jsonl"
}

@test "消す直前の確かめだけでも、若い刻・未来の刻・別の disk・.jsonl でない物は残す" {
    mk "proj-b/bbbbbbbb-aaaa-4bbb-8ccc-00000000000b.jsonl" "future" -3
    run python3 - "$SCRIPT" "$T" "proj-b/$C.jsonl" "proj-b/bbbbbbbb-aaaa-4bbb-8ccc-00000000000b.jsonl" \
        "proj-a/$A/tool-results/r.txt" <<'EOF'
import importlib.util, os, sys, time
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
src = sys.argv[2] + "/src"
fd = os.open(src, os.O_RDONLY)
def one(rel):
    st = os.lstat(src + "/" + rel)
    c = sa.Cand(sa.Item(rel, src + "/" + rel, st.st_size, st.st_mtime_ns), sa.conversation(rel))
    c.expected = sa.sha_of_file(c.item.abs)
    why = sa.prune_one(fd, src, c, sa.Holds(src), True, lambda *a: None)
    assert os.path.exists(c.item.abs), rel
    return why, st, c.item
assert one(sys.argv[3])[0] == "young"
assert one(sys.argv[4])[0] == "future"
why, st, item = one(sys.argv[5])
assert why == "not_jsonl", why
assert sa.still_same(st, item, st.st_dev + 1, time.time_ns()) == "other_device"
print("ok")
EOF
    [ "$status" -eq 0 ]
}

@test "D の固め物の中身だけが違う(一覧と元は同じ)時は消さない" {
    copy
    first_done
    local a
    a="$(archive_of_dest)"
    zstd -q -dc "$a" > "$T/in.tar"
    python3 - "$T/in.tar" "$T/out.tar" "proj-b/$B.jsonl" <<'EOF'
import io, sys, tarfile
with tarfile.open(sys.argv[1]) as src, tarfile.open(sys.argv[2], "w", format=tarfile.PAX_FORMAT) as out:
    for m in src:
        data = src.extractfile(m).read()
        if m.name == sys.argv[3]:
            data = data.replace(b"b", b"B")
        out.addfile(m, io.BytesIO(data))
EOF
    zstd -q -c "$T/out.tar" > "$a"
    prune
    there "proj-b/$B.jsonl"
    [ "$(reason "proj-b/$B.jsonl")" = d_differs ]
    absent "proj-a/$A.jsonl"
}

@test "今の予定に 1 行も当たらない古い記しは、止めて知らせる" {
    copy
    prune
    pass
    touch -d "25 days ago" "$T/src/proj-a/$A.jsonl" "$T/src/proj-a/$A/subagents/agent-1.jsonl" "$T/src/proj-b/$B.jsonl"
    copy
    prune
    [[ "$output" == *"result=held"*"hold=need_pass"* ]]
    all_there
}

@test "会話の登録か process が読み切れない時は、何も消さない" {
    copy
    first_done
    mkdir -p "$T/sessions/$$.json"
    prune
    [ "$status" -eq 1 ]
    [[ "$output" == *"sessions_unreadable"* ]]
    all_there
    run python3 - "$SCRIPT" "$T" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
def denied(path, *a, **k):
    raise PermissionError(13, "injected")
sa.os.readlink = denied
sa.time.sleep = lambda s: None
try:
    sa.process_holds(sys.argv[2] + "/src")
except sa.Failed as e:
    print(e)
EOF
    [ "$output" = proc_unreadable ]
}

@test "停止の合図: 読み返しの中で飲まれても打ち切り、何も消さずに知らせる" {
    copy
    first_done
    run python3 - "$SCRIPT" <<'EOF'
import importlib.util, signal, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
real = sa.read_back
def swallowed(path, whole=None):
    out = real(path, whole)
    try:
        signal.raise_signal(signal.SIGTERM)
    except Exception:
        pass                         # read_back の中の except と同じに飲む
    return out
sa.read_back = swallowed
sys.exit(sa.main(["--prune"]))
EOF
    [ "$status" -eq 1 ]
    [[ "$output" == *"reason=terminated"* ]]
    all_there
    [ "$(wc -l < "$T/notices")" -eq 1 ]
}

@test "初めて消す前の戻しが合わなければ、何も消さない" {
    copy
    prune
    pass
    run python3 - "$SCRIPT" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
sa.restore_one = lambda rows, key, record: (False, {"manifest": "differs", "source": "differs"}, "x")
sys.exit(sa.main(["--prune"]))
EOF
    [ "$status" -eq 1 ]
    [[ "$output" == *"reason=restore_check_failed"* ]]
    all_there
    [ ! -e "$T/root/logs/session_prune/first_done" ]
}

@test "記録を書けなければ消さない" {
    copy
    first_done
    mkdir "$T/root/logs/session_prune/deleted.tsv"
    prune
    [ "$status" -eq 1 ]
    all_there
}

@test "1 回の量が線を超える時は消さずに止めて知らせ、合格の記しで消す" {
    copy
    first_done
    export SESSION_PRUNE_LINE_FLOOR=10
    prune
    [[ "$output" == *"result=held"*"hold=too_large"* ]]
    all_there
    [ "$(wc -l < "$T/notices")" -eq 1 ]
    [ "$(wc -l < "$T/lord")" -eq 1 ]
    pass
    sleep 1.1
    prune
    [[ "$output" == *"result=ok"*"deleted_files=3"* ]]
    [ "$(cut -f2 "$T/root/logs/session_prune/runs.tsv")" = passed ]
    # 使った記しは 2 度使わない
    mk "proj-b/$B.jsonl" "old conversation b" 20
    copy
    sleep 1.1
    prune
    there "proj-b/$B.jsonl"
    [[ "$output" == *"result=held"* ]]
}

@test "線は、ふつうの回の中央の値の 3 倍と下限の大きい方" {
    mkdir -p "$T/root/logs/session_prune"
    printf 'x\tpassed\t1\t99999\nx\tnormal\t1\t100\nx\tnormal\t1\t200\nx\tnormal\t1\t900\n' \
        > "$T/root/logs/session_prune/runs.tsv"
    run env SESSION_PRUNE_LINE_FLOOR=10 python3 - "$SCRIPT" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
print(sa.amount_line())
EOF
    [ "$output" = 600 ]
}

@test "時間の上限で切った回は消さずに次の回へ回し、記しは使い切らない" {
    copy
    prune
    pass
    sleep 1.1
    SESSION_PRUNE_MAX_SEC=-1 run python3 "$SCRIPT" --prune
    [[ "$output" == *"time_cut=yes"*"kept_time_limit=3"* ]]
    all_there
    sleep 1.1
    prune
    [[ "$output" == *"deleted_files=3"* ]]
}

@test "3 時から 6 時は何もしない" {
    copy
    first_done
    for h in 3 5; do
        at_hour "$h"
        prune
        [ "$status" -eq 0 ]
        [[ "$output" == *"reason=quiet_hours"* ]]
        all_there
    done
    at_hour 6
    prune
    [[ "$output" == *"deleted_files=3"* ]]
}

@test "--daily: 写してから片づける。写しが失敗した回は片づけない" {
    first_done
    copy
    export SESSION_ARCHIVE_TEST_FAULT="no_space=1"
    mk "proj-b/$C.jsonl" "fresh conversation changed" 1
    run python3 "$SCRIPT" --daily
    [ "$status" -eq 1 ]
    if grep -q '^prune ' <<< "$output"; then return 1; fi
    [ "$(grep -c '^prune_end result=failed ' <<< "$output")" -eq 1 ]
    all_there
    unset SESSION_ARCHIVE_TEST_FAULT
    mk "proj-b/88888888-aaaa-4bbb-8ccc-000000000008.jsonl" "old and not yet archived" 40
    sleep 1.1
    run python3 "$SCRIPT" --daily
    [ "$status" -eq 0 ]
    [[ "$output" == *"result=ok"*"prune result=ok"*"deleted_files=4"* ]]
}

@test "戻して確かめる: 消した物を .work の下へ戻し、中身と刻が合う。元の置き場には書かない" {
    copy
    local sum ns
    sum="$(sha256sum "$T/src/proj-b/$B.jsonl" | cut -c1-64)"
    ns="$(stat -c %Y "$T/src/proj-b/$B.jsonl")"
    approve_and_prune
    absent "proj-b/$B.jsonl"
    run python3 "$SCRIPT" --restore-check "proj-b/$B.jsonl"
    [ "$status" -eq 0 ]
    [[ "$output" == *"result=ok"*"manifest=same source=absent deleted_record=same"* ]]
    local out="${output##*restored_dir=}"
    [[ "$out" == "$T/root/.work/session_restore/"* ]]
    [ "$(sha256sum "$out/proj-b/$B.jsonl" | cut -c1-64)" = "$sum" ]
    [ "$(stat -c %Y "$out/proj-b/$B.jsonl")" = "$ns" ]
    [ "$(find "$out" -type f | wc -l)" -eq 1 ]
    absent "proj-b/$B.jsonl"
    # 路を名指さなければ、最後に消した物
    run python3 "$SCRIPT" --restore-check
    [ "$status" -eq 0 ]
    # 消した記録と違う中身なら失敗
    sed -i "s/$sum/$(printf '0%.0s' {1..64})/" "$T/root/logs/session_prune/deleted.tsv"
    run python3 "$SCRIPT" --restore-check "proj-b/$B.jsonl"
    [ "$status" -eq 1 ]
    [[ "$output" == *"deleted_record=differs"* ]]
    run python3 "$SCRIPT" --restore-check "proj-b/none.jsonl"
    [ "$status" -eq 1 ]
}

# ---- 見張りの欄(config/cleanup_jobs.yaml の session_prune)----------------------
# 道具の本物の出力を日の log の形に貯め、本陣の台帳の欄と scripts/job_watch.py で読む。

daily() {
    mkdir -p "$T/root/logs/schedule_daily"
    run python3 "$SCRIPT" --daily
    printf '%s\n' "$output" >> "$T/root/logs/schedule_daily/schedule_daily.log"
}
# 1 回の走りの終わりの行は 1 つだけ
ended() { [ "$(grep -c '^prune_end ' <<< "$output")" -eq 1 ] && grep -q "^prune_end result=$1 reason=$2 at=" <<< "$output"; }
# jw <python の式>: 本陣の台帳の session_prune の欄を job にして、job_watch の中で式を打つ
jw() {
    JOB_WATCH_ROOT="$T/root" JOB_WATCH_CATALOG="$REPO/config/cleanup_jobs.yaml" \
        JOB_WATCH_SETTINGS="$T/root/config/settings.yaml" python3 - "$REPO/scripts/job_watch.py" "$1" <<'PY'
import datetime, importlib.util, sys, time
spec = importlib.util.spec_from_file_location("jw", sys.argv[1]); jw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(jw)
jobs, bad = jw.load_catalog()
assert not bad, bad
job = [j for j in jobs if j["name"] == "session_prune"][0]
def states():
    return [s for _, s in jw.read_runs(job["evidence"], int(time.time()))]
def kinds(day=None):
    now = datetime.datetime.fromisoformat(day + "T10:00").timestamp() if day else time.time() + 10 * 86400
    return [k for k, *_ in jw.judge_job(job, None, int(now))]
print(eval(sys.argv[2]))
PY
}

@test "見張りの欄: 値と、予定の日(一覧 12-31・on 01-04)の見方" {
    [ "$(jw '[job[k] for k in ("flag","list_date","on_date","list_want","runs_in","every_hours","grace_hours","runner","owner","told_by_itself")]')" = \
        "['session_prune', '2026-12-31', '2027-01-04', ['dry-run', 'on'], ['dry-run', 'on'], 24.0, 2.0, 'schedule-daily', '家老', True]" ]
    flags on off
    [ "$(jw 'kinds("2026-12-31")')" = "[]" ]
    [ "$(jw 'kinds("2027-01-01")')" = "['a']" ]
    flags on dry-run
    [ "$(jw 'kinds("2027-01-04")')" = "[]" ]
    [ "$(jw 'kinds("2027-01-05")')" = "['a']" ]
    flags on on
    [ "$(jw 'kinds("2027-01-05")')" = "[]" ]
}

@test "見張りの読み: 消す物が 0 件の回と dry-run の回は成功" {
    mkdir -p "$T/dest"
    flags off on
    daily
    [ "$status" -eq 0 ]
    [[ "$output" == *"planned_files=0"*"deleted_files=0"* ]]
    ended ok none
    copy
    flags off dry-run
    daily
    [[ "$output" == *"hold=need_pass"* ]]
    ended ok none
    [ "$(jw 'states()')" = "['ok', 'ok']" ]
}

@test "見張りの読み: 軍師の合格待ちと量の線で止めた回は見送り(失敗にしない・知らせを重ねない)" {
    copy
    flags off on
    daily
    ended held need_pass
    first_done
    export SESSION_PRUNE_LINE_FLOOR=1
    daily
    ended held too_large
    [ "$(jw 'states()')" = "['blocked', 'blocked']" ]
    [ "$(jw 'kinds()')" = "[]" ]
    all_there
}

@test "見張りの読み: 3〜6 時の回と旗 off の回は、走った回に数えない" {
    copy
    at_hour 4
    flags off on
    daily
    [ "$status" -eq 0 ]
    [[ "$output" == *"reason=quiet_hours"* ]]
    [[ "$output" != *prune_end* ]]
    at_hour 12
    flags on off
    daily
    [[ "$output" != *prune* ]]
    [ "$(jw 'states()')" = "[]" ]
}

@test "見張りの読み: D が無い・読めない・D の写しが読めない・写しが失敗した回は失敗。知らせは道具が出す" {
    flags off on
    daily
    [ "$status" -eq 1 ]
    ended failed dest_not_mounted
    [ "$(wc -l < "$T/notices")" -eq 1 ]
    copy
    chmod 000 "$T/dest"
    daily
    chmod 700 "$T/dest"
    ended failed PermissionError
    local a
    a="$(archive_of_dest)"
    chmod 000 "$a"
    first_done
    daily
    chmod 600 "$a"
    ended failed d_damaged
    flags on on
    export SESSION_ARCHIVE_MOUNT="$T/not-mounted"
    daily
    [ "$status" -eq 1 ]
    ended failed copy_failed
    [ "$(jw 'states()')" = "['fail', 'fail', 'fail', 'fail']" ]
    # 見張りからは b も c も出さない(道具が知らせている)
    [ "$(jw 'kinds()')" = "[]" ]
    all_there
}

@test "見張りの読み: 片づけの途中の想定外の誤りも、終わりの行を 1 つ出す" {
    copy
    flags off on
    printf 'x\n' > "$T/root/logs/session_prune"
    daily
    [ "$status" -eq 1 ]
    ended failed FileExistsError
    [ "$(jw 'states()')" = "['fail']" ]
}

@test "見張りの読み: 片づけに入る前の誤りでも、旗が入っていれば終わりの行を出す" {
    copy
    flags off on
    mv "$T/root/logs/session_archive" "$T/session_archive.kept"
    printf 'x\n' > "$T/root/logs/session_archive"
    daily
    [ "$status" -eq 1 ]
    ended failed FileExistsError
    [ "$(jw 'states()')" = "['fail']" ]
    all_there
}

# ---- 走りの途絶え(--check-stale の片づけの分)-----------------------------------

sdir() { echo "$T/root/logs/session_archive"; }
ago() { mkdir -p "$(sdir)"; echo $(($(date +%s) - $2 * 3600)) > "$(sdir)/$1"; }
stale() { run python3 "$SCRIPT" --check-stale; [ "$status" -eq 0 ]; [[ "$output" != *Traceback* ]]; }
told() { [ "$(grep -c '走り終えていません' "$T/notices")" -eq "$1" ] && [ "$(grep -c '走り終えていません' "$T/lord")" -eq "$2" ]; }

@test "途絶え: 26 時間 終わりの行が無ければ、写しの旗が off でも家老と殿へ 1 度ずつ" {
    for v in dry-run on; do
        flags off "$v"
        ago prune_on_since 100
        ago prune_last_end 27
        : > "$(sdir)/told_prune_stale_karo"
        : > "$(sdir)/told_prune_stale_lord"
        : > "$T/notices"
        : > "$T/lord"
        stale
        stale
        told 1 1
    done
    ago prune_last_end 25
    : > "$(sdir)/told_prune_stale_karo"
    : > "$T/notices"
    stale
    [ ! -s "$T/notices" ]
}

@test "途絶え: 旗を入れた直ぐ後は知らせない。26 時間 1 度も走らなければ知らせる" {
    flags off on
    ago prune_last_end 500
    stale
    told 0 0
    [ -s "$(sdir)/prune_on_since" ]
    ago prune_on_since 25
    stale
    told 0 0
    ago prune_on_since 27
    stale
    told 1 1
}

@test "途絶え: 旗が off の間は知らせず、on を見た刻を消す(入れ直した直ぐ後も知らせない)" {
    ago prune_on_since 100
    ago prune_last_end 100
    flags off off
    stale
    told 0 0
    [ ! -e "$(sdir)/prune_on_since" ]
    flags off on
    stale
    told 0 0
}

@test "途絶え: 3 時から 6 時は知らせない" {
    flags off on
    ago prune_on_since 100
    at_hour 4
    stale
    told 0 0
    at_hour 6
    stale
    told 1 1
}

@test "途絶え: 終わりの行が出た回は、成功・見送り・失敗のどれも刻を控える" {
    fresh_end() { [ $(($(date +%s) - $(cat "$(sdir)/prune_last_end"))) -lt 60 ]; }
    flags off on
    ago prune_last_end 100
    daily
    ended failed dest_not_mounted
    fresh_end
    copy
    ago prune_last_end 100
    daily
    ended held need_pass
    fresh_end
    flags off dry-run
    ago prune_last_end 100
    daily
    ended ok none
    fresh_end
    flags on on
    export SESSION_ARCHIVE_MOUNT="$T/not-mounted"
    ago prune_last_end 100
    daily
    ended failed copy_failed
    fresh_end
    unset SESSION_ARCHIVE_MOUNT
    ago prune_on_since 100
    stale
    told 0 0
}

# ---- 知らせの控えが読めない・書けない -------------------------------------------

@test "控え: 置き場が dir でなくても、例外で止まらず家老と殿へ知らせる" {
    copy
    flags off on
    mv "$(sdir)" "$T/session_archive.kept"
    printf 'x\n' > "$(sdir)"
    daily
    [ "$status" -eq 1 ]
    [[ "$output" != *Traceback* ]]
    [ "$(wc -l < "$T/notices")" -eq 1 ]
    [ "$(wc -l < "$T/lord")" -eq 1 ]
    stale
}

@test "控え: 書けない・読めない時も止まらず、知らせは 1 度だけ出る" {
    flags off on
    ago prune_on_since 100
    : > "$(sdir)/told_prune_stale_karo"
    chmod 000 "$(sdir)/told_prune_stale_karo"
    chmod 500 "$(sdir)"
    stale
    told 1 1
    stale
    told 1 1
    chmod 700 "$(sdir)"
    mkdir "$(sdir)/told_prune_stale_karo.new" "$(sdir)/told_prune_stale_lord.new"
    stale
    stale
    told 1 1
}

@test "控え: 25 日の知らせの控えを戻せなくても、写しは失敗にしない" {
    flags on off
    mkdir -p "$(sdir)/told_old_karo.new" "$(sdir)/told_old_lord.new"
    run python3 "$SCRIPT" --daily
    [ "$status" -eq 0 ]
    [[ "$output" == *"result=ok"* ]]
    [[ "$output" != *"result=failed"* ]]
    [ ! -s "$T/notices" ]
}

# ---- 戻した写しの片づけ ----------------------------------------------------------

rdir() { echo "$T/root/.work/session_restore"; }
stamped() { echo "$(date -d "$1" +%Y%m%d_%H%M%S)_$2"; }
restored() { mkdir -p "$(rdir)/$1/proj-a"; echo kept > "$(rdir)/$1/proj-a/x.jsonl"; }
# 消すはずの 1 件と、残すはずの物を一通り置く
lay() {
    OLD="$(stamped '25 hours ago' abcd_123)"
    YOUNG="$(stamped '23 hours ago' abcd_123)"
    FUTURE="$(stamped '2 days' abcd_123)"
    OTHER="my-notes"
    SHORT="$(stamped '25 hours ago' abc)"
    BADDATE="20261399_999999_abcd_123"
    FILE="$(stamped '26 hours ago' file_123)"
    LINK="$(stamped '27 hours ago' link_123)"
    for d in "$OLD" "$YOUNG" "$FUTURE" "$OTHER" "$SHORT" "$BADDATE"; do restored "$d"; done
    mkdir -p "$T/outside"
    echo precious > "$T/outside/keep.txt"
    echo plain > "$(rdir)/$FILE"
    ln -s "$T/outside" "$(rdir)/$LINK"
    ln -s "$T/outside" "$(rdir)/$OLD/way-out"
    ln -s "$T/outside/keep.txt" "$(rdir)/$OLD/proj-a/way-out-file"
}
kept_all() {
    local n
    for n in "$YOUNG" "$FUTURE" "$OTHER" "$SHORT" "$BADDATE" "$FILE" "$LINK"; do [ -e "$(rdir)/$n" ] || return 1; done
    [ -L "$(rdir)/$LINK" ] && [ "$(cat "$T/outside/keep.txt")" = precious ]
}
said() { grep -qx "restore_sweep $1" <<< "$output"; }

@test "戻した写し: on は形が全部合い 24 時間より前の dir だけを消し、link を辿らず、残す物の名を出す" {
    flags off on
    lay
    daily
    [ ! -e "$(rdir)/$OLD" ]
    kept_all
    said "removed name=$OLD"
    said "keep name=$FUTURE reason=future"
    said "keep name=$OTHER reason=other_name"
    said "keep name=$SHORT reason=other_name"
    said "keep name=$BADDATE reason=other_name"
    said "keep name=$FILE reason=not_dir"
    said "keep name=$LINK reason=link"
    [[ "$output" != *"$YOUNG"* ]]
    [ "$(grep -c '^restore_sweep ' <<< "$output")" -eq 7 ]
}

@test "戻した写し: dry-run は一覧だけ。off は何もしない。3 時から 6 時は何もしない" {
    lay
    flags off dry-run
    daily
    said "would_remove name=$OLD"
    [ -d "$(rdir)/$OLD" ]
    flags on off
    daily
    [[ "$output" != *restore_sweep* ]]
    flags off on
    at_hour 4
    daily
    [[ "$output" != *restore_sweep* ]]
    [ -d "$(rdir)/$OLD" ]
}

@test "戻した写し: session_restore か .work が link なら、先の物に触らない" {
    flags off on
    OLD="$(stamped '25 hours ago' abcd_123)"
    mkdir -p "$T/elsewhere/session_restore/$OLD" "$T/root/.work"
    ln -s "$T/elsewhere/session_restore" "$(rdir)"
    daily
    [ -d "$T/elsewhere/session_restore/$OLD" ]
    grep -q '^restore_sweep result=skipped ' <<< "$output"
    rm "$(rdir)"
    rmdir "$T/root/.work"
    ln -s "$T/elsewhere" "$T/root/.work"
    daily
    [ -d "$T/elsewhere/session_restore/$OLD" ]
}

@test "戻した写し: 消せない物が在っても片づけは続き、名と訳を出す" {
    flags off on
    mkdir -p "$T/dest"
    OLD="$(stamped '25 hours ago' abcd_123)"
    restored "$OLD"
    chmod 500 "$(rdir)/$OLD/proj-a"
    daily
    chmod 700 "$(rdir)/$OLD/proj-a"
    [ "$status" -eq 0 ]
    said "failed name=$OLD reason=PermissionError"
    ended ok none
}

@test "戻した写し: 道具が戻した dir は形に合い、戻した時に 24 時間の事を出す" {
    copy
    flags off on
    run python3 "$SCRIPT" --restore-check "proj-b/$B.jsonl"
    [ "$status" -eq 0 ]
    [[ "$output" == *"24 時間で消えます。残すなら別の所へ写す"* ]]
    local out name
    out="$(sed -n 's/.* restored_dir=\(.*\)$/\1/p' <<< "$output")"
    name="${out##*/}"
    [[ "$name" =~ ^[0-9]{8}_[0-9]{6}_[a-z0-9_]{8}$ ]]
    # 名の刻を古くすれば、毎日の走りが消す
    mv "$out" "$(rdir)/20200101_000000_${name: -8}"
    daily
    said "removed name=20200101_000000_${name: -8}"
}

# ---- 知らせの数の上限(偽の時計で 5 分ごとの見回りを 1 日分)---------------------

# patrol <始まりの 時:分> <回の数> [<何回目で直すか> <直し方: mend|reboot>]
patrol() {
    python3 - "$SCRIPT" "$@" <<'PY'
import datetime, importlib.util, os, shutil, sys, time
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
start, count = sys.argv[2], int(sys.argv[3])
if os.environ.get("PATROL_UNREADABLE"):     # 1 つ目の控えは、書けるが読めない
    sa.read_told = lambda name: ([], False)
at = int(sys.argv[4]) if len(sys.argv) > 4 else -1
if os.environ.get("PATROL_SPARE_FULL"):     # 2 つ目の控えは、開けるが書けない(一杯)
    real_write = os.write
    def full_write(fd, data):
        if os.readlink("/proc/self/fd/%d" % fd).startswith(sa.SPARE):
            raise OSError(28, "full")
        return real_write(fd, data)
    os.write = full_write
real_local, real_form = time.localtime, time.strftime
clock = [datetime.datetime.fromisoformat("2026-01-10T" + start).timestamp()]
time.time = lambda: clock[0]
time.localtime = lambda t=None: real_local(clock[0] if t is None else t)
time.strftime = lambda form, t=None: real_form(form, real_local(clock[0]) if t is None else t)
for i in range(count):
    if i == at:
        os.chmod(sa.STATE, 0o700)
        if sys.argv[5] == "reboot":
            shutil.rmtree(sa.SPARE)     # 作り物の 2 つ目の控えが起こし直しで消えた形
    assert sa.main(["--check-stale"]) == 0
    clock[0] += 300
PY
}
# 写しと片づけの両方が途絶えている(控えは偽の時計より前の刻)
both_stale() {
    flags on on
    mkdir -p "$(sdir)"
    local n
    for n in on_since last_ok prune_on_since prune_last_end; do date -d 2026-01-01 +%s > "$(sdir)/$n"; done
}
# 1 つ目を書けなくする(中の控えは読める)
lock_state() { chmod 500 "$(sdir)"; }
# 2 つ目も使えなくする(dir の所が file)
no_spare() { printf 'x\n' > "$T/spare"; }
count_of() { grep -c -- "$2" "$T/$1" || true; }
# tally <場面>: 写しの途絶え・片づけの途絶えの、家老と殿への通の数
COPY_WORD='1 度も成功していません'
PRUNE_WORD='走り終えていません'
tally() {
    echo "# 通の数 $1: 家老 写し=$(count_of notices "$COPY_WORD") 片づけ=$(count_of notices "$PRUNE_WORD")" \
        "/ 殿 写し=$(count_of lord "$COPY_WORD") 片づけ=$(count_of lord "$PRUNE_WORD")" >&3
}
each() { [ "$(count_of notices "$COPY_WORD")" -eq "$1" ] && [ "$(count_of notices "$PRUNE_WORD")" -eq "$1" ] &&
    [ "$(count_of lord "$COPY_WORD")" -eq "$1" ] && [ "$(count_of lord "$PRUNE_WORD")" -eq "$1" ]; }

@test "上限: 控えが書ける時は 1 日 288 回の見回りで 1 通ずつ。2 つ目は作らない" {
    both_stale
    patrol 00:00 288
    tally "控えが書ける"
    each 1
    [ ! -e "$T/spare" ]
    # 2 つ目の既定の置き場は /dev/shm の下(呼び手の環境に依らない路)
    local d
    d="$(env -u SESSION_ARCHIVE_SPARE XDG_RUNTIME_DIR=/nowhere python3 -c \
        'import importlib.util,sys; s=importlib.util.spec_from_file_location("sa",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.SPARE)' "$SCRIPT")"
    [[ "$d" =~ ^/dev/shm/shogun-session-archive-$(id -u)-[0-9a-f]{12}$ ]]
}

@test "上限: 控えが書けるが読めない時も 1 通ずつ" {
    both_stale
    PATROL_UNREADABLE=1 patrol 00:00 288
    tally "控えが書けるが読めない"
    each 1
}

@test "上限: 控えが書けない時も 288 回で 1 通ずつ。2 つ目は自分だけの dir と file で、中身は宛てと訳の名と日だけ" {
    both_stale
    lock_state
    patrol 00:00 288
    tally "控えが書けない"
    chmod 700 "$(sdir)"
    each 1
    [ "$(stat -c %a "$T/spare")" = 700 ]
    [ "$(stat -c %a "$T/spare/told_20260110")" = 600 ]
    [ "$(wc -l < "$T/spare/told_20260110")" -eq 4 ]
    [ "$(grep -cE $'^(karo|lord)\t(prune_)?stale\t2026-01-10$' "$T/spare/told_20260110")" -eq 4 ]
}

@test "上限: 控えが読めず書けない(置き場の控えが dir)時も 1 通ずつ" {
    both_stale
    local n
    for n in stale_karo stale_lord prune_stale_karo prune_stale_lord; do mkdir "$(sdir)/told_$n"; done
    patrol 00:00 288
    tally "控えが読めず書けない"
    each 1
}

@test "上限: 2 つとも使えない時は 09:00 の回の 1 通ずつ。出陣の 1 回が重なっても 2 通まで" {
    both_stale
    lock_state
    no_spare
    patrol 00:00 288
    tally "2 つとも使えない"
    each 1
    : > "$T/notices"
    : > "$T/lord"
    patrol 09:00 1
    patrol 09:00 288
    tally "2 つとも使えない(9:00 に出陣の 1 回も)"
    chmod 700 "$(sdir)"
    each 2
}

@test "上限: 2 つ目が開けても書けない(一杯)時も 09:00 の回の 1 通ずつ" {
    both_stale
    lock_state
    PATROL_SPARE_FULL=1 patrol 00:00 288
    tally "2 つ目が開けても書けない"
    chmod 700 "$(sdir)"
    each 1
}

@test "上限: 途中で控えが書けるようになっても 2 通まで(2 つ目が残る時・消えた時・2 つとも使えなかった時)" {
    both_stale
    lock_state
    patrol 00:00 288 144 mend
    tally "途中から書ける"
    each 1
    rm -r "$T/spare"
    rm "$(sdir)"/told_*
    : > "$T/notices"
    : > "$T/lord"
    lock_state
    patrol 00:00 288 144 reboot
    tally "途中から書ける+2 つ目が消える"
    each 2
    rm "$(sdir)"/told_*
    : > "$T/notices"
    : > "$T/lord"
    lock_state
    no_spare
    # 09:00 の回の後、12:00 に控えが書けるようになる
    patrol 00:00 288 144 mend
    tally "2 つとも使えず、途中から書ける"
    each 2
}

@test "上限: 写しの失敗と 25 日の知らせも、控えが書けない時に日の走りを繰り返して 1 通ずつ" {
    flags on off
    export SESSION_ARCHIVE_MOUNT="$T/not-mounted"
    mkdir -p "$(sdir)"
    : > "$(sdir)/lock"      # 錠の file が無いと、写しに入る前に止まる
    lock_state
    local i
    for i in 1 2 3 4 5; do run python3 "$SCRIPT" --daily; [[ "$output" != *Traceback* ]]; done
    chmod 700 "$(sdir)"
    echo "# 通の数 日の走り 5 回: 家老 失敗=$(count_of notices '保管に失敗') 25日=$(count_of notices '写せていない物が')" \
        "/ 殿 失敗=$(count_of lord '写しが失敗') 25日=$(count_of lord '写せていません')" >&3
    [ "$(count_of notices '保管に失敗')" -eq 1 ]
    [ "$(count_of lord '写しが失敗')" -eq 1 ]
    [ "$(count_of notices '写せていない物が')" -eq 1 ]
    [ "$(count_of lord '写せていません')" -eq 1 ]
}

@test "上限: 2 つとも使えなくても、日の走りの知らせは出る(刻で絞らない)" {
    flags on off
    export SESSION_ARCHIVE_MOUNT="$T/not-mounted"
    mkdir -p "$(sdir)"
    lock_state
    no_spare
    run python3 "$SCRIPT" --daily
    chmod 700 "$(sdir)"
    [ "$(count_of notices '保管に失敗')" -eq 1 ]
    [ "$(count_of lord '写しが失敗')" -eq 1 ]
}

@test "上限: 2 つ目が link・ほかの人に開ける dir・file が link の時は使わず、先に書かない" {
    both_stale
    lock_state
    mkdir -m 700 "$T/real"
    ln -s "$T/real" "$T/spare"
    patrol 12:00 3
    [ -z "$(ls -A "$T/real")" ]
    each 0
    rm "$T/spare"
    mkdir -m 755 "$T/spare"
    patrol 12:00 3
    [ -z "$(ls -A "$T/spare")" ]
    each 0
    chmod 700 "$T/spare"
    echo keep > "$T/target"
    ln -s "$T/target" "$T/spare/told_20260110"
    patrol 12:00 3
    [ "$(cat "$T/target")" = keep ]
    each 0
    rm "$T/spare/told_20260110"
    mkfifo "$T/spare/told_20260110"
    patrol 12:00 3
    chmod 700 "$(sdir)"
    each 0
}
