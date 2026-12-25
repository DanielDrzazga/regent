# Regent — SDD framework for Claude Code

[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Version](https://img.shields.io/github/v/release/DanielDrzazga/regent)](https://github.com/DanielDrzazga/regent/releases)
[![Claude Code plugin](https://img.shields.io/badge/Claude%20Code-plugin-d97757)](https://docs.anthropic.com/claude-code)

> A Claude Code plugin: a set of skills, agents and templates that turn Claude Code into a **structured
> engineering partner**. Work on projects follows **SDD (Spec-Driven Development)**
> + **TDD**: specification first, then tests, then code, and finally verification and archiving.

The framework enforces a repeatable, controlled change process: every feature goes
through the same cycle, every step has a dedicated agent with a matched model, and the project
documentation (`ai/docs/`) is the single source of truth for the AI.

---

## Table of contents

- [Who it's for](#who-its-for)
- [Philosophy](#philosophy)
- [Requirements](#requirements)
- [Install](#install)
- [Quick start](#quick-start)
- [Which command when](#which-command-when)
- [Workflow](#workflow)
- [Commands](#commands)
- [Autopilot (optional)](#autopilot-optional)
- [Agents and models](#agents-and-models)
- [Templates](#templates)
- [Observability (optional)](#observability-optional)
- [Conventions](#conventions)
- [Data security](#data-security)
- [Repo structure](#repo-structure)
- [Extended documentation](#extended-documentation)

---

## Who it's for

For teams and individuals who want to work with AI on real code **predictably**:
without "vibe coding", with the specification as a contract, with tests before code and with verification
before merge. The framework is **stack-agnostic** and supports **full-stack** projects
(backend + frontend) — the project's concrete realities (backend framework, UI framework, patterns)
are described by `/regent:init` in `ai/docs/`, and the commands/agents use them.

## Philosophy

1. **Spec before code** — `/regent:propose` creates a delta specification (ADDED/MODIFIED/REMOVED/INVARIANTS)
   with acceptance criteria in Given-When-Then. Bad spec = bad contract, so the spec gets challenged.
2. **TDD** — `/regent:apply` implements in the 🔴 Red → 🟢 Green → 🔵 Refactor cycle. Refactor is mandatory.
3. **The agent as a co-responsible partner** — challenges bad decisions, warns about risks,
   does not extend the scope (see `context/role.md`).
4. **Verification before closing** — `/regent:verify` is a 9-stage check (tests, spec compliance,
   code review, test verification, DB, security, repo release readiness) + conditionally observability;
   the result is persisted in `verification.md` (the gate for `/regent:archive`).
5. **Token economy** — agents read documentation **directly** (Read), they do not scan `src/`;
   tests in the TDD loop run **narrowly** (module/pattern), the full `make check` only at gates.
6. **The script counts, not the model** — delta format, AC coverage by tasks, REQ number collisions,
   AC loss on merge and code drift are checked deterministically by `scripts/sdd-check.sh`
   ([docs/sdd-check.md](docs/sdd-check.md)); the model judges what the script cannot count.

## Requirements

| Tool | Used for | |
|------|----------|---|
| [Claude Code](https://docs.anthropic.com/claude-code) | the plugin itself (skills, subagents, hooks) | required |
| `bash` | every hook and script (`bash …` in `hooks/hooks.json`) | required |
| `git` | the skills, `sdd-check.sh` (TRACKED/LOCAL mode, diff base, REQ numbering), the dashboard's commit history | required |
| `awk`, `sed`, `grep`, `cksum` | hooks, `sdd-check.sh`, `dashboard.sh`, `usage.sh` (standard on macOS and Linux) | required |
| `make` | the target project's gate (`/regent:init` generates the `Makefile`; without it skills use native commands) | optional |
| `jq` | the status line (`statusline.sh`), `session-tokens.sh`, evals | optional |
| `curl` | the daily price-list refresh (`pricing-fetch.sh`; without it the shipped list is used) | optional |
| `open` / `xdg-open` / `wslview` | opening the dashboard in a browser | optional |
| `python3`, `node` | maintainers only: `make bump` / `make release`, evals, the dashboard tests | optional |

**Windows:** supported through WSL or Git Bash, with `bash` on `PATH` — every hook runs `bash …`. Native
PowerShell without bash is not supported.

## Install

This repo is a plugin marketplace (`.claude-plugin/marketplace.json`).

**From GitHub (recommended).** Once per machine, no clone needed:

```bash
claude plugin marketplace add https://github.com/DanielDrzazga/regent.git
claude plugin install regent@regent --scope user
```

Update after a release (see [Versions](docs/install.md#versions)):

```bash
claude plugin marketplace update regent && claude plugin update regent@regent
```

After installation type `/regent:` and Tab — the list shows the whole framework. Skills other than `/regent:status`
are run by you: Claude will not invoke them and will give you the command to type instead (their descriptions
also take no session context).

Other variants (a local clone, plugin development), the team setup per project, versions and updates, and the
migration from the old `~/.claude` setup: [docs/install.md](docs/install.md). Problems: [docs/troubleshooting.md](docs/troubleshooting.md).

## Quick start

```text
1. /regent:init                     # detect the stack and generate ai/docs/ (+ Makefile)
2. /regent:propose user-registration  # spec: proposal, specs (delta), design, tasks
3. /regent:apply user-registration    # TDD: Red → Green → Refactor, atomic commits
4. /regent:verify user-registration   # 9-stage verification
5. /regent:archive user-registration  # merge delta → ai/specs/, retrospective, archive — on the change branch, before the MR merge
```

Supporting: `/regent:status` (project state), `/regent:explore` (read-only analysis), `/regent:logging`
(log instrumentation), `/regent:commit` (atomic commits), `/regent:testing`, `/regent:code-review`.

## Which command when

| Situation | Command |
|----------|---------|
| First time in a project | `/regent:init` |
| I don't know whether and how to do it — I want to explore options | `/regent:explore` |
| A new product or a large initiative — what we build and in which changes | `/regent:explore --discovery` |
| A new feature or a behavior change | `/regent:propose` → `/regent:apply` → `/regent:verify` → `/regent:archive` |
| Changing code structure without changing behavior | `/regent:refactor` |
| Something doesn't work and I don't know why | `/regent:debugging` |
| A bug in dev/staging | `/regent:bugfix` |
| A critical bug in production | `/regent:hotfix` |
| Back after a break — where am I? | `/regent:status` |
| Tests for existing code | `/regent:testing` |
| Review of changes (e.g. a colleague's MR) | `/regent:code-review` |
| Logs in existing code | `/regent:logging` |
| Dependency update / security patch | `/regent:dependency-update` |
| The project's approach, stack or convention changes | `/regent:revise` |
| Business knowledge: why the system exists | `/regent:wiki` |

## Workflow

```mermaid
flowchart LR
  I[/regent:init/] --> P[/regent:propose/]
  P --> A[/regent:apply/]
  A --> V[/regent:verify/]
  V -->|PASS| Ar[/regent:archive/]
  V -->|FAIL| A
  Ar --> M[MR merge]
  M --> P
  R[/regent:refactor: scope + INVARIANTS/] -. --type refactor .-> P
```

Shortcuts outside the full cycle:

- **`/regent:bugfix`** — a bug in dev/staging (reproduction → failing test → minimal fix → regression);
  closed with `/regent:archive`.
- **`/regent:hotfix`** — a critical bug in production (max 3 files / 2 modules, rollback plan),
  follow-up via `/regent:bugfix`.
- **`/regent:refactor`** — a change without a behavior change, always with an INVARIANTS section in the delta spec,
  through the full cycle (not a shortcut).

## Commands

### Core cycle

Start here: `/regent:status` — it shows where the project is and which command comes next.

| Command | Role |
|---------|------|
| `/regent:status` | Overview of the project state |
| `/regent:init` | Initialization of `ai/docs/` (stack, patterns, conventions) + Makefile |
| `/regent:propose` | Spec before code (proposal, specs, design, tasks) |
| `/regent:apply` | TDD implementation (Red → Green → Refactor) |
| `/regent:verify` | 9-stage verification (stages 5-8 conditional) |
| `/regent:archive` | Merge delta specs → main, move to archive (`--abandon` — abandon the change) |

### Extras

| Command | Role |
|---------|------|
| `/regent:bugfix` | Bug fix in dev/staging (with a regression test) |
| `/regent:hotfix` | Critical fix in production (max 3 files / 2 modules) |
| `/regent:refactor` | Refactoring without behavior change (INVARIANTS) |
| `/regent:revise` | Update of `ai/docs/` when the approach changes |
| `/regent:logging` | Code instrumentation with logs per `logging-patterns.md` |
| `/regent:testing` | Writing and verifying tests |
| `/regent:code-review` | Peer review of changes |
| `/regent:commit` | Atomic commits per git-workflow (one line, max 100 characters) |
| `/regent:debugging` | Systematic diagnosis (fix via `/regent:bugfix`) |
| `/regent:dependency-update` | Dependency updates and security patches |
| `/regent:dashboard` | HTML kanban board of the SDD cycle (kept fresh by the plugin's hooks) |
| `/regent:explore` | Read-only analysis without commits |
| `/regent:wiki` | Business wiki in Obsidian (`ai/wiki/`) — outside the SDD cycle |

Definition of each skill: `skills/<name>/SKILL.md`.

## Autopilot (optional)

Autopilot runs the cycle without you in the session: it takes issues you labeled on GitLab, GitHub, Trello or Jira, works on
them in a time window and within a usage budget, and hands back a merge request. It never merges and never pushes to the
base branch. A minimal `ai/autopilot.conf`:

```ini
tracker = gitlab
tracker.host = gitlab.example.com
tracker.project = group/app
allowed_authors = alice
enabled = true
mode = shadow          # only logs what it would do; live = works
```

It also needs a bot token, a protected base branch and a schedule: **[quick start for GitLab](docs/autopilot.md#quick-start-gitlab)**
(one page, [GitHub](docs/autopilot.md#the-same-on-github) included). Everything else: [docs/autopilot.md](docs/autopilot.md).

## Agents and models

The model matched to the weight of the task (cost vs. required reasoning):

| Agent | Model | Use |
|-------|-------|--------------|
| `regent:architect` | **opus** | Architecture, module structure, design.md |
| `regent:security-auditor` | **opus** | OWASP, security review |
| `regent:code-reviewer` | **opus** | Review + AC↔code↔test compliance |
| `regent:spec-writer` | **sonnet** | Delta specs, proposals |
| `regent:backend-dev` | **sonnet** | TDD implementation — backend (`[BE]` tasks) |
| `regent:frontend-dev` | **sonnet** | TDD implementation — UI (`[FE]` tasks, per `frontend-patterns.md`) |
| `regent:qa-engineer` | **sonnet** | Test strategy and writing tests |
| `regent:dba` | **sonnet** | Schemas, migrations, optimization |
| `regent:logging-engineer` | **sonnet** | Log instrumentation per pattern |

Definition of each agent (role, model, tools, report format): `agents/<name>.md`.
The analytical agents (`regent:code-reviewer`, `regent:security-auditor`) are **read-only** (no
Edit/Write). `regent:architect` and `regent:spec-writer` write their artifacts themselves — only the
paths the prompt names, under `ai/` — and report the paths; the approval gate runs on the written files. Verifying agents use one verdict vocabulary: `PASS / WARN / BLOCK`.

## Templates

- **Change artifacts** (`templates/`): `proposal-template.md`, `spec-template.md` (delta),
  `main-spec-template.md` (main spec — the merge target in `/regent:archive`), `design-template.md`,
  `test-plan-template.md`, `Makefile.node.template` (other stacks: `/regent:init` generates the Makefile
  ad hoc with the same set of targets), `project-settings.json.template` (Regent declared in the
  project's `.claude/settings.json`).
- **`ai/docs/` files** (`templates/docs/`): `technology`, `architecture`, `naming`, `code-style`,
  `git-workflow`, `di-patterns`, `testing-patterns`, `exception-patterns`, `logging-patterns`,
  `frontend-patterns` (when the project has a frontend), `glossary` (domain glossary — when the project has
  its own vocabulary) — filled in by `/regent:init` with specifics detected in the project.

## Observability (optional)

If the project maintains dashboards and alerts described in `ai/docs/observability/`, the framework
makes sure that **a change of a logged `action` does not drift apart from the dashboard**:

- `/regent:logging` (Step 4.5) and `regent:logging-engineer` flag a change of `action`/`type`/`module`.
- `/regent:verify` (Stage 7) runs the conditional checklist from `observability/maintenance.md`.

The framework **does not build** dashboards — it only forces reflection. No `observability/` → steps N/A.

## Conventions

- **Commits:** the framework requires **one line, no body** (`context/sdd.md` → Commit); git-guard blocks AI
  attribution, `git add .` / `-A` / `commit -a`, `--no-verify` and force pushes. The format is the project's, set in
  `ai/docs/conventions/git-workflow.md` — e.g. `<type>: (<KEY>) <description>`, max 100 characters. Keep the change's
  `Ticket` key in the squash subject (any position, as a whole word): with the commit hashes in tasks.md, it is how
  `sdd-check stale` recognizes work from the SDD cycle.
- **Logs:** the framework fixes only the log levels (`debug`→`fatal`) and the rules: zero PII/secrets, only entity
  IDs in `context`. Log types, the `action` format and where logging is allowed come from the project's
  `logging-patterns.md`.
- **Specifications:** delta (not the full state); every AC testable; INVARIANTS mandatory for refactors.
- **`ai/` in the repo (TRACKED mode, the default for a team):** the whole `ai/` (docs, specs, changes,
  archive, wiki) is tracked in the product repo and goes into the MR together with code and tests; every
  cycle step commits what it writes. REQ/AC numbers are local and do not go into the code.

### Using Regent alone in a team repo

When the team does not use Regent, `/regent:init` asks once and picks **LOCAL mode**: `/ai/` and
`/.claude/regent.conf` go to `.git/info/exclude` (not `.gitignore`), and the repo shows no trace of the framework — no
`.claude/settings.json`, no `Makefile`, no commit under `ai/`; apply commits code and tests only, in the
project's own commit and branch format. The mode is one test, `git check-ignore -q --no-index ai/`
(details: [`docs/workflow.md`](docs/workflow.md)). Known limits: the state exists on one disk only; an
untracked `ai/` does not appear in a new `git worktree` (hooks treat it as a non-SDD project); `ai/specs/`
drifts from code that others change without deltas.

### Project settings: `.claude/regent.conf`

Each project keeps its Regent settings in `.claude/regent.conf` — next to its `.claude/settings.json`, `key=value`
lines, `#` comments, written by `/regent:init` (it asks for the directory and the language) and committed with
`ai/docs/` in TRACKED mode:

```
# Regent project settings
dir=.ai
language=pl
version=2.0.0
board_ticket_url=https://trello.com/c/{id}
```

**Plugin options are the defaults, the project file overrides them.** A key the file does not set comes from your
plugin options (`/plugin` → regent → Configure), else the built-in default; a `REGENT_*` variable wins over both:

| Key | Plugin option (your default) | `.claude/regent.conf` (the project) |
|-----|------------------------------|-------------------------------------|
| `dir` — the SDD directory | `sdd_dir`, default `ai` | ✓ (`/regent:init` always writes it) |
| `language` — the artifact language | `language`, default `en` | ✓ (`/regent:init` always writes it) |
| `board_ticket_url`, `board_commit_url`, `board_idle`, `board_branches`, `board_overlap` | ✓ | ✓ overrides |
| `usage_md` | ✓ | only `off` — a project never turns a per-person work record on |
| `boards_dir`, `board_editor`, `dashboard`, `pricing_fetch` | ✓ | — personal, never read from the project |
| `version`, `protect_default_branch` | — | ✓ the project's own |

- **`dir`** — where `docs/`, `specs/`, `changes/` and `wiki/` live: a path relative to the project root, any name
  and depth (`ai`, `.ai`, `docs/sdd`). Every `ai/` in this documentation, in the skills and in the templates means
  this directory: the session hook tells the model `SDD directory: <dir>/` when it is not `ai`, and the scripts
  and hooks resolve it themselves (`REGENT_SDD_DIR` overrides it, e.g. per project with direnv). Moving it later:
  `git mv ai <dir>` (LOCAL: `mv` and the `info/exclude` line), then set `dir=`.
- **`language`** — the artifact language: the prose of `ai/docs/`, proposals, specs, design, tasks,
  verification and wiki (`pl`, `pt-BR`; `REGENT_LANGUAGE` overrides it). Structural tokens (headings, REQ/AC/T ids,
  field names, Status and Verdict values) stay English because the scripts parse them
  (list: [`docs/sdd-check.md`](docs/sdd-check.md)); code stays English, commit messages and code comments follow
  the project's conventions. Changing the language later = editing the file; existing artifacts are not
  translated.
- **Links of the board** — Jira in one project, Trello in another: `board_ticket_url` in each project's file;
  commit links follow each project's `origin` (GitHub or GitLab) by themselves
  ([`docs/dashboard.md`](docs/dashboard.md)).
- **`version`**, **`protect_default_branch`** — [`docs/sdd-check.md`](docs/sdd-check.md).

A repo that ignores the whole `.claude/` would keep the settings from the team: `/regent:init` says so and offers
`.claude/*` + `!/.claude/regent.conf` in the project `.gitignore`.

## Data security

The repo holds only the plugin and its documentation — no data from `~/.claude` (history,
transcripts, sessions).

- Before pushing check `git status` — `git add` only with a list of specific files.
- Never commit secrets or real logs/payloads.
- `/regent:archive` writes `usage.md` (per-change tokens, runs and cost) only when opted in (the plugin option `usage_md`, or `REGENT_USAGE_MD=1`);
  in TRACKED mode the committed file leaves out active time and run start times, because with the commit author
  they would be a per-person work record. LOCAL mode never commits it. The local board keeps the full measurement.
- In an SDD project the plugin's hooks rebuild a local HTML board in the background and, once a day at session
  start, download Anthropic's public pricing page (`curl`, for the cost estimates). The plugin option `pricing_fetch`
  off or `REGENT_PRICING_FETCH=0` stops the download; `dashboard` off or `REGENT_DASHBOARD=0` stops both
  ([`docs/dashboard.md`](docs/dashboard.md)).
- `/regent:wiki ingest` shows the raw source (notes, emails, transcripts) before saving it to the immutable
  `ai/wiki/raw/` and asks the user to confirm that personal and confidential data was removed — in TRACKED mode
  that file is committed to the product repo.

## Repo structure

The whole repo ships to every user's plugin cache. The plugin runs only `.claude-plugin/`, `hooks/`, `context/`,
`agents/`, `skills/`, `templates/`, `bin/` and `scripts/` (minus the maintainer tools below); everything else is documentation
or maintainer-only — marked *(maintainer)*.

```
regent/
├── .claude-plugin/        # plugin.json (manifest), marketplace.json (GitHub or local marketplace)
├── context/               # role.md (partner role), sdd.md (SDD rules), sdd-map.md (map of skills and agents), subagent.md (subagent contract)
├── agents/                # 9 subagents (each with a model: field)
│   ├── architect.md              (opus)
│   ├── spec-writer.md            (sonnet)
│   ├── backend-dev.md            (sonnet)
│   ├── frontend-dev.md           (sonnet)
│   ├── code-reviewer.md          (opus)
│   ├── qa-engineer.md            (sonnet)
│   ├── dba.md                    (sonnet)
│   ├── security-auditor.md       (opus)
│   └── logging-engineer.md       (sonnet)
├── skills/                # 19 skills (/regent:propose, /regent:apply, ..., /regent:archive)
├── templates/             # Change artifact templates, Makefile, dashboard.html + dashboard-*.js (the board page)
│   └── docs/              # ai/docs/ file templates (filled in by /regent:init)
├── hooks/                 # hooks.json — the plugin's hooks (scripts under scripts/hooks/)
├── bin/                   # regent-sdd-check — sdd-check.sh as a command (the plugin's bin/ is on the Bash tool's PATH)
├── scripts/               # sdd-check.sh (artifact validation), dashboard.sh (HTML board), usage.sh (usage per change), pricing-fetch.sh, statusline.sh, session-tokens.sh, hooks/, lib/;
│                          #   (maintainer) framework-lint.sh, eval-score.sh, eval-ab.sh
│   └── tests/             # (maintainer) script tests, run by make check
├── evals/                 # (maintainer) skill eval sets (claude plugin eval, notes-app test project)
├── docs/                  # Framework documentation (docs/plans/: (maintainer) design plans)
├── .claude/               # (maintainer) rules for working on this repo (not part of the plugin)
└── README.md · CONTRIBUTING.md · CHANGELOG.md · Makefile (installation from a clone; (maintainer) releases, make check)
```

`context/` is injected by the plugin's hooks (the plugin does not load `CLAUDE.md`) only in projects with `ai/docs/`:
the main session gets `role.md`, `sdd.md`, `sdd-map.md` and `subagent.md`; a `regent:` subagent gets `subagent.md` only
(its contract, the spec-as-contract rule, the `make` contract and a pointer to the language rule); built-in and other
plugins' subagents get nothing, and outside an SDD project nothing is injected at all. Each file
goes through a separate hook, because Claude Code truncates a single hook's output to 10,000 characters; the lint
enforces a 9000-byte limit per file.

The cycle assumes an interactive session — a person answers every approval gate, and the `git-guard` hook (staging
everything, `--no-verify`, AI attribution, `--force` pushes, any force push or — unless `.claude/regent.conf` sets
`protect_default_branch=off` — any push to the default branch) catches drift, not intent;
the evals ([`docs/evals.md`](docs/evals.md)) and autopilot ([`docs/autopilot.md`](docs/autopilot.md)), which answers the
gates by fixed rules and ends at an MR for a person, are the only headless uses.

## Extended documentation

- [`docs/getting-started.md`](docs/getting-started.md) — first run step by step
- [`docs/install.md`](docs/install.md) — install variants, team setup, versions and updates, migration
- [`docs/troubleshooting.md`](docs/troubleshooting.md) — symptom → cause → fix
- [`docs/workflow.md`](docs/workflow.md) — the full SDD cycle + shortcuts
- [`docs/autopilot.md`](docs/autopilot.md) — autopilot: the SDD cycle run unattended from a task board up to an open MR
- [`docs/writing-docs.md`](docs/writing-docs.md) — how to write and maintain `ai/docs/` (structure, logging, observability)
- [`CONTRIBUTING.md`](CONTRIBUTING.md) — how to add a skill/agent/template
- [`docs/`](docs/README.md) — index of all documentation (incl. `statusline.md` — statusline configuration)

## Author

Regent is created and maintained by **Daniel Drzazga** — [github.com/DanielDrzazga](https://github.com/DanielDrzazga).
Questions, ideas and bug reports: [GitHub Issues](https://github.com/DanielDrzazga/regent/issues).
If Regent helps your team, a star on the repo is appreciated.

## License

[Apache License 2.0](LICENSE) — free for personal and commercial use. Keep the [`NOTICE`](NOTICE) file
(author attribution) in redistributions and derivative works. To cite Regent: [`CITATION.cff`](CITATION.cff).
