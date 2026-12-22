# Getting Started

First run of the framework in a project — step by step.

## 0. Prerequisite

Tools and Windows support: [README → Requirements](../README.md#requirements).

Plugin `regent` installed from the GitHub marketplace or a local clone (see [README → Install](../README.md#install) and [install.md](install.md)).
Check that Claude Code sees it: type `/regent:` and Tab — the list should show `/regent:init`,
`/regent:propose`, `/regent:apply` and the other skills.

`ai/` (SDD artifacts) is tracked in the product repo as a whole when the team uses Regent (TRACKED mode);
used alone in a team repo it stays local (LOCAL mode) — `/regent:init` asks once ([`workflow.md`](workflow.md)).
`/regent:init` also asks where the SDD directory lives (`ai`, `.ai`, `docs/sdd`…) and the artifact language
(`en`, `pl`…) and records both in the project's `.claude/regent.conf`. Your plugin options `sdd_dir` and `language`
are the defaults it offers and the values of a project without the file
([README → Project settings](../README.md#project-settings-clauderegentconf)).

### New machine — checklist

1. `claude plugin marketplace add https://github.com/DanielDrzazga/regent.git` and
   `claude plugin install regent@regent --scope user` (or `make install-local` in a clone).
2. No AI attribution in commits and PRs: in a TRACKED project the committed `.claude/settings.json` already
   sets it (`/regent:init` writes it from the template). In LOCAL mode `/regent:init` offers to write it to
   `.claude/settings.local.json` (and adds that file to `.git/info/exclude` when it is not ignored yet). Declined,
   or a repo without Regent's settings: set `"attribution": { "commit": "", "pr": "", "sessionUrl": false }` in
   `~/.claude/settings.json` or the untracked `.claude/settings.local.json` — otherwise git-guard rejects the
   commit and you lose a turn.
3. Statusline from the plugin (optional) — see [statusline.md](statusline.md).
4. New session: `/regent:` + Tab shows the skills; in a project with `ai/docs/` `/regent:status` works.
5. Updates are not automatic: turn on auto-update once (`/plugin` → **Marketplaces** → `regent` →
   **Enable auto-update**), or after each release (new entry in `CHANGELOG.md`) run
   `claude plugin marketplace update regent && claude plugin update regent@regent`
   (local install: `git pull && make plugin-update` in the clone) and start a new session.
   `make plugin-status` shows the installed plugin and the latest release.

## 1. `/regent:init` — configure the project

In the project directory:

```text
/regent:init            # auto-detection (--detect); alternatively /regent:init --manual
```

`/regent:init`:

- scans the repo (package.json, tsconfig, eslint, docker, structure, git log),
- generates `ai/docs/` from templates (`templates/docs/`) filled in with the project's realities,
- generates a `Makefile` (targets `test`, `lint`, `type-check`, `check`, ...),
- writes `ai/docs/` as drafts and presents the paths **for approval** — a rejection removes the written files.

Generated (required): `stack/technology.md`, `patterns/architecture.md`,
`conventions/{naming,code-style,git-workflow}.md`. Optional (if detected):
`patterns/{di,testing,exception,logging}-patterns.md`, `patterns/frontend-patterns.md`
(when the project has a frontend).

> `ai/docs/observability/` is **not** generated (too environment-specific) — you create it manually
> if you maintain dashboards/alerts.

## 2. `/regent:status` — check the state

```text
/regent:status
```

Shows which `ai/docs/` files are filled in, active changes, the archive and suggestions.

## 3. First change: `/regent:propose`

```text
/regent:propose user-registration
```

1. **Interview** — one round: problem, behavior, scope, constraints.
2. **Challenge** — the agent establishes the facts in the code itself and asks you only about decisions, in rounds
   (up to 4 questions at once, with a recommendation). Most small changes pass right away (`ACCEPT`).
3. **Artifacts** in `ai/changes/user-registration/`: `proposal.md` (with the Decisions and assumptions log),
   `specs/*.md` (delta with AC), `design.md`, `tasks.md` (every task points to its AC).
4. **Consistency check** and saving as `Draft` — you read the full files with the reviewer checklist.
5. `approve` → `Approved` (only then will `/regent:apply` start) or `revise: ...`.

> **Existing project without specifications:** `ai/specs/` grows change by change — `/regent:init`
> deliberately does not generate it and you do not describe old code in advance. The first change that touches
> undescribed behavior adds it to the delta as ADDED ("first specification of existing
> behavior").

## 4. Implementation: `/regent:apply`

```text
/regent:apply user-registration
```

TDD per task: 🔴 test → 🟢 code → 🔵 refactor. Implemented by `regent:backend-dev` or `regent:frontend-dev`
per the task tag (`[BE]`/`[FE]`); the agent runs the tests itself (narrowly, per module/component);
the main session makes an atomic commit per task after a confirmed GREEN.

## 5. Verification: `/regent:verify`

```text
/regent:verify user-registration
```

9 stages (5-8 conditional). The result lands in `ai/changes/{name}/verification.md`.
PASS → you can archive; FAIL → fix via `/regent:apply`, re-run of the failed stages on what changed since.

## 6. Closing: `/regent:archive`

```text
/regent:archive user-registration
```

Merges the delta specs into `ai/specs/` and moves the change to `ai/changes/archive/`. Run it on the change
branch **before the merge** — in TRACKED mode its commit is the last commit of the MR; never on the default branch.

## Commands

### Core cycle

Start here: `/regent:status` — it shows where the project is and which command comes next.

| Command | Role |
|---------|------|
| `/regent:status` | Overview of the project state |
| `/regent:init` | Configure the project (`ai/docs/` + Makefile) |
| `/regent:propose` | Spec before code |
| `/regent:apply` | TDD implementation |
| `/regent:verify` | 9-stage verification |
| `/regent:archive` | Merge specs and close the change |

### Extras

| Command | Role |
|---------|------|
| `/regent:bugfix` | Bug fix in dev/staging |
| `/regent:hotfix` | Critical fix in production |
| `/regent:refactor` | Refactoring without behavior change |
| `/regent:revise` | Update of `ai/docs/` when the approach changes |
| `/regent:logging` | Log instrumentation |
| `/regent:testing` | Writing and verifying tests |
| `/regent:code-review` | Peer review of changes |
| `/regent:commit` | Atomic commits |
| `/regent:debugging` | Systematic diagnosis |
| `/regent:dependency-update` | Dependency updates and security patches |
| `/regent:dashboard` | HTML kanban board of the SDD cycle |
| `/regent:explore` | Read-only analysis without commits |
| `/regent:wiki` | Business wiki in Obsidian (`ai/wiki/`) |

Full roles: [README → Commands](../README.md#commands).

## Next

- Regent for the whole team in a project initialized before Step 3.6: merge
  `templates/project-settings.json.template` into the project's `.claude/settings.json` and commit it
  ([install.md → Team setup](install.md#team-setup-per-project)).
- Change state counted by the script: `bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh status`
  (all modes: [`sdd-check.md`](sdd-check.md)).
- Log instrumentation: `/regent:logging <path>` (requires `ai/docs/patterns/logging-patterns.md`).
- Analysis without changes: `/regent:explore <topic>`.
- Cycle details: [`workflow.md`](workflow.md).
- Let Regent work through labeled issues at night, up to an MR for review: [`autopilot.md`](autopilot.md).
