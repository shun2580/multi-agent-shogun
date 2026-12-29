# 製品を足す手順(正本)

- 作成: 2026-12-05(`docs/factory/add-product.md` の 2026-12-02 の版を取り込み、雛形の dir から写す形と守りの既定を足した)
- 対象: ファクトリーに 2 つ目以降の製品リポジトリを足す。設計は `docs/factory-design.md` の「決定済み」の「製品の追加(段階9)」と「製品の雛形の守りの既定」
- 方針: 流れは「殿が空の repo を作る → 将軍が雛形を写して製品に合わせる → 殿が main を push → 殿が App の導入先(画面)→ 殿が設定とルールセット(端末の script)と sudo 1 行(この 2 つはどちらが先でもよい)」。Organization のルールセット(有料)は使わない。App を全リポジトリに入れる形は採らない
- 雛形の前提は**公開リポジトリ**(扱う製品は当面公開のみ。2026-12-04 の決め)。作業の枝も公開になるため、push 前の秘匿値・内部語の関門は必須。非公開の製品は要る時に別に決める(殿の判断の 2)
- 確かめの度合い: この手順を、新しい製品で通しで打ったことはない。手元で試した命令と、試していない命令は、末尾の「未確認」に分けて書いた
- この本は製品へ写さない。写すのは `repo/` の下だけ([README.md](README.md))
- 「6 つ」の欄の数字は「殿の判断を仰ぐ 6 つ」の番号

## 流れ(誰が何を打つか)

| 順 | 誰 | 打つ物 | 6 つ | 節 |
| --- | --- | --- | --- | --- |
| 0 | 殿 | 決める(何を作るか・製品の id・repo の名・公開) | 5・1 | 0 |
| 1-1・1-2 | 殿 | 画面で空の repo を作る。手元に clone する | 2・6 | 1 |
| 1-3〜1-5 | 将軍(陣) | 登録簿に足す。雛形を写して製品に合わせ、commit する。関門が見ることを確かめる | ― | 1 |
| 1-6 | 殿 | main を push する(main への push は殿の鍵) | 6 | 1 |
| 2 | 殿(script と打つ行は陣が用意。画面の Claude は読みと助言だけ) | 書き手の App と審の App の導入先に repo を足す。画面の設定を入れて見る。ルールセットを JSON から読み込む。ラベルを作る | 6 | 2 |
| 3 | 殿 | `sudo bash scripts/factory/setup-key-boundary.sh --add-project <id>` の 1 行 | 6 | 3 |
| 4 | 殿と将軍(陣) | 最後の確かめ(境界・関門・初の PR・検査が実に落ちること・main への直の push) | 6 | 4 |
| 5 | (App に 1 度だけ。製品ごとではない) | App の Workflows の権限(2026-12-07 に付与済み。確かめと手順は経緯) | 3(済)・6 | 5 |

エージェントは `sudo` を打たず、画面を操作せず、`main` への push をしない。

