# 登録簿(config/projects.yaml)の欄の案

- 作成: 2026-12-02(足軽5・subtask_333a)。**案だけ**。`config/projects.yaml` は変えておらず、peak-sim にも何も書いていない
- 注: `config/projects.yaml` は `.gitignore` の許可リスト方式で追跡されていない(`git check-ignore` で確認)。この案は適用の時に家老・将軍が手で当てる
- 根: peak-sim の読み取り(`git remote -v`・`symbolic-ref`・`composer.json`・`phpunit.xml`・`docker/README.md`・`README.md`・`context/peak-sim.md`)。peak-sim へは書かず、fetch もしていない

## 殿が決めること(先頭)

1. **security_tools の選び**(案: `gitleaks`・`composer-audit`・`actionlint`・`zizmor`)。下の「security_tools の根と選び」の表から選ぶ。特に次の 2 点:
   - `phpstan`: 設計書の PHP の候補に挙がるが、`context/peak-sim.md` の守ること 8 は「型は簡易推論、PHPStan/Larastan は使わない(D15・D16)」と書く。これは製品(ツール本体)の型推論の方針の文に読めるが、CI の検査として入れてよいかは読みが割れる。**未確定**として案から外した
   - `semgrep`・`codeql`: 言語をまたぐ静的解析。CodeQL は private の repo で使えるかをプランで確かめよ、と設計書にある。個人アカウントの private repo での提供は公式の記述から確かめられなかった(`docs/factory/github-setup.md` の U1 と同じ事情)。案から外し、選ぶなら殿の手番
2. **check_command のホストからの呼び方**(**未確定**): 登録簿に書いた値はコンテナの中で走らせる形。peak-sim は PHP と Composer を Docker だけで動かす(`context/peak-sim.md` の守ること 9・D19、`docker/README.md`)ため、足軽の作業場所(ホスト)でそのまま打っても動かない。決めること:
   - ホストからは `docker compose` で包む。包みの形は下の「check_command の根と未確定の部分」の候補から選ぶか、peak-sim に 1 本の検査用スクリプトを足す(peak-sim に書くのは別の仕事)
   - PHP 8.2 と 8.3 の**両方**で通すと `docker/README.md` が求める。登録簿の `check_command` は 1 本の文字列で、版の行列を持てぬ。両方を 1 本に包むか、CI 側で行列にするかを決める
3. **`factory: false` を他の製品に明記するか**: この案は peak-sim 以外に欄を足さぬ(欄が無い=ファクトリーの対象外、と読む前提)。「欄が無い」を対象外と読む実装になっているかを、読み手のスクリプト側で確かめるか、明記したければ他の製品に `factory: false` を足す(足す案の diff は下)
4. **remote に殿の GitHub のハンドルを書く**: `remote` の `<owner>` は peak-sim の `git remote -v` から取ったため、殿のハンドル(`shun2580`)がそのまま入る。登録簿は追跡されておらぬので公開されぬが、書いてよいかの確認

## 登録簿に足す欄の案(unified diff)

全文の diff を `.work/cmd333a/registry.diff` に置いた(下はその写し)。peak-sim の欄だけを足す。他の製品は無変更。

```diff
--- a/config/projects.yaml
+++ b/config/projects.yaml
@@ -4,6 +4,12 @@
     path: "/home/<あなたの利用者名>/projects/peak-sim"
     priority: high
     status: active
+    factory: true
+    remote: "https://github.com/shun2580/peak-sim.git"
+    default_branch: main
+    check_command: "composer install && vendor/bin/phpunit"  # コンテナの中で走らせる形。ホストからの呼び方は未確定
+    language: php
+    security_tools: [gitleaks, composer-audit, actionlint, zizmor]  # 案。選びは殿の手番
   - id: portforio-v2
     name: "ポートフォリオサイト(Next.js・Vercel デプロイ済)"
     path: "/home/<あなたの利用者名>/projects/portforio-v2"
```

欄の名は家老の取り合わせのとおり(`factory`・`remote`・`default_branch`・`check_command`・`language`・`security_tools`)。足した後も YAML として読め、元のキーが全部残ることは、写しで確かめた(`.work/cmd333a/verify.log`)。

### 他の製品に `factory: false` を明記する場合(任意の案)

```diff
   - id: portforio-v2
     ...
     status: active
+    factory: false
   - id: time-slot-reservation-api
     ...
     status: active
+    factory: false
   - id: advisory-runbook
     ...
```

設計書の「対象外」は go-harvester(登録簿に無い)と将軍環境リポジトリ(登録簿に無い)。portforio-v2・time-slot-reservation-api・advisory-runbook を対象外と明記するかは、家老・将軍の判断(上の 3)。この案では advisory-runbook の欄には触れぬ。

## 各値の根

