# 本陣の push を陣が行う手順

- 作成: 2026-12-03
- 対象: 本陣(将軍環境リポジトリ `multi-agent-shogun`)の main への push。決めは `docs/factory-design.md` の「決定済み」(殿の決め 2026-12-03・守りを緩める変更)
- 確かめの度合い: 本物の GitHub への push、画面の操作、本陣についての sudo の行は、まだ一度も打っていない(末尾の「未確認」)

## 形

| 項目 | 中身 |
| --- | --- |
| 身元 | GitHub App `shun2580-factory-bot` |
| 押す物 | 本陣の main への fast-forward だけ。force・他のブランチ・他の remote・殿の鍵の道は通さない |
| 呼ぶ人と時 | 家老。cmd を閉じる時、軍師の QC がすべて PASS の後(`instructions/karo.md`) |
| 呼ぶ物 | `bash scripts/self_push.sh --cmd=<cmd の id> --purpose="<日本語の目的 1 行>" [--lord-decision="<殿の決め 1 行>"] --expect-tip=<照らした tip の sha>`(`--dry-run` は同じ引数を付ける。`--expect-tip` は省いてよい。push も知らせもせず、押す一覧・判定・送らない知らせの字を出し、最後の行に `tip: <40 字>` を出す) |
| 検査 | 内部語の関門(leak_gate)を押す範囲に当てる。push の時の pre-push が秘匿値の照合と内部語の関門をもう一度走らせる。本陣に限り、家の路・利用者名・host の名の当たりでは止めず、試験の偽の token 2 件の追加行だけを路と指紋(sha256)の組で通す。語の一覧と、ほかの本物の形の token の検査は効く。他のリポジトリの扱いは変わらない(殿の決め S-60) |
| 改善の trailer | cmd に `improvements:` の欄があれば、押す範囲の commit に各 id の `Improvement: IMP-xxx` の trailer が要る。欠ければ push の前に止める(終了コード 5。下の「改善の trailer の検査」) |
| 改善の記録 | 押す commit の `mandate/improvements/` を `scripts/check_improvements.py` で検査する。書式の外れた記録、trailer の id の記録 file が無い、は push の前に止める(終了コード 5。下の「改善の記録の検査」) |
| 知らせ | push が通るたびに、ntfy で殿へ 1 通。反映した cmd と目的・守りの変更の ⚠・比べの頁の URL(下の「引数と知らせの形」) |
| 旗 | `config/settings.yaml` の `features.git_push_self_allow`(既定 off) |
| 登録簿 | `config/projects.yaml` の本陣の項。`push_via_app: true`・`leak_scan: true`。`factory` は付けない(契約・worktree・割り振りに載らない) |
| GitHub 側 | main のルールセットは force push と削除の禁止だけ。PR は必須にしない |

本陣はファクトリーの製品ではない。他のリポジトリの push・公開の扱いは変わらない。

## 引数と知らせの形

| 引数 | 要否 | 形 |
| --- | --- | --- |
| `--cmd` | 必須 | `cmd_<番号>`(番号の後ろの英小文字・数字・`_` の添え字は可)。1 回の push に複数の cmd の commit が載る時はカンマで並べる(例 `cmd_378,cmd_379`) |
| `--purpose` | 必須 | 日本語の目的 1 行。改行なし・100 字以内 |
| `--lord-decision` | 任意 | 殿の決め 1 行。改行なし・200 字以内。空(空白だけも同じ)の値は添えないのと同じに扱う。知らせに ⚠ が出る範囲を押す時は、その守りの変更を許した殿の決め(`mandate/decisions_journal.md` の日付と要旨)を添える |
| `--expect-tip` | 本番で必須・`--dry-run` で任意 | 軍師の点検に照らした commit の sha(40 字の小文字 16 進)。`--dry-run` の最後の `tip:` の行の値。本番は、手元の main の先頭(script が一度だけ読む)がこれと違えば、何も押さず知らせも送らず、`ERROR:` の 1 行に両方の sha を出して終了コード 1 で止まる。押すのは `main` でなくその sha そのもの(`<sha>:refs/heads/main`)で、一覧・内部語の関門・改善の検めも同じ sha に掛かる。ゆえに照らした後に main へ commit が積まれても、未点検の commit は出ない。`--dry-run` で与えれば同じに照らし、省けば今の tip を出すだけ |

引数の順は問わない。各引数は 1 度まで。必須の欠け・形の違い・未知の引数は、確かめも push もせず、使い方を出して終了コード 2(`--dry-run` でも同じ)。

知らせは 1 通だけで、commit の題の一覧は載せない(端末の出力には残る)。行は次の順。

