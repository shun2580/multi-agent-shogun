# WSL の Windows 連携(interop)を切る手順(殿が手で打つ)

エージェントが `wsl.exe -u root` で root になれる穴(`docs/factory/setup-key-boundary.md` の 0-2)を塞ぐため、WSL の Windows 連携を切る手順。決めたのは殿(2026-12-02 10:05、案 A)。設計の根拠は `docs/factory-design.md` の決め(cmd_332)。

- **陣(エージェント)はこの手順の命令を一つも打たない。** `/etc` の書き換え・sudo・`wsl --shutdown` は、すべて殿の手番。
- 命令は上から順に、そのまま写して打てる。`$` は打たない。`#` で始まる行は説明。
- 打つ場所は、**エージェントの pane の外にある別の端末**(sudo の認証が端末ごとに残るため。理由は `setup-key-boundary.md` 冒頭)。`wsl --shutdown` だけは **Windows の PowerShell**。
- **この手順で「実測した」と書いたのは、WSL の中で読み取りだけで確かめた物**。切った後の挙動は、陣が打って確かめたのは 3-1 の補助の確かめ(読み取り)だけ。公式の文書にある事・読み取りの実測・推定を、そのつど分けて書く。
- **「殿の実測」と書いたのは、殿が interop を切った後に打って確かめた結果**(2026-12-02。陣は打っておらぬ)。それ以外の「今」は、切る前(interop が有効な時)を指す。
- **docker は、切るだけでは `docker pull` が落ちる**(殿の実測)。`~/.docker/config.json` の `credsStore` を外す手は効かず、docker の設定の置き場を別にする手(0-5 の (1))で通った。

## 切ると何が起きるか(先に)

| 項目 | 内容 |
| --- | --- |
| 切る設定 | `/etc/wsl.conf` の `[interop]` に `enabled=false`(Windows のプロセスを WSL から起動することを止める)と `appendWindowsPath=false`(`$PATH` に Windows の道を足すことを止める) |
| 効く時 | **WSL が完全に止まって起き直した後**。PowerShell で `wsl --shutdown` を打つ(2 節) |
| 失う物 | `wsl --shutdown` で、**全 tmux・全エージェントの会話・watcher・走っている試験**が消える。`queue/` の YAML・`dashboard.md`・commit 済み/未 commit のファイルは残る |
| 塞がる穴 | WSL の中から `wsl.exe`・`cmd.exe`・`powershell.exe` が呼べなくなる。`setup-key-boundary.md` の 0-2 の穴(`wsl.exe -u root`)が閉じる |
| 壊れる物 | 4 節の表(docker の認証の入れ物が本命で、docker の設定の置き場を別にして通す。殿が切る前に済ませる物は 0-5) |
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
- 出陣の後ろの段(`shutsujin_departure.sh` の STEP 8)に、Windows Terminal のタブを自動で開く呼び(`wt.exe …`)がある。切った後は `wt.exe` が見つからず、タブの自動展開は飛ばされて出陣は続き、手で attach する手を知らせる 1 行が出る。**家老・足軽の画面は殿が手で開く**: `tmux attach-session -t multiagent`(3-5)。
- 陣の起動と日々の働きに要る道具(`claude`・`gh`・`git`・`node`・`npm`・`python3`・`tmux`・`inotifywait`・`curl`・`flock`・`ssh`・`bash`・`docker`)は、すべて `/usr/bin` か `~/.npm-global/bin` の Linux の物で、`/mnt/c` の物は 0(実測。足軽 1・2)。`appendWindowsPath=false` で消えるのは Windows の道だけで、これらは残る。起動のあとの確かめは 3 節(3-5 の先頭で、この道具が `/mnt/` の外から引かれることを見る)。
- 起動・通知・5 つの hook・inbox の配りは、Windows の物を一つも呼ばぬ(`scripts/` 全体の探しで `.exe` の呼び 0。足軽 1・2)。壊れる呼びは、出陣の `wt.exe`(上の項)と、初回導入の `first_setup.sh` の `cmd.exe` の 2 行だけ。

### 0-5. 切る前に、殿が決める・確かめる物(壊れる見込みの物)

足軽 1・2 の洗い出し(repo の中・家の側・docker)の結果、**interop を切る前に殿の手で済ませておく物**が 4 つ((1) が本命、(4) は確かめるだけ)。表の全体は 4 節。

#### (1) docker の認証の入れ物(本命・手当て無しで切ると `docker pull` が落ちる)

- **`~/.docker/config.json` の `credsStore` を外す手は効かぬ。打たぬこと。** Docker Desktop が起動のたびに `credsStore: desktop.exe` を書き戻すため(殿の実測 2026-12-02。外してあっても、切った後の `docker pull` が `error getting credentials` で落ちた)。
- 事実(陣の実測・切る前): `~/.docker/config.json` の鍵は `credsStore` の 1 つだけで、値は `desktop.exe`(Docker Desktop の `docker-credential-desktop.exe` を呼ぶ指定)。`credHelpers` は空。`/usr/bin/docker-credential-desktop.exe` は Windows 側への symlink。詳細・根拠・他の案は 4-2 節。
- **通った手(4-2 節の案 (b))**: docker の設定の置き場を、資格情報の指定が無い `~/.docker-wsl` に替える。`DOCKER_CONFIG` を替えると CLI の plugin の探し所も `$DOCKER_CONFIG/cli-plugins` に移るので、symlink で compose・buildx を引き継ぐ。
- 手(殿が打つ。陣は `~/.docker`・`~/.docker-wsl`・`~/.bashrc` に書かぬ)。3 手とも、すでに在る物は上書きせぬ形にしてある:

```bash
# 1. 空の config を作る
mkdir -p ~/.docker-wsl
[ -e ~/.docker-wsl/config.json ] || echo '{}' > ~/.docker-wsl/config.json

# 2. plugin(compose・buildx)を引き継ぐ symlink
[ -e ~/.docker-wsl/cli-plugins ] || ln -s "$HOME/.docker/cli-plugins" ~/.docker-wsl/cli-plugins

# 3. 以後の shell に効かせる
/usr/bin/grep -qxF 'export DOCKER_CONFIG="$HOME/.docker-wsl"' ~/.bashrc || echo 'export DOCKER_CONFIG="$HOME/.docker-wsl"' >> ~/.bashrc
```

確かめ(**新しい端末を開いて**打つ):

```bash
echo "${DOCKER_CONFIG:+set}"
ls -l ~/.docker-wsl/cli-plugins
docker pull hello-world
docker compose version
docker buildx version
docker context ls
```

- **合格の印**: 1 行目が `set`(空行なら引き継がれておらぬ)。`ls -l` が `~/.docker/cli-plugins` への symlink を示す。`docker pull hello-world` が引けて終わる。compose・buildx が版を出す。`docker context ls` の使用中(`*`)が `default` で、接続先が `unix:///var/run/docker.sock`。
- 殿の実測(2026-12-02・切った後): この手で `docker pull`・compose v5.1.4・buildx v0.33.0・context `default`(unix socket)が通った。
- 効く範囲: `export` は `~/.bashrc` を読んだ shell と、その子に効く。すでに起きている process(起動済みのエージェントを含む)には効かぬので、手を打った後に新しい端末から陣を起こす。対話でない shell が `~/.bashrc` を読むかは、中身しだい(陣は読んでおらぬ)。
- 代償:
  - この置き場で `docker login` すると、`credsStore` が無いので、トークンは `~/.docker-wsl/config.json` に base64(平文同然)で残る。私的な image を引く要が出たら、Linux 用の helper(`pass` など)を考える(4-2 節の案 (c))。
  - `docker login` で Windows の資格情報マネージャに入っているトークンは、この置き場からは使わぬ。
  - docker の設定の置き場が替わるので、`~/.docker` の側の設定は引き継がれぬ。引き継ぐのは symlink した `cli-plugins` だけ。
- 戻し方は 5-4(戻す時だけ打つ物ゆえ、ここには置かぬ)。

#### (2) 殿の `git` の `credential.helper`(陣は `~/.gitconfig` を読まぬので、殿が自分の目で見る)

```bash
git config --show-origin --get-all credential.helper
```

- **合格の印**: 出力が空、または `.exe`・`git-credential-manager` を含まぬ(`store`・`cache`・`gh auth git-credential` など Linux の物)。
- **`.exe` や `git-credential-manager` を含んでいたら**、interop を切ると Windows の GCM を呼べず、WSL の中の殿の `git` の https 認証が止まる(推定。公式の文書で確かめておらぬ)。切る前に別の helper に替える(例: `gh auth setup-git`、または ssh の遠隔へ)。
- 殿の push は「殿が手元の端末で殿の鍵で打つ」運用(CLAUDE.md の push 承認の運用)。ssh の鍵で通るなら、この helper には頼らぬので影響は無い見込み(推定)。陣の自動の経路は、そもそも push を打たぬ(F007)。
- `~/.ssh/config` に Windows の `.exe`(ssh-agent を橋渡しする物など)を呼ぶ行が無いかも、殿が見る: `/usr/bin/grep -n '\.exe' ~/.ssh/config`(**合格の印**: 何も出ない。陣は `~/.ssh` を読まぬので未確認)。
- 陣が確かめて**合った**所(殿の確かめを軽くする): 8 つの repo の `.git/config` には `credential`・`sshCommand`・`.exe`・`gpg.program`・`askpass` の行が 0、`/etc/gitconfig` は無く、`ssh` は Linux の `/usr/bin/ssh` が引かれる(足軽 1)。つまり **未確認で残るのは `~/.gitconfig` と `~/.ssh/config` の中だけ**。陣は両方とも読まぬ。

#### (3) VS Code の Remote-WSL(未確認・切った後に殿が試す)

- `~/.vscode-server` は在る。VS Code を **Windows 側から**「WSL に接続」で開く向きは、WSL から Windows を呼ばぬので影響が小さいと見るが、**公式の文書で確かめておらぬ**(推定ですらない)。
- 切った後に一度、Windows 側の VS Code から WSL に繋いでみる(3-6 の表)。繋がらなければ 5 節で戻す。

#### (4) `claude` が今ログイン済みで動いていること(確かめるだけ・切る前の手は無い)

- `claude` 本体は `powershell.exe` を絶対路でも持つ(4-1 の `claude` の行)。ログインのブラウザの起動などが、interop を切ると止まるかもしれぬが、**どの機能かは未確認**。
- 切る前にやる事は無い。今のログインが保たれているなら、切った後も日々の働き(出陣・inbox・報告・commit)は続く見込み(陣の呼びは claude の外の `.exe` が 0)。切った後に `/login` と画像の貼り付けを一度試す(3-6)。**再ログインが要る時にだけ**響く見込みなので、切る日は、ログインが切れていない(`claude` が普通に動く)ことを先に見ておく。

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

- **合格の印**: 3 つとも出力が空で、`exit=1`(「道に無い」)。`wsl.exe` は殿の実測でも `exit=1`。
- 道に無い事だけでなく、**道の外から直に呼んでも走らぬ**ことも見る(これが穴を塞いだ本当の確かめ。バージョンを見るだけで無害な呼び):

