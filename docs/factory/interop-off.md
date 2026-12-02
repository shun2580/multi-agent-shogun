# WSL の Windows 連携(interop)を切る手順(殿が手で打つ)

エージェントが `wsl.exe -u root` で root になれる穴(`docs/factory/setup-key-boundary.md` の 0-2)を塞ぐため、WSL の Windows 連携を切る手順。決めたのは殿(2026-12-02 10:05、案 A)。設計の根拠は `docs/factory-design.md` の決め(cmd_332)。

- **陣(エージェント)はこの手順の命令を一つも打たない。** `/etc` の書き換え・sudo・`wsl --shutdown` は、すべて殿の手番。
- 命令は上から順に、そのまま写して打てる。`$` は打たない。`#` で始まる行は説明。
- 打つ場所は、**エージェントの pane の外にある別の端末**(sudo の認証が端末ごとに残るため。理由は `setup-key-boundary.md` 冒頭)。`wsl --shutdown` だけは **Windows の PowerShell**。
- **この手順で「実測した」と書いたのは、WSL の中で読み取りだけで確かめた物**。切った後の挙動は、陣は切っていないので打って確かめていない。公式の文書にある事・読み取りの実測・推定を、そのつど分けて書く。

## 切ると何が起きるか(先に)

| 項目 | 内容 |
| --- | --- |
| 切る設定 | `/etc/wsl.conf` の `[interop]` に `enabled=false`(Windows のプロセスを WSL から起動することを止める)と `appendWindowsPath=false`(`$PATH` に Windows の道を足すことを止める) |
| 効く時 | **WSL が完全に止まって起き直した後**。PowerShell で `wsl --shutdown` を打つ(2 節) |
| 失う物 | `wsl --shutdown` で、**全 tmux・全エージェントの会話・watcher・走っている試験**が消える。`queue/` の YAML・`dashboard.md`・commit 済み/未 commit のファイルは残る |
| 塞がる穴 | WSL の中から `wsl.exe`・`cmd.exe`・`powershell.exe` が呼べなくなる。`setup-key-boundary.md` の 0-2 の穴(`wsl.exe -u root`)が閉じる |
| 壊れる物 | 4 節の表 |
| 戻し方 | 5 節(`/etc/wsl.conf` を直し、もう一度 `wsl --shutdown`)。切った後でも WSL の中の `sudo` で `/etc/wsl.conf` は直せる |

## 0. 殿の手番(先頭): 切る前の確かめ

### 0-1. 進行中の cmd が無いこと

```bash
cd /home/nishikawa/projects/multi-agent-shogun
/usr/bin/grep -cE '^  status: (pending|in_progress)$' queue/shogun_to_karo.yaml
```

- **合格の印**: `0`。1 以上なら、まだ進行中の cmd がある。その分の報告が済み、`dashboard.md` に載るまで待つ(`wsl --shutdown` は途中の会話を切る。YAML は残るが、足軽の手元の考えは戻らない)。

### 0-2. 全員が待機であること

```bash
/usr/bin/grep -H '^  status:' queue/tasks/*.yaml
```

- **合格の印**: すべて `idle` か `done`。`assigned`・`in_progress` が残っていたら、その足軽の仕事が終わるのを待つ。

### 0-3. 失う物を見て、先に手当てする

| 見る物 | 見方 | 手当て |
| --- | --- | --- |
| 未 commit の変更 | `git status --short` | 区切りの commit は将軍・家老が行う(殿の確認は不要)。**ファイルは `wsl --shutdown` では消えない**ので、commit が済んでいなくても失わぬ。ただし後で切り分けやすいよう、済ませてからが望ましい |
| 走っている長い処理(試験・測り) | `tmux list-sessions` と、そこで走る物 | 終わるのを待つか、止めてよいか確かめる。`wsl --shutdown` で止まる |
| Docker のコンテナ | `docker ps` | 要る物は先に止める。`wsl --shutdown` は Docker Desktop が使う WSL の仮想マシンも止める(公式: 「走っている全ての distro と WSL 2 の軽量な仮想マシンを直ちに終了する」。Docker Desktop が同じ仮想マシンに載っているのは推定)。終われば Docker Desktop を Windows 側で起こし直す |
| 端末・VS Code の WSL 接続 | 目で見る | 開いている端末の中身は消える。VS Code の Remote-WSL は、切った後に繋ぎ直す |