1. `本陣に反映: <--cmd の値>(<--purpose の値>)`
2. 守りの file の当たりがある時だけ: `⚠ 守りの変更あり: <当たった項の名を・で繋いだ物>`
3. 当たりがある時だけ: `殿の決め: <--lord-decision の値>`(`--lord-decision` が無ければ `殿の決めと紐づかぬ`)
4. `<登録簿の remote の URL から末尾の .git を除いた物>/compare/<押す前の hash>...<押した後の hash>`(hash は 40 桁)

### 照合の一覧(守りの file の一覧)

- 置き場は `config/self_push_guards.tsv`(本陣で追う)。1 行 1 項で `<型><タブ><日本語の名>`。`#` で始まる行と空行は読まない
- 型は、末尾が `/` ならその下の全て、`*`・`?`・`[` を含めば fnmatch の型(`*` は `/` もまたぐ)、それ以外はパスの完全一致。パスは repo の根からの相対
- 照らすのは、押す範囲の各 commit で変わったパスの全て(変えて戻した file も、rename の旧と新も拾う)。`--dry-run` と本番の端末には、当たりが `guard hit: <パス> -> <名>` の行で出る
- 一覧が無い・読めない・有効な項が 0・書式の外れた行がある・`scripts/self_push.sh` と `config/self_push_guards.tsv` のどちらかがどの項にも当たらない時は、確かめで止める(push しない)
- 一覧に項を足す・外すのは守りの判断。外すのは守りを緩めることで、殿の判断を仰ぐ 6 つの 3 に当たる

## 改善の trailer の検査

改善の前後を後から比べられるよう、改善にあたる cmd の commit には、どの改善かを trailer で刻む。押す前に script が確かめ、欠ければ止める(失敗を黙って通さない)。

### cmd の側の欄

- 欄の名は `improvements:`。値は `IMP-<3 桁の数>` の並び(1 つでも並びで書く)。例: `improvements: [IMP-012]`
- 読む場所は、`--cmd` に並べた各 cmd ごとに、`queue/shogun_to_karo.yaml` の `commands:` の中の `id` が合う項、無ければ `queue/archive/cmds/<cmd の id>.yaml`(閉じた cmd の置き場)。cmd を閉じる前に押しても、閉じた後に押しても同じに読める
- 欄を持たない cmd は、今までどおり素通り(改善ではない cmd)

### 判じ

- 押す範囲は、script が押す commit の一覧と同じ(押す前の remote の main の次から、手元の main の先端まで)。その範囲のどれかの commit に、欄の各 id の `Improvement: IMP-xxx` の trailer が 1 つ以上あれば通る。id が 2 つなら 2 つとも要る(片方だけでは止まる)
- trailer は git の解釈(`git log` の `%(trailers:key=Improvement,valueonly)`)で読む。commit の本文の最後の段落が trailer の並びであること。本文の途中の行・題の行・別の id・`IMP-12` のような崩れた値・`IMP-012, IMP-013` のように 1 行に並べた値は数えない。キーの大文字小文字は区別しない。1 行に 1 つの id で、2 つなら行を重ねる
- 欄が `IMP-<3 桁>` の並びでない(文字列・空の並び・桁違い等)・cmd がどちらの file にも無い・file が読めない・同じ id の cmd が 1 つの file に 2 つ以上ある時も止める。黙って通さない
- 押す物が無い(`nothing to push`)時は範囲が空ゆえ検査を走らせず、今までどおり終了コード 0
- 順は、押す commit の一覧を出した後・内部語の関門と知らせの前。止めれば関門も token の発行も知らせも走らない

### 止まった時

終了コード 5。標準エラーに `ERROR:` の行で「どの cmd のどの id の trailer が、どの範囲に無いか」と、直し方の例が出る。

```
ERROR: improvement trailer missing: cmd_NNN lists IMP-012, but no commit in <旧>..<新> has the trailer "Improvement: IMP-012"
ERROR: fix: add a commit to the range with the trailer (history is not rewritten), for example: git commit --allow-empty -m "docs: note the improvement" --trailer "Improvement: IMP-012"
```

- 直し方: trailer を足した commit を作る(上の例のように空の commit でも、改善の commit の次に足してもよい)。履歴は書き換えない(amend・rebase をしない)。作った後に呼び直す
- `--dry-run` も同じ判じを出し、終了コード 5(`check: NG` の積み上げには入らず、その場で止まる。他の拒みは先に出た分が上に残る)
- 欄の書式の誤り・cmd が見つからぬ時は、cmd の側(`improvements:` の欄・id)を直す
- 注意: 範囲は今回押す物だけ。改善の commit を前の push で押し終えた後に、同じ cmd をまた押す時は、その範囲に trailer が要る(上の直し方の空の commit を足す)
- 改善の記録 file(`mandate/improvements/`)の書式の検査は、次の節のとおり、この検査の直後に呼ぶ

