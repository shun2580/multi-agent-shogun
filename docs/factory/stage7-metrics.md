# 計測の出力(stage7-metrics)の書式と着手の記録

契約(製品の issue)ごとの計測 `scripts/factory/stage7-metrics` の JSON の書式と、版の決まり、契約の着手の時に残す記録(`assign-contract` が書く)を定める。改善の前後を比べる集計の道具が、どの版の道具で測ったかを機械で読めるようにするのが目的。

- 呼び方: `stage7-metrics --project <製品 id> [--ledger <file>] [--ai-operations <file>] [--dark-ledger <file>] [--rules-repo <dir>] [--rules-ref <ref>] [--json] [--now <ISO>] <issue 番号>...` / `stage7-metrics --count-hands <input.json>`
- 読むだけ(GitHub は GET のみ・ローカルの記録は読むだけ)。書くのは `assign-contract` が着手の時に残す記録だけで、置き場は git で追わぬ `queue/factory_starts/`。

## 版(`schema_version`)

`--json` の出力と `--count-hands` の出力は、どちらも最初の項目が `schema_version`(整数・1 から)、2 つ目が `rules_version`(下の「数え方の規則の版」)。表の出力には版を出さぬ(表は人が読む物で、機械が読むのは JSON)。

版を**上げる**時(読み手が古い読み方のままでは誤る変え):

- 項目を消す・名を替える。
- 項目の意味を変える(数え方・単位・判じの規則・値の取れぬ時の形を変えるのも含む)。
- 項目の型を変える(整数を文字にする・文字を列にする等)。
- 取り得る値の列挙(`state`・`kind`・`source` 等)から値を消す、または値の意味を変える。

版を**上げぬ**時:

- 項目を足すだけ(読み手は知らぬ項目を無視できる)。値の列挙に新しい値を足すのも同じで、読み手は知らぬ値に出会っても止まらぬこと。
- この文書の説明の直し(出力は変わらぬ)。
- 文書に書いてある意味のとおりでなかった出力を、文書のとおりに直す誤りの訂正。

版を上げる commit では、この文書の「版の履歴」に、何をどう変えたかを同じ commit で書く。版は 1 ずつ上げる。読み手(集計の道具)は、知らぬ版の出力では止まること。

### 数え方の規則の版(`rules_version`)

`hands`(殿の名で GitHub に残る操作)と `owner_messages`(受け箱の殿の側の文)の数え方の規則の版。規則は `count_hands()` が持ち(数える物・数えぬ物・どちらの欄に数えるかの決め)、出力の書式の版 `schema_version` とは別に上げる。**`count_hands()` の規則(数える物・数えぬ物)を変えたら `rules_version` を上げ、「規則の版の履歴」に何をどう変えたかを同じ commit で書く。** 出力の書式は変わらぬが同じ入力から別の数が出る変えだからで、集計の道具は `rules_version` の違う計測を同じ物差しで比べてはならぬ(比べるなら数え直す)。

- 整数・1 から・1 ずつ上げる。最初の規則を 1 とする(今の規則は下の表の最後)。
- 上げる例: 複数の操作を 1 手にまとめる窓を足す・数える連絡の種類を足すか外す・GitHub の出来事の数える種類を変える・数える物をどの欄に入れるかを変える。
- 上げぬ例: 出力の項目を足すだけ・説明の直し・規則のとおりでなかった実装の誤りの訂正(その訂正は `schema_version` の側の「誤りの訂正」と同じ扱い)。
- AI 操作の記録(下)で出来事を除くのは、数える前の入力を絞る手で、規則そのものではない(除いた物は `excluded_as_ai` に残る)。

| 規則の版 | 規則 |
|----------|------|
| 1 | 殿の側の GitHub 上の手(`approved` のラベル・承認以外の review・マージなしの close・契約の枝への push・issue の close でマージに伴わぬ物)と、台帳が分類した受け箱の指示(`origin` で `answers` の無い物は数えず・`boundary` は載せて数えず・`base` は無視・1 通は 1 契約に 1 手)。承認とマージは 300 秒以内なら 1 手。 |
| 2 | GitHub に残る操作を 1 つずつ 1 手と数える(`approved` のラベル・PR の承認・マージ・ほかの上の種類)。承認とマージを 300 秒でまとめる窓をやめた(同じ PR の承認とマージは 2 手)。受け箱の指示の数え方は版 1 のまま。殿へのお願いの回数は手に入れず、別の欄 `requests` で数える(下の `requests`)。 |
| 3 | 受け箱の殿の側の文を手から外し、別の欄 `owner_messages` で数える。手は「殿の名で GitHub に残る書きの操作」だけ(`approved` のラベル・PR の承認・マージ・push・承認でない review・マージなしの close は全て 1 つずつ 1 手。`approved`・承認・マージは常の道の例で、限りではない)。文の分類・数え方(`origin` で `answers` の無い物は数えず・`boundary` は載せて数えず・`base` は無視・1 通は 1 契約に 1 回)は版 2 のまま。 |
| 4 | 上の版 3 の規則に加え、PR のマージの後(その PR の `merged_at` より後の `submitted_at`)に押された review は、承認も承認でない review も手に数えず `hands.after_merge` に 1 件ずつ並べる(マージの刻ちょうど以前・マージされておらぬ PR の review は手)。 |

## 値が取れぬ時の形

次の 2 つの字を使い分ける。どちらも 0 や空の字では埋めぬ。

| 字 | どこで | 意味 |
|----|--------|------|
| `"?"` | `owner_messages`・`reviews`・`launches` の `value`(と、各行の取れぬ欄)。`hands` は台帳にも受け箱にも頼らぬので `"?"` にならぬ(版 4) | 記録が足らず、値を出せぬ。何の記録が足らぬかは同じ塊の `missing` に書く。 |
| `"不明"` | `start`(着手の記録)の値、`requests` の `value`(`contracts` の欄の無い古い decision が混じる時)、`ci` の値と行の欄、`hands[].at`・`owner_messages.messages[].at`(版 2)、`merged_pulls[]` の各値(版 3) | 読めなんだ値。読めなんだ訳は `why`(その値の隣)か `missing` に書く。 |

## 出力の全項目(版 4)

### 頭

