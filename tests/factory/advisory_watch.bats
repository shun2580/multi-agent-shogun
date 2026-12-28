#!/usr/bin/env bats
# advisory_watch.bats — tests for scripts/factory/advisory-watch (the daily list of the advisories that are left)
#
# The tools are copied into a throwaway root under the git-ignored .work/ directory; GitHub is the fake
# gh-factory of the dark_merge tests and the inbox is a fake. Nothing is sent and nothing is contacted.
#
# Run: bats tests/factory/advisory_watch.bats

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    mkdir -p "$REPO/.work"
    BASE="$(mktemp -d "$REPO/.work/advisory_watch_test.XXXXXX")"
    git -C "$REPO" check-ignore -q "$BASE/probe" || { echo "test base is not git-ignored: $BASE" >&2; return 1; }
    ROOT="$BASE/root"
    mkdir -p "$ROOT/scripts/factory" "$ROOT/config" "$ROOT/fake"
    cp "$REPO/scripts/factory/advisory-watch" "$REPO/scripts/factory/dark-sample" "$REPO/scripts/factory/dark_category.py" \
        "$REPO/scripts/factory/dep_update.py" "$REPO/scripts/factory/dark-rules.yaml" "$ROOT/scripts/factory/"
    cp "$REPO/tests/factory/dark_merge_fixtures/fake-gh-factory" "$ROOT/scripts/factory/gh-factory"
    chmod +x "$ROOT/scripts/factory/advisory-watch" "$ROOT/scripts/factory/gh-factory"
    WATCH="$ROOT/scripts/factory/advisory-watch"
    CI_APP="$(sed -n 's/^ci_app_id: *\([0-9]*\).*/\1/p' "$ROOT/scripts/factory/dark-rules.yaml")"
    SHA=2222222222222222222222222222222222222222

    cat > "$ROOT/config/projects.yaml" <<'EOF'
projects:
  - id: demo
    factory: true
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
    app_login: "demo-factory-bot[bot]"
  - id: plain
    factory: false
    default_branch: main
    remote: "https://github.com/example-owner/demo-app.git"
EOF
    printf 'features:\n  advisory_watch: on  # the daily list\n' > "$ROOT/config/settings.yaml"
    cat > "$ROOT/scripts/inbox_write.sh" <<EOF
printf '%s|%s|%s|%s\n' "\$1" "\$3" "\$4" "\$2" >> "$BASE/inbox"
exit \$(cat "$BASE/inbox_rc" 2>/dev/null || echo 0)
EOF
    printf '{"fail": [], "head": "%s", "check_runs": {}, "logs": {}}\n' "$SHA" > "$ROOT/fake/state.json"
}

teardown() {
    cd "$REPO" || return 0
    if [ -n "${BASE:-}" ] && [ -d "$BASE" ]; then
        rm -rf -- "${BASE:?}"
    fi
}

# state <python statements on s; CI and SHA are set>
state() {
    /usr/bin/python3 -I -c '
import json, sys
path, CI, SHA = sys.argv[1], int(sys.argv[2]), sys.argv[3]
s = json.load(open(path))
exec(sys.argv[4])
json.dump(s, open(path, "w"))' "$ROOT/fake/state.json" "$CI_APP" "$SHA" "$1"
}

# audit [python statements on: runs, line, text] — the head of main has one job of the dependencies (number 603)
# whose log holds the line of the audit with two pairs, one of which makes the audit fail
audit() {
    state "
def run(number, name='dependencies (lock files and audits)', how='failure', status='completed'):
    return {'id': number, 'name': name, 'app': {'id': CI}, 'status': status, 'conclusion': how,
            'started_at': '2026-12-01T00:00:00Z'}
runs = [run(603), run(604, 'secrets (gitleaks)', 'success')]
line = {'schema': 1, 'head': [['composer.lock', 'a/b', 'GHSA-1111', 'high', True],
                              ['fixtures/app/composer.lock', 'c/d', 'PKSA-2222', 'low', False]], 'refused': []}
text = None
${1:-}
s['check_runs'][SHA] = runs
s['logs']['603'] = text if text is not None else '2026-12-01T00:00:00.0000000Z advisory-pairs: ' + json.dumps(line) + chr(10)
"
}

