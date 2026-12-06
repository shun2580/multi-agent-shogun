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
| `images` | `scan-images.sh` | Grype finds a vulnerability of severity Critical with a published fix that no `not_affected` statement covers; a Dockerfile is not in `BUILDS` |
| `images` | `check-image-exceptions.sh` (run by `scan-images.sh`) | The OpenVEX document is missing, unreadable or not OpenVEX; a statement has a status other than `not_affected`, a justification outside the five of OpenVEX, no `impact_statement`, no readable `timestamp`, a `timestamp` in the future or more than 90 days old, a product that is not `pkg:oci/<name>@sha256:<digest>`, `subcomponents` or `aliases`; or a Grype or Syft configuration file exists |
| `workflows` | `lint-workflows.sh` | actionlint or zizmor reports a finding |

The language of a product is not chosen by the template: `dependencies` and `images` look at the tracked files, and a repository without a manifest or an image passes them.

## Exceptions

- Image scan: `.github/image-scan.openvex.json`, an [OpenVEX](https://openvex.dev) document. It records why a vulnerability does not affect the image; it is not a list of risks to put up with. It needs the code owner's approval. A statement has:
  - `vulnerability.name`: the id as the scan prints it.
  - `products`: at least one entry, each only an `@id` of the form `pkg:oci/<name>@sha256:<64 hex digits>`, optionally with `?repository_url=<registry>/<path>` (for example `pkg:oci/nginx@sha256:8eb0…?repository_url=docker.io/library/nginx`). The digest is the one the image is pinned to in the Dockerfile or compose file, so a statement covers that image and no other: Grype does not silence another digest or another image by it, and the scan counts a finding as excepted only when the digest of the scanned image is the one the statement names. Not accepted: a purl without a digest (Grype would silence every image of that name), a tag, a plain reference, a digest alone or a manifest digest (none of them matches the scanned image), and any key of a product besides `@id` (Grype reads `identifiers` and `hashes` as well).
  - An image the repository builds (`BUILDS`) has a new digest on every build, so no statement can name it and its findings cannot be excepted: fix them. With no `--image`, a statement that names the digest of no scanned image fails the scan (for example after the image was updated): change the digest or remove the statement.
  - `subcomponents` and `aliases` are not accepted. Grype does not read `subcomponents`, so a statement covers every package of the image for that vulnerability: name the package and the reason in `impact_statement`. `aliases` would make Grype silence other vulnerabilities as well: write one statement for each id.
  - `status`: `not_affected` only. `affected`, `under_investigation` and `fixed` fail the check.
  - `justification`: one of `component_not_present`, `vulnerable_code_not_present`, `vulnerable_code_not_in_execute_path`, `vulnerable_code_cannot_be_controlled_by_adversary`, `inline_mitigations_already_exist`.
  - `impact_statement`: why, in words a reviewer can check.
  - `timestamp`: when the statement was written or last checked, as a date and time with a zone (`2000-01-01T00:00:00Z`). OpenVEX has no expiry field, so the check fails 90 days after it; a statement within 14 days of that is a warning. To keep a statement, check it again and write a new `timestamp`.
  A statement that matches no finding is reported as a warning: remove it.
- Dependency advisories: none. Update the package.
- A new fixable Critical vulnerability stops every pull request until it is fixed. Update the image or the package first; add a statement only for what an update cannot remove and what really does not affect the image. After the fix is merged, bring the base branch into the open pull requests.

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