| 項目 | 型 | 意味 |
|------|----|------|
| `schema_version` | 整数 | この書式の版(4)。最初の項目。 |
| `rules_version` | 整数 | `count_hands()` の数え方の規則の版(4)。2 つ目の項目。版 2 で足した。 |
| `project` | 文字 | 製品 id(登録簿の id)。 |
| `repository` | 文字 | `owner/repo`。 |
| `measured_at` | 文字 | 測った刻(ISO 8601・+09:00)。`--now` を渡せばその刻。 |
| `ledger` | 文字・null | `--ledger` に渡した file の路。渡さねば null。 |
| `ai_operations` | 塊 | AI 操作の記録の読み(下の節)。`path`(読んだ file の路。`--ai-operations` を渡さねば `queue/metrics/ai_operations.yaml`)・`present`(file が在ったか)・`records`(読んだ件数)・`matched`(測った契約の出来事に当たった件数)・`not_of_measured_contracts`(測った契約に当たらず判じに使わなんだ件数)。file が無い・`operations:` が空なら `present` は false か true・`records` は 0(「記録 0 件」)。版 2 で足した。 |
| `dark_ledger` | 塊 | 自動マージの台帳(`mandate/dark_ledger.yaml`)の読み。`path`(読んだ file の路。`--dark-ledger` を渡さねば `mandate/dark_ledger.yaml`)・`present`(file が在ったか)・`readable`(この道具が知る形で読めたか)・`version`(台帳の版・読めねば `"不明"`)・`records`(この製品の記録の件数)・`why`(読めぬ訳・読めれば null)。版 3 で足した。 |
| `rules_history` | 塊 | 自動マージの規則(`scripts/factory/dark-rules.yaml`)の履歴の読み(下の「マージの時点の規則の commit」)。`ref`(履歴を辿った ref)・`path`(規則の file)・`commits`(その file を変えた commit の数・読めねば `"不明"`)・`why`(読めぬ訳・読めれば null)。版 3 で足した。 |
| `later_records` | 塊 | マージ後の修正の探し方の読み(下の「マージ後の修正の探し方」)。`read`(契約の issue の一覧を読めたか)・`contract_issues`(読んだ契約の issue の数・読めねば `"不明"`)・`contracts_without_fixes_pr`(`fixes_pr` が読めなんだ契約の issue 番号の列・読めねば `"不明"`)・`pulls`(読んだ PR の数)・`why`(読めぬ訳・読めれば null)。版 3 で足した。 |
| `contracts` | 列 | 契約ごとの塊(下)。issue 番号を渡した順。 |

`--count-hands` の出力は `schema_version`・`rules_version`・`total`・`hands`・`after_merge`・`messages_total`・`messages`・`not_counted`・`boundary` だけ。`total` と `hands` は GitHub の手だけ(`hands` の塊と同じ意味)、`messages_total`・`messages`・`not_counted`・`boundary` は受け箱の文(`owner_messages` の塊と同じ意味)。入力の `github_events[]` が `id` を、`message_entries[]` が `at`(受け箱の指示の刻)を持てば、手の `event_ids` と文の `at` に出る(持たなければ `event_ids` は空・`at` は `"不明"`)。`github_events[]` の `after_merge: true`(`approve`・`review` だけ。`review_id`・`merged_at` も付けてよい)は、手に数えず `after_merge` に出る(`event_ids`・`review_id`・`merged_at` つき。計測は PR の `merged_at` より後の review にこの印を付ける)。手と文の `id` は付けぬ(`id` は製品 id を要るため、`--project` つきの計測だけが付ける)。

### 契約の塊(`contracts[]`)

| 項目 | 型 | 意味 |
|------|----|------|
| `issue` | 整数 | 契約の issue 番号。 |
| `title` | 文字 | issue の題。 |
| `pulls` | 整数の列 | その契約の枝(`ctr-<issue>-*`)の pull request の番号。 |
| `hands` | 塊 | 1 手数(殿の名で GitHub に残る書きの操作の数。受け箱の文は入れぬ)。 |
| `duration` | 塊 | 2 所要の時(issue を作ってから pull request のマージまで)。 |
| `reviews` | 塊 | 3 AI レビューの回ごとの判じ。 |
| `ci` | 塊 | CI の各回(PR の head だった各 commit の、main の必須の検査ごとの結果・時刻・役割)。版 2 で足した。 |
| `launches` | 塊 | 4 審の起動の回数。 |
| `requests` | 塊 | 殿へのお願いの回数(手とは別の欄。下の「`requests`」)。 |
| `owner_messages` | 塊 | 受け箱の殿の側の文の数(手・お願いとは別の欄。下の「`owner_messages`」)。版 4 で足した。 |
| `start` | 塊 | 5 着手の記録(下の節)。版 1 で足した。 |
| `merged_pulls` | 列 | その契約の、マージされた PR ごとの行(下の「`merged_pulls`」)。マージされた PR が無ければ空の列。版 3 で足した。 |
| `notes` | 文字の列 | 補足(pull request の本文が `Closes #n` と言わぬ等)。 |

### `hands`

殿の名(登録簿の `approver`)で GitHub に残る書きの操作。1 つずつ 1 回と数える。数える種類は `approved` のラベル・PR の承認(`approve`)・マージ(`merge`)・契約の枝への push(`push`)・承認でない review(`review`)・マージなしの close(`close`)の全部で、`approved`・承認・マージは常の道の例であって限りではない。受け箱の殿の文は入れぬ(次の `owner_messages`)。殿へのお願い(`requests`)も入れぬ。**マージの後に押した review(承認も承認でない review も)は手に数えず**、別の欄 `after_merge` に 1 件ずつ並べる(その PR の `merged_at` より後の `submitted_at`。マージの刻ちょうどは手。マージされておらぬ PR の review は今までどおり手。規則の版 4)。台帳にも受け箱にも頼らぬので、`value` は常に整数(GitHub が読めねば計測が止まる)。

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 整数 | 手の数。 |
| `total` | 整数 | `value` と同じ(版 4 で `github_only`・`counted_so_far` は消えた。手は GitHub だけになったので同じ値になる)。 |
| `hands[]` | 列 | 数えた手。`id`(一意の ID・下の「一意の ID」)・`at`(刻)・`kind`・`source`(`github` だけ)・`ref`・`event_ids`(その手になった GitHub の出来事の ID の列)。 |
| `after_merge[]` | 列 | マージの後に殿の名で押された review(`kind` は `approve` か `review`)。手に数えず(`value`・`total` に入れぬ)、中身に効かぬ押し直しとして並べる。`id`(その GitHub の出来事の ID)・`at`(押した刻)・`kind`・`ref`(`PR #n`)・`review_id`(GitHub の review の番号。無ければ `null`)・`merged_at`(その PR のマージの刻)。無ければ空の列。規則の版 4 で足した(項目を足すだけなので `schema_version` は上げぬ)。AI 操作の記録に当たった review は、ここでなく `excluded_as_ai` に出る(AI の突き合わせは、マージの前後を問わず先に行う)。 |
| `excluded_as_ai[]` | 列 | AI 操作の記録の件に当たり、「AI(画面の Claude)が所有者の口座で行った」として手から除いた GitHub の出来事。`id`(出来事の ID)・`operation_id`(当たった記録の `id`)・`kind`・`at`・`ref`(いずれも出来事の物)・`operation_at`(記録の `at`)・`basis`(記録の `basis`)。除いた物が無ければ空の列。版 2 で足した。 |
| `missing` | 文字の列 | 常に空の列(版 3 までは `"?"` の訳が入った。形を保つために残す)。 |

