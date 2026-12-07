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

- コードのレビューはAIに任せる。殿はコードを読まず、判定基準と証拠を見て受け入れを判断する
- issue作成・ブランチ作成・push・PR作成はエージェントに任せる(製品リポジトリのみ)(2026-12-04 改め: 契約の枝の push は、下の「製品の契約の枝の push を陣に任せる」の項の形で任せた)
- 必要なのはマルチエージェントではなくマルチコンテキスト(並列のループと、独立したレビュー)
- 家老・足軽・軍師はすべて残す(調査結果による判定、2026-12-01)
- 最初に流す製品は peak-sim。第一フェーズの完了後から新しい流れに乗せる(2026-12-01)
- 将軍環境リポジトリはファクトリーの対象外。今の cmd と殿の push の流れのまま(2026-12-01)(2026-12-03 改め: 対象外は変えず、push の流れだけを下の「本陣の push を陣に任せる」の項に改めた)
- 製品リポジトリは公開まで private(2026-12-01)。ただし peak-sim は既に Public なので Public のまま進める。作業ブランチの push も公開になるため、push 前の秘匿値・内部語の検査を必須にする(2026-12-02)。private の製品でルールセットを使うには GitHub Pro 以上が要る(金銭の判断はその製品を載せるときに行う)(改めた(2026-12-04): 扱う製品は当面公開リポジトリのみ。下の「殿の決め、cmd_387、2026-12-04 11:40」の項)
- 足軽の起動方式は現行どおり、将軍のディレクトリを根にする(2026-12-01)
- GitHub を操作する身元は GitHub App(2026-12-01)
- マージは squash merge、マージ後に作業ブランチを自動削除(2026-12-01)
- バージョンは SemVer の tag(2026-12-01)
- 契約は issue フォームで起票し、ラベルで状態を表す(2026-12-01)
- stop_when で止まった契約は原因で分ける。契約の不備は将軍が直して殿が再承認、技術的な詰まりは escalated で殿へ(2026-12-01)(2026-12-03 改め: 再承認は変えない。技術的な詰まりは将軍が推しの道で決め、殿へ上げるのは「殿の判断を仰ぐ 6 つ」の項に当たる時と割れた時だけ)(2026-12-06 改め: peak-sim の中身の契約の再承認は、画面の Claude が直した契約を判じて付け直す。下の「peak-sim の中身は殿へ上げぬ」の項。別の製品は登録の時に殿が決める)
- 殿への報告は将軍が窓口となり PR のリンクを添える。判断と記録は GitHub、急ぎだけ ntfy(2026-12-01)
- 差し戻しの上限は3回、抜き取りはダーク10件に1件(2026-12-01)
- ダークはテストと文書だけの変更から始め、計測で信頼が積めたら広げる(2026-12-01)
- 判定基準の承認は、話し合いは将軍とチャット、承認は殿が GitHub で approved ラベルを付ける。割り振りはラベルを付けたのが殿のアカウントか確かめる(2026-12-01)(2026-12-06 改め: peak-sim の中身の契約は、画面の Claude が判じて殿の Chrome で approved を付ける。下の「peak-sim の中身は殿へ上げぬ」の項。別の製品は登録の時に殿が決める)
- AI レビューの観点表のセキュリティ項目は OWASP Top 10 を土台に製品ごとに選ぶ(2026-12-01)
- Dependabot の PR は当面すべてライト。更新は週一でまとめて1本の PR にする。ダークを広げるときにパッチの自動マージを検討する(2026-12-01)(2026-12-03 改め: 週一のまとめは版の更新だけで、脆弱性の更新は出るたびに個別の PR。「Dependabot」の節。S-65)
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
- 役ごとのモデルとエフォートは今の `config/settings.yaml` の `cli.agents` のままにし、レビューする軍師のモデルは書き手(足軽)より強くする。足軽7は契約の実装に当てず定型の作業だけにする(殿の裁定、cmd_358、2026-12-02)
- 全員常駐。軍師は PR ごとに `/clear` してからレビューし、`delivery_verify` の対象に足す(殿の裁定、cmd_358、2026-12-02)
- 契約の中身・合否・証拠は GitHub(issue・PR)を正にし、割り当てと起こしは YAML と inbox を正にする。task には issue 番号と worktree のパスを書く(殿の裁定、cmd_358、2026-12-02)
- pane の止まりは見張り役が拾う。契約の止まりは `escalated` のラベルを付け、将軍が PR のリンクを添えて殿へ上げる。CI の失敗と `ai-review` の否は足軽へ戻す。ntfy は急ぎの時だけ(殿の裁定、cmd_358、2026-12-02)(2026-12-03 改め: `escalated` の契約は将軍が受けて推しの道で決め、殿へ上げるのは「殿の判断を仰ぐ 6 つ」の項に当たる時と割れた時だけ)
- 本陣の push を陣に任せる(殿の決め、cmd_362、2026-12-03)。これは**守りを緩める変更**で、2026-12-01 の「殿の push の流れのまま」を改める。訳: 殿は中身を見ずに押すだけになっていて、殿の push は関門として働いていなかった
  - 任せるのは本陣(将軍環境リポジトリ multi-agent-shogun)の main への fast-forward の push だけ。身元は GitHub App `shun2580-factory-bot`。他のリポジトリの push・公開の扱いは変えない。force push などの禁(D003)も変えない
  - push するのは軍師の点検が通った区切りだけ。cmd を閉じる時、軍師の QC がすべて PASS の後に、家老が `scripts/self_push.sh` を呼ぶ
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
- peak-sim(Public・PHP)の `security` 検査の道具(将軍の決め、cmd_363、2026-12-03。後から殿が覆せる。journal の S-58): 秘匿値=gitleaks(CLI を直に使う。gitleaks-action は組織での利用に許諾が要るゆえ使わぬ)/コードの脆弱性=Semgrep CE(PHP の規則)/依存=composer audit/ワークフローの定義=actionlint と zizmor/PHPStan は CI(試験)の側/CodeQL は PHP を対象にせぬゆえ採らぬ。軍師が出典を確かめ中(subtask_364c)=確かめの結果は後で家老が足す。出典の確かめ済み(2026-12-03・subtask_364c): CodeQL は PHP を対象にせぬ(https://codeql.github.com/docs/codeql-overview/supported-languages-and-frameworks/)、Semgrep の規則の許諾は自前の CI での使用が典型(https://semgrep.dev/legal/rules-license)(2026-12-06 改め: code の走査が読む範囲と例外の置き方は「決定済み」の項の S-91)
- 製品の契約の枝の push を陣に任せる(殿の決め、2026-12-04 00:18、cmd_377)。これは**守りを緩める変更**(「殿の判断を仰ぐ 6 つ」の 3 を殿が裁いた)で、2026-12-01 の「push はエージェントに任せる(製品リポジトリのみ)」を、通し方まで決めて実行に移す。殿の言: 「ソフトウェアファクトリー化をしたいため、push を任せるのは必然」
  - 任せるのは製品(登録簿 `config/projects.yaml` で `factory: true` のリポジトリ。今は peak-sim)の契約の枝(ctr)の push だけ。旗 `git_push_factory_allow` を on にする
  - 訳: 殿は中身を見ずに打つだけで、殿の push は関門として働いていなかった(本陣の push を任せた項と同じ理)。peak-sim の真の守りは、pre-push の秘匿値・内部語の関門、ルールセット(PR 必須・App は迂回できぬ)、CODEOWNERS の殿の承認であり、push の打ち手によらず効く
  - 通すのは案Q の形だけ(worktree の ctr の枝を、登録簿の HTTPS へ、App の身元で)。main・force・殿の鍵の道は止め続ける
  - `.github/workflows/` を変える枝は、発行の script の `workflows` の頼み(a95a221)が据わって `setup-key-boundary.sh --check` が PASS の後は、同じ案Q の形で押してよい。据わる前は押さぬ。拒まれたら別の道で押さず上げる。この枝の PR は code owner の承認までマージできぬ(2026-12-07 改め: 殿の決め factory89 ①。前の決めは「例外: App に Workflows の権限が無く push できぬ。今後も殿の push」)
  - 押すのは家老が配る足軽。他のリポジトリの push・公開の扱い(F007)は変えない
- peak-sim の修正(契約 #10・修正版つき Critical 63 件の版上げ)は今は止める。基盤を整えてから流す(殿の決め、cmd_387、2026-12-04 11:35)。今の目的は開発基盤(将軍環境)のソフトウェアファクトリー化で、peak-sim は検証の場にすぎぬ。#10 の issue は approved のまま開けておく
- 製品・費用・段階 7 の目安・Workflows の権限(殿の決め、cmd_387、2026-12-04 11:40)
  - (一) 扱う製品は当面「公開リポジトリのみ」。訳: 自己学習を示すためのファクトリーゆえ。2026-12-01 の「製品は公開まで private」を改める。作業の枝も公開になるため、push 前の秘匿値・内部語の関門は必須のまま。非公開の製品は要る時に別に決める(「殿の判断を仰ぐ 6 つ」の 2)。private で Environment の承認者が無料の plan で使えるかは確かめて記すだけで、雛形の前提にせぬ
  - (二) 費用は出さぬ。AI レビューの身元の分離(「未決事項」の C の穴)は、従量の API を使う C2 を除き、無料の道(C4=公開リポジトリで無料の外のレビューのアプリ/C3=軍師を別の Linux ユーザーで動かす)から選ぶ
  - (三) 段階 7 の合格の目安は、契約 1 件あたり殿の手が「approved」と「マージ」の 2 回(起点の指示は数えぬ)。今は approved を claude.ai の Claude が殿の Chrome で代わりに付けている(殿の任せ)。これを殿の手に数えるかの区別も記録に残す(2026-12-06 追記: peak-sim の中身の契約の approved は、殿の決め factory64 により画面の Claude が判じて付ける=殿へ伺う物ではなくなった。段階 7 の数え方への効きは別に決める)
  - (四) 雛形の守りの既定(Actions の既定の権限を読み取りのみ・secret は承認者つき Environment・脆弱性の検査を最初から)が入り、実の動きで効くと確かめたら、App に Workflows の権限を付ける(「殿の判断を仰ぐ 6 つ」の 3 はこの決めで済)。画面の操作は claude.ai の Claude が行う。付けるまでは今のまま(権限は付けず、`.github/workflows/` を変える枝は殿の push)。確かめと手順は「製品の雛形の守りの既定」の節
- AI レビューの身元の分離は C3 を採る(殿の決め、cmd_388、2026-12-04 12:59。「殿の判断を仰ぐ 6 つ」の 2・3・6=App の登録・App の権限とルールセットの出し手・sudo と鍵と画面の操作)。軍師だけが使う別の GitHub App を足し、軍師を別の Linux ユーザーで動かし、`ai-review` の出し手をその App に縛る。費用は 0。順は、新しい App を `ai-review` の出し手に縛れるかを先に殿の画面で試し(App の作成・導入は claude.ai の Claude が行う)、通れば別のユーザーで動かす作りを設計し、通らねば止めて設計を見直す。段階 7 の数え方(S-83)は将軍の決めのとおりでよく、今の 0/3 を出発点の値として残す
- C3 の試しの間だけの例外(殿の決め、cmd_388、2026-12-04 13:24。**守りを緩める変更**=「殿の判断を仰ぐ 6 つ」の 3): 試しの鍵を陣の追わぬ所(`.work/cmd388/trial-key/`、0600、git に入れぬ)に置き、新しい App と今の App の status の試し書き(今の App は試しの PR と context `ai-review` だけ)を足軽が打つ。殿の手は画面の承認だけ。鍵と token の中身は出さぬ。訳: 前の段取りは殿の端末の sudo が 7 回要り、殿は外出中で、殿の手を減らす目的にも反する
  - 後始末: 試しの後、置き場の鍵の file を消す。本番の段で鍵を作り直して境界の中へ直に置き、試しの鍵は GitHub の画面で消す(claude.ai の Claude が行う)
  - 落ちた鍵の元の扱い(将軍の決め、cmd_388、journal の S-84): 落ちた鍵の元(`/mnt/d` の下)は陣が置き場へ写すだけで消さぬ(WSL の禁。`CLAUDE.md` の「WSL2-Specific Protections」)。元の削除は殿か画面の Claude が Windows の側で行う
- C3 の試しは「通る」で、作りは案丙を採る(cmd_388 の試し=2026-12-04 18:53、将軍の決め、cmd_389、journal の S-85。後から殿が覆せる)
  - 試し: 条件 A(出し手の候補に新しい App が出る)・B(出し手を替えた後、今の App の status で必須が満たされぬ)・C(新しい App の success で必須が満たされる)を満たした。殿の改めで新しい App は Suspend せず本番で使い、GitHub 側の試しの鍵は本番の鍵を境界の中へ置いた後に消す(結果 `queue/reports/cmd388_trial_result.md`)
  - 案丙: PR のレビューだけを、別の Linux ユーザー「審」の 1 度きりの `claude -p` で行う。殿の決め 12:59 の字は「軍師を別の Linux ユーザーで動かす」だが、目的は書き手が `ai-review` の可を出せぬこと。軍師を丸ごと移す案(甲)は陣の hook が軍師の身元で走る穴が残り、丙の方が目的に効く。軍師(QC・戦略)は今のユーザーのまま
  - 要旨: 鍵持ちは別に立てる(`ghapp-review`)/審の道具は MCP の 5 つだけ(組み込みの道具 0)/同じ契約への post は 4 回まで(否 3+可 1。head を動かしても戻らぬ)・1 日 20 回(測った根拠の無い初めの値で、運んで直す)/陣の側の `ai-review` の書きの道は消し、手順の検めは `review-gh` の試験へ移す/審の実況(戦国の口調)を残し、`logs/review/` の流れを殿が見られる形にする/今の App の statuses は切り替えが動いた後に外す(締める向きで「殿の判断を仰ぐ 6 つ」の 3 には当たらぬ)/審の App の token で観点表を読めるかと、`claude -p` が別のユーザーの購読のログインで動くかは、殿の手の後の試しで確かめ、駄目なら止めて上げる/審のモデルと effort は `config/settings.yaml` の `cli.agents.gunshi` に揃える(claude-opus-5-5・high)
  - 詳細(形・穴と残る危うさ・殿の手の一覧・陣の手の段取りと戻し方): 下書き `queue/reports/cmd388_reviewer_user_design.md`
- C3 の本番は案丙を採る(殿の決め、cmd_389、2026-12-04 19:04。将軍の決め S-85 の O1 を殿が承認。「殿の判断を仰ぐ 6 つ」の 3・6=sudoers の NOPASSWD の行の追加と殿の手)
  - sudoers の 2 行を承認する: 陣のユーザー→審の `review-run`、審→鍵持ちの `review-gh`。どちらも引数なし
  - 手順書の順: L1→L2→L3→試しの 1 本(本物の PR で審がレビューし、出し手を替える前の status を読む)→L4・L5→契約の PR で 1 度通す→L6
  - 殿の手番と画面の Claude の手番は `lord_reports` と ntfy で知らせる
- peak-sim の中身は殿へ上げぬ(殿の決め、2026-12-06 12:05、journal の同日の RULE 行、出典 `queue/inbox/shogun.yaml` の msg_20261206_1205_factory64、cmd_397)
  - peak-sim は基盤の検証の場であり、その中身(版上げ・脆弱性の例外・機能の当否)は殿へ上げぬ。「殿の判断を仰ぐ 6 つ」の 3・5 に当たる物でも、peak-sim の中身なら画面の Claude が判じて approved や可を付ける
  - 殿へ上げるのは、基盤(将軍の陣・審・鍵・ルールセットの型・雛形の既定)に関わる事と、6 つの 1・2・4・6 だけ
  - 別の製品を登録した時は、その製品の扱いを改めて殿が決める
- image の走査の例外は、独自の YAML でなく OpenVEX の文書にする(殿の決め、2026-12-06 12:10、出典 `queue/inbox/shogun.yaml` の msg_20261206_1210_factory65、cmd_399)
  - 例外は「無視の一覧」でなく「なぜ当たらぬか」の記録が標準(VEX・CISA も認める)。Grype は OpenVEX を `--vex` でそのまま読む。独自の字のまま製品に入れると、後で移し替えの契約がもう 1 本要る。雛形(`templates/factory-product/`)が正本
  - 落とす定め(修正版つきの Critical)は緩めぬ。status は `not_affected` だけを認め、`affected` や `under_investigation` で黙らせる道は作らぬ
  - 期限は「各 statement の `timestamp` から 90 日を過ぎたら CI が落ちる」で持たせる。期限切れ・欄の欠け・読めぬ文書・定めに無い値はすべて落とす
  - Grype の設定 file を木の他所に置けば落とす守りは残す。実の Grype での確かめは完了の根拠とする(字の上の確かめで済まさぬ)
- 雛形の code の走査(Semgrep)は木の全体を tests/ も含めて読み、既知の指摘の例外は別の file に OpenVEX と同じ規律で置く(2026-12-06 足し: 訳が書けぬ指摘は別の file の「既知の負債」で持つ。次の項)(将軍の決め S-91、2026-12-06、後から殿が覆せる。journal の同日の RULE 行 S-91、出典 `queue/reports/gunshi_report_qc_397l.yaml`・`lr_20261206_124425_7774`、cmd_397・cmd_399)
  - 穴は 2 つだった: 毎日の走りは自分との差を取り、読む file が 0 のまま緑になる/既定の無視で tests/ を読まぬ。今は走査 0 件で通る=守りが無いのと同じゆえ、全体を読む向きは締める側で、殿の判断の 6 つの 3 に当たらぬ
  - ① 毎日の走り(と手動の走り)は木の全体を読み、tests/ も含める。PR の走りは今のまま差分だけ
  - ② 例外は `.github/code-scan-exceptions.json`。status は `not_affected` だけ・訳の語は code の指摘に意味を成す 3 つ(`vulnerable_code_not_in_execute_path`・`vulnerable_code_cannot_be_controlled_by_adversary`・`inline_mitigations_already_exist`)・`impact_statement` が要り・`timestamp` から 90 日で落ちる・欠けや期限切れは落とす・CODEOWNERS の `/.github/` の下。1 entry は 1 つの指摘(rule・path・指摘の行の字)を覆い、file 全体・rule 全体は書けぬ
  - ③ 毎日の走りの赤は PR の check でないので、陣が毎朝 Actions の API を GET で読み、赤なら殿へ ntfy する(雛形の字は README の Notes。読み手そのものは別の cmd)
  - 足した条件: (a) 行の中の `nosemgrep` 等の無視の字で例外を素通りする道は落とす(実の Semgrep で確かめた: nosemgrep 5 形・`.semgrepignore`・1 MB 超・読まれぬ拡張子・submodule・構文の error。tests/ を読む旗は `--x-ignore-semgrepignore-files`) (b) tests/ を読み始めて増える数は peak-sim の写しで 14 から 135(+121)、初回の entry は構文の 2 件を足して 137
  - 残る穴: Semgrep の timeout で指摘が消える道は植えられず未確認。構文の error の entry は error の行の字しか縛らぬ。旗は Semgrep の内部の旗ゆえ、image の版を上げる時は e2e(tests/ を読む・植えた素通りが落ちる)をやり直す(雛形の README に書いた)
- 雛形の code の走査に「既知の負債」の種を足す(殿の命 factory67、2026-12-06 13:55、cmd_399・subtask_399f。後から殿が覆せる。守りを締める側で、殿の判断の 6 つに当たらぬ)。1 件ずつ実の訳が書けぬ指摘を、同じ文の訳で量産して例外に入れるのは偽りの例外になる。訳が書けぬ物は、例外(`.github/code-scan-exceptions.json`)と別の file `.github/code-scan-debt.json` で持つ。例外と負債は混ぜず、同じ指摘(rule・path・字)が両方にあれば落とす
  - 束は `version`・`limit`・`timestamp`・`debts`。各件は `rule`・`path`・`code`(指摘の行の字。例外と同じ型)だけで、訳の欄は持たぬ。同じ rule の新しい場所・同じ字の 2 つ目は負債に数えず落とす
  - 件数の歯止め: `limit` は常に負債の実の数と同じ(超えれば落ち・下回っても落ちる=払った分は戻せぬ)。毎日の走りでは、何にも当たらぬ負債も落とす(消して `limit` を下げる)
  - 期限: 束に 90 日(`timestamp` から。例外と同じ規律)。残り 14 日(約 75 日目)から警告で、そこが束を読み直す時。空の束は切れぬ。PR と push では base の commit の負債と比べ、`limit` が上がる・新しい負債が入る(入れ替えを含む)・`limit` を下げずに `timestamp` を新しくする、は落とす=負債は下がる一方で、払った変更だけが時を買う。base に file が無い時は新しい束として比べぬ(初めて入れる時の 1 度だけ。持ち主が読む)
  - 減らす契約: 負債を初めて書く時に 1 本起こし、警告のたびにまた起こして `limit` 0 まで続ける(雛形の ADD-PRODUCT.md に書いた)。足す・`limit` を上げるのは守りを緩める側(6 つの 3)
  - 黙らせた件数と訳の内訳: `scripts/ci/check-code-exceptions.sh` が成功のたびに 1 行出す(`silenced: excepted with a reason N (訳の語ごと); known debt M (limit M, until 日付)`)。初めて走査を入れる変更の説明にこの行を貼る。peak-sim の中身の判じ(137 件のうち訳を書ける物・負債に回す物)は画面の Claude
- 契約の枝 `ctr-*` に force を禁じるルールセットを足す(殿の画面の手、2026-12-06、cmd_401 の案 A・cmd_402・subtask_402a、`lord_reports` の lr_20261206_140902_2089。「殿の判断を仰ぐ 6 つ」の 3・6)
  - 事故: 殿の端末から App の身元で、契約の枝への force が通った。エージェントの rebase の後の force を必ず落とす塞ぎが要る
  - 殿が peak-sim の画面で作った: ルールセット `ctr-no-force`(id 28851296・Active・対象 `refs/heads/ctr-*`・規則は `non_fast_forward` だけ・迂回なし)。削除の禁は入れぬ(マージ後の枝の削除を妨げぬ)。家老が 2026-12-06 14:17 の GET で照らし済み
  - 雛形の既定へ写した: `templates/factory-product/ruleset-ctr.json` と ADD-PRODUCT.md の 2-5。新しい製品も `ruleset-main.json` と並べて作る
  - 殿が契約の枝を force したい時の手順: 画面の Rulesets で `ctr-no-force` を一時に Disabled にする → force する → すぐ Active に戻す → 戻したかを `GET {r}/rulesets` で照らす(Active と `include` が `refs/heads/ctr-*`)。Disabled の間は App の身元の force も通るゆえ、短く済ませる

### 対象範囲

- 対象: 製品リポジトリ(peak-sim から始める)
- 対象外: go-harvester(殿が自分で書く学習用)
- 対象外: 将軍環境リポジトリ。公開リポジトリでありハーネスそのものなので、製品で信頼を積んでから検討する(2026-12-03 改め: 製品の流れの対象外のまま、main への push だけを陣に任せる。「決定済み」の項)

## 全体像

判断を伴う仕事だけをLLMに持たせ、手続きはスクリプトとGitHubの設定に任せる。

| 役 | 担当 | 実体 |
| --- | --- | --- |
| 殿 | 判定基準の承認、「殿の判断を仰ぐ 6 つ」に当たる判断と受け入れ、抜き取り | 人 |
| 将軍 | 入口。要望をグリルし契約(issue)にする。殿への窓口。6 つに当たらぬ判断と受け入れを決めて記す | LLM |
| 家老 | 契約をタスクに分解し、空いた足軽に割り振る | LLM(残す)。手続きはスクリプトへ |
| 足軽 | 判定基準を満たすまでループで実装し、PRを出す | LLM |
| 軍師 | PRの独立レビュー(可/否/判断できず)、指摘をハーネスへ組み込む | LLM(書き手と別のコンテキスト) |
| CI・ルールセット | 機械の検査、マージの可否、ダーク変更の自動マージ | GitHub |

マルチコンテキストが必要な理由は3つに限る。仕事を並列に回すため、書き手と独立したレビューのため、長いループの途中経過を入口役に溜めないため。

## 処理の流れ

```
殿の要望
  → 将軍: グリルして契約(issue)にする
  → 殿: 判定基準を承認(approved ラベル。peak-sim の中身の契約は画面の Claude が判じて付ける)
  → 家老: 分解・割り振り
  → 足軽: ループで実装し PR
  → CI: 機械の検査 ──失敗→ 足軽へ戻す
  → 軍師: AI レビュー ──否(上限3回まで)→ 足軽へ戻す
                    └─判断できず・上限超え→ ライト扱いで将軍へ
  → 分類
      ├─ ダーク: 自動でマージ → 殿が10件に1件を抜き取りで読む
      └─ ライト: 受け入れ判断(6 つに当たる物は殿、他は将軍)
  → 殿の差し戻し・後から見つかった不具合 → 軍師が指摘をハーネスへ
```

殿が関わるのは、判定基準の承認、「殿の判断を仰ぐ 6 つ」に当たる判断と受け入れ、抜き取りだけ。CIの失敗とAIレビューの否は足軽に戻り、上限を超えたものと判断できないものは将軍が受け、6 つに当たる時と軍師の点検でも割れた時だけ殿に上がる(2026-12-03 改め)(2026-12-06 改め: peak-sim の中身は、判定基準の承認も 3・5 に当たる判断と受け入れも、画面の Claude が判じて殿へ上げぬ。「peak-sim の中身は殿へ上げぬ」の項。別の製品は登録の時に殿が決める)。

## 契約(issue)の書式

1本の仕事は1つの契約で表し、そのままGitHubのissue本文にする。判定基準は「合否を機械的に判定できる条件」まで書き、書けないものは契約にしない。

```yaml
id: ctr_001            # issue 番号と対応させる
product: peak-sim      # 登録簿(config/projects.yaml)のキー
intent: 何を・なぜ作るか(2〜3行)
criteria:
  - id: C1
    rule: 同じルートを2回解析したら結果が一致する
    verify: test       # test / command / manual
scope:
  allow: [src/analyzer/**, tests/**]
  deny:  [.github/**]
stop_when:
  - scope 外の変更が必要になった
  - 同じ基準で3回連続失敗した
evidence: [テスト結果, 実行ログ]
class_hint: dark       # dark / light。最終判定は分類の規則で決める
```

| 項目 | 役割 | 書く人 |
| --- | --- | --- |
| intent | 作る理由。レビューで「意図に合っているか」の基準になる | 将軍(殿が承認) |
| criteria | 合否条件と検証方法。足軽のループの終了条件になる | 将軍(殿が承認) |
| scope | 触ってよいパスと触ってはいけないパス | 将軍 |
| stop_when | ループを止めて将軍に戻す条件 | 将軍 |
| evidence | 完了時に添える証拠の種類 | 将軍 |
| class_hint | ダーク/ライトの見込み | 将軍 |

`verify: manual` の基準が1つでもある契約は、自動的にライト扱いにする(案)。

stop_when で止まった契約は、将軍が原因を分ける。契約の不備(範囲や基準が足りない)なら契約を直し、approved を外して殿の再承認を待つ(peak-sim の中身の契約なら、画面の Claude が直した契約を判じて付け直す。2026-12-06 改め)。技術的な詰まりなら escalated を付け、将軍が推しの道で決める(殿に上げるのは 6 つに当たる時と割れた時だけ。2026-12-03 改め)。

契約を起票する前に、作る者が実に満たせるかの当たりを付ける(三照らし)。試しの作り(使い捨ての写しの上)の差分から、件ごとの表(今の行・作った後の行・払いの物差し・当てる判定基準)を書き、静的な verify の command を base と試しの作りの両方で先に打ち、本文の参照と項どうしの食い違いを照らす。軍師の QC がその表と出力を見た後に起票し、approved の付け直しを減らす。作りで「字は満たすが証しが足りぬ」型が出た時は、PR の本文で証しを足し、契約は改めぬ(approved を外さぬ)。字そのものの穴は、今までどおり契約を直し approved を付け直す。(出典 cmd_397・殿の命 factory83)

### ラベル

- 殿だけが付ける: `approved`(割り振りのスクリプトが、付けたのが殿のアカウントかを GitHub の記録で確かめる。殿以外なら止める。この止めは変えぬ。peak-sim の中身の契約は、画面の Claude が判じて殿の Chrome で付ける=殿のアカウントの操作として通る。2026-12-06 の決め)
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
- 製品の守りごと: `context/<project>.md` をそのまま使う
- 作業場所: 契約ごとに worktree を切る(`/home/nishikawa/worktrees/<repo>/ctr-<issue番号>`)。main への直接 commit をやめ、ブランチから PR を出す流れに変える
- 足軽への渡し方: task 本文に worktree の絶対パスを書く。スクリプトは絶対パスで呼ぶ(相対パスで通知が飛ばなかった cmd_252 の教訓)
- 登録簿にない製品の契約は、割り振りの段階でエラーにして止める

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
| Commit statuses | 付与しない | AIレビューの結果のステータスは審の App が返す(C3 の案丙)。この App からは L6 で外す(`docs/factory/setup-reviewer.md` の「8. L6」) |
| Workflows | Read and write(殿の決め 2026-12-07 factory89 ①・付与 15:51 JST・発行の script が頼むのは据え付けの後) | `.github/workflows/` を変える製品の契約の枝を案Q の形で押す。その PR は code owner の承認までマージできぬ(経緯: 前は「付与しない」=CIの定義をエージェントが書き換えられないようにする。段階 6 でも付けぬ=殿の決め B1、2026-12-03) |
| Administration | 付与しない | ルールセットを外せないようにする |

製品の PR を開く・本文を直すのは `scripts/factory/pr-write`(open・edit-body)を通し、送る前に題と本文へ内部語の関門(`scripts/githooks/common/leak_gate.py`)を当てる。`gh-factory` の api を直に使って書かない。閉じるのは `pr-write <id> close <PR番号> <訳の file>`(訳は本文の末尾に足して関門を通す。コメントにせぬ)。陣は PR のコメントと `ai-review` の status を書かない。どちらも書くのは審の App だけとする(L5 から。家老が `scripts/factory/request-review` で起こす審が書く。`docs/factory/reviewer-interface.md`)。`pr-write comment` は今の手順では使わず、要る時は将軍の決めを経る(2026-12-04)。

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
- 殿の push の鍵(`~/.ssh/id_ed25519_lord`)は対象外。対話で使う鍵なのでパスフレーズが守りになる

### mainの保護(ルールセット)

製品リポジトリの形。本陣(2026-12-03 から App で push する)は force push と削除の禁止だけで、PR は必須にしない(`docs/factory/ruleset-self-push.json`)。

- PRを経由しないとmainに入れない。force pushと削除は禁止
- 必須チェック: CI、`security`、`ai-review`。どれかが通らないとマージ不可(一度動いてからでないと選べないため、段階5で足す)(2026-12-03 改め: `ci` と `security` は段階5で足した。`ai-review` は段階6で一度動いた後(7 日以内に成功して)から足す。画面の操作は claude.ai の Claude が行い、押す前に殿が確かめる。将軍の決め S-71。後から殿が覆せる)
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

- `pretooluse_git_push_block.sh`(enforce)は、`PUSH_APPROVED=1` の無い `git push` を、Bash の呼びの字に `git push` が見える形で止めている。スクリプトの中での push や変数で分けた形は通る(字面の照合で、止めるのは「うっかり」。`scripts/pretooluse_git_push_block.sh:17-18`)。本当の境界は GitHub 側のルールセットとする。cmd_334 の案Qで、worktree の ctr ブランチを登録簿の HTTPS へ push する1形だけ通し、本陣・main・force は止め続ける(実装はブランチ `factory/push-allow-q`、cmd_338。取り込みは殿が差分を見てから)(2026-12-03 改め: 本陣の main への fast-forward の push を、App の credential helper を通す HTTPS の1形だけ通す。force・他の remote・殿の鍵の道は止め続ける)(2026-12-04 改め: 案Q は本陣の main に入っている。旗 `git_push_factory_allow` を on にして、製品の契約の枝の push を陣に任せる。main・force・殿の鍵の道は止め続け、`.github/workflows/` を変える枝は殿の push。「決定済み」の項)
- 今の push の止めは、スクリプトが見つからない時だけ止まり(fail-closed)、スクリプトの内側の失敗や設定の欠落は通す(fail-open/off)作り(cmd_329 F4 X2)。案Q では、内側が壊れても git push に見える呼びだけは止める(2026-12-02 決定)
- 製品の push 先は今は殿の鍵(`github-lord`)。GitHub App 用の push 先(HTTPS)を別に用意し、殿の鍵はエージェントの手の外に置いたままにする(2026-12-04 改め: 陣が契約の枝を押すのはこの HTTPS の push 先へだけ。殿の鍵の道は使わない)
- 全員が `--dangerously-skip-permissions` で動いているため、同じ利用者のファイルはエージェントから読める。殿の push の鍵 `~/.ssh/id_ed25519_lord` も読める位置にある(cmd_329 F4 R16)。cmd_330 で `~/.ssh` と `~/.config/gh` を deny に足したが、字面の照合なので本当の守りは今もパスフレーズ。Read の deny は Read の道具にしか効かず、Bash の cat などは止めきれない(「うっかり」を止める層)
- GitHub App の秘密鍵は、トークン発行の helper が対話なしで使うためパスフレーズで守れない。「鍵の境界」節の方式で守り、WSL の interop を切って root への抜け道を塞ぐ。最後の防御は「ルールセットを App が迂回できない」こと

## AIレビューと受け入れ

コードのレビューは軍師が行い、殿はコードを読まない。「否が上限を超えたもの」「判断できず」「ライト変更」は受け入れ判断に回し、殿に上げるのは「殿の判断を仰ぐ 6 つ」に当たる物と割れた物だけで、他は将軍が決める(2026-12-03 改め)。

### AIレビュー(軍師)

- 書き手(足軽)の作業経緯を持ち込まない独立したコンテキストで行う。書き手と別のモデルにする(現状: 軍師 Opus、足軽 Sonnet/Haiku)
- 観点表に沿って、PRごとに 可 / 否 / 判断できず を出す。結果はPRコメントと `ai-review` ステータスで返す
- 走らせる所は手元の軍師。軍師が PR を読み、App の token で `ai-review` の commit status と PR のコメントを書く。API の鍵も新しい費用も足さぬ(2026-12-03 改め・殿の決め A1)
- status の名は `ai-review` だけにし、同じ名の check と重ねぬ(2026-12-03 改め・S-72、将軍の決め。後から殿が覆せる)
- 「判断できず」の status は failure にする(pending にせぬ)。理由は status の description に書く(2026-12-03 改め・S-74、将軍の決め。後から殿が覆せる)
- 軍師がレビューするのは、作成者が GitHub App か Dependabot の PR だけ。外の人の PR(fork を含む)は読ませず、ライトとして受け入れの判断へ回す。理由: 手元の軍師は bypass で動き、他人の字で乗っ取られうる(2026-12-03 改め・S-75、将軍の決め。後から殿が覆せる)
- レビューが動かぬ時の素通り(自動で success)は作らぬ。止まれば直るまで待つか、急ぎの時だけ殿が迂回してマージし、`mandate/decisions_journal.md` に記して後でレビューする(2026-12-03 改め・殿の決め E1)
- 否は足軽へ差し戻す。差し戻しが上限(3回)を超えたら将軍が受ける(殿へは 6 つに当たる時と割れた時だけ。2026-12-03 改め)
- 機械で判定できる観点(書式、型、テスト)は観点表に入れず、CIで落とす
- 観点表のセキュリティ項目は OWASP Top 10 を土台に、製品ごとに選ぶ
- 観点表に入れる 1 行: 「依存の定義が変わる PR では、CI の前後の出力の比べの要約(差の有無・どのルートと欄)を読み、差が上げた版の変更履歴で説明の付く意図した差かを判じる。差の有無そのものは CI が落とす(機械で判じられる所は CI)」(2026-12-03 改め、将軍の決め S-64。後から殿が覆せる。CI の比べの job は peak-sim の ctr-1 の枝の ci.yml に足す=足軽2・足軽3 が作る)
- 観点表の置き場は peak-sim の中の `docs/review-checklist.md`。段階6で、OWASP Top 10 を土台に上の 1 行を入れて作る。このパスは CODEOWNERS に入れて殿の承認を要する(観点を減らすのは守りを緩めること=「殿の判断を仰ぐ 6 つ」の 3)(2026-12-03 改め・S-73、将軍の決め。後から殿が覆せる)
- 依存の前後の出力の比べで意図した差を通す道: 期待の差の file(peak-sim では `scripts/ci/expected-diff/` の下・照らしは `scripts/ci/expected-diff.sh`)(その PR の実の差の sha256 と差の要約)を PR に含め、そのパスを CODEOWNERS に入れて殿の承認を要する。比べの job は実の差の sha256 が file の値と一致する時だけ通し、一致せねば落とす(古い file の使い回しで別の差を通さぬ)。label の道は採らぬ(App が自ら付けられ、殿の目を経ぬため)(2026-12-03 改め・S-66、将軍の決め。後から殿が覆せる)
- 本体の側の比べも、試験用アプリの側と同じく、head のコードに base の composer の 2 file だけを戻した木と比べ、依存とコードを混ぜた PR でも依存の効きだけを見る。作法として、依存の上げは別の PR にする(混ぜると AI レビューと殿の目が依存の差とコードの差を取り違えうる)(2026-12-03 改め・S-67、将軍の決め。後から殿が覆せる)

### レビューの前の確かめ(軍師の `/clear` が届いたこと)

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
| ライト | CODEOWNERS のパスに触れる、`verify: manual` の基準がある、ai-review が判断できず、Dependabot の PR | 受け入れ判断(「殿の受け入れ判断」の節) |

### ダークを広げる条件(案)

仕組み(CI・ルールセット・自動マージ・ラベル)は最初から全部自動で回せる形で作り、狭いのは「どの変更をダークにするか」の設定だけにする。広げるときは設定を変えるだけで、作り直しはしない。

広げる判断は気分ではなく、先に決めた数字と期日で行う。

| 段階 | ダークの範囲 | 次へ進む条件 |
| --- | --- | --- |
| 1 | テストと文書だけの変更 | ライトの PR が20件たまり、AI レビューが可としたものを殿が差し戻したのが2件以下 |
| 2 | 判定基準がすべて test で検証された、契約範囲内のコード変更 | さらに20件で、抜き取りとマージ後の不具合がそれぞれ1件以下 |
| 3 | Dependabot のパッチ更新も自動マージ | ― |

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

- ダークで通ったPRを10件に1件、殿が読む
- 目的はAIレビューの質の監視と、殿がコードを把握できている状態(理解負債をためない)の維持

### Dependabot

- 版の更新(version updates)は週一でまとめて 1 本の PR にする(dependabot.yml の schedule と groups)。脆弱性の更新(security updates)は出るたびに個別の PR。どちらも当面ライト(殿か将軍が受け入れを決める)(2026-12-03 改め、将軍の決め S-65。後から殿が覆せる。security updates は groups の週一のまとめに入らない: [Dependabot options reference](https://docs.github.com/en/code-security/reference/supply-chain-security/dependabot-options-reference) の applies-to の既定は version updates)
- 依存関係の定義ファイルは CODEOWNERS に残す
- パッチの自動マージは、ダークを段階3まで広げるときに検討する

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
| 抜き取りでの不合格 | 抜き取りで殿が問題を見つけた件数 | 抜き取り記録 |
| AI 可→殿差し戻し | AI が可としたライト PR を殿が差し戻した件数(ダークを広げる判断の要) | PR の承認記録 |

現行の陣で PR を経由していない作業は、導入前の値を cmd の記録から取れる範囲で取る。取れない指標は「導入前の値なし」と明記する。

#### 段階 7 で測る物(2026-12-04、cmd_387)

| 指標 | 定義 | 取る元 | 取れぬ所・偏り |
| --- | --- | --- | --- |
| 1 殿の手の数と時間 | 数: 登録簿の `approver` のアカウントの操作(`approved` ラベル・PR の review・マージ・push。PR のマージによる push は二重に数えぬ)。時間: 求めから殿が動くまで(起点の推し: `approved` は直前に殿へ語った lord_reports、Approve は `ai-review` の success、無ければ枝の最後の push) | GitHub(App の GET: issue の events・PR・review・activity)、`queue/lord_reports.yaml`、本陣の reflog、受信箱の `from: lord` | 殿本人と代理(殿の Chrome の Claude)の操作は GitHub の上で見分けられぬ。sudo・鍵・画面の設定など GitHub の外の手は記録から取れず手で拾う。decision への返事の欄は無い |
| 2 AI レビューの当たり外れ | `ai-review` の status が結ばれた PR を母数に、可のうちマージ・未マージで閉じ・open・可の後の CHANGES_REQUESTED、否のうち後で可に変わった数・可なしでマージされた数 | commit の statuses(全件)、PR の状態と閉じた身元、`mandate/decisions_journal.md` | status は commit に付くため PR への結びが要る(試しは App のコメントの刻で結んだ)。差し戻しと試しの閉じは機械で分けられぬ。可の後の不具合の記録の欄は無い |
| 3 契約 1 件の所要時間 | `contract` の issue ごとに、issue 作成→マージを主の数とし、内訳に殿の番の区間の和を出す | GitHub のみ | issue と PR の結びは今は枝の名(`ctr-N-`)。PR の本文の `Closes #N` を正にする案。夜間の待ちを含む壁時計の時間 |
| 4 陣の使用量 | Claude Code の応答 1 件ごとの `usage` の 4 欄(input・cache 書き・cache 読み・output)を、足し合わせず役ごと・cmd ごとに出す。本文は取り出さぬ | 手元の会話の記録、監査の記録(役の突き合わせ)、受信箱の刻(cmd の窓) | 役と cmd の帰属は推定。契約ごとは取れず。会話の記録は既定 30 日で消えるため、cmd を閉じる時に和を残す仕組みが要る(未作成) |

- 呼びの試しは 2026-12-04 の記録で 1 回(台本は追われぬ `.work/cmd387/metrics/`)。値・実の出力・取れぬ物を取る仕組みの案は下書き `queue/reports/cmd387_stage7_metrics.md`
- 段階 7 の合格の目安(殿の決め(三)): **契約 1 件あたり殿の手は「approved」と「マージ」の 2 回**(起点の指示は数えぬ)
- 数え方(将軍の決め 2026-12-04 11:53、S-81。後から殿が覆せる)。決めの字: 「足軽1の推しを採る=5分以内の PR の Approve とマージは1回・代理(画面の Claude)の approved も1回・他に殿の側が動いた物(push・差し戻し・問いへの決め)はすべて数える。代理の差し戻しも数える(殿の任せで殿の側が動いた事ゆえ)。殿本人と代理を見分けるため、殿の名の文(inbox の from: lord)に打ち手の欄を足す形を設計せよ(via: の字を機械で読める欄に)。合否は厳しい側の数え(GitHub の上の操作だけの数は参考に併記)。」

| 数える事 | 決めた数え方(合否はこれ) |
| --- | --- |
| Approve とマージ | 同じ PR で 5 分以内に続けば 1 回 |
| 代理(画面の Claude)の approved | 「approved」の 1 回に数える |
| ほかに殿の側が動いた物(push・差し戻し・問いへの決め) | すべて数える。代理の差し戻しも数える |
| GitHub の上の操作だけの数 | 合否には使わず、参考に併記する |

- 起点の命の読み(将軍の決め 2026-12-04 12:02、S-83。S-81 の読みを改める。後から殿が覆せる): **問いへの答えを兼ねる起点の命も殿の手に数える**(合格に甘くせぬ側。数えぬと「問いを先に投げ、命で答えさせる」形で目安を素通りしうる)。起点の指示として数えぬのは、問いへの答えを兼ねぬ、その契約を起票させた命だけ。1 文が 2 つの契約に答える物は、各契約に 1 回ずつ数える
- 次の 1 つは上の決めの字に名指しが無く、下書きの推しのまま: どの契約にも属さぬ基盤の手(sudo・App の導入先・ルールセット)は契約 1 件の数に入れぬ(別の読みは、当たった時の契約に数える)
- 試しの値(手拾い。S-83 の読みで数え直した値。基盤の手は上の推しで置いた): 合否の数えでは、マージまで行った契約 #1・#5・#9 のうち目安に合う物は 0(0/3)。手の数は #1 が 5・#5 が 4・#9 が 4。マージが無く判じぬ #4 は 2、#10 は 4(途中)。#1 には数えるか字で言い切れぬ命が別に 2 つあり、入れていない(入れても合否は変わらぬ)。参考の GitHub の上の操作だけの数(Approve とマージは 1 回)では #5・#9 が合う
- 段階 7 の出発点の値(殿の決め、cmd_388、2026-12-04 12:59): マージまで行った 3 件(#1・#5・#9)の目安は 0/3(S-83 の数え・2026-12-04 時点。数え直した表は下書き `queue/reports/cmd387_stage7_metrics.md` の §2 指標 1「段階 7 の合格の目安」)
- 上の表の「殿の介入件数」は殿に上がった件数で、指標 1(殿がした手の数)とは別。合否の線は指標 1 で見て、介入件数は合わなかった訳を見る副の数にする案(定義を「6 つに当たって lord_reports の `decision` に上げた件」に改める案を含め、未決)
- 殿の名の文の打ち手の欄(設計のみ・**未実装**。入れるのは後の仕事。下書き `queue/reports/cmd387_lord_hands_field.md`)
  - 欄: `via:`(自由な文)は残し、`written_by:`(文を書いた者・1 値)と `hands:`(その文が初めて報せる殿の側の手の並び。無ければ `[]`)を足す。`hands` の 1 件は `by`・`action`・`contract`(必須)、`ref`(approved・approve・merge・close・sendback・push は必須)、`done_at`・`basis`(任意)
  - 値: `written_by` と `by` は `lord`(殿本人)・`claude-chrome`(殿の Chrome で画面を操作した Claude)・`claude-desktop`(claude.ai のチャット・デスクトップ版の Claude)・`unknown`
  - 誰が書くか: claude.ai・画面の側の Claude は受信箱に書く文に自ら書く。殿が将軍の pane へ直に打った物と ntfy の物は、将軍が新しい帳簿 `queue/lord_hands.yaml` に記す。手元の `inbox_write.sh` で `from=lord` を送る道には引数を足す
  - 欄は書き手の自己申告で、記録であって守りではない(承認の証拠にせぬ。裏は取れぬ)。欄が欠けても文は止めずに下ろす
  - GitHub の操作は欄が無くても GitHub から数え、欄と結べぬ操作は `unknown` として数える。GitHub の外の手(チャットの差し戻し・問いへの決め・sudo)は、書き漏らせば数に出ず、欄では見つけられぬ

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
| PreToolUse hook | push の止めなど(既存) | `.claude/settings.json` | その場で止める |
| pre-push(既存) | 秘匿値を含む commit の push | `~/.config/git/hooks`(全リポジトリ共通) | push を止める |
| CI 必須チェック `security` | 秘匿値、コードの脆弱性(静的解析)、依存関係の既知の脆弱性 | 製品リポジトリの GitHub Actions | PR をマージ不可にし、足軽へ差し戻す |
| AI レビュー(軍師) | 機械で判定できない観点: 認可の抜け、入力の検証、外部への送信、危険な既定値 | 観点表のセキュリティ項目 | 否として差し戻す |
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

## 製品の雛形の守りの既定

将軍の決め S-82(後から殿が覆せる。殿の決め factory36 に依る所は節の中に印)。印の読み: (殿の決め)=殿の決め factory36 に依る所で、ほかは陣の推しを将軍が採った物。[6 つの N]=「殿の判断を仰ぐ 6 つ」の N に当たる物。節の全体では、(殿の決め) 雛形の前提は公開リポジトリ・費用は出さぬ [6 つの 2](非公開の製品を載せる時・有料の plan)。

製品ごとに後から穴を塞がず、雛形(テンプレート用リポジトリと `docs/factory/add-product.md`)の既定で最初から塞ぐ(cmd_387、2026-12-04)。雛形の前提は公開リポジトリ(「決定済み」の項)。この節は既定の定めで、雛形の file と手順への反映はこれから(今の雛形には観点表・workflow・検査の script・例外の file が無い)。引く公式の字は要の物だけで、全部の原文・出典の一覧・雛形と手順の直しの一覧・未確認の一覧は下書き `queue/reports/cmd387_template_guards.md`(追われぬ置き場)にある。公式の字は 2026-12-04 に取った。

### 依存と image の既知の脆弱性の検査を最初から入れる

印(S-82): (殿の決め) 脆弱性の検査を最初から入れること。下の値は陣の推し。[6 つの 3] 例外の追加・落とし方を緩める変更(peak-sim の中身の例外の可否は 2026-12-06 の決めにより画面の Claude が判じる。落とし方を緩める雛形の変更は殿のまま)。[6 つの 6] 画面の設定・必須チェックの追加・既にある製品に後から入れる workflow の push。

| 事 | 既定 |
| --- | --- |
| 依存の監査 | 必須チェック `security` に言語ごとの監査を入れる(Composer=`composer audit --locked`、npm=`npm audit --package-lock-only --audit-level=high`、Go=govulncheck、Python=pip-audit。Go と Python の雛形の script は未作成)。lock file は追跡する |
| image の固定と走査 | registry から取る image はすべて `name:tag@sha256:<digest>`(固定の無い参照は script が落とす)。Grype(版と archive の sha256 を固定)で走査し、修正版のある Critical で落とす。High・Critical は一覧に出す。image の一覧は追跡した file から読む |
| 例外 | `.github/image-scan.openvex.json`。OpenVEX の文書 1 つで、statement は「なぜ当たらぬか」の記録。status は `not_affected` だけ、justification は OpenVEX の定めの 5 語(`component_not_present`・`vulnerable_code_not_present`・`vulnerable_code_not_in_execute_path`・`vulnerable_code_cannot_be_controlled_by_adversary`・`inline_mitigations_already_exist`)、`impact_statement` は必須。products は scan した image に結ぶ。OpenVEX に期限の欄が無いゆえ、各 statement の `timestamp` から 90 日で落とす(見直して新しい `timestamp` を書けば延ばせる)。欠け・読めぬ・期限切れ・定めに無い値・同じ鍵の重ねは落とす。Grype には `--vex` で渡し、修正版つきの Critical で落とす定めは変えず、`--fail-on` は足さぬ。道具の設定 file(Grype)が tree に在れば落とす。依存の監査の例外は当面置かぬ。例外の文書・検査の script・固定の対象の file は CODEOWNERS |
| 集約の job | `security` は各 job を `needs` に持ち `if: always()` で結果を見る。action は full-length の commit SHA で固定 |
| 毎日の走り | 必須チェックの落とし方は変えず、`security.yml` に毎日の `schedule` の走りを足して PR より先に気づく。例外の期限の 14 日前から警告を出す |
| Dependabot | alerts と security updates を入。使う ecosystem の version updates(compose の file を持つ製品は `docker-compose` の塊も)。Docker と Docker Compose には security updates が無いため、image の脆弱性は走査で見つけ、契約で直す |

- 訳: peak-sim は検証用アプリの npm の監査と image の検査が無く、後から契約 #9・#10 の 2 本に分けた。#10 は workflow を変えるため殿の push が要る。最初から job が在れば要らなかった
- 新しい修正版つき Critical が公開された日は、どの PR の `security` も落ちる。直しは版を上げる契約を優先し、消えぬ分だけ期限つきの例外の契約にする(契約の `approved` と CODEOWNERS の PR の Approve。peak-sim では版上げも例外も中身の判じは画面の Claude。2026-12-06 の決め)。落とし方を緩める案(base との差分だけで落とす・公開から数日は警告だけ)は採らぬ
- 殿の判断の 6 つ: 検査を入れるのは締める側で当たらぬ。例外の追加と落とし方を緩める変更は 3(peak-sim の中身の例外の可否は画面の Claude が判じ、殿へ上げぬ。落とし方を緩める雛形の変更と別の製品は殿)。画面の設定・必須チェックの追加・既にある製品に後から入れる workflow の push は 6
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

file は 1 つ(`docs/review-checklist.md`。軍師は base の枝の写しを読む)のまま節で分け、共通の節は雛形の file を正にする。「残務」の観点表の行には、雛形に共通の部分を置くこの形を案とする。peak-sim の観点表の組み替えは今はせぬ(基盤が先)。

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

雛形の守りの既定(上の依存と image の検査・Actions の読み取りのみ・承認者つき Environment)が入り、実の動きで効くと確かめた後に付ける(殿の決め(四)。「殿の判断を仰ぐ 6 つ」の 3 は済)。下の確かめの**全部が通るまで付けず**、`.github/workflows/` を変える枝は今のまま殿の push。画面の操作は claude.ai の Claude が行い、陣は手順と確かめの値を `lord_reports` に上げる。付けた後も workflow は薄くし、検査の中身は `scripts/ci/` の script に置く。

付けると、App は枝に積んだ workflow を承認の前に走らせられる。CODEOWNERS とコードオーナーの承認必須が止めるのは、書き換えた workflow が main に入ることで、枝の上での実行は止まらぬ。`ci` と `security` は出し手が GitHub Actions のため、書き換えた workflow が同じ名の job を成功させうる。また付けても付けなくても、書き手が自ら `ai-review` を書ける穴は別に残る(「未決事項」の C の行。塞ぐ道は C3 を採った=殿の決め、cmd_388、2026-12-04 12:59。「決定済み」の項。作りが入るまで穴は残る)。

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
| V9 | `ci`・`security` の偽りの否の試し(軍師の申し送り。手順は未設計) | 書き換えた workflow の同じ名の結果で、落ちた check run を覆してマージできぬ |

V1〜V5 が殿の決めの 3 つの既定の確かめで、V6〜V9 は陣の足し。V の API の路のうち実に打ったのは V1 の路(403)と Environment の一覧だけで、他は未走。V2・V4・V4' は初の 1 回だけの確かめとする案。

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

## 移行と実装の分担

実装は将軍に任せ、GitHub の設定・鍵・守りを緩める変更の確認は殿が持つ。ファクトリーは将軍環境リポジトリの外の仕組みなので、作る作業そのものは今の cmd の流れで進め、1製品ずつ今の流れと並行して移す。

### 分担

| 殿が自分でやる | 将軍に任せる |
| --- | --- |
| GitHub App の作成と秘密鍵の発行 | 契約の書式と、契約を issue にする流れ |
| GitHub のルールセットと CODEOWNERS の設定 | `config/projects.yaml` の項目追加 |
| Q58(殿の承認事項)の改定を裁定書にする | worktree とブランチを作るスクリプト、トークン発行の credential helper |
| 将軍環境リポジトリへの push(2026-12-03 改め: main への push は陣に任せた。「決定済み」の項) | 製品の CI(テストと `security`) |
| 守りを緩める変更の差分確認 | 軍師の AI レビューと `ai-review` ステータス |
| 段階ごとの受け入れ判断(2026-12-03 改め: 6 つに当たる物。他は将軍が決めて記す) | push の止めの hook の条件変更の実装(差分は殿が見る) |

### 段階と受け入れ条件

各段階の完了は、エージェントの報告ではなく実ファイル・実ログ・GitHub 上の結果で確かめる。

1. 準備(殿・将軍): この設計書を `docs/factory-design.md` に置く(済)。導入前の計測値を取る(済: `queue/reports/factory_baseline_20261202.md`)。Q58 の改定を裁定書にする(済)
2. 事前に潰す(将軍): rm の確認画面で2分止まる件を直す(作法は cmd_324 で入り、11-30 15:14 以降の再発は 0。足軽に作法の中身が届かない穴が残る=cmd329_f3 の案1 を殿が判断)。指示ファイルのモデルの記述を `settings.yaml` に合わせる(済: 3da5f94・ddce3b6・9274cb8)
3. GitHub の準備(殿・将軍・claude.ai の Claude): WSL の interop を切る(`docs/factory/interop-off.md`。済 2026-12-02)。内部語の関門(leak_gate)を入れる(据え付け済 2026-12-02。peak-sim の `factory: true` は cmd_349)。鍵の境界を設定する(`docs/factory/setup-key-boundary.md`。済 2026-12-02: --check は RESULT: PASS、git・gh の両方でトークン発行に成功)。GitHub App を用意し、peak-sim(Public)にルールセットと CODEOWNERS を設定する(`docs/factory/github-setup.md`。済 2026-12-02: App `shun2580-factory-bot` を peak-sim のみに導入、ルールセット `main-protection` を Active、CODEOWNERS を main に。必須チェックは段階5で足す。試験用 repo での T1〜T3 は省き、段階4〜5 の初の PR で実の挙動を見る)。push の止めの差分(`factory/push-allow-q`)を確認して取り込む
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
     - 実の設定: ルールセット `main-protection` は Active で、main の必須チェックは `ci`・`security`・`ai-review` の 3 つ。`ai-review` の出し手は GitHub App `shun2580-factory-bot`(integration_id 6022594)に固定、読んだ App の身元の迂回は `never`。GitHub App を差し替える時はルールセットの `ai-review` の出し手も替える(替えねば必須を満たせず、PR がマージできなくなる)
7. 1製品で本番運用: 契約を数件流して計測する。ダークの自動マージはまだ入れない
8. ダークの自動マージを入れる
   - 判じの条件 S2 は、PR の head の `ci-attest`(出し手は審の App の bot。`docs/factory/reviewer-interface.md` の §9)の success を `scripts/factory/dark-judge` が読んで照らす。無い・出し手が違う・success でない物が混じる・読めぬ時はダークにせぬ
   - `scripts/factory/dark-rules.yaml` の `required_checks` に `ci-attest` を足すのは、製品の main の必須に `ci-attest` を足す画面の手の後(逆の順は G3 が ng)
9. ほかの製品へ広げる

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
| 契約 #10 と修正版つき Critical 63 件の版上げは、基盤を整えた後に peak-sim の修正として流す(走査の結果 `queue/reports/cmd387_scan63.md`・材料 `queue/reports/cmd385_*.md`。版上げの契約の下書きは起票せず手元) | 陣 |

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
- [x] 役ごとのモデルとエフォート: 今の `config/settings.yaml` の `cli.agents` のまま(値の正は同ファイルで、ここに写さない)。レビューする軍師のモデルは、書き手(足軽)より強くする。足軽7は契約の実装に当てず、定型の作業だけにする(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §2)
- [x] 役ごとのセッションの寿命(常駐か、タスクごとに起動して終了か): 全員常駐。軍師は PR ごとに `/clear` してからレビューする。軍師は、起こしの送り直しの守り(`config/settings.yaml` の `delivery_verify`)の対象に足す(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §3)
- [x] 役どうしの受け渡しの手段(inbox・issue・PR のどれを正にするか): 契約の中身・合否・証拠は GitHub(issue・PR)が正。割り当てと起こしは YAML と inbox。task には issue 番号と worktree の絶対パスを書き、契約の中身は写さない(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §4)
- [x] 止まった・失敗したときの検知と知らせ方: pane の止まり(確認画面・待機のまま・未読)は今の見張り役が拾う。契約の止まり(stop_when・差し戻しの上限超え・判断できず)は `escalated` のラベルを付け、将軍が PR のリンクを添えて殿へ上げる(stop_when で止まった契約を原因で分けるのは「決定済み」のとおり)(2026-12-03 改め: 将軍が受けて決め、殿へ上げるのは 6 つに当たる時と割れた時だけ)。CI の失敗と `ai-review` の否は足軽へ戻す。ntfy は急ぎの時だけ(殿の裁定 2026-12-02、cmd_358。根拠: `queue/reports/cmd355d_requirements.md` §5)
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
| 軍師 | QC | cmd_123(届いていない直しに PASS) | 残す。書き手から独立した AI レビュー役にする |

家老の手続き部分のうち、配る(`dispatch.sh`)・閉じる(`done.sh`)・殿への報告(`lord_reports.sh`)は既にスクリプトになっている。

## 未決事項

- [ ] 書き手が自ら「可」を書ける穴(殿の決め C1、2026-12-03): `ai-review` は commit status で出し手を問わず、App の token は陣のどの役も出せる。段階 6〜7 は字の止めと GitHub の記録での見張りで進め、段階 8 の前に必ず決める。候補: C2=レビューを GitHub Actions で走らせ、必須チェックの出し手を GitHub Actions に縛る(API の鍵と費用=「殿の判断を仰ぐ 6 つ」の 2。commit status でも縛れるかは未確認)/C3=軍師だけが使う別の App などを足し、軍師を別の Linux ユーザーで動かす(6 つの 2・3)/C4=外のレビューのアプリ(例: CodeRabbit)の結果を必須チェックにする(外のサービスのアカウント=6 つの 2。無料の枠の条件と、必須チェックにできる形かは未確認。段階 7 で軍師と並べて試すかを次回殿が決める)(2026-12-04 改め: 「`ai-review` は commit status で出し手を問わず」は古い。peak-sim のルールセットは `ai-review` の出し手を App に固定している(subtask_384a の読み)。穴が残るのは、その App の token を陣のどの役も出せる所。C2 は費用ゆえ外した(殿の決め(二))。推しは C3(軍師も同意)で、殿の判断の 6 つの 2・3・6 に当たる。C4 は関門に足りぬ(CodeRabbit は star 10 未満の公開リポジトリでは起こしが手動で App から起こせるとの公式の記述が見つからず、Sourcery は上限で飛ばした時に必須チェックを止めぬ)。殿の判断待ち(lord_reports `lr_20261204_115153_5108`)。詳細は下書き `queue/reports/cmd387_c_options.md`)(2026-12-04 改め: 「殿の判断待ち」は済。殿の決め 12:59 で C3 を採った(「決定済み」の項)。次の手は、陣が試しの段取りを作って殿へ上げる→殿の試し(新しい App を `ai-review` の出し手に縛れるか)→結果を受け、通れば軍師を別の Linux ユーザーで動かす作りの設計と殿の手の一覧、通らねば止めて設計の見直し。穴は作りが入るまで残る)(2026-12-04 改め: 試しは通り、作りは案丙を採った(S-85)。穴は L5(出し手の差し替え)が済むまで残る)
- [x] 製品ごとの security 検査の道具の選定(言語の確認を含む): peak-sim(PHP)の分は将軍の決め(2026-12-03。後から殿が覆せる)で決まり、「決定済み」へ移した。ほかの製品の分は、載せる時に同じく将軍が決めて記す
- [x] 要件: マルチエージェントの使い方の5項目: 殿の裁定(2026-12-02)で決まり、「決定済み」と「要件: マルチエージェントの使い方」へ移した
- [x] peak-sim の古いブランチ8本と未 push の commit 57 本の扱い: 履歴の書き換え(本名の除去)と合わせて整理し、GitHub の refs/heads は main のみになった(2026-12-02 force push。古い commit の除去は GitHub Support に依頼中)
