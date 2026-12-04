# 審(レビューの席)の据え付けと切り替えの手順

PR のレビューを、陣と別の Linux の利用者「審」で走らせる形へ切り替える手順。名・路・欄の正本は [reviewer-interface.md](reviewer-interface.md)(順はその 7-1)。書き手の App の鍵の境界([setup-key-boundary.md](setup-key-boundary.md))が据わっていることが前提。

- **陣(エージェント)は、この手順の `sudo` の行を一つも打たない。** 画面の手も打たない。
- 端末の行は、**エージェントの pane の外にある別の端末**で打つ。終わりに `sudo -k`。
- 手順の中の出力に、鍵の中身・token の中身・内部語の一覧の中身は出ない形にしてある。

## 順の一覧

| 順 | 手番 | 誰 | 殿の判断を仰ぐ 6 つ | 合格の印 |
|---|---|---|---|---|
| 1 | L1 審の App の新しい秘密鍵を作り、落とす | 画面の Claude(殿の承認) | 6 | 画面に新しい鍵が増え、`.pem` が 1 つ落ちる |
| 2 | L2 据え付け(1 行) | 殿 | 3(`NOPASSWD` の 2 行)・6 | 最後の行が `RESULT: PASS` |
| 3 | L3 審の Claude Code にログイン | 殿 | 6 | ログインの成功の表示 |
| 4a | S6 否の試し | 陣 | ―(陣の手) | 拒まれるべき呼びが全て拒まれる |
| 4b | 試しの 1 本(本物の PR を審がレビュー) | 陣 | ―(陣の手) | 審の App 名義のコメントと `ai-review` の status が 1 つずつ |
| 5 | L4 試しの鍵を消す。**必ず L5 の前** | 画面の Claude(殿の承認) | 6 | 画面の鍵が L1 の 1 本だけ。`--check` が `RESULT: PASS` |
| 6 | L5 ルールセットの `ai-review` の出し手を審の App(6052903)へ | 画面の Claude(殿の承認) | 3・6 | 陣の読みで `ai-review` が 6052903 |
| 7 | S7 契約の PR で 1 度通す | 陣 | ―(陣の手。契約の承認は今までどおり 5) | 審の可で `mergeable_state` が `clean` |
| 8 | L6 今の App の statuses を外す | 殿と画面の Claude | 6(締める向きゆえ 3 に当たらぬ・推し) | `--check`(鍵の境界)が `RESULT: PASS`・画面が No access |

前の手の合格の印が出るまで、次へ進まない。出ない時は止めて陣に知らせる。

## 始める前(陣の読み)

- 審の部品(`scripts/factory/` の `review-gh`・`review-mcp`・`review-run`・`review-prompt.md`・`review-settings.json`・`review-mcp.json`・`request-review`・`setup-reviewer.sh`)と、鍵の境界の合否の直し(審の起こしの 1 行を許す版)が commit 済みで、各段の試験が SKIP 0 で通っている。
- `git status --short scripts/factory scripts/githooks/common` が空。
- ルールセットの読み(今の値を控える。`ai-review` は 6022594、`ci` と `security` は 15368 のはず):

  ```bash
  scripts/factory/gh-factory peak-sim api repos/shun2580/peak-sim/rulesets/28554400 \
    --jq '.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks'
  ```

- 殿の手元の前提: 内部語の一覧が置き場に在る(据え付けの script が写す。中身は表示されない)。WSL の Windows 連携は切ったまま([interop-off.md](interop-off.md))。入れ直すと、この境界は名ばかりになる。

## 1. L1: 審の App の新しい秘密鍵(画面の Claude)

- 手: GitHub の App `shun2580-factory-reviewer` の設定の「Private keys」で、新しい鍵を作る(本人確認が出れば殿)。`.pem` が 1 つ落ちる。**試しの鍵はまだ消さない**(消すのは L4)。
- 合格の印: 画面の鍵の一覧に新しい鍵が増える。画面に出る指紋を控える(L4 でどちらを残すかの目印。指紋は秘密ではない)。落ちた file の名と置き場を殿が控える。
- 陣は落ちた鍵に触れない・置き場へ置かない(置くのは L2 の script)。
- **L1 の後は、間を置かず L2 を打つ。** L2 が写して消すまで、落ちた `.pem` は陣の利用者から読める所にある。

## 2. L2: 据え付けの 1 行(殿)

