# 戻しの契約の型

**日本語の説明(§1-1・1-2・1-4・1-5)と英語の型(§1-3 の題と本文)を分けて置く**。起票の題の file と本文の file に写すのは §1-3 の型だけで、日本語の説明を混ぜぬ(型の頭の要約の節だけは日本語。2026-12-09 改め・殿の決め factory115 ①)。契約の yaml の塊の `fixes_pr` と要約の「直す対象」は全ての契約で必須(下の §1-3・§1-6)。

## 1-1. 使う時

- ダークで入った物(ライトで入った物も同じ型でよい)を戻す時。道は「起票 → 殿の `approved` → `ctr-<M>-revert-<名>` の枝 → 案Q の push → `pr-write open` → 審 → **ライト**としてマージ」(設計 §4-2 の推し)
- 戻すかは将軍が決める。ライトのマージは今の縛りのまま(S-88: 殿の一言の後に画面の Claude)
- main の履歴は書き換えぬ(force push せぬ)
- 戻しの PR は main へ開くゆえ `pr-write open` に `--base` は付けぬ(`--base ctr-<N>-<名>` と `pr-write <id> retarget <PR番号> <枝>` は試しの PR の道具)

## 1-2. 穴の埋め方

穴の名は型(§1-3)の英語の字。括弧は §1-4 の手順での呼び名。埋める値も英語で書く(公開の issue になる字)。

| 穴 | 値の出所 |
| --- | --- |
| `<merge_sha>` | 台帳 `mandate/dark_ledger.yaml` の `merge_sha`(台帳に無い物は PR の `merge_commit_sha`)。40 字 |
| `<issue>`・`<pr>`(元の issue・元の pr) | 台帳の `issue`・`pr`(戻される側の番号)。`<pr>` は `fixes_pr` の値と要約の「直す対象」にも入る(正の整数 1 つ) |
| `<project_id>` | 登録簿 `config/projects.yaml` のキー |
| `<reason>`(戻す訳) | 英語の 1 行。内部語を書かぬ。番号の前に close・fix・resolve の類の語を置かぬ |
| `<changed path>`(元の PR の変えた路) | `GET …/pulls/<元の pr>/files` の `filename` の全部。名を変えた file は `previous_filename` も。`allow` は 1 行に 1 つ・glob にせぬ |
| `<changed paths, space separated>` | 同じ路を 1 行に空白で並べる(C2) |
| `<name>`(名) | 英小文字・数字・`-` だけ(枝の形 `ctr-<M>-revert-<名>`) |
| `ctr-N-…` の `N`(`<M>`) | **本文では埋めぬ**(本文の字のまま「この契約の番号」と読む)。起票の後、足軽の task の枝の名と PR の本文に実の番号で書く |
| `ctr_<issue number>` | **埋めぬ**。`file-contract` が起票の後に実の番号へ置き換える(`<issue>` の穴と取り違えぬ) |

## 1-3. 英語の型(題と本文)

