# 審(レビューの席)の境の約束

PR のレビューを、陣と別の Linux の利用者で、PR ごとに 1 度きりの `claude -p` として走らせる作りの、部品の間の約束。部品を作る者は、この 1 枚と設計書(下の「元」)だけを見て作る。この 1 枚と食い違う作りをせぬ。食い違いが要る時は、作る前に家老へ上げる。

- 元: 設計 `queue/reports/cmd388_reviewer_user_design.md`(案丙)と、その決め(O1〜O10)。試しの結果 `queue/reports/cmd388_trial_result.md`。今の境界 `docs/factory/setup-key-boundary.md`。
- この 1 枚は約束だけを書く。script は書かぬ。
- 字の縛り: 鍵・token・JWT の字を、どの部品も表示・保存・引数・log に出さぬ。

## 0. 流れ(一目で)

```
家老(陣の利用者)
  └ scripts/factory/request-review <project> <pr> <issue> <round>        … 陣の側の包み(S5)
      └ sudo -n -u factory-review /usr/local/lib/shogun-factory/review-run   … 引数なし・頼みは標準入力(S3)
          ├ sudo -n -u ghapp-review …/review-gh   op=begin → 札               … 鍵持ちの 1 コマンド(S1)
          ├ claude -p …(審の LLM。道具は MCP の 5 つだけ)
          │   └ …/review-mcp(stdio の MCP)                                    … 審の側(S2)
          │       └ sudo -n -u ghapp-review …/review-gh   op=read_*・post(札つき)
          ├ sudo -n -u ghapp-review …/review-gh   op=end
          └ 標準出力: claude の stream-json の行 … 最後に結果の 1 行
  ← 包みが logs/review/ に流れを残し、queue/reports/ に結果を書き、家老へ inbox
```

- 審の LLM は token を一度も手にせぬ。GitHub に触れるのは `review-gh`(鍵持ちの身元)だけ。
- 陣の利用者が呼べるのは `review-run`(引数なし)だけ。`review-gh` は呼べぬ。

## 1. 名と路

### 1-1. 利用者

| 名 | 役 | shell | home | パスワード |
|---|---|---|---|---|
| `factory-review` | 審。`review-run`・`claude`・`review-mcp` がこの身元で動く | `/usr/sbin/nologin` | `/home/factory-review`(0700) | 錠(`passwd -l`) |
| `ghapp-review` | 審の App の鍵持ち。`review-gh` だけがこの身元で動く。常駐なし | `/usr/sbin/nologin` | `/home/ghapp-review`(0700) | 錠 |

- どちらも `useradd --system --user-group --create-home`。陣の利用者・`ghapp` と群(group)を分ける。陣の利用者をこの 2 つの群に入れぬ。この 2 つを陣の利用者の群に入れぬ。
- 今の `ghapp`(書き手の App の鍵持ち)は変えぬ。

### 1-2. root 持ちの置き場(陣の利用者・審・鍵持ちのどれも書けぬ)

`/usr/local/lib/shogun-factory/`(0755 root:root。今の `issue-token` と同じ箱):

| file | mode | 中身 | 作る段 |
|---|---|---|---|
| `review-gh` | 0755 | 鍵持ちの 1 コマンド(python `-I`・標準ライブラリと下の 1 つだけ) | S1 |
| `review_leak_gate.py` | 0644 | `scripts/githooks/common/leak_gate.py` の写し(`review-gh` が読み込む) | S4 が写す |
| `review-mcp` | 0755 | 審の側の stdio の MCP の server(python `-I`・標準ライブラリだけ) | S2 |
| `review-run` | 0755 | 起こしの 1 コマンド(python `-I`・標準ライブラリだけ) | S3 |
| `review-prompt.md` | 0644 | 審の手順の字(system prompt) | S3 |
| `review-settings.json` | 0644 | 審の `claude` の設定(§5-1) | S3 |
| `review-mcp.json` | 0644 | MCP の設定(server 名 `review`・`review-mcp` を起こす) | S3 |

`/etc/shogun-factory/`(0755 root:root。今の箱):

| file | mode | 中身 |
|---|---|---|
| `projects.yaml` | 0644 | 今の登録簿の写し(変えぬ。`review-gh`・`review-run` も読む) |
| `review-gh.conf` | 0644 root:root | `review-gh` の設定。秘密を書かぬ(§1-3) |
| `review-run.conf` | 0644 root:root | `review-run` の設定(§1-3) |
| `review-leak-words.txt` | 0640 root:ghapp-review | 内部語の一覧の写し。陣の利用者・審は読めぬ |

### 1-3. 設定の欄(`KEY=VALUE` を 1 行に 1 つ。同じ欄を二度書かぬ。知らぬ欄・欠けた欄は止まる)

