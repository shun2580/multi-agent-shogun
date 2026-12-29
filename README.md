# multi-agent-shogun (shun2580's fork)

[English](README.md) | [日本語](README_ja.md)

An environment for running several AI coding agents in separate roles and continuing to build software in line with the direction and pass/fail criteria that a person has decided.

This repository is a fork of [yohey-w/multi-agent-shogun](https://github.com/yohey-w/multi-agent-shogun).
Thank you to its author, yohey-w, for building and publishing a way to direct multiple agents on tmux.
The license is the same [MIT License](LICENSE) as the upstream (Copyright (c) 2026 yohey-w), and its text is unchanged.
The upstream's description is kept in [docs/upstream/README_ja.md](docs/upstream/README_ja.md) (in Japanese; [English](docs/upstream/README.md)), including a few small additions made in this fork.
Changes made since the fork are summarized in [docs/fork-changes.md](docs/fork-changes.md) (in Japanese).

## What problem this solves

Having AI write code brings the following problems.

- When the work is packed into a single conversation, it cannot proceed in parallel
- When the author checks their own work, oversights are hard to notice
- The progress of long tasks piles up in the conversation that serves as the person's point of contact

This environment deals with them by dividing the work into roles and separate conversations. The design is to move the person's work toward "deciding, accepting and fixing the system", and to leave writing, reviewing and operating GitHub to AI and scripts.

## Roles and team

Each Claude Code session takes one seat in its own tmux pane. The names used inside the environment correspond as follows. The rest of this document uses the terms in the left column.

| Term in this README | Name inside the environment | Job |
| --- | --- | --- |
| Owner | 殿 (tono, "lord") | A person. Decides what to build and accepts the result |
| Commander | 将軍 (shogun) | The owner's point of contact. Turns requests into written instructions |
| Coordinator | 家老 (karo) | Splits and hands out the work, and tracks progress |
| Implementer | 足軽 (ashigaru) | Implements and tests |
| Inspector | 軍師 (gunshi) | Inspects the results and examines approaches |

In addition, a Reviewer, which only reviews pull requests (PRs), is started afresh for each PR under a separate Linux user.

The number of seats and the models are set in `cli.agents` in `config/settings.yaml`. The actual file is not in git; the format is shown in the sample [config/settings.yaml.example](config/settings.yaml.example) (comments partly in Japanese). The current values are as follows (as of 2026-12-29).

| Role | Seats | Model | Effort |
| --- | --- | --- | --- |
| Commander (`shogun`) | 1 | claude-opus-5-6 | high |
| Coordinator (`karo`) | 1 | claude-opus-5-6 | high |
| Implementer (`ashigaru`) | 7 | claude-sonnet-5-6 | high |
| Inspector (`gunshi`) | 1 | claude-opus-5-6 | high |

The Reviewer is not a seat in this configuration. By design, its model matches the Inspector's.

Seats communicate through files. A message is written to the recipient's inbox (YAML under `queue/`), and a script that watches for file changes sends only a short "you have unread messages" signal through tmux. The message body does not pass through the screen.

## From issue to merge

For the products put on this flow (the 4 that have a PR count in the "Products built with it" table below), each piece of work becomes one issue (called a "contract" in this environment), written down to the level of conditions whose pass or fail a machine can judge.

```mermaid
flowchart TD
    A["Owner's request"] --> B["Commander writes an issue<br/>purpose, pass/fail criteria, what may be touched"]
    B --> C["Owner adds the approved label"]
    C --> D["Coordinator hands out the work"]
    D --> E["Implementer implements and opens a PR"]
    E --> F["CI: tests and security checks"]
    F -->|fail| E
    F -->|pass| G["Reviewer's AI review and<br/>a check that the CI pass is genuine"]
    G -->|rejected| E
    G -->|rejections over the limit, or cannot judge| H["Commander takes it over"]
    G -->|accepted| I{"Are all auto-merge<br/>conditions met?"}
    I -->|yes| J["Merged automatically"]
    I -->|no| K["Owner approves and merges"]
    J --> L["Spot checks and post-merge monitoring"]
```

- A rejected PR is sent back at most 3 times. Beyond that it does not go back to the Implementer; the Commander decides how to handle it
- Auto-merge is limited to a narrow scope: changes to tests and documents only, and vulnerability fixes in components that are not part of the finished product, and only when all conditions are met. Products where a merge goes straight to production are excluded

This repository itself is outside the flow above. The Coordinator hands out the work, and what has passed the Inspector's inspection is pushed to `main` ([docs/factory/self-push.md](docs/factory/self-push.md), in Japanese).

## What the person decides and what is left to AI

The owner is asked to decide when something falls under one of the following 6.

1. Things that cannot be undone (publishing, rewriting published history, deleting data on GitHub)
2. Money and accounts (paid contracts, new external services, creating accounts)
3. Loosening safeguards (deny settings, hooks, permissions, the conditions for allowing a push)
4. Whether to include in anything public information that could reveal a real name, employer and the like
5. What to build (approving pass/fail criteria, the direction of a product)
6. Things that physically need a person's hands (operations requiring administrator rights, keys, approvals on GitHub's screens and so on)

