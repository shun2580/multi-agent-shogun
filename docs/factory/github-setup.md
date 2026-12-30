# GitHub の準備手順(殿の手番)

- 作成: 2026-12-02(足軽5・subtask_332d)
- 更新: 2026-12-02(足軽5・subtask_338b。殿の決め(1)(4)・裁定 §5 の戻し方に合わせて直した)
- 更新: 2026-12-02(画面で入れる値を今の決めに合わせて見直した)
- 更新: 2026-12-02(段階3の画面の操作の後、実の値を書き入れた。値は claude.ai の Claude が GitHub の画面で確かめ、殿が承認した物。2026-12-02 18:45)
- 画面の操作(App の作成・peak-sim への導入・ルールセット)は、claude.ai の Claude が殿の Chrome で行い、押す前に殿の確認を取る(2026-12-02 の殿の決め)。秘密鍵のダウンロードと sudo は殿の手。「**未決**」と書いた値は、押す前の確認で殿が決める
- 対象: 設計書(`docs/factory-design.md`)の段階3。GitHub App の作成、peak-sim への導入、main のルールセット、CODEOWNERS
- 作り方: すべて docs.github.com の公式の記述を読んで起こした。各手順に出典の記号〔S1〕などを付け、末尾の「出典の一覧」に URL を並べた
- 陣は GitHub の画面も API も触っていない。ここに書いた手順の字は、画面と突き合わせて確かめたものではない。段階3で入れた実の値は各節の「実の値」に書いた。公式の記述に無い所・読みが割れる所は推し量らず「**未確認**」と書き、先頭の「殿が決めること」か「試験」に回した
- 画面の項目名は公式の本文の字による。画面の版が変わると字が違うことがある。その時は意味の近い項目を選び、違いを将軍に知らせよ
- 秘密鍵・トークンの値は、この書にも repo にも会話にも貼らない

## 殿が決めること(先に読め)

### D1. peak-sim は Public のまま進める(殿の決め 2026-12-02・解決済み)

- 殿の決め: peak-sim は GitHub で既に Public。Public のまま進める。無料のプランでルールセットが使える(設計書「決定済み」)。旧版が置いた「private の peak-sim」「プランの確かめ」の前提は外した
- 補足(設計書): private の製品でルールセットを使うには GitHub Pro 以上が要る。これは公式の「GitHub のプラン」の頁が、Pro の「Advanced tools and insights in private repositories」に「Required pull request reviewers」「Protected branches」「Code owners」を載せ、Free の一覧には載せぬこと〔S22〕と矛盾せぬ。金銭の判断は private の製品を載せる時に行う(peak-sim には要らぬ)
- 公式の頁での裏付け: Public の repo の Free でルールセット・コードオーナーが強制されるという記述を、この書の作成時には公式の頁で見つけておらぬ(**未確認**・U1)。殿の決めを前提とする。専用の試験(T1)は省いたため、**未確認**のまま残る
- 帰結: 作業ブランチの push も公開になる。push 前の秘匿値・内部語の関門は `scripts/githooks/common/leak_gate.py`(登録簿で factory の製品だけに効く。設計書「手元の守り」)。この書の範囲外
- 参考(private の repo の Actions。将来 private の製品を載せる時の目安): 含まれる実行量は Free が月 12 USD 分、Pro が月 18 USD 分。private の repo の標準ランナーはこの枠から引かれる〔S23〕

### D2. 「秘密鍵の失効で全面停止」は、公式の文言のままでは成り立たぬ(解決済み)

- 戻し方は「GitHub App の Suspend かアンインストール」(設計書「決定済み」「戻し方」・Q58 裁定 §5)。秘密鍵の失効では戻らぬ
- 公式は「You can remove a lost or compromised private key by deleting it, but you must regenerate a new key before you can delete the existing key.」と書く〔S5〕。つまり**鍵を 1 本しか持たぬ時、その 1 本は消せぬ**。鍵の削除は「漏れた鍵を新しい鍵に替える」ためで、「App を止める」ためではない
- App を止める確かな手は、インストールの停止(Suspend)・アンインストール・App の削除である〔S6〕〔S7〕。「戻し方」はこちらを正にする。殿の決め(2026-12-02)・設計書「決定済み」・Q58 裁定 §5(`~/fable_ruling_20261202_q58_factory.md`)はこの形で揃っており、この書の §3・§7 も揃えた。「鍵の失効」は替える時の手として §3 に残す

### D3. 必須チェックは「先に在らぬ名」では入れられぬ恐れが強い。順序と、Q58 の発効条件の字

- 必須チェックに選べるのは、選ぶ repo で**過去 7 日以内に成功した**チェックだけ、と公式は書く〔S17〕。名を打ち込んで足す手順も載る〔S12〕が、在らぬ名を足せるかは**未確認**
- 在らぬ名を必須にすると、その PR は「Waiting for status to be reported」で止まる、という記述がある(経路の絞り込みの例の中)〔S17〕
- CI・security・ai-review が実際に動くのは設計書の段階5(CI・security)・段階6(ai-review)。段階3(いま)では在らぬ
- 殿の決め(2026-12-02): 必須チェックは**段階5で初めて動いた後**にルールセットへ足す(設計書「決定済み」)。よって段階3では、必須チェック**抜き**のルールセットを入れ、動いた後に必須へ足す(下の §4-4)
- Q58 裁定 §2 も同じ字に直っている(段階3の条件は「PR 必須・force push と削除の禁止・App は迂回不可」。必須チェックは段階5で動いた後に足す)。以前ここに置いた「段階3の完了を必須チェック抜きで可とするか」の問いは、この決めで解けた
- ai-review を必須へ足す時期は、段階6で一度動いた後(7 日以内に成功して)に足すと決めた(2026-12-03 改め・将軍の決め S-71。画面の操作は claude.ai の Claude が行い、押す前に殿が確かめる。後から殿が覆せる)。段階3の画面の値には影響せぬ。理由: 必須に選べるのは過去 7 日以内に成功したチェックだけ〔S17〕

