---
description: Atomic commits following the git workflow (format, pre-commit checks, approval)
disable-model-invocation: true
argument-hint: '[description]'
allowed-tools: Read, Grep, Glob, Bash(make:*), Bash(git branch:*), Bash(git check-ignore:*), Bash(git status:*), Bash(git diff:*), Bash(git log:*), Bash(git add:*), Bash(git commit:*)
---

# /regent:commit — Prepare and make commits

**Goal:** Prepare and make atomic commit(s) following the git workflow.

```
/regent:commit [description]

Example:
/regent:commit
/regent:commit "add user registration"
```

---

## Agent (delegation)

No delegation — deliberately. This is a git operation (lint/format, `git add`, commit format and
execution) and none of the subagents improves it. Code hygiene is covered by `/regent:code-review`
and Stage 3 in `/regent:verify`. The whole command runs in the main session, with user approval.

---

## Step 1: Read the convention and the ticket key

```bash
git branch --show-current
git check-ignore -q --no-index ai/   # exit 1 = TRACKED, exit 0 = LOCAL (`context/sdd.md`)
```

Read `ai/docs/conventions/git-workflow.md` **before planning any message** — it is the single source of
the commit format, the types, the branch format and the ticket-key rule. Missing → the fallback in Step 5.
LOCAL mode: nothing under `ai/` is ever staged, and the file is the only source — no Regent exceptions.

**Ticket key:** from the branch name, per the branch format in git-workflow.md (fallback:
`<type>/<KEY>-<name>`, e.g. `feat/PROJ-123-http-error-handling`). Not in the branch → the `Ticket` field of
`proposal.md` of the change the commit belongs to (`ai/changes/{name}/`; `NONE` / `-` = no key). Not there
either → ask: "What ticket key for this commit? (none → it is omitted)". **No key → omit `(<KEY>)`**:
`<type>: <description>` — the same rule as in git-workflow.md.

---

## Step 2: Anything to commit?

```bash
git status
git diff --stat
```

Nothing changed → say so and STOP (no checks run).

---

## Step 3: Pre-commit checks

### 3a. Linting
```bash
make lint
```

If it fails → fix, then retry.

### 3b. Code quality
```bash
make type-check
make format
make test        # ← hard gate: `context/sdd.md` "Don't commit without tests — not even in a hotfix"
```

No `Makefile` / target → native equivalent from the stack (the `make` contract in `context/subagent.md`);
say explicitly what you used. `make test` fails → **STOP**, don't commit.

### 3c. Manual review checklist
```
□ No console.log left (debug code)?
□ No commented code?
□ No hardcoded secrets?
□ No .env files staged?
□ No generated files staged?
□ Every staged production code file has a test in THIS commit?
   → it doesn't: tell the user and justify the exception (config, docs, pure
     formatting change) or add a test. Don't stay silent about the gap.
```

---

## Step 4: Propose atomic commits

**One commit = one logical change**, each message in the format from Step 1:

```
Instead of:
  git commit -m "feat: add user management"
  (50 changed files)

Split into (fallback format):
  1. feat: (PROJ-123) add user entity and repository
  2. feat: (PROJ-123) add registration use case
  3. test: (PROJ-123) add user registration tests
  4. docs: (PROJ-123) update API documentation
```

Show the commit plan to the user. **Wait for approval.**

---

## Step 5: Commit format

The format, types and limits come from `git-workflow.md` (Step 1). **One line — NO body** in every case
(`context/sdd.md` → Commit); a long description is a signal the commit is too big → split it.

**Fallback — ONLY when `ai/docs/conventions/git-workflow.md` does not exist:**
```
<type>: (<KEY>) <description, imperative>     # no key → <type>: <description>
```
Whole line max 100 characters. Types: `feat` (new functionality), `fix` (bug fix), `refactor` (no behavior
change), `test`, `chore` (dependencies, configuration, CI), `docs`, `perf`.

**Examples (fallback):**
```
feat: (PROJ-123) add global error handling middleware
fix: prevent duplicate user registration
```

---

## Step 6: Make the commits

**After user approval:**

```bash
# Add SPECIFIC files — listed by name
git add src/modules/users/domain/user.entity.ts tests/users/user.entity.test.ts

# Check what you added
git diff --cached --stat

# Commit
git commit -m "feat: (PROJ-123) add user entity with validation"

# Repeat for each atomic commit
```

---

## Step 7: Verify

```bash
git log --oneline -10
```

---

## Step 8: Push (ONLY if the user asks)

```bash
# ONLY after explicit user request
git push origin {branch-name}
```

---

## IMPORTANT Rules

✅ **ALWAYS:**
- User consent before `git commit` (exception: commits that are a step of a flow the user already
  approved — `/regent:apply`, `/regent:bugfix`, `/regent:hotfix`, `/regent:logging`,
  `/regent:dependency-update`, and in TRACKED mode the `ai/` commits of `/regent:propose`,
  `/regent:verify`, `/regent:archive`, `/regent:init`)

❌ **Guardrails** (no positive counterpart):
- `git add .` / `git add -A` — add the specified files
- `git commit --no-verify` — pre-commit hooks stay enabled