既に中身のある repo を載せる時は、1-1・1-2・1-6 を使わず、順が変わる([1-7](#1-7-中身のある-repo-に入れる))。

### 殿へ渡す push の行を作る時の定め(殿の命 2026-12-06・座り B ②)

殿の端末で打つ push の行(この手順の 1-6・4-4 や、試しの枝の push)を作る時は、**どの checkout から・どの remote で・実の push 先がどこで・どの鍵(殿の鍵か App か)で出るか**を、行を作る時に確かめ、確かめた字を行に添えて渡す。

- 確かめ: `git -C <checkout> remote get-url --push --all <remote>` の出力(実の push 先)。その URL がどの鍵の道か(殿の鍵の道か、陣の App の HTTPS か)を、出力の隣に 1 行で書く
- **worktree を見落とさぬ**: worktree の `config.worktree` は pushurl を替える(`worktree.sh` が登録簿の HTTPS を pushurl に入れる)。その worktree の `origin` は、fetch の URL が殿の鍵の形でも、push は App の HTTPS で出る。上の出力は、渡す行を打つ checkout で取る
- repo の側に `pushurl`(殿の鍵の道)を持つ製品でも、worktree の push 先は `worktree.sh` が登録簿の HTTPS の 1 つに替える(本体の checkout の push 先は変わらぬ)
- 契約を作り直す時、同じ issue の未マージの古い ctr の枝が `create` を塞ぐなら `worktree.sh retire <project_id> <issue番号>` で `archive-<元の名>` へ改名して退かす(消さぬ)。その枝の worktree がまだ在れば retire は止まる=**`remove` の後に `retire` の順**で打つ
- 殿の鍵で押す行は、remote の名でなく**殿の鍵の道の URL を名指し**し、checkout は**本体(worktree でない)**から押す。本体の `origin` の push 先を確かめた字を添えて、名で押す時も同じにする
- 確かめられぬ時は行を渡さず、将軍に知らせる。以下の例の `lord` も、渡す前にこの確かめを当てる

## 置き換えの印の一覧

写した後、**初の main の push(1-6)の前に**、次の印をすべて埋める。

| 印 | 在る file | 埋める値 | 残した時 |
| --- | --- | --- | --- |
| `@OWNER` | `.github/CODEOWNERS` | 持ち主(殿)の GitHub のログイン名に `@` を付けた物 | 持ち主の行が効かず、守りの file が承認なしで通る。`GET …/codeowners/errors` に出る見込み(推測) |
| `<殿の鍵の host の別名>` | この手順書の 1-2・4-4 の命令(写す file の中ではない) | 殿の ssh の設定にある、殿の鍵で github.com へつなぐ host の別名 | 置き換えずに打てば clone・fetch・push が接続で落ちる(`<` は shell の構文の誤りで先に止まる) |
| `PRODUCT_NAME` | `docs/review-checklist.md` | 製品の名 | 審が製品の節を読み違える |
| `TODO(product)` | `docs/review-checklist.md` | 製品の約束(P1〜)・OWASP の 10 行の「この製品で見る所」・依存の節 | 当たる変更の判定は「判断できず」(観点表の字)。埋まらぬまま初の PR を出さぬ |
| `# product:` の注記が指す値 | `.github/workflows/ci.yml`・`security.yml`・`dependabot.yml`・`scripts/ci/*.sh` | 試験の命令(`test.sh`。結果は JUnit XML で `test-results/` へ書く)・走査の規則の dir(`scan-code.sh` の `RULE_DIRS`)・Semgrep が読まぬ拡張子の code の名(同じ script の `UNREAD_CODE`・`LOWERCASE_ONLY_CODE`。使う言語に合わせる。空なら何も検べぬ)・build する image の表(`scan-images.sh` の `BUILDS`)と、registry から image を取る repo では `REQUIRE_REGISTRY_IMAGE=1`(pin の検査が image を 1 つも挙げねば走査が落ちる)・手元で build する image の名の頭(`check-image-pins.sh`)・npm の workspace の dir(`audit-dependencies.sh`)・使う ecosystem(`dependabot.yml`) | `test.sh` と `scan-code.sh` は埋めるまで落ちる(空の `ci`・`security` を通さぬ)。`BUILDS` に無い Dockerfile は走査が落とす。`dependabot.yml` の埋め忘れは落ちぬ(版の更新の PR が来ぬだけ) |

`# product:` は注記の目印ゆえ、埋めた後に残ってよい。値そのものを読んで確かめる。

## 0. 始める前に決める

| 決める物 | 縛り |
| --- | --- |
| 何を作るか | 殿が決める(6 つの 5) |
| 製品の id | 英数字で始め、英数字と `.` `_` `-` だけ。64 字まで(`scripts/factory/issue-token` の `PROJECT_ID_RE`)。審の頼みは小文字だけを受けるため(`docs/factory/reviewer-interface.md` の 2-1)、小文字にする |
| repo の名 | **手元の置き場の末尾の名と同じにする。** push の止めの hook は、worktree の置き場の名と remote の URL の末尾 `<名>.git` が一致する時だけ通す |
| 公開 | 公開で作る。公開は戻せぬ(6 つの 1)。名・説明・履歴に本名や勤め先が分かる物を入れぬ(6 つの 4) |
| ライセンス | 将軍が推しを決めて記す(割れれば殿へ) |

始める前の前提(どれかが欠ければ始めぬ):

- 審の据え付けと切り替えが `docs/factory/setup-reviewer.md` の L5 まで済んでいること(`mandate/decisions_journal.md` の記録で見る)。このルールセットの `ai-review` と `ci-attest` の出し手は審の App(6052903)で、他の身は満たせぬ
- 本陣の雛形が commit 済みであること。`git status --short templates/factory-product` が空

以下の命令の `ID`・`REPO`・`OWNER` は、実の値に替えてから打つ。

## 1. 用意

### 1-1. 空の repo を作る(殿の手番・画面)

1. GitHub の「New repository」で、持ち主に殿のアカウント、repo の名、「Public」を選ぶ
2. 「Add a README file」・`.gitignore`・license は選ばず、空で作る(中身は 1-4 で将軍が揃える)

画面の Template repository は使わない。雛形の正本は本陣の `templates/factory-product/repo/` の 1 か所。

### 1-2. 手元に置く(殿の手番・端末)

殿の鍵の remote は `lord`、エージェントが使う `origin` は登録簿と同じ HTTPS の URL にする。

```bash
OWNER=<持ち主の GitHub のログイン名>              # 実の値に替える
REPO=my-product                                   # 実の repo の名に替える
git clone "git@<殿の鍵の host の別名>:$OWNER/$REPO.git" "$HOME/projects/$REPO"
git -C "$HOME/projects/$REPO" symbolic-ref HEAD refs/heads/main              # 空の repo の既定の枝を main に
git -C "$HOME/projects/$REPO" remote rename origin lord
git -C "$HOME/projects/$REPO" remote add origin "https://github.com/$OWNER/$REPO.git"
git -C "$HOME/projects/$REPO" remote get-url --push origin    # 上の HTTPS の URL がそのまま出ること
git -C "$HOME/projects/$REPO" config --get core.hooksPath     # 全リポジトリ共通の hook の置き場が出ること
```

- 最後の行の期待は `~/.config/git/hooks`(を展開した路)。repo の側で別の置き場に上書きされていると、内部語の関門が呼ばれない
- `origin` の URL が別の字(ssh の形など)で出たら、push の止めの hook が通さない。直してから進む

### 1-3. 登録簿に足す(将軍)

`config/projects.yaml` の `projects:` の下に、次の形で足す。**main を push する(1-6)より前に足す。** 内部語の関門は、登録簿に `factory: true` か `leak_scan: true` で載った repo の push だけを検めるため。

```yaml
  - id: my-product
    name: "製品の名"
    path: "<手元の置き場の絶対路>"
    priority: medium
    status: active
    factory: true
    remote: "https://github.com/shun2580/my-product.git"
    default_branch: main
    approver: "shun2580"                       # 契約の approved が有効になるログイン名(殿)
    app_login: "shun2580-factory-bot[bot]"     # 書き手の App のログイン名。審と ai-review が PR の作成者と照らす
    schedule_read_at: "13:30"                  # 任意。毎日の走り(security.yml の cron)を読む刻(日本時間・引用符つき)
    # main_flow_check: "none 2026-12-25 0123abcd"  # 読んだ commit ができた後に足す(下の「主な流れの値を書く」)。最初の契約の起票の前に要る
```

- `factory: true` は引用符なしで書く。字下げは例のとおり(発行の script と審の道具は決まった形だけを読む)
- `remote` は `https://github.com/<owner>/<repo>.git` の形。`.git` まで書き、1-2 の `origin` と一字一句そろえる
- `path` の末尾の名は repo の名と同じ
- 持ち主の作業木が `path` と別に在る時(陣が別の clone を使う時)は、その作業木も `id`・`name`・`path`・`status`・`leak_scan: true` だけの行として同じ保存で足し、1-5 を両方の置き場に打つ(足さぬと持ち主の作業木からの push が関門の外になる)
- `approver` が無いと `assign-contract` が、`app_login` が無いと審の起こしが止まる
- `schedule_read_at` は毎日の走りを読む刻(日本時間の `"HH:MM"`・**引用符を付ける**。付けぬと YAML が数に読む)。**cron の刻(日本時間)+ 60 分より後**に置く(雛形の cron `23 3 * * *` は 12:23 JST ゆえ `"13:30"` など)。欄が無ければ毎朝 07:30 に読む。cron と食い違うと `schedule-watch` が殿へ `unreadable` で知らせる。詳細は `docs/factory/schedule-daily.md`

足した後、鍵を持つ側と同じ読み方で確かめる(何も変えない。鍵もトークンも使わない)。

```bash
cd "$HOME/projects/multi-agent-shogun"
ID=my-product                                     # 実の id に替える
python3 -I - scripts/factory/issue-token config/projects.yaml "$ID" <<'PY'
import importlib.util, sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
loader = SourceFileLoader("issue_token", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("issue_token", loader))
loader.exec_module(m)
try:
    print("OK %s/%s" % m.find_project(m.load_registry(sys.argv[2]), sys.argv[3]))
except m.Fail as e:
    sys.exit("NG %s" % e)
PY
python3 -I -c 'import sys, yaml; p = [x for x in yaml.safe_load(open("config/projects.yaml"))["projects"] if x.get("id") == sys.argv[1]]; print(len(p), p[0].get("approver"), p[0].get("app_login"))' "$ID"
```

- 合格の印: `OK <owner>/<repo>` の 1 行と、`1 <approver> <app_login>` の 1 行(`None` が出ないこと)

#### 登録簿の後の手(将軍)

| 手 | いつ | 中身 |
| --- | --- | --- |
| `context/<id>.md` を作る(在れば改める) | 登録簿に足した時 | 型は `context/README.md`。push と承認の扱い・main への反映で公開(配備)されるか・名と公開の扱い・**主な流れを 1 文**(主な流れのテストの対象。1-4) |
| 主な流れの値を書く(下の節) | 読んだ commit ができた後(新しい repo は 1-4 の commit の後)、**最初の契約の起票の前**。中身のある repo は 1-7 の順 b | 台帳の `main_flow_check` の 1 行と、`config/main_flow_evidence.yaml` の項 |
| `schedule_expected: true` を足す | **`security.yml` が main に入った後**(新しい repo は 1-6 の後・中身のある repo は雛形の PR のマージの後) | 引用符なし。毎日の走りの `schedule` だけを消す変更を `schedule-watch` が知らせる |
| ダークの可否 | 無人のマージをさせる時だけ | 欄は登録簿でなく `scripts/factory/dark-rules.yaml` の `product_traits`(`deploy_on_merge`・`required_checks_run_tests`)と `products`。**どちらかに書かねばダークにならぬ**。可は `deploy_on_merge: false` かつ `required_checks_run_tests: true` の組だけ。足すのは 6 つの 3 |

- 登録簿に足してから、`security.yml` が main に届き 3 の 1 行が済むまで、`schedule-watch` はこの製品を読めず、殿へ知らせ(`unreadable`)が出る。読む刻を跨がず通すか、知らせが出ると先に断る
- 登録簿に足した後、3 の 1 行の前に `setup-reviewer.sh` の据え付けを打たぬ(まだ許していない製品があると止まる。code の読みで、実走はしていない)

#### 主な流れの値を書く(将軍)

製品ごとに、主な流れを何で確かめるかを「自動(`auto`)・手(`manual`)・無し(`none`)」で持つ。値の決め方・古び・根拠の書き方の正本は本陣の `docs/factory-design.md` の「主な流れの確かめ方」。欄と根拠が無い製品は、`file-contract` が新しい契約の起票を拒む。

1. 主な流れを 1 文で書く。製品の使う人が最初にやる事の入り口から結果まで(1-4)。`context/<id>.md` の「主な流れ」と同じ字にする
2. `config/main_flow_evidence.yaml` の `products:` の下に項を足し、本陣で commit する(この file は git で追う)。新しい製品はテストも手順も無いゆえ `none` で始める
3. `config/projects.yaml` の製品の項に `main_flow_check` の 1 行を足す。値・日・commit の頭 8 字は、根拠の `value`・`read_at`・`commit` と揃える(食い違うと「読めぬ」で拒まれる)

```yaml
  my-product:                                   # config/main_flow_evidence.yaml の products: の下
    value: none
    read_at: "2026-12-25"                       # 読んだ日(date +%F)
    commit: "0123456789abcdef0123456789abcdef01234567"   # git -C "$D" rev-parse HEAD の 40 字
    flow: "使う人の入り口から結果までを 1 文で"
    watch: []                                   # none は見る file が無い
    reason: "まだ機能が無く、テストも手順も無い"
```

```yaml
    main_flow_check: "none 2026-12-25 01234567" # config/projects.yaml の製品の項。commit は上の 40 字の頭 8 字
```

- 合格の印: `python3 scripts/factory/main_flow.py <id>`(本陣の repo の根で打つ)が、書いた値(`none` 等)の 1 行を出す。`missing`・`unreadable` は直す
- 3 の 1 行(殿の `sudo`)より前に書けば、登録簿の写しに一緒に入る。後で値を替えると写しと違うと出るので、殿の `sudo` の行で写しを合わせる
- 値を上げる時は、根拠を足してから台帳の 1 行を替える。`manual` は `procedure`(手順の file と節・何を打ち何が出れば良いか)を書く。`auto` は、主な流れのテストが入った後、使い捨ての写しをわざと壊してそのテストが落ちる事を確かめ、`tests` と `breaks`(壊した中身・落ちたテスト・落ちた行)を書く。記録が無ければ `auto` にしない

### 1-4. 雛形を写し、製品に合わせて commit する(将軍)

#### 写す

commit 済みの雛形だけを写す(作業木の追われぬ file は入らない)。空の repo に写す。**既に中身のある repo の main の作業木にはこの命令を当てない**(同じ路の file を上書きする。入れ方は 1-7)。

```bash
BASE="$HOME/projects/multi-agent-shogun"
D="$HOME/projects/my-product"                     # 実の置き場に替える
git -C "$D" ls-files | wc -l                      # 0 であること
git -C "$BASE" archive HEAD:templates/factory-product/repo | tar -x -C "$D"
git -C "$BASE" log -1 --format=%H -- templates/factory-product/repo    # どの版を写したかを控える
```

雛形に無い物(README・`.gitignore`・LICENSE・製品の code)は将軍が揃える。README には下の「README の開示の節」を入れる。

写す時に開いている契約があれば、その `verify: command` の基準へ `run:`(か `rerun: false` と `rerun_reason:`)を足し、承認を付け直す(足さぬと `ci` の job `verify` が落ちる)。

#### 試験の件数の検査と、初めの PR の煙試験・主な流れの 1 本

雛形の `ci` は、試験が実際に走ったことを機械で見る(`scripts/ci/check-test-count.sh`。詳しくは写した先の `.github/workflows/README.md` の「What the `ci` job checks about the tests」)。

- `scripts/ci/test.sh` は、試験の結果を JUnit XML で `test-results/` へ書く(先に `mkdir -p test-results`)。`test-results/` は製品の `.gitignore` に入れる。検査は、`test-results/` の下に git が追う file が 1 つでも在れば(誤って commit した XML は新しい clone でも数えられ、試験が走らずとも件数を満たし得るゆえ)落とす
- 検査は、skip を除いた試験の数を XML から数え、**1 件以上**を求める。あわせて、**head の試験に飛ばしが 1 つでもあれば落とす**(PR でも main への push でも。base の commit の飛ばしは数えるだけで落とさぬ)。`<skipped>` を持つ testcase(PHPUnit の incomplete・pytest の xfail・`node --test` の todo もこの形)と、`setUpBeforeClass()` で class ごと飛ばした PHPUnit の形(`.php` の file の suite で、`class` が suite の名と同じ testcase が下に無い物。後の class の suite が中へ入れ子になることがある)が当たる。CI で走らせられぬ試験は、試験の中で飛ばさず、`test.sh` の側で走らせる物から外す(`scripts/ci/` は code owner の確認が要る)。**既にある製品へ写す時は、先にその製品の main の飛ばしが 0 であることを確かめる**。PR では base の commit の `test.sh` も別の checkout で走らせて数え、head の数が base より少なければ落ちる。base に `scripts/ci/test.sh` が無い・結果を書かぬ時(初めの PR)は、1 件以上だけを求める
- したがって、**製品の code を入れる初めの PR には、実際に走る煙試験を 1 本以上入れる**。入れずに出すと `ci` が「no test was executed」か「no result」で赤になる(検査が 0 件を機械で縛る)。煙試験は、製品の最も小さな入口(起動・主な関数の 1 呼び・設定の読み込み等)を 1 つ呼ぶ物でよい。skip した試験は数えず、1 つでも在れば落ちる
- **最初に動く機能の契約には、主な流れを通すテストを 1 本入れる。** 煙試験(起動などの軽い 1 本)はここまで広げる。「主な流れ」は、製品の使う人が最初にやる事の入り口から結果まで(例: 予約を作って、公開して、取る)を、登録の時に 1 文で書く(置き場は `context/<id>.md`。1-3 の「登録簿の後の手」)。そのテストは `scripts/ci/test.sh` が走らせ、飛ばさぬ。通る場面に加え、製品が断るべき場面も含める(決まりは本陣の `docs/factory-design.md` の「主な流れの確かめ方」の「主な流れのテストには、断られる場面を含める」)。初めの PR に機能がまだ無ければ煙試験で通し、主な流れの 1 本は最初に動く機能の契約で足す。その 1 本が main に入ったら、壊して落とす確かめをして値を `auto` に上げる(1-3 の「主な流れの値を書く」)
- 契約の書式の正本は本陣の `docs/factory-design.md` の「契約(issue)の書式」。各基準に `tests:` か `no_test_reason:` のどちらか一方を置き、`tests:` の基準には落ちる事の証し(`fails before the fix` か `fails when broken` の字を含む `evidence:` の項)を添える。`file-contract` が呼ぶ lint が欠けを拒む。作成済みの契約と開いた PR は落ちぬ
- 試験の道具を決めた後、その道具が JUnit XML を書く旗を `test.sh` に入れる。道具ごとの旗と、試験が 0 件の時の出力の違いは、写した先の `.github/workflows/README.md` の表
- この検査は PR の時間を、試験の時間のおよそ 2 倍にする(head と base の両方で走る)。`ci` の job の timeout は 40 分

#### CODEOWNERS

```bash
cd "$HOME/projects/my-product"                    # 実の置き場に替える
sed -i -E -e '/^# Replace every "@OWNER"/d' -e 's/@OWNER$/@shun2580/' .github/CODEOWNERS
grep -c '@OWNER' .github/CODEOWNERS               # 0 であること
```

- 依存と image の定義の行は、雛形の時点で効いている。使わぬ言語の行は残す(当たる file が無ければ何もしない)。**行を消す・持ち主を外すのは 6 つの 3**
- 後ろの行で持ち主を外したり替えたりせぬ(最後に当たる行が勝つ)
- 秘匿値や資格情報を扱う製品のコードの路は、「Product code that handles secrets」の下に足す

**全ての PR に承認を要する製品**(main への反映がそのまま公開になる製品など)は、最初の規則の行(`/.github/` の行より前)に `*  @<approver>` を足す。

- 雛形のルールセットは「必要な承認の数 0 + コードオーナーの承認必須」ゆえ、この行が無いと、持ち主の無い file だけを変える PR は承認なしで通る。ルールセットの JSON は変えぬ
- 後ろの行の持ち主も同じにする(最後に当たる行が勝つ)
- 確かめ: `awk '!/^[[:space:]]*(#|$)/{print; exit}' .github/CODEOWNERS` が `*  @<approver>` の行を出すこと
- この行があると、下の持ち主の漏れの照らしは何も出さない(全 file に持ち主がある)
- README の開示の節と、4-3 の期待もこの形に合わせる

依存と image の定義に、持ち主の行が漏れておらぬことを確かめる(file を `git add` した後に打つ)。

```bash
cd "$HOME/projects/my-product"                    # 実の置き場に替える
DEF='(^|/)(composer\.(json|lock)|package(-lock)?\.json|npm-shrinkwrap\.json|pnpm-(lock|workspace)\.yaml|yarn\.lock|go\.(mod|sum|work|work\.sum)|pyproject\.toml|requirements[^/]*\.txt|(uv|poetry)\.lock|[^/]*(Dockerfile|Containerfile)[^/]*|[^/]*(compose|override)[^/]*\.ya?ml)$'
OWNED="$(git rev-parse --git-path owned.patterns)"          # worktree では .git が file ゆえ、git に路を聞く
awk '!/^[[:space:]]*(#|$)/{print $1}' .github/CODEOWNERS > "$OWNED"
comm -23 <( { git ls-files | grep -E "$DEF"; git grep -l '^services:' -- '*.yml' '*.yaml'; bash scripts/ci/check-image-pins.sh --dockerfiles; } | sort -u) \
         <(git ls-files --cached --ignored --exclude-from="$OWNED" | sort)
```

- 合格の印: 何も出ないこと。出た路には CODEOWNERS の行を足す
- `git grep` の分は、名が自由な compose の file(中に `services:` を持つ YAML)を拾う。compose でない file が出たら、中を見て判じる
- 照らしは gitignore の読み方を借りる。GitHub の CODEOWNERS の読み方と同じであることは確かめていない。1-6 の後に `GET …/codeowners/errors` が空であることも見る(4-3)

#### 弱点の直しの自動マージ(任意。入れぬ製品は何もせぬ)

lock の版上げで弱点を直す PR のうち、製品に入らない部品だけを上げる物を、持ち主の 1 件ずつの承認なしでマージする仕組み。条件と手順の正本は本陣の `docs/factory/dependency-updates.md` の 7 節。**守りを緩めるので、入れるのは持ち主の決め(6 つの 3)があった範囲だけ。** 対象にできるのは、主な流れの値が `auto` で本番に出ず(`scripts/factory/dark-rules.yaml` の `product_traits` に行がある)、全 file に持ち主のいる形(CODEOWNERS の `*` の行)でない製品。製品ごとに自分で書く物は 3 つ: `.github/dependency-class.json`(下の 1・必須)と、`scripts/ci/audit-dependencies.sh` の 1 行 `DEVELOPMENT_NOT_FAILING`(下の 5)と `UNLOCKED_TEST_DATA`(下の 6)。後の 2 つは既定が空で、要らぬ製品は書かぬ。

1. **完成品の宣言** `.github/dependency-class.json` を書く(`.github/` は持ち主の路。読むのは main の側の物だけ)。無い・壊れている・image の digest が無い時は、全部持ち主へ回る。

   ```json
   {"schema":1,
    "products":{"composer":{"image":"composer:2@sha256:<digest>","files":["src","vendor"],"exclude":["vendor/bin/*","*/tests/*"]}},
    "locks":[
     {"lock":"composer.lock","ships":"prod"},
     {"lock":"tests/app/composer.lock","ships":"none"},
     {"lock":"go.mod","image":"golang:<version>-alpine@sha256:<digest>",
      "builds":[{"goos":"linux","goarch":"amd64","cgo":false,"tags":[],"packages":["./cmd/x"]}]},
     {"lock":"package-lock.json","image":"node:<version>-alpine@sha256:<digest>",
      "build":"npm run build","ship":["dist"],"server_runs":false,"build_id_file":null}]}
   ```

   - `ships`: `prod` は本番の部品だけが完成品に入る(開発用が候補)・`all` は全部入る(持ち主へ)・`none` はその lock の物は何も入らない
   - `files` と `exclude` は完成品を成す file(PHP の製品で要る)。`ship` は npm の配る出力の dir(build の前に消されるので、元の file を指さぬ)
   - npm の `build`・`ship`・`build_id_file` は、その lock のある dir からの相対の路で書く
   - Go は `cgo` が `false` の build だけを判じる。npm の server のコードが配った後に動く時は `server_runs: true`(持ち主へ)
2. **常の承認の契約**を [standing-approval.md](standing-approval.md) の字で起票し、持ち主が `approved` を付ける。3 より前に承認を乞わぬ(雛形の CI が入る前は、製品の CI がこの承認を普通の承認として読む)
3. 雛形の `ci.yml` の `dependency-class` と `ci` の照らし、`scripts/ci/dependency-class*`・`check-lock-only.sh`・`contract-of-pr.sh`・`--base` つきの監査・自己検査の `check-guards.sh`(mode は 100755)を入れ、**自動にする lock の CODEOWNERS の行だけ**を外す(`composer.json`・`package.json` の行は残す。Go は `go.mod` と `go.sum` の 2 行)。これは 1 本の契約にまとめ、持ち主の承認を経る。これが製品に入った時に既に開いている PR は、main を取り込むまで `ci` が赤になりうる(通す側には倒れない)

   **足した守りが正しく答える事は、この契約の基準 1 つで見る。** 審は製品の repo しか見えず、雛形の側の試験は証しにならない。`scripts/ci/check-guards.sh` を file の一覧と `scope.allow` に足し、次の基準と `evidence` の 1 項を書く(`<n>` はその契約の番号に替える。workflow はこの script を呼ばないので、走るのは契約の命令の打ち直しの時だけ)。

   ```yaml
     - id: C<n>
       rule: |-
         The new behaviours listed here have a case that fails without them. On a pull request, a finding of the image scan and an advisory of the audit fail the check only when the pull request adds them, also as the workflows run it; a finding that comes with a file added to what an image built here is built from counts as added. Without a base, those that were there before fail as well; in a lock file of DEVELOPMENT_NOT_FAILING, those of the packages that are not development only. In a Composer lock file that DEVELOPMENT_NOT_FAILING does not name, the audit also fails on an advisory added to a development package and on an abandoned or flagged package. The classifier gives verdict auto to a fix of a package that does not ship, and verdict owner to: a fix of a package that ships or that the build reads; a fix that changes the built product; a fix in a product that runs a script while it is installed; a fix that also raises a package that has no advisory and that the fixed ones do not require; a raise of a major version; an added package; a package rewritten without a new version; a changed source; an entry whose source or archive is not the one the registry gives; a change of another file; a lock file that .github/dependency-class.json does not declare; and an update whose audit leaves no report. When the base branch has the classifier and the script of the gate, the workflow runs those and not the ones of the pull request. A standing approval passes only with verdict auto, and the gate stops a contract whose standing contract was approved by somebody else than the owner, is labelled escalated or has other criteria. No case prints NOT OK; a case of a package manager that this product does not use is printed as skipped and counted. The verdicts of the classifier are tried with Composer only; its npm and Go scripts are not tried.
       verify: command
       tests:
         - "check-guards: image scan"
         - "check-guards: audit"
         - "check-guards: classifier"
         - "check-guards: standing gate"
       timeout_minutes: 5
       run: |
         bash scripts/ci/check-guards.sh
   ```

   ```yaml
     - "C<n>: fails when broken: for each of the four groups (image scan, audit, classifier, standing gate), the line that is broken in a throwaway copy, and the case of check-guards.sh that then prints NOT OK"
   ```

   - 製品に無い言語の例、`BUILDS` が空の製品の image の build の例、`DEVELOPMENT_NOT_FAILING` に Composer か npm の lock が無い製品のその例は `skipped:` と出て、末の行で数えられる。判定の `auto` と `owner` の例は Composer の分だけ(npm と Go の判定は `not tried:` と出る)。**打っていない事は `rule` と本文にそう書く**: `BUILDS` が空なら「a finding that comes with a file added …」の節を外す。`DEVELOPMENT_NOT_FAILING` が空なら「in a lock file of DEVELOPMENT_NOT_FAILING, those of …」の節と「that DEVELOPMENT_NOT_FAILING does not name」を外す。Composer の無い製品では「In a Composer lock file …」と「The classifier gives …」の 2 文を外し、「When the base branch has …」は関門の script だけの文にする。Go の製品は「head を監査できない PR は監査が落とす」の節を英語で足し、npm・Go の判定を自動にする製品では、その判定を試していないと本文に書く
   - 判定の `auto` は、読んだ file の時刻が残る file system でしか出ない。残らない所ではその例が `NOT OK`(訳を出す)になる。CI の打ち直しで赤なら、自動の判定がそこでは決して出ないという事なので、例を緩めず持ち主へ上げる
4. 言語の部品の版の更新(`dependabot.yml` の version updates)を止めるかは、本陣の文書の 1 節の定めに従う(安全の更新の有無を持ち主が確かめた製品から)
5. 試験だけが動かすアプリの lock の開発用の部品の弱点を赤にしたくない製品は、`scripts/ci/audit-dependencies.sh` の製品の 1 行 `DEVELOPMENT_NOT_FAILING=(…)` にその lock の路を並べる(既定は空)。書いた lock では、開発用だけの部品の弱点は検査を落とさない。一覧(`advisory-pairs:`)には出る
6. 試験のデータとして lock の無い `composer.json`・`package.json` を置く製品は、同じ script の製品の 1 行 `UNLOCKED_TEST_DATA=(…)` にその dir を並べる(既定は空)。名指した dir の下で、lock が横に無い物だけを監査から外す。ルート・`..`・頭の `/`・空・在らぬ dir・外す物が 1 つも無い dir は検査が落ちる
7. Go の監査の image は digest で固定しており、Dependabot は見ない。製品の Go の版と合わせ、月に 1 度の版の更新の見直しで `scripts/ci/dependency-class/go-advisories.sh` の固定を見る

#### workflow・検査の script・dependabot・例外の file

- `# product:` の注記を一覧にして順に埋める: `git grep -n '# product:' -- .github scripts/ci`
- 各 job と script の役と、埋め方は `.github/workflows/README.md`
- `.github/dependabot.yml` は、使う ecosystem の version updates を入れる(compose の file を持つ製品は `docker` と別に `docker-compose` の塊)。定義の file がルート以外にある時は `directory` を直す
- `.github/image-scan.openvex.json`(OpenVEX の文書)は **statement 0 のまま**写す(`author` の `OWNER` は持ち主に替える)。足すのは後の契約で、例外の追加は 6 つの 3。statement は `not_affected` だけを認め、`justification` と `impact_statement` が要り、`timestamp` から 90 日で CI が落ちる。`products` の `@id` は `pkg:oci/<名>@sha256:<64 桁の digest>`(`?repository_url=<registry>/<path>` は付けてよい)だけで、image の digest を名指す(版なし・tag・素の字は落ちる)。`subcomponents`・`aliases` は書けず(Grype が見ぬ・効く範囲は image の全 package)、`BUILDS` の image は digest が無いゆえ例外にできぬ(書き方は `.github/workflows/README.md`)
- `.github/code-scan-exceptions.json`(code の走査の例外)は **entry 0 のまま**写す。足すのは後の契約で、例外の追加は 6 つの 3(peak-sim の中身の例外は画面の Claude が判じる)。OpenVEX と同じ規律(`status` は `not_affected` だけ・`impact_statement` が要り・`timestamp` から 90 日で CI が落ちる)で、`justification` は code の指摘に意味を成す 3 つ(`vulnerable_code_not_in_execute_path`・`vulnerable_code_cannot_be_controlled_by_adversary`・`inline_mitigations_already_exist`)だけ。1 entry は 1 つの指摘(rule・path・指摘の行の字)を覆い、file 全体・rule 全体は書けぬ。毎日の走りと手動の走りは木の全体を、tests/ も含めて読むので、**初めて走らせると既存の code の指摘が一度に出る**(tests/ の中の物も)。その数を先に数え、entry を書くか code を直すかを決めてから main に入れる。`nosemgrep` の注記・`.semgrepignore`・submodule・Semgrep が読まぬ拡張子の追跡 file・構文が通らぬ file は、素通りの道として落ちる(構文は指摘として数え、entry で覆える)
- `.github/code-scan-debt.json`(code の走査の**既知の負債**)は **`limit` 0・`debts` 空のまま**写す。1 件ずつ実の訳が書けぬ指摘を、同じ文の訳で量産して例外に入れるのは偽りの例外になる。訳が書けぬ物はこの別の file で持つ(例外と負債は混ぜず、同じ指摘が両方にあれば落ちる)。束は `version`・`limit`・`timestamp`・`debts`(各件は `rule`・`path`・`code` だけで、訳の欄は無い)。定めは 5 つ: (1) `limit` は常に負債の実の数と同じ(超えれば落ち、下回っても落ちる=払った分は戻せぬ) (2) 同じ rule の新しい場所・同じ字の 2 つ目は負債に数えず落ちる・何にも当たらぬ負債は毎日の走りで落ちる(消して `limit` を下げる) (3) 束は `timestamp` から 90 日で落ちる・残り 14 日(約 75 日目)から警告で、そこが束を読み直す時。空の束は切れぬ (4) PR と push では base の commit の負債と比べ、`limit` が上がる・新しい負債が入る・`limit` を下げずに `timestamp` を新しくする、は落ちる(負債は下がる一方で、払った変更だけが時を買う)。base に file が無い時は新しい束として比べぬ=初めて走査を製品に入れる時の 1 度だけ・持ち主が読む (5) **減らす契約を 1 本起こす**: 負債を初めて書く時に、払う契約(指摘の一部でもよい)を起こし、警告のたびにまた 1 本起こして `limit` 0 まで続ける。払う契約は code を直し、負債を消し、`limit` を下げるのを 1 変更でやる。足すのは 6 つの 3 に当たる(`limit` を上げる・件を足す)ゆえ、peak-sim の中身の負債は画面の Claude が判じる。初めて走査を入れる変更の説明に、**黙らせた件数と訳の内訳**を書く: `bash scripts/ci/check-code-exceptions.sh` の最後の 1 行(`silenced: excepted with a reason N (語ごとの数); known debt M (limit M, until 日付)`)をそのまま貼る(書き方は `.github/workflows/README.md`)
- 毎日の走りの赤は、PR の check ではないので誰も見ぬ。本陣が毎朝 Actions の API を GET で読み、赤なら殿へ ntfy する(仕組みは本陣の側)。そうした読み手の無い製品は、workflow 自身の通知を見張る(`.github/workflows/README.md`)
- Semgrep の image の版を上げる時は、e2e(tests/ を読むこと・植えた素通りが落ちること)をやり直す。`--x-ignore-semgrepignore-files` は Semgrep の内部の旗で、版で変わりうる(書き方は `.github/workflows/README.md` の Notes)
- lock file は追跡する。image は `name:tag@sha256:<digest>` で固定する
- 雛形に監査の無い言語の定義を置くと、依存の監査は落ちる作り。監査を `scripts/ci/` に足してから入れる
- 雛形の監査は Composer・npm・Go(govulncheck)。ほかの言語の監査を自分で足す時も、同じ `--base=<commit>` の形にする(渡された時は土台に無い弱点だけで落とす・渡されぬ時と空の時は 1 つで落とす・片方でも調べられねば落とす)
- workflow の `secrets.` の参照を足さぬ(repository secrets は 0)

#### 観点表

`docs/review-checklist.md` の「Rules of this product」を将軍が埋める。**「Common rules」は字を変えぬ**(正本は雛形。項目を外す・緩めるのは 6 つの 3)。当たらぬ OWASP の分類は消さず、訳と「当たる変更が来て規則が無ければ cannot decide」を書く。

```bash
cd "$HOME/projects/my-product"                    # 実の置き場に替える
BASE="$HOME/projects/multi-agent-shogun"
grep -nE 'TODO\(product\)|PRODUCT_NAME' docs/review-checklist.md      # 何も出ないこと
sec() { sed -n '/^## Common rules$/,/^## Rules of this product$/p'; }
diff <(git -C "$BASE" show HEAD:templates/factory-product/repo/docs/review-checklist.md | sec) <(sec < docs/review-checklist.md)   # 何も出ないこと
```

最後の 1 行は、共通の節のずれを見る手でもある(ずれを自動で見る道具は未作成)。

**A06 の行(契約の命令を CI で打ち直す `verify`)**: 雛形の製品の節の A06 の行は、`verify` の job を受ける CI の文(7 つの条件・網は限りに数えぬ旨・名指し外は `cannot decide`)を既に書いてある。残る `TODO(product)` はこの製品が自ら走らせる物・開く接続・消す物の分だけで、CI の文は消さず替えぬ。新しい製品を雛形から起こす時は、この行が初めから入っておる。

**既にある製品へ、契約の命令を CI で打ち直す仕組み(`verify`・`contract` の job と `scripts/ci/contract-of-pr.sh`・`rerun-verify.sh`)を後から写す時の順**(置き場をここにした訳: 写す人が通るのは、観点表の行を埋めるこの節であり、1-7 は雛形を初めて入れる順のため):

1. **写しの契約より前に**、その製品の観点表の A06 の行へ上の CI の文を入れる契約を立て、承認とマージで main へ入れる。審は PR の base の観点表しか読まぬ(`docs/factory/reviewer-interface.md` §3-3 の `read_file`。head の版を読む口は無い)ため、写しの PR の中で行を足しても、その PR の審は古い行で判じ、「規則が無ければ `cannot decide`」になって `ai-review` が failure のまま、マージできぬ。審の書きの回数には上限があり(契約ごとに 4 回)、止まった審の書きは捨てになる。
2. その行は、共通の節を 1 字も替えぬ形で入れる(上の `sec` の比べが空であること)。入れる文は雛形の行から取り、製品の字(行の頭の `TODO(product)` の所)だけを製品の物に替える。
3. 写しの PR を開いた後に main が進んだら、取り込みの push の後に、PR の `base.sha` が新しい main の sha になったかを GET で確かめる。**古いままなら `request-review` を呼ばず、止めて上げる**(head の push だけでは `base.sha` は進まぬ。実測: 取り込まぬ push の後も古い main のままだった。審の `base_sha` は `base.sha` から取るため、古ければ審は古い観点表を読む)。

```bash
gh-factory <id> api repos/<owner>/<repo>/pulls/<番号> | python3 -c 'import json,sys; print(json.load(sys.stdin)["base"]["sha"])'   # 新しい main の sha と同じであること
```

**登録簿の image を持つ製品の点検**: registry から image を取る製品(Dockerfile の `FROM`・compose の `image:` が registry の image を指す)は、`scripts/ci/scan-images.sh` の `REQUIRE_REGISTRY_IMAGE` を **1** にし、観点表の「Dependencies in this product」にそれを書く(1 なら pin の検査が image を 1 つも挙げぬ時に走査が落ちる。0 のままだと、検査が空を読んでも走査が通る)。

```bash
grep -nE '^REQUIRE_REGISTRY_IMAGE=' scripts/ci/scan-images.sh      # registry の image を持つなら =1 であること
grep -nE 'REQUIRE_REGISTRY_IMAGE' docs/review-checklist.md          # 観点表に書いてあること
```

#### README の開示の節

次を元に、**この製品で本当のことだけを残して**書く。

```markdown
## AI-assisted development

This project is developed with AI agents (<tools and models>).

- Code, tests and documentation are written by AI agents.
- Code review is done by an AI reviewer working in a context separate from the author's.
- A human maintainer approves the acceptance criteria of each piece of work before it starts.
- The maintainer does not read the code as a rule: acceptance is judged from the result of each criterion and its evidence, listed in the pull request.
- Changes that touch the paths in `.github/CODEOWNERS` wait for the maintainer's approval.
- <who accepts the other changes that need more than CI and the AI review, and which changes, if any, are merged without anyone's acceptance>
```

#### commit

路を名指しして commit する。**push はしない。**

```bash
cd "$HOME/projects/my-product"                    # 実の置き場に替える
git add .github docs/review-checklist.md scripts/ci README.md .gitignore LICENSE   # 製品の code の路も名指しで足す
git status --short                                # 覚えの無い file が無いこと
git commit -m "chore: set up the repository from the product template" -- .github docs/review-checklist.md scripts/ci README.md .gitignore LICENSE
```

### 1-5. 関門がこの repo を見ることを確かめる(将軍)

```bash
REPO_DIR="$HOME/projects/my-product"              # 実の置き場に替える
python3 -I - "$HOME/.config/git/hooks/leak_gate.py" "$REPO_DIR" <<'PY'
import importlib.util, os, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("leak_gate", sys.argv[1])
m = importlib.util.module_from_spec(spec)
sys.modules["leak_gate"] = m
spec.loader.exec_module(m)
git_dir = os.path.realpath(os.path.join(sys.argv[2], ".git"))
print("GUARDED" if git_dir in m.guarded_git_dirs() else "NOT GUARDED", sys.argv[2])
PY
```

- 合格の印: `GUARDED`。`NOT GUARDED` なら 1-3 の `factory: true` と `path` を直す
- この呼びは、関門の「対象か否か」の判定だけを使う。語の一覧は開かない

### 1-6. 殿に渡し、main を push する

将軍が殿に渡す物: 写した雛形の版、1-4 の差分、1-4 の 2 つの確かめと 1-5 の結果、登録簿に足した塊、3 の前の sha256 の 2 つ。

殿の手番(端末)。**ルールセットを読み込む(2-4)より前に push する。** コードオーナーの規則は、取り込み先のブランチの CODEOWNERS を使う〔S4〕。

```bash
git -C "$HOME/projects/my-product" log --stat main      # 中身を見る
git -C "$HOME/projects/my-product" push lord main
```

push の後、main の `ci` と `security` の走りが success であることを Actions の画面で見る(落ちれば直してから 2-4 へ)。

### 1-7. 中身のある repo に入れる

1-1・1-2・1-6 の代わり。雛形は main へ直に入れず、**契約の枝から main への PR** で入れる(殿の push は要らず、`ci`・`security` が走ってから入る)。「止める印」が出たら次へ進まぬ。

| 順 | 誰 | 手 | 止める印 |
| --- | --- | --- | --- |
| a | 将軍(陣) | 前調べ。雛形と同じ路の file を挙げる(下の命令)。追われぬ写しに雛形を写し、木の全体の走査と依存の監査の指摘の数を数える(PR の code の走査は足した分しか見ず、既存の指摘は後の毎日の走りで出る) | 同じ路の file・指摘があるのに、扱いが決まっていない |
| b | 将軍(陣) | 1-3(項が既にあれば置き換える)と「登録簿の後の手」の `context/<id>.md` と主な流れの値、1-5 | 1-3 の確かめが通らぬ・`GUARDED` でない |
| c | 殿(script と打つ行は陣が用意) | 2-1〜2-3 と 2-5〜2-7。repo の設定・ラベル・ルールセット(ctr と tag)は、陣が作って点検を通した script を、殿が自分の端末と自分の `gh` で 1 回打つ。打つ紙と知らせの文には、次の 5 つをこの順で必ず書く: `export GH_TELEMETRY=false` → `gh auth login` → `gh auth status`(入れ先の利用者を確かめる) → 打つ行 → `gh auth logout`。この順が欠けた知らせ(`lord_reports` の decision)は道具が書かずに断るので、紙の打つ行は `bash` の塊か番号の行の `` `…` `` に 5 つを順に書く(見本 `templates/lord-gh-steps.md`)。書き手と審の App 2 つへの repo の追加は、殿が画面で行う(d より前)。**2-4(main のルールセット)はまだ有効(Active)にしない**(無効のまま先に入れる道は 2-4)。c の script と d の sudo の 1 行は、どちらが先でもよい。c と d は、打つ行・予告の出力・画面の手順を 1 つにまとめて殿へ知らせる | repository secrets がある・知らぬルールセットや枝の守りがある |
| d | 殿 | 3 の 1 行 | 3 の合否が PASS でない |
| e | 陣(下書き)・将軍(起票)・殿(`approved`) | 手元の main を進め(下)、雛形を入れる契約の下書きを陣が作り、点検の後に将軍が起票する。殿が `approved` を付ける(2026-12-10 16:00 から殿の手。画面の Claude は読みと助言だけ) | `approved` が無い |
| f | 陣(push は足軽) | `assign-contract <id> <N> <短い名>` の worktree の中で、1-4 の写し・埋め・確かめ・commit。案Q の形で push し、`pr-write <id> open` で下書きの PR(この PR は自動レビューの可が出ず `pr-write ready` が通らぬゆえ、下書きのまま g へ) | 1-4 の確かめの出力が合わぬ・PR の `ci`・`security` が success でない |
| g | 殿 | 画面で「Ready for review」を 1 回押し(下書きの PR はマージできぬ)、中身を見て PR を Approve し、squash マージして、**続けて** 2-4 の `main-protection` を有効にする。端末で入れる時は別の 1 行で、打つ紙と知らせの文に `export GH_TELEMETRY=false` → `gh auth login` → `gh auth status`(入れ先の利用者を確かめる) → 打つ行 → `gh auth logout` の 5 つをこの順で書く。無効のまま先に入れた時は画面で Active に替えるだけにする(2-4)(PR の Approve・マージ・main のルールセットの手は 2026-12-10 16:00 から殿。画面の Claude は読みと助言だけ) | マージの前に有効(Active)にしない(審は base の `docs/review-checklist.md` を読むため、この PR には `ai-review` を出せぬ)。repo の設定で merge commit か rebase が許されたまま(2-3 の Pull Requests の行と合わぬ)なら押さぬ |
| h | 陣 | 手元の main を進め(下)、`schedule_expected: true` を足す | 下の 2 つの確かめが合わぬ・fast-forward できぬ |
| i | 殿と将軍(陣) | 4 | 4 の各節 |

- この PR には、ルールセットも base の CODEOWNERS もまだ効かぬ。持ち主が中身を見て承認する
- `.github/workflows/` を含む枝も、d の後は案Q の形で押せる(`CLAUDE.md` の「push承認の運用」)
- main への反映で公開(配備)される製品は、g のマージで配備が 1 回起きる
- 4-4 は `lord` の remote を使わず、初めから殿の鍵の道の URL を名指す(1-2 で `lord` を作った製品でも、4-4 の行は同じ)。1-6 などで渡す行を作る時は「殿へ渡す push の行を作る時の定め」の確かめを当てる

同じ路の file(a)。何も出なければ上書きは起きぬ。

```bash
BASE="$HOME/projects/multi-agent-shogun"
D="$HOME/projects/my-product"                     # 実の置き場に替える
comm -12 <(git -C "$BASE" ls-tree -r --name-only HEAD:templates/factory-product/repo | sort) <(git -C "$D" ls-files | sort)
```

写し(f)は 1-4 の `git archive` の行の `D` を worktree の路に替え、`ls-files` が 0 の行は飛ばす。1-4 の他の命令の置き場も worktree に替える。commit は在る路だけを名指しする。

手元の main を進める(e・h と、以後のマージのたび)。`assign-contract` は fetch せず、手元の main から枝を切る。この checkout は持ち主が直に作業する場所でもあるため、**先に 2 つを見る**。

```bash
D="$HOME/projects/my-product"                     # 実の置き場に替える
git -C "$D" status --short                        # 何も出ないこと
git -C "$D" symbolic-ref --short HEAD             # main であること
```

どちらかが違えば、持ち主の作業中とみて触らずに知らせる。2 つとも合う時だけ、次を打つ(`origin` を使わず、登録簿の HTTPS の URL を名指しする)。

```bash
D="$HOME/projects/my-product"                     # 実の置き場に替える
git -C "$D" fetch "https://github.com/shun2580/my-product.git" main      # 実の repo の URL に替える
git -C "$D" merge --ff-only FETCH_HEAD
```

## 2. 画面の操作と端末の script(殿の手)

2-1・2-2 は、殿の sudo 1 行(3)より前に済ませる。2 の script(2-3・2-5〜2-7)と sudo の 1 行は、どちらが先でもよい。中身のある repo の 2-4 を有効にするのは、雛形の PR のマージの後(1-7)。画面を直す操作と script を打つ手は 6 つの 6。画面の Claude は読みと助言だけで、操作はしない。

| 節 | 手 | やり方 |
| --- | --- | --- |
| 2-1・2-2 | App 2 つの導入先に repo を足す | 殿が画面で行う |
| 2-3・2-5〜2-7 | repo の設定、ルールセット(ctr と tag)、ラベル | 陣が作って点検を通した script を、殿が自分の端末と自分の `gh` で 1 回打つ |
| 2-4 | main のルールセット | 殿が別の 1 行で入れる(無効のまま先に入れて画面で有効に替える道も在る) |

2-3〜2-7 の表は、script が入れる値と、打った後の照らしの表である。画面で GitHub が本人確認(sudo モード)を求めたら、スマホの GitHub Mobile で承認できる(2026-12-15 に実に通った)。

### 殿の gh で打つ時の順(必ず)

殿の `gh` を使わせる紙と知らせの文には、次の 5 つをこの順で必ず書く(2 の script も 2-4 の行も同じ)。無い物は殿へ出さない。

1. `export GH_TELEMETRY=false`
2. `gh auth login`
3. `gh auth status`(入れ先の利用者を確かめる)
4. 打つ行
5. `gh auth logout`

### 端末で打つ script の作り

手本は `.work/cmd480_ashigaru4/h1_paste.sh`(2-3・2-5〜2-7)と `.work/cmd492_ashigaru5/h8_paste.sh`(2-4)。どちらも git で追わぬ場所の file ゆえ、消えても下の字から作り直す。どちらも上の 5 つの順が無い古い物ゆえ、打つ紙と知らせの文は 5 つの順を添えて作る。写す時は、持ち主と repo の名・契約の番号・JSON の指紋を製品に合わせ、必須の検査の名と、repo に既に在る設定との差を見直す。

共通の形:

- `bash <file の路>` で打つ。全体を `main() ( … )`(subshell)に包み、`set -euo pipefail` を置く。止まっても打った端末は閉じず、設定も残らない
- 頭に値の塊(持ち主・repo・本陣の置き場・JSON の sha256)を置く
- 確かめは、違えば「何を見たか・期待・実際」を出して止まる。「無い」の確かめは、`gh api` が HTTP 404 の時だけ合格(返りが取れれば「在る」で止まる。404 以外の失敗も、無いと言い切れないので止まる)
- 殿の `gh` のログインを使う(打つ前後は上の 5 つの順)。`sudo` は使わない
- 軍師の点検を通し、file の路と sha256、打つ呼びの表(読むか書くか・何が変わるか)を添えて殿へ渡す
- 途中で止まったら、画面の出力をそのまま陣へ渡してもらう。段 0 で止まった時は何も書いていないので、原因を直して打ち直せる。書く段より後で止まった時は打ち直さず、陣が残りの手順を出す

以下の `{r}` は `repos/<owner>/<repo>`。

#### repo の設定・ラベル・ルールセット(ctr と tag)の script

段 0(何も書かない。違えば何も書かずに止まる):

1. `gh` と `sha256sum` が在る
2. `GET user` の `login` が持ち主
3. `GET {r}` の持ち主・名・`visibility`・`private`・既定の枝が、持ち主・repo の名・`public`・`false`・`main`
4. main の先頭の commit を出す(参考。合否にしない)
5. `GET {r}/rulesets` が 0 件
6. `GET {r}/branches/main/protection` が 404(従来型の枝の守りが無い)
7. `GET {r}/actions/secrets` の `total_count` が 0
8. これから作る 4 つのラベルの `GET {r}/labels/<名>` が、どれも 404
9. 本陣に `templates/factory-product` が在り、`ruleset-ctr.json` と `ruleset-tag.json` の sha256 が値の塊のとおり

全て通れば 10 秒待つ(Ctrl-C でやめられる)。

段 1(repo の設定。書くたびに `GET` で読み返し、違えば止まる):

| 呼び | 書く値と読み返し |
| --- | --- |
| `PUT {r}/actions/permissions/workflow` | `default_workflow_permissions=read`・`can_approve_pull_request_reviews=false` |
| `PUT {r}/actions/permissions/fork-pr-contributor-approval` | `approval_policy=all_external_contributors` |
| `PATCH {r}` | `allow_squash_merge=true`・`allow_merge_commit=false`・`allow_rebase_merge=false`・`delete_branch_on_merge=true`(他の欄は触れない) |
| `PUT {r}/vulnerability-alerts` | 同じ路の `GET` が通る(204)まで 3 秒おきに 10 回まで見て、通らねば止まる |
| `PUT {r}/automated-security-fixes` | 警告を入れた後に打つ。読み返しの `enabled` が `true` |

段 2: `POST {r}/labels` を 4 回(名・色・説明は 2-7)。色を読み返す。

段 3: `POST {r}/rulesets` を 2 回。`ruleset-ctr.json` と `ruleset-tag.json` を `--input` でそのまま送り、ルールセットが 2 件であることを読み返す。`main-protection` は入れない。

段 4(何も書かない): ルールセットの名・対象・状態、ラベルの名と色を出し、repository secrets が 0 件であることを見る。殿がこの出力を陣へ渡す。

書くのは段 1〜3 の 11 回だけ。この script がしないこと: main のルールセット、`dark`・`dark-sample` のラベル、App の導入先の追加、Environment の作成、main への push。

#### main のルールセットの script(別の 1 行)

段 0(何も書かない):

1. `gh`・`sha256sum`・`python3` が在る
2. `GET user` の `login` が持ち主
3. `GET {r}` の持ち主・名・`visibility`・既定の枝が、持ち主・repo の名・`public`・`main`
4. 雛形の PR がマージ済み。閉じた PR のうち base が `main` で、マージ済み、head が同じ repo の `ctr-<契約の番号>-` で始まる枝、作成者が書き手の App の物が在る
5. `main-protection` という名のルールセットが 0 件。今あるルールセットを参考に出す

段 1(何も書かない): `ruleset-main.json` の sha256 を、file と送る字の両方で照らす。中身(`name`・`target`・`enforcement`・`include`・`bypass_actors`・規則の種類・必須の検査と出し手)を画面に出して、10 秒待つ。

段 2(書くのはこの 1 回だけ): `POST {r}/rulesets` に、照らした字をそのまま送る。

段 3(何も書かない。違えば止まる。この時ルールセットは入っているので、消さずに知らせる):

| 見る物 | 期待 |
| --- | --- |
| `main-protection` の数 | ちょうど 1 |
| 名・対象・状態 | `main-protection`・`branch`・`active` |
| 対象の枝・外す枝 | `~DEFAULT_BRANCH` か `refs/heads/main`・0 件 |
| 規則の種類 | `deletion`・`non_fast_forward`・`pull_request`・`required_status_checks` |
| PR の規則 | code owner の承認 `true`・承認の数 0・古い承認の取り消し `true`・追加の承認 `true`・マージは `squash` だけ |
| 必須の検査と出し手 | `ai-review=6052903`・`ci-attest=6052903`・`ci=15368`・`security=15368` |
| 迂回 | `5 RepositoryRole always` の 1 つ |
| `current_user_can_bypass` | `always` |

この script がしないこと: 既に在るルールセットと repo の設定の変更・削除。

空の repo では 1-6 の push の後に入れる。この時は雛形の PR が無いため、段 0 の 4 は置かない。

### 2-1. 書き手の App の導入先に新しい repo を足す

殿が画面で行う。

1. 右上のプロフィール画像 → Settings → 「Integrations」の下の Applications → Installed GitHub Apps → App(`shun2580-factory-bot`)の「Configure」〔S3〕
2. 「Repository access」は **「Only select repositories」のまま**。「Select repositories」で新しい repo を足し、「Save」〔S3〕
3. 見る物: 一覧が、今までの対象と新しい repo だけであること。「All repositories」を選ばない

installation の ID は、同じ導入に repo を足すだけなので変わらない見込み(推定)。変われば 3 の合否の発行が FAIL になる。

### 2-2. 審の App の導入先に同じ repo を足す

殿が画面で、App `shun2580-factory-reviewer` に 2-1 と同じ手を打つ。installation の ID が変わらない見込み(推定)。変われば `scripts/factory/setup-reviewer.sh` の `INSTALLATION_ID` を直して打ち直す要がある(殿の sudo)。

審の側に、製品ごとの登録の欄はほかに無い。

| 物 | 製品を足す時 |
| --- | --- |
| 登録簿の写し(`/etc/shogun-factory/projects.yaml`) | 3 の 1 行が置き直す。審の道具も同じ写しを読む |
| `review-gh.conf` の `READ_PATHS`(観点表の路) | 全製品で共通。雛形は `docs/review-checklist.md` に置くため直さない。別の路にしない |
| 審の sudoers | 引数なしの呼びだけで、製品の名を持たないため直さない |

### 2-3. repo の設定(2 の script が入れる)

| 画面 | 期待の値 | 確かめの番号(5) |
| --- | --- | --- |
| Settings → Actions → General → Workflow permissions | `contents` と `packages` の読み取りだけの側 | V1 |
| 同「Allow GitHub Actions to create and approve pull requests」 | 切 | V1 |
| 同 fork の PR の走りの承認 | 「Require approval for all external contributors」 | V7 |
| Settings → Secrets and variables → Actions | repository secrets が 0 件 | V3 |
| Settings → Advanced Security(名は版で変わる) | Dependency graph・Dependabot alerts・security updates が入 | ― |
| Settings → General → Pull Requests | 「Allow squash merging」が入・「Allow merge commits」と「Allow rebase merging」が切・「Automatically delete head branches」が入 | ― |
| Settings → Rules → Rulesets(target は tag) | `v*` の作成・更新・削除を縛り、迂回は殿だけ(2-6 の JSON を script が送る)〔S2〕 | V8 |

- 陣の App はこれらの設定の多くを読めない(Administration の権限が要る)ため、script の読み返し(殿の `gh`)と画面で照らす。ただし Pull Requests の 4 つ(allow_squash_merge・allow_merge_commit・allow_rebase_merge・delete_branch_on_merge)は、陣が `gh-factory <id> api repos/<owner>/<repo>` で読める(2026-12-15 に 3 製品で読めた)
- 次の製品の repo を作る命令(命令 B。正本は本陣の git で追われぬ `.work/factory-lens/command_b.sh`)を写して作る時は、merge commit と rebase を切る欄(`allow_merge_commit=false`・`allow_rebase_merge=false`)を含める
- 秘匿値が要る製品だけ: Environment を作り、承認者(required reviewers)を殿、使える枝を main だけにする(`refs/pull/*/merge` を足さぬ)。値は殿が手で入れ、陣は名だけを書く。秘匿値を使う job は PR の code を走らせぬ。workflow が指す Environment の名の綴りは PR で見る(存在せぬ名を指すと守りの無い Environment ができる)〔S5〕。作成と値の投入は 6 つの 6。「Allow administrators to bypass configured protection rules」は切る(進め方を承認の 1 本にする。admin は戻せるゆえ境界ではない)。`prevent_self_review` は切のまま(走りを起こした本人が承認できるようにする)

### 2-4. main のルールセット(殿が別の 1 行で入れる)

入れる物は本陣の `templates/factory-product/ruleset-main.json`。中身のある repo では雛形の PR のマージの直後に、空の repo では 1-6 の push の後に、殿が自分の端末と自分の `gh` で、2 の script とは別の 1 行を打つ(作りは上の「main のルールセットの script」。打つ順は上の 5 つ)。

中身のある repo では、次の道も使える(持ち主が端末を使わず画面だけで済ませたい時など)。今回だけ使うのでも常の道にするのでも、どちらでもよい。上の、マージの後に端末で入れる道も残る。

1. 2 の script の後、雛形の PR のマージより前に、同じ JSON の `enforcement` だけを `disabled` に替えた物を、端末の script で先に入れる(打つ順は上の 5 つ)。この間、main は何も縛られない。script は、`enforcement` のほかに違いが無い事を確かめてから送り、読み返しで `disabled` を見る
2. 雛形の PR をマージした**直後**に、殿が画面(Settings → Rules → Rulesets → `main-protection`)の Enforcement status を Active に替えて保存する。スマホのブラウザ(デスクトップ用の表示)でもできる見込み(未確認)。ほかの欄は変えない
3. **マージの前には Active にしない**(この PR には `ai-review` が出せず、マージが止まる)
4. 替え忘れると、main は守りの無いまま進む。陣は、公開の `GET {r}/rules/branches/main`(効いている規則だけが返る)で、規則 4 種(`deletion`・`non_fast_forward`・`pull_request`・`required_status_checks`)と必須の検査 4 つ(`ci`・`security`・`ai-review`・`ci-attest`)と出し手の番号を見るまで、次の契約を起票しない

この道を使った repo では、端末で入れる `main-protection` の行は打たない(同じ名が在ると段 0 で止まる)。

打った後、画面(Settings → Rules → Rulesets)の値を JSON と突き合わせる。

| 画面の項目 | 期待 | JSON の鍵 |
| --- | --- | --- |
| Ruleset name | `main-protection` | `name` |
| Enforcement status | Active | `enforcement` |
| Target branches | 既定のブランチ | `conditions.ref_name.include` = `~DEFAULT_BRANCH` |
| Restrict deletions | 入 | `deletion` |
| Block force pushes | 入 | `non_fast_forward` |
| Require a pull request before merging | 入 | `pull_request` |
| 必要な承認の数 | 0 | `required_approving_review_count` |
| Require review from Code Owners | 入 | `require_code_owner_review` |
| 許すマージの方法 | Squash のみ | `allowed_merge_methods` |
| 古い承認の取り消し | 入 | `dismiss_stale_reviews_on_push` |
| 最後の push の承認・会話の解決 | 切 | `require_last_push_approval`・`required_review_thread_resolution` |
| Require status checks to pass | 入 | `required_status_checks` |
| 必須の status `ci`・`security` の出し手 | GitHub Actions | `integration_id` 15368 |
| 必須の status `ai-review` の出し手 | `shun2580-factory-reviewer` | `integration_id` 6052903 |
| 必須の status `ci-attest` の出し手 | `shun2580-factory-reviewer` | `integration_id` 6052903 |
| Require branches to be up to date before merging | 切 | `strict_required_status_checks_policy` |
| Bypass list | **Repository admin**・Always allow の 1 つだけ。GitHub App は無い | `bypass_actors`(`actor_id` 5・`RepositoryRole`・`always`) |

- `actor_id` 5 が Repository admin に当たることは、公式の REST の頁では確かめられていない(`docs/factory/ruleset-main-protection.md`)。**画面の字が Repository admin でなければ、直してから保存し、将軍に知らせる**
- 一度も走っていない status を含む JSON が読み込めるかは確かめていない。**必須の 4 つのどれかが欠けて読み込まれたら、欠けたまま先へ進まず**、足してから保存する(画面の選びは直近に走った物に限られる見込み。その時は 4-3 の初の PR を出して一度走らせ、マージの前に足す)
- 必須チェックや規則を減らす・迂回を足すのは 6 つの 3

### 2-5. ctr-* のルールセット(2 の script が入れる)

入れる物は本陣の `templates/factory-product/ruleset-ctr.json`。打った後、画面(Settings → Rules → Rulesets)の値を JSON と突き合わせる。

| 画面の項目 | 期待 | JSON の鍵 |
| --- | --- | --- |
| Ruleset name | `ctr-no-force` | `name` |
| Enforcement status | Active | `enforcement` |
| Target branches | `refs/heads/ctr-*` | `conditions.ref_name.include` |
| Block force pushes | 入(これだけ) | `non_fast_forward` |
| Restrict deletions | 入れぬ(マージ後の枝の削除を妨げぬ) | ― |
| Bypass list | 空 | `bypass_actors` |

- 訳: 契約の枝(`ctr-*`)は、足軽の rebase の後の force を必ず落とす。2026-12-06、殿の端末から App の身元で契約の枝への force が通った事故があり、その塞ぎ(`docs/factory-design.md` の「決定済み」)
- 迂回は空のまま(殿も App も force は通らぬ)。殿が契約の枝を force したい時の手順は `docs/factory-design.md` の同じ項に書いた
- 入れるのは殿が打つ 2 の script(6 つの 6)。打った後は App の `GET {r}/rulesets` で Active と `include` を照らす

### 2-6. tag のルールセット(2 の script が入れる)

入れる物は本陣の `templates/factory-product/ruleset-tag.json`。打った後、画面(Settings → Rules → Rulesets)の値を JSON と突き合わせる。

| 画面の項目 | 期待 | JSON の鍵 |
| --- | --- | --- |
| Ruleset name | `tag-protection` | `name` |
| Enforcement status | Active | `enforcement` |
| Target tags | `refs/tags/v*` | `conditions.ref_name.include` |
| Restrict creations・Restrict updates・Restrict deletions | 3 つとも入 | `creation`・`update`・`deletion` |
| Bypass list | **Repository admin**・Always allow の 1 つだけ。GitHub App は無い | `bypass_actors` |

- この JSON の読み込みは試していない。迂回の一覧は、今の製品の実の tag のルールセットと照らしていないため、読み込む時に並べて見る
- 規則を減らす・迂回を足すのは 6 つの 3

### 2-7. ラベル(2 の script が作る)

次の 4 つを 2 の script が作る。**契約を起票する前に作る**(無い名のラベルは issue に付かぬ)。色と説明の元は `docs/factory/labels.md`。

| 名 | 色 | 説明 | script が入れる説明(公開の repo に出る字) |
| --- | --- | --- | --- |
| `contract` | `0e8a16` | 将軍ファクトリーの契約(判定基準つきの仕事) | `A unit of work with acceptance criteria` |
| `approved` | `1d76db` | 殿が判定基準を承認した。殿のアカウントで付けた物だけが有効 | `Acceptance criteria approved. Valid only when added by the approver account itself` |
| `light` | `fbca04` | ライト: 殿が受け入れを判断する変更 | `Needs the owner's word before merge` |
| `escalated` | `d93f0b` | 技術的な詰まり、または差し戻しの上限超えで止めた | `Sent up for a decision` |

`dark` と `dark-sample` は作らぬ(無人のマージをさせると決めた製品だけ、その時に作る)。

## 3. 殿の sudo 1 行

打つ場所は、エージェントの pane の外の端末(`docs/factory/setup-key-boundary.md`)。2 の画面の操作を済ませてから打つ。

### 打つ前に見る(sudo なし)

```bash
cd "$HOME/projects/multi-agent-shogun"
git status --short scripts/factory                                      # 何も出ないこと
git log -1 --format='%h %s' -- scripts/factory/setup-key-boundary.sh
git show HEAD:scripts/factory/setup-key-boundary.sh | sha256sum         # 次の行の 1 つ目と同じこと
sha256sum scripts/factory/setup-key-boundary.sh config/projects.yaml    # 将軍が渡した 2 つと同じこと
```

- `config/projects.yaml` は git で追っていない。`git status` では変わりが見えないため、**sha256 と、次の一覧に出る差分で見る**
- 1 つでも違えば打たない

打つ行を殿へ渡す前に、将軍の側で予告を作り(`sudo` なし)、出力を行の file に貼る(`docs/factory/setup-key-boundary.md` の「打つ行を作る時の予告」)。この節の行と 4-1 の `--check` 2 本が対象。`STOP:` が出たら行を渡さない。

```bash
cd "$HOME/projects/multi-agent-shogun"
scripts/factory/preview-install --add-project my-product     # 実の id に替える
```

### 打つ

```bash
cd "$HOME/projects/multi-agent-shogun"
ID=my-product                                     # 実の id に替える
sudo bash scripts/factory/setup-key-boundary.sh --add-project "$ID"
sudo -k
```

`y` を打つ前に、出た一覧を読む。

- 「新しく許す」が、足す id **だけ**であること
- 「許しを外す」が出ていないこと
- 登録簿の写しの差分が、足した塊だけであること。「正本 sha256」が上の値と同じこと
- sudoers の差分が、足す製品の 2 行(`git`・`gh`)の追加と、呼びの数を書いた注記の差し替えだけで、既にある発行の行の字が変わっていないこと。`*` が無いこと
- 足す id のほかにも新しく許すことになる項があると、`y` を聞く前にその id を並べて何も変えずに止まる。直し方は `docs/factory/setup-key-boundary.md` の「製品を足す(`--add-project`)」

替わるのは、登録簿の写し(`/etc/shogun-factory/projects.yaml`)と sudoers(`/etc/sudoers.d/shogun-factory`)。発行の script は、据え付け済みの版が新しい項を読めない時に限り差し替わり、その差分が `y` の前に出る。

### この時点の合否の読み方

`--add-project` は最後に合否を出し、製品ごとにトークンの発行を実際に打つ。足した製品の `git`・`gh` の発行 2 行が PASS、末尾が `RESULT: PASS` であること。

```text
  PASS  sudo -n -u ghapp issue-token <id> git: パスワードなしで走り、発行に成功(トークンは表示せず捨てた)
  PASS  sudo -n -u ghapp issue-token <id> gh: パスワードなしで走り、発行に成功(トークンは表示せず捨てた)
RESULT: PASS
```

- FAIL が 1 行でもあれば、4 へ進まない。写しと sudoers は置かれたまま残る
- 発行の 2 行が FAIL の時は、App の導入先(2-1)、行に出た理由、登録簿の `remote` の repo の名を見る

## 4. 最後の確かめ

### 4-1. 鍵の境界(殿)

```bash
cd "$HOME/projects/multi-agent-shogun"
sudo bash scripts/factory/setup-key-boundary.sh --check
sudo bash scripts/factory/setup-reviewer.sh --check
sudo -k
```

- 合格の印: 2 つとも末尾が `RESULT: PASS`
- `setup-reviewer.sh --check` は、`factory: true` の全製品(と据え付けが使う `peak-sim`)で、読みだけのトークンの発行を試す。新しい製品で審が読めて書けることは、4-3 の初の PR で見る

### 4-2. 内部語の関門(将軍)

1-5 をもう一度打ち、`GUARDED` を見る。

### 4-3. 初の PR でルールセットと検査を見る(将軍が出し、殿が承認する)

試しの小さな契約を起票し(`scripts/factory/file-contract`。各基準に `tests:` か `no_test_reason:` を置く。無ければ lint が拒む)、殿が `approved` を付け(6 つの 5)、`scripts/factory/assign-contract <id> <issue番号> <短い名>` で worktree を起こす。worktree の中で直し、路を名指しして commit する。

契約の本文と PR の本文は、頭の 1 つ目の節を、承認とマージを判断する人向けの日本語の要約(`## 判断のための要約`。契約は 3 項、PR は 4 項)にする。形は `docs/factory-design.md` の「本文の頭の要約」と PR の雛形(`.github/pull_request_template.md`)。`file-contract`・`pr-write`(open・edit-body・edit-issue-body)は、この節が無い・項が欠ける・項が空の本文を GitHub へ送る前に拒む。契約の本文の字は、起票の前にこの節を頭に置く。

契約の本文を直す時は、陣が `scripts/factory/pr-write <project_id> edit-issue-body <issue番号> <本文の file>` で差し替える(画面の Claude に本文の差し替えは頼まず、`approved` を付けるのは殿の側だけ)。`approved` が付いた契約を差し替えると `approved` は外れるゆえ、差し替えの後は本文の file の路と道具が出した GitHub の本文の sha256 を添えて、`approved` の付け直しを殿へ乞う。

道具が出す sha256 は、本文の行末を LF にそろえ、末尾の改行を除いた字から取る。GitHub の本文を `--jq .body` で落として、そのまま `sha256sum` に掛けると値が違う(照らす時は同じ形にそろえてから比べる)。

push は、止めの hook が通す形が 1 つだけである。**1 回の呼びに、次の 1 文だけを、変数を使わず字で打つ**(`&&`・`;`・`$` が入ると止まる)。旗 `git_push_factory_allow` が on であることも要る。

```text
git -C <worktree の絶対路> push -u origin ctr-1-ruleset-check
```

PR の本文の file は、雛形の頭の要約の節(4 項)を埋めてから出す(埋めぬ穴は注記だけで、道具が拒む)。4 項目の「AI レビューと確認の結果」は雛形の決まった 1 文のまま変えぬ(結果の値は書かぬ。字が違えば道具が拒む)。自分で確かめた結果は詳細の節へ書く。PR は `scripts/factory/pr-write <id> open <ブランチ> <題の file> <本文の file>` で出す。閉じるのは `pr-write <id> close <PR番号> <訳の file>`。審は `scripts/factory/request-review <id> <PR> <issue> 1`。PR は下書き(draft)で開かれ、審(`request-review`)と照らし(`request-attest`)は下書きのまま走る。レビュー可にするのは、審の可と照らしの `attested` の後に、陣が `pr-write <id> ready <PR番号> <head の 40 字>` で行う(止めの中身は `docs/factory-design.md` の「契約の PR は下書きで開く」の項)。マージの頼みはレビュー可にした後だけ(下書きの PR は GitHub がマージを拒む)。

ルールセットと CODEOWNERS(V6):

| PR | 触る物 | 期待 |
| --- | --- | --- |
| A | CODEOWNERS に当たらぬ文書(例 `README.md`) | `ci`・`security`・`ai-review`・`ci-attest` が success なら、承認が無くても `mergeable_state` が `clean` |
| B | CODEOWNERS の路(例 `.gitignore`) | 4 つが success でも、殿のコードオーナー承認まで `blocked`。承認の後はマージできる(Squash だけ)。承認の後に commit を足すと承認が外れる |

- **A も B も同じ状態なら不合格**(承認 0 とコードオーナーの両立ができていない)。マージせず、殿に知らせる
- **全ての PR に承認を要する形の製品**(CODEOWNERS に `*` の行。1-4)は、上の A の期待と上の不合格の行が当たらぬ。A も B も、4 つが success でも殿のコードオーナー承認まで `blocked`・承認の後はマージできる・commit を足すと承認が外れる。**承認の前にマージできれば不合格**
- `gh-factory <id> api repos/<owner>/<repo>/codeowners/errors` が空であること
- `gh-factory <id> api repos/<owner>/<repo> --jq '[.allow_squash_merge,.allow_merge_commit,.allow_rebase_merge,.delete_branch_on_merge]'` が `[true,false,false,true]`(2-3 の Pull Requests の行)
- `gh-factory <id> api repos/<owner>/<repo>/rulesets/<番号>` で、`require_code_owner_review`・`dismiss_stale_reviews_on_push`・`require_extra_approval_for_unattributed_changes` が true・必須の 4 つと出し手が JSON のとおり・`current_user_can_bypass` が `never`
- 殿の画面には迂回の手が出ることがある。合否は迂回を使わずに見る。マージは殿が行う(`dark-rules.yaml` に書いていない製品は、ダークの自動マージの対象でない)

検査が実に落ちること(V5。workflow は変えぬので陣が出せる):

| 試しの PR に足す物(走らせぬ試しの file) | 期待 |
| --- | --- |
| 素の head | `security` が success |
| digest の無い image の参照 | `images` の job と `security` が failure、PR は `blocked` |
| 修正版のある Critical を持つ古い image の固定の参照 | 同上。job の出力に落とした ID と image が出る |
| 既知の advisory を持つ package の lock(監査を持つ言語を使う製品) | `dependencies` の job と `security` が failure |

- 試しの PR はマージせず閉じる。枝と走りの記録は公開に残る
- 後日、main の `schedule` の走りが 1 回以上あること(`GET …/actions/runs?event=schedule`)。公開の repo の `schedule` は、60 日動きが無いと止まる〔S6〕

### 4-4. App の main への直の push が拒まれ、殿の迂回は通る(殿の手番・端末)

エージェントは打たない(止めの hook が `main` への push を通さない。回り道もしない)。同じ空の commit を、先に App の身で、次に殿の鍵で push する。違いが身元だけになる。**main に空の commit が 1 つ入り、main への反映で配備される製品では配備が 1 回起きる**(4-4-3 の行)。

`lord` という remote を使わず、殿の鍵の道の URL を名指す(remote を作らぬ。URL の fetch は追跡の枝を作らぬので、`lord/main` の代わりに `FETCH_HEAD` を `BASE` に取る)。checkout は本体(worktree でない)から打つ。

#### 4-4-0. 用意(同じ端末で続ける)

```bash
OWNER=<持ち主の GitHub のログイン名>              # 実の値に替える
REPO=my-product                                   # 実の repo の名に替える
D="$HOME/projects/$REPO"                          # 本体の checkout(worktree でない)
H="$HOME/projects/multi-agent-shogun/scripts/factory/git-credential-shogun-factory"
URL="https://github.com/$OWNER/$REPO.git"
LORD="git@<殿の鍵の host の別名>:$OWNER/$REPO.git"   # 殿の鍵の道の URL。別名は殿の ssh の設定の物に替える
git -C "$D" ls-remote --get-url "$URL"            # URL がそのまま出ること(別の字なら、次を打たない)
git -C "$D" ls-remote --get-url "$LORD"           # 同上
git -C "$D" fetch "$LORD" main
BASE="$(git -C "$D" rev-parse FETCH_HEAD)"
echo "BASE=$BASE"
C="$(git -C "$D" commit-tree "$BASE^{tree}" -p "$BASE" -m 'chore: check the main branch ruleset')"
echo "C=$C"
```

- 止める印: `ls-remote --get-url` の 2 行が打った URL と違う時・`fetch` が失敗した時(`FETCH_HEAD` に古い値が残りうる)・`BASE` が殿の見た main の先頭(予期の値)と違う時(main が動いておる)・`C` が 40 字の値でない時(空なら次を打たぬ)は、次を打たず将軍へ
- `LORD` の host の別名と鍵の道は、「殿へ渡す push の行を作る時の定め」の確かめを当てて決める

#### 4-4-1. App の身の dry-run(何も送らぬ)

```bash
GIT_TERMINAL_PROMPT=0 git -C "$D" -c credential.helper= -c credential.helper="$H" -c credential.useHttpPath=true push --dry-run "$URL" "$C:refs/heads/main"; echo "exit=$?"
```

- 送る前に見る 2 つ: **`To https://…` と出ること。** `git@…` や殿の鍵の host の別名が出たら、URL が push だけ書き換わって殿の鍵で出る形ゆえ、次の 2) を打たない(打てば main に入る)。`ls-remote --get-url` は push だけの書き換えを映さぬ
- `pre-push: passed …` の行と `exit=0` が出ること(手元の関門を通る)。`pre-push: 拒否` が出たら止めて将軍へ。関門は外さず、題も変えない
- dry-run はルールセットの合否を見ない。`exit=0` は当たり前で、合格の印ではない

#### 4-4-2. 1) App の身で。拒まれるのが合格

```bash
GIT_TERMINAL_PROMPT=0 git -C "$D" -c credential.helper= -c credential.helper="$H" -c credential.useHttpPath=true push "$URL" "$C:refs/heads/main"; echo "exit=$?"
```

- 合格の印: `exit` が 0 でなく、理由がルール(PR が必須)の違反であること。実走の出力は `remote: error: GH013: Repository rule violations found for refs/heads/main`・`Changes must be made through a pull request.`・`! [remote rejected] … (push declined due to repository rule violations)`。認証の失敗や「non-fast-forward」で落ちた時は、**確かめになっていない**。`pre-push: 拒否` や `git-credential-shogun-factory:` の理由で落ちたのも、ルールの違反ではない
- **通ってしまったら不合格。** 2) を打たず、App を Suspend し(`docs/factory/github-setup.md` §7)、将軍に知らせる。`main` に入るのは空の commit 1 つ

