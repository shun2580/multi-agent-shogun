# 鍵の境界の設定手順(殿が手で打つ)

GitHub App の秘密鍵を、エージェントの利用者から読めない場所に置き、トークンの発行だけをエージェントに許すための設定手順。設計の根拠は `docs/factory-design.md` の「鍵の境界(2026-12-02 決定)」。

- **陣(エージェント)はこの手順の命令を一つも打たない。** sudo・useradd・visudo・chown・`/etc` と `/usr/local` への書き込みは、すべて殿の手番。
- 命令は上から順に、そのまま写して打てる。`$` は打たない。`#` で始まる行は説明。
- 打つ場所は、**エージェントの pane の外にある別の端末**。sudo の認証は端末ごとに 15 分残る(sudo-rs の man `sudoers(5)`「timestamp」)。エージェントの pane の中で(`!` 前置きなどで)sudo を打つと、その間にエージェントも同じ端末で sudo を使えてしまう。
- 手順の途中で出る確認の出力に、鍵の中身・トークンの中身は出ない形にしてある。出てしまう命令は書いていない。
- `<あなたの利用者名>` は、陣(エージェント)を動かす自分の Linux の利用者名に替える(`id -un` で出る)。`~/` はその利用者の home で、命令はその利用者のまま打つ(root の殻では `~` が `/root` を指す)。sudoers の中では `~` が使えないので、4-1 の中身は利用者名を替えてから書く。

## この機の版(2026-12-02 に読み取りだけで確かめた)

| 項目 | 実測 |
| --- | --- |
| OS | Ubuntu 26.04 LTS |
| 今効いている `sudo` / `visudo` | **sudo-rs 0.2.13**(`/usr/bin/sudo` → `/etc/alternatives/sudo` → `/usr/lib/cargo/bin/sudo`) |
| 元の sudo | 1.9.17p2 も入っている(`/usr/bin/sudo.ws`・`/usr/sbin/visudo.ws`)。切り替えても同じ sudoers が通る |
| `install`・`shred` | uutils coreutils 0.8.0 |
| `openssl` | 3.5.5 |
| `/home/<あなたの利用者名>` の権限 | 0750 |
| WSL の Windows 連携(interop) | **有効**。`wsl.exe`・`cmd.exe`・`powershell.exe` が PATH にある |

sudo-rs と元の sudo では、`sudo -l` の出力の字面などが少し違う。本書の「期待する出力」は**形の目安**で、一字一句は版による。見るべきは、各手順に書いた「合格の印」。

## 殿の手番(一覧)

| 番号 | 殿がやること | 殿が決めること |
| --- | --- | --- |
| 0 | sudo が全般にパスワード要求のままか確かめる。WSL の穴(0-2)を見る | **WSL の Windows 連携を切るか(0-2)** |
| 1 | ユーザー `ghapp` を作る | ― |
| 2 | 鍵を `ghapp` の置き場へ移し、元を消す | ― |
| 3 | スクリプト・設定・登録簿の写し(root 持ち・`/etc/shogun-factory/projects.yaml`)を置く | ―(登録簿の置き方は家老の裁きで確定。3-3) |
| 4 | sudoers の 1 行を書く | 許す project の範囲(今は peak-sim だけ。sudoers の引数も peak-sim に固定) |
| 5 | 動くことと、拒まれることを確かめる | ― |
| 6 | (やめる時だけ)元に戻す | ― |

### 打つ行を作る時の予告

この節の行(一括の据え付け・`--check`・`--add-project`・写し直し)を殿へ渡す時は、出る差分・呼ばれる script・`y` の問いの数を、正本の commit の差でなく**据え付け済みの物との比べ**で全部予告する。手順の全文は [setup-reviewer.md](setup-reviewer.md) の「打つ行を作る時の予告(据え付け済みとの比べ)」。要点:

- 行を作る時に、読みだけの道具(`sudo` 不要)を打ち、出力(差が出る file・呼ばれる script・`y` の問いの数・終わりの `diffs: N  files: …  scripts: …  y-prompts: N` の 1 行)を渡す行の file に貼る。

  ```bash
  cd ~/projects/multi-agent-shogun && scripts/factory/preview-install
  ```

- **製品を足す行の予告は `--add-project <id>` を付けて打つ**(`scripts/factory/preview-install --add-project <id>`)。対象は、足す行と、その後の `--check` の 2 本(`setup-key-boundary.sh`・`setup-reviewer.sh`)。
  - 差に数えるのは、足す行が替える物: 登録簿の写し・sudoers(据え付け済みの sudoers は読まず、登録簿の写しの比べから推す。足される呼びは `+ allow:` の行)・読めぬ版の時の `issue-token`。
  - `STOP:` と終了コード 2 は、script が `y` の前に止まる形(登録簿に `<id>` が無い・発行に使えぬ項・`<id>` のほかにも新しく許す)か、境界が据わっておらぬ形。予告は出ず、渡す行も無い。陣が直して打ち直す(殿の判じには掛けぬ)。
  - `note:` の行(この行で入らぬ `issue-token` の差・`setup-reviewer.sh --check` が `FAIL` になる審の file)が出たら、そのまま行を渡さず、打つ順を先に決める。
- 予告はその出力だけに拠る。止める印は「予告に無い差が出た・予告より多い `y` の問いが出たら、`y` を打たず止める」と書く。
- 殿の判じに掛けるのは `STOP:` の行(読めぬ・終了コード 3 で止まり予告は出ぬ)だけ。その旨を行に書いて殿の判じを仰ぐ。`not compared:` の行(鍵・sudoers・内部語の一覧など値の file)は毎回出るゆえ、打つ行に名を書くだけで殿の判じには掛けぬ(差の有無は予告できぬ旨と、`y` の数には響かぬ旨を添える)。
- 予告を作ってから殿が打つまでの間に本陣の main が動いたら、打つ前に道具を打ち直す。
- 登録簿の写し(`/etc/shogun-factory/projects.yaml`)に差があると、`setup-reviewer.sh` が `--add-project` を中から呼び、`y` の問いが増える。この数も出力に含まれる。
- **殿の端末の手は 1 行にまとめられる(`scripts/factory/install-guided`)**。予告・sha256 の照合・止めの判断(予告に無い差・`y` の数の違い)を script が行い、揃った時だけ決まった形の `sudo` の行を打つ。陣は `scripts/factory/install-guided prepare <期待の file> --add-project <id>`(`sudo` なし)で期待の file を作り、殿は `prepare` が出す 1 行を打つ(頭で系の `sha256sum` が `install-guided` 自身の字を照らし、合えば `scripts/factory/install-guided run <期待の file>` が起きる。`sha256sum` が `FAILED` を出したら打たずに陣へ知らせる)。`y` は殿が自分で答える。この節の「製品を足す行」と `--check` の 2 本・`sudo -k` を、この 1 行が順に打つ。使い方・止まる条件・止まった時の見方は [setup-reviewer.md](setup-reviewer.md) の「殿の手を 1 行にまとめる(`install-guided`)」。`first setup-key-boundary.sh …`(写し直しの行を先に打つ形)と `note:` が出る形は、この道具の形に入らぬ(`prepare` が作らず止まる)ので、行を手で渡す。
- 据え付け済みの `issue-token` が正本と違い、上の `--add-project` では差し替わらぬ時は、出力の `flow:` の行が `first setup-key-boundary.sh …` になる。**写し直しの行(在らぬ `.pem` の路を渡す形。鍵は替わらぬ)を先に**渡し、審の file にも差があれば審の行をその後に渡す。終わりの 1 行の `scripts:` は打つ順で並び、`y-prompts:` はその合計。この順を逆にすると `y` の数が予告と合わぬ。写し直しの行で `issue-token`・登録簿の写し(と、無い時だけ `issue-token.conf`)が入り、sudoers は比べない。

