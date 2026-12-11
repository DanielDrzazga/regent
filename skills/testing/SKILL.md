---
description: Writing tests (unit, integration, E2E) and coverage verification by qa-engineer
disable-model-invocation: true
argument-hint: '[unit|integration|e2e|coverage] [target]'
allowed-tools: Agent, Read, Write, Edit, Grep, Glob, Bash(make:*), Bash(git status:*), Bash(git add:*), Bash(git commit:*), Bash(git rev-parse:*)
---

# /regent:testing — Writing and running tests

**Goal:** Write tests (unit, integration, E2E) and verify coverage.

```
/regent:testing [mode] [target]

Example:
/regent:testing src/modules/users/
/regent:testing unit src/services/auth.service.ts
/regent:testing integration api/users
/regent:testing e2e user-registration
/regent:testing coverage
```

| Mode | Effect |
|------|--------|
| (none) | the subagent picks the test types for the target by the test pyramid |
| `unit` | unit tests of the target only; runs `make test-unit` narrowly |
| `integration` | integration tests (API endpoints, DB operations) of the target; runs `make test-integration` narrowly |
| `e2e` | E2E tests of the critical path the target names (API and/or browser) |
| `coverage` | writes no tests: runs `make test-coverage` and reports gaps (Step 3); no commit |

---

## Agent (delegation — REQUIRED)

Delegate writing tests, choosing helpers and coverage analysis to the `regent:qa-engineer` subagent
(model: sonnet, launch it with the Agent tool). Don't do it "in place" in the main session —
otherwise the model from `agents/qa-engineer.md` will not be used. The subagent reads the test strategy
(`testing-patterns.md`, `technology.md`) itself; pass it the mode, the target and the rules below.

---

## Step 1: Write tests (`regent:qa-engineer` subagent)

Fallback coverage targets, the mock policy, seams, anti-patterns and UI test rules live in the
`regent:qa-engineer` agent definition — **one source**; the project's own come from `testing-patterns.md`. Take UI tools
from `frontend-patterns.md`; that file missing on a UI task → `OPEN QUESTIONS`.

For the given target:
0. **List the seams under test** (definition and criteria: `regent:qa-engineer`) — an uncertain seam goes
   to `OPEN QUESTIONS` before the first test is written
1. Identify what to test (AC, edge cases, error paths)
2. Check existing helpers BEFORE writing a new mock/factory
3. Write tests of the type the mode names (unit / integration / component / E2E)
4. Create missing helpers in `tests/helpers/` — not inline

The test plan goes into the subagent's report, not into a file — this command runs outside the SDD cycle,
so there is no `ai/changes/{name}/` to hold a `test-plan.md`.

**Red test on existing behavior:** a new test that fails because the production code is wrong stays as
written — the test and the production code keep their current content. The subagent lists it under
`OPEN QUESTIONS` (test path, failing assertion, suspected cause) with a pointer to `/regent:bugfix`; it
stays out of the commit (Step 4) and becomes the reproduction for that bugfix.

---

## Step 2: Run tests (`regent:qa-engineer` subagent)

```
The subagent runs them itself:
→ make test-unit / make test-integration   # narrowly — what it wrote/changed
→ make test-coverage                       # mode coverage, or when verifying coverage

The full make check is the /regent:verify gate — not after every iteration.
```

---

## Step 3: Verify coverage

Targets come from `testing-patterns.md` (fallback: `regent:qa-engineer`) — the table carries them, not fixed values.

```
## Coverage Report

| Metric | Target | Actual | Status |
|--------|--------|--------|--------|
| Statements / Branches / Functions / Lines | {from testing-patterns.md} | {%} | ✅/⚠️ |

Uncovered:
- {file:lines} ({path without coverage})
```

---

## Step 4: Commit and report (MAIN SESSION)

Take the paths from the subagent's "Written/changed tests" section (green tests and helpers only) and check
them against `git status --porcelain`. Show the list and **WAIT** for the user's `yes`. `yes` → one commit with
those paths listed explicitly (format: `context/sdd.md` → Commit), then print the hash:

```bash
git add tests/modules/users/user.service.test.ts tests/helpers/factories/user.factory.ts \
  && git commit -m "test: (KEY) cover user registration error paths" -- tests/modules/users/user.service.test.ts \
  tests/helpers/factories/user.factory.ts && git rev-parse --short HEAD   # e.g.
```

Test files are code, so the commit is the same in TRACKED and LOCAL mode (`context/sdd.md`); it holds no
path under `ai/`. Mode `coverage` and an empty list skip the commit.

```markdown
## Testing: {mode} {target} — Done

Tests: {path — result}
Coverage: {metric — actual vs target, or "not measured"}
Red on existing behavior: {path → /regent:bugfix, or "none"}
OPEN QUESTIONS: {or "none"}
Commit: abc1234 (or "none — {reason}")
```