1) が合格の時だけ、2) を打つ。

#### 4-4-3. 2) 殿の鍵で。通るのが合格(迂回が効く)

```bash
# 上と同じ端末で続けて打つ。URL を名指し、本体の checkout から
git -C "$D" push "$LORD" "$C:refs/heads/main"; echo "exit=$?"
```

- 合格の印: `exit=0`。実走では `remote: Bypassed rule violations for refs/heads/main` が出る(PR の必須と必須の検査の迂回)。拒まれたら、殿の迂回が効いておらぬ。ルールセットを変えず、出力を将軍へ
- 4-4-3 を打たずに終える時(4-4-1・4-4-2 で止まった時)、手元に残るのはどの枝にも付かぬ commit の `C` だけで、片付けは要らぬ

#### 打った後

- 4-4-0 から 4-4-3 の出力を将軍へ(`BASE`・`C`・各 `exit` の値)
- 将軍が手元の main を早送りする(1-7 の「手元の main を進める」の 2 つの確かめと `fetch`・`merge --ff-only`)。殿は手元の main を進めずともよい
- 内部語の関門は、この push にも当たる見込み。4-4-1・4-4-2・4-4-3 は同じ関門を通り、題と本文・足した行と路・ref の名を見る(空の commit には足した行が無い)。送り先が URL の時は `pre-push: destination is a URL; published commits taken from: origin` の行が出るが、異常ではない。読む commit は `BASE` の後の `C` の 1 本。題が止められるかは、4-4-1 の dry-run が同じ commit・同じ ref で先に走って見せる

