# 契約・PR のラベルの案

- 作成: 2026-12-02(足軽5・subtask_333a)。**案**。peak-sim の GitHub には何も作っていない
- 根: `docs/factory-design.md` の「契約(issue)の書式」の「ラベル」・「ダークとライト」・「処理の流れ」。設計書に無い物は「案(設計書に無し)」と書いた

## 殿が決めること(先頭)

1. **dark / light を付ける先**: 設計書は「ダーク/ライト」を PR の分類(自動マージか殿の受け入れか)として書き、契約の `class_hint` は見込みとしてフォームの値に持つ。この案は **dark・light は PR に付ける**(分類の結果)。契約の issue には付けぬ。issue にも付けたければ、PR 側と名が重なる点(GitHub の label は repo で共通)を踏まえて決める
2. **状態ラベルの数**: 設計書は「contract・dark・light・escalated など」と書く。この案は 5 つに絞った(下の表)。「実装中・レビュー中・完了」を表す label は、GitHub 自身の issue/PR の状態(open/closed・draft・merged)で足りるとして**足さぬ**。足したければ殿が決める
3. **名と色**: 名は英小文字(`approved`・`contract`・`dark`・`light`・`escalated`)。色は案で、殿の好みで変えてよい
4. **`approved` の守り**: GitHub の label は write・triage の権限を持つ者なら誰でも付け外せる(この文は GitHub の公式の記述を確かめておらぬ。権限の細目は未確認)。GitHub App(Issues の write を持つ)も付けられる。よって「殿だけ」は GitHub の権限では強制できず、設計書のとおり**割り振りのスクリプトが、付けたのが殿のアカウントかを GitHub の記録(issue のイベントの記録)で確かめる**ことで守る。実装は `scripts/factory/assign-contract`(登録簿の `approver` と、issue のイベントの `approved` の最後の付け外しを照らす。`contract` ラベルも要る)

## ラベルの一覧

| 名 | 色(16進・先頭の # なし) | 説明(100 字以内) | 付ける者 | 付ける時 | 外す時 | 付く先 |
| --- | --- | --- | --- | --- | --- | --- |
| `contract` | `0e8a16` | 将軍ファクトリーの契約(判定基準つきの仕事) | フォーム(フォームの `labels` で自動)。フォーム以外から起票した時は将軍 | 契約を起票した時 | 外さぬ | issue |
| `approved` | `1d76db` | 殿が判定基準を承認した。殿のアカウントで付けた物だけが有効 | **殿だけ**(有効なのは殿の付けた物のみ) | 殿が契約の判定基準を承認した時 | 契約の不備を将軍が直した時(`stop_when` の不備の型)に、将軍が外し、殿の再承認を待つ | issue |
| `dark` | `5319e7` | ダーク: テスト・文書だけの変更など。CI と ai-review が通れば自動マージ | 分類の仕組み(将軍・家老のスクリプト) | AI レビューが可となり、分類の規則でダークと判定した時 | 分類が変わった時(例: 範囲外のパスに触れた)に外して `light` に替える | PR |
| `dark-sample` | `d4c5f9` | ダークでマージした PR のうち、抜き取りで画面の Claude が読む 1 件 | `scripts/factory/dark-merge`(段階 8) | 抜き取りが決まった時(1 件目はそのマージの時。以後は 10 件の組が揃った時で、前の PR に付くことがある) | 外さぬ(抜いた記録。返事と結果の主は台帳 `mandate/dark_ledger.yaml`) | PR(マージ済み) |
| `light` | `fbca04` | ライト: 殿が受け入れを判断する変更(CODEOWNERS のパス・manual の基準・判断できず・Dependabot) | 分類の仕組み。AI レビューが「判断できず」の時、差し戻しが上限を超えた時もここへ | ライトと判定した時。または上限・判断できずでライト扱いにする時 | 殿が受け入れた(マージされた)後は残してよい。分類が変わった時は `dark` に替える | PR |
| `escalated` | `d93f0b` | 技術的な詰まり、または差し戻しの上限超えで止めた。将軍が推しで裁き、殿の6つに当たる時だけ殿へ上げる | 将軍(技術的な詰まりを原因で分けた後) | `stop_when` で止まった契約のうち、契約の不備でなく技術的な詰まりと分けた時。差し戻しが上限(3 回)を超えた時 | 裁きが済んだ後(殿が判断した時は殿が付け外し、将軍が裁いた時は将軍が記録して外す) | issue(または PR) |

注: 設計書の「stop_when で止まった契約」の分け方は、契約の不備なら契約を直して `approved` を外し殿の再承認、技術的な詰まりなら `escalated` を付ける。どちらの label も付く先は契約の issue。差し戻し上限超えの PR は、PR に `light` と `escalated` を併せて付ける案(設計書は「ライト扱いで殿へ」と書く)。併せるか `light` のみかは殿が決める。

## 作る手順

公式の記述(Managing labels・REST の Create a label)から:

- UI: repo の Issues(または Pull requests)→ **Labels** → **New label** → Label name と Description を入れ → **Create label**。write の権限があれば作れる
- REST(後で `gh-factory` から行う時の値): `POST /repos/{owner}/{repo}/labels`。`name` 必須、`color` は先頭の `#` なしの 16 進(公式は一方で必須でないとも読めるが、本文は name と color を必須と書くので付ける)、`description` は 100 字以内。App の権限は Issues の write(設計書の表のとおり)
- 名の長さの上限は公式に記述無し(未確認)。上の名はどれも短い
- **フォームより先に作る**: フォームの `labels` に書いた名が repo に無いと、その label は issue に付かない(公式)。`contract` を先に作る
- 作成は今回の範囲外。殿が決めた後、将軍が peak-sim で行う(App の導入後)

## 出典

読んだ日: 2026-12-02。いずれも docs.github.com。

- https://docs.github.com/en/issues/using-labels-and-milestones-to-track-work/managing-labels = UI の手順・「Anyone with write access to a repository can create a label」
- https://docs.github.com/en/rest/issues/labels = 作成の REST・`color` は先頭の # なし・`description` は 100 字以内
- https://docs.github.com/en/communities/using-templates-to-encourage-useful-issues-and-pull-requests/syntax-for-issue-forms = 「If a label does not already exist in the repository, it will not be automatically added to the issue.」
- 設計書の根: `docs/factory-design.md`「契約(issue)の書式」「ラベル」「ダークとライト」「処理の流れ」
