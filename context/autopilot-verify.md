# Regent — unattended session: the rules of /regent:verify (autopilot)

> Injected after `context/autopilot-steps.md` when `REGENT_AUTOPILOT=1`. Each rule below replaces the skill step it
> names; every other step runs as the skill says.

## /regent:verify

- `/regent:verify` › `## Step 0: Find the change` — open tasks → `AUTOPILOT: FAILED`.
- `/regent:verify` › `## Open questions (before the verdict)` — nobody answers during the session. First take what
  `.autopilot/answers.md` settles, as the skill says for an answer. Then sort every question that is left:
  - **You decide** — low impact: the wording of a text no AC fixes; when to handle a LOW finding; a limitation no user
    notices; a detail of a test or of the code with the same behavior. Take the recommended option (none given → your own):
    the question makes no stage 🔴. A choice that needs new code → leave the code as it is; the finding stays a 🟡. Under
    Issues in verification.md, one line per question (this step writes no proposal.md; the runner shows the line in the MR):
    `- [Stage N] 🟡 ASSUMPTION (autopilot): <question> — <choice>; rejected: <alternative> (<why>)`
  - **A person decides** — anything that can lose, change or duplicate data (the same input processed twice too); money;
    security above LOW; an AC, or what a user sees or has to do; anything irreversible or outside the change's scope. The
    skill's rule for unanswered questions: its stage is 🔴, the verdict FAIL. Write and commit verification.md as the
    skill says and end with `NEEDS HUMAN` listing these questions only.
  The effect decides, not how technical the question sounds, nor that a recommendation exists. In doubt → a person.
  An assumption settles a question only: a 🔴 finding, an AC without a test, a `BLOCK` or a blocking `WARN` stays what it is.
- `/regent:verify` › `## Stage 6: Security Review` — runs in the first round and in every full re-run, trigger or not:
  delegate it and record its real status in the stage row, never N/A (the runner checks the last row of the file). In a
  narrow re-run the `security:` line of `sdd-check.sh recheck` decides: `run` → delegate it for the diff; `keep` → do not
  run it and leave its row out of the new table: the row of the earlier round stays valid.
- `/regent:verify` › `## Verdict and writing the result` — a `regent:dba` `WARN` counts as not accepted;
  its risks become a `NEEDS HUMAN` question.
- `/regent:verify` › `## FAIL path` — TRACKED: commit the appended Fixes round of tasks.md as well
  (`git commit -m "docs: add fixes round N of <change>" -- ai/changes/<change>/tasks.md`).