### 0-4. 切った後に陣を起こす手順(先に頭に入れる)

切った後、WSL を開き直したら、**エージェントの pane の外の端末**で:

```bash
cd /home/nishikawa/projects/multi-agent-shogun
./shutsujin_departure.sh
```

- **`-c`(クリーンスタート)を付けない。** `-c` はキューとダッシュボードをリセットする(`./shutsujin_departure.sh -h` に「キューとダッシュボードをリセットして起動」とある)。付けなければ前回の状態を維持して起動する。
- 起動すると、最後に `exec tmux attach-session -t shogun` で将軍の画面へ入る。
- 出陣の後ろの段(`shutsujin_departure.sh` の STEP 8)に、Windows Terminal のタブを自動で開く呼び(`wt.exe …`)がある。切った後は `wt.exe` が見つからず、その枝は飛ばされて出陣は続く。**家老・足軽の画面は殿が手で開く**: `tmux attach-session -t multiagent`(別名 `csm`)。
- 起動のあとの確かめは 3 節。

## 1. `/etc/wsl.conf` の書き方

### 1-1. 今の中身を見る(読むだけ)

```bash
cat /etc/wsl.conf
```

- この機は 2026-12-02 の実測で、次の 2 行だけ(`setup-key-boundary.md` の 0-2 と同じ)。**今もこの通りか、まず見る。** 違っていたら、その中身を残したまま 1-3 を足す(消さない)。

```ini
[user]
default=nishikawa
```

### 1-2. 書く前の写しを取る

```bash
sudo cp -p /etc/wsl.conf /etc/wsl.conf.bak
ls -l /etc/wsl.conf /etc/wsl.conf.bak
```

- **合格の印**: 2 つのファイルが並ぶ。`.bak` は戻し方(5 節)でも使う。

### 1-3. 書く

`/etc/wsl.conf` の**末尾に追記**する。既存の `[user]` の行は、そのまま残す。

```bash
sudo tee -a /etc/wsl.conf > /dev/null <<'EOF'

[interop]
enabled=false
appendWindowsPath=false
EOF
```

- `tee -a` は追記(上書きではない)。`<<'EOF'` の引用で、中の `$` や `\` が展開されない。
- エディタで開くなら `sudo nano /etc/wsl.conf` でもよい。その時は、下の 1-4 の姿になるよう手で足す。

### 1-4. 書いた後の確かめ

```bash
cat /etc/wsl.conf
diff /etc/wsl.conf.bak /etc/wsl.conf
```

- **合格の印**: `cat` の出力が次の形(`[user]` が残り、`[interop]` の 2 行が足されている)。`diff` は足した 4 行(空行・`[interop]`・2 行)だけを `>` で示す。

```ini
[user]
default=nishikawa

