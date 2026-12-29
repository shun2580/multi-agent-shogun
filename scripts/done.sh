#!/bin/bash
# done.sh — done化とarchive移管を1操作にする (cmd_210 E-2)
#
# Usage:
#   bash scripts/done.sh cmd <cmd_id>          # shogun_to_karo.yaml の該当cmdを done 化し archive へ移管
#   bash scripts/done.sh report <report_file>  # report YAML を archive_report.sh でアーカイブしてから done 化
#   bash scripts/done.sh task <agent_id> [task_id] [--if-reported] [--mentioned-in <text>]
#                                              # queue/tasks/<agent_id>.yaml の status を done 化 (cmd_222)
#
# completed_at (cmd_336 (b)): cmd・task・report を閉じた時、status 行の直後に date の刻 (+09:00 形) を1行書く。
#   既に completed_at が在れば上書きせず残す (先の刻を保つ)。task は未完了→done へ移った時のみ、report は未完了→done の時のみ書く
#   (終端 status のものは従来どおり無変更)。cmd は archive 先の block に書く。
#
# 環境変数:
#   DONE_ROOT  書込先ルート (既定=このスクリプトのリポジトリルート)。テストで本番queueを触らないための差替口。
#
# task の規則 (足軽・軍師が任務を終えたとき『報告したのに task YAML が assigned のまま』を残さないための1操作):
#   - agent_id は ashigaru1-7 / gunshi のみ。task YAML が無ければ拒否 (新規作成しない)。
#   - task_id を渡したときは YAML の task.task_id と完全一致を検証し、不一致なら何も書かず exit 非0。
#   - 終端 status (TERMINAL_STATUSES 等) は書き換えない。最初の `  status:` 行だけを置換し他の行はバイト不変。
#   - --if-reported : 『task が assigned / in_progress』かつ『queue/reports/<agent_id>_report.yaml の当該 task_id の
#                    最後の記録が done / done_with_caveat』のときだけ書く。他は何もせず exit 0 (inbox_write.sh の自動閉じ用。
#                    blocked / failed の報告を done にしてしまわないための安全弁)。
#   - --mentioned-in <text> : <text> に task_id (YAML の現在値) が文字列として含まれるときだけ進む。含まなければ何もせず exit 0。
#
# 写しが多い時の知らせ (cmd_540): task を done にした後、旗 features.copy_notice が on (既定 off) なら、その席の置き場 1 つ
#   (.work/cmd<番号>_<agent>。番号は parent_cmd。その dir が無ければ task の本文に出る自分の席の置き場の 1 つ目) を測る。
#   製品か本陣の写し (clone・書き出し・ワークツリー) が 2 個を超えるか、置き場の大きさが 1GB を超えれば、家老の inbox に 1 行
#   (置き場・数・大きさ・task id) を書く。測りは DONE_COPY_TIMEOUT 秒 (既定と上限 20) で切り、切れたら「測れず」と書く。
#   読めない所は黙って飛ばさず数え、1 つでも在れば「読めない所 N(これより多い事がある)」を添えて知らせる。
#   読むだけ: 何も消さず、閉じる手も出力も終了コードも変えない。
#   ただし測り(上限 20 秒)と inbox の待ちで、閉じの戻りが遅れる事がある。
#
# 成果の行き先の注意 (cmd_541): task を done にした後、旗 features.finished_copies が list か on で、台帳 queue/outcomes.tsv
#   にその cmd と task の行が無ければ、注意を 1 行 stderr に出す。閉じる手と終了コードは変えぬ。
#
# 成果の行き先の止め (cmd_541): 旗 features.outcome_gate が on (既定 off・欄なしも off) なら、task は台帳にその cmd・task・席の行が
#   無い間は閉じない (何も書かず、足す行の打ち方を 1 行 stderr に出して終了 1)。判じるのは scripts/outcomes.py has で、missing と
#   答えた時だけ止める。台帳や outcomes.py が無い・読めない・壊れている時は止めない (上の注意だけ)。
#
# 週の使用量の記録 (cmd_448): task を done にした時 (task_done の末尾) と cmd を done にした時 (cmd_done の末尾) に、
#   scripts/usage_gate.sh record-close --id=<id> を呼ぶ。最善の努め: 失敗しても出力せず、閉じる手は今のまま。旗 features.usage_gate が
#   off (既定) の時は gate 側が何もせぬ。$DONE_ROOT/scripts/usage_gate.sh が無ければ呼ばぬ (試験の一時 root は記録を作らぬ)。
#
# 閉じた cmd の .work の片づけ: cmd を done にして archive へ移した後に、scripts/work_gc_boot.sh --cmd-detach <番号> を呼ぶ。
#   片づけは裏で走り、done.sh はすぐ戻る (記録の路が 1 行出る)。
#   片づける決まりは work_gc.sh の 1 か所だけ (この script は消す決まりを持たぬ。呼ぶだけ)。旗 features.work_gc が on の時だけ働く。
#   失敗しても cmd の閉じは変えぬ (終了コードは 0 のまま。失敗は logs/work_gc/ の記録と dashboard.md の印と家老への 1 通に出る)。
#   done.sh task・report は何も片づけぬ。$DONE_ROOT/scripts/work_gc_boot.sh が無ければ呼ばぬ (試験の一時 root)。
#
# 待ちの知らせ (cmd_550): task を done にした後と cmd を閉じた後に、scripts/wait_check.py (読むだけ) で待ちの欄を見る。
#   欄の直しが要る待ち (BAD) と相手が全部終わった待ち (DONE) のうち、新しい物だけを家老の inbox へ 1 通 (差出人 wait_check・
#   種類 info)。同じ物は 1 度だけ (控え logs/wait_check/sent.tsv・錠つき)。消えた物は控えから落とし、また起きたら知らせる。
#   送れなかった物は控えない。night_quiet・night_stop の刻の間は scripts/night_hold.sh に預ける。cmd を閉じた時は、
#   その cmd を待っていた所を画面にも出す。道具は DONE_WAIT_TIMEOUT 秒 (既定と上限 10) で切り、切れた時と読めない時は
#   1 行だけ stderr に出す。閉じる手と終了コードは変えぬ。$DONE_ROOT/scripts/wait_check.py が無ければ呼ばぬ。
#
# cmd の移管先: $DONE_ROOT/queue/archive/cmds/<cmd_id>.yaml  (`commands:` 配下の1要素。status: done 済み)
# 手順: (1) archive先へ書込・検証 → (2) 本体からブロック除去。失敗時は本体を壊さず exit 非0 (部分成功を残さない)。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DONE_ROOT="${DONE_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"

