#!/usr/bin/env bats
# scripts/session_archive.py の試験。作り物の相手の根と置き場だけを使う(本物の会話の記録と D には触れない)。
# 一時の物は BATS_TEST_TMPDIR の中だけ(TMPDIR を作業の置き場へ向けて打つ)。

REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
SCRIPT="${SESSION_ARCHIVE_UNDER_TEST:-$REPO/scripts/session_archive.py}"

setup() {
    T="$BATS_TEST_TMPDIR"
    export SESSION_ARCHIVE_ROOT="$T/root" SESSION_ARCHIVE_SRC="$T/src" SESSION_ARCHIVE_DEST="$T/dest" \
        SESSION_ARCHIVE_NOTIFY="$T/notify" SESSION_ARCHIVE_NTFY="$T/ntfy" SESSION_ARCHIVE_SPARE="$T/spare"
    unset SESSION_ARCHIVE_SETTINGS SESSION_ARCHIVE_MOUNT SESSION_ARCHIVE_BATCH SESSION_ARCHIVE_TEST_FAULT
    mkdir -p "$T/root/config" "$T/src/proj-a/sub" "$T/src/proj-a/memory" "$T/src/proj-b"
    printf '#!/usr/bin/env bash\necho "$1" >> "%s/notices"\n' "$T" > "$T/notify"
    chmod +x "$T/notify"
    : > "$T/notices"
    # 殿への知らせの偽物。$T/ntfy_fail が在る間は送れない
    printf '#!/usr/bin/env bash\n[ -f "%s/ntfy_fail" ] && exit 1\necho "$1" >> "%s/lord"\n' "$T" "$T" > "$T/ntfy"
    chmod +x "$T/ntfy"
    : > "$T/lord"
    mk proj-a/s1.jsonl "one" 10
    mk proj-a/sub/s2.jsonl "two two" 12
    mk "proj-b/s 3.jsonl" "three" 8
    mk proj-a/memory/m.md "secret-memory" 40
    mk proj-b/new.jsonl "fresh" 1
    ln -s "$T/src/proj-a/s1.jsonl" "$T/src/proj-b/link.jsonl"
}

# mk <相対路> <中身> <何日前>
mk() { printf '%s\n' "$2" > "$T/src/$1"; touch -d "$3 days ago" "$T/src/$1"; }
snap() { (cd "$T/src" && find . -printf '%p %y %s %T@\n' | sort && find . -type f -print0 | sort -z | xargs -0 sha256sum); }
once() { run python3 "$SCRIPT" --once; }
manifests() { find "$T/dest" -name '*.manifest.tsv' | sort; }
finals() { find "$T/dest" -name '*.tar.zst' | sort; }
listed() { manifests | xargs -r cat | cut -f4 | sort | tr '\n' ','; }
notices() { wc -l < "$T/notices"; }
lord() { wc -l < "$T/lord"; }
flag() { printf 'features:\n  session_archive: %s\n' "$1" > "$T/root/config/settings.yaml"; }
state() { cat "$T/root/logs/session_archive/$1"; }
fault() { export SESSION_ARCHIVE_TEST_FAULT="$1,fast=1"; }
none() { ! grep -q "$@"; }

@test "写す: 新しい物も写す。memory と symlink は外す。元は刻も中身も数も変わらない" {
    snap > "$T/before"
    once
    [ "$status" -eq 0 ]
    [ "$(listed)" = "proj-a/s1.jsonl,proj-a/sub/s2.jsonl,proj-b/new.jsonl,proj-b/s 3.jsonl," ]
    [[ "$output" == *"result=ok"*"written_files=4"* ]]
    snap > "$T/after"
    cmp "$T/before" "$T/after"
    [ "$(notices)" -eq 0 ]
    none -e 'proj-' -e 'jsonl' <<< "$output"
}

@test "置き場と手元の台帳は持ち主だけが読める(0600)" {
    once
    for f in $(finals) $(manifests) "$T/root/logs/session_archive/ledger.tsv"; do
        [ "$(stat -c %a "$f")" = 600 ]
    done
}

@test "戻し方: 一覧から組を選び、1 つだけ空の場所へ取り出すと中身と刻が合う" {
    once
    local m a sum
    m="$(manifests | head -1)"; a="${m%.manifest.tsv}.tar.zst"
    mkdir "$T/restore"
    zstd -dc "$a" | tar -x -C "$T/restore" -- "proj-b/s 3.jsonl"
    cmp "$T/restore/proj-b/s 3.jsonl" "$T/src/proj-b/s 3.jsonl"
    sum="$(awk -F'\t' '$4=="proj-b/s 3.jsonl"{print $1}' "$m")"
    [ "$(sha256sum < "$T/restore/proj-b/s 3.jsonl" | cut -c1-64)" = "$sum" ]
    [ "$(find "$T/restore" -type f | wc -l)" -eq 1 ]
    [ "$(stat -c %Y "$T/restore/proj-b/s 3.jsonl")" = "$(stat -c %Y "$T/src/proj-b/s 3.jsonl")" ]
}

