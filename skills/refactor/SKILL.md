---
description: Refactoring without behavior change — scope and INVARIANTS, then the normal propose → apply → verify → archive cycle
disable-model-invocation: true
argument-hint: <description>
allowed-tools: Read, Grep, Glob, AskUserQuestion
---

# /regent:refactor — Entry point for a refactor

**Goal:** agree on the scope and the INVARIANTS of a change WITHOUT behavior change, then hand the user
the command that starts the normal cycle. This command writes nothing and delegates nothing: other
`/regent:` commands are run only by the user (`context/sdd-map.md`).

```
/regent:refactor <description>
Example: /regent:refactor "extract auth service from user module"
```

## Step 1: Scope (with the user)

Locate the target and its callsites read-only (`Grep`/`Glob`, `Read`), then agree with the user:
- **Target** — the file, module or pattern being refactored, and why the current code is a problem
- **Shape after** — what it should look like; the target pattern comes from `ai/docs/patterns/`
- **Behavior change: NONE** — a behavior change is not a refactor → the user types
  `/regent:propose {name} --type feature` instead

Stop and say so when: the target has no tests (write them first, as a separate change), or the scope
spans so many files that it should be split into smaller refactors.

## Step 2: INVARIANTS (with the user)

What must stay unchanged — each one testable, the existing tests are the default proof:

```markdown
- INV-1: all existing tests pass without modification
- INV-2: [public API / endpoint responses / schema that must not change]
```

## Step 3: Hand over to the cycle

End with ONE block — the agreed scope and the numbered INVARIANTS — and the command to type
(`{name}`: kebab-case from the description):

```
## Refactor: {name}
Target: … · Shape after: … · Behavior change: NONE
INVARIANTS:
- INV-1: …
- INV-2: …

Next: type /regent:propose {name} --type refactor in THIS session, right away — it takes the scope
and INVARIANTS from this conversation; a new or cleared session loses them (then paste this block).
```

Then the cycle is the normal one: `/regent:propose` writes the delta with the INVARIANTS section and the branch
(TRACKED); `/regent:apply {name}` — the dev agents keep the tests unmodified and revert a step a test fails;
`/regent:verify {name}` — an `INV` in ❌ blocks PASS; `/regent:archive {name}` — on the change branch, before
the merge.