### D4. 殿の手の push を通す設定にするには、殿を迂回の一覧に入れる(Repository admin・Always allow)

- 公式は、ルールの迂回は「bypass list」に入れた者だけの話として書く。管理者が既定で免除されるとは**書かない**(未確認)〔S14〕
- 迂回に入れられる者に「Repository admins」「GitHub Apps」などが挙がる。各者の既定は「Always allow」で、直接 push もできる。「For pull requests only」は「直接 push はさせずに迂回を許す」ための選択肢〔S12〕
- 設計書の「殿の手作業の push には影響しない設定」を実現する公式の記述上の手は、殿(Repository admin)を **Always allow** で迂回の一覧に入れること。**App は入れぬ**(設計書「bot はルールを迂回できない」)
- 個人の repo の所有者が「Repository admin」の役に当たるかは公式に**記述が無い**(未確認)。試験(T3)は省き、段階4〜5 の初の PR で殿の迂回を実の挙動で確かめる
- **決定**(2026-12-02): 殿(Repository admin)を Always allow で迂回の一覧に入れる。GitHub App は入れぬ。代償: 殿の push は PR・必須チェック・CODEOWNERS のどれにも止められぬ。個人の repo の所有者が Repository admin に当たるかは、上の通り**未確認**のまま残し、段階4〜5 の初の PR で確かめる(T3 は省いた)

### D5. 承認 0 件と「コードオーナーの承認を要す」の両立(未確認・ダークの自動マージの成否に直結)

- 公式は、規則「Require a pull request before merging」の説明に「Optionally, you can choose to require reviews from code owners. If you do, any pull request that modifies content with a code owner must be approved by that code owner before the pull request can be merged」と書く〔S13〕。分岐する書き方はこの 1 文だけで、承認の必要数が 0 の時にどうなるかは**どの頁にも書かれていない**〔S13〕〔S20〕
- 「承認 0 件」に触れる文は、チームのレビュー者の規則「Requiring zero approvals means that the team will be added for visibility」(コードオーナーの話ではない)だけ〔S13〕
- よって「PR の承認は 0 件だがコードオーナーの触れる PR だけ殿の承認を要す」が成り立つかは、**公式の記述では答えが出せぬ**。試験(T2)は省き、段階4〜5 の初の PR で実の挙動を見る
- もし成り立たぬ(0 件だとコードオーナーの承認も要らぬ)と分かったら、設計書の「ダーク=承認なしで自動マージ」と「ライト=殿の承認」の両立ができぬ。承認を 1 件にすると、ダークの PR も殿の承認が要る。この時は殿の判断(設計の見直し)

### D6. Metadata の権限

- 設計書の権限の表に無い「Metadata」が画面に出る。公式の REST の頁は metadata を「access repository metadata」の権限と説明するが、必須か自動で付くかは**記述が無い**〔S9〕〔S10〕
- 画面で Metadata が読み取り専用で自動で付く場合は、そのまま受ける(外せぬ物を外そうとせぬ)。外せる物で、かつ表に無いなら付けず、動かぬ時に将軍へ知らせよ。表への追記は将軍・家老が行う
- 実の値(2026-12-02): 作った App の Metadata は read のみ。必須か自動で付くかは**未確認**のまま

## 殿の手番の順序(一覧)

状態(2026-12-02): 順 2〜7 は済。順 1 の試験用 repo での T1〜T3 は省いた(下の「試験」)。順 8 は段階5以降。WSL の interop は切った(`docs/factory/interop-off.md`)。Q58 改定の発効の 4 条件(App は peak-sim のみ・ルールセット・interop を切った・CODEOWNERS)は揃った(殿の確かめ)。段階3の完了を殿が確かめるまで Q58 改定を適用せぬ、の待ちは解けた。

| 順 | 何を | 節 |
| --- | --- | --- |
| 0 | D5・D6 の判断(D1〜D4 は殿の決めで解決済み) | 上 |
| 1 | (T1〜T3 は省いた 2026-12-02。段階4〜5 の初の PR で、承認 0 とコードオーナー承認の両立・殿の迂回を実の挙動で確かめる)T4 は段階5以降 | 試験 |
| 2 | GitHub App を作る | §1 |
| 3 | 秘密鍵を作り、鍵の境界の置き場へ移す | §3 |
| 4 | peak-sim だけにインストール | §2 |
| 5 | App ID・installation ID を控え、`/etc/shogun-factory/issue-token.conf` に書く | §2 |
| 6 | CODEOWNERS を peak-sim の main に置く(殿の手の push) | §5 |
| 7 | main のルールセットを作る(必須チェックは抜き) | §4 |
| 8 | 段階5で CI・security が初めて動いた後、必須チェックを足す(ai-review は段階6で動いた後。ci-attest は照らしが一度 success を書いた後) | §4-4 |

### 殿の push が送りの後に戻らぬ時の読み(cmd_404)

殿の端末の `git push` が、送りの行(`[new branch]` 等)を出した後に戻らぬことが 1 度あった(2026-12-06)。原因は突き止められておらぬ。陣の側の候補(送りの後の hook・内部語の関門・ssh の多重化・残った ssh の process)は外した。再び止まったら、止まった端末はそのままにし、別の端末で次の 1 行を打って出力を将軍へ渡す(読みだけ):

    ps -eo pid,ppid,pgid,tpgid,stat,etime,args --forest | grep -E 'git|ssh|bash' | grep -v grep

読み方は `queue/reports/ashigaru3_report.yaml`(cmd_404)にある。

## §1. GitHub App を作る

殿の個人アカウントの下に作る。

### 実の値(2026-12-02・作成済み)

