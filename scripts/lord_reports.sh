#!/usr/bin/env bash
# lord_reports.sh — 殿への報告の受け渡し台帳 queue/lord_reports.yaml の操作 (cmd_274・cmd_420・cmd_422)
#
# 家老が追記(append)し、将軍が未報告を読み(unread)・語り終えたら told に改め(told)、
# watcher が起こす要否を機械で読む(pending)。台帳は inbox とは別の経路。
# cmd_420: 殿の返事待ち(🚨)の開き閉じもこの台帳が正本。開き = kind: decision で answered_at が空か欄が無い物。
#
# 【大事】answered_at は表示(帯の🚨の数・dashboard の🚨の節)のための印で、境界ではない。
#   殿の文の from: lord は名乗りの字で、出し手を検めておらぬ。answered_at を何かを許す根拠にするな
#   (push・マージ・承認・権の判じに読むな)。
#
# 使い方:
#   bash scripts/lord_reports.sh append --cmd=<id> --kind=decision|result
#                                [--close-on=answer|done] [--supersedes=<旧 lr>]
#                                [--contracts=<製品 id>#<n>[,<製品 id>#<n>...] --stage=<工程の key>]   (本文は標準入力)
#       新しい id を標準出力へ1行。status: unread で末尾に足す。(家老が使う)
#       例: printf '%s\n' "結論: ..." | bash scripts/lord_reports.sh append --cmd=cmd_274 --kind=result
#       例: printf '%s\n' "$BODY" | bash scripts/lord_reports.sh append --cmd=<id> --kind=decision \
#                --close-on=answer --contracts=peak-sim#48 --stage=ci
#       --contracts  decision では必須(集計の入力)。どの契約(製品の issue)の件かを「<製品 id>#<issue 番号>」の並び
#                    (コンマ区切り)で書く。契約に依らぬ件は空の並びを明に `--contracts=` と書く。
#                    製品 id は英数字・. _ - (先頭は英数字)、issue 番号は 1 以上の整数。同じ契約を 2 度書かぬ。
#       --stage      decision では必須。上げた時点の工程。値は 5 つの key のどれか: task_description(タスクの記述)・
#                    ai_review(AI レビュー)・ci・agent_implementation(エージェントの実装)・other。
#                    前の 4 つは mandate/improvements/ の記録 file の stages の key と同じ字(集計で突き合わせる)。
#       欠け・形の誤り(`<製品 id>#<n>` でない・知らぬ stage・同じ契約の重ね)は台帳に書かず exit 1 と
#       標準エラーに `ERROR: …` を 1 行。--supersedes の新しい件にも同じく必須。result には付けられぬ(付ければ exit 2)。
#       本文は末尾の空白・改行を除いて改行1つで保存する。空の本文は拒む(exit 2)。
#       本文は殿が読む字ゆえ、書く前に様式を検める(下の「殿への字の様式」)。外れれば何も書かず exit 1 と
#       標準エラーに `ERROR: …` を 1 行(どの決まりに外れたか)。
#       decision の本文が殿の gh を使わせる頼みなら、認証の前後の手順 5 つ(export GH_TELEMETRY=false → gh auth login →
#       gh auth status → 打つ行 → gh auth logout)がこの順で無ければ、書かず exit 1 と `ERROR: …` を 1 行(cmd_551)。
#       頼みと見る形: (ア) 本文に gh の命令 (イ) 本文が名指す *.sh の中身が gh を呼ぶ(注・引用の字は数えない)
#       (ウ) 本文が名指す queue/reports/*.md の打つ行(shell の fence・番号の行の `…`)に gh の命令か (イ) の script。(ウ) は紙にも
#       同じ順を求める。gh-factory・pr-write は数えない。相対の路は台帳の 1 つ上の dir から読む。result は検めない。
#       名指した file が読めない時と、名指した紙・紙の打つ行の script が無い時は断る。本文が名指した script が無い時に断るのは、
#       打てと頼む形の時だけ: bash か sh の後の路 / .work/ で始まる路 / 絶対の路か ~/ の路 / 名の直後が
#       「を打つ・を打って・を走らせる・を走らせて・を実行」。名を挙げただけ(製品の repo の script 等)は通す。
#       見本 templates/lord-gh-steps.md。
#       --close-on   decision だけ。answer=決めだけの頼み / done=殿か画面の Claude の手を含む頼み。省けば done。
#       --supersedes decision だけ・1 つ。開きの旧い decision を superseded で閉じ、新しい件が開く(頼み直し)。
#                    旧が無い・decision でない・閉じておる時は何も変えず exit 1。
#   bash scripts/lord_reports.sh unread
#       unread の件だけを、decision を先・同じ種類の中は古い順(追記順)に、人が読む形で出す。
#       語る前に閉じた decision の見出しには (答え済み) を添える。
#       開きの🚨があれば末尾に控え(1 件 1 行)と ⚠ の行を出す。何も無ければ何も出さず exit 0。(将軍が使う)
#   bash scripts/lord_reports.sh told <id> [<id>...]
#       その件を status: told・told_at=今 に改める。told の件は消さない(記録として残る)。
#       すでに told の件は何も変えず成功。無い id があれば、有る分は改めた上で
#       stderr に無い id を列挙して exit 1。(将軍が使う)。told は開き閉じに響かぬ。
#   bash scripts/lord_reports.sh pending
#       unread の件を『<id><TAB><created_at の epoch 秒>』で1行ずつ。機械読み用。(watcher が使う)
#       created_at が読めぬ件は epoch 0(=最古扱い。黙って落とさず、30分の知らせが先に出る側へ倒す)
#       とし、stderr に警告する。
#   bash scripts/lord_reports.sh open
#       開きの decision を『id<TAB>cmd<TAB>close_on<TAB>created_at<TAB>本文の1行目』で1行ずつ。⚠ は stderr。
#   bash scripts/lord_reports.sh sweep [--dry-run]
#       殿の文を読んで閉じる判じを今すぐ走らせる。pending・unread・open・append の頭でも同じ判じが走る。
#   bash scripts/lord_reports.sh answered <lr_id>... --by=shogun|karo --note="<要旨>"
#       返事の id が無い時などに手で閉じる。--by=karo は done の件だけ。note には、将軍は殿の返事の要旨、
#       家老は陣の機械の確かめ(GET・--check 等)を書く。無い id・result・桁の欠け・(karo で)answer の件が
#       1 つでも混じれば何も変えず exit 1。すでに閉じた件は何も変えず成功。
#   bash scripts/lord_reports.sh migrate --before=<ISO8601> [--keep=<lr_id>]... [--close-on=<lr_id>=answer|done]...
#       before より前の開きの decision を answered_by: migration で閉じる(keep は残す)。--close-on は
#       その件の close_on を付ける。切り替えの時に 1 度だけ使う。
#
# 殿への字の様式(cmd_422・殿の決め factory115 ②。append が本文を書く前に検める。順にみて最初の 1 つで拒む):
#   1. 空でない行が 3 行以内。1 行目=済んだこと / 2 行目=殿に頼むこと(無ければ「なし」) / 3 行目=急ぎか・止まっている物。
#      decision の選択肢と推しと理由は 2 行目の頼みの中に収める(例「2 行目: A か B を選んでください(おすすめは A。理由 …)」)。
#   2. 2 行目が在る(頼みが無くても「なし」と書く)。
#   3. 400 字以内(前後の空白を除いた本文の字数。改行も 1 字に数える)。
#   4. 古風な言い回しが無い(下の ARCHAIC。〜ござる・〜候・文末の〜ぬ 等)。
#   5. 陣の内の略語が無い(下の JARGON。座り・三照らし・6 つの N・段階 N・内部番号 等)。
#      lr の id・URL・file の path・commit の hash は検める前に本文から除く(略語に数えぬ)。cmd_nnn は数えぬ。
#   詳細は report の file へ(本文には path を示すだけ)。一覧は下の ARCHAIC・JARGON が正本(tests/unit/test_lord_reports_format.bats で固める)。
#
# 閉じの判じ(殿の文 = <台帳の dir>/inbox/shogun.yaml と archive/inbox_shogun_*.yaml の from: lord):
#   - id が字で一致した開きの件だけ。id の在る行のどれかに保留の言があれば閉じぬ。
#   - close_on: answer … それだけで閉じる。
#   - close_on: done(欄の欠け・知らぬ値も done) … id の在る行に済みの言がある時に閉じる。
#     または「見出しの名指し」: 文の中の lr の id が 1 つだけで、最初の ■ より前の『返事』の行にそれがあり、
#     文のどこにも保留の言が無く、最初の ■ の塊に済みの言がある時。
#   - 言の一覧は下の HOLD_WORDS・DONE_WORDS(閉じた一覧。tests/unit/test_lord_reports_answered.bats で固める)。
#     否定の済み(「済みとしない」「済み とせぬ」等)と先の手(「この後に」「この後。」)も保留の言。
#     「この後」だけでは読まぬ(「済んだ。この後は陣で」を止めぬため)。
#   - 一覧と別に、言い回しの揺れる否定の済みは下の NEG_DONE_PATTERN の 1 本の正規表現で保留に読む
#     (「済み」+空白の有無+「と」「に」+「は」の有無+「しない」「せぬ」「せず」「しません」)。同じ試験で字を固める。
#   - 文の timestamp は使わぬ。誤る時は開きに残る側へ倒す。
#
# 台帳の形(queue/lord_reports.yaml・.gitignore の * で追跡外。commit しない):
#   reports:
#   - id: lr_20261109_190500_0123      # lr_<日付>_<時刻>_<乱4桁>
#     cmd: cmd_274
#     kind: decision                   # decision(殿の判断が要る) | result(終わった・止まった)
#     status: unread                   # unread | told
#     created_at: '2026-11-09T19:05:00+09:00'
#     told_at: ''
#     close_on: done                   # ここから 7 欄は decision だけ
#     contracts: [peak-sim#48]         # 対象の契約「<製品 id>#<issue 番号>」の並び。契約に依らぬ件は []
#     stage: ci                        # 上げた時点の工程: task_description|ai_review|ci|agent_implementation|other
#     answered_at: ''                  # 空・欄の欠け=開き
#     answered_by: ''                  # lord_inbox | shogun | karo | superseded | migration
#     answer_source: ''                # lord_inbox=殿の文の id / superseded=新しい lr の id
#     answer_note: ''
#     body: |
#       (様式の本文)
#   contracts と stage は集計の入力。これらが無い古い件(欄の追加より前の記録)は直さず、読む側は contracts・stage が
#   「不明」の件として扱う。読み系(unread・open・pending・answered・sweep・dashboard の塊)はこの 2 欄を見ぬ。
#
# dashboard の🚨の塊:
#   <台帳の dir>/../dashboard.md に下の 2 行の印が 1 つずつ在る時だけ、その間を開きの件で作り直す。
#     <!-- lr-open:begin (lord_reports.sh が作る。手で書かぬ) -->
#     <!-- lr-open:end -->
#   中身が変わる時だけ書き、置き換えの直前に mtime が動いておれば書かず次の呼びに回す。印の外は byte で同じ。
#
# 守り:
#   - 排他は <台帳>.lock への flock(台帳と塊を書く時だけ。読み系は原子置換ゆえ不要)。
#   - 書き換えは同じディレクトリの一時ファイルへ書いて os.replace の原子置換。
#   - 台帳が壊れていたら何も書き換えず exit 3(黙って壊すより止まる側)。python3 の yaml が無ければ exit 4。
#   - 殿の文が読めぬ時は閉じぬ。判じや塊の失敗は pending の stdout と終了コードを変えぬ。
#   - 様式は append の中だけで検める(hook・番兵は置かぬ。cmd_274 の原文の禁止は守る)。既に台帳に在る件は書き換えぬ。
#
# 殿の GitHub の動き(cmd_554・oe_ の id。台帳は scripts/owner_events.py が持つ)を、同じ口に混ぜる:
#   pending = 上の行の後に oe_ の行 / unread = 末尾に別の塊 / told = oe_ の id は owner_events.py へ回す(lr_ と混ざってよい)。
#   見張り役は pending を呼ぶだけでよい(見張り役は変えない・起こし直しも要らない)。
#   台帳の lr_ の出力と終了コードは、owner_events.py がどうなっても変わらない。open・台帳・dashboard の🚨の数には入らない。
#   owner_events.py が無い時は何も足さない。在るのに落ちる・3 秒で返らない・形に合わない字を出す時は:
#     pending = 前に成功した時の oe_ の行をそのまま出す(写し logs/owner_events/pending.last。写しが無ければ足さない。
#               1 周期だけ消えると、見張り役が同じ件の合図と知らせをもう 1 度出すため)
#     unread  = 末尾に「GitHub の側の件を読めない」の 1 行(黙ると 0 件と読むため)
#     told    = oe_ の id は「無い id」で終了 1
#
# 環境変数:
#   LORD_REPORTS_FILE  台帳の場所(既定: <このスクリプトの親>/queue/lord_reports.yaml)。試験で差し替える。
#                      殿の文と dashboard もこの場所から辿る。
#   LORD_REPORTS_OWNER_EVENTS  owner_events.py の場所(空なら呼ばない)。既定は <このスクリプトの隣>/owner_events.py。
#                      名指しが無く、LORD_REPORTS_FILE が外から渡されて OWNER_EVENTS_LEDGER が渡されていない
#                      (台帳だけ差し替えた試験・写し)時は呼ばない。
#
# 終了コード: 0 成功 / 1 無い id・打てぬ id・本文が殿への字の様式に外れた(append) / 2 使い方の誤り / 3 台帳が壊れている / 4 python3 か yaml が無い

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LORD_REPORTS_FILE_GIVEN="${LORD_REPORTS_FILE:+1}"
export LORD_REPORTS_FILE="${LORD_REPORTS_FILE:-$SCRIPT_DIR/../queue/lord_reports.yaml}"