### `owner_messages`

受け箱にある殿の側の文(`--ledger` の台帳が分類した物)の数。**GitHub の操作ではないので手に入れず**、手・お願い(`requests`)のどちらとも足さぬ別の欄。殿の手の数え方(操作は GitHub に残る物・殿に声がかかった回数は別の欄)に合わせ、操作の数(`hands`)・声がかかった回数(`requests`。陣から殿への問い)・殿の文の数(この欄。殿から陣への返事・差し戻し・指示)の 3 つを並べる。版 4 で足した(版 3 までは手に数えていた)。

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 整数・`"?"` | 数えた文の数。台帳が契約を覆わぬ・台帳より新しい文が分類されておらぬ・読めぬ受け箱の記録がある時は `"?"`。 |
| `total` | 整数 | 数え方の規則で数えた文の数(分かった分)。 |
| `counted_so_far` | 整数 | `value` が `"?"` の時の、ここまでに数えた数(下限)。 |
| `messages[]` | 列 | 数えた文。`id`(一意の ID・下の「一意の ID」)・`at`(受け箱の指示の `timestamp`。読めねば `"不明"`)・`kind`・`source`(`message` だけ)・`ref`(受け箱の指示の id)。 |
| `not_counted[]` | 列 | 数えなんだ文。`ref`・`why`。 |
| `boundary[]` | 列 | 境の文(数えぬ・載せる)。`ref`・`note`。 |
| `missing` | 文字の列 | `"?"` の訳(足らぬ記録)。取れておれば空の列。 |

### `duration`

| 項目 | 型 | 意味 |
|------|----|------|
| `state` | 文字 | `merged` / `closed without a merge` / `in progress` のいずれか。 |
| `issue_created` | 文字 | issue を作った刻(ISO 8601・+09:00)。 |
| `end` | 文字 | 終わりの刻(マージ・閉じた刻、進行中は測った刻)。 |
| `pr` | 整数・null | マージした pull request の番号(無ければ null)。 |
| `minutes` | 数 | `issue_created` から `end` までの分(小数 1 桁)。 |

### `reviews`

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 列・`"?"` | 回の列。1 つも無ければ `"?"`。 |
| `missing` | 文字の列 | 足らぬ記録の訳。 |

`value[]` の各行: `id`(一意の ID)・`pr`(整数)・`round`(整数・`"?"`)・`at`(刻)・`verdict`(`pass` ほか・取れねば `"?"`)・`outcome`(`posted` ほか)・`source`(何から読んだか)・`by`(状態を付けた者・無ければ null)・`afterwards`(その判じのあとの事の読み。記録が示すのは事で、判じの正否ではない)。

### `ci`

PR の head だった各 commit について、main のルールセットで必須の検査ごとに 1 行。版 2 で足した。

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 列・`"不明"` | 行の列(下)。ルールセットが読めぬ・必須の検査が 1 つも読めぬ・契約に pull request が無い時は字 `"不明"`。 |
| `required_checks` | 列・`"不明"` | main のルールセットが必須とする検査。`context`(検査の名)・`integration_id`(出し手の App の番号・ルールセットに無ければ `"不明"`)。名と番号の順。読めねば `"不明"`。 |
| `heads[]` | 列 | head だった commit。`pr`・`sha`・`since`(その commit が枝の先になった最初の push の刻。記録が無ければ `"不明"`)。`since` の順(`"不明"` は後)。 |
| `missing` | 文字の列 | `"不明"` の訳(ルールセットが読めぬ・ある commit の check run が読めぬ・pull request が無い)。 |

**head だった commit の決め方**: pull request の枝(`pull.head.ref`)について、GitHub の activity が記す `push`・`force_push`・`branch_creation` の `after`(その push で枝の先になった commit)と `before`(その push の前に枝の先だった commit・全て 0 の物は除く)、それに今の head。commit の一覧に載るだけで枝の先になったことの無い commit(1 回の push の途中の commit)は数えぬ。

**必須の検査の読み**: 製品の既定の枝(登録簿の `default_branch`・無ければ `main`)について `GET repos/<owner>/<repo>/rules/branches/<枝>` を読み、`required_status_checks` の規則が挙げる `context` と `integration_id` を集める(dark-judge と同じ読み)。読みが失敗しても run は止めず、`ci.value` を `"不明"` とする。

**`value[]` の各行**:

| 項目 | 型 | 意味 |
|------|----|------|
| `id` | 文字 | 一意の ID(`ci_run-…`)。 |
| `pr`・`sha` | 整数・文字 | pull request の番号と commit。 |
| `head_since` | 文字 | `heads[].since` と同じ。 |
| `check`・`required_integration_id` | 文字・整数 | 必須の検査の名と、ルールセットが指す出し手の番号(無ければ `"不明"`)。 |
| `source` | 文字 | `check_run`(check run)か `status`(commit status)。同じ名で両方あれば 2 行(GitHub は両方が通ることを求める)。 |
| `issuer` | 塊 | 出し手。`check_run` は `app_id`・`app_slug`、`status` は `creator`(bot の login)。読めねば `"不明"`。 |
| `role` | 文字 | 役割(下)。`ci`・`ai_review`・`ci_attestation`・`"不明"` のいずれか。 |
| `result` | 文字 | 最後の回の結果。check run は `conclusion`(完了前は `status` の値の `queued`・`in_progress`)、status は `state`。読めねば `"不明"`。 |
| `at` | 文字 | 最後の回の時刻(check run は `completed_at`・無ければ `started_at`、status は `created_at`)。読めねば `"不明"`。 |
| `attempts` | 整数 | 同じ commit・同じ検査・同じ source の回の数(再実行を含む)。 |
| `passed_on_rerun` | 真偽 | 最後の回が `success` で、それより前の回に失敗(`failure`・`error`・`timed_out`・`cancelled`・`startup_failure`・`action_required`)があれば true。「再実行で通った」の印。 |

