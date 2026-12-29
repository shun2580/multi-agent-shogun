# multi-agent-shogun(shun2580 のフォーク)

[English](README.md) | [日本語](README_ja.md)

複数の AI コーディングエージェントを役割に分けて動かし、人が決めた方針と合否の条件に沿ってソフトウェアを作り続けるための環境です。

このリポジトリは [yohey-w/multi-agent-shogun](https://github.com/yohey-w/multi-agent-shogun) のフォークです。
tmux の上で複数のエージェントを指揮する仕組みを作り、公開してくださった作者の yohey-w さんに感謝します。
ライセンスはフォーク元と同じ [MIT License](LICENSE)(Copyright (c) 2026 yohey-w)で、内容は変えていません。
フォーク元の説明は [docs/upstream/README_ja.md](docs/upstream/README_ja.md)([English](docs/upstream/README.md))に残しています(このフォークで小さく足した所を含みます)。
フォークしてからの変更は [docs/fork-changes.md](docs/fork-changes.md) にまとめています。

## 何を解く環境か

AI にコードを書かせると、次の問題が出ます。

- 1 つの会話に作業を詰め込むと、並行して進められない
- 書いた本人が確かめると、見落としに気づきにくい
- 長い作業の途中経過が、人と話す窓口の会話にたまっていく

この環境は、仕事を役割と別々の会話に分けることで対処します。人の仕事を「決める・受け入れる・仕組みを直す」に寄せ、書く・レビューする・GitHub を操作する仕事は AI と script に任せる、という設計です。

## 役割と体制

Claude Code のセッションを 1 席ずつ tmux の画面に置きます。環境の中の呼び名との対応は次のとおりです。以下の説明では左の言葉を使います。

| この README での言葉 | 環境の中の呼び名 | 仕事 |
| --- | --- | --- |
| 持ち主 | 殿 | 人。何を作るかを決め、受け入れる |
| 指示役 | 将軍 | 持ち主の窓口。要望を依頼の文にまとめる |
| 進行役 | 家老 | 仕事を分けて配り、進み具合を管理する |
| 実装役 | 足軽 | 実装と試験をする |
| 点検役 | 軍師 | 成果の点検と、方針の検討をする |

このほかに、プルリクエスト(PR)のレビューだけを受け持つレビュー役を、別の Linux ユーザーで PR ごとに起こします。

席の数とモデルは `config/settings.yaml` の `cli.agents` で決めます。この実際の設定は git に入れておらず、書き方は見本の [config/settings.yaml.example](config/settings.yaml.example) にあります。今の値は次のとおりです(2026-12-29 時点)。

| 役割 | 席の数 | モデル | effort |
| --- | --- | --- | --- |
| 指示役(`shogun`) | 1 | claude-opus-5-6 | high |
| 進行役(`karo`) | 1 | claude-opus-5-6 | high |
| 実装役(`ashigaru`) | 7 | claude-sonnet-5-6 | high |
| 点検役(`gunshi`) | 1 | claude-opus-5-6 | high |

レビュー役はこの設定の席ではありません。モデルは点検役に揃える設計です。

席どうしの連絡はファイルで行います。宛先の受信箱(`queue/` の YAML)に書き、ファイルの変化を見張る script が、tmux 経由で「未読がある」という短い合図だけを送ります。本文は画面を通りません。

## イシューからマージまでの流れ

この流れに乗せた製品(下の「作った製品」の表で PR の数が在る 4 つ)では、1 本の仕事を 1 つのイシュー(この環境では「契約」と呼びます)にし、機械で合否を判定できる条件まで書きます。

```mermaid
flowchart TD
    A["持ち主の要望"] --> B["指示役がイシューを書く<br/>目的・合否の条件・触ってよい範囲"]
    B --> C["持ち主が approved ラベルを付ける"]
    C --> D["進行役が仕事を配る"]
    D --> E["実装役が実装して PR を開く"]
    E --> F["CI: 試験とセキュリティ検査"]
    F -->|失敗| E
    F -->|成功| G["レビュー役の AI レビューと<br/>CI の合格が本物かの確認"]
    G -->|不合格| E
    G -->|不合格が上限超え・判断できない| H["指示役が受ける"]
    G -->|合格| I{"自動マージの条件を<br/>すべて満たすか"}
    I -->|満たす| J["自動でマージ"]
    I -->|満たさない| K["持ち主が Approve とマージ"]
    J --> L["抜き取りの確認と、マージ後の見張り"]
```

- 不合格の差し戻しは 3 回までです。それを超えると実装役に戻さず、指示役が扱いを決めます
- 自動マージは狭い範囲に限ります。試験と文書だけの変更と、完成品に入らない部品の弱点の直しで、条件をすべて満たすものです。マージがそのまま本番へ出る製品は対象外です

このリポジトリ自体は、上の流れの対象外です。進行役が仕事を配り、点検役の点検に通ったものを `main` へプッシュします([docs/factory/self-push.md](docs/factory/self-push.md))。

## 人が決める事と任せる事

持ち主に判断を求めるのは、次の 6 つに当たる時です。

1. 取り返しがつかないこと(公開、公開済みの履歴の書き換え、GitHub 上のデータの削除)
2. お金とアカウント(有料の契約、新しい外部サービス、アカウントの作成)
3. 守りを緩めること(禁止設定、hook、権限、プッシュを通す条件)
4. 本名や勤め先などが分かる情報を公開に含めるか
5. 何を作るか(合否の条件の承認、製品の方針)
6. 人の手が物理的に要ること(管理者権限の操作、鍵、GitHub の画面での承認など)

これに当たらない事は AI が決め、[mandate/decisions_journal.md](mandate/decisions_journal.md) に記録して報告します。持ち主は後から覆せます。
流れに乗せた製品の PR は、自動マージの範囲を除き、持ち主が承認してマージします。持ち主は、合否の条件・PR の要約・検査の結果を主な材料にして判断します。

## 安全対策

事故を防ぐ層と、GitHub の側で止める層を重ねています。

- **操作の禁止**: ファイルの大量削除、履歴の強制上書き、権限の昇格などを全席の禁止事項にしています([instructions/common/forbidden_actions.md](instructions/common/forbidden_actions.md))
- **手元の止め**: Claude Code の禁止設定と hook で、危ない呼び出しの多くを実行の前に止めます
- **身元の分離**: 流れに乗せた製品のリポジトリの操作には GitHub App を使い、必要な時だけ短命のトークンを発行します。持ち主のトークンは使いません
- **書き手とレビュー役の分離**: 実装役が自分の PR に「合格」を付けられないよう、レビュー役は別の Linux ユーザーと別の GitHub App で動かします
- **`main` の保護**: 流れに乗せた製品はルールセットで PR を必須にし、CI・セキュリティ検査・AI レビュー・CI の合格が本物かの確認を必須チェックにします。指定したファイルの変更には持ち主の承認が要ります([docs/factory/ruleset-main-protection.md](docs/factory/ruleset-main-protection.md))
- **公開前の検査**: プッシュの前に、秘密の値と、公開したくない語を照合して止めます

## フォーク元から変えた点と理由

フォーク元の v5.0.0(2026-05-21)の時点で分かれ、2026-10-08 にフォーク元の新しい版を取り込んで建て直しました。主な変更は次のとおりです。

| 変えた点 | 理由 |
| --- | --- |
| イシューからマージまでの流れを足した | 人の仕事を「決める・受け入れる・仕組みを直す」に絞るため |
| PR のレビューを、別の Linux ユーザーで毎回新しく起こす AI に分けた | 書き手の経緯を持ち込まない、独立したレビューにするため |
| GitHub の操作を GitHub App の身元にし、秘密鍵は専用の Linux ユーザーに持たせた | エージェントに鍵そのものを渡さないため |
| 操作の前に止める hook と、プッシュ前の検査を足した | 直接のマージ、決めていない形のプッシュ、危ない削除、秘密の値の混入といった、うっかりの事故を止めるため |
| 人の判断を上の 6 つに絞り、ほかは AI が決めて記録する形にした | 人に回る確認を減らすため |
| 取り込みの時に、自作の見張りや検査の一部を外し、仕事を配る操作と完了の操作をそれぞれ 1 つの命令にした | フォーク元の新しい版を土台に建て直す、と決めたため |
| 依存の毎日の検査と、条件を満たした弱点の直しの自動マージを足した(設定で切れる) | 弱点の知らせと直しを、人が毎回見に行かなくても回すため |
| 作業の写し、Docker の残り、会話の記録、仮想ディスクを片づける道具を足した(多くは設定で有効にする) | 容量の片づけに人の手がかからないようにするため |

点検役と「実装役 → 点検役 → 進行役」の報告の流れ、各社の AI コーディングツールへの対応は、フォーク元にもあるものです。

## 作った製品

この環境で作った、または変更を流している公開リポジトリです(2026-12-29 時点)。「PR」は、上の流れで GitHub App が出してマージされた数です。

| 製品 | 内容 | 作り方と状態 |
| --- | --- | --- |
| [peak-sim](https://github.com/shun2580/peak-sim) | Laravel のアプリで、データが増えた時に先に限界になる所を見積もる道具 | 初めは流れができる前に作り、途中から流れに乗せた(PR 34)。完成と区切った |
| [time-slot-reservation-api](https://github.com/shun2580/time-slot-reservation-api) | 定員制の時間枠を予約する API(Go / MySQL / Keycloak) | 初めの commit の後、流れで実装(PR 32)。仕様と設計は持ち主が AI の案を検討して決めた(影響の小さい既定値と実装時の解釈の多くは AI が決めた)。完成と区切った |
| [factory-lens](https://github.com/shun2580/factory-lens) | 流れの記録を読み、次にどの工程を直すかを報告する CLI(Go) | 流れで作った(PR 11)。完成と区切った |
| [advisory-runbook](https://github.com/shun2580/advisory-runbook) | 脆弱性の公式の知らせから、確かめ方の手順書をイシューにする道具 | 流れではなく、役どうしの指示で作った |
| [portforio-v2](https://github.com/shun2580/portforio-v2) | 持ち主のポートフォリオサイト(Next.js) | この環境より前からあり、持ち主が直接直した所もある。2026-12-08 から一部の変更を流れに乗せた(PR 15) |

「完成と区切った」製品は、例外の期限が近い時か、毎日の検査が失敗した時だけ、新しい仕事を起こします。

## 限界と未確認の事

- 手元の hook と禁止設定は、うっかりを止める事故防止の層です。セキュリティの境界ではありません
- 上の安全対策は、この環境での設定です。clone しただけでは、一部の hook は設定で有効にするまで働かず、プッシュ前の検査は別に入れる必要があります
- 起動 script の既定では、各エージェントは Claude Code の権限確認を省いて動きます(`--dangerously-skip-permissions`)。大事なデータや認証情報のある環境では使わないでください
- このリポジトリの CI([.github/workflows/test.yml](.github/workflows/test.yml))は、GitHub の上で走った記録がありません(2026-12-29 に公開の API で確認)。試験は手元で打っています
- このリポジトリの `main` は PR を必須にしていません。止めているのは強制プッシュと削除です
- この仕組みで品質や速さがどれだけ良くなるかは、測っていません
- 持ち主がすべてのコードを細かく読む前提ではないため、レビューの見落としは、試験・検査・抜き取りで拾える分しか分かりません
- 主に使っているのは Windows の WSL2 と Claude Code です。フォーク元が対応している macOS やほかの AI コーディングツールは、このフォークの今の版では確かめていません
- まっさらな機械に、この README の手順だけで入れ直す確認はしていません

## 動かし方

### 必要なもの

- Linux か Windows の WSL2(Ubuntu)
- git、bash 4 以上、Python 3、tmux
- [Claude Code](https://claude.com/claude-code) と、それを使えるアカウント

`first_setup.sh` は、足りない道具(tmux、Node.js、inotify-tools、Claude Code など)の導入を試み、Python の仮想環境を作ります。途中で `sudo` を使います。
リポジトリの外も変えます(`~/.bashrc` に PATH と呼び出しの関数、`~/.tmux.conf` にマウスの設定、`~/.claude/skills/` にスキル、Claude Code に Memory MCP の登録、WSL では Windows 側の `.wslconfig`)。Node.js や Claude Code が無い時などは、nvm や Claude Code の公式の導入 script を取得して実行します。実行の前に中身を確かめてください。

### 手順

```bash
git clone https://github.com/shun2580/multi-agent-shogun.git
cd multi-agent-shogun
./first_setup.sh                          # 初回だけ
claude --dangerously-skip-permissions     # 初回だけ。ログインと確認の承認
./shutsujin_departure.sh                  # 全席を起動する
tmux attach-session -t shogun             # 指示役の画面に入る
```

- 席ごとのモデルは `config/settings.yaml` で変えます。書き方は [config/settings.yaml.example](config/settings.yaml.example) にあります
- `./shutsujin_departure.sh` は、同じ名前の tmux セッション(`shogun` と `multiagent`)があれば終わらせてから作り直します
- ほかの席の画面は `tmux attach-session -t multiagent` で見られます
- 起動の選択肢は `./shutsujin_departure.sh -h` で表示します

製品をこの流れに載せるには、GitHub App、ルールセット、レビュー役の Linux ユーザーの用意が別に要ります。次の文書を見てください。

- [製品を足す手順](docs/factory/add-product.md)
- [鍵の境界の作り方](docs/factory/setup-key-boundary.md)
- [レビュー役の用意](docs/factory/setup-reviewer.md)

## AI の使い方と、詳しい資料

このフォークの設計と実装には AI(Claude Code と claude.ai の Claude)を使いました。
持ち主が決めたのは、何を作るか、守りをどこまで緩めるか、お金と公開の扱いなど、上の 6 つに当たる事です。それ以外の細かい判断の多くは AI が行い、記録に残しています。

- [設計書](docs/factory-design.md): 決めた事とその理由
- [判断の記録](mandate/decisions_journal.md)
- [フォーク後の変更](docs/fork-changes.md)
