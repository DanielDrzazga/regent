# SDD Workflow

The framework is built on one repeatable cycle for every functional change and on
a few controlled shortcuts for special cases.

## Full cycle

```mermaid
flowchart TD
  I[/regent:init/] -->|ai/docs ready| P[/regent:propose/]
  P -->|proposal + specs + design + tasks| A[/regent:apply/]
  A -->|TDD + atomic commits| V[/regent:verify/]
  V -->|PASS| Ar[/regent:archive/]
  V -->|FAIL| A
  Ar -->|delta → ai/specs, on the change branch| M[MR merge]
  M --> P
```

### 1. `/regent:propose` — spec before code

Creates `ai/changes/{name}/`:

- `proposal.md` — problem, solution, expected outcome, scope, impact and the
  `Decisions and assumptions` log (Challenge resolutions, agent assumptions, later AMENDs).
- `specs/{domain}.md` — **delta**: `ADDED` / `MODIFIED` / `REMOVED` / `INVARIANTS`; the only place
  for AC (Given-When-Then, ID `REQ-NNN/AC-n` — in tasks, reports and verification.md; it does not go into the code).
- `design.md` — approach, layers, API, DB, observability, risks.
- `tasks.md` — task list (S/M/L).

Flow: interview (one round) → Challenge (rounds of questions about decisions; the agent establishes facts itself) →
`regent:spec-writer` (proposal + delta) → `regent:architect` (design) → `regent:spec-writer` (tasks after the design) →
consistency check (Step 2.5 + `sdd-check change/preflight`) → `Draft` for review →
`approve` → `Approved` → (TRACKED) the change branch and a `docs: propose {name}` commit of the artifacts.

### 2. `/regent:apply` — TDD

Per task: 🔴 **Red** (failing test) → 🟢 **Green** (minimal code) → 🔵 **Refactor**
(mandatory). Mocks-first (shared helpers per `testing-patterns.md`). Implemented by the agent
per the task tag in tasks.md: `[BE]`/untagged → `regent:backend-dev`, `[FE]` → `regent:frontend-dev`
(per `frontend-patterns.md`), `[DB]` → `regent:dba`. The agent **runs the tests narrowly itself** in the TDD
loop; the main session makes an atomic commit per task after a report with a confirmed GREEN. The RED test
checks the task's `verification`; the session records the AC → test link and the commit hash next to the task
in `tasks.md` (TRACKED: a second `docs: check off` commit; LOCAL: on disk only).

**Change of course (Step 4.5):** when the code reveals that the plan does not hold, a change of AC or design
goes through `AMEND` — the user's decision, an entry in `Decisions and assumptions`, a corrected delta.
A dev does not silently narrow AC: it reports `SCOPE:` in `OPEN QUESTIONS`. A change of goal → a new change.

### 3. `/regent:verify` — 9 stages (5-8 conditional)

| # | Stage | Agent |
|---|------|-------|
| 1 | Tests (lint, type-check, test, coverage) | main session runs `make …` |
| 2 | Spec Compliance (AC ↔ code ↔ test) | `regent:code-reviewer` |
| 3 | Code Review | `regent:code-reviewer` |
| 4 | Test Verification | `regent:qa-engineer` |
| 5 | Database Review (if applicable) | `regent:dba` |
| 6 | Security Review (if applicable) | `regent:security-auditor` |
| 7 | Observability Sync (if `ai/docs/observability/`) | main session (reflection, no delegation) |
| 8 | Smoke Check — happy path in the running app (if applicable): `make smoke` when the project has it; needed but impossible here → `not run`, with the steps to do by hand | main session |
| 9 | Git & Release Readiness | — |

Rule: **AC without a test = at most ⚠️ PARTIAL, never ✅ PASS.**

Before Stages 2-4 the main session counts facts with the script (`sdd-check change` and `diff`: removed
or disabled tests, fewer assertions, files outside Affected Files) and passes them to the reviewers.
`regent:code-reviewer` compares the code with `design.md` in both directions — gaps `missing` / `incomplete` /
`contradicts` / `unrequested`.

The result is written to `ai/changes/{name}/verification.md` (verdict + stage table + commit
HEAD) — this is the gate for `/regent:archive` (TRACKED: committed after every run). FAIL → fix → re-run: Stage 1
and the failed stages, the reviewers on the diff since the last round only; everything again when `sdd-check.sh recheck`
says `scope: full` (the delta spec or design.md changed, files outside Affected Files, a merge, a large diff). The top header (`Verdict` / `Date` / `Commit HEAD`) always describes the latest
round; round 1 keeps its own date and verdict in a `## Run 1 — date` section, and each re-run adds a
`## Re-verify N — date` section.

### 4. `/regent:archive`

Runs on the change branch **before the MR merge**, never on the default branch (Step 0 stops there). TRACKED:
its commit is the last commit of the MR; LOCAL: no commit — the last step before the MR is opened or merged.
It ends with one question about the branch (Step 5): **keep local**, **push + a ready MR description** (the
`/regent:verify` Stage 9 format; LOCAL — no `ai/`, specs, REQ/AC numbers or Regent) or **discard** (a second
confirmation naming the branch and its commits; archive prints the delete commands, it runs none). It pushes
only after that explicit choice, never to the default branch; the user opens the MR.

