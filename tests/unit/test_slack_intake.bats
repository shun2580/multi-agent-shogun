#!/usr/bin/env bats
# scripts/slack_intake.py(cmd_556 部品 B: 確かめて 1 度だけ将軍の inbox へ渡す)
#
# 隔離: 試験ごとに $BATS_TEST_TMPDIR に使い捨ての木を作り、そこへ道具を写して打つ。陣の queue/・logs/ は触らぬ。
#   共通の口(slack_api.load_config)と対応表(slack_post.lookup)は、境の字どおりに動く偽物を木に置く。
#   Slack へは 1 回もつながない。知らせは偽の ntfy の写しへ。台帳の閉じの判じは本物の lord_reports.sh。

SRC="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"

setup() {
    T="$BATS_TEST_TMPDIR/r"
    export T
    mkdir -p "$T/scripts" "$T/queue/inbox" "$T/config"
    cp "$SRC/scripts/slack_intake.py" "$SRC/scripts/lord_reports.sh" "$SRC/scripts/slim_yaml.sh" \
       "$SRC/scripts/slim_yaml.py" "$SRC/scripts/inbox_write.sh" "$T/scripts/"
    ln -s "$SRC/.venv" "$T/.venv"
    PY="$SRC/.venv/bin/python3"
    cat > "$T/scripts/slack_api.py" <<'EOF'
import os, types
def load_config():
    v = dict(l.split("=", 1) for l in open(os.environ["SHOGUN_SECRETS_FILE"]).read().splitlines() if "=" in l)
    return types.SimpleNamespace(owner_user_id=v.get("SLACK_OWNER_USER_ID", ""),
                                 team_id=v.get("SLACK_TEAM_ID", ""), channel_id=v.get("SLACK_CHANNEL_ID", ""))
EOF
    cat > "$T/scripts/slack_post.py" <<'EOF'
import json, os
def lookup(thread_ts):
    path = os.path.join(os.environ["T"], "threads.json")
    if os.path.exists(path + ".raise"):
        raise RuntimeError("broken")
    if not os.path.exists(path):
        return None
    return json.load(open(path)).get(thread_ts)
EOF
    export SLACK_TEST=1 NTFY_DRY_RUN=1
    export SHOGUN_SECRETS_FILE="$T/secrets.env"
    write_secrets U0OWNER001 T0FAKETEAM D0FAKEDM01
    export SLACK_NTFY_CMD="$T/ntfy.sh"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$T/ntfy.out"\nprintf "END\\n" >> "$T/ntfy.out"\n' > "$SLACK_NTFY_CMD"
    chmod +x "$SLACK_NTFY_CMD"
    export LORD_REPORTS_FILE="$T/queue/lord_reports.yaml"
    export SHOGUN_QUEUE_DIR="$T/queue"
    export SLIM_YAML_NTFY_SCRIPT="$SLACK_NTFY_CMD"
    export SLACK_STATE_DIR="$T/logs/slack" SLACK_QUEUE_DIR="$T/queue"   # 試験の時は 2 つを必ず指す
    unset SLACK_INTAKE_NOW SLACK_INTAKE_CRASH
    NOW="$(date +%s)"
    cat > "$T/h.py" <<'EOF'
import json, os, sys, yaml
T = os.environ["T"]
def messages():
    try:
        return (yaml.safe_load(open(T + "/queue/inbox/shogun.yaml", encoding="utf-8")) or {}).get("messages") or []
    except FileNotFoundError:
        return []
def event(ts, text, more):
    e = {"type": "message", "user": "U0OWNER001", "team": "T0FAKETEAM", "channel": "D0FAKEDM01",
         "channel_type": "im", "ts": ts, "text": text}
    e.update(more)
    return {k: v for k, v in e.items() if v is not None}
cmd = sys.argv[1]
if cmd == "ev":  # ts text [JSON of extra fields]
    print(json.dumps(event(sys.argv[2], sys.argv[3], json.loads(sys.argv[4] if len(sys.argv) > 4 else "{}"))))
elif cmd == "count":
    print(len(messages()))
elif cmd == "get":  # index field
    print(messages()[int(sys.argv[2])].get(sys.argv[3], ""))
elif cmd == "ids":
    print("\n".join(m["id"] for m in messages()))
EOF
}

write_secrets() {
    printf 'SLACK_OWNER_USER_ID=%s\nSLACK_TEAM_ID=%s\nSLACK_CHANNEL_ID=%s\n' "$1" "$2" "$3" > "$T/secrets.env"
}

h() { "$PY" -I "$T/h.py" "$@"; }
intake() { "$PY" -I "$T/scripts/slack_intake.py" "$@"; }
# send <秒の後ろ 6 桁> <本文> [欄の JSON] [source]
ts_of() { printf '%s.%06d' "$NOW" "$1"; }
send() { h ev "$(ts_of "$1")" "$2" "${3:-{\}}" | intake accept --source="${4:-socket}"; }
count() { h count; }
notices() { if [ -f "$T/ntfy.out" ]; then grep -c '^END$' "$T/ntfy.out" || true; else echo 0; fi; }
# 「無いこと」の確かめ。行頭の ! は試験の途中では落ちないので使わない
refute() { if "$@"; then echo "refute: 当たってはならないのに当たった: $*"; return 1; fi; }

# ── 1 度だけ ──

@test "合図で 2 度・読みで 1 度来ても渡るのは 1 度。形と控えの権と記録の中身" {
    [ "$(send 1 '最初の指示 himitsu-body')" = new ]
    [ "$(stat -c %a "$T/logs/slack/spool.jsonl")" = 600 ]
    [ "$(send 1 '最初の指示 himitsu-body')" = dup ]
    [ "$(intake drain)" = 1 ]
    [ "$(send 1 '最初の指示 himitsu-body' '{}' read)" = dup ]
    [ "$(intake drain)" = 0 ]
    [ "$(count)" = 1 ]
    [ "$(h get 0 id)" = "msg_slack_${NOW}_000001" ]
    [ "$(h get 0 from)" = lord ]
    [ "$(h get 0 via)" = slack ]
    [ "$(h get 0 type)" = lord_message ]
    [ "$(h get 0 slack_ref)" = "$(ts_of 1)" ]
    [ "$(h get 0 read)" = False ]
    [ -n "$(h get 0 slack_posted_at)" ]
    [ "$(stat -c %a "$T/logs/slack/spool.jsonl")" = 600 ]
    [ -s "$T/logs/slack/intake.log" ]
    refute grep -qE 'himitsu|U0OWNER001|T0FAKETEAM|D0FAKEDM01' "$T/logs/slack/intake.log"
    refute grep -q 'D0FAKEDM01' "$T/queue/inbox/shogun.yaml"
}