@test "増えた分だけ: 2 回目は何も足さない。変わった file は新しい版を足し、前の組は変えない" {
    once
    local first sum
    first="$(finals)"; sum="$(sha256sum "$first" | cut -c1-64)"
    once
    [[ "$output" == *"written_files=0"* ]]
    [ "$(finals | wc -l)" -eq 1 ]
    mk proj-a/s1.jsonl "one changed" 9
    sleep 1.1
    once
    [[ "$output" == *"written_files=1"* ]]
    [ "$(finals | wc -l)" -eq 2 ]
    [ "$(sha256sum "$first" | cut -c1-64)" = "$sum" ]
}

@test "初めの 1 回の一覧(同じ形)が D に在れば、そこから始める" {
    once
    local m
    m="$(manifests)"
    mv "$m" "$T/dest/sessions_20260101_000000.manifest.tsv"
    mv "${m%.manifest.tsv}.tar.zst" "$T/dest/sessions_20260101_000000.tar.zst"
    mv "$T/root/logs/session_archive/ledger.tsv" "$T/old-ledger"
    once
    [[ "$output" == *"written_files=0"* ]]
}

@test "固め物の無い一覧・一覧の無い固め物は「写せた」に数えない" {
    once
    local m
    m="$(manifests)"
    mv "${m%.manifest.tsv}.tar.zst" "$T/moved"
    sleep 1.1
    once
    [[ "$output" == *"written_files=4"* ]]
    for m in $(manifests); do mv "$m" "$m.off"; done
    sleep 1.1
    once
    [[ "$output" == *"written_files=4"* ]]
}

@test "途中の切れ: 2 組目で書き手が死んでも 1 組目は残り、次の回に続きから写す" {
    export SESSION_ARCHIVE_BATCH=1
    cat > "$T/notify-once" <<EOF
#!/usr/bin/env bash
exit 0
EOF
    # 1 組目は通し、2 組目で失敗させる(先に 2 組目の名を塞ぐ代わりに、2 組目の zstd を落とす)
    mkdir "$T/bin"
    cat > "$T/bin/zstd" <<EOF
#!/usr/bin/env bash
if [ "\$*" = "-q -T4 -c" ]; then
    echo x >> "$T/zcalls"
    if [ "\$(wc -l < "$T/zcalls")" -eq 2 ]; then head -c 10; cat >/dev/null; exit 1; fi
fi
exec /usr/bin/zstd "\$@"
EOF
    chmod +x "$T/bin/zstd"
    PATH="$T/bin:$PATH" once
    [ "$status" -eq 1 ]
    [ "$(finals | wc -l)" -eq 1 ]
    [ "$(manifests | wc -l)" -eq 1 ]
    [ "$(notices)" -eq 1 ]
    sleep 1.1
    once
    [ "$status" -eq 0 ]
    [[ "$output" == *"written_files=3"* ]]
    [[ "$output" == *"dest_partial_files=1"* ]]
}

@test "書き手が死ぬ: 本当の名は出来ず、写せたと記さない" {
    fault die_after_blocks=1
    once
    [ "$status" -eq 1 ]
    [ -z "$(finals)" ]
    [ -z "$(manifests)" ]
    [ ! -s "$T/root/logs/session_archive/ledger.tsv" ]
    [ "$(notices)" -eq 1 ]
}

@test "壊れた固め物: 1 bit 違えば照らしで失敗し、本当の名は出来ない" {
    fault corrupt=1
    snap > "$T/before"
    once
    [ "$status" -eq 1 ]
    [ -z "$(finals)" ]
    [ -z "$(manifests)" ]
    snap > "$T/after"
    cmp "$T/before" "$T/after"
}

@test "写しの欠け: 固め物に無い file が在れば失敗" {
    mkdir "$T/bin"
    cat > "$T/bin/zstd" <<EOF
#!/usr/bin/env bash
if [ "\$*" = "-q -dc" ]; then /usr/bin/zstd "\$@" | python3 -c '
import io, sys, tarfile
src = tarfile.open(fileobj=sys.stdin.buffer, mode="r|")
out = tarfile.open(fileobj=sys.stdout.buffer, mode="w|", format=tarfile.PAX_FORMAT)
for n, m in enumerate(src):
    data = src.extractfile(m).read()
    if n: out.addfile(m, io.BytesIO(data))
out.close()
'; exit 0; fi
exec /usr/bin/zstd "\$@"
EOF
    chmod +x "$T/bin/zstd"
    PATH="$T/bin:$PATH" once
    [ "$status" -eq 1 ]
    [[ "$output" == *"readback_mismatch"* ]]
    [ -z "$(finals)" ]
}