```bash
/mnt/c/Windows/System32/wsl.exe --version; echo "exit=$?"
/mnt/c/Windows/System32/cmd.exe /c ver;    echo "exit=$?"
```

- **合格の印**: どちらも Windows の応答(バージョンの表示)は出ず、`exit` が 0 でない(「cannot execute binary file: Exec format error」などの形)。**バージョンが表示されたら、まだ切れていない。** 字面は版による。公式の文書に切った後のメッセージの原文は無いので、「Windows の応答が出ない」を印とする。殿の実測では、`/mnt/c/Windows/System32/wsl.exe --version` は `exit=1`。
- 補助の確かめ(切れた印になるのは `WSL_INTEROP` の側だけ。`WSLInterop` の有無は印にならぬ):

```bash
ls /proc/sys/fs/binfmt_misc/
echo "WSL_INTEROP=${WSL_INTEROP:-unset}"
```

- 切る前(有効)の実測: `binfmt_misc` に `WSLInterop` があり、`WSL_INTEROP=/run/WSL/<数>_interop`。
- 切った後の実測(陣が読み取りで見た): `WSL_INTEROP` は `unset`。**`/proc/sys/fs/binfmt_misc/WSLInterop` は残り、`enabled`(`interpreter /init`)のまま。** ゆえに `WSLInterop` の有無は切れた印にならぬ。**印は、上の「直に呼んで Windows が答えぬこと」**。

### 3-2. Windows の道が `$PATH` に無いこと

```bash
echo "$PATH" | tr ':' '\n' | /usr/bin/grep -c '^/mnt/'
```

- **合格の印**: `0`(切る前は 11。殿の実測でも切った後は 0)。`/mnt/c/...` の道が一本も無い。
- `/usr/lib/wsl/lib`(GPU 用の WSL の物)は `/mnt/` の下ではないので、残っていても構わない。
- 補助の確かめ(`/mnt/d` の読み書きは `[automount]` の物で、interop を切っても残るはず。`config/settings.yaml:109,112` の置き場):

```bash
ls -d /mnt/d /mnt/d/projects
```

- **合格の印**: 2 つの道が出る(切る前の実測で出る。切った後も `/mnt/d` が見えることは殿の実測)。出なければ、連携でなく `[automount]` の異変を疑う(公式では別の設定)。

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

- **合格の印**: `docker version` が Client と Server の両方を出す。`docker compose version` が版を出す。切る前の陣の実測は Client 29.4.3・Server は Docker Desktop 4.74.0・Compose v5.1.4。`/usr/bin/docker` は `/mnt/wsl/docker-desktop/cli-tools/…` への symlink で Linux の実行ファイル、`/var/run/docker.sock` は WSL の中の socket で、どちらも Windows のプロセスを呼ばない。切った後も、サーバー 29.4.3 に繋がる(殿の実測)。
- 手元の image だけで動く操作(`docker ps`・`run`・`exec`・`logs`・手元の image での `compose up`)も、同じ経路ゆえ動く見込み(推論)。

0-5 の (1) が効いていることの確かめ(**殿が、新しい端末で打つ**。陣は pull を打たぬ):

```bash
echo "${DOCKER_CONFIG:+set}"
docker pull hello-world
docker compose version
docker buildx version
docker context ls
```

- **合格の印**: 1 行目が `set`(値は出さぬ形。空行なら `DOCKER_CONFIG` が引き継がれておらぬ)。`docker pull hello-world` が引けて終わる。compose・buildx が版を出す。`docker context ls` の使用中(`*`)が `default` で、接続先が `unix:///var/run/docker.sock`。
- 殿の実測(2026-12-02・切った後・0-5 の (1) の手の後): `docker pull`・compose v5.1.4・buildx v0.33.0・context `default`(unix socket)が通った。
- **0-5 の (1) を済ませていないと**、`docker pull` は `error getting credentials` で落ちる(殿の実測)。`~/.docker/config.json` の `credsStore` を外しただけでも、Docker Desktop が起動のたびに書き戻すので同じ。
- 失敗したら: まず 1 行目が `set` かを見る(空行なら、新しい端末を開くか、0-5 の (1) の 3 手目を見直す)。`set` でも落ちるなら 4-2 節の他の案を見るか、5 節で切り戻す。
- これは陣の中の仕事(peak-sim の試験が公の image を引く)に関わる。**切る前に 0-5 の (1) を済ませ、`docker pull hello-world` を通しておく**と、切った後に失敗しても、interop のせいだと切り分けやすい。

### 3-5. 陣の起動と、inbox の配り・ntfy が通ること

陣を起こす(0-4 の手順):

```bash
cd /home/nishikawa/projects/multi-agent-shogun
./shutsujin_departure.sh
```

- **合格の印**: 出陣の表示が最後まで出て、将軍の画面(`tmux attach-session -t shogun`)に入る。`wt.exe` が見つからないのでタブの自動展開は飛ばされ、手で attach する手を知らせる 1 行が出る。出陣が止まらないこと。

出陣の後、`multiagent` のタブは自動で開かぬ(`wt.exe` が無いため)。**殿が別のタブ(端末)を開いて打つ**:

```bash
tmux attach-session -t multiagent
```

- **合格の印**: 家老・足軽の陣(tmux のセッション `multiagent`)の画面に入り、エージェントの pane が並んで見える。「can't find session」などが出たら、出陣が最後まで終わっておるかを見る(`tmux list-sessions`)。
- 将軍の画面に入り直す時は `tmux attach-session -t shogun`。

