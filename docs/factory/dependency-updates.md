# Dependency updates: from a Dependabot pull request to a contract

A Dependabot pull request is a notice, not a change to merge. Every dependency update is filed again as a contract, goes through the same checks as any other change, and the original pull request is closed when the contract is filed.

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

## 2. Procedure

| Step | Who | What |
| --- | --- | --- |
| Find | the coordinator, daily | For each product, list the open pull requests whose author is `dependabot[bot]` (a GET only). Do not call `request-review` on them |
| Sort | the analyst, read only | From the diff of `package.json` (not from the table in the pull request body), split the updates into small and large (section 4). Read why CI or the preview fails. Group packages that must move together (for example `react`, `react-dom` and their type packages). Write the result as a report for the coordinator |
| File | the orchestrator | File the contracts with `file-contract` (section 3). Put all small updates in one contract. Put each large update in its own contract, with peer-linked packages in one. At the same time close the Dependabot pull request with `scripts/factory/pr-write <id> close <PR number> <note file>`, with one sentence of reason and the contract numbers; the note is added to the end of the pull request body, not written as a comment |
| Approve | the owner | `approved` on the contract. For a large update the request to the owner uses the summary of section 4.2 |
| Implement | an implementer | In the contract's worktree: `npm install <package>@<exact version>` (this may rewrite the range in `package.json` to `^<version>`, because the lock file fixes the version; do not change the ranges of other packages), rebuild the lock file, run `scripts/ci/test.sh`, push the contract branch, open a pull request with `Closes #N` |
| Review | the coordinator | Same as for any contract pull request. Up to three send-backs, because there is a writer to send back to |
| Accept | the owner | `package.json` and the lock file are on the CODEOWNERS paths, so the pull request is light, never dark. The owner approves and merges. The pull request is opened as a draft and the factory marks it ready for review after the AI review passes and the CI attestation is in |

### 2.1 Updates that cannot be installed yet

If a large update cannot be installed because a package it depends on does not support it yet (for example a linter plugin that does not accept a new TypeScript major), do not file a contract. Record in the sorting report: waiting, why, and what must support it before it can go in. File it when that support exists.

When Dependabot opens a new version of an update that is waiting, read the CI result and the peer dependency lines of `npm ci` in that pull request. If they are clean, file a contract for it. If they are not, close the pull request with `scripts/factory/pr-write <id> close`, naming the reason from the waiting record in the closing note.

### 2.2 Security updates and normal updates

| | Normal (version updates) | Security updates |
| --- | --- | --- |
| Arrival | Monthly, grouped | One pull request per package, when it appears |
| Filing | At the next stopping point | The same day. The third line of the message to the owner says it is urgent, and a push notification is sent |
| Line | Section 4 | Section 4. A large update has no "do not install" answer: the options are "install" or "an exception with an expiry" |

The daily `security` run on main stays red when the audit finds a high or critical advisory. That is a second signal besides the pull request.

### 2.3 If Dependabot opens the group again

After the grouped pull request is closed, Dependabot may open the same set again. Treat it the same way: name the existing contract in the closing note.

## 3. Contract for a dependency update

```yaml
intent: Raise <package> from <old> to <new> (from Dependabot pull request #<n>; reason: <why, or the advisory id>)
criteria:
  - id: C1
    rule: The version of <package> in package.json and package-lock.json is <new>
    verify: command
    run: npm ls <package> --package-lock-only --depth=0   # CI reruns it on the head and compares the output with the pull request body
  - id: C2
    rule: The product's checks (install, lint, build) pass
    verify: command   # bash scripts/ci/test.sh exits 0
    rerun: false
    rerun_reason: scripts/ci/test.sh installs packages and needs a setup that the verify job does not have; the required ci check runs it on the same head
  - id: C3
    rule: The dependency audit reports nothing at high or above
    verify: command   # npm audit --package-lock-only --audit-level=high
    rerun: false
    rerun_reason: the audit answer changes from day to day with the advisory database; the required security check runs the audit on the same head
  - id: C4            # only for a large update of a product with a preview deployment
    rule: The main pages open in the preview and the layout is not broken
    verify: manual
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
  - The same criterion fails three times in a row
evidence:
  - Output of scripts/ci/test.sh
  - Output of the npm audit command
  - URL of the preview (products with a preview deployment)
class_hint: light
fixes_pr: []
```

