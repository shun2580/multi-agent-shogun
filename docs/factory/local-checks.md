# 手元の照らし(local-scan・pr-size・起票の警告)

製品の CI で落ちる物を、PR を開く前に手元で先に拾うための 3 つの道具の頁。どれも**読んで打つだけ**で、GitHub にも製品の repo にも書かない。製品の CI(`security` の check・`ci` の `contract` job・ルールセット)が**最後の関門のまま**で、手元の緑は CI の緑を約束しない(手元が緑でも CI が赤なら CI に従う)。

決めは将軍の決め(2026-12-17・journal の S-109・`docs/factory-design.md` の「決定済み」)。守りを締める向きだけで、殿の手は増えない。

| 道具 | 先に拾う物 | 呼び | 誰が打つか |
|---|---|---|---|
| `scripts/factory/local-scan` | 製品の CI の `security` の job `code (Semgrep CE)` で落ちる指摘 | `local-scan <project_id> --worktree=<作業木>` | 足軽(必須)・軍師(独立の再実行) |
| `scripts/factory/pr-size` | 契約の検査の 100,000 byte の枠を越える PR の本文と契約 | `pr-size <project_id> --body-file=<本文の file> --contract-issue=<番号>` | 足軽(必須)・軍師(独立の再実行) |
| `file-contract` の WARNING | 契約の yaml の塊が大きく、本文の余りが痩せる契約 | 起票の時に標準エラーへ出る | 将軍(起票する時) |

## 1. local-scan(製品の Semgrep を手元で打つ)

試運転で CI の失敗 4 件のうち 3 件が Semgrep(`rules.go.lang.correctness.permissions.incorrect-default-permission`・権の値が 0o600 を超える dir の作り)だった。同じ scan を、足軽が PR を開く前に 10 秒ほどで打つ。

### 何を・どこで

- 作業木のその製品の `scripts/ci/scan-code.sh` を**そのまま呼ぶ**。image(tag と digest)・規則の commit・規則の dir・旗は製品の `scan-code.sh` が持ち、陣の側には写しも版も持たない(二重の正本を作らない)。ゆえに手元と CI は同じ物を打つ。
- 製品の CI の `security` は PR で `bash scripts/ci/scan-code.sh --base="$BASE_SHA"` を打つ。`local-scan` も同じ形で `--base` を渡す。
- 網に出る所は 2 つだけ: `docker.io` の image(digest 固定)と `https://github.com/semgrep/semgrep-rules`(commit 固定の `git fetch --depth 1`)。Semgrep 本体は `--network none`・metrics off。docker は `run --rm` と `pull` だけ。
- 登録簿(`config/projects.yaml`)で `factory: true` の製品だけ。製品の本体の checkout は拒み、契約の作業木(`worktree.sh` が作る物)を打つ。linked worktree(`.git` が file)は scan の container に載らぬため、HEAD の clone を走査の dir に作って打つ(未 commit の tracked の変えがあれば 3 で止まる: 先に commit する)。

### 走りが作った clone の後始末

linked worktree を打つ時に走りが作る clone(`<走査の dir>/run.XXXXXX/tree`)は、走りの終わりに消す。通った時・指摘のあった時・途中で止まった時・INT・TERM・HUP のどれでも消す。出力の file(`scan.log`・`--out`)・要の行・exit は変わらない。

