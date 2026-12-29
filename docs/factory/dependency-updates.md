# Dependency updates: from a Dependabot pull request to a contract

A Dependabot pull request is a notice, not a change to merge. Every dependency update is filed again as a contract, goes through the same checks as any other change, and the original pull request is closed when the contract is filed. Where a product files only some of them, section 5 says so.

Why: a contract carries acceptance criteria (install, lint, build, audit) and the owner's `approved` label, and a fix can be added to it. A Dependabot branch cannot be pushed to by the factory's App, so a failing update cannot be repaired there, and merging it would bypass the contract flow.

## 1. Settings of `dependabot.yml`

The template is `templates/factory-product/repo/.github/dependabot.yml`.

| Setting | Value | Reason |
| --- | --- | --- |
| `schedule.interval` | `monthly` | A smaller number of pull requests for the owner to look at |
| `groups.<name>.update-types` | `["minor", "patch"]` | Minor and patch updates of one ecosystem arrive as one pull request. A major update is not in the group and arrives as one pull request per package |
| npm `ignore` | `@types/node`, `version-update:semver-major` | The type package follows the Node version of the product. It is raised together with the Node version, in one contract |
| `cooldown` | unchanged | Applies to version updates only |

Security updates are not governed by `groups` or `schedule`. They arrive as one pull request per package when an advisory is published.

