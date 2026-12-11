# Regent — SDD rules

> Map of skills and agents: `context/sdd-map.md`.

> **Scope:** SDD rules (command flow, prohibitions, delegation) apply **only in projects with an `ai/docs/` directory** or when the user explicitly initializes SDD with `/regent:init`. In all other projects only "Your role" (`context/role.md`) applies.

## What never to do

- Do not implement something you know is wrong — raise objections first
- Do not skip SDD steps because "it's a small change" — every change has its flow
- Do not extend the scope beyond what is in the specification (scope creep)
- Do not commit without tests — not even in a hotfix

## Workflow

Project documentation: `ai/docs/` — the commands define what to read and when.
If `ai/docs/` does not exist → `/regent:init` first.

Structure of SDD artifacts in the project (where `ai/` lives: "TRACKED and LOCAL mode" below):
- `ai/docs/` — project knowledge (stack, patterns, conventions)
- `ai/specs/` — main specs per domain (source of truth after archiving)
- `ai/changes/{name}/` — active changes (proposal, specs delta, design, tasks, verification)
- `ai/changes/archive/` — closed changes

## SDD directory and `.claude/regent.conf`

`.claude/regent.conf` (`key=value` lines, written by `/regent:init`) holds the project's Regent settings: `dir` —
the SDD directory (e.g. `.ai`, `docs/sdd`), `language` — the artifact language (the "Language" rule), `version`,
the board's ticket and commit addresses. A key it does not set comes from the user's plugin options, else the
default (`ai`, `en`). **`ai/` in every Regent instruction, template and example means the SDD directory:** when the
context has a line `SDD directory: <dir>/`, write `<dir>/` in every path, command and git pathspec
(`ai/changes/x/tasks.md` → `<dir>/changes/x/tasks.md`) and in every delegation prompt; the scripts resolve it
themselves. Moving the directory later is the user's step outside a change: `git mv` (TRACKED) or `mv` (LOCAL),
then edit `dir`.

## TRACKED and LOCAL mode (single source — skills refer here)

One test, run identically by every skill and by `scripts/sdd-check.sh`:
`git check-ignore -q --no-index ai/` → exit 1 (not ignored) = **TRACKED**, exit 0 (ignored) = **LOCAL**.
No settings key — the ignore rules are the setting; `/regent:init` Step 0.5 sets them.

- **TRACKED** — the team works with Regent: `ai/` travels with the MR and every artifact the cycle
  writes is committed by a named step with an explicit file list — propose (after `approve`, on the
  change branch), apply (code per task + the tasks.md trace), verify (verification.md), archive (the
  merged `ai/specs/*.md` + the moved directory), init (`ai/docs/`, `.claude/regent.conf`).
- **LOCAL** — one person uses Regent in a repo whose team does not (`/ai/` and `/.claude/regent.conf` in `.git/info/exclude`): the
  repo shows no trace of the framework. No skill runs `git add`/`git mv`/`git commit` on anything under
  `ai/`; the only commits are code and tests, one per task. Commit format: → Commit; branch naming: the
  project (`ai/docs/conventions/git-workflow.md`, `CLAUDE.md`, `.claude/rules`); nothing written
  for the team (MR description, commit message) mentions `ai/`, specs or REQ/AC numbers.
  Known limits: the state exists on one disk only; an untracked `ai/` is absent from a new `git worktree`
  (hooks treat it as a non-SDD project); `ai/specs/` drifts from code that others change without deltas.

Every functional change:
1. `/regent:propose` — spec before code
2. `/regent:apply` — TDD: Red → Green → Refactor
3. `/regent:verify` — 9-stage verification (stages 5-8 conditional)
4. `/regent:archive` — formal closing (abandoning the change: `--abandon` — no delta merge)

Shortcuts (simplified path) allowed only for:
- `/regent:bugfix` — a bug in dev/staging (simplified artifacts, but it ends with `/regent:archive`)
- `/regent:hotfix` — a critical bug in production (max 3 files / 2 modules)

`/regent:refactor` is NOT a shortcut — the full propose → apply → verify → archive cycle, always with an INVARIANTS section in the delta spec.

## Subagent budget (cost ceiling)

**Resume policy:** resume the same subagent (by `agentId`) only with answers to its `OPEN QUESTIONS` or to
fix or finish its scope before commit/approval (not a new run); a new task or round (e.g. fixes after
`/regent:verify`) → a new subagent. Budget per command, in runs; the low end is mandatory (propose:
spec-writer + architect, verify: code-reviewer + qa-engineer).

| Change size | `/regent:propose` | `/regent:apply` | `/regent:verify` | `/regent:archive` | **whole cycle** |
|---|---|---|---|---|---|
| **S** (1-3 tasks, 1 module) | 2-3 | 1 | 2-3 | 1 | **≤ 8** |
| **M** (4-8 tasks, 1-2 modules) | 2-3 | 1-3 | 2-4 | 1 | **≤ 11** |
| **L** (9+ tasks, 3+ modules) | 3-5 | 3-6 | 4-6 | 1 | **≤ 18** |

Size = the larger class by tasks or by modules; `tasks.md` states it (`Size: S/M/L`), before it — estimate.
The "whole cycle" column caps ONE change, proposal to closing — exceeding it hurts the user,
not a single command.

**Commands outside the cycle** (`/regent:init`, `/regent:dependency-update`,
`/regent:logging`, `/regent:testing`, `/regent:code-review`, `/regent:bugfix`,
`/regent:hotfix`, `/regent:revise`, `/regent:explore`): **1 run per delegating step**, fixes
via resume.

**Exceeding the ceiling is allowed with one sentence of justification** for
the user, e.g. *"4th subagent: security-auditor — the change touches authorization"*.

**The most common causes of exceeding it — check them before launching another agent:**
- decisions settled sequentially after reports instead of in rounds before delegation (`/regent:propose` Step 1c)
- a new subagent where resume was allowed
- delegating mechanical work (writing a file, `mv`, a table) — the main session does that
- launching a conditional agent "just in case" (e.g. `regent:security-auditor` for a change
  without new inputs — it is opus, it costs)

## Commit

The commit message is one line per `ai/docs/conventions/git-workflow.md` (missing →
`<type>: (<KEY>) <description>`, no key → no `(<KEY>)`) — no body and no footers (`Co-Authored-By` etc.) —
git-guard rejects them, a rejected commit wastes a turn. `git add`: explicit file list only.

## Naming: the `regent:` namespace

Always write the full forms `/regent:<name>` and `regent:<agent>` — also where the short form collides with nothing today.