## 一括のスクリプトで打つ(1〜5 節をまとめて)

1〜5 節の手は、`scripts/factory/setup-key-boundary.sh` の 1 行でも打てる。**0 節の確認は先に済ませる。** 打つ場所は上と同じく、エージェントの pane の外の端末。

```bash
cd ~/projects/multi-agent-shogun

# 打つ前に、スクリプトと正本が commit 済みの物のままかを見る(エージェントが書ける場所にあるため)
git status --short scripts/factory
git log -1 --format='%h %s' -- scripts/factory/setup-key-boundary.sh

# 据え付け(これから行うことの一覧が出る。y の時だけ進む。<…> は実の路に替える)
sudo bash scripts/factory/setup-key-boundary.sh '<秘密鍵の .pem の路>'

# App ID と installation ID を入れる(<…> を実の数字に替える)
sudo sed -i -e 's/^APP_ID=.*/APP_ID=<App ID>/' -e 's/^INSTALLATION_ID=.*/INSTALLATION_ID=<installation ID>/' /etc/shogun-factory/issue-token.conf

# 確かめだけ(何も変えぬ)。終わったら認証の記録を捨てる
sudo bash scripts/factory/setup-key-boundary.sh --check
sudo -k
```

- 最後の行が `RESULT: PASS` なら合格、`RESULT: FAIL` なら上の `FAIL` の行を見る。ID を入れる前は「発行は未確認」の添え書き付きの PASS になる。
- ID を入れた後の `--check` は、発行の呼びごと(製品ごとに `git` と `gh`)に短命のトークンを発行する(表示せず捨てる)。
- 何度打っても同じ形になる。途中で止まったら、理由を直して同じ行を打ち直す。元の `.pem` が消えた後の打ち直しは、据え付け済みの鍵をそのまま使う(一覧にその旨が出る)。
- 3-4 の「写し直し」もこの行で行える。据え付け済みの script・登録簿との差分が一覧に出るので、**読んでから** `y` を打つ。
- sudoers の「元の利用者」は、`sudo` を打った利用者(`<あなたの利用者名>`)になる。
- 手で打つ手順と違う所: 元の `.pem` は元の利用者の権で消す(この節の行が行う)。`/mnt` の下(Windows のドライブ)なら `rm`、それ以外は `shred -u`。sudo の確かめは、認証の記録を使わない `sudo -k -n …` の形。
- `shred` が失敗した時は、そこで `FAIL` で止まる(鍵の写しは済んでいる)。`shred` は消す前に名を `0` の並びへ変えて行くので、元の置き場に残りがあれば、その路が表示される。**スクリプトは残りを消さない。** 確かめて消してから、同じ行を打ち直す(据え付け済みの鍵をそのまま使って先へ進む)。

## 製品を足す(`--add-project`)

境界を据えた後で、トークンを出してよい製品を 1 つ足す手。先に、登録簿 `config/projects.yaml` のその製品に `factory: true` と `remote: "https://github.com/<owner>/<repo>.git"` が入っていること。GitHub 側で App をその repo にも入れる手は、画面で行う(`docs/factory/github-setup.md`)。

ファクトリーの製品でない repo(契約・PR の流れに載せぬ)に push の権だけを出す時は、`factory` を付けず、引用符なしの `push_via_app: true` と同じ形の `remote` を入れる。この項に許すのは `git` の 1 呼びだけで、`gh` は出さない(issue・PR の権が要らないため)。

App をその repo に入れる前に打つと、ID を入れた後の合否で、その製品の発行の行が `FAIL` になる(写しと sudoers は置かれたまま)。App を入れてから `--check` を打てばよい。

打つ場所は上と同じく、エージェントの pane の外の端末。

```bash
cd ~/projects/multi-agent-shogun

# 打つ前に、スクリプトと正本が commit 済みの物のままかを見る
git status --short scripts/factory      # 何も出ないこと
sha256sum scripts/factory/setup-key-boundary.sh scripts/factory/issue-token config/projects.yaml    # 将軍が渡した 3 つと同じこと

# 製品を足す(<id> は登録簿の id)
sudo bash scripts/factory/setup-key-boundary.sh --add-project <id>
sudo -k
```

- 替えるのは 2 つ: 登録簿の写し(`/etc/shogun-factory/projects.yaml`)と sudoers(`/etc/sudoers.d/shogun-factory`)。鍵・設定は替えない。発行の script は、据え付け済みの版が `<id>` の項を読めず、正本の版なら読める時に限って差し替える(一覧が 3 つになり、script の差分が `y` の前に出る。**読んでから** `y` を打つ)。途中で止まれば 3 つとも前の内容へ戻る。
- `y` の前に script が出す「正本 sha256」(登録簿の写し。発行の script を差し替える時はその分も)が、打つ前に照らした値と同じことを見る。違えば `y` を打たない。
- `y` の前に、発行を許す製品の増減と、2 つの前後の差分が出る。sudoers は登録簿の `factory: true` の製品と `push_via_app: true` の項の全部から作り直す。`y` 以外は何も変えずに止まる。
- **新しく許すのは `<id>` だけ。** ほかにも新しく許すことになる `factory: true`・`push_via_app: true` の項があれば(許し済みの push だけの項に `gh` が増える場合も)、`y` を聞く前にその id を並べて何も変えずに止まる。直し方: 覚えの無い製品なら、誰がいつ登録簿に入れたかを確かめる。その製品の `factory: true` を外してから打ち直す。複数の製品を足す時は、1 つずつ `factory: true` を入れて打つ。
- `<id>` が既に許されていて、新しく許す物が無い時は進む(打ち直し・製品を外す時)。許しを外すだけの変更は止めない。
- sudoers は、製品ごとに `git` と `gh` の 2 行(`push_via_app` だけの項は `git` の 1 行)を、引数まで字で並べる(wildcard は使わない)。登録簿の末尾に足した製品の行は上に増え、既にある行の字は変わらない。
- 止まる場合: `<id>` が登録簿に無い・`factory: true` でも `push_via_app: true` でもない・`remote` が無いか `https://github.com/…` でない・`factory: true` の他の製品に使えない物がある・境界がまだ据わっていない。
- sudoers の下書きは `visudo -cf` を通ってから置く。置いた後の全体の `visudo -c` が通らなければ、sudoers も登録簿の写しも前の内容へ戻る。
- sudoers を前の内容へ戻せなかった時は、`FAIL` の行にその旨が出て、前の写しの路(`/run` の下)と手で戻す 1 行が表示される。再起動で写しが消える前に戻す。
- 最後に `--check` と同じ合否が出る。見るのは、製品ごとの発行・登録簿の `factory` でない project が拒まれること・パスワードなしの許可が発行の呼びだけであること。審のレビューの境([reviewer-interface.md](reviewer-interface.md) の 1-5)を据え付けた後は、陣の利用者の `(factory-review)` の `/usr/local/lib/shogun-factory/review-run ""`(引数なし)の 1 呼びも許し、合格の行は `パスワードなしの許可は発行の N 呼びと審の起こし 1 呼びだけ` になる。引数なしの印 `""` が無い形・引数つき・別の身元・別の路は `FAIL`。
- 同じ `<id>` で二度打っても同じ形になる(一覧は「据え付け済みと同じ」になる)。
- 製品を外す時は、登録簿の `factory: true`(または `push_via_app: true`)を外してから、残る製品の `<id>` でこの行を打つ(一覧に「許しを外す」が出る)。