[interop]
enabled=false
appendWindowsPath=false
```

- **まだ切れていない。** この時点では書いただけで、効くのは 2 節の `wsl --shutdown` の後。

### 1-5. 各設定の意味と出典

| 設定 | 意味(公式の文言) | 既定 |
| --- | --- | --- |
| `[interop]` `enabled` | 「WSL が Windows のプロセスの起動を支えるかを決める」(原文: "determine whether WSL will support launching Windows processes") | `true` |
| `[interop]` `appendWindowsPath` | 「WSL が `$PATH` に Windows の道の要素を足すかを決める」(原文: "determine whether WSL will add Windows path elements to the `$PATH` environment variable") | `true` |
| 設定の置き場・範囲 | `/etc/wsl.conf` は distro ごとの設定。書いた Linux の distro だけに効く(全 distro に効くのは Windows 側の `.wslconfig`) | ― |
| 効く時 | WSL の起動時に読まれる。**distro を動かしている仮想マシンが完全に止まって再起動してから**効く(公式: 全てのシェルを閉じて、約 8 秒かかる。`wsl --shutdown` が近道) | ― |

出典: <https://learn.microsoft.com/windows/wsl/wsl-config>(`[interop]` 節と、`wsl.conf` の置き場・範囲・効く時の記述。2026-12-02 に読んだ)。`wsl --shutdown` は <https://learn.microsoft.com/windows/wsl/basic-commands>(「全ての distro と WSL 2 の軽量な仮想マシンを直ちに終了する」)。

**`appendWindowsPath` も切る理由と代償**:

- 理由: `enabled=false` だけだと、`$PATH` に Windows の道(`/mnt/c/Windows/system32` など)が残る。`wsl.exe` は呼べなくなるが、道に Windows の物が並んだまま、名前の候補や補完に出る。**道ごと外せば、`command -v wsl.exe` が「無い」と答える**ので、確かめも明快になる。
- 代償: Windows 側の道に頼って打っていた物(`code`・`explorer.exe`・`clip.exe` など)が、名前では呼べなくなる。**この機の `$PATH` には今、`/mnt/c/...` の道が 11 本ある**(実測)。何が消えるかは 4 節の表。

## 2. 切り方

**Windows の PowerShell を開いて**(WSL の中ではない。殿の手元の Windows 側)、次を打つ。

```powershell
wsl --shutdown
```

- **WSL の中からは打たぬ**(打っても、`wsl.exe` を呼べる今は動くが、自分の足場ごと消える。切った後は呼べぬ)。
- `wsl --shutdown` は、動いている全ての distro と WSL 2 の仮想マシンを直ちに止める。
- 止まったことの確かめ(PowerShell で。何も走っていなければよい):

```powershell
wsl --list --running
```

- **合格の印**: 「実行中のディストリビューションはありません」の旨が出る(字は Windows の言語と版による)。
- **約 8 秒待ってから** WSL を開き直す(スタートメニューの Ubuntu・Windows Terminal・`wsl` のどれでもよい)。開き直した時に `/etc/wsl.conf` が読まれて、連携が切れた状態で上がる。

## 3. 切った後の確かめ

WSL を開き直した端末で、上から順に。**どれも、効いていれば「無い」「走らぬ」が正しい。** もし走ってしまったら、まだ切れていない(1-4 の中身と、2 節で本当に止めたかを見直す)。

### 3-1. Windows の物が呼べないこと

```bash
command -v wsl.exe;        echo "wsl.exe: exit=$?"
command -v cmd.exe;        echo "cmd.exe: exit=$?"
command -v powershell.exe; echo "powershell.exe: exit=$?"
```

- **合格の印**: 3 つとも出力が空で、`exit=1`(「道に無い」)。
- 道に無い事だけでなく、**道の外から直に呼んでも走らぬ**ことも見る(これが穴を塞いだ本当の確かめ。バージョンを見るだけで無害な呼び):

```bash
/mnt/c/Windows/System32/wsl.exe --version; echo "exit=$?"
/mnt/c/Windows/System32/cmd.exe /c ver;    echo "exit=$?"
```

- **合格の印**: どちらも Windows の応答(バージョンの表示)は出ず、`exit` が 0 でない(「cannot execute binary file: Exec format error」などの形)。**バージョンが表示されたら、まだ切れていない。** 字面は版による。公式の文書に切った後のメッセージの原文は無いので、「Windows の応答が出ない」を印とする。
- 補助の確かめ(実測は今の有効側だけ。切った後は消える見込みだが、公式には書かれていない):

```bash
ls /proc/sys/fs/binfmt_misc/
echo "WSL_INTEROP=${WSL_INTEROP:-unset}"
```

- 今(有効)の実測: `binfmt_misc` に `WSLInterop` があり、`WSL_INTEROP=/run/WSL/<数>_interop`。切った後は、`WSLInterop` が無く、`WSL_INTEROP` が `unset` になる見込み(推定)。

### 3-2. Windows の道が `$PATH` に無いこと

```bash
echo "$PATH" | tr ':' '\n' | /usr/bin/grep -c '^/mnt/'
```

- **合格の印**: `0`(今は 11)。`/mnt/c/...` の道が一本も無い。
- `/usr/lib/wsl/lib`(GPU 用の WSL の物)は `/mnt/` の下ではないので、残っていても構わない。

### 3-3. 鍵の境界の穴(0-2)が塞がったこと

```bash
command -v wsl.exe || echo "wsl.exe: not found (OK)"
/mnt/c/Windows/System32/wsl.exe --version 2>&1 | head -1
```

- **合格の印**: 1 行目が `wsl.exe: not found (OK)`。2 行目は Windows の版の表示でなく、`Exec format error` 系か「そのようなファイルは無い」系。**ここで `wsl.exe` が答えたら穴は開いたまま。** 穴が塞がったと家老へ伝えてはならない(1-4 の中身と、2 節で本当に止めたかを見直す)。
- 補足: 殿が Windows の PowerShell から打つ `wsl -u root`(`setup-key-boundary.md` の 4-2 の逃げ道)は、**切っても通る**。`[interop]` は「Linux 側から Windows を呼ぶ」向きの設定で、Windows 側から WSL を呼ぶ向きには効かぬ(推定)。これは殿の手元の物で、エージェントが打てる道ではない。

### 3-4. docker が使えること

```bash
docker version
docker compose version
```

- **合格の印**: `docker version` が Client と Server の両方を出す。`docker compose version` が版を出す。この 2 つは、**interop を切る前に今打っても通る**(陣の実測: Client 29.4.3・Server は Docker Desktop 4.74.0・Compose v5.1.4。`/var/run/docker.sock` は WSL の中の socket で、Windows のプロセスを呼ばない)。

公の image を引く確かめ(**殿が試す**。陣は pull を打たぬ):

```bash
docker pull hello-world
```

- **合格の印**: 引けて終わる。
- **ここが危うい所**: この機の `/usr/bin/docker-credential-desktop.exe` は、Windows 側の `/Docker/host/bin/docker-credential-desktop.exe` への symlink(実測)。docker の設定が認証の入れ物に Docker Desktop の物(`credsStore: desktop` など)を指していると、`docker pull`・`docker login` の度にこの `.exe` を呼ぶ。**interop を切ると呼べず、`error getting credentials` の類で pull が失敗する見込み**(推定。docker の設定の中身を陣は読まぬので、指しているかは分からぬ。足軽 2 の表に依る)。
- 失敗したら(殿が自分で選ぶ):
  1. 認証の入れ物の指定を外す。docker の設定のファイルの `credsStore`(と `credHelpers` の desktop を指す行)の行を、殿が手で外す。公の image の pull は認証なしで通る。ログイン済みの私的な image は使えなくなる。外す前に `.bak` を取る。
  2. それが重ければ、5 節で切り戻して、別の方法を考える。
- これは陣の中の仕事(peak-sim の試験で docker を使う物)に関わる。**切る前に、殿が一度 `docker pull hello-world` を interop が有効な今のうちに打ち、通ることを確かめておく**と、切った後の失敗が interop のせいだと切り分けやすい。

### 3-5. 陣の起動と、inbox の配り・ntfy が通ること

陣を起こす(0-4 の手順):

```bash
cd /home/nishikawa/projects/multi-agent-shogun
./shutsujin_departure.sh
```

- **合格の印**: 出陣の表示が最後まで出て、将軍の画面(`tmux attach-session -t shogun`)に入る。`wt.exe` の行は出ない(見つからないので飛ばされる)。出陣が止まらないこと。

起動後に、別の端末で:

```bash
# tmux のセッションが 2 つあること(将軍の本陣と家老・足軽の陣)
tmux list-sessions

