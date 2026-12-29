#!/usr/bin/env bats
# scripts/job_watch.py の試験。作り物の台帳・記録・旗と、偽の inbox と ntfy だけを使う(本物へは何も送らない)。

REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
SCRIPT="${JOB_WATCH_UNDER_TEST:-$REPO/scripts/job_watch.py}"

setup() {
    export TZ=Asia/Tokyo
    T="$BATS_TEST_TMPDIR"
    export JOB_WATCH_ROOT="$T/root" JOB_WATCH_CATALOG="$T/jobs.yaml" JOB_WATCH_SETTINGS="$T/settings.yaml" \
        JOB_WATCH_NOTIFY="$T/notify" JOB_WATCH_NTFY="$T/ntfy" JOB_WATCH_SCHEDULE_STATE="$T/sd" \
        NOTICE_CAP_SPARE="$T/spare"
    mkdir -p "$T/root/logs" "$T/sd"
    printf '#!/usr/bin/env bash\n[ -f "%s/karo_fail" ] && exit 1\nprintf "%%s\\n----\\n" "$1" >> "%s/karo"\n' "$T" "$T" > "$T/notify"
    printf '#!/usr/bin/env bash\n[ -f "%s/ntfy_fail" ] && exit 1\nprintf "%%s\\n----\\n" "$1" >> "%s/lord"\n' "$T" "$T" > "$T/ntfy"
    chmod +x "$T/notify" "$T/ntfy"
    : > "$T/karo"
    : > "$T/lord"
    settings job_watch on alpha on
    NOW="2026-01-10 10:00"
}