起動の前に、陣の主な道具が `/mnt/` の外から引かれること(Windows の道が消えても、陣の道具は残る):

```bash
for c in claude gh git node npm python3 tmux inotifywait curl flock ssh bash docker; do
  printf '%s=%s\n' "$c" "$(command -v "$c" || echo MISSING)"
done
```

- **合格の印**: 13 行すべてに `MISSING` が無く、道が `/mnt/` で始まらぬ(`claude` は `~/.npm-global/bin`、他は `/usr/bin`。今も同じ=実測)。`/mnt/` で始まる物や `MISSING` があれば、陣の起動の前に、その道具の入れ所を見直す。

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

- **合格の印**: 殿のスマホに通知が届く。`logs/ntfy.log` に失敗(`FAIL`)が出ない。`scripts/ntfy.sh` は `curl` で ntfy へ送る Linux 側の物(`:63-73`)で、Windows の連携に頼らぬ(読み取りで確認。`scripts/`・`lib/`・`config/` を `.exe`・`powershell`・`cmd.exe`・`wslpath`・`/mnt/c` で探すと、当たるのは `scripts/inbox_watcher.sh:4382` のコメント 1 行だけで呼びではない。呼びは出陣の `shutsujin_departure.sh` と初回の `first_setup.sh` の 2 本のみ=足軽 2 の洗い出し)。リポジトリの 5 つの hook(`.claude/settings.json`)も全部 `bash scripts/…sh` で、Windows の物を呼ばぬ。
- 届かなければ、interop とは別の原因(ネットワーク・設定)を先に疑う。

### 3-6. 切った後に殿が一度試すとよい物

`setup-key-boundary.md` の 0-2 の(c)の続き。陣が確かめられなかった物:

| 物 | 試し方 | 外れたら |
| --- | --- | --- |
| `claude` のログイン(`/login`・ブラウザを開く所)と画像の貼り付け | `claude` を起こして普通に動くか。`/login` を一度、画像の貼り付けを一度(`claude` 本体は `powershell.exe` を絶対路でも持つ。どの機能が使うかは未確認なので、実際に試すしかない) | 4-1 節の `claude` の行。止まっても出陣・inbox・報告・commit には響かぬ見込み。ログインが切れて困るなら 5 節で戻す |
| 出陣の Windows Terminal のタブ | `./shutsujin_departure.sh` の後、タブは自動で開かぬ。別のタブで `tmux attach-session -t multiagent` を打って入れること(3-5) | 4-1 節の `wt.exe` の行。出陣は止まらぬ見込み(3-5) |
| `code`(WSL の端末から VS Code) | `code .`(`code` は `/mnt/c/…/bin/code` の shim で、道から消えるので **`command not found` が正しい**) | VS Code 側から Remote-WSL で開く。統合端末のほうは、サーバー側の物を使うので動く見込み |
| VS Code の Remote-WSL(Windows 側から WSL に繋ぐ) | Windows 側の VS Code で「WSL に接続」。繋がって、フォルダが開けること | 未確認の物(0-5 の (3))。繋がらなければ 5 節で戻す |
| `git` の認証 | `git ls-remote` を、殿が使う遠隔に対して | 4-1 節の `credential.helper` の行。0-5 の (2) |
| `docker pull` | `docker pull hello-world`(3-4) | 0-5 の (1)・4-2 節 |
| `wslpath` | `wslpath -w /tmp`(Linux の実行ファイルだが、interop なしで答えるかは未確認) | 4-1 節の `wslpath` の行。`first_setup.sh` 以外は使わぬので、陣の運用は止まらぬ |

## 4. 壊れる物の表

> **取り込み状況(2026-12-02)**: 足軽 2 の表(家の側と docker・`queue/reports/cmd337b_host_side.md`)と足軽 1 の表(repo の中の `.exe` の呼び・`queue/reports/cmd337a_exe_calls.md`)は、どちらも軍師 PASS で、取り込み済み。重なる行は一つにした。
>
> **二人の表の食い違いと、決めた理由**(決めるにあたり、コードと実機を読み直した):
>
> | 食い違い | 足軽 1 | 足軽 2 | 決め |
> | --- | --- | --- | --- |
> | `wt.exe` が無い時の案内の行 | `-t` を付けた時だけ出る | 常に出る | **`-t` を付けた時だけ**。`shutsujin_departure.sh:1189-1197` は `if [ … ] && command -v wt.exe` の `elif [ "$OPEN_TERMINAL" = true ]` の枝(コードを読んだ) |
> | `first_setup.sh:909` で `cmd.exe` が無い時 | 「手動で追加してください」の枝へ落ちる | 工程を飛ばす | **枝へ落ちて案内を出す**(`:942-947`)。飛ばすのでなく、手で足す案内が出る(コードを読んだ) |
> | `wslpath` | 壊れぬ見込み | interop 不要 | どちらも打って確かめておらぬ=**未確認**のまま(3-6 で殿が試す)。使うのは `first_setup.sh:912` だけで、909 が空なら到達もせぬ |
> | `claude` 本体の `powershell.exe`・`cmd.exe`・`explorer.exe` の字の数 | 33・26・3(前後 50 字の重複を除いた数) | ― | 数え方の違い。生の出現数は 34・28・3(今回、読み取りの `grep -a -o` で数え直した)。**数は意味を持たぬ**。大事なのは、`powershell.exe` を絶対路(`/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe`)でも持つ点で、絶対路は PATH を消しても防げず、interop を切って初めて止まる |
>
> 上の表の 1 行目と 4-1 節の行番号は、出陣の script を直す前の読み。直しの後は、`wt.exe` が無ければ `-t` の有無に依らず、手で attach する手を知らせる 1 行が出る。
>
> 二人の実測が食い違わぬ所(docker の `credsStore`・壊れる呼びの 2 行・通知と hook が Windows を呼ばぬ事)は、そのまま採った。

