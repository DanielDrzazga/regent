---
description: 9-stage verification of a change (tests, spec compliance, review, DB, security, smoke) + writing verification.md
disable-model-invocation: true
argument-hint: <change-name>
allowed-tools: Agent, Read, Write, Edit, Grep, Glob, AskUserQuestion, Bash(make:*), Bash(git merge-base:*), Bash(git diff --name-only:*), Bash(git add:*), Bash(git commit:*), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh:*)
---

# /regent:verify — Verify a change

**Goal:** 9-stage verification of a change (stages 5-8 conditional): automated tests, spec compliance, code review, test verification, DB, security, observability, smoke check, repo release readiness. The result is persisted in `verification.md`.

```
/regent:verify <change-name>

Example:
/regent:verify user-registration
```

---

## Agents (delegation — REQUIRED)

This command MUST run through subagents (launch them with the Agent tool) to use their models:

| Stage | Subagent (`name`) | Model |
|-------|-------------------|-------|
| 2, 3 | `regent:code-reviewer` | opus |
| 4 | `regent:qa-engineer` | sonnet |
| 5 (if DB) | `regent:dba` | sonnet |
| 6 (if security) | `regent:security-auditor` | opus |

❗ Delegate each stage to the right subagent **by its exact `name`** — do not analyze "in place"
in the main session, because the models from `agents/*.md` will not be used then.

**Budget:** S: 2-3 runs, M: 2-4, L: 4-6 (table in `context/sdd.md`). Stages 2 and 3 are the same
agent (`regent:code-reviewer`) → **one run with both tasks**, not two separate ones.
Run conditional stages (5-8) only when their trigger is met — not "just in case".

Verifying subagents are **read-only** — a prompt-level rule (`regent:qa-engineer` and `regent:dba` have Edit/Write
for `/regent:apply`): every delegation prompt says "Review mode (/regent:verify): findings only, no edits, no
migrations or other state-changing commands" — the agents' "Review mode" sections define it.

---

## Step 0: Find the change

Read **directly with Read**:

```
ai/changes/{name}/proposal.md
ai/changes/{name}/specs/*.md
ai/changes/{name}/design.md   (for /regent:bugfix: simplified design.md — also required)
ai/changes/{name}/tasks.md

If missing → "Change not found. Use /regent:status to see active changes."
```

Compute the facts for Stages 2-4 with the script before you delegate:
```
bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh change {name}   # tasks x/y, AC without a task — ERROR → Stage 9 ❌
bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh diff {name}     # removed/disabled tests, fewer assertions, files outside Affected Files
```
**Open tasks → STOP** before Stage 1: `INFO tasks.md: x/y done` with x < y means the change is not
implemented — verifying it checks a partial change and burns the whole budget for nothing.
```
⛔ {name}: {y-x} open tasks ({T-NN list}). Finish them: /regent:apply {name} --tasks …
   A task that does not belong in apply (manual check, push/MR) → /regent:apply Step 4.5 (DECISION) first.
```
The same holds for the FAIL path re-run: the `## Fixes (round N)` tasks are `[x]` first.

`diff` without a base (ERROR "no comparison base") → pass it explicitly: `diff {name} $(git merge-base HEAD <main branch>)`.
Pass the `diff` result in the prompt to `regent:code-reviewer` and `regent:qa-engineer` as **facts to assess**, not a
verdict: a test edit can be justified, and a file outside Affected Files is a candidate for `unrequested`.