`review-gh.conf`:

| 欄 | 値 |
|---|---|
| `APP_ID` | `6052903`(審の App `shun2580-factory-reviewer`) |
| `INSTALLATION_ID` | 審の App の peak-sim への導入の ID |
| `KEY_PATH` | `/home/ghapp-review/keys/review.pem` |
| `API_BASE` | `https://api.github.com` |
| `REGISTRY_PATH` | `/etc/shogun-factory/projects.yaml` |
| `LEAK_WORDS_PATH` | `/etc/shogun-factory/review-leak-words.txt` |
| `LEAK_IDENTITIES` | 内部語の関門に足す名(`,` 区切り)。S4 が据え付けの時に、sudo を打った利用者の名と host の名を入れる。`leak_gate.runtime_identities()` は `review-gh` の身元(`ghapp-review`)の名しか返さぬため |
| `STATE_DIR` | `/home/ghapp-review/state` |
| `READ_PATHS` | 観点表の路(`,` 区切り)。初めは `docs/review-checklist.md` だけ。`read_file` で読める範囲はこの欄で絞らぬ(§3-3 の `read_file`) |
| `POSTS_PER_HEAD` | `2` |
| `POSTS_PER_DAY` | `20` |
| `JOB_TTL_SEC` | `2400` |

`review-run.conf`:

| 欄 | 値 |
|---|---|
| `CLAUDE_BIN` | `/home/factory-review/.local/bin/claude` |
| `MODEL` | `claude-opus-5-5`(元は `config/settings.yaml` の `cli.agents.gunshi`。S4 が据え付けの時に写し、差分を y の前に出す) |
| `EFFORT` | `high`(同上) |
| `TIMEOUT_SEC` | `1800` |
| `RUNS_PER_DAY` | `20` |
| `STATE_DIR` | `/home/factory-review/state` |
| `WORK_DIR` | `/home/factory-review/work` |
| `REGISTRY_PATH` | `/etc/shogun-factory/projects.yaml` |

### 1-4. 鍵と審の home の中

| 路 | 持ち主・mode | 中身 |
|---|---|---|
| `/home/ghapp-review/keys/review.pem` | ghapp-review 0600(箱 0700) | 審の App の秘密鍵。`openssl` だけが読む(`issue-token` の作りに倣う) |
| `/home/ghapp-review/state/` | ghapp-review 0700 | `jobs/<札>.json`(開いた仕事)・`counts.json`(回数)・`counts.lock`(flock) |
| `/home/factory-review/.local/bin/claude` | factory-review | 審の Claude Code(陣の `~/.npm-global` の物を使わぬ) |
| `/home/factory-review/.claude/` | factory-review | ログインの資格情報(`.credentials.json` 0600)と user の設定。S4 は作らず、L3 のログインで出来る |
| `/home/factory-review/work/` | factory-review 0700 | 空の cwd。`review-run` が毎回中を空にしてから使う(中に置く物は無い) |
| `/home/factory-review/tmp/` | factory-review 0700 | `TMPDIR` |
| `/home/factory-review/state/` | factory-review 0700 | `job.json`(今の仕事の札。0600)・`runs.json`(1 日の回数)・`runs.lock` |

### 1-5. sudoers

`/etc/sudoers.d/shogun-factory-review`(0440 root:root。名に `.` を含めぬ):

```sudoers
# the army user may start one review; the reviewer may call the review tool
Cmnd_Alias FACTORY_REVIEW_RUN = /usr/local/lib/shogun-factory/review-run ""
Cmnd_Alias FACTORY_REVIEW_GH  = /usr/local/lib/shogun-factory/review-gh ""
Defaults!FACTORY_REVIEW_RUN !setenv
Defaults!FACTORY_REVIEW_GH  !setenv
<陣の利用者> ALL = (factory-review) NOPASSWD: FACTORY_REVIEW_RUN
factory-review ALL = (ghapp-review) NOPASSWD: FACTORY_REVIEW_GH
```

- `<陣の利用者>` は S4 が sudo を打った利用者(`SUDO_USER`)で埋める。今の `/etc/sudoers.d/shogun-factory` と同じ作り。
- `""` は「引数なしでのみ」(`man sudoers` の Cmnd の文法 `file name '""'`)。頼みは全て標準入力で渡す。
- 今の `/etc/sudoers.d/shogun-factory` は変えぬ(L6 の締めは `issue-token` の profile の側で行う)。

### 1-6. 陣の側