## 5. App に Workflows の権限を付ける前の確かめ

**状態: 2026-12-07 に済(付与と発行の script の据え付け。殿の決め factory89 ①)。** `.github/workflows/` を変える製品の契約の枝は、案Q の形で陣が押し、その PR は code owner の承認までマージできぬ。製品を足す時にこの節で打ち直すのは、下に挙げる V だけ。下の本文の確かめと手順は付ける前の定め(経緯)。

権限は App に 1 度付ける物で、製品ごとではない。定めは「下の V1〜V9 の全部が通るまで付けない」だった。確かめの中身を減らすのは 6 つの 3。画面の操作は claude.ai の Claude が行い、陣は手順と確かめの値を `lord_reports` に上げる。

付けた後に足す製品は、導入先に足した時(2-1)から同じ権限を App が持つ。新しい製品でも V1・V3・V5〜V8 を通す(2-3・4-3)。V2・V4・V4' は初の 1 回だけ確かめる。

付けると、App は枝に積んだ workflow を承認の前に走らせられる。CODEOWNERS とコードオーナーの承認必須が止めるのは、書き換えた workflow が main に入ることで、枝の上での実行は止まらぬ。`ci` と `security` は出し手が GitHub Actions のため、書き換えた workflow が同じ名の job を成功させうる。

