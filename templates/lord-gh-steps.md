# 殿の gh を使わせる紙の見本

殿の `gh` を使う行を書く時は、下の 5 つをこの順で、打つ行の塊(` ```bash `)か、番号の行の `` `…` `` に書く(`instructions/karo.md` の Local additions 32)。
道具は地の文や表の中の字を打つ行と読まない。
欠ければ `scripts/lord_reports.sh append --kind=decision` が断る。5 つの字の正本は、その script の `GH_STEPS`。

下の塊を紙に貼り、`<打つ行>` の行を実際の行に替える。打つ行が 2 つ以上なら、`gh auth logout` の前に並べる。

```bash
export GH_TELEMETRY=false
gh auth login
gh auth status   # 入れ先の利用者を確かめる
<打つ行>
gh auth logout
```

本文(`lord_reports` の 2 行目)は 3 行・400 字に収めるため、矢印でつないで書く:

```text
export GH_TELEMETRY=false → gh auth login → gh auth status(利用者を確認) → <打つ行> → gh auth logout
```
