---
description: Formal change proposal — proposal, delta specs, design, tasks (spec before code)
disable-model-invocation: true
argument-hint: <change-name> [--type feature|refactor|bugfix]
allowed-tools: Agent, Read, Write, Edit, Grep, Glob, AskUserQuestion, SendMessage, Bash(git fetch:*), Bash(git symbolic-ref:*), Bash(git switch:*), Bash(git add:*), Bash(git commit:*), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh:*)
---

# /regent:propose — Propose a change

**Goal:** Create a formal change proposal with a full specification (proposal, delta specs, design, tasks).

```
/regent:propose <change-name> [--type feature|refactor|bugfix]

Example:
/regent:propose user-registration
/regent:propose extract-auth-service --type refactor
```

---

## Agents (delegation — REQUIRED)

This command MUST run through subagents (launch them with the Agent tool) to use their models:

| Subagent (`name`) | Model | Role in the command |
|-------------------|-------|---------------------|
| `regent:spec-writer` | sonnet | proposal, delta specs, tasks |
| `regent:architect` | opus | design.md — approach, layers, risks |

❗ Do not carry out the steps "in place" in the main session — **delegate to the subagent by its exact `name`**.
Otherwise the models from `agents/*.md` will not be used.

**Budget:** S: 2-3 subagent runs, M: 2-3, L: 3-5 (table in `context/sdd.md`).
Exceeding it → one sentence of justification for the user.

**Split of roles main session ↔ subagent:** the user interview and the acceptance gates are run by
the MAIN SESSION (a subagent cannot talk to the user). Subagents get the answers
in the prompt and **write the artifacts themselves as a Draft**, reporting only the paths — the
acceptance gate runs on the written files.

---

## Step 0: Configuration validation

```
REQUIRED files (not empty):
□ ai/docs/stack/technology.md
□ ai/docs/patterns/architecture.md
□ ai/docs/conventions/naming.md
□ ai/docs/conventions/code-style.md
□ ai/docs/conventions/git-workflow.md

If missing → "Run /regent:init before /regent:propose"
```

**Resume** — no `ai/changes/{name}/` → the normal flow. It exists (a re-run after an interruption) → read
`${CLAUDE_PLUGIN_ROOT}/skills/propose/resume.md`: proposal + specs without design.md → architect; all four in `Draft` →
the review gate; `Approved` → STOP, `/regent:apply`; `Rejected` → ask: revise or start over.

**Conflict with another active change (hard checkpoint, not a general warning)** — your working tree shows
only changes merged into your branch; colleagues' changes on other branches show up after their MR
is merged. For every change in your `ai/changes/` (excluding `archive/`) compare it with the scope of this proposal:
```
□ same domain in specs/{domain}.md?   (both deltas will go into the same main spec)
□ shared files in design.md → "Affected Files"?
```
Overlap → list the conflicting change and ask (`AskUserQuestion`): continue in parallel /
wait for it to close / widen the scope of that change. **Record the decision in `proposal.md`**
(section `## Dependencies`) — `/regent:archive` merging the second delta into the same main spec must
know that the first one already changed it.

---

## Step 1: Understand the change (interview in 1 round, Challenge in rounds)

### 1a. Type detection

```
Based on the name / description:
- "add", "create", "implement" → feature
- "extract", "refactor", "reorganize" → refactor
- "fix", "repair", "correct" → bugfix

If unclear → ask the user
```

### 1b. Interview (MAIN SESSION — one round, save tokens!)

The main session asks the user everything in a single question:

```
Describe the change:
1. Problem and goal — what and why?
2. Behavior — happy path + error scenarios?
3. Scope — what is IN scope, what is OUT of scope?
4. Constraints — technical, time?
```

Input from `/regent:explore` (the "Input to /regent:propose" block) replaces the questions it already
answers — the resolutions from exploration are ready `DECISION` entries, and "Open" is the first
Challenge frontier.

**`--type refactor`:** point 2 becomes "INVARIANTS — what must stay unchanged, numbered `INV-1…`". An `INV-n` list
already in this conversation (the `/regent:refactor` block) answers it. No `INV-n` list → ask for it and wait,
before any subagent writes anything: a refactor proposal is never written without an INVARIANTS section.

**Wait for the answers.** If the answers are sufficient → Step 1c. If not → ask
SPECIFICALLY about the missing elements (do not repeat the whole interview).