AI decides everything that does not fall under these, records it in [mandate/decisions_journal.md](mandate/decisions_journal.md) (in Japanese) and reports it. The owner can overturn it later.
PRs of products on the flow are approved and merged by the owner, except for those within the auto-merge scope. The owner judges mainly by the pass/fail criteria, the PR summary and the results of the checks.

## Safety measures

Layers that prevent accidents are stacked with layers that stop things on the GitHub side.

- **Forbidden operations**: mass deletion of files, forced overwriting of history, privilege escalation and the like are forbidden for every seat ([instructions/common/forbidden_actions.md](instructions/common/forbidden_actions.md), in English and Japanese)
- **Local stops**: Claude Code's deny settings and hooks stop many risky calls before they run
- **Separate identity**: operations on the repositories of products on the flow use a GitHub App, which issues short-lived tokens only when needed. The owner's token is not used
- **Separation of author and reviewer**: so that an Implementer cannot mark their own PR as "passed", the Reviewer runs under a separate Linux user and a separate GitHub App
- **Protection of `main`**: in products on the flow, a ruleset requires PRs, and CI, the security checks, the AI review and the check that the CI pass is genuine are required checks. Changes to specified files need the owner's approval ([docs/factory/ruleset-main-protection.md](docs/factory/ruleset-main-protection.md), in Japanese)
- **Checks before publishing**: before a push, the content is matched against secret values and words that should not be published, and the push is stopped

## What changed from the upstream, and why

This fork split off at the upstream's v5.0.0 (2026-05-21), and was rebuilt on 2026-10-08 by taking in a newer version of the upstream. The main changes are as follows.

| Change | Reason |
| --- | --- |
| Added the flow from issue to merge | To narrow the person's work to "deciding, accepting and fixing the system" |
| Moved PR review to an AI started anew each time under a separate Linux user | To get an independent review that carries over none of the author's background |
| Made GitHub operations use a GitHub App identity, with the private key held by a dedicated Linux user | To avoid handing the key itself to the agents |
| Added hooks that stop operations beforehand, and a check before push | To stop careless accidents such as a direct merge, a push in a form not agreed on, a risky deletion or a secret value slipping in |
| Narrowed the person's decisions to the 6 above, with AI deciding and recording the rest | To reduce the confirmations that reach the person |
| When taking in the upstream, removed some of the monitoring and checks built here, and made handing out work and completing it a single command each | Because it was decided to rebuild on top of the newer upstream version |
| Added a daily check of dependencies, and auto-merge of vulnerability fixes that meet the conditions (can be turned off in the settings) | So that vulnerability notices and fixes keep moving without a person checking every time |
| Added tools that clean up working copies, Docker leftovers, conversation records and the virtual disk (many are enabled through settings) | So that freeing up disk space takes no manual work |

The Inspector, the report flow "Implementer → Inspector → Coordinator", and support for AI coding tools from various companies also exist in the upstream.

## Products built with it

These are the public repositories built in this environment, or to which it has been sending changes (as of 2026-12-29). "PR" is the number of PRs opened by the GitHub App through the flow above and merged.

