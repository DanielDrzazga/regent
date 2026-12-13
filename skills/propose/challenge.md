# /regent:propose — Step 1c Challenge (procedure)

Read once, at Step 1c. The gate and its exit criteria stay in `SKILL.md`.

> **Why:** `context/role.md` puts you in the role of a **co-responsible partner**, not an executor.
> Without this step that role depends on whether something happens to occur to you. Here it is enforced.
> This is the only place in the cycle where a bad idea still costs zero lines of code — and the only one
> where all questions to the user are asked BEFORE the first subagent starts.

A change is a **decision tree**: every resolution reveals further decisions that depended on it.
You cannot sensibly ask about the shape of an API before you know whether a new module is being built at all.
That is why you work in **rounds**, not with one list of questions and not question by question.

**Frontier** = all decisions whose premises are already resolved — i.e. the questions
you can ask NOW without guessing answers you have not heard yet.

#### Division of labor (non-negotiable)

```
FACTS you find YOURSELF — you never ask the user about them.
  Does this helper already exist? What pattern is in the code? What does the ADR say?
  → Grep/Glob/Read, and for a broad scope ONE Explore subagent.

DECISIONS you hand to the USER — you never resolve them for them.
  Do we build this? Which variant? What is OUT of scope?
  → AskUserQuestion, with your recommendation as the first option.
```

Asking about a fact you could have checked yourself is a mistake — it wastes the user's turn.
A decision made for the user breaks the partner role.

#### Round 0: gather facts and open the tree

Survey the code **read-only** (Grep/Glob/Read; ONE `Explore` when the scope is unclear) and check
the roots of the tree — they are always the first frontier, because nothing depends on them in the other direction:

```
□ PROBLEM — is the problem real and named?
  Red flag: the justification is "because it will be better" / "it will come in handy" / "others have it",
  without a concrete user pain or a cost that goes away.

□ PROPORTION — is the solution proportional to the problem?
  Red flag: a new abstraction layer / new dependency / new module for a problem
  that can be solved in the existing code.

□ SCOPE — is the scope not overgrown relative to the problem?
  Red flag: AC describing cases nobody reported; "since we're at it anyway…".

□ SIMPLICITY — is there a clearly cheaper solution with the same effect?
  Red flag: you have not considered a single alternative.

□ LANGUAGE — (when `ai/docs/domain/glossary.md` exists) does the change description use terms
  from the glossary in their established meaning?
  Red flag: a term used in a meaning different from the glossary, or a synonym from `_Avoid_`.
  A discrepancy is a frontier question ("does X mean A or B here?"), and once resolved —
  an entry in the "Resolved ambiguities" section of the glossary.

□ PRINCIPLES — (when architecture.md has "Non-negotiable principles") does the direction fit within the MUST?
  Red flag: the solution requires a deviation — that is a frontier question, and after the decision
  an entry in design.md → "Deviations from principles".

□ GAPS — does the behavior description answer what a tester will ask anyway?
  Go through the categories: error / empty / loading states · measurable NFRs (time, limits, volume) ·
  permissions (who can, who cannot) · concurrency and idempotency (twice, at once) · data
  lifecycle (edit, delete, archive) · external integration failure.
  Red flag: a category applies to the change, the description is silent, and the answer would change an AC or a test.
  A low-impact gap is not a question — the spec-writer will adopt a reasonable value as an ASSUMPTION.
```

**Zero red flags and zero technical forks** → say `ACCEPT` in one sentence
and go to Step 2. Do not hunt for problems by force — most changes should simply pass here,
and a round of questions without questions is a wasted turn.

#### Rounds 1..N: ask the whole frontier at once

Each round is **one `AskUserQuestion` turn** (up to 4 questions), asked by the MAIN SESSION.
Question format: title, body, **your recommendation as the first option** with the suffix
`(Recommended)`.

The frontier of this round includes both the objections from Round 0 (whether to build) and
the technical forks that would change the artifact content if the subagent guessed wrong:
- **Approach:** extend an existing component vs create a new one; pattern X vs Y.
- **Scope:** what exactly is IN/OUT, when the description is broad or ambiguous.
- **Contract/API shape:** signatures, types, data format — when there is more than one
  reasonable option.
- **Divergence from the source document:** the ticket/standard assumes a different stack than the project.

❗ **A question whose answer depends on another question open in THIS round belongs to a
LATER round.** That is the whole mechanism — break it and you are back to guessing.

After the answers: resolved decisions push the frontier outward and unlock the
questions that depended on them. Recompute the frontier and ask the next round.

**When the frontier needs a fact from the environment** — launch the survey, but **do not block
the whole round on it**: only that branch waits, the rest of the frontier you ask now.

#### End: frontier empty

The session ends when **no branch is left with a silent assumption**. Then the verdict:

- **`ACCEPT`** — the tree passed without objections (or the objections were dispelled
  in the rounds). One sentence and Step 2.
- **`OBJECTIONS`** — the user upheld the direction despite the red flags.
  List them **concisely** (1-3 points, each: objection + a concrete alternative).

**Every resolution from the rounds goes into `proposal.md`** — section `## Decisions and assumptions`,
a `DECISION` entry (issue → answer, one line). Collect them after every round and pass the
complete list to `regent:spec-writer` in Step 2. After context compaction, an interrupted session or
half a year later, it is the only trace of why the plan looks the way it does.

**Objections always go into `proposal.md`** — section `## Objections` with the user's
verdict (`addressed` / `knowingly rejected`). Reason: the decision must be documented
even when you reject it — half a year later nobody remembers the topic was raised.

❗ **If the user upholds the decision after your objections — it is their decision.
Record it and build the full scope without returning to the topic.** You raise it once, you do not nag.

#### Round budget (a ceiling, not a target)

| Size | `AskUserQuestion` rounds | Note |
|---|---|---|
| **S** | 0-1 | usually `ACCEPT` after Round 0 |
| **M** | 1-2 | |
| **L** | 2-3 | 4th round → say why the tree is that deep |

The read-only survey counts toward the subagent budget (`Explore`), question rounds do not.

❗ **Do not delegate until the frontier is empty.** Every re-delegation after the fact (because a
decision about the logger, scope or API shape "came up") is a full context re-run. A measurement of a real
`/regent:propose` showed 6 subagents instead of 2, because 3 decisions came SEQUENTIALLY after the reports.
Better one extra round here than one re-delegation later.