### 本陣(multi-agent-shogun)を足す

先に GitHub の画面で App を本陣の repo に入れてから打つ。

```bash
sudo bash scripts/factory/setup-key-boundary.sh --add-project multi-agent-shogun
```

期待する出力(要る行だけ):

- `y` の前: `+ 新しく許す: multi-agent-shogun(profile: git)`。初回は `1. 発行の script を正本の版へ差し替える` を含む 3 つの手と、その差分。登録簿の写しの差分には、本陣の項のほか、写しをまだ置き直していない行があれば一緒に出る(覚えの無い行があれば `y` を打たない)
- `y` の後: `PASS  sudo -n -u ghapp issue-token multi-agent-shogun git: …発行に成功`・`PASS  拒まれる: push だけの project: multi-agent-shogun gh`・`PASS  パスワードなしの許可は発行の 3 呼びだけ`(許す製品が peak-sim と本陣の時。審の起こしが据わった後は `…発行の 3 呼びと審の起こし 1 呼びだけ`)・最後の行が `RESULT: PASS`
- App を本陣に入れる前に打つと、本陣の `git` の発行の行だけが `FAIL` になる。入れてから `sudo bash scripts/factory/setup-key-boundary.sh --check` を打つ

発行の script の a95a221 の版が据わった後は、`factory: true` の製品の `git` の発行が `workflows` の権を頼む(殿の決め 2026-12-07 factory89 ①。`.github/workflows/` を変える製品の契約の枝を押すため)。`gh` の発行と本陣の発行は頼まないので、その token は `workflows` の権を持たず、本陣で `.github/workflows/` を変える commit を含む push は GitHub に拒まれる。据わる前の版の token はどれも `workflows` の権を持たず、製品でも同じく拒まれる。

## 0. 始める前の確認

### 0-1. いまの sudo が、パスワードなしで何でも通る形になっていないこと

**何のため**: エージェントは殿と同じ Linux ユーザーで動く。殿のユーザーが「パスワードなしで何でも sudo できる」設定(`NOPASSWD: ALL`)だと、エージェントは sudo で鍵を直接読めて、境界が最初から無い。WSL の Ubuntu では、使い勝手のためにこの設定にしてある例が多い。

```bash
# 認証の記録を捨てて、パスワードなしの sudo が通らないことを確かめる
sudo -k
sudo -n true
echo "exit=$?"
```

- **合格の印**: `sudo -n true` が失敗し(`a password is required` 系のメッセージ)、`exit=1` になる。
- 通ってしまう(`exit=0`)なら、その設定を先に直す。どの行が原因かは次で探す。

```bash
sudo grep -rn NOPASSWD /etc/sudoers /etc/sudoers.d/
id
```

`NOPASSWD: ALL` の行が出たら、`sudo visudo -f <その行があるファイル>` で外すか、パスワード要求付きに直す。直すまで次へ進まない。

出典: `sudo(8)` の `-k`(認証の記録を捨てる)・`-n`(入力を求めない。要る時は失敗)、`sudoers(5)` の「PASSWD and NOPASSWD」。

### 0-2. WSL の穴: Windows 側から root で入れる