# inbox の配り(watcher)が動いていること
pgrep -af inbox_watcher | head -3

# inbox の配りが通ること(家老へ 1 通。受け取った家老が読み、返すかは家老次第)
bash scripts/inbox_write.sh karo "interop を切った後の疎通の確かめ。返信は不要。" cmd_new shogun
```

- **合格の印**: `tmux list-sessions` に `shogun` と `multiagent`。`pgrep` が `inbox_watcher` を出す。`inbox_write.sh` が失敗せず終わり、家老の pane に `inbox1` の合図が届く。
- ntfy が通ること(殿の手元に通知が届く。値は出ない):

```bash
bash scripts/ntfy.sh "interop 切断後の疎通の確かめ"
```

- **合格の印**: 殿のスマホに通知が届く。`logs/ntfy.log` に失敗(`FAIL`)が出ない。`scripts/ntfy.sh` は `curl` で ntfy へ送る Linux 側の物で、Windows の連携に頼らぬ(読み取りで確認)。
- 届かなければ、interop とは別の原因(ネットワーク・設定)を先に疑う。

### 3-6. 切った後に殿が一度試すとよい物

`setup-key-boundary.md` の 0-2 の(c)の続き。陣が確かめられなかった物:

| 物 | 試し方 | 外れたら |
| --- | --- | --- |
| `claude` のログインと画像の貼り付け | `claude` を起こして動くか。画像の貼り付けを一度 | 4 節の `claude` の行 |
| `code`(WSL の端末から VS Code) | `code .` | VS Code 側から Remote-WSL で開く。統合端末のほうは、サーバー側の物を使うので動く見込み |
| `git` の認証 | `git ls-remote` を、殿が使う遠隔に対して | 4 節の `git-credential-manager` の行 |

## 4. 壊れる物の表

> **取り込み状況(2026-12-02)**: 足軽 1 の表(repo の中の `.exe` の呼びの洗い出し・`queue/reports/cmd337a_exe_calls.md`)と足軽 2 の表(家の側と docker・`queue/reports/cmd337b_host_side.md`)は、この版を書いた時点でまだ無い。下は**先に陣が読み取りで洗った物**(`setup-key-boundary.md` の 0-2「案 A の代償」と、docker の実測)から起こした暫定の表。二人の表が出来たら取り込み、差分を足す。

「やる事」の欄: **前** = 殿が切る前にやる事、**後** = 切った後にやる事。

| 壊れる物 | 起きること | 確かさ | 代わりの手 |
| --- | --- | --- | --- |
| `shutsujin_departure.sh` の Windows Terminal のタブ自動展開(`wt.exe`) | `appendWindowsPath=false` で `wt.exe` が道から消え、その枝は飛ばされる。**出陣は止まらぬ** | 読み取りの実測(`shutsujin_departure.sh:1191-1193`) | **後**: 殿が手で `tmux attach-session -t multiagent`(`csm`) |
| `first_setup.sh` の STEP 10.5(`cmd.exe /C "echo %USERPROFILE%"` で `.wslconfig` を探す) | `cmd.exe` が呼べず、「取得に失敗・手動で追加してください」の枝へ落ちる。`.wslconfig` の自動追記が無くなる | 読み取りの実測(`first_setup.sh:909`)。**初回セットアップの時だけ**で、日々の運用に関わらぬ | **前**または**後**: `.wslconfig` に足したい物があれば、殿が Windows 側で手で書く |
| `code` コマンド(WSL の端末から VS Code を開く) | 道から消え `command not found` | `command -v code` の結果は実測。統合端末の件は推定 | **後**: VS Code から Remote-WSL で開く。統合端末の中の `code` はサーバー側の物で動く見込み |
| `explorer.exe .`・`clip.exe`・`powershell.exe`・`notepad.exe` など殿が手で打つ Windows の道具 | 呼べぬ | 道の外れ(実測)。呼べぬ点は公式(`enabled=false`) | **後**: Windows 側の端末で打つ。クリップボードへ入れたい時は、Windows 側で |
| `wslpath` | 路の変換だけの Linux の物(`/usr/bin/wslpath`) | **連携なしで動くかは未確認** | **後**: 試す(`wslpath -w /tmp` など) |
| `claude` の本体の、Windows 側を呼ぶ機能 | 本体は Linux の ELF だが、`powershell.exe`(34 件)・`cmd.exe`(28 件)・`explorer.exe`(3 件)の字を含む。クリップボードの画像・ブラウザの起動(ログイン)が**あるかもしれぬ** | 文字列があるだけ。どの機能が使うかは**未確認** | **前**: 要る画像・ログインを済ませておく。**後**: 3-6 の確かめ |
| `docker`・`docker compose` の**本体** | 動く見込み。Linux の socket(`/var/run/docker.sock`)を使う | 陣の実測(interop 有効の今)。切った後は未確認 | **後**: 3-4 |
| **docker の認証の入れ物**(`docker-credential-desktop.exe`) | `credsStore` が desktop を指していれば、`docker pull`・`docker login` が失敗する見込み | symlink の存在は実測。指しているかは**陣は読まぬ**。失敗は推定 | **前**: 今のうちに `docker pull hello-world` が通ることを確かめる。**後**: 3-4 の手 |
| `~/.gitconfig` の `credential.helper` が `git-credential-manager.exe` 系の時 | 連携を切ると止まる | 陣は `~/.gitconfig` を読まぬので、有無は分からぬ。**殿が自分で見る**(`git config --global --get-all credential.helper` の出力に `.exe` があるか) | **前**: 有れば、別の helper に替える。陣の push は、殿の手元の端末で殿の鍵(`PUSH_APPROVED`)で打つ運用なので、陣の自動の経路は止まらぬ |
| 陣の日々の運用(出陣・inbox・報告・commit・ntfy) | 止まらぬ見込み。`claude`・`node`・`python3`・`git`・`gh`・`tmux`・`inotifywait`・`curl`・`ssh`・`bats` は Linux の物 | 読み取りの実測(`command -v` で道を見た) | **後**: 3-5 |
| `/mnt/c`・`/mnt/d` の**ファイルの読み書き** | 止まらぬ。`[automount]` の物で、`[interop]` ではない | `/etc/wsl.conf` に `[automount]` が無く既定のまま(実測) | ― |

> 足軽 1・2 の表が出来たら、ここに行を足す。**その時、上の暫定の行と食い違う所は、足軽 1・2 の実測を正とする。**

## 5. 戻し方

切った後、困った時の戻し方。**切った後でも、WSL の中の `sudo` で `/etc/wsl.conf` は直せる**(`sudo` は Windows の連携に頼らぬ。`[interop]` は Windows の `.exe` の起動の設定で、`sudo` や `/etc` の書き込みとは別の物)。

### 5-1. 戻す(どちらか)

(a) **1-2 の写しに戻す**(一番確実):

```bash
sudo cp -p /etc/wsl.conf.bak /etc/wsl.conf
cat /etc/wsl.conf
```

- **合格の印**: `[user]` の 2 行だけに戻っている。

(b) **`[interop]` の 2 行を消すか、`enabled=true` に直す**:

```bash
# [interop] の節ごと消す(エディタで開いて、空行・[interop]・2 行を消す)
sudo nano /etc/wsl.conf
```

- 消さずに残すなら、`enabled=true`・`appendWindowsPath=true` に直す(既定は両方 `true`)。

### 5-2. 効かせる

Windows の PowerShell で:

```powershell
wsl --shutdown
```

約 8 秒待って WSL を開き直す。

### 5-3. 戻ったことの確かめ

```bash
command -v wsl.exe
echo "$PATH" | tr ':' '\n' | /usr/bin/grep -c '^/mnt/'
```

- **合格の印**: `wsl.exe` の道が出る(`/mnt/c/Windows/system32/wsl.exe`)。`/mnt/` の項が 0 より多い(切る前は 11)。
- **戻すと、鍵の境界の穴(0-2)が再び開く**。戻す時は、`docs/factory-design.md` の決めと `setup-key-boundary.md` の 0-2 に戻したことを、家老・将軍へ伝える。

## 出典

- WSL の `wsl.conf` の `[interop]`(`enabled`・`appendWindowsPath`)・distro ごとの設定・効く時: <https://learn.microsoft.com/windows/wsl/wsl-config>
- `wsl --shutdown`・`wsl --terminate`・`wsl --user`: <https://learn.microsoft.com/windows/wsl/basic-commands>
- 鍵の境界の設定手順(0-2 の穴): `docs/factory/setup-key-boundary.md`
- 設計: `docs/factory-design.md`(WSL の Windows 連携を切る決め・cmd_332、2026-12-02)
- 陣の中の実測: `shutsujin_departure.sh`(出陣の option・STEP 8 の `wt.exe`)・`first_setup.sh:909`・`/etc/wsl.conf`・`/proc/sys/fs/binfmt_misc/`・`$PATH`・`/usr/bin/docker-credential-desktop.exe`