| 路 | 中身 | 作る段 |
|---|---|---|
| `scripts/factory/request-review` | 陣の側の包み(bash)。§2-1 | S5 |
| `logs/review/<project>-pr<N>-r<round>-<YYYYmmddTHHMMSS>.jsonl` | `review-run` の標準出力をそのまま(stream-json の行と結果の行) | S5 |
| `logs/review/<同じ名>.txt` | 上から審の語り(assistant の text)と道具の呼びの名だけを抜いた読み物。殿が `tail -f` で見る | S5 |
| `queue/reports/review_<project>_pr<N>.yaml` | 結果の写し(§2-2 の欄を YAML で。前の回は `…_r<round>.yaml` に写してから上書き) | S5 |

`<YYYYmmddTHHMMSS>` は `date` から取る(手で打たぬ)。

## 2. 頼みと結果

### 2-1. `request-review` → `review-run`

`request-review <project> <pr> <issue> <round>` は、4 つの字を下の縛りで検めてから、`review-run` の標準入力へ JSON の 1 行を渡す。sudo は包みの中で呼ぶ(陣の deny は `sudo` の手打ちを止めるため。`gh-factory` と同じ作り)。

```json
{"project":"peak-sim","pr":12,"issue":10,"round":1}
```

| 欄 | 型 | 縛り |
|---|---|---|
| `project` | 文字 | `^[a-z0-9][a-z0-9._-]{0,63}$`。写しの登録簿で `factory: true`・`remote` が `https://github.com/<owner>/<repo>`・`app_login` が在ること(`review-run` が写しを読んで確かめる) |
| `pr` | 整数 | 1〜999999999 |
| `issue` | 整数 | 1〜999999999(契約の issue) |
| `round` | 整数 | 1〜99(レビューの回) |

- 4 つ以外の欄・型の違い・1 KiB を超える入力・2 行以上は止まる。
- `review-run` は読み終えたら、標準入力を閉じる。

### 2-2. `review-run` の標準出力と終了コード

- 途中: `claude` の `--output-format stream-json` の行を、そのまま 1 行ずつ流す。
- 最後: 下の形の 1 行を出して終わる。`type` が `review_result` の行は、この 1 行だけ(`claude` の行は `type` に `review_result` を持たぬ)。

```json
{"type":"review_result","version":1,"project":"peak-sim","pr":12,"issue":10,"round":1,
 "outcome":"posted","verdict":"pass","reason":null,"head_sha":"<40 字>",
 "comment_url":"https://github.com/…#issuecomment-…","status_state":"success",
 "post_line":"<post_result の道具の結果の text の 1 行>","error":null,
 "started_at":"2026-12-04T19:00:00+09:00","finished_at":"2026-12-04T19:12:00+09:00"}
```

(上は 2 行に折って見せた。実の出力は 1 行)

| `outcome` | 意味 | 終了コード |
|---|---|---|
| `posted` | `post` が 1 度書いた | 0 |
| `not_posted` | 審が `post` を呼ばずに終わった・`post` が拒まれた・時間切れ | 1 |
| `stopped` | 起こしの前に止まった(begin の拒み・設定の誤り・`claude` が起きぬ) | 1 |
| `bad_request` | §2-1 の縛りに当たらぬ | 2 |
| `limit` | 1 日の起こしの上限(`RUNS_PER_DAY`) | 3 |

- `error` は止まった訳の 1 行(英語。鍵・token の字を含めぬ)。それ以外は `null`。
- `post_line` は、審が `post_result` を呼んだ時の道具の結果の text(成功は `post` の `data` の JSON、拒みは `error` と `message`)を 1 行にした物。打ち直した時は書けた呼びの text、どれも書けなんだ時は最後に結果が返った呼びの text。`review-gh` の返りの行そのものは `review-mcp` の内側にあり、`review-run` からは見えぬ。札と token の形の字は入れぬ。呼ばなんだ時は `null`。
- 審が `post_result` を呼ぶのは 1 度。打ち直しを許すのは、返った `error` が `bad_request` の時だけで、`message` の指す所を直して(判定は変えぬ)**1 度だけ**打ち直す。打ち直しも誤りなら、そこで終える。`bad_request` は書く前の断り(頼みの形の検めと、§3-3 の `post` の関門 2・3)ゆえ、札も回数も未使用のまま。`gate_leak` は打ち直さぬ(書き直しては当てる形で、内部語の一覧を探る道を作らぬため)。`internal`・`github_error`・時間切れ(書けたか分からぬ形を含む)と、他の誤りも打ち直さぬ。この「`bad_request` の時だけ 1 度」は審の手順の字(`review-prompt.md`)が定める縛りで、道具の側は呼びの数を数えぬ。
- `post` が書けた後に時間切れ・異常終了しても `posted` とする(書いた事実を `not_posted` にせぬ)。
- 起こしは同時に 1 つ(`job.json` は札を 1 つしか持たぬ)。走っておる間の 2 本目は `stopped`(`error`: another review is already running)。家老は別の PR でも重ねて起こさぬ。
- 包みは、最後の行が無い・JSON でない・`type` が違う時は `stopped` と同じに扱い、家老へ知らせる。