die() { echo "done.sh: ERROR: $*" >&2; exit 1; }

usage() {
  echo "Usage: done.sh cmd <cmd_id> | done.sh report <report_file> | done.sh task <agent_id> [task_id] [--if-reported] [--mentioned-in <text>]" >&2
  exit 1
}

# 閉じた時の使用量の記録 (cmd_448)。$1=task か cmd の id。何があっても 0 で返り、何も出さぬ。
usage_record_close() {
  local gate="$DONE_ROOT/scripts/usage_gate.sh"
  [[ -f "$gate" ]] || return 0
  bash "$gate" record-close --id="$1" >/dev/null 2>&1 || true
  return 0
}

# 閉じた cmd の .work の片づけ。$1=cmd の id。何があっても 0 で返る (閉じは既に済んでおり、ここの失敗で止めぬ)。
work_gc_close() {
  local boot="$DONE_ROOT/scripts/work_gc_boot.sh" num="${1#cmd_}"
  [[ -f "$boot" ]] || return 0
  [[ "$num" =~ ^[0-9]+$ ]] || return 0
  if ! WORK_GC_ROOT="$DONE_ROOT" bash "$boot" --cmd-detach "$num"; then
    echo "done.sh: WARNING: work_gc の片づけを呼べなかった ($1)。cmd は閉じた。" >&2
  fi
  return 0
}

# 待ちの道具を呼ぶ (cmd_550)。引数は道具へ渡す。出力=道具の行。読めない・切れた時は 1 行だけ stderr に出して 1 を返す。
wait_lines() {
  local py="$SCRIPT_DIR/../.venv/bin/python3" limit="${DONE_WAIT_TIMEOUT:-10}" out="" rc=0 why=""
  [[ -x "$py" ]] || py=python3
  [[ "$limit" =~ ^([1-9]|10|0\.[0-9]+)$ ]] || limit=10
  out="$(WAIT_CHECK_ROOT="$DONE_ROOT" timeout -k 1 "$limit" "$py" -I -B "$DONE_ROOT/scripts/wait_check.py" "$@" 2>/dev/null)" || rc=$?
  if [[ $rc -eq 0 ]]; then
    printf '%s' "$out"
    return 0
  fi
  case "$rc" in
    124|137) why="道具が ${limit} 秒で切れた" ;;
    3)       why="${out##*$'\t'}" ;;
    *)       why="道具が落ちた。終了コード ${rc}" ;;
  esac
  echo "done.sh: 注意: 待ちを見られなかった (${why})。閉じは済んでいる。scripts/wait_check.py を打って確かめよ。" >&2
  return 1
}

# 0 = 夜の静けさ (night_quiet) か配り止め (night_stop) の刻の間。lib か預け先が無ければ夜でないとする。
wait_is_night() {
  [[ -f "$DONE_ROOT/lib/night_quiet.sh" && -f "$DONE_ROOT/scripts/night_hold.sh" ]] || return 1
  (
    set +eu
    now="${DONE_WAIT_NOW:-$(date +%s)}"
    . "$DONE_ROOT/lib/night_quiet.sh" || exit 1
    night_quiet_active "$DONE_ROOT" "$now" && exit 0
    declare -F ns_active >/dev/null && ns_active "$DONE_ROOT" "$now"
  ) </dev/null >/dev/null 2>&1 9>&-
}