- 消すのは**その走りが自分で作った `tree` だけ**。渡した作業木そのものを打った時(clone を作らない道)は何も消さない。前の走りの `run.*` にも触れない。
- 消すのは、実の路(`realpath`)が本陣の `.work/local-scan/run.XXXXXX/tree` の時だけ。途中のどこかが symlink なら残す。`LOCAL_SCAN_TMPDIR` で走査の dir を他へ向けた走りの clone は残る。
- `run.XXXXXX` か `tree` に `_keep` が在れば残す。
- 消す前に 1 つずつ確かめる: symlink でない・実の路が上の形・走りが clone の前に自分で作った dir のまま(dev と inode が同じ)・その走りの印(`run.XXXXXX/tree.mark`)が在る・`.git` が dir。1 つでも外れるか、消せなければ、標準エラーに 1 行(`the clone of this run is left in place (<訳>): <路>`)を出して残す。exit は変えない。消しが途中で失敗した時は、一部が消えた形で残り得る。
- clone が失敗するか clone の途中で止まって `tree` が空の時は、空の dir を `rmdir` で片づける。
- 残して中を見る時は `--keep-tree`。
- TERM と HUP は、打っている最中の命令が終わってから効く(exit 143 / 129)。

### base の取り方

1. `--base=<sha>` を指せばそれ。
2. PR があれば(`--pr=<番号>`・または枝の open の PR)、CI と同じ `pull.base.sha`(GET)。**古くても替えない**(CI も同じ値を使うので、新しい main の先頭に替えるとかえってずれる)。head が main に遅れておれば、先に main を取り込んでから打つ。
3. PR が無ければ、手元の ref だけで `merge-base HEAD <default branch>`(網を使わず、製品の origin に触れない)。**peak-sim は手元の main が古いことがあるので、PR も `--base` も無ければ 3 で止まる**(`--base` か `--pr` を与える)。
4. base は `git cat-file -e` で読めること。読めねば 3。GitHub の GET の失敗も別の base に落とさず 3。

### 出力と exit

末尾に走査の最後の 15 行と、固い形の要の行(`project`・`worktree`・`head`・`base`・`base_source`・`scanner_diff`・`findings`・`dirty`・`log`・`RESULT`・`EXIT`)を出す。**証しに貼るのは要の行(`dirty=no` を含む)と EXIT**。未 commit の変えがある木の貼りは証しにならない。

| exit | 意味 | 通ったと数えるか |
|---|---|---|
| 0 | 指摘なし | 数える |
| 1 | 指摘が例外に覆われない(落ちた) | 数えない |
| 2 | 呼び方の誤り(引数・factory の製品でない id) | — |
| 3 | 照らし不能(docker・image・規則の fetch・base・scan-code.sh が無い・GitHub の読みの失敗) | **数えない**。「未照らし」と報告に書く(SKIP = FAIL) |
| 4 | scanner の file が base と違う(`scripts/ci/scan-code.sh`・`scripts/ci/check-code-exceptions.sh`・`.github/code-scan-exceptions.json`・`.github/code-scan-debt.json`・`.semgrepignore`) | **数えない**。走査の結果は出すが、軍師が差を読んで判じる |

exit 4 は、head が scanner を弱める変え(規則・image・旗・例外の足し)でも、走査そのものは緑になりうるのを塞ぐ。exit 4 の時も head の `scan-code.sh` を打つ(結果は軍師の判じの材料で、緑とは数えない)。

### 誰が何をするか

| 場面 | 誰 | 何をする |
|---|---|---|
| 足軽の作りの後(commit の後・枝を送る前・下書きの PR を開く前) | 足軽 | 必ず打ち、要の行と EXIT を task の証しに貼る |
| exit 1 | 足軽 | **コードを直す**。権を下げて黙らせず、規則が咎める形そのものを無くす(試験の dir は `t.TempDir()`・`os.MkdirTemp`・file にする)。直したら再度打ち 0 を貼る |
| 直しが「規則が読む形だけを変える」に当たる疑い | 足軽→軍師 | 直しに数えず軍師へ(観点表 A08) |
| 指摘が残る(偽の指摘・直せぬ呼び) | 足軽は止める・家老へ | **例外の file・負債の file に足さない**(CODEOWNERS の持ち主の承認が要る file。足すのは別の契約) |
| exit 3 | 足軽 | docker・網を直して再実行。「完了」と報告しない。直らねば家老へ |
| exit 4 | 足軽→軍師 | 変わった scanner の file の名と差を貼り、軍師が判じる。足軽は「問題なし」と判じない |
| 軍師の QC | 軍師 | 同じ head で独立に打ち直し、貼りと照らす。違えば FAIL(head の sha も照らす) |
| 家老 | 家老 | 打たず、task に「打って貼れ」を書き、軍師の結果を受ける |
| 手元は緑・CI は赤 | 家老 | 「ずれ」の事故として止め、軍師に scan の版・base・merge commit を比べさせる |