# settings <名> <値> ...
settings() {
    { echo "features:"; while [ $# -ge 2 ]; do printf '  %s: %s  # c\n' "$1" "$2"; shift 2; done; } > "$T/settings.yaml"
}
ep() { date -d "$1" +%s; }
# catalog <job の行...>(1 件分の YAML の欄を並べる。"- " で始まる行が新しい件)
catalog() { { echo "jobs:"; printf '  %s\n' "$@"; } > "$T/jobs.yaml"; }
alpha() {
    catalog "- name: alpha" "  title: 甲の片づけ" "  flag: alpha" "  on_date: 2026-01-05" "  every_hours: 24" \
        "  grace_hours: 2" "  evidence: {kind: log, path: logs/a.log, pattern: '^(?P<time>\\S+) done rc=(?P<rc>\\d+)$', skip_rc: [3]}" "$@"
}
ran() { printf '%s+0900 done rc=%s\n' "$(date -d "$1" +%Y-%m-%dT%H:%M:%S)" "${2:-0}" >> "$T/root/logs/a.log"; }
# up <起きた刻> <直近の tick> [on を見た刻]: 陣が動いていた区間を作る
up() {
    mkdir -p "$T/root/logs/job_watch"
    printf '{"up": [[%s, %s]], "on_since": {"alpha": %s}, "sent": {}, "eval_day": ""}\n' \
        "$(ep "$1")" "$(ep "$2")" "$(ep "${3:-$1}")" > "$T/root/logs/job_watch/state.json"
}
tick() { JOB_WATCH_NOW="$(ep "$NOW")" run python3 "$SCRIPT" --tick; [ "$status" -eq 0 ]; }
# 起きて長く経った陣で 1 度見る
look() { [ -f "$T/root/logs/job_watch/state.json" ] || up "2026-01-07 00:00" "2026-01-10 09:55"; tick; }
next() { # 次の見回り(日を進め、区間をつなぐ)
    NOW="$1"
    python3 - "$T/root/logs/job_watch/state.json" "$(ep "$NOW")" <<'PY'
import json, sys
p, now = sys.argv[1], int(sys.argv[2])
s = json.load(open(p))
s["up"][-1][1] = now - 300
json.dump(s, open(p, "w"))
PY
    tick
}
count() { grep -c '^----$' "$T/$1" || true; }
report() { cat "$T/root/logs/job_watch/report.txt"; }
kinds() { grep -v '^#' "$T/root/logs/job_watch/report.txt" | cut -f1,2 | tr '\t\n' ':,'; }

# ---- a: on の日 ----------------------------------------------------------------

@test "a: on の日を過ぎても on でなければ家老と殿へ 1 通ずつ。訳の欄が在れば付く" {
    settings job_watch on alpha off
    alpha "  delay_reason: 点検が終わっていない"
    look
    [ "$(kinds)" = "a:alpha," ]
    [ "$(count karo)" -eq 1 ]
    [ "$(count lord)" -eq 1 ]
    grep -q '甲の片づけ: 働かせる予定の日(01-05)を過ぎましたが' "$T/lord"
    grep -q '訳: 点検が終わっていない' "$T/lord"
    grep -q 'お願いすることはありません' "$T/lord"
}

@test "a: on の日の当日は何も出ない。翌日から出る" {
    settings job_watch on alpha off
    alpha
    NOW="2026-01-05 10:00"; up "2026-01-05 00:00" "2026-01-05 09:55"; tick
    [ "$(count lord)" -eq 0 ]
    next "2026-01-06 10:00"
    [ "$(count lord)" -eq 1 ]
}

@test "a: 一覧だけの形の日を過ぎて旗が off なら出る。dry-run なら出ない" {
    settings job_watch on alpha off
    catalog "- name: alpha" "  title: 甲" "  flag: alpha" "  list_date: 2026-01-05" "  on_date: 2026-02-01"
    look
    [ "$(kinds)" = "a:alpha," ]
    settings job_watch on alpha dry-run
    rm_state; look
    [ "$(report | tail -1)" = "何もありません" ]
}
rm_state() { mv "$T/root/logs/job_watch/state.json" "$T/old_state.$RANDOM"; }

# ---- b: 走っていない -------------------------------------------------------------

@test "b: on なのに間隔と猶予を過ぎて成功が無ければ出る。間に合っていれば出ない" {
    alpha
    ran "2026-01-09 09:00"   # 25 時間前
    look
    [ "$(count lord)" -eq 0 ]
    rm_state
    : > "$T/root/logs/a.log"; ran "2026-01-09 06:00"   # 28 時間前
    look
    [ "$(kinds)" = "b:alpha," ]
    grep -q '予定どおりに走っていません(最後の成功: 01-09 06:00)' "$T/lord"
}

@test "b: 陣が落ちていた時間は数えない" {
    alpha
    ran "2026-01-07 07:30"   # 時計では 3 日前
    # 01-07 07:00〜12:00 に動き、落ちて、01-10 の朝に起きた(動いていたのは 4.5 時間 + 2 時間)
    mkdir -p "$T/root/logs/job_watch"
    printf '{"up": [[%s, %s], [%s, %s]], "on_since": {"alpha": %s}, "sent": {}, "eval_day": ""}\n' \
        "$(ep '2026-01-07 07:00')" "$(ep '2026-01-07 12:00')" "$(ep '2026-01-10 08:00')" "$(ep '2026-01-10 09:55')" \
        "$(ep '2026-01-01 00:00')" > "$T/root/logs/job_watch/state.json"
    tick
    [ "$(count lord)" -eq 0 ]
    [ "$(report | tail -1)" = "何もありません" ]
}

@test "b: 猶予は走る間隔に足す(猶予が長い仕組みは、その分 待つ)" {
    alpha "  grace_hours: 6"
    ran "2026-01-09 05:00"   # 29 時間前(24 + 6 の内)
    look
    [ "$(count lord)" -eq 0 ]
    next "2026-01-11 10:00"
    [ "$(count lord)" -eq 1 ]
}

@test "b: 毎朝起こす陣でも、猶予が長い仕組みの遅れは拾う" {
    alpha "  grace_hours: 6"
    ran "2026-01-01 07:30"
    mkdir -p "$T/root/logs/job_watch"
    printf '{"up": [[%s, %s], [%s, %s]], "on_since": {"alpha": %s}, "sent": {}, "eval_day": ""}\n' \
        "$(ep '2026-01-07 00:00')" "$(ep '2026-01-09 00:00')" "$(ep '2026-01-10 08:00')" "$(ep '2026-01-10 09:55')" \
        "$(ep '2026-01-01 00:00')" > "$T/root/logs/job_watch/state.json"
    tick
    [ "$(count lord)" -eq 1 ]
}

@test "b: tick の間が空けば陣が止まっていたと数え、区間を分ける" {
    alpha
    NOW="2026-01-10 10:00"; tick
    NOW="2026-01-10 10:10"; tick
    NOW="2026-01-10 12:00"; tick
    [ "$(python3 -c 'import json,sys; print([e-s for s,e in json.load(open(sys.argv[1]))["up"]])' "$T/root/logs/job_watch/state.json")" = "[600, 0]" ]
}

@test "b: 初めて見た直後は、古い記録だけでは出さない(on を見た刻から数える)" {
    alpha
    ran "2026-01-01 07:30"
    NOW="2026-01-10 10:00"; tick
    [ "$(count lord)" -eq 0 ]
}

@test "b: 見張りが長く動いていても、旗を on にしたばかりなら、on を見た刻から数える" {
    alpha
    ran "2026-01-01 07:30"
    up "2026-01-07 00:00" "2026-01-10 09:55" "2026-01-10 09:00"
    tick
    [ "$(report | tail -1)" = "何もありません" ]
}

@test "b: 常駐が止まっている間、常駐が呼ぶ仕組みは出さない(常駐の停止は schedule-guard が知らせる)" {
    alpha "  runner: schedule-daily"
    ran "2026-01-08 07:30"
    look
    [ "$(count lord)" -eq 0 ]
    ep "2026-01-10 09:59" > "$T/sd/heartbeat"
    rm_state; look
    [ "$(kinds)" = "b:alpha," ]
}

@test "自分で知らせる仕組みは b・c を出さず、a だけを見る" {
    alpha "  told_by_itself: true"
    ran "2026-01-08 07:30" 1
    look
    [ "$(count lord)" -eq 0 ]
    settings job_watch on alpha off
    next "2026-01-11 10:00"
    [ "$(kinds)" = "a:alpha," ]
}

# ---- c・d: 失敗と、できない日 ------------------------------------------------------

@test "c: 最後の走りが失敗なら出る。知らせた後に成功していれば出ない。skip の rc は数えない" {
    alpha "  every_hours: 240"
    ran "2026-01-09 07:30" 0
    ran "2026-01-10 07:30" 1
    look
    [ "$(kinds)" = "c:alpha," ]
    grep -q '最後の走りが失敗しました(01-10 07:30)' "$T/lord"
    ran "2026-01-10 08:00" 3
    rm_state; look
    [ "$(kinds)" = "c:alpha," ]
    ran "2026-01-10 09:00" 0
    rm_state; look   # まだ誰にも知らせていない失敗は、後で成功していても出る
    grep -q '走りが失敗しました(01-10 07:30)。その後は成功しています' <<<"$(report)"
    ran "2026-01-10 09:30" 3
    next "2026-01-11 10:00"   # 知らせた後は出ない
    [ "$(report | tail -1)" = "何もありません" ]
}

@test "c: runs の形= 終わりの行が無い古い file は失敗・走っている最中の新しい file は数えない" {
    catalog "- name: alpha" "  title: 甲" "  flag: alpha" \
        "  evidence: {kind: runs, path: 'logs/r/*.tsv', select: 'mode=apply', time: 'started=(?P<time>\\S+)', ok: '^# end .*exit=0 fail=0'}"
    mkdir -p "$T/root/logs/r"
    printf '# mode=apply started=2026-01-09T07:30:00+0900\n# end exit=0 fail=0\n' > "$T/root/logs/r/1.tsv"
    printf '# mode=dry-run started=2026-01-10T07:00:00+0900\n' > "$T/root/logs/r/2.tsv"
    printf '# mode=apply started=2026-01-10T07:30:00+0900\n' > "$T/root/logs/r/3.tsv"
    touch -d "@$(ep "2026-01-10 09:40")" "$T/root/logs/r/3.tsv"
    look
    [ "$(report | tail -1)" = "何もありません" ]
    touch -d "@$(ep "2026-01-10 08:00")" "$T/root/logs/r/3.tsv"
    rm_state; look
    [ "$(kinds)" = "c:alpha," ]
}

@test "c: 日の log の失敗の行(時刻だけの行)を、直近 24 時間の分だけ拾う" {
    catalog "- name: alpha" "  title: 甲" "  flag: alpha" \
        "  evidence: {kind: mtime, path: logs/seen, fail_lines: {glob: 'logs/g/*.log', pattern: '^(?P<clock>\\d\\d:\\d\\d:\\d\\d) 失敗: '}}"
    mkdir -p "$T/root/logs/g"
    : > "$T/root/logs/seen"
    echo "08:00:00 失敗: 消せない" > "$T/root/logs/g/20260108.log"
    touch -d "@$(ep "2026-01-08 08:00")" "$T/root/logs/g/20260108.log"
    look
    [ "$(report | tail -1)" = "何もありません" ]
    echo "08:00:00 失敗: 消せない" > "$T/root/logs/g/20260110.log"
    touch -d "@$(ep "2026-01-10 08:00")" "$T/root/logs/g/20260110.log"
    rm_state; look
    [ "$(kinds)" = "c:alpha," ]
}

@test "見送りの回は、走った回に数え、失敗にも「走っていない」にもしない。見送りでない ng は失敗" {
    catalog "- name: alpha" "  title: 甲" "  flag: alpha" "  every_hours: 24" \
        "  evidence: {kind: log, path: logs/a.log, pattern: \"^(?P<time>[^\\t]+)\\tok\\t\", blocked_pattern: \"^(?P<time>[^\\t]+)\\tng\\trunning\\t\", fail_pattern: \"^(?P<time>[^\\t]+)\\tng\\t\"}"
    row() { printf '%s\t%s\t%s\tx\n' "$(date -d "$1" +%Y-%m-%dT%H:%M:%S)" "$2" "$3" >> "$T/root/logs/a.log"; }
    row "2026-01-06 07:30" ok -
    for d in 07 08 09 10; do row "2026-01-$d 07:30" ng running; done
    look
    [ "$(report | tail -1)" = "何もありません" ]
    row "2026-01-10 08:00" ng docker
    rm_state; look
    [ "$(kinds)" = "c:alpha," ]
}

@test "本陣の台帳: docker_gc の記録の形を読める。一覧だけの旗(list)は、一覧の日を過ぎていても出さない" {
    mkdir -p "$T/root/logs/docker_gc"
    printf '2026-01-07T07:30:00\tok\t-\tx\n2026-01-08T07:30:00\tng\trunning\ty\n2026-01-09T07:30:00\tng\tdocker\tz\n' > "$T/root/logs/docker_gc/runs.tsv"
    run python3 - "$SCRIPT" "$REPO/config/cleanup_jobs.yaml" "$(ep "$NOW")" <<'PY'
import importlib.util, os, sys
os.environ["JOB_WATCH_CATALOG"] = sys.argv[2]
spec = importlib.util.spec_from_file_location("jw", sys.argv[1]); jw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(jw)
job = [j for j in jw.load_catalog()[0] if j["name"] == "docker_gc"][0]
print([s for _, s in jw.read_runs(job["evidence"], int(sys.argv[3]))])
job["list_date"] = "2026-01-05"
jw.flag_value = lambda name: "list"
print([k for k, *_ in jw.judge_job(job, None, int(sys.argv[3])) if k == "a"])
PY
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "['ok', 'blocked', 'fail']" ]
    [ "${lines[1]}" = "[]" ]
}

@test "本陣の台帳: storage_notice は daily.log の done を成功、板を書けなかった行を失敗と読む" {
    mkdir -p "$T/root/logs/storage_notice"
    printf '%s [storage-notice] %s\n' 2026-01-08T07:31:00+0900 'done (nothing to tell)' \
        2026-01-09T07:31:00+0900 'dashboard.md を読めぬ' > "$T/root/logs/storage_notice/daily.log"
    run python3 - "$SCRIPT" "$REPO/config/cleanup_jobs.yaml" "$(ep "$NOW")" <<'PY'
import importlib.util, os, sys
os.environ["JOB_WATCH_CATALOG"] = sys.argv[2]
spec = importlib.util.spec_from_file_location("jw", sys.argv[1]); jw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(jw)
job = [j for j in jw.load_catalog()[0] if j["name"] == "storage_notice"][0]
print([s for _, s in jw.read_runs(job["evidence"], int(sys.argv[3]))])
PY
    [ "$status" -eq 0 ]
    [ "$output" = "['ok', 'fail']" ]
}

# ---- c: 前に見た刻より後の失敗を全部拾う ------------------------------------------

# wake <起きた刻> <見る刻>: 一度 落ちて起き直した陣が、見る刻に 1 度見る
wake() {
    python3 - "$T/root/logs/job_watch/state.json" "$(ep "$1")" "$(ep "$2")" <<'PY'
import json, sys
p, woke, now = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
s = json.load(open(p))
s["up"].append([woke, now - 300])
json.dump(s, open(p, "w"))
PY
    NOW="$2"; tick
}
# wgc: 本陣の台帳の work_gc の欄をそのまま使う
wgc() {
    python3 - "$REPO/config/cleanup_jobs.yaml" "$T/jobs.yaml" <<'PY'
import sys, yaml
jobs = [j for j in yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"] if j["name"] == "work_gc"]
jobs[0]["on_date"] = None
open(sys.argv[2], "w", encoding="utf-8").write(yaml.safe_dump({"jobs": jobs}, allow_unicode=True))
PY
    settings job_watch on work_gc on
    mkdir -p "$T/root/logs/work_gc"
}
# wrec <名> <引数(cmd=525 / days=7)> <始めた刻> <書き終えた刻> [exit]: work_gc の記録の形。exit=run は走っている最中
wrec() {
    local f="$T/root/logs/work_gc/$1.tsv" st
    st="$(date -d "$3" +%Y-%m-%dT%H:%M:%S)+0900"
    printf '# work_gc mode=apply root=/x %s started=%s\n# work_gc mode=apply root=/x %s started=%s\n' "$2" "$st" "$2" "$st" > "$f"
    case "${5:-0}" in
        0) echo "# end mode=apply state=complete exit=0 fail=0" >> "$f" ;;
        run) : ;;
        *) echo "# end mode=apply state=incomplete exit=$5 fail=1" >> "$f" ;;
    esac
    touch -d "@$(ep "$4")" "$f"
}
gclog() {  # <日の刻> <字>: task_gc の日の log へ 1 行
    local f; f="$T/root/logs/g/$(date -d "$1" +%Y%m%d).log"
    mkdir -p "$T/root/logs/g"
    printf '%s %s\n' "$(date -d "$1" +%H:%M:%S)" "$2" >> "$f"
    touch -d "@$(ep "$1")" "$f"
}
stamp() { mkdir -p "$T/root/logs"; touch -d "@$(ep "$1")" "$T/root/logs/seen"; }
taskgc() {
    catalog "- name: alpha" "  title: 甲" "  flag: alpha" \
        "  evidence: {kind: mtime, path: logs/seen, fail_lines: {glob: 'logs/g/*.log', pattern: '^(?P<clock>\\d\\d:\\d\\d:\\d\\d) 失敗: '}}"
}