Rules of the form:

- `stop_when` must contain the peer conflict line. A peer conflict hidden with `--force`, `--legacy-peer-deps` or `overrides` makes the checks pass while the tree is inconsistent.
- `eslint.config.*` and `scripts/ci/**` are in `deny`, never in `allow`. An implementer must not be able to make lint pass by loosening the lint configuration or the checks.
- The Dependabot pull request is not merged, so it is not the thing to fix: `fixes_pr` stays empty and its number is written in `intent`.
- Install an exact version (`<package>@<version>`), not a range, so the lock file matches the contract.
- A `verify: command` criterion always carries either `run:` or both `rerun: false` and `rerun_reason:` (`scripts/ci/rerun-verify.sh --lint-contract` refuses the contract otherwise, and `file-contract` runs that check before filing). C1 is rerun by CI on the head. C2 and C3 are `rerun: false`: the verify job only checks out the head, it does not install packages or set up what `scripts/ci/test.sh` needs, and the answer of the audit changes from day to day with the advisory database. The same commands run on the same head in the required `ci` check (tests) and the `security` check (audit). A contract with any `rerun: false` criterion is never judged dark; a dependency contract is light, so this costs nothing.

## 4. Which updates go to the owner

### 4.1 The line

An update is large when any of these holds:

1. The leading number of the version goes up (for `0.x`, the second number).
2. It is a package that is part of what runs in production (`next`, `react`, `react-dom`, the Node version) and the update is minor or larger.
3. Besides the version change, code must also change.
4. As it stands, the checks or the preview fail.

Everything else is small. The line is about the nature of the change, not the number of packages: ten patch updates are lighter than one major update.

The owner's decision is folded into one `approved`, so the number of operations does not grow. The only difference between a large and a small update is the message: for a large one it is a decision with options, for a small one it is a request to approve.

### 4.2 Summary for the owner

The first lines of the contract body and the message to the owner use this form, in plain language and without abbreviations:

```
What: <package> goes from <old> to <new> (<what it is used for>).
What changes: <what the owner will notice; "the code of the pages does not change" if so>.
Checked: install, lint, build and the audit pass; I looked at the main pages in the preview. <preview URL>
If not installed: <what happens; "nothing, the current version has no known advisory" if so>.
How to undo: one contract that reverts this change.
```

### 4.3 Guards for small updates

- They go through contracts, with criteria C1 to C3 and the `stop_when` lines above.
- Review and attestation stay required. The `security` checks (dependency audit, lock file check) stay required.
- They are not dark. The dependency files are on the CODEOWNERS paths. Making them dark is a loosening of a guard and needs the owner's decision.
- A product whose preview is not a required check needs the preview's success as evidence before the owner approves.

## 5. Differences between products

| | Product with a production deployment | Product without one |
| --- | --- | --- |
| Large update | The owner decides | Decided by the owner's agent on the screen, when the owner has delegated that. The operations (`approved`, approve, merge) are the owner's |
| Preview | Required as evidence (C4) | None |
| Frequency | Monthly | Monthly |

A product that has no `dependabot.yml` gets one from the template, by a contract (the `.github/` path is on CODEOWNERS).

## 6. What is not changed

- The reviewer still accepts pull requests whose author is `dependabot[bot]`, and `contract-of-pr.sh` still lets a pull request that is not a contract pass with "nothing to attest". If the owner approves and merges a Dependabot pull request by hand, it goes in without a contract. This is an owner's operation and is accepted. Closing it would need a change to a CI file, which is a contract and an owner's operation.