## 改善の記録の検査

改善の記録(`mandate/improvements/IMP-<3 桁>.md`。書式は同じ場所の `README.md`)の書式の外れが、そのまま押されるのを止める。上の trailer の検査(6b)が通った後に、続けて走る(6c)。

### 呼び方

- 判じるのは作業木ではなく、押す commit(手元の main の先端)の中身。script は、その commit の tree から `scripts/check_improvements.py` と `mandate/improvements/` の `IMP-*.md` を使い捨ての一時 dir に取り出し、その dir の中で検査 script を走らせる(走る検査 script も、押す commit の版)。一時 dir は走り終えれば消える。作業木に未 commit の直しがあっても、判じには入らない
- 検査 script の約束は、終了 0 で `OK: <N> improvement records`、終了 1 で外れごとに `ERROR: <file>: <訳>` の行(全ての外れを並べる)。`<file>` は `mandate/improvements/IMP-xxx.md`。この出力を作り変えずにそのまま出す
- 記録の dir が無い・`IMP-*.md` が 0 件は、外れではない。通り、`OK: 0 improvement records (...)` の行が出る
- 押す範囲の commit の `Improvement: IMP-xxx` の trailer は、どの cmd の欄に拠るかを問わず、その id の `mandate/improvements/IMP-xxx.md` が押す commit の tree に在ることを要する。無ければ止まる(trailer の検査と合わせて、「欄の id の trailer が在り、その記録が在る」まで確かめる)。`IMP-<3 桁>` の形でない値は、trailer の検査と同じく数えない
- `IMP-` で始まり `.md` で終わる名が、通常の file でない(symbolic link・dir 等)か、字種の外れた名の時も止める
- `--dry-run` も同じ判じ。終了コード 5 で、`check: NG` の積み上げには入らず、その場で止まる
- 押す物が無い(`nothing to push`)時は範囲が空ゆえ走らず、今までどおり終了コード 0

### 止まった時

- 終了コード 5(書式の外れ・記録 file が無い)。標準エラーに `ERROR:` の行が出る。例:

```
ERROR: mandate/improvements/IMP-012.md: missing field: effective_at
ERROR: improvement record missing: the range has the trailer "Improvement: IMP-013", but mandate/improvements/IMP-013.md is not a file of the commit to push
```

- 直し方: 記録を直す(か足す)commit を作って呼び直す。履歴は書き換えない(amend・rebase をしない)。作業木だけの直しは判じに入らないので、commit する
- 終了コード 1(`refused: the improvement record check could not run`)。検査が「判じられなかった」時で、通しはしない。押す commit に `scripts/check_improvements.py` が無い・通常の file でない、検査 script が終了 0・1 以外で終わった(終了 2 の使い方の誤りを含む)、python や PyYAML が使えない、がこれに当たる。標準エラーの 1 行目が訳。検査 script か環境を直して呼び直す
- 検査 script が終了 1 で、`ERROR:` の行を 1 つも出さなかった時は、script が `ERROR: improvement record check: the checker ended with status 1 without an ERROR line` を足して終了コード 5 で止める(訳の分からぬ止まりにしない)

## (a) 殿の帰宅後に要る手(画面 2 つと sudo 1 行)

順は、画面の 2 操作が先、sudo が後(製品を足す時と同じ)。画面の操作は claude.ai の Claude が殿の Chrome で行い、押す前に殿の承認を取る。陣は GitHub の画面に触れず、sudo も打たない。

### a-1. 画面 1: App の導入先に本陣を足す

1. 右上のプロフィール画像 → Settings → Applications → Installed GitHub Apps → `shun2580-factory-bot` の「Configure」
2. 「Repository access」は「Only select repositories」のまま、`multi-agent-shogun` を足して「Save」
3. 見る物: 一覧が、今までの物と `multi-agent-shogun` だけであること。「All repositories」を選ばない

App の権限は変えない(Workflows と Administration は付けないまま)。

### a-2. 画面 2: 本陣の main のルールセット

読み込む物は `docs/factory/ruleset-self-push.json`(手元のファイル。初回の push の前は GitHub 上に無い)。

1. `multi-agent-shogun` の Settings → Rules → Rulesets → 「New ruleset」の開き → 「Import a ruleset」→ JSON を開く → 中身を確かめて「Create」
2. 画面の値を突き合わせる

