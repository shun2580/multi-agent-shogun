# 鍵の境界の設定手順(殿が手で打つ)

GitHub App の秘密鍵を、エージェントの利用者から読めない場所に置き、トークンの発行だけをエージェントに許すための設定手順。設計の根拠は `docs/factory-design.md` の「鍵の境界(2026-12-02 決定)」。

- **陣(エージェント)はこの手順の命令を一つも打たない。** sudo・useradd・visudo・chown・`/etc` と `/usr/local` への書き込みは、すべて殿の手番。
- 命令は上から順に、そのまま写して打てる。`$` は打たない。`#` で始まる行は説明。
- 打つ場所は、**エージェントの pane の外にある別の端末**。sudo の認証は端末ごとに 15 分残る(sudo-rs の man `sudoers(5)`「timestamp」)。エージェントの pane の中で(`!` 前置きなどで)sudo を打つと、その間にエージェントも同じ端末で sudo を使えてしまう。
- 手順の途中で出る確認の出力に、鍵の中身・トークンの中身は出ない形にしてある。出てしまう命令は書いていない。

## この機の版(2026-12-02 に読み取りだけで確かめた)

| 項目 | 実測 |
| --- | --- |
| OS | Ubuntu 26.04 LTS |
| 今効いている `sudo` / `visudo` | **sudo-rs 0.2.13**(`/usr/bin/sudo` → `/etc/alternatives/sudo` → `/usr/lib/cargo/bin/sudo`) |
| 元の sudo | 1.9.17p2 も入っている(`/usr/bin/sudo.ws`・`/usr/sbin/visudo.ws`)。切り替えても同じ sudoers が通る |
| `install`・`shred` | uutils coreutils 0.8.0 |
| `openssl` | 3.5.5 |
| `/home/nishikawa` の権限 | 0750 |
| WSL の Windows 連携(interop) | **有効**。`wsl.exe`・`cmd.exe`・`powershell.exe` が PATH にある |

sudo-rs と元の sudo では、`sudo -l` の出力の字面などが少し違う。本書の「期待する出力」は**形の目安**で、一字一句は版による。見るべきは、各手順に書いた「合格の印」。

## 殿の手番(一覧)