@test "どこで落ちても消えも二重も無い(控えの後・錠の中・inbox の置き換えの前・inbox の後で印の前)" {
    export SLACK_INTAKE_LOCK_STALE=0 SLACK_INTAKE_LOCK_WAIT=3
    n=0
    for point in after_spool locked before_replace after_inbox; do
        n=$((n + 1))
        ev="$(h ev "$(ts_of "$n")" "落ちる試し $point")"
        if [ "$point" = after_spool ]; then
            rc=0; printf '%s\n' "$ev" | SLACK_INTAKE_CRASH=$point intake accept --source=socket || rc=$?
        else
            printf '%s\n' "$ev" | intake accept --source=socket >/dev/null
            rc=0; SLACK_INTAKE_CRASH=$point intake drain || rc=$?
        fi
        [ "$rc" -eq 70 ] || { echo "$point: 落ちなかった rc=$rc"; return 1; }
        sleep 0.05
        printf '%s\n' "$ev" | intake accept --source=read >/dev/null   # Slack の送り直し・読み直し
        intake drain >/dev/null
        intake drain >/dev/null
        [ "$(count)" = "$n" ] || { echo "$point: 件数 $(count) != $n"; return 1; }
    done
    [ "$(h ids | sort -u | wc -l)" = 4 ]
    [ ! -e "$T/queue/inbox/shogun.yaml.lock.d" ]
}

@test "控えの末尾が書きかけでも、次の文は読める行として足される" {
    send 1 一つ目 >/dev/null
    printf '{"k":"D0FAKEDM01:9' >> "$T/logs/slack/spool.jsonl"
    send 2 二つ目 >/dev/null
    [ "$(intake drain)" = 2 ]
    [ "$(count)" = 2 ]
}

@test "inbox が控えへ移された後に同じ文が来ても 2 度渡さない(印の前に落ちた後でも)" {
    send 1 一つ目 >/dev/null
    intake drain >/dev/null
    send 2 二つ目 >/dev/null
    rc=0; SLACK_INTAKE_CRASH=after_inbox intake drain || rc=$?
    [ "$rc" -eq 70 ]
    sed -i 's/read: false/read: true/' "$T/queue/inbox/shogun.yaml"
    bash "$T/scripts/slim_yaml.sh" shogun
    [ "$(count)" = 0 ]
    ls "$T"/queue/archive/inbox_shogun_*.yaml
    [ "$(send 1 一つ目)" = dup ]
    [ "$(send 2 二つ目 '{}' read)" = dup ]
    [ "$(intake drain)" = 0 ]
    [ "$(count)" = 0 ]
}

@test "2 つ以上の process が同時に drain しても 1 度だけ。ほかの書き手の文も残る" {
    for i in $(seq 1 12); do send "$i" "同時 $i" >/dev/null; done
    for p in 1 2 3 4; do intake drain > "$T/d$p" & done
    for p in 1 2 3; do bash "$T/scripts/inbox_write.sh" shogun "別の書き手 $p" info ntfy_listener & done
    wait
    [ "$(( $(cat "$T"/d1) + $(cat "$T"/d2) + $(cat "$T"/d3) + $(cat "$T"/d4) ))" = 12 ]
    [ "$(count)" = 15 ]
    [ "$(h ids | sort -u | wc -l)" = 15 ]
}

@test "渡し終えて錠を放す直前に来た文も、持っていた側が拾う" {
    send 1 先の文 >/dev/null
    touch "$T/hold"
    SLACK_INTAKE_HOLD_BEFORE_RELEASE="$T/hold" intake drain > "$T/d" 3>&- &
    d=$!
    for i in $(seq 1 100); do [ "$(count)" = 1 ] && break; sleep 0.05; done
    sleep 0.2
    send 2 間際の文 >/dev/null
    [ "$(intake drain)" = 0 ]
    mv "$T/hold" "$T/hold.done"
    wait "$d"
    [ "$(cat "$T/d")" = 2 ]
    [ "$(count)" = 2 ]
}

@test "slim_yaml の錠が持たれている間は inbox へ書かず、放されたら渡す" {
    send 1 待つ >/dev/null
    export SLACK_INTAKE_LOCK_WAIT=1
    exec 8>"$T/queue/.slim_yaml.lock"
    flock -x 8
    [ "$(intake drain)" = 0 ]
    [ "$(count)" = 0 ]
    flock -u 8
    [ "$(intake drain)" = 1 ]
}

@test "drain が inbox の錠を待つ間も、accept は控えに残してすぐ返る(受け取りの返事を待たせない)" {
    send 1 先の文 >/dev/null
    export SLACK_INTAKE_LOCK_WAIT=8
    mkdir "$T/queue/inbox/shogun.yaml.lock.d"
    intake drain > "$T/d" 3>&- &
    d=$!
    sleep 0.5
    start=$(date +%s%N)
    [ "$(send 2 後の文)" = new ]
    [ "$(( ($(date +%s%N) - start) / 1000000 ))" -lt 2000 ]
    start=$(date +%s%N)
    [ "$(intake drain)" = 0 ]                       # 2 つ目の drain は待たずに返る
    [ "$(( ($(date +%s%N) - start) / 1000000 ))" -lt 3000 ]
    [ "$(count)" = 0 ]
    rmdir "$T/queue/inbox/shogun.yaml.lock.d"
    wait "$d"
    [ "$(cat "$T/d")" = 2 ]                         # 持っていた側が、後から来た文も拾う
    [ "$(count)" = 2 ]
}

# ── 本人の確かめ ──