@test "拾う A: 朝に見た後の失敗は、次の日に PC が遅く起きて 24 時間を過ぎていても 1 通になる(log)" {
    alpha "  every_hours: 240"
    ran "2026-01-09 07:30"
    NOW="2026-01-09 09:00"; up "2026-01-09 00:00" "2026-01-09 08:55"; tick
    [ "$(count lord)" -eq 0 ]
    ran "2026-01-09 09:30" 1
    wake "2026-01-10 10:00" "2026-01-10 12:00"
    [ "$(kinds)" = "c:alpha," ]
    [ "$(count karo)" -eq 1 ]
    [ "$(count lord)" -eq 1 ]
}

@test "拾う A: 日の log の失敗の行も、24 時間を過ぎて見ても拾う。同じ回の成功の印は「後で成功」にしない" {
    taskgc
    stamp "2026-01-09 08:50"
    NOW="2026-01-09 09:00"; up "2026-01-09 00:00" "2026-01-09 08:55"; tick
    [ "$(count lord)" -eq 0 ]
    gclog "2026-01-09 09:30" "失敗: 消せない"
    stamp "2026-01-09 09:31"
    wake "2026-01-10 10:00" "2026-01-10 12:00"
    [ "$(kinds)" = "c:alpha," ]
    grep -q '走りの中で失敗がありました(01-09 09:30)' "$T/lord"
    ! grep -q 'その後は成功しています' "$T/lord" || false
}