export LORD_REPORTS_SCRIPT_DIR="$SCRIPT_DIR"

command -v python3 >/dev/null 2>&1 || { echo "lord_reports.sh: python3 が無い" >&2; exit 4; }

IFS= read -r -d '' PY <<'PYEOF'
import datetime
import fcntl
import glob
import os
import random
import re
import signal
import subprocess
import sys
import tempfile

try:
    import yaml
except ImportError:
    sys.stderr.write("lord_reports.sh: python3 の yaml (PyYAML) が無い\n")
    sys.exit(4)

PATH = os.environ["LORD_REPORTS_FILE"]
KIND_RANK = {"decision": 0, "result": 1}
LOADER = getattr(yaml, "CSafeLoader", yaml.SafeLoader)

# 閉じの判じの言(閉じた一覧)。変える時は試験も揃える。
HOLD_WORDS = ("待て", "待ち", "待つ", "帰宅の後", "帰宅後", "後で", "後ほど", "保留", "まだ", "未だ",
              "打っておらぬ", "済んでおらぬ",
              "済みとしない", "済み としない", "済みとせぬ", "済み とせぬ", "この後に", "この後。")
# 否定の済みの言い回しの揺れ(閉じぬ側へだけ広がる)
NEG_DONE_PATTERN = r"済み[\s　]*[とに][\s　]*(?:は[\s　]*)?(?:しない|せぬ|せず|しません)"
DONE_WORDS = ("打った", "打ち済み", "済んだ", "済み", "入れた", "付けた", "押した", "Import した", "据えた")
HOLD_RE = re.compile("|".join([*map(re.escape, HOLD_WORDS), NEG_DONE_PATTERN]))
# 「打ったら」「済み次第」「未済み」は済みと読まぬ。『済みではない』『打った』と言う(引用)は済みと読まぬ。鉤括弧で始まる済みの言と「わけではない」も読まぬ
DONE_RE = re.compile("(?<![未「『])(?:%s)(?!ら|なら|次第|しだい|では|でな|わけで|」|』|と言|と書)" % "|".join(map(re.escape, DONE_WORDS)))
ID_RE = re.compile(r"(?<![A-Za-z0-9_])lr_[0-9]{8}_[0-9]{6}_[0-9]{4}(?![A-Za-z0-9_])")

