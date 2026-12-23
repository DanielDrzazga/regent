---
description: SDD project initialization — fill ai/docs/ (stack, patterns, conventions) + Makefile
disable-model-invocation: true
argument-hint: '[--detect | --manual] [--model opus]'
allowed-tools: Agent, Read, Write, Edit, Grep, Glob, AskUserQuestion, SendMessage, Bash(cat:*), Bash(ls:*), Bash(find:*), Bash(grep:*), Bash(head:*), Bash(git log:*), Bash(git ls-files:*), Bash(git check-ignore:*), Bash(git rev-parse:*), Bash(git add:*), Bash(git commit:*), Bash(rm -f ai/docs/.draft)
---

# /regent:init — SDD project initialization

**Language:** talk to the user in their language; code, identifiers, reports and delegation prompts are English; the prose of `ai/docs/` is in the artifact language from Step 0.5 (headings, field names and IDs stay English).

**Goal:** Set up the project to work with the SDD Framework — fill `ai/docs/` based on the existing code or an interview.

> Not to be confused with the built-in Claude Code `/init` (generates `CLAUDE.md`) — this command fills `ai/docs/`.

```
/regent:init [--detect | --manual] [--model opus]

Example:
/regent:init --detect        (auto-scan the repo)
/regent:init --manual        (interactive interview)
/regent:init                 (default: --detect)
/regent:init --model opus    (a critical repo: the scan on Opus)
```

---

## Agent (delegation — REQUIRED)

Delegate scanning the repo and preparing the `ai/docs/` content to the `regent:architect` subagent
(Agent tool) **with `model: sonnet`** — the call's model overrides the agent's default. Describing a stack,
patterns and conventions that are in the code is reading and writing, not deep design, and `init` runs
once per repo across many repos. `--model opus` → pass `model: opus` instead, for a repo the team
marks as critical. Do not do it "in place" in the main session.

**Contract:** `regent:architect` **writes the `ai/docs/` files itself** — the prompt names the paths —
and reports only the paths with one sentence each. **Before the first delegation** the main session writes the
marker `ai/docs/.draft` (`${CLAUDE_PLUGIN_ROOT}/skills/init/drafts.md` — read it now); until it is removed,
`ai/docs/` is not accepted. The main session presents the results (Step 4) and,
in TRACKED mode, writes the `Makefile` and `.claude/settings.json` and commits after approval. On `no` the main session removes the
`ai/docs/` files the report lists. The interview in `--manual` mode is run by the main session, which
passes the answers in the prompt.

---

## Step 0: Check whether ai/docs/ already exists

```
If ai/docs/.draft exists (an init interrupted before acceptance):
  → ask: review now / discard — procedure in drafts.md (discard keeps docs accepted before)
Else if ai/docs/stack/technology.md exists and is not empty:
  → "Project already initialized. Use /regent:revise to update ai/docs/."
  → STOP (unless the user confirms reinitialization)
```

---

## Step 0.5: SDD directory, artifact language, TRACKED or LOCAL

Read `${CLAUDE_PLUGIN_ROOT}/skills/init/settings.md` now and follow it: the SDD directory and the artifact
language (written to `.claude/regent.conf`), then TRACKED or LOCAL. From here on every `ai/` is `<dir>/`.

LOCAL skips Step 3 (no `Makefile` — the `make` contract in `context/subagent.md` covers native commands) and
the tracked part of Step 3.6 (no project `.claude/settings.json`; only the local attribution offer).

---

## Step 1: Detect existing files (--detect)

Delegate to the `regent:architect` subagent — it scans the repo and in its report also proposes 3 small (S)
candidates for the first change: TODO/FIXME/HACK, modules without tests, swallowed exceptions:

```bash
# Package manager & dependencies
cat package.json 2>/dev/null || cat requirements.txt 2>/dev/null || cat go.mod 2>/dev/null || cat Cargo.toml 2>/dev/null

# TypeScript config
cat tsconfig.json 2>/dev/null

# Linter / Formatter
cat .eslintrc* 2>/dev/null || cat .prettierrc* 2>/dev/null

# Docker
cat Dockerfile 2>/dev/null || cat docker-compose.yml 2>/dev/null

# Existing structure
find src/ -type f \( -name "*.ts" -o -name "*.js" -o -name "*.py" \) 2>/dev/null | head -50

# Frontend? (UI deps in package.json, bundler config, component files, monorepo workspaces)
grep -E '"(react|vue|svelte|@angular/core|solid-js)"' package.json 2>/dev/null
ls index.html vite.config.* next.config.* nuxt.config.* astro.config.* 2>/dev/null
find src apps packages -maxdepth 4 \( -name "*.tsx" -o -name "*.vue" -o -name "*.svelte" \) 2>/dev/null | head -10

# CI/CD / deployment? (pipeline, containerization)
ls .github/workflows/ .gitlab-ci.yml Jenkinsfile .circleci/ 2>/dev/null

# Git history (last 20 commits for context)
git log --oneline -20 2>/dev/null

# Existing tests
find . \( -name "*.test.*" -o -name "*.spec.*" \) 2>/dev/null | head -20

# Candidates for the first change (onboarding)
grep -rnE "TODO|FIXME|HACK" src/ 2>/dev/null | head -20
```

