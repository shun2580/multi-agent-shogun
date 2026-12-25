<!--
Template of the standing approval contract of a product (docs/factory/dependency-updates.md, section 7.2).
The file as it is, this comment included, is the body of the issue. Change only two things before filing it:
  1. "your-product" (the value of "product:") to the product id of the registry.
  2. The lock files under "scope.allow" to the lock files of this product, one full path each, no pattern.
     Only composer.lock, go.mod, go.sum and package-lock.json can be listed. For Go list go.mod and go.sum.
Keep the criteria word for word in every dependency contract that names this one: they are compared as text.
-->
## 判断のための要約

- **何を変えるか**: この製品で、弱点の直しのうち、製品に入らない部品だけを上げる変更を、1 件ずつの承認なしで自動マージしてよいと決めます。変わるのは依存の固定の file(と版の行)だけです。
- **なぜ**: 弱点の直しを、持ち主の操作を待たずに早く取り込むためです。
- **気にすべき点**: この承認の下の PR は、持ち主の承認なしでマージされます(守りを緩めます)。条件は、弱点が 1 つ以上消えて増えないこと、CI が全て成功すること、公開から 3 日たつことです。本番に出る製品では使いません。個人情報と費用には触れません。`approved` を外すと、この製品の自動マージは止まります。
- **直す対象**: なし

## 詳細

```yaml
id: ctr_<issue number>
product: your-product
standing_for: deps_only
intent: Standing approval of the unattended merge of fixes of advisories that change only lock files and the version text of their version files, and raise only packages that stay out of the finished product
criteria:
  - id: C1
    rule: Only lock files and version text change, no package is added or removed, and every raised package goes up by a patch or minor step and keeps its source
    verify: command
    run: bash scripts/ci/check-lock-only.sh "$BASE" "$HEAD"
    no_test_reason: the script reads the two commits itself, and a version has no behaviour that a test of the product could cover
  - id: C2
    rule: The checks of the product (install, lint, build and tests) pass with no skipped test
    verify: command
    rerun: false
    rerun_reason: scripts/ci/test.sh installs packages and needs a setup that the verify job does not have; the required ci check runs it on the same head
    no_test_reason: a version update adds no behaviour of its own; the existing tests run in this criterion
  - id: C3
    rule: At least one advisory that the base commit has is gone, and no advisory is added
    verify: command
    rerun: false
    rerun_reason: the answer of the audit changes from day to day with the advisory database; the required security check and the dependency-class job audit the same head
    no_test_reason: the answer comes from the advisory database, not from the code of the product
scope:
  allow:
    - composer.lock
  deny:
    - .github/**
    - scripts/ci/**
stop_when:
  - A change outside the scope is needed besides the version update
  - A peer dependency conflict can only be passed with --force, --legacy-peer-deps or overrides
  - One of the packages cannot go in as the contract says (do not leave it out and go on; the contract is filed again)
  - The same criterion fails three times in a row
evidence:
  - Output of scripts/ci/test.sh
  - Output of scripts/ci/audit-dependencies.sh with --base, run on the head commit, with its advisory-pairs line
class_hint: dark
fixes_pr: []
```