### 止める印(これに 1 つでも当たれば作りを止めて将軍へ上げる)

1. `local-scan` を通すために、`.github/code-scan-exceptions.json`・`.github/code-scan-debt.json` を陣が足す・書き換える
2. `local-scan` の失敗(exit 1)を「軽い」として、CI の条件(`security` の必須・`needs`)を緩める
3. docker の権や `permissions.allow` を足さねば動かない(許しの追加は守りを緩める)
4. Semgrep の image・規則の commit を、陣が決めて製品へ持ち込む(正本は製品の `scripts/ci/scan-code.sh`。上げるなら製品の契約として)
5. 網の出先が上の 2 つ(`docker.io`・`github.com/semgrep/semgrep-rules`)以外へ増える

### image の版を上げる時(手元と CI を揃える)

- **正本は各製品の `scripts/ci/scan-code.sh` の 1 か所**(`SEMGREP_IMAGE`・`RULES_COMMIT`・`RULE_DIRS`・旗)。`local-scan` は作業木のその file を呼ぶので、版を上げる契約が `scan-code.sh` を変えれば、手元は自動で揃う。
- 版の上げは `docs/factory-design.md` の S-91 の縛りのとおり: 旗は Semgrep の内部の旗ゆえ、上げる契約に **e2e のやり直し**(tests/ を読む・植えた素通りが落ちる)を書き、雛形 → 製品の順で。
- 3 製品の版の違いを並べる読み取り(`--versions`)は**後の段で、今は作らない**。

### 試験と e2e

- `tests/factory/local_scan.bats`(偽の `scan-code.sh` で exit の写像・base の取り方・scanner の差の exit 4・GitHub への書きが無いことを見る。本物の Semgrep は使わない)。
- 本物の Semgrep の e2e は **bats に入れない**(bats の skip は SKIP = FAIL に当たる)。bats の外の `scripts/factory/local-scan-e2e`(網と docker が要る。factory-lens の 2 つの head と linked worktree の 3 脚: 落ちた head で exit 1・直した head で exit 0・linked worktree でも exit 1)を、**`local-scan` を変える作りの QC で軍師が打つ**。使い捨ての clone は追われぬ `.work/` の下に作り、製品の repo には何も書かない。

## 2. pr-size(本文と契約の余りを前もって数える)