| Product | What it is | How it was built, and its state |
| --- | --- | --- |
| [peak-sim](https://github.com/shun2580/peak-sim) | A tool that estimates what in a Laravel app reaches its limit first as data grows | Built at first before the flow existed, and put on the flow partway (PR 34). Declared complete |
| [time-slot-reservation-api](https://github.com/shun2580/time-slot-reservation-api) | An API for booking time slots with fixed capacity (Go / MySQL / Keycloak) | Implemented through the flow after the first commit (PR 32). The owner decided the specification and design after considering AI's proposals (AI decided many of the low-impact defaults and of the interpretations made during implementation). Declared complete |
| [factory-lens](https://github.com/shun2580/factory-lens) | A CLI (Go) that reads the flow's records and reports which step to fix next | Built through the flow (PR 11). Declared complete |
| [advisory-runbook](https://github.com/shun2580/advisory-runbook) | A tool that turns official vulnerability notices into issues containing a procedure for checking them | Built through instructions between roles, not through the flow |
| [portforio-v2](https://github.com/shun2580/portforio-v2) | The owner's portfolio site (Next.js) | Older than this environment, with some parts fixed directly by the owner. Some changes have been put on the flow since 2026-12-08 (PR 15) |

For products "declared complete", new work is started only when an exception is close to expiring or the daily check has failed.

## Limitations and unverified points

- The local hooks and deny settings are an accident-prevention layer that stops careless mistakes. They are not a security boundary
- The safety measures above are the settings in this environment. With just a clone, some hooks do not work until enabled in the settings, and the check before push has to be installed separately
- With the startup script's defaults, each agent runs with Claude Code's permission prompts skipped (`--dangerously-skip-permissions`). Do not use it in an environment that holds important data or credentials
- There is no record of this repository's CI ([.github/workflows/test.yml](.github/workflows/test.yml)) having run on GitHub (checked through the public API on 2026-12-29). Tests are run locally
- This repository's `main` does not require PRs. What is blocked is force pushes and deletion
- How much this system improves quality or speed has not been measured
- Because the process does not assume that the owner reads all the code closely, what reviews miss is known only as far as tests, checks and spot checks can pick it up
- It is mainly used with WSL2 on Windows and Claude Code. macOS and the other AI coding tools that the upstream supports have not been verified with the current version of this fork
- Reinstalling on a blank machine by following only the steps in this README has not been verified

## Running it

### Requirements

- Linux or WSL2 on Windows (Ubuntu)
- git, bash 4 or later, Python 3, tmux
- [Claude Code](https://claude.com/claude-code) and an account that can use it

`first_setup.sh` tries to install missing tools (tmux, Node.js, inotify-tools, Claude Code and so on) and creates a Python virtual environment. It uses `sudo` along the way.
It also changes things outside the repository (PATH and shell functions in `~/.bashrc`, mouse settings in `~/.tmux.conf`, skills in `~/.claude/skills/`, registration of Memory MCP in Claude Code, and on WSL, `.wslconfig` on the Windows side). In cases such as when Node.js or Claude Code is missing, it downloads and runs the official install scripts of nvm or Claude Code. Check its contents before running it.

### Steps

```bash
git clone https://github.com/shun2580/multi-agent-shogun.git
cd multi-agent-shogun
./first_setup.sh                          # first time only
claude --dangerously-skip-permissions     # first time only: log in and accept the confirmation
./shutsujin_departure.sh                  # start all seats
tmux attach-session -t shogun             # enter the Commander's screen
```

- The model for each seat is changed in `config/settings.yaml`. The format is in [config/settings.yaml.example](config/settings.yaml.example) (comments partly in Japanese)
- `./shutsujin_departure.sh` ends any tmux sessions with the same names (`shogun` and `multiagent`) before recreating them
- The other seats' screens can be viewed with `tmux attach-session -t multiagent`
- Run `./shutsujin_departure.sh -h` to see the startup options

Putting a product on this flow additionally requires a GitHub App, a ruleset and a Linux user for the Reviewer. See the following documents.

- [How to add a product](docs/factory/add-product.md) (in Japanese)
- [How to set up the key boundary](docs/factory/setup-key-boundary.md) (in Japanese)
- [Setting up the Reviewer](docs/factory/setup-reviewer.md) (in Japanese)

## How AI was used, and further reading

AI (Claude Code and Claude on claude.ai) was used to design and implement this fork.
What the owner decided are the matters that fall under the 6 above, such as what to build, how far to loosen safeguards, and how to handle money and publishing. Many of the other detailed judgments were made by AI and are kept on record.

- [Design document](docs/factory-design.md) (in Japanese): what was decided and why
- [Decision journal](mandate/decisions_journal.md) (in Japanese)
- [Changes since the fork](docs/fork-changes.md) (in Japanese)