### Detected elements:

| Element | Source | Target |
|---------|--------|--------|
| Runtime & language | package.json, tsconfig | `stack/technology.md` |
| Framework | dependencies | `stack/technology.md` |
| Architecture | folder structure, imports | `patterns/architecture.md` |
| Reference implementations | instances of key patterns in the code (consumer, event+handler, repo) | `patterns/architecture.md` (Reference Implementations section) |
| Naming | existing files, code | `conventions/naming.md` |
| Code style | eslint, prettier config | `conventions/code-style.md` |
| Git workflow | git log, branches | `conventions/git-workflow.md` |
| Testing | test files, jest config | `patterns/testing-patterns.md` |
| DI patterns | imports, constructors | `patterns/di-patterns.md` |
| Logging | logger imports (pino/winston/CustomLoggerService), LoggerModule | `patterns/logging-patterns.md` |
| Frontend | UI deps, bundler config, `*.tsx/*.vue/*.svelte` files, workspaces, UI test tool | `stack/technology.md` (Frontend section) + `patterns/frontend-patterns.md` |

---

## Step 1-alt: Interview (--manual)

If `--manual` or the repo is empty:

Ask the rounds from `${CLAUDE_PLUGIN_ROOT}/skills/init/interview.md` (read it once now): Stack (+ a frontend
follow-up when there is one), Architecture, Conventions.

**The interview is run by the MAIN SESSION — wait for the user's answers after each round,
then pass the full set of answers to the `regent:architect` subagent.**

---

## Step 2: Generate ai/docs/

Based on detection or the interview, fill in:

### REQUIRED (always generated):
1. `ai/docs/stack/technology.md` — technology stack
2. `ai/docs/patterns/architecture.md` — architectural patterns
   (including the **Reference Implementations** section: for each pattern from the Key Patterns table
   the architect points to 1-2 real, exemplary implementations in the code — full paths from `src/`
   + 1 sentence. This lets later commands read the indicated file instead of scanning `src/`.
   The **Non-negotiable principles** section: only rules already enforced — linter rules, CI gates,
   ADRs; nothing like that detected → remove the section.)
3. `ai/docs/conventions/naming.md` — naming conventions
4. `ai/docs/conventions/code-style.md` — code style
5. `ai/docs/conventions/git-workflow.md` — git workflow

### OPTIONAL (generated if detected):
6. `ai/docs/patterns/di-patterns.md` — DI patterns
7. `ai/docs/patterns/testing-patterns.md` — testing patterns
8. `ai/docs/patterns/exception-patterns.md` — exception handling
9. `ai/docs/patterns/logging-patterns.md` — logging pattern (source of truth for `/regent:logging`)
10. `ai/docs/patterns/frontend-patterns.md` — frontend patterns (source of truth for `regent:frontend-dev`;
    generated ONLY when a frontend was detected; then also fill the Frontend section in technology.md —
    in backend-only projects remove that section)
11. `ai/docs/domain/glossary.md` — glossary of the domain language (terms, relations, resolved
    ambiguities). Generate it when **real domain vocabulary** emerges from module/entity names in `src/`
    (min. 3 terms whose meaning cannot be guessed from the name alone),
    or when the user provided it in the interview. In a purely technical project (library, CLI,
    tool) skip it — **an empty glossary does more harm than none**: it costs context
    on every read and invites dumping implementation decisions there.

**Fill from the templates** in `${CLAUDE_PLUGIN_ROOT}/templates/docs/` (one template = one `ai/docs/` file) — replace placeholders with detected values, do not copy placeholders.
`[e.g. …]` is an example, never a default: a section with no evidence in the codebase (and no answer in the interview) is removed, not left as an example.

> ❗ `logging-patterns.md`: do NOT scaffold logger code (that is the scope of `/regent:logging`, not `/regent:init`).
> Logger detected → describe its path and API in the template. NOT detected → generate the file
> with the status "to be implemented", so `/regent:logging` knows there is no standard.

### NOT generated by /regent:init (optional, authored):
- `ai/docs/observability/` (dashboards and alerts, `maintenance.md`) — too environment-specific
  (index patterns, Slack webhooks). Created manually when needed. If it exists,
  `logging-patterns.md` should link to it ("Synchronization with observability" section).

