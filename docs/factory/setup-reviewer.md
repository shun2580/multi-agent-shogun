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
| 8 | L6 今の App の statuses を外す | 殿と画面の Claude | 6(締める向きゆえ 3 に当たらぬ・推し) | 打ち直しの合否が `RESULT: PASS`・画面が No access・陣の読み(8 の 3 と 5)が期待のとおり |

前の手の合格の印が出るまで、次へ進まない。出ない時は止めて陣に知らせる。

CI の照らし(`ci-attest`)を足す打ち直しと必須は、この表の後の手で、下の「9」に書く。

## 始める前(陣の読み)

- 審の部品(`scripts/factory/` の `review-gh`・`review-mcp`・`review-run`・`review-prompt.md`・`review-settings.json`・`review-mcp.json`・`request-review`・`setup-reviewer.sh`)と、鍵の境界の合否の直し(審の起こしの 1 行を許す版)が commit 済みで、各段の試験が SKIP 0 で通っている。
- `git status --short scripts/factory scripts/githooks/common` が空。
- ルールセットの読み(今の値を控える。`ai-review` は 6022594、`ci` と `security` は 15368 のはず):

  ```bash
  scripts/factory/gh-factory peak-sim api repos/shun2580/peak-sim/rulesets/28554400 \
    --jq '.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks'
  ```

- 殿の手元の前提: 内部語の一覧が置き場に在る(据え付けの script が写す。中身は表示されない)。WSL の Windows 連携は切ったまま([interop-off.md](interop-off.md))。入れ直すと、この境界は名ばかりになる。

## 打つ行を作る時の予告(据え付け済みとの比べ)

殿へ渡す `sudo` の行(L2・9a・「正本を直した後の打ち直し」・鍵の境界の `--add-project` を含む)を作る時は、**出る差分・呼ばれる script・`y` の問いの数を、正本の commit の差から推さず、据え付け済みの物との比べで全部予告する。** 正本の差だけを見ると、据え付け済みの側が先に動いていた分(登録簿の写しの 1 行・別の commit で直した file)を数え落とす。実際に、差が 2 つと予告した行が 4 つ出て、鍵の境界の script が中から呼ばれて 2 度目の `y` を問われたことがある。

1. 行を作る時に、読みだけの道具(`sudo` 不要)を打つ。

   ```bash
   cd ~/projects/multi-agent-shogun && scripts/factory/preview-install
   ```

   出るのは、差が出る file(正本の路 → 据え付け先の路)・呼ばれる script・`y` の問いの数、そして終わりの 1 行の要約(`diffs: N  files: …  scripts: …  y-prompts: N`)。`flow:` の行が `first setup-key-boundary.sh …` の時は、鍵の境界の写し直しの行を先に渡す([setup-key-boundary.md](setup-key-boundary.md) の「打つ行を作る時の予告」)。差の中身も見たい時は `--diff` を付ける。**出力を、渡す行の file にそのまま貼る。**

   鍵の境界の `--add-project <id>`(製品を足す行)を渡す時は、引数なしではなく `scripts/factory/preview-install --add-project <id>` を打つ。足す行と、その後の `--check` の 2 本の予告が出る。読み方([setup-key-boundary.md](setup-key-boundary.md) の「打つ行を作る時の予告」)のうち、終了コード 2 の `STOP:` は陣が登録簿などを直す物で、殿の判じには掛けない。
2. **予告はその出力だけに拠る。** 正本の commit の差・前の行の写し・記憶から足し引きしない。「差が出るのは A と B だけ」と数え上げる文は、出力の file の並びと同じ時だけ書く。
3. 止める印は「**予告に無い差が出た・予告より多い `y` の問いが出たら、`y` を打たず止めて陣に知らせる**」の形で書く。印に従えば止まる所を、殿が打たされることがないようにする。
4. `STOP:` の行が出たら(権限などで読めぬ file があれば)、その旨を打つ行にそのまま書き、殿の判じを仰ぐ。権限で読めぬ file は `STOP:` の行と `unreadable: N  -> cannot foretell` が出て終了コード 3 で止まる(同じと見なさぬ)ので、予告は出ぬ。鍵や値の file(内部語の一覧)は中身を読まず、出力の `not compared:` の行に名だけが出る(差の有無は予告できぬ。`y` の数には響かぬ)。予告できぬ file を「同じ」と書かない。
5. 予告を作ってから殿が打つまでの間に、本陣の main が動いた(`git log -1 --format=%h` が予告の時と違う)・据え付け先が動いた時は、**打つ前に道具を打ち直し**、出力を貼り替える。

