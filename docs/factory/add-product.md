# 製品を足す手順(段階 9)

- 作成: 2026-12-02
- 対象: ファクトリーに 2 つ目以降の製品リポジトリを足す。設計は `docs/factory-design.md` の「決定済み」の「製品の追加(段階9)」
- 方針: 流れは「将軍が用意 → claude.ai の Claude が画面で App の導入先の追加とルールセットの読み込み → 殿が sudo 1 行」。Organization のルールセット(有料)は使わない。App を全リポジトリに入れる形は採らない。GitHub への作成と push は殿の手番
- 確かめの度合い: この手順を、新しい製品で通しで打ったことはない。手元で試した命令と、試していない命令は、末尾の「未確認」に分けて書いた
- `--add-project` は `scripts/factory/setup-key-boundary.sh` の物。本書は commit `c53f1d8` の版と突き合わせた。打つ前に、commit 済みの版であることを確かめる(3)

## 流れ(誰が何を打つか)

| 順 | 誰 | 打つ物 | 節 |
| --- | --- | --- | --- |
| 0 | 殿 | 決める(製品の id・repo の名・公開か否か) | 0 |
| 1-1・1-2 | 殿 | 画面でテンプレートから repo を作る。手元に clone する | 1 |
| 1-3〜1-5 | 将軍 | 登録簿に足す。CODEOWNERS・dependabot・README を製品に合わせて commit する | 1 |
| 1-6 | 殿 | main を push する | 1 |
| 2 | claude.ai の Claude(押す前に殿の承認) | App の導入先に repo を足す。ルールセットを JSON から読み込む | 2 |
| 3 | 殿 | `sudo bash scripts/factory/setup-key-boundary.sh --add-project <id>` の 1 行 | 3 |
| 4 | 殿と将軍 | 最後の確かめ | 4 |

「殿の手は sudo 1 行と画面の承認だけ」にしたいが、いまの作りでは次も殿の手になる: repo の作成、clone、main の push(以上 1)と、4-4 の push。エージェントは GitHub の資格情報を持たず、`main` への push は止めの hook も通さない。

## 0. 始める前に決める

| 決める物 | 縛り |
| --- | --- |
| 製品の id | 英数字で始め、英数字と `.` `_` `-` だけ。64 字まで(`scripts/factory/issue-token` の `PROJECT_ID_RE`) |
| repo の名 | **手元の置き場の末尾の名と同じにする。** push の止めの hook は、worktree の置き場の名と remote の URL の末尾 `<名>.git` が一致する時だけ通す |
| 公開か否か | 公開前は private(設計)。**private の repo でルールセットを使うには GitHub Pro 以上が要る。金銭の判断は殿がこの時に行う** |

以下の命令の `ID`・`REPO`・`OWNER` は、実の値に替えてから打つ。

## 1. 将軍の用意

### 1-1. テンプレートから repo を作る(殿の手番・画面)

テンプレート用リポジトリの中身は、本陣の追われぬ作業場所 `.work/factory-template/` にある。GitHub の Template repository がまだ無ければ、先に殿がこの中身で作る(Template repository の旗は claude.ai の Claude が画面で立てる)。

1. テンプレートの repo の頁で、ファイル一覧の上の「Use this template」→「Create a new repository」〔S1〕
2. 「Owner」に殿のアカウント、repo の名、公開の別を入れ、「Create repository from template」〔S1〕

写るのは既定のブランチのファイルとディレクトリで、履歴は 1 commit から始まる〔S1〕。設定やルールセットが写るという記述は無い〔S1〕。**ルールセットは写らない前提で、2 で読み込む。**

### 1-2. 手元に置く(殿の手番・端末)

殿の鍵の remote は `lord`、エージェントが使う `origin` は登録簿と同じ HTTPS の URL にする。

```bash
OWNER=shun2580
REPO=my-product                                   # 実の repo の名に替える
git clone "git@github-lord:$OWNER/$REPO.git" "$HOME/projects/$REPO"
git -C "$HOME/projects/$REPO" remote rename origin lord
git -C "$HOME/projects/$REPO" remote add origin "https://github.com/$OWNER/$REPO.git"
git -C "$HOME/projects/$REPO" remote get-url --push origin    # 上の HTTPS の URL がそのまま出ること
git -C "$HOME/projects/$REPO" config --get core.hooksPath     # 全リポジトリ共通の hook の置き場が出ること
```

- 最後の行の期待は `~/.config/git/hooks`(を展開した路)。repo の側で別の置き場に上書きされていると、内部語の関門が呼ばれない
- `origin` の URL が別の字(ssh の形など)で出たら、push の止めの hook が通さない。直してから進む