### 1c. Challenge — decision tree in rounds (QUALITY GATE)

The procedure — why the step exists, the division of labor (facts yourself, decisions to the user), the Round 0
checklist, the rounds, the verdict and the round budget — is in `${CLAUDE_PLUGIN_ROOT}/skills/propose/challenge.md`:
**read it once now** and follow it.

Exit criteria (the gate before Step 2):
- the frontier is empty — no branch left with a silent assumption; **do not delegate before that**
- the verdict is stated: `ACCEPT` (one sentence) or `OBJECTIONS` (1-3 points, each with a concrete alternative)
- every resolution is a `DECISION` entry for `proposal.md`; every objection goes to `## Objections` with the user's verdict
- the user upheld the decision → record it and build the full scope; raised once, never again

---

## Step 2: Generate artifacts (subagents write the Draft files, report paths)

Delegate (Agent) with the interview answers in the prompt — in this order, each step takes
the result of the previous one:

1. `regent:spec-writer` → writes **proposal.md** (`Status: Draft`) and **specs/{domain}.md**
2. `regent:architect` → writes **design.md** (it reads proposal.md and specs/ from `ai/changes/{name}/`)
3. **resume the same `regent:spec-writer`** (SendMessage by agentId): design.md is written →
   it writes **tasks.md**. Tasks follow from "Affected Files" and the architect's decisions, not from the
   spec alone. A resume is not a new run (budget), and the spec-writer already has the spec context.

In the prompt to `regent:spec-writer` pass the `DECISION` list from Step 1c and the objections (if any),
plus two facts computed by the script (main session, before delegation):
- `bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh next-req` → the next free REQ number (run
  `git fetch -q` first: the script also counts numbers from deltas on remote branches),
- `bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh index` → index of requirements from `ai/specs/` — the spec-writer reads in full only the main specs
  of the domains the change touches.

In every prompt name the exact paths to write (`ai/changes/{name}/proposal.md`, `specs/{domain}.md`,
`design.md`, `tasks.md`) and state: **"Write these files yourself; report only the paths with one
sentence each — do not repeat the content"**. The content then crosses the context once, as the
subagent's Write, instead of three times (report → main session → Write).

In the prompt to `regent:architect` remind it: **take patterns from `ai/docs/patterns/` + the
Reference Implementations section in `architecture.md`; scan `src/` only to LOCATE files
for "Affected Files", not to learn a pattern from scratch.** If a needed pattern has no Reference
Implementation → it should report that in its report (a candidate to add via `/regent:revise`).

**Narrow the context passed to subagents (save tokens):**
> Which `ai/docs/` files to read is already known from the `regent:spec-writer`/`regent:architect` definitions — DO NOT repeat
> it in the prompt. Below is only the orchestration logic the agents do not have:
- Large source documents (specifications, standards, `.docx.md`): let ONE
  subagent read them ONCE and return the conclusions in its report. In later prompts/iterations pass
  **the summary from the report**, do not have the document read again.
- Pass the subagent only those code survey results (from Step 1c) it needs —
  not the whole exploration dump.

### 2a. proposal.md
Template: `${CLAUDE_PLUGIN_ROOT}/templates/proposal-template.md`
- Metadata, problem, solution, expected outcome, scope, impact, Decisions and assumptions
  (AC live in the delta — the proposal refers to them)

### 2b. specs/{domain}.md
Template: `${CLAUDE_PLUGIN_ROOT}/templates/spec-template.md`
- ADDED / MODIFIED / REMOVED / INVARIANTS; AC in Given-When-Then (delta, not the full state)
- One file per domain

### 2c. design.md
Template: `${CLAUDE_PLUGIN_ROOT}/templates/design-template.md`
- Approach, Affected Files, API, DB changes, risks
- REMOVE unused sections (e.g. Database Changes when there are no DB changes) — their presence
  triggers stages in /regent:verify

### 2d. tasks.md

Layer tags (`[BE]`/`[FE]`/`[DB]`, no tag = `[BE]`) are assigned by `regent:spec-writer` per its
definition. Your orchestration role: **for a BE+FE change make sure `design.md` contains
the API↔UI contract** (contract-first — FE mocks HTTP per the contract, BE first by default).

The task format (REQ/AC, files, verification) is defined by `regent:spec-writer`; the shape to check against in
Step 2.5 is in `review.md` → tasks.md shape.