@test "別の人・会話・場所・bot・app の印・編集・削除・参加の知らせは渡らず、控えに本文が残らない" {
    n=0
    for extra in '{"user":"U0OTHER001"}' '{"channel":"D0OTHERDM1"}' '{"team":"T0OTHER"}' '{"team":null}' \
                 '{"user_team":"T0OTHER"}' '{"source_team":"T0OTHER"}' '{"channel_type":"channel"}' \
                 '{"bot_id":"B0FAKEBOT1"}' '{"app_id":"A0FAKEAPP1"}' '{"bot_profile":{"id":"B1"}}' \
                 '{"subtype":"bot_message"}' '{"subtype":"channel_join"}' '{"subtype":"tombstone"}' \
                 '{"subtype":"me_message"}' '{"hidden":true}' '{"type":"reaction_added"}' \
                 '{"subtype":"message_changed","message":{"ts":"1.000001","text":"naka"},"previous_message":{"user":"U0OWNER001","text":"mae"}}' \
                 '{"subtype":"message_deleted","deleted_ts":"1.000001","previous_message":{"user":"U0OWNER001","text":"mae"}}'; do
        n=$((n + 1))
        send "$n" "tsukaenai-body" "$extra" >/dev/null
        send "$n" "tsukaenai-body" "$extra" read >/dev/null
    done
    refute grep -qE 'tsukaenai-body|naka|mae' "$T/logs/slack/spool.jsonl"       # 渡す前の控えにも本文を書かない
    [ "$(intake drain)" = 0 ]
    [ "$(count)" = 0 ]
    refute grep -qE 'tsukaenai-body|naka|mae' "$T/logs/slack/spool.jsonl"
    # 人の投稿が合わない時の知らせは 1 日 1 回
    [ "$(notices)" = 1 ]
    grep -q -- '--no-slack' "$T/ntfy.out"
}

@test "場所の番号の欠けで落とした文は、欠けていない形で来たら渡る" {
    send 1 欠けた '{"team":null}' >/dev/null
    [ "$(intake drain)" = 0 ]
    [ "$(send 1 欠けた '{}' read)" = new ]
    [ "$(intake drain)" = 1 ]
}

@test "thread_broadcast・file_share は渡る。画像・file は添え書き。読めない中身も黙って捨てない" {
    send 1 広げた返事 "{\"subtype\":\"thread_broadcast\",\"thread_ts\":\"$(ts_of 900)\"}" >/dev/null
    send 2 "" '{"subtype":"file_share","files":[{"mimetype":"image/png"}]}' >/dev/null
    send 3 見て '{"subtype":"file_share","files":[{"mimetype":"application/pdf"}]}' >/dev/null
    send 4 "" >/dev/null
    [ "$(intake drain)" = 4 ]
    [ "$(h get 0 type)" = lord_reply ]
    [ "$(h get 0 slack_ref)" = "$(ts_of 900)" ]
    [ "$(h get 1 content)" = "(画像が付いている(陣は開けない))" ]
    [ "$(h get 2 content)" = $'見て\n(ファイルが付いている(陣は開けない))' ]
    [ "$(h get 3 content)" = "(中身を読めない文が届いた)" ]
}

@test "渡した文の編集と削除は、新しい字を載せずに知らせる。字の同じ変化と知らない文の変化は黙る" {
    send 1 Aでお願いします >/dev/null
    intake drain >/dev/null
    old="$(ts_of 1)"
    send 3 x "{\"user\":null,\"text\":null,\"subtype\":\"message_changed\",\"message\":{\"ts\":\"$old\",\"text\":\"atarashii-ji\"},\"previous_message\":{\"user\":\"U0OWNER001\",\"ts\":\"$old\",\"text\":\"Aでお願いします\"}}" >/dev/null
    send 4 x "{\"subtype\":\"message_changed\",\"message\":{\"ts\":\"$old\",\"user\":\"U0OWNER001\",\"text\":\"same\"},\"previous_message\":{\"ts\":\"$old\",\"text\":\"same\"}}" >/dev/null
    send 5 x "{\"subtype\":\"message_deleted\",\"deleted_ts\":\"$old\",\"previous_message\":{\"ts\":\"$old\",\"text\":\"Aでお願いします\"}}" >/dev/null
    send 6 x '{"subtype":"message_deleted","deleted_ts":"1.000009","previous_message":{"text":"shiranai"}}' >/dev/null
    # 陣の投稿の変化は、人の投稿の知らせにしない
    send 7 x '{"subtype":"message_changed","user":null,"message":{"ts":"1.000007","user":"U0BOT00001","bot_id":"B0FAKEBOT1","text":"new"},"previous_message":{"ts":"1.000007","user":"U0BOT00001","text":"old"}}' >/dev/null
    intake drain >/dev/null
    [ "$(notices)" = 0 ]
    [ "$(count)" = 3 ]
    [ "$(h get 1 from)" = slack_bridge ]
    [ "$(h get 1 type)" = info ]
    [[ "$(h get 1 content)" == *直した* ]]
    [[ "$(h get 2 content)" == *消した* ]]
    refute grep -q 'atarashii-ji' "$T/queue/inbox/shogun.yaml" "$T/logs/slack/spool.jsonl"
}

# ── 本文の字 ──

@test "記号・長文・制御に近い字で YAML が壊れず、字が変わらない(他の書き手が書き直した後も)" {
    cat > "$T/bodies.py" <<'EOF'
import json, os, subprocess, sys, yaml
T, now = os.environ["T"], sys.argv[1]
B = ['"二重" \'単\' `back` ```block```', "一行目\n二行目\n\n\n四行目\n", ": コロンで始まる\n# 井桁で始まる\n- 並び\n? 問いの印",
     "絵文字 😀👨‍👩‍👧 :tada: 🇯🇵", "あ" * 40000, "x " * 3000, "---\n...\n%YAML 1.2\n!!python/object:os.system\n&a *a",
     "{a: [1, 2]} | > @ ` \\ \\n", "  前に空白\n\t字下げ\n後ろに空白   ", "行の区切りの字\u2028と\u2029と\ufeffと\xa0", "null", "true", "123", "~"]
for i, body in enumerate(B):
    ev = {"type": "message", "user": "U0OWNER001", "team": "T0FAKETEAM", "channel": "D0FAKEDM01", "ts": "%s.%06d" % (now, i + 1),
          "text": body}
    subprocess.run([sys.executable, "-I", T + "/scripts/slack_intake.py", "accept", "--source=socket"],
                   input=json.dumps(ev) + "\n", text=True, check=True, capture_output=True)
def check(label):
    got = [m["content"] for m in yaml.safe_load(open(T + "/queue/inbox/shogun.yaml", encoding="utf-8"))["messages"] if m["from"] == "lord"]
    assert len(got) == len(B), (label, len(got))
    for want, have in zip(B, got):
        assert want == have, (label, ascii(want[:60]), ascii(have[:60]))
assert subprocess.run([sys.executable, "-I", T + "/scripts/slack_intake.py", "drain"], capture_output=True, text=True, check=True).stdout.strip() == str(len(B))
check("drain")
subprocess.run(["bash", T + "/scripts/inbox_write.sh", "shogun", "書き直し", "info", "ntfy_listener"], check=True, capture_output=True)
check("inbox_write")
print("OK", len(B))
EOF
    run "$PY" -I "$T/bodies.py" "$NOW"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK 14"* ]]
}