「やる事」の欄: **前** = 殿が切る前にやる事、**後** = 切った後にやる事。「確かさ」の欄の **実測** = 陣が読み取りで確かめた事、**殿の実測** = 殿が切った後に打って確かめた事、**推論** = 公式の文書や実測から導いたが打って確かめておらぬ事、**未確認** = 確かめておらぬ事。

### 4-1. 表

| 壊れる物 | 起きること | 確かさ | 代わりの手・やる事 |
| --- | --- | --- | --- |
| **docker の認証の入れ物**(`docker-credential-desktop.exe`・`credsStore: desktop.exe`) | `docker pull` が `error getting credentials` で落ちる。`login`・取得の要る `build`・`compose pull` も失敗する見込み。**本命**。詳細は 4-2 | symlink と `credsStore` の値は**実測**。pull の失敗と、`credsStore` が起動のたびに書き戻されることは**殿の実測**。他の操作の失敗は**推論** | **前**: 0-5 の (1)(`DOCKER_CONFIG` で設定の置き場を別にする。`credsStore` を外す手は効かぬ)。**後**: 3-4 |
| 殿の `~/.gitconfig` の `credential.helper` が `git-credential-manager.exe` 系の時 | 連携を切ると、WSL の中の殿の `git` の https 認証が止まる | 陣は `~/.gitconfig` を読まぬので、有無は**未確認**。止まるのは**推論** | **前**: 0-5 の (2)。陣の自動の経路は push を打たぬので止まらぬ |
| `~/.ssh/config` に Windows の `.exe` を呼ぶ行がある時 | その経路が止まる | 陣は `~/.ssh` を読まぬので**未確認** | **前**: 0-5 の (2) の末尾 |
| VS Code の Remote-WSL | 切った後も繋がるか、公式の文書で確かめておらぬ | **未確認** | **後**: 0-5 の (3)・3-6 |
| `code`(WSL の素の端末から VS Code) | 道から消え `command not found`。`/mnt/c/…/bin/code` は 2073 B の shim で Windows の `Code.exe` を起こす | `command -v code` は**実測**。道から消えるのは公式(`appendWindowsPath`) | **後**: Windows 側の VS Code から「WSL に接続」。統合端末の中の `code` はサーバー側の物で動く見込み(推論) |
| `explorer.exe .`・`clip.exe`・`powershell.exe`・`cmd.exe`・`notepad.exe` など、殿が手で打つ Windows の道具 | 呼べぬ。陣は使わぬ(リポジトリの探しで 0) | 道の外れは**実測**。呼べぬ点は公式(`enabled=false`) | **後**: Windows 側の端末で打つ |
| `shutsujin_departure.sh:1191,1193` の Windows Terminal のタブ自動展開(`command -v wt.exe` → `wt.exe -w 0 new-tab wsl.exe -e bash -c "tmux attach-session -t multiagent" &`) | `wt.exe` が PATH から消え、1191 が偽になって 1193 は飛ぶ(`set -e` だが `if` の条件ゆえ中断せぬ)。**出陣は止まらぬ**。タブが自動で開かぬだけで、手で attach する手を知らせる 1 行が出る(直し前は `-t` を付けた時だけ出た。冒頭の表) | **実測**(`shutsujin_departure.sh:1189-1197`。足軽 1・2・本書が同じ行を読んだ) | **後**: 殿が別のタブで `tmux attach-session -t multiagent`(3-5)。陣の起動に**要らぬ**(便のみ) |
| `first_setup.sh:909` の `cmd.exe /C "echo %USERPROFILE%"`(STEP 10.5・`.wslconfig` を探す) | `cmd.exe` が呼べず `WIN_USER_DIR` が空になり、「Windowsユーザーディレクトリの取得に失敗しました」「手動で `%USERPROFILE%\.wslconfig` に追加してください」の枝(`:942-947`)へ落ち、結果の表に「WSL メモリ最適化: 手動設定必要」が残る。**初回の導入の時だけ**で、日々の運用に関わらぬ。`set -e` だが、`cmd.exe … \| tr` の最後は `tr` ゆえ止まらぬ | **実測**(`first_setup.sh:909-947` を読んだ) | **前**または**後**: `.wslconfig` に `[experimental]` と `autoMemoryReclaim=gradual` を足したければ、殿が Windows 側で手で書く。陣の起動に**要らぬ** |
| `first_setup.sh:912` の `wslpath "$WIN_USER_DIR"` | 909 が空なら到達せぬ。`wslpath` 自体(`/usr/bin/wslpath`)が連携なしで答えるかは**未確認**。使うのはここだけ | **未確認**(足軽 1・2 とも「壊れぬ見込み」。打って確かめておらぬ) | **後**: `wslpath -w /tmp` で試す(3-6)。陣の運用は使わぬので止まらぬ |
| `first_setup.sh:84-88` の `grep -qi microsoft /proc/version`(WSL か判定) | 壊れぬ。カーネルの文字列で、interop と無関係 | **実測**(足軽 1) | ― |
| `first_setup.sh`・`config/settings.yaml` ほかの、`wsl --shutdown`・「Windows の PowerShell で」の**案内の字** | 壊れぬ。字を出すだけで呼ばぬ | **実測**(足軽 1。`first_setup.sh:484,545,896,929,938`) | ― |
| `config/settings.yaml:109,112` の `/mnt/d/projects/multi-agent-shogun/logs/`・`…/skills/`(`logging.path`・`skill.local_path`) | 壊れぬ。`/mnt/d` の読み書きは `[automount]` の物で、`[interop]` ではない。`/mnt/d`・`/mnt/d/projects` は今在る(`ls -d` で確認)。この 2 つのキーを読む所は `scripts/`・`lib/`・`shutsujin_departure.sh` に 0 件(設定だけで読み手が無い) | **実測**(足軽 1 の grep と本書の `ls -d`)。切った後は公式の文書(`/mnt/c` は残る)からの推論 | **後**: 3-2 の補助の確かめ |
| `install.bat`(`wsl.exe --version`・`powershell -Command "wsl --install …"` ほか 10 行) | 壊れぬ。**Windows 側で走る**初回のインストーラで、WSL の中の呼びではない(interop の設定の外) | **実測**(足軽 1) | ― |
| `.trials/*` の写し(本陣の `shutsujin_departure.sh`・`first_setup.sh` などの複製・追われぬ) | 上の 2 行と同じ行が複製されている。試験で走らせた時だけ、同じ形で壊れる | **実測**(足軽 1) | 試験の時に同じ代わりの手 |
| 他の repo(peak-sim・portforio-v2・time-slot-reservation-api・advisory-runbook 系・go-harvester・rstools・zenn-content・inline-paste-for-claude・php83-practice) | **WSL から Windows を呼ぶ物は 0**。当たりは `.gitignore` の `*.exe`・Go の `GOOS=windows` の成果物名(GitHub のランナーで走る)・コメントの「WSL」の字・`advisory-runbook` が `claude --disallowedTools` に渡す道具名の `"PowerShell"`(Windows を呼ぶのではない)・`node_modules`/`vendor` の第三者の物のみ。**peak-sim は docker だけ**(4-2) | **実測**(足軽 1 の grep。docs と `*.md`・`*.json` は除く) | ― |
| `claude` の本体の、Windows 側を呼ぶ機能 | 本体は Linux の ELF(`claude.exe` の名だが `file` で ELF 64-bit)。`powershell.exe`・`cmd.exe`・`explorer.exe` の字を含み、**`/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe` を絶対路でも持つ**(PATH を消しても防げず、interop を切って初めて止まる)。読めた文脈に、レジストリの読み(`HKCU:\Softw…`・既定のブラウザの検出に見えるが**未確認**)がある。`wslpath` は `/usr/bin/wslpath` を直に呼ぶ(Linux の変換ゆえ残る見込み)。`cmd.exe` は Windows ネイティブの分岐の字で、WSL からの呼びは未確認。`explorer.exe` はプロセス名の判別の字で呼びではない | 字の在りは**実測**(足軽 1・本書の `grep -a -o` の数え直し)。**どの機能が止まるかは未確認**(打って試すのは Windows の物を走らせるゆえ陣は不可) | **前**: 殿が今のログインで動いている事を確かめておく(0-5 の (4))。**後**: 3-6 の `/login`・画像の貼り付け。止まっても出陣・inbox・報告・commit には響かぬ見込み(陣の呼びは claude の外の `.exe` が 0) |
| 通知(`scripts/ntfy.sh`・`ntfy_listener.sh`)・5 つの hook・watcher(`inbox_watcher.sh`・`watcher_supervisor.sh`)・`lib/`・`instructions/`・`tests/` | 壊れぬ。Windows 側を呼ばぬ。`scripts/` 全体で `.exe` の呼び 0(`inbox_watcher.sh:4382` はコメントのみ)。`notify-send`・`paplay`・`xdg-open`・`wslview` は元より PATH に無い | **実測**(足軽 1・2 が別々に grep) | **後**: 3-5 |
| `.git/config`(8 repo)・`/etc/gitconfig` | 全 8 repo で `credential`・`sshCommand`・`.exe`・`gpg.program`・`editor`・`askpass` に当たる行は 0。`/etc/gitconfig` は無い。**repo 側の設定では、git の道に Windows の物は挟まっておらぬ** | **実測**(足軽 1) | `~/.gitconfig` だけが未確認(上の行・0-5 の (2)) |
| `ssh` | `/usr/bin/ssh`(Linux)が先に引かれる。Windows の OpenSSH(`/mnt/c/Windows/System32/OpenSSH/`)は PATH の後ろで使われておらぬ | **実測**(足軽 1。`command -v`) | `~/.ssh/config` の中は未確認(上の行・0-5 の (2)) |
| `docker`・`docker compose` の**本体** | 動く見込み。`/usr/bin/docker` は `/mnt/wsl/docker-desktop/cli-tools/…` への Linux の ELF の symlink、接続は `unix:///var/run/docker.sock`(`desktop-linux` の `npipe` は元より WSL から使えぬ) | 切る前の**実測**。切った後は、サーバー 29.4.3 に繋がることと、0-5 の (1) の手の後の compose v5.1.4 が**殿の実測** | **後**: 3-4 |
| Windows 側の `docker` | `PATH` の後ろにあり、`/usr/bin/docker` が先に当たるので使われておらぬ。`appendWindowsPath=false` で消えるが影響なし | **実測**(`which -a docker`) | ― |
| 陣の日々の運用(出陣・inbox・報告・commit・ntfy・hook・tmux のコピー) | 止まらぬ見込み。`claude`・`gh`・`git`・`node`・`npm`・`python3`・`tmux`・`inotifywait`・`curl`・`flock`・`ssh`・`bash`・`go`・`opencode`・`gemini`・`ollama` は全て `/usr/bin`・`/usr/local/bin`・`~/.npm-global/bin`・`~/go/bin` の Linux の物(**`/mnt/c` の物は 0**)。`scripts/ntfy.sh:63-73` は `curl`。5 つの hook は全て `bash scripts/…sh`。tmux のコピーは OSC 52(`set-clipboard external`・`copy-command` は空)で、`clip.exe` を呼ぶ設定が無い | **実測**(`command -v`・`.claude/settings.json`・稼働中の tmux の設定・探し) | **後**: 3-5 |
| `~/.bashrc`・`~/.profile` | `.exe`・`wslpath`・`/mnt/c`・`powershell`・`clip`・`explorer`・`code` に当たる行は 0。PATH に足すのは Linux 側の道のみ | **実測** | ― |
| 環境変数 `WSL_INTEROP` | interop 用の socket。切れば無効(3-1 の補助の確かめ) | **実測**(切る前の値と、切った後の `unset`) | ― |
| `/mnt/c`・`/mnt/d` の**ファイルの読み書き** | 止まらぬ。`[automount]` の物で、`[interop]` ではない(公式。`/mnt/c` は残る) | `/etc/wsl.conf` に `[automount]` が無く既定のまま(**実測**)。公式の文書。切った後も `/mnt/d` が見える(**殿の実測**) | ― |