同じ commit・同じ検査・同じ source の再実行は、時刻が最後の回を値とする(時刻が `"不明"` の回は最後としない)。check run は `GET commits/<sha>/check-runs?filter=all` で再実行も全て読む。ある commit の check run が読めぬ時は、check run を出し得る検査(出し手が `CHECK_RUN_ROLES` の App か、ルールセットに出し手が無い検査)の行を `result`・`at`・`role` が `"不明"` で残し、`missing` に訳を書く(他の commit・status の行は出す)。

**役割の決め方(出し手の表)**: 必須の検査の役割は、出し手で決める。表は `scripts/factory/stage7-metrics` の中(`CHECK_RUN_ROLES`・`STATUS_ROLES`)に名指しで持ち、下はその写し。表に無い出し手は `"不明"`(推して決めぬ)。

| source | 出し手の見方 | 名 | 役割 |
|--------|--------------|----|------|
| `check_run` | `app.id` が 15368・`app.slug` が `github-actions`(GitHub Actions) | 何でも | `ci`(CI) |
| `status` | `creator.login` が `shun2580-factory-reviewer[bot]`(審の App) | `ai-review` | `ai_review`(AI レビュー) |
| `status` | `creator.login` が `shun2580-factory-reviewer[bot]`(審の App) | `ci-attest` | `ci_attestation`(CI 結果の検証) |

審の App は 2 つの status を書くため、出し手の login に加えて検査の名を鍵にする。出し手の App の名は `scripts/factory/review-gh`・`request-attest`・`docs/factory/github-setup.md` の記す物。新しい出し手(別の App・別の検査)を必須に足したら、表に行を足す(足すまで役割は `"不明"`)。

### `merged_pulls`

その契約の枝(`ctr-<issue>-*`)の PR のうち、マージされた物 1 つにつき 1 行(マージされておらぬ PR は行を持たぬ)。版 3 で足した。「マージ後の修正」(マージ済みの PR が後で revert された、または後の修正の契約で直された)の指標の材料で、**出すのは刻と番号(と規則の commit)だけ**。観測の 30 日の窓は当てぬ(窓は集計ツールが判じる)。

| 項目 | 型 | 意味 |
|------|----|------|
| `pr` | 整数 | マージされた PR の番号。 |
| `merged_at` | 文字 | マージの刻(ISO 8601・+09:00)。 |
| `merged_by` | 文字 | PR が記す `merged_by` の login。無ければ `"不明"`。 |
| `merge_method` | 塊 | マージの方法。`value` は `auto`・`human`・`"不明"` のいずれか。`"不明"` の時だけ `why`。下の決め方。 |
| `rules_commit` | 塊 | マージの時点の規則の commit(下)。`value` は commit(40 桁か 64 桁の 16 進)か `"不明"`。commit の時は `committed_at`(その commit の刻)・`"不明"` の時は `why`。マージの方法に依らず、マージされた PR の全部に出す。 |
| `category` | 塊 | マージの時点の規則が付ける区分(下)。`value`(区分の名・規則の字そのまま・`"outside_categories"`・`"product_not_in_rules"`・`"不明"`)・`use`(`"dark"`=その時の規則で自動マージが使う区分・`"candidate"`=候補・それ以外は `null`)・`source`(`ledger`・`rules`・`null`)・`rules_commit`(区分を決めた規則の commit・`"不明"` の時は `null`)。読めぬ所があれば `why`。マージされた PR の全部に出す。 |
| `reverts` | 塊 | この PR を戻した記録(下)。`value`(列・`"不明"`)・`found`(見えた物の列)・`missing`(`"不明"` の訳)。 |
| `fixes` | 塊 | この PR を指した修正の契約(下)。`value`(列・`"不明"`)・`found`(見えた物の列)・`unreadable_contracts`(`fixes_pr` が読めなんだ後の契約の issue 番号)・`missing`。 |

**マージの方法(`merge_method`)の決め方**

| 値 | 条件 |
|----|------|
| `auto` | PR の `merged_by` が登録簿の `app_login`(製品に入れた App の bot)で、かつ自動マージの台帳(`mandate/dark_ledger.yaml`)にその製品・その PR の記録がちょうど 1 件ある。 |
| `human` | PR の `merged_by` が登録簿の `approver`(所有者)のアカウント。台帳に載っておっても `human`(台帳は要らぬ)。 |
| `"不明"` | 上のどちらでもない物と、読めぬ物。`merged_by` が無い・`merged_by` が所有者でも App でもない・登録簿に `app_login` が無い・App がマージしたが台帳が読めぬ(file が無い・解けぬ・知らぬ版・形が違う)か、台帳にその PR の記録が無いか 2 件以上ある。訳は `why`。 |

login の大文字小文字は問わぬ。台帳は文書の版 1 と 2 を読み(それ以外の版は読めぬ物として `"不明"`。今の台帳の文書の版は 1)、読むだけで書かぬ(`--dark-ledger <file>` で替えられる)。

**マージの時点の規則の commit(`rules_commit`)**: PR をマージした刻の時点で、自動マージの規則(`scripts/factory/dark-rules.yaml`)がどの commit だったかを出す。区分(試験だけ・文書だけ等)は規則が定める物で、下の `category` がこの commit の規則を読んで決める(規則が後で変わっても、過去の PR は当時の規則で読める)。

- 決め方: 本陣の main(**push した main**=ref `refs/remotes/origin/main`・`--rules-ref` で替えられる)の first-parent の履歴(`git log --first-parent`)のうち、規則の file を変えた commit を新しい順に見て、**コミットの刻がマージの刻以下**の最初の commit。マージの刻と同じ秒の commit は数える(以下)・1 秒でも後の commit は数えぬ。
- 手元の枝の未 push の commit は数えぬ: 履歴は push した main の ref から辿り、手元の `main` の枝(まだ push せぬ commit を持ちうる)は見ぬ。push のたびにこの ref が進む(push の道具が更新する)ので、main が進んでも過去の刻の commit は変わらず、何度出しても同じ値になる。
- 履歴の置き場: `--rules-repo <dir>`(既定は `queue/` の根=本陣の repository)。`.git` が無い・ref が無い・git が読めぬ・規則の file を変えた commit がマージの刻以前に 1 つも無い、のいずれでも run は止めず `"不明"` と `why`(頭の `rules_history.why`)を出す。履歴は git の読みだけで、書かず、網にも出ぬ。
- コミットの刻は、後から付け替えた(rebase 等)commit では実際の入った時と食い違いうる。本陣は main の履歴を書き換えぬ決めなので、この読みはその決めを前提にする。

