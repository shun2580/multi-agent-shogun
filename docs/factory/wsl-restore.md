# WSL を控えから戻す

**夜中に電源が落ちた朝は、Ubuntu を開く前に `C:\WSL\compact.log` を見る。**

使うのは、縮めの後で WSL が起きない時と、画面の窓が「C:\WSL\wsl-restore.md を読め」と言った時です。

**先に守ること:** 戻し終わるまで shogun や Ubuntu を開かない。PC を落とさない・眠らせない。

## 戻し方

1. Windows キー + R を押し、`powershell -NoProfile` と打ってから Ctrl + Shift + Enter(「はい」)。
2. 次の 1 行を貼ります。

```
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\WslCompact\restore-wsl.ps1"
```

3. 控えの一覧が出て、`RESTORE` と打つように聞かれます。よければ `RESTORE` と打って Enter。
   - 控えを取った後の作業は戻りません。今のディスクは名を替えて残ります(消しません)。
   - 30 分〜1 時間の見当です(測っていません)。窓は閉じないでください。
4. `PASS: WSL started and the check passed.` が出たら終わりです。陣に知らせてください。

**`STOPPED:` で始まる行が出たら**、そこで止めて画面を見せてください。
`a resize may still be running` と出た時は、何も止めずに待ってから、同じ 1 行をもう 1 度貼ります。
`Type these lines` と出た時は、ディスクの持ち主を付けられていません。画面に出た行を 1 行ずつ打ち、赤い字が出たら止めて画面を見せてください。

## 戻したのに WSL が起きない時(持ち主を見る)

上の 1 の窓で、次の 1 行を貼ります。

```
(Get-Acl "C:\WSL\Ubuntu\ext4.vhdx").Owner
```

出るはず: いつも Ubuntu を使う利用者の名(`PC名\利用者名` の形)。`BUILTIN\Administrators` など別の名なら、次の 2 行を 1 行ずつ貼ります。
(その窓を別の利用者で開いた時は、`$env:USERNAME` の所を自分の利用者名に書き替えます。)

```
icacls "C:\WSL\Ubuntu\ext4.vhdx" /setowner "$env:USERDOMAIN\$env:USERNAME"
icacls "C:\WSL\Ubuntu\ext4.vhdx" /grant "${env:USERDOMAIN}\${env:USERNAME}:F"
```

Docker の方は、路を `C:\Users\user\AppData\Local\Docker\wsl\disk\docker_data.vhdx` に替えます。

## Docker の方を戻す時

Docker Desktop を終了してから、次の 1 行を貼ります。

```
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\WslCompact\restore-wsl.ps1" -Docker
```

## 記録に `grow-stopped` が出た時

`/` を広げ直して大きくなったのを確かめた後で、`C:\Program Files\WslCompact\root-wsl.txt` を消します(管理者の窓で。本体は自分では読み直しません)。

## 直った後

- 毎日の自動の走りは止まったままです。再開は、陣が案内する `install.ps1` をもう 1 度打ちます。
- 名を替えた古いディスク(`ext4.vhdx.broken-日時`、100GB 前後)は、正しく動くのを見てから手で消します。