| 項目 | 値 |
| --- | --- |
| App の名 | `shun2580-factory-bot` |
| App ID | 6022594 |
| installation ID | 188189253 |
| 導入先 | peak-sim のみ |
| 権限 | Contents・Issues・Pull requests が Read & write、Metadata が read のみ、Commit statuses は No access(作成の時は Read & write。L6 で外す=`docs/factory/setup-reviewer.md` の「8. L6」) |
| Webhook | 1 つ(呼び鈴・cmd_554。出来事 5 つ・宛先は秘密の値・権限は増えない)。2026-12-30 に設定した(下の「作った後に足す Webhook」) |
| 入れられる先 | Only on this account |
| 秘密鍵 | 1 本。指紋(公開の指紋)`SHA256:iQLC6S6/LcC78tgrFVzImPX/AnjqbQIvg/yLzJq9/uw=` |

### 作る手順

1. 右上のプロフィール画像 → Settings → 左の Developer settings → GitHub Apps → 「New GitHub App」〔S1〕。個人アカウントの App は Settings から入る〔S1〕
2. 「GitHub App name」に名前を入れる。34 字まで、GitHub 全体で重ならぬ名〔S1〕。名は `shun2580-factory-bot` に決めた(家老の裁き・2026-12-02。理由: 持ち主と用途が分かり、公開の PR に出ても内輪の呼び名を含まぬ)。重なりで拒まれたら別の名を殿に確かめる
3. 「Homepage URL」に完全な URL を入れる〔S1〕。必須かの明記は公式に無い(未確認)。値は `https://github.com/shun2580/peak-sim` に決めた(家老の裁き・2026-12-02。理由: App を入れる唯一の製品で、公開の URL)
4. **Webhook**: 「Active」のチェックを外す〔S1〕。Active を外せば Webhook URL は要らぬ(Active の時だけ URL を入れる、という書き方)〔S1〕。今の形では作った後に Webhook を 1 つ足す(下の「作った後に足す Webhook」)
5. **Permissions**(Repository permissions のみ。各項目のプルダウンで Read-only / Read & write / No access を選ぶ〔S1〕)。「必要な最小限だけ選べ」と公式にある〔S2〕:

   | 権限(画面の項目名) | 設定 | 理由(設計書) |
   | --- | --- | --- |
   | Contents | Read & write | ブランチ作成・push |
   | Issues | Read & write | 契約の起票・更新 |
   | Pull requests | Read & write | PR 作成・レビューコメント |
   | Commit statuses | 付けぬ(No access) | ai-review の結果の status は審の App が返す。この App からは L6 で外す(`docs/factory/setup-reviewer.md` の「8. L6」) |
   | Workflows | 付けぬ(No access) | CI の定義を書き換えさせぬ |
   | Administration | 付けぬ(No access) | ルールセットを外させぬ |
   | 上に無い物(Account・Organization の各権限を含む) | 付けぬ | 設計書の表に無い物は付けぬ |

   - 項目名「Contents」「Issues」「Pull requests」「Commit statuses」「Workflows」「Administration」「Metadata」は REST の頁の見出しによる〔S10〕(この頁は長く、要約経由で読んだ。画面で字を確かめよ)
   - 各操作に要る権限の対応(参考。要約経由): ブランチの作成=Contents write、コミットステータスの作成=Commit statuses write、issue の作成=Issues write、PR の作成=Pull requests write〔S10〕
   - HTTPS の git の push には Contents の権限が要る〔S4〕
   - Metadata は D6 のとおり
6. 「Where can this GitHub App be installed?」: **「Only on this account」**〔S1〕。意味は「The GitHub App can only be installed on the account that created it.」〔S3〕。これが「この殿のアカウントだけに入れられる」形
7. 「Create GitHub App」を押す〔S1〕
8. 権限は後から変えられる。**権限を足した時は、インストールした側(殿)が承認するまで効かず、承認前は古い権限のまま**。権限を外した時は直ちに効く〔S2〕〔S8〕

### 作った後に足す Webhook(呼び鈴・cmd_554)

GitHub の変化を陣が自分で気づくための合図で、書き手用の App(`shun2580-factory-bot`)の Webhook 1 つで導入先の全部を賄う。審の App には置かない。仕組みは `docs/factory-design.md` の「GitHub の呼び鈴」。2026-12-30 に設定した。実の出来事の合図が陣に届く事は、まだ見ていない。

1. 端末で `bash scripts/github_bell_setup.sh` を打ち(tmux の外の端末。もう一度見る時は `--show`)、画面に出た URL を控えずにそのまま貼る。URL は秘密の値で、記録・チャット・git に残さない
2. App の Edit の頁の **Webhook**: 「Active」にチェック・**Webhook URL** に URL・**Webhook secret** は空(受け手は本文を読まず、署名も確かめられない)・**Enable SSL verification** のまま
3. **Permissions & events** の **Subscribe to events** で 5 つ: **Issues**・**Issue comment**・**Pull request**・**Pull request review**・**Pull request review comment**。権限は増やさない(Issues と Pull requests の今の権限で足りる)
4. 止める時は「Active」のチェックを外して保存する

出典(2026-12-30 に読んだ。画面の字は開いて確かめていない): 出来事と要る権限・本文の上限 https://docs.github.com/en/webhooks/webhook-events-and-payloads ・App の登録の欄 https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app

## §2. peak-sim だけに入れる・ID を控える

### インストール

1. Settings → Developer settings → GitHub Apps → 作った App の横の「Edit」→ 「Install App」→ 殿のアカウントの横の「Install」〔S3〕
2. 「**Only select repositories**」を選び、「Select repositories」で **peak-sim だけ**を選んで「Install」〔S3〕
3. 注意: 公式は「The app will always have at least read-only access to all public repositories on GitHub.」と書く〔S3〕。peak-sim は Public のため、この点は peak-sim にもそのまま当たる(読み取りは元から誰にでもできる)。書き込みは選んだ repo(peak-sim)だけ。殿が他に public の repo を持つなら、この App はそれらも(読み取りだけ)読める
4. 「If the app creates any repositories, the app will automatically be granted access to those repositories as well.」〔S3〕。この App が repo を作る操作は設計に無い。作れるか否かは公式の文言からは判じられぬ(未確認)。作らせぬことは権限の最小化(§1)で担う