**区分(`category`)**: その PR が何の変えか(試験だけ・文書だけ・…)を、**マージの時点の規則**で出す。区分の名と、どの区分を自動マージが使うか(`dark: true`)・候補に置くだけか(`dark: false`)は、規則の file(`scripts/factory/dark-rules.yaml` の `categories`)が定める。この道具のコードは区分の名を持たず、規則の字をそのまま出す。区分を決める読みは `scripts/factory/dark_category.py` の `categorize`(自動マージの側と同じ 1 つ)。

- 出所と決める者:
  - **自動マージ**(`merge_method` が `auto`): 自動マージの台帳(`mandate/dark_ledger.yaml`)の記録の `category` と `category_rules_commit` をそのまま出す(`source: ledger`)。この道具は決めぬ。`use` は、台帳が記す commit の規則の `categories` からその名を探して読む(規則が読めぬか、その名が無ければ `use` は `null` で `why` に訳)。区分の欄が台帳に無い古い記録は `"不明"`(後から補わぬ)。
  - **人のマージ**(`human`): この道具が決める(`source: rules`)。PR の変えた file(GET `pulls/<n>/files`)と、上の `rules_commit` の commit の規則(`git show <commit>:scripts/factory/dark-rules.yaml`)を `categorize` に渡す。区分を決めた commit は `rules_commit` と同じ物。名を変えた file は古い名も変えた物として渡す(古い名が拒む路でも見逃さぬため)。
  - **方法が `"不明"` の物**: 台帳が決めるのか規則が決めるのかが分からぬので、`"不明"`。
- 値:
  - 規則の区分の名と `use` の印(`dark` か `candidate`)。
  - 区分に当たらぬ変え(拒む路・種類の無い路・種類の組が合う区分が無い)は `"outside_categories"`、規則がその製品を載せておらねば `"product_not_in_rules"`。この 2 つは `dark_category.py` が持つ固定の字で、`use` は `null`。
  - **`"不明"`**: その時の規則が読めぬ(`rules_commit` が `"不明"`・commit の規則が読めぬ・YAML でない)・その時の規則に区分の定めが無い(区分を定める前の版の規則。今の規則で読み替えず「定めなし=不明」と読む)・変えた file が読めぬ(GET の失敗・件数が PR の `changed_files` と合わぬ)。`0` や空で埋めず、`why` に訳を書く(run は止めぬ)。区分が引けぬ時は `"不明"` と書き、集計ツールはそれを欠測として読む(殿の決め 2026-12-16)。
- 規則が後で区分を増やしても、増える前にマージされた PR の値は変わらぬ(その時の規則の commit で読むため)。新しい区分が出るのは、規則を変えた commit の後にマージされた PR だけ。
- 区分は表の出力の PR の行にも出す(`category <名> (dark|candidate)`)。

**戻した記録(`reverts[]`・`found` の各行)**: 次の 2 種。

| `kind` | 何か | 項目 |
|--------|------|------|
| `revert_contract` | 戻しの契約(下の見分け方)で、`fixes_pr` がこの PR を指す物 | `target_pr`(この PR の番号)・`issue`(戻しの契約の issue 番号)・`at`(その issue の作成の刻) |
| `revert_pr` | GitHub の Revert の画面から作られた PR(本文に `Reverts <owner>/<repo>#<N>`・repo は登録簿の物・`N` がこの PR) | `target_pr`・`pr`(Revert の PR の番号)・`at`(その PR の作成の刻)・`merged_at`(マージの刻・マージされておらねば `null`) |

- **戻しの契約の見分け方**: 契約の issue の題が `Contract: revert the change of pull request #` で始まる物(`docs/factory/revert-contract-template.md` の型の題)。本文の yaml の塊の `fixes_pr` に戻す対象の PR 番号を持つ。題が戻しの型でない契約は、`fixes_pr` が PR を指しても戻しではなく修正の契約(下の `fixes`)に数える。戻しの型の題で `fixes_pr` が空・読めぬ契約は、対象が分からぬので「`fixes_pr` が読めなんだ契約」に数える。
- 戻しの契約の PR(`ctr-<その契約>-*` の枝)の本文に `Reverts …` が書いてあっても、同じ戻しを 2 度は数えぬ(戻しの契約の側で数える)。
- 同じ PR に戻しの契約と Revert の PR の両方があれば両方を並べる。

**修正の契約(`fixes[]`・`found` の各行)**: 戻しの型でない契約で、本文の yaml の塊の `fixes_pr`(正の整数の並び)がこの PR を指す物。`issue`(契約の issue 番号)・`pr`(指された PR の番号)・`fixes_pr`(その契約の `fixes_pr` の全部)・`at`(その契約の issue の作成の刻)。

**`value` の決め方**(`reverts` と `fixes` で同じ): 見えた物があればその列。見えなんだ時は、全ての源を読めて、後の契約に読めぬ物が無ければ空の列 `[]`。源が読めぬ(契約の issue の一覧が読めぬ)か、マージより後に作られた契約に `fixes_pr` が読めぬ物があれば(その契約がこの PR を指しておるかもしれぬ)、字 `"不明"`(空の列で埋めぬ)。読めぬ訳は `missing`、読めぬ契約の番号は `fixes.unreadable_contracts`。見えた物があって読めぬ物が残る時は、列を出し `missing` に残りを書く。

### マージ後の修正の探し方(どの PR について、何を読むか)

- **どの PR について出すか**: 計る契約の枝(`ctr-<issue>-*`)の、マージされた PR(上の `merged_pulls`)。
- **後から指した契約・Revert の PR をどう探すか**(読むのは製品の repo の GET だけ):
  1. `GET repos/<owner>/<repo>/pulls?state=all`(全部の PR。契約の枝の PR を見つける読みと同じ物): Revert の画面から作られた PR を、本文の `Reverts <owner>/<repo>#<N>` で拾う。
  2. `GET repos/<owner>/<repo>/issues?state=all&labels=contract`(`contract` の印の付いた全部の issue・PR は除く): 各契約の issue の本文にある yaml の塊(1 つだけ)の `fixes_pr` を読み、題で戻しの契約か修正の契約かを見分ける。