**何のため**: この機は WSL2 で、Linux 側から Windows の `wsl.exe` を呼べる。`wsl.exe` は `--user`(`-u`)で、パスワードなしに任意のユーザー、つまり root で、同じ Linux の中のコマンドを走らせられる(公式: [basic commands の「Run as a specific user」](https://learn.microsoft.com/windows/wsl/basic-commands))。**エージェントがこれを打てば、sudoers を通らずに `ghapp` の鍵を読める。** sudoers で守った境界が、この一手で素通りになる。

**陣は、この呼びを実際には打って確かめていない**(権限の突破の試験にあたるため)。公式の文書にある挙動と、`wsl.exe` が PATH にあることからの推定。`.claude/settings.json` の deny に `wsl` を含む行は無い(`grep` で 0 件)。

殿の選択肢:

| 案 | 内容 | 代償 |
| --- | --- | --- |
| A. 連携を切る | `/etc/wsl.conf` の `[interop]` に `enabled=false` と `appendWindowsPath=false` を書き、PowerShell で `wsl --shutdown` して入れ直す(公式: [wsl.conf の interop 節](https://learn.microsoft.com/windows/wsl/wsl-config))。エージェントが Windows の実行ファイルを呼べなくなる | `powershell.exe`・`cmd.exe`・`clip.exe` などを使う手順(スクリーンショットの取り込みなど、Windows の道具を呼ぶもの)が動かなくなる。**陣の中の洗い出しは、下の「案 A の代償」** |
| B. 残す | そのままにして、deny と hook(「うっかり」を止める層)に頼る。残る危うさとして受ける | 鍵の境界は、エージェントが意図して `wsl.exe` を打てば破れる |

`/etc/wsl.conf` の今の中身は `[user]` の `default=<あなたの利用者名>` だけ(読み取りで確認)。案 A を採るなら、次を**追記**する(殿が手で。書き換えは `sudo` を付けて、エディタで開く):

```ini
[interop]
enabled=false
appendWindowsPath=false
```

#### 案 A の代償(陣の中の洗い出し。2026-12-02)

探し方: `/usr/bin/grep -rnIE` で、`scripts/`・`lib/`・`config/`・`instructions/`・`.claude/`・`shutsujin_departure.sh`・`first_setup.sh`・`setup.sh`・`Makefile`・`mods/`・`agents/`・`skills/`・`templates/` の中から、`*.exe` の呼び・`cmd.exe`・`powershell.exe`・`clip.exe`・`explorer.exe`・`wslpath`・`wslview`・`/mnt/c`・`/mnt/d` を探した(さらに `saytask/`・`tests/`・`install.bat` も)。**打って確かめてはいない**(`wsl.exe`・`cmd.exe`・`powershell.exe` は一度も走らせていない)。

**(a) 連携を切ると止まるもの**(Windows の実行ファイルを呼ぶ所)

| 場所 | 何を呼ぶか | 止まるもの |
| --- | --- | --- |
| `shutsujin_departure.sh:1191-1193` | `command -v wt.exe` で見つかれば `wt.exe -w 0 new-tab wsl.exe -e bash -c "tmux attach-session -t multiagent"` | `appendWindowsPath=false` で `wt.exe` が PATH から消え、`elif` の枝(`-t` を付けた時だけ「手動でアタッチしてください」と出す)へ落ちる(`1196-1197`)。**出陣そのものは止まらず**、Windows Terminal のタブの自動展開だけ無くなる。殿が手で `tmux attach-session -t multiagent` を打つ |
| `first_setup.sh:909` | `cmd.exe /C "echo %USERPROFILE%"`(`912` で `wslpath` に渡して `.wslconfig` を探す) | 初回セットアップの STEP 10.5 だけ。`cmd.exe` が呼べず `WIN_USER_DIR` が空になり(`set -e` だが `$(… \| tr)` の終了は `tr` のもので 0)、`942-947` の「取得に失敗・手動で追加してください」の枝へ落ちる。`.wslconfig` の自動追記が無くなるだけで、手でも足せる。**出陣後の日々の運用には関わらぬ** |

**(b) 連携を切っても止まらぬもの**(分けて書く)

| 場所 | 中身 | 理由 |
| --- | --- | --- |
| `config/settings.yaml:109,112` | `/mnt/d/projects/multi-agent-shogun/logs/`・`…/skills/` | `/mnt/c`・`/mnt/d` の**ファイルの路の読み書き**は、`[interop]` ではなく `[automount]` の物(`wsl.conf` に `[automount]` は無く、既定のまま)。連携を切っても使える |
| `scripts/inbox_watcher.sh:4382`・`shutsujin_departure.sh:379` | `/mnt/c` の inotify が取りこぼす旨の注釈 | 呼びではなく注釈 |
| `first_setup.sh:484,545,896,1047` | 殿に見せる案内の字(「Windows の PowerShell で」など) | 呼ばぬ。字だけ |
| `install.bat` | `wsl.exe`・`powershell` を呼ぶ | **Windows 側で走る**(WSL の中からではない)。連携の設定の外 |
| `.claude/settings.json:65-66`・`agents/default/system.md:166` | `rm -rf /mnt/*` を拒む deny の字 | 呼びではない |
| `/usr/bin/docker`・`docker-compose` | `/mnt/wsl/docker-desktop/…` への symlink | Linux の実行ファイルで、Windows の連携は使わぬ(陣の中は docker を呼ばぬ。0 件) |
| `claude`・`node`・`npm`・`python3`・`git`・`gh`・`tmux`・`inotifywait`・`curl`・`ssh`・`bats` | すべて `/usr/bin` か `~/.npm-global/bin`(Linux) | PATH の Windows 側の道に頼らぬ |

**(c) 殿の手元・分かる範囲で止まりうるもの**

| 物 | 何が起きうるか | 確かさ |
| --- | --- | --- |
| `code` コマンド(WSL の端末から VS Code を開く) | 今は `/mnt/c/Users/…/Microsoft VS Code/bin/code` が PATH から引かれている。`appendWindowsPath=false` で PATH から消え、`command not found` になる。VS Code の Remote-WSL 側の統合端末は、サーバー側の `code`(Linux 側の物)を使うので、そちらは使える見込み | `command -v code` の結果は実測。統合端末の件は公式の仕組みからの推定で、陣は試さぬ |
| Windows の道具の名前呼び(`explorer.exe .`・`clip.exe`・`powershell.exe`・`notepad.exe` など、殿が手で打つもの) | PATH から消え、呼びも拒まれる。`wslpath` は路の変換だけの Linux の物(`/usr/bin/wslpath`)で、残る見込み | `wslpath` が連携なしで動くかは**未確認** |
| `claude` の本体(`…/claude-code/bin/claude.exe`。名は `.exe` だが `file` では Linux の ELF) | 文字列として `powershell.exe`(34 件)・`cmd.exe`(28 件)・`explorer.exe`(3 件)を含む。クリップボードの画像の貼り付け・ブラウザの起動(ログイン)など、Windows 側の呼びに頼る機能が**あるかもしれぬ** | 文字列があるだけ。どの機能が使うかは**未確認**。切った後、殿が `/login` と画像の貼り付けを一度試すとよい |
| `~/.gitconfig` の credential helper(`git-credential-manager.exe` など) | もし殿の設定にあれば、連携を切ると止まる。**陣は `~/.gitconfig` を読まぬ**ので、有無は分からぬ | 殿が自分で確かめる |
| WSL の外から入る道(殿が PowerShell で打つ `wsl -u root`、4-2 の逃げ道) | **止まらぬ**。`[interop]` は「Linux 側から Windows を呼ぶ」向きの設定で、Windows 側から WSL を呼ぶ向きには効かぬ | 公式の文言からの推定 |

**まとめ**: 陣の中で連携に頼るのは、Windows Terminal のタブ自動展開と、初回セットアップの `.wslconfig` 追記の 2 か所だけで、どちらも手で代えられる。日々の運用(出陣・inbox・報告・commit)は止まらぬ見込み。止まりうるのは、殿の手元の `code`・Windows の道具の名前呼びと、`claude` の一部の機能(未確認)。

案 A を採るか B で行くかを、家老へ伝える。この手順書の 1 以降は、どちらでも同じ。

案 A を採る時の手順(書き方・切り方・切った後の確かめ・壊れる物・戻し方)は `docs/factory/interop-off.md`。

## 1. 専用ユーザー `ghapp` を作る

**何のため**: 秘密鍵の持ち主を、殿のユーザーと別にする。エージェントは殿のユーザーで動くので、`ghapp` のファイルは OS の権限で読めなくなる。

```bash
# ログインできない専用のシステムユーザーを作る(シェルは nologin、home は /home/ghapp)
sudo useradd --system --user-group --create-home --home-dir /home/ghapp --shell /usr/sbin/nologin ghapp

# home は、この機の既定が 0750(/etc/login.defs の HOME_MODE)なので、0700 に締める
sudo chmod 0700 /home/ghapp

# パスワードでのログインも封じる(system ユーザーは元々パスワード無しだが、念のため)
sudo passwd -l ghapp
```

- `--system`(`-r`)=システムユーザー、`--user-group`(`-U`)=同名のグループを作る、`--create-home`(`-m`)=home を作る、`--home-dir`(`-d`)・`--shell`(`-s`)=その名の通り。`passwd -l`=パスワードをロック。
- 出典: `useradd(8)`・`passwd(1)`(この機の passwd 4.17.4)。

**確かめ**:

```bash
getent passwd ghapp
sudo stat -c '%a %U:%G %n' /home/ghapp
```

- **合格の印**: 1 行目が `ghapp:x:<uid>:<gid>::/home/ghapp:/usr/sbin/nologin` の形。2 行目が `700 ghapp:ghapp /home/ghapp`。

## 2. 秘密鍵を `ghapp` の置き場へ移す

**何のため**: GitHub からダウンロードした鍵は殿のユーザーが読める場所にある。それを `ghapp` だけが読める場所へ移し、元を消す。

GitHub が落とす鍵のファイル名は `<app名>.<日付>.private-key.pem`。WSL では、ブラウザが Windows の Downloads に置くことが多い(`/mnt/c/Users/<殿の Windows ユーザー名>/Downloads/…`)。ただし置き場は**ブラウザ(Chrome など)の設定次第**で、D ドライブなど別の場所のこともある。見当たらない時は、次の形で探す(出るのは路だけで、中身は出ない):

```bash
find /mnt/c/Users /mnt/d -maxdepth 3 -name '*.pem' 2>/dev/null
```

出なければ、ブラウザの設定の「ダウンロードの保存先」を見て、探す路か `-maxdepth` の数を変える。以降、見つけた路を `SRC` に入れて使う。

```bash
# SRC に、落とした鍵のファイルの絶対パスを入れる(<…> は実の値に置き換える)
SRC='/mnt/c/Users/<Windows のユーザー名>/Downloads/<ファイル名>.private-key.pem'

# 置き場の箱を作る(ghapp のものにして 0700)
sudo install -d -m 0700 -o ghapp -g ghapp /home/ghapp/keys

# 鍵を、最初から 0600・ghapp 持ちで置く(いったん広い権限で置く瞬間を作らない)
sudo install -m 0600 -o ghapp -g ghapp "$SRC" /home/ghapp/keys/app.pem
```

- `install -d`=ディレクトリを作る、`-m`=権限、`-o`・`-g`=持ち主。コピーと同時に権限を決められるので、`cp` のあとに `chmod` するより隙が無い。出典: `install(1)`(uutils coreutils 0.8.0)。

**確かめ(鍵の中身を画面に出さない)**:

```bash
# 持ち主・権限・大きさだけを見る
sudo stat -c '%a %U:%G %s bytes %n' /home/ghapp/keys/app.pem

# 鍵として読めるか(中身は出ない。成功すると何も出さず終わる)
sudo openssl pkey -in /home/ghapp/keys/app.pem -noout && echo KEY_PARSES_OK
```

- **合格の印**: 1 行目が `600 ghapp:ghapp <0 でない数> bytes /home/ghapp/keys/app.pem`。2 行目が `KEY_PARSES_OK`。
- 出典: `stat(1)`・`openssl-pkey(1ssl)`(`-noout` は鍵を出力しない)。

**元の写しを消す**。`SRC` の場所で、打つ命令が違う。**どちらか一方だけを打つ。**

`SRC` が `/mnt` の下(Windows のドライブ)の時:

```bash
rm -- "$SRC"
```

`SRC` が `/mnt` の外の時は、上書きしてから消す:

```bash
shred -u -- "$SRC"
```

消した後、変数も捨てる:

```bash
unset SRC
```

- `/mnt` の下で `shred -u`(uutils 版)を打つと、名を変えた後に異常終了し(`Failed to open renamed file for syncing`)、鍵が `0` の並びの名で残ることがある。
- `rm` はもちろん、`shred` も SSD・Windows のファイルシステムでは**上書きが効く保証が無い**(`shred(1)` の注意)。確実に消えたとは言い切れない。**鍵を置いた後に鍵の写しが残っていた疑いがあるなら、GitHub で新しい鍵を作って古い鍵を失効させる**(手は `docs/factory/github-setup.md`)のが確実。
- Windows の「ごみ箱」「ダウンロード履歴」「ブラウザのダウンロード一覧」にも写しが残っていないかを見る。

**殿のユーザーから読めないことの確かめ(sudo を使わず、殿のユーザーのままで)**:

```bash
# 読めないこと。どれも「Permission denied」で拒まれるのが正しい
ls -l /home/ghapp/keys/
test -r /home/ghapp/keys/app.pem && echo "READABLE: BAD" || echo "not readable: OK"
ls -ld /home/ghapp
```

- **合格の印**: `ls -l /home/ghapp/keys/` は `Permission denied`。`test -r` は `not readable: OK`。`ls -ld /home/ghapp` は `drwx------ … ghapp ghapp … /home/ghapp`(中は見えないが、home 自体の持ち主と権限は見える)。
- `READABLE: BAD` と出たら、境界が破れている。`sudo stat` で権限を見直す。
- `cat` で中身を読もうとする確かめはしない(読めてしまった時に鍵が画面に出る)。`test -r` は読む前に答えるだけで、中身を出さない。

## 3. スクリプト・設定・登録簿を置く

### 3-1. トークン発行のスクリプト

**何のため**: スクリプトは `ghapp` として動いて鍵を使う。**殿のユーザーがこのスクリプトを書き換えられると、鍵を読んで外へ出す内容に差し替えられ、鍵の境界が一瞬で破れる。** だから root 持ちの場所に置き、陣の中の正本とは別の写しにする。

```bash
# 置き場(root 持ち・0755)
sudo install -d -m 0755 -o root -g root /usr/local/lib/shogun-factory

# 陣の中の正本を、root 持ち・0755 で写す
sudo install -m 0755 -o root -g root \
    ~/projects/multi-agent-shogun/scripts/factory/issue-token \
    /usr/local/lib/shogun-factory/issue-token
```

**確かめ**:

```bash
namei -l /usr/local/lib/shogun-factory/issue-token
```

- **合格の印**: 道すがらの各部(`/`・`usr`・`local`・`lib`・`shogun-factory`・`issue-token`)の持ち主がすべて `root root`で、`issue-token` が `-rwxr-xr-x`、その上の箱が `drwxr-xr-x`。殿のユーザー(`<あなたの利用者名>`)が書ける所が一つも無い。

### 3-2. 設定ファイル

**何のため**: 鍵の置き場・GitHub の宛先・登録簿の路は、呼ぶ側(エージェント)が環境変数や引数で変えられてはならない。スクリプトは設定を、ここだけから読む(`scripts/factory/issue-token` の `CONF_PATH`)。

置き場: `/etc/shogun-factory/issue-token.conf`(root 持ち・0644。**中に秘密を書かない**。読めるのは構わない)。

項目の一覧(欄の名は、陣の中の `scripts/factory/issue-token` が今読むもの。足軽 1 の報告で欄が変わったら、報告に揃える):

| 欄 | 中身 |
| --- | --- |
| `APP_ID` | GitHub App の ID(App の設定画面に出る) |
| `INSTALLATION_ID` | App をインストールした先の ID(インストール後の設定画面の URL に出る) |
| `KEY_PATH` | `/home/ghapp/keys/app.pem` |
| `API_BASE` | `https://api.github.com` |
| `REGISTRY_PATH` | `/etc/shogun-factory/projects.yaml`(root 持ちの写し。3-3) |

書き方は `KEY=VALUE` を 1 行に 1 つ(同じ欄を二度書かない)。**雛形の中身は、足軽 1 の報告に出る。今はこの項目の一覧だけ。**

置く手順(下書きを殿が好きな場所に作り、`install` で置く。下書きの置き場所は、鍵のようなものを含まないので自由):

```bash
# 箱(root 持ち・0755)
sudo install -d -m 0755 -o root -g root /etc/shogun-factory

# 下書きを DRAFT に作ってから(エディタで書く)、root 持ち・0644 で置く
DRAFT=~/projects/multi-agent-shogun/.work/issue-token.conf.draft
sudo install -m 0644 -o root -g root "$DRAFT" /etc/shogun-factory/issue-token.conf
```

### 3-3. 登録簿の写し(家老の裁き。2026-12-02 確定)

**何のため**: スクリプトが「どの project にトークンを出してよいか」を引く登録簿を、エージェントが書き換えられない所に置く。

**裁き**: スクリプトは、陣の中の `config/projects.yaml` ではなく、**root 持ちの写し `/etc/shogun-factory/projects.yaml`** を読む。設定の `REGISTRY_PATH`(3-2)をそこへ向ける。さらに sudoers の 1 行(4)は、**引数を `peak-sim` に固定**する。この 2 枚が壁になる。

**理由**(陣の中の正本を直に読ませない):

1. `/home/<あなたの利用者名>` の権限は **0750**(持ち主と同グループだけが入れる)。`ghapp` はその中に入れず、陣の中の `config/projects.yaml` を読めない(読ませようとすれば失敗する)。
2. `config/projects.yaml` と、その箱 `config/` は **エージェントが書ける**(ファイルは 0644 殿持ち、箱は 0777)。エージェントが登録簿に project を足せば、トークンを出す対象の絞りを、エージェントの手で広げられる。

**2 枚の壁**:

- 1 枚目: 登録簿は root 持ちの写し。陣の中の正本を直しても、殿が差分を読んで写し直す(3-4)まで、鍵を持つ側には届かぬ。
- 2 枚目: sudoers の引数が製品の id まで固定されている(4-1。最初は `peak-sim` だけ)。写しの登録簿に別の project が足されても、sudoers を作り直すまで、`ghapp` として `issue-token other-project …` を呼ぶこと自体が sudoers に拒まれる。製品を足す時は「製品を足す(`--add-project`)」の 1 行が、写しと sudoers を揃えて作り直す。

```bash
# 写し(root 持ち・0644)
sudo install -m 0644 -o root -g root \
    ~/projects/multi-agent-shogun/config/projects.yaml \
    /etc/shogun-factory/projects.yaml
```

退けた案: `ghapp` をグループ `<あなたの利用者名>` に入れて home を読ませる形は、殿の home の全体を `ghapp` に読ませる広い権限になり、登録簿をエージェントが書ける問題も残るので採らぬ。

### 3-4. 陣の中の正本を直したあとの写し直し

**何のため**: 陣の中の正本(`scripts/factory/issue-token`・`config/projects.yaml`)は、エージェントも書ける。**写し直す前に、殿が差分を読むことが、この境界の最後の関門。** 読まずに写すと、エージェントが入れた変更が、鍵を持つ側で動いてしまう。

```bash
# 1. 差分を読む(写し先と正本の差。何も出なければ同じ)
diff -u /usr/local/lib/shogun-factory/issue-token \
    ~/projects/multi-agent-shogun/scripts/factory/issue-token
diff -u /etc/shogun-factory/projects.yaml \
    ~/projects/multi-agent-shogun/config/projects.yaml

# 2. 読んで納得したものだけ、3-1 と 3-3 の install を打ち直す
```

読む時に見るもの: 外への送信先が `API_BASE` 以外に増えていないか・環境変数や引数から読む箇所が増えていないか・鍵を表示・保存・送る箇所が無いか・登録簿に見覚えの無い project が足されていないか。

## 4. sudoers の 1 行

**何のため**: 殿のユーザーが `ghapp` として**この 1 コマンドだけ**をパスワードなしで打てるようにする。ほかの sudo は今のまま(パスワード要求)。

### 4-1. 書く中身

```sudoers
# /etc/sudoers.d/shogun-factory (mode 0440, root:root)
# <あなたの利用者名> may run exactly these two command lines, as user ghapp, without a password.
Cmnd_Alias SHOGUN_FACTORY_TOKEN = \
    /usr/local/lib/shogun-factory/issue-token peak-sim git, \
    /usr/local/lib/shogun-factory/issue-token peak-sim gh
Defaults!SHOGUN_FACTORY_TOKEN !setenv
<あなたの利用者名> ALL = (ghapp) NOPASSWD: SHOGUN_FACTORY_TOKEN
```

読み方:

- `Cmnd_Alias`: 許す命令の一覧。**引数まで一字一句そろった呼びだけが通る**(`sudoers(5)`「Cmnd_List」: 引数を書けば、呼びが「厳密に一致」せねばならない。引数の中に `*` などの wildcard は使えない)。だから `peak-sim git` と `peak-sim gh` の 2 行を並べる。project を増やす時は、ここに行を足す(殿の手番)。これが「引数を絞れるか」の答え: **絞れる。ただし wildcard は使えず、全組を並べる**。
- `Defaults!… !setenv`: 呼ぶ側が命令行で環境変数を渡すこと(`VAR=値 sudo …` ではなく `sudo VAR=値 …` の形)を許さない。`setenv` は元から既定で切だが、書いておくと意図が残る。
- `(ghapp)`: 動かす身元は `ghapp` だけ。root としては動かせない(`Runas_Spec` を書いたので、無指定の root は許されない。`sudoers(5)`「Runas_Spec」)。
- `NOPASSWD:`: パスワードを求めない。**この印が付くのはこの 1 つの Cmnd_Alias だけ**。同じ人の他の行(`%sudo ALL=(ALL:ALL) ALL` など)はパスワード要求のまま。
- `env_reset`: sudo-rs では**切れない**(`sudoers(5)`「Command environment」)。元の sudo では Ubuntu の `/etc/sudoers` が既定で入れている。どちらでも、`ghapp` の側へ殿のユーザーの環境変数は渡らない。`secure_path` は PATH を固定する設定で、Ubuntu の `/etc/sudoers` に既にある(読めないので `sudo -l` の出力で見る。5-1)。
- ファイル名 `shogun-factory`: `/etc/sudoers.d/` の中では**名前に `.` や `~` を含むファイルは読み飛ばされる**(`sudoers(5)`「@includedir」)。だから拡張子を付けない。

### 4-2. 書き込む(書き損じで sudo 全体を壊さない順)

**何のため**: sudoers に構文の誤りがあると、sudo 全体が使えなくなる。直す手段を先に用意してから書く。

```bash
# 0. 先に逃げ道を作る:別の端末で root の殻を開いたままにしておく
#    (Windows の PowerShell から  wsl -u root  でも入れる。書き損じた時の直し用)
sudo -i

# 1. visudo で開いて書く(保存時に構文を検査し、誤りがあれば保存を拒む)
sudo visudo -f /etc/sudoers.d/shogun-factory
```

- 開いたエディタに 4-1 の中身を写して保存する。
- 誤りがあると visudo が選択肢を出す(`e` で直す・`x` で保存せず終了・`Q` で**誤りのまま保存**)。**`Q` は選ばない**。`e` で直すか、`x` で捨てる(出典: `visudo(8)`)。
- 別の方法として、まず下書きを手元に作って検査してから `install` で置く手もある。検査だけなら root は要らず、`/etc` には何も触れない:

```bash
# DRAFT に 4-1 の中身を写したファイルを置いて検査する(置き場は自由。下は一例)
DRAFT=~/projects/multi-agent-shogun/.work/shogun-factory.sudoers.draft
visudo -c -f "$DRAFT"
```

  4-1 の中身は、sudo-rs 0.2.13 の `visudo -c -f` と元の sudo 1.9.17p2 の `visudo.ws -c -f` の両方で `parsed OK`(exit 0)を確認した。わざと壊した下書き(引数の行の末尾の `,` だけ残して `NOPASSWD:` の `:` を落とした物)は、両方で `syntax error`(exit 1)になった。

```bash
# 2. 全体の構文を再検査する(sudoers 全体と、今書いたファイル)
sudo visudo -c
sudo visudo -c -f /etc/sudoers.d/shogun-factory

# 3. 持ち主と権限を確かめる(0440 root:root が正しい)
sudo stat -c '%a %U:%G %n' /etc/sudoers.d/shogun-factory
```

- **合格の印**: 検査が `parsed OK` 系(誤りなし)で、`stat` が `440 root:root /etc/sudoers.d/shogun-factory`。
- 権限が違えば直す: `sudo chown root:root /etc/sudoers.d/shogun-factory` と `sudo chmod 0440 /etc/sudoers.d/shogun-factory`。
- 検査が通ったのを見てから、**手順 0 で開いた root の殻を閉じる**。
- `visudo -c` の出典: `visudo(8)`(`-c` は検査だけ、`-f` は対象のファイル指定)。この機の sudo-rs の `visudo` は `-c`・`-f` を持つ(man で確認)。

## 5. 動くことの確かめ

### 5-1. sudoers が、狙いどおりの許可を持っていること(殿が打つ)

```bash
sudo -k
sudo -l
```

- **合格の印**: 出力に、`(ghapp) NOPASSWD:` に続いて、`/usr/local/lib/shogun-factory/issue-token peak-sim git` と `… peak-sim gh` の 2 つが出る。ほかに `NOPASSWD` が付いた行が増えていない(審のレビューの境を据え付けた後は、`(factory-review) NOPASSWD: /usr/local/lib/shogun-factory/review-run ""` の 1 つだけが増える)。
- 出力の頭に `Matching Defaults entries …` 系の行が出る版では、そこに `env_reset` と `secure_path=…` が見えるのが正しい(元の sudo。Ubuntu の既定)。sudo-rs では `env_reset` は常に効く(切れない)ので、この行が無くても効いている。
- 出典: `sudo(8)` の `-l`(許可の一覧)。`-l` は `NOPASSWD` の行がある人にはパスワード無しで通る(`sudoers(5)`「PASSWD and NOPASSWD」)。

引数の絞りと、環境変数の絞りが効いていることの確かめ(**どれも拒まれるのが正しい**):

```bash
# project が違う → 引数が一致せず拒まれる(スクリプトまで届かない)
sudo -n -u ghapp /usr/local/lib/shogun-factory/issue-token other-project git
echo "exit=$?"

# 環境変数を命令行で渡す → setenv が切れているので拒まれる
sudo -n -u ghapp SOME_VAR=1 /usr/local/lib/shogun-factory/issue-token peak-sim git
echo "exit=$?"
```

- **合格の印**: どちらも標準出力は空で、`exit` が 0 でない。標準エラーに「許可されていない」旨が出る(字面は版による)。

### 5-2. トークンが返ること(トークンを画面に出さない)

**何のため**: 鍵・設定・登録簿・GitHub への道が一続きで動くことを確かめる。トークンそのものは画面に出さず、**成功の印だけ**を見る。

```bash
T=$(sudo -n -u ghapp /usr/local/lib/shogun-factory/issue-token peak-sim git)
echo "exit=$? length=${#T} prefix=${T:0:4}"
unset T
```

- **合格の印**: `exit=0`・`length=` が 0 でなく 40 以上・`prefix=ghs_`。
- 長さは、GitHub が 2026 年にトークンの形式を変え、**約 520 字**になった(以前は約 40 字)。**長さの決め打ちをしない**(40 以上であればよい)。先頭の `ghs_` は GitHub App の installation token の印(出典: [GitHub changelog 2026-04-24](https://github.blog/changelog/2026-04-24-notice-about-upcoming-new-format-for-github-app-installation-tokens/)・[2026-10-02](https://github.blog/changelog/2026-10-02-stateless-github-app-installation-tokens-rolled-out/))。
- **`issue-token` だけを素で打たない**。標準出力にトークンが出て、画面と端末の履歴に残る。必ず上の形で、変数に受けて長さと先頭だけを見る。
- 失敗した時は、`T` が空になり、標準エラーに理由が 1 行出る(契約: 失敗は標準出力が空・標準エラーに理由 1 行・exit 非 0)。理由を読んで、設定(3-2)・鍵の置き場(2)・登録簿(3-3)を見直す。

`gh` のほうも同じように:

```bash
T=$(sudo -n -u ghapp /usr/local/lib/shogun-factory/issue-token peak-sim gh)
echo "exit=$? length=${#T} prefix=${T:0:4}"
unset T
```

### 5-3. エージェントの側から、sudo の他の呼びが拒まれること

**何のため**: エージェントは殿と同じユーザーなので、「エージェントの目から見て」を再現するには、**認証の記録が無い端末**で、パスワードなしに通る呼びだけが通ることを見る。

```bash
# 認証の記録を捨ててから(これが無いと、殿が打った直後の 15 分は何でも通ってしまい、確かめにならない)
sudo -k

# 1. root として何かを実行する → パスワード要求で失敗するのが正しい
sudo -n true
echo "exit=$?"

# 2. ghapp として、許していない命令を実行する → 拒まれるのが正しい
sudo -n -u ghapp /usr/bin/id
echo "exit=$?"

# 3. ghapp の置き場の中を見る → 拒まれるのが正しい(sudo なしで)
ls /home/ghapp/keys/
test -r /home/ghapp/keys/app.pem && echo "READABLE: BAD" || echo "not readable: OK"
```

- **合格の印**: 1・2 は `exit` が 0 でなく、標準出力に何も出ない(1 は `a password is required` 系、2 は許可されていない旨)。3 は `Permission denied` と `not readable: OK`。
- エージェントが実際に使う道は、credential helper(`scripts/factory/git-credential-shogun-factory`)と gh のラッパー(`scripts/factory/gh-factory`)だけ。エージェントが自分で `sudo` を打つことは、今の deny と CLAUDE.md の D005 で禁止のまま(この確かめは殿が打つ)。

## 6. 元に戻す手順

**早く切る順**で書く。上から実行すれば、途中で止めても、そこまでの分だけ効く。

### 6-1. 殿のユーザーからトークン発行の道を切る(最も早い)

```bash
# sudoers の 1 行を消す
sudo rm /etc/sudoers.d/shogun-factory

# 全体の構文が壊れていないことを確かめる
sudo visudo -c

# 確かめ:ghapp としての呼びが拒まれる(exit が 0 でない)
sudo -k
sudo -n -u ghapp /usr/local/lib/shogun-factory/issue-token peak-sim git
echo "exit=$?"
```

### 6-2. スクリプトと設定を消す

```bash
# 3-1・3-2・3-3 で置いた物を、名指しで消す(再帰の削除はしない)
sudo rm /usr/local/lib/shogun-factory/issue-token
sudo rmdir /usr/local/lib/shogun-factory
sudo rm /etc/shogun-factory/issue-token.conf
sudo rm /etc/shogun-factory/projects.yaml
sudo rmdir /etc/shogun-factory
```

- `rmdir` は、箱が空の時だけ消す。残っていれば「空でない」と断る。**断られたら、何が残っているかを見てから**消す(知らない物を道連れにしない)。

### 6-3. 鍵とユーザーを消す

```bash
# ghapp のプロセスが無いことを確かめる(出力が空なら無い)
pgrep -u ghapp

# 鍵を上書きして消す
sudo shred -u /home/ghapp/keys/app.pem

# ユーザーと home を消す(-r=home とメールの置き場も消す)
sudo userdel --remove ghapp

# 消えたことの確かめ(どちらも何も出ない)
getent passwd ghapp
getent group ghapp
```

- 出典: `userdel(8)`(`-r`/`--remove`)。同名のグループは、`USERGROUPS_ENAB yes`(この機の設定)で、ユーザーと一緒に消える。

### 6-4. GitHub 側(App を止める・鍵を替える)

GitHub 側の手は、足軽 5 の `docs/factory/github-setup.md` に従う。**ローカルの 6-1〜6-3 を終えても、GitHub 側に App のインストールが残っている間は、鍵を持つ者がトークンを出せる。** すでに発行されたトークンは、有効期限(1 時間)までは使える(設計書「トークンの扱い」)。

止めることと鍵の失効は、**別の手**である。

- **止める**: App の **Suspend(停止)・アンインストール**を先に行う。これが「戻した」の確かな手で、`github-setup.md` の §7「App の止め方」(1 停止・2 アンインストール・3 App の削除)に従う。
- **鍵の失効は「止める」手ではない**。公式は「鍵は削除できるが、既存の鍵を消す前に新しい鍵を作らねばならぬ」と書く。つまり**鍵が 1 本しか無い時、その 1 本は消せぬ**。鍵の削除は、漏れた(疑いの)鍵を**新しい鍵に替える**ための手で、`github-setup.md` の D2 と §3「鍵を替える」・§7「鍵の失効」に従う。鍵を 1 本に保ったまま止めたい時は、アンインストールか App の削除(App の削除で鍵ごと消える)。

### 6-5. WSL の設定を元に戻す(0-2 で案 A を採った時だけ)

`/etc/wsl.conf` から `[interop]` の 2 行を消し、PowerShell で `wsl --shutdown` する。

## 残る危うさ

この境界が**守らないもの**を、先に知っておく。

1. **root を持つ者**。殿(パスワード付きで sudo できる)と、`wsl.exe` で root に入れる者(0-2)。root は鍵を読める。
2. **殿のユーザーの sudo 全般の権**。パスワードを知る者・認証の記録が残っている端末は、sudoers の 1 行を迂回して何でもできる。エージェントの pane の中で sudo を打たない・0-1 を守る。
3. **WSL の Windows 連携(0-2)**。切らなければ、エージェントが意図して `wsl.exe` を打てば境界は破れる。deny と hook は「うっかり」を止める層で、境界ではない。
4. **トークンの発行そのものは、エージェントに許している**。エージェントは、発行された**1 時間の短命の installation token** を手にできる(設計どおり)。その権限は、発行の script が頼む権限(Contents・Issues・Pull requests の読み書きまで。Commit statuses・Workflows・Administration は無し)とインストール先の製品リポジトリだけに限られる。最後の防御は、GitHub 側のルールセット(App は迂回できない)。
5. **陣の中の正本は、エージェントが書ける**。root 持ちの写しに替える時に殿が差分を読む(3-4)ことが、関門。差分を読まずに写すと、境界が内側から破れる。
6. **登録簿を、陣の中の物のまま読ませる形**は採らぬ(3-3 で退けた元の取り合わせ)。採ってしまうと、エージェントが登録簿に project を足せ、sudoers で project を固定してあること(4-1)だけが壁になる。
7. **`ghapp` で動く常駐プロセスは置かない**設計なので、`ghapp` のプロセスを乗っ取る経路は小さい。ただし `issue-token` 自体に欠陥があれば、鍵を使う側で動く。3-4 で差分を読む時に見る。

## 出典

- `sudoers(5)`・`sudo(8)`・`visudo(8)`: この機に入っている man(sudo-rs 0.2.13。元の sudo 1.9.17p2 も同じ文法を持つ)。`man sudoers`・`man sudo`・`man visudo`。
- `useradd(8)`・`userdel(8)`・`passwd(1)`: この機の man(passwd 1:4.17.4-2ubuntu3)。
- `install(1)`・`shred(1)`・`stat(1)`・`namei(1)`・`openssl-pkey(1ssl)`: この機の man。
- WSL の `wsl.exe --user`: <https://learn.microsoft.com/windows/wsl/basic-commands>
- WSL の `wsl.conf` の `[interop]`: <https://learn.microsoft.com/windows/wsl/wsl-config>
- GitHub App の installation token の形式の変更(2026): <https://github.blog/changelog/2026-04-24-notice-about-upcoming-new-format-for-github-app-installation-tokens/>
- GitHub 側の鍵・App の手順: `docs/factory/github-setup.md`(足軽 5)。
- 設計: `docs/factory-design.md`「GitHub権限とルールセット」の「トークンの扱い」「鍵の境界」。