@test "拾う: 日の log の失敗の後、1 時間より後の成功の印が在れば「後で成功」と添える。件の数も出る" {
    taskgc
    stamp "2026-01-09 08:50"
    NOW="2026-01-09 09:00"; up "2026-01-09 00:00" "2026-01-09 08:55"; tick
    gclog "2026-01-09 09:30" "失敗: 消せない"
    gclog "2026-01-09 09:40" "失敗: 消せない"
    stamp "2026-01-09 12:00"
    next "2026-01-10 10:00"
    grep -q '走りの中で失敗が 2 件ありました(最後: 01-09 09:40)。その後は成功しています' "$T/lord"
}

@test "拾う B: 失敗の後に別の cmd の片づけが成功しても 1 通になる。次の日には重ねない(runs)" {
    wgc
    wrec 1 cmd=524 "2026-01-09 08:00" "2026-01-09 08:01"
    NOW="2026-01-09 09:00"; up "2026-01-09 00:00" "2026-01-09 08:55"; tick
    wrec 2 days=7 "2026-01-09 10:00" "2026-01-09 10:02" 1
    wrec 3 cmd=525 "2026-01-09 14:00" "2026-01-09 14:01"
    next "2026-01-10 10:00"
    [ "$(kinds)" = "c:work_gc," ]
    [ "$(count lord)" -eq 1 ]
    grep -q '走りが失敗しました(01-09 10:02)。その後は成功しています' "$T/lord"
    next "2026-01-11 10:00"
    [ "$(report | tail -1)" = "何もありません" ]
    next "2026-01-14 10:00"
    [ "$(count lord)" -eq 1 ]
}