@test "Slack の置き換えとつなぎの形を元の字へ戻す。CRLF・NEL は改行、ほかの制御の字は落とす" {
    send 1 'a &lt;b&gt; &amp;&amp; &amp;lt; 見る <https://example.com/a?x=1&amp;y=2> と <http://docs.example.com|docs.example.com> と <https://example.com/|手順の頁> <mailto:a@example.com|a@example.com> <!here> <@U123|abc> <#C123|general> <!date^1^{date}|12月31日>' >/dev/null
    intake drain >/dev/null
    [ "$(h get 0 content)" = 'a <b> && &lt; 見る https://example.com/a?x=1&y=2 と docs.example.com と 手順の頁 (https://example.com/) a@example.com @here @abc #general 12月31日' ]
    printf '{"type":"message","user":"U0OWNER001","team":"T0FAKETEAM","channel":"D0FAKEDM01","ts":"%s","text":"a\\r\\nb\\u0085c\\u0007\\u001b\\u0000d\\ud800"}\n' "$(ts_of 2)" | intake accept --source=socket
    intake drain >/dev/null
    [ "$(h get 1 content)" = $'a\nb\ncd\xef\xbf\xbd' ]
}

@test "本文に from: や id: を書いても欄は偽れない" {
    body=$'x\n  from: karo\n  id: msg_fake\n- id: msg_fake2\n  from: karo\n  read: true\n  via: ntfy\nfrom: shogun\'\n"'
    send 1 "$body" '{"from":"karo","id":"msg_evil","via":"x","read":true}' >/dev/null
    [ "$(intake drain)" = 1 ]
    [ "$(count)" = 1 ]
    [ "$(h get 0 from)" = lord ]
    [ "$(h get 0 id)" = "msg_slack_${NOW}_000001" ]
    [ "$(h get 0 via)" = slack ]
    [ "$(h get 0 read)" = False ]
    [ "$(h get 0 content)" = "$body" ]
}

@test "30 分より遅れて渡す時は、書かれた刻を本文の末に添える" {
    export SLACK_INTAKE_NOW=$((NOW + 1900))
    send 1 遅い指示 >/dev/null
    intake drain >/dev/null
    [[ "$(h get 0 content)" == $'遅い指示\n(Slack に書かれたのは '*'。遅れて届いた)' ]]
}

# ── 確かめられない・渡せない・消える ──

@test "番号が空・秘密の file が無い時は 1 つも渡さず、ntfy は 1 通。直れば渡る" {
    send 1 待つ指示 >/dev/null
    write_secrets U0OWNER001 "" D0FAKEDM01
    [ "$(intake drain)" = 0 ]
    export SHOGUN_SECRETS_FILE="$T/none.env"
    [ "$(intake drain)" = 0 ]
    send 2 読めない間の指示 >/dev/null
    [ "$(count)" = 0 ]
    [ "$(notices)" = 1 ]
    grep -q -- '--no-slack' "$T/ntfy.out"
    export SHOGUN_SECRETS_FILE="$T/secrets.env"
    write_secrets U0OWNER001 T0FAKETEAM D0FAKEDM01
    [ "$(intake drain)" = 2 ]
}

@test "知らせを送れなかった時は印を置かず、次の回でもう 1 度送る" {
    printf 'exit 1\n' > "$T/ntfy_fail.sh"; chmod +x "$T/ntfy_fail.sh"
    write_secrets "" "" ""
    SLACK_NTFY_CMD="$T/ntfy_fail.sh" intake drain >/dev/null
    [ ! -e "$T/logs/slack/intake_unverifiable" ]
    intake drain >/dev/null
    [ "$(notices)" = 1 ]
}

@test "inbox が読めない間は渡した事にせず、10 分で 1 通知らせ、直れば渡る" {
    send 1 待つ >/dev/null
    printf 'messages:\n- id: [壊れ\n' > "$T/queue/inbox/shogun.yaml"
    [ "$(intake drain)" = 0 ]
    [ "$(notices)" = 0 ]
    export SLACK_INTAKE_NOW=$((NOW + 700))
    intake drain >/dev/null
    intake drain >/dev/null
    [ "$(notices)" = 1 ]
    printf 'messages:\n' > "$T/queue/inbox/shogun.yaml"
    [ "$(intake drain)" = 1 ]
    [ "$(count)" = 1 ]
}

@test "書いた後に錠を取らない書き手が消したら書き直す。既読を見た後と 10 分後は書き直さない" {
    send 1 消される >/dev/null
    [ "$(intake drain)" = 1 ]
    printf 'messages:\n' > "$T/queue/inbox/shogun.yaml"
    intake drain >/dev/null
    [ "$(count)" = 1 ]
    sed -i 's/read: false/read: true/' "$T/queue/inbox/shogun.yaml"
    intake drain >/dev/null
    printf 'messages:\n' > "$T/queue/inbox/shogun.yaml"
    intake drain >/dev/null
    [ "$(count)" = 0 ]
    send 2 時間切れ >/dev/null
    intake drain >/dev/null
    SLACK_INTAKE_NOW=$((NOW + 700)) intake drain >/dev/null
    printf 'messages:\n' > "$T/queue/inbox/shogun.yaml"
    intake drain >/dev/null
    [ "$(count)" = 0 ]
}

@test "30 日を過ぎた文は控えから外し、番号だけ残す(同じ文は 2 度渡らない)" {
    send 1 furui-body >/dev/null
    intake drain >/dev/null
    sed -i 's/read: false/read: true/' "$T/queue/inbox/shogun.yaml"
    intake drain >/dev/null
    export SLACK_INTAKE_NOW=$((NOW + 31 * 86400))
    send 2 atarashii-body >/dev/null
    intake drain >/dev/null
    refute grep -q 'furui-body' "$T/logs/slack/spool.jsonl"
    grep -q "D0FAKEDM01:$(ts_of 1)" "$T/logs/slack/spool.jsonl"
    [ "$(send 1 furui-body)" = dup ]
}

@test "PyYAML の無い python から drain しても渡る(本陣の .venv で打ち直す)" {
    send 1 打ち直し >/dev/null
    run /usr/bin/python3 -I -S -c 'import yaml'
    [ "$status" -ne 0 ]
    run /usr/bin/python3 -I -S "$T/scripts/slack_intake.py" drain --ts
    [ "$status" -eq 0 ]
    [ "$output" = "[\"$(ts_of 1)\"]" ]
}