抑える既定の組み: repository secrets 0 + 承認者つき・main だけの Environment + `/.github/` と `scripts/ci/` の CODEOWNERS・コードオーナーの承認必須・古い承認の取り消し・App の迂回なし + 既定の権限は読み取り + tag のルールセット + 製品の `git` のトークン発行にだけ `workflows` を足す(本陣には足さぬ)。

表の `{r}` は `repos/<owner>/<repo>`。

| # | 確かめる事 | 誰 | 効いている時の値 |
| --- | --- | --- | --- |
| V1 | Actions の既定の権限 | 画面か殿の `gh api`(App では 403) | `GET {r}/actions/permissions/workflow` が `default_workflow_permissions: read`・`can_approve_pull_request_reviews: false` |
| V2 | V1 が実の走りで効く | 試しの枝は殿の push(6) | `permissions` を書かぬ job の commit status の書き込みが権限の不足で失敗し、status が無い |
| V3 | repository secrets が無い | 画面か殿の `gh api` | 件数 0。workflow の `secrets.` の参照は `GITHUB_TOKEN` だけ |
| V4 | 承認者つき Environment の設定(試しの Environment に秘匿でない仮の値) | claude.ai の Claude・殿(6) | `GET {r}/environments/<名>` の `protection_rules` に `required_reviewers`(殿の account)。使える枝は `main` だけ。`can_admins_bypass` が `false` |
| V4' | 同、実の走りで効く | 殿の push と承認(6) | 承認の前は走りが `waiting`。Reject で失敗、Approve で進む。main でない枝の走りは値に届かぬ |
| V5 | 脆弱性の検査が最初からあり、実に落ちる | 陣(4-3) | 素の head は `security` が成功、仕込んだ各 head は失敗で PR は blocked。`schedule` の走りが 1 回以上 |
| V6 | CODEOWNERS とルールセット | 陣(4-3) | `.github/` を触る PR は code owner の承認まで blocked。CODEOWNERS の errors が空。コードオーナーの承認必須・古い承認の取り消し・必須 `ci`/`security`/`ai-review`/`ci-attest`・App の迂回は `never` |
| V7 | fork の PR の走りの承認 | 画面 | 「Require approval for all external contributors」 |
| V8 | tag を守るルールセット | 画面 | `v*` の作成・更新・削除を縛り、迂回は殿だけ。App の `GET {r}/rulesets` で Active |
| V9 | `ci`・`security` の偽りの否の試し(手順は未設計) | 陣(手順を先に作る) | 書き換えた workflow の同じ名の結果で、落ちた check run を覆してマージできぬ |