**Decided by the owner on 2026-12-25, not built yet.** Version updates of language packages (Composer, npm, Go modules) stop, product by product, once the owner has confirmed that security updates are on for that product. Version updates of GitHub Actions and Docker continue. time-slot-reservation-api stopped those of its Go modules in the contract that added its main-flow test (merged on 2026-12-25). On 2026-12-25 the owner confirmed that security updates are on for all four products. peak-sim does not stop them for now: the inquiry into why no security update pull request arrived for the three December vulnerability fixes (#53, #73, #92) found that stopping version updates would leave some fixes without any pull request. Stopping them there needs the owner's word again. Until a product's `dependabot.yml` is changed, the table above describes what happens.

## 2. Procedure

| Step | Who | What |
| --- | --- | --- |
| Find | the coordinator, daily | For each product, list the open pull requests whose author is `dependabot[bot]` (a GET only). Do not call `request-review` on them |
| Sort | the analyst, read only | From the diff of the manifest and lock files (`package.json`, `go.mod`, `composer.json` and their locks; not from the table in the pull request body), list what each update raises. Group packages that must move together (for example `react`, `react-dom` and their type packages). Say for each whether it shares a contract (2.4) and whether it is large (4.1). Read the product's main-flow value and write it with what it means for the check (4.4). Read why CI or the preview fails. Write the result as a report for the coordinator |
| Try | the coordinator arranges it, the analyst confirms | Before filing, build each planned contract in its bundled form on a throwaway copy of `main` and run the checks of the product (2.5) |
| File | the orchestrator | File the contracts with `file-contract` (section 3), as many as 2.4 says and no more, and only what passed the trial. At the same time close the Dependabot pull request with `scripts/factory/pr-write <id> close <PR number> <note file>`, with one sentence of reason and the contract numbers; the note is added to the end of the pull request body, not written as a comment |
| Approve | the owner | `approved` on the contract. The request to the owner uses the summary of section 4.2; when the contract holds a large update it is a decision with options |
| Implement | an implementer | In the contract's worktree: each package of the contract at its exact version, for npm `npm install <package>@<exact version>` (this may rewrite the range in `package.json` to `^<version>`, because the lock file fixes the version; do not change the ranges of other packages), rebuild the lock file, run `scripts/ci/test.sh`, push the contract branch, open a pull request with `Closes #N`. The body carries the change notes section from the start (section 3.2). A part that cannot go in as the contract says is not left out to go on with the rest (2.5) |
| Review | the coordinator | Same as for any contract pull request. Up to three send-backs, because there is a writer to send back to |
| Accept | the owner | `package.json` and the lock file are on the CODEOWNERS paths, so the pull request is light, never dark, except in the scope of section 7. Outside that scope the owner approves and merges. The pull request is opened as a draft and the factory marks it ready for review after the AI review passes and the CI attestation is in |

A product may have its own rule for which Dependabot pull requests are filed. The others are closed without a contract, with the reason in the closing note. These rules are in section 5.

### 2.1 Updates that cannot be installed yet

If an update cannot be installed because a package it depends on does not support it yet (for example a linter plugin that does not accept a new TypeScript major), do not put it in a contract. Record in the sorting report: waiting, why, and what must support it before it can go in. File it when that support exists.

When Dependabot opens a new version of an update that is waiting, read the CI result and the peer dependency lines of `npm ci` in that pull request. If they are clean, put it in a contract by 2.4. If they are not, close the pull request with `scripts/factory/pr-write <id> close`, naming the reason from the waiting record in the closing note.

### 2.2 Security updates and normal updates

| | Normal (version updates) | Security updates |
| --- | --- | --- |
| Arrival | Monthly, grouped | One pull request per package, when it appears |
| Filing | At the next stopping point | The same day, without waiting for the preparation of any other update; other updates that are ready by then may go in the same contract (2.4). The third line of the message to the owner says it is urgent, and a push notification is sent |
| Line | Section 4 | Section 4. A large update has no "do not install" answer: the options are "install" or "an exception with an expiry" |

The daily `security` run on main stays red when the audit finds a high or critical advisory. That is a second signal besides the pull request.

### 2.3 If Dependabot opens the group again

After the grouped pull request is closed, Dependabot may open the same set again. Treat it the same way: name the existing contract in the closing note.

### 2.4 Which updates share a contract

The updates of one product that are there at the same time (the open Dependabot pull requests that one sorting report covers) are filed as **one** contract, large ones included. Whether an update is large (4.1) decides how the owner is asked, not how many contracts there are.

An update gets a contract of its own only when one of these three holds. Packages that must move together go in the same contract.

| Case | What it is |
| --- | --- |
| Major update | The leading number of the version goes up; for `0.x`, the second number. A Go module whose path goes from `/v3` to `/v4` is a major update. One exception, for `0.x` only: a `0.x` package that only the tests use stays in the shared contract when it needs no code change and the checks pass with it. A leading number that goes up from 1 or more is a major update also for a package that only the tests use |
| Needs a code change | Something other than the lines that name a version (manifests, lock files, image lines, action lines) has to change |
| Core component of the product | The database driver (the package that opens the connection to the database); the framework the product is built on (for example `next`, `react`, `react-dom`, `laravel/framework`); the version of the runtime, which means the language and its toolchain (Go, Node with `@types/node`, PHP), the base images of the product's own build (`Dockerfile`), and the database server, wherever its version is named. Any level of update counts, a patch included |

Not core components: an image that only the development compose file or the tests start, other than the database server (for example the login server of the development setup); a GitHub Action; a test tool. The other two cases still apply to them.

**What is judged.** The packages an update raises by name (in the Dependabot pull request or in `intent`). A package that moves, appears or disappears in the lock file only because a raised one needs it goes with that one and is not judged by itself, unless what the product ships is built from it: then it is judged like a raised one.

**A package that only the tests use** is one that what the product ships is not built from and that takes no part in building it. The sorting report names the command that showed it: the modules of the shipped program (`go list -deps` of the main packages for Go, `npm ls <package> --omit=dev` for npm, `packages` versus `packages-dev` of `composer.lock`) and a search for where the code imports it. A compiler, a bundler or a CSS processor is not a test tool although it is a development dependency.

**Section 7.** Updates inside the scope of 7.1 form their own contract and never share one with an update outside it: the first go by the standing approval (7.2), the others need the owner's `approved` on their own contract. Packages that must move together and include one out of scope are all out of scope. Whether a package stays outside the finished product is decided by the CI; the sorting report only says what it expects, and a different answer of the CI is handed to the owner as in 7.2.

**Security updates.** A security update is not held back for the preparation of another update. It is filed the same day with whatever is ready then, urgent or not. An update is ready when it has been sorted, has passed the trial in the form it is filed in (2.5) and, inside the scope of section 7, is past the wait of 7.3. What is not ready goes in a later contract. A security update that falls into one of the three cases gets its own contract, the same day.

### 2.5 Trial before filing, and no change after `approved`

- Before filing, each contract is built in its bundled form on a throwaway copy of `main`, and the checks of the product are run (`scripts/ci/test.sh`, and the dependency audit where the advisory database can be reached). A check that cannot be run there is named in the sorting report; it runs on the pull request.
- A part that fails the trial is taken out before filing: it gets a contract of its own if a code change makes it pass, or a waiting record (2.1) if it cannot go in yet. The trial is run again on the rest. Only what passed is filed.
- After `approved`, what the contract installs is not changed. If one part stops (it cannot go in as the contract says: a `stop_when` line holds, or a check or a review could only pass with a change of the contract), the work stops and goes to the orchestrator, who is asked how the contract is filed again; the new contract needs its own `approved`. The part is not left out to go on with the rest. A send-back that can be fixed within the contract as written is not such a stop.
- This does not change the limit on reviews per contract, or the rule that the owner's record is obtained before a stopped contract is continued (`instructions/karo.md`, Local additions 24 and 34).
- This is about what the contract installs. Removing `standing_approval` from a contract the judge finds out of scope (7.2) changes how it is approved, not what it installs.

## 3. Contract for a dependency update

The example below is an npm product. It is the shape for every dependency update outside the scope of section 7; the differences inside that scope are in 3.1.

```yaml
intent: Raise <package> from <old> to <new>, <package> from <old> to <new> (from Dependabot pull requests #<n>, #<m>; reason: <why, or the advisory ids>)   # every raised package, one contract (2.4)
criteria:
  - id: C1
    rule: The version of each package in intent, in package.json and package-lock.json, is the <new> written there
    verify: command
    run: npm ls <package> <package> --package-lock-only --depth=0   # CI reruns it on the head and compares the output with the pull request body
    no_test_reason: the command of this criterion reads the installed versions itself, and a version has no behaviour that a test could cover
  - id: C2
    rule: The product's checks (install, lint, build) pass
    verify: command   # bash scripts/ci/test.sh exits 0
    rerun: false
    rerun_reason: scripts/ci/test.sh installs packages and needs a setup that the verify job does not have; the required ci check runs it on the same head
    no_test_reason: a version update adds no behaviour of its own, so there is no new test to break; the existing tests run in this criterion
  - id: C3
    rule: The dependency audit reports nothing at high or above
    verify: command   # npm audit --package-lock-only --audit-level=high
    rerun: false
    rerun_reason: the audit answer changes from day to day with the advisory database; the required security check runs the audit on the same head
    no_test_reason: the answer comes from the advisory database, not from the code of the product
  - id: C4            # only when the contract holds a large update and the product has a preview deployment
    rule: The main pages open in the preview and the layout is not broken
    verify: manual
    no_test_reason: the layout is judged by a person in the preview
scope:
  allow:
    - package.json
    - package-lock.json
    # when a code change is known to be needed, name the exact paths here
  deny:
    - .github/**
    - scripts/ci/**
    - eslint.config.*
stop_when:
  - A change outside the scope is needed besides the version update
  - A peer dependency conflict can only be passed with --force, --legacy-peer-deps or overrides
  - One of the packages cannot go in as the contract says (do not leave it out and go on; the contract is filed again)
  - The same criterion fails three times in a row
evidence:
  - Output of scripts/ci/test.sh
  - Output of the npm audit command
  - URL of the preview (products with a preview deployment)
class_hint: light
fixes_pr: []
```

Rules of the form:

- Every criterion carries exactly one of `tests:` (the names of the tests that cover it) and `no_test_reason:` (one line saying why no test is written). A version update usually takes `no_test_reason:`, because breaking a copy on purpose does not fit it: nothing new was written that a test would catch. When the update needs a code change, the changed behaviour gets a criterion with `tests:`, and `evidence:` gets an entry that names its id and holds `fails before the fix` or `fails when broken` (the format is in `docs/factory-design.md`, the contract section).
- `stop_when` must contain the peer conflict line. A peer conflict hidden with `--force`, `--legacy-peer-deps` or `overrides` makes the checks pass while the tree is inconsistent.
- `stop_when` must contain the line for a part that cannot go in (2.5).
- `eslint.config.*` and `scripts/ci/**` are in `deny`, never in `allow`. An implementer must not be able to make lint pass by loosening the lint configuration or the checks.
- The Dependabot pull request is not merged, so it is not the thing to fix: `fixes_pr` stays empty and its number is written in `intent`.
- For a Go or npm contract inside the scope of section 7, `intent` also names each raised package followed by its new version (`<package> <new version>`, as the lock file writes it): the wait is read there (7.2).
- Install an exact version (`<package>@<version>`), not a range, so the lock file matches the contract.
- A `verify: command` criterion always carries either `run:` or both `rerun: false` and `rerun_reason:` (`scripts/ci/rerun-verify.sh --lint-contract` refuses the contract otherwise, and `file-contract` runs that check before filing). C1 is rerun by CI on the head. C2 and C3 are `rerun: false`: the verify job only checks out the head, it does not install packages or set up what `scripts/ci/test.sh` needs, and the answer of the audit changes from day to day with the advisory database. The same commands run on the same head in the required `ci` check (tests) and the `security` check (audit). Once a product has the audit that takes `--base` (section 7, built in the template on 2026-12-25), a green `security` check on a pull request says only that the change adds no advisory: it does not by itself show a criterion such as C3 ("reports nothing"), which then rests on the pasted output. A contract with any `rerun: false` criterion is never judged dark. A dependency contract outside the scope of section 7 is light, so this costs nothing. Inside that scope, the judge accepts such criteria for the category `deps_only` only (section 7).

### 3.1 `class_hint`

| Update | `class_hint` | Approval |
| --- | --- | --- |
| Inside the scope of section 7 | `dark` | Once the standing approval contract of the product carries `approved` (7.2), the contract names it and carries no `approved` label of its own. Until then it carries its own `approved` |
| Everything else | `light` | The owner's `approved` label on the contract |

While section 7 is switched off, an in-scope contract may already say `dark`. The hint changes nothing by itself: the owner approves and merges the pull request as in section 2.

### 3.2 Change notes in the pull request body

Every pull request of a dependency update, inside or outside the scope of section 7, has this section from the start. The writer fills it; it is not added after a review asks for it.

```markdown
## Changes in the updated packages

| package | from | to | release notes | what changes for the calls the product makes |
| --- | --- | --- | --- | --- |
| <name> | <old> | <new> | <URL> | <the changes that touch what the product uses; "none" if there are none> |

Calls the product makes: <command that searched for them, and its output>
```

- One row for each package whose version changes in the lock file, including the packages that moved only because another one needed them. The versions are written as they are in the lock file.
- The URL is the release notes of that version. When the upstream repository is on GitHub, read them with a GET of the GitHub API; do not open other outside pages for it.
- If the notes of a package cannot be read, say so in its row. Do not write "none" for notes that were not read. Inside the scope of section 7 such a pull request is not merged unattended.

## 4. Which updates go to the owner

### 4.1 The line

This line decides how the owner is asked: a decision with options, or a request to approve. It does not decide how many contracts are filed (2.4): for example, a minor update of a production package that is not a core component is large here and still shares its contract.

An update is large when any of these holds:

1. The leading number of the version goes up (for `0.x`, the second number).
2. It is a package that is part of what runs in production (`next`, `react`, `react-dom`, the Node version) and the update is minor or larger.
3. Besides the version change, code must also change.
4. As it stands, the checks or the preview fail.

Everything else is small. The line is about the nature of the change, not the number of packages: ten patch updates are lighter than one major update.

The owner's decision is folded into one `approved`, so the number of operations does not grow. A contract is large when any update in it is large. The only difference between a large and a small contract is the message: for a large one it is a decision with options, for a small one it is a request to approve.

### 4.2 Summary for the owner

The contract body begins with the summary of `docs/factory-design.md` (the section on the lead summary of a body): the same four items, with their Japanese labels and in their order (what changes, why, what to watch, the pull requests it fixes), in plain language and without abbreviations. A contract with more than one update is read part by part:

- What changes: one or two lines: how many updates, which of them are large, and that only version lines change (when so).
- What to watch: whether production, a guard, personal data or cost is touched; then one bullet for each package raised by name, with what it is, from and to, what changes for the user, what was checked and what happens if it is not installed; then one bullet that says how many packages only moved with them (they are listed in the detail and in the table of 3.2), and how to undo.

For example (the labels are written in Japanese in a real body):

```
What changes:  3 updates of <product> in one contract; 1 is large (<a>). Only version lines change.
Why:           <why now; which are security updates>
What to watch: <production / guards / personal data / cost: touched or not>
  - <a> <old> -> <new> (<what it is used for>): <what the owner will notice; "nothing" if so>. Checked: <what was run, written by the main-flow value of the product, 4.4>. If not installed: <what happens>.
  - <b> <old> -> <new> (<used for>): <...>. Checked: <...>. If not installed: <...>.
  - <c> <old> -> <new> (<used for>, security): <...>. Checked: <...>. If not installed: not an option; "install" or an exception with an expiry.
  - <n> more packages only moved with them (listed in the detail). Undo: one contract that reverts this one. To leave one out, say so before approval; the contract is then filed again.
Fixes:         none
```

The message to the owner keeps the three lines and the length limit of the report form (`instructions/shogun.md`): line 1 names how many updates came and each large one with from, to and what changes, and only counts the small ones; line 2 says what to do, what was checked, what happens if it is not installed and how to undo; line 3 says whether it is urgent. The part-by-part detail is in the contract body, not in the message.

### 4.3 Guards for small updates

- They go through contracts, with criteria C1 to C3 and the `stop_when` lines above.
- Review and attestation stay required. The `security` checks (dependency audit, lock file check) stay required.
- They are not dark. The dependency files are on the CODEOWNERS paths. Making them dark is a loosening of a guard and needs the owner's decision. The owner has made that decision for one kind of change only (section 7: fixes of advisories in lock files); every other change, and every product outside its scope, stays as above.
- A product whose preview is not a required check needs the preview's success as evidence before the owner approves.

### 4.4 What the request says, by the main-flow value

Each product of the factory has a main-flow value: whether an automatic test, a hand procedure or nothing confirms its main flow. The value is `main_flow_check` in the product's entry of `config/projects.yaml`, and its basis is in `config/main_flow_evidence.yaml` (the rules are in `docs/factory-design.md`, the section on how the main flow is checked). Whoever sorts an update reads the value that holds today with `python3 scripts/factory/main_flow.py <project_id>` and the steps in the evidence file, and the value decides what the `Checked:` part of 4.2 and the message to the owner say.

| Value | When | What `Checked:` says |
| --- | --- | --- |
| `auto` | A test that covers the main flow exists, and breaking a copy on purpose made it fail | The result of CI, and that it includes the main-flow test |
| `manual` | A hand procedure exists | That it cannot be confirmed automatically, then the steps: what to run and what must appear |
| `none` | Neither | That the behaviour is not confirmed, in the words 「動作は未確認」 |

- An `auto` value whose watched files changed since it was recorded counts as `manual` until it is read again: give the steps that walk the main flow by hand. If no such steps are written, treat it as `none`.
- A product with no value, or one that cannot be read (the script answers `missing` or `unreadable`: the field or the entry is not there, the two disagree, either is malformed, or a read failed), is treated as `none`, and the orchestrator is told.
- Write only what was run. Before the pull request exists, that is the trial of 2.5; do not write that CI succeeded until it has run on the head.
- Whichever value, the owner approves and merges, except what section 7 lets through for an `auto` product while it is switched on.

Examples of what the owner reads (in plain Japanese, as in a real body):

```
(auto)    確かめ: 自動で確かめました。予約を作って公開して取る流れのテストを含め、CI は成功しました。
(manual)  確かめ: 自動では確かめられません。手順: 1. docker compose up -d --build --wait を打つ。2. README の「通しの確かめ」を上から順に行う。3. 取消の通知メールが届けば合格です。
(none)    確かめ: 動作は未確認です。ビルドは成功しました。プレビューの画面を見てからマージしてください。
```

## 5. Differences between products

| | Product with a production deployment | Product without one |
| --- | --- | --- |
| A contract that holds a large update | The owner decides | Decided by the owner's agent on the screen, when the owner has delegated that. The operations (`approved`, approve, merge) are the owner's |
| Preview | Required as evidence (C4) | None |
| Frequency | Monthly | Monthly |

A product that has no `dependabot.yml` gets one from the template, by a contract (the `.github/` path is on CODEOWNERS).

**Finished products** (peak-sim, time-slot-reservation-api and factory-lens; decided by the owner on 2026-12-29).

- A contract is filed for such a product only when the owner is told that an exception expires within 14 days, or when the daily check turns red. One contract per product. An open Dependabot pull request alone is no reason to file one, and this comes before the steps of section 2 and before the rule for Docker images below.
- Unattended merge of fixes of advisories (section 7) and the daily checks stay as they are.

**Docker images of time-slot-reservation-api** (decided by the owner on 2026-12-25, for this product only).

- An update of a Docker image that only the development setup (`docker-compose.yml`) starts is filed as a contract only when the image scan of `security` is red: on main or in the daily run it finds something it stops on. One contract then raises the image to the latest version or digest that has the fix.
- Every other Dependabot pull request for such an image is closed without a contract, with the reason in the closing note (`scripts/factory/pr-write <id> close <PR number> <note file>`).
- An update of the Go and Alpine images of the `Dockerfile`, which build the image of the product, is filed as a contract as before.
- When such a contract is filed, look at the publication date of the image by hand. The 7-day cooldown of Dependabot does not apply to images of quay.io (its run log says `No verified registry publication date source for quay.io; skipping cooldown`).
- Weak points: the scan is red only for a Critical vulnerability with a published fix, so High findings remain. A rebuild of the same version as a closed pull request is expected not to be announced again (not confirmed).

## 6. What is not changed

- The reviewer still accepts pull requests whose author is `dependabot[bot]`, and `contract-of-pr.sh` still lets a pull request that is not a contract pass with "nothing to attest". If the owner approves and merges a Dependabot pull request by hand, it goes in without a contract. This is an owner's operation and is accepted. Closing it would need a change to a CI file, which is a contract and an owner's operation.

## 7. Unattended merge of fixes of advisories

Decided by the owner on 2026-12-25. **Switched on** on 2026-12-27, after the steps of 7.6. Whenever it is switched off (7.5), the owner approves and merges every dependency pull request as in sections 2 to 5; the one difference is the approval of a contract that names a standing approval (3.1).

What is merged without the owner: a fix of an advisory that changes only lock files and their version text, where none of the raised packages is part of what the product ships, all of CI passes and the versions have been public for 3 days. Everything else goes to the owner. When in doubt, when something cannot be read and when a tool fails, it goes to the owner.

The rules of this section name no product and no package. What a product ships is declared by the product, and which packages stay outside it is found by a machine.

### 7.1 What is in scope

**Products.** All of these hold. One that does not puts the product out of scope as a whole.

| Condition | Read from |
| --- | --- |
| The main-flow value is `auto` today (4.4) | `scripts/factory/main_flow.py`; `manual`, `none`, `missing` and `unreadable` are out of scope |
| The product does not deploy to production | `product_traits` of `scripts/factory/dark-rules.yaml`; a product without a row there is out of scope. A product with a row that is not listed in `products` of the same file is read for dependency updates only: nothing else of it is merged unattended, and a pull request of tests or documents is judged as before |
| The standing approval contract of the product carries `approved` (7.2) | GitHub |
| The switch `dependencies.enabled` of `dark-rules.yaml` is on, and there is no stop file | 7.5 |

**Changes.** All of these hold.

- Only lock files and the version text of their version files are changed (`composer.json` and `composer.lock`, `package.json` and `package-lock.json`, `go.mod` and `go.sum`); each file is modified, not added, removed or renamed. The lock files that a standing approval can list are `composer.lock`, `go.mod`, `go.sum` and `package-lock.json`, so a change of `composer.json` or `package.json` needs the owner's own approval.
- No package is added or removed, none changes its section, and a package whose version stays is the same entry. Every raised package goes up by a patch or minor step (for `0.x` a patch only) between versions written `N.N.N`, and keeps where it comes from, its type, its autoload, bin and install-script marks. A file that cannot be parsed or that writes a key twice is out of scope.
- **It is a fix of an advisory.** At least one advisory of the base commit is gone, none is added, and every raised package is one that had a gone advisory or one that such a package requires in the lock file of the head (Go: only the former, as `go.mod` and `go.sum` do not say who requires whom). An advisory counts as gone only when every copy of the package has lost it (npm), and it is counted per lock file: one that stays in another lock file does not stop the fix. Advisories that are only in GitHub's list are not counted: what the audit of the product cannot see is not a fix here. For Go the audit runs `govulncheck` twice, the usual scan and a scan of the modules (the usual one can miss a module that only a test file of the same package imports), and joins the pairs; only the usual scan decides whether a pair fails the check, and a scan that cannot be run or read fails the audit. Both sides are audited this way. The module scan starts from a throwaway package, made in a copy of the repository, that imports with a blank name every outside package which the packages and tests of the product import directly (the usual scan runs on a copy without it). Every outside module of `go list -test -deps` has to be in the list of modules of that scan, or the audit fails; a product that imports no outside package passes this step with no pair.
- **Every raised package is outside the finished product** (class A, below). One package of another class puts the whole pull request out of scope.

A version update that fixes no advisory is never merged unattended.

**Class A.** The CI job `dependency-class` decides it (`scripts/ci/dependency-class.sh` and, per language, `scripts/ci/dependency-class/`). What a product ships is declared in `.github/dependency-class.json` of the base branch (an owner path); without a declaration, or with one that cannot be read, the answer is `owner`. A package is class A when taking all candidates away at once leaves the finished product the same and the build of the product does not read them. The base side is used: the new versions are never installed and never run, only the text of their lock and version files is read. In the npm entry of the declaration, `build`, `ship` and `build_id_file` are paths relative to the directory of the lock file, and `ship` is removed before every build.

| Language | Class A when | Goes to the owner, for example |
| --- | --- | --- |
| Composer | the package is in a lock that ships nothing, or is a development package of a lock that ships without them; with the files of the candidates emptied, the product builds again with no network and its files are the same; no file of a candidate was read while building | a shipped package, a plugin, a lock that ships all its packages |
| Go | `go list -deps` of the declared builds names it on neither side; no tool use; the executables built with the pull request's `go.mod` and without the module's source are bit for bit the same as those of the base | a module in an executable, a `tool` or `go:generate` tool, a module imported for its side effect by a file that is not a test, a module whose path is written in a file other than `.go`, `go.mod`, `go.sum` and `.md` |
| npm | the unchanged build reads no file of the package; with the changed packages moved out of `node_modules`, the product builds again and the output is the same | a package with an install script, a server that runs after delivery, an output that differs between two builds, a CSS-only package, a build that goes on although a package is missing |

Each run also shows that its own measurement works (a file the build must read is seen as read; a difference is seen as a difference). A control that does not hold, or a check that removes no file, makes the answer `owner`.

The answer of the job is one line of its log. The job is green also when the answer is `owner`, so that the owner can still approve and merge. The reasons are written as codes in that line; when a control of the measurement did not hold, the codes of the packages are kept and `controls_failed` is added, so that they can be looked at later (7.7).

For npm there is no code `shipped`: a package that is part of the finished product shows as `read_while_building` or `output_differs`.

### 7.2 Approval

A standing approval contract for the product states what may be merged without its own approval. The owner puts `approved` on it once. Its text is in [templates/factory-product/standing-approval.md](../../templates/factory-product/standing-approval.md): only the product id and the paths of the lock files differ. A dependency contract in scope names it and needs no `approved` of its own. The judge checks that the named contract is open, that the `approved` label was put by the registered approver and has not been removed, and that the criteria of the dependency contract are the same text as the standing one. Removing the label stops the unattended dependency merges of that product from the next judgement on; one that is already under way may still merge (the table of 7.5).

The dependency contract names the standing contract with `standing_approval: <issue number>` in its yaml, and the standing contract says `standing_for: deps_only`. A contract without the key `standing_approval` is read as before, and a contract with `standing_for` is never the contract of a pull request. Besides the judge, the following read the standing approval, and they read it the same way: the standing contract is an open issue of the same repository with the labels `contract` and `approved` and not `escalated`; `approved` was put by the owner (the registered approver), not through an App, and not removed since; the body was not edited since (the same second does not pass); its yaml is that of the same product; the criteria of the dependency contract are the same text; the dependency contract has no `after_merge`. The cases they share are in `tests/factory/standing_contract_cases.yaml`.

| Where | What it reads in addition |
| --- | --- |
| CI check `contract` (`contract-of-pr.sh` of the product template) | Every file of the pull request is modified and is one of the lock files the standing contract allows. It also says whether a standing approval is named |
| CI check `ci` | A standing approval with a verdict other than `auto` from `dependency-class` turns `ci` red |
| `pr-write ready` | The base of the pull request is the default branch; the approval of the standing contract is before the start of the `contract` check; the dependency contract was last edited before that start; the latest passing review is later than both the approval and that edit |
| `pr-write recheck` | Nothing: it is the way to have the CI and the review read again |
| `assign-contract` | The `scope.allow` of the dependency contract is inside that of the standing contract |

For Go and npm the dependency contract's `intent` names each raised package followed by its new version (`<package> <new version>`, the version as the lock file writes it, one for each package): the wait (7.3, D1) is counted from the contract and reads it there. A contract without it is out of scope.

A dependency contract that carries `standing_approval` is outside the check for `tests:` and `no_test_reason:`: its criteria have to be the same text as those of the standing contract, so it cannot add a field of its own. The standing approval contract itself is inside that check.

The `evidence` of a contract in scope does not ask for the URL of the CI run of the head. The judge and the CI attestation read that the required checks `ci` and `security` are green on that head. Adding the URL to the pull request body after the run has passed is an edit of the body that the judge stops on (C3). The body is not edited after a push; see item 25 of `instructions/karo.md`.

**Handing a pull request to the owner.** A dependency pull request the judge or the CI finds out of scope is not handed to the owner as it is: the key `standing_approval` is removed from its contract (`pr-write edit-issue-body`), the owner approves that contract, and it goes the normal way (`recheck`, review, attestation, `ready`). Without the key, the contract is inside the check for `tests:` and `no_test_reason:`, so add `no_test_reason:` to each criterion in the same edit. Note the reason code (7.7).

Removing `approved` from the standing contract stops new CI runs, and the factory's tools from their next read of the contract (the table of 7.5). It does not undo a check that has already passed: a pull request whose checks are green stays green on GitHub. To stop completely, also close the open dependency pull requests with `scripts/factory/pr-write <id> close <PR number> <note file>`.

### 7.3 Gates

All of them hold, or the pull request goes the normal way to the owner. The conditions of the judge that apply to every unattended merge (green required checks on the head, review, attestation, stop file, one at a time and so on) stay; the ones below are for a dependency update. A pull request is read as one only when every file it changes is named `composer.json`, `composer.lock`, `go.mod`, `go.sum`, `package.json` or `package-lock.json`; one that mixes such a file with another file does not pass. A path that the rules give to tests or documents (for example a `composer.json` of test data) keeps that reading whatever its name is, and the gates below do not apply to it.

| Gate | Rule |
| --- | --- |
| D1 wait | 3 days from publication. Composer: the later of `published-time` of the lock and the time the CI reads from the registry, for each raised package. Go and npm: the later of the creation and the last edit of the dependency contract, whose `intent` names each raised package with its new version. Changing a version edits the contract, so the wait starts again. A time that cannot be read stops the merge |
| D2 form | The change is of the form of 7.1 (the judge reads it itself, not only from the CI) |
| D3 change notes | The section of 3.2 is in the body and its versions match the lock diff. The reviewer reads it and fails the pull request when a change touches a function or a setting the product uses; "cannot decide" does not pass |
| D4 rate | One dependency merge per product in 24 hours, so that a red main can be traced to one update. The same product and lock file have one update at a time |
| D5 CI line | The newest run of the check `dependency-class` of the CI's app on the head, of the workflow `.github/workflows/ci.yml` for `pull_request`; exactly one line in its log; it compared with the head of the main branch now; the answer is `auto`, every package is class A, and the list of packages is exactly the one the judge makes itself |
| D6 fix | The fix conditions of 7.1 |
| D7 main flow | The main-flow value of today is `auto`. The record `config/main_flow_evidence.yaml` is read only when it passes the same check as the rules file: tracked, the same text as in `HEAD`, and no rewrite hidden by a mark of the index; otherwise it is unreadable |

A raised package comes from the same place as before, and nothing else in the lock or its version file changes than what the new versions bring (the form of 7.1; the judge refuses an unknown key).

### 7.4 A red main branch

While the main branch is red, an unattended dependency merge happens only when the red is one that this update is meant to fix.

| When | The red that is let through | Everything else |
| --- | --- | --- |
| Before the merge (`dark-merge`) | Only the checks `security` and the jobs named `dependencies (`… are red, every pair that fails the audit in the line `advisory-pairs:` of their log is in the `before` of the CI line, and nothing is `refused` | Stops the merge |
| After the merge (watch) | The same reading, and every red pair is in `before` minus `fixed` | Switches the unattended merge off: a fixed advisory that is still red, a newly published one, another red check, or a log that cannot be read |

A product can name lock files in the line `DEVELOPMENT_NOT_FAILING` of its `audit-dependencies.sh` (empty by default): there, an advisory of a development-only package does not fail the audit. It is still listed in `advisory-pairs:`, so a fix of it still counts as a fix.

A product can name directories of test data in the line `UNLOCKED_TEST_DATA` of the same script (empty by default): under them, a `composer.json` or `package.json` with no lock file beside it is not audited. Everything else is audited as before. An entry that is the root, holds `..`, starts with `/` or is empty, that does not exist, or under which nothing is left out fails the audit; the number left out is printed for each directory.

A main branch that is green is not read this way. An unattended merge of tests and documents is not affected by this table: the judge reads the checks of its head only.

### 7.5 After the merge, and how to stop it

- For 24 hours, the `ci` and `security` runs on main from the merge commit on are watched (7.4), and they are looked at once more after the 24 hours have closed (the commits of those 24 hours), however old the merge is by then. A merge is done with only when it was found red and the switch was cut, or was found clean in a look made after the 24 hours.
- **A merge without a record.** The factory's App can merge a pull request without going through the judge, and GitHub does not stop it (7.8). Every day the watch looks for a pull request merged by the App with no record of a passing judge, cuts the switch when it is not in the ledger, and tells the owner once per pull request. The daily call needs `features.dark_watch` on (`docs/factory/schedule-daily.md`).
- The ledger records the category `deps_only` and the raised packages with their versions.
- The first 3 merges of this category in a product are all read by the reader of the samples. After that it joins the normal sampling of one in ten. A finding (`ng`) cuts the switch.
- To undo an update, one contract reverts it.

**Starting points.** (1) A pull request of Dependabot for a security update. (2) A red daily `security` run. A morning tool, `advisory-watch`, reads the `advisory-pairs:` line of the newest `security` run on main and tells the coordinator once a day which pairs stay, development packages included; it runs no audit itself. A read that fails is told too, and is never taken as nothing left. The daily runner calls it, and it does nothing until `features.advisory_watch` is on (off by default). Either way the update is filed as a contract as in section 2.

**Stopping.** The ways of stopping do not take effect at the same point. When it is urgent, use the stop file.

| Way of stopping | What it stops | In time until |
| --- | --- | --- |
| Add one line to the stop file `.work/dark/STOP` in the base repository (create the directory `.work/dark` if it is not there). **The one for an urgent stop** | Every unattended merge, those of tests and documents included | The merge call: the judge reads the file, and `dark-merge` reads it again as its last look before the call |
| Set a switch of `scripts/factory/dark-rules.yaml` to `false` and commit: `enabled` or `dependencies.enabled` | `enabled`: every unattended merge. `dependencies.enabled`: the dependency updates only | The last look of `dark-merge` before the merge call. For a dependency merge it reads both switches once more after the checks of the main branch, a read that takes a while |
| Remove `approved` from the standing contract, edit its body, close it, or label it `escalated` | The dependency merges of that one product | The judge's read of the standing contract. A merge whose judgement has already started may still happen; every later one is stopped |

None of these undoes a check that has already passed: a pull request whose checks are green stays green on GitHub, so to stop completely also close it (7.2). Switching the unattended merge on again after it was cut needs the owner's word.

### 7.6 Before it is switched on

The order, on the day of the switch:

1. The pieces above are on main, and every test of them passes with none skipped. When those pieces change `config/main_flow_evidence.yaml`, update the `main_flow_check` lines of the registry in the same step: while the two differ, the value of that product is unreadable and D7 does not pass.
2. The watch switch `features.dark_watch` is on **before** any guard of a product is loosened (it only tightens). Turning it on: first run `scripts/factory/dark-sample audit <project_id>` once for each factory product of the registry (also one that the rules do not name) and resolve what it lists (a finding cuts the switch for tests and documents too), then add the line to `config/settings.yaml` and restart the daily runner so that it runs the script on main (`docs/factory/schedule-daily.md`). Stop `scripts/factory/schedule-guard`, which watches the runner, first and then the runner, and start them again only after both processes are gone: a start while an old one is still alive does nothing for it, and nothing runs in its place once it has ended. A product whose scheduled run was already read on that day is looked at from the next day on.
3. The past fixes of advisories are judged again with the built tools and agree with the expected result (7.9). Any disagreement: stop and find out why.
4. The product gets the pieces of the template by one contract: the CI job `dependency-class` and the check in `ci`, the scripts, the declaration, the audit with `--base`, and the removal of the CODEOWNERS lines of its lock files (only those: the lines of the version files stay). A product whose CODEOWNERS gives every file an owner is out of scope until that reading is built (7.7). Version updates of language packages are stopped only where section 1 allows it; this step does not stop them by itself. A pull request that is already open when these pieces reach the product can have a red `ci` until it takes in main; the red never lets one through.
5. The standing approval contract of the product is filed or rewritten in the new form (7.2), and the owner is asked for `approved`. Do not ask before step 4 is merged: until then the CI of the product reads that contract as an ordinary approved contract.
6. The switch is turned on by one commit that sets `dependencies.enabled: true` in `scripts/factory/dark-rules.yaml`. It takes effect at the commit, before any push; while the file differs from `HEAD`, every unattended merge is stopped, those of tests and documents too. The line `features.advisory_watch: on` is added to `config/settings.yaml` on the same day (7.5), and the owner is told: the products in scope, what goes without the owner, and how to stop it.

From step 4 until the switch is on, an unattended merge cannot happen (the switch is off, and a pull request that names no standing approval needs its own `approved`). The first dependency merge after the switch is compared by hand with the line of the CI and the record of the judge.

### 7.7 What goes to the owner, and how the scope is widened

Narrower than the owner's words, on purpose:

1. The version files `composer.json` and `package.json` stay owner paths. A fix that needs a wider version constraint goes to the owner.
2. A product whose CODEOWNERS gives every file an owner is not read with a "last matching line wins" rule. Such a product goes to the owner until that reading is built.
3. For Go and npm the wait starts from the dependency contract, not from the date of the Dependabot pull request (it waits a little longer).
4. An npm product whose server code runs after delivery goes to the owner.
5. An advisory that is only in GitHub's list is not taken as a fix.
6. Go: a package raised only because the fixed one requires it goes to the owner, as `go.mod` and `go.sum` do not say who requires whom.
7. Go: a module that a `.go` file other than a `_test.go` file imports with a blank name is taken as a tool and always goes to the owner, also when that file only helps the tests. A version update in which such a module moves with others goes to the owner as a whole.
8. Go: a repository that holds anything named `go.work` (a file, a link or a directory), at any depth, goes to the owner (`not_declared`): the builds are made with `GOWORK=off`, so a module that a product ships through its workspace would be read as left out.
9. A lock file over 1 MB is not returned by the read of GitHub that the judge uses, so its pull request goes to the owner.
10. Composer and npm: when the finished product holds a link whose end, followed to the last step, is not one of the things in the same list of the finished product (left out by the declaration, outside the list or the tree, missing, or an absolute path), every candidate is `cannot_tell` and goes to the owner. A link to a package would keep its text when the package is emptied and would be read as no difference.
11. Go: the audit of weaknesses looks only at the files that are built for linux/amd64 with no build tag. An advisory of a module that only code behind another operating system or a build tag uses (a test behind one, for example) is not listed.

**When a pull request goes to the owner, the reason code of the CI line or of the judge is noted with the request.** When one of them could have gone without the owner, propose a wider rule then, with the reason code and what it would let through. A wider rule needs the owner's answer.

### 7.8 What stays open

- **The factory's App can merge without the judge.** GitHub does not stop it: what remains are the four required checks and the stops of the development environment. The daily watch (7.5) finds such a merge and tells the owner; it does not prevent it.
- A tool that a `go:generate` line calls by another name, or a tool that a script calls with a path put together from variables, is not seen: the module can be read as unused.
- A tool that a file outside the declared builds imports by name (not with a blank name) and calls is not told apart from an unused module: it can be read as outside the finished product.
- **Removing a manifest does not turn the audit red.** The audit counts the tracked manifests, so a change that removes `composer.json`, `package.json` or `go.mod` passes it, and that place is no longer audited, also when its lock file or `go.sum` stays. The guard is the code owner's review of these files: the owner of a product must not be taken off them in `CODEOWNERS`. The audit of the template is left as it is, so that a removal that is right is not stopped.
- cgo builds are not judged: a product that declares one goes to the owner.
- The check of the lock files in the CI of a product and the one of the judge do not refuse exactly the same forms: some small forms are refused by only one of the two. Either refusal keeps the pull request from an unattended merge, and it goes to the owner.
- A package in class A runs in CI (with read permission and no secret) and on the development machine. A taken-over version of it can fake a test result there; "all of CI passes" is not evidence that it was not.
- **The Go audit image is pinned by digest in `dependency-class/go-advisories.sh`, and Dependabot does not look at it.** Raise it by hand: keep it at the Go release the product uses, and check it in the monthly review of the version updates.

### 7.9 History (not part of the rules)

- 2026-12-22, decided by the owner: patch and minor updates of the two lock files of one product, approved once by a standing contract, with a fixed list of excluded packages. Built and left switched off. A recount of four past pull requests of that product, judged again as they were before their merge, gave 3 disagreements in 2 pull requests, all on the side of stopping.
- 2026-12-25, decided by the owner (journal of that day): the scope above replaces it. Only fixes of advisories, every product with an automatic main-flow check that does not deploy to production, packages sorted by machine. The list of excluded packages and the confirmation on new pull requests of that earlier form are not used any more.
- Rule 7 of 7.7 has happened in one past version update: one tool module among its modules sent the whole pull request to the owner.
- The past fixes that the new rules are judged against again: twelve pull requests of two products, of which five are expected to go without the owner and seven are out of scope. The count shows how the rules work; it does not measure what they are worth.