# 殿への字の様式(cmd_422)。append が本文を書く前に当てる閉じた一覧。変える時は試験も揃える。
MAX_LINES = 3
MAX_CHARS = 400
# decision の欄 contracts・stage(集計の入力)。stage の前の 4 つは mandate/improvements/ の記録 file の stages の key と同じ字。変える時は試験も揃える。
STAGES = ("task_description", "ai_review", "ci", "agent_implementation", "other")
CONTRACT_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*#[1-9][0-9]*$")
# 文末・読点の前(「〜ぬ」「〜候」「〜たし」を文末と読点の前だけで見るための先読み)。
_END = r"(?=$|[。、，．！？!?）)」』\s])"
_JA = "ぁ-んァ-ヶ一-龥"
# 古風な言い回し(殿への字には使わぬ)。(訳, 正規表現)。MULTILINE で当てる。誤って普通の字を拒まぬよう、
# 「ぬ」「候」「たし」「べし」「申す」は文末か読点の前だけを見る。「死ぬ」「いぬ」「しぬ」「あたし」「わたし」「気候」
# 「天候」「候補」「ぬいぐるみ」「ゆえん」は当たらぬ。
ARCHAIC = (
    ("ござる(ござった・ござらぬ・ござろう)", r"ござ(?:る|った|ら[ぬず]|ろう)"),
    ("〜候(文末・読点の前の「候」)", r"(?<=[ぁ-んァ-ヶ])候(?=[えへ]|$|[。、，．！？!?）)」』\s])"),
    ("文末・読点の前の「〜ぬ」", r"(?<=[%s])(?<![い死し])ぬ%s" % (_JA, _END)),
    ("〜ておる・〜ておった", r"[てで]お(?:る|った)"),
    ("〜ゆえ(に)", r"ゆえ(?!ん)|ゆゑ"),
    ("文末・読点の前の「〜たし」", r"(?<=[ぁ-ん])(?<![あわ])たし%s" % _END),
    ("文末・読点の前の「〜べし」", r"べし%s" % _END),
    ("〜られよ・〜されよ", r"(?:られ|され|なされ)よ%s" % _END),
    ("〜まする", r"まする"),
    ("〜仕る・仕った・仕りまし(た)", r"仕(?:った|っ(?=て)|りま(?:し|す)|る%s)" % _END),
    ("文末・読点の前の「〜申す」", r"申す%s" % _END),
    ("あらず・あらざる", r"あらず|あらざる"),
    ("御意・拙者・参上・かたじけな", r"御意|拙者|参上|かたじけな"),
)
# 陣の内の略語(殿への字では平易に言い換える)。cmd_nnn は数えぬ(「cmd_nnn(何の cmd か一言)」の形で使う)。
JARGON = (
    ("座り(据え付けの意の陣の語)", r"座り(?!心地|込|方|直)"),
    ("三照らし・照らしの(確かめの意の陣の語)", r"三照らし|照らしの"),
    ("「6 つの N」(殿の判断の 6 つの何番)", r"[6６六]\s*つの\s*[0-9０-９一二三四五六]"),
    ("段階 N(基盤の段階の番号)", r"段階\s*[0-9０-９]"),
    ("内部番号(S-nn・Qnn・Dnnn・Fnnn・factoryNNN)",
     r"(?<![A-Za-z0-9_])(?:S-[0-9]+|Q[0-9]+|[DF][0-9]{3}|factory[0-9]+)(?![A-Za-z0-9_])"),
)
# 検める前に本文から除く物(略語・古風に数えぬ): URL・lr の id・commit の hash(数字を 1 つ含む 7〜40 桁の 16 進)・path(英数と記号だけの欄を / でつないだ物。日本語の字は、末尾の欄が拡張子つきの file 名の時だけ含む)・拡張子つきの file 名。
EXEMPT_RES = tuple(re.compile(x) for x in (
    r"https?://[^\s)）」』]+",
    r"lr_[0-9]{8}_[0-9]{6}(?:_[0-9]{4})?",
    r"(?<![A-Za-z0-9_])(?=[0-9a-f]*[0-9])[0-9a-f]{7,40}(?![A-Za-z0-9_])",
    r"[A-Za-z0-9_.~$@-][A-Za-z0-9_.~$@+-]*(?:/[A-Za-z0-9_.~$@+-]+)*/[^\s/、。，．）)」』]+\.(?:md|yaml|yml|sh|py|json|bats|txt|toml|conf)(?![A-Za-z0-9_])",
    r"[A-Za-z0-9_.~$@-][A-Za-z0-9_.~$@+-]*(?:/[A-Za-z0-9_.~$@+-]+)+/?",
    r"[A-Za-z0-9_.-]+\.(?:md|yaml|yml|sh|py|json|bats|txt|toml|conf)(?![A-Za-z0-9_])",
))
ARCHAIC_RES = tuple((why, re.compile(rx, re.M)) for why, rx in ARCHAIC)
JARGON_RES = tuple((why, re.compile(rx, re.M)) for why, rx in JARGON)
HEAD_RE = re.compile(r"(?<![A-Za-z0-9_])lr_[0-9]{8}_[0-9]{6}")
SHORT_RE = re.compile(r"(?<![A-Za-z0-9_])(lr_[0-9]{8}_[0-9]{6})(?!_[0-9]{4}(?![A-Za-z0-9_]))")

BEGIN_MARK = b"<!-- lr-open:begin"
END_MARK = b"<!-- lr-open:end -->"


class Dumper(yaml.SafeDumper):
    pass


def _str(dumper, data):
    if "\n" in data:
        return dumper.represent_scalar("tag:yaml.org,2002:str", data, style="|")
    return dumper.represent_scalar("tag:yaml.org,2002:str", data)


Dumper.add_representer(str, _str)


def _list(dumper, data):
    # 台帳の list(contracts)は 1 行の形 [a, b] で書く。既定の並び(2 字下げの `- a`)は、帯の読み手
    # mods/status/hooks/lib.js の parseLedger が知らぬ形として拒み、帯の🚨が「?」になる。
    # 件を並べる reports(dict の list)は従来の並びのまま。字だけの list(contracts)だけを 1 行の形にする。
    flow = all(isinstance(x, str) for x in data)
    return dumper.represent_sequence("tag:yaml.org,2002:seq", data, flow_style=flow)


Dumper.add_representer(list, _list)


def die(code, msg):
    sys.stderr.write("lord_reports.sh: %s\n" % msg)
    sys.exit(code)