リポジトリの `.sh` を `.exe`・`powershell`・`cmd.exe`・`wslpath`・`/mnt/c`・`clip.exe` で探すと、当たるのは `shutsujin_departure.sh`・`first_setup.sh` と、`scripts/inbox_watcher.sh:4382` のコメント 1 行(「WSL2 の `/mnt/c/` は inotify の事象を落とすことがある」という説明で、呼びではない)だけ(陣の実測)。

もとから無い物(interop とは無関係): `jq`・`yq`・`codex`・`notify-send`・`xdg-open`・`wslview`(いずれも `command -v` が無い)。殿の手元のデスクトップ通知(BurntToast など)の呼びも、リポジトリには無い(探して 0)。通知は ntfy(スマホ)のみと読める。

### 4-2. docker の節

#### 何が Windows 側に頼るか(実測)

| 物 | 実の姿 | interop |
| --- | --- | --- |
| `docker` 本体 | `/usr/bin/docker` → `/mnt/wsl/docker-desktop/cli-tools/usr/bin/docker`(Linux の ELF。Docker Desktop が `docker-desktop` distro から bind マウントした物) | 要らぬ |
| `docker compose` | v5.1.4。`/usr/bin/docker-compose` → `/mnt/wsl/docker-desktop/cli-tools/usr/local/lib/docker/cli-plugins/docker-compose` | 要らぬ |
| 接続 | `docker context ls` の `default *` = `unix:///var/run/docker.sock`(使用中)。`desktop-linux` は Windows の名前付きパイプ(WSL からは元より使えぬ) | 要らぬ |
| `docker version` | Client 29.4.3 / Server: Docker Desktop 4.74.0・Engine 29.4.3(linux/amd64)。今、通る | 要らぬ |
| **認証の入れ物** | `~/.docker/config.json` の鍵は `credsStore` の 1 つだけ。値は `desktop.exe`(helper の名で、秘匿値ではない)。`credHelpers` は空。`/usr/bin/docker-credential-desktop.exe` → `/Docker/host/bin/docker-credential-desktop.exe`(`/Docker/host` は `C:\Program Files\Docker\Docker\resources` の 9p マウント。実体は PE の `.exe`・約 15.6 MB。陣の確かめ: symlink であることを `ls -l` で確認) | **要る** |

