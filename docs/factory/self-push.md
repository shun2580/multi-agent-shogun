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
| 呼ぶ物 | `bash scripts/self_push.sh`(`--dry-run` は push も知らせもせず、押す一覧と判定を出す) |
| 検査 | 内部語の関門(leak_gate)を押す範囲に当てる。push の時の pre-push が秘匿値の照合と内部語の関門をもう一度走らせる。本陣に限り、家の路・利用者名・host の名の当たりでは止めず、試験の偽の token 2 件の追加行だけを路と指紋(sha256)の組で通す。語の一覧と、ほかの本物の形の token の検査は効く。他のリポジトリの扱いは変わらない(殿の決め S-60) |
| 知らせ | push が通るたびに、押した commit の一覧(hash と題)を ntfy で殿へ |
| 旗 | `config/settings.yaml` の `features.git_push_self_allow`(既定 off) |
| 登録簿 | `config/projects.yaml` の本陣の項。`push_via_app: true`・`leak_scan: true`。`factory` は付けない(契約・worktree・割り振りに載らない) |
| GitHub 側 | main のルールセットは force push と削除の禁止だけ。PR は必須にしない |

本陣はファクトリーの製品ではない。他のリポジトリの push・公開の扱いは変わらない。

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
bash scripts/self_push.sh --dry-run
```

期待:

- `check: ok —` の行が、旗・登録簿と git の設定・fast-forward・内部語の関門について出る
- `commits to push (oldest first): N` と、押す commit の一覧
- 終わりが `dry-run: a real run would push N commits (nothing was pushed or sent)`
- `check: NG —` の行が 1 つでもあれば、訳を直してから打ち直す

`--dry-run` はトークンを発行せず、pre-push の秘匿値の照合も走らせない。App の導入と sudoers が効いているかは、a-3 の合否(発行を実際に打つ)で見る。

## (c) 今たまった未 push の commit は、初回の push で陣が押す

殿は押さない。

1. 家老: 手元の main の未 push の commit が、軍師の点検を通った区切りであることを確かめる。点検の済んでいない commit があれば、点検を済ませてから進む
2. 家老: (b) の `--dry-run` で一覧の数と判定を見る。数は `git rev-list --count origin/main..main` と合うこと
3. 家老: `bash scripts/self_push.sh`
4. 見る物: 終了コード 0、終わりの `self_push: pushed N commits`、殿の端末に届く ntfy の一覧、`git rev-list --count origin/main..main` が 0(押した後に増えた commit があればその数)

一覧が長い時は、ntfy を番号付きの複数の知らせに分ける(上限を超えた分は件数と、手元で一覧を出す範囲だけを載せる。切り方は `scripts/self_push.sh` の頭の記述)。

### 止まった時

| 終了コード | 意味 | すること |
| --- | --- | --- |
| 1 | 検査で止めた(旗・登録簿・fast-forward・内部語の関門など) | 出力の訳を直す。内部語の関門の当たり(本陣の例外の外の物。語の一覧、ほかの token の形、許した 2 件と違う路の同じ値など)は、関門を外して押さず、将軍が殿へ上げる |
| 2 | 使い方の誤り | 打ち直す |
| 3 | `git push` が失敗した(知らせは出ていない) | 出力の訳を直す。別の形で押し直さない |
| 4 | push は通ったが、知らせか読み返しが失敗した | **押し直さない。** 一覧を手で知らせ、訳を直す |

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
- `.github/workflows/` を含む push が拒まれること