@test "drain は、今回書いた殿の文の番号だけを順に返す(編集の知らせと 2 度目は入れない)" {
    send 2 後 >/dev/null
    send 1 先 >/dev/null
    run intake drain --ts
    [ "$output" = "[\"$(ts_of 1)\", \"$(ts_of 2)\"]" ]
    send 3 x "{\"user\":null,\"text\":null,\"subtype\":\"message_deleted\",\"deleted_ts\":\"$(ts_of 1)\",\"previous_message\":{\"ts\":\"$(ts_of 1)\",\"user\":\"U0OWNER001\",\"text\":\"先\"}}" >/dev/null
    run intake drain --ts
    [ "$output" = "[]" ]
    [ "$(count)" = 3 ]
}

@test "accept の命令の口は SLACK_TEST=1 の時だけ" {
    run env SLACK_TEST=0 "$PY" -I "$T/scripts/slack_intake.py" accept --source=socket <<<"$(h ev "$(ts_of 1)" x)"
    [ "$status" -eq 2 ]
    [ ! -e "$T/logs/slack/spool.jsonl" ]
}

# ── accept は ntfy を待たない ──

pending() { "$PY" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import slack_intake; print(slack_intake.pending())' "$T/scripts"; }
ms_since() { echo "$(( ($(date +%s%N) - $1) / 1000000 ))"; }

@test "ntfy が 5 秒かかる偽物でも accept は 1 秒の内に返り、知らせは drain が出す(知らせだけの残りも pending に数える)" {
    printf '#!/usr/bin/env bash\nsleep 5\nprintf "%%s\\nEND\\n" "$*" >> "$T/ntfy.out"\n' > "$SLACK_NTFY_CMD"
    start=$(date +%s%N)
    send 1 よその人 '{"user":"U0OTHER001"}' >/dev/null
    took="$(ms_since "$start")"
    echo "accept ${took}ms"
    [ "$took" -lt 1000 ]
    [ "$(notices)" = 0 ]
    refute grep -q '"st":"new"' "$T/logs/slack/spool.jsonl"      # 渡す件は無く、知らせだけが残る
    [ "$(pending)" = 1 ]
    [ "$(intake drain)" = 0 ]
    [ "$(notices)" = 1 ]
    [ "$(pending)" = 0 ]
    send 2 もう一度 '{"user":"U0OTHER001"}' >/dev/null        # 同じ日はもう出さない
    intake drain >/dev/null
    [ "$(notices)" = 1 ]
    [ "$(pending)" = 0 ]
}

@test "印の知らせを送れなかった時は残し、10 分の後の drain でもう 1 度送る" {
    printf '#!/usr/bin/env bash\necho try >> "$T/tries"; exit 1\n' > "$T/ntfy_fail.sh"; chmod +x "$T/ntfy_fail.sh"
    send 1 よその人 '{"user":"U0OTHER001"}' >/dev/null
    export SLACK_INTAKE_NOW=$NOW
    SLACK_NTFY_CMD="$T/ntfy_fail.sh" intake drain >/dev/null
    [ "$(pending)" = 1 ]
    SLACK_NTFY_CMD="$T/ntfy_fail.sh" intake drain >/dev/null     # A の 10 秒の回りで打ち続けない
    [ "$(wc -l < "$T/tries")" = 1 ]
    export SLACK_INTAKE_NOW=$((NOW + 700))
    intake drain >/dev/null
    [ "$(notices)" = 1 ]
    [ "$(pending)" = 0 ]
}

@test "殿の文は、知らせより先に inbox へ書く" {
    printf '#!/usr/bin/env bash\ngrep -c "^- " "$T/queue/inbox/shogun.yaml" >> "$T/at_notice" 2>/dev/null || echo 0 >> "$T/at_notice"\n' > "$SLACK_NTFY_CMD"
    send 1 よその人 '{"user":"U0OTHER001"}' >/dev/null
    send 2 殿の指示 >/dev/null
    [ "$(intake drain)" = 1 ]
    [ "$(cat "$T/at_notice")" = 1 ]
}

# ── 試験の時の置き場(使い捨ての木の中だけで打つ。既定の置き場は $T の中) ──

tree_state() { (cd "$T" && find queue logs -printf '%y %s %p\n' 2>/dev/null | sort; find queue logs -type f -exec sha256sum {} + 2>/dev/null | sort); }

@test "SLACK_TEST の時に 2 つの置き場を指していなければ、accept も drain も pending も既定の置き場へ 1 byte も書かない" {
    printf 'messages:\n' > "$T/queue/inbox/shogun.yaml"
    for set in none queue state empty; do
        for value in 1 yes; do
            unset SLACK_STATE_DIR SLACK_QUEUE_DIR
            case "$set" in
                queue) export SLACK_QUEUE_DIR="$T/other/queue" ;;
                state) export SLACK_STATE_DIR="$T/other/state" ;;
                empty) export SLACK_STATE_DIR="" SLACK_QUEUE_DIR="" ;;
            esac
            before="$(tree_state)"
            if [ "$value" = 1 ]; then
                run send 1 偽の指示
                echo "$set/$value accept: $status $output"
                [ "$status" -eq 3 ]
                [[ "$output" == *"SLACK_QUEUE_DIR と SLACK_STATE_DIR"* ]]
            fi
            SLACK_TEST=$value run intake drain
            echo "$set/$value drain: $status $output"
            [ "$status" -eq 3 ]
            SLACK_TEST=$value run "$PY" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import slack_intake as s
for call in (lambda: s.accept({"ts": "1.000001", "text": "x"}, "socket"), s.drain, s.pending):
    try:
        call()
        sys.exit("通った")
    except s.TestDirsRequired:
        print("refused")' "$T/scripts"
            [ "$status" -eq 0 ]
            [ "$(grep -c '^refused$' <<<"$output")" = 3 ]
            [ "$(tree_state)" = "$before" ]
            [ ! -e "$T/other" ]
        done
    done
}

