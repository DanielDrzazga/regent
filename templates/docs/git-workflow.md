# Git Workflow

> Fill in based on the git history and configuration detected by `/regent:init`.

## Branching

| Element | Value |
|---------|-------|
| Model | [trunk-based / gitflow] |
| Main branch | [main / master] |
| Branch format | [e.g. `<type>/<KEY>-<short-description>`] |

Examples: [e.g. `feat/PROJ-123-user-registration`, `fix/PROJ-124-duplicate-email`]

TRACKED mode only: the SDD change branch `<type>/{name}` (`{name}` = the change in `ai/changes/`) is also
allowed when the format above does not fit it. LOCAL mode: only the format above.

## Commits

**Format:** [e.g. Conventional Commits: `<type>: (<KEY>) <description, imperative>`]

**Language:** [language of commit messages and MR descriptions in the git history — e.g. English]

**Limits:** **one line — no body** (`context/sdd.md` → Commit); [e.g. max 100 characters]. A long description = commit too big → split it.

| Type | Usage |
|------|-------|
| [e.g. feat / fix / refactor / test / chore / docs / perf] | [e.g. new functionality / bug fix / …] |

Example: [e.g. `feat: (PROJ-123) add global error handling middleware`]

## Rules

- Atomic commits — 1 commit = 1 logical change.
- Commit message: **one line, no body**.
- **NEVER** `git add .` / `git add -A` — always specific files.
- **NEVER** commit without passing tests; **NEVER** `--no-verify`.
- `git push` only on explicit request.
- [e.g. Ticket key in every commit]; **no key → omit `(<KEY>)`**: `<type>: <description>`.
- TRACKED mode only — the framework's bookkeeping commits touch only `ai/` and carry no key:
  `docs: initialize sdd docs`, `docs: propose {name}`, `docs: check off T-NN in tasks.md`,
  `docs: record verification of {name}`, `chore: archive {name}` and the other `docs:` commits of `ai/changes/`.
  LOCAL mode has none — every commit follows this file.

## Pull Requests / Merge

- [Strategy — e.g. squash / merge commit]
- [Required review / CI green before merge]
- TRACKED mode (`ai/` tracked in the repo) — `ai/changes/{name}/` is part of the MR, and the MR description
  from `/regent:verify` Stage 9 makes review easier in the MR UI. The reviewer reads the plan first
  (is it good), then the code (does it implement the plan).
- `/regent:archive` on the change branch **before the merge**, after `/regent:verify` PASS — never on the default
  branch. TRACKED: its commit is the last commit of the MR, so `ai/specs/` reaches the default branch together with
  the code it describes. LOCAL: no commit — archive is the last step before the MR is opened or merged.
- The squash commit subject contains the ticket key ([e.g. `feat: (KEY) …`]) — by it `sdd-check stale`
  recognizes work from the SDD cycle.