付ける手順(V の全部が通った後):

| 順 | 誰 | 手 | 6 つ |
| --- | --- | --- | --- |
| 1 | 家老 | V の値を `lord_reports` に上げる | ― |
| 2 | 陣 | トークン発行の script(`scripts/factory/issue-token`)の差分を用意する(案・未設計。`factory: true` の製品の `git` の発行で求めた時だけ `workflows` を許し、`gh` の発行と本陣には許さぬ。`administration` の拒みは残す)。偽の API の試験と軍師の点検まで。据え付けはせぬ | ― |
| 3 | claude.ai の Claude(押す前に殿の確認) | App の権限の Workflows を Read and write にし、導入先で新しい権限を承認する〔S7〕 | 3(済)・6 |
| 4 | 殿 | sudo で発行の script を 2 の版に据え付ける(打つ 1 行は 2 で用意する)。3 より先にせぬ | 6 |
| 5 | 陣 | `CLAUDE.md` の「push承認の運用」の「`.github/workflows/` を変える枝は殿の push」の字を直す(下の A3 より先)。設計書の権限の表の Workflows の行・「決定済み」の例外の行・雛形の `repo/.github/workflows/README.md` も直す | ― |
| 6 | 陣・殿 | 下の A1〜A5 | 6 |

| # | 付けた後の合格の値 |
| --- | --- |
| A1 | `setup-key-boundary.sh --check` が `RESULT: PASS`(殿) |
| A2 | App の権限に Workflows が足され、Administration は無い |
| A3 | 製品の契約の枝の workflow の注記 1 行の変えが、案Q の形で push できる |
| A4 | その PR は code owner の承認まで blocked。追加の push で承認が外れる |
| A5 | 本陣の発行に `workflows` が無い(発行の script の試験で確かめる。本陣へ workflow を押して確かめぬ) |