# wait_notify の中身。$1=控えの dir。fd 9 の錠を取り、道具の打ちから控えの書き換えまでを 1 人ずつにする。
wait_notify_locked() {
  local state="$1/sent.tsv" out="" line kind num why part refs note key text msg i total=0
  local -A old=() now_keys=()
  local -a keep=() keys=() texts=()
  if ! flock -w 15 9; then
    echo "done.sh: 注意: 待ちの知らせの控えの錠が取れず、今回は知らせていない。" >&2
    return 0
  fi
  out="$(wait_lines 9>&-)" || return 0
  if [[ -f "$state" ]]; then
    while IFS= read -r key; do [[ -z "$key" ]] || old["$key"]=1; done < "$state"
  fi
  while IFS= read -r line; do
    IFS=$'\t' read -r kind num why part refs note <<< "$line" || true
    [[ "$kind" == "BAD" || "$kind" == "DONE" ]] || continue
    # 鍵 = 種類・番号・待ちの中身。DONE の添え字は時で変わる事が在るので入れぬ。
    key="$kind"$'\t'"$num"$'\t'"$why"$'\t'"$part"$'\t'"$refs"
    [[ "$kind" == "DONE" ]] || key+=$'\t'"$note"
    [[ -z "${now_keys[$key]:-}" ]] || continue
    now_keys["$key"]=1
    if [[ -n "${old[$key]:-}" ]]; then
      keep+=("$key")
      continue
    fi
    total=$((total + 1))
    [[ ${#keys[@]} -lt 8 ]] || continue    # 載せきれぬ分は控えず、次の知らせに回す
    if [[ "$kind" == "DONE" ]]; then
      text="終わった待ち: ${num} (${why}・待つ部分 ${part}) の相手 ${refs} が終わった。${note}"
    else
      text="欄の直しが要る: ${num}: ${note}"
      [[ "$part" == "-" ]] || text+=" (待つ部分 ${part}・相手 ${refs})"
    fi
    keys+=("$key")
    texts+=("${text//\`/}")
  done <<< "$out"

  if [[ ${#keys[@]} -gt 0 ]]; then
    if wait_is_night; then
      # 預かりの 1 件は 300 字で切れるので、1 件ずつ預ける
      for i in "${!keys[@]}"; do
        if NIGHT_HOLD_ROOT="$DONE_ROOT" timeout -k 2 20 bash "$DONE_ROOT/scripts/night_hold.sh" \
             "待ちの知らせ: ${texts[$i]}" >/dev/null 2>&1 9>&-; then
          keep+=("${keys[$i]}")
        fi
      done
    else
      msg="待ちの知らせ ${total} 件 (全部は scripts/wait_check.py):"
      for i in "${!texts[@]}"; do msg+=" [$((i + 1))] ${texts[$i]}"; done
      [[ "$total" -le ${#keys[@]} ]] || msg+=" ほか $((total - ${#keys[@]})) 件。"
      if timeout -k 2 20 bash "$DONE_ROOT/scripts/inbox_write.sh" karo "$msg" info wait_check >/dev/null 2>&1 9>&-; then
        keep+=("${keys[@]}")
      else
        echo "done.sh: 注意: 待ちの知らせを家老へ送れなかった (次の閉じでもう 1 度送る)。" >&2
      fi
    fi
  fi

  { [[ ${#keep[@]} -eq 0 ]] || printf '%s\n' "${keep[@]}"; } > "$state.tmp" && mv "$state.tmp" "$state"
  return 0
}

# 待ちの知らせを家老へ (cmd_550)。何があっても 0 で返る (閉じは既に済んでいる)。
wait_notify() {
  local dir="$DONE_ROOT/logs/wait_check"
  [[ -f "$DONE_ROOT/scripts/wait_check.py" && -f "$DONE_ROOT/scripts/inbox_write.sh" ]] || return 0
  if ! mkdir -p "$dir" 2>/dev/null; then
    echo "done.sh: 注意: 待ちの知らせの控えの置き場を作れず、知らせていない。" >&2
    return 0
  fi
  ( wait_notify_locked "$dir" ) 9> "$dir/sent.lock" || true
  return 0
}

# cmd を閉じた時 (cmd_550)。その cmd を待っていた所を画面に出し、家老への知らせを打つ。何があっても 0 で返る。
wait_cmd_closed() {
  local id="$1" out="" line kind num why part refs note
  [[ -f "$DONE_ROOT/scripts/wait_check.py" ]] || return 0
  out="$(wait_lines --closed "$id")" || return 0
  if [[ -n "$out" ]]; then
    echo "done.sh: ${id} を待っていた所:"
    while IFS= read -r line; do
      IFS=$'\t' read -r kind num why part refs note <<< "$line" || true
      case "$kind" in
        DONE) echo "  始められる: ${num} (${why}・待つ部分 ${part}) 相手 ${refs}。${note}" ;;
        WAIT) echo "  まだ待ち: ${num} (${why}・待つ部分 ${part}) 相手 ${refs}。${note}" ;;
        *)    echo "  欄の直しが要る: ${num}: ${note}" ;;
      esac
    done <<< "$out"
  fi
  wait_notify
  return 0
}

# 終端 status (空白区切り)。これらの値を持つ status 行は done.sh が一切書き換えない (cmd_215)。
# 終端 = 『TERMINAL_STATUSES との完全一致』または『TERMINAL_PREFIXES のいずれかで始まる値』
# (superseded_by_cmd_075 等を保持)。done_ 前方一致は採らない (done_with_caveat は完全一致のみ)。
# paused / idle / blocked 等は非終端のまま (従来どおり done へ置換)。
# 判定は is_terminal() と status_awk 内 terminal() の2箇所に在る。規則を変えるときは必ず両方を揃えること。
TERMINAL_STATUSES="done done_with_caveat superseded cancelled failed"
TERMINAL_PREFIXES="superseded_ cancelled_ failed_"

is_terminal() {
  local v="${1:-}" p
  [[ -n "$v" ]] || return 1
  [[ " $TERMINAL_STATUSES " == *" $v "* ]] && return 0
  for p in $TERMINAL_PREFIXES; do
    [[ "$v" == "$p"* ]] && return 0
  done
  return 1
}

# 最初の status: 行を対象に (対象行の選び方は mode: block|nested=インデント2 / top=行頭)、
#   action=set (既定): 終端でなければ done へ置換、終端なら行を無変更で出力。標準入力→標準出力。
#   action=get       : その行の status 値 (status: 直後の最初の語。先頭の引用符は除く) だけを出力。
# 終端の判定は 完全一致 または 接頭辞一致 (is_terminal 参照。done_with_caveat を done と誤判定しない)。
# 対象行が無ければ何も変えない/何も出さない。
# 引数 $1=mode, $2=action
status_awk() {
  awk -v mode="$1" -v action="${2:-set}" -v terms="$TERMINAL_STATUSES" -v prefixes="$TERMINAL_PREFIXES" -v q="'" '
    function value(line,   v) {
      v = line
      sub(/^ *status:[ \t]*/, "", v)
      if (substr(v, 1, 1) == "\"" || substr(v, 1, 1) == q) v = substr(v, 2)
      if (match(v, /^[A-Za-z0-9_]+/)) return substr(v, 1, RLENGTH)
      return ""
    }
    function terminal(v,   i, n, t) {
      if (v == "") return 0
      n = split(terms, t, " ")
      for (i = 1; i <= n; i++) if (t[i] == v) return 1
      n = split(prefixes, t, " ")
      for (i = 1; i <= n; i++) if (substr(v, 1, length(t[i])) == t[i]) return 1
      return 0
    }
    !seen && ((mode == "top" && /^status:/) || (mode != "top" && /^  status:/)) {
      seen = 1
      v = value($0)
      if (action == "get") { print v; next }
      if (terminal(v)) { print; next }
      print (mode == "top" ? "" : "  ") "status: done"
      next
    }
    action != "get" { print }
  '
}

set_status_done() { status_awk "$1" set; }
status_value()    { status_awk "$1" get; }

# completed_at を最初の status 行の直後へ1行足す (cmd_336 (b))。値は date の実の刻 (ISO 8601・+09:00 形)。
# 既に completed_at 行が在れば何もせぬ (先の刻を残す)。mode は status_awk と同じ (block|nested=インデント2 / top=行頭)。
# 引数 $1=mode, $2=刻 (例 2026-12-02T09:20:03+09:00)。標準入力→標準出力。全行をメモリに取ってから書く。
stamp_completed() {
  awk -v mode="$1" -v val="'$2'" '
    { buf[++n] = $0 }
    END {
      pre = (mode == "top") ? "" : "  "
      sp  = (mode == "top") ? "^status:" : "^  status:"
      cp  = "^" pre "completed_at:"
      has = 0; at = 0
      for (i = 1; i <= n; i++) {
        if (buf[i] ~ cp) has = 1
        if (!at && buf[i] ~ sp) at = i
      }
      for (i = 1; i <= n; i++) {
        print buf[i]
        if (i == at && !has) print pre "completed_at: " val
      }
    }'
}

cmd_done() {
  local id="${1:-}"
  [[ "$id" =~ ^cmd_[A-Za-z0-9_]+$ ]] || die "invalid cmd_id: '$id'"

  local body="$DONE_ROOT/queue/shogun_to_karo.yaml"
  local archive_dir="$DONE_ROOT/queue/archive/cmds"
  local archive_file="$archive_dir/$id.yaml"
  [[ -f "$body" ]] || die "not found: $body"

  # ブロック検出: `- id: <id>` (行頭) から次の `- id:` 直前(またはEOF)まで
  local first_line
  first_line=$(awk -v id="$id" '
    $0 ~ "^- id: *[\"\x27]?" id "[\"\x27]? *$" { print NR; exit }
  ' "$body")
  if [[ -z "$first_line" ]]; then
    if [[ -f "$archive_file" ]]; then
      die "$id は本体に無い (既にarchive済み: $archive_file)"
    fi
    die "$id が $body に存在しない"
  fi
  [[ ! -e "$archive_file" ]] || die "archive先が既に存在する (上書きしない): $archive_file"

  local last_line
  last_line=$(awk -v start="$first_line" '
    NR > start && /^- id:/ { print NR - 1; found = 1; exit }
    END { if (!found) print NR }
  ' "$body")

  local tmp_dir
  tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/done.XXXXXX")" || die "mktemp failed"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp_dir'" EXIT

  # 元の status 値 (終端なら set_status_done が行を変えない。完了行の表示に使う)
  local orig_status
  orig_status=$(sed -n "${first_line},${last_line}p" "$body" | status_value block) || die "status 値の取得に失敗"

  # (1) archive先へ書込
  local now
  now=$(date '+%Y-%m-%dT%H:%M:%S%:z')
  { echo "commands:"; sed -n "${first_line},${last_line}p" "$body" | set_status_done block | stamp_completed block "$now"; } > "$tmp_dir/block.yaml" \
    || die "ブロック抽出に失敗"
  grep -q "^- id: " "$tmp_dir/block.yaml" || die "ブロック抽出結果が不正"

  mkdir -p "$archive_dir" 2>/dev/null || die "archive先を作成できない: $archive_dir"
  local staged="$archive_dir/.$id.yaml.tmp.$$"
  if ! cp "$tmp_dir/block.yaml" "$staged" 2>/dev/null; then
    rm -f "$staged" 2>/dev/null || true
    die "archiveへ書込できない: $archive_dir (本体は無変更)"
  fi
  if ! mv "$staged" "$archive_file" 2>/dev/null; then
    rm -f "$staged" 2>/dev/null || true
    die "archiveの確定に失敗: $archive_file (本体は無変更)"
  fi
  cmp -s "$tmp_dir/block.yaml" "$archive_file" || {
    rm -f "$archive_file"
    die "archive内容の検証に失敗 (本体は無変更)"
  }

  # (2) 本体からブロック除去 (他ブロックはバイト不変)
  local new_body="$tmp_dir/body.new"
  if ! sed "${first_line},${last_line}d" "$body" > "$new_body"; then
    rm -f "$archive_file"
    die "本体の再構成に失敗 (本体は無変更・archiveを巻戻し)"
  fi
  # 検証: 行数が除去分だけ減り、対象idが消え、他のid数が1減っている
  local before after removed expected_ids actual_ids
  before=$(wc -l < "$body"); after=$(wc -l < "$new_body")
  removed=$((last_line - first_line + 1))
  expected_ids=$(( $(grep -c '^- id:' "$body") - 1 ))
  actual_ids=$(grep -c '^- id:' "$new_body" || true)
  if [[ $((before - after)) -ne $removed || "$expected_ids" -ne "$actual_ids" ]]; then
    rm -f "$archive_file"
    die "本体除去後の検証に失敗 (本体は無変更・archiveを巻戻し)"
  fi
  if ! cat "$new_body" > "$body.tmp.$$" || ! mv "$body.tmp.$$" "$body"; then
    rm -f "$body.tmp.$$" "$archive_file"
    die "本体の書換に失敗 (archiveを巻戻し)"
  fi

  if is_terminal "$orig_status"; then
    echo "done: $id → $archive_file (本体から除去済み、status 保持: $orig_status)"
  else
    usage_record_close "$id"
    echo "done: $id → $archive_file (本体から除去済み)"
  fi
  work_gc_close "$id"
  wait_cmd_closed "$id" || true
}

report_done() {
  local file="${1:-}"
  [[ -n "$file" ]] || usage
  if [[ ! -f "$file" && "$file" != /* && -f "$DONE_ROOT/$file" ]]; then
    file="$DONE_ROOT/$file"
  fi
  [[ -f "$file" ]] || die "report file not found: $file"

  local dir name latest
  dir=$(dirname "$file"); name=$(basename "$file"); name="${name%.*}"

  # 同内容の最新archiveが既にあれば再archiveしない (冪等: 重複スナップショットを作らない)
  latest=$(ls -1 "$dir/archive/${name}"_[0-9]*.yaml 2>/dev/null | sort | tail -n 1 || true)
  if [[ -n "$latest" ]] && cmp -s "$file" "$latest"; then
    echo "archive: 既に同内容あり ($latest)"
  else
    local out
    out=$(bash "$SCRIPT_DIR/archive_report.sh" "$file") || die "archive_report.sh が失敗: $file"
    [[ -z "$out" ]] || echo "archive: $out"
  fi

  local mode=top
  grep -q '^status:' "$file" || mode=nested
  grep -qE '^(status|  status):' "$file" || die "status 行が見つからない: $file"
  # 終端 status (done 含む) は書き換えない。未完了 status のみ done へ (冪等)。
  local cur shown=done
  cur=$(status_value "$mode" < "$file") || die "status 値の取得に失敗: $file"
  if is_terminal "$cur"; then
    shown="$cur"
  else
    local tmp="$file.tmp.$$" now
    now=$(date '+%Y-%m-%dT%H:%M:%S%:z')
    set_status_done "$mode" < "$file" | stamp_completed "$mode" "$now" > "$tmp" || { rm -f "$tmp"; die "status書換に失敗: $file"; }
    mv "$tmp" "$file" || { rm -f "$tmp"; die "status書換の確定に失敗: $file"; }
  fi
  echo "done: $file (status: $shown)"
}

# task YAML (`task:` 直下・インデント2) の最初の値 $2 (task_id 等) を出す。引用符と行末コメントは除く。
task_field() {
  awk -v key="$2" -v q="'" '
    !seen && $0 ~ "^  " key ":" {
      seen = 1
      v = $0
      sub("^  " key ":[ \t]*", "", v)
      gsub("\"", "", v); gsub(q, "", v)
      sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
      print v
    }
  ' "$1"
}

# 報告ファイル $1 のうち task_id==$2 の最後の記録の status 値を出す (無ければ空)。
# 記録 = `task_id:` 行から次の `task_id:` 行 (または `---`) の手前まで。その中の最初の `status:` を採る。
reported_status() {
  awk -v tid="$2" -v q="'" '
    function clean(s) {
      gsub("\"", "", s); gsub(q, "", s)
      sub(/[ \t]+#.*$/, "", s); sub(/[ \t]+$/, "", s)
      return s
    }
    /^---[ \t]*$/ { found = 0; next }
    /^[ ]*(- )?task_id:/ {
      v = $0; sub(/^[ ]*(- )?task_id:[ \t]*/, "", v)
      found = (clean(v) == tid)
      if (found) { out = ""; got = 0 }
      next
    }
    found && !got && /^[ ]*status:/ {
      v = $0; sub(/^[ ]*status:[ \t]*/, "", v)
      if (substr(v, 1, 1) == "\"" || substr(v, 1, 1) == q) v = substr(v, 2)
      if (match(v, /^[A-Za-z0-9_]+/)) out = substr(v, 1, RLENGTH)
      got = 1
    }
    END { print out }
  ' "$1"
}

# 写しと大きさの測り。引数=置き場。出力=「写しの数 byte 読めない所の数」。名と stat だけを見る (file は開かぬ・link は辿らぬ)。
# 写し = 本陣の印 (shutsujin_departure.sh) か製品の印 (scripts/ci の dir) を持つ dir。写しの中の写しは数えぬ。
# 大きさ = st_blocks*512。hardlink は置き場の中で 1 度だけ。
COPY_MEASURE_PY='
import os, stat, sys
seen, total, copies, unreadable = set(), 0, 0, 0
stack = [(sys.argv[1], False)]
total += os.lstat(sys.argv[1]).st_blocks * 512
while stack:
    d, inside = stack.pop()
    try:
        entries = list(os.scandir(d))
    except FileNotFoundError:
        continue
    except OSError:
        unreadable += 1
        continue
    names = {e.name for e in entries}
    if not inside and ("shutsujin_departure.sh" in names
                       or ("scripts" in names and os.path.isdir(os.path.join(d, "scripts", "ci")))):
        copies += 1
        inside = True
    for e in entries:
        try:
            st = e.stat(follow_symlinks=False)
        except FileNotFoundError:
            continue
        except OSError:
            unreadable += 1
            continue
        if stat.S_ISDIR(st.st_mode):
            stack.append((e.path, inside))
        elif st.st_nlink > 1:
            if (st.st_dev, st.st_ino) in seen:
                continue
            seen.add((st.st_dev, st.st_ino))
        total += st.st_blocks * 512
print(copies, total, unreadable)
'
COPY_NOTICE_MAX_COPIES=2
COPY_NOTICE_MAX_BYTES="${DONE_COPY_MAX_BYTES:-1073741824}"  # 変えるのは試験だけ

# 上の知らせ。引数 $1=agent $2=task_id $3=task YAML。何があっても 0 で返り、何も出力せぬ。何も消さぬ。
copy_notice() {
  local agent="$1" tid="$2" file="$3" settings="$DONE_ROOT/config/settings.yaml" flag="" num="" dir="" out="" rc=0
  local limit="${DONE_COPY_TIMEOUT:-20}" copies bytes unreadable more size msg
  [[ -f "$settings" && -f "$DONE_ROOT/scripts/inbox_write.sh" ]] || return 0
  flag="$(awk '/^features:/ {f=1; next} f && /^[^ #\t]/ {f=0} f && /^  copy_notice:/ {print $2; exit}' "$settings" 2>/dev/null | tr -d "\"'")"
  [[ "$flag" == "on" ]] || return 0

  num="$(task_field "$file" parent_cmd)"
  num="${num#cmd_}"
  if [[ "$num" =~ ^[0-9]+$ && -d "$DONE_ROOT/.work/cmd${num}_${agent}" ]]; then
    dir=".work/cmd${num}_${agent}"
  else
    dir="$(grep -oE "\.work/cmd[0-9]+_${agent}([^A-Za-z0-9_-]|\$)" "$file" 2>/dev/null | head -n 1 | grep -oE "\.work/cmd[0-9]+_${agent}")"
  fi
  [[ -n "$dir" && -d "$DONE_ROOT/$dir" && ! -L "$DONE_ROOT/$dir" ]] || return 0

  [[ "$limit" =~ ^([1-9]|1[0-9]|20)$ ]] || limit=20
  out="$(timeout -k 2 "$limit" python3 -I -c "$COPY_MEASURE_PY" "$DONE_ROOT/$dir" 2>/dev/null)" || rc=$?
  if [[ "$rc" -eq 0 && "$out" =~ ^([0-9]+)\ ([0-9]+)\ ([0-9]+)$ ]]; then
    copies="${BASH_REMATCH[1]}"
    bytes="${BASH_REMATCH[2]}"
    unreadable="${BASH_REMATCH[3]}"
    [[ "$copies" -gt "$COPY_NOTICE_MAX_COPIES" || "$bytes" -gt "$COPY_NOTICE_MAX_BYTES" || "$unreadable" -gt 0 ]] || return 0
    size="$(awk -v b="$bytes" 'BEGIN { printf "%.2f", b / 1073741824 }')"
    more=""
    [[ "$unreadable" -eq 0 ]] || more="・読めない所 ${unreadable}(これより多い事がある)"
    msg="写しの知らせ: ${tid} を閉じた。置き場 ${dir} の製品か本陣の写しは ${copies} 個・大きさ ${size}GB${more}(線は写し 2 個・1GB)。何も消しておらぬ。"
  else
    msg="写しの知らせ: ${tid} を閉じた。置き場 ${dir} の写しの数と大きさは測れず(上限 ${limit} 秒)。何も消しておらぬ。"
  fi
  bash "$DONE_ROOT/scripts/inbox_write.sh" karo "$msg" copy_notice "$agent" >/dev/null 2>&1
  return 0
}

# 閉じた作業の置き場で、tmp/・git の写し(使い回しの木 tree/ を含む)・_evidence の外に大きい物が残っていれば 1 行で注意する
# (cmd_541)。数えるのは task の timestamp より後に書かれた(置かれた)file の量。timestamp が読めぬ時は今の量。
# 閉じは止めない・家老へ便りは出さない・何も消さない。数えは 5 秒で打ち切り、切れたら何も出さない。
PLACE_MEASURE_PY='
import datetime, os, sys
root, num, agent, since = sys.argv[1:5]
try:
    since = datetime.datetime.fromisoformat(since).timestamp()
except ValueError:
    since = None
work, mine = os.path.join(root, ".work"), "cmd%s_%s" % (num, agent)
places = [n for n in os.listdir(work) if n == mine or n.startswith(mine + "_")]
files, seen = [], set()
stack = [(os.path.join(work, n), True) for n in places if not os.path.islink(os.path.join(work, n))]
while stack:
    top, is_place = stack.pop()
    try:
        entries = list(os.scandir(top))
    except OSError:
        continue
    names = {e.name for e in entries}
    if ".git" in names or {"HEAD", "objects", "refs"} <= names:
        continue
    for e in entries:
        try:
            st = e.stat(follow_symlinks=False)
            if e.is_dir(follow_symlinks=False):
                if e.name not in ("tmp", "_evidence") and not (is_place and e.name == "tree"):
                    stack.append((e.path, False))
            elif e.is_file(follow_symlinks=False) and (st.st_dev, st.st_ino) not in seen:
                seen.add((st.st_dev, st.st_ino))
                if since is None or st.st_ctime >= since:
                    files.append((st.st_blocks * 512, os.path.relpath(e.path, work)))
        except OSError:
            continue
total = sum(f[0] for f in files)
if total > 10 * 1024 * 1024:
    top3 = "・".join("%s (%.1fMB)" % ("".join(c if c.isprintable() else "?" for c in name), size / 1048576)
                    for size, name in sorted(files, reverse=True)[:3])
    how = "が今 %.1fMB ある" if since is None else "に、この task で %.1fMB 増えた"
    line = "done.sh: 注意(閉じた): .work/%s の tmp/・git の写し・_evidence の外%s(10MB を超える)。一時の物なら tmp/ へ移せ: %s" % (
        mine, how % (total / 1048576), top3)
    sys.stdout.buffer.write((line + "\n").encode("utf-8", "replace"))
'
place_notice() {
  local agent="$1" file="$2" num="" since="" limit="${DONE_PLACE_TIMEOUT:-5}" out=""
  [[ -d "$DONE_ROOT/.work" ]] || return 0
  num="$(task_field "$file" parent_cmd)"
  num="${num#cmd_}"
  [[ "$num" =~ ^[0-9]+$ ]] || return 0
  since="$(task_field "$file" timestamp)"
  [[ "$limit" =~ ^([1-5]|0\.[0-9]+)$ ]] || limit=5
  out="$(timeout -k 1 "$limit" python3 -I -B -c "$PLACE_MEASURE_PY" "$DONE_ROOT" "$num" "$agent" "$since" 2>/dev/null)" || return 0
  [[ -z "$out" ]] || printf '%s\n' "$out" >&2
  return 0
}

# 上の注意。引数 $1=task_id $2=task YAML $3=席。何があっても 0 で返る。
outcome_note() {
  local tid="$1" file="$2" seat="$3" settings="$DONE_ROOT/config/settings.yaml" ledger="$DONE_ROOT/queue/outcomes.tsv" flag="" cmd=""
  [[ -f "$settings" ]] || return 0
  flag="$(awk '/^features:/ {f=1; next} f && /^[^ #\t]/ {f=0} f && /^  finished_copies:/ {print $2; exit}' "$settings" 2>/dev/null | tr -d "\"'")"
  [[ "$flag" == "on" || "$flag" == "list" ]] || return 0
  cmd="$(task_field "$file" parent_cmd)"
  [[ "$cmd" =~ ^cmd_[0-9]+$ ]] || return 0
  if [[ -f "$ledger" ]] && awk -F '\t' -v c="$cmd" -v t="$tid" -v s="$seat" '$2 == c && $3 == t && $4 == s { found = 1 } END { exit !found }' "$ledger" 2>/dev/null; then
    return 0
  fi
  echo "done.sh: 注意: ${tid} の成果の行き先が台帳に無い (写しは残る)。python3 scripts/outcomes.py add --cmd ${cmd} --task ${tid} --seat ${seat} --outcome <main|rejected|none|pending> --evidence <証し> --by <席>" >&2
  return 0
}

# 上の止め。引数 $1=task_id $2=task YAML $3=席。行が無いと分かった時だけ 1、それ以外 (旗 off・判じられぬ) は 0。
outcome_gate() {
  local tid="$1" file="$2" seat="$3" settings="$DONE_ROOT/config/settings.yaml" tool="$DONE_ROOT/scripts/outcomes.py" flag="" cmd="" out=""
  [[ -f "$settings" && -f "$tool" ]] || return 0
  flag="$(awk '/^features:/ {f=1; next} f && /^[^ #\t]/ {f=0} f && /^  outcome_gate:/ {print $2; exit}' "$settings" 2>/dev/null | tr -d "\"'")"
  [[ "$flag" == "on" ]] || return 0
  cmd="$(task_field "$file" parent_cmd)"
  [[ "$cmd" =~ ^cmd_[0-9]+$ ]] || return 0
  out="$(OUTCOMES_ROOT="$DONE_ROOT" timeout -k 2 20 python3 -I -B "$tool" has --cmd "$cmd" --task "$tid" --seat "$seat" 2>/dev/null)" || true
  [[ "$out" == "missing" ]] || return 0
  echo "done.sh: 閉じていない: ${tid} の成果の行き先の行が台帳に無い。次を打ってから閉じ直す (main に入れる物の無い作業は、pending を none・証しを報告の路に替える): python3 scripts/outcomes.py add --cmd ${cmd} --task ${tid} --seat ${seat} --outcome pending --evidence まだ決まらない --by ${seat}" >&2
  return 1
}

task_done() {
  local agent="" tid="" if_reported=0 have_mention=0 mention="" arg
  while [[ $# -gt 0 ]]; do
    arg="$1"; shift
    case "$arg" in
      --if-reported)  if_reported=1 ;;
      --mentioned-in) [[ $# -ge 1 ]] || die "--mentioned-in には本文が要る"
                      have_mention=1; mention="$1"; shift ;;
      -*)             die "unknown option: $arg" ;;
      *)              if [[ -z "$agent" ]]; then agent="$arg"
                      elif [[ -z "$tid" ]]; then tid="$arg"
                      else die "余分な引数: $arg"; fi ;;
    esac
  done
  [[ "$agent" =~ ^(ashigaru[1-7]|gunshi)$ ]] || die "invalid agent_id: '$agent' (allowed: ashigaru1-7, gunshi)"
  [[ -z "$tid" || "$tid" =~ ^[A-Za-z0-9_]+$ ]] || die "invalid task_id: '$tid'"

  local file="$DONE_ROOT/queue/tasks/$agent.yaml"
  [[ -f "$file" ]] || die "task YAML が無い: $file"
  grep -q '^task:' "$file" || die "task: 行が見つからない: $file"
  grep -q '^  status:' "$file" || die "status 行が見つからない: $file"

  local cur_tid cur
  cur_tid=$(task_field "$file" task_id)
  [[ -n "$cur_tid" ]] || die "task_id が読めない: $file"
  if [[ -n "$tid" && "$tid" != "$cur_tid" ]]; then
    die "task_id 不一致: 指定=$tid / $file の現在値=$cur_tid (何も書かない)"
  fi
  tid="$cur_tid"

  # 自動閉じ用の絞り込み。条件を満たさぬときは何もせず成功で返る (呼び元の配信を妨げない)。
  if [[ $have_mention -eq 1 && "$mention" != *"$tid"* ]]; then
    return 0
  fi

  cur=$(status_value nested < "$file") || die "status 値の取得に失敗: $file"
  if is_terminal "$cur"; then
    [[ $if_reported -eq 1 ]] || echo "done: $file (task_id: $tid, status: $cur のまま・終端につき無変更)"
    return 0
  fi
  if [[ $if_reported -eq 1 ]]; then
    [[ "$cur" == "assigned" || "$cur" == "in_progress" ]] || return 0
    local rep="$DONE_ROOT/queue/reports/${agent}_report.yaml" rs
    [[ -f "$rep" ]] || return 0
    rs=$(reported_status "$rep" "$tid")
    [[ "$rs" == "done" || "$rs" == "done_with_caveat" ]] || return 0
  fi

  outcome_gate "$tid" "$file" "$agent" || return 1

  # cp -p で権限を引き継いだ一時ファイルへ書き、検証してから置換する (書込中の半端な内容を見せない)
  local tmp="$file.tmp.$$" now
  now=$(date '+%Y-%m-%dT%H:%M:%S%:z')
  cp -p "$file" "$tmp" || die "一時ファイルを作れない: $tmp"
  if ! set_status_done nested < "$file" | stamp_completed nested "$now" > "$tmp"; then
    rm -f "$tmp"; die "status書換に失敗: $file"
  fi
  # 変わってよいのは status 行 (1行置換) と completed_at 行 (無ければ1行追加) だけ
  local changed dl
  changed=$(diff "$file" "$tmp" | grep -c '^<' || true)
  dl=$(( $(wc -l < "$tmp") - $(wc -l < "$file") ))
  if [[ "$dl" -lt 0 || "$dl" -gt 1 || "$changed" -ne 1 \
        || "$(status_value nested < "$tmp")" != "done" || "$(task_field "$tmp" task_id)" != "$tid" \
        || "$(grep -c '^  completed_at:' "$tmp" || true)" -ne 1 ]]; then
    rm -f "$tmp"; die "書換結果の検証に失敗 (無変更): $file"
  fi
  mv "$tmp" "$file" || { rm -f "$tmp"; die "status書換の確定に失敗: $file"; }
  usage_record_close "$tid"
  echo "done: $file (task_id: $tid, status: $cur → done)"
  copy_notice "$agent" "$tid" "$file" || true
  outcome_note "$tid" "$file" "$agent" || true
  place_notice "$agent" "$file" || true
  wait_notify || true
}

[[ $# -ge 2 ]] || usage
case "$1" in
  cmd)    cmd_done "$2" ;;
  report) report_done "$2" ;;
  task)   shift; task_done "$@" ;;
  *)      usage ;;
esac