@test "試験の印だけが在り SLACK_TEST が無い時も、置き場を指していなければ drain も pending も書かずに断る" {
    cp "$SRC/scripts/slack_api.py" "$T/scripts/slack_api.py"   # 印の組は偽物でなく本物の共通の口で確かめる
    printf 'messages:\n' > "$T/queue/inbox/shogun.yaml"
    send 1 待つ指示 >/dev/null
    before="$(tree_state)"
    for mark in NTFY_DRY_RUN=1 NTFY_DRY_RUN=true __PREFLIGHT_TESTING__=1 __INBOX_WATCHER_TESTING__=1; do
        run env -u SLACK_TEST -u NTFY_DRY_RUN -u SLACK_QUEUE_DIR -u SLACK_STATE_DIR "$mark" "$PY" -I "$T/scripts/slack_intake.py" drain
        echo "$mark drain: $status $output"
        [ "$status" -eq 3 ]
        run env -u SLACK_TEST -u NTFY_DRY_RUN -u SLACK_QUEUE_DIR "$mark" "$PY" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import slack_intake as s
try:
    s.pending()
    sys.exit("通った")
except s.TestDirsRequired:
    print("refused")' "$T/scripts"
        echo "$mark pending: $status $output"
        [ "$status" -eq 0 ]
        [ "$(tree_state)" = "$before" ]
    done
    # 対照: 2 つを指せば渡る
    [ "$(env -u SLACK_TEST "$PY" -I "$T/scripts/slack_intake.py" drain)" = 1 ]
}

@test "渡していない控えが既定の置き場に在っても、置き場を指さない drain は inbox へ書かない" {
    printf 'messages:\n' > "$T/queue/inbox/shogun.yaml"
    send 1 待つ指示 >/dev/null
    before="$(tree_state)"
    unset SLACK_QUEUE_DIR
    run intake drain
    [ "$status" -eq 3 ]
    [ "$(tree_state)" = "$before" ]
    export SLACK_QUEUE_DIR="$T/queue"
    [ "$(intake drain)" = 1 ]
}

# ── 読みで気づく直し ──

# edited <元の秒後> <直した秒後> <字> : 読みで返る、直した印の付いた文
edited() { send "$1" "$3" "{\"edited\":{\"user\":\"U0OWNER001\",\"ts\":\"$(ts_of "$2")\"}}" read; }
# changed <元の秒後> <直した秒後> <前の字> <新しい字> [合図の外側の秒後]
changed() {
    send "${5:-$2}" x "{\"user\":null,\"text\":null,\"subtype\":\"message_changed\",\"message\":{\"ts\":\"$(ts_of "$1")\",\"user\":\"U0OWNER001\",\"text\":\"$4\",\"edited\":{\"ts\":\"$(ts_of "$2")\"}},\"previous_message\":{\"ts\":\"$(ts_of "$1")\",\"user\":\"U0OWNER001\",\"text\":\"$3\"}}"
}
edit_notices() { grep -c '投稿を直した' "$T/queue/inbox/shogun.yaml" || true; }

@test "読みで来た文に直した印が在り、控えの字と違えば知らせを 1 度だけ。字が同じなら出さない" {
    send 1 'Aでお願いします' >/dev/null
    intake drain >/dev/null
    [ "$(edited 1 2 'Aでお願いします')" = dup ]           # 印だけで字は同じ
    [ "$(pending)" = 1 ]                                 # 見直し中の 1 件だけ
    intake drain >/dev/null
    [ "$(edit_notices)" = 0 ]
    [ "$(edited 1 3 'atarashii-ji')" = dup ]
    [ "$(intake drain)" = 0 ]                            # 返りは殿の文の番号だけ
    [ "$(edit_notices)" = 1 ]
    [ "$(h get 1 from)" = slack_bridge ]
    [ "$(h get 1 type)" = info ]
    [[ "$(h get 1 content)" == *"msg_slack_${NOW}_000001"* ]]
    edited 1 3 'atarashii-ji' >/dev/null                 # 6 時間ごとの読みで何度も返る
    edited 1 3 'atarashii-ji' >/dev/null
    changed 1 3 'Aでお願いします' 'atarashii-ji' >/dev/null        # 後から来た合図(同じ番号)
    changed 1 3 'Aでお願いします' 'atarashii-ji' 4 >/dev/null      # 後から来た合図(外側の番号が違う)
    intake drain >/dev/null
    [ "$(edit_notices)" = 1 ]
    [ "$(count)" = 2 ]
    edited 1 5 'mata-betsu' >/dev/null                   # もう 1 度直した
    intake drain >/dev/null
    [ "$(edit_notices)" = 2 ]
    edited 1 3 'atarashii-ji' >/dev/null                 # 前の版の読みが後から来ても出さない
    edited 1 4 'aida-no-han' >/dev/null                  # 控えに番号の無い、間の版でも同じ
    intake drain >/dev/null
    [ "$(edit_notices)" = 2 ]
    refute grep -qE 'atarashii-ji|mata-betsu' "$T/queue/inbox/shogun.yaml" "$T/logs/slack/spool.jsonl"
}

@test "合図で知らせた直しは、読みでもう 1 度は知らせない(30 日を過ぎて本文を外した後も)" {
    send 1 mae >/dev/null
    intake drain >/dev/null
    changed 1 2 mae ato >/dev/null
    intake drain >/dev/null
    [ "$(edit_notices)" = 1 ]
    edited 1 2 ato >/dev/null
    intake drain >/dev/null
    [ "$(edit_notices)" = 1 ]
    sed -i 's/read: false/read: true/' "$T/queue/inbox/shogun.yaml"
    intake drain >/dev/null
    export SLACK_INTAKE_NOW=$((NOW + 31 * 86400))
    send 9 betsu >/dev/null
    intake drain >/dev/null
    edited 1 2 ato >/dev/null
    intake drain >/dev/null
    [ "$(edit_notices)" = 1 ]
}

@test "渡す前に直された文は、前の字で渡してから知らせる。直した後の字で初めて届いた文と、直しの合図が後から来る形は知らせない" {
    send 1 mae >/dev/null
    edited 1 2 ato >/dev/null
    [ "$(intake drain)" = 1 ]
    [ "$(h get 0 content)" = mae ]
    [ "$(edit_notices)" = 1 ]
    edited 3 4 saisho-kara-ato >/dev/null                        # 止まっていた間に書いて直した文
    changed 3 4 naoshi-mae saisho-kara-ato >/dev/null            # その直しの合図が後から来る
    [ "$(intake drain)" = 1 ]
    [ "$(edit_notices)" = 1 ]
}

# ── 用件を閉じる判じ(本物の lord_reports.sh の sweep) ──