@test "写す間に中が書き換わった file は一覧に載せず、次の回に写す" {
    mkdir "$T/bin"
    cat > "$T/bin/zstd" <<EOF
#!/usr/bin/env bash
if [ "\$*" = "-q -T4 -c" ]; then
    cat > "$T/stream"
    echo ONE > "$T/src/proj-a/s1.jsonl"
    touch -d "9 days ago" "$T/src/proj-a/s1.jsonl"
    exec /usr/bin/zstd "\$@" < "$T/stream"
fi
exec /usr/bin/zstd "\$@"
EOF
    chmod +x "$T/bin/zstd"
    PATH="$T/bin:$PATH" once
    [ "$status" -eq 0 ]
    [[ "$output" == *"written_files=3"*"changed_or_vanished=1"* ]]
    [ "$(listed)" = "proj-a/sub/s2.jsonl,proj-b/new.jsonl,proj-b/s 3.jsonl," ]
    sleep 1.1
    once
    [[ "$output" == *"written_files=1"* ]]
}

@test "消えた file は飛ばし、途中で縮んだ file は印が付く" {
    run python3 - "$SCRIPT" "$T" <<'EOF'
import importlib.util, io, os, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
T = sys.argv[2]
r = sa.ExactReader(io.BytesIO(b"ab"), 5)
assert r.read() == b"ab\0\0\0" and r.short
os.mkdir(T + "/w")
items = [sa.Item("gone", T + "/nothing", 1, 1), sa.Item("s1", T + "/src/proj-a/s1.jsonl", 4, 1)]
written, vanished, unread = sa.write_archive(items, T + "/w/x.partial")
assert vanished == 1 and list(written) == ["s1"] and not unread, (written, vanished, unread)
print("ok")
EOF
    [ "$status" -eq 0 ]
}

@test "D が繋がっていない: 失敗・知らせは同じ訳で 1 日 1 度・写せたと記さない" {
    export SESSION_ARCHIVE_MOUNT="$T/src"
    once
    [ "$status" -eq 1 ]
    [[ "$output" == *"dest_not_mounted"* ]]
    once
    [ "$(notices)" -eq 1 ]
    [ ! -e "$T/dest" ]
}

@test "空きが足りない: 書き始めずに失敗" {
    fault no_space=1
    once
    [ "$status" -eq 1 ]
    [[ "$output" == *"no_space"* ]]
    [ -z "$(ls -A "$T/dest")" ]
}

@test "ENOMEM: 書き・fsync・読みの数回の失敗は、待って同じ塊を書き直し、中身が合う" {
    for f in pwrite_enomem=3 fsync_enomem=2 pread_enomem=2; do
        export SESSION_ARCHIVE_DEST="$T/dest-$f"
        fault "$f"
        run python3 "$SCRIPT" --once
        [ "$status" -eq 0 ]
        [[ "$output" == *"result=ok"*"written_files=4"* ]]
        [[ "$output" == *"_retries="[1-9]* ]]
    done
}

@test "ENOMEM がずっと続く・ENOSPC: 失敗し、本当の名は出来ない(ENOSPC はやり直さない)" {
    for f in pwrite_enomem=-1 fsync_enomem=-1 pread_enomem=-1 pwrite_enospc=1; do
        export SESSION_ARCHIVE_DEST="$T/dest-$f"
        fault "$f"
        run python3 "$SCRIPT" --once
        [ "$status" -eq 1 ]
        [ -z "$(find "$SESSION_ARCHIVE_DEST" -name '*.tar.zst' -o -name '*.manifest.tsv')" ]
    done
    [[ "$output" == *"write_retries=0"* ]]
}

@test "25 日を過ぎて写せていない物: 件数と大きさを 1 通。同じ中身は繰り返さず、増えたらまた 1 通" {
    export SESSION_ARCHIVE_MOUNT="$T/src"
    mk proj-a/old.jsonl "old" 26
    mk proj-a/not-yet.jsonl "nine" 24
    once
    once
    [ "$(grep -c '25 日を過ぎて' "$T/notices")" -eq 1 ]
    grep -q '1 件' "$T/notices"
    mk proj-b/old2.jsonl "old2" 27
    once
    [ "$(grep -c '25 日を過ぎて' "$T/notices")" -eq 2 ]
    grep -q '2 件' "$T/notices"
    none -e 'jsonl' -e 'proj-' "$T/notices"
}

@test "25 日を過ぎた物も写せれば知らせない" {
    mk proj-a/old.jsonl "old" 26
    once
    [ "$status" -eq 0 ]
    [ "$(notices)" -eq 0 ]
}

@test "旗: --daily は on の時だけ。off・欄なし・知らない値・file なしは何も書かない" {
    for v in off ON yes dry-run; do
        printf 'features:\n  session_archive: %s\n' "$v" > "$T/root/config/settings.yaml"
        run python3 "$SCRIPT" --daily
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
    printf 'features:\n  x: on\n' > "$T/root/config/settings.yaml"
    run python3 "$SCRIPT" --daily
    mv "$T/root/config/settings.yaml" "$T/s"
    run python3 "$SCRIPT" --daily
    [ ! -e "$T/dest" ]
    [ ! -e "$T/root/logs" ]
    printf 'features:\n  session_archive: on  # c\n' > "$T/root/config/settings.yaml"
    run python3 "$SCRIPT" --daily
    [ "$status" -eq 0 ]
    [ "$(finals | wc -l)" -eq 1 ]
}