### App の id

- 公式は「You can also find the app ID on the settings page for your app. The app ID is different from the client ID.」と書く〔S4〕。画面の**どこ**かは公式に記述が無い(未確認)。App の設定の頁(Developer settings → GitHub Apps → Edit)の上の方に「App ID」「Client ID」が並ぶ
- JWT の `iss` には「The client ID or application ID of your GitHub App」を使える。公式は client ID を勧める〔S11〕。`/etc/shogun-factory/issue-token.conf` の `APP_ID` に書く値は「App ID」(`docs/factory/setup-key-boundary.md` 3-2)。`scripts/factory/issue-token` は `APP_ID` の値をそのまま `iss` に使う

### installation の id

- 公式は「If you are responding to a webhook event, the webhook payload will include the installation ID.」(この App の Webhook は外の宛先へ送る呼び鈴で、陣は本文を読まぬので使えぬ)と「You can also use the REST API to find the ID for an installation of your app.」と書く〔S4〕
- REST: `GET /repos/{owner}/{repo}/installation`(その repo の installation を返す)、`GET /app/installations`(App の installation の一覧。各要素の `id`)。どちらも **JWT** で呼ぶ〔S4〕〔S9〕。JWT の作り方は〔S11〕
- 設定の頁の URL の末尾に installation の id が出る、という記述は公式に**無い**〔S6〕。インストール後に「Settings → Applications → Installed GitHub Apps → Configure」で開いた頁の URL を見て、末尾に数字が出るかを殿が見るのが最も手早いが、これは公式の裏付けが無い(未確認)
- 数字が URL に出ぬ時: JWT を作って上の REST で取る。JWT は秘密鍵で署名するため、陣はこれをせぬ(鍵に触れぬ縛り)。殿の手で、または将軍が手順書を別に用意する(未決)
- トークンは `POST /app/installations/{installation_id}/access_tokens` で得て、有効期限は 1 時間〔S4〕

### 書く場所

- App の id・installation の id は秘匿値ではない。ただし書く場所は殿の手: `/etc/shogun-factory/issue-token.conf`(root:root 0644)。書式は `scripts/factory/issue-token` に合わせる
- 実の値(2026-12-02): App は peak-sim のみに導入した。App ID は 6022594、installation ID は 188189253。ID は `/etc` の issuer の設定に入れた

## §3. 秘密鍵

鍵の境界(専用ユーザー・置き場・権限の設定)は **`docs/factory/setup-key-boundary.md`**(足軽4 の作)に従う。ここには GitHub 側の手と、移した後の扱いだけを書く。

### 実の値(2026-12-02)

- 秘密鍵は 1 本。指紋 `SHA256:iQLC6S6/LcC78tgrFVzImPX/AnjqbQIvg/yLzJq9/uw=`。指紋は ghapp の身で取り、一致した
- 殿が `setup-key-boundary.sh` を打ち、`--check` は RESULT: PASS(git・gh の両方でトークン発行に成功)

### 作る・落とす

1. Developer settings → GitHub Apps → 作った App の「Edit」→ 左の「Credentials」→「Key pairs」→「New key」〔S5〕(項目名は公式の本文による。画面で近い物を選べ)
2. PEM 形式のファイルが殿の PC に落ちる。形式は `PKCS#1 RSAPrivateKey`〔S5〕
3. 「GitHub only stores the public portion of the key.」〔S5〕。GitHub は秘密側を持たぬ。落とした 1 本が唯一の写しになる(再び落とせるかは公式に記述無し=落とせぬ前提で扱え)
4. 鍵に期限は無く、手で失効させるまで効き続ける〔S5〕

### 鍵の境界の置き場へ移す・写しを消す

- 移す先は家老の取り決めどおり `/home/ghapp/keys/app.pem`(所有 ghapp:ghapp・0600、keys は 0700、/home/ghapp は 0700)。移し方は `docs/factory/setup-key-boundary.md` に従う(root 権限が要る作業は殿の手番)
- 移した後の確かめ: 公式は指紋の確かめ方を載せる〔S5〕。`openssl rsa -in <PEMの路> -pubout -outform DER | openssl sha256 -binary | openssl base64` の出力を、App の設定の頁の鍵の指紋(SHA-256)と比べる。これを置き場の鍵に対して ghapp の身で行えば、取り違えや壊れを検知できる。標準出力に出るのは指紋であり、鍵の中身は出ない
- 落とした元の写しを消す(殿の手)。以下は GitHub の公式ではなく陣の注意: ブラウザの「ダウンロード」の置き場と、その後ごみ箱の中も空にする。Windows 側のダウンロードの置き場に落ちた時は、WSL の `/mnt/c/` 側に残るため、**エクスプローラーのごみ箱も空にする**。消した後、同名の写しが他に無いか(クラウド同期・バックアップの対象の置き場)を確かめる
- 公式は鍵の保管を「key vault に入れ、sign-only にする」ことを勧め、環境変数に置くのはそれより弱いと書き、「鍵をコードに直書きするな。private の repo でも」と書く〔S5〕。この方式(専用ユーザー+権限 0600)は key vault ではないが、設計書の決定(2026-12-02)のとおりとする

### repo・会話に貼らぬ

- 秘密鍵の中身(`-----BEGIN` で始まる字)を repo・issue・PR・チャット・ntfy・ログ・task YAML のどこにも貼らぬ。指紋は貼ってよい

### 鍵を替える(定期・漏れた時)