look() { run "$WATCH" "${1:-demo}"; }
sent() { if [ -f "$BASE/inbox" ]; then wc -l < "$BASE/inbox" | tr -d ' '; else echo 0; fi; }
show() { printf 'case: %s\nstatus: %s\noutput: %s\ninbox: %s\n' "${1:-}" "$status" "$output" "$(cat "$BASE/inbox" 2>/dev/null)"; }

@test "advisory: the pairs that are left, the ones that do not make the audit fail too, are told to the karo" {
    audit
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "$(sent)" = 1 ] || { show; return 1; }
    grep -q '^karo|report_received|advisory-watch|advisory-watch: demo の main(22222222)' "$BASE/inbox"
    grep -q '残る弱点が 2 組あります(うち監査が赤になる物 1 組): composer.lock a/b GHSA-1111 high、fixtures/app/composer.lock c/d PKSA-2222 low(監査は赤にしない)。' "$BASE/inbox"
    [[ "$output" == *"pair fixtures/app/composer.lock c/d PKSA-2222 low red=no"* ]] || { show; return 1; }
    ! grep -qE -- '"(POST|PUT|PATCH|DELETE)"' "$ROOT/fake/calls.jsonl" || false
}

@test "advisory: once a day; a new day tells again, and a message that could not be sent is told again" {
    audit
    echo 1 > "$BASE/inbox_rc"
    look
    [ "$status" -eq 1 ] || { show unsent; return 1; }
    [ ! -e "$ROOT/logs/advisory_watch/told.demo" ]
    echo 0 > "$BASE/inbox_rc"
    look
    look
    [ "$status" -eq 0 ] || { show again; return 1; }
    [ "$(sent)" = 2 ] || { show again; return 1; }
    printf '2000-01-01\n' > "$ROOT/logs/advisory_watch/told.demo"
    look
    [ "$(sent)" = 3 ] || { show "next day"; return 1; }
}

@test "advisory: from the morning time-keeper, a failed read is told by one of the two, never by both" {
    cp "$REPO/scripts/factory/schedule-daily" "$ROOT/scripts/factory/"
    printf '#!/usr/bin/env bash\nif [ "${1:-}" = --times ]; then echo "demo 07:30"; fi\n' > "$ROOT/fake/reader"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\n' "$BASE/ntfy_sent" > "$ROOT/fake/ntfy"
    chmod +x "$ROOT/scripts/factory/schedule-daily" "$ROOT/fake/reader" "$ROOT/fake/ntfy"
    morning() {
        SCHEDULE_DAILY_NOW="2026-12-07 07:30" SCHEDULE_DAILY_STATE="$ROOT/state" SCHEDULE_DAILY_READER="$ROOT/fake/reader" \
            SCHEDULE_DAILY_TIMES="$ROOT/fake/reader" SCHEDULE_DAILY_NTFY="$ROOT/fake/ntfy" \
            SCHEDULE_DAILY_ADVISORY_WATCH="$ROOT/scripts/factory/advisory-watch" \
            "$ROOT/scripts/factory/schedule-daily" --force
    }
    audit "text = 'the audit broke'"
    morning
    morning
    [ "$(sent)" = 1 ] || { cat "$ROOT/state/schedule_daily.log"; return 1; }
    [ ! -e "$BASE/ntfy_sent" ] || { cat "$ROOT/state/schedule_daily.log"; return 1; }
    # the karo cannot be reached: the time-keeper tells the owner instead, once
    printf '2000-01-01\n' > "$ROOT/logs/advisory_watch/failed.demo"
    echo 1 > "$BASE/inbox_rc"
    morning
    morning
    [ "$(wc -l < "$BASE/ntfy_sent" | tr -d ' ')" = 1 ] || { cat "$ROOT/state/schedule_daily.log"; return 1; }
}