### 1-3. 登録簿に足す(将軍)

`config/projects.yaml` の `projects:` の下に、次の形で足す。**main を push する(1-6)より前に足す。** 内部語の関門は、登録簿に `factory: true` で載った repo の push だけを検めるため。

```yaml
  - id: my-product
    name: "製品の名"
    path: "<手元の置き場の絶対路>"
    priority: medium
    status: active
    factory: true
    remote: "https://github.com/shun2580/my-product.git"
    default_branch: main
```

- `factory: true` は引用符なしで書く。字下げは例のとおり(発行の script は決まった形だけを読む)
- `remote` は `https://github.com/<owner>/<repo>.git` の形。`.git` まで書き、1-2 の `origin` と一字一句そろえる
- `path` の末尾の名は repo の名と同じ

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
```

- 合格の印: `OK <owner>/<repo>` の 1 行

### 1-4. 製品に合わせて直し、commit する(将軍)

#### CODEOWNERS(外し忘れは守りの穴になる)

`.github/CODEOWNERS` の依存の定義の行は、**すべて注記(`#`)になっている。製品が使う言語の行の `# ` を外す。外さなければ、依存の変更が殿の承認を経ずに通る。**

```bash
cd "$HOME/projects/my-product"                    # 実の置き場に替える
for H in PHP Go; do                               # 使う物だけ: PHP JavaScript Go Python Container
    sed -i -E "/^# $H/,/^#\$/ s/^# ([^ ]+ +@shun2580)\$/\1/" .github/CODEOWNERS
    sed -i -E "/^  # $H/,/^  #\$/ s/^  # ([ -])/  \1/" .github/dependabot.yml
done

# 効く行と、repo にある依存の定義を並べて見る(定義のすべてに当たる行があること)
grep -vE '^[[:space:]]*(#|$)' .github/CODEOWNERS
git ls-files | grep -E '(^|/)(composer\.(json|lock)|package(-lock)?\.json|pnpm-(lock|workspace)\.yaml|yarn\.lock|go\.(mod|sum|work)|pyproject\.toml|requirements[^/]*\.txt|(uv|poetry)\.lock|Dockerfile[^/]*|[^/]*compose[^/]*\.ya?ml)$'

# dependabot.yml が YAML として読め、使う ecosystem が並ぶこと
python3 -I -c 'import yaml; print([u["package-ecosystem"] for u in yaml.safe_load(open(".github/dependabot.yml"))["updates"]])'
```

- 雛形に無い言語・定義ファイルは、CODEOWNERS と dependabot.yml の両方に手で足す
- 秘匿値や資格情報を扱う製品のコードの路も、CODEOWNERS の「Product code that handles secrets」の下に足す
- `grep` の 2 行目は、定義ファイルがまだ 1 つも無い製品では何も出ない。それでも使う言語の行は外しておく

#### dependabot.yml

上の繰り返しが、使う ecosystem の塊の `# ` も外す。定義ファイルがルート以外にある時は `directory` を直す。ecosystem ごとに週 1 本の PR になる。

#### README と commit

`README.md` の `{{…}}` を実の値に直す(開示の文は、この製品で本当のことだけを残す)。対象の路を名指しして commit する。**push はしない。**

