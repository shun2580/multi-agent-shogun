# 製品の守りの雛形(factory-product)

新しい製品リポジトリの守りを、最初の commit から入れるための雛形。既定の値は `docs/factory-design.md` の「製品の雛形の守りの既定」。製品を足す手順の正本は [ADD-PRODUCT.md](ADD-PRODUCT.md)。

## 地図

| 路 | 製品へ写るか | 中身 |
| --- | --- | --- |
| `README.md`(この file) | 写らぬ | 雛形の dir の地図 |
| `ADD-PRODUCT.md` | 写らぬ | 製品を足す手順書(正本) |
| `ruleset-main.json` | 写らぬ。画面(か API)で製品の repo に読み込む | main のルールセット。必須の status は `ci`・`security`・`ai-review`・`ci-attest` |
| `ruleset-ctr.json` | 写らぬ。画面(か API)で製品の repo に読み込む | 契約の枝 `ctr-*` の force を禁じるルールセット `ctr-no-force`(削除は禁じず・迂回なし) |
| `ruleset-tag.json` | 写らぬ。画面(か API)で製品の repo に読み込む | tag `v*` の作成・更新・削除を禁じるルールセット `tag-protection`(迂回は Repository admin) |
| `repo/` | **この下の全部を、そのまま製品の repo の根へ写す** | |
| `repo/.github/workflows/ci.yml` | 写る | 試験の job(実行された試験の件数の検査つき)と集約の `ci` |
| `repo/.github/workflows/security.yml` | 写る | 秘匿値・code・依存・image・workflow の検査と集約の `security`。毎日も走る |
| `repo/.github/workflows/README.md` | 写る | job と script の役、初の PR の前に埋める所 |
| `repo/.github/dependabot.yml` | 写る | 版の更新の定め |
| `repo/.github/image-scan.openvex.json` | 写る | image の走査の例外。OpenVEX の文書(初めは statement 0) |
| `repo/.github/CODEOWNERS` | 写る | 守りの file・依存と image の定義の持ち主。持ち主は印 `@OWNER` |
| `repo/.github/pull_request_template.md` | 写る | PR の本文の形。頭の 1 つ目の節が、承認とマージを判断する人向けの日本語の要約(4 項)。`scripts/factory/pr-write` が、この節が無い・項が欠ける・項が空・4 項目が決まった 1 文と違う本文を GitHub へ送る前に拒む |
| `repo/scripts/ci/` | 写る | workflow が呼ぶ検査の script。`test.sh` は試験の結果を JUnit XML で `test-results/` へ書き、`check-test-count.sh` が「実行された試験が 1 件以上」「飛ばしが 0」「base の commit より減っておらぬ」を機械で数えて見る。`check-guards.sh` は、土台との比べ・依存の更新の判定・常の承認の関門が正しく答える事を作り物の例で打つ自己検査(打つのは例の在る振る舞いだけで、判定の `auto` と `owner` は Composer の分だけ。workflow は呼ばない。契約の基準で打つ。書き方は ADD-PRODUCT.md の「弱点の直しの自動マージ」) |
| `repo/docs/review-checklist.md` | 写る | 審の観点表。共通の節と製品の節 |

雛形に無く、製品ごとに書く物: README・`.gitignore`・LICENSE・製品の code。README に入れる開示の節の元は ADD-PRODUCT.md の 1-4。

雛形の外の物(製品へは写らぬ): 登録簿 `config/projects.yaml`・鍵の境界と審の script(`scripts/factory/`)・repo の画面の設定(ADD-PRODUCT.md の 2-3)。

## 直す時の決め

- `repo/` の下は公開の製品へそのまま写る。**英語で書き、本陣の内部の語を入れぬ。** 例外は PR の本文の頭の要約の節(`pull_request_template.md`)で、承認する人が読むゆえ日本語(殿の決め 2026-12-09 factory115 ①。内部語は入れぬ)
- 観点表の「Common rules」は、この雛形が正。製品の写しは字を変えぬ。ずれは ADD-PRODUCT.md の 1-4 の `diff` で見る(自動で見る道具は未作成)
- 守りを緩める向きの直し(CODEOWNERS の行を減らす・ルールセットの規則や必須の status を減らす・迂回を足す・観点表の項目を外す・検査の落とし方を緩める・workflow の権限を広げる)は、殿の判断の 6 つの 3
- 雛形を直しても、既に写した製品は変わらぬ。製品へ入れるのは製品の側の PR(workflow を含む契約の枝も、陣が案Q の形で押す=殿の決め 2026-12-07。その PR は code owner の承認までマージできぬ)
- 試験の件数の検査(`check-test-count.sh`)は、緩める向きに直さぬ(飛ばしがあっても緑になる・0 件で緑になる・base の件数を手で持つ file に替える・XML の無い時に通す、は守りを緩める直し)。製品へ写すのは契約で(各製品の写しは、雛形を直しただけでは変わらぬ)
- 契約の書式(各基準の `tests:` か `no_test_reason:`・落ちる事の証し)の正本は `docs/factory-design.md` の「契約(issue)の書式」。形を拒むのは `repo/scripts/ci/rerun-verify.sh --lint-contract`(陣の起票の道具が呼ぶ。製品の CI の `--check` は見ぬ)
- 新しい製品は、最初に動く機能の契約に主な流れを通すテストを 1 本入れる(手順は `ADD-PRODUCT.md` の 1-4)
- 製品ごとに、主な流れの確かめ方の値(自動・手・無し)と根拠を書く。無い製品は新しい契約を起票できない(手順は `ADD-PRODUCT.md` の 1-3 の「主な流れの値を書く」)
- 形の試験: `bats tests/factory/product_template.bats`(SKIP は 0)