---

## Step 3: Generate the Makefile

LOCAL mode (Step 0.5) → skip this step. Based on the detected stack, copy and fill the matching template:

| Stack | Template |
|---|---|
| Node.js / TypeScript | `${CLAUDE_PLUGIN_ROOT}/templates/Makefile.node.template` |
| Other stack (Python, Go, Rust, …) | no template → generate the Makefile manually with the same set of targets: `install`, `lint`, `type-check`, `format`, `test`, `test-unit`, `test-integration`, `test-coverage`, `check`, `build`, `deps-outdated`, `deps-audit` (and `smoke`, `smoke-ready` under the conditions below) — using the detected stack's tools (e.g. `pytest`, `ruff`, `go test`, `cargo test`) |

The Makefile targets are the **framework contract** — the commands (`/regent:apply`, `/regent:verify`, `/regent:commit`,
`/regent:dependency-update`) call `make …`, not the raw stack tools.

Replace in the template:
- `PKG_MANAGER` — the detected package manager (`npm` / `pnpm` / `yarn`)
- Database section — uncomment the block matching the detected ORM (Prisma / TypeORM / other)
- Frontend section — uncomment the `test-component` target when a frontend was detected
- Smoke check section — see below

**The smoke check** (`smoke`, `smoke-ready`; optional, the template has a commented example). `/regent:verify` Stage 8 runs
`make smoke` to see the change work in the running application; without it an unattended verify often cannot.
Offer it only when the project has a UI, an HTTP endpoint or a CLI **and** the repo itself shows how to start it (a start
script, a port, a health route or a main page). The contract, for any stack:
- `smoke` starts what it needs, walks the main path, stops everything it started — on a failure too — and exits non-zero when
  the path does not work;
- `smoke-ready` starts nothing: it exits non-zero with one line naming what this host lacks (a tool, a database). A `smoke`
  that listens on a port checks here that it may: the port can be taken, or refused by a sandbox.
- A database: what the project already has for its tests (an in-memory or file database, a local service, the one CI
  provides). None → `smoke-ready` says so. Never add a service or a dependency for this.

Run `make smoke` once after writing it (after the approval in Step 4). It fails, or the start command is a guess → leave the
section commented out and say in the report what is missing. Never write a target that cannot run.

Save as `Makefile` in the project root directory.

If a `Makefile` already exists → do NOT overwrite: propose the missing targets as a diff to append.

---

## Step 3.5: Git guardrails in the project

The rules "`git add` only with a list of files" and "no `--no-verify`" live in the prompts, and they are enforced
deterministically by the `scripts/hooks/git-guard.sh` hook, **registered by the plugin** (`hooks/hooks.json`):
it blocks `git add .` / `-A` / `--all` / `-u`, `git commit -a`, `--no-verify` and `-c core.hooksPath`
as well as AI attribution in commit and PR text (`Co-Authored-By` with Claude, "Generated with Claude…"),
and tells the agent what to do instead. It works in every project with `ai/docs/`, so from the moment files are written in Step 4 it protects
this project too — with no entry in its `.claude/settings*.json` and without asking for consent.

## Step 3.6: Regent as the project's team harness

LOCAL mode (Step 0.5) → only **"LOCAL: attribution"** at the end of this step. The project declares Regent in its committed `.claude/settings.json`, so every teammate who trusts the
repo folder is offered the marketplace and the plugin — the harness travels with the repo, not with one
machine. Source: `${CLAUDE_PLUGIN_ROOT}/templates/project-settings.json.template`.

Prepare a deep merge of the template into `.claude/settings.json` (create the file when missing):
- the `extraKnownMarketplaces.regent` and `enabledPlugins["regent@regent"]` keys come from the template;
- `attribution` (no AI attribution — git-guard rejects it) comes from the template when the file has none;
  an existing `attribution` that allows attribution → show it and ask;
- `permissions.ask` / `permissions.deny` from the template are added to the existing lists (no duplicates);
- every other key and entry of the existing file stays as it is;
- an existing `regent` entry with a different source → show both and ask which one stays.

Write it in Step 4, together with `ai/docs/`, after approval. The entry goes to `.claude/settings.json`
(tracked), never to `.claude/settings.local.json` (personal, ignored).