契約の検査(製品の `ci.yml` の job `contract`・`scripts/ci/contract-of-pr.sh` の出力)は、PR の本文と契約の yaml を 1 つの出力にして、**100,000 byte を越えると PR の CI を落とす**(PR #6 で 1 度当たった)。`pr-size` は同じ入力から同じ出力を作り、余りを数える。

### 数え方と枠の持ち場

- **枠の正本は製品の `contract-of-pr.sh` と `ci.yml`**。`pr-size` はその**前もって数える写し**。枠か数え方を替える時は、`scripts/factory/pr-size` と `tests/factory/pr_size.bats` を同じ commit で合わせる(試験が雛形の `contract-of-pr.sh` を同じ入力で走らせて byte を比べるので、雛形の数え方が変われば試験が先に落ちる)。
- 数える物: `applicable=true` の行と、`contract=<base64 の JSON 1 行>`(JSON は契約の yaml の 1 つの塊と PR の本文と固定の欄)と、`standing=true|false` の行。実の天井は本文と契約の yaml の和で約 73,000 byte。
- `standing` は契約の yaml に `standing_approval` の key が在れば `true`。yaml を strict に読めない時は長い方の `false` で数える。この行をまだ書かない古い雛形の製品では、実より 14〜15 byte 多く数えるだけで、足りなく数える事はない。
- 契約の yaml の strict な読みは、この key の在る無しにだけ使う(id・criteria の検めはしない)。数えるだけで、製品の検査が別の理由で拒む契約は、ここでは「余りあり」と出うる。

### 呼びと exit

```
pr-size <project_id> <PR 番号>                                         # PR の今の本文を GET で読む
pr-size <project_id> --body-file=<file> --contract-issue=<番号>         # 下書きの本文の file と、契約の issue
pr-size --body-file=<file> --contract-file=<file>                      # 網を使わぬ形(契約の issue の本文を file で)
```

| exit | 意味 | 扱い |
|---|---|---|
| 0 | 余り 20,000 byte 以上 | そのまま |
| 5 | 余り 10,000〜19,999(警告) | 送ってよい。報告に書く |
| 1 | 余り 10,000 未満(負も) | **送らず**本文の側を縮める(試験の貼りを契約の絞りの呼びの出力に絞る等) |
| 2 | 呼び方の誤り | — |
| 3 | 読めない(GET の失敗・ctr-N- の枝でない・yaml の塊が 0 か 2 か閉じぬ・file が読めぬ) | **通ったと数えない** |

末尾の行は固定: `pr-size: body=… yaml=… line=… output=… limit=100000 room=… verdict=ok|warn|shrink|unreadable EXIT=n`。**これを証しに貼る**。

### 誰が打つか

足軽は、PR の本文を仕上げた後・枝を送る前に打って貼る。軍師の QC は同じ入力で独立に打ち直す。exit 1 の本文は送らせない。枠(100,000)は替えない(下の 4)。

## 3. file-contract の WARNING(起票の時)

`scripts/factory/file-contract` は、契約の yaml の塊が **13,000 byte を超えると**、標準エラーへ `WARNING:` の 1 行を出す(起票は止まらず、終了コードも変わらない)。本文が `pr-write` の上限(PR の本文は 60,000 byte・契約の本文の書き戻し `edit-issue-body` は 65,536 byte)に届く前でも、yaml が大きいと 100,000 byte の枠に先に当たるため(PR #6 がこの型)。

起票する将軍は、契約を分けるか、選択の節を縮めるかを考え、**分けぬなら訳を家老への添えに 1 行**書く。

## 4. 枠(100,000 byte)は替えない

- 当たったのは、契約の PR 33 本のうち PR #6 の 1 本だけで、「証しを絞る決め」(`docs/factory-design.md` の契約の節)の前だった。決めの後の 7 本は余りが 35,498〜75,902 byte。
- 枠を広げれば、審へ渡す量の守りを緩める(6 つの 3)。広げる道は環境変数の上限 131,072 byte で行き止まり。
- `pr-write` の本文の上限を「本文+契約の yaml」で数える案(案 B)は**採らない**(守りの file に触れる)。`pr-size` で同じ当たりを PR の前に拾える。`pr-size` が漏らした実例が出たら、軍師に点検させて決め直す。
- PHP・JS の製品は、次の契約(その製品で、まだ絞りの呼びを定めておらぬ間の次の契約)の下書きで `verify: test` の evidence の絞りの呼びを、Go の型と同じ 6 つを残す形でその製品の言語で定める(家老の task に書く)。

## 5. 触る時の掟

- 本陣だけの道具。製品の repo・雛形(`templates/factory-product/`)には何も足さず、書かない。
- 新しい script は git の mode を 100755 に(`git update-index --chmod=+x`・`ls-files -s` で確かめる)。新しい file は `.gitignore` の名指しの許し(`git check-ignore -v` が出力なし)。
- `local-scan` の走査の dir(`.work/local-scan/run.*`)と e2e の `run.*` は、script が消さない(script の中で `rm` を打たない)。cmd を閉じる時に家老が片付ける。