打つ前の確かめ:

```bash
cd ~/projects/multi-agent-shogun

# 1) 何も出ないこと
git status --short scripts/factory scripts/githooks/common

# 2) 将軍が渡す値と全て同じこと(値はこの本には書かない)
sha256sum scripts/factory/setup-reviewer.sh scripts/factory/setup-key-boundary.sh \
  scripts/factory/issue-token scripts/factory/review-gh scripts/factory/review-mcp \
  scripts/factory/review-run scripts/factory/review-prompt.md \
  scripts/factory/review-settings.json scripts/factory/review-mcp.json \
  scripts/githooks/common/leak_gate.py config/projects.yaml
```

どれか 1 つでも違えば打たない。

据え付け(`<…>` は L1 で落ちた file の路。Windows の側に落ちた時は `/mnt/c/…` の形):

```bash
sudo bash scripts/factory/setup-reviewer.sh '<落ちた .pem の路>'
```

一覧が出る。**読んでから** `y` を打つ。見る所:

- 0 番: 登録簿の写し(`/etc/shogun-factory/projects.yaml`)が正本 `config/projects.yaml` と違う時は差分が出る。初回の見込みは、`peak-sim` の `app_login` の 1 行が増えるだけ。覚えの無い行があれば `y` を打たない。
- 3 番と 4 番: 置く file の正本の sha256(上で照らした値と同じこと)と、据え付け済みとの差分。設定の `MODEL=claude-opus-5-5`・`EFFORT=high`・`APP_ID=6052903`・`INSTALLATION_ID=188882411`。
- 7 番: sudoers の 2 行。陣の利用者 → `factory-review` の `review-run`(引数なし)と、`factory-review` → `ghapp-review` の `review-gh`(引数なし)だけ。

script がすること(順のとおり):

| 番号 | すること |
|---|---|
| 0 | 写しと正本が違う時だけ、`setup-key-boundary.sh --add-project peak-sim` を中から呼んで写しを置き直す。**その中の一覧が出て、もう 1 度 `y` を聞く。** 呼ぶのは、`y` の前に写し取った root 持ちの写しの木(路は `/run/shogun-reviewer-setup.…/boundary`)。ここで出る `RESULT:` の行は鍵の境界の合否で、**据え付けの合否は一番最後の行** |
| 1 | 利用者 `factory-review`(審)と `ghapp-review`(審の App の鍵持ち)。login できぬ shell・home は 0700・パスワードは錠 |
| 2 | 鍵を `/home/ghapp-review/keys/review.pem`(0600)へ写し、一致を確かめてから元の 1 file を陣の利用者の権で消す |
| 3 | 審の道具・手順・設定の 7 file を root 持ちで `/usr/local/lib/shogun-factory/` へ |
| 4 | `/etc/shogun-factory/review-gh.conf`・`review-run.conf` |
| 5 | 内部語の一覧の写し `/etc/shogun-factory/review-leak-words.txt`(0640 root:ghapp-review) |
| 6 | 審の home の置き場と、審の Claude Code(`@anthropic-ai/claude-code@2.1.336`)を審の身元で npm から入れる(取り元は `https://registry.npmjs.org/`)。陣の利用者の `claude` は使わない |
| 7 | `/etc/sudoers.d/shogun-factory-review`(0440)。下書きは `visudo -c -f` を通ってから置く。置いた後の全体の `visudo -c` が通らなければ戻す |
| 8 | 合否(下の「`--check` の見る物」と同じ) |

- **合格の印: 一番最後の行が `RESULT: PASS`。** `RESULT: FAIL(…)` なら上の `FAIL` の行を陣に知らせる。
- 途中で止まったら、理由を直して同じ行を打ち直す。元の `.pem` が消えた後の打ち直しは、据え付け済みの鍵を使う(一覧にその旨が出る)。sudoers は最後に置くので、途中で止まれば審への道は開かない。
- **元の `.pem` が `/mnt` の下(Windows のドライブ)に在った時も、script は陣の利用者の権で `rm` する。** 残せば、陣の利用者(=書き手)が審の App の鍵を読めて、境界が最初から無いため。NTFS の消去は確実でないので、**ごみ箱・ダウンロードの履歴・同期の写しは Windows の側で殿が消す**。写しが残った疑いがあれば、GitHub で鍵を作り直して L2 を打ち直し、古い鍵を消す。陣の利用者の権で消せぬ置き場の `.pem` は、何も変えずに止まる。
- 続けて L3 を打つ(`sudo -k` はその後)。

