---
description: Emergency fix in production — minimal change (max 3 files), push after confirmation, rollback plan, recorded follow-up
disable-model-invocation: true
argument-hint: <problem-description>
allowed-tools: Agent, Read, Write, Edit, Grep, Glob, Bash(make:*), Bash(git status:*), Bash(git log:*), Bash(git fetch:*), Bash(git symbolic-ref:*), Bash(git checkout:*), Bash(git diff:*), Bash(git add:*), Bash(git commit:*), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh:*)
---

# /regent:hotfix — Urgent production fix

**Goal:** Emergency fix — minimal change, pushed after the user's confirmation, with the follow-up recorded.

**Language:** talk to the user in their language; code, identifiers, reports and delegation prompts are English; commit messages and comments follow `ai/docs/conventions/`, artifact prose the `Artifact language:` line in context — English when there is none (`context/role.md` → Language).

```
/regent:hotfix <problem-description>

Example:
/regent:hotfix "payment endpoint returns 500 for all users"
/regent:hotfix "authentication bypass on admin panel"
```

---

## Agent (delegation — REQUIRED)

Despite emergency mode, a production fix requires quality — delegate the implementation (reproducing test
+ minimal change) to a dev agent **by bug area**: backend code → `regent:backend-dev`,
frontend code → `regent:frontend-dev` (model: sonnet, Agent tool). Bug at the boundary → root cause
on ONE side. Don't do it "in place" in the main session.

---

## ⚠️ SCOPE GUARD

```
A hotfix MUST be:
□ Max 3 files changed
□ Max 2 modules touched

Checked in Step 5 with `git diff --stat`, after the dev agent's report and before the commit.
Above it → the user decides: ship as a hotfix anyway, or continue as /regent:bugfix.
```

---

## Step 1: Read the conventions

```
Read:
- ai/docs/conventions/git-workflow.md
- ai/docs/patterns/architecture.md

No ai/docs/ (project without SDD)? → do NOT block the incident: infer the conventions
from git log -10 and the repo structure, carry on.
```

Without `ai/docs/` the git-guard hook is inactive, so this command applies its rules itself and tells the user
so: `git add` with an explicit file list, commits with their hooks run, no AI attribution in commits or the MR.

---

## Step 2: Create a branch

Before the branch (main session):
1. `git status --porcelain` not empty → STOP: "Uncommitted changes in the working tree — commit or
   stash them first, otherwise they move to the new branch."
2. `git fetch -q origin` — it fails (offline, no access) → do not stop: warn in one line "fetch failed —
   the base may be stale" and continue with the local `origin/<default branch>` ref.
3. Base = `origin/<default branch>` (the default branch: `main`/`master`/the one
   `git symbolic-ref refs/remotes/origin/HEAD` names; no `origin` → the local default branch) — never
   the current HEAD: standing on a feature branch would carry its unreleased commits along.
   Hotfix: ask the user whether production runs a different ref (a tag or a release branch, e.g.
   `v1.4.2`, `origin/release/1.4`) → that ref is the base.

```bash
git checkout -b hotfix/{KEY}-{short-description} <base>   # {KEY}: the ticket, or YYYY-MM-DD when there is none
```

The name follows the branch format of `ai/docs/conventions/git-workflow.md`; the line above is the fallback
when it gives none.

---

## Step 3: Quick Root Cause

```
## Root Cause (quick analysis)

### Symptom
[What happens — error message, behavior]

### Cause
[Why — quick analysis]

### Fix
[What we change — minimal change]

### Risk
[Risk of the fix — what can go wrong]
```

---

## Step 4: Implementation (delegate → dev agent)

Delegate → dev agent by root cause area (`regent:backend-dev` / `regent:frontend-dev` — see the
"Agent (delegation)" section); it runs the tests itself narrowly and reports, it does not commit:

```
1. Write a test reproducing the problem — RED
2. Fix the bug (MINIMAL change!) — the test GREEN
3. Report: the test (file › name), the changed files
```

---

## Step 5: Scope guard + gate + commit (MAIN SESSION)

```bash
git diff --stat   # more than 3 files or more than 2 modules → see below, nothing is committed before the answer
make lint         # no Makefile → native equivalents from the stack (the `make` contract in `context/subagent.md`)
make test         # a production incident is NOT a reason to skip the test
```

**Above the limit:** show the `git diff --stat` output and ask the user:
- **(a) ship it as a hotfix anyway** — their decision; Step 7 records it in the follow-up stub
  (`Scope: N files, M modules — shipped as a hotfix by the user's decision`);
- **(b) continue as `/regent:bugfix`** — leave the changes uncommitted, stop here and give the command
  `/regent:bugfix <description>` (its Step 3 asks to commit or stash them first).

Lint and tests green → one atomic commit (code and test, explicit file list):

```bash
git add [specific files]
git commit -m "fix: (KEY) fix payment endpoint 500 error" -- [specific files]   # e.g. — format: `context/sdd.md` → Commit
```

---

## Step 6: Push (WAIT FOR USER CONFIRMATION)

```
Ready:
□ Test passes   □ Lint passes   □ Max 3 files (or the user's decision)
□ One commit for the code (TRACKED: the follow-up stub in Step 7 is a second commit)

Push? (yes/no)
```

```bash
# After approval
git push origin hotfix/{KEY}-{short-description}
```

Deployment: per the organization's established deploy process (outside the SDD scope). Tell the user
what to watch after the deploy: the symptom, new errors in the logs, error rate and latency — and the
rollback below if any of them gets worse.

---

## Step 7: Record the follow-up (last step)

A hotfix shortens the cycle, so the debt must be visible in `/regent:status`. Mode per `context/sdd.md`.

- **No `ai/` in the project** → do not create it; tell the user: "Follow-up: `/regent:bugfix <description>`."
- Otherwise write ONE file — the minimum `sdd-check.sh status` lists as an active Draft change:

```markdown
# Proposal: fix-{short-description}

| Field | Value |
|-------|-------|
| Type | bugfix |
| Status | Draft |

Origin: hotfix hotfix/{KEY}-{short-description}

Follow-up of hotfix {commit hash}: {symptom}. Root cause, regression test and artifacts →
`/regent:bugfix fix-{short-description}` (it completes this file).
```

Add the `Scope: …` line from Step 5 when the user shipped above the limit.

Path: `ai/changes/fix-{short-description}/proposal.md`. **TRACKED** → commit it on the hotfix branch and push
(covered by the Step 6 approval):
`git add ai/changes/fix-{short-description}/proposal.md && git commit -m "docs: record follow-up of the hotfix" -- ai/changes/fix-{short-description}/proposal.md && git push`.
**LOCAL** → write it only, no commit.

End with the exact command for the user: "Follow-up: `/regent:bugfix fix-{short-description}`."

---

## Rollback (only when the fix doesn't work)

```
Criteria (any of them, reported by the user after the deploy):
□ The symptom still occurs
□ NEW errors in the logs
□ Metrics degradation (error rate, latency)

Procedure:
1. git revert {hotfix-commit} → push → redeploy per the established deploy process
   (the user confirms the redeploy decision)
2. Inform: rollback done, production in the state before the fix
3. Back to analysis → another /regent:hotfix iteration or escalation to /regent:bugfix
   (if the problem requires > 3 files / a deeper change — it's not a hotfix)
```

---

## IMPORTANT

- **Speed > perfection** — fix, deploy, then a proper fix