```bash
cd "$HOME/projects/my-product"                    # 実の置き場に替える
git add .github/CODEOWNERS .github/dependabot.yml README.md
git commit -m "chore: set up code owners, dependency updates and readme" -- .github/CODEOWNERS .github/dependabot.yml README.md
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

将軍が殿に渡す物: 1-4 の差分、1-5 の結果、登録簿に足した塊、3 の前の sha256 の 2 つ。

殿の手番(端末)。**ルールセットを読み込む(2-2)より前に push する。** コードオーナーの規則は、取り込み先のブランチの CODEOWNERS を使う。

```bash
git -C "$HOME/projects/my-product" log --stat lord/main..main     # 中身を見る
git -C "$HOME/projects/my-product" push lord main
```

## 2. 画面の 2 操作(claude.ai の Claude・押す前に殿の承認)

2 つとも、殿の sudo 1 行(3)より前に済ませる。発行の許しが入る時には、App が新しい repo に入っていて、`main` のルールセットも読み込まれている形にする。

### 2-1. App の導入先に新しい repo を足す

1. 右上のプロフィール画像 → Settings → 「Integrations」の下の Applications → Installed GitHub Apps → App(`shun2580-factory-bot`)の「Configure」〔S3〕
2. 「Repository access」は **「Only select repositories」のまま**。「Select repositories」で新しい repo を足し、「Save」〔S3〕
3. 見る物: 一覧が、今までの製品と新しい repo だけであること。「All repositories」を選ばない

installation の ID は、同じ導入に repo を足すだけなので変わらない見込み(推定)。変われば 3 の合否の発行が FAIL になる。

### 2-2. ルールセットを読み込む

読み込む物は本陣の `docs/factory/ruleset-main-protection.json`。

1. 新しい repo の Settings → 「Code, planning, and automation」の下の Rulesets → Rulesets〔S2〕
2. 「New ruleset」の開き → 「Import a ruleset」→ JSON を開く → 中身を確かめて「Create」〔S2〕

画面の値を JSON と突き合わせる。公式は、読み込んだ物が Active になるか否かを書いていない〔S2〕。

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
| 古い承認の取り消し | 入(S-69・2026-12-03) | `dismiss_stale_reviews_on_push` |
| 最後の push の承認・会話の解決 | 切 | `require_last_push_approval`・`required_review_thread_resolution` |
| Bypass list | **Repository admin**・Always allow の 1 つだけ。GitHub App は無い | `bypass_actors`(`actor_id` 5・`RepositoryRole`・`always`) |
| 必須チェック | 無し(段階 5 の後で足す) | (鍵なし) |

- `actor_id` 5 が Repository admin に当たることは、公式の REST の頁では確かめられていない(`docs/factory/ruleset-main-protection.md`)。**画面の字が Repository admin でなければ、直してから保存し、将軍に知らせる**

## 3. 殿の sudo 1 行

打つ場所は、エージェントの pane の外の端末(`docs/factory/setup-key-boundary.md`)。

2 の画面の 2 操作を済ませてから打つ。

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
- sudoers の差分が、足す製品の 2 行(`git`・`gh`)の追加と、呼びの数を書いた注記 1 行(`# <利用者> may run exactly …`。製品が 1 つから 2 つになる時は `two` が `4` に替わる)の差し替えだけで、既にある発行の行の字が変わっていないこと。`*` が無いこと
- 足す id のほかにも新しく許すことになる製品があると、`y` を聞く前にその id を並べて何も変えずに止まる。直し方: 覚えの無い製品なら、誰がいつ登録簿に入れたかを確かめる。その製品の `factory: true` を外し、`config/projects.yaml` の sha256 を取り直してから打ち直す。複数の製品を足す時は、1 つずつ `factory: true` を入れて打つ(外している間は、内部語の関門もその repo を見ない。「元に戻す」の `leak_scan: true`)

替わるのは、登録簿の写し(`/etc/shogun-factory/projects.yaml`)と sudoers(`/etc/sudoers.d/shogun-factory`)の 2 つだけ。

### この時点の合否の読み方

`--add-project` は最後に合否を出し、製品ごとにトークンの発行を実際に打つ。App は 2-1 で新しい repo に入れてあるため、足した製品の `git`・`gh` の発行 2 行は PASS、末尾は `RESULT: PASS` が期待である(新しい製品では実で打っていない)。出る字の形は次のとおり。

```text
  PASS  sudo -n -u ghapp issue-token <id> git: パスワードなしで走り、発行に成功(トークンは表示せず捨てた)
  PASS  sudo -n -u ghapp issue-token <id> gh: パスワードなしで走り、発行に成功(トークンは表示せず捨てた)
RESULT: PASS
```

- FAIL が 1 行でもあれば、4 へ進まない。写しと sudoers は置かれたまま残る
- 発行の 2 行が FAIL の時は、App の導入先の一覧に新しい repo が入って保存されているか(2-1)、行に出た理由、登録簿の `remote` の repo の名を見る。App の導入先を直した後は 4-1 の `--check` で、登録簿を直した後は上の 1 行を打ち直して確かめる

## 4. 最後の確かめ

### 4-1. 鍵の境界と製品ごとの発行(殿)

```bash
cd "$HOME/projects/multi-agent-shogun"
sudo bash scripts/factory/setup-key-boundary.sh --check
sudo -k
```

- 合格の印: `RESULT: PASS`。足した id の `git`・`gh` が「発行に成功」、登録簿の factory でない project が「拒まれる」、「パスワードなしの許可は発行の N 呼びと審の起こし 1 呼びだけ」(審の起こしを据える前は「パスワードなしの許可は発行の N 呼びだけ」。N は factory の製品の数の 2 倍)
- `--check` はトークンを製品ごとに発行して捨てる

### 4-2. 内部語の関門(将軍)

1-5 をもう一度打ち、`GUARDED` を見る。

### 4-3. 初の PR でルールセットを見る(将軍が出し、殿が承認する)