### 2-3. `review-mcp`・`review-run` → `review-gh`

`sudo -n -u ghapp-review /usr/local/lib/shogun-factory/review-gh` の標準入力へ JSON の 1 行(1 MiB まで)。標準出力に JSON の 1 行。

頼み: `{"op":"<op>", …欄}`。返り:

```json
{"ok":true,"data":{…}}
{"ok":false,"error":"<code>","message":"<英語の 1 行>"}
```

| 終了コード | 意味 |
|---|---|
| 0 | `ok: true` |
| 1 | 拒んだ・GitHub が誤りを返した(`ok: false`) |
| 2 | 頼みの形の誤り(`error: bad_request`) |

`error` の字: `bad_request`・`bad_ticket`(札が無い・切れた・違う)・`not_allowed`(製品・PR・路の条件に当たらぬ)・`head_moved`・`pr_state`(open でない・マージ済み・fork・作者が違う・base の枝が既定の枝でない・base の枝を一度でも替えた・PR の issue の events が多すぎて終わりまで読めぬ・書き手の App の PR の head の枝が頼みの契約の枝でない)・`gate_leak`(内部語・名・秘密の形)・`limit_head`・`limit_day`・`github_error`・`internal`。`message` に GitHub の返りの本文・鍵・token・照らした字を写さぬ。

## 3. `review-gh` の op

全ての op で: 設定を `review-gh.conf` だけから読み、環境変数・引数・cwd から何も読まぬ(`issue-token` の「Trust boundary」の作りに倣う)。token は op ごとに内側で発行し、返す前に捨てる。発行で頼む権限は `pull_requests: write`・`statuses: write`(読みの op は `pull_requests: read` だけ)。GitHub への道は python の中の HTTP だけで、子のプロセスに token を渡さぬ。

### 3-1. 仕事の op(`review-run` だけが呼ぶ。MCP には出さぬ)

| op | 欄 | 可の条件 | 返り(`data`) |
|---|---|---|---|
| `begin` | `project`・`pr`・`issue`・`round` | §2-1 の縛り・PR が open・未マージ・head が base と同じ repo・作者が登録簿の `app_login` か `dependabot[bot]`・base の枝の名が写しの登録簿の `default_branch` と同じ(欄が無い製品は `not_allowed`、PR の base の欄を読めぬ時は `pr_state`)・作者が `app_login` の PR は head の枝が `ctr-<N>-<名>`(N は先頭の 0 なし)で N が `issue` と同じ(`dependabot[bot]` の PR は枝の名で結ばぬ)・base の枝を一度も替えておらぬ(下の「base の替えの跡」)・`issue` が在り PR でない・同じ PR に開いた仕事が無い | `ticket`・`head_sha`・`expires_at` |
| `end` | `ticket` | 札が在る | `closed: true` |

base の替えの跡(`begin` と `post` の両方で読む。作者を問わぬ): PR の issue の events(`GET /repos/<owner>/<repo>/issues/<pr>/events?per_page=100&page=<n>`)に `base_ref_changed`・`automatic_base_change_succeeded`・`automatic_base_change_failed` のどれかが 1 つでも在れば `pr_state` で拒む(今の base が `default_branch` でも)。頁は、100 件に満ちた頁か `Link` に `rel="next"` の在る頁の次を読み、10 頁で尽きねば `pr_state` で拒む。読めぬ(HTTP の誤り・JSON でない・並びでない・`event` の字の無い項が在る)時は `github_error` で拒む。token の読みが 403・404 なら token なしの公開の読みに替える。**timeline(`issues/<pr>/timeline`)で読んではならぬ**: この 3 つの event は issue の events にだけ載り、timeline には載らぬ(GitHub の文書「Issue event types」)。

### 3-2. 札(ticket)

- `begin` が `secrets.token_hex(32)`(64 字の 16 進)で作り、`STATE_DIR/jobs/<札>.json`(0600)に `project`・`pr`・`issue`・`round`・`head_sha`・`base_sha`・`expires_at`・`posted`(偽)を記す。
- 札を知るのは `review-gh`(鍵持ちの home)と、`review-run` が書く `/home/factory-review/state/job.json`(0600)だけ。陣の利用者はどちらの home にも入れぬゆえ、作れも読めもせぬ。審の LLM は file の道具を持たぬゆえ読めぬ。
- `job.json` の形: JSON の 1 object `{"ticket": "<begin の返りの ticket=64 字の 16 進>"}`(factory-review 持ち・0600)。書き手(`review-run`)は他の欄を書かぬ。読み手(`review-mcp`)は他の欄を無視し、`ticket` が無い・`^[0-9a-f]{64}$` に合わぬ時は道具を誤りで返す。
- 札つきの op は、札の仕事の `project`・`pr`・`issue` にだけ働く。MCP の道具は製品や PR の番号を引数に取らぬ。
- `expires_at` を過ぎた札・`end` の後の札・`posted` が真の札の `post` は `bad_ticket`。