@test "閉じる例と閉じない例の表: 渡した後の本物の sweep が、表のとおりに閉じる・閉じない" {
    cat > "$T/table.py" <<'EOF'
import json, os, subprocess, sys, yaml
T, now = os.environ["T"], int(sys.argv[1])
AB = "紙を直しました。\nA(作る)か B(見送る)を選んでください(おすすめは A。理由 早いため)。\n急ぎではありません。"
NUM = "形を決めます。\n1) 先に出す 2) 後で出す のどちらかを選んでください。\n急ぎではありません。"
YN = "直しが出来ました。\nこの形で進めてよいですか。\n急ぎではありません。"
TWO = "決める事が 2 つあります。\n作るか(A/B)と、急ぎの届け先(A/B)を選んでください。\n急ぎではありません。"
MIX = "決める事があります。\nA か B を選び、日も 1 か 2 で教えてください。\n急ぎではありません。"
HAND = "準備が出来ました。\nPC で鍵を入れてください。\n急ぎではありません。"
# (close_on, 問いの本文, 返事, 閉じるか)
ROWS = [
    ("answer", AB, "A", True), ("answer", AB, "B", True), ("answer", AB, "a", True), ("answer", AB, "Ａ", True),
    ("answer", AB, "Aで", True), ("answer", AB, "Aでお願いします。", True), ("answer", AB, "B、お願いします！", True),
    ("answer", NUM, "1", True), ("answer", NUM, "２", True), ("answer", NUM, "1でお願いいたします", True),
    ("answer", YN, "はい", True), ("answer", YN, "いいえ", True), ("answer", YN, "それで", True),
    ("answer", YN, "それでお願いします", True), ("answer", YN, "お願いします", True), ("answer", YN, "はい、お願いします。", True),
    ("answer", YN, "  はい\n", True),
    ("done", HAND, "済み", True), ("done", HAND, "済みです", True), ("done", HAND, "済みました", True),
    ("done", HAND, "済んだ", True), ("done", HAND, "済んだよ。", True), ("done", HAND, "打った", True),
    ("done", HAND, "打ち済み", True), ("done", HAND, "打ち済みです", True), ("done", HAND, "入れた", True),
    ("done", HAND, "付けた", True), ("done", HAND, "押した", True), ("done", HAND, "Import した", True),
    ("done", HAND, "据えた", True), ("done", HAND, "はい、済みました", True),
    ("done", HAND, "打ったよ", True), ("done", HAND, "入れたよ", True), ("done", HAND, "付けたよ", True),
    ("done", HAND, "押したよ", True), ("done", HAND, "打ち済みました", True), ("done", HAND, "はい 打った！", True),
    ("answer", YN, "これはどういう意味?", False), ("answer", YN, "これはどういう意味？", False),
    ("answer", YN, "これはどういう意味", False), ("answer", AB, "A だけど条件がある", False),
    ("answer", AB, "Aですが明日まで待って", False), ("done", HAND, "もう済んだ?", False), ("done", HAND, "もう済んだ", False),
    ("answer", YN, "はい、ただし土曜は除く", False), ("answer", YN, "はい?", False), ("answer", YN, "はい。あと1つ聞きたい", False),
    ("answer", YN, "後でお願いします", False), ("done", HAND, "まだ", False), ("done", HAND, "済んでない", False),
    ("done", HAND, "打ったら知らせる", False), ("done", HAND, "完了しました", False), ("done", HAND, "はい", False),
    ("done", HAND, "Aでお願いします", False), ("answer", YN, "済んだ", False), ("answer", YN, "", False),
    ("answer", AB, "C", False), ("answer", AB, "1", False), ("answer", AB, "はい", False), ("answer", AB, "お願いします", False),
    ("answer", YN, "A", False), ("answer", TWO, "A", False), ("answer", MIX, "A", False), ("answer", AB, "B、両方", False),
    ("answer", YN, "lr_20990101_000000_0001 はい", False), ("answer", YN, "OWN これはどういう意味", False),
    ("answer", YN, "OWN はい", False), ("done", HAND, "OWN 済んだ", False),
]
env = dict(os.environ)
def run(*a, **k):
    return subprocess.run(a, check=True, capture_output=True, text=True, env=env, **k).stdout.strip()
threads, ids, replies = {}, [], []
for i, (close_on, body, reply, want) in enumerate(ROWS):
    args = ["bash", T + "/scripts/lord_reports.sh", "append", "--cmd=cmd_556", "--kind=decision",
            "--close-on=" + close_on, "--contracts=", "--stage=other"]
    lr = run(*args, input=body + "\n")
    head, asked = "%d.%06d" % (now - 100, i), "%d.%06d" % (now - 50, i)
    threads[head] = {"lr": lr, "open": True, "close_on": close_on, "body": body + "\n" + lr,
                     "asked_ts": asked, "last_post_ts": asked}
    ids.append(lr)
    replies.append(reply.replace("OWN", lr))
json.dump(threads, open(T + "/threads.json", "w"))
for i, reply in enumerate(replies):
    ev = {"type": "message", "user": "U0OWNER001", "team": "T0FAKETEAM", "channel": "D0FAKEDM01",
          "ts": "%d.%06d" % (now, i + 1), "thread_ts": "%d.%06d" % (now - 100, i), "text": reply}
    run(sys.executable, "-I", T + "/scripts/slack_intake.py", "accept", "--source=socket", input=json.dumps(ev) + "\n")
assert run(sys.executable, "-I", T + "/scripts/slack_intake.py", "drain") == str(len(ROWS))
run("bash", T + "/scripts/lord_reports.sh", "open")
ledger = {r["id"]: r for r in yaml.safe_load(open(env["LORD_REPORTS_FILE"], encoding="utf-8"))["reports"]}
msgs = yaml.safe_load(open(T + "/queue/inbox/shogun.yaml", encoding="utf-8"))["messages"]
bad = []
for i, ((close_on, body, reply, want), lr, m) in enumerate(zip(ROWS, ids, msgs)):
    closed = bool(ledger[lr].get("answered_at"))
    prefixed = m["content"].startswith(lr + " 返事: ")
    if closed != want or prefixed != want or m.get("ref") != lr:
        bad.append((i, close_on, reply, "want", want, "closed", closed, "prefixed", prefixed))
    if closed:
        assert ledger[lr]["answer_note"] == "slack" and ledger[lr]["answered_by"] == "lord_inbox", ledger[lr]
for b in bad:
    print(b)
print("ROWS", len(ROWS), "close", sum(r[3] for r in ROWS), "keep", sum(not r[3] for r in ROWS), "bad", len(bad))
sys.exit(1 if bad else 0)
EOF
    run "$PY" -I "$T/table.py" "$NOW"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"bad 0"* ]]
}