**DO NOT scan src/** — read only the code files listed in design.md → "Affected Files".

---

## Stage 1: Automated tests (the MAIN SESSION runs them)

```
Run:
→ make lint
→ make type-check
→ make test-coverage   (runs the suite once; no test-coverage target → make test)
```

**If ANYTHING fails → STOP.**
```
❌ STAGE 1 FAILED — fix the errors BEFORE continuing (see "FAIL path").
```

---

## Stage 2: Spec Compliance (delegate → `regent:code-reviewer`)

The AC → implementation → test mapping (plus the INVARIANTS table for refactors) and the rule
"AC without a test = ⚠️ PARTIAL" are in the `regent:code-reviewer` agent definition —
**one source, do not duplicate them here**. The agent returns both tables in its report.

---

## Stage 3: Code Review (delegate → `regent:code-reviewer`)

The checklist (architecture, quality, performance, git hygiene) is in the
`regent:code-reviewer` agent definition — **one source, do not duplicate it here**. In the prompt additionally pass
the project-dependent items:

```
□ Logs per the pattern — key operations/errors logged (logging-patterns.md), no PII
  (optional — only if the project has ai/docs/patterns/logging-patterns.md with status "deployed")
□ Observability sync — if the change adds/changes/removes an `action`, check maintenance.md
  (conditional — only if ai/docs/observability/ exists; see Stage 7)
```

---

## Stage 4: Test Verification (delegate → `regent:qa-engineer`)

The checklist (test pyramid, mock policy, coverage vs target, UI tests, flaky)
is in the `regent:qa-engineer` agent definition — **one source, do not duplicate it here**.
In the prompt pass the reviewer's AC table from Stage 2 (it owns the AC ↔ test mapping) and the
`make test-coverage` output from Stage 1 — qa-engineer judges test quality, edge cases and coverage, and does not
rerun the suite or build its own AC table.

---

## Stage 5: Database Review (delegate → `regent:dba` — if applicable)

```
Trigger: design.md contains a NON-EMPTY "Database Changes" section
(unused sections are removed in /regent:propose — no section or "no changes" → N/A)
```

The checklist (backward compatibility, indexes, foreign keys, rollback, query performance)
is in the `regent:dba` agent definition — **one source, do not duplicate it here**.

---

## Stage 6: Security Review (delegate → `regent:security-auditor` — if applicable)

```
Trigger: the change touches auth/permissions, processes NEW user input, adds a public
endpoint, touches sensitive data, OR (frontend) renders user content in the UI /
handles tokens in the UI / adds frontend dependencies, OR design.md has a non-empty
"Security Considerations" section. A purely internal change with no new inputs and pure
styling/layout → N/A (do not launch the security-auditor "just in case" — it is opus, it costs).
```

The checklist (OWASP Top 10 + conditional frontend section) is in the
`regent:security-auditor` agent definition — **one source, do not duplicate it here**.

---

## Stage 7: Observability Sync (conditional)

```
Trigger: ai/docs/observability/ exists AND the change adds/renames/removes
a logged `action` (or changes `type`/`module`).

Source: ai/docs/observability/maintenance.md (maintenance checklist)

□ Does the change add / rename / remove a logged `action`?
□ If so — do the dashboards and alerts described in ai/docs/observability/ need updating?
   (Filters panels have the `action` list hardcoded — they will not update themselves)
□ Does a new critical error `action` deserve an alert?
□ Does the `type`/`module` change not break the panels' base filters?

This is a reflection, not a work obligation — if no point applies, N/A.
No ai/docs/observability/ → N/A.
```

---

## Stage 8: Smoke Check — does it actually work? (conditional)

> **Why:** stages 1-7 check tests, spec, code, DB, security and logs — but nobody
> runs the application. A change can have a full set of green tests and not work for the user
> (bad DI wire-up, missing route registration, broken build, mock diverged from the real API).
> This is the last moment to catch it before release.

```
Trigger: the change touches the UI, an HTTP endpoint or a runnable entry point (CLI, worker, job).
A purely internal refactor with no change to inputs, a change to tests or documentation only → N/A.
```

**Scope: happy path, not regression.** This is NOT E2E — those are in Stage 4. Here it is about
one question: does the main path of the change live in the running application.

**The project's own command first** — a `smoke` target in the `Makefile`:
```
→ make smoke-ready   (when the target exists) — fails → the smoke check cannot run here: "not run", its message is the reason
→ make smoke         — it starts what it needs, walks the main path, stops what it started; fails → 🔴
```
`make smoke` passes but does not walk the scenario of this change → walk that scenario by hand, as below.

**By hand** — no `smoke` target:

```
□ Build passes (make build — or the native equivalent)
□ The application starts without errors in the startup logs
□ The Smoke scenario from design.md → Testing Strategy executed MANUALLY and confirmed
  (no scenario → happy path of the first REQ from the delta):
   → API: request (curl/httpie) → expected status + response shape
   → UI:  the screen renders, the main interaction works
   → CLI/worker: the command/job finishes successfully
□ No new ERROR/WARN in the logs while walking the happy path
□ Everything you started is stopped, on a failure too: note the PID of each process at its start and end it by
  that PID (a container, a volume, a temporary file the same way) — never by name or port, which may be the user's own
```

**Performed by the MAIN SESSION** — this is running and observing, not code analysis; delegation adds
nothing here, and it costs.

**What NOT to do:** do not build test infrastructure for this stage, do not spin up docker
"for a moment" if the project does not have it. The stage is meant to catch obvious
crashes, not to block verification.

**The trigger is met, but the check cannot run here** (no database, Docker or browser, a missing secret, a command
this session may not run, not feasible in reasonable time) → it does not block, but it is **never N/A**: nobody has seen
the change work, and the reviewer must know. The row says `⚠️ not run — {reason}`, and the section
`### Smoke by hand` of the same run lists the steps a person does before the merge, each with its expected result.

**Result:** ✅ (happy path works) / 🔴 (does not work — blocks PASS) / ⚠️ not run — {reason} (needed, could not run) /
N/A (the trigger is not met).

---

## Stage 9: Git & Release Readiness (MAIN SESSION — commands only)

`{base}` = `git merge-base HEAD <main branch>` (as for `diff` in Step 0).

```
□ Trace: `sdd-check.sh change {name}` from Step 0 has no ERROR and no
  "checked off without a trace" WARN — every done task names its commit
□ Lock files: `git diff --name-only {base}...HEAD` — a lock file (package-lock.json, yarn.lock,
  pnpm-lock.yaml, poetry.lock, uv.lock, Cargo.lock, go.sum, composer.lock, Gemfile.lock) changed ONLY
  together with its manifest (package.json, pyproject.toml, Cargo.toml, go.mod, composer.json, Gemfile),
  and a changed dependency list in a manifest comes with its lock file
```

Either check fails → Stage 9 ❌. Atomicity and message format are not checked here — git-guard and
`context/sdd.md` → Commit cover them at commit time.

**MR description (when the team works with MRs/PRs):** the reviewer can read `ai/changes/{name}/` in the MR,
but an MR description makes review easier in the MR/PR UI itself — always include it. On PASS attach to the report a ready-to-paste description: the goal from
`proposal.md` (1-2 sentences), the requirements
from the delta with the **AC text** (ADDED/MODIFIED/REMOVED — the reviewer does not have your files), coverage
in the form "AC text → test", key `DECISION` entries, "Deviations from principles" from design.md (MUST principles
are team-wide), the stage table from `verification.md`, and for a Stage 8 "not run" the line `Smoke: not run — {reason}`
with the steps of `### Smoke by hand`. REQ/AC numbers are your local numbering —
in the MR description give the text, the number at most as an aid. LOCAL mode (`context/sdd.md`): the reviewer
has no `ai/` — describe the goal, the behavior and the tests in plain words, without mentioning `ai/`, specs or REQ/AC numbers.

---

## Open questions (before the verdict)

Every verifying subagent may end its report with `OPEN QUESTIONS` — it does not wait for answers.
Collect them from ALL reports of this run, deduplicate, and ask the user **once** (one
`AskUserQuestion` turn, together with the `regent:dba` `WARN` question below). An answer that settles a
question → note it under Issues ("answered by the user: …") and adjust the status of the stage it came
from in the main session (no new subagent run). Unanswered, "don't know", or an answer that reveals a
gap → the stage it came from is 🔴 and the verdict is **FAIL** (`[Stage N] 🔴 open question: …` under
Issues). No `OPEN QUESTIONS` → skip.

## Verdict and writing the result

**Verdict criteria:**
- ✅ **PASS** — all stages ✅ or N/A; 🟡 warnings do NOT block (but go into the report and verification.md)
- ❌ **FAIL** — any stage with 🔴 CRITICAL, AC in ❌, `INV` in ❌ (refactors), Stage 1 failed,
  an unresolved `OPEN QUESTIONS` item or **a subagent verdict that blocks the change per the table below**

**Subagent verdicts** (all verifiers use one vocabulary `PASS / WARN / BLOCK`; this table is the
only rule for whether a verdict blocks — the agent definitions say what each verdict means):

| Agent | `WARN` | `BLOCK` |
|-------|--------|---------|
| `regent:code-reviewer` | blocks | blocks |
| `regent:security-auditor` | does not block (MEDIUM only) | blocks (any HIGH or CRITICAL) |
| `regent:dba` | blocks, unless the user explicitly accepts the named risks | blocks |
| `regent:qa-engineer` | does not block | blocks |

`PASS` never blocks. A non-blocking `WARN` goes into the report and verification.md as 🟡.
`regent:dba` `WARN`: ask the user ONE question listing the risks the dba named; only an explicit
acceptance makes it 🟡 (record "accepted by the user: {risk}" under Issues) — anything else is FAIL.

**WRITE the result to `ai/changes/{name}/verification.md`** — without it `/regent:archive` refuses
(a re-run after FAIL: "FAIL path" → round format), and `sdd-check.sh drift` (archive Step 0) reports
ERROR for `Verdict: PASS` with 🔴 / ❌ in any table row:

```markdown
# Verification: {name}

Verdict: PASS / FAIL
Date: YYYY-MM-DD
Commit HEAD: {hash}

## Run 1 — YYYY-MM-DD

Verdict: PASS / FAIL
Commit HEAD: {hash}

| # | Stage | Status |
|---|-------|--------|
| 1 | Tests | ✅ |
| 2 | Spec Compliance | ✅ |
| 3 | Code Review | ⚠️ 2 warnings |
| 4 | Test Verification | ✅ |
| 5 | DB Review | ✅ / N/A |
| 6 | Security Review | ✅ / N/A |
| 7 | Observability Sync | ✅ / N/A |
| 8 | Smoke Check | ✅ / ⚠️ not run — {reason} / N/A |
| 9 | Git & Release | ✅ |

### AC coverage (from Stage 2)
| REQ/AC | Test | Status |
|--------|------|--------|
| REQ-001/AC-1 | tests/users.test.ts › rejects duplicate email | ✅ |

### Smoke by hand (only when Stage 8 is "not run")
1. `make dev`, then `curl -X POST localhost:3000/api/users …` → 201 + `id`

### Issues
- [Stage 3] 🟡 Missing error handling in file.ts:45
```

The top header (the file's FIRST `Verdict:`) is overwritten by every re-run ("FAIL path"); `## Run 1` is
written once and never edited, so round 1 keeps its real date and verdict.

**Commit it** (mode per `context/sdd.md`; also on FAIL and on every re-run): TRACKED →
`git add ai/changes/{name}/verification.md && git commit -m "docs: record verification of {name}" -- ai/changes/{name}/verification.md`;
LOCAL → no commit.

## Final report (CONCISE!)

Show the user the same table + issues + the next step:

```
→ PASS: /clear, then /regent:archive {name} — on this branch, before the merge (TRACKED: the last commit of the MR)
→ FAIL: see "FAIL path"
```

**Do not elaborate.** Briefly, with files and lines.

---

## FAIL path

```
1. List the issues (severity, file:line).
2. Fix via /regent:apply {name} --tasks ... — append the fix tasks at the end of tasks.md
   in the group `## Fixes (round N)`, each with a reference and the gap type from the reviewer's report:
   `- [ ] T-09: [BE] {what} — REQ-001/AC-2 — gap: incomplete — verification: {test}`
   TRACKED: the appended tasks reach git with the first
   `/regent:apply` 4c commit of tasks.md.
3. Re-run: Stage 1 (always) + ONLY the failed stages (2-9).
4. Update verification.md — the round format below — and commit it (as in "Verdict and writing the result").
```

**verification.md after a re-run** — `sdd-check drift`, `/regent:archive` and the dashboard read the FIRST
`Verdict:` / `Date:` / `Commit HEAD:` in the file, so:

- the header lines at the top always describe the **latest** round: overwrite them in place
  (a PASS round under a `Verdict: FAIL` header leaves the change blocked in archive; a FAIL round under
  `Verdict: PASS` lets a broken change through),
- earlier rounds stay as they were (the whole `## Run 1` section is history; a file without one — written
  before it existed — is left as it is),
- each re-run appends a section at the end, with only the stages it repeated — plus every earlier 🔴 / ❌
  row it fixed (a stage or an AC row) with its new status: `sdd-check drift` takes the LAST row per first
  cell, so a fixed row left only in round 1 keeps a PASS blocked:

```markdown
## Re-verify 2 — YYYY-MM-DD

Verdict: PASS
Commit HEAD: {hash}

| # | Stage | Status |
|---|-------|--------|
| 1 | Tests | ✅ |
| 3 | Code Review | ✅ (fixed: file.ts:45) |
```

```

🔴 CRITICAL — blocks PASS. 🟡 WARNING — does not block, but stays in verification.md.
```

---

## IMPORTANT Rules

✅ **ALWAYS:**
- PASS requires a test for every AC — an AC without a test is ⚠️ PARTIAL
- verification.md written (verdict + date + commit HEAD) — this is the condition for finishing the command;
  TRACKED: committed, LOCAL: never committed
- Report: verdict + file:line, without quoting code

❌ **Guardrail:** verifying subagents work read-only (no Edit/Write, no state-changing commands — a prompt-level rule,
see "Agents") — they describe findings
in the report; they are fixed by `/regent:bugfix` or `/regent:apply`.