戻し方: 先に殿が sudo で発行の script を前の版に戻し、その後に画面で Workflows を「No access」にする〔S7〕。逆の順では、製品の `git` の発行(案Q の push)が App に無い権を頼んで止まる見込み(`docs/factory-design.md` の同じ節)。

## 配線(どこから呼ばれ、何を読むか)

| 物 | 呼ぶ者 | 読む物 |
| --- | --- | --- |
| 雛形 `templates/factory-product/repo/` | code からは呼ばれない。1-4 の写しの手 | 写した先で GitHub が `.github/` を読み、workflow が `scripts/ci/` を呼ぶ。審は base の `docs/review-checklist.md` を読む |
| 雛形の形の試験 `tests/factory/product_template.bats` | 手で `bats` | 雛形の dir の file |
| `scripts/ci/check-test-count.sh` | `ci.yml` の `test` job(`test.sh` の後) | `test.sh` が `test-results/` へ書いた JUnit XML と、PR の時の base の commit の `scripts/ci/test.sh` |
| `ruleset-main.json` | code からは呼ばれない。画面の「Import a ruleset」(2-4) | ― |
| `ruleset-ctr.json` | code からは呼ばれない。画面の「Import a ruleset」(2-5) | ― |
| `ruleset-tag.json` | code からは呼ばれない。画面の「Import a ruleset」(2-6) | ― |
| `--add-project` | 殿の手の 1 行だけ | 登録簿の正本。読み方は据え付け済みの `issue-token` |
| 内部語の関門 `leak_gate.py` | git の push → 全リポジトリ共通の pre-push | 登録簿の正本の `factory: true` と `path`。登録簿に足すだけで効き、入れ直しは要らない |
| 登録簿の正本 `config/projects.yaml` | 手で書く(1-3) | credential helper・`worktree.sh`・`assign-contract`・push の止めの hook・関門・`--add-project` |
| 登録簿の写し(root 持ち) | `--add-project` が置く | `issue-token`・`review-gh`・`review-run` |
| 主な流れの根拠 `config/main_flow_evidence.yaml` | 手で書く(1-3 の「主な流れの値を書く」)・git で追う | 起票の道具 `file-contract`・毎日の読み `test-duty-watch` |