### 殿の手を 1 行にまとめる(`install-guided`)

上の 1〜5 を殿が数行ずつ打って目で比べる代わりに、`scripts/factory/install-guided` が行う。包むだけで、据え付けの script・sudoers・登録簿は変えず、`sudo` で打つ行も今の紙の行(据え付けの 1 行・`--check` の 2 本・`sudo -k`)だけ。新しい `sudo` の許しは要らぬ。

**陣の側(`sudo` なし)**: 行を作る時に、期待の file を作る。`<期待の file>` は追われぬ所(例 `.work/cmdNNN/expect.txt`)に置く。

```bash
cd ~/projects/multi-agent-shogun
scripts/factory/install-guided prepare <期待の file> [--add-project <id>]
```

- 据え付けの file の作業木が清くないと作らぬ(`install-guided` 自身も、この見る対象に入る)。書くのは、今の HEAD・据え付ける 5 つの正本の sha256(`setup-key-boundary.sh`・`setup-reviewer.sh`・`issue-token`・`git-credential-shogun-factory`・`config/projects.yaml`)・その時の `install-guided` 自身の sha256(`tool_sha256:` の行)・`preview-install` の `flow:` の行と終わりの 1 行と差が出る file・打つ `sudo` の行。
- 作らぬ時(終了コード 4): `preview-install` が `STOP:` を出した・`note:` の行が出た(打つ順を手で決める)・`flow:` が `first …`(写し直しの行を先に打つ形。この道具の形に入らぬ)・差が無い。差が無い時だけ、`--even-if-same` で作れる(`run --dry-run` の試しのため。`run` は差が無い期待では `sudo` を打たず止まる)。
- 打つ `sudo` の行は 2 形だけ: `--add-project <id>` を付けた時は `sudo bash scripts/factory/setup-key-boundary.sh --add-project <id>`、付けぬ時は `sudo bash scripts/factory/setup-reviewer.sh '/nonexistent/review.pem'`。期待の file の `line:` の字は読む時に同じ形から作り直した字と比べ、違えば止まる(`run` は file の字を実行せぬ)。
- 殿へ渡す紙は、`prepare` が最後に出す「打つ 1 行」と、止まった時の見方だけ。手本は `queue/reports/cmd430_lord_one_line_sample.md`。

**殿の側(1 行)**: エージェントの pane の外の端末で。1 行の頭で、系の `sha256sum` が `install-guided` 自身の字を、紙に書かれた値と照らす。合えば `install-guided` を起こし、違えば `sha256sum` が止まり `install-guided` は起きぬ。`install-guided` は陣が書き換えうる code で、`sudo` を打つ道具ゆえ、その字の照らしを、書き換えうる道具の外の `sha256sum` に任せる(今の紙で殿が `sha256sum` を打って目で比べていたのと同じ強さ)。

```bash
cd ~/projects/multi-agent-shogun && printf '%s\n' '<sha256>  scripts/factory/install-guided' | sha256sum -c --quiet - && scripts/factory/install-guided run <期待の file>
```

`<sha256>` と `<期待の file>` は `prepare` が実の値で出す(陣はそのまま紙に写す)。`run` も期待の file の `tool_sha256:` と `install-guided` の今の字を比べるが、これは補いで、本命は 1 行の頭の `sha256sum`。

順に比べ、**1 つでも外れれば `sudo` を打たずに止まる**(終了コード 1。期待の file が無い・壊れていれば 3)。

