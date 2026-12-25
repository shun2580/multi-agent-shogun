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

**Decided by the owner on 2026-12-25, not built yet.** Version updates of language packages (Composer, npm, Go modules) stop, product by product, once the owner has confirmed that security updates are on for that product. Version updates of GitHub Actions and Docker continue. time-slot-reservation-api stops them in the contract that adds its main-flow test, after that confirmation. On 2026-12-25 the owner confirmed that security updates are on for all four products. peak-sim does not stop them for now: the inquiry into why no security update pull request arrived for the three December vulnerability fixes (#53, #73, #92) found that stopping version updates would leave some fixes without any pull request. Stopping them there needs the owner's word again. Until a product's `dependabot.yml` is changed, the table above describes what happens.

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
| Accept | the owner | `package.json` and the lock file are on the CODEOWNERS paths, so the pull request is light, never dark, except in the scope of section 7 once that is switched on. The owner approves and merges. The pull request is opened as a draft and the factory marks it ready for review after the AI review passes and the CI attestation is in |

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

**Section 7.** Updates inside the scope of 7.1 form their own contract and never share one with an update outside it: the first go by the standing approval (7.2), the others need the owner's `approved` on their own contract. Packages that must move together and include one out of scope are all out of scope.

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
- Install an exact version (`<package>@<version>`), not a range, so the lock file matches the contract.
- A `verify: command` criterion always carries either `run:` or both `rerun: false` and `rerun_reason:` (`scripts/ci/rerun-verify.sh --lint-contract` refuses the contract otherwise, and `file-contract` runs that check before filing). C1 is rerun by CI on the head. C2 and C3 are `rerun: false`: the verify job only checks out the head, it does not install packages or set up what `scripts/ci/test.sh` needs, and the answer of the audit changes from day to day with the advisory database. The same commands run on the same head in the required `ci` check (tests) and the `security` check (audit). Once a product has the audit that takes `--base` (section 7, built in the template on 2026-12-25), a green `security` check on a pull request says only that the change adds no advisory: it does not by itself show a criterion such as C3 ("reports nothing"), which then rests on the pasted output. A contract with any `rerun: false` criterion is never judged dark. A dependency contract outside the scope of section 7 is light, so this costs nothing. Inside that scope, the judge accepts such criteria for the category `deps_only` only (section 7).

### 3.1 `class_hint`

| Update | `class_hint` | Approval |
| --- | --- | --- |
| Inside the scope of section 7 | `dark` | Once the standing approval contract of the product carries `approved` (7.5), the contract names it and carries no `approved` label of its own. Until then it carries its own `approved` |
| Everything else | `light` | The owner's `approved` label on the contract |

While section 7 is switched off, an in-scope contract may already say `dark`, so that the dry run of 7.5 judges the same conditions. The hint changes nothing by itself: the pull request still touches CODEOWNERS paths, and the owner approves and merges it as in section 2.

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
- They are not dark. The dependency files are on the CODEOWNERS paths. Making them dark is a loosening of a guard and needs the owner's decision. The owner has made that decision for one scope only (section 7); every other product and every manifest file stays as above.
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
- Whichever value, the owner approves and merges, until the changes of section 7 are built and switched on. After that, only what section 7 lets through for an `auto` product is merged without the owner.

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

**Docker images of time-slot-reservation-api** (decided by the owner on 2026-12-25, for this product only).

- An update of a Docker image that only the development setup (`docker-compose.yml`) starts is filed as a contract only when the image scan of `security` is red: on main or in the daily run it finds something it stops on. One contract then raises the image to the latest version or digest that has the fix.
- Every other Dependabot pull request for such an image is closed without a contract, with the reason in the closing note (`scripts/factory/pr-write <id> close <PR number> <note file>`).
- An update of the Go and Alpine images of the `Dockerfile`, which build the image of the product, is filed as a contract as before.
- When such a contract is filed, look at the publication date of the image by hand. The 7-day cooldown of Dependabot does not apply to images of quay.io (its run log says `No verified registry publication date source for quay.io; skipping cooldown`).
- Weak points: the scan is red only for a Critical vulnerability with a published fix, so High findings remain. A rebuild of the same version as a closed pull request is expected not to be announced again (not confirmed).

## 6. What is not changed

- The reviewer still accepts pull requests whose author is `dependabot[bot]`, and `contract-of-pr.sh` still lets a pull request that is not a contract pass with "nothing to attest". If the owner approves and merges a Dependabot pull request by hand, it goes in without a contract. This is an owner's operation and is accepted. Closing it would need a change to a CI file, which is a contract and an owner's operation.

## 7. Unattended merge of lock-only updates (peak-sim)

Decided by the owner on 2026-12-22: the two lock files of peak-sim, patch and minor updates, approved once by a standing contract. **Switched off.** Until it is switched on, the owner approves and merges these pull requests as in sections 2 to 5, including the ones that change these two files; the one difference is the approval of the contract (3.1).

**Changed by the owner on 2026-12-25, decided and not built yet.** The rest of this section describes what is built today, and it stays in force until each change is built.

- Only fixes of advisories are merged unattended, and only for a product whose main-flow check is automatic.
- **Withdrawn by the owner's later answer on 2026-12-25:** "peak-sim alone comes first" and the allow list of packages confirmed by hand. A general form is being redesigned as a proposal: every product whose main-flow value is automatic, with packages sorted by machine (not shipped, or shipped and really exercised by the tests: unattended when all of CI passes; shipped but not exercised, or undecidable: to the owner). No unattended merge is built from it, and the remaining steps of this section (the contract that removes the two CODEOWNERS lines, the switch, the edit of the standing approval contract) wait for the owner's answer to that proposal.
- The audit of a pull request fails only on advisories that the base does not have. **Built in the template on 2026-12-25** (`audit-dependencies.sh --base`); a product gets it with its next contract, and no contract is filed for this change alone. Until then the audit of a product is as before. main and the daily run stay red on any advisory, and features can pile up on a vulnerability that is not fixed. While main is red, an unattended merge of tests and documents only can still happen: the judge reads the checks of the head only (`scripts/factory/dark-judge`, `check_S1`), and a green main is required only for a dependency update (`scripts/factory/dark-merge`, `require_green_head`).
- Version updates of language packages stop (section 1).
- The switch stays off until the owner says so.

### 7.1 What is in scope

| In scope | Out of scope |
| --- | --- |
| peak-sim only | Every other product (portforio-v2 deploys to production; factory-lens has no outside packages; time-slot-reservation-api has a `*` line in CODEOWNERS) |
| `composer.lock` and `fixtures/laravel-app/composer.lock`, and no other file in the same pull request | `composer.json` and every other manifest, `package-lock.json`, images, `github-actions`, language versions, code, tests, documents, exception files of the security checks |
| Patch and minor | Major, and for `0.x` the second number |
| Packages that are none of the following | `laravel/framework`, `vlucas/phpdotenv`, and any package for authentication, encryption, a database driver or loading secrets |
| A contract filed by section 3 | A Dependabot pull request itself (still a notice), and a contract with `after_merge` |

Decided on 2026-12-25, not built yet: the scope narrows to fixes of advisories (a version update is out of scope), and the row "Packages that are none of the following" stays as built. Replacing it with an allow list was withdrawn the same day; how packages are sorted is being redesigned (top of this section).

### 7.2 Approval

A standing approval contract for the product states the scope of 7.1 and the fixed text of the criteria. The owner puts `approved` on it once. A dependency contract in scope names it and needs no `approved` of its own. The judge checks that the named contract is open, that the `approved` label was put by the registered approver and has not been removed, and that the criteria of the dependency contract are the same text as the standing one. Removing the label stops every unattended dependency merge of that product.

Decided on 2026-12-25, not built yet: the body of the standing approval contract states the scope of 7.1 as decided on 2026-12-22. The edit to a new scope waits for the owner's answer on the redesigned form (top of this section); until then the contract is left as it is, and the lists the tools read are not widened.

The dependency contract names the standing contract with `standing_approval: <issue number>` in its yaml, and the standing contract says `standing_for: deps_only`. A contract without the key `standing_approval` is read as before, and a contract with `standing_for` is never the contract of a pull request. Besides the judge, the following read the standing approval, and they read it the same way: the standing contract is an open issue of the same repository with the labels `contract` and `approved` and not `escalated`; `approved` was put by the owner (the registered approver), not through an App, and not removed since; the body was not edited since (the same second does not pass); its yaml is that of the same product; the criteria of the dependency contract are the same text; the dependency contract has no `after_merge`. The cases they share are in `tests/factory/standing_contract_cases.yaml`.

| Where | What it reads in addition |
| --- | --- |
| CI check `contract` (`contract-of-pr.sh` of the product template) | Every file of the pull request is modified and is one of the lock files the standing contract allows |
| `pr-write ready` | The base of the pull request is the default branch; the approval of the standing contract is before the start of the `contract` check; the dependency contract was last edited before that start; the latest passing review is later than both the approval and that edit |
| `pr-write recheck` | Nothing: it is the way to have the CI and the review read again |
| `assign-contract` | The `scope.allow` of the dependency contract is inside that of the standing contract |

A dependency contract that carries `standing_approval` is outside the check for `tests:` and `no_test_reason:`: its criteria have to be the same text as those of the standing contract, so it cannot add a field of its own. The standing approval contract itself is inside that check.

The `evidence` of a contract in scope does not ask for the URL of the CI run of the head. The judge and the CI attestation read that the required checks `ci` and `security` are green on that head. Adding the URL to the pull request body after the run has passed is an edit of the body that the judge stops on (C3). The body is not edited after a push; see item 25 of `instructions/karo.md`.

A dependency pull request the judge finds out of scope is not handed to the owner as it is: the key is removed from its contract (`pr-write edit-issue-body`), the owner approves that contract, and it goes the normal way (`recheck`, review, attestation, `ready`). Without the key, the contract is inside the check for `tests:` and `no_test_reason:`, so add `no_test_reason:` to each criterion in the same edit.

Removing `approved` from the standing contract stops new CI runs and the factory's tools. It does not undo a check that has already passed: a pull request whose checks are green stays green on GitHub. To stop completely, also close the open dependency pull requests with `scripts/factory/pr-write <id> close <PR number> <note file>`.

### 7.3 Gates

All of them hold, or the pull request goes the normal way to the owner.

| Gate | Rule |
| --- | --- |
| Wait after publication | 7 days for a version update, 3 days for a security update (the contract names the advisory id). Counted from `published-time` of each raised package in the lock file of the head. A package whose time cannot be read stops the merge |
| Lock content | Only the two files changed; every raised package is named in the contract's `intent` or required by one that is; no package is added or removed; each step is patch or minor; the host of `dist.url` and `source.url` is the same as before or on the fixed list; no excluded package is raised; no `scripts` or `repositories` field changed |
| Tests | The required checks pass with no skipped test |
| Security | The dependency and image checks of `security` pass |
| AI review | The change notes section of 3.2 is present and its versions match the lock diff. The reviewer reads it and fails the pull request when a change touches a function or a setting the product uses; "cannot decide" does not pass |
| Rate | One dependency merge per product in 24 hours, so that a red main can be traced to one update |

Decided on 2026-12-25, not built yet: the row "Security" changes for pull requests, which fail only on advisories that the base does not have; the main branch and the daily run fail as they do today.

### 7.4 After the merge

- For 24 hours, the `ci` and `security` runs on main from the merge commit on are watched. A failure, or a run that cannot be read, switches the unattended merge off. Switching it on again needs the owner's word. A merge that has had no verdict yet is still looked at after the 24 hours (its commits of those 24 hours).
- The ledger records the category `deps_only` and the raised packages with their versions.
- The first 3 merges of this category in a product are all read by the reader of the samples. After that it joins the normal sampling of one in ten.
- To undo an update, one contract reverts it.

Decided on 2026-12-25, not built yet: a run on main that is red only because of advisories that were there before the merge does not switch the unattended merge off. Any other failure, and a run that cannot be read, still do.

### 7.5 Before it is switched on

The pieces above are built first. Then the judge is confirmed in two parts, which together stand for a dry run on four new pull requests (the owner's decision of 2026-12-23): a recount of four past pull requests of the scope, and one new pull request. The number of disagreements on the new one must be zero.

**The recount.** peak-sim #54, #70, #74 and #95 were judged again as they were before their merge. Apart from the conditions that cannot pass on a merged pull request, it gave 3 disagreements in 2 pull requests: C3 on #54 and on #95 (the body was edited after the CI run), and C4 on #54 (the `contract` check did not exist yet). All three stop a pull request that was merged without harm; none lets through one that should have been stopped. #70 and #74 had no disagreement.

**The new pull request.** It is filed by the corrected procedure (7.2) with the new form of contract, which names the standing approval contract, and it is judged by the real `dark-judge` while the switch is off. The owner merges it as before.

- Run the judge after the pull request is marked ready for review and before the owner's Approve: a draft is `ng` on P1, and a pull request with a review is `ng` on P3.
- Write down the expected result before the run. Four conditions cannot pass yet and are expected to be `ng`: the CODEOWNERS paths (F1d), the review that GitHub requests from the code owner of those paths (P2), the dependency switch (G1) and the mergeable state of GitHub (S6, which is not `clean` while the code owner's approval is required). The form of approval (C1) is expected to be `ok`, because the standing approval contract carries `approved` by then.
- Every other condition is compared with the real result (the review and main after the merge).
- A stop on any condition outside the expectation written beforehand means: fix the cause and confirm again with the next pull request.

The order is:

1. The contract that teaches the CI script of the product (taken from the template) to read a standing approval is merged (done: peak-sim #98).
2. The standing approval contract is filed, and the owner puts `approved` on it. From then on the CI of the product reads this approval even while the switch is off. The two lock lines stay in the CODEOWNERS of peak-sim until step 4, so a pull request that changes a lock file is not merged without the owner's Approve.
3. The next dependency update is filed with the new form of contract and judged as above, with the switch off.
4. The owner is asked for the word to switch on, with one page that shows the 3 disagreements of the recount, the result of the new pull request, and the correction of how the standing approval is stopped (7.2: removing `approved` does not undo a check that has passed). With that word, the contract that removes the two CODEOWNERS lines is merged.
5. The dependency switch is turned on. The first 3 merges after that are all read, and a single finding switches it off.

Decided on 2026-12-25, not built yet: the switch is not turned on before the changes at the top of this section are built. The contract that removes the two CODEOWNERS lines is on hold until the owner answers on the redesigned form. It no longer carries a stop of version updates: peak-sim keeps them for now (section 1).

Do not ask for `approved` on the standing approval contract before the CI contract is merged. Until then the CI of the product reads that contract as an ordinary approved contract, which would pass a change to any file. The contract that removes the CODEOWNERS lines is not filed before the new pull request has been judged: the guard is not loosened while the unattended merge is still being confirmed.
