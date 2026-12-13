---
description: Structured bug fix in dev/staging — reproduction, root cause, regression test
disable-model-invocation: true
argument-hint: <bug-description>
allowed-tools: Agent, Read, Write, Edit, Grep, Glob, Bash(make:*), Bash(grep:*), Bash(git status:*), Bash(git log:*), Bash(git fetch:*), Bash(git symbolic-ref:*), Bash(git checkout:*), Bash(git add:*), Bash(git commit:*), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh:*)
---

# /regent:bugfix — Regular bug fix

**Goal:** Structured bug fix with reproduction, root cause analysis, and a regression test.

```
/regent:bugfix <bug-description>

Example:
/regent:bugfix "users can register with duplicate email"
/regent:bugfix "login redirect loop on expired session"
```

---

## Agents (delegation — REQUIRED)

| Who | Does |
|---|---|
| main session | analysis, locating and reproducing the bug (Steps 1-2, **no test written here**), branch, `sdd-check`, approval gate, commits, verification |
| `regent:spec-writer` | writes the four artifacts as Draft (Step 4) |
| `regent:backend-dev` / `regent:frontend-dev` by the bug's area | one run per affected side: failing test → RED → minimal fix → GREEN (Step 6) |

A bug at the boundary → first establish which side the root cause is on and fix on ONE side; when it really
is both → one dev run per side, BE first. The optional `/regent:verify` delegates its own subagents.

---

## Step 1: Bug analysis

```
## Bug Analysis

### Description
[What happens vs what should happen]

### Severity
- 🔴 CRITICAL — system down, data loss, security breach
- 🟡 HIGH — feature broken, workaround exists
- 🟢 MEDIUM — minor issue, edge case
- 🔵 LOW — cosmetic, minor inconvenience

### Impact
- Users affected: [all/some/few]
- Frequency: [always/sometimes/rare]
- Workaround: [exists/none]

### Root Cause Hypothesis
[Initial hypothesis — what may be the cause]
```

---

## Step 2: Locate the buggy file (targeted, not by scanning)

Use precise tools instead of a broad scan:

```bash
# Search by a keyword from the bug description (file extensions per stack from technology.md)
grep -r "registerUser\|duplicate.*email" src/ -l

# Or through git history
git log --oneline --all -20
git log --oneline -- src/modules/users/

# Then: Read only the file you found — do NOT scan the whole src/
```

**Reproduction:**
```
Steps:
1. [Step 1]
2. [Step 2]

Expected: [what should happen]
Actual: [what happens]
```

> **Coming from `/regent:debugging`:** when the diagnosis went that way, you already have a loop
> command that is red on this bug — use it instead of building the reproduction from scratch.

**No test is written in this step** — the dev agent writes the one failing test in Step 6. Note for it:
the reproduction above, the suspected cause (file:line) and the narrow test command that will run it,
with a pattern: `make test-unit PATTERN=<module or test file>` (no Makefile → the native equivalent,
`context/subagent.md` → `make` contract).

---

## Step 3: Create the branch

Before anything is written under `ai/`: TRACKED commits the artifacts on this branch, and uncommitted
artifacts would stop the clean-tree check below.

Before the branch (main session):
1. `git status --porcelain` not empty → STOP: "Uncommitted changes in the working tree — commit or
   stash them first, otherwise they move to the new branch."
2. `git fetch -q origin` — it fails (offline, no access) → do not stop: warn in one line "fetch failed —
   the base may be stale" and continue with the local `origin/<default branch>` ref.
3. Base = `origin/<default branch>` (the default branch: `main`/`master`/the one
   `git symbolic-ref refs/remotes/origin/HEAD` names; no `origin` → the local default branch) — never
   the current HEAD: standing on a feature branch would carry its unreleased commits along.

```bash
git checkout -b fix/{KEY}-{short-description} <base>
```

The name follows the branch format of `ai/docs/conventions/git-workflow.md` (LOCAL: also the repo's
`CLAUDE.md` / `.claude/rules`); `fix/{KEY}-…` above is the fallback when it gives none — no key → `fix/{short-description}`.

---

## Step 4: Artifacts as Draft (delegate → `regent:spec-writer`)

**Hotfix follow-up stub first.** A stub is `ai/changes/fix-*/proposal.md` with the line `Origin: hotfix`
(written by `/regent:hotfix` Step 7). The argument names such a directory → reuse it. The argument names
none, but exactly one stub exists → ask the user whether this bug is that follow-up; yes → reuse it.
Reusing = the change name is that directory and the spec-writer completes the stub (keeping its `Origin:`
and `Scope:` lines) instead of creating a second change. No stub → the flow below is unchanged.

Main session, before the delegation: `bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh next-req` → the next free
REQ number (`git fetch` ran in Step 3; the script also counts deltas on remote branches).

Delegate to `regent:spec-writer` (Agent) with the analysis from Steps 1-2 and the REQ number in the prompt. Name
the paths and state: **"Write these files yourself; report only the paths with one sentence each.
This bugfix has no architect — write the simplified design.md too."**

```
ai/changes/fix-{name}/
├── proposal.md      Type: bugfix, Status: Draft — problem, root cause, fix
├── specs/{domain}.md  delta — MODIFIED with the full REQ block and AC for the correct behavior;
│                      behavior without a spec in ai/specs/ → ADDED with the number from next-req
├── design.md        root cause, Affected Files, approach (required by /regent:verify)
└── tasks.md         2-5 tasks; the regression test and the fix are ONE task
```