@test "拾う: 本物の過去の失敗 2 回の形(12-25 08:19 と 12-27 00:45 の work_gc)は、どちらも知らされる" {
    wgc
    wrec 20261224_100000 cmd=520 "2026-12-24 10:00" "2026-12-24 10:01"
    NOW="2026-12-24 12:00"; up "2026-12-24 00:00" "2026-12-24 11:55"; tick
    [ "$(count lord)" -eq 0 ]
    wrec 20261225_081909 cmd=525 "2026-12-25 08:19" "2026-12-25 08:19" 1
    wrec 20261225_082500 cmd=526 "2026-12-25 08:24" "2026-12-25 08:25"
    next "2026-12-25 12:00"
    [ "$(count lord)" -eq 1 ]
    grep -q '走りが失敗しました(12-25 08:19)。その後は成功しています' "$T/lord"
    wrec 20261227_004558 days=7 "2026-12-27 00:45" "2026-12-27 00:46" 1
    wrec 20261227_010900 cmd=527 "2026-12-27 01:09" "2026-12-27 01:10"
    next "2026-12-27 12:00"
    [ "$(count lord)" -eq 2 ]
    grep -q '走りが失敗しました(12-27 00:46)。その後は成功しています' "$T/lord"
}

@test "拾う: 同じ仕組みの新しい失敗は、3 日に 1 度の決まりに吸われず次の日に送る" {
    alpha "  every_hours: 240"
    ran "2026-01-10 08:00" 1
    look
    [ "$(count lord)" -eq 1 ]
    ran "2026-01-10 11:00" 1
    ran "2026-01-10 12:00"
    next "2026-01-11 10:00"
    [ "$(count lord)" -eq 2 ]
    grep -q '走りが失敗しました(01-10 11:00)' "$T/lord"
}

@test "拾う: 送れなかった後の送り直しで消えない(次の日に送り直しても、後で成功していても)" {
    alpha "  every_hours: 240"
    ran "2026-01-10 08:00" 1
    : > "$T/ntfy_fail"; : > "$T/karo_fail"
    look
    [ "$(count lord)" -eq 0 ]
    ran "2026-01-10 11:00"
    next "2026-01-10 11:05"
    [ "$(count lord)" -eq 0 ]
    mv "$T/ntfy_fail" "$T/ntfy_ok"; mv "$T/karo_fail" "$T/karo_ok"
    wake "2026-01-12 08:00" "2026-01-12 12:00"
    [ "$(count karo)" -eq 1 ]
    [ "$(count lord)" -eq 1 ]
    grep -q '走りが失敗しました(01-10 08:00)。その後は成功しています' "$T/lord"
}

@test "拾う: 片方だけ届いた後に新しい失敗が出ても、両方の宛てが聞く" {
    alpha "  every_hours: 240"
    ran "2026-01-10 08:00" 1
    : > "$T/ntfy_fail"
    look
    [ "$(count karo)" -eq 1 ]
    ran "2026-01-10 10:30" 1
    ran "2026-01-10 10:40"
    mv "$T/ntfy_fail" "$T/ntfy_ok"
    next "2026-01-10 11:00"
    [ "$(count lord)" -eq 1 ]
    grep -q '01-10 10:30' "$T/lord"
    next "2026-01-11 10:00"
    [ "$(count karo)" -eq 2 ]
    grep -q '01-10 10:30' "$T/karo"
    [ "$(count lord)" -eq 1 ]
}

