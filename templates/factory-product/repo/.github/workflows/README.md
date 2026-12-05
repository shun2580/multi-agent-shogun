# Workflows

| Required check | What it does | Where it comes from |
| --- | --- | --- |
| `ci` | Tests, type check, format check and build of this product | `ci.yml` |
| `security` | Secrets, static analysis of the code, lock files and dependency advisories, image digests and known vulnerabilities of the images, the workflows themselves | `security.yml`, also run every day |
| `ai-review` | Result of the AI review (pass / fail / cannot judge) | A commit status posted by the AI reviewer, not a workflow |

`ci` and `security` are jobs that collect the other jobs of their workflow: they fail unless every one of them succeeded, so a failed or skipped job cannot pass the required check.

## Before the first pull request

The places to fill in are marked `product:`. `ci` and `security` fail until the first two are done.

| File | What to set |
| --- | --- |
| `scripts/ci/test.sh` | The commands that check this product |
| `scripts/ci/scan-code.sh` | `RULE_DIRS`: the Semgrep rules for the languages and frameworks |
| `.github/workflows/ci.yml` | More jobs when needed, each named in the `needs` of `ci` |
| `scripts/ci/audit-dependencies.sh` | An audit for an ecosystem other than Composer and npm; npm workspace members |
| `scripts/ci/check-image-pins.sh` | The prefix of the names of locally built images; directories that are not read |
| `scripts/ci/scan-images.sh` | `BUILDS`: every image this repository builds |
| `.github/dependabot.yml` | One entry per ecosystem the product uses |
| `.github/CODEOWNERS` | The definition files of the dependencies and images |

## What the `security` jobs check

| Job | Script | Fails when |
| --- | --- | --- |
| `secrets` | `scan-secrets.sh` | gitleaks finds a secret in the history |
| `code` | `scan-code.sh` | Semgrep CE reports a finding the change adds (the daily run compares the commit with itself, so it adds none) |
| `dependencies` | `audit-dependencies.sh` | A manifest has no tracked lock file, belongs to an ecosystem without an audit, `composer audit` reports an advisory or `npm audit` one of severity high or critical |
| `images` | `check-image-pins.sh` | An image taken from a registry has no digest |
| `images` | `scan-images.sh` | Grype finds a vulnerability of severity Critical with a published fix that no exception covers; a Dockerfile is not in `BUILDS` |
| `images` | `check-image-exceptions.sh` (run by `scan-images.sh`) | The exceptions file is missing or unreadable, an exception is incomplete, expired or more than 90 days ahead, or a Grype or Syft configuration file exists |
| `workflows` | `lint-workflows.sh` | actionlint or zizmor reports a finding |

The language of a product is not chosen by the template: `dependencies` and `images` look at the tracked files, and a repository without a manifest or an image passes them.

## Exceptions

- Image scan: `.github/image-scan-exceptions.yaml`, with the vulnerability, the image, the reason and a last day at most 90 days ahead. It needs the code owner's approval.
- Dependency advisories: none. Update the package.
- A new fixable Critical vulnerability stops every pull request until it is fixed. Update the image or the package first; add an exception only for what an update cannot remove. After the fix is merged, bring the base branch into the open pull requests.

## Rules for changing a workflow

- `permissions: {}` at the top; each job names the least it needs, normally `contents: read`. No write permission and no secret.
- `actions/checkout` always with `persist-credentials: false`.
- No `pull_request_target` and no `workflow_run`: the code of a pull request never runs in a privileged context.
- Every action is pinned to a full commit SHA; every downloaded tool to a version and a sha256; every image to a digest.
- Keep the workflows thin: the checks live in `scripts/ci/`. Both directories need the code owner's approval.
- `permissions` are not a boundary against someone who can write a workflow; they limit mistakes and a compromised action.

## Notes

- A check can be made required in the ruleset only after it has run once.
- A new check is made required only after a test pull request with a deliberate defect has shown that it fails.
- The scheduled run happens on the default branch only, and GitHub disables it in a public repository after 60 days without activity.
- The GitHub App used by the agents has no "Workflows" permission, so files in this directory are pushed by the maintainer.