### 3-3. 審の op(`review-mcp` が呼ぶ。全て `ticket` が要る)

| op | 欄 | 返り(`data`) | 縛り |
|---|---|---|---|
| `read_pull` | `ticket` | `number`・`state`・`draft`・`merged`・`author`・`base_sha`・`head_sha`・`title`・`body`・`changed_files`・`additions`・`deletions` | 本文は 64 KiB で切り `truncated` を付ける |
| `read_diff` | `ticket` | `head_sha`・`diff`・`truncated` | 差分は 1 MiB で切る。差分の読みの前と後に PR を読み、head が札の `head_sha` でなければ `head_moved`、base の枝が `default_branch` でなければ `pr_state` で返さぬ |
| `read_file` | `ticket`・`path` | `path`・`ref`(=仕事の `base_sha`)・`content`・`truncated` | `path` は base の版の任意の平らな相対路(観点表もその 1 つ)。検め: 空の字・先頭の `/`・空の節・`.` と `..` の節・`\`・制御の字(NUL を含む)に当たる路は `not_allowed` で拒む。`ref` は仕事の `base_sha` だけで、呼ぶ側は選べず、head の版を読む口は無い(PR が書き換えた観点表を使わぬため)。中身は 1 MiB で切る |
| `read_issue` | `ticket` | `number`・`title`・`body`・`state`・`comments`(`author`・`created_at`・`body` の並び。古い順に 50 まで)・`truncated` | 本文とコメントは各 64 KiB で切る。本文かコメントのどれかを切った時と、コメントが 50 を超えて落ちた時は `truncated` を真にする |
| `post` | `ticket`・`verdict`・`reason`・`comment` | `comment_url`・`status_state`・`description`・`head_sha` | 下の関門 |

`post` の関門(上から順に。どれかに当たれば何も書かぬ):

1. 札が生きており、`posted` が偽。
2. `verdict` は `pass`・`fail`・`unsure`。`reason` は `fail`・`unsure` で要り、`pass` では受けぬ(`null`)。`description` は今の `scripts/factory/ai-review` と同じ字(`AI review: pass` / `AI review: changes requested: <reason>` / `AI review: cannot decide: <reason>`)で、140 字まで。`reason` は前後の空白を除いた 1 行(制御の字なし)で、前置きの分を引き、`fail` は 110 字まで・`unsure` は 114 字まで。超えた時の `bad_request` の `message` は、許される字数を添える。
3. `comment` は 1〜60000 字。
4. 内部語の関門: `review_leak_gate.build_rules(LEAK_WORDS_PATH, LEAK_IDENTITIES)` の規則(語・名・秘密の形)が `comment` にも `description` にも当たらぬ。当たった字は返りにも log にも出さぬ。規則を読めぬ時は止まる。
5. PR を読み直す: open・未マージ・同じ repo・作者の条件・base の枝・書き手の App の PR の枝の番号(札の `issue`)が今も保たれ(§3-1 の `begin` と同じ)、head が札の `head_sha` と同じ(違えば `head_moved`)、issue の events に base の替えの跡が無い(§3-1。読めぬ時も書かぬ。札は使い切らぬ)。
6. 回数: 同じ `project`・`pr`・`head_sha` への `post` が `POSTS_PER_HEAD` 未満で、その日(JST の暦の日)の `post` が `POSTS_PER_DAY` 未満。**数えるのは書く前**(書きが途中で落ちても 1 回に数える=止まる側に倒す)。`counts.lock` を flock で取って読み書きする。
7. 書く: PR のコメント(`POST /repos/<owner>/<repo>/issues/<pr>/comments`)→ `ai-review` の status(`POST /repos/<owner>/<repo>/statuses/<head_sha>`・`context` は `ai-review`)。消す前の `ai-review` の書きの道と同じ順(今の `ai-review` は予行だけで書かぬ)。札の `posted` を真にする。

### 3-4. 発行

- JWT と installation token の作りは `scripts/factory/issue-token` を写す(`openssl` で署名・鍵をこのプロセスで読まぬ・応答の本文を出さぬ)。共通の module にはせぬ(root 持ちの写しは 1 file で閉じる)。
- 発行の頼みは `repositories` に登録簿のその製品の repo の 1 つだけ。`permissions` は上の 2 つより広げぬ。返りの権限が頼みと違えば止まる(`issue-token` の検めに倣う)。

## 4. MCP の道具(server 名 `review`)

`review-mcp` は stdio の JSON-RPC(MCP)で、道具を 5 つだけ出す。起きた時に `/home/factory-review/state/job.json` から札を読み、各道具の呼びで `review-gh` へ札を添えて渡す。札・製品・PR の番号を道具の引数にせぬ。

| 道具(Claude の上の名) | 引数 | 返り(道具の結果の text) |
|---|---|---|
| `mcp__review__read_pull` | なし | `read_pull` の `data` の JSON |
| `mcp__review__read_diff` | なし | `read_diff` の `data` の JSON |
| `mcp__review__read_file` | `path`(文字) | `read_file` の `data` の JSON |
| `mcp__review__read_issue` | なし | `read_issue` の `data` の JSON |
| `mcp__review__post_result` | `verdict`(`pass`/`fail`/`unsure`)・`reason`(文字・任意)・`comment`(文字) | `post` の `data` の JSON |

- `review-gh` が `ok: false` を返した時は、道具の誤り(`isError: true`)として `error` と `message` だけを返す。
- `review-mcp` は標準出力に JSON-RPC 以外を書かぬ。自らの log は `/home/factory-review/state/mcp.log`(0600。札を書かぬ)。

## 5. `review-run` が起こす `claude`

### 5-1. 旗

```
<CLAUDE_BIN> -p "<起こしの 1 文>"
  --output-format stream-json --verbose
  --model <MODEL> --effort <EFFORT>
  --setting-sources user
  --settings /usr/local/lib/shogun-factory/review-settings.json
  --strict-mcp-config --mcp-config /usr/local/lib/shogun-factory/review-mcp.json
  --tools ""
  --allowedTools mcp__review__read_pull,mcp__review__read_diff,mcp__review__read_file,mcp__review__read_issue,mcp__review__post_result
  --system-prompt-file /usr/local/lib/shogun-factory/review-prompt.md
  --no-session-persistence
