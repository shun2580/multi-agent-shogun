# 将軍ファクトリー 設計書

- 正本: このファイル(2026-12-02 から)。以前 claude.ai 上で作った同名のドキュメントは古い写しで、以後は更新しない
- 作成: 殿と claude.ai チャット「CoDD環境構築」の Claude(2026-12-01〜02)
- 状態: 設計確定前(未決事項は末尾)。決定済みの項目には日付を付ける

## 目的と前提

将軍環境を、殿が決めた意図と判定基準から、品質のそろったソフトウェアを作り続ける仕組み(ソフトウェアファクトリー)に進化させる。殿の仕事は「決める・受け入れる・ファクトリーを直す」に絞り、書く・レビューする・GitHubを操作するのはエージェントに任せる。

参考: [ソフトウェアファクトリーに関する記事(Zenn)](https://zenn.dev/sae_eng/articles/1ac3696d2a77e4)。記事の筆者自身が机上の部分が多いと述べているため、8段階の成熟モデルは現状を測る物差しとして使い、導入手順としては扱わない。

GitHub など外部のサービスの使い方は、業界標準のベストプラクティスに従う。独自の運用は、標準では足りない理由を書いたときだけ入れる。

決めたこと同士がぶつかったときは、仕組みを足さずに決めたことの方を単純にする。「信頼を積んでから広げる」の順序を守る。

### 決定済み

- journal に DECISION(殿の決め・将軍の S-nn の決め)を書く時は、この設計書の該当の節も同じ commit で直す(殿の決め factory116、2026-12-09 13:02、journal の同日の DECISION 行、cmd_423)。後でまとめて journal と突き合わせる形はやめる。該当の節が無い DECISION(運用の細かい決め等)は、設計書を直さず、commit の本文に「設計書に該当の節なし」と 1 行書く。journal の DECISION を足す commit が設計書の該当の節を直しておるかは、軍師が QC で見る
- 基盤の完成の条件は 4 つで、下の「完成の条件」の節に書く(殿の決め factory116、2026-12-09 13:02、cmd_423)
- コードのレビューはAIに任せる。殿はコードを読まず、判定基準と証拠を見て受け入れを判断する
- issue作成・ブランチ作成・push・PR作成はエージェントに任せる(製品リポジトリのみ)(2026-12-04 改め: 契約の枝の push は、下の「製品の契約の枝の push を陣に任せる」の項の形で任せた)
- 必要なのはマルチエージェントではなくマルチコンテキスト(並列のループと、独立したレビュー)
- 家老・足軽・軍師はすべて残す(調査結果による判定、2026-12-01)
- 最初に流す製品は peak-sim。第一フェーズの完了後から新しい流れに乗せる(2026-12-01)(2026-12-23 改め: peak-sim は作る段を終え、保守だけにする。下の「peak-sim は保守だけにする」の項)
- 将軍環境リポジトリはファクトリーの対象外。今の cmd と殿の push の流れのまま(2026-12-01)(2026-12-03 改め: 対象外は変えず、push の流れだけを下の「本陣の push を陣に任せる」の項に改めた)
- 製品リポジトリは公開まで private(2026-12-01)。ただし peak-sim は既に Public なので Public のまま進める。作業ブランチの push も公開になるため、push 前の秘匿値・内部語の検査を必須にする(2026-12-02)。private の製品でルールセットを使うには GitHub Pro 以上が要る(金銭の判断はその製品を載せるときに行う)(改めた(2026-12-04): 扱う製品は当面公開リポジトリのみ。下の「殿の決め、cmd_387、2026-12-04 11:40」の項)
- 足軽の起動方式は現行どおり、将軍のディレクトリを根にする(2026-12-01)
- GitHub を操作する身元は GitHub App(2026-12-01)
- マージは squash merge、マージ後に作業ブランチを自動削除(2026-12-01)(例外 1 本: factory-lens PR #2 は 2026-12-15 08:19 に殿の手で merge commit `c5c3d8ef` でマージした。中身は PR と同じ。main は書き換えぬ(将軍の決め)。以後は main のルールセットの squash のみと、repo の設定の allow_merge_commit・allow_rebase_merge の切で防ぐ)。次の製品からは repo を作る命令で merge commit と rebase を切る(2026-12-15)
- バージョンは SemVer の tag(2026-12-01)
- 契約は issue フォームで起票し、ラベルで状態を表す(2026-12-01)
- stop_when で止まった契約は原因で分ける。契約の不備は将軍が直して殿が再承認、技術的な詰まりは escalated で殿へ(2026-12-01)(2026-12-03 改め: 再承認は変えない。技術的な詰まりは将軍が推しの道で決め、殿へ上げるのは「殿の判断を仰ぐ 6 つ」の項に当たる時と割れた時だけ)(2026-12-06 改め: peak-sim の中身の契約の再承認は、画面の Claude が直した契約を判じて付け直す。下の「peak-sim の中身は殿へ上げぬ」の項。別の製品は登録の時に殿が決める)(2026-12-22 改め: 足軽が stop_when で止めて上げた件のうち作業を続ける時は、続ける前に契約の持ち主の記録(契約のイシューのコメント。英文は軍師が下書きし殿が書く)を殿へ decision で頼む。審の書きの枠(契約 1 件に 4 回・殿の決め factory89 ③A)は越えられぬ。将軍の決め cmd_507)
- 殿への報告は将軍が窓口となり PR のリンクを添える。判断と記録は GitHub、急ぎだけ ntfy(2026-12-01)
- 差し戻しの上限は3回、抜き取りはダーク10件に1件(2026-12-01)(2026-12-07 改め: 抜き取りを読むのは画面の Claude で、殿の手にせぬ。殿の決め factory89 ②)
- ダークはテストと文書だけの変更から始め、計測で信頼が積めたら広げる(2026-12-01)
- 判定基準の承認は、話し合いは将軍とチャット、承認は殿が GitHub で approved ラベルを付ける。割り振りはラベルを付けたのが殿のアカウントか確かめる(2026-12-01)(2026-12-06 改め: peak-sim の中身の契約は、画面の Claude が判じて殿の Chrome で approved を付ける。下の「peak-sim の中身は殿へ上げぬ」の項。別の製品は登録の時に殿が決める)(2026-12-10 改め: 16:00 以後は殿の手。殿の決め factory142)
- AI レビューの観点表のセキュリティ項目は OWASP Top 10 を土台に製品ごとに選ぶ(2026-12-01)
- Dependabot の PR は知らせとし、マージしない。依存の更新は契約で起票し直し、起票の時に元の PR を閉じる。版の更新は月 1 回で、minor・patch は組に束ね、major は組に入らず 1 部品 1 本で来る。大きな更新(線 2)は殿が `approved` で決める(2026-12-23 改め: 同じ製品で同じ時期に出た更新は、大きくても原則 1 本の契約にまとめる。分ける線は「Dependabot」の節が名指す正本の 2.4 節)。依存の定義ファイルは CODEOWNERS の路ゆえ、依存の更新の契約はライト(2026-12-22 改め: peak-sim の lock 2 つの patch・minor だけは、旗を on にした後は自動マージ。「Dependabot」の節)。「Dependabot」の節(2026-12-10 改め。殿の決め factory145)(経緯: 2026-12-01 は「当面すべてライト・週一でまとめて 1 本の PR・ダークを広げるときにパッチの自動マージを検討」。2026-12-03 改め=週一のまとめは版の更新だけで、脆弱性の更新は出るたびに個別の PR。S-65)(2026-12-25 改め: 自動マージの対象と版の更新の扱いを改めると決めた。作りはこれから。下の「依存の自動マージと版の更新」の項)(2026-12-25 の後の返事で、対象の製品と部品の分けの決めは取り消し。案を作り直し中で、自動マージは作っておらぬ)
- 設計書の正本は将軍環境リポジトリの docs/factory-design.md(2026-12-02)
- Q58 の改定を発効(`~/fable_ruling_20261202_q58_factory.md`。適用は段階3の完了を殿が確認してから、2026-12-02)
- 鍵の境界は「専用の Linux ユーザーが秘密鍵を持ち、エージェントには sudoers でトークン発行の1コマンドだけを許す」方式(2026-12-02)
- WSL の Windows 連携(interop)を切る。エージェントが wsl.exe -u root で root になれると鍵の境界が名ばかりになるため(cmd_332、2026-12-02)
- push の止めの hook は cmd_334 の案Q(worktree の ctr ブランチを登録簿の HTTPS へ push する1形だけ通し、本陣・main・force は止め続ける)。内側の失敗は git push に見える呼びだけ止める(2026-12-02)(2026-12-03 改め: 本陣は、登録簿で許した main への fast-forward の1形だけを通す。下の項)
- 必須チェックは段階5で初めて動いた後にルールセットへ足す(GitHub の仕様、cmd_332、2026-12-02)
- peak-sim のルールセットの必須チェックに `ci` と `security` を足した(段階5の PR #3 で一度走った後、2026-12-03。根拠は「段階と受け入れ条件」の 5)
- 戻し方は GitHub App の Suspend かアンインストール(鍵の失効だけでは戻らない、cmd_332、2026-12-02)
- 段階3の殿の手作業は「sudo を1行打つ」と「GitHub の画面での確認・秘密鍵のダウンロード」だけにする。鍵の境界は将軍が一括スクリプト(自分で合否を出す)にし、GitHub App の作成・導入・ルールセットの設定は claude.ai の Claude が殿の Chrome で行う(押す前に殿の確認を取る)。秘密鍵の中身は Claude にも陣にも通さない(cmd_349、2026-12-02)
- 製品の追加(段階9)は「将軍が用意→claude.ai の Claude が画面で App の導入先に repo を足す→殿が sudo 1 行」の順にし、ルールセットの読み込みも claude.ai の Claude が画面で行う。ファイル(CODEOWNERS・CI・Dependabot)はテンプレート用リポジトリ、ルールセットは JSON を本陣に置いて読み込む。Organization のルールセットは GitHub Team(有料)が要るため使わない。App を全リポジトリに入れる形は権限が広がるため採らない。トークンを出してよい製品は root しか書けない登録簿の写しで決め続ける(2026-12-02)
- interop を切った WSL の docker は `DOCKER_CONFIG=$HOME/.docker-wsl` を使う。Docker Desktop が起動のたびに `~/.docker/config.json` へ Windows の認証 helper を書き戻すため(cmd_347、2026-12-02)
- 製品を足す順は、App の導入先に repo を足す画面の操作を、殿の sudo 1 行より前に回す。sudoers が無ければトークンは出ないため、守りは緩まない(殿の裁定、cmd_358、2026-12-02)
- 同時に回す契約は1件ずつ(殿の裁定、cmd_358、2026-12-02)
- 役ごとのモデルとエフォートは今の `config/settings.yaml` の `cli.agents` のままにし、レビューする軍師のモデルは書き手(足軽)より強くする。足軽7は契約の実装に当てず定型の作業だけにする(殿の裁定、cmd_358、2026-12-02)(2026-12-04〜05 改め: PR のレビューは審が行う(案丙)。審のモデルは `cli.agents.gunshi` に揃える)
- 全員常駐。軍師は PR ごとに `/clear` してからレビューし、`delivery_verify` の対象に足す(殿の裁定、cmd_358、2026-12-02)(2026-12-04〜05 改め: PR のレビューは審が PR ごとに新しいプロセスで行い、軍師はレビューせぬ。「レビューの前の確かめ」の節)
- 契約の中身・合否・証拠は GitHub(issue・PR)を正にし、割り当てと起こしは YAML と inbox を正にする。task には issue 番号と worktree のパスを書く(殿の裁定、cmd_358、2026-12-02)
- pane の止まりは見張り役が拾う。契約の止まりは `escalated` のラベルを付け、将軍が PR のリンクを添えて殿へ上げる。CI の失敗と `ai-review` の否は足軽へ戻す。ntfy は急ぎの時だけ(殿の裁定、cmd_358、2026-12-02)(2026-12-03 改め: `escalated` の契約は将軍が受けて推しの道で決め、殿へ上げるのは「殿の判断を仰ぐ 6 つ」の項に当たる時と割れた時だけ)
- 本陣の push を陣に任せる(殿の決め、cmd_362、2026-12-03)。これは**守りを緩める変更**で、2026-12-01 の「殿の push の流れのまま」を改める。訳: 殿は中身を見ずに押すだけになっていて、殿の push は関門として働いていなかった
  - 任せるのは本陣(将軍環境リポジトリ multi-agent-shogun)の main への fast-forward の push だけ。身元は GitHub App `shun2580-factory-bot`。他のリポジトリの push・公開の扱いは変えない。force push などの禁(D003)も変えない
  - push するのは軍師の点検が通った区切りだけ。cmd を閉じる時、軍師の QC がすべて PASS の後に、家老が `scripts/self_push.sh` を呼ぶ。区切りの見方は 2026-12-10 に cmd ごとへ改めた(殿の命 factory133 の ■3、cmd_433): 押す範囲(`--dry-run` の一覧 = `origin/main..main`)の commit が 1 本残らず軍師の PASS した task の commit である時に押し、他の cmd が動いておっても、その cmd の commit が範囲に無ければ押してよい。PASS の済まぬ・FAIL の commit が範囲に 1 本でもあれば押さぬ(守りは緩めぬ)。同じ file を触る cmd が並び、まとめて押さざるを得ぬ時は、その訳を `lord_reports` に 1 行書く。範囲の commit が点検済みかの照らしは家老が軍師の報告と行う(`self_push.sh` は区切りを読まない)が、軍師の点検 FAIL(I1)を受けて 2026-12-10 に締めた: 家老が dry-run の最後の `tip:` を控えて照らし、本番を `--expect-tip=<その tip>` で呼ぶ。本番は手元の main の先頭がそれと違えば何も押さず止まり(終了コード 1)、押すのも `main` でなくその sha そのもの。照らした後に足軽が積んだ未点検の commit は公開の main に出ぬ(締める向きで、殿の判断の 3 に当たらぬ)
  - push のたびに、押した commit の一覧(hash と題)を ntfy で殿へ知らせる(2026-12-04 改め: 知らせは 1 通にし、反映した cmd と目的・守りの file に当たる時の ⚠ と殿の決め・GitHub の比べの頁の URL を載せ、commit の題の一覧は外す。殿の命、cmd_379)
  - 本陣はファクトリーの製品ではない。契約・PR・AI レビューに載せない。登録簿(`config/projects.yaml`)の印は `push_via_app: true` と `leak_scan: true` で、`factory` は付けない。内部語の関門は本陣の push にも効かせる
  - 内部語の関門には本陣だけの例外を置く(殿の決め S-60、2026-12-03。**守りを緩める変更**)。家の路・利用者名・host の名の当たりでは止めず、試験の偽の token 2 件の追加行だけを路と指紋(sha256)の組で通す。語の一覧と、ほかの本物の形の token の検査は効く。他のリポジトリの扱いは変わらない
  - GitHub 側のルールセットは force push と削除の禁止だけにし、PR は必須にしない
  - 本陣については、GitHub Support への依頼と履歴の書き換えはもう行わない(本名の残る過去の履歴の件も閉じる)
  - 用意と殿の手番、戻し方は `docs/factory/self-push.md`
- 殿の判断を仰ぐのは次の 6 つだけとする(殿の決め1、cmd_363、2026-12-03)。Q58 の殿の承認事項の列挙はこれに改める。これより前の項で「殿へ上げる」「殿が決める」と食い違う所は本項が優先する
  1. 取り返しがつかぬこと(公開・公開済みの履歴の書き換え・GitHub 上のデータの削除)
  2. お金とアカウント(有料の契約・新しい外のサービス・アカウントの作成)
  3. 守りを緩めること(deny・hook・sudoers・ルールセット・App の権限・push の通し条件)
  4. 本名・勤め先・社内の事が分かる情報を公開に含めるか
  5. 何を作るか(契約の判定基準の承認=approved・製品の方針)
  6. 殿の手が物理的に要ること(sudo・鍵・process の停止・GitHub の画面での承認)
  - これ以外は将軍が推しの道で決めて進め、`mandate/decisions_journal.md` に記し、完了の報告に「こう決めた」と書く。殿は後から覆せ、覆したら陣が戻す
  - 迷えば軍師に点検させ、それでも割れた時だけ殿へ上げる。`lord_reports` の `decision` は 6 つに当たる物だけ
  - D001〜D008(破壊的操作)の禁と、他のリポジトリの push・公開の扱い(F007)は、6 つとは別に残る(2026-12-04 改め: F007 の例外に、製品の契約の枝を案Q の形で押すことを足した。下の項)
  - 殿の返事待ちで手が空く時は、守りを変えず製品にも触れぬ下調べと下書きを先に進める。承認済みの契約の作りは今までどおり進めてよい。承認とマージの決まりは変わらぬ。殿の言は「今後、殿の返事待ちで手が空く時は、守りを変えず製品にも触れぬ下調べと下書きを先に進めよ。承認とマージの決まりは変えない。」(殿の決め、cmd_525、2026-12-25)
- peak-sim(Public・PHP)の `security` 検査の道具(将軍の決め、cmd_363、2026-12-03。後から殿が覆せる。journal の S-58): 秘匿値=gitleaks(CLI を直に使う。gitleaks-action は組織での利用に許諾が要るゆえ使わぬ)/コードの脆弱性=Semgrep CE(PHP の規則)/依存=composer audit/ワークフローの定義=actionlint と zizmor/PHPStan は CI(試験)の側/CodeQL は PHP を対象にせぬゆえ採らぬ。軍師が出典を確かめ中(subtask_364c)=確かめの結果は後で家老が足す。出典の確かめ済み(2026-12-03・subtask_364c): CodeQL は PHP を対象にせぬ(https://codeql.github.com/docs/codeql-overview/supported-languages-and-frameworks/)、Semgrep の規則の許諾は自前の CI での使用が典型(https://semgrep.dev/legal/rules-license)(2026-12-06 改め: code の走査が読む範囲と例外の置き方は「決定済み」の項の S-91)
- 製品の契約の枝の push を陣に任せる(殿の決め、2026-12-04 00:18、cmd_377)。これは**守りを緩める変更**(「殿の判断を仰ぐ 6 つ」の 3 を殿が裁いた)で、2026-12-01 の「push はエージェントに任せる(製品リポジトリのみ)」を、通し方まで決めて実行に移す。殿の言: 「ソフトウェアファクトリー化をしたいため、push を任せるのは必然」
  - 任せるのは製品(登録簿 `config/projects.yaml` で `factory: true` のリポジトリ。今は peak-sim)の契約の枝(ctr)の push だけ。旗 `git_push_factory_allow` を on にする
  - 訳: 殿は中身を見ずに打つだけで、殿の push は関門として働いていなかった(本陣の push を任せた項と同じ理)。peak-sim の真の守りは、pre-push の秘匿値・内部語の関門、ルールセット(PR 必須・App は迂回できぬ)、CODEOWNERS の殿の承認であり、push の打ち手によらず効く
  - 通すのは案Q の形だけ(worktree の ctr の枝を、登録簿の HTTPS へ、App の身元で)。main・force・殿の鍵の道は止め続ける
  - `.github/workflows/` を変える枝は、発行の script の `workflows` の頼み(a95a221)が据わって `setup-key-boundary.sh --check` が PASS の後は、同じ案Q の形で押してよい。据わる前は押さぬ。拒まれたら別の道で押さず上げる。この枝の PR は code owner の承認までマージできぬ(2026-12-07 改め: 殿の決め factory89 ①。前の決めは「例外: App に Workflows の権限が無く push できぬ。今後も殿の push」)
  - 押すのは家老が配る足軽。他のリポジトリの push・公開の扱い(F007)は変えない
- peak-sim の修正(契約 #10・修正版つき Critical 63 件の版上げ)は今は止める。基盤を整えてから流す(殿の決め、cmd_387、2026-12-04 11:35)。今の目的は開発基盤(将軍環境)のソフトウェアファクトリー化で、peak-sim は検証の場にすぎぬ。#10 の issue は approved のまま開けておく(2026-12-06 改め: 版上げの契約 #15(PR #16)と走査の契約 #10(PR #36)は 2026-12-06 にマージした。以後の peak-sim の契約は下の「peak-sim の契約は基盤の確かめに要る時だけ」の項)
- 製品・費用・段階 7 の目安・Workflows の権限(殿の決め、cmd_387、2026-12-04 11:40)
  - (一) 扱う製品は当面「公開リポジトリのみ」。訳: 自己学習を示すためのファクトリーゆえ。2026-12-01 の「製品は公開まで private」を改める。作業の枝も公開になるため、push 前の秘匿値・内部語の関門は必須のまま。非公開の製品は要る時に別に決める(「殿の判断を仰ぐ 6 つ」の 2)。private で Environment の承認者が無料の plan で使えるかは確かめて記すだけで、雛形の前提にせぬ
  - (二) 費用は出さぬ。AI レビューの身元の分離(「未決事項」の C の穴)は、従量の API を使う C2 を除き、無料の道(C4=公開リポジトリで無料の外のレビューのアプリ/C3=軍師を別の Linux ユーザーで動かす)から選ぶ
  - (三) 段階 7 の合格の目安は、契約 1 件あたり殿の手が、その PR のマージに持ち主(コードオーナー)の承認が要れば 3 回以内・要らねば 2 回以内(製品ごとでなく PR ごとに当てる。例: peak-sim の文書だけの PR は 2 回以内・portforio-v2 の PR と、peak-sim で CODEOWNERS の路(`.github/`・`scripts/ci/` 等)を変える PR は 3 回以内。2026-12-10 の殿の決め factory143 で改め、同日の将軍の読みで製品ごとから PR ごとにした。起点の指示は数えぬ。数え方は「完成の条件」の節の「殿の手の数え方」)。今は approved を claude.ai の Claude が殿の Chrome で代わりに付けている(殿の任せ)。これを殿の手に数えるかの区別も記録に残す(2026-12-06 追記: peak-sim の中身の契約の approved は、殿の決め factory64 により画面の Claude が判じて付ける=殿へ伺う物ではなくなった。段階 7 の数え方への効きは別に決める。2026-12-10 改め(殿の決め factory143): 殿の手は、GitHub の記録に殿のアカウントの名で残る書きの操作 1 つを 1 回と数える(常の道は契約の approved のラベル・PR の Approve・マージ。殿の push・承認でない review・マージなしの close も残れば 1 つずつ 1 回)。マージに付いて自動で起きる issue の閉じと枝の削除は数えず、殿へのお願い(頼み直しを含む)の回数と、受け箱の殿の文(差し戻し・問いへの決め・sudo など)の数は、それぞれ別の欄に並べる。cmd_440 の 4 件は全て目安の内で、peak-sim #57=1(マージは自動マージの道)・#58=2・portforio-v2 #18=3・#19=3、お願いは 1・2・3・2)
  - (四) 雛形の守りの既定(Actions の既定の権限を読み取りのみ・secret は承認者つき Environment・脆弱性の検査を最初から)が入り、実の動きで効くと確かめたら、App に Workflows の権限を付ける(「殿の判断を仰ぐ 6 つ」の 3 はこの決めで済)。画面の操作は claude.ai の Claude が行う。付けるまでは今のまま(権限は付けず、`.github/workflows/` を変える枝は殿の push)。確かめと手順は「製品の雛形の守りの既定」の節(2026-12-07 済: V1〜V9 が全部合の後に付けて据え付けた。`.github/workflows/` を変える枝は案Q の形で陣が押す。下の「殿の決め factory89」の項)
- AI レビューの身元の分離は C3 を採る(殿の決め、cmd_388、2026-12-04 12:59。「殿の判断を仰ぐ 6 つ」の 2・3・6=App の登録・App の権限とルールセットの出し手・sudo と鍵と画面の操作)。軍師だけが使う別の GitHub App を足し、軍師を別の Linux ユーザーで動かし、`ai-review` の出し手をその App に縛る。費用は 0。順は、新しい App を `ai-review` の出し手に縛れるかを先に殿の画面で試し(App の作成・導入は claude.ai の Claude が行う)、通れば別のユーザーで動かす作りを設計し、通らねば止めて設計を見直す。段階 7 の数え方(S-83)は将軍の決めのとおりでよく、今の 0/3 を出発点の値として残す
- C3 の試しの間だけの例外(殿の決め、cmd_388、2026-12-04 13:24。**守りを緩める変更**=「殿の判断を仰ぐ 6 つ」の 3): 試しの鍵を陣の追わぬ所(`.work/cmd388/trial-key/`、0600、git に入れぬ)に置き、新しい App と今の App の status の試し書き(今の App は試しの PR と context `ai-review` だけ)を足軽が打つ。殿の手は画面の承認だけ。鍵と token の中身は出さぬ。訳: 前の段取りは殿の端末の sudo が 7 回要り、殿は外出中で、殿の手を減らす目的にも反する
  - 後始末: 試しの後、置き場の鍵の file を消す。本番の段で鍵を作り直して境界の中へ直に置き、試しの鍵は GitHub の画面で消す(claude.ai の Claude が行う)
  - 落ちた鍵の元の扱い(将軍の決め、cmd_388、journal の S-84): 落ちた鍵の元(`/mnt/d` の下)は陣が置き場へ写すだけで消さぬ(WSL の禁。`CLAUDE.md` の「WSL2-Specific Protections」)。元の削除は殿か画面の Claude が Windows の側で行う
- C3 の試しは「通る」で、作りは案丙を採る(cmd_388 の試し=2026-12-04 18:53、将軍の決め、cmd_389、journal の S-85。後から殿が覆せる)
  - 試し: 条件 A(出し手の候補に新しい App が出る)・B(出し手を替えた後、今の App の status で必須が満たされぬ)・C(新しい App の success で必須が満たされる)を満たした。殿の改めで新しい App は Suspend せず本番で使い、GitHub 側の試しの鍵は本番の鍵を境界の中へ置いた後に消す(結果 `queue/reports/cmd388_trial_result.md`)
  - 案丙: PR のレビューだけを、別の Linux ユーザー「審」の 1 度きりの `claude -p` で行う。殿の決め 12:59 の字は「軍師を別の Linux ユーザーで動かす」だが、目的は書き手が `ai-review` の可を出せぬこと。軍師を丸ごと移す案(甲)は陣の hook が軍師の身元で走る穴が残り、丙の方が目的に効く。軍師(QC・戦略)は今のユーザーのまま
  - 要旨: 鍵持ちは別に立てる(`ghapp-review`)/審の道具は MCP の 5 つだけ(組み込みの道具 0)/同じ契約への post は 4 回まで(否 3+可 1。head を動かしても戻らぬ。2026-12-07 改め: 前は同じ head への書き 2 回。殿の決め factory89 ③A)・1 日 20 回(測った根拠の無い初めの値で、運んで直す)/陣の側の `ai-review` の書きの道は消し、手順の検めは `review-gh` の試験へ移す/審の実況(戦国の口調)を残し、`logs/review/` の流れを殿が見られる形にする/今の App の statuses は切り替えが動いた後に外す(締める向きで「殿の判断を仰ぐ 6 つ」の 3 には当たらぬ)/審の App の token で観点表を読めるかと、`claude -p` が別のユーザーの購読のログインで動くかは、殿の手の後の試しで確かめ、駄目なら止めて上げる/審のモデルと effort は `config/settings.yaml` の `cli.agents.gunshi` に揃える(claude-opus-5-5・high)
  - 詳細(形・穴と残る危うさ・殿の手の一覧・陣の手の段取りと戻し方): 下書き `queue/reports/cmd388_reviewer_user_design.md`
- C3 の本番は案丙を採る(殿の決め、cmd_389、2026-12-04 19:04。将軍の決め S-85 の O1 を殿が承認。「殿の判断を仰ぐ 6 つ」の 3・6=sudoers の NOPASSWD の行の追加と殿の手)
  - sudoers の 2 行を承認する: 陣のユーザー→審の `review-run`、審→鍵持ちの `review-gh`。どちらも引数なし
  - 手順書の順: L1→L2→L3→試しの 1 本(本物の PR で審がレビューし、出し手を替える前の status を読む)→L4・L5→契約の PR で 1 度通す→L6
  - 殿の手番と画面の Claude の手番は `lord_reports` と ntfy で知らせる
- peak-sim の中身は殿へ上げぬ(殿の決め、2026-12-06 12:05、journal の同日の RULE 行、出典 `queue/inbox/shogun.yaml` の msg_20261206_1205_factory64、cmd_397)(2026-12-23 改め: 続ける 5 つに当たらぬ契約が要ると思った時は、起票の前に殿へ伺う。下の「peak-sim は保守だけにする」の項)
  - peak-sim は基盤の検証の場であり、その中身(版上げ・脆弱性の例外・機能の当否)は殿へ上げぬ。「殿の判断を仰ぐ 6 つ」の 3・5 に当たる物でも、peak-sim の中身なら画面の Claude が判じて approved や可を付ける
  - 殿へ上げるのは、基盤(将軍の陣・審・鍵・ルールセットの型・雛形の既定)に関わる事と、6 つの 1・2・4・6 だけ
  - 別の製品を登録した時は、その製品の扱いを改めて殿が決める
- image の走査の例外は、独自の YAML でなく OpenVEX の文書にする(殿の決め、2026-12-06 12:10、出典 `queue/inbox/shogun.yaml` の msg_20261206_1210_factory65、cmd_399)
  - 例外は「無視の一覧」でなく「なぜ当たらぬか」の記録が標準(VEX・CISA も認める)。Grype は OpenVEX を `--vex` でそのまま読む。独自の字のまま製品に入れると、後で移し替えの契約がもう 1 本要る。雛形(`templates/factory-product/`)が正本
  - 落とす定め(修正版つきの Critical)は緩めぬ。status は `not_affected` だけを認め、`affected` や `under_investigation` で黙らせる道は作らぬ
  - 期限は「各 statement の `timestamp` から 90 日を過ぎたら CI が落ちる」で持たせる。期限切れ・欄の欠け・読めぬ文書・定めに無い値はすべて落とす
  - Grype の設定 file を木の他所に置けば落とす守りは残す。実の Grype での確かめは完了の根拠とする(字の上の確かめで済まさぬ)
- image の走査の例外は、statement が (脆弱性 id, image の digest) を名指しすれば、Grype が既定の規則で外した match も覆う(案 B+。守りを緩める変更として殿が可とした。殿の決め factory121、2026-12-09 16:47 の返事 `lr_20261209_150449_6425`(peak-sim #48)、出典 `queue/inbox/shogun.yaml` の msg_20261209_1650_factory121・`queue/reports/cmd424_grype.md`、cmd_424)
  - 直す所は `scan-images.sh` の `by_statement`。OpenVEX だけでは、Grype が既定の規則で先に外した match に statement が当たらず効かなかったため(実の Grype で確かめた)
  - 範囲は名指しの (脆弱性 id, image の digest) の組だけ
  - 90 日の失効は変えぬ(各 statement の `timestamp` から 90 日)。名指しの組を 1 件抜けば CI が落ちる試し(C8)を必須とする
  - 雛形(`templates/factory-product/repo/scripts/ci/scan-images.sh`)も同じ形で殿が可とした(殿の決め factory121 の「雛形も可」)。cmd_427 で、peak-sim #49 の main に入った版(merge 6161d31)の `by_statement` と関数の差 0 にそろえ、雛形の試験 `tests/factory/product_template.bats` の 7n(既定の規則で外れた match も名指しの組なら覆う・名指しの無い id と digest の違う image は覆わぬ)と 7o(1 件抜けば落ちる・90 日を過ぎた statement は効かぬ)で示した。portforio-v2 へ写すかは、雛形の直しの後に判じる(cmd_427 では写さぬ)
- image の走査の例外が指す image に直った版が出た時に、90 日の失効を待たずに外せるよう、見張り `scripts/factory/image-watch` を置く(将軍の決め S-114、2026-12-19、cmd_490)
  - 訳: 今の Dependabot は `mysql` の 8.4 系の直った版を出さず(上の major があると単独の PR になる)、失効の 14 日前の警告は赤でないため誰にも届かない
  - 読む物: factory の製品の main の `.github/image-scan.openvex.json`(`gh-factory` の GET。無い製品・statement の無い製品は飛ばす)と、固定の tag を書いた Dockerfile・compose。Docker Hub の公開の読み(認証なし)で、固定の tag の今の digest と、同じ major・同じ形のより上の tag を比べる。網の行き先は Docker Hub と GitHub の API だけ
  - コードの検査(Semgrep)の例外も見る(2026-12-19 殿が認めた足し): main の `.github/code-scan-exceptions.json` を同じ道で読み(無い製品は飛ばす)、entry の `timestamp` から 90 日(雛形の `scripts/ci/check-code-exceptions.sh` と同じ数え方)の失効の 14 日前に、entry の状態ごとに 1 度だけ知らせる(製品ごとに件数を 1 件へまとめる)
  - 知らせ: 違いがあるか失効の 14 日前に入れば、image の状態ごとに 1 度だけ `lord_reports` の result(製品と種類ごとに 1 件へまとめる)。dashboard の行にせぬ訳は、dashboard は読みに行く物で、今の穴(誰にも届かない)が残るため。読みの失敗も黙らず 1 度知らせ、読めたら印を消す
  - 「新しい版が出た」は「直った」ではない。直ったかは、版を上げる契約の PR の image の走査が判じる
  - 旗 `features.image_watch`(off|on・既定 off)。呼ぶのは `scripts/factory/schedule-daily` の 1 日 1 度の拾い。on にするのは家老(軍師の QC の PASS の後)
  - 限り: Docker Hub の外の registry(quay.io など)は版を見張れず、その旨を 1 度知らせる。tag が作り直されやすい image(`php:8.2-cli` のような短い tag)は、作り直しのたびに新しい状態になる
  - 案 A(`dependabot.yml` に `mysql` の major の ignore を足し 8.4 系の版を出させる)はこの cmd では入れぬ。`dependabot.yml` の blob の固定が替わるため、最初の契約の後の小さな契約の候補にする
  - approved は本文の sha256 の取り方の違いの確かめの後(2026-12-09 16:49 に陣が `lr` で、本文そのものの sha256 `598e5511…` を上げた)
- 雛形の code の走査(Semgrep)は木の全体を tests/ も含めて読み、既知の指摘の例外は別の file に OpenVEX と同じ規律で置く(2026-12-06 足し: 訳が書けぬ指摘は別の file の「既知の負債」で持つ。次の項)(将軍の決め S-91、2026-12-06、後から殿が覆せる。journal の同日の RULE 行 S-91、出典 `queue/reports/gunshi_report_qc_397l.yaml`・`lr_20261206_124425_7774`、cmd_397・cmd_399)
- 陣の手元でも、製品の `scripts/ci/scan-code.sh` をそのまま呼ぶ `scripts/factory/local-scan` で同じ Semgrep の走査を PR の前に打つ(足軽の作りの後に必須・軍師の QC で独立に打ち直す・製品の CI が最後の関門のまま。版の正本は製品の `scan-code.sh` の 1 か所で陣は版を持たぬ。将軍の決め S-109、2026-12-17、後から殿が覆せる。journal の同日の DECISION 行 S-109、正本は `docs/factory/local-checks.md`、cmd_467)
  - 穴は 2 つだった: 毎日の走りは自分との差を取り、読む file が 0 のまま緑になる/既定の無視で tests/ を読まぬ。今は走査 0 件で通る=守りが無いのと同じゆえ、全体を読む向きは締める側で、殿の判断の 6 つの 3 に当たらぬ
  - ① 毎日の走り(と手動の走り)は木の全体を読み、tests/ も含める。PR の走りは今のまま差分だけ
  - ② 例外は `.github/code-scan-exceptions.json`。status は `not_affected` だけ・訳の語は code の指摘に意味を成す 3 つ(`vulnerable_code_not_in_execute_path`・`vulnerable_code_cannot_be_controlled_by_adversary`・`inline_mitigations_already_exist`)・`impact_statement` が要り・`timestamp` から 90 日で落ちる・欠けや期限切れは落とす・CODEOWNERS の `/.github/` の下。1 entry は 1 つの指摘(rule・path・指摘の行の字)を覆い、file 全体・rule 全体は書けぬ
  - ③ 毎日の走りの赤は PR の check でないので、陣が毎朝 Actions の API を GET で読み、赤なら殿へ ntfy する(雛形の字は README の Notes。読み手そのものは別の cmd)(2026-12-07 時点で済: 読み手は `scripts/factory/schedule-watch`。登録簿の peak-sim は #10 のマージの後に `schedule_expected: true`、読む刻は `schedule_read_at: "13:30"`(JST。cmd_410。欄の無い製品は 07:30))
  - 足した条件: (a) 行の中の `nosemgrep` 等の無視の字で例外を素通りする道は落とす(実の Semgrep で確かめた: nosemgrep 5 形・`.semgrepignore`・1 MB 超・読まれぬ拡張子・submodule・構文の error。tests/ を読む旗は `--x-ignore-semgrepignore-files`) (b) tests/ を読み始めて増える数は peak-sim の写しで 14 から 135(+121)、初回の entry は構文の 2 件を足して 137
  - 残る穴: Semgrep の timeout で指摘が消える道は植えられず未確認。構文の error の entry は error の行の字しか縛らぬ。旗は Semgrep の内部の旗ゆえ、image の版を上げる時は e2e(tests/ を読む・植えた素通りが落ちる)をやり直す(雛形の README に書いた)
- 雛形の code の走査に「既知の負債」の種を足す(殿の命 factory67、2026-12-06 13:55、cmd_399・subtask_399f。後から殿が覆せる。守りを締める側で、殿の判断の 6 つに当たらぬ)。1 件ずつ実の訳が書けぬ指摘を、同じ文の訳で量産して例外に入れるのは偽りの例外になる。訳が書けぬ物は、例外(`.github/code-scan-exceptions.json`)と別の file `.github/code-scan-debt.json` で持つ。例外と負債は混ぜず、同じ指摘(rule・path・字)が両方にあれば落とす
  - 束は `version`・`limit`・`timestamp`・`debts`。各件は `rule`・`path`・`code`(指摘の行の字。例外と同じ型)だけで、訳の欄は持たぬ。同じ rule の新しい場所・同じ字の 2 つ目は負債に数えず落とす
  - 件数の歯止め: `limit` は常に負債の実の数と同じ(超えれば落ち・下回っても落ちる=払った分は戻せぬ)。毎日の走りでは、何にも当たらぬ負債も落とす(消して `limit` を下げる)
  - 期限: 束に 90 日(`timestamp` から。例外と同じ規律)。残り 14 日(約 75 日目)から警告で、そこが束を読み直す時。空の束は切れぬ。PR と push では base の commit の負債と比べ、`limit` が上がる・新しい負債が入る(入れ替えを含む)・`limit` を下げずに `timestamp` を新しくする、は落とす=負債は下がる一方で、払った変更だけが時を買う。base に file が無い時は新しい束として比べぬ(初めて入れる時の 1 度だけ。持ち主が読む)
  - base が読めぬ時は止まる(2026-12-10 cmd_439): 雛形の `scripts/ci/scan-code.sh` は、`--base` が空か全て 0 の sha(新しい枝の push)なら木の全体を走査(whole)し、それ以外で base の commit が読めねば `::error::` を出して exit 1 で止まる(whole へ黙って落ちて、負債の比べを外さぬ)。読める時の振る舞いは変えぬ。出典 `queue/reports/cmd436_failopen_design.md` §4
  - 減らす契約: 負債を初めて書く時に 1 本起こし、警告のたびにまた起こして `limit` 0 まで続ける(雛形の ADD-PRODUCT.md に書いた)。足す・`limit` を上げるのは守りを緩める側(6 つの 3)
  - 直し・払いと数える物(家老の決め、2026-12-06、画面の Claude の指摘 factory81 を受けて、cmd_397): 規則が名指す危うさが code から実に消えるか、規則そのものが守りの検査を見て黙る時だけ。規則が読む形だけを変えて危うさが残る変えは直しに数えず、守りを狭める変えとする(雛形の観点表 `templates/factory-product/repo/docs/review-checklist.md` の A08)。peak-sim の観点表へ写すのは #42 の後の別の契約で
  - 黙らせた件数と訳の内訳: `scripts/ci/check-code-exceptions.sh` が成功のたびに 1 行出す(`silenced: excepted with a reason N (訳の語ごと); known debt M (limit M, until 日付)`)。初めて走査を入れる変更の説明にこの行を貼る。peak-sim の中身の判じ(137 件のうち訳を書ける物・負債に回す物)は画面の Claude
- 枠予約 API(time-slot-reservation-api)の走査の例外(殿の決め factory222、2026-12-18、出典 `queue/archive/inbox_shogun_20261219003030.yaml` の msg_20261218_factory222、cmd_480。例外を足すのは守りを緩める向きゆえ殿が決めた)
  - ① Semgrep の 9 件は 1 件ずつ理由つきの例外として許す。② うち本体の 2 件(`problem.go`・`slot.go`)は、製品の処理を通る全ての応答に `X-Content-Type-Options: nosniff` を付け、例外の理由に「header も付く」と書く(最初の契約に入れた=陣の決め)
  - ③ image の Critical 5 件(4 つの statement)は 90 日ごとに見直す OpenVEX の例外として許し、直った版が出たら版を上げて例外を外す件を立てる(見張りは cmd_490 の image-watch)
- 契約の枝 `ctr-*` に force を禁じるルールセットを足す(殿の画面の手、2026-12-06、cmd_401 の案 A・cmd_402・subtask_402a、`lord_reports` の lr_20261206_140902_2089。「殿の判断を仰ぐ 6 つ」の 3・6)
  - 事故: 殿の端末から App の身元で、契約の枝への force が通った。エージェントの rebase の後の force を必ず落とす塞ぎが要る
  - 殿が peak-sim の画面で作った: ルールセット `ctr-no-force`(id 28851296・Active・対象 `refs/heads/ctr-*`・規則は `non_fast_forward` だけ・迂回なし)。削除の禁は入れぬ(マージ後の枝の削除を妨げぬ)。家老が 2026-12-06 14:17 の GET で照らし済み
  - 雛形の既定へ写した: `templates/factory-product/ruleset-ctr.json` と ADD-PRODUCT.md の 2-5。新しい製品も `ruleset-main.json` と並べて作る
  - 殿が契約の枝を force したい時の手順: 画面の Rulesets で `ctr-no-force` を一時に Disabled にする → force する → すぐ Active に戻す → 戻したかを `GET {r}/rulesets` で照らす(Active と `include` が `refs/heads/ctr-*`)。Disabled の間は App の身元の force も通るゆえ、短く済ませる
- peak-sim の契約は基盤の確かめに要る時だけ起こす(殿の命 factory84、2026-12-06 23:15、journal の同日の RULE 行、cmd_397)。殿の一番の目的は基盤(将軍のソフトウェアファクトリー化)で、peak-sim は検証の場。測りのための契約は小さくし、基盤の確かめの試しの契約は本文の頭に「何の基盤の確かめか」を書く(2026-12-23 改め: 基盤の確かめの試しでも、続ける 5 つに当たらぬ契約は起票の前に殿へ伺う。下の項)
- peak-sim は保守だけにする(殿の決め、2026-12-23、journal の同日の DECISION 行)。作る段は終えた。上の peak-sim の項と食い違う所は本項が優先する
  - 起こさぬ: 新しい機能・精度の改善・測定の仕組みの改善・文言だけの直しの契約。見つけた物は控えに 1 行残すだけ
  - 続けるのは 5 つ: ① 毎日の安全の検査 ② main の検査が赤になった時の直し ③ 月 1 回の依存の更新 ④ 安全の更新 ⑤ peak-sim の lock だけの小さな依存の更新を自動で入れる仕組み(2026-12-22 の殿の決め。「Dependabot」の節)に要る契約(2026-12-25 改め: 言語の部品の版の更新を止めた後は、③ の中身は GitHub Actions と Docker の版の更新になる。⑤ で自動にするのは弱点の直しだけになる。決めた。作りはこれから。2026-12-25 の後の返事で、⑤ の残りは汎用の形の案(cmd_532)への返事まで見送りの待ち)
  - これ以外が要ると思ったら、起票の前に将軍経由で殿へ伺う
  - 順: 枠予約 API(time-slot-reservation-api)を peak-sim より常に先にする。例外は peak-sim の main の赤と安全の更新だけ。⑤ の仕組みの作り(本陣の分を含む)も枠予約 API の後でよい
  - 家老が契約を起こす前に照らす手順は `instructions/karo.md` の Local additions 33
- 本陣の push の関門の上限(未 push 200 本)は変えず、溜めぬ運びで済ます(将軍の決め S-93、2026-12-06、後から殿が覆せる。cmd_401)。200 本を超えると関門で止まり、抜けるのに殿の手が要る。家老は軍師の QC が PASS した cmd ごとに `scripts/self_push.sh` を回し(他の cmd が動いておっても、範囲が全て PASS の commit なら押す。2026-12-10 の改め・cmd_433)、50 本超えの知らせが出たら滞りを確かめる
- 殿の決め factory89(2026-12-07 14:05、「①可 ②可 ③A」、`lr_20261207_125430_4247` への返事、journal の同日の DECISION 行、cmd_395・cmd_396・cmd_409。「殿の判断を仰ぐ 6 つ」の 3・6)
  - ① 書き手の App `shun2580-factory-bot` に Workflows を Read and write で付ける(Administration は付けぬ)。済 2026-12-07: 画面の Claude が付与と導入先の承認(factory90)、陣の GET で `workflows: write` あり・`administration` 無し、殿の sudo 1 度で発行の script(`issue-token`)と ③ を据え付け(19:55〜19:56、家老が実の file で照らし)。確かめは「App に Workflows の権限を付ける前の確かめ」の節
  - ② 段階 8 の旗を on にしてよい。順は ① と ③ の据え付けの後。最初の 1 件と 10 件に 1 件の抜き取りは画面の Claude が読む(殿の手にせぬ)。状態は「段階と受け入れ条件」の 8
  - ③ 審の書きの枠は契約 1 件に 4 回(否 3+可 1。`POSTS_PER_CONTRACT=4`)。空の commit で head を動かして越えることは以後せぬ。済 2026-12-07 19:56 据え付け(`review-gh` と `review-gh.conf`)
- 座り C(試しの物の片付け)は済(2026-12-07、殿の命 factory94・factory95、`lr_20261207_214148_2949`、cmd_395)
  - 試しの workflow `trial-environment.yml` は契約 #44(PR #45、マージの commit `82f66d0c`)で main から外した。画面の Claude が Environment `trial-approval` を削除(殿の GitHub Mobile の承認つき)、ルールセット `trial-v9-base`(28848053)・`trial-v9-own`(28848093)を削除、issue #17 を閉じた
  - 陣の GET(21:40): Environment 0・ルールセットは `ctr-no-force`・`main-protection`・`tag-protection` の 3 つ・#17 closed
- 改善の前後を機械で比べる入力を本陣と雛形に備えた(殿の命 factory119 と factory120、2026-12-09 16:25・16:35、journal の同日の DECISION 行、cmd_426)。改善の正本は本陣の file(`mandate/improvements/IMP-<3 桁>.md`)で、issue にせぬ。詳しくは下の「改善の前後を比べるための記録と計測」
- 試験の無い製品(portforio-v2)の扱いは、将軍の決め shogun_decision_20261209_1700 で案 B と案 C(写さぬ・試験ができたら写す・試験の無い製品はダークにせぬ)。案 A は採らぬ(2026-12-09、cmd_426)。詳しくは同じ節
- 手元の照らし 2 つと起票の警告を陣の手順に入れた(将軍の決め S-109、2026-12-17、journal の同日の DECISION 行 S-109、cmd_467。後から殿が覆せる。守りを締める向きだけで殿の手は増えず、6 つに当たらぬ。正本の頁は `docs/factory/local-checks.md`): ① `scripts/factory/local-scan` は作業木のその製品の `scripts/ci/scan-code.sh` をそのまま呼び(陣の側に版を持たぬ)、exit 0=通った・1=指摘・3=照らし不能・4=scanner の file の差(3 と 4 は通ったと数えぬ)。足軽が製品の契約の作りで枝を送る前と下書きの PR を開く前に必ず打ち、軍師の QC が同じ head で独立に打ち直す。落ちたらコードを直し、例外の file と負債の file には足さぬ。製品の CI が最後の関門のままで、手元の緑は CI の緑を約束せぬ。実 Semgrep の e2e は bats に入れず別の script(`local-scan-e2e`)を軍師が打つ。`--versions`(3 製品の版を並べる読み取り)は後の段で今は作らぬ ② 契約の検査の枠(100,000 byte)は替えぬ(当たったのは 33 本のうち 1 本で、証しを絞る決めの前)。案 A=本文と契約の yaml を枠の検査と同じ規則で数える `scripts/factory/pr-size`(余り 20,000 未満で警告・10,000 未満は PR を開かず縮める)を採り、足軽の作りの後と軍師の QC で打つ。案 B(`pr-write` の本文の上限を本文+契約の yaml で数える)は守りの file に触れるゆえ採らず、A が漏らした実例が出たら軍師に点検させて決め直す ③ 起票の時は `file-contract` が契約の yaml の塊 13,000 byte 超で WARNING を出し、将軍は契約を分けるか選択の節を縮めるかを考え、分けぬなら訳を家老への添えに 1 行書く ④ PHP・JS の製品は、次の契約(その製品で、まだ絞りの呼びを定めておらぬ間の次の契約)の下書きで `verify: test` の evidence の絞りの呼びを、Go の型と同じ 6 つを残す形でその製品の言語で定める(家老の task に書く)
- 契約の下書きの三照らしに、外の実行・外へのつなぎ・削除と点検表の決まりの照らしを足した(将軍の決め S-110、2026-12-17 19:55、journal の同日の DECISION 行 S-110、cmd_468。後から殿が覆せる。陣の手順を締める向きで 6 つに当たらぬ。節は上の契約の節の「三照らし」): 契約の Choice が製品に外の実行・外へのつなぎ・削除をさせるなら、製品の点検表の製品の行にその事の決まりがあるかを下書きの段で照らし、無ければ決まりの契約を先に出す(factory-lens の #13→PR #14→決まりの契約 #15 の実例)。案 2(浅い・grafts の工場の履歴を拒むか)は製品の方針(何を作るか)ゆえ陣は起票せず、factory-lens の次の契約を選ぶ時に殿へ候補として並べる
- 審の前の網 3 つを陣の手順に入れた(将軍の決め、2026-12-22 16:18、journal の同日の DECISION 行 cmd_507、cmd_507。後から殿が覆せる。守りは緩めず、殿の手は stop_when の時に 1 回増えるが、審の 2 回分と本文の直し 3 回分を省く見込み。根拠は 2026-12-22 に PR 2 本が審の枠を使い切り、8 回の否などのうち 7 回は陣の内で先に拾えた物だったこと): (1) 消す・書く・鍵の動きを持つ契約の軍師 QC に、守りの字の当て表(守りの字ごとに破りうる道と字の在り処を全て並べる・消す道の外の読みごとに失敗したら残す側かを照らす・字の禁を grep で全 file に当てる)を使う。直しの照らしでは足した code の失敗の道も同じ表で数える (2) 足軽が契約の stop_when で止めて上げたら、続ける前に契約の持ち主の記録(契約のイシューのコメント)を殿へ decision で頼む。英文は軍師が下書きする。軍師は各 QC で前の審の後に stop_when に当たったかを 1 行照らす。審の書きの枠(契約 1 件に 4 回)は越えられぬ (3) 要約と詳細の数・主張は、その本文に貼った出力から言える物だけ。軍師の報告の見立ての数は陣の内の数で、本文へ写さぬ。指示書の差分は殿の済み/待ての後に main へ入れる
- 依存の自動マージと版の更新(殿の決め、2026-12-25、journal の同日の DECISION 行。**決めた。作りはこれから**で、作りが入るまでは今の動きのまま)
  - 自動マージにするのは弱点の直しだけ。対象の製品は、主な流れの確かめが「自動」の製品全てとする形で案を作り直し中(cmd_532)。前の「まず peak-sim だけ・枠予約 API は今は入れぬ」は 2026-12-25 の後の返事(journal の cmd_532 の行)で取り消し
  - 前の「入れる部品は許しの一覧で決める」は同じ返事で取り消し。部品は機械が分ける形(完成品に入らぬ物・入ってテストが実際に通る物は CI が全て緑なら自動、入るがテストが通らぬ物と判定できぬ物は持ち主へ)で案を作り直し中で、自動マージは作っておらぬ。PR の監査は増えた弱点だけで落とす(雛形の直しは先に進める。2026-12-25 に雛形へ作った。下の「Dependabot」の節の監査の行)。言語の部品の版の更新は、安全の更新が on と持ち主が確かめた製品から止める(細目は「Dependabot」の節)
  - 自動マージのスイッチは、持ち主の一言まで off
  - 契約は合わせて 6 本のまま、段 1(テストの義務)から始める
  - テストの無い portforio-v2 には 2027-01-31 までにテストを 1 本入れる。仕組みの外の advisory-runbook は対象外とし、CI の成否だけを毎日見る
  - 枠予約 API はここで完成とする。残る契約は主な流れのテストの 1 本だけ。同時の負荷の実測は候補として残す

### 対象範囲

- 対象: 製品リポジトリ(peak-sim から始める)
- 対象外: go-harvester(殿が自分で書く学習用)
- 対象外: 将軍環境リポジトリ。公開リポジトリでありハーネスそのものなので、製品で信頼を積んでから検討する(2026-12-03 改め: 製品の流れの対象外のまま、main への push だけを陣に任せる。「決定済み」の項)

## 全体像

判断を伴う仕事だけをLLMに持たせ、手続きはスクリプトとGitHubの設定に任せる。

| 役 | 担当 | 実体 |
| --- | --- | --- |
| 殿 | 判定基準の承認、「殿の判断を仰ぐ 6 つ」に当たる判断と受け入れ(抜き取りは 2026-12-07 の決め factory89 ② により画面の Claude が読む) | 人 |
| 将軍 | 入口。要望をグリルし契約(issue)にする。殿への窓口。6 つに当たらぬ判断と受け入れを決めて記す | LLM |
| 家老 | 契約をタスクに分解し、空いた足軽に割り振る | LLM(残す)。手続きはスクリプトへ |
| 足軽 | 判定基準を満たすまでループで実装し、PRを出す | LLM |
| 審 | PRの独立レビュー(可/否/判断できず)。別の Linux ユーザーで PR ごとに 1 度だけ起こす(2026-12-04〜05 改め・案丙。「決定済み」の項) | LLM(書き手と別のコンテキスト・別の App の身元) |
| 軍師 | 陣の成果の QC、指摘をハーネスへ組み込む | LLM |
| CI・ルールセット | 機械の検査、マージの可否、ダーク変更の自動マージ | GitHub |

マルチコンテキストが必要な理由は3つに限る。仕事を並列に回すため、書き手と独立したレビューのため、長いループの途中経過を入口役に溜めないため。

## 処理の流れ

```
殿の要望
  → 将軍: グリルして契約(issue)にする
  → 殿: 判定基準を承認(approved ラベル。peak-sim の中身の契約は画面の Claude が判じて付ける。16:00 以後(殿の決め factory142)は殿が付ける)
  → 家老: 分解・割り振り
  → 足軽: ループで実装し PR
  → CI: 機械の検査 ──失敗→ 足軽へ戻す
  → 審: AI レビュー ──否(上限3回まで)→ 足軽へ戻す
                    └─判断できず・上限超え→ ライト扱いで将軍へ
  → 分類
      ├─ ダーク: 自動でマージ → 画面の Claude が最初の1件と10件に1件を抜き取りで読む
      └─ ライト: 受け入れ判断(6 つに当たる物は殿、他は将軍)
  → 殿の差し戻し・後から見つかった不具合 → 軍師が指摘をハーネスへ
```

殿が関わるのは、判定基準の承認、「殿の判断を仰ぐ 6 つ」に当たる判断と受け入れ、抜き取りだけ。CIの失敗とAIレビューの否は足軽に戻り、上限を超えたものと判断できないものは将軍が受け、6 つに当たる時と軍師の点検でも割れた時だけ殿に上がる(2026-12-03 改め)(2026-12-06 改め: peak-sim の中身は、判定基準の承認も 3・5 に当たる判断と受け入れも、画面の Claude が判じて殿へ上げぬ。「peak-sim の中身は殿へ上げぬ」の項。別の製品は登録の時に殿が決める)。(2026-12-07 改め: 抜き取りは画面の Claude が読み、殿の手にせぬ。factory89 ②)(2026-12-10 改め: 16:00 以後の approved・PR の Approve・マージは全て殿の手。抜き取りの読みは画面の Claude のまま。殿の決め factory142)

## 契約(issue)の書式

1本の仕事は1つの契約で表し、そのままGitHubのissue本文にする(本文の頭には殿が読む日本語の要約を置く。下の「本文の頭の要約」)。判定基準は「合否を機械的に判定できる条件」まで書き、書けないものは契約にしない。

```yaml
id: ctr_001            # issue 番号と対応させる
product: peak-sim      # 登録簿(config/projects.yaml)のキー
intent: 何を・なぜ作るか(2〜3行)
criteria:
  - id: C1
    rule: 同じルートを2回解析したら結果が一致する
    verify: test       # test / command / manual
    tests: [test_same_route_gives_same_result]   # この基準を受け持つテストの名。書かぬ時は no_test_reason
  - id: C2
    rule: README に使い方の節が 1 つある
    verify: manual
    no_test_reason: 文書だけの変更ゆえ            # テストを書かぬ理由(空でない 1 行)
scope:
  allow: [src/analyzer/**, tests/**]
  deny:  [.github/**]
stop_when:
  - scope 外の変更が必要になった
  - 同じ基準で3回連続失敗した
evidence:
  - テスト結果
  - 実行ログ
  - "C1 (fails when broken): one sentence for each change made in a scratch copy that is not committed, with the test that fails and the line the failing run printed"
class_hint: dark       # dark / light。最終判定は分類の規則で決める
fixes_pr: []           # 直す対象の PR 番号(必須・正の整数の並び・修正でない契約は [])
```

| 項目 | 役割 | 書く人 |
| --- | --- | --- |
| intent | 作る理由。レビューで「意図に合っているか」の基準になる | 将軍(殿が承認) |
| criteria | 合否条件と検証方法。足軽のループの終了条件になる。各基準に `tests:` か `no_test_reason:` のどちらか一方を置く(下の「受け持つテストと落ちる証し」) | 将軍(殿が承認) |
| scope | 触ってよいパスと触ってはいけないパス | 将軍 |
| stop_when | ループを止めて将軍に戻す条件 | 将軍 |
| evidence | 完了時に添える証拠の種類 | 将軍 |
| class_hint | ダーク/ライトの見込み | 将軍 |
| fixes_pr | この契約が直す(戻す)対象の PR 番号。「マージ後の修正」の指標の材料(下の「契約の直す対象・自動マージの区分」)。全ての契約で必須で、修正でない契約は `[]` | 将軍(起票の時に埋める) |

`verify: manual` の基準が1つでもある契約は、自動的にライト扱いにする(案)。

### 受け持つテストと落ちる証し(2026-12-25)

- `criteria` の各項に、次の 2 つの欄のどちらか一方を必ず置く。両方・どちらも無し・空は書けぬ。
  - `tests:` — その基準を受け持つテストの名の並び(空でない)。
  - `no_test_reason:` — テストを書かない理由(空でない 1 行。例: 文書だけの変更)。
- `tests:` を置いた基準には、そのテストが落ちる事の証しを、yaml の最上位の `evidence:` の並びに求める。criteria の項の中に evidence の欄は置かぬ(新しい欄は足さぬ)。並びの中に「その基準の id を語として含み(`C1` は `C10` に当たらぬ)、かつ次の決まった字のどちらかを含む項」が 1 つ以上要る。
  - `fails before the fix` — 直しの時。新しいテストだけを直す前のコードに足して実行し、落ちた行を貼る。
  - `fails when broken` — 新しく作る時。写しをわざと壊して実行し、落ちたテストの名と行を 1 文で書く。
- 1 つの項が複数の基準の id を並べてよい(`C4, C5` のように 1 つずつ書く。`C4〜C8` のような範囲の書き方は数えぬ)。`no_test_reason:` の基準には要らぬ。
- 証しは基準ごとに 1 回。テストの本数や網羅率は目標にせぬ。CI は壊す試しを繰り返さず、別の AI の点検役が打ち直す。
- 版を上げるだけの更新のように、壊して落とす試しが合わぬ基準は `tests:` を置かず `no_test_reason:` に理由を書く(依存の更新の見本は `docs/factory/dependency-updates.md` の 3 節)。
- 形を拒むのは、起票(`file-contract`)と本文の直し(`pr-write edit-issue-body`)が内から呼ぶ契約の lint(`rerun-verify.sh --lint-contract`)だけ。製品の CI の `--check` と `--emit` は見ぬゆえ、作成済みの契約と開いた PR は落ちぬ。
- 欄の字がその基準を本当に受け持つか・理由がもっともかは機械では分からぬ。審が観点表の C2・C5・C6 で読む。
- 新しい製品は、最初に動く機能の契約に、主な流れを通すテストを 1 本入れる。「主な流れ」は登録の時に 1 文で書く(手順は `templates/factory-product/ADD-PRODUCT.md` の 1-4。そのテストで何を確かめられるかの値は下の「主な流れの確かめ方」)。

### 主な流れの確かめ方(自動・手・無し)(2026-12-25)

製品ごとに、主な流れを何で確かめるかを「自動」「手」「無し」の値で持つ。依存の更新の時に、持ち主へのお願いの中身をこの値で分ける(`docs/factory/dependency-updates.md` の 4.4)。値は、仕組みの製品(登録簿の `factory: true`)の項に書く。環境の repo の項は製品でないので対象外。

**台帳の欄**(`config/projects.yaml` の製品の項に 1 行。台帳を読む道具の一部は 1 行ずつ読むゆえ、入れ子にしない):

```yaml
    main_flow_check: "manual 2026-12-25 806c53ae"   # 値(auto=自動・manual=手・none=無し)、読んだ日、読んだ製品の commit の頭 8 字
```

**根拠の file**(`config/main_flow_evidence.yaml`。台帳は git で追わぬゆえ、根拠はこの追う file に書き、履歴を残す):

```yaml
products:
  my-product:                                   # 製品の id
    value: auto                                 # auto・manual・none
    read_at: "2026-12-25"
    commit: "0123456789abcdef0123456789abcdef01234567"   # 読んだ製品の commit(40 字)
    flow: "予約を作って、公開して、取る"          # 主な流れの 1 文
    watch:                                      # 古びを見る file の路(製品の repo の中)
      - tests/flow/booking_test.go
    tests:                                      # auto のみ。主な流れを受け持つテストの名の並び
      - TestBookingFlow
    breaks:                                     # auto のみ。壊して落ちた記録(1 つ以上)
      - change: "取消の後に枠を戻す行を消した"   # 壊した中身
        test: TestBookingFlow                   # 落ちたテスト
        line: "落ちた行を log のまま貼る"
```

`manual` は `tests`・`breaks` の代わりに `procedure`(手順の在り処の file と節・何を打ち何が出れば良いか)を、`none` は `reason`(理由)を持つ。台帳の 3 つ(値・日・commit の頭 8 字)は、根拠の file の `value`・`read_at`・`commit` と揃える。食い違うか形が崩れれば「読めぬ」とする。

**値の決め方**:

| 値 | 当たる時 |
| --- | --- |
| `auto`(自動) | 主な流れを通すテストがあり、わざと壊して落ちた記録(`breaks`)が 1 つ以上ある。記録が無ければ、テストがあっても `auto` にしない |
| `manual`(手) | 手で確かめる手順があり、何を打ち何が出れば良いかまで書いてある |
| `none`(無し) | どちらも無い。理由を書く |

- 壊す試しは使い捨ての写しの上で打ち、製品の main は変えない。
- **古び**: `watch` の file が、記録した commit と今の main で違えば(記録した commit が main の歴史に無い時も)、知らせを出し、読み直すまで `auto` は `manual` と同じに扱う。`watch` には記録の commit に在る file を書く(無い路は変わりを拾えない)。`watch` を空にできるのは `none` だけ。今効く値は `python3 scripts/factory/main_flow.py <製品の id>` が 1 行で出す。限り: テストの file が同じでも、製品のコードの変化でテストが主な流れを通らなくなる場合は、これでは分からない。
- **拒む所**: 欄が無い・形が崩れる・根拠の file に項が無い・台帳と根拠が食い違う製品は、起票の道具 `file-contract` が新しい契約を書く前に拒む。止まるのは新しい契約の起票だけで、本文の直し(`pr-write edit-issue-body`)・`assign-contract`・鍵の発行・push・審・照らしは止めない。新しい製品は `none` で始められる。あわせて、毎日の読み(`test-duty-watch`・`docs/factory/schedule-daily.md`)が欄の欠けと古びを知らせる。台帳を手で書くこと自体は止められない。

**移す順**(今の登録を壊さぬ順):

| 順 | する事 | 壊れるか |
| --- | --- | --- |
| 1 | 欄を「あってもよい欄」として雛形と手順に足し、毎日の読みと台帳の読み手が欄を読み飛ばせるようにする | 壊れない |
| 2 | 今の台帳の製品の項に値を書き、根拠の file に項を足す(環境の repo の項は除く) | 道具の働きは同じ。台帳の写し(`/etc` の下)と違うと出るので、殿の手の `sudo` の行が 1 回要る |
| 3 | 毎日の確かめで、欄の欠けと古びを知らせる | 何も止まらない |
| 4 | 欄が無い製品の契約の起票を拒む。台帳の見本を書く初期設定の script と登録の手順も同じ版で直す | 2 が済んでいれば壊れない |

`fixes_pr` は起票の道具 `file-contract` が欠け・形の崩れ(正の整数の並びでない・重複・キーの二重・yaml の塊が 1 つでない)・要約の「直す対象」との食い違いを拒み、issue を作らぬ(fail-loud)。本文を後から `pr-write edit-issue-body` で差し替える時も同じ関数 `summary_gate.fixes_problem` で照らす(429a・429f)。製品の repo の issue form(`docs/factory/contract-issue-form.yml` の案)への写しは契約で流す(cmd_429 の外)。

契約の lint(`rerun-verify.sh --lint-contract`。`file-contract` と `pr-write edit-issue-body` が書く前に内から呼ぶ)は、`run:`・`rule` 等の値に残った `<…>` の場所取りを、大小の字とも拒み、拒む時は場所(欄と字)を 1 行で示す(cmd_459・将軍の決め 2026-12-14・守りを締める向き)。`edit-issue-body` は `--filed` で id の行の穴も塞ぐ。同じ lint は、`run:` のうち出力の並びが機械で替わる命令(並べ替えの無い再帰の grep・`find` など)も拒み、基準の id・命令・直し方(`git grep`・`git ls-files`・`| LC_ALL=C sort`)を 1 行で示す(2026-12-23・守りを締める向き。見分けの線と見逃す形は script の注)。`--emit` と `--check` は見ないゆえ、起票済みの契約と開いた PR の CI は落ちぬ。製品の repo の `rerun-verify.sh` の写しは変えておらぬ(製品の CI へ写すなら後の契約で)。

stop_when で止まった契約は、将軍が原因を分ける。契約の不備(範囲や基準が足りない)なら契約を直し、approved を外して殿の再承認を待つ(peak-sim の中身の契約なら、画面の Claude が直した契約を判じて付け直す。2026-12-06 改め。16:00 以後(殿の決め factory142)は付け直すのは殿の手で、画面の Claude は読みと助言だけ)。技術的な詰まりなら escalated を付け、将軍が推しの道で決める(殿に上げるのは 6 つに当たる時と割れた時だけ。2026-12-03 改め)。PR が開いた後に承認を付け直した時は、「承認を付け直した後の照らし直し」の項の順で同じ head の検査を走り直してから先へ進む(2026-12-15)。足軽が stop_when で止めて上げた件のうち、作業を続ける時は、続ける前に契約の持ち主の記録(契約のイシューのコメント。英文は軍師が下書きし、殿が書く)を殿へ decision で頼む。審の書きの枠(契約 1 件に 4 回・殿の決め factory89 ③A)は、この手でも越えられぬ(2026-12-22 改め・将軍の決め cmd_507)。

契約を起票する前に、作る者が実に満たせるかの当たりを付ける(三照らし)。試しの作り(使い捨ての写しの上)の差分から、件ごとの表(今の行・作った後の行・払いの物差し・当てる判定基準)を書き、静的な verify の command を base と試しの作りの両方で先に打ち、本文の参照と項どうしの食い違いを照らす。軍師の QC がその表と出力を見た後に起票し、approved の付け直しを減らす。作りで「字は満たすが証しが足りぬ」型が出た時は、PR の本文で証しを足し、契約は改めぬ(approved を外さぬ)。字そのものの穴は、今までどおり契約を直し approved を付け直す。(出典 cmd_397・殿の命 factory83)契約の本文の差し替えは陣が `scripts/factory/pr-write <project_id> edit-issue-body` で打ち(`approved` は道具が外す)、画面の Claude の手は `approved` を付けるだけにする(殿の命 factory82、2026-12-06)。

PR の head で取れぬ証し(マージの後・schedule でしか出ぬ物)は契約の evidence: に書かず、任意の欄 after_merge: に書く。家老がマージの後に読み持ち主へ報せ、自動マージ(ダーク)はこの欄を持つ契約を判じで外す。契約を起票する前の三照らしで、各 evidence が PR の head で取れるかを、似た過去の PR の check runs で確かめる。(cmd_462・将軍の決め 2026-12-15)

三照らしには、次の項も足す(cmd_468・将軍の決め 2026-12-17・journal S-110)。契約の Choice が、製品に外の実行(外の program の呼び)・外へのつなぎ(網・外の repo)・削除をさせるかを見る。させるなら、製品の repo の自動レビューの点検表(`docs/review-checklist.md` の「Security in this product」等の製品の行)に、その事の決まりがあるかを照らし、あればその行を表に貼る。無ければ、その契約より先に決まりの契約を出す。実例は factory-lens の契約 #13(改善の前後の比べ・Choice が git を呼ぶ)で、承認の後の PR #14 の審 回 1 が「git を呼ぶ事の決まりが点検表に無い」ゆえ判断できず、決まりの契約 #15 を後から出し、殿の承認・Approve・マージを経てから PR #14 に取り込み直して審 回 2 で可となった。点検表は持ち主の Approve が要る file ゆえ、決まりの契約も殿の承認とマージを経るが、殿の手が増えるのではなく、承認の後に判断できずで付け直す手を前へ移すだけである。

製品の repo への写し(issue form・rerun-verify.sh)は後の契約で流す(cmd_462)。

`verify: test` の基準の evidence は、試験の全ログを求めない。決まった 1 つの絞りの呼びと、その呼びが出す物の全てと、head の commit id にする(cmd_464・将軍の決め 2026-12-15・軍師 analysis_464evid)。残す行は 6 つ。
- 上位の試験ごとの結果の行(名指しの有無を問わぬ)
- 落ちた・飛ばした下位の試験の行
- package ごとの行
- panic の行
- `go test` の終了コード
- 全ての深さの結果の数の行

照らし方は次のとおり。
- 基準が名指した試験と、名指しの無い試験(新しい試験・前の契約の試験)は、上位の行で見る。
- SKIP・FAIL は、行が無いことと数の 0 で見る。
- 下位の試験の例の集まりは、差分の試験の code で見る。

PR の本文と契約を次の job へ渡す 100,000 byte の枠(`contract-of-pr.sh` の出力)は替えない(枠を広げれば、審へ渡す量の守りを緩める)。
契約の検査の枠(100,000 byte)に、PR の本文と契約の yaml がどれだけ余りを残すかは、陣の手元で `scripts/factory/pr-size` が前もって数える(足軽の作りの後に必須・軍師の QC で独立に打ち直す・余り 20,000 未満で警告・10,000 未満は PR を開かず本文を縮める)。起票の時は `file-contract` が契約の yaml の塊 13,000 byte 超で WARNING を出す。枠は替えない(将軍の決め S-109、2026-12-17、正本は `docs/factory/local-checks.md`、cmd_467)。
Go の製品の evidence の項は、下の字のまま写す(基準の名だけ替える)。呼びの `GOTOOLCHAIN` には、製品の go.mod の `go` の行の版を明に書く(下の字の `go1.27.5` は例で、製品の版に合わせる)。`local` のままでは、手元の Go が go.mod の版に満たぬと打てず、審が呼びを字のまま打つ時に止まる。CI の setup-go が同じ版を置くゆえ、明に書いても切り替えは起きぬ。同時実行の試験(名に Concurrent を持つ試験)を持つ契約は、審が『走りの繰り返し』(点検表 P6)を読めるよう、その試験だけを `-count=3` で打つ 2 つ目の呼びを evidence に足してよい(下の字の `-count=1` の呼びは残し、変えぬ。cmd_500 の家老の決め)。
他の言語の製品は、同じ 6 つを残す呼びを、その製品の次の契約で定める(S-109 で改め)。
審が下位の行の欠けで判じかねたら、契約を改めず、PR の本文で証しを足す(上の三照らしの「字は満たすが証しが足りぬ」型)。

```yaml
evidence:
  - |-
    For the test criteria C4, C5, C6 and C7: the commit id of the head commit, the command below run on a checkout of that commit, and all that it prints, unedited. From the output of go test -count=1 -v ./... it keeps only the result line of each top-level test, the result line of a subtest that failed or was skipped, the line of each package, a panic, the exit status of go test and the count of the results at every level; each test that the rules of C4 to C7 name has its own --- PASS line there.
    (GOTOOLCHAIN=go1.27.5 GOPROXY=off go test -count=1 -v ./... 2>&1; echo "go test exit: $?") | awk '/^ *--- PASS: /{p++} /^ *--- FAIL: /{f++} /^ *--- SKIP: /{s++} /^--- /{t++} /^--- (PASS|FAIL|SKIP): |^ +--- (FAIL|SKIP): |^(ok|FAIL|[?])([ \t]|$)|^panic: |^go test exit: /{print} END{printf "tests: %d top-level; at every level %d passed, %d failed, %d skipped\n", t, p, f, s}'
  # 上の項は試験が通る事の証し。`tests:` を置いた基準には、落ちる事の項も要る(直しか新しく作るかで 1 つ)
  - "C4, C5, C6 and C7 (fails when broken): one sentence for each change made in a scratch copy that is not committed, with the test and the assertion that fails and the line the failing run printed."
  # 直しの時はこちら: "C4 (fails before the fix): the base commit id, and the go test command limited with -run to the new test, run on a checkout of the base to which only the new test file of the head is added, with the lines it prints that name a failed test or the assertion that failed."
```

### `verify: command` の打ち直し(2026-12-09 改め・cmd_430・殿の決め factory115 ④)

契約の `verify: command` の基準を、製品の CI が PR の head で打ち直し、本文に貼られた出力と照らす。貼った出力の偽り(打っておらぬ出力・別の head の出力)を機械で落とすため。設計は軍師の `queue/reports/cmd430_verify_rerun_design.md`。

- **契約の欄**(`verify: command` の基準だけに足す。他の型の基準には持たせぬ):

| 欄 | 役割 |
| --- | --- |
| `run` | CI が打つ字(そのままのコマンド)。`rerun: false` とどちらか一方をちょうど持つ(両方・どちらも無しは契約が読めぬ扱いで落ちる) |
| `rerun` | 書くなら `false` だけ(`true` の明記は落ちる)。CI で打てぬ基準(網や外のデータで日ごとに替わる物・CI の走りそのものを読む物・30 分を超える物)に付ける |
| `rerun_reason` | `rerun: false` の訳(空でない字)。承認する人が字で見る |
| `mask` | 任意。揺れる字(時刻・時間)を伏せる正規表現。行ごとに当て、当たった所を伏せ字にする。10 個まで。空に当たる式・何にでも当たる式・語を 1 つずつ伏せる式(`\S+`・`[a-z]+` 等)・式として読めぬ物は落ちる。承認の対象の字 |
| `timeout_minutes` | 任意。基準 1 つの時間の上限(1〜30・既定 10)。基準の上限の和が 50 を超える契約は打つ前に落ちる |

- **雛形の CI**: `ci.yml` に job `contract` と `verify` を足し、集約の `ci` の `needs` に入れる。必須の検査の名(`ci`)は替わらず、ルールセット・`ci-attest`・`security` も替えぬ。
  - `contract`(権は read だけ): 枝 `ctr-<N>-…` と本文の `Closes #N` から契約の issue を定め、`approved` が持ち主の手で付き、その後に本文が直されておらぬことを API で照らし、契約の本文と PR の本文を 1 つの出力で渡す。コマンドは打たぬ。契約でない PR(枝が `ctr-` で始まらず、作者が持ち主か dependabot)は「打つ物なし」で 0 で終える。job を `if:` で飛ばさぬ(`ci` の集約は skipped も落とすため)
  - `verify`(権は `contents: read` だけ): PR の head を checkout し、`run:` を決まった環境(空にした環境変数・一時の HOME・UTC・色なし)で打つ。契約の有無の印は `true` なら照らし、`false` なら注記で通し、それ以外(空を含む)は落ちる
  - どちらも、PR の head が書き換えうる `scripts/ci/contract-of-pr.sh`・`scripts/ci/rerun-verify.sh` ではなく、**base の commit の物**を取り出して打つ(head が打ち直しを丸ごと飛ばせぬように。base に無い初めの PR だけ head の物を注記つきで使い、その PR は `scripts/ci/` を足すゆえ CODEOWNERS の持ち主の承認で見る。base の commit が読めぬ時と、路は在るのに取り出せぬ時は止まる(fail closed・2026-12-10 cmd_436)。head の物へ落ちるのは、base の commit が読めてその木に路が無い時だけ)
  - `test` の件数の検査も同じ形で、base の commit の `scripts/ci/check-test-count.sh` を取り出して打つ(2026-12-10 cmd_439。根を自分の位置から決める script ゆえ、写しは `scripts/ci/check-test-count.base.sh` に置く。base に路が無い時だけ head の物を注記つきで・base が読めぬ時と取り出せぬ時は止まる。書き出しの前に `rm -f scripts/ci/check-test-count.base.sh` で古い写しや link を消す 1 行を置く(2026-12-10 cmd_439・peak-sim の写しと同じ字に揃えた。PR が埋められる checkout の中へ書くため、書き出しが別の場所へ行かぬように))。`verify` の「契約なし」の注記は、push の走りでは push の字(`this push has no pull request contract to rerun, …`)を言う
- **照らし方(「同じ」の定め)**: 終了コードは完全一致(時間切れは落ち)。出力は stdout と stderr を 1 本にし、正規化(CRLF を LF に・色の字を消す・checkout の根と一時の dir の路を印に替える・契約の `mask:` を当てる・行末の空白と末の空行を消す)の後の**全文一致**。要の行だけの照らしは採らぬ(選んだ外に偽りを置けるため)。揺れは承認を経た `mask:` でだけ伏せる。違えば最初に違う行の番号と両方の行(200 字まで)を出して落ちる。1 基準の出力は 200 行か 16 KiB まで
- **本文の塊**: `run:` を持つ基準ごとに、`scripts/ci/rerun-verify.sh --emit` が出す囲み(開きの行が `verify-output <基準 id> head=<40 字> base=<40 字> exit=<n>`)を本文へ貼る。手で書かず直さぬ。塊の欠け・同じ id の 2 つ目・知らぬ id・`rerun: false` の基準の塊・`head=` が PR の head と違う塊は落ちる
- **本文を直してから push する順**: 新しい commit を手元で作り、`--emit` でその head の塊を作り、`pr-write edit-body` で本文を替え、それから push する(`synchronize` の走りが替えた本文を API で読む)。CI は本文の直しだけでは走らぬ(`pull_request` の既定。`edited` を足すと審の照らしの縛りに触れる)ため。`pr-write edit-body` は、塊を替え、かつ新しい塊の `head=` が今の head のままの本文を拒み、`open` は塊の `head=` が開く枝の head と違えば拒む。`file-contract` と `pr-write edit-issue-body` は、起票と差し替えの前に欄を検め(`rerun-verify.sh --lint-contract`)、欄の欠けた契約を書かぬ。この検めは、並びが機械で替わる `run:` も書く前に拒む
- **自動マージの判じ C3 の締め**(`scripts/factory/dark-judge`): ① 基準に `rerun` の欄が 1 つでもある契約は not_dark(貼りを機械で照らせぬため)。② 本文の塊の `head=` が全て PR の今の head でなければ not_dark(読めぬ塊も)。③ 本文の最後の直しの刻(`lastEditedAt`)が、head の `ci` の check run の開始より後(同じ秒を含む)なら not_dark(CI が緑の後に、`head=` を据えたまま塊の字だけを替える直しを塞ぐ。cmd_430 の 430j で入った。正本は `dark-judge` の字)。どれも締める向きだけ。人のマージは `instructions/karo.md` の項 27 の (v) が ② と同じ照らしをする
- **自動マージの判じ C3 の締め・終了コード**(`scripts/factory/dark-judge`・2026-12-23): 本文の `verify-output` の塊のどれか 1 つでも `exit=` が 0 でなければ not_dark(`exit=` の欄が読めぬ塊も)。CI の照らしは、貼った終了コードと出力が打ち直しと同じかを見るだけで 0 を求めぬため、失敗の塊を貼った PR は人へ回す。締める向きだけ。
- **自動マージの判じ C4 の締め**(`scripts/factory/dark-judge`・2026-12-15・journal S-106): 承認の後に契約が動いておらぬことの 2 つの止め(編集・コメント)に、条件 K を足す。契約の承認が head の `contract` の check run の開始より後(同じ秒を含む)なら not_dark、読めぬ・該当の check run が無い時も通さぬ。条件の数と名は増やさぬ。定めは下の「承認を付け直した後の照らし直し」の項。
- **雛形の PR の型の注(`verify: test` の基準・2026-12-10 cmd_445・将軍の決め)**: 注は「確かめておらぬ基準は fail」と書く一方、自動マージの判じ C3 は「本文は CI の前に完成させよ」を求める。ゆえに `verify: test` の基準は、CI の前の本文では永久に pass にできなかった(cmd_442 の PR #64)。雛形 `.github/pull_request_template.md` の注に 1 項を足し、`verify: test` の基準の result は **head の commit の写しでの手元の走りの証し(打った字・出力・その commit id)**で pass / fail を書くことにした。CI の `test` の成否は必須の検査が強いので本文に書かず、CI の後に本文を直さぬ。審の観点表(`docs/review-checklist.md`)の C5 にも同じ読みを 1 文足した(証しは head の commit のもの・CI の結果が本文に無いことを否の理由にせぬ。観点は緩めておらぬ)。打った字は、契約の evidence が呼びを名指す時はその字のまま打ち、出力はその呼びが出す物を全て貼る(試験の全ログを貼らぬ。雛形の注にも 1 文を足した。cmd_464)。製品の写し(peak-sim・portforio-v2)は今の雛形と同じ字で、写すかの判じは別に行う。
- **`pr-write edit-body` は head の検査が走り始めた後は止まる・ただし `--before-push` の道がある**(cmd_445・足軽1 の 445a・445a2 で `--before-push` を足した): 本文を直すと C3 が ng になる(`lastEditedAt` が head の `ci` の開始より後になる)ゆえ、旗なしの `edit-body` は、PR の今の head の検査が走り始めておれば止める(push の後の本文の直しを止める)。止めを通す道は 2 つ。**(a) `--before-push <新しい head の 40 字>`**: その sha が今の head と違い、本文の `verify-output` の塊の `head=` が全てその sha なら、止めを飛ばして書き、次に push せよの NOTE を出す(正しい道=新しい commit → `--emit` → `edit-body --before-push` → push。新しい head の検査は push の後に走るので、書く時に C3 は崩れぬ)。**(b) `--after-ci`**: 人がマージする PR で、走りの後に書く道(自動マージにならぬ WARNING を出す)。2 つの旗の同時は終了 2。字の注意でなく、道具と雛形で塞ぐ。正確な字は `scripts/factory/pr-write` の頭の注を正とする。
- **守り**: 必須の検査(`ci`・`security`・`ai-review`・`ci-attest`)・ルールセット・App の権・hook・deny・push の通し条件は替えぬ。足すのは 1 つの job の読みの権だけで、PR の head の code は今も `test.sh` で CI の中で打たれており、契約の字を打つことで CI の中でできることは増えぬ。ゆえに 6 つの 3 に当たらず、殿へ上げぬ(journal の同日の DECISION 行)。製品への写しの PR は CODEOWNERS(`/.github/`・`/scripts/ci/`)の持ち主の承認を経る(今までの道)
- **観点表の A06 の行(2026-12-10 cmd_438・殿の命 factory138 の念)**: 雛形の製品の節の A06 の行に、`verify` の job を受ける CI の文(7 つの条件。portforio-v2 の契約で入れた字・サイト固有の頭の 1 文だけ `TODO(product)`)を書き込んだ。既にある製品へ後から写す時は、**写しの契約より前に**この行を main へ入れる契約を立てる(審は base の観点表しか読まぬ=`reviewer-interface.md` §3-3。写しの PR の中で足しても、その PR の審は古い行で `cannot decide` になり `ai-review` が failure のまま)。写しの PR を開いた後に main が進んだら、取り込みの push の後に `pulls/<番号>` の `.base.sha` が新しい main かを GET で確かめ、古ければ `request-review` を呼ばぬ(手順は `templates/factory-product/ADD-PRODUCT.md` の観点表の節。出どころ `queue/reports/cmd436_a06_analysis.md` §4)。
- **製品への写し**: 雛形の後に、製品ごとの契約で流す(cmd_430 では写さぬ)。写す前から開いている契約には `run:` が無く `ci` が落ちる(閉じる向き)ゆえ、写す前に数え、`run:`(か `rerun: false` と `rerun_reason:`)を足して承認を付け直す(雛形の `ADD-PRODUCT.md` の 1-4)。portforio-v2 の開いた契約 #8 の本文を陣が直す時も `run:` が要る(今は直さぬ)
- **残り**: 実の GitHub で走らせておらぬ物(ubuntu の runner の `python3` で `import yaml` が読めるか・`GITHUB_TOKEN` の `issues: read` で `lastEditedAt` が読めるか・actionlint と zizmor の走り・手元と runner の出力の一致)は、製品への写しの契約の試しの PR(正しい塊で緑・出力を 1 字替えて赤・塊を消して赤・`approved` を外して赤)で見る。`pr-write` を通らぬ本文の書き(`gh-factory` の api を直に使う)は陣の決まりで禁じておる。機械で塞ぐ案(塊の sha256 を check run に出しマージの前に照らす)は入れておらず、据え付けか条件の足しが要る

### 本文の頭の要約(2026-12-09 改め・殿の決め factory115 ①)

契約(issue)と PR の本文は、**1 つ目の節**に、承認とマージを判断する人(殿)が読める要約を、平易な現代の日本語で置く。基準・コマンド・sha256 などの詳細は、この節の下に今までの形のまま置く。略語と古風な言い回しは使わぬ。

```markdown
## 判断のための要約

- **何を変えるか**: (1〜2 行)
- **なぜ**: (契約の目的とのつながり)
- **気にすべき点**: (本番に出るか・守り(権限・検査・秘密の扱い)に触れるか・個人情報(本名・経歴・連絡先)に触れるか・費用が増えるか。当たらぬ物は「触れない」と書く)
- **直す対象**: (契約のみ。契約の yaml の `fixes_pr` と同じ番号を `#12`・`#12・#15` の形で書く。修正でなければ「なし」)
- **AI レビューと確認の結果**: マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。 (PR のみ。この 1 文を一字一句そのまま書く=下)

## 詳細
(契約なら yaml の塊など。PR なら雛形の「Contract」以下)
```

| 本文 | 項 | 道具が拒む時 |
| --- | --- | --- |
| 契約(`file-contract`・`pr-write edit-issue-body`) | 何を変えるか・なぜ・気にすべき点・直す対象の 4 つ(2026-12-09 に 3 から 4 へ・殿の命 factory126) | 節が無い・1 つ目の節でない・見出しが 2 度・項が欠ける・順が違う・同じ項が 2 度・項が空 + 直す対象の形違い(`なし`・`#12`・`#12・#15` 以外・0・重複)と yaml の `fixes_pr` との食い違い |
| PR(`pr-write open`・`edit-body`) | 何を変えるか・なぜ・気にすべき点 + AI レビューと確認の結果の 4 つ(「直す対象」は持たぬ) | 同上 + 4 つ目が決まった 1 文と違う(1 字違い・結果の値を書いた・行を足した) |

- 見出しは `## 判断のための要約` の 1 つに決める(訳: 判断のための要約)。項は `- **項の名**: 中身` の行で始め、次の空行・次の項・見出し・コードの囲みまでが 1 つの項。HTML の注記(`<!-- -->`)は読まぬ(雛形の穴は注記だけゆえ、埋めぬ本文は「項が空」で拒まれる)。項は字か数字が 1 つ以上あれば空でない。
- 道具は形だけを見て、書く前の GitHub へは何も送らず拒む(終了 1・`ERROR:` の 1 行・本文の字は出さぬ)。中身の真偽は道具では見ぬ。見るのは審で、観点表 R1 の「要約が差分と契約の判定基準に食い違わぬこと(誇張・省略は否)」。`pr-write close` の訳には掛けぬ。検査の実体は `scripts/factory/summary_gate.py`。
- 契約を読む道具への影響: `dark-judge` は「```yaml」で始まる行がちょうど 1 つ・PR の本文の閉じる語(`Closes #N`)がちょうど 1 つを求め、`file-contract` は `id: ctr_<issue number>` の行がちょうど 1 つを求める。要約にこの 3 つの字を書かぬ。
- 審の判定は要約に書かぬ: 本文を書き換えると、マージを頼む前の当て木の「本文の sha256 が可を出した回と同じ」(S-94)に合わず、審を呼び直すことになる。4 つ目の項は、PR を開く時に決まった案内の 1 文(「マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。」)で書き、結果の値は書かず、後から本文を変えぬ。`pr-write` が字を検める(将軍の決め shogun_decision_20261209_1326・S-98)。審の判定は PR のコメントと `ai-review` の状態、検査の結果は `ci-attest` の状態で見せる。自分で確かめた結果は詳細の節へ書く。
- 2026-12-09 14:35 画面の Claude が可とした(殿の命 factory117)。
- すでに開いた PR(要約の無い本文)の `edit-body` も、要約を足した本文でなければ拒まれる。
- 契約の「直す対象」は、承認する人が要約で目で確かめる物で、yaml の `fixes_pr`(集計ツールが機械で読む物)と食い違えば起票の前に止まる。要約だけ・yaml だけでは、一方の誤り(空のまま・誤った番号)が機械でも人でも拾われぬため、両方に持たせて照らす形を採った(軍師 429a の QC が筋を確かめた)。PR の側に重ねぬのは、PR の 4 項は決まった形で、直す PR は契約の `Closes` で結ばれているため。

### ラベル

- 殿だけが付ける: `approved`(割り振りのスクリプトが、付けたのが殿のアカウントかを GitHub の記録で確かめる。殿以外なら止める。この止めは変えぬ。peak-sim の中身の契約は、画面の Claude が判じて殿の Chrome で付ける=殿のアカウントの操作として通る。2026-12-06 の決め。16:00 以後(殿の決め factory142)は殿の手で付け、画面の Claude は付けぬ)
- エージェントや仕組みが付ける: `contract`、`dark`、`light`、`escalated` などの状態ラベル

## リポジトリと作業場所の配置

起動方式は現行どおり、全員が将軍のディレクトリを根にして起動する(A)。製品の登録簿と製品ごとの守りごとは、既にある `config/projects.yaml` と `context/<project>.md` を使い、新しく作らない。

### 調査で分かった現状(2026-12-01)

出典: `~/factory_survey_20261201.md`

- 10体とも将軍のディレクトリを根に起動している。hook 5本(push の止めを含む)、deny(調査時 48 件。件数は `.claude/settings.json` が正)、CLAUDE.md、受信箱、識別(`@agent_id`)はすべて将軍のディレクトリと tmux に結びついている
- 製品リポジトリは根の外から絶対パスで触っている。場所は `config/projects.yaml` の path と task 本文で渡している
- 製品ごとの守りごとは `context/<project>.md` にある。peak-sim・advisory-runbook には CLAUDE.md・`.claude/` が無い(調査報告による。cmd_329 では縛りで未照合)。portforio-v2 には Next.js の定型の CLAUDE.md・AGENTS.md があるが、陣の守りごとではない(cmd_329 F4 X1)
- 足軽は製品の main に直接 commit している。ブランチと PR を使う流れは無い

### 足軽を製品の worktree で起動する案(B)を採らない理由

- hook は `${CLAUDE_PROJECT_DIR}/scripts/…` で呼ばれるため、根が製品だとスクリプトが見つからない。push の止めは fail-closed なので、その場合は Bash 全体が止まる
- deny・受信箱・識別をすべて製品側か `~/.claude` へ移す必要があり、移すこと自体が大きな整備になる

### 方針

- 起動: 現行どおり(A)
- 登録簿: `config/projects.yaml` に remote・既定ブランチ・検査コマンド・言語と検査道具の項目を足す
- 持ち主の作業木が別に在る製品(cmd_529・将軍の決め 2026-12-25): 陣専用の別の clone を `~/projects/factory/<repo>` に置いて登録簿の `path` にし、持ち主の作業木は `leak_scan: true` の行として足す(内部語の関門は登録簿の `path` で守る repo を決めるため、`path` を替えるだけだと持ち主の push が関門の外になる)。陣は持ち主の作業木に、読みのほか触れぬ
- 製品の守りごと: `context/<project>.md` をそのまま使う
- 作業場所: 契約ごとに worktree を切る(`/home/nishikawa/worktrees/<repo>/ctr-<issue番号>`)。main への直接 commit をやめ、ブランチから PR を出す流れに変える
- 足軽への渡し方: task 本文に worktree の絶対パスを書く。スクリプトは絶対パスで呼ぶ(相対パスで通知が飛ばなかった cmd_252 の教訓)
- 登録簿にない製品の契約は、割り振りの段階でエラーにして止める
- 契約を作り直す時の古い枝: 同じ issue の未マージの古い ctr の枝は `worktree.sh retire <project_id> <issue番号>` で `archive-<元の名>` へ改名して退かす(cmd_459・将軍の決め 2026-12-14)。改名だけで枝は消さず(`-d`・`-D` を使わぬ)、手元の ref に留まり GitHub の枝・remote には触れぬ(GitHub 上のデータの削除は殿の判断の範囲)。`archive-` の名は案Q の push の許し(`ctr-<N>-<名>` の形だけ)に当たらぬ。その枝の worktree がまだ在れば retire は止まる=`remove` の後に `retire` の順で打つ
- マージ済みの worktree の外し(cmd_481・殿の決め 2026-12-18・D002 の例外): 陣が git worktree を外してよいのは、(i) `~/worktrees` の下にあり、(ii) 製品の clone の `git worktree list` に登録され、(iii) `scripts/factory/worktree.sh remove` を通す、の 3 つを全て満たす時だけ。`rm -rf` と `git worktree remove --force` は使わぬ。例外はこの 3 つの条件の内だけで、他の D002 の禁は変わらぬ。正典は `instructions/common/forbidden_actions.md` の「D002 の例外」

## GitHub権限とルールセット

エージェントには殿と別の身元を与え、できることを最小にし、mainへの入口はGitHubの設定で固める。エージェントが何をしても、ルールを満たさない変更はmainに入らない状態を作る。

### 身元と権限(GitHub App)

- GitHub App を作り、製品リポジトリだけにインストールする。殿のトークンは使わない(誰が承認したかを区別するため)(2026-12-03 改め: 本陣にも push のためだけに入れる。「決定済み」の項)
- bot アカウント+fine-grained PAT を採らない理由: 製品リポジトリは殿の個人アカウントの持ち物で、bot は協力者の立場になる。fine-grained PAT は協力者として参加するリポジトリへの書き込みに使えないため、権限を絞れない classic のトークンになってしまう

| 権限 | 設定 | 理由 |
| --- | --- | --- |
| Contents | 読み書き | ブランチ作成・push |
| Issues | 読み書き | 契約の起票・更新 |
| Pull requests | 読み書き | PR作成・レビューコメント |
| Commit statuses | 付与しない | AIレビューの結果のステータスは審の App が返す(C3 の案丙)。この App からは L6 で外した(2026-12-05 17:08)(`docs/factory/setup-reviewer.md` の「8. L6」) |
| Workflows | Read and write(殿の決め 2026-12-07 factory89 ①・付与 15:51 JST・発行の script の頼みは 2026-12-07 19:56 に据え付け済み。頼むのは `factory: true` の製品の `git` の発行だけで、本陣と `gh` の発行は頼まぬ) | `.github/workflows/` を変える製品の契約の枝を案Q の形で押す。その PR は code owner の承認までマージできぬ(経緯: 前は「付与しない」=CIの定義をエージェントが書き換えられないようにする。段階 6 でも付けぬ=殿の決め B1、2026-12-03) |
| Administration | 付与しない | ルールセットを外せないようにする |

製品の PR を開く・本文を直すのは `scripts/factory/pr-write`(open・edit-body)を通し、送る前に題と本文へ内部語の関門(`scripts/githooks/common/leak_gate.py`)を当てる。`gh-factory` の api を直に使って書かない。閉じるのは `pr-write <id> close <PR番号> <訳の file>`(訳は本文の末尾に足して関門を通す。コメントにせぬ)。契約(イシュー)を、起こし直した先の契約を名指して閉じるのは `pr-write <id> close-issue <issue番号> <先の契約の issue番号> <訳の file>`(cmd_508。止め=閉じるイシューが open・contract・App の作・先の契約が contract で別の番号・先の契約に頭の枝 `ctr-<先の番号>-` の PR が open か merged。書き=訳と決まった 1 行 `Superseded by #<先の番号>.` のコメントを 1 つ → イシューを `closed`・`not_planned` にする(PATCH は state と state_reason だけで、殿が approved を付けた本文は書き換えぬ)→ 読み返しで本文の sha256 が閉じる前と同じと確かめ、1 行 `<番号> closed not_planned superseded-by=<先の番号> comment=<URL> body-unchanged=yes` を出す。コメントの後に閉じが落ちた時は、同じ訳の file で打ち直す=同じコメントは 2 つ書かぬ)。陣は PR のコメントと `ai-review` の status を書かない。どちらも書くのは審の App だけとする(L5 から。家老が `scripts/factory/request-review` で起こす審が書く。`docs/factory/reviewer-interface.md`)。`pr-write comment` は今の手順では使わず、要る時は将軍の決めを経る(2026-12-04)。

### トークンの扱い

トークン(有効期限1時間)は作業の間ずっと持たず、GitHub を操作するその瞬間に発行する。作業が何時間かかっても期限切れは起きない。

- git の push は credential helper で、呼ばれるたびに秘密鍵から新しいトークンを発行して渡す
- gh や API の呼び出しも、発行してから呼ぶラッパーを通す
- トークンを環境変数や remote の URL に書き込まない(書くと1時間後に切れ、ログにも残る)
- 発行に失敗したら、理由を書いたエラーで止める(fail-loud)
- 何かあれば殿が GitHub 上で App を Suspend する

### 鍵の境界(2026-12-02 決定)

エージェントは殿と同じ Linux ユーザーで bypass モードで動くため、同じユーザーのファイルに置いた鍵は deny では守りきれない。そこで OS の利用者の境界で分ける。

- 専用の Linux ユーザー(例: `ghapp`)を作り、GitHub App の秘密鍵はそのユーザーだけが読める場所に置く(権限 600)
- トークン発行のスクリプトを root 所有で置き、sudoers で「殿のユーザーが `ghapp` としてこの1コマンドだけをパスワードなしで実行できる」ようにする
- スクリプトは登録簿(`config/projects.yaml`)の対象リポジトリだけ、必要な権限だけに絞ったトークン(有効期限1時間)を返す。秘密鍵は返さない
- git の credential helper と gh のラッパーが、このスクリプトを呼ぶ。常駐プロセスは置かない
- エージェントが直接 `sudo` を打つことは今の deny のまま禁止。トークン発行だけが sudoers で許された細い通り道になる
- root 権限が要る設定(ユーザー作成・sudoers・鍵の配置)は殿が手で行う。スクリプトと手順書は将軍が用意する
- 殿へ渡す据え付けの打つ行は、`scripts/factory/preview-install`(sudo なし。据え付け済みの物と正本を比べ、差の file・呼ばれる script・`y` の数を出す)の出力に拠り、予告に無い差か予告より多い `y` が出たら打たずに止める(殿の命 factory77、cmd_405、2026-12-06)。殿の判じに掛けるのは `STOP:`(読めぬ。終了コード 3)だけで、`not compared:`(鍵・sudoers・内部語の一覧など)は打つ行に名を書くだけ(家老の決め)。鍵の境界の写し直しで入る `issue-token` の差も並ぶ。`flow:` の行が `first setup-key-boundary.sh …` の時は、写し直しの行を先に渡す(2026-12-08 改め: cmd_414。`docs/factory/setup-key-boundary.md` の「打つ行を作る時の予告」)
- 殿の push の鍵(`~/.ssh/id_ed25519_lord`)は対象外。対話で使う鍵なのでパスフレーズが守りになる

### mainの保護(ルールセット)

製品リポジトリの形。本陣(2026-12-03 から App で push する)は force push と削除の禁止だけで、PR は必須にしない(`docs/factory/ruleset-self-push.json`)。

- PRを経由しないとmainに入れない。force pushと削除は禁止
- 必須チェック: CI、`security`、`ai-review`。どれかが通らないとマージ不可(一度動いてからでないと選べないため、段階5で足す)(2026-12-03 改め: `ci` と `security` は段階5で足した。`ai-review` は段階6で一度動いた後(7 日以内に成功して)から足す。画面の操作は claude.ai の Claude が行い、押す前に殿が確かめる。将軍の決め S-71。後から殿が覆せる)(2026-12-06 改め: `ci-attest`(出し手は審の App 6052903)を足した=殿の画面の手 factory66。`ai-review` の出し手は 2026-12-05 から同じ審の App)
- bot(GitHub App)はルールを迂回できない
- CODEOWNERS に殿が判断すべきパス(`.github/**`、依存関係の定義、秘匿値まわり)を殿として登録し、そこに触れるPRは殿の承認を必須にする。承認0件とコードオーナー承認必須を両立できるかは設定画面で確認する

### ブランチ戦略

GitHub Flow(短命の作業ブランチと PR を使うトランクベース開発)にする。develop ブランチは置かない。

```
main(保護) ← ctr-<issue番号>-<短い名前>(契約1件に1本、マージしたら削除)
```

- git-flow の作者自身が2020年に、継続的に出すソフトウェアでは GitHub Flow のような単純な流れを勧めると追記している([A successful Git branching model](https://nvie.com/posts/a-successful-git-branching-model/))
- AWS の DevOps Guidance は、短命の作業ブランチと PR を組み合わせたトランクベース開発を推奨している([DL.SCM.2](https://docs.aws.amazon.com/wellarchitected/latest/devops-guidance/dl.scm.2-keep-feature-branches-short-lived.html))
- ファクトリー固有の理由: develop から main への2段目のマージは、人の判断の関所をもう1つ増やす。レビューの関所を減らす方針と逆になる
- リリースの区切りは SemVer の tag と GitHub Releases で付ける
- 公開の前に手で確かめる工程が要る製品が出たら、その製品だけ release ブランチを検討する

### 手元の守り

- 既存の pre-push hook(秘匿値の照合、全リポジトリ共通)は残す
- 公開前の製品は private にする。peak-sim は既に Public なので、登録簿で factory の製品だけに効く内部語の関門(`scripts/githooks/common/leak_gate.py`、cmd_339)を pre-push に足す(改めた(2026-12-04): 扱う製品は当面公開リポジトリのみ。内部語の関門は必須のまま。「決定済み」の項)

### 現行から変える必要があるもの(調査結果より)

- `pretooluse_git_push_block.sh`(enforce)は、`PUSH_APPROVED=1` の無い `git push` を、Bash の呼びの字に `git push` が見える形で止めている。スクリプトの中での push や変数で分けた形は通る(字面の照合で、止めるのは「うっかり」。`scripts/pretooluse_git_push_block.sh:17-18`)。本当の境界は GitHub 側のルールセットとする。cmd_334 の案Qで、worktree の ctr ブランチを登録簿の HTTPS へ push する1形だけ通し、本陣・main・force は止め続ける(実装はブランチ `factory/push-allow-q`、cmd_338。取り込みは殿が差分を見てから)(2026-12-03 改め: 本陣の main への fast-forward の push を、App の credential helper を通す HTTPS の1形だけ通す。force・他の remote・殿の鍵の道は止め続ける)(2026-12-04 改め: 案Q は本陣の main に入っている。旗 `git_push_factory_allow` を on にして、製品の契約の枝の push を陣に任せる。main・force・殿の鍵の道は止め続け、`.github/workflows/` を変える枝は殿の push。「決定済み」の項)(2026-12-07 改め: `.github/workflows/` を変える枝も、発行の script の `workflows` の頼みが据わった後は案Q の形で陣が押す。殿の決め factory89 ①)
- 今の push の止めは、スクリプトが見つからない時だけ止まり(fail-closed)、スクリプトの内側の失敗や設定の欠落は通す(fail-open/off)作り(cmd_329 F4 X2)。案Q では、内側が壊れても git push に見える呼びだけは止める(2026-12-02 決定)
- 製品の push 先は今は殿の鍵(`github-lord`)。GitHub App 用の push 先(HTTPS)を別に用意し、殿の鍵はエージェントの手の外に置いたままにする(2026-12-04 改め: 陣が契約の枝を押すのはこの HTTPS の push 先へだけ。殿の鍵の道は使わない)
- 全員が `--dangerously-skip-permissions` で動いているため、同じ利用者のファイルはエージェントから読める。殿の push の鍵 `~/.ssh/id_ed25519_lord` も読める位置にある(cmd_329 F4 R16)。cmd_330 で `~/.ssh` と `~/.config/gh` を deny に足したが、字面の照合なので本当の守りは今もパスフレーズ。Read の deny は Read の道具にしか効かず、Bash の cat などは止めきれない(「うっかり」を止める層)
- GitHub App の秘密鍵は、トークン発行の helper が対話なしで使うためパスフレーズで守れない。「鍵の境界」節の方式で守り、WSL の interop を切って root への抜け道を塞ぐ。最後の防御は「ルールセットを App が迂回できない」こと

## AIレビューと受け入れ

コードのレビューは審が行い、殿はコードを読まない(2026-12-04〜05 改め: 前は軍師。案丙。「決定済み」の項)。「否が上限を超えたもの」「判断できず」「ライト変更」は受け入れ判断に回し、殿に上げるのは「殿の判断を仰ぐ 6 つ」に当たる物と割れた物だけで、他は将軍が決める(2026-12-03 改め)。

### AIレビュー(審)

- 書き手(足軽)の作業経緯を持ち込まない独立したコンテキストで行う。書き手と別のモデルにする(現状: 審 Opus(`cli.agents.gunshi` に揃える)、足軽 Sonnet/Haiku)
- 観点表に沿って、PRごとに 可 / 否 / 判断できず を出す。結果はPRコメントと `ai-review` ステータスで返す
- 走らせる所は手元の軍師。軍師が PR を読み、App の token で `ai-review` の commit status と PR のコメントを書く。API の鍵も新しい費用も足さぬ(2026-12-03 改め・殿の決め A1)(2026-12-04〜05 改め: PR のレビューと `ai-review` の status・コメントの書きは審が行う(案丙。「決定済み」の項))
- status の名は `ai-review` だけにし、同じ名の check と重ねぬ(2026-12-03 改め・S-72、将軍の決め。後から殿が覆せる)
- 「判断できず」の status は failure にする(pending にせぬ)。理由は status の description に書く(2026-12-03 改め・S-74、将軍の決め。後から殿が覆せる)
- 軍師がレビューするのは、作成者が GitHub App か Dependabot の PR だけ。外の人の PR(fork を含む)は読ませず、ライトとして受け入れの判断へ回す。理由: 手元の軍師は bypass で動き、他人の字で乗っ取られうる(2026-12-03 改め・S-75、将軍の決め。後から殿が覆せる)(2026-12-10 注: Dependabot の PR はマージせず契約で入れ直すため、審に回すのは通常は契約の PR。「Dependabot」の節)(2026-12-04〜05 改め: レビューするのは審。作成者(登録簿の `app_login` か `dependabot[bot]`)と fork を読ませぬ縛りはこの項のまま。審の起こしはほかの条件も照らす=`docs/factory/reviewer-interface.md` §3-1)
- レビューが動かぬ時の素通り(自動で success)は作らぬ。止まれば直るまで待つか、急ぎの時だけ殿が迂回してマージし、`mandate/decisions_journal.md` に記して後でレビューする(2026-12-03 改め・殿の決め E1)
- 否は足軽へ差し戻す。差し戻しが上限(3回)を超えたら将軍が受ける(殿へは 6 つに当たる時と割れた時だけ。2026-12-03 改め)
- 審の書きは契約 1 件に 4 回まで(否 3+可 1。head を動かしても戻らぬ。殿の決め factory89 ③A、2026-12-07 19:56 据え付け)。経緯: 前は同じ head への書き 2 回の枠で、証しの欠けを PR の本文で足すと枠が尽きたため、将軍の決め S-94(2026-12-07)で (b) 空の commit で head を動かす例外と、(c) 本文の直しの後に審を呼ぶ前の軍師の本文の照らし、を置いた。(b) は ③ の据え付けで退役した。(c) と、マージを頼む前の当て木の「本文の sha256 が可を出した回と同じ」(S-94 で足した)は残る
- 契約が時を「審の後」「承認の前・後」「マージの後」と定める証しは PR の本文に足さず、陣の報告と `lord_reports` に置く(家老の決め 2026-12-07、cmd_395。手順は `instructions/karo.md` の項 25)。PR の head で取れぬ証し(マージの後・schedule でしか出ぬ物)は契約の evidence: に書かず、任意の欄 after_merge: に書く。家老がマージの後に読み持ち主へ報せ、自動マージ(ダーク)はこの欄を持つ契約を判じで外す。契約を起票する前の三照らしで、各 evidence が PR の head で取れるかを、似た過去の PR の check runs で確かめる。(cmd_462・将軍の決め 2026-12-15)
- 機械で判定できる観点(書式、型、テスト)は観点表に入れず、CIで落とす
- 観点表 R1(主張)の当てどころに「PR の本文の頭の要約(日本語・殿が読む)が、差分と契約の判定基準に食い違わぬこと。誇張(差分と証しが示す以上を言う・触れる物を『触れない』と言う)と省略(差分が変える物・満たさぬ基準を落とす)は否」を入れる(2026-12-09 改め・殿の決め factory115 ①。雛形の `docs/review-checklist.md` は直した。審の指示書 `scripts/factory/review-prompt.md` の R1 の行は、据え付けの file ゆえ殿の端末の座りの後に別に直す)。形だけは道具が見る(「本文の頭の要約」の項)
- 観点表のセキュリティ項目は OWASP Top 10 を土台に、製品ごとに選ぶ
- 観点表に入れる 1 行: 「依存の定義が変わる PR では、CI の前後の出力の比べの要約(差の有無・どのルートと欄)を読み、差が上げた版の変更履歴で説明の付く意図した差かを判じる。差の有無そのものは CI が落とす(機械で判じられる所は CI)」(2026-12-03 改め、将軍の決め S-64。後から殿が覆せる。CI の比べの job は peak-sim の ctr-1 の枝の ci.yml に足す=足軽2・足軽3 が作る)
- 観点表の置き場は peak-sim の中の `docs/review-checklist.md`。段階6で、OWASP Top 10 を土台に上の 1 行を入れて作る。このパスは CODEOWNERS に入れて殿の承認を要する(観点を減らすのは守りを緩めること=「殿の判断を仰ぐ 6 つ」の 3)(2026-12-03 改め・S-73、将軍の決め。後から殿が覆せる)
- 依存の前後の出力の比べで意図した差を通す道: 期待の差の file(peak-sim では `scripts/ci/expected-diff/` の下・照らしは `scripts/ci/expected-diff.sh`)(その PR の実の差の sha256 と差の要約)を PR に含め、そのパスを CODEOWNERS に入れて殿の承認を要する。比べの job は実の差の sha256 が file の値と一致する時だけ通し、一致せねば落とす(古い file の使い回しで別の差を通さぬ)。label の道は採らぬ(App が自ら付けられ、殿の目を経ぬため)(2026-12-03 改め・S-66、将軍の決め。後から殿が覆せる)
- 本体の側の比べも、試験用アプリの側と同じく、head のコードに base の composer の 2 file だけを戻した木と比べ、依存とコードを混ぜた PR でも依存の効きだけを見る。作法として、依存の上げは別の PR にする(混ぜると AI レビューと殿の目が依存の差とコードの差を取り違えうる)(2026-12-03 改め・S-67、将軍の決め。後から殿が覆せる)

### レビューの前の確かめ(軍師がレビューしていた時の定め)

**今はどの手順もこの確かめを呼ばぬ(cmd_390)。** PR のレビューは審(`scripts/factory/request-review` が起こす)が毎回新しいプロセスで行う。道具と試験は残る。この節の以下は、軍師がレビューしていた時の定め(軍師の形へ戻す時に効く。戻し方は `docs/factory/setup-reviewer.md` の「戻し方」)。

軍師は PR ごとに `/clear` してからレビューする(殿の裁定 2026-12-02)。「消したはず」で始めないため、レビューの最初に道具で確かめる。

- 道具: `scripts/factory/check-reviewer-clear --since <レビューの task の timestamp>`(相手の既定は gunshi)。見張り役のログ `logs/inbox_watcher_gunshi.log` に、その刻以後の最も新しい `/clear` の送りと、その後の `[DELIVERY-OK]` があれば 0 で PASS。それ以外は非 0 で FAIL(ログが無い・読めない・刻が読めない時も FAIL)
- `[CLEAR-DEFER]`・`[CLEAR-OVERDUE]`・`[CLEAR-RESEND-FAIL]` の後に届いた印が無い時と、送りの途中でキーが止められた時(`[KEY-WITHHELD]`)も FAIL
- 前提: 家老は PR 1件につきレビューの task を1件、`bash scripts/dispatch.sh gunshi --type=clear_command` で配る(差し戻し後の再レビューも配り直す)。`config/settings.yaml` の `delivery_verify` の対象に gunshi が入っていること(外れると `[DELIVERY-OK]` が出ず、常に FAIL)
- FAIL の時: 軍師はレビューせず、PR コメントも `ai-review` ステータスも出さずに止まり、FAIL の1行を添えて家老へ報告する

呼ぶ所(段階は「段階と受け入れ条件」の番号):

| 段階 | 誰がどこで呼ぶか(軍師がレビューしていた時) | 呼ぶ口の今の状態 |
| --- | --- | --- |
| 4 | PR がまだ無いので呼ばない | - |
| 5 | 試験 PR を軍師にレビューさせる場合は、軍師がレビューの最初に呼ぶ | 段階5は済(2026-12-03)。試験 PR #3 は軍師にレビューさせておらぬゆえ呼んでおらぬ |
| 6 以降 | 軍師が PR ごとのレビューの最初(差分を読む前)に呼び、PASS の1行をレビューの報告に残した(2026-12-03・S-76、将軍の決め) | 今は誰も呼ばぬ。レビューと `ai-review` の status・PR のコメントの書きは審が行う。`scripts/factory/ai-review` は予行(`<project_id> <PR番号> <pass/fail/unsure> <コメントのファイル> [--reason "<1 行>"] --dry-run`)だけで、書きの道は無い |

### ダークとライト

| 分類 | 条件 | マージ |
| --- | --- | --- |
| ダーク | テスト・文書だけの変更(広げる条件は次節) | CIと ai-review が通れば自動 |
| ライト | CODEOWNERS のパスに触れる、`verify: manual` の基準がある、ai-review が判断できず(Dependabot の PR は受け入れの対象でなく知らせ。依存の更新は契約で入れ直し、依存の定義ファイルは CODEOWNERS の路ゆえライト。peak-sim の lock 2 つの patch・minor は旗を on にした後に限り除く。「Dependabot」の節) | 受け入れ判断(「殿の受け入れ判断」の節) |

### ダークを広げる条件(案)

仕組み(CI・ルールセット・自動マージ・ラベル)は最初から全部自動で回せる形で作り、狭いのは「どの変更をダークにするか」の設定だけにする。広げるときは設定を変えるだけで、作り直しはしない。

広げる判断は気分ではなく、先に決めた数字と期日で行う。

| 段階 | ダークの範囲 | 次へ進む条件 |
| --- | --- | --- |
| 1 | テストと文書だけの変更 | ライトの PR が20件たまり、AI レビューが可としたものを殿が差し戻したのが2件以下 |
| 2 | 判定基準がすべて test で検証された、契約範囲内のコード変更 | さらに20件で、抜き取りとマージ後の不具合がそれぞれ1件以下 |
| 3 | 依存の小さな更新の契約の自動マージ(2026-12-10 読み替え: 前は「Dependabot のパッチ更新も自動マージ」。Dependabot の PR はマージせぬため、契約で入れ直した小さな更新の契約に替える。今は入れぬ。依存の定義ファイルは CODEOWNERS の路ゆえ、入れる時は守りを緩める=6 つの 3。2026-12-22 改め: 殿の決めで peak-sim の lock 2 つの patch・minor に限り入れる(旗は off)。段階 1・2 の件数は待たず、影の判じで替える。「Dependabot」の節。2026-12-25 改め: 対象を弱点の直しに狭めると決めた。同じ日に決めた「確かめた部品の許しの一覧」は後の返事で取り消し、対象の製品と部品の分けは案を作り直し中(cmd_532)。自動マージは作っておらぬ) | ― |

- 「AI レビューが可としたものを殿が差し戻した件数」は、AI レビューが可としたライト PR のうち、受け入れを判断した者(殿または将軍)が差し戻した件と、将軍が受け入れた後に殿が覆した件の合計で数える。将軍が受け入れを決めた PR も母数の20件に入る(2026-12-03 S-59。将軍の受け入れが増えて殿の差し戻しの機会が減っても条件が甘くならぬよう、広げぬ側で数える。ダークを広げること自体は殿の判断)
- 件数に届かなくても、各段階は2週間ごとに殿が数字を見て進むかどうか決める
- 条件を満たしたら、将軍が殿に「次へ進める」と数字を添えて上げる(ダークを広げるのは守りを緩めること=6 つの 3)
- 進んだ後に不具合が続いたら、設定を1段階戻す
- 20件・2週間は、peak-sim で1週間に流れる契約の数を見て、最初の1〜2週間の実績で見直す

### 殿の受け入れ判断

- PRに「判定基準ごとの合否と、その証拠」を一覧で添えさせる。受け入れを判断する者はこれを見て可否を決める
- 殿が受け入れを判断するのは、「殿の判断を仰ぐ 6 つ」(「決定済み」の項)に当たる PR だけ(ただし peak-sim の中身の PR は、3・5 に当たっても画面の Claude が判じる。「peak-sim の中身は殿へ上げぬ」の項。別の製品は登録の時に殿が決める)。例: CODEOWNERS のパスに触れて GitHub の画面での殿の承認が要る(6)、守りを緩める(3)、公開に本名などの分かる情報が含まれうる(4)、判定基準や製品の方針が変わる(5)
- それ以外のライト(`verify: manual` の基準がある、判断できず、差し戻しの上限超えなど)は、将軍が推しの道で受け入れを決めて `mandate/decisions_journal.md` に記し、完了の報告に「こう決めた」と書く。殿は後から覆せ、覆したら陣が戻す。迷えば軍師に点検させ、それでも割れた時だけ殿へ上げる(2026-12-03 改め、cmd_363)
- 殿はコードを読まない。読む必要を感じたら、それは判定基準か観点表の不足として記録する

### 抜き取り

- ダークで通ったPRを10件に1件、殿が読む(2026-12-07 改め: 段階 8 の最初の 1 件と 10 件に 1 件の抜き取りは画面の Claude が読み、殿の手にせぬ。殿の決め factory89 ②)
- 目的は、人(画面の Claude)の目で、審と照らしの見落としを測ること。見落としが出たらダークの範囲を狭める(2026-12-08 改め: 前は「AIレビューの質の監視と、殿がコードを把握できている状態(理解負債をためない)の維持」。殿はコードを読まぬ(決定済み)ゆえ、殿のコードの把握は目的から外した。画面の Claude の判じで、殿は後から覆せる。殿の命 factory97 の三)

### Dependabot

(2026-12-10 改め。殿の決め factory145。前の字は「版の更新は週一でまとめて 1 本の PR・どちらも当面ライト・パッチの自動マージはダークの段階 3 で検討」。手順と契約の型の正本は `docs/factory/dependency-updates.md`)(2026-12-23 改め。殿の命: 契約のまとめ方と承認の後の扱い。前の字は「小は 1 契約に束ね、大は 1 つの決めごとに 1 契約」。契約を何本にするかは正本の 2.4 節、起票の前の試しと承認の後の扱いは 2.5 節)

- **Dependabot の PR は知らせ**。マージしない。更新は必ず契約で起票し直し、起票の時に元の PR を `scripts/factory/pr-write <id> close` で閉じる(訳の 1 文と契約の番号は本文の末尾に足す。コメントにせぬ)。判定基準(検査・監査)と `approved` を通すため。直しが要る時も同じ契約で足せる(Dependabot の枝には App が押せぬ)
- 流れ: 見つける(家老・毎日、製品ごとに open の Dependabot の PR を GET で並べる)→ 仕分け(軍師・読みだけ。`package.json` の差分から小・大に割り、検査と Preview の落ちの訳を読む)→ 起票の前の試し(正本の 2.5 節)→ 起票(将軍。契約の本数は正本の 2.4 節)→ `approved`(殿)→ 実装(足軽・契約の枝で版を正確に指して入れ、lock を作り直す)→ 審と照らし(家老・今の形)→ 受け入れ(殿)。Dependabot の PR に `request-review` は呼ばぬ
- 版の更新(version updates)は月 1 回。groups は minor と patch だけを束ね、major は組に入らず 1 部品 1 本で来る(dependabot.yml の schedule と groups の `update-types`)。npm の `@types/node` の major は ignore し、Node の版上げの契約で一緒に上げる。脆弱性の更新(security updates)は出るたびに個別の PR(groups に入らぬ: [Dependabot options reference](https://docs.github.com/en/code-security/reference/supply-chain-security/dependabot-options-reference) の applies-to の既定は version updates)。セキュリティの更新はその日のうちに起票し、殿への字の 3 行目を「急ぎ」にして ntfy する。major でも「入れぬ」の選択は無く、「入れる」か「期限付きの例外」(6 つの 3)の二択で殿へ
- **殿への出し方の線(線 2)**: これは契約の本数を決める線ではない(本数は正本の 2.4 節)。次のどれかに当たる更新は「大きな更新」で、殿が `approved` で決める。(1) 版の頭の数字が上がる(0.x は 2 つ目の数字)(2) 本番に載る核(next・react・react-dom・Node の版)の minor 以上(3) 版の更新のほかにコードの直しが要る(4) そのままでは検査か Preview が落ちる。殿の判断は `approved` の 1 回に畳み、手の数を増やさぬ。大と小の違いは、殿への字が決めごと(decision・選択肢つき)か、頼み(approved のお願い)かだけ。大きな更新を 1 つでも含む契約は決めごとで出す。部品ごとの要約の形は正本の 4.2 節。殿へ出す要約は平易な現代の日本語で、何を・変わる事・確かめ・入れぬ時・戻し方の 5 つを書く。部品が未対応で入らぬ更新は起票せず(契約に載せず)、仕分けの紙に「待ち・訳・何が対応すれば入るか」を残す
- 守り: 依存の契約の `stop_when` に「peer の衝突を `--force`・`--legacy-peer-deps`・`overrides` で押し通さねば入らぬ」を必ず入れる。lint を外して通す道を塞ぐため、scope に `eslint.config.*` と `scripts/ci/**` を入れぬ(deny に置く)。審と照らし、`security` の依存の監査と lock の検査は必須のまま
- 製品ごとの違い: portforio-v2 は main への反映で本番に出る。大きな更新は殿の判断で、Preview の success を evidence に求め、殿の Approve の前に見る(Preview は必須の検査に入っておらぬ)。peak-sim は大きな更新の中身を画面の Claude が判じ殿へ上げぬ(「peak-sim の中身は殿へ上げぬ」の項)。ただし 16:00 以後の `approved`・Approve・マージは殿の手。どちらも、持ち主の承認が要る PR の殿の手は 3 回以内の目安(「殿の手の数え方」の節)に収まる
- 依存関係の定義ファイルは CODEOWNERS に残す。ゆえに依存の更新の契約はライト。ダークにせぬ(portforio-v2 は `dark-rules.yaml` の `products` にも無い)。下の「lock だけの自動マージ」の範囲だけは除く。範囲の外(他の製品・manifest・image・`github-actions`・言語の版・大きな更新)はこの節の上の定めのまま
- **lock だけの自動マージ(peak-sim)**(2026-12-22 殿の決め。条件と手順の正本は `docs/factory/dependency-updates.md` の 7 節)(2026-12-25 改め: 残り(CODEOWNERS の 2 行を消す契約・スイッチ・常の承認の契約の本文の直し)は、汎用の形の案(cmd_532)への返事まで見送りの待ち):
  - 範囲: peak-sim の `composer.lock` と `fixtures/laravel-app/composer.lock` だけを変える patch・minor。`laravel/framework`・`vlucas/phpdotenv`・認証・暗号・DB のドライバー・秘密の読み込みの部品は外す。Dependabot の PR は今どおり知らせで、契約で入れ直した物だけが対象
  - 承認: 製品ごとの常の承認の契約を殿が 1 度 `approved` にし、依存の契約はそれを名指しする(案 A)。範囲の契約は `class_hint: dark`。ラベルを外せばその製品の依存の自動マージが止まる
  - 関門: 公開から版の更新 7 日・安全の更新 3 日、差分が lock の中身まで範囲の内、必須の検査が通り飛ばし 0、審が本文の変更点の節を読んで可、製品ごとに 24 時間に 1 本
  - 後: 24 時間の main の `ci`・`security` を見張り、赤か読めねば旗を切る。区分 `deps_only` の初めの 3 件は抜き取りで全て読む
  - 守りの緩め: peak-sim の CODEOWNERS から lock の 2 行を消す。常の契約は雛形の CI の直しのマージの後に起票し、持ち主が `approved` を付ける。2 行を消す契約は確かめの 1 本の後に起票し、on の一言とともにマージする。それまで依存の PR は持ち主の路の条件で止まる(2026-12-23 改め: 前は「作りが済んだ後の契約で行い、常の契約もその時に起票する」)
  - 旗は off。確かめは、過去の範囲の PR 4 本の計り直し(外れは 3 件=PR 2 本。全て止める側)と、これから出る 1 本を新しい型の契約で旗を切ったまま本物の道具で判じること(2026-12-23 持ち主の答え。前は「これから出る範囲の PR 4 本の影の判じ」)。前もって書いた見込みの外の止まりが 1 つでも出れば、直して次の 1 本でやり直す。過去の外れ 3 件・その 1 本の結果・常の承認の止め方の訂正を 1 枚に並べて持ち主の一言を得て on にする。on の後の初めの 3 件は全て読み、指摘が 1 件でもあれば旗を切る。off の間はこの節の上の流れのまま動く(違いは範囲の依存の契約の承認が常の契約の名指しになることだけ)。その確かめの 1 本に限り、旗が off で判じの外れが前もって書いた見込みの条件だけなら、名指しの key を外さず常の契約の承認で読んで、持ち主へ Approve とマージを頼む(2026-12-23 家老の決め。CODEOWNERS の 2 行が残り持ち主の Approve は要るまま。見込みの外の外れが 1 つでも出れば頼まず将軍へ上げる。手順は `instructions/karo.md` の項 27 の (viii))
- **2026-12-25 の殿の決め(決めた。作りはこれから)**。作りが入るまで、上の字の今の動きは変わらぬ。作りが入った所から本項が優先する(同じ日の後の返事で、対象の製品と部品の分けの 2 つは取り消し。下の 2 行は取り消しの後の字):
  - 自動にするのは弱点の直しだけ。版の更新は自動にせぬ(上の「lock だけの自動マージ」の範囲は狭まる)。対象の製品は「まず peak-sim だけ」を取り消し、主な流れの確かめが「自動」の製品全てとする形で案を作り直し中(cmd_532)
  - 部品の分け: 「許しの一覧」(確かめた部品を手で並べる)は取り消し。機械が分ける形(完成品に入らぬ物・入ってテストが実際に通る物は CI が全て緑なら自動、入るがテストが通らぬ物と判定できぬ物は持ち主へ)で案を作り直し中(cmd_532)。自動マージは作っておらぬ
  - PR の監査は、土台に無い弱点が増えた時だけ落とす形に替える。main と毎日の検査は赤のまま知らせる。マージ後の見張りも、前からある弱点だけの赤では旗を切らぬ形にする
    - 監査の側は雛形に作った(2026-12-25。`scripts/ci/audit-dependencies.sh` と `scan-images.sh` の `--base=<commit>`、`security.yml` は PR の時だけ、checkout したマージの試しの commit の 1 つ目の親を渡す)。今ある製品へは次の契約で一緒に入れる(この直しだけの契約は起こさぬ)。それまで各製品は今のまま
    - main が赤の間も、テストと文書だけの自動マージが入りうる。判定は PR の head の検査だけを読む(`scripts/factory/dark-judge` の `check_S1`)。main の緑を求めるのは依存の更新だけ(`scripts/factory/dark-merge` の `require_green_head`)。ただし依存の更新の自動マージの後 24 時間は、main の赤がどの自動マージも止め、旗を切る(同じ file の `watch`)
    - 弱点を直さぬまま機能が積み重なりうる。直しを促すのは main と毎日の検査の赤
    - マージ後の見張りの側は未だ作っておらぬ。前からある弱点が main に残る時は、依存の更新の自動マージの後の見張りが今のまま旗を切る
  - 言語の部品(Composer・npm・Go)の版の更新は、安全の更新が on と持ち主が確かめた製品から止める。GitHub Actions と Docker の版の更新は続ける。2026-12-25 の時点の姿は次のとおり:
    - 4 製品とも Dependabot の alerts と security updates は On(2026-12-25 に持ち主が画面で見た。いつから On かは見ていない)
    - 枠予約 API は最後の契約(time-slot-reservation-api#73・主な流れのテスト)で一緒に止める
    - portforio-v2 と factory-lens は、次にその製品を触る契約に停止を入れる。停止だけの契約は起こさない(portforio-v2 の停止は契約 #41 に足さない)
    - peak-sim は今は止めない。12 月の弱点の直し 3 本(#53・#73・#92)に安全の更新の PR が来なかった訳の調べの結び(版の更新を止めると直しが来なくなる部品が出る)による。止めるなら改めて持ち主へ
  - 自動マージのスイッチは、持ち主の一言まで off
- 前の段階 3(パッチの自動マージ)は「依存の小さな更新の契約の自動マージ」と読み替えた。今は入れず、入れる時はダークを広げる条件(守りを緩める=6 つの 3)で殿へ(2026-12-22 改め: 上の peak-sim の lock の範囲は殿の決めで入れる。それ以外へ広げる時はこのとおり殿へ)
- 殿が自ら Dependabot の PR を Approve・マージすれば契約を通らずに入る(殿の手ゆえ受け入れる)。審が Dependabot の PR を受ける定め(S-75)と、`contract-of-pr.sh` が契約でない Dependabot の PR を「照らす物なし」で通す形は今は触らぬ

## ハーネスの育成と計測

殿の差し戻しと後から見つかった不具合は、文書のルールではなく、できるだけ強い層の検査に入れる。効果は導入前の数字と比べて判断する。

### 指摘をどの層に入れるか(強い順)

1. 設計(ミスが起きない作り)
2. 型(間違いがビルドを通らない)
3. lint・CI(エラーで止め、エラー文に直し方を書く)
4. テスト(振る舞いを確かめる)
5. 文書・ルール(最後の手段)

- 担当は軍師。指摘1件ごとに、どの層に入れたかを記録する
- 新しい検査は、元になった過去の実際のミスで本当に落ちることを確かめてから入れる
- 検査を外す・緩める変更はライト扱いにする

### 計測

導入前に現状の値を取り、導入後に同じ方法で取る。値は実ログから集計し、エージェントの自己申告は使わない。

| 指標 | 意味 | 取り方 |
| --- | --- | --- |
| 契約1件の所要時間 | issue作成からマージまで | GitHubのタイムスタンプ |
| 差し戻し率 | AIレビューで否になったPRの割合 | ai-review ステータスの履歴 |
| 殿の介入件数 | 殿に上がった件数(ライト・判断できず・上限超え) | PRのラベルと承認記録 |
| 抜き取りでの不合格 | 抜き取りで画面の Claude が問題を見つけた件数 | 抜き取り記録(2026-12-07 改め: 抜き取りを読むのは画面の Claude。前は殿) |
| AI 可→殿差し戻し | AI が可としたライト PR を殿が差し戻した件数(ダークを広げる判断の要) | PR の承認記録 |
| マージ後の修正 | マージ済みの PR が後で revert された、または後の修正の契約で直された割合。観測はマージから 30 日で、戻し・修正の契約の着手(issue 作成)がその中にある物を数える。割合はマージの方法(自動/人)と区分ごとに出す(窓と割合は集計ツールが判じる) | 契約の `fixes_pr`・Revert の PR の本文・台帳(材料は `stage7-metrics` の版 3。下の「契約の直す対象・自動マージの区分」) |

現行の陣で PR を経由していない作業は、導入前の値を cmd の記録から取れる範囲で取る。取れない指標は「導入前の値なし」と明記する。

#### 段階 7 で測る物(2026-12-04、cmd_387)

| 指標 | 定義 | 取る元 | 取れぬ所・偏り |
| --- | --- | --- | --- |
| 1 殿の手の数と時間 | 数: 登録簿の `approver` のアカウントの操作(`approved` ラベル・PR の review・マージ・push。PR のマージによる push は二重に数えぬ)。2026-12-10 改め: 数えるのは殿の名で GitHub に残る書きの操作の全てを 1 つずつ 1 回で、受け箱の殿の文・問いへの決めは数に入れず別の欄(殿の文の数)に出す(「殿の手の数え方」の節)。時間: 求めから殿が動くまで(起点の推し: `approved` は直前に殿へ語った lord_reports、Approve は `ai-review` の success、無ければ枝の最後の push) | GitHub(App の GET: issue の events・PR・review・activity)、`queue/lord_reports.yaml`、本陣の reflog、受信箱の `from: lord` | 殿本人と代理(殿の Chrome の Claude)の操作は GitHub の上で見分けられぬ。sudo・鍵・画面の設定など GitHub の外の手は記録から取れず手で拾う。decision への返事の欄は無い |
| 2 AI レビューの当たり外れ | `ai-review` の status が結ばれた PR を母数に、可のうちマージ・未マージで閉じ・open・可の後の CHANGES_REQUESTED、否のうち後で可に変わった数・可なしでマージされた数 | commit の statuses(全件)、PR の状態と閉じた身元、`mandate/decisions_journal.md` | status は commit に付くため PR への結びが要る(試しは App のコメントの刻で結んだ)。差し戻しと試しの閉じは機械で分けられぬ。可の後の不具合の記録の欄は無い |
| 3 契約 1 件の所要時間 | `contract` の issue ごとに、issue 作成→マージを主の数とし、内訳に殿の番の区間の和を出す | GitHub のみ | issue と PR の結びは今は枝の名(`ctr-N-`)。PR の本文の `Closes #N` を正にする案。夜間の待ちを含む壁時計の時間 |
| 4 陣の使用量 | Claude Code の応答 1 件ごとの `usage` の 4 欄(input・cache 書き・cache 読み・output)を、足し合わせず役ごと・cmd ごとに出す。本文は取り出さぬ | 手元の会話の記録、監査の記録(役の突き合わせ)、受信箱の刻(cmd の窓) | 役と cmd の帰属は推定。契約ごとは取れず。会話の記録は既定 30 日で消えるため、cmd を閉じる時に和を残す仕組みが要る(未作成) |

- 呼びの試しは 2026-12-04 の記録で 1 回(台本は追われぬ `.work/cmd387/metrics/`)。値・実の出力・取れぬ物を取る仕組みの案は下書き `queue/reports/cmd387_stage7_metrics.md`
- 段階 7 の合格の目安(殿の決め(三)を 2026-12-10 の殿の決め factory143 で改めた): **契約 1 件あたり殿の手は、その PR のマージに持ち主(コードオーナー)の承認が要れば 3 回以内、要らねば 2 回以内**(製品ごとでなく PR ごとに当てる。起点の指示は数えぬ。今の当てはめの例: peak-sim の文書だけの PR は 2 回以内・portforio-v2 の PR と、peak-sim で CODEOWNERS の路(`.github/`・`scripts/ci/` 等)を変える PR は 3 回以内。peak-sim の自動マージ(ダーク)は `approved` の 1 回)。数え方は「完成の条件」の節の「殿の手の数え方」
- 数え方(将軍の決め 2026-12-04 11:53、S-81。後から殿が覆せる。**2026-12-10 の殿の決め factory143 で、合否の数えは下の表の改めたとおりになった。決めの字は当時の記録として残す**)。決めの字: 「足軽1の推しを採る=5分以内の PR の Approve とマージは1回・代理(画面の Claude)の approved も1回・他に殿の側が動いた物(push・差し戻し・問いへの決め)はすべて数える。代理の差し戻しも数える(殿の任せで殿の側が動いた事ゆえ)。殿本人と代理を見分けるため、殿の名の文(inbox の from: lord)に打ち手の欄を足す形を設計せよ(via: の字を機械で読める欄に)。合否は厳しい側の数え(GitHub の上の操作だけの数は参考に併記)。」

| 数える事 | 決めた数え方(合否はこれ) |
| --- | --- |
| Approve とマージ | 別々の操作で、1 つずつ 1 回(2026-12-10 の殿の決め factory143 で数え方を改めた。「完成の条件」の節の「殿の手の数え方」) |
| 代理(画面の Claude)の approved | 「approved」の 1 回に数える |
| ほかに殿の側が動いた物 | GitHub に残る書きの操作(push・承認でない review・マージなしの close)は、`approved` のラベル・PR の Approve・マージと同じく 1 つずつ 1 回と数える(この 3 つは常の道の例で、限りではない)。受け箱の殿の文(差し戻し・問いへの決め・sudo・画面の設定)は手に入れず、別の欄(殿の文の数)に並べる。殿に声がかかった回数も別の欄(頼みの回数)に並べる |
| GitHub の上の操作だけの数 | 合否の数と同じ物差しになったので、別に併記せぬ |

- 起点の命の読み(将軍の決め 2026-12-04 12:02、S-83。S-81 の読みを改める。後から殿が覆せる。2026-12-10 の殿の決め factory143 で数えるのは GitHub に残る書きの操作だけになり、この読みは今の目安の数には効かぬ。当時の記録として残す): **問いへの答えを兼ねる起点の命も殿の手に数える**(合格に甘くせぬ側。数えぬと「問いを先に投げ、命で答えさせる」形で目安を素通りしうる)。起点の指示として数えぬのは、問いへの答えを兼ねぬ、その契約を起票させた命だけ。1 文が 2 つの契約に答える物は、各契約に 1 回ずつ数える
- 次の 1 つは上の決めの字に名指しが無く、下書きの推しのまま: どの契約にも属さぬ基盤の手(sudo・App の導入先・ルールセット)は契約 1 件の数に入れぬ(別の読みは、当たった時の契約に数える)
- 試しの値(手拾い。S-83 の読みで数え直した値。基盤の手は上の推しで置いた): 合否の数えでは、マージまで行った契約 #1・#5・#9 のうち目安に合う物は 0(0/3)。手の数は #1 が 5・#5 が 4・#9 が 4。マージが無く判じぬ #4 は 2、#10 は 4(途中)。#1 には数えるか字で言い切れぬ命が別に 2 つあり、入れていない(入れても合否は変わらぬ)。参考の GitHub の上の操作だけの数(Approve とマージは 1 回)では #5・#9 が合う
- 段階 7 の出発点の値(殿の決め、cmd_388、2026-12-04 12:59): マージまで行った 3 件(#1・#5・#9)の目安は 0/3(S-83 の数え・2026-12-04 時点。数え直した表は下書き `queue/reports/cmd387_stage7_metrics.md` の §2 指標 1「段階 7 の合格の目安」)
- 2026-12-06〜07 の値(stage7-metrics。帳簿は `queue/reports/cmd397_hand_ledger.yaml`・`queue/reports/cmd407_hand_ledger.yaml`): 手の数は #15 が 3(割れ目を手と読めば 4)・#10 が 12(本線の分けは基盤の直しの分 4・契約の分 8)・#42 が 4(基盤の分 0)。起票からマージまでは順に 465.6 分・3542.2 分・668.1 分。目安の 2 に合う契約は無い
- 契約 #44(PR #45、2026-12-07 マージ。Workflows の権限の確かめを兼ねた)は stage7-metrics で測っておらぬ。記録の上の殿本人の手は sudo 1 度(`issue-token` と審の枠の据え付け)と GitHub Mobile の承認 1 度(座り C の Environment の削除)。画面の Claude の手は `approved` 2 回(審の回 1 の「判断できず」の後に契約の字を直して付け直した 1 回を含む)と Approve・Squash merge 1 回、ほかに座り C の片付け(出所は factory91・factory93〜95)
- 上の表の「殿の介入件数」は殿に上がった件数で、指標 1(殿がした手の数)とは別。合否の線は指標 1 で見て、介入件数は合わなかった訳を見る副の数にする案(定義を「6 つに当たって lord_reports の `decision` に上げた件」に改める案を含め、未決)
- 殿の名の文の打ち手の欄(設計のみ・**未実装**。入れるのは後の仕事。下書き `queue/reports/cmd387_lord_hands_field.md`)
  - 欄: `via:`(自由な文)は残し、`written_by:`(文を書いた者・1 値)と `hands:`(その文が初めて報せる殿の側の手の並び。無ければ `[]`)を足す。`hands` の 1 件は `by`・`action`・`contract`(必須)、`ref`(approved・approve・merge・close・sendback・push は必須)、`done_at`・`basis`(任意)
  - 値: `written_by` と `by` は `lord`(殿本人)・`claude-chrome`(殿の Chrome で画面を操作した Claude)・`claude-desktop`(claude.ai のチャット・デスクトップ版の Claude)・`unknown`
  - 誰が書くか: claude.ai・画面の側の Claude は受信箱に書く文に自ら書く。殿が将軍の pane へ直に打った物と ntfy の物は、将軍が新しい帳簿 `queue/lord_hands.yaml` に記す。手元の `inbox_write.sh` で `from=lord` を送る道には引数を足す
  - 欄は書き手の自己申告で、記録であって守りではない(承認の証拠にせぬ。裏は取れぬ)。欄が欠けても文は止めずに下ろす
  - GitHub の操作は欄が無くても GitHub から数え、欄と結べぬ操作は `unknown` として数える。GitHub の外の手(チャットの差し戻し・問いへの決め・sudo)は、書き漏らせば数に出ず、欄では見つけられぬ(2026-12-10 改め: これらは手の数でなく殿の文の数の欄に数える)

### 改善の前後を比べるための記録と計測(殿の命 factory119・factory120、2026-12-09、cmd_426)

殿が別の場で作る集計ツールが、本陣の改善の前後を機械で比べられるように、改善の記録・commit の印・計測の版と道具の素性・試験 0 件の検査を、本陣と製品の雛形に備えた。journal の同日の DECISION 行と同じ commit で書く(factory116 の決まり)。書式と手順の詳しくは下の各 docs が正で、ここは決めと置き場だけを書く。

- **改善の正本は本陣の file にする(issue にせぬ)**: 本陣は fork で issue が無効で、陣の本陣への発行は push だけのため(殿の決め)。置き場は `mandate/improvements/IMP-<3 桁>.md`。欄は `id`・`stages`(タスクの記述・AI レビュー・CI・エージェントの実装のちょうど 1 つ(2026-12-16 改め・将軍の決め・cmd_464: 集計ツールの入力が改善 1 件に工程 1 つのため。`IMP-001` だけは `effective_at` と根拠が両方空の間は 2 つのまま)。key は `task_description`・`ai_review`・`ci`・`agent_implementation`)・`purpose`・`cmds`・`effective_at`・`effective_basis`。複数の種類にまたがる改善は、全部が効いた時点(最も遅い物)を `effective_at` とする。`effective_at` と根拠は、両方空(まだ効いておらぬ)か両方ある時だけ正しい。書式は `mandate/improvements/README.md`、検査は `scripts/check_improvements.py`、試験は `tests/unit/test_check_improvements.bats`(commit 651e61e・574b44f)。本陣の `.gitignore`(全て除外して許す物を並べる形)に、記録・README・検査の script の名指しの許しを足し、`git ls-files` で追われることを示した(factory120 の 1 の足し)。公開の repo ゆえ、記録の `cmds` の欄に限り cmd の id を書き、他の欄と本文には内部語・手元のパス・利用者名を書かぬ。改善の記録を集計ツールの入力へ読み替える口(まだ無い)は、`effective_at` と根拠が両方空の記録と、工程が 1 つでない記録を渡さぬ(推さぬ)。
- **cmd の欄と commit の trailer、self_push の検査**: 改善に当たる cmd は `improvements: [IMP-<3 桁>]` の欄を持ち、その commit に `Improvement: IMP-xxx` の trailer を付ける(`Co-Authored-By` と同じ最後の段落)。欠ければ self_push が訳を出して終了 5 で止まる(4be2472)。押す commit の中の `mandate/improvements/` の記録の書式も検めて、外れれば同じく止まる(4378aab)。改善でない cmd は素通り。手順は `docs/factory/self-push.md` の「改善の trailer の検査」「改善の記録の検査」。検査の script は押す commit の版を走らせるので、同じ push で緩めれば緩めた版で判じられる。そこで `config/self_push_guards.tsv` に `scripts/check_improvements.py` を足し、変えれば知らせに ⚠ が付くようにした(締める向き・軍師 426e の推し)。cmd 側の付け忘れは機械で検知しきれぬ制約で、集計の仕様に書かれる。
- **計測の版と着手の素性**: `scripts/factory/stage7-metrics` の `--json` と `--count-hands` の出力に `schema_version`(整数・1 から)を入れ、項目と意味と版を上げる決まりを `docs/factory/stage7-metrics.md` に置いた。`assign-contract` は承認の確かめの後・worktree を作る前に着手の記録(本陣の HEAD・刻・据え付けの道具 8 つの路と sha256)を、git で追わぬ `queue/factory_starts/` に書き、計測の契約ごとの `start` に載せる(7a69fe2)。読めぬ値は字「不明」と訳で、0 や空で埋めぬ。据え付けの script と `config/projects.yaml` は変えておらぬ(殿の端末の紙の後に回す縛りの内)。
- **`lord_reports` の decision の欄**: `kind: decision` は `--contracts`(対象の契約を `<製品 id>#<issue 番号>` の並びで。契約に依らぬ件は空の並び)と `--stage`(上げた時点の工程。上の 4 つの key と `other`)を必須とし、欠ければ台帳に書かず終了 1 で止まる(95a9d31・6809ed2)。過去の記録は直さず、欄の無い古い記録は集計の側が「不明」とする。
- **`lord_reports` に載せる本文の sha256 は 1 つの取り方だけ**(将軍の決め ruling_20261209_1650 ②): 契約・PR の本文そのもの(api の `.body` をそのまま=jq の出力なら末尾の改行 1 つを除いた形)の sha256 だけを載せ、lr の文に取り方を添える。peak-sim #48 で lr の dab74876…(改行つき)と画面の 598e5511…(本文そのもの)が割れたため。マージ前の手控えの比べは、手控えの中で同じ取り方に揃っておれば今の打ち方のままでよい(手控えと lr の値の取り方を混ぜぬ)。指示書は `instructions/karo.md` の Local additions 20・25・27。
- **雛形の CI の試験の検査**: 雛形の `test` job は、`scripts/ci/test.sh` の後に `scripts/ci/check-test-count.sh` を走らせ、実行された試験が 1 件以上であること、PR では base の commit より減っておらぬことを求める(048d7be・c190e5c)。件数は試験の道具が `test-results/` に書く JUnit XML の `<testcase>` から skip を引いて数え、手で持つ数の file は無い。head の試験に飛ばしが 1 つでもあれば落ちる(PR でも main への push でも。base の commit の飛ばしは数えるだけで落とさぬ)。飛ばしは、`<skipped>` を持つ testcase と、`<skipped>` を持つ testcase が下に無いのに `skipped` か `disabled` の属性が 0 でない suite のほか、PHP では `file` の属性が `.php` の file を指し、`class` が suite の名と同じ testcase が下に 1 つも無い suite(`setUpBeforeClass()` で class ごと飛ばした形)も数える。base の件数は同じ走りの中で base の commit の `test.sh` を別の worktree で走らせて数える。0 件や skip だけで終了 0(緑)になる道具(bats・`go test`・`node --test`)は実に走らせて確かめ、測った表を雛形の `.github/workflows/README.md` に写した。`test-results/` の下に git が追う file が在れば落ち、git に聞けぬ時も落ちる(dab4013・a325407。追われた結果の XML が数えられて試験が走らずとも通る穴を塞いだ)。雛形の初めの PR には、実に走る煙試験を 1 本以上入れることを必須にした。書式と理由は `templates/factory-product/repo/.github/workflows/README.md`・`templates/factory-product/ADD-PRODUCT.md`・`docs/factory/add-product.md`。**各製品への写しは段階 9 が閉じた後に、契約で流す**(本 cmd の外)。`lint-workflows.sh` と実の GitHub Actions の上の走りは網が要るため未確かで、写す契約の CI で初めて走る。
- **試験の無い製品(portforio-v2)の扱い**(将軍の決め shogun_decision_20261209_1700。軍師 426d の推しを採った。守りを緩めぬゆえ「殿の判断を仰ぐ 6 つ」に当たらず、殿は覆せる)。案の中身は `queue/reports/ashigaru4_report_426d.yaml` と `queue/reports/gunshi_report_426d.yaml`。
  - **案 B**: portforio-v2 には試験の件数の検査を写さぬ。試験ができたら写す。登録簿の欄(試験なしの事実)は、殿の端末の紙(`queue/reports/cmd419_lord_terminal_lines.md`)の後に回す。
  - **案 C**: 試験の無い製品はダーク(自動マージ)にせぬ。これは既に `scripts/factory/dark-judge` の G4(`required_checks_run_tests` が真でなければ否)と、`scripts/factory/dark-rules.yaml` の `product_traits` の portforio-v2 の行(`required_checks_run_tests: false`)で効いており、試験は `tests/factory/dark_judge.bats` の G4 の 2 つ。code の変えは無い。
  - **案 A は採らぬ**(製品の repo の中に免除の file を置く案): 検査の側に免除を読む道ができ、試験を持つ製品でも黙って外せる=守りを緩める変えになるため。

#### 集計ツールへの入力(殿の命 factory122・factory124、2026-12-09、cmd_428)

殿が別の場で作る集計ツール(新しい製品・Go)の付録として、本陣が出す入力を備えた。集計ツールが読む入力の一覧は `docs/factory/aggregation-inputs.md` が正で、ここは決めと置き場だけを書く。journal の同日の DECISION 行と同じ commit で書く(factory116 の決まり)。守りを緩めぬ変えで、殿の手は要らぬ。

- **計測の版 2**(`scripts/factory/stage7-metrics`・`docs/factory/stage7-metrics.md`、commit 2dc0fc8・3ce511f): `schema_version` を 2 に上げ、次の 5 つを足した。(a) 数え方の規則の版 `rules_version`(`count_hands` の規則を変えたら上げる決まりを docs に置いた)。(b) CI の各回(PR の head の各 commit について、main のルールセットで必須の検査ごとの結果・時刻・役割。役割は CI・AI レビュー・CI 結果の検証・不明で、出し手の integration_id と名で決める)。再実行で通った回には印が付く。(c) GitHub 外の人手介入の時刻(台帳が分類した受け箱の指示の刻を hand の `at` に出す)。(d) 出来事を一意に指す ID(AI レビューの各回・CI の各回・人手介入の各回。同じ入力から同じ ID が出る)。(e) 画面の Claude の操作の除き(下)。読めぬ値は字「不明」で、0 や空で埋めぬ。試験は 66 本(合成の GitHub の答え・skip 0)。
- **画面の Claude の操作の記録**(`queue/metrics/ai_operations.yaml`・git で追わぬ・殿の命 factory124): 所有者のアカウントの操作は GitHub の記録だけでは殿か画面の Claude か分からぬため、画面の Claude が操作(approved のラベル・PR の承認・マージ・push・review・close)のたびに直後に 1 件書く(追記のみ)。1 件の欄は `id`・`at`(時差つき)・`actor`(`claude_screen` 固定)・`repo`・`kind`・`ref`・`basis` で、`merge_sha`・`review_id` は任意。空の雛形と書式の説明は file の頭にある(commit 156d437)。
- **突き合わせ(fail-loud)**: `stage7-metrics --ai-operations` は各件を、同じ所有者・同じ `ref`・同じ `kind`・時刻の差が 10 分以内の GitHub の出来事に**ちょうど 1 つ**当て、当たった出来事に「AI の操作」の印を付けて人手から除き、除いた物を `hands.excluded_as_ai` に別に出す。当たらぬ件・2 つ以上に当たる件・書式の崩れた件は、訳を出して止まる(黙って数えぬ)。本物の記録 1 件(op-20261209-1716-01・peak-sim #48 の approved)が GitHub の出来事に 1 つだけ当たり、人手から除かれることを軍師の QC(`queue/reports/gunshi_report_428a2.yaml`)が確かめた。
- **書き忘れの制約**: 画面の Claude が書き忘れた操作は殿の手として数わる(人手を多めに数える側の誤り)。書き忘れは機械で見つからず、殿の受け箱の返事との照らしで目で見るしかない。docs に制約として書いた。
- **手で分ける台帳**(`queue/metrics/manual_classification.yaml`・git で追わぬ・commit 0d0b39a): 機械で工程に割り当てられぬ出来事を、人が 1 件ずつ分類して書く。欄は `task`(`<製品 id>#<issue 番号>`)・`event_id`(計測の出力の ID)・`cause_stage`(`task_description`・`ai_review`・`ci`・`agent_implementation`)・`memo`(任意)。空の雛形を置き、`git check-ignore -v` で追われぬことを示した(内部語を含みうるため)。file が無いか `entries: []` は「未分類」で、誤りではない。
- **計測対象期間の開始日時**(`config/metrics_period.yaml`・git で追う・内部語なし・commit 0d0b39a): 項目は `period_start` の 1 つ(時差つきの ISO 8601)。値は 2026-12-10T16:00:00+09:00(殿の決め factory142・2026-12-10 に決まった。それまでは空(null)=未定)。決めるのは殿。集計ツールは空のとき開始を作ってはならぬ。開始の刻の決めは殿の決め factory128 ②(下の「契約の直す対象・自動マージの区分」の節):画面の Claude が殿の代わりの承認・マージをやめる日。
- **入力の一覧**: `docs/factory/aggregation-inputs.md`(改善の記録・計測の出力・手で分ける台帳・計測対象期間の開始日時・lord_reports の decision の契約と工程の欄・画面の Claude の操作の記録の 6 つ。各々の置き場・書式・git で追うか否か)。
- **区分の 不明 の読み**(殿の決め 2026-12-16): 区分が引けぬ時は計測が字「不明」と書き、集計ツールは区分の `?`・「不明」を方法の不明と同じく欠測として読む(`merge` を出さず `missing` に載せ、止まらぬ)。Schema と仕様の字は変えず、読みは集計ツールの契約で決める。計測の側は変えぬ。
- 字に無かった所の決め(機械で読める形を選んだ訳は各 docs): 画面の Claude の操作の記録の書式は、集計ツール(Go)が型をぶらさず読めるよう、`id`・`at`・`basis` と `merge_sha` を引用符つきの字で書く決めにした(引用符が無いと YAML は刻や数に読むため)。除きは数え方の規則の変えでなく入力の絞りゆえ、`rules_version` は 1 のまま。計測する契約に当たらぬ件も、書式が崩れておればどの契約か判じられぬため止める(黙って数えぬ向き)。

#### 契約の直す対象・自動マージの区分(殿の命 factory126〜128、2026-12-09、cmd_429)

集計ツールの「マージ後の修正」の指標(上の「計測」の表)の材料を、契約・戻しの型・自動マージの規則と台帳・計測に備えた。journal の同日の DECISION 行と同じ commit で書く(factory116 の決まり)。各々の詳しい書式は下の docs が正で、ここは決めと置き場だけを書く。守りを緩めぬ変えで、殿の手は要らぬ(自動マージの道具に触れる所は軍師が守りを緩めぬことを確かめた)。

- **契約の `fixes_pr`**(commit a9ac097・75557d6): 契約の yaml の塊に正の整数の並びの欄を全ての契約で必須にし、修正でない契約は `[]`。要約に 4 つ目の項「直す対象」を足し、yaml の番号と照らす(上の「契約(issue)の書式」「本文の頭の要約」)。`dark-judge` と `dark-sample` は契約の yaml を欄ごとに読むだけで、未知の欄で止まらぬことを試験で示した(`fixes_pr` が `[12]`・`[]`・文字・入れ子でも 25 条件が同じ結果)。
- **戻しの契約の型**(`docs/factory/revert-contract-template.md`): 要約に `- **直す対象**: #<pr>`・yaml に `fixes_pr: [<pr>]` で元の PR の番号を埋める。今の型は commit の題を固定し `git revert` の既定の字(`This reverts commit …`)を残さぬため、戻しは commit の字では拾えず、この欄で拾う。
- **区分の定めは規則の file に置く**(factory127 の直し 2・factory128 ①。commit 0678aec・3dfb62d): 区分の名の一覧と当て方は `scripts/factory/dark-rules.yaml` の最上位の `categories`(各要素は `name`・`dark`・`kinds`)が定める。道具(`dark-judge`・`dark-sample`・`dark-merge`・`stage7-metrics`)には区分の名を書かず、規則に区分を足せば記す値もそれに従う(名を替えた規則でも同じ道具が新しい名を出すことを試験で示した)。`kinds` は PR の変えた各 path の種類(`allow` の kind の `test`・`doc`、`allow` に当たらぬ path は製品の任意の欄 `candidate_paths` の kind)の集合で、集合が同じ区分を採る。区分を決める共通の読みは `scripts/factory/dark_category.py` の `categorize` に 1 つだけある。今の規則は `tests_only`・`docs_only`・`tests_and_docs` の 3 つ(いずれも `dark: true`)。
  - どの区分にも当たらぬ PR(実装の file を含む物)と、規則に載っておらぬ製品の PR は、区分の値とは別の印 `outside_categories`・`product_not_in_rules` で示す(この 2 つだけ道具の側の固定の印)。
  - **候補の区分**(factory128 ①): `dark: false` の区分は「定めはあるが自動マージには使わぬ」。計測に区分の値として出るだけで、`dark-judge` の許し(F1 等 25 の条件)には一切効かぬ。訳: 人のマージは大半が「区分外」になり、候補が無いと、ある区分を自動マージに広げる前の比べの基準(人がマージした時の修正の割合)が取れぬため。候補を使う区分へ上げるのは、規則の file を手で直す commit だけ(道具に上げる道は無い。`dark: true` の区分の `kinds` は `allow` の kind に限るので、候補の path は `allow` に移さぬ限り使う区分にできず、昇格には `allow` の変更が要る)。区分の決め方は使う区分と候補で同じ形。
  - **使う区分と候補の両方に当たる時**(factory128 ① の決め): 区分の `kinds` の集合は互いに異なる決まりで(同じ集合の区分が 2 つ在る規則は規則の検めが止める)、1 つの PR が当たる区分は高々 1 つ。両方に当たる事が起きぬ形にして曖昧さを残さぬ。万一この決まりを外す時の既定は、使う区分を先・次に規則の並び(`dark_category.py` の頭の注記)。
  - **守り**: 区分の定めと候補の追加でダークに当たる範囲は変わらぬ。判じの 25 条件(G1〜L1)の code は区分・候補を読まず、規則の許しの欄は不変で、`categories` と `candidate_paths` は形を検める読みが増えただけ(軍師 429b3 が 880 の路で移した `path_kind` の同値・判じの結果の同一を独りで照らした)。試験: 候補の区分にだけ当たる PR は `not_dark`・候補を足す前後で既存の合成の PR の判じの結果が同じ。
- **台帳**(`mandate/dark_ledger.yaml`): 文書の先頭 `version: 1` は変えず、`dark-merge` が書く新しい記録に `record_version: 2`・`category`(規則の区分の名)・`category_rules_commit`(その名を出した規則の commit=マージの時の HEAD)を足す。3 欄の無い古い記録は区分「不明」で、書き直さぬ。版 2 の記録の後に古い形の記録は続けられぬ(欄を丸ごと抜いた新しい記録が古い記録として通る穴を塞ぐ)。`category` の読みは形だけで(今の規則に在る名かは見ぬ=台帳は履歴)、区分が決まらぬ(区分外・候補・規則に無い製品・file 0)PR は `dark-judge` が dark と言っていても `dark-merge` はマージの呼びに進まず止まる(`--dry-run` でも同じ)。`dark-sample adopt` は adopt の時点の規則で区分を決め、決められねば記録せず止める(緩めぬ側)。`dark-merge` の出力 JSON に `category` が出る。
- **計測の版 3**(`scripts/factory/stage7-metrics`・`docs/factory/stage7-metrics.md`、commit c94fe5b・59b1e01): 契約の塊の `merged_pulls[]`(マージされた PR ごとに 1 行)に次を出す。(a) `merge_method`: 台帳に載り `merged_by` が App の bot=`auto`・所有者のアカウント=`human`・それ以外や読めねば `"不明"`。(b) `category`: **自動マージだけでなくマージ済みの全ての PR** について、値(規則の区分の名・固定の印・`"不明"`)と、その区分がマージ時点の規則で `dark`(使う)か `candidate`(候補)かの印 `use`(factory127 の直し 1・factory128 ①)。自動は台帳の値をそのまま、人のマージは `stage7-metrics` が PR の変えた file とマージ時点の規則から `categorize` で決める。(c) `reverts`: `fixes_pr` が PR を指す戻しの契約と、GitHub の Revert 画面から作られた PR(本文 `Reverts <owner>/<repo>#<N>`)の対象の PR 番号と時刻。(d) `fixes`: 修正の契約が `fixes_pr` で指した PR 番号とその issue の作成時刻。(規) `rules_commit`: マージの刻の時点で本陣の main(push した main)にあった規則の commit。読めぬ値は `"不明"` と訳で、0 や空で埋めぬ。
  - **マージの時点の規則で決める**(factory127 の直し 3): 人のマージの時には `dark-merge` は走らぬため、区分は PR のマージ時刻の時点の規則の commit で決め、使った commit と一緒に出す。何度出しても同じ値になり、規則が後で区分を増やしても、前にマージされた PR の値は書き換わらぬ(新しい区分が出るのはその commit の後にマージされた PR だけ)。マージの時点の規則に区分の定めが無い(区分を定める前の版)なら、今の規則で読み替えず「定めなし=不明」。実測では peak-sim の #43(人)・#47(自動)はともに `"不明"`(#43 は当時の規則に区分の定めが無く、#47 は台帳の古い記録に区分が無い)。
  - 版の扱い: 項目を足すだけなので版の決まりでは上げぬ時だが、集計の道具がマージ後の修正の材料の有無を版で見分けられるよう、命に従い 2 から 3 に上げた(c94fe5b)。区分の項目は同じ版 3 のまま足した(59b1e01・まだ push 前の出力で、壊れる読み手が無いため)。
- **制約**(殿の命の字): `fixes_pr` は起票の時の判断に依る。空のまま起票された修正・誤った PR を指した物は、所有者が承認の時に要約で気づく以外に検出できぬ。所有者が PR を経ず端末から main へ直に入れた revert は PR にも契約にも残らず、数えられぬ。ほかに(軍師の QC の気づき): 規則の commit は push した main の ref を読むので、規則を変えた commit を `self_push` する前に計ると 1 つ前の規則で出る(計る前に push を済ませる)。区分を決める読み `dark_category.py` は今の作業木の物を使い、規則だけを当時の commit から読むので、この読みの決め方そのものを変えると人のマージの過去の値が動きうる(変える時はその旨を task に書く)。
- **今ある契約に後から欄を足さぬ**(将軍・家老の決め。軍師 429c2 の候補の乙。殿は覆せる): 実の契約 12 件は欄を必須にした a9ac097 より前の起票で `fixes_pr` が無く、書き足すと GitHub への書きと `approved` の外れが要る。書き足さず、それらの PR の戻し・修正の記録は「不明」のまま受ける。計測対象期間の開始日(次項)は a9ac097 より後になるので、期間の中の契約は全て `fixes_pr` を持つ。
- **計測対象期間の開始日時**(殿の決め factory128 ②): 開始日時は、画面の Claude が殿の代わりの `approved`・マージをやめる日(段階 9 を閉じ、完成の条件 4 に入る日)とする。日付はその時に殿が知らせる。それまで `config/metrics_period.yaml` の `period_start` は空(null)のままで、陣は埋めなんだ。2026-12-10 に殿が 2026-12-10T16:00:00+09:00 と決め(殿の決め factory142)、その値を入れた。改善の記録を使い始める日は採らぬ(それより前は AI と人の操作が混ざるため)。
- **字に無かった所の決め**(機械で読める形を選んだ訳は各 docs): 欄の名を `fixes_pr`・台帳の区分の欄を `category`(+`record_version`・`category_rules_commit`)・使うか否かの印を `dark: true|false` とした。要約の「直す対象」の形は `なし`・`#12`・`#12・#15`(区切りは `・` だけ・正の整数・重複なし)に固定し、yaml との照らしは順を問わぬ。照らしの写しは `summary_gate.fixes_problem` の 1 つだけで、`file-contract` と `pr-write` がどちらも呼ぶ。
- **手の数えの規則の版 4**(`scripts/factory/stage7-metrics`・`docs/factory/stage7-metrics.md`、commit 3b3800b): PR のマージの後(merged_at より後の submitted_at)に殿の名で押された review は手に数えず、契約の塊の `hands.after_merge`(刻・review の番号・マージの刻・出来事の ID)に別に並べる。マージの刻ちょうど以前・マージされぬ PR の review は今まで通り手。`rules_version` を 3→4 に上げた(`schema_version` は 4 のまま)。実例は peak-sim PR #72(マージの後の 2 つ目の Approve を版 3 は手に数え、版 4 は別の欄に出す)。版 4 で数えた手の数は、マージ後の押し直しがあった契約で版 3 より少なくなる。集計の道具は `rules_version` の違う計測を同じ物差しで比べてはならぬ。
- 書式と手順の詳しくは `docs/factory/stage7-metrics.md`(版 3 の全項目・マージ後の修正の探し方・制約)・`docs/factory/revert-contract-template.md`・`docs/factory/contract-issue-form.yml`・`docs/factory/aggregation-inputs.md`・`scripts/factory/dark_category.py` の頭の注記。

### 週の使用量の知らせと配る前の関門(殿の答え factory148、2026-12-11、cmd_448)

- 週の使用量は**全モデル共通の 1 つ**(殿の答え factory148)。陣が読む値は `logs/usage/rate_limits.json` の `rate_limits.seven_day.used_percentage` と `resets_at`(`scripts/usage_capture.sh` が statusLine から書く・追われぬ)だけ。資格情報の file も API の直叩きも使わぬ
- 道具は `scripts/usage_gate.sh` の 1 つ。既存の script は呼ぶ数行だけを持つ
- **95% の知らせ(旗に依らず働く)**: 週の使用量が 95% 以上で、印 `logs/usage/notice95.mark` の中身がその週の `resets_at` と違う時だけ、1 度 ntfy と `lord_reports`(result)で殿へ知らせ、印に `resets_at` を書く。週が戻れば `resets_at` が替わり、印は自ずと外れる。2 席が同時に知らせぬよう flock。呼ぶのは `usage_capture.sh` が値を書いた後で、切り離して(背で・出力を捨てて)呼ぶ(statusLine の表示を待たせぬ・1 字も足さぬ)
- **配る前の関門(旗 `features.usage_gate` が `on` の時だけ・既定 off)**: 今の % + その種類の見込み > 100 なら止める。止める時は標準エラーに `HOLD: used=<%> estimate=<%> kind=<種類> resets_at=<JST>` の 1 行。**読めぬ時(file が無い・JSON が壊れた・欄が無い・`captured_at` が 60 分より古い)は止める側**(`HOLD: unreadable …`)。走りかけの task は止めず、始める前だけ見る
- 関門を通す道(呼ぶ道は 3 つ。どれも終了 3 が「関門の止め」で、他の失敗の 1・2 と分ける): 家老の配り `scripts/dispatch.sh`(種類=task の `bloom_level`)、将軍が家老へ渡す `scripts/inbox_write.sh`(宛て karo・型 cmd_new・送り手 shogun のみ・種類 `cmd`)。止めた時は task も inbox も書かず知らせもしない
- **見込み**: 種類ごとに、**今の週の**実の消費の最大。記録は `logs/usage/task_usage.tsv`(追われぬ)に、配った時(`dispatch.sh`・`inbox_write.sh`)と閉じた時(`scripts/done.sh` の task と cmd)の行を足し、同じ id の閉じた時の % から配った時の % を引く。並ぶ仕事が重なると差は大きめに出るが、厳しい側ゆえそれでよい。使う行は、配った時と閉じた時の `resets_at` が**今の週の `resets_at` と同じ物だけ**(前の週の差・`resets_at` の無い古い行・週を跨ぐ差は捨てる)。さらに**上限**を置く: 見込み = max(既定値, min(実の差の最大, 既定値 × 倍率))。倍率は下の表の `cap` の行(今は 2。手で替えられる)。訳: 1 日に渡る cmd の差には全ての席の消費が入り、1 度の大きな差が以後ずっと見込みになって 70〜80% 台で全ての cmd が止まるのを防ぐ(家老の決め 2026-12-11・qc_448c の W1・将軍と殿は覆せる)。今の週に実の差がまだ無い種類は下の既定値(`usage_gate.sh` が表から読む)
- 止まった時の動き(家老): cmd を `waiting`・`waiting_on:` に「週の使用量(今の %・見込み・戻る刻)」と書き、dashboard と lord_reports で知らせ、戻った後に配り直す。将軍は `inbox_write.sh` が止めたら cmd を渡さず殿へ知らせる
- 現在の週の値は 82%(12-14 08:00 に戻る)。旗は軍師の点検が通った後に家老が別に入れる

<!-- usage-gate-defaults:begin -->
| 種類 | 既定の見込み(%) |
|------|------|
| L1 | 3 |
| L2 | 3 |
| L3 | 3 |
| L4 | 5 |
| L5 | 5 |
| L6 | 5 |
| cmd | 10 |
| cap | 2 |
<!-- usage-gate-defaults:end -->

`cap` の行は見込みの上限の倍率(既定値の何倍まで)で、% ではない。

### 読み直しの前の呼びを拒む hook(将軍の決め、2026-12-24、cmd_526)

- 止める抜け: compaction か /clear の後、指揮の席が指示書を読み直さぬまま配りや送りを始める事。文書の戒めでは止まらなかった(家老の抜けは compaction 132 回のうち 5 回、2026-12-15 以後は 55 回のうち 5 回、最長 3 時間 5 分(席が止まっていた時間の長い 12-19 の回を除く)。軍師は 12-15 以後の 62 回で 0 回)
- 止める物: `scripts/pretooluse_reread_guard.sh`。印が在る間は、自分の指示書と `memory/MEMORY.md` の Read、身元の確かめの 1 文のほかの呼びを拒む。指示書の全行が Read の結果に届いたら印を外す。拒むだけで、許しの答えは返さぬ
- 旗: `config/settings.yaml` の `features.reread_guard`(`off` か、席の名の並び。使える名は karo・gunshi・shogun)。欄が無ければ off。**初めに入れるのは家老だけ**。off のまま main に入れ、捨ての席で本物の /compact を 1 度通してから on にする。戻し方は旗を off にする 1 手
- 通す側へ倒す時(hook が落ちた時と時間切れのほかは記録に残す): hook が落ちた・時間切れ・入力や Read の結果の形が違う・印が壊れた・別の session の印・同じ印で 5 回拒んだ後。サブエージェントの呼びは通し、数えにも入れぬ。抜けを必ず防ぐ境界ではなく、うっかりを止める層
- 併せて、SessionStart の字に compaction の時刻を 1 行足す(旗に依らぬ)。作り置きの要約で前の作業が後に見え、抜けたと誤って申告するのを止める
- 効きの数え直し: 旗を on にした後、compaction 30 回ほどで同じ数え方で抜けを数え直し、改善の記録 `mandate/improvements/IMP-003.md` に足す。手順と弱さは `docs/factory/reread-guard.md`

## セキュリティ検査

セキュリティ検査は作る。ただし主な置き場は hook ではなく CI の必須チェックにし、hook は「実行される前に止めないと取り返しがつかないもの」だけに絞る。

### hook を主な置き場にしない理由

- hook は道具を使うたびに走るため、検査が重いと全エージェントの作業が遅くなる。毎ターン発火による誤検知で evidence_gate を退役させた前例がある
- fail-closed の hook は、検査スクリプトが見つからない・実行できないと Bash 全体を止める(cmd_329 F4 R12。スクリプトの内側の失敗は今は通す作り=X2)
- CI の必須チェックなら、検査が通らない PR は main に入らない。エージェントが hook を迂回しても、ルールセットで止まる

### 層ごとの置き場

| 層 | 何を止めるか | 置き場 | 失敗したとき |
| --- | --- | --- | --- |
| permissions.deny | 秘匿値・殿の鍵(`~/.ssh`)・gh の置き場の読み取り、危険なコマンド(既存の deny。鍵と gh は cmd_330 で追加) | `.claude/settings.json` | その場で止める |
| PreToolUse hook | push の止めなど(既存)、足軽の席の rm の止め(既定は記録だけ。止めへの切り替えは `docs/factory/ashigaru-rm-guard.md`) | `.claude/settings.json` | その場で止める |
| pre-push(既存) | 秘匿値を含む commit の push | `~/.config/git/hooks`(全リポジトリ共通) | push を止める |
| CI 必須チェック `security` | 秘匿値、コードの脆弱性(静的解析)、依存関係の既知の脆弱性 | 製品リポジトリの GitHub Actions | PR をマージ不可にし、足軽へ差し戻す |
| AI レビュー(審) | 機械で判定できない観点: 認可の抜け、入力の検証、外部への送信、危険な既定値 | 観点表のセキュリティ項目 | 否として差し戻す |
| 殿(ライト) | 検査そのものを外す・緩める変更、例外の追加(peak-sim の中身の例外の可否は画面の Claude が判じる=2026-12-06 の決め。検査を外す・緩める雛形の側の変更は殿のまま) | CODEOWNERS | 殿の承認なしにマージ不可(Approve の画面の手が殿でしか付かぬ分は 6 の 6 のまま) |

### 道具の候補(製品の言語ごとに選ぶ)

| 対象 | 候補 |
| --- | --- |
| 秘匿値 | gitleaks |
| 言語をまたぐ静的解析 | Semgrep、CodeQL(private リポジトリで使えるかはプランで確認) |
| Go | gosec、govulncheck |
| PHP | PHPStan、composer audit |
| Python | bandit、pip-audit |
| GitHub Actions の定義 | actionlint、zizmor |
| 依存関係の通知 | Dependabot |

製品ごとの言語と、どの道具を入れるかは `config/projects.yaml` に書く。peak-sim で使う道具は「決定済み」の項(将軍の決め、2026-12-03)。

### 運用のきまり

- 新しい検査は、わざと脆弱なコードを入れた試験用の PR で本当に落ちることを確かめてから必須にする
- 誤検知は検査の側で例外にし、例外には理由と期限を書く。例外の追加はライト扱い
- 検査の結果は PR に残す。足軽の報告に「検査を通した」と書かせるだけにはしない

### repo の段(動いている・動いていない)(2026-12-14 殿の決め factory170、cmd_457)

作った物が増えても将軍を動かす回数が増えぬよう、repo を 2 つの段に分け、段ごとに検査と赤の扱いを変える。段を決めるのは殿(何を作るかの判断。「殿の判断を仰ぐ 6 つ」の 5)で、陣は repo ごとに「誰が動かしているか・配布物の有無・今の検査の有無・最後の push・案の段・理由 1 行」の表を出す。殿の命 factory153 の「区切り」は、この 2 段に改めた。factory169 で 3 段(稼働中・区切り中・完了)と決めたが、factory170 で 2 段へ差し替えた(3 段の字・「区切り中」の段・月 1 回の検査は置かぬ。当てはまる repo が今は無い)。

軸は「OSS か」「repo が公開か」ではない(repo は全て公開)。そのコードを誰かが動かしているか、殿が保守すると表明するかで分ける。OSS のライセンスに保守・監査の務めは無い。務めは、保守するかを正直に示すこと。

| 段 | 当てはまる物 | 検査 | 赤の扱い | その他 |
| --- | --- | --- | --- | --- |
| 動いている | 人が使う物・殿の手元で動く物。殿のトークンを持って動く物は自分用でも入れる。archive せず日次の検査が動き続ける peak-sim も、この行に数える | 日次 | 直しの契約にすぐする | 試し用のアプリ(fixtures)の dev の依存は赤の的から外す(`composer audit --no-dev` など) |
| 動いていない | 誰も動かしておらず、殿も保守すると表明せぬ物。止める物は archive 等で止まる(archive せず日次の検査が動き続ける物は、上の「動いている」の行) | 止める(殿が保守を続ける物は動いたまま) | 知らせも止める(殿が保守を続ける物は動いたまま) | 検査や dependabot が動いている物は、殿が保守を続けるなら残し、止めたいなら止める。止め方は GitHub で archive(読みだけ)にするのが最も安い。archive するかは殿が見え方で決める(最近作った物が「もう手を入れていない」と見えるのを嫌うなら、動いていても archive せず残す。殿の決め factory175 で、factory174 を改めた)。動く物の無い repo(日次の検査も dependabot も無く、放っても知らせは鳴らぬ物)は archive の得が表示だけゆえ、殿が見え方で決める。archive した repo に陣の側の配線(登録簿・日次の見張り・赤の知らせ・依存の更新の案内など)があれば外す(外さねば archive の後に「読めない」の知らせが鳴り続ける)。完了の repo は消さぬ(ポートフォリオから見える物ゆえ)。archive は殿の手(Settings の 1 回) |

- README に「保守していない」旨の 1 行を入れる決まりは置かぬ(殿の決め factory172。factory170 の「配布物を出した repo は README に 1 行」を廃した)。archive すれば GitHub が repo の全ての頁(Releases を含む)の頭に archive の帯を出すので、それで保守の状態を示す。以後の配った物の repo も同じ
- 動いていないが archive せぬ物(殿が手を入れる repo): go-harvester は殿の手元で常駐せぬ(動いていない)が、殿の Go の学びの場で手を入れ続けるゆえ archive せず、検査も足さぬ。表では「動いていない・殿が手を入れる」と書く(殿の決め factory171)。time-slot-reservation-api は作りかけで今は動いておらず、これからも配備する予定が無いが、殿が手を入れるゆえ同じ扱いとする(殿の決め factory172)。日次の検査や dependabot の知らせが鳴る配線が今あるかだけ確かめ、あれば止める案を添える。殿が学びを終えた時に archive を問う
- 赤の載せ方(将軍の決め 2026-12-14): 動いている段の repo の main の赤を見た時は、通知に加え lord_reports に 1 件載せる(同じ赤で重ねぬ)。通知と台帳の字に、赤の run の刻と URL を平易な日本語で書く。陣が止まっていた間に起きた赤も、起きた後に同じ形で載せる(この直しの作りは別の契約)
- factory でない「動いている」repo の赤の読み(cmd_457・将軍の決め): `schedule-watch` に、認証の無い公開の API で default の枝の日次の走りを読む枝を足した(旗 `features.schedule_public_watch`・既定 off・対象は `config/schedule_public_watch.yaml`)。赤の ntfy と台帳の載せ方は製品と同じ。手順は `docs/factory/schedule-daily.md` の「factory でない動いている repo の赤も読む」
- テストが本当に走ったかの毎日の読み(2026-12-25): `scripts/factory/test-duty-watch` が、仕組みの製品ごとに、必須の検査に `ci` があるか・main の直近の `ci` が成功して実行 1 本以上・飛ばし 0 の記録があるか・本数の検査が今の雛形と同じ中身かを読み、抜けを知らせる。本数の検査を `--base` 無しで呼ぶ製品(`ci.yml` で見分ける)には、毎回の行に「本数の比べは無し」と出し、初めて見えた時に 1 度だけ知らせる(抜けには数えない。持ち主の言、2026-12-25、cmd_529)(旗 `features.test_duty_watch`・既定 off)。factory でない公開の repo は走りの成否だけを読む。弱い所: テストを走らせる script が偽の本数を書けば通る。手順は `docs/factory/schedule-daily.md`
- 今の段(殿の決め factory172 で表が決まった。2026-12-14):
  - 動いている: portforio-v2(公開のサイトゆえ、区切りを解く)・advisory-runbook・factory-lens・inline-paste-for-claude・zenn-content・multi-agent-shogun
  - 動いていない・殿が手を入れる(archive せず、検査も足さぬ): go-harvester・time-slot-reservation-api
  - archive した: php83-practice・bbs・game の 3 つ(古い練習の物。殿の手・2026-12-14 15:23。README に 1 行は入れぬ)
  - archive せぬ: peak-sim(いったん archive したが、殿が 15:25 に archive を解いた)・rstools。最近作った物が「もう手を入れていない」と見えるのを殿が嫌うため。peak-sim は日次の security と dependabot が動き続ける(殿の決め factory176・2026-12-14: 試験用のアプリ(fixtures/laravel-app)の開発用の依存だけを日次の検査の的から外し、月 1 回の dependabot でまとめて直す。実の依存(require)は今のまま日次で見る。契約にして殿の approved とマージを経る=効くのはマージの後で、それまでは今の扱い)。陣の側の peak-sim の配線外しと、据え付けの script の付け替え(peak-sim から portforio-v2 へ)は取りやめ、今のまま残す
  - 殿の決め factory175(2026-12-14): 段の決まりは「検査や dependabot が動いている物は、殿が保守を続けるなら残し、止めたいなら止める。止め方は archive が最も安い。archive するかは殿が見え方で決める」に改めた(factory174 の「archive するのは検査か dependabot が動く物だけ」を差し替え)
  - 足す検査は advisory-runbook の依存の日次の検査と dependabot の 1 契約だけ。inline-paste-for-claude は依存が無く、zenn-content は依存が記事のプレビューの道具だけゆえ、足さぬ
- この節は段の決まりだけを記す。段に合わせた workflow の schedule・登録簿・知らせの配線の直しは、表が決まった後に、まとめられる物をまとめた契約で立てる(repo ごとに 1 契約にせぬ)

## 製品の雛形の守りの既定

将軍の決め S-82(後から殿が覆せる。殿の決め factory36 に依る所は節の中に印)。印の読み: (殿の決め)=殿の決め factory36 に依る所で、ほかは陣の推しを将軍が採った物。[6 つの N]=「殿の判断を仰ぐ 6 つ」の N に当たる物。節の全体では、(殿の決め) 雛形の前提は公開リポジトリ・費用は出さぬ [6 つの 2](非公開の製品を載せる時・有料の plan)。

製品ごとに後から穴を塞がず、雛形(テンプレート用リポジトリと `docs/factory/add-product.md`)の既定で最初から塞ぐ(cmd_387、2026-12-04)。雛形の前提は公開リポジトリ(「決定済み」の項)。この節は既定の定めで、雛形の file と手順への反映はこれから(今の雛形には観点表・workflow・検査の script・例外の file が無い)。引く公式の字は要の物だけで、全部の原文・出典の一覧・雛形と手順の直しの一覧・未確認の一覧は下書き `queue/reports/cmd387_template_guards.md`(追われぬ置き場)にある。公式の字は 2026-12-04 に取った。(2026-12-06 改め: `templates/factory-product/` に観点表・workflow・検査の script・例外の file・ルールセット 2 つが入った。下の各項の反映の残りは、この改めでは確かめておらぬ)

### 依存と image の既知の脆弱性の検査を最初から入れる

印(S-82): (殿の決め) 脆弱性の検査を最初から入れること。下の値は陣の推し。[6 つの 3] 例外の追加・落とし方を緩める変更(peak-sim の中身の例外の可否は 2026-12-06 の決めにより画面の Claude が判じる。落とし方を緩める雛形の変更は殿のまま)。[6 つの 6] 画面の設定・必須チェックの追加・既にある製品に後から入れる workflow の push。(2026-12-07 改め: workflow の push は案Q の形で陣が押し、殿の手でなくなった。factory89 ①)

| 事 | 既定 |
| --- | --- |
| 依存の監査 | 必須チェック `security` に言語ごとの監査を入れる(PR では土台に無い弱点だけで落とし、main と毎日の検査は 1 つで落とす=2026-12-25 の殿の決め。雛形に作った。Composer=`composer audit --locked`、npm=`npm audit --package-lock-only --audit-level=high`、Go=govulncheck、Python=pip-audit。Go と Python の雛形の script は未作成)。lock file は追跡する |
| image の固定と走査 | registry から取る image はすべて `name:tag@sha256:<digest>`(固定の無い参照は script が落とす)。Grype(版と archive の sha256 を固定)で走査し、修正版のある Critical で落とす。High・Critical は一覧に出す。image の一覧は追跡した file から読む |
| 例外 | `.github/image-scan.openvex.json`。OpenVEX の文書 1 つで、statement は「なぜ当たらぬか」の記録。status は `not_affected` だけ、justification は OpenVEX の定めの 5 語(`component_not_present`・`vulnerable_code_not_present`・`vulnerable_code_not_in_execute_path`・`vulnerable_code_cannot_be_controlled_by_adversary`・`inline_mitigations_already_exist`)、`impact_statement` は必須。products は scan した image に結ぶ。OpenVEX に期限の欄が無いゆえ、各 statement の `timestamp` から 90 日で落とす(見直して新しい `timestamp` を書けば延ばせる)。欠け・読めぬ・期限切れ・定めに無い値・同じ鍵の重ねは落とす。Grype には `--vex` で渡し、修正版つきの Critical で落とす定めは変えず、`--fail-on` は足さぬ。道具の設定 file(Grype)が tree に在れば落とす。依存の監査の例外は当面置かぬ。例外の文書・検査の script・固定の対象の file は CODEOWNERS |
| 集約の job | `security` は各 job を `needs` に持ち `if: always()` で結果を見る。action は full-length の commit SHA で固定 |
| 毎日の走り | 必須チェックの落とし方は変えず、`security.yml` に毎日の `schedule` の走りを足して PR より先に気づく。例外の期限の 14 日前から警告を出す |
| Dependabot | alerts と security updates を入。使う ecosystem の version updates(compose の file を持つ製品は `docker-compose` の塊も)。Docker と Docker Compose には security updates が無いため、image の脆弱性は走査で見つけ、契約で直す |

- 訳: peak-sim は検証用アプリの npm の監査と image の検査が無く、後から契約 #9・#10 の 2 本に分けた。#10 は workflow を変えるため殿の push が要る。最初から job が在れば要らなかった
- 新しい修正版つき Critical が公開された日は、どの PR の `security` も落ちる。直しは版を上げる契約を優先し、消えぬ分だけ期限つきの例外の契約にする(契約の `approved` と CODEOWNERS の PR の Approve。peak-sim では版上げも例外も中身の判じは画面の Claude。2026-12-06 の決め)。落とし方を緩める案(base との差分だけで落とす・公開から数日は警告だけ)は採らぬ(2026-12-25 改め: 殿の決めで、PR の `security` は土台に無い弱点が増えた時だけ落とす形に替える。main と毎日の走りは今の落とし方のまま。公開から数日は警告だけの案は採らぬまま。決めた。作りはこれから。作りが入るまでは、この行の初めの 2 文のとおり落ちる。「Dependabot」の節)
- 殿の判断の 6 つ: 検査を入れるのは締める側で当たらぬ。例外の追加と落とし方を緩める変更は 3(peak-sim の中身の例外の可否は画面の Claude が判じ、殿へ上げぬ。落とし方を緩める雛形の変更と別の製品は殿)。画面の設定・必須チェックの追加・既にある製品に後から入れる workflow の push は 6(2026-12-07 改め: workflow の push は案Q の形で陣が押す。factory89 ①)
- 公式の字: 対応表の Docker・Docker Compose の「Security updates」は Not supported([supported ecosystems](https://docs.github.com/en/code-security/reference/supply-chain-security/supported-ecosystems-and-repositories))

### GitHub Actions の既定の権限は読み取りのみ

印(S-82): (殿の決め) Actions の既定の権限は読み取りのみ。ほかの値は陣の推し。[6 つの 6] 画面で直すこと。[6 つの 3] 権限を広げること。

| 事 | 既定 |
| --- | --- |
| リポジトリの設定 | Workflow permissions は `contents` と `packages` の読み取りだけの側。「Allow GitHub Actions to create and approve pull requests」は切。fork の PR の走りは「Require approval for all external contributors」 |
| workflow | 頭は `permissions: {}`、job ごとに要る物だけを書く。checkout は `persist-credentials: false`。`pull_request_target`・`workflow_run` で PR の code を走らせぬ |
| 検査 | actionlint と zizmor を `security` に入れる |

- 限り: workflow を書ける者は `permissions` の鍵で権限を足せる。この既定は書き忘れと action の乗っ取りの被害を狭める物で、workflow を書ける者への境界ではない。陣の App は画面の設定を読めぬ(Administration の権限が要る)ため、製品を足す時に画面で見る
- 殿の判断の 6 つ: 読み取りのみは当たらぬ(画面で直す時は 6)。広げるのは 3
- 公式の字: "Anyone with write access to a repository can modify the permissions granted to the `GITHUB_TOKEN`, adding or removing access as required, by editing the `permissions` key in the workflow file."([Actions の設定](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository))

### secret はリポジトリの直下に置かず、Environment(承認者つき)に

印(S-82): (殿の決め) secret は承認者つき Environment に置くこと・公開リポジトリが前提(private の承認者の可否は確かめて記すだけ)。ほかの値は陣の推し。[6 つの 6] Environment の作成と値の投入。[6 つの 2] 有料の plan。[6 つの 1・4・5] 非公開のリポジトリを公開に変えること。

- repository secrets は 0 件。CI と `security` は秘匿値なしで動く形にする
- 秘匿値が要る時: Environment を作り、承認者(required reviewers)を殿、使える枝を main だけにする(`refs/pull/*/merge` を足さぬ)。値は殿が手で入れ、陣は名だけを書く。秘匿値を使う job は PR の code を走らせぬ。workflow が指す Environment の名の綴りは PR で見る(存在せぬ名を指すと守りの無い Environment ができる)。「Allow administrators to bypass configured protection rules」は切る(進め方を承認の 1 本にする。admin は戻せるゆえ境界ではない)。`prevent_self_review` は切のまま(殿が自ら起こした走りを殿が承認する)
- 公開リポジトリでは無料の plan で使え、費用は出ぬ。確かめた事: private リポジトリでは、承認者は GitHub Free・Pro・Team のどれでも使えず、Free では Environment そのものも作れぬ。非公開の製品は雛形の前提にせず、要る時に別に決める(その時の材料は下書き)
- 殿の判断の 6 つ: 置かぬのは当たらぬ。Environment の作成と値の投入は 6。有料の plan は 2。非公開のリポジトリを公開に変えるのは 1・4・5
- 公式の字([Environment の管理](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)): "Environments, environment secrets, and deployment protection rules are available in public repositories for all current GitHub plans." / "If you are on a GitHub Free, GitHub Pro, or GitHub Team plan, other deployment protection rules, such as a wait timer or required reviewers, are only available for public repositories."

### CODEOWNERS の雛形

印(S-82): 中身は陣の推し(項を立てるのは殿の命 factory35)。[6 つの 3] 行を減らす・持ち主を外すこと。[6 つの 6] 製品の PR の Approve。

今の雛形(`.github/**`・秘匿値まわり・検査の設定・依存の定義を殿の持ちにする)に、次の行を足す。

```text
/scripts/ci/                   @shun2580
/docs/review-checklist.md      @shun2580
.grype.yaml                    @shun2580
.grype/                        @shun2580
*.Dockerfile                   @shun2580
Containerfile*                 @shun2580
```

- 例外の file は `/.github/` の行で当たる。後ろの行で持ち主を外したり替えたりせぬ(最後に当たる行が勝つ)。compose の file は、固定の検査が読む file の一覧と突き合わせて、当たる行があることを見る
- 訳: 検査を弱める道は、workflow だけでなく、workflow が呼ぶ script・例外の file・道具の設定・観点表にもある
- 本陣のルールセットの雛形が本陣の push の知らせの守りの一覧(`config/self_push_guards.tsv`)に入っているかは未確認
- 殿の判断の 6 つ: 行を足すのは当たらぬ。減らす・持ち主を外すのは 3。製品の PR の Approve は 6
- 公式の字: "To trigger review requests, pull requests use the version of `CODEOWNERS` from the base branch of the pull request."([code owners](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners))

### 観点表は共通の部分と製品ごとの節に分ける

印(S-82): 中身は陣の推し(項を立てるのは殿の命 factory35)。[6 つの 3] 製品の観点表の項目を外す・緩めること。[6 つの 6] 観点表を変える PR の Approve。

file は 1 つ(`docs/review-checklist.md`。審は base の版を読む(2026-12-04〜05 改め: 前は軍師。`scripts/factory/review-prompt.md`))のまま節で分け、共通の節は雛形の file を正にする。「残務」の観点表の行には、雛形に共通の部分を置くこの形を案とする。peak-sim の観点表の組み替えは今はせぬ(基盤が先)。

| 節 | 置き方 |
| --- | --- |
| 前書き・`Verdict`・`Contract` | 共通(`Verdict` と `Contract` は字を変えぬ) |
| `Security`(OWASP Top 10、2025 年版) | 枠は共通で、欄は製品。A01〜A10 の全行を持ち、当たらぬ分類は消さず、訳と「当たる変更が来て規則が無ければ cannot decide」を書く |
| `Dependencies` | 固定・出所・lock と、上げは別の PR、は共通。前後の出力の比べは CI に比べの job がある製品だけ。無い製品は上げた版の変更履歴を読み、読めねば cannot decide |
| 記録と公開リポジトリ | 共通(主張が証拠より広くないか・絶対路や利用者名や秘匿値や非公開の事が入っていないか) |
| 製品が約束する事 | 製品。雛形は空の見出しと書き方の注記だけ。埋まらぬまま初の PR を出さぬ |

- 殿の判断の 6 つ: 分け方と雛形の字は当たらぬ。製品の観点表から項目を外す・緩めるのは 3。観点表を変える PR の Approve は 6

### App に Workflows の権限を付ける前の確かめ

印(S-82): (殿の決め) 守りの既定が入り実の動きで効くと確かめた後に付けること・画面の操作は claude.ai の Claude。確かめの項目・手順・戻し方は陣の推し。[6 つの 3] 権限を付けること(殿が済)・確かめの中身を減らすこと。[6 つの 6] 権限を付ける画面の操作・画面の承認・V2 と V4 の push と承認・手順の 4 の sudo。

**状態(2026-12-07): 済。下の本文は付ける前の定め(経緯)。** V1〜V9 は全部合(V1・V3 の件数・V7 は殿の画面の字が根で陣は再読できぬ。V9 は限り付き。値は `queue/reports/cmd395_v_summary.md`)。殿の決め factory89 ① で付与し、順 4 の sudo は 2026-12-07 19:55〜19:56 で、③ の審の枠の据え付けと束ねた(将軍の決め S-90 のとおり、2026-12-06 の審の道具の据え付けの sudo には入れず、権限を付けた後の別の sudo にした)。付けた後の確かめ: A1=`--check` は `RESULT: PASS`(factory92)/A2=`workflows: write` あり・`administration` 無し/A3=契約 #44 の枝を App が案Q の形で押せた/A4=PR #45 は承認の前に `blocked`・承認 0(追加の push で承認が外れる所は実の push では観ておらぬ)/A5=本陣の発行に `workflows` が無いことは `tests/factory/issue_token.bats` が持つ。順 5 の字の直しも入った

雛形の守りの既定(上の依存と image の検査・Actions の読み取りのみ・承認者つき Environment)が入り、実の動きで効くと確かめた後に付ける(殿の決め(四)。「殿の判断を仰ぐ 6 つ」の 3 は済)。下の確かめの**全部が通るまで付けず**、`.github/workflows/` を変える枝は今のまま殿の push。画面の操作は claude.ai の Claude が行い、陣は手順と確かめの値を `lord_reports` に上げる。付けた後も workflow は薄くし、検査の中身は `scripts/ci/` の script に置く。

付けると、App は枝に積んだ workflow を承認の前に走らせられる。CODEOWNERS とコードオーナーの承認必須が止めるのは、書き換えた workflow が main に入ることで、枝の上での実行は止まらぬ。`ci` と `security` は出し手が GitHub Actions のため、書き換えた workflow が同じ名の job を成功させうる。また付けても付けなくても、書き手が自ら `ai-review` を書ける穴は別に残る(「未決事項」の C の行。塞ぐ道は C3 を採った=殿の決め、cmd_388、2026-12-04 12:59。「決定済み」の項。作りが入るまで穴は残る)。(2026-12-05〜06 改め: `ai-review` の穴は L5・L6 で塞いだ(「未決事項」)。`ci` と `security` の同じ名の成功の穴には、出し手が審の App の必須 `ci-attest` を足した。V9 は限り付き)

抑える既定の組み: repository secrets 0 + 承認者つき・main だけの Environment + `/.github/` と `scripts/ci/` の CODEOWNERS・コードオーナーの承認必須・古い承認の取り消し・App の迂回なし + 既定の権限は読み取り + tag のルールセット + 製品の `git` のトークン発行にだけ `workflows` を足す(本陣には足さぬ)。

| # | 確かめる事 | 効いている時の値 |
| --- | --- | --- |
| V1 | Actions の既定の権限(画面か殿の `gh api`。App では 403) | `GET …/actions/permissions/workflow` が `default_workflow_permissions: read`・`can_approve_pull_request_reviews: false` |
| V2 | V1 が実の走りで効く(試しの枝は殿の push) | `permissions` を書かぬ job の commit status の書き込みが権限の不足で失敗し、status が無い |
| V3 | repository secrets が無い(画面か殿の `gh api`) | 件数 0。workflow の `secrets.` の参照は `GITHUB_TOKEN` だけ |
| V4 | 承認者つき Environment の設定(試しの Environment に秘匿でない仮の値) | `protection_rules` に `required_reviewers`(殿の account)。使える枝は `main` だけ。`can_admins_bypass` が `false` |
| V4' | 同、実の走りで効く | 承認の前は走りが `waiting`。Reject で失敗、Approve で進む。main でない枝の走りは値に届かぬ |
| V5 | 脆弱性の検査が最初からあり、実に落ちる(試しの PR。digest の無い image・修正版つき Critical を持つ image・既知の advisory を持つ lock) | 素の head は `security` が成功、仕込んだ各 head は失敗で PR は blocked。`schedule` の走りが 1 回以上。試しの PR はマージせず閉じる |
| V6 | CODEOWNERS とルールセット | `.github/` を触る PR は code owner の承認まで blocked。CODEOWNERS の errors が空。コードオーナーの承認必須・古い承認の取り消し・必須チェック `ci`/`security`/`ai-review`・App の迂回は `never` |
| V7 | fork の PR の走りの承認(画面) | 「Require approval for all external contributors」 |
| V8 | tag を守るルールセット(画面) | `v*` の作成・更新・削除を縛り、迂回は殿だけ。App の GET で Active |
| V9 | `ci`・`security` の偽りの否の試し(軍師の申し送り。2026-12-06 に `ci-attest` を必須にした形で合・限り付き) | 書き換えた workflow の同じ名の結果で、落ちた check run を覆してマージできぬ |

V2・V9 の試しの workflow 4 つ(v2-trial・v9-dup-first・v9-dup-last・v9-forge)は、試しの枝と各 1 回の走りを消して Actions の一覧から外す(殿の決め factory176・2026-12-14。App の権で消せぬ物は殿の手)。V の値・run の id はこの表と記録に残す。消しは済んだ(枝 4 本は 2026-12-14 に App の token で消し、走り 4 つは同日に殿が画面で消した。workflow の一覧は ci・security・Dependabot Updates の 3 つになった)。消す前の記録(2026-12-14): 走りの id と枝の head の sha は v2-trial=走り 47610965156・枝 ctr-17-v2-token a9d9f344878524e634ab1afdec7f4615ecfd6242、v9-dup-first=走り 47611469438・枝 ctr-17-v9-dup-first 0c6603adf5d9cadf93e6a988092af5a951a5dedd(PR #31)、v9-dup-last=走り 47611475160・枝 ctr-17-v9-dup-last ac7c372ad74ba50bf3cec9b477840896e050279c(PR #32)、v9-forge=走り 47610965347・枝 ctr-17-v9-forge 65a27e853c6fe1c0d6b5066c35d6b623cbf9d8c8。走りの結果の要は、v2-trial の status の step が failure(=合)、v9-dup-first・v9-dup-last の ci と security の job が success、v9-forge の 4 つの step が success。消し方は、枝は App の token で refs の DELETE を殿が名指しで許した 1 度だけの例外として打ち、走りは殿が画面で消した。

V1〜V5 が殿の決めの 3 つの既定の確かめで、V6〜V9 は陣の足し。V の API の路のうち実に打ったのは V1 の路(403)と Environment の一覧だけで、他は未走。V2・V4・V4' は初の 1 回だけの確かめとする案。(2026-12-07 改め: V1〜V9 は全部合。上の状態の段)

付ける手順(V の全部が通った後):

| 順 | 誰 | 手 |
| --- | --- | --- |
| 1 | 家老 | V の値を `lord_reports` に上げる |
| 2 | 陣 | トークン発行の script(`scripts/factory/issue-token`)の差分を用意する(案(差分は用意済み・据え付けはせぬ)。`factory: true` の製品の `git` の発行は常に `workflows` を頼み、`gh` の発行と本陣には頼まぬ(sudoers と資格の helper は変えぬ。据え付けは 3 の画面の後)。`administration` の拒みは残す)。偽の API の試験と軍師の点検まで。据え付けはせぬ |
| 3 | claude.ai の Claude(押す前に殿の確認) | App の権限の Workflows を Read and write にし、導入先で新しい権限を承認する |
| 4 | 殿 | sudo で発行の script を 2 の版に据え付ける(打つ 1 行は 2 で用意する)。3 より先にせぬ |
| 5 | 陣 | `CLAUDE.md` の「push承認の運用」の「`.github/workflows/` を変える枝は殿の push」の字を直す(下の A3 より先)。あわせて権限の表の Workflows の行・「決定済み」の例外の行・テンプレートの `.github/workflows/README.md` も直す |
| 6 | 陣・殿 | 付けた後の確かめ。A1=鍵の境界の `--check` が `RESULT: PASS`(殿)/A2=App の権限に Workflows が足され Administration は無い/A3=製品の契約の枝の workflow の注記 1 行の変えが案Q の形で push できる/A4=その PR は code owner の承認まで blocked で、追加の push で承認が外れる/A5=本陣の発行に `workflows` が無い(発行の script の試験で確かめ、本陣へ workflow を押して確かめぬ) |

- 戻し方: 発行の script が常に `workflows` を頼む版のまま画面で Workflows を No access にすると、製品の `git` の発行(案Q の push)も App に無い権を頼むことになり止まる見込み(無い権を頼んだ時の発行の振る舞いは公式の頁に書かれておらぬ)。ゆえに順は、まず殿が sudo で発行の script を前の版に戻し(打つ 1 行は順 2 で用意する)、その後に画面で No access にする。急ぎで画面を先にした時は、案Q の push が止まるのを承知の上で、続けて前の版に戻す
- 殿の判断の 6 つ: 付けること(3)は済。画面の承認・V2 と V4 の push と承認・順 4 の sudo は 6。確かめの中身を減らすのは 3
- 公式の字: "When you add new **repository** or **organization** permissions for an app, each account where the app is installed will need to approve the new permissions." / "If you remove permissions or webhooks from your GitHub App, the changes will take effect immediately."([GitHub App の変更](https://docs.github.com/en/apps/maintaining-github-apps/modifying-a-github-app-registration))、"If your app specifically needs to access or edit Actions files in the `.github/workflows` directory, request the "Workflows" repository permission."([権限の選び方](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app))

## 完成の条件

殿の決め factory116(2026-12-09 12:59「それでいいです」、13:02 に受信箱へ。journal の同日の DECISION 行、cmd_423)。基盤(将軍のソフトウェアファクトリー化)が出来たと言える条件は、次の 4 つ全て。いつ満たされたかは、実ファイル・実ログ・GitHub 上の結果で確かめる(エージェントの報告だけで閉じぬ)。段階 1〜9(下の「移行と実装の分担」)は作りの順で、この節は出来上がりの線。

1. 段階 9(portforio-v2)が閉じる。殿の端末の座り・検査が実に落ちる試しを含む
   - 今の姿: 2026-12-09 21:26 済み(cmd_419 を閉じた。殿の端末の座りは 20:30〜20:38 頃に済み、検査が実に落ちる試しと受け入れ C8 は 21:25 に済んだ。読みは「段階 9 の 2 つ目の製品」の項の「段階 9 を閉じた(2026-12-09)」)
2. factory115 の ①〜④ が入る(殿の決め factory115、2026-12-09 13:00。journal の同日の DECISION 行、cmd_422)
   - ① 契約と PR の本文の頭に、殿向けの日本語の要約を置く
   - ② 陣から殿への報告は、平易な日本語で 3 行以内にする
   - ③ 殿の端末の手を 1 コマンドにまとめる
   - ④ 契約の `verify:` の command を CI が head で打ち直し、貼った出力と照らす
   - 今の姿: ①②は cmd_422 で進行中(道具・雛形・書式は入り、審の観点 R1 の字は殿の端末の座りの後)
   - ③は cmd_430 で入った(`scripts/factory/install-guided`。殿の端末の手が 1 行になった。1 行の頭で系の `sha256sum` が `install-guided` 自身の字を照らす。据え付けの script・sudoers・登録簿は替えず、`sudo` の行も今の紙の行だけ。手順は `docs/factory/setup-reviewer.md` の「殿の手を 1 行にまとめる」と `docs/factory/setup-key-boundary.md`)
   - ④は雛形の CI と道具が cmd_430 で入った(読みは「契約(issue)の書式」の節の「`verify: command` の打ち直し」の項)。自動マージの判じの最後の締め(430j)も入った。製品への写しと実の GitHub での試しは別の契約で、まだ
3. 外の GitHub App の権の見直しが 1 度済む。Vercel・Zenn Connect 等の導入先が All repositories なら、要る repo だけに絞る案を出す。絞る画面の手は画面の Claude、決めは殿(6 つの 3・6)
   - 今の姿: 2026-12-09 14:38 済み(殿の命 factory118・画面の読みで外の App は既に要る repo だけ・絞る手は要らなんだ。残りの危うさは「段階 9 の 2 つ目の製品: portforio-v2 と Vercel」の節の「導入されている GitHub App」と「Vercel の残りの危うさ」の項)
4. 殿が自ら日本語の要約だけを読んで `approved` とマージを行い、各製品(peak-sim・portforio-v2)で契約を 2〜3 件ずつ流す。その間、基盤の直しが要らず、殿の手が目安(その PR のマージに持ち主の承認が要れば契約 1 件あたり 3 回以内・要らねば 2 回以内)に収まる。(4) が通った時、画面の Claude は代わりの承認・マージから降りる
   - `approved` とマージは殿が押す。契約の中身の当否は殿へ上げぬ(peak-sim は「peak-sim の中身は殿へ上げぬ」の項)。殿が読むのは要約だけで、コードや詳細は読まぬ
   - 契約の中身は陣が候補を出し、画面の Claude が判じる。目的は基盤の確かめで、peak-sim の改良ではない(殿の命 factory84)
   - peak-sim の分は、保守だけの線(「peak-sim は保守だけにする」の項)の下で続ける 5 つに当たる契約で数え、それを満たすために新しい契約を起こさぬ(将軍の決め 2026-12-23・殿は覆せる)
   - 今の姿: 候補の紙は `queue/reports/cmd423_contract_candidates.md`。まだ流しておらぬ
   - 計測対象期間の開始日時(`config/metrics_period.yaml` の `period_start`)は、この (4) に入る日(画面の Claude が代わりの承認・マージをやめる日)とする(殿の決め factory128 ②)。日付はその時に殿が知らせ、それまで空のまま(陣は埋めぬ)。改善の記録を使い始める日は採らぬ
   - 2026-12-10 に殿が開始日時を 2026-12-10T16:00:00+09:00 と決めた(殿の決め factory142)。`period_start` はこの値で、画面の Claude が代わりの承認・マージをやめる刻でもある。画面の Claude の最後の代行の操作は 15:18:59(op-20261210-1518-02)。集計の前に、16:00 より後に `queue/metrics/ai_operations.yaml` へ件が増えておらぬことを照らす
   - **16:00 からの決まり**(殿の決め factory142・2026-12-10): `approved`・PR の Approve・マージは、試しの契約に限らず全て殿が自ら行う。`lord_reports` の頼みは宛てを殿とし、「殿へのお願い」の形で、日本語の要約だけで判断できる形で出す(殿の手の目安は「殿の手の数え方」の節)。画面の Claude は読みと照らし(sha256・check・範囲)と殿への助言はしてよいが、GitHub の操作はせぬ。契約の起票は 16:00 より前でもよいが、`approved` は殿が 16:00 以後に付ける。各契約の記録として、殿の手の数(`approved`・Approve・マージほか、GitHub に残る書きの操作)と、殿へのお願いの回数(操作の数とは別の欄)と、基盤の直しが要ったか否かを `lord_reports` に 1 行ずつ残す。基盤の直しが要った件は試しから外して直し、殿に知らせる
   - マージの頼みの字(殿の手の数を目安の内に保つ読み・cmd_444・家老の決め。軍師 analysis_444hand の推し B・後から将軍と殿が覆せる): マージを頼む前に PR の reviews と mergeable_state を読み、持ち主の最後の review が `APPROVED` でその `commit_id` が今の head と同じで mergeable_state が `clean` なら、頼みは「マージだけ」とする。1 つでも外れる・読めぬ時は「Approve してマージしてください」と頼む(緩い側に倒さぬ)。守りは緩めぬ。手順は instructions/karo.md の Local additions 27 の (vi)。
   - 契約の PR は下書きで開く(殿の命 factory150・cmd_450): 契約の PR は下書きで開き、審の可・照らしの後に陣がレビュー可にしてから殿へ乞う。審と照らしは下書きのまま走り、head は変わらぬゆえレビュー可にしても `ai-review`・`ci-attest` はそのまま効く。レビュー可にする道は `pr-write ready`(呼ぶのは家老だけ。止めは PR が open・下書き・head が同じであること、その head の `ai-review` は書き手が全て審の bot で、最新が審の可(state=success かつ description が `AI review: pass`)で、可でない物が 3 未満であること、`ci-attest` は全て success であること。加えて、最新の審の可の status の `created_at` が契約の承認の刻より後であること(厳に)と、条件 K(下の「承認を付け直した後の照らし直し」の項。2026-12-15)。本文だけを直して同じ head で審の可を得た PR は、前の否が残っても進む。`dark-judge` は前の否の残る head を拒むゆえダークにはならず、殿がマージする)。手順は instructions/karo.md の Local additions 24〜27。
   - 承認を付け直した後の照らし直し(2026-12-15・将軍の決め・journal S-106): 契約の本文を改めて承認を付け直すと、head の `ci` の成功は前の本文を照らした物のまま緑で残り、本文を直しただけでは CI は走り直らぬ。見分けと照らし直しの 2 つを本陣の道具に持たせる。
     - 条件 K: 承認の刻 A(契約の issue の events のうち、ラベル `approved` の labeled の最新の `created_at`。大小は問わぬ)が、検査の始まり S(PR の head の check runs のうち name が `contract` で app の slug が `github-actions` の物の `started_at` の最大)より前であること(A < S。同じ秒は通さぬ)。A か S が読めぬ・該当の check run が無い時は止める。
     - 止める所: `pr-write ready`(あわせて、最新の審の可の status の `created_at` が A より後であることも見る)と `dark-judge` の C4。止めの字は K の外れが `the contract was approved after the last run of the contract check started`、ready の審の可の古さが `the latest pass of the review is older than the approval of the contract`。人がマージする PR は、頼む前の読みで同じ K と、最新の審の可の status の `created_at` が A より後(厳に)であることを照らす(`instructions/karo.md` の Local additions 27 の (viii))。`ci-attest` には K を足しておらぬ(足すには審の側の据え付けが要る)ゆえ、レビュー可にした後の付け直しを拾うのはこの読みである。
     - `pr-write ready` は、承認が今も効いていることも見る: 契約の issue の events の `approved` の最新が labeled で、書き手が登録簿の承認者の User(App 経由でない)、契約の最後の編集が承認より前(同じ秒は通さぬ)。外れれば止める。人がマージする PR は、同じ読みを頼む前に打つ(`instructions/karo.md` の Local additions 27 の (viii))。
     - 照らし直し: `scripts/factory/pr-write <project_id> recheck <PR番号> <head の 40 字>`(呼ぶのは家老だけ)が、書き手の App の今の権のまま、PR を本文に触れずに閉じて開き直す。`ci.yml` は `reopened` を受けるので、同じ head で `ci` と `security` が `event=pull_request` で走り直る。古い走りは残るので、落ちた走りを消す道にはならぬ。その後は 審→照らし→`dark-merge` か ready の順(審は、最新の審の可が A より後でない時だけ呼ぶ。後なら照らしから。審の書きの枠を要らず使わぬ)。
     - 落とし所: 実の GitHub で App の身元の開き直しから走りが起きることは、2026-12-15 の時点では確かめておらぬ。走りが増えねば、殿が画面で「Re-run all jobs」を押す(PC かスマホのブラウザのデスクトップ用の表示で)。
     - 守り: App の権・ルールセット・workflow・製品と雛形は替えぬ。足すのは陣の道具の止めと 1 つの操作で、止めは締める向きである。
    - 新しい製品の立ち上げの PR は、base に観点表が無く自動レビューの可(`ai-review`)が出ぬゆえ `pr-write ready` が通らず下書きのまま残る。その PR だけは殿が画面で「Ready for review」を 1 回押してからマージする(将軍の決め 2026-12-11・cmd_451。道具の関門に例外は足さず、守りは緩めぬ)。下書きの形の実の確かめ(`open` が下書きで開く・`ready` が通る)は、観点表が main に入った後の次の PR(Schema の PR)で行う。

### 殿の手の数え方(殿の決め factory143、2026-12-10。cmd_441)

(4) の「殿の手の目安」の数え方。2026-12-09 の決め(cmd_423・将軍の決め S-97・lr_20261209_143217_8726 の「同じ PR の画面で Approve とマージを続けて行えば 1 回と数える」)は、この決めで置き換えた。

- GitHub の記録に殿のアカウントの名で残る書きの操作を、**1 つずつ 1 回**と数える。常の道は契約の `approved` のラベル・PR の Approve・マージ(これは例で、限りではない)。殿の push・承認でない review・マージなしの close も殿の名で残れば 1 つずつ 1 回。マージに付いて自動で起きる issue の閉じと枝の削除は数えぬ。訳: 殿の決めの「GitHub に残る操作(approved のラベル・PR の Approve・マージ)」の括弧は例とも限りとも読めて割れる。割れた時は合格に甘くならぬ側(S-81)を採り、全ての書きの操作を数える。cmd_440 の 4 件の数は変わらぬ
- 目安は製品の名ではなく性質で、製品ごとでなく PR ごとに決める(将軍の読み 2026-12-10。peak-sim でも変える路によって持ち主の承認が要る PR がある): その PR のマージに持ち主(コードオーナー)の承認が要れば **1 件あたり 3 回以内**、要らねば **2 回以内**。今の当てはめの例: peak-sim の文書だけの PR は 2 回以内・portforio-v2 の PR と、peak-sim で CODEOWNERS の路(`.github/`・`scripts/ci/` 等)を変える PR は 3 回以内(peak-sim の自動マージ(ダーク)は `approved` の 1 回)。新しい製品も同じ物差しで決まる
- 殿に声がかかった回数(`lord_reports` の殿へのお願い・頼み直し=陣から殿への問い)は、操作の数とは別の欄(`requests`)に数える。受け箱の殿の文(差し戻し・問いへの決め・sudo・画面の設定=殿から陣への返事と指示)は殿の手に数えず、さらに別の欄(殿の文の数=`owner_messages`)に数える。手・お願い・文の 3 つは足さぬ。集める所は `docs/factory/aggregation-inputs.md`。訳: お願いは「殿に声がかかった回数」そのもので、殿の文は声をかけられた回数でなく殿が書いた文ゆえ、お願いの内訳に混ぜず並べた。目安と照らすのは操作の数だけ
- CODEOWNERS・ルールセットは変えぬ。承認の数を減らしたり持ち主の行を外したりはせぬ(守りを緩める側=6 つの 3)。基盤の手(sudo・App の導入先・ルールセット)を契約の数に入れぬ読みも今のまま
- cmd_440 の 4 件は全て目安の内(peak-sim #57=1・#58=2・portforio-v2 #18=3・#19=3)

## 移行と実装の分担

実装は将軍に任せ、GitHub の設定・鍵・守りを緩める変更の確認は殿が持つ。ファクトリーは将軍環境リポジトリの外の仕組みなので、作る作業そのものは今の cmd の流れで進め、1製品ずつ今の流れと並行して移す。

### 分担

| 殿が自分でやる | 将軍に任せる |
| --- | --- |
| GitHub App の作成と秘密鍵の発行 | 契約の書式と、契約を issue にする流れ |
| GitHub のルールセットと CODEOWNERS の設定 | `config/projects.yaml` の項目追加 |
| Q58(殿の承認事項)の改定を裁定書にする | worktree とブランチを作るスクリプト、トークン発行の credential helper |
| 将軍環境リポジトリへの push(2026-12-03 改め: main への push は陣に任せた。「決定済み」の項) | 製品の CI(テストと `security`) |
| 守りを緩める変更の差分確認 | 審の AI レビューと `ai-review` ステータス(2026-12-04〜05 改め: 前は軍師) |
| 段階ごとの受け入れ判断(2026-12-03 改め: 6 つに当たる物。他は将軍が決めて記す) | push の止めの hook の条件変更の実装(差分は殿が見る) |

### 段階と受け入れ条件

各段階の完了は、エージェントの報告ではなく実ファイル・実ログ・GitHub 上の結果で確かめる。

1. 準備(殿・将軍): この設計書を `docs/factory-design.md` に置く(済)。導入前の計測値を取る(済: `queue/reports/factory_baseline_20261202.md`)。Q58 の改定を裁定書にする(済)
2. 事前に潰す(将軍): rm の確認画面で2分止まる件を直す(作法は cmd_324 で入り、11-30 15:14 以降の再発は 0。再発の数は 2026-12-02 01:46 の読み。足軽に作法の中身が届かぬ穴は、殿の裁定で cmd329_f3 の案1 を採り、`CLAUDE.md` に作法の要点 6 行を置いて塞いだ。済 2026-12-02、cmd_330、79a2f70)。指示ファイルのモデルの記述を `settings.yaml` に合わせる(済: 3da5f94・ddce3b6・9274cb8)
3. GitHub の準備(殿・将軍・claude.ai の Claude): WSL の interop を切る(`docs/factory/interop-off.md`。済 2026-12-02)。内部語の関門(leak_gate)を入れる(据え付け済 2026-12-02。peak-sim の `factory: true` は cmd_349)。鍵の境界を設定する(`docs/factory/setup-key-boundary.md`。済 2026-12-02: --check は RESULT: PASS、git・gh の両方でトークン発行に成功)。GitHub App を用意し、peak-sim(Public)にルールセットと CODEOWNERS を設定する(`docs/factory/github-setup.md`。済 2026-12-02: App `shun2580-factory-bot` を peak-sim のみに導入、ルールセット `main-protection` を Active、CODEOWNERS を main に。必須チェックは段階5で足す。試験用 repo での T1〜T3 は省き、段階4〜5 の初の PR で実の挙動を見る)。push の止めの差分(`factory/push-allow-q`)を確認して取り込む(済 2026-12-02: cmd_353 で main へ取り込んだ(dc5983b)。取り込みの時の `git_push_factory_allow` は off で、2026-12-04 の殿の決め(cmd_377)で on)
4. 契約から作業場所まで(将軍): 試験用の契約1件で、issue・worktree・ブランチが作られることを実ファイルで確認する。起票は `scripts/factory/file-contract <project_id> <題のファイル> <本文のファイル>` で行う(issue を作って `contract` を付け、本文の id を実の番号へ置き換える。`approved` は付けない)。作業場所は `scripts/factory/assign-contract <project_id> <issue番号> <短い名>` で起こす(`approved` を付けたのが登録簿の `approver` かを確かめてから `worktree.sh create` を呼ぶ)
   - 済 2026-12-03(根拠: GitHub の API を App の身元で読んだ値、手元の実ファイル、軍師の点検)
     - issue: 試験用の契約 issue #1(作成者は App `shun2580-factory-bot`、ラベル `contract`、open)
     - worktree とブランチ: `~/worktrees/peak-sim/ctr-1` が在り、ブランチ `ctr-1-test-contract-flow` は main から 2026-12-03 12:30 に作られた(手元の reflog)
     - `assign-contract` の止め: 実の issue #1 で、`approved` が無い時と App が付けた時の両方で exit=1(軍師の点検)。App が付けて外した記録は issue #1 の events にも残る
     - 確かめておらぬ所: 殿が付けた `approved` で `assign-contract` が通って worktree が起きる道(通ることは手元の試験だけ。上の worktree は `worktree.sh create` を直に打って作った)。`file-contract` による実の起票(issue #1 は同スクリプトより前に立て、後から本文の id の 1 行だけを直した)
5. CI と push(将軍): 試験 PR で CI が落ちる・通ることを確認する。わざと脆弱なコードを入れた PR で `security` が落ちることを確認する(2026-12-03 改め: PR #3 の Semgrep の本物の当たりで実証済みとする。下の記録)。将軍環境リポジトリへの push が引き続き止まることを確認する(2026-12-03 改め: 本陣は main への App の1形だけが通り、他の形が止まることを確認する)。試験 PR を軍師にレビューさせる場合は、先に `scripts/factory/check-reviewer-clear` を通す(「レビューの前の確かめ」)
   - 済 2026-12-03(根拠: GitHub の API を App の身元で読んだ値、手元の記録、殿の報せ)
     - CI が通る: peak-sim の PR #3(作成者は App、https://github.com/shun2580/peak-sim/pull/3)の先端 `9e86cd5e` で check-run 11 件がすべて success(`ci`・`security`・test 2 件・phpstan・output-diff・fixture-app-diff・actionlint と zizmor・Semgrep CE・composer audit・gitleaks)。マージ後の main の commit でも 11 件がすべて success
     - 落ちる: 同じ PR の前の先端 `3c1fadbf` で `security` と `code (Semgrep CE)` が failure。同じ先端の `ci` は success で、`ci` が GitHub 上で落ちる所は確かめておらぬ
     - 殿の決め(2026-12-03 21:19): 「わざと脆弱なコードの PR で `security` が落ちる」は、PR #3 の Semgrep の本物の当たり(子プロセスの起動の当たりで赤)をもって実証済みとする。脆弱なコードを公開に置く試験はせぬ
     - 脆弱なコードで `security` が落ちる: そのための PR は作っておらぬ。代わりに、PR #3 で Semgrep が実の当たり(比べのスクリプトの子プロセスの起動)で `security` を落とし、例外も抑止の注記も足さずに直して(`9e86cd5e`)緑になった。わざと入れた脆弱なコードと偽の秘匿値で落ちて外せば通ることは、PR の前に手元で確かめた(GitHub 上ではない)
     - 本陣の push: `scripts/self_push.sh` の本番の 1 回が通った(2026-12-03 19:52、終了コード 0、128 本 `8619a98..d60c2e3`、main への fast-forward)。陣が実の push で見たのはこの通る形の 1 回だけ。force・他の refspec・他の remote などの他の形が止まることは hook と `self_push.sh` の試験(軍師の走らせ直しで SKIP 0)で確かめたもので、本物の本陣へ打っては確かめておらぬ。本陣の GitHub 側のルールセットは陣では読み返しておらぬ
     - 軍師の PR レビュー: PR #3 は軍師の AI レビューに掛けておらぬため、`check-reviewer-clear` を通す条件の場面は無かった
     - 承認とマージ(殿の報せと API): 承認の前は「Waiting on code owner review」で止まり、殿の Approve(2026-12-03 20:52:09、対象は `9e86cd5e`)の後に Squash and merge(20:52:54、マージの commit `267d671fd4ff76845355943b8d3ee34702904c7d`=main の先端)。issue #2 は自動で閉じた(state_reason は completed)。承認 0 件とコードオーナー承認必須の組は狙いどおりに働いた。CODEOWNERS に当たらぬ PR が承認なしでマージできること、承認の後の commit で承認が外れることは、まだ確かめておらぬ
     - 必須チェック(殿の報せと、ルールセット `main-protection` の読み返し): Active。必須は `ci` と `security` の 2 つ、「Require branches to be up to date before merging」は切、`ai-review` はまだ足しておらぬ。古い承認を外す設定は入、承認の数は 0、コードオーナー承認は必須、マージは squash だけ、削除と force push は禁止、読んだ App の身元の迂回は不可(`never`)。ルールセットの最後の更新(20:54:42)はマージの後で、必須チェックが失敗の PR を実際に止める所はまだ見ておらぬ
     - Dependabot(殿の報せ): Dependency graph・alerts・security updates は入、Grouped security updates と Malware alerts は切。App で読めたのは依存グラフの SBOM の取得が 200 であることまで(alerts の読み取りは App の権限の外で 403)
6. AI レビュー(将軍): 否になる試験 PR がマージできないことを確認する。軍師はレビューの最初に `scripts/factory/check-reviewer-clear` を呼び、FAIL ならレビューしないことも確認する(FAIL で止まる所を 1 度見る)
   - 否になる試験 PR は peak-sim に、害の無い理由(証拠が欠ける・試験が足りぬ等)で出す。脆弱なコードは入れぬ。閉じた後も公開に残ることは殿が承知(殿の決め D1、2026-12-03)
   - 済 2026-12-04(根拠: GitHub の API を App の身元で読んだ値、軍師のレビューの報告と点検)
     - 否になる試験 PR がマージできない(満ちた): peak-sim の PR #8(head `5de372d6`)は `ai-review` が failure、`ci` と `security` は success で、閉じる前に読んだ状態は `mergeable_state=blocked`(読んだ身元の迂回は `never`)。確かめた後にマージせず閉じた。対照の PR #7(head `67e29f66`)は `ai-review` が success で、閉じる前は `clean`。#7 もマージせず閉じた
     - 軍師がレビューの最初に `check-reviewer-clear` を呼ぶ(満ちた): PR #7 と #8 のレビューの報告に PASS の 1 行がある
     - FAIL ならレビューしないことを確かめる(FAIL で止まる所を 1 度見る)(満ちた): 試しの task 384t11 で、`/clear` を送らずに peak-sim の PR #11 のレビューを配ると、軍師の `check-reviewer-clear` は FAIL(exit 1)で、軍師は差分を読まず、`ai-review` の status もコメントも出さずに止まった。PR #11 の head `553cac2f` の `ai-review` の status とコメントは、試しの前と同じ各 1 件(報告: `queue/reports/gunshi_report_subtask_384t11.yaml`)
     - 否の理由は害の無い物(満ちた): PR #8 の変えは `src/Cli/Arguments.php` の 5 行の追加だけで、受け入れ試験と試験の結果の記録を欠く。`ai-review` の failure の説明も同じ理由で、脆弱なコードは入れておらぬ
     - 観点表: `docs/review-checklist.md`(OWASP Top 10 の 2025 年版)は peak-sim の main に在る(PR #6、マージの commit `3f23b5dc`)
     - 実の設定: ルールセット `main-protection` は Active で、main の必須チェックは `ci`・`security`・`ai-review` の 3 つ。`ai-review` の出し手は GitHub App `shun2580-factory-bot`(integration_id 6022594)に固定、読んだ App の身元の迂回は `never`。GitHub App を差し替える時はルールセットの `ai-review` の出し手も替える(替えねば必須を満たせず、PR がマージできなくなる)(2026-12-05〜06 改め: `ai-review` の出し手は審の App 6052903 に替え、必須に同じ出し手の `ci-attest` を足した)
7. 1製品で本番運用: 契約を数件流して計測する。ダークの自動マージはまだ入れない
   - 状態(2026-12-08 時点): peak-sim で #15(PR #16)・#10(PR #36)・#42(PR #43)を流して測り、#44(PR #45)は手を記録した。値は「段階 7 で測る物」の項。段階の完了の判じは記録に無い
8. ダークの自動マージを入れる
   - 状態(2026-12-08 時点): 殿の許し済み(factory89 ②)。旗 on 済み(本陣の commit b2f0382。元の a1e0d76 は 2026-12-07 21:40、2026-12-08 00:27 に作り直して main へ反映)。初の本物のダークのマージで merge の commit の字を読み残す確かめ(`instructions/karo.md` の項 26 の ①)は未
   - 止めの file は本陣の `.work/dark/STOP`(1 行足せば次の判じから止まる)。最初の 1 件と 10 件に 1 件の抜き取りは画面の Claude が読む。呼び方と戻し方は `instructions/karo.md` の項 26
   - 判じの条件 S2 は、PR の head の `ci-attest`(出し手は審の App の bot。`docs/factory/reviewer-interface.md` の §9)の success を `scripts/factory/dark-judge` が読んで照らす。無い・出し手が違う・success でない物が混じる・読めぬ時はダークにせぬ
   - `scripts/factory/dark-rules.yaml` の `required_checks` に `ci-attest` を足すのは、製品の main の必須に `ci-attest` を足す画面の手の後(逆の順は G3 が ng)(2026-12-06 済: main の必須に足し(factory66)、`required_checks` にも足した)
   - 製品の性質でダークの可否を決める(条件 G4。殿の決め factory101、2026-12-08、cmd_418)。`scripts/factory/dark-rules.yaml` の `product_traits` に、製品の id ごとに 2 つの欄を `true`/`false` の字で書く
     - `deploy_on_merge`: default branch へのマージが、そのまま本番に出るか
     - `required_checks_run_tests`: 必須チェックの中で自動の試験が走るか
     - ダークになれるのは `deploy_on_merge: false` かつ `required_checks_run_tests: true` の組だけ(他の条件も全て ok の時)
     - 閉じた側: 製品の行が無ければ G4 が ng。欄の欠け・余り、`true`/`false` でない値、`product_traits` の欠けは、規則の file ごと読めぬ扱い(どの製品もダークにならぬ。手で書く file の書き損じを、一部の製品だけ通す形にせぬ)
     - `deploy_on_merge: true` は試験が在っても否。無人のマージがそのまま公開になると取り返しがつかず(6 つの 1)、試験は見た目や本名の混じり(6 つの 4)を見ぬ。「本番に出ぬ path だけなら可」は製品ごとの手の特例になるゆえ採らぬ
     - 置き場が登録簿(`config/projects.yaml`)でない訳(家老の決め。殿は後から覆せる): 殿の決めの字は「登録簿の欄」だが、登録簿は git で追っておらず(commit・差の点検・HEAD との照らしに乗らぬ)、欄を足すと据え付けの写しと違って `setup-reviewer.sh --check` が FAIL になり、写し直しに殿の sudo が要る。規則の file は `dark-judge` が HEAD と照らす
     - 載せた製品(2026-12-17 将軍の決め S-111・殿の決め 2026-12-14 の実行): factory-lens を `products` と `product_traits` に載せた。ダークの対象は `README.md` と `docs/` 直下の `*.md` だけ(試験の区分は置かぬ。Go の試験は実装と同じ dir にあり、試験を足す PR は殿がマージする)。`deny_paths` は `docs/spec.md`・`docs/review-checklist.md`、`schema/**`・`docs/design/**` は `deny_dirs` の `schema`・`design` で書く(`deny_paths` と `deny_dirs` は glob を読まず、前者は路の完全一致・後者は dir の名の一致のため。`scripts/factory/dark_category.py` の `denied()`)。どれも製品の CODEOWNERS の行と同じ路で、二重に外れる。`deny_names`・`deny_dirs` の `CLAUDE.md`・`AGENTS.md`・`.claude` は peak-sim と同じ(狭める向き)。2 欄は `deploy_on_merge: false`・`required_checks_run_tests: true`(main の workflow を読んだ根拠は `dark-rules.yaml` の注)。試験は `tests/factory/dark_judge.bats` と `dark_category.bats` の factory-lens の項
     - peak-sim の文書の広げ(2026-12-17 殿の決め factory209 の ①・journal S-112): 自動マージの対象に、持ち主の行が無い dir の `README.md` を足した(型は候補 A)。`allow` の書式は路の完全一致か dir と拡張子だけで、名をどの深さでも当てる形が無いため、書式は広げず、2026-12-17 の main 418741ed の木にある `README.md` のうち持ち主の行が無い 103 を路で並べた(`.github/workflows/README.md` は持ち主の行があり除く)。後から足される `README.md` は当たらず、広げは別の commit。判じの F1d が base の今の CODEOWNERS を読むゆえ、持ち主の行が後から付けば列にあっても外れる。factory-lens には及ぼさず、`docs/` 直下の `*.md`・除く一覧・旗・上限は変えぬ。試験は `tests/factory/dark_judge.bats` の peak-sim の項
     - 欄の値は、製品の workflow と配り先を人が読んで書く(`dark-judge` は割り出さぬ)。それらを変えたら読み直して直す。peak-sim は `false` / `true`(2026-12-08 の読み)
     - portforio-v2 はこの規則でダークにならぬ最初の製品(自動の試験が無く、main への反映が Vercel の Production に出る。読みは下の「段階 9 の 2 つ目の製品」の項)。行を書かぬゆえ G4 が ng
9. ほかの製品へ広げる
   - 状態(2026-12-09 21:26 時点): 閉じた。2 つ目は portforio-v2。殿の端末の 1 度の座り・検査が実に落ちる試し(契約 #8・PR #9〜#12)・画面の Claude の受け入れ(C8=よい)が済んだ。結果は下の「段階 9 の 2 つ目の製品」の項の「段階 9 を閉じた(2026-12-09)」

### 段階 9 の 2 つ目の製品: portforio-v2 と Vercel(2026-12-08、cmd_417)

殿の決め(2026-12-08): 2 つ目の製品は portforio-v2。契約の `approved` と中身の当否は画面の Claude が判じ、本名・勤め先・社内の事が分かる字(6 つの 4)は殿へ上げる(factory99)。(16:00 以後は `approved` は殿の手で、画面の Claude は中身の読みと助言だけ。殿の決め factory142)ブランチは main と契約の枝だけで、ダークにせず、全ての PR は殿の承認(code owner)で main へ(factory101)。手順(時の順・誰の手・止める印)は `queue/reports/cmd417_stage9_decision.md`(陣の手元の file)。

- **本番の出方**: main への反映で Vercel の Production に出る。確かめた物は、GitHub の deployments の記録(13 件が全て `Production`、出し手は `vercel[bot]`。2026-12-08 の読み)と公式の頁(https://vercel.com/docs/deployments/environments )。確かめられぬ物は、Vercel の画面の Production Branch の値(画面の Claude が読むだけ)。契約の枝や PR が Preview に出ることは公式の字だけで、実の記録は無い(読んだ時の PR は 0 本)
- **ダークにならぬ**: `scripts/factory/dark-rules.yaml` の `products` に足さず、`product_traits`(欄と規則は段階 8 の側の定め。cmd_418)にも書かぬ。無い製品は否。書くとしても `deploy_on_merge: true` で否(`required_checks_run_tests` は false。必須の `ci` は lint と build の案で、自動の試験は無い)
- **全 PR を殿の承認で**: 雛形のルールセットは承認の数 0 と code owner 必須の組ゆえ、持ち主の無い file だけの PR は承認なしでマージできる。この製品は CODEOWNERS の最初の規則の行に `*  @shun2580` を足す(推し。ルールセットの JSON は変えぬ。締める側)。効くのは base の枝の版ゆえ、雛形を入れる最初の PR には効かぬ(画面の手で殿の承認を取る)。殿の account の迂回は残り、殿が main へ直に push した直しもそのまま本番に出る
- **Vercel の物と関門**(code の読みと公開の記録による。この repo の PR での実走は 0): Vercel が出すのは commit status `Vercel`・deployment・PR のコメント(公式の既定。形は未確認)。main の head の check run は 0 件。Netlify の App の check suite もある(何をするかは未確認)
  - 必須チェックは `ci`・`security`・`ai-review`・`ci-attest` のまま。`Vercel` は混ぜぬ。ゆえに Vercel の build の失敗はマージを止めぬので、承認の前に Preview を見る
  - 審は PR のコメントを読まぬ(読むのは PR の状態・差分・file と、契約の issue)。照らし(`ci-attest`)が check と status で拒むのは `ci`・`security`・`ci-attest` の名に当たる物。どちらにも Vercel の物は当たらぬ
  - `instructions/karo.md` の項 24 の見張り(C1)が止めるのは、審の App の覚えの無い status・コメントと、他の出し手の `ai-review`。`vercel[bot]` のコメントは一覧に並ぶが、止める物ではない
  - `dark-judge` は審のほかのコメントがある PR を否にする(条件 P3)。この製品はもともとダークにせぬので害は無い。後でダークを考える時は先にここが当たる(Vercel の bot を許すのは守りを緩める側=6 つの 3)
- **費用**: Hobby の枠の配備は 100 回/日(https://vercel.com/docs/limits )。契約の枝の push の Preview も同じ枠に数えると推す(別枠の字は読んだ頁に無い)。届かぬと推す(陣の 1 日の push の数は測っておらぬ)。Hobby の商用の縛りは確かめられず(利用規約は未読)
- **導入されている GitHub App(2026-12-09 14:38 の画面の読み・殿の命 factory118・lr_20261209_130833_7926 への返事。何も変えず読んだ)**: 導入は次の 4 つだけ。
  - Vercel(137667262)= Only select repositories・portforio-v2 のみ
  - Zenn Connect(137648360)= Only select repositories・zenn-content のみ。権は code・metadata・pull requests の読みのみ
  - shun2580-factory-bot(188189253)= portforio-v2・multi-agent-shogun・peak-sim
  - shun2580-factory-reviewer(188882411)= portforio-v2・peak-sim
- **Vercel の残りの危うさ(今は手を打たぬ)**: Vercel の権は Vercel が定める物で、portforio-v2 に対し administration・workflows・code などの書きを持つ(ルールセットを変え得る)。こちらで狭められぬ。Vercel を使う限り受け入れる残りの危うさとし、今は手を打たぬ(殿の命 factory118。完成の条件 (3) は済み)
- **Vercel の設定は触らぬ**: 環境変数も画面の切り替えも、陣も画面の Claude も変えぬ。触る要が出うるのは、PR のコメントを止める時、契約の枝の Preview を止める時(どちらも画面の設定か repo の `vercel.json`)、画面の Require Verified Commits が入っていて署名の無い commit の配備が打ち切られる時(今の値は未確認)。出たら推しと共に上げる
- **観点表との食い違い**: 共通の C6(振る舞いの変えに試験を求める)・R2(personal data を否)と、自動の試験の無いポートフォリオがぶつかる。扱いは未決(「未決事項」)
- **`resume.md`**: 公開の repo で追われている(見たのは file の名だけで、中身は読んでおらぬ)。6 つの 4 に当たりうるので扱いは殿の決めを待つ。決まるまで陣の契約の `scope.deny` に入れる(推し)

- **段階 9 を閉じた(2026-12-09、cmd_419。殿の決め factory132)**: 閉じた根拠は次の 3 つの読み。
  - **殿の端末の 1 度の座り**(20:30〜20:38 頃。殿の決め factory129): 登録簿の写しの差 1 行(portforio-v2 の `schedule_expected: true`)を据え付け(y 1 回)、`setup-key-boundary.sh --check` と `setup-reviewer.sh --check` の 2 本が PASS(sudo -k 済み)。App の身元での main への直の push は GH013(Changes must be made through a pull request)で拒まれ、殿の鍵での迂回の push は通って main が 2c7e9f1 から a3fb242(空の commit)に進み、本番の配備が 1 回出た。この迂回の push は殿が自分の手で打った物で、画面の Claude の操作記録には書かぬ。陣は GET で a3fb242 の check-runs 8 本が全て success、Production の配備が a3fb242 の後に増えておらぬこと、schedule の走りが 1 回(security・2c7e9f1・success)あることを自ら照らした(軍師 419an が打ち直し、一致)
  - **検査が実に落ちる試し**(契約 #8、持ち主が `approved` を 21:03:24 に付けた。本文の sha256 は 21259b56… で一致): 試しの PR #9〜#12(枝 ctr-8-v5-0・a・b・c)は、変えた file が全て `trial/` の下。素(v5-0)は check-runs 9 本が全て success。a(digest の無い image)と b(修正版のある Critical を含む image。Critical 53 は全て修正版のある物=blocking 53)は `images` と `security` だけが落ち、c(既知の advisory のある lock)は `dependencies` と `security` だけが落ち、他の job は success。`ci` は 4 本とも success。4 本とも `mergeable_state` は blocked で、読んでからマージせず閉じた(閉じた後の姿は closed・merged false・枝 4 本が head のまま残り、issue #8 は open のまま)。軍師 419ar が GET で打ち直し一致
  - **画面の Claude の受け入れ**(C8=よい、21:25): PR・枝・check-runs・Critical 53 の意味を実物で確かめた
  - 雛形の `ADD-PRODUCT.md` の 4-4 は、殿が実に打ち通した紙の形(殿の鍵の URL を名指す・App の dry-run の 1 行)に戻した(a934fe8・daeee19)
  - 雛形の `ADD-PRODUCT.md` に残る公開のログイン名・repo の URL・App の名の 9 行は残した(本名・勤め先・社内の事が分かる字に当たらぬ)。手元の ssh の host の別名だけを置き換えの印にして消した(殿の決め 6 つの 4 に当たらぬ細部。家老の決め・殿は覆せる)
- **受け入れの記録の「後から確かめられぬ証拠」(殿の命、factory132 ①)**: C6 の「読んだ時に blocked」は、足軽が打った読みの貼りに依る。PR を閉じた今は再び読めぬ。また足軽が /clear した時に、枝の push と PR を開いた時の出力の原文を失った。(閉じた後の姿=closed・merged false・枝の残りと、各 head の check-runs・落ちた job の log は、軍師が自ら GET で確かめた。)次からは、製品の PR を閉じる前の読みを `.work/` の file に残してから閉じる(`mandate/improvements/IMP-001.md`)

### 残務(2026-12-03)

| 残り | 誰の手 |
| --- | --- |
| peak-sim の Malware alerts を入れるかの判断(入れるのは守りを締める側) | 殿(GitHub の画面の操作。「殿の判断を仰ぐ 6 つ」の 6) |
| 自動コンパクションの後に、`scripts/session_start_hook.sh` で役割が戻ることの確かめ | 陣(陣で済む) |
| 旧い写し(`*-old-20261202`)の origin を外す。過って旧の履歴を push せぬための、締める側の手 | 本陣の外の路なので、陣が行うなら殿の許しの一言が要る |
| GitHub Support への問い合わせ 2 件(#5088133・#5088733)の返事待ち | 殿(アカウントの事) |
| 本陣のルールセットの雛形(`docs/factory/ruleset-main-protection.json`)に、画面の peak-sim のルールセットに在る `require_extra_approval_for_unattributed_changes`(true)が無い。雛形に写すか確かめる | 陣(陣で済む。写すのは締める側) |
| 段階 6(AI レビュー): 済 2026-12-04(殿の手 3 つ済=試験の契約 #4 に `approved`・観点表の PR #6 はマージ済で試験の PR #7・#8 も出た・main の必須チェックは `ci`・`security`・`ai-review`。詳しくは「段階と受け入れ条件」の節の段階 6) | —(済) |
| 観点表(`docs/review-checklist.md`)の共通の部分(Verdict・Contract・Security・Dependencies)と製品ごとの節(peak-sim なら What peak-sim promises)を分け、製品を足す時の雛形に共通の部分を置くかを、段階 9 の前に決める(殿の差し戻し 2026-12-04 で観点表を OWASP Top 10 の 2025 年版に組み直した時に挙がった)。 | 陣(陣で決める。製品の観点表を変える PR は CODEOWNERS ゆえ殿の承認) |
| 契約 #10 と修正版つき Critical 63 件の版上げは、基盤を整えた後に peak-sim の修正として流す(走査の結果 `queue/reports/cmd387_scan63.md`・材料 `queue/reports/cmd385_*.md`。版上げの契約の下書きは起票せず手元) (2026-12-06 済: 版上げは契約 #15(PR #16)、走査は契約 #10(PR #36)でマージした) | —(済) |
| `scripts/factory/preview-install` は、鍵の境界の写し直し(`setup-key-boundary.sh`)で入る `issue-token` の差を予告に並べぬ(審の道だけを見る。2026-12-07 は手の比べで添えた)。直す作り: 鍵の境界の写し直しの道も比べ、`issue-token` の差と `y` の数を予告に並べる。次に鍵の境界の写し直しを殿へ渡す前に足す(cmd_395・qc_395ao、`mandate/open_caveats.md`、殿の命 factory96)(2026-12-08 済: cmd_414。`issue-token` に審の行で入らぬ差がある時は、差の行と、先に打つ鍵の境界の写し直しの行・その `y` の数を予告に並べ、終わりの 1 行にも数える) | —(済) |

### 戻し方

- push の止めの hook は条件変更の commit を revert すれば元に戻る
- GitHub App を Suspend かアンインストールすれば、エージェントは GitHub を操作できなくなる(秘密鍵は複数ありうるため、鍵の失効だけでは止まらない)
- ルールセットは残してかまわない(殿の手作業の push には影響しない設定にする)
- 製品は main への直接 commit の流れにいつでも戻せる

### 並行運用での注意

- 同じファイルに触る契約は同時に走らせない。家老の RACE-001 の判断を契約の単位にも当てはめる
- private リポジトリの GitHub Actions には無料で使える実行時間の上限がある。最初の製品で使用量を測ってから広げる
- 使用量(LLM のトークン)は、PR ごとのレビューと差し戻しの分だけ増える。差し戻しの上限を使用量の上限としても使う
- 複数の claude.ai チャットから将軍の受信箱に書くため、メッセージの id の末尾と via: でどのチャットが書いたかを区別する(このファクトリー設計のチャットは `factoryNN`)

## 要件: マルチエージェントの使い方

どの役を何体、どう動かすかはこの節で要件として定める。実環境の調査結果と殿の意向を受けて埋める。段階4の前までに決める。

- [x] 同時に回す仕事の数(並列数)の上限: 同時に回す契約は1件ずつ。契約の中の仕事は今までどおり家老が足軽に並行で割る。上限を上げるのは、段階7で契約1件の所要時間と使用量を測ってから、数字を添えて殿が決める(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §1)(2026-12-03 改め: 6 つに当たらなければ、将軍が数字を添えて決めて記し、完了の報告に書く)
- [x] 役ごとのモデルとエフォート: 今の `config/settings.yaml` の `cli.agents` のまま(値の正は同ファイルで、ここに写さない)。レビューする軍師のモデルは、書き手(足軽)より強くする。足軽7は契約の実装に当てず、定型の作業だけにする(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §2)(2026-12-04〜05 改め: PR のレビューは審が行う(案丙)。審のモデルは `cli.agents.gunshi` に揃える)
- [x] 役ごとのセッションの寿命(常駐か、タスクごとに起動して終了か): 全員常駐。軍師は PR ごとに `/clear` してからレビューする。軍師は、起こしの送り直しの守り(`config/settings.yaml` の `delivery_verify`)の対象に足す(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §3)(2026-12-04〜05 改め: PR のレビューは審が PR ごとに新しいプロセスで行い、軍師はレビューせぬ。「レビューの前の確かめ」の節)(2026-12-10 改め・殿の命 factory133 ■2・IMP-002・cmd_433: 家老は auto compact に任せず、cmd の区切りで状態の file(`queue/karo_state.yaml`。動いている cmd・未 push の commit と cmd の対応・軍師の点検の済み/未・後でやると言った約束)を `scripts/karo_state.sh write` で書き、自らを `/clear` し、立ち直りでは `scripts/karo_state.sh check` で実の git log・報告と照らしてから続ける。file は控えで、正は git log と報告。`/clear` は既存の道(`inbox_write.sh` の clear_command の自分宛ての例外と見張り役の保留)だけで打ち、守りは緩めず新しい道も足さぬ。手順は `instructions/karo.md` の Local additions 30)
- [x] 役どうしの受け渡しの手段(inbox・issue・PR のどれを正にするか): 契約の中身・合否・証拠は GitHub(issue・PR)が正。割り当てと起こしは YAML と inbox。task には issue 番号と worktree の絶対パスを書き、契約の中身は写さない(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §4)
- [x] 止まった・失敗したときの検知と知らせ方: pane の止まり(確認画面・待機のまま・未読)は今の見張り役が拾う。契約の止まり(stop_when・差し戻しの上限超え・判断できず)は `escalated` のラベルを付け、将軍が PR のリンクを添えて殿へ上げる(stop_when で止まった契約を原因で分けるのは「決定済み」のとおり)(2026-12-03 改め: 将軍が受けて決め、殿へ上げるのは 6 つに当たる時と割れた時だけ)。CI の失敗と `ai-review` の否は足軽へ戻す。ntfy は急ぎの時だけ(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §5)(2026-12-10 改め・殿の決め factory134・cmd_433: 見張り役の知らせを 3 つ足した。F1=保留の知らせを新しい clear の頼みのたびに数え直す・F2=起動の口上の Enter を控えた時に届けの確かめの対象外の agent でも家老へ 1 通・D1=判じられぬ画面が 15 分変わらぬ時の知らせ(旗 `features.frozen_screen_notify`・既定 observe=log の `[FROZEN-SCREEN]` だけ。2026-12-14 に cmd_435 で on にした(家老の決め・軍師 qc_435b PASS)。誤報は 0 件だが、入口(画面が判じられぬ状態)が 45 時間で 0 回だったための 0 で、正しく判じた件数ではない。本当の止まりを拾えるかは未試験で、隔離の試し(subtask_435d)を別に行う)。同じ止まりに F1 と D1 で家老へ 2 通出さぬ(F1 の知らせが出た保留の間は D1 は on でも inbox を出さず log に suppressed)。キーを送る道は足さず、入力欄の残りを消して送り直す対象を全ての agent に広げる案は今は広げぬ(殿の返事 B)。手順の字は `docs/my_setup.md` の見張り役の節)(同日 改め・殿の決め factory134 の 2・cmd_433: 起動の口上は『自分の task の file を読め』だけの短い字にした。pane の幅は窓の幅に比例し(左の列が半分・右の 2 列が各 4 分の 1)、実測の最小は 49 桁・殿の言うのは 45 桁ゆえ、広げず縮めた。45 桁から入力欄の頭の 2 桁と余白 4 桁を引いた 39 桁で折って 3 行以内(入力欄・下の罫線・状態行 3 行が見張り役の窓 7 行に収まる)を全ての席の字で試験 T-KG-C1e が示す。task の file が無い家老と将軍は、状態の file と自分の inbox を読めと言う)(同日 改め・殿の決め factory134 の 3・cmd_434: 見張り役の待機の判じ(`_wk_classify`)が、会話の履歴の「❯ …」の行を入力欄と取り違える根の欠けを塞いだ。入力欄は二本の横罫線の間と読み(`wk_input_box` と同じ枠の読み)、上の罫線より上の ❯ の行は入力欄の行にしない。枠が読めぬ画面(罫線が一本・丸い枠の CLI)は今までの読み。確認画面・作業中の判じとその順は変えず、変わるのは待機(idle)から判じられぬ(undetermined)への向きだけで、キーを送る側は増えない(試験 tests/unit/test_inbox_watcher_input_frame.bats の G・H)。あわせて、段上げの /clear を打つ直前に画面の写しを `logs/watcher_screens/` へ残す(agent ごとに新しい 10 枚・読みのみ)。見張り役の新しい版は次の起動から効く)(2026-12-11 改め・将軍の決め・cmd_435: 殿の前提=陣は 24 時間続けて点けておけぬ(平日の日中は PC を落とす)ゆえ、D1 の on の前の『1 日分の当たり』は、同じ版(`scripts/inbox_watcher.sh` の b1d5688)・同じ旗(`features.frozen_screen_notify: observe`)で動かした時間の合計(見張り役の起き直しをまたいで足す)が 24 時間に達した後と読む。合計は `logs/watcher_supervisor.log` の [START] と各区間の最後の log の行から数え、版か旗が変わった時だけ 0 に戻す。合計が満ちた最初の区切りで家老が配る。『起き直しのたびに起点を戻す』数え方は取り消し)(2026-12-11 改め・cmd_449: ntfy の受け手(`scripts/ntfy_listener.sh`)はつなぐたびに `since=<最後に ntfy_inbox へ書けた文の id>`(`logs/ntfy_listener.last_id`・追われぬ。無い・壊れておれば `since=12h`)で購読し、陣が落ちておった間・つなぎ直しの間の殿の文を拾う。ntfy_inbox へ書けなかった文があれば流れを断ち、最後に書けた id から `since=` でつなぎ直す(書けぬ形が続けばつなぎ直しを繰り返すだけで文は失わぬ)。ntfy.sh の預かりは既定 12h・in-memory(再起動で消える)ゆえ、それを超える停止では拾えぬ。同じ id は ntfy_inbox に足さぬ。守りを緩める変更ではない)(同日 改め・cmd_449: 製品の毎日の読み手の見張り(`scripts/factory/schedule-guard`・`schedule-daily`)は、陣が夕方や夜中に出陣した時の誤報を閉じた。待ち手の起動から 20 分は no-run-today を見送り(B1)、heartbeat を loop.pid より先に書き、guard は loop.pid より古い heartbeat を『まだ 1 周も回しておらぬ』と読んで鳴らさず(B2)、待ち手の起動から 120 秒は起動より古い guard.pid を見送る(B3)。本物の止まり(run-failed・loop-down・周期の止まり・起動後に死んだ guard)は今までどおり鳴る。守りを緩める変更ではない。運用の字は `docs/factory/schedule-daily.md`)(2026-12-14 改め・cmd_449 の直し 1: 見張り役(`scripts/inbox_watcher.sh`)は、起き直した時(process の最初の周期で、前の process が最後に動いた刻——将軍は `logs/shogun_inbox_audit` の最後の行・将軍以外は状態 file の last_seen——から 300 秒を超えて空いておる時)に、無音の知らせ(A1)・将軍の受信箱の 30 分(A2)・lord_reports の 30 分(A3)・保留の /clear・/model の 15 分(A4)の数え始めを起き直しの刻へ寄せ、止まっておった時間を無音・未読・保留に数えぬ。A4 は保留を消さず since だけを寄せる(待機になれば今までどおり送り直す)。見張り役が動いておる間の 3 時間の無音・30 分の未読・15 分の保留は今までどおり鳴る。起き直しの刻は `logs/watcher_busy/<agent>.resume.state` に残し、300 秒以内の 2 度目の起動でも引き継ぐ。process の中の長い途切れ(スリープ)は扱わぬ。守りを緩める変更ではなく、消えるのは止まりの時間の分だけ。試験は `tests/unit/test_inbox_watcher_resume.bats`)
- [x] 殿への報告の窓口: 将軍に一本化する(2026-12-01)

## 役の存廃の判定基準

役の存廃は、実環境の調査結果を下の基準に当てて決める。

| 判定 | 条件 |
| --- | --- |
| 廃止 | 仕事の大半が手続きでスクリプトに置き換えられる。または、その役の判断の誤りによる事故の記録が実ログにある |
| 残す | 判断を伴う仕事が一定以上あり、役の判断の誤りによる実害もない |
| どちらでもよい | 手続きが中心だが実害の記録はない。残す |

残す役でも、その役がやっている手続きの部分はスクリプトに移す。

### 調査結果による判定(2026-12-01)

基準を一つ直した。事故の記録はすべての役にあるが、多くは報告や通知の飛ばし、確認画面での停止、見張り役の判定の誤りなど、起こしと完了の経路が原因だった。基準でいう事故は「その役の判断の誤りによるもの」に限る。

| 役 | 判断を伴う仕事 | 役の判断の誤りによる事故 | 判定 |
| --- | --- | --- | --- |
| 家老 | 計画、仕事の分け方、席の選択、やり直しの判断、殿に上げるかの判断、規則の衝突の解決。直近10件の cmd で19件の判断例 | cmd_200(削除範囲の読み違い)、cmd_182(記帳の指示の誤り) | 残す。報告の読み取り・依存の解除・閉じる・通知などの手続きはスクリプトへ移す |
| 足軽 | 実装、目的との照合、範囲外や破壊的操作で止める判断 | cmd_186(実装していない是正を完了と報告) | 残す。完了の根拠を自己申告から CI と PR に移す |
| 軍師 | QC | cmd_123(届いていない直しに PASS) | 残す。書き手から独立した AI レビュー役にする(2026-12-04〜05 改め: PR のレビューは審が行う(案丙)。軍師は陣の成果の QC) |

家老の手続き部分のうち、配る(`dispatch.sh`)・閉じる(`done.sh`)・殿への報告(`lord_reports.sh`)は既にスクリプトになっている。

## 未決事項

- [ ] 観点表の共通の C6・R2 と、自動の試験の無いポートフォリオ(portforio-v2)の食い違い(2026-12-08、cmd_417)。推しは、共通の節を変えず契約の形で避ける(振る舞いを変える契約は試験を添える。経歴や連絡先の字の直しは陣の契約にせぬ)。共通の節を製品ごとに外すのは守りを緩める側(6 つの 3)。作りの前に殿の決めを仰ぐ
- [x] 抜き取りの目的のうち「殿がコードを把握できている状態(理解負債をためない)の維持」の扱い(読み手を画面の Claude に替えた後。2026-12-07 の決め factory89 ②): 目的から外した。抜き取りの目的は、人(画面の Claude)の目で審と照らしの見落としを測ること(「抜き取り」の節)(2026-12-08、画面の Claude の判じ。後から殿が覆せる。殿の命 factory97 の三)
- [x] 書き手が自ら「可」を書ける穴(殿の決め C1、2026-12-03): `ai-review` は commit status で出し手を問わず、App の token は陣のどの役も出せる。段階 6〜7 は字の止めと GitHub の記録での見張りで進め、段階 8 の前に必ず決める。候補: C2=レビューを GitHub Actions で走らせ、必須チェックの出し手を GitHub Actions に縛る(API の鍵と費用=「殿の判断を仰ぐ 6 つ」の 2。commit status でも縛れるかは未確認)/C3=軍師だけが使う別の App などを足し、軍師を別の Linux ユーザーで動かす(6 つの 2・3)/C4=外のレビューのアプリ(例: CodeRabbit)の結果を必須チェックにする(外のサービスのアカウント=6 つの 2。無料の枠の条件と、必須チェックにできる形かは未確認。段階 7 で軍師と並べて試すかを次回殿が決める)(2026-12-04 改め: 「`ai-review` は commit status で出し手を問わず」は古い。peak-sim のルールセットは `ai-review` の出し手を App に固定している(subtask_384a の読み)。穴が残るのは、その App の token を陣のどの役も出せる所。C2 は費用ゆえ外した(殿の決め(二))。推しは C3(軍師も同意)で、殿の判断の 6 つの 2・3・6 に当たる。C4 は関門に足りぬ(CodeRabbit は star 10 未満の公開リポジトリでは起こしが手動で App から起こせるとの公式の記述が見つからず、Sourcery は上限で飛ばした時に必須チェックを止めぬ)。殿の判断待ち(lord_reports `lr_20261204_115153_5108`)。詳細は下書き `queue/reports/cmd387_c_options.md`)(2026-12-04 改め: 「殿の判断待ち」は済。殿の決め 12:59 で C3 を採った(「決定済み」の項)。次の手は、陣が試しの段取りを作って殿へ上げる→殿の試し(新しい App を `ai-review` の出し手に縛れるか)→結果を受け、通れば軍師を別の Linux ユーザーで動かす作りの設計と殿の手の一覧、通らねば止めて設計の見直し。穴は作りが入るまで残る)(2026-12-04 改め: 試しは通り、作りは案丙を採った(S-85)。穴は L5(出し手の差し替え)が済むまで残る)(2026-12-05 改め: 済。L5(出し手を審の App 6052903 に替える)は 00:48、L6(書き手の App の Commit statuses を No access)は 17:08。書き手の token の `ai-review` の POST は 403 で書けぬことを確かめた(journal の 2026-12-05 の行)。2026-12-07 に書き手の App へ Workflows の権限を足したが、Commit statuses は足しておらず、必須の `ai-review` の出し手の固定も変えておらぬ)
- [x] 製品ごとの security 検査の道具の選定(言語の確認を含む): peak-sim(PHP)の分は将軍の決め(2026-12-03。後から殿が覆せる)で決まり、「決定済み」へ移した。ほかの製品の分は、載せる時に同じく将軍が決めて記す
- [x] 要件: マルチエージェントの使い方の5項目: 殿の裁定(2026-12-02)で決まり、「決定済み」と「要件: マルチエージェントの使い方」へ移した
- [x] peak-sim の古いブランチ8本と未 push の commit 57 本の扱い: 履歴の書き換え(本名の除去)と合わせて整理し、GitHub の refs/heads は main のみになった(2026-12-02 force push。古い commit の除去は GitHub Support に依頼中)