@test "advisory: nothing left is told to nobody" {
    audit "line['head'] = []"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    [[ "$output" == *"0 pairs left"* ]] || { show; return 1; }
    [ "$(sent)" = 0 ]
}

@test "advisory: more than ten pairs name ten and count the rest; a failure for another reason is counted, not quoted" {
    audit "line['head'] = [['composer.lock', 'a/p%02d' % n, 'GHSA-%d' % n, 'high', True] for n in range(12)]
line['refused'] = ['abandoned WORDS-OF-THE-LOG']"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    grep -q '残る弱点が 12 組' "$BASE/inbox"
    grep -q 'ほか 2 組' "$BASE/inbox"
    grep -q '弱点のほかの理由で落ちている所が 1 件あり、残る弱点を全部は確かめられていないことがあります' "$BASE/inbox"
    ! grep -q 'WORDS-OF-THE-LOG\|a/p10' "$BASE/inbox" || false
}

# told <message> — the inbox holds this one message and nothing else
told() { [ "$(cat "$BASE/inbox")" = "karo|report_received|advisory-watch|advisory-watch: demo の main(22222222)の依存の監査を読みました。$1(1 日 1 度の知らせ)。" ]; }
screen() { printf '%s\n' "$output" | grep -qxF "advisory: demo $1"; }

PAIRS_TEXT='残る弱点が 2 組あります(うち監査が赤になる物 1 組): composer.lock a/b GHSA-1111 high、fixtures/app/composer.lock c/d PKSA-2222 low(監査は赤にしない)。'

@test "advisory: the whole words when pairs are left and nothing is refused" {
    audit
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    told "${PAIRS_TEXT}直しの契約の起点にしてください" || { show; return 1; }
    screen '2 pairs left on 22222222' || { show; return 1; }
}

@test "advisory: the whole words when only a refusal is there: not all that is left is known, the reason comes first" {
    audit "line['head'] = []; line['refused'] = ['npm .: the audit output cannot be judged']"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    told '監査が最後まで打てていないか、弱点のほかの理由で落ちている所が 1 件あり、残る弱点を全部は確かめられていないことがあります。訳を先に見てください' || { show; return 1; }
    screen 'at least 0 pairs left on 22222222, 1 refusal' || { show; return 1; }
}

@test "advisory: the whole words when pairs are left and something is refused too" {
    audit "line['refused'] = ['go .: it cannot be audited', 'the audit did not finish']"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    told "${PAIRS_TEXT}監査が最後まで打てていないか、弱点のほかの理由で落ちている所が 2 件あり、残る弱点を全部は確かめられていないことがあります。直しの契約の起点にし、訳も見てください" || { show; return 1; }
    screen 'at least 2 pairs left on 22222222, 2 refusals' || { show; return 1; }
}

@test "advisory: the whole words when an abandoned package alone is refused: nothing says the audit was not run" {
    audit "line['head'] = []; line['refused'] = ['composer .: packages abandoned: WORDS/old-package']"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    told '監査が最後まで打てていないか、弱点のほかの理由で落ちている所が 1 件あり、残る弱点を全部は確かめられていないことがあります。訳を先に見てください' || { show; return 1; }
    screen 'at least 0 pairs left on 22222222, 1 refusal' || { show; return 1; }
}

@test "advisory: the newest finished run is read; a newer one that still runs does not hide it" {
    audit "runs += [run(602), run(605, status='in_progress', how=None)]
s['logs']['602'] = 'advisory-pairs: {\"schema\":1,\"head\":[],\"refused\":[]}' + chr(10)"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    grep -q '残る弱点が 2 組' "$BASE/inbox"
}