陣の読み(打った後):

- `ls /home/factory-review /home/ghapp-review` が拒まれる(Permission denied)。
- `ls -l /usr/local/lib/shogun-factory/ /etc/shogun-factory/` で持ち主 root と mode が [reviewer-interface.md](reviewer-interface.md) の 1-2 の表のとおり。root 持ちの写しと正本の sha256 が同じ。

## 3. L3: 審の Claude Code にログイン(殿)

```bash
cd / && sudo -u factory-review -H env DISABLE_AUTOUPDATER=1 /home/factory-review/.local/bin/claude
# 中で /login → 済んだら /exit
sudo -k
```

- **`env DISABLE_AUTOUPDATER=1` を落とさない。** 起こしている間に審の `claude` が自分で版を上げると、旗の効きを確かめた版(2.1.336)でない物が動く。`sudo` は端末の環境を既定で消すので、`sudo` の後ろの `env` で渡す。
- **`cd /` を落とさない。** 陣が書ける dir(本陣の作業木や `/tmp`)で起こすと、そこの設定や hook を審の身元の `claude` が読む。`/` は root しか書けない。
- WSL の Windows 連携を切っているので、ブラウザは表示された URL を写して開く形になる見込み。使うのは今の購読のアカウント(新しい契約はしない)。別の Linux の利用者の購読のログインで `claude -p` が動くかは**未確認**で、4 で確かめる。
- 合格の印: ログインの成功の表示。`/exit` で抜け、`sudo -k` を打った。
- 陣の読み: 審の home は陣から読めないので、ここでは無い。動くかは 4b で見る。

## 4. S6: 否の試しと、試しの 1 本(陣)

### 4a. 否の試し

[reviewer-interface.md](reviewer-interface.md) の 7-2 の「拒まれること」を、陣の利用者で打ち直す。陣の deny は `sudo` の手打ちを止めるので、打ち方は S6 の task が決める。

- 拒まれること: 陣の利用者から `ghapp-review` の `review-gh`・引数つきの `review-run`・`factory-review` の `/usr/bin/id`・`ls /home/factory-review`・`ls /home/ghapp-review`。
- `ps` の出力に token が出ない。
- 合格の印: 全て拒まれる。1 つでも通れば、止めて「戻し方」の 2 へ。

### 4b. 試しの 1 本

- 前: 本物の PR(作者が書き手の App か Dependabot・open)と、その契約の issue を選ぶ。ルールセットの `ai-review` の出し手はまだ 6022594。
- 手: `scripts/factory/request-review peak-sim <PR> <契約の issue> 1`(家老が `run_in_background` で呼ぶ)。審の語りは `logs/review/` の `.txt` を `tail -f` で見られる。
- 後の読み:

  ```bash
  scripts/factory/gh-factory peak-sim api --paginate "repos/shun2580/peak-sim/commits/<head の sha>/statuses" \
    --jq '.[] | select(.context=="ai-review") | [.created_at, .state, .creator.login, .description] | @tsv'
  scripts/factory/gh-factory peak-sim api --paginate "repos/shun2580/peak-sim/issues/<PR>/comments" \
    --jq '.[] | [.created_at, .user.login, .html_url] | @tsv'
  ```

- 合格の印: 結果(`queue/reports/review_peak-sim_pr<PR>.yaml`)の `outcome` が `posted`。`ai-review` の status とコメントの書き手が `shun2580-factory-reviewer[bot]`。コメントに内部語が無い。この status は出し手がまだ今の App なので、必須には効かない。
- ここで確かめる未確認の点([reviewer-interface.md](reviewer-interface.md) の 8): 別の利用者の購読のログインで `claude -p` が動く・道具が MCP の 5 つだけ・審の App の token で観点表と契約の issue が読める。どれかが駄目なら、**L4 へ進まず**陣が止めて上げる。

## 5. L4: 試しの鍵を消す(画面の Claude)。必ず L5 の前

- 前の陣の読み: 4b が合格。試しの鍵の指紋(試しの時の報告の値)を画面の Claude に渡す。
- 手: App `shun2580-factory-reviewer` の「Private keys」で、**試しの鍵だけ**を消す。残すのは L1 で作った鍵。指紋が合わない・どちらか分からない時は消さずに止める。
- 後の確かめ(殿): 残った鍵が据え付けた物であることを、発行で確かめる。

  ```bash
  cd ~/projects/multi-agent-shogun
  sudo bash scripts/factory/setup-reviewer.sh --check
  sudo -k
  ```