製品の契約は英語の流儀(peak-sim の #13・#15 の本文の形に倣う)。承認の主は役の名を出さず `The criteria need the owner's approval` とする。

題(1 行。この下の字を題の file にする):

````text
Contract: revert the change of pull request #<pr> (contract #<issue>)
````

本文(この下の字を本文の file にする。**頭の要約の節は日本語**で、`file-contract` が無い・項が欠ける・空を拒む(形は設計書の「本文の頭の要約」)。要約と詳細の字は内部語を書かぬ。yaml の塊は 1 つだけ。契約の要約は 4 項で、4 つ目の「直す対象」は yaml の `fixes_pr` と同じ番号を書き、違えば `file-contract` が拒む):

````markdown
## 判断のための要約

- **何を変えるか**: <戻す変えの 1 行。例: 元の PR #<pr> が main に入れた変えを、新しい commit で元に戻す>
- **なぜ**: <reason の日本語の 1 行>
- **気にすべき点**: <本番に出るか・守りに触れるか・個人情報に触れるか・費用が増えるか。戻しは `git revert` の新しい commit で、main の履歴は書き換えない>
- **直す対象**: #<pr>

## 詳細

This contract reverts the change that pull request #<pr> (contract #<issue>) brought into main.

The history of main is not rewritten: the change is undone by a new commit made with `git revert`. The criteria need the owner's approval.

```yaml
id: ctr_<issue number>
product: <project_id>
fixes_pr: [<pr>]
intent: |
  Revert what pull request #<pr> (contract #<issue>) brought into main with the merge commit <merge_sha>.
  Reason: <reason>
  How: on the branch ctr-N-revert-<name>, where N is the number of this contract, run `git revert --no-commit <merge_sha>` and commit with the title `chore: revert contract #<issue> (#<pr>)`.
criteria:
  - id: C1
    rule: "At the head commit, `git diff --no-renames --name-only $BASE $HEAD` ($BASE is the merge base with the base branch) prints the same set of paths as `git diff --no-renames --name-only <merge_sha>^ <merge_sha>`"
    verify: command
    run: |
      set -eu
      git diff --no-renames --name-only <merge_sha>^ <merge_sha> > "$TMPDIR/merged"
      git diff --no-renames --name-only "$BASE" "$HEAD" > "$TMPDIR/head"
      test -s "$TMPDIR/merged"
      diff "$TMPDIR/merged" "$TMPDIR/head"
    no_test_reason: the revert adds no code of its own; the command of this criterion compares the changed paths
  - id: C2
    rule: "`git diff --exit-code <merge_sha>^ $HEAD -- <changed paths, space separated>` exits 0: each of these paths is as it was before that merge commit"
    verify: command
    run: |
      git diff --exit-code <merge_sha>^ "$HEAD" -- <changed paths, space separated>
    no_test_reason: the revert adds no code of its own; the command of this criterion compares the contents with those before the merge
  - id: C3
    rule: "The required checks `ci` and `security` succeed on the head commit"
    verify: command
    rerun: false
    rerun_reason: this criterion reads the result of the required checks, which a command run inside one of them cannot read before it ends
    no_test_reason: the required checks run the existing tests on the head commit
scope:
  allow:
    - <changed path>
  deny:
    - .github/**
stop_when:
  - git revert stops with a conflict because a later change overlaps
  - A change to a file outside the allowed scope becomes necessary
  - The same criterion fails 3 times in a row
evidence:
  - Output of git revert and of the commands of C1 and C2
  - Results of the required checks ci and security for the head commit
  - Execution log
class_hint: light
```
````

- 各基準の `no_test_reason:` は型のまま置く(戻しは新しい動きを足さぬゆえ、壊して落とす新しいテストは無い)。戻しの中で新しいテストを足す形にするなら、その基準は `tests:` に替え、`evidence:` に `fails before the fix` の項を足す(字の形は設計書の「受け持つテストと落ちる証し」)
- C1・C2 は `run:` を持ち、CI が head で打ち直す(`$BASE`・`$HEAD` は打ち直しの道具が渡す。CI は全ての歴史を取るゆえ `<merge_sha>^` も読める)。打ち直しが見るのは貼った塊との一致だけで、exit が 0 かは見ぬ。基準が成らぬ戻しでも `exit=1` の塊を貼れば検査は通るゆえ、審と読み手は両方の塊が `exit=0` である事を見る。空白や shell の記号を含む路は、C2 の `run:` で 1 つずつ `'` で囲む。C3 は必須の検査の結果そのものを読む基準で、その検査の走りの中からは打てぬゆえ `rerun: false`
- `fixes_pr: [<pr>]` は元の PR の番号 1 つを入れる(正の整数。`[]` にせぬ)。この型の戻しは commit の題を固定し、`git revert` の既定の字(`Revert "…"` と `This reverts commit …`)を残さぬので、集計の道具が「どの PR を戻したか」を commit の字から拾えぬ。戻しの契約はこの欄で拾う
- `class_hint: light` を替えぬ。戻しは消す行を持ちうるうえ、人の目を通す(判じの条件 C2=`class_hint` が `dark` でない、でダークから外れる)
- C1 の `--no-renames` を落とさぬ。元の PR が file の名を変えていると、無しでは 2 つの出力の片側の名が割れて C1 が成らぬ
- 型を直したら、起票の前に内部語の関門を通ることを見る(起票の時にも `file-contract` が当て、当たれば issue を作らぬ)

## 1-4. 起票の前の確かめと、足軽の手順の字

- **起票の前に**: `<merge_sha>` より後の main に、同じ路の変えが無いかを見る(`git log --oneline <merge_sha>..<今の main の sha> -- <路…>` が空)。空でなければ C2 は成らぬ。C2 を「戻した後に在るべき中身」の字へ書き替えてから起票するか、将軍へ上げる
- 手元の peak-sim に origin の名で git を当てぬ。main の取り込みは登録簿の https の URL を名指し
- 枝の手順(足軽の task に書く):
  1. `git -C <worktree> revert --no-commit <merge_sha>`(squash の commit は親が 1 つゆえ `-m` は要らぬ。例外: 台帳に無く `merge_commit_sha` の親が 2 つの物は `-m 1` を付ける。今あるのは factory-lens PR #2 の `c5c3d8ef` の 1 本だけ)
  2. `git -C <worktree> commit -m "chore: revert contract #<元の issue> (#<元の pr>)"` に、空行と席の `Co-Authored-By` の行を添える。`git revert` の既定の題(`Revert "…"`)は Conventional Commits でないので使わぬ
  3. commit の後、契約の issue の本文を file に取り、worktree の直下で `scripts/ci/rerun-verify.sh --emit --contract <本文の file> --base-ref <今の main の sha>` を打つ。出た C1・C2 の `verify-output` の塊を PR の本文にそのまま貼る(head の commit が変わったら打ち直す)
- dark-merge の squash の commit の字は固定(題 `chore: merge contract #<issue> (#<pr>)`・本文 `Closes #<issue>`)。戻しの題はこの字の `merge` を `revert` に替えた形で揃える
- **戻しの PR の本文の閉じる語は `Closes #<M>`(戻しの契約の番号)ちょうど 1 つ**。元の契約の番号の前に close・fix・resolve の類の語を置かぬ(元の issue は「契約 <番号>」のように書く)。commit の字にも別の issue を閉じる語を入れぬ(約束 §10 の 1)

## 1-5. 急ぎの時

画面の Revert は殿が開く PR になり、審が受けぬ(`begin` の作成者の条件)ので `ai-review` が付かず、殿の迂回が要る。迂回の口が今のルールセットに在るかは未確認(設計 §4-2)。陣はこの型の道を採り、急ぎの道は将軍へ上げて殿の手に委ねる。

## 1-6. 直す対象の欄の限り

`fixes_pr` と要約の「直す対象」の番号は、起票する人が起票の時に判断して書く。道具(`file-contract`)が見るのは形(正の整数の並び・重複なし・要約の番号と yaml の番号が一致)だけで、その番号が本当に直す相手の PR かは見ない。空の並びのまま起票された修正と、誤った PR を指した契約は、承認する人が要約の「直す対象」を読んで気づく以外に見つからない。