**LOCAL: attribution.** Nothing is committed, so git-guard's ban on AI attribution needs a personal setting.
Ask once (`AskUserQuestion`, default **yes**): *"Write `attribution` (no AI attribution in commits and PRs)
to `.claude/settings.local.json`?"*
- **yes** → in Step 4, after approval:
  - merge `"attribution": { "commit": "", "pr": "", "sessionUrl": false }` into `.claude/settings.local.json`
    (create it when missing; never overwrite other keys). An existing `attribution` that allows attribution →
    show it and ask, the same rule as for the tracked template;
  - `git check-ignore -q .claude/settings.local.json` exit 1 (not ignored) → append `/.claude/settings.local.json`
    with `Edit` to the file `git rev-parse --git-path info/exclude` prints (the same file as `/ai/`; never
    `.gitignore`). Exit 0 → already ignored, add nothing.
- **no** → print the manual step: *"Set `"attribution": { "commit": "", "pr": "", "sessionUrl": false }` in
  `~/.claude/settings.json` or the untracked `.claude/settings.local.json` — otherwise git-guard rejects
  commits with AI attribution."*

Nothing else is written under `.claude/` in LOCAL mode.

## Step 4: Presentation and approval

```markdown
## SDD initialization — Results

### Filled files:
✅ ai/docs/stack/technology.md
✅ ai/docs/patterns/architecture.md
✅ ai/docs/conventions/naming.md
✅ ai/docs/conventions/code-style.md
✅ ai/docs/conventions/git-workflow.md
⬜ ai/docs/patterns/di-patterns.md (optional — not detected)
✅ ai/docs/patterns/testing-patterns.md
⬜ ai/docs/patterns/exception-patterns.md (optional — not detected)
⬜ ai/docs/domain/glossary.md (optional — no domain vocabulary)
✅ ai/docs/patterns/logging-patterns.md (detected: nestjs-pino)
⬜ ai/docs/patterns/frontend-patterns.md (optional — no frontend detected)
✅ Makefile (Node.js, pnpm, Prisma)                     (LOCAL: not written)
⬜ make smoke (offered: starts `node dist/server.js`, asks /health / not offered: {what is missing})
✅ git-guard — plugin hook active (project has ai/docs/)
✅ .claude/settings.json — Regent declared for the team (created / merged / already present)   (LOCAL: not written)
✅ .claude/settings.local.json — attribution (LOCAL only: written + excluded / declined → manual step shown)
✅ Mode: TRACKED — ai/docs/ committed after approval
   (or: LOCAL — /ai/ in .git/info/exclude, nothing about Regent is committed)

### Summary:
- Runtime: Node.js 20 + TypeScript 5.3
- Framework: NestJS 10
- Database: PostgreSQL 16
- Architecture: Modular Monolith, 4 layers

### Candidates for the first change (to practice the cycle):
| # | Candidate | Source | Size | Command |
|---|-----------|--------|------|---------|
| 1 | [e.g. email validation in registration] | [TODO in src/…:42] | S | `/regent:propose …` |
| 2 | [e.g. module without tests] | [no tests in src/…] | S | `/regent:testing …` |
| 3 | [e.g. swallowed exception] | [empty catch in src/…:88] | S | `/regent:bugfix …` |

Do you approve? (yes/no/revise [file])
```

**Wait for approval.** The `ai/docs/` files are already written by `regent:architect`. After `yes`:
- **Both modes, first of all** → `rm -f ai/docs/.draft` (drafts.md).
- **Both modes** → record the plugin version that initialised the project: read `version` from
  `${CLAUDE_PLUGIN_ROOT}/.claude-plugin/plugin.json` and set `version=<version>` in `.claude/regent.conf` (Step 0.5;
  `/regent:status` compares it with the running plugin).
- **TRACKED** → the main session writes the `Makefile` and the merged `.claude/settings.json` (Step 3.6), then
  commits on the current branch (when the project's rules forbid commits on the default branch, create a
  branch by its convention first) with an explicit list — `.claude/regent.conf`, each `ai/docs/` file, plus `Makefile`,
  `.claude/settings.json` and `.gitignore` when this run created or changed them:
  `git add .claude/regent.conf ai/docs/<file>… [Makefile] [.claude/settings.json] [.gitignore] && git commit -m "docs: initialize sdd docs" -- .claude/regent.conf ai/docs/<file>… [Makefile] [.claude/settings.json] [.gitignore]`.
  The approval covers this commit.
- **LOCAL** → only the attribution the user accepted in Step 3.6 (`.claude/settings.local.json` + its exclude
  line); no commit.

`no` → the main session removes the `ai/docs/` files the report lists as created, the marker (drafts.md) and a `.claude/regent.conf` this run created. `revise [file]` → continue
the same subagent with the corrections; it edits the file itself.

---

## IMPORTANT Rules

✅ **ALWAYS:**
- Scan the repo BEFORE generating
- Mark what was detected automatically and what needs verification
- Uncertain values → ask the user
- Existing, filled file → confirmation before overwriting

---

## Next steps after /regent:init

```
→ /regent:propose "first change"
→ /regent:status (status overview)
```