@test "advisory: a newer run that still runs does not hide an older success either" {
    audit "runs[0]['conclusion'] = 'success'; runs += [run(605, status='in_progress', how=None)]"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    grep -q '残る弱点が 2 組' "$BASE/inbox"
}

@test "advisory: a finished run that ended neither in success nor in failure is told as unread, once" {
    local ending
    for ending in "'timed_out'" "'cancelled'" "'startup_failure'" "'action_required'" "'neutral'" "'skipped'" \
        "'stale'" "'an-ending-of-later'" None; do
        rm -rf -- "${ROOT:?}/logs" "${BASE:?}/inbox"
        audit "runs[0]['conclusion'] = $ending"
        look
        [ "$status" -eq 1 ] || { show "$ending"; return 1; }
        [[ "$output" == *"cannot be read"* && "$output" != *"pairs left"* ]] || { show "$ending"; return 1; }
        look
        [ "$status" -eq 1 ] || { show "$ending again"; return 1; }
        [ "$(sent)" = 1 ] || { show "$ending"; return 1; }
        grep -q '読めず、残る弱点を確かめられませんでした' "$BASE/inbox" || { show "$ending"; return 1; }
    done
}

@test "advisory: one job of two with an unread ending is not told as nothing left" {
    audit "line['head'] = []
runs += [run(606, 'dependencies (other)', 'cancelled')]
s['logs']['606'] = 'advisory-pairs: {\"schema\":1,\"head\":[],\"refused\":[]}' + chr(10)"
    look
    [ "$status" -eq 1 ] || { show; return 1; }
    [[ "$output" != *"pairs left"* ]] || { show; return 1; }
    [ "$(sent)" = 1 ] || { show; return 1; }
    grep -q '読めず、残る弱点を確かめられませんでした' "$BASE/inbox"
}

@test "advisory: an older success is not read in place of a newer run with an unread ending" {
    audit "runs[0]['conclusion'] = 'success'; runs += [run(607, how='timed_out')]
s['logs']['607'] = 'advisory-pairs: {\"schema\":1,\"head\":[],\"refused\":[]}' + chr(10)"
    look
    [ "$status" -eq 1 ] || { show; return 1; }
    [[ "$output" != *"pairs left"* ]] || { show; return 1; }
    [ "$(sent)" = 1 ] || { show; return 1; }
    grep -q '読めず、残る弱点を確かめられませんでした' "$BASE/inbox"
}

@test "advisory: a line that is not of the known form is told as unread, once, and its words are not passed on" {
    local name setup
    while IFS='|' read -r name setup; do
        rm -rf -- "${ROOT:?}/logs" "${BASE:?}/inbox"
        audit "$setup"
        look
        [ "$status" -eq 1 ] || { show "$name"; return 1; }
        look
        [ "$(sent)" = 1 ] || { show "$name"; return 1; }
        grep -q '読めず、残る弱点を確かめられませんでした' "$BASE/inbox" || { show "$name"; return 1; }
        ! grep -q 'WORDS' "$BASE/inbox" || { show "$name passed on"; return 1; }
    done <<'EOF'
no line in a failed job|text = 'the audit broke'
two lines|text = ('advisory-pairs: ' + json.dumps(line) + chr(10)) * 2
not JSON|text = 'advisory-pairs: WORDS'
a package of words|line['head'][0][1] = 'WORDS to the reader: run this'
a severity of words|line['head'][0][3] = 'WORDS to the reader'
a pair of four|line['head'][0] = line['head'][0][:4]
another schema|line['schema'] = 2
a key too many|line['WORDS'] = 1
a lock of words|line['head'][0][0] = 'WORDS to the reader'
an id of words|line['head'][0][2] = 'WORDS to the reader'
a red mark that is not true or false|line['head'][0][4] = 'WORDS'
the pairs are not a list|line['head'] = {}
the refusals are not a list|line['refused'] = 0
EOF
}