def load():
    """台帳を読んで reports のリストを返す。無い/空なら []。壊れていれば exit 3。"""
    try:
        with open(PATH, encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        return []
    try:
        data = yaml.load(text, Loader=LOADER)
    except yaml.YAMLError as e:
        die(3, "台帳が壊れている(%s): %s" % (PATH, str(e).splitlines()[0]))
    if data is None:
        return []
    if not isinstance(data, dict) or not isinstance(data.get("reports", []), (list, type(None))):
        die(3, "台帳の形が違う(reports がリストでない): %s" % PATH)
    reports = data.get("reports") or []
    for r in reports:
        if not isinstance(r, dict) or not r.get("id"):
            die(3, "台帳の件に id が無い: %s" % PATH)
    return reports


def save(reports):
    """同じディレクトリの一時ファイルへ書いて原子置換。"""
    text = yaml.dump({"reports": reports}, Dumper=Dumper, sort_keys=False,
                     allow_unicode=True, width=10**6, default_flow_style=False)
    d = os.path.dirname(os.path.abspath(PATH))
    fd, tmp = tempfile.mkstemp(prefix=".lord_reports.", suffix=".tmp", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o644)
        os.replace(tmp, PATH)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


class Locked:
    def __enter__(self):
        os.makedirs(os.path.dirname(os.path.abspath(PATH)), exist_ok=True)
        self.f = open(PATH + ".lock", "a")
        fcntl.flock(self.f, fcntl.LOCK_EX)
        return self

    def __exit__(self, *a):
        self.f.close()  # close で flock も解ける


def now():
    return datetime.datetime.now().astimezone().replace(microsecond=0)


def s(v):
    return "" if v is None else str(v)


def epoch(created_at):
    if isinstance(created_at, datetime.datetime):
        dt = created_at
    else:
        try:
            dt = datetime.datetime.fromisoformat(s(created_at))
        except ValueError:
            return None
    if dt.tzinfo is None:
        dt = dt.astimezone()  # 時差なしはローカル時刻とみなす
    return int(dt.timestamp())


def one_line(v):
    return " ".join(s(v).split())


def first_line(body):
    return next((one_line(x) for x in s(body).splitlines() if x.strip()), "")


def is_open(r):
    return s(r.get("kind")) == "decision" and not s(r.get("answered_at")).strip()


def close_on_of(r):
    """answer と字で書いた件だけが answer。欄の欠け・空・知らぬ値は done(閉じにくい側)。"""
    return "answer" if r.get("close_on") == "answer" else "done"


def set_fields(r, **kw):
    """欄を改める。body は末尾に保つ。"""
    has_body = "body" in r
    body = r.pop("body", None)
    r.update(kw)
    if has_body:
        r["body"] = body


def close(r, by, source, note):
    set_fields(r, answered_at=now().isoformat(), answered_by=by,
               answer_source=source, answer_note=one_line(note))


# ---------------------------------------------------------------- 殿の文と閉じの判じ

def lord_messages(opens):
    """(殿の文の列, 今の inbox の文の列, 読めなかったか) を返す。退避の分は開きがある時だけ読む。"""
    base = os.path.dirname(os.path.abspath(PATH))
    current = os.path.join(base, "inbox", "shogun.yaml")
    files = []
    if opens:
        days = [s(r.get("created_at"))[:10].replace("-", "") for r in opens]
        oldest = min((d for d in days if d.isdigit() and len(d) == 8), default="")
        if any(not (d.isdigit() and len(d) == 8) for d in days):
            oldest = ""
        for p in sorted(glob.glob(os.path.join(glob.escape(base), "archive", "inbox_shogun_*.yaml"))):
            if os.path.basename(p)[len("inbox_shogun_"):][:8] >= oldest:
                files.append(p)
    files.append(current)
    every, latest, broken = [], [], False
    for p in files:
        try:
            with open(p, encoding="utf-8") as f:
                data = yaml.load(f.read(), Loader=LOADER)
            msgs = [] if data is None else (data.get("messages") or [])
            if not isinstance(msgs, list):
                raise ValueError("messages がリストでない")
        except FileNotFoundError:
            continue
        except Exception as e:  # 読めぬ・解けぬ file の文では閉じぬ
            sys.stderr.write("lord_reports.sh: 殿の文を読めぬ(%s): %s\n" % (p, one_line(e)[:200]))
            broken = True
            continue
        got = [m for m in msgs if isinstance(m, dict) and m.get("from") == "lord"
               and isinstance(m.get("id"), str) and isinstance(m.get("content"), str)]
        every.extend(got)
        if p == current:
            latest = got
    return every, latest, broken


def heading_reply_done(content, rid):
    """見出しの名指し(done の件): 文の lr の id は 1 つだけ・最初の ■ より前の『返事』の行にそれがある・
    文のどこにも保留の言が無い・最初の ■ の塊に済みの言がある。"""
    if len(set(HEAD_RE.findall(content))) != 1 or HOLD_RE.search(content):
        return False
    lines = content.splitlines()
    marks = [i for i, x in enumerate(lines) if x.lstrip().startswith("■")]
    if not marks:
        return False
    if not any(rid in ID_RE.findall(x) and "返事" in x for x in lines[:marks[0]]):
        return False
    end = marks[1] if len(marks) > 1 else len(lines)
    return any(DONE_RE.search(x) for x in lines[marks[0]:end])


def judge(content, rid, close_on):
    """id の在る殿の文 1 通で閉じるか。閉じるなら None、閉じぬなら訳。"""
    id_lines = [x for x in content.splitlines() if rid in ID_RE.findall(x)]
    if not id_lines:
        return "id が無い"
    if any(HOLD_RE.search(x) for x in id_lines):
        return "保留の言"
    if close_on == "answer":
        return None
    if any(DONE_RE.search(x) for x in id_lines) or heading_reply_done(content, rid):
        return None
    return "済みの言なし"


def sweep(dry=False):
    """殿の文で閉じる。戻り値 (閉じた[(lr, 文 id)], ⚠ の行)。閉じる物がある時だけ書く。"""
    reports = load()
    opens = [r for r in reports if is_open(r)]
    every, latest, broken = lord_messages(opens)
    found, kept = {}, []
    for r in opens:
        rid = s(r.get("id"))
        for m in every:
            if rid not in ID_RE.findall(m["content"]):
                continue
            why = judge(m["content"], rid, close_on_of(r))
            if why is None:
                found[rid] = m
                break
            kept.append((rid, why, m["id"]))
    warnings = []
    for rid, why, mid in kept:
        if rid not in found:
            warnings.append("⚠ 閉じず(%s): %s / 文 %s" % (why, rid, mid))
    for r in opens:
        rid = s(r.get("id"))
        if rid in found:
            continue
        for m in every:
            if rid.rsplit("_", 1)[0] in SHORT_RE.findall(m["content"]) and rid not in ID_RE.findall(m["content"]):
                warnings.append("⚠ 閉じず(桁が欠ける): %s / 文 %s" % (rid, m["id"]))
    known = {s(r.get("id")) for r in reports}
    for m in latest:
        for rid in dict.fromkeys(ID_RE.findall(m["content"])):
            if rid not in known:
                warnings.append("⚠ 台帳に無い id: %s / 文 %s" % (rid, m["id"]))
    if broken:
        warnings.append("⚠ 殿の文を読めぬ: 読めぬ文では閉じの判じをしておらぬ")
    warnings = list(dict.fromkeys(warnings))
    closed = [(rid, m["id"]) for rid, m in found.items()]
    if found and not dry:
        with Locked():
            reports = load()
            closed = []
            for r in reports:
                m = found.get(s(r.get("id")))
                if m is not None and is_open(r):
                    close(r, "lord_inbox", m["id"], m.get("via") or "印無し")
                    closed.append((s(r.get("id")), m["id"]))
            if closed:
                save(reports)
    return closed, warnings


# ---------------------------------------------------------------- dashboard の🚨の塊

def render_block(reports):
    out = []
    for r in reports:
        if not is_open(r):
            continue
        text = "【%s】%s" % (one_line(r.get("cmd")), first_line(r.get("body"))[:120])
        tail = "(%s・%s)" % (s(r.get("created_at"))[:16].replace("T", " "), one_line(r.get("id")))
        line = "- " + text + tail
        while "<!--" in line or "-->" in line:
            line = line.replace("<!--", "").replace("-->", "")
        out.append(line.encode("utf-8", "replace"))
    return out or ["（なし）".encode("utf-8")]


def dashboard_pass(write):
    """塊が台帳と食い違えば True。write なら書き換える。印が 1 つずつ揃わねば何もせぬ。"""
    root = os.path.dirname(os.path.dirname(os.path.abspath(PATH)))
    path = os.path.realpath(os.path.join(root, "dashboard.md"))
    try:
        before = os.stat(path)
        with open(path, "rb") as f:
            data = f.read()
    except FileNotFoundError:
        return False
    lines = data.split(b"\n")
    begins = [i for i, x in enumerate(lines) if x.startswith(BEGIN_MARK)]
    ends = [i for i, x in enumerate(lines) if x.rstrip(b"\r") == END_MARK]
    if not begins and not ends:
        return False
    if len(begins) != 1 or len(ends) != 1 or ends[0] <= begins[0]:
        sys.stderr.write("lord_reports.sh: dashboard の印が 1 つずつ揃わぬゆえ塊を書かぬ: %s\n" % path)
        return False
    block = render_block(load())
    if lines[begins[0] + 1:ends[0]] == block:
        return False
    if not write:
        return True
    new = b"\n".join(lines[:begins[0] + 1] + block + lines[ends[0]:])
    fd, tmp = tempfile.mkstemp(prefix=".dashboard.lr.", suffix=".tmp", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(new)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, before.st_mode & 0o777)
        after = os.stat(path)
        if (after.st_mtime_ns, after.st_size, after.st_ino) != (before.st_mtime_ns, before.st_size, before.st_ino):
            os.unlink(tmp)  # 他の書き手が動いた。次の呼びに回す
            return True
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return True


def update_dashboard():
    """塊の失敗は呼び出し元の出力と終了コードを変えぬ。"""
    try:
        if dashboard_pass(False):
            with Locked():
                dashboard_pass(True)
    except SystemExit:
        pass
    except Exception as e:
        sys.stderr.write("lord_reports.sh: dashboard の塊を書けぬ: %s\n" % one_line(e)[:200])


def maintain():
    """pending・unread・open・append の頭の判じ。失敗しても呼び出し元は続く。⚠ の行を返す。"""
    warnings = []
    try:
        warnings = sweep()[1]
    except SystemExit:
        pass
    except Exception as e:
        sys.stderr.write("lord_reports.sh: 閉じの判じに失敗(閉じておらぬ): %s\n" % one_line(e)[:200])
    update_dashboard()
    return warnings


# ---------------------------------------------------------------- 殿の GitHub の動き(cmd_554)

OE_TIMEOUT = 3  # 秒。pending は見張り役が周期ごとに呼ぶ道ゆえ、待たない
OE_ID_RE = re.compile(r"(?<![A-Za-z0-9_])oe_[0-9]{8}_[0-9]{6}_[0-9a-f]{4}(?![A-Za-z0-9_])")
OE_PENDING_RE = re.compile(rb"oe_[0-9]{8}_[0-9]{6}_[0-9a-f]{4}\t[0-9]{1,12}")
CONTROL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")
OE_HEAD = "── 殿の動き(oe_・読み元で確かめた物。扱ったら told <id> で閉じる) ──"
OE_UNREADABLE = "⚠ GitHub の側の件を読めない(owner_events.py unread の失敗)"


def owner_events_tool():
    named = os.environ.get("LORD_REPORTS_OWNER_EVENTS")
    if named is not None:
        return named
    # 台帳だけを差し替えた呼び(試験・写し)からは、本物の owner_events の台帳を読みも書きもしない
    if os.environ.get("LORD_REPORTS_FILE_GIVEN") and not os.environ.get("OWNER_EVENTS_LEDGER"):
        return ""
    here = os.environ.get("LORD_REPORTS_SCRIPT_DIR", "")
    return os.path.join(here, "owner_events.py") if here else ""


def owner_events_present():
    tool = owner_events_tool()
    return bool(tool) and os.path.isfile(tool)


def owner_events(*args):
    """owner_events.py を 1 回呼ぶ。戻り値 (終了コード, stdout の bytes)。無い・起こせない・時間切れは (None, b"")。
    stderr は捨てる(この script の出力を変えない)。時間切れは process の組ごと止める。"""
    try:
        if not owner_events_present():
            return None, b""
        p = subprocess.Popen([sys.executable, "-I", owner_events_tool(), *args], stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)
        try:
            out = p.communicate(timeout=OE_TIMEOUT)[0]
        except BaseException as e:
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass
            p.stdout.close()  # 組を抜けた子が pipe を握っていても待たない
            p.wait()
            if not isinstance(e, Exception):
                raise
            return None, b""
        return p.returncode, out
    except Exception:
        return None, b""


def pending_last_path():
    return os.path.join(repo_root(), "logs", "owner_events", "pending.last")


def read_pending_last():
    try:
        with open(pending_last_path(), "rb") as f:
            return [x.decode("ascii") for x in f.read().split(b"\n") if OE_PENDING_RE.fullmatch(x)]
    except OSError:
        return []


def write_pending_last(lines):
    """成功のたびに写しを置き換える(中身が変わる時だけ)。書けなくても pending は続ける。"""
    path = pending_last_path()
    if lines == read_pending_last():
        return
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".pending.", suffix=".tmp", dir=os.path.dirname(path))
        with os.fdopen(fd, "w", encoding="ascii") as f:
            f.write("".join(x + "\n" for x in lines))
        os.replace(tmp, path)
    except OSError as e:
        sys.stderr.write("lord_reports.sh: oe_ の写しを書けない: %s\n" % one_line(e)[:200])