- `fixes_pr` が読めぬ契約: 欄が無い(欄を必須にする前に起票された古い契約)・正の整数の並びでない・yaml の塊が無いか 2 つ以上・解けぬ。読めぬ契約は「指していない」と決めず、マージより後に作られた物は上の `value` の決め方で `"不明"` の元になる。マージより前に作られた契約は、その PR を直せぬので `"不明"` の元にせぬ(`later_records.contracts_without_fixes_pr` には全部を載せる)。
- **観測の窓**: 観測の 30 日の窓(マージから 30 日以内の着手だけを数える)は集計ツールが判じる。`stage7-metrics` は刻(`at`)を出すだけで、窓を当てず、窓の外の記録も出す。

**制約**(殿の命の字):

- 直す対象の PR 番号(`fixes_pr`)は起票の時の判断に依る。空のまま起票された修正・誤った PR を指した物は、所有者が承認の時に要約で気づく以外に検出できぬ(この道具は、欄の中身が正しいかを確かめられぬ)。
- 所有者が PR を経ず端末から main へ直に入れた revert は、PR にも契約にも残らぬので数えられぬ。

### `launches`

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 整数・`"?"` | 審の起動の回数。起動の log が欠ける pull request があれば `"?"`。 |
| `counted_so_far` | 整数 | ここまでに数えた回数(`"?"` の時は下限)。 |
| `logs` | 文字の列 | 数えた log の file 名(`logs/review/` の下)。 |
| `missing` | 文字の列 | `"?"` の訳。 |

### `requests`

殿に声がかかった回数。`hands`(操作の数)とは別の欄で、`hands` にも `total` にも入れぬ。出所は `queue/lord_reports.yaml`(と `queue/archive/lord_reports*.yaml`)の `kind: decision` の件(欄の定めは `aggregation-inputs.md` の 5)。

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 整数・`"不明"` | 契約を `contracts` に名指した decision の数。名指しの形は `<製品 id>#<issue 番号>`。頼み直し(`--supersedes`)は旧い件も新しい件も 1 件ずつなので、2 と数える。`contracts` の欄の無い古い decision が、契約の issue を作ってから終わり(マージ・close・今)までの間に起こされていれば、どの契約の物か分からぬので `"不明"`。 |
| `counted_so_far` | 整数 | 名指しで数えた件数(`"不明"` の時は下限)。 |
| `entries` | 列 | 数えた件。`id`・`at`(起こした刻)・`cmd`・`stage`・`superseded`(頼み直しで閉じられた旧い件なら true)。 |
| `missing` | 文字の列 | `"不明"` の訳。 |

### `start`

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 列・`"不明"` | 着手の記録の列(古い順・最後が最新の着手)。記録が 1 つも無ければ字 `"不明"`。 |
| `missing` | 文字の列 | 記録が無い訳・読めなんだ記録の訳。取れておれば空の列。 |

`value[]` の各行(記録 1 つ):

| 項目 | 型 | 意味 |
|------|----|------|
| `file` | 文字 | 記録の file 名。 |
| `recorded_at` | 文字 | 記録の刻(ISO 8601・時差つき)。読めねば `"不明"`。 |
| `shogun_head` | 塊 | `commit`(本陣の HEAD の commit。読めねば `"不明"`)。`"不明"` の時だけ `why`(訳)。 |
| `tools[]` | 列 | 据え付けた道具。`name`・`path`(据え付け先)・`sha256`(読めねば `"不明"`)。`"不明"` の時だけ `why`。 |

読めぬ記録(解けぬ・版の知らぬ物)は、1 行を `recorded_at: "不明"`・`shogun_head.commit: "不明"`・`tools: []` として列に残し、訳を `missing` に書く。その契約の他の記録は捨てぬ。

## 一意の ID

AI レビューの各回(`reviews.value[].id`)・CI の各回(`ci.value[].id`)・手の各回(`hands.hands[].id`)・殿の文(`owner_messages.messages[].id`)と、その手になった GitHub の出来事(`hands.hands[].event_ids[]`・`excluded_as_ai[].id`)に、同じ入力から同じ ID が出る形の ID を付ける。集計の道具と手で分ける台帳が、この ID で出来事を名指す。AI 操作の記録で除いた出来事も、この ID(`excluded_as_ai[].id`)で名指す。

- 形: `<種類>-<16 桁の 16 進>`。種類は `ai_review`・`ci_run`・`hand`・`owner_message`・`gh_event`。
- 作り方: `<種類>`・製品 id・下の「元の値」を U+001F(区切りの字)で繋いだ字の sha256 の頭 16 桁。走りの刻・読んだ順・`--now` に依らず、同じ記録からは同じ ID(再実行で変わらぬ。試験で示す)。
- 元の値(種類ごと。数は十進の字、刻は `+09:00` の形の ISO 8601):

| 種類 | 元の値(製品 id の後) |
|------|------------------------|
| `ci_run` | 契約の issue 番号・pull request の番号・commit の sha・検査の名・source(`check_run` か `status`) |
| `ai_review`(GitHub に届いた回) | issue 番号・pull request の番号・`status`・commit の sha・status の `created_at` |
| `ai_review`(届かなんだ回・結果の file だけ) | issue 番号・pull request の番号・`result`・回の番号・結果の file の `started_at` |
| `gh_event`(GitHub 上の殿の側の出来事) | issue 番号・種類(`approved`・`approve`・`review`・`merge`・`push`・`close`)・刻・`ref` |
| `hand` | issue 番号・`source`(`github`)・`kind`・`at`・`ref`(出来事を指す字) |
| `owner_message` | issue 番号・`kind`・`at`・`ref`(受け箱の指示の id) |

- GitHub に届いた回は status(GitHub の事実)で名指すので、結果の file が後から見つかっても ID は変わらぬ。
- 元の値まで全く同じ出来事が 2 つ以上ある時(同じ刻・同じ種類・同じ ref)は、2 つ目から元の値の末尾に U+001F と `#2`・`#3`… を足す(出来事は区別が付かぬので、どれが `#2` でもよい。順は走りごとに同じ)。
- ID を作る元の値が変わる変え(元の値の種類・並びを変える)は、項目の意味が変わるので `schema_version` を上げる。

## 台帳(`--ledger`)

