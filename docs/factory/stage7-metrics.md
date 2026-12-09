# 計測の出力(stage7-metrics)の書式と着手の記録

契約(製品の issue)ごとの計測 `scripts/factory/stage7-metrics` の JSON の書式と、版の決まり、契約の着手の時に残す記録(`assign-contract` が書く)を定める。改善の前後を比べる集計の道具が、どの版の道具で測ったかを機械で読めるようにするのが目的。

- 呼び方: `stage7-metrics --project <製品 id> [--ledger <file>] [--json] [--now <ISO>] <issue 番号>...` / `stage7-metrics --count-hands <input.json>`
- 読むだけ(GitHub は GET のみ・ローカルの記録は読むだけ)。書くのは `assign-contract` が着手の時に残す記録だけで、置き場は git で追わぬ `queue/factory_starts/`。

## 版(`schema_version`)

`--json` の出力と `--count-hands` の出力は、どちらも最初の項目が `schema_version`(整数・1 から)。表の出力には版を出さぬ(表は人が読む物で、機械が読むのは JSON)。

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

## 値が取れぬ時の形

次の 2 つの字を使い分ける。どちらも 0 や空の字では埋めぬ。

| 字 | どこで | 意味 |
|----|--------|------|
| `"?"` | `hands`・`reviews`・`launches` の `value`(と、各行の取れぬ欄) | 記録が足らず、値を出せぬ。何の記録が足らぬかは同じ塊の `missing` に書く。 |
| `"不明"` | `start`(着手の記録)の値 | 読めなんだ値。読めなんだ訳は `why`(その値の隣)か `missing` に書く。 |

## 出力の全項目(版 1)

### 頭

| 項目 | 型 | 意味 |
|------|----|------|
| `schema_version` | 整数 | この書式の版(1)。最初の項目。 |
| `project` | 文字 | 製品 id(登録簿の id)。 |
| `repository` | 文字 | `owner/repo`。 |
| `measured_at` | 文字 | 測った刻(ISO 8601・+09:00)。`--now` を渡せばその刻。 |
| `ledger` | 文字・null | `--ledger` に渡した file の路。渡さねば null。 |
| `contracts` | 列 | 契約ごとの塊(下)。issue 番号を渡した順。 |

`--count-hands` の出力は `schema_version`・`total`・`hands`・`not_counted`・`boundary` だけ(`hands` の塊と同じ意味)。

### 契約の塊(`contracts[]`)

| 項目 | 型 | 意味 |
|------|----|------|
| `issue` | 整数 | 契約の issue 番号。 |
| `title` | 文字 | issue の題。 |
| `pulls` | 整数の列 | その契約の枝(`ctr-<issue>-*`)の pull request の番号。 |
| `hands` | 塊 | 1 手数(製品の持ち主の側が手を動かした回数)。 |
| `duration` | 塊 | 2 所要の時(issue を作ってから pull request のマージまで)。 |
| `reviews` | 塊 | 3 AI レビューの回ごとの判じ。 |
| `launches` | 塊 | 4 審の起動の回数。 |
| `start` | 塊 | 5 着手の記録(下の節)。版 1 で足した。 |
| `notes` | 文字の列 | 補足(pull request の本文が `Closes #n` と言わぬ等)。 |

### `hands`

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 整数・`"?"` | 手の数。記録が足らねば `"?"`。 |
| `total` | 整数 | 数え方の規則で数えた手の数(分かった分)。 |
| `github_only` | 整数 | そのうち GitHub で見えた手の数(下限)。 |
| `counted_so_far` | 整数 | `value` が `"?"` の時の、ここまでに数えた数。 |
| `hands[]` | 列 | 数えた手。`at`(刻・文字か null)・`kind`・`source`(`github` か `message`)・`ref`。 |
| `not_counted[]` | 列 | 数えなんだ連絡。`ref`・`why`。 |
| `boundary[]` | 列 | 境の連絡(数えぬ・載せる)。`ref`・`note`。 |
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

`value[]` の各行: `pr`(整数)・`round`(整数・`"?"`)・`at`(刻)・`verdict`(`pass` ほか・取れねば `"?"`)・`outcome`(`posted` ほか)・`source`(何から読んだか)・`by`(状態を付けた者・無ければ null)・`afterwards`(その判じのあとの事の読み。記録が示すのは事で、判じの正否ではない)。

### `launches`

| 項目 | 型 | 意味 |
|------|----|------|
| `value` | 整数・`"?"` | 審の起動の回数。起動の log が欠ける pull request があれば `"?"`。 |
| `counted_so_far` | 整数 | ここまでに数えた回数(`"?"` の時は下限)。 |
| `logs` | 文字の列 | 数えた log の file 名(`logs/review/` の下)。 |
| `missing` | 文字の列 | `"?"` の訳。 |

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