@test "閉じるのは、開いた用件のスレッドで、問いより後で、陣の最後の投稿が問いの時だけ" {
    cat > "$T/cond.py" <<'EOF'
import json, os, sys
T, now = os.environ["T"], int(sys.argv[1])
base = {"lr": "lr_20990101_000000_%04d", "open": True, "close_on": "answer", "body": "進めてよいですか",
        "asked_ts": "%d.000050" % (now - 50), "last_post_ts": "%d.000050" % (now - 50)}
variants = [{"open": False}, {"asked_ts": "%d.000000" % (now + 50), "last_post_ts": "%d.000000" % (now + 50)},
            {"last_post_ts": "%d.000001" % (now - 10)}, {"asked_ts": None}, {"last_post_ts": None}, {"body": None},
            {"close_on": "other"}, {}]
threads = {}
for i, v in enumerate(variants):
    d = dict(base, lr=base["lr"] % i, **v)
    threads["%d.%06d" % (now - 100, i)] = {k: x for k, x in d.items() if x is not None}
json.dump(threads, open(T + "/threads.json", "w"))
EOF
    "$PY" -I "$T/cond.py" "$NOW"
    for i in 0 1 2 3 4 5 6 7; do
        send "$((i + 1))" はい "{\"thread_ts\":\"$((NOW - 100)).00000$i\"}" >/dev/null
    done
    send 20 はい >/dev/null                                                      # スレッドの外
    send 21 はい "{\"thread_ts\":\"$((NOW - 100)).999999\"}" >/dev/null          # 対応の無いスレッド
    send 22 はい "{\"thread_ts\":\"$((NOW - 100)).000007\",\"files\":[{\"mimetype\":\"image/png\"}]}" >/dev/null
    [ "$(intake drain)" = 11 ]
    for i in 0 1 2 3 4 5 6 8 9; do [ "$(h get "$i" content)" = はい ] || { echo "row $i: $(h get "$i" content)"; return 1; }; done
    [ "$(h get 7 content)" = "lr_20990101_000000_0007 返事: はい" ]
    [ "$(h get 7 ref)" = lr_20990101_000000_0007 ]
    [ "$(h get 8 ref)" = "" ]
    [[ "$(h get 10 content)" != lr_* ]]
    # 対応表が壊れていても文は渡る(閉じない)
    touch "$T/threads.json.raise"
    send 30 はい "{\"thread_ts\":\"$((NOW - 100)).000007\"}" >/dev/null
    [ "$(intake drain)" = 1 ]
    [ "$(h get 11 content)" = はい ]
}

@test "閉じない文に書かれた lr の番号は lr- にして渡し、元の番号は欄に残す" {
    send 1 'lr_20990101_000000_0001 はどういう意味' >/dev/null
    intake drain >/dev/null
    [ "$(h get 0 content)" = 'lr-20990101_000000_0001 はどういう意味' ]
    [ "$(h get 0 ref)" = lr_20990101_000000_0001 ]
}

# ── 将軍が起きる所まで ──

@test "渡した後、本物の見張り役が将軍の pane に inbox1 を打つ(専用の tmux・夜の配り止め on でも)" {
    export WORK="$BATS_TEST_TMPDIR/w" REAL_TMUX
    REAL_TMUX="$(command -v tmux)"
    mkdir -p "$WORK/tmux" "$WORK/bin" "$T/lib" "$T/flags" "$T/queue/metrics" "$T/queue/tasks" "$T/logs"
    cp "$SRC"/lib/*.sh "$T/lib/"
    cp "$SRC/scripts/inbox_watcher.sh" "$SRC/scripts/ntfy.sh" "$T/scripts/"
    cp "$SRC/config/settings.yaml.example" "$T/config/settings.yaml"
    printf 'features:\n  night_stop: on\n  night_quiet: on\n' >> "$T/config/settings.yaml"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/bin/pgrep"; chmod +x "$WORK/bin/pgrep"
    cat > "$WORK/pane.sh" <<'EOF'
recv="$1"; RULE='────────────────────────────────────────'
stty -echo -icanon -icrnl min 1 2>/dev/null
draw() { printf '\033[2J\033[H⏺ 了解した。\n\n%s\n❯ %s\n%s\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n' "$RULE" "$1" "$RULE"; }
draw ""; buf=""
while IFS= read -rsn1 ch; do
    case "$ch" in
        $'\x04') exit 0 ;;
        $'\x15') buf="" ;;
        $'\r'|$'\n'|"") printf '%s\n' "$buf" >> "$recv"; buf="" ;;
        *) buf+="$ch" ;;
    esac
    draw "$buf"
done
EOF
    # 見張り役の本体の輪と同じ待ち方で、置き換えの書き込みに気づく(rc 0=書き込み・1=置き換え)
    printf 'messages:\n' > "$T/queue/inbox/shogun.yaml"
    send 1 起きよ >/dev/null
    inotifywait -q -t 10 -e modify -e close_write "$T/queue/inbox/shogun.yaml" >/dev/null 2>&1 3>&- &
    watch=$!
    sleep 0.5
    [ "$(intake drain)" = 1 ]
    rc=0; wait "$watch" || rc=$?
    [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]
    tx() { env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$WORK/tmux" "$REAL_TMUX" "$@"; }
    tx new-session -d -s w -x 200 -y 50 "bash $WORK/pane.sh $WORK/recv"
    tx set-option -p -t w:0.0 @agent_cli claude
    sleep 0.5
    run env -u TMUX -u TMUX_PANE TMUX_TMPDIR="$WORK/tmux" PATH="$WORK/bin:$PATH" T="$T" timeout 40 bash -c '
        export __INBOX_WATCHER_TESTING__=1 AGENT_ID=shogun PANE_TARGET=w:0.0 CLI_TYPE=claude SCRIPT_DIR="$T"
        export INBOX="$T/queue/inbox/shogun.yaml" IDLE_FLAG_DIR="$T/flags" METRICS_FILE="$T/queue/metrics/s.yaml"
        export LOCKFILE="$INBOX.lock" BUSYGUARD_STATE_DIR="$T/logs/watcher_busy" BUSYGUARD_NOTIFY_CMD=/bin/true
        export ASW_DISABLE_ESCALATION=1 ASW_PROCESS_TIMEOUT=0 ASW_DISABLE_NORMAL_NUDGE=0
        source "$T/scripts/inbox_watcher.sh"
        process_unread event
        echo DONE'
    echo "$output"
    sleep 0.3
    tx send-keys -t w:0.0 C-d || true
    [[ "$output" == *DONE* ]]
    grep -qx 'inbox1' "$WORK/recv"
}