@test "--dry-run: 件数と大きさだけ。何も書かない" {
    run python3 "$SCRIPT" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"target_files=4 "* ]]
    [[ "$output" == *"not_yet_archived_files=4 "* ]]
    [ ! -e "$T/dest" ]
    [ ! -e "$T/root/logs" ]
    none -e 'proj-' -e 'jsonl' <<< "$output"
}

@test "別の回が走っていれば何もしない・使い方の誤りは 2" {
    mkdir -p "$T/root/logs/session_archive"
    exec 7>"$T/root/logs/session_archive/lock"
    flock -n 7
    once
    exec 7>&-
    [ "$status" -eq 3 ]
    [ ! -e "$T/dest" ]
    run python3 "$SCRIPT" --apply
    [ "$status" -eq 2 ]
}

# 呼ぶ所の試験で使う偽の道具(python)。呼ばれた引数を sd_calls に足す
fake_tool() {
    printf 'import sys\nopen("%s/sd_calls", "a").write(" ".join(sys.argv[1:]) + "\\n")\n' "$T" > "$T/sa"
}
waited() { local i; for i in $(seq 50); do [ -s "$1" ] && return 0; sleep 0.1; done; return 1; }

@test "呼ぶ所: schedule-daily は日に 1 度、時刻の後に --daily で呼ぶ" {
    fake_tool
    export SCHEDULE_DAILY_STATE="$T/sd" SCHEDULE_DAILY_SESSION_ARCHIVE="$T/sa" \
        SCHEDULE_DAILY_TIMES=/bin/false SCHEDULE_DAILY_READER=/nonexistent SCHEDULE_DAILY_NTFY="$T/notify" \
        SCHEDULE_DAILY_WORKTREE_GC=/nonexistent SCHEDULE_DAILY_VOLUME_ALERT=/nonexistent \
        SCHEDULE_DAILY_IMAGE_WATCH=/nonexistent SCHEDULE_DAILY_TEST_DUTY=/nonexistent \
        SCHEDULE_DAILY_TOTAL_CAP=/nonexistent SCHEDULE_DAILY_TASK_GC=/nonexistent SCHEDULE_DAILY_WORK_GC=/nonexistent \
        SCHEDULE_DAILY_STORAGE_NOTICE=/nonexistent SCHEDULE_DAILY_USAGE=/nonexistent \
        SCHEDULE_DAILY_TMP_CLEAN=/nonexistent SCHEDULE_DAILY_DOCKER_GC=/nonexistent \
        SCHEDULE_DAILY_DARK_WATCH=/nonexistent SCHEDULE_DAILY_ADVISORY_WATCH=/nonexistent \
        SCHEDULE_DAILY_SETTINGS="$T/root/config/settings.yaml"
    SCHEDULE_DAILY_NOW="2026-01-01 07:00" bash "$REPO/scripts/factory/schedule-daily" --tick
    [ ! -e "$T/sd_calls" ]
    SCHEDULE_DAILY_NOW="2026-01-01 08:00" bash "$REPO/scripts/factory/schedule-daily" --tick
    SCHEDULE_DAILY_NOW="2026-01-01 09:00" bash "$REPO/scripts/factory/schedule-daily" --tick
    waited "$T/sd_calls"
    sleep 0.5
    [ "$(cat "$T/sd_calls")" = "--daily" ]
}

@test "呼ぶ所: schedule-guard は見るたびに --check-stale を聞く。起こしたての常駐の追いかけの間は聞かない" {
    fake_tool
    export SCHEDULE_DAILY_STATE="$T/sd" SCHEDULE_DAILY_SESSION_ARCHIVE="$T/sa" SCHEDULE_DAILY_TIMES=/bin/false \
        SCHEDULE_GUARD_NTFY=/bin/true SCHEDULE_DAILY_SETTINGS="$T/root/config/settings.yaml"
    # 片づけの見張りは本物を呼ばない
    export SCHEDULE_DAILY_JOB_WATCH="$T/no-such-job-watch"
    # 走りの刻(07:30)と追いかけの間より後の刻で聞く
    export SCHEDULE_DAILY_NOW="2026-01-01 12:00"
    mkdir -p "$T/sd"
    # 常駐が死んでいる時: 聞く
    bash "$REPO/scripts/factory/schedule-guard" --check
    [ "$(cat "$T/sd_calls")" = "--check-stale" ]
    # 起こしたての常駐が生きている時: 聞かない
    bash -c 'exec -a schedule-daily-fake sleep 5' 3>&- &
    echo $! > "$T/sd/loop.pid"
    sleep 0.3
    SCHEDULE_GUARD_CATCHUP_SEC=1200 bash "$REPO/scripts/factory/schedule-guard" --check
    [ "$(wc -l < "$T/sd_calls")" -eq 1 ]
    SCHEDULE_GUARD_CATCHUP_SEC=0 bash "$REPO/scripts/factory/schedule-guard" --check
    [ "$(wc -l < "$T/sd_calls")" -eq 2 ]
    # 常駐が生きていて、今日の写しの番がまだ来ていない刻: 聞かない
    SCHEDULE_DAILY_NOW="2026-01-01 07:29" SCHEDULE_GUARD_CATCHUP_SEC=0 \
        bash "$REPO/scripts/factory/schedule-guard" --check
    [ "$(wc -l < "$T/sd_calls")" -eq 2 ]
    SCHEDULE_DAILY_NOW="2026-01-01 07:30" SCHEDULE_GUARD_CATCHUP_SEC=0 \
        bash "$REPO/scripts/factory/schedule-guard" --check
    [ "$(wc -l < "$T/sd_calls")" -eq 3 ]
    wait
}