@test "拾う: 見ている時に走っていた回が後で失敗しても、次の日に拾う。終わりの行が在る 1 時間内の失敗も消えない" {
    wgc
    wrec 1 cmd=524 "2026-01-09 08:00" "2026-01-09 08:01"
    wrec 2 days=7 "2026-01-09 08:55" "2026-01-09 08:56" run
    NOW="2026-01-09 09:00"; up "2026-01-09 00:00" "2026-01-09 08:55"; tick
    [ "$(count lord)" -eq 0 ]
    wrec 2 days=7 "2026-01-09 08:55" "2026-01-09 09:10" 1
    wrec 3 cmd=525 "2026-01-09 14:00" "2026-01-09 14:01"
    next "2026-01-10 10:00"
    [ "$(count lord)" -eq 1 ]
    wrec 4 days=7 "2026-01-11 09:30" "2026-01-11 09:31" 1
    wrec 5 cmd=526 "2026-01-11 09:40" "2026-01-11 09:41"
    next "2026-01-11 10:00"
    [ "$(count lord)" -eq 1 ]
    next "2026-01-12 10:00"
    [ "$(count lord)" -eq 2 ]
    grep -q '01-11 09:31' "$T/lord"
}

@test "拾う: 記録が読めなかった日は、その仕組みの刻を進めない。読めるようになれば拾う" {
    alpha "  every_hours: 240"
    ran "2026-01-09 07:30"
    NOW="2026-01-09 09:00"; up "2026-01-09 00:00" "2026-01-09 08:55"; tick
    ran "2026-01-09 09:30" 1
    ran "2026-01-09 10:00"
    chmod 000 "$T/root/logs/a.log"
    next "2026-01-10 10:00"
    [ "$(kinds)" = "u:alpha," ]
    chmod 600 "$T/root/logs/a.log"
    next "2026-01-12 10:00"
    [ "$(kinds)" = "c:alpha," ]
    [ "$(count lord)" -eq 1 ]
}

@test "拾う: 台帳が壊れていた日は刻を進めない" {
    alpha "  every_hours: 240"
    ran "2026-01-09 07:30"
    NOW="2026-01-09 09:00"; up "2026-01-09 00:00" "2026-01-09 08:55"; tick
    ran "2026-01-09 09:30" 1
    ran "2026-01-09 10:00"
    cp "$T/jobs.yaml" "$T/jobs.good"
    echo "jobs: [" > "$T/jobs.yaml"
    next "2026-01-10 10:00"
    [ "$(count lord)" -eq 0 ]
    cp "$T/jobs.good" "$T/jobs.yaml"
    next "2026-01-12 10:00"
    [ "$(count lord)" -eq 1 ]
}

@test "拾う: --report は前に見た刻を読んで、それより後の失敗を出す(何も書かない)" {
    alpha "  every_hours: 240"
    ran "2026-01-09 07:30"
    NOW="2026-01-09 09:00"; up "2026-01-09 00:00" "2026-01-09 08:55"; tick
    ran "2026-01-09 09:30" 1
    ran "2026-01-09 10:00"
    before="$(sha256sum "$T/root/logs/job_watch/state.json")"
    JOB_WATCH_NOW="$(ep "2026-01-12 10:00")" run python3 "$SCRIPT" --report
    [ "$status" -eq 0 ]
    [[ "$output" == *"走りが失敗しました(01-09 09:30)。その後は成功しています"* ]]
    [ "$before" = "$(sha256sum "$T/root/logs/job_watch/state.json")" ]
}

