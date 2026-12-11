# /regent:propose — Draft review and approval (procedure)

Read once, at Step 2.5; it serves Steps 2.5-4. The gates stay in `SKILL.md`.

## Consistency check (Step 2.5)

| Check | Divergence → action |
|---|---|
| Files from the tasks fit within "Affected Files" from design.md | fix tasks or design (resume) |
| Technical decisions and the API contract from design.md consistent with the AC | contradiction → question to the user |
| Every `DECISION` from Challenge reflected in the artifacts | complete the artifact |
| Terms consistent with `glossary.md` (when it exists) | synonym from `_Avoid_` → fix |
| Tasks hold only `/regent:apply` work; no AC is a delivery gate ("CI green", "MR merged", "deployed") | a push/MR/merge/deploy task → remove it; the gate AC → `ASSUMPTION` in proposal.md: a **pre-merge gate** (CI green, MR approved) "checked after push, before `/regent:archive`"; a **post-merge gate** (MR merged, deployed, released) "outside the cycle — Regent never checks it, archive does not wait for it"; a task that changes no files ("create branch", a manual smoke check) → remove it, the smoke steps → design.md → Testing Strategy → Smoke |

## tasks.md shape (Step 2.5)

The task format (REQ/AC, files, verification) is defined by `regent:spec-writer` — example:

```markdown
# Tasks: [name]

## Setup
- [ ] T-01: [task] — files: [...] — verification: [command / observable effect]

## Implementation
- [ ] T-02: [DB] Migration: users table — REQ-001 — files: [...] — verification: migration up/down/up
- [ ] T-03: [BE] Create user endpoint — REQ-001/AC-1, AC-2 — files: [...] — verification: tests REQ-001/AC-1, AC-2 green (after T-02)
- [ ] T-04: [FE] Registration form component — REQ-001/AC-3 — files: [...] — verification: component test REQ-001/AC-3 (after T-03)

## Integration / E2E
- [ ] T-05: [BE] Registration E2E — REQ-001, REQ-002 — files: [...] — verification: E2E test green

---
Total: X tasks | Size: [S/M/L]
```

The tests of a single task are written in that task (TDD cycle). The `## Integration / E2E` group is only
for cross-cutting tests — ones that check several tasks at once.

## Presentation (Step 3b)

```markdown
## Proposal: [name] ([type]) — saved as Draft

Files to review (in this order — from "is this the right problem" to "how"):
- ai/changes/[name]/proposal.md
- ai/changes/[name]/specs/[domain].md
- ai/changes/[name]/tasks.md
- ai/changes/[name]/design.md

AC: X | Tasks: Y | Size: S/M/L | Modules: [list] | Specs: [X ADDED, Y MODIFIED]
Assumptions to confirm: N (proposal.md → Decisions and assumptions, ASSUMPTION entries)
Consistency (Step 2.5): [N divergences — fixed / for decision: …] | sdd-check: [RESULT]
Key risks / OPEN QUESTIONS: [1-2 sentences, if any]

Reviewer checklist (2 minutes):
□ The problem and scope are what I asked for — nothing beyond that crept in
□ Every AC can be checked by a test; the case I care about most has its own AC
□ The assumptions (ASSUMPTION) are acceptable
□ Every task points to its AC and verification — none is a riddle
□ I would be at ease if the AI built exactly this and nothing more

Read the files, then: `approve` / `revise: [description]` / `reject`
```

**WAIT FOR THE DECISION.**

## Revise (Step 3c)

**`approve` / `yes`** → Step 4 (status flip).

**`reject` / `no`** → set `Status: Rejected` in proposal.md (leave the files as a trace of the decision;
the user can delete the directory manually). Do not continue.

**`revise: [description]`** → apply the fixes, the files stay `Draft`; rerun `sdd-check change`
and `preflight` (3a), then show section 3b with the current result.
Choice of path **depending on the scale of the fix**:
- **Minor / mechanical** (typos, formatting, single AC, `action` name, correction of a
  path/type) → **the main session edits the Draft files directly** (Edit). DO NOT wake the subagent — this is
  the cheapest and fastest for iterating on text. Say briefly what you changed.
- **Conceptual** (change of technical approach, scope, many AC/tasks at once, redesign of the
  design) → **continue THE SAME subagent** (SendMessage / resume by agentId), it updates
  the files itself and reports what changed. Protects proposal↔specs↔design↔tasks consistency. Re-delegation from scratch
  ONLY when resume is unavailable. Collect related fixes into one turn.

If you are unsure which category a fix belongs to → treat it as conceptual (subagent).

**Iterate until `approve`.** The files are on disk as Draft throughout the iteration.

## Tracker export (Step 4, optional)

Export the tasks to a tracker — only when the session has a tracker connected (an issue-tracker
   MCP); without one, skip this point without asking. This is an action outside the repo, so:
   - you ask for consent (`AskUserQuestion`: export / skip) and show the list of tasks to create,
     as subtasks of the ticket from the `Ticket` field in proposal.md;
   - a task that already has `(issue: KEY-123)` in tasks.md you skip (deduplication by `T-NN`);
   - you append the key of the created issue next to the task: `(issue: KEY-123)`.
