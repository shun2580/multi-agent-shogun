# main ブランチのルールセット(取り込み用 JSON)

`ruleset-main-protection.json` は、新しい repo の main を守るルールセット `main-protection` を GitHub の REST API の形で書いたものです。claude.ai の Claude が新しい repo で「Import a ruleset」から読み込みます。

## 中身

- 対象: デフォルトブランチ(`~DEFAULT_BRANCH`)。有効(active)。
- ルール: 削除の禁止、非 fast-forward の禁止、プルリクエスト必須(承認 0 人・Code Owner のレビュー必須・squash のみ)。
- bypass: リポジトリの役割 `actor_id: 5` を常時 bypass。App は入れない。必須ステータスチェックは 4 つで、`templates/factory-product/ruleset-main.json` と同じ: `ci`・`security`(出し手は GitHub Actions・integration_id 15368)と `ai-review`・`ci-attest`(出し手は審の App `shun2580-factory-reviewer`・integration_id 6052903。[`reviewer-interface.md`](reviewer-interface.md) の 9)。一度も走っていない status を含む JSON が読み込めるかは確かめていない。4 つのどれかが欠けて読み込まれたら、足してから保存する。

## 出典

- REST API の仕様(Repository rules): https://docs.github.com/en/rest/repos/rules
  - `bypass_actors` の `actor_type` と `bypass_mode` の値は上の頁で確かめた。
  - `pull_request` の各 parameter の既定値は上の頁に書かれていないため、JSON の値は本 repo の方針として明記した値を使っている。
  - `actor_id: 5` が Repository admin に当たることは上の頁では確かめられなかった。取り込み後、画面で bypass の対象が Repository admin と表示されるかを確かめること。

## 取り込みの手順

1. 新しい repo を作り、画面の「Import a ruleset」からこの JSON を読み込む(画面の経路は GitHub の版で変わることがある)。
2. 画面で内容(名前・対象・ルール・必須の 4 つと出し手・bypass)を確かめてから保存する。