| 順 | 比べる物 | 外れの例 |
| --- | --- | --- |
| 1 | 据え付けの file(`scripts/factory`・`config/projects.yaml`)の作業木が清いこと。HEAD が期待と同じこと | 未保存の変更・別の commit |
| 2 | 5 つの正本の sha256 が期待と同じこと | 中身が変わった |
| 3 | `preview-install` を打ち直し、終了コード 0・`STOP:` と `note:` の行が無い・`flow:` の行・終わりの 1 行・差が出る file が期待と同じこと | `y` の数が増えた・差の file が違う |

揃えば、期待の file に書かれた行を打つ。**`y` の問いには殿が自分で答える**(script は `y` を打たず、`sudo` に何も流さぬ)。打つ前に「`y` は N 回のはず。N を超えて問われたら `n` を打て」を出す。打った後に `setup-key-boundary.sh --check` と `setup-reviewer.sh --check` を打ち、最後に必ず `sudo -k` を打つ(途中で止まっても打つ)。合否は、据え付けの行と `--check` の 2 本のそれぞれで、終了コードが 0・`RESULT: FAIL` が無い・`RESULT: PASS` が決まった数、を全て満たす時だけ通る。`--check` の 2 本はどちらも 1 つだけ。据え付けの行も 1 つだけだが、`flow:` の行が `setup-reviewer.sh asks 1 y; setup-key-boundary.sh --add-project <id> asks 1 more y` の形(審の script が中で鍵の境界の script を呼び、その合否も出る)の時は 2 つで、1 つ目が「鍵の境界の script を呼ぶ」と「鍵の境界の script から戻った」の行の間、2 つ目が戻った後の最後の `RESULT:` の行であること。数か順が違えば止まる。

終わりに「済みました」か「止まりました」と訳を平易な日本語で数行出し、同じ字と生の出力を結果の file に残す。既定の路は `.work/install-guided/last-run.txt`(追われぬ所。`--result <file>` で替えられる)。止まった時は、画面の字と結果の file を陣へ渡す。

- `sha256sum` が `FAILED` を出した(`scripts/factory/install-guided: FAILED`)=`install-guided` の字が紙の値と違う。`install-guided` は起きておらず、`sudo` は 0 回。**打たずに陣へ知らせる**(陣が `install-guided` の変更を確かめ、紙を作り直す)。
- `--dry-run` を付けると、上の 1〜3 だけを比べ、`sudo` を 1 度も打たず、打つはずの行を出して終わる(前半だけの試し)。
- 止まった時の見方: 「作業木に予告の時に無かった変更」「版が動いた」「sha256 が違う」「終わりの 1 行が違う」は、どれも**打たずに陣へ知らせる**。陣が予告を作り直す。`y` の問いが予告の回数を超えた時、一覧に予告に無い差があった時は、`n` を打つ。
- 試験は `tests/factory/install_guided.bats`(偽の `sudo`・偽の `preview-install`・偽の据え付けの script。合えば行が打たれる・外れれば打たれず止まる・`y` を代わりに打たぬ)。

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

一覧が出る。**読んでから** `y` を打つ。見込みは上の「打つ行を作る時の予告」の `preview-install` の出力に拠る(その出力に無い差・多い `y` の問いが出たら止める)。見る所:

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
- 後の陣の手: `mandate/decisions_journal.md` に L5 が済んだと記す(`instructions/karo.md` の「L5 の後の形」はこの記録から効く)。`scripts/factory/ai-review` の書きの道を閉じる commit(済み。L6 の後に書きの道そのものを消した)。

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

S7 が通った後(先に外すと、戻しの時に今の App で `ai-review` を書けない)。**端末が先、画面が後。** 画面を先に外すと、書き手の `gh` の発行が、持たぬ権を頼んで止まる。**殿が端末に座るのは 1 度**で、画面の手は端末の後ならいつでもよい(間で殿を待たせない)。

### 前の条件(全て揃うまで入らない)

