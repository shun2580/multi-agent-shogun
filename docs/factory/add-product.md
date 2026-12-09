# 製品を足す手順(段階 9)

手順書の正本は [`templates/factory-product/ADD-PRODUCT.md`](../../templates/factory-product/ADD-PRODUCT.md) に移した(2026-12-05)。

- 製品へ写す物は `templates/factory-product/repo/`、main のルールセットは `templates/factory-product/ruleset-main.json`、契約の枝のルールセットは `templates/factory-product/ruleset-ctr.json`、雛形の dir の地図は [`templates/factory-product/README.md`](../../templates/factory-product/README.md)
- 製品の code を入れる初めの PR には、実際に走る煙試験を 1 本入れる(雛形の `ci` が、実行された試験が 0 件なら赤にし、PR では base より減っても赤にする)。手順は正本の 1-4 の「試験の件数の検査と、初めの PR の煙試験」
- 流れ・置き換えの印・画面の操作・殿の sudo の 1 行・確かめ・元に戻す手・App に Workflows の権限を付ける前の確かめは、正本の側に書く。この file には足さぬ