def owner_pending_lines():
    if not owner_events_present():
        return []
    rc, out = owner_events("pending")
    rows = [x for x in out.split(b"\n") if x]
    if rc != 0 or not all(OE_PENDING_RE.fullmatch(x) for x in rows):
        return read_pending_last()
    lines = [x.decode("ascii") for x in rows]
    write_pending_last(lines)
    return lines


def owner_unread_block():
    """unread の末尾に足す塊。owner_events.py が無い・0 件の時は ""。読めない時は 1 行。"""
    if not owner_events_present():
        return ""
    rc, out = owner_events("unread")
    if rc != 0:
        return OE_UNREADABLE
    try:
        text = out.decode("utf-8")
    except UnicodeDecodeError:
        return OE_UNREADABLE
    text = CONTROL_RE.sub(" ", text).strip("\n")
    if not text.strip():
        return ""
    return OE_HEAD + "\n" + text if OE_ID_RE.search(text) else OE_UNREADABLE


def owner_told(args):
    """oe_ の id を owner_events.py で told にし、台帳の側で扱う引数(順はそのまま)を返す。
    改められなかった oe_ の id は残すので、台帳の側が「無い id」として終了 1 にする。"""
    rest, alive = [], True
    for i in args:
        if alive and OE_ID_RE.fullmatch(i):
            rc = owner_events("told", i)[0]
            if rc == 0:
                continue
            alive = rc is not None  # 呼べない・時間切れの後は、残りの件で待たない
        rest.append(i)
    return rest


# ---------------------------------------------------------------- 引数

def parse(sub, args, names):
    """--name=value / --name value を拾う。戻り値 (位置引数, {name: [値...]}, 旗の集合)。"""
    pos, opts, i = [], {}, 0
    while i < len(args):
        a = args[i]
        name, eq, value = a.partition("=")
        if name in names:
            if not eq:
                if i + 1 >= len(args):
                    die(2, "%s: %s の値が無い" % (sub, name))
                i += 1
                value = args[i]
            opts.setdefault(name, []).append(value)
        elif a.startswith("-"):
            die(2, "%s: 不明な引数: %s" % (sub, a))
        else:
            pos.append(a)
        i += 1
    return pos, opts


def shown(text, m):
    """外れた字を、同じ行の前の 4 字まで添えて見せる。"""
    start = max(text.rfind("\n", 0, m.start()) + 1, m.start() - 4)
    return text[start:m.end()]


def format_error(body):
    """殿への字の様式(上の「殿への字の様式」)に外れたら、外れた決まりの 1 行(ERROR: 付き)を返す。通れば None。"""
    text = body.strip()
    lines = [x for x in text.splitlines() if x.strip()]
    if len(lines) > MAX_LINES:
        return "ERROR: 本文は空でない行が %d 行以内(今 %d 行)。1 行目=済んだこと・2 行目=殿に頼むこと・3 行目=急ぎか止まっている物" % (MAX_LINES, len(lines))
    if len(lines) < 2:
        return "ERROR: 2 行目(殿に頼むこと。頼みが無ければ「なし」)が無い"
    if len(text) > MAX_CHARS:
        return "ERROR: 本文は %d 字以内(今 %d 字)。詳細は report の file へ(path だけ示す)" % (MAX_CHARS, len(text))
    plain = text
    for rx in EXEMPT_RES:
        plain = rx.sub(" ", plain)
    for why, rx in ARCHAIC_RES:
        m = rx.search(plain)
        if m:
            return "ERROR: 古風な言い回し「%s」が本文にある(%s)。平易な現代語で書く" % (shown(plain, m), why)
    for why, rx in JARGON_RES:
        m = rx.search(plain)
        if m:
            return "ERROR: 陣の内の略語「%s」が本文にある(%s)。平易に言い換える" % (shown(plain, m), why)
    return None


# ---------------------------------------------------------------- 殿の gh を使わせる頼みの検め(cmd_551)