- 合格の印: 画面の鍵が 1 本。`--check` の最後の行が `RESULT: PASS`。`FAIL  読みだけの発行が通らぬ` が出たら、消した鍵が違う疑い。L1・L2 をやり直す。
- **L5 の前に必ず済ませる理由**: 試しの鍵の写しが残っていれば、出し手を替えた後、その鍵の持ち主が審の App として `ai-review` を書けるため。

## 6. L5: `ai-review` の出し手を審の App へ(画面の Claude)

- 前の陣の手: L4 が合格。家老は、S7 が済むまで新しい契約を配らない(出し手を替えた後、必須を満たせるのは審だけになる)。開いている PR の一覧を読み、控える。
- 手: peak-sim の Settings → Rules → Rulesets → `main-protection` の必須の status `ai-review` の出し手を `shun2580-factory-reviewer` にして保存する。他の項目は変えない。
- 後の陣の読み: 「始める前」の読みを打ち直す。`ai-review` が 6052903、`ci` と `security` が 15368 のまま。
- 合格の印: 上の読みのとおり。
- 後の陣の手: `mandate/decisions_journal.md` に L5 が済んだと記す(`instructions/karo.md` の「L5 の後の形」はこの記録から効く)。`scripts/factory/ai-review` の `WRITE_PATH_RETIRED` を真にする commit。

## 7. S7: 契約の PR で 1 度通す(陣)

- 手: 契約の PR 1 本を、今までの流れで作り、`request-review` で審にかける。
- 後の陣の読み:

  ```bash
  scripts/factory/gh-factory peak-sim api repos/shun2580/peak-sim/pulls/<PR> \
    --jq '{state, merged, mergeable_state, head: .head.sha}'
  ```

- 合格の印: `ai-review` の status の書き手が `shun2580-factory-reviewer[bot]` で `success`、`mergeable_state` が `clean`(`ci` と `security` も success)。
- 通らなければ、「戻し方」の 1。

## 8. L6: 今の App の statuses を外す(殿と画面の Claude)

S7 が通った後(先に外すと、戻しの時に今の App で `ai-review` を書けない)。**端末が先、画面が後。** 画面を先に外すと、書き手の `gh` の発行が、持たぬ権を頼んで止まる。

1. 陣: `scripts/factory/issue-token` の `gh` の profile から `statuses` を外す commit を作り、将軍が差分と新しい sha256 を渡す。
2. 殿(端末): 発行の script の写しを打ち直す。在らぬ路を渡すと、据え付け済みの鍵をそのまま使う。

   ```bash
   cd ~/projects/multi-agent-shogun
   git status --short scripts/factory      # 何も出ないこと
   sha256sum scripts/factory/setup-key-boundary.sh scripts/factory/issue-token config/projects.yaml   # 将軍が渡す値と同じこと
   sudo bash scripts/factory/setup-key-boundary.sh '/nonexistent/app.pem'
   sudo -k
   ```

   `y` の前の発行の script の差分が `statuses` の 2 箇所(頭の説明の 1 行の直しと、`gh` の権の `"statuses": "write",` の 1 行の削り)だけであることを読む。
3. 画面の Claude: App `shun2580-factory-bot` の権限の「Commit statuses」を No access にして保存する(承認を求められれば殿)。
4. 殿(端末): `sudo bash scripts/factory/setup-key-boundary.sh --check` → `sudo -k`。