| 番号 | 殿がやること | 殿が決めること |
| --- | --- | --- |
| 0 | sudo が全般にパスワード要求のままか確かめる。WSL の穴(0-2)を見る | **WSL の Windows 連携を切るか(0-2)** |
| 1 | ユーザー `ghapp` を作る | ― |
| 2 | 鍵を `ghapp` の置き場へ移し、元を消す | ― |
| 3 | スクリプト・設定・登録簿の写しを置く | **登録簿の置き方(3-3。家老の裁き待ち)** |
| 4 | sudoers の 1 行を書く | 許す project の範囲(今は peak-sim だけ) |
| 5 | 動くことと、拒まれることを確かめる | ― |
| 6 | (やめる時だけ)元に戻す | ― |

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
| A. 連携を切る | `/etc/wsl.conf` の `[interop]` に `enabled=false` と `appendWindowsPath=false` を書き、PowerShell で `wsl --shutdown` して入れ直す(公式: [wsl.conf の interop 節](https://learn.microsoft.com/windows/wsl/wsl-config))。エージェントが Windows の実行ファイルを呼べなくなる | `powershell.exe`・`cmd.exe`・`clip.exe` などを使う手順(スクリーンショットの取り込みなど、Windows の道具を呼ぶもの)が動かなくなる。**何が壊れるかは家老に洗い出させてから決める** |
| B. 残す | そのままにして、deny と hook(「うっかり」を止める層)に頼る。残る危うさとして受ける | 鍵の境界は、エージェントが意図して `wsl.exe` を打てば破れる |

`/etc/wsl.conf` の今の中身は `[user]` の `default=nishikawa` だけ(読み取りで確認)。案 A を採るなら、次を**追記**する(殿が手で。書き換えは `sudo` を付けて、エディタで開く):

```ini
[interop]
enabled=false
appendWindowsPath=false
```

案 A を採るか B で行くかを、家老へ伝える。この手順書の 1 以降は、どちらでも同じ。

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

GitHub が落とす鍵のファイル名は `<app名>.<日付>.private-key.pem`。WSL では、ブラウザが Windows の Downloads に置くことが多い(`/mnt/c/Users/<殿の Windows ユーザー名>/Downloads/…`)。以降、その路を `SRC` に入れて使う。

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

**元の写しを消す**:

```bash
# 元の鍵ファイルを上書きしてから消す
shred -u -- "$SRC"

# SRC の変数も捨てる
unset SRC
```

- `shred` は、SSD・Windows のファイルシステム(`/mnt/c`)では**上書きが効く保証が無い**(`shred(1)` の注意)。確実に消えたとは言い切れない。**鍵を置いた後に鍵の写しが残っていた疑いがあるなら、GitHub で新しい鍵を作って古い鍵を失効させる**(手は `docs/factory/github-setup.md`)のが確実。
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
    /home/nishikawa/projects/multi-agent-shogun/scripts/factory/issue-token \
    /usr/local/lib/shogun-factory/issue-token
```

**確かめ**:

```bash
namei -l /usr/local/lib/shogun-factory/issue-token
```

- **合格の印**: 道すがらの各部(`/`・`usr`・`local`・`lib`・`shogun-factory`・`issue-token`)の持ち主がすべて `root root`で、`issue-token` が `-rwxr-xr-x`、その上の箱が `drwxr-xr-x`。殿のユーザー(`nishikawa`)が書ける所が一つも無い。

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
| `REGISTRY_PATH` | 登録簿の写しの路(3-3 で決める) |

書き方は `KEY=VALUE` を 1 行に 1 つ(同じ欄を二度書かない)。**雛形の中身は、足軽 1 の報告に出る。今はこの項目の一覧だけ。**

置く手順(下書きを殿が好きな場所に作り、`install` で置く。下書きの置き場所は、鍵のようなものを含まないので自由):

```bash
# 箱(root 持ち・0755)
sudo install -d -m 0755 -o root -g root /etc/shogun-factory

# 下書きを DRAFT に作ってから(エディタで書く)、root 持ち・0644 で置く
DRAFT=/home/nishikawa/projects/multi-agent-shogun/.work/issue-token.conf.draft
sudo install -m 0644 -o root -g root "$DRAFT" /etc/shogun-factory/issue-token.conf
```

### 3-3. 登録簿の写し(**家老の裁き待ち**)

**ここに、設計の取り合わせの食い違いが一つある。** 家老が決めた取り合わせでは、スクリプトは登録簿として陣の中の `config/projects.yaml` を読む。だが実測では:

1. `/home/nishikawa` の権限は **0750**(持ち主と同グループだけが入れる)。`ghapp` はその中に入れず、**スクリプトは登録簿を読めずに失敗する**。
2. 仮に `ghapp` を入れる形にしても、`config/projects.yaml` と、その箱は **エージェントが書ける**(ファイルは 0644 殿持ち、箱 `config/` は 0777)。エージェントが登録簿に project を足せば、**トークンを出す対象の絞りが、エージェントの手で広げられる**。

したがって、本書は次の形を勧める。**これは家老の決めた取り合わせからの変更**ゆえ、家老と殿の裁きを待つ(勝手に決めない)。

- 登録簿の**写し**を root 持ちで `/etc/shogun-factory/projects.yaml` に置き、設定の `REGISTRY_PATH` をそこへ向ける。
- 陣の中の正本を直した時は、殿が差分を読んでから写し直す(3-4)。登録簿が殿の目を通った物になる。
- 補強として、sudoers の側(4)でも project を `peak-sim` に固定する(2 枚の壁)。

```bash
# 写し(root 持ち・0644)
sudo install -m 0644 -o root -g root \
    /home/nishikawa/projects/multi-agent-shogun/config/projects.yaml \
    /etc/shogun-factory/projects.yaml
```

別の案(`ghapp` をグループ `nishikawa` に入れて home を読ませる等)は、殿の home の全体を `ghapp` に読ませる広い権限になり、登録簿をエージェントが書ける問題も残るので勧めない。

### 3-4. 陣の中の正本を直したあとの写し直し

**何のため**: 陣の中の正本(`scripts/factory/issue-token`・`config/projects.yaml`)は、エージェントも書ける。**写し直す前に、殿が差分を読むことが、この境界の最後の関門。** 読まずに写すと、エージェントが入れた変更が、鍵を持つ側で動いてしまう。

```bash
# 1. 差分を読む(写し先と正本の差。何も出なければ同じ)
diff -u /usr/local/lib/shogun-factory/issue-token \
    /home/nishikawa/projects/multi-agent-shogun/scripts/factory/issue-token
diff -u /etc/shogun-factory/projects.yaml \
    /home/nishikawa/projects/multi-agent-shogun/config/projects.yaml

# 2. 読んで納得したものだけ、3-1 と 3-3 の install を打ち直す
```

読む時に見るもの: 外への送信先が `API_BASE` 以外に増えていないか・環境変数や引数から読む箇所が増えていないか・鍵を表示・保存・送る箇所が無いか・登録簿に見覚えの無い project が足されていないか。

## 4. sudoers の 1 行

**何のため**: 殿のユーザーが `ghapp` として**この 1 コマンドだけ**をパスワードなしで打てるようにする。ほかの sudo は今のまま(パスワード要求)。

### 4-1. 書く中身

```sudoers
# /etc/sudoers.d/shogun-factory (mode 0440, root:root)
# nishikawa may run exactly these two command lines, as user ghapp, without a password.
Cmnd_Alias SHOGUN_FACTORY_TOKEN = \
    /usr/local/lib/shogun-factory/issue-token peak-sim git, \
    /usr/local/lib/shogun-factory/issue-token peak-sim gh
Defaults!SHOGUN_FACTORY_TOKEN !setenv
nishikawa ALL = (ghapp) NOPASSWD: SHOGUN_FACTORY_TOKEN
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
DRAFT=/home/nishikawa/projects/multi-agent-shogun/.work/shogun-factory.sudoers.draft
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

- **合格の印**: 出力に、`(ghapp) NOPASSWD:` に続いて、`/usr/local/lib/shogun-factory/issue-token peak-sim git` と `… peak-sim gh` の 2 つが出る。ほかに `NOPASSWD` が付いた行が増えていない。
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

### 6-4. GitHub 側(鍵の失効・App のインストールの解除)

GitHub 側の手は、足軽 5 の `docs/factory/github-setup.md` に従う。**ローカルの 6-1〜6-3 を終えても、GitHub 側に鍵が残っている間は、鍵を持つ者が使える。** 鍵を失効させるまでが「戻した」。すでに発行されたトークンは、有効期限(1 時間)までは使える(設計書「トークンの扱い」)。

### 6-5. WSL の設定を元に戻す(0-2 で案 A を採った時だけ)

`/etc/wsl.conf` から `[interop]` の 2 行を消し、PowerShell で `wsl --shutdown` する。

## 残る危うさ

この境界が**守らないもの**を、先に知っておく。

1. **root を持つ者**。殿(パスワード付きで sudo できる)と、`wsl.exe` で root に入れる者(0-2)。root は鍵を読める。
2. **殿のユーザーの sudo 全般の権**。パスワードを知る者・認証の記録が残っている端末は、sudoers の 1 行を迂回して何でもできる。エージェントの pane の中で sudo を打たない・0-1 を守る。
3. **WSL の Windows 連携(0-2)**。切らなければ、エージェントが意図して `wsl.exe` を打てば境界は破れる。deny と hook は「うっかり」を止める層で、境界ではない。
4. **トークンの発行そのものは、エージェントに許している**。エージェントは、発行された**1 時間の短命の installation token** を手にできる(設計どおり)。その権限は、GitHub App の権限(Contents・Issues・Pull requests・Commit statuses の読み書き。Workflows と Administration は無し)とインストール先の製品リポジトリだけに限られる。最後の防御は、GitHub 側のルールセット(App は迂回できない)。
5. **陣の中の正本は、エージェントが書ける**。root 持ちの写しに替える時に殿が差分を読む(3-4)ことが、関門。差分を読まずに写すと、境界が内側から破れる。
6. **登録簿を、陣の中の物のまま読ませる形**を採ると(3-3 の元の取り合わせ)、エージェントが登録簿に project を足せる。その時は、sudoers で project を固定してあること(4-1)だけが壁になる。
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