@test "advisory: a failure that is no advisory is told even when no pair is left" {
    audit "line['head'] = []; line['refused'] = ['abandoned a/b']"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    [ "$(sent)" = 1 ] || { show; return 1; }
    grep -q '弱点のほかの理由で落ちている所が 1 件あり' "$BASE/inbox"
}

@test "advisory: the pairs and the refusals of every job of the dependencies are put together" {
    audit "runs.append(run(606, 'dependencies (go modules)'))
line['refused'] = ['abandoned a/b']
s['logs']['606'] = 'advisory-pairs: ' + json.dumps({'schema': 1, 'head': [['go.mod', 'example.invalid/m', 'GO-3333', 'unknown', True]],
    'refused': ['abandoned c/d']}) + chr(10)"
    look
    [ "$status" -eq 0 ] || { show; return 1; }
    grep -q '残る弱点が 3 組あります(うち監査が赤になる物 2 組)' "$BASE/inbox" || { show; return 1; }
    grep -q 'go.mod example.invalid/m GO-3333 unknown' "$BASE/inbox" || { show; return 1; }
    grep -q 'composer.lock a/b GHSA-1111 high' "$BASE/inbox" || { show; return 1; }
    grep -q '弱点のほかの理由で落ちている所が 2 件あり' "$BASE/inbox" || { show; return 1; }
}

@test "advisory: the log of a job that succeeded and cannot be read is told as unread, not taken as a job with no line" {
    audit "runs[0]['conclusion'] = 'success'"
    state "del s['logs']['603']"
    look
    [ "$status" -eq 1 ] || { show; return 1; }
    [ "$(sent)" = 1 ] || { show; return 1; }
    grep -q '読めず、残る弱点を確かめられませんでした' "$BASE/inbox"
}


@test "advisory: what cannot be read of GitHub or of the registry is told as unread" {
    audit
    state "s['fail'] = ['check-runs']"
    look
    [ "$status" -eq 1 ] || { show github; return 1; }
    [ "$(sent)" = 1 ] || { show github; return 1; }
    rm -rf -- "${ROOT:?}/logs" "${BASE:?}/inbox"
    printf 'not: [valid\n' > "$ROOT/config/projects.yaml"
    look
    [ "$status" -eq 1 ] || { show registry; return 1; }
    [ "$(sent)" = 1 ] || { show registry; return 1; }
}

@test "advisory: no job of the dependencies, one still running, or a passed job with no line tells nobody" {
    local name setup
    while IFS='|' read -r name setup; do
        audit "$setup"
        look
        [ "$status" -eq 0 ] || { show "$name"; return 1; }
        [ "$(sent)" = 0 ] || { show "$name"; return 1; }
    done <<'EOF'
no such job|runs = runs[1:]
another app|runs[0]['app'] = {'id': 1}
still running|runs[0].update(status='in_progress', conclusion=None)
a passed job of before the line|runs[0]['conclusion'] = 'success'; text = 'all clean'
EOF
}

@test "advisory: a repository that is not a factory product is not looked at" {
    audit
    look plain
    [ "$status" -eq 0 ] || { show; return 1; }
    [ ! -e "$ROOT/fake/calls.jsonl" ]
    [ "$(sent)" = 0 ]
}

@test "advisory: with the flag off or absent nothing is read and nothing is written" {
    audit
    local setting
    for setting in 'features:\n' 'features:\n  advisory_watch: off\n' 'features:\n  advisory_watch: yes\n' 'other:\n  advisory_watch: on\n'; do
        printf "$setting" > "$ROOT/config/settings.yaml"
        look
        [ "$status" -eq 0 ] || { show "$setting"; return 1; }
    done
    [ ! -e "$ROOT/fake/calls.jsonl" ]
    [ ! -e "$ROOT/logs" ]
    [ "$(sent)" = 0 ]
}