| 欄 | 値 | 根(読んだ物) | 確かさ |
| --- | --- | --- | --- |
| `factory` | `true` | 設計書「対象範囲」: 最初に流す製品は peak-sim | 確定 |
| `remote` | `https://github.com/shun2580/peak-sim.git` | peak-sim の `git remote -v` の `origin` は `git@github-lord:shun2580/peak-sim.git`(SSH の別名)。owner=`shun2580`、repo=`peak-sim`。GitHub App が使う HTTPS の形(`https://github.com/<owner>/<repo>.git`)に直した | 確定(owner/repo は remote の字のまま)。remote の別名 `github-lord` は殿の鍵の宛先で、App の宛先とは別 |
| `default_branch` | `main` | `git -C … symbolic-ref refs/remotes/origin/HEAD` = `refs/remotes/origin/main`。現在の枝も `main`。読むだけ・fetch せず | 確定(ローカルの参照による。リモートの実の既定枝は GitHub で見ておらぬ) |
| `language` | `php` | `composer.json` の `require.php` = `^8.2`。`context/peak-sim.md` の守ること 8 | 確定 |
| `check_command` | `composer install && vendor/bin/phpunit` | 下の節 | コンテナの中の形は確定。ホストからの形は**未確定** |
| `security_tools` | `[gitleaks, composer-audit, actionlint, zizmor]` | 下の節 | **案**。選びは殿 |

## check_command の根と未確定の部分

読んだ物:

- `docker/README.md`「Running the tool's tests」: PHP 8.2・8.3 それぞれで `docker compose -p <名> exec php-dev sh -c "composer install && vendor/bin/phpunit"`。`-p <名>` で並列の実行の衝突を避ける
- `phpunit.xml`: テストスイートは `Unit`(`tests/Unit`)と `Acceptance`(`tests/Acceptance`)。`failOnSkipped="true"`・`failOnWarning="true"`・`failOnRisky="true"`・`failOnIncomplete="true"` で、SKIP や警告があると失敗する(陣の「SKIP=FAIL」の規則と合う)
- `composer.json`: `require-dev` に `phpunit/phpunit ^11.5`。`scripts` 欄は無い。peak-sim の根に `Makefile` は無い
- `scripts/run-tests-logged.sh <compose-project> [--out-dir=…] [--suites=…] [--versions=8.2,8.3]`: 8.2 と 8.3 の両方でスイートを走らせ、環境の詳細を消したログを `--out-dir`(既定 `docs/research`)に書く。終了コードは PHPUnit のもの。ホストから呼べる既存の包みで、両版を 1 本で通せるが、**ログを書く副作用**がある

ホストからの呼び方の候補(どれも未確定・推し量りでなく、読んだ物から組んだ形):

| 案 | 形 | 利点 | 欠点 |
| --- | --- | --- | --- |
| A | `scripts/run-tests-logged.sh <契約ごとの名> --out-dir=<一時の置き場>` | 既存・両版を通す・環境の詳細を消す | ログを書く。`<契約ごとの名>` と `--out-dir` を呼び手が埋める必要があり、登録簿の固定の 1 文字列にならぬ |
| B | `docker compose` の 2 版分を `&&` で並べた 1 行 | 副作用が少ない | 長く、`-p` の名の衝突の扱いを呼び手が持つ |
| C | peak-sim に検査用の 1 本のスクリプトを足し、登録簿はそれを指す | 登録簿が単純になる | peak-sim に書く別の仕事(今回の範囲外) |

テストが MySQL を要するかは、読んだ範囲では分からぬ(`docker/compose.yaml` は `php-dev` が `mysql` に `depends_on`)。`docker/README.md` は、ツール本体の試験は fixtures に事前に書き出した JSON を読み、fixture app の `artisan` を呼ばぬ、と書く。**DB の要否は未確認**。

## security_tools の根と選び

設計書「道具の候補」の表と、peak-sim の実際の状態から:

| 名(案の綴り) | 設計書の表での対象 | peak-sim での当てはまり(読んだ物) | 案に入れるか |
| --- | --- | --- | --- |
| `gitleaks` | 秘匿値 | 言語を問わぬ。`context/peak-sim.md` は「commit 前に秘匿値が無いことを確かめる」と書く | 入れる |
| `composer-audit` | PHP: PHPStan、composer audit | `composer.json`・`composer.lock` がある。依存は `nikic/php-parser` と `phpunit`(dev)の 2 つで範囲は狭い | 入れる |
| `actionlint` | GitHub Actions の定義 | peak-sim の根に `.github/` は**まだ無い**(CI を書く時から効く) | 入れる(CI を書く時から) |
| `zizmor` | GitHub Actions の定義 | 同上 | 入れる(同上) |
| `phpstan` | PHP | `context/peak-sim.md` に「PHPStan/Larastan は使わない(D15・D16)」。読みが割れる | 入れず(**未確定**・殿) |
| `semgrep` | 言語をまたぐ静的解析 | 無料の範囲や PHP の規則集の確かめは未実施 | 入れず(選ぶなら殿) |
| `codeql` | 言語をまたぐ静的解析 | private の repo の提供は未確認 | 入れず(選ぶなら殿) |
| `dependabot` | 依存関係の通知 | CI の検査ではなく通知の仕組み。登録簿の `security_tools` には入れず、`.github/dependabot.yml` と CODEOWNERS の別の仕事 | 入れぬ |

注: 登録簿の綴り(`composer-audit` など)は案で、読み手のスクリプトが読む名と合わせる必要がある。読み手の実装(cmd_333 の他のサブタスク)の綴りに合わせて直す。

## 変えたい点(家老の取り合わせとの違い)

なし。欄の名・値の形は取り合わせのとおり。