@test "本陣の台帳: 足軽の手空きの知らせは、日を過ぎて on でなければ出す(observe も)。on なら出さない" {
    python3 - "$REPO/config/cleanup_jobs.yaml" "$T/jobs.yaml" <<'PY'
import sys, yaml
jobs = [j for j in yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"] if j["name"] == "idle_seats_notify"]
assert len(jobs) == 1 and jobs[0]["told_by_itself"] is True and str(jobs[0]["on_date"]) == "2026-12-30"
open(sys.argv[2], "w", encoding="utf-8").write(yaml.safe_dump({"jobs": jobs}, allow_unicode=True))
PY
    settings job_watch on idle_seats_notify observe
    NOW="2026-12-31 10:00"; up "2026-12-30 00:00" "2026-12-31 09:55"; tick
    [ "$(kinds)" = "a:idle_seats_notify," ]
    settings job_watch on idle_seats_notify on
    next "2027-01-01 10:00"
    [ "$(report | tail -1)" = "何もありません" ]
}

# ---- u: 確かめられない -----------------------------------------------------------

@test "u: 台帳が壊れている・無い時は、家老にだけ知らせる(良しとしない)" {
    echo "jobs: [" > "$T/jobs.yaml"
    look
    [ "$(kinds)" = "u:台帳," ]
    [ "$(count karo)" -eq 1 ]
    [ "$(count lord)" -eq 0 ]
    echo "other: 1" > "$T/jobs.yaml"
    rm_state; look
    [ "$(kinds)" = "u:台帳," ]
}

@test "u: 欄の誤った 1 件は数え、ほかの件は見る" {
    settings job_watch on alpha off
    catalog "- name: alpha" "  title: 甲" "  flag: alpha" "  on_date: 2026-01-05" "- name: beta" "  title: 乙" "  on_date: きのう"
    look
    [ "$(kinds)" = "u:beta,a:alpha," ]
    [ "$(count lord)" -eq 1 ]
    ! grep -q '乙' "$T/lord" || false
}

@test "u: 記録が読めない・中身が壊れている・証しが未記入" {
    alpha
    echo "x" > "$T/root/logs/a.log"; chmod 000 "$T/root/logs/a.log"
    look
    chmod 600 "$T/root/logs/a.log"
    [ "$(kinds)" = "u:alpha," ]
    catalog "- name: alpha" "  title: 甲" "  flag: alpha" "  evidence: {kind: stamp, path: logs/s}"
    echo "not-a-number" > "$T/root/logs/s"
    rm_state; look
    [ "$(kinds)" = "u:alpha," ]
    catalog "- name: alpha" "  title: 甲" "  flag: alpha" "  evidence: 家老が入れる"
    rm_state; look
    [ "$(kinds)" = "u:alpha," ]
    [ "$(count lord)" -eq 0 ]
}

# ---- 知らせの回数 ---------------------------------------------------------------

@test "同じ中身は翌日は送らず、3 日後にもう 1 度。中身が変われば翌日に送る" {
    settings job_watch on alpha off
    alpha
    look
    next "2026-01-11 10:00"; next "2026-01-12 10:00"
    [ "$(count lord)" -eq 1 ]
    [ "$(count karo)" -eq 1 ]
    next "2026-01-13 10:00"
    [ "$(count lord)" -eq 2 ]
    catalog "- name: beta" "  title: 乙" "  flag: beta" "  on_date: 2026-01-05"
    next "2026-01-14 10:00"
    [ "$(count lord)" -eq 3 ]
    [ "$(count karo)" -eq 3 ]
}

@test "1 日 1 通まで: 同じ日に 2 度呼んでも重ねない" {
    settings job_watch on alpha off
    alpha
    look
    next "2026-01-10 10:30"
    [ "$(count lord)" -eq 1 ]
}

@test "送れなければ次の回に送り直す。届いた方には重ねない" {
    settings job_watch on alpha off
    alpha
    : > "$T/ntfy_fail"
    look
    [ "$(count lord)" -eq 0 ]
    [ "$(count karo)" -eq 1 ]
    mv "$T/ntfy_fail" "$T/ntfy_ok"
    catalog "- name: beta" "  title: 乙" "  flag: beta" "  on_date: 2026-01-05"
    next "2026-01-10 10:05"
    [ "$(count lord)" -eq 1 ]
    [ "$(count karo)" -eq 1 ]
}

@test "09:00 より前と、起きて 2 時間の内は見ない" {
    settings job_watch on alpha off
    alpha
    NOW="2026-01-10 08:00"; up "2026-01-09 00:00" "2026-01-10 07:55"; tick
    [ "$(count lord)" -eq 0 ]
    rm_state
    NOW="2026-01-10 10:00"; up "2026-01-10 08:30" "2026-01-10 09:55"; tick
    [ "$(count lord)" -eq 0 ]
    next "2026-01-10 10:35"
    [ "$(count lord)" -eq 1 ]
}

@test "task_gc: 新しい点検の報告が無くても、走り終えた印を書く(台帳が読む file)" {
    mkdir -p "$T/gc/scripts" "$T/gc/config" "$T/gc/queue/reports" "$T/gc/queue/tasks"
    cp "$REPO/scripts/task_gc.py" "$T/gc/scripts/"
    printf 'features:\n  task_gc: dry-run\n' > "$T/gc/config/settings.yaml"
    run python3 -I "$T/gc/scripts/task_gc.py" tick
    [ "$status" -eq 0 ]
    [[ "$(cat "$T/gc/logs/task_gc/last_run")" =~ ^[0-9]+$ ]]
    [ ! -e "$T/gc/logs/task_gc/seen" ]
    grep -q 'path: logs/task_gc/last_run' "$REPO/config/cleanup_jobs.yaml"
}

# ---- 旗 ------------------------------------------------------------------------

@test "旗: off・欄なし・知らない値は何も書かず何も送らない。observe は記録だけで送らない" {
    alpha
    for v in off ON yes ""; do
        settings job_watch "$v" alpha off
        tick
        [ ! -e "$T/root/logs/job_watch" ]
    done
    settings alpha off
    tick
    [ ! -e "$T/root/logs/job_watch" ]
    settings job_watch observe alpha off
    look
    [ "$(kinds)" = "a:alpha," ]
    [ "$(count karo)" -eq 0 ]
    [ "$(count lord)" -eq 0 ]
}

@test "旗が読めない(設定の file が在るのに読めない)時は off と取り違えず、失敗で返す" {
    alpha
    chmod 000 "$T/settings.yaml"
    JOB_WATCH_NOW="$(ep "$NOW")" run python3 "$SCRIPT" --tick
    chmod 600 "$T/settings.yaml"
    [ "$status" -eq 1 ]
}

@test "--report は読むだけ: 何も書かず、何も送らない" {
    settings job_watch off alpha off
    alpha
    JOB_WATCH_NOW="$(ep "$NOW")" run python3 "$SCRIPT" --report
    [ "$status" -eq 0 ]
    [[ "$output" == *"a"*"alpha"*"働かせる予定の日"* ]]
    [ ! -e "$T/root/logs/job_watch" ]
    [ "$(count karo)" -eq 0 ]
    run python3 "$SCRIPT" --apply
    [ "$status" -eq 2 ]
}

# ---- 本物の台帳と呼ぶ所 ----------------------------------------------------------

@test "本陣の台帳は欄の誤りが無い" {
    run python3 - "$SCRIPT" "$REPO/config/cleanup_jobs.yaml" <<'PY'
import importlib.util, os, sys
os.environ["JOB_WATCH_CATALOG"] = sys.argv[2]
spec = importlib.util.spec_from_file_location("jw", sys.argv[1]); jw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(jw)
jobs, bad = jw.load_catalog()
assert not bad, bad
print(len(jobs))
PY
    [ "$status" -eq 0 ]
    [ "$output" -ge 13 ]
}

guard() {
    SCHEDULE_DAILY_STATE="$T/sd" SCHEDULE_DAILY_SESSION_ARCHIVE=/nonexistent SCHEDULE_DAILY_JOB_WATCH="$T/jw.py" \
        SCHEDULE_DAILY_TIMES=/bin/false SCHEDULE_GUARD_NTFY="$T/ntfy" SCHEDULE_GUARD_KARO="$T/notify" \
        SCHEDULE_DAILY_SETTINGS="$T/settings.yaml" bash "$REPO/scripts/factory/schedule-guard" --check
}

@test "呼ぶ所: schedule-guard は見るたびに --tick を呼ぶ。見張りが失敗すれば家老と殿へ 1 日 1 度" {
    printf 'import sys\nopen("%s/calls", "a").write(" ".join(sys.argv[1:]) + "\\n")\n' "$T" > "$T/jw.py"
    guard
    guard
    [ "$(cat "$T/calls")" = "$(printf -- '--tick\n--tick')" ]
    # guard 自身の知らせ(常駐が居ない)は殿へ届く。見張りの失敗の字だけが無い事を数える
    [ "$(grep -c '見張り' "$T/lord")" -eq 0 ]
    [ ! -s "$T/karo" ]
    echo 'raise SystemExit(1)' > "$T/jw.py"
    guard
    guard
    [ "$(grep -c '片づけの仕組みの見張りが動かず' "$T/lord")" -eq 1 ]
    [ "$(grep -c '片づけの見張り(scripts/job_watch.py)が失敗' "$T/karo")" -eq 1 ]
    mv "$T/sd/job_watch_broken" "$T/sd/job_watch_broken.old"
    mv "$T/sd/job_watch_broken_karo" "$T/sd/job_watch_broken_karo.old"
    : > "$T/karo"
    : > "$T/ntfy_fail"
    guard
    guard
    [ "$(grep -c 'job_watch.py' "$T/karo")" -eq 1 ]
}

@test "runs_in の on は、字の囲みが無くても(yaml は真偽値に読む)働いていると数える" {
    alpha "  every_hours: 240" "  runs_in: [list, on]"
    ran "2026-01-10 08:00" 1
    look
    [ "$(kinds)" = "c:alpha," ]
}

@test "want と list_want の on も同じ(on なら知らせない)" {
    alpha "  every_hours: 240" "  want: [on]" "  list_date: 2026-01-05" "  list_want: [list, on]"
    ran "2026-01-10 08:00"
    look
    [ "$(count karo)" -eq 0 ]
}

# ---- 控え(state.json)が書けない時の上限(cmd_541) ----------------------------------
# 00:00 から 5 分ごとに 288 回。$1=09:00 の回の前に打つ事(控えを書けなくする)。返り=「家老の通 殿の通」
day_of_ticks() {
    local m base
    base="$(ep '2026-01-10 00:00')"
    settings job_watch on alpha off
    alpha
    up "2026-01-09 20:00" "2026-01-09 23:55"
    for ((m = 0; m < 1440; m += 5)); do
        [ "$m" -ne 540 ] || $1
        JOB_WATCH_NOW=$((base + m * 60)) python3 "$SCRIPT" --tick > /dev/null 2>&1 || true
    done
    printf '%s %s\n' "$(count karo)" "$(count lord)"
}
# state.json の書き足し先が dir: 読めるが書けない
no_save() { mkdir "$T/root/logs/job_watch/state.json.new"; }
no_record() { no_save; : > "$T/spare"; }

@test "288 回: state.json が書ければ家老と殿へ 1 通ずつ" {
    got="$(day_of_ticks true)"; echo "writable: $got" >&3
    [ "$got" = "1 1" ]
}

@test "288 回: state.json が書けなくても 1 通ずつ" {
    got="$(day_of_ticks no_save)"; echo "not writable: $got" >&3
    [ "$got" = "1 1" ]
}

@test "288 回: 2 つとも書けなければ 09:00 と 09:05 の回だけ(2 通ずつ)" {
    got="$(day_of_ticks no_record)"; echo "neither: $got" >&3
    [ "$got" = "2 2" ]
}

@test "送れなかった知らせは 2 つ目の控えに数えない(次の回に送る)" {
    settings job_watch on alpha off
    alpha
    : > "$T/ntfy_fail"; : > "$T/karo_fail"
    look
    mv "$T/ntfy_fail" "$T/ntfy_back"; mv "$T/karo_fail" "$T/karo_back"
    next "2026-01-10 10:05"
    [ "$(count karo)" -eq 1 ]
    [ "$(count lord)" -eq 1 ]
}