1. 「Key pairs」で「New key」を押し、**新しい鍵を先に作る**。1 つの App に鍵は 25 本まで持て、「鍵を替えるのに止まらぬよう複数持て」と公式にある〔S5〕
2. 新しい鍵を置き場へ移す(上と同じ)。トークン発行が通ることを確かめる
3. 古い鍵の右の「Delete」を押し、確認で「Delete」〔S5〕。「新しい鍵を作ってからでないと、今ある鍵は消せぬ」〔S5〕
4. 漏れた疑いがある時は、1〜3 を直ちに行い、続けて §7 の停止(Suspend)かアンインストールも検討する(殿の判断)。鍵の削除だけでは App は止まらず、古い鍵を消しても新しい鍵が生きている(D2)

## §4. peak-sim の main のルールセット

peak-sim の repo の Settings → 左の「Code, planning, and automation」の下の「Rulesets」→「New branch ruleset」〔S12〕。画面の名が違う時は近い物を選べ。

### 実の値(2026-12-02・作成済み)

| 項目 | 値 |
| --- | --- |
| Ruleset name | `main-protection` |
| Enforcement status | Active |
| 対象 | 既定のブランチ |
| Restrict deletions | 入れた |
| Block force pushes | 入れた |
| Require a pull request before merging | 入れた。承認 0・Require review from Code Owners・マージの方法は Squash のみ |
| Bypass list | Repository admin の Always allow のみ。GitHub App は入れていない |
| 必須チェック | 無し(§4-4 で後から足す) |

初期値で残った Copilot の追加承認の項目は、承認 0 では効かぬ。

### 4-1. 先に整える順序

1. CODEOWNERS を main に置く(§5)。コードオーナーの規則を効かせるには CODEOWNERS が **PR の取り込み先のブランチ**にある必要がある〔S19〕。ルールセットを有効にした後では、殿の手の push が止まりうる(D4)ので、**ルールセットの前に**置く
2. 試験用の repo での T1〜T3 は省いた(2026-12-02)。代わりに段階4〜5 の初の PR で、承認 0 とコードオーナー承認の両立・殿の迂回を実の挙動で確かめる。T4 は CI・ステータスが動く段階5以降
3. その後に peak-sim でルールセットを作る

### 4-2. 設定する項目(必須チェック抜き)

- 「Ruleset name」: `main-protection`
- 「Enforcement status」: 仕上がりの値は **Active**。公式の作成の頁が挙げるのは **Active**(作った時から強制)と **Disabled**(強制せぬ)の 2 つ〔S12〕。「Evaluate」という状態は、公式の頁では別の規則の説明の中にだけ出る。個人アカウントで使えるかは未確認〔S12〕。設定を整える間は Disabled でよい
- 「Bypass list」: 殿の裁定(2026-12-02 16:31・D4 の (a))。殿(Repository admin)を **Always allow** で迂回の一覧に入れる。迂回に入れられる者は管理者の役・書き込みの役・チーム・GitHub App などだが〔S12〕、**GitHub App は入れぬ**
- 「Target branches」: 「Add a target」で既定のブランチ(main)を対象にする〔S12〕
- 規則(チェックを入れる物)。名は公式の規則の一覧による〔S13〕:
  - 「Restrict deletions」(削除の禁止): 既定で選択済み。迂回の権限の者だけが消せる〔S13〕
  - 「Block force pushes」(force push の禁止): 既定で有効〔S13〕
  - 「Require a pull request before merging」(PR 必須): PR は開かれていればよく、承認が必須かは別設定〔S13〕
    - 必要な承認の数: **0**(設計書。画面の項目の字は公式の本文に無く、「a specific number of approving reviews」とだけある〔S13〕)
    - 「Require review from Code Owners」: **入れる**。ただし 0 件との両立は未確認(D5。段階4〜5 の初の PR で確かめる)
    - 許すマージの方法: squash merge のみ(設計書。画面の字は公式の本文で未確認)
    - 「Dismiss stale pull request approvals」: **入れる**(S-69・2026-12-03)。新しい commit が push されたら、古い承認は外れる
    - 設計書が触れぬ他の項目(「Require approval of the most recent reviewable push」ほか)は入れぬ
  - 必須チェックはまだ入れぬ(次の 4-4)
- 迂回の一覧に App が無いこと、規則に上の 3 つが入っていることを見て「Create」。Active にした時は直ちに効く〔S12〕

### 4-3. 殿の手の push に効かぬ形にできるか

- 公式の記述の範囲では、**迂回の一覧に殿(Repository admin)を Always allow で入れる**ことで、ルールセットに止められずに直接 push できる、という形になる〔S12〕〔S14〕
- 管理者が既定で免除される(一覧に入れずとも通る)という記述は**無い**〔S14〕。「Repository owners and administrators can merge a pull request even if it hasn't received an approving review」という記述は、承認が足りぬ PR のマージについて、必須の PR レビューの頁にあるのみ〔S21〕で、ルールセットの迂回の規則とは別の話
- 個人の repo の所有者が「Repository admin」に当たるかは未確認。段階4〜5 の初の PR で確かめる(T3 は省いた)
- 戻す時(§7)は、ルールセットを Disabled か削除にすれば、迂回の有無に関わらず元に戻る

### 4-4. 必須チェックを足す(段階5で初めて動いた後)

殿の決め(2026-12-02): 必須チェックは**段階5で初めて動いた後**に足す。CI・`security` は段階5で一度動いてから、`ai-review` は段階6で一度動いてから足す(D3)。