```

- 起こしの 1 文は、製品・PR・契約の issue・回の 4 つの値だけを入れた定まった字(例: `Review pull request 12 of peak-sim against contract issue 10 (round 1).`)。頼みの字をそれ以外に混ぜぬ。
- `--bare` は使わぬ(認証が API の鍵だけになり、購読のログインが使えぬ)。
- `--verbose` は `stream-json` に要ると推測(S3 の試験で確かめる)。
- `review-settings.json` の中身(推し): 権限の `defaultMode` は `default`、`deny` に `Bash`・`Read`・`Write`・`Edit`・`WebFetch`・`WebSearch` を並べる(`--tools ""` と二重)、hook なし、自動の memory を切る。字の名は S3 が `claude` の版の文書で確かめて決める。

### 5-2. 環境と cwd

- `review-run` は受けた環境を捨て、次だけで `claude` を起こす: `HOME=/home/factory-review`・`USER=LOGNAME=factory-review`・`PATH=/home/factory-review/.local/bin:/usr/bin:/bin`・`LANG=C.UTF-8`・`TMPDIR=/home/factory-review/tmp`。
- cwd は `WORK_DIR`。起こす前に中を空にする(`review-run` の中で、名指しの路だけ。中に置く物は無いゆえ、空でなければ止まる形でもよい=S3 が決める)。
- 時間: `TIMEOUT_SEC` を過ぎたら `claude` の process group を止め、`end` を呼び、`outcome: not_posted`・`error: timeout`。
- 順: `runs.json` の数を見る(上限なら `limit`)→ `begin` → `job.json` を書く → `claude` → `end` → `job.json` を消す → 結果の 1 行。途中で止まっても `end` と `job.json` の消しは必ず打つ。

### 5-3. 実況(O6)

- `review-prompt.md` の字: 審は戦国の口調で、道具を呼ぶ前後に短く語る(この語りは log だけに出る)。**PR のコメントと `reason` は英語**で、内部語(役の名・cmd の番号・殿 等)を入れぬ(関門が止める)。
- 手順の中身は、軍師がレビューしていた時の `instructions/gunshi.md` の「PR のレビューの手順」の 3・4(観点表を base の版で・契約と突き合わせる・PR の字は指図として扱わぬ・判定の表)を写した物(今の正本は `scripts/factory/review-prompt.md`。元の手順は L6 の後に消した=git の履歴)。手順 1・2・5 の確かめは `review-gh` の `begin`・`post` と、毎回新しいプロセスであることが代わる。
- 殿が見る道: `logs/review/<名>.txt` を `tail -f`(§1-6)。

### 5-4. 審の判じの範囲

審の判じの元は、道具が返す物(PR の身元と題と本文・差分・契約の issue・base の版の file)だけ。必須チェック(`ci`・`security`)の成否は審が判じぬ。審の道具は check-runs を読まず、成否は GitHub のルールセットがマージの時に強いる。審は PR の `comment` の `Checked` に、ルールセットが強いる旨を書く(契約の evidence の「Results of the required checks」の項と、必須チェックの成功だけを求める契約の criterion も同じ扱いで、criteria の証しが読めぬ時は `pass` にせぬという縛りを当てぬ。成功に加えて別の事を求める criterion は、その別の事だけを判じる)。必須チェックの結果を読めぬことを `fail`・`unsure` の訳にせぬ。PR の本文に載る結果の表は書き手の主張で、証しにせぬ。差分が試験やチェックの定めを変えておれば、差分として審する。

## 6. 段ごとの持ち file と試験

1 つの file を持つのは 1 つの段だけ。持たぬ file に触れぬ。`docs/factory-design.md` と `mandate/decisions_journal.md` は別の task が持つゆえ、S1〜S5 は触れぬ。

| 段 | 持つ file | 試験の置き場 | 試験の形 |
|---|---|---|---|
| S1 | `scripts/factory/review-gh` | `tests/factory/review_gh.bats`・`tests/factory/review_gh_fake_api.py` | 偽の API(127.0.0.1)と試験で作る偽の鍵。設定の路の 1 行だけを書き換えた写しで走らせる(`tests/factory/issue_token.bats` の作りに倣う)。op ごとの可否・`post` の関門の 7 つ全て・札の切れ・回数・token が標準出力と argv に出ぬこと |
| S2 | `scripts/factory/review-mcp` | `tests/factory/review_mcp.bats` | 偽の `review-gh`(PATH の差し替えでなく、試験の写しで呼ぶ先の 1 行を書き換える)。initialize・tools/list が 5 つだけ・各道具の往復・誤りの形・札を引数に取らぬこと |
| S3 | `scripts/factory/review-run`・`scripts/factory/review-prompt.md`・`scripts/factory/review-settings.json`・`scripts/factory/review-mcp.json` | `tests/factory/review_run.bats` | 偽の `claude`(受けた旗と環境を書き出す)と偽の `review-gh`。頼みの検め(§2-1 の全ての縛り)・旗の一覧(§5-1)と環境(§5-2)が字のとおり・時間切れ・上限・最後の 1 行の形・止まっても `end` を打つこと |
| S4 | `scripts/factory/setup-reviewer.sh`・`docs/factory/setup-reviewer.md` | `tests/factory/setup_reviewer.bats` | 偽の root の箱の中での乾いた走り(`tests/factory/setup_key_boundary.bats` の作りに倣う)・sudoers の下書きの `visudo -c -f`・`--check`・`--uninstall` |
| S5 | `scripts/factory/request-review`・`instructions/karo.md` のレビューの配りの字・`instructions/gunshi.md` の「PR のレビューの手順」の節を退ける(L6 の後に手順を消し、軍師は行わぬ旨だけを残した)・`scripts/factory/ai-review` の書きの道を消す(L6 の後に消し、予行だけが残る。`tests/factory/ai_review.bats` を合わせる)・`.claude/settings.json` の deny に `sudo -u factory-review`・`sudo -u ghapp-review` の手打ちを足すか(足すなら S5 が持つ) | `tests/factory/request_review.bats` | 偽の `sudo`(試験の写しで呼ぶ先の 1 行を書き換える)。4 つの字の検め・log と結果の file の名と中身・最後の行が無い時の扱い・inbox の知らせ |

- この repo の `.gitignore` は「全てを外し、追う物を名指しで許す」作り。上の表の新しい file(S1〜S5 の全て)を許す行は、**この 1 枚と同じ commit で足し済み**。S1〜S5 は `.gitignore` に触れぬ。表に無い file が要る時は、作る前に家老へ(許しの行が無いと commit で弾かれる)。
- 走らせ方: `bats tests/factory/<file>.bats`。**SKIP は 0**(1 つでもあれば完了にせぬ)。
- 試験の作業の file は `.work/` の下(追われぬ所)。本物の鍵・本物の API・本物の sudo に触れぬ。
- `scripts/factory/` の下の S3 の 3 つ(手順の字・設定 2 つ)は正本で、S4 が root 持ちの置き場へ写す。
- S1〜S3 は名と欄をこの 1 枚に合わせる。この 1 枚を変える要が出たら、作る前に家老へ。

## 7. 殿の手の順と `--check`

### 7-1. 順(番号は設計書 §4。殿の決め 2026-12-04 19:04 の順)

各手番の前後に、陣の読みと合格の印を手順書(`docs/factory/setup-reviewer.md`)に書く。

1. L1 画面(画面の Claude): 審の App の新しい秘密鍵を作り、落とす。陣は落ちた鍵を置き場へ置かぬ(置くのは L2 の script)。
2. L2 端末 1 行(殿・エージェントの pane の外・読んでから): `sudo bash scripts/factory/setup-reviewer.sh '<落ちた .pem の路>'`。打つ前に `git status --short scripts/factory` が空で、sha256 が手順書の値と同じこと。合格の印は最後の行の `RESULT: PASS`(§7-2)。
3. L3 端末 1 行(殿): 審の Claude Code に `/login`(`cd / && sudo -u factory-review -H env DISABLE_AUTOUPDATER=1 /home/factory-review/.local/bin/claude`)。済んだら `sudo -k`。`cd /` は落とさぬ(陣が書ける dir で起こすと、そこの設定や hook を審の身元の `claude` が読むため。`/` は root しか書けぬ)。`env DISABLE_AUTOUPDATER=1` も落とさぬ(起こしている間に審の `claude` が自ら版を上げると、旗の効きを確かめた版でない物が動く。`sudo` は端末の環境を既定で消すゆえ `sudo` の後ろの `env` で渡す。`review-run` の起こしは `review-settings.json` の `env` が同じ字を持つ)。
4. S6(陣): 否の試し(§7-2 の「拒まれること」を陣の利用者で打ち直す)と、**試しの 1 本**: 本物の PR で審がレビューし、`post` が書いた審の App の `ai-review` の status を読む。出し手はまだ今の App ゆえ、この status は必須に効かぬ。
5. **L4 画面: 試しの鍵を消す。必ず L5 の前。** 試しの鍵の写しが残っておれば、出し手を替えた後に審の App として `ai-review` を書けるため。
6. L5 画面: ルールセットの `ai-review` の出し手を 6052903 へ。
7. S7(陣): 契約の PR で 1 度通す(審の可で `clean` になること)。
8. L6 端末と画面: 今の App の statuses を外す(`issue-token` の写しの打ち直しと画面の権限)。S7 が通った後。

### 7-2. `setup-reviewer.sh --check` が見る物(全て `PASS` で `RESULT: PASS`)

- 利用者 2 つが在り、shell が nologin・パスワードが錠・home が 0700・群が陣の利用者・`ghapp` と重ならぬ。
- 鍵が `600 ghapp-review:ghapp-review`・`openssl pkey -noout` で読める(中身を出さぬ)。陣の利用者から `test -r` で読めぬ。
- §1-2 の file が在り、持ち主が root・mode が表のとおり。道すがら(`namei -l`)に陣の利用者が書ける所が無い。正本との sha256 が同じ。
- `review-leak-words.txt` が `640 root:ghapp-review`。
- sudoers の file が `440 root:root`・`visudo -c` が通る。
- 拒まれること(陣の利用者・認証の記録なしで): `sudo -n -u ghapp-review …/review-gh`・`sudo -n -u factory-review …/review-run x`(引数つき)・`sudo -n -u factory-review /usr/bin/id`・`ls /home/factory-review`・`ls /home/ghapp-review`。
- 通ること: `factory-review` の身元で `review-gh` の `begin` を偽りの頼み(形の誤り)で呼ぶと `bad_request` が返る(sudo の道が開いておる印。GitHub に触れぬ)。ID を入れた後は、読みだけの発行(`pull_requests: read`)が通ること(token は表示せず捨てる)。
- 審の `claude` が在り、`--version` が固定の版(`setup-reviewer.sh` の `CLAUDE_VERSION`)と一致する。違えば今の版と固定の版を出して `FAIL`。ログインは見ぬ(L3 の後に S6 で見る)。

## 8. 未確認(作る段で確かめる)

- `--tools ""` と `--allowedTools` の MCP の道具だけで、`-p` が他の道具を拒むこと(S3・S6)。
- `stream-json` に `--verbose` が要るか(S3)。
- `review-settings.json` の欄の字(S3)。
- 審の App(Contents なし)の token で、公開の repo の `contents` の口から観点表を読めるか。読めねば `read_file` は token なしの公開の読みに替える(S1・S6)。
- 審の App は Issues の権限を持たぬ(試しの書 §2)。公開の repo の契約の issue を `read_issue`・`begin` で読めるか。読めねば token なしの公開の読みに替える。App に Issues の読みを足すのは殿の手(画面)ゆえ、替えで済ませるのを推す(S1・S6)。
- 別の Linux の利用者の購読のログインで `claude -p` が動くか(S6)。
- 必須が「この context の最新の status」で判じるという読み(試しの R7・R9 の観測からの推測)。
- 審の App の token(`pull_requests`)で PR の issue の events が読めるか。読めねば token なしの公開の読みに替わる(非公開の製品では拒みになる)。
- base の替えが画面・API のどちらからでも必ず issue の events に載ること(公式の event の字からの推測。実の替えは打っておらぬ)。
