# Escalation Taxonomy

## 用語集

| 用語 | 意味 | 層 | 具体例 |
|---|---|---|---|
| **nudge強度**（インフラ層） | inbox監視daemonが未応答エージェントを起こす際の介入の強さの段階 | システム内部の配送メカニズム | `inbox_watcher.sh`の0-2分=通常nudge/2-4分=Escape×2/4分+=`/clear`強制 |
| **判断エスカレーション**（人間判断層） | エージェントが自律判断を止め、殿の意思決定を仰ぐこと | 人間とのインターフェース | `queue/lord_reports.yaml` の `decision`（dashboard.md の🚨要対応の節は台帳から作る）・`ntfy.sh`通知・Tier2 STOP-AND-REPORT |

この2層は独立した概念であり、「nudge強度が上がる」ことと「殿へ判断エスカレーションする」
ことは連動する場合もあれば（例: auto_heal閾値到達時のntfy）、しない場合もある（例:
`/clear`強制は純粋なnudge強度の最終段階で、殿への相談を伴わない）。既存文書ではこの2つを
同じ「エスカレーション」という語で無自覚に併用しているため、今後の追記では本用語集に従い
明確に書き分ける。

## 判断タクソノミー

「どの分岐が殿の判断を要し、どれが自律進行してよいか」を一枚に統合する（既存の
Forbidden Actions / Destructive Operation Safety / Action Required Rule との対応込み）。

殿の判断を仰ぐのは 6 つだけ（取り返しがつかぬこと／お金とアカウント／守りを緩めること／本名などの公開／何を作るか／殿の手が物理的に要ること。
殿の決め 2026-12-03、正は CLAUDE.md の「殿の判断を仰ぐ 6 つ」）。それ以外は将軍が推しの道で決めて記し、殿は後から覆せる。
迷えば軍師に点検させ、それでも割れた時だけ殿へ上げる。

| # | 分岐の種類 | 現行の扱い | 根拠 | 強制方式 |
|---|---|---|---|---|
| 1 | 破壊的操作 D001-D008（`rm -rf`外部, force push, `git reset --hard`等） | **絶対拒否**（殿判断すら経ない即REFUSE） | CLAUDE.md Destructive Operation Safety Tier1 | LLM自己規律のみ（コード上のガードレールなし＝エージェントの倫理規約に依存） |
| 2 | Tier2 STOP-AND-REPORT（>10ファイル削除・プロジェクト外変更・未知URL・破壊性不明） | 殿へ**要確認**（ただし文言は"notify Karo/Shogun"であり殿到達を明言せず） | CLAUDE.md Destructive Operation Safety Tier2 | LLM自己規律のみ |
| 3 | git push の承認 | **殿の承認のみ**（F007）。例外は 2 つだけ: 本陣の main への push は、軍師の QC が全て PASS の後に家老が `scripts/self_push.sh` で行う（殿の決め 2026-12-03）。製品の契約の枝（ctr）の push は、家老が配る足軽が案Q の形（worktree の ctr の枝→登録簿の HTTPS・App の身元）で行う（殿の決め 2026-12-04。`.github/workflows/` を変える枝は、発行の script の `workflows` の頼みが据わって `setup-key-boundary.sh --check` が PASS の後は同じ案Q の形で押してよい。据わる前は押さぬ。拒まれたら別の道で押さず上げる＝殿の決め 2026-12-07 factory89 ①）。それ以外の push は殿が手元の端末で殿の鍵で行う。フックは`PUSH_APPROVED=1`なしのpushを、登録で許した形を除いて止める（コマンド文字列に前置しても通らない）。エージェントは F007 の push を自己承認できない | `instructions/common/forbidden_actions.md`(F007)・`scripts/pretooluse_git_push_block.sh`・`scripts/self_push.sh` | **資格情報の分離**（境界）＋**コード強制**（PreToolUseフックは『うっかり』を止める事故防止の層。境界ではない） |
| 4 | Redo（足軽の成果物が不十分） | 2回まで自律redo、改善せねば別の足軽へ再割当て（殿へは 6 つに当たる時だけ） | `karo.md:811` | **テキスト規約のみ**（カウンタはコードになし） |
| 5 | 詰まり検知（足軽/軍師無応答） | 自己回復を2回試行、失敗継続は将軍が次の手を決める（process の停止など殿の手が要れば殿へ） | `karo.md:1229`, `karo.md:1247` | **テキスト規約のみ** |
| 6 | 自動蘇生（CLIクラッシュ） | 10分内3回蘇生で殿へntfy | `scripts/inbox_watcher.sh:1360-1420`(`config/settings.yaml`の`auto_heal:`) | **コード強制**（jsonlログ+カウンタ） |
| 7 | OSS PR判断（重大な設計不一致） | 「Shogunへエスカレーション」——**殿ではなくShogunエージェントまで** | `karo.md:1122-1127` | LLM自己規律のみ。Shogunがさらに殿へ上げるかは未規定（曖昧） |
| 8 | スキル化候補 | dashboard記載し、将軍が承認を決める（6 つに当たる時だけ殿へ） | `karo.md:716-721` | テキスト規約 |
| 9 | タスクの人/AI振り分けが曖昧 | 「Ask Lord」 | `shogun.md:212`, `shogun.md:284` | テキスト規約 |
| 10 | バッチ処理①-⑥のbatch1 QCゲート | 「Shogun QC」——殿本人への相談かエージェント内判断か不明記 | CLAUDE.md Batch Processing Protocol | **曖昧**（誰が最終判断者か未定義） |
| 11 | モデル自動更新の適用 | 自動適用はしない（コード自体が存在しない）。適用の判断は 6 つに当たれば殿、当たらねば将軍が決めて記す | `scripts/model_update_check.py:12,197-215` | コード強制（適用経路が物理的に存在しない） |
| 12 | dashboard 🚨要対応の一般カテゴリ | 殿の判断を仰ぐ 6 つに当たる事象を `lord_reports` の `decision` に出す（開き閉じは台帳の `answered_at` が決め、🚨の塊は script が作る。手で項や✅を書かぬ） | CLAUDE.md #7 + `karo.md` の Local additions 14・20 | テキスト規約。**該当基準がCLAUDE.md(抽象的)とkaro.md(具体列挙)とshogun.md(別の具体例)で三重に分散** |
| 13 | Northstar違反の疑い | 軍師が"⚠️ North Star violation"として報告に明記 | `instructions/gunshi.md:155` | テキスト規約（軍師の自己申告のみ） |

## 参照

本ファイルの更新は `docs/loop_engineering_design.md` と `docs/instruction_system_consolidation.md` を一次資料として行うこと。

## リトライ閾値一覧とrationale

| 種別 | 閾値 | 単位 | 導入cmd | rationale |
|---|---|---|---|---|
| nudge強度 | 2分/4分 | 時間ベース | 既存(cmd番号未確認) | 段階的にnudgeを強める設計。一次資料未確認 |
| auto_heal | 3回/10分 | 回数+時間窓 | cmd_052d | 短時間の連続クラッシュのみ異常とみなす設計。時間窓により偶発的な単発クラッシュと区別 |
| redo | 2回 | 累計回数 | cmd_065(起点はcmd_017由来) | 「2回同じ対処で解決しなければ殿へ」という既存運用ルールをコード強制化したもの |
| 詰まり | 2回 | 累計回数 | cmd_065(起点はcmd_017由来) | 同上 |

4種の閾値には統一根拠が存在しない。それぞれ異なる時期・異なる文脈で個別に定められた
ものであり、本表はそれを正直に文書化するものである(閾値自体の変更は行わない)。