- 公式の制約: 必須にできるのは「過去 7 日以内に成功した」チェック〔S17〕。足す画面では、名を打ち込んで追加のボタンを押す〔S12〕。在らぬ名を足せるかは**未確認**(D3)
- 名の付き方: ワークフローのジョブは `<job name>`、その他のチェックは `<check name>`〔S16〕。`ai-review` は審が審の App(`shun2580-factory-reviewer`)の身元でコミットステータスとして書く(L5 から。`docs/factory/reviewer-interface.md`)。**同じ名のチェックとコミットステータスがあると、両方が通る必要がある**〔S17〕。名を `ai-review` と別の物と重ねぬこと
- 必須にできるのはチェックでもコミットステータスでもよい〔S17〕
- 「Source」(どの App の出したチェックか)を指定すると、その App が**最近 check run を出した**ことが条件になる〔S13〕。`ai-review` の Source は審の App `shun2580-factory-reviewer`(integration_id 6052903)に指定する(L5。手は `docs/factory/setup-reviewer.md` の「6. L5」、順は `docs/factory/reviewer-interface.md` の §7-1、戻し方は `setup-reviewer.md` の「戻し方」)。コミットステータスを出す App でも Source の候補に出て、出し手を替えた後は替える前の App の status で必須が満たされず、新しい出し手の success で満たされることは、C3 の試しで見た(`docs/factory-design.md` の「決定済み」)
- ワークフローの起動の契機: `workflow_dispatch` で走ったチェックは、ブランチのルールセットの必須チェックを満たさぬ〔S17〕。CI は `pull_request` で走る形にする(将軍が CI を書く時の注意)
- 「Require branches to be up to date before merging」を入れると、必須チェックが 1 つ以上定義されていることが効く条件になる〔S12〕。これも設計書が触れぬので入れぬ
- 公式に「成功と見なされる状態は success・skipped・neutral」〔S17〕
- 必須チェックを足した後、止まる PR が出た時の見分け: 「Waiting for status to be reported」〔S17〕。名の綴りと 7 日以内の実績を疑え

#### 必須の `ci-attest`(CI の照らし)

PR の head の `ci`・`security` の成功が本物の GitHub Actions の走りから出た物かを、審の鍵持ちが照らし、全部の条件が通った時だけ commit status `ci-attest` を書く(約束は `docs/factory/reviewer-interface.md` の 9。据え付けと足す順は `docs/factory/setup-reviewer.md` の 9)。

- 足す物: 必須の status `ci-attest`。出し手は審の App `shun2580-factory-reviewer`(integration_id 6052903)。
- `ci`・`security`(15368)と `ai-review`(6052903)は**残す**。照らしに誤りがあっても、本物の失敗は `ci`・`security` が止める。
- 順: 審の写しの打ち直し → 陣が実の PR で `ci-attest` の success を 1 つ書く(必須に選べるのは過去 7 日以内に成功した物〔S17〕)→ 画面で足す → 陣がルールセットを読み、必須 4 つと出し手を確かめる。
- **出し手に `shun2580-factory-reviewer` を選べぬ時は、足さずに止める。** 出し手を縛らずに足すと、repo に書く権を持つ者なら誰でもその status を置けて必須を満たせる〔S13〕。新しい名の status で出し手の候補が出るかは**未確認**。
- 足すと、開いている PR は照らしが通るまで全部止まる。
- 製品の `ci.yml`・`security.yml` の `pull_request` の起こしに `paths`・`branches` の絞りや `types` を足さぬ(足すと照らしが通らなくなりうる。`reviewer-interface.md` の 9-9)。
- 必須から外すのは守りを緩める変更(殿の判断を仰ぐ)。
- 書き手の App に Workflows の権を付けるのは、`ci-attest` が製品の `main` の必須に入った後に限る。

## §5. CODEOWNERS

実の値(2026-12-02): CODEOWNERS は peak-sim の main に在る(commit `5ab1845`)。

### 置く場所・書き方

- 置き場所: peak-sim の `.github/CODEOWNERS`(`.github/`・ルート・`docs/` の順に探し、最初に見つかった 1 つだけを使う〔S19〕)
- 書き方: 各行は「パス 所有者」。パスは gitignore とほぼ同じ規則、所有者は `@ユーザー名` か `@組織/チーム名`。**最後に当たった行が最優先**〔S19〕。`!` による否定と `[ ]` の字の範囲は効かない〔S19〕
- 所有者は repo への write の権限が要る(殿は所有者ゆえ満たす)。在らぬ者や権限の無い者を書くと、コードオーナーは割り当てられず、構文の誤りの行は読み飛ばされる〔S19〕。**黙って効かなくなる**ため、段階4〜5 の初の PR で効くことを実際に見る(T2 は省いた)
- 大きさは 3 MB 未満〔S19〕
- GitHub App をコードオーナーにできるかは公式に記述が無い(未確認)。所有者に使うのは構文上ユーザー・チーム・メールのみ〔S19〕。この設計では殿のアカウントだけを書く

### 殿として登録するパス

設計書「mainの保護」「セキュリティ検査」から: `.github/**`(CI の定義・Dependabot の設定・CODEOWNERS 自身)、依存関係の定義、秘匿値まわり。peak-sim は PHP(Laravel)の製品である。実物は peak-sim の `.github/CODEOWNERS` を正とする(ここに全文は貼らぬ。実物の行は peak-sim で直接読むこと)。

- 所有者は `@shun2580`(殿のアカウント)
- 行を足す前提: 殿が判断すべきパスは設計書の「ライト」の条件(CODEOWNERS のパスに触れる)と同じ集合。行を足す・減らすのは「守りを緩める/強める変更」ゆえ、`.github/` 配下で自身を縛る形になる

### 承認の流れ

- PR を出すのは GitHub App(作者)、承認するのは殿。「Pull request authors cannot approve their own pull requests.」〔S21〕。作者が App なら殿は承認できる。**殿の名で出した PR は殿が承認できぬ**(殿の手の PR でコードオーナーのパスに触れる時は、迂回の権限で押す形になる)
- 承認の必要数 0 とコードオーナー承認の両立は D5(段階4〜5 の初の PR で確かめる)

### 置く手順(殿の手の push)

1. CODEOWNERS は、エージェントが peak-sim の main に 1 commit で用意する(push はせぬ)
2. **ルールセットを作る前**に、殿の手で main に push する(§4-1)
3. push 後、ルールセットを作る

## §6. 殿の手番の注意(Public の repo・プランの確認)

D1 に集約した。要点の再掲:

- peak-sim は Public のまま進める(殿の決め 2026-12-02)。無料のプランでルールセットが使える(設計書)
- Public の repo の Free でルールセット・コードオーナーが強制されることは、公式の頁ではこの書の作成時に確かめておらぬ(U1)。T1 は省いたため未確認のまま
- 作業ブランチの push も公開になる。push 前の秘匿値・内部語の関門は `scripts/githooks/common/leak_gate.py`
- private の製品を載せる時は、Pro 以上が要る(設計書)。公式の「GitHub のプラン」の頁は、Pro の private repo の機能に「Protected branches」「Code owners」「Required pull request reviewers」を載せ、Free には載せぬ〔S22〕。金銭の判断はその時に殿が行う

## 試験(殿の手番・試験用の repo で)

**試験用の repo での T1〜T3 は省いた(2026-12-02)。** 代わりに段階4〜5 の初の PR で、承認 0 とコードオーナー承認の両立・殿の迂回を実の挙動で確かめる。以下の準備と表は、省いた試験の中身の記録として残す。T4 は省いていない(段階5以降)。

未確認を、peak-sim に触る前に潰す。peak-sim とは別に、内容の無い **public の試験用 repo**(peak-sim と同じ Public の条件で見るため)を 1 つ作る。試験の後は repo ごと消してよい。内容が公開になるため、秘匿値・内部語を置かぬ。

準備: 試験用 repo に、§5 と同じ形の CODEOWNERS(`/.github/` と 1〜2 行)を main に置く。次に §4 と同じ設定のルールセットを Active で作る。ただし T1・T2 の間は迂回の一覧に殿を**入れぬ**。

| 試験 | やること | 見る物 | 分かること |
| --- | --- | --- | --- |
| T1 | 殿が main へ直接 push する(迂回の一覧に殿が居らぬ状態) | 拒まれるか。画面に「強制されぬ」旨の表示が出ぬか | Public の repo の Free で強制されるか(D1・U1)。通ってしまえば強制されておらぬ |
| T2 | 承認 0・コードオーナー要で、`.github/` の下を触る PR と、触らぬ PR を出す | 前者がマージ不可、後者がマージ可か | D5(0 件とコードオーナーの両立) |
| T3 | 殿を Repository admin・Always allow で迂回の一覧に入れ、main へ直接 push する | 通るか | D4(個人の所有者が Repository admin に当たるか) |
| T4 | (CI・ステータスを作れる段階になってから)在らぬ名を必須に足せるか。足した PR の表示。足した名でコミットステータスを 1 度書いた後の挙動 | 足せるか。「Waiting for status to be reported」の表示 | D3(在らぬ名の扱い)・§4-4 の Source の件 |

結果は将軍に伝える。各行の「通った/拒まれた」と、画面の表示の字(文言のまま)を添えよ。

## §7. 元に戻す手順

### App の止め方(確かな順)

1. **停止(Suspend)**: Settings → Applications(Integrations)→ Installed GitHub Apps → 対象 App の「Configure」→ 「Suspend」。一時的に、殿のアカウントの資源へのアクセスを止める。後で戻せる〔S6〕
2. **アンインストール**: 同じ頁で「Uninstall」。App は殿のアカウントの資源に触れなくなる〔S6〕。停止(Suspend)かこのアンインストールのどちらかを行った時点で、Q58 裁定 §5 の「戻る」条件を満たす(裁定 §5 の字: 「殿が GitHub App を Suspend するか、アンインストールした時点で…鍵の失効だけでは戻らない」)
3. **App の削除**: Developer settings → GitHub Apps → 対象 App → 左の「Advanced」→「Delete GitHub App」→ App の名を打つ → 「I understand the consequences, delete this GitHub App」。「When you delete a GitHub App registration, the app will be uninstalled from all accounts that the app is installed on.」〔S7〕。鍵も含め、App の登録そのものが消える
4. 補足: 公式は、App が殿の名でのユーザー認可を持つ場合は「Authorized GitHub Apps」の頁で取り消せと書く〔S6〕。この設計の App はユーザー認可を使わぬ

### 鍵の失効(戻す手ではない)

- 鍵の削除は §3 のとおり**新しい鍵を先に作ってから**〔S5〕。秘密鍵は複数ありうるため、鍵の失効だけでは戻らぬ。「止める」ためには使えぬ(D2)。戻す手は上の Suspend かアンインストール

### ルールセットを外す

- 一時的に強制を止める: peak-sim → Settings → Rulesets → 対象のルールセットを開き、Enforcement status を「Disabled」にして「Save changes」〔S12〕〔S15〕
- 消す: 対象のルールセットの名 → 「Open additional options」(三点)→ 「Delete ruleset」〔S15〕
- 設計書の「戻し方」は「ルールセットは残してかまわない(殿の手作業の push には影響しない設定にする)」。殿を Always allow で迂回の一覧に入れてあれば、残しても殿の push は通る(D4。段階4〜5 の初の PR で殿の迂回を確認)

### 戻した後

- peak-sim は main への直接 commit の流れにいつでも戻せる(設計書)。そのためには、殿の手の push が通る(迂回の一覧か、ルールセットの Disabled・削除)ことを先に確かめよ
- `/etc/shogun-factory/issue-token.conf` と ghapp の鍵・sudoers は、GitHub 側を止めた後も残る。要らなくなれば殿の手で消す(root 権限の作業。`docs/factory/setup-key-boundary.md` に従う)

## この書が扱わぬ物

- マージ後の作業ブランチの自動削除・auto-merge の許可・squash の許可などの repo の設定、Dependabot の設定、CI・security のワークフロー(将軍の作る物・設計書の他の節)
- トークン発行・credential helper・gh のラッパー(`scripts/factory/` の他のファイル)
- 鍵の境界の設定(`docs/factory/setup-key-boundary.md`)

## 未確認の一覧(公式に記述が無い・読みが割れる)