# 認証の前後の手順の正本(この順)。紙に貼る見本は templates/lord-gh-steps.md(試験で同じ事を固める)。「打つ行」は場所取り。
GH_STEPS = ("export GH_TELEMETRY=false", "gh auth login", "gh auth status", "打つ行", "gh auth logout")
GH_SUBS = ("auth|api|pr|issue|repo|run|label|secret|variable|release|workflow|ruleset|search|cache|gist|browse|status|"
           "config|extension|alias|attestation|codespace|org|project|ssh-key|gpg-key")
# 本文の中の gh の命令(gh-factory・pr-write は当たらぬ)
GH_TEXT_RE = re.compile(r"(?<![A-Za-z0-9_.-])gh[ \t]+(%s)(?![A-Za-z0-9_-])" % GH_SUBS)
# shell の字の中で命令の位置(行の頭・区切りの後・then などの後)。引用と注を落とした字に当てる
_AT = r"(?:^|[;&|({`!]|\$\(|(?<![A-Za-z0-9_-])(?:then|do|else|elif|if|while|until|command|exec|env|sudo|time|nohup|xargs|timeout[ \t]+[0-9]+[smh]?)(?=[ \t]))[ \t]*(?:[A-Za-z_][A-Za-z0-9_]*=[^ \t\n;]*[ \t]+)*"
# 版と使い方の表示は、アカウントを使わないので数えない
_NO_ACCOUNT = r"(?![ \t]+(?:--version|--help|version|help)(?![A-Za-z0-9_-]))"
GH_CALL_RE = re.compile(_AT + r"(?:[^ \t\n;&|]*/)?(gh)(?![A-Za-z0-9_-])" + _NO_ACCOUNT + r"(?=[ \t]+[^ \t\n]|[ \t]*(?:$|[;&|`]))", re.M)
_SCRIPT = r"(?:\$\{HOME(?::\?)?\}|\$HOME|~)?[A-Za-z0-9_./-]*[A-Za-z0-9_-]\.sh(?![A-Za-z0-9_])"
SCRIPT_RE = re.compile(_SCRIPT)
RUN_RE = re.compile(_AT + r"(?:(?:bash|sh|source|\.)[ \t]+(?:-[A-Za-z]+[ \t]+)*)?(" + _SCRIPT + ")", re.M)
# 本文が打てと頼む形(名指した script が手元に無い時に断るのはこの形だけ)。前が bash・sh / 後ろが「を打つ」等
ASK_BEFORE_RE = re.compile(r"(?<![A-Za-z0-9_.-])(?:bash|sh)[ \t]+(?:-[A-Za-z]+[ \t]+)*[\"']?$")
ASK_AFTER_RE = re.compile(r"[`\"'」』]*[ \t]*を(?:打つ|打って|走らせる|走らせて|実行)")
PAPER_RE = re.compile(r"(?:\$\{HOME(?::\?)?\}|\$HOME|~)?[A-Za-z0-9_./-]*queue/reports/[A-Za-z0-9_./-]+\.md(?![A-Za-z0-9_])")
# 打つ行の塊と読む fence の言語(text・yaml・diff 等は打つ行でない)
SHELL_LANGS = ("", "bash", "sh", "shell", "console", "zsh")


def shell_code(src):
    """shell の字から、注・引用の中の字・here-document の本体を落とす。"" の中の $( ) と ` ` は残す。
    引用の字は _ 1 つに替える(.sh で終わる 1 語の引用は中身を残す)。閉じの無い引用は字として読む。"""
    out, stack, heredocs = [], [["code", 0]], []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        mode = stack[-1][0]
        if mode == "dq":
            if c == "\\":
                i += 2
                continue
            if c == '"':
                stack.pop()
            elif src.startswith("$(", i):
                out.append("$(")
                stack.append(["sub", 0])
                i += 2
                continue
            elif c == "`":
                out.append("`")
                stack.append(["bt", 0])
            i += 1
            continue
        if c == "\\":
            out.append(src[i:i + 2])
            i += 2
            continue
        if c in "\"'":
            m = re.match(r"([\"'])([^\"'\s]*\.sh)\1", src[i:])
            if m:
                out.append(m.group(2))
                i += m.end()
                continue
            j = src.find(c, i + 1)
            if j >= 0:
                out.append("_")
                if c == "'":
                    i = j + 1
                else:
                    stack.append(["dq", 0])
                    i += 1
                continue
        elif c == "#" and (i == 0 or src[i - 1] in " \t\n;(&|"):
            j = src.find("\n", i)
            i = n if j < 0 else j
            continue
        elif c == "<" and src.startswith("<<", i) and not src.startswith("<<<", i) and (i == 0 or src[i - 1] != "<"):
            m = re.match(r"<<(-?)[ \t]*\\?([\"']?)([A-Za-z_][A-Za-z0-9_]*)\2", src[i:])
            if m:
                line = "".join(out).rsplit("\n", 1)[-1]
                fed = re.search(r"(?:^|[;&|])[ \t]*(?:sudo[ \t]+)?(?:bash|sh)(?![A-Za-z0-9_-])[^;&|]*$", line)
                heredocs.append((m.group(3), m.group(1) == "-", bool(fed)))
                i += m.end()
                continue
        elif c == "\n" and heredocs:
            out.append("\n")
            i += 1
            for word, dash, fed in heredocs:
                body = []
                while i < n:
                    j = src.find("\n", i)
                    j = n if j < 0 else j
                    line, i = src[i:j], j + 1
                    if (line.lstrip("\t") if dash else line) == word:
                        break
                    body.append(line)
                if fed:
                    out.append(shell_code("\n".join(body)) + "\n")
            heredocs = []
            continue
        elif c == "(" and mode == "sub":
            stack[-1][1] += 1
        elif c == ")" and mode == "sub":
            if stack[-1][1] == 0:
                stack.pop()
            else:
                stack[-1][1] -= 1
        elif c == "`":
            if mode == "bt":
                stack.pop()
            else:
                stack.append(["bt", 0])
        out.append(c)
        i += 1
    return "".join(out)


class Unreadable(Exception):
    pass


def repo_root():
    return os.path.dirname(os.path.dirname(os.path.abspath(PATH)))


def read_named(kind, name, candidates):
    for p in candidates:
        if os.path.isfile(p):
            try:
                with open(p, encoding="utf-8", errors="replace") as f:
                    return f.read()
            except OSError:
                break
    raise Unreadable("名指した%s %s が無いか読めず、殿の gh を使うかを判じられない" % (kind, name))


def expand(name):
    name = re.sub(r"^(?:\$\{HOME(?::\?)?\}|\$HOME|~)(?=/)", lambda _: os.path.expanduser("~"), name)
    return name if os.path.isabs(name) else os.path.join(repo_root(), name)


def script_paths(name):
    """名指した script の置き場の候補。路の無い名は scripts/ の下も探す。"""
    found = [expand(name)]
    if "/" not in name and not os.path.isfile(found[0]):
        found = sorted(glob.glob(os.path.join(glob.escape(repo_root()), "scripts", "**", name), recursive=True)) or found
    return found


def script_calls_gh(name):
    """名指した script の中身が gh を呼ぶか。gh-factory・pr-write は殿の gh でないので数えない。"""
    if os.path.basename(name).startswith(("gh-factory", "pr-write")):
        return False
    return any(GH_CALL_RE.search(shell_code(read_named(" script", name, [p]))) for p in script_paths(name))


def asked_scripts(text):
    """本文が打てと頼む形で名指す script の名の集まり。"""
    return {m.group(0) for m in SCRIPT_RE.finditer(text)
            if m.group(0).startswith((".work/", "./.work/", "/", "~", "$HOME", "${HOME"))
            or ASK_BEFORE_RE.search(text[:m.start()]) or ASK_AFTER_RE.match(text, m.end())}