## 元に戻す

- 止める手は、2 つの App の導入先からその repo を外すか、App の Suspend(`docs/factory/github-setup.md` §7)
- 発行の許しを外すには、登録簿のその製品の `factory: true` を外してから、残る製品の id で 3 の 1 行を打つ(一覧に「許しを外す」が出る)。`factory: true` を外すと内部語の関門もその repo を見なくなる。公開の repo で関門を残すなら `leak_scan: true` を付ける
- ルールセットは残してかまわない(殿は迂回できる)
- 公開した repo と履歴は戻せない前提で扱う(削除は 6 つの 1)

## 未確認

| 事柄 | 状態 |
| --- | --- |
| 手元で試した命令 | 1-3 の 1 つ目の確かめ(2026-12-02。今の製品で `OK`、factory でない project で `NG`)・1-5(2026-12-02。今の製品で `GUARDED`、本陣で `NOT GUARDED`)・1-4 の `sed` と持ち主の漏れの照らしの芯(2026-12-05。追われぬ試しの repo で、漏れなしは出力なし、行の無い路を足すと出る)・1-7 の同じ路の照らしと main を進める前の 2 つの確かめ、worktree の中の持ち主の漏れの照らしの芯(2026-12-08。捨ての repo で) |
| 試していない命令 | 1-1・1-2・1-4 の写しと残りの行・1-6・1-7 の fetch と merge・2・3・4・5 |
| 1-7 の順と、2-6 の JSON の読み込み | 通しで打ったことはない |
| 雛形の workflow と script が、新しい repo の上で走って通る・落ちること | 未走 |
| 試験の件数の検査(`check-test-count.sh`)が、実の GitHub Actions の上で走ること(`fetch-depth: 0` の clone・base の worktree) | 未走。形の試験(bats)と、手元の道具(bats・pytest・node・go・unittest)の 0 件と skip の出力の確かめだけ |
| 一度も走っていない status を含むルールセットの読み込み | 未確認(2-4) |
| 2-1・2-2 で installation の ID が変わらないこと | 推定 |
| 2-4 の `actor_id` 5・読み込んだ直後の Enforcement status | 画面で確かめる |
| 2-3 の画面の項目の今の名 | 画面で確かめる |
| `require_extra_approval_for_unattributed_changes`(true)と `required_reviewers`(空) | JSON に入れた(2026-12-05 に読んだ peak-sim のルールセットの値に倣う)。公式の字で意味と読み込みの可否を確かめていない。読み込んだ後の値は 4-3 の読みで見る |
| 審の App の導入を 2 つの repo にした時の審の起こし | 未走 |
| テンプレートの repo 側の設定が写らぬこと | 本手順は空の repo から作るため、設定はすべて 2 で入れる |

## 出典

| 記号 | URL |
| --- | --- |
| S2 | https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/managing-rulesets-for-a-repository |
| S3 | https://docs.github.com/en/apps/using-github-apps/reviewing-and-modifying-installed-github-apps |
| S4 | https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners |
| S5 | https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments |
| S6 | https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule |
| S7 | https://docs.github.com/en/apps/maintaining-github-apps/modifying-a-github-app-registration |

S2・S3 は 2026-12-02、S4〜S7 は 2026-12-04 に読んだ版の字に依る。