| # | 事柄 | 扱い |
| --- | --- | --- |
| U1 | Public の repo の Free(個人アカウント)で、ルールセット・コードオーナーが強制されることの公式の頁での裏付け(殿の決め・設計書は「使える」) | D1(T1 は省いた) |
| U2 | 承認 0 件とコードオーナー承認要の両立 | D5・段階4〜5 の初の PR(T2 は省いた) |
| U3 | 個人の repo の所有者が「Repository admin」の迂回に当たるか。管理者の既定の免除の有無 | D4・段階4〜5 の初の PR で殿の迂回を見る(T3 は省いた) |
| U4 | 在らぬ名の必須チェックを足せるか(段階5で動いた後に足す順序なら、この問いは避けられる) | D3・T4 |
| U5 | コミットステータスを Source 指定なしで必須にした時の挙動 | §4-4・T4 |
| U6 | Metadata 権限が必須・自動か(作った App では read のみ) | D6 |
| U7 | App の id が画面のどこに出るか。installation の id が設定頁の URL に出るか | §2 |
| U8 | 「Homepage URL」が必須か | §1 |
| U9 | 「Evaluate」の状態が個人アカウントで使えるか | §4-2 |
| U10 | 落とした秘密鍵を GitHub から再び落とせるか(書かれていない=落とせぬ前提) | §3 |
| U11 | GitHub App をコードオーナーにできるか(使わぬ) | §5 |

## 出典の一覧

読んだ日: 2026-12-02。いずれも docs.github.com(英語)。

| 記号 | URL |
| --- | --- |
| S1 | https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app |
| S2 | https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app |
| S3 | https://docs.github.com/en/apps/using-github-apps/installing-your-own-github-app |
| S4 | https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/authenticating-as-a-github-app-installation(installation の id・App の id・HTTPS の git・有効期限 1 時間。トークンの発行の頁 https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-an-installation-access-token-for-a-github-app にも同旨) |
| S5 | https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/managing-private-keys-for-github-apps |
| S6 | https://docs.github.com/en/apps/using-github-apps/reviewing-and-modifying-installed-github-apps |
| S7 | https://docs.github.com/en/apps/maintaining-github-apps/deleting-a-github-app |
| S8 | https://docs.github.com/en/apps/maintaining-github-apps/modifying-a-github-app-registration |
| S9 | https://docs.github.com/en/rest/apps/apps |
| S10 | https://docs.github.com/en/rest/authentication/permissions-required-for-github-apps(長く、権限の見出しの確認と対応の行は要約経由) |
| S11 | https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-json-web-token-jwt-for-a-github-app |
| S12 | https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository |
| S13 | https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets |
| S14 | https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets |
| S15 | https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/managing-rulesets-for-a-repository |
| S16 | https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/troubleshooting-rules |
| S17 | https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks |
| S19 | https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners |
| S20 | https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches |
| S21 | https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/reviewing-changes-in-pull-requests/approving-a-pull-request-with-required-reviews |
| S22 | https://docs.github.com/en/get-started/learning-about-github/githubs-plans |
| S23 | https://docs.github.com/en/billing/managing-billing-for-your-products/about-billing-for-github-actions |

注: 読んだのは頁の本文を取り出した結果で、長い頁の一部(S10)は要約経由。引用は短く切ってある。画面の字と食い違う時は画面の字を優先し、将軍に知らせよ。

## 各手順の主な文言と出典の対応

| 手順 | 主な文言(公式) | 出典 |
| --- | --- | --- |
| §1-1 入口 | 「For an app owned by a personal account, click Settings」 | S1 |
| §1-4 Webhook | 「if you do not want your app to receive webhook events, deselect Active」 | S1 |
| §1-5 権限の選び方 | 「Read-only, Read & write, or No access」「select the minimum permissions required」 | S1・S2 |
| §1-6 インストール先 | 「Only on this account」「can only be installed on the account that created it」 | S1・S3 |
| §1-8 権限の変更 | 「prompted to approve the new permissions」「continue to use the old permissions」 | S2・S8 |
| §2 導入 | 「Only select repositories」「at least read-only access to all public repositories」 | S3 |
| §2 App の id | 「find the app ID on the settings page for your app」 | S4 |
| §2 installation の id | 「use the REST API to find the ID for an installation」 | S4・S9 |
| §3 鍵の作成・保管 | 「PKCS#1 RSAPrivateKey」「GitHub only stores the public portion」 | S5 |
| §3 鍵の入れ替え | 「up to 25 private keys」「regenerate a new key before you can delete the existing key」 | S5 |
| §3 指紋 | 鍵の指紋(SHA-256)を openssl で比べる手順 | S5 |
| §4 規則の名 | 「Restrict deletions」「Block force pushes」「Require a pull request before merging」 | S13 |
| §4 迂回 | 「Repository admins … GitHub Apps」「Always allow」「For pull requests only」 | S12 |
| §4 在らぬ名 | 「completed successfully … during the past seven days」「Waiting for status to be reported」 | S17 |
| §4 チェックの名 | 「The name format is `<job name>`」 | S16 |
| §4 同名 | 「both must pass when that name is required」 | S17 |
| §5 置き場・書式 | 「.github/, root, or docs/」「the last matching pattern takes the most precedence」 | S19 |
| §5 write 権限 | 「explicit write access to the repository」 | S19 |
| §5 コードオーナー承認 | 「any pull request that modifies content with a code owner must be approved by that code owner」 | S13・S20 |
| §5 自己承認 | 「Pull request authors cannot approve their own pull requests.」 | S21 |
| §6 プラン | Pro: 「Protected branches」「Code owners」「Required pull request reviewers」(private の repo。将来 private の製品を載せる時の根拠) | S22 |
| §7 停止・解除 | 「Suspend」「Uninstall」 | S6 |
| §7 App の削除 | 「Advanced」「Delete GitHub App」「uninstalled from all accounts」 | S7 |
| §7 ルールセット | 「Disabled」「Delete ruleset」 | S12・S15 |