def typed_blocks(paper):
    """紙の打つ行の塊の字の列。shell の fence と、番号の行が `…` 1 つの形(後ろの括弧の注は可)を読む。"""
    blocks, fence, keep, lines = [], None, False, []
    for line in paper.splitlines():
        m = re.match(r"[ \t]*(`{3,}|~{3,})[ \t]*([^`]*?)[ \t]*$", line)
        if fence is None:
            if m:
                fence, keep, lines = m.group(1), m.group(2).lower() in SHELL_LANGS, []
            else:
                item = re.match(r"[ \t]*[0-9]+[.)][ \t]+`([^`]+)`[ \t]*(?:[((].*)?$", line)
                if item:
                    blocks.append(item.group(1))
        elif m and m.group(1).startswith(fence) and not m.group(2):
            if keep:
                blocks.append("\n".join(lines))
            fence = None
        else:
            lines.append(re.sub(r"^([ \t]*)\$ ", r"\1", line))
    if fence is not None and keep:
        blocks.append("\n".join(lines))
    return blocks


def step_re(step):
    return r"(?<![A-Za-z0-9_-])" + r"[ \t]+".join(map(re.escape, step.split())) + r"(?![A-Za-z0-9_=-])"


def missing_steps(have):
    return " / ".join("%d %s" % (i + 1, GH_STEPS[i]) for i in have)


def paper_gap(paper):
    """紙の打つ行の塊を順に読む。(殿の gh を使う行が在るか, 欠けの字 or None)。
    logout の後の gh の行は、login と status をもう一度要る。"""
    events = []
    for block in typed_blocks(paper):
        code = shell_code(block)
        found = []
        for i, step in enumerate(GH_STEPS):
            if step != "打つ行":
                found += [(m.start(), i) for m in re.finditer(step_re(step), code)]
        for m in GH_CALL_RE.finditer(code):
            sub = re.match(r"[ \t]*([a-z-]*)", code[m.end(1):]).group(1)
            if sub != "auth":
                found.append((m.start(1), 3))
        for m in RUN_RE.finditer(code):
            if script_calls_gh(m.group(1)):
                found.append((m.start(1), 3))
        events += [i for _, i in sorted(found)]
    if 3 not in events:
        return False, None
    have, waiting = set(), False
    for i in events:
        if i == 3:
            lack = [k for k in (0, 1, 2) if k not in have]
            if lack:
                return True, "打つ行の前に無いか順が違う: " + missing_steps(lack)
            waiting = True
        elif i == 4:
            waiting = False
            have -= {1, 2}
        elif i == 0 or (i - 1) in have:
            have.add(i)
    return True, "打つ行の後に無い: " + missing_steps([4]) if waiting else None


def body_gap(body, targets):
    """本文に 5 つがこの順で在るか。欠けの字 or None。targets は「打つ行」と読む字の正規表現の列。"""
    pats = [step_re(x) for x in GH_STEPS]
    pats[3] = "|".join([r"打つ行|紙の(?:[0-9]+ )?行", r"(?<![A-Za-z0-9_.-])gh[ \t]+(?!auth(?![a-z]))(?:%s)(?![A-Za-z0-9_-])" % GH_SUBS] + targets)
    absent = [i for i, p in enumerate(pats) if not re.search(p, body)]
    if absent:
        return "無い: " + missing_steps(absent)
    pos = 0
    for i, p in enumerate(pats):
        m = re.compile(p).search(body, pos)
        if not m:
            return "順が違う: " + missing_steps([i]) + " が前の手順の後に無い"
        pos = m.end()
    return None


def gh_error(body):
    """decision の本文が殿の gh を使う頼みで、認証の手順が欠ければ ERROR: の 1 行。それ以外は None。"""
    text = re.sub(r"https?://[^\s)）」』]+", " ", body)
    why, targets, papers = [], [], []
    try:
        if GH_TEXT_RE.search(text):
            why.append("本文に gh の命令が在る")
        rest = PAPER_RE.sub(" ", text)
        asked = asked_scripts(rest)
        for name in dict.fromkeys(SCRIPT_RE.findall(rest)):
            # 手元に無い script は、打てと頼む形でなければ名を挙げただけと読む
            if name not in asked and not any(map(os.path.exists, script_paths(name))):
                continue
            if script_calls_gh(name):
                why.append("本文が名指す %s が gh を呼ぶ" % name)
                targets.append(re.escape(name))
        for name in dict.fromkeys(PAPER_RE.findall(text)):
            uses, gap = paper_gap(read_named("紙", name, [expand(name)]))
            if uses:
                why.append("本文が名指す紙 %s の打つ行が gh を使う" % name)
                targets.append(re.escape(name))
                if gap:
                    papers.append("紙 %s の打つ行(```bash の塊か番号の行の `…`)は、%s" % (name, gap))
    except Unreadable as e:
        return "ERROR: 本文が%s。路を直す" % e
    if not why:
        return None
    gaps = []
    gap = body_gap(text, targets)
    if gap:
        gaps.append("本文は、" + gap)
    gaps += papers
    if not gaps:
        return None
    return "ERROR: 殿の gh を使う頼み(%s)に認証の手順が足りない。%s。順は %s(見本 templates/lord-gh-steps.md)" % (
        why[0], "。".join(gaps), " → ".join("%d %s" % (i + 1, x) for i, x in enumerate(GH_STEPS)))


def fields_error(contracts_raw, stage):
    """decision の欄 contracts・stage の検め。外れたら ERROR: 付きの 1 行、通れば None。
    contracts_raw は --contracts の値(無ければ None。空の並びは "")。"""
    if contracts_raw is None:
        return "ERROR: decision には --contracts=<製品 id>#<issue 番号>[,...] が要る(契約に依らぬ件は空の並びを明に --contracts= と書く)"
    if stage is None:
        return "ERROR: decision には --stage=<%s> が要る" % "|".join(STAGES)
    if stage not in STAGES:
        return "ERROR: --stage は %s のどれか(今 %r)" % ("|".join(STAGES), stage)
    if contracts_raw.strip():
        items = [x.strip() for x in contracts_raw.split(",")]
        for x in items:
            if not CONTRACT_RE.match(x):
                return "ERROR: --contracts の「%s」は <製品 id>#<issue 番号> の形でない(例 peak-sim#48)" % x
        if len(set(items)) != len(items):
            return "ERROR: --contracts に同じ契約が重なっている: %s" % contracts_raw.strip()
    return None


def parse_contracts(raw):
    return [x.strip() for x in raw.split(",")] if raw.strip() else []


def cmd_append(args):
    pos, opts = parse("append", args, ("--cmd", "--kind", "--close-on", "--supersedes", "--contracts", "--stage"))
    if pos:
        die(2, "append: 不明な引数: %s" % pos[0])
    cmd = opts.get("--cmd", [None])[-1]
    kind = opts.get("--kind", [None])[-1]
    close_on = opts.get("--close-on", [None])[-1]
    olds = opts.get("--supersedes", [])
    contracts_raw = opts.get("--contracts", [None])[-1]
    stage = opts.get("--stage", [None])[-1]
    if not cmd:
        die(2, "append: --cmd=<id> が要る")
    if kind not in KIND_RANK:
        die(2, "append: --kind=decision|result が要る")
    if close_on is not None and (kind != "decision" or close_on not in ("answer", "done")):
        die(2, "append: --close-on=answer|done は decision だけ")
    if olds and (kind != "decision" or len(olds) != 1 or not olds[0]):
        die(2, "append: --supersedes=<旧 lr> は decision だけ・1 つ")
    if kind != "decision" and (contracts_raw is not None or stage is not None):
        die(2, "append: --contracts・--stage は decision だけ")
    if len(opts.get("--contracts", [])) > 1 or len(opts.get("--stage", [])) > 1:
        die(2, "append: --contracts・--stage は 1 回ずつ")
    body = sys.stdin.read().rstrip()
    if not body.strip():
        die(2, "append: 本文(標準入力)が空")
    bad = fields_error(contracts_raw, stage) if kind == "decision" else None
    if bad:
        sys.stderr.write(bad + "\n")
        sys.exit(1)
    bad = format_error(body) or (gh_error(body) if kind == "decision" else None)
    if bad:
        sys.stderr.write(bad + "\n")
        sys.exit(1)
    body += "\n"
    maintain()
    with Locked():
        reports = load()
        by_id = {s(r.get("id")): r for r in reports}
        old = None
        if olds:
            old = by_id.get(olds[0])
            if old is None or not is_open(old):
                die(1, "append: --supersedes は開きの decision だけ(何も変えておらぬ): %s" % olds[0])
        t = now()
        while True:
            rid = "lr_%s_%04d" % (t.strftime("%Y%m%d_%H%M%S"), random.randrange(10000))
            if rid not in by_id:
                break
        new = {"id": rid, "cmd": cmd, "kind": kind, "status": "unread",
               "created_at": t.isoformat(), "told_at": ""}
        if kind == "decision":
            new.update(close_on=close_on or "done", contracts=parse_contracts(contracts_raw), stage=stage,
                       answered_at="", answered_by="", answer_source="", answer_note="")
        new["body"] = body
        reports.append(new)
        if old is not None:
            close(old, "superseded", rid, "")
        save(reports)
    update_dashboard()
    print(rid)


