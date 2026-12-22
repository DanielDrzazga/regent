# /regent:verify — the re-run (procedure)

Read only when `verification.md` already exists (Step 0). The gates, the verdict rules and the commit stay in `SKILL.md`.

## Narrow re-run (`scope: narrow`)

The last round judged everything outside the diff, so the question is smaller: **is each finding fixed, and did the fix
break anything it touches?** Take the base commit and the `changed:` files from `recheck`.

| Stage | Runs again |
|-------|------------|
| 1, 9 | always |
| 2 + 3 (`regent:code-reviewer`, one run) | they failed, or a file other than a test or a document changed |
| 4, 5, 7 | they failed; 5 also when a migration or a query changed |
| 6 | it failed, or the fix touches one of its triggers |
| 8 | it failed, or code changed and the last round ran `make smoke` |

No file changed (only answers since) → no reviewer: settle the failed stages with the answers in the main session.

Every delegation prompt of a re-run holds, besides the review-mode sentence:
```
Re-review of {name}, round {N}. Judge only: git diff {base} -- {the changed files}
Findings of the last round for your stages: {their rows and Issues lines, verbatim}
Fix tasks: {the tasks of "## Fixes (round N-1)", verbatim}
Report: (1) each finding — fixed / not fixed, with file:line; (2) new defects in the diff; (3) what the diff breaks in the code
that uses it and in the AC those files serve. Read outside the diff only to answer (3). No checklist over unchanged code,
an AC table with only the rows the diff touches.
```
A new finding counts like any other: 🔴 → FAIL. A reviewer that says the diff cannot be judged on its own → run its stage in
full, over the whole change.

## verification.md after a re-run

Holds for a narrow and a full re-run — `sdd-check drift`, `/regent:archive` and the dashboard read the FIRST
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