worktree を作る。登録簿の `remote` が `https://github.com/<owner>/<repo>.git` で、repo に `origin` がある時は、`worktree.sh` がその worktree だけに push の設定(push 先は登録簿の HTTPS、credential helper は App の物だけ)を入れる。repo の共通の設定に増えるのは `extensions.worktreeConfig=true` だけで、元の作業場所の push 先は変わらない。

```bash
cd "$HOME/projects/multi-agent-shogun"
ID=my-product                                     # 実の id に替える
WT="$(bash scripts/factory/worktree.sh create "$ID" 1 ruleset-check)"   # 1 は実の issue の番号
git -C "$WT" remote get-url --push --all origin   # 登録簿の HTTPS が 1 行だけ出ること
```

下の表の PR ごとに worktree を 1 つ作り(issue の番号を変える)、worktree の中で 1 か所を直して、路を名指しして commit する。

push は、止めの hook が通す形が 1 つだけである。**1 回の呼びに、次の 1 文だけを、変数を使わず字で打つ**(`&&`・`;`・`$` が入ると止まる)。旗 `git_push_factory_allow` が on であることも要る。

```text
git -C <worktree の絶対路> push -u origin ctr-1-ruleset-check
```

PR は `scripts/factory/pr-write <id> open <ブランチ> <題の file> <本文の file>` で出す(base は登録簿の `default_branch`。送る前に題と本文へ内部語の関門を当てる。`gh-factory` で直に開かない)。閉じるのは `pr-write <id> close <PR番号> <訳の file>`(訳は本文の末尾に足して関門を通す。コメントにせぬ)。次の 2 本を見る。

| PR | 触る物 | 期待 |
| --- | --- | --- |
| A | CODEOWNERS に当たらぬ文書(例 `README.md`) | 承認が無くてもマージできる(承認 0 が効く) |
| B | CODEOWNERS の路(例 `.gitignore`) | 殿のコードオーナー承認までマージできない。承認の後はできる。方法は Squash だけ |

- 将軍の側では `gh-factory <id> pr view <番号> --repo <owner>/<repo> --json reviewDecision,mergeStateStatus` で、App の身から見た状態を残す
- **A も B も同じ状態なら不合格**(承認 0 とコードオーナーの両立ができていない)。マージせず、殿に知らせる
- 殿の画面には迂回の手が出ることがある。B の合否は、迂回を使わずに見る
- マージは殿が行う(ダークの自動マージは段階 8)

### 4-4. App の main への直の push が拒まれ、殿の迂回は通る(殿の手番・端末)

エージェントは打たない(止めの hook が `main` への push を通さない。回り道もしない)。同じ空の commit を、先に App の身で、次に殿の鍵で push する。違いが身元だけになる。

```bash
OWNER=shun2580
REPO=my-product                                   # 実の repo の名に替える
D="$HOME/projects/$REPO"
H="$HOME/projects/multi-agent-shogun/scripts/factory/git-credential-shogun-factory"
URL="https://github.com/$OWNER/$REPO.git"
git -C "$D" ls-remote --get-url "$URL"            # URL がそのまま出ること(別の字なら、次を打たない)
git -C "$D" fetch lord
C="$(git -C "$D" commit-tree 'lord/main^{tree}' -p lord/main -m 'chore: check the main branch ruleset')"

# 1) App の身で。拒まれるのが合格
GIT_TERMINAL_PROMPT=0 git -C "$D" -c credential.helper= -c credential.helper="$H" -c credential.useHttpPath=true push "$URL" "$C:refs/heads/main"
echo "exit=$?"
```

- 合格の印: `exit` が 0 でなく、理由がルール(PR が必須)の違反であること。認証の失敗や「non-fast-forward」で落ちた時は、**確かめになっていない**
- **通ってしまったら不合格。** 2) を打たず、App を Suspend し(`docs/factory/github-setup.md` §7)、将軍に知らせる。`main` に入るのは空の commit 1 つ

1) が合格の時だけ、2) を打つ。

```bash
# 2) 殿の鍵で。通るのが合格(迂回が効く)。上と同じ端末で続けて打つ
git -C "$D" push lord "$C:refs/heads/main"
echo "exit=$?"
```

## 配線(どこから呼ばれ、何を読むか)

行の番号は 2026-12-02 に読んだ時の物。`setup-key-boundary.sh` は commit `c53f1d8` の版の番号。