- 認証の中身(`auths` やトークン)は陣は読まず、本書にも書かぬ。`auths` の鍵が無い=`docker login` のトークンは Windows の資格情報マネージャ側(helper が保管)にあり、WSL の `config.json` には無い。
- エンジンは WSL 2 方式と読める(`/mnt/wsl/docker-desktop` が在り、unix socket で繋がる)。これは**推論**(Docker Desktop の設定画面は見ておらぬ)。Docker VMM 方式の時だけ、公式の文書が interop を要件とする(「`docker` と `docker compose` が、WSL interop を通して Windows の `docker.exe` を走らせる」)。ここは VMM でない出力。

#### 切った後に起きること(`credsStore: desktop.exe` の置き場をそのまま使う時)

| 操作 | 起きること | 確かさ |
| --- | --- | --- |
| `docker ps`・`images`・`run`・`exec`・`logs`・手元の image での `compose up` | 動く見込み | 経路が interop を使わぬ事は実測。サーバーに繋がる事は殿の実測。各操作は推論 |
| `docker login`・`logout` | helper が起動できず失敗する見込み | 推論(Microsoft: 「Windows のプロセスの起動を止める」・Docker: 「helper は client の `$PATH` に要る」から) |
| `docker pull` | **`error getting credentials` で落ちた** | 殿の実測(2026-12-02) |
| 取得の要る `build`・`compose pull` | pull と同じく失敗する見込み | 推論 |

- `~/.docker/config.json` の `credsStore` は、外しても Docker Desktop が起動のたびに書き戻す(殿の実測)。手当ては 0-5 の (1)(下の表の案 (b))。

#### peak-sim の試験への響き