If the subagent's report contains `OPEN QUESTIONS` → ask them to the user (in one
`AskUserQuestion` turn) and **continue THE SAME subagent** (SendMessage / resume by agentId)
with the answers. **Resume is the DEFAULT path** — the subagent keeps its context, you do not pay
again for its system prompt or for the documents it loaded. Re-delegation from scratch (new Agent call) ONLY
when resume is unavailable.

---

## Step 2.5: Consistency check of the artifacts (MAIN SESSION)

Before you show the Draft, read the four written files (one Read each) and compare them — without a new subagent.
A divergence between artifacts today surfaces only in the code; here it costs one text fix.
AC↔task coverage and reference correctness are computed by the script in 3a — here you check what the script
cannot judge:

The checks and the action per divergence: `${CLAUDE_PLUGIN_ROOT}/skills/propose/review.md` → Consistency check
(read the file once now — it also holds the presentation and the response handling for Step 3).

You fix a minor divergence yourself in the content before writing; a conceptual one → resume the right
subagent. You show the result (number of divergences and what was done with them) in 3b in one line.

---

## Step 3: Save as Draft + presentation for review

> **Philosophy:** the user judges the FULL files, not a shortened picture in the chat — fixes (wrong AC,
> bad scope, off-target design) often become visible only after reading the artifacts. That is why
> we save them FIRST as `Draft`, and set `Approved` only after acceptance.

### 3a. Saving the Draft (MAIN SESSION)

The subagents have written the files to `ai/changes/{name}/` — check that all of them exist:
```
ai/changes/{name}/
├── proposal.md      ← Status: Draft
├── specs/{domain}.md
├── design.md
└── tasks.md
```
- `proposal.md` has **`Status: Draft`** (set it if the spec-writer left another value).

After writing, check the artifacts with the script (the script computes facts, not the model):
```
bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh change {name}      # delta format, tasks, AC coverage by tasks
bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh preflight {name}   # delta vs ai/specs/: number collisions, MODIFIED without REQ, AC loss
```
ERROR → fix before the presentation (minor — yourself, conceptual — resume the subagent). Coverage WARN
(AC without a task, task without an AC) → fix or justify with an entry in Decisions.

### 3b. Presentation (paths + concise summary)

Show the paths in review order (proposal → specs → tasks → design), the counts, the consistency and
`sdd-check` result and the Reviewer checklist — the template is in `review.md` → Presentation. Then:
`approve` / `revise: [description]` / `reject`. **WAIT FOR THE DECISION.**

### 3c. Handling the response:

- **`approve` / `yes`** → Step 4 (status flip).
- **`reject` / `no`** → `Status: Rejected` in proposal.md, the files stay as a trace; do not continue.
- **`revise: [description]`** → fix by scale (minor → edit the Draft yourself; conceptual → resume THE SAME
  subagent), the files stay `Draft`, rerun 3a, show 3b again. Details: `review.md` → Revise. Iterate until `approve`.

---

## Step 4: Approval (MAIN SESSION)

After `approve` — the files already exist (saved in Step 3). Do ONLY:
1. Change in `proposal.md` **`Status: Draft` → `Status: Approved`** (without it `/regent:apply` refuses to start).
2. (optional) Export the tasks to a tracker — only when the session has a tracker connected; without one, skip
   without asking. Procedure (consent, deduplication, issue keys): `review.md` → Tracker export.
3. Mode (`context/sdd.md` → TRACKED and LOCAL mode). **LOCAL** → commit nothing; the branch is created by
   `/regent:apply` Step 2. **TRACKED** → create the change branch and commit the artifacts on it:
   on the default branch (`main`/`master`/the one `git symbolic-ref refs/remotes/origin/HEAD` names)
   `git switch -c <type>/{name}` (the project's branch convention when its rules give one); on another
   branch → stay on it. Then:
   ```bash
   git add ai/changes/{name}/proposal.md ai/changes/{name}/design.md ai/changes/{name}/tasks.md ai/changes/{name}/specs/<domain>.md
   git commit -m "docs: propose {name}" -- ai/changes/{name}
   ```
   One `specs/<domain>.md` path per delta file. The approval covers this commit.
4. Point to the next step:
```
ai/changes/{name}/proposal.md → Status: Approved   (TRACKED: committed on <branch>)

→ /clear, then /regent:apply {name}   (every stage reads its state from disk — a clean session costs less)
```