def cmd_unread(args):
    if args:
        die(2, "unread: 引数は取らぬ")
    warnings = maintain()
    reports = load()
    unread = [r for r in reports if s(r.get("status")) == "unread"]
    unread.sort(key=lambda r: KIND_RANK.get(s(r.get("kind")), 9))  # 安定ソート=同種は追記順
    out = []
    for r in unread:
        head = "■ %s [%s] %s %s" % (s(r.get("id")), s(r.get("kind")), s(r.get("cmd")), s(r.get("created_at")))
        if s(r.get("kind")) == "decision" and not is_open(r):
            head += " (答え済み)"
        out.append(head + "\n" + s(r.get("body")).rstrip("\n"))
    opens = [r for r in reports if is_open(r)]
    if opens:
        rows = ["── 開きの🚨 %d 件(語り直さぬ。殿の今の返事が当たれば answered を打つ) ──" % len(opens)]
        rows += ["- %s %s [%s] %s" % (s(r.get("id")), s(r.get("cmd")), close_on_of(r),
                                     first_line(r.get("body"))[:120]) for r in opens]
        out.append("\n".join(rows))
    if warnings:
        out.append("\n".join(warnings))
    if out:
        sys.stdout.write("\n\n".join(out) + "\n")
    sys.stdout.flush()
    block = owner_unread_block()
    if block:
        try:
            sys.stdout.write(("\n" if out else "") + block + "\n")
        except UnicodeError as e:
            sys.stderr.write("lord_reports.sh: 殿の GitHub の動きを出せない: %s\n" % one_line(e)[:200])


def cmd_told(args):
    if not args:
        die(2, "told: <id> が要る")
    args = owner_told(args)
    if not args:
        return
    with Locked():
        reports = load()
        by_id = {s(r.get("id")): r for r in reports}
        missing = [i for i in args if i not in by_id]
        t = now().isoformat()
        changed = False
        for i in args:
            r = by_id.get(i)
            if r is not None and s(r.get("status")) != "told":
                r["status"] = "told"
                r["told_at"] = t
                changed = True
        if changed:
            save(reports)
    if missing:
        die(1, "told: 無い id: %s" % " ".join(missing))


def cmd_pending(args):
    if args:
        die(2, "pending: 引数は取らぬ")
    maintain()
    for r in load():
        if s(r.get("status")) != "unread":
            continue
        e = epoch(r.get("created_at"))
        if e is None:
            sys.stderr.write("lord_reports.sh: created_at が読めぬ(epoch 0 とする): %s\n" % s(r.get("id")))
            e = 0
        sys.stdout.write("%s\t%d\n" % (s(r.get("id")), e))
    sys.stdout.flush()
    for line in owner_pending_lines():
        sys.stdout.write(line + "\n")


def cmd_open(args):
    if args:
        die(2, "open: 引数は取らぬ")
    warnings = maintain()
    for r in load():
        if is_open(r):
            sys.stdout.write("\t".join([s(r.get("id")), one_line(r.get("cmd")), close_on_of(r),
                                        s(r.get("created_at")), first_line(r.get("body"))[:120]]) + "\n")
    sys.stdout.flush()
    for w in warnings:
        sys.stderr.write(w + "\n")


def cmd_sweep(args):
    if args not in ([], ["--dry-run"]):
        die(2, "sweep: 引数は --dry-run だけ")
    dry = bool(args)
    closed, warnings = sweep(dry)
    for rid, mid in closed:
        print("%s: %s / 文 %s" % ("閉じる(dry-run)" if dry else "閉じた", rid, mid))
    for w in warnings:
        print(w)
    if not dry:
        update_dashboard()


def cmd_answered(args):
    ids, opts = parse("answered", args, ("--by", "--note"))
    by = opts.get("--by", [None])[-1]
    note = opts.get("--note", [""])[-1]
    if not ids:
        die(2, "answered: <lr_id> が要る")
    if by not in ("shogun", "karo"):
        die(2, "answered: --by=shogun|karo が要る")
    if not note.strip():
        die(2, "answered: --note=<要旨> が要る")
    with Locked():
        reports = load()
        by_id = {s(r.get("id")): r for r in reports}
        bad = [i for i in ids if i not in by_id or s(by_id[i].get("kind")) != "decision"]
        if bad:
            die(1, "answered: 無い id か decision でない(何も変えておらぬ): %s" % " ".join(bad))
        if by == "karo":
            only = [i for i in ids if close_on_of(by_id[i]) == "answer"]
            if only:
                die(1, "answered: answer の件は家老が閉じぬ(何も変えておらぬ): %s" % " ".join(only))
        changed = False
        for i in ids:
            if is_open(by_id[i]):
                close(by_id[i], by, "", note)
                changed = True
        if changed:
            save(reports)
    update_dashboard()


def cmd_migrate(args):
    pos, opts = parse("migrate", args, ("--before", "--keep", "--close-on"))
    if pos:
        die(2, "migrate: 不明な引数: %s" % pos[0])
    before = epoch(opts.get("--before", [""])[-1])
    if before is None:
        die(2, "migrate: --before=<ISO8601> が要る")
    keep = [i for v in opts.get("--keep", []) for i in v.split(",") if i]
    marks = {}
    for v in opts.get("--close-on", []):
        rid, _, value = v.partition("=")
        if value not in ("answer", "done") or marks.get(rid, value) != value:
            die(2, "migrate: --close-on=<lr_id>=answer|done: %s" % v)
        marks[rid] = value
    with Locked():
        reports = load()
        decisions = {s(r.get("id")) for r in reports if s(r.get("kind")) == "decision"}
        bad = [i for i in keep + list(marks) if i not in decisions]
        if bad:
            die(1, "migrate: 無い id か decision でない(何も変えておらぬ): %s" % " ".join(bad))
        closed = marked = 0
        for r in reports:
            rid = s(r.get("id"))
            if rid in marks and r.get("close_on") != marks[rid]:
                set_fields(r, close_on=marks[rid])
                marked += 1
            if not is_open(r) or rid in keep:
                continue
            e = epoch(r.get("created_at"))
            if e is None:
                sys.stderr.write("lord_reports.sh: created_at が読めぬゆえ開きに残す: %s\n" % rid)
            elif e < before:
                close(r, "migration", "", "before=%s" % opts["--before"][-1])
                closed += 1
        if closed or marked:
            save(reports)
        left = sum(1 for r in reports if is_open(r))
    update_dashboard()
    print("migrate: 閉じた %d 件 / close_on を付けた %d 件 / 開きの decision %d 件" % (closed, marked, left))


def main():
    if len(sys.argv) < 2:
        die(2, "使い方: lord_reports.sh append|unread|told|pending|open|sweep|answered|migrate (ファイル冒頭の注記を参照)")
    sub, rest = sys.argv[1], sys.argv[2:]
    fn = {"append": cmd_append, "unread": cmd_unread, "told": cmd_told, "pending": cmd_pending,
          "open": cmd_open, "sweep": cmd_sweep, "answered": cmd_answered, "migrate": cmd_migrate}.get(sub)
    if fn is None:
        die(2, "不明なサブコマンド: %s" % sub)
    fn(rest)


if __name__ == "__main__":
    main()
PYEOF

exec python3 -I -c "$PY" "$@"