`--ledger` の YAML は、受け箱の指示の分類(`project`・`classified_through`・`contracts`・`messages`)を持つ。分類した文は `owner_messages` に数え、手には数えぬ(版 4)。GitHub 上の出来事は台帳では分類せぬ(下の AI 操作の記録で除く)。

- 受け箱の指示の刻: 台帳が分類した指示の文の `at` は、受け箱のその指示の `timestamp`。台帳が受け箱に無い指示の id を挙げる時は、これまでどおり run を止める(`"不明"` で通さぬ)。`--count-hands` で刻を持たぬ指示の文は `"不明"`。

## AI 操作の記録(`--ai-operations`)

GitHub の記録だけでは、所有者の口座の操作が所有者自身の物か、AI(画面の Claude)が所有者の口座で行った物か分からぬ。後者は人手の介入ではないので、画面の Claude が 1 つ操作するたびに記録を 1 件書き、計測が GitHub の出来事に突き合わせて、人手から除く。

- 置き場: `queue/metrics/ai_operations.yaml`(git で追わぬ。置くのは別の手で、計測は書かぬ)。`--ai-operations <file>` で替えられる(試験は一時の file を渡す)。
- 書式: 頭にコメントの説明、続けて `operations:` の 1 行、各件はその下に `- id: …` の list の 1 件として追記する。件が無い時は `operations:` に値が無い(null)=空。`operations` の他に鍵を持たぬ。
- 1 件の欄(`id`・`at`・`actor`・`repo`・`kind`・`ref`・`basis` は必須):

| 欄 | 型 | 意味 |
|----|----|------|
| `id` | 文字 | 一意の字(file の中で重ならぬ)。 |
| `at` | 時刻 | 操作の時刻。ISO 8601・時差つき(`+09:00` 等・`Z` も可)。時差が無い・時刻でない字は書式の崩れ。 |
| `actor` | 文字 | `claude_screen` 固定。 |
| `repo` | 文字 | `owner/name`。登録簿の製品の repo と(大文字小文字を問わず)同じ物だけが、その製品の計測に使われる。 |
| `kind` | 文字 | `approved_label`・`pr_approval`・`merge`・`push`・`review`・`close` の 6 つ(下の表)。 |
| `ref` | 整数 | 操作の対象の issue か pull request の番号(下の表)。 |
| `merge_sha` | 文字 | 任意。`merge` の時に分かれば。7〜64 桁の 16 進を**引用符で囲んで**書く(数字だけの字は YAML で数になるため、引用符が無いと書式の崩れとして止める)。出来事の側にもマージ commit の sha が読めた時だけ、頭の一致を照合に使う。 |
| `review_id` | 整数 | 任意。`pr_approval`・`review` の時に分かれば(数字だけの字で書いてもよい)。出来事の側にも review の番号が読めた時だけ、一致を照合に使う。 |
| `basis` | 文字 | 元の受け箱の msg の id か lord_reports の id(根拠)。 |

知らぬ欄は読み飛ばす。

- **kind と GitHub の出来事の対応**(script の `AI_KIND_TO_EVENT` が持つ・出来事は「手」の元になる所有者(登録簿の `approver`)の出来事):

| `kind` | 当たる出来事 | `ref` |
|--------|--------------|-------|
| `approved_label` | issue に `approved` のラベルを付けた(labeled) | issue の番号 |
| `pr_approval` | pull request の review で state が `APPROVED` | pull request の番号 |
| `merge` | pull request のマージ(merged) | pull request の番号 |
| `push` | 契約の枝(`ctr-<issue>-*`)への push(`push`・`force_push`・`branch_creation`) | 契約の issue の番号か、その枝の pull request の番号 |
| `review` | pull request の review で `APPROVED` 以外の state(`CHANGES_REQUESTED`・`COMMENTED` 等) | pull request の番号 |
| `close` | issue のマージに伴わぬ close(マージの 120 秒以内の close は出来事にならぬ)か、マージなしの pull request の close | 該当する issue か pull request の番号 |

- **突き合わせ**: 測る契約に当たる件(repo が登録簿の repo で、`ref` がその契約の issue かその pull request の番号)の各々を、上の表の出来事のうち、同じ `ref` を指し、`at` の差が **10 分以内**(600 秒・以内を含む)の物に、**ちょうど 1 つ**当てる。`merge_sha`・`review_id` があれば、出来事の側も持つ時に限り、それも合わせる。当たった出来事は人手から除き、`hands.excluded_as_ai` に出す(`hands.value`・`github_only` の数からも外れる)。除いた出来事の ID・記録の `id`・`basis` を出す。承認とマージの組でも、除くのは出来事ごと(承認だけ除けばマージが手として残る)。表の出力は `- excluded as done by the AI on the owner's account: …` の行で出す。
- **止める時**(`ERROR: stage7-metrics: AI operation <記録の id>: <訳>`・終了 1・値は出さぬ。黙って数えぬ): 出来事に 1 つも当たらぬ件・2 つ以上に当たる件(`merge_sha` か `review_id` を足すか時刻を直す)・他の記録と同じ出来事に当たる件・書式の崩れた件(欄の欠け・知らぬ `kind`・`actor` が違う・`at` に時差が無い・時刻でない・`ref` が正の整数でない・`repo` が `owner/name` でない・`merge_sha` が 16 進の字でない・`review_id` が正の整数でない・`id` の重複・件が mapping でない・file の形の誤り・YAML が読めぬ)。書式の崩れは、どの契約の件かが分からぬので、測る契約に当たらぬ件でも止める。
- **使わぬ件**: 測る契約に当たらぬ件(別の repo・測らぬ契約の番号)は判じに使わず、`ai_operations.not_of_measured_contracts` に数だけ出す。file が無い・`operations:` が空は「記録 0 件」として通し、`ai_operations`(`present`・`records`)で示す。

**制約**(殿の命の字): 画面の Claude が書き忘れた操作は、所有者の手として数わる(人手を**多めに**数える側の誤り)。書き忘れは機械では見つからぬ。所有者の受け箱の返事(「付けた」「マージした」と書かれた物)との照らしで、目で見る。

## 着手の記録

`assign-contract` が、承認の確かめを通った時(worktree を作る前)に 1 つ書く。どの版の道具で契約を始めたかを、あとの計測が読めるようにする。