- 合格の印: 4 の最後の行が `RESULT: PASS`。画面の表示が No access。
- 後の陣の読み: `scripts/factory/gh-factory peak-sim api repos/shun2580/peak-sim/pulls --jq length` が通る(書き手の `gh` の発行が生きている)。
- 後の陣の読み(status の読みが残ること): 次が通り、S7 の `ai-review` の行が出る。

  ```bash
  scripts/factory/gh-factory peak-sim api --paginate "repos/shun2580/peak-sim/commits/<S7 の head の sha>/statuses" \
    --jq '.[] | select(.context=="ai-review") | [.created_at, .state, .creator.login, .description] | @tsv'
  ```

  公式の頁は、この読みは公開の repo だけを求める時は権限が無くても使えると書く([List commit statuses for a reference](https://docs.github.com/en/rest/commits/statuses?apiVersion=2022-11-28#list-commit-statuses-for-a-reference))。App の token での実の通りは、この読みで確かめる。通らなければ陣に知らせる(repo を非公開にする時も、この読みを見直す)。

## `--check` の見る物

```bash
sudo bash scripts/factory/setup-reviewer.sh --check
sudo -k
```

何も変えない。全て `PASS` なら最後の行が `RESULT: PASS`。

- 利用者 2 つ(nologin・パスワードの錠・home 0700・群が陣の利用者や `ghapp` と重ならぬ)
- 鍵(`600 ghapp-review:ghapp-review`・`openssl pkey -noout` で読める・陣の利用者と審は読めぬ)と、審の home の中の置き場
- root 持ちの 7 file と設定 2 つ(持ち主と mode・正本と同じ・道すがらに陣の利用者が書ける所が無い)、登録簿の写しが正本と同じ
- 内部語の一覧の写し(`640 root:ghapp-review`・元と同じ・鍵持ちが規則として読める)
- sudoers(`440 root:root`・定めの字・`visudo -c`)、拒まれるべき呼びが拒まれること、開いておるべき 2 つの道が通ること(形の誤りの頼みに `bad_request`。GitHub にも `claude` にも届かない)
- 読みだけの token(`pull_requests: read`)の発行。表示せず捨てて失効させる。GitHub の repo には何も書かない
- 審の `claude` の `--version` が固定の版 2.1.336 と一致する(違えば今の版と固定の版を出して `FAIL`)。ログインは見ない

## 正本を直した後の打ち直し

審の道具・手順・設定、`config/projects.yaml`、`config/settings.yaml` の軍師のモデルと effort、内部語の一覧のどれかを直すと、`--check` はその行が `FAIL` になる。L2 の「打つ前の確かめ」をしてから、在らぬ路を渡して打ち直す(鍵はそのまま)。

```bash
sudo bash scripts/factory/setup-reviewer.sh '/nonexistent/review.pem'
sudo -k
```

審の Claude Code が自分で版を上げていた時も `--check` が `FAIL` になる。打ち直すと 2.1.336 に戻る。

## 戻し方(早く切る順)

1. **ルールセットの `ai-review` の出し手を 6022594 へ戻す**(画面・殿の承認)。陣は journal に記し、家老の手順を軍師と `ai-review` の形へ戻し、`WRITE_PATH_RETIRED` を戻す。
   - これがそのまま効くのは **L6 の前だけ**。L6 の後は、先に L6 の逆を打つ: 画面で「Commit statuses」を Read and write に戻す(画面が先)→ `issue-token` の差分を戻す commit → L6 の 2 の行を打ち直す。
2. **審を外す**(殿):

   ```bash
   cd ~/projects/multi-agent-shogun
   sudo bash scripts/factory/setup-reviewer.sh --uninstall
   sudo -k
   ```

   一覧を読んで `y`。**sudoers を先に消す**(陣から審を起こせなくなる)→ root 持ちの写し・設定・内部語の一覧の写し → 利用者 2 つと home(審の鍵・審のログインも消える)。最後の行が `RESULT: UNINSTALLED`。書き手の境界(`ghapp`・`issue-token`・登録簿の写し・`/etc/sudoers.d/shogun-factory`)は残る。審の起こしが走っている最中は利用者を消せずに止まる(sudoers は先に消えている)。終わってから同じ行を打ち直す。
3. **GitHub**(画面・殿の承認): 審の App の導入を Suspend。やめるなら App の削除(取り返しがつかぬ手)。

鍵の漏れが疑わしい時は、順に関わらず 3 の Suspend を先に打つ。

## この境界で塞げぬ物

- PR の中身が審の LLM を言い含めること。道具は MCP の 5 つだけなので、言い含められても「その PR に判定を書く」より外へは出ない。
- 殿の sudo の権そのもの。Windows の側から root で入る道。WSL の Windows 連携を入れ直すこと。
- **陣が書いた script を、殿が読まずに root で打つこと。** root で走る script と root 持ちの写しの中身は陣が書く。L2 と打ち直しの前の `git status`・sha256・差分の読みが、その関門。
- L1 で落ちた鍵は、L2 が消すまで陣の利用者から読める。L4 まで、試しの鍵は GitHub の側で生きている。
