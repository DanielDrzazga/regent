---
description: Close a change — merge delta specs into main specs, retrospective, move to the archive
disable-model-invocation: true
argument-hint: <change-name> [--force | --abandon]
allowed-tools: Agent, Read, Write, Edit, Grep, Glob, AskUserQuestion, SendMessage, Bash(git log:*), Bash(git merge-base:*), Bash(git add:*), Bash(git commit:*), Bash(git mv:*), Bash(git diff:*), Bash(git branch:*), Bash(git fetch:*), Bash(git switch:*), Bash(git symbolic-ref:*), Bash(mv ai/changes/*), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh:*), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/usage.sh:*)
---

# /regent:archive — Archive a completed change

**Goal:** Close the change: merge the delta specs into the main specifications, draw conclusions, move it to the archive.

**When:** on the change branch, **before the merge** — after `/regent:verify` PASS. TRACKED: the archive commit
(Step 3.8) is the last commit of the MR, so the merged `ai/specs/` reaches the default branch together with the code
it describes. LOCAL: no commit — archive is the last step before the MR is opened or merged. Never on the default
branch (Step 0 stops there): its commit would bypass the MR and fails on a protected branch.

```
/regent:archive <change-name> [--force | --abandon]

--force    Archive despite missing verification.md with PASS (requires an explicit user decision;
           the History entry gets the UNVERIFIED mark)
--abandon  Close an ABANDONED change — we are giving it up, it was not completed.
           Skips the task gate and PASS. Does not merge the delta into main specs.

Example:
/regent:archive user-registration
/regent:archive sso-integration --abandon
```

`--force` and `--abandon` are mutually exclusive: `--force` closes a **done** change without verification,
`--abandon` closes an **undone** change. Given together → ask which situation applies.

---

## Agent (delegation — REQUIRED for merge)

Step 2 (merging delta specs → main specs) delegate to the `regent:spec-writer` subagent in **merge mode**
(model: sonnet, launch with the Agent tool) — the merge rules live only in its "Merge mode" section.
A bad merge corrupts the source of truth.

The remaining steps (merge check, History table in Step 3.7, `mv` to the archive, summary) are
mechanical — the main session does them. **Budget: 1 run** (`--abandon`, a delta without REQ or a resumed
archive with the merge already done → 0).

---

## Step 0: Validation

```
Check:
□ Branch (both modes, also with --force / --abandon): the current branch (`git branch --show-current`)
  is NOT the default branch (`main`/`master`/the one `git symbolic-ref refs/remotes/origin/HEAD` names).
  Default branch → STOP:
    "⛔ /regent:archive runs on the change branch before the merge, not on {default}.
     MR not merged yet → `git switch <change branch>` and run /regent:archive {name} there
     (TRACKED: its commit is the last commit of the MR; LOCAL: archive before opening/merging the MR).
     Already merged → create a branch from {default} (`chore/archive-{name}`, or the project's
     convention), archive there and merge it through an MR."
  Detached HEAD (empty output) → STOP and ask which branch the change lives on.
□ ai/changes/{name}/ exists
□ ai/changes/{name}/verification.md exists and has "Verdict: PASS"
□ (soft) bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh drift {name} — files from Affected Files changed since `Commit HEAD`?
  WARN → warn: "the change's code moved after verification, consider re-running /regent:verify"
  ERROR "Verdict PASS but row … has a blocking marker" → treat it as FAIL (the gate below)
  (compares files, not the hash — merges and squashes of other people's changes give no false alarm)
□ `git fetch -q` — preflight compares numbers with the main specs of the default branch and with
  the deltas of other branches
□ bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh preflight {name} — ERROR (REQ number collision, MODIFIED without REQ, AC loss) →
  STOP and show the user; a merge from such a delta would damage the main spec.
  Exception — ADDED number collision (another change or branch took it first): the number from propose is
  provisional, so `sdd-check.sh renumber {name} REQ-NNN` (new = next-req), tell the user
  about the number change and repeat preflight. WARN "is also added by change … on branch …" → you archive
  first, the number stays; the second one renumbers on its side

If verification.md is missing or Verdict: FAIL:
  → "⚠️ The change has not been verified (PASS). Run /regent:verify {name} first."
  → STOP

--force: continue despite missing PASS, but the History table entry gets "(UNVERIFIED)"
and mention it in the summary.

--abandon: skip this gate and Step 1 (an abandoned change by definition has neither PASS nor
all tasks). Instead CONFIRM the decision with the user:
  "Abandoning {name}: {N/M} tasks done, the delta spec will NOT be merged
   into ai/specs/. Code from completed tasks stays in git history. Reason for abandoning?"
  → wait for the reason (goes into History) and explicit confirmation. None → STOP.
```

---

## Step 1: Check completeness

```
Artifacts:
□ proposal.md — status: Approved ✅
□ specs/*.md — delta specs exist ✅
□ design.md — exists ✅
□ tasks.md — ALL tasks [x] ✅ (counter: bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh change {name} → "x/y done")

If not all tasks are done:
  → "⚠️ Tasks incomplete: T-03, T-05 still pending"
  → STOP (unless --abandon — then the unfinished tasks are exactly the reason for closing)
```

---

## Step 2: Merge delta specs → main specs (delegate → `regent:spec-writer`, merge mode)

`--abandon` → **SKIP the whole Step 2** (no delegation, zero subagent runs): a change that
never came to be must not be merged into the source of truth. Go straight to Step 3.
No delta in `ai/changes/{name}/specs/` has a REQ (refactor with INVARIANTS only) → Step 2 without delegation.

**Resume (archive re-run after an interruption — merge done, directory not moved yet):** run
`sdd-check.sh postmerge {name}` first. It passes → also confirm that the AC lines of every MODIFIED block
in `ai/specs/` read as in the delta (postmerge compares REQ and AC numbers, not text, so a MODIFIED that
only rewords ACs passes before the merge too). Both hold → skip 2a-2b and continue from Step 3.
Otherwise merge as usual.

### 2a. Delegate

Prompt to `regent:spec-writer`: "merge mode", the change name, the list of delta files. **Check for a parallel
change first:** does another active change in `ai/changes/` have a delta on the same domain (or does this change's
`proposal.md` have a `## Dependencies` section)? If so, name it in the prompt — a `REQ` from MODIFIED may have
been rewritten by that change.

### 2b. OPEN QUESTIONS

An unmatched REQ, a number collision or a missing AC comes back as `OPEN QUESTIONS` — show it to the user;
a number collision → `sdd-check.sh renumber {name} REQ-NNN`, then resume the same spec-writer.

### 2c. Merge check (MAIN SESSION, before Step 3)

```
bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh postmerge {name}
```
ERROR (delta heading in the main spec, a REQ from the delta did not reach main, AC set differs from the delta) →
**resume `regent:spec-writer`** with the script output and fix the merge before you move the change to the archive.
Show the user the diff of the source of truth: TRACKED → `git diff -- ai/specs` (changes not committed yet);
LOCAL (`context/sdd.md`) → `git diff` does not see ignored files, so copy `ai/specs/` aside before Step 2 and show
`diff -ru <copy> ai/specs`.

---

## Step 3: Move to the archive

`--abandon` → **before** the move set `Status: Abandoned` in `proposal.md`. An abandoned change
in `archive/` looks the same as a finished one; this field is the only thing that tells them apart.

**Usage record — opt-in** (also with `--abandon`): the change's Claude Code usage per command run — Regent
version, model, effort, agent, tokens, API-equivalent cost — measured by the script from this machine's session
transcripts, which Claude Code deletes after ~30 days; in `usage.md` it stays with the archive. Together with the
commit author it is a per-person work record, so it is written **only when the user opted in**:
`usage.sh --opt-in` prints `1` (`REGENT_USAGE_MD=1`, or the plugin option `usage_md` on). `0` → no `usage.md`,
skip the `usage.sh` line; the local board keeps the full measurement anyway (`docs/dashboard.md`).

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/usage.sh --opt-in                       # 1 → write usage.md, 0 → skip it
bash ${CLAUDE_PLUGIN_ROOT}/scripts/usage.sh --shared {name} > ai/changes/{name}/usage.md || rm -f ai/changes/{name}/usage.md   # TRACKED
bash ${CLAUDE_PLUGIN_ROOT}/scripts/usage.sh {name} > ai/changes/{name}/usage.md || rm -f ai/changes/{name}/usage.md            # LOCAL
git mv ai/changes/{name} ai/changes/archive/{YYYY-MM-DD}-{name}   # TRACKED
mv ai/changes/{name} ai/changes/archive/{YYYY-MM-DD}-{name}       # LOCAL
```

Mode per `context/sdd.md`. TRACKED commits `usage.md`, so it gets the `--shared` variant: no active time and no
run start times (tokens, runs and cost stay). LOCAL: the full variant, in the ignored `ai/` on this disk only —
never added to git, even when opted in. No commit here — the History table (Step 3.7) is written first
and the commit (Step 3.8) takes everything at once.

Exit code 3 (no run of the change in the transcripts — work on another machine, or transcripts already
deleted) → no `usage.md`; say so in the summary. Not opted in → say "usage.md: off (not opted in)".

Structure after archiving:
```
ai/changes/archive/2025-03-20-user-registration/
├── proposal.md
├── specs/
│   └── users.md (delta)
├── design.md
├── tasks.md
├── verification.md
└── usage.md (opted in and the transcripts had runs of the change)
```

---

## Step 3.5: Retrospective (one question, not a ceremony)

> **Why:** without it the framework does not learn from its own mistakes. If `/regent:verify` fails
> three times for the same reason, or `regent:architect` reports a missing Reference
> Implementation for the third time — nobody notices, because each change is closed separately.

**Collect signals from the artifacts of the change being closed (not from memory):**

```
□ verification.md — were there FAILs? How many rounds? Which stage failed?
□ verification.md → Issues — do warnings repeat from previous changes?
□ proposal.md → Objections section — were the objections confirmed?
□ proposal.md → Decisions and assumptions — was there an AMEND? Which ASSUMPTION turned out wrong?
□ tasks.md — were fix-up tasks added outside the original plan?
□ Did any subagent report a missing pattern / Reference Implementation?
```

**Verdict — one of two, stated concisely:**

- **`NO FINDINGS`** — the change went smoothly. One line and move on. This is the normal,
  most common result — **do not force findings**.

- **`FINDING: [1-2 sentences]`** — something repeated or hurt. Put it into one
  of three drawers and **propose a concrete action**:

| Kind of finding | Action |
|---|---|
| Missing/unclear pattern in `ai/docs/` | → `/regent:revise {file}` — with a concrete content proposal |
| Missing Reference Implementation | → `/regent:revise architecture` — point to the pattern file from this change |
| Recurring process error (not code) | → report to the user; a framework fix, not a project fix |

Append the finding **in one sentence** to the History table entry (Step 3.7), `Description` column —
it stays with the specification, not in a separate file.

**Do not create `retrospective.md`.** A retro without action is cost without value: it either ends with
a concrete `/regent:revise` or with the `NO FINDINGS` verdict.

`--abandon` → the retrospective is **most valuable** here: the reason for abandoning (from Step 0) is
a ready finding. Put it into a drawer and propose an action.

---

## Step 3.7: Update the History table (MAIN SESSION — mechanical work)

In one write, after the retrospective (so the finding lands in the row right away — do not edit
the table twice). In the main spec `ai/specs/{domain}.md`:

```markdown
## History

| Date | Change | Type | Description |
|------|--------|------|-------------|
| YYYY-MM-DD | {change-name} | feature | [short description from proposal.md] + [retro finding, if any] |
```

`--abandon` → mark the row **ABANDONED** with the reason, in the main spec of the domain the change
concerned (`| … | ABANDONED: {reason} |`).

Domain without a main spec (a new domain that never came to be; refactor with INVARIANTS only) →
skip the table; the trace stays in the archive and in git.

---

## Step 3.8: Commit (TRACKED only — the last write of the command)

Every edit is done (merge, `Status: Abandoned`, `usage.md`, History), so one commit closes the change
with nothing left modified. List each `ai/specs/<domain>.md` the merge or the History row touched; the
pathspec keeps whatever the user staged earlier out of this commit (the old path carries the `git mv` source):

```bash
git add ai/specs/<domain>.md ai/changes/archive/{YYYY-MM-DD}-{name}
git commit -m "chore: archive {name}" -- ai/specs/<domain>.md ai/changes/{name} ai/changes/archive/{YYYY-MM-DD}-{name}
```

LOCAL → no `git add`, no commit: everything stays on disk in the ignored `ai/`.

---

## Step 4: Summary

```markdown
## Archive: {change-name} ✅

### Merged specs:
- ai/specs/users.md — 3 ADDED, 1 MODIFIED

### Archived to:
- ai/changes/archive/{YYYY-MM-DD}-{name}/

### Usage:   (Cost USD and Runs from the usage.md table, + Active seconds when it has them — or "usage.md: off (not opted in)" / "no usage.md: no runs in the transcripts")
≈ $4.12 · 5 runs

### Commits included:   (hashes `(commit: …)` from tasks.md)
- abc1234 feat: (KEY) create user entity
- def5678 feat: (KEY) create user repository

### Retrospective:
NO FINDINGS
(or: FINDING: [1-2 sentences] → /regent:revise {file})
```

With `--abandon`, instead of "Merged specs" write `Delta NOT merged (change abandoned)`
and give the reason and the task state (`{N/M} done`).

---

## Step 5: Close the branch (the last step — one question)

After the summary ask once (`AskUserQuestion`) what happens to the change branch `{branch}`. Only the
user's choice here starts any of the actions; the same in TRACKED and LOCAL:

1. **Keep local** (recommended — nothing leaves the machine) → print `{branch}` and the next steps:
   `/regent:status`, `/regent:propose`.
2. **Push + MR description** → `git push -u origin {branch}` — the change branch Step 0 checked, never the
   default branch, no force flag. Then print a ready-to-paste MR description — the format of
   `/regent:verify` Stage 9 (single source), built from the archived `proposal.md`, delta and
   `verification.md`; LOCAL → its LOCAL rule, and no mention of Regent either. `--abandon` → the description
   says the change is abandoned and why. The user opens the MR. Push rejected (no remote, no rights) →
   show the error and stop.
3. **Discard** → archive deletes nothing itself. List what would go: the branch `{branch}` and its commits
   (`git log --oneline $(git merge-base HEAD {default})..HEAD`), then ask a second explicit confirmation
   naming them. Confirmed → print for the user to run: `git switch {default}`, `git branch -D {branch}`,
   `git push origin --delete {branch}` (only when it was pushed). TRACKED: the archive commit goes with the
   branch. LOCAL: `ai/` is not on the branch, so the merged `ai/specs/` and the archived directory stay on disk
   describing code that will not exist — say so.