- 置き場: `queue/factory_starts/<製品 id>/<issue 番号>/<UTC の刻>-<nn>.yaml`(git で追わぬ。試験では `SHOGUN_STAGE7_ROOT` で置き場の頭を替える)。刻は `YYYYMMDDTHHMMSS` に 6 桁の微秒と `Z`。名の順が時の順。
- 中身(`record_version: 1`): `project`・`issue`・`recorded_at`(時計の実値・ISO 8601・時差つき)・`shogun_head.commit`(本陣の HEAD)・`tools[]`(`name`・`path`・`sha256`)。
- 道具の一覧は `assign-contract` の中(`INSTALLED_TOOLS`)にあり、据え付け先は `setup-key-boundary.sh`(issue-token)と `setup-reviewer.sh`(`LIB_FILES`)から読み取った `/usr/local/lib/shogun-factory/` の下。issue-token・review-gh・review-run・review-mcp・review-mcp.json・review-prompt.md・review-settings.json・review_leak_gate.py の 8 つ。`git-credential-shogun-factory` はどこにも据え付けず本陣の file のまま使うゆえ載せぬ(HEAD が覆う)。
- 読めぬ値(file が無い・権が無い・HEAD が読めぬ)は字 `不明` とし、同じ所に `why` を添える。0 や空の字で埋めぬ。`why` に路は入れぬ(strerror の字か、HEAD の読みの失敗)。
- 同じ契約に 2 度着手した時: 記録は上書きせず、刻つきの別の file として並ぶ(file は排他で作る)。計測は全てを古い順に載せ、最後が最新の着手。worktree を作るのが失敗しても、着手を試みた印として記録は残る。
- 記録を書けなんだ時は、worktree を作らず `ERROR: assign-contract: cannot write the start record ...`(終了 1)で止まる。
- 試験: `SHOGUN_FACTORY_INSTALL_ROOT` で据え付け先の頭を替える(試験の偽の据え付け)。

計測の側(`stage7-metrics`)は、その契約の記録を読み、契約の塊の `start` に載せる。表の出力には、契約ごとに最新の記録を 1 行(`- start: recorded <刻>, HEAD <12 桁>, tools read <n>, 不明 <n> (<名>)`)で出す。記録が無ければ `- start: 不明` と、訳の 1 行。

## 版の履歴

| 版 | 変え |
|----|------|
| 1 | 最初の版。出力の頭に `schema_version` を入れ、契約の塊に `start`(着手の記録)を足した。 |
| 2 | 次の 2 つは項目の意味・型を変えるので版を上げた。(1) `hands.hands[].at` を、`message` の手でも受け箱の指示の刻にし、読めねば `null` でなく字 `"不明"` にした(型が「文字か null」から「文字」に)。(2) 一意の ID の元の値を決めた(IDの付く出来事・形・作り方)。加えて、版を上げずに足せる物も同じ版で足した: `rules_version`・`ci`・各回の `id`・`hands.hands[].event_ids`・`hands.excluded_as_ai`・`ai_operations`(AI 操作の記録の読み。`--ai-operations`)・`--count-hands` の `rules_version`。 |
| 3 | マージ後の修正の指標の材料を足した(契約の塊の `merged_pulls`、頭の `dark_ledger`・`rules_history`・`later_records`、`--dark-ledger`・`--rules-repo`・`--rules-ref`)。項目の消去・意味の変更・型の変更は無い。上の「版を上げぬ時」の定めでは項目を足すだけなら版は上がらぬが、集計の道具が「この出力はマージ後の修正の材料を持つ」と版で言い切れるように、命じられて 3 に上げた。版 2 の読み手は、知らぬ項目を無視すれば版 3 の出力を読める。登録簿の `app_login`(任意の欄・既にある物)を読むようになった。 同じ版 3 に、マージの時点の規則が付ける区分 `merged_pulls[].category` を足した(出所は台帳か規則・commit・ダークの印。項目を足すだけで、消去・意味の変更・型の変更が無いので、上の「版を上げぬ時」の定めにより 3 のまま。読み手は知らぬ項目を無視できる)。 |
| 4 | 受け箱の殿の文を `hands` から外して契約の塊の `owner_messages` に出す形に替えた。`hands` から `github_only`・`counted_so_far`・`not_counted`・`boundary` を消し、`hands.hands[].source` の値から `message` を消し、`hands.value` から `"?"` を消した(手は GitHub だけで常に整数)。`hands.value` の意味(受け箱の文を含まぬ)が変わるので、上の「版を上げる」時の定めにより 4 に上げた。`--count-hands` の出力は `messages_total`・`messages` を足し、`total`・`hands` は GitHub の手だけになった。一意の ID に種類 `owner_message` を足した。表の出力に列 `owner messages (apart)` を足した。 |

## 規則の版の履歴

| 規則の版 | 変え |
|----------|------|
| 1 | 最初の版(版 2 の出力で番号を付けた。`count_hands()` の規則は版 1 の出力のときと同じ)。 |
| 2 | 承認とマージを 300 秒でまとめる窓をやめ、GitHub に残る操作を 1 つずつ 1 手と数える。同じ入力でも、300 秒の内に承認とマージが続けば版 1 の 1 手が 2 手になる。受け箱の指示・AI 操作の除き方は替えず。 |
| 3 | 受け箱の殿の側の文を手から外し、別の欄 `owner_messages` で数える。手は「殿の名で GitHub に残る書きの操作」だけで、`approved` のラベル・PR の承認・マージ・push・承認でない review・マージなしの close の全てを 1 つずつ数える(`approved`・承認・マージは常の道の例)。同じ入力から、受け箱の文が手の数に入っていた版 2 より少ない数が出る。文の分類・数え方は版 2 のまま。(「GitHub に残る操作(approved のラベル・PR の承認・マージ)」の括弧が例とも限りとも読めたので、合否が甘くならぬ側=全ての書きの操作を数える側を採った。) |
| 4 | PR のマージの後に押された review(承認も承認でない review も。その PR の `merged_at` より後の `submitted_at`)を手に数えず、`hands.after_merge` に 1 件ずつ並べる。マージされておらぬ PR の review と、マージの前(刻ちょうどを含む)の review は今までどおり手。同じ入力から、マージ後の押し直しが手に入っていた版 3 より少ない数が出る。AI 操作の記録の突き合わせは変えず(マージ後の review にも先に当たり、当たれば `excluded_as_ai`)。出力には項目 `hands.after_merge`・`--count-hands` の `after_merge` を足した(`schema_version` は 4 のまま)。(実例: peak-sim PR #72 は 08:34:00 のマージの後 08:34:32 にもう 1 つ Approve があり、版 3 では 4 手、版 4 では 3 手と別の欄の 1 件。) |