- S7 が合格(7 の合格の印)。
- `scripts/factory/ai-review` の書きの道が閉じている(`--dry-run` 無しの呼びは、何も読まず何も書かずに止まる。書きの道そのものは L6 の後に消した)。書きの道が開いたまま L6 の後に呼ばれると、コメントを書いた後に status の書きが 403 で落ち、**コメントだけが残る**。
- `mandate/decisions_journal.md` に L4 と L5 が済んだと記されている。
- `git status --short scripts/factory config/projects.yaml` が何も出さない(script が commit 済み)。`config/projects.yaml` は git が追わない file なので、直してあってもここには出ない。中身は 1 の sha256 と、2 の一覧の「5.」で照らす。

### 手番

1. 陣: `scripts/factory/issue-token` の `gh` の profile から `statuses` を外す commit を作る。将軍が差分と、次の 3 つの sha256 を渡す(値はこの本には書かない。渡した後に 3 つのどれかが変われば取り直す)。

   ```bash
   for f in scripts/factory/setup-key-boundary.sh scripts/factory/issue-token; do git show HEAD:$f | sha256sum; done
   sha256sum config/projects.yaml      # git が追わない file なので、作業木の物を取る
   ```

2. 殿(端末): 次の 2 つを同じ座りで続けて打つ。**1 行ずつ打つ**(まとめて貼ると、次の行が `y` の問いの答えに読まれて中止になる)。
   1. L4 の後の確かめ(5)がまだの時だけ:

      ```bash
      cd ~/projects/multi-agent-shogun
      sudo bash scripts/factory/setup-reviewer.sh --check
      ```

      最後の行が `RESULT: PASS` でなければ、打ち直しへ進まず、`sudo -k` を打って陣に知らせる。
   2. 発行の script の写しの打ち直し。在らぬ路を渡すと、据え付け済みの鍵をそのまま使う。

      ```bash
      cd ~/projects/multi-agent-shogun
      git status --short scripts/factory config/projects.yaml      # 何も出ないこと
      sha256sum scripts/factory/setup-key-boundary.sh scripts/factory/issue-token config/projects.yaml   # 将軍が渡す値と同じこと
      sudo bash scripts/factory/setup-key-boundary.sh '/nonexistent/app.pem'
      sudo -k
      ```

      `y` の前に一覧を読む。違えば `y` を打たない。
      - 「3.」の発行の script の差分が `statuses` の 2 箇所(頭の説明の 1 行の直しと、`gh` の権の `"statuses": "write",` の 1 行の削り)だけ。
      - 「5.」の登録簿の写しが `(据え付け済みと同じ)`。

      **印: `y` の後の「合否の確かめ」の終わりの行が `RESULT: PASS`。** この行の後に「次の手: App ID と installation ID を入れる…」の案内が数行続くが、**その行は打たない**(ID は入っている。案内は打ち直しでも毎回出る。`<…>` のまま打つと ID が壊れる)。この時点では画面の権はまだ残っているので、権を頼まぬ形の発行もそのまま通る。
3. 陣の読み(2 の後。画面の前でよい)。`--check` は据え付けの写しと正本の中身を照らさないので、この読みで示す。

   ```bash
   cmp scripts/factory/issue-token /usr/local/lib/shogun-factory/issue-token && echo SAME
   grep -c '"statuses"' /usr/local/lib/shogun-factory/issue-token
   ```

   印: `SAME` と `0`。
4. 画面の Claude(殿の承認): App `shun2580-factory-bot` の権限の「Commit statuses」を No access にして保存する。続けて、インストールの頁(Settings → Applications → Installed GitHub Apps → `shun2580-factory-bot`)の権の一覧を読む。
   印: App の設定の表示が No access で、インストールの頁の一覧に Commit statuses が無い(陣はインストールの側の権を読めないので、この読みが印になる)。