| 画面の項目 | 期待 |
| --- | --- |
| Ruleset name | `main-protection` |
| Enforcement status | Active |
| Target branches | 既定のブランチ(main) |
| Restrict deletions | 入 |
| Block force pushes | 入 |
| Require a pull request before merging | **切** |
| そのほかのルール(必須チェック等) | 切 |
| Bypass list | Repository admin・Always allow の 1 つだけ。GitHub App は入れない |

- JSON の `actor_id: 5` が Repository admin に当たることは、公式の REST の頁では確かめられていない(`docs/factory/ruleset-main-protection.md`)。画面の字が Repository admin でなければ、直してから保存し、将軍に知らせる
- 画面の経路と項目名は GitHub の版で変わることがある

### a-3. 殿の sudo 1 行

打つ場所は、エージェントの pane の外の端末。打つ前の確かめと出力の読み方は `docs/factory/setup-key-boundary.md`(「製品を足す(`--add-project`)」)。

```bash
cd <本陣の路>
git status --short scripts/factory      # 何も出ないこと
sha256sum scripts/factory/setup-key-boundary.sh scripts/factory/issue-token config/projects.yaml    # 将軍が渡した 3 つと同じこと
sudo bash scripts/factory/setup-key-boundary.sh --add-project multi-agent-shogun
sudo -k
```

`y` の前に script が出す「正本 sha256」(登録簿の写し。発行の script を差し替える時はその分も)が、打つ前に照らした値と同じことを見る。違えば `y` を打たない。
`y` の前に出る一覧で、新しく許すのが `multi-agent-shogun` の `git` の呼びだけであること、許しを外す物が無いことを読む。終わりの合否が `RESULT: PASS` でなければ、(b) に進まず将軍に知らせる。

## (b) その後の確かめ(陣)

1. 旗を入れる。家老が足軽に、`config/settings.yaml` の `features:` の下を `git_push_self_allow: on` にさせる(このファイルは git で追っていない。他の行は変えない)。**a の 3 つが済むまで入れない**
2. 押さずに確かめる

```bash
bash scripts/self_push.sh --dry-run --cmd=<cmd の id> --purpose="<日本語の目的 1 行>"
```

出力の最後は `tip: <40 字>` の 1 行(本番が押す commit の sha)。

期待:

- `check: ok —` の行が、旗・登録簿と git の設定・照合の一覧・fast-forward・内部語の関門について出る
- `commits to push (oldest first): N` と、押す commit の一覧
- 守りの file の当たりがあれば `guard hit: <パス> -> <名>` の行(その時は `--lord-decision` を添える)
- `notice (not sent):` に続けて、送るはずの知らせの字
- `dry-run: a real run would push N commits (nothing was pushed or sent)` の行が出て、終了コードが 0
- `check: NG —` の行が 1 つでもあれば、訳を直してから打ち直す

`--dry-run` はトークンを発行せず、pre-push の秘匿値の照合も走らせない。App の導入と sudoers が効いているかは、a-3 の合否(発行を実際に打つ)で見る。

## (c) 今たまった未 push の commit は、初回の push で陣が押す

殿は押さない。

1. 家老: (b) の `--dry-run` の最後の `tip:` の値を控える(TIP)。TIP に至る一覧(`origin/main..TIP` の 1 本ずつ)が、軍師の点検が PASS した task の commit であることを、軍師の報告(`queue/reports/gunshi_report_*.yaml`)と照らして確かめる。軍師の報告は commit を 7 字で書くので、grep は hash の頭 7 字で打つ(例 `grep -l "${h:0:7}" queue/reports/gunshi_report_*.yaml`)。他の cmd が動いておっても、その cmd の commit が範囲に無ければ押してよい。点検の済んでいない・FAIL の commit が 1 本でもあれば、点検を済ませてから進む(手順は `instructions/karo.md` の Local additions 23)
2. 家老: (b) の `--dry-run` で一覧の数と判定を見る。数は `git rev-list --count origin/main..main` と合うこと
3. 家老: `bash scripts/self_push.sh --cmd=<cmd の id> --purpose="<日本語の目的 1 行>" --expect-tip=<TIP>`(守りの file の当たりがあれば `--lord-decision="<殿の決め>"` も)。照らした後に main が動いておれば(足軽の commit が積まれた時など)本番は何も押さず終了コード 1 で止まるので、(b) の `--dry-run` からやり直し、増えた commit も 1 で照らす
4. 見る物: 終了コード 0、終わりの `self_push: pushed N commits`、殿の端末に届く ntfy の知らせ 1 通(反映の行と比べの頁の URL。当たりがあれば ⚠ と殿の決めの行も)、`git rev-list --count origin/main..main` が 0(押した後に増えた commit があればその数)

