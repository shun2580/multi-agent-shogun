## 判断のための要約

<!--
承認とマージを判断する人が、この節だけ読んで判断できるように、平易な日本語で書く。略語と古い言い回しは使わない。
4 つの項は、下の名前のまま、この順に、1 回ずつ書く。項は「- **項の名**: 」で始め、空にしない。見出しと項の名を変えると、PR を開く道具が拒む。
項の中身が差分と契約の判定基準に合うかは、レビューが見る。誇張や省略は否になる。
基準・コマンド・出力などの詳細は、この節の下に書く。
-->

- **何を変えるか**: <!-- 1〜2 行。何がどう変わるか -->
- **なぜ**: <!-- 契約の目的とのつながり -->
- **気にすべき点**: <!-- 本番に出るか / 守り(権限・検査・秘密の扱い)に触れるか / 個人情報(本名・経歴・連絡先)に触れるか / 費用が増えるか。当たらない物は「触れない」と書く -->
- **レビューと確認の結果**: <!-- 自分で確かめた結果(試験・検査)。AI レビューの判定は、本文を書き換えると前の判定が無効になるため、本文には書かず、PR のコメントと ai-review の状態に出る。レビュー前なら「レビューはこれから」と書く -->

## Contract

- Issue: #
- What this pull request does for the contract's `intent`:

## Result and evidence for each criterion

<!--
Acceptance is judged from this list. List every criterion of the contract, one row each.
- rule: copy it word for word from the contract
- verify: test / command / manual
- result: pass / fail. A criterion that was not checked is "fail", with the reason in the evidence column
- evidence: something that can be checked afterwards (test names, a link to a CI run, a command and its output), for the head commit
-->

| id | rule | verify | result | evidence |
| --- | --- | --- | --- | --- |
| C1 |  |  |  |  |

## Scope and stop conditions

- Changes outside `scope` (allow / deny): none / yes (what and why)
- A `stop_when` condition was reached: none / yes (what)

## Classification

Tick every line that applies. A ticked line means the pull request needs more than CI and the AI review before it is merged.

- [ ] Touches a path listed in `.github/CODEOWNERS`
- [ ] Has a criterion with `verify: manual`
- [ ] The AI review said "cannot decide"
- [ ] Opened by Dependabot

## Gaps in the criteria or the checklist

<!-- Acceptance is judged without reading the code. If reading the code was needed, record that here as a gap in the criteria or in the review checklist. -->

- none / yes (what)