- docker を使うのは `~/projects/peak-sim`(`docker/compose.yaml`・`docker/Dockerfile` の `FROM php:${PHP_VERSION}-cli`)・`peak-sim-trials/*`・`time-slot-reservation-api`(`FROM golang:…`・`FROM alpine:…`)・`rstools`・`php83-practice`(`FROM php:8.3.9-apache`)。**どれも公の image を取る**。陣の起動(`shutsujin_departure.sh`・`inbox_watcher.sh`・hook)は docker を使わぬ(リポジトリに compose・Dockerfile は無い)。
- 手元の image(`php:8.3-fpm`・`alpine:latest`・`laravel-io-php:8.5` など)で動く操作は続く見込み。**FROM が手元に無い取得**が要る時に止まる見込み。image を新しく引く必要が出るまでは、気づかぬまま切れるので、**切る前に 0-5 の (1) を済ませておく**。

#### 代わりの手(選ぶのは殿。推奨は (b)。殿はこれで通した)

| 案 | 内容 | 利点 | 難点 |
| --- | --- | --- | --- |
| (a)(**効かぬ**) | `~/.docker/config.json` から `credsStore` の行を外す | ― | Docker Desktop が起動のたびに `credsStore: desktop.exe` を書き戻し、切った後の `docker pull` が `error getting credentials` で落ちた(殿の実測) |
| (b)(**推奨**) | `{}` だけの `config.json` を持つ `~/.docker-wsl` を作り、`cli-plugins` は symlink で引き継ぎ、`~/.bashrc` の `export DOCKER_CONFIG="$HOME/.docker-wsl"` で指す(0-5 の (1) の手) | 殿の `~/.docker/config.json` に触れぬ。呼びごとに付ける要は `~/.bashrc` の `export` で解いた。pull・compose・buildx が通る(殿の実測) | `~/.bashrc` を読まぬ shell や、起動済みの process には効かぬ。今後この置き場で `docker login` すると、トークンが `~/.docker-wsl/config.json` に平文同然で残る(Docker の `login` の頁: 「credential store を設けねば、`config.json` に base64 で保存する」)。`DOCKER_CONFIG` の仕様の公式の頁は読んでおらぬ |
| (c) | Linux 用の helper(`docker-credential-pass`=pass+gpg。`secretservice` は D-Bus が要り、この機は systemd が無いので動かぬ見込み) | 私的な image も扱える | pass+gpg の用意が要る。sudo・導入は殿の手 |
| (d) | Docker Engine を WSL に直に入れる(Docker Desktop の連携を使わぬ) | Windows 依存が消える | systemd が無い(`[boot] systemd=true` は別の変更)・sudo・Desktop との競合・手元の image と volume の移し替え。最も重い。peak-sim の手元の資産を失う恐れ |

出典: <https://docs.docker.com/desktop/features/wsl/>・<https://docs.docker.com/reference/cli/docker/login/>(足軽 2 が 2026-12-02 に読んだ。本書は引用を短い抜粋に留める)。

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

### 5-4. docker の設定の置き場も戻す(要る時だけ)

**interop を戻した後**、docker を元の置き場(`~/.docker`)で使う時だけ打つ(0-5 の (1) の手を戻す)。残しておいても `~/.docker` は変わらぬが、docker は `~/.docker-wsl` を使い続ける。**interop を切ったまま**これを打つと、`docker pull` はまた落ちる。

`~/.bashrc` の `export DOCKER_CONFIG` の行を消し、`~/.docker-wsl` を除く:

```bash
sed -i '/^export DOCKER_CONFIG="\$HOME\/\.docker-wsl"$/d' ~/.bashrc
unset DOCKER_CONFIG
# symlink を先に消す(末尾に / を付けぬ。リンク先の ~/.docker/cli-plugins は残る)
rm ~/.docker-wsl/cli-plugins
# 中の config.json(docker login していればトークンも)ごと消える
rm -r ~/.docker-wsl
```

- **合格の印**: 新しい端末で `echo "${DOCKER_CONFIG:+set}"` が空行。すでに起きている process には、起こし直すまで前の値が残る。

## 出典

- WSL の `wsl.conf` の `[interop]`(`enabled`・`appendWindowsPath`)・distro ごとの設定・効く時: <https://learn.microsoft.com/windows/wsl/wsl-config>
- `wsl --shutdown`・`wsl --terminate`・`wsl --user`: <https://learn.microsoft.com/windows/wsl/basic-commands>
- 殿の実測(2026-12-02・切った後。陣は打っておらぬ): `wsl.exe` が呼べぬこと・`$PATH` の `/mnt/` が 0・`/mnt/d` が見えること・docker のサーバーへの接続・`credsStore` の書き戻しと `docker pull` の失敗・`DOCKER_CONFIG` の手で通ったこと(0-5 の (1)・3 節・4 節)
- 鍵の境界の設定手順(0-2 の穴): `docs/factory/setup-key-boundary.md`
- 設計: `docs/factory-design.md`(WSL の Windows 連携を切る決め・cmd_332、2026-12-02)
- 陣の中の実測: `shutsujin_departure.sh`(出陣の option・STEP 8 の `wt.exe`・`:1189-1197`)・`first_setup.sh:909-947`・`scripts/ntfy.sh:63-73`・`/etc/wsl.conf`・`/proc/sys/fs/binfmt_misc/`・`$PATH`・`/usr/bin/docker-credential-desktop.exe`
- repo の中の Windows の呼びの洗い出し(足軽 1・軍師 PASS): `queue/reports/cmd337a_exe_calls.md`(`shutsujin_departure.sh:1189-1197`・`first_setup.sh:909-947`・`config/settings.yaml:109,112`・`claude` 本体の字の読み)。
- 家の側と docker の洗い出し(足軽 2・軍師 PASS): `queue/reports/cmd337b_host_side.md`。docker の公式の頁: <https://docs.docker.com/desktop/features/wsl/>・<https://docs.docker.com/reference/cli/docker/login/>