知らせは commit の数によらず 1 通で、分けない。押した commit の一覧は端末の出力と比べの頁で見る。

### 止まった時

| 終了コード | 意味 | すること |
| --- | --- | --- |
| 1 | 検査で止めた(旗・登録簿・fast-forward・内部語の関門・照合の一覧・改善の記録の検査が走らなかった時など。手元の main の先頭が `--expect-tip` と違う時も: `ERROR: self_push: local main is <sha> but --expect-tip is <sha>` の 1 行で、何も押さず知らせも送らない) | 出力の訳を直す。内部語の関門の当たり(本陣の例外の外の物。語の一覧、ほかの token の形、許した 2 件と違う路の同じ値など)は、関門を外して押さず、将軍が殿へ上げる |
| 2 | 使い方の誤り(必須の引数の欠け・形の違い・未知や重ねた引数。本番で `--expect-tip` が欠けた時や 40 字の小文字 16 進でない時も) | 引数を直して打ち直す |
| 3 | `git push` が失敗した(知らせは出ていない) | 出力の訳を直す。別の形で押し直さない |
| 4 | push は通ったが、知らせか読み返しが失敗した | **押し直さない。** 知らせの中身(反映した cmd と目的・守りの変更の有無・押した範囲)を手で知らせ、訳を直す |
| 5 | 改善の trailer の検査(欄の id の trailer が押す範囲に無い・欄の形の誤り・cmd が見つからぬ)か、改善の記録の検査(記録の書式の外れ・trailer の id の記録 file が無い)で止めた。何も押さず、知らせも出ていない | `ERROR:` の行の訳を読み、trailer か記録を足し直した commit を作って呼び直す(履歴は書き換えない)。上の「改善の trailer の検査」「改善の記録の検査」 |

- 拒みの条件: 守りの一覧(`config/self_push_guards.tsv`)か `scripts/self_push.sh` が、押す commit(本陣の main の先端)の版と違えば拒む(終了コード 1。出力は `refused: not the same in the working tree as in the commit to push (local main): <パス>`)。直し方: 未 commit の変更を commit するか戻してから呼び直す。一覧の項を外して通すのは守りを緩めることで、殿の判断の 6 つの 3 に当たる

- App に Workflows の権限が無いため、`.github/workflows/` を変える commit を含む push は GitHub が拒む見込み(本陣では試していない)。2026-12-03 12:40 の時点で、未 push の commit に同じ場所を変える物は無い。拒まれたら権限を足さず、将軍が殿へ上げる
- 本陣の remote の `origin` の push 先は殿の鍵の道のまま変えない。script は登録簿の HTTPS の URL を字で渡す

## (d) 戻し方

早い順。1 だけで、陣は本陣へ書けなくなる。

1. 画面: App の導入先から `multi-agent-shogun` を外す(a-1 の画面で外して「Save」)。App の Suspend は他の製品も止める
2. 旗を off: `config/settings.yaml` の `features.git_push_self_allow` を `off` にする。止めの hook も `scripts/self_push.sh` も通さなくなる
3. 発行の許しを外す(殿の sudo): `config/projects.yaml` の本陣の項の `push_via_app: true` を外し、残る製品の id で打つ(今なら `sudo bash scripts/factory/setup-key-boundary.sh --add-project peak-sim`)。一覧に「許しを外す」が `multi-agent-shogun` だけであることを読んで `y`。`leak_scan: true` は残す
4. 決まりの字を戻す: `docs/factory-design.md`・`CLAUDE.md`・`instructions/` の本陣の push の記述と、`scripts/push_notice.sh` の「陣が押す」の行を、戻す決めに合わせて直し、`bash scripts/build_instructions.sh` で写しを作り直す。直すまでの間は `PUSH_NOTICE_SELF_REPOS=` (空)を渡すと、知らせの行が「push 待ち」の形になる

ルールセットは残してよい。殿の手の通常の push は止めない。戻した後の push は、以前どおり殿が手元の端末で行う。

## 未確認

- App の導入先に本陣(fork 元のある公開 repo)を足す画面の操作と、ルールセットの読み込み
- 本陣についての `--add-project` の sudo の行(陣は打たない)
- 本物の GitHub への `scripts/self_push.sh` の push と、ntfy の届き
- 1 通の形の知らせの本物の ntfy の届きと、比べの頁の URL が開くこと(2026-12-04 の改めの後)
- `.github/workflows/` を含む push が拒まれること