Merge delta → `ai/specs/{domain}.md` (update of the History table; a new main spec per
`main-spec-template.md`), move to `ai/changes/archive/{YYYY-MM-DD}-{name}/`.
Requires `verification.md` with `Verdict: PASS` (`--force` = an explicit decision, an UNVERIFIED entry).
MODIFIED replaces **the whole** REQ **block** in the main spec, so the merge is surrounded by two script checks:
`sdd-check preflight` before (number collisions, MODIFIED without REQ, AC loss) and `postmerge`
after (main spec without delta format, AC consistent with the delta). `drift` warns when the change's files
moved after verification.

**Abandoning a change:** `--abandon` closes an abandoned change (unfinished tasks are then
the reason for closing, not a blocker). The delta is **not** merged — main specs describe code that
exists — and the History entry gets `ABANDONED` with the reason. This is the alternative to `rm -rf`, which
loses the delta spec and the trace that the topic was raised.

**Retrospective (Step 3.5)** — one question based on the change's artifacts: `NO FINDINGS`
or a finding with a concrete action (most often `/regent:revise`). The finding goes into the History
table, not into a separate file.

### Where `ai/` lives — TRACKED and LOCAL mode

The mode is decided by one test, `git check-ignore -q --no-index ai/` (exit 1 = TRACKED, exit 0 = LOCAL;
`context/sdd.md`), chosen once in `/regent:init` Step 0.5.

- **TRACKED** (the team uses Regent) — every artifact is committed by a named step: propose (after `approve`),
  apply (the `tasks.md` trace), verify (`verification.md`), archive (one commit after the spec merge and the
  History row — the last commit of the MR), init (`ai/docs/`, `.claude/regent.conf`). `sdd-check change` reports an untracked artifact of an approved change as ERROR.
- **LOCAL** (only you use Regent in a team repo) — `/ai/` and `/.claude/regent.conf` go to `.git/info/exclude`, never to `.gitignore`.
  No `.claude/settings.json`, no `Makefile`, no commit touches `ai/`: apply makes one commit per task with code
  and tests only, archive moves the directory with plain `mv`. Commit and branch formats come from the project,
  and the MR description does not mention `ai/`, specs or REQ/AC numbers.

**Using Regent alone in a team repo — known limits** (not solved by LOCAL mode): the state lives on one
disk only; an untracked `ai/` is absent from a new `git worktree`, so hooks treat that worktree as a
non-SDD project; `ai/specs/` drifts from code that others change without deltas (`/regent:status --drift`
shows where).

## Shortcuts

| Shortcut | When | Limits |
|-------|-------|--------------|
| `/regent:bugfix` | A bug in dev/staging | Reproduction → failing test → minimal fix → regression test; closed with `/regent:archive` |
| `/regent:hotfix` | A critical bug in production | Max 3 files / 2 modules (above it — the user decides); rollback plan; follow-up recorded for `/regent:bugfix` |
| `/regent:refactor` | A change without a behavior change | **INVARIANTS mandatory** (in the delta spec), full propose→archive cycle — not a shortcut |

## Documentation maintenance

- `/regent:status --drift` — audit: commits touching files of archived changes outside the SDD
  cycle (a hotfix without follow-up, a manual fix), i.e. places where the main spec may have stopped
  describing the code.
- `/regent:revise <file>` — when the implementation reveals a change of approach, update `ai/docs/`
  (do not change them "silently" — other agents read from them).
- `/regent:logging` — after adding/changing a logged `action` with an existing `ai/docs/observability/`
  check `observability/maintenance.md` (Stage 7 in `/regent:verify`).
- `/regent:wiki` — **outside the SDD cycle**. Maintains `ai/wiki/` (an Obsidian vault): business knowledge
  about *why* the system exists. The code gives the skeleton (entities, states, actors), meaning comes from
  external sources via `ingest` (meeting notes, emails, transcripts). It reads
  `ai/docs/domain/glossary.md` and `ai/specs/`, it does not modify them.

## Cross-cutting rules

- Delegation: a command with an assigned agent runs it as a **subagent** (the Agent tool) —
  the model from `agents/*.md` works only then, not "in place" in the main session.
  Which agent a command runs: the skill's own "Agent" section.
- A subagent does not talk to the user — approval gates are run by the main session. A subagent that
  creates artifacts writes them itself as drafts (only the paths the prompt names) and reports the paths,
  never the content; the user reads the files at the gate, and a rejection removes them (`/regent:init`,
  `/regent:wiki`) or marks the proposal `Rejected` (`/regent:propose`). The contract: `context/subagent.md`.
- The spec is a contract — challenge a bad spec before implementing.
- Do not extend the scope beyond the specification (scope creep).
- Do not commit without tests — not even in a hotfix.
- Save tokens: Read instead of scanning `src/`; tests in the TDD loop narrowly
  (module/pattern), the full `make check` only at gates.