5. 陣の後の読み(読みだけ)。画面の後の root の `setup-key-boundary.sh --check` はこの読みで代え、次に殿が端末に座る時に打つ(最後の行が `RESULT: PASS`)。

   | # | 示す事 | 打つ物 | 期待 |
   |---|---|---|---|
   | a | 書き手の App が statuses を持たない(App の設定の側) | `scripts/factory/gh-factory peak-sim api apps/shun2580-factory-bot --jq '{id,slug,permissions}'` | `permissions` に `statuses` が無い |
   | b | 書き手の発行の写しが statuses を頼まない | 3 の 2 行を打ち直す | `SAME` と `0` |
   | c | 書き手の `gh` の発行が生きている(写しは App に無い権を頼んでいない) | `scripts/factory/gh-factory peak-sim api repos/shun2580/peak-sim/pulls --jq length` | 数が返る |
   | d | status の読みが残る | 下の d の行 | S7 の `ai-review` の行が出て、書き手が審の App |
   | e | `ai-review` の書きの道が無い(L6 の時の読みは済み・記録は `mandate/decisions_journal.md`) | 下の e の行 | `rc=1` で `this tool writes nothing` の字(`--dry-run` 無しの `ai-review` が書かずに止まる) |
   | f | 必須の `ai-review` を満たせるのは審だけ | 「始める前」のルールセットの読み | `ai-review` が 6052903(L5 の後の値)、`ci` と `security` が 15368 |

   ```bash
   # d
   scripts/factory/gh-factory peak-sim api --paginate "repos/shun2580/peak-sim/commits/<S7 の head の sha>/statuses" \
     --jq '.[] | select(.context=="ai-review") | [.created_at, .state, .creator.login, .description] | @tsv'
   # e(--dry-run を付けぬ呼びは何も読まずに止まる。在らぬ製品の名を渡すので、どちらに転んでも GitHub へは何も行かない)
   scripts/factory/ai-review no-such-project 1 pass /nonexistent; echo rc=$?
   ```

   d について: 公式の頁は、この読みは公開の repo だけを求める時は権限が無くても使えると書く([List commit statuses for a reference](https://docs.github.com/en/rest/commits/statuses?apiVersion=2022-11-28#list-commit-statuses-for-a-reference))。App の token での実の通りは、この読みで確かめる。403 なら token なしの読みに替える(陣の決め。repo を非公開にする時も、この読みを見直す)。

   書きを試して拒まれるのを見る形(書き手の token で status を POST する)は使わない。上の読みで、App の権・写しの頼み・必須の出し手の 3 段が示せる。

- 合格の印: 2 の `RESULT: PASS`、3 の `SAME` と `0`、4 の画面の 2 つの読み、5 の a〜f が全て期待のとおり。
- 後の陣の手: `mandate/decisions_journal.md` に L6 が済んだと記す。

## 9. CI の照らし(`ci-attest`)を足す打ち直しと必須

約束は [reviewer-interface.md](reviewer-interface.md) の 9。切り替え(1〜8)の後に足す。利用者・sudoers の 2 行・審の App の権は変わらない。順は下の表のとおりで、前の手の合格の印が出るまで次へ進まない。

| 順 | 手番 | 誰 | 殿の判断を仰ぐ 6 つ | 合格の印 |
|---|---|---|---|---|
| 9a | 審の写しと設定の打ち直し(1 行) | 殿 | 6 | 最後の行が `RESULT: PASS` |
| 9b | 照らしの読みと、`ci-attest` の success を 1 つ書く | 陣 | ―(陣の手) | 下の読み |
| 9c | ルールセットの必須に `ci-attest` を足す | 画面の Claude(殿の承認) | 6(締める向き) | 陣の読みで必須が 4 つと出し手が期待のとおり |

### 9a. 打ち直し

- 前の陣の手: 照らしを持つ `review-gh`・`review-run`・`scripts/factory/request-attest` と、欄を書く `setup-reviewer.sh` が**揃って** main に commit 済みで、試験が SKIP 0 で通っている。欄を書く script と欄を読む写しは同じ打ち直しで入れる(どちらも、知らぬ欄・欠けた欄で止まる)。
- 打つのは「正本を直した後の打ち直し」の行。打つ前の確かめは L2 と同じ。
- 一覧で見る所:
  - 3 番: 差分が出るのは正本を直した file(少なくとも `review-gh` と `review-run`)。見込みは `preview-install` の出力に拠り、そこに無い差分があれば `y` を打たない。`request-attest` は陣の側の包みで、root 持ちの置き場へは写らない。
  - 4 番: `review-gh.conf` に `APP_BOT_LOGIN=shun2580-factory-reviewer[bot]`・`ATTEST_POSTS_PER_HEAD=4`・`ATTEST_POSTS_PER_DAY=100` の 3 行、`review-run.conf` に `ATTEST_RUNS_PER_DAY=200` の 1 行が増える。
  - 4 番: `review-gh.conf` の `POSTS_PER_HEAD=2` の行が `POSTS_PER_CONTRACT=4` に替わる(契約 1 件への書きの数。前の鍵が残る conf を新しい `review-gh` は読まず止まる=conf と `review-gh` は同じ打ち直しで入れる)。
  - 7 番: sudoers の 2 行は据え付け済みと同じ。
- 合格の印: 最後の行が `RESULT: PASS`。照らしの形の誤りの頼みに `review-run` が `attest_result` の `bad_request` を返す `PASS` の行が出る(古い `review-run` が残っていれば `FAIL`)。済んだら `sudo -k`。

### 9b. 照らしの読みと success の 1 つ(陣)

- 書かない読み: 閉じた PR に `scripts/factory/request-attest peak-sim <PR> --check`。結果(`queue/reports/attest_peak-sim_pr<PR>_check.yaml`)の `conditions` に `unread` が無い(審の App の token の読みが通る印。閉じた PR ゆえ全部は `ok` にならない)。
- 開いている main への PR に `scripts/factory/request-attest peak-sim <PR>`。`outcome` が `attested`。
- 後の読み:

  ```bash
  scripts/factory/gh-factory peak-sim api --paginate "repos/shun2580/peak-sim/commits/<head の sha>/statuses" \
    --jq '.[] | select(.context=="ci-attest") | [.created_at, .state, .creator.login, .description] | @tsv'
  ```

- 合格の印: 書き手が `shun2580-factory-reviewer[bot]` の `success` の行がある。必須に選べるのは過去 7 日以内に成功した物なので([github-setup.md](github-setup.md) の 4-4)、9c は間を置かずに打つ。
- どれかが通らなければ、**9c へ進まず**陣が止めて上げる。

### 9c. 必須に足す(画面の Claude)

- 手: peak-sim の Settings → Rules → Rulesets → `main-protection` → Require status checks to pass → Add checks で `ci-attest` を足し、出し手を `shun2580-factory-reviewer` にして保存する。他の項目は変えない(`ci`・`security`・`ai-review` は残す)。
- **出し手に `shun2580-factory-reviewer` を選べない時は、足さずに止める。** 出し手を縛らずに足すと、repo に書く権を持つ者なら誰でも満たせる。
- 後の陣の読み: 「始める前」の読みを打ち直す。
- 合格の印: `ci` と `security` が 15368、`ai-review` と `ci-attest` が 6052903。
- 効き: 開いている PR は、照らしが通るまで全部止まる。殿が開いた PR に `ai-review` が付かないのは今までどおり。
- 後の陣の手: `mandate/decisions_journal.md` に 9c が済んだと記す。

### 足した後

- 照らしは `request-review` の終わりに呼ばれる。走りのやり直し・追加の push の後は、家老が `scripts/factory/request-attest peak-sim <PR>` を呼び直す。
- `forged` が真の知らせは急ぎの異変として上げる。
- 書き手の App に Workflows の権を付けるのは、`ci-attest` が必須に入った後に限る。必須でなくなれば、その判じの合格は失効する。
- 照らしで塞がらぬ物は [reviewer-interface.md](reviewer-interface.md) の 9-10。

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
- sudoers(`440 root:root`・定めの字・`visudo -c`)、拒まれるべき呼びが拒まれること、開いておるべき 2 つの道が通ること(形の誤りの頼みに `bad_request`。GitHub にも `claude` にも届かない)。陣の利用者から `review-run` への道は、審の形と照らしの形の 2 つの誤りの頼みで確かめる(照らしの形は `attest_result` の `bad_request`。回数にも `review-gh` にも届かない)
- 読みだけの token(`pull_requests: read`)の発行。表示せず捨てて失効させる。GitHub の repo には何も書かない
- 審の `claude` の `--version` が固定の版 2.1.336 と一致する(違えば今の版と固定の版を出して `FAIL`)。ログインは見ない

## 正本を直した後の打ち直し

審の道具・手順・設定、`config/projects.yaml`、`config/settings.yaml` の軍師のモデルと effort、内部語の一覧のどれかを直すと、`--check` はその行が `FAIL` になる。L2 の「打つ前の確かめ」をしてから、在らぬ路を渡して打ち直す(鍵はそのまま)。行を渡す前に、上の「打つ行を作る時の予告」のとおり `scripts/factory/preview-install` の出力を貼って、出る差分・呼ばれる script・`y` の問いの数を予告する(登録簿の写しに差があれば、鍵の境界の script が呼ばれて `y` の問いが増える)。

```bash
sudo bash scripts/factory/setup-reviewer.sh '/nonexistent/review.pem'
sudo -k
```

審の Claude Code が自分で版を上げていた時も `--check` が `FAIL` になる。打ち直すと 2.1.336 に戻る。

## 戻し方(早く切る順)

1. **ルールセットの `ai-review` の出し手を 6022594 へ戻す**(画面・殿の承認)。陣は journal に記し、軍師と `ai-review` の形へ戻す: 書きの道と軍師のレビューの手順を消した commit(`refactor: retire the ai-review write path after the writer lost statuses`)と、`WRITE_PATH_RETIRED` を真にした commit(`feat: retire the old ai-review write path after the switch`)を、後の方から順に revert する(家老の手順は `instructions/karo.md` の Local additions 24)。
   - これがそのまま効くのは **L6 の前だけ**。L6 の後は、先に L6 の逆を打つ(守りを緩める向きゆえ、殿の判断を仰ぐ): 画面で「Commit statuses」を Read and write に戻す(画面が先)→ インストールの頁で新しい権を受け入れる(「Review request」の承認。App の権を増やす時はインストールの持ち主の受け入れが要る見込み。GitHub の文書の読みで、実の画面では**未確認**)→ `issue-token` の差分を戻す commit → 8 の 2 の打ち直し。
2. **審を外す**(殿):

   ```bash
   cd ~/projects/multi-agent-shogun
   sudo bash scripts/factory/setup-reviewer.sh --uninstall
   sudo -k
   ```

   一覧を読んで `y`。**sudoers を先に消す**(陣から審を起こせなくなる)→ root 持ちの写し・設定・内部語の一覧の写し → 利用者 2 つと home(審の鍵・審のログインも消える)。最後の行が `RESULT: UNINSTALLED`。書き手の境界(`ghapp`・`issue-token`・登録簿の写し・`/etc/sudoers.d/shogun-factory`)は残る。審の起こしが走っている最中は利用者を消せずに止まる(sudoers は先に消えている)。終わってから同じ行を打ち直す。
3. **GitHub**(画面・殿の承認): 審の App の導入を Suspend。やめるなら App の削除(取り返しがつかぬ手)。

鍵の漏れが疑わしい時は、順に関わらず 3 の Suspend を先に打つ。

照らし(`ci-attest`)が壊れた時は、全部の PR が止まる側に倒れる。照らしを戻すなら、先に必須の `ci-attest` を外し(画面。守りを緩める向きゆえ、殿の判断を仰ぐ)、その後に照らしの commit を欄を書く script ごと revert して、打ち直す。上の 2 で審を外す時も、必須の `ci-attest` と `ai-review` は満たせなくなる。

## この境界で塞げぬ物

- PR の中身が審の LLM を言い含めること。道具は MCP の 5 つだけなので、言い含められても「その PR に判定を書く」より外へは出ない。
- 殿の sudo の権そのもの。Windows の側から root で入る道。WSL の Windows 連携を入れ直すこと。
- **陣が書いた script を、殿が読まずに root で打つこと。** root で走る script と root 持ちの写しの中身は陣が書く。L2 と打ち直しの前の `git status`・sha256・差分の読みが、その関門。
- L1 で落ちた鍵は、L2 が消すまで陣の利用者から読める。L4 まで、試しの鍵は GitHub の側で生きている。