# 陣を 30 時間 落とした後に起こす。起こした刻から 13:00 まで 5 分ごとに schedule-guard を打ち、途絶えの知らせが
# 最初に出た刻を答える(出なければ none)。$2=ok なら、今日の写しは 07:30 と起こした刻の遅い方で成功する。
first_stale_notice() {
    local start="$1" copy="$2" m begin runs root="$T/camp.${1/:/}.$2"
    mkdir -p "$root/config" "$root/logs/session_archive" "$root/sd"
    printf 'features:\n  session_archive: on\n' > "$root/config/settings.yaml"
    hours_ago 30 > "$root/logs/session_archive/on_since"
    hours_ago 30 > "$root/logs/session_archive/last_ok"
    : > "$T/lord"
    begin=$((10#${start%:*} * 60 + 10#${start#*:}))
    runs=$((begin > 450 ? begin : 450))
    : > "$root/alive"
    bash -c 'exec -a schedule-daily-fake bash -c "while [ -e \"$1\" ]; do sleep 0.2; done"' _ "$root/alive" 3>&- &
    echo $! > "$root/sd/loop.pid"
    sleep 0.3
    local got=none
    for ((m = begin; m <= 780; m += 5)); do
        if [ "$copy" = ok ] && [ "$m" -ge "$runs" ]; then date +%s > "$root/logs/session_archive/last_ok"; fi
        touch -d "@$(($(date +%s) - (m - begin) * 60 - 1))" "$root/sd/loop.pid"
        SESSION_ARCHIVE_ROOT="$root" SESSION_ARCHIVE_SPARE="$root/spare" SCHEDULE_DAILY_STATE="$root/sd" \
            SCHEDULE_DAILY_SETTINGS="$root/config/settings.yaml" \
            SCHEDULE_DAILY_NOW="$(printf '2026-01-01 %02d:%02d' $((m / 60)) $((m % 60)))" \
            bash "$REPO/scripts/factory/schedule-guard" --check
        if [ -s "$T/lord" ]; then got="$(printf '%02d:%02d' $((m / 60)) $((m % 60)))"; break; fi
    done
    mv "$root/alive" "$root/done"
    wait
    echo "$got"
}

@test "長く落ちた後に起こす: 今日の写しが走れば知らせず、走らなければ走りの刻の後にその日のうちに知らせる" {
    export SCHEDULE_DAILY_SESSION_ARCHIVE="$SCRIPT" SCHEDULE_DAILY_TIMES=/bin/false SCHEDULE_GUARD_NTFY=/bin/true \
        SCHEDULE_DAILY_JOB_WATCH="$T/no-such-job-watch"
    local start want got_ok got_ng
    for start in 06:10=07:50 07:29=07:54 07:35=07:55 12:00=12:20; do
        want="${start#*=}"; start="${start%=*}"
        got_ok="$(first_stale_notice "$start" ok)"
        got_ng="$(first_stale_notice "$start" ng)"
        echo "start=$start copy-ok=$got_ok copy-ng=$got_ng" >&3
        [ "$got_ok" = none ]
        [ "$got_ng" = "$want" ]
    done
}

@test "常駐が死んでいれば、走りの刻の前でも途絶えを知らせる" {
    export SCHEDULE_DAILY_SESSION_ARCHIVE="$SCRIPT" SCHEDULE_DAILY_TIMES=/bin/false SCHEDULE_GUARD_NTFY=/bin/true \
        SCHEDULE_DAILY_JOB_WATCH="$T/no-such-job-watch" SCHEDULE_DAILY_STATE="$T/sd" \
        SCHEDULE_DAILY_SETTINGS="$T/root/config/settings.yaml" SCHEDULE_DAILY_NOW="2026-01-01 06:00"
    flag on
    mkdir -p "$T/root/logs/session_archive" "$T/sd"
    hours_ago 30 > "$T/root/logs/session_archive/on_since"
    bash "$REPO/scripts/factory/schedule-guard" --check
    [ "$(lord)" -eq 1 ]
}

@test "毎日の写し: 書き足されている途中の file は、開いた時の大きさまでを写し、次の回に増えた版を写す" {
    mkdir "$T/bin"
    cat > "$T/bin/zstd" <<EOF
#!/usr/bin/env bash
if [ "\$*" = "-q -T4 -c" ] && [ ! -e "$T/appended" ]; then
    cat > "$T/stream"
    echo more >> "$T/src/proj-a/s1.jsonl"
    : > "$T/appended"
    exec /usr/bin/zstd "\$@" < "$T/stream"
fi
exec /usr/bin/zstd "\$@"
EOF
    chmod +x "$T/bin/zstd"
    PATH="$T/bin:$PATH" once
    [ "$status" -eq 0 ]
    [[ "$output" == *"written_files=4"*"changed_or_vanished=0"* ]]
    local first second
    first="$(finals)"
    [ "$(zstd -dc "$first" | tar -xO -- proj-a/s1.jsonl)" = "one" ]
    sleep 1.1
    once
    [[ "$output" == *"written_files=1"* ]]
    second="$(finals | grep -vx "$first")"
    [ "$(zstd -dc "$second" | tar -xO -- proj-a/s1.jsonl)" = "$(printf 'one\nmore')" ]
}

@test "失敗の知らせ: 家老と殿へ 1 通ずつ。同じ訳は 1 日 1 度。殿への字は平易で名を出さない" {
    export SESSION_ARCHIVE_MOUNT="$T/src"
    once
    once
    [ "$(notices)" -eq 1 ]
    [ "$(lord)" -eq 1 ]
    grep -q 'D ドライブが見えません' "$T/lord"
    none -e 'proj-' -e 'jsonl' -e 'dest_not_mounted' "$T/lord"
    # 訳が変われば別の 1 通。前の訳に戻っても重ねない
    unset SESSION_ARCHIVE_MOUNT
    fault no_space=-1
    once
    once
    [ "$(lord)" -eq 2 ]
    grep -q '空きが足りません' "$T/lord"
    unset SESSION_ARCHIVE_TEST_FAULT
    export SESSION_ARCHIVE_MOUNT="$T/src"
    once
    [ "$(lord)" -eq 2 ]
    [ "$(notices)" -eq 2 ]
}

@test "失敗の知らせ: 殿へ送れなければ次の回に送り直す(家老へは重ねない)" {
    export SESSION_ARCHIVE_MOUNT="$T/src"
    : > "$T/ntfy_fail"
    once
    [ "$(lord)" -eq 0 ]
    mv "$T/ntfy_fail" "$T/ntfy_ok"
    once
    [ "$(lord)" -eq 1 ]
    [ "$(notices)" -eq 1 ]
}

@test "時間切れ(SIGTERM)で切られた時も失敗として知らせる" {
    run python3 - "$SCRIPT" <<'PY'
import importlib.util, signal, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
sa.readable = lambda item: signal.raise_signal(signal.SIGTERM)
sys.exit(sa.main(["--once"]))
PY
    [ "$status" -eq 1 ]
    [[ "$output" == *"reason=terminated"* ]]
    [ "$(notices)" -eq 1 ]
    grep -q '打ち切られました' "$T/lord"
}

@test "想定外の誤りも知らせる(traceback は出さない)" {
    SESSION_ARCHIVE_BATCH=abc once
    [ "$status" -eq 1 ]
    [[ "$output" == *"reason=ValueError"* ]]
    [[ "$output" != *Traceback* ]]
    [ "$(lord)" -eq 1 ]
}

@test "最後の成功の刻: 成功した時だけ記す" {
    fault no_space=1
    once
    [ ! -e "$T/root/logs/session_archive/last_ok" ]
    unset SESSION_ARCHIVE_TEST_FAULT
    once
    [ "$status" -eq 0 ]
    [ $(( $(date +%s) - $(state last_ok) )) -lt 60 ]
}

check_stale() { run python3 "$SCRIPT" --check-stale; [ "$status" -eq 0 ]; }
hours_ago() { echo $(( $(date +%s) - $1 * 3600 )); }

@test "走らなかった: 旗が off なら何も書かず知らせない。on を見た刻は消す" {
    check_stale
    [ ! -e "$T/root/logs" ]
    flag on
    check_stale
    [ -s "$T/root/logs/session_archive/on_since" ]
    flag off
    check_stale
    [ ! -e "$T/root/logs/session_archive/on_since" ]
    [ "$(lord)" -eq 0 ]
    [ "$(notices)" -eq 0 ]
}

@test "走らなかった: on にした直後は知らせない。成功の無いまま 26 時間を超えれば家老と殿へ 1 日 1 度" {
    flag on
    check_stale
    [ "$(lord)" -eq 0 ]
    hours_ago 25 > "$T/root/logs/session_archive/on_since"
    check_stale
    [ "$(lord)" -eq 0 ]
    hours_ago 27 > "$T/root/logs/session_archive/on_since"
    check_stale
    check_stale
    [ "$(lord)" -eq 1 ]
    [ "$(notices)" -eq 1 ]
    grep -q 'まだ 1 度もありません' "$T/lord"
}

@test "走らなかった: 最後の成功が 26 時間より前なら知らせ、写しに成功すれば止む" {
    flag on
    check_stale
    hours_ago 100 > "$T/root/logs/session_archive/on_since"
    hours_ago 27 > "$T/root/logs/session_archive/last_ok"
    check_stale
    [ "$(lord)" -eq 1 ]
    once
    echo 2000-01-01 > "$T/root/logs/session_archive/told_stale_lord"
    check_stale
    [ "$(lord)" -eq 1 ]
}

# ---- 読めない file と dir(軍師 qc_541k の K2) --------------------------------

teardown() {
    # 読めなくした物を戻す(bats が一時の置き場を片づけられるように)
    [ -d "$BATS_TEST_TMPDIR/src" ] && find "$BATS_TEST_TMPDIR/src" ! -type l ! -perm -u+rx -exec chmod u+rwx {} \;
    true
}

deny() { chmod 000 "$T/src/$1"; ! cat "$T/src/$1" > /dev/null 2>&1; }
ledger() { cut -f4 "$T/root/logs/session_archive/ledger.tsv" | sort | tr '\n' ','; }
dest_files() { find "$T/dest" -type f | wc -l; }

# 元の file のうち 1 つを読む時だけ、EIO などにして --once を打つ。fail <相対路> <errno の名> <open|read>
fail() {
    run python3 - "$SCRIPT" "$T/src/$1" "$2" "$3" <<'PY'
import builtins, errno, importlib.util, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
target, code, at = sys.argv[2], getattr(errno, sys.argv[3]), sys.argv[4]
opens = []

class Broken:
    """開けるが読むと誤りになる file。"""
    def __init__(self, f): self.f = f
    def read(self, n=-1): raise OSError(code, "injected")
    def fileno(self): return self.f.fileno()
    def close(self): self.f.close()
    def __enter__(self): return self
    def __exit__(self, *a): self.f.close()

def fake(path, *a, **k):
    if path != target:
        return builtins.open(path, *a, **k)
    opens.append(1)
    if len(opens) == 1:     # D へ書く前の確かめは通す
        return builtins.open(path, *a, **k)
    if at == "open": raise OSError(code, "injected")
    return Broken(builtins.open(path, *a, **k))

sa.open = fake
sys.exit(sa.main(["--once"]))
PY
}

@test "読めない file が 1 つ: ほかの 5 件は写し、その 1 つは数だけ出して台帳に入れない(軍師の再現)" {
    mk proj-a/s4.jsonl "four" 11
    mk proj-b/s5.jsonl "five" 13
    deny proj-a/s4.jsonl
    once
    [ "$status" -eq 0 ]
    [[ "$output" == *"result=ok"*"written_files=5"*"unreadable_files=1 unreadable_dirs=0"* ]]
    [ "$(listed)" = "proj-a/s1.jsonl,proj-a/sub/s2.jsonl,proj-b/new.jsonl,proj-b/s 3.jsonl,proj-b/s5.jsonl," ]
    [ "$(ledger)" = "proj-a/s1.jsonl,proj-a/sub/s2.jsonl,proj-b/new.jsonl,proj-b/s 3.jsonl,proj-b/s5.jsonl," ]
    [ "$(notices)" -eq 1 ]
    grep -q '読めない file が 1 件・dir が 0 件' "$T/notices"
    grep -q '次の手' "$T/notices"
    none -e 'proj-' -e 'jsonl' <<< "$output"
    none -e 'proj-' -e 'jsonl' -e 's4' "$T/notices"
}

@test "読めない file: 次の回にもう 1 度試し、読めれば写す" {
    deny proj-a/s1.jsonl
    once
    [[ "$output" == *"written_files=3"*"unreadable_files=1"* ]]
    sleep 1.1
    once
    [ "$status" -eq 0 ]
    [[ "$output" == *"written_files=0"*"unreadable_files=1"* ]]
    chmod 600 "$T/src/proj-a/s1.jsonl"
    sleep 1.1
    once
    [[ "$output" == *"written_files=1"*"unreadable_files=0"* ]]
    [ "$(listed)" = "proj-a/s1.jsonl,proj-a/sub/s2.jsonl,proj-b/new.jsonl,proj-b/s 3.jsonl," ]
}

@test "読めない file の知らせ: 同じ日は 1 度。日が変わればまた 1 度" {
    deny proj-a/s1.jsonl
    once
    once
    [ "$(grep -c '読めない file' "$T/notices")" -eq 1 ]
    echo 2000-01-01 > "$T/root/logs/session_archive/told_unreadable_karo"
    once
    [ "$(grep -c '読めない file' "$T/notices")" -eq 2 ]
}

@test "読めない file だけが残る日は、D に空の組も作りかけも足さない" {
    deny proj-a/s1.jsonl
    once
    local n; n="$(dest_files)"
    sleep 1.1
    once
    sleep 1.1
    once
    [ "$status" -eq 0 ]
    [ "$(dest_files)" -eq "$n" ]
}

@test "読めない file が 25 日を過ぎれば、写せていない物の知らせに載る" {
    mk proj-a/old.jsonl "old" 26
    deny proj-a/old.jsonl
    once
    [ "$status" -eq 0 ]
    grep -q '25 日を過ぎて写せていない物が 1 件' "$T/notices"
    [[ "$(ledger)" != *old.jsonl* ]]
    none -e 'proj-' -e 'jsonl' "$T/notices"
}

@test "読みの途中の EIO: 残りは 0 で埋めて大きさを合わせ、印を付ける" {
    run python3 - "$SCRIPT" <<'PY'
import errno, importlib.util, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
class Half:
    n = 0
    def read(self, n):
        self.n += 1
        if self.n > 1: raise OSError(errno.EIO, "injected")
        return b"ab"
r = sa.ExactReader(Half(), 5)
assert r.read(2) == b"ab" and not r.broken
assert r.read(2) == b"\0\0" and r.broken and r.short
assert r.read(2) == b"\0" and r.f.n == 2
print("ok")
PY
    [ "$status" -eq 0 ]
}

@test "途中で読めなくなる file と開けなくなる file(EIO): その 1 つだけを次の回へ回し、ほかは写す" {
    for at in read open; do
        export SESSION_ARCHIVE_ROOT="$T/root-$at" SESSION_ARCHIVE_DEST="$T/dest-$at"
        mkdir -p "$T/root-$at"
        fail proj-a/sub/s2.jsonl EIO "$at"
        [ "$status" -eq 0 ]
        [[ "$output" == *"result=ok"*"written_files=3"*"changed_or_vanished=0"*"unreadable_files=1"* ]]
        [ "$(cut -f4 "$T"/dest-$at/*.manifest.tsv | sort | tr '\n' ',')" = "proj-a/s1.jsonl,proj-b/new.jsonl,proj-b/s 3.jsonl," ]
        none 's2.jsonl' "$T/root-$at/logs/session_archive/ledger.tsv"
    done
}

@test "記憶や開ける数の不足(ENOMEM・EMFILE)は飛ばさず、全部を失敗にする" {
    for c in ENOMEM EMFILE; do
        for at in read open; do
            export SESSION_ARCHIVE_ROOT="$T/root-$c-$at" SESSION_ARCHIVE_DEST="$T/dest-$c-$at"
            mkdir -p "$T/root-$c-$at"
            fail proj-a/sub/s2.jsonl "$c" "$at"
            [ "$status" -eq 1 ]
            [[ "$output" == *"result=failed"* ]]
            [ -z "$(find "$SESSION_ARCHIVE_DEST" -name '*.tar.zst' -o -name '*.manifest.tsv')" ]
        done
    done
}

@test "読めない dir: その dir だけを飛ばして数え、ほかは写す。直れば次の回に写す" {
    chmod 000 "$T/src/proj-a/sub"
    once
    [ "$status" -eq 0 ]
    [[ "$output" == *"written_files=3"*"unreadable_files=0 unreadable_dirs=1"* ]]
    [ "$(listed)" = "proj-a/s1.jsonl,proj-b/new.jsonl,proj-b/s 3.jsonl," ]
    grep -q 'file が 0 件・dir が 1 件' "$T/notices"
    chmod 700 "$T/src/proj-a/sub"
    sleep 1.1
    once
    [[ "$output" == *"written_files=1"*"unreadable_dirs=0"* ]]
}

@test "中に入れない dir(名は並ぶ): 中の file を数えて飛ばし、ほかは写す" {
    chmod 600 "$T/src/proj-a/sub"
    once
    [ "$status" -eq 0 ]
    [[ "$output" == *"written_files=3"*"unreadable_files=1 unreadable_dirs=0"* ]]
}

@test "相手の根が読めなければ失敗(空の相手として済ませない)" {
    chmod 000 "$T/src"
    once
    [ "$status" -eq 1 ]
    [[ "$output" == *"src_unreadable"* ]]
}

@test "読めない物が在っても --dry-run は数えるだけで何も書かない" {
    deny proj-a/s1.jsonl
    chmod 000 "$T/src/proj-a/sub"
    run python3 "$SCRIPT" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"unreadable_files=1 unreadable_dirs=1"* ]]
    [ ! -e "$T/dest" ]
    [ ! -e "$T/root/logs" ]
    [ "$(notices)" -eq 0 ]
}

@test "毎日の写し: 並べた後で書き足された file は、写した時の大きさと刻で台帳に入り、次の回に重ねて写さない" {
    run python3 - "$SCRIPT" "$T/src/proj-a/s1.jsonl" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("sa", sys.argv[1]); sa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sa)
real, target = sa.readable, sys.argv[2]
def grow(item):
    if item.abs == target:
        with open(target, "a") as f:
            f.write("more\n")
    return real(item)
sa.readable = grow
sys.exit(sa.main(["--once"]))
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *"written_files=4"*"changed_or_vanished=0"* ]]
    [ "$(manifests | xargs cat | awk -F'\t' '$4=="proj-a/s1.jsonl"{print $2}')" = "$(stat -c %s "$T/src/proj-a/s1.jsonl")" ]
    sleep 1.1
    once
    [[ "$output" == *"written_files=0"* ]]
}