Then the main session checks them:
```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh change fix-{name}      # delta format, tasks, AC coverage
bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh preflight fix-{name}   # number collisions, MODIFIED without REQ, AC loss
```
ERROR → fix before Step 5 (minor — edit it yourself; conceptual — resume the same spec-writer).

---

## Step 5: Approval gate (MAIN SESSION)

Show the paths (proposal → specs → tasks → design), the AC count, the `sdd-check` result and the root cause
in one sentence, then: `approve` / `revise: [description]` / `reject`. **WAIT FOR THE DECISION.**

- **`approve`** → `Status: Approved` in proposal.md. TRACKED → commit the artifacts with an explicit list:
  `git add ai/changes/fix-{name}/proposal.md ai/changes/fix-{name}/design.md ai/changes/fix-{name}/tasks.md ai/changes/fix-{name}/specs/<domain>.md && git commit -m "docs: propose fix-{name}" -- ai/changes/fix-{name}`.
  LOCAL → no commit; the artifacts stay on disk.
- **`revise: …`** → minor → edit the Draft yourself; conceptual → resume the same spec-writer; rerun
  `sdd-check change` and `preflight`, show the gate again.
- **`reject`** → `Status: Rejected`, stop. Commit nothing — except a reused hotfix stub (`Origin: hotfix`, already
  committed by `/regent:hotfix`) in TRACKED mode: `git add ai/changes/fix-{name}/proposal.md && git commit -m "docs: reject fix-{name}" -- ai/changes/fix-{name}/proposal.md`,
  so the tree stays clean and git shows `Rejected`.

No code is written before `approve`.

---

## Step 6: Implementation (dev agent, then the MAIN SESSION commits)

One dev-agent run per affected side (backend, frontend); a bug on one side = one run.

Delegate to `regent:backend-dev` / `regent:frontend-dev` (Agent) the task from tasks.md, with the reproduction,
the suspected cause and the narrow command from Step 2 in the prompt:
1. Write the failing test that reproduces the bug and run it narrowly (`make test-unit PATTERN=…`) —
   it must be RED for the bug's reason. Minimize it: cut one element at a time (payload field, setup step,
   dependency) until every remaining element is load-bearing — it targets the cause and stays as the
   regression test.
2. Fix the bug minimally, run the test → GREEN; the module's tests narrowly → still green.
3. Report: the test (file › name), the RED line, GREEN, the changed files.

The main session then commits code and tests only (explicit file list, never a path under `ai/`).
Format: `context/sdd.md` → Commit, e.g. `fix: (KEY) prevent duplicate email registration`.
After the commit, the trace on the task as in `/regent:apply` 4c: `✅ (commit: <hash> · tests: <regression test>)`.
TRACKED → a second, short commit:
`git add ai/changes/fix-{name}/tasks.md && git commit -m "docs: check off T-01 in tasks.md" -- ai/changes/fix-{name}/tasks.md`;
LOCAL → the trace stays in the untracked tasks.md.

---

## Step 7: Verification

```bash
make check   # no Makefile → native equivalent from the stack (the `make` contract in `context/subagent.md`)
```

**Reproduce the original symptom** — the reproduction steps from Step 2 executed on the code after the fix.
The regression test checks the cause; the reproduction checks that the user no longer sees the error.

| Result | When | Verdict in verification.md |
|---|---|---|
| **verified** | the symptom does not occur, the regression test and `make check` are green | PASS |
| **partial** | the symptom is gone, but the reproduction could not be fully executed or unrelated regressions showed up | FAIL + what was not confirmed |
| **failed** | the symptom still occurs or the fix breaks tests | FAIL → next step below |

**After `failed`:**
- the root cause turned out to be different → back to Step 2, then redo Step 4 (the spec-writer revises the
  artifacts) and Step 5 (approval again);
- the root cause holds, the fix was incomplete → back to Step 6 with the failing evidence, artifacts unchanged;
- the second failed verification of the same change → STOP and ask the user how to proceed; no third run
  without their answer.

Green tests without an executed reproduction are at most **partial**. Archiving at partial
is the user's decision (`/regent:archive --force`, UNVERIFIED entry).

The main session writes `ai/changes/fix-{name}/verification.md` (required by /regent:archive):
- simplified: verdict + reproduction result (verified/partial/failed) + regression test (file:line)
  + date + commit HEAD
- for more important bugs (HIGH/CRITICAL): the user types `/regent:verify fix-{name}` instead

TRACKED → `git add ai/changes/fix-{name}/verification.md && git commit -m "docs: record verification of fix-{name}" -- ai/changes/fix-{name}/verification.md`;
LOCAL → no commit.

---

## Step 8: Archive

On the fix branch, **before the merge** — the user types **`/regent:archive fix-{name}`** (NOT a bare `mv`!; TRACKED: its
commit is the last commit of the MR; LOCAL: the last step before the MR is opened or merged):
the delta spec from Step 4 must be merged into `ai/specs/{domain}.md`,
otherwise the main specs drift from the code with every bug.

---

## IMPORTANT

- **Minimal fix** — fix the bug, don't refactor
- **Root cause** — don't patch symptoms
- **Regression test** — the test must stay forever