| 物 | 呼ぶ者(file:line) | 読む物(file:line) |
| --- | --- | --- |
| `--add-project` | 殿の手の 1 行だけ。ほかの script は呼ばない。`scripts/factory/setup-key-boundary.sh:956`(引数)→ `:980`(呼び)→ `:934`(`run_add_project`) | 登録簿の正本 `config/projects.yaml`(`:131`・`:507`)。読み方は据え付け済みの `issue-token`(`:497` の `preflight_add`)。sudoers の中身は `:162`、合否は `:798` |
| テンプレート `.work/factory-template/` | code からは呼ばれない。殿が GitHub に Template repository として置き、画面の「Use this template」で使う(1-1) | `.github/CODEOWNERS`・`.github/dependabot.yml` は GitHub が読む。`# ` を外すのは 1-4 の手 |
| ルールセットの JSON | code からは呼ばれない。画面の「Import a ruleset」(2-2)。手順は `docs/factory/ruleset-main-protection.md:20-21` | `docs/factory/ruleset-main-protection.json:1-37` |
| 内部語の関門 `leak_gate.py` | git の push → 共通の pre-push(`scripts/githooks/common/pre-push:256-261`)。写しを置くのは `scripts/githooks/common/install.sh:37-39` | 登録簿の在り処 `leak_gate.root`(`scripts/githooks/common/leak_gate.py:287-309`)→ 正本の `factory: true` と `path`(`:312-337`)。対象の判定は `:381-387`。登録簿に足すだけで効き、入れ直しは要らない |
| 登録簿の正本 `config/projects.yaml` | 手で書く(1-3) | `scripts/factory/git-credential-shogun-factory:97,100-145`(remote から id)・`scripts/factory/worktree.sh:41,53-86`(path・default_branch)・`scripts/pretooluse_git_push_block.sh:112,319-325`(push 先の一致)・関門・`--add-project` |
| 登録簿の写し(root 持ち) | `--add-project` が置く | `scripts/factory/issue-token:99-132`(設定の `REGISTRY_PATH`)・`:156-205`(`factory: true` と remote) |
| 発行の呼び | `scripts/factory/git-credential-shogun-factory:150-155`(git)・`scripts/factory/gh-factory:58-62`(gh) | sudoers の行(製品の id まで固定) |
| worktree の push の設定 | `scripts/factory/worktree.sh` の `create` が呼ぶ `configure_worktree_credentials` | 登録簿の `remote`。helper の雛形は `scripts/factory/git-credential-shogun-factory` の頭の注記(push 先の指定は `worktree.sh` が足す) |
| push の止めの通し条件 | PreToolUse hook | `scripts/pretooluse_git_push_block.sh:110-113`(旗と置き場)・`:265-279`(条件)・`:296-343` |

## 元に戻す

- 止める手は、App の導入先からその repo を外すか、App の Suspend(`docs/factory/github-setup.md` §7)
- 発行の許しを外すには、登録簿のその製品の `factory: true` を外してから、残る製品の id で 3 の 1 行を打つ(一覧に「許しを外す」が出る)。`factory: true` を外すと内部語の関門もその repo を見なくなる。公開の repo で関門を残すなら `leak_scan: true` を付ける
- ルールセットは残してかまわない(殿は迂回できる)

## 未確認

| 事柄 | 状態 |
| --- | --- |
| 手元で試した命令 | 1-3 の登録簿の確かめ(今の製品で `OK`、factory でない project で `NG`)・1-5(今の製品で `GUARDED`、本陣で `NOT GUARDED`)・1-4 の `sed`(テンプレートの写しで、効く行と ecosystem が増え、YAML として読めた) |
| 試していない命令 | 1-1・1-2・1-6・2・3・4-1・4-3・4-4。GitHub と sudo に触れるため |
| 3 の時点で足した製品の発行が PASS になること | 推定(2-1 で App を入れた後に打つ。新しい製品では打っていない) |
| 2-1 で installation の ID が変わらないこと | 推定 |
| 2-2 の `actor_id` 5・読み込んだ直後の Enforcement status | 画面で確かめる |
| 承認 0 とコードオーナー承認の両立・殿の迂回・App の直の push の拒否 | 4-3・4-4 で実で見る(公式の記述では答えが出ない。`docs/factory/github-setup.md` の D4・D5) |
| テンプレートから作った repo の repo 側の設定(Squash のみ・マージ後のブランチの削除など) | 写るという記述は無い〔S1〕。設計はマージ後の作業ブランチの自動削除を決めているが、この手順の画面の 2 操作に入っていない |

## 出典

読んだ日: 2026-12-02。

| 記号 | URL |
| --- | --- |
| S1 | https://docs.github.com/en/repositories/creating-and-managing-repositories/creating-a-repository-from-a-template |
| S2 | https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/managing-rulesets-for-a-repository |
| S3 | https://docs.github.com/en/apps/using-github-apps/reviewing-and-modifying-installed-github-apps |
